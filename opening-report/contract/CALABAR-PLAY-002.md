# CALABAR-PLAY-002: Real two-player play and reconnect

Surface: browser and API/WebSocket.
Needs: CALABAR-PLAY-001; real FastAPI adapter with real WebSocket transport.
Behavior: Two distinct users create/accept a seek and play synchronized legal moves with authoritative clocks through a terminal result, including an authenticated rated game. Reconnecting a player restores the active match, move list, and clock state without duplication. Guest-rated rejection and participant/turn authorization remain enforced.
Evidence: Fresh two-browser trace, synchronized board/move assertions, server match records, reconnect trace, screenshots, and zero browser/server errors.
Fail: Mock transport supplies the evidence, moves diverge, clocks are client-authoritative, rated guests are accepted, or reconnect loses/duplicates state.
