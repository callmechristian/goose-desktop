"""Built-in reference data for profiles (CONTACTS-HUB.md 10.1): ISO 3166-1 countries, ISO 639-1 languages and the time
zones that derive "their local time". Small tables on purpose: no network, no new packages (zoneinfo is stdlib).

Countries: every ISO 3166-1 alpha-2 code with its English name and the main IANA zone (the most populated one for a
country with several), plus XK (Kosovo, user-assigned but used everywhere). MULTI_ZONE lists the countries where one zone
would often be wrong; for those the city decides (CITY_ZONES) and otherwise the profile says "several time zones".
"""

from __future__ import annotations

from datetime import datetime, timezone
import re
import unicodedata
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

# code|English name|main zone
_COUNTRY_ROWS = """
AD|Andorra|Europe/Andorra
AE|United Arab Emirates|Asia/Dubai
AF|Afghanistan|Asia/Kabul
AG|Antigua and Barbuda|America/Antigua
AI|Anguilla|America/Anguilla
AL|Albania|Europe/Tirane
AM|Armenia|Asia/Yerevan
AO|Angola|Africa/Luanda
AQ|Antarctica|Antarctica/McMurdo
AR|Argentina|America/Argentina/Buenos_Aires
AS|American Samoa|Pacific/Pago_Pago
AT|Austria|Europe/Vienna
AU|Australia|Australia/Sydney
AW|Aruba|America/Aruba
AX|Åland Islands|Europe/Mariehamn
AZ|Azerbaijan|Asia/Baku
BA|Bosnia and Herzegovina|Europe/Sarajevo
BB|Barbados|America/Barbados
BD|Bangladesh|Asia/Dhaka
BE|Belgium|Europe/Brussels
BF|Burkina Faso|Africa/Ouagadougou
BG|Bulgaria|Europe/Sofia
BH|Bahrain|Asia/Bahrain
BI|Burundi|Africa/Bujumbura
BJ|Benin|Africa/Porto-Novo
BL|Saint Barthélemy|America/St_Barthelemy
BM|Bermuda|Atlantic/Bermuda
BN|Brunei|Asia/Brunei
BO|Bolivia|America/La_Paz
BQ|Caribbean Netherlands|America/Kralendijk
BR|Brazil|America/Sao_Paulo
BS|Bahamas|America/Nassau
BT|Bhutan|Asia/Thimphu
BV|Bouvet Island|Europe/Oslo
BW|Botswana|Africa/Gaborone
BY|Belarus|Europe/Minsk
BZ|Belize|America/Belize
CA|Canada|America/Toronto
CC|Cocos (Keeling) Islands|Indian/Cocos
CD|DR Congo|Africa/Kinshasa
CF|Central African Republic|Africa/Bangui
CG|Republic of the Congo|Africa/Brazzaville
CH|Switzerland|Europe/Zurich
CI|Côte d'Ivoire|Africa/Abidjan
CK|Cook Islands|Pacific/Rarotonga
CL|Chile|America/Santiago
CM|Cameroon|Africa/Douala
CN|China|Asia/Shanghai
CO|Colombia|America/Bogota
CR|Costa Rica|America/Costa_Rica
CU|Cuba|America/Havana
CV|Cabo Verde|Atlantic/Cape_Verde
CW|Curaçao|America/Curacao
CX|Christmas Island|Indian/Christmas
CY|Cyprus|Asia/Nicosia
CZ|Czechia|Europe/Prague
DE|Germany|Europe/Berlin
DJ|Djibouti|Africa/Djibouti
DK|Denmark|Europe/Copenhagen
DM|Dominica|America/Dominica
DO|Dominican Republic|America/Santo_Domingo
DZ|Algeria|Africa/Algiers
EC|Ecuador|America/Guayaquil
EE|Estonia|Europe/Tallinn
EG|Egypt|Africa/Cairo
EH|Western Sahara|Africa/El_Aaiun
ER|Eritrea|Africa/Asmara
ES|Spain|Europe/Madrid
ET|Ethiopia|Africa/Addis_Ababa
FI|Finland|Europe/Helsinki
FJ|Fiji|Pacific/Fiji
FK|Falkland Islands|Atlantic/Stanley
FM|Micronesia|Pacific/Pohnpei
FO|Faroe Islands|Atlantic/Faroe
FR|France|Europe/Paris
GA|Gabon|Africa/Libreville
GB|United Kingdom|Europe/London
GD|Grenada|America/Grenada
GE|Georgia|Asia/Tbilisi
GF|French Guiana|America/Cayenne
GG|Guernsey|Europe/Guernsey
GH|Ghana|Africa/Accra
GI|Gibraltar|Europe/Gibraltar
GL|Greenland|America/Nuuk
GM|Gambia|Africa/Banjul
GN|Guinea|Africa/Conakry
GP|Guadeloupe|America/Guadeloupe
GQ|Equatorial Guinea|Africa/Malabo
GR|Greece|Europe/Athens
GS|South Georgia and the South Sandwich Islands|Atlantic/South_Georgia
GT|Guatemala|America/Guatemala
GU|Guam|Pacific/Guam
GW|Guinea-Bissau|Africa/Bissau
GY|Guyana|America/Guyana
HK|Hong Kong|Asia/Hong_Kong
HM|Heard Island and McDonald Islands|Indian/Kerguelen
HN|Honduras|America/Tegucigalpa
HR|Croatia|Europe/Zagreb
HT|Haiti|America/Port-au-Prince
HU|Hungary|Europe/Budapest
ID|Indonesia|Asia/Jakarta
IE|Ireland|Europe/Dublin
IL|Israel|Asia/Jerusalem
IM|Isle of Man|Europe/Isle_of_Man
IN|India|Asia/Kolkata
IO|British Indian Ocean Territory|Indian/Chagos
IQ|Iraq|Asia/Baghdad
IR|Iran|Asia/Tehran
IS|Iceland|Atlantic/Reykjavik
IT|Italy|Europe/Rome
JE|Jersey|Europe/Jersey
JM|Jamaica|America/Jamaica
JO|Jordan|Asia/Amman
JP|Japan|Asia/Tokyo
KE|Kenya|Africa/Nairobi
KG|Kyrgyzstan|Asia/Bishkek
KH|Cambodia|Asia/Phnom_Penh
KI|Kiribati|Pacific/Tarawa
KM|Comoros|Indian/Comoro
KN|Saint Kitts and Nevis|America/St_Kitts
KP|North Korea|Asia/Pyongyang
KR|South Korea|Asia/Seoul
KW|Kuwait|Asia/Kuwait
KY|Cayman Islands|America/Cayman
KZ|Kazakhstan|Asia/Almaty
LA|Laos|Asia/Vientiane
LB|Lebanon|Asia/Beirut
LC|Saint Lucia|America/St_Lucia
LI|Liechtenstein|Europe/Vaduz
LK|Sri Lanka|Asia/Colombo
LR|Liberia|Africa/Monrovia
LS|Lesotho|Africa/Maseru
LT|Lithuania|Europe/Vilnius
LU|Luxembourg|Europe/Luxembourg
LV|Latvia|Europe/Riga
LY|Libya|Africa/Tripoli
MA|Morocco|Africa/Casablanca
MC|Monaco|Europe/Monaco
MD|Moldova|Europe/Chisinau
ME|Montenegro|Europe/Podgorica
MF|Saint Martin|America/Marigot
MG|Madagascar|Indian/Antananarivo
MH|Marshall Islands|Pacific/Majuro
MK|North Macedonia|Europe/Skopje
ML|Mali|Africa/Bamako
MM|Myanmar|Asia/Yangon
MN|Mongolia|Asia/Ulaanbaatar
MO|Macao|Asia/Macau
MP|Northern Mariana Islands|Pacific/Saipan
MQ|Martinique|America/Martinique
MR|Mauritania|Africa/Nouakchott
MS|Montserrat|America/Montserrat
MT|Malta|Europe/Malta
MU|Mauritius|Indian/Mauritius
MV|Maldives|Indian/Maldives
MW|Malawi|Africa/Blantyre
MX|Mexico|America/Mexico_City
MY|Malaysia|Asia/Kuala_Lumpur
MZ|Mozambique|Africa/Maputo
NA|Namibia|Africa/Windhoek
NC|New Caledonia|Pacific/Noumea
NE|Niger|Africa/Niamey
NF|Norfolk Island|Pacific/Norfolk
NG|Nigeria|Africa/Lagos
NI|Nicaragua|America/Managua
NL|Netherlands|Europe/Amsterdam
NO|Norway|Europe/Oslo
NP|Nepal|Asia/Kathmandu
NR|Nauru|Pacific/Nauru
NU|Niue|Pacific/Niue
NZ|New Zealand|Pacific/Auckland
OM|Oman|Asia/Muscat
PA|Panama|America/Panama
PE|Peru|America/Lima
PF|French Polynesia|Pacific/Tahiti
PG|Papua New Guinea|Pacific/Port_Moresby
PH|Philippines|Asia/Manila
PK|Pakistan|Asia/Karachi
PL|Poland|Europe/Warsaw
PM|Saint Pierre and Miquelon|America/Miquelon
PN|Pitcairn Islands|Pacific/Pitcairn
PR|Puerto Rico|America/Puerto_Rico
PS|Palestine|Asia/Gaza
PT|Portugal|Europe/Lisbon
PW|Palau|Pacific/Palau
PY|Paraguay|America/Asuncion
QA|Qatar|Asia/Qatar
RE|Réunion|Indian/Reunion
RO|Romania|Europe/Bucharest
RS|Serbia|Europe/Belgrade
RU|Russia|Europe/Moscow
RW|Rwanda|Africa/Kigali
SA|Saudi Arabia|Asia/Riyadh
SB|Solomon Islands|Pacific/Guadalcanal
SC|Seychelles|Indian/Mahe
SD|Sudan|Africa/Khartoum
SE|Sweden|Europe/Stockholm
SG|Singapore|Asia/Singapore
SH|Saint Helena|Atlantic/St_Helena
SI|Slovenia|Europe/Ljubljana
SJ|Svalbard and Jan Mayen|Arctic/Longyearbyen
SK|Slovakia|Europe/Bratislava
SL|Sierra Leone|Africa/Freetown
SM|San Marino|Europe/San_Marino
SN|Senegal|Africa/Dakar
SO|Somalia|Africa/Mogadishu
SR|Suriname|America/Paramaribo
SS|South Sudan|Africa/Juba
ST|São Tomé and Príncipe|Africa/Sao_Tome
SV|El Salvador|America/El_Salvador
SX|Sint Maarten|America/Lower_Princes
SY|Syria|Asia/Damascus
SZ|Eswatini|Africa/Mbabane
TC|Turks and Caicos Islands|America/Grand_Turk
TD|Chad|Africa/Ndjamena
TF|French Southern Territories|Indian/Kerguelen
TG|Togo|Africa/Lome
TH|Thailand|Asia/Bangkok
TJ|Tajikistan|Asia/Dushanbe
TK|Tokelau|Pacific/Fakaofo
TL|Timor-Leste|Asia/Dili
TM|Turkmenistan|Asia/Ashgabat
TN|Tunisia|Africa/Tunis
TO|Tonga|Pacific/Tongatapu
TR|Türkiye|Europe/Istanbul
TT|Trinidad and Tobago|America/Port_of_Spain
TV|Tuvalu|Pacific/Funafuti
TW|Taiwan|Asia/Taipei
TZ|Tanzania|Africa/Dar_es_Salaam
UA|Ukraine|Europe/Kyiv
UG|Uganda|Africa/Kampala
UM|U.S. Minor Outlying Islands|Pacific/Midway
US|United States|America/New_York
UY|Uruguay|America/Montevideo
UZ|Uzbekistan|Asia/Tashkent
VA|Vatican City|Europe/Vatican
VC|Saint Vincent and the Grenadines|America/St_Vincent
VE|Venezuela|America/Caracas
VG|British Virgin Islands|America/Tortola
VI|U.S. Virgin Islands|America/St_Thomas
VN|Vietnam|Asia/Ho_Chi_Minh
VU|Vanuatu|Pacific/Efate
WF|Wallis and Futuna|Pacific/Wallis
WS|Samoa|Pacific/Apia
YE|Yemen|Asia/Aden
YT|Mayotte|Indian/Mayotte
ZA|South Africa|Africa/Johannesburg
ZM|Zambia|Africa/Lusaka
ZW|Zimbabwe|Africa/Harare
"""
EXTRA_COUNTRY_ROWS = "XK|Kosovo|Europe/Belgrade"

