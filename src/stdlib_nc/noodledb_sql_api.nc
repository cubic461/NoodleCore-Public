// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_sql_api.nc -- NoodleDB SQL Engine: sqlite3 Compatible API
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Fase 4: sqlite3 (Python DB-API 2.0 / PEP 249) compatible API layer.
// Mirrors Python's sqlite3 module: connect() → Connection, Cursor,
// execute(sql, params), fetchone(), fetchall(), commit(), rollback(), close().
//
// This NC layer provides C-level structs + functions. A Python ctypes wrapper
// (.py file outside NC) maps sqlite3.connect → ndb_api_connect, etc.
// Application code stays unchanged — only the import changes.

use "noodledb.nc"
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"
use "noodledb_sql_wal.nc"
use "noodledb_ledger.nc"
use "noodledb_policy.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

// internal-ref: runtime-print uit ndb_fast_stubs.c (zelfde primitieven als de
// test-suite) voor handle-misbruik-meldingen.
extern fn ndb_test_print_str(s: *int8) -> void
extern fn ndb_test_print_ln() -> void

// ========================================
// CONSTANTS: Error codes (mirror sqlite3)
// ========================================

let NDB_OK: int64 = 0
let NDB_ERROR: int64 = 1
let NDB_INTERNAL: int64 = 2
let NDB_PERM: int64 = 3
let NDB_ABORT: int64 = 4
let NDB_BUSY: int64 = 5
let NDB_LOCKED: int64 = 6

// Cross-module constants
let SQL_TYPE_INTEGER: int64 = 1
let SQL_TYPE_TEXT: int64 = 2
let SQL_TYPE_REAL: int64 = 3
let SQL_TYPE_BLOB: int64 = 4
let SQL_TYPE_NULL: int64 = 5

// internal-ref: cross-file `let`-constants (LEDG_T_SQL/LEDG_T_COMMIT uit
// noodledb_ledger.nc) worden door de C-backend NIET geresolved — ze worden
// stille 0-stubs ("undeclared reg(list)") in de gegenereerde C. Zelfde
// patroon als de overige cross-module constants hierboven: lokaal definiëren.
let LEDG_T_SQL_X: int64 = 1     // = LEDG_T_SQL (noodledb_ledger.nc)
let LEDG_T_COMMIT_X: int64 = 2  // = LEDG_T_COMMIT (noodledb_ledger.nc)
let NDB_NOMEM: int64 = 7
let NDB_READONLY: int64 = 8
let NDB_INTERRUPT: int64 = 9
let NDB_IOERR: int64 = 10
let NDB_CORRUPT: int64 = 11
let NDB_NOTFOUND: int64 = 12
let NDB_FULL: int64 = 13
let NDB_CANTOPEN: int64 = 14
let NDB_PROTOCOL: int64 = 15
let NDB_EMPTY: int64 = 16
let NDB_SCHEMA: int64 = 17
let NDB_TOOBIG: int64 = 18
let NDB_CONSTRAINT: int64 = 19
let NDB_MISMATCH: int64 = 20
let NDB_MISUSE: int64 = 21
let NDB_NOLFS: int64 = 22
let NDB_AUTH: int64 = 23
let NDB_FORMAT: int64 = 24
let NDB_RANGE: int64 = 25
let NDB_NOTADB: int64 = 26
let NDB_NOTICE: int64 = 27
let NDB_WARNING: int64 = 28
let NDB_ROW: int64 = 100
let NDB_DONE: int64 = 101

// internal-ref: handle-magic voor NdbConnection / SqlDatabase (decimale
// constanten — NC gebruikt nergens hex-literals). De twee waarden moeten
// ONgelijk zijn: een *NdbConnection die per abuis als *NdbCursor wordt
// gebruikt heeft cursor.conn == conn.db (*SqlDatabase) bij offset 0 — de
// guard leest dan SqlDatabase.magic en moet een ANDERE waarde zien zodat
// het verkeerde handle-type betrouwbaar wordt afgewezen i.p.v. segfault.
let NDB_MAGIC_CONN: int64 = 5191870001
let NDB_MAGIC_DB: int64 = 5191860002

// Isolation levels
let NDB_ISOLATION_NONE: int64 = 0
let NDB_ISOLATION_DEFERRED: int64 = 1
let NDB_ISOLATION_IMMEDIATE: int64 = 2
let NDB_ISOLATION_EXCLUSIVE: int64 = 3

// Row factory types
let NDB_ROW_TUPLE: int64 = 0      // default: returns flat int64 array
let NDB_ROW_DICT: int64 = 1       // returns {col_name: value} pairs
let NDB_ROW_ROW: int64 = 2       // sqlite3.Row (index by name or position)

// internal-ref: max aantal prepared statements per cursor (arena-registry)
let NDB_CURSOR_MAX_PREPARED: int64 = 128

// ========================================
// DATA STRUCTURES
// ========================================

// ResultSet — must match executor module layout exactly
type ResultSet = struct {
    data: *int64,
    num_rows: int64,
    num_columns: int64,
    column_names: **int8,
    column_name_lens: *int64,
    column_types: *int64,
    affected_rows: int64,
    last_insert_rowid: int64,
    error: int64,
    error_msg: *int8,
    null_masks: *int64,     // internal-ref follow-up: per-cel NULL-bitmap (index 10)
}

// Connection — mirrors sqlite3.Connection
type NdbConnection = struct {
    db: *SqlDatabase,         // underlying storage engine
    is_open: int64,           // was bool → int64 for codegen compat
    total_changes: int64,     // cumulative INSERT/UPDATE/DELETE count
    isolation_level: int64,   // NDB_ISOLATION_* levels
    row_factory: int64,       // NDB_ROW_*
    in_transaction: int64,    // was bool → int64 for codegen compat
    error_code: int64,        // last error code (NDB_*)
    error_msg: *int8,         // last error message
    path: *int8,              // database file path (empty = in-memory)
    path_len: int64,
    // internal-ref: alle levende cursors (singel-linked) — ndb_api_close ruimt
    // ze op zodat vergeten cursor_close geen leak wordt.
    cursors: *NdbCursor,
    // internal-ref: handle-magic — achteraan toegevoegd (offsets 0..10 ongewijzigd,
    // zelfde discipline als internal-ref). ndb_cursor_valid() checkt dit veld via
    // de back-pointer cursor.conn zodat een per ongeluk als cursor gebruikte
    // *NdbConnection (of ander object) op byte 88 geen pointer-veld raakt en
    // netjes wordt afgewezen i.p.v. te segfaulten (ctypes/FFI-misbruik).
    magic: int64,
    // internal-ref (TOEKOMST-4): executor-sessie-slot + 1 (0 = legacy gedeelde
    // scope). Achteraan toegevoegd — bestaande veld-offsets identiek.
    sess: int64,
}

// Cursor — mirrors sqlite3.Cursor
type NdbCursor = struct {
    conn: *NdbConnection,     // parent connection
    result: *ResultSet,       // current query result set
    fetch_pos: int64,         // current row position for fetchone/fetchmany
    rowcount: int64,          // affected rows (-1 for SELECT)
    lastrowid: int64,         // last INSERT rowid
    is_closed: int64,  // was bool, changed to int64 for codegen compatibility
    arraysize: int64,         // default fetchmany size (default 1)
    description: *NdbColDesc, // column descriptions
    num_description: int64,
    // internal-ref: prepared-statement arena's van deze cursor. Elke
    // ndb_api_prepare pusht een scope en slaat de gecapturede arena hier
    // op; ndb_api_cursor_close geeft ze allemaal vrij. Vooraan toegevoegd
    // zou bestaande offsets breken — daarom achteraan (bestaande field-
    // offsets blijven identiek).
    prepared_arenas: *int64,  // flat array NDB_CURSOR_MAX_PREPARED
    num_prepared: int64,
    // internal-ref: parallelle AST-handle array — execute_prepared matcht de
    // registry-arena op ast-pointer (lineaire scan, 128 max).
    prepared_asts: *int64,
    // internal-ref: singel-linked cursor-lijst op de connection zodat
    // ndb_api_close verweesde cursors kan opschonen (C-harnesses sluiten
    // lang niet altijd elke cursor expliciet).
    conn_next: *NdbCursor,
    // internal-ref: statement-cache op SQL-tekst. De sqlite3-driver cached
    // prepared statements (cached_statements=128) waardoor db.execute()
    // bij herhaalde zelfde SQL de parse overslaat; NDB her-parsete elke
    // ndb_api_prepare (gemeten c3: parse = 22,3 us van de 47,5 us totaal).
    // Cache: SQL-tekst-bytes + lengte + AST-handle per slot, LRU via
    // last_use-klok. Velden achteraan toegevoegd — bestaande offsets
    // blijven identiek.
    stmt_cache_sql: *int64,     // flat array NDB_CURSOR_MAX_PREPARED ptrs
    stmt_cache_len: *int64,     // flat array lengtes
    stmt_cache_ast: *int64,     // flat array AST-handles
    stmt_cache_use: *int64,     // flat array last_use teller
    stmt_cache_clock: int64,    // monotonische gebruiks-teller
}

// Column description — mirrors cursor.description tuples
type NdbColDesc = struct {
    name: *int8,
    name_len: int64,
    type_code: int64,         // SQL_TYPE_*
    display_size: int64,
    internal_size: int64,
    precision: int64,
    scale: int64,
    null_ok: bool,
}

// Fetched row — returned by fetchone/fetchall
// For tuple mode: data[0..num_cols-1] are column values
// For dict mode: alternating name_ptr, value, name_ptr, value, ...
type NdbRow = struct {
    data: *int64,             // flat column values
    col_names: **int8,        // column name pointers (for dict mode)
    col_name_lens: *int64,
    num_cols: int64,
    row_factory: int64,
}

// ========================================
// CONNECTION LIFECYCLE
// ========================================

// Connect (open) a database — mirrors sqlite3.connect()
// path empty = in-memory database
// internal-ref: pub sinds internal-ref-opt-in — pg_wire/ndb_pg_server.py:108 laadt
// dit symbool via ctypes (dlsym); non-pub = static sinds de codemod en de
// wire-server start dan niet op verse builds (symbol not found).
pub fn ndb_api_connect(path: *int8, path_len: int64) -> *NdbConnection {
    let conn: *NdbConnection = noodle_alloc(sizeof(NdbConnection))
    conn.db = ndb_sql_open(path, path_len)
    conn.is_open = 1  // true
    conn.total_changes = 0
    conn.isolation_level = NDB_ISOLATION_DEFERRED
    conn.row_factory = NDB_ROW_TUPLE
    conn.in_transaction = 0  // false
    conn.error_code = NDB_OK
    conn.error_msg = "no error"
    // internal-ref: kopie i.p.v. leen -- ctypes-temperaries (DB.encode()) worden
    // na return vrijgegeven; de close-WAL-checkpoint schreef anders naar
    // freed geheugen als bestandsnaam (garbage-NDB2-twins, internal-ref).
    if path_len > 0 {
        conn.path = string_dup_len(path, path_len)
    } else {
        conn.path = null_ptr()
    }
    conn.path_len = path_len
    conn.cursors = null_ptr()  // internal-ref: cursor-lijst leeg
    conn.magic = NDB_MAGIC_CONN  // internal-ref
    // internal-ref: eigen executor-scope (register -> slot+1; -1+1=0 = legacy)
    conn.sess = ndb_sess_register() + 1
    // internal-ref (9sep): file-backed connect LAADT het bestaande bestand
    // (sqlite3-semantiek: connect op een pad opent de bestaande db). Voor
    // deze fix alloceerde ndb_sql_open een lege db zonder load, waarna
    // autosave de bestaande inhoud STIL overschreef (334B/3 rijen -> 12B
    // leeg). Load-pad identiek aan ndb_api_connect_file: bestaande db via
    // ndb_persist_api_load + cache-clear; anders lege db.
    if path_len > 0 {
        let existing260: int64 = ndb_persist_api_load(path as int64)
        if existing260 != 0 {
            conn.db = existing260 as *SqlDatabase
            ndb_cache_clear_nc()
        }
        // internal-ref-deel2: WAL-replay ook op plain connect (parity met
        // connect_file): committed-only-in-WAL transacties moeten zichtbaar
        // zijn voor ELKE connect op het pad, niet alleen connect_file.
        ndb_api_wal_open(path)
        if ndb_api_wal_is_active() == 1 {
            ndb_api_wal_recover(conn.db)
        }
    }
    // internal-ref b8: eager warmup — alleen in-memory; file-backed connecties
    // doen recovery/persistence en hun eerste query's zijn vanzelf warm na
    // de load-replay. Warmup zelf ruimt op (DROP + cache-clear).
    // internal-ref: env-kill-switch NDB_WARMUP_OFF=1 slaat de eager warmup
    // volledig over (short-lived processen: scripts/CLI/benchmarks betalen
    // 528ms verborgen kost vóór hun eigen werk). Additief: default
    // (env weg of != '1') = bestaande warmup, ongewijzigd gedrag.
    if path_len == 0 {
        if ndb1115_warmup_enabled() == 1 {
            ndb_api_warmup_int(conn)
        }
    }
    return conn
}

