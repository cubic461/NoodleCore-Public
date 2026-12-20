// noodledb_jit.nc -- NoodleDB JIT Query Compilation (internal-ref / internal-ref)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// KILLER FEATURE: hot queries compileren naar native machine code.
//
// Ronde 2 (internal-ref): letterlijke SQL-herhaling, ring van 32.
// internal-ref (ronde 3): TEMPLATE-GEBASEERDE hot-query detectie:
//   - Query normalisatie: literals -> '?' zodat 'WHERE id=5' en 'WHERE id=7'
//     als hetzelfde template tellen + whitespace-collapse.
//   - Per-template counters: hit-count + cumulatieve executietijd (us),
//     counters in NC (int64 slots), geen locks (single-threaded executor).
//   - Thresholds: N hits OF cum_ms > X -> hot. Configureerbaar via
//     PRAGMA jit_threshold / PRAGMA jit_time_ms.
//   - LRU evictie: max N getrackte templates (default 1024, PRAGMA
//     jit_hot_slots), open-addressing tabel, koudste slot eruit.
//   - PRAGMA jit_hot 'sql' -> is dit template nu hot? (diagnostiek)
//   - PRAGMA jit_stats blijft (compiles, hits, misses, compile_ms, cache).
//
// De plan-extractie en executor-integratie leven in
// noodledb_sql_executor.nc (ndb_jit_try_select) omdat alle AstNode/
// SqlTable accessors executor-lokaal zijn.
//
// C-zijde (noodledb_jit.c): plan-hash, specialized C codegen (literals
// baked-in, echte SqlRow layout), clang -O2 -march=native, dlopen,
// LRU cache 16 slots, native linked-list scan, ndb_jit_now_us().
//
// Plan node ABI (6 x int64): [opcode|type|colidx|lit_bits|child_l|child_r]
//   leaf:  opcode = TK_OP_* (14=EQ 15=NE 16=LT 17=GT 18=LE 19=GE)
//          type   = 1 INT / 2 REAL, children = -1
//   inner: opcode = 100 AND / 101 OR / 102 NOT, child indices

use "noodledb.nc"
use "noodledb_sql.nc"
use "noodledb_sql_parser.nc"
use "noodledb_sql_executor.nc"

// ========================================
// EXTERN: C JIT runtime (noodledb_jit.c)
// ========================================
extern fn ndb_jit_enable(on: int64) -> void
extern fn ndb_jit_enabled() -> int64
extern fn ndb_jit_reset() -> void
extern fn ndb_jit_stats(compiles: *int64, hits: *int64, misses: *int64,
                        compile_ms_ptr: *int64, cache_size_ptr: *int64) -> void
extern fn ndb_jit_last_error() -> int64
// int64 -> IEEE754 f64 bits (voor INT-literal vs REAL-kolom)
extern fn ndb_jit_i2f(v: int64) -> int64
// internal-ref: microsecond-klok (hot-detectie timing)
extern fn ndb_jit_now_us() -> int64
// byte-schrijf primitive (ndb_fast_stubs.c)
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> void

// Voer plan uit via compiled kernel.
// nodes: [n_nodes x 6 int64], out: [max_rows * n_out] row-major buffer.
// Return >=0 = aantal rijen, -1 = fallback.
extern fn ndb_jit_exec_c(nodes: *int64, n_nodes: int64,
                         out_cols: *int64, n_out: int64,
                         limit: int64, first_row: int64,
                         out: *int64, max_rows: int64) -> int64

// ========================================
// internal-ref: Template-gebaseerde hot-query detectie
// ========================================
// Normalisatie (run over de RAW SQL bytes, geen parser nodig — moet
// goedkoop blijven in de hot path):
//   1. whitespace runs -> enkele spatie
//   2. digits -> '?' (uitsluitend buiten quoted strings)
// Identifier-behoud: 'col1 = 5' wordt 'col? = ?' — cijfers in identifiers
// worden dus ook ge-stript. Dat is bewust: het onderscheidt geen
// templates die semantisch verschillen (col1 vs col2 zijn verschillende
// kolommen, maar hetzelfde template-hashing betekent alleen dat ze
// elkaars hit-count delen — conservatief, nooit fout).
// Strings ('...') worden behouden als content (LIKE 'a%' matcht niet op
// andere literals? Jawel: ook letters behouden, alleen digits -> ?).
//   'abc' blijft 'abc', 'a1' wordt 'a?'.
// Hex-getallen in identifiers zijn geen probleem (zelfde stripping).
//
// Dit is de klassieke "query fingerprint"-aanpak (Postgres pg_stat_statements
// normaliseert op dezelfde manier: literals weg, structuur blijft).

