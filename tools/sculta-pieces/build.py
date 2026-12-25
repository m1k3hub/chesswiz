#!/usr/bin/env python3
"""Build the Staunton chess pieces with sculta.

  tools/sculta-pieces/build.py [--out web3d/pieces/pieces.bin] [--keep DIR] [--fine]

Five pieces are turned; the knight's head is lofted, carved and remeshed.
--fine keeps every triangle of the knight, for close-up renders.
The outline helpers and the foot come from tools/blender-pieces/pieces.py.
Needs sculta (https://github.com/wrong-nebula/sculta), not Blender or numpy.
"""
import argparse
import ast
import json
import math
import os
import struct
import subprocess
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
SEG = 64


def outline_helpers():
    """Profile, base and collar, without importing Blender's bpy."""
    path = os.path.join(ROOT, "tools/blender-pieces/pieces.py")
    with open(path, encoding="utf-8") as f:
        tree = ast.parse(f.read())
    tree.body = [n for n in tree.body if getattr(n, "name", "") in ("Profile", "base", "collar")]
    scope = {"math": math}
    exec(compile(tree, path, "exec"), scope)
    return scope["Profile"], scope["base"], scope["collar"]


Profile, base, collar = outline_helpers()


def turned(p):
    points = []
    for r, z in p.p:
        q = (round(max(r, 0.0), 5), round(z, 5))
        if not points or q != points[-1]:
            points.append(q)
    return "revolve([%s],segs=%d)" % (",".join("(%g,%g)" % q for q in points), SEG)


def pawn():
    p = base(0.300, 0.205)
    p.A(0.092, 0.395, -0.056, 14)
    collar(p, 0.398, 0.172, h=0.030, r_in=0.085)
    p.L(0.074, 0.440)
    p.ball(0.545, 0.118, 18)
    return "piece = %s | smooth(38)" % turned(p)


def rook():
    p = base(0.345, 0.250)
    p.A(0.176, 0.480, -0.034, 14)
    collar(p, 0.482, 0.215, h=0.030, r_in=0.176)
    p.A(0.256, 0.630, -0.026, 10)
    p.L(0.264, 0.640).L(0.264, 0.776)
    p.A(0.255, 0.785, 0.003, 3)
    p.L(0.203, 0.785).L(0.196, 0.778).L(0.190, 0.700)
    p.A(0.0, 0.712, 0.0)
    return """_body = %s
_notch = [box(0.16,0.062,0.16,at=(0.24,0,0.802)) | rot(0,0,60*k) for k in range(6)]
piece = _body | cut(_notch) | smooth(38)""" % turned(p)


def bishop():
    p = base(0.330, 0.235)
    p.A(0.106, 0.545, -0.050, 16)
    collar(p, 0.548, 0.185, h=0.032, r_in=0.146)
    collar(p, 0.588, 0.148, h=0.022, r_in=0.090)
    p.L(0.084, 0.625)
    p.A(0.141, 0.722, 0.024, 9)
    p.A(0.106, 0.845, 0.015, 9)
    p.A(0.022, 0.938, 0.014, 9)
    p.L(0.020, 0.942)
    p.ball(0.967, 0.030, 10)
    return """_body = %s
piece = _body | cut(box(0.40,0.30,0.026,rot=(0,-40,0),at=(0,-0.165,0.805))) | smooth(38)""" % turned(p)


def queen():
    p = base(0.365, 0.245)
    p.A(0.116, 0.640, -0.060, 18)
    collar(p, 0.642, 0.200, h=0.034, r_in=0.166)
    collar(p, 0.684, 0.163, h=0.024, r_in=0.108)
    p.L(0.102, 0.715)
    p.A(0.238, 0.992, -0.036, 16)      # the flaring cup, cut into a coronet
    p.A(0.206, 0.996, 0.003, 3)
    p.L(0.172, 0.966)
    p.A(0.045, 1.034, 0.020, 12)       # dome inside it
    p.L(0.030, 1.040)
    p.ball(1.081, 0.044, 14)
    return """_body = %s
_scallop = [cyl(0.052,0.14,segs=28,axis=x,at=(0.24,0,1.014)) | rot(0,0,45*k) for k in range(8)]
piece = _body | cut(_scallop) | smooth(38)""" % turned(p)


