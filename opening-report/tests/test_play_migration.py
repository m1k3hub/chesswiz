"""Alembic 0003 additive play-state migration."""
from __future__ import annotations

import os

import pytest

alembic = pytest.importorskip("alembic")
from alembic import command
from alembic.config import Config

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT_LOCATION = os.path.join(PROJECT_ROOT, "db", "migrations")
PLAY_TABLES = {"play_seeks", "play_matches", "play_ratings", "play_reviews"}


def config_for(url: str) -> Config:
    cfg = Config()
    cfg.set_main_option("script_location", SCRIPT_LOCATION)
    cfg.set_main_option("sqlalchemy.url", url)
    return cfg


def test_offline_postgresql_sql_contains_play_schema(monkeypatch, capsys):
    monkeypatch.setenv("DATABASE_URL", "postgresql://user:pass@localhost/scidb")
    command.upgrade(config_for(os.environ["DATABASE_URL"]), "base:head", sql=True)
    out = capsys.readouterr().out
    for table in PLAY_TABLES:
        assert f"CREATE TABLE {table}" in out
    assert "ix_play_matches_participants" in out


def test_additive_upgrade_and_downgrade_preserves_existing_rows(monkeypatch, tmp_path):
    sa = pytest.importorskip("sqlalchemy")
    url = f"sqlite:///{tmp_path}/migration.db"
    monkeypatch.setenv("DATABASE_URL", url)
    cfg = config_for(url)
    command.upgrade(cfg, "0002_workspaces_analysis_jobs")
    engine = sa.create_engine(url)
    try:
        with engine.begin() as conn:
            conn.execute(sa.text("INSERT INTO users (id, name, email, profile) VALUES ('u1', 'Existing', 'e@x', '{}')"))
            conn.execute(sa.text("INSERT INTO jobs (id, job_type, status) VALUES ('j1', 'import', 'complete')"))

        command.upgrade(cfg, "head")
        inspector = sa.inspect(engine)
        assert PLAY_TABLES <= set(inspector.get_table_names())
        assert "ix_play_matches_participants" in {ix["name"] for ix in inspector.get_indexes("play_matches")}
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT name FROM users WHERE id='u1'")).scalar_one() == "Existing"
            assert conn.execute(sa.text("SELECT status FROM jobs WHERE id='j1'")).scalar_one() == "complete"

        command.downgrade(cfg, "0002_workspaces_analysis_jobs")
        assert PLAY_TABLES.isdisjoint(sa.inspect(engine).get_table_names())
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT name FROM users WHERE id='u1'")).scalar_one() == "Existing"
    finally:
        engine.dispose()


def test_revision_ids_fit_alembic_version_column():
    from alembic.script import ScriptDirectory
    cfg = config_for("sqlite:///unused.db")
    revisions = list(ScriptDirectory.from_config(cfg).walk_revisions())
    assert all(len(revision.revision) <= 32 for revision in revisions)


def test_legacy_sqlite_0002_marker_is_normalized(monkeypatch, tmp_path):
    sa = pytest.importorskip("sqlalchemy")
    url = f"sqlite:///{tmp_path}/legacy.db"
    monkeypatch.setenv("DATABASE_URL", url)
    cfg = config_for(url)
    command.upgrade(cfg, "0002_workspaces_analysis_jobs")
    engine = sa.create_engine(url)
    try:
        with engine.begin() as conn:
            conn.execute(sa.text("UPDATE alembic_version SET version_num='0002_workspaces_analysis_jobs_columns'"))
        command.upgrade(cfg, "head")
        with engine.begin() as conn:
            assert conn.execute(sa.text("SELECT version_num FROM alembic_version")).scalar_one() == "0009_puzzle_scale_indexes"
            assert "play_matches" in sa.inspect(conn).get_table_names()
    finally:
        engine.dispose()


def test_models_include_play_schema():
    from db.models import Base
    assert PLAY_TABLES <= set(Base.metadata.tables)
    match = Base.metadata.tables["play_matches"]
    assert {"id", "status", "white_id", "black_id", "payload", "updated_at"} <= set(match.columns.keys())
