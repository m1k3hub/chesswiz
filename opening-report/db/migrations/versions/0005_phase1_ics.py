"""Migration 0005: Phase 1 ICS friend challenges and post-game computer reviews.

Additive only: creates `play_challenges` (direct friend challenge links with
15-min TTL) and `play_game_reviews` (persisted Stockfish post-game review
results keyed by `match_id`).

Revision ID: 0005_phase1_ics
Revises: 0004_billing
"""
from alembic import op
import sqlalchemy as sa

revision = "0005_phase1_ics"
down_revision = "0004_billing"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "play_challenges",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("challenger_id", sa.String(128), nullable=False),
        sa.Column("status", sa.String(16), nullable=False),
        sa.Column("payload", sa.Text, nullable=False),
        sa.Column("expires_at", sa.Float, nullable=False),
        sa.Column("created_at", sa.DateTime, server_default=sa.func.now()),
    )
    op.create_index("ix_play_challenges_challenger_id", "play_challenges", ["challenger_id"])
    op.create_index("ix_play_challenges_status", "play_challenges", ["status"])
    op.create_index("ix_play_challenges_expires_at", "play_challenges", ["expires_at"])

    op.create_table(
        "play_game_reviews",
        sa.Column("match_id", sa.String(64), primary_key=True),
        sa.Column("status", sa.String(16), nullable=False),
        sa.Column("payload_json", sa.Text, nullable=False),
        sa.Column("updated_at", sa.DateTime, server_default=sa.func.now()),
    )
    op.create_index("ix_play_game_reviews_status", "play_game_reviews", ["status"])


def downgrade() -> None:
    op.drop_index("ix_play_game_reviews_status", table_name="play_game_reviews")
    op.drop_table("play_game_reviews")
    op.drop_index("ix_play_challenges_expires_at", table_name="play_challenges")
    op.drop_index("ix_play_challenges_status", table_name="play_challenges")
    op.drop_index("ix_play_challenges_challenger_id", table_name="play_challenges")
    op.drop_table("play_challenges")
