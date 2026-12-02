# Standaardbibliotheek (src/stdlib_nc)

Automatisch gegenereerde inventaris van de 279 modules in `src/stdlib_nc/` 
(naam, omvang in KB, aantal symbolen als belangrijkheids-maat uit de codagraaf).
Dit is een index, geen per-functie referentie; per module geldt de bron zelf.

Totaal: 279 modules, 7 MB broncode.

## NoodleDB-SQL-kern

De SQL-engine van NoodleDB, geschreven in NC zelf: parser, executor, WAL, security, JIT en de packed column-store.

| module | KB | symbolen |
|---|---|---|
| `noodledb_sql_executor` | 3436 | 2028 |
| `noodledb_sql_parser` | 971 | 677 |
| `noodledb_sql_api` | 87 | 118 |
| `noodledb_sql_perf` | 31 | 80 |
| `noodledb_packed_store` | 51 | 75 |
| `noodledb_security` | 68 | 70 |
| `noodledb_sql_wal` | 23 | 65 |
| `noodledb_fts` | 39 | 47 |
| `noodledb_ledger` | 24 | 47 |
| `noodledb_adaptive` | 18 | 46 |
| `noodledb_raft` | 18 | 43 |
| `noodledb` | 16 | 42 |
| `noodledb_jit` | 28 | 41 |
| `noodledb_sql` | 25 | 40 |
| `noodledb_raft_net` | 23 | 38 |
| `noodledb_sql_persist` | 37 | 36 |
| `noodledb_v2store` | 28 | 33 |
| `noodledb_autoix` | 20 | 32 |
| `noodledb_policy` | 24 | 31 |
| `noodledb_test` | 40 | 28 |
| `noodledb_hnsw` | 28 | 28 |
| `noodledb_hybrid` | 21 | 24 |
| `noodledb_repl_net` | 14 | 22 |
| `noodledb_query_builder` | 10 | 18 |
| `noodledb_bench` | 5 | 18 |
| `noodledb_cdc` | 12 | 17 |
| `noodledb_compression_t2` | 24 | 14 |
| `noodledb_sharding` | 18 | 13 |
| `noodledb_sysstate2` | 21 | 12 |
| `noodledb_replication` | 11 | 12 |
| `noodledb_compression` | 10 | 11 |
| `noodledb_sysstate` | 13 | 10 |
| `noodledb_bench3` | 3 | 10 |
| `noodledb_bench5` | 3 | 10 |
| `noodledb_bench2` | 2 | 10 |
| `noodledb_bench4` | 2 | 10 |
| `noodledb_bench6` | 2 | 10 |
| `noodledb_bench7` | 2 | 10 |
| `noodledb_graph` | 20 | 8 |
| `noodledb_diag_noo811` | 3 | 4 |
| `noodledb_wal_runner` | 0 | 4 |
| `noodledb_simple` | 0 | 3 |
| `noodledb_sql_txn` | 0 | 2 |

## Compiler & VM

Zelfhosting-onderdelen: VM, interpreter, JIT, LLVM/MLIR-generatie, FFI.

| module | KB | symbolen |
|---|---|---|
| `ffi` | 26 | 239 |
| `jit_compiler` | 58 | 122 |
| `type_inference` | 24 | 89 |
| `vm` | 45 | 88 |
| `interpreter` | 56 | 87 |
| `llvm_generator` | 63 | 79 |
| `optimizer` | 41 | 75 |
| `parser` | 80 | 66 |
| `lexer` | 28 | 7 |
| `compiler` | 27 | 7 |
| `macros` | 5 | 4 |

## Geheugen & hardware

GC (cyclisch mark-sweep), arena's, SIMD/GPU.

| module | KB | symbolen |
|---|---|---|
| `gc` | 30 | 186 |
| `simd` | 12 | 41 |
| `tensor` | 7 | 41 |
| `memory` | 3 | 14 |

## IO & serialisatie

Bestanden, streams en formaatconversie.

