"""Tests for finished-game archival to a database as PGN (Phase 6 + auth/billing hardening)."""

import base64
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.environ.setdefault("SCIDB_ALLOW_INSECURE_DEV_AUTH", "1")

import pytest
from fastapi.testclient import TestClient

import runtime_adapter as ra
from billing import BillingService, NullBillingProvider
from db.billing_store import BillingStore
from play_service import play_service
from runtime_adapter import app, _JOBS
from tests.test_billing import event as billing_event

client = TestClient(app)


def _auth_headers(sub: str = "alice", name: str = "Alice") -> dict[str, str]:
    header = base64.urlsafe_b64encode(b'{"alg":"none","typ":"JWT"}').rstrip(b"=").decode()
    payload = base64.urlsafe_b64encode(json.dumps({"sub": sub, "name": name}).encode()).rstrip(b"=").decode()
    return {"Authorization": f"Bearer {header}.{payload}.sig"}


@pytest.fixture(autouse=True)
def _reset_play_state(monkeypatch):
    play_service.reset()
    monkeypatch.delenv("BILLING_ENFORCE", raising=False)
    yield
    play_service.reset()


def _finish_a_match():
    a = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 180, "incrementSeconds": 2}, "rated": False, "color": "w"},
        headers=_auth_headers("alice", "Alice"),
    )
    seek_id = a.json()["id"]
    match_id = client.post(
        f"/api/play/seek/{seek_id}/accept",
        headers=_auth_headers("bob", "Bob"),
    ).json()["id"]
    client.post(f"/api/play/match/{match_id}/resign", headers=_auth_headers("alice", "Alice"))
    return match_id, _auth_headers("alice", "Alice")


def _writable_db_id() -> str:
    dbs = client.get("/api/databases").json()
    return next(db["id"] for db in dbs if not db.get("readOnly"))


def test_archive_returns_job_id_and_creates_job():
    match_id, hdr = _finish_a_match()
    db_id = _writable_db_id()
    resp = client.post(f"/api/play/match/{match_id}/archive", json={"databaseId": db_id}, headers=hdr)
    assert resp.status_code == 200, resp.text
    job_id = resp.json()["jobId"]
    assert job_id.startswith("import-")
    job = _JOBS.get(job_id)
    assert job is not None
    assert job["type"] == "import"
    assert job["databaseId"] == db_id
    assert job["source"] == "play-archive"


def test_archive_rejects_guests_readonly_missing_db_and_unpaid(tmp_path, monkeypatch):
    match_id, hdr = _finish_a_match()
    db_id = _writable_db_id()

    # Guests cannot archive into databases.
    guest = client.post("/api/play/guest").json()
    r_guest = client.post(
        f"/api/play/match/{match_id}/archive",
        json={"databaseId": db_id},
        headers={"X-Play-Guest-Token": guest["guestToken"]},
    )
    assert r_guest.status_code == 401

    # Read-only database is rejected with 403.
    r_ro = client.post(f"/api/play/match/{match_id}/archive", json={"databaseId": "masters"}, headers=hdr)
    assert r_ro.status_code == 403

    # Missing database is rejected with 404.
    r_missing = client.post(f"/api/play/match/{match_id}/archive", json={"databaseId": "no-such-db"}, headers=hdr)
    assert r_missing.status_code == 404

    # When BILLING_ENFORCE=1, unpaid users receive 402 before any file/job side effects.
    svc = BillingService(BillingStore(f"sqlite:///{tmp_path}/billing.db"), NullBillingProvider())
    monkeypatch.setattr(ra.billing, "billing_service", svc)
    monkeypatch.setenv("BILLING_ENFORCE", "1")
    r_unpaid = client.post(f"/api/play/match/{match_id}/archive", json={"databaseId": db_id}, headers=hdr)
    assert r_unpaid.status_code == 402
    svc.apply_event(billing_event(user="alice"))
    r_paid = client.post(f"/api/play/match/{match_id}/archive", json={"databaseId": db_id}, headers=hdr)
    assert r_paid.status_code == 200


def test_archive_rejects_unfinished_match():
    a = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 60, "incrementSeconds": 0}, "rated": False, "color": "w"},
        headers=_auth_headers("alice", "Alice"),
    )
    match_id = client.post(
        f"/api/play/seek/{a.json()['id']}/accept",
        headers=_auth_headers("bob", "Bob"),
    ).json()["id"]
    resp = client.post(
        f"/api/play/match/{match_id}/archive",
        json={"databaseId": _writable_db_id()},
        headers=_auth_headers("alice", "Alice"),
    )
    assert resp.status_code == 400


def test_archive_rejects_non_participant():
    match_id, _ = _finish_a_match()
    resp = client.post(
        f"/api/play/match/{match_id}/archive",
        json={"databaseId": _writable_db_id()},
        headers=_auth_headers("carol", "Carol"),
    )
    assert resp.status_code == 403


def test_match_to_pgn_has_headers_and_movetext():
    a = client.post(
        "/api/play/seek",
        json={"timeControl": {"kind": "blitz", "baseSeconds": 60, "incrementSeconds": 0}, "rated": False, "color": "w"},
        headers=_auth_headers("alice", 'Alice "Evil"\n[Result "1-0"]'),
    )
    match_id = client.post(
        f"/api/play/seek/{a.json()['id']}/accept",
        headers=_auth_headers("bob", "Bob"),
    ).json()["id"]
    play_service.submit_move({"id": "alice", "name": "Alice", "rating": 1500}, match_id, "e2e4")
    client.post(f"/api/play/match/{match_id}/resign", headers=_auth_headers("alice", "Alice"))
    pgn = play_service.match_to_pgn(match_id)
    assert pgn is not None
    assert r'[White "Alice \"Evil\" [Result \"1-0\"]"]' in pgn
    assert '[Result "0-1"]' in pgn
    assert "e4" in pgn