let NDB_JIT_HOT_THRESHOLD_DEFAULT: int64 = 8
let NDB_JIT_TIME_MS_THRESHOLD_DEFAULT: int64 = 0    // 0 = tijd-threshold uit
let NDB_JIT_HOT_SLOTS_DEFAULT: int64 = 1024
let NDB_JIT_HOT_SLOTS_MIN: int64 = 16
let NDB_JIT_HOT_SLOTS_MAX: int64 = 65536

let g_jit_hit_threshold: int64 = 8
let g_jit_time_ms_threshold: int64 = 0
let g_jit_hot_slots: int64 = 1024
// Open-addressing tabel (lineair sonderen), 4 parallelle arrays:
//   keys[i]   = template hash (0 = leeg slot)
//   counts[i] = hit count
//   times[i]  = cumulatieve executietijd in MICROseconden
//   lru[i]    = laatste-gebruik klok (voor evictie van koudste)
let g_jit_hot_keys: *int64 = null_ptr()
let g_jit_hot_counts: *int64 = null_ptr()
let g_jit_hot_times: *int64 = null_ptr()
let g_jit_hot_lru: *int64 = null_ptr()
let g_jit_hot_used: int64 = 0
let g_jit_hot_clock: int64 = 0

// ========================================
// Normalisatie
// ========================================

fn ndb_jit_is_ws(c: int64) -> int64 {
    if c == 32 { return 1 }
    if c == 9 { return 1 }
    if c == 10 { return 1 }
    if c == 13 { return 1 }
    return 0
}

fn ndb_jit_is_digit(c: int64) -> int64 {
    if c >= 48 && c <= 57 { return 1 }
    return 0
}

// Normaliseer SQL naar template in buf (byte-wise). Return template lengte.
// buf moet minstens sql_len bytes zijn (template is nooit langer).
// Is dit een symbool-teken (geen letter/cijfer/_ )? Voor spatie-normalisatie
// rond operatoren (a > 0 == a>0).
fn ndb_jit_is_sym(c: int64) -> int64 {
    if c == 0 { return 0 }
    if ndb_jit_is_digit(c) == 1 { return 0 }
    if c == 95 { return 0 }  // '_'
    if c >= 97 && c <= 122 { return 0 }   // a-z
    if c >= 65 && c <= 90 { return 0 }    // A-Z
    if c == 63 { return 0 }  // '?' (geproduceerde placeholder — alfanum-equiv)
    return 1
}

fn ndb_jit_normalize(sql: *int8, sql_len: int64, buf: *int8) -> int64 {
    if sql == null_ptr() { return 0 }
    if buf == null_ptr() { return 0 }
    let o: int64 = 0
    let i: int64 = 0
    let in_str: int64 = 0
    let last_ws: int64 = 0
    while i < sql_len {
        let c: int64 = ndb_byte_get(sql, i)
        // string literal tracking (enkele quotes, SQL-standaard)
        if c == 39 {
            if in_str == 0 {
                in_str = 1
            } else {
                in_str = 0
            }
            ndb_byte_set(buf as int64, o, c)
            o = o + 1
            last_ws = 0
            i = i + 1
            continue
        }
        if in_str == 1 {
            // binnen string: digits ook normaliseren ('v5' -> 'v?')
            if ndb_jit_is_digit(c) == 1 {
                ndb_byte_set(buf as int64, o, 63)  // '?'
            } else {
                ndb_byte_set(buf as int64, o, c)
            }
            o = o + 1
            last_ws = 0
            i = i + 1
            continue
        }
        // buiten strings: whitespace runs -> 1 spatie. Spatie vervalt als
        // die direct tegen een symbool-teken aanligt (a > 0 == a>0);
        // identifiers/keywords zijn alfanumerisch dus geen ambiguïteit.
        if ndb_jit_is_ws(c) == 1 {
            // kijk 1 vooruit (ws-runs overslaan): symbool-directie
            let j: int64 = i + 1
            let nxt: int64 = 0
            while j < sql_len {
                let jc: int64 = ndb_byte_get(sql, j)
                if ndb_jit_is_ws(jc) == 1 {
                    j = j + 1
                    continue
                }
                nxt = jc
                break
            }
            let last_cls: int64 = 0
            if o > 0 { last_cls = ndb_byte_get(buf as int64, o - 1) }
            let nxt_is_sym: int64 = ndb_jit_is_sym(nxt)
            let last_is_sym: int64 = ndb_jit_is_sym(last_cls)
            if last_is_sym == 1 || nxt_is_sym == 1 {
                // spatie droppen
                i = i + 1
                continue
            }
            if last_ws == 0 {
                ndb_byte_set(buf as int64, o, 32)
                o = o + 1
                last_ws = 1
                i = i + 1
                continue
            }
            i = i + 1
            continue
        }
        // digits -> '?'
        if ndb_jit_is_digit(c) == 1 {
            ndb_byte_set(buf as int64, o, 63)  // '?'
            o = o + 1
            last_ws = 0
            i = i + 1
            continue
        }
        ndb_byte_set(buf as int64, o, c)
        o = o + 1
        last_ws = 0
        i = i + 1
    }
    return o
}