| module | KB | symbolen |
|---|---|---|
| `file` | 7 | 261 |
| `json` | 17 | 162 |
| `pickle` | 16 | 60 |
| `yaml` | 14 | 32 |
| `toml` | 15 | 24 |
| `base64` | 12 | 20 |
| `io` | 0 | 20 |
| `path` | 1 | 11 |
| `csv` | 2 | 4 |

## Netwerk

Sockets en netwerkprimitieven.

| module | KB | symbolen |
|---|---|---|
| `net` | 9 | 281 |
| `socket` | 18 | 96 |
| `email` | 22 | 55 |
| `ssl` | 7 | 13 |
| `http` | 0 | 2 |

## Cryptografie & random

Hashing, encryptie en toeval.

| module | KB | symbolen |
|---|---|---|
| `crypto` | 23 | 205 |
| `hashlib` | 18 | 74 |
| `secrets` | 13 | 58 |
| `bcrypt` | 10 | 37 |
| `uuid` | 13 | 36 |
| `random` | 1 | 9 |

## Threading & concurrency

Draad- en synchronisatieprimitieven.

| module | KB | symbolen |
|---|---|---|
| `thread` | 14 | 192 |
| `threading_module` | 27 | 88 |
| `parallel` | 6 | 3 |
| `channel` | 34 | 2 |

## Async-runtime

De async/await-runtime (async fn + await zijn geïmplementeerd en live; zie STATUS.md).

| module | KB | symbolen |
|---|---|---|
| `async_runtime` | 24 | 99 |
| `async_await` | 19 | 2 |

## Tests & benchmarks

Referentietests en meetwerk (geen runtime-afhankelijkheid).

| module | KB | symbolen |
|---|---|---|
| `vm_tests` | 76 | 65 |
| `fib` | 10 | 33 |
| `gep_test` | 1 | 5 |
| `alloc_bench` | 2 | 4 |
| `benchmark_arith` | 0 | 3 |
| `bytecode_e2e_test` | 0 | 3 |

## Overige modules

Overige standaardfunctionaliteit.

