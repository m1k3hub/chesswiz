# Alembic configuration for scidb-beta runtime adapter.
#
# Run migrations with:
#   cd opening-report
#   DATABASE_URL=postgresql://user:pass@localhost:5432/scidb \
#   alembic upgrade head
#
# Notes:
#   * Migrations always run on a *synchronous* driver. If DATABASE_URL uses
#     the async runtime driver (``postgresql+asyncpg://``) it is rewritten to
#     the synchronous ``postgresql+psycopg2://`` form here.
#   * ``sqlalchemy.url`` may also be set directly (tests do this); the
#     DATABASE_URL environment variable takes precedence when present.

from alembic import context
from sqlalchemy import engine_from_config, pool, text

import os
import sys

# Make the project root (the directory containing the ``db`` package)
# importable. env.py lives at <root>/db/migrations/env.py, so the project
# root is three directory levels up.
_PROJECT_ROOT = os.path.dirname(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
)
if _PROJECT_ROOT not in sys.path:
    sys.path.insert(0, _PROJECT_ROOT)

from db.models import Base

config = context.config


def _sync_database_url(url: str) -> str:
    """Rewrite async/default PostgreSQL URLs to the installed psycopg2 driver."""
    if "+asyncpg" in url:
        return url.replace("+asyncpg", "+psycopg2")
    if url.startswith("postgresql+psycopg://"):
        return "postgresql+psycopg2://" + url[len("postgresql+psycopg://"):]
    if url.startswith("sqlite+aiosqlite://"):
        return "sqlite://" + url[len("sqlite+aiosqlite://"):]
    if url.startswith("postgres://"):
        return "postgresql+psycopg2://" + url[len("postgres://"):]
    if url.startswith("postgresql://"):
        return "postgresql+psycopg2://" + url[len("postgresql://"):]
    return url


def _escape_configparser_url(url: str) -> str:
    """Escape '%' so ConfigParser interpolation accepts percent-encoded passwords."""
    return url.replace("%", "%%")


# Precedence:
#   1. Explicit programmatic target (`config.attributes["explicit_url"]`, e.g. migrate.py)
#   2. DATABASE_URL environment variable (CLI `alembic upgrade head`)
#   3. sqlalchemy.url already set on the Alembic Config
explicit_url = config.attributes.get("explicit_url") or ""
database_url = explicit_url or os.environ.get("DATABASE_URL", "")
if database_url:
    config.set_main_option("sqlalchemy.url", _escape_configparser_url(_sync_database_url(database_url)))
else:
    configured = config.get_main_option("sqlalchemy.url")
    if configured:
        config.set_main_option("sqlalchemy.url", _escape_configparser_url(_sync_database_url(configured)))

target_metadata = Base.metadata

# Alembic's default version_num column is VARCHAR(32). The original long
# 0002 identifier worked in SQLite but could not be written by PostgreSQL.
# Normalize only that version marker before Alembic computes its current head.
_LEGACY_0002 = "0002_workspaces_analysis_jobs_columns"
_CURRENT_0002 = "0002_workspaces_analysis_jobs"


def _normalize_legacy_revision(connection) -> None:
    try:
        current = connection.execute(text("SELECT version_num FROM alembic_version")).scalar_one_or_none()
    except Exception:
        # A fresh database has no version table. Roll back the failed probe so
        # PostgreSQL/SQLite both start Alembic with a clean transaction.
        connection.rollback()
        return
    # Close the autobegun SELECT transaction before Alembic starts its own.
    connection.commit()
    if current == _LEGACY_0002:
        with connection.begin():
            connection.execute(
                text("UPDATE alembic_version SET version_num = :current WHERE version_num = :legacy"),
                {"current": _CURRENT_0002, "legacy": _LEGACY_0002},
            )


def run_migrations_offline() -> None:
    url = config.get_main_option("sqlalchemy.url")
    context.configure(
        url=url,
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
    )
    with context.begin_transaction():
        context.run_migrations()


_MIGRATION_ADVISORY_LOCK_KEY = 728391042


def run_migrations_online() -> None:
    connectable = engine_from_config(
        config.get_section(config.config_ini_section, {}),
        prefix="sqlalchemy.",
        poolclass=pool.NullPool,
    )
    with connectable.connect() as connection:
        is_pg = connection.dialect.name == "postgresql"
        if is_pg:
            connection.execute(text("SELECT pg_advisory_lock(:key)"), {"key": _MIGRATION_ADVISORY_LOCK_KEY})
            connection.commit()
        try:
            _normalize_legacy_revision(connection)
            context.configure(connection=connection, target_metadata=target_metadata)
            with context.begin_transaction():
                context.run_migrations()
        finally:
            if is_pg:
                try:
                    connection.execute(text("SELECT pg_advisory_unlock(:key)"), {"key": _MIGRATION_ADVISORY_LOCK_KEY})
                    connection.commit()
                except Exception:
                    pass


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
