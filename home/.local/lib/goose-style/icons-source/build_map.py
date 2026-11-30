#!/usr/bin/env python3
"""Snapshot local icon identifiers and build the reviewed Lucide resolver map."""
from __future__ import annotations

import configparser
import json
import os
from pathlib import Path
import re
import shlex

ROOT = Path(__file__).resolve().parent.parent
CANONICAL = set()
CONTEXTS = {'actions', 'apps', 'categories', 'devices', 'emblems', 'mimetypes', 'places', 'status'}
CATEGORY_ORDER = [
    ('webbrowser', 'globe'), ('terminalemulator', 'terminal'), ('game', 'gamepad-2'),
    ('email', 'mail'), ('calendar', 'calendar'), ('3dgraphics', 'box'),
    ('ide', 'code-xml'), ('development', 'code-xml'), ('filemanager', 'folder'),
    ('filetools', 'folder-search'), ('mixer', 'volume-2'), ('audiovideo', 'video'),
    ('audio', 'music'), ('video', 'film'), ('graphics', 'palette'),
    ('texteditor', 'notebook-pen'), ('office', 'file-text'), ('network', 'globe'),
    ('settings', 'settings-2'), ('hardwareSettings', 'cpu'), ('monitor', 'activity'),
    ('system', 'settings-2'), ('utility', 'app-window')]
