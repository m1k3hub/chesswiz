# CALABAR-BILLING-001: Subscription state and entitlement

Surface: API and data.
Needs: migration 0004; authenticated user fixture.
Behavior: Status distinguishes active/trialing/unexpired subscriptions from missing, past_due, canceled, and expired records. Status persists across a new service instance. Paid enforcement denies 402 without starting work when enabled; disabled enforcement preserves existing development behavior.
Evidence: Real API responses, database rows before/after restart, and paid-operation side-effect assertions.
