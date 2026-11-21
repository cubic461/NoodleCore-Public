// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_bench6.nc — Verify index exists on test table
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"
use "noodledb_sql_api.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

extern fn ndb_bench_now() -> int64
extern fn ndb_bench_print(tag: *int8, ms: int64) -> void

// Access index internals
extern fn ndb_index_exists(table_ptr: int64, col_idx: int64) -> int64
extern fn ndb_index_count() -> int64

fn _noodle_main() -> int64 {
    let db_conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(db_conn)
    let db_ptr: *SqlDatabase = ndb_api_get_db(db_conn)

    ndb_api_execute_simple(cur, "CREATE TABLE t2 (id INTEGER PRIMARY KEY, v INTEGER)", 49)

    // Check index right after CREATE TABLE
    let table: *SqlTable = ndb_find_table(db_ptr, "t2", 2)
    let idx_count: int64 = ndb_index_count()
    ndb_bench_print("index_count after CREATE", idx_count)

    let has_idx_col0: int64 = ndb_index_exists(table as int64, 0)
    ndb_bench_print("index_exists col0 (id)", has_idx_col0)

    // Insert a few rows
    let ins_sql: *int8 = "INSERT INTO t2 VALUES (?, ?)"
    let ins_ast: *AstNode = ndb_api_prepare(cur, ins_sql, 34)
    let i: int64 = 0
    while i < 100 {
        let params: *int64 = noodle_alloc(2 * 8)
        params[0] = i
        params[1] = i * 10
        ndb_api_execute_prepared(cur, ins_ast, params, 2)
        noodle_free(params)
        i = i + 1
    }

    let idx_count2: int64 = ndb_index_count()
    ndb_bench_print("index_count after inserts", idx_count2)

    // Now test WHERE id = 50
    let err: *int64 = noodle_alloc(8)
    err[0] = 0
    let ast_sel: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = 50", 34, err)
    noodle_free(err)

    let rs: *ResultSet = ndb_execute_ast(db_ptr, ast_sel, null_ptr(), 0)
    let nrows: int64 = ndb_resultset_num_rows(rs)
    ndb_bench_print("WHERE id=50 result rows", nrows)

    // Also try WHERE v = 500
    let err2: *int64 = noodle_alloc(8)
    err2[0] = 0
    let ast_sel2: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE v = 500", 33, err2)
    noodle_free(err2)

    let rs2: *ResultSet = ndb_execute_ast(db_ptr, ast_sel2, null_ptr(), 0)
    let nrows2: int64 = ndb_resultset_num_rows(rs2)
    ndb_bench_print("WHERE v=500 result rows", nrows2)

    // And SELECT * for reference
    let err3: *int64 = noodle_alloc(8)
    err3[0] = 0
    let ast_all: *AstNode = ndb_prepare("SELECT id, v FROM t2", 20, err3)
    noodle_free(err3)

    let rs3: *ResultSet = ndb_execute_ast(db_ptr, ast_all, null_ptr(), 0)
    let nrows3: int64 = ndb_resultset_num_rows(rs3)
    ndb_bench_print("SELECT * result rows", nrows3)

    return 0
}
