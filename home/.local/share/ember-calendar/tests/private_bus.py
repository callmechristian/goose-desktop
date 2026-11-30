"""A private D-Bus session for the Ember tests that can never reach the user's desktop.

The bus runs from a minimal config: no standard service directories, no service directories at all, no systemd
activation, so nothing (portals, the AT-SPI bus launcher) is ever activated into the user's real systemd --user.
The two Evolution Data Server services Ember needs are started explicitly inside the private bus, not by activation.
"""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

DBUS_DAEMON = shutil.which("dbus-daemon") or "/usr/bin/dbus-daemon"
EDS_SERVICES = (("org.gnome.evolution.dataserver.Sources5", "/usr/lib/evolution-source-registry"),
                ("org.gnome.evolution.dataserver.Calendar8", "/usr/lib/evolution-calendar-factory"))
QUIET_ENV = {"NO_AT_BRIDGE": "1", "QT_ACCESSIBILITY": "0", "GTK_A11Y": "none"}
CONFIG = ('<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
          '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">'
          '<busconfig><type>session</type><listen>unix:tmpdir=%s</listen><auth>EXTERNAL</auth>'
          '<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/>'
          '<allow own="*"/></policy></busconfig>')


def _name_owned(env: dict, name: str) -> bool:
    result = subprocess.run(
        ["dbus-send", "--session", "--print-reply", "--dest=org.freedesktop.DBus", "/org/freedesktop/DBus",
         "org.freedesktop.DBus.NameHasOwner", "string:" + name], env=env, capture_output=True, text=True)
    return "boolean true" in result.stdout


def run_in_private_bus(command: list, env: dict, eds: bool = True, **options) -> subprocess.CompletedProcess:
    """Run command on a private bus built for env (whose XDG_RUNTIME_DIR must be a private folder)."""
    env = {**env, **QUIET_ENV}
    runtime = Path(env["XDG_RUNTIME_DIR"])
    config = runtime.parent / "ember-test-bus.conf"
    config.write_text(CONFIG % runtime)
    bare = {"PATH": "/usr/bin:/bin", "XDG_RUNTIME_DIR": str(runtime)}
    address, pid = subprocess.check_output(
        [DBUS_DAEMON, "--config-file=" + str(config), "--fork", "--print-address=1", "--print-pid=1"],
        text=True, env=bare).splitlines()
    env["DBUS_SESSION_BUS_ADDRESS"] = address
    env["DBUS_SYSTEM_BUS_ADDRESS"] = "unix:path=%s/no-system-bus" % runtime
    services = []
    try:
        if eds:
            for name, binary in EDS_SERVICES:
                services.append(subprocess.Popen([binary], env=env, stdin=subprocess.DEVNULL,
                                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
                deadline = time.monotonic() + 15
                while not _name_owned(env, name) and time.monotonic() < deadline:
                    time.sleep(0.1)
        return subprocess.run(command, env=env, **options)
    finally:
        for service in services:
            service.terminate()
        for service in services:
            try:
                service.wait(5)
            except subprocess.TimeoutExpired:
                service.kill()
        try:
            os.kill(int(pid), 15)
        except OSError:
            pass
