#!/usr/bin/env python3
"""Calabar production migration entrypoint.

Wait for PostgreSQL, then apply Alembic migrations before Uvicorn starts.
SQLite URLs are supported for local development and tests without a network wait.
"""
from __future__ import annotations

import os
import socket
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit

from alembic import command
from alembic.config import Config

ROOT = Path(__file__).resolve().parents[1]


def wait_for_database(database_url: str, timeout_seconds: float = 60.0) -> None:
    """Wait for a PostgreSQL TCP endpoint; SQLite needs no network wait."""
    parsed = urlsplit(database_url)
    if parsed.scheme.startswith("sqlite"):
        return
    host = parsed.hostname or "localhost"
    port = parsed.port or 5432
    deadline = time.monotonic() + timeout_seconds
    last_error = None
    while time.monotonic() < deadline:
        try:
            with socket.create_connection((host, port), timeout=2.0):
                return
        except OSError as exc:
            last_error = exc
            time.sleep(0.5)
    raise RuntimeError(f"PostgreSQL did not become reachable within {timeout_seconds:g}s: {last_error}")


def _normalize_sync_url(url: str) -> str:
    if "+asyncpg" in url:
        return url.replace("+asyncpg", "+psycopg2")
    if url.startswith("postgresql+psycopg://"):
        return "postgresql+psycopg2://" + url[len("postgresql+psycopg://"):]
    if url.startswith("postgres://"):
        return "postgresql+psycopg2://" + url[len("postgres://"):]
    if url.startswith("postgresql://"):
        return "postgresql+psycopg2://" + url[len("postgresql://"):]
    if url.startswith("sqlite+aiosqlite://"):
        return "sqlite://" + url[len("sqlite+aiosqlite://"):]
    return url


def run_migrations(database_url: str, script_location: str | None = None) -> None:
    if not database_url:
        raise ValueError("DATABASE_URL is required for production migration")
    cfg = Config()
    cfg.set_main_option("script_location", script_location or str(ROOT / "db" / "migrations"))
    # Escape '%' for ConfigParser interpolation (percent-encoded DB passwords)
    # and mark as explicit so ambient DATABASE_URL cannot redirect another DB.
    cfg.set_main_option("sqlalchemy.url", database_url.replace("%", "%%"))
    cfg.attributes["explicit_url"] = database_url
    command.upgrade(cfg, "head")


def configured_database_urls(environ: dict[str, str] | None = None) -> list[str]:
    """Return unique configured SQL database URLs across main/play/billing stores."""
    env = os.environ if environ is None else environ
    urls: list[str] = []
    seen: set[str] = set()
    for name in ("DATABASE_URL", "PLAY_DATABASE_URL", "BILLING_DATABASE_URL"):
        raw = env.get(name, "").strip()
        if not raw:
            continue
        key = _normalize_sync_url(raw)
        if key not in seen:
            seen.add(key)
            urls.append(raw)
    return urls


def main() -> int:
    urls = configured_database_urls()
    if not urls:
        print("DATABASE_URL is not set; skipping migration", flush=True)
        return 0
    wait_seconds = float(os.environ.get("SCIDB_MIGRATE_WAIT_SECONDS", "60"))
    for url in urls:
        wait_for_database(url, wait_seconds)
        run_migrations(url)
    print(f"Calabar migrations are at head ({len(urls)} database target(s))", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
