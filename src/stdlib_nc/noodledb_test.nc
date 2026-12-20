// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_test.nc - NDB Regression Test Suite (NC-native)
// Alle tests in NC, geen Python. Regel 2: Tests in .NC niet Python.
// Copyright (c) 2026 Michael van Erp. All rights reserved.

// Test output primitives
extern fn ndb_test_print_str(s: *int8) -> void
extern fn ndb_test_print_int(val: int64) -> void
extern fn ndb_test_print_ln() -> void
extern fn ndb_test_assert(condition: int64, name: *int8) -> int64
// internal-ref: REAL bit conversion for ALTER TYPE assertions
extern fn ndb_i64_to_f64(v: int64) -> int64

// Globals for test tracking
let g_pass: int64 = 0
let g_fail: int64 = 0

// Helper: assert equal (int64)
fn ndb_assert_eq(got: int64, expected: int64, name: *int8) -> void {
    let ok: int64 = 0
    if got == expected { ok = 1 }
    let rc: int64 = ndb_test_assert(ok, name)
    if ok == 1 {
        g_pass = g_pass + 1
    } else {
        g_fail = g_fail + 1
        ndb_test_print_str("    got=")
        ndb_test_print_int(got)
        ndb_test_print_str(" exp=")
        ndb_test_print_int(expected)
        ndb_test_print_ln()
    }
}

// Helper: assert not equal
fn ndb_assert_ne(got: int64, not_expected: int64, name: *int8) -> void {
    let ok: int64 = 0
    if got != not_expected { ok = 1 }
    let rc: int64 = ndb_test_assert(ok, name)
    if ok == 1 {
        g_pass = g_pass + 1
    } else {
        g_fail = g_fail + 1
    }
}

// Helper: create fresh db + cursor
pub fn ndb_test_fresh_cursor() -> *NdbCursor {
    let conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(conn)
    return cur
}

// Helper: execute SQL (uses nc_strlen for correct length)
// NOTE: ndb_api_execute_simple returns the *NdbCursor (pointer!), NOT a
// status code. For error assertions use ndb_es_is_error() instead.
pub fn ndb_es(cur: *NdbCursor, sql: *int8) -> int64 {
    return ndb_api_execute_simple(cur, sql, nc_strlen(sql)) as int64
}

// internal-ref: execute SQL and report whether it errored (1=yes, 0=no).
// Use this for "statement must fail" / "statement must succeed" assertions.
fn ndb_es_is_error(cur: *NdbCursor, sql: *int8) -> int64 {
    ndb_api_execute_simple(cur, sql, nc_strlen(sql))
    return ndb_api_is_error(cur)
}

// Helper: query and get row count
pub fn ndb_q_count(cur: *NdbCursor, sql: *int8) -> int64 {
    ndb_api_execute_simple(cur, sql, nc_strlen(sql))
    let nr: int64 = 0
    let nc: int64 = 0
    let data: *int64 = ndb_api_fetchall_batch(cur, &nr, &nc)
    return nr
}

// Helper: query and get single value (row 0, col 0)
pub fn ndb_q_val(cur: *NdbCursor, sql: *int8) -> int64 {
    ndb_api_execute_simple(cur, sql, nc_strlen(sql))
    let nr: int64 = 0
    let nc: int64 = 0
    let data: *int64 = ndb_api_fetchall_batch(cur, &nr, &nc)
    if nr == 0 { return 0 - 1 }
    return data[0]
}

// Helper: build "INSERT INTO u VALUES (N, N*10)" from int64
fn ndb_build_insert_u(val: int64) -> *int8 {
    // "INSERT INTO u VALUES (" = 22 chars
    let prefix: *int8 = "INSERT INTO u VALUES ("
    let buf: int64 = noodle_alloc(64)
    let pos: int64 = 0
    // Copy prefix (22 chars — internal-ref: was 21, liet '(' vallen; de milde
    // parser slikte "INSERT INTO u VALUES 0, 0)" stil door, de strengere
    // EOF-check van internal-ref wees het af zoals PG dat doet (42601))
    while pos < 22 {
        ndb_byte_set(buf, pos, ndb_byte_get(prefix as int64, pos))
        pos = pos + 1
    }
    // Write val as decimal
    pos = ndb_itoa(buf, pos, val)
    // Write ", "
    ndb_byte_set(buf, pos, 44)   // ,
    pos = pos + 1
    ndb_byte_set(buf, pos, 32)   // space
    pos = pos + 1
    // Write val*10
    pos = ndb_itoa(buf, pos, val * 10)
    // Write ")"
    ndb_byte_set(buf, pos, 41)   // )
    pos = pos + 1
    ndb_byte_set(buf, pos, 0)    // null terminator
    return buf as *int8
}

// Helper: write int64 as decimal at buf[pos], return new pos
fn ndb_itoa(buf: int64, pos: int64, val: int64) -> int64 {
    if val == 0 {
        ndb_byte_set(buf, pos, 48)  // '0'
        return pos + 1
    }
    let negative: int64 = 0
    let v: int64 = val
    if val < 0 {
        negative = 1
        v = 0 - val
    }
    // Extract digits in reverse
    let digits: int64 = noodle_alloc(24)
    let n: int64 = 0
    while v > 0 {
        ndb_byte_set(digits, n, 48 + (v % 10))
        v = v / 10
        n = n + 1
    }
    let p: int64 = pos
    if negative == 1 {
        ndb_byte_set(buf, p, 45)  // '-'
        p = p + 1
    }
    // Write digits forward
    let i: int64 = n - 1
    while i >= 0 {
        ndb_byte_set(buf, p, ndb_byte_get(digits, i))
        p = p + 1
        i = i - 1
    }
    return p
}

// Helper: get string length of NC string
fn ndb_test_strlen(s: int64) -> int64 {
    return nc_strlen(s as *int8)
}

