// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_bench.nc -- NDB vs SQLite benchmark, written in NC
// Tests NDB performance at native C speed — no Python/ctypes overhead.
// Copyright (c) 2026 Michael van Erp. All rights reserved.

use "noodledb.nc"
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"
use "noodledb_sql_api.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

// ========================================
// Timing — C extern (clock_gettime)
// ========================================
extern fn ndb_bench_now() -> int64   // returns nanoseconds
extern fn ndb_bench_print(tag: *int8, ms: int64) -> void
extern fn ndb_bench_print_int(tag: *int8, val: int64) -> void

// ========================================
// BENCHMARK: INSERT single x1000
// ========================================
let SQL_TYPE_FLOAT8: int64 = 3

let SQL_TYPE_VARCHAR: int64 = 2

let SQL_TYPE_CHAR: int64 = 2

fn bench_insert_single(cur: *NdbCursor) -> int64 {
    let t0: int64 = ndb_bench_now()

    let i: int64 = 0
    while i < 1000 {
        // Build SQL: "INSERT INTO t1 VALUES (i, i*10)"
        let sql: *int8 = ndb_bench_build_insert_sql(i, i * 10)
        let sql_len: int64 = ndb_bench_strlen(sql)
        ndb_api_execute_simple(cur, sql, sql_len)
        i = i + 1
    }

    let t1: int64 = ndb_bench_now()
    return (t1 - t0) / 1000000  // nanoseconds -> milliseconds
}

// ========================================
// BENCHMARK: INSERT prepared batch x10000
// ========================================
fn bench_insert_prepared(cur: *NdbCursor) -> int64 {
    // Prepare once
    let sql: *int8 = "INSERT INTO t2 VALUES (?, ?)"
    let sql_len: int64 = 34
    let ast: *AstNode = ndb_api_prepare(cur, sql, sql_len)

    let t0: int64 = ndb_bench_now()

    let i: int64 = 0
    while i < 10000 {
        let params: *int64 = noodle_alloc(2 * 8)
        params[0] = i
        params[1] = i * 10
        ndb_api_execute_prepared(cur, ast, params, 2)
        noodle_free(params)
        i = i + 1
    }

    let t1: int64 = ndb_bench_now()
    return (t1 - t0) / 1000000
}

// ========================================
// BENCHMARK: SELECT * (full scan) 10K rows
// ========================================
fn bench_select_star(cur: *NdbCursor) -> int64 {
    let t0: int64 = ndb_bench_now()

    let sql: *int8 = "SELECT id, v FROM t2"
    let sql_len: int64 = 20
    ndb_api_execute_simple(cur, sql, sql_len)

    let t1: int64 = ndb_bench_now()
    return (t1 - t0) / 1000000
}

// ========================================
// BENCHMARK: PK lookup x1000 (same query — cache hit)
// ========================================
fn bench_pk_lookup_cached(cur: *NdbCursor) -> int64 {
    let t0: int64 = ndb_bench_now()

    let i: int64 = 0
    while i < 1000 {
        // Same query every time — query cache hits after first
        let sql: *int8 = "SELECT id, v FROM t2 WHERE id = 5000"
        let sql_len: int64 = 34
        ndb_api_execute_simple(cur, sql, sql_len)
        i = i + 1
    }

    let t1: int64 = ndb_bench_now()
    return (t1 - t0) / 1000000
}

// ========================================
// BENCHMARK: PK lookup x1000 (unique queries — cache miss)
// ========================================
fn bench_pk_lookup_unique(cur: *NdbCursor) -> int64 {
    let t0: int64 = ndb_bench_now()

    let i: int64 = 0
    while i < 1000 {
        let sql: *int8 = ndb_bench_build_select_pk(i % 10000)
        let sql_len: int64 = ndb_bench_strlen(sql)
        ndb_api_execute_simple(cur, sql, sql_len)
        i = i + 1
    }

    let t1: int64 = ndb_bench_now()
    return (t1 - t0) / 1000000
}

// ========================================
// BENCHMARK: COUNT(*)
// ========================================
fn bench_count(cur: *NdbCursor) -> int64 {
    let t0: int64 = ndb_bench_now()

    let sql: *int8 = "SELECT COUNT(*) FROM t2"
    let sql_len: int64 = 24
    ndb_api_execute_simple(cur, sql, sql_len)

    let t1: int64 = ndb_bench_now()
    return (t1 - t0) / 1000000
}

// ========================================
// BENCHMARK: SUM(a) GROUP BY
// ========================================
fn bench_groupby(cur: *NdbCursor) -> int64 {
    let t0: int64 = ndb_bench_now()

    let sql: *int8 = "SELECT COUNT(*) FROM t2 GROUP BY id"
    let sql_len: int64 = 32
    ndb_api_execute_simple(cur, sql, sql_len)

    let t1: int64 = ndb_bench_now()
    return (t1 - t0) / 1000000
}

// ========================================
// MAIN (called by C main wrapper)
// ========================================
fn _noodle_main() -> int64 {
    // Connect
    let db_conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(db_conn)

    // Create tables
    ndb_api_execute_simple(cur, "CREATE TABLE t1 (id INTEGER PRIMARY KEY, v INTEGER)", 49)
    ndb_api_execute_simple(cur, "CREATE TABLE t2 (id INTEGER PRIMARY KEY, v INTEGER)", 49)

    // === INSERT single x1000 ===
    let ms_insert: int64 = bench_insert_single(cur)
    ndb_bench_print("INSERT single x1000", ms_insert)

    // === INSERT prepared batch x10000 ===
    let ms_prep: int64 = bench_insert_prepared(cur)
    ndb_bench_print("INSERT prep batch x10K", ms_prep)

    // === SELECT * full scan ===
    let ms_scan: int64 = bench_select_star(cur)
    ndb_bench_print("SELECT * 10K rows", ms_scan)

    // === PK lookup cached (same query x1000) ===
    let ms_pk_cached: int64 = bench_pk_lookup_cached(cur)
    ndb_bench_print("PK lookup cached x1000", ms_pk_cached)

    // === PK lookup unique (1000 diff queries) ===
    let ms_pk_unique: int64 = bench_pk_lookup_unique(cur)
    ndb_bench_print("PK lookup unique x1000", ms_pk_unique)

    // === COUNT(*) ===
    let ms_count: int64 = bench_count(cur)
    ndb_bench_print("COUNT(*)", ms_count)

    // === GROUP BY ===
    let ms_groupby: int64 = bench_groupby(cur)
    ndb_bench_print("GROUP BY", ms_groupby)

    return 0
}