| module | KB | symbolen |
|---|---|---|
| `collections` | 41 | 179 |
| `validator` | 56 | 99 |
| `regex` | 7 | 96 |
| `nir_converter` | 70 | 81 |
| `contextlib` | 19 | 71 |
| `subprocess` | 16 | 55 |
| `seccure` | 12 | 53 |
| `array` | 4 | 52 |
| `queue_module` | 25 | 48 |
| `log` | 13 | 48 |
| `string` | 3 | 47 |
| `ultra_memory` | 28 | 46 |
| `pathlib` | 15 | 46 |
| `hmac` | 13 | 46 |
| `math` | 1 | 46 |
| `benchmark_full` | 28 | 42 |
| `stack` | 12 | 41 |
| `gui` | 31 | 40 |
| `queue` | 15 | 39 |
| `cache` | 12 | 38 |
| `typecheck` | 17 | 37 |
| `mysql2ndb` | 32 | 36 |
| `memoization` | 18 | 36 |
| `nc_to_nir` | 14 | 36 |
| `throttle` | 10 | 35 |
| `args` | 17 | 34 |
| `benchmark_ultramemory` | 30 | 31 |
| `test_toml` | 26 | 31 |
| `multiprocessing` | 21 | 31 |
| `env` | 9 | 28 |
| `thread_ffi` | 8 | 27 |
| `types` | 5 | 27 |
| `rate_limit` | 14 | 25 |
| `schedule` | 12 | 25 |
| `simd_ffi` | 11 | 25 |
| `turboquant_v2` | 23 | 24 |
| `ini` | 11 | 24 |
| `dataframe` | 9 | 24 |
| `test_validator` | 16 | 23 |
| `strutils` | 8 | 22 |
| `pub_codemod` | 24 | 21 |
| `format` | 15 | 19 |
| `transpile` | 8 | 19 |
| `__init__` | 7 | 19 |
| `http_server` | 5 | 18 |
| `benchmark_micro` | 2 | 16 |
| `pprint` | 10 | 13 |
| `repl` | 6 | 13 |
| `struct_array` | 2 | 13 |
| `time` | 0 | 13 |
| `gzip` | 8 | 12 |
| `tree` | 3 | 12 |
| `warnings` | 12 | 11 |
| `ultra_memory_manager` | 9 | 11 |
| `benchmark_noodledb` | 8 | 11 |
| `datetime` | 2 | 11 |
| `errors` | 0 | 11 |
| `test_null` | 0 | 11 |
| `process_xlsx` | 3 | 10 |
| `argparse` | 23 | 9 |
| `struct` | 18 | 9 |
| `lambdabank` | 4 | 9 |
| `netutils` | 2 | 9 |
| `ssh_stub` | 0 | 9 |
| `test_simple` | 0 | 9 |
| `ai` | 4 | 8 |
| `test_gc_cycles` | 3 | 8 |
| `urllib` | 0 | 8 |
| `runtime` | 8 | 7 |
| `test_ptr_cast` | 1 | 7 |
| `simple_add` | 0 | 7 |
| `copy` | 7 | 6 |
| `tempfile` | 2 | 6 |
| `flip` | 1 | 6 |
| `test_ptr_arith_comprehensive` | 0 | 6 |
| `trace` | 10 | 5 |
| `noodlepkg` | 9 | 5 |
| `reprlib` | 9 | 5 |
| `text` | 6 | 5 |
| `workerpool` | 5 | 5 |
| `sqlite3` | 3 | 5 |
| `ssh` | 2 | 5 |
| `test_thread_simple` | 0 | 5 |
| `threading_runtime` | 0 | 5 |
| `xlsx` | 8 | 4 |
| `compiler_tests` | 5 | 4 |
| `sort` | 2 | 4 |
| `benchmark_fib_iterative` | 1 | 4 |
| `benchmark_memo_fib` | 1 | 4 |
| `benchmark_jit` | 0 | 4 |
| `benchmark_thread` | 0 | 4 |
| `self_compile_test` | 0 | 4 |
| `simple_fib` | 0 | 4 |
| `simple_func` | 0 | 4 |
| `simple_test` | 0 | 4 |
| `test_swap` | 0 | 4 |
| `turboquant` | 17 | 3 |
| `unicodedata` | 17 | 3 |
| `getopt` | 11 | 3 |
| `table` | 7 | 3 |
| `validate` | 6 | 3 |
| `bigint` | 5 | 3 |
| `match` | 5 | 3 |
| `set` | 4 | 3 |
| `curry` | 3 | 3 |
| `either` | 3 | 3 |
| `lens` | 3 | 3 |
| `memo` | 3 | 3 |
| `box` | 2 | 3 |
| `compose` | 2 | 3 |
| `benchmark_matmul` | 1 | 3 |
| `constant` | 1 | 3 |
| `tail` | 1 | 3 |
| `test_lexer_subset2` | 1 | 3 |
| `benchmark_array` | 0 | 3 |
| `benchmark_ecosystem` | 0 | 3 |
| `benchmark_fib` | 0 | 3 |
| `benchmark_fib_iter` | 0 | 3 |
| `benchmark_gpu` | 0 | 3 |
| `benchmark_loop` | 0 | 3 |
| `benchmark_multithread` | 0 | 3 |
| `benchmark_nested` | 0 | 3 |
| `benchmark_primes` | 0 | 3 |
| `benchmark_sort` | 0 | 3 |
| `benchmark_string` | 0 | 3 |
| `benchmark_vecdot` | 0 | 3 |
| `parser_simple` | 0 | 3 |
| `rotate` | 0 | 3 |
| `simple_loop` | 0 | 3 |
| `simple_pointer` | 0 | 3 |
| `simple_struct` | 0 | 3 |
| `swap` | 0 | 3 |
| `test_addr` | 0 | 3 |
| `test_cast` | 0 | 3 |
| `test_deref` | 0 | 3 |
| `test_deref_simple` | 0 | 3 |
| `test_lexer_subset` | 0 | 3 |
| `test_nested_if_continue` | 0 | 3 |
| `test_ptr_arith` | 0 | 3 |
| `test_ptr_arith2` | 0 | 3 |
| `test_ptr_arith_sub` | 0 | 3 |
| `test_ptr_arith_valid` | 0 | 3 |
| `test_ptr_simple` | 0 | 3 |
| `test_while_continue` | 0 | 3 |
| `future` | 25 | 2 |
| `semaphore` | 23 | 2 |
| `concurrent` | 21 | 2 |
| `locale` | 19 | 2 |
| `itertools` | 15 | 2 |
| `signal` | 9 | 2 |
| `platform` | 7 | 2 |
| `math_ext` | 6 | 2 |
| `sys` | 6 | 2 |
| `operator` | 5 | 2 |
| `find` | 3 | 2 |
| `freq` | 3 | 2 |
| `func` | 3 | 2 |
| `groupby` | 3 | 2 |
| `isstring` | 3 | 2 |
| `partition` | 3 | 2 |
| `requests` | 3 | 2 |
| `unique` | 3 | 2 |
| `accumulate` | 2 | 2 |
| `chain` | 2 | 2 |
| `drop` | 2 | 2 |
| `fill` | 2 | 2 |
| `flatten` | 2 | 2 |
| `head` | 2 | 2 |
| `interleave` | 2 | 2 |
| `isempty` | 2 | 2 |
| `isnil` | 2 | 2 |
| `iterate` | 2 | 2 |
| `mode` | 2 | 2 |
| `negate` | 2 | 2 |
| `openpyxl` | 2 | 2 |
| `range` | 2 | 2 |
| `re` | 2 | 2 |
| `shuffle` | 2 | 2 |
| `slice` | 2 | 2 |
| `splitat` | 2 | 2 |
| `take` | 2 | 2 |
| `zip` | 2 | 2 |
| `indexby` | 1 | 2 |
| `last` | 1 | 2 |
| `reverse` | 1 | 2 |
| `sliding` | 1 | 2 |
| `step` | 1 | 2 |
| `unzip` | 1 | 2 |
| `matmul` | 0 | 2 |