// ============================================================
// TEST: CREATE + INSERT + SELECT
// ============================================================
fn ndb_test_crud() -> void {
    ndb_test_print_str("=== CREATE + INSERT + SELECT ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE users (id INT PRIMARY KEY, name TEXT, age INT)")
    ndb_es(cur, "INSERT INTO users VALUES (1, 'Alice', 30)")
    ndb_es(cur, "INSERT INTO users VALUES (2, 'Bob', 25)")
    ndb_es(cur, "INSERT INTO users VALUES (3, 'Charlie', 35)")
    ndb_es(cur, "INSERT INTO users VALUES (4, 'Dave', 25)")
    ndb_es(cur, "INSERT INTO users VALUES (5, 'Eve', 30)")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM users"), 5, "SELECT * count")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM users WHERE age = 30"), 2, "WHERE age=30")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM users WHERE age >= 30"), 3, "WHERE age>=30")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM users WHERE age = 25 AND name = 'Bob'"), 1, "WHERE AND")
}

// ============================================================
// TEST: ORDER BY + LIMIT + OFFSET
// ============================================================
fn ndb_test_order_limit() -> void {
    ndb_test_print_str("=== ORDER BY + LIMIT + OFFSET ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    // Insert using dynamic builder
    let i: int64 = 0
    while i < 10 {
        let sql: *int8 = ndb_build_insert_u(i)
        let slen: int64 = ndb_test_strlen(sql as int64)
        ndb_es(cur, sql)
        i = i + 1
    }
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u ORDER BY v DESC"), 10, "ORDER BY DESC count")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u LIMIT 5"), 5, "LIMIT 5")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u LIMIT 3 OFFSET 2"), 3, "LIMIT 3 OFFSET 2")
}

// ============================================================
// TEST: DISTINCT
// ============================================================
fn ndb_test_distinct() -> void {
    ndb_test_print_str("=== DISTINCT ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 10)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 20)")
    ndb_es(cur, "INSERT INTO u VALUES (3, 10)")
    ndb_es(cur, "INSERT INTO u VALUES (4, 30)")
    ndb_es(cur, "INSERT INTO u VALUES (5, 20)")
    ndb_assert_eq(ndb_q_count(cur, "SELECT DISTINCT v FROM u"), 3, "DISTINCT v count")
}

// ============================================================
// TEST: AGGREGATES + GROUP BY
// ============================================================
fn ndb_test_aggregates() -> void {
    ndb_test_print_str("=== AGGREGATES + GROUP BY ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 10)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 20)")
    ndb_es(cur, "INSERT INTO u VALUES (3, 10)")
    ndb_es(cur, "INSERT INTO u VALUES (4, 30)")
    ndb_es(cur, "INSERT INTO u VALUES (5, 20)")
    ndb_assert_eq(ndb_q_val(cur, "SELECT COUNT(*) FROM u"), 5, "COUNT(*)")
    ndb_assert_eq(ndb_q_val(cur, "SELECT SUM(v) FROM u"), 90, "SUM(v)")
    ndb_assert_eq(ndb_q_val(cur, "SELECT MAX(v) FROM u"), 30, "MAX(v)")
    ndb_assert_eq(ndb_q_val(cur, "SELECT MIN(v) FROM u"), 10, "MIN(v)")
    ndb_assert_eq(ndb_q_count(cur, "SELECT COUNT(*), v FROM u GROUP BY v"), 3, "GROUP BY v rows")
}

// ============================================================
// TEST: internal-ref — int4/int8 PG-compat type namen (regressie)
// Defect: CREATE TABLE cp (id int4, ...) creëerde TEXT-kolom door
// ontbrekende alias in internal-ref lijst → SUM/AVG/MIN/MAX telden text-
// pointers op (garbage ~1e14) en WHERE id=2 matchte nooit.
// ============================================================
fn ndb_test_pg_type_aliases() -> void {
    ndb_test_print_str("=== internal-ref: PG TYPE ALIASES (int4/int8/smallint/bigint/float8) ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE cp (id int4, naam text)")
    ndb_es(cur, "INSERT INTO cp VALUES (1, 'alpha')")
    ndb_es(cur, "INSERT INTO cp VALUES (2, 'beta')")
    ndb_es(cur, "INSERT INTO cp VALUES (3, 'gamma')")
    // AGG op int4-kolom
    ndb_assert_eq(ndb_q_val(cur, "SELECT COUNT(*) FROM cp"), 3, "int4 COUNT(*)")
    ndb_assert_eq(ndb_q_val(cur, "SELECT SUM(id) FROM cp"), 6, "int4 SUM")
    ndb_assert_eq(ndb_q_val(cur, "SELECT MIN(id) FROM cp"), 1, "int4 MIN")
    ndb_assert_eq(ndb_q_val(cur, "SELECT MAX(id) FROM cp"), 3, "int4 MAX")
    // int4-literal WHERE (SELECT)
    ndb_assert_eq(ndb_q_count(cur, "SELECT id, naam FROM cp WHERE id = 2"), 1, "int4 WHERE SELECT rows")
    ndb_assert_eq(ndb_q_val(cur, "SELECT id FROM cp WHERE id = 2"), 2, "int4 WHERE SELECT val")
    // int4-literal WHERE (UPDATE)
    ndb_es(cur, "UPDATE cp SET naam = 'x' WHERE id = 2")
    ndb_assert_eq(ndb_api_rowcount(cur), 1, "int4 WHERE UPDATE rowcount")
    // int4-literal WHERE (DELETE)
    ndb_es(cur, "DELETE FROM cp WHERE id = 1")
    ndb_assert_eq(ndb_api_rowcount(cur), 1, "int4 WHERE DELETE rowcount")
    ndb_assert_eq(ndb_q_val(cur, "SELECT COUNT(*) FROM cp"), 2, "int4 post-delete COUNT")
    // int8/smallint/bigint/float8 aliases
    ndb_es(cur, "CREATE TABLE t8 (v int8)")
    ndb_es(cur, "INSERT INTO t8 VALUES (10)")
    ndb_es(cur, "INSERT INTO t8 VALUES (20)")
    // internal-ref/internal-ref: sum(int8/bigint-kolom) is PG int8_sum -> numeric
    // 1700: cel = pointer-naar-rendered-tekst (internal-ref-kanaal), dus
    // string-vergelijking i.p.v. q_val (die las heap-bits, ~1e14-garbage).
    ndb_assert_eq(ndb_q_streq(cur, "SELECT SUM(v) FROM t8", "30"), 1, "int8 SUM (numeric-tekst, internal-ref)")
    ndb_assert_eq(ndb_q_val(cur, "SELECT v FROM t8 WHERE v = 20"), 20, "int8 WHERE")
    ndb_es(cur, "CREATE TABLE ts (v smallint)")
    ndb_es(cur, "INSERT INTO ts VALUES (7)")
    ndb_assert_eq(ndb_q_val(cur, "SELECT SUM(v) FROM ts"), 7, "smallint SUM")
    ndb_es(cur, "CREATE TABLE tb (v bigint)")
    ndb_es(cur, "INSERT INTO tb VALUES (100)")
    ndb_es(cur, "INSERT INTO tb VALUES (200)")
    ndb_assert_eq(ndb_q_streq(cur, "SELECT SUM(v) FROM tb", "300"), 1, "bigint SUM (numeric-tekst, internal-ref)")
    // ALTER TABLE ADD COLUMN met int4 alias
    ndb_es(cur, "ALTER TABLE cp ADD COLUMN extra int4")
    ndb_es(cur, "UPDATE cp SET extra = 5 WHERE id = 3")
    ndb_assert_eq(ndb_q_val(cur, "SELECT SUM(extra) FROM cp"), 5, "ALTER int4 SUM")
}