CATEGORIES = {key.lower(): value for key, value in CATEGORY_ORDER}
EXACT = {
    'document-save': 'save', 'document-save-as': 'save', 'document-new': 'file',
    'document-open': 'folder-open', 'document-preview': 'eye', 'document-print': 'printer',
    'edit-copy': 'copy', 'edit-cut': 'scissors', 'edit-paste': 'clipboard-paste',
    'edit-undo': 'undo-2', 'edit-redo': 'redo-2', 'edit-select-all': 'square-dashed',
    'edit-delete': 'trash', 'edit-clear': 'x', 'draw-freehand': 'pencil',
    'dialog-ok': 'check', 'dialog-apply': 'check', 'dialog-cancel': 'x',
    'dialog-close': 'x', 'process-stop': 'x', 'window-close': 'x',
    'dialog-filters': 'funnel',
    'dialog-information': 'info', 'dialog-warning': 'triangle-alert', 'dialog-error': 'circle-alert',
    'system-lock-screen': 'lock-keyhole', 'system-log-out': 'log-out',
    'system-suspend': 'moon', 'system-hibernate': 'moon', 'system-suspend-hibernate': 'moon',
    'system-shutdown': 'power', 'system-reboot': 'refresh-cw', 'system-run': 'terminal',
    'system-search': 'search', 'utilities-terminal': 'terminal', 'help-browser': 'circle-question-mark',
    'preferences-system': 'settings-2', 'preferences-desktop': 'settings-2',
    'preferences-system-windows': 'layers', 'preferences-desktop-display': 'monitor',
    'preferences-desktop-notification': 'bell', 'preferences-desktop-keyboard-shortcuts': 'keyboard',
    'preferences-system-network': 'network', 'preferences-desktop-wallpaper': 'image',
    'preferences-desktop-theme': 'palette', 'preferences-desktop-font': 'file-text',
    'preferences-desktop-remote-desktop': 'monitor', 'configure': 'settings-2',
    'video-display': 'monitor', 'video-projector': 'presentation', 'camera-photo': 'camera',
    'camera-video': 'video', 'audio-input-microphone': 'mic', 'audio-speakers': 'volume-2',
    'audio-headphones': 'headphones', 'audio-card': 'audio-lines',
    'audio-volume-high': 'volume-2', 'audio-volume-medium': 'volume-1',
    'audio-volume-low': 'volume', 'audio-volume-muted': 'volume-x',
    'media-record': 'circle', 'media-playback-stop': 'square', 'media-playback-start': 'play',
    'media-playback-pause': 'pause', 'media-playback-repeat': 'repeat',
    'media-skip-forward': 'arrow-right', 'media-skip-backward': 'arrow-left',
    'go-previous': 'arrow-left', 'go-next': 'arrow-right', 'go-up': 'arrow-up', 'go-down': 'arrow-down',
    'go-home': 'folder', 'go-jump': 'corner-down-right', 'go-back': 'arrow-left', 'go-forward': 'arrow-right',
    'open-menu': 'ellipsis',
    'pan-start': 'chevron-left', 'pan-end': 'chevron-right',
    'pan-start-symbolic-rtl': 'chevron-right', 'pan-end-symbolic-rtl': 'chevron-left',
    'pan-up': 'chevron-up', 'pan-down': 'chevron-down',
    'view-refresh': 'refresh-cw', 'view-history': 'rotate-ccw-clock', 'view-grid': 'grid-2x2',
    'tab-new': 'plus', 'view-dual': 'columns-2', 'zoom-original': 'square',
    'view-list': 'list', 'view-compact': 'columns-3', 'view-filter': 'funnel',
    'view-filter-rtl': 'funnel', 'view-filter-symbolic-rtl': 'funnel',
    'view-list-details': 'list', 'view-list-icons': 'grid-2x2', 'view-hidden': 'eye-off',
    'view-visible': 'eye', 'view-restore': 'minimize-2', 'view-fullscreen': 'maximize-2',
    'window-maximize': 'maximize-2', 'window-minimize': 'minimize-2', 'window-new': 'app-window',
    'zoom-fit-best': 'maximize-2', 'transform-move': 'move', 'transform-scale': 'maximize-2',
    'list-add': 'plus', 'list-remove': 'x', 'insert-link': 'link', 'insert-image': 'image',
    'user-trash': 'trash', 'user-trash-full': 'trash', 'folder-open': 'folder-open',
    'folder-development': 'folders', 'folder-goose-projects': 'folders',
    'folder-projects': 'folders',
    'computer': 'monitor', 'document-open-recent': 'rotate-ccw-clock',
    'system-file-manager': 'folder', 'text-x-generic': 'file-text', 'application-x-executable': 'app-window',
    'application-default-icon': 'app-window', 'application-x-desktop': 'app-window',
    'application-x-generic': 'app-window', 'applications-other': 'app-window',
    'applications-accessories': 'app-window', 'applications-system': 'settings-2',
    'applications-development': 'code-xml', 'applications-games': 'gamepad-2',
    'applications-graphics': 'palette', 'applications-internet': 'globe',
    'applications-multimedia': 'music', 'applications-office': 'file-text',
    'image-missing': 'app-window', 'gtk-missing-image': 'app-window',
    'weather-clear': 'sun', 'weather-clear-night': 'moon', 'network-wired': 'ethernet-port',
    'network-wireless': 'wifi', 'network-offline': 'wifi-off', 'map-globe': 'map',
    'security-medium': 'shield-check', 'security-high': 'shield-check',
    'preferences-system-privacy': 'shield-check', 'accessories-text-editor': 'notebook-pen',
    'accessories-calculator': 'calculator', 'application-pdf': 'file-text',
    'text-html': 'code-xml', 'text-x-script': 'file-code', 'inode-directory': 'folder',
    'cut': 'scissors', 'paste': 'clipboard-paste', 'undo': 'undo-2', 'redo': 'redo-2',
    'select-all': 'square-dashed', 'compose': 'square-pen', 'nest': 'bird', 'goal': 'target',
    'file-audio': 'music', 'file-video': 'film',
    'close': 'x', 'expand': 'maximize-2', 'compact': 'minimize-2', 'popout': 'external-link',
    'speaker': 'volume-2', 'stop': 'square', 'projects': 'folders', 'skills': 'book-open',
    'agents': 'users', 'tune': 'settings-2', 'goose-mark': 'bird',
    'goose': 'bird', 'gosse': 'bird', 'microphone': 'mic', 'circle-help': 'circle-question-mark',
    'code-2': 'code-xml', 'ethernet': 'ethernet-port', 'history': 'rotate-ccw-clock',
    'smile': 'face-slightly-smiling', 'waves': 'waves-horizontal',
    'pinentry': 'key-round', 'steam': 'gamepad-2', 'satty': 'pencil', 'foot': 'terminal',
    'chromium': 'globe', 'firefox': 'globe', 'zen': 'globe', 'bitwarden': 'shield-check',
    'blender': 'box', 'swayimg': 'image', 'vlc': 'play', 'zed': 'code-xml',
    'io.github.cboxdoerfer.fsearch': 'folder-search', 'org.xfce.thunar': 'folder',
    'org.pulseaudio.pavucontrol': 'volume-2', 'com.github.wwmm.easyeffects': 'audio-lines',
    'org.gnome.evolution-alarm-notify': 'calendar', 'rog-control-center': 'cpu',
    'nm-device-wireless': 'wifi', 'org.quickshell': 'layers', 'hwloc': 'cpu',
    'com.mailgoose.app': 'mail', 'steam_icon_230410': 'gamepad-2',
    # Removable media in Thunar's side pane and notices (the eject names point to the
    # Arcticons goose-eject outline through app-icons.json, see EJECT_NAMES). Disks of every
    # kind use hard-drive; USB sticks use usb; flash cards have no pinned card glyph, so they use
    # hard-drive too (memory-stick reads as RAM); optical media use disc.
    'media-removable': 'usb', 'drive-removable-media-usb': 'usb',
    'drive-removable-media-usb-pendrive': 'usb', 'drive-removable-media-pendrive': 'usb',
    'drive-harddisk-usb': 'hard-drive', 'media-flash': 'hard-drive',
    'media-optical': 'disc'}
