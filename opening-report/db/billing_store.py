"""SQL persistence for Calabar subscriptions and processed billing events."""
from __future__ import annotations

import os
import threading
import time
from typing import Any

from sqlalchemy import create_engine, delete, select, text
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import sessionmaker

import config
from .models import Base, BillingEvent, Subscription
from .play_state import _sync_url

_BILLING_TABLES = [
    Subscription.__table__,
    BillingEvent.__table__,
]

_DEGRADED_STATUSES = frozenset({"canceled", "incomplete_expired", "unpaid", "past_due", "paused"})
_ACTIVE_STATUSES = frozenset({"active", "trialing"})
_MAX_MEMORY_EVENTS = 10_000


def _is_production_env() -> bool:
    return config.is_production(os.environ.get("SCIDB_ENV", config.SCIDB_ENV))


def _should_ignore_transition(
    *,
    existing_sub_id: str | None,
    existing_status: str,
    existing_period_end: float,
    existing_event_created: float,
    incoming_sub_id: str | None,
    incoming_status: str,
    incoming_event_created: float,
    now: float,
) -> bool:
    """Reject stale out-of-order events and old-subscription downgrades."""
    if existing_event_created > 0.0 and incoming_event_created < existing_event_created:
        return True
    if (
        existing_sub_id
        and incoming_sub_id
        and existing_sub_id != incoming_sub_id
        and existing_status in _ACTIVE_STATUSES
        and existing_period_end > now
        and incoming_status in _DEGRADED_STATUSES
    ):
        return True
    return False


class BillingStore:
    def __init__(self, database_url: str = "") -> None:
        self.database_url = database_url or os.environ.get("BILLING_DATABASE_URL", "")
        self.engine = None
        self._session_factory = None
        self._lock = threading.Lock()
        self._subscriptions: dict[str, dict[str, Any]] = {}
        self._events: dict[str, dict[str, Any]] = {}
        if not self.database_url:
            return
        self.engine = create_engine(_sync_url(self.database_url), pool_pre_ping=True)
        # In production, Alembic owns schema creation/upgrades (migration 0004).
        if not _is_production_env():
            Base.metadata.create_all(self.engine, tables=_BILLING_TABLES)
        self._session_factory = sessionmaker(self.engine, expire_on_commit=False)

    @property
    def enabled(self) -> bool:
        return self._session_factory is not None

    def get(self, user_id: str) -> dict[str, Any] | None:
        if not self.enabled:
            with self._lock:
                record = self._subscriptions.get(user_id)
                return dict(record) if record is not None else None
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.get(Subscription, user_id)
            return None if row is None else {
                "user_id": row.user_id,
                "provider": row.provider,
                "provider_customer_id": row.provider_customer_id,
                "provider_subscription_id": row.provider_subscription_id,
                "status": row.status,
                "plan": row.plan,
                "current_period_end": row.current_period_end,
                "cancel_at_period_end": row.cancel_at_period_end,
                "last_event_created": row.last_event_created,
            }

    def apply_event(self, event: dict[str, Any], subscription: dict[str, Any]) -> bool:
        """Apply one subscription transition and its event ID atomically.

        Handles duplicate event IDs cleanly under concurrent READ COMMITTED
        transactions (via savepoint + IntegrityError catch) and prevents stale
        out-of-order or old-subscription events from clobbering newer state.
        """
        event_id = str(event["id"])
        event_created = float(event.get("created", 0) or 0.0)
        now = time.time()

        if not self.enabled:
            with self._lock:
                if event_id in self._events:
                    return False
                if len(self._events) >= _MAX_MEMORY_EVENTS:
                    oldest_key = next(iter(self._events))
                    self._events.pop(oldest_key, None)
                self._events[event_id] = dict(event)
                existing = self._subscriptions.get(subscription["user_id"])
                if existing is not None and _should_ignore_transition(
                    existing_sub_id=existing.get("provider_subscription_id"),
                    existing_status=str(existing.get("status") or ""),
                    existing_period_end=float(existing.get("current_period_end") or 0.0),
                    existing_event_created=float(existing.get("last_event_created") or 0.0),
                    incoming_sub_id=subscription.get("provider_subscription_id"),
                    incoming_status=str(subscription.get("status") or ""),
                    incoming_event_created=event_created,
                    now=now,
                ):
                    return False
                updated = dict(subscription)
                prev_created = float(existing.get("last_event_created") or 0.0) if existing else 0.0
                updated["last_event_created"] = max(prev_created, event_created)
                self._subscriptions[subscription["user_id"]] = updated
                return True

        assert self._session_factory is not None
        assert self.engine is not None
        is_pg = self.engine.dialect.name == "postgresql"
        with self._session_factory.begin() as session:
            try:
                with session.begin_nested():
                    session.add(BillingEvent(
                        id=event_id,
                        kind=event["type"],
                        created_at=event_created,
                    ))
                    session.flush()
            except IntegrityError:
                return False

            uid = subscription["user_id"]
            if is_pg:
                row = session.execute(
                    select(Subscription).where(Subscription.user_id == uid).with_for_update()
                ).scalar_one_or_none()
            else:
                row = session.get(Subscription, uid)

            if row is not None and _should_ignore_transition(
                existing_sub_id=row.provider_subscription_id,
                existing_status=str(row.status or ""),
                existing_period_end=float(row.current_period_end or 0.0),
                existing_event_created=float(row.last_event_created or 0.0),
                incoming_sub_id=subscription.get("provider_subscription_id"),
                incoming_status=str(subscription.get("status") or ""),
                incoming_event_created=event_created,
                now=now,
            ):
                # Keep BillingEvent recorded so retries remain idempotent no-ops.
                return False

            if row is None:
                row = Subscription(
                    user_id=uid,
                    provider=subscription["provider"],
                    provider_customer_id=subscription.get("provider_customer_id"),
                    provider_subscription_id=subscription.get("provider_subscription_id"),
                    status=subscription["status"],
                    plan=subscription["plan"],
                    current_period_end=float(subscription["current_period_end"]),
                    cancel_at_period_end=bool(subscription["cancel_at_period_end"]),
                    last_event_created=event_created,
                )
                session.add(row)
            else:
                row.provider = subscription["provider"]
                row.provider_customer_id = subscription.get("provider_customer_id")
                row.provider_subscription_id = subscription.get("provider_subscription_id")
                row.status = subscription["status"]
                row.plan = subscription["plan"]
                row.current_period_end = float(subscription["current_period_end"])
                row.cancel_at_period_end = bool(subscription["cancel_at_period_end"])
                row.last_event_created = max(float(row.last_event_created or 0.0), event_created)
        return True

    def reset(self) -> None:
        if not self.enabled:
            with self._lock:
                self._subscriptions.clear()
                self._events.clear()
            return
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            session.execute(delete(BillingEvent))
            session.execute(delete(Subscription))

    def ping(self) -> str:
        if not self.enabled:
            return "disabled"
        assert self._session_factory is not None
        with self._session_factory() as session:
            session.execute(text("SELECT 1"))
        return "ok"

    def close(self) -> None:
        if self.engine is not None:
            self.engine.dispose()
            self.engine = None
            self._session_factory = None
