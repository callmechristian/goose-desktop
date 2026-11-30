#!/usr/bin/env python3
"""Turn a round-capped, round-joined stroke glyph into one equivalent fill-only outline (stdlib only).

GTK 3 draws every icon file named *-symbolic.svg through librsvg with a stylesheet that forces
`rect, circle, path { fill: <foreground> !important }`. A stroke-only Lucide glyph therefore turns
into a solid blob when its shape is closed and vanishes when it is an open line. The GoOSe-Lucide
build calls `outline_svg` to write a fill-only twin for every glyph and points the -symbolic names
at it; the regular names keep the stroke files.

Geometry, with no boolean operations. A stroke with round caps and round joins is the union of the
discs of radius w/2 swept along the path. The path is flattened (cubics, quadratics, smooth
variants and elliptical arcs, absolute and relative, closepath) to a tolerance of `TOLERANCE` units
or finer. Each flattened segment becomes one capsule (two semicircular arcs joined by the two offset
edges). A zero-length segment becomes a disc. A circle or rect is an exact annulus: the outer offset
contour plus the reversed inner offset contour, whose corner radius is max(r - w/2, 0). Every
contour that adds ink runs the same way round, so under fill-rule nonzero the capsules and discs
union and an annulus counts as exactly its ring: one path element is the stroke shape. Shapes with
a real fill keep that fill as their own path element.

Anything that cannot be outlined exactly raises OutlineError naming the glyph: non-round caps or
joins, a non-uniform scale or skew on a stroke, dash arrays, markers, masks, clip paths, filters,
opacity, text, `use`, styles and unknown elements or attributes.
"""
from __future__ import annotations

import math
import re
import sys
import xml.etree.ElementTree as ET

INK = '#EEEAE4'
TOLERANCE = 0.01  # flattening error in glyph units; the build promises 0.02 or finer
SVG_NS = '{http://www.w3.org/2000/svg}'
SHAPES = {'path', 'circle', 'ellipse', 'rect', 'line', 'polyline', 'polygon'}
GEOMETRY = {'path': {'d'}, 'circle': {'cx', 'cy', 'r'}, 'ellipse': {'cx', 'cy', 'rx', 'ry'},
            'rect': {'x', 'y', 'width', 'height', 'rx', 'ry'}, 'line': {'x1', 'y1', 'x2', 'y2'},
            'polyline': {'points'}, 'polygon': {'points'}, 'g': set(), 'svg': {'width', 'height', 'viewBox', 'version'}}
PRESENTATION = {'id', 'transform', 'fill', 'stroke', 'stroke-width', 'stroke-linecap', 'stroke-linejoin',
                'stroke-miterlimit', 'fill-rule', 'fill-opacity', 'stroke-opacity', 'opacity'}
OPACITY = {'fill-opacity', 'stroke-opacity', 'opacity'}
NUMBER = re.compile(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?')
ARGS = {'M': 2, 'L': 2, 'H': 1, 'V': 1, 'C': 6, 'S': 4, 'Q': 4, 'T': 2, 'A': 7, 'Z': 0}
EPS = 1e-9


class OutlineError(ValueError):
    """The glyph cannot be outlined exactly."""


# --- numbers and matrices ---------------------------------------------------------------------

def number(text, what):
    try:
        if not NUMBER.fullmatch(text.strip()):
            raise ValueError(text)
        return float(text)
    except (ValueError, AttributeError):
        raise OutlineError(f'{what}: expected a plain number, got {text!r}') from None


def fmt(value):
    text = f'{value:.3f}'.rstrip('0').rstrip('.')
    return '0' if text in ('', '-0') else text


def multiply(m, n):
    a, b, c, d, e, f = m
    p, q, r, s, t, u = n
    return (a * p + c * q, b * p + d * q, a * r + c * s, b * r + d * s, a * t + c * u + e, b * t + d * u + f)


IDENTITY = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)


