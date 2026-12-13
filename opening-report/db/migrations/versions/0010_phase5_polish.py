"""Migration 0010: Phase 5 Polish — Direct Inbox DMs & Multiplayer Puzzle Racer.

Additive only:
  - Creates `ics_messages` for authenticated user-to-user direct messages with
    read receipts and indexed thread/unread lookups.
  - Creates `ics_puzzle_races` for shared-queue multiplayer Puzzle Racer lobbies,
    live scoreboards, and persisted final standings.

Portable across SQLite and PostgreSQL (String ids, BigInteger epoch-ms stamps).

Revision ID: 0010_phase5_polish
Revises: 0009_puzzle_scale_indexes
"""
from alembic import op
import sqlalchemy as sa

revision = "0010_phase5_polish"
down_revision = "0009_puzzle_scale_indexes"
branch_labels = None
depends_on = None

_TRUE = sa.text("true")


def upgrade() -> None:
    op.create_table(
        "ics_messages",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("sender_id", sa.String(64), nullable=False),
        sa.Column("sender_username", sa.String(64), nullable=False),
        sa.Column("recipient_id", sa.String(64), nullable=False),
        sa.Column("recipient_username", sa.String(64), nullable=False),
        sa.Column("body", sa.Text, nullable=False),
        sa.Column("read_at", sa.BigInteger, nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_messages_sender_id", "ics_messages", ["sender_id"])
    op.create_index("ix_ics_messages_recipient_id", "ics_messages", ["recipient_id"])
    op.create_index("ix_ics_messages_created_at", "ics_messages", ["created_at"])
    op.create_index("ix_ics_messages_recipient_read", "ics_messages", ["recipient_id", "read_at"])
    op.create_index(
        "ix_ics_messages_sender_recipient_created",
        "ics_messages",
        ["sender_id", "recipient_id", "created_at"],
    )
    op.create_index(
        "ix_ics_messages_recipient_sender_created",
        "ics_messages",
        ["recipient_id", "sender_id", "created_at"],
    )

    op.create_table(
        "ics_puzzle_races",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("host_id", sa.String(64), nullable=False),
        sa.Column("host_username", sa.String(64), nullable=False),
        sa.Column("status", sa.String(16), nullable=False, server_default="lobby"),
        sa.Column("duration_sec", sa.Integer, nullable=False, server_default="90"),
        sa.Column("is_public", sa.Boolean, nullable=False, server_default=_TRUE),
        sa.Column("puzzle_ids_json", sa.Text, nullable=False, server_default="[]"),
        sa.Column("players_json", sa.Text, nullable=False, server_default="[]"),
        sa.Column("starts_at", sa.BigInteger, nullable=True),
        sa.Column("ends_at", sa.BigInteger, nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_puzzle_races_host_id", "ics_puzzle_races", ["host_id"])
    op.create_index("ix_ics_puzzle_races_status", "ics_puzzle_races", ["status"])
    op.create_index("ix_ics_puzzle_races_created_at", "ics_puzzle_races", ["created_at"])
    op.create_index(
        "ix_ics_puzzle_races_status_created",
        "ics_puzzle_races",
        ["status", "created_at"],
    )


def downgrade() -> None:
    op.drop_index("ix_ics_puzzle_races_status_created", table_name="ics_puzzle_races")
    op.drop_index("ix_ics_puzzle_races_created_at", table_name="ics_puzzle_races")
    op.drop_index("ix_ics_puzzle_races_status", table_name="ics_puzzle_races")
    op.drop_index("ix_ics_puzzle_races_host_id", table_name="ics_puzzle_races")
    op.drop_table("ics_puzzle_races")

    op.drop_index("ix_ics_messages_recipient_sender_created", table_name="ics_messages")
    op.drop_index("ix_ics_messages_sender_recipient_created", table_name="ics_messages")
    op.drop_index("ix_ics_messages_recipient_read", table_name="ics_messages")
    op.drop_index("ix_ics_messages_created_at", table_name="ics_messages")
    op.drop_index("ix_ics_messages_recipient_id", table_name="ics_messages")
    op.drop_index("ix_ics_messages_sender_id", table_name="ics_messages")
    op.drop_table("ics_messages")
