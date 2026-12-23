# Chesswiz 1.0 Beta 5 — Launch & Growth Kit

Live links (all updated for `v1.0.0-beta.5`):
- Homepage (auto-detects OS): https://chesswizapp.com/
- Downloads: https://chesswizapp.com/download.html
- Live Interactive Game Card Demo (no install needed): https://chesswizapp.com/demo/game-card.html
- Free Game Review page: https://chesswizapp.com/free-chess-game-review/
- ChessBase for Mac page: https://chesswizapp.com/chessbase-for-mac/
- ChessBase Alternative page: https://chesswizapp.com/chessbase-alternative/
- For Coaches page: https://chesswizapp.com/for-coaches/
- GitHub Release: https://github.com/m1k3hub/chesswiz/releases/tag/v1.0.0-beta.5

---

## 1. Show HN (Hacker News)

**Title:** `Show HN: Chesswiz – Free offline Stockfish Game Review & native ChessBase (.cbh) reader`

**URL:** `https://chesswizapp.com/`

**First Comment (post immediately after submitting):**
> Hey HN — I built Chesswiz, a free open-source desktop chess study app for Windows, macOS (Universal arm64/x86_64), and Linux.
>
> Two frustrations drove this:
> 1. Chess.com caps free Game Review at 1/day and charges ~$17/mo for unlimited review + Retry Mistakes.
> 2. ChessBase costs €190–€500+ and is Windows-only, forcing Mac and Linux tournament players into VMs just to open `.cbh`/`.cbv` databases.
>
> What ships in today's `1.0 beta 5`:
> - **60-second Quick Setup:** enter your Chess.com and/or Lichess handle (no password/API key) to sync games locally.
> - **Visual Game Review + Retry My Mistakes:** runs bundled Stockfish locally, plots an eval graph, computes White/Black accuracy, draws red/green arrows on turning points, and lets you replay your own blunders on the board until you find the strong move.
> - **Standalone Interactive HTML Game Cards:** exports any reviewed game as a zero-dependency single HTML file with a playable board and eval chart — here's a live example exported directly from Chesswiz: https://chesswizapp.com/demo/game-card.html
> - **Native ChessBase migration & TWIC auto-sync:** recursively scans folders for `.cbh`/`.cbv`/`2CBH`/`.si4`/`.pgn`, imports into fast indexed databases, and auto-downloads weekly TWIC master issues.
> - **Offline-first Assistant + 1-click Undo:** instant local commands and deterministic multi-step workflows (plus optional BYO-key AI coaching if you want plain-English explanations).
>
> Tech stack: native C++ database/codec engine (supporting SCI, SCID, PGN, CBH, CBV, 2CBH, CQL6), Tcl/Tk desktop UI with a new flat light theme + Simple Mode, bundled Stockfish + `bbpPairings` for FIDE Dutch Swiss club tournaments, cross-compiled for Windows via Zig and Universal Mach-O on macOS.
>
> Note on signing: beta 5 builds are not Apple-notarized or Authenticode-signed yet (install instructions on the download page). Happy to answer any technical questions on the CBH/2CBH binary codec, CQL6, or Tcl/Tk cross-platform builds!

---

## 2. Reddit — r/chess & r/chessbeginners

**Title (`r/chessbeginners`):** `I built a free, offline alternative to Chess.com Game Review (unlimited Stockfish review + Retry My Mistakes + 1-click Chess.com/Lichess sync)`

**Media to attach:** `build/beta4-marketing/gamereview.png` (or a 30-second clip of Quick Setup → Visual Game Review → Retry My Mistakes)