def parse_transform(text, name):
    matrix = IDENTITY
    if not text or not text.strip():
        return matrix
    position, text = 0, text.strip()
    pattern = re.compile(r'\s*,?\s*([a-zA-Z]+)\s*\(([^)]*)\)')
    while position < len(text):
        found = pattern.match(text, position)
        if not found:
            raise OutlineError(f'{name}: cannot parse transform {text!r}')
        kind, raw = found.group(1), found.group(2)
        values = [number(item, f'{name}: transform') for item in re.split(r'[\s,]+', raw.strip()) if item]
        if kind == 'translate' and len(values) in (1, 2):
            step = (1, 0, 0, 1, values[0], values[1] if len(values) == 2 else 0.0)
        elif kind == 'scale' and len(values) in (1, 2):
            step = (values[0], 0, 0, values[-1], 0, 0)
        elif kind == 'rotate' and len(values) in (1, 3):
            angle = math.radians(values[0])
            cos, sin = math.cos(angle), math.sin(angle)
            step = (cos, sin, -sin, cos, 0, 0)
            if len(values) == 3:
                cx, cy = values[1], values[2]
                step = multiply(multiply((1, 0, 0, 1, cx, cy), step), (1, 0, 0, 1, -cx, -cy))
        elif kind == 'matrix' and len(values) == 6:
            step = tuple(values)
        else:
            raise OutlineError(f'{name}: unsupported transform {kind}({raw})')
        matrix = multiply(matrix, step)
        position = found.end()
    return matrix


def apply(m, point):
    return (m[0] * point[0] + m[2] * point[1] + m[4], m[1] * point[0] + m[3] * point[1] + m[5])


def similarity(m):
    """The uniform scale of a rotation/reflection/scale/translate matrix, or None."""
    a, b, c, d = m[:4]
    sx, sy = math.hypot(a, b), math.hypot(c, d)
    if sx < EPS or abs(sx - sy) > 1e-9 * max(sx, 1) or abs(a * c + b * d) > 1e-9 * max(sx * sy, 1):
        return None
    return sx


# --- flattening -------------------------------------------------------------------------------

def flatten_cubic(p0, p1, p2, p3, tol, depth=0):
    """Points after p0. Control points within tol/0.75 of the chord bound the deviation by tol."""
    dx, dy = p3[0] - p0[0], p3[1] - p0[1]
    chord = math.hypot(dx, dy)

    def away(p):
        if chord < EPS:
            return math.hypot(p[0] - p0[0], p[1] - p0[1])
        return abs((p[0] - p0[0]) * dy - (p[1] - p0[1]) * dx) / chord

    if depth >= 16 or 0.75 * max(away(p1), away(p2)) <= tol:
        return [p3]
    mid = lambda a, b: ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
    p01, p12, p23 = mid(p0, p1), mid(p1, p2), mid(p2, p3)
    p012, p123 = mid(p01, p12), mid(p12, p23)
    centre = mid(p012, p123)
    return flatten_cubic(p0, p01, p012, centre, tol, depth + 1) + flatten_cubic(centre, p123, p23, p3, tol, depth + 1)


def flatten_quadratic(p0, p1, p2, tol):
    third = lambda a, b: (a[0] + (b[0] - a[0]) * 2 / 3, a[1] + (b[1] - a[1]) * 2 / 3)
    return flatten_cubic(p0, third(p0, p1), third(p2, p1), p2, tol)


