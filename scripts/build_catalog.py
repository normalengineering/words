#!/usr/bin/env python3
"""Build the bundled StarDict download catalog for Words.

Usage (from the repository root):

    python3 -I scripts/build_catalog.py --output Words/Resources/catalog.json
    python3 -I scripts/build_catalog.py --output ... --no-sizes   # skip size lookups

Every source is read straight from its upstream project on each run (nothing
is vendored):

* FreeDict            https://freedict.org/freedict-database.json
* reader.dict         monolingual Wiktionary dictionaries by ebook-reader-dict.
      The GitHub releases of BoboTiG/ebook-reader-dict are checked first; they
      no longer carry assets and point to reader-dict.com, whose download pages
      publish the StarDict file as /file/<lang>/dict-<lang>-<lang>.zip (naming
      from wikidict/converters/stardict.py: "dict-{lang_src}-{lang_dst}.zip").
* Vuizur/Wiktionary-Dictionaries   (GitHub git tree; languages are taken from
      the file names "<From>-<To> Wiktionary dictionary stardict.tar.gz"
      through WIKTIONARY_LANGUAGES below; unmappable files are skipped)
* WikDict             https://download.wikdict.com/dictionaries/stardict/
* OVDP mirror         khoicandev/ovdp-mirror (GitHub git tree, "<from>-<to>.tar.gz"
      with ISO 639-1 codes per its README)
* jpn-stardicts       JMdict / JMnedict, download links and licenses from the
      README of cyphar/jpn-stardicts

Sizes come from upstream metadata where published (FreeDict, GitHub git trees)
and otherwise from concurrent HEAD requests (ranged-GET fallback). A failed
lookup keeps the size from the existing --output file, if any; otherwise the
size is omitted. Archives are never downloaded.

Set GITHUB_TOKEN to authenticate GitHub API calls (it is only ever sent to
api.github.com).  Standard library only.
"""

import argparse
import concurrent.futures
import datetime
import email.utils
import hashlib
import html
import json
import math
import os
import re
import sys
import tempfile
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

FREEDICT_DB_URL = "https://freedict.org/freedict-database.json"
ERD_RELEASES_API = "https://api.github.com/repos/BoboTiG/ebook-reader-dict/releases"
READER_DICT_BASE = "https://www.reader-dict.com"
VUIZUR_REPO = "Vuizur/Wiktionary-Dictionaries"
VUIZUR_LICENSE = "CC BY-SA 3.0 / GFDL"  # repo README: dual-licensed like Wiktionary
WIKDICT_INDEX = "https://download.wikdict.com/dictionaries/stardict/"
WIKDICT_HOMEPAGE = "https://www.wikdict.com/"
WIKDICT_LICENSE = "CC BY-SA 4.0"  # as stated in the .ifo of the WikDict StarDict files
OVDP_REPO = "khoicandev/ovdp-mirror"
OVDP_HOMEPAGE = "https://sourceforge.net/projects/ovdp/"
JPN_STARDICTS_REPO = "cyphar/jpn-stardicts"

USER_AGENT = "Words-catalog-builder/1.0 (+python-urllib)"
HTTP_TIMEOUT = 30
HEAD_TIMEOUT = 15
HEAD_WORKERS = 16
HOST_CONCURRENCY = 8  # per host, so one slow/strict server does not get 16 parallel requests

COLLECTIONS = ("Wiktionary", "FreeDict", "Other")
# Dedup priority when the same URL appears in several lists.
SOURCE_PRIORITY = ("freedict", "ebook-reader-dict", "wikdict", "vuizur", "ovdp", "jpn-stardicts")

SUPPORTED_ARCHIVES = (".tar.gz", ".tgz", ".tar.xz", ".zip", ".tar")
KNOWN_UNSUPPORTED = (".tar.bz2", ".tbz2", ".bz2", ".7z", ".rar", ".tar.zst", ".zst", ".tar.lz", ".lzma", ".dz")

ATTRIBUTION = (
    "Dictionary content by Wiktionary contributors (CC BY-SA) and the other projects listed here. "
    "Catalog compiled from FreeDict (freedict.org), WikDict (wikdict.com; Wiktionary data via DBnary), "
    "reader.dict (reader-dict.com, github.com/BoboTiG/ebook-reader-dict), "
    "Vuizur's Wiktionary-Dictionaries (github.com/Vuizur/Wiktionary-Dictionaries; kaikki.org/wiktextract data), "
    "the Open Vietnamese Dictionary Project (sourceforge.net/projects/ovdp, via github.com/khoicandev/ovdp-mirror) "
    "and JMdict/JMnedict by the Electronic Dictionary Research and Development Group "
    "(via github.com/cyphar/jpn-stardicts). Each dictionary remains the work of its authors "
    "and is distributed under its own license."
)

# --------------------------------------------------------------------------
# Languages
# --------------------------------------------------------------------------

