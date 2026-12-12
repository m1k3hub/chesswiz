"""Migration 0004: subscriptions and idempotent billing events.

Revision ID: 0004_billing
Revises: 0003_play_state
"""
from alembic import op
import sqlalchemy as sa

revision = "0004_billing"
down_revision = "0003_play_state"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "subscriptions",
        sa.Column("user_id", sa.String(128), primary_key=True),
        sa.Column("provider", sa.String(32), nullable=False, server_default="stripe"),
        sa.Column("provider_customer_id", sa.String(128), nullable=True),
        sa.Column("provider_subscription_id", sa.String(128), nullable=True, unique=True),
        sa.Column("status", sa.String(24), nullable=False, server_default="incomplete"),
        sa.Column("plan", sa.String(64), nullable=False, server_default="monthly"),
        sa.Column("current_period_end", sa.Float, nullable=False, server_default="0"),
        sa.Column("cancel_at_period_end", sa.Boolean, nullable=False, server_default=sa.text("false")),
        sa.Column("last_event_created", sa.Float, nullable=False, server_default="0"),
        sa.Column("created_at", sa.DateTime, server_default=sa.func.now()),
        sa.Column("updated_at", sa.DateTime, server_default=sa.func.now()),
    )
    op.create_index("ix_subscriptions_provider_customer_id", "subscriptions", ["provider_customer_id"])

    op.create_table(
        "billing_events",
        sa.Column("id", sa.String(128), primary_key=True),
        sa.Column("kind", sa.String(64), nullable=False),
        sa.Column("created_at", sa.Float, nullable=False),
    )


def downgrade() -> None:
    op.drop_table("billing_events")
    op.drop_index("ix_subscriptions_provider_customer_id", table_name="subscriptions")
    op.drop_table("subscriptions")
