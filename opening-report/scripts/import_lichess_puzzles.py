#!/usr/bin/env python3
"""Stream-import Lichess CC0 puzzle CSVs (.csv, .csv.gz, .csv.zst, or '-' stdin) into `ics_puzzles`.

Official Lichess Puzzle Database (CC0 public domain):
    https://database.lichess.org/#puzzles

Expected 10 CSV columns (with or without a header row):
    PuzzleId,FEN,Moves,Rating,RatingDeviation,Popularity,NbPlays,Themes,GameUrl,OpeningTags

On PostgreSQL, streams chunks through a TEMP TABLE using native `COPY ... FROM STDIN`
followed by `INSERT INTO ics_puzzles ... ON CONFLICT (id) DO NOTHING`, then atomically
refreshes `ics_puzzle_theme_counts` and runs `ANALYZE ics_puzzles` for blazing-fast
5,000,000+ row ingestion. On SQLite/tests, uses batched `ON CONFLICT DO UPDATE` upserts
and refreshes `ics_puzzle_theme_counts`.

Examples:
    python scripts/import_lichess_puzzles.py lichess_db_puzzle.csv.zst --limit 50000 --min-popularity 80
    zstdcat /tmp/lichess_db_puzzle.csv.zst | python scripts/import_lichess_puzzles.py -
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
import time
from pathlib import Path
from typing import Any, Iterator

from sqlalchemy import create_engine, text
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.engine import Engine

# Ensure opening-report/ is on sys.path when invoked as a standalone script.
_PROJECT_ROOT = Path(__file__).resolve().parent.parent
if str(_PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(_PROJECT_ROOT))

from db.models import Base, IcsPuzzle, IcsPuzzleThemeCount  # noqa: E402
from db.play_state import sync_url  # noqa: E402
from puzzles import refresh_theme_counts_for_engine  # noqa: E402

DEFAULT_BATCH_SIZE = 5000
DEFAULT_PG_CHUNK_SIZE = 250_000

_COPY_COLUMNS = (
    "id, fen, moves, rating, rating_deviation, popularity, "
    "nb_plays, themes, opening_tags, game_url"
)

_CREATE_TEMP_TABLE_SQL = """
CREATE TEMP TABLE _tmp_ics_puzzles (
    id VARCHAR(64) NOT NULL,
    fen TEXT NOT NULL,
    moves TEXT NOT NULL,
    rating INTEGER NOT NULL,
    rating_deviation INTEGER NOT NULL,
    popularity INTEGER NOT NULL,
    nb_plays INTEGER NOT NULL,
    themes TEXT,
    opening_tags TEXT,
    game_url TEXT
) ON COMMIT PRESERVE ROWS
"""

_COPY_FROM_STDIN_SQL = (
    f"COPY _tmp_ics_puzzles ({_COPY_COLUMNS}) FROM STDIN WITH (FORMAT csv, NULL '')"
)

_MERGE_TEMP_SQL = f"""
INSERT INTO ics_puzzles ({_COPY_COLUMNS})
SELECT
    id, fen, moves, rating, rating_deviation, popularity,
    nb_plays, COALESCE(themes, ''), opening_tags, game_url
