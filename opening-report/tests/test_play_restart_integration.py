"""Real adapter-process restart recovery for Calabar online play."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
import urllib.request


def request(port: int, method: str, path: str, body=None, guest_token: str | None = None):
    data = None if body is None else json.dumps(body).encode()
    headers = {"Content-Type": "application/json"}
    if guest_token:
        headers["X-Play-Guest-Token"] = guest_token
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}{path}", data=data, method=method, headers=headers,
    )
    with urllib.request.urlopen(req, timeout=5) as response:
        return json.loads(response.read())


def start_adapter(port: int, database: str, guest_secret: str) -> subprocess.Popen:
    env = os.environ.copy()
    env["PLAY_DATABASE_URL"] = f"sqlite:///{database}"
    env["SCIDB_GUEST_SECRET"] = guest_secret
    env.pop("DATABASE_URL", None)
    env.pop("REDIS_URL", None)
    process = subprocess.Popen(
        [sys.executable, "-m", "uvicorn", "runtime_adapter:app", "--host", "127.0.0.1", "--port", str(port)],
        cwd=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        try:
            request(port, "GET", "/api/health")
            return process
        except Exception:
            if process.poll() is not None:
                raise RuntimeError("adapter exited during startup")
            time.sleep(0.1)
    process.kill()
    raise RuntimeError("adapter did not become healthy")


def stop_adapter(process: subprocess.Popen) -> None:
    import signal
    if process.poll() is None:
        os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=5)


def test_adapter_process_restart_restores_http_state(tmp_path):
    port = 5099
    database = str(tmp_path / "restart.db")
    guest_secret = "restart-test-secret-0123456789"
    payload = {
        "timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2},
        "rated": False, "variant": "standard", "color": "w",
    }
    process = start_adapter(port, database, guest_secret)
    try:
        pending_guest = request(port, "POST", "/api/play/guest")
        white_guest = request(port, "POST", "/api/play/guest")
        black_guest = request(port, "POST", "/api/play/guest")
        other_guest = request(port, "POST", "/api/play/guest")

        pending = request(port, "POST", "/api/play/seek", payload, pending_guest["guestToken"])
        seek = request(port, "POST", "/api/play/seek", payload, white_guest["guestToken"])
        match = request(port, "POST", f"/api/play/seek/{seek['id']}/accept", None, black_guest["guestToken"])
        moved = request(port, "POST", f"/api/play/match/{match['id']}/move", {"uci": "e2e4"}, white_guest["guestToken"])
        assert moved["move"]["san"] == "e4"
    finally:
        stop_adapter(process)

    process = start_adapter(port, database, guest_secret)
    try:
        moves = request(port, "GET", f"/api/play/match/{match['id']}/moves")
        assert [(m["san"], m["uci"]) for m in moves] == [("e4", "e2e4")]
        recovered = request(port, "GET", f"/api/play/match/{match['id']}")
        assert recovered["ply"] == 1 and recovered["status"] == "playing"
        # Signed guest token remains valid across restarts when SCIDB_GUEST_SECRET is set.
        seeks = request(port, "GET", "/api/play/seeks", None, other_guest["guestToken"])
        assert any(s["id"] == pending["id"] for s in seeks)
        assert all(s["id"] != seek["id"] for s in seeks)
    finally:
        stop_adapter(process)
