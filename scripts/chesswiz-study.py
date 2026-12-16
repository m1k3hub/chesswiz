"""Local Automation Center worker. Read one data record, then watch stdin for cancellation."""
import base64
import hashlib
import io
import select
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from contextlib import closing
from html import escape
from pathlib import Path


def send(kind, text):
    print(kind, base64.b64encode(text.encode()).decode(), flush=True)


def progress(message=None):
    if select.select([sys.stdin], [], [], 0)[0]:
        raise InterruptedError("Cancelled")
    if message:
        send("stage", message)


class Evaluations:
    """Bounded local cache. A failed or busy cache must never block analysis."""

    def __init__(self, command, depth, path):
        self.command = list(command)
        self.depth = depth
        self.engine = self.db = None
        self.name = "UCI"
        self.hits = 0
        if not path:
            return
        try:
            # Include the actual executable and any file arguments (e.g. a
            # script launched via an interpreter) in the engine identity.
            identity = [chess.__version__, depth, command]
            for arg in [shutil.which(command[0]) or command[0], *command[1:]]:
                if Path(arg).is_file():
                    stat = Path(arg).stat()
                    identity.append((str(Path(arg).resolve()), stat.st_size, stat.st_mtime_ns,
                                     stat.st_ctime_ns, stat.st_ino))
            self.prefix = hashlib.sha256(repr(identity).encode())
            self.db = sqlite3.connect(path, timeout=0.05)
            self.db.execute("CREATE TABLE IF NOT EXISTS evaluations ("
                            "key BLOB UNIQUE, name TEXT, mate INTEGER, score INTEGER, pv TEXT)")
        except (OSError, sqlite3.Error):
            self.disconnect()

    def disconnect(self):
        if self.db is not None:
            self.db.close()
            self.db = None

    def close(self):
        try:
            if self.engine:
                try:
                    self.engine.quit()
                finally:
                    self.engine.close()
        finally:
            self.disconnect()

    def commit(self):
        if self.db is not None and self.db.in_transaction:
            try:
                self.db.execute("DELETE FROM evaluations WHERE rowid <= "
                                "(SELECT rowid FROM evaluations ORDER BY rowid DESC LIMIT 1 OFFSET 50000)")
                self.db.commit()
            except sqlite3.Error:
                self.disconnect()

    def evaluate(self, board, history):
        if board.is_checkmate():
            return chess.engine.PovScore(chess.engine.Mate(0), board.turn), []
        if board.is_game_over():
            return chess.engine.PovScore(chess.engine.Cp(0), board.turn), []
        if self.db is not None:
            digest = self.prefix.copy()
            digest.update(history.digest())
            digest.update(board.fen(en_passant="fen").encode())
            key = digest.digest()
            try:
                row = self.db.execute("SELECT name,mate,score,pv FROM evaluations WHERE key=?",
                                      (key,)).fetchone()
                if row:
                    name, mate, value, pv = row
                    check = board.copy(stack=False)
                    line = [check.push_uci(move) for move in pv.split()]
                    if line and isinstance(value, int) and isinstance(name, str):
                        score = chess.engine.Mate(value) if mate else chess.engine.Cp(value)
                        self.name = name
                        self.hits += 1
                        return chess.engine.PovScore(score, board.turn), line
            except sqlite3.Error:
                self.disconnect()
            except (AttributeError, ValueError):
                pass  # Discard an invalid variation and search again.
        if self.engine is None:
            progress("Starting the review engine")
            self.engine = chess.engine.SimpleEngine.popen_uci(self.command, timeout=12)
            self.name = self.engine.id.get("name", "UCI")
        info = self.engine.analyse(board, chess.engine.Limit(depth=self.depth, time=3))
        score, line = info["score"], info["pv"]
        # A search stopped by the time limit is not a depth-complete result.
        if (self.db is not None and info.get("depth", 0) >= self.depth and line
                and not info.get("lowerbound") and not info.get("upperbound")
                and score.pov(board.turn).mate() != 0):
            pov = score.pov(board.turn)
            value = pov.mate() if pov.is_mate() else pov.score()
            try:
                self.db.execute("INSERT OR REPLACE INTO evaluations VALUES (?,?,?,?,?)",
                                (key, self.name, pov.is_mate(), value, " ".join(m.uci() for m in line[:5])))
            except sqlite3.Error:
                self.disconnect()
        return score, line