## Ondersteunende host-modules (src/noodle_lang)

Python-hulpmodules naast de compiler-kern (nc_to_c, nc_to_nir, parser_new, gc, ffi, mlir-generator zijn elders gedocumenteerd):

| module | KB | functie (uit de docstring) |
|---|---|---|
| `__main__` | 0 | Noodle Lang - Entry point for python -m noodle_lang |
| `cli_main` | 2 |
| `cli/run` | 0 | CLI-runner (nood-starter) | Noodle Lang CLI - Command line interface for the Noodle programming language |
| `compiler` | 55 | NoodleCore Compiler - Complete Pipeline |
| `config` | 22 | Configuration Module for NoodleLang |
| `crypto` | 5 | NoodleCore Crypto Module Wrapper |
| `datetime` | 3 | NoodleCore DateTime Module Wrapper |
| `errors` | 37 | Noodle Lang::Errors - errors.py |
| `ffi` | 58 | Noodle Lang::FFI - Foreign Function Interface |
| `gc` | 43 | Noodle Lang Garbage Collector - gc.py |
| `http` | 4 | NoodleCore HTTP Module Wrapper |
| `json` | 2 | NoodleCore JSON Module Wrapper |
| `lexer` | 40 | Copyright Â© 2025 Michael van Erp. All rights reserved. |
| `noodlepkg` | 55 | NoodlePkg - Noodle Package Manager |
| `parser_new` | 173 |  |
| `path` | 4 | NoodleCore Path Module Wrapper |
| `redis` | 22 | Noodle Lang Redis Client - Pure Python Implementation |
| `schedule` | 21 | Noodle Schedule Module - Job Scheduling System |
| `sql` | 19 | NoodleLang SQL Module - Database connectivity for NoodleLang |
| `string` | 13 | Noodle Lang::String Methods - string.py |
| `type_inference` | 52 | Noodle Lang::Type Inference - type_inference.py |
| `type_registry` | 20 | Noodle Lang::Type Registry - type_registry.py |
| `type_system` | 12 | Noodle Lang::Type System Integration - type_system.py |
| `typecheck` | 39 | Noodle Lang::Type Checker - typecheck.py |
| `websocket` | 11 | WebSocket Client Implementation for NoodleLang |

