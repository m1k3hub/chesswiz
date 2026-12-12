"""Migration 0007: Phase 3 tactical puzzles, puzzle attempts, and Streak/Storm runs.

Additive only: creates `ics_puzzles`, `ics_puzzle_attempts`, and `ics_puzzle_runs`.
Portable across SQLite and PostgreSQL.

Revision ID: 0007_phase3_puzzles
Revises: 0006_phase2_accounts
"""
from alembic import op
import sqlalchemy as sa

revision = "0007_phase3_puzzles"
down_revision = "0006_phase2_accounts"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "ics_puzzles",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("fen", sa.Text, nullable=False),
        sa.Column("moves", sa.Text, nullable=False),
        sa.Column("rating", sa.Integer, nullable=False),
        sa.Column("rating_deviation", sa.Integer, nullable=False, server_default="75"),
        sa.Column("popularity", sa.Integer, nullable=False, server_default="0"),
        sa.Column("nb_plays", sa.Integer, nullable=False, server_default="0"),
        sa.Column("themes", sa.Text, nullable=False, server_default=""),
        sa.Column("opening_tags", sa.Text, nullable=True),
        sa.Column("game_url", sa.Text, nullable=True),
        sa.Column("daily_date", sa.String(16), nullable=True),
    )
    op.create_index("ix_ics_puzzles_rating", "ics_puzzles", ["rating"])
    op.create_index("ix_ics_puzzles_daily_date", "ics_puzzles", ["daily_date"])

    op.create_table(
        "ics_puzzle_attempts",
        sa.Column("id", sa.Integer, primary_key=True, autoincrement=True),
        sa.Column("user_id", sa.String(128), nullable=False),
        sa.Column(
            "puzzle_id",
            sa.String(64),
            sa.ForeignKey("ics_puzzles.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("solved", sa.Boolean, nullable=False),
        sa.Column("rating_before", sa.Integer, nullable=True),
        sa.Column("rating_after", sa.Integer, nullable=True),
        sa.Column("mode", sa.String(24), nullable=False, server_default="rated"),
        sa.Column("time_ms", sa.Integer, nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_puzzle_attempts_user_id", "ics_puzzle_attempts", ["user_id"])
    op.create_index("ix_ics_puzzle_attempts_puzzle_id", "ics_puzzle_attempts", ["puzzle_id"])
    op.create_index("ix_ics_puzzle_attempts_created_at", "ics_puzzle_attempts", ["created_at"])
    op.create_index(
        "ix_ics_puzzle_attempts_user_puzzle",
        "ics_puzzle_attempts",
        ["user_id", "puzzle_id"],
    )
    op.create_index(
        "ix_ics_puzzle_attempts_user_created",
        "ics_puzzle_attempts",
        ["user_id", "created_at"],
    )

    op.create_table(
        "ics_puzzle_runs",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("user_id", sa.String(128), nullable=False),
        sa.Column("mode", sa.String(16), nullable=False),
        sa.Column("score", sa.Integer, nullable=False, server_default="0"),
        sa.Column("best_combo", sa.Integer, nullable=False, server_default="0"),
        sa.Column("solved_count", sa.Integer, nullable=False, server_default="0"),
        sa.Column("mistakes", sa.Integer, nullable=False, server_default="0"),
        sa.Column("started_at", sa.BigInteger, nullable=False),
        sa.Column("finished_at", sa.BigInteger, nullable=True),
        sa.Column("active", sa.Boolean, nullable=False, server_default=sa.text("true")),
    )
    op.create_index("ix_ics_puzzle_runs_user_id", "ics_puzzle_runs", ["user_id"])
    op.create_index("ix_ics_puzzle_runs_mode_score", "ics_puzzle_runs", ["mode", "score"])


def downgrade() -> None:
    op.drop_index("ix_ics_puzzle_runs_mode_score", table_name="ics_puzzle_runs")
    op.drop_index("ix_ics_puzzle_runs_user_id", table_name="ics_puzzle_runs")
    op.drop_table("ics_puzzle_runs")

    op.drop_index("ix_ics_puzzle_attempts_user_created", table_name="ics_puzzle_attempts")
    op.drop_index("ix_ics_puzzle_attempts_user_puzzle", table_name="ics_puzzle_attempts")
    op.drop_index("ix_ics_puzzle_attempts_created_at", table_name="ics_puzzle_attempts")
    op.drop_index("ix_ics_puzzle_attempts_puzzle_id", table_name="ics_puzzle_attempts")
    op.drop_index("ix_ics_puzzle_attempts_user_id", table_name="ics_puzzle_attempts")
    op.drop_table("ics_puzzle_attempts")

    op.drop_index("ix_ics_puzzles_daily_date", table_name="ics_puzzles")
    op.drop_index("ix_ics_puzzles_rating", table_name="ics_puzzles")
    op.drop_table("ics_puzzles")
