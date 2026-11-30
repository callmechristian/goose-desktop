#!/usr/bin/env python3
"""phones.normalize: E.164 for parseable numbers, None for the rest. Numbers are fictional."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import phones  # noqa: E402


class NormalizeTest(unittest.TestCase):
    def test_romanian_national_formats(self):
        for raw in ("0712 345 678", "(0712) 345 678", "0712-345-678", "tel:0712345678"):
            self.assertEqual(phones.normalize(raw), "+40712345678", raw)

    def test_international_formats(self):
        self.assertEqual(phones.normalize("+32 470 12 34 56"), "+32470123456")
        self.assertEqual(phones.normalize("0049 151 23456789"), "+4915123456789")
        self.assertEqual(phones.normalize("+33 (0)6 12 34 56 78"), "+33612345678")

    def test_region_override(self):
        self.assertEqual(phones.normalize("0470 12 34 56", "BE"), "+32470123456")

    def test_unparseable_stays_none(self):
        for raw in ("", None, "ask Dari", "12", "+"):
            self.assertIsNone(phones.normalize(raw), raw)

    def test_match_key_equals_normalize(self):
        self.assertEqual(phones.match_key("0712 345 678"), phones.match_key("+40 712 345 678"))


if __name__ == "__main__":
    unittest.main()
