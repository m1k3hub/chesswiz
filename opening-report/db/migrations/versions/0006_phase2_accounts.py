"""Migration 0006: Phase 2 first-party accounts, sessions, social follows, per-speed ratings, history, and game index.

Additive only: creates `ics_users`, `ics_sessions`, `ics_follows`,
`play_perf_ratings`, `play_rating_history`, and `play_user_games`.
Portable across SQLite and PostgreSQL.

Revision ID: 0006_phase2_accounts
Revises: 0005_phase1_ics
"""
from alembic import op
import sqlalchemy as sa

revision = "0006_phase2_accounts"
down_revision = "0005_phase1_ics"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "ics_users",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("username", sa.String(32), nullable=False),
        sa.Column("username_lower", sa.String(32), nullable=False),
        sa.Column("display_name", sa.String(64), nullable=False),
        sa.Column("email", sa.String(256), nullable=True),
        sa.Column("password_hash", sa.Text, nullable=False),
        sa.Column("bio", sa.Text, nullable=False, server_default=""),
        sa.Column("country", sa.String(8), nullable=True),
        sa.Column("title", sa.String(16), nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
        sa.Column("last_seen_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_users_username_lower", "ics_users", ["username_lower"], unique=True)

    op.create_table(
        "ics_sessions",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column(
            "user_id",
            sa.String(64),
            sa.ForeignKey("ics_users.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("csrf_token", sa.String(64), nullable=False),
        sa.Column("created_at", sa.BigInteger, nullable=False),
        sa.Column("expires_at", sa.BigInteger, nullable=False),
        sa.Column("user_agent", sa.String(256), nullable=True),
        sa.Column("ip", sa.String(64), nullable=True),
    )
    op.create_index("ix_ics_sessions_user_id", "ics_sessions", ["user_id"])
    op.create_index("ix_ics_sessions_expires_at", "ics_sessions", ["expires_at"])

    op.create_table(
        "ics_follows",
        sa.Column(
            "follower_id",
            sa.String(64),
            sa.ForeignKey("ics_users.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column(
            "target_id",
            sa.String(64),
            sa.ForeignKey("ics_users.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_follows_target_id", "ics_follows", ["target_id"])

    op.create_table(
        "play_perf_ratings",
        sa.Column("user_id", sa.String(128), primary_key=True),
        sa.Column("perf", sa.String(24), primary_key=True),
        sa.Column("rating", sa.Float, nullable=False, server_default="1500.0"),
        sa.Column("rd", sa.Float, nullable=False, server_default="350.0"),
        sa.Column("vol", sa.Float, nullable=False, server_default="0.06"),
        sa.Column("games", sa.Integer, nullable=False, server_default="0"),
        sa.Column("wins", sa.Integer, nullable=False, server_default="0"),
        sa.Column("losses", sa.Integer, nullable=False, server_default="0"),
        sa.Column("draws", sa.Integer, nullable=False, server_default="0"),
        sa.Column("updated_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_play_perf_ratings_perf_rating", "play_perf_ratings", ["perf", "rating"])

    op.create_table(
        "play_rating_history",
        sa.Column("id", sa.Integer, primary_key=True, autoincrement=True),
        sa.Column("user_id", sa.String(128), nullable=False),
        sa.Column("perf", sa.String(24), nullable=False),
        sa.Column("rating", sa.Float, nullable=False),
        sa.Column("rd", sa.Float, nullable=False),
        sa.Column("match_id", sa.String(64), nullable=True),
        sa.Column("recorded_at", sa.BigInteger, nullable=False),
    )
    op.create_index(
        "ix_play_rating_history_user_perf_time",
        "play_rating_history",
        ["user_id", "perf", "recorded_at"],
    )

    op.create_table(
        "play_user_games",
        sa.Column("match_id", sa.String(64), primary_key=True),
        sa.Column("user_id", sa.String(128), primary_key=True),
        sa.Column("opponent_id", sa.String(128), nullable=False),
        sa.Column("opponent_name", sa.String(128), nullable=False),
        sa.Column("perf", sa.String(24), nullable=False),
        sa.Column("variant", sa.String(24), nullable=False),
        sa.Column("rated", sa.Boolean, nullable=False, server_default=sa.text("false")),
        sa.Column("color", sa.String(8), nullable=False),
        sa.Column("result", sa.String(16), nullable=False),
        sa.Column("outcome", sa.String(16), nullable=False),
        sa.Column("moves_count", sa.Integer, nullable=False, server_default="0"),
        sa.Column("eco", sa.String(16), nullable=False, server_default=""),
        sa.Column("opening", sa.String(256), nullable=False, server_default=""),
        sa.Column("white_rating", sa.Integer, nullable=True),
        sa.Column("black_rating", sa.Integer, nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
        sa.Column("finished_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_play_user_games_user_finished", "play_user_games", ["user_id", "finished_at"])
    op.create_index("ix_play_user_games_user_perf", "play_user_games", ["user_id", "perf", "finished_at"])


def downgrade() -> None:
    op.drop_index("ix_play_user_games_user_perf", table_name="play_user_games")
    op.drop_index("ix_play_user_games_user_finished", table_name="play_user_games")
    op.drop_table("play_user_games")

    op.drop_index("ix_play_rating_history_user_perf_time", table_name="play_rating_history")
    op.drop_table("play_rating_history")

    op.drop_index("ix_play_perf_ratings_perf_rating", table_name="play_perf_ratings")
    op.drop_table("play_perf_ratings")

    op.drop_index("ix_ics_follows_target_id", table_name="ics_follows")
    op.drop_table("ics_follows")

    op.drop_index("ix_ics_sessions_expires_at", table_name="ics_sessions")
    op.drop_index("ix_ics_sessions_user_id", table_name="ics_sessions")
    op.drop_table("ics_sessions")

    op.drop_index("ix_ics_users_username_lower", table_name="ics_users")
    op.drop_table("ics_users")
