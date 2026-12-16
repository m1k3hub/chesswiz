# Automation Center

Choose **Main Menu → Tools → Automation Center**. A routine saves the task, input, options and trigger. Automatic runs start only after you save an enabled routine.

## Try a post-game review

1. Load a standard chess game with moves. Select **New routine** and give it a name.
2. Choose **Review, training and movie**. Leave **Source file** empty for the current board. To study several games, select a UTF-8 PGN and raise **Game limit**.
3. Enter part of your name under **Player contains** to review your own mistakes. Leave it empty to review both players. For a spoken replay, enable **Narrate moves in English**.
4. Choose **Run now**. You can use the board or close the center during rendering. Reopen it and select the entry under **Recent runs**.
5. Choose **Open study** to solve each position before revealing the engine line. **Again** brings a card back in ten minutes. **Got it** advances the interval through one, three, seven, fourteen and thirty days. Review dates use browser storage. Reopen the same study in the same browser to continue.
6. Choose **Play movie** for the first replay, or **Results folder** for all files. Each completed background run creates a new directory. Removing a routine keeps the results.

Try the included [narrated replay](knight-tactics/replay-01.mp4), [interactive study](knight-tactics/study.html) and [annotated PGN](knight-tactics/review.pgn). Keep the HTML and PGN together so the link inside the study works.

## Choose when to run

| Trigger | Behavior |
| --- | --- |
| Run manually | Uses the selected file or takes a snapshot of the current board for game tasks. **Run now** uses the displayed settings without saving changes. |
| Daily or weekly | Select a saved source and enter a local 24-hour time. Chesswiz checks every 30 seconds and on startup. If you start later on the same day, the job still runs. Earlier days are skipped. |
| After saving a game | Captures the game when a save or replacement succeeds. Available for game tasks. |
| After importing a PGN | Reads the original uncompressed PGN after the native import reports games. Each file triggers a separate run. |

Schedules operate while Chesswiz is running. The scheduler reserves each time slot once on its due date, including across restarts. If a run fails or gets interrupted, use **Run now** to retry it. The queue is in memory. Closing Chesswiz ends processing. Clear **Enable automatic runs** and save to pause future triggers.

The center runs one job at a time. **Cancel run** requests a stop at the next interruption point. **Clear queue** drops pending jobs. The center retains the latest 30 outcomes with your saved routines in the Chesswiz user directory. A queued run keeps its settings. File inputs are read when processing starts, so keep the files available and unchanged.

## Pick a task

- **Analyse games** creates review.pgn with engine evaluations and study.html with the largest missed opportunities first. The engine searches the main line at the chosen depth with a three-second limit per position. Scores and suggested moves can vary with engine and search time.
- **Personalized training** hides answers and adds review scheduling. Cards come from positions where the search preferred a different move and estimated a loss of at least one pawn, including decisive mate swings. Repeated positions appear once. A game can have no qualifying cards.
- **Create replay movies** produces one 1920 × 1080, 30 fps H.264 movie per game. **Review, training and movie** also displays the engine's alternative at turning points. The first 1–100 matching games with moves are processed in file order.
- **Clean database copy** marks exact duplicates, compacts the copy and verifies the reopened result. Compaction removes all marked games from the copy. For custom settings, open [Automate maintenance](README.md#run-maintenance-in-chesswiz), configure the copy, then select **Create routine**. The options include the chosen tags, move fields, database type, version, encoding and the player corrections proposed at that time. The folder becomes the parent for dated copies. The source remains intact.

Twelve other tasks use the current Chesswiz workspace. Start them manually for opponent preparation, record review, repertoire checks, puzzle sets, opening study, playing an engine, engine matches, PGN or TWIC import and checks, export, repertoire drills, Swiss pairing or workspace presets. These tasks retain their normal confirmation prompts. Set your name in the Assistant for personal record and repertoire reports.

## Local dependencies

The game worker uses Python 3 with python-chess. It uses the UCI engine configured for reviews in Chesswiz for analysis and training. Movies also need Pillow, the DejaVu Sans font and FFmpeg with libx264. Spoken movies need eSpeak NG. The sample was rendered on Linux. Chesswiz launches python3, ffmpeg and espeak-ng from its environment. To install the Python packages in an environment you use for Chesswiz, run the following command.

~~~sh
python3 -m pip install python-chess 'Pillow>=9.1'
~~~

Database maintenance uses the native Chesswiz worker. No Python packages or cloud account are needed for maintenance. The review, training and movie workers process games locally.

## Faster repeat runs

**Engine analysis.** The study worker keeps up to 50,000 evaluations in evaluations-v1.sqlite under the Chesswiz user directory. It shares searches across analysis, training and combined movie jobs. The worker checks the engine command, executable and file argument metadata, requested depth, chess library version, position and reversible move history. A cached move sequence must replay legally. Searches cut short before reaching the requested depth are excluded. The run summary counts hits, including hits within a batch. A fresh search can give a slightly different score from a previous search. To force a fresh search after changing external engine data, close Chesswiz and remove this cache file.

**PGN maintenance.** The Automation Center records checksums under maintenance-cache. A matching run still produces a separate verified copy. For a standard chess PGN with games appended after a blank line, Chesswiz can copy the previous collection into a working folder and read only the added games. It checks the original byte prefix and all three saved database files first. Exact duplicate detection still covers the combined collection when enabled. Do not edit files during a run.

Changes to earlier games, missing or edited output files, mixed variants and ambiguous game boundaries trigger a full rebuild. Appending to a routine that strips fields, corrects names or leaves marked games uncompressed also triggers a rebuild. Automatic encoding detection uses a full rebuild for non-ASCII additions. This optimization requires sha256sum, and prefix checking requires head. Maintenance continues without reuse when the tools are unavailable. The first run pays the cost of computing checksums.

**Duplicate reports.** Reports with over 2,000 games in duplicate groups wait until you select the Duplicates tab to populate the game rows. Switching away pauses insertion. Group counts remain available on the overview. Bulk controls become available after all rows have loaded, subject to database permissions.

[Benchmark method and results](../perf/automation.md)