def flatten_arc(p0, rx, ry, rotation, large, sweep, p3, tol):
    """Points after p0 along an SVG elliptical arc (implementation notes F.6.5)."""
    if abs(p0[0] - p3[0]) < EPS and abs(p0[1] - p3[1]) < EPS:
        return []
    rx, ry = abs(rx), abs(ry)
    if rx < EPS or ry < EPS:
        return [p3]
    phi = math.radians(rotation)
    cos, sin = math.cos(phi), math.sin(phi)
    hx, hy = (p0[0] - p3[0]) / 2, (p0[1] - p3[1]) / 2
    x1, y1 = cos * hx + sin * hy, -sin * hx + cos * hy
    lam = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
    if lam > 1:
        rx, ry = rx * math.sqrt(lam), ry * math.sqrt(lam)
    numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
    denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
    coefficient = math.sqrt(max(0.0, numerator / denominator)) * (-1 if large == sweep else 1)
    cxp, cyp = coefficient * rx * y1 / ry, -coefficient * ry * x1 / rx
    cx = cos * cxp - sin * cyp + (p0[0] + p3[0]) / 2
    cy = sin * cxp + cos * cyp + (p0[1] + p3[1]) / 2
    start = math.atan2((y1 - cyp) / ry, (x1 - cxp) / rx)
    end = math.atan2((-y1 - cyp) / ry, (-x1 - cxp) / rx)
    delta = end - start
    if not sweep and delta > 0:
        delta -= 2 * math.pi
    elif sweep and delta < 0:
        delta += 2 * math.pi
    biggest = max(rx, ry)
    step = math.pi / 2 if tol >= biggest else 2 * math.acos(1 - tol / biggest)
    count = max(1, math.ceil(abs(delta) / step))
    points = []
    for index in range(1, count):
        angle = start + delta * index / count
        ex, ey = rx * math.cos(angle), ry * math.sin(angle)
        points.append((cos * ex - sin * ey + cx, sin * ex + cos * ey + cy))
    points.append(p3)
    return points


class Scanner:
    def __init__(self, text, name):
        self.text, self.at, self.name = text, 0, name

    def skip(self):
        while self.at < len(self.text) and self.text[self.at] in ' \t\r\n,':
            self.at += 1

    def number(self):
        self.skip()
        found = NUMBER.match(self.text, self.at)
        if not found:
            raise OutlineError(f'{self.name}: bad path data near {self.text[self.at:self.at + 12]!r}')
        self.at = found.end()
        return float(found.group())

    def flag(self):
        self.skip()
        if self.at >= len(self.text) or self.text[self.at] not in '01':
            raise OutlineError(f'{self.name}: bad arc flag in path data')
        self.at += 1
        return int(self.text[self.at - 1])


def flatten_path(d, tol, name):
    """Subpaths of a path as (points, closed, drawn). `drawn` is False for a bare moveto."""
    scan = Scanner(d or '', name)
    subpaths, points, closed, drawn = [], [], False, False
    current = start = (0.0, 0.0)
    last_cubic = last_quad = None
    command = ''

    def begin(point):
        nonlocal points, closed, drawn
        if points:
            subpaths.append((points, closed, drawn))
        points, closed, drawn = [point], False, False

    while True:
        scan.skip()
        if scan.at >= len(scan.text):
            break
        char = scan.text[scan.at]
        if char.isalpha():
            if char.upper() not in ARGS:
                raise OutlineError(f'{name}: unsupported path command {char!r}')
            command = char
            scan.at += 1
            if command in 'Zz':
                if points:
                    subpaths.append((points, True, True))
                    points, closed, drawn = [], False, False
                    current = start
                last_cubic = last_quad = None
                continue
        elif not command or command in 'Zz':
            raise OutlineError(f'{name}: path data does not start with a command')
        upper, relative = command.upper(), command.islower()
        if not points and upper != 'M':
            begin(current)  # a drawing command after closepath starts at the subpath start
        ox, oy = current if relative else (0.0, 0.0)
        previous_cubic, previous_quad = last_cubic, last_quad
        last_cubic = last_quad = None
        if upper == 'M':
            current = start = (ox + scan.number(), oy + scan.number())
            begin(current)
            command = 'l' if relative else 'L'
            continue
        if upper == 'L':
            target = (ox + scan.number(), oy + scan.number())
            new = [target]
        elif upper == 'H':
            target = (ox + scan.number() if relative else scan.number(), current[1])
            new = [target]
        elif upper == 'V':
            target = (current[0], oy + scan.number() if relative else scan.number())
            new = [target]
        elif upper == 'C':
            c1 = (ox + scan.number(), oy + scan.number())
            c2 = (ox + scan.number(), oy + scan.number())
            target = (ox + scan.number(), oy + scan.number())
            new, last_cubic = flatten_cubic(current, c1, c2, target, tol), c2
        elif upper == 'S':
            c1 = (2 * current[0] - previous_cubic[0], 2 * current[1] - previous_cubic[1]) if previous_cubic else current
            c2 = (ox + scan.number(), oy + scan.number())
            target = (ox + scan.number(), oy + scan.number())
            new, last_cubic = flatten_cubic(current, c1, c2, target, tol), c2
        elif upper == 'Q':
            c1 = (ox + scan.number(), oy + scan.number())
            target = (ox + scan.number(), oy + scan.number())
            new, last_quad = flatten_quadratic(current, c1, target, tol), c1
        elif upper == 'T':
            c1 = (2 * current[0] - previous_quad[0], 2 * current[1] - previous_quad[1]) if previous_quad else current
            target = (ox + scan.number(), oy + scan.number())
            new, last_quad = flatten_quadratic(current, c1, target, tol), c1
        else:  # A
            rx, ry, rotation = scan.number(), scan.number(), scan.number()
            large, sweep = scan.flag(), scan.flag()
            target = (ox + scan.number(), oy + scan.number())
            new = flatten_arc(current, rx, ry, rotation, large, sweep, target, tol)
        points.extend(new or [target])
        drawn = True
        current = target
    if points:
        subpaths.append((points, closed, drawn))
    return subpaths


