// noodledb_packed_store.nc - internal-ref packed rij-store (laag 2, 20sep)
// PACKED storage engine voor NoodleDB: WITH (storage=packed).
//
// Doel (parent internal-ref): < 61176 KB RSS @1M rijen. Row-store = 174-185 MB
// (64B SqlRow + 24B data-arr per rij); packed = ~20 B/rij incl. PK-index.
//
// Vorm (laag-1 prototype bewezen, run-scratch/noo310/noo1029_packed_proto.c,
// commit 3eed6dc7c): per int-kolom zigzag-varint stream; per TEXT-kolom
// segmenten (64 KiB) met front-coding (restart 64) + LZ4 blokcompressie
// (internal-ref tier-2 codec, NC-native); u16 row-offsets binnen segment;
// dense PK-index via de bestaande internal-ref machinery van de tabel.
//
// Randvoorwaarden uit het ticket:
//  1. Stride-risico LAYER-1: geen enkele bestaande lezer geraakt.
//     Packed werkt via materialize-on-demand: SELECT materialiseert de
//     packed rijen als echte SqlRow's VOR de walk, de executor zelf
//     blijft onaangetast. INSERT-appends bumpen next_rowid als altijd.
//  2. internal-ref: next_rowid = authentieke highwater, nooit hergebruik.
//  3. MVCC/persistence/rollback: kill-switch - zodra een van de
//     beschermde paden actief is (mvcc-snapshot, triggers, wal,
//     persist, cdc) wordt er GEEN packed-vorm gebruikt; de INSERT-path
//     valt terug op het normale row-store pad.
//  4. Leespad: materialize voor walk; evaluators lezen gematerialiseerde
//     SqlRow's.
//  5. PERF-GATE PASS verplicht voor done.
//
// Cross-module let-constanten evalueren naar 0 in andere modules
// (internal-ref-les) - inline literals (mode 2) op call-sites buiten deze
// module.

// Runtime primitives (ndb_fast_stubs.c)
extern fn noodle_alloc(size: int64) -> int64
extern fn noodle_free(p: int64)
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> void

// LZ4 codec (noodledb_compression_t2.nc, internal-ref)
extern fn ndbc2_lz4_compress(src: int64, n: int64, out: int64) -> int64
extern fn ndbc2_lz4_decompress(src: int64, src_len: int64, out: int64, out_cap: int64) -> int64
extern fn ndbc2_lz4_bound(n: int64) -> int64

// Struct accessors + tabel-helpers (noodledb_sql.nc / executor)
extern fn ndb_table_num_cols(table: *SqlTable) -> int64
extern fn ndb_table_pk_column(table: *SqlTable) -> int64
extern fn ndb_table_next_rowid(table: *SqlTable) -> int64
extern fn ndb_table_set_next_rowid(table: *SqlTable, v: int64) -> void
extern fn ndb_table_set_num_rows(table: *SqlTable, v: int64) -> void
extern fn ndb_table_set_first_row(table: *SqlTable, val: *SqlRow) -> void
extern fn ndb_row_set_rowid(row: *SqlRow, v: int64) -> void
extern fn ndb_row_set_num_cols(row: *SqlRow, v: int64) -> void
extern fn ndb_row_set_data(row: *SqlRow, d: *int64) -> void
extern fn ndb_row_set_next(row: *SqlRow, val: *SqlRow) -> void

// Index helper (executor)
extern fn ndb_index_on_insert_nc(table_ptr: int64, values: *int64, num_cols: int64, row_ptr: int64) -> void

// String/array helpers (C-runtime + stdlib)
extern fn string_n_equals(a: *int8, b: *int8, len: int64) -> int64
extern fn string_dup_len(src: *int8, len: int64) -> *int8
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void
extern fn ndb_row_get_data(row: *SqlRow) -> *int64
extern fn ndb_table_set_last_row(table: *SqlTable, val: *SqlRow) -> void
extern fn ndb_row_set_null_mask(row: *SqlRow, m: int64) -> void

// ---- constanten ----
let NDBPS_SEG_RAW: int64 = 65536
let NDBPS_FC_RESTART: int64 = 64
let NDBPS_MAX_STORES: int64 = 128
let NDBPS_STAGE_CAP0: int64 = 8192
let NDBPS_NULL_OFF: int64 = 65535

// Packed store per tabel. Per text-slot: segmenten (flat 4-tuples);
// per int-slot: groeiende varint-buffer. row_off = u16 per (row,text-slot).
type PackedStore = struct {
    n_cols: int64,
    pk_col: int64,
    n_rows: int64,
    drained: int64,         // 1 = permanent terug naar row-store
    n_int_cols: int64,
    int_cols: *int64,       // kolom-idx per slot
    int_buf: *int64,        // buffer-ptr per slot
    int_len: *int64,
    int_cap: *int64,
    n_text_cols: int64,
    text_cols: *int64,      // kolom-idx per slot
    n_segs: *int64,         // per slot: aantal segmenten
    segs_flat: *int64,      // per slot: flat array 4 per segment
    segs_cap: *int64,       // per slot: segment-capaciteit
    stage_ptr: *int64,      // per slot: staging buffer
    stage_len: *int64,
    stage_cap: *int64,
    stage_rows: *int64,
    stage_fc: *int64,
    stage_prev: *int64,     // vorige string kopie (max 255 B)
    stage_prev_len: *int64,
    stage_first_row: *int64,
    row_off: *int64,        // flat u16-waarden: row * n_text_cols + slot
    row_off_cap: int64,
    nulls: *int64,          // per kolom: bitmap n_rows bits
    nulls_cap: *int64,      // per kolom: woord-capaciteit
    cache_ptr: *int64,      // per text-slot: decompressed segment
    cache_len: *int64,
    cache_seg: *int64,
    mat_head: *SqlRow,      // materialisatie (tijdelijk)
    mat_gen: int64,         // rowid-grens van de materialisatie
    pk_hi: int64,           // hoogste geziene PK-waarde (monotone gate)
    rowid_lo: int64,        // rowid van packed rij 0 (drain: rowid = lo + r)
    rowid_hi: int64         // authentieke high-water (internal-ref: nooit hergebruik)
}

// n int64-slots gealloceerd EN gezeroed (guard-corruptie-les 20sep:
// cap-administratie op garbage-heap sloeg groei-checks over → OOB writes)
fn ndbps_zalloc(n: int64) -> int64 {
    let buf: int64 = noodle_alloc(n * 8 + 8)
    if buf == 0 { return 0 }
    let i: int64 = 0
    while i <= n {
        ndb_arr_set(buf, i, 0)
        i = i + 1
    }
    return buf
}
// ---- registry: tabelnaam -> PackedStore (max 128) ----
// Naam als eigenaar (internal-ref-les): string_dup_len-kopie, los van arena's.
// Arrays GEZEROED: ndbps_find leest entries < g_ps_n alleen, maar zeroen
// is goedkoop en beschermt tegen off-by-one.
let g_ps_stores: int64 = 0
let g_ps_names: int64 = 0
let g_ps_name_lens: int64 = 0
let g_ps_n: int64 = 0

fn ndbps_registry_init() -> void {
    g_ps_stores = ndbps_zalloc(NDBPS_MAX_STORES)
    g_ps_names = ndbps_zalloc(NDBPS_MAX_STORES)
    g_ps_name_lens = ndbps_zalloc(NDBPS_MAX_STORES)
    g_ps_n = 0
}
// find: lookup op naam — retouneert 0 als de tabel geen store heeft.
fn ndbps_find(table: *SqlTable) -> *PackedStore {
    if g_ps_stores == 0 { return null_ptr() as *PackedStore }
    let i: int64 = 0
    while i < g_ps_n {
        let nm: *int8 = ndb_arr_get(g_ps_names, i) as *int8
        if nm == null_ptr() { i = i + 1; continue }
        if ndb_arr_get(g_ps_name_lens, i) == table.name_len {
            if string_n_equals(nm, table.name, table.name_len) == 1 {
                return ndb_arr_get(g_ps_stores, i) as *PackedStore
            }
        }
        i = i + 1
    }
    return null_ptr() as *PackedStore
}
// register: naam-kopie + store opslaan. Retourneert de store (of 0 bij vol).
fn ndbps_register(table: *SqlTable, ps: *PackedStore) -> *PackedStore {
    if g_ps_stores == 0 { ndbps_registry_init() }
    if g_ps_n >= NDBPS_MAX_STORES { return null_ptr() as *PackedStore }
    let own: *int8 = string_dup_len(table.name, table.name_len)
    if own == null_ptr() { return null_ptr() as *PackedStore }
    ndb_arr_set(g_ps_stores, g_ps_n, ps as int64)
    ndb_arr_set(g_ps_names, g_ps_n, own as int64)
    ndb_arr_set(g_ps_name_lens, g_ps_n, table.name_len)
    g_ps_n = g_ps_n + 1
    return ps
}

