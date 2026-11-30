#!/usr/bin/env python3
"""Build world_map.json (the World panel's offline map) from Natural Earth 110m admin-0 countries.

Source: the `world-atlas@2.0.2` npm package, file `countries-110m.json` (TopoJSON, https://github.com/topojson/world-atlas).
The data is Natural Earth (https://www.naturalearthdata.com), public domain; the package wrapper is ISC.
This script is run by hand when the map should change; the app only reads the finished world_map.json (no network at run time).

    python3 tools/build_world_map.py [countries-110m.json] [out world_map.json]

With no input path it downloads the file once from cdn.jsdelivr.net. Output: {"version", "source", "licence", "width", "height",
"countries": {ISO alpha-2: {"d": "M x y L x y ... Z", "bb": [x0, y0, x1, y1], "c": [cx, cy]}},
"points": {code: [x, y]} (dots for countries too small for a shape), "missing": {code: reason} (no shape in countries).
The projection is Miller cylindrical (kinder to Europe than plain equirectangular), 2000 units wide, latitudes 84 N to 58 S
(Antarctica is left out), whole-unit coordinates. The ISO table is the registry's (iso.py); features Natural Earth has no
ISO code for are folded into their parent (N. Cyprus into CY, Somaliland into SO) or named (Kosovo is XK).
"""

from __future__ import annotations

import json
import math
import sys
import unicodedata
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent
sys.path.insert(0, str(APP))
import iso  # noqa: E402

URL = "https://cdn.jsdelivr.net/npm/world-atlas@2.0.2/countries-110m.json"
WIDTH = 2000.0
LAT_TOP, LAT_BOTTOM = 84.0, -58.0
SCALE = WIDTH / (2 * math.pi)
ALIASES = {
    "W. Sahara": "EH", "Dem. Rep. Congo": "CD", "Congo": "CG", "Dominican Rep.": "DO", "Falkland Is.": "FK",
    "Fr. S. Antarctic Lands": "TF", "United States of America": "US", "Central African Rep.": "CF", "Eq. Guinea": "GQ",
    "eSwatini": "SZ", "Palestine": "PS", "Bosnia and Herz.": "BA", "Macedonia": "MK", "Solomon Is.": "SB", "Kosovo": "XK",
    "S. Sudan": "SS", "Czechia": "CZ", "Côte d'Ivoire": "CI", "Taiwan": "TW", "N. Cyprus": "CY", "Somaliland": "SO",
    "Antarctica": "AQ", "Turkey": "TR",
}
# Countries too small for the 110m shapes get a dot at (lon, lat), rounded; the rest of "missing" has no mark on the map.
POINTS = {
    "AD": (1.6, 42.5), "AG": (-61.8, 17.1), "AI": (-63.1, 18.2), "AS": (-170.7, -14.3), "AW": (-70.0, 12.5), "AX": (19.9, 60.2),
    "BB": (-59.5, 13.2), "BH": (50.55, 26.0), "BL": (-62.8, 17.9), "BM": (-64.75, 32.3), "BQ": (-68.3, 12.2), "BV": (3.4, -54.4),
    "CC": (96.8, -12.2), "CK": (-159.8, -21.2), "CV": (-23.6, 15.1), "CW": (-69.0, 12.2), "CX": (105.7, -10.5), "DM": (-61.4, 15.4),
    "FM": (158.2, 6.9), "FO": (-6.9, 62.0), "GD": (-61.7, 12.1), "GF": (-53.0, 4.0), "GG": (-2.6, 49.45), "GI": (-5.35, 36.14),
    "GP": (-61.6, 16.2), "GS": (-36.5, -54.4), "GU": (144.8, 13.4), "HK": (114.2, 22.3), "HM": (73.5, -53.1), "IM": (-4.5, 54.2),
    "IO": (72.4, -7.3), "JE": (-2.1, 49.2), "KI": (173.0, 1.4), "KM": (43.3, -11.7), "KN": (-62.7, 17.3), "KY": (-81.2, 19.3),
    "LC": (-61.0, 13.9), "LI": (9.55, 47.15), "MC": (7.42, 43.74), "MF": (-63.05, 18.07), "MH": (171.0, 7.1), "MO": (113.55, 22.2),
    "MP": (145.7, 15.2), "MQ": (-61.0, 14.6), "MS": (-62.2, 16.75), "MT": (14.4, 35.9), "MU": (57.55, -20.3), "MV": (73.5, 3.2),
    "NF": (167.95, -29.0), "NR": (166.9, -0.53), "NU": (-169.9, -19.05), "PF": (-149.4, -17.7), "PM": (-56.3, 46.8),
    "PN": (-128.3, -24.4), "PW": (134.6, 7.5), "RE": (55.5, -21.1), "SC": (55.5, -4.6), "SG": (103.8, 1.35), "SH": (-5.7, -15.95),
    "SJ": (15.6, 78.2), "SM": (12.46, 43.94), "ST": (6.6, 0.3), "SX": (-63.05, 18.04), "TC": (-71.8, 21.8), "TK": (-171.8, -9.2),
    "TO": (-175.2, -21.2), "TV": (179.2, -8.5), "VA": (12.45, 41.9), "VC": (-61.2, 13.25), "VG": (-64.6, 18.4), "VI": (-64.9, 18.35),
    "WF": (-176.2, -13.3), "WS": (-172.1, -13.6), "YT": (45.15, -12.8),
}


