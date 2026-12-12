# Calabar subscription milestone

## Scope

Add provider-neutral subscription state and an optional Stripe test-mode adapter. Do not collect card details in Chesswiz. Billing is not enabled by default and no live charges are used in development or tests.

## User/operator behavior

- Signed-in users can inspect subscription status, create a Stripe Checkout session, and open the customer portal when configured.
- Stripe subscription created/updated/deleted webhooks update the user’s status and period end. Webhook IDs are processed once.
- Active and trialing subscriptions with an unexpired `current_period_end` are entitled. Missing, past-due, canceled, and expired subscriptions deny paid operations.
- Casual guest play remains unchanged. Paid enforcement is opt-in with `BILLING_ENFORCE=1` and applies to analysis start and database create/import/convert operations.
- Unconfigured billing returns 503 for checkout/portal; unpaid enforcement returns 402 without starting work.

## Configuration

`BILLING_DATABASE_URL`, `STRIPE_SECRET_KEY`, `STRIPE_PRICE_ID`, `STRIPE_WEBHOOK_SECRET`, `STRIPE_SUCCESS_URL`, `STRIPE_CANCEL_URL`, `STRIPE_PORTAL_RETURN_URL`, `BILLING_ENFORCE`. Production Compose supplies the billing database explicitly.

## Evidence floor

Real FastAPI requests for status/checkout/portal/webhook, SQL persistence and idempotency checks, local HMAC signature tests, stubbed Stripe HTTP responses, and paid-operation 402 tests. No network access to Stripe or live payment credentials is used by tests.

## Implementation evidence

- Added `billing.py`, `db/billing_store.py`, migration `0004_billing`, and subscription UI in `src/features/billing/BillingControl.tsx`.
- Provider-neutral status, checkout, portal, signed webhook, replay idempotency, in-memory development mode, and SQL persistence are implemented. Subscription responses do not expose provider customer/subscription IDs.
- Paid-operation checks run before analysis jobs, database creation, imports, and conversion. The frontend proxy propagates 402 and billing failures rather than falling back to mocks.
- Focused billing/API tests: 11 passed. Full backend suite against fresh PostgreSQL: 352 passed, 22 skipped. Frontend: 227 passed, 2 skipped; production build and ESLint pass.
- No live Stripe calls, card data, or real charges were used. Production activation still requires explicit OIDC, Stripe test/live configuration, billing database URL, and an intentional `BILLING_ENFORCE=1` decision.
