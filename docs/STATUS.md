# NoodleCore - Status

**Laatst bijgewerkt:** 17 nov 2026
**Snelste vertrekpunt:** [CANONICAL.md](../CANONICAL.md) (wat woont waar)
en [getting-started.md](getting-started.md) (installeren en beginnen).

Elke claim hieronder heeft een datum. De status-documenten van voor
nov 2026 (PHASE_7_SELF_HOSTING, SELF_HOSTING_ANALYSIS, COMPILER_STATUS
en de mrt-jul verslagen) zijn op 17 nov 2026 samengevoegd tot dit ene
document; de historie staat in git.

## Compiler

| Claim | Datum | Bewijs |
|---|---|---|
| NC -> C pipeline werkt end-to-end | 2026-11-15 | schone Rocky-9.8 VM: install.sh --test draait hello.nc, output "Hello from .nc bytecode!" + "Result: 52" |
| LLVM-backend naast C-backend | 2026-11-16 | nir/cli.py --backend llvm; arm64 cross-compile OK |
| Windows/MSYS2-port | 2026-11-16 | 8 echte bugs gefixt (encoding, arc4random, libssh2/OpenSSL-stubs); hello_inc.nc RC=0 op MSYS2-gcc (commit 2271fcb) |
| Python-eis: 3.11 of nieuwer | 2026-11-16 | pyproject requires-python >=3.11; install.sh kiest nieuwste python3 >=3.11 |
| Parser hangt niet op malformed input | 2026-11-17 | NIR-parser hang-fix tensor-shape-lus (commit c825019) |
| Taalfuncties (bewezen door testsuite) | 2026-11-17 | structs, classes/inheritance, generators (yield), match/case, try/catch via setjmp/longjmp, functie-overloading (arity + types), float-arithmetic, regex/datetime/string builtins - zie tests/ (1779 passed) |

## Standaardbibliotheek

| Claim | Datum | Bewijs |
|---|---|---|
| 279 stdlib-modules in src/stdlib_nc | 2026-11-17 | ls-telling; 4 kernmodules (lexer/parser/nir_converter/llvm_generator.nc) parse-probe PARSE-OK 17 nov |
| Self-hosting-lijn: compiler-onderdelen herschreven in NC | 2026-09-30 | laatste sync stdlib_nc met hoofdrepo (git); de actieve compileerroute is vandaag de Python-toolchain (zie CANONICAL.md) |
| Pure NC modules: strutils (24 fns), math, csv/dataframe-parsers, http_server | 2026-07-29 | git-historie; http_server curl-getest (/, /status, /health, 404) |

## Installer / update / platformen

| Claim | Datum | Bewijs |
|---|---|---|
| install.sh werkt van nul op schone Linux | 2026-11-15 | Rocky-9.8 VM zonder noodle/pip/cc: nette exit 1 met hint zonder cc; na dnf install gcc volledig PASS |
| noodle update + rollback | 2026-11-15 | v1.1.0 -> v1.2.0 update + rollback, bewezen op Rocky-9 VM en macOS |
| macOS Intel | 2026-11-16 | hello + 7 release-tests RC=0 |
| Apple Silicon | 2026-11-16 | cross-compile arm64 OK; run-test op echte M-machine staat open |
| Test-suite draait na curatie | 2026-11-17 | 1779 passed / 112 pre-existing failed (identiek aan kale HEAD) / 54 errors zijn Linux-fixtures; runner-crash gefixt (commit c825019) |

## Bekende beperkingen (actueel)

- Parse-errors op onbekende syntax worden als warnings weggedrukt en
  leveren een leeg programma op; `noodle build` exit 0. Known gap,
  17 nov gemeten (async-syntax-probe).
- Floats afwisselend als IEEE-754 bit-patterns in int64-registers:
  print vereist f64-annotatie of float literal.
- alloc(n) alloceert n * 8 bytes (array-elementen zijn 8 bytes).
- C runtime functies moeten int64 returnen (void = UB).
- Geen stabiliteitsgaranties: vroege release, API kan wijzigen
  (zie RELEASE_NOTES.md).

## Niet bewezen / bewust geen claim

- Async/await: `async fn` + `await` WEL geimplementeerd (NOO-3152,
  25 nov): actieve parser accepteert de modifier en lowered await naar
  async_runtime-calls. Buiten scope: `async with` en actor-berichten.
- GPU/CUDA/JIT-onderdelen uit eerdere docs: geen CUDA in de publieke
  tooling; claims niet herhaald.

## Zie ook (2dec, dekkings-gate)
- MLIR-backend: src/noodlecore/nir/mlir_generator.py (naast LLVM, STATUS.md)
- FFI: src/noodle_lang/ffi.py (tutorial: docs/tutorials/FFI_TUTORIAL.md)


## C-runtime van de NC-AI-stack (src/noodlecore/runtime/)

Native runtime-laag onder de AI/GPU-schaal (MatMul, attention, OpenCL, tensors/vectors, NDB-bridges):

| bestand | KB |
|---|---|
| `_noodle_entry.c` | 521 |
| `bytecode_stubs.c` | 6 |
| `nc_attention_runtime.c` | 9 |
| `nc_cpu_dispatch.c` | 14 |
| `nc_llvm_ndb_shim.c` | 8 |
| `nc_matmul_runtime.c` | 4 |
| `nc_opencl_runtime.c` | 13 |
| `nc_runtime_min.c` | 134 |
| `nc_runtime_prims.c` | 4 |
| `nc_runtime_strings.c` | 9 |
| `noodledb_bridge.c` | 8 |
| `noodledb_stensor.c` | 51 |
| `noodledb_tensor.c` | 17 |
| `noodledb_vector.c` | 16 |
