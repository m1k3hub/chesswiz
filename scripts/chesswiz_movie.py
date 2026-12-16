"""Frame and audio renderer for the Automation Center's standard chess replays."""
import io
import shutil
import subprocess
import tempfile
import wave
from functools import lru_cache
from pathlib import Path

import chess
from PIL import Image, ImageDraw, ImageFont

FPS, RATE, TRANSITION = 30, 22050, 10
GOLD, PAPER, MUTED, INK = "#ffcd78", "#f5f4e9", "#9ebec3", "#0b1d27"
SQUARE = 112


@lru_cache(None)
def font(size, bold):
    style = "Bold" if bold else "Medium"
    try:
        return ImageFont.truetype(f"/usr/share/fonts/opentype/inter/Inter-{style}.otf", size)
    except OSError:
        return ImageFont.truetype("DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf", size)


def label(draw, x, y, text, size, color=PAPER, bold=False, width=730):
    text = " ".join(text.split())[:90]
    face = font(size, bold)
    while face.getlength(text) > width:
        text = text[:-2] + "…"
    draw.text((x, y), text, font=face, fill=color, anchor="lm")


@lru_cache(None)
def glyph(piece):
    tile = Image.new("RGBA", (SQUARE * 2, SQUARE * 2))
    draw = ImageDraw.Draw(tile)
    face = ImageFont.truetype("DejaVuSans.ttf", 226)
    solid = chess.Piece(piece.piece_type, chess.BLACK).unicode_symbol()
    x1, y1, x2, y2 = face.getbbox(solid)
    pos = (SQUARE - (x1 + x2) / 2, SQUARE - (y1 + y2) / 2)
    draw.text(pos, solid, font=face, fill="#fffbee" if piece.color else INK,
              stroke_width=3, stroke_fill=INK if piece.color else "#e7eee7")
    if piece.color:
        draw.text(pos, piece.unicode_symbol(), font=face, fill=INK)
    return tile.resize((SQUARE, SQUARE), Image.Resampling.LANCZOS)


def point(square):
    return 100 + chess.square_file(square) * SQUARE, 84 + (7 - chess.square_rank(square)) * SQUARE


def narration(board, move):
    if board.is_castling(move):
        return "Castles king side" if board.is_kingside_castling(move) else "Castles queen side"
    name = chess.piece_name(board.piece_type_at(move.from_square))
    verb = " takes " if board.is_capture(move) else " to "
    file, rank = chess.square_name(move.to_square)
    line = name + verb + ("ay" if file == "a" else file.upper()) + " " + rank
    if move.promotion:
        line += ", promoting to " + chess.piece_name(move.promotion)
    return line


def sequence(game):
    board = game.board()
    yield board, None, "Starting position", [], "The starting position."
    history = []
    for move in game.mainline_moves():
        old = board.copy(stack=False)
        san = board.san(move)
        spoken = narration(board, move)
        status = "Capture" if board.is_capture(move) else "Move"
        if board.is_castling(move):
            status = "Castling"
        if move.promotion:
            status = "Promotion"
        history.append((board.fullmove_number, board.turn, san))
        board.push(move)
        if board.is_check():
            status = "Checkmate" if board.is_checkmate() else "Check"
            spoken += ". " + status
        elif board.is_stalemate():
            status = "Stalemate"
            spoken += ". " + status
        yield board, old, status, history, spoken


def scene(game, board, old, status, history, total, suggestion):
    image = Image.new("RGB", (1920, 1080), INK)
    draw = ImageDraw.Draw(image)
    draw.rectangle((0, 0, 1076, 1080), "#102c34")
    move = board.peek() if old else None
    for sq in chess.SQUARES:
        x, y = point(sq)
        light = bool((chess.square_file(sq) + chess.square_rank(sq)) % 2)
        color = "#efebd8" if light else "#61958c"
        if move and sq in (move.from_square, move.to_square):
            color = "#ffdc8d" if light else "#e7ac49"
        if board.is_check() and sq == board.king(board.turn):
            color = "#ed8469"
        draw.rectangle((x, y, x + 111, y + 111), color)
    for i in range(8):
        label(draw, 55, 140 + i * SQUARE, str(8 - i), 24, MUTED)
        label(draw, 149 + i * SQUARE, 1018, chess.FILE_NAMES[i], 24, MUTED)
    label(draw, 1156, 106, "CHESSWIZ", 34, GOLD, True)
    label(draw, 1584, 106, "GAME REPLAY", 27, MUTED)
    draw.line((1156, 166, 1835, 166), "#32525a", 2)
    for i, side in enumerate(("White", "Black")):
        y = 237 + i * 66
        draw.ellipse((1158, y - 13, 1184, y + 13), PAPER if not i else INK, PAPER, 2)
        label(draw, 1210, y, game.headers[side], 36, bold=True, width=610)
    label(draw, 1156, 422, status.upper(), 30, GOLD, True)
    if history:
        number, white, san = history[-1]
        label(draw, 1150, 530, f"{number}{'.' if white else '...'} {san}", 96, bold=True, width=680)
        pairs = {}
        for n, color, text in history[-8:]:
            pairs.setdefault(n, {})[color] = text
        for i, (n, row) in enumerate(list(pairs.items())[-4:]):
            y = 673 + i * 62
            label(draw, 1156, y, str(n), 29, MUTED)
            for side, text in row.items():
                latest = n == number and side == white
                label(draw, 1270 if side else 1540, y, text, 35, GOLD if latest else PAPER, latest)
    else:
        label(draw, 1156, 524, game.headers["Event"], 52, bold=True, width=680)
        label(draw, 1156, 632, "White to move" if board.turn else "Black to move", 36, MUTED)
    last = len(history) == total
    result = game.headers["Result"]
    if last and board.is_game_over():
        result = board.result()
    caption = "End of line" if result == "*" else f"Result    {result}"
    if suggestion:
        label(draw, 1156, 944, f"Engine choice    {old.variation_san([suggestion])}", 32, GOLD, True)
    else:
        label(draw, 1156, 944, caption if last else f"{len(history)}  /  {total} half-moves", 30, MUTED)
    draw.rectangle((1156, 988, 1835, 996), "#294850")
    if history:
        draw.rectangle((1156, 988, 1156 + 679 * len(history) / total, 996), GOLD)
    return image