# --- contours ---------------------------------------------------------------------------------
# Every contour that adds ink runs counter-clockwise on screen (negative shoelace sum in SVG's
# y-down coordinates). Arc sweep 0 follows that direction; an inner (hole) contour uses sweep 1.

def point(p):
    return fmt(p[0]) + ' ' + fmt(p[1])


def disc(centre, radius, hole=False):
    sweep = '1' if hole else '0'
    r = fmt(radius)
    left, right = (centre[0] - radius, centre[1]), (centre[0] + radius, centre[1])
    return f'M{point(right)}A{r} {r} 0 1 {sweep} {point(left)}A{r} {r} 0 1 {sweep} {point(right)}Z'


def capsule(p, q, radius):
    dx, dy = q[0] - p[0], q[1] - p[1]
    length = math.hypot(dx, dy)
    nx, ny = -dy / length * radius, dx / length * radius
    a, b = (p[0] + nx, p[1] + ny), (q[0] + nx, q[1] + ny)
    c, d = (q[0] - nx, q[1] - ny), (p[0] - nx, p[1] - ny)
    r = fmt(radius)
    return f'M{point(a)}L{point(b)}A{r} {r} 0 0 0 {point(c)}L{point(d)}A{r} {r} 0 0 0 {point(a)}Z'


def rounded_rect(x, y, w, h, radius, hole=False):
    """A rounded rectangle contour; the hole variant runs the other way round."""
    if radius < EPS:
        corners = [(x + w, y), (x, y), (x, y + h), (x + w, y + h)]
        if hole:
            corners = [(x, y), (x + w, y), (x + w, y + h), (x, y + h)]
        return 'M' + 'L'.join(point(c) for c in corners) + 'Z'
    r = fmt(radius)
    t = radius
    if not hole:
        parts = [f'M{point((x + w - t, y))}L{point((x + t, y))}A{r} {r} 0 0 0 {point((x, y + t))}',
                 f'L{point((x, y + h - t))}A{r} {r} 0 0 0 {point((x + t, y + h))}',
                 f'L{point((x + w - t, y + h))}A{r} {r} 0 0 0 {point((x + w, y + h - t))}',
                 f'L{point((x + w, y + t))}A{r} {r} 0 0 0 {point((x + w - t, y))}Z']
    else:
        parts = [f'M{point((x + t, y))}L{point((x + w - t, y))}A{r} {r} 0 0 1 {point((x + w, y + t))}',
                 f'L{point((x + w, y + h - t))}A{r} {r} 0 0 1 {point((x + w - t, y + h))}',
                 f'L{point((x + t, y + h))}A{r} {r} 0 0 1 {point((x, y + h - t))}',
                 f'L{point((x, y + t))}A{r} {r} 0 0 1 {point((x + t, y))}Z']
    return ''.join(parts)


