"""Calabar startup migration runner."""
from __future__ import annotations

import os
import subprocess

import pytest

from scripts.migrate import run_migrations, wait_for_database


def test_migrate_runner_reaches_head(tmp_path, monkeypatch):
    url = f"sqlite:///{tmp_path}/startup.db"
    monkeypatch.setenv("DATABASE_URL", url)
    wait_for_database(url)
    run_migrations(url)
    import sqlalchemy as sa
    engine = sa.create_engine(url)
    try:
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"
    finally:
        engine.dispose()


def test_wait_rejects_missing_database_url():
    with pytest.raises(ValueError):
        run_migrations("")


def test_wait_for_sqlite_is_local(tmp_path):
    wait_for_database(f"sqlite:///{tmp_path}/local.db", timeout_seconds=0.01)


def test_bare_postgres_migration_uses_installed_sync_driver(monkeypatch):
    url = os.environ.get("CALABAR_TEST_POSTGRES_URL", "")
    if not url:
        pytest.skip("set CALABAR_TEST_POSTGRES_URL to a throwaway PostgreSQL database")
    # Do not let a developer's ambient DATABASE_URL redirect this explicit
    # migration target through env.py's documented environment override.
    monkeypatch.setenv("DATABASE_URL", url)
    wait_for_database(url)
    run_migrations(url)
    import sqlalchemy as sa
    engine = sa.create_engine(url)
    try:
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"
    finally:
        engine.dispose()


def test_entrypoint_is_valid_shell():
    result = subprocess.run(["sh", "-n", "scripts/entrypoint.sh"], capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