# ISO 639-1 code, ISO 639-2/T (= 639-3) code, ISO 639-2/B code if different, English name.
_ISO639 = """
aa aar - Afar|ab abk - Abkhazian|ae ave - Avestan|af afr - Afrikaans|ak aka - Akan
am amh - Amharic|an arg - Aragonese|ar ara - Arabic|as asm - Assamese|av ava - Avaric
ay aym - Aymara|az aze - Azerbaijani|ba bak - Bashkir|be bel - Belarusian|bg bul - Bulgarian
bh bih - Bihari|bi bis - Bislama|bm bam - Bambara|bn ben - Bengali|bo bod tib Tibetan
br bre - Breton|bs bos - Bosnian|ca cat - Catalan|ce che - Chechen|ch cha - Chamorro
co cos - Corsican|cr cre - Cree|cs ces cze Czech|cu chu - Church Slavonic|cv chv - Chuvash
cy cym wel Welsh|da dan - Danish|de deu ger German|dv div - Dhivehi|dz dzo - Dzongkha
ee ewe - Ewe|el ell gre Greek|en eng - English|eo epo - Esperanto|es spa - Spanish
et est - Estonian|eu eus baq Basque|fa fas per Persian|ff ful - Fula|fi fin - Finnish
fj fij - Fijian|fo fao - Faroese|fr fra fre French|fy fry - Western Frisian|ga gle - Irish
gd gla - Scottish Gaelic|gl glg - Galician|gn grn - Guarani|gu guj - Gujarati|gv glv - Manx
ha hau - Hausa|he heb - Hebrew|hi hin - Hindi|ho hmo - Hiri Motu|hr hrv - Croatian
ht hat - Haitian Creole|hu hun - Hungarian|hy hye arm Armenian|hz her - Herero|ia ina - Interlingua
id ind - Indonesian|ie ile - Interlingue|ig ibo - Igbo|ii iii - Sichuan Yi|ik ipk - Inupiaq
io ido - Ido|is isl ice Icelandic|it ita - Italian|iu iku - Inuktitut|ja jpn - Japanese
jv jav - Javanese|ka kat geo Georgian|kg kon - Kongo|ki kik - Kikuyu|kj kua - Kuanyama
kk kaz - Kazakh|kl kal - Greenlandic|km khm - Khmer|kn kan - Kannada|ko kor - Korean
kr kau - Kanuri|ks kas - Kashmiri|ku kur - Kurdish|kv kom - Komi|kw cor - Cornish
ky kir - Kyrgyz|la lat - Latin|lb ltz - Luxembourgish|lg lug - Ganda|li lim - Limburgish
ln lin - Lingala|lo lao - Lao|lt lit - Lithuanian|lu lub - Luba-Katanga|lv lav - Latvian
mg mlg - Malagasy|mh mah - Marshallese|mi mri mao Maori|mk mkd mac Macedonian|ml mal - Malayalam
mn mon - Mongolian|mr mar - Marathi|ms msa may Malay|mt mlt - Maltese|my mya bur Burmese
na nau - Nauru|nb nob - Norwegian Bokmål|nd nde - North Ndebele|ne nep - Nepali|ng ndo - Ndonga
nl nld dut Dutch|nn nno - Norwegian Nynorsk|no nor - Norwegian|nr nbl - South Ndebele|nv nav - Navajo
ny nya - Chichewa|oc oci - Occitan|oj oji - Ojibwe|om orm - Oromo|or ori - Odia
os oss - Ossetian|pa pan - Punjabi|pi pli - Pali|pl pol - Polish|ps pus - Pashto
pt por - Portuguese|qu que - Quechua|rm roh - Romansh|rn run - Kirundi|ro ron rum Romanian
ru rus - Russian|rw kin - Kinyarwanda|sa san - Sanskrit|sc srd - Sardinian|sd snd - Sindhi
se sme - Northern Sami|sg sag - Sango|si sin - Sinhala|sk slk slo Slovak|sl slv - Slovenian
sm smo - Samoan|sn sna - Shona|so som - Somali|sq sqi alb Albanian|sr srp - Serbian
ss ssw - Swati|st sot - Southern Sotho|su sun - Sundanese|sv swe - Swedish|sw swa - Swahili
ta tam - Tamil|te tel - Telugu|tg tgk - Tajik|th tha - Thai|ti tir - Tigrinya
tk tuk - Turkmen|tl tgl - Tagalog|tn tsn - Tswana|to ton - Tongan|tr tur - Turkish
ts tso - Tsonga|tt tat - Tatar|tw twi - Twi|ty tah - Tahitian|ug uig - Uyghur
uk ukr - Ukrainian|ur urd - Urdu|uz uzb - Uzbek|ve ven - Venda|vi vie - Vietnamese
vo vol - Volapük|wa wln - Walloon|wo wol - Wolof|xh xho - Xhosa|yi yid - Yiddish
yo yor - Yoruba|za zha - Zhuang|zh zho chi Chinese|zu zul - Zulu
"""

ISO1_NAMES = {}       # "de" -> "German"
TO_ISO1 = {}          # "deu"/"ger" -> "de"
for _rec in _ISO639.replace("\n", "|").split("|"):
    _rec = _rec.strip()
    if not _rec:
        continue
    _c1, _c2t, _c2b, _name = _rec.split(" ", 3)
    ISO1_NAMES[_c1] = _name
    TO_ISO1[_c2t] = _c1
    if _c2b != "-":
        TO_ISO1[_c2b] = _c1

# Individual ISO 639-3 languages folded into the ISO 639-1 macrolanguage they
# are the standard variety of (e.g. Mandarin -> zh, Kiswahili -> sw).
TO_ISO1.update({
    "cmn": "zh", "arb": "ar", "swh": "sw", "pes": "fa", "zsm": "ms", "lvs": "lv",
    "ekk": "et", "khk": "mn", "uzn": "uz", "plt": "mg", "ydd": "yi", "azj": "az",
    "npi": "ne", "ory": "or", "mol": "ro",
})

# English names for codes without an ISO 639-1 code (used for display names).
ISO3_NAMES = {
    "ang": "Old English", "ast": "Asturian", "ckb": "Central Kurdish", "enm": "Middle English",
    "fro": "Old French", "frm": "Middle French", "grc": "Ancient Greek", "haw": "Hawaiian",
    "hbs": "Serbo-Croatian", "jbo": "Lojban", "kha": "Khasi", "kmr": "Northern Kurdish",
    "nds": "Low German", "non": "Old Norse", "rom": "Romani", "scn": "Sicilian",
    "tok": "Toki Pona", "yue": "Cantonese", "got": "Gothic", "sga": "Old Irish",
    "chr": "Cherokee", "ota": "Ottoman Turkish", "lld": "Ladin", "vec": "Venetian",
}