// ---- varint + zigzag (exact ndbc2-idioom uit noodledb_compression_t2.nc) ----
fn ndbps_zz_enc(v: int64) -> int64 {
    return (v << 1) ^ (v >> 63)
}

fn ndbps_zz_dec(v: int64) -> int64 {
    return ((v >> 1) & 9223372036854775807) ^ (0 - (v & 1))
}

fn ndbps_varint_write(buf: int64, pos: int64, v: int64) -> int64 {
    let rest: int64 = v
    let p: int64 = pos
    let cont: int64 = 1
    while cont == 1 {
        let b: int64 = rest & 127
        rest = (rest >> 7) & 144115188075855871
        if rest != 0 {
            ndb_byte_set(buf, p, b | 128)
        } else {
            ndb_byte_set(buf, p, b)
            cont = 0
        }
        p = p + 1
    }
    return p
}

// varint lezen; waarde in module-global (NC kan geen 2 waarden returnen)
let g_ndbps_varint_val: int64 = 0

fn ndbps_varint_read(buf: int64, pos: int64) -> int64 {
    let result: int64 = 0
    let shift: int64 = 0
    let p: int64 = pos
    let cont: int64 = 1
    while cont == 1 {
        let b: int64 = ndb_byte_get(buf, p)
        p = p + 1
        result = result | ((b & 127) << shift)
        if (b & 128) == 0 {
            cont = 0
        }
        shift = shift + 7
    }
    g_ndbps_varint_val = result
    return p
}

// waarde van de laatste varint_read ophalen
fn ndbps_varint_last() -> int64 {
    return g_ndbps_varint_val
}

// lengte van een varint zonder schrijven
fn ndbps_varint_len(v: int64) -> int64 {
    let n: int64 = 1
    let rest: int64 = (v >> 7) & 144115188075855871
    while rest != 0 {
        n = n + 1
        rest = (rest >> 7) & 144115188075855871
    }
    return n
}

// ---- staging buffer groei (per text-slot) ----
fn ndbps_stage_ensure(ps: *PackedStore, slot: int64, extra: int64) -> int64 {
    let cap: int64 = ndb_arr_get(ps.stage_cap, slot)
    let len: int64 = ndb_arr_get(ps.stage_len, slot)
    let need: int64 = len + extra
    if need <= cap { return 0 }
    let ncap: int64 = cap * 2
    if ncap < NDBPS_STAGE_CAP0 { ncap = NDBPS_STAGE_CAP0 }
    if ncap < need { ncap = need + NDBPS_STAGE_CAP0 }
    let old: int64 = ndb_arr_get(ps.stage_ptr, slot)
    let nb: int64 = noodle_alloc(ncap)
    if nb == 0 { return 0 - 1 }
    let i: int64 = 0
    while i < len {
        ndb_byte_set(nb, i, ndb_byte_get(old, i))
        i = i + 1
    }
    if old != 0 { noodle_free(old) }
    ndb_arr_set(ps.stage_ptr, slot, nb)
    ndb_arr_set(ps.stage_cap, slot, ncap)
    return 0
}

// common-prefix lengte t.o.v. prev-string (FC), max 255
fn ndbps_fc_common(prev: int64, prev_len: int64, s: int64, slen: int64) -> int64 {
    let m: int64 = prev_len
    if m > slen { m = slen }
    if m > 255 { m = 255 }
    let common: int64 = 0
    while common < m {
        if ndb_byte_get(prev, common) == ndb_byte_get(s, common) {
            common = common + 1
        } else {
            return common
        }
    }
    return common
}

// prev-string vasthouden voor FC (kopie, max 255 bytes)
fn ndbps_prev_update(ps: *PackedStore, slot: int64, s: int64, slen: int64) -> void {
    if slen > 255 {
        ndb_arr_set(ps.stage_prev_len, slot, 0)
        ndb_arr_set(ps.stage_fc, slot, 0)
        return
    }
    let prev: int64 = ndb_arr_get(ps.stage_prev, slot)
    let k: int64 = 0
    while k < slen {
        ndb_byte_set(prev, k, ndb_byte_get(s, k))
        k = k + 1
    }
    ndb_arr_set(ps.stage_prev_len, slot, slen)
}

// FC-record appenden aan staging (escape-vorm voor len > 255)
fn ndbps_stage_append(ps: *PackedStore, slot: int64, s: int64, slen: int64) -> int64 {
    let common: int64 = 0
    let fcc: int64 = ndb_arr_get(ps.stage_fc, slot)
    if fcc > 0 {
        let prev: int64 = ndb_arr_get(ps.stage_prev, slot)
        let prev_len: int64 = ndb_arr_get(ps.stage_prev_len, slot)
        common = ndbps_fc_common(prev, prev_len, s, slen)
    }
    let suffix: int64 = slen - common
    let need: int64 = 2 + suffix
    if slen > 255 { need = 4 + slen }
    if ndbps_stage_ensure(ps, slot, need) != 0 { return 0 - 1 }
    let base: int64 = ndb_arr_get(ps.stage_len, slot)
    let buf: int64 = ndb_arr_get(ps.stage_ptr, slot)
    if slen > 255 {
        ndb_byte_set(buf, base, 0)
        ndb_byte_set(buf, base + 1, 0)
        ndb_byte_set(buf, base + 2, slen & 255)
        ndb_byte_set(buf, base + 3, (slen >> 8) & 255)
        let k: int64 = 0
        while k < slen {
            ndb_byte_set(buf, base + 4 + k, ndb_byte_get(s, k))
            k = k + 1
        }
        ndb_arr_set(ps.stage_len, slot, base + 4 + slen)
    } else {
        ndb_byte_set(buf, base, common)
        ndb_byte_set(buf, base + 1, suffix)
        let k2: int64 = 0
        while k2 < suffix {
            ndb_byte_set(buf, base + 2 + k2, ndb_byte_get(s, common + k2))
            k2 = k2 + 1
        }
        ndb_arr_set(ps.stage_len, slot, base + 2 + suffix)
    }
    ndbps_prev_update(ps, slot, s, slen)
    ndb_arr_set(ps.stage_fc, slot, fcc + 1)
    return 0
}
// NULL-record: [0][1][0] — 3 bytes, onderscheidbaar van escape [0][0][u16].
// Render-decode van [0][1] levert een lege string (dec_len=1 met byte 0),
// maar drain gebruikt null-bitmap en negeert de staging-inhoud.
fn ndbps_stage_append_null(ps: *PackedStore, slot: int64) -> int64 {
    if ndbps_stage_ensure(ps, slot, 3) != 0 { return 0 - 1 }
    let base: int64 = ndb_arr_get(ps.stage_len, slot)
    let buf: int64 = ndb_arr_get(ps.stage_ptr, slot)
    ndb_byte_set(buf, base, 0)
    ndb_byte_set(buf, base + 1, 1)
    ndb_byte_set(buf, base + 2, 0)
    ndb_arr_set(ps.stage_len, slot, base + 3)
    ndbps_prev_update(ps, slot, 0, 0)
    ndb_arr_set(ps.stage_fc, slot, 0)
    return 0
}

