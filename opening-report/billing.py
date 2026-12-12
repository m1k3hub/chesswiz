"""Provider-neutral Calabar subscriptions with an optional Stripe adapter.

No card data enters the application. Checkout/portal use provider-hosted pages;
webhooks are verified before any subscription state is written. SQL event IDs
make delivery retries idempotent.
"""
from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import os
import time
from typing import Any, Protocol

import httpx2 as httpx

from db.billing_store import BillingStore


class BillingError(RuntimeError):
    pass


class BillingNotConfigured(BillingError):
    pass


class BillingProviderError(BillingError):
    pass


class BillingSignatureError(BillingError):
    pass


class BillingEntitlementError(BillingError):
    pass


class BillingConflictError(BillingError):
    pass


_SUPPORTED_SUBSCRIPTION_EVENTS = frozenset({
    "customer.subscription.created",
    "customer.subscription.updated",
    "customer.subscription.deleted",
    "customer.subscription.paused",
    "customer.subscription.resumed",
})

_STRIPE_API_VERSION = "2024-06-20"


class BillingProvider(Protocol):
    async def create_checkout(self, user: dict[str, Any], customer_id: str = "") -> str: ...
    async def create_portal(self, customer_id: str) -> str: ...
    def parse_webhook(self, body: bytes, signature: str) -> dict[str, Any]: ...


class NullBillingProvider:
    async def create_checkout(self, user: dict[str, Any], customer_id: str = "") -> str:
        raise BillingNotConfigured("billing checkout is not configured")

    async def create_portal(self, customer_id: str) -> str:
        raise BillingNotConfigured("billing portal is not configured")

    def parse_webhook(self, body: bytes, signature: str) -> dict[str, Any]:
        raise BillingNotConfigured("billing webhooks are not configured")


