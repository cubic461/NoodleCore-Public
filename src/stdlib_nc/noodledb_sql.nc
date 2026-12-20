// noodledb_sql.nc — NoodleDB SQL Engine: Core Storage
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Volwaardige SQL database engine, sneller dan SQLite.
// Fase 1: Table storage, types, constraints.

use "noodledb.nc"
use "memory.nc"
use "types.nc"
use "string.nc"
use "collections.nc"

// internal-ref: MVCC externs
extern fn ndb_mvcc_mark_inserted(row: int64, txn_id: int64) -> void
extern fn ndb_mvcc_is_visible(row: int64, snapshot_id: int64) -> int64

// ========================================
// CONSTANTS
// ========================================

let SQL_TYPE_INTEGER: int64 = 1
let SQL_TYPE_TEXT:    int64 = 2
let SQL_TYPE_REAL:    int64 = 3
let SQL_TYPE_BLOB:    int64 = 4
let SQL_TYPE_NULL:    int64 = 5
let SQL_TYPE_BOOLEAN: int64 = 6
let SQL_TYPE_VECTOR:  int64 = 7  // internal-ref: VECTOR[n] for embeddings
let SQL_TYPE_TENSOR:  int64 = 8  // internal-ref: TENSOR(d1,...,dN) multi-dim for AI workloads

let SQL_MAX_COLUMNS: int64 = 64
let SQL_MAX_TABLES:  int64 = 256
let SQL_MAX_NAME:    int64 = 128

// Constraint flags
let CONSTR_NONE:       int64 = 0
let CONSTR_PRIMARY_KEY: int64 = 1
let CONSTR_UNIQUE:      int64 = 2
let CONSTR_NOT_NULL:    int64 = 4
let CONSTR_AUTOINCREMENT: int64 = 8
let CONSTR_HAS_DEFAULT: int64 = 16

// ========================================
// DATA STRUCTURES
// ========================================

// Column definition
type SqlColumn = struct {
    name: *int8,
    name_len: int64,
    type_id: int64,        // SQL_TYPE_*
    constraints: int64,    // bitmask CONSTR_*
    default_value: int64,  // for CONSTR_HAS_DEFAULT
    // internal-ref: repurposed for CHECK + FK metadata (was: is_primary_key etc.)
    check_op: int64,            // offset 40: CHECK operator (0=none)
    check_val: int64,           // offset 48: CHECK comparison value
    fk_ref_table: *int8,        // offset 56: FK referenced table (null=none)
    fk_ref_table_len: int64,    // offset 64: FK referenced table name length
}

// Row — fixed-layout for cache efficiency
// Each row is: [rowid (int64)] [col0 (int64)] [col1 (int64)] ... [colN-1 (int64)]
// Strings stored as pointers (int64 = char*)
type SqlRow = struct {
    rowid: int64,
    data: *int64,          // column values
    num_cols: int64,
    next: *SqlRow,         // linked list for table scan
    xmin: int64,           // internal-ref: MVCC txn_id that created this version
    xmax: int64,           // internal-ref: MVCC txn_id that deleted this version (0=alive)
    prev_version: *SqlRow, // internal-ref: pointer to older version of same logical row
    // NULL-bitmap (index 7, offset 56 — LAST, raw indices 0..6 van
    // persist/delete/MVCC blijven stabiel). Bit c gezet = kolom c is NULL.
    // SQL_MAX_COLUMNS=64 -> exact 1 int64. Een cel is NULL als bit gezet is;
    // raw waarde 0 in INT/REAL is dan een ECHTE nul (geen NULL meer).
    null_mask: int64,
}

// Table definition
type SqlTable = struct {
    name: *int8,
    name_len: int64,
    columns: *SqlColumn,   // array of columns
    num_columns: int64,
    num_rows: int64,
    first_row: *SqlRow,    // linked list of rows
    last_row: *SqlRow,
    next_rowid: int64,     // AUTOINCREMENT counter
    pk_column: int64,      // index of PRIMARY KEY column (-1 if none)
    // Index placeholders (Fase 3: B-Tree)
    // index_root: *BTreeNode,
}