def shoelace(points):
    return sum(points[i][0] * points[(i + 1) % len(points)][1] - points[(i + 1) % len(points)][0] * points[i][1]
               for i in range(len(points))) / 2


def polygon_contour(points):
    """A filled polygon, wound like the capsules."""
    if shoelace(points) > 0:
        points = points[::-1]
    return 'M' + 'L'.join(point(p) for p in points) + 'Z'


def stroke_contours(subpaths, radius):
    """Capsules and discs for flattened subpaths already in device space."""
    out = []
    for points, closed, drawn in subpaths:
        if not drawn:
            continue
        distinct = [points[0]]
        for p in points[1:]:
            if math.hypot(p[0] - distinct[-1][0], p[1] - distinct[-1][1]) > EPS:
                distinct.append(p)
        if len(distinct) == 1:
            out.append(disc(distinct[0], radius))
            continue
        chain = distinct + [distinct[0]] if closed and math.hypot(
            distinct[0][0] - distinct[-1][0], distinct[0][1] - distinct[-1][1]) > EPS else distinct
        out.extend(capsule(chain[i], chain[i + 1], radius) for i in range(len(chain) - 1))
    return out


# --- document walk ----------------------------------------------------------------------------

def local(tag):
    return tag[len(SVG_NS):] if tag.startswith(SVG_NS) else tag


def paint(value, what, name):
    value = (value or '').strip()
    if value.startswith('url(') or value in ('context-fill', 'context-stroke'):
        raise OutlineError(f'{name}: {what} paint {value!r} is not supported')
    return value