# Standard GTK and freedesktop UI names whose Papirus-derived target was app-window or clearly
# wrong. Each key pins itself and its -symbolic / -rtl forms, but only where that name already
# exists in the alias table (no new names are created). Every glyph is pinned in manifest.json.
UI_PINS = {
    'list-remove': 'minus', 'value-increase': 'plus', 'value-decrease': 'minus', 'object-select': 'check', 'emblem-ok': 'check', 'process-working': 'loader-circle',
    'content-loading': 'loader-circle', 'process-completed': 'check', 'process-syncing': 'refresh-cw',
    'process-syncing-down': 'download', 'process-syncing-up': 'upload',
    'view-reveal': 'eye', 'view-conceal': 'eye-off', 'view-private': 'eye-off',
    'view-more': 'ellipsis-vertical', 'view-more-horizontal': 'ellipsis',
    'checkbox-checked': 'check', 'checkbox-mixed': 'minus', 'radio-checked': 'circle-dot', 'radio-mixed': 'minus',
    'changes-prevent': 'lock-keyhole', 'channel-secure': 'lock-keyhole', 'encrypted': 'lock-keyhole',
    'dialog-password': 'key-round', 'avatar-default': 'user-round', 'system-users': 'users',
    'window-restore': 'minimize-2', 'zoom-fit-width': 'maximize-2', 'view-pin': 'pin',
    'view-app-grid': 'grid-2x2', 'view-list-bullet': 'list', 'sidebar-show-right': 'panel-right',
    'media-playlist-repeat': 'repeat', 'media-playback-playing': 'play', 'media-playback-start-rtl': 'play',
    'media-playback-paused': 'pause', 'media-playback-stopped': 'square',
    'input-tablet': 'tablet', 'edit-duplicate': 'copy', 'edit-clear-all': 'eraser', 'document-edit': 'pencil',
    'application-exit': 'log-out', 'software-update-available': 'download', 'system-software-update': 'download',
    'system-software-install': 'download', 'software-update-urgent': 'circle-alert',
    'microphone-sensitivity-muted': 'mic-off', 'microphone-disabled': 'mic-off',
    'microphone-hardware-disabled': 'mic-off', 'microphone-sensitivity-none': 'mic-off',
    'bluetooth-disabled': 'bluetooth-off', 'bluetooth-hardware-disabled': 'bluetooth-off',
    'notification-power': 'power', 'notification-display-brightness': 'sun',
    'notification-display-brightness-full': 'sun', 'notification-display-brightness-high': 'sun',
    'notification-display-brightness-low': 'sun', 'notification-display-brightness-medium': 'sun',
    'notification-display-brightness-off': 'sun',
    'emblem-checked': 'check', 'emblem-default': 'check', 'emblem-success': 'check',
    'emblem-favorite': 'heart', 'emblem-important': 'circle-alert', 'emblem-symbolic-link': 'link',
    'emblem-shared': 'share-2', 'emblem-synchronizing': 'refresh-cw', 'emblem-system': 'settings-2',
    'emblem-readonly': 'lock-keyhole', 'emblem-nowrite': 'lock-keyhole', 'emblem-photos': 'image',
    'emblem-documents': 'file-text',
    # GTK 2 stock names that old apps still ask for.
    'gtk-ok': 'check', 'gtk-apply': 'check', 'gtk-yes': 'check', 'gtk-no': 'x', 'gtk-cancel': 'x',
    'gtk-close': 'x', 'gtk-stop': 'x', 'gtk-clear': 'x', 'gtk-add': 'plus', 'gtk-remove': 'minus',
    'gtk-save': 'save', 'gtk-save-as': 'save', 'gtk-floppy': 'save', 'gtk-open': 'folder-open',
    'gtk-new': 'file', 'gtk-file': 'file', 'gtk-copy': 'copy', 'gtk-cut': 'scissors',
    'gtk-paste': 'clipboard-paste', 'gtk-quit': 'log-out', 'gtk-home': 'folder', 'gtk-edit': 'pencil',
    'gtk-execute': 'play', 'gtk-about': 'info', 'gtk-select-all': 'square-dashed',
    'gtk-properties': 'settings-2', 'gtk-index': 'list', 'gtk-cdrom': 'disc', 'gtk-zoom-fit': 'maximize-2',
    'gtk-fullscreen': 'maximize-2', 'gtk-leave-fullscreen': 'minimize-2',
    'gtk-go-up': 'arrow-up', 'gtk-go-down': 'arrow-down', 'gtk-go-back-ltr': 'arrow-left',
    'gtk-go-back-rtl': 'arrow-right', 'gtk-go-forward-ltr': 'arrow-right', 'gtk-go-forward-rtl': 'arrow-left',
    'gtk-media-play-ltr': 'play', 'gtk-media-pause': 'pause', 'gtk-media-stop': 'square',
    'gtk-media-record': 'circle', 'gtk-dialog-warning': 'triangle-alert',
    # Names that showed app-window or a wrong glyph because their Lucide glyph was not pinned yet
    # (the 2026-10-17 glyph round pinned 49 more; see README.md).
    'starred': 'star', 'non-starred': 'star', 'semi-starred': 'star-half',
    'call-start': 'phone', 'call-stop': 'phone-off', 'call-incoming': 'phone-incoming',
    'call-outgoing': 'phone-outgoing', 'call-missed': 'phone-missed',
    'changes-allow': 'lock-open', 'channel-insecure': 'lock-open',
    'bookmark-new': 'bookmark-plus', 'bookmark-new-list': 'bookmark-plus', 'bookmark_add': 'bookmark-plus',
    'bookmarks_list_add': 'bookmark-plus', 'stock_add-bookmark': 'bookmark-plus',
    'bookmarks': 'bookmark', 'bookmark-edit': 'bookmark',
    'bookmark-remove': 'bookmark', 'bookmark-toolbar': 'bookmark', 'bookmarks-bookmarked': 'bookmark',
    'bookmarks-organize': 'bookmark', 'ephy-bookmarks': 'bookmark',
    'face-smile': 'face-slightly-smiling', 'emoji-recent': 'clock', 'emoji-people': 'face-slightly-smiling',
    'emoji-body': 'hand', 'emoji-nature': 'leaf', 'emoji-food': 'apple', 'emoji-travel': 'plane',
    'emoji-activities': 'trophy', 'emoji-objects': 'lightbulb', 'emoji-symbols': 'heart', 'emoji-flags': 'flag',
    'format-text-bold': 'bold', 'format-text-italic': 'italic', 'format-text-underline': 'underline',
    'format-text-strikethrough': 'strikethrough',
    'format-justify-left': 'text-align-start', 'format-justify-center': 'text-align-center',
    'format-justify-right': 'text-align-end', 'format-justify-fill': 'text-align-justify',
    'format-indent-more': 'list-indent-increase', 'format-indent-less': 'list-indent-decrease',
    'media-playlist-shuffle': 'shuffle', 'media-playlist-repeat-song': 'repeat-1',
    'media-seek-forward': 'fast-forward', 'media-seek-backward': 'rewind',
    'media-skip-forward': 'skip-forward', 'media-skip-backward': 'skip-back',
    'go-top': 'arrow-up-to-line', 'go-bottom': 'arrow-down-to-line',
    'go-first': 'arrow-left-to-line', 'go-last': 'arrow-right-to-line',
    'view-sort-ascending': 'arrow-up-narrow-wide', 'view-sort-descending': 'arrow-down-wide-narrow',
    'sidebar-show': 'panel-left',
    'weather-few-clouds': 'cloud-sun', 'weather-overcast': 'cloud', 'weather-showers': 'cloud-rain',
    'weather-showers-scattered': 'cloud-rain', 'weather-snow': 'cloud-snow', 'weather-storm': 'cloud-lightning',
    'weather-fog': 'cloud-fog',
    'object-rotate-right': 'rotate-cw',
    'object-flip-horizontal': 'square-split-horizontal', 'object-flip-vertical': 'square-split-vertical',
    'airplane-mode': 'plane', 'tools-check-spelling': 'spell-check',
    'input-mouse': 'mouse', 'input-touchpad': 'touchpad'}
