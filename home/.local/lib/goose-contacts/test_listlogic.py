"""ListLogic.js (the main list's sort, letters and filters) run under node, when node is installed."""
import json
import shutil
import subprocess
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
NODE = shutil.which("node")

# Names the JS port of titles.py must read exactly as the backend does (titles.py / backend.split_name).
CASES = ["Prof. Dar Moța", "Prof. Dr. Dar Moța", "Conf. Univ. Dr. Ana Pop", "Dar Moța, PhD", "Dr. Ing. Ion Ionescu MSc", "Martin Luther King Jr.",
         "Dipl.-Ing. Hans Müller", "prof Dar Moța", "dr ana pop", "Av. Ion Rus", "Av Ion Rus", "Mag Ana Rus", "Mag. Ana Rus", "Univ. Ana",
         "Dr.", "Dr. Dr.", "Jr.", "Prof. PhD", "Ana Maria van der Berg", "Dr. Ana Maria van der Berg PhD", "Ștefan Alpha", "Ana", ""]

HARNESS = r"""
const fs = require('fs');
const dir = process.argv[1];
function load(file) { return fs.readFileSync(dir + '/' + file, 'utf8').split('\n').filter(l => !l.startsWith('.')).join('\n'); }
const Tier = (new Function(load('Tier.js') + '; return {indexOf, bucket, byLastContact, daysSince};'))();
const Titles = (new Function(load('Titles.js') + '; return {splitHonorifics, stripHonorifics};'))();
const LL = (new Function('Tier', 'Titles', load('ListLogic.js') +
    '; return {fold, firstName, lastName, letterOf, select, arrange, letterCounts, rowLetters, toggled};'))(Tier, Titles);
const Merge = (new Function('Titles', load('MergeLogic.js') + '; return {split, compose};'))(Titles);
const CASES = JSON.parse(process.argv[2]);
const now = 1800000000000;
const day = 86400;
const people = [
  {uid: '1', fn: 'Zed Last', kind: 'person', given: 'Zed', family: 'Last', tier: 'friends', sources: ['google'], phone_count: 1, email_count: 0, has_note: true, last_contact: {at: now / 1000 - 2 * day}},
  {uid: '2', fn: 'Ștefan Alpha', kind: 'person', tier: '', sources: ['phone', 'sim'], phone_count: 0, email_count: 1, birthday: '1990-01-01', has_photo: true},
  {uid: '3', fn: 'Sam Beta', kind: 'person', tier: 'family', sources: [], last_contact: {at: now / 1000 - 100 * day}},
  {uid: '4', fn: '7up', kind: 'person', tier: 'close', sources: ['gaggle']},
  {uid: '5', fn: 'Öner Gamma', kind: 'person', given: 'Öner', family: 'Gamma', tier: 'bogus'},
  {uid: '6', fn: '😀 Smile', kind: 'person'},
  {uid: '7', fn: 'Acme Print', kind: 'business', sources: ['mail']},
];
const base = {tiers: [], sources: [], has: [], last: '', tierList: null, nowMs: now, needle: ''};
const names = (rows) => rows.map(e => e.fn);
const out = {
  fold: LL.fold('Șerban Öz Łukasz Øyvind'),
  letters: ['Țurcanu', '1Password', '😀 Bob', '', '  ana'].map(LL.letterOf),
  first: [LL.firstName(people[0]), LL.firstName(people[1]), LL.firstName(people[6])],
  last: [LL.lastName(people[0]), LL.lastName(people[1]), LL.lastName({fn: 'Cher'})],
  byFirst: names(LL.arrange(people, 'first', [], '')),
  byLast: names(LL.arrange(people, 'last', [], '')),
  byRecent: names(LL.arrange(people, 'recent', [], '')),
  byTier: names(LL.arrange(people, 'tier', [], '')),
  letterS: names(LL.arrange(people, 'first', [], 'S')),
  counts: LL.letterCounts(people, 'first'),
  rowLetters: LL.rowLetters(LL.arrange(people, 'first', [], 'S'), 'first'),
  people: names(LL.select(people, Object.assign({}, base, {kind: 'person'}))).length,
  business: names(LL.select(people, Object.assign({}, base, {kind: 'business'}))),
  search: names(LL.select(people, Object.assign({}, base, {kind: 'person', needle: 'stefan'}))),
  tiers: names(LL.select(people, Object.assign({}, base, {kind: 'person', tiers: ['friends', 'family']}))),
  noTier: names(LL.select(people, Object.assign({}, base, {kind: 'person', tiers: ['~none']}))),
  source: names(LL.select(people, Object.assign({}, base, {kind: 'person', sources: ['sim', 'gaggle']}))),
  hasBoth: names(LL.select(people, Object.assign({}, base, {kind: 'person', has: ['phone', 'note']}))),
  hasPhoto: names(LL.select(people, Object.assign({}, base, {kind: 'person', has: ['photo']}))),
  week: names(LL.select(people, Object.assign({}, base, {kind: 'person', last: 'week'}))),
  year: names(LL.select(people, Object.assign({}, base, {kind: 'person', last: 'year'}))),
  never: names(LL.select(people, Object.assign({}, base, {kind: 'person', last: 'never'}))),
  tiersIgnoredForBusinesses: names(LL.select(people, Object.assign({}, base, {kind: 'business', tiers: ['family']}))),
  toggled: [LL.toggled(['a'], 'b'), LL.toggled(['a', 'b'], 'a')],
  titled: [LL.firstName({fn: 'Prof. Dr. Dar Moța', kind: 'person'}), LL.lastName({fn: 'Prof. Dr. Dar Moța', kind: 'person'}),
           LL.firstName({fn: 'Dar Moța, PhD', kind: 'person'}), LL.lastName({fn: 'Dar Moța, PhD', kind: 'person'}),
           LL.firstName({fn: 'Dr.', kind: 'person'}), LL.firstName({fn: 'Dr. Max Clinic', kind: 'business'})],
  titledSort: names(LL.arrange([{uid: 'a', fn: 'Zoe Adams', kind: 'person'}, {uid: 'b', fn: 'Prof. Dar Moța', kind: 'person'},
                                {uid: 'c', fn: 'Dr. Ana Pop', kind: 'person'}], 'first', [], '')),
  honorifics: CASES.map(text => Titles.splitHonorifics(text)),
  splits: CASES.map(text => Merge.split(text)),
};
console.log(JSON.stringify(out));
"""


