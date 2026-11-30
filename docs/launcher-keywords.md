# Finding things in the Super menus by what they do

Every app and every action must be findable by a generic word, not only by its name: typing
`whiteboard` or `draw` finds Rnote. Rule: **every new app or command needs keywords.**

Where they go:

- **Apps with a desktop file in this repo** (`home/.local/share/applications/*.desktop`): a
  `Keywords=` line of plain lowercase words, plus `GenericName=` and `Comment=`.
- **Any installed app, including other projects' and system ones** (Messenger, mailgoose, Rnote ...):
  `home/.local/share/xhr1s-desktop/app-keywords.json`, `{"version": 1, "apps": {"<desktop id>": ["word", ...]}}`.
  Put the words people would type for what the app does, and its common synonyms. The desktop file's own
  GenericName, Keywords and Comment are matched too; the overlay is for what they lack.
- **Actions** (`home/.local/share/xhr1s-desktop/commands.json`): a `"keywords"` list on every command, for
  synonyms its title misses. `[]` is allowed only when the title already says it.

How they match (`Search.js`): the name is matched first, as before; a keyword is tried after, so a keyword
match always ranks below a name match. A row found only through a keyword shows the word in its muted meta
("Rnote · App · whiteboard"), so the name gets learned. desktop-commands sends the words as the row's
`keywords` field (GoOSe overlay words first, then Keywords, GenericName, Comment).

Checks: `tests/test_launcher_keywords.py` (the rule above and the rows desktop-commands sends) and
`tests/qml/tst_launcher_keywords.qml` (ranking and the hint).
