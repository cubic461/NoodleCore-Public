// noodledb_autoix.nc — internal-ref: Auto-indexing (query pattern detection)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Query-pattern tracker: logt WHERE col OP literal patronen, telt gebruik
// per (table, col, op), verhuurt suggesties voor CREATE INDEX en detecteert
// ongebruikte indexen (voor DROP INDEX advies).
//
// Gebruik:
//   PRAGMA auto_index = 1        -- tracking aan (advies-mode)
//   PRAGMA auto_index = 2        -- tracking + auto-apply (threshold)
//   ... queries met WHERE col = x ...
//   PRAGMA auto_index_suggest    -- beste kandidaat als resultset
//   ndb_autoix_count()           -- aantal gepatroneerde (table,col,op) entries
//   ndb_autoix_get(i, out_buf)   -- entry i: [table_ptr, col_idx, op, count, last_used]
//   PRAGMA auto_index = 0        -- uit (geen tracking)
//
// Design notes:
//   - Executor hookt in SELECT/UPDATE/DELETE WHERE-paden (alleen als enabled).
//   - Counters groeien monoton; decay = halveren bij PRAGMA auto_index_decay
//     (voorkomt eenmalige queries die indexen "stelen").
//   - Cross-module veilig: int64 handles, geen struct pointers gedeeld.
//   - Index usage: executor roept ndb_autoix_index_touch(table_ptr, col_idx)
//     bij index fast-path hit; ndb_autoix_unused_*() geeft lang-ongebruikte.
//
// Alle functies zijn no-op als tracking uit staat (g_autoix_mode == 0).

extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn string_dup_len(src: *int8, len: int64) -> *int8
extern fn string_n_equals(a: *int8, b: *int8, len: int64) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64

// ========================================
// CONSTANTS
// ========================================

// Modes
let AUTOIX_OFF: int64 = 0
let AUTOIX_ADVICE: int64 = 1
let AUTOIX_AUTO: int64 = 2

// Threshold: aantal zichten vóór auto-apply
let AUTOIX_THRESHOLD: int64 = 8

// Max tracked patterns
let AUTOIX_MAX_PATTERNS: int64 = 128

// Index usage tracking
let AUTOIX_MAX_INDEX_USE: int64 = 64
let AUTOIX_UNUSED_LIMIT: int64 = 200  // >200 queries zonder gebruik = kandidaat drop

// ========================================
// DATA STRUCTURES
// ========================================

type AutoIxPattern = struct {
    table_ptr: int64,      // SqlTable* als int64 (kan herallocatie? NDB tabellen zijn stabiel per connectie)
    col_idx: int64,
    op: int64,             // TK operator code (EQ=..., zie executor TK codes)
    count: int64,          // hoe vaak gezien
    indexed: int64         // 1 = index bestaat al op deze (table,col)
}

type AutoIxIndexUse = struct {
    table_ptr: int64,
    col_idx: int64,
    uses: int64,           // aantal fast-path hits
    last_used_query: int64 // query-teller waarop laatst gebruikt
}

// ========================================
// GLOBAL STATE
// ========================================

let g_autoix_mode: int64 = 0
let g_autoix_patterns: *AutoIxPattern = null_ptr()
let g_autoix_num_patterns: int64 = 0
let g_autoix_query_counter: int64 = 0
let g_autoix_index_uses: *AutoIxIndexUse = null_ptr()
let g_autoix_num_index_uses: int64 = 0
let g_autoix_created: int64 = 0   // aantal auto-gecreëerde indexen

// internal-ref r8: last-pattern cache — herhaalde queries (zelfde WHERE-patroon)
// raken met 1 vergelijking i.p.v. lineaire scan + extra calls.
let g_autoix_last_tp: int64 = 0 - 1
let g_autoix_last_col: int64 = 0 - 1
let g_autoix_last_op: int64 = 0 - 1
let g_autoix_last_idx: int64 = 0 - 1  // slot in patterns array; -1 = niet getrackt