# English Wiktionary language names (as used in Vuizur's file names) -> ISO code,
# for names that differ from the ISO 639-1 names above. Names that have no
# ISO 639-1/639-3 code (proto-languages, "Translingual", Wiktionary-only codes
# such as Old Swedish or Westrobothnian) are deliberately absent, so those
# files are skipped rather than guessed.
WIKTIONARY_LANGUAGES = {
    "Abkhaz": "ab", "Adyghe": "ady", "Aghwan": "xag", "Ainu": "ain", "Akkadian": "akk",
    "Alemannic German": "gsw", "Amis": "ami", "Ancient Greek": "grc", "Anguthimri": "awg",
    "Aramaic": "arc", "Aromanian": "rup", "Assyrian Neo-Aramaic": "aii", "Asturian": "ast",
    "Avar": "av", "Balinese": "ban", "Baluchi": "bal", "Bavarian": "bar", "Bikol Central": "bcl",
    "Brunei Malay": "kxd", "Buryat": "bua", "Cahuilla": "chl", "Cantonese": "yue", "Cebuano": "ceb",
    "Central Atlas Tamazight": "tzm", "Central Huasteca Nahuatl": "nch", "Central Nahuatl": "nhn",
    "Cherokee": "chr", "Chickasaw": "cic", "Choctaw": "cho", "Chuukese": "chk", "Cimbrian": "cim",
    "Classical Nahuatl": "nci", "Classical Syriac": "syc", "Coptic": "cop", "Crimean Tatar": "crh",
    "Dalmatian": "dlm", "Dupaningan Agta": "duo", "Eastern Huasteca Nahuatl": "nhe",
    "Eastern Mari": "mhr", "Egyptian Arabic": "arz", "Emilian": "egl", "Erzya": "myv",
    "Evenki": "evn", "Franco-Provençal": "frp", "Friulian": "fur", "Gamilaraay": "kld",
    "Garo": "grt", "Ge'ez": "gez", "German Low German": "nds", "Gothic": "got", "Guaraní": "gn",
    "Gulf Arabic": "afb", "Hawaiian": "haw", "Hijazi Arabic": "acw", "Hiligaynon": "hil",
    "Hunsrik": "hrx", "Iban": "iba", "Ilocano": "ilo", "Inari Sami": "smn", "Ingrian": "izh",
    "Jeju": "jje", "Kabardian": "kbd", "Kabuverdianu": "kea", "Kalasha": "kls",
    "Kapampangan": "pam", "Karao": "kyj", "Karelian": "krl", "Kashubian": "csb", "Kavalan": "ckv",
    "Komi-Zyrian": "kpv", "Konkani": "kok", "Kumyk": "kum", "Ladin": "lld", "Ladino": "lad",
    "Lakota": "lkt", "Latgalian": "ltg", "Laz": "lzz", "Ligurian": "lij", "Lindu": "klw",
    "Livonian": "liv", "Livvi": "olo", "Lombard": "lmo", "Louisiana Creole French": "lou",
    "Low German": "nds", "Lower Sorbian": "dsb", "Lule Sami": "smj", "Lushootseed": "lut",
    "Lü": "khb", "Magahi": "mag", "Makasar": "mak", "Manchu": "mnc", "Mandarin": "cmn",
    "Mapudungun": "arn", "Maquiritari": "mch", "Maranao": "mrw", "Mauritian Creole": "mfe",
    "Middle Armenian": "axm", "Middle Dutch": "dum", "Middle English": "enm",
    "Middle French": "frm", "Middle Irish": "mga", "Middle Korean": "okm", "Min Nan": "nan",
    "Mingrelian": "xmf", "Mirandese": "mwl", "Mohawk": "moh", "Moksha": "mdf", "Mon": "mnw",
    "Moroccan Arabic": "ary", "Nanai": "gld", "Neapolitan": "nap", "Nivkh": "niv",
    "Norman": "nrf", "North Frisian": "frr", "Northern Kurdish": "kmr", "Northern Ndebele": "nd",
    "Okinawan": "ryu", "Old Armenian": "xcl", "Old Church Slavonic": "cu", "Old Dutch": "odt",
    "Old East Slavic": "orv", "Old English": "ang", "Old French": "fro", "Old Frisian": "ofs",
    "Old Georgian": "oge", "Old High German": "goh", "Old Irish": "sga", "Old Japanese": "ojp",
    "Old Javanese": "kaw", "Old Norse": "non", "Old Occitan": "pro", "Old Saxon": "osx",
    "Old Spanish": "osp", "Oriya": "or", "Ottoman Turkish": "ota", "Papiamentu": "pap",
    "Pennsylvania German": "pdc", "Phalura": "phl", "Piedmontese": "pms", "Pite Sami": "sje",
    "Plautdietsch": "pdt", "Romagnol": "rgn", "Romani": "rom", "Romansch": "rm",
    "Rwanda-Rundi": "rw", "Sakizaya": "szy", "Sambali": "xsb", "Saterland Frisian": "stq",
    "Scots": "sco", "Serbo-Croatian": "hbs", "Shan": "shn", "Sicilian": "scn", "Silesian": "szl",
    "Skolt Sami": "sms", "Slovene": "sl", "Sotho": "st",
    "South Levantine Arabic": "apc",  # ISO 639-3 ajp was merged into apc (Levantine Arabic) in 2023
    "Southern Altai": "alt", "Southern Ndebele": "nr", "Sranan Tongo": "srn", "Sumerian": "sux",
    "Swazi": "ss", "Tangut": "txg", "Taos": "twf", "Tausug": "tsg", "Ternate": "tft",
    "Tetelcingo Nahuatl": "nhg", "Tetum": "tet", "Tocharian A": "xto", "Tocharian B": "txb",
    "Tok Pisin": "tpi", "Tokelauan": "tkl", "Tuvan": "tyv", "Tày": "tyz", "Ugaritic": "uga",
    "Unami": "unm", "Upper Sorbian": "hsb", "Urak Lawoi'": "urk", "Venetian": "vec", "Veps": "vep",
    "Vilamovian": "wym", "Votic": "vot", "Võro": "vro", "Waray-Waray": "war", "West Frisian": "fy",
    "West Makian": "mqs", "Yakut": "sah", "Yogad": "yog", "Yola": "yol", "Yucatec Maya": "yua",
    "Zazaki": "zza",
}