// staging -> definitief LZ4-gecomprimeerd segment (per text-slot)
fn ndbps_stage_flush(ps: *PackedStore, slot: int64) -> int64 {
    let slen: int64 = ndb_arr_get(ps.stage_len, slot)
    if slen == 0 { return 0 }
    let bound: int64 = ndbc2_lz4_bound(slen)
    let comp: int64 = noodle_alloc(bound + 16)
    if comp == 0 { return 0 - 1 }
    let clen: int64 = ndbc2_lz4_compress(ndb_arr_get(ps.stage_ptr, slot), slen, comp)
    if clen < 0 {
        noodle_free(comp)
        return 0 - 1
    }
    // internal-ref: shrink-to-fit — de bound-buffer (65,6 KB per segment) werd
    // VASTGEHOUDEN; alleen de werkelijke clen-byte kopie blijft over. Scheelt
    // (bound - clen) per segment: ~30 MB @1M bij 64 KB-segmenten.
    let exact: int64 = noodle_alloc(clen + 1)
    if exact != 0 {
        let ci: int64 = 0
        while ci < clen {
            ndb_byte_set(exact, ci, ndb_byte_get(comp, ci))
            ci = ci + 1
        }
        noodle_free(comp)
        comp = exact
    }
    let raw_start_row: int64 = ndb_arr_get(ps.stage_first_row, slot)
    // segmenten-array groeit (flat 4 per segment)
    let ns: int64 = ndb_arr_get(ps.n_segs, slot)
    let cap: int64 = ndb_arr_get(ps.segs_cap, slot)
    if ns >= cap {
        let ncap: int64 = cap * 2
        if ncap < 8 { ncap = 8 }
        let old_flat: int64 = ndb_arr_get(ps.segs_flat, slot)
        let nf: int64 = noodle_alloc(ncap * 4 * 8)
        if nf == 0 {
            noodle_free(comp)
            return 0 - 1
        }
        let c: int64 = 0
        while c < ns * 4 {
            ndb_arr_set(nf, c, ndb_arr_get(old_flat, c))
            c = c + 1
        }
        if old_flat != 0 { noodle_free(old_flat) }
        ndb_arr_set(ps.segs_flat, slot, nf)
        ndb_arr_set(ps.segs_cap, slot, ncap)
    }
    let flat: int64 = ndb_arr_get(ps.segs_flat, slot)
    let o: int64 = ns * 4
    ndb_arr_set(flat as *int64, o, comp)
    ndb_arr_set(flat as *int64, o + 1, clen)
    ndb_arr_set(flat as *int64, o + 2, slen)
    ndb_arr_set(flat as *int64, o + 3, raw_start_row)
    ndb_arr_set(ps.n_segs, slot, ns + 1)
    // staging resetten (nieuwe buffer, oude vrijgeven)
    let old_stage: int64 = ndb_arr_get(ps.stage_ptr, slot)
    noodle_free(old_stage)
    ndb_arr_set(ps.stage_ptr, slot, 0)
    ndb_arr_set(ps.stage_len, slot, 0)
    ndb_arr_set(ps.stage_cap, slot, 0)
    ndb_arr_set(ps.stage_fc, slot, 0)
    ndb_arr_set(ps.stage_prev_len, slot, 0)
    return 0
}

// segment zoeken: laatste met first_row <= target (binair, per text-slot)
fn ndbps_seg_find(ps: *PackedStore, slot: int64, target_row: int64) -> int64 {
    let n: int64 = ndb_arr_get(ps.n_segs, slot)
    if n == 0 { return 0 - 1 }
    let flat: int64 = ndb_arr_get(ps.segs_flat, slot)
    let lo: int64 = 0
    let hi: int64 = n - 1
    while lo < hi {
        let mid: int64 = (lo + hi + 1) / 2
        if ndb_arr_get(flat, mid * 4 + 3) <= target_row {
            lo = mid
        } else {
            hi = mid - 1
        }
    }
    return lo
}

// render-cache verversen (indien nodig) en raw-buffer teruggeven
fn ndbps_seg_raw(ps: *PackedStore, slot: int64, seg: int64) -> int64 {
    let cached: int64 = ndb_arr_get(ps.cache_seg, slot)
    let ptr: int64 = ndb_arr_get(ps.cache_ptr, slot)
    if cached == seg && ptr != 0 { return ptr }
    let flat: int64 = ndb_arr_get(ps.segs_flat, slot)
    let comp: int64 = ndb_arr_get(flat, seg * 4)
    let clen: int64 = ndb_arr_get(flat, seg * 4 + 1)
    let raw_len: int64 = ndb_arr_get(flat, seg * 4 + 2)
    if comp == 0 || raw_len <= 0 { return 0 }
    let out: int64 = noodle_alloc(raw_len + 8)
    if out == 0 { return 0 }
    let rlen: int64 = ndbc2_lz4_decompress(comp, clen, out, raw_len)
    if rlen != raw_len {
        noodle_free(out)
        return 0
    }
    if ptr != 0 { noodle_free(ptr) }
    ndb_arr_set(ps.cache_ptr, slot, out)
    ndb_arr_set(ps.cache_len, slot, raw_len)
    ndb_arr_set(ps.cache_seg, slot, seg)
    return out
}

// string renderen: segment decomprimeren (cache) + FC-walk tot doel-record.
// out moet >= 256 bytes zijn; returnt lengte, of -1 bij fout.
fn ndbps_text_render(ps: *PackedStore, slot: int64, target_row: int64, out: int64) -> int64 {
    let seg: int64 = ndbps_seg_find(ps, slot, target_row)
    if seg < 0 { return 0 - 1 }
    let raw: int64 = ndbps_seg_raw(ps, slot, seg)
    if raw == 0 { return 0 - 1 }
    let flat: int64 = ndb_arr_get(ps.segs_flat, slot)
    let start_row: int64 = ndb_arr_get(flat, seg * 4 + 3)
    // walk van segmentbegin tot target
    let off: int64 = 0
    let r: int64 = start_row
    let common: int64 = 0
    let suffix: int64 = 0
    let dec_len: int64 = 0
    while r <= target_row {
        let b0: int64 = ndb_byte_get(raw, off)
        let b1: int64 = ndb_byte_get(raw, off + 1)
        if b0 == 0 && b1 == 0 {
            let lo: int64 = ndb_byte_get(raw, off + 2)
            let hi: int64 = ndb_byte_get(raw, off + 3)
            dec_len = lo + hi * 256
            let k: int64 = 0
            while k < dec_len {
                ndb_byte_set(out, k, ndb_byte_get(raw, off + 4 + k))
                k = k + 1
            }
            off = off + 4 + dec_len
        } else {
            common = b0
            suffix = b1
            let k2: int64 = 0
            while k2 < suffix {
                ndb_byte_set(out, common + k2, ndb_byte_get(raw, off + 2 + k2))
                k2 = k2 + 1
            }
            dec_len = common + suffix
            off = off + 2 + suffix
        }
        r = r + 1
    }
    ndb_byte_set(out, dec_len, 0)
    return dec_len
}

// ---- int-store: zigzag-varint stream per int-kolom ----
fn ndbps_int_append(ps: *PackedStore, slot: int64, v: int64) -> int64 {
    let zz: int64 = ndbps_zz_enc(v)
    let need: int64 = ndbps_varint_len(zz)
    let len: int64 = ndb_arr_get(ps.int_len, slot)
    let cap: int64 = ndb_arr_get(ps.int_cap, slot)
    if len + need > cap {
        let ncap: int64 = cap * 2
        if ncap < 4096 { ncap = 4096 }
        if ncap < len + need { ncap = len + need + 4096 }
        let old: int64 = ndb_arr_get(ps.int_buf, slot)
        let nb: int64 = noodle_alloc(ncap)
        if nb == 0 { return 0 - 1 }
        let i: int64 = 0
        while i < len {
            ndb_byte_set(nb, i, ndb_byte_get(old, i))
            i = i + 1
        }
        if old != 0 { noodle_free(old) }
        ndb_arr_set(ps.int_buf, slot, nb)
        ndb_arr_set(ps.int_cap, slot, ncap)
    }
    let buf: int64 = ndb_arr_get(ps.int_buf, slot)
    let nlen: int64 = ndbps_varint_write(buf, len, zz)
    ndb_arr_set(ps.int_len, slot, nlen)
    return 0
}

