# Running TRAC in rootless podman containers

Everything specific to the podman deployment lives in this `podman/` directory.
The branch `podman` must not modify any upstream file, only add files here — that
way rebasing onto upstream `main` never conflicts.

The setup mirrors upstream's `docker-compose.dev.yml` with the database of
`docker-compose.dev.mssql.yml`, but runs **SQL Server 2022** (prep for moving to an
external MSSQL server later) and the backend without dev dependencies or `--reload`.

| File | Used for |
|---|---|
| `backend.Containerfile` | backend image (uv + gunicorn); backend source is bind-mounted |
| `backend-entrypoint.sh` | backend start: `uv sync`, install `pymssql`, `tud db upgrade`, `tud studies import`, gunicorn |
| `gunicorn_conf.py` | gunicorn config, copied into the backend image |
| `db-init/init_mssql.sh` | creates DB, login and DB user on the MSSQL server (idempotent, one-shot container) |
| `nginx.conf` | nginx config for the `web` container (rootless-friendly temp paths) |
| `config.js` | frontend config for this server, mounted over `frontend/src/js/config.js` |
| `env.template` | template for `.env` |

Secrets:
- `.env` in the repo root (git-ignored, `chmod 600`): backend settings and the app's
  DB credentials. Create it from `podman/env.template`. **No quotes around values**:
  `podman --env-file` passes them through literally.
- The MSSQL `sa` password is the podman secret `trac-mssql-sa-password`, so only the
  `db` and init containers see it, not the backend.

All commands below are run from the repo root (`trac`).

## Server prerequisites (RHEL 9, SELinux, rootless)

- The service user (`tidsanvandning`, uid 544) needs `/etc/subuid` and `/etc/subgid`
  ranges (the MSSQL image runs as uid 10001 inside, so the range must be > 10001)
  and lingering (`loginctl enable-linger tidsanvandning`).
- Work in a real login session: as root `machinectl shell --uid $(id -u tidsanvandning)`.
  Plain `su` gives no `XDG_RUNTIME_DIR`, which breaks podman and its healthchecks.
- SQL Server needs at least 2 GB RAM.
- Bind mounts carry `:Z` for SELinux; named volumes don't need it.

## Initial setup

Four containers on a private podman network: `db` (MSSQL), the one-shot
`mssql-init`, `backend` and `web`. The database is not published to the host;
backend and web reach each other by container name.

```bash
# .env: fill in all <...> values (see comments in the template)
cp podman/env.template .env && chmod 600 .env
vi .env

# MSSQL sa password (>= 8 chars, 3 of upper/lower/digit/symbol), kept out of shell history
read -rsp 'sa password: ' SA; printf '%s' "$SA" | podman secret create trac-mssql-sa-password -; unset SA

# Volumes and network
podman volume create trac-mssql-data
podman volume create trac-backend-venv
podman volume create trac-uv-cache
podman network create trac-net

# Database
podman run -d --name db --network trac-net --network-alias db \
  --stop-timeout 60 \
  --secret trac-mssql-sa-password,type=env,target=MSSQL_SA_PASSWORD \
  -e ACCEPT_EULA=Y \
  -e MSSQL_PID=Developer \
  --health-cmd 'SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -b -Q "SELECT 1" -o /dev/null' \
  --health-interval 10s \
  --health-timeout 5s \
  --health-retries 10 \
  --health-start-period 60s \
  -v trac-mssql-data:/var/opt/mssql \
  mcr.microsoft.com/mssql/server:2022-latest
podman wait --condition=healthy db

# Create database, login and user from .env (safe to re-run)
podman run --rm --name mssql-init --network trac-net \
  --env-file .env \
  --secret trac-mssql-sa-password,type=env,target=MSSQL_SA_PASSWORD \
  -v ./podman/db-init:/db-init:ro,Z \
  --entrypoint /bin/bash \
  mcr.microsoft.com/mssql/server:2022-latest /db-init/init_mssql.sh

# Backend (applies migrations and imports studies on every start)
podman build -t trac-backend -f podman/backend.Containerfile podman
podman run -d --name backend --network trac-net \
  --env-file .env \
  -v ./backend:/workspace/backend:Z \
  -v trac-backend-venv:/workspace/backend/.venv:Z \
  -v trac-uv-cache:/root/.cache/uv:Z \
  -p 8001:8000 \
  trac-backend

# Web (nginx)
podman run -d --name web --network trac-net \
  -v ./frontend/src:/usr/share/nginx/html/report:ro,Z \
  -v ./podman/config.js:/usr/share/nginx/html/report/js/config.js:ro,Z \
  -v ./podman/nginx.conf:/etc/nginx/conf.d/default.conf:ro,Z \
  -p 3001:3000 \
  docker.io/library/nginx:1.31-alpine

# (Optional) status and logs
podman ps
podman logs -f backend

# To stop and clean up
podman stop web backend db
podman rm web backend db
podman network rm trac-net
podman volume rm trac-mssql-data trac-backend-venv trac-uv-cache  # if you want to remove volumes
podman secret rm trac-mssql-sa-password
```

