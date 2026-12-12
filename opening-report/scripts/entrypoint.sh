#!/bin/sh
# Run migrations before accepting traffic, optionally start one shared
# headless Xvfb :99 display for pooled TclBridge workers, and preserve clean
# SIGTERM/SIGINT shutdown with Xvfb cleanup on exit.
set -eu

if [ "${SCIDB_AUTO_MIGRATE:-1}" = "1" ]; then
  python /app/scripts/migrate.py
else
  echo "SCIDB_AUTO_MIGRATE=0; skipping migrations"
fi

XVFB_PID=""
UVICORN_PID=""

cleanup() {
  if [ -n "$XVFB_PID" ]; then
    kill "$XVFB_PID" 2>/dev/null || true
    wait "$XVFB_PID" 2>/dev/null || true
    XVFB_PID=""
  fi
}

handle_signal() {
  if [ -n "$UVICORN_PID" ]; then
    kill -TERM "$UVICORN_PID" 2>/dev/null || true
    wait "$UVICORN_PID" 2>/dev/null || true
  fi
  cleanup
  exit 0
}

if [ -z "${DISPLAY:-}" ] && command -v Xvfb >/dev/null 2>&1; then
  rm -f /tmp/.X99-lock /tmp/.X11-unix/X99 2>/dev/null || true
  Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
  XVFB_PID=$!
  export DISPLAY=:99
  trap cleanup EXIT
  trap handle_signal TERM INT

  # Wait briefly for the X11 socket so pooled TclBridge workers connect cleanly.
  i=0
  while [ "$i" -lt 20 ]; do
    if [ -S /tmp/.X11-unix/X99 ]; then
      break
    fi
    if ! kill -0 "$XVFB_PID" 2>/dev/null; then
      echo "WARNING: shared Xvfb :99 exited unexpectedly" >&2
      XVFB_PID=""
      unset DISPLAY
      break
    fi
    sleep 0.1
    i=$((i + 1))
  done

  uvicorn runtime_adapter:app --host 0.0.0.0 --port "${PORT:-5001}" &
  UVICORN_PID=$!
  rc=0
  wait "$UVICORN_PID" || rc=$?
  cleanup
  exit "$rc"
fi

exec uvicorn runtime_adapter:app --host 0.0.0.0 --port "${PORT:-5001}"
