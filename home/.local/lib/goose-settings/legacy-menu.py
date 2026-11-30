#!/usr/bin/python3 -I
"""GoOSe settings: indexed native pickers with fixed, existing desktop actions."""
import os
import subprocess

COMMANDS = {'Bottom bar': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-dock', 'menu'], 'Apps, files and actions': ['uwsm',
                             'app',
                             '--',
                             '/home/xhr1s/.local/bin/desktop-commands',
                             '--notify-errors',
                             'menu'],
 'Keyboard shortcuts': ['uwsm',
                  'app',
                  '--',
                  '/home/xhr1s/.local/bin/desktop-commands',
                  '--notify-errors',
                  'keys'],
 'Workspaces': ['uwsm',
                'app',
                '--',
                '/home/xhr1s/.local/bin/desktop-workspaces',
                '--notify-errors',
                'choose'],
 'Rename workspace': ['uwsm',
                      'app',
                      '--',
                      '/home/xhr1s/.local/bin/desktop-workspaces',
                      '--notify-errors',
                      'rename'],
 'Clear workspace name': ['uwsm',
                          'app',
                          '--',
                          '/home/xhr1s/.local/bin/desktop-workspaces',
                          '--notify-errors',
                          'clear'],
 'Window layout': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-window-layout'],
 'Saved layouts': ['uwsm',
                   'app',
                   '--',
                   '/home/xhr1s/.local/bin/desktop-layouts',
                   '--notify-errors',
                   'menu'],
 'Find files': ['uwsm',
                'app',
                '--',
                '/home/xhr1s/.local/bin/desktop-file-search',
                '--notify-errors',
                'menu'],
 'File search': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-file-search-window'],
 'Clipboard history': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-clipboard', 'menu'],
 'Recording controls': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-capture', 'menu'],
 'Presentation mode': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-presentation', 'menu'],
 'Dictation': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-dictation', 'menu'],
 'Speech': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-speech', 'menu'],
 'Backgrounds': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-background-picker'],
 'Agent workspace': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-agent', 'show'],
 # Shows GoOSe at Voice & personality > Character (the agent's openCharacter IPC).
 'Character': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-agent', 'character'],
 'Power': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-power', '--notify-errors', 'menu'],
 'ASUS hardware': ['uwsm', 'app', '--', '/usr/bin/rog-control-center', '--windowed'],
 'Audio': ['uwsm', 'app', '--', 'pavucontrol'],
 # User services only, no root.
 'Restart audio': ['systemctl', '--user', 'restart', 'pipewire', 'pipewire-pulse', 'wireplumber'],
 # The user runs and confirms pacman.
 'System upgrade': ['uwsm', 'app', '--', 'foot', '--hold', '--title', 'System upgrade', '-e', 'sudo', 'pacman', '-Syu'],
 'Network': ['uwsm', 'app', '--', 'foot', '-e', 'nmtui'],
 'Display information': ['uwsm', 'app', '--', 'foot', '--hold', '-e', 'hyprctl', 'monitors', 'all'],
 'Task manager': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-taskmanager'],
 # desktop-lock: GoOSe's lock screen; it runs for as long as the session is locked.
 'Lock screen': ['uwsm', 'app', '--', '/home/xhr1s/.local/bin/desktop-lock']}
GROUPS = [('Desktop',
  'Appearance, the dock and your workspaces',
  'preferences-desktop',
  ['Backgrounds',
   'Bottom bar',
   'Workspaces',
   'Rename workspace',
   'Clear workspace name',
   'Window layout',
   'Saved layouts']),
 ('Hardware',
  'Sound, brightness, power and network',
  'preferences-system',
  ['Audio', 'Restart audio', 'Network', 'Power', 'ASUS hardware', 'Display information']),
 ('Capture & voice',
  'Voices, read-aloud, recording and dictation',
  'camera-photo',
  ['Recording controls', 'Presentation mode', 'Dictation', 'Speech']),
 ('Apps & files',
  'Search and the clipboard',
  'system-file-manager',
  ['Apps, files and actions', 'Find files', 'File search', 'Clipboard history']),
 ('Agent', 'Your desktop agent, its character and shortcuts', 'message-square', ['Agent workspace', 'Character']),
 ('Help',
  'Shortcuts, the task manager and upgrades',
  'help-browser',
  ['Keyboard shortcuts', 'Task manager', 'System upgrade']),
 ('Session', 'Lock this session or sign out', 'system-lock-screen', ['Lock screen', 'Log out'])]

def pick(labels, icons, title, placeholder):
    rows = [label + '\0icon\x1f' + icon for label, icon in zip(labels, icons)]
    result = subprocess.run(['/usr/bin/fuzzel', '--dmenu', '--index', '--only-match',
        '--cache=/dev/null', '--log-level=none', '--log-no-syslog', '--width=62',
        '--lines=9', '--prompt=' + title + '  /  ', '--placeholder=' + placeholder],
        input='\n'.join(rows)+'\n', text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if result.returncode:
        return None
    value = result.stdout.strip()
    return int(value) if value.isascii() and value.isdecimal() and len(value)<4 and int(value)<len(labels) else None

def main():
    while True:
        selected = pick([g[0] + '  ·  ' + g[1] for g in GROUPS], [g[2] for g in GROUPS], 'Settings', 'Find a section…')
        if selected is None:
            return
        title, description, icon, actions = GROUPS[selected]
        choice = pick(['Back to settings'] + actions, ['go-previous'] + [icon]*len(actions), title, 'Find a setting…')
        if choice is None:
            return
        if choice == 0:
            continue
        action = actions[choice-1]
        if action == 'Log out':
            answer = pick(['Stay signed in', 'Log out now'], ['go-previous', 'system-log-out'], 'End session', 'Close your applications first')
            if answer != 1:
                return
            argv = ['uwsm', 'stop']
        else:
            argv = COMMANDS[action]
        os.execvp(argv[0], argv)

if __name__ == '__main__':
    main()
