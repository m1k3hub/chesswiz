# Automation Center performance

These are local Linux measurements with a temporary user directory, Openbox, a 1920×1080 Xvfb display, Stockfish 19, FFmpeg 8.0.1 and eSpeak NG. The reference is the working tree with the initial Automation Center, before the performance changes. This deliberately repetitive workload stresses duplicate matching and shared engine searches. It does not predict speedups on unrelated games.

## Reproduce the workload

Build the native executable and merged Tcl script, then use the opt-in app benchmark. The test harness replaces HOME. Include the Python user package directory in PYTHONPATH if it contains python-chess or Pillow. Run app tests serially.

~~~sh
make -C src tkchesswiz
make -C tcl chesswiz
PYTHONPATH="$(python3 -m site --user-site):$PYTHONPATH" PULSE_SINK=cwtests \
  SCIDB_AI_CLASSIFIER=off CHESSWIZ_NO_SETUP_SCAN=1 \
  make -C tests app-tcl APP_TCL_ARGS="-file bench_automation.tcl"
~~~

The benchmark reports elapsed milliseconds and the longest interval between callbacks for a 15 ms Tk timer. Each run starts with a fresh test home. Timing excludes startup and the initial database open. Reruns of the same case share a warm filesystem cache. No pass threshold depends on host speed.

## Measurements

The table gives the individual timings from the original comparison harness. A separate rerun of the packaged benchmark is shown in the last column. The original 120-second harness limit expired during movie rendering after measuring the three slow scans. The reference worker timings below come from the separate worker run using the same inputs without those scans.

| Operation | Reference, ms | Optimized, ms | Packaged rerun, ms |
| --- | ---: | ---: | ---: |
| Duplicate report, three runs | 36076, 35255, 35350 | 391, 414, 367 | 392, 410, 431 |
| First maintenance copy | 679 | 730 | 871 |
| Repeat with unchanged source | 680 | 320 | 413 |
| Append two games | 665 | 382 | 491 |
| First analysis of five copies | 1597 | 1141 | 1461 |
| Repeat analysis | 1633, 1588 | 180, 218 | 239, 223 |
| Narrated movie | 14958, 14594 | 6328, 6338 | 6608, 6562 |

The first maintenance copy spends extra time on checksums. The optimized repeat verifies the previous files and still publishes a fresh collection. On the packaged run the timer gap peaked at 52 ms during incremental maintenance. The final comparison run peaked at 26 ms. The timer measures event-loop availability. It cannot establish pointer-to-paint latency or a general improvement in GUI latency.

## Workload and correctness checks

- The 12,000-game PGN repeats a 14-ply line with 6,000 numbered white-player names. The report uses broad matching, including initials. Timings end when the overview is ready. The optimized UI defers large hidden duplicate trees until requested. Removing repeated word splitting brought the scan down to about 3.5 seconds. Indexing compatible names reduced it further. On a separate 1,720-game sample covering initials, missing names, player IDs and competing results, the original and optimized binaries returned the same 101 groups in the same order.
- Exact maintenance keeps 6,000 games. The two additions include one duplicate of the other. Comparing incremental and full copies produced identical native game data and all 6,001 game headers. The app tests also cover a duplicate spanning the append boundary, an edited output file and a same-size source edit.
- Analysis uses depth 10 on five copies of the game. The first pass reused 56 evaluations and subsequent passes reused 70. The first game's evaluation sequence matched the original engine run. Repeated reviews produced identical PGN files. Analysis of previously unseen positions still invokes the engine.
- The 36.8-second replay contains 1,104 frames at 30 fps and synchronized AAC speech. The renderer hands FFmpeg a single copy of each held image with presentation timestamps. The final encoded video and audio stream hashes matched the reference. Decoded video and audio checksums also matched in a separate comparison.

See the [Automation Center guide](../demos/AUTOMATION.md) for cache behavior and limitations.