// Database handle — the "connection"
type SqlDatabase = struct {
    tables: *SqlTable,     // array of tables
    num_tables: int64,
    max_tables: int64,
    path: *int8,           // file path (empty = in-memory)
    in_transaction: int64,
    autoincrement_counter: int64,
    // internal-ref: Views
    views: *SqlView,       // array of view definitions
    num_views: int64,
    max_views: int64,
    // internal-ref: achteraan toegevoegd — velden 0..8 en byte-layout identiek
    // aan de 9-veld definitie in de executor. persist schrijft indices
    // 0..8 hard; nieuwe velden MOETEN na index 8.
    path_len: int64,       // internal-ref: lengte van path (fase 2)
    encrypted: int64,      // internal-ref: opslag is NDB2-versleuteld
    // internal-ref: handle-magic — achteraan (index 11, byte 88). persist
    // schrijft/leest indices 0..10; on-disk format ongewijzigd. Wordt
    // gebruikt door ndb_cursor_valid() zodat een als-cursor gebruikte
    // *NdbConnection veilig kan worden afgewezen (in-bounds lees).
    magic: int64,
}

// internal-ref: View definition — stores SQL text, re-parsed on query
type SqlView = struct {
    name: *int8,
    name_len: int64,
    sql: *int8,         // raw SQL text of the SELECT statement
    sql_len: int64,
}

// Cursor — for query results
type SqlCursor = struct {
    db: *SqlDatabase,
    table: *SqlTable,
    current_row: *SqlRow,
    column_names: **int8,  // for row_factory
    num_columns: int64,
    last_insert_rowid: int64,
    affected_rows: int64,
}

// ========================================
// DATABASE LIFECYCLE
// ========================================

// Create or open a database (in-memory if path is empty)
pub fn ndb_sql_open(path: *int8, path_len: int64): *SqlDatabase {
    let db: *SqlDatabase = noodle_alloc(sizeof(SqlDatabase))
    db.max_tables = SQL_MAX_TABLES
    db.tables = noodle_alloc(SQL_MAX_TABLES * sizeof(SqlTable))
    db.num_tables = 0
    // internal-ref: SqlDatabase is nu 11 int64 (88 bytes) — pad 4..10 expliciet
    // init omdat noodle_alloc lblk-freelist blokken hergebruikt die
    // non-zero kunnen zijn.
    db.in_transaction = 0
    db.autoincrement_counter = 1
    db.num_views = 0
    db.max_views = 64
    db.path_len = 0
    db.encrypted = 0
    // internal-ref: handle-magic op index 11 (literal 5191860002 ==
    // NDB_MAGIC_DB in noodledb_sql_api.nc — letterlijk gehouden i.v.m.
    // module-scoped lets). Explicit init: lblk-hergebruik kan non-zero
    // bevatten en een valse magic zou elke cursor-validatie breken.
    db.magic = 5191860002

    // internal-ref: Initialize views
    db.max_views = 64
    db.views = noodle_alloc(64 * sizeof(SqlView))
    db.num_views = 0

    // Copy path (empty = in-memory)
    if path_len > 0 {
        db.path = string_dup_len(path, path_len)
        db.path_len = path_len
    } else {
        db.path = null_ptr()
        db.path_len = 0
        db.encrypted = 0
    }

    return db
}

