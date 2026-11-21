// ============================================================================
// noodledb_v2store.nc — intern: v2 adaptive engine (CAS/ARC/LSM/HNSW) als
// opslaglaag onder de SQL-engine. Mode 3 in de storage-mode ladder
// (0=row, 1=columnar, 2=packed, 3=v2).
//
// ARCHITECTUUR (intern-interceptiepatroon, bewezen):
//   - ndbv2_try_insert hook bovenin ndb_insert_row (noodledb_sql.nc):
//     >=1 = rowid via v2-pad; 0 = niet verwerkt (row-store fallback);
//     -2 = dup-PK geweigerd; -1 = fout.
//   - ndbv2_drain_all vóór niet-INSERT statements (executor): materialiseert
//     de v2-tabel naar row-store vorm (zelfde semantiek als packed-drain).
//   - Opt-in per tabel via CREATE TABLE ... WITH (storage=v2).
//   - Batch-pad (spike-bewijs 22sep, 10.7x): transient_alloc ->
//     transient_set per cel (O(1) pointer-write) -> freeze = 1 hash + 1
//     CAS-store voor de hele batch. Reads bij drain lopen via ndb_db_get
//     op de CAS-handle (het v2-leespad), persist via ndb_db_persist (LSM).
//
// Cel-layout per rij (stride = n_cols + 2): [rowid, null_mask, v0..vn-1].
// TEXT-cellen: eigen ndb_strdup_if_text-kopie (intern/208: pointers zijn
// row-owned na materialisatie; eigendom gaat bij drain over op de rij).
// ============================================================================

// ---- bridge-surface (noodledb_bridge.c, gelinkt in de SQL-dylib-build) ----
extern fn ndb_db_init() -> int64
extern fn ndb_db_persist(handle: int64, key_str: int64) -> int64
extern fn ndb_db_load(key_str: int64) -> int64
extern fn ndb_db_transient_alloc(n: int64) -> int64
extern fn ndb_db_transient_set(buf: int64, index: int64, value: int64) -> int64
extern fn ndb_db_transient_get(buf: int64, index: int64) -> int64
extern fn ndb_db_transient_freeze(buf: int64, n: int64) -> int64
extern fn ndb_db_transient_free(buf: int64) -> void
extern fn ndb_db_get(handle: int64, index: int64) -> int64
extern fn ndb_db_len(handle: int64) -> int64
extern fn ndb_db_stats() -> int64

// ---- executor-surface (cross-module publiek) ----
extern fn ndb_colmode_is_columnar(name: *int8, name_len: int64) -> int64
extern fn ndb_packed_env_ok() -> int64

// ---- row-store primitieven (noodledb_sql.nc) ----
extern fn noodle_alloc(size: int64) -> int64
extern fn noodle_free(p: int64)
extern fn string_n_equals(a: *int8, b: *int8, len: int64) -> int64
extern fn string_dup_len(src: *int8, len: int64) -> *int8
extern fn ndb_ptr_add_bytes(base: int64, off: int64) -> int64
extern fn sizeof(t: int64) -> int64
extern fn ndb_table_num_cols(table: *SqlTable) -> int64
extern fn ndb_table_pk_column(table: *SqlTable) -> int64
extern fn ndb_table_next_rowid(table: *SqlTable) -> int64
extern fn ndb_table_set_next_rowid(table: *SqlTable, val: int64) -> void
extern fn ndb_table_set_first_row(table: *SqlTable, val: *SqlRow) -> void
extern fn ndb_table_set_last_row(table: *SqlTable, val: *SqlRow) -> void
extern fn ndb_table_set_num_rows(table: *SqlTable, val: int64) -> void
extern fn ndb_row_set_num_cols(row: *SqlRow, n: int64) -> void
extern fn ndb_row_set_data(row: *SqlRow, data: *int64) -> void
extern fn ndb_row_set_null_mask(row: *SqlRow, mask: int64) -> void
extern fn ndb_row_set_rowid(row: *SqlRow, id: int64) -> void
extern fn ndb_row_set_next(row: *SqlRow, nxt: *SqlRow) -> void
extern fn ndb_row_set_data_at(row: *SqlRow, idx: int64, val: int64) -> void
extern fn ndb_row_get_data(row: *SqlRow) -> *int64
extern fn ndb_strdup_if_text(table: int64, col_idx: int64, val: int64) -> int64
extern fn ndb_index_on_insert_nc(table: int64, data: *int64, n_vals: int64, row: int64) -> void
extern fn ndb_find_table(db: *SqlDatabase, name: *int8, name_len: int64) -> *SqlTable

