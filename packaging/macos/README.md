# packaging/macos/README.md — macOS packaging internal-ref
## Wat hier staat
- `build-pkg.sh` — bouwt NoodleCore-<v>.pkg vanuit een pure-python payload
- `uninstall.sh` — volledige de-installatie (framework + launchers + pkg-records)

## Lay-out na installatie
- /Library/Frameworks/NoodleCore.framework/Versions/<v>/lib — volledige python-payload
- /usr/local/bin/noodle, /usr/local/bin/noodlec — launchers (volgen Versions/Current)
- /usr/local/share/noodlecore/examples — voorbeelden

## Notarization-status (21 nov 2026)
GEEN Apple Developer ID aanwezig. Notarization (vereist voor Gatekeeper-doorgang
bij download) is nog niet geregeld:
1. Apple Developer Program-lidmaatschap ($99/jaar) — te beslissen
2. Developer ID Application-certificaat in login-keychain
3. Dan: `NC_SIGNING_IDENTITY="Developer ID Installer: ..." ./build-pkg.sh`
   → build-pkg.sh signeert + notarize-submit-hook (xcrun notarytool) toevoegen
Zonder signing werkt het pkg lokaal perfect (installer + selftest PASS),
maar Gatekeeper blokkeert download-installs. Voor de GitHub-release betekent
dit: het pkg wordt unsigned uitgegeven met duidelijke README-instructie (rechtermuisknop → Open),
of wachten op Developer ID.

## Waarom framework-lay-out
Launchers volgen Versions/Current: toekomstige updates installeren een nieuwe
versie-map en schuiven de symlink om — zelfde atomaire-switch patroon als
install.sh (NOO- Versions/Current ↔ install.sh $PREFIX/current).