# Right-to-left twins that point the other way. UI_PINS applies one glyph to every variant of a name;
# these base names then give their -rtl forms the mirrored glyph (the indent glyphs have no mirrored twin; the sidebar moves to the right).
UI_PINS_RTL = {
    'media-seek-forward': 'rewind', 'media-seek-backward': 'fast-forward',
    'media-skip-forward': 'skip-back', 'media-skip-backward': 'skip-forward',
    'go-first': 'arrow-right-to-line', 'go-last': 'arrow-left-to-line', 'sidebar-show': 'panel-right'}
UI_PIN_RTL_VARIANTS = ('-rtl', '-symbolic-rtl', '-rtl-symbolic')
# Families that share a spelling. The first matching pattern wins.
UI_PIN_PATTERNS = [
    (r'^network-wireless-(?:secure-)?signal-', 'wifi'),
    (r'^network-cellular-(?:signal|secure-signal)-', 'signal'),
    (r'^(?:notification-)?display-brightness-', 'sun'),
    (r'^battery-level-(?:0|10|20|30)(?:-charged)?-symbolic$', 'battery-low'),
    (r'^battery-level-(?:40|50|60|70)(?:-charged)?-symbolic$', 'battery-medium'),
    (r'^battery-level-(?:80|90|100)(?:-charged)?-symbolic$', 'battery-full')]
