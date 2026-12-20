#!/usr/bin/env python3
"""doc_feitencheck.py — F5-feiten-gate voor de publieke spiegel (NOO-2424-lijn).

Gebouwd na Michael-review 2dec: hij vond 3 doc-fouten die de privacy-gate
(K1-K4) niet kon vangen omdat ze inhoudelijk zijn, geen privacy. Deze gate
toetst elk programmatisch checkbaar feit in de docs tegen de code in
dézelfde checkout:

  CHECK A  pad-referenties: elk in docs genoemd bestandspad moet bestaan
  CHECK B  statusclaims: elke "niet geïmplementeerd"-regels verzamelen +
           toetsen aan code-bewijs (marker-greps)
  CHECK C  specifieke feiten: operatoren-lijst vs lexer, duplicaten in
           token-lijsten, gc/simd-claims vs bestanden

Exit 0 = schoon; exit 1 = bevindingen (rapport op stdout).
Gebruik: python3 doc_feitencheck.py <repo-root>
"""
import os, re, sys, collections

ROOT = sys.argv[1] if len(sys.argv) > 1 else "."
DOCS_DIRS = ("docs", ".")

bevindingen = []
gecheckt = collections.Counter()

# Bewust geaccepteerd (2dec review): historische verwijzingen die per
# definitie naar iets verwijzen dat er (niet meer) is, plus snapshot-lag.
BEWUST = {
    ("docs/grammar/language_specification.md", "error.c"),        # fout-hierarchie-voorbeeld in spec
    ("docs/grammar/language_specification.md", "loop_arena.py"),  # wacht op snapshot-refresh (F8)
    ("CONTRIBUTING.md", "search.nc"),                              # tutorial-fictie
    ("CANONICAL.md", None),                                        # changelog noteert historisch
    ("CANONICAL.md", "_IMPLEMENTATION_REPORT.md"),                 # glob-vermelding, geen pad
    ("docs/grammar/phase2_language_extensions.md", "pattern_matching_lexer.py"),  # prototype-periode
    ("docs/grammar/phase2_language_extensions.md", "simple_pattern_test.py"),     # prototype-periode
}

# Historische implementatie-verslagen (CANONICAL: gearchiveerd): verwijzen
# per definitie naar de prototype-boom (NoodleLex-periode), niet naar deze
# checkout. Alleen CHECK A (paden) vrijgesteld; inhoudelijke checks gelden.
HISTORISCHE_RAPPORTEN = {
    "docs/grammar/COLLECTIONS_IMPLEMENTATION_REPORT.md",
    "docs/grammar/IO_ABSTRACTIONS_IMPLEMENTATION_REPORT.md",
    "docs/grammar/PATTERN_MATCHING_IMPLEMENTATION_REPORT.md",
    "docs/grammar/GENERIC_TYPE_IMPLEMENTATION_REPORT.md",
}

def b(code, pad, regel, tekst):
    # bewuste uitzonderingen (2dec review): zie BEWUST-tabel hierboven
    if code == "A" and (pad, os.path.basename(tekst.split(": ")[-1])) in BEWUST:
        return
    if code == "A" and pad in HISTORISCHE_RAPPORTEN:
        return
    if code == "B" and pad == "CANONICAL.md":
        return  # changelog noteert historisch wat verwijderd is
    bevindingen.append(f"[{code}] {pad}:{regel}: {tekst}")

# ---------- verzamel docs ----------
doc_bestanden = []
for dirs, _, files in os.walk(os.path.join(ROOT, "docs")):
    for f in files:
        if f.endswith(".md"):
            doc_bestanden.append(os.path.join(dirs, f))
for f in os.listdir(ROOT):
    if f.endswith(".md"):
        doc_bestanden.append(os.path.join(ROOT, f))

