// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_bench4.nc — Isoleer ndb_execute vs ndb_execute_ast overhead
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"
use "noodledb_sql_api.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

extern fn ndb_bench_now() -> int64
extern fn ndb_bench_print(tag: *int8, ms: int64) -> void

// Access internals directly
extern fn ndb_cache_lookup(sql: *int8, sql_len: int64) -> int64
extern fn ndb_cache_store(sql: *int8, sql_len: int64, ast_ptr: int64) -> int64

fn _noodle_main() -> int64 {
    let db_conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(db_conn)
    let db_ptr: *SqlDatabase = ndb_api_get_db(db_conn)

    // Setup
    ndb_api_execute_simple(cur, "CREATE TABLE t2 (id INTEGER PRIMARY KEY, v INTEGER)", 49)
    let ins_sql: *int8 = "INSERT INTO t2 VALUES (?, ?)"
    let ins_ast: *AstNode = ndb_api_prepare(cur, ins_sql, 34)
    let i: int64 = 0
    while i < 10000 {
        let params: *int64 = noodle_alloc(2 * 8)
        params[0] = i
        params[1] = i * 10
        ndb_api_execute_prepared(cur, ins_ast, params, 2)
        noodle_free(params)
        i = i + 1
    }
    ndb_bench_print("Setup done", 0)

    // Parse once, save AST
    let err: *int64 = noodle_alloc(8)
    err[0] = 0
    let sel_ast: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = 5000", 36, err)
    noodle_free(err)

    // Test 1: 1000x ndb_execute_ast direct (geen parse, geen cache, geen cursor overhead)
    let t0: int64 = ndb_bench_now()
    let j: int64 = 0
    while j < 1000 {
        let rs: *ResultSet = ndb_execute_ast(db_ptr, sel_ast, null_ptr(), 0)
        j = j + 1
    }
    let t1: int64 = ndb_bench_now()
    ndb_bench_print("execute_ast direct x1000", (t1 - t0) / 1000000)

    // Test 2: 1000x ndb_execute (met scalar check + cache lookup +mogelijke parse-cache miss)
    let t2: int64 = ndb_bench_now()
    let k: int64 = 0
    let sql2: *int8 = "SELECT id, v FROM t2 WHERE id = 5000"
    while k < 1000 {
        let rs: *ResultSet = ndb_execute(db_ptr, sql2, 36, null_ptr(), 0)
        k = k + 1
    }
    let t3: int64 = ndb_bench_now()
    ndb_bench_print("execute (full chain) x1000", (t3 - t2) / 1000000)

    // Test 3: 1000x cache_lookup alleen
    let t4: int64 = ndb_bench_now()
    let m: int64 = 0
    while m < 1000 {
        let hit: int64 = ndb_cache_lookup(sql2, 36)
        m = m + 1
    }
    let t5: int64 = ndb_bench_now()
    ndb_bench_print("cache_lookup only x1000", (t5 - t4) / 1000000)

    // Test 4: 1000x ndb_try_scalar_select alleen
    extern fn ndb_try_scalar_select(sql: *int8, sql_len: int64) -> int64
    let t6: int64 = ndb_bench_now()
    let n: int64 = 0
    while n < 1000 {
        let hit: int64 = ndb_try_scalar_select(sql2, 36)
        n = n + 1
    }
    let t7: int64 = ndb_bench_now()
    ndb_bench_print("scalar_select only x1000", (t7 - t6) / 1000000)

    return 0
}