// internal-ref: cross-module veilige accessors voor path/path_len/encrypted.
// sql_api definieert SqlDatabase zelf NIET — veld-toegang buiten de
// definiërende module schrijft naar verkeerde byte-offsets. Alle
// mutatie/read van deze velden gebeurt via deze owner-module helpers.
pub fn ndb_sql_set_path(db: *SqlDatabase, path: *int8, path_len: int64) -> void {
    // internal-ref: KOPIEER i.p.v. lenen. De oude `db.path = path` bewaarde de
    // caller-pointer; bij ctypes-callers is dat een temporary
    // (ndb_api_connect_file(DB.encode(), len)) die NA de return wordt
    // vrijgegeven. De WAL-checkpoint bij close schreef dan een volledige
    // NDB2-snapshot naar een bestandsnaam uit freed geheugen: garbage-twins
    // in cwd (9,6 GB/dag gemeten, internal-ref/internal-ref). Nu: eigen kopie.
    if db.path != null_ptr() {
        noodle_free(db.path)
    }
    if path_len > 0 {
        db.path = string_dup_len(path, path_len)
        db.path_len = path_len
    } else {
        db.path = null_ptr()
        db.path_len = 0
    }
}

fn ndb_sql_get_path_len(db: *SqlDatabase) -> int64 {
    return db.path_len
}

pub fn ndb_sql_is_encrypted(db: *SqlDatabase) -> int64 {
    return db.encrypted
}

fn ndb_sql_set_encrypted(db: *SqlDatabase, val: int64) -> void {
    db.encrypted = val
}

// Close database and free resources
pub fn ndb_sql_close(db: *SqlDatabase): void {
    if db == null_ptr() { return }

    // Free all tables
    let i: int64 = 0
    while i < db.num_tables {
        let table: *SqlTable = ndb_ptr_add_bytes(db.tables, i * 72) as *SqlTable
        ndb_table_free(table)
        i = i + 1
    }

    // internal-ref: db.path is een eigen kopie (string_dup_len via sql_open of
    // ndb_sql_set_path) -- bevrijden vóór de struct zelf.
    if db.path != null_ptr() {
        noodle_free(db.path)
    }
    noodle_free(db.tables)
    noodle_free(db)
}

// ========================================
// TABLE OPERATIONS
// ========================================

// Find table by name
// Helper: get table name pointer (avoids FieldAccess +1 GEP bug for let vars)
fn ndb_table_name_ptr(table: *SqlTable) -> *int8 {
    return table.name
}

// Helper: get table name length (avoids FieldAccess +1 GEP bug for let vars)
fn ndb_table_name_len(table: *SqlTable) -> int64 {
    return table.name_len
}

// Helper: get pk_column index (avoids SELFHOST-041 GEP offset bug)
pub fn ndb_table_pk_column(table: *SqlTable) -> int64 {
    return table.pk_column
}

// Helper: get num_rows (avoids SELFHOST-041 GEP offset bug)
pub fn ndb_table_num_rows(table: *SqlTable) -> int64 {
    return table.num_rows
}

// Helper: get num_columns (avoids SELFHOST-041 GEP offset bug)
pub fn ndb_table_num_cols(table: *SqlTable) -> int64 {
    return table.num_columns
}

// Helper: get columns pointer (avoids SELFHOST-041 GEP offset bug)
pub fn ndb_table_columns(table: *SqlTable) -> *SqlColumn {
    return table.columns
}

pub fn ndb_find_table(db: *SqlDatabase, name: *int8, name_len: int64): *SqlTable {
    let i: int64 = 0
    while i < db.num_tables {
        let table: *SqlTable = ndb_get_table_at(db, i)
        let tname: *int8 = ndb_table_name_ptr(table)
        if string_n_equals(tname, name, name_len) {
            let tlen: int64 = ndb_table_name_len(table)
            if tlen == name_len {
                return table
            }
        }
        i = i + 1
    }
    return null_ptr()
}

// Create a new table
// Get pointer to table at given index (avoids FieldAccess + int arithmetic bug)
pub fn ndb_get_table_at(db: *SqlDatabase, idx: int64) -> *SqlTable {
    // Use ndb_ptr_add_bytes for correct byte-level offset (idx * sizeof(SqlTable) = idx * 72)
    return ndb_ptr_add_bytes(db.tables, idx * 72) as *SqlTable
}

