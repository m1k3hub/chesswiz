"""Synchronous write-through persistence for Calabar online play.

The existing PlayService/RatingStore APIs are synchronous. This store preserves
that seam while giving each public mutation one SQL transaction. JSON snapshots
keep match + moves + clocks + anti-cheat metadata in the same commit as rating
changes. SQLite and PostgreSQL use the same SQLAlchemy Core operations.
"""
from __future__ import annotations

import json
import os
from typing import Any

from sqlalchemy import create_engine, delete, select, text
from sqlalchemy.orm import sessionmaker

import config
from .models import Base, PlayMatch, PlayRating, PlayReview, PlaySeek

_PLAY_TABLES = [
    PlaySeek.__table__,
    PlayMatch.__table__,
    PlayRating.__table__,
    PlayReview.__table__,
]

DEFAULT_MAX_FINISHED_CACHE = 500


def _is_production_env() -> bool:
    return config.is_production(os.environ.get("SCIDB_ENV", config.SCIDB_ENV))


def _sync_url(url: str) -> str:
    if url.startswith("postgres://"):
        return "postgresql+psycopg2://" + url[len("postgres://"):]
    if url.startswith("postgresql+asyncpg://"):
        return "postgresql+psycopg2://" + url[len("postgresql+asyncpg://"):]
    if url.startswith("postgresql+psycopg://"):
        return "postgresql+psycopg2://" + url[len("postgresql+psycopg://"):]
    if url.startswith("postgresql://"):
        return "postgresql+psycopg2://" + url[len("postgresql://"):]
    return url


class PlayStateStore:
    def __init__(self, database_url: str = "") -> None:
        self.database_url = database_url or os.environ.get("PLAY_DATABASE_URL", "")
        self.engine = None
        self._session_factory = None
        if not self.database_url:
            return
        self.engine = create_engine(_sync_url(self.database_url), pool_pre_ping=True)
        # In production, Alembic owns schema creation/upgrades (migration 0003).
        # Creating tables at import time in production races across workers.
        if not _is_production_env():
            Base.metadata.create_all(self.engine, tables=_PLAY_TABLES)
        self._session_factory = sessionmaker(self.engine, expire_on_commit=False)

    @property
    def enabled(self) -> bool:
        return self._session_factory is not None

    def commit(
        self,
        *,
        seeks: dict[str, dict] | None = None,
        delete_seeks: list[str] | None = None,
        matches: dict[str, dict] | None = None,
        ratings: dict[tuple[str, str], dict] | None = None,
        reviews: list[dict] | None = None,
    ) -> None:
        if not self.enabled:
            return
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            for seek_id, payload in (seeks or {}).items():
                session.merge(PlaySeek(
                    id=seek_id,
                    owner_id=payload["owner"]["id"],
                    payload=json.dumps(payload, separators=(",", ":")),
                ))
            for seek_id in delete_seeks or []:
                row = session.get(PlaySeek, seek_id)
                if row is not None:
                    session.delete(row)
            for match_id, record in (matches or {}).items():
                match = record["match"]
                session.merge(PlayMatch(
                    id=match_id,
                    status=match["status"],
                    white_id=match["white"]["id"],
                    black_id=match["black"]["id"],
                    payload=json.dumps(record, separators=(",", ":")),
                ))
            for (user_id, key), rating in (ratings or {}).items():
                session.merge(PlayRating(
                    user_id=user_id,
                    key=key,
                    r=rating["r"],
                    rd=rating["rd"],
                    vol=rating["vol"],
                ))
            for entry in reviews or []:
                session.add(PlayReview(
                    match_id=entry["matchId"],
                    user_id=entry["userId"],
                    reason=entry["reason"],
                    at=entry["at"],
                ))

    def load(self, *, max_finished: int = DEFAULT_MAX_FINISHED_CACHE) -> dict[str, Any]:
        empty = {"seeks": {}, "records": {}, "ratings": {}, "review_queue": []}
        if not self.enabled:
            return empty
        assert self._session_factory is not None
        with self._session_factory() as session:
            seeks = {
                row.id: json.loads(str(row.payload))
                for row in session.execute(
                    select(PlaySeek).order_by(PlaySeek.created_at.asc(), PlaySeek.id.asc())
                ).scalars().all()
            }
            active_rows = session.execute(
                select(PlayMatch)
                .where(PlayMatch.status != "finished")
                .order_by(PlayMatch.updated_at.asc(), PlayMatch.id.asc())
            ).scalars().all()
            finished_stmt = (
                select(PlayMatch)
                .where(PlayMatch.status == "finished")
                .order_by(PlayMatch.updated_at.desc(), PlayMatch.id.desc())
            )
            if max_finished > 0:
                finished_stmt = finished_stmt.limit(max_finished)
            # Reverse after limiting so oldest->newest insertion puts newest first.
            finished_rows = list(reversed(session.execute(finished_stmt).scalars().all()))
            records = {
                row.id: json.loads(str(row.payload))
                for row in (*finished_rows, *active_rows)
            }
            ratings = {
                (row.user_id, row.key): {"r": row.r, "rd": row.rd, "vol": row.vol}
                for row in session.execute(select(PlayRating)).scalars().all()
            }
            review_queue = [
                {"matchId": row.match_id, "userId": row.user_id, "reason": row.reason, "at": row.at}
                for row in session.execute(select(PlayReview).order_by(PlayReview.id)).scalars().all()
            ]
        return {"seeks": seeks, "records": records, "ratings": ratings, "review_queue": review_queue}

    def load_ratings(self) -> dict[tuple[str, str], dict[str, float]]:
        if not self.enabled:
            return {}
        assert self._session_factory is not None
        with self._session_factory() as session:
            return {
                (row.user_id, row.key): {"r": row.r, "rd": row.rd, "vol": row.vol}
                for row in session.execute(select(PlayRating)).scalars().all()
            }

    def load_match(self, match_id: str) -> dict[str, Any] | None:
        if not self.enabled:
            return None
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.get(PlayMatch, match_id)
            return None if row is None else json.loads(str(row.payload))

    def clear_ratings(self) -> None:
        if self.enabled:
            assert self._session_factory is not None
            with self._session_factory.begin() as session:
                session.execute(delete(PlayRating))

    def reset(self) -> None:
        if not self.enabled:
            return
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            for model in (PlayReview, PlayRating, PlayMatch, PlaySeek):
                session.execute(delete(model))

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
