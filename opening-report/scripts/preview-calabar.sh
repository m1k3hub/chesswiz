#!/usr/bin/env bash
# Local preview with real WebSockets and a private, disposable database.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1-} != --inside-preview ]]; then
  # Pass neither cloud credentials nor the production database to the adapter.
  exec env -i PATH="$PATH" LANG=C.UTF-8 PULSE_SINK=cwtests SCIDB_AI_CLASSIFIER=off \
    xvfb-run -a -s '-screen 0 1920x1080x24' bash scripts/preview-calabar.sh --inside-preview
fi
umask 077
tmp=$(mktemp -d /tmp/calabar-preview.XXXXXXXX)
export HOME="$tmp" DATA_DIR="$tmp/data" PLAY_DATABASE_URL="sqlite:///$tmp/games.sqlite"
export SCIDB_ALLOWED_ORIGINS=http://127.0.0.1:4174
export TCL_INTERP="$PWD/../src/tkchesswiz" TCL_BRIDGE_PATH="$PWD/tcl_bridge_real.tcl"
if [[ -x /usr/local/games/stockfish-chesswiz ]]; then
  export STOCKFISH_PATH=/usr/local/games/stockfish-chesswiz
fi
cleanup() {
  trap - EXIT
  for pid in ${web-} ${api-} ${wm-}; do
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
mkdir "$DATA_DIR"
.venv/bin/python - <<'PYTHON'
import socket
for port in (5001, 4174):
    with socket.socket() as probe:
        probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            probe.bind(("127.0.0.1", port))
        except OSError as exc:
            raise SystemExit(f"Cannot start Calabar on port {port}. {exc}") from exc
PYTHON
openbox >"$tmp/openbox.log" 2>&1 &
wm=$!
export VITE_SCIDB_PLAY_WS=1 VITE_SCIDB_API_BASE=/api VITE_ENABLE_AUTH=0 VITE_ENABLE_BILLING=0
node_modules/.bin/vite build --mode preview --outDir "$tmp/web" --logLevel warn
.venv/bin/python -m uvicorn runtime_adapter:app --host 127.0.0.1 --port 5001 --no-access-log >"$tmp/api.log" 2>&1 &
api=$!
for _ in {1..100}; do
  if ! kill -0 "$api" 2>/dev/null; then cat "$tmp/api.log" >&2; exit 1; fi
  if curl -fsS --max-time 1 http://127.0.0.1:5001/api/health/live >/dev/null 2>&1; then break; fi
  sleep .1
done
curl -fsS --max-time 1 http://127.0.0.1:5001/api/health/live >/dev/null
echo "Temporary local preview. Ctrl+C stops it and removes preview games and accounts."
node_modules/.bin/vite preview --mode preview --outDir "$tmp/web" --host 127.0.0.1 --port 4174 --strictPort &
web=$!
wait -n "$web" "$api"
