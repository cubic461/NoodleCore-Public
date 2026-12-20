#!/bin/sh
# NoodleCore installer (internal-ref fase 1 + fase 2: versioned layout).
#
# Installs NoodleCore from a repo checkout on a clean Linux/macOS machine:
#   - creates a versioned install:  $PREFIX/versions/vX.Y.Z/venv
#   - switches $PREFIX/current (symlink) atomically to that version
#   - old versions stay in place  ->  `noodle update --rollback` can return
#   - installs wrapper binaries in $PREFIX/bin that follow $PREFIX/current
#   - verifies: `noodle --version`, C-compiler availability
#   - optional self-test: compiles and runs examples/hello.nc (PASS: --test)
#
# Usage:
#   ./install.sh            install into $PREFIX (default: ./.venv-prefix)
#   PREFIX=~/.local/nc ./install.sh
#   ./install.sh --test     install + compile-and-run hello.nc as final proof
#
# Exit codes: 0 ok, 1 missing prerequisite (python3/venv/cc), 2 install failure.
# No network access needed or used: everything comes from the checkout.
#
# Version source of truth: NOODLE_VERSION in src/noodlecore/public_runner.py

set -u

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX=${PREFIX:-$REPO_ROOT/.venv-prefix}

say()  { printf '[noodle-install] %s\n' "$*"; }
fail() { printf '[noodle-install] FOUT: %s\n' "$*" >&2; exit 1; }
fail2(){ printf '[noodle-install] FOUT: %s\n' "$*" >&2; exit 2; }

# --- 0. versie + doelpad (versioned layout) ----------------------------------
VER=$(sed -n 's/^NOODLE_VERSION = "\(.*\)".*/\1/p' "$REPO_ROOT/src/noodlecore/public_runner.py")
[ -n "$VER" ] || fail2 "kon NOODLE_VERSION niet lezen uit src/noodlecore/public_runner.py"

