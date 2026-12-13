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

    __table_args__ = (
        Index("ix_ics_puzzles_rating_id", "rating", "id"),
    )


class IcsPuzzleThemeCount(Base):
    __tablename__ = "ics_puzzle_theme_counts"

    theme = Column(String(64), primary_key=True)
    count = Column(Integer, nullable=False, default=0)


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


# ---------------------------------------------------------------------------
# Phase 4 (migration 0008_phase4_ics): tournaments, studies, teams, simuls,
# broadcasts, and the fair-play moderation queue. All ids are String(64)
# (uuid4 hex) and all *_at timestamps are BigInteger epoch-milliseconds.
# ---------------------------------------------------------------------------


class IcsTournament(Base):
    __tablename__ = "ics_tournaments"

    id = Column(String(64), primary_key=True)
    name = Column(String(128), nullable=False)
    system = Column(String(16), nullable=False)  # arena | swiss
    variant = Column(String(24), nullable=False, default="standard")
    time_control_json = Column(Text, nullable=False, default="{}")
    rated = Column(Boolean, nullable=False, default=True)
    duration_minutes = Column(Integer, nullable=True)
    nb_rounds = Column(Integer, nullable=True)
    current_round = Column(Integer, nullable=False, default=0)
    status = Column(String(16), nullable=False, default="created", index=True)  # created|started|finished
    berserkable = Column(Boolean, nullable=False, default=True)
    created_by = Column(String(64), nullable=False, index=True)
    starts_at = Column(BigInteger, nullable=True)
    ends_at = Column(BigInteger, nullable=True)
    created_at = Column(BigInteger, nullable=False)


class IcsTournamentPlayer(Base):
    __tablename__ = "ics_tournament_players"

    tournament_id = Column(
        String(64), ForeignKey("ics_tournaments.id", ondelete="CASCADE"), primary_key=True
    )
    user_id = Column(String(64), primary_key=True)
    username = Column(String(64), nullable=False)
    rating = Column(Integer, nullable=False, default=1500)
    score = Column(Float, nullable=False, default=0.0)
    performance = Column(Integer, nullable=True)
    streak = Column(Integer, nullable=False, default=0)
    games_played = Column(Integer, nullable=False, default=0)
    wins = Column(Integer, nullable=False, default=0)
    draws = Column(Integer, nullable=False, default=0)
    losses = Column(Integer, nullable=False, default=0)
    berserk_count = Column(Integer, nullable=False, default=0)
    tiebreak_buchholz = Column(Float, nullable=False, default=0.0)
    tiebreak_sb = Column(Float, nullable=False, default=0.0)
    withdrawn = Column(Boolean, nullable=False, default=False)
    joined_at = Column(BigInteger, nullable=False)

    __table_args__ = (
        Index("ix_ics_tournament_players_user_id", "user_id"),
    )


class IcsTournamentPairing(Base):
    __tablename__ = "ics_tournament_pairings"

    id = Column(String(64), primary_key=True)
    tournament_id = Column(
        String(64), ForeignKey("ics_tournaments.id", ondelete="CASCADE"), nullable=False
    )
    round_number = Column(Integer, nullable=False, default=0)
    match_id = Column(String(64), nullable=True, index=True)
    white_id = Column(String(64), nullable=False)
    black_id = Column(String(64), nullable=True)  # NULL => bye
    white_berserk = Column(Boolean, nullable=False, default=False)
    black_berserk = Column(Boolean, nullable=False, default=False)
    result = Column(String(16), nullable=True)  # 1-0 | 0-1 | 1/2-1/2 | bye | NULL (ongoing)
    created_at = Column(BigInteger, nullable=False)

    __table_args__ = (
        Index("ix_ics_tournament_pairings_tournament_round", "tournament_id", "round_number"),
    )


class IcsStudy(Base):
    __tablename__ = "ics_studies"

    id = Column(String(64), primary_key=True)
    name = Column(String(128), nullable=False)
    description = Column(Text, nullable=False, default="")
    owner_id = Column(String(64), nullable=False, index=True)
    owner_username = Column(String(64), nullable=False)
    visibility = Column(String(16), nullable=False, default="public")
    created_at = Column(BigInteger, nullable=False)
    updated_at = Column(BigInteger, nullable=False)


class IcsStudyChapter(Base):
    __tablename__ = "ics_study_chapters"

    id = Column(String(64), primary_key=True)
    study_id = Column(
        String(64), ForeignKey("ics_studies.id", ondelete="CASCADE"), nullable=False, index=True
    )
    order_index = Column(Integer, nullable=False, default=0)
    name = Column(String(128), nullable=False)
    initial_fen = Column(Text, nullable=True)
    orientation = Column(String(8), nullable=False, default="white")
    pgn = Column(Text, nullable=False, default="")
    nodes_json = Column(Text, nullable=False, default="[]")
    updated_at = Column(BigInteger, nullable=False)


class IcsTeam(Base):
    __tablename__ = "ics_teams"

    id = Column(String(64), primary_key=True)
    slug = Column(String(64), nullable=False, unique=True, index=True)
    name = Column(String(128), nullable=False)
    description = Column(Text, nullable=False, default="")
    leader_id = Column(String(64), nullable=False)
    leader_username = Column(String(64), nullable=False)
    member_count = Column(Integer, nullable=False, default=0)
    created_at = Column(BigInteger, nullable=False)


