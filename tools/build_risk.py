#!/usr/bin/env python3
"""Builds Sweep/Resources/sweep.gpkg: street cleaning ticket rates per block side.

Run tools/fetch.py first. For every block side with a street cleaning sign this
computes tickets written per cleaning day (overall and per season) and when in
the cleaning window they are usually written.

Record layout (little endian, 36 bytes):
  i32 x1, y1, x2, y2   curb line in State Plane feet (all equal when unknown)
  u64 key              FNV-1a of "ON|FROM|TO|SIDE"
  u16 rate[5]          tickets per cleaning day x100: overall, winter, spring, summer, fall
                       (0xFFFF = no data for this street)
  u8  median, p90      minutes after cleaning starts (255 = not enough tickets)
"""
import csv, glob, math, os, re, struct, sys
from collections import Counter, defaultdict
from datetime import date, timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data")
OUT = os.path.join(HERE, "..", "Sweep", "Resources", "risk.bin")
GPKG_OUT = os.path.join(HERE, "..", "Sweep", "Resources", "sweep.gpkg")
# Other ticket types shown as their own map layers: (name, violation codes). Order is the file's order.
TYPES = [
    ("No standing and bus stops", {"10", "13", "14", "16", "17", "18", "19"}, "no_standing"),
    ("Fire hydrants", {"40"}, "hydrant"),
    ("Meters", {"37", "38"}, "meter"),
    ("Double parking", {"46"}, "double_parking"),
]
START, END = date(2025, 7, 1), date(2026, 11, 30)
SHRINK = 6          # cleaning days of "prior" pulling a season toward the block's overall rate
UNKNOWN = 0xFFFF

# ---------------------------------------------------------------- sign text → rule

DAYS = {"SUN": 6, "MON": 0, "TUE": 1, "WED": 2, "THU": 3, "FRI": 4, "SAT": 5}   # Python weekday()
DAY_RE = re.compile(r"\b(SUN|MON|TUE|WED|THU|FRI|SAT)[A-Z]*\b")
TIME = r"(MIDNIGHT|NOON|\d{1,2}(?::\d{2})?\s*(?:[AP]M)?)"
TIME_RE = re.compile(TIME + r"\s*(?:-|–|TO|THRU)\s*" + TIME)
RANGE_RE = re.compile(r"\b(SUN|MON|TUE|WED|THU|FRI|SAT)[A-Z]*\s*(?:-|–|THRU|THROUGH|TO)\s*(SUN|MON|TUE|WED|THU|FRI|SAT)[A-Z]*\b")

def minutes(token, fallback):
    t = token.strip()
    if t == "MIDNIGHT": return 0
    if t == "NOON": return 720
    mer = "PM" if t.endswith("PM") else "AM" if t.endswith("AM") else fallback
    digits = re.sub(r"\s*[AP]M$", "", t).split(":")
    h = int(digits[0]); m = int(digits[1]) if len(digits) > 1 else 0
    if not 1 <= h <= 12 or m >= 60 or mer is None: return None
    return (h % 12 + (12 if mer == "PM" else 0)) * 60 + m

def parse_rule(description):
    """→ (frozenset of weekdays, start minute, end minute) or None. Mirrors SignParser.swift."""
    text = re.sub(r"\([^)]*\)", " ", description.upper())
    text = re.sub(r"(\d)\s*([AP])\s*\.?\s*M\b", r"\1\2M", text)
    m = TIME_RE.search(text)
    if not m: return None
    raw_start, raw_end = m.group(1), m.group(2)
    end = minutes(raw_end, None)
    if end is None: return None
    start = minutes(raw_start, "PM" if "PM" in raw_end else "AM" if "AM" in raw_end else None)
    if start is None: return None
    if "M" not in raw_start and start > end and start >= 720: start -= 720
    if "EXCEPT" in text:
        before, after = text.split("EXCEPT", 1)
        excluded = {DAYS[d] for d in DAY_RE.findall(after)}
        named = {DAYS[d] for d in DAY_RE.findall(before)}
        days = (named or set(range(7))) - excluded
    else:
        r = RANGE_RE.search(text)
        if r:
            order = [6, 0, 1, 2, 3, 4, 5]   # Sunday first, like the app
            i, j = order.index(DAYS[r.group(1)]), order.index(DAYS[r.group(2)])
            days = set()
            while True:
                days.add(order[i])
                if i == j: break
                i = (i + 1) % 7
        else:
            days = {DAYS[d] for d in DAY_RE.findall(text)}
    if not days: return None
    duration = (end - start) % 1440 or 1440
    if duration > 360: return None
    return (frozenset(days), start, end)

# ---------------------------------------------------------------- street names

ABBREV = {
    "WEST": "W", "EAST": "E", "NORTH": "N", "SOUTH": "S", "STREET": "ST", "STR": "ST", "AVENUE": "AVE", "AV": "AVE",
    "BOULEVARD": "BLVD", "PLACE": "PL", "ROAD": "RD", "DRIVE": "DR", "PARKWAY": "PKWY", "PKY": "PKWY", "LANE": "LN",
    "COURT": "CT", "TERRACE": "TER", "SQUARE": "SQ", "EXPRESSWAY": "EXPY", "HIGHWAY": "HWY", "TURNPIKE": "TPKE",
    "SAINT": "ST", "FORT": "FT", "MOUNT": "MT", "PLAZA": "PLZ", "HEIGHTS": "HTS", "CONCOURSE": "CONC",
    "CRESCENT": "CRES", "BRIDGE": "BR", "POINT": "PT", "CENTRAL": "CENTRAL", "FIRST": "1", "SECOND": "2", "THIRD": "3",
    "FOURTH": "4", "FIFTH": "5", "SIXTH": "6", "SEVENTH": "7", "EIGHTH": "8", "NINTH": "9", "TENTH": "10",
}
ORDINAL_RE = re.compile(r"^(\d+)(ST|ND|RD|TH)$")

# The two datasets name some streets differently; fold them onto one spelling.
ALIASES = [
    (re.compile(r"^ADAM C(LAYTON)? POWELL( JR)?( BLVD)?$"), "7 AVE"),
    (re.compile(r"^(A C POWELL|ACP|ADAM CLAYTON POWELL JR) BLVD$"), "7 AVE"),
    (re.compile(r"^FRED(ERICK)? DOUGLASS? BLVD$"), "8 AVE"),
    (re.compile(r"^(MALCOLM X BLVD|LENOX AVE MALCOLM X BLVD)$"), "LENOX AVE"),
    (re.compile(r"^AVE OF (THE )?AMERICAS$"), "6 AVE"),
    (re.compile(r"^(CENTRAL PARK W|CPW)$"), "CENTRAL PARK W"),
    (re.compile(r"^(CATHEDRAL PKWY|CENTRAL PARK N)$"), "W 110 ST"),
    (re.compile(r"^DR MARTIN L(UTHER)? KING( JR)? BLVD$"), "W 125 ST"),
]