fn ndb_jit_tmpl_hash(buf: *int8, len: int64) -> int64 {
    let hash: int64 = 14695981039346656037
    let i: int64 = 0
    while i < len {
        hash = hash ^ ndb_byte_get(buf, i)
        hash = hash * 1099511628211
        i = i + 1
    }
    if hash == 0 { hash = 1 }   // 0 = leeg-slot sentinel
    return hash
}

// internal-ref perf: fused normalize+hash — EEN pass over de SQL, geen buffer.
// Scheelt de ndb_byte_set schrijfsels + tweede lees-pass van de oude
// normalize-then-hash aanpak (meetbaar in bench_ndb_jit_hot.c).
// Symbool-ruimte-rounding: bij een spatie kijken we of de vorige of
// volgende niet-ws byte een symbool is; om dat in één pass te doen
// houden we last_hashed en pending_ws bij.
fn ndb_jit_tmpl_hash_of_sql(sql: *int8, sql_len: int64) -> int64 {
    if sql == null_ptr() { return 1 }
    if sql_len <= 0 { return 1 }
    let hash: int64 = 14695981039346656037
    let i: int64 = 0
    let in_str: int64 = 0
    let pending_ws: int64 = 0
    let last_sym: int64 = 0
    while i < sql_len {
        let c: int64 = ndb_byte_get(sql, i)
        if c == 39 {
            // quote toggle; de quote zelf hashen
            if pending_ws == 1 {
                // spatie vóór quote: quote is symbool -> spatie vervalt
                pending_ws = 0
            } else {
                if last_sym == 0 {
                    hash = hash ^ 32
                    hash = hash * 1099511628211
                }
            }
            if in_str == 0 { in_str = 1 } else { in_str = 0 }
            hash = hash ^ c
            hash = hash * 1099511628211
            last_sym = 1
            i = i + 1
            continue
        }
        if in_str == 1 {
            if pending_ws == 1 {
                hash = hash ^ 32
                hash = hash * 1099511628211
                pending_ws = 0
            }
            if ndb_jit_is_digit(c) == 1 {
                hash = hash ^ 63
            } else {
                hash = hash ^ c
            }
            hash = hash * 1099511628211
            last_sym = 0
            i = i + 1
            continue
        }
        if ndb_jit_is_ws(c) == 1 {
            pending_ws = 1
            i = i + 1
            continue
        }
        // niet-ws, niet-quote, buiten string
        let c_is_sym: int64 = ndb_jit_is_sym(c)
        if c_is_sym == 1 {
            // symbool: eventuele pending spatie vervalt
            pending_ws = 0
        } else {
            if pending_ws == 1 {
                if last_sym == 0 {
                    hash = hash ^ 32
                    hash = hash * 1099511628211
                }
                pending_ws = 0
            }
        }
        if ndb_jit_is_digit(c) == 1 {
            hash = hash ^ 63
        } else {
            hash = hash ^ c
        }
        hash = hash * 1099511628211
        last_sym = c_is_sym
        i = i + 1
    }
    if hash == 0 { hash = 1 }
    return hash
}

// ========================================
// Detectie-tabel (open addressing, LRU evictie)
// ========================================

fn ndb_jit_hot_ensure() -> void {
    if g_jit_hot_keys == null_ptr() {
        g_jit_hot_keys = noodle_alloc(g_jit_hot_slots * sizeof(int64))
        g_jit_hot_counts = noodle_alloc(g_jit_hot_slots * sizeof(int64))
        g_jit_hot_times = noodle_alloc(g_jit_hot_slots * sizeof(int64))
        g_jit_hot_lru = noodle_alloc(g_jit_hot_slots * sizeof(int64))
        let i: int64 = 0
        while i < g_jit_hot_slots {
            ndb_flat_set(g_jit_hot_keys, i, 0)
            ndb_flat_set(g_jit_hot_counts, i, 0)
            ndb_flat_set(g_jit_hot_times, i, 0)
            ndb_flat_set(g_jit_hot_lru, i, 0)
            i = i + 1
        }
        g_jit_hot_used = 0
    }
}