// ========================================
// INTERNAL HELPERS (raw array ops, geen codegen GEP)
// ========================================

// Read int64 uit raw array op index
fn autoix_arr_get(arr: *int64, idx: int64) -> int64 {
    let p: *int64 = ndb_ptr_add_bytes(arr, idx * 8) as *int64
    return p[0]
}

// Write int64 naar raw array op index
fn autoix_arr_set(arr: *int64, idx: int64, val: int64) -> void {
    let p: *int64 = ndb_ptr_add_bytes(arr, idx * 8) as *int64
    p[0] = val
}

// ========================================
// PUBLIC API
// ========================================

// Mode setter (0=uit, 1=advies, 2=auto)
pub fn ndb_autoix_set_mode(mode: int64) -> void {
    g_autoix_mode = mode
}

pub fn ndb_autoix_get_mode() -> int64 {
    return g_autoix_mode
}

pub fn ndb_autoix_is_enabled() -> int64 {
    if g_autoix_mode != AUTOIX_OFF { return 1 }
    return 0
}

// Reset alle tracking state
pub fn ndb_autoix_clear() -> void {
    g_autoix_num_patterns = 0
    g_autoix_query_counter = 0
    g_autoix_num_index_uses = 0
    g_autoix_created = 0
    // internal-ref r8: caches resetten (slots zijn weg)
    g_autoix_last_idx = 0 - 1
    g_autoix_last_tp = 0 - 1
    g_autoix_last_col = 0 - 1
    g_autoix_last_op = 0 - 1
    g_autoix_last_use_tp = 0 - 1
    g_autoix_last_use_col = 0 - 1
    g_autoix_last_use_idx = 0 - 1
}

// internal-ref r8: vind slot, met last-pattern fast path.
fn ndb_autoix_find_pattern(table_ptr: int64, col_idx: int64, op: int64) -> int64 {
    if g_autoix_patterns == null_ptr() as *AutoIxPattern { return 0 - 1 }
    // Fast path: herhaald patroon (typische workload: zelfde query veelvuldig)
    if g_autoix_last_tp == table_ptr && g_autoix_last_col == col_idx && g_autoix_last_op == op {
        if g_autoix_last_idx >= 0 && g_autoix_last_idx < g_autoix_num_patterns {
            return g_autoix_last_idx
        }
    }
    let i: int64 = 0
    while i < g_autoix_num_patterns {
        let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, i * sizeof(AutoIxPattern)) as *AutoIxPattern
        if p.table_ptr == table_ptr && p.col_idx == col_idx && p.op == op {
            g_autoix_last_tp = table_ptr
            g_autoix_last_col = col_idx
            g_autoix_last_op = op
            g_autoix_last_idx = i
            return i
        }
        i = i + 1
    }
    return 0 - 1
}

