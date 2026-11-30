#!/usr/bin/python3
"""Guarded dictation delivery; no recording, transcription or command parsing.

Automatic insertion is opt-in at the call site and never changes focus. Explicit
preview Paste can refocus the original target. Agent delivery stays explicit.
Metadata contains no window title or clipboard data.
"""

from __future__ import annotations

from collections.abc import Callable
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import time
import unicodedata
import uuid


MAX_TEXT_CHARS = 8000
MAX_TEXT_BYTES = 32768
HYPRCTL = "/usr/bin/hyprctl"
WL_COPY = "/usr/bin/wl-copy"
UWSM = "/usr/bin/uwsm"
HOME = Path.home()
WORKSPACE_HELPER = HOME / ".local/bin/desktop-agent"
AGENT_UI = HOME / "goose-agent/ui/main.qml"
CLASS_RE = re.compile(r"[A-Za-z0-9_.-]{1,160}\Z")
ADDRESS_RE = re.compile(r"0x[0-9a-f]{1,24}\Z")
INSTANCE_RE = re.compile(r"[A-Za-z0-9_.-]{1,200}\Z")
TASK_RE = re.compile(r"[0-9a-f]{32}\Z")
TERMINALS = frozenset({
    "foot", "footclient", "kitty", "alacritty", "org.wezfurlong.wezterm",
    "com.mitchellh.ghostty", "org.gnome.terminal", "gnome-terminal-server",
    "konsole", "org.kde.konsole",
})
TEXT_APPS = frozenset({
    "zen", "zen-browser", "firefox", "org.mozilla.firefox", "chromium",
    "chromium-browser", "google-chrome", "google-chrome-stable", "brave-browser",
    "code", "code-oss", "vscodium", "codium", "dev.zed.zed", "zed",
    "org.gnome.texteditor", "org.gnome.gedit", "gedit", "org.kde.kate", "kate",
    "org.kde.kwrite", "kwrite", "mousepad", "xed", "pluma", "leafpad",
    "libreoffice-writer", "libreoffice-calc", "libreoffice-impress", "obsidian",
})


class DeliveryError(Exception):
    """Fixed, privacy-safe feedback suitable for the preview window."""


def _validate_text(text: str, *, terminal: bool = False) -> str:
    if not isinstance(text, str) or not text.strip():
        raise DeliveryError("There is no text to deliver.")
    try:
        size = len(text.encode("utf-8", errors="strict"))
    except UnicodeError:
        raise DeliveryError("The text contains unsupported characters.") from None
    if len(text) > MAX_TEXT_CHARS or size > MAX_TEXT_BYTES:
        raise DeliveryError("Shorten the text to 8,000 characters before delivering it.")
    if terminal and any(unicodedata.category(c) in {"Cc", "Cs", "Zl", "Zp"} for c in text):
        raise DeliveryError("Terminal paste accepts one line without control characters. Edit it or use Copy and paste manually.")
    if any(unicodedata.category(c) in {"Cc", "Cs"} and c not in "\n\t" for c in text):
        raise DeliveryError("Remove unsupported control characters before delivering the text.")
    return text


def _lua(script: str) -> str:
    try:
        result = subprocess.run(
            [HYPRCTL, "repl", script], stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            check=False, timeout=3, text=True, encoding="utf-8", errors="strict",
        )
    except (OSError, subprocess.TimeoutExpired, UnicodeError):
        raise DeliveryError("The desktop could not verify the target window. Use Copy instead.") from None
    answer = result.stdout.strip()
    if result.returncode != 0 or len(answer) > 2048 or not answer.startswith("DICTATION:"):
        raise DeliveryError("The desktop could not verify the target window. Use Copy instead.")
    return answer[len("DICTATION:"):]


def _process_start(pid: int) -> int | None:
    try:
        path = Path(f"/proc/{pid}/stat")
        if path.stat().st_uid != os.getuid():
            return None
        # comm can contain spaces or ')'; starttime is field 22.
        raw = path.read_text()
        return int(raw.rsplit(")", 1)[1].split()[19])
    except (OSError, ValueError, IndexError):
        return None