def analyse(engine, game, player, index):
    board = game.board()
    history = hashlib.sha256()
    score, line = engine.evaluate(board, history)
    cards = []
    alternatives = {}
    nodes = list(game.mainline())
    next_update = 0
    for i, node in enumerate(nodes, 1):
        # A warm cache can return thousands of moves per second. Keep
        # checking cancellation on every move without flooding Tk with labels.
        now = time.monotonic()
        if now >= next_update:
            progress(f"Game {index}    •    Evaluating move {i} of {len(nodes)}")
            next_update = now + 0.1
        else:
            progress()
        before = board.copy(stack=False)
        # Include reversible history so repetition-sensitive positions do
        # not share a cache entry with an unrelated occurrence of the FEN.
        if board.is_irreversible(node.move):
            history = hashlib.sha256()
        else:
            history.update(board.fen(en_passant="fen").encode() + b"\n")
        board.push(node.move)
        after, next_line = engine.evaluate(board, history)
        node.set_eval(after)
        side = "White" if before.turn else "Black"
        loss = (score.pov(before.turn).score(mate_score=10000)
                - after.pov(before.turn).score(mate_score=10000))
        if (loss >= 100 and line and line[0] != node.move
                and player in game.headers[side].casefold()):
            alternatives[i] = line[0]
            answer = before.variation_san(line[:5])
            played = before.variation_san([node.move])
            node.comment += f" Engine suggests {answer}."
            key = hashlib.sha256(before.fen().encode()).hexdigest()
            cards.append((loss, key, before, side, played, answer, score.white(), after.white()))
        score, line = after, next_line
    return cards, alternatives


PAGE = """<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<link rel="icon" href="data:,"><title>Chesswiz • Game study</title>
<style>
body{background:#0d1b24;color:#e8f2ed;font:17px/1.5 system-ui;margin:auto;max-width:870px;padding:4vw}
header,a,b{color:#f6c678}header{letter-spacing:.2em}h1{font-size:2em;margin:.5em 0}
article{display:flex;flex-wrap:wrap;gap:1.5em;margin:2em 0;background:#182d37;border-radius:16px;padding:1.3em}
article>div{flex:1;min-width:220px}svg{width:100%;height:auto}summary,button{cursor:pointer}
button{color:#fff;background:#315969;border:none;padding:10px 16px;border-radius:7px;font:inherit}
summary{color:#81e2c3}small{display:block;margin:1em 0;color:#b6cacf}
</style><header>CHESSWIZ &nbsp; / &nbsp; STUDY</header>"""
REVIEW = """
<script>
const cards = [...document.querySelectorAll('article')];
function read(c){try{return JSON.parse(localStorage.getItem(c.id)) || [0,0]}catch{return [0,0]}}
function refresh(){
 let due=0;
 for (let c of cards) {
  const [level,time] = read(c);
  const later = time>Date.now();
  c.hidden=later && !document.querySelector('input').checked;
  c.style.display = c.hidden ? 'none':'flex';
  c.querySelector('small').textContent=later?'Next review '+new Date(time).toLocaleString():'Due now';
  if (!later) due++;
 }
 document.querySelector('strong').textContent=due+' due now';
}
document.querySelector('input').onchange=refresh;
for(const c of cards) for(const b of c.querySelectorAll('button')) b.onclick=()=>{
 let level=b.value==='yes'?Math.min(5,read(c)[0]+1):0;
 let time=Date.now()+[10,1440,4320,10080,20160,43200][level]*60000;
 try{localStorage.setItem(c.id,JSON.stringify([level,time]))}
 catch{c.querySelector('small').textContent='Browser storage unavailable';return}
 c.querySelector('details').open=false;
 refresh();
};
refresh();setInterval(refresh,60000);
</script>"""


def display(score):
    if score.is_mate():
        return str(score) if score.mate() else "checkmate"
    return f"{score.score() / 100:+.2f}"