UI_PIN_VARIANTS = ('', '-symbolic', '-rtl', '-symbolic-rtl', '-rtl-symbolic')


def ui_pins(names):
    """Return {name: glyph} for the names in `names` that a UI pin covers."""
    exact = {base + suffix: glyph for base, glyph in UI_PINS.items() for suffix in UI_PIN_VARIANTS}
    exact.update({base + suffix: glyph for base, glyph in UI_PINS_RTL.items() for suffix in UI_PIN_RTL_VARIANTS})
    pinned = {}
    for name in names:
        if name in exact:
            pinned[name] = exact[name]
            continue
        for pattern, glyph in UI_PIN_PATTERNS:
            if re.search(pattern, name):
                pinned[name] = glyph
                break
    return pinned


APP_EXACT = {
    'avahi-discover': 'network', 'bssh': 'network', 'bvnc': 'monitor',
    'cartes-geo-handler': 'map', 'google-maps-geo-handler': 'map',
    'openstreetmap-geo-handler': 'map', 'wheelmap-geo-handler': 'map',
    'chromium': 'globe', 'zen': 'globe', 'userapp-zen-x1q1v3': 'globe',
    'com.github.wwmm.easyeffects': 'audio-lines', 'dev.zed.zed': 'code-xml',
    'foot': 'terminal', 'footclient': 'terminal', 'foot-server': 'terminal',
    'gcr-viewer': 'shield-check', 'gcr-prompter': 'key-round', 'org.gnupg.pinentry-qt': 'key-round',
    'io.github.cboxdoerfer.fsearch': 'folder-search', 'lstopo': 'cpu',
    'nm-applet': 'wifi', 'nm-connection-editor': 'network', 'org.freedesktop.xwayland': 'monitor',
    'org.gnome.evolution-alarm-notify': 'calendar', 'org.gnome.zenity': 'rectangle-ellipsis',
    'org.gnome.evolution-data-server.oauth2-handler': 'key-round',
    'org.opengamingcollective.rog-control-center': 'cpu', 'org.pulseaudio.pavucontrol': 'volume-2',
    'org.quickshell': 'layers', 'qv4l2': 'camera', 'qvidcap': 'video', 'satty': 'pencil',
    'steam': 'gamepad-2', 'warframe': 'gamepad-2', 'swayimg': 'image',
    'thunar': 'folder', 'thunar-bulk-rename': 'pencil', 'thunar-settings': 'settings-2',
    'uuctl': 'settings-2', 'vlc': 'play', 'xdg-desktop-portal-gtk': 'app-window',
    'xfce4-about': 'info', 'bitwarden': 'shield-check', 'blender-local': 'box',
    'chrome-gdfaincndogidkdcdkhapmbffkckdkhn-default': 'message-square',
    'chrome-hnpfjngllnobngcgfapefoaidbinmjnm-default': 'message-circle',
    'claude-code-url-handler': 'message-square', 'com.mailgoose.app': 'mail',
    'desktop-command-menu': 'grid-2x2', 'desktop-file-search': 'folder-search',
    'desktop-hotkey-guide': 'keyboard', 'ember-calendar': 'calendar', 'goose-notes': 'notebook-pen',
    'goose-settings': 'settings-2', 'goose-taskmanager': 'activity', 'goose-task-manager': 'activity',
    'task-manager': 'activity', 'xhr1s-admin': 'terminal', 'xhr1s-projects': 'folders'}