fn ndb_set_table_name(table: *SqlTable, name: *int8, name_len: int64) {
    table.name = name
    table.name_len = name_len
}

pub fn ndb_create_table(db: *SqlDatabase, name: *int8, name_len: int64,
                     num_columns: int64): *SqlTable {
    if db.num_tables >= db.max_tables { return null_ptr() }

    let table: *SqlTable = ndb_get_table_at(db, db.num_tables)
    ndb_set_table_name(table, string_dup_len(name, name_len), name_len)
    table.columns = noodle_alloc(num_columns * sizeof(SqlColumn))
    table.num_columns = num_columns
    table.num_rows = 0
    table.first_row = null_ptr()
    table.last_row = null_ptr()
    table.next_rowid = 1
    table.pk_column = -1

    db.num_tables = db.num_tables + 1
    return table
}

// Define a column in a table
// Helper: get column pointer at index (avoids FieldAccess + int arithmetic bug)
// SqlColumn = 9 fields × 8 bytes = 72 bytes
pub fn ndb_get_column_at(cols: *SqlColumn, idx: int64) -> *SqlColumn {
    return ndb_ptr_add_bytes(cols, idx * 72) as *SqlColumn
}

pub fn ndb_column_name_ptr(col: *SqlColumn) -> *int8 {
    return col.name
}

pub fn ndb_column_name_len(col: *SqlColumn) -> int64 {
    return col.name_len
}

// Helper: set column fields (all access via parameter pointer)
fn ndb_set_column(col: *SqlColumn, name: *int8, name_len: int64,
                   type_id: int64, constraints: int64) {
    col.name = string_dup_len(name, name_len)
    col.name_len = name_len
    col.type_id = type_id
    col.constraints = constraints
    col.default_value = 0
    // internal-ref: Initialize CHECK + FK fields (was: is_primary_key etc.)
    col.check_op = 0
    col.check_val = 0
    col.fk_ref_table = null_ptr()
    col.fk_ref_table_len = 0
}

pub fn ndb_table_add_column(table: *SqlTable, col_index: int64,
                         name: *int8, name_len: int64,
                         type_id: int64,
                         constraints: int64): void {
    let col: *SqlColumn = ndb_get_column_at(table.columns, col_index)
    ndb_set_column(col, name, name_len, type_id, constraints)
}