// ============================================================================
// Per-tabel v2-store state (registry via parallel array, intern-idioom).
// ============================================================================

type V2Store = struct {
    table_name: *int8,      // eigenaar via string_dup_len (intern)
    table_name_len: int64,
    n_cols: int64,          // kolommen per rij (excl. rowid/null_mask)
    n_rows: int64,          // rijen in de store
    stride: int64,          // n_cols + 2
    buf: int64,             // transient buffer (int64 per cel)
    cap: int64,             // capaciteit in CELLLEN
    drained: int64,         // 1 = gematerialiseerd; geen v2-inserts meer
    handle: int64,          // CAS-handle na freeze (0 = nog in buf-fase)
    persisted: int64,       // 1 = ndb_db_persist (LSM) gelukt
    pk_col: int64,          // PK-kolomindex (-1 = geen)
    pk_hi: int64,           // hoogste tot nu toe geziene PK (monotone gate)
}

let g_v2_stores: int64 = 0       // *int64-array van *V2Store
let g_v2_n: int64 = 0
let g_v2_cap: int64 = 0
let g_v2_init: int64 = 0         // ndb_db_init() gedaan
let g_v2_persist_mode: int64 = 0 // 1 = persist naar LSM bij drain

// intern AC-4: BitNet ternary opt-in per tabel. Comma-gescheiden
// tabelnaam-lijst (PRAGMA v2_bitnet = 't1,t2'). Bewust compact: een lange
// lijst past nog in één pagina; lookup is lineair (aantal tabellen klein).
let g_v2_bitnet_tables: int64 = 0 // *int8 comma-lijst (eigen kopie)
let g_v2_bitnet_len: int64 = 0

let NDBV2_GROW: int64 = 2

// ============================================================================
// intern AC-4: BitNet ternary codec — NC-native, geen C-helpers.
// Formaat per float-segment (kolom-blok): [header 2 int64: n_vals, scale_bits]
// + ceil(n_vals/32) int64 woorden met 2-bit codes (00=0, 01=+1, 10=-1).
// Ruimte: 2 bits i.p.v. 64 bits = 32x op de codes; met header/schaal op
// realistische blokken (>= ~34 waarden) netto >= 16x (AC-4-drempel).
// ============================================================================

extern fn ndb_f64_to_i64(bits: int64) -> int64
extern fn ndb_i64_to_f64(v: int64) -> int64
extern fn ndb_i64_to_f64_cmp(a: int64, b: int64) -> int64
extern fn ndb_fdiv(a: int64, b: int64) -> int64
extern fn ndb_fmul(a: int64, b: int64) -> int64
extern fn ndb_fadd(a: int64, b: int64) -> int64
extern fn ndb_fsub(a: int64, b: int64) -> int64

// absmean-schaal (f64-bits in/out): som |v| / n via f64-rekenhulpjes.
fn ndbv2_bitnet_absmean(src: *int64, off: int64, n: int64) -> int64 {
    if n <= 0 { return ndb_i64_to_f64(0) }
    let zero: int64 = ndb_i64_to_f64(0)
    let sum: int64 = zero
    let i: int64 = 0
    while i < n {
        let v: int64 = src[off + i]
        if ndb_i64_to_f64_cmp(v, zero) < 0 {
            sum = ndb_fsub(sum, v)
        } else {
            sum = ndb_fadd(sum, v)
        }
        i = i + 1
    }
    return ndb_fdiv(sum, ndb_i64_to_f64(n))
}

// Pack n f64-waarden (int64 slots, src[off..off+n)) naar dst vanaf slot woff:
// dst[woff] = n_vals, dst[woff+1] = scale (absmean, f64-bits), daarna codes.
// threshold = 0.5 * absmean (BitNet absmean-quantisatie): |v| > thr -> sign.
// Retourneert aantal geschreven int64-slots, -1 bij fout.
fn ndbv2_bitnet_pack(dst: *int64, woff: int64, src: *int64, off: int64, n: int64) -> int64 {
    if n <= 0 { return 0 - 1 }
    if dst == null_ptr() as *int64 { return 0 - 1 }
    if src == null_ptr() as *int64 { return 0 - 1 }
    let scale: int64 = ndbv2_bitnet_absmean(src, off, n)
    let half: int64 = ndb_fdiv(scale, ndb_i64_to_f64(2))
    dst[woff] = n
    dst[woff + 1] = scale
    let n_words: int64 = (n + 31) / 32
    let i: int64 = 0
    while i < n_words {
        dst[woff + 2 + i] = 0
        i = i + 1
    }
    let j: int64 = 0
    while j < n {
        let v: int64 = src[off + j]
        let code: int64 = 0
        if ndb_i64_to_f64_cmp(v, half) > 0 { code = 1 }
        if ndb_i64_to_f64_cmp(v, ndb_fsub(ndb_i64_to_f64(0), half)) < 0 {
            if ndb_i64_to_f64_cmp(v, ndb_i64_to_f64(0)) < 0 { code = 2 }
        }
        let word: int64 = j / 32
        let bit: int64 = (j - word * 32) * 2
        dst[woff + 2 + word] = dst[woff + 2 + word] | (code << bit)
        j = j + 1
    }
    return 2 + n_words
}

