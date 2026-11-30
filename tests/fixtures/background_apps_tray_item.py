"""A stand-in for Steam's tray icon, for tests/test_background_apps_ui.py: a StatusNotifierItem with a dbusmenu that
registers with the StatusNotifierWatcher the shell under test owns, and logs what it is asked (the menu opening,
the "Exit Steam" entry clicked, the icon activated). It connects only to the bus named in MOCK_TRAY_BUS, a private
test bus, and refuses anything under /run/user: it must never reach the desktop's session bus.

    MOCK_TRAY_BUS=unix:path=... MOCK_TRAY_LOG=FILE python3 background_apps_tray_item.py

It leaves a moment after its own Exit entry is clicked, as an app that quits takes its icon along.
"""
import os
import sys

import dbus
import dbus.bus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

ADDRESS = os.environ.get('MOCK_TRAY_BUS', '')
if not ADDRESS or '/run/user/' in ADDRESS:
    sys.exit('refusing to run: MOCK_TRAY_BUS must name a private test bus')
LOG = open(os.environ['MOCK_TRAY_LOG'], 'a', buffering=1)
SERVICE = 'org.kde.StatusNotifierItem-4242-1'
LIFETIME_S = 30                         # at most, if nothing ends it first

# The menu: (id, properties). 4 is a submenu (the tray menu of an app that has one).
MENU = [
    (1, {'label': 'Store'}),
    (2, {'label': 'Library'}),
    (3, {'type': 'separator'}),
    (4, {'label': 'Friends', 'children-display': 'submenu'}),
    (5, {'label': 'Online', 'toggle-type': 'radio', 'toggle-state': 1}),
    (6, {'label': 'Away', 'toggle-type': 'radio', 'toggle-state': 0}),
    (7, {'type': 'separator'}),
    (8, {'label': 'Big Picture', 'enabled': False}),
    (9, {'label': 'Exit Steam'}),
]
SUBMENU = [(41, {'label': 'Invisible'}), (42, {'label': 'Offline'})]
EXIT_ID = 9


def log(*parts):
    LOG.write(' '.join(str(part) for part in parts) + '\n')


def variant(value):
    if isinstance(value, bool):
        return dbus.Boolean(value)
    return dbus.Int32(value) if isinstance(value, int) else dbus.String(value)


def node(ident, props, children=()):
    return dbus.Struct((dbus.Int32(ident), dbus.Dictionary({key: variant(value) for key, value in props.items()}, signature='sv'),
                        dbus.Array(list(children), signature='v')), signature='ia{sv}av')


class Menu(dbus.service.Object):
    @dbus.service.method('com.canonical.dbusmenu', in_signature='iias', out_signature='u(ia{sv}av)')
    def GetLayout(self, parent, depth, names):
        log('GetLayout', parent, depth)
        if parent == 4:
            return dbus.UInt32(1), node(4, dict(MENU[3][1]), [node(ident, props) for ident, props in SUBMENU])
        kids = [node(ident, props, [node(a, b) for a, b in SUBMENU] if ident == 4 and depth != 0 else []) for ident, props in MENU]
        return dbus.UInt32(1), node(0, {'children-display': 'submenu'}, kids)

    @dbus.service.method('com.canonical.dbusmenu', in_signature='aias', out_signature='a(ia{sv})')
    def GetGroupProperties(self, ids, names):
        every = dict(MENU + SUBMENU)
        return dbus.Array([dbus.Struct((dbus.Int32(ident), dbus.Dictionary({key: variant(value) for key, value in every.get(ident, {}).items()},
                                                                         signature='sv')), signature='ia{sv}') for ident in ids], signature='(ia{sv})')

    @dbus.service.method('com.canonical.dbusmenu', in_signature='i', out_signature='b')
    def AboutToShow(self, ident):
        log('AboutToShow', ident)
        return dbus.Boolean(False)

    @dbus.service.method('com.canonical.dbusmenu', in_signature='isvu', out_signature='')
    def Event(self, ident, event, data, timestamp):
        log('Event', ident, event)
        if ident == EXIT_ID and event == 'clicked':
            GLib.timeout_add(700, lambda: sys.exit(0))

    @dbus.service.method('com.canonical.dbusmenu', in_signature='a(isvu)', out_signature='ai')
    def EventGroup(self, events):
        for ident, event, data, timestamp in events:
            log('Event', ident, event)
        return dbus.Array([], signature='i')

    @dbus.service.method('org.freedesktop.DBus.Properties', in_signature='ss', out_signature='v')
    def Get(self, interface, name):
        return self.GetAll(interface)[name]

    @dbus.service.method('org.freedesktop.DBus.Properties', in_signature='s', out_signature='a{sv}')
    def GetAll(self, interface):
        return dbus.Dictionary({'Version': dbus.UInt32(3), 'TextDirection': 'ltr', 'Status': 'normal',
                                'IconThemePath': dbus.Array([], signature='s')}, signature='sv')