// Drop table
// internal-ref: row.data bevrijden INCLUSIEF TEXT-heap-cellen (cols_ptr meegeven)
extern fn ndb_free_text_cells(cols_ptr: int64, n: int64, data_ptr: int64) -> void
// internal-ref: pointer-heuristiek — beschermt tegen free() van int-defaults
extern fn ndb_ptr_is_heapish(p: int64) -> int64
pub fn ndb_drop_table(db: *SqlDatabase, name: *int8, name_len: int64): int64 {
    let table: *SqlTable = ndb_find_table(db, name, name_len)
    if table == null_ptr() { return -1 }

    // Free rows
    let row: *SqlRow = table.first_row
    while row != null_ptr() {
        let next: *SqlRow = row.next
        ndb_free_text_cells(table.columns as int64, table.num_columns, row.data as int64)
        noodle_free(row.data)
        noodle_free(row)
        row = next
    }

    // internal-ref: table-eigen heap bevrijden vóór de shift:
    // 1) column-name dups (ndb_set_column string_dup_len)
    // 2) columns-array (noodle_alloc)
    // 3) table.name dup (ndb_set_table_name string_dup_len)
    let ci3: int64 = 0
    while ci3 < table.num_columns {
        let colp: *SqlColumn = ndb_get_column_at(table.columns, ci3)
        extern fn ndb_maybe_free(v: int64, kept_a: int64, kept_b: int64) -> void
        ndb_maybe_free(colp.name as int64, 0, 0)
        // internal-ref CHECK-waarden zijn ints; FK-ref-table is een pointer in
        // de AST-arena (stmt-scope), niet table-eigendom — niet free'en.
        ci3 = ci3 + 1
    }
    noodle_free(table.columns)
    extern fn ndb_maybe_free(v: int64, kept_a: int64, kept_b: int64) -> void
    ndb_maybe_free(table.name as int64, 0, 0)

    // Shift remaining tables down
    let idx: int64 = 0
    while idx < db.num_tables - 1 {
        if ndb_ptr_add_bytes(db.tables, idx * 72) == table {
            // Found it — shift
            // internal-ref r9 BUGFIX: volle 72-byte struct copy per slot. De oude
            // `db.tables[j] = db.tables[j + 1]` codegen kopieerde maar EEN
            // int64 met mismatched stride (read op (j+1)*72, write op j*8):
            // alleen het name-veld landde op byte j*8, de rest van de target
            // struct hield de velden van de gedropte tabel (freed rows).
            // DROP TABLE x + CREATE TABLE x + INSERT -> use-after-free via
            // stale last_row (ASAN-bevestigd, pre-existing crash).
            let j: int64 = idx
            while j < db.num_tables - 1 {
                let dstp: *int64 = ndb_ptr_add_bytes(db.tables, j * 72) as *int64
                let srcp: *int64 = ndb_ptr_add_bytes(db.tables, (j + 1) * 72) as *int64
                let fi: int64 = 0
                while fi < 9 {
                    let sp: *int64 = ndb_ptr_add_bytes(srcp, fi * 8) as *int64
                    let dp: *int64 = ndb_ptr_add_bytes(dstp, fi * 8) as *int64
                    dp[0] = sp[0]
                    fi = fi + 1
                }
                j = j + 1
            }
            break
        }
        idx = idx + 1
    }

    // internal-ref: shift is klaar — rekey alle pointer-gekeyde registries naar
    // de nieuwe (lagere) adressen vóór return (g_indexes, internal-ref groepen,
    // autoix-tracking). Zonder rekey erft een tabel die later op hetzelfde
    // slot CREATE'd wordt een stale index met freed row-pointers.
    // idx = index van het gedropte slot bij break (laatste tabel: idx =
    // num_tables-1, threshold valt buiten de array → no-op, correct).
    extern fn ndb_rekey_ptr_registries(old_tables: *SqlTable, drop_idx: int64, db: *SqlDatabase) -> void
    ndb_rekey_ptr_registries(db.tables, idx, db)

    db.num_tables = db.num_tables - 1
    return 0
}

// ========================================
// ROW OPERATIONS
// ========================================

// SqlRow helpers (avoid SELFHOST-041 GEP bug for let vars)
pub fn ndb_row_set_num_cols(row: *SqlRow, val: int64) { row.num_cols = val }
pub fn ndb_row_set_data(row: *SqlRow, val: *int64) { row.data = val }
pub fn ndb_row_get_data(row: *SqlRow) -> *int64 { return row.data }
pub fn ndb_row_set_rowid(row: *SqlRow, val: int64) { row.rowid = val }
pub fn ndb_row_set_next(row: *SqlRow, val: *SqlRow) { row.next = val }
pub fn ndb_row_get_next(row: *SqlRow) -> *SqlRow { return row.next }
pub fn ndb_row_get_data_at(row: *SqlRow, idx: int64) -> int64 {
    let byte_offset: int64 = idx * 8
    let d: *int64 = ndb_row_get_data(row)
    let target: *int64 = ndb_ptr_add_bytes(d, byte_offset)
    return target[0]
}
pub fn ndb_row_set_data_at(row: *SqlRow, idx: int64, val: int64) {
    // Manual byte offset: data + idx * 8 (avoids codegen Bug #6)
    let byte_offset: int64 = idx * 8
    let d: *int64 = ndb_row_get_data(row)
    let target: *int64 = ndb_ptr_add_bytes(d, byte_offset)
    target[0] = val
}