CAPTURE_LUA = r'''
local w = hl.get_active_window()
if not w or not w.workspace or not w.monitor then return "DICTATION:none" end
local cls = w.class or ""
if #cls == 0 or #cls > 160 or not cls:match("^[%w%._%-]+$") then return "DICTATION:unsupported" end
local function b(v) if v then return "1" else return "0" end end
return "DICTATION:" .. table.concat({
    w.address, tostring(w.stable_id), tostring(w.pid), cls,
    tostring(w.workspace.id), tostring(w.monitor.id),
    b(w.mapped), b(w.hidden), b(w.visible), b(w.accepts_input),
    b(w.xwayland), tostring(w.fullscreen), b(w.workspace.has_fullscreen),
    b(w.workspace.visible)
}, "|")
'''


def _unavailable(reason: str, **metadata) -> dict:
    return {"version": 1, **metadata, "paste_available": False, "paste_reason": reason}


def capture_target() -> dict:
    """Remember only the focused window's identity; failures never block recording."""
    try:
        instance = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "")
        if not INSTANCE_RE.fullmatch(instance):
            return _unavailable("No supported desktop session; use Copy.")
        fields = _lua(CAPTURE_LUA).split("|")
        if len(fields) != 14:
            return _unavailable("No supported text window was focused; use Copy.")
        address, stable, pid, app_class, workspace, monitor = fields[:6]
        if not ADDRESS_RE.fullmatch(address) or not CLASS_RE.fullmatch(app_class):
            return _unavailable("No supported text window was focused; use Copy.")
        stable, pid, workspace, monitor = map(int, (stable, pid, workspace, monitor))
        if not (stable > 0 and pid > 0 and -2**31 < workspace < 2**31 and 0 <= monitor < 2**31):
            return _unavailable("No supported text window was focused; use Copy.")
        if any(v not in {"0", "1"} for i, v in enumerate(fields[6:]) if i != 5):
            return _unavailable("The desktop could not verify the window; use Copy.")
        process_start = _process_start(pid)
        if process_start is None:
            return _unavailable("The original app could not be verified; use Copy.", **{"class": app_class})
        metadata = {"version": 1, "address": address, "stable_id": stable,
                    "pid": pid, "process_start": process_start, "class": app_class,
                    "workspace": workspace, "monitor": monitor, "instance": instance}
        if app_class.lower() not in TEXT_APPS | TERMINALS:
            return _unavailable("Automatic paste is unavailable for this app; use Copy.", **metadata)
        # XWayland's shared keyboard seat has weaker per-window delivery semantics.
        if fields[10] == "1":
            return _unavailable("Use Copy for this XWayland window.", **metadata)
        if fields[11] != "0" or fields[12] == "1":
            return _unavailable("Leave fullscreen before starting dictation, or use Copy.", **metadata)
        if fields[6:10] != ["1", "0", "1", "1"] or fields[13] != "1":
            return _unavailable("The original app is not available for typing; use Copy.", **metadata)
        return {**metadata, "paste_available": True, "paste_reason": ""}
    except (DeliveryError, ValueError, TypeError):
        return _unavailable("The desktop could not verify the target window; use Copy.")


def _validate_target(target: dict) -> dict:
    if not isinstance(target, dict) or target.get("paste_available") is not True:
        raise DeliveryError("Automatic paste is unavailable for the original app. Use Copy instead.")
    for name, pattern in (("address", ADDRESS_RE), ("class", CLASS_RE), ("instance", INSTANCE_RE)):
        if not isinstance(target.get(name), str) or not pattern.fullmatch(target[name]):
            raise DeliveryError("The original window could not be verified. Use Copy instead.")
    if target["class"].lower() not in TEXT_APPS | TERMINALS:
        raise DeliveryError("Automatic paste is unavailable for the original app. Use Copy instead.")
    for name in ("stable_id", "pid", "process_start", "workspace", "monitor"):
        if type(target.get(name)) is not int or abs(target[name]) >= 2**63:
            raise DeliveryError("The original window could not be verified. Use Copy instead.")
    if any(target[name] <= 0 for name in ("stable_id", "pid", "process_start")) or target["monitor"] < 0:
        raise DeliveryError("The original window could not be verified. Use Copy instead.")
    if target["instance"] != os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        raise DeliveryError("The desktop session changed. Use Copy instead.")
    if _process_start(target["pid"]) != target["process_start"]:
        raise DeliveryError("The original app has closed or restarted. Use Copy instead.")
    return target