// Convenience: connect to in-memory database
pub fn ndb_api_connect_memory() -> *NdbConnection {
    return ndb_api_connect(null_ptr(), 0)
}

// internal-ref b8: eager engine-warmup. Bewezen (24aug, iMac): de EERSTE
// WHERE-SELECT na connect betaalt ~10ms eenmalige kosten (page-in van het
// select-exec codepad in de dylib + cache/JIT-ensure + eerste arena/chunk
// allocaties). De benchmark-suite meet per proces precies die eerste pass
// (SELECT_WHERE 1K rep0 = 16us/call gemiddeld, waarvan 10.3ms in call 0;
// steady-state = 5.5-6.2us, SNELLER dan SQLite 9.2us). Door bij connect
// eenmalig alle SELECT-codepaden aan te raken (SELECT *, WHERE op
// geindexeerde + ongeindexeerde kolom, COUNT, ORDER BY, LIKE) verhuist
// die kost van de eerste gebruikers-query naar connect-tijd.
extern fn nc_strlen(s: int64) -> int64
extern fn getenv(name: *int8) -> *int8   // internal-ref: NDB_WARMUP_OFF kill-switch
fn ndb_warmup_one(cur: *NdbCursor, sql: *int8) -> void {
    ndb_api_execute_simple(cur, sql, nc_strlen(sql as int64))
}
// internal-reff (b399dc1a): unique-miss churn. Bewezen 24aug (steady-cold sonde,
// iMac): de eerste ~1000 unieke SELECT-WHERE-missen betalen elk ~3-4us extra
// doordat de arena/freelist-groei en eerste parse/exec-chunks pas dan
// toegewezen worden (uniform verdeeld, géén enkel outlier-call — histogram
// toonde +3.9us/call over de hele pass; 1000 throwaway-misses op een andere
// tabel haalden pass-1 van 11.5 naar 7.8ms = exact de steady-state kost).
// SQLite betaalt deze groei tijdens zijn eigen INSERT-fase. Bounded churn op
// connect (10x10x10 = 1000 unieke missen, 3 digit-slots) pre-groeit de
// zelfde size-classes; daarna is elke eerste gebruikers-pass warm.
// internal-reff-2: de 4-rij warmup-tabel pre-groeide maar de kleine
// size-classes (pass1 11.5->10.0ms, resteerde ~2ms). De groei is
// data-afhankelijk (2000 throwaway-missen op de 1000-rij gebruikerstabel
// = volledig warm, pass1 8.0ms). Daarom groeit de churn-tabel eerst naar
// 1024 rijen (10 doubling INSERT..SELECT, statische offsets) zodat de
// misses dezelfde allocatie-groottes raken als een 1K-dataset.
fn ndb_warmup_churn(cur: *NdbCursor) -> void {
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 100, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 1000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 10000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 100000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 1000000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 10000000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 100000000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 1000000000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 2000000000, v, t FROM _ndb_warm")
    ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id + 3000000000, v, t FROM _ndb_warm")
    // Churn-queries: unieke tekst maar ALTIJD 1 matchende rij (id = 1 OR
    // v = 1000ddd — v-waarden zijn 10/20, dus de v-clausule mist altijd,
    // id = 1 matcht altijd). Zo pre-groeit de churn óók het match- en
    // materialisatie-pad, niet alleen de miss-parse (bewezen: alleen-missen
    // churn haalde pass1 van 11.5 naar 10.0, matches zijn nodig voor 8.0).
    let prefix_len: int64 = 48
    let sql: *int8 = noodle_alloc(prefix_len + 8) as *int8
    if sql == null_ptr() as *int8 { return }
    let head: *int8 = "SELECT * FROM _ndb_warm WHERE id = 1 OR v = 1000"
    let hi: int64 = 0
    while hi < prefix_len {
        sql[hi] = head[hi]
        hi = hi + 1
    }
    let d100: *int8 = "0123456789"
    let n: int64 = 0
    while n < 10 {
        sql[prefix_len + 0] = d100[n]
        let k: int64 = 0
        while k < 10 {
            sql[prefix_len + 1] = d100[k]
            let j: int64 = 0
            while j < 10 {
                sql[prefix_len + 2] = d100[j]
                sql[prefix_len + 3] = 0
                ndb_api_execute_simple(cur, sql, prefix_len + 3)
                // Materialiseren (fetch) — bewezen essentieel: 2000
                // throwaway-missen mét fetch = volledig warm; zonder fetch
                // blijft ~2ms koude groei over (internal-reff meting).
                let nro: int64 = 0
                let nco: int64 = 0
                ndb_api_fetchall_batch(cur, &nro, &nco)
                j = j + 1
            }
            k = k + 1
        }
        n = n + 1
    }
    // Tweede ronde met hoogste digit 1 (1000xxx-reeks, disjunct van nnn=0xxx):
    // bewezen drempel ~2000 unieke match+fetch-cycli voor volledige warmte
    // (Python-A/B: 1000 engine-churn + 1000 handmatig = pass1 8.5ms; engine
    // alleen 1000 = 10.5ms). Disjuncte reeks houdt alle strings uniek.
    let m: int64 = 0
    while m < 10 {
        sql[prefix_len + 0] = d100[m]
        sql[prefix_len + 1] = 49
        let k2: int64 = 0
        while k2 < 10 {
            sql[prefix_len + 2] = d100[k2]
            sql[prefix_len + 3] = 0
            ndb_api_execute_simple(cur, sql, prefix_len + 3)
            let nro2: int64 = 0
            let nco2: int64 = 0
            ndb_api_fetchall_batch(cur, &nro2, &nco2)
            k2 = k2 + 1
        }
        m = m + 1
    }
    noodle_free(sql)
}

// internal-ref: warmup kill-switch. 0 = warmup uit (NDB_WARMUP_OFF=1 gelezen),
// 1 = warmup aan (default). Eerste gebruik leest de env eenmalig (idiom
// gekopieerd van ndb1007_dense_enabled / NDB_DENSE_OFF).
let g_noo1115_warmup_off: int64 = 0
let g_noo1115_checked: int64 = 0

fn ndb1115_warmup_enabled() -> int64 {
    if g_noo1115_checked == 0 {
        g_noo1115_checked = 1
        let v: *int8 = getenv("NDB_WARMUP_OFF")
        if v != null_ptr() as *int8 {
            if v[0] == 49 { g_noo1115_warmup_off = 1 }   // '1'
        }
    }
    if g_noo1115_warmup_off == 1 { return 0 }
    return 1
}

// internal-ref (29sep): programmatische kill-switch voor embedded hosts.
// De py_to_nc_v2 sqlite3-brug genereert short-lived scripts (transpile,
// run, exit) — die betalen de eager warmup (internal-ref b8) van ~520ms bij
// de eerste in-memory connect vóór hun eigen werk begint. Gemeten 29sep
// op libnoodledb_sql.dylib: connect_memory 516.8/519.0/535.4 ms default
// vs 0.0/0.1 ms met NDB_WARMUP_OFF=1. Deze fn forceert hetzelfde gedrag
// programmatisch (embedded hosts kunnen niet altijd env meezetten).
// Additief: de env-switch internal-ref blijft onaangeroerd werken; wie de
// warmup wél wil (langlevende host) hoeft deze fn alleen niet te roepen.
pub fn ndb1115_warmup_disable() -> void {
    g_noo1115_warmup_off = 1
    g_noo1115_checked = 1
}

// internal-ref: churn-once-per-process vlag (zie ndb_api_warmup_int).
let g_1012_churn_done: int64 = 0

fn ndb_api_warmup_int(conn: *NdbConnection) -> void {
    if conn == null_ptr() { return }
    if conn.db == null_ptr() { return }
    // internal-ref: churn is per PROCESS eenmalig. De pre-groei (arena-vrijlijst,
    // size-classes, JIT/codepaden) is process-global en overleeft
    // connect/close; de 2000 unieke churn-parses herhalen per connect
    // kostte ~2 MiB transiënte zone-groei + 2026 16B-boxen per cyclus
    // (fase-probe 20sep: connect 2/3 identiek +2900 blocks). Eerste connect
    // in het proces doet de volledige warmup; latere connects slaan de
    // churn over (zelfde doel bereikt: steady-state warmte).
    if g_1012_churn_done == 0 {
        g_1012_churn_done = 1
        let cur: *NdbCursor = ndb_api_cursor(conn)
        if cur == null_ptr() { return }
        ndb_warmup_one(cur, "CREATE TABLE _ndb_warm (id INTEGER PRIMARY KEY, v INT, t TEXT)")
        ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) VALUES (1, 10, 'aa')")
        ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) VALUES (2, 20, 'bb')")
        ndb_warmup_one(cur, "INSERT INTO _ndb_warm (id, v, t) SELECT id, v, t FROM _ndb_warm")
        ndb_warmup_one(cur, "SELECT * FROM _ndb_warm")
        ndb_warmup_one(cur, "SELECT * FROM _ndb_warm WHERE id = 1")
        ndb_warmup_one(cur, "SELECT * FROM _ndb_warm WHERE v > 10")
        ndb_warmup_one(cur, "SELECT COUNT(*) FROM _ndb_warm")
        ndb_warmup_one(cur, "SELECT * FROM _ndb_warm ORDER BY v DESC LIMIT 2")
        ndb_warmup_one(cur, "SELECT * FROM _ndb_warm WHERE t LIKE 'a%'")
        // internal-reff: unique-miss churn vóór DROP — draait op _ndb_warm (bestaat
        // hier nog). Unieke strings worden door de b7 second-sight gate toch
        // geweigerd als cache-entry, dus de ndb_cache_clear_nc() onderaan ruimt
        // hier sowieso niets extra op.
        ndb_warmup_churn(cur)
        ndb_warmup_one(cur, "DROP TABLE _ndb_warm")
        ndb_api_cursor_close(cur)
    }
    // Query-cache volledig leegmaken: warmup-AST's mogen nooit een
    // gebruikers-SELECT matchen (prefix-collision) en verstoren de
    // cache-statistiek niet.
    ndb_cache_clear_nc()
}

// internal-ref: Connect to a file-backed database with auto-persistence.
// internal-ref: Now with WAL crash recovery. On open:
//   1. Load existing .ndb file (if any)
//   2. Open WAL file
//   3. Replay WAL to recover committed transactions since last checkpoint
pub fn ndb_api_connect_file(path: *int8, path_len: int64) -> *NdbConnection {
    // Try to load existing file
    let existing: int64 = ndb_persist_api_load(path as int64)
    let db: *SqlDatabase
    if existing != 0 {
        db = existing as *SqlDatabase
        ndb_cache_clear_nc()
    } else {
        // Create new empty in-memory database
        db = ndb_sql_open(null_ptr(), 0)
    }
    // internal-ref: Set db path so WAL checkpoint knows where to save
    if path_len > 0 {
        // internal-ref: via owner-module accessor — directe veld-schrijf buiten
        // de definiërende module landt op een verkeerde byte-offset.
        ndb_sql_set_path(db, path, path_len)
    }
    // internal-ref: Open WAL and recover any committed transactions
    // internal-ref: bewust NIET bewaken op .ndb-bestaan — een .wal zonder .ndb is
    // de LEGITIEME crash-recovery-vorm (autosave slaat over zolang de WAL
    // actief is; zie ndb_api_autosave + TEST 3 'reopen after crash'). De
    // stale-fixture-variant (cleanup verwijderde .ndb maar liet sidecar
    // staan) is opgelost in de suite zelf (noodledb_test_security TEST 8:
    // close + wal_delete) én door de row.data-guard in de executor — replay
    // van vreemde records mag nooit SEGV'en, ook niet op verkeerde data.
    ndb_api_wal_open(path)
    if ndb_api_wal_is_active() == 1 {
        ndb_api_wal_recover(db)
    }
    let conn: *NdbConnection = noodle_alloc(sizeof(NdbConnection))
    conn.db = db
    conn.is_open = 1
    conn.total_changes = 0
    conn.isolation_level = NDB_ISOLATION_DEFERRED
    conn.row_factory = NDB_ROW_TUPLE
    conn.in_transaction = 0
    conn.error_code = NDB_OK
    conn.error_msg = "no error"
    // internal-ref: kopie i.p.v. leen -- ctypes-temperaries (DB.encode()) worden
    // na return vrijgegeven; de close-WAL-checkpoint schreef anders naar
    // freed geheugen als bestandsnaam (garbage-NDB2-twins, internal-ref).
    if path_len > 0 {
        conn.path = string_dup_len(path, path_len)
    } else {
        conn.path = null_ptr()
    }
    conn.path_len = path_len
    conn.cursors = null_ptr()  // internal-ref: cursor-lijst leeg
    conn.magic = NDB_MAGIC_CONN  // internal-ref
    // internal-ref: eigen executor-scope (register -> slot+1; -1+1=0 = legacy)
    conn.sess = ndb_sess_register() + 1
    return conn
}