def king():
    p = base(0.385, 0.255)
    p.A(0.126, 0.700, -0.066, 18)
    collar(p, 0.702, 0.210, h=0.036, r_in=0.176)
    collar(p, 0.746, 0.173, h=0.026, r_in=0.116)
    p.L(0.108, 0.780)
    p.A(0.214, 0.972, -0.042, 14)
    p.L(0.232, 0.982)
    p.A(0.232, 1.028, 0.014, 8)
    p.L(0.200, 1.032)
    p.A(0.060, 1.110, 0.022, 10)
    p.L(0.048, 1.114)
    p.L(0.064, 1.120).A(0.064, 1.140, 0.007, 5).L(0.0, 1.142)
    # cross pattee in the XZ plane: (x, height above its foot)
    half = [(0.024, 0.0), (0.019, 0.088), (0.074, 0.076), (0.074, 0.152), (0.019, 0.140), (0.036, 0.190)]
    cross = half + [(-x, z) for x, z in reversed(half)]
    return """_body = %s
_cross = extrude2d([%s],-0.022,0.022) | bevel(all,0.005) | rot(90,0,0) | move(0,0,1.130)
piece = _body | add(_cross) | smooth(38)""" % (turned(p), ",".join("(%g,%g)" % q for q in cross))


def ring(lo, hi, w, n=96, e=2.35):
    """Rounded cross-section between lo and hi, half-width w."""
    c, d, pts = (lo + hi) / 2, (hi - lo) / 2, []
    for i in range(n):
        t = math.tau * i / n; x, y = math.cos(t), math.sin(t)
        pts.append("(%.4f,%.4f)" % (w * math.copysign(abs(x) ** (2 / e), x), c + d * math.copysign(abs(y) ** (2 / e), y)))
    return "[" + ",".join(pts) + "]"

def curve(rows, step):
    """Catmull-Rom through rows of numbers, resampled for a smooth loft."""
    out = []
    for i in range(len(rows) - 1):
        a, b, c, d = rows[max(i - 1, 0)], rows[i], rows[i + 1], rows[min(i + 2, len(rows) - 1)]
        for k in range(step):
            t = k / step
            out.append([.5 * (2*q + (r-p)*t + (2*p-5*q+4*r-s)*t*t + (3*q-p-3*r+s)*t**3) for p, q, r, s in zip(a, b, c, d)])
    return out + [list(rows[-1])]

def loft(rows, step=3):
    return "loft([%s])" % ",".join("(%.4f,%s)" % (z, ring(lo, hi, w)) for z, lo, hi, w in curve(rows, step))

#        z     front   back   half-width
NECK = [(.225,-.170, .200,.172),(.300,-.196, .208,.158),(.370,-.190, .213,.144),(.440,-.158, .214,.132),(.500,-.122, .211,.122),
        (.560,-.102, .203,.115),(.620,-.100, .189,.106),(.680,-.095, .166,.097),(.740,-.090, .132,.087),(.790,-.075, .090,.074),(.822,-.045, .045,.050)]
#        along  jaw   brow   half-width     (from the poll towards the nose)
HEAD = [(-.030,-.060,.066,.066),(.020,-.110,.084,.084),(.080,-.150,.084,.092),(.140,-.142,.071,.086),(.200,-.104,.056,.073),
        (.260,-.082,.049,.064),(.310,-.077,.047,.061),(.352,-.075,.047,.062),(.380,-.062,.038,.053),(.396,-.046,.024,.038),(.404,-.024,.004,.018)]
POLL, TILT = (0.0, .745), 126.0
_s, _c = math.sin(math.radians(TILT)), math.cos(math.radians(TILT))
def at(x, along, up):
    """A point given in head coordinates."""
    return (x, POLL[0] - _s * along + _c * up, POLL[1] + _c * along + _s * up)
def v(p): return "(%.4f,%.4f,%.4f)" % tuple(p)
def ell(rx, ry, rz, p, rot=(0, 0, 0)):
    return "(sphere(1,segs=32,rings=20) | scale(%g,%g,%g) | rot(%g,%g,%g) | move%s)" % (rx, ry, rz, *rot, v(p))

