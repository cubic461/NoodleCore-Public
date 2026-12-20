# Standaardbibliotheek

NC wordt geleverd met **279 stdlib-modules** in `src/stdlib_nc/` 
(ls-telling 279/279 + CI-compile-suite, 20 Dec 2026; elke module compileert via de `compile-suite`-CI-job).

## Modules

###  (1)

| Module | Module |
|---|---|
| `__init__` | `` |

### alloc (1)

| Module | Module |
|---|---|
| `alloc_bench` | `` |

### async (2)

| Module | Module |
|---|---|
| `async_await` | `async_runtime` |

### benchmark (22)

| Module | Module |
|---|---|
| `benchmark_arith` | `benchmark_memo_fib` |
| `benchmark_array` | `benchmark_micro` |
| `benchmark_ecosystem` | `benchmark_multithread` |
| `benchmark_fib` | `benchmark_nested` |
| `benchmark_fib_iter` | `benchmark_noodledb` |
| `benchmark_fib_iterative` | `benchmark_primes` |
| `benchmark_full` | `benchmark_sort` |
| `benchmark_gpu` | `benchmark_string` |
| `benchmark_jit` | `benchmark_thread` |
| `benchmark_loop` | `benchmark_ultramemory` |
| `benchmark_matmul` | `benchmark_vecdot` |

### bytecode (1)

| Module | Module |
|---|---|
| `bytecode_e2e_test` | `` |

### compiler (1)

| Module | Module |
|---|---|
| `compiler_tests` | `` |

### gep (1)

| Module | Module |
|---|---|
| `gep_test` | `` |

### http (1)

| Module | Module |
|---|---|
| `http_server` | `` |

### jit (1)

| Module | Module |
|---|---|
| `jit_compiler` | `` |

### llvm (1)

| Module | Module |
|---|---|
| `llvm_generator` | `` |

### math (1)

| Module | Module |
|---|---|
| `math_ext` | `` |

### nc (1)

| Module | Module |
|---|---|
| `nc_to_nir` | `` |

### nir (1)

| Module | Module |
|---|---|
| `nir_converter` | `` |

### noodledb (42)

| Module | Module |
|---|---|
| `noodledb_adaptive` | `noodledb_query_builder` |
| `noodledb_autoix` | `noodledb_raft` |
| `noodledb_bench` | `noodledb_raft_net` |
| `noodledb_bench2` | `noodledb_repl_net` |
| `noodledb_bench3` | `noodledb_replication` |
| `noodledb_bench4` | `noodledb_security` |
| `noodledb_bench5` | `noodledb_sharding` |
| `noodledb_bench6` | `noodledb_simple` |
| `noodledb_bench7` | `noodledb_sql` |
| `noodledb_cdc` | `noodledb_sql_api` |
| `noodledb_compression` | `noodledb_sql_executor` |
| `noodledb_compression_t2` | `noodledb_sql_parser` |
| `noodledb_diag_noo811` | `noodledb_sql_perf` |
| `noodledb_fts` | `noodledb_sql_persist` |
| `noodledb_graph` | `noodledb_sql_txn` |
| `noodledb_hnsw` | `noodledb_sql_wal` |
| `noodledb_hybrid` | `noodledb_sysstate` |
| `noodledb_jit` | `noodledb_sysstate2` |
| `noodledb_ledger` | `noodledb_test` |
| `noodledb_packed_store` | `noodledb_v2store` |
| `noodledb_policy` | `noodledb_wal_runner` |

### overig (156)

