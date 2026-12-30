#!/usr/bin/env python3
"""Exports sweep.gpkg for the ticket map on the website (gxlabs.co/sweep-nyc/parking-ticket-map).

    tools/export_web.py [output folder]     default: ../gxlabs.github.io/sweep-nyc/ticket-map

Writes two files the page loads as they are, with no server behind them:

  blocks.json          every block side, column by column: curb line, ticket rates, cleaning rule
  neighborhoods.json   the same figures added up per neighborhood (the city's 2020 NTAs)

The web map works the figures out the way RiskLayer.swift does, so the two stay in step.
Neighborhood boundaries are downloaded once into tools/data/nta.geojson.

The app's curb lines are fitted through sign positions, which is close enough under a pin but looks
ragged over a street map. Here each line is moved onto the city's street centerline (tools/data/
centerline.csv, from tools/fetch.py) and set back to its own side, so it runs along the street as drawn.
"""
import csv, json, math, os, re, sqlite3, struct, subprocess, sys
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_risk import canon, core, state_plane

HERE = os.path.dirname(os.path.abspath(__file__))
GPKG = os.path.join(HERE, "..", "Sweep", "Resources", "sweep.gpkg")
NTA = os.path.join(HERE, "data", "nta.geojson")
NTA_URL = "https://data.cityofnewyork.us/resource/9nt8-h7nd.geojson?$limit=1000"
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", "gxlabs.github.io", "sweep-nyc", "ticket-map")
TYPE_COLUMNS = ["no_standing", "hydrant", "meter", "double_parking"]
DAYS = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

# ---------------------------------------------------------------- State Plane → lat/lon (as StatePlane.swift)

A, F = 6_378_137.0, 1 / 298.257222101
E = math.sqrt(2 * F - F * F)
FT = 3937.0 / 1200.0
def _m(p): return math.cos(p) / math.sqrt(1 - E * E * math.sin(p) ** 2)
def _t(p): return math.tan(math.pi / 4 - p / 2) / ((1 - E * math.sin(p)) / (1 + E * math.sin(p))) ** (E / 2)
LAT0, LON0, LAT1, LAT2 = (math.radians(d) for d in (40 + 10 / 60, -74, 41 + 2 / 60, 40 + 40 / 60))
N = (math.log(_m(LAT1)) - math.log(_m(LAT2))) / (math.log(_t(LAT1)) - math.log(_t(LAT2)))
BIG_F = _m(LAT1) / (N * _t(LAT1) ** N)
RHO0 = A * BIG_F * _t(LAT0) ** N

def inverse(x, y):
    dx, dy = x / FT - 300_000.0, RHO0 - y / FT
    t = (math.hypot(dx, dy) / (A * BIG_F)) ** (1 / N)
    phi = math.pi / 2 - 2 * math.atan(t)
    for _ in range(8):
        phi = math.pi / 2 - 2 * math.atan(t * ((1 - E * math.sin(phi)) / (1 + E * math.sin(phi))) ** (E / 2))
    return math.degrees(math.atan2(dx, dy) / N + LON0), math.degrees(phi)

# ---------------------------------------------------------------- neighborhoods

def load_neighborhoods():
    if not os.path.exists(NTA):
        subprocess.run(["curl", "-sS", "--fail", "--retry", "4", "-o", NTA, NTA_URL], check=True)
    areas = []
    for feature in json.load(open(NTA))["features"]:
        p, g = feature["properties"], feature["geometry"]
        polygons = g["coordinates"] if g["type"] == "MultiPolygon" else [g["coordinates"]]
        rings = [[(float(x), float(y)) for x, y in ring] for polygon in polygons for ring in polygon]
        xs = [x for ring in rings for x, _ in ring]; ys = [y for ring in rings for _, y in ring]
        areas.append({"name": p["ntaname"], "borough": p["boroname"], "rings": rings,
                      "box": (min(xs), min(ys), max(xs), max(ys))})
    return areas

def inside(area, x, y):
    x0, y0, x1, y1 = area["box"]
    if not (x0 <= x <= x1 and y0 <= y <= y1): return False
    # Even-odd over every ring, so holes count as outside.
    hit = False
    for ring in area["rings"]:
        j = len(ring) - 1
        for i in range(len(ring)):
            (xi, yi), (xj, yj) = ring[i], ring[j]
            if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi: hit = not hit
            j = i
    return hit

