# goose-login: the Monument lock screen

The GoOSe lock screen, run by `~/.local/bin/desktop-lock`. Design: one goose standing on the
screen's centre line, the account name and one password field under it, the clock bottom left and
power bottom right, the same picture behind all of it, and one very large faint goose on every
screen without the pointer.

## Files

| File | What |
|---|---|
| `lock.qml` | The lock screen: `WlSessionLock` with one surface per screen, `LockAuth` for the password. |
| `LockAuth.qml` | The lock's password check through Quickshell's PAM support, using the system's standard configuration. |
| `AuthModel.qml` | The one sign-in state every screen binds to: text, busy, failed, Caps Lock, error, message precedence. Plain QtQuick. |
| `KitSettings.qml` | Reads the interface size and the motion setting at once, before anything moves. |
| `LoginScreen.qml` | One screen: backdrop, mark, card (line, field, message), clock, battery, power; primary or quiet; the first appearance and the hand-off animation. |
| `PasswordField.qml` | The kit's `GoosePasswordField` with the round submit button docked inside, bound to the AuthModel, with the shake. |
| `NameLine.qml`, `MessageLine.qml` | The line under the mark and the message slot. |
| `MonumentMark.qml` | The mark: warm white, Ember bill; `faint` for the giant one. |
| `Handoff.qml` | Which screen holds the card: the pointer's screen, after a short dwell. Plain QtQuick. |
| `Shake.qml` | The wrong-password shake: integer offsets per 20 ms frame from the layout. Plain QtQuick. |
| `CapsLock.qml` | Caps Lock from `/sys/class/leds/*::capslock/brightness`, polled only while there is input. |
| `PowerActions.qml` | Sleep, restart and shut down through `systemctl`. |
| `MonumentLayout.js` | The one layout (offsets from the screen centre at scale 1), motion and shake frames. |
| `LoginLogic.js` | Words and rules: copy, message precedence, clock, battery. |
| `assets/` | The backdrop (all four edges exactly `#0B0C0D`) and the script that builds it. |
| `goose-style` | A relative link to `../goose-style`: Quickshell ignores imports that leave the config folder, so the kit is reached through a link inside it. |

No file here creates a `Shortcut` (Quickshell's teardown can crash in `~QQuickShortcut`), a text
field with an edit menu, or a tooltip (a popup window, which a lock surface cannot have).

## Behaviour

- **Card and screens.** The card (name, field, message) and the power corner live on the pointer's
  screen and follow it after a 120 ms dwell. Every other screen shows the backdrop, one faint goose
  and the clock. Arriving, the faint goose condenses into the monument and the card fades in;
  leaving, the reverse. Reduced motion halves every duration; motion off makes it instant.
- **Keys.** The password lives in the AuthModel, not in a screen, so a key the compositor sends to
  any surface reaches it and nothing is dropped while the card moves. Characters typed while the
  power menu is open go into the field and close the menu.
- **Checking** happens in place: the dots stay, the submit button becomes a spinner. A refusal
  empties the field, turns its edge red and shakes it once.
- **Unlocked.** The card leaves, `locked` goes false and the lock exits with status 0.
