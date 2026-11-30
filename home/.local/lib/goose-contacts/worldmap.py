"""The offline world map of the World panel (CONTACTS-HUB.md 11.2).

world_map.json is built once by tools/build_world_map.py from Natural Earth 110m admin-0 countries (public domain, via the
world-atlas@2.0.2 package) and committed: Miller projection, 2000 units wide, country shapes as SVG path data keyed by ISO
3166-1 alpha-2, plus dots for countries too small for a shape and the list of countries with neither. No network at run time.
Op `world-map` returns that file with the Europe inset's box (in map units) and the codes whose shape lies in it.
"""

from __future__ import annotations

import json
import math
from pathlib import Path

import backend

MAP_FILE = Path(__file__).resolve().parent / "world_map.json"
EUROPE_LON = (-11.0, 41.0)          # the inset's frame, degrees
EUROPE_LAT = (34.0, 61.0)
NOT_EUROPE = frozenset(("LB", "SY", "TN"))   # inside the frame, on the other shore
_cache: dict = {}


def load() -> dict:
    """The parsed map file (read once)."""
    if "map" not in _cache:
        try:
            _cache["map"] = json.loads(MAP_FILE.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            raise backend.ContactError("io_error", f"The world map is unavailable: {exc}") from exc
    return _cache["map"]


def project(data: dict, lon: float, lat: float) -> tuple:
    """Map units of a longitude and latitude (the file's Miller projection, top at 84 N)."""
    scale = data["width"] / (2 * math.pi)
    y = lambda value: -1.25 * math.log(math.tan(math.pi / 4 + 0.4 * math.radians(value))) * scale
    return (lon + 180.0) / 360.0 * data["width"], y(lat) - y(84.0)


def europe_box(data: dict) -> list:
    x0, y0 = project(data, EUROPE_LON[0], EUROPE_LAT[1])
    x1, y1 = project(data, EUROPE_LON[1], EUROPE_LAT[0])
    return [round(x0), round(y0), round(x1), round(y1)]


def europe_codes(data: dict | None = None) -> list:
    """The countries whose centre (or dot) is inside the Europe inset."""
    data = data or load()
    x0, y0, x1, y1 = europe_box(data)
    inside = [code for code, item in data["countries"].items() if x0 <= item["c"][0] <= x1 and y0 <= item["c"][1] <= y1]
    inside += [code for code, point in data.get("points", {}).items() if x0 <= point[0] <= x1 and y0 <= point[1] <= y1]
    return sorted(set(inside) - NOT_EUROPE)


def view() -> dict:
    """Op `world-map`."""
    data = load()
    return {"map": data, "europe": {"box": europe_box(data), "codes": europe_codes(data)}}
