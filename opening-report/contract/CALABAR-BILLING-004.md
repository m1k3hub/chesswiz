# CALABAR-BILLING-004: Additive billing migration and regression floor

Surface: migration and library.
Needs: existing 0003 database with user/job/play rows.
Behavior: Migration 0004 adds subscriptions and billing_events without modifying existing rows; SQLite and PostgreSQL syntax are supported. Existing frontend/backend/play/native tests remain green.
Evidence: Upgrade/downgrade/re-upgrade schema and data checks, fresh test-suite output, and no leaked provider calls/processes.
