#!/usr/bin/python3
"""Install the wallpaper into the goose-desktop repo's home/ mirror (or, with --live, into $HOME).

    python3 backgrounds/install.py [--only qml,picker,native,share] [--build] [--dry-run] [--force] [--prune]
    python3 backgrounds/install.py --live ...      escape hatch: write $HOME directly (no goose-deploy)

The flow: edit backgrounds/ -> build the plugins (native/build.sh, gif_native/build.sh, or --build)
-> install.py (writes ~/src/goose-desktop/home) -> commit -> `goose-deploy deploy --apply` ->
restart the wallpaper (`desktop-background-start --replace`). goose-deploy then owns every
installed file like any other desktop file.

Components:
  qml     ~/.config/xhr1s-backgrounds/qml      the wallpaper: shell.qml and every QML, JS and
                                               shader file it reaches (imports, type names,
                                               quoted file names), nothing for development
  picker  ~/.config/xhr1s-backgrounds/picker   the picker, found the same way from its shell.qml
  native  ~/.config/xhr1s-backgrounds/native   Goose/Ascii and Goose/Gif (qmldir + plugin)
  share   ~/.local/share/xhr1s-backgrounds     backgroundctl, the runtime and cursor helpers, posters
GooseStyle.js is installed as a link to the live kit (~/.local/lib/goose-style/GooseStyle.js).
The launch scripts (~/.local/bin/desktop-background*) live in the mirror itself and the user's
wallpaper choices (config.json) are never written.

Every write is atomic (a temporary file renamed over the target) and only happens when the
content differs. That matters for the plugins: a running wallpaper maps them, and rewriting a
mapped .so in place (cp, shutil.copy) drops its relocated pages, so its next call into the
plugin jumps to a link-time address and it segfaults. A rename leaves it the old inode. A target
below a linked directory (the mirror's picker/style links to the live kit) or where a directory
stands is refused, also with --force: such a write would land outside the root.

In the mirror, a file with uncommitted changes that this install didn't produce (an edit made
in home/ instead of backgrounds/) is not overwritten without --force; what install.py last
wrote is remembered in .git/backgrounds-install.json for that check. Files in the component
directories that no longer belong are listed as stale; --prune removes them (mirror only).
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

SOURCE = Path(__file__).resolve().parent                 # backgrounds/
REPO = SOURCE.parent                                       # the goose-desktop checkout
MIRROR = REPO / 'home'
LIVE_HOME = Path.home()
KIT_STYLE = Path('/home/xhr1s/.local/lib/goose-style/GooseStyle.js')   # live path, as the mirror links it
CONFIG_DIR = Path('.config/xhr1s-backgrounds')
SHARE_DIR = Path('.local/share/xhr1s-backgrounds')
COMPONENTS = ('qml', 'picker', 'native', 'share')
LINKED = {'GooseStyle.js': KIT_STYLE}
FILE_REFERENCE = re.compile(r"""["']([\w./-]+\.(?:qml|js|mjs|qsb|png|svg|json))["']""")
IMPORT = re.compile(r"""^\s*\.?import\s+["']([\w./-]+)["']""", re.M)
TYPE_USE = re.compile(r"""(?<![\w.])([A-Z]\w*)\s*(?:\{|\.)|\bproperty\s+([A-Z]\w*)\s""")
RUNTIME_SUFFIXES = ('.qml', '.js', '.mjs', '.qsb', '.png', '.svg', '.json')


class Plan:
    """What to install: {target path relative to the root: (kind, source)} with kind 'file'
    (copy `source`) or 'link' (a symlink whose target text is `source`)."""

    def __init__(self):
        self.entries = {}
        self.owned_dirs = []

    def file(self, target, source):
        self.entries[Path(target)] = ('file', Path(source))

    def link(self, target, destination):
        self.entries[Path(target)] = ('link', str(destination))


def first_link(directory, name):
    """The first symlink on the way from `directory` to `name` (as a relative name), or None."""
    parts = Path(name).parts
    for depth in range(1, len(parts) + 1):
        candidate = Path(*parts[:depth])
        if (directory / candidate).is_symlink():
            return str(candidate)
    return None


def reachable(directory, entry='shell.qml'):
    """{name: ('file', path) | ('link', target)} for what `entry` in `directory` needs at run
    time: imports (JS files and directories such as "style"), QML types named after files in
    the directory, and quoted file names (Loader sources, shaders), followed recursively. A name
    reached through a symlink in the directory installs that symlink as it is (the kit links,
    shaders -> ../qml/shaders), and a linked QML or JS file's own references are followed beside
    the link, where QML resolves them; GooseStyle.js always links to the live kit."""
    directory = Path(directory)
    found, queue, scanned = {}, [entry], set()
    while queue:
        name = os.path.normpath(queue.pop())
        if name in ('.', '') or name.startswith(('/', '..')):
            continue
        link = first_link(directory, name)
        if link in LINKED or name in LINKED:
            key = link if link in LINKED else name
            found.setdefault(key, ('link', str(LINKED[key])))
            continue
        path = directory / name
        if link is not None:
            found.setdefault(link, ('link', os.readlink(directory / link)))
            # A linked QML or JS file resolves its own imports beside the link: follow them.
            if link != name or not path.is_file():
                continue
        elif path.is_dir():
            queue += [str(Path(name) / child.relative_to(path)) for child in sorted(path.rglob('*'))
                      if child.is_file() and (child.suffix in RUNTIME_SUFFIXES or child.name == 'qmldir')]
            continue
        elif not path.is_file():
            continue
        else:
            found.setdefault(name, ('file', path))
        if path.suffix not in ('.qml', '.js', '.mjs') or name in scanned:
            continue
        scanned.add(name)
        text = path.read_text()
        base = Path(name).parent
        names = FILE_REFERENCE.findall(text) + IMPORT.findall(text)
        for groups in TYPE_USE.findall(text):
            names += [type_name + '.qml' for type_name in groups if type_name]
        queue += [str(base / ref) for ref in names]
    return dict(sorted(found.items()))


def plan_for(components):
    plan = Plan()
    for component in ('qml', 'picker'):
        if component not in components:
            continue
        root = CONFIG_DIR / component
        plan.owned_dirs.append(root)
        for name, (kind, source) in reachable(SOURCE / component).items():
            if kind == 'link':
                plan.link(root / name, source)
            else:
                plan.file(root / name, source)
    if 'native' in components:
        plan.owned_dirs.append(CONFIG_DIR / 'native')
        for module, source in (('Ascii', SOURCE / 'native/Goose/Ascii'), ('Gif', SOURCE / 'gif_native/Goose/Gif')):
            for name in ('qmldir', f'libgoose{module.lower()}plugin.so'):
                plan.file(CONFIG_DIR / 'native/Goose' / module / name, source / name)
    if 'share' in components:
        for name in ('backgroundctl.py', 'background_runtime.py', 'cursor_runtime.py'):
            plan.file(SHARE_DIR / name, SOURCE / name)
        for name in ('dark-aurora.svg', 'goose-ember.svg'):
            plan.file(SHARE_DIR / name, SOURCE / 'assets' / name)
    return plan


def current(path):
    """('link', target) | ('file', bytes, mode) | None for a path on disk."""
    if path.is_symlink():
        return ('link', os.readlink(path))
    if path.is_file():
        return ('file', path.read_bytes(), path.stat().st_mode & 0o777)
    return None


def wanted(kind, source):
    if kind == 'link':
        return ('link', source)
    return ('file', source.read_bytes(), 0o755 if source.stat().st_mode & 0o111 else 0o644)


def unsafe(root, target):
    """Why `target` (relative to `root`) must not be written or removed, or None. Every
    directory between the root and the target must be a real one: a linked directory (the
    mirror's picker/style is a link to the live kit) would carry the write out of the root."""
    path = root
    for part in target.parent.parts:
        path = path / part
        if path.is_symlink():
            return f'{path.relative_to(root)} is a link, so this would write outside {root}'
    if (root / target).is_dir() and not (root / target).is_symlink():
        return 'a directory is in the way'
    return None


def write_atomically(target, state):
    """Rename a fully written temporary file (or link) over `target`; never write into it.
    Callers check unsafe() first."""
    target.parent.mkdir(parents=True, exist_ok=True)
    if state[0] == 'link':
        temporary = target.with_name(f'.{target.name}.install-{os.getpid()}')
        if temporary.is_symlink() or temporary.exists():
            temporary.unlink()
        os.symlink(state[1], temporary)
        try:
            os.replace(temporary, target)
        except BaseException:
            temporary.unlink(missing_ok=True)
            raise
        return
    descriptor, temporary = tempfile.mkstemp(dir=target.parent, prefix=f'.{target.name}.install-')
    try:
        with os.fdopen(descriptor, 'wb') as stream:
            stream.write(state[1])
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, state[2])
        os.replace(temporary, target)
    except BaseException:
        if os.path.exists(temporary):
            os.unlink(temporary)
        raise


