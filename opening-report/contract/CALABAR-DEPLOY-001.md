# CALABAR-DEPLOY-001: Production startup and readiness

Surface: deployment, API, and migration.
Needs: fresh PostgreSQL database and production configuration fixture.
Behavior: Startup waits for the configured SQL database, runs Alembic to head before Uvicorn starts, and readiness probes include the main store plus play and billing stores. Missing native interpreter, bridge script, Stockfish, or required play/billing database URLs fail production validation. Development defaults remain usable.
Evidence: Fresh migration log, real readiness responses, production configuration validation output, and native/frontend container build and smoke evidence.

Verified locally:
- Fresh bare-`postgresql://` migration to `0004_billing`: 5 deployment migration tests passed.
- Full backend suite: 362 passed, 23 skipped; frontend Vitest: 228 passed, 2 skipped.
- Production Compose with PostgreSQL, Redis, native adapter, and nginx SPA: readiness returned `ready` with `store`, `playStore`, and `billingStore` all `ok`, `tclBridge: active`, and `engine: available`.
- Four Playwright tests passed against the production nginx proxy, including two-player checkmate, native Chess960 castling, and rejected-castle rollback.
- Production Compose interpolation/config validation and `git diff --check` passed.

Not performed: cloud provisioning, real OIDC provider integration, live Stripe activation, or Terraform validation (Terraform is not installed in the verification environment).