fn ndb_test_update_delete() -> void {
    ndb_test_print_str("=== UPDATE + DELETE ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 0)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 10)")
    ndb_es(cur, "INSERT INTO u VALUES (3, 20)")
    ndb_es(cur, "INSERT INTO u VALUES (4, 30)")
    ndb_es(cur, "INSERT INTO u VALUES (5, 40)")
    ndb_es(cur, "UPDATE u SET v = 999 WHERE id = 3")
    ndb_assert_eq(ndb_q_val(cur, "SELECT v FROM u WHERE id = 3"), 999, "UPDATE")
    ndb_es(cur, "DELETE FROM u WHERE id = 5")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u"), 4, "DELETE")
}

// ============================================================
// TEST: TRANSACTIONS
// ============================================================
fn ndb_test_transactions() -> void {
    ndb_test_print_str("=== TRANSACTIONS ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 100)")
    ndb_es(cur, "BEGIN")
    ndb_es(cur, "INSERT INTO u VALUES (2, 200)")
    ndb_es(cur, "ROLLBACK")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u"), 1, "ROLLBACK")
    ndb_es(cur, "BEGIN")
    ndb_es(cur, "INSERT INTO u VALUES (3, 300)")
    ndb_es(cur, "COMMIT")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u"), 2, "COMMIT")
}

// ============================================================
// TEST: INDEX
// ============================================================
fn ndb_test_index() -> void {
    ndb_test_print_str("=== INDEX ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 10)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 20)")
    ndb_es(cur, "INSERT INTO u VALUES (3, 30)")
    ndb_es(cur, "INSERT INTO u VALUES (4, 40)")
    ndb_es(cur, "INSERT INTO u VALUES (5, 50)")
    ndb_es(cur, "CREATE INDEX idx_v ON u(v)")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u WHERE v = 20"), 1, "CREATE INDEX + query")
}

// ============================================================
// TEST: CASE WHEN
// ============================================================
fn ndb_test_case_when() -> void {
    ndb_test_print_str("=== CASE WHEN ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 50)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 150)")
    ndb_assert_eq(ndb_q_count(cur, "SELECT CASE WHEN v > 100 THEN 1 ELSE 0 END FROM u"), 2, "CASE WHEN rows")
    ndb_assert_eq(ndb_q_val(cur, "SELECT CASE WHEN v > 100 THEN 1 ELSE 0 END FROM u"), 0, "CASE WHEN val[0]")
}

// ============================================================
// TEST: VIEWS (internal-ref)
// ============================================================
fn ndb_test_views() -> void {
    ndb_test_print_str("=== VIEWS ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 10)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 20)")
    ndb_es(cur, "INSERT INTO u VALUES (3, 30)")
    ndb_es(cur, "CREATE VIEW v_high AS SELECT * FROM u WHERE v >= 20")

    // Basic view: filter
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM v_high"), 2, "VIEW rows")

    // View with explicit columns
    ndb_assert_eq(ndb_q_count(cur, "SELECT id FROM v_high"), 2, "VIEW col count")

    // View value check
    ndb_assert_eq(ndb_q_val(cur, "SELECT v FROM v_high ORDER BY v"), 20, "VIEW val[0]")

    // Aggregate on view
    ndb_assert_eq(ndb_q_val(cur, "SELECT SUM(v) FROM v_high"), 50, "VIEW SUM")

    // MAX on view
    ndb_assert_eq(ndb_q_val(cur, "SELECT MAX(v) FROM v_high"), 30, "VIEW MAX")

    // COUNT on view
    ndb_assert_eq(ndb_q_val(cur, "SELECT COUNT(*) FROM v_high"), 2, "VIEW COUNT")

    // WHERE on view (double filter)
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM v_high WHERE v = 30"), 1, "VIEW WHERE filter")

    // ORDER BY on view
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM v_high ORDER BY v DESC"), 2, "VIEW ORDER BY")

    // LIMIT on view
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM v_high LIMIT 1"), 1, "VIEW LIMIT")

    // DROP VIEW
    ndb_es(cur, "DROP VIEW v_high")

    // After drop, querying the view should return 0 rows (table not found)
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM v_high"), 0, "VIEW after DROP")

    // ---- Advanced view tests ----

    // View with GROUP BY
    let cur2: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur2, "CREATE TABLE sales (region INT, amt INT)")
    ndb_es(cur2, "INSERT INTO sales VALUES (1, 100)")
    ndb_es(cur2, "INSERT INTO sales VALUES (1, 200)")
    ndb_es(cur2, "INSERT INTO sales VALUES (2, 50)")
    ndb_es(cur2, "INSERT INTO sales VALUES (2, 150)")
    ndb_es(cur2, "CREATE VIEW v_region AS SELECT region, SUM(amt) FROM sales GROUP BY region")
    ndb_assert_eq(ndb_q_count(cur2, "SELECT * FROM v_region"), 2, "VIEW GROUP BY rows")

    // View on view (nested view)
    ndb_es(cur2, "CREATE VIEW v_region2 AS SELECT * FROM v_region WHERE region = 1")
    ndb_assert_eq(ndb_q_count(cur2, "SELECT * FROM v_region2"), 1, "NESTED VIEW rows")

    // CREATE VIEW IF NOT EXISTS (idempotent)
    let cur3: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur3, "CREATE TABLE t (id INT)")
    ndb_es(cur3, "INSERT INTO t VALUES (1)")
    ndb_es(cur3, "INSERT INTO t VALUES (2)")
    ndb_es(cur3, "CREATE VIEW v_all AS SELECT * FROM t")
    // Creating again should silently succeed (already exists)
    ndb_es(cur3, "CREATE VIEW v_all AS SELECT * FROM t")
    // Still returns correct data
    ndb_assert_eq(ndb_q_count(cur3, "SELECT * FROM v_all"), 2, "VIEW dup data intact")

    // DROP VIEW IF EXISTS (nonexistent, should not error)
    ndb_es(cur3, "DROP VIEW IF EXISTS nonexistent_view")
}