// Resize (PRAGMA jit_hot_slots). Simpel en voorspelbaar: tabel resetten
// (counters op nul) — stats over templates zijn diagnostiek, geen data.
fn ndb_jit_hot_resize(new_slots: int64) -> void {
    if g_jit_hot_keys != null_ptr() {
        noodle_free(g_jit_hot_keys)
        noodle_free(g_jit_hot_counts)
        noodle_free(g_jit_hot_times)
        noodle_free(g_jit_hot_lru)
        g_jit_hot_keys = null_ptr()
    }
    g_jit_hot_slots = new_slots
    ndb_jit_hot_ensure()
}

// Registreer executie van een template: verhoog count + cumulatieve tijd.
// internal-ref: wordt POST-execution aangeroepen (executor meet de duur);
// hot-beslissing gebeurt in ndb_jit_hot_is_hot (pre-execution, read-only).
pub fn ndb_jit_hot_record(sql: *int8, sql_len: int64, exec_us: int64) -> void {
    ndb_jit_hot_ensure()
    if sql == null_ptr() { return }
    if sql_len <= 0 { return }
    if sql_len > 4000 { return }
    let h: int64 = ndb_jit_tmpl_hash_of_sql(sql, sql_len)
    let idx: int64 = h
    if idx < 0 { idx = 0 - idx }
    idx = idx % g_jit_hot_slots
    let probes: int64 = 0
    while probes < g_jit_hot_slots {
        let key: int64 = ndb_flat_get(g_jit_hot_keys, idx)
        if key == h {
            g_jit_hot_clock = g_jit_hot_clock + 1
            ndb_flat_set(g_jit_hot_counts, idx, ndb_flat_get(g_jit_hot_counts, idx) + 1)
            ndb_flat_set(g_jit_hot_times, idx, ndb_flat_get(g_jit_hot_times, idx) + exec_us)
            ndb_flat_set(g_jit_hot_lru, idx, g_jit_hot_clock)
            return
        }
        if key == 0 {
            if g_jit_hot_used >= g_jit_hot_slots {
                ndb_jit_evict_coldest()
                // opnieuw proberen na evictie (er is nu een vrij slot)
                ndb_jit_hot_record(sql, sql_len, exec_us)
                return
            }
            g_jit_hot_clock = g_jit_hot_clock + 1
            ndb_flat_set(g_jit_hot_keys, idx, h)
            ndb_flat_set(g_jit_hot_counts, idx, 1)
            ndb_flat_set(g_jit_hot_times, idx, exec_us)
            ndb_flat_set(g_jit_hot_lru, idx, g_jit_hot_clock)
            g_jit_hot_used = g_jit_hot_used + 1
            return
        }
        idx = idx + 1
        if idx >= g_jit_hot_slots { idx = 0 }
        probes = probes + 1
    }
    // Probe-pad volledig afgezocht zonder leeg slot: tabel is 100% vol
    // (geen enkele key==0). Evict de koudste en probeer opnieuw — internal-ref
    // r8 pitfall: NOOIT stil droppen, anders verdwijnen nieuwe templates
    // onmerkbaar uit de detectie.
    ndb_jit_evict_coldest()
    ndb_jit_hot_record(sql, sql_len, exec_us)
}

// Is dit template al hot? (read-only, pre-execution — JIT beslist hierop)
pub fn ndb_jit_hot_is_hot(sql: *int8, sql_len: int64) -> int64 {
    if g_jit_hot_keys == null_ptr() { return 0 }
    if sql == null_ptr() { return 0 }
    if sql_len <= 0 { return 0 }
    if sql_len > 4000 { return 0 }
    let h: int64 = ndb_jit_tmpl_hash_of_sql(sql, sql_len)
    let idx: int64 = h
    if idx < 0 { idx = 0 - idx }
    idx = idx % g_jit_hot_slots
    let probes: int64 = 0
    while probes < g_jit_hot_slots {
        let key: int64 = ndb_flat_get(g_jit_hot_keys, idx)
        if key == h {
            let c: int64 = ndb_flat_get(g_jit_hot_counts, idx)
            if c >= g_jit_hit_threshold { return 1 }
            if g_jit_time_ms_threshold > 0 {
                if ndb_flat_get(g_jit_hot_times, idx) >= g_jit_time_ms_threshold * 1000 { return 1 }
            }
            return 0
        }
        if key == 0 { return 0 }
        idx = idx + 1
        if idx >= g_jit_hot_slots { idx = 0 }
        probes = probes + 1
    }
    return 0
}