# One zone is often wrong for these: the city decides, else "several time zones".
MULTI_ZONE = frozenset("AQ AU BR CA CD CL FM GL ID KI MH MX PF RU UM US".split())

# country -> {folded city: zone}. Only for MULTI_ZONE countries (others have one main zone).
_CITY_ROWS = {
    "US": {"new york": "America/New_York", "boston": "America/New_York", "washington": "America/New_York",
           "philadelphia": "America/New_York", "miami": "America/New_York", "atlanta": "America/New_York",
           "detroit": "America/Detroit", "chicago": "America/Chicago", "houston": "America/Chicago",
           "dallas": "America/Chicago", "austin": "America/Chicago", "minneapolis": "America/Chicago",
           "denver": "America/Denver", "phoenix": "America/Phoenix", "salt lake city": "America/Denver",
           "los angeles": "America/Los_Angeles", "san francisco": "America/Los_Angeles",
           "san diego": "America/Los_Angeles", "san jose": "America/Los_Angeles", "seattle": "America/Los_Angeles",
           "portland": "America/Los_Angeles", "las vegas": "America/Los_Angeles", "anchorage": "America/Anchorage",
           "honolulu": "Pacific/Honolulu"},
    "CA": {"toronto": "America/Toronto", "ottawa": "America/Toronto", "montreal": "America/Toronto",
           "quebec": "America/Toronto", "winnipeg": "America/Winnipeg", "calgary": "America/Edmonton",
           "edmonton": "America/Edmonton", "vancouver": "America/Vancouver", "victoria": "America/Vancouver",
           "halifax": "America/Halifax", "st john's": "America/St_Johns"},
    "AU": {"sydney": "Australia/Sydney", "melbourne": "Australia/Melbourne", "canberra": "Australia/Sydney",
           "brisbane": "Australia/Brisbane", "perth": "Australia/Perth", "adelaide": "Australia/Adelaide",
           "darwin": "Australia/Darwin", "hobart": "Australia/Hobart"},
    "BR": {"sao paulo": "America/Sao_Paulo", "rio de janeiro": "America/Sao_Paulo", "brasilia": "America/Sao_Paulo",
           "belo horizonte": "America/Sao_Paulo", "salvador": "America/Bahia", "recife": "America/Recife",
           "fortaleza": "America/Fortaleza", "manaus": "America/Manaus", "curitiba": "America/Sao_Paulo",
           "porto alegre": "America/Sao_Paulo"},
    "RU": {"moscow": "Europe/Moscow", "saint petersburg": "Europe/Moscow", "st petersburg": "Europe/Moscow",
           "kazan": "Europe/Moscow", "kaliningrad": "Europe/Kaliningrad", "yekaterinburg": "Asia/Yekaterinburg",
           "novosibirsk": "Asia/Novosibirsk", "krasnoyarsk": "Asia/Krasnoyarsk", "irkutsk": "Asia/Irkutsk",
           "vladivostok": "Asia/Vladivostok"},
    "MX": {"mexico city": "America/Mexico_City", "guadalajara": "America/Mexico_City",
           "monterrey": "America/Monterrey", "cancun": "America/Cancun", "tijuana": "America/Tijuana",
           "merida": "America/Merida"},
    "ID": {"jakarta": "Asia/Jakarta", "bandung": "Asia/Jakarta", "surabaya": "Asia/Jakarta",
           "bali": "Asia/Makassar", "denpasar": "Asia/Makassar", "makassar": "Asia/Makassar",
           "jayapura": "Asia/Jayapura"},
    "CL": {"santiago": "America/Santiago", "valparaiso": "America/Santiago", "punta arenas": "America/Punta_Arenas"},
    "CD": {"kinshasa": "Africa/Kinshasa", "lubumbashi": "Africa/Lubumbashi"},
    "GL": {"nuuk": "America/Nuuk"},
}