def study(folder, games, cards, engine, training):
    unique = {}
    for item in sorted(cards, key=lambda c: -c[0][0]):
        unique.setdefault(item[0][1], item)
    with (folder / "review.pgn").open("w", encoding="utf-8") as f:
        for game in games:
            print(game, end="\n\n", file=f)
    game_label = "1 game" if len(games) == 1 else f"{len(games)} games"
    points = "1 turning point" if len(unique) == 1 else f"{len(unique)} turning points"
    page = [PAGE, f"<h1>{game_label} · {points}</h1>",
            f"<p>{escape(engine)} · <a href='review.pgn'>Annotated games</a></p>"]
    for game in games:
        h = game.headers
        page.append(f"<p>{escape(h['White'])} vs {escape(h['Black'])} · {escape(h['Result'])}</p>")
    if not unique:
        page.append("<p>No alternative gained at least one pawn in this search.</p>")
    else:
        page.append("<p>Scores are in pawns from White’s perspective. # indicates mate.</p>")
    if training and unique:
        page.append("<strong></strong> · <label><input type=checkbox> Show future reviews</label>")
    for card, game in unique.values():
        _, key, board, side, played, answer, old, new = card
        svg = chess.svg.board(board, orientation=board.turn, size=380)
        page.append(f"<article id='cw-{key}'><div>{svg}</div><div>"
                    f"<b>{escape(game.headers[side])}</b><h2>{side} to play</h2>"
                    f"Move {board.fullmove_number} · {escape(game.headers['Event'])}<p>")
        if training:
            page.append("<details><summary>Reveal the line</summary>")
        page.append(f"<p>Played {played} · {display(old)} → {display(new)}</p><b>Try {answer}</b>")
        if training:
            page.append("<p><button>Again</button> <button value=yes>Got it</button></p></details><small></small>")
        page.append("</div></article>")
    if training and unique:
        page.append(REVIEW)
    (folder / "study.html").write_text("".join(page), encoding="utf-8")
    return len(unique)


def run(task, source, snapshot, output, player, depth, limit, voice, *command):
    target = Path(output)
    if target.exists():
        raise ValueError("Output already exists")
    player = player.strip().casefold()
    games = []
    progress("Reading games")
    with (open(source, encoding="utf-8-sig") if source else io.StringIO(snapshot)) as stream:
        while len(games) < int(limit):
            progress()
            game = chess.pgn.read_game(stream)
            if not game:
                break
            if game.errors:
                raise ValueError(f"Cannot read PGN: {game.errors[0]}")
            if (game.board().uci_variant != "chess" or game.board().chess960
                    or not game.board().is_valid()):
                raise ValueError("Choose a standard chess game with a valid starting position")
            if game.next() and any(player in game.headers[k].casefold() for k in ("White", "Black")):
                games.append(game)
    if not games:
        raise ValueError("No matching games with moves. Check the player and PGN.")
    with tempfile.TemporaryDirectory(dir=target.parent, prefix=".study-") as tmp:
        folder = Path(tmp)
        summary = [f"Games processed  {len(games)}"]
        alternatives = {}
        if task != "movie":
            cards = []
            cache = sys.argv[1] if len(sys.argv) == 2 else None
            with closing(Evaluations(command, int(depth), cache)) as engine:
                for i, game in enumerate(games, 1):
                    found, alternatives[i] = analyse(engine, game, player, i)
                    cards.extend((c, game) for c in found)
                    engine.commit()
            count = study(folder, games, cards, engine.name, task != "analysis")
            summary.append(f"Cached evaluations  {engine.hits}")
            summary.append(f"Turning points  {count}")
        if task in ("movie", "package"):
            from chesswiz_movie import render
            for i, game in enumerate(games, 1):
                render(folder, game, i, voice == "1", progress, alternatives.get(i, {}))
            summary.append(f"Movies  {len(games)}")
        progress("Publishing results")
        folder.rename(target)
        return "    •    ".join(summary)


if __name__ == "__main__":
    try:
        import chess.engine
        import chess.pgn
        import chess.svg
        # Read without prefetching a subsequent cancellation request.
        fields = sys.stdin.buffer.raw.readline().rstrip(b"\n").split(b" ")
        send("done", run(*(base64.b64decode(f).decode() for f in fields)))
    except ModuleNotFoundError as exc:
        send("error", f"Missing Python module {exc.name}. Install python-chess and Pillow for python3.")
        sys.exit(1)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        send("error", str(exc) or type(exc).__name__)
        sys.exit(1)
