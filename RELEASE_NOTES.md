# NoodleCore v1.1.1

> Easy as Python, fast as C.

NoodleCore is a programming language that compiles to native C. You write
Python-like code, the toolchain hands you a compiled binary - no manual
translation, no C knowledge required.

## What is new in 1.1.1

- **First-run errors now speak your distro's language.** Without a C
  compiler, the runner used to tell every Linux user `apt install gcc` -
  wrong advice on Rocky/RHEL/CentOS/Fedora, where the package manager is
  dnf. It now reads `/etc/os-release` and prints the install command for
  the distro it is running on (a clean Rocky 9 machine now says
  `sudo dnf install gcc`).
- **The documented Python requirement is now honest everywhere**:
  3.11 or newer, with per-distro install instructions. On
  Rocky/RHEL/CentOS 9 the default `python3` is 3.9 — the parallel
  package (`sudo dnf install python3.11 python3.11-pip`) is the
  documented route.

## What works in this release (measured, not promised)

**Install from scratch.** `./install.sh --test` on a clean Rocky Linux 9.8
machine with nothing preinstalled (no noodle, no pip, no C compiler):

- Without a C compiler the installer stops with a clear message and a
  distro-specific install hint (exit code 1, no traceback).
- After `dnf install gcc`: full install, and the self-test compiles and runs
  `examples/hello.nc` successfully (exit code 0, expected output verified).

**Versioned installs.** Every install lands in its own directory
(`<prefix>/versions/vX.Y.Z/`) and `<prefix>/current` is switched to it with an
atomic rename. Old versions stay on disk. Updating never destroys your working
setup, and a failed update leaves the active version untouched.

**Update and rollback.** `noodle update` reads the newest version from the
source repository, downloads it as a tarball, records its sha256 and commit in
the version's `install.json`, installs it next to the current version, and
only then switches `current` - atomically. Proof run for this release line:
update from 1.1.0 to 1.2.0 (tarball 4,213,267 bytes, sha256 recorded),
`hello.nc` compiled and ran under the new version (exit code 0), then
`noodle update --rollback` switched back to 1.1.0 instantly with both versions
still on disk. All of this verified on both macOS and the clean Rocky 9.8
machine. Missing optional tools (git) produce a clear error with an install
hint, not a stack trace.

**Compiler toolchain.** The runner auto-detects your C compiler (`cc`, `gcc`,
`clang` - in that order, override with `--cc` or `NC_CC`), links with `-lm` on
Linux automatically, and reports which compiler it picked. Verified on fresh
Linux machines without any prior setup.

## What is NOT in this release

- **NoodleDB is not part of this repository.** The database engine is a
  separate product line and is not included in this download.
- The public repository is the language toolchain (compiler to C, runner,
  installer, updater). Internal engineering infrastructure is not published.
- No stability guarantees yet: this is a 1.1.x line from a working system,
  but APIs and CLI flags may still change between minor versions.

## Requirements

- Python 3.11 or newer
  - Debian/Ubuntu: `sudo apt install python3 python3-venv` (3.11+ is standard
    on current releases; on older ones use the deadsnakes PPA or python.org)
  - Rocky/RHEL/CentOS 9: the default `python3` is 3.9 — install the parallel
    package instead: `sudo dnf install python3.11 python3.11-pip`
  - Fedora: `sudo dnf install python3`
  - macOS/Windows: the official installers from python.org
- A C compiler: `cc`, `gcc` or `clang` (install hints per distro in the README)
- `git` (for installing from source and for updates)

## Install

```bash
git clone https://github.com/cubic461/NoodleCore-Public.git
cd NoodleCore
./install.sh --test
```

## License

PolyForm Noncommercial License 1.0.0 - free to use, study and modify for
noncommercial purposes. Commercial use: see noodlecore.io.