def git(*args):
    result = subprocess.run(['git', '-C', str(REPO), *args], capture_output=True, timeout=20)
    return result.returncode, result.stdout


def blob(state):
    """The bytes git stores for a state: a file's content, or a link's target."""
    return state[1].encode() if state[0] == 'link' else state[1]


def digest(state):
    return hashlib.sha256(state[0].encode() + b'\0' + blob(state)).hexdigest()


class Record:
    """What install.py last wrote into the mirror ({path: digest}), kept in the repo's git
    directory: tool state, never part of the tree."""

    def __init__(self):
        code, out = git('rev-parse', '--absolute-git-dir')
        self.path = Path(out.decode().strip()) / 'backgrounds-install.json' if code == 0 else None
        try:
            self.digests = json.loads(self.path.read_text()) if self.path else {}
        except (OSError, ValueError):
            self.digests = {}

    def save(self):
        if self.path:
            temporary = self.path.with_name(self.path.name + '.tmp')
            temporary.write_text(json.dumps(self.digests, indent=1, sort_keys=True) + '\n')
            os.replace(temporary, self.path)


def hand_edited(record, target, state_now):
    """Does mirror path `target` hold uncommitted content that install.py did not write? Content
    equal to HEAD's (unchanged) or to this tool's last write is fine to replace."""
    if state_now is None:
        return False
    if record.digests.get(str(target)) == digest(state_now):
        return False
    code, head = git('show', f'HEAD:{(MIRROR / target).relative_to(REPO).as_posix()}')
    if code == 0 and head == blob(state_now):
        code, entry = git('ls-files', '-s', '--', (MIRROR / target).relative_to(REPO).as_posix())
        is_link = entry.startswith(b'120000')
        return is_link != (state_now[0] == 'link')
    return True