FROM _tmp_ics_puzzles
ON CONFLICT (id) DO NOTHING
"""


@contextlib.contextmanager
def open_puzzle_stream(path: Path | str) -> Iterator[io.TextIOBase]:
    """Open a .csv, .csv.gz, .csv.zst file (or '-' for stdin) as a UTF-8 text stream."""
    if str(path) == "-":
        yield sys.stdin
        return

    file_path = Path(path)
    lower = file_path.name.lower()
    if lower.endswith(".gz"):
        with gzip.open(file_path, mode="rt", encoding="utf-8", newline="") as fh:
            yield fh
        return

    if lower.endswith(".zst"):
        try:
            import zstandard as zstd  # type: ignore
        except ImportError:
            zstd = None

        if zstd is not None:
            with open(file_path, "rb") as raw:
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
        cmd = (
            [zstdcat, str(file_path)]
            if os.path.basename(zstdcat) == "zstdcat"
            else [zstdcat, "-dc", str(file_path)]
        )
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

    with open(file_path, mode="rt", encoding="utf-8", newline="") as fh:
        yield fh


def _parse_int(raw: str, default: int = 0) -> int | None:
    s = raw.strip() if raw else ""
    if not s:
        return default
    try:
        return int(s)
    except ValueError:
        return None


def _normalize_ws(raw: str) -> str:
    s = raw.strip()
    if "  " in s or "\t" in s or "\n" in s or "\r" in s:
        return " ".join(s.split())
    return s


def _parse_row_tuple(
    row: list[str],
) -> tuple[str, str, str, int, int, int, int, str, str | None, str | None] | None:
    if len(row) < 8:
        return None
    puzzle_id = row[0].strip()
    if not puzzle_id or puzzle_id.lower() == "puzzleid":
        return None
    fen = row[1].strip()
    moves = _normalize_ws(row[2])
    if not fen or " " not in moves:
        return None
    rating = _parse_int(row[3], default=1500)
    rd = _parse_int(row[4], default=75)
    popularity = _parse_int(row[5], default=0)
    nb_plays = _parse_int(row[6], default=0)
    if rating is None or rd is None or popularity is None or nb_plays is None:
        return None
    themes = _normalize_ws(row[7])
    game_url = row[8].strip() if len(row) > 8 and row[8].strip() else None
    opening_tags = row[9].strip() if len(row) > 9 and row[9].strip() else None
    return (
        puzzle_id[:64],
        fen,
        moves,
        rating,
        rd,
        popularity,
        nb_plays,
        themes,
        opening_tags,
        game_url,
    )


def _parse_row(row: list[str]) -> dict[str, Any] | None:
    tup = _parse_row_tuple(row)
    if tup is None:
        return None
    return {
        "id": tup[0],
        "fen": tup[1],
        "moves": tup[2],
        "rating": tup[3],
        "rating_deviation": tup[4],
        "popularity": tup[5],
        "nb_plays": tup[6],
        "themes": tup[7],
        "opening_tags": tup[8],
        "game_url": tup[9],
    }


def _tuple_to_copy_row(
    tup: tuple[str, str, str, int, int, int, int, str, str | None, str | None],
) -> tuple[str, str, str, int, int, int, int, str, str, str]:
    return (
        tup[0],
        tup[1],
        tup[2],
        tup[3],
        tup[4],
        tup[5],
        tup[6],
        tup[7],
        tup[8] or "",
        tup[9] or "",
    )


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
    update_cols = (
        "fen",
        "moves",
        "rating",
        "rating_deviation",
        "popularity",
        "nb_plays",
        "themes",
        "opening_tags",
        "game_url",
    )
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
            from sqlalchemy.orm import sessionmaker

            Session = sessionmaker(engine)
            with Session.begin() as session:
                for item in rows:
                    session.merge(IcsPuzzle(**item))
    return len(rows)


def _flush_postgres_copy_chunk(cur: Any, buf: io.StringIO) -> int:
    buf.seek(0)
    if hasattr(cur, "copy_expert"):
        cur.copy_expert(_COPY_FROM_STDIN_SQL, buf)
    elif hasattr(cur, "copy"):
        with cur.copy(_COPY_FROM_STDIN_SQL) as copy:
            copy.write(buf.read())
    else:
        raise RuntimeError("PostgreSQL DBAPI cursor supports neither copy_expert nor copy")
    cur.execute("SET LOCAL synchronous_commit = off")
    cur.execute(_MERGE_TEMP_SQL)
    inserted = max(0, int(cur.rowcount or 0))
    cur.execute("TRUNCATE _tmp_ics_puzzles")
    return inserted


def _import_postgres_copy(
    engine: Engine,
    stream: io.TextIOBase,
    *,
    limit: int | None,
    min_popularity: int | None,
    chunk_size: int,
    verbose: bool = True,
) -> dict[str, int] | None:
    """Fast chunked PostgreSQL COPY -> TEMP TABLE -> INSERT ... ON CONFLICT DO NOTHING."""
    raw_conn = engine.raw_connection()
    cur = raw_conn.cursor()
    if not (hasattr(cur, "copy_expert") or hasattr(cur, "copy")):
        cur.close()
        raw_conn.close()
        return None

    started = time.monotonic()
    processed = 0
    imported = 0
    skipped = 0
    batches = 0
    chunk_rows = 0
    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\n")

    try:
        cur.execute(_CREATE_TEMP_TABLE_SQL)
        raw_conn.commit()

        reader = csv.reader(stream)
        for raw_row in reader:
            if not raw_row:
                continue
            if raw_row[0].strip().lower() == "puzzleid":
                continue
            tup = _parse_row_tuple(raw_row)
            if tup is None:
                skipped += 1
                continue
            if min_popularity is not None and tup[5] < min_popularity:
                skipped += 1
                continue

            writer.writerow(_tuple_to_copy_row(tup))
            chunk_rows += 1
            processed += 1

            if chunk_rows >= chunk_size:
                imported += _flush_postgres_copy_chunk(cur, buf)
                raw_conn.commit()
                batches += 1
                if verbose:
                    elapsed = time.monotonic() - started
                    rate = int(processed / elapsed) if elapsed > 0 else 0
                    print(
                        f"  chunk {batches}: processed={processed:,} inserted={imported:,} "
                        f"skipped={skipped:,} ({elapsed:.1f}s, {rate:,} rows/s)",
                        file=sys.stderr,
                        flush=True,
                    )
                buf = io.StringIO()
                writer = csv.writer(buf, lineterminator="\n")
                chunk_rows = 0

            if limit is not None and processed >= limit:
                break

        if chunk_rows > 0:
            imported += _flush_postgres_copy_chunk(cur, buf)
            raw_conn.commit()
            batches += 1
            if verbose:
                elapsed = time.monotonic() - started
                rate = int(processed / elapsed) if elapsed > 0 else 0
                print(
                    f"  chunk {batches}: processed={processed:,} inserted={imported:,} "
                    f"skipped={skipped:,} ({elapsed:.1f}s, {rate:,} rows/s)",
                    file=sys.stderr,
                    flush=True,
                )

        cur.execute("DROP TABLE IF EXISTS _tmp_ics_puzzles")
        raw_conn.commit()
    except Exception:
        try:
            raw_conn.rollback()
        except Exception:
            pass
        raise
    finally:
        try:
            cur.close()
        except Exception:
            pass
        try:
            raw_conn.close()
        except Exception:
            pass

    return {
        "imported": imported,
        "processed": processed,
        "skipped": skipped,
        "batches": batches,
    }


def import_puzzles_from_csv(
    csv_path: str | Path,
    *,
    database_url: str = "",
    engine: Engine | None = None,
    limit: int | None = None,
    min_popularity: int | None = None,
    batch_size: int = DEFAULT_BATCH_SIZE,
    pg_chunk_size: int = DEFAULT_PG_CHUNK_SIZE,
    create_tables: bool = True,
    refresh_themes: bool = True,
    analyze: bool = True,
    verbose: bool = True,
) -> dict[str, int]:
    """Stream-import Lichess CC0 CSV puzzles into ``ics_puzzles``.

    Uses fast PostgreSQL ``COPY`` + ``ON CONFLICT DO NOTHING`` when targeting PostgreSQL,
    and batched SQLAlchemy upserts on SQLite/other dialects. Refreshes
    ``ics_puzzle_theme_counts`` (and runs ``ANALYZE`` on PostgreSQL) upon completion.

    Returns ``{"imported": int, "skipped": int, "batches": int, ...}``.
    """
    is_stdin = str(csv_path) == "-"
    if not is_stdin:
        path = Path(csv_path)
        if not path.exists():
            raise FileNotFoundError(f"Puzzle CSV file not found: {path}")
        source: str | Path = path
    else:
        source = "-"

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
        Base.metadata.create_all(
            engine,
            tables=[IcsPuzzle.__table__, IcsPuzzleThemeCount.__table__],
        )

    eff_batch_size = max(1, int(batch_size))
    eff_pg_chunk = max(1, int(pg_chunk_size))
    stats: dict[str, int] | None = None

    try:
        with open_puzzle_stream(source) as stream:
            if engine.dialect.name == "postgresql":
                stats = _import_postgres_copy(
                    engine,
                    stream,
                    limit=limit,
                    min_popularity=min_popularity,
                    chunk_size=eff_pg_chunk,
                    verbose=verbose,
                )

            if stats is None:
                imported = 0
                skipped = 0
                batches = 0
                batch: list[dict[str, Any]] = []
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
                stats = {"imported": imported, "skipped": skipped, "batches": batches}

        if refresh_themes:
            t0 = time.monotonic()
            theme_summary = refresh_theme_counts_for_engine(engine)
            stats["theme_count_total"] = theme_summary["total"]
            stats["theme_kinds"] = theme_summary["themes"]
            if verbose and engine.dialect.name == "postgresql":
                print(
                    f"  refreshed ics_puzzle_theme_counts: total={theme_summary['total']:,} "
                    f"themes={theme_summary['themes']} ({time.monotonic() - t0:.1f}s)",
                    file=sys.stderr,
                    flush=True,
                )

        if analyze and engine.dialect.name == "postgresql":
            t0 = time.monotonic()
            with engine.begin() as conn:
                has_gin = conn.execute(
                    text("SELECT to_regclass('public.ix_ics_puzzles_themes_tsv') IS NOT NULL")
                ).scalar_one()
                if has_gin:
                    conn.execute(text("SELECT gin_clean_pending_list('public.ix_ics_puzzles_themes_tsv')"))
                conn.execute(text("ANALYZE ics_puzzles"))
                conn.execute(text("ANALYZE ics_puzzle_theme_counts"))
            if verbose:
                print(
                    f"  GIN flush + ANALYZE ics_puzzles & ics_puzzle_theme_counts complete ({time.monotonic() - t0:.1f}s)",
                    file=sys.stderr,
                    flush=True,
                )
    finally:
        if owns_engine:
            engine.dispose()

    return stats


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Import Lichess CC0 puzzle CSV (.csv, .csv.gz, .csv.zst, or '-' stdin) into ics_puzzles.",
    )
    parser.add_argument(
        "csv_path",
        help="Path to lichess_db_puzzle.csv (.csv, .csv.gz, .csv.zst) or '-' for stdin",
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
        help=f"Rows per SQLite/fallback DB batch (default: {DEFAULT_BATCH_SIZE})",
    )
    parser.add_argument(
        "--pg-chunk-size",
        type=int,
        default=DEFAULT_PG_CHUNK_SIZE,
        help=f"Rows per PostgreSQL COPY chunk (default: {DEFAULT_PG_CHUNK_SIZE})",
    )
    parser.add_argument(
        "--skip-theme-refresh",
        action="store_true",
        help="Skip recomputing ics_puzzle_theme_counts after import",
    )
    parser.add_argument(
        "--skip-analyze",
        action="store_true",
        help="Skip ANALYZE ics_puzzles on PostgreSQL after import",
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
        pg_chunk_size=args.pg_chunk_size,
        refresh_themes=not args.skip_theme_refresh,
        analyze=not args.skip_analyze,
    )
    print(
        f"Imported {stats['imported']} puzzles in {stats['batches']} batch(es) "
        f"(skipped {stats['skipped']})."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