// Executor hook: WHERE col OP literal gezien. No-op als tracking uit.
// Cross-module veilig: alleen primitives.
pub fn ndb_autoix_log_where(table_ptr: int64, col_idx: int64, op: int64) -> void {
    if g_autoix_mode == AUTOIX_OFF { return }
    if g_autoix_patterns == null_ptr() as *AutoIxPattern {
        g_autoix_patterns = noodle_alloc(AUTOIX_MAX_PATTERNS * sizeof(AutoIxPattern)) as *AutoIxPattern
        g_autoix_num_patterns = 0
    }
    let idx: int64 = ndb_autoix_find_pattern(table_ptr, col_idx, op)
    if idx >= 0 {
        let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, idx * sizeof(AutoIxPattern)) as *AutoIxPattern
        p.count = p.count + 1
        return
    }
    // internal-ref r8 SATURATIE-FIX: bij volle tabel NIET stil droppen maar
    // evicten: het patroon met de laagste count (of indexed) maakt plaats.
    // Zo blijft mode-2 auto-apply werken bij >128 patronen.
    if g_autoix_num_patterns >= AUTOIX_MAX_PATTERNS {
        let evict_i: int64 = 0 - 1
        let evict_score: int64 = 9223372036854775807  // max int64
        let i: int64 = 0
        while i < g_autoix_num_patterns {
            let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, i * sizeof(AutoIxPattern)) as *AutoIxPattern
            // Geïndexeerde patronen zijn afgehandeld — eerste evict-kandidaat.
            let score: int64 = p.count
            if p.indexed == 1 { score = 0 }  // indexed = altijd eerst weg
            if score < evict_score {
                evict_score = score
                evict_i = i
            }
            i = i + 1
        }
        if evict_i < 0 { return }
        // Shift-left over het evict-gat (behoud volgorde)
        let j: int64 = evict_i
        while j < g_autoix_num_patterns - 1 {
            let cur: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, j * sizeof(AutoIxPattern)) as *AutoIxPattern
            let nxt: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, (j+1) * sizeof(AutoIxPattern)) as *AutoIxPattern
            cur.table_ptr = nxt.table_ptr
            cur.col_idx = nxt.col_idx
            cur.op = nxt.op
            cur.count = nxt.count
            cur.indexed = nxt.indexed
            j = j + 1
        }
        g_autoix_num_patterns = g_autoix_num_patterns - 1
        g_autoix_last_idx = 0 - 1  // cache ongeldig
    }
    let np: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, g_autoix_num_patterns * sizeof(AutoIxPattern)) as *AutoIxPattern
    np.table_ptr = table_ptr
    np.col_idx = col_idx
    np.op = op
    np.count = 1
    np.indexed = 0
    // internal-ref r8: nieuw patroon in de cache
    g_autoix_last_tp = table_ptr
    g_autoix_last_col = col_idx
    g_autoix_last_op = op
    g_autoix_last_idx = g_autoix_num_patterns
    g_autoix_num_patterns = g_autoix_num_patterns + 1
}

// internal-ref r8: merged tick+log — halveert cross-module calls per WHERE-hook.
// Retourneert 1 als mode==2 EN threshold gehaald EN nog niet geïndexeerd
// (executor hoeft dan pas de duurdere checks te doen).
pub fn ndb_autoix_log_where2(table_ptr: int64, col_idx: int64, op: int64) -> int64 {
    if g_autoix_mode == AUTOIX_OFF { return 0 }
    g_autoix_query_counter = g_autoix_query_counter + 1
    ndb_autoix_log_where(table_ptr, col_idx, op)
    if g_autoix_mode != AUTOIX_AUTO { return 0 }
    // Fast reject: vorige keer al gecheckt en gemarkeerd? Dan count check.
    let idx: int64 = ndb_autoix_find_pattern(table_ptr, col_idx, op)
    if idx < 0 { return 0 }
    let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, idx * sizeof(AutoIxPattern)) as *AutoIxPattern
    if p.indexed == 1 { return 0 }
    if p.count < AUTOIX_THRESHOLD { return 0 }
    return 1
}

// Markeer pattern als geïndexeerd (na CREATE INDEX)
pub fn ndb_autoix_mark_indexed(table_ptr: int64, col_idx: int64) -> void {
    if g_autoix_patterns == null_ptr() as *AutoIxPattern { return }
    let i: int64 = 0
    while i < g_autoix_num_patterns {
        let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, i * sizeof(AutoIxPattern)) as *AutoIxPattern
        if p.table_ptr == table_ptr && p.col_idx == col_idx {
            p.indexed = 1
        }
        i = i + 1
    }
}

// Aantal patronen
pub fn ndb_autoix_count() -> int64 {
    return g_autoix_num_patterns
}