def stale(root, plan):
    """Files under the plan's component directories that the plan does not install."""
    found = []
    for directory in plan.owned_dirs:
        base = root / directory
        if not base.is_dir():
            continue
        for path in sorted(base.rglob('*')):
            relative = path.relative_to(root)
            if (path.is_file() or path.is_symlink()) and relative not in plan.entries \
                    and '__pycache__' not in path.parts and not path.name.startswith('.'):
                found.append(relative)
    return found


def build_plugins():
    for script in (SOURCE / 'native/build.sh', SOURCE / 'gif_native/build.sh'):
        subprocess.run(['bash', str(script)], check=True)


def install(root, components, dry_run=False, force=False, prune=False, out=print):
    """Apply the plan under `root`. Returns (written, refused, stale) path lists."""
    plan = plan_for(components)
    record = Record() if root == MIRROR else None
    written, refused = [], []
    for target, (kind, source) in sorted(plan.entries.items()):
        if kind == 'file' and not source.is_file():
            raise SystemExit(f'missing source {source} (build the plugins first: --build)')
        path = root / target
        state_new, state_now = wanted(kind, source), current(path)
        if state_now == state_new:
            if record is not None:
                record.digests[str(target)] = digest(state_new)
            continue
        problem = unsafe(root, target)
        if problem:                                # even with --force
            refused.append(target)
            out(f'refuse {target}  ({problem})')
            continue
        if record is not None and not force and hand_edited(record, target, state_now):
            refused.append(target)
            out(f'keep   {target}  (uncommitted edit made in home/; edit backgrounds/ instead, or --force)')
            continue
        out(('would write  ' if dry_run else 'write  ') + str(target))
        if not dry_run:
            write_atomically(path, state_new)
            if record is not None:
                record.digests[str(target)] = digest(state_new)
        written.append(target)
    if record is not None and not dry_run:
        record.save()
    leftovers = stale(root, plan)
    for target in leftovers:
        if prune and root == MIRROR and not dry_run and not unsafe(root, target):
            (root / target).unlink()
            out(f'remove {target}  (no longer installed)')
        else:
            out(f'stale  {target}  (no longer installed{"; --prune removes it" if root == MIRROR else ""})')
    return written, refused, leftovers


