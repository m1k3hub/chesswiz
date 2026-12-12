"""Migration 0008: Phase 4 ICS — tournaments, studies, teams, simuls, broadcasts, mod reports.

Additive only: creates the eleven Phase 4 tables
(`ics_tournaments`, `ics_tournament_players`, `ics_tournament_pairings`,
`ics_studies`, `ics_study_chapters`, `ics_teams`, `ics_team_members`,
`ics_simuls`, `ics_simul_applicants`, `ics_broadcasts`, `ics_mod_reports`).
Portable across SQLite and PostgreSQL (String ids, BigInteger epoch-ms stamps).

Revision ID: 0008_phase4_ics
Revises: 0007_phase3_puzzles
"""
from alembic import op
import sqlalchemy as sa

revision = "0008_phase4_ics"
down_revision = "0007_phase3_puzzles"
branch_labels = None
depends_on = None

_FALSE = sa.text("false")
_TRUE = sa.text("true")


def upgrade() -> None:
    op.create_table(
        "ics_tournaments",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("name", sa.String(128), nullable=False),
        sa.Column("system", sa.String(16), nullable=False),
        sa.Column("variant", sa.String(24), nullable=False, server_default="standard"),
        sa.Column("time_control_json", sa.Text, nullable=False, server_default="{}"),
        sa.Column("rated", sa.Boolean, nullable=False, server_default=_TRUE),
        sa.Column("duration_minutes", sa.Integer, nullable=True),
        sa.Column("nb_rounds", sa.Integer, nullable=True),
        sa.Column("current_round", sa.Integer, nullable=False, server_default="0"),
        sa.Column("status", sa.String(16), nullable=False, server_default="created"),
        sa.Column("berserkable", sa.Boolean, nullable=False, server_default=_TRUE),
        sa.Column("created_by", sa.String(64), nullable=False),
        sa.Column("starts_at", sa.BigInteger, nullable=True),
        sa.Column("ends_at", sa.BigInteger, nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_tournaments_status", "ics_tournaments", ["status"])
    op.create_index("ix_ics_tournaments_created_by", "ics_tournaments", ["created_by"])

    op.create_table(
        "ics_tournament_players",
        sa.Column(
            "tournament_id",
            sa.String(64),
            sa.ForeignKey("ics_tournaments.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("user_id", sa.String(64), primary_key=True),
        sa.Column("username", sa.String(64), nullable=False),
        sa.Column("rating", sa.Integer, nullable=False, server_default="1500"),
        sa.Column("score", sa.Float, nullable=False, server_default="0"),
        sa.Column("performance", sa.Integer, nullable=True),
        sa.Column("streak", sa.Integer, nullable=False, server_default="0"),
        sa.Column("games_played", sa.Integer, nullable=False, server_default="0"),
        sa.Column("wins", sa.Integer, nullable=False, server_default="0"),
        sa.Column("draws", sa.Integer, nullable=False, server_default="0"),
        sa.Column("losses", sa.Integer, nullable=False, server_default="0"),
        sa.Column("berserk_count", sa.Integer, nullable=False, server_default="0"),
        sa.Column("tiebreak_buchholz", sa.Float, nullable=False, server_default="0"),
        sa.Column("tiebreak_sb", sa.Float, nullable=False, server_default="0"),
        sa.Column("withdrawn", sa.Boolean, nullable=False, server_default=_FALSE),
        sa.Column("joined_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_tournament_players_user_id", "ics_tournament_players", ["user_id"])

    op.create_table(
        "ics_tournament_pairings",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column(
            "tournament_id",
            sa.String(64),
            sa.ForeignKey("ics_tournaments.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("round_number", sa.Integer, nullable=False, server_default="0"),
        sa.Column("match_id", sa.String(64), nullable=True),
        sa.Column("white_id", sa.String(64), nullable=False),
        sa.Column("black_id", sa.String(64), nullable=True),
        sa.Column("white_berserk", sa.Boolean, nullable=False, server_default=_FALSE),
        sa.Column("black_berserk", sa.Boolean, nullable=False, server_default=_FALSE),
        sa.Column("result", sa.String(16), nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_tournament_pairings_match_id", "ics_tournament_pairings", ["match_id"])
    op.create_index(
        "ix_ics_tournament_pairings_tournament_round",
        "ics_tournament_pairings",
        ["tournament_id", "round_number"],
    )

    op.create_table(
        "ics_studies",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("name", sa.String(128), nullable=False),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        sa.Column("owner_id", sa.String(64), nullable=False),
        sa.Column("owner_username", sa.String(64), nullable=False),
        sa.Column("visibility", sa.String(16), nullable=False, server_default="public"),
        sa.Column("created_at", sa.BigInteger, nullable=False),
        sa.Column("updated_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_studies_owner_id", "ics_studies", ["owner_id"])

    op.create_table(
        "ics_study_chapters",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column(
            "study_id",
            sa.String(64),
            sa.ForeignKey("ics_studies.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("order_index", sa.Integer, nullable=False, server_default="0"),
        sa.Column("name", sa.String(128), nullable=False),
        sa.Column("initial_fen", sa.Text, nullable=True),
        sa.Column("orientation", sa.String(8), nullable=False, server_default="white"),
        sa.Column("pgn", sa.Text, nullable=False, server_default=""),
        sa.Column("nodes_json", sa.Text, nullable=False, server_default="[]"),
        sa.Column("updated_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_study_chapters_study_id", "ics_study_chapters", ["study_id"])

    op.create_table(
        "ics_teams",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("slug", sa.String(64), nullable=False),
        sa.Column("name", sa.String(128), nullable=False),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        sa.Column("leader_id", sa.String(64), nullable=False),
        sa.Column("leader_username", sa.String(64), nullable=False),
        sa.Column("member_count", sa.Integer, nullable=False, server_default="0"),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_teams_slug", "ics_teams", ["slug"], unique=True)

    op.create_table(
        "ics_team_members",
        sa.Column(
            "team_id",
            sa.String(64),
            sa.ForeignKey("ics_teams.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("user_id", sa.String(64), primary_key=True),
        sa.Column("username", sa.String(64), nullable=False),
        sa.Column("role", sa.String(16), nullable=False, server_default="member"),
        sa.Column("joined_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_team_members_user_id", "ics_team_members", ["user_id"])

    op.create_table(
        "ics_simuls",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("name", sa.String(128), nullable=False),
        sa.Column("host_id", sa.String(64), nullable=False),
        sa.Column("host_username", sa.String(64), nullable=False),
        sa.Column("variant", sa.String(24), nullable=False, server_default="standard"),
        sa.Column("time_control_json", sa.Text, nullable=False, server_default="{}"),
        sa.Column("clock_extra_minutes", sa.Integer, nullable=False, server_default="0"),
        sa.Column("status", sa.String(16), nullable=False, server_default="open"),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_simuls_host_id", "ics_simuls", ["host_id"])
    op.create_index("ix_ics_simuls_status", "ics_simuls", ["status"])

    op.create_table(
        "ics_simul_applicants",
        sa.Column(
            "simul_id",
            sa.String(64),
            sa.ForeignKey("ics_simuls.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("user_id", sa.String(64), primary_key=True),
        sa.Column("username", sa.String(64), nullable=False),
        sa.Column("rating", sa.Integer, nullable=False, server_default="1500"),
        sa.Column("status", sa.String(16), nullable=False, server_default="pending"),
        sa.Column("match_id", sa.String(64), nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
    )

    op.create_table(
        "ics_broadcasts",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("name", sa.String(128), nullable=False),
        sa.Column("description", sa.Text, nullable=False, server_default=""),
        sa.Column("owner_id", sa.String(64), nullable=False),
        sa.Column("owner_username", sa.String(64), nullable=False),
        sa.Column("status", sa.String(16), nullable=False, server_default="created"),
        sa.Column("pgn", sa.Text, nullable=False, server_default=""),
        sa.Column("games_json", sa.Text, nullable=False, server_default="[]"),
        sa.Column("created_at", sa.BigInteger, nullable=False),
        sa.Column("updated_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_ics_broadcasts_owner_id", "ics_broadcasts", ["owner_id"])

    op.create_table(
        "ics_mod_reports",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("reporter_id", sa.String(64), nullable=False),
        sa.Column("reporter_username", sa.String(64), nullable=False),
        sa.Column("target_user_id", sa.String(64), nullable=False),
        sa.Column("target_username", sa.String(64), nullable=False),
        sa.Column("match_id", sa.String(64), nullable=True),
        sa.Column("category", sa.String(24), nullable=False),
        sa.Column("note", sa.Text, nullable=False, server_default=""),
        sa.Column("status", sa.String(16), nullable=False, server_default="open"),
        sa.Column("triage_verdict", sa.String(32), nullable=True),
        sa.Column("triage_confidence", sa.Float, nullable=True),
        sa.Column("triage_source", sa.String(32), nullable=True),
        sa.Column("triage_reasons_json", sa.Text, nullable=True),
        sa.Column("stats_json", sa.Text, nullable=True),
        sa.Column("decision", sa.String(32), nullable=True),
        sa.Column("moderator_id", sa.String(64), nullable=True),
        sa.Column("moderator_note", sa.Text, nullable=True),
        sa.Column("created_at", sa.BigInteger, nullable=False),
        sa.Column("resolved_at", sa.BigInteger, nullable=True),
    )
    op.create_index("ix_ics_mod_reports_reporter_id", "ics_mod_reports", ["reporter_id"])
    op.create_index("ix_ics_mod_reports_target_user_id", "ics_mod_reports", ["target_user_id"])
    op.create_index("ix_ics_mod_reports_status", "ics_mod_reports", ["status"])
    op.create_index("ix_ics_mod_reports_created_at", "ics_mod_reports", ["created_at"])


def downgrade() -> None:
    op.drop_index("ix_ics_mod_reports_created_at", table_name="ics_mod_reports")
    op.drop_index("ix_ics_mod_reports_status", table_name="ics_mod_reports")
    op.drop_index("ix_ics_mod_reports_target_user_id", table_name="ics_mod_reports")
    op.drop_index("ix_ics_mod_reports_reporter_id", table_name="ics_mod_reports")
    op.drop_table("ics_mod_reports")

    op.drop_index("ix_ics_broadcasts_owner_id", table_name="ics_broadcasts")
    op.drop_table("ics_broadcasts")

    op.drop_table("ics_simul_applicants")
    op.drop_index("ix_ics_simuls_status", table_name="ics_simuls")
    op.drop_index("ix_ics_simuls_host_id", table_name="ics_simuls")
    op.drop_table("ics_simuls")

    op.drop_index("ix_ics_team_members_user_id", table_name="ics_team_members")
    op.drop_table("ics_team_members")
    op.drop_index("ix_ics_teams_slug", table_name="ics_teams")
    op.drop_table("ics_teams")

    op.drop_index("ix_ics_study_chapters_study_id", table_name="ics_study_chapters")
    op.drop_table("ics_study_chapters")
    op.drop_index("ix_ics_studies_owner_id", table_name="ics_studies")
    op.drop_table("ics_studies")

    op.drop_index("ix_ics_tournament_pairings_tournament_round", table_name="ics_tournament_pairings")
    op.drop_index("ix_ics_tournament_pairings_match_id", table_name="ics_tournament_pairings")
    op.drop_table("ics_tournament_pairings")
    op.drop_index("ix_ics_tournament_players_user_id", table_name="ics_tournament_players")
    op.drop_table("ics_tournament_players")
    op.drop_index("ix_ics_tournaments_created_by", table_name="ics_tournaments")
    op.drop_index("ix_ics_tournaments_status", table_name="ics_tournaments")
    op.drop_table("ics_tournaments")
