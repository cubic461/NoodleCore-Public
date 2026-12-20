#!/usr/bin/env python3
"""doc_dekkingscheck.py — F5-dekkings-gate (omgekeerde richting, 2dec Michael).

Eerste gate (doc_feitencheck.py) toetst: staat het in de docs, bestaat het
in de code? Deze toetst het omgekeerde: welke PUBIEKE bronbestanden worden
nergens in de docs genoemd? Ongeciteerde code = ongedocumenteerde surface.

Methodiek (bewust pragmatisch):
- verzamel publieke bronbestanden (src/ + tests/ + packaging/)
- verzamel alle docs-tekst (README, CANONICAL, docs/**)
- match op basename én op module-steno (gc.py, simd.nc, nc_to_c.py)
- negeer: __init__/__pycache__, build-artifacts, interne helpers waarvan
  de omvang aantoont dat ze sub-surface zijn (zie drempel)

Output: ranglijst meest-zichtbare ongedocumenteerde bestanden (score =
bestandsgrootte als proxy voor belang) + dekkingspercentage.
"""
import os, sys, collections

ROOT = sys.argv[1] if len(sys.argv) > 1 else "."
# Harde drempel (NOO-3456: CI-gate, geen adviesrapport): dekking mag niet
# onder MIN_PCT zakken. Gemeten 3dec 2026 op de spiegel: 21.6%; drempel met
# marge eronder. Nieuwe ongedocumenteerde bron -> CI rood.
MIN_PCT = float(sys.argv[2]) if len(sys.argv) > 2 else 20.0

# ---------- docs-tekst verzamelen ----------
docs_text = []
doc_bestanden = [os.path.join(dp, f) for dp, _, fs in os.walk(ROOT)
                 if ".git" not in dp for f in fs if f.endswith(".md")]
for d in doc_bestanden:
    try:
        docs_text.append(open(d, encoding="utf-8", errors="replace").read())
    except OSError:
        pass
BLOB = "\n".join(docs_text).lower()
print(f"docs: {len(doc_bestanden)} bestanden, {len(BLOB)//1000}k chars")

# ---------- publieke bronbestanden ----------
BRON_DIRS = ("src", "tests", "packaging")
SKIP_BASES = {"__init__.py", "setup.py"}
bron = []
for bd in BRON_DIRS:
    for dp, _, fs in os.walk(os.path.join(ROOT, bd)):
        if ".git" in dp or "__pycache__" in dp:
            continue
        for f in fs:
            if not f.endswith((".py", ".nc", ".c", ".h", ".sh")):
                continue
            if f in SKIP_BASES:
                continue
            p = os.path.join(dp, f)
            bron.append((os.path.relpath(p, ROOT), os.path.getsize(p)))
print(f"bronbestanden: {len(bron)}")

# ---------- dekking meten ----------
ongedocumenteerd = []
for rel, size in bron:
    base = os.path.basename(rel)
    stem = base.rsplit(".", 1)[0]
    genoemd = (base.lower() in BLOB) or (f"{stem.lower()}.nc" in BLOB and base.endswith(".nc"))
    # backtick-exact: `module` in een docs-tabel telt altijd (STDLIB.md/TESTS.md)
    if not genoemd and f"`{stem.lower()}`" in BLOB:
        genoemd = True
    # subpackage-vorm: `jit/method` of `nir/pgo` telt voor src/.../jit/method.nc
    if not genoemd and "/" in rel:
        deel = "/".join(rel.lower().split("/")[-2:]).rsplit(".", 1)[0]
        if f"`{deel}`" in BLOB:
            genoemd = True
    # module-steno: 'nc_to_c' zonder extensie telt ook (docs zeggen vaker
    # 'de nc_to_c-pipeline' dan het volle pad); alleen bij langere namen
    # (kortere botsen te snel met gewoon proza)
    if not genoemd and len(stem) > 6 and stem.lower() in BLOB:
        genoemd = True
    if not genoemd:
        ongedocumenteerd.append((rel, size))

gedekt = len(bron) - len(ongedocumenteerd)
pct = 100.0 * gedekt / max(1, len(bron))
print(f"\nDEKKING: {gedekt}/{len(bron)} = {pct:.1f}% van de bronbestanden genoemd in docs")
print(f"ongedocumenteerd: {len(ongedocumenteerd)}")

# ---------- top-20 belangrijkste ongedocumenteerde ----------
ongedocumenteerd.sort(key=lambda x: -x[1])
print("\nTOP-20 ongedocumenteerde bronbestanden (op grootte):")
for rel, size in ongedocumenteerd[:20]:
    print(f"  {size//1024:5} KB  {rel}")

# per dir-aggregaat
per_dir = collections.Counter()
for rel, size in ongedocumenteerd:
    per_dir[rel.split("/")[0] + "/" + rel.split("/")[1] if "/" in rel else rel] += 1
print("\nongedocumenteerd per map:")
for d, n in per_dir.most_common(10):
    print(f"  {n:4}  {d}")

if pct < MIN_PCT:
    print(f"\nDEKKINGS-GATE ROOD: {pct:.1f}% < drempel {MIN_PCT:.1f}%")
    sys.exit(1)
print(f"\nDEKKINGS-GATE GROEN: {pct:.1f}% >= drempel {MIN_PCT:.1f}%")
