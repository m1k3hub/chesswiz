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

from sqlalchemy import create_engine, delete, inspect as sa_inspect, select, text
from sqlalchemy.orm import sessionmaker

import config
from .models import (
    Base,
    IcsFollow,
    IcsSession,
    IcsUser,
    PlayChallenge,
    PlayGameReview,
    PlayMatch,
    PlayPerfRating,
    PlayRating,
    PlayRatingHistory,
    PlayReview,
    PlaySeek,
    PlayUserGame,
)

_PLAY_TABLES = [
    PlaySeek.__table__,
    PlayMatch.__table__,
    PlayRating.__table__,
    PlayReview.__table__,
    PlayChallenge.__table__,
    PlayGameReview.__table__,
]

_ACCOUNT_AND_PERF_TABLES = [
    IcsUser.__table__,
    IcsSession.__table__,
    IcsFollow.__table__,
    PlayPerfRating.__table__,
    PlayRatingHistory.__table__,
    PlayUserGame.__table__,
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
    if url.startswith("sqlite+aiosqlite://"):
        return "sqlite://" + url[len("sqlite+aiosqlite://"):]
    return url


sync_url = _sync_url


class PlayStateStore:
    def __init__(self, database_url: str = "") -> None:
        self.database_url = database_url or os.environ.get("PLAY_DATABASE_URL", "")
        self.engine = None
        self._session_factory = None
        self._mem_challenges: dict[str, dict[str, Any]] = {}
        self._mem_game_reviews: dict[str, dict[str, Any]] = {}
        if not self.database_url:
            return
        self.engine = create_engine(_sync_url(self.database_url), pool_pre_ping=True)
        # In production, Alembic owns schema creation/upgrades (migrations 0003/0005/0006).
        # Creating tables at import time in production races across workers.
        if not _is_production_env():
            Base.metadata.create_all(self.engine, tables=[*_PLAY_TABLES, *_ACCOUNT_AND_PERF_TABLES])
        self._session_factory = sessionmaker(self.engine, expire_on_commit=False)

    @property
    def enabled(self) -> bool:
        return self._session_factory is not None

    @property
    def session_factory(self):
        return self._session_factory

    def commit(
        self,
        *,
        seeks: dict[str, dict] | None = None,
        delete_seeks: list[str] | None = None,
        matches: dict[str, dict] | None = None,
        ratings: dict[tuple[str, str], dict] | None = None,
        reviews: list[dict] | None = None,
        challenges: dict[str, dict] | None = None,
        delete_challenges: list[str] | None = None,
    ) -> None:
        if not self.enabled:
            for cid, ch in (challenges or {}).items():
                self._mem_challenges[cid] = dict(ch)
            for cid in delete_challenges or []:
                self._mem_challenges.pop(cid, None)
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
            for challenge_id, payload in (challenges or {}).items():
                session.merge(PlayChallenge(
                    id=challenge_id,
                    challenger_id=payload["challenger"]["id"],
                    status=payload["status"],
                    payload=json.dumps(payload, separators=(",", ":")),
                    expires_at=float(payload["expiresAt"]),
                ))
            for challenge_id in delete_challenges or []:
                row = session.get(PlayChallenge, challenge_id)
                if row is not None:
                    session.delete(row)

    def load(self, *, max_finished: int = DEFAULT_MAX_FINISHED_CACHE) -> dict[str, Any]:
        empty = {
            "seeks": {},
            "records": {},
            "ratings": {},
            "review_queue": [],
            "challenges": dict(self._mem_challenges),
        }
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
            challenges = {
                row.id: json.loads(str(row.payload))
                for row in session.execute(
                    select(PlayChallenge).order_by(PlayChallenge.created_at.asc(), PlayChallenge.id.asc())
                ).scalars().all()
            }
        return {
            "seeks": seeks,
            "records": records,
            "ratings": ratings,
            "review_queue": review_queue,
            "challenges": challenges,
        }

    def save_challenge(self, challenge: dict[str, Any]) -> None:
        challenge_id = challenge["id"]
        if not self.enabled:
            self._mem_challenges[challenge_id] = dict(challenge)
            return
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            session.merge(PlayChallenge(
                id=challenge_id,
                challenger_id=challenge["challenger"]["id"],
                status=challenge["status"],
                payload=json.dumps(challenge, separators=(",", ":")),
                expires_at=float(challenge["expiresAt"]),
            ))

    def delete_challenge(self, challenge_id: str) -> None:
        if not self.enabled:
            self._mem_challenges.pop(challenge_id, None)
            return
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            row = session.get(PlayChallenge, challenge_id)
            if row is not None:
                session.delete(row)

    def load_challenges(self) -> dict[str, dict[str, Any]]:
        if not self.enabled:
            return {k: dict(v) for k, v in self._mem_challenges.items()}
        assert self._session_factory is not None
        with self._session_factory() as session:
            return {
                row.id: json.loads(str(row.payload))
                for row in session.execute(
                    select(PlayChallenge).order_by(PlayChallenge.created_at.asc(), PlayChallenge.id.asc())
                ).scalars().all()
            }

    def save_game_review(self, match_id: str, status: str, payload: dict[str, Any]) -> None:
        doc = dict(payload)
        doc["status"] = status
        doc.setdefault("matchId", match_id)
        if not self.enabled:
            self._mem_game_reviews[match_id] = doc
            return
        assert self._session_factory is not None
        with self._session_factory.begin() as session:
            session.merge(PlayGameReview(
                match_id=match_id,
                status=status,
                payload_json=json.dumps(doc, separators=(",", ":")),
            ))

    def get_game_review(self, match_id: str) -> dict[str, Any] | None:
        if not self.enabled:
            doc = self._mem_game_reviews.get(match_id)
            return dict(doc) if doc is not None else None
        assert self._session_factory is not None
        with self._session_factory() as session:
            row = session.get(PlayGameReview, match_id)
            if row is None:
                return None
            doc = json.loads(str(row.payload_json))
            if isinstance(doc, dict):
                doc.setdefault("status", row.status)
                doc.setdefault("matchId", row.match_id)
                return doc
            return {"status": row.status, "matchId": row.match_id}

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
        self._mem_challenges.clear()
        self._mem_game_reviews.clear()
        if not self.enabled:
            return
        assert self._session_factory is not None
        assert self.engine is not None
        existing = set(sa_inspect(self.engine).get_table_names())
        with self._session_factory.begin() as session:
            for model in (
                PlayUserGame,
                PlayRatingHistory,
                PlayPerfRating,
                PlayGameReview,
                PlayChallenge,
                PlayReview,
                PlayRating,
                PlayMatch,
                PlaySeek,
            ):
                if model.__tablename__ in existing:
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
