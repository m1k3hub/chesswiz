# CALABAR-BILLING-003: Signed, idempotent subscription webhooks

Surface: API and data.
Needs: Stripe test signature secret and temporary SQL store.
Behavior: Valid created/updated/deleted subscription events update the mapped user atomically and record the event ID. Invalid signatures, stale timestamps, malformed events, and missing user mapping are rejected. Replayed valid events do not duplicate work or reapply state transitions.
Evidence: Locally computed valid/invalid signatures, real HTTP response traces, persisted subscription/event rows, and replay comparison.