case "$PREFIX" in
    /*) ;;
    *) PREFIX="$PWD/$PREFIX" ;;
esac

DEST="$PREFIX/versions/v$VER"
mkdir -p "$DEST" || fail2 "kan $DEST niet aanmaken"
VENV_DIR="$DEST/venv"
BIN_DIR="$PREFIX/bin"

# --- 1. python3 ---
# Kies de nieuwste python3 >= 3.11 uit PATH, niet zomaar de eerste (oude
# versies draaien nieuwe software onnodig fragiel).
# Nieuwste stabiel op 16nov 2026: 3.15.2 (python.org).
best=""
bestmaj=0; bestmin=0
# Opzoeken één-na-één: dash `command -v a b c` stopt na de eerste hit en
# levert in een for-substitutie niets op (bewezen op Ubuntu: lus leeg).
for name in python3 python3.15 python3.14 python3.13 python3.12 python3.11; do
    cand=$(command -v "$name" 2>/dev/null) || continue
    v=$("$cand" --version 2>&1 | sed 's/Python //; s/[^0-9.]//g')
    maj=${v%%.*}
    min=$(echo "$v" | cut -d. -f2)
    case "$maj$min" in ''|*[!0-9]*) continue ;; esac
    # alleen 3.11+ accepteren
    if [ "$maj" -lt 3 ] || { [ "$maj" -eq 3 ] && [ "$min" -lt 11 ]; }; then continue; fi
    if [ "$maj" -gt "$bestmaj" ] || { [ "$maj" -eq "$bestmaj" ] && [ "$min" -gt "$bestmin" ]; }; then
        best="$cand"; bestmaj=$maj; bestmin=$min
    fi
done
if [ -z "$best" ]; then
    fail "geen python3 >= 3.11 gevonden in PATH.
  Installeer de nieuwste Python (actueel: 3.15.2, python.org) en draai dit script opnieuw."
fi
PY3="$best"

say "python3: $PY3 ($($PY3 --version 2>&1)) [nieuwste >= 3.11 gevonden]"

# --- 2. venv (PEP 668: systeem-python weigert bare pip) ----------------------
if [ ! -x "$VENV_DIR/bin/python3" ]; then
    say "venv aanmaken: $VENV_DIR"
    "$PY3" -m venv "$VENV_DIR" 2>/dev/null || fail "kon geen venv aanmaken in $VENV_DIR
  (Debian/Ubuntu: apt install python3-venv; anders kies een PREFIX met schrijfrechten.)"
else
    say "bestaande venv hergebruikt: $VENV_DIR"
fi

V_PY="$VENV_DIR/bin/python3"
command -v "$V_PY" >/dev/null 2>&1 || fail "venv-python ontbreekt: $V_PY"

# --- 3. package installeren (offline: pip install . uit de checkout) --------
say "noodle-lang v$VER installeren in de venv (dit kan een minuut duren)..."
if ! "$V_PY" -m pip install --quiet --no-input "$REPO_ROOT" 2>>"$DEST/install.log"; then
    # sommige minimale venvs hebben geen pip: bootstrap het dan eerst
    say "pip niet beschikbaar in venv - bootstrap..."
    "$V_PY" -m ensurepip --upgrade >>"$DEST/install.log" 2>&1 || true
    "$V_PY" -m pip install --quiet --no-input "$REPO_ROOT" >>"$DEST/install.log" 2>&1 \
        || fail2 "pip install faalde; zie $DEST/install.log"
fi
say "pip install OK (log: $DEST/install.log)"

# --- 4. install-metadata (voor `noodle update --list/--rollback`) -----------
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
cat >"$DEST/install.json" <<EOF
{"version": "$VER", "source": "checkout", "installed_at": "$NOW"}
EOF

# --- 5. atomaire switch van $PREFIX/current ---------------------------------
rm -f "$PREFIX/current.new"
ln -s "versions/v$VER" "$PREFIX/current.new"
mv -f "$PREFIX/current.new" "$PREFIX/current"
say "actieve versie: v$VER ($DEST)"

# --- 6. wrapper-binairy in $BIN_DIR (volgen altijd $PREFIX/current) ---------
mkdir -p "$BIN_DIR" || fail2 "kan $BIN_DIR niet aanmaken"
for tool in noodle noolec; do
    TARGET="$VENV_DIR/bin/$tool"
    [ -x "$TARGET" ] || continue
    WRAP="$BIN_DIR/$tool"
    cat >"$WRAP" <<EOF
#!/bin/sh
exec "$PREFIX/current/venv/bin/$tool" "\$@"
EOF
    chmod +x "$WRAP"
    say "geinstalleerd: $WRAP -> \$PREFIX/current/venv/bin/$tool"
done
command -v "$BIN_DIR/noodle" >/dev/null 2>&1 || fail "noodle-wrapper niet aangemaakt (pip console-script missing?)"

# --- 7. versie-bewijs -------------------------------------------------------
VER_OUT=$("$BIN_DIR/noodle" --version 2>&1) || fail "noodle --version faalde: $VER_OUT"
say "versie-bewijs: $VER_OUT"

# --- 8. C-compiler beschikbaar? (informatief; --test vereist hem) -----------
CC_OK=0
if command -v cc >/dev/null 2>&1; then CC_BIN=cc; CC_OK=1
elif command -v gcc >/dev/null 2>&1; then CC_BIN=gcc; CC_OK=1
elif command -v clang >/dev/null 2>&1; then CC_BIN=clang; CC_OK=1
fi
if [ "$CC_OK" = 1 ]; then
    say "C-compiler gevonden: $CC_BIN ($(command -v "$CC_BIN"))"
else
    say "let op: geen cc/gcc/clang in PATH."
    say "  Zonder C-compiler kan 'noodle build/run' niet linken."
    say "  Debian/Ubuntu: apt install build-essential; Fedora/RHEL: dnf install gcc;"
    say "  NixOS: nix-shell -p gcc; macOS: xcode-select --install"
fi

# --- 9. PATH-advies --------------------------------------------------------
case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) say "PATH-advies: voeg toe aan je shell-profiel:"
       say "  export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac

# --- 10. optionele self-test: compileer + draai hello.nc --------------------
WANT_TEST=0
[ "${1:-}" = "--test" ] && WANT_TEST=1
if [ "$WANT_TEST" = 1 ]; then
    say "self-test: compileer en draai examples/hello.nc"
    if "$BIN_DIR/noodle" run "$REPO_ROOT/examples/hello.nc" >"$DEST/hello_test.out" 2>"$DEST/hello_test.err"; then
        say "self-test PASS: hello.nc draaide (output in $DEST/hello_test.out):"
        sed -n '1,5p' "$DEST/hello_test.out" | sed 's/^/    /'
    else
        fail "self-test FAAL - zie $DEST/hello_test.err"
    fi
fi

say "KLAAR. Start met: $BIN_DIR/noodle run <bestand.nc>"
say "Update later met: $BIN_DIR/noodle update   (rollback: $BIN_DIR/noodle update --rollback)"
exit 0
