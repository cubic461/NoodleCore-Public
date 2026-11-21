// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_bench2.nc — Detailed PK lookup profiling
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"
use "noodledb_sql_api.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

extern fn ndb_bench_now() -> int64
extern fn ndb_bench_print(tag: *int8, ms: int64) -> void
extern fn ndb_bench_strlen(s: *int8) -> int64
extern fn ndb_bench_build_select_pk(id: int64) -> *int8

fn _noodle_main() -> int64 {
    let db_conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(db_conn)

    ndb_api_execute_simple(cur, "CREATE TABLE t2 (id INTEGER PRIMARY KEY, v INTEGER)", 49)

    // Insert 10K rows using prepared batch (fast)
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

    ndb_bench_print("Inserted 10K rows", 0)

    // Test 1: 1000x prepared PK lookup (no parse at all)
    let sel_sql: *int8 = "SELECT id, v FROM t2 WHERE id = ?"
    let sel_ast: *AstNode = ndb_api_prepare(cur, sel_sql, 32)

    let t0: int64 = ndb_bench_now()
    let j: int64 = 0
    while j < 1000 {
        let params: *int64 = noodle_alloc(8)
        params[0] = j % 10000
        ndb_api_execute_prepared(cur, sel_ast, params, 1)
        noodle_free(params)
        j = j + 1
    }
    let t1: int64 = ndb_bench_now()
    ndb_bench_print("Prepared PK lookup x1000", (t1 - t0) / 1000000)

    // Test 2: 1000x simple execute same query (parse cache hit)
    let t2: int64 = ndb_bench_now()
    let k: int64 = 0
    while k < 1000 {
        ndb_api_execute_simple(cur, "SELECT id, v FROM t2 WHERE id = 5000", 36)
        k = k + 1
    }
    let t3: int64 = ndb_bench_now()
    ndb_bench_print("Simple same query x1000", (t3 - t2) / 1000000)

    // Test 3: single PK lookup timing (average over 10)
    let total_ns: int64 = 0
    let m: int64 = 0
    while m < 10 {
        let params: *int64 = noodle_alloc(8)
        params[0] = (m * 1000) % 10000
        let s0: int64 = ndb_bench_now()
        ndb_api_execute_prepared(cur, sel_ast, params, 1)
        let s1: int64 = ndb_bench_now()
        total_ns = total_ns + (s1 - s0)
        noodle_free(params)
        m = m + 1
    }
    ndb_bench_print("Single PK lookup (avg ns)", total_ns / 10)

    return 0
}
