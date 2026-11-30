"""Phone number normalization shared by the merge engine and the local API.

Stored TEL values are E.164 (+40712345678) whenever the number parses; anything
else (short codes, letters, half-typed numbers) stays exactly as written.
Numbers without a country code are read as Romanian, the user's home region.
"""

from __future__ import annotations

import phonenumbers

DEFAULT_REGION = "RO"


def normalize(raw, region: str | None = None) -> str | None:
    """E.164 for a possible number, None when it does not parse (keep the original)."""
    text = str(raw or "").strip()
    if text[:4].lower() == "tel:":
        text = text[4:]
    if not any(character.isdigit() for character in text):
        return None
    try:
        number = phonenumbers.parse(text, region or DEFAULT_REGION)
    except phonenumbers.NumberParseException:
        return None
    # is_possible, not is_valid: newly allocated ranges fail validity checks for months.
    if not phonenumbers.is_possible_number(number):
        return None
    return phonenumbers.format_number(number, phonenumbers.PhoneNumberFormat.E164)


def match_key(raw, region: str | None = None) -> str | None:
    """The key two numbers must share to be the same line: E.164, or None."""
    return normalize(raw, region)
