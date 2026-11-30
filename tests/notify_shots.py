#!/usr/bin/python3
"""Renders goose-notify's cards offscreen to PNG files, for review: a Gaggle message (avatar, lines,
count, thumbnails, label, Reply), a plain app with actions, a critical one, and a stack of five (three cards
and the "N more" line). Private bus,
private runtime, stripped environment (see notify_support); nothing touches the live desktop.

    python3 tests/notify_shots.py [OUTDIR]        # default /tmp/p6-shots/notify
"""
import os
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dbus
from dbus.mainloop.glib import DBusGMainLoop
import notify_support as ns


png = ns.write_png


def avatar(x, y):
    """A circle (what Gaggle draws) in warm tones with a green badge at the bottom right."""
    cx = cy = 47.5
    inside = (x - cx) ** 2 + (y - cy) ** 2 <= 47.5 ** 2
    badge = (x - 78) ** 2 + (y - 78) ** 2 <= 16 ** 2
    if badge:
        return (37, 211, 102, 255)
    if inside:
        return (120 + x // 3, 90 + y // 4, 70, 255)
    return (0, 0, 0, 0)


def photo(x, y):
    return (60 + (x * 3) % 140, 80 + (y * 2) % 120, 130, 255)


def main(out):
    out.mkdir(parents=True, exist_ok=True)
    with ns.Rig() as rig:
        pics = rig.work / 'pics'
        pics.mkdir()
        png(pics / 'avatar.png', 96, avatar)
        for number in range(3):
            png(pics / f'photo{number}.png', 96, lambda x, y, n=number: photo(x + n * 17, y))
        inst = rig.start_notify()
        if not inst.ready():
            raise SystemExit('goose-notify did not start:\n' + inst.log())
        DBusGMainLoop(set_as_default=True)
        bus = dbus.bus.BusConnection(rig.bus)
        server = dbus.Interface(bus.get_object('org.freedesktop.Notifications', '/org/freedesktop/Notifications'),
                                'org.freedesktop.Notifications')
        time.sleep(1.5)

        def take(name):
            time.sleep(0.8)
            target = out / f'{name}.png'
            target.unlink(missing_ok=True)
            inst.ipc('hold', 'true')
            inst.ipc('capture', target)
            ns.wait_for(target.exists, 8)
            time.sleep(0.3)
            print(target)

        # 1. A Messenger message: person image, label, count, three lines, thumbnails, Reply and Mark read.
        hints = {'image-path': dbus.String('file://' + str(pics / 'avatar.png')), 'category': dbus.String('im.received'),
                 'desktop-entry': dbus.String('gaggle'), 'x-goose-conversation': dbus.String('gaggle:person:12'),
                 'x-goose-label': dbus.String('WhatsApp'), 'x-goose-count': dbus.Int32(3),
                 'x-goose-lines': dbus.Array(['Are you coming tonight?', 'We saved you a seat', 'See you there!! 🙌'], signature='s'),
                 'x-goose-thumbs': dbus.Array(['file://' + str(pics / f'photo{n}.png') for n in range(3)], signature='s'),
                 'x-goose-more': dbus.Int32(2)}
        server.Notify('Gaggle', 0, 'gaggle', 'Mina Park', 'See you there!!', ['default', 'Open', 'read', 'Mark read'], hints, 0)
        take('gaggle-message')
        inst.ipc('dismissAll')
        time.sleep(0.6)
        # 2. A plain app with a body in markup and two actions.
        server.Notify('Thunderbird', 0, 'thunderbird', 'Quarterly numbers', 'The <b>final</b> figures are in the attached sheet, '
                      'please check the totals before Friday and tell me if anything looks off.',
                      ['default', 'Open', 'archive', 'Archive', 'later', 'Remind me'], {'desktop-entry': dbus.String('thunderbird')}, 0)
        take('plain-app')
        inst.ipc('dismissAll')
        time.sleep(0.6)
        # 3. A critical one, with a second plain one under it.
        server.Notify('Battery', 0, 'battery-caution', 'Battery critically low', 'About 4% left. Plug in the charger.',
                      ['default', 'Open'], {'urgency': dbus.Byte(2), 'desktop-entry': dbus.String('battery')}, 0)
        server.Notify('GoOSe', 0, 'goose-agent', 'Backup finished', '', [], {'desktop-entry': dbus.String('goose-agent')}, 0)
        take('critical')
        inst.ipc('dismissAll')
        time.sleep(0.6)
        # 4. More than three: three cards and the quiet "N more in the center" line.
        for number, name in enumerate(('Alex', 'Sam', 'Dana', 'Priya', 'Jo')):
            server.Notify('Gaggle', 0, 'gaggle', name, f'Hello from {name}', ['default', 'Open'],
                          {'category': dbus.String('im.received'), 'desktop-entry': dbus.String('gaggle'),
                           'x-goose-conversation': dbus.String(f'gaggle:person:{number + 1}'),
                           'x-goose-lines': dbus.Array([f'Hello from {name}'], signature='s')}, 0)
        take('stack-overflow')
        inst.ipc('dismissAll')
        inst.ipc('dismissAll')
        time.sleep(0.6)
        # 5. A deleted and an edited line (x-goose-line-marks).
        server.Notify('Gaggle', 0, 'gaggle', 'Mina Park', 'See you there!!', ['default', 'Open'],
                      {'category': dbus.String('im.received'), 'desktop-entry': dbus.String('gaggle'),
                       'x-goose-conversation': dbus.String('gaggle:person:12'), 'x-goose-count': dbus.Int32(2),
                       'x-goose-lines': dbus.Array(['Are you coming tonight?', 'Meet me at the old bar', 'See you at eight'], signature='s'),
                       'x-goose-line-marks': dbus.Array(['', 'deleted', 'edited'], signature='s')}, 0)
        server.Notify('Gaggle', 0, 'gaggle', 'Alex Kim', 'Gone', ['default', 'Open'],
                      {'category': dbus.String('im.received'), 'desktop-entry': dbus.String('gaggle'),
                       'x-goose-conversation': dbus.String('gaggle:person:13'),
                       'x-goose-lines': dbus.Array(['I sent the wrong file'], signature='s'),
                       'x-goose-line-marks': dbus.Array(['deleted'], signature='s')}, 0)
        take('line-marks')
        inst.ipc('dismissAll')
        problems = [line for line in inst.log().splitlines() if any(word in line for word in ns.BAD_OUTPUT)
                    and 'HYPRLAND_INSTANCE_SIGNATURE' not in line and 'window masks' not in line]
        if problems:
            print('LOG PROBLEMS:\n' + '\n'.join(problems))
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(Path(sys.argv[1]) if len(sys.argv) > 1 else Path('/tmp/p6-shots/notify')))
