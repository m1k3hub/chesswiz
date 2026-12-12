"""Real FastAPI contracts for Calabar billing and paid-operation enforcement."""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import time

import pytest
from fastapi.testclient import TestClient

import runtime_adapter as ra
from billing import BillingService, StripeProvider
from db.billing_store import BillingStore
from tests.test_billing import event


class ApiStripe(StripeProvider):
    def __init__(self):
        super().__init__(
            secret_key="sk_test_local", price_id="price_monthly", webhook_secret="whsec_local",
            success_url="https://app.test/success", cancel_url="https://app.test/cancel",
            portal_return_url="https://app.test/billing",
        )
        self.calls = []

    async def _request(self, path, fields):
        self.calls.append((path, fields))
        return {"url": "https://checkout.stripe.test/session"}


def auth_headers(sub="alice"):
    header = base64.urlsafe_b64encode(b'{"alg":"none","typ":"JWT"}').rstrip(b"=").decode()
    payload = base64.urlsafe_b64encode(json.dumps({"sub": sub, "name": "Alice"}).encode()).rstrip(b"=").decode()
    return {"Authorization": f"Bearer {header}.{payload}.sig"}


@pytest.fixture
def billing_api(tmp_path, monkeypatch):
    provider = ApiStripe()
    service = BillingService(BillingStore(f"sqlite:///{tmp_path}/billing.db"), provider)
    monkeypatch.setattr(ra.billing, "billing_service", service)
    monkeypatch.delenv("BILLING_ENFORCE", raising=False)
    ra._ANALYSIS.clear()
    ra._JOBS.clear()
    ra._rate_buckets.clear()
    return service, provider, TestClient(ra.app)


def test_status_requires_auth_and_checkout_portal_use_provider(billing_api):
    service, provider, client = billing_api
    assert client.get("/api/billing/status").status_code == 401
    assert client.get("/api/billing/status", headers=auth_headers()).json()["status"] == "none"
    assert client.post("/api/billing/checkout", headers=auth_headers()).status_code == 200
    assert provider.calls[0][0] == "/v1/checkout/sessions"
    assert provider.calls[0][1]["client_reference_id"] == "alice"

    service.apply_event(event(user="alice"))
    response = client.post("/api/billing/portal", headers=auth_headers())
    assert response.status_code == 200
    assert provider.calls[1][1]["customer"] == "cus_1"


def test_signed_webhook_updates_status_and_replay_is_idempotent(billing_api):
    service, provider, client = billing_api
    value = event(user="alice")
    body = json.dumps(value).encode()
    timestamp = int(time.time())
    signature = hmac.new(b"whsec_local", f"{timestamp}.".encode() + body, hashlib.sha256).hexdigest()
    headers = {"Stripe-Signature": f"t={timestamp},v1={signature}"}
    response = client.post("/api/billing/webhook", content=body, headers=headers)
    assert response.status_code == 200, response.text
    assert response.json()["processed"] is True
    assert client.get("/api/billing/status", headers=auth_headers()).json()["active"] is True
    replay = client.post("/api/billing/webhook", content=body, headers=headers)
    assert replay.json()["processed"] is False
    bad = client.post("/api/billing/webhook", content=body, headers={"Stripe-Signature": f"t={timestamp},v1=bad"})
    assert bad.status_code == 400


def test_paid_analysis_denied_before_job_creation_and_mock_fallback(billing_api, monkeypatch):
    service, _, client = billing_api
    monkeypatch.setenv("BILLING_ENFORCE", "1")
    response = client.post("/api/analysis/start", json={"engineId": "mock", "depth": 1}, headers=auth_headers())
    assert response.status_code == 402, response.text
    assert response.json()["code"] == "subscription_required"
    assert ra._ANALYSIS == {}

    service.apply_event(event(user="alice"))
    accepted = client.post("/api/analysis/start", json={"engineId": "mock", "depth": 1}, headers=auth_headers())
    assert accepted.status_code == 200, accepted.text


def test_paid_database_create_and_import_are_blocked_before_side_effects(billing_api, monkeypatch):
    _, _, client = billing_api
    monkeypatch.setenv("BILLING_ENFORCE", "1")
    created = client.post("/api/databases", json={"name": "No access", "format": "PGN", "games": 0, "readOnly": False}, headers=auth_headers())
    assert created.status_code == 402
    assert all(db["name"] != "No access" for db in ra.MOCK_DATABASES)
    imported = client.post(
        "/api/databases/db-test/import", files={"file": ("games.pgn", b"[Event \"x\"]\n\n*", "application/x-chess-pgn")},
        headers=auth_headers(),
    )
    assert imported.status_code == 402
