"""Honorific titles and post-nominals in names (CONTACTS-HUB.md 10.1, "Titles").

A title ("Prof. Dr.") is the vCard N prefix and post-nominals ("PhD", "Jr.") are the N suffix; the job title in
TITLE is a different thing. FN is composed as `[prefix] given [middle] family [suffix]` (backend.compose_fn), so a
title shows in the full name wherever FN is composed.

This module only recognises them in text: `split_honorifics("Prof. Dr. Dar Moța, PhD")` is
("Prof. Dr.", "Dar Moța", "PhD"). Recognition ignores case, diacritics and dots ("prof", "Prof.", "PROF" all count);
a few ambiguous abbreviations (Av., Ec., Mag., Fr....) only count with their dot. A name is never reduced to nothing:
when stripping would leave no word, nothing is stripped.

No dependencies on the rest of the app: backend, merge, dupes and names all import this.
"""

from __future__ import annotations

import re
import unicodedata

# Offered by the editor's Title combo (free text stays possible).
SUGGESTED_TITLES = ("Dr.", "Prof.", "Prof. Dr.", "Conf. Dr.", "Lect. Dr.", "Ing.", "Dr. Ing.", "Arh.", "Av.", "Ec.",
                    "Dipl.-Ing.", "Mag.", "Rev.", "Fr.")
SUGGESTED_SUFFIXES = ("PhD", "MD", "MBA", "Jr.", "Sr.")

# Leading words that are titles with or without a dot (folded: lower case, no diacritics, no dots).
PREFIX_PLAIN = frozenset("""
dr prof professor doctor ing conf lect drd asist mr mrs ms mx miss sir madam rev dl dna avocat dipl dipl-ing dr-ing
""".split())
# Short abbreviations that are also names or words: they only count when written with the dot ("Av.", "Ec.").
PREFIX_DOTTED = frozenset("av ec arh mag fr sf pr".split())
# "Univ." is only a title word right behind Conf., Prof., Lect. or Asist. ("Conf. Univ. Dr.").
PREFIX_AFTER = {"univ": frozenset({"conf", "prof", "lect", "asist"})}

SUFFIX_PLAIN = frozenset("phd md mba jr sr iii iv esq msc bsc dds cpa dvm dphil".split())
SUFFIX_DOTTED = frozenset({"ii"})   # "II" alone is a number as often as a name

_TRAILING_PUNCT = re.compile(r"[,;]+\Z")


def squash(text) -> str:
    return re.sub(r"\s+", " ", str(text or "")).strip()


def fold(token: str) -> str:
    """Lower case, diacritics and dots removed: the form the word lists are matched against."""
    text = unicodedata.normalize("NFKD", str(token).casefold())
    return "".join(char for char in text if not unicodedata.combining(char)).replace(".", "")


def _is_prefix(token: str, previous: str) -> bool:
    bare = _TRAILING_PUNCT.sub("", token)
    word = fold(bare)
    if not word:
        return False
    if word in PREFIX_PLAIN:
        return True
    if word in PREFIX_DOTTED and bare.endswith("."):
        return True
    return word in PREFIX_AFTER and previous in PREFIX_AFTER[word]


def _is_suffix(token: str) -> bool:
    bare = _TRAILING_PUNCT.sub("", token)
    word = fold(bare)
    return word in SUFFIX_PLAIN or (word in SUFFIX_DOTTED and bare.endswith("."))


def split_honorifics(text) -> tuple:
    """(prefix, core, suffix) of a full name: the leading title words, the rest, the trailing post-nominals.

    The prefix and suffix keep the spelling of the text ("Prof. Dr."), a comma before a post-nominal goes with the
    name's end and is dropped ("Dar Moța, PhD" gives core "Dar Moța"). When every word would be stripped ("Dr." or
    "Dr. Dr."), nothing is: ("", text, "")."""
    words = squash(text).split(" ") if squash(text) else []
    if not words:
        return "", "", ""
    start, previous = 0, ""
    while start < len(words) and _is_prefix(words[start], previous):
        previous = fold(_TRAILING_PUNCT.sub("", words[start]))
        start += 1
    end = len(words)
    while end - 1 > start and _is_suffix(words[end - 1]):
        end -= 1
    if start >= end:
        return "", squash(text), ""
    core = words[start:end]
    core[-1] = _TRAILING_PUNCT.sub("", core[-1])
    return " ".join(words[:start]), " ".join(core), " ".join(_TRAILING_PUNCT.sub("", word) for word in words[end:])


def strip_honorifics(text) -> str:
    """The name without its titles and post-nominals."""
    return split_honorifics(text)[1]


def has_honorifics(text) -> bool:
    prefix, _, suffix = split_honorifics(text)
    return bool(prefix or suffix)


def strip_leading(text) -> str:
    """Only the leading titles removed (a given name that has "Dr." typed into it)."""
    prefix, core, suffix = split_honorifics(text)
    return squash(f"{core} {suffix}") if prefix else squash(text)


def strip_trailing(text) -> str:
    """Only the trailing post-nominals removed (a family name that has "Jr." typed into it)."""
    prefix, core, suffix = split_honorifics(text)
    return squash(f"{prefix} {core}") if suffix else squash(text)
