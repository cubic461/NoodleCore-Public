#!/bin/sh
# Bouwt de Windows-distributie-zip (internal-ref). Draait op elke POSIX-machine
# (CI-linux-runner of lokaal); de zip bevat pure-python payload dus geen
# Windows-host nodig voor het BOUWEN — alleen voor het TESTEN.
#
# Gebruik:  build-windows-zip.sh <payload-dir> <versie> <output-dir> [repo-root]
# Resultaat: NoodleCore-<versie>-windows-x64.zip
#   lib/            pure-python payload (pip --target)
#   examples/       *.nc voorbeelden (voor de zelftest)
#   install.ps1     installer (van packaging/windows/)
#   uninstall.ps1   uninstaller
#   README.txt      installatie-instructies

set -eu
PAYLOAD=${1:?payload-dir verplicht}
VER=${2:?versie verplicht}
OUTDIR=${3:?output-dir verplicht}
# OUTDIR absoluteren t.o.v. de aanroep-CWD (aan scriptstart, vóór enige cd):
# beneden cd't dit script naar $WORK; een relatief output-pad wijst dan
# naar de tijdelijke map in plaats van de aanroeper.
case "$OUTDIR" in /*) ;; *) OUTDIR=$PWD/$OUTDIR ;; esac
REPO=${4:-$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)}

WORK=$(mktemp -d /tmp/noodle-winzip.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/lib" "$WORK/examples"
cp -R "$PAYLOAD/lib/." "$WORK/lib/"
find "$WORK/lib" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
find "$WORK/lib" -name '*.pyc' -delete 2>/dev/null || true
cp "$REPO"/examples/*.nc "$WORK/examples/" 2>/dev/null || true
cp "$REPO/packaging/windows/install.ps1" "$REPO/packaging/windows/uninstall.ps1" "$WORK/"

cat >"$WORK/README.txt" <<EOF
NoodleCore $VER voor Windows
============================

1. Uitpakken naar een map, bijv. Downloads\NoodleCore
2. PowerShell openen in die map en draaien:
   powershell -ExecutionPolicy Bypass -File .\install.ps1

De installer:
- zoekt zelf de nieuwste Python 3.11+ (opent anders de downloadpagina),
- installeert naar C:\NoodleCore (aanpasbaar met -InstallDir),
- draait een zelftest (versie + compileer hello.nc).

Voor 'noodle build/run' is een C-compiler nodig (MinGW-w64 gcc aanbevolen,
zie docs/windows-install.md in de repository).

De-installeren: powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
EOF

mkdir -p "$OUTDIR"
ZIP="$OUTDIR/NoodleCore-$VER-windows-x64.zip"
# --symlinks: payload bevat er geen; -X: macOS-metadata (._* ) buiten de zip houden
cd "$WORK" && zip -q -r -X "$ZIP" lib examples install.ps1 uninstall.ps1 README.txt

echo "OK: $ZIP"
unzip -l "$ZIP" | tail -3