// int-waarde lezen op rij-index r. internal-ref: lineaire scan per lookup maakte
// de drain O(n²) (@1M > 20 min). Cache per SLOT: (buf, row) → leespositie
// in de varint-stream; opeenvolgende drain-lookups (r, r+1, ...) per slot
// hervatten vanaf de vorige positie i.p.v. terug naar 0. Drain itereert
// kolommen per rij (slot 0,1,2,...) dus een single-entry cache mist elke
// keer — vandaar per-slot entries (max 16 int-kolommen).
let g_ndbps_ia_buf: int64 = 0
let g_ndbps_ia_slot: int64 = 0 - 1
let g_ndbps_ia_row: int64 = 0 - 1
let g_ndbps_ia_pos: int64 = 0
// per-slot cache: [slot] = (buf, row, pos) — 16 slots × 3 velden
let g_ndbps_cab: int64 = 0
let g_ndbps_car: int64 = 0
let g_ndbps_cap: int64 = 0

fn ndbps_int_read(ps: *PackedStore, slot: int64, r: int64) -> int64 {
    let buf: int64 = ndb_arr_get(ps.int_buf, slot)
    if g_ndbps_cab == 0 {
        g_ndbps_cab = noodle_alloc(16 * 8 * 3)
        g_ndbps_car = g_ndbps_cab + 128
        g_ndbps_cap = g_ndbps_cab + 256
    }
    let p: int64 = 0
    let start: int64 = 0
    // per-slot cache-hit: zelfde buf op dit slot, gevraagde rij = vorige + 1
    let cb: int64 = ndb_arr_get(g_ndbps_cab, slot)
    if cb == buf {
        let cr: int64 = ndb_arr_get(g_ndbps_car, slot)
        if r == cr + 1 {
            p = ndb_arr_get(g_ndbps_cap, slot)
            start = r
        }
    }
    let i: int64 = start
    let val: int64 = 0
    while i <= r {
        p = ndbps_varint_read(buf, p)
        val = g_ndbps_varint_val
        i = i + 1
    }
    ndb_arr_set(g_ndbps_cab, slot, buf)
    ndb_arr_set(g_ndbps_car, slot, r)
    ndb_arr_set(g_ndbps_cap, slot, p)
    return ndbps_zz_dec(val)
}

// ---- row append: append naar int-streams + text-staging ----
// rowid 0-based intern: rij n krijgt row-index n (rowid = n+1 bij start 1).
fn ndbps_row_append(ps: *PackedStore, table: *SqlTable, values: *int64, null_mask: int64, rowid: int64) -> int64 {
    // monotone PK-gate VÓÓR alle appends: identieke/dalende PK = afwijzen
    // (rowid=0-signalering volgt engine-conventie internal-ref). pk_hi = 0
    // betekent nog-leeg (rij 0 met PK 0 kan niet bestaan: rowid's >= 1).
    let pkci: int64 = ps.pk_col
    if pkci >= 0 {
        let pv: int64 = ndb_arr_get(values, pkci)
        if ps.n_rows > 0 && pv <= ps.pk_hi {
            return 0 - 2
        }
    }
    // int-kolommen
    let s: int64 = 0
    while s < ps.n_int_cols {
        let ci: int64 = ndb_arr_get(ps.int_cols, s)
        let is_null: int64 = (null_mask >> ci) & 1
        let v: int64 = 0
        if is_null == 0 {
            v = ndb_arr_get(values, ci)
        }
        if is_null == 1 {
            if ndbps_null_bit_set(ps, ci, ps.n_rows) != 0 { return 0 - 1 }
        }
        if ndbps_int_append(ps, s, v) != 0 { return 0 - 1 }
        s = s + 1
    }
    // text-kolommen
    let t: int64 = 0
    while t < ps.n_text_cols {
        let ci: int64 = ndb_arr_get(ps.text_cols, t)
        let is_null: int64 = (null_mask >> ci) & 1
        let stage_len_before: int64 = ndb_arr_get(ps.stage_len, t)
        let srow: int64 = ndb_arr_get(ps.stage_rows, t)
        if srow == 0 {
            ndb_arr_set(ps.stage_first_row, t, ps.n_rows)
        }
        if is_null == 1 {
            if ndbps_null_bit_set(ps, ci, ps.n_rows) != 0 { return 0 - 1 }
            if ndbps_stage_append_null(ps, t) != 0 { return 0 - 1 }
        } else {
            let p: int64 = ndb_arr_get(values, ci)
            if p == 0 {
                if ndbps_stage_append_null(ps, t) != 0 { return 0 - 1 }
            } else {
                let slen: int64 = nc_strlen(p as *int8)
                if ndbps_stage_append(ps, t, p, slen) != 0 { return 0 - 1 }
            }
        }
        // offset per rij vastleggen (u16-ruimte; flush zorgt dat < 65535)
        if ndbps_rowoff_ensure(ps, ps.n_rows + 1) != 0 { return 0 - 1 }
        let stage_off: int64 = stage_len_before
        if stage_off > 65534 { stage_off = 65534 }
        ndbps_rowoff_set(ps, ps.n_rows, t, stage_off)
        ndb_arr_set(ps.stage_rows, t, srow + 1)
        // flush bij drempel: ná de append + offset-registratie
        if stage_len_before >= NDBPS_SEG_RAW {
            if ndbps_stage_flush(ps, t) != 0 { return 0 - 1 }
            ndb_arr_set(ps.stage_rows, t, 0)
        }
        t = t + 1
    }
    ps.n_rows = ps.n_rows + 1
    if ps.rowid_lo == 0 { ps.rowid_lo = rowid }
    ps.rowid_hi = rowid
    if pkci >= 0 {
        ps.pk_hi = ndb_arr_get(values, pkci)
    }
    return 0
}
// ---- null-bitmap per kolom: dynamisch groeiende int64-woorden ----
// cap-administratie in ps.nulls_cap (per kolom); nulls[col] = woord-array.
fn ndbps_null_grow(ps: *PackedStore, col: int64, need_words: int64) -> int64 {
    let cap: int64 = ndb_arr_get(ps.nulls_cap, col)
    if cap >= need_words { return 0 }
    let ncap: int64 = cap * 2
    if ncap < 64 { ncap = 64 }
    if ncap < need_words { ncap = need_words }
    let nb: int64 = noodle_alloc(ncap * 8 + 8)
    if nb == 0 { return 0 - 1 }
    let i: int64 = 0
    while i < cap {
        let old: int64 = ndb_arr_get(ps.nulls, col)
        if old != 0 { ndb_arr_set(nb, i, ndb_arr_get(old, i)) }
        i = i + 1
    }
    return ndbps_null_grow_tail(ps, col, nb, ncap, i)
}
// staart van ndbps_null_grow: zero-fill nieuwe woorden + swap.
fn ndbps_null_grow_tail(ps: *PackedStore, col: int64, nb: int64, ncap: int64, from_idx: int64) -> int64 {
    let i: int64 = from_idx
    while i < ncap {
        ndb_arr_set(nb, i, 0)
        i = i + 1
    }
    let old: int64 = ndb_arr_get(ps.nulls, col)
    if old != 0 { noodle_free(old) }
    ndb_arr_set(ps.nulls, col, nb)
    ndb_arr_set(ps.nulls_cap, col, ncap)
    return 0
}

fn ndbps_null_bit_set(ps: *PackedStore, col: int64, r: int64) -> int64 {
    let w: int64 = r / 64
    if ndbps_null_grow(ps, col, w + 1) != 0 { return 0 - 1 }
    let p2: int64 = ndb_arr_get(ps.nulls, col)
    ndb_arr_set(p2, w, ndb_arr_get(p2, w) | (1 << (r % 64)))
    return 0
}

fn ndbps_null_bit_get(ps: *PackedStore, col: int64, r: int64) -> int64 {
    let w: int64 = r / 64
    if ndb_arr_get(ps.nulls_cap, col) <= w { return 0 }
    return (ndb_arr_get(ndb_arr_get(ps.nulls, col), w) >> (r % 64)) & 1
}