def _paste_lua(target: dict, *, deliver: bool, automatic: bool = False) -> str:
    # All interpolated fields are validated ASCII strings/integers. Text is NEVER
    # part of a command, Lua expression, filename, environment variable or argv.
    script = '''
local w = hl.get_window("address:%s")
if not w or w.stable_id ~= %d or w.pid ~= %d or w.class ~= %s then return "DICTATION:gone" end
if not w.mapped or w.hidden or not w.visible or not w.accepts_input or w.xwayland then return "DICTATION:unavailable" end
if not w.workspace or not w.monitor or w.workspace.id ~= %d or w.monitor.id ~= %d then return "DICTATION:moved" end
if not w.workspace.visible or w.fullscreen ~= 0 or w.workspace.has_fullscreen then return "DICTATION:fullscreen" end
''' % (target["address"], target["stable_id"], target["pid"], json.dumps(target["class"]),
       target["workspace"], target["monitor"])
    if automatic:
        # Also required during preflight, before replacing the clipboard. The
        # final transaction repeats this immediately before the targeted chord.
        script += '\nif hl.get_active_window() ~= w then return "DICTATION:focus" end\n'
    if not deliver:
        return script + 'return "DICTATION:ready"'
    mods = "CTRL SHIFT" if target["class"].lower() in TERMINALS else "CTRL"
    if not automatic:
        script += '''
local f = hl.dispatch(hl.dsp.focus({window = w}))
if type(f) ~= "table" or f.ok ~= true or hl.get_active_window() ~= w then return "DICTATION:focus" end
'''
    return script + '''
-- Targeting the validated window avoids an inter-process focus race. Both events
-- run in this compositor transaction. No Enter/Return or typed text is sent.
local down = hl.dispatch(hl.dsp.send_key_state({mods = "%s", key = "v", state = "down", window = w}))
local up = hl.dispatch(hl.dsp.send_key_state({mods = "%s", key = "v", state = "up", window = w}))
if type(down) ~= "table" or down.ok ~= true or type(up) ~= "table" or up.ok ~= true then return "DICTATION:key" end
return "DICTATION:sent"
''' % (mods, mods)


