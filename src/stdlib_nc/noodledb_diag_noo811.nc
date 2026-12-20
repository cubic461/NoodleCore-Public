// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// internal-ref mini-diagnose: ::text-vorm + INSERT-VALUES-pad
extern fn ndb_test_print_str(s: *int8) -> void
extern fn ndb_test_print_int(v: int64) -> void
extern fn ndb_api_connect_memory() -> *NdbConnection
extern fn ndb_api_cursor(conn: *NdbConnection) -> *NdbCursor
extern fn ndb_api_execute_simple(cursor: *NdbCursor, sql: *int8, sql_len: int64) -> *NdbCursor
extern fn ndb_api_is_error(cursor: *NdbCursor) -> int64
extern fn ndb_api_error_msg(conn: *NdbConnection) -> *int8
extern fn ndb_api_error_code(conn: *NdbConnection) -> int64
extern fn ndb_api_fetchall_batch(cursor: *NdbCursor, num_rows_out: *int64, num_cols_out: *int64) -> *int64
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn nc_strlen(s: *int8) -> int64

fn noo811d_dump(cur: *NdbCursor, conn: *NdbConnection, sql: *int8) -> void {
    ndb_test_print_str("Q: ")
    ndb_test_print_str(sql)
    ndb_test_print_str("\n")
    let c2: *NdbCursor = ndb_api_execute_simple(cur, sql, nc_strlen(sql))
    if c2 == null_ptr() as *NdbCursor {
        ndb_test_print_str("  -> faal-cursor, code=")
        ndb_test_print_int(ndb_api_error_code(conn))
        ndb_test_print_str(" msg=")
        ndb_test_print_str(ndb_api_error_msg(conn))
        ndb_test_print_str("\n")
        return
    }
    if ndb_api_is_error(c2) == 1 {
        ndb_test_print_str("  -> is_error, code=")
        ndb_test_print_int(ndb_api_error_code(conn))
        ndb_test_print_str(" msg=")
        ndb_test_print_str(ndb_api_error_msg(conn))
        ndb_test_print_str("\n")
        return
    }
    let nr: int64 = 0
    let nc: int64 = 0
    let b: *int64 = ndb_api_fetchall_batch(c2, &nr, &nc)
    if b == null_ptr() as *int64 {
        ndb_test_print_str("  -> batch null\n")
        return
    }
    ndb_test_print_str("  rows=")
    ndb_test_print_int(nr)
    let i: int64 = 0
    while i < nr {
        let p: int64 = ndb_arr_get(b, i)
        ndb_test_print_str(" row[")
        ndb_test_print_int(i)
        ndb_test_print_str("] ptr=")
        ndb_test_print_int(p)
        if p != 0 {
            ndb_test_print_str(" len=")
            ndb_test_print_int(nc_strlen(p as *int8))
            ndb_test_print_str(" val=")
            ndb_test_print_str(p as *int8)
        }
        ndb_test_print_str("\n")
        i = i + 1
    }
}

fn noo811d_run() -> int64 {
    let conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(conn)

    ndb_test_print_str("--- bare ---\n")
    noo811d_dump(cur, conn, "SELECT gen_random_uuid()")

    ndb_test_print_str("--- ::text vormen ---\n")
    noo811d_dump(cur, conn, "SELECT gen_random_uuid()::text")
    noo811d_dump(cur, conn, "SELECT now()::text")
    noo811d_dump(cur, conn, "SELECT version()::text")
    noo811d_dump(cur, conn, "SELECT 'abc'::text")

    ndb_test_print_str("--- INSERT-paden ---\n")
    noo811d_dump(cur, conn, "CREATE TABLE d811 (id TEXT, n INT)")
    noo811d_dump(cur, conn, "INSERT INTO d811 (id, n) VALUES (gen_random_uuid(), 1)")
    noo811d_dump(cur, conn, "INSERT INTO d811 (id, n) VALUES ('x', 2)")
    noo811d_dump(cur, conn, "SELECT count(*) FROM d811")
    noo811d_dump(cur, conn, "SELECT id FROM d811")
    return 0
}
