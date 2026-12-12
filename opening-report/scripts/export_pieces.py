#!/usr/bin/env python3
"""Export static SVG chess piece sets from Chesswiz Tcl sources (`tcl/pieces/*.tcl`).

Generates clean, self-contained XML SVGs into:
    opening-report/public/pieces/<set>/<code>.svg
for sets: merida, wizard, rhosgfx, celtic, chessnut, burnett
and codes: wK, wQ, wR, wB, wN, wP, bK, bQ, bR, bB, bN, bP
plus `opening-report/public/pieces/LICENSES.md`.

Every generated SVG is validated with `xml.etree.ElementTree.fromstring`.
"""

from __future__ import annotations

import pathlib
import re
import sys
import xml.etree.ElementTree as ET

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
TCL_PIECES_DIR = REPO_ROOT / "tcl" / "pieces"
OUT_DIR = REPO_ROOT / "opening-report" / "public" / "pieces"

PIECE_KEYS = [
    ("wk", "wK"),
    ("wq", "wQ"),
    ("wr", "wR"),
    ("wb", "wB"),
    ("wn", "wN"),
    ("wp", "wP"),
    ("bk", "bK"),
    ("bq", "bQ"),
    ("br", "bR"),
    ("bb", "bB"),
    ("bn", "bN"),
    ("bp", "bP"),
]

SET_SPECS = [
    {
        "id": "merida",
        "tcl": "merida.tcl",
        "label": "Merida",
        "author": "Armando H. Marroquin (converted for Scidb by Gregor Cramer)",
        "license": "GPL-2.0-or-later",
        "source": "tcl/pieces/merida.tcl (http://www.enpassant.dk/chess/fonteng.htm; Lichess COPYING.md)",
        "viewBox": "0 0 2048 2048",
    },
    {
        "id": "wizard",
        "tcl": "wizard.tcl",
        "label": "Wizard",
        "author": "Chesswiz authors",
        "license": "GPL-2.0-or-later",
        "source": "tcl/pieces/wizard.tcl (original Staunton-style piece set drawn for Chesswiz)",
        "viewBox": "0 0 45 45",
    },
    {
        "id": "rhosgfx",
        "tcl": "rhosgfx.tcl",
        "label": "RhosGFX",
        "author": "RhosGFX",
        "license": "CC0-1.0 (Public Domain)",
        "source": "tcl/pieces/rhosgfx.tcl (via lichess-org/lila public/piece/rhosgfx)",
        "viewBox": "0 0 72 72",
    },
    {
        "id": "celtic",
        "tcl": "celtic.tcl",
        "label": "Celtic",
        "author": "Maurizio Monge",
        "license": "MIT",
        "source": "tcl/pieces/celtic.tcl (via lichess-org/lila public/piece/celtic)",
        "viewBox": "0 0 933 933",
    },
    {
        "id": "chessnut",
        "tcl": "chessnut.tcl",
        "label": "Chessnut",
        "author": "Alexis Luengas",
        "license": "Apache-2.0",
        "source": "tcl/pieces/chessnut.tcl (https://github.com/LexLuengas/chessnut-pieces)",
        "viewBox": "0 0 800 800",
    },
    {
        "id": "burnett",
        "tcl": "burnett.tcl",
        "label": "Burnett",
        "author": "Colin M. L. Burnett",
        "license": "GPL-2.0-or-later / CC-BY-SA-3.0 / GFDL",
        "source": "tcl/pieces/burnett.tcl (https://en.wikipedia.org/wiki/Chess_pieces)",
        "viewBox": "0 0 45 45",
    },
]

_TCL_SET_RE = re.compile(r"set\s+(svg|truetype)_([A-Za-z0-9_]+)\(([^)]+)\)\s+")
_SCIDB_ATTR_RE = re.compile(r'\s+scidb:[a-zA-Z0-9_-]+="[^"]*"')
_COMMENT_RE = re.compile(r"<!--.*?-->", re.S)