RULES = [
    (r'^(?:goose|goose-mark)$', 'bird'),
    (r'(?:steam|gamepad|joystick|games|warframe|lutris|gaming)', 'gamepad-2'),
    (r'(?:chromium|chrome|firefox|web-browser|browser|brave|vivaldi|opera)', 'globe'),
    (r'(?:terminal|konsole|xterm|alacritty|kitty|wezterm|foot)', 'terminal'),
    (r'(?:bitwarden|password|security|shield|keyring|seahorse|keepass)', 'shield-check'),
    (r'(?:calendar|appointment|date|event)', 'calendar'),
    (r'(?:mail|email|evolution|thunderbird)', 'mail'),
    (r'(?:chat|message|whatsapp|telegram|signal|discord)', 'message-circle'),
    (r'(?:code|development|developer|programming|editor-ide|visual-studio|zed)', 'code-xml'),
    (r'(?:bluetooth)', 'bluetooth'), (r'(?:printer|print)', 'printer'),
    (r'(?:battery).*(?:charging)', 'battery-charging'),
    (r'(?:battery).*(?:caution|low|empty|0[0-9])', 'battery-low'),
    (r'(?:battery)', 'battery'), (r'(?:wifi|wireless).*(?:off|disconnected|disabled)', 'wifi-off'),
    (r'(?:wifi|wireless|wlan)', 'wifi'), (r'(?:network|ethernet|wired)', 'network'),
    (r'(?:microphone|mic-)', 'mic'), (r'(?:volume).*(?:mute|off|zero)', 'volume-x'),
    (r'(?:volume|speaker|mixer)', 'volume-2'), (r'(?:headphone|headset)', 'headphones'),
    (r'^(?:audio|music|multimedia)|(?:rhythmbox|audacity|spotify)', 'music'),
    (r'^(?:video|movie|film)|(?:vlc|totem|mpv)', 'film'),
    (r'^(?:image|photo|picture)|(?:gimp|inkscape|swayimg|gwenview)', 'image'),
    (r'(?:camera|webcam)', 'camera'), (r'(?:notification|bell|alarm)', 'bell'),
    (r'(?:folder).*(?:open)', 'folder-open'), (r'^(?:folder|user-home|inode-directory)', 'folder'),
    (r'(?:trash|delete|recycle)', 'trash'), (r'(?:archive|compressed|zip|tar|rar)', 'archive'),
    (r'^(?:text|document|application-pdf|application-msword)', 'file-text'),
    (r'^(?:application-x-|application-vnd-|application-)', 'file'),
    (r'(?:text-editor|notepad|notes|notebook|gedit|kate)', 'notebook-pen'),
    (r'(?:display|monitor|screen)', 'monitor'), (r'(?:keyboard|input-keyboard)', 'keyboard'),
    (r'(?:preferences|settings|configure|control-center)', 'settings-2'),
    (r'(?:calculator)', 'calculator'), (r'(?:hardware|cpu|processor|chip)', 'cpu'),
    (r'(?:hard-drive|disk|drive)', 'hard-drive'), (r'(?:usb)', 'usb'),
    (r'(?:help|question)', 'circle-question-mark'), (r'(?:information|info)', 'info'),
    (r'(?:warning|alert|error)', 'circle-alert'), (r'(?:search|find)', 'search'),
    (r'(?:lock)', 'lock-keyhole'), (r'(?:refresh|reload|reboot)', 'refresh-cw'),
    (r'(?:power|shutdown)', 'power'), (r'(?:suspend|hibernate|sleep|night)', 'moon'),
    (r'(?:weather-clear|sun|brightness)', 'sun')]
