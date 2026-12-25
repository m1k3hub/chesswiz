#!/usr/bin/env python3
"""Draw the turned Staunton pawn of the 'Merida Staunton' piece set.

  tools/pieces/merida-pawn-gen.py tcl/pieces/merida_staunton.tcl

Everything else in the set is Merida itself.  The pawn uses Merida's font units
(y up, centre 1024, floor 205) and Merida's line weight.  Needs shapely.
"""
import os
import sys

from shapely.geometry import Point, Polygon, box
from shapely.ops import unary_union

CX, FLOOR, LINE = 1024, 205, 68


def bezier(a, b, c, d, n=24):
    for i in range(1, n + 1):
        t = i / n
        u = 1 - t
        yield tuple(u**3 * a[k] + 3 * u * u * t * b[k] + 3 * u * t * t * c[k] + t**3 * d[k] for k in (0, 1))


def turned(start, *segs):
    """Closed symmetric shape from its right-hand edge, bottom to top."""
    pts = [start]
    for s in segs:
        pts += [s] if len(s) == 2 else bezier(pts[-1], *s)
    return Polygon([(CX + x, y) for x, y in pts] + [(CX - x, y) for x, y in reversed(pts)])


# base, then the swept stem, the collar and the ball
FOOT, LOW, HIGH = 405, 915, 1115         # top of the base, bottom and top of the collar
BASE = turned((545, FLOOR), ((590, 205), (590, 250), (590, 285)), ((590, 370), (560, 405), (490, FOOT)))
STEM = turned((490, 330), (490, FOOT), ((470, 590), (205, 660), (190, LOW)), (190, HIGH))
COLLAR = turned((300, LOW), ((400, LOW), (400, HIGH), (300, HIGH)))
BALL = Point(CX, 1405).buffer(335, 48)
OUTER = unary_union([BASE, STEM, COLLAR, BALL])
EDGES = (FOOT, LOW, HIGH)


def cells(width, edge):
    """The areas left between the outline and the lines across the pawn."""
    inner = OUTER.buffer(-edge, 24)
    for e in EDGES:
        inner = inner.difference(box(CX - 700, e - width / 2, CX + 700, e + width / 2))
    return [g for g in getattr(inner, "geoms", [inner]) if g.area > 400]


def d(shape):
    out = []
    for ring in [shape.exterior, *shape.interiors]:
        pts = list(ring.simplify(.6).coords)[:-1]
        out.append("M%d %d" % tuple(round(c) for c in pts[0]) + "".join("L%d %d" % (round(x), round(y)) for x, y in pts[1:]) + "z")
    return " ".join(out)


def main():
    outer, white = d(OUTER), [d(c) for c in cells(LINE, LINE)]
    # white bands on the black pawn, like the ones on Merida's black rook
    rails = []
    for y, half in ((FOOT, 420), (LOW, 250), (HIGH, 250)):
        band = box(CX - half, y - 26, CX + half, y + 26)
        rails.append(d(band.intersection(OUTER.buffer(-40))))
    x0, y0, x1, y1 = (round(v) for v in OUTER.bounds)
    head = '<g\n  scidb:bbox="%d,%d,%d,%d">' % (x0, y0, x1, y1)
    p = lambda style, path: '\n  <path\n%s    d="%s" />' % ('    style="%s"\n' % style if style else "", path)
    ink = "fill:black;stroke:none;fill-rule:evenodd"
    sets = [("wp", head + p(ink, " ".join([outer] + white)) + "\n</g>"),
            ("bp", head + p(ink, " ".join([outer] + rails)) + "\n</g>"),
            ("wp,mask", "<g>" + p("fill:white;stroke:none", outer) + "\n</g>"),
            ("wp,exterior", "<g>" + "".join(p("", c) for c in white) + "\n</g>"),
            ("bp,interior", "<g>" + p("fill:white;stroke:none", " ".join(rails)) + "\n</g>")]
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "merida-pawn-header.txt")) as f:
        text = f.read()
    for key, body in sets:
        text += "set truetype_MeridaStaunton(%s) {\n%s}\n\n" % (key, body)
    for a, b in (("bp,mask", "wp,mask"), ("bp,exterior", "bp,mask")):
        text += "set truetype_MeridaStaunton(%s) $truetype_MeridaStaunton(%s)\n" % (a, b)
    with open(sys.argv[1], "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