# code|English name
_LANGUAGE_ROWS = """
af|Afrikaans
am|Amharic
ar|Arabic
az|Azerbaijani
be|Belarusian
bg|Bulgarian
bn|Bengali
bs|Bosnian
ca|Catalan
cs|Czech
cy|Welsh
da|Danish
de|German
el|Greek
en|English
eo|Esperanto
es|Spanish
et|Estonian
eu|Basque
fa|Persian
fi|Finnish
fo|Faroese
fr|French
ga|Irish
gl|Galician
gu|Gujarati
ha|Hausa
he|Hebrew
hi|Hindi
hr|Croatian
hu|Hungarian
hy|Armenian
id|Indonesian
ig|Igbo
is|Icelandic
it|Italian
ja|Japanese
ka|Georgian
kk|Kazakh
km|Khmer
kn|Kannada
ko|Korean
ku|Kurdish
ky|Kyrgyz
la|Latin
lb|Luxembourgish
lo|Lao
lt|Lithuanian
lv|Latvian
mk|Macedonian
ml|Malayalam
mn|Mongolian
mr|Marathi
ms|Malay
mt|Maltese
my|Burmese
ne|Nepali
nl|Dutch
no|Norwegian
pa|Punjabi
pl|Polish
ps|Pashto
pt|Portuguese
ro|Romanian
ru|Russian
sk|Slovak
sl|Slovene
so|Somali
sq|Albanian
sr|Serbian
sv|Swedish
sw|Swahili
ta|Tamil
te|Telugu
tg|Tajik
th|Thai
tk|Turkmen
tl|Tagalog
tr|Turkish
uk|Ukrainian
ur|Urdu
uz|Uzbek
vi|Vietnamese
xh|Xhosa
yi|Yiddish
yo|Yoruba
zh|Chinese
zu|Zulu
"""


