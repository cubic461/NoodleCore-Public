# packaging/ — NoodleCore cross-platform installers (internal-ref)

Doel: één-commando installatie van de NoodleCore-toolchain op Linux, Windows
en macOS, met zelftest na installatie en een uninstaller per platform.

## Kern-ontwerp: één pure-python payload (bewezen 0 native modules)

`common/build-payload.sh` installeert de toolchain met `pip install --target`
naar `lib/`. Die payload is 100% pure python (geen .so/.dylib/.pyd — hard
gecheckt door het script). Daardoor:
- dezelfde payload dekt alle drie de platformen,
- bouwen kan overal (CI-linux-runner bouwt ook de Windows-zip),
- platform-specifieke lagen zijn alleen wrappers/launchers.

De C-compilatie (NC -> C -> binary) gebeurt op de machine van de gebruiker:
de pakketten adviseren gcc (Recommends/README) en de zelftest controleert
de aanwezigheid en faalt duidelijk als hij ontbreekt.

## Per platform

| Platform | Bouw | Install | Uninstall | Zelftest |
|---|---|---/|---|---|
| Linux .deb | `deb/build-deb.sh` | `apt install ./noodlecore_*.deb` | `apt remove noodlecore` | `common/selftest.sh` |
| Linux .rpm | `rpm/build-rpm.sh` (Rocky 9 bewezen) | `dnf install ./noodlecore-*.rpm` | `dnf remove noodlecore` | idem |
| macOS .pkg | `macos/build-pkg.sh` | dubbelklik of `installer -pkg` | `macos/uninstall.sh` | idem |
| Windows | `windows/build-windows-zip + install.ps1` | zip + install.ps1 | uninstall.ps1 | in install.ps1 |
| POSIX-script | `install.sh` in de repo-root | `./install.sh --test` | `common/uninstall.sh` | `--test` flag |

## Zelftest (overal hetzelfde bewijs)

`common/selftest.sh` (POSIX) checkt: noodle --version → C-compiler → compileer
+ draai een echt programma (begroeting + 6*7=42) en matcht de output.
Windows-install.ps1 heeft dezelfde checks ingebouwd.
Een zelftest-FAIL is een installatiefout, geen compiler-bug — zie het err-paad
in het script.

## Release-CI (tag-only)

`.github/workflows/release-packages.yml`: bij elke tag `v*` bouwt de matrix
(ubuntu/macos/windows) alle pakketten uit dezelfde payload en hangt ze aan de
GitHub-release. `workflow_dispatch` = proefrun zonder release (geen
Actions-minuten-verbranding op gewone pushes).

## Status & bewijs (21 nov 2026)

- Payload: PASS (pure python, 16MB, hello.nc draait)
- .deb: gebouwd op LATITUDE (NixOS-dpkg), INSTALL-PROOF op Gen9-clone niet
  mogelijk (geen Debian/Ubuntu-host beschikbaar) — .deb + .rpm beide gebouwd,
  .rpm end-to-end bewezen op echte Rocky 9
- .rpm: end-to-end PASS op Gen9 (Rocky 9.8): rpmbuild → dnf install → noodle
  --version → compileer hello.nc → 42 (2026-11-21)
- macOS .pkg: gebouwd + lokaal geïnstalleerd (target-volumes) op de iMac,
  zelftest PASS
- Windows-zip: end-to-end PASS op schone Windows 11 (24nov 2026):
  zip -> install.ps1 (findt zelf Python 3.11.9) -> zelftest (hello.nc + 6*7=42)
  -> uninstall.ps1 clean; MSYS2-gcc 16.1.0 als C-compiler; transcript in internal-ref
- POSIX install.sh: al aanwezig (internal-ref), uninstall.sh erbij
- De publicatie van deze packaging-tree naar de publieke mirror volgt met de
  eerste release (backlog) — geen publieke release vóórdat de packaging-tree
  is doorgelicht.

## Open beslispunten (backlog)

1. Apple Developer ID ($99/jaar) — voor notarized .pkg
2. Windows code-signing-cert — voor signed MSI
3. Het moment van de eerste publieke release zelf (release-planning, backlog)
