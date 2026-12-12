# Calabar — board-first subscription chess product

## Product direction

Calabar is a focused browser chess product built on the existing Chesswiz C++ database/rules engine. The chessboard is the primary workspace, with Play and Analysis as modes of the same surface. `opening-report/` is the implementation base; `web3d/` is only a local viewer, not the service foundation.

## Milestone 1 scope (current)

1. Replace the modal Play experience with a full board-centered workspace. Seeks and lobby information may surround the board but must not obscure it. Analysis mode remains available.
2. Preserve and prove real two-player online play: seeks, acceptance, legal moves, server-authoritative clocks, terminal results, offers, reconnection, and rated play.
3. Include Chess960. Native Chesswiz rules are authoritative for Chess960; the standard-chess Python fallback must not silently accept a Chess960 position or castling move.
4. Add restart-safe play state. Open seeks, active matches, FEN/move history, clocks, offers, finished games, and Glicko-2 ratings survive a new `PlayService` instance using the same SQL database.
5. Commit each public mutation transactionally before emitting its event. Concurrent move attempts must not both succeed, and restored state must not duplicate moves, ratings, or history.
6. Support SQLite for local development/tests and PostgreSQL for deployment. Alembic migration 0003 upgrades existing installations without deleting existing data.

## Deferred decisions and non-goals for milestone 1

- Subscription checkout, pricing, payment provider, billing webhooks, and entitlements.
- Production cloud provider, domain, multi-region deployment, and desktop account synchronization.
- Redis/multi-instance play coordination. This milestone proves restart safety for one service process using a shared SQL database, not horizontal play failover.
- Federation with external chess services and AI coaching.

## Existing evidence and implementation boundary

- Frontend build/lint and 220 Vitest cases pass; two skipped.
- Focused adapter tests: 82 pass, four skipped. Full backend suite: 326 pass, 19 skipped, three errors caused only by the existing virtualenv lacking declared `asyncpg`.
- Real two-browser seek/accept/move/checkmate flow passes with `VITE_SCIDB_PLAY_WS=1`.
- Real Chesswiz Tcl bridge: eight integration tests pass using `src/tkchesswiz` and `share/sample/Sample games.sci`.
- Current Play UI is a modal; `PlayService` and `RatingStore` are synchronous and in-memory. The persistence design preserves this synchronous API and writes SQL snapshots transactionally before event emission.

## Scope/capability inventory

- Board-first navigation, lobby, live board, analysis return path, desktop and narrower viewports.
- Guest and authenticated play, rated standard games, Chess960 and its castling rules.
- Open seek creation/cancellation/acceptance and ownership after restart.
- Active match restoration, move/clock state, reconnect/resync, and timeout after downtime.
- Draw/rematch/abort state, finished-game history, ratings, and idempotent terminal transitions.
- Concurrent moves and event emission only after durable commit.
- Schema upgrade, existing-data preservation, and SQLite/PostgreSQL compatibility.
- Existing frontend/backend/play suites and real two-browser play remain green.

## Acceptance contracts

The binding assertions are in `opening-report/contract/`:

- `CALABAR-PLAY-001`: full board-centered Play workspace.
- `CALABAR-PLAY-002`: real two-player play and reconnect.
- `CALABAR-PLAY-003`: Chess960 native validation.
- `CALABAR-STATE-001`: active seek/match restart recovery.
- `CALABAR-STATE-002`: terminal history and rating recovery.
- `CALABAR-STATE-003`: atomic and idempotent transitions.
- `CALABAR-STATE-004`: additive schema migration.
- `CALABAR-REG-001`: baseline and real-surface regression floors.

## Validation approach

Use fresh real-surface evidence: Playwright two-player flows and screenshots, API request/response traces, direct service restart probes, database inspection, timeout/resync tests, and migration tests. Unit tests alone are insufficient for the board layout, browser play, or restart behavior. Existing tests are regression evidence, not a substitute for these new checks.

## Milestone 1 implementation evidence (2026-12-11)

- Full board-centered Play workspace, visible lobby board, narrow-layout recovery, wrapped controls, native Chess960 start/move support, and native-rejection rollback are implemented in `opening-report/`.
- SQL write-through persistence restores seeks, match snapshots, moves, clocks, offers, anti-cheat counters, chat, finished games, rematches, and ratings. Alembic `0003_play_state` adds the four play tables without modifying existing records.
- Frontend build and ESLint pass; Vitest: 222 pass, 2 skip.
- Full backend suite: 336 pass, 22 skip, plus three setup errors caused by the existing virtualenv lacking the declared `asyncpg` dependency. The Calabar persistence/migration/restart subset passes independently (10 tests), as do all existing play tests.
- Real native integration: 3 Chess960 API/service tests and all 8 existing Tcl bridge integration tests pass using `src/tkchesswiz`.
- Playwright: all 12 tests pass with the real FastAPI and native services, including standard two-player mate, Chess960 castling on both boards, native rejection rollback, and desktop/narrow screenshots.
- PostgreSQL offline migration SQL is covered. A live PostgreSQL server was not available in this environment, so live PostgreSQL migration evidence remains a deployment prerequisite. Multi-instance coordination remains outside this milestone.

## Follow-up readiness evidence (same day)

- Installed the declared `asyncpg` dependency in the project virtualenv. Full backend suite against a throwaway PostgreSQL 18 database: **341 passed, 22 skipped**.
- Fresh PostgreSQL `alembic upgrade head`, downgrade to `0002_workspaces_analysis_jobs`, existing-row preservation, and re-upgrade all pass.
- Fixed Alembic portability: shortened the 0002 revision identifier to fit PostgreSQL's `VARCHAR(32)` version column, with explicit legacy SQLite marker normalization in `db/migrations/env.py`. Added fresh/legacy migration regression tests.
- Live PostgreSQL migration is no longer a blocker. Multi-instance coordination and billing-provider selection remain separate milestones.
