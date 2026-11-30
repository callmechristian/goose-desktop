"""Exact, bounded transcript corrections for reviewed agent questions."""

import json
import os
from pathlib import Path
import re
import stat


PROFILE = Path('/home/xhr1s/.config/xhr1s-desktop/goose-voice.json')
MAX_RULES = 128
MAX_PHRASE = 120
MAX_TEXT = 8000


def _phrase(value):
    return (isinstance(value, str) and 1 <= len(value) <= MAX_PHRASE
            and value == value.strip() and not any(ord(char) < 32 or ord(char) == 127 for char in value))


def _rules():
    """Treat an absent or unsafe profile as having no corrections."""
    try:
        fd = os.open(PROFILE, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return []
    try:
        with os.fdopen(fd, 'rb') as source:
            info = os.fstat(source.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > 65536):
                return []
            profile = json.load(source)
    except (OSError, ValueError, UnicodeError, RecursionError):
        return []
    if (not isinstance(profile, dict) or type(profile.get('version')) is not int
            or profile['version'] != 1 or not isinstance(profile.get('input_rules'), list)
            or len(profile['input_rules']) > MAX_RULES):
        return []
    rules = []
    for entry in profile['input_rules']:
        if (not isinstance(entry, dict) or set(entry) != {'heard', 'written', 'language'}
                or not _phrase(entry['heard']) or not _phrase(entry['written'])
                or entry['language'] not in ('auto', 'en', 'es')):
            continue
        rules.append(entry)
    return rules


def correct(text, language):
    """Replace whole phrases in one pass; longest match wins, then profile order."""
    if not isinstance(text, str) or len(text) > MAX_TEXT or language not in ('en', 'es'):
        return text
    rules = [entry for entry in _rules() if entry['language'] in ('auto', language)]
    if not rules:
        return text
    rules.sort(key=lambda entry: -len(entry['heard']))
    pattern = re.compile('|'.join(
        rf'(?<!\w)({re.escape(entry["heard"])})(?!\w)' for entry in rules), re.IGNORECASE)

    def replacement(match):
        return rules[match.lastindex - 1]['written']

    corrected = pattern.sub(replacement, text)
    return corrected if len(corrected) <= MAX_TEXT and len(corrected.encode()) <= 32768 else text