# Eject names the Arcticons overlay (app-icons.json) points at goose-eject. They are specific
# pins, so they must not land in generic_aliases (which defer to app and category context).
EJECT_NAMES = {'media-eject', 'media-eject-symbolic', 'player-eject', 'player_eject', 'nemo-eject',
               'udiskie-eject', 'notification-device-eject'}
GENERIC = {'app-window', 'application-x-executable', 'application-x-desktop',
           'application-default-icon', 'application-x-generic', 'text-x-generic',
           'image-missing', 'gtk-missing-image', 'system-run', 'system-search',
           'utilities-terminal', 'accessories-text-editor'}


def identifier(value):
    return re.sub(r'\.(?:svg|png|xpm|jpg|jpeg|webp|ico|desktop)$', '', str(value).replace('\\', '/').rsplit('/', 1)[-1], flags=re.I).strip().lower()


def semantic(name, context='apps'):
    key = identifier(name).removesuffix('-symbolic')
    if key in CANONICAL:
        return key
    if key in EXACT:
        return EXACT[key]
    if key.startswith('steam_icon_'):
        return 'gamepad-2'
    for pattern, canonical in RULES:
        if re.search(pattern, key):
            return canonical
    if context == 'mimetypes':
        return 'file'
    if context == 'places':
        return 'folder'
    return 'app-window'