def canon(name):
    """A spelling-insensitive street key: "West 82nd Street" and "W 82 ST" both give "W82ST"."""
    tokens = re.sub(r"[^A-Z0-9 ]", " ", (name or "").upper()).split()
    out = []
    for t in tokens:
        m = ORDINAL_RE.match(t)
        out.append(m.group(1) if m else ABBREV.get(t, t))
    text = " ".join(out)
    for pattern, replacement in ALIASES:
        if pattern.match(text): text = replacement; break
    return text.replace(" ", "")

STREET_TYPES = {"ST", "AVE", "BLVD", "PL", "RD", "DR", "PKWY", "LN", "CT", "TER", "SQ", "EXPY", "HWY", "TPKE", "PLZ",
                "CRES", "CIR", "N", "S", "E", "W"}
SPELLINGS = {"B": "BEACH", "BCH": "BEACH", "HUTCH": "HUTCHINSON", "BKLYN": "BROOKLYN", "QNS": "QUEENS", "BX": "BRONX",
             "MCGUINESS": "MCGUINNESS", "PWAY": "PKWY", "BL": "BLVD", "RDG": "RIDGE", "CIRCLE": "CIR", "FREEWAY": "FWY",
             "RAPELYEA": "RAPELYE", "DAHLGREEN": "DAHLGREN", "RENAISANCE": "RENAISSANCE", "SERV": "SR", "DRV": "DR"}
# Whole names the two files give differently, after everything else is stripped.
CORE_ALIASES = {"NY": "NEWYORK", "FRANKLINDROOSEVELT": "FDR", "OCEANPROMENADE": "BOARDWALK", "OCEANWAY": "BOARDWALK",
                "INTERBORO": "JACKIEROBINSON", "GWASHINGTONBR": "GEORGEWASHINGTONBR"}

def core(name):
    """A looser street key than `canon`, for when that finds nothing: no compass point in front, no
    street type or compass point behind, a few known spellings. "26 STREET" and "EAST 26 ST" both give "26"."""
    tokens = re.sub(r"[^A-Z0-9 ]", " ", (name or "").upper()).split()
    out = []
    for t in tokens:
        m = ORDINAL_RE.match(t)
        t = m.group(1) if m else ABBREV.get(t, t)
        out.append(SPELLINGS.get(t, t))
    if out == ["BQE"]: out = ["BROOKLYN", "QUEENS"]
    while len(out) > 1 and out[0] in ("N", "S", "E", "W"): out.pop(0)
    out = [t for t in out if t != "SR"] or out             # "… SR": a service road, filed under the road's name
    while len(out) > 1 and out[-1] in STREET_TYPES: out.pop()
    return CORE_ALIASES.get("".join(out), "".join(out))

BOROUGH = {"MANHATTAN": "M", "BRONX": "X", "BROOKLYN": "K", "QUEENS": "Q", "STATEN ISLAND": "R",
           "NY": "M", "MN": "M", "BX": "X", "K": "K", "KINGS": "K", "BK": "K", "Q": "Q", "QNS": "Q", "QN": "Q",
           "R": "R", "RICH": "R", "ST": "R"}

# ---------------------------------------------------------------- calendar

def suspended_days():
    days = set()
    for path in glob.glob(os.path.join(DATA, "asp-*.ics")):
        text = open(path, encoding="utf-8", errors="ignore").read().replace("\r\n", "\n")
        text = re.sub(r"\n[ \t]", "", text)
        for event in text.split("BEGIN:VEVENT")[1:]:
            s = re.search(r"DTSTART[^:]*:(\d{8})", event); e = re.search(r"DTEND[^:]*:(\d{8})", event)
            if not s or "uspended" not in event: continue
            d = date(int(s.group(1)[:4]), int(s.group(1)[4:6]), int(s.group(1)[6:8]))
            last = date(int(e.group(1)[:4]), int(e.group(1)[4:6]), int(e.group(1)[6:8])) if e else d + timedelta(1)
            while d < last:
                days.add(d); d += timedelta(1)
    return days