def copy_text(text: str) -> dict:
    """Replace the clipboard with approved text, marked sensitive, via stdin."""
    _validate_text(text)
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    try:
        info = runtime.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise OSError("Invalid runtime directory")
        result = subprocess.run(
            [UWSM, "app", "-t", "scope", "-s", "b", "-a", "dictation-clipboard",
             "-d", "Dictation clipboard", "-S", "both", "--",
             WL_COPY, "--sensitive", "--type", "text/plain;charset=utf-8"],
            input=text.encode("utf-8"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            timeout=5, check=False, env=dict(os.environ, TMPDIR=str(runtime)),
        )
        if result.returncode != 0:
            raise OSError("Copy failed")
    except (OSError, subprocess.TimeoutExpired):
        raise DeliveryError("Could not copy the text. The preview is still available.") from None
    return {"copied": True, "message": "Copied. Clipboard history skips this text."}


def paste_text(text: str, target: dict, *, automatic: bool = False,
               cancel_check: Callable[[], bool] | None = None) -> dict:
    """Paste into the original target; automatic mode must never refocus it.

    The caller must keep/open a preview on error. Explicit mode follows the
    named-target Paste action; automatic mode follows the user's saved setting.
    Neither mode sends Enter or submits an agent request.
    """
    def cancelled() -> bool:
        if not automatic or cancel_check is None:
            return False
        try:
            return bool(cancel_check())
        except Exception:
            # If the controller cannot establish the job is still live, stop.
            return True

    _validate_target(target)
    _validate_text(text, terminal=target["class"].lower() in TERMINALS)
    if _lua(_paste_lua(target, deliver=False, automatic=automatic)) != "ready":
        if automatic:
            raise DeliveryError("Automatic insertion paused because the original window is no longer ready or focused. Review the text before pasting.")
        raise DeliveryError("The original window is no longer ready. Use Copy instead.")
    if cancelled():
        raise DeliveryError("Automatic insertion was cancelled. Review the text before pasting.")
    copy_text(text)
    try:
        # Clipboard offers are asynchronous. Recheck identity and visibility in
        # the SAME compositor transaction that verifies focus (automatic) or
        # refocuses the original window (explicit), then sends the chord.
        _validate_target(target)
        if cancelled():
            raise DeliveryError("Automatic insertion was cancelled.")
        answer = _lua(_paste_lua(target, deliver=True, automatic=automatic))
        if answer != "sent":
            raise DeliveryError("Paste could not reach the original app. The text is copied; paste it manually.")
    except DeliveryError:
        if automatic:
            raise DeliveryError("Automatic insertion stopped before completion. The text is copied; review it before pasting.") from None
        raise DeliveryError("Paste could not reach the original app. The text is copied; paste it manually.") from None
    return {"copied": True, "shortcut_sent": True,
            "message": "Paste shortcut sent to the original app. Enter was not pressed."}


def _goose_request(method, params, timeout=120):
    result = subprocess.run([str(HOME / '.local/bin/goose-agentctl'), '_request'],
                            input=json.dumps({'method': method, 'params': params}),
                            text=True, capture_output=True, timeout=timeout)
    value = json.loads(result.stdout)
    if result.returncode or 'error' in value:
        raise DeliveryError('GoOSe did not confirm receipt. Check the conversation before retrying; the same recording identity is retained.')
    return value


# Why a voice question is not recorded when GoOSe's window cannot be asked which conversation it shows.
CONVERSATION_UNKNOWN = "GoOSe didn't report which conversation is open. Try the voice shortcut again."


def agent_ui_pids() -> list[int]:
    """The pids of the running agent UI: the Quickshell instances whose config file is exactly
    AGENT_UI (symlinks resolved) in `quickshell list --all --json`. Quickshell's own lookup by
    path (`ipc --path`) goes through an index that can name another config's instance (it has
    answered for the wallpaper), so it is not used. [] when none runs. A listing that can't be
    read raises DeliveryError: a voice question must not take "nothing runs" for an answer and
    start a conversation of its own beside the one the user has open."""
    try:
        result = subprocess.run(
            ['/usr/bin/quickshell', 'list', '--all', '--json'],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, timeout=3, check=False,
        )
    except FileNotFoundError:
        return []                       # no Quickshell, so no agent UI either
    except (OSError, subprocess.SubprocessError):
        raise DeliveryError(CONVERSATION_UNKNOWN) from None
    # With nothing running, Quickshell 0.3 says so in text (exit 0) instead of printing [].
    if 'No running instances' in (result.stdout or '') + (result.stderr or ''):
        return []
    try:
        listed = json.loads(result.stdout) if not result.returncode else None
    except ValueError:
        listed = None
    if not isinstance(listed, list):
        raise DeliveryError(CONVERSATION_UNKNOWN)
    wanted = os.path.realpath(AGENT_UI)
    return [item['pid'] for item in listed
            if isinstance(item, dict) and type(item.get('pid')) is int and item['pid'] > 0
            and isinstance(item.get('config_path'), str) and os.path.isabs(item['config_path'])
            and os.path.realpath(item['config_path']) == wanted]


def selected_agent_conversation() -> str | None:
    """Read the selected GoOSe conversation without showing or focusing its UI.

    The popout's conversation when one is open, else the sidebar's. None starts a fresh GoOSe
    conversation, and only when GoOSe's window is not running or has nothing selected. A window that
    runs but does not report its conversation (it is slow, still starting, or too old to know the
    call) raises DeliveryError instead: the question would otherwise start a new conversation
    where the user is looking at another, silently.
    """
    pids = agent_ui_pids()
    if not pids:
        return None
    try:
        result = subprocess.run(
            ['/usr/bin/quickshell', 'ipc', '--pid', str(pids[0]), 'call', 'agent', 'state'],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, timeout=3, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        raise DeliveryError(CONVERSATION_UNKNOWN) from None
    if result.stdout.strip().startswith('No instance found'):
        return None                     # it exited after the listing: there is no agent UI to ask
    # Quickshell 0.3 answers an unknown target ("Target not found.") or function with exit status 0.
    if result.returncode or len(result.stdout) > 4096:
        raise DeliveryError(CONVERSATION_UNKNOWN)
    try:
        state = json.loads(result.stdout)
    except ValueError:
        raise DeliveryError(CONVERSATION_UNKNOWN) from None
    if not isinstance(state, dict):
        raise DeliveryError(CONVERSATION_UNKNOWN)
    if state.get('restoringSelection'):
        raise DeliveryError('GoOSe is changing conversations. Try the voice shortcut again.')
    conversation = (state.get('popoutConversation') if state.get('popout') else None) or state.get('selected')
    if conversation in (None, ''):
        return None
    if not isinstance(conversation, str) or not TASK_RE.fullmatch(conversation):
        raise DeliveryError('GoOSe selected an invalid conversation. Try the voice shortcut again.')
    return conversation


# A voice question with no conversation selected continues the last voice conversation when that was less than
# this long ago (the service decides, VOICE_RECENT_WINDOW; this is its check of the answer). The lookup is
# short: it must not hold up the microphone.
RECENT_VOICE_SECONDS = 10 * 60
RECENT_VOICE_TIMEOUT = 2


def recent_voice_conversation() -> str | None:
    """The conversation the latest voice question went to, when that was under ten minutes ago and it can take
    another message, as the agent service says. A voice question with no conversation selected (GoOSe's window is not
    running, or shows none) continues it instead of starting another, so a follow-up keeps its context. None starts a
    new conversation, also when the service can't say: that is what no selection has always meant. Only an ID and a
    time are asked for, and the caller keeps the answer with the recording's identity, so a retry goes to the same
    conversation."""
    try:
        value = _goose_request('voice_recent', {}, timeout=RECENT_VOICE_TIMEOUT)
        conversation, asked = value.get('conversation_id'), value.get('asked_at')
        if (isinstance(conversation, str) and TASK_RE.fullmatch(conversation)
                and type(asked) in (int, float) and 0 <= time.time() - asked <= RECENT_VOICE_SECONDS):
            return conversation
    except (DeliveryError, OSError, ValueError, TypeError, AttributeError, subprocess.SubprocessError):
        pass
    return None


def send_agent(text: str, *, cloud_confirmed: bool = False,
               conversation_id: str | None = None, request_id: str | None = None,
               open_workspace: bool = True) -> dict:
    """Submit text in its captured conversation, optionally showing its result.

    The caller must authorize sending the text to the cloud-backed agent.
    Audio is never accepted here. Every conversation uses GoOSe; IDs GoOSe
    does not know are refused rather than sent to the retired admin agent.
    """
    _validate_text(text)
    if cloud_confirmed is not True:
        raise DeliveryError("Confirm sending the reviewed text to the cloud-backed agent first.")
    if conversation_id is not None and (not isinstance(conversation_id, str) or not TASK_RE.fullmatch(conversation_id)):
        raise DeliveryError("The saved conversation reference is invalid. The text was not sent.")
    if request_id is None:
        request_id = uuid.uuid4().hex
    if not isinstance(request_id, str) or not TASK_RE.fullmatch(request_id):
        raise DeliveryError("The recording request reference is invalid. The text was not sent.")
    # All voice questions go to GoOSe.
    try:
        if conversation_id is not None and not _goose_request('has', {'id': conversation_id})['known']:
            raise DeliveryError('That conversation is not saved in GoOSe. Your reviewed voice draft is kept; nothing was sent.')
        submitted = _goose_request('voice_send', {'conversation_id': conversation_id,
                                                 'text': text, 'request_id': request_id})
        if not isinstance(submitted.get('conversation_id'), str) or not TASK_RE.fullmatch(submitted['conversation_id']):
            raise DeliveryError('GoOSe did not confirm the destination. Check the conversation before retrying.')
        opened = (subprocess.run([str(WORKSPACE_HELPER), 'conversation', submitted['conversation_id']],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL, timeout=8).returncode == 0
                  if open_workspace else False)
        return {'task_id': submitted['conversation_id'], 'workspace_opened': opened,
                'console_opened': False, 'speech_watching': True, 'viewer_opened': opened,
                'message': 'Sent to GoOSe.'}
    except DeliveryError:
        raise
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        raise DeliveryError('GoOSe is unavailable. Your reviewed voice draft is kept; no fallback task was submitted.') from None
