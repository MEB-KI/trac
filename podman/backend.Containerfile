# Backend image for the podman deployment.
# Run from the repo root:  podman build -t trac-backend -f podman/backend.Containerfile podman
# The build context is the podman/ directory (last argument), so COPY paths are relative to podman/.
# The backend source is not baked in; it is bind-mounted at /workspace/backend at run time.
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

RUN pip install --no-cache-dir uv

COPY gunicorn_conf.py /etc/trac/gunicorn_conf.py

WORKDIR /workspace/backend

# On every start: sync deps, migrate the DB schema, import studies, serve.
CMD ["sh", \
    "-lc", \
    "uv sync && uv run tud db upgrade && uv run tud studies import --config studies_config.json && uv run gunicorn -c /etc/trac/gunicorn_conf.py o_timeusediary_backend.api:app"\
]
