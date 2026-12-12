#!/bin/sh
# Run migrations before accepting traffic, then preserve Uvicorn as PID 1's
# child through exec so SIGTERM/shutdown is delivered correctly.
set -eu

if [ "${SCIDB_AUTO_MIGRATE:-1}" = "1" ]; then
  python /app/scripts/migrate.py
else
  echo "SCIDB_AUTO_MIGRATE=0; skipping migrations"
fi

exec uvicorn runtime_adapter:app --host 0.0.0.0 --port "${PORT:-5001}"
