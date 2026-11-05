# Running TRAC in rootless podman containers

Everything specific to the podman deployment lives in this `podman/` directory.
The branch `podman` must not modify any upstream file, only add files here — that
way rebasing onto upstream `main` never conflicts.

| File | Used for |
|---|---|
| `backend.Containerfile` | backend image (uv + gunicorn); backend source is bind-mounted |
| `gunicorn_conf.py` | gunicorn config, copied into the backend image |
| `db-init/create_tud_db.sh` | creates DB + DB user on the very first start of the `db` container |
| `nginx.conf` | nginx config for the `web` container (rootless-friendly temp paths) |
| `tud_settings.js` | frontend settings for this server, mounted over `frontend/src/settings/tud_settings.js` |

Secrets and DB credentials are in `.env` in the repo root (git-ignored).

All commands below are run from the repo root (`trac`).

## Initial setup

Three containers (`db`, `backend`, `web`) on a private podman network. The
database is not published to the host; backend and web reach each other by
container name.

```bash
# Volumes and network
podman volume create trac-postgres-data
podman volume create trac-backend-venv
podman volume create trac-uv-cache
podman network create trac-net

# Database
## TODO: the health-cmd hardcodes user and database, fix that
podman run -d --name db --network trac-net \
  --network-alias db \
  --health-cmd "pg_isready -U timeusediary_user -d timeusediary_db" \
  --health-interval 5s \
  --health-timeout 5s \
  --health-retries 10 \
  --env-file .env \
  -e POSTGRES_PASSWORD=systemuserpassword \
  -v ./podman/db-init:/docker-entrypoint-initdb.d:Z \
  -v trac-postgres-data:/var/lib/postgresql \
  postgres:18-alpine

# Backend
podman build -t trac-backend -f podman/backend.Containerfile podman
podman run -d --name backend --network trac-net \
  --env-file .env \
  -v ./backend:/workspace/backend:Z \
  -v trac-backend-venv:/workspace/backend/.venv:Z \
  -v trac-uv-cache:/root/.cache/uv:Z \
  -p 8001:8000 \
  trac-backend

# Web (nginx) - edit podman/tud_settings.js first!
podman run -d --name web --network trac-net \
  -v ./frontend/src:/usr/share/nginx/html/report:ro,Z \
  -v ./podman/tud_settings.js:/usr/share/nginx/html/report/settings/tud_settings.js:ro,Z \
  -v ./podman/nginx.conf:/etc/nginx/conf.d/default.conf:ro,Z \
  -p 3001:3000 \
  nginx:1.30-alpine

# (Optional) status and logs
podman ps
podman logs -f backend

# To stop and clean up
podman stop backend web db
podman rm backend web db
podman network rm trac-net
podman volume rm trac-postgres-data trac-backend-venv trac-uv-cache  # if you want to remove volumes
```

**Notes:**
- The backend connects to the database via the container name `db` (`TUD_DATABASE_HOST=db` in `.env`).
- The frontend is published on host port `3001`, the backend on host port `8001`.
- `db-init/` is only run by postgres when the data volume is empty, i.e. on the very first start.
- Volumes persist data across runs; remove them if you want a fresh start.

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

# Did upstream change the files we keep our own copies of? If so, port the
# changes into podman/tud_settings.js and/or podman/nginx.conf.
git diff ORIG_HEAD HEAD -- frontend/src/settings/tud_settings.js dev_tools/docker/webserver_config/dev.docker.nginx.conf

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
  -v ./podman/tud_settings.js:/usr/share/nginx/html/report/settings/tud_settings.js:ro,Z \
  -v ./podman/nginx.conf:/etc/nginx/conf.d/default.conf:ro,Z \
  -p 3001:3000 \
  nginx:1.30-alpine
```

Check all three containers are OK:

```bash
[tidsanvandning@meb-containertest01 trac]$ podman ps
CONTAINER ID  IMAGE                                 COMMAND               CREATED            STATUS                PORTS                           NAMES
8322349c24db  docker.io/library/postgres:18-alpine  postgres              4 months ago       Up 2 weeks (healthy)  5432/tcp                        db
562b71d69089  localhost/trac-backend:latest         sh -lc uv sync &&...  About an hour ago  Up About an hour      0.0.0.0:8001->8000/tcp          backend
c26b060d7c3a  docker.io/library/nginx:1.30-alpine   nginx -g daemon o...  About an hour ago  Up About an hour      0.0.0.0:3001->3000/tcp, 80/tcp  web
```

## Restarting the containers after a reboot

```bash
  podman start db
  ## wait until database is up and answering (60s+)
  podman start backend
  podman start web
```

## Keeping the branch up to date with upstream (dev machine)

```bash
git config --global rerere.enabled true   # once
git switch main && git pull               # main = upstream, never commit here
git switch podman && git rebase main      # should never conflict: we only add podman/
git push --force-with-lease origin podman
```

Then upgrade the server as above.
