# gunicorn_conf.py -- Example production configuration for Gunicorn with Uvicorn workers
#
# To run the server with this configuration, use the command:
#
#     gunicorn -c /path/to/app/gunicorn_conf.py o_timeusediary_backend.api:app
#

import multiprocessing

from trac_timeuse.gunicorn_worker import TracUvicornWorker

# Socket binding
bind = "0.0.0.0:8000"

# Worker processes
workers = min(multiprocessing.cpu_count() * 2 + 1, 8)
# Forwards TUD_ROOTPATH (from --env-file .env) to uvicorn as the ASGI root_path.
# nginx strips the prefix, so without this the admin templates and redirects
# would build URLs without /tud_backend.
worker_class = TracUvicornWorker

# Timeouts
timeout = 120
keepalive = 5

# Worker recycling (prevents memory leaks)
max_requests = 1000
max_requests_jitter = 100

# Logging
accesslog = "-"
errorlog = "-"
loglevel = "debug"

# Process naming
proc_name = "tud_backend"