def _nfc(s):
    return unicodedata.normalize("NFC", s)


_NAME_TO_CODE = {_nfc(n): c for c, n in ISO1_NAMES.items()}
_NAME_TO_CODE.update({_nfc(n): c for n, c in WIKTIONARY_LANGUAGES.items()})


def norm_lang(code):
    """Normalize to ISO 639-1 when one exists, else ISO 639-3; None if not an ISO code."""
    if not isinstance(code, str):
        return None
    c = code.strip().lower().replace("_", "-")
    if re.fullmatch(r"[a-z]{2}", c):
        return c if c in ISO1_NAMES else None
    if re.fullmatch(r"[a-z]{3}", c):
        return TO_ISO1.get(c, c)
    m = re.fullmatch(r"([a-z]{2,3})-[a-z]{2}|([a-z]{2,3})-[a-z]{4}", c)  # region/script subtags
    if m:
        return norm_lang(m.group(1) or m.group(2))
    return None


def lang_from_name(name):
    code = _NAME_TO_CODE.get(_nfc(name.strip()))
    return norm_lang(code) if code else None


_CODE_TO_WIKTIONARY_NAME = {}
for _n, _c in sorted(WIKTIONARY_LANGUAGES.items()):
    _CODE_TO_WIKTIONARY_NAME.setdefault(norm_lang(_c), _n)


def known_lang_name(code):
    """The English name for a code, or None when there's none in the tables above."""
    return ISO1_NAMES.get(code) or ISO3_NAMES.get(code) or _CODE_TO_WIKTIONARY_NAME.get(code)


def lang_name(code):
    return known_lang_name(code) or (code or "?")


def language_names(entries):
    """English names for every language code in the catalog. The app uses them when the device
    has no name of its own for a code (often the case for historical and regional languages)."""
    codes = {e.get(k) for e in entries for k in ("from", "to")} - {None}
    return {c: n for c in sorted(codes) if (n := known_lang_name(c))}


# --------------------------------------------------------------------------
# HTTP
# --------------------------------------------------------------------------

def log(*args):
    print(*args, file=sys.stderr, flush=True)


def _request(url, method="GET", headers=None, github_auth=False):
    req = urllib.request.Request(url, method=method, headers={"User-Agent": USER_AGENT, **(headers or {})})
    token = os.environ.get("GITHUB_TOKEN")
    if github_auth and token and urllib.parse.urlsplit(url).hostname == "api.github.com":
        # Unredirected: never forwarded if the API redirects to another host.
        req.add_unredirected_header("Authorization", "Bearer " + token)
    return req


def http_get(url, headers=None, github_auth=False, attempts=3):
    last = None
    for i in range(attempts):
        try:
            with urllib.request.urlopen(_request(url, "GET", headers, github_auth), timeout=HTTP_TIMEOUT) as r:
                return r.read(), r
        except urllib.error.HTTPError as e:
            last = e
            if e.code < 500 and e.code != 429:
                raise
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            last = e
        time.sleep(1.5 * (i + 1))
    raise last


def get_text(url, **kw):
    body, _ = http_get(url, **kw)
    return body.decode("utf-8")


def get_json(url, **kw):
    return json.loads(get_text(url, **kw))


def github_api(path):
    return get_json("https://api.github.com/" + path, github_auth=True)


def github_tree(repo):
    """(repo metadata, list of blob dicts with path/size) for the default branch."""
    meta = github_api("repos/" + repo)
    tree = github_api("repos/%s/git/trees/%s?recursive=1" % (repo, urllib.parse.quote(meta["default_branch"])))
    if tree.get("truncated"):
        raise RuntimeError("git tree of %s is truncated" % repo)
    return meta, [t for t in tree.get("tree", []) if t.get("type") == "blob"]


def raw_github_url(repo, branch, path):
    return "https://raw.githubusercontent.com/%s/%s/%s" % (repo, urllib.parse.quote(branch), urllib.parse.quote(path))


class RateLimited(Exception):
    pass


_hosts = {}
_hosts_lock = threading.Lock()


def _host_state(url):
    host = (urllib.parse.urlsplit(url).hostname or "").lower()
    with _hosts_lock:
        st = _hosts.get(host)
        if st is None:
            st = _hosts[host] = {"sem": threading.BoundedSemaphore(HOST_CONCURRENCY), "blocked": None}
        return st


def _retry_after_seconds(header, default):
    ra = (header or "").strip()
    if not ra:
        return default
    if ra.isdigit():
        return int(ra)
    try:
        dt = email.utils.parsedate_to_datetime(ra)
    except (TypeError, ValueError, IndexError, OverflowError):
        return default
    if dt is None:
        return default
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    delta = (dt - datetime.datetime.now(datetime.timezone.utc)).total_seconds()
    return max(0, math.ceil(delta))


def open_paced(req, timeout):
    """urlopen() with a per-host concurrency cap.

    On HTTP 429 waits for Retry-After (up to 30 s) and retries; if the server
    asks for a longer pause, the host is skipped for the rest of the run
    rather than hammered further.
    """
    st = _host_state(req.full_url)
    for attempt in range(3):
        if st["blocked"]:
            raise RateLimited(st["blocked"])
        with st["sem"]:
            try:
                return urllib.request.urlopen(req, timeout=timeout)
            except urllib.error.HTTPError as e:
                if e.code != 429:
                    raise
                header = e.headers.get("Retry-After") if e.headers else None
                wait = _retry_after_seconds(header, 5 * (attempt + 1))
                if wait > 30:
                    st["blocked"] = "HTTP 429, host asked to retry after %ds" % wait
                    raise RateLimited(st["blocked"])
        time.sleep(wait)
    raise RateLimited("HTTP 429")


