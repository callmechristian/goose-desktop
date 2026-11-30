"""Name days: a built-in table for the Romanian Orthodox and the Roman Catholic calendars (CONTACTS-HUB.md 11.1).

`suggest(given, family="")` lists the days a person may celebrate from their GIVEN name only (the family name is
accepted and ignored): [{date: "--MM-DD", calendar: "orthodox"|"catholic", name: <canonical name>}]. The first word of the
given name is matched, and the whole given name first for compound names ("Ana Maria"). Case, diacritics (s/ș/ş, t/ț/ţ,
a/ă/â, i/î) and hyphens do not matter; a name that is not in the table gives []. Nothing here is ever saved on its own:
profiles.py turns these into suggestions the user accepts.

The Orthodox dates are the fixed calendar days as the Romanian Orthodox Church keeps them (Revised Julian calendar: the
numbers of the saints' calendar, e.g. Vasile 1 Jan, Ion 7 Jan, Gheorghe 23 Apr, Maria 15 Aug, Mihail 8 Nov, Nicolae
6 Dec). The Catholic dates are the days of the saint in the Roman calendar or martyrology. A name is left with only one
calendar (or the catalogue leaves it out, see UNCERTAIN) when the other date is not reliably known: nothing is invented.

TABLE format: canonical name -> (Orthodox "MM-DD" days, Catholic days, variants/diminutives/other languages).
"""

from __future__ import annotations

import re
import unicodedata

MONTHS = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
CALENDARS = {"orthodox": "Orthodox", "catholic": "Catholic"}