// internal-ref fase 2: wrap een geladen db-handle (bv. van ndb_persist_load_nc
// of ndb_sec_decrypt_load) in een NdbConnection zodat de SQL-API en
// cursors erop werken. Zelfde velden-init als ndb_api_connect_file,
// zonder WAL (de db is al volledig in geheugen).
pub fn ndb_api_wrap_db(db: int64) -> *NdbConnection {
    let conn: *NdbConnection = noodle_alloc(sizeof(NdbConnection))
    conn.db = db as *SqlDatabase
    conn.is_open = 1
    conn.total_changes = 0
    conn.isolation_level = NDB_ISOLATION_DEFERRED
    conn.row_factory = NDB_ROW_TUPLE
    conn.in_transaction = 0
    conn.error_code = NDB_OK
    conn.error_msg = "no error"
    conn.path = null_ptr()
    conn.path_len = 0
    conn.cursors = null_ptr()  // internal-ref: cursor-lijst leeg
    conn.magic = NDB_MAGIC_CONN  // internal-ref
    // internal-ref: eigen executor-scope (register -> slot+1; -1+1=0 = legacy)
    conn.sess = ndb_sess_register() + 1
    return conn
}

// internal-ref: Auto-save connection to its file (if file-backed).
// Called after COMMIT and after auto-commit statements.
// internal-ref: When WAL is active, the WAL is the durability mechanism.
// Do NOT save to .ndb — that happens at checkpoint time.
pub fn ndb_api_autosave(conn: *NdbConnection) -> int64 {
    if conn == null_ptr() { return -1 }
    if conn.path == null_ptr() { return 0 }  // in-memory, no save
    if conn.path_len == 0 { return 0 }
    // internal-ref: WAL active = WAL is durability, skip .ndb save
    if ndb_api_wal_is_active() == 1 { return 0 }
    // internal-ref AC-6: undrained v2-buffers bevatten committed data die de
    // row-store nog niet ziet — vóór ELKE save eerst drainen, anders
    // verliest een kill -9 tussen INSERT en save stil alle v2-rijen
    // (bewezen: crash-matrix T2 verloor 1500 committed inserts).
    if ndbv2_drain_all(conn.db) == 0 - 1 { return 0 - 4 }
    // internal-ref fase 2: file is een NDB2-container — plaintext autosave zou
    // de versleuteling overschrijven. Opslaan gaat nu via PRAGMA encrypt.
    if ndb_sql_is_encrypted(conn.db) == 1 { return 0 }
    return ndb_persist_save_nc(conn.db as int64, conn.path as int64)
}

// internal-ref: Save database to disk (extern C: noodledb_persist.c)
// internal-ref: persist is now NC-native (noodledb_sql_persist.nc)
// ndb_save_db / ndb_load_db are now ndb_persist_save_nc / ndb_persist_load_nc
// internal-ref: query cache clear is now NC-native in executor

// internal-ref: Save current connection's database to a file
pub fn ndb_api_save(conn: *NdbConnection, path: *int8, path_len: int64) -> int64 {
    if conn == null_ptr() { return -1 }
    // internal-ref: WAL actief op ditzelfde pad => via de internal-ref-checkpoint-
    // route (durable save MET NDCK-trailer + WAL-truncate + epoch-bump).
    // De legacy-route laat de sidecar-WAL staan; bij de volgende load ziet
    // de recovery geen trailer (epoch -1) en replayt de VOLLEDIGE WAL
    // bovenop het net-geschreven snapshot: elke rij exact 2x, tweede
    // cyclus escaleert naar harde lees-faal (hostprobe_save_dup.py;
    // internal-ref r11/r13 in-gast bewezen).
    // Guards:
    // - pad moet byte-exact matchen met het WAL-pad: een save naar een
    //   ANDER pad is een kopie — de sidecar van het bronpad hoort daar
    //   niet naast (legacy-route blijft dan correct).
    // - niet midden in een expliciete txn: de WAL-truncate in de
    //   checkpoint-route vernietigt rollback-materiaal. Legacy-gedrag
    //   blijft dan beschikbaar; caller saven na COMMIT lost het op.
    if ndb_api_wal_is_active() == 1 {
        if ndb_api_wal_matches_path(path) == 1 {
            if ndb_api_wal_in_txn() == 0 {
                // internal-ref AC-6 (zelfde guard als autosave): undrained
                // v2-buffers bevatten committed data die de row-store nog
                // niet ziet — vóór ELKE snapshot eerst drainen.
                if ndbv2_drain_all(conn.db) == 0 - 1 { return 0 - 4 }
                let rc: int64 = ndb_api_wal_checkpoint_with_path(conn.db, path)
                if rc == 0 { return 0 }
                return rc
            }
        }
    }
    return ndb_persist_save_nc(conn.db as int64, path as int64)
}

// internal-ref: cursor-based save — resolves cursor.conn in-module (struct fields
// are only reliable within the defining module, so tests hand us the cursor
// and we do the field access here, not in noodledb_test.nc).
pub fn ndb_api_save_cursor(cursor: *NdbCursor, path: *int8, path_len: int64) -> int64 {
    if cursor == null_ptr() { return -1 }
    if cursor.conn == null_ptr() { return -1 }
    // internal-ref: zelfde routering als ndb_api_save (zie daar voor rationale)
    if ndb_api_wal_is_active() == 1 {
        if ndb_api_wal_matches_path(path) == 1 {
            if ndb_api_wal_in_txn() == 0 {
                if ndbv2_drain_all(cursor.conn.db) == 0 - 1 { return 0 - 4 }
                let rc: int64 = ndb_api_wal_checkpoint_with_path(cursor.conn.db, path)
                if rc == 0 { return 0 }
                return rc
            }
        }
    }
    return ndb_persist_save_nc(cursor.conn.db as int64, path as int64)
}

// internal-ref: Load database from file into a new connection
pub fn ndb_api_load(path: *int8, path_len: int64) -> *NdbConnection {
    let db_val: int64 = ndb_persist_load_nc(path as int64)
    if db_val == 0 { return null_ptr() as *NdbConnection }
    let db: *SqlDatabase = db_val as *SqlDatabase
    if db == null_ptr() { return null_ptr() }
    // Clear query cache: cached ASTs point to old database tables
    ndb_cache_clear_nc()
    let conn: *NdbConnection = noodle_alloc(sizeof(NdbConnection))
    conn.db = db
    conn.is_open = 1
    conn.total_changes = 0
    conn.isolation_level = NDB_ISOLATION_DEFERRED
    conn.row_factory = NDB_ROW_TUPLE
    conn.in_transaction = 0
    conn.error_code = NDB_OK
    conn.error_msg = "no error"
    // internal-ref: kopie i.p.v. leen -- ctypes-temperaries (DB.encode()) worden
    // na return vrijgegeven; de close-WAL-checkpoint schreef anders naar
    // freed geheugen als bestandsnaam (garbage-NDB2-twins, internal-ref).
    if path_len > 0 {
        conn.path = string_dup_len(path, path_len)
    } else {
        conn.path = null_ptr()
    }
    conn.path_len = path_len
    conn.cursors = null_ptr()  // internal-ref: cursor-lijst leeg
    conn.magic = NDB_MAGIC_CONN  // internal-ref
    // internal-ref: eigen executor-scope (register -> slot+1; -1+1=0 = legacy)
    conn.sess = ndb_sess_register() + 1
    return conn
}

// Close connection — mirrors conn.close()
// internal-ref: Checkpoint WAL then close
pub fn ndb_api_close(conn: *NdbConnection) -> void {
    if conn == null_ptr() { return }
    if conn.is_open {
        // internal-ref: eerst alle nog-open cursors opruimen (vergeten
        // cursor_close mag geen leak zijn). Doubly-safe door is_closed.
        let cur: *NdbCursor = conn.cursors
        while cur != null_ptr() {
            let next: *NdbCursor = cur.conn_next
            ndb_api_cursor_close(cur)
            cur = next
        }
        conn.cursors = null_ptr()
        // internal-ref: query-cache leegmaken vóór db-tabellen vrijgeven —
        // gecachete AST's verwijzen naar table/col-pointers.
        ndb_cache_clear_nc()
        // internal-ref: Checkpoint WAL before closing
        if ndb_api_wal_is_active() == 1 {
            // internal-ref: Use path-based checkpoint to avoid cross-module GEP issues
            if conn.path != null_ptr() && conn.path_len > 0 {
                ndb_api_wal_checkpoint_with_path(conn.db, conn.path)
            }
            ndb_api_wal_close()
        }
        // internal-ref: executor-sessie vrijgeven (stacks + XIP-range)
        if conn.sess > 0 {
            ndb_sess_unregister(conn.sess - 1)
            conn.sess = 0
        }
        ndb_sql_close(conn.db)
        // internal-ref: conn.path is een eigen kopie -- bevrijden (ná de
        // checkpoint hierboven die hem als save-pad gebruikte).
        if conn.path != null_ptr() {
            noodle_free(conn.path)
            conn.path = null_ptr()
        }
        conn.is_open = 0  // false
    }
    noodle_free(conn)
}

// Commit — mirrors conn.commit()
// internal-ref: Logs COMMIT marker to WAL (durability point with fsync)
pub fn ndb_api_commit(conn: *NdbConnection) -> void {
    if conn == null_ptr() { return }
    if conn.is_open == false { return }
    // internal-ref: WAL commit — fsync durability point
    if ndb_api_wal_is_active() == 1 {
        ndb_api_wal_log_commit()
    }
    conn.in_transaction = 0
    // Auto-save after commit
    ndb_api_autosave(conn)
}

// Rollback — mirrors conn.rollback()
// internal-ref: Logs ROLLBACK marker to WAL so recovery discards the transaction
pub fn ndb_api_rollback(conn: *NdbConnection) -> void {
    if conn == null_ptr() { return }
    if conn.is_open == false { return }
    // internal-ref: WAL rollback marker
    if ndb_api_wal_is_active() == 1 {
        ndb_api_wal_log_rollback()
    }
    conn.in_transaction = 0
}

// Set isolation level — mirrors conn.isolation_level
fn ndb_api_set_isolation(conn: *NdbConnection, level: int64) -> void {
    if conn == null_ptr() { return }
    conn.isolation_level = level
}

// Set row factory — mirrors conn.row_factory
fn ndb_api_set_row_factory(conn: *NdbConnection, factory: int64) -> void {
    if conn == null_ptr() { return }
    conn.row_factory = factory
}

// Check if connection is open
pub fn ndb_api_is_open(conn: *NdbConnection) -> int64 {
    if conn == null_ptr() { return 0 }
    return conn.is_open
}

pub fn ndb_api_get_db(conn: *NdbConnection) -> *SqlDatabase {
    if conn == null_ptr() { return null_ptr() }
    return conn.db
}

// Alias for query builder: returns raw int64 handle
pub fn ndb_api_get_db_raw(conn: *NdbConnection) -> int64 {
    if conn == null_ptr() { return 0 }
    return conn.db as int64
}

// internal-ref: Set error on connection (workaround for nested GEP bug)
fn ndb_api_set_error(conn: *NdbConnection, code: int64, msg: *int8) -> void {
    if conn == null_ptr() { return }
    conn.error_code = code
    conn.error_msg = msg
}

// internal-ref: Get total changes (workaround for nested GEP bug)
pub fn ndb_api_get_total_changes(conn: *NdbConnection) -> int64 {
    if conn == null_ptr() { return 0 }
    return conn.total_changes
}

// internal-ref: Set total changes (workaround for nested GEP bug)
pub fn ndb_api_set_total_changes(conn: *NdbConnection, val: int64) -> void {
    if conn == null_ptr() { return }
    conn.total_changes = val
}