def frames(base, board, old):
    moving = {}
    if old:
        move = board.peek()
        moving[move.from_square] = move.to_square
        if old.is_castling(move):
            rank = chess.square_rank(move.from_square)
            short = old.is_kingside_castling(move)
            moving[chess.square(7 if short else 0, rank)] = chess.square(5 if short else 3, rank)
        still = base.copy()
        for sq, piece in old.piece_map().items():
            if sq not in moving:
                still.alpha_composite(glyph(piece), point(sq))
        for i in range(TRANSITION):
            image = still.copy()
            t = (i / TRANSITION) ** 2 * (3 - 2 * i / TRANSITION)
            for sq, dest in moving.items():
                x, y = point(sq)
                dx, dy = point(dest)
                image.alpha_composite(glyph(old.piece_at(sq)), (round(x+t*(dx-x)), round(y+t*(dy-y))))
            yield image
    for sq, piece in board.piece_map().items():
        base.alpha_composite(glyph(piece), point(sq))
    yield base


def frame_timing(durations):
    # Send one opening frame and one transition + landing per move. Map
    # their indices to the same presentation times as the original 30 fps
    # timeline. One final frame ends the last hold at the exact audio length.
    offsets = [0]
    for i, duration in enumerate(durations):
        offsets.append(offsets[-1] + duration - (TRANSITION if i else 0) - 1)
    offsets[-1] -= 1

    def offset(lo, hi):
        if lo == hi:
            return str(offsets[lo])
        mid = (lo + hi) // 2
        last = mid * (TRANSITION + 1)
        return f"if(lte(N,{last}),{offset(lo, mid)},{offset(mid+1, hi)})"

    return f"format=yuv420p,setpts='N+{offset(0, len(durations))}',fps={FPS}"


def render(folder, game, index, voice, progress, alternatives):
    if not shutil.which("ffmpeg") or (voice and not shutil.which("espeak-ng")):
        raise RuntimeError("Install FFmpeg for movies and eSpeak NG for narration.")
    total = sum(1 for _ in game.mainline_moves())
    output = folder / f"replay-{index:02}.mp4"
    with tempfile.TemporaryDirectory(dir=folder) as name:
        tmp = Path(name)
        audio = tmp / "voice.wav"
        durations = []
        with wave.open(str(audio), "wb") as track:
            track.setparams((1, 2, RATE, 0, "NONE", ""))
            for _, old, _, history, spoken in sequence(game):
                if voice:
                    progress(f"Movie {index}    •    Narrating {len(history)} of {total}")
                else:
                    progress()
                suggestion = alternatives.get(len(history))
                if suggestion:
                    spoken += ". The engine preferred " + narration(old, suggestion)
                speech = b""
                if voice:
                    subprocess.run(["espeak-ng", "-v", "en-us", "-s", "148", "-w",
                                    str(tmp / "phrase.wav"), spoken], check=True, timeout=10)
                    with wave.open(str(tmp / "phrase.wav"), "rb") as part:
                        speech = part.readframes(part.getnframes())
                samples = RATE // FPS
                duration = max(55 if old else 74, 16 + len(speech) // (2 * samples))
                if suggestion:
                    duration = max(110, duration)
                if len(history) == total:
                    duration += 54
                durations.append(duration)
                if voice:
                    track.writeframes((bytes(8 * 2 * samples) + speech).ljust(duration * 2 * samples, b"\0"))
        cmd = ["ffmpeg", "-loglevel", "error", "-framerate", str(FPS), "-f", "image2pipe",
               "-vcodec", "mjpeg", "-i", "-"]
        if voice:
            cmd.extend(["-i", str(audio), "-c:a", "aac", "-b:a", "128k"])
        cmd.extend(["-filter_threads", "2", "-vf", frame_timing(durations), "-c:v", "libx264",
                    "-threads", "3", "-preset", "veryfast", "-crf", "16", "-movflags",
                    "+faststart", str(output)])
        with subprocess.Popen(cmd, stdin=subprocess.PIPE) as proc:
            for board, old, status, history, _ in sequence(game):
                progress(f"Movie {index}    •    Rendering {len(history)} of {total}")
                suggestion = alternatives.get(len(history))
                base = scene(game, board, old, status, history, total, suggestion).convert("RGBA")
                for frame in frames(base, board, old):
                    progress()
                    data = io.BytesIO()
                    frame.convert("RGB").save(data, "JPEG", quality=97, subsampling=0)
                    proc.stdin.write(data.getvalue())
            proc.stdin.write(data.getvalue())
            proc.stdin.close()
            if proc.wait():
                raise RuntimeError("FFmpeg could not encode the movie.")