def main():
    global CANONICAL
    manifest = json.loads((ROOT / 'icons-source/manifest.json').read_text())
    canonical = manifest['names']
    CANONICAL = set(canonical)
    contexts = {}
    for theme in ('Papirus', 'Papirus-Dark'):
        for directory, _, files in os.walk('/usr/share/icons/' + theme, followlinks=True):
            parts = Path(directory).parts
            context = next((part for part in reversed(parts) if part in CONTEXTS), 'apps')
            for filename in files:
                if filename.endswith(('.svg', '.png', '.xpm')):
                    name = filename.rsplit('.', 1)[0]
                    contexts.setdefault(name, context)
    aliases = {name: semantic(name, context) for name, context in sorted(contexts.items())}
    aliases.update(EXACT)
    aliases.update(ui_pins(aliases))
    # Explicit folder aliases serve clients that honor custom directory icons.
    # Arcticons overrides these aliases at rebuild time.
    for name in ('folder-goose-projects', 'folder-notes', 'folder-records', 'folder-archive'):
        contexts[name] = 'places'
    # Papirus has no plain drive-harddisk-usb or drive-removable-media-pendrive; they are EXACT pins,
    # so file them with the drives.
    contexts.setdefault('drive-harddisk-usb', 'devices')
    contexts.setdefault('drive-removable-media-pendrive', 'devices')
    entries = {}
    data_dirs = [Path(value) for value in os.environ.get('XDG_DATA_DIRS', '/usr/local/share:/usr/share').split(':') if value]
    data_home = Path(os.environ.get('XDG_DATA_HOME', str(ROOT.parents[2] / '.local/share')))
    for directory in [root / 'applications' for root in reversed(data_dirs)] + [data_home / 'applications']:
        for path in sorted(directory.rglob('*.desktop')):
            parser = configparser.ConfigParser(interpolation=None, strict=False)
            try:
                parser.read(path, encoding='utf-8')
                entry = dict(parser['Desktop Entry'])
            except (configparser.Error, KeyError):
                continue
            desktop_id = str(path.relative_to(directory)).removesuffix('.desktop').replace('/', '-')
            entries[desktop_id] = entry
    apps = dict(APP_EXACT)
    inventory = []
    icon_targets = {}
    for desktop_id, entry in sorted(entries.items()):
        categories = [part.lower() for part in entry.get('categories', '').split(';') if part]
        icon = entry.get('icon', '')
        name = entry.get('name', desktop_id)
        chosen = APP_EXACT.get(desktop_id.lower())
        if chosen is None and icon:
            candidate = semantic(icon)
            if candidate != 'app-window':
                chosen = candidate
        if chosen is None:
            chosen = next((value for key, value in CATEGORY_ORDER if key.lower() in categories), 'app-window')
        try:
            command = shlex.split(entry.get('exec', ''))
        except ValueError:
            command = []
        ids = [desktop_id, name, entry.get('startupwmclass', '')]
        if command and command[0] != 'env':
            ids.append(Path(command[0]).name)
        if icon:
            ids.append(identifier(icon))
            icon_targets.setdefault(identifier(icon), set()).add(chosen)
        for value in ids:
            if value:
                apps.setdefault(identifier(value), chosen)
        # App IDs and icon basenames also exist in the native theme. Shared
        # generic icon names retain their action meaning and defer in resolve().
        for value in (desktop_id, identifier(icon)):
            if value and value not in aliases and re.fullmatch(r'[A-Za-z0-9_.+-]+', value):
                aliases[value] = chosen
                contexts[value] = 'apps'
        aliases[desktop_id] = chosen
        if icon and identifier(icon) not in GENERIC and not identifier(icon).startswith(('applications-', 'preferences-')):
            if aliases.get(identifier(icon), 'app-window') == 'app-window':
                aliases[identifier(icon)] = chosen
        inventory.append({'id': desktop_id, 'name': name, 'icon': icon,
                          'categories': categories, 'wm_class': entry.get('startupwmclass', ''),
                          'canonical': chosen})
    for name in canonical:
        aliases.pop(name, None)
    shared_icons = {name for name, targets in icon_targets.items() if len(targets) > 1}
    for name in shared_icons:
        if name not in CANONICAL:
            aliases[name] = semantic(name)
    pins = ui_pins(aliases)
    aliases.update(pins)  # the shared-icon pass above must not undo a pin
    UI_PINNED = set(pins)
    generic = sorted(name for name, value in aliases.items()
                     if name not in EJECT_NAMES and name not in UI_PINNED and (value == 'app-window' or identifier(name).removesuffix('-symbolic') in GENERIC
                     or identifier(name).removesuffix('-symbolic') in shared_icons
                     or identifier(name).startswith(('applications-', 'preferences-'))))
    data = {'schema_version': 1, 'tag': manifest['tag'], 'commit': manifest['commit'],
            'canonical': canonical, 'aliases': dict(sorted(aliases.items())),
            'apps': dict(sorted(apps.items())), 'categories': CATEGORIES,
            'app_patterns': [{'pattern': '^steam_(?:app|icon)_[0-9]+$', 'canonical': 'gamepad-2'}],
            'category_order': [key.lower() for key, _ in CATEGORY_ORDER],
            'generic_aliases': generic, 'contexts': dict(sorted(contexts.items()))}
    targets = set(data['aliases'].values()) | set(data['apps'].values()) | set(data['categories'].values())
    assert targets <= set(canonical), sorted(targets - set(canonical))
    (ROOT / 'lucide-map.json').write_text(json.dumps(data, indent=2, sort_keys=True) + '\n')
    snapshot = {'desktop_entries': inventory, 'papirus_alias_count': len(contexts),
                'papirus_contexts': dict(sorted(contexts.items()))}
    (ROOT / 'icons-source/inventory.json').write_text(json.dumps(snapshot, indent=2, sort_keys=True) + '\n')
    print(f'Mapped {len(canonical)} canonical icons, {len(aliases)} aliases and {len(entries)} desktop entries.')


if __name__ == '__main__':
    main()