// ============================================================
// TEST: JOIN
// ============================================================
fn ndb_test_join() -> void {
    ndb_test_print_str("=== JOIN ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT, val INT)")
    ndb_es(cur, "CREATE TABLE o (uid INT, amt INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 100)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 200)")
    ndb_es(cur, "INSERT INTO o VALUES (1, 50)")
    ndb_es(cur, "INSERT INTO o VALUES (1, 75)")
    ndb_es(cur, "INSERT INTO o VALUES (2, 100)")
    ndb_assert_eq(ndb_q_count(cur, "SELECT u.val, o.amt FROM u JOIN o ON u.id = o.uid"), 3, "JOIN rows")
    ndb_assert_eq(ndb_q_val(cur, "SELECT o.amt FROM u JOIN o ON u.id = o.uid WHERE u.val = 100"), 50, "JOIN WHERE val[0]")
    ndb_assert_eq(ndb_q_count(cur, "SELECT u.val, SUM(o.amt) FROM u JOIN o ON u.id = o.uid GROUP BY u.val"), 2, "JOIN GROUP BY rows")
}

// ============================================================
// TEST: REAL (float64) multi-type support — internal-ref
// ============================================================
fn ndb_test_real_multitype() -> void {
    ndb_test_print_str("=== REAL FLOAT MULTI-TYPE ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE prod (id INT, price REAL)")
    ndb_es(cur, "INSERT INTO prod VALUES (1, 10.5)")
    ndb_es(cur, "INSERT INTO prod VALUES (2, 20.3)")
    ndb_es(cur, "INSERT INTO prod VALUES (3, 5.25)")
    ndb_es(cur, "INSERT INTO prod VALUES (4, 100.0)")

    // SELECT count
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM prod"), 4, "REAL row count")

    // WHERE on REAL — price > 15.0 should match 20.3 and 100.0
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM prod WHERE price > 15.0"), 2, "WHERE REAL > ")

    // WHERE exact match
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM prod WHERE price = 5.25"), 1, "WHERE REAL = ")

    // SUM on REAL — should return float bits, not int
    // We check it returns non-zero and not the int sum (which would be 10+20+5+100=135)
    let sum_val: int64 = ndb_q_val(cur, "SELECT SUM(price) FROM prod")
    ndb_assert_ne(sum_val, 0, "SUM REAL nonzero")
    ndb_assert_ne(sum_val, 135, "SUM REAL not int sum")

    // COUNT always int
    ndb_assert_eq(ndb_q_val(cur, "SELECT COUNT(*) FROM prod"), 4, "COUNT with REAL table")

    // ORDER BY on REAL
    ndb_assert_eq(ndb_q_count(cur, "SELECT price FROM prod ORDER BY price DESC"), 4, "ORDER BY REAL")

    // UPDATE on REAL
    ndb_es(cur, "UPDATE prod SET price = 50.75 WHERE id = 2")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM prod WHERE price = 50.75"), 1, "UPDATE REAL")

    // DELETE on REAL
    ndb_es(cur, "DELETE FROM prod WHERE id = 4")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM prod"), 3, "DELETE with REAL col")
}

// ============================================================
// TEST: TEXT multi-type support — internal-ref
// ============================================================
fn ndb_test_text_multitype() -> void {
    ndb_test_print_str("=== TEXT MULTI-TYPE ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE usr (id INT, name TEXT)")
    ndb_es(cur, "INSERT INTO usr VALUES (1, 'Alice')")
    ndb_es(cur, "INSERT INTO usr VALUES (2, 'Bob')")
    ndb_es(cur, "INSERT INTO usr VALUES (3, 'Charlie')")

    // Basic count
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr"), 3, "TEXT row count")

    // WHERE string equality
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name = 'Bob'"), 1, "WHERE TEXT =")

    // WHERE string !=
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name != 'Bob'"), 2, "WHERE TEXT !=")

    // WHERE string < (alphabetical)
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name < 'C'"), 2, "WHERE TEXT <")

    // DISTINCT on TEXT
    ndb_es(cur, "INSERT INTO usr VALUES (4, 'Alice')")
    ndb_assert_eq(ndb_q_count(cur, "SELECT DISTINCT name FROM usr"), 3, "DISTINCT TEXT")

    // LIKE -- comprehensive pattern tests
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE 'A%'"), 2, "LIKE prefix A%")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE '%e'"), 3, "LIKE suffix %e")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE '%li%'"), 3, "LIKE contains %li%")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE 'Bob'"), 1, "LIKE exact Bob")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE 'A___e'"), 2, "LIKE underscore A___e")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE 'Cha%'"), 1, "LIKE prefix Cha%")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE '%a%'"), 1, "LIKE contains %a%")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM usr WHERE name LIKE '%zzz%'"), 0, "LIKE no match")

    // ORDER BY TEXT
    ndb_assert_eq(ndb_q_count(cur, "SELECT name FROM usr ORDER BY name"), 4, "ORDER BY TEXT")

    // GROUP BY TEXT
    ndb_assert_eq(ndb_q_count(cur, "SELECT name, COUNT(*) FROM usr GROUP BY name"), 3, "GROUP BY TEXT")
}