def probe(url, timeout=HEAD_TIMEOUT):
    """Return (ok, size, final_url, info) for a download URL.

    HEAD first (redirects followed); if that fails or has no Content-Length,
    fall back to a 1-byte ranged GET and read the total from Content-Range.
    """
    info = None
    for method, headers in (("HEAD", None), ("GET", {"Range": "bytes=0-0"})):
        try:
            with open_paced(_request(url, method, headers), timeout) as r:
                ctype = (r.headers.get("Content-Type") or "").lower()
                final = r.geturl()
                size = None
                m = re.search(r"/(\d+)\s*$", r.headers.get("Content-Range") or "")
                if m:
                    size = int(m.group(1))
                elif r.status == 200 and (r.headers.get("Content-Length") or "").isdigit():
                    size = int(r.headers["Content-Length"])
                if "text/html" in ctype:
                    return False, None, final, "served HTML (%s)" % ctype
                if size is not None:
                    return True, size, final, None
                info = "no Content-Length"
                if method == "GET":
                    return True, None, final, info
        except RateLimited as e:
            return False, None, url, str(e)
        except urllib.error.HTTPError as e:
            info = "HTTP %d" % e.code
            if e.code in (404, 410):
                return False, None, url, info
        except Exception as e:  # noqa: BLE001 - network errors of all kinds
            info = "%s: %s" % (type(e).__name__, e)
    return False, None, url, info


def parallel(fn, items, workers=HEAD_WORKERS):
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        return list(pool.map(fn, items))


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------

def slugify(text):
    text = unicodedata.normalize("NFKD", text)
    text = "".join(ch for ch in text if not unicodedata.combining(ch))
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def clean_text(s):
    if s is None:
        return None
    s = html.unescape(str(s))
    s = re.sub(r"\s+", " ", s).strip()
    return s or None


def url_filename(url):
    return urllib.parse.unquote(urllib.parse.urlsplit(url).path.rstrip("/").rsplit("/", 1)[-1])


def archive_ext(url):
    """Return (supported_ext_or_None, detected_ext)."""
    fname = url_filename(url).lower()
    for ext in KNOWN_UNSUPPORTED:
        if fname.endswith(ext):
            return None, ext
    for ext in SUPPORTED_ARCHIVES:
        if fname.endswith(ext):
            return ext, ext
    return None, os.path.splitext(fname)[1] or "(none)"


def normalize_url(url):
    """Percent-encode anything that is not URL-safe (spaces, non-ASCII), keeping existing escapes."""
    p = urllib.parse.urlsplit(url.strip())
    path = urllib.parse.quote(p.path, safe="/%!$&'()*+,;=:@~")
    query = urllib.parse.quote(p.query, safe="=&%/:+,;!$'()*@~?")
    return urllib.parse.urlunsplit((p.scheme.lower(), p.netloc, path, query, p.fragment))


def url_key(url):
    p = urllib.parse.urlsplit(url)
    path = urllib.parse.quote(urllib.parse.unquote(p.path))
    return ((p.hostname or "").lower(), path, p.query)


def to_int(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, int):
        return v if v > 0 else None
    if isinstance(v, float) and v.is_integer():
        return int(v) if v > 0 else None
    if isinstance(v, str) and re.fullmatch(r"\s*[\d,]+\s*", v):
        n = int(v.replace(",", ""))
        return n if n > 0 else None
    return None


def version_key(v):
    return [(0, int(p), "") if p.isdigit() else (1, 0, p) for p in re.split(r"[.\-_+]", v or "")]


def entry(**fields):
    e = {"format": "stardict"}
    e.update(fields)
    return e


# --------------------------------------------------------------------------
# Sources
# --------------------------------------------------------------------------

def from_freedict(stats):
    db = get_json(FREEDICT_DB_URL)
    out = []
    for d in db:
        name = d.get("name")
        if not isinstance(name, str) or not re.fullmatch(r"[a-z]{2,3}-[a-z]{2,3}", name):
            continue  # e.g. the {"software": ...} record
        rels = [r for r in d.get("releases") or [] if r.get("platform") == "stardict" and r.get("URL")]
        if not rels:
            stats["excluded"].append(("freedict", name, "no stardict release"))
            continue
        rel = max(rels, key=lambda r: (version_key(r.get("version")), r.get("date") or ""))
        url = normalize_url(rel["URL"])
        ok, ext = archive_ext(url)
        if not ok:
            stats["excluded"].append(("freedict", url, "unsupported archive " + ext))
            continue
        src, dst = name.split("-")
        lf, lt = norm_lang(src), norm_lang(dst)
        e = entry(
            id="freedict-" + name,
            name="%s–%s" % (lang_name(lf), lang_name(lt)),
            collection="FreeDict",
            source="freedict",
            url=url,
            size=to_int(rel.get("size")),
            entries=to_int(d.get("headwords")),
            version=clean_text(rel.get("version")),
            homepage=clean_text(d.get("sourceURL")),
        )
        e["from"], e["to"] = lf, lt
        csum = (rel.get("checksum") or "").strip().lower()
        if re.fullmatch(r"[0-9a-f]{128}", csum):  # SHA-512 (verified against a download)
            e["sha512"] = csum
        if not e["homepage"] or re.fullmatch(r"https?://(www\.)?freedict\.org/?", e["homepage"]):
            e["homepage"] = "https://freedict.org/"
        out.append(e)
    return out