def _rows(text: str) -> list:
    return [tuple(part.strip() for part in line.split("|")) for line in text.strip().splitlines() if line.strip()]


COUNTRIES = {code: {"code": code, "name": name, "zone": zone} for code, name, zone in _rows(_COUNTRY_ROWS)}
OFFICIAL_COUNTRY_COUNT = len(COUNTRIES)
for _code, _name, _zone in _rows(EXTRA_COUNTRY_ROWS):
    COUNTRIES[_code] = {"code": _code, "name": _name, "zone": _zone}
LANGUAGES = {code: {"code": code, "name": name} for code, name in _rows(_LANGUAGE_ROWS)}
COUNTRY_BY_NAME: dict = {}


def fold(text) -> str:
    folded = unicodedata.normalize("NFKD", str(text or "").casefold())
    folded = "".join(char for char in folded if not unicodedata.combining(char))
    return re.sub(r"[^a-z0-9]+", " ", folded).strip()


# Spellings people write in an address, besides the English names above.
_COUNTRY_ALIASES = {
    "romania": "RO", "romana": "RO", "deutschland": "DE", "osterreich": "AT", "espana": "ES", "italia": "IT",
    "belgique": "BE", "belgie": "BE", "nederland": "NL", "holland": "NL", "schweiz": "CH", "suisse": "CH", "svizzera": "CH",
    "uk": "GB", "u k": "GB", "great britain": "GB", "england": "GB", "scotland": "GB", "wales": "GB", "britain": "GB",
    "usa": "US", "u s a": "US", "u s": "US", "united states of america": "US", "america": "US",
    "turkey": "TR", "turkiye": "TR", "czech republic": "CZ", "ceska republika": "CZ", "polska": "PL",
    "magyarorszag": "HU", "ellada": "GR", "hellas": "GR", "moldova republic of": "MD", "republica moldova": "MD",
    "russian federation": "RU", "south korea": "KR", "republic of korea": "KR", "viet nam": "VN",
    "ukraina": "UA", "bulgaria": "BG", "sverige": "SE", "norge": "NO", "danmark": "DK", "suomi": "FI",
    "emirates": "AE", "uae": "AE", "holy see": "VA", "macedonia": "MK", "swaziland": "SZ", "burma": "MM",
    "ivory coast": "CI", "cote d ivoire": "CI", "cape verde": "CV", "east timor": "TL", "congo kinshasa": "CD",
}
for _info in COUNTRIES.values():
    COUNTRY_BY_NAME[fold(_info["name"])] = _info["code"]