// ============================================================
// TEST: Triggers — internal-ref
// ============================================================
fn ndb_test_triggers() -> void {
    ndb_test_print_str("=== TRIGGERS ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()

    // Setup tables
    ndb_es(cur, "CREATE TABLE users (id INT PRIMARY KEY, name TEXT, age INT)")
    ndb_es(cur, "CREATE TABLE audit (id INT PRIMARY KEY, msg TEXT)")

    // --- AFTER INSERT trigger ---
    // When a user is inserted, log to audit table
    ndb_es(cur, "CREATE TRIGGER trg_audit_insert AFTER INSERT ON users BEGIN INSERT INTO audit VALUES (1, 1) END")
    ndb_es(cur, "INSERT INTO users VALUES (1, 'Alice', 30)")

    // Audit table should have 1 row (trigger fired)
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM audit"), 1, "AFTER INSERT trigger fires")

    // --- AFTER UPDATE trigger ---
    // Clear audit, create UPDATE trigger
    ndb_es(cur, "DELETE FROM audit")
    ndb_es(cur, "DROP TRIGGER trg_audit_insert")
    ndb_es(cur, "CREATE TRIGGER trg_audit_update AFTER UPDATE ON users BEGIN INSERT INTO audit VALUES (2, 2) END")
    ndb_es(cur, "UPDATE users SET age = 31 WHERE id = 1")

    // Audit should have 1 row from UPDATE trigger
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM audit"), 1, "AFTER UPDATE trigger fires")

    // --- AFTER DELETE trigger ---
    ndb_es(cur, "DELETE FROM audit")
    ndb_es(cur, "DROP TRIGGER trg_audit_update")
    ndb_es(cur, "CREATE TRIGGER trg_audit_delete AFTER DELETE ON users BEGIN INSERT INTO audit VALUES (3, 3) END")
    ndb_es(cur, "DELETE FROM users WHERE id = 1")

    // Audit should have 1 row from DELETE trigger
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM audit"), 1, "AFTER DELETE trigger fires")

    // --- No trigger when no rows affected ---
    ndb_es(cur, "DELETE FROM audit")
    // Users table is now empty — DELETE with non-matching WHERE should not fire trigger
    ndb_es(cur, "DELETE FROM users WHERE id = 999")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM audit"), 0, "No trigger fire when 0 rows affected")

    // --- Multiple triggers: INSERT into second table ---
    ndb_es(cur, "DROP TRIGGER trg_audit_delete")
    ndb_es(cur, "CREATE TABLE log (id INT, val INT)")
    ndb_es(cur, "INSERT INTO users VALUES (10, 'Bob', 25)")
    // Two triggers on same table+event
    ndb_es(cur, "CREATE TRIGGER trg_log1 AFTER INSERT ON users BEGIN INSERT INTO log VALUES (1, 100) END")
    ndb_es(cur, "CREATE TRIGGER trg_log2 AFTER INSERT ON users BEGIN INSERT INTO log VALUES (2, 200) END")
    // Delete existing row then re-insert to fire triggers
    ndb_es(cur, "DELETE FROM users WHERE id = 10")
    ndb_es(cur, "INSERT INTO users VALUES (10, 'Bob', 25)")

    // Both triggers should have fired (2 rows in log)
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM log"), 2, "Multiple triggers on same event")

    // --- DROP TRIGGER IF EXISTS ---
    // Dropping non-existent trigger with IF EXISTS should not error
    ndb_es(cur, "DROP TRIGGER IF EXISTS nonexistent_trigger")

    // --- Trigger body with multiple statements ---
    ndb_es(cur, "DELETE FROM log")
    ndb_es(cur, "DROP TRIGGER trg_log1")
    ndb_es(cur, "DROP TRIGGER trg_log2")
    ndb_es(cur, "CREATE TRIGGER trg_multi AFTER INSERT ON users BEGIN INSERT INTO log VALUES (1, 1) END")
    ndb_es(cur, "DELETE FROM users WHERE id = 10")
    ndb_es(cur, "INSERT INTO users VALUES (10, 'Bob', 25)")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM log"), 1, "Single-statement trigger body")

    // --- internal-ref: BEFORE triggers ---
    // Clean slate for BEFORE trigger tests
    ndb_es(cur, "DELETE FROM log")
    ndb_es(cur, "DELETE FROM users")
    ndb_es(cur, "DROP TRIGGER trg_multi")
    ndb_es(cur, "DELETE FROM audit")

    // BEFORE INSERT trigger — fires before row is added
    ndb_es(cur, "CREATE TRIGGER trg_before_ins BEFORE INSERT ON users BEGIN INSERT INTO log VALUES (1, 1) END")
    ndb_es(cur, "INSERT INTO users VALUES (10, 'Bob', 25)")
    // log should have 1 row (BEFORE trigger fired)
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM log"), 1, "BEFORE INSERT trigger fires")
    // users should also have 1 row (actual insert succeeded)
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM users"), 1, "Insert succeeds after BEFORE trigger")

    // BEFORE UPDATE trigger
    ndb_es(cur, "DELETE FROM log")
    ndb_es(cur, "DROP TRIGGER trg_before_ins")
    ndb_es(cur, "CREATE TRIGGER trg_before_upd BEFORE UPDATE ON users BEGIN INSERT INTO log VALUES (2, 2) END")
    ndb_es(cur, "UPDATE users SET age = 26 WHERE id = 10")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM log"), 1, "BEFORE UPDATE trigger fires")

    // BEFORE DELETE trigger
    ndb_es(cur, "DELETE FROM log")
    ndb_es(cur, "DROP TRIGGER trg_before_upd")
    ndb_es(cur, "CREATE TRIGGER trg_before_del BEFORE DELETE ON users BEGIN INSERT INTO log VALUES (3, 3) END")
    ndb_es(cur, "DELETE FROM users WHERE id = 10")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM log"), 1, "BEFORE DELETE trigger fires")

    // Verify row actually deleted
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM users"), 0, "Delete succeeds after BEFORE trigger")

    // --- BEFORE + AFTER triggers fire together ---
    ndb_es(cur, "DELETE FROM log")
    ndb_es(cur, "DROP TRIGGER trg_before_del")
    ndb_es(cur, "INSERT INTO users VALUES (20, 'Carol', 40)")
    ndb_es(cur, "CREATE TRIGGER trg_b_ins BEFORE INSERT ON users BEGIN INSERT INTO log VALUES (1, 100) END")
    ndb_es(cur, "CREATE TRIGGER trg_a_ins AFTER INSERT ON users BEGIN INSERT INTO log VALUES (2, 200) END")
    ndb_es(cur, "DELETE FROM users WHERE id = 20")
    ndb_es(cur, "INSERT INTO users VALUES (20, 'Carol', 40)")
    // Both BEFORE and AFTER should fire — 2 rows in log
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM log"), 2, "BEFORE + AFTER INSERT triggers fire together")
}

// ============================================================
// TEST: EXPLAIN + QUERY PLANNER (internal-ref)
// ============================================================
fn ndb_test_explain() -> void {
    ndb_test_print_str("=== EXPLAIN ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()
    ndb_es(cur, "CREATE TABLE u (id INT PRIMARY KEY, v INT, name TEXT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 10, 'Alice')")
    ndb_es(cur, "INSERT INTO u VALUES (2, 20, 'Bob')")
    ndb_es(cur, "INSERT INTO u VALUES (3, 30, 'Charlie')")
    ndb_es(cur, "CREATE INDEX idx_v ON u(v)")

    // EXPLAIN SELECT * FROM u WHERE v = 20 -> should use INDEXLookup
    // internal-ref (JIT-5): 4 rijen (plan, table, cost, jit), 2 cols
    ndb_es(cur, "EXPLAIN SELECT * FROM u WHERE v = 20")
    let nr: int64 = 0
    let nc2: int64 = 0
    let data: *int64 = ndb_api_fetchall_batch(cur, &nr, &nc2)
    ndb_assert_eq(nr, 4, "EXPLAIN INDEXLookup rows")
    ndb_assert_eq(nc2, 2, "EXPLAIN INDEXLookup cols")

    // EXPLAIN SELECT * FROM u WHERE id = 2 -> PKLookup
    ndb_es(cur, "EXPLAIN SELECT * FROM u WHERE id = 2")
    let data2: *int64 = ndb_api_fetchall_batch(cur, &nr, &nc2)
    ndb_assert_eq(nr, 4, "EXPLAIN PKLookup rows")

    // EXPLAIN SELECT * FROM u WHERE v > 10 -> INDEXRange
    ndb_es(cur, "EXPLAIN SELECT * FROM u WHERE v > 10")
    let data3: *int64 = ndb_api_fetchall_batch(cur, &nr, &nc2)
    ndb_assert_eq(nr, 4, "EXPLAIN INDEXRange rows")

    // EXPLAIN SELECT * FROM u -> TABLE SCAN (no WHERE)
    ndb_es(cur, "EXPLAIN SELECT * FROM u")
    let data4: *int64 = ndb_api_fetchall_batch(cur, &nr, &nc2)
    ndb_assert_eq(nr, 4, "EXPLAIN SCAN rows")

    // EXPLAIN SELECT * FROM u WHERE name = 'Bob' -> TABLE SCAN (no index on name)
    ndb_es(cur, "EXPLAIN SELECT * FROM u WHERE name = 'Bob'")
    let data5: *int64 = ndb_api_fetchall_batch(cur, &nr, &nc2)
    ndb_assert_eq(nr, 4, "EXPLAIN no-index SCAN rows")

    // Verify actual queries still work correctly after EXPLAIN
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u WHERE v = 20"), 1, "query after EXPLAIN")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM u"), 3, "count after EXPLAIN")
}