## C-runtime-onderdelen (src/stdlib_nc/*.c)

C-bronnen die samen met de stdlib naar native compileren (snelle paden voor NoodleDB: columnar store, GPU, fast-stubs):

| bestand | KB |
|---|---|
| `main_gep_test.c` | 1 |
| `main_nc_http.c` | 1 |
| `min2_test.c` | 2 |
| `min_test.c` | 2 |
| `nc_http_runtime.c` | 3 |
| `nc_json.c` | 25 |
| `nc_json.h` | 1 |
| `nc_nbf.c` | 16 |
| `nc_nbf.h` | 4 |
| `ndb_columnar.c` | 73 |
| `ndb_fast_stubs.c` | 666 |
| `ndb_gpu.c` | 45 |
| `ndb_noo658_stubs.c` | 62 |
| `ndb_parallel.c` | 26 |
| `ndb_security.c` | 5 |
| `ndb_security_linux.c` | 16 |
| `ndb_vectorized.c` | 12 |
| `noodledb_jit.c` | 53 |
| `simple_add_gen.c` | 6 |
| `simple_fib_gen.c` | 6 |
| `simple_func_gen.c` | 6 |
| `simple_loop_gen.c` | 6 |
| `test_nbf_persist.c` | 15 |
| `test_nc_json.c` | 7 |
| `test_nc_nbf.c` | 12 |
| `test_nc_nbf2.c` | 7 |

## JIT-subpackage (src/stdlib_nc/jit/)

De adaptieve JIT-laag (besluit 30nov: JIT adaptief aan gebruik): tiering, inline-caches, guards,
speculator, deoptimizer, bailout, PGO-hooks en loop-unrolling als NC-modules.

| module | KB |
|---|---|
| `jit/aot` | 6 |
| `jit/bailout` | 0 |
| `jit/cache` | 7 |
| `jit/codegen` | 1 |
| `jit/compiler` | 9 |
| `jit/deoptimizer` | 1 |
| `jit/escape` | 0 |
| `jit/exceptions` | 6 |
| `jit/guards` | 5 |
| `jit/hooks` | 0 |
| `jit/inline_cache` | 28 |
| `jit/inlining` | 5 |
| `jit/interpreter` | 0 |
| `jit/jit_bridge` | 24 |
| `jit/linker` | 4 |
| `jit/loop_unroller` | 19 |
| `jit/method` | 0 |
| `jit/metrics` | 4 |
| `jit/optimizer` | 14 |
| `jit/patching` | 5 |
| `jit/profiling_hooks` | 12 |
| `jit/register_allocator` | 0 |
| `jit/relocator` | 4 |
| `jit/speculator` | 24 |
| `jit/tiered` | 3 |
| `jit/type_inference` | 32 |
| `jit/vectorizer` | 0 |

## NIR-passes (src/noodlecore/nir/)

Optimalisatie- en analyse-passes op de NIR (backend-onafhankelijk):

| module | KB |
|---|---|
| `nir/adapter` | 9 |
| `nir/ast` | 40 |
| `nir/ast_adapter` | 14 |
| `nir/backend_selector` | 5 |
| `nir/cli` | 137 |
| `nir/converter` | 20 |
| `nir/generator` | 10 |
| `nir/inlining_pass` | 11 |
| `nir/interpreter` | 36 |
| `nir/lexer` | 9 |
| `nir/llvm_debug` | 7 |
| `nir/jit/prototype` | 20 | JIT-prototype (tier-2) |
| `nir/jit/prototype_test` | 8 | tests voor het JIT-prototype |
| `nir/llvm_generator` | 290 |
| `nir/loop_detector` | 8 |
| `nir/mlir_generator` | 45 |
| `nir/nc_to_c` | 400 |
| `nir/nc_to_nir` | 390 |
| `nir/nir_to_llvm` | 21 |
| `nir/optimizer` | 26 |
| `nir/parser` | 32 |
| `nir/pgo` | 10 |
| `nir/runtime` | 28 |
| `nir/test_generator` | 5 |
| `nir/tokens` | 6 |
| `nir/types` | 15 |
| `nir/validator` | 41 |