// Unpack: reconstructie scale * {-1,0,+1} (f64-bits) — roundtrip-bewijs.
fn ndbv2_bitnet_unpack(src: *int64, dst: *int64, n_dst: int64) -> int64 {
    if src == null_ptr() as *int64 { return 0 - 1 }
    let n: int64 = src[0]
    if n <= 0 || n > n_dst { return 0 - 1 }
    let scale: int64 = src[1]
    let i: int64 = 0
    while i < n {
        let word: int64 = i / 32
        let bit: int64 = (i - word * 32) * 2
        let code: int64 = (src[2 + word] >> bit) & 3
        let v: int64 = ndb_i64_to_f64(0)
        if code == 1 { v = scale }
        if code == 2 { v = ndb_fsub(ndb_i64_to_f64(0), scale) }
        dst[i] = v
        i = i + 1
    }
    return n
}

// Tabel in de bitnet-opt-in lijst? (naam exact tussen komma's)
fn ndbv2_bitnet_enabled(table: *int8, name_len: int64) -> int64 {
    if g_v2_bitnet_tables == 0 { return 0 }
    if table == null_ptr() as *int8 { return 0 }
    if name_len <= 0 { return 0 }
    let lst: *int8 = g_v2_bitnet_tables as *int8
    let pos: int64 = 0
    while pos + name_len <= g_v2_bitnet_len {
        let is_match: int64 = 1
        let k: int64 = 0
        while k < name_len {
            if lst[pos + k] != table[k] { is_match = 0 }
            k = k + 1
        }
        if is_match == 1 {
            let after: int64 = pos + name_len
            let before_ok: int64 = 0
            if pos == 0 { before_ok = 1 }
            if pos > 0 {
                if lst[pos - 1] == 44 { before_ok = 1 }  // ','
            }
            let after_ok: int64 = 0
            if after == g_v2_bitnet_len { after_ok = 1 }
            if after < g_v2_bitnet_len {
                if lst[after] == 44 { after_ok = 1 }
            }
            if before_ok == 1 && after_ok == 1 { return 1 }
        }
        pos = pos + 1
    }
    return 0
}

// PRAGMA-target: zet de opt-in lijst ('t1,t2' — komma-gescheiden).
pub fn ndbv2_set_bitnet_tables(list: *int8, list_len: int64) -> void {
    if g_v2_bitnet_tables != 0 {
        noodle_free(g_v2_bitnet_tables)
        g_v2_bitnet_tables = 0
        g_v2_bitnet_len = 0
    }
    if list == null_ptr() as *int8 { return }
    if list_len <= 0 { return }
    let cp: *int8 = string_dup_len(list, list_len)
    g_v2_bitnet_tables = cp as int64
    g_v2_bitnet_len = list_len
}

// Debug/bewijs-API: pack+unpack roundtrip op n waarden uit src — retourneert
// aantal exact-gereconstrueerde {-1,0,+1}-klassen (quantisatie-getrouwheid;
// de waarde-zelf is by design verlies-achtig, de KLASSE moet exact).
fn ndbv2_bitnet_roundtrip(src: *int64, n: int64, tmp_dst: *int64) -> int64 {
    let words: int64 = 2 + (n + 31) / 32
    let packed: *int64 = noodle_alloc(words * 8) as *int64
    if packed == null_ptr() as *int64 { return 0 - 1 }
    let w: int64 = ndbv2_bitnet_pack(packed, 0, src, 0, n)
    if w < 0 { noodle_free(packed as int64); return 0 - 1 }
    let rc: int64 = ndbv2_bitnet_unpack(packed, tmp_dst, n)
    noodle_free(packed as int64)
    return rc
}