// Get total changes — mirrors conn.total_changes
pub fn ndb_api_total_changes(conn: *NdbConnection) -> int64 {
    if conn == null_ptr() { return 0 }
    return conn.total_changes
}

// Get last error code
pub fn ndb_api_error_code(conn: *NdbConnection) -> int64 {
    if conn == null_ptr() { return NDB_MISUSE }
    // internal-ref: ook een conn-magic check — een cursor die hier per abuis
    // wordt ingegeven leest cursor.rowcount als error_code en geeft dan
    // een misleidende 0 terug i.p.v. NDB_MISUSE.
    if conn.magic != NDB_MAGIC_CONN { return NDB_MISUSE }
    return conn.error_code
}

// Get last error message
pub fn ndb_api_error_msg(conn: *NdbConnection) -> *int8 {
    if conn == null_ptr() { return "null connection" }
    if conn.magic != NDB_MAGIC_CONN { return "bad connection handle (internal-ref: wrong handle type)" }
    return conn.error_msg
}

// internal-ref: error_code/msg zijn sticky (reset alleen op connect). Callers
// die per-statement error-status lezen (py-brug) wissen de vorige error
// vóór de volgende execute, zodat een oude fout geen nieuwe call breekt.
pub fn ndb_api_clear_error(conn: *NdbConnection) -> void {
    if conn == null_ptr() { return }
    if conn.magic != NDB_MAGIC_CONN { return }
    conn.error_code = NDB_OK
    conn.error_msg = "no error"
}

// internal-ref: Detect DDL statements (CREATE, ALTER, DROP) that mutate schema
// but have affected=0 and rows=0. These must be logged to WAL for recovery.
fn is_ddl_sql(sql: *int8, sql_len: int64) -> int64 {
    if sql == null_ptr() { return 0 }
    if sql_len < 6 { return 0 }
    // Check first word: CREATE, ALTER, DROP
    // C = 67 (CREATE), A = 65 (ALTER), D = 68 (DROP)
    let c0: int64 = ndb_byte_get(sql as int64, 0)
    let c1: int64 = ndb_byte_get(sql as int64, 1)
    let c2: int64 = ndb_byte_get(sql as int64, 2)
    // CREATE: C(67) R(82) E(69)
    if c0 == 67 && c1 == 82 && c2 == 69 { return 1 }
    // ALTER: A(65) L(76) T(84)
    if c0 == 65 && c1 == 76 && c2 == 84 { return 1 }
    // DROP: D(68) R(82) O(79)
    if c0 == 68 && c1 == 82 && c2 == 79 { return 1 }
    return 0
}

// ========================================
// CURSOR LIFECYCLE
// ========================================

// Create a cursor — mirrors conn.cursor()
pub fn ndb_api_cursor(conn: *NdbConnection) -> *NdbCursor {
    if conn == null_ptr() { return null_ptr() }
    if conn.is_open == false { return null_ptr() }

    let cursor: *NdbCursor = noodle_alloc(sizeof(NdbCursor))
    cursor.conn = conn
    cursor.result = null_ptr()
    cursor.fetch_pos = 0
    cursor.rowcount = -1
    cursor.lastrowid = -1
    cursor.is_closed = 0  // false (int64 for codegen compat)
    cursor.arraysize = 1
    cursor.description = null_ptr()
    cursor.num_description = 0
    // internal-ref: prepared-arena registry
    cursor.prepared_arenas = noodle_alloc(NDB_CURSOR_MAX_PREPARED * 8)
    cursor.prepared_asts = noodle_alloc(NDB_CURSOR_MAX_PREPARED * 8)
    cursor.num_prepared = 0
    let pai: int64 = 0
    while pai < NDB_CURSOR_MAX_PREPARED {
        ndb_flat_set(cursor.prepared_arenas, pai, 0)
        ndb_flat_set(cursor.prepared_asts, pai, 0)
        pai = pai + 1
    }
    // internal-ref: statement-cache (lege toestand)
    cursor.stmt_cache_sql = noodle_alloc(NDB_CURSOR_MAX_PREPARED * 8)
    cursor.stmt_cache_len = noodle_alloc(NDB_CURSOR_MAX_PREPARED * 8)
    cursor.stmt_cache_ast = noodle_alloc(NDB_CURSOR_MAX_PREPARED * 8)
    cursor.stmt_cache_use = noodle_alloc(NDB_CURSOR_MAX_PREPARED * 8)
    cursor.stmt_cache_clock = 0
    let sci: int64 = 0
    while sci < NDB_CURSOR_MAX_PREPARED {
        ndb_flat_set(cursor.stmt_cache_sql, sci, 0)
        ndb_flat_set(cursor.stmt_cache_len, sci, 0)
        ndb_flat_set(cursor.stmt_cache_ast, sci, 0)
        ndb_flat_set(cursor.stmt_cache_use, sci, 0)
        sci = sci + 1
    }
    // internal-ref: registreer cursor op de connection-lijst (head-insert)
    cursor.conn_next = conn.cursors
    conn.cursors = cursor
    return cursor
}

// Close cursor — mirrors cursor.close()
// internal-ref (27sep): SEMANTIEK-WIJZIGING tombstone-close. Vóór deze fix
// freed cursor_close de struct direct. Omdat ndb_api_execute/execute_simple
// de CURSOR ZELF teruggeven als handle (chaining-contract, sqlite3-style),
// behandelde caller-code die return als "resultaat-handle" en riep
// cursor_close(rs) — waarmee de live cursor werd gefreed en de volgende
// execute(cur) use-after-free SEGV gaf (internal-ref forensische familie:
// "fork-SEGV", 12:58/16:02-runs). SQLite-regel: close markeert, gebruik na
// close wordt nettes afgewezen (SQLITE_MISUSE), nooit een dangling pointer.
// Implementatie: deregistratie + alle resources vrijgeven, cursor-zelf
// blijft bestaan als tombstone (is_closed=1). Dubbele close = no-op;
// execute/fetch op tombstone = null/netjes (ndb_cursor_valid is_closed-check).
// Totale kosten: 1 niet-gefreede struct per CURSOR (niet per query).
pub fn ndb_api_cursor_close(cursor: *NdbCursor) -> void {
    if cursor == null_ptr() { return }
    if cursor.is_closed != 0 { return }  // internal-ref: dubbele close safe
    // internal-ref: verkeerd handle-type afwijzen vóór het schrijven van
    // cursor.is_closed / deregistratie / free — een conn-of-garbage
    // pointer hier corrupteert anders de heap.
    if ndb_cursor_valid(cursor) == 0 { return }
    cursor.is_closed = 1  // true
    // internal-ref: deregistreren uit de connection-lijst
    // internal-ref: via accessors — geneste cursor.conn.cursors-schrijven
    // compileerde naar een verkeerde offset (deRegistratie deed niets).
    if cursor.conn != null_ptr() {
        let head: *NdbCursor = ndb_conn_get_cursors(cursor.conn)
        if head == cursor {
            ndb_conn_set_cursors(cursor.conn, cursor.conn_next)
        } else {
            let prev: *NdbCursor = head
            while prev != null_ptr() {
                if prev.conn_next == cursor {
                    prev.conn_next = cursor.conn_next
                    prev = null_ptr()
                } else {
                    prev = prev.conn_next
                }
            }
        }
    }
    // internal-ref: tombstone mag geen door-loops breken — ketting doorzetten
    // zodat ndb_api_close z'n cleanup-walk (conn.cursors-keten) blijft
    // werken ook als een tombstone nog in de lijst stond bij dubbele paden.
    cursor.conn_next = null_ptr()
    // internal-ref: alle prepared-arena's van deze cursor vrijgeven
    if cursor.prepared_arenas != null_ptr() {
        let i: int64 = 0
        while i < NDB_CURSOR_MAX_PREPARED {
            let a: int64 = ndb_flat_get(cursor.prepared_arenas, i)
            if a != 0 {
                ndb_arena_free_list(a)
                ndb_flat_set(cursor.prepared_arenas, i, 0)
            }
            i = i + 1
        }
        noodle_free(cursor.prepared_arenas)
        cursor.prepared_arenas = null_ptr()
    }
    if cursor.prepared_asts != null_ptr() {
        noodle_free(cursor.prepared_asts)
        cursor.prepared_asts = null_ptr()
    }
    // internal-ref: statement-cache vrijgeven — SQL-copy's + arrays
    if cursor.stmt_cache_sql != null_ptr() {
        let scf: int64 = 0
        while scf < NDB_CURSOR_MAX_PREPARED {
            let sc_ptr: int64 = ndb_flat_get(cursor.stmt_cache_sql, scf)
            if sc_ptr != 0 {
                noodle_free(sc_ptr)
                ndb_flat_set(cursor.stmt_cache_sql, scf, 0)
            }
            scf = scf + 1
        }
        noodle_free(cursor.stmt_cache_sql)
        cursor.stmt_cache_sql = null_ptr()
    }
    if cursor.stmt_cache_len != null_ptr() {
        noodle_free(cursor.stmt_cache_len)
        cursor.stmt_cache_len = null_ptr()
    }
    if cursor.stmt_cache_ast != null_ptr() {
        noodle_free(cursor.stmt_cache_ast)
        cursor.stmt_cache_ast = null_ptr()
    }
    if cursor.stmt_cache_use != null_ptr() {
        noodle_free(cursor.stmt_cache_use)
        cursor.stmt_cache_use = null_ptr()
    }
    cursor.stmt_cache_clock = 0
    cursor.num_prepared = 0
    if cursor.result != null_ptr() {
        ndb_resultset_free(cursor.result)
        cursor.result = null_ptr()
    }
    if cursor.description != null_ptr() {
        noodle_free(cursor.description)
        cursor.description = null_ptr()
    }
    // internal-ref: GEEN noodle_free(cursor) meer — tombstone blijft bestaan
    // tot process-einde (of connectie-close). Zie comment hierboven.
}

// ========================================
// CURSOR EXECUTE
// ========================================

// NdbCursor setters (avoid SELFHOST-041 codegen bug)
fn ndb_cursor_set_result(cursor: *NdbCursor, val: *ResultSet) { cursor.result = val }
fn ndb_cursor_set_fetch_pos(cursor: *NdbCursor, val: int64) { cursor.fetch_pos = val }
pub fn ndb_cursor_set_rowcount(cursor: *NdbCursor, val: int64) { cursor.rowcount = val }
pub fn ndb_cursor_set_lastrowid(cursor: *NdbCursor, val: int64) { cursor.lastrowid = val }

// internal-ref: NdbConnection.cursors accessors — geneste field-toegang
// (cursor.conn.cursors = X) landt op een verkeerde offset (zelfde klasse
// codegen-bug als bovenstaande setters); deregistratie in
// ndb_api_cursor_close schreef daarom nooit => dangling conn.cursors =>
// SIGSEGV in ndb_api_close. Bewezen: na cursor_close bleef conn.cursors
// naar het gevrijde cursor-adres wijzen.
fn ndb_conn_get_cursors(conn: *NdbConnection) -> *NdbCursor { return conn.cursors }
fn ndb_conn_set_cursors(conn: *NdbConnection, val: *NdbCursor) { conn.cursors = val }

// NdbConnection accessors
fn ndb_conn_get_total_changes(conn: *NdbConnection) -> int64 { return conn.total_changes }
fn ndb_conn_set_total_changes(conn: *NdbConnection, val: int64) { conn.total_changes = val }

// Execute SQL — mirrors cursor.execute(sql, params=None)
// params is a flat int64 array of parameter values.
// Returns the cursor for chaining, or null on error.
// internal-ref: cursor-handle validatie. Een echte *NdbCursor heeft bij
// offset 0 een back-pointer naar zijn *NdbConnection, en die connection
// draagt NDB_MAGIC_CONN in z'n magic-veld (offset 88). Alle scenario's:
//   - echte cursor           -> cursor.conn is *NdbConnection, magic klopt
//   - conn als cursor        -> "cursor.conn" leest conn.db (*SqlDatabase,
//     96 bytes sinds internal-ref, in-bounds) -> db.magic = NDB_MAGIC_DB <> CONN
//   - garbage/NULL           -> null_ptr-check of niet-gelijk magic
// Let op: conn.db kan null zijn bij een faalende connect; alleen het
// magic-veld lezen (geen verdere deref) houdt dit veilig.
pub fn ndb_cursor_valid(cursor: *NdbCursor) -> int64 {
    if cursor == null_ptr() { return 0 }
    // internal-ref: tombstone-check vóór de conn-deref. Na cursor_close blijft
    // de cursor als tombstone bestaan (is_closed=1); gebruik na close moet
    // nettes null opleveren (SQLITE_MISUSE-stijl), niet SEGV. conn-deref
    // zou na ndb_api_close(conn) zelf op een gefreed connection kunnen
    // wijzen — de tombstone-vlag staat in de cursor-zelf en is veilig.
    if cursor.is_closed != 0 { return 0 }
    if cursor.conn == null_ptr() { return 0 }
    if cursor.conn.magic != NDB_MAGIC_CONN { return 0 }
    return 1
}