def from_ebook_reader_dict(stats):
    # 1. GitHub releases: use StarDict assets directly if they exist.
    releases, page = [], 1
    while page <= 10:
        batch = get_json("%s?per_page=100&page=%d" % (ERD_RELEASES_API, page), github_auth=True)
        releases.extend(batch)
        if len(batch) < 100:
            break
        page += 1
    asset_re = re.compile(r"dict-([a-z]{2,3})-([a-z]{2,3})\.zip")
    langs, direct = set(), {}
    for r in releases:
        tag = (r.get("tag_name") or "").strip().lower()
        if re.fullmatch(r"[a-z]{2,3}", tag):
            langs.add(tag)
        for a in r.get("assets") or []:
            m = asset_re.fullmatch(a.get("name") or "")
            if m and m.group(1) == m.group(2):
                langs.add(m.group(1))
                direct[m.group(1)] = (a["browser_download_url"], a.get("size"))
        for m in re.finditer(r"reader-dict\.com/(?:[a-z]{2,3}/)?download/([a-z]{2,3})\b", r.get("body") or ""):
            langs.add(m.group(1))
    # 2. reader.dict: free monolingual list on the home page + per-language download pages.
    home = get_text(READER_DICT_BASE + "/en")
    m = re.search(r"<select[^>]*\bid=\"?lang-mono\b.*?</select>", home, re.S)
    if m:
        langs.update(re.findall(r"value=\"?([a-z]{2,3})\b", m.group(0)))

    def page_for(lang):
        try:
            return lang, get_text("%s/en/download/%s" % (READER_DICT_BASE, lang), attempts=2), None
        except urllib.error.HTTPError as e:
            # Confirmed missing download pages (404/410) are intentional exclusions; transient
            # failures (429/5xx) must abort catalog generation unless a direct asset fallback exists.
            if e.code in (404, 410) or (lang in direct and (e.code == 429 or e.code >= 500)):
                return lang, "", "HTTP %d" % e.code
            raise

    out = []
    for lang, body, err in parallel(page_for, sorted(langs), workers=8):
        url = size = None
        if lang in direct:
            direct_url, direct_size = direct[lang]
            url = normalize_url(direct_url) if direct_url else None
            size = direct_size if url else None
        link = re.search(r'href="?(/file/%s/dict-%s-%s\.zip)[" >]' % ((re.escape(lang),) * 3), body)
        if link:
            page_url = normalize_url(READER_DICT_BASE + link.group(1))
            if page_url != url:
                url, size = page_url, None
        if not url:
            stats["excluded"].append(("ebook-reader-dict", lang, "no free StarDict download page link"
                                      + (" (%s)" % err if err else "")))
            continue
        code = norm_lang(lang)
        h1 = re.search(r"<h1[^>]*>([^<]+?)\s+Dictionary\s*</h1>", body)
        label = clean_text(h1.group(1)) if h1 else lang_name(code)
        words = re.search(r"contains\s+([\d,.\s]+?)\s+words", body)
        updated = re.search(r"Updated on\s*<span[^>]*>\s*(\d{4}-\d{2}-\d{2})", body)
        e = entry(
            id="ebook-reader-dict-" + slugify(lang),
            name="reader.dict " + label,
            collection="Wiktionary",
            source="ebook-reader-dict",
            url=url,
            size=to_int(size),
            entries=to_int(re.sub(r"[^\d]", "", words.group(1))) if words else None,
            license="CC BY-SA 4.0",
            version=updated.group(1) if updated else None,
            homepage="%s/en/download/%s" % (READER_DICT_BASE, lang),
        )
        e["from"] = e["to"] = code
        out.append(e)
    return out


def _split_pair(text):
    """'Komi-Zyrian-English' -> ('Komi-Zyrian', 'English') using the language-name table."""
    parts = text.split("-")
    for i in range(1, len(parts)):
        left, right = "-".join(parts[:i]), "-".join(parts[i:])
        if lang_from_name(left) and lang_from_name(right):
            return left, right
    return None


def from_vuizur(stats):
    meta, blobs = github_tree(VUIZUR_REPO)
    branch = meta["default_branch"]
    pat = re.compile(r"(?P<pair>.+?) Wiktionary dictionary stardict(?P<ext>\.tar\.gz|\.tgz|\.tar\.xz|\.zip|\.tar)")
    out = []
    for b in sorted(blobs, key=lambda b: b["path"]):
        m = pat.fullmatch(b["path"])
        if not m:
            continue
        pair = _split_pair(_nfc(m.group("pair")))
        if not pair:
            stats["unmapped"].append(m.group("pair"))
            continue
        src, dst = pair
        size = to_int(b.get("size"))
        out.append(entry(
            id="wiktionary-%s-%s" % (lang_from_name(src), lang_from_name(dst)),
            name="%s–%s Wiktionary" % (src, dst),
            collection="Wiktionary",
            source="vuizur",
            url=raw_github_url(VUIZUR_REPO, branch, b["path"]),
            size=size if size and size > 1024 else None,  # tiny blob = Git LFS pointer; HEAD instead
            license=VUIZUR_LICENSE,
            homepage=meta.get("html_url") or "https://github.com/" + VUIZUR_REPO,
            **{"from": lang_from_name(src), "to": lang_from_name(dst), "_lang_name": src},
        ))
    return out