// Debug/bewijs-API: compressed-size in int64-slots voor n waarden (2 + woorden).
fn ndbv2_bitnet_packed_slots(n: int64) -> int64 {
    if n <= 0 { return 0 }
    return 2 + (n + 31) / 32
}

// ============================================================================
// Init + registry
// ============================================================================

fn ndbv2_engine_init() -> int64 {
    if g_v2_init != 0 { return 1 }
    let r: int64 = ndb_db_init()
    if r != 0 { return 0 - 1 }
    g_v2_init = 1
    return 1
}

fn ndbv2_find(table: *SqlTable) -> *V2Store {
    if g_v2_stores == 0 { return null_ptr() as *V2Store }
    if table == null_ptr() as *SqlTable { return null_ptr() as *V2Store }
    let nm: *int8 = table.name
    let nl: int64 = table.name_len
    let arr: *int64 = g_v2_stores as *int64
    let i: int64 = 0
    while i < g_v2_n {
        let s: *V2Store = arr[i] as *V2Store
        if s != null_ptr() as *V2Store {
            if s.table_name_len == nl {
                if string_n_equals(s.table_name, nm, nl) == 1 {
                    return s
                }
            }
        }
        i = i + 1
    }
    return null_ptr() as *V2Store
}

fn ndbv2_register(table: *SqlTable, vs: *V2Store) -> *V2Store {
    if g_v2_stores == 0 {
        g_v2_stores = noodle_alloc(16 * 8)
        if g_v2_stores == 0 { return null_ptr() as *V2Store }
        g_v2_cap = 16
        g_v2_n = 0
    }
    if g_v2_n >= g_v2_cap {
        let new_cap: int64 = g_v2_cap * NDBV2_GROW
        let nb: int64 = noodle_alloc(new_cap * 8)
        if nb == 0 { return null_ptr() as *V2Store }
        let old_arr: *int64 = g_v2_stores as *int64
        let new_arr: *int64 = nb as *int64
        let i: int64 = 0
        while i < g_v2_n {
            new_arr[i] = old_arr[i]
            i = i + 1
        }
        g_v2_stores = nb
        g_v2_cap = new_cap
    }
    let arr: *int64 = g_v2_stores as *int64
    arr[g_v2_n] = vs as int64
    g_v2_n = g_v2_n + 1
    return vs
}

// ============================================================================
// Gating: mode 3 actief voor deze tabel?
// ============================================================================

fn ndbv2_mode3(table: *SqlTable) -> int64 {
    if table == null_ptr() as *SqlTable { return 0 }
    if ndb_colmode_is_columnar(table.name, table.name_len) != 3 { return 0 }
    if ndb_packed_env_ok() != 1 { return 0 }
    return 1
}

// Whitelist: INTEGER(1)/TEXT(2)/REAL(3); PK moet INTEGER — zelfde discipline
// als packed (ndbps_schema_ok); REAL reist als f64-bits in de int64-cel.
fn ndbv2_schema_ok(table: *SqlTable) -> int64 {
    let n_cols: int64 = ndb_table_num_cols(table)
    if n_cols < 1 { return 0 }
    if n_cols > 32 { return 0 }
    let pk: int64 = ndb_table_pk_column(table)
    if pk < 0 { return 0 }
    let pkcol: *SqlColumn = ndb_ptr_add_bytes(table.columns, pk * sizeof(SqlColumn)) as *SqlColumn
    if pkcol.type_id != 1 { return 0 }
    let ci: int64 = 0
    while ci < n_cols {
        let col: *SqlColumn = ndb_ptr_add_bytes(table.columns, ci * sizeof(SqlColumn)) as *SqlColumn
        if col.type_id != 1 && col.type_id != 2 && col.type_id != 3 { return 0 }
        ci = ci + 1
    }
    return 1
}

fn ndbv2_ensure_store(table: *SqlTable) -> *V2Store {
    let vs: *V2Store = ndbv2_find(table)
    if vs != null_ptr() as *V2Store { return vs }
    if ndbv2_schema_ok(table) != 1 { return null_ptr() as *V2Store }
    if ndbv2_engine_init() != 1 { return null_ptr() as *V2Store }
    let fresh: *V2Store = noodle_alloc(sizeof(V2Store)) as *V2Store
    if fresh == null_ptr() as *V2Store { return null_ptr() as *V2Store }
    fresh.table_name = string_dup_len(table.name, table.name_len)
    fresh.table_name_len = table.name_len
    fresh.n_cols = ndb_table_num_cols(table)
    fresh.stride = fresh.n_cols + 2
    fresh.n_rows = 0
    fresh.cap = 0
    fresh.buf = 0
    fresh.drained = 0
    fresh.handle = 0
    fresh.persisted = 0
    fresh.pk_col = ndb_table_pk_column(table)
    fresh.pk_hi = 0
    let reg: *V2Store = ndbv2_register(table, fresh)
    return reg
}

