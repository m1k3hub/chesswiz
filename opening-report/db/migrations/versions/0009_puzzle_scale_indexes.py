"""Migration 0009: Puzzle 5M-row scale indexes & precomputed theme counts table.

Additive only:
  - Creates `ics_puzzle_theme_counts` so `GET /api/puzzles/themes` is O(distinct themes) (<5ms)
    instead of scanning millions of rows in `ics_puzzles`.
  - Adds composite B-tree index `ix_ics_puzzles_rating_id` on `ics_puzzles (rating, id)` for
    O(log N) keyset/random-pivot puzzle selection in `/api/puzzles/next`, `/api/puzzles/daily`,
    and Streak/Storm runs.
  - On PostgreSQL only, adds GIN full-text index `ix_ics_puzzles_themes_tsv` on
    `to_tsvector('simple', themes)` so themed queries filter exact tokens instantly.

Revision ID: 0009_puzzle_scale_indexes
Revises: 0008_phase4_ics
"""
from alembic import op
import sqlalchemy as sa

revision = "0009_puzzle_scale_indexes"
down_revision = "0008_phase4_ics"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "ics_puzzle_theme_counts",
        sa.Column("theme", sa.String(64), primary_key=True),
        sa.Column("count", sa.Integer, nullable=False, server_default="0"),
    )
    op.create_index("ix_ics_puzzles_rating_id", "ics_puzzles", ["rating", "id"])

    if op.get_context().dialect.name == "postgresql":
        op.execute(
            "CREATE INDEX IF NOT EXISTS ix_ics_puzzles_themes_tsv "
            "ON ics_puzzles USING GIN (to_tsvector('simple', themes))"
        )


def downgrade() -> None:
    if op.get_context().dialect.name == "postgresql":
        op.execute("DROP INDEX IF EXISTS ix_ics_puzzles_themes_tsv")

    op.drop_index("ix_ics_puzzles_rating_id", table_name="ics_puzzles")
    op.drop_table("ics_puzzle_theme_counts")