class Outliner:
    def __init__(self, name, tolerance):
        self.name, self.tolerance = name, tolerance
        self.stroke_parts, self.fill_parts = [], []

    def fail(self, reason):
        raise OutlineError(f'{self.name}: {reason}')

    def walk(self, node, style, matrix, top=False):
        tag = local(node.tag)
        if tag not in SHAPES and tag not in ('svg', 'g') or tag == 'svg' and not top:
            self.fail(f'unsupported element <{tag}>')
        for attribute in node.attrib:
            if attribute not in GEOMETRY[tag] | PRESENTATION:
                self.fail(f'unsupported attribute {attribute} on <{tag}>')
        for attribute in OPACITY & set(node.attrib):
            if number(node.get(attribute), f'{self.name}: {attribute}') != 1:
                self.fail(f'{attribute} is not supported')
        if node.get('fill-rule', 'nonzero').strip() != 'nonzero':
            self.fail('fill-rule other than nonzero is not supported')
        style = dict(style)
        for key in ('fill', 'stroke', 'stroke-width', 'stroke-linecap', 'stroke-linejoin'):
            if node.get(key) is not None:
                style[key] = node.get(key).strip()
        matrix = multiply(matrix, parse_transform(node.get('transform'), self.name))
        if tag in ('svg', 'g'):
            if node.text and node.text.strip():
                self.fail('text content is not supported')
            for child in node:
                self.walk(child, style, matrix)
            return
        if len(node) or (node.text and node.text.strip()):
            self.fail(f'<{tag}> has content')
        self.shape(tag, node, style, matrix)

    def length(self, node, key, default=None):
        value = node.get(key)
        if value is None:
            if default is None:
                self.fail(f'<{node.tag}> needs {key}')
            return default
        return number(value, f'{self.name}: {key}')

    def shape(self, tag, node, style, matrix):
        fill = paint(style.get('fill', 'black'), 'fill', self.name)
        stroke = paint(style.get('stroke', 'none'), 'stroke', self.name)
        width = number(style.get('stroke-width', '1'), f'{self.name}: stroke-width')
        scale = similarity(matrix)
        stroked = stroke not in ('none', '') and width > 0
        if stroked:
            if style.get('stroke-linecap', 'butt') != 'round' or style.get('stroke-linejoin', 'miter') != 'round':
                self.fail('only round caps and round joins can be outlined')
            if stroke != 'currentColor' and not re.fullmatch(r'#[0-9a-fA-F]{3,8}', stroke):
                self.fail(f'stroke paint {stroke!r} is not supported')
            if scale is None:
                self.fail('a stroke under a non-uniform scale or skew cannot be outlined exactly')
        filled = fill not in ('none', '')
        if not stroked and not filled:
            return
        radius = width * (scale or 1) / 2 if stroked else 0.0
        tol = self.tolerance / (scale or 1)
        exact = None
        if tag == 'circle':
            r = self.length(node, 'r')
            if r < 0 or scale is None:
                self.fail('circle needs a non-negative radius and a similarity transform')
            exact = ('circle', apply(matrix, (self.length(node, 'cx', 0.0), self.length(node, 'cy', 0.0))), r * scale)
        elif tag == 'rect':
            x, y = self.length(node, 'x', 0.0), self.length(node, 'y', 0.0)
            w, h = self.length(node, 'width'), self.length(node, 'height')
            rx, ry = node.get('rx'), node.get('ry')
            rx = number(rx, f'{self.name}: rx') if rx is not None else None
            ry = number(ry, f'{self.name}: ry') if ry is not None else None
            if rx is None:
                rx = ry if ry is not None else 0.0
            if ry is None:
                ry = rx
            rx, ry = min(max(rx, 0.0), w / 2), min(max(ry, 0.0), h / 2)
            if w <= 0 or h <= 0:
                return
            if abs(rx - ry) > EPS:
                self.fail('a rect with rx != ry cannot be outlined exactly')
            axis = scale is not None and abs(matrix[1]) < EPS and abs(matrix[2]) < EPS
            if axis:
                x0, y0 = apply(matrix, (x, y))
                x1, y1 = apply(matrix, (x + w, y + h))
                exact = ('rect', (min(x0, x1), min(y0, y1), abs(x1 - x0), abs(y1 - y0)), rx * scale)
            else:  # rotated: stroke its outline as a path
                d = rect_path(x, y, w, h, rx)
                subpaths = flatten_path(d, tol, self.name)
        elif tag == 'path':
            subpaths = flatten_path(node.get('d'), tol, self.name)
        elif tag == 'line':
            subpaths = [([(self.length(node, 'x1', 0.0), self.length(node, 'y1', 0.0)),
                          (self.length(node, 'x2', 0.0), self.length(node, 'y2', 0.0))], False, True)]
        elif tag in ('polyline', 'polygon'):
            values = [number(item, f'{self.name}: points') for item in re.split(r'[\s,]+', (node.get('points') or '').strip()) if item]
            if len(values) % 2 or len(values) < 2:
                self.fail('<' + tag + '> needs coordinate pairs')
            subpaths = [([(values[i], values[i + 1]) for i in range(0, len(values), 2)], tag == 'polygon', True)]
        else:  # ellipse
            cx, cy = self.length(node, 'cx', 0.0), self.length(node, 'cy', 0.0)
            rx, ry = self.length(node, 'rx'), self.length(node, 'ry')
            if rx <= 0 or ry <= 0:
                return
            d = f'M{cx + rx} {cy}A{rx} {ry} 0 1 0 {cx - rx} {cy}A{rx} {ry} 0 1 0 {cx + rx} {cy}Z'
            subpaths = flatten_path(d, tol, self.name)
        if exact:
            self.exact(exact, stroked, filled, radius)
            return
        subpaths = [([apply(matrix, p) for p in points], closed, drawn) for points, closed, drawn in subpaths]
        if stroked:
            self.stroke_parts.extend(stroke_contours(subpaths, radius))
        if filled:
            shapes = [s for s in subpaths if len(s[0]) >= 3]
            if len(shapes) > 1:
                self.fail('a filled path with several subpaths cannot be oriented safely')
            self.fill_parts.extend(polygon_contour(points) for points, _, _ in shapes)

    def exact(self, shape, stroked, filled, radius):
        kind, geometry, r = shape
        if kind == 'circle':
            centre = geometry
            if stroked:
                self.stroke_parts.append(disc(centre, r + radius))
                if r - radius > EPS:
                    self.stroke_parts.append(disc(centre, r - radius, hole=True))
            if filled and r > EPS:
                self.fill_parts.append(disc(centre, r))
            return
        x, y, w, h = geometry
        if stroked:
            self.stroke_parts.append(rounded_rect(x - radius, y - radius, w + 2 * radius, h + 2 * radius, r + radius))
            inner_w, inner_h = w - 2 * radius, h - 2 * radius
            if inner_w > EPS and inner_h > EPS:
                self.stroke_parts.append(rounded_rect(x + radius, y + radius, inner_w, inner_h, max(r - radius, 0.0), hole=True))
        if filled:
            self.fill_parts.append(rounded_rect(x, y, w, h, r))


