# packaging/macos — macOS package (.pkg)

## Contents
- `build-pkg.sh` — builds `NoodleCore-<v>.pkg` from the pure-Python payload
- `uninstall.sh` — full uninstall (framework + launchers + pkg receipts)

## Installed layout
- `/Library/Frameworks/NoodleCore.framework/Versions/<v>/lib` — full Python payload
- `/usr/local/bin/noodle`, `/usr/local/bin/noodlec` — launchers (follow `Versions/Current`)
- `/usr/local/share/noodlecore/examples` — examples

## Installing a downloaded package
Release packages are not code-signed yet, so macOS shows its standard
first-run notice for downloaded packages. Two ways to install:

- Right-click (or Control-click) the `.pkg` and choose **Open**, or
- From a terminal:

```bash
sudo installer -pkg NoodleCore-1.1.0.pkg -target /
```

Signing and notarization are planned follow-ups. Every release lists the
`sha256` of each asset so you can verify a download independently.

## Why a framework layout
Launchers follow `Versions/Current`: a future update installs a new version
directory and flips the symlink — the same atomic-switch pattern `install.sh`
uses (`versions/vX.Y.Z` + `current`).
