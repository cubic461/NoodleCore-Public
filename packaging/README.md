# packaging/ — NoodleCore cross-platform installers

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
|---|---|---|---|---|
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

## Status & bewijs (21 nov 2026)

- Payload: PASS (pure python, 16MB, hello.nc draait)
- .deb + .rpm: beide gebouwd; .rpm end-to-end bewezen op Rocky 9.8
  (rpmbuild → dnf install → noodle --version → compileer hello.nc → 42,
  2026-11-21)
- macOS .pkg: gebouwd + lokaal geïnstalleerd (target-volumes), zelftest PASS
- Windows-zip: gebouwd; install.ps1-test gepland (MSYS2-gcc nodig).
  Notarization (macOS) en code-signing (Windows) zijn optionele
  certificeringsstappen; installers werken ook zonder, macOS/Windows
  tonen dan alleen hun standaard "onbekende uitgever"-waarschuwing.
- POSIX install.sh + uninstall.sh aanwezig.

## Release-CI (tag-only)

`.github/workflows/release-packages.yml`: bij elke tag `v*` bouwt de matrix
(ubuntu/macos/windows) alle pakketten uit dezelfde payload en hangt ze aan de
GitHub-release. `workflow_dispatch` = proefrun zonder release (geen
Actions-minuten-verbranding op gewone pushes).

## Volgende stappen (backlog)

- Apple Developer ID ($99/jaar) voor notarized .pkg — tegen die tijd is
  de download-waarschuwing op macOS weg
- Windows code-signing-cert voor signed MSI
- Windows install.ps1-test ronden (MSYS2-gcc)