def quiet_days(tickets, suspended):
    """Days the calendar calls cleaning days on which almost no tickets were written.

    The calendar only lists planned holidays. Snow and other emergency suspensions show up in the
    tickets themselves: a Monday to Saturday with under 15% of that weekday's usual count citywide.
    The same test drops days at the end of the period that the city has not published yet.
    """
    daily = Counter(day for _, _, _, _, day, _ in tickets)
    usual = defaultdict(list)
    d = START
    while d <= END:
        if d not in suspended: usual[d.weekday()].append(daily[d])
        d += timedelta(1)
    median = {wd: sorted(v)[len(v) // 2] for wd, v in usual.items()}
    quiet, d = set(), START
    while d <= END:
        if d not in suspended and d.weekday() < 6 and daily[d] < 0.15 * median[d.weekday()]: quiet.add(d)
        d += timedelta(1)
    return quiet

def season(month):
    return 0 if month in (12, 1, 2) else 1 if month <= 5 else 2 if month <= 8 else 3

def fnv1a(text):
    h = 0xCBF29CE484222325
    for b in text.encode("utf-8"):
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h

def collapse(s):
    return " ".join((s or "").upper().split())

# ---------------------------------------------------------------- load signs

def load_faces():
    faces = {}
    with open(os.path.join(DATA, "signs.csv"), newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            rule = parse_rule(row["sign_description"])
            boro = BOROUGH.get(row["borough"].upper())
            if not rule or not boro or not row["side_of_street"]: continue
            key = (boro, collapse(row["on_street"]), collapse(row["from_street"]), collapse(row["to_street"]),
                   row["side_of_street"].upper())
            face = faces.setdefault(key, {"rules": Counter(), "points": []})
            face["rules"][rule] += 1
            # Some signs are listed without a position: the block side is still kept, and
            # trace_lines places it from the streets around it.
            try: face["points"].append((float(row["sign_x_coord"]), float(row["sign_y_coord"])))
            except ValueError: pass
    # Other parking signs on the same block side fill out its full length.
    extra = os.path.join(DATA, "signs-all.csv")
    if os.path.exists(extra):
        with open(extra, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                boro = BOROUGH.get(row["borough"].upper())
                face = faces.get((boro, collapse(row["on_street"]), collapse(row["from_street"]),
                                  collapse(row["to_street"]), (row["side_of_street"] or "").upper()))
                if not face: continue
                try: face["points"].append((float(row["sign_x_coord"]), float(row["sign_y_coord"])))
                except ValueError: pass
    for face in faces.values():
        face["rule"] = face["rules"].most_common(1)[0][0]
    return faces

def state_plane(lon, lat):
    """Longitude/latitude → EPSG:2263 feet (Lambert conformal conic, as Sweep/Services/StatePlane.swift)."""
    a, f = 6378137.0, 1 / 298.257222101
    e = math.sqrt(2 * f - f * f)
    m = lambda phi: math.cos(phi) / math.sqrt(1 - e * e * math.sin(phi) ** 2)
    t = lambda phi: math.tan(math.pi / 4 - phi / 2) / ((1 - e * math.sin(phi)) / (1 + e * math.sin(phi))) ** (e / 2)
    lat0, lon0, lat1, lat2 = (math.radians(v) for v in (40 + 10 / 60, -74, 41 + 2 / 60, 40 + 40 / 60))
    n = (math.log(m(lat1)) - math.log(m(lat2))) / (math.log(t(lat1)) - math.log(t(lat2)))
    big_f = m(lat1) / (n * t(lat1) ** n)
    rho, rho0 = a * big_f * t(math.radians(lat)) ** n, a * big_f * t(lat0) ** n
    theta = n * (math.radians(lon) - lon0)
    return (300000 + rho * math.sin(theta)) * 3937 / 1200, (rho0 - rho * math.cos(theta)) * 3937 / 1200

_centerline = None

def centerline():
    """The city's street centerlines as a graph: for each (borough, street) the nodes it passes
    through, and for each node the streets that meet there. Empty when the file isn't downloaded."""
    global _centerline
    if _centerline is None:
        ends, meets = defaultdict(set), defaultdict(set)
        # "adj": for each street name, each node's neighbours along it. "cores": loose name → the streets with it.
        ends["adj"], ends["cores"] = defaultdict(lambda: defaultdict(set)), defaultdict(set)
        path = os.path.join(DATA, "centerline.csv")
        if os.path.exists(path):
            csv.field_size_limit(10 ** 8)
            with open(path, newline="", encoding="utf-8") as f:
                for row in csv.DictReader(f):
                    boro = "MXKQR"[int(row["boroughcode"]) - 1] if row["boroughcode"] in "12345" and row["boroughcode"] else None
                    numbers = re.findall(r"-?\d+\.\d+", row["the_geom"])
                    if not boro or len(numbers) < 4: continue
                    street = (boro, canon(row["full_street_name"]))
                    pair = []
                    for lon, lat in ((numbers[0], numbers[1]), (numbers[-2], numbers[-1])):
                        x, y = state_plane(float(lon), float(lat))
                        node = (boro, round(x / 3), round(y / 3))       # ends that meet share a node
                        ends[street].add(node); meets[node].add(street[1])
                        ends[street, "xy", node] = (x, y)
                        ends["xy", node] = (x, y)
                        pair.append(node)
                    ends["adj"][street][pair[0]].add(pair[1]); ends["adj"][street][pair[1]].add(pair[0])
                    ends["cores"][boro, core(row["full_street_name"])].add(street)
        _centerline = (ends, meets)
    return _centerline

def curb_line(points):
    """Straight line fitted through a block side's signs → (x1, y1, x2, y2) or None."""
    pts = list(set(points))
    for _ in range(2):
        if len(pts) < 2: return None
        cx = sum(p[0] for p in pts) / len(pts); cy = sum(p[1] for p in pts) / len(pts)
        sxx = sum((p[0] - cx) ** 2 for p in pts); syy = sum((p[1] - cy) ** 2 for p in pts)
        sxy = sum((p[0] - cx) * (p[1] - cy) for p in pts)
        angle = 0.5 * math.atan2(2 * sxy, sxx - syy)
        dx, dy = math.cos(angle), math.sin(angle)
        kept = [p for p in pts if abs(-(p[0] - cx) * dy + (p[1] - cy) * dx) <= 60]
        if len(kept) == len(pts): break
        pts = kept
    ts = sorted((p[0] - cx) * dx + (p[1] - cy) * dy for p in pts)
    if ts[-1] - ts[0] < 40 or ts[-1] - ts[0] > 6000: return None
    return (round(cx + ts[0] * dx), round(cy + ts[0] * dy), round(cx + ts[-1] * dx), round(cy + ts[-1] * dy))

def trace_lines(faces):
    """A curb line for every block side.

    Sides with enough signs are fitted directly. A side with too few signs (often just one)
    takes its direction from the nearest traced stretch of the same street, and its ends
    from where that direction meets its two cross streets.
    """
    lines = {key: curb_line(face["points"]) for key, face in faces.items()}
    by_street = defaultdict(list)                       # (borough, street) → traced lines
    for (boro, on, frm, to, side), line in lines.items():
        if line: by_street[(boro, on)].append(line)

    def nearest(boro, street, px, py, reach):
        best, best_d = None, reach
        for x1, y1, x2, y2 in by_street.get((boro, street), ()):
            d = math.hypot((x1 + x2) / 2 - px, (y1 + y2) / 2 - py)
            if d < best_d: best, best_d = (x1, y1, x2, y2), d
        return best

    def street_heading(boro, street, px, py):
        """The street's direction near a point: nearby fitted lines averaged, long ones counting most."""
        sx = sy = 0.0
        for x1, y1, x2, y2 in by_street.get((boro, street), ()):
            if math.hypot((x1 + x2) / 2 - px, (y1 + y2) / 2 - py) > 2500: continue
            ex, ey = x2 - x1, y2 - y1
            if ex * sx + ey * sy < 0: ex, ey = -ex, -ey      # same way round as the running total
            weight = math.hypot(ex, ey)                       # longer lines are more accurate
            sx += ex * weight; sy += ey * weight
        norm = math.hypot(sx, sy)
        return (sx / norm, sy / norm) if norm else None

    def crossing(px, py, dx, dy, other):
        """Distance along (dx, dy) from (px, py) to the line `other`, or None if parallel or far."""
        x1, y1, x2, y2 = other
        ex, ey = x2 - x1, y2 - y1
        denom = dx * ey - dy * ex
        if abs(denom) < 0.2 * math.hypot(ex, ey): return None
        t = ((x1 - px) * ey - (y1 - py) * ex) / denom
        return t if abs(t) <= 1500 else None

    fitted = {key for key, line in lines.items() if line}
    opposite = {"N": "S", "S": "N", "E": "W", "W": "E"}
    toward = {"N": (0, 1), "S": (0, -1), "E": (1, 0), "W": (-1, 0)}
    by_street_side = defaultdict(list)                  # (borough, street, side) → fitted lines
    for key in fitted:
        by_street_side[(key[0], key[1], key[4])].append(lines[key])

    def across_the_street(key, line):
        """Keeps a traced line on its own side of the road.

        A side with one badly placed sign can land on top of the opposite curb. When a fitted
        line for the opposite side runs alongside, this side is set a road's width from it.
        """
        boro, on, frm, to, side = key
        if side not in opposite: return line
        mx, my = (line[0] + line[2]) / 2, (line[1] + line[3]) / 2
        best, best_gap = None, 120                   # only a line that runs alongside this one
        for x1, y1, x2, y2 in by_street_side.get((boro, on, opposite[side]), ()):
            ex, ey = x2 - x1, y2 - y1
            length = math.hypot(ex, ey)
            along = ((mx - x1) * ex + (my - y1) * ey) / length
            gap = max(0, -along, along - length)
            if gap < best_gap: best, best_gap = (x1, y1, ex / length, ey / length), gap
        if not best: return line
        x1, y1, ux, uy = best
        nx, ny = -uy, ux                                 # normal to the street, pointed at this side
        if nx * toward[side][0] + ny * toward[side][1] < 0: nx, ny = -nx, -ny
        offset = (mx - x1) * nx + (my - y1) * ny
        if offset >= 20: return line
        shift = 34 - offset                              # a typical curb-to-curb width
        return (round(line[0] + shift * nx), round(line[1] + shift * ny),
                round(line[2] + shift * nx), round(line[3] + shift * ny))

    def shifted(line, side, distance):
        """`line` moved sideways by `distance` feet toward the `side` of the street."""
        ex, ey = line[2] - line[0], line[3] - line[1]
        length = math.hypot(ex, ey)
        nx, ny = -ey / length, ex / length
        if nx * toward[side][0] + ny * toward[side][1] < 0: nx, ny = -nx, -ny
        return (round(line[0] + distance * nx), round(line[1] + distance * ny),
                round(line[2] + distance * nx), round(line[3] + distance * ny))

    def reach(px, py, line):
        """Distance from a point to a line segment."""
        x1, y1, x2, y2 = line
        ex, ey = x2 - x1, y2 - y1
        t = max(0, min(1, ((px - x1) * ex + (py - y1) * ey) / (ex * ex + ey * ey)))
        return math.hypot(x1 + t * ex - px, y1 + t * ey - py)

    def corners(own, boro, cross, limit):
        """Where the lines `own` (stretches of one street) meet the street `cross`."""
        found = []
        for a in own:
            ax, ay = (a[0] + a[2]) / 2, (a[1] + a[3]) / 2
            ex, ey = a[2] - a[0], a[3] - a[1]
            length = math.hypot(ex, ey)
            for b in by_street.get((boro, cross), ()):
                if abs((b[0] + b[2]) / 2 - ax) > 4000 or abs((b[1] + b[3]) / 2 - ay) > 4000: continue
                fx, fy = b[2] - b[0], b[3] - b[1]
                denom = ex * fy - ey * fx
                if abs(denom) < 0.2 * length * math.hypot(fx, fy): continue
                t = ((b[0] - a[0]) * fy - (b[1] - a[1]) * fx) / denom
                x, y = a[0] + t * ex, a[1] + t * ey
                if reach(x, y, a) <= limit and reach(x, y, b) <= limit: found.append((x, y))
        return found

    def from_the_centerline(key):
        """The block between the two corners the city's centerline file gives it, moved to its curb.

        A corner is a node both streets pass through. Failing that, a node of this street within
        150 feet of the cross street (offset junctions, divided roads), then the same with the
        borough ignored (streets on a borough line are filed under either side).
        """
        boro, on, frm, to, side = key
        ends, meets = centerline()
        def nodes(name, any_borough):
            return [(node, ends[(b, name), "xy", node]) for b in ("MXKQR" if any_borough else boro)
                    for node in ends.get((b, name), ())]
        def corner(cross, loose, any_borough):
            own, name = nodes(canon(on), any_borough), canon(cross)
            if name == "DEADEND":                           # where the street stops and meets nothing else
                adj = ends["adj"]
                return [xy for node, xy in own if len(meets[node]) == 1
                        and sum(len(adj[b, canon(on)].get(node, ())) for b in "MXKQR") == 1]
            if not loose: return [xy for node, xy in own if name in meets[node]]
            theirs = [xy for _, xy in nodes(name, any_borough)]
            return [xy for _, xy in own if any(abs(xy[0] - q[0]) <= 150 and abs(xy[1] - q[1]) <= 150 for q in theirs)]
        for loose, any_borough in ((False, False), (True, False), (True, True)):
            best, best_d = None, 4000
            for a in corner(frm, loose, any_borough):
                for b in corner(to, loose, any_borough):
                    d = math.hypot(a[0] - b[0], a[1] - b[1])
                    if 120 <= d < best_d: best, best_d = (a, b), d
            if not best: continue
            (ax, ay), (bx, by) = best
            ux, uy = (bx - ax) / best_d, (by - ay) / best_d
            return shifted((round(ax + 30 * ux), round(ay + 30 * uy), round(bx - 30 * ux), round(by - 30 * uy)), side, 17)
        return from_loose_names(key)

    def loose_corners(boro, on, cross, radius):
        """Nodes of the street `on` nearest the street `cross`, with both names matched loosely
        (`core`): the sign records and the centerline file often spell a street differently."""
        ends, meets = centerline()
        own = [node for street in ends["cores"].get((boro, core(on)), ()) for node in ends[street]]
        theirs = [ends["xy", node] for b in "MXKQR" for street in ends["cores"].get((b, core(cross)), ())
                  for node in ends[street]]
        gaps = []
        for node in own:
            x, y = ends["xy", node]
            gap = min((math.hypot(x - q[0], y - q[1]) for q in theirs if abs(x - q[0]) <= radius and abs(y - q[1]) <= radius),
                      default=None)
            if gap is not None and gap <= radius: gaps.append((gap, node))
        if not gaps: return []
        closest = min(gaps)[0]
        return [node for gap, node in gaps if gap <= closest + 30]     # the junction itself, not its neighbours

    def from_loose_names(key):
        """As from_the_centerline, with names matched loosely and junctions up to 600 feet out of line."""
        boro, on, frm, to, side = key
        ends, _ = centerline()
        for radius in (150, 600):
            best, best_d = None, 4000
            for a in loose_corners(boro, on, frm, radius):
                for b in loose_corners(boro, on, to, radius):
                    (ax, ay), (bx, by) = ends["xy", a], ends["xy", b]
                    d = math.hypot(ax - bx, ay - by)
                    if 120 <= d < best_d: best, best_d = ((ax, ay), (bx, by)), d
            if not best: continue
            (ax, ay), (bx, by) = best
            ux, uy = (bx - ax) / best_d, (by - ay) / best_d
            return shifted((round(ax + 30 * ux), round(ay + 30 * uy), round(bx - 30 * ux), round(by - 30 * uy)), side, 17)
        return None

    def from_one_corner(key):
        """For a side with only one cross street the centerline file knows ("No Name Street", a boardwalk,
        a ramp): the stretch of the street running from that corner to the next junction, in whichever
        direction no other block on this side of the street already occupies. None unless exactly one fits."""
        boro, on, frm, to, side = key
        if side not in opposite: return None
        ends, meets = centerline()
        found = [loose_corners(boro, on, cross, 150) for cross in (frm, to)]
        if bool(found[0]) == bool(found[1]): return None
        taken = [lines[k] for k in same_side.get((boro, on, side), ()) if lines.get(k)]
        streets = ends["cores"].get((boro, core(on)), ())
        # The unnamed end is often a dead end or the water: then the stretch that stops dead is the one.
        other = canon(to if found[0] else frm)
        stops = other in ("DEADEND", "BOARDWALK", "EASTRIVER", "HUDSONRIVER", "HARLEMRIVER", "OCEANPROMENADE", "BULKHEAD")
        candidates, dead_ends = [], []
        for start in found[0] or found[1]:
            for street in streets:
                for step in ends["adj"][street].get(start, ()):
                    before, node, length = start, step, 0.0
                    while True:
                        (ax, ay), (bx, by) = ends["xy", before], ends["xy", node]
                        length += math.hypot(ax - bx, ay - by)
                        onward = [n for n in ends["adj"][street].get(node, ()) if n != before]
                        if len(meets[node]) > 1 or len(onward) != 1 or length > 3000: break
                        before, node = node, onward[0]
                    (ax, ay), (bx, by) = ends["xy", start], ends["xy", node]
                    d = math.hypot(ax - bx, ay - by)
                    if not 120 <= d <= 3000: continue
                    line = (ax, ay, bx, by)
                    if any(reach((t[0] + t[2]) / 2, (t[1] + t[3]) / 2, line) <= 100 for t in taken): continue
                    ux, uy = (bx - ax) / d, (by - ay) / d
                    candidates.append(shifted((round(ax + 30 * ux), round(ay + 30 * uy),
                                               round(bx - 30 * ux), round(by - 30 * uy)), side, 17))
                    if not onward and len(meets[node]) == 1: dead_ends.append(candidates[-1])
        if stops and len(dead_ends) == 1: return dead_ends[0]
        return candidates[0] if len(candidates) == 1 else None

    def from_the_grid(key):
        """A curb line for a block side with no positioned sign at all.

        The other side of the same block, moved across the road, when that was fitted. Otherwise
        the stretch of the street between the corners it makes with its two cross streets.
        """
        boro, on, frm, to, side = key
        if side not in opposite: return None
        for other in ((boro, on, frm, to, opposite[side]), (boro, on, to, frm, opposite[side])):
            if other in fitted: return shifted(lines[other], side, 34)
        line = from_the_centerline(key)
        if line: return line
        # This side's own curb first, then the opposite curb moved across, then whatever there is.
        # Fitted lines are extended up to 500 feet to reach a corner, and 1,000 only if that finds nothing:
        # tried on sides whose position is known, the first lands a median 27 feet off, the second 37.
        for limit, own, move in ((limit, *choice) for limit in (500, 1000) for choice in (
                (by_street_side.get((boro, on, side), ()), 0),
                (by_street_side.get((boro, on, opposite[side]), ()), 34),
                (by_street.get((boro, on), ()), 0))):
            starts, ends = corners(own, boro, frm, limit), corners(own, boro, to, limit)
            best, best_d = None, 4000
            for a in starts:
                for b in ends:
                    d = math.hypot(a[0] - b[0], a[1] - b[1])
                    if 120 <= d < best_d: best, best_d = (a, b), d
            if not best: continue
            (ax, ay), (bx, by) = best
            ux, uy = (bx - ax) / best_d, (by - ay) / best_d
            line = (round(ax + 30 * ux), round(ay + 30 * uy), round(bx - 30 * ux), round(by - 30 * uy))
            return shifted(line, side, move) if move else line
        return None

    # Block sides nothing above can place, located by hand: the block's two ends along the street's
    # centerline, in State Plane feet (tools/curb_overrides.csv). Moved to the curb like the rest.
    by_hand = {}
    overrides = os.path.join(HERE, "curb_overrides.csv")
    if os.path.exists(overrides):
        with open(overrides, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                key = (row["borough"], row["on_street"], row["from_street"], row["to_street"], row["side"])
                ax, ay, bx, by = (float(row[c]) for c in ("x1", "y1", "x2", "y2"))
                d = math.hypot(bx - ax, by - ay)
                ux, uy = (bx - ax) / d, (by - ay) / d
                pull = min(30, d / 4)
                by_hand[key] = shifted((round(ax + pull * ux), round(ay + pull * uy),
                                        round(bx - pull * ux), round(by - pull * uy)), row["side"], 17)
    same_side = defaultdict(list)                       # (borough, street, side) → block sides
    for key in faces: same_side[(key[0], key[1], key[4])].append(key)
    filled = placed = 0
    for key, face in faces.items():
        if lines[key] or face["points"]: continue
        lines[key] = by_hand.get(key) or from_the_grid(key)
        if lines[key]: placed += 1
    for key, face in faces.items():
        if lines[key] or not face["points"]: continue
        boro, on, frm, to, side = key
        px = sum(p[0] for p in face["points"]) / len(face["points"])
        py = sum(p[1] for p in face["points"]) / len(face["points"])
        heading = street_heading(boro, on, px, py)
        if not heading: continue
        dx, dy = heading
        ends = []
        for cross in (frm, to):
            other = nearest(boro, cross, px, py, 1500)
            t = crossing(px, py, dx, dy, other) if other else None
            if t is not None: ends.append(t)
        # Pull the ends in from the cross streets' curbs to roughly the corner of this block.
        if len(ends) == 2 and ends[0] * ends[1] < 0:
            t1, t2 = min(ends) + 25, max(ends) - 25
        elif ends:
            t = ends[0]
            t1, t2 = (t + 25, max(100, -t)) if t < 0 else (min(-100, -t), t - 25)
        else:
            t1, t2 = -100, 100
        if t2 - t1 < 40: t1, t2 = -100, 100
        lines[key] = across_the_street(key, (round(px + t1 * dx), round(py + t1 * dy), round(px + t2 * dx), round(py + t2 * dy)))
        filled += 1
    # Last, once every other side is in place: sides with a single known corner.
    for key, face in faces.items():
        if lines[key] or face["points"]: continue
        lines[key] = from_one_corner(key)
        if lines[key]: placed += 1
    print(f"curb lines: {sum(1 for l in lines.values() if l) - filled - placed:,} fitted from signs, {filled:,} traced from the street grid, "
          f"{placed:,} with no positioned sign placed from the streets around them, "
          f"{sum(1 for l in lines.values() if not l):,} left out")
    return lines

# ---------------------------------------------------------------- load tickets

def parse_time(text):
    m = re.match(r"^(\d{2})(\d{2})([AP])$", (text or "").strip().upper())
    if not m: return None
    h, mm = int(m.group(1)), int(m.group(2))
    if h > 12 or mm > 59: return None
    return (h % 12 + (12 if m.group(3) == "P" else 0)) * 60 + mm

def load_tickets():
    tickets, names, coded = [], defaultdict(Counter), defaultdict(lambda: [0, 0])
    for path in sorted(glob.glob(os.path.join(DATA, "tickets-*.csv"))):
        with open(path, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                boro = BOROUGH.get(row["violation_county"].upper())
                if not boro: continue
                try: d = date.fromisoformat(row["issue_date"][:10])
                except ValueError: continue
                if not START <= d <= END: continue
                c1, c2, c3 = row["street_code1"], row["street_code2"], row["street_code3"]
                if c1 not in ("", "0"): names[(boro, c1)][canon(row["street_name"])] += 1
                has_block = c1 not in ("", "0") and c2 not in ("", "0") and c3 not in ("", "0")
                coded[boro][0 if has_block else 1] += 1
                if has_block:
                    tickets.append((boro, c1, c2, c3, d, parse_time(row["violation_time"])))
    # Cross streets often have no street cleaning tickets of their own: name them from all ticket types.
    for path in glob.glob(os.path.join(DATA, "names-*.csv")):
        with open(path, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                boro = BOROUGH.get(row["violation_county"].upper())
                if boro: names[(boro, row["street_code1"])][canon(row["street_name"])] += int(row["n"])
    # Keep every spelling seen for a code, most common first: any of them may be the one the signs use.
    code_name = {key: [n for n, _ in counter.most_common(6)] for key, counter in names.items()}
    return tickets, code_name, coded

# ---------------------------------------------------------------- main

def main():
    faces = load_faces()
    print(f"{len(faces):,} block sides with a street cleaning rule")
    tickets, code_name, coded = load_tickets()
    print(f"{len(tickets):,} tickets with a block, {len(code_name):,} street codes named")
    correction = {b: (c[0] + c[1]) / c[0] for b, c in coded.items() if c[0]}
    print("uncoded-ticket correction:", {b: round(v, 3) for b, v in correction.items()})

    # Cleaning days per (weekday, season) over the period, holidays and emergency suspensions removed.
    suspended = suspended_days()
    quiet = quiet_days(tickets, suspended)
    print(f"{len(quiet)} days with no enforcement outside the holiday calendar:", " ".join(sorted(q.isoformat() for q in quiet)))
    suspended |= quiet
    sessions, season_days = Counter(), Counter()
    d = START
    while d <= END:
        season_days[season(d.month)] += 1
        if d not in suspended: sessions[(d.weekday(), season(d.month))] += 1
        d += timedelta(1)
    # The share of posted Monday to Friday cleaning days that really were cleaning days, overall and by
    # season: the app multiplies by it to turn tickets per cleaning day into tickets per week.
    held = [sum(sessions[(wd, s)] for wd in range(5)) for s in range(4)]
    posted = [5 * season_days[s] / 7 for s in range(4)]
    shares = [sum(held) / sum(posted)] + [h / p for h, p in zip(held, posted)]
    print("share of posted cleaning days held (all year, winter, spring, summer, fall):", [round(v, 3) for v in shares])

    lines = trace_lines(faces)
    # A side with no positioned sign that couldn't be placed either has nowhere to go on the map.
    for key in [key for key, face in faces.items() if not lines[key] and not face["points"]]:
        del faces[key]

    # Block sides grouped by block: borough + street + the pair of cross streets.
    blocks, by_street, truncated = defaultdict(list), defaultdict(lambda: defaultdict(set)), defaultdict(set)
    for key, face in faces.items():
        boro, on, frm, to, side = key
        pair = frozenset((canon(frm), canon(to)))
        blocks[(boro, canon(on), pair)].append(face)
        for cross in pair: by_street[(boro, canon(on))][cross].add(pair)
        for name in (on, frm, to): truncated[(boro, canon(name[:20]))].add(canon(name))   # tickets cut names at 20 letters
        face.update(count=[0.0] * 4, offsets=[], key=key, seen=False,
                    days=frozenset(d for rule in face["rules"] for d in rule[0]))
    street_faces = defaultdict(list)
    for key, face in faces.items():
        street_faces[(key[0], canon(key[1]))].append(face)

    def alongside(sides, weekday):
        """Sides of the same street that run past this block but are signed with different cross
        streets (the far side of a T-junction), and are cleaned on `weekday`."""
        pts = [q for side in sides for q in side["points"]]
        if not pts: return []
        mx, my = sum(q[0] for q in pts) / len(pts), sum(q[1] for q in pts) / len(pts)
        found = []
        for face in street_faces[(sides[0]["key"][0], canon(sides[0]["key"][1]))]:
            if weekday not in face["days"]: continue
            span = lines.get(face["key"])
            if not span: continue
            ax, ay, bx, by = span
            dx, dy = bx - ax, by - ay
            length2 = dx * dx + dy * dy
            if length2 < 1: continue
            t = ((mx - ax) * dx + (my - ay) * dy) / length2
            if not 0 <= t <= 1: continue
            if math.hypot(ax + t * dx - mx, ay + t * dy - my) <= 200: found.append(face)
        return found
    sign_streets = {key for key in by_street}

    def spellings(boro, code):
        out = []
        for name in code_name.get((boro, code), []):
            out.append(name)
            full = truncated.get((boro, name))
            if full and len(full) == 1: out.extend(full)
        return out

    def find_block(boro, c1, c2, c3):
        for on in spellings(boro, c1):
            if (boro, on) not in sign_streets: continue
            a_names, b_names = spellings(boro, c2), spellings(boro, c3)
            for a in a_names:
                for b in b_names:
                    sides = blocks.get((boro, on, frozenset((a, b))))
                    if sides: return sides
            # One cross street recognised and only one block on this street touches it.
            touching = {pair for name in a_names + b_names for pair in by_street[(boro, on)].get(name, ())}
            if len(touching) == 1: return blocks[(boro, on, next(iter(touching)))]
        return None

    known_streets = {(boro, name) for (boro, _), names in code_name.items() for name in names}
    known_streets |= {(boro, full) for (boro, short), fulls in truncated.items() if (boro, short) in known_streets for full in fulls}

    matched = unmatched = 0
    totals, hits = Counter(), Counter()
    cache = {}
    for boro, c1, c2, c3, day, minute in tickets:
        totals[boro] += 1
        block = (boro, c1, c2, c3)
        if block not in cache: cache[block] = find_block(*block)
        sides = cache[block]
        if not sides:
            unmatched += 1; continue
        for face in sides: face["seen"] = True
        weekday = day.weekday()
        candidates = [f for f in sides if weekday in f["rule"][0]] or [f for f in sides if weekday in f["days"]]
        if not candidates: candidates = alongside(sides, weekday)
        if minute is not None and len(candidates) > 1:
            inside = [f for f in candidates if -5 <= (minute - f["rule"][1]) % 1440 <= ((f["rule"][2] - f["rule"][1]) % 1440) + 15]
            candidates = inside or candidates
        if not candidates:
            unmatched += 1; continue
        matched += 1
        hits[boro] += 1
        for face in candidates:
            face["seen"] = True
            face["count"][season(day.month)] += 1 / len(candidates)
            if minute is not None:
                offset = (minute - face["rule"][1]) % 1440
                if offset <= (face["rule"][2] - face["rule"][1]) % 1440 + 15: face["offsets"].append(offset)
    print(f"matched {matched:,} tickets to a block side ({matched / (matched + unmatched):.1%}); {unmatched:,} unmatched")
    # Scale each borough up for the tickets that could not be placed on a block.
    for boro in correction:
        if hits[boro]: correction[boro] = min(2.0, correction[boro] * totals[boro] / hits[boro])
    print("total correction:", {b: round(v, 3) for b, v in correction.items()})

    # Other ticket types: counted per block by the city's server, shared between the block's sides.
    for face in faces.values(): face["types"] = [0.0] * len(TYPES)
    type_total, type_hit = Counter(), Counter()
    for path in sorted(glob.glob(os.path.join(DATA, "counts-*.csv"))):
        with open(path, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                boro = BOROUGH.get(row["violation_county"].upper())
                kind = next((i for i, (_, codes, _) in enumerate(TYPES) if row["violation_code"] in codes), None)
                if not boro or kind is None: continue
                n = int(row["n"])
                type_total[(kind, boro)] += n
                block = (boro, row["street_code1"], row["street_code2"], row["street_code3"])
                if "0" in block[1:] or "" in block[1:]: continue
                if block not in cache: cache[block] = find_block(*block)
                sides = cache[block]
                if not sides: continue
                type_hit[(kind, boro)] += n
                for face in sides:
                    face["types"][kind] += n / len(sides)
                    face["seen"] = True
    weeks = ((END - START).days + 1) / 7
    for i, (name, _, _) in enumerate(TYPES):
        total, hit = sum(v for (k, _), v in type_total.items() if k == i), sum(v for (k, _), v in type_hit.items() if k == i)
        print(f"{name}: {total:,} tickets, {hit / max(total, 1):.1%} placed on a street cleaning block")

    records, overall_rates, drawn = [], [], 0
    for key, face in faces.items():
        boro, on, frm, to, side = key
        days, start, end = face["rule"]
        per_season = [sum(sessions[(wd, s)] for wd in days) for s in range(4)]
        total_sessions = sum(per_season)
        line = lines[key]
        if line: drawn += 1
        else:
            x, y = face["points"][0]; line = (round(x), round(y), round(x), round(y))
        # No figure where the street never appears in ticket records, or no ticket of any kind was ever
        # placed on this block: that is far more often a block the records don't line up with than a
        # block nobody tickets, so the app says "no data" instead of zero.
        face["known"] = (boro, canon(on)) in known_streets and face["seen"]
        if not face["known"] or not total_sessions:
            rates = [UNKNOWN] * 5
        else:
            k = correction.get(boro, 1.0)
            overall = sum(face["count"]) * k / total_sessions
            seasonal = [(face["count"][s] * k + SHRINK * overall) / (per_season[s] + SHRINK) for s in range(4)]
            rates = [min(65534, round(r * 100)) for r in [overall] + seasonal]
            overall_rates.append(overall)
        offsets = sorted(face["offsets"])
        if len(offsets) >= 8:
            median, p90 = min(254, offsets[len(offsets) // 2]), min(254, offsets[int(len(offsets) * 0.9)])
        else:
            median = p90 = 255
        records.append(1)
        face["out"] = (line, rates, median, p90)

    # Fixed level cut points on a roughly logarithmic scale, so busy Manhattan blocks
    # still differ from each other: about 37% / 32% / 19% / 10% / 2% of block sides citywide.
    cuts = [0.1, 0.4, 1.0, 2.5]
    for lo, hi in zip([0] + cuts, cuts + [1e9]):
        print(f"  {lo:>4}-{hi:<5}: {sum(1 for r in overall_rates if lo <= r < hi) / len(overall_rates):.1%}")
    print("level cut points (tickets per cleaning day):", [round(c, 2) for c in cuts])
    print(f"{len(records):,} records, {drawn:,} with a curb line, {len(overall_rates):,} with a rate, "
          f"{sum(1 for r in overall_rates if r < 0.02):,} with almost none")

    write_geopackage(faces, known_streets, weeks, cuts, shares)

# EPSG:2263, the State Plane feet the city publishes sign positions in.
WKT_2263 = ('PROJCS["NAD83 / New York Long Island (ftUS)",GEOGCS["NAD83",DATUM["North_American_Datum_1983",'
            'SPHEROID["GRS 1980",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]],'
            'PROJECTION["Lambert_Conformal_Conic_2SP"],PARAMETER["latitude_of_origin",40.1666666666667],'
            'PARAMETER["central_meridian",-74],PARAMETER["standard_parallel_1",41.0333333333333],'
            'PARAMETER["standard_parallel_2",40.6666666666667],PARAMETER["false_easting",984250],'
            'PARAMETER["false_northing",0],UNIT["US survey foot",0.304800609601219],AUTHORITY["EPSG","2263"]]')
DAY_CODES = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]

def write_geopackage(faces, known_streets, weeks, cuts, shares):
    """sweep.gpkg: everything the app knows about each block side, as an OGC GeoPackage.

    A GeoPackage is a SQLite file, so the phone reads it natively and desktop GIS tools open it.
      block_sides     one curb line per block side (EPSG:2263) with its names and ticket rates
      cleaning_rules  the street cleaning windows posted on each block side, most common first
      layers          the ticket layers the map can show: which column, its title, unit and colour cut points
      metadata        data version, the period the tickets cover, and cleaning_day_share: the share of
                      posted cleaning days that were held (all year, winter, spring, summer, fall)
    Rates are NULL where there is no data: the street never appears in ticket records, or no ticket
    of any kind could be placed on the block.
    """
    import sqlite3, json
    if os.path.exists(GPKG_OUT): os.remove(GPKG_OUT)
    db = sqlite3.connect(GPKG_OUT)
    db.executescript("""
        PRAGMA application_id = 0x47504B47;
        PRAGMA user_version = 10300;
        CREATE TABLE gpkg_spatial_ref_sys (srs_name TEXT NOT NULL, srs_id INTEGER PRIMARY KEY, organization TEXT NOT NULL,
            organization_coordsys_id INTEGER NOT NULL, definition TEXT NOT NULL, description TEXT);
        CREATE TABLE gpkg_contents (table_name TEXT PRIMARY KEY, data_type TEXT NOT NULL, identifier TEXT UNIQUE,
            description TEXT DEFAULT '', last_change DATETIME NOT NULL DEFAULT (strftime('%%Y-%%m-%%dT%%H:%%M:%%fZ','now')),
            min_x DOUBLE, min_y DOUBLE, max_x DOUBLE, max_y DOUBLE, srs_id INTEGER,
            CONSTRAINT fk_gc_r_srs_id FOREIGN KEY (srs_id) REFERENCES gpkg_spatial_ref_sys(srs_id));
        CREATE TABLE gpkg_geometry_columns (table_name TEXT NOT NULL, column_name TEXT NOT NULL, geometry_type_name TEXT NOT NULL,
            srs_id INTEGER NOT NULL, z TINYINT NOT NULL, m TINYINT NOT NULL,
            CONSTRAINT pk_geom_cols PRIMARY KEY (table_name, column_name),
            CONSTRAINT fk_gc_tn FOREIGN KEY (table_name) REFERENCES gpkg_contents(table_name),
            CONSTRAINT fk_gc_srs FOREIGN KEY (srs_id) REFERENCES gpkg_spatial_ref_sys(srs_id));
        CREATE TABLE block_sides (fid INTEGER PRIMARY KEY, geom BLOB, borough TEXT, street TEXT NOT NULL, from_street TEXT,
            to_street TEXT, side TEXT NOT NULL,
            cleaning REAL, cleaning_winter REAL, cleaning_spring REAL, cleaning_summer REAL, cleaning_fall REAL,
            ticket_median_min INTEGER, ticket_p90_min INTEGER%s);
        CREATE TABLE cleaning_rules (block_fid INTEGER NOT NULL, rank INTEGER NOT NULL, days TEXT NOT NULL,
            start_minute INTEGER NOT NULL, end_minute INTEGER NOT NULL, PRIMARY KEY (block_fid, rank)) WITHOUT ROWID;
        CREATE TABLE layers (id TEXT PRIMARY KEY, sort INTEGER NOT NULL, title TEXT NOT NULL, rate_column TEXT NOT NULL,
            unit TEXT NOT NULL, seasonal INTEGER NOT NULL, cuts TEXT NOT NULL);
        CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    """ % "".join(f", {column} REAL" for _, _, column in TYPES))
    db.executemany("INSERT INTO gpkg_spatial_ref_sys VALUES (?,?,?,?,?,?)", [
        ("Undefined cartesian SRS", -1, "NONE", -1, "undefined", None),
        ("Undefined geographic SRS", 0, "NONE", 0, "undefined", None),
        ("WGS 84 geodetic", 4326, "EPSG", 4326, 'GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563]],'
         'PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433],AUTHORITY["EPSG","4326"]]', None),
        ("NAD83 / New York Long Island (ftUS)", 2263, "EPSG", 2263, WKT_2263, None)])

    version = int(date.today().strftime("%Y%m%d"))
    rows, rules, rates = [], [], [[] for _ in TYPES]
    xs, ys = [], []
    for fid, (key, face) in enumerate(faces.items(), 1):
        boro, on, frm, to, side = key
        (x1, y1, x2, y2), cleaning, median, p90 = face["out"]
        xs += [x1, x2]; ys += [y1, y2]
        # GeoPackage geometry: "GP" header (little-endian, no envelope, srs 2263) + WKB LineString.
        geom = b"GP" + struct.pack("<BBi", 0, 1, 2263) + struct.pack("<BII4d", 1, 2, 2, x1, y1, x2, y2)
        known = face["known"]
        others = []
        for i in range(len(TYPES)):
            # No scaling up: the tickets that didn't land here are mostly on blocks with no street cleaning.
            per_week = round(face["types"][i] / weeks, 2)
            if known: rates[i].append(per_week)
            others.append(per_week if known else None)
        rows.append((fid, geom, boro, on, frm or None, to or None, side,
                     *[None if r == UNKNOWN else r / 100 for r in cleaning],
                     None if median == 255 else median, None if p90 == 255 else p90, *others))
        for rank, (rule, _) in enumerate(face["rules"].most_common(3)):
            days, start, end = rule
            rules.append((fid, rank, ",".join(DAY_CODES[d] for d in sorted(days)), start, end))
    db.executemany(f"INSERT INTO block_sides VALUES ({','.join('?' * (14 + len(TYPES)))})", rows)
    db.executemany("INSERT INTO cleaning_rules VALUES (?,?,?,?,?)", rules)
    text = lambda values: ",".join(f"{v:g}" for v in values)
    db.execute("INSERT INTO layers VALUES ('cleaning', 0, 'Street cleaning', 'cleaning', 'tickets per cleaning day', 1, ?)", (text(cuts),))
    for i, (title, _, column) in enumerate(TYPES, 1):
        db.execute("INSERT INTO layers VALUES (?,?,?,?,?,0,?)", (column, i, title, column, "tickets per week", text([0.1, 0.3, 0.8, 2.0])))
    db.executemany("INSERT INTO metadata VALUES (?,?)", [("version", str(version)), ("period", "July 2025 to November 2026"),
                                                          ("cleaning_day_share", ",".join(f"{v:.3f}" for v in shares))])
    db.execute("INSERT INTO gpkg_contents (table_name, data_type, identifier, description, min_x, min_y, max_x, max_y, srs_id) "
               "VALUES ('block_sides', 'features', 'block_sides', 'NYC block sides with street cleaning rules and ticket rates', ?,?,?,?, 2263)",
               (min(xs), min(ys), max(xs), max(ys)))
    for table, description in [("cleaning_rules", "Street cleaning windows per block side"),
                               ("layers", "Ticket layers the map can show"), ("metadata", "Data version and period")]:
        db.execute("INSERT INTO gpkg_contents (table_name, data_type, identifier, description) VALUES (?, 'attributes', ?, ?)",
                   (table, table, description))
    db.execute("INSERT INTO gpkg_geometry_columns VALUES ('block_sides', 'geom', 'LINESTRING', 2263, 0, 0)")
    db.commit()
    db.execute("VACUUM")
    db.close()
    # The version stamp the app compares with the server's manifest (see DataFiles.swift).
    with open(os.path.join(os.path.dirname(GPKG_OUT), "data.json"), "w") as f:
        json.dump({"version": version, "period": "July 2025 to November 2026"}, f)
    for (name, _, _), values in zip(TYPES, rates):
        values.sort()
        q = lambda f: values[int(len(values) * f)]
        print(f"  {name}: per week median {q(.5):.2f}, p75 {q(.75):.2f}, p90 {q(.9):.2f}, p98 {q(.98):.2f}")
    print(f"wrote {os.path.relpath(GPKG_OUT)}: {len(rows):,} block sides, {len(rules):,} rules, "
          f"{os.path.getsize(GPKG_OUT) / 1e6:.1f} MB, version {version}")

if __name__ == "__main__":
    main()
