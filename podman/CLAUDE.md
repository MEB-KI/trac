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

## Current migration (upstream release now on this branch)

The latest upstream release changed several things the podman files depend on.
Goal: run as `docker-compose.dev.yml` **with the database set up as in
`docker-compose.dev.mssql.yml`**, but on **MSSQL 2022**. That is a deliberate
choice over upstream's `2025-latest`, as a step toward a later external
MSSQL server. Re-initialise the DB from scratch, don't migrate the postgres data.

Known gaps between `podman/` and upstream:

1. **Backend package renamed** `o_timeusediary_backend` → `trac_timeuse`.
   The gunicorn target in `podman/backend.Containerfile` must be
   `trac_timeuse.api:app`. The CLI is still `tud`.
2. **Database → MSSQL 2022**
   (`mcr.microsoft.com/mssql/server:2022-latest`, data in `/var/opt/mssql`,
   runs as uid 10001 inside, needs ≥ 2 GB RAM, `ACCEPT_EULA=Y`, `MSSQL_SA_PASSWORD`).
   - DB/login/user creation: port the idempotent `sqlcmd` steps from the
     `mssql-init` service in `docker-compose.dev.mssql.yml` (one-shot container
     or script under `podman/db-init/`). `podman/db-init/create_tud_db.sh`
     is postgres-only and becomes obsolete. SA password and app password must
     meet SQL Server complexity rules.
   - Healthcheck: `sqlcmd -C` (tools18 path `/opt/mssql-tools18/bin/sqlcmd`)
     instead of `pg_isready`. This also fixes the hardcoded user/db TODO.
   - Driver: `pymssql` is **not** in `backend/pyproject.toml`. Upstream installs
     it with `uv pip install 'pymssql>=2.3.0'` **after** `uv sync` on each
     start, because `uv sync` removes extraneous packages. Do the same in the
     Containerfile CMD.
   - `.env`: `TUD_DATABASE_URL=mssql+pymssql://user:pass@db:1433/timeusediary_db`,
     `TUD_DATABASE_PORT=1433`. URL-encode special chars in the password.
     Reference: `dev_tools/docker/backend_settings/.env.dev-docker.mssql`.
   - Don't publish 1433 to the host. Upstream does it for SSMS convenience only.
   - New volume, e.g. `trac-mssql-data`. Leave `trac-postgres-data` until the new
     setup is confirmed working.
3. **New backend env vars** (diff `.env` against
   `dev_tools/docker/backend_settings/.env.dev-docker*` and
   `backend/src/trac_timeuse/settings.py`): `TUD_FIELD_ENCRYPTION_KEYS`
   (generate a **new** key for the server, never reuse the committed dev key),
   `TUD_EXTERNAL_TASK_HMAC_SECRETS`, `TUD_IMPRINT_URL`, `TUD_PRIVACY_URL`
   (legal links moved here from the frontend), `TUD_FRONTEND_URL`.
4. **Frontend config moved.** `frontend/src/settings/tud_settings.js`
   (`window.TUD_SETTINGS`) is gone. It is now `frontend/src/js/config.js`, an ES
   module with `export const config = { apiBaseUrl, localesUrl,
   supportedLanguages, defaultLanguage, multiTimelinePolicy, studyName,
   participantId }`. Replace `podman/tud_settings.js` with e.g. `podman/config.js`
   based on `dev_tools/docker/frontend_settings/config.dev-docker.js`, mounted
   at `/usr/share/nginx/html/report/js/config.js`. Prefer same-origin
   `apiBaseUrl: '/tud_backend/api'`. Languages probably `['sv', 'en']` with
   `sv` default. Confirm with the user.
5. **nginx**: favicon moved to `favicon/favicon.ico`. Re-diff `podman/nginx.conf`
   against `dev_tools/docker/webserver_config/dev.docker.nginx.conf`.
6. Image versions: upstream compose now uses `nginx:1.31-alpine`. Keep ours in step.
7. Update `podman/README.md`: file table, run commands, and the "did upstream
   change files we copy" `git diff` paths (they now point at removed files).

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
