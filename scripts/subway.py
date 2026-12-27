#!/usr/bin/env python3
"""Makes DMaps/Resources/subway-nyc.json, the subway's lines as drawn on the map, from the MTA's
schedule data (GTFS): unzip https://rrgtfsfeeds.s3.amazonaws.com/gtfs_subway.zip somewhere and run
    scripts/subway.py <that folder>
Each color (a trunk: 1/2/3 red, A/C/E blue…) gets its track once, however many services share it."""
import csv, heapq, json, math, os, sys
from collections import defaultdict

src = sys.argv[1]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "DMaps", "Resources", "subway-nyc.json")

routes = {r["route_id"]: r for r in csv.DictReader(open(os.path.join(src, "routes.txt")))}
shape_route = {}
for t in csv.DictReader(open(os.path.join(src, "trips.txt"))):
    if t["shape_id"]: shape_route[t["shape_id"]] = t["route_id"]
shapes = defaultdict(list)
for r in csv.DictReader(open(os.path.join(src, "shapes.txt"))):
    shapes[r["shape_id"]].append((int(r["shape_pt_sequence"]), round(float(r["shape_pt_lat"]), 6), round(float(r["shape_pt_lon"]), 6)))

def simplify(pts, tol=0.000004):
    """Douglas-Peucker, about 0.4 m."""
    if len(pts) < 3: return pts
    keep = [False] * len(pts); keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        (ay, ax), (by, bx) = pts[a], pts[b]
        dx, dy = bx - ax, by - ay
        n = (dx * dx + dy * dy) ** 0.5
        worst, at = 0, None
        for i in range(a + 1, b):
            py, px = pts[i]
            d = abs(dy * (px - ax) - dx * (py - ay)) / n if n else ((px - ax) ** 2 + (py - ay) ** 2) ** 0.5
            if d > worst: worst, at = d, i
        if at is not None and worst > tol:
            keep[at] = True; stack += [(a, at), (at, b)]
    return [p for p, k in zip(pts, keep) if k]

def smooth(pts, steps=10):
    """The MTA's shapes turn in a few straight pieces. A curve is put through their points
    (centripetal Catmull-Rom, which doesn't overshoot), wherever the track bends."""
    import math
    if len(pts) < 3: return pts
    k = math.cos(math.radians(40.7))
    P = [(lo * k, la) for la, lo in pts]
    def bend(i):
        if i <= 0 or i >= len(P) - 1: return 0
        a = math.atan2(P[i][1] - P[i-1][1], P[i][0] - P[i-1][0]); b = math.atan2(P[i+1][1] - P[i][1], P[i+1][0] - P[i][0])
        return abs((b - a + math.pi) % (2 * math.pi) - math.pi)
    out = [pts[0]]
    for i in range(len(P) - 1):
        p1, p2 = P[i], P[i + 1]
        if max(bend(i), bend(i + 1)) > math.radians(1.5):
            p0 = P[i - 1] if i > 0 else (2 * p1[0] - p2[0], 2 * p1[1] - p2[1])
            p3 = P[i + 2] if i + 2 < len(P) else (2 * p2[0] - p1[0], 2 * p2[1] - p1[1])
            d = lambda a, b: max(math.hypot(b[0] - a[0], b[1] - a[1]) ** 0.5, 1e-9)
            t0 = 0; t1 = t0 + d(p0, p1); t2 = t1 + d(p1, p2); t3 = t2 + d(p2, p3)
            for n in range(1, steps):
                t = t1 + (t2 - t1) * n / steps
                def mix(a, b, ta, tb): return tuple(a[j] * (tb - t) / (tb - ta) + b[j] * (t - ta) / (tb - ta) for j in (0, 1))
                a1, a2, a3 = mix(p0, p1, t0, t1), mix(p1, p2, t1, t2), mix(p2, p3, t2, t3)
                b1, b2 = mix(a1, a2, t0, t2), mix(a2, a3, t1, t3)
                c = mix(b1, b2, t1, t2)
                out.append((round(c[1], 6), round(c[0] / k, 6)))
        out.append(pts[i + 1])
    return out