// ============================================================
// TEST: NC NATIVE QUERY API (internal-ref)
// ============================================================
fn ndb_test_query_builder() -> void {
    ndb_test_print_str("=== QUERY BUILDER ===")
    ndb_test_print_ln()
    // Create one connection, use it for both SQL execution and query builder
    let conn: *NdbConnection = ndb_api_connect_memory()
    let cur: *NdbCursor = ndb_api_cursor(conn)
    ndb_es(cur, "CREATE TABLE u (id INT PRIMARY KEY, v INT)")
    ndb_es(cur, "INSERT INTO u VALUES (1, 100)")
    ndb_es(cur, "INSERT INTO u VALUES (2, 200)")
    ndb_es(cur, "INSERT INTO u VALUES (3, 300)")
    ndb_es(cur, "CREATE INDEX idx_v ON u(v)")

    // Get the database handle from the SAME connection (raw int64 for query builder)
    let db: int64 = ndb_api_get_db_raw(conn)

    // ndb_count_all: SELECT * FROM u -> 3
    ndb_assert_eq(ndb_count_all(db, "u"), 3, "QB count_all")

    // ndb_count_eq: SELECT * FROM u WHERE v = 200 -> 1
    ndb_assert_eq(ndb_count_eq(db, "u", "v", 200), 1, "QB count_eq")

    // ndb_lookup: SELECT * FROM u WHERE id = 2 -> first col = 2
    ndb_assert_eq(ndb_lookup(db, "u", "id", 2), 2, "QB lookup by PK")

    // Builder chain: query(u).where_gt(v, 150).count()
    let q1: *NdbQuery = ndb_query(db, "u")
    ndb_query_where_gt(q1, "v", 150)
    ndb_assert_eq(ndb_query_count(q1), 2, "QB where_gt count")

    // Builder: query(u).where_lt(v, 200).count()
    let q2: *NdbQuery = ndb_query(db, "u")
    ndb_query_where_lt(q2, "v", 200)
    ndb_assert_eq(ndb_query_count(q2), 1, "QB where_lt count")

    // Builder: query(u).where_ge(v, 200).count()
    let q3: *NdbQuery = ndb_query(db, "u")
    ndb_query_where_ge(q3, "v", 200)
    ndb_assert_eq(ndb_query_count(q3), 2, "QB where_ge count")

    // Builder: query(u).where_le(v, 200).count()
    let q4: *NdbQuery = ndb_query(db, "u")
    ndb_query_where_le(q4, "v", 200)
    ndb_assert_eq(ndb_query_count(q4), 2, "QB where_le count")

    // Builder: query(u).where_ne(v, 200).count()
    let q5: *NdbQuery = ndb_query(db, "u")
    ndb_query_where_ne(q5, "v", 200)
    ndb_assert_eq(ndb_query_count(q5), 2, "QB where_ne count")

    // Builder: query(u).where_eq(id, 3).first() -> should be 3
    let q6: *NdbQuery = ndb_query(db, "u")
    ndb_query_where_eq(q6, "id", 3)
    ndb_assert_eq(ndb_query_first(q6), 3, "QB first value")

    // Builder with no WHERE: query(u).count()
    let q7: *NdbQuery = ndb_query(db, "u")
    ndb_assert_eq(ndb_query_count(q7), 3, "QB no-where count")

    // Builder with ORDER BY + LIMIT: query(u).order_desc(v).limit(1).first()
    // Should return the row with highest v (v=300, id=3)
    let q8: *NdbQuery = ndb_query(db, "u")
    ndb_query_order_desc(q8, "v")
    ndb_query_limit(q8, 1)
    ndb_assert_eq(ndb_query_first(q8), 3, "QB order_desc+limit first")

    // Builder with ORDER BY ASC + LIMIT: query(u).order(v).limit(1).first()
    // Should return the row with lowest v (v=100, id=1)
    let q9: *NdbQuery = ndb_query(db, "u")
    ndb_query_order(q9, "v")
    ndb_query_limit(q9, 1)
    ndb_assert_eq(ndb_query_first(q9), 1, "QB order_asc+limit first")

    // Builder with WHERE + ORDER BY + LIMIT combined
    // query(u).where_gt(v, 100).order(v).limit(1).first() -> id=2 (v=200)
    let q10: *NdbQuery = ndb_query(db, "u")
    ndb_query_where_gt(q10, "v", 100)
    ndb_query_order(q10, "v")
    ndb_query_limit(q10, 1)
    ndb_assert_eq(ndb_query_first(q10), 2, "QB where+order+limit")

    // Builder with LIMIT only: query(u).limit(2).count() -> 2
    let q11: *NdbQuery = ndb_query(db, "u")
    ndb_query_limit(q11, 2)
    ndb_assert_eq(ndb_query_count(q11), 2, "QB limit count")
}