def live_extras(dry_run, out=print):
    """--live only: first-install defaults the mirror never carries (the runtime venv and an
    initial selection). Existing ones are left alone."""
    config = LIVE_HOME / CONFIG_DIR / 'config.json'
    if not config.exists():
        out(('would create ' if dry_run else 'create ') + str(config))
        if not dry_run:
            config.parent.mkdir(parents=True, exist_ok=True)
            poster = LIVE_HOME / SHARE_DIR / 'dark-aurora.svg'
            config.write_text('{\n  "version": 1,\n  "name": "Aurora",\n  "poster": "%s",\n  "animation": "",\n'
                              '  "mode": "empty"\n}\n' % poster)
            config.chmod(0o600)
    venv = LIVE_HOME / SHARE_DIR / 'runtime-venv/bin/python'
    if not venv.exists():
        out(f'note   {venv} is missing: the importer needs it (python3 -m venv with Pillow); not created here')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--live', action='store_true', help='write $HOME directly instead of the repo mirror')
    parser.add_argument('--target', help='another root to install into (tests, inspection)')
    parser.add_argument('--only', default=','.join(COMPONENTS), help='comma-separated: ' + ', '.join(COMPONENTS))
    parser.add_argument('--build', action='store_true', help='run native/build.sh and gif_native/build.sh first')
    parser.add_argument('--dry-run', action='store_true')
    parser.add_argument('--force', action='store_true', help='overwrite uncommitted edits made in the mirror')
    parser.add_argument('--prune', action='store_true', help='remove stale files from the mirror')
    args = parser.parse_args(argv)
    components = [c for c in args.only.split(',') if c]
    unknown = sorted(set(components) - set(COMPONENTS))
    if unknown:
        parser.error('unknown component: ' + ', '.join(unknown))
    if args.live and args.target:
        parser.error('--live and --target are exclusive')
    root = LIVE_HOME if args.live else Path(args.target).resolve() if args.target else MIRROR
    if root == MIRROR and not (REPO / 'deploy.py').is_file():
        raise SystemExit(f'{REPO} is not the goose-desktop repo (no deploy.py); use --target or --live')
    if args.build and args.dry_run:
        print('would build  native/build.sh, gif_native/build.sh (a dry run builds nothing; the plan below '
              'uses the libraries built now)')
    elif args.build:
        build_plugins()
    written, refused, _ = install(root, components, args.dry_run, args.force, args.prune)
    if args.live:
        live_extras(args.dry_run)
    print(f"{len(written)} {'to write' if args.dry_run else 'written'}, {len(refused)} kept, into {root}")
    if written and not args.dry_run:
        if root == MIRROR:
            print('next: commit, then `goose-deploy deploy --apply`')
        if any(t.parts[:3] == ('.config', 'xhr1s-backgrounds', 'native') for t in written):
            print('a running wallpaper keeps its loaded plugins: once deployed, restart it with '
                  '`~/.local/bin/desktop-background-start --replace` (it has Hyprland start the new one in a '
                  'unit of its own and prints the new pid; never `uwsm app -- ...` from a terminal)')
    return 1 if refused else 0


if __name__ == '__main__':
    sys.exit(main())
