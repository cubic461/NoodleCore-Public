// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_bench5.nc — Index fast path vs normal WHERE
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"
use "noodledb_sql_api.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

extern fn ndb_bench_now() -> int64
extern fn ndb_bench_print(tag: *int8, ms: int64) -> void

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

    // Parse two variants
    let err: *int64 = noodle_alloc(8)

    // Variant A: WHERE id = 5000 (literal — triggers index fast path)
    err[0] = 0
    let ast_literal: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = 5000", 36, err)

    // Variant B: WHERE v = 50000 (non-PK column — normal scan, no index)
    err[0] = 0
    let ast_nonpk: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE v = 50000", 36, err)

    // Variant C: SELECT * (no WHERE — full scan)
    err[0] = 0
    let ast_nowhere: *AstNode = ndb_prepare("SELECT id, v FROM t2", 20, err)

    // Variant D: WHERE id = ? (parameterized PK — index + param eval)
    err[0] = 0
    let ast_param: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = ?", 32, err)

    noodle_free(err)

    // Test A: literal PK lookup (index fast path)
    let t0: int64 = ndb_bench_now()
    let j: int64 = 0
    while j < 1000 {
        let rs: *ResultSet = ndb_execute_ast(db_ptr, ast_literal, null_ptr(), 0)
        j = j + 1
    }
    let t1: int64 = ndb_bench_now()
    ndb_bench_print("A: literal PK idx x1000", (t1 - t0) / 1000000)

    // Test B: non-PK WHERE (full scan)
    let t2: int64 = ndb_bench_now()
    let k: int64 = 0
    while k < 1000 {
        let rs: *ResultSet = ndb_execute_ast(db_ptr, ast_nonpk, null_ptr(), 0)
        k = k + 1
    }
    let t3: int64 = ndb_bench_now()
    ndb_bench_print("B: non-PK scan x1000", (t3 - t2) / 1000000)

    // Test C: no WHERE (full scan)
    let t4: int64 = ndb_bench_now()
    let m: int64 = 0
    while m < 1000 {
        let rs: *ResultSet = ndb_execute_ast(db_ptr, ast_nowhere, null_ptr(), 0)
        m = m + 1
    }
    let t5: int64 = ndb_bench_now()
    ndb_bench_print("C: no WHERE scan x1000", (t5 - t4) / 1000000)

    // Test D: parameterized PK (index + param)
    let params: *int64 = noodle_alloc(8)
    params[0] = 5000
    let t6: int64 = ndb_bench_now()
    let n: int64 = 0
    while n < 1000 {
        let rs: *ResultSet = ndb_execute_ast(db_ptr, ast_param, params, 1)
        // Verify result
        if n == 0 {
            let nrows: int64 = ndb_resultset_num_rows(rs)
            ndb_bench_print("D: result rows", nrows)
        }
        n = n + 1
    }
    let t7: int64 = ndb_bench_now()
    ndb_bench_print("D: param PK idx x1000", (t7 - t6) / 1000000)
    noodle_free(params)

    // Verify test A result too
    let rs_a: *ResultSet = ndb_execute_ast(db_ptr, ast_literal, null_ptr(), 0)
    ndb_bench_print("A: result rows", ndb_resultset_num_rows(rs_a))

    return 0
}
