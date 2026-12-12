"""Calabar production readiness includes the separate play/billing stores."""
from fastapi.testclient import TestClient

import billing
import play_service
import runtime_adapter as ra


def test_ready_reports_play_and_billing_stores():
    response = TestClient(ra.app).get("/api/health/ready")
    assert response.status_code == 200
    components = response.json()["components"]
    assert components["playStore"] in ("ok", "disabled")
    assert components["billingStore"] in ("ok", "disabled")


def test_ready_accepts_native_engine_available(monkeypatch):
    async def checks():
        return {
            "store": "ok", "redis": "ok", "s3": "disabled",
            "playStore": "ok", "billingStore": "ok",
            "tclBridge": "active", "engine": "available",
        }
    monkeypatch.setattr(ra, "_ready_checks", checks)
    response = TestClient(ra.app).get("/api/health/ready")
    assert response.status_code == 200
    assert response.json()["status"] == "ready"


def test_play_store_failure_blocks_ready(monkeypatch):
    class Broken:
        def ping(self):
            raise RuntimeError("database unavailable")
    monkeypatch.setattr(play_service.play_service.store, "ping", Broken().ping)
    response = TestClient(ra.app).get("/api/health/ready")
    assert response.status_code == 503
    assert response.json()["components"]["playStore"] == "error"


def test_billing_store_failure_blocks_ready(monkeypatch):
    class Broken:
        def ping(self):
            raise RuntimeError("database unavailable")
    monkeypatch.setattr(billing.billing_service.store, "ping", Broken().ping)
    response = TestClient(ra.app).get("/api/health/ready")
    assert response.status_code == 503
    assert response.json()["components"]["billingStore"] == "error"