@unittest.skipUnless(NODE, "node is not installed")
class ListLogic(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        run = subprocess.run([NODE, "-e", HARNESS, str(HERE), json.dumps(CASES)], capture_output=True, text=True, timeout=30)
        assert run.returncode == 0, run.stderr
        cls.out = json.loads(run.stdout)

    def test_fold_and_letters(self):
        self.assertEqual(self.out["fold"], "serban oz lukasz oyvind")
        self.assertEqual(self.out["letters"], ["T", "#", "#", "#", "A"])

    def test_first_and_last_name_fall_back_to_the_words_of_fn(self):
        self.assertEqual(self.out["first"], ["Zed", "Ștefan", "Acme Print"])
        self.assertEqual(self.out["last"], ["Last", "Alpha", "Cher"])

    def test_sorts(self):
        # diacritics fold (Ș sorts with S, Ö with O), names that do not start with a letter go last
        self.assertEqual(self.out["byFirst"], ["Acme Print", "Öner Gamma", "Sam Beta", "Ștefan Alpha", "Zed Last", "7up", "\U0001F600 Smile"])
        self.assertEqual(self.out["byLast"], ["Acme Print", "\u0218tefan Alpha", "Sam Beta", "\u00d6ner Gamma", "Zed Last", "\U0001F600 Smile", "7up"])
        self.assertEqual(self.out["byRecent"][:2], ["Zed Last", "Sam Beta"])
        self.assertEqual(self.out["byTier"][:3], ["Sam Beta", "7up", "Zed Last"])   # closest tier first, the rest by name

    def test_titles_are_ignored_by_the_first_and_last_name_fallbacks_and_the_sort(self):
        self.assertEqual(self.out["titled"], ["Dar", "Moța", "Dar", "Moța", "Dr.", "Dr. Max Clinic"])
        self.assertEqual(self.out["titledSort"], ["Dr. Ana Pop", "Prof. Dar Moța", "Zoe Adams"])   # A, D, Z: by the name, not the title

    def test_the_js_port_reads_names_like_titles_py_and_split_name(self):
        import titles
        sys_path = str(HERE)
        if sys_path not in __import__("sys").path:
            __import__("sys").path.insert(0, sys_path)
        import backend
        for text, found, split in zip(CASES, self.out["honorifics"], self.out["splits"]):
            prefix, core, suffix = titles.split_honorifics(text)
            self.assertEqual((found["prefix"], found["core"], found["suffix"]), (prefix, core, suffix), text)
            parts = backend.split_name(text)
            self.assertEqual((split["prefix"], split["given"], split["middle"], split["family"], split["suffix"]),
                             (parts["prefix"], parts["given"], parts["additional"], parts["family"], parts["suffix"]), text)

    def test_letter_filter(self):
        self.assertEqual(self.out["letterS"], ["Sam Beta", "Ștefan Alpha"])
        self.assertEqual(self.out["rowLetters"], ["S", "S"])
        self.assertEqual(self.out["counts"]["S"], 2)
        self.assertEqual(self.out["counts"]["#"], 2)

    def test_kind_search_and_filters(self):
        self.assertEqual(self.out["people"], 6)
        self.assertEqual(self.out["business"], ["Acme Print"])
        self.assertEqual(self.out["search"], ["Ștefan Alpha"])           # a search folds diacritics
        self.assertEqual(sorted(self.out["tiers"]), ["Sam Beta", "Zed Last"])  # any of the picked tiers
        self.assertEqual(sorted(self.out["noTier"]), sorted(["\U0001F600 Smile", "\u00d6ner Gamma", "\u0218tefan Alpha"]))
        self.assertEqual(sorted(self.out["source"]), ["7up", "Ștefan Alpha"])
        self.assertEqual(self.out["hasBoth"], ["Zed Last"])                    # Has means all of them
        self.assertEqual(self.out["hasPhoto"], ["Ștefan Alpha"])
        self.assertEqual(self.out["week"], ["Zed Last"])
        self.assertEqual(sorted(self.out["year"]), ["Sam Beta", "Zed Last"])
        self.assertEqual(len(self.out["never"]), 4)
        self.assertEqual(self.out["tiersIgnoredForBusinesses"], ["Acme Print"])
        self.assertEqual(self.out["toggled"], [["a", "b"], ["b"]])


if __name__ == "__main__":
    unittest.main()