def label(route, rid):
    """The letter or number on the train. Express variants (6X, 7X, FX) go by their line's."""
    n = route["route_short_name"] or rid
    return n[:-1] if len(n) > 1 and n.endswith("X") else n

# Apple Maps' colors for the lines on its dark transit map, sampled from it: brighter than the
# MTA's own (whose blue and brown are too dark to read on a dark map).
OFFICIAL = {**dict.fromkeys("ACE", "2A9BF8"), **dict.fromkeys("BDFM", "FF9B26"), "G": "5AD091", **dict.fromkeys("JZ", "B88C38"),
            "L": "A4A4A4", **dict.fromkeys("NQRW", "FFE04B"), **dict.fromkeys("123", "FF3B3B"), **dict.fromkeys("456", "16B131"),
            "7": "C263D6", "S": "A4A4A5", "SIR": "2A9BF8"}
def color_of(route, rid):
    return OFFICIAL.get(label(route, rid)) or (route["route_color"] or "808183").upper()

groups = defaultdict(lambda: {"routes": set(), "shapes": []})
# The express trains with their own sign (a diamond): where each one runs express. Elsewhere it
# makes the same stops as its line, and goes by the line's sign.
EXPRESS = {"6X": lambda la, lo: la > 40.8075,                # the Bronx, north of 3 Av-138 St
           "7X": lambda la, lo: lo > -73.9400,               # Queens, east of Queensboro Plaza
           "FX": lambda la, lo: 40.644 < la < 40.692}        # Brooklyn, Jay St to Church Av
import re
for sid, pts in shapes.items():
    rid = shape_route.get(sid) or sid.split(".")[0]
    # One direction's shapes only (the other's are the same track backwards): every run then
    # points the same way along its line, which the side-by-side offsets below rely on.
    way = re.search(r"\.+([NS])", sid)
    if way and way.group(1) == "S": continue
    route = routes.get(rid)
    if not route: continue
    color = color_of(route, rid)
    g = groups[color]
    g["routes"].add(label(route, rid))
    g["shapes"].append((label(route, rid), [(la, lo) for _, la, lo in sorted(pts)], EXPRESS.get(rid)))

def edge_of(a, b): return (a, b) if a < b else (b, a)

result = []
for color, g in sorted(groups.items()):
    # Which trains run on each stretch of this color's track.
    on = defaultdict(set)
    for name, pts, express in g["shapes"]:
        for a, b in zip(pts, pts[1:]):
            if a != b: on[edge_of(a, b)].add(name + "X" if express and express(*a) and express(*b) else name)
    # A shape sometimes jumps straight from one point to another where the track really goes
    # round by points other shapes drew (the R over the bridge: Canal St straight to Prince St).
    # Such a jump isn't track: its trains go onto the way round, and it isn't drawn.
    def far(a, b): return math.hypot((a[0] - b[0]) * 111000, (a[1] - b[1]) * 84000)
    near = defaultdict(set)
    for a, b in on: near[a].add(b); near[b].add(a)
    jumps = set()
    for edge in sorted(on, key=lambda e: -far(*e)):
        a, b = edge
        reach = far(a, b)
        if reach < 300: break
        best, back, heap = {a: 0}, {}, [(0, a)]
        while heap:
            d, u = heapq.heappop(heap)
            if u == b or d > best[u]: continue
            for v in near[u]:
                if edge_of(u, v) == edge or edge_of(u, v) in jumps: continue
                nd = d + far(u, v)
                if nd <= reach * 1.6 and nd < best.get(v, 1e18):
                    best[v] = nd; back[v] = u; heapq.heappush(heap, (nd, v))
        if b not in best: continue
        hops, u = 0, b
        while u != a: hops += 1; u = back[u]
        if hops < 3: continue
        jumps.add(edge)
        u = b
        while u != a:
            on[edge_of(u, back[u])] |= on[edge]; u = back[u]
    seen, runs = set(jumps), []
    def close(run, names):
        if len(run) > 1: runs.append({"routes": sorted(names), "pts": smooth(run)})
    # Longest first: the full runs go in whole, and the short turns add only what they don't share.
    # A run ends where the track was drawn already, or where the trains on it change.
    for _, pts, _ in sorted(g["shapes"], key=lambda s: len(s[1]), reverse=True):
        run, names = [], None
        for a, b in zip(pts, pts[1:]):
            if a == b: continue
            edge = edge_of(a, b)
            if edge in seen:
                close(run, names); run, names = [], None
                continue
            seen.add(edge)
            if names is not None and on[edge] != names:
                close(run, names); run = []
            if not run: run = [a]
            names = on[edge]
            run.append(b)
        close(run, names)
    result.append({"color": color, "routes": sorted(g["routes"]), "runs": runs})