| Module | Module |
|---|---|
| `accumulate` | `netutils` |
| `ai` | `noodledb` |
| `argparse` | `noodlepkg` |
| `args` | `openpyxl` |
| `array` | `operator` |
| `base64` | `optimizer` |
| `bcrypt` | `parallel` |
| `bigint` | `parser` |
| `box` | `partition` |
| `cache` | `path` |
| `chain` | `pathlib` |
| `channel` | `pickle` |
| `collections` | `platform` |
| `compiler` | `pprint` |
| `compose` | `queue` |
| `concurrent` | `random` |
| `constant` | `range` |
| `contextlib` | `re` |
| `copy` | `regex` |
| `crypto` | `repl` |
| `csv` | `reprlib` |
| `curry` | `requests` |
| `dataframe` | `reverse` |
| `datetime` | `rotate` |
| `drop` | `runtime` |
| `either` | `schedule` |
| `email` | `seccure` |
| `env` | `secrets` |
| `errors` | `semaphore` |
| `ffi` | `set` |
| `fib` | `shuffle` |
| `file` | `signal` |
| `fill` | `simd` |
| `find` | `slice` |
| `flatten` | `sliding` |
| `flip` | `socket` |
| `format` | `sort` |
| `freq` | `splitat` |
| `func` | `sqlite3` |
| `future` | `ssh` |
| `gc` | `ssl` |
| `getopt` | `stack` |
| `groupby` | `step` |
| `gui` | `string` |
| `gzip` | `struct` |
| `hashlib` | `strutils` |
| `head` | `subprocess` |
| `hmac` | `swap` |
| `http` | `sys` |
| `indexby` | `table` |
| `ini` | `tail` |
| `interleave` | `take` |
| `interpreter` | `tempfile` |
| `io` | `tensor` |
| `isempty` | `text` |
| `isnil` | `thread` |
| `isstring` | `throttle` |
| `iterate` | `time` |
| `itertools` | `toml` |
| `json` | `trace` |
| `lambdabank` | `transpile` |
| `last` | `tree` |
| `lens` | `turboquant` |
| `lexer` | `typecheck` |
| `locale` | `types` |
| `log` | `unicodedata` |
| `macros` | `unique` |
| `match` | `unzip` |
| `math` | `urllib` |
| `matmul` | `uuid` |
| `memo` | `validate` |
| `memoization` | `validator` |
| `memory` | `vm` |
| `mode` | `warnings` |
| `multiprocessing` | `workerpool` |
| `mysql2ndb` | `xlsx` |
| `negate` | `yaml` |
| `net` | `zip` |

### parser (1)

| Module | Module |
|---|---|
| `parser_simple` | `` |

### process (1)

| Module | Module |
|---|---|
| `process_xlsx` | `` |

### pub (1)

| Module | Module |
|---|---|
| `pub_codemod` | `` |

### queue (1)

| Module | Module |
|---|---|
| `queue_module` | `` |

### rate (1)

| Module | Module |
|---|---|
| `rate_limit` | `` |

### self (1)

| Module | Module |
|---|---|
| `self_compile_test` | `` |

### simd (1)

| Module | Module |
|---|---|
| `simd_ffi` | `` |

### simple (7)

| Module | Module |
|---|---|
| `simple_add` | `simple_pointer` |
| `simple_fib` | `simple_struct` |
| `simple_func` | `simple_test` |
| `simple_loop` | `` |

### ssh (1)

| Module | Module |
|---|---|
| `ssh_stub` | `` |

### struct (1)

| Module | Module |
|---|---|
| `struct_array` | `` |

### test (22)

| Module | Module |
|---|---|
| `test_addr` | `test_ptr_arith_comprehensive` |
| `test_cast` | `test_ptr_arith_sub` |
| `test_deref` | `test_ptr_arith_valid` |
| `test_deref_simple` | `test_ptr_cast` |
| `test_gc_cycles` | `test_ptr_simple` |
| `test_lexer_subset` | `test_simple` |
| `test_lexer_subset2` | `test_swap` |
| `test_nested_if_continue` | `test_thread_simple` |
| `test_null` | `test_toml` |
| `test_ptr_arith` | `test_validator` |
| `test_ptr_arith2` | `test_while_continue` |

### thread (1)

| Module | Module |
|---|---|
| `thread_ffi` | `` |

### threading (2)

| Module | Module |
|---|---|
| `threading_module` | `threading_runtime` |

### turboquant (1)

| Module | Module |
|---|---|
| `turboquant_v2` | `` |

### type (1)

| Module | Module |
|---|---|
| `type_inference` | `` |

### ultra (2)

| Module | Module |
|---|---|
| `ultra_memory` | `ultra_memory_manager` |

### vm (1)

| Module | Module |
|---|---|
| `vm_tests` | `` |
