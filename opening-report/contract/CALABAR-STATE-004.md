# CALABAR-STATE-004: Additive play-state migration

Surface: migration.
Needs: Alembic 0002 fixture containing existing database/user/job/workspace records.
Behavior: Alembic 0003 adds all play tables and required indexes without modifying or deleting existing records. Upgrade and downgrade work on SQLite; the migration uses only PostgreSQL-compatible constructs and the PostgreSQL upgrade is proven when a service is available.
Evidence: Fresh migration command output, before/after schema and existing-row checks, downgrade result, and PostgreSQL evidence or an explicitly reported environment block.
Fail: Existing data is dropped/rewritten, a fresh upgrade cannot reach 0003, downgrade is broken, or syntax is SQLite-only/PostgreSQL-only without a documented portable path.