// Verwijder het minst-recent-gebruikte entry en herbouw de tabel.
// internal-ref: open addressing + evictie = tombstone-probleem (een leeg slot
// middenin een probe-chain breekt lookups van entries die verder liggen).
// Correct en simpel: na evictie alle entries opnieuw inserten (rebuild).
// Kosten: O(n) bij een volledig volle tabel — alleen bij evictie.
fn ndb_jit_evict_coldest() -> void {
    if g_jit_hot_used == 0 { return }
    let best: int64 = 0 - 1
    let best_lru: int64 = 0
    let i: int64 = 0
    let first: int64 = 1
    while i < g_jit_hot_slots {
        let key: int64 = ndb_flat_get(g_jit_hot_keys, i)
        if key != 0 {
            let l: int64 = ndb_flat_get(g_jit_hot_lru, i)
            if first == 1 || l < best_lru {
                best_lru = l
                best = i
                first = 0
            }
        }
        i = i + 1
    }
    if best < 0 { return }
    // Snapshot van te behouden entries (alles behalve de koudste)
    let keep_n: int64 = g_jit_hot_used - 1
    if keep_n < 0 { keep_n = 0 }
    let k_keys: *int64 = noodle_alloc((keep_n + 1) * sizeof(int64))
    let k_counts: *int64 = noodle_alloc((keep_n + 1) * sizeof(int64))
    let k_times: *int64 = noodle_alloc((keep_n + 1) * sizeof(int64))
    let k_lru: *int64 = noodle_alloc((keep_n + 1) * sizeof(int64))
    let k: int64 = 0
    let j: int64 = 0
    while j < g_jit_hot_slots {
        if j != best {
            let key2: int64 = ndb_flat_get(g_jit_hot_keys, j)
            if key2 != 0 {
                ndb_flat_set(k_keys, k, key2)
                ndb_flat_set(k_counts, k, ndb_flat_get(g_jit_hot_counts, j))
                ndb_flat_set(k_times, k, ndb_flat_get(g_jit_hot_times, j))
                ndb_flat_set(k_lru, k, ndb_flat_get(g_jit_hot_lru, j))
                k = k + 1
            }
        }
        j = j + 1
    }
    // Tabel leegmaken en alle behouden entries opnieuw inserten
    let s: int64 = 0
    while s < g_jit_hot_slots {
        ndb_flat_set(g_jit_hot_keys, s, 0)
        ndb_flat_set(g_jit_hot_counts, s, 0)
        ndb_flat_set(g_jit_hot_times, s, 0)
        ndb_flat_set(g_jit_hot_lru, s, 0)
        s = s + 1
    }
    g_jit_hot_used = 0
    let m: int64 = 0
    while m < k {
        let h: int64 = ndb_flat_get(k_keys, m)
        let idx: int64 = h
        if idx < 0 { idx = 0 - idx }
        idx = idx % g_jit_hot_slots
        while ndb_flat_get(g_jit_hot_keys, idx) != 0 {
            idx = idx + 1
            if idx >= g_jit_hot_slots { idx = 0 }
        }
        ndb_flat_set(g_jit_hot_keys, idx, h)
        ndb_flat_set(g_jit_hot_counts, idx, ndb_flat_get(k_counts, m))
        ndb_flat_set(g_jit_hot_times, idx, ndb_flat_get(k_times, m))
        ndb_flat_set(g_jit_hot_lru, idx, ndb_flat_get(k_lru, m))
        g_jit_hot_used = g_jit_hot_used + 1
        m = m + 1
    }
    noodle_free(k_keys)
    noodle_free(k_counts)
    noodle_free(k_times)
    noodle_free(k_lru)
}

// Hot-count opvragen zonder verhogen (PRAGMA jit_hot diagnostiek)
fn ndb_jit_hot_count(sql: *int8, sql_len: int64) -> int64 {
    if g_jit_hot_keys == null_ptr() { return 0 }
    if sql == null_ptr() { return 0 }
    if sql_len <= 0 { return 0 }
    let h: int64 = ndb_jit_tmpl_hash_of_sql(sql, sql_len)
    let idx: int64 = h
    if idx < 0 { idx = 0 - idx }
    idx = idx % g_jit_hot_slots
    let probes: int64 = 0
    while probes < g_jit_hot_slots {
        let key: int64 = ndb_flat_get(g_jit_hot_keys, idx)
        if key == h {
            return ndb_flat_get(g_jit_hot_counts, idx)
        }
        if key == 0 { return 0 }
        idx = idx + 1
        if idx >= g_jit_hot_slots { idx = 0 }
        probes = probes + 1
    }
    return 0
}

