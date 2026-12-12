# CALABAR-PLAY-003: Chess960 uses native rules

Surface: API and native parity.
Needs: `src/tkchesswiz` and native Tcl bridge fixture.
Behavior: Chess960 seeks/matches preserve their initial FEN. Legal ordinary and castling moves are accepted according to Chess960 rules; illegal turn/moves are rejected. The standard-chess Python fallback is never silently used to validate Chess960. Standard chess retains its existing fallback behavior.
Evidence: Fresh native-backed API traces for at least two distinct Chess960 starts, including a legal castling case and illegal rejection; differential native-vs-service FEN/move results and standard-chess regression output.
Fail: Chess960 is rejected wholesale, starts from the standard array, uses standard castling geometry, or silently falls back to the Python standard-rules validator.
