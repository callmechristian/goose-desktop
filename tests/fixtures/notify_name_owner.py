#!/usr/bin/python3
"""A stand-in for another notification daemon: owns org.freedesktop.Notifications on the PRIVATE bus named by
$ADDR (never the session bus) and answers nothing. SIGUSR1 releases the name (the process stays), SIGTERM ends it.
Its exe is the Python interpreter, never /usr/bin/mako, which is the point: goose-notify must leave it alone."""
import os
import signal
import sys

import dbus
import dbus.service
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib

DBusGMainLoop(set_as_default=True)
bus = dbus.bus.BusConnection(os.environ['ADDR'])
name = dbus.service.BusName('org.freedesktop.Notifications', bus, do_not_queue=True)
loop = GLib.MainLoop()


def release(*_):
    bus.release_name('org.freedesktop.Notifications')
    print('released', flush=True)
    return True


GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, release)
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, lambda *_: loop.quit())
print('ready', flush=True)
loop.run()
sys.exit(0)