// Executietijd van de vorige query (us) — executor meet rond dispatch.
let g_jit_last_exec_us: int64 = 0
let g_jit_norm_buf: *int8 = null_ptr()

// ========================================
// internal-ref: configuratie-setters (PRAGMA) + report
// ========================================

pub fn ndb_jit_set_hit_threshold(n: int64) -> void {
    if n < 1 { n = 1 }
    g_jit_hit_threshold = n
}

// internal-ref: huidige hit-threshold (PRAGMA + autotune-diagnostiek)
pub fn ndb_jit_hit_threshold_get() -> int64 {
    return g_jit_hit_threshold
}

pub fn ndb_jit_set_time_ms_threshold(n: int64) -> void {
    if n < 0 { n = 0 }
    g_jit_time_ms_threshold = n
}

pub fn ndb_jit_set_hot_slots(n: int64) -> void {
    if n < NDB_JIT_HOT_SLOTS_MIN { n = NDB_JIT_HOT_SLOTS_MIN }
    if n > NDB_JIT_HOT_SLOTS_MAX { n = NDB_JIT_HOT_SLOTS_MAX }
    if n == g_jit_hot_slots { return }
    ndb_jit_hot_resize(n)
}

// PRAGMA jit_hot_report — alle getrackte templates (top-N bij hits):
// template_count, hot_flag, cum_us, [internal hash niet gelekt]
pub fn ndb_jit_hot_report_resultset() -> *ResultSet {
    ndb_jit_hot_ensure()
    let n: int64 = 0
    let i: int64 = 0
    while i < g_jit_hot_slots {
        if ndb_flat_get(g_jit_hot_keys, i) != 0 { n = n + 1 }
        i = i + 1
    }
    let rs: *ResultSet = exec_alloc_resultset(n, 4)
    // internal-ref: geen directe rs.field[k] access cross-module (codegen schrijft
    // verkeerde offsets) — executor-helpers + inline literals (pitfall #14).
    ndb_rs_set_colname(rs, 0, "slot")
    ndb_rs_set_collen(rs, 0, 4)
    ndb_rs_set_coltype(rs, 0, 1)
    ndb_rs_set_colname(rs, 1, "count")
    ndb_rs_set_collen(rs, 1, 5)
    ndb_rs_set_coltype(rs, 1, 1)
    ndb_rs_set_colname(rs, 2, "cum_us")
    ndb_rs_set_collen(rs, 2, 6)
    ndb_rs_set_coltype(rs, 2, 1)
    ndb_rs_set_colname(rs, 3, "hot")
    ndb_rs_set_collen(rs, 3, 3)
    ndb_rs_set_coltype(rs, 3, 1)
    let r: int64 = 0
    let j: int64 = 0
    while j < g_jit_hot_slots {
        if ndb_flat_get(g_jit_hot_keys, j) != 0 {
            let hot: int64 = 0
            if ndb_flat_get(g_jit_hot_counts, j) >= g_jit_hit_threshold { hot = 1 }
            if g_jit_time_ms_threshold > 0 {
                if ndb_flat_get(g_jit_hot_times, j) >= g_jit_time_ms_threshold * 1000 { hot = 1 }
            }
            ndb_rs_set_data(rs, r, 0, 4, j)
            ndb_rs_set_data(rs, r, 1, 4, ndb_flat_get(g_jit_hot_counts, j))
            ndb_rs_set_data(rs, r, 2, 4, ndb_flat_get(g_jit_hot_times, j))
            ndb_rs_set_data(rs, r, 3, 4, hot)
            r = r + 1
        }
        j = j + 1
    }
    return rs
}