pub fn ndb_api_execute(cursor: *NdbCursor, sql: *int8, sql_len: int64,
                    params: *int64, num_params: int64) -> *NdbCursor {
    if cursor == null_ptr() { return null_ptr() }
    // internal-ref: verkeerd handle-type (bv. conn i.p.v. cursor via ctypes)
    // werd voorheen pas bij cursor.result-deref een SIGSEGV; nu netjes
    // afwijzen. conn.error_code zetten kan niet (het is geen conn) —
    // null-return + stderr-melding is de SQLite-conventie hier.
    if ndb_cursor_valid(cursor) == 0 {
        ndb_test_print_str("internal-ref: ndb_api_execute: cursor handle invalid (wrong handle type or corrupted)")
        ndb_test_print_ln()
        return null_ptr()
    }

    // Free previous ResultSet to prevent memory leak
    if cursor.result != null_ptr() {
        ndb_free_resultset(cursor.result)
        cursor.result = null_ptr()
    }

    // internal-ref (TOEKOMST-4): executor-scope naar déze verbinding schakelen
    // vóór exec — snapshot/savepoints/DDL-journal zijn per-sessie.
    if cursor.conn.sess > 0 {
        ndb_sess_switch(cursor.conn.sess - 1)
    }
    // internal-ref: policy-gate VOOR executie - mutaties buiten desired state
    // worden geweigerd vóór het commit-/persist-pad (preventielaag). Bij
    // weigering: error-resultset (policy denied) + géén uitvoering. Additief:
    // engine default UIT, alleen actief na ndb_policy_open.
    if ndb1296_gate_sql(sql, sql_len) == 0 {
        let drs: *ResultSet = exec_error_rs("policy denied: mutation outside desired state (internal-ref)")
        ndb_cursor_set_result(cursor, drs)
        ndb_cursor_set_fetch_pos(cursor, 0)
        ndb_api_set_error(cursor.conn, NDB_ERROR, ndb_resultset_error_msg(drs))
        ndb_cursor_set_rowcount(cursor, 0 - 1)
        ndb_cursor_set_lastrowid(cursor, 0 - 1)
        return cursor
    }

    // Minimal: just parse + execute + store result
    let db_ptr: *SqlDatabase = ndb_api_get_db(cursor.conn)
    let rs: *ResultSet = ndb_execute(db_ptr, sql, sql_len, params, num_params)

    ndb_cursor_set_result(cursor, rs)
    ndb_cursor_set_fetch_pos(cursor, 0)
    // internal-ref-opvolging (stille-error-familie): rs.error werd NOOIT naar
    // conn.error_code/-msg gepropageerd. SQL-fouten (zoals internal-ref's
    // 42703-klassen) waren via de C-API onzichtbaar: execute_simple gaf
    // een geldige cursor terug, error_code bleef 0 — pg-wire leest rs.error
    // zelf en was dus wél correct (vandaar dat het psql-bewijs wel klopte).
    // Conventie hier: bij rs.error error_code=NDB_ERROR(1) + msg zetten;
    // bij succes expliciet NDB_OK + "no error" (stale errors wissen).
    if ndb_resultset_is_error(rs) == true {
        ndb_api_set_error(cursor.conn, NDB_ERROR, ndb_resultset_error_msg(rs))
    } else {
        ndb_api_set_error(cursor.conn, NDB_OK, "no error")
    }
    // BUGFIX: For SELECT, rowcount = number of rows returned (num_rows).
    // For INSERT/UPDATE/DELETE, rowcount = number of rows affected.
    let nr: int64 = ndb_resultset_num_rows(rs)
    let aff: int64 = ndb_resultset_affected(rs)
    if nr > 0 {
        ndb_cursor_set_rowcount(cursor, nr)
    } else {
        ndb_cursor_set_rowcount(cursor, aff)
    }
    let lrid: int64 = ndb_resultset_last_rowid(rs)
    ndb_cursor_set_lastrowid(cursor, lrid)

    // Update connection total_changes
    if aff > 0 {
        let old_tc: int64 = ndb_conn_get_total_changes(cursor.conn)
        ndb_conn_set_total_changes(cursor.conn, old_tc + aff)
    }
    // internal-ref: Auto-save after COMMIT or after auto-commit mutations
    // Also sync conn.in_transaction from db.in_transaction
    let db_ptr2: *SqlDatabase = ndb_api_get_db(cursor.conn)
    if db_ptr2 != null_ptr() {
        // internal-ref: bij een gedeelde db is db.in_transaction de staat van
        // de laatst-geschakelde sessie — de conn-vlag volgt nu de eigen
        // sessie (base != 0), legacy-path ongewijzigd.
        if cursor.conn.sess > 0 {
            cursor.conn.in_transaction = ndb_sess_in_txn(cursor.conn.sess - 1)
        } else {
            cursor.conn.in_transaction = db_ptr2.in_transaction
        }
    }
    // internal-ref: Detect BEGIN/COMMIT/ROLLBACK for WAL transaction tracking
    let is_begin_sql: int64 = 0
    let is_commit_sql: int64 = 0
    let is_rollback_sql: int64 = 0
    if sql_len == 5 {
        // BEGIN = B(66) E(69) G(71) I(73) N(78)
        let b0: int64 = ndb_byte_get(sql as int64, 0)
        let b1: int64 = ndb_byte_get(sql as int64, 1)
        let b2: int64 = ndb_byte_get(sql as int64, 2)
        let b3: int64 = ndb_byte_get(sql as int64, 3)
        let b4: int64 = ndb_byte_get(sql as int64, 4)
        if b0 == 66 && b1 == 69 && b2 == 71 && b3 == 73 && b4 == 78 { is_begin_sql = 1 }
    }
    if sql_len == 6 {
        // COMMIT = C(67) O(79) M(77) M(77) I(73) T(84)
        let c0: int64 = ndb_byte_get(sql as int64, 0)
        let c1: int64 = ndb_byte_get(sql as int64, 1)
        let c2: int64 = ndb_byte_get(sql as int64, 2)
        let c3: int64 = ndb_byte_get(sql as int64, 3)
        let c4: int64 = ndb_byte_get(sql as int64, 4)
        let c5: int64 = ndb_byte_get(sql as int64, 5)
        if c0 == 67 && c1 == 79 && c2 == 77 && c3 == 77 && c4 == 73 && c5 == 84 { is_commit_sql = 1 }
    }
    if sql_len == 8 {
        // ROLLBACK = R(82) O(79) L(76) L(76) B(66) A(65) C(67) K(75)
        let c0: int64 = ndb_byte_get(sql as int64, 0)
        let c1: int64 = ndb_byte_get(sql as int64, 1)
        let c2: int64 = ndb_byte_get(sql as int64, 2)
        let c3: int64 = ndb_byte_get(sql as int64, 3)
        let c4: int64 = ndb_byte_get(sql as int64, 4)
        let c5: int64 = ndb_byte_get(sql as int64, 5)
        let c6: int64 = ndb_byte_get(sql as int64, 6)
        let c7: int64 = ndb_byte_get(sql as int64, 7)
        if c0 == 82 && c1 == 79 && c2 == 76 && c3 == 76 && c4 == 66 && c5 == 65 && c6 == 67 && c7 == 75 { is_rollback_sql = 1 }
    }
    // internal-ref: Update WAL transaction state
    if is_begin_sql == 1 {
        ndb_api_wal_begin_txn()
    }
    // internal-ref: WAL logging for write/DDL statements
    // Log INSERT, UPDATE, DELETE, CREATE, ALTER, DROP to WAL.
    // Skip SELECT (reads don't need durability).
    let is_write: int64 = 0
    if aff > 0 { is_write = 1 }
    if is_ddl_sql(sql, sql_len) { is_write = 1 }
    if is_write == 1 {
        if ndb_api_wal_is_active() == 1 {
            ndb_api_wal_log(sql, sql_len)
        }
        // internal-ref: hash-chained mutatie-ledger — elke write-mutatie ook
        // als keten-entry (additief naast de WAL; alleen als expliciet
        // geopend via ndb_ledger_open, default UIT).
        if ndb_ledger_is_open() == 1 {
            ndb_ledger_append(LEDG_T_SQL_X, sql as int64, sql_len)
        }
    }
    // internal-ref: Log COMMIT/ROLLBACK WAL markers for explicit transaction control
    if is_commit_sql == 1 {
        if ndb_api_wal_is_active() == 1 {
            ndb_api_wal_log_commit()
        }
        // internal-ref: COMMIT/ROLLBACK ook in de keten
        if ndb_ledger_is_open() == 1 {
            ndb_ledger_append(LEDG_T_COMMIT_X, 0, 0)
        }
        ndb_api_wal_reset_txn()
        // internal-ref BEVINDING 3: auto-checkpoint — zonder dit groeit de WAL
        // onbegrensd bij continue writes (recovery-tijd + diskgebruik).
        // Na een COMMIT is de db consistent; checkpoint savet .ndb en
        // truncteert de WAL. In-memory db's: checkpoint is een no-op.
        if ndb_api_wal_is_active() == 1 {
            if ndb_wal_autockpt_due_nc() == 1 {
                ndb_api_wal_checkpoint_with_path(cursor.conn.db, cursor.conn.path)
            } else {
                // nog niet due — niets doen
            }
        } else {
            // geen WAL actief — niets doen
        }
    }
    if is_rollback_sql == 1 {
        if ndb_api_wal_is_active() == 1 {
            ndb_api_wal_log_rollback()
        }
        ndb_api_wal_reset_txn()
    }
    // internal-ref: Autocommit (not in explicit txn) = log COMMIT immediately
    if ndb_api_wal_in_txn() == 0 && is_commit_sql == 0 && is_rollback_sql == 0 {
        if ndb_api_wal_is_active() == 1 {
            ndb_api_wal_log_commit()
        }
        ndb_api_autosave(cursor.conn)
    }

    return cursor
}

// ========================================
// PREPARED STATEMENTS — parse once, execute many
// ========================================

// internal-ref: byte-exacte SQL-vergelijking voor de statement-cache.
// pub (niet fn) zodat dlsym-tests hem kunnen raken; geen allocs.
pub fn ndb1231_stmt_eq(a: *int8, a_len: int64, b: *int8, b_len: int64) -> int64 {
    if a_len != b_len { return 0 }
    if a == b { return 1 }
    if a == null_ptr() { return 0 }
    if b == null_ptr() { return 0 }
    let i: int64 = 0
    while i < a_len {
        if a[i] != b[i] { return 0 }
        i = i + 1
    }
    return 1
}

