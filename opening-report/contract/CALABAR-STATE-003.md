# CALABAR-STATE-003: Atomic and idempotent transitions

Surface: API, data, and event stream.
Needs: instrumented SQL store and active match.
Behavior: Every public mutation persists its complete state transition before any event is emitted. Two competing move submissions for one turn cannot both succeed or persist. A failed commit emits no event and leaves recoverable state unchanged. Repeated terminal handling does not duplicate history or rating updates.
Evidence: Commit/event ordering trace, concurrent move race result and database rows, injected-commit-failure trace, and terminal idempotency result.
Fail: Event precedes commit, both racing moves succeed, a failed commit emits state, or terminal retries double-apply ratings/history.