class StripeProvider:
    """Small Stripe REST adapter; tests override _request, never call Stripe."""

    def __init__(
        self,
        *,
        secret_key: str = "",
        price_id: str = "",
        webhook_secret: str = "",
        success_url: str = "",
        cancel_url: str = "",
        portal_return_url: str = "",
    ) -> None:
        self.secret_key = secret_key
        self.price_id = price_id
        self.webhook_secret = webhook_secret
        self.success_url = success_url
        self.cancel_url = cancel_url
        self.portal_return_url = portal_return_url

    @classmethod
    def from_env(cls) -> "StripeProvider":
        return cls(
            secret_key=os.environ.get("STRIPE_SECRET_KEY", ""),
            price_id=os.environ.get("STRIPE_PRICE_ID", ""),
            webhook_secret=os.environ.get("STRIPE_WEBHOOK_SECRET", ""),
            success_url=os.environ.get("STRIPE_SUCCESS_URL", ""),
            cancel_url=os.environ.get("STRIPE_CANCEL_URL", ""),
            portal_return_url=os.environ.get("STRIPE_PORTAL_RETURN_URL", ""),
        )

    async def _request(self, path: str, fields: dict[str, str]) -> dict[str, Any]:
        if not self.secret_key:
            raise BillingNotConfigured("STRIPE_SECRET_KEY is not configured")
        try:
            async with httpx.AsyncClient(timeout=15.0) as client:
                response = await client.post(
                    f"https://api.stripe.com{path}",
                    headers={
                        "Authorization": f"Bearer {self.secret_key}",
                        "Stripe-Version": _STRIPE_API_VERSION,
                    },
                    data=fields,
                )
            if response.status_code >= 400:
                raise BillingProviderError(f"Stripe returned HTTP {response.status_code}")
            result = response.json()
            if not isinstance(result, dict):
                raise BillingProviderError("Stripe returned a non-object response")
            return result
        except BillingError:
            raise
        except Exception as exc:
            raise BillingProviderError("Stripe request failed") from exc

    async def create_checkout(self, user: dict[str, Any], customer_id: str = "") -> str:
        user_id = str(user.get("id") or user.get("sub") or "")
        if not user_id:
            raise BillingProviderError("authenticated user is required for checkout")
        if not self.price_id or not self.success_url or not self.cancel_url:
            raise BillingNotConfigured("Stripe price and checkout return URLs are required")
        fields = {
            "mode": "subscription",
            "line_items[0][price]": self.price_id,
            "line_items[0][quantity]": "1",
            "success_url": self.success_url,
            "cancel_url": self.cancel_url,
            "client_reference_id": user_id,
            "metadata[user_id]": user_id,
            "subscription_data[metadata][user_id]": user_id,
        }
        if customer_id:
            fields["customer"] = customer_id
        elif user.get("email"):
            fields["customer_email"] = str(user["email"])
        result = await self._request("/v1/checkout/sessions", fields)
        url = result.get("url")
        if not isinstance(url, str) or not url.startswith("https://"):
            raise BillingProviderError("Stripe checkout returned no HTTPS URL")
        return url

    async def create_portal(self, customer_id: str) -> str:
        if not customer_id:
            raise BillingProviderError("no Stripe customer exists; use checkout first")
        if not self.portal_return_url:
            raise BillingNotConfigured("STRIPE_PORTAL_RETURN_URL is not configured")
        result = await self._request("/v1/billing_portal/sessions", {
            "customer": customer_id,
            "return_url": self.portal_return_url,
        })
        url = result.get("url")
        if not isinstance(url, str) or not url.startswith("https://"):
            raise BillingProviderError("Stripe portal returned no HTTPS URL")
        return url

    def parse_webhook(self, body: bytes, signature: str) -> dict[str, Any]:
        if not self.webhook_secret:
            raise BillingNotConfigured("STRIPE_WEBHOOK_SECRET is not configured")
        if isinstance(body, str):
            body = body.encode("utf-8")
        if not isinstance(body, bytes):
            raise BillingSignatureError("webhook body must be bytes")
        fields: dict[str, list[str]] = {}
        for part in signature.split(","):
            if "=" not in part:
                continue
            key, value = part.split("=", 1)
            fields.setdefault(key.strip(), []).append(value.strip())
        try:
            timestamps = fields.get("t", [])
            if len(timestamps) != 1:
                raise ValueError("timestamp count")
            timestamp = int(timestamps[0])
            signatures = fields.get("v1", [])
            if not signatures:
                raise ValueError("missing v1 signature")
        except (ValueError, TypeError) as exc:
            raise BillingSignatureError("invalid Stripe signature header") from exc
        if abs(time.time() - timestamp) > 300:
            raise BillingSignatureError("stale Stripe webhook timestamp")
        signed = str(timestamp).encode("ascii") + b"." + body
        expected = hmac.new(self.webhook_secret.encode("utf-8"), signed, hashlib.sha256).hexdigest()
        try:
            valid_signature = any(hmac.compare_digest(expected, candidate) for candidate in signatures)
        except (TypeError, UnicodeError):
            valid_signature = False
        if not valid_signature:
            raise BillingSignatureError("invalid Stripe webhook signature")
        try:
            event = json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise BillingSignatureError("invalid webhook JSON") from exc
        if not isinstance(event, dict) or not isinstance(event.get("id"), str) or not isinstance(event.get("type"), str):
            raise BillingSignatureError("webhook event is missing id/type")
        return event


