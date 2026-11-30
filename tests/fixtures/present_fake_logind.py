"""A stand-in logind for tests/test_present_worker.py, on a PRIVATE bus (MOCK_BUS): it owns org.freedesktop.login1 and
answers Manager.Inhibit with the write end of a pipe, the way logind does, then logs the call and, once the caller has
closed its end, "released". Logs go to MOCK_LOG. It never touches the real system bus."""
import os
import sys

import gi
from gi.repository import Gio, GLib
try:
    gi.require_version('GLibUnix', '2.0')
    from gi.repository import GLibUnix
    fd_add = GLibUnix.fd_add_full
except (ImportError, ValueError):
    fd_add = GLib.unix_fd_add_full

XML = '''<node><interface name="org.freedesktop.login1.Manager">
  <method name="Inhibit">
    <arg direction="in" name="what" type="s"/><arg direction="in" name="who" type="s"/>
    <arg direction="in" name="why" type="s"/><arg direction="in" name="mode" type="s"/>
    <arg direction="out" name="fd" type="h"/>
  </method>
</interface></node>'''
LOG = os.environ['MOCK_LOG']


def log(line):
    with open(LOG, 'a') as out:
        out.write(line + '\n')


def main():
    bus = Gio.DBusConnection.new_for_address_sync(
        os.environ['MOCK_BUS'], Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
        None, None)
    loop = GLib.MainLoop()

    def released(fd, condition):
        log('released')
        os.close(fd)
        return False

    def call(connection, sender, path, interface, method, parameters, invocation):
        log('Inhibit ' + ' '.join(parameters.unpack()))
        read, write = os.pipe()
        fds = Gio.UnixFDList.new()
        index = fds.append(write)
        os.close(write)
        invocation.return_value_with_unix_fd_list(GLib.Variant('(h)', (index,)), fds)
        fd_add(GLib.PRIORITY_DEFAULT, read, GLib.IOCondition.HUP | GLib.IOCondition.ERR, released)

    info = Gio.DBusNodeInfo.new_for_xml(XML)
    bus.register_object('/org/freedesktop/login1', info.interfaces[0], call, None, None)

    def acquired(*_):
        log('ready')
    Gio.bus_own_name_on_connection(bus, 'org.freedesktop.login1', Gio.BusNameOwnerFlags.NONE, acquired, None)
    loop.run()


if __name__ == '__main__':
    sys.exit(main())