// Entry i uitlezen: schrijft 4 int64s naar out_buf [table_ptr, col_idx, op, count]
fn ndb_autoix_get(i: int64, out_buf: *int64) -> int64 {
    if i < 0 || i >= g_autoix_num_patterns { return 0 - 1 }
    if g_autoix_patterns == null_ptr() as *AutoIxPattern { return 0 - 1 }
    let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, i * sizeof(AutoIxPattern)) as *AutoIxPattern
    autoix_arr_set(out_buf, 0, p.table_ptr)
    autoix_arr_set(out_buf, 1, p.col_idx)
    autoix_arr_set(out_buf, 2, p.op)
    autoix_arr_set(out_buf, 3, p.count)
    return 0
}

// Beste kandidaat: hoogste count onder niet-geïndexeerde patronen.
// Schrijft [table_ptr, col_idx, count] naar out_buf. Retourneert 1 als er een kandidaat is.
pub fn ndb_autoix_best(out_buf: *int64) -> int64 {
    if g_autoix_patterns == null_ptr() as *AutoIxPattern { return 0 }
    let best_i: int64 = 0 - 1
    let best_count: int64 = 0
    let i: int64 = 0
    while i < g_autoix_num_patterns {
        let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, i * sizeof(AutoIxPattern)) as *AutoIxPattern
        if p.indexed == 0 && p.count > best_count {
            best_count = p.count
            best_i = i
        }
        i = i + 1
    }
    if best_i < 0 { return 0 }
    let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, best_i * sizeof(AutoIxPattern)) as *AutoIxPattern
    autoix_arr_set(out_buf, 0, p.table_ptr)
    autoix_arr_set(out_buf, 1, p.col_idx)
    autoix_arr_set(out_buf, 2, p.count)
    return 1
}

// Count voor specifiek pattern (table,col,op); 0 als onbekend
pub fn ndb_autoix_pattern_count(table_ptr: int64, col_idx: int64, op: int64) -> int64 {
    let idx: int64 = ndb_autoix_find_pattern(table_ptr, col_idx, op)
    if idx < 0 { return 0 }
    let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, idx * sizeof(AutoIxPattern)) as *AutoIxPattern
    return p.count
}

// Threshold voor auto-apply (intern: AUTOIX_THRESHOLD)
pub fn ndb_autoix_threshold() -> int64 {
    return AUTOIX_THRESHOLD
}

// Aantal auto-gecreëerde indexen
pub fn ndb_autoix_created_count() -> int64 {
    return g_autoix_created
}

// Executor: rapporteer dat er een index is gecreëerd door autoix
pub fn ndb_autoix_report_created() -> void {
    g_autoix_created = g_autoix_created + 1
    ndb_autoix_recheck_indexed()
}

// Her-check: markeer patronen als indexed waar nu een index bestaat.
// Roep na CREATE INDEX (auto of handmatig).
fn ndb_autoix_recheck_indexed() -> void {
    if g_autoix_patterns == null_ptr() as *AutoIxPattern { return }
    // De executor heeft ndb_index_exists_nc; hier alleen marker-API.
    // (Executor zet markers via ndb_autoix_mark_indexed na CREATE INDEX.)
}

// ========================================
// INDEX USAGE TRACKING
// ========================================

// Vind index-use slot
fn ndb_autoix_find_use(table_ptr: int64, col_idx: int64) -> int64 {
    if g_autoix_index_uses == null_ptr() as *AutoIxIndexUse { return 0 - 1 }
    let i: int64 = 0
    while i < g_autoix_num_index_uses {
        let u: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, i * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
        if u.table_ptr == table_ptr && u.col_idx == col_idx {
            return i
        }
        i = i + 1
    }
    return 0 - 1
}

// Executor hook bij index fast-path hit
// internal-ref r8: last-use cache — herhaalde hits op zelfde (table,col)
// vermijden de lineaire scan over index_uses.
let g_autoix_last_use_tp: int64 = 0 - 1
let g_autoix_last_use_col: int64 = 0 - 1
let g_autoix_last_use_idx: int64 = 0 - 1

