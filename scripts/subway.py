#!/usr/bin/env python3
"""Makes DMaps/Resources/subway-nyc.json, the subway's lines as drawn on the map, from the MTA's
schedule data (GTFS): unzip https://rrgtfsfeeds.s3.amazonaws.com/gtfs_subway.zip somewhere and run
    scripts/subway.py <that folder>
Each color (a trunk: 1/2/3 red, A/C/E blue…) gets its track once, however many services share it."""
import csv, json, os, sys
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

# The colors of the subway map and the signs. (The schedule data carries a newer, duller set.)
OFFICIAL = {**dict.fromkeys("ACE", "0039A6"), **dict.fromkeys("BDFM", "FF6319"), "G": "6CBE45", **dict.fromkeys("JZ", "996633"),
            "L": "A7A9AC", **dict.fromkeys("NQRW", "FCCC0A"), **dict.fromkeys("123", "EE352E"), **dict.fromkeys("456", "00933C"),
            "7": "B933AD", "S": "808183", "SIR": "0039A6"}
def color_of(route, rid):
    return OFFICIAL.get(label(route, rid)) or (route["route_color"] or "808183").upper()

groups = defaultdict(lambda: {"routes": set(), "shapes": []})
for sid, pts in shapes.items():
    rid = shape_route.get(sid) or sid.split(".")[0]
    route = routes.get(rid)
    if not route: continue
    color = color_of(route, rid)
    g = groups[color]
    g["routes"].add(label(route, rid))
    g["shapes"].append((label(route, rid), [(la, lo) for _, la, lo in sorted(pts)]))

def edge_of(a, b): return (a, b) if a < b else (b, a)

result = []
for color, g in sorted(groups.items()):
    # Which trains run on each stretch of this color's track.
    on = defaultdict(set)
    for name, pts in g["shapes"]:
        for a, b in zip(pts, pts[1:]):
            if a != b: on[edge_of(a, b)].add(name)
    seen, runs = set(), []
    def close(run, names):
        if len(run) > 1: runs.append({"routes": sorted(names), "points": [c for p in simplify(smooth(run)) for c in p]})
    # Longest first: the full runs go in whole, and the short turns add only what they don't share.
    # A run ends where the track was drawn already, or where the trains on it change.
    for _, pts in sorted(g["shapes"], key=lambda s: len(s[1]), reverse=True):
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
    print(color, " ".join(sorted(g["routes"])), len(runs), "runs", sum(len(r["points"]) for r in runs) // 2, "points")

# Stations (the parents of the platforms), as lat, lng, lat, lng…, and each one's color: its
# line's, or where lines of two colors share the platforms, the one with more trains.
trip_color = {t["trip_id"]: color_of(routes[t["route_id"]], t["route_id"])
              for t in csv.DictReader(open(os.path.join(src, "trips.txt"))) if t["route_id"] in routes}
parent, calls = {}, defaultdict(lambda: defaultdict(int))
rows = list(csv.DictReader(open(os.path.join(src, "stops.txt"))))
for r in rows: parent[r["stop_id"]] = r["parent_station"] or r["stop_id"]
for r in csv.DictReader(open(os.path.join(src, "stop_times.txt"))):
    c = trip_color.get(r["trip_id"])
    if c: calls[parent.get(r["stop_id"], r["stop_id"])][c] += 1
stops, stop_colors, stop_names, stop_ids = [], [], [], []
for r in rows:
    if r.get("location_type") != "1" or not calls[r["stop_id"]]: continue
    stops += [round(float(r["stop_lat"]), 6), round(float(r["stop_lon"]), 6)]
    stop_colors.append(max(calls[r["stop_id"]].items(), key=lambda kv: kv[1])[0])
    stop_names.append(r["stop_name"]); stop_ids.append(r["stop_id"])
print(len(stop_colors), "stops")
result = {"lines": result, "stops": stops, "stopColors": stop_colors, "stopNames": stop_names, "stopIDs": stop_ids}

json.dump(result, open(out, "w"), separators=(",", ":"))
print(os.path.getsize(out), "bytes")
