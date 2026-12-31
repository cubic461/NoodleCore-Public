#!/bin/sh
# NoodleCore macOS uninstall (internal-ref).
# Verwijdert framework, launchers, examples en pkg-records.
# Gebruik: sudo sh packaging/macos/uninstall.sh

set -u
echo "[uninstall] NoodleCore verwijderen..."

FR="/Library/Frameworks/NoodleCore.framework"
if [ -d "$FR" ]; then
    rm -rf "$FR"
    echo "[uninstall] framework verwijderd: $FR"
else
    echo "[uninstall] framework niet gevonden (niets te doen)"
fi

for b in noodle noodlec; do
    if [ -e "/usr/local/bin/$b" ]; then
        rm -f "/usr/local/bin/$b"
        echo "[uninstall] launcher verwijderd: /usr/local/bin/$b"
    fi
done

if [ -d /usr/local/share/noodlecore ]; then
    rm -rf /usr/local/share/noodlecore
    echo "[uninstall] examples verwijderd"
fi

# pkg-database opschonen (anderepkgutil --forget)
PKG_ID="io.noodlecore.noodlecore"
if pkgutil --pkg-info "$PKG_ID" >/dev/null 2>&1; then
    pkgutil --forget "$PKG_ID"
    echo "[uninstall] pkg-record vergeten: $PKG_ID"
fi

echo "[uninstall] KLAAR"
