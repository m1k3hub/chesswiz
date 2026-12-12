# CALABAR-REG-001: Baseline and real-surface regression floors

Surface: library, API, browser, and native parity.
Needs: existing opening-report and Chesswiz fixtures.
Behavior: Existing frontend/backend/play tests and native Tcl bridge tests remain green, except for documented environment-only blocks. New tests do not weaken mock fallback into silent production behavior, and startup cleanup leaves no service/browser processes or timers behind.
Evidence: Fresh lint/build/Vitest/pytest/native-bridge output, real two-browser result, and process cleanup check.
Fail: A product regression is hidden by changing an oracle, deleting/skipping a test, or silently substituting mock data for a required real path.