class Item(dbus.service.Object):
    PROPS = {
        'Category': 'ApplicationStatus', 'Id': 'steam', 'Title': 'Steam', 'Status': 'Active', 'WindowId': dbus.UInt32(0),
        'IconName': 'steam_tray_mono', 'IconThemePath': '', 'OverlayIconName': '', 'AttentionIconName': '', 'AttentionMovieName': '',
        'ItemIsMenu': dbus.Boolean(False), 'Menu': dbus.ObjectPath('/MenuBar'),
        'IconPixmap': dbus.Array([], signature='(iiay)'), 'OverlayIconPixmap': dbus.Array([], signature='(iiay)'),
        'AttentionIconPixmap': dbus.Array([], signature='(iiay)'),
        'ToolTip': dbus.Struct(('', dbus.Array([], signature='(iiay)'), 'Steam', 'Running'), signature='sa(iiay)ss'),
    }

    @dbus.service.method('org.freedesktop.DBus.Properties', in_signature='ss', out_signature='v')
    def Get(self, interface, name):
        return self.PROPS[name]

    @dbus.service.method('org.freedesktop.DBus.Properties', in_signature='s', out_signature='a{sv}')
    def GetAll(self, interface):
        return dbus.Dictionary(self.PROPS, signature='sv')

    @dbus.service.method('org.kde.StatusNotifierItem', in_signature='ii', out_signature='')
    def Activate(self, x, y):
        log('Activate', x, y)

    @dbus.service.method('org.kde.StatusNotifierItem', in_signature='ii', out_signature='')
    def SecondaryActivate(self, x, y):
        log('SecondaryActivate', x, y)

    @dbus.service.method('org.kde.StatusNotifierItem', in_signature='ii', out_signature='')
    def ContextMenu(self, x, y):
        log('ContextMenu', x, y)

    @dbus.service.method('org.kde.StatusNotifierItem', in_signature='is', out_signature='')
    def Scroll(self, delta, orientation):
        log('Scroll', delta, orientation)


bus = dbus.bus.BusConnection(ADDRESS, mainloop=DBusGMainLoop())
name = dbus.service.BusName(SERVICE, bus)
item = Item(bus, '/StatusNotifierItem')
menu = Menu(bus, '/MenuBar')
log('exported')


def register():
    """Once the shell owns the watcher, register with it (until then, try again)."""
    try:
        if bus.name_has_owner('org.kde.StatusNotifierWatcher'):
            watcher = bus.get_object('org.kde.StatusNotifierWatcher', '/StatusNotifierWatcher')
            watcher.RegisterStatusNotifierItem(SERVICE, dbus_interface='org.kde.StatusNotifierWatcher')
            log('registered')
            return False
    except dbus.DBusException as error:
        log('register failed', repr(error))
    return True


GLib.timeout_add(200, register)
GLib.timeout_add(LIFETIME_S * 1000, lambda: sys.exit(0))
GLib.MainLoop().run()