// PRAGMA jit_stats — 1 rij: compiles, hits, misses, compile_ms, cache_size
pub fn ndb_jit_stats_resultset() -> *ResultSet {
    let c: *int64 = noodle_alloc(8)
    let h: *int64 = noodle_alloc(8)
    let m: *int64 = noodle_alloc(8)
    let ms: *int64 = noodle_alloc(8)
    let cs: *int64 = noodle_alloc(8)
    ndb_jit_stats(c, h, m, ms, cs)
    let rs: *ResultSet = exec_alloc_resultset(1, 5)
    // internal-ref: executor-helpers i.p.v. directe rs.field[k] (cross-module safe)
    ndb_rs_set_colname(rs, 0, "compiles")
    ndb_rs_set_collen(rs, 0, 8)
    ndb_rs_set_coltype(rs, 0, 1)
    ndb_rs_set_colname(rs, 1, "hits")
    ndb_rs_set_collen(rs, 1, 4)
    ndb_rs_set_coltype(rs, 1, 1)
    ndb_rs_set_colname(rs, 2, "misses")
    ndb_rs_set_collen(rs, 2, 6)
    ndb_rs_set_coltype(rs, 2, 1)
    ndb_rs_set_colname(rs, 3, "compile_ms")
    ndb_rs_set_collen(rs, 3, 10)
    ndb_rs_set_coltype(rs, 3, 1)
    ndb_rs_set_colname(rs, 4, "cache_size")
    ndb_rs_set_collen(rs, 4, 10)
    ndb_rs_set_coltype(rs, 4, 1)
    ndb_rs_set_data(rs, 0, 0, 5, c[0])
    ndb_rs_set_data(rs, 0, 1, 5, h[0])
    ndb_rs_set_data(rs, 0, 2, 5, m[0])
    ndb_rs_set_data(rs, 0, 3, 5, ms[0])
    ndb_rs_set_data(rs, 0, 4, 5, cs[0])
    noodle_free(c)
    noodle_free(h)
    noodle_free(m)
    noodle_free(ms)
    noodle_free(cs)
    return rs
}

// ========================================
// internal-ref (JIT-5): Automatische threshold-tuning
// ========================================
// Statistiek-gebaseerd, geen handmatige knoppen. De executor roept
// ndb_jit_autotune_tick() na elke geregistreerde SELECT-executie.
//
// Signaal: cache-miss-ratio op de SELECT-JIT-kernelcache:
//   ratio = misses / (hits + misses)
//   - ratio LAAG (>= ~85% hits): compiles verdienen zich terug -> drempel
//     omlaag (meer templates eerder hot).
//   - ratio HOOG (veel misses): waarschijnlijk te agressief gecompiled /
//     vluchtige templates -> drempel omhoog (conservatiever).
//   - Compiles==0 (nog niets heet): ratio = 0 -> drempel omlaag tot MIN
//     zodat de keten snel opstart. Dit is bewust: met jit=OFF wordt er
//     nooit getickt (executor checkt ndb_jit_enabled).
//
// Besturing (klassieke AIMD-achtige aanpak, stabiel zonder oscillatie):
//   - 4% van de ticks (en minstens 1x per 256) wordt er bijgesteld
//   - omhoog: +2 per stap (voorzichtig, compiles zijn duur)
//   - omlaag: halveren (snel profiteren van een goede cache)
//   - clamp [HIT_THRESHOLD_MIN, HIT_THRESHOLD_MAX] = [2, 64]
//   - 64-ticks cooldown na een aanpassing (geen ruis meten)
//
// Handmatige PRAGMA jit_threshold blijft mogelijk en zet autotune uit
// (explicit override). PRAGMA jit_autotune = 0|1 zet hem weer aan/uit.

let NDB_JIT_HIT_THR_MIN: int64 = 2
let NDB_JIT_HIT_THR_MAX: int64 = 64
let NDB_JIT_AUTOTUNE_WARMUP: int64 = 256   // eerste N ticks: alleen meten
let g_jit_autotune_on: int64 = 1          // default AAN
let g_jit_autotune_ticks: int64 = 0
let g_jit_autotune_last: int64 = 0        // ticks op laatste aanpassing
let g_jit_autotune_adjusts: int64 = 0     // totaal aanpassingen (diagnostiek)
let g_jit_autotune_last_dir: int64 = 0    // -1 omlaag, +1 omhoog, 0 geen

extern fn ndb_jit_ins_hits_get() -> int64
extern fn ndb_jit_ins_fallbacks_get() -> int64

// internal-ref: PRAGMA-setters (executor roept deze aan)
pub fn ndb_jit_autotune_set(on: int64) -> void {
    if on != 0 {
        g_jit_autotune_on = 1
    } else {
        g_jit_autotune_on = 0
    }
}

pub fn ndb_jit_autotune_disable() -> void {
    g_jit_autotune_on = 0
}

// Tweemacht-delending zonder float (NC heeft geen doubles in hot paths):
// ongeveer n/2, exact genoeg voor thresholds.
fn ndb_jit_half(n: int64) -> int64 {
    return (n / 2) + (n % 2)
}

