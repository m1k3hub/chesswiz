"""SQLAlchemy ORM models for PostgreSQL persistence.

Tables:
  - databases  : chess databases (id, name, format, games, read_only)
  - games      : game summaries (id, database_id, white, black, elo, eco, ...)
  - users      : user records (id, name, email, profile)
  - audit_logs : audit trail (id, action, details, user_id, ip, route, ts)
  - jobs       : long-running job records (id, type, status, progress, payload)
  - analysis   : engine-analysis records keyed by job_id (durable shadow of
                 the Redis live store)
  - workspaces : saved workspace layouts (id, user_id, name, layout, share)

Schema is owned by Alembic migrations (db/migrations/versions). The models
here must stay in sync with the migrations; ``Base.metadata.create_all`` is
only used as a development convenience when no migration has been applied.
"""

from __future__ import annotations

from sqlalchemy import (
    BigInteger,
    Boolean,
    Column,
    DateTime,
    Float,
    ForeignKey,
    Integer,
    Index,
    String,
    Text,
    func,
)
from sqlalchemy.orm import DeclarativeBase, relationship


class Base(DeclarativeBase):
    pass


class Database(Base):
    __tablename__ = "databases"

    id = Column(String(64), primary_key=True)
    name = Column(String(256), nullable=False)
    format = Column(String(16), nullable=False, default="PGN")
    games = Column(Integer, nullable=False, default=0)
    read_only = Column(Boolean, nullable=False, default=False)

    games_rel = relationship("Game", back_populates="database_rel", cascade="all, delete-orphan")


class Game(Base):
    __tablename__ = "games"

    id = Column(String(128), primary_key=True)
    database_id = Column(String(64), ForeignKey("databases.id"), nullable=False)
    white = Column(String(256), nullable=False)
    white_elo = Column(Integer, nullable=False, default=0)
    black = Column(String(256), nullable=False)
    black_elo = Column(Integer, nullable=False, default=0)
    event = Column(String(256), default="")
    site = Column(String(256), default="")
    date = Column(String(16), default="")
    result = Column(String(16), default="")
    eco = Column(String(8), default="")

    database_rel = relationship("Database", back_populates="games_rel")


class User(Base):
    __tablename__ = "users"

    id = Column(String(128), primary_key=True)
    name = Column(String(256), default="")
    email = Column(String(256), default="")
    profile = Column(Text, default="{}")


class AuditLog(Base):
    __tablename__ = "audit_logs"

    id = Column(String(64), primary_key=True)
    action = Column(String(64), nullable=False)
    details = Column(Text, default="{}")
    timestamp = Column(Float, nullable=False)
    # Added in migration 0002 (all nullable for backward compatibility)
    user_id = Column(String(128), nullable=True)
    ip = Column(String(64), nullable=True)
    route = Column(String(256), nullable=True)


class Job(Base):
    __tablename__ = "jobs"

    id = Column(String(128), primary_key=True)
    job_type = Column(String(32), nullable=False)
    status = Column(String(16), nullable=False, default="pending")
    progress = Column(Integer, default=0)
    total = Column(Integer, default=100)
    database_id = Column(String(64), nullable=True)
    created_at = Column(DateTime, server_default=func.now())
    # Added in migration 0002
    payload = Column(Text, default="{}")
    result = Column(Text, nullable=True)
    error = Column(Text, nullable=True)
    user_id = Column(String(128), nullable=True)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class Analysis(Base):
    """Durable shadow of an engine-analysis record (live copy lives in Redis)."""

    __tablename__ = "analysis"

    job_id = Column(String(128), primary_key=True)
    payload = Column(Text, default="{}")
    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class Workspace(Base):
    __tablename__ = "workspaces"

    id = Column(String(128), primary_key=True)
    user_id = Column(String(128), nullable=True, index=True)
    name = Column(String(256), default="")
    layout = Column(Text, default="{}")
    share_token = Column(String(64), nullable=True, unique=True)
    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class PlaySeek(Base):
    __tablename__ = "play_seeks"

    id = Column(String(64), primary_key=True)
    owner_id = Column(String(128), nullable=False, index=True)
    payload = Column(Text, nullable=False)
    created_at = Column(DateTime, server_default=func.now())