E = 2.35
def section(rows, t):
    r = min(curve(rows, 12), key=lambda q: abs(q[0] - t)); return r[1:]
def side(rows, t, u):
    """Half-width of the surface at height t and front-to-back position u."""
    lo, hi, w = section(rows, t); k = min(1, abs((u - (lo + hi) / 2) / ((hi - lo) / 2)))
    return w * (1 - k ** E) ** (1 / E)

def tube(pts, r): return "tube([%s],r=%g)" % (",".join(map(v, pts)), r)

def knight(fine=False):
    """A horse that looks toward -Y: lofted neck and skull, with the features added and cut."""
    p = base(0.345, 0.250); p.A(0.238, 0.205, -0.008); collar(p, 0.205, 0.262, h=0.030, r_in=0.236); p.L(0.0, 0.243)
    L = ["_foot = " + turned(p), "_neck = " + loft(NECK),
         "_skull = %s | rot(%g,0,0) | move(0,%g,%g)" % (loft(HEAD), TILT, *POLL)]
    add, cut, eye = [], [], []
    R = (TILT, 0, 0)
    for s in (-1, 1):
        add.append(ell(.034, .082, .084, at(s * .072, .068, -.062)))                       # cheek disc
        h = side(HEAD, .150, .012)
        add.append(ell(.014, .024, .040, at(s * (h - .011), .150, .016), R))                # swelling round the eye
        cut.append(ell(.010, .0135, .0245, at(s * (h + .0045), .150, .012), R))             # socket
        eye.append(ell(.010, .0100, .0190, at(s * (h - .0075), .150, .012), R))
        h = side(HEAD, .35, .010)
        add.append(ell(.014, .024, .030, at(s * (h - .006), .348, .010), R))                # flared nostril
        cut.append(ell(.010, .008, .014, at(s * (h + .010), .360, .012), R))
        ear = "loft([%s])" % ",".join("(%.4f,%s)" % (z, ring(-d, d, w, 24, 2)) for z, d, w in curve([(0,.034,.034),(.045,.034,.037),(.09,.026,.029),(.135,.011,.012),(.150,.004,.004)], 3))
        add.append("(%s | rot(-14,%g,%g) | move(%g,0.020,0.768))" % (ear, s * 9, s * 18, s * .043))
        cut.append("(%s | rot(-14,%g,%g) | move(%g,0.020,0.768))" % (ell(.017, .020, .044, (0, -.034, .078)), s * 9, s * 18, s * .043))
        m = [(a, u) for a, u in ((.425, -.030), (.38, -.030), (.34, -.029), (.30, -.034), (.275, -.043))]    # mouth: a groove round each side
        cut.append(tube([at(s * (side(HEAD, min(a, .396), u) + .001 if a < .4 else 0), a, u) for a, u in m], .0058))
    cut.append(tube([at(x, .3965 - 2.2 * x * x, -.030) for x in (-.05, -.03, -.01, .01, .03, .05)], .0058))
    # mane: locks laid from the middle of the back round each side, sweeping down as they go
    prof = "[%s]" % ",".join("(%.4f,%.4f)" % (.0155 * math.cos(math.tau * a / 12), .0155 * math.sin(math.tau * a / 12)) for a in range(12))
    for i in range(18):
        z = .806 - .0305 * i
        reach = 1.02 if i > 2 else .80 + .07 * i
        for s in (-1, 1):
            pts = []
            for q in range(9):
                f = q / 8; pz = max(.232, z - .075 * f ** 1.25); lo, hi, w = section(NECK, pz); t = reach * f
                pts.append((s * w * math.sin(t) ** (2 / E), (lo + hi) / 2 + (hi - lo) / 2 * math.cos(t) ** (2 / E), pz))
            add.append("sweep(%s,[%s],scale_end=0.35)" % (prof, ",".join(map(v, pts))))
    L.append("_solid = add([_neck,_skull,%s])" % ",".join(add))
    L.append("_head = _solid | cut([%s]) | add([%s]) | remesh(voxel_size=0.004)%s"
             % (",".join(cut), ",".join(eye), "" if fine else " | decimate(ratio=0.2)"))
    L.append("_trim = _head | cut(box(1,1,0.4,at=(0,0,0.03)))")
    L.append("piece = _trim | add(_foot) | smooth(38)")
    return "\n".join(L)