def miller(lon: float, lat: float) -> tuple:
    lat = max(-85.0, min(85.0, lat))
    y = 1.25 * math.log(math.tan(math.pi / 4 + 0.4 * math.radians(lat)))
    return (lon + 180.0) / 360.0 * WIDTH, -y * SCALE


Y_TOP = miller(0, LAT_TOP)[1]
Y_BOTTOM = miller(0, LAT_BOTTOM)[1]
HEIGHT = round(Y_BOTTOM - Y_TOP)


def project(lon: float, lat: float) -> tuple:
    x, y = miller(lon, lat)
    return round(x), round(y - Y_TOP)


def fold(text: str) -> str:
    return "".join(ch for ch in unicodedata.normalize("NFKD", text.casefold()) if ch.isalnum())


def decode(topology: dict):
    """The TopoJSON arcs as lists of (lon, lat), delta-decoded and scaled."""
    sx, sy = topology["transform"]["scale"]
    tx, ty = topology["transform"]["translate"]
    arcs = []
    for arc in topology["arcs"]:
        x = y = 0
        points = []
        for dx, dy in arc:
            x, y = x + dx, y + dy
            points.append((x * sx + tx, y * sy + ty))
        arcs.append(points)
    return arcs


def ring_points(arc_ids, arcs):
    points = []
    for arc_id in arc_ids:
        part = arcs[arc_id] if arc_id >= 0 else list(reversed(arcs[~arc_id]))
        points.extend(part if not points else part[1:])
    return points


def unwrap(lonlat):
    """Longitudes made continuous (a ring that crosses the antimeridian jumps by 360 degrees between two points)."""
    out = [lonlat[0]]
    for lon, lat in lonlat[1:]:
        last = out[-1][0]
        while lon - last > 180:
            lon -= 360
        while lon - last < -180:
            lon += 360
        out.append((lon, lat))
    return out


def clip_axis(points, low, high):
    """Sutherland-Hodgman against low <= lon <= high."""
    for edge, inside in ((low, lambda lon: lon >= low), (high, lambda lon: lon <= high)):
        result = []
        for i, current in enumerate(points):
            previous = points[i - 1]
            if inside(current[0]) != inside(previous[0]):
                t = (edge - previous[0]) / (current[0] - previous[0])
                result.append((edge, previous[1] + t * (current[1] - previous[1])))
            if inside(current[0]):
                result.append(current)
        points = result
        if not points:
            break
    return points


def split_antimeridian(lonlat):
    """The ring as one or two rings inside -180..180 (a ring across the antimeridian is cut there, each side closed on the edge)."""
    flat = unwrap(lonlat)
    if all(-180 <= lon <= 180 for lon, _ in flat):
        return [flat]
    pieces = []
    for shift in (-360, 0, 360):
        piece = clip_axis([(lon + shift, lat) for lon, lat in flat], -180.0, 180.0)
        if len(piece) >= 3:
            pieces.append(piece)
    return pieces


def simplify(points, tolerance=0.9):
    """Douglas-Peucker on a closed ring (projected, whole units); keeps at least a triangle."""
    if len(points) <= 4:
        return points

    def dist(p, a, b):
        (x, y), (x1, y1), (x2, y2) = p, a, b
        if (x1, y1) == (x2, y2):
            return math.hypot(x - x1, y - y1)
        return abs((y2 - y1) * x - (x2 - x1) * y + x2 * y1 - y2 * x1) / math.hypot(x2 - x1, y2 - y1)

    keep = [False] * len(points)
    keep[0] = keep[-1] = True
    stack = [(0, len(points) - 1)]
    while stack:
        lo, hi = stack.pop()
        far, at = 0.0, -1
        for i in range(lo + 1, hi):
            d = dist(points[i], points[lo], points[hi])
            if d > far:
                far, at = d, i
        if at >= 0 and far > tolerance:
            keep[at] = True
            stack += [(lo, at), (at, hi)]
    return [p for p, k in zip(points, keep) if k]


