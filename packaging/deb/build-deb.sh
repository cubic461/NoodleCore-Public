#!/bin/sh
# Bouwt noodcore_*.deb vanuit een pure-python payload (intern).
# Werkt op elke machine met dpkg-deb (Debian/Ubuntu, of NixOS met dpkg).
#
# Gebruik:  build-deb.sh <payload-dir> <versie> <output-dir>
#   payload-dir : map met de pip --target installatie (map 'lib': noodlecore/, noodle_lang/, bin/, ...)
#   versie      : bijv. 1.1.0
#   output-dir  : waar dist/noodlecore_<versie>_all.deb landt
#
# Lay-out na installatie:
#   /usr/lib/noodlecore/lib          volledige python-payload
#   /usr/bin/noodle, /usr/bin/noodlec  launchers (python3 >= 3.11, zie Depends)
#   /usr/share/noodlecore/examples   voorbeelden
# Uninstall: apt remove noodlecore (standaard dpkg-gedrag, geen extra script nodig).

set -eu
PAYLOAD=${1:?payload-dir verplicht}
VER=${2:?versie verplicht}
OUTDIR=${3:?output-dir verplicht}

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
STAGE=$(mktemp -d /tmp/noodle-deb.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT

LIB="$STAGE/usr/lib/noodlecore/lib"
mkdir -p "$LIB" "$STAGE/usr/bin" "$STAGE/usr/share/noodlecore/examples" "$STAGE/DEBIAN"

# payload kopiëren (payload-dir bevat zelf een map 'lib' met de packages);
# __pycache__/.pyc horen niet in een pakket (bouw-artefacten van de bouwmachine)
cp -R "$PAYLOAD/lib/." "$LIB/"
find "$LIB" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
find "$LIB" -name '*.pyc' -delete 2>/dev/null || true
cp "$REPO"/examples/*.nc "$STAGE/usr/share/noodlecore/examples/" 2>/dev/null || true

# launchers: python3 >= 3.11 (afgedwongen via Depends), absolute paden
cat >"$STAGE/usr/bin/noodle" <<'EOF'
#!/usr/bin/python3
import sys
sys.path.insert(0, "/usr/lib/noodlecore/lib")
from noodlecore.public_runner import main
if __name__ == "__main__":
    sys.exit(main() if callable(main) else 0)
EOF
cat >"$STAGE/usr/bin/noodlec" <<'EOF'
#!/usr/bin/python3
import sys
sys.path.insert(0, "/usr/lib/noodlecore/lib")
from noodle_lang.compiler import main
if __name__ == "__main__":
    sys.exit(main() if callable(main) else 0)
EOF
chmod 755 "$STAGE/usr/bin/noodle" "$STAGE/usr/bin/noodlec"

SIZE_KB=$(du -sk "$STAGE/usr" | cut -f1)
cat >"$STAGE/DEBIAN/control" <<EOF
Package: noodlecore
Version: $VER
Section: devel
Priority: optional
Architecture: all
Depends: python3 (>= 3.11)
Recommends: gcc
Installed-Size: $SIZE_KB
Maintainer: Michael van Erp <michael@noodle-lang.org>
Description: NoodleCore toolchain - easy as Python, faster than C. Installs in under a minute — 278 modules included
 Compiler en runtime voor de NoodleCore-taal: NC broncode naar
 geoptimaliseerde native C. Bevat noodle/noodlec launchers,
 stdlib en voorbeelden. Zelftest: sh -c 'noodle --version && noodle run /usr/share/noodlecore/examples/hello.nc'
Homepage: https://noodlecore.io
EOF

cat >"$STAGE/DEBIAN/postrm" <<'EOF'
#!/bin/sh
# NoodleCore deb postrm (intern): opruimen wat dpkg laat liggen.
# python schrijft __pycache__ tijdens gebruik (zelftest/gebruiker) — die mappen
# zijn niet in de md5-sums van het pakket en blijven anders achter.
if [ "$1" = "purge" ] || [ "$1" = "remove" ]; then
    rm -rf /usr/lib/noodlecore
fi
exit 0
EOF
chmod 755 "$STAGE/DEBIAN/postrm"

mkdir -p "$OUTDIR"
# deterministische build: vaste mtime, daarna dpkg-deb --build <dir> <output>
find "$STAGE" -exec touch -d "@0" {} + 2>/dev/null || true
dpkg-deb --build "$STAGE" "$OUTDIR/noodlecore_${VER}_all.deb"

echo "OK: $OUTDIR/noodlecore_${VER}_all.deb"
dpkg-deb --info "$OUTDIR/noodlecore_${VER}_all.deb" | sed -n '1,12p'
