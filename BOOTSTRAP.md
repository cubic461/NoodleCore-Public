# Bootstrap: why there is Python in this repo

NoodleCore compiles itself since May 2026 (fixed-point proven: build v4 == v5).
The compiler is written in NoodleCore — 8 modules, ~21,700 lines (Dec 2026
count; the May 2026 fixed point was ~10,400), in
`src/stdlib_nc/` (lexer.nc, parser.nc, nir_converter.nc, llvm_generator.nc,
transpile.nc, vm.nc, validator.nc, runtime.nc).

**The chicken-and-egg problem:** to compile a compiler written in NoodleCore,
you need a NoodleCore compiler. On the maintainers' machines that binary
exists. On a fresh machine you have nothing yet.

**Two ways out:**
1. Ship prebuilt binaries — not auditable, platform-specific, trust issue.
2. Ship a small seed compiler in a language you already have (Python).

This repo chooses 2 — the same pattern GCC (bootstrap phases) and Rust
(mrustc) use. The Python code under `src/noodle_lang/` and `src/noodlecore/`
is that **seed only**: it compiles the NoodleCore-in-NoodleCore compiler once;
from then on NoodleCore takes over completely. The product is the `.nc`
language, the 279-module standard library, and the C backend.

**Status today:** the install flow still routes through the Python seed
(`noodle` / `noodlec` entry points). Native-first entry points are on the
roadmap; the language itself has not needed Python since May 2026.