TABLE = {
    # men
    "Andrei": ("11-30", "11-30", "andrew andreas andre andres andrea andrej andrey andreea andrada"),
    "Ion": ("01-07 06-24", "06-24", "ioan ionut ionel ionica iancu ioann iohannis john johannes johan johann jan jean hans juan "
                                     "giovanni ivan sean evan"),
    "Ioana": ("01-07 06-24", "", "oana ionela ionelia joanna ioanna"),
    "Vasile": ("01-01", "01-02", "vasilica vasi basil basilio vasily wassili vasilii"),
    "Gheorghe": ("04-23", "04-23", "george georg jorge giorgio gyorgy gheorghita gigel ghita georgian georgiana georgeta gina "
                                   "gheorghina georgica"),
    "Mihai": ("11-08", "09-29", "mihail mihael mihaita michael michel miguel mihaly mikhail mike mihaela michaela michelle"),
    "Gabriel": ("11-08 03-26", "09-29", "gavril gabriela gabi gabrielle gavrila"),
    "Rafail": ("11-08", "09-29", "rafael raphael raffaele"),
    "Constantin": ("05-21", "", "costin costel costica constantine konstantin constanta constantina"),
    "Elena": ("05-21", "08-18", "ileana ilinca helen helena eleni lenuta elene leana helene"),
    "Nicolae": ("12-06", "12-06", "nicholas nicolas niko nick nicu nicusor niculae nikolaus klaus miklos nicoleta nicole "
                                  "nikolai nicolai"),
    "Ștefan": ("12-27", "12-26", "stephen steven steve etienne esteban istvan stefania stefana stefanita"),
    "Alexandru": ("08-30", "", "alexander alex sandu alexe alessandro alejandro aleksandr sasha alexandros"),
    "Alexandra": ("04-23", "", "ruxandra sandra alessandra"),
    "Daniel": ("12-17", "", "dan danut danny danil daniela danielle dana"),
    "Petru": ("06-29", "06-29", "petre petrica petrisor peter pierre pedro pietro piotr petrea petruta petra"),
    "Pavel": ("06-29", "06-29", "paul pablo paolo pal paulo"),
    "Marcu": ("04-25", "04-25", "marc mark marco marcus"),
    "Matei": ("11-16", "09-21", "matthew mateo mathias"),
    "Luca": ("10-18", "10-18", "luke lucas lukas luka"),
    "Toma": ("10-06", "07-03", "thomas tomas tom tomas tamas"),
    "Filip": ("11-14", "05-03", "philip phillip philippe felipe fulop"),
    "Iacob": ("10-23 04-30", "07-25", "jacob james jakob jacques santiago giacomo jakub iacov"),
    "Ilie": ("07-20", "07-20", "elias elijah iliuta ilia"),
    "Dumitru": ("10-26", "", "dimitrie dumitrel demetrius dmitri dimitri dumitrita dimitrios"),
    "Laurențiu": ("08-10", "08-10", "lawrence laurence lorenz lorenzo laurent"),
    "Sergiu": ("10-07", "10-07", "serghei sergey sergei serge sergio"),
    "Grigore": ("01-25 01-30", "09-03", "grigorie gregory gregor gregorio gregoire"),
    "Maxim": ("01-21", "08-13", "maximus maxime"),
    "Antonie": ("01-17", "01-17 06-13", "anton antony anthony antonio antoine"),
    "Teodor": ("02-17", "", "tudor tudorel theodor theodore fyodor todor"),
    "Adrian": ("08-26", "09-08", "adriana adriano"),
    "Eugen": ("12-13", "", "eugeniu eugene eugenio"),
    "Eugenia": ("12-24", "", "eugenie"),
    "Marius": ("01-19", "01-19", "mario"),
    "Florian": ("05-04", "05-04", "florin"),
    "Cornel": ("09-13", "09-16", "corneliu cornelius"),
    "Ciprian": ("10-02", "09-16", "cyprian cipriana"),
    "Iustina": ("10-02", "", "justina"),
    "Cosma": ("11-01", "09-26", "cosmin cosmina cosmas damian damien"),
    "Dionisie": ("10-03", "10-09", "denis denisa dennis dionysius denise"),
    "Ilarie": ("10-21", "01-13", "ilarion hilary hilarion"),
    "Lazăr": ("10-17", "", "lazarus lazare"),
    "Samuel": ("08-20", "08-20", "samuil"),
    "Timotei": ("01-22", "01-26", "timothy timoteo timothee"),
    "Tit": ("08-25", "01-26", "titus"),
    "Pantelimon": ("07-27", "07-27", "pantaleon panteleimon"),
    "Ignat": ("12-20", "10-17", "ignatie ignatius ignacio ignace"),
    "Iosif": ("07-31", "03-19", "joseph josef jozsef giuseppe jose yosef"),
    "Lucian": ("10-15", "01-07", "lucien luciano"),
    "Carol": ("", "11-04", "karl charles carlos carlo karol"),
    "Francisc": ("", "10-04", "francis franz francesco francois francisco ferenc franciscus"),
    "Benedict": ("", "07-11", "benedikt benito benoit benedetto"),
    "Sebastian": ("", "01-20", "sebastien sebastiano"),
    "Valentin": ("", "02-14", "valentine valentino"),
    # women
    "Maria": ("08-15 09-08", "08-15 09-08", "mary marie mara mariana marian marioara mariam mariya maryam miriam"),
    "Ana": ("12-09 07-25", "07-26", "anna anne annie anca ancuta anda anisoara ania hanna hannah anita ann"),
    "Elisabeta": ("09-05", "11-17", "elizabeth elisabeth elizabet erzsebet isabela isabella isabel liz betty"),
    "Ecaterina": ("11-25", "11-25 04-29", "catherine katherine katharina katarina catalina caterina kati kate catalin "
                                          "catalina catarina"),
    "Magdalena": ("07-22", "07-22", "madalina magda madeleine maddalena magdalene"),
    "Cristina": ("07-24", "07-24", "christina kristina christine"),
    "Marina": ("07-17", "", ""),
    "Margareta": ("07-17", "11-16", "margaret margarita margit marguerite gretchen greta"),
    "Irina": ("05-05", "", "irene irena irini"),
    "Paraschiva": ("10-14", "", "parascheva paraskeva"),
    "Cecilia": ("11-22", "11-22", "cecily cecile"),
    "Barbara": ("12-04", "12-04", "varvara barbora"),
    "Agnes": ("01-21", "01-21", "agneza agnieszka"),
    "Tatiana": ("01-12", "01-12", "tatyana tanya"),
    "Olga": ("07-11", "", "olha"),
    "Natalia": ("08-26", "09-08", "natalie nataliya natasha"),
    "Lucia": ("12-13", "12-13", "luciana lucy lucie lucija"),
    "Marta": ("", "07-29", "martha martina"),
    "Anastasia": ("12-22", "", "nastasia nastia anastasiya"),
    "Teresa": ("", "10-15 10-01", "tereza theresa therese teresia"),
    "Monica": ("", "08-27", "monika"),
    "Veronica": ("", "07-12", "veronika veronique"),
    "Sofia": ("09-17", "", "sophia sophie sofie"),
    "Angela": ("", "01-27", "angelica angelika"),
}

