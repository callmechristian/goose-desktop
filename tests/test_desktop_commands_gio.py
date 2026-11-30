"""desktop-commands lists and opens apps through GioUnix.DesktopAppInfo where PyGObject has it (Gio's
own DesktopAppInfo is deprecated there and warns on every use) and through Gio.DesktopAppInfo where it
does not, and keeps PyGObject's own one-off import-time deprecation notice out of its output. A
scripted stand-in for PyGObject checks both; one check runs the real thing and looks for warnings.
Nothing is launched.

    python3 -m unittest discover -s tests          # from the repo root
"""
import importlib.machinery
import importlib.util
from pathlib import Path
import sys
import types
import unittest
import warnings
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/desktop-commands'


def load():
    loader = importlib.machinery.SourceFileLoader('desktop_commands_gio_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


dc = load()
dc.LUCIDE_FILE = ROOT / 'home/.local/lib/goose-style/lucide.py'


class FakeApp:
    """A desktop-file app as Gio hands it out."""
    def __init__(self, ident, name, shown=True):
        self.ident, self.name, self.shown = ident, name, shown

    def get_id(self):
        return self.ident

    def get_display_name(self):
        return self.name

    def get_icon(self):
        return None

    def get_categories(self):
        return ''

    def should_show(self):
        return self.shown


class UnixApp(FakeApp):
    """What GioUnix.DesktopAppInfo is."""
    @classmethod
    def new(cls, ident):
        if ident == 'missing.desktop':
            raise TypeError('no such desktop file')
        return cls(ident, ident)


class GioApp(UnixApp):
    """What Gio.DesktopAppInfo is on a GLib without GioUnix."""


class OtherInfo:
    """An app Gio lists that is no desktop file."""
    def get_id(self):
        return 'commandline'


class Notice(DeprecationWarning):
    """PyGObject's PyGIDeprecationWarning."""


def pygobject(unix=True, listed=(), noisy=False):
    """Stand-ins for `gi` and `gi.repository`: Gio lists `listed`; GioUnix is there or not. Gio's own
    DesktopAppInfo is what an older GLib has, and is touched (and recorded) if used with GioUnix around.
    noisy: importing Gio warns, as PyGObject does while it loads its overrides."""
    touched = []
    gio = types.SimpleNamespace(AppInfo=types.SimpleNamespace(get_all=lambda: list(listed)))
    if unix:
        class Gio(types.SimpleNamespace):
            @property
            def DesktopAppInfo(self):
                touched.append('Gio.DesktopAppInfo')
                return GioApp
        gio = Gio(AppInfo=gio.AppInfo)
    else:
        gio.DesktopAppInfo = GioApp
    gi = types.ModuleType('gi')
    gi.PyGIDeprecationWarning = Notice

    class Repository(types.ModuleType):
        def __getattr__(self, name):
            if name == 'Gio':
                if noisy:
                    warnings.warn('GLib.unix_signal_add_full is deprecated', Notice)
                return gio
            raise AttributeError(name)

    repository = Repository('gi.repository')
    gi.repository = repository

    def require_version(name, version):
        if name == 'GioUnix' and not unix:
            raise ValueError('Namespace GioUnix not available')

    gi.require_version = require_version
    if unix:
        repository.GioUnix = types.SimpleNamespace(DesktopAppInfo=UnixApp)
    return mock.patch.dict(sys.modules, {'gi': gi, 'gi.repository': repository}), touched


class AppClassTests(unittest.TestCase):
    def test_gio_unix_where_there_is_one(self):
        patch, touched = pygobject(unix=True)
        with patch:
            gio, desktop = dc.load_gio()
            self.assertIs(desktop, UnixApp)
            self.assertIs(gio, sys.modules['gi.repository'].Gio)
        self.assertEqual(touched, [])

    def test_gios_own_class_without_gio_unix(self):
        patch, _ = pygobject(unix=False)
        with patch:
            self.assertIs(dc.load_gio()[1], GioApp)

    def test_only_the_import_goes_quiet(self):
        for unix in (True, False):
            with self.subTest(gio_unix=unix):
                patch, _ = pygobject(unix, noisy=True)
                with patch, warnings.catch_warnings(record=True) as caught:
                    warnings.simplefilter('always')
                    dc.load_gio()
                    warnings.warn('something else', Notice)         # after the import: still heard
                self.assertEqual([str(warning.message) for warning in caught], ['something else'])

    def test_a_gi_without_its_own_warning_class_still_loads(self):
        patch, _ = pygobject(unix=True)
        with patch:
            del sys.modules['gi'].PyGIDeprecationWarning
            self.assertIs(dc.load_gio()[1], UnixApp)

    def test_the_apps_listed_are_the_desktop_files_only(self):
        for unix, app_class in ((True, UnixApp), (False, GioApp)):
            with self.subTest(gio_unix=unix):
                listed = [app_class('foot.desktop', 'Foot'), OtherInfo(), app_class('hidden.desktop', 'Hidden', shown=False),
                          FakeApp('plain.desktop', 'Not a desktop file class'), app_class('abc.desktop', 'Abc')]
                patch, touched = pygobject(unix, listed)
                with patch:
                    entries, message = dc.app_entries()
                self.assertEqual(message, '')
                self.assertEqual([(entry['id'], entry['label']) for entry in entries],
                                 [('abc.desktop', 'Abc  ·  App'), ('foot.desktop', 'Foot  ·  App')])
                self.assertEqual(touched, [], 'Gio.DesktopAppInfo is never used where GioUnix is')

    def test_without_pygobject_the_apps_are_unavailable(self):
        with mock.patch.dict(sys.modules, {'gi': None, 'gi.repository': None}):
            self.assertEqual(dc.app_entries(), ([], 'Apps unavailable.'))

    def test_opening_an_app_uses_the_same_class(self):
        for unix in (True, False):
            with self.subTest(gio_unix=unix):
                patch, touched = pygobject(unix)
                started = []
                with patch, mock.patch.object(dc, 'execute_entry', side_effect=lambda entry, *rest: started.append(entry)):
                    dc.open_app('foot.desktop')
                    with self.assertRaises(dc.CommandError):
                        dc.open_app('missing.desktop')
                self.assertEqual([(entry['kind'], entry['value'].get_id()) for entry in started], [('app', 'foot.desktop')])
                self.assertEqual(touched, [])


@unittest.skipUnless(importlib.util.find_spec('gi'), 'PyGObject is not installed')
class RealGioTests(unittest.TestCase):
    def test_listing_the_installed_apps_raises_no_pygobject_deprecation_warning(self):
        # Reads the installed desktop files (read only); only the warnings count here.
        import gi
        with warnings.catch_warnings(record=True) as caught:
            warnings.simplefilter('always')
            entries, message = dc.app_entries()
        self.assertEqual([str(warning.message) for warning in caught if issubclass(warning.category, gi.PyGIDeprecationWarning)], [])
        self.assertIn(message, ('', 'Apps unavailable.'))
        self.assertTrue(all(entry['id'].endswith('.desktop') for entry in entries))

    def test_every_app_gio_lists_is_listed(self):
        """The class check keeps every desktop-file app Gio lists to show: a check that matched none
        would leave Super+D without apps, and with no warning either."""
        Gio, _ = dc.load_gio()
        expected = set()
        for app in Gio.AppInfo.get_all():
            if not app.should_show() or not app.get_id():
                continue
            try:
                dc.clean_text(app.get_display_name(), 160)
            except dc.CommandError:
                continue
            expected.add(app.get_id())
        entries, message = dc.app_entries()
        self.assertEqual(message, '')
        if len(expected) <= dc.MAX_APPS:
            self.assertEqual({entry['id'] for entry in entries}, expected)
        else:
            self.assertEqual(len(entries), dc.MAX_APPS)


if __name__ == '__main__':
    unittest.main()
