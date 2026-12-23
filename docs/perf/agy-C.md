# Chesswiz Idle, Memory, and Startup Performance Diagnosis (Area C)

Date: 2026-11-24  
Environment: Headless `Xvfb :93` (`1920x1080x24`) + `openbox`, fresh `HOME` per run, `PULSE_SINK=cwtests`, `SCIDB_AI_UNCALIBRATED=1`, `src/tkchesswiz -encoding utf-8 tcl/chesswiz --single-process`.  
Test database: `b100k.sci` (108,850 games; copied to scratchpad when writable access might occur; original untouched).  
Note on Jev knowledgebase (`~/.config/jev-kb/JEV-REQUIRED-READING.md`): read as required; this task is strictly diagnostic (no feature code written).

## Executive Summary (Ranked by User-Visible Impact)

*(Work in progress — updating incrementally as measurements complete.)*

| Rank | ID | Area / User Action | Measured Median (3× runs) | Primary Root Cause | Expected Fix Gain |
|---|---|---|---|---|---|
| — | — | *(Pending measurements)* | — | — | — |

---

## Detailed Bottleneck Findings

*(Findings C1, C2, ... will be added below as each area is profiled and verified across 3 runs.)*

---

## Raw Measurement Tables & Methodology

### 1. Display-Independent Startup (Xvfb :93)
*(Pending)*

### 2. Idle Cost (2+ minutes per state)
*(Pending)*

### 3. Memory Growth & Leak Audits
*(Pending)*