def from_wikdict(stats):
    listing = get_text(WIKDICT_INDEX)
    months = {m: i for i, m in enumerate(("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug",
                                          "Sep", "Oct", "Nov", "Dec"), 1)}
    line_re = re.compile(r'href="(wikdict-([a-z]{2,3})-([a-z]{2,3})\.zip)"[^\n]*?(\d{2})-([A-Z][a-z]{2})-(\d{4})')
    out = []
    for fname, a, b, day, mon, year in line_re.findall(listing):
        lf, lt = norm_lang(a), norm_lang(b)
        if not lf or not lt:
            stats["unmapped"].append(fname)
            continue
        out.append(entry(
            id="wikdict-%s-%s" % (lf, lt),
            name="%s–%s (WikDict)" % (lang_name(lf), lang_name(lt)),
            collection="Wiktionary",
            source="wikdict",
            url=urllib.parse.urljoin(WIKDICT_INDEX, fname),
            license=WIKDICT_LICENSE,
            version="%s-%02d-%s" % (year, months.get(mon, 0), day) if mon in months else None,
            homepage=WIKDICT_HOMEPAGE,
            **{"from": lf, "to": lt},
        ))
    return out


def from_ovdp(stats):
    meta, blobs = github_tree(OVDP_REPO)
    branch = meta["default_branch"]
    license_ = ((meta.get("license") or {}).get("spdx_id") or "").replace("NOASSERTION", "") or None
    out = []
    for b in sorted(blobs, key=lambda b: b["path"]):
        m = re.fullmatch(r"([a-z]{2,3})-([a-z]{2,3})\.tar\.gz", b["path"])
        if not m:
            continue
        lf, lt = norm_lang(m.group(1)), norm_lang(m.group(2))
        if not lf or not lt:
            stats["unmapped"].append(b["path"])
            continue
        size = to_int(b.get("size"))
        out.append(entry(
            id="ovdp-%s-%s" % (lf, lt),
            name="%s–%s (OVDP)" % (lang_name(lf), lang_name(lt)),
            collection="Other",
            source="ovdp",
            url=raw_github_url(OVDP_REPO, branch, b["path"]),
            size=size if size and size > 1024 else None,
            license=license_,
            homepage=OVDP_HOMEPAGE,
            **{"from": lf, "to": lt},
        ))
    return out


def from_jpn_stardicts(stats):
    meta = github_api("repos/" + JPN_STARDICTS_REPO)
    readme = get_text(raw_github_url(JPN_STARDICTS_REPO, meta["default_branch"], "README.md"))
    out = []
    # Link definitions such as "[jmdict-download]: https://.../JMdict-ja-en.tar.gz"
    for ref, url in re.findall(r"^\[([^\]]+)\]:\s*(https://\S+)\s*$", readme, re.M):
        m = re.fullmatch(r"([A-Za-z][A-Za-z0-9]*)-([a-z]{2,3})-([a-z]{2,3})(\.tar\.gz|\.tgz|\.tar\.xz|\.zip)",
                         url_filename(url))
        if not m:
            continue
        title, lf, lt = m.group(1), norm_lang(m.group(2)), norm_lang(m.group(3))
        # License from the README bullet that links to this download, e.g. "(CC BY-SA 3.0)".
        bullet = re.search(r"^\s*\*\s+%s\s+\(\[download\]\[%s\]\)(.*?)(?=^\s*\*|^\[|\Z)"
                           % (re.escape(title), re.escape(ref)), readme, re.M | re.S)
        lic = re.search(r"\((CC[ -][A-Z-]+ \d(?:\.\d)?)\)", bullet.group(1)) if bullet else None
        out.append(entry(
            id="%s-%s-%s" % (slugify(title), lf, lt),
            name="%s %s–%s" % (title, lang_name(lf), lang_name(lt)),
            collection="Other",
            source="jpn-stardicts",
            url=normalize_url(url),
            license=lic.group(1) if lic else None,
            homepage=meta.get("html_url") or "https://github.com/" + JPN_STARDICTS_REPO,
            **{"from": lf, "to": lt},
        ))
    return out


# --------------------------------------------------------------------------
# Assembly
# --------------------------------------------------------------------------

def upgrade_https(entries, stats):
    """Switch http:// URLs to https:// where the https URL really serves the file."""

    def try_upgrade(e):
        url = e["url"]
        ok_http, size_http, final_http, _ = probe(url)
        candidates = ["https://" + url[len("http://"):]]
        if final_http and final_http.startswith("http://") and final_http != url:
            candidates.append("https://" + final_http[len("http://"):])
        elif final_http and final_http.startswith("https://") and final_http != url:
            candidates.append(final_http)
        for cand in candidates:
            ok, size, final, _ = probe(cand)
            if ok and final.startswith("https://") and (size_http is None or size == size_http):
                return cand
        return None

    todo = [e for e in entries if e["url"].lower().startswith("http://")]
    for e, new in zip(todo, parallel(try_upgrade, todo)):
        if new:
            stats["https_upgraded"].append((e["url"], new))
            e["url"] = new
        else:
            stats["http_only"].append(e["url"])


def fetch_sizes(entries, stats, previous):
    """Fill in missing sizes via HEAD; if a lookup fails, keep the size from the previous catalog."""
    todo = [e for e in entries if not e.get("size")]
    for e, (ok, size, _, info) in zip(todo, parallel(lambda e: probe(e["url"]), todo)):
        if ok and size:
            e["size"] = size
        else:
            e["size"] = previous.get(e["url"])
            stats["size_failures"].append((e["url"], info, e["size"] is not None))


def load_previous_sizes(path):
    try:
        with open(path, encoding="utf-8") as f:
            old = json.load(f)
        return {d["url"]: d["size"] for d in old.get("dictionaries", [])
                if isinstance(d.get("size"), int) and d.get("url")}
    except (OSError, ValueError, AttributeError, TypeError):
        return {}