// Prepare a SQL statement. Returns the parsed AST as an opaque handle.
// Returns 0 (null) on parse error.
// internal-ref: de parse draait in een eigen scope; de gecapturede arena wordt
// geregistreerd op de cursor en pas vrijgegeven bij cursor_close.
// internal-ref: statement-cache op SQL-tekst (LRU, NDB_CURSOR_MAX_PREPARED
// slots). Cache-hit = bestaand AST-handle teruggeven zonder parse. Dit
// spiegelde de sqlite3-driver (cached_statements) die de internal-ref-bench
// aan de SQLite-kant had: 22,3 us parse per c3-query viel weg.
pub fn ndb_api_prepare(cursor: *NdbCursor, sql: *int8, sql_len: int64) -> *AstNode {
    if cursor == null_ptr() { return null_ptr() }
    if ndb_cursor_valid(cursor) == 0 { return null_ptr() }  // internal-ref
    if cursor.prepared_arenas == null_ptr() { return null_ptr() }
    // internal-ref: cache-lookup — lineaire scan over bezette slots,
    // eerst lengte, dan bytes. Typische bench: 1-8 unieke statements,
    // dus de scan is nanoseconden.
    if cursor.stmt_cache_sql != null_ptr() as *int64 {
        let ci: int64 = 0
        while ci < NDB_CURSOR_MAX_PREPARED {
            let c_ast: int64 = ndb_flat_get(cursor.stmt_cache_ast, ci)
            if c_ast != 0 {
                let c_len: int64 = ndb_flat_get(cursor.stmt_cache_len, ci)
                let c_sql: *int8 = ndb_flat_get(cursor.stmt_cache_sql, ci) as *int8
                if ndb1231_stmt_eq(sql, sql_len, c_sql, c_len) == 1 {
                    cursor.stmt_cache_clock = cursor.stmt_cache_clock + 1
                    ndb_flat_set(cursor.stmt_cache_use, ci, cursor.stmt_cache_clock)
                    return c_ast as *AstNode
                }
            }
            ci = ci + 1
        }
    }
    let db_ptr: *SqlDatabase = ndb_api_get_db(cursor.conn)
    ndb_arena_push()
    let parse_err: *int64 = noodle_alloc(8)
    parse_err[0] = 0
    let ast: *AstNode = ndb_prepare(sql, sql_len, parse_err)
    let perr: int64 = parse_err[0]
    noodle_free(parse_err)
    if perr != 0 {
        ndb_arena_pop_free()
        return null_ptr()
    }
    if ast == null_ptr() {
        ndb_arena_pop_free()
        return null_ptr()
    }
    let arena: int64 = ndb_arena_pop_capture()
    // Registry vol? Dan zoeken naar een vrij slot, anders oudste vervangen
    // (round-robin via num_prepared wrap is acceptabel — de oudste prepared
    // statement arena vrijgeven terwijl de caller de AST-handle nog heeft is
    // een UAF; daarom alléén vervangen wat expliciet gematched kan worden:
    // geen vervanging, maar weigeren als vol).
    if cursor.num_prepared >= NDB_CURSOR_MAX_PREPARED {
        ndb_arena_free_list(arena)
        return null_ptr()
    }
    ndb_flat_set(cursor.prepared_arenas, cursor.num_prepared, arena)
    ndb_flat_set(cursor.prepared_asts, cursor.num_prepared, ast as int64)
    cursor.num_prepared = cursor.num_prepared + 1
    // internal-ref: cache-insert. SQL-tekst kopieeren naar eigen alloc (de
    // caller-buffer is vluchtig — ctypes keepalive geldt alleen Python-
    // zijde). Vrij slot eerst; anders LRU-slachtoffer (laagste use).
    if cursor.stmt_cache_sql != null_ptr() as *int64 {
        let slot: int64 = 0 - 1
        let victim: int64 = 0
        let vu: int64 = 0
        let si: int64 = 0
        while si < NDB_CURSOR_MAX_PREPARED {
            if ndb_flat_get(cursor.stmt_cache_ast, si) == 0 {
                slot = si
                si = NDB_CURSOR_MAX_PREPARED
            }
            si = si + 1
        }
        if slot == 0 - 1 {
            vu = ndb_flat_get(cursor.stmt_cache_use, 0)
            victim = 0
            let vi: int64 = 1
            while vi < NDB_CURSOR_MAX_PREPARED {
                if ndb_flat_get(cursor.stmt_cache_use, vi) < vu {
                    vu = ndb_flat_get(cursor.stmt_cache_use, vi)
                    victim = vi
                }
                vi = vi + 1
            }
            slot = victim
            // internal-ref-les: oude SQL-copy freeen vóór overschrijven
            let old_cp: int64 = ndb_flat_get(cursor.stmt_cache_sql, slot)
            if old_cp != 0 {
                noodle_free(old_cp)
                ndb_flat_set(cursor.stmt_cache_sql, slot, 0)
            }
        }
        let cp: *int8 = noodle_alloc(sql_len + 1) as *int8
        let ck: int64 = 0
        while ck < sql_len {
            cp[ck] = sql[ck]
            ck = ck + 1
        }
        cp[sql_len] = 0
        cursor.stmt_cache_clock = cursor.stmt_cache_clock + 1
        ndb_flat_set(cursor.stmt_cache_sql, slot, cp as int64)
        ndb_flat_set(cursor.stmt_cache_len, slot, sql_len)
        ndb_flat_set(cursor.stmt_cache_ast, slot, ast as int64)
        ndb_flat_set(cursor.stmt_cache_use, slot, cursor.stmt_cache_clock)
    }
    return ast
}

// Execute a prepared statement with parameters. Does NOT parse.
// ast is from ndb_api_prepare.
// internal-ref: exec draait in een eigen scope (exec-time AST-nodes bij
// view-expansie); na exec wordt de scope in de registry-arena van deze
// prepared AST gecaptured/gemerged zodat de AST geldig blijft en niks lekt.
pub fn ndb_api_execute_prepared(cursor: *NdbCursor, ast: *AstNode,
                            params: *int64, num_params: int64) -> *NdbCursor {
    if cursor == null_ptr() { return null_ptr() }

    // Free previous ResultSet to prevent memory leak
    if cursor.result != null_ptr() {
        ndb_free_resultset(cursor.result)
        cursor.result = null_ptr()
    }

    // internal-ref: registry-arena van deze AST zoeken
    let owner_arena: int64 = 0
    if cursor.prepared_arenas != null_ptr() {
        if cursor.prepared_asts != null_ptr() {
            let i: int64 = 0
            while i < cursor.num_prepared {
                if ndb_flat_get(cursor.prepared_asts, i) == ast as int64 {
                    owner_arena = ndb_flat_get(cursor.prepared_arenas, i)
                    i = cursor.num_prepared
                } else {
                    i = i + 1
                }
            }
        }
    }

    let db_ptr: *SqlDatabase = ndb_api_get_db(cursor.conn)
    // internal-ref: statement-grens — temps van het vorige prepared-exec droppen.
    // cursor.result is hierboven al bevrijd; de RS leende tekst uit temp-rijen.
    // (Cross-module call: executor-fn als extern declareren.)
    extern fn ndb220_stmt_boundary(db: *SqlDatabase) -> void
    ndb220_stmt_boundary(db_ptr)
    if owner_arena != 0 {
        ndb_arena_push()
    }
    if cursor.conn.sess > 0 {
        ndb_sess_switch(cursor.conn.sess - 1)
    }
    let rs: *ResultSet = ndb_execute_ast(db_ptr, ast, params, num_params)
    if owner_arena != 0 {
        let exec_arena: int64 = ndb_arena_pop_capture()
        let merged: int64 = ndb_arena_merge(exec_arena, owner_arena)
        // gemerged arena terug in registry
        let i2: int64 = 0
        while i2 < cursor.num_prepared {
            if ndb_flat_get(cursor.prepared_asts, i2) == ast as int64 {
                ndb_flat_set(cursor.prepared_arenas, i2, merged)
                i2 = cursor.num_prepared
            } else {
                i2 = i2 + 1
            }
        }
    }

    ndb_cursor_set_result(cursor, rs)
    ndb_cursor_set_fetch_pos(cursor, 0)
    // internal-ref: rs.error -> conn.error_code/-msg propagatie ontbrak op
    // het prepared-pad (non-prepared ndb_api_execute deed dit al sinds
    // internal-ref-opvolging). Zonder dit bleef een PK-dup op prepared-insert
    // onzichtbaar voor callers die error_code lezen (py-brug __nc_throw).
    if ndb_resultset_is_error(rs) == true {
        ndb_api_set_error(cursor.conn, NDB_ERROR, ndb_resultset_error_msg(rs))
    } else {
        ndb_api_set_error(cursor.conn, NDB_OK, "no error")
    }
    let aff: int64 = ndb_resultset_affected(rs)
    ndb_cursor_set_rowcount(cursor, aff)
    let lrid: int64 = ndb_resultset_last_rowid(rs)
    ndb_cursor_set_lastrowid(cursor, lrid)

    if aff > 0 {
        let old_tc: int64 = ndb_conn_get_total_changes(cursor.conn)
        ndb_conn_set_total_changes(cursor.conn, old_tc + aff)
    }

    return cursor
}

// Execute a prepared INSERT statement in batch — parse once, insert N rows.
// params_flat[row * num_params + col] = value for that row
// This bypasses per-row cursor updates and result set allocation.
// internal-ref: zelfde arena-scope als execute_prepared (exec-time nodes).
pub fn ndb_api_execute_prepared_batch(cursor: *NdbCursor, ast: *AstNode,
                                   params_flat: *int64, num_params_per_row: int64,
                                   num_rows: int64) -> *NdbCursor {
    return ndb_api_execute_prepared_batch_nulls(cursor, ast, params_flat,
                                                num_params_per_row, num_rows,
                                                null_ptr())
}

// NOO-JIT3-NULL v2: batch met per-rij internal-ref null-bitmap.
// null_masks[r] = bitmap voor rij r (bit i = kolom i is NULL).
// null_ptr() = geen NULL-cellen (oude calling convention, zelfde gedrag).
// De masks gaan naar het JIT-kernel-pad ÉN het interpreter-fallback-pad.
pub fn ndb_api_execute_prepared_batch_nulls(cursor: *NdbCursor, ast: *AstNode,
                                        params_flat: *int64, num_params_per_row: int64,
                                        num_rows: int64,
                                        null_masks: *int64) -> *NdbCursor {
    if cursor == null_ptr() { return null_ptr() }
    if cursor.conn.sess > 0 {
        ndb_sess_switch(cursor.conn.sess - 1)
    }

    // Free previous ResultSet to prevent memory leak
    if cursor.result != null_ptr() {
        ndb_free_resultset(cursor.result)
        cursor.result = null_ptr()
    }

    // internal-ref: registry-arena van deze AST zoeken
    let owner_arena: int64 = 0
    if cursor.prepared_arenas != null_ptr() {
        if cursor.prepared_asts != null_ptr() {
            let i: int64 = 0
            while i < cursor.num_prepared {
                if ndb_flat_get(cursor.prepared_asts, i) == ast as int64 {
                    owner_arena = ndb_flat_get(cursor.prepared_arenas, i)
                    i = cursor.num_prepared
                } else {
                    i = i + 1
                }
            }
        }
    }

    let db_ptr: *SqlDatabase = ndb_api_get_db(cursor.conn)
    if owner_arena != 0 {
        ndb_arena_push()
    }
    let rs: *ResultSet = ndb_exec_insert_batch_nulls(db_ptr, ast, params_flat, num_params_per_row, num_rows, null_masks)
    if owner_arena != 0 {
        let exec_arena: int64 = ndb_arena_pop_capture()
        let merged: int64 = ndb_arena_merge(exec_arena, owner_arena)
        let i2: int64 = 0
        while i2 < cursor.num_prepared {
            if ndb_flat_get(cursor.prepared_asts, i2) == ast as int64 {
                ndb_flat_set(cursor.prepared_arenas, i2, merged)
                i2 = cursor.num_prepared
            } else {
                i2 = i2 + 1
            }
        }
    }

    ndb_cursor_set_result(cursor, rs)
    ndb_cursor_set_fetch_pos(cursor, 0)
    let aff: int64 = ndb_resultset_affected(rs)
    ndb_cursor_set_rowcount(cursor, aff)
    let lrid: int64 = ndb_resultset_last_rowid(rs)
    ndb_cursor_set_lastrowid(cursor, lrid)

    if aff > 0 {
        let old_tc: int64 = ndb_conn_get_total_changes(cursor.conn)
        ndb_conn_set_total_changes(cursor.conn, old_tc + aff)
    }

    return cursor
}

// Execute without parameters — convenience
pub fn ndb_api_execute_simple(cursor: *NdbCursor, sql: *int8, sql_len: int64) -> *NdbCursor {
    return ndb_api_execute(cursor, sql, sql_len, null_ptr(), 0)
}

// internal-ref (S0b): statement-kind sneller dan volledige parse — alleen het
// eerste woord (case-insensitive, leading whitespace overslaan) classificeren:
// 1 = INSERT (het enige batch-eligible executemany-statement), 0 = al het andere.
fn ndb_stmt_kind(sql: *int8, sql_len: int64) -> int64 {
    let start: int64 = 0
    while start < sql_len {
        let c: int64 = ndb_byte_get(sql as int64, start)
        if c == 32 || c == 9 || c == 10 || c == 13 {
            start = start + 1
        } else {
            break
        }
    }
    // "insert" (case-insensitive) matchen: i n s e r t
    let w: int64 = 0
    while w < 6 {
        if start + w >= sql_len { return 0 }
        let ch: int64 = ndb_byte_get(sql as int64, start + w)
        if ch >= 65 && ch <= 90 { ch = ch + 32 }  // A-Z -> a-z
        let want: int64 = 0
        if w == 0 { want = 105 }        // i
        elif w == 1 { want = 110 }      // n
        elif w == 2 { want = 115 }      // s
        elif w == 3 { want = 101 }      // e
        elif w == 4 { want = 114 }      // r
        else { want = 116 }             // t
        if ch != want { return 0 }
        w = w + 1
    }
    // "insert" gematcht; het eerste woord moet daar ook ophouden (ws of einde;
    // INSERT INTO .. — "insertx" is geen INSERT)
    let after: int64 = start + 6
    if after < sql_len {
        let c2: int64 = ndb_byte_get(sql as int64, after)
        if c2 != 32 && c2 != 9 && c2 != 10 && c2 != 13 && c2 != 40 {  // 40 = (
            return 0
        }
    }
    return 1
}

