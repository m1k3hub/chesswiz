# CALABAR-STATE-002: Finished games and ratings restore exactly once

Surface: data and API.
Needs: temporary SQL database and completed rated match plus an aborted match.
Behavior: Finished-game history and both players' Glicko-2 values restore after restart without applying terminal transitions again. Rematches restore as independent matches. Aborted games remain in history without changing ratings.
Evidence: Before/restart database and API comparisons for history, rating values, rematch identity, and aborted-game rating invariance.
Fail: Ratings update twice, finished games disappear, rematches overwrite the old match, or abort changes ratings.
