// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_bench7.nc — PK lookup op 10K rijen: werkt de index?
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"
use "noodledb_sql_api.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

extern fn ndb_bench_now() -> int64
extern fn ndb_bench_print(tag: *int8, ms: int64) -> void
extern fn ndb_index_exists(table_ptr: int64, col_idx: int64) -> int64

fn _noodle_main() -> int64 {
    let db_conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(db_conn)
    let db_ptr: *SqlDatabase = ndb_api_get_db(db_conn)

    ndb_api_execute_simple(cur, "CREATE TABLE t2 (id INTEGER PRIMARY KEY, v INTEGER)", 49)

    // Insert 10K rows via prepared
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

    // Verify index
    let table: *SqlTable = ndb_find_table(db_ptr, "t2", 2)
    let has_idx: int64 = ndb_index_exists(table as int64, 0)
    ndb_bench_print("index_exists col0", has_idx)

    // Test: WHERE id = 5000 — should return 1 row
    let err: *int64 = noodle_alloc(8)
    err[0] = 0
    let ast_sel: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = 5000", 36, err)
    noodle_free(err)

    let rs: *ResultSet = ndb_execute_ast(db_ptr, ast_sel, null_ptr(), 0)
    let nrows: int64 = ndb_resultset_num_rows(rs)
    ndb_bench_print("WHERE id=5000 rows", nrows)

    // Test: WHERE id = 0 — first row
    let err2: *int64 = noodle_alloc(8)
    err2[0] = 0
    let ast_sel2: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = 0", 34, err2)
    noodle_free(err2)
    let rs2: *ResultSet = ndb_execute_ast(db_ptr, ast_sel2, null_ptr(), 0)
    ndb_bench_print("WHERE id=0 rows", ndb_resultset_num_rows(rs2))

    // Test: WHERE id = 9999 — last row
    let err3: *int64 = noodle_alloc(8)
    err3[0] = 0
    let ast_sel3: *AstNode = ndb_prepare("SELECT id, v FROM t2 WHERE id = 9999", 36, err3)
    noodle_free(err3)
    let rs3: *ResultSet = ndb_execute_ast(db_ptr, ast_sel3, null_ptr(), 0)
    ndb_bench_print("WHERE id=9999 rows", ndb_resultset_num_rows(rs3))

    // Now time 1000 lookups
    let t0: int64 = ndb_bench_now()
    let j: int64 = 0
    while j < 1000 {
        let rs_t: *ResultSet = ndb_execute_ast(db_ptr, ast_sel, null_ptr(), 0)
        j = j + 1
    }
    let t1: int64 = ndb_bench_now()
    ndb_bench_print("PK lookup x1000 (ms)", (t1 - t0) / 1000000)

    return 0
}
