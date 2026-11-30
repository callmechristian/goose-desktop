"""Private, local clipboard history. Never export clipboard bodies to logs/status."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import pwd
import re
import select
import selectors
import signal
import sqlite3
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unicodedata

HOME_DIR = Path(pwd.getpwuid(os.getuid()).pw_dir)
DATA_DIR = HOME_DIR / '.local/share/xhr1s-clipboard'
RUNTIME = Path(f'/run/user/{os.getuid()}/desktop-clipboard')
PRESENTATION = Path(f'/run/user/{os.getuid()}/desktop-presentation/status.json')
SCRIPT = Path(__file__).resolve()
# The history menu shows on the resident palette (fuzzel's dmenu, drop-in; fuzzel itself when it is
# not running). The process started here is the picker either way: hide() and the presentation
# check below end it by pid and start time, and its end closes the palette at once.
PICKER = HOME_DIR / '.local/bin/goose-pick'
MAX_ITEM = 20 * 1024 * 1024
MAX_TOTAL = 100 * 1024 * 1024
MAX_UNPINNED = 1000
MAX_PINNED = 1000
RETENTION = 7 * 86400
SENSITIVE_MIME = 'x-kde-passwordmanagerhint'
BROWSER = re.compile(r'(^|[. _-])(zen|firefox|chromium|chrome|google-chrome|brave|vivaldi|microsoft-edge|librewolf|floorp)([. _-]|$)', re.I)
MANAGER = re.compile(r'bitwarden|keepass|1password|lastpass|proton.?pass|password|polkit|pinentry|authenticator|authentication|xhr1s-dictation-preview', re.I)


class ClipboardError(ValueError):
    pass


def safe_path(path, directory=False, create=False):
    for part in [*reversed(path.parents), path]:
        try:
            info = part.lstat()
        except FileNotFoundError:
            continue
        sticky_root = info.st_uid == 0 and stat.S_ISDIR(info.st_mode) and info.st_mode & stat.S_ISVTX
        if stat.S_ISLNK(info.st_mode) or info.st_uid not in (0, os.getuid()) or info.st_mode & 0o022 and not sticky_root:
            raise ClipboardError('Clipboard storage has unsafe ownership or permissions.')
    if directory and create:
        path.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.exists():
        info = path.stat()
        if info.st_uid != os.getuid() or info.st_mode & 0o077 or (directory and not stat.S_ISDIR(info.st_mode)):
            raise ClipboardError('Clipboard files must be private and owned by this user.')


def read_json(path, default=None):
    safe_path(path)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return default
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > 16384:
            raise ClipboardError('Invalid clipboard control file.')
        with os.fdopen(fd, 'rb', closefd=False) as handle:
            return json.loads(handle.read(16385))
    except (UnicodeError, json.JSONDecodeError) as exc:
        raise ClipboardError('Invalid clipboard control file.') from exc
    finally:
        os.close(fd)


def write_json(path, data):
    safe_path(path.parent, directory=True, create=True)
    safe_path(path)
    if read_json(path) == data:
        return False
    fd, temporary = tempfile.mkstemp(prefix='.state-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as handle:
            json.dump(data, handle)
            handle.write('\n')
        os.replace(temporary, path)
        return True
    finally:
        Path(temporary).unlink(missing_ok=True)


def presenting():
    try:
        data = read_json(PRESENTATION)
        if data is None:
            return True
        return not isinstance(data, dict) or type(data.get('active')) is not bool or data['active']
    except (ClipboardError, OSError):
        return True  # An unreadable/malformed presentation marker blocks previews/capture.


def manual_paused():
    try:
        data = read_json(DATA_DIR / 'preferences.json', {'paused': False})
        return not isinstance(data, dict) or type(data.get('paused')) is not bool or data['paused']
    except (ClipboardError, OSError):
        return True


def env():
    allowed = {'HOME', 'USER', 'LOGNAME', 'LANG', 'LC_ALL', 'LC_CTYPE', 'WAYLAND_DISPLAY',
               'DISPLAY', 'XDG_RUNTIME_DIR', 'DBUS_SESSION_BUS_ADDRESS', 'HYPRLAND_INSTANCE_SIGNATURE'}
    result = {key: value for key, value in os.environ.items() if key in allowed}
    result['PATH'] = '/usr/bin'
    return result


def active_class():
    try:
        result = subprocess.run(['/usr/bin/hyprctl', '-j', 'activewindow'], env=env(),
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2, check=False)
        if result.returncode or len(result.stdout) > 65536:
            return None
        data = json.loads(result.stdout)
        values = [data.get('class'), data.get('initialClass')]
        values = [value for value in values if isinstance(value, str) and 0 < len(value) < 256]
        return ' '.join(values) if values else None
    except (OSError, subprocess.SubprocessError, ValueError, AttributeError):
        return None


def focus_block(app_class, explicit=False):
    if not app_class:
        return 'unknown-app'
    if MANAGER.search(app_class):
        return 'password-manager'
    if not explicit and BROWSER.search(app_class):
        return 'browser'
    return None


def blocked_reason(explicit=False, check_focus=True):
    if presenting():
        return 'presentation'
    if manual_paused():
        return 'paused'
    return focus_block(active_class(), explicit) if check_focus else None


def sensitive_text(text):
    stripped = text.strip()
    if re.fullmatch(r'\d{4,10}', stripped):
        return True
    if re.search(r'-----BEGIN (?:[A-Z ]*PRIVATE KEY|OPENSSH PRIVATE KEY)-----', text):
        return True
    if re.search(r'\b(?:sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{12,}|github_pat_[A-Za-z0-9_]{12,}|AKIA[A-Z0-9]{16})\b', text):
        return True
    if re.search(r'\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b', text):
        return True
    if re.search(r'(?im)(?:password|passwd|api[_-]?key|access[_-]?token|secret)\s*[:=]\s*\S+', text):
        return True
    # Conservative bare generated-password heuristic; normal prose and URLs pass.
    if 12 <= len(stripped) <= 256 and not any(c.isspace() for c in stripped) and '://' not in stripped:
        classes = sum((any(c.islower() for c in stripped), any(c.isupper() for c in stripped),
                       any(c.isdigit() for c in stripped), any(not c.isalnum() for c in stripped)))
        if classes >= 3:
            return True
    return False


def inspect_payload(body, mime):
    if not body or len(body) > MAX_ITEM:
        return None
    if mime == 'image/png':
        if len(body) < 24 or body[:8] != b'\x89PNG\r\n\x1a\n' or body[12:16] != b'IHDR':
            return None
        width, height = struct.unpack('>II', body[16:24])
        if not 0 < width <= 65535 or not 0 < height <= 65535:
            return None
        return f'PNG image · {width} × {height}'
    if mime != 'text/plain':
        return None
    try:
        text = body.decode('utf-8')
    except UnicodeError:
        return None
    if '\0' in text or sensitive_text(text):
        return None
    preview = ' '.join(''.join(c if not unicodedata.category(c).startswith('C') else ' ' for c in text[:4096]).split())
    return preview[:512] if preview else None


def read_bounded(stream, timeout=3):
    """Read a clipboard offer with both byte and time bounds."""
    try:
        fd = stream.fileno()
    except (AttributeError, OSError):
        return stream.read(MAX_ITEM + 1)  # Synthetic in-memory test input only.
    deadline = time.monotonic() + timeout
    result = bytearray()
    with selectors.DefaultSelector() as selector:
        selector.register(fd, selectors.EVENT_READ)
        while len(result) <= MAX_ITEM:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not selector.select(remaining):
                raise ClipboardError('Clipboard offer timed out.')
            chunk = os.read(fd, min(65536, MAX_ITEM + 1 - len(result)))
            if not chunk:
                return bytes(result)
            result.extend(chunk)
    return bytes(result)


class History:
    def __init__(self, root=None):
        self.root = Path(root) if root is not None else DATA_DIR
        safe_path(self.root, directory=True, create=True)
        path = self.root / 'history.sqlite3'
        for candidate in (path, Path(str(path) + '-journal'), Path(str(path) + '-wal'), Path(str(path) + '-shm')):
            safe_path(candidate)
            if candidate.exists() and (not candidate.is_file() or candidate.stat().st_nlink != 1):
                raise ClipboardError('Invalid clipboard database file.')
        fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        os.close(fd)
        self.db = sqlite3.connect(path, timeout=5)
        self.db.row_factory = sqlite3.Row
        self.db.execute('PRAGMA journal_mode=DELETE')
        self.db.execute('PRAGMA secure_delete=ON')
        self.db.execute('PRAGMA auto_vacuum=FULL')
        page_size = self.db.execute('PRAGMA page_size').fetchone()[0]
        self.db.execute(f'PRAGMA max_page_count={max(16, MAX_TOTAL // page_size)}')
        self.db.execute('CREATE TABLE IF NOT EXISTS entries (id INTEGER PRIMARY KEY, digest TEXT UNIQUE NOT NULL, mime TEXT NOT NULL, body BLOB NOT NULL, size INTEGER NOT NULL, created REAL NOT NULL, seen REAL NOT NULL, pinned INTEGER NOT NULL DEFAULT 0, preview TEXT NOT NULL)')
        self.db.commit()

    def close(self):
        self.db.close()

    def expire(self, now=None):
        now = time.time() if now is None else now
        with self.db:
            self.db.execute('DELETE FROM entries WHERE pinned=0 AND seen < ?', (now - RETENTION,))

    def add(self, body, mime, now=None):
        preview = inspect_payload(body, mime)
        if preview is None:
            return False
        now = time.time() if now is None else now
        digest = hashlib.sha256(mime.encode() + b'\0' + body).hexdigest()
        try:
            with self.db:
                self.db.execute('DELETE FROM entries WHERE pinned=0 AND seen < ?', (now - RETENTION,))
                existing = self.db.execute('SELECT id FROM entries WHERE digest=?', (digest,)).fetchone()
                if existing:
                    self.db.execute('UPDATE entries SET seen=? WHERE id=?', (now, existing['id']))
                    return True
                pinned_bytes = self.db.execute('SELECT COALESCE(SUM(size),0) FROM entries WHERE pinned=1').fetchone()[0]
                if pinned_bytes + len(body) > MAX_TOTAL:
                    return False
                while True:
                    total, count = self.db.execute('SELECT COALESCE(SUM(size),0), COALESCE(SUM(CASE WHEN pinned=0 THEN 1 ELSE 0 END),0) FROM entries').fetchone()
                    if total + len(body) <= MAX_TOTAL and count < MAX_UNPINNED:
                        break
                    oldest = self.db.execute('SELECT id FROM entries WHERE pinned=0 ORDER BY seen,id LIMIT 1').fetchone()
                    if oldest is None:
                        return False
                    self.db.execute('DELETE FROM entries WHERE id=?', (oldest['id'],))
                self.db.execute('INSERT INTO entries(digest,mime,body,size,created,seen,preview) VALUES(?,?,?,?,?,?,?)', (digest, mime, body, len(body), now, now, preview))
            return True
        except sqlite3.Error:
            # SQLite's physical-size cap can reject before payload accounting does.
            # The transaction rolls back, preserving all prior pins and rows.
            self.db.rollback()
            return False

    def rows(self, query=''):
        self.expire()
        return self.db.execute('SELECT id,mime,pinned,preview,seen FROM entries WHERE ?="" OR instr(lower(preview),lower(?))>0 OR (mime="text/plain" AND instr(lower(CAST(body AS TEXT)),lower(?))>0) ORDER BY pinned DESC,seen DESC LIMIT ?', (query, query, query, MAX_PINNED + MAX_UNPINNED)).fetchall()

    def body(self, identifier):
        return self.db.execute('SELECT mime,body FROM entries WHERE id=?', (identifier,)).fetchone()

    def pin(self, identifier):
        with self.db:
            row = self.db.execute('SELECT pinned FROM entries WHERE id=?', (identifier,)).fetchone()
            if row is None:
                raise ClipboardError('That history item no longer exists.')
            if not row['pinned'] and self.db.execute('SELECT COUNT(*) FROM entries WHERE pinned=1').fetchone()[0] >= MAX_PINNED:
                raise ClipboardError('Pin limit reached; unpin an item first.')
            self.db.execute('UPDATE entries SET pinned=1-pinned WHERE id=?', (identifier,))
            self.db.execute('DELETE FROM entries WHERE id IN (SELECT id FROM entries WHERE pinned=0 ORDER BY seen DESC,id DESC LIMIT -1 OFFSET ?)', (MAX_UNPINNED,))

    def delete(self, identifier=None):
        with self.db:
            if identifier is None:
                self.db.execute('DELETE FROM entries')
            else:
                self.db.execute('DELETE FROM entries WHERE id=?', (identifier,))

    def counts(self):
        count, pinned = self.db.execute('SELECT COUNT(*),COALESCE(SUM(pinned),0) FROM entries').fetchone()
        return count, pinned


def status(write=True, check_focus=True, gate=None):
    available = False
    try:
        daemon_record = read_json(RUNTIME / 'daemon.json', {})
        if isinstance(daemon_record, dict) and type(daemon_record.get('pid')) is int and daemon_record['pid'] > 1 and isinstance(daemon_record.get('start_time'), str):
            available = process_start(daemon_record['pid']) == daemon_record['start_time']
        history = History()
        try:
            history.expire()
            count, pinned = history.counts()
        finally:
            history.close()
        reason = blocked_reason(check_focus=False)
        if not reason:
            reason = gate or (focus_block(active_class()) if check_focus else None)
    except (ClipboardError, OSError, sqlite3.Error, TypeError):
        count = pinned = 0
        reason = 'unavailable'
        available = False
    result = {'paused': reason in ('paused', 'presentation', 'unavailable'), 'count': count, 'pinned': pinned,
              'available': available, 'blocked_reason': reason}
    if write:
        write_json(RUNTIME / 'status.json', result)
    return result


def offered_types():
    try:
        result = subprocess.run(['/usr/bin/wl-paste', '--list-types'], env=env(), stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2, check=False)
        if result.returncode or len(result.stdout) > 8192:
            return []
        return result.stdout.decode('utf-8', errors='replace').splitlines()
    except (OSError, subprocess.SubprocessError):
        return []


def mime_choice(types):
    lowered = [value.lower() for value in types]
    if SENSITIVE_MIME in lowered:
        return None
    if any(value.startswith('text/plain') or value in ('utf8_string', 'text', 'string') for value in lowered):
        return 'text/plain'
    if 'image/png' in lowered:
        return 'image/png'
    return None


def skip_initial():
    safe_path(RUNTIME, directory=True, create=True)
    lock = RUNTIME / 'watch.lock'
    safe_path(lock)
    fd = os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        data = read_json(RUNTIME / 'watch.json', {'skip_initial': True})
        if not isinstance(data, dict) or data.get('skip_initial', True):
            write_json(RUNTIME / 'watch.json', {'skip_initial': False})
            return True
        return False
    finally:
        os.close(fd)


def capture(stream):
    # Do not consume sensitive, initial, paused, excluded-app or presentation bodies.
    initial = skip_initial()
    if initial:
        status(check_focus=False, gate='startup-selection-skipped')
        return False
    state = os.environ.get('CLIPBOARD_STATE')
    if state != 'data':
        status(check_focus=False, gate='sensitive' if state == 'sensitive' else 'empty-or-unsupported')
        return False
    reason = blocked_reason()
    if reason:
        status(check_focus=False, gate=reason)
        return False
    mime = mime_choice(offered_types())
    if mime is None:
        status(check_focus=False, gate='sensitive-or-unsupported')
        return False
    body = read_bounded(stream)
    # Auto wl-paste may prefer a PNG even when text is also offered.
    if body.startswith(b'\x89PNG\r\n\x1a\n'):
        mime = 'image/png'
    reason = blocked_reason()
    if reason:
        status(check_focus=False, gate=reason)
        return False
    history = History()
    try:
        return history.add(body, mime)
    finally:
        history.close()
        status(check_focus=False)


def save_current():
    reason = blocked_reason(explicit=True)
    if reason:
        raise ClipboardError('Current clipboard cannot be saved while paused, presenting, or in an excluded app.')
    types = offered_types()
    mime = mime_choice(types)
    if mime is None:
        raise ClipboardError('Clipboard is sensitive, empty, or not supported text/PNG.')
    requested = 'text' if mime == 'text/plain' else mime
    try:
        process = subprocess.Popen(['/usr/bin/wl-paste', '--no-newline', '--type', requested], env=env(),
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        # A bounded stream read; kill the reader if the offer is too large.
        body = read_bounded(process.stdout)
        if len(body) > MAX_ITEM:
            process.kill()
        process.wait(timeout=3)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ClipboardError('Current clipboard could not be read.') from exc
    finally:
        if 'process' in locals() and process.poll() is None:
            process.kill()
            process.wait()
    if process.returncode or blocked_reason(explicit=True) or SENSITIVE_MIME in [t.lower() for t in offered_types()]:
        raise ClipboardError('Clipboard changed or could not be safely saved.')
    history = History()
    try:
        if not history.add(body, mime):
            raise ClipboardError('Item was skipped: sensitive-looking, unsupported, too large, or history is full.')
    finally:
        history.close()
        status()


def process_start(pid):
    try:
        fields = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
        return None if fields[0] == 'Z' else fields[19]
    except (OSError, IndexError):
        return None


@contextmanager
def preview_lock():
    safe_path(RUNTIME, directory=True, create=True)
    path = RUNTIME / 'preview.lock'
    safe_path(path)
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def hide():
    """Close only our recorded preview, without reading clipboard/history bodies."""
    with preview_lock():
        _hide_locked()


def _hide_locked():
    record = read_json(RUNTIME / 'menu.json')
    if record is None:
        return
    pid = record.get('pid') if isinstance(record, dict) else None
    started = record.get('start_time') if isinstance(record, dict) else None
    if type(pid) is not int or pid <= 1 or not isinstance(started, str):
        raise ClipboardError('Invalid clipboard preview identity.')
    try:
        pidfd = os.pidfd_open(pid)
    except ProcessLookupError:
        return
    try:
        if process_start(pid) != started:
            return
        signal.pidfd_send_signal(pidfd, signal.SIGTERM)
        if not select.select([pidfd], [], [], 0.5)[0]:
            signal.pidfd_send_signal(pidfd, signal.SIGKILL)
            if not select.select([pidfd], [], [], 0.2)[0]:
                raise ClipboardError('Clipboard preview did not close.')
    except ProcessLookupError:
        pass
    finally:
        os.close(pidfd)


def choose(labels, prompt='Clipboard: ', query=False, *, glyph='clipboard', icons=None, verb=None, placeholder=None, message=None):
    """One menu: the index of the chosen row, or (query) the typed text; None when it was cancelled.
    glyph: the palette's header glyph; icons: one glyph per label, or none (a menu shows its icons on
    every row or none); verb: what Enter does on every row (a text prompt's); placeholder: what the
    empty field says; message: a note under the rows. Never pass a copied text but as a row: command
    lines are visible to every process of this user, so what was copied only travels on stdin."""
    if presenting():
        raise ClipboardError('Clipboard previews are hidden during presentation mode.')
    args = [str(PICKER), '--dmenu', '--log-level=none', '--log-no-syslog', '--width=70', '--lines=14', '--goose-icon=' + glyph]
    args += ['--prompt-only=' + prompt] if query else ['--index', '--only-match', '--prompt=' + prompt]
    rows = labels
    if icons:
        if len(icons) != len(labels):
            raise ClipboardError('Menu icons must match their rows.')
        rows = [label + '\0icon\x1f' + icon for label, icon in zip(labels, icons)]
    else:
        args.append('--no-icons')
    if verb:
        args.append('--goose-verb=' + verb)
    if placeholder:
        args.append('--placeholder=' + placeholder)
    if message:
        args.append('--mesg=' + message)
    # The presentation setter writes active=true, then calls hide. Sharing this
    # short launch lock means hide cannot miss a preview midway through creation.
    with preview_lock():
        if presenting():
            raise ClipboardError('Clipboard previews are hidden during presentation mode.')
        process = subprocess.Popen(args, env=env(), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        try:
            identity = {'pid': process.pid, 'start_time': process_start(process.pid)}
            if identity['start_time'] is None:
                raise ClipboardError('Clipboard preview identity could not be verified.')
            write_json(RUNTIME / 'menu.json', identity)
        except Exception:
            process.terminate()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            raise
    data = ('\n'.join(rows) + '\n').encode() if not query else b''
    try:
        while True:
            if presenting():
                process.terminate()
                raise ClipboardError('Clipboard previews closed for presentation mode.')
            try:
                output, _ = process.communicate(data, timeout=0.15)
                break
            except subprocess.TimeoutExpired:
                data = None
        if process.returncode:
            return None
        value = output.decode('utf-8').strip()
        if query:
            return value[:256]
        if value.isdigit() and int(value) < len(labels):
            return int(value)
        return None
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        with preview_lock():
            if read_json(RUNTIME / 'menu.json') == identity:
                (RUNTIME / 'menu.json').unlink(missing_ok=True)


def copy_item(history, identifier):
    if presenting():
        raise ClipboardError('Clipboard previews and copying are blocked during presentation mode.')
    row = history.body(identifier)
    if row is None:
        raise ClipboardError('That history item no longer exists.')
    # Data travels through stdin only, never argv, logs, or automatic keystrokes.
    result = subprocess.run(['/usr/bin/wl-copy', '--type', row['mime']], input=row['body'], env=env(),
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False)
    if result.returncode:
        raise ClipboardError('Could not copy that item.')


def set_paused(value):
    write_json(DATA_DIR / 'preferences.json', {'paused': value})
    return status()


def menu(manage=False):
    if presenting():
        raise ClipboardError('Clipboard previews are hidden during presentation mode.')
    safe_path(RUNTIME, directory=True, create=True)
    lockpath = RUNTIME / 'menu.lock'
    safe_path(lockpath)
    lock = os.open(lockpath, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(lock)
        return
    history = History()
    query = ''
    try:
        while True:
            rows = history.rows(query)
            paused = manual_paused()
            controls = ['Resume collection' if paused else 'Pause collection', 'Save current clipboard',
                        'Search full text…', 'Manage pins and remove items' if not manage else 'Copy from history', 'Clear all history, including pins…']
            # The history first: it is what the menu opens for, so it fills the palette and the cursor
            # starts on its first item; the controls follow it (typing finds them as before).
            labels = [('★ ' if row['pinned'] else '') + row['preview'] for row in rows] + controls
            icons = ['image' if row['mime'] == 'image/png' else 'file-text' for row in rows] \
                + ['play' if paused else 'pause', 'save', 'search', 'copy' if manage else 'pin', 'trash']
            index = choose(labels, 'Clipboard: ', icons=icons, message='Browser copies are skipped automatically')
            if index is None:
                return
            control = index - len(rows)
            if control == 0:
                set_paused(not paused)
            elif control == 1:
                save_current()
                return
            elif control == 2:
                query = choose([], 'Search history: ', query=True, glyph='search', verb='Search', placeholder='Search copied text…')
                if query is None:
                    return
            elif control == 3:
                manage = not manage
            elif control == 4:
                if choose(['Cancel', 'Clear all saved clipboard history'], 'Clear history? ', glyph='trash', icons=['x', 'trash']) == 1:
                    history.delete()
            else:
                row = rows[index]
                if not manage:
                    copy_item(history, row['id'])
                    return
                action = choose(['Copy item', 'Unpin item' if row['pinned'] else 'Pin item', 'Remove item', 'Cancel'], 'Manage item: ',
                                icons=['copy', 'pin', 'trash', 'x'])
                if action == 0:
                    copy_item(history, row['id'])
                    return
                if action == 1:
                    history.pin(row['id'])
                if action == 2:
                    history.delete(row['id'])
            status()
    finally:
        history.close()
        os.close(lock)


def daemon():
    safe_path(RUNTIME, directory=True, create=True)
    write_json(RUNTIME / 'watch.json', {'skip_initial': True})
    watcher = subprocess.Popen(['/usr/bin/wl-paste', '--no-newline', '--watch', '/usr/bin/python3', '-I', str(SCRIPT), '_capture'],
                               env=env(), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    stopping = False
    def stop_handler(_signal, _frame):
        nonlocal stopping
        stopping = True
    signal.signal(signal.SIGTERM, stop_handler)
    signal.signal(signal.SIGINT, stop_handler)
    def marker_stamp():
        try:
            info = PRESENTATION.lstat()
            return info.st_ino, info.st_mtime_ns, info.st_size
        except FileNotFoundError:
            return None
    try:
        write_json(RUNTIME / 'daemon.json', {'pid': os.getpid(), 'start_time': process_start(os.getpid())})
        status(check_focus=False)
        last_marker = marker_stamp()
        last_maintenance = time.monotonic()
        while not stopping and watcher.poll() is None:
            current_marker = marker_stamp()
            now = time.monotonic()
            if current_marker != last_marker or now - last_maintenance >= 60:
                status(check_focus=False)
                last_marker = current_marker
                last_maintenance = now
            time.sleep(1)
    finally:
        if watcher.poll() is None:
            watcher.terminate()
            try:
                watcher.wait(timeout=2)
            except subprocess.TimeoutExpired:
                watcher.kill()
                watcher.wait()
        write_json(RUNTIME / 'daemon.json', {'pid': 0, 'start_time': None})
        status(check_focus=False)
    if not stopping:
        raise ClipboardError('Clipboard watcher stopped; the user service can restart it.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('menu', 'manage', 'pause', 'resume', 'toggle', 'clear', 'status', 'save-current', 'hide', 'daemon', '_capture', '_stopped'))
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.action == 'hide':
            hide()
            return 0
        if args.action == '_stopped':
            write_json(RUNTIME / 'daemon.json', {'pid': 0, 'start_time': None})
            status(check_focus=False)
            return 0
        if args.action == '_capture':
            capture(sys.stdin.buffer)
            return 0
        if args.action == 'daemon':
            daemon()
            return 0
        if args.action in ('menu', 'manage'):
            menu(args.action == 'manage')
        elif args.action in ('pause', 'resume', 'toggle'):
            set_paused(args.action == 'pause' or args.action == 'toggle' and not manual_paused())
        elif args.action == 'clear':
            history = History()
            try:
                history.delete()
            finally:
                history.close()
        elif args.action == 'save-current':
            save_current()
        snapshot = status()
        if args.json:
            print(json.dumps(snapshot))
        elif args.action == 'status':
            reason = snapshot['blocked_reason'] or ('collecting' if snapshot['available'] else 'watcher stopped')
            print(f"Clipboard history: {reason}; {snapshot['count']} saved, {snapshot['pinned']} pinned.")
        return 0
    except (ClipboardError, OSError, sqlite3.Error, subprocess.SubprocessError):
        # Generic text only: exceptions may include filenames/clipboard SQL values.
        if args.action not in ('_capture', 'daemon'):
            print('Clipboard action unavailable or blocked. Check pause/presentation state and history limits.', file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