# Where lines of different colors share a street, they're drawn side by side: each point gets a
# place across the track ("offset", in line widths; 0 on its own, ±0.5 for two lines together,
# -1/0/+1 for three), which the app turns into screen points at whatever zoom. Two lines are
# together where they come within 14 m, running the same way.
import math
KX, KY = 111320 * math.cos(math.radians(40.7)), 110540
def xy(p): return (p[1] * KX, p[0] * KY)
def dense(pts, step=10):
    """The same path as points evenly spaced along it (about `step` meters apart), ends kept: what
    follows smooths over a number of points, and that has to mean a distance."""
    total = sum(math.hypot(xy(b)[0] - xy(a)[0], xy(b)[1] - xy(a)[1]) for a, b in zip(pts, pts[1:]))
    n = max(1, round(total / step))
    gap, out, need = total / n, [pts[0]], total / n
    for a, b in zip(pts, pts[1:]):
        (ax, ay), (bx, by) = xy(a), xy(b)
        seg, at = math.hypot(bx - ax, by - ay), 0.0
        while seg - at >= need - 1e-9 and len(out) < n:
            at += need
            t = at / seg if seg else 0
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
            need = gap
        need -= seg - at
    out.append(pts[-1])
    return out
CELL = 30
grid = defaultdict(list)     # cell -> (color index, run, point, x, y, dx, dy)
RUNS = []
for ci, line in enumerate(result):
    for r in line["runs"]:
        r["pts"] = dense(r["pts"])
        r["ci"] = ci
        r["xy"] = P = [xy(p) for p in r["pts"]]
        r["dir"] = []
        for i in range(len(P)):
            a, b = P[max(i - 1, 0)], P[min(i + 1, len(P) - 1)]
            d = math.hypot(b[0] - a[0], b[1] - a[1]) or 1
            r["dir"].append(((b[0] - a[0]) / d, (b[1] - a[1]) / d))
            grid[(int(P[i][0] // CELL), int(P[i][1] // CELL))].append((ci, len(RUNS), i, P[i][0], P[i][1], *r["dir"][-1]))
        RUNS.append(r)

def nearest(x, y, reach, want=None):
    """The nearest point of each other color within `reach` meters: color -> (distance, run, point)."""
    found, n = {}, int(reach // CELL) + 1
    for gx in range(-n, n + 1):
        for gy in range(-n, n + 1):
            for (c2, ri, pi, x2, y2, _, _) in grid.get((int(x // CELL) + gx, int(y // CELL) + gy), ()):
                if want is not None and c2 != want: continue
                d = math.hypot(x2 - x, y2 - y)
                if d < reach and (c2 not in found or d < found[c2][0]): found[c2] = (d, ri, pi)
    return found
def left_of(r, i, q):
    """How far left of run r's point i (the way it runs) the spot q is, in meters. Negative: right."""
    (x, y), (dx, dy) = r["xy"][i], r["dir"][i]
    return dx * (q[1] - y) - dy * (q[0] - x)

# 1. Which lines are together at each point (within 14 m, running the same way).
for r in RUNS:
    r["with"] = []
    for i, ((x, y), (dx, dy)) in enumerate(zip(r["xy"], r["dir"])):
        near = {}
        for c2, (d, ri, pi) in nearest(x, y, 14).items():
            if c2 == r["ci"]: continue
            d2 = RUNS[ri]["dir"][pi]
            dot = dx * d2[0] + dy * d2[1]
            if abs(dot) > 0.9: near[c2] = (ri, pi, dot)
        r["with"].append(near)

# 2. Which side of the other each goes on. Where two lines share a street they're on top of each
# other, which says nothing; where they come together and part does. So for each stretch a line
# shares with another, the other's side is where it mostly is over that stretch and 160 m past each
# end. Decided once per pair, by the line whose color comes first; the other takes the far side.
for r in RUNS:
    r["side"] = [dict() for _ in r["xy"]]       # at each point: other color -> +1 (it's to the left) or -1
    for c2 in {c for w in r["with"] for c in w if c > r["ci"]}:
        on = [c2 in w for w in r["with"]]
        i = 0
        while i < len(on):
            if not on[i]: i += 1; continue
            j = i
            while True:      # the stretch runs on through gaps of up to three points
                k = next((k for k in range(j + 1, min(j + 9, len(on))) if on[k]), None)
                if k is None: break
                j = k
            lean = 0
            for k in range(max(0, i - 16), min(len(on), j + 17)):
                hit = nearest(*r["xy"][k], 80, want=c2).get(c2)
                if hit: lean += max(-40, min(40, left_of(r, k, RUNS[hit[1]]["xy"][hit[2]])))
            for k in range(i, j + 1): r["side"][k][c2] = 1 if lean >= 0 else -1
            i = j + 1

# 3. Each point's place across the shared street, and how far to move it onto the middle of the
# lines there (they're a few meters apart in the data, on different levels of the same street).
for r in RUNS:
    ci, offs, shifts = r["ci"], [], []
    for i, near in enumerate(r["with"]):
        if not near: offs.append(0); shifts.append(0); continue
        first = min([ci] + list(near))
        # Everyone's place along the first line's left: itself at 0, the others to the side it gave them.
        if first == ci:
            ref, ri, sign = r, i, 1
        else:
            ref, ri, sign = RUNS[near[first][0]], near[first][1], (1 if near[first][2] > 0 else -1)
        place = {first: 0.0}
        for c in [ci] + list(near):
            if c == first: continue
            side = ref["side"][ri].get(c)
            if side is None:      # (the first line didn't count them together just here: by where it is)
                q = r["xy"][i] if c == ci else RUNS[near[c][0]]["xy"][near[c][1]]
                side = 1 if left_of(ref, ri, q) >= 0 else -1
            place[c] = side + c * 0.001       # (two on one side: in color order)
        order = sorted(place, key=place.get)
        offs.append((order.index(ci) - (len(order) - 1) / 2) * sign)
        lat = [left_of(r, i, RUNS[ri2]["xy"][pi2]) for (ri2, pi2, _) in near.values()]
        shifts.append(sum(lat) / (len(lat) + 1))
    # Eased in and out over about 300 m, so lines part and meet in a long curve, not a jog.
    w = 10
    for _ in range(3):
        offs = [sum(offs[max(0, i - w):i + w + 1]) / len(offs[max(0, i - w):i + w + 1]) for i in range(len(offs))]
        shifts = [sum(shifts[max(0, i - w):i + w + 1]) / len(shifts[max(0, i - w):i + w + 1]) for i in range(len(shifts))]
    r["off"] = offs
    pts = [(p[0] + dx * sh / KY, p[1] - dy * sh / KX) for p, (dx, dy), sh in zip(r["pts"], r["dir"], shifts)]
    # Then the path itself is relaxed wherever it was moved or sits beside another (ends stay put):
    # the lines' own data has small kinks where tracks merge, which show once two run side by side.
    touched = [abs(sh) > 0.05 or abs(o) > 0.01 for sh, o in zip(shifts, offs)]
    for _ in range(16):
        nxt = list(pts)
        for i in range(1, len(pts) - 1):
            if touched[i]:
                nxt[i] = tuple(0.25 * pts[i - 1][k] + 0.5 * pts[i][k] + 0.25 * pts[i + 1][k] for k in (0, 1))
        pts = nxt
    r["pts"] = pts
def thin(pts, offs, tol=0.4):
    """Douglas-Peucker in meters, with the offset as a third dimension (a line width counts as 8 m)."""
    P = [(*xy(p), o * 8) for p, o in zip(pts, offs)]
    keep = [False] * len(P); keep[0] = keep[-1] = True
    stack = [(0, len(P) - 1)]
    while stack:
        a, b = stack.pop()
        A, B = P[a], P[b]
        ab = [B[k] - A[k] for k in range(3)]; n2 = sum(v * v for v in ab)
        worst, at = 0, None
        for i in range(a + 1, b):
            ap = [P[i][k] - A[k] for k in range(3)]
            t = max(0, min(1, sum(u * v for u, v in zip(ap, ab)) / n2)) if n2 else 0
            d = math.sqrt(sum((ap[k] - ab[k] * t) ** 2 for k in range(3)))
            if d > worst: worst, at = d, i
        if at is not None and worst > tol:
            keep[at] = True; stack += [(a, at), (at, b)]
    return [i for i, k in enumerate(keep) if k]
for line in result:
    for r in line["runs"]:
        idx = thin(r["pts"], r["off"])
        r["points"] = [round(c, 6) for i in idx for c in r["pts"][i]]
        offs = [round(r["off"][i], 2) for i in idx]
        if any(offs): r["offsets"] = offs
        for k in ("pts", "dir", "off", "ci", "xy", "with", "side"): del r[k]
    print(line["color"], " ".join(line["routes"]), len(line["runs"]), "runs", sum(len(r["points"]) for r in line["runs"]) // 2, "points",
          sum(1 for r in line["runs"] if "offsets" in r), "beside others")

# Stations (the parents of the platforms), as lat, lng, lat, lng…, and each one's color: its
# line's, or where lines of two colors share the platforms, the one with more trains.
trip_color = {t["trip_id"]: color_of(routes[t["route_id"]], t["route_id"])
              for t in csv.DictReader(open(os.path.join(src, "trips.txt"))) if t["route_id"] in routes}
trip_train = {t["trip_id"]: label(routes[t["route_id"]], t["route_id"])
              for t in csv.DictReader(open(os.path.join(src, "trips.txt"))) if t["route_id"] in routes}
parent, calls, trains = {}, defaultdict(lambda: defaultdict(int)), defaultdict(lambda: defaultdict(int))
rows = list(csv.DictReader(open(os.path.join(src, "stops.txt"))))
for r in rows: parent[r["stop_id"]] = r["parent_station"] or r["stop_id"]
for r in csv.DictReader(open(os.path.join(src, "stop_times.txt"))):
    c = trip_color.get(r["trip_id"])
    if c:
        calls[parent.get(r["stop_id"], r["stop_id"])][c] += 1
        trains[parent.get(r["stop_id"], r["stop_id"])][trip_train[r["trip_id"]]] += 1
stops, stop_colors, stop_names, stop_ids, stop_trains = [], [], [], [], []
for r in rows:
    if r.get("location_type") != "1" or not calls[r["stop_id"]]: continue
    stops += [round(float(r["stop_lat"]), 6), round(float(r["stop_lon"]), 6)]
    stop_colors.append(max(calls[r["stop_id"]].items(), key=lambda kv: kv[1])[0])
    stop_names.append(r["stop_name"]); stop_ids.append(r["stop_id"])
    # The trains that stop there, but for the odd few that only pass on a changed late-night route.
    most = max(trains[r["stop_id"]].values())
    stop_trains.append(sorted(t for t, n in trains[r["stop_id"]].items() if n >= most * 0.08))
print(len(stop_colors), "stops")
result = {"lines": result, "stops": stops, "stopColors": stop_colors, "stopNames": stop_names, "stopIDs": stop_ids,
          "stopTrains": stop_trains, "trainColors": {label(r, rid): color_of(r, rid) for rid, r in routes.items()}}

json.dump(result, open(out, "w"), separators=(",", ":"))
print(os.path.getsize(out), "bytes")
