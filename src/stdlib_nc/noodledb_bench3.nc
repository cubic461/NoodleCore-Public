// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_bench3.nc — Breakdown: waar kost simple execute tijd?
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

    // Setup: create table + 10K rows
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
    ndb_bench_print("Setup: 10K rows", 0)

    // === Breakdown: simple execute ===
    // Test A: 1000x execute_simple met zelfde query (cache hit na 1e)
    let t0: int64 = ndb_bench_now()
    let j: int64 = 0
    while j < 1000 {
        ndb_api_execute_simple(cur, "SELECT id, v FROM t2 WHERE id = 5000", 36)
        j = j + 1
    }
    let t1: int64 = ndb_bench_now()
    ndb_bench_print("simple_execute same x1000", (t1 - t0) / 1000000)

    // Test B: 1000x execute_simple met 10 unieke queries (herhaald 100x)
    let t2: int64 = ndb_bench_now()
    let k: int64 = 0
    while k < 1000 {
        // 10 unieke strings — cache hit na eerste 10
        let sql_buf: *int8 = noodle_alloc(64)
        // Handmatig SQL string bouwen
        let id_val: int64 = k % 10
        let sql: *int8 = "SELECT id, v FROM t2 WHERE id = "
        let slen: int64 = 30
        // Copy base
        let c: int64 = 0
        while c < slen {
            sql_buf[c] = sql[c]
            c = c + 1
        }
        // Append digit
        sql_buf[slen] = 48 + id_val  // ASCII '0' + digit
        let total_len: int64 = slen + 1
        ndb_api_execute_simple(cur, sql_buf, total_len)
        noodle_free(sql_buf)
        k = k + 1
    }
    let t3: int64 = ndb_bench_now()
    ndb_bench_print("simple_execute 10uniq x1000", (t3 - t2) / 1000000)

    // Test C: 1000x execute_prepared (geen parse, geen cache)
    let sel_sql: *int8 = "SELECT id, v FROM t2 WHERE id = ?"
    let sel_ast: *AstNode = ndb_api_prepare(cur, sel_sql, 32)
    let t4: int64 = ndb_bench_now()
    let m: int64 = 0
    while m < 1000 {
        let params: *int64 = noodle_alloc(8)
        params[0] = m % 10000
        ndb_api_execute_prepared(cur, sel_ast, params, 1)
        noodle_free(params)
        m = m + 1
    }
    let t5: int64 = ndb_bench_now()
    ndb_bench_print("prepared_execute x1000", (t5 - t4) / 1000000)

    // Test D: 1000x execute_prepared zONDER noodle_alloc per call
    // (reuse dezelfde params buffer)
    let params2: *int64 = noodle_alloc(8)
    let t6: int64 = ndb_bench_now()
    let n: int64 = 0
    while n < 1000 {
        params2[0] = n % 10000
        ndb_api_execute_prepared(cur, sel_ast, params2, 1)
        n = n + 1
    }
    let t7: int64 = ndb_bench_now()
    ndb_bench_print("prepared reuse buf x1000", (t7 - t6) / 1000000)
    noodle_free(params2)

    // Test E: enkel parse (ndb_prepare) — geen execute
    let t8: int64 = ndb_bench_now()
    let p: int64 = 0
    while p < 1000 {
        let err: *int64 = noodle_alloc(8)
        err[0] = 0
        let dummy: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = 5000", 36, err)
        noodle_free(err)
        p = p + 1
    }
    let t9: int64 = ndb_bench_now()
    ndb_bench_print("parse only x1000", (t9 - t8) / 1000000)

    return 0
}