// Write to raw int64 array at index (avoids codegen Bug #6)
pub fn ndb_row_set_data_at_raw(arr: *int64, idx: int64, val: int64) {
    let byte_offset: int64 = idx * 8
    let target: *int64 = ndb_ptr_add_bytes(arr, byte_offset)
    target[0] = val
}

// ========================================
// NULL-bitmap accessors (internal-ref follow-up)
// Bit c in null_mask gezet = kolom c is NULL.
// internal-ref v3-les: shifts met int64-variabele (letterlijke 1 is 32-bits
// int in codegen -> 1 << k is UB voor k >= 32; hier is k < 64 dus altijd
// veilig, maar we houden de discipline aan).
// ========================================

pub fn ndb_row_set_null_at(row: *SqlRow, col_idx: int64) {
    let one: int64 = 1
    row.null_mask = row.null_mask | (one << col_idx)
}

pub fn ndb_row_clear_null_at(row: *SqlRow, col_idx: int64) {
    let one: int64 = 1
    row.null_mask = row.null_mask & (~(one << col_idx))
}

pub fn ndb_row_is_null_at(row: *SqlRow, col_idx: int64) -> int64 {
    let one: int64 = 1
    if (row.null_mask & (one << col_idx)) != 0 {
        return 1
    }
    return 0
}

fn ndb_row_get_null_mask(row: *SqlRow) -> int64 {
    return row.null_mask
}

pub fn ndb_row_set_null_mask(row: *SqlRow, mask: int64) {
    row.null_mask = mask
}

// SqlTable setters (avoid SELFHOST-041 GEP bug for let vars)
pub fn ndb_table_set_first_row(table: *SqlTable, val: *SqlRow) { table.first_row = val }
pub fn ndb_table_set_last_row(table: *SqlTable, val: *SqlRow) { table.last_row = val }
pub fn ndb_table_set_num_rows(table: *SqlTable, val: int64) { table.num_rows = val }
pub fn ndb_table_set_next_rowid(table: *SqlTable, val: int64) { table.next_rowid = val }
pub fn ndb_table_last_row(table: *SqlTable) -> *SqlRow { return table.last_row }
pub fn ndb_table_first_row(table: *SqlTable) -> *SqlRow { return table.first_row }
pub fn ndb_table_next_rowid(table: *SqlTable) -> int64 { return table.next_rowid }