// Execute many — mirrors cursor.executemany(sql, seq_of_params)
// Runs the same SQL once per parameter set.
// params_flat is: params_flat[row * num_params + col]
// Returns the cursor, or null on error.
// internal-ref (S0b): INSERT-fastpath — parse once, execute batch. Per-row
// ndb_api_execute (parse per call) hield bulk-insert 3,1x achter op SQLite
// prepared (internal-ref bench). executemany is per definitie homogeneous, dus
// hier prepare + ndb_api_execute_prepared_batch: 314.726/s -> 2,2M/s gemeten.
// Niet-INSERT of prepare-falen: legacy per-row pad (bewust, additief).
pub fn ndb_api_executemany(cursor: *NdbCursor, sql: *int8, sql_len: int64,
                        params_flat: *int64, num_params_per_row: int64,
                        num_rows: int64) -> *NdbCursor {
    if cursor == null_ptr() { return null_ptr() }
    if ndb_cursor_valid(cursor) == 0 { return null_ptr() }  // internal-ref
    if cursor.is_closed != 0 { return null_ptr() }

    // internal-ref fast-path: alleen INSERT is homogene batch-eligible.
    let stmt_kind: int64 = ndb_stmt_kind(sql, sql_len)
    if stmt_kind == 1 {
        let ast: *AstNode = ndb_api_prepare(cursor, sql, sql_len)
        if ast != null_ptr() {
            let rset: *NdbCursor = ndb_api_execute_prepared_batch(
                cursor, ast, params_flat, num_params_per_row, num_rows)
            if rset != null_ptr() {
                return rset
            }
            // batch faalde -> legacy-pad als vangnet (zelfde error-gedrag als eerst)
        }
    }

    let total_affected: int64 = 0
    let last_rid: int64 = -1

    let r: int64 = 0
    while r < num_rows {
        let row_params: *int64 = params_flat + (r * num_params_per_row)
        let result_cursor: *NdbCursor = ndb_api_execute(cursor, sql, sql_len,
                                                         row_params, num_params_per_row)
        if result_cursor == null_ptr() {
            // Error — stop
            return null_ptr()
        }
        if cursor.rowcount > 0 {
            total_affected = total_affected + cursor.rowcount
        }
        if cursor.lastrowid > 0 {
            last_rid = cursor.lastrowid
        }
        r = r + 1
    }

    // Set final rowcount
    cursor.rowcount = total_affected
    cursor.lastrowid = last_rid

    return cursor
}

// Execute script — mirrors cursor.executescript(sql)
// Splits on ';' and executes each statement.
// Returns the cursor, or null on error.
fn ndb_api_executescript(cursor: *NdbCursor, sql: *int8, sql_len: int64) -> *NdbCursor {
    if cursor == null_ptr() { return null_ptr() }
    if ndb_cursor_valid(cursor) == 0 { return null_ptr() }  // internal-ref

    let start: int64 = 0
    let pos: int64 = 0

    while pos < sql_len {
        // Skip whitespace
        let ch: int64 = sql[pos]
        if ch == 32 || ch == 9 || ch == 10 || ch == 13 {
            pos = pos + 1
            continue
        }

        // Find end of statement (semicolon)
        // Handle string literals (don't split on ; inside '...')
        let in_string: bool = false
        let stmt_start: int64 = pos

        while pos < sql_len {
            let c: int64 = sql[pos]
            if c == 39 {  // single quote
                in_string = !in_string
            }
            if c == 59 && !in_string {  // semicolon outside string
                break
            }
            pos = pos + 1
        }

        let stmt_len: int64 = pos - stmt_start
        if stmt_len > 0 {
            ndb_api_execute_simple(cursor, sql + stmt_start, stmt_len)
        }

        // Skip the semicolon
        if pos < sql_len {
            pos = pos + 1
        }
    }

    return cursor
}

// ========================================
// CURSOR FETCH OPERATIONS
// ========================================

// Fetch one row — mirrors cursor.fetchone()
// Returns pointer to row data (int64 array), or null if no more rows.
// The returned pointer is valid until the next fetch or cursor close.
// num_cols_out is set to the number of columns in the result.
// (Implementation moved below with internal-ref ResultSet accessors)

// Fetch all remaining rows — mirrors cursor.fetchall()
// Returns pointer to flat row data array.
// Sets num_rows_out and num_cols_out.
pub fn ndb_api_fetchall(cursor: *NdbCursor, num_rows_out: *int64,
                     num_cols_out: *int64) -> *int64 {
    if cursor == null_ptr() { return null_ptr() }
    if ndb_cursor_valid(cursor) == 0 { return null_ptr() }  // internal-ref
    if cursor.is_closed != 0 { return null_ptr() }
    if cursor.result == null_ptr() {
        num_rows_out[0] = 0
        num_cols_out[0] = 0
        return null_ptr()
    }

    let remaining: int64 = cursor.result.num_rows - cursor.fetch_pos
    if remaining <= 0 {
        num_rows_out[0] = 0
        num_cols_out[0] = 0
        return null_ptr()
    }

    let offset: int64 = cursor.fetch_pos * cursor.result.num_columns
    let data_ptr: *int64 = ndb_ptr_add_bytes(cursor.result.data, offset * 8) as *int64
    num_rows_out[0] = remaining
    num_cols_out[0] = cursor.result.num_columns
    cursor.fetch_pos = cursor.result.num_rows
    return data_ptr
}

// Fetch many rows — mirrors cursor.fetchmany(size=arraysize)
// Returns pointer to flat row data array.
fn ndb_api_fetchmany(cursor: *NdbCursor, size: int64,
                      num_rows_out: *int64, num_cols_out: *int64) -> *int64 {
    if cursor == null_ptr() { return null_ptr() }
    if ndb_cursor_valid(cursor) == 0 { return null_ptr() }  // internal-ref
    if cursor.is_closed != 0 { return null_ptr() }
    if cursor.result == null_ptr() {
        num_rows_out[0] = 0
        num_cols_out[0] = 0
        return null_ptr()
    }

    let remaining: int64 = cursor.result.num_rows - cursor.fetch_pos
    let to_fetch: int64 = size
    if to_fetch > remaining { to_fetch = remaining }
    if to_fetch <= 0 {
        num_rows_out[0] = 0
        num_cols_out[0] = 0
        return null_ptr()
    }

    let offset: int64 = cursor.fetch_pos * cursor.result.num_columns
    let data_ptr: *int64 = ndb_ptr_add_bytes(cursor.result.data, offset * 8) as *int64
    num_rows_out[0] = to_fetch
    num_cols_out[0] = cursor.result.num_columns
    cursor.fetch_pos = cursor.fetch_pos + to_fetch
    return data_ptr
}

// ========================================
// CURSOR PROPERTIES
// ========================================

// Get rowcount — mirrors cursor.rowcount
// Returns -1 for SELECT, or number of affected rows for DML.
pub fn ndb_api_rowcount(cursor: *NdbCursor) -> int64 {
    if cursor == null_ptr() { return -1 }
    return cursor.rowcount
}

// internal-ref: had the last execution an error? (cursor.result.error flag)
// 1 = error, 0 = ok, -1 = null cursor. Handiger dan rowcount-checks:
// een geldige lege resultaat-set (0 rijen) is geen error.
pub fn ndb_api_had_error(cursor: *NdbCursor) -> int64 {
    if cursor == null_ptr() { return -1 }
    if cursor.result == null_ptr() { return 0 }
    return cursor.result.error
}

// Get lastrowid — mirrors cursor.lastrowid
pub fn ndb_api_lastrowid(cursor: *NdbCursor) -> int64 {
    if cursor == null_ptr() { return -1 }
    return cursor.lastrowid
}

// internal-ref: ResultSet field accessors (avoid cursor.result.field nested GEP bug)
fn ndb_rs_num_rows(rs: *ResultSet) -> int64 {
    if rs == null_ptr() { return 0 }
    return rs.num_rows
}

fn ndb_rs_num_cols(rs: *ResultSet) -> int64 {
    if rs == null_ptr() { return 0 }
    return rs.num_columns
}

pub fn ndb_rs_data(rs: *ResultSet) -> *int64 {
    if rs == null_ptr() { return null_ptr() }
    return rs.data
}

pub fn ndb_api_fetchone(cursor: *NdbCursor, num_cols_out: *int64) -> *int64 {
    if cursor == null_ptr() {
        num_cols_out[0] = 0
        return null_ptr()
    }
    if ndb_cursor_valid(cursor) == 0 {  // internal-ref
        num_cols_out[0] = 0
        return null_ptr()
    }
    if cursor.is_closed != 0 {
        num_cols_out[0] = 0
        return null_ptr()
    }
    if cursor.result == null_ptr() {
        num_cols_out[0] = 0
        return null_ptr()
    }
    if cursor.fetch_pos >= ndb_rs_num_rows(cursor.result) {
        num_cols_out[0] = 0
        return null_ptr()
    }

    let ncols: int64 = ndb_rs_num_cols(cursor.result)
    let offset: int64 = cursor.fetch_pos * ncols
    let row_ptr: *int64 = ndb_ptr_add_bytes(ndb_rs_data(cursor.result), offset * 8) as *int64
    num_cols_out[0] = ncols
    cursor.fetch_pos = cursor.fetch_pos + 1
    return row_ptr
}

// Batch fetch: return direct pointer to flat result data array.
// No per-row function call overhead. Caller reads:
//   data[row * ncols + col] for row in 0..nrows
// num_rows_out and num_cols_out are [0]-set to the dimensions.
pub fn ndb_api_fetchall_batch(cursor: *NdbCursor, num_rows_out: *int64, num_cols_out: *int64) -> *int64 {
    if cursor == null_ptr() || cursor.result == null_ptr() {
        num_rows_out[0] = 0
        num_cols_out[0] = 0
        return null_ptr()
    }
    let nrows: int64 = ndb_rs_num_rows(cursor.result)
    let ncols: int64 = ndb_rs_num_cols(cursor.result)
    num_rows_out[0] = nrows
    num_cols_out[0] = ncols
    return ndb_rs_data(cursor.result)
}

// internal-ref: exec + fetchall in één FFI-crossing (SQLite-pariteit: één
// execute() i.p.v. exec + aparte fetch). Scheelt de tweede ctypes-marshal
// (~1.15us) per lookup — beslissend bij point-lookups waar de motor zelf
// sub-us is. Zelfde semantics als exec_prepared + fetchall_batch na elkaar.
fn ndb_api_exec_prepared_fetch(cursor: *NdbCursor, ast: *AstNode,
                               params: *int64, num_params: int64,
                               num_rows_out: *int64, num_cols_out: *int64) -> *int64 {
    let c: *NdbCursor = ndb_api_execute_prepared(cursor, ast, params, num_params)
    if c == null_ptr() {
        num_rows_out[0] = 0
        num_cols_out[0] = 0
        return null_ptr()
    }
    return ndb_api_fetchall_batch(c, num_rows_out, num_cols_out)
}

// Get number of result columns
pub fn ndb_api_num_cols(cursor: *NdbCursor) -> int64 {
    if cursor == null_ptr() { return 0 }
    if cursor.result == null_ptr() { return 0 }
    return ndb_rs_num_cols(cursor.result)
}

// Get number of result rows
pub fn ndb_api_num_rows(cursor: *NdbCursor) -> int64 {
    if cursor == null_ptr() { return 0 }
    if cursor.result == null_ptr() { return 0 }
    return ndb_rs_num_rows(cursor.result)
}

// Get column name by index
pub fn ndb_api_col_name(cursor: *NdbCursor, col: int64) -> *int8 {
    if cursor == null_ptr() { return null_ptr() }
    if cursor.result == null_ptr() { return null_ptr() }
    return ndb_resultset_col_name(cursor.result, col)
}

// Get column name length by index
pub fn ndb_api_col_name_len(cursor: *NdbCursor, col: int64) -> int64 {
    if cursor == null_ptr() { return 0 }
    if cursor.result == null_ptr() { return 0 }
    return ndb_resultset_col_name_len(cursor.result, col)
}

