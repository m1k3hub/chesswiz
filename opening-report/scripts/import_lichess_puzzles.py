#!/usr/bin/env python3
"""Stream-import Lichess CC0 puzzle CSVs (.csv, .csv.gz, .csv.zst) into `ics_puzzles`.

Official Lichess Puzzle Database (CC0 public domain):
    https://database.lichess.org/#puzzles

Expected 10 CSV columns (with or without a header row):
    PuzzleId,FEN,Moves,Rating,RatingDeviation,Popularity,NbPlays,Themes,GameUrl,OpeningTags

Examples:
    python scripts/import_lichess_puzzles.py lichess_db_puzzle.csv.zst --limit 50000 --min-popularity 80
    python scripts/import_lichess_puzzles.py puzzles.csv --database-url sqlite:///puzzles.db
"""
from __future__ import annotations

import argparse
import contextlib
import csv
import gzip
import io
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Iterator

from sqlalchemy import create_engine
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.engine import Engine

# Ensure opening-report/ is on sys.path when invoked as a standalone script.
_PROJECT_ROOT = Path(__file__).resolve().parent.parent
if str(_PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(_PROJECT_ROOT))

from db.models import Base, IcsPuzzle  # noqa: E402
from db.play_state import sync_url  # noqa: E402

DEFAULT_BATCH_SIZE = 5000


@contextlib.contextmanager
def open_puzzle_stream(path: Path) -> Iterator[io.TextIOBase]:
    """Open a .csv, .csv.gz, or .csv.zst file as a UTF-8 text stream."""
    lower = path.name.lower()
    if lower.endswith(".gz"):
        with gzip.open(path, mode="rt", encoding="utf-8", newline="") as fh:
            yield fh
        return

    if lower.endswith(".zst"):
        try:
            import zstandard as zstd  # type: ignore
        except ImportError:
            zstd = None

        if zstd is not None:
            with open(path, "rb") as raw:
                dctx = zstd.ZstdDecompressor()
                with dctx.stream_reader(raw) as reader:
                    text_stream = io.TextIOWrapper(reader, encoding="utf-8", newline="")
                    try:
                        yield text_stream
                    finally:
                        text_stream.detach()
            return

        zstdcat = shutil.which("zstdcat") or shutil.which("zstd")
        if not zstdcat:
            raise RuntimeError(
                "Cannot decompress .zst file: install the `zstandard` Python package "
                "or ensure `zstdcat` is installed on PATH."
            )
        cmd = [zstdcat, str(path)] if os.path.basename(zstdcat) == "zstdcat" else [zstdcat, "-dc", str(path)]
        proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        assert proc.stdout is not None
        text_stream = io.TextIOWrapper(proc.stdout, encoding="utf-8", newline="")
        try:
            yield text_stream
        finally:
            try:
                text_stream.close()
            except Exception:
                pass
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
        return

    with open(path, mode="rt", encoding="utf-8", newline="") as fh:
        yield fh


def _parse_int(raw: str, default: int = 0) -> int | None:
    s = (raw or "").strip()
    if not s:
        return default
    try:
        return int(s)
    except ValueError:
        return None


def _parse_row(row: list[str]) -> dict[str, Any] | None:
    if len(row) < 8:
        return None
    puzzle_id = row[0].strip()
    if not puzzle_id or puzzle_id.lower() == "puzzleid":
        return None
    fen = row[1].strip()
    moves = " ".join(row[2].strip().split())
    if not fen or len(moves.split()) < 2:
        return None
    rating = _parse_int(row[3], default=1500)
    rd = _parse_int(row[4], default=75)
    popularity = _parse_int(row[5], default=0)
    nb_plays = _parse_int(row[6], default=0)
    if rating is None or rd is None or popularity is None or nb_plays is None:
        return None
    themes = " ".join(row[7].strip().split())
    game_url = row[8].strip() if len(row) > 8 and row[8].strip() else None
    opening_tags = row[9].strip() if len(row) > 9 and row[9].strip() else None
    return {
        "id": puzzle_id[:64],
        "fen": fen,
        "moves": moves,
        "rating": rating,
        "rating_deviation": rd,
        "popularity": popularity,
        "nb_plays": nb_plays,
        "themes": themes,
        "opening_tags": opening_tags,
        "game_url": game_url,
    }