def parse_tcl_piece_vars(text: str) -> dict[str, tuple[str, str]]:
    """Parse `set (svg|truetype)_Name(key) { ... }` and `$var(ref)` aliases."""
    result: dict[str, tuple[str, str]] = {}
    for match in _TCL_SET_RE.finditer(text):
        kind = match.group(1)
        key = match.group(3)
        pos = match.end()
        if pos >= len(text):
            continue
        if text[pos] == "{":
            depth = 0
            start = pos + 1
            j = pos
            while j < len(text):
                ch = text[j]
                if ch == "{":
                    depth += 1
                elif ch == "}":
                    depth -= 1
                    if depth == 0:
                        result[key] = (kind, text[start:j].strip())
                        break
                j += 1
        elif text[pos] == "$":
            line_end = text.find("\n", pos)
            ref = text[pos : line_end if line_end != -1 else len(text)].strip()
            ref_m = re.search(r"\(([^)]+)\)", ref)
            if ref_m and ref_m.group(1) in result:
                result[key] = result[ref_m.group(1)]
    return result


def extract_inner_elements(markup: str) -> str:
    """Strip outer `<svg ...>` or `<g ...>` wrapper and `scidb:*` attributes."""
    cleaned = _COMMENT_RE.sub("", markup).strip()
    if not cleaned:
        return ""
    cleaned = _SCIDB_ATTR_RE.sub("", cleaned)
    # Remove outer <svg ...>...</svg> or <g ...>...</g> wrapper so we control the root <svg>.
    m_svg = re.match(r"^\s*<svg\b[^>]*>(.*)</svg>\s*$", cleaned, re.S)
    if m_svg:
        return m_svg.group(1).strip()
    m_g = re.match(r"^\s*<g\b[^>]*>(.*)</g>\s*$", cleaned, re.S)
    if m_g:
        return m_g.group(1).strip()
    return cleaned


def build_truetype_merida_svg(
    piece_key: str,
    entries: dict[str, tuple[str, str]],
    view_box: str,
) -> str:
    """Build crisp upright SVG for TrueType Merida pieces (Y-up -> Y-down flip)."""
    is_white = piece_key.startswith("w")
    layers: list[str] = []

    if is_white:
        # Interior white regions slightly over-stroked in white so they tuck cleanly
        # beneath the thick black outlines (zero interior seams, zero outer white halo).
        exterior_raw = entries.get(f"{piece_key},exterior", ("truetype", ""))[1]
        exterior_inner = extract_inner_elements(exterior_raw)
        if exterior_inner:
            layers.append(
                '    <g fill="#ffffff" stroke="#ffffff" stroke-width="14" stroke-linejoin="round">\n'
                f"      {exterior_inner}\n"
                "    </g>"
            )
        outline_raw = entries[piece_key][1]
        outline_inner = extract_inner_elements(outline_raw)
        # Normalize black fill to rich dark charcoal-black for crispness on every theme.
        outline_inner = outline_inner.replace("fill:black", "fill:#141414")
        layers.append(f"    <g>\n      {outline_inner}\n    </g>")
    else:
        # Solid outer silhouette in deep charcoal-black, followed by white interior details.
        mask_raw = entries[f"{piece_key},mask"][1]
        mask_inner = extract_inner_elements(mask_raw)
        mask_inner = mask_inner.replace("fill:white", "fill:#181818")
        layers.append(f"    <g>\n      {mask_inner}\n    </g>")

        interior_raw = entries.get(f"{piece_key},interior", ("truetype", ""))[1]
        interior_inner = extract_inner_elements(interior_raw)
        if interior_inner:
            layers.append(f"    <g>\n      {interior_inner}\n    </g>")

    body = "\n".join(layers)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{view_box}">\n'
        '  <g transform="translate(0, 2048) scale(1, -1)">\n'
        f"{body}\n"
        "  </g>\n"
        "</svg>\n"
    )


