#!/bin/sh
# Bouwt de NoodleCore RPM op een RPM-machine (internal-ref). Draait als root op de doelmachine.
# Gebruik:  build-rpm.sh <payload-dir> <versie> <output-dir> [repo-dir]
#   payload-dir : map met pip --target payload (map 'lib' of de payload-zelf)
#   repo-dir    : mirror-checkout (voor examples); default: scriptlocatie ../../
#
# Installatie op de machine zelf bewijst de RPM: dnf/yum install + selftest.sh.

set -eu
PAYLOAD=${1:?payload-dir verplicht}
VER=${2:?versie verplicht}
OUTDIR=${3:?output-dir verplicht}
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=${4:-$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)}

WORK=$(mktemp -d /tmp/noodle-rpm.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

# rpm-build aanwezig?
if ! command -v rpmbuild >/dev/null 2>&1; then
    echo "[build-rpm] rpmbuild ontbreekt — installeren (dnf)"
    dnf install -y rpm-build || { echo "dnf install rpm-build faalde" >&2; exit 1; }
fi

# 1. payload-tarball (naam moet matchen met Source0 in de spec)
SRCNAME="noodlecore-payload-$VER"
mkdir -p "$WORK/$SRCNAME/lib"
cp -R "$PAYLOAD/lib/." "$WORK/$SRCNAME/lib/"
# examples erbij (de spec installeert ze onder /usr/share/noodlecore/examples;
# %post en de zelftest verwijzen ernaar)
mkdir -p "$WORK/$SRCNAME/examples"
cp "$REPO"/examples/*.nc "$WORK/$SRCNAME/examples/" 2>/dev/null || true
find "$WORK/$SRCNAME" -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
find "$WORK/$SRCNAME" -name '*.pyc' -delete 2>/dev/null || true
tar -C "$WORK" -czf "$WORK/$SRCNAME.tar.gz" "$SRCNAME"

# 2. rpmbuild-boom (géén brace-expansion: dit script draait onder sh/dash)
for d in BUILD RPMS SOURCES SPECS SRPMS; do
    mkdir -p "$WORK/rpmbuild/$d"
done
cp "$WORK/$SRCNAME.tar.gz" "$WORK/rpmbuild/SOURCES/"
cp "$REPO/packaging/rpm/noodlecore.spec" "$WORK/rpmbuild/SPECS/"
# versie uit spec-param overhevelen: spec heeft harde Version; herschrijf naar opgegeven VER
sed -i "s/^Version:        .*/Version:        $VER/" "$WORK/rpmbuild/SPECS/noodlecore.spec"

rpmbuild -bb \
    --define "_topdir $WORK/rpmbuild" \
    "$WORK/rpmbuild/SPECS/noodlecore.spec"

mkdir -p "$OUTDIR"
# noarch (BuildArch: noarch) — zoek hem in de noarch-map
find "$WORK/rpmbuild/RPMS" -name "noodlecore-$VER*.rpm" -exec cp {} "$OUTDIR/" \;
RPM=$(find "$OUTDIR" -name "noodlecore-$VER*.rpm" | head -1)
[ -n "$RPM" ] || { echo "RPM niet gevonden na build" >&2; exit 1; }
echo "OK: $RPM"
rpm -qip "$RPM" | sed -n '1,10p'
