#!/bin/sh
# Backend container start: sync deps, migrate the DB schema, import studies, serve.
# Copied into the image by podman/backend.Containerfile.
set -eu

# Runtime deps only (no pytest/ruff), and exactly what uv.lock says.
uv sync --locked --no-dev
# MSSQL driver: not a declared dependency upstream, so it is added after
# `uv sync` (which would remove it again) - same as docker-compose.dev.mssql.yml.
uv pip install 'pymssql>=2.3.0'

# --no-sync: a plain `uv run` would re-sync and pull in the dev group.
uv run --no-sync tud db upgrade
uv run --no-sync tud studies import --config "${TUD_STUDIES_CONFIG_PATH:-studies_config.json}"
exec uv run --no-sync gunicorn -c /etc/trac/gunicorn_conf.py trac_timeuse.api:app
