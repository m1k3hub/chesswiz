# CALABAR-PLAY-001: Full board-centered Play workspace

Surface: browser.
Needs: none.
Behavior: Opening Play presents a full workspace mode, not a modal/dialog overlay. The chessboard remains visible and prominent for lobby and active play; clocks, opponent/match controls, and seek creation/acceptance are available beside it. Returning to Analysis restores the analysis workspace. Layout remains usable at desktop and narrower widths without covering the board.
Evidence: Fresh Playwright navigation and interaction traces, annotated screenshots at desktop and narrow viewport, computed layout checks showing no Play modal overlay, and zero browser console/page errors.
Fail: Play is a modal, hides the board behind another surface, breaks navigation, or loses live-play controls.