def ring_path(points) -> str:
    """"M x y L x y x y ... Z" (an implicit lineto continues after L, as in SVG)."""
    flat = " ".join(f"{x} {y}" for x, y in points)
    first, _, rest = flat.partition(" ")
    first_y, _, rest = rest.partition(" ")
    return f"M{first} {first_y}L{rest}Z" if rest else f"M{first} {first_y}Z"


def area(points) -> float:
    return abs(sum(points[i][0] * points[(i + 1) % len(points)][1] - points[(i + 1) % len(points)][0] * points[i][1]
                   for i in range(len(points)))) / 2


def centroid(points):
    twice, cx, cy = 0.0, 0.0, 0.0
    for i in range(len(points)):
        x1, y1 = points[i]
        x2, y2 = points[(i + 1) % len(points)]
        cross = x1 * y2 - x2 * y1
        twice += cross
        cx += (x1 + x2) * cross
        cy += (y1 + y2) * cross
    if abs(twice) < 1e-9:
        return points[0]
    return cx / (3 * twice), cy / (3 * twice)


def build(topology: dict) -> dict:
    arcs = decode(topology)
    names = {fold(entry["name"]): code for code, entry in iso.COUNTRIES.items()}
    rings_of: dict = {}
    unmatched = []
    for geometry in topology["objects"]["countries"]["geometries"]:
        name = geometry["properties"]["name"]
        code = ALIASES.get(name) or names.get(fold(name))
        if code is None or code not in iso.COUNTRIES:
            unmatched.append(name)
            continue
        polygons = geometry["arcs"] if geometry["type"] == "MultiPolygon" else [geometry["arcs"]]
        for polygon in polygons:
            for index, ring in enumerate(polygon):
                lonlat = ring_points(ring, arcs)
                if not lonlat or max(lat for _, lat in lonlat) < LAT_BOTTOM:
                    continue                                          # south of the map (Antarctica)
                for piece in split_antimeridian(lonlat):
                    points = [project(lon, lat) for lon, lat in piece]
                    points = [p for i, p in enumerate(points) if i == 0 or p != points[i - 1]]
                    if points[0] == points[-1]:
                        points.pop()
                    points = simplify(points)
                    if len(points) < 3 or area(points) < 1.5:
                        continue
                    rings_of.setdefault(code, []).append((index, points))
    if unmatched:
        raise SystemExit("no ISO code for: " + ", ".join(unmatched))
    countries = {}
    for code in sorted(rings_of):
        rings = rings_of[code]
        xs = [x for _, points in rings for x, _ in points]
        ys = [y for _, points in rings for _, y in points]
        biggest = max((points for index, points in rings if index == 0), key=area)
        cx, cy = centroid(biggest)
        countries[code] = {"d": "".join(ring_path(points) for _, points in rings), "bb": [min(xs), min(ys), max(xs), max(ys)],
                           "c": [round(cx), round(cy)]}
    missing = {}
    for code in sorted(iso.COUNTRIES):
        if code not in countries:
            missing[code] = "south of the map" if code == "AQ" else "too small for the 110m map"
    points = {code: list(project(*POINTS[code])) for code in missing if code in POINTS}
    return {"version": 1, "source": "Natural Earth 110m admin-0 countries via world-atlas@2.0.2 (countries-110m.json)",
            "licence": "Natural Earth: public domain; world-atlas: ISC", "projection": "miller", "width": int(WIDTH), "height": HEIGHT,
            "countries": countries, "points": points, "missing": missing}


def main(argv) -> None:
    source = Path(argv[1]) if len(argv) > 1 else None
    out = Path(argv[2]) if len(argv) > 2 else APP / "world_map.json"
    if source is not None:
        topology = json.loads(source.read_text(encoding="utf-8"))
    else:
        with urllib.request.urlopen(URL, timeout=60) as reply:
            topology = json.loads(reply.read().decode("utf-8"))
    data = build(topology)
    out.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"{out}: {out.stat().st_size} bytes, {len(data['countries'])} countries, {len(data['missing'])} without a shape")


if __name__ == "__main__":
    main(sys.argv)