// ============================================================
// TEST: SCHEMA EVOLUTION (internal-ref)
// ============================================================
// Helper: query and compare TEXT result (row 0, col 0) with expected literal
fn ndb_q_streq(cur: *NdbCursor, sql: *int8, expected: *int8) -> int64 {
    ndb_api_execute_simple(cur, sql, nc_strlen(sql))
    let nr: int64 = 0
    let ncol: int64 = 0
    let data: *int64 = ndb_api_fetchall_batch(cur, &nr, &ncol)
    if nr == 0 { return 0 }
    let got: *int8 = data[0] as *int8
    if got == null_ptr() as *int8 { return 0 }
    let elen: int64 = nc_strlen(expected)
    let glen: int64 = nc_strlen(got as int64)
    if elen != glen { return 0 }
    let i: int64 = 0
    while i < elen {
        if ndb_byte_get(got, i) != ndb_byte_get(expected, i) { return 0 }
        i = i + 1
    }
    return 1
}

fn ndb_test_schema_evolution() -> void {
    ndb_test_print_str("=== SCHEMA EVOLUTION (internal-ref) ===")
    ndb_test_print_ln()
    let cur: *NdbCursor = ndb_test_fresh_cursor()

    // --- ADD COLUMN ... DEFAULT (int) ---
    ndb_es(cur, "CREATE TABLE dev (id INT, naam TEXT)")
    ndb_es(cur, "INSERT INTO dev VALUES (1, 'router1')")
    ndb_es(cur, "INSERT INTO dev VALUES (2, 'switch3')")
    ndb_es(cur, "ALTER TABLE dev ADD COLUMN prio INT DEFAULT 5")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM dev WHERE prio = 5"), 2, "ADD COLUMN DEFAULT int fills rows")
    // new INSERT (partial) without prio must also get default 5
    ndb_es(cur, "INSERT INTO dev (id, naam) VALUES (3, 'fw1')")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM dev WHERE prio = 5"), 3, "ADD COLUMN DEFAULT used by new INSERT")

    // --- ADD COLUMN ... DEFAULT (text) ---
    ndb_es(cur, "ALTER TABLE dev ADD COLUMN loc TEXT DEFAULT 'unknown'")
    ndb_assert_eq(ndb_q_streq(cur, "SELECT loc FROM dev WHERE id = 1", "unknown"), 1, "ADD COLUMN DEFAULT text fills rows")

    // --- ALTER COLUMN TYPE INT -> REAL ---
    ndb_es(cur, "CREATE TABLE sens (id INT, val INT)")
    ndb_es(cur, "INSERT INTO sens VALUES (1, 42)")
    ndb_es(cur, "INSERT INTO sens VALUES (2, 7)")
    ndb_es(cur, "ALTER TABLE sens ALTER COLUMN val TYPE REAL")
    // value must now be REAL 42.0 (IEEE754 bits) and survive REAL math
    let got_bits: int64 = ndb_q_val(cur, "SELECT val FROM sens WHERE id = 1")
    ndb_assert_eq(got_bits, ndb_i64_to_f64(42), "ALTER TYPE int->real converts data")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM sens WHERE val > 40.5"), 1, "ALTER TYPE real comparison works")
    // rows survive
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM sens"), 2, "ALTER TYPE preserves row count")

    // --- ALTER COLUMN TYPE REAL -> INT (truncate) ---
    ndb_es(cur, "ALTER TABLE sens ALTER COLUMN val TYPE INT")
    ndb_assert_eq(ndb_q_val(cur, "SELECT val FROM sens WHERE id = 1"), 42, "ALTER TYPE real->int truncates")

    // --- ALTER COLUMN TYPE INT -> TEXT ---
    ndb_es(cur, "ALTER TABLE sens ALTER COLUMN val TYPE TEXT")
    ndb_assert_eq(ndb_q_streq(cur, "SELECT val FROM sens WHERE id = 1", "42"), 1, "ALTER TYPE int->text converts")
    // TEXT comparison still works after conversion
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM sens WHERE val = '42'"), 1, "ALTER TYPE text WHERE works")

    // --- ALTER COLUMN TYPE TEXT -> INT (parse) ---
    ndb_es(cur, "ALTER TABLE sens ALTER COLUMN val TYPE INT")
    ndb_assert_eq(ndb_q_val(cur, "SELECT val FROM sens WHERE id = 1"), 42, "ALTER TYPE text->int round trip")

    // --- UNKNOWN COLUMN error ---
    ndb_es(cur, "CREATE TABLE ev (a INT)")
    ndb_assert_eq(ndb_es_is_error(cur, "ALTER TABLE ev ALTER COLUMN bestaatniet TYPE REAL"), 1, "ALTER TYPE unknown column errors")
    // sanity: valid ALTER must NOT error
    ndb_assert_eq(ndb_es_is_error(cur, "ALTER TABLE ev ALTER COLUMN a TYPE REAL"), 0, "ALTER TYPE valid column no error")

    // --- DROP COLUMN preserves sibling data ---
    ndb_es(cur, "INSERT INTO ev VALUES (77)")
    ndb_es(cur, "ALTER TABLE ev DROP COLUMN a")
    ndb_assert_eq(ndb_es_is_error(cur, "ALTER TABLE ev ADD COLUMN b INT DEFAULT 9"), 0, "DROP then ADD column ok")
    ndb_assert_eq(ndb_q_count(cur, "SELECT * FROM ev WHERE b = 9"), 1, "row survives DROP+ADD")

    // --- PRAGMA schema_version ---
    let v0: int64 = ndb_q_val(cur, "PRAGMA schema_version")
    ndb_es(cur, "ALTER TABLE ev ADD COLUMN c INT")
    let v1: int64 = ndb_q_val(cur, "PRAGMA schema_version")
    ndb_assert_eq(v1 > v0, 1, "PRAGMA schema_version increments")
    ndb_es(cur, "DROP TABLE ev")
    let v2: int64 = ndb_q_val(cur, "PRAGMA schema_version")
    ndb_assert_eq(v2 > v1, 1, "schema_version increments on DROP TABLE")

    // --- Persistence round trip across schema change ---
    ndb_es(cur, "CREATE TABLE pers (id INT, score REAL)")
    ndb_es(cur, "INSERT INTO pers VALUES (1, 3.5)")
    ndb_es(cur, "ALTER TABLE pers ALTER COLUMN score TYPE INT")
    ndb_es(cur, "ALTER TABLE pers ADD COLUMN tag TEXT DEFAULT 'x'")
    // save to temp path, reopen, verify converted data + new column survived
    let save_path: *int8 = "/tmp/ndb_nc67_pers.ndb"
    let save_rc: int64 = ndb_api_save_cursor(cur, save_path, nc_strlen(save_path))
    ndb_assert_eq(save_rc, 0, "persist save after ALTERs")
    let conn2: *NdbConnection = ndb_api_load(save_path, nc_strlen(save_path))
    let load_ok: int64 = 0
    if conn2 != null_ptr() as *NdbConnection { load_ok = 1 }
    ndb_assert_eq(load_ok, 1, "persist load after ALTERs")
    let cur2: *NdbCursor = ndb_api_cursor(conn2)
    ndb_assert_eq(ndb_q_val(cur2, "SELECT score FROM pers WHERE id = 1"), 3, "ALTERed column survives persist round trip")
    ndb_assert_eq(ndb_q_streq(cur2, "SELECT tag FROM pers WHERE id = 1", "x"), 1, "DEFAULT-filled column survives persist")
}

// ============================================================
// MAIN TEST RUNNER
// ============================================================
pub fn ndb_test_run() -> int64 {
    g_pass = 0
    g_fail = 0
    ndb_test_print_str("=== NDB NC-NATIVE TEST SUITE ===")
    ndb_test_print_ln()
    ndb_test_crud()
    ndb_test_order_limit()
    ndb_test_distinct()
    ndb_test_aggregates()
    ndb_test_update_delete()
    ndb_test_transactions()
    ndb_test_index()
    ndb_test_case_when()
    ndb_test_views()
    ndb_test_join()
    ndb_test_real_multitype()
    ndb_test_text_multitype()
    ndb_test_pg_type_aliases()
    ndb_test_triggers()
    ndb_test_explain()
    ndb_test_query_builder()
    ndb_test_schema_evolution()
    ndb_test_print_str("=== RESULTS: ")
    ndb_test_print_int(g_pass)
    ndb_test_print_str(" passed, ")
    ndb_test_print_int(g_fail)
    ndb_test_print_str(" failed ===")
    ndb_test_print_ln()
    return g_fail
}