class IcsTeamMember(Base):
    __tablename__ = "ics_team_members"

    team_id = Column(String(64), ForeignKey("ics_teams.id", ondelete="CASCADE"), primary_key=True)
    user_id = Column(String(64), primary_key=True)
    username = Column(String(64), nullable=False)
    role = Column(String(16), nullable=False, default="member")
    joined_at = Column(BigInteger, nullable=False)

    __table_args__ = (
        Index("ix_ics_team_members_user_id", "user_id"),
    )


class IcsSimul(Base):
    __tablename__ = "ics_simuls"

    id = Column(String(64), primary_key=True)
    name = Column(String(128), nullable=False)
    host_id = Column(String(64), nullable=False, index=True)
    host_username = Column(String(64), nullable=False)
    variant = Column(String(24), nullable=False, default="standard")
    time_control_json = Column(Text, nullable=False, default="{}")
    clock_extra_minutes = Column(Integer, nullable=False, default=0)
    status = Column(String(16), nullable=False, default="open", index=True)
    created_at = Column(BigInteger, nullable=False)


class IcsSimulApplicant(Base):
    __tablename__ = "ics_simul_applicants"

    simul_id = Column(String(64), ForeignKey("ics_simuls.id", ondelete="CASCADE"), primary_key=True)
    user_id = Column(String(64), primary_key=True)
    username = Column(String(64), nullable=False)
    rating = Column(Integer, nullable=False, default=1500)
    status = Column(String(16), nullable=False, default="pending")
    match_id = Column(String(64), nullable=True)
    created_at = Column(BigInteger, nullable=False)


class IcsBroadcast(Base):
    __tablename__ = "ics_broadcasts"

    id = Column(String(64), primary_key=True)
    name = Column(String(128), nullable=False)
    description = Column(Text, nullable=False, default="")
    owner_id = Column(String(64), nullable=False, index=True)
    owner_username = Column(String(64), nullable=False)
    status = Column(String(16), nullable=False, default="created")
    pgn = Column(Text, nullable=False, default="")
    games_json = Column(Text, nullable=False, default="[]")
    created_at = Column(BigInteger, nullable=False)
    updated_at = Column(BigInteger, nullable=False)


class IcsModReport(Base):
    __tablename__ = "ics_mod_reports"

    id = Column(String(64), primary_key=True)
    reporter_id = Column(String(64), nullable=False, index=True)
    reporter_username = Column(String(64), nullable=False)
    target_user_id = Column(String(64), nullable=False, index=True)
    target_username = Column(String(64), nullable=False)
    match_id = Column(String(64), nullable=True)
    category = Column(String(24), nullable=False)
    note = Column(Text, nullable=False, default="")
    status = Column(String(16), nullable=False, default="open", index=True)  # open | resolved
    triage_verdict = Column(String(32), nullable=True)
    triage_confidence = Column(Float, nullable=True)
    triage_source = Column(String(32), nullable=True)
    triage_reasons_json = Column(Text, nullable=True)
    stats_json = Column(Text, nullable=True)
    decision = Column(String(32), nullable=True)
    moderator_id = Column(String(64), nullable=True)
    moderator_note = Column(Text, nullable=True)
    created_at = Column(BigInteger, nullable=False, index=True)
    resolved_at = Column(BigInteger, nullable=True)


# ---------------------------------------------------------------------------
# Phase 5 (migration 0010_phase5_polish): Direct Inbox DMs & Multiplayer
# Puzzle Racer. Portable across SQLite and PostgreSQL.
# ---------------------------------------------------------------------------


class IcsMessage(Base):
    __tablename__ = "ics_messages"

    id = Column(String(64), primary_key=True)
    sender_id = Column(String(64), nullable=False, index=True)
    sender_username = Column(String(64), nullable=False)
    recipient_id = Column(String(64), nullable=False, index=True)
    recipient_username = Column(String(64), nullable=False)
    body = Column(Text, nullable=False)
    read_at = Column(BigInteger, nullable=True)
    created_at = Column(BigInteger, nullable=False, index=True)

    __table_args__ = (
        Index("ix_ics_messages_recipient_read", "recipient_id", "read_at"),
        Index("ix_ics_messages_sender_recipient_created", "sender_id", "recipient_id", "created_at"),
        Index("ix_ics_messages_recipient_sender_created", "recipient_id", "sender_id", "created_at"),
    )


class IcsPuzzleRace(Base):
    __tablename__ = "ics_puzzle_races"

    id = Column(String(64), primary_key=True)
    host_id = Column(String(64), nullable=False, index=True)
    host_username = Column(String(64), nullable=False)
    status = Column(String(16), nullable=False, default="lobby", index=True)  # lobby|countdown|racing|finished
    duration_sec = Column(Integer, nullable=False, default=90)
    is_public = Column(Boolean, nullable=False, default=True)
    puzzle_ids_json = Column(Text, nullable=False, default="[]")
    players_json = Column(Text, nullable=False, default="[]")
    starts_at = Column(BigInteger, nullable=True)
    ends_at = Column(BigInteger, nullable=True)
    created_at = Column(BigInteger, nullable=False, index=True)

    __table_args__ = (
        Index("ix_ics_puzzle_races_status_created", "status", "created_at"),
    )
