#!/usr/bin/python3 -I
"""Stands in for logind on a private bus for the instant replay worker's checks: owns org.freedesktop.login1,
answers Manager.Inhibit with one end of a pipe (and reports once every copy of it is closed: the inhibitor
was released), and emits Manager.PrepareForSleep when told on stdin ("sleep true", "sleep false", "quit").

    fake_logind.py BUS_ADDRESS RECORD        # prints "ready" once it owns the name; events go to RECORD
"""
import itertools
import json
import os
import sys
import time

import gi
gi.require_version('Gio', '2.0')
from gi.repository import Gio, GLib  # noqa: E402

ADDRESS, RECORD = sys.argv[1], sys.argv[2]
XML = '''<node><interface name="org.freedesktop.login1.Manager">
  <method name="Inhibit"><arg name="what" type="s" direction="in"/><arg name="who" type="s" direction="in"/>
    <arg name="why" type="s" direction="in"/><arg name="mode" type="s" direction="in"/>
    <arg name="fd" type="h" direction="out"/></method>
  <signal name="PrepareForSleep"><arg name="start" type="b"/></signal>
</interface></node>'''


def log(**event):
    event['t'] = time.time()
    with open(RECORD, 'a') as out:
        out.write(json.dumps(event) + '\n')


flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
connection = Gio.DBusConnection.new_for_address_sync(ADDRESS, flags, None, None)
loop = GLib.MainLoop()
held = {}
numbers = itertools.count(1)


def released(fd, _condition, number):
    log(event='released', inhibitor=number)
    os.close(fd)
    held.pop(number, None)
    return False


def call(_connection, _sender, _path, _interface, method, parameters, invocation):
    if method != 'Inhibit':
        invocation.return_dbus_error('org.freedesktop.DBus.Error.UnknownMethod', method)
        return
    what, who, why, mode = parameters.unpack()
    number = next(numbers)
    read_end, write_end = os.pipe()
    fds = Gio.UnixFDList.new()
    index = fds.append(write_end)
    os.close(write_end)                     # the list holds its own copy; ours must go for EOF to come
    held[number] = read_end
    GLib.io_add_watch(read_end, GLib.PRIORITY_DEFAULT, GLib.IO_HUP | GLib.IO_ERR, released, number)
    log(event='inhibit', what=what, who=who, why=why, mode=mode, inhibitor=number)
    invocation.return_value_with_unix_fd_list(GLib.Variant('(h)', (index,)), fds)


node = Gio.DBusNodeInfo.new_for_xml(XML)
connection.register_object('/org/freedesktop/login1', node.interfaces[0], call, None, None)
reply = connection.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
                             GLib.Variant('(su)', ('org.freedesktop.login1', 4)), GLib.VariantType('(u)'),
                             Gio.DBusCallFlags.NONE, 5000, None)


def command(source, _condition):
    line = sys.stdin.readline()
    if not line or line.strip() == 'quit':
        loop.quit()
        return False
    word, _, value = line.strip().partition(' ')
    if word == 'sleep':
        start = value == 'true'
        connection.emit_signal(None, '/org/freedesktop/login1', 'org.freedesktop.login1.Manager',
                               'PrepareForSleep', GLib.Variant('(b)', (start,)))
        connection.flush_sync(None)
        log(event='prepare-for-sleep', start=start)
    return True


GLib.io_add_watch(sys.stdin.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP, command)
print('ready', flush=True)
loop.run()