def finalize(entries):
    # Repeated ids (e.g. two Wiktionary dictionaries whose languages fold to the
    # same code, like Chinese and Mandarin -> zh): the entry whose language name
    # is the canonical one keeps the plain id, the others get the name as suffix.
    groups = {}
    for e in entries:
        groups.setdefault(e["id"], []).append(e)
    for eid, group in groups.items():
        if len(group) < 2:
            continue
        for e in group:
            lname = e.get("_lang_name")
            if lname is None or lname != lang_name(e["from"]):
                e["id"] = "%s-%s" % (eid, slugify(lname) if lname else hashlib.sha1(e["url"].encode()).hexdigest()[:8])
    seen = {}
    for e in entries:  # last resort: deterministic hash suffix
        if e["id"] in seen:
            e["id"] = "%s-%s" % (e["id"], hashlib.sha1(e["url"].encode()).hexdigest()[:8])
        seen[e["id"]] = e
    order = {c: i for i, c in enumerate(COLLECTIONS)}
    entries.sort(key=lambda e: (order[e["collection"]], e["from"] or "\uffff", e["to"] or "\uffff",
                                e["name"].casefold(), e["id"]))
    required = ("id", "name", "collection", "source", "from", "to", "format", "url")
    cleaned = []
    for e in entries:
        c = {k: v for k, v in e.items() if not k.startswith("_") and (v is not None or k in ("from", "to"))}
        problems = [k for k in required if k not in c]
        if not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", c.get("id", "")):
            problems.append("bad id")
        if c.get("collection") not in COLLECTIONS:
            problems.append("bad collection")
        if not c.get("url", "").startswith(("https://", "http://")):
            problems.append("bad url")
        if problems:
            raise ValueError("invalid entry %r: %s" % (c, ", ".join(problems)))
        cleaned.append(c)
    ids = [e["id"] for e in cleaned]
    if len(ids) != len(set(ids)):
        raise ValueError("duplicate ids")
    return cleaned


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--output", required=True, help="path of the catalog JSON to write")
    ap.add_argument("--no-sizes", action="store_true",
                    help="skip the HEAD size lookups (sizes from upstream metadata and from an existing "
                         "--output file are still used; http:// URLs are still probed for an https upgrade)")
    args = ap.parse_args(argv)

    stats = {"excluded": [], "unmapped": [], "https_upgraded": [], "http_only": [],
             "size_failures": [], "duplicates": []}

    sources = (
        ("freedict", from_freedict),
        ("ebook-reader-dict", from_ebook_reader_dict),
        ("wikdict", from_wikdict),
        ("vuizur", from_vuizur),
        ("ovdp", from_ovdp),
        ("jpn-stardicts", from_jpn_stardicts),
    )
    by_source = {}
    for name, fn in sources:
        log("fetching %s ..." % name)
        by_source[name] = fn(stats)
        # An empty source usually means its upstream format changed; stop rather than
        # publish a catalog that silently drops it.
        if not by_source[name]:
            raise RuntimeError("%s returned no dictionaries" % name)

    entries, seen = [], {}
    for source in SOURCE_PRIORITY:
        for e in by_source[source]:
            ok, ext = archive_ext(e["url"])
            if not ok:
                stats["excluded"].append((source, e["url"], "unsupported archive " + ext))
                continue
            key = url_key(e["url"])
            if key in seen:
                stats["duplicates"].append((e["source"], e["url"], seen[key]))
                continue
            seen[key] = e["source"]
            entries.append(e)

    http_urls = sum(e["url"].startswith("http://") for e in entries)
    if http_urls:
        log("probing %d http:// URLs for https ..." % http_urls)
        upgrade_https(entries, stats)
    previous = load_previous_sizes(args.output)
    if args.no_sizes:
        for e in entries:
            e["size"] = e.get("size") or previous.get(e["url"])
    else:
        log("fetching sizes for %d files ..." % sum(not e.get("size") for e in entries))
        fetch_sizes(entries, stats, previous)

    catalog = {
        "version": 1,
        "generated": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "attribution": ATTRIBUTION,
        "dictionaries": finalize(entries),
    }
    catalog["languageNames"] = language_names(catalog["dictionaries"])

    out_dir = os.path.dirname(os.path.abspath(args.output))
    os.makedirs(out_dir, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".catalog-", suffix=".json", dir=out_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(catalog, f, indent=2, sort_keys=True, ensure_ascii=False)
            f.write("\n")
        os.chmod(tmp, 0o644)  # mkstemp creates 0600
        os.replace(tmp, args.output)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise

    # Summary
    dicts = catalog["dictionaries"]
    log("wrote %s: %d dictionaries" % (args.output, len(dicts)))
    for key in ("collection", "source"):
        values = sorted({e[key] for e in dicts})
        log("  by %s: %s" % (key, ", ".join("%s=%d" % (v, sum(e[key] == v for e in dicts)) for v in values)))
    log("  distinct 'from' languages: %d" % len({e["from"] for e in dicts if e["from"]}))
    reasons = {}
    for src, what, why in stats["excluded"]:
        reasons.setdefault((src, why), []).append(what)
    for (src, why), items in sorted(reasons.items()):
        log("  excluded %d from %s: %s (e.g. %s)" % (len(items), src, why, items[0]))
    if stats["unmapped"]:
        log("  skipped %d files with unmappable languages: %s" % (len(stats["unmapped"]), "; ".join(stats["unmapped"])))
    log("  duplicate URLs dropped: %d" % len(stats["duplicates"]))
    for src, url, kept in stats["duplicates"]:
        log("    %s duplicate of %s: %s" % (src, kept, url))
    for old, new in stats["https_upgraded"]:
        log("  https upgrade: %s -> %s" % (old, new))
    for url in stats["http_only"]:
        log("  http only (https probe failed): %s" % url)
    if not args.no_sizes:
        fails = stats["size_failures"]
        log("  size lookups failed: %d (%d kept from previous catalog)" % (len(fails), sum(k for _, _, k in fails)))
        for url, info, kept in fails:
            log("    %s (%s)%s" % (url, info, " [kept previous size]" if kept else ""))
    log("  entries without size: %d" % sum(1 for e in dicts if not e.get("size")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