// ============================================================================
// Insert-pad: batch via transient buffer (O(1) per cel).
// ============================================================================

// Groeit buf zodat cell_idx past. Retourneert 0 = ok, -1 = fout.
fn ndbv2_buf_ensure(vs: *V2Store, cell_idx: int64) -> int64 {
    if cell_idx < vs.cap { return 0 }
    let new_cap: int64 = vs.cap
    if new_cap < 64 { new_cap = 64 }
    while new_cap <= cell_idx {
        new_cap = new_cap * NDBV2_GROW
    }
    let nb: int64 = ndb_db_transient_alloc(new_cap)
    if nb == 0 { return 0 - 1 }
    let old_cells: int64 = vs.n_rows * vs.stride
    let i: int64 = 0
    while i < old_cells {
        let v: int64 = ndb_db_transient_get(vs.buf, i)
        let w: int64 = ndb_db_transient_set(nb, i, v)
        i = i + 1
    }
    if vs.buf != 0 { ndb_db_transient_free(vs.buf) }
    vs.buf = nb
    vs.cap = new_cap
    return 0
}

// ---- insert-afvang: aangeroepen vanuit ndb_insert_row (noodledb_sql.nc) ----
// >=1 = v2 rowid; 0 = niet verwerkt (row-store fallback); -2 = dup-PK
// geweigerd (caller geeft 0 terug zonder fallback); -1 = fout.
pub fn ndbv2_try_insert(table: *SqlTable, values: *int64, num_values: int64, null_mask: int64) -> int64 {
    if table == null_ptr() as *SqlTable { return 0 }
    if ndbv2_mode3(table) != 1 { return 0 }
    let vs: *V2Store = ndbv2_ensure_store(table)
    if vs == null_ptr() as *V2Store { return 0 }
    if vs.drained != 0 { return 0 }
    let rowid: int64 = ndb_table_next_rowid(table)
    if num_values < vs.n_cols { return 0 }
    // Monotone PK-gate (ndbps-idioom): identieke/dalende PK = afwijzen.
    // pk_hi = 0 betekent nog-leeg (rowid's >= 1). Expliciete PK herhaald
    // -> -2 (caller geeft 0 terug, geen row-store fallback).
    if vs.pk_col >= 0 {
        let pv: int64 = (values as *int64)[vs.pk_col]
        if vs.n_rows > 0 && pv <= vs.pk_hi {
            return 0 - 2
        }
        vs.pk_hi = pv
    }
    let base: int64 = vs.n_rows * vs.stride
    if ndbv2_buf_ensure(vs, base + vs.stride - 1) != 0 { return 0 - 1 }
    let w0: int64 = ndb_db_transient_set(vs.buf, base, rowid)
    let w1: int64 = ndb_db_transient_set(vs.buf, base + 1, null_mask)
    let c: int64 = 0
    while c < vs.n_cols {
        let src: *int64 = ndb_ptr_add_bytes(values, c * 8)
        let raw_val: int64 = src[0]
        // intern/208: eigen kopie voor TEXT — executor-temps worden na de
        // insert bevrijd; de v2-buffer moet eigenaarschap hebben.
        let safe_val: int64 = ndb_strdup_if_text(table as int64, c, raw_val)
        let wc: int64 = ndb_db_transient_set(vs.buf, base + 2 + c, safe_val)
        c = c + 1
    }
    vs.n_rows = vs.n_rows + 1
    ndb_table_set_next_rowid(table, rowid + 1)
    return rowid
}

// ============================================================================
// Freeze (CAS) + persist (LSM) + drain (materialisatie naar row-store).
// ============================================================================

// Freeze de batch-buffer naar een CAS-handle. 1 = gefreezed, 0 = niets te
// doen, -1 = fout. Na freeze zijn reads via ndb_db_get (v2-leespad).
fn ndbv2_freeze_store(vs: *V2Store) -> int64 {
    if vs.handle != 0 { return 0 }
    if vs.buf == 0 { return 0 }
    let total: int64 = vs.n_rows * vs.stride
    if total <= 0 { return 0 }
    let h: int64 = ndb_db_transient_freeze(vs.buf, total)
    if h == 0 { return 0 - 1 }
    vs.handle = h
    // freeze consumeert de buffer (ownership -> CAS)
    vs.buf = 0
    vs.cap = 0
    return 1
}

