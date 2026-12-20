#!/bin/sh
# NoodleCore POSIX-uninstaller (internal-ref) voor install.sh-installaties.
# Verwijdert $PREFIX (versies, current, bin-wrappers). PREFIX staat in
# $PREFIX/current/install.json als je het kwijt bent.
#
# Gebruik:  sh packaging/common/uninstall.sh [PREFIX]
#           (default PREFIX = scriptlocatie/../.. nutteloos bij installatie uit een checkout; geef PREFIX mee)

set -u
PREFIX=${1:?PREFIX verplicht (map met versions/ en bin/, zie installatie-output van install.sh)}

[ -d "$PREFIX" ] || { echo "[uninstall] PREFIX bestaat niet: $PREFIX"; exit 1; }

for sub in versions current bin; do
    if [ -e "$PREFIX/$sub" ]; then
        rm -rf "$PREFIX/$sub"
        echo "[uninstall] verwijderd: $PREFIX/$sub"
    fi
done

# rest-check
LEFT=$(find "$PREFIX" -maxdepth 1 | wc -l | tr -d ' ')
if [ "$LEFT" = "1" ]; then
    rmdir "$PREFIX" 2>/dev/null && echo "[uninstall] lege PREFIX-map verwijderd" || true
fi

echo "[uninstall] KLAAR (venv-python en eventuele systeem-pakketten blijven onaangetast)"
