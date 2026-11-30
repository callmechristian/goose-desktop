"""Validate the shared voice profile and make literal, audio-only pronunciations."""

import os
from pathlib import Path
import re
import stat
import json
import unicodedata

PROFILE = Path('/home/xhr1s/.config/xhr1s-desktop/goose-voice.json')
MAX_PROFILE_BYTES = 65536
MAX_RULES = 100


class ProfileError(ValueError):
    pass


def load(path=PROFILE):
    """Read only a private, regular profile; a missing profile uses desktop defaults."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    except OSError:
        raise ProfileError('Voice profile is unavailable or unsafe.') from None
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > MAX_PROFILE_BYTES):
            raise ProfileError('Voice profile is unavailable or unsafe.')
        try:
            profile = json.load(handle)
        except (ValueError, UnicodeError):
            raise ProfileError('Voice profile is invalid.') from None
    if not isinstance(profile, dict) or type(profile.get('version')) is not int or profile['version'] != 1:
        raise ProfileError('Voice profile is invalid.')
    return profile


def overrides(profile, voices):
    """Validate just the speech fields; the owner also stores UI personality data."""
    if profile is None:
        return {'voice_replies': False, 'agent_replies': False}, []
    settings = {}
    for language in ('en', 'es'):
        key = 'voice_' + language
        voice = profile.get(key, 'desktop')
        if voice != 'desktop':
            if not isinstance(voice, str):
                raise ProfileError('Voice profile has an invalid voice.')
            if voice in voices:
                if voices[voice]['language'] != language:
                    raise ProfileError('Voice profile has an invalid voice.')
                settings[key] = voice
    for key in ('muted', 'voice_replies', 'agent_replies'):
        if key in profile:
            if type(profile[key]) is not bool:
                raise ProfileError('Voice profile has an invalid speech setting.')
            settings[key] = profile[key]
    # One Read aloud switch governs spoken replies from both voice and typed
    # questions. The older agent_replies value migrates any split setting.
    enabled = settings.get('agent_replies', False)
    settings['voice_replies'] = enabled
    settings['agent_replies'] = enabled
    if 'rate' in profile:
        rate = profile['rate']
        if type(rate) not in (int, float) or not 0.6 <= rate <= 1.8:
            raise ProfileError('Voice profile has an invalid speech rate.')
        settings['rate'] = rate
    entries = profile.get('output_rules', [])
    if not isinstance(entries, list) or len(entries) > MAX_RULES:
        raise ProfileError('Voice profile has invalid output rules.')
    rules = []
    for entry in entries:
        if not isinstance(entry, dict) or set(entry) != {'written', 'say_as', 'language'}:
            raise ProfileError('Voice profile has an invalid output rule.')
        written, say_as, language = (entry[key] for key in ('written', 'say_as', 'language'))
        if (not isinstance(written, str) or not isinstance(say_as, str)
                or not 1 <= len(written) <= 80 or not 1 <= len(say_as) <= 80
                or not written.strip() or not say_as.strip()
                or language not in ('en', 'es')
                or any(unicodedata.category(c) in ('Cc', 'Cs') for c in written + say_as)):
            raise ProfileError('Voice profile has an invalid output rule.')
        rules.append((written.strip(), say_as.strip(), language))
    return settings, rules


def pronounce(text, language, rules):
    """Single-pass literal substitution prevents expansion/cascading between rules."""
    selected = [(written, say_as) for written, say_as, lang in rules if lang == language]
    if not selected:
        return text
    selected.sort(key=lambda item: len(item[0]), reverse=True)
    patterns = []
    for written, _ in selected:
        left = r'(?<!\w)' if written[0].isalnum() else ''
        right = r'(?!\w)' if written[-1].isalnum() else ''
        patterns.append(left + re.escape(written) + right)
    pattern = re.compile('|'.join('(?:' + part + ')' for part in patterns), re.IGNORECASE)
    lookup = {written.casefold(): say_as for written, say_as in selected}
    return pattern.sub(lambda match: lookup.get(match.group().casefold(), match.group()), text)
