# Packaging — cross-platform installers

Goal: one-command installation of the NoodleCore toolchain on Linux, Windows
and macOS, with a self-test after install and an uninstaller per platform.

## Core design: one pure-Python payload

`common/build-payload.sh` installs the toolchain with `pip install --target`
into `lib/`. That payload is 100% pure Python (no .so/.dylib/.pyd — hard
checked by the script). As a result:

- the same payload covers all three platforms,
- packages can be built anywhere (a Linux CI runner also builds the Windows zip),
- platform-specific layers are only wrappers and launchers.

C compilation (NC -> C -> binary) happens on the user's machine: the packages
recommend gcc and the self-test checks for it and fails with a clear message
if it is missing.

## Per platform

| Platform | Build | Install | Uninstall | Self-test |
|---|---|---|---|---|
| Linux .deb | `deb/build-deb.sh` | `apt install ./noodlecore_*.deb` | `apt remove noodlecore` | `common/selftest.sh` |
| Linux .rpm | `rpm/build-rpm.sh` | `dnf install ./noodlecore-*.rpm` | `dnf remove noodlecore` | idem |
| macOS .pkg | `macos/build-pkg.sh` | double-click or `installer -pkg` | `macos/uninstall.sh` | idem |
| Windows | `windows/build-windows-zip` + `install.ps1` | zip + `install.ps1` | `uninstall.ps1` | in `install.ps1` |
| POSIX script | `install.sh` in the repo root | `./install.sh --test` | `common/uninstall.sh` | `--test` flag |

## Self-test (the same proof everywhere)

`common/selftest.sh` (POSIX) checks: `noodle --version` -> C compiler ->
compile and run a real program (greeting + 6*7=42) and matches the output.
`windows/install.ps1` has the same checks built in.
A self-test FAIL is an installation problem, not a compiler bug — see the
error path in the script.

## Release CI (tag-only)

`.github/workflows/release-packages.yml`: on every `v*` tag the matrix
(ubuntu/macos/windows) builds all packages from the same payload and attaches
them to the GitHub release. `workflow_dispatch` = dry run without releasing
(no Actions minutes spent on regular pushes).

## Status & proof (Nov 2026)

- Payload: PASS (pure Python, 16 MB, `hello.nc` runs)
- .rpm: end-to-end PASS on a clean Rocky 9.8 machine (rpmbuild -> dnf
  install -> `noodle --version` -> compile `hello.nc` -> 42, 21 Nov 2026)
- .deb: built; install-proof on a Debian/Ubuntu host pending
- macOS .pkg: built and installed locally, self-test PASS
- Windows zip: end-to-end PASS on a clean Windows 11 machine (24 Nov 2026):
  zip -> `install.ps1` (finds Python 3.11.9 itself) -> self-test
  (`hello.nc` + 6*7=42) -> `uninstall.ps1` clean; MSYS2-gcc 16.1.0 as the
  C compiler
- Packages are not code-signed yet. macOS and Windows show their standard
  "unknown publisher" first-run notice; the installers themselves work
  normally (on macOS: right-click -> Open, or `sudo installer`).
- Every release lists the `sha256` of each asset so a download can be
  verified independently.

## Planned follow-ups

- Code signing and notarization (removes the first-run notice)
- .deb install-proof on a Debian/Ubuntu host