// Insert a row into a table
// values: array of int64 column values (text = pointer to char*)
// null_mask: bit c gezet = kolom c is NULL (internal-ref follow-up)
pub fn ndb_insert_row(table: *SqlTable, values: *int64, num_values: int64, null_mask: int64): int64 {
    // internal-ref: packed rij-store afvang. Alle insert-paden (NC executor-pad,
    // C-fastpath via extern-call, multi-row VALUES-lus) komen door deze fn.
    // >=1 = packed-verwerkt (rowid); 0 = niet verwerkt (row-store fallback
    // hieronder); -2 = dup-PK geweigerd; -1 = fout.
    extern fn ndbps_try_insert(table: *SqlTable, values: *int64, num_values: int64, null_mask: int64) -> int64
    let ps_r: int64 = ndbps_try_insert(table, values, num_values, null_mask)
    if ps_r == 0 - 2 { return 0 }
    if ps_r == 0 - 1 { return 0 }
    // internal-ref: v2 adaptive engine afvang (mode 3). Zelfde contract als
    // packed: >=1 = v2-rowid; 0 = niet verwerkt (row-store fallback);
    // -2 = dup-PK geweigerd; -1 = fout.
    extern fn ndbv2_try_insert(table: *SqlTable, values: *int64, num_values: int64, null_mask: int64) -> int64
    let v2_r: int64 = ndbv2_try_insert(table, values, num_values, null_mask)
    if v2_r == 0 - 2 { return 0 }
    if v2_r == 0 - 1 { return 0 }
    if v2_r > 0 { return v2_r }
    let n_cols: int64 = ndb_table_num_cols(table)
    let pk_col: int64 = ndb_table_pk_column(table)
    let row: *SqlRow = noodle_alloc(sizeof(SqlRow))
    ndb_row_set_num_cols(row, n_cols)
    ndb_row_set_data(row, noodle_alloc(n_cols * sizeof(int64)))
    ndb_row_set_null_mask(row, null_mask)

    // Assign rowid
    let rowid: int64 = ndb_table_next_rowid(table)

    if pk_col >= 0 {
        ndb_row_set_rowid(row, rowid)
    } else {
        ndb_row_set_rowid(row, rowid)
    }

    // Copy values — use ndb_ptr_add_bytes to avoid codegen array-index bug
    // internal-ref: strdup TEXT values so they survive after caller frees the buffer
    extern fn ndb_strdup_if_text(table: int64, col_idx: int64, val: int64) -> int64
    let i: int64 = 0
    while i < n_cols {
        if i < num_values {
            let src: *int64 = ndb_ptr_add_bytes(values, i * 8)
            let raw_val: int64 = src[0]
            let safe_val: int64 = ndb_strdup_if_text(table as int64, i, raw_val)
            ndb_row_set_data_at(row, i, safe_val)
        } else {
            ndb_row_set_data_at(row, i, 0)
        }
        i = i + 1
    }

    // Append to linked list
    ndb_row_set_next(row, null_ptr())
    let lr: *SqlRow = ndb_table_last_row(table)
    if lr != null_ptr() {
        ndb_row_set_next(lr, row)
    } else {
        ndb_table_set_first_row(table, row)
    }
    ndb_table_set_last_row(table, row)
    ndb_table_set_num_rows(table, ndb_table_num_rows(table) + 1)
    ndb_table_set_next_rowid(table, rowid + 1)

    // internal-ref FIX: index-keys moeten de ROW-OWNED kopie zijn, niet de
    // caller-temps. Het oude pad gaf `values` (strdup-temps uit de
    // executor) door; de B-tree index sloeg die temp-pointers op als
    // keys. internal-ref bevrijdt de temps na de insert -> dangling index-key.
    // Wanneer de allocator het adres hergebruikt voor de volgende INSERT-
    // temp matcht ndb_index_find_nc de raw pointer -> vals "PK violated"
    // -> rij stilletjes geweigerd (rowid=0, geen error). Bewezen met
    // noo208_diag/lldb: 3 unieke TEXT-PK inserts -> count=1..2.
    // De rij-data bevat per kolom de eigen ndb_strdup_if_text-kopie
    // (internal-ref) die pas bij row-delete wordt bevrijd (index-on-delete
    // draait dan eerst) — keys blijven dus geldig zolang de entry leeft.
    ndb_index_on_insert_nc(table as int64, ndb_row_get_data(row), num_values, row as int64)

    // internal-ref: HNSW-vectorindex incrementeel bijhouden (per INSERT).
    // Row-owned vec-ptr staat pas ná het kopiëren hierboven garant.
    extern fn ndb579_on_insert(table_ptr: int64, row_ptr: int64) -> void
    ndb579_on_insert(table as int64, row as int64)

    return rowid
}

// Get a row by rowid (fast path for PRIMARY KEY lookup)
pub fn ndb_get_row_by_rowid(table: *SqlTable, rowid: int64): *SqlRow {
    let row: *SqlRow = table.first_row
    while row != null_ptr() {
        if row.rowid == rowid {
            return row
        }
        row = row.next
    }
    return null_ptr()
}