def _upsert_batch(engine: Engine, batch: list[dict[str, Any]]) -> int:
    if not batch:
        return 0
    # Deduplicate by id within the same batch so PostgreSQL ON CONFLICT never hits
    # "ON CONFLICT DO UPDATE command cannot affect row a second time".
    deduped: dict[str, dict[str, Any]] = {}
    for item in batch:
        deduped[item["id"]] = item
    rows = list(deduped.values())

    dialect = engine.dialect.name
    table = IcsPuzzle.__table__
    update_cols = {
        "fen": None,
        "moves": None,
        "rating": None,
        "rating_deviation": None,
        "popularity": None,
        "nb_plays": None,
        "themes": None,
        "opening_tags": None,
        "game_url": None,
    }
    with engine.begin() as conn:
        if dialect == "postgresql":
            stmt = pg_insert(table).values(rows)
            stmt = stmt.on_conflict_do_update(
                index_elements=["id"],
                set_={col: getattr(stmt.excluded, col) for col in update_cols},
            )
            conn.execute(stmt)
        elif dialect == "sqlite":
            stmt = sqlite_insert(table).values(rows)
            stmt = stmt.on_conflict_do_update(
                index_elements=["id"],
                set_={col: getattr(stmt.excluded, col) for col in update_cols},
            )
            conn.execute(stmt)
        else:
            # Generic fallback
            from sqlalchemy.orm import sessionmaker

            Session = sessionmaker(engine)
            with Session.begin() as session:
                for item in rows:
                    session.merge(IcsPuzzle(**item))
    return len(rows)


def import_puzzles_from_csv(
    csv_path: str | Path,
    *,
    database_url: str = "",
    engine: Engine | None = None,
    limit: int | None = None,
    min_popularity: int | None = None,
    batch_size: int = DEFAULT_BATCH_SIZE,
    create_tables: bool = True,
) -> dict[str, int]:
    """Stream-import Lichess CC0 CSV puzzles into ``ics_puzzles`` in batches.

    Returns ``{"imported": int, "skipped": int, "batches": int}``.
    """
    path = Path(csv_path)
    if not path.exists():
        raise FileNotFoundError(f"Puzzle CSV file not found: {path}")

    owns_engine = False
    if engine is None:
        url = (
            database_url.strip()
            or os.environ.get("PLAY_DATABASE_URL", "").strip()
            or os.environ.get("DATABASE_URL", "").strip()
        )
        if not url:
            raise ValueError("Provide --database-url or set PLAY_DATABASE_URL / DATABASE_URL")
        engine = create_engine(sync_url(url), pool_pre_ping=True)
        owns_engine = True

    if create_tables:
        Base.metadata.create_all(engine, tables=[IcsPuzzle.__table__])

    eff_batch_size = max(1, int(batch_size))
    imported = 0
    skipped = 0
    batches = 0
    batch: list[dict[str, Any]] = []

    try:
        with open_puzzle_stream(path) as stream:
            reader = csv.reader(stream)
            for raw_row in reader:
                if not raw_row:
                    continue
                if raw_row[0].strip().lower() == "puzzleid":
                    continue
                parsed = _parse_row(raw_row)
                if parsed is None:
                    skipped += 1
                    continue
                if min_popularity is not None and parsed["popularity"] < min_popularity:
                    skipped += 1
                    continue

                batch.append(parsed)
                if len(batch) >= eff_batch_size:
                    imported += _upsert_batch(engine, batch)
                    batches += 1
                    batch.clear()
                if limit is not None and (imported + len(batch)) >= limit:
                    break

        if batch:
            imported += _upsert_batch(engine, batch)
            batches += 1
            batch.clear()
    finally:
        if owns_engine:
            engine.dispose()

    return {"imported": imported, "skipped": skipped, "batches": batches}


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Import Lichess CC0 puzzle CSV (.csv, .csv.gz, .csv.zst) into ics_puzzles.",
    )
    parser.add_argument(
        "csv_path",
        help="Path to lichess_db_puzzle.csv (.csv, .csv.gz, or .csv.zst)",
    )
    parser.add_argument(
        "--database-url",
        default="",
        help="SQLAlchemy/Postgres/SQLite DB URL (defaults to PLAY_DATABASE_URL or DATABASE_URL)",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=None,
        help="Maximum number of matching puzzles to import",
    )
    parser.add_argument(
        "--min-popularity",
        type=int,
        default=None,
        help="Minimum Lichess popularity score (e.g. 80) to include",
    )
    parser.add_argument(
        "--batch-size",
        type=int,
        default=DEFAULT_BATCH_SIZE,
        help=f"Rows per DB batch (default: {DEFAULT_BATCH_SIZE})",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    stats = import_puzzles_from_csv(
        args.csv_path,
        database_url=args.database_url,
        limit=args.limit,
        min_popularity=args.min_popularity,
        batch_size=args.batch_size,
    )
    print(
        f"Imported {stats['imported']} puzzles in {stats['batches']} batch(es) "
        f"(skipped {stats['skipped']})."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