class BillingService:
    def __init__(self, store: BillingStore | None = None, provider: BillingProvider | None = None) -> None:
        self.store = store if store is not None else BillingStore()
        self.provider = provider if provider is not None else self._default_provider()

    @staticmethod
    def _default_provider() -> BillingProvider:
        return StripeProvider.from_env() if os.environ.get("STRIPE_SECRET_KEY") else NullBillingProvider()

    @staticmethod
    def _record_is_entitled(record: dict[str, Any] | None, *, now: float | None = None) -> bool:
        if record is None:
            return False
        current_period_end = float(record.get("current_period_end") or 0)
        return (
            record.get("status") in {"active", "trialing"}
            and current_period_end > (time.time() if now is None else now)
        )

    def status(self, user_id: str) -> dict[str, Any]:
        record = self.store.get(user_id)
        if record is None:
            return {
                "active": False, "status": "none", "plan": "monthly",
                "currentPeriodEnd": 0, "cancelAtPeriodEnd": False,
            }
        return {
            "active": self._record_is_entitled(record),
            "status": record["status"],
            "plan": record["plan"],
            "currentPeriodEnd": record["current_period_end"],
            "cancelAtPeriodEnd": bool(record["cancel_at_period_end"]),
        }

    def is_entitled(self, user_id: str, *, now: float | None = None) -> bool:
        return self._record_is_entitled(self.store.get(user_id), now=now)

    def require_entitlement(self, user_id: str) -> None:
        if not self.is_entitled(user_id):
            raise BillingEntitlementError("an active subscription is required")

    async def create_checkout(self, user: dict[str, Any]) -> str:
        user_id = str(user.get("id") or user.get("sub") or "")
        record = await asyncio.to_thread(self.store.get, user_id)
        if self._record_is_entitled(record):
            raise BillingConflictError("an active subscription already exists; manage it via the billing portal")
        customer_id = str(record.get("provider_customer_id") or "") if record else ""
        return await self.provider.create_checkout(user, customer_id)

    async def create_portal(self, user_id: str) -> str:
        record = await asyncio.to_thread(self.store.get, user_id)
        customer_id = str(record.get("provider_customer_id") or "") if record else ""
        return await self.provider.create_portal(customer_id)

    @staticmethod
    def _extract_period_end(obj: dict[str, Any]) -> float:
        raw = obj.get("current_period_end")
        if raw is None and isinstance(obj.get("items"), dict):
            items = obj["items"].get("data")
            if isinstance(items, list) and items and isinstance(items[0], dict):
                raw = items[0].get("current_period_end")
        try:
            return float(raw or 0)
        except (TypeError, ValueError):
            return 0.0

    def apply_event(self, event: dict[str, Any]) -> bool:
        event_id = event.get("id")
        kind = event.get("type")
        if not isinstance(event_id, str) or not event_id or len(event_id) > 128:
            raise BillingError("billing event has no valid id")
        if kind not in _SUPPORTED_SUBSCRIPTION_EVENTS:
            # Unhandled Stripe lifecycle events (e.g. invoice.paid) are ignored
            # cleanly so Stripe receives HTTP 200 and does not disable the hook.
            return False
        data = event.get("data")
        obj = data.get("object") if isinstance(data, dict) else None
        if not isinstance(obj, dict):
            raise BillingError("billing event has no subscription object")
        metadata = obj.get("metadata") if isinstance(obj.get("metadata"), dict) else {}
        user_id = metadata.get("user_id") or obj.get("client_reference_id")
        if not isinstance(user_id, str) or not user_id or len(user_id) > 128:
            raise BillingError("billing event has no server-mapped user")
        subscription_id = obj.get("id")
        if not isinstance(subscription_id, str) or not subscription_id or len(subscription_id) > 128:
            raise BillingError("billing event has no subscription id")
        period_end = self._extract_period_end(obj)
        plan = "monthly"
        if isinstance(obj.get("plan"), dict) and obj["plan"].get("id"):
            plan = str(obj["plan"]["id"])[:64]
        elif isinstance(obj.get("items"), dict):
            items = obj["items"].get("data")
            if isinstance(items, list) and items and isinstance(items[0], dict):
                price = items[0].get("price")
                if isinstance(price, dict) and price.get("id"):
                    plan = str(price["id"])[:64]
        subscription = {
            "user_id": user_id,
            "provider": "stripe",
            "provider_customer_id": str(obj.get("customer") or "")[:128] or None,
            "provider_subscription_id": subscription_id,
            "status": "canceled" if kind == "customer.subscription.deleted" else str(obj.get("status") or "incomplete")[:24],
            "plan": plan,
            "current_period_end": period_end,
            "cancel_at_period_end": bool(obj.get("cancel_at_period_end")),
        }
        try:
            created = float(event.get("created") or 0)
        except (TypeError, ValueError) as exc:
            raise BillingError("billing event has an invalid timestamp") from exc
        return self.store.apply_event(
            {"id": event_id, "type": kind, "created": created},
            subscription,
        )


def default_billing_service() -> BillingService:
    return BillingService()


billing_service = default_billing_service()
