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
    shapes[r["shape_id"]].append((int(r["shape_pt_sequence"]), round(float(r["shape_pt_lat"]), 5), round(float(r["shape_pt_lon"]), 5)))

def simplify(pts, tol=0.00002):
    """Douglas-Peucker, about 2 m."""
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

groups = defaultdict(lambda: {"routes": set(), "shapes": []})
for sid, pts in shapes.items():
    rid = shape_route.get(sid) or sid.split(".")[0]
    route = routes.get(rid)
    if not route: continue
    color = (route["route_color"] or "808183").upper()
    g = groups[color]
    g["routes"].add(route["route_short_name"] or rid)
    g["shapes"].append([(la, lo) for _, la, lo in sorted(pts)])

result = []
for color, g in sorted(groups.items()):
    seen, lines = set(), []
    # Longest first: the full runs go in whole, and the short turns add only what they don't share.
    for pts in sorted(g["shapes"], key=len, reverse=True):
        run = []
        for a, b in zip(pts, pts[1:]):
            if a == b: continue
            edge = (a, b) if a < b else (b, a)
            if edge in seen:
                if len(run) > 1: lines.append(run)
                run = []
            else:
                seen.add(edge)
                if not run: run = [a]
                run.append(b)
        if len(run) > 1: lines.append(run)
    flat = [[c for p in simplify(l) for c in p] for l in lines]
    result.append({"color": color, "routes": sorted(g["routes"]), "lines": flat})
    print(color, " ".join(sorted(g["routes"])), len(flat), "runs", sum(len(l) for l in flat) // 2, "points")

json.dump(result, open(out, "w"), separators=(",", ":"))
print(os.path.getsize(out), "bytes")