# Names people expect that are deliberately NOT in the table: no date is reliably known for them in both calendars.
UNCERTAIN = frozenset("""
cristian christian radu sorin sorina bogdan razvan rares vlad horia ovidiu octavian liviu claudiu claudia emil emilia
iulian iulia iuliana marcel simona raluca alina bianca teodora viorel dorin doru calin mircea cezar
""".split())

# Compound given names: the whole folded name is looked up before its first word. Each lists the canonical names whose
# days it takes.
COMPOUND = {"ana maria": ("Ana", "Maria"), "maria ana": ("Maria", "Ana")}


def fold(text) -> str:
    """Lower case, diacritics removed (ș->s ț->t ă->a î->i â->a), hyphens and dots as spaces, one space between words."""
    decomposed = unicodedata.normalize("NFKD", str(text or "").casefold())
    plain = "".join(char for char in decomposed if not unicodedata.combining(char))
    plain = re.sub(r"[\-_.'’]+", " ", plain)
    return re.sub(r"\s+", " ", plain).strip()


def _build() -> tuple:
    index: dict = {}
    for canonical, (orthodox, catholic, variants) in TABLE.items():
        for word in (canonical, *variants.split()):
            key = fold(word)
            if key and canonical not in index.setdefault(key, []):
                index[key].append(canonical)
    return index


INDEX = _build()


def canonical_names(given: str) -> list:
    """The canonical table names a given name resolves to (compound first, then its first word); [] when unknown."""
    folded = fold(given)
    if not folded:
        return []
    if folded in COMPOUND:
        return list(COMPOUND[folded])
    if folded in INDEX:
        return INDEX[folded][:1]
    first = folded.split(" ")[0]
    return INDEX.get(first, [])[:1]


def suggest(given: str, family: str = "") -> list:
    """The name days of a given name: [{date: "--MM-DD", calendar: "orthodox"|"catholic", name: canonical}], Orthodox
    first; equal (date, calendar) pairs once. The family name plays no part."""
    found, seen = [], set()
    for canonical in canonical_names(given):
        orthodox, catholic, _ = TABLE[canonical]
        for calendar, days in (("orthodox", orthodox), ("catholic", catholic)):
            for day in days.split():
                if (day, calendar) not in seen:
                    seen.add((day, calendar))
                    found.append({"date": f"--{day}", "calendar": calendar, "name": canonical})
    return found


def day_text(date: str) -> str:
    """"--11-30" gives "30 Nov"; anything else comes back unchanged."""
    found = re.fullmatch(r"--(\d{2})-(\d{2})", date or "")
    if not found or not 1 <= int(found.group(1)) <= 12:
        return date or ""
    return f"{int(found.group(2))} {MONTHS[int(found.group(1)) - 1]}"


def calendar_text(calendar: str) -> str:
    parts = [CALENDARS.get(part, part) for part in str(calendar).split("+")]
    return " and ".join(parts)


def label(entry: dict) -> str:
    """"30 Nov · St Andrei (Orthodox)" for one suggestion entry (calendar may be "orthodox+catholic")."""
    return f"{day_text(entry['date'])} · St {entry['name']} ({calendar_text(entry['calendar'])})"
