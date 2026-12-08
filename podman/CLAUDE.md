# CLAUDE.md — TRAC podman deployment (local branch `podman`)

## What this is

TRAC (time-use diary: FastAPI backend + static ES-module frontend) is developed
upstream at github.com/dfsp-spirit/trac. Upstream's own agent docs are in
`agents.md`, `docs/agents/` and `skills/`. Read those for questions about the
application itself.

This branch only adds a **rootless podman deployment** in `podman/`. It runs
the app as containers instead of as host processes (systemd units under
`deployment/`), and it closely follows upstream's docker-compose dev flow
(`docker-compose.dev.yml`). `podman/README.md` is the runbook for the server.

Status: prep for production. It is **not** in production yet and there has
been no real user testing, so the database can be wiped and re-created freely.

## Hard rule: only touch `podman/`

- `main` = upstream, never commit there. `podman` is rebased onto `main`.
- The `podman` branch must **not modify any upstream file**. Add or change
  files under `podman/` only, so a rebase never conflicts.
- Where we need a different version of an upstream file (nginx conf, frontend
  config, gunicorn conf, Dockerfile), keep our own copy in `podman/` and
  bind-mount it over the upstream path at run time.
- The server tracks the branch with `git fetch && git reset --hard origin/podman`,
  never `git pull`.
- `.env` in the repo root is git-ignored and holds the real secrets. Never
  commit it, and never print its values. Show variable names only.

## Target environment

- RHEL 9, **SELinux enforcing**, **rootless podman**.
- Runs as the system user `tidsanvandning` (**uid 544**, a system uid, so the
  user needs explicit `/etc/subuid` + `/etc/subgid` ranges and
  `loginctl enable-linger`). Get a proper login session with
  `machinectl shell --uid 544` from root. Plain `su` leaves no
  `XDG_RUNTIME_DIR` and breaks podman.
- Every bind mount needs `:Z` (or `:z` if shared between containers), or
  SELinux denies access. Named volumes don't need it.
- Rootless: only host ports ≥ 1024 (we use 3001 for web, 8001 for backend).
  Containers reach each other by name on the `trac-net` network.
- Containers run in the user's namespace, so files they create in bind
  mounts belong to subuids. Use `podman unshare` to inspect or chown them.
- The host is a test VM (`meb-containertest01`). There's no podman-compose
  there, so everything is plain `podman run` commands (see `podman/README.md`).
  Quadlet/systemd units would be the natural next step for reboot survival.
- Public URL: `https://tidsanvandning.str.ki.se/` (TLS terminated in front
  of the `web` container).

## Container layout (mirror of docker-compose.dev.yml)

| Container | Image | Upstream equivalent | Our files |
|---|---|---|---|
| `db` | see "Current migration" | `db` service | `podman/db-init/` |
| `backend` | `trac-backend` built from `podman/backend.Containerfile` | `backend` service + `dev_tools/docker/backend.Dockerfile` | `podman/gunicorn_conf.py`, root `.env` |
| `web` | `nginx:*-alpine` | `web` service | `podman/nginx.conf`, frontend config |

Differences from upstream dev compose, all deliberate:
- backend: `uv sync` **without** `--dev`, no `--reload`. On every start it
  runs `tud db upgrade` (alembic) and `tud studies import --config studies_config.json`.
- backend env comes from `--env-file .env` (root), not from a mounted
  `backend/.env`.
- nginx: temp paths under `/tmp` (rootless-friendly), proxy `/tud_backend/` →
  `http://backend:8000`, static `/report/` from `frontend/src` mounted read-only.

## MSSQL 2022 / new-release setup (implemented, tested locally, not yet on the server)

The database is **MSSQL 2022** (`mcr.microsoft.com/mssql/server:2022-latest`),
deliberately not upstream's `2025-latest`, as a step toward a later external MSSQL
server. Postgres data is not migrated: the DB is re-initialised from scratch.
`podman/README.md` has the run commands and the one-time switch procedure.

- `db-init/init_mssql.sh`: podman port of the `mssql-init` compose service.
  Idempotent, runs in a one-shot container from the mssql image (for `sqlcmd`).
- The SA password is the podman secret `trac-mssql-sa-password` (`type=env`), never in
  `.env`, so the backend doesn't see it. Healthcheck uses `sqlcmd` with it.
- `backend-entrypoint.sh`: `uv sync --locked --no-dev`, then `uv pip install pymssql`
  (not a declared upstream dependency; must come after `uv sync`, which removes
  extras), then `uv run --no-sync` for `tud db upgrade`, `tud studies import` and
  gunicorn `trac_timeuse.api:app`. `--no-sync` matters: a plain `uv run` re-adds dev deps.
- `config.js` is mounted over `frontend/src/js/config.js` (same-origin API, `sv`/`en`).
- `env.template` → `.env`. It lists every backend variable incl. the new
  `TUD_FIELD_ENCRYPTION_KEYS`, `TUD_EXTERNAL_TASK_HMAC_SECRETS`,
  `TUD_IMPRINT_URL`/`TUD_PRIVACY_URL`.
- Use fully-qualified image names (`docker.io/library/...`). Short names depend on
  the host's registries.conf.

Gotchas found while testing (keep them in mind when touching env or DB setup):
- `podman --env-file` keeps quotes literally. `.env` values must be unquoted.
- Upstream's alembic config (`backend/src/trac_timeuse/database.py`,
  `set_main_option`) is configparser-based and fails on `%`. So the app DB password
  must be URL-safe (`A-Za-z0-9-_.~`), not URL-encoded. Worth reporting upstream.
- `tud studies import` validates `hmac_secret_reference`s. Upstream's
  `backend/studies_config.json` needs `test_hmac_key` in `TUD_EXTERNAL_TASK_HMAC_SECRETS`,
  or the backend never starts.
- `podman restart` keeps the env of container creation. After editing `.env`,
  recreate with `podman run --replace …`.

Still open / not verified on the real server: SELinux/rootless behaviour on RHEL 9,
subuid range for MSSQL's uid 10001, healthchecks under the service user's session,
and the licence edition (`MSSQL_PID=Developer` is test-only). Also open: whether to
keep importing upstream's `studies_config.json` or use our own via
`TUD_STUDIES_CONFIG_PATH`.

## Useful references in the repo

- `docker-compose.dev.yml`, `docker-compose.dev.mssql.yml` are the source of
  truth for how upstream wires the containers.
- `dev_tools/docker/` holds upstream's container overlays (env, frontend config,
  nginx, gunicorn).
- `README_DEVELOPMENT.md` has the backend CLI reference (`tud db …`,
  `tud studies …`, `tud data purge`) and the docker test scripts
  (`run_tests_docker_integration.sh mssql`).
- `deployment/` has upstream's non-container production setup (systemd, nginx).
  It's useful for prod settings such as gunicorn workers and the retention timer
  (`tud data purge`), which we don't run in podman yet.

## Working conventions

- Commands in docs assume the repo root as cwd.
- Can't run on this dev machine: the RHEL/SELinux specifics. When a change
  touches mounts, users or ports, call out what must be verified on the server.
- Don't add backward-compatibility shims for the old postgres setup. Nothing is
  in production.