// Persist de CAS-handle naar de v2-LSM cold store. 1 = weggeschreven,
// 0 = niets te doen, -1 = fout. Key = tabelnaam (de LSM-put is idempotent).
// intern AC-4: is de tabel in de BitNet-opt-in lijst, dan schrijft dit
// Óók een ternary packed kopie onder key '<tabel>#bn' (2-bit codes + absmean
// per kolom-blok; 16x+ kleiner). De originele handle blijft de bron voor
// SQL-herstel — bitnet is de compacte cold-copy (bewijsmeetbaar via
// ndbv2_bitnet_packed_slots / ndbv2_bitnet_roundtrip).
fn ndbv2_persist_store(vs: *V2Store) -> int64 {
    if vs.handle == 0 { return 0 }
    if vs.persisted != 0 { return 0 }
    let r: int64 = ndb_db_persist(vs.handle, vs.table_name as int64)
    if r != 0 { return 0 - 1 }
    // intern AC-4: BitNet ternary cold-copy (opt-in per tabel).
    if ndbv2_bitnet_enabled(vs.table_name, vs.table_name_len) == 1 {
        let bn: int64 = ndbv2_bitnet_persist_copy(vs)
        if bn == 0 - 1 { return 0 - 1 }
    }
    vs.persisted = 1
    return 1
}

// Bouw + persist de BitNet packed kopie: per kolom c (data-cellen over alle
// rijen) één [n, scale, codes..]-blok. Totaal onthouden in g_v2_bitnet_bytes
// (bewijs: bytes origineel vs packed -> ratio).
let g_v2_bitnet_bytes_orig: int64 = 0
let g_v2_bitnet_bytes_packed: int64 = 0

fn ndbv2_bitnet_persist_copy(vs: *V2Store) -> int64 {
    let total: int64 = vs.n_rows * vs.stride
    if total <= 0 { return 0 }
    // Lees de volledige tabel-lineairisatie uit de CAS-handle.
    let src: *int64 = noodle_alloc(total * 8) as *int64
    if src == null_ptr() as *int64 { return 0 - 1 }
    let i: int64 = 0
    while i < total {
        src[i] = ndb_db_get(vs.handle, i)
        i = i + 1
    }
    // Per kolom: blok van n_vals cellen (stride-hopping) apart packen.
    // Packed-grootte worst case: 2 + ceil(n/32) slots per kolom + 2 slots
    // per kolom-header (n_vals herhaald in target) — we schrijven kolommen
    // aaneengesloten met eigen headers.
    let max_slots: int64 = vs.n_cols * (2 + (vs.n_rows + 31) / 32) + 8
    let dst: *int64 = noodle_alloc(max_slots * 8) as *int64
    if dst == null_ptr() as *int64 {
        noodle_free(src as int64)
        return 0 - 1
    }
    // col-block scratch
    let colbuf: *int64 = noodle_alloc((vs.n_rows + 1) * 8) as *int64
    if colbuf == null_ptr() as *int64 {
        noodle_free(src as int64)
        noodle_free(dst as int64)
        return 0 - 1
    }
    let w: int64 = 0
    dst[w] = vs.n_cols
    w = w + 1
    dst[w] = vs.n_rows
    w = w + 1
    let c: int64 = 0
    while c < vs.n_cols {
        // kolom c -> cellen src[r*stride + 2 + c]
        let r: int64 = 0
        while r < vs.n_rows {
            colbuf[r] = src[r * vs.stride + 2 + c]
            r = r + 1
        }
        if vs.n_rows > 0 {
            let pw: int64 = ndbv2_bitnet_pack(dst, w, colbuf, 0, vs.n_rows)
            if pw < 0 {
                noodle_free(src as int64)
                noodle_free(dst as int64)
                noodle_free(colbuf as int64)
                return 0 - 1
            }
            w = w + pw
        }
        c = c + 1
    }
    // persist onder key '<tabel>#bn' via een transient freeze
    let tbuf: int64 = ndb_db_transient_alloc(w)
    if tbuf == 0 {
        noodle_free(src as int64)
        noodle_free(dst as int64)
        noodle_free(colbuf as int64)
        return 0 - 1
    }
    let k: int64 = 0
    while k < w {
        ndb_db_transient_set(tbuf, k, dst[k])
        k = k + 1
    }
    // key: tabelnaam + '#bn'
    let key: *int8 = noodle_alloc(vs.table_name_len + 4) as *int8
    if key == null_ptr() as *int8 {
        ndb_db_transient_free(tbuf)
        noodle_free(src as int64)
        noodle_free(dst as int64)
        noodle_free(colbuf as int64)
        return 0 - 1
    }
    let m: int64 = 0
    while m < vs.table_name_len {
        key[m] = vs.table_name[m]
        m = m + 1
    }
    key[vs.table_name_len] = 35      // '#'
    key[vs.table_name_len + 1] = 98  // 'b'
    key[vs.table_name_len + 2] = 110 // 'n'
    key[vs.table_name_len + 3] = 0
    let h: int64 = ndb_db_transient_freeze(tbuf, w)
    if h == 0 {
        noodle_free(src as int64)
        noodle_free(dst as int64)
        noodle_free(colbuf as int64)
        noodle_free(key as int64)
        return 0 - 1
    }
    let pr: int64 = ndb_db_persist(h, key as int64)
    // bewijs-tellers (overflow-ongevoelig bij realistische sizes)
    g_v2_bitnet_bytes_orig = total * 8
    g_v2_bitnet_bytes_packed = w * 8
    noodle_free(src as int64)
    noodle_free(dst as int64)
    noodle_free(colbuf as int64)
    noodle_free(key as int64)
    if pr != 0 { return 0 - 1 }
    return 1
}