COUNTRY_BY_NAME.update(_COUNTRY_ALIASES)


def is_country(code) -> bool:
    return isinstance(code, str) and code.upper() in COUNTRIES


def country_code(text) -> str:
    """The ISO code for a code or a country name as written in an address ("Romania", "ro", "Deutschland"), else ""."""
    raw = str(text or "").strip()
    if not raw:
        return ""
    if re.fullmatch(r"[A-Za-z]{2}", raw) and raw.upper() in COUNTRIES:
        return raw.upper()
    return COUNTRY_BY_NAME.get(fold(raw), "")


def country_name(code) -> str:
    info = COUNTRIES.get(str(code or "").upper())
    return info["name"] if info else str(code or "").upper()


def flag(code) -> str:
    """The flag emoji of a two-letter code (regional indicator symbols); "" when it is not two letters."""
    code = str(code or "").upper()
    if not re.fullmatch(r"[A-Z]{2}", code):
        return ""
    return "".join(chr(0x1F1E6 + ord(letter) - 65) for letter in code)


def language_name(code) -> str:
    info = LANGUAGES.get(str(code or "").lower())
    return info["name"] if info else str(code or "")


def country_list() -> list:
    """[{code, name, flag}] by name, for the pickers."""
    return [{"code": info["code"], "name": info["name"], "flag": flag(info["code"])}
            for info in sorted(COUNTRIES.values(), key=lambda item: fold(item["name"]))]