BUILDERS = {"p": pawn, "r": rook, "n": knight, "b": bishop, "q": queen, "k": king}


def read_glb(path):
    """[(position, normal)] triples of every triangle corner, turned back to Z up."""
    with open(path, "rb") as f:
        data = f.read()
    size = struct.unpack_from("<I", data, 12)[0]
    doc, blob = json.loads(data[20:20 + size]), 28 + size

    def values(index):
        a = doc["accessors"][index]
        view = doc["bufferViews"][a["bufferView"]]
        width = {"SCALAR": 1, "VEC3": 3}[a["type"]]
        code = {5121: "B", 5123: "H", 5125: "I", 5126: "f"}[a["componentType"]]
        item = struct.Struct("<%d%s" % (width, code))
        start = blob + view.get("byteOffset", 0) + a.get("byteOffset", 0)
        step = view.get("byteStride", item.size)
        return [item.unpack_from(data, start + i * step) for i in range(a["count"])]

    for node in doc["nodes"]:
        if set(node) & {"matrix", "translation", "rotation", "scale"}:
            raise SystemExit("unexpected node transform in " + path)
    corners = []
    for mesh in doc["meshes"]:
        for prim in mesh["primitives"]:
            pos, nor = (values(prim["attributes"][k]) for k in ("POSITION", "NORMAL"))
            for i, in values(prim["indices"]):
                (x, y, z), (u, v, w) = pos[i], nor[i]
                corners.append(((x, -z, y), (u, -w, v)))
    return corners


def pack(code, corners):
    """One CWP1 record; the layout is described in blender-pieces/pieces.py:write_web."""
    keys, idx = {}, []
    for t in range(0, len(corners), 3):
        tri = [tuple(round(c * 16384) for c in p) + tuple(round(c * 127) for c in n)
               for p, n in corners[t:t + 3]]
        if len({q[:3] for q in tri}) == 3:       # drop triangles the rounding collapsed
            idx += [keys.setdefault(q, len(keys)) for q in tri]
    pos = [c for q in keys for c in q[:3]]
    nor = [c for q in keys for c in q[3:]]
    out = struct.pack("<B3xII", ord(code), len(keys), len(idx)) + struct.pack("<%dh" % len(pos), *pos)
    out += bytes(-len(out) % 4) + struct.pack("<%db" % len(nor), *nor)
    out += bytes(-len(out) % 4) + struct.pack("<%dI" % len(idx), *idx)
    print("%s %6d vertices %6d triangles" % (code, len(keys), len(idx) // 3))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", default=os.path.join(ROOT, "web3d/pieces/pieces.bin"))
    ap.add_argument("--keep", help="also keep the .sculta and .glb files here")
    ap.add_argument("--fine", action="store_true", help="do not reduce the knight's triangles")
    args = ap.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        work = args.keep or tmp
        os.makedirs(work, exist_ok=True)
        records = {}
        for code, build in BUILDERS.items():
            src, glb = (os.path.join(work, build.__name__ + e) for e in (".sculta", ".glb"))
            with open(src, "w", encoding="utf-8") as f:
                f.write((build(args.fine) if code == "n" else build()) + "\n")
            run = subprocess.run(["sculta", "eval", "--strict", "--scene", "--out", glb, src],
                                 capture_output=True, text=True)
            if run.returncode or "WARN" in run.stdout + run.stderr:
                raise SystemExit("%s:\n%s%s" % (src, run.stdout, run.stderr))
            records[code] = pack(code, read_glb(glb))
    data = b"CWP1" + struct.pack("<I", 6) + b"".join(records[c] for c in "prnbqk")
    with open(args.out, "wb") as f:
        f.write(data)
    print("%s: %d bytes" % (args.out, len(data)))


if __name__ == "__main__":
    main()
