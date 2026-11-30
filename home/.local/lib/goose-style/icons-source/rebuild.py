#!/usr/bin/env python3
"""Verify pinned SVGs, then rebuild shared resolvers and the GoOSe-Lucide theme."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import urllib.request
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / 'icons-source'
APP_MANIFEST = SOURCE / 'app-icons.json'
THEME = ROOT.parent.parent / 'share/icons/GoOSe-Lucide'
COMMIT = 'f53e5bfff0f909f3f451933538744330650d3ce0'
TAG = '1.48.0'
BASE = f'https://raw.githubusercontent.com/lucide-icons/lucide/{COMMIT}/'
SYMBOLIC = 'scalable/symbolic'  # fill-only twins; deliberately absent from index.theme
# GTK 3 and GTK 4 treat a file as symbolic when its name ends in one of these, so all of them need the outline.
SYMBOLIC_SUFFIXES = ('-symbolic', '-symbolic-rtl', '-symbolic-ltr')
CONTEXTS = ('actions', 'apps', 'categories', 'devices', 'emblems', 'mimetypes', 'places', 'status')


def load_outliner():
    # Loaded by path: `python3 -I` leaves the script directory off sys.path.
    spec = importlib.util.spec_from_file_location('symbolic_outline', SOURCE / 'symbolic_outline.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


JS_RESOLVER = r'''.pragma library
// Generated from lucide-map.json by icons-source/rebuild.py. Lucide 1.48.0.
var canonical = @CANONICAL@;
var aliases = @ALIASES@;
var apps = @APPS@;
var categories = @CATEGORIES@;
var genericAliases = @GENERIC@;
var categoryOrder = @ORDER@;
var appPatterns = @PATTERNS@;

function normalise(value) {
    var text = String(value || "").trim();
    try { text = decodeURIComponent(text); } catch (_) { }
    text = text.replace(/^lucide:/i, "").replace(/\\/g, "/");
    text = text.substring(text.lastIndexOf("/") + 1);
    return text.replace(/\.(svg|png|xpm|jpg|jpeg|webp|ico|desktop)$/i, "").toLowerCase();
}

function keys(value) {
    var key = normalise(value);
    return key.endsWith("-symbolic") ? [key, key.slice(0, -9)] : [key];
}

function own(table, key) { return Object.prototype.hasOwnProperty.call(table, key); }

function patternApp(key) {
    for (var i = 0; i < appPatterns.length; i++)
        if (new RegExp(appPatterns[i].pattern).test(key)) return appPatterns[i].canonical;
    return "";
}

// Explicit canonical names win. Generic theme aliases defer to a specific
// app identity and category, so application-x-executable cannot hide Firefox.
function resolve(identifier, appId, appCategories, fallback) {
    var pending = "";
    var identifiers = String(identifier || "").split(",");
    for (var n = 0; n < identifiers.length; n++) {
        var candidates = keys(identifiers[n]);
        for (var i = 0; i < candidates.length; i++) {
            var key = candidates[i];
            if (own(canonical, key)) return key;
            if (own(aliases, key)) {
                if (!own(genericAliases, key)) return aliases[key];
                if (!pending) pending = aliases[key];
            }
            if (!own(genericAliases, key) && own(apps, key) && apps[key] !== "app-window")
                return apps[key];
            var patterned = patternApp(key);
            if (patterned) return patterned;
        }
    }
    var appKeys = keys(appId);
    for (var j = 0; j < appKeys.length; j++) {
        var appKey = appKeys[j];
        var candidate = own(apps, appKey) ? apps[appKey] :
                        (patternApp(appKey) || (!own(genericAliases, appKey) && own(aliases, appKey) ? aliases[appKey] : ""));
        if (candidate && candidate !== "app-window") return candidate;
        if (!pending && candidate) pending = candidate;
    }
    var entries = typeof appCategories === "string" ? appCategories.split(/[;,]/) : (appCategories || []);
    var categorySet = {};
    for (var c = 0; c < entries.length; c++) categorySet[String(entries[c]).toLowerCase()] = true;
    for (var p = 0; p < categoryOrder.length; p++) {
        var category = categoryOrder[p];
        if (own(categorySet, category) && categories[category] !== "app-window") return categories[category];
    }
    if (pending && pending !== "app-window") return pending;
    var fallbackKeys = keys(fallback || "app-window");
    for (var f = 0; f < fallbackKeys.length; f++) {
        var fallbackKey = fallbackKeys[f];
        if (own(canonical, fallbackKey)) return fallbackKey;
        if (own(aliases, fallbackKey)) return aliases[fallbackKey];
    }
    return "app-window";
}
'''

PY_RESOLVER = r'''"""Generated Lucide resolver; edit lucide-map.json and rebuild instead."""
from pathlib import Path
import re
from urllib.parse import unquote

CANONICAL = frozenset(@CANONICAL@)
ALIASES = @ALIASES@
APPS = @APPS@
CATEGORIES = @CATEGORIES@
GENERIC_ALIASES = frozenset(@GENERIC@)
CATEGORY_ORDER = @ORDER@
APP_PATTERNS = @PATTERNS@
THEME = Path(__file__).resolve().parent.parent.parent / 'share/icons/GoOSe-Lucide'


def _normalise(value):
    text = unquote(str(value or '')).strip()
    text = re.sub(r'^lucide:', '', text, flags=re.I).replace('\\', '/')
    return re.sub(r'\.(?:svg|png|xpm|jpg|jpeg|webp|ico|desktop)$', '', text.rsplit('/', 1)[-1], flags=re.I).lower()


def _keys(value):
    key = _normalise(value)
    return (key, key[:-9]) if key.endswith('-symbolic') else (key,)


def _pattern_app(key):
    return next((rule['canonical'] for rule in APP_PATTERNS if re.search(rule['pattern'], key)), '')


def resolve(identifier='', app_id='', categories=(), fallback='app-window'):
    """Return a canonical Lucide name; generic aliases defer to app/category."""
    pending = ''
    for item in str(identifier or '').split(','):
        for key in _keys(item):
            if key in CANONICAL:
                return key
            if key in ALIASES:
                if key not in GENERIC_ALIASES:
                    return ALIASES[key]
                pending = pending or ALIASES[key]
            if key not in GENERIC_ALIASES and APPS.get(key, 'app-window') != 'app-window':
                return APPS[key]
            patterned = _pattern_app(key)
            if patterned:
                return patterned
    for key in _keys(app_id):
        candidate = APPS.get(key) or _pattern_app(key) or (ALIASES.get(key, '') if key not in GENERIC_ALIASES else '')
        if candidate and candidate != 'app-window':
            return candidate
        pending = pending or candidate
    entries = re.split(r'[;,]', categories) if isinstance(categories, str) else (categories or ())
    values = {str(value).lower() for value in entries}
    for category in CATEGORY_ORDER:
        if category in values and CATEGORIES[category] != 'app-window':
            return CATEGORIES[category]
    if pending and pending != 'app-window':
        return pending
    for key in _keys(fallback or 'app-window'):
        if key in CANONICAL:
            return key
        if key in ALIASES:
            return ALIASES[key]
    return 'app-window'


def path(name_or_alias):
    """Return an absolute generated-theme SVG path, always in this theme."""
    return str(THEME / 'scalable/apps' / (resolve(name_or_alias) + '.svg'))
'''


def serialise(value):
    return json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(',', ':'))


def fetch(path):
    upstream = 'LICENSE' if path.endswith('/LICENSE') else 'icons/' + Path(path).name
    with urllib.request.urlopen(BASE + upstream, timeout=30) as response:
        return path, response.read()


def validate_svg(name, data):
    node = ET.fromstring(data)
    if (node.tag != '{http://www.w3.org/2000/svg}svg' or node.get('viewBox') != '0 0 24 24'
            or node.get('stroke') != 'currentColor' or node.get('stroke-width') != '2'):
        raise ValueError(f'Unexpected upstream geometry/stroke: {name}')
    allowed = {'svg', 'path', 'circle', 'ellipse', 'rect', 'line', 'polyline', 'polygon'}
    for child in node.iter():
        if child.tag.rsplit('}', 1)[-1] not in allowed:
            raise ValueError(f'Unexpected SVG element: {name}')
        if any(key.lower().startswith('on') or 'href' in key.lower() for key in child.attrib):
            raise ValueError(f'Unexpected SVG reference: {name}')


def outputs(manifest, mapping, app_icons, source_data, theme=THEME):
    names = manifest['names'] + list(app_icons['icons'])
    aliases = {key.lower(): value for key, value in (mapping['aliases'] | app_icons['aliases']).items()}
    apps = mapping['apps'] | app_icons['apps']
    generic = sorted(set(key.lower() for key in mapping['generic_aliases']))
    values = {'CANONICAL': {name: True for name in names}, 'ALIASES': aliases,
              'APPS': apps, 'CATEGORIES': mapping['categories'],
              'GENERIC': {key: True for key in generic}, 'ORDER': mapping['category_order']}
    values['PATTERNS'] = mapping.get('app_patterns', [])
    js = JS_RESOLVER
    for key, value in values.items():
        js = js.replace('@' + key + '@', serialise(value))
    py_values = dict(values, CANONICAL=names, GENERIC=generic)
    py = PY_RESOLVER
    for key, value in py_values.items():
        py = py.replace('@' + key + '@', repr(value))
    icons = {name: ' '.join(source_data['icons/lucide/' + name + '.svg'].decode().split())
             for name in manifest['names']}
    icons.update({name: ' '.join(source_data[spec['path']].decode().split())
                  for name, spec in app_icons['icons'].items()})
    data_js = '''.pragma library
.import "LucideIcons.js" as Lucide
// Generated from pinned Lucide and Arcticons SVGs and GoOSe's own mark (icons/goose); see
// icons/lucide/LICENSE and icons/arcticons/NOTICE.md.
var icons = %s;
var sourceCache = {};

// stroke is optional. Without it (or with 2) the pinned 2-unit stroke and the
// cached URL are unchanged; new UI passes Theme.iconStroke (1.75). Widths are
// scaled proportionally, so the thicker dots in Arcticons marks stay balanced.
function source(name, color, stroke) {
    var canonical = Lucide.resolve(name, "", [], "app-window");
    var ink = String(color || "#EEEAE4");
    var width = Number(stroke);
    width = isFinite(width) && width > 0 ? Math.round(width * 100) / 100 : 2;
    var key = canonical + ":" + ink + (width === 2 ? "" : ":" + width);
    if (!Object.prototype.hasOwnProperty.call(sourceCache, key)) {
        var svg = icons[canonical].replace(/currentColor/g, ink);
        if (width !== 2)
            svg = svg.replace(/stroke-width="([0-9.]+)"/g, function (match, value) {
                return 'stroke-width="' + Math.round(Number(value) * width * 50) / 100 + '"';
            });
        sourceCache[key] = "data:image/svg+xml," + encodeURIComponent(svg);
    }
    return sourceCache[key];
}
''' % serialise(icons)
    files = {ROOT / 'LucideIcons.js': js.encode(), ROOT / 'lucide.py': py.encode(),
             ROOT / 'GooseIconData.js': data_js.encode()}
    for name in manifest['names']:
        files[theme / 'scalable/apps' / (name + '.svg')] = source_data['icons/lucide/' + name + '.svg'].replace(b'currentColor', b'#EEEAE4')
    for name, spec in app_icons['icons'].items():
        files[theme / 'scalable/apps' / (name + '.svg')] = source_data[spec['path']].replace(b'currentColor', b'#EEEAE4')
    # GTK 3 paints any *-symbolic.svg with `fill: <fg> !important` and no stroke handling, so every
    # -symbolic name points at a fill-only outline of the stroke glyph instead of the stroke file.
    outline = load_outliner().outline_svg
    sources = {name: ('icons/lucide/' + name + '.svg') for name in manifest['names']}
    sources.update({name: spec['path'] for name, spec in app_icons['icons'].items()})
    for name in names:
        files[theme / SYMBOLIC / (name + '.svg')] = outline(source_data[sources[name]], name, sources[name])
    files[theme / 'LICENSE'] = source_data['icons/lucide/LICENSE']
    files[theme / 'NOTICE-Arcticons.md'] = source_data[app_icons['notice']['path']]
    directories = ['scalable/' + context for context in CONTEXTS]
    index = '[Icon Theme]\nName=GoOSe-Lucide\nComment=Lucide 1.48.0 outlines with attributed Arcticons icons and the GoOSe mark\nInherits=\nDirectories=' + ','.join(directories) + '\n\n'
    context_names = {'actions': 'Actions', 'apps': 'Applications', 'categories': 'Categories',
                     'devices': 'Devices', 'emblems': 'Emblems', 'mimetypes': 'MimeTypes',
                     'places': 'Places', 'status': 'Status'}
    for context in CONTEXTS:
        index += f'[scalable/{context}]\nSize=24\nType=Scalable\nMinSize=16\nMaxSize=512\nContext={context_names[context]}\n\n'
    files[theme / 'index.theme'] = index.encode()
    links = {}
    all_names = mapping['aliases'] | app_icons['aliases']
    for key, value in apps.items():
        if re.fullmatch(r'[A-Za-z0-9_.+-]+', key):
            all_names.setdefault(key, value)
    for name in names:
        all_names[name] = name
    for name, canonical in sorted(all_names.items()):
        if not re.fullmatch(r'[A-Za-z0-9_.+-]+', name):
            continue
        context = mapping['contexts'].get(name, 'apps')
        if context not in CONTEXTS:
            context = 'apps'
        regular = f'../apps/{canonical}.svg' if context != 'apps' else canonical + '.svg'
        symbolic = f'../symbolic/{canonical}.svg'
        if name.endswith(SYMBOLIC_SUFFIXES):
            links[theme / 'scalable' / context / (name + '.svg')] = symbolic
            continue
        if name not in names:
            links[theme / 'scalable' / context / (name + '.svg')] = regular
        links[theme / 'scalable' / context / (name + '-symbolic.svg')] = symbolic
    return files, links


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fetch', action='store_true', help='Fetch exact upstream SVG/license bytes before verification')
    parser.add_argument('--check', action='store_true', help='Verify all generated output without changing any file')
    parser.add_argument('--shared-only', action='store_true', help='Build shared outputs and canonical SVGs before the broad theme alias tree')
    parser.add_argument('--theme', type=Path, default=THEME, help='Icon theme output directory (default: %(default)s)')
    args = parser.parse_args()
    if args.fetch and args.check:
        parser.error('--fetch and --check cannot be combined')
    manifest = json.loads((SOURCE / 'manifest.json').read_text())
    mapping = json.loads((ROOT / 'lucide-map.json').read_text())
    app_icons = json.loads(APP_MANIFEST.read_text())
    names = manifest.get('names', [])
    expected = {'icons/lucide/' + name + '.svg' for name in names} | {'icons/lucide/LICENSE'}
    if (manifest.get('commit') != COMMIT or manifest.get('tag') != TAG or manifest.get('icon_count') != len(names)
            or len(set(names)) != len(names) or any(not re.fullmatch(r'[a-z0-9-]+', name) for name in names)
            or set(manifest.get('sha256', {})) != expected or mapping.get('canonical') != names
            or mapping.get('commit') != COMMIT or mapping.get('tag') != TAG):
        raise ValueError('Manifest/map do not match the pinned recipe')
    if (set(app_icons) != {'schema_version', 'icons', 'notice', 'aliases', 'apps'}
            or app_icons['schema_version'] != 1 or not isinstance(app_icons['icons'], dict)
            or not app_icons['icons'] or set(app_icons['icons']) & set(names)
            or any(not re.fullmatch(r'[a-z0-9-]+', name) for name in app_icons['icons'])
            or not isinstance(app_icons['aliases'], dict) or not isinstance(app_icons['apps'], dict)
            or any(not re.fullmatch(r'[A-Za-z0-9_.+-]+', key) or value not in app_icons['icons']
                   for table in (app_icons['aliases'], app_icons['apps']) for key, value in table.items())):
        raise ValueError('Invalid app icon manifest')
    app_sources = {}
    # Adapted Arcticons outlines keep their CC BY-SA attribution; icons/goose holds GoOSe's own
    # marks, drawn for GoOSe with no third-party source.
    licenses = {'arcticons': 'CC-BY-SA-4.0', 'goose': 'LicenseRef-GoOSe'}
    for spec in app_icons['icons'].values():
        family = re.fullmatch(r'icons/(arcticons|goose)/[a-z0-9-]+\.svg',
                              str(spec.get('path', '')) if isinstance(spec, dict) else '')
        if (set(spec) != {'path', 'sha256', 'license'} or not family
                or not re.fullmatch(r'[0-9a-f]{64}', spec['sha256'])
                or spec['license'] != licenses[family.group(1)]):
            raise ValueError('Invalid app icon source')
        app_sources[spec['path']] = spec['sha256']
    notice = app_icons['notice']
    if (set(notice) != {'path', 'sha256'} or notice['path'] != 'icons/arcticons/NOTICE.md'
            or not re.fullmatch(r'[0-9a-f]{64}', notice['sha256'])):
        raise ValueError('Invalid app icon notice')
    app_sources[notice['path']] = notice['sha256']
    targets = set(mapping['aliases'].values()) | set(mapping['apps'].values()) | set(mapping['categories'].values())
    if not targets <= set(names):
        raise ValueError('Map refers to icons outside the pinned manifest')
    if args.fetch:
        with ThreadPoolExecutor(max_workers=6) as pool:
            source_data = dict(pool.map(fetch, sorted(expected)))
    else:
        source_data = {name: (ROOT / name).read_bytes() for name in expected}
    source_data.update({name: (ROOT / name).read_bytes() for name in app_sources})
    for name, data in source_data.items():
        digest = manifest['sha256'].get(name, app_sources.get(name))
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f'SHA-256 mismatch: {name}; refusing all output writes')
        if name.endswith('.svg'):
            validate_svg(name, data)
            if name in app_sources:
                node = ET.fromstring(data)
                if (node.get('fill') != 'none' or node.get('stroke-linecap') != 'round'
                        or node.get('stroke-linejoin') != 'round'):
                    raise ValueError(f'App icon is not a rounded outline: {name}')
    files, links = outputs(manifest, mapping, app_icons, source_data, args.theme)
    if args.shared_only:
        links = {}
    if args.check:
        for path, data in files.items():
            if path.read_bytes() != data:
                raise ValueError(f'Generated file differs: {path}')
        for path, target in links.items():
            if not path.is_symlink() or os.readlink(path) != target or not path.is_file():
                raise ValueError(f'Generated alias differs: {path}')
    else:
        if args.fetch:
            files.update({ROOT / name: data for name, data in source_data.items()})
        for path, data in files.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.exists() and not path.is_symlink() and path.read_bytes() == data:
                continue
            temporary = path.with_name(path.name + '.tmp')
            temporary.write_bytes(data)
            temporary.replace(path)
        for path, target in links.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.is_symlink() and os.readlink(path) == target:
                continue
            temporary = path.with_name(path.name + '.tmp')
            temporary.symlink_to(target)
            temporary.replace(path)
    print(f'{"Checked" if args.check else "Built"} {len(names) + len(app_icons["icons"])} canonical icons, {len(links)} theme aliases, shared QML data and JS/Python resolvers.')


if __name__ == '__main__':
    main()