def language_list() -> list:
    return [dict(info) for info in sorted(LANGUAGES.values(), key=lambda item: item["name"])]


def zone_info(name: str):
    try:
        return ZoneInfo(name)
    except (ZoneInfoNotFoundError, ValueError):
        if name == "Europe/Kyiv":
            try:
                return ZoneInfo("Europe/Kiev")
            except ZoneInfoNotFoundError:
                return None
        return None


def zone_for(code, city: str = "") -> str:
    """The IANA zone of a country (and city), "" when the country has several zones and the city does not decide,
    or the country is unknown."""
    code = str(code or "").upper()
    info = COUNTRIES.get(code)
    if info is None:
        return ""
    if code in MULTI_ZONE:
        return _CITY_ROWS.get(code, {}).get(fold(city), "")
    return info["zone"]


def local_time(code, city: str = "", now: datetime | None = None, home: str | None = None) -> dict | None:
    """Their local time, derived from the country (and the city for countries with several zones).

    now: an aware datetime (default: the current time). home: an IANA zone to compare with (the user's own).
    Returns None for an unknown country; {"several": True, "country"} when the country has several zones and the city
    does not decide; else {"zone", "time": "14:32", "weekday": "Wed", "date", "offset_hours": hours ahead of home
    (when home is given), "several": False}."""
    code = str(code or "").upper()
    if code not in COUNTRIES:
        return None
    zone = zone_for(code, city)
    if not zone:
        return {"several": True, "country": code, "zone": "", "time": "", "weekday": "", "date": ""}
    info = zone_info(zone)
    if info is None:
        return None
    moment = (now or datetime.now(timezone.utc)).astimezone(info)
    result = {"several": False, "country": code, "zone": zone, "time": moment.strftime("%H:%M"),
              "weekday": moment.strftime("%a"), "date": moment.strftime("%Y-%m-%d"),
              "offset": moment.utcoffset().total_seconds() / 3600}
    if home:
        mine = zone_info(home)
        if mine is not None:
            there, here = moment.utcoffset(), (now or datetime.now(timezone.utc)).astimezone(mine).utcoffset()
            result["offset_hours"] = (there - here).total_seconds() / 3600
    return result