# ---------------------------------------------------------------- curb lines onto the street centerline

CELL = 300          # feet
TOWARD = {"N": (0, 1), "S": (0, -1), "E": (1, 0), "W": (-1, 0)}

def load_centerline():
    """Every straight piece of every street: grid cell → [(x1, y1, x2, y2, canon name, core name)]."""
    grid = defaultdict(list)
    path = os.path.join(HERE, "data", "centerline.csv")
    if not os.path.exists(path): return grid
    csv.field_size_limit(10 ** 8)
    with open(path, newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            names = (canon(row["full_street_name"]), core(row["full_street_name"]))
            # A MULTILINESTRING's parts are kept apart, so no piece jumps a gap.
            for part in re.findall(r"\(([^()]+)\)", row["the_geom"]):
                points = [state_plane(float(lon), float(lat)) for lon, lat in
                          (pair.split()[:2] for pair in part.split(",") if len(pair.split()) >= 2)]
                for (x1, y1), (x2, y2) in zip(points, points[1:]):
                    if abs(x2 - x1) + abs(y2 - y1) < 1: continue
                    piece = (x1, y1, x2, y2) + names
                    for cx in range(int(min(x1, x2) // CELL), int(max(x1, x2) // CELL) + 1):
                        for cy in range(int(min(y1, y2) // CELL), int(max(y1, y2) // CELL) + 1):
                            grid[cx, cy].append(piece)
    return grid

def snap(grid, line, street, side):
    """`line` (x1, y1, x2, y2) moved onto its street's centerline and set back toward `side`.
    → (new line, how it was matched), or (line, None) when no centerline fits."""
    ax, ay, bx, by = line
    length = math.hypot(bx - ax, by - ay)
    if length < 1: return line, None
    ux, uy = (bx - ax) / length, (by - ay) / length
    names = (canon(street), core(street))

    def nearest(px, py, accept, reach):
        best = None
        for cx in range(int((px - reach) // CELL), int((px + reach) // CELL) + 1):
            for cy in range(int((py - reach) // CELL), int((py + reach) // CELL) + 1):
                for x1, y1, x2, y2, cn, cr in grid.get((cx, cy), ()):
                    dx, dy = x2 - x1, y2 - y1
                    l2 = dx * dx + dy * dy
                    along = abs(dx * ux + dy * uy) / math.sqrt(l2)       # cosine of the angle to the fitted line
                    if not accept(cn, cr, along): continue
                    t = max(0.0, min(1.0, ((px - x1) * dx + (py - y1) * dy) / l2))
                    qx, qy = x1 + t * dx, y1 + t * dy
                    d = math.hypot(px - qx, py - qy)
                    if d <= reach and (best is None or d < best[0]): best = (d, qx, qy)
        return best

    # By the street's name first, then its looser spelling, then whatever street runs right alongside.
    passes = (("name", lambda cn, cr, along: cn == names[0] and along > 0.8, 160),
              ("loose name", lambda cn, cr, along: cr == names[1] and along > 0.8, 160),
              ("alongside", lambda cn, cr, along: along > 0.97, 80))
    for how, accept, reach in passes:
        a, b = nearest(ax, ay, accept, reach), nearest(bx, by, accept, reach)
        if not a or not b: continue
        span = math.hypot(b[1] - a[1], b[2] - a[2])
        if span < 30: continue
        vx, vy = (b[1] - a[1]) / span, (b[2] - a[2]) / span
        nx, ny = -vy, vx
        toward = TOWARD.get(side)
        facing = nx * toward[0] + ny * toward[1] if toward else 0
        if abs(facing) < 0.2:
            # The side named doesn't say which curb (a north side on a north-south street): keep the fitted line's.
            facing = ((ax + bx) / 2 - a[1]) * nx + ((ay + by) / 2 - a[2]) * ny
        if facing < 0: nx, ny = -nx, -ny
        # As far from the middle of the road as the signs were, within what a curb can be.
        back = max(16.0, min(70.0, (a[0] + b[0]) / 2))
        moved = (round(a[1] + nx * back), round(a[2] + ny * back), round(b[1] + nx * back), round(b[2] + ny * back))
        return curb_on_right(moved, nx, ny), how
    toward = TOWARD.get(side)
    return (curb_on_right(line, *toward) if toward and abs(-uy * toward[0] + ux * toward[1]) >= 0.2 else line), None

def curb_on_right(line, nx, ny):
    """`line` with its ends ordered so that (nx, ny), the way from the road to this curb, is on the right
    when walking from the first end to the second. The map nudges every line to its right, away from
    the middle of the road, so the street's name stays readable between the two sides."""
    x1, y1, x2, y2 = line
    return line if (y2 - y1) * nx - (x2 - x1) * ny >= 0 else (x2, y2, x1, y1)

# ---------------------------------------------------------------- read

def tidy(name):
    return " ".join(w[:1].upper() + w[1:].lower() for w in (name or "").split())

def morton(x, y):
    key = 0
    for bit in range(20):
        key |= ((x >> bit) & 1) << (2 * bit) | ((y >> bit) & 1) << (2 * bit + 1)
    return key

def main():
    db = sqlite3.connect(GPKG)
    meta = dict(db.execute("SELECT key, value FROM metadata"))
    share = [float(v) for v in meta["cleaning_day_share"].split(",")]
    layers = db.execute("SELECT title, rate_column, seasonal, cuts FROM layers ORDER BY sort").fetchall()
    cleaning_cuts = next([float(c) for c in cuts.split(",")] for _, _, seasonal, cuts in layers if seasonal)
    types = [(title, column, [float(c) for c in cuts.split(",")]) for title, column, seasonal, cuts in layers if not seasonal]
    assert [c for _, c, _ in types] == TYPE_COLUMNS, "layers changed: update TYPE_COLUMNS"

    rules_of = defaultdict(list)
    for fid, days, start, end in db.execute("SELECT block_fid, days, start_minute, end_minute FROM cleaning_rules ORDER BY block_fid, rank"):
        mask = sum(1 << DAYS.index(d) for d in days.split(",") if d in DAYS)
        if mask: rules_of[fid].append((mask, start, end))

    streets, snapped = load_centerline(), Counter()
    rows = []
    for row in db.execute(f"""SELECT fid, geom, street, from_street, to_street, side, cleaning, cleaning_winter,
            cleaning_spring, cleaning_summer, cleaning_fall, ticket_median_min, ticket_p90_min, {", ".join(TYPE_COLUMNS)}
            FROM block_sides ORDER BY fid"""):
        geom = row[1]
        points = struct.unpack_from("<I", geom, 13)[0]
        x1, y1 = (round(v) for v in struct.unpack_from("<dd", geom, 17))
        x2, y2 = (round(v) for v in struct.unpack_from("<dd", geom, 17 + (points - 1) * 16))
        if (x1, y1) == (x2, y2): continue      # no curb line: nothing to draw
        (x1, y1, x2, y2), how = snap(streets, (x1, y1, x2, y2), row[2], (row[5] or "?")[:1].upper())
        snapped[how] += 1
        rows.append({"x1": x1, "y1": y1, "x2": x2, "y2": y2, "street": tidy(row[2]), "from": tidy(row[3]), "to": tidy(row[4]),
                     "side": (row[5] or "?")[:1].upper(), "cleaning": row[6:11], "median": row[11], "p90": row[12],
                     "types": row[13:17], "rules": rules_of.get(row[0], [])})
    # Neighbours in the file are neighbours on the street, so the coordinate deltas stay small and compress well.
    rows.sort(key=lambda r: morton(r["x1"] >> 6, r["y1"] >> 6))

    areas = load_neighborhoods()
    last = None
    for r in rows:
        lon, lat = inverse((r["x1"] + r["x2"]) / 2, (r["y1"] + r["y2"]) / 2)
        if last is None or not inside(areas[last], lon, lat):
            last = next((i for i, a in enumerate(areas) if inside(a, lon, lat)), None)
        r["area"] = last
    used = sorted({r["area"] for r in rows if r["area"] is not None})
    area_index = {a: i for i, a in enumerate(used)}

    def table(values):
        ids = {}
        for v in values: ids.setdefault(v, len(ids))
        return ids
    names = table(n for r in rows for n in (r["street"], r["from"], r["to"]))
    rules = table(rule for r in rows for rule in r["rules"][:1])

    def hundredths(v): return -1 if v is None else min(65534, max(0, round(v * 100)))
    def deltas(values):
        out, previous = [], 0
        for v in values:
            out.append(v - previous); previous = v
        return out

    blocks = {
        "version": int(meta["version"]), "period": meta["period"], "share": share,
        "cuts": {"cleaning": cleaning_cuts, "types": [c for _, _, c in types], "all": [0.2, 0.6, 1.5, 4]},
        "typeNames": [t for t, _, _ in types],
        "names": list(names), "rules": [list(r) for r in rules],
        "areas": [[areas[a]["name"], areas[a]["borough"]] for a in used],
        # State Plane feet (EPSG:2263): x and y are deltas from the row before, dx and dy run to the far end.
        "x": deltas([r["x1"] for r in rows]), "y": deltas([r["y1"] for r in rows]),
        "dx": [r["x2"] - r["x1"] for r in rows], "dy": [r["y2"] - r["y1"] for r in rows],
        # Tickets per cleaning day ×100: all year, winter, spring, summer, fall. -1 = no ticket data.
        "cleaning": [[hundredths(r["cleaning"][i]) for r in rows] for i in range(5)],
        # Tickets per week ×100 for each of typeNames.
        "types": [[hundredths(r["types"][i]) for r in rows] for i in range(len(types))],
        "median": [-1 if r["median"] is None else r["median"] for r in rows],
        "p90": [-1 if r["p90"] is None else r["p90"] for r in rows],
        "street": [names[r["street"]] for r in rows], "from": [names[r["from"]] for r in rows], "to": [names[r["to"]] for r in rows],
        "side": "".join(r["side"] for r in rows),
        "rule": [rules[r["rules"][0]] if r["rules"] else -1 for r in rows],
        "area": [-1 if r["area"] is None else area_index[r["area"]] for r in rows],
    }

    # Per neighborhood: tickets a week by kind, counted the way the map's "All tickets" does.
    stats = defaultdict(lambda: {"sides": 0, "known": 0, "weekly": [0.0] * (1 + len(types)), "seasons": [0.0] * 4, "minutes": []})
    for r in rows:
        if r["area"] is None: continue
        s = stats[r["area"]]
        s["sides"] += 1
        if r["cleaning"][0] is None: continue
        s["known"] += 1
        days = bin(r["rules"][0][0]).count("1") if r["rules"] else 1
        s["weekly"][0] += r["cleaning"][0] * days * share[0]
        for i in range(4): s["seasons"][i] += (r["cleaning"][i + 1] or 0) * days * share[i + 1]
        for i in range(len(types)): s["weekly"][i + 1] += r["types"][i] or 0
        if r["median"] is not None: s["minutes"].append(r["median"])
    neighborhoods = []
    for a, s in stats.items():
        minutes = sorted(s["minutes"])
        neighborhoods.append({
            "name": areas[a]["name"], "borough": areas[a]["borough"], "sides": s["sides"], "known": s["known"],
            "weekly": [round(v, 1) for v in s["weekly"]], "seasons": [round(v, 1) for v in s["seasons"]],
            "medianMinutes": minutes[len(minutes) // 2] if minutes else None})
    neighborhoods.sort(key=lambda n: -sum(n["weekly"]))

    os.makedirs(OUT, exist_ok=True)
    for name, value in (("blocks.json", blocks), ("neighborhoods.json", {
            "version": blocks["version"], "period": blocks["period"],
            "kinds": ["Street cleaning"] + blocks["typeNames"], "neighborhoods": neighborhoods})):
        path = os.path.join(OUT, name)
        with open(path, "w") as f: json.dump(value, f, separators=(",", ":"))
        print(f"{name}: {os.path.getsize(path):,} bytes")
    print(f"{len(rows):,} block sides, {sum(1 for r in rows if r['area'] is None):,} outside every neighborhood, "
          f"{len(names):,} names, {len(rules):,} rules")
    print("moved onto the centerline:", ", ".join(f"{how or 'left as fitted'} {n:,}" for how, n in snapped.most_common()))

if __name__ == "__main__":
    main()