def build_svg_piece(
    piece_key: str,
    entries: dict[str, tuple[str, str]],
    view_box: str,
) -> str:
    """Build clean self-contained SVG for vector (`svg_*`) piece sets."""
    kind, raw = entries[piece_key]
    if kind == "truetype":
        return build_truetype_merida_svg(piece_key, entries, view_box)

    inner = extract_inner_elements(raw)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{view_box}">\n'
        f"  {inner}\n"
        "</svg>\n"
    )


def validate_svg(svg_text: str, path: pathlib.Path) -> None:
    """Verify XML well-formedness, SVG namespace, viewBox, and path presence."""
    try:
        root = ET.fromstring(svg_text)
    except ET.ParseError as exc:
        raise ValueError(f"Invalid XML in {path}: {exc}") from exc

    if root.tag != "{http://www.w3.org/2000/svg}svg":
        raise ValueError(f"Unexpected root tag in {path}: {root.tag}")

    view_box = root.attrib.get("viewBox", "")
    parts = view_box.split()
    if len(parts) != 4:
        raise ValueError(f"Missing or invalid viewBox in {path}: {view_box!r}")
    for p in parts:
        float(p)

    paths = root.findall(".//{http://www.w3.org/2000/svg}path")
    if not paths:
        raise ValueError(f"No <path> elements found in {path}")

    if "scidb:" in svg_text:
        raise ValueError(f"Stray scidb: attribute in {path}")


def write_licenses_md(out_dir: pathlib.Path) -> None:
    lines = [
        "# Chess Piece Set Licenses & Attributions",
        "",
        "Static SVG piece sets in this directory are generated by",
        "`opening-report/scripts/export_pieces.py` from Chesswiz's audited Tcl",
        "piece definitions (`tcl/pieces/*.tcl`; see `docs/legal/ASSET_LICENSE_AUDIT.md`).",
        "",
        "| Piece Set | Directory | Author(s) | License | Source |",
        "| --- | --- | --- | --- | --- |",
    ]
    for spec in SET_SPECS:
        lines.append(
            f"| {spec['label']} | `{spec['id']}/` | {spec['author']} "
            f"| {spec['license']} | {spec['source']} |"
        )
    lines.extend(
        [
            "",
            "## Files per set",
            "",
            "Each set directory contains 12 self-contained SVG files:",
            "`wK.svg`, `wQ.svg`, `wR.svg`, `wB.svg`, `wN.svg`, `wP.svg`,",
            "`bK.svg`, `bQ.svg`, `bR.svg`, `bB.svg`, `bN.svg`, `bP.svg`.",
            "",
            "All sets included here carry permissive or copyleft open-source licenses",
            "compatible with web distribution and commercial deployment.",
            "",
        ]
    )
    (out_dir / "LICENSES.md").write_text("\n".join(lines), encoding="utf-8")


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    exported = 0

    for spec in SET_SPECS:
        tcl_path = TCL_PIECES_DIR / spec["tcl"]
        if not tcl_path.exists():
            print(f"ERROR: missing source file {tcl_path}", file=sys.stderr)
            return 1

        text = tcl_path.read_text(encoding="utf-8")
        entries = parse_tcl_piece_vars(text)

        set_dir = OUT_DIR / spec["id"]
        set_dir.mkdir(parents=True, exist_ok=True)

        for tcl_key, out_code in PIECE_KEYS:
            if tcl_key not in entries:
                print(
                    f"ERROR: missing piece {tcl_key!r} in {tcl_path}",
                    file=sys.stderr,
                )
                return 1

            svg_text = build_svg_piece(tcl_key, entries, spec["viewBox"])
            out_path = set_dir / f"{out_code}.svg"
            validate_svg(svg_text, out_path)
            out_path.write_text(svg_text, encoding="utf-8")
            exported += 1

    write_licenses_md(OUT_DIR)
    print(f"Exported and validated {exported} SVG pieces across {len(SET_SPECS)} sets into {OUT_DIR}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