**Notes:**
- The backend connects to the database via the container name `db` (`TUD_DATABASE_HOST=db`, `TUD_DATABASE_URL=mssql+pymssql://…@db:1433/…`).
- The frontend is published on host port `3001`, the backend on host port `8001`.
- `MSSQL_PID=Developer` is fine for test; for production use a licensed edition (`Express`, `Standard`, …) or the external MSSQL server.
- Changing `TUD_DATABASE_PASSWORD` in `.env`: re-run `mssql-init` (it resets the login's password), then restart the backend.
- `TUD_FIELD_ENCRYPTION_KEYS` must stay with the database: without the key, encrypted values in it can't be read.

## One-time switch from PostgreSQL to MSSQL

The release that moved the frontend config to `js/config.js` and the backend
package to `trac_timeuse` is deployed together with the switch to MSSQL. The
postgres data is **not** migrated. The database starts empty and studies are imported
from `backend/studies_config.json`.

```bash
cd ~/trac
git fetch origin && git reset --hard origin/podman

podman stop web backend db
podman rm web backend
podman rename db db-postgres-old        # keep until MSSQL is confirmed working

# Rewrite .env from the new template (keep admin credentials etc. from the old one)
cp .env .env.postgres-old
cp podman/env.template .env && chmod 600 .env
vi .env

podman volume rm trac-backend-venv      # old venv was built for the old package name
podman volume create trac-backend-venv
podman volume create trac-mssql-data
read -rsp 'sa password: ' SA; printf '%s' "$SA" | podman secret create trac-mssql-sa-password -; unset SA
```

Then run the `db`, `mssql-init`, backend build/run and web commands from
[Initial setup](#initial-setup). Once everything works:

```bash
podman rm db-postgres-old
podman volume rm trac-postgres-data
rm .env.postgres-old
```

## Upgrading a running server

The `db` container keeps running. Schema migrations are applied by the backend
container on start (`tud db upgrade`).

```bash
# as user tidsanvandning @ meb-containertest01
# ie:
## sudo su -
## machinectl shell --uid $( id -u tidsanvandning )

cd ~/trac

# The podman branch is rebased onto upstream, so never `git pull` - reset instead.
# (.env is git-ignored and survives this.)
git fetch origin
git reset --hard origin/podman

# Did upstream change what our podman/ copies are based on? If so, port the changes
# into podman/config.js, podman/nginx.conf, podman/env.template (.env) or the run commands.
git diff ORIG_HEAD HEAD -- frontend/src/js/config.js dev_tools/docker/ backend/.env.example \
  docker-compose.dev.yml docker-compose.dev.mssql.yml deployment/gunicorn_conf.py

# Only needed if DB name/user/password changed; otherwise harmless
podman run --rm --name mssql-init --network trac-net \
  --env-file .env \
  --secret trac-mssql-sa-password,type=env,target=MSSQL_SA_PASSWORD \
  -v ./podman/db-init:/db-init:ro,Z \
  --entrypoint /bin/bash \
  mcr.microsoft.com/mssql/server:2022-latest /db-init/init_mssql.sh

podman build -t trac-backend -f podman/backend.Containerfile podman
podman run --replace -d --name backend --network trac-net \
  --env-file .env \
  -v ./backend:/workspace/backend:Z \
  -v trac-backend-venv:/workspace/backend/.venv:Z \
  -v trac-uv-cache:/root/.cache/uv:Z \
  -p 8001:8000 \
  trac-backend
podman run --replace -d --name web --network trac-net \
  -v ./frontend/src:/usr/share/nginx/html/report:ro,Z \
  -v ./podman/config.js:/usr/share/nginx/html/report/js/config.js:ro,Z \
  -v ./podman/nginx.conf:/etc/nginx/conf.d/default.conf:ro,Z \
  -p 3001:3000 \
  docker.io/library/nginx:1.31-alpine
```

Check all three containers are OK (`db` should say `healthy`), and the backend log
ends with gunicorn `Booting worker` lines:

```bash
podman ps
podman logs --tail 30 backend
```

## Restarting the containers after a reboot

```bash
podman start db
podman wait --condition=healthy db
podman start backend web
```

## Keeping the branch up to date with upstream (dev machine)

```bash
git config --global rerere.enabled true   # once
git switch main && git pull               # main = upstream, never commit here
git switch podman && git rebase main      # should never conflict: we only add podman/
git push --force-with-lease origin podman
```

Then upgrade the server as above.