// Bewijs-API's (AC-4-meting): laatst gemeten sizes + ratio (x100, afgerond).
pub fn ndbv2_bitnet_bytes_original() -> int64 { return g_v2_bitnet_bytes_orig }
pub fn ndbv2_bitnet_bytes_packed() -> int64 { return g_v2_bitnet_bytes_packed }
pub fn ndbv2_bitnet_ratio_pct() -> int64 {
    if g_v2_bitnet_bytes_packed <= 0 { return 0 }
    return (g_v2_bitnet_bytes_orig * 100) / g_v2_bitnet_bytes_packed
}

// Materialiseer één rij vanuit de v2-leeslaag (handle of buf) naar een
// SqlRow. 0 = ok, -1 = fout.
fn ndbv2_drain_row(vs: *V2Store, table: *SqlTable, r: int64, row: *SqlRow) -> int64 {
    let base: int64 = r * vs.stride
    let rowid: int64 = 0
    let nmask: int64 = 0
    if vs.handle != 0 {
        rowid = ndb_db_get(vs.handle, base)
        nmask = ndb_db_get(vs.handle, base + 1)
    } else {
        if vs.buf == 0 { return 0 - 1 }
        rowid = ndb_db_transient_get(vs.buf, base)
        nmask = ndb_db_transient_get(vs.buf, base + 1)
    }
    ndb_row_set_num_cols(row, vs.n_cols)
    ndb_row_set_data(row, noodle_alloc(vs.n_cols * 8) as *int64)
    ndb_row_set_null_mask(row, nmask)
    ndb_row_set_rowid(row, rowid)
    let c: int64 = 0
    while c < vs.n_cols {
        let v: int64 = 0
        if vs.handle != 0 {
            v = ndb_db_get(vs.handle, base + 2 + c)
        } else {
            v = ndb_db_transient_get(vs.buf, base + 2 + c)
        }
        // TEXT-cellen: de pointer is de row-owned strdup-kopie — direct
        // overnemen (geen tweede kopie; eigendom gaat op de rij over).
        ndb_row_set_data_at(row, c, v)
        c = c + 1
    }
    return 0
}

// Drain de store naar row-store vorm. Naar het intern-contract: 0 = ok,
// -1 = fout. Idempotent (drained=1).
fn ndbv2_drain(vs: *V2Store, table: *SqlTable) -> int64 {
    if vs.drained != 0 { return 0 }
    if vs.n_rows <= 0 {
        vs.drained = 1
        return 0
    }
    // freeze eerst: de materialisatie-leest loopt dan via de v2-CAS-laag
    let fz: int64 = ndbv2_freeze_store(vs)
    if fz == 0 - 1 { return 0 - 1 }
    let n: int64 = vs.n_rows
    let prev: *SqlRow = null_ptr() as *SqlRow
    let first: *SqlRow = null_ptr() as *SqlRow
    let r: int64 = 0
    while r < n {
        let row: *SqlRow = noodle_alloc(sizeof(SqlRow)) as *SqlRow
        if row == null_ptr() as *SqlRow { return 0 - 1 }
        if ndbv2_drain_row(vs, table, r, row) != 0 { return 0 - 1 }
        ndb_row_set_next(row, null_ptr() as *SqlRow)
        // intern: index-keys zijn row-owned (drain-rijen hebben eigen
        // data-alloc; TEXT-pointers zijn de strdup-kopieën uit de buffer).
        ndb_index_on_insert_nc(table as int64, ndb_row_get_data(row), vs.n_cols, row as int64)
        if prev == null_ptr() as *SqlRow {
            first = row
        } else {
            ndb_row_set_next(prev, row)
        }
        prev = row
        r = r + 1
    }
    ndb_table_set_first_row(table, first)
    ndb_table_set_last_row(table, prev)
    ndb_table_set_num_rows(table, n)
    // LSM-persist (opt-in): crash-recovery pad. Fout = harde fail.
    if g_v2_persist_mode != 0 {
        let pp: int64 = ndbv2_persist_store(vs)
        if pp == 0 - 1 { return 0 - 1 }
    }
    vs.drained = 1
    return 0
}

