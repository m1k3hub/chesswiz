# CALABAR-STATE-001: Active play restores after restart

Surface: data and API/WebSocket.
Needs: temporary SQL database and a service instance with pending seek, active match, moves, offer, and non-default clock.
Behavior: A new `PlayService` using the same database restores open seeks with ownership, active matches with FEN/SAN/UCI/ply, clocks, offers, anti-cheat counters, and participant history. Reconnect/resync returns that state exactly once. A timeout expiring while the service is down is arbitrated from the persisted clock timestamp on recovery.
Evidence: Fresh before/after service instances and database rows, restart/resync response traces, downtime timeout trace, and no duplicated seeks/moves/matches.
Fail: Any active state is lost, restored clocks ignore downtime, moves/history duplicate, or recovery depends on process memory.