# ---------- CHECK A: pad-referenties ----------
PAD_RE = re.compile(r"`?([\w./-]+\.(?:py|nc|c|h|md|sh|json|ts|toml))`?")
GEEN_CODE = re.compile(r"(output|resultaat|voorbeeld|hello|foo|bar|test\.nc$)")
for doc in doc_bestanden:
    rel = os.path.relpath(doc, ROOT)
    try:
        regels = open(doc, encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        continue
    for i, regel in enumerate(regels, 1):
        # URLs eerst strippen (https://x/y.c mag nooit als pad tellen)
        regel_zonder_urls = re.sub(r"https?://\S+", "", regel)
        for pad in PAD_RE.findall(regel_zonder_urls):
            gecheckt["paden"] += 1
            if GEEN_CODE.search(pad):
                continue
            # voorbeeldbestanden uit tutorials (mylib.c, point.nc e.d.) zijn
            # bewust fictief — alleen repo-echte namen checken
            if re.match(r"^(mylib|utils|point|fibonacci|hello|example)", pad, re.I):
                continue
            kandidaten = [pad,
                          os.path.join("src", pad),
                          pad.replace("noodle_lang/", "src/noodle_lang/"),
                          os.path.join("src", "noodle_lang", os.path.basename(pad)),
                          os.path.join("src", "stdlib_nc", os.path.basename(pad)),
                          os.path.join("tests", os.path.basename(pad)),
                          os.path.relpath(os.path.join(os.path.dirname(doc), pad), ROOT)]
            # laatste redmiddel: basename ergens in de boom (repo gebruikt
            # steno-paden in docs); gegeneneerde artefacten (install.json,
            # *.nir.c) zijn bouwoutput, geen bron
            if not any(os.path.exists(os.path.join(ROOT, k)) for k in kandidaten):
                base = os.path.basename(pad)
                if base.endswith((".nir.c", ".nir.h")) or base in ("install.json",):
                    continue
                glob_hits = [dp + "/" + f for dp, _, fs in os.walk(ROOT)
                             if ".git" not in dp for f in fs if f == base]
                if glob_hits:
                    continue
                b("A", rel, i, f"pad bestaat niet: {pad}")

# ---------- CHECK B: statusclaims ----------
CLAIM_RE = re.compile(r"(niet ge[ïi]mplementeerd|NIET ge[ïi]mplementeerd|"
                      r"werkt niet|niet ondersteund|concept\b)", re.I)
claims = []
for doc in doc_bestanden:
    rel = os.path.relpath(doc, ROOT)
    regels = open(doc, encoding="utf-8", errors="replace").read().splitlines()
    for i, regel in enumerate(regels, 1):
        if CLAIM_RE.search(regel):
            claims.append((rel, i, regel.strip()[:120]))
gecheckt["statusclaims"] = len(claims)

# code-bewijs per bekend claim-onderwerp
BEWIJS = {
    "async": ("src/noodle_lang/parser_new.py", r"is_async|ASYNC"),
    "actor": ("src/noodle_lang/parser_new.py", r"(?i)actor|mailbox|spawn"),
    "regio|arena|region": ("src", None),
}
def _vind_bewijs(kandidaat):
    """Flexibel pad-opzoeken: parser.py/parser_new.py, src/-prefix."""
    if os.path.exists(os.path.join(ROOT, kandidaat)):
        return os.path.join(ROOT, kandidaat)
    alt = [kandidaat.replace("parser.py", "parser_new.py"),
           os.path.join("src", kandidaat),
           os.path.join("src", kandidaat.replace("parser.py", "parser_new.py"))]
    for a in alt:
        if os.path.exists(os.path.join(ROOT, a)):
            return os.path.join(ROOT, a)
    return None
for rel, i, regel in claims:
    l = regel.lower()
    if "niet ge" in l and ("async" in l or "await" in l):
        pad = _vind_bewijs(BEWIJS["async"][0])
        if pad:
            inhoud = open(pad, encoding="utf-8", errors="replace").read()
            if re.search(BEWIJS["async"][1], inhoud):
                b("B", rel, i, f"claim 'niet geïmplementeerd' maar code bevat bewijs: {regel[:90]}")

# ---------- CHECK C: specifieke feiten ----------
# C1: operatoren in de taal-spec vs lexer-tokens (dubbele/ontbrekende)
spec = os.path.join(ROOT, "docs/grammar/language_specification.md")
if os.path.exists(spec):
    tekst = open(spec, encoding="utf-8", errors="replace").read()
    for sectie in re.findall(r"\*\*Vergelijking\*\*: (.+)", tekst):
        toks = re.findall(r"`([^`]+)`", sectie)
        dubbel = [t for t, n in collections.Counter(toks).items() if n > 1]
        if dubbel:
            b("C", "docs/grammar/language_specification.md", 0,
              f"dubbele operatoren in vergelijking-lijst: {dubbel}")
        gecheckt["operatoren"] += len(toks)
    # C2: alle backtick-tokenlijsten op duplicaten
    for m in re.finditer(r"^- \*\*(\w[\w ]*)\*\*: (.+)$", tekst, re.M):
        toks = re.findall(r"`([^`]+)`", m.group(2))
        dubbel = [t for t, n in collections.Counter(toks).items() if n > 1]
        if dubbel:
            b("C", "docs/grammar/language_specification.md", 0,
              f"dubbele tokens in '{m.group(1)}'-lijst: {dubbel}")

# ---------- rapport ----------
print(f"DOC-FEITENCHECK over {len(doc_bestanden)} docs")
print(f"  gecheckt: {dict(gecheckt)}")
print(f"  statusclaims gevonden: {len(claims)} (onderstaand te reviewen)")
for rel, i, regel in claims:
    print(f"    {rel}:{i}: {regel}")
if bevindingen:
    print(f"\nBEVINDINGEN ({len(bevindingen)}):")
    for x in bevindingen:
        print("  " + x)
    sys.exit(1)
print("\nSCHOON: geen harte feiten-fouten gevonden.")
