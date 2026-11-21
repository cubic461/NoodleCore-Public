// sqlite3.nc - SQLite3 Database Module for NoodleCore
// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// SQLite3 bindings via C runtime shim (nc_sqlite3_runtime.c).
// NC codegen flattens all types to int64, so we use int64 handles
// for connections and cursors. The C runtime wraps libsqlite3.
//
// API mirrors Python's sqlite3 module:
//   conn = sqlite3_connect(path)
//   cursor = sqlite3_cursor(conn)
//   sqlite3_cursor_execute(cursor, sql)
//   row = sqlite3_cursor_fetchone_text(cursor)
//   sqlite3_cursor_close(cursor)
//   sqlite3_disconnect(conn)

// Result codes
let SQLITE3_OK: int = 0
let SQLITE3_ROW: int = 100
let SQLITE3_DONE: int = 101

// Open a database connection (path is a string/handle)
extern fn sqlite3_connect(path: int64) -> int64

// Close a database connection
extern fn sqlite3_disconnect(conn: int64) -> void

// Execute SQL without results (DDL, DML)
extern fn sqlite3_exec_sql(conn: int64, sql: int64) -> int

// Begin transaction wrapper (commit in autocommit mode)
extern fn sqlite3_commit(conn: int64) -> void

// Create a cursor from a connection
extern fn sqlite3_cursor(conn: int64) -> int64

// Execute SQL on cursor (no params)
extern fn sqlite3_cursor_execute(cursor: int64, sql: int64) -> int

// Execute SQL on cursor with one int param
extern fn sqlite3_cursor_execute_int(cursor: int64, sql: int64, param: int64) -> int

// Execute SQL on cursor with one text param
extern fn sqlite3_cursor_execute_text(cursor: int64, sql: int64, param: int64) -> int

// Fetch one row as pipe-delimited text
extern fn sqlite3_cursor_fetchone_text(cursor: int64) -> int64

// Fetch one row, column 0 as int64
extern fn sqlite3_cursor_fetchone_int(cursor: int64) -> int64

// Fetch all rows, print each, return count
extern fn sqlite3_cursor_fetchall_print(cursor: int64) -> int

// Get last insert rowid
extern fn sqlite3_cursor_get_lastrowid(cursor: int64) -> int64

// Get rowcount from last execute
extern fn sqlite3_cursor_get_rowcount(cursor: int64) -> int

// Close cursor
extern fn sqlite3_cursor_close(cursor: int64) -> void

// Get error message from connection
extern fn sqlite3_get_error(conn: int64) -> int64

// Get SQLite version string
extern fn sqlite3_get_version() -> int64

// ========================================
// EXTENDED API — application compatibility
// ========================================

// Rollback current transaction
extern fn sqlite3_rollback(conn: int64) -> void

// Execute SQL with multiple text params (pipe-delimited: "val1|val2|val3")
extern fn sqlite3_cursor_execute_multi_text(cursor: int64, sql: int64, params: int64) -> int

// Fetch all rows as one string (rows separated by \n, cols by |)
extern fn sqlite3_cursor_fetchall_text(cursor: int64) -> int64

// Fetch all rows, return count only
extern fn sqlite3_cursor_fetchall_count(cursor: int64) -> int

// Get column count from cursor
extern fn sqlite3_cursor_get_col_count(cursor: int64) -> int

// Get column name by index
extern fn sqlite3_cursor_get_col_name(cursor: int64, col_index: int) -> int64

// Get current row column value as text by index
extern fn sqlite3_cursor_get_val_text(cursor: int64, col_index: int) -> int64

// Get current row column value as int by index
extern fn sqlite3_cursor_get_val_int(cursor: int64, col_index: int) -> int64

// Check if cursor has a row (for "if fetchone():")
extern fn sqlite3_cursor_has_row(cursor: int64) -> int

// Check if connection is open
extern fn sqlite3_conn_is_open(conn: int64) -> int