pub fn ndb_autoix_index_touch(table_ptr: int64, col_idx: int64) -> void {
    if g_autoix_mode == AUTOIX_OFF { return }
    if g_autoix_index_uses == null_ptr() as *AutoIxIndexUse {
        g_autoix_index_uses = noodle_alloc(AUTOIX_MAX_INDEX_USE * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
        g_autoix_num_index_uses = 0
    }
    let idx: int64 = 0 - 1
    // Fast path: zelfde index als vorige hit
    if g_autoix_last_use_tp == table_ptr && g_autoix_last_use_col == col_idx {
        if g_autoix_last_use_idx >= 0 && g_autoix_last_use_idx < g_autoix_num_index_uses {
            idx = g_autoix_last_use_idx
        }
    }
    if idx < 0 {
        idx = ndb_autoix_find_use(table_ptr, col_idx)
    }
    if idx >= 0 {
        let u: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, idx * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
        u.uses = u.uses + 1
        u.last_used_query = g_autoix_query_counter
        return
    }
    if g_autoix_num_index_uses >= AUTOIX_MAX_INDEX_USE { return }
    let nu: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, g_autoix_num_index_uses * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
    nu.table_ptr = table_ptr
    nu.col_idx = col_idx
    nu.uses = 1
    nu.last_used_query = g_autoix_query_counter
    // internal-ref r8: cache bijwerken
    g_autoix_last_use_tp = table_ptr
    g_autoix_last_use_col = col_idx
    g_autoix_last_use_idx = g_autoix_num_index_uses
    g_autoix_num_index_uses = g_autoix_num_index_uses + 1
}

// Elke ge-trackte WHERE-evaluatie verhoogt de globale query-teller.
// Executor roept dit aan het begin van elke WHERE-evaluatie met tracking aan.
pub fn ndb_autoix_tick() -> void {
    if g_autoix_mode == AUTOIX_OFF { return }
    g_autoix_query_counter = g_autoix_query_counter + 1
}

// Laatst bekende query-teller (voor afgeleide unused-berekening)
pub fn ndb_autoix_query_count() -> int64 {
    return g_autoix_query_counter
}

// Index-use info: [uses, queries_since_use] voor (table,col). Retour 1 als gevonden.
fn ndb_autoix_use_info(table_ptr: int64, col_idx: int64, out_buf: *int64) -> int64 {
    let idx: int64 = ndb_autoix_find_use(table_ptr, col_idx)
    if idx < 0 { return 0 }
    let u: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, idx * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
    autoix_arr_set(out_buf, 0, u.uses)
    autoix_arr_set(out_buf, 1, g_autoix_query_counter - u.last_used_query)
    return 1
}

// Ongebruikte indexen: entry i uit de lijst van indexen die nog NIET zijn
// aangeraakt sinds tracking start. out_buf krijgt [table_ptr, col_idx, uses, queries_since_use].
// Retourneert 1 als gevonden (i-geldige entry), 0 als klaar.
pub fn ndb_autoix_unused_at(i: int64, out_buf: *int64) -> int64 {
    if g_autoix_index_uses == null_ptr() as *AutoIxIndexUse { return 0 }
    if i < 0 || i >= g_autoix_num_index_uses { return 0 }
    let u: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, i * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
    autoix_arr_set(out_buf, 0, u.table_ptr)
    autoix_arr_set(out_buf, 1, u.col_idx)
    autoix_arr_set(out_buf, 2, u.uses)
    autoix_arr_set(out_buf, 3, g_autoix_query_counter - u.last_used_query)
    return 1
}

// internal-ref: DROP TABLE schuift tabel-slots omlaag — alle table_ptr's in de
// autoix-tracking (patterns + index-uses + last-cache) die ná het gedropte
// slot lagen zijn nu -72 kwijt. Eén rekey-call vanaf de executor.
pub fn ndb_autoix_rekey_ptrs(threshold_addr: int64, upper_bound: int64) -> void {
    if g_autoix_patterns != null_ptr() as *AutoIxPattern {
        let i: int64 = 0
        while i < g_autoix_num_patterns {
            let p: *AutoIxPattern = ndb_ptr_add_bytes(g_autoix_patterns, i * sizeof(AutoIxPattern)) as *AutoIxPattern
            if p.table_ptr >= threshold_addr && p.table_ptr < upper_bound {
                p.table_ptr = p.table_ptr - 72
            }
            i = i + 1
        }
    }
    if g_autoix_index_uses != null_ptr() as *AutoIxIndexUse {
        let i2: int64 = 0
        while i2 < g_autoix_num_index_uses {
            let u: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, i2 * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
            if u.table_ptr >= threshold_addr && u.table_ptr < upper_bound {
                u.table_ptr = u.table_ptr - 72
            }
            i2 = i2 + 1
        }
    }
    // last-pattern cache kan stale wijzen — reset (volgende lookup herstelt)
    if g_autoix_last_tp >= threshold_addr && g_autoix_last_tp < upper_bound {
        g_autoix_last_tp = g_autoix_last_tp - 72
    }
}

// Registreer bestaande index bij tracking-start (PRAGMA auto_index = 1/2
// registreert alle huidige indexen met uses=0 zodat ze drop-kandidaten zijn).
pub fn ndb_autoix_register_index(table_ptr: int64, col_idx: int64) -> void {
    if g_autoix_index_uses == null_ptr() as *AutoIxIndexUse {
        g_autoix_index_uses = noodle_alloc(AUTOIX_MAX_INDEX_USE * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
        g_autoix_num_index_uses = 0
    }
    let idx: int64 = ndb_autoix_find_use(table_ptr, col_idx)
    if idx >= 0 { return }
    if g_autoix_num_index_uses >= AUTOIX_MAX_INDEX_USE { return }
    let nu: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, g_autoix_num_index_uses * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
    nu.table_ptr = table_ptr
    nu.col_idx = col_idx
    nu.uses = 0
    nu.last_used_query = 0
    g_autoix_num_index_uses = g_autoix_num_index_uses + 1
}

// Index laten vallen uit tracking (na DROP INDEX, door executor)
pub fn ndb_autoix_unregister_index(table_ptr: int64, col_idx: int64) -> void {
    if g_autoix_index_uses == null_ptr() as *AutoIxIndexUse { return }
    let idx: int64 = ndb_autoix_find_use(table_ptr, col_idx)
    if idx < 0 { return }
    // Shift left over de gat
    let j: int64 = idx
    while j < g_autoix_num_index_uses - 1 {
        let cur: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, j * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
        let nxt: *AutoIxIndexUse = ndb_ptr_add_bytes(g_autoix_index_uses, (j+1) * sizeof(AutoIxIndexUse)) as *AutoIxIndexUse
        cur.table_ptr = nxt.table_ptr
        cur.col_idx = nxt.col_idx
        cur.uses = nxt.uses
        cur.last_used_query = nxt.last_used_query
        j = j + 1
    }
    g_autoix_num_index_uses = g_autoix_num_index_uses - 1
    // internal-ref r8: use-cache ongeldig (shift verplaatst slots)
    g_autoix_last_use_idx = 0 - 1
}

// Threshold-advies: beste kandidaat die threshold haalt en nog niet geïndexeerd.
// out_buf: [table_ptr, col_idx, count]. Retour 1 als er een kandidaat is.
pub fn ndb_autoix_suggest(out_buf: *int64) -> int64 {
    let rc: int64 = ndb_autoix_best(out_buf)
    if rc == 0 { return 0 }
    let count: int64 = autoix_arr_get(out_buf, 2)
    if count < AUTOIX_THRESHOLD { return 0 }
    return 1
}

pub fn ndb_autoix_unused_count() -> int64 {
    return g_autoix_num_index_uses
}
