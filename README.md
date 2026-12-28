# NoodleCore

> Easy as Python, fast as C. Installs in under a minute — 279 modules included.

[![CI](https://github.com/cubic461/NoodleCore-Public/actions/workflows/ci.yml/badge.svg)](https://github.com/cubic461/NoodleCore-Public/actions/workflows/ci.yml)
[![License: PolyForm Noncommercial](https://img.shields.io/badge/license-PolyForm%20Noncommercial-blue)](LICENSE)
[![Website](https://img.shields.io/badge/website-noodlecore.io-orange)](https://noodlecore.io)

NoodleCore is a high-performance programming language that compiles to native C.
Write code with the simplicity of Python, get the speed of compiled C — no
manual translation, no C knowledge required.

## Why NoodleCore?

| Problem | NoodleCore |
|---------|-----------|
| Python is slow for compute-heavy work | NoodleCore compiles to optimized C automatically |
| C is hard to write and maintain | NoodleCore syntax is clean and Python-like |
| Writing C bindings by hand is tedious | NoodleCore does it in one command |

## Performance

Real benchmark results (NoodleCore compiled to C vs. pure Python):

| Benchmark | Python | NoodleCore | Speedup |
|-----------|--------|------------|---------|
| Matrix multiplication | 24.9 ms | 5.0 ms | **5.0x** |
| Mandelbrot set | 545 ms | 13 ms | **42x** |
| Mixed workload | 15.6 ms | 4.4 ms | **3.5x** |

Benchmarked on macOS with Clang auto-vectorization enabled. NoodleCore
output runs at 81% of hand-written C speed on average.

## Quick Start

### Install

**Easiest — platform packages from the
[v1.1.1 release](https://github.com/cubic461/NoodleCore-Public/releases/tag/v1.1.1):**

| Platform | Package | Install |
|---|---|---|
| macOS | `NoodleCore-1.1.1.pkg` | double-click, or `sudo installer -pkg NoodleCore-1.1.1.pkg -target /` |
| Linux (Debian/Ubuntu) | `noodlecore_1.1.1_all.deb` | `sudo apt install ./noodlecore_1.1.1_all.deb` |
| Linux (RHEL/Rocky/Fedora) | `noodlecore-1.1.1-1.noarch.rpm` | `sudo dnf install noodlecore-1.1.1-1.noarch.rpm` |
| Windows | `NoodleCore-1.1.1-windows-x64.zip` | unzip, then `powershell -ExecutionPolicy Bypass -File .\install.ps1` |

Packages are not code-signed yet, so macOS and Windows may show their standard
"unknown publisher" first-run notice (macOS: right-click → Open, or use the
`sudo installer` command above). Every release asset lists its `sha256` so a
download can be verified independently. See
[packaging/README.md](packaging/README.md).

Or from a repo checkout (no network needed by the installer itself):

```bash
git clone https://github.com/cubic461/NoodleCore-Public.git
cd NoodleCore
./install.sh --test
```

`install.sh` creates its own virtual environment (so it works on
externally-managed Python — PEP 668), installs the `noodle` command, prints a
version proof (`NoodleCore 1.1.1`) and, with `--test`, compiles and runs
`examples/hello.nc` as a final check. Add the printed `bin/` directory to your
`PATH` and you are done.

Installs are **versioned**: each version lives in its own directory
(`<prefix>/versions/vX.Y.Z/`) and `<prefix>/current` is switched to it with an
atomic rename. Previous versions stay on disk, so updating never destroys your
working setup.

### Update / rollback

```bash
noodle update --check     # is there a newer release? (no install)
noodle update             # download, verify, install next to, atomic switch
noodle update --list      # installed versions (* = active)
noodle update --rollback  # switch back to the previous version
```

The updater reads the remote version from the source repository
(`https://github.com/cubic461/NoodleCore-Public.git` by default; override with
`NOODLE_UPDATE_SOURCE` or `--source`), downloads it as a tarball, records its
`sha256` + commit in the version's `install.json`, installs it into a fresh
`versions/vX.Y.Z/` directory and only then switches `current` — atomically. If
anything fails mid-way, the previously active version stays active. Rolling
back is instant: it just points `current` at the older directory again.

Manual alternative:

```bash
git clone https://github.com/cubic461/NoodleCore-Public.git
cd NoodleCore
pip install -e .
```

**Note:** on systems with externally-managed Python (PEP 668 — NixOS, recent
Debian/Ubuntu, Fedora), install into a virtual environment instead:

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -e .
```

**Prerequisite:** A C compiler toolchain must be installed:

- macOS: `xcode-select --install` (provides clang)
- Debian/Ubuntu: `sudo apt install clang` (or `gcc`)
- Rocky/RHEL/CentOS/Fedora: `sudo dnf install gcc` (or `clang`)
- NixOS: `nix-shell -p gcc` (or add gcc to your environment; clang works too)
- Alpine: `apk add clang gcc musl-dev` (clang alone cannot link: the GCC
  runtime libraries and C startup files live in separate packages)

**Note:** NoodleCore needs Python 3.11 or newer. On Rocky/RHEL/CentOS 9 the
default `python3` is 3.9 — install the parallel package instead:
`sudo dnf install python3.11 python3.11-pip`.

The runner auto-detects the compiler (`cc`, `clang`, `gcc` — in that order)
and you can override it with `--cc gcc` or the `NC_CC` environment variable.
Linux builds link with `-lm` automatically (glibc/musl keep libm separate;
macOS has it in libSystem and ignores the flag). The runner reports which
compiler it picked (`[noodle] C compiler: cc (auto-detected)`) or exits with
a clear error telling you how to install one.

### Hello World

Create `hello.nc`:

```noodle
fn main() {
    let message = "Hello, NoodleCore!"
    print(message)
}
```

Compile and run:

```bash
noodle run hello.nc
```

### Functions and Loops

```noodle
fn fibonacci(n: i32) -> i32 {
    let mut a: i32 = 0
    let mut b: i32 = 1
    let mut i: i32 = 0
    while i < n {
        let temp: i32 = a + b
        a = b
        b = temp
        i = i + 1
    }
    return a
}

fn main() {
    let result: i32 = fibonacci(10)
    print(result)  // Output: 55
}
```

## Language Features

- **Type inference** — `let x = 42` (type inferred) or `let x: i32 = 42` (explicit)
- **Functions** — Parameters, return types, default values
- **Control flow** — `if`/`elif`/`else`, `while`, `for` loops
- **Arrays & structs** — Native data structures with typed fields
- **Classes & inheritance** — OOP with `super()` calls
- **C interop** — Compiles to native C, loads as `.dylib`/`.so` via ctypes
- **Self-hosting & self-compiling since May 2026** — fixed-point proven (v4 == v5). The NoodleCore compiler is written in NoodleCore: 8 modules, 21,700+ lines (Dec 2026 count, see `BOOTSTRAP.md`).
- **Standard library** — 279 modules including I/O, math, strings, arrays, crypto
  (plus 27 more in subpackages such as `jit/`, not yet in the CI compile-suite)
- **Auto-vectorization** — Clang SIMD auto-vectorization for eligible loops

## Architecture

```
.nc Source Code
      |
      v
  Compiler Pipeline
  1. Lexer (tokenizer)
  2. Parser (AST builder)
  3. NIR (Noodle Intermediate Representation)
  4. C Code Generator
      |
      v
  .c File (optimized C)
      |
      v
  Clang / GCC
      |
      v
  Native Binary
```

NoodleCore compiles `.nc` source to C, then uses Clang to produce native
binaries. The result: C-level performance with high-level syntax.

## Documentation

| Resource | Description |
|----------|-------------|
| [Getting Started](docs/getting-started.md) | Installation and first steps |
| [Windows Install](docs/windows-install.md) | Windows/MSYS2 setup |
| [Status](docs/STATUS.md) | What is proven to work (dated claims) |
| [Changelog](docs/CHANGELOG.md) | Version history |
| [CANONICAL.md](CANONICAL.md) | What lives where in this repo |

## Running Tests

```bash
python -m pytest tests/ -v
```

## VS Code Extension

```bash
code --install-extension vscode-extension/noodle-ide-1.0.2.vsix
```

Provides syntax highlighting, code completion, and error detection.

## Project Structure

```
NoodleCore/
  README.md
  LICENSE
  CONTRIBUTING.md
  pyproject.toml          Package configuration
  src/
    noodle_lang/          Bootstrap CLI entry points (Python seed — see BOOTSTRAP.md)
    noodlecore/           Bootstrap compiler core (Python seed: NIR, C code generator)
                         + C runtime sources (the native backend)
    stdlib_nc/            The product: 279 top-level .nc modules — standard library
                         AND the 8 self-hosted compiler modules (lexer.nc, parser.nc,
                         compiler.nc, nir_converter.nc, llvm_generator.nc, ...)
                         plus subpackages (jit/, docs/)
  examples/               Example NoodleCore programs
  tests/                  Test suite
  docs/                   Documentation
  vscode-extension/       VS Code IDE extension (.vsix)
  .github/workflows/      CI/CD pipelines
```

## Contributing

We welcome contributions! See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

1. Fork the repository
2. Create a feature branch (`git checkout -b feature/amazing-feature`)
3. Add tests for new functionality
4. Ensure all tests pass (`python -m pytest tests/ -v`)
5. Open a pull request

## License

NoodleCore is licensed under the **PolyForm Noncommercial License 1.0.0**
([LICENSE](LICENSE)) — a standard, [SPDX-registered](https://spdx.org/licenses/PolyForm-Noncommercial-1.0.0.html)
open license for noncommercial software.

**What that means for you, in plain terms:**

- **Use it freely** — personal projects, research, education, hobby builds,
  open-source work: all fine, no cost, no ask.
- **Companies and charities are welcome too** — schools, research institutes,
  charities, and public organizations may use it under the same license.
- **Commercial use needs a separate license** — if your product earns money,
  contact michael@noodlecore.io first. Everything else stays free.

GitHub shows this license as "Other" because it does not track PolyForm
licenses in its sidebar — the license text above is the real one, and the
SPDX marker at the top of [LICENSE](LICENSE) makes it machine-readable for
any license scanner.

## Links

- **Website**: [noodlecore.io](https://noodlecore.io)
- **GitHub**: [cubic461/NoodleCore-Public](https://github.com/cubic461/NoodleCore-Public)
- **Issues**: [GitHub Issues](https://github.com/cubic461/NoodleCore-Public/issues)