class PlayMatch(Base):
    __tablename__ = "play_matches"

    id = Column(String(64), primary_key=True)
    status = Column(String(16), nullable=False, index=True)
    white_id = Column(String(128), nullable=False)
    black_id = Column(String(128), nullable=False)
    payload = Column(Text, nullable=False)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())

    __table_args__ = (
        Index("ix_play_matches_participants", "white_id", "black_id"),
        Index("ix_play_matches_black_id", "black_id"),
    )


class PlayRating(Base):
    __tablename__ = "play_ratings"

    user_id = Column(String(128), primary_key=True)
    key = Column(String(64), primary_key=True)
    r = Column(Float, nullable=False)
    rd = Column(Float, nullable=False)
    vol = Column(Float, nullable=False)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class PlayReview(Base):
    __tablename__ = "play_reviews"

    id = Column(Integer, primary_key=True, autoincrement=True)
    match_id = Column(String(64), nullable=False, index=True)
    user_id = Column(String(128), nullable=False)
    reason = Column(String(64), nullable=False)
    at = Column(Float, nullable=False)


class PlayChallenge(Base):
    __tablename__ = "play_challenges"

    id = Column(String(64), primary_key=True)
    challenger_id = Column(String(128), nullable=False, index=True)
    status = Column(String(16), nullable=False, index=True)
    payload = Column(Text, nullable=False)
    expires_at = Column(Float, nullable=False, index=True)
    created_at = Column(DateTime, server_default=func.now())


class PlayGameReview(Base):
    __tablename__ = "play_game_reviews"

    match_id = Column(String(64), primary_key=True)
    status = Column(String(16), nullable=False, index=True)
    payload_json = Column(Text, nullable=False)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class Subscription(Base):
    __tablename__ = "subscriptions"

    user_id = Column(String(128), primary_key=True)
    provider = Column(String(32), nullable=False, default="stripe")
    provider_customer_id = Column(String(128), nullable=True, index=True)
    provider_subscription_id = Column(String(128), nullable=True, unique=True)
    status = Column(String(24), nullable=False, default="incomplete")
    plan = Column(String(64), nullable=False, default="monthly")
    current_period_end = Column(Float, nullable=False, default=0.0)
    cancel_at_period_end = Column(Boolean, nullable=False, default=False)
    last_event_created = Column(Float, nullable=False, default=0.0)
    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class BillingEvent(Base):
    __tablename__ = "billing_events"

    id = Column(String(128), primary_key=True)
    kind = Column(String(64), nullable=False)
    created_at = Column(Float, nullable=False)


class IcsUser(Base):
    __tablename__ = "ics_users"

    id = Column(String(64), primary_key=True)
    username = Column(String(32), nullable=False)
    username_lower = Column(String(32), nullable=False, unique=True, index=True)
    display_name = Column(String(64), nullable=False)
    email = Column(String(256), nullable=True)
    password_hash = Column(Text, nullable=False)
    bio = Column(Text, nullable=False, default="")
    country = Column(String(8), nullable=True)
    title = Column(String(16), nullable=True)
    created_at = Column(BigInteger, nullable=False)
    last_seen_at = Column(BigInteger, nullable=False)


class IcsSession(Base):
    __tablename__ = "ics_sessions"

    # Stores ONLY the SHA-256 hex digest of the raw session cookie token.
    id = Column(String(64), primary_key=True)
    user_id = Column(String(64), ForeignKey("ics_users.id", ondelete="CASCADE"), nullable=False, index=True)
    csrf_token = Column(String(64), nullable=False)
    created_at = Column(BigInteger, nullable=False)
    expires_at = Column(BigInteger, nullable=False, index=True)
    user_agent = Column(String(256), nullable=True)
    ip = Column(String(64), nullable=True)


class IcsFollow(Base):
    __tablename__ = "ics_follows"

    follower_id = Column(String(64), ForeignKey("ics_users.id", ondelete="CASCADE"), primary_key=True)
    target_id = Column(String(64), ForeignKey("ics_users.id", ondelete="CASCADE"), primary_key=True)
    created_at = Column(BigInteger, nullable=False)

    __table_args__ = (
        Index("ix_ics_follows_target_id", "target_id"),
    )