// Delete row by rowid
// internal-ref FIX (codegen bug): int64-handle patroon i.p.v. *SqlRow locals.
// De oude versie gebruikte `prev = row` (pointer naar pointer toewijzing),
// wat codegen compileerde tot een WRITE door de pointer heen
// (*(int64_t*)t_347 = ld_379 met t_347=NULL -> SEGV). Ook teruggebracht
// naar het persist-patroon (raw arr access op fields 5/6).
fn ndb_del_tbl_get(table_ptr: int64, idx: int64) -> int64 {
    return ndb_arr_get(table_ptr as *int64, idx)
}

fn ndb_del_tbl_set(table_ptr: int64, idx: int64, val: int64) -> void {
    ndb_arr_set(table_ptr as *int64, idx, val)
}

pub fn ndb_delete_row(table: *SqlTable, rowid: int64): int64 {
    let prev: int64 = 0
    let row: int64 = ndb_del_tbl_get(table as int64, 5)   // first_row
    let tbl: int64 = table as int64

    while row != 0 {
        let rid: int64 = ndb_arr_get(row as *int64, 0)  // row.rowid
        if rid == rowid {
            // Unlink: next = row.next (field 3)
            let nxt: int64 = ndb_arr_get(row as *int64, 3)
            if prev != 0 {
                ndb_arr_set(prev as *int64, 3, nxt)
            } else {
                ndb_del_tbl_set(tbl, 5, nxt)   // first_row = nxt
            }
            // last_row fix-up als we de laatste verwijderen
            let last_r: int64 = ndb_del_tbl_get(tbl, 6)
            if row == last_r {
                ndb_del_tbl_set(tbl, 6, prev)
            }
            // Free data + row
            // internal-ref: TEXT-heap-cellen van de rij meevrijgeven
            let cols_p: int64 = ndb_arr_get(tbl, 2)   // table.columns
            let ncols_d: int64 = ndb_arr_get(tbl, 3)  // table.num_columns
            let data_p: int64 = ndb_arr_get(row as *int64, 1)
            ndb_free_text_cells(cols_p, ncols_d, data_p)
            noodle_free(data_p)
            noodle_free(row)
            // num_rows - 1 (field 4)
            let nr: int64 = ndb_del_tbl_get(tbl, 4)
            ndb_del_tbl_set(tbl, 4, nr - 1)
            return 1
        }
        prev = row
        row = ndb_arr_get(row as *int64, 3)
    }

    return 0  // not found
}

// Free a table's resources
fn ndb_table_free(table: *SqlTable): void {
    let row: *SqlRow = table.first_row
    while row != null_ptr() {
        let next: *SqlRow = row.next
        if row.data != null_ptr() {
            // internal-ref: TEXT-heap-cellen meevrijgeven vóór row.data zelf
            ndb_free_text_cells(table.columns as int64, table.num_columns, row.data as int64)
            noodle_free(row.data)
        }
        noodle_free(row)
        row = next
    }
    if table.columns != null_ptr() {
        // internal-ref: kolom-naam-strings + TEXT-defaults bevrijden vóór de
        // columns-array zelf (ndb_set_column dup't beide; bewezen 20KB/4064
        // obj lek in de 25K-fuzz).
        let ci: int64 = 0
        while ci < table.num_columns {
            let colp: int64 = table.columns as int64 + ci * 72
            let cname: int64 = ndb_arr_get(colp as *int64, 0)        // col.name (offset 0)
            if cname != 0 { noodle_free(cname) }
            let cdef: int64 = ndb_arr_get(colp as *int64, 4)         // col.default (offset 32)
            // INT/REAL-defaults zijn ints (geen heap) — alleen heapish vrijgeven
            if cdef != 0 {
                if ndb_ptr_is_heapish(cdef) == 1 { noodle_free(cdef) }
            }
            ci = ci + 1
        }
        noodle_free(table.columns)
    }
    // internal-ref: table.name dup (ndb_set_table_name string_dup_len) bevrijden
    if table.name != null_ptr() {
        noodle_free(table.name)
    }
}
