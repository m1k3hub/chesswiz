"""Migration 0003: durable online-play state.

Additive only: seeks, complete match snapshots, Glicko-2 ratings, and the
anti-cheat review queue. Existing application records are not modified.

Revision ID: 0003_play_state
Revises: 0002_workspaces_analysis_jobs
"""
from alembic import op
import sqlalchemy as sa

revision = "0003_play_state"
down_revision = "0002_workspaces_analysis_jobs"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "play_seeks",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("owner_id", sa.String(128), nullable=False),
        sa.Column("payload", sa.Text, nullable=False),
        sa.Column("created_at", sa.DateTime, server_default=sa.func.now()),
    )
    op.create_index("ix_play_seeks_owner_id", "play_seeks", ["owner_id"])

    op.create_table(
        "play_matches",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("status", sa.String(16), nullable=False),
        sa.Column("white_id", sa.String(128), nullable=False),
        sa.Column("black_id", sa.String(128), nullable=False),
        sa.Column("payload", sa.Text, nullable=False),
        sa.Column("updated_at", sa.DateTime, server_default=sa.func.now()),
    )
    op.create_index("ix_play_matches_status", "play_matches", ["status"])
    op.create_index("ix_play_matches_participants", "play_matches", ["white_id", "black_id"])
    op.create_index("ix_play_matches_black_id", "play_matches", ["black_id"])

    op.create_table(
        "play_ratings",
        sa.Column("user_id", sa.String(128), primary_key=True),
        sa.Column("key", sa.String(64), primary_key=True),
        sa.Column("r", sa.Float, nullable=False),
        sa.Column("rd", sa.Float, nullable=False),
        sa.Column("vol", sa.Float, nullable=False),
        sa.Column("updated_at", sa.DateTime, server_default=sa.func.now()),
    )

    op.create_table(
        "play_reviews",
        sa.Column("id", sa.Integer, primary_key=True, autoincrement=True),
        sa.Column("match_id", sa.String(64), nullable=False),
        sa.Column("user_id", sa.String(128), nullable=False),
        sa.Column("reason", sa.String(64), nullable=False),
        sa.Column("at", sa.Float, nullable=False),
    )
    op.create_index("ix_play_reviews_match_id", "play_reviews", ["match_id"])


def downgrade() -> None:
    op.drop_index("ix_play_reviews_match_id", table_name="play_reviews")
    op.drop_table("play_reviews")
    op.drop_table("play_ratings")
    op.drop_index("ix_play_matches_black_id", table_name="play_matches")
    op.drop_index("ix_play_matches_participants", table_name="play_matches")
    op.drop_index("ix_play_matches_status", table_name="play_matches")
    op.drop_table("play_matches")
    op.drop_index("ix_play_seeks_owner_id", table_name="play_seeks")
    op.drop_table("play_seeks")