class PlayPerfRating(Base):
    __tablename__ = "play_perf_ratings"

    user_id = Column(String(128), primary_key=True)
    perf = Column(String(24), primary_key=True)
    rating = Column(Float, nullable=False, default=1500.0)
    rd = Column(Float, nullable=False, default=350.0)
    vol = Column(Float, nullable=False, default=0.06)
    games = Column(Integer, nullable=False, default=0)
    wins = Column(Integer, nullable=False, default=0)
    losses = Column(Integer, nullable=False, default=0)
    draws = Column(Integer, nullable=False, default=0)
    updated_at = Column(BigInteger, nullable=False)

    __table_args__ = (
        Index("ix_play_perf_ratings_perf_rating", "perf", "rating"),
    )


class PlayRatingHistory(Base):
    __tablename__ = "play_rating_history"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False)
    perf = Column(String(24), nullable=False)
    rating = Column(Float, nullable=False)
    rd = Column(Float, nullable=False)
    match_id = Column(String(64), nullable=True)
    recorded_at = Column(BigInteger, nullable=False)

    __table_args__ = (
        Index("ix_play_rating_history_user_perf_time", "user_id", "perf", "recorded_at"),
    )


class PlayUserGame(Base):
    __tablename__ = "play_user_games"

    match_id = Column(String(64), primary_key=True)
    user_id = Column(String(128), primary_key=True)
    opponent_id = Column(String(128), nullable=False)
    opponent_name = Column(String(128), nullable=False)
    perf = Column(String(24), nullable=False)
    variant = Column(String(24), nullable=False)
    rated = Column(Boolean, nullable=False, default=False)
    color = Column(String(8), nullable=False)
    result = Column(String(16), nullable=False)
    outcome = Column(String(16), nullable=False)
    moves_count = Column(Integer, nullable=False, default=0)
    eco = Column(String(16), nullable=False, default="")
    opening = Column(String(256), nullable=False, default="")
    white_rating = Column(Integer, nullable=True)
    black_rating = Column(Integer, nullable=True)
    created_at = Column(BigInteger, nullable=False)
    finished_at = Column(BigInteger, nullable=False)

    __table_args__ = (
        Index("ix_play_user_games_user_finished", "user_id", "finished_at"),
        Index("ix_play_user_games_user_perf", "user_id", "perf", "finished_at"),
    )


class IcsPuzzle(Base):
    __tablename__ = "ics_puzzles"

    id = Column(String(64), primary_key=True)
    fen = Column(Text, nullable=False)
    moves = Column(Text, nullable=False)
    rating = Column(Integer, nullable=False, index=True)
    rating_deviation = Column(Integer, nullable=False, default=75)
    popularity = Column(Integer, nullable=False, default=0)
    nb_plays = Column(Integer, nullable=False, default=0)
    themes = Column(Text, nullable=False, default="")
    opening_tags = Column(Text, nullable=True)
    game_url = Column(Text, nullable=True)
    daily_date = Column(String(16), nullable=True, index=True)


class IcsPuzzleAttempt(Base):
    __tablename__ = "ics_puzzle_attempts"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, index=True)
    puzzle_id = Column(
        String(64),
        ForeignKey("ics_puzzles.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    solved = Column(Boolean, nullable=False)
    rating_before = Column(Integer, nullable=True)
    rating_after = Column(Integer, nullable=True)
    mode = Column(String(24), nullable=False, default="rated")
    time_ms = Column(Integer, nullable=True)
    created_at = Column(BigInteger, nullable=False, index=True)

    __table_args__ = (
        Index("ix_ics_puzzle_attempts_user_puzzle", "user_id", "puzzle_id"),
        Index("ix_ics_puzzle_attempts_user_created", "user_id", "created_at"),
    )


class IcsPuzzleRun(Base):
    __tablename__ = "ics_puzzle_runs"

    id = Column(String(64), primary_key=True)
    user_id = Column(String(128), nullable=False, index=True)
    mode = Column(String(16), nullable=False)
    score = Column(Integer, nullable=False, default=0)
    best_combo = Column(Integer, nullable=False, default=0)
    solved_count = Column(Integer, nullable=False, default=0)
    mistakes = Column(Integer, nullable=False, default=0)
    started_at = Column(BigInteger, nullable=False)
    finished_at = Column(BigInteger, nullable=True)
    active = Column(Boolean, nullable=False, default=True)

    __table_args__ = (
        Index("ix_ics_puzzle_runs_mode_score", "mode", "score"),
    )