**Body:**
> I got tired of hitting the 1-game-per-day Game Review cap (and didn't want another monthly subscription just to review my own blunders), so I built **Chesswiz** — a free, open-source desktop app for Windows, macOS, and Linux.
>
> What you can do in about 60 seconds:
> 1. Enter your **Chess.com and/or Lichess username** in Quick Setup (public games only — no password or API key).
> 2. Click **Review My Last Game** — bundled Stockfish runs locally with zero daily limits, plots the eval graph, calculates accuracy %, and highlights every inaccuracy/mistake/blunder with arrows.
> 3. Click **Retry My Mistakes** to step through your blunders on the live board and find the winning move yourself (with square hints if you get stuck).
> 4. Open **My Chess Checkup** once a week to see your weakest openings, priority losses, and a 1-click HTML report you can send to a coach.
> 5. Export any game as a single-file **Interactive Game Card** — here's a live example in the browser: https://chesswizapp.com/demo/game-card.html
>
> Everything stays 100% local on your computer, and it's completely free & open source: https://chesswizapp.com/free-chess-game-review/
>
> Would love feedback on what would make reviewing your games even more useful!

---

## 3. Reddit — r/TournamentChess & r/macapps

**Title (`r/TournamentChess`):** `Free native macOS/Linux/Windows ChessBase (.cbh/.cbv/2CBH) reader with 1-click TWIC Master Auto-Sync & Opponent Prep (Chesswiz 1.0 beta 5)`

**Title (`r/macapps`):** `Chesswiz (Free, Open Source, Universal Apple Silicon/Intel) – Native ChessBase .cbh/.cbv reader & offline Stockfish Game Review without Parallels`

**Body:**
> If you've been running Parallels just to open `.cbh`/`.cbv` databases on a Mac — or wanting a modern, free cross-platform alternative to ChessBase — we just shipped **Chesswiz 1.0 beta 5** (Universal macOS Apple Silicon + Intel, Windows x64, and Linux AppImage/.deb):
>
> - **Migrate ChessBase / PGN Folder (`File > Migrate…`):** recursively scans an existing ChessBase or PGN directory (`.cbh`, `.cbv`, `.2cbh`, `.si4`, `.pgn`) and brings games, variations, and annotations straight in.
> - **1-Click TWIC Master Auto-Sync (`Tools > Update Master Database…`):** pulls the latest *The Week in Chess* issues into your local Master Database automatically.
> - **Unlimited Offline Visual Game Review + Retry Mistakes:** bundled Stockfish, eval curve, accuracy %, board arrows, and standalone interactive HTML Game Cards (live example: https://chesswizapp.com/demo/game-card.html).
> - **Repertoire Trainer, Endgame Trainer, CQL6 Position Search & FIDE Swiss Tournament Director (`bbpPairings` + TRF export).**
> - **Modern Light & Dark themes + Simple Mode toggle** when you want a clutter-free board.
>
> Download (free & open source): https://chesswizapp.com/chessbase-for-mac/
> *(Note: beta 5 isn't notarized yet, so right-click → Open the first time on macOS.)*

---

## 4. Personalized Outreach DM / Email for Chess Coaches & Mid-Tier Creators (10k–150k subs)

**Prep (takes 2 minutes per creator):**
1. Load one of their recent public games (Titled Tuesday / OTB / instructive YouTube game) in Chesswiz.
2. Run **Visual Game Review** → click **Share Game Card (HTML)…**.
3. Attach the `.html` file (or host it under `chesswizapp.com/demo/`).

**Message:**
> Subject: Interactive Game Card of your game vs [Opponent] (free tool for your students)
>
> Hey [Name],
>
> Really enjoyed your recent [video/stream/game vs Opponent]. I ran the game through **Chesswiz** (a free, open-source offline alternative to Chess.com Game Review + ChessBase for Mac/Windows/Linux) and exported the attached standalone interactive Game Card — it has the Stockfish eval graph, key moments, and playable board in one file with zero logins required. Feel free to drop it in your Discord or video description.
>
> Also built a **My Chess Checkup → Export Coach HTML Report** button specifically for coaches so students can send a 1-click weekly summary of their Chess.com/Lichess games and weakest openings every Sunday: https://chesswizapp.com/for-coaches/
>
> No sponsorship pitch — it's 100% free & open source. Happy to walk you through it in 5 minutes if it could save you time with students!
>
> — Michael

---

## 5. Six 35-Second YouTube Shorts / Reels / TikTok Scripts

1. **"Stop paying $17/mo for Game Review"**
   - *0–4s Hook:* "Chess.com caps free Game Review at 1 a day — here's how to run unlimited Stockfish reviews offline for free."
   - *4–15s:* Open Chesswiz Quick Setup → type username → sync completes.
   - *15–28s:* Visual Game Review finishes → click blunder on eval graph → red/green arrows appear → click **Retry My Mistakes** and play the winning move.
   - *28–35s CTA:* "100% free and open source on Windows, Mac, and Linux — link in bio (chesswizapp.com)."

2. **"ChessBase on Mac without Parallels"**
   - *0–4s Hook:* "Still paying for Parallels just to open `.cbh` ChessBase files on a Mac?"
   - *4–20s:* Open `File > Migrate ChessBase / PGN Folder` on macOS → `.cbh`/`.cbv` files import cleanly → open a game with full variations + opening tree.
   - *20–30s:* Click `Tools > Update Master Database (TWIC)` → fresh GM games drop right in.
   - *30–35s CTA:* "Native Apple Silicon, totally free — chesswizapp.com/chessbase-for-mac."

3. **"Turn your blunders into instant puzzles"**
   - *0–4s Hook:* "Reading an engine eval doesn't fix your blunders — replaying them does."
   - *4–25s:* Show Visual Game Review → hit **Retry My Mistakes** → intentionally play a wrong move (gets gentle hint) → find the best move (green flash + moves to next blunder).
   - *25–35s CTA:* "Unlimited local drills with Stockfish — chesswizapp.com."

4. **"Send your chess coach a weekly checkup in 1 click"**
   - *0–4s Hook:* "If you take chess lessons, stop wasting 15 minutes sending PGN links."
   - *4–25s:* Open `Training > My Chess Checkup` → shows W/D/L, leakiest openings, priority losses → click **Export HTML Report** → open crisp report in browser.
   - *25–35s CTA:* "Free for coaches and students — chesswizapp.com/for-coaches."

5. **"Share an interactive chess game anywhere — no account"**
   - *0–4s Hook:* "Want to share a reviewed game in Discord without forcing people to log in?"
   - *4–25s:* Click **Share Game Card (HTML)** in Visual Game Review → open the single HTML file in browser → scrub the eval chart and step through moves.
   - *25–35s CTA:* "Try a live Game Card right now at chesswizapp.com/demo/game-card.html."

6. **"60 seconds from install to your full study dashboard"**
   - *0–4s Hook:* "Most chess database apps look like Windows 95 and take an hour to configure."
   - *4–28s:* Fast time-lapse of Modern Light theme + Simple Mode + 3-step Quick Setup → instant Visual Game Review.
   - *28–35s CTA:* "Free & open source — chesswizapp.com."