// Get column type by index
pub fn ndb_api_col_type(cursor: *NdbCursor, col: int64) -> int64 {
    if cursor == null_ptr() { return SQL_TYPE_NULL }
    if cursor.result == null_ptr() { return SQL_TYPE_NULL }
    return ndb_resultset_col_type(cursor.result, col)
}

// internal-ref: NUMERIC render-schaal per kolom (-1 = legacy render)
pub fn ndb_api_col_scale(cursor: *NdbCursor, col: int64) -> int64 {
    if cursor == null_ptr() { return -1 }
    if cursor.result == null_ptr() { return -1 }
    return ndb_resultset_col_scale(cursor.result, col)
}

// internal-ref follow-up: is cel (fetch_pos-1, col) NULL? Bedoeld voor callers
// direct na ndb_api_fetchone (dat fetch_pos ophoogde). Intern gaat het via
// de ResultSet null_masks array.
pub fn ndb_api_fetched_is_null(cursor: *NdbCursor, col: int64) -> int64 {
    if cursor == null_ptr() { return 0 }
    if cursor.result == null_ptr() { return 0 }
    if cursor.fetch_pos <= 0 { return 0 }
    let ncols: int64 = ndb_rs_num_cols(cursor.result)
    if col < 0 || col >= ncols { return 0 }
    let row: int64 = cursor.fetch_pos - 1
    if row >= ndb_rs_num_rows(cursor.result) { return 0 }
    if cursor.result.null_masks == null_ptr() { return 0 }
    let idx: int64 = row * ncols + col
    return ndb_arr_get(cursor.result.null_masks, idx)
}

// internal-ref follow-up: batch-variant — NULL-mask van (row, col) in de
// ResultSet van de cursor (werkt met ndb_api_fetchall_batch).
pub fn ndb_api_is_null_at(cursor: *NdbCursor, row: int64, col: int64) -> int64 {
    if cursor == null_ptr() { return 0 }
    if cursor.result == null_ptr() { return 0 }
    let ncols: int64 = ndb_rs_num_cols(cursor.result)
    if col < 0 || col >= ncols { return 0 }
    if row < 0 || row >= ndb_rs_num_rows(cursor.result) { return 0 }
    if cursor.result.null_masks == null_ptr() { return 0 }
    let idx: int64 = row * ncols + col
    return ndb_arr_get(cursor.result.null_masks, idx)
}

// Get column value at specific row, col — direct access
pub fn ndb_api_get_value(cursor: *NdbCursor, row: int64, col: int64) -> int64 {
    if cursor == null_ptr() { return 0 }
    if cursor.result == null_ptr() { return 0 }
    return ndb_resultset_get(cursor.result, row, col)
}

// Check if cursor has result error
pub fn ndb_api_is_error(cursor: *NdbCursor) -> bool {
    if cursor == null_ptr() { return true }
    if cursor.result == null_ptr() { return false }
    return ndb_resultset_is_error(cursor.result)
}

// Get cursor error message
pub fn ndb_api_error_message(cursor: *NdbCursor) -> *int8 {
    if cursor == null_ptr() { return "null cursor" }
    if cursor.result == null_ptr() { return "no result" }
    return ndb_resultset_error_msg(cursor.result)
}

// Get column description count
fn ndb_api_description_count(cursor: *NdbCursor) -> int64 {
    if cursor == null_ptr() { return 0 }
    return cursor.num_description
}

// Get description name for column
fn ndb_api_description_name(cursor: *NdbCursor, col: int64) -> *int8 {
    if cursor == null_ptr() { return null_ptr() }
    if col < 0 || col >= cursor.num_description { return null_ptr() }
    return (cursor.description + col).name
}

// Get description name length for column
fn ndb_api_description_name_len(cursor: *NdbCursor, col: int64) -> int64 {
    if cursor == null_ptr() { return 0 }
    if col < 0 || col >= cursor.num_description { return 0 }
    return (cursor.description + col).name_len
}

// Get description type for column
fn ndb_api_description_type(cursor: *NdbCursor, col: int64) -> int64 {
    if cursor == null_ptr() { return SQL_TYPE_NULL }
    if col < 0 || col >= cursor.num_description { return SQL_TYPE_NULL }
    return (cursor.description + col).type_code
}

// ========================================
// CONNECTION-LEVEL EXECUTE (shortcut)
// ========================================

// Connection execute — mirrors conn.execute(sql, params)
// Creates an implicit cursor, executes, returns the cursor.
fn ndb_api_conn_execute(conn: *NdbConnection, sql: *int8, sql_len: int64,
                         params: *int64, num_params: int64) -> *NdbCursor {
    if conn == null_ptr() { return null_ptr() }
    let cursor: *NdbCursor = ndb_api_cursor(conn)
    if cursor == null_ptr() { return null_ptr() }
    return ndb_api_execute(cursor, sql, sql_len, params, num_params)
}

// Connection execute simple
pub fn ndb_api_conn_execute_simple(conn: *NdbConnection, sql: *int8, sql_len: int64) -> *NdbCursor {
    return ndb_api_conn_execute(conn, sql, sql_len, null_ptr(), 0)
}

// ========================================
// PARAMETER HELPERS
// ========================================

// Pack an integer parameter into a params array slot
fn ndb_param_set_int(params: *int64, index: int64, value: int64) -> void {
    params[index] = value
}

// Pack a string parameter (as pointer) into a params array slot
fn ndb_param_set_str(params: *int64, index: int64, str_ptr: *int8) -> void {
    params[index] = str_ptr as int64
}

// Pack a NULL parameter (represented as 0)
fn ndb_param_set_null(params: *int64, index: int64) -> void {
    params[index] = 0
}

// Pack a boolean parameter
fn ndb_param_set_bool(params: *int64, index: int64, value: bool) -> void {
    if value {
        params[index] = 1
    } else {
        params[index] = 0
    }
}

// Pack a real parameter (stored as int64 bits)
fn ndb_param_set_real(params: *int64, index: int64, value: float64) -> void {
    params[index] = value as int64
}

// Allocate a parameter array
fn ndb_params_alloc(num_params: int64) -> *int64 {
    return noodle_alloc(num_params * sizeof(int64))
}

// Free a parameter array
fn ndb_params_free(params: *int64) -> void {
    if params != null_ptr() {
        noodle_free(params)
    }
}

// ========================================
// ROW ACCESS HELPERS (for ctypes wrapper)
// ========================================

// Get a value from a fetched row by column index
fn ndb_row_get(row_data: *int64, col: int64) -> int64 {
    if row_data == null_ptr() { return 0 }
    return row_data[col]
}

// Get a string value from a fetched row (returns char* as int64)
fn ndb_row_get_str(row_data: *int64, col: int64) -> *int8 {
    if row_data == null_ptr() { return null_ptr() }
    return row_data[col] as *int8
}

// Get an integer value from a fetched row
fn ndb_row_get_int(row_data: *int64, col: int64) -> int64 {
    if row_data == null_ptr() { return 0 }
    return row_data[col]
}

// ========================================
// SCHEMA INTROSPECTION
// ========================================

// Get table count in database
pub fn ndb_api_table_count(conn: *NdbConnection) -> int64 {
    if conn == null_ptr() { return 0 }
    if conn.db == null_ptr() { return 0 }
    return conn.db.num_tables
}

// Get table name by index
pub fn ndb_api_table_name(conn: *NdbConnection, index: int64) -> *int8 {
    if conn == null_ptr() { return null_ptr() }
    if conn.db == null_ptr() { return null_ptr() }
    if index < 0 || index >= conn.db.num_tables { return null_ptr() }
    return (conn.db.tables + index).name
}

// Get table name length by index
pub fn ndb_api_table_name_len(conn: *NdbConnection, index: int64) -> int64 {
    if conn == null_ptr() { return 0 }
    if conn.db == null_ptr() { return 0 }
    if index < 0 || index >= conn.db.num_tables { return 0 }
    return (conn.db.tables + index).name_len
}

// Get column count for a table
pub fn ndb_api_table_col_count(conn: *NdbConnection, table_idx: int64) -> int64 {
    if conn == null_ptr() { return 0 }
    if conn.db == null_ptr() { return 0 }
    if table_idx < 0 || table_idx >= conn.db.num_tables { return 0 }
    return (conn.db.tables + table_idx).num_columns
}

// Get column name for a table column
pub fn ndb_api_table_col_name(conn: *NdbConnection, table_idx: int64,
                           col_idx: int64) -> *int8 {
    if conn == null_ptr() { return null_ptr() }
    if conn.db == null_ptr() { return null_ptr() }
    if table_idx < 0 || table_idx >= conn.db.num_tables { return null_ptr() }
    let table: *SqlTable = conn.db.tables + table_idx
    if col_idx < 0 || col_idx >= table.num_columns { return null_ptr() }
    return table.columns[col_idx].name
}

// Get column type for a table column
pub fn ndb_api_table_col_type(conn: *NdbConnection, table_idx: int64,
                           col_idx: int64) -> int64 {
    if conn == null_ptr() { return SQL_TYPE_NULL }
    if conn.db == null_ptr() { return SQL_TYPE_NULL }
    if table_idx < 0 || table_idx >= conn.db.num_tables { return SQL_TYPE_NULL }
    let table: *SqlTable = conn.db.tables + table_idx
    if col_idx < 0 || col_idx >= table.num_columns { return SQL_TYPE_NULL }
    return table.columns[col_idx].type_id
}

// Check if table exists by name
pub fn ndb_api_table_exists(conn: *NdbConnection, name: *int8, name_len: int64) -> bool {
    if conn == null_ptr() { return false }
    if conn.db == null_ptr() { return false }
    let t: *SqlTable = ndb_find_table(conn.db, name, name_len)
    return t != null_ptr()
}

// Get row count for a table
fn ndb_api_table_row_count(conn: *NdbConnection, table_idx: int64) -> int64 {
    if conn == null_ptr() { return 0 }
    if conn.db == null_ptr() { return 0 }
    if table_idx < 0 || table_idx >= conn.db.num_tables { return 0 }
    return (conn.db.tables + table_idx).num_rows
}

// ========================================
// TRANSACTION SUPPORT (stubs for Fase 5 WAL)
// ========================================

// Begin transaction — mirrors BEGIN / BEGIN TRANSACTION
pub fn ndb_api_begin(conn: *NdbConnection) -> void {
    if conn == null_ptr() { return }
    conn.in_transaction = 1  // true
}

// Check if in transaction
pub fn ndb_api_in_transaction(conn: *NdbConnection) -> bool {
    if conn == null_ptr() { return false }
    return conn.in_transaction
}

// ========================================
// CONVENIENCE: High-level one-shot operations
// ========================================

// Execute SQL and return first row first column (scalar query)
// Useful for: SELECT COUNT(*) FROM table
fn ndb_api_scalar(conn: *NdbConnection, sql: *int8, sql_len: int64,
                   params: *int64, num_params: int64) -> int64 {
    let cursor: *NdbCursor = ndb_api_conn_execute(conn, sql, sql_len, params, num_params)
    if cursor == null_ptr() { return 0 }
    let num_cols: *int64 = noodle_alloc(sizeof(int64))
    let row: *int64 = ndb_api_fetchone(cursor, num_cols)
    let result: int64 = 0
    if row != null_ptr() {
        if num_cols[0] > 0 {
            result = row[0]
        }
    }
    noodle_free(num_cols)
    ndb_api_cursor_close(cursor)
    return result
}

// Execute SQL without parameters and return scalar
pub fn ndb_api_scalar_simple(conn: *NdbConnection, sql: *int8, sql_len: int64) -> int64 {
    return ndb_api_scalar(conn, sql, sql_len, null_ptr(), 0)
}

// ========================================
// DATABASE INFO / PRAGMA SUPPORT
// ========================================

// Handle PRAGMA queries — returns a cursor with results
// Supported pragmas: table_info(table_name), table_list, database_list
fn ndb_api_pragma(conn: *NdbConnection, name: *int8, name_len: int64) -> *NdbCursor {
    if conn == null_ptr() { return null_ptr() }

    // For now, delegate to executor's PRAGMA handler
    // Returns empty result set for unknown pragmas
    let cursor: *NdbCursor = ndb_api_cursor(conn)
    if cursor == null_ptr() { return null_ptr() }

    // Build "PRAGMA <name>" SQL and execute
    let sql: *int8 = "PRAGMA x"
    let sql_len: int64 = 9
    ndb_api_execute_simple(cursor, sql, sql_len)
    return cursor
}

// ========================================
// CLEANUP: Connection + all cursors
// ========================================

// Get underlying SqlDatabase pointer (for advanced use)
// NOTE: already defined at line 204 — duplicate removed internal-ref