def rect_path(x, y, w, h, r):
    if r < EPS:
        return f'M{x} {y}H{x + w}V{y + h}H{x}Z'
    return (f'M{x + r} {y}H{x + w - r}A{r} {r} 0 0 1 {x + w} {y + r}V{y + h - r}A{r} {r} 0 0 1 {x + w - r} {y + h}'
            f'H{x + r}A{r} {r} 0 0 1 {x} {y + h - r}V{y + r}A{r} {r} 0 0 1 {x + r} {y}Z')


def outline_svg(data, name, source=None, tolerance=TOLERANCE):
    """Return the fill-only twin of a stroke glyph as bytes. `name` is used in every error message."""
    try:
        root = ET.fromstring(data)
    except ET.ParseError as error:
        raise OutlineError(f'{name}: not valid SVG ({error})') from None
    if local(root.tag) != 'svg':
        raise OutlineError(f'{name}: not an <svg> document')
    view_box = root.get('viewBox')
    if not view_box:
        raise OutlineError(f'{name}: the outline keeps the viewBox, so the source needs one')
    outliner = Outliner(name, tolerance)
    outliner.walk(root, {}, IDENTITY, top=True)
    if not outliner.stroke_parts and not outliner.fill_parts:
        raise OutlineError(f'{name}: nothing to draw')
    attributes = ' '.join(f'{key}="{root.get(key)}"' for key in ('width', 'height') if root.get(key))
    paths = []
    if outliner.stroke_parts:
        paths.append('  <path d="' + ''.join(outliner.stroke_parts) + '"/>')
    if outliner.fill_parts:
        paths.append('  <path d="' + ''.join(outliner.fill_parts) + '"/>')
    label = (source or name).replace('--', '-')
    text = (f'<svg xmlns="http://www.w3.org/2000/svg" {attributes + " " if attributes else ""}viewBox="{view_box}" '
            f'fill="{INK}">\n  <!-- Fill-only outline of {label} for -symbolic names (symbolic_outline.py); '
            f'the stroke glyph is the source of truth. -->\n' + '\n'.join(paths) + '\n</svg>\n')
    return text.encode()


def main(argv):
    if len(argv) != 3:
        print('usage: symbolic_outline.py SOURCE.svg OUTPUT.svg', file=sys.stderr)
        return 2
    with open(argv[1], 'rb') as handle:
        data = handle.read()
    with open(argv[2], 'wb') as handle:
        handle.write(outline_svg(data, argv[1]))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