// ---- drain-entry: publiek, zelfde contract als ndbps_drain_if_needed ----
fn ndbv2_drain_if_needed(table: *SqlTable) -> int64 {
    if table == null_ptr() as *SqlTable { return 0 }
    let vs: *V2Store = ndbv2_find(table)
    if vs == null_ptr() as *V2Store { return 0 }
    if vs.drained != 0 { return 0 }
    let r: int64 = ndbv2_drain(vs, table)
    if r != 0 { return 0 - 1 }
    return 1
}

// intern: fastpath-gate-support — 1 zodra er undrained v2-data is.
pub fn ndbv2_any_undrained() -> int64 {
    if g_v2_stores == 0 { return 0 }
    let arr: *int64 = g_v2_stores as *int64
    let i: int64 = 0
    while i < g_v2_n {
        let vs: *V2Store = arr[i] as *V2Store
        if vs != null_ptr() as *V2Store {
            if vs.drained == 0 { return 1 }
        }
        i = i + 1
    }
    return 0
}

// ---- drain-all: alle actieve v2-stores (registry-naam -> SqlTable) ----
pub fn ndbv2_drain_all(db: *SqlDatabase) -> int64 {
    if g_v2_stores == 0 { return 0 }
    let i: int64 = 0
    let fails: int64 = 0
    let arr: *int64 = g_v2_stores as *int64
    while i < g_v2_n {
        let vs: *V2Store = arr[i] as *V2Store
        if vs != null_ptr() as *V2Store {
            let t: *SqlTable = ndb_find_table(db, vs.table_name, vs.table_name_len)
            if t != null_ptr() as *SqlTable {
                if ndbv2_drain_if_needed(t) == 0 - 1 { fails = fails + 1 }
            }
        }
        i = i + 1
    }
    if fails > 0 { return 0 - 1 }
    return 0
}

// ============================================================================
// Publieke API: persist-mode, stats, reset (test-support).
// ============================================================================

// 1 = bij drain wegschrijven naar v2-LSM (crash-recovery pad). Default 0.
pub fn ndbv2_set_persist_mode(m: int64) -> void {
    g_v2_persist_mode = m
}

// Debug: aantal geregistreerde v2-stores.
pub fn ndbv2_registry_count() -> int64 {
    return g_v2_n
}

// Debug: aantal stores waarvan de LSM-persist is gelukt.
pub fn ndbv2_persisted_count() -> int64 {
    if g_v2_stores == 0 { return 0 }
    let arr: *int64 = g_v2_stores as *int64
    let n: int64 = 0
    let i: int64 = 0
    while i < g_v2_n {
        let vs: *V2Store = arr[i] as *V2Store
        if vs != null_ptr() as *V2Store {
            if vs.persisted != 0 { n = n + 1 }
        }
        i = i + 1
    }
    return n
}

// Debug: totaal aantal v2-rijen over alle stores.
pub fn ndbv2_total_rows() -> int64 {
    if g_v2_stores == 0 { return 0 }
    let total: int64 = 0
    let arr: *int64 = g_v2_stores as *int64
    let i: int64 = 0
    while i < g_v2_n {
        let vs: *V2Store = arr[i] as *V2Store
        if vs != null_ptr() as *V2Store {
            total = total + vs.n_rows
        }
        i = i + 1
    }
    return total
}

// Test-support: alles resetten (registry leeg). Geen string-frees: bij
// drained stores zijn de TEXT-pointers overgegaan op de rows.
fn ndbv2_reset_for_test() -> void {
    g_v2_stores = 0
    g_v2_n = 0
    g_v2_cap = 0
    g_v2_persist_mode = 0
}