// ---- row-offset directory: u16-packed per (row, text-slot) ----
// internal-ref: int64-slot kostte 8 B/rij (6 MB extra @1M); u16-packing via
// byte-accessors brengt dat terug naar 2 B/rij (prototype-vorm).
// Offset-waarden < 65535 gegarandeerd door de flush-drempel NDBPS_SEG_RAW.
fn ndbps_u16_set(buf: int64, idx: int64, v: int64) -> void {
    ndb_byte_set(buf, idx * 2, v & 255)
    ndb_byte_set(buf, idx * 2 + 1, (v >> 8) & 255)
}

fn ndbps_u16_get(buf: int64, idx: int64) -> int64 {
    return ndb_byte_get(buf, idx * 2) | (ndb_byte_get(buf, idx * 2 + 1) << 8)
}

fn ndbps_rowoff_ensure(ps: *PackedStore, rows: int64) -> int64 {
    if ps.n_text_cols == 0 { return 0 }
    let need: int64 = (rows + 1) * ps.n_text_cols
    if need <= ps.row_off_cap { return 0 }
    let ncap: int64 = ps.row_off_cap * 2
    if ncap < 1024 { ncap = 1024 }
    if ncap < need { ncap = need + 1024 }
    let nb: int64 = noodle_alloc(ncap * 2)
    if nb == 0 { return 0 - 1 }
    let i: int64 = 0
    while i < ps.row_off_cap {
        ndbps_u16_set(nb, i, ndbps_u16_get(ps.row_off, i))
        i = i + 1
    }
    if ps.row_off != null_ptr() { noodle_free(ps.row_off) }
    ps.row_off = nb
    ps.row_off_cap = ncap
    return 0
}

fn ndbps_rowoff_set(ps: *PackedStore, r: int64, slot: int64, off: int64) -> void {
    let idx: int64 = r * ps.n_text_cols + slot
    ndbps_u16_set(ps.row_off, idx, off)
}

fn ndbps_rowoff_get(ps: *PackedStore, r: int64, slot: int64) -> int64 {
    let idx: int64 = r * ps.n_text_cols + slot
    return ndbps_u16_get(ps.row_off, idx)
}
// ---- create: store voor tabel aanmaken (kolomtype-scan) ----
// hulp: n int64-slots alloceren (minimaal 1; GEZEROED — cap-administratie
// moet 0 starten, anders slaat groei-checks over bij heap-garbage → OOB)
fn ndbps_slots(n: int64) -> *int64 {
    let k: int64 = n
    if k < 1 { k = 1 }
    let buf: *int64 = noodle_alloc(k * 8 + 8) as *int64
    if buf == null_ptr() as *int64 { return buf }
    let i: int64 = 0
    while i <= k {
        ndb_arr_set(buf, i, 0)
        i = i + 1
    }
    return buf
}

fn ndbps_create(table: *SqlTable) -> *PackedStore {
    if g_ps_stores == null_ptr() { ndbps_registry_init() }
    if g_ps_n >= NDBPS_MAX_STORES { return null_ptr() as *PackedStore }
    let n_cols: int64 = ndb_table_num_cols(table)
    let ps: *PackedStore = noodle_alloc(sizeof(PackedStore)) as *PackedStore
    if ps == null_ptr() as *PackedStore { return null_ptr() as *PackedStore }
    // PackedStore zeroen: niet-toegewezen velden (cache_*, mat_*) moeten 0
    // zijn i.p.v. heap-garbage (zelfde les als ndbps_slots).
    let zi: int64 = 0
    let nwords: int64 = sizeof(PackedStore) / 8
    while zi < nwords {
        ndb_arr_set(ps as *int64, zi, 0)
        zi = zi + 1
    }
    ps.n_cols = n_cols
    ps.pk_col = ndb_table_pk_column(table)
    ps.n_rows = 0
    ps.drained = 0
    ps.rowid_lo = 0
    ps.rowid_hi = 0
    ps.row_off = null_ptr()
    ps.row_off_cap = 0
    ps.mat_head = null_ptr()
    ps.mat_gen = 0
    ps.pk_hi = 0
    // kolom-indeling: int-familie vs TEXT (TEXT-kolommen aparte stores)
    let n_int: int64 = 0
    let n_txt: int64 = 0
    let ci: int64 = 0
    while ci < n_cols {
        let col: *SqlColumn = ndb_ptr_add_bytes(table.columns, ci * sizeof(SqlColumn)) as *SqlColumn
        if col.type_id == 2 {
            n_txt = n_txt + 1
        } else {
            n_int = n_int + 1
        }
        ci = ci + 1
    }
    ps.n_int_cols = n_int
    ps.n_text_cols = n_txt
    ps.int_cols = ndbps_slots(n_int)
    ps.int_buf = ndbps_slots(n_int)
    ps.int_len = ndbps_slots(n_int)
    ps.int_cap = ndbps_slots(n_int)
    ps.text_cols = ndbps_slots(n_txt)
    ps.n_segs = ndbps_slots(n_txt)
    // segs_flat: 4 int64's per segment (comp,clen,raw_len,first_row); cap in
    // segmenten (niet slots) — segmenten zelf apart via de groei-lus hierboven
    ps.segs_flat = ndbps_slots(n_txt)
    ps.segs_cap = ndbps_slots(n_txt)
    ps.stage_ptr = ndbps_slots(n_txt)
    ps.stage_len = ndbps_slots(n_txt)
    ps.stage_cap = ndbps_slots(n_txt)
    ps.stage_rows = ndbps_slots(n_txt)
    ps.stage_fc = ndbps_slots(n_txt)
    ps.stage_prev = ndbps_slots(n_txt)
    ps.stage_prev_len = ndbps_slots(n_txt)
    ps.stage_first_row = ndbps_slots(n_txt)
    ps.nulls = ndbps_slots(n_cols)
    ps.nulls_cap = ndbps_slots(n_cols)
    ps.cache_ptr = ndbps_slots(n_txt)
    ps.cache_len = ndbps_slots(n_txt)
    ps.cache_seg = ndbps_slots(n_txt)
    // per-slot init: kolom-idx invullen, stage_prev krijgt 256-byte buffer
    let ii: int64 = 0
    let i_slot: int64 = 0
    let t_slot: int64 = 0
    while ii < n_cols {
        let col2: *SqlColumn = ndb_ptr_add_bytes(table.columns, ii * sizeof(SqlColumn)) as *SqlColumn
        if col2.type_id == 2 {
            ndb_arr_set(ps.text_cols, t_slot, ii)
            let pv: int64 = noodle_alloc(256)
            if pv != 0 { ndb_arr_set(ps.stage_prev, t_slot, pv) }
            t_slot = t_slot + 1
        } else {
            ndb_arr_set(ps.int_cols, i_slot, ii)
            i_slot = i_slot + 1
        }
        ii = ii + 1
    }
    return ps
}

// ---- drain: één rij bouwen (int + text + null-mask) ----
let g_ndbps_drain_buf: int64 = 0

fn ndbps_drain_row_inner(ps: *PackedStore, table: *SqlTable, r: int64, row: *SqlRow) -> int64 {
    if g_ndbps_drain_buf == 0 {
        g_ndbps_drain_buf = noodle_alloc(65536 + 16)
    }
    ndb_row_set_num_cols(row, ps.n_cols)
    let data: *int64 = noodle_alloc(ps.n_cols * 8) as *int64
    if data == null_ptr() as *int64 { return 0 - 1 }
    ndb_row_set_data(row, data)
    ndb_row_set_rowid(row, ps.rowid_lo + r)
    let nm: int64 = 0
    // int-kolommen
    let s: int64 = 0
    while s < ps.n_int_cols {
        let ci: int64 = ndb_arr_get(ps.int_cols, s)
        let v: int64 = ndbps_int_read(ps, s, r)
        ndb_row_set_data_at(row, ci, v)
        if ndbps_null_bit_get(ps, ci, r) == 1 {
            nm = nm | (1 << ci)
        }
        s = s + 1
    }
    // text-kolommen
    let t: int64 = 0
    while t < ps.n_text_cols {
        let ci: int64 = ndb_arr_get(ps.text_cols, t)
        if ndbps_null_bit_get(ps, ci, r) != 1 {
            let dec_len: int64 = ndbps_text_render(ps, t, r, g_ndbps_drain_buf)
            if dec_len < 0 { return 0 - 1 }
            let cp: int64 = noodle_alloc(dec_len + 1)
            if cp == 0 { return 0 - 1 }
            let k: int64 = 0
            while k < dec_len {
                ndb_byte_set(cp, k, ndb_byte_get(g_ndbps_drain_buf, k))
                k = k + 1
            }
            ndb_byte_set(cp, dec_len, 0)
            ndb_row_set_data_at(row, ci, cp)
        } else {
            nm = nm | (1 << ci)
        }
        t = t + 1
    }
    ndb_row_set_null_mask(row, nm)
    return 0
}

