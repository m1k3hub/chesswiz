"""Calabar billing service and Stripe adapter tests; no network or live charges."""
from __future__ import annotations

import hashlib
import hmac
import json
import time

import pytest

from billing import (
    BillingEntitlementError, BillingNotConfigured, BillingService,
    BillingSignatureError, NullBillingProvider, StripeProvider,
)
from db.billing_store import BillingStore


class StubStripe(StripeProvider):
    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.calls: list[tuple[str, dict[str, str]]] = []

    async def _request(self, path, fields):
        self.calls.append((path, fields))
        return {"url": "https://checkout.stripe.test/session"}


def service(tmp_path, provider=None):
    store = BillingStore(f"sqlite:///{tmp_path}/billing.db")
    return BillingService(store, provider or NullBillingProvider())


def event(event_id="evt_1", kind="customer.subscription.created", status="active", user="user-1", period=None):
    period = period or int(time.time()) + 3600
    return {
        "id": event_id,
        "type": kind,
        "created": int(time.time()),
        "data": {"object": {
            "id": "sub_1", "customer": "cus_1", "status": status,
            "current_period_end": period, "cancel_at_period_end": False,
            "metadata": {"user_id": user},
            "items": {"data": [{"price": {"id": "price_monthly"}}]},
        }},
    }


def signed_event(provider: StripeProvider, event: dict) -> tuple[bytes, str]:
    body = json.dumps(event).encode()
    timestamp = int(time.time())
    signature = hmac.new(provider.webhook_secret.encode(), f"{timestamp}.".encode() + body, hashlib.sha256).hexdigest()
    return body, f"t={timestamp},v1={signature}"


def test_entitlement_status_and_restart(tmp_path):
    first = service(tmp_path)
    assert first.status("user-1")["active"] is False
    with pytest.raises(BillingEntitlementError):
        first.require_entitlement("user-1")
    assert first.apply_event(event()) is True
    assert first.is_entitled("user-1") is True
    assert first.status("user-1")["plan"] == "price_monthly"

    restored = service(tmp_path)
    assert restored.is_entitled("user-1") is True
    assert restored.status("user-1")["currentPeriodEnd"] > time.time()
    assert restored.apply_event(event()) is False  # replay is a no-op

    restored.apply_event(event("evt_2", status="past_due"))
    assert restored.is_entitled("user-1") is False
    restored.apply_event(event("evt_3", kind="customer.subscription.deleted", status="active"))
    assert restored.status("user-1")["status"] == "canceled"
    assert restored.is_entitled("user-1") is False


def test_memory_store_is_idempotent_without_sql(tmp_path, monkeypatch):
    monkeypatch.delenv("BILLING_DATABASE_URL", raising=False)
    store = BillingStore()
    billing = BillingService(store, NullBillingProvider())
    assert billing.apply_event(event()) is True
    assert billing.is_entitled("user-1") is True
    assert billing.apply_event(event()) is False
    store.reset()
    assert billing.is_entitled("user-1") is False


def test_expired_and_trialing_boundaries(tmp_path):
    first = service(tmp_path)
    first.apply_event(event(status="trialing"))
    assert first.is_entitled("user-1") is True
    first.apply_event(event("evt_2", status="active", period=int(time.time()) - 1))
    assert first.is_entitled("user-1") is False


def test_stripe_checkout_portal_and_server_user_mapping(tmp_path):
    provider = StubStripe(
        secret_key="sk_test_local", price_id="price_monthly", webhook_secret="whsec_local",
        success_url="https://app.test/billing/success", cancel_url="https://app.test/billing/cancel",
        portal_return_url="https://app.test/billing",
    )
    billing = service(tmp_path, provider)
    # Active subscribers must use the portal rather than creating duplicate checkouts.
    billing.apply_event(event())
    with pytest.raises(Exception, match="active subscription already exists"):
        await_checkout(billing)

    portal = await_portal(billing)
    assert portal.startswith("https://")
    assert provider.calls[0][0] == "/v1/billing_portal/sessions"
    assert provider.calls[0][1]["customer"] == "cus_1"

    # Once canceled, re-subscribing reuses the existing Stripe customer ID.
    billing.apply_event(event("evt_cancel", kind="customer.subscription.deleted", status="canceled"))
    checkout = await_checkout(billing)
    assert checkout.startswith("https://")
    path, fields = provider.calls[1]
    assert path == "/v1/checkout/sessions"
    assert fields["mode"] == "subscription"
    assert fields["client_reference_id"] == "user-1"
    assert fields["metadata[user_id]"] == "user-1"
    assert fields["subscription_data[metadata][user_id]"] == "user-1"
    assert fields["customer"] == "cus_1"


def await_checkout(billing):
    import asyncio
    return asyncio.run(billing.create_checkout({"id": "user-1", "email": "u@example.test"}))


def await_portal(billing):
    import asyncio
    return asyncio.run(billing.create_portal("user-1"))


def test_signed_webhook_and_rejections(tmp_path):
    provider = StubStripe(webhook_secret="whsec_local")
    body, signature = signed_event(provider, event())
    parsed = provider.parse_webhook(body, signature)
    assert parsed["id"] == "evt_1"
    with pytest.raises(BillingSignatureError):
        provider.parse_webhook(body + b" ", signature)
    with pytest.raises(BillingSignatureError):
        provider.parse_webhook(body, "t=1,v1=bad")
    with pytest.raises(BillingNotConfigured):
        NullBillingProvider().parse_webhook(body, signature)


def test_event_validation_and_unconfigured_provider(tmp_path):
    billing = service(tmp_path)
    bad_timestamp = event("evt_bad_time")
    bad_timestamp["created"] = "not-a-number"
    with pytest.raises(Exception):
        billing.apply_event(bad_timestamp)
    # Unhandled Stripe lifecycle events are safely ignored (HTTP 200 no-op).
    assert billing.apply_event(event(kind="invoice.paid")) is False
    bad = event()
    bad["data"]["object"]["metadata"] = {}
    with pytest.raises(Exception):
        billing.apply_event(bad)
    with pytest.raises(BillingNotConfigured):
        import asyncio
        asyncio.run(billing.create_checkout({"id": "user-1"}))


def test_billing_migration_additive(tmp_path, monkeypatch):
    alembic = pytest.importorskip("alembic")
    from alembic import command
    from alembic.config import Config
    import sqlalchemy as sa
    url = f"sqlite:///{tmp_path}/migration.db"
    monkeypatch.setenv("DATABASE_URL", url)
    cfg = Config()
    cfg.set_main_option("script_location", "db/migrations")
    cfg.set_main_option("sqlalchemy.url", url)
    command.upgrade(cfg, "0003_play_state")
    engine = sa.create_engine(url)
    try:
        with engine.begin() as conn:
            conn.execute(sa.text("INSERT INTO users (id,name,email,profile) VALUES ('u1','Existing','e@x','{}')"))
        command.upgrade(cfg, "head")
        with engine.begin() as conn:
            assert {"subscriptions", "billing_events"} <= set(sa.inspect(conn).get_table_names())
            assert conn.execute(sa.text("SELECT name FROM users WHERE id='u1'")).scalar_one() == "Existing"
        command.downgrade(cfg, "0003_play_state")
        with engine.begin() as conn:
            assert {"subscriptions", "billing_events"}.isdisjoint(sa.inspect(conn).get_table_names())
            assert conn.execute(sa.text("SELECT name FROM users WHERE id='u1'")).scalar_one() == "Existing"
    finally:
        engine.dispose()