// Eén tuning-tick. Wordt door de executor aangeroepen na hot_record.
pub fn ndb_jit_autotune_tick() -> void {
    if g_jit_autotune_on == 0 { return }
    g_jit_autotune_ticks = g_jit_autotune_ticks + 1
    // Warmup: de eerste N ticks alleen waarnemen — voorkomt dat een koude
    // start (total==0) direct de drempel laat zakken vóór er enige
    // statistiek is, en houdt bestaande workloads (tests, benchmarks)
    // op de default drempel tot er echt signaal is.
    if g_jit_autotune_ticks <= NDB_JIT_AUTOTUNE_WARMUP { return }
    // Cooldown: pas bij na 64 nieuwe ticks sinds laatste aanpassing
    if g_jit_autotune_ticks - g_jit_autotune_last < 64 { return }
    let c: *int64 = noodle_alloc(8)
    let h: *int64 = noodle_alloc(8)
    let m: *int64 = noodle_alloc(8)
    let ms: *int64 = noodle_alloc(8)
    let cs: *int64 = noodle_alloc(8)
    ndb_jit_stats(c, h, m, ms, cs)
    let hits: int64 = h[0]
    let misses: int64 = m[0]
    noodle_free(c)
    noodle_free(h)
    noodle_free(m)
    noodle_free(ms)
    noodle_free(cs)
    let total: int64 = hits + misses
    let ratio_x100: int64 = 0
    if total > 0 {
        ratio_x100 = (hits * 100) / total
    }
    // Beslisrichting op integer hit-ratio (x100):
    //   >= 85 -> omlaag (goede investeringen)
    //   <= 40 -> omhoog (te veel misses: vluchtige templates)
    //   41-84 -> blijf (neutrale band, voorkomt oscillatie)
    // total==0 na warmup: geen enkele template haalde de drempel -> drempel
    // omlaag (de keten wil niet opstarten).
    let dir: int64 = 0
    if ratio_x100 >= 85 { dir = -1 }
    if ratio_x100 <= 40 { dir = 1 }
    if total == 0 { dir = -1 }
    if dir == 0 {
        g_jit_autotune_last = g_jit_autotune_ticks
        return
    }
    let old_thr: int64 = g_jit_hit_threshold
    let new_thr: int64 = old_thr
    if dir == 1 {
        new_thr = old_thr + 2
        if new_thr > NDB_JIT_HIT_THR_MAX { new_thr = NDB_JIT_HIT_THR_MAX }
    } else {
        new_thr = ndb_jit_half(old_thr)
        if new_thr < NDB_JIT_HIT_THR_MIN { new_thr = NDB_JIT_HIT_THR_MIN }
    }
    if new_thr != old_thr {
        g_jit_hit_threshold = new_thr
        g_jit_autotune_adjusts = g_jit_autotune_adjusts + 1
        g_jit_autotune_last_dir = dir
    }
    g_jit_autotune_last = g_jit_autotune_ticks
}

// PRAGMA jit_autotune_resultset — 1 rij diagnostiek
pub fn ndb_jit_autotune_report() -> *ResultSet {
    let rs: *ResultSet = exec_alloc_resultset(1, 5)
    // internal-ref: executor-helpers i.p.v. directe rs.field[k] (cross-module safe)
    ndb_rs_set_colname(rs, 0, "autotune")
    ndb_rs_set_collen(rs, 0, 8)
    ndb_rs_set_coltype(rs, 0, 1)
    ndb_rs_set_colname(rs, 1, "threshold")
    ndb_rs_set_collen(rs, 1, 9)
    ndb_rs_set_coltype(rs, 1, 1)
    ndb_rs_set_colname(rs, 2, "ticks")
    ndb_rs_set_collen(rs, 2, 5)
    ndb_rs_set_coltype(rs, 2, 1)
    ndb_rs_set_colname(rs, 3, "adjusts")
    ndb_rs_set_collen(rs, 3, 8)
    ndb_rs_set_coltype(rs, 3, 1)
    ndb_rs_set_colname(rs, 4, "last_dir")
    ndb_rs_set_collen(rs, 4, 8)
    ndb_rs_set_coltype(rs, 4, 1)
    ndb_rs_set_data(rs, 0, 0, 5, g_jit_autotune_on)
    ndb_rs_set_data(rs, 0, 1, 5, g_jit_hit_threshold)
    ndb_rs_set_data(rs, 0, 2, 5, g_jit_autotune_ticks)
    ndb_rs_set_data(rs, 0, 3, 5, g_jit_autotune_adjusts)
    ndb_rs_set_data(rs, 0, 4, 5, g_jit_autotune_last_dir)
    return rs
}
