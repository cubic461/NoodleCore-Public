#!/bin/sh
# NoodleCore post-install selftest (internal-ref).
# Bewijst dat de geinstalleerde toolchain werkt: versie + echt programma compileren.
# Gebruik: selftest.sh [pad-naar-noodle]  (default: noodle uit PATH)
# Exit 0 = PASS, 1 = FAIL.

NOODLE=${1:-noodle}
TMP=$(mktemp -d /tmp/noodle-selftest.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT

fail() { printf '[selftest] FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf '[selftest] PASS: %s\n' "$*"; }

# 1. binary bestaat en rapporteert een versie
command -v "$NOODLE" >/dev/null 2>&1 || fail "noodle niet gevonden in PATH ($NOODLE)"
VER=$("$NOODLE" --version 2>/dev/null) || fail "'$NOODLE --version' faalde"
case "$VER" in
    NoodleCore\ *) pass "noodle --version -> $VER" ;;
    *) fail "onverwachte versie-output: $VER" ;;
esac

# 2. C-compiler beschikbaar (nodig voor noodle build/run)
CC_DESC=""
for c in cc gcc clang; do
    if command -v "$c" >/dev/null 2>&1; then CC_DESC=$c; break; fi
done
[ -n "$CC_DESC" ] || fail "geen cc/gcc/clang in PATH - noodle build/run kan niet linken"
pass "C-compiler: $CC_DESC ($(command -v "$CC_DESC"))"

# 3. compileer en draai een echt programma (hello + berekening)
cat >"$TMP/selftest.nc" <<'EOF'
fn main() {
    print("NoodleCore installatie OK")
    print(6 * 7)
}
EOF
OUT=$("$NOODLE" run "$TMP/selftest.nc" 2>"$TMP/err") || {
    cat "$TMP/err" >&2
    fail "noodle run faalde op zelftest-programma"
}
case "$OUT" in
    *"NoodleCore installatie OK"*42*) pass "compile+run: programma draaide (output bevat begroeting + 42)" ;;
    *) fail "onverwachte programmoutput: $OUT" ;;
esac

printf '[selftest] ALLES PASS: installatie is werkend bewezen.\n'
exit 0