// ---- drain: volledige tabel materialiseren ----
fn ndbps_drain(ps: *PackedStore, table: *SqlTable) -> int64 {
    let t: int64 = 0
    while t < ps.n_text_cols {
        if ndbps_stage_flush(ps, t) != 0 { return 0 - 1 }
        t = t + 1
    }
    let n: int64 = ps.n_rows
    let prev: *SqlRow = null_ptr() as *SqlRow
    let first: *SqlRow = null_ptr() as *SqlRow
    let r: int64 = 0
    while r < n {
        let row: *SqlRow = noodle_alloc(sizeof(SqlRow)) as *SqlRow
        if row == null_ptr() as *SqlRow { return 0 - 1 }
        let ok: int64 = ndbps_drain_row_inner(ps, table, r, row)
        if ok != 0 { return 0 - 1 }
        ndb_row_set_next(row, null_ptr() as *SqlRow)
        // internal-ref: index-keys moeten ROW-OWNED kopie zijn — drain gebruikt
        // per-rij alloc'd data, dus hier is ndb_row_get_data(row) correct.
        ndb_index_on_insert_nc(table as int64, ndb_row_get_data(row), ps.n_cols, row as int64)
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
    ps.drained = 1
    ndbps_drain_free(ps)
    return 0
}
// ---- drain-epiloog: packed buffers bevrijden na materialisatie ----
// Zonder free verdubbelt de RSS na drain i.p.v. te dalen. int-streams,
// segmenten, staging, null-bitmaps en row_offsets gaan weg; de registry-
// entry blijft (drained=1 voorkomt hergebruik voor inserts).
fn ndbps_drain_free(ps: *PackedStore) -> void {
    let s: int64 = 0
    while s < ps.n_int_cols {
        let b: int64 = ndb_arr_get(ps.int_buf, s)
        if b != 0 { noodle_free(b) }
        s = s + 1
    }
    let t: int64 = 0
    while t < ps.n_text_cols {
        let ns: int64 = ndb_arr_get(ps.n_segs, t)
        let flat: int64 = ndb_arr_get(ps.segs_flat, t)
        let i: int64 = 0
        while i < ns {
            let segp: int64 = ndb_arr_get(flat, i * 4)
            if segp != 0 { noodle_free(segp) }
            i = i + 1
        }
        if flat != 0 { noodle_free(flat) }
        let st: int64 = ndb_arr_get(ps.stage_ptr, t)
        if st != 0 { noodle_free(st) }
        let pv: int64 = ndb_arr_get(ps.stage_prev, t)
        if pv != 0 { noodle_free(pv) }
        let cp: int64 = ndb_arr_get(ps.cache_ptr, t)
        if cp != 0 { noodle_free(cp) }
        t = t + 1
    }
    let c: int64 = 0
    while c < ps.n_cols {
        let nb: int64 = ndb_arr_get(ps.nulls, c)
        if nb != 0 { noodle_free(nb) }
        c = c + 1
    }
    if ps.row_off != null_ptr() { noodle_free(ps.row_off) }
}
// ---- publieke API: kill-switch + hooks ----
// Cross-module let = 0 (internal-ref-les): mode-2 check staat in de EXECUTOR.
extern fn ndb_colmode_packed(name: *int8, name_len: int64) -> int64
extern fn ndb_packed_env_ok() -> int64

fn ndbps_mode_active_for_insert(table: *SqlTable) -> int64 {
    if table == null_ptr() as *SqlTable { return 0 }
    if ndb_colmode_packed(table.name, table.name_len) != 1 { return 0 }
    if ndb_packed_env_ok() != 1 { return 0 }
    if ndbps_schema_ok(table) != 1 { return 0 }
    return 1
}

// lazy store-creatie: eerste insert op een mode-2 tabel zonder store.
fn ndbps_ensure_store(table: *SqlTable) -> *PackedStore {
    let ps: *PackedStore = ndbps_find(table)
    if ps != null_ptr() as *PackedStore { return ps }
    if ndbps_schema_ok(table) != 1 { return null_ptr() as *PackedStore }
    let fresh: *PackedStore = ndbps_create(table)
    if fresh == null_ptr() as *PackedStore { return null_ptr() as *PackedStore }
    let reg: *PackedStore = ndbps_register(table, fresh)
    return reg
}
// schema-check: strikte whitelist. Alleen INTEGER + TEXT; PK moet INTEGER;
// geen tweede UNIQUE-kolom; geen CHECK/FK; geen NOT NULL buiten PK.
fn ndbps_schema_ok(table: *SqlTable) -> int64 {
    let n_cols: int64 = ndb_table_num_cols(table)
    if n_cols < 1 { return 0 }
    if n_cols > 32 { return 0 }
    let pk: int64 = table.pk_column
    if pk < 0 { return 0 }
    let col0: *SqlColumn = ndb_ptr_add_bytes(table.columns, pk * sizeof(SqlColumn)) as *SqlColumn
    if col0.type_id != 1 { return 0 }
    let ci: int64 = 0
    while ci < n_cols {
        let col: *SqlColumn = ndb_ptr_add_bytes(table.columns, ci * sizeof(SqlColumn)) as *SqlColumn
        if col.type_id != 1 && col.type_id != 2 { return 0 }
        ci = ci + 1
    }
    return 1
}
// ---- executor-hooks: dunne wrappers (nog niet gerefereerd) ----
// ndbps_hook_create is komen te vervallen: registratie loopt via
// ndb_colmode_register_packed (executor) + ndbps_ensure_store (lazy).

// debug-helper: aantal geregistreerde packed stores (0 bij geen).
fn ndbps_registry_count() -> int64 {
    if g_ps_stores == 0 { return 0 }
    return g_ps_n
}
// internal-ref debug: totaal aantal bytes in alle buffers van store[0]-vorm.
// Per store: int-streams + staging + segmenten + row_off + nulls.
// Retourneert bytes; -1 = geen store. (Diagnostiek voor de RSS-decompositie.)
fn ndbps_debug_bytes() -> int64 {
    if g_ps_stores == 0 { return 0 - 1 }
    let i: int64 = 0
    let total: int64 = 0
    while i < g_ps_n {
        let ps: *PackedStore = ndb_arr_get(g_ps_stores, i) as *PackedStore
        if ps != null_ptr() as *PackedStore {
            let s: int64 = 0
            while s < ps.n_int_cols {
                total = total + ndb_arr_get(ps.int_cap, s)
                s = s + 1
            }
            let t: int64 = 0
            while t < ps.n_text_cols {
                total = total + ndb_arr_get(ps.stage_cap, t)
                let ns: int64 = ndb_arr_get(ps.n_segs, t)
                let flat: int64 = ndb_arr_get(ps.segs_flat, t)
                let si: int64 = 0
                while si < ns {
                    let comp: int64 = ndb_arr_get(flat, si * 4)
                    let clen: int64 = ndb_arr_get(flat, si * 4 + 1)
                    if comp != 0 { total = total + clen + 16 }
                    si = si + 1
                }
                total = total + ndb_arr_get(ps.segs_cap, t) * 32
                t = t + 1
            }
            total = total + ps.row_off_cap * 2
            let c: int64 = 0
            while c < ps.n_cols {
                total = total + ndb_arr_get(ps.nulls_cap, c) * 8
                c = c + 1
            }
        }
        i = i + 1
    }
    return total
}
// ---- insert-afvang: aangeroepen vanuit ndb_insert_row (sql.nc) ----
// >=1 = packed rowid; 0 = niet verwerkt (row-store fallback); -2 = dup-PK
// geweigerd (caller geeft 0 terug zonder fallback); -1 = fout.
// Volgorde: colmode/env/schema checken, DAN pas store ensured (lazy).
pub fn ndbps_try_insert(table: *SqlTable, values: *int64, num_values: int64, null_mask: int64) -> int64 {
    if table == null_ptr() as *SqlTable { return 0 }
    if ndb_colmode_packed(table.name, table.name_len) != 1 { return 0 }
    if ndb_packed_env_ok() != 1 { return 0 }
    if ndbps_schema_ok(table) != 1 { return 0 }
    let ps: *PackedStore = ndbps_ensure_store(table)
    if ps == null_ptr() as *PackedStore { return 0 }
    if ps.drained != 0 { return 0 }
    // rowid = next_rowid (authentieke highwater, internal-ref)
    let rowid: int64 = ndb_table_next_rowid(table)
    if num_values < ps.n_cols { return 0 }
    let r: int64 = ndbps_row_append(ps, table, values, null_mask, rowid)
    if r == 0 - 2 { return 0 - 2 }
    if r != 0 { return 0 - 1 }
    ndb_table_set_next_rowid(table, rowid + 1)
    return rowid
}
// ---- drain-entry: publiek, aangeroepen vanuit executor-dispatcher ----
// Materialiseert de packed tabel naar row-store vorm vóór elke niet-INSERT
// statement. Retourneert 0 = geen store/niet-drained/ok, -1 = fout.
fn ndbps_drain_if_needed(table: *SqlTable) -> int64 {
    if table == null_ptr() as *SqlTable { return 0 }
    let ps: *PackedStore = ndbps_find(table)
    if ps == null_ptr() as *PackedStore { return 0 }
    if ps.drained != 0 { return 0 }
    if ndb_colmode_packed(table.name, table.name_len) != 1 { return 0 }
    let r: int64 = ndbps_drain(ps, table)
    if r != 0 { return 0 - 1 }
    return 1
}
// ---- drain-all: alle actieve packed stores drainen ----
// Aangeroepen vanuit executor-dispatcher (niet-INSERT) en SELECT-fastpaths.
// Werkt via registry-namen -> ndb_find_table -> SqlTable-ptr.
extern fn ndb_find_table(db: *SqlDatabase, name: *int8, name_len: int64) -> *SqlTable

pub fn ndbps_drain_all(db: *SqlDatabase) -> int64 {
    if g_ps_stores == 0 { return 0 }
    let i: int64 = 0
    let fails: int64 = 0
    while i < g_ps_n {
        let nm: *int8 = ndb_arr_get(g_ps_names, i) as *int8
        let nl: int64 = ndb_arr_get(g_ps_name_lens, i)
        if nm != null_ptr() {
            let t: *SqlTable = ndb_find_table(db, nm, nl)
            if t != null_ptr() as *SqlTable {
                // internal-ref fix: drain_if_needed retourneert 1 = gedrained,
                // 0 = niets te doen, -1 = fout. Alleen -1 is een fail.
                if ndbps_drain_if_needed(t) == 0 - 1 { fails = fails + 1 }
            }
        }
        i = i + 1
    }
    if fails > 0 { return 0 - 1 }
    return 0
}
// ---- INSERT-prefix detectie (raw SQL, pre-parse) ----
// Hergebruikt ndb_fp_tok_eq (case-insensitive, zelfde fastpath-idioom).
// Fout-positief ("INSERTX") = alleen een extra drain: correctheid intact.
extern fn ndb_fp_tok_eq(sql: *int8, start: int64, end: int64, kw: *int8, kw_len: int64) -> int64

pub fn ndbps_is_insert_sql(sql: *int8, sql_len: int64) -> int64 {
    if sql == null_ptr() { return 0 }
    if sql_len < 6 { return 0 }
    return ndb_fp_tok_eq(sql, 0, 6, "INSERT" as *int8, 6)
}

// ══════════════════════════════════════════════════════════════════
// internal-ref: SELECT-LEESPAD PACKED — RENDER ON DEMAND (internal-ref stap 5)
//
// Doel: count/min/max, punt-lookup en WHERE-scans op packed tabellen
// ZONDER ndbps_drain (geen 1M SqlRow-materialisatie, geen ~200 MB
// RSS-piek). De executor blijft onaangetast: render gebeurt in deze
// opslaglaag (view-laag), niet in elke evaluator.
//
// Vorm: scan-cursor leest int-streams sequentieel (per-slot varint-cache
// uit internal-ref) en text via segment-walk met render-cache. Alles hier is
// ALLEEN-LEZEND op de store; het INSERT-pad (bump + packed append) is
// ongewijzigd. Volledige drain blijft de fallback voor paden die
// row-links nodig hebben (JOIN/MVCC/GC) — kill-switch-structuur internal-ref.
//
// Stage-flush vóór lezen: de laatste text-rows (< 64 KiB per slot) leven
// nog in staging; ndbps_stage_flush promoveert ze naar segmenten zodat
// seg_find/seg_raw/text_render de volledige data zien. Flush bevrijdt de
// oude staging-buffer en zet stage_ptr=0 — veilig tussendoor; nieuwe
// INSERTs alloceren een verse staging-buffer.
// ══════════════════════════════════════════════════════════════════

// leesbare packed store voor deze tabel? null = afzien (drain/row-store pad)
//  - tabel niet in packed-registry  -> null (normaal row-store pad)
//  - store bestaat niet (0 inserts) -> null
//  - ps.drained=1: row-store is de autoriteit               -> null
pub fn ndbps_can_read_packed(table: *SqlTable) -> *PackedStore {
    if table == null_ptr() as *SqlTable { return null_ptr() as *PackedStore }
    if ndb_colmode_packed(table.name, table.name_len) != 1 { return null_ptr() as *PackedStore }
    let ps: *PackedStore = ndbps_find(table)
    if ps == null_ptr() as *PackedStore { return null_ptr() as *PackedStore }
    if ps.drained != 0 { return null_ptr() as *PackedStore }
    return ps
}

// staging naar segmenten spoelen vóór een lees-sessie (idempotent)
pub fn ndbps_prep_read(ps: *PackedStore) -> int64 {
    let t: int64 = 0
    while t < ps.n_text_cols {
        if ndbps_stage_flush(ps, t) != 0 { return 0 - 1 }
        t = t + 1
    }
    return 0
}

// aantal rijen in packed vorm
pub fn ndbps_count_rows(ps: *PackedStore) -> int64 {
    return ps.n_rows
}

// slot-index van int-kolom ci; -1 = geen
pub fn ndbps_int_slot_of(ps: *PackedStore, ci: int64) -> int64 {
    let s: int64 = 0
    while s < ps.n_int_cols {
        if ndb_arr_get(ps.int_cols, s) == ci { return s }
        s = s + 1
    }
    return 0 - 1
}

// slot-index van text-kolom ci; -1 = geen
fn ndbps_text_slot_of(ps: *PackedStore, ci: int64) -> int64 {
    let t: int64 = 0
    while t < ps.n_text_cols {
        if ndb_arr_get(ps.text_cols, t) == ci { return t }
        t = t + 1
    }
    return 0 - 1
}

// NULL-status van cel (kolom-index ci, rij r)
pub fn ndbps_is_null(ps: *PackedStore, ci: int64, r: int64) -> int64 {
    return ndbps_null_bit_get(ps, ci, r)
}

// ---- resultaat-kanaal globals (internal-ref) ----
let g_ndbps1034_min: int64 = 0
let g_ndbps1034_max: int64 = 0
let g_ndbps1034_sum: int64 = 0
let g_ndbps1034_val: int64 = 0
let g_ndbps1034_vallen: int64 = 0
let g_ndbps1034_isnull: int64 = 0

// min/max over int-slot: één sequentiële varint-walk; NULL-cellen skippen.
// retour 0 = ok (globals gezet), -1 = fout, 1 = leeg (alle NULL/geen rijen).
pub fn ndbps_int_min_max(ps: *PackedStore, slot: int64) -> int64 {
    let buf: int64 = ndb_arr_get(ps.int_buf, slot)
    if buf == 0 { return 0 - 1 }
    let ci: int64 = ndb_arr_get(ps.int_cols, slot)
    let p: int64 = 0
    let r: int64 = 0
    let n: int64 = ps.n_rows
    let first: int64 = 1
    let minv: int64 = 0
    let maxv: int64 = 0
    while r < n {
        p = ndbps_varint_read(buf, p)
        let v: int64 = ndbps_zz_dec(g_ndbps_varint_val)
        if ndbps_null_bit_get(ps, ci, r) != 1 {
            if first == 1 {
                minv = v
                maxv = v
                first = 0
            } else {
                if v < minv { minv = v }
                if v > maxv { maxv = v }
            }
        }
        r = r + 1
    }
    if first == 1 { return 1 }
    g_ndbps1034_min = minv
    g_ndbps1034_max = maxv
    return 0
}

// som over int-slot (NULL's skippen). retour 0 = ok, -1 = fout.
pub fn ndbps_int_sum(ps: *PackedStore, slot: int64) -> int64 {
    let buf: int64 = ndb_arr_get(ps.int_buf, slot)
    if buf == 0 { return 0 - 1 }
    let ci: int64 = ndb_arr_get(ps.int_cols, slot)
    let p: int64 = 0
    let r: int64 = 0
    let n: int64 = ps.n_rows
    let sum: int64 = 0
    while r < n {
        p = ndbps_varint_read(buf, p)
        let v: int64 = ndbps_zz_dec(g_ndbps_varint_val)
        if ndbps_null_bit_get(ps, ci, r) != 1 {
            sum = sum + v
        }
        r = r + 1
    }
    g_ndbps1034_sum = sum
    return 0
}

// rij-index van PK-waarde via binary search (PK-stream strikt stijgend
// door de monotone gate in ndbps_row_append). retour r, of -1.
pub fn ndbps_pk_row_of(ps: *PackedStore, pk_val: int64) -> int64 {
    let pk_slot: int64 = ndbps_int_slot_of(ps, ps.pk_col)
    if pk_slot < 0 { return 0 - 1 }
    if ps.n_rows == 0 { return 0 - 1 }
    let lo: int64 = 0
    let hi: int64 = ps.n_rows - 1
    while lo <= hi {
        let mid: int64 = (lo + hi) / 2
        let v: int64 = ndbps_int_read(ps, pk_slot, mid)
        if v == pk_val { return mid }
        if v < pk_val {
            lo = mid + 1
        } else {
            hi = mid - 1
        }
    }
    return 0 - 1
}

// gedeelde render-uitvoerbuffer (64 KiB + 16)
let g_ndbps_render_buf: int64 = 0
fn ndbps_render_buf_get() -> int64 {
    if g_ndbps_render_buf == 0 {
        g_ndbps_render_buf = noodle_alloc(65536 + 16)
    }
    return g_ndbps_render_buf
}

// Eén cel renderen; resultaat in g_ndbps1034_val/_vallen/_isnull.
// Text krijgt een verse heap-kopie (ResultSet-cellen overleven de
// statement-grens; de render-buf wordt per cel overschreven).
// retour: 0 = waarde, 1 = NULL, -1 = fout.
pub fn ndbps_cell_at(ps: *PackedStore, ci: int64, r: int64) -> int64 {
    g_ndbps1034_isnull = 0
    g_ndbps1034_vallen = 0
    if ndbps_null_bit_get(ps, ci, r) == 1 {
        g_ndbps1034_isnull = 1
        g_ndbps1034_val = 0
        return 1
    }
    let islot: int64 = ndbps_int_slot_of(ps, ci)
    if islot >= 0 {
        g_ndbps1034_val = ndbps_int_read(ps, islot, r)
        return 0
    }
    let tslot: int64 = ndbps_text_slot_of(ps, ci)
    if tslot >= 0 {
        let out: int64 = ndbps_render_buf_get()
        if out == 0 { return 0 - 1 }
        let dl: int64 = ndbps_text_render(ps, tslot, r, out)
        if dl < 0 { return 0 - 1 }
        let cp: int64 = noodle_alloc(dl + 1)
        if cp == 0 { return 0 - 1 }
        let k: int64 = 0
        while k < dl {
            ndb_byte_set(cp, k, ndb_byte_get(out, k))
            k = k + 1
        }
        ndb_byte_set(cp, dl, 0)
        g_ndbps1034_val = cp
        g_ndbps1034_vallen = dl
        ndbps1034_register_str(cp)
        return 0
    }
    return 0 - 1
}

// ---- accessor-familie voor de executor-module ----
pub fn ndbps_g_min() -> int64 { return g_ndbps1034_min }
pub fn ndbps_g_max() -> int64 { return g_ndbps1034_max }
pub fn ndbps_g_sum() -> int64 { return g_ndbps1034_sum }
pub fn ndbps_g_val() -> int64 { return g_ndbps1034_val }
pub fn ndbps_g_vallen() -> int64 { return g_ndbps1034_vallen }
pub fn ndbps_g_isnull() -> int64 { return g_ndbps1034_isnull }

// bestaat er een niet-gedraineerde packed store? (goedkope executor-gate)
pub fn ndbps_any_undrained() -> int64 {
    if g_ps_stores == 0 { return 0 }
    let i: int64 = 0
    while i < g_ps_n {
        let ps: *PackedStore = ndb_arr_get(g_ps_stores, i) as *PackedStore
        if ps != null_ptr() as *PackedStore {
            if ps.drained == 0 { return 1 }
        }
        i = i + 1
    }
    return 0
}

// ══════════════════════════════════════════════════════════════════
// internal-ref: render-string registry (statement-lifetime)
//
// ndbps_cell_at maakt heap-kopieën van text-cellen voor ResultSets. De
// ResultSet leeft bij de caller tot de volgende statement-grens (zelfde
// garantie als de internal-ref temps: de api-layer bevrijdt cursor.result
// vóór de volgende execute, dus render/fetch is klaar). Deze registry
// houdt alle kopieën bij; ndbps1034_stmt_reset() bevrijdt ze —
// aangeroepen vanaf ndb_execute-statement-grens (naast ndb220_boundary).
// ══════════════════════════════════════════════════════════════════
let g_ndbps1034_strs: int64 = 0
let g_ndbps1034_strs_n: int64 = 0
let g_ndbps1034_strs_cap: int64 = 0

fn ndbps1034_register_str(p: int64) -> void {
    if p == 0 { return }
    if g_ndbps1034_strs == 0 {
        g_ndbps1034_strs = noodle_alloc(256 * 8)
        if g_ndbps1034_strs == 0 { return }
        g_ndbps1034_strs_cap = 256
    }
    if g_ndbps1034_strs_n >= g_ndbps1034_strs_cap {
        let ncap: int64 = g_ndbps1034_strs_cap * 2
        let nb: int64 = noodle_alloc(ncap * 8)
        if nb == 0 { return }
        let i: int64 = 0
        while i < g_ndbps1034_strs_n {
            ndb_arr_set(nb, i, ndb_arr_get(g_ndbps1034_strs, i))
            i = i + 1
        }
        noodle_free(g_ndbps1034_strs)
        g_ndbps1034_strs = nb
        g_ndbps1034_strs_cap = ncap
    }
    ndb_arr_set(g_ndbps1034_strs, g_ndbps1034_strs_n, p)
    g_ndbps1034_strs_n = g_ndbps1034_strs_n + 1
}

// statement-grens: alle geregistreerde render-kopieën bevrijden
pub fn ndbps1034_stmt_reset() -> void {
    if g_ndbps1034_strs == 0 { return }
    let i: int64 = 0
    while i < g_ndbps1034_strs_n {
        let p: int64 = ndb_arr_get(g_ndbps1034_strs, i)
        if p != 0 { noodle_free(p) }
        i = i + 1
    }
    g_ndbps1034_strs_n = 0
}

// internal-ref: SELECT-prefix detectie (raw SQL, pre-parse; spiegel van
// ndbps_is_insert_sql). Fout-positief = alleen een uitgestelde drain.
pub fn ndbps_is_select_sql(sql: *int8, sql_len: int64) -> int64 {
    if sql == null_ptr() { return 0 }
    if sql_len < 6 { return 0 }
    return ndb_fp_tok_eq(sql, 0, 6, "SELECT" as *int8, 6)
}
