#!/bin/sh
# Bouwt de payload voor alle pakketten (internal-ref): pure-python install via pip --target.
# Gebruik:  build-payload.sh <repo-root> <output-dir>
# Resultaat: <output-dir>/lib/{noodlecore,noodle_lang,stdlib_nc,bin,...} + VERSION.txt
# Bewezen pure python (0 .so/.dylib/.pyd) -> zelfde payload dekt Linux/macOS/Windows.

set -eu
REPO=${1:?repo-root verplicht}
OUT=${2:?output-dir verplicht}

PY=${PY:-python3}
# nieuwste python >= 3.11 kiezen (Michael-mandaat: "geen oude zooi");
# een expliciete PY-override (CI/bouw-machine) wordt gerespecteerd mits >= 3.11.
best=""; bestv=0
# Opzoeken één-na-één: dash `command -v a b c` stopt na de eerste hit en
# levert in een for-substitutie niets op (bewezen op Ubuntu 19dec: lus leeg).
for name in python3.15 python3.14 python3.13 python3.12 python3.11 python3 python; do
    cand=$(command -v "$name" 2>/dev/null) || continue
    v=$("$cand" -c 'import sys; print("%d%d"%sys.version_info[:2])' 2>/dev/null) || continue
    [ "$v" -ge 311 ] 2>/dev/null || continue
    # build-tijd heeft pip nodig (pip install --target); een hoogste-versie
    # venv-python ZONDER pip liet de bouw stil falen (bewezen 22nov op de
    # build host: venv 3.14 without pip preferred over python3.11 with pip)
    "$cand" -m pip --version >/dev/null 2>&1 || continue
    if [ "$v" -gt "$bestv" ]; then best="$cand"; bestv=$v; fi
done
if [ "${PY:-}" != "python3" ] && [ -n "${PY:-}" ] && "$PY" -c 'import sys; assert sys.version_info >= (3,11)' 2>/dev/null && "$PY" -m pip --version >/dev/null 2>&1; then
    best="$PY"    # expliciete override geldig
fi
[ -n "$best" ] || { echo "[payload] geen python >= 3.11 met pip gevonden" >&2; exit 1; }
PY="$best"
echo "[payload] python: $PY ($($PY --version 2>&1))"

VER=$(sed -n 's/^NOODLE_VERSION = "\(.*\)".*/\1/p' "$REPO/src/noodlecore/public_runner.py")
[ -n "$VER" ] || { echo "[payload] NOODLE_VERSION niet leesbaar" >&2; exit 1; }

rm -rf "$OUT/lib"
mkdir -p "$OUT"
"$PY" -m pip install --quiet --no-input --target "$OUT/lib" "$REPO"

# bouw-artefacten van de bouwmachine horen niet in een distributiepakket;
# lib/bin bevat pip-console-scripts met het SHEBANG-PAD VAN DE BOUWMACHINE
# (RPM genereert daar automatisch een Requires van -> installatie blokkeert;
#  proven on Rocky: "nothing provides /usr/local/opt/python@3.11/bin/python3.11")
rm -rf "$OUT/lib/bin"
find "$OUT/lib" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
find "$OUT/lib" -name '*.pyc' -delete 2>/dev/null || true

echo "$VER" >"$OUT/VERSION.txt"

# pure-python bewijs (harde check: native modules = cross-platform verhaal kapot)
NAT=$(find "$OUT/lib" \( -name '*.so' -o -name '*.dylib' -o -name '*.pyd' \) | wc -l | tr -d ' ')
[ "$NAT" = "0" ] || { echo "[payload] FOUT: $NAT native modules in payload" >&2; exit 1; }

echo "[payload] OK v$VER -> $OUT/lib ($(du -sh "$OUT/lib" | cut -f1), $NAT native modules)"
