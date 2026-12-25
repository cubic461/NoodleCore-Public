#!/bin/sh
# Bouwt het NoodleCore macOS .pkg (internal-ref).
# Gebruik:  build-pkg.sh <payload-dir> <versie> <output-dir> [repo-root]
#   payload-dir: map met 'lib' (uit build-payload.sh)
#
# Lay-out na installatie:
#   /Library/Frameworks/NoodleCore.framework/Versions/<v>/lib     python-payload
#   /Library/Frameworks/NoodleCore.framework/Versions/<v>/launchers
#   /Library/Frameworks/NoodleCore.framework/Versions/Current     symlink
#   /usr/local/bin/noodle, noolec                                 (postinstall)
#   /usr/local/share/noodlecore/examples                          (postinstall)
# Uninstall: sudo sh packaging/macos/uninstall.sh
#
# NOTARIZATION (vereist Developer ID; optionele signing-stap): als NC_SIGNING_IDENTITY
# gezet is, signeert dit script het pkg. Zonder identity bouwt hij het unsigned
# pkg — lokaal testbaar; download-installs vereisen later signing+notary.

set -eu
PAYLOAD=${1:?payload-dir verplicht}
VER=${2:?versie verplicht}
OUTDIR=${3:?output-dir verplicht}
REPO=${4:-$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)}

WORK=$(mktemp -d /tmp/noodle-pkg.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

ROOT="$WORK/root"          # -> wordt / (absolute lay-out in pkg)
FR="$ROOT/Library/Frameworks/NoodleCore.framework"
VERDIR="$FR/Versions/$VER"
mkdir -p "$VERDIR/lib" "$VERDIR/launchers" "$VERDIR/examples" "$WORK/scripts" "$OUTDIR"

# 1. payload in het framework
cp -R "$PAYLOAD/lib/." "$VERDIR/lib/"
find "$VERDIR" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
find "$VERDIR" -name '*.pyc' -delete 2>/dev/null || true
cp "$REPO"/examples/*.nc "$VERDIR/examples/" 2>/dev/null || true

# 2. Current-symlink + launchers (volgen Current -> versie-onafhankelijk updaten)
ln -s "$VER" "$FR/Versions/Current"

cat >"$VERDIR/launchers/noodle" <<'EOF'
#!/bin/sh
# NoodleCore launcher: nieuwste python3 >= 3.11 kiezen (zelfde beleid als install.sh)
best=""
bestmaj=0; bestmin=0
# Opzoeken één-na-één: dash `command -v a b c` stopt na de eerste hit.
for name in python3.15 python3.14 python3.13 python3.12 python3.11 python3; do
    cand=$(command -v "$name" 2>/dev/null) || continue
    v=$("$cand" -c 'import sys; print("%d.%d"%sys.version_info[:2])' 2>/dev/null) || continue
    maj=${v%%.*}; min=${v#*.}
    [ "$maj" -eq 3 ] 2>/dev/null || continue
    [ "$min" -ge 11 ] 2>/dev/null || continue
    if [ "$min" -gt "$bestmin" ]; then best="$cand"; bestmin=$min; fi
done
[ -n "$best" ] || { echo "noodle: geen python3 >= 3.11 gevonden in PATH. Installeer Python 3.11+ van python.org" >&2; exit 1; }
exec "$best" -c 'import sys; sys.path.insert(0, "/Library/Frameworks/NoodleCore.framework/Versions/Current/lib"); from noodlecore.public_runner import main; sys.argv[0]="noodle"; sys.exit(main())' "$@"
EOF
sed 's|noodlecore.public_runner|noodle_lang.compiler|; s|sys.argv\[0\]="noodle"|sys.argv[0]="noodlec"|' \
    "$VERDIR/launchers/noodle" >"$VERDIR/launchers/noodlec"
chmod 755 "$VERDIR/launchers/noodle" "$VERDIR/launchers/noodlec"

# 3. postinstall: launchers + examples naar systeempaden
cat >"$WORK/scripts/postinstall" <<'EOF'
#!/bin/sh
# NoodleCore pkg postinstall (internal-ref)
set -u
FR="/Library/Frameworks/NoodleCore.framework"
mkdir -p /usr/local/bin /usr/local/share/noodlecore/examples
cp "$FR/Versions/Current/launchers/noodle"  /usr/local/bin/noodle
cp "$FR/Versions/Current/launchers/noodlec" /usr/local/bin/noodlec
chmod 755 /usr/local/bin/noodle /usr/local/bin/noodlec
cp "$FR/Versions/Current/examples/"*.nc /usr/local/share/noodlecore/examples/ 2>/dev/null || true
echo "NoodleCore geinstalleerd. Zelftest: noodle --version && noodle run /usr/local/share/noodlecore/examples/hello.nc"
exit 0
EOF
chmod 755 "$WORK/scripts/postinstall"

# 4. bouwen (signing alleen als identity gezet)
PKG="$OUTDIR/NoodleCore-$VER.pkg"
IDENTITY=${NC_SIGNING_IDENTITY:-}
if [ -n "$IDENTITY" ]; then
    pkgbuild --root "$ROOT" --identifier io.noodlecore.noodlecore --version "$VER" \
        --scripts "$WORK/scripts" --sign "$IDENTITY" "$PKG"
else
    pkgbuild --root "$ROOT" --identifier io.noodlecore.noodlecore --version "$VER" \
        --scripts "$WORK/scripts" "$PKG"
fi

echo "OK: $PKG"
pkgutil --check-signature "$PKG" 2>&1 | sed -n '1,3p'

# 5. notarization (opt-in: NC_NOTARIZE_PROFILE = keychain-profiel uit
#    `xcrun notarytool store-credentials`). Vereist een signed pkg (Developer ID);
#    zonder profile (default) slaat deze stap stil over.
PROFILE=${NC_NOTARIZE_PROFILE:-}
if [ -n "$PROFILE" ]; then
    [ -n "$IDENTITY" ] || { echo "notarization overslaan: NC_SIGNING_IDENTITY ontbreekt (pkg is unsigned, notary weigert)" >&2; exit 0; }
    SUBMIT_OUT=$(xcrun notarytool submit "$PKG" --keychain-profile "$PROFILE" --wait 2>&1)
    echo "$SUBMIT_OUT"
    echo "$SUBMIT_OUT" | grep -q 'status: Accepted' || { echo "notarization FAAL: zie output hierboven" >&2; exit 1; }
    xcrun stapler staple "$PKG"
    xcrun stapler validate "$PKG"
    echo "NOTARIZED+STAPLED: $PKG"
fi
