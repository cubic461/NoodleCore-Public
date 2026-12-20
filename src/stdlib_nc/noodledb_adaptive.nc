// noodledb_adaptive.nc - NDB Adaptive Storage: hot/cold auto-placement (internal-ref)
// Database observeert access patterns en migreert data automatisch:
//   HOT  -> ongecomprimeerd in memory (score >= NDB_AS_HOT_MIN)
//   WARM -> ongecomprimeerd, lagere prioriteit
//   COLD -> blok-gecomprimeerd met tier-2 pipeline codec (internal-ref)
//
// Access tracking: decayed frequency (score = score/2 + 1 per access),
// O(1) per access, geen timestamps. Read-path: transparante decompressie.
//
// Copyright (c) 2026 Michael van Erp. All rights reserved.

// ---------------- runtime primitives ----------------
extern fn noodle_alloc(size: int64) -> int64
extern fn noodle_free(ptr: int64)
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> void
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn nc_strlen(s: int64) -> int64

// Tier-2 pipeline codec (internal-ref)
extern fn ndbc2_pipeline_bound(n: int64) -> int64
extern fn ndbc2_pipeline_encode(values: *int64, n: int64, out: int64) -> int64
extern fn ndbc2_pipeline_decode(buf: int64, values: *int64, n: int64) -> int64

// ---------------- constants ----------------
let NDB_AS_MAX_TABLES: int64 = 64
let NDB_AS_BLOCK_ROWS: int64 = 256      // rijen per blok
let NDB_AS_HOT_MIN: int64 = 12          // score >= dit -> HOT
let NDB_AS_COLD_MAX: int64 = 1          // score <= dit -> COLD kandidaat
let NDB_AS_CHECK_EVERY: int64 = 64      // migration check interval (accesses)

let NDB_AS_TIER_HOT: int64 = 2
let NDB_AS_TIER_WARM: int64 = 1
let NDB_AS_TIER_COLD: int64 = 0

let NDB_AS_SZ: int64 = 136              // 17 slots * 8 bytes per entry

// slot-layout binnen een entry (int64 indices)
let NDB_AS_NAME: int64 = 0
let NDB_AS_NAMELEN: int64 = 1
let NDB_AS_SCORE: int64 = 2
let NDB_AS_ACCESSES: int64 = 3
let NDB_AS_TIER: int64 = 4
let NDB_AS_NBLOCKS: int64 = 5
let NDB_AS_BLOCKS: int64 = 6
let NDB_AS_BLEN: int64 = 7
let NDB_AS_NVALS: int64 = 8
let NDB_AS_ROWSBUF: int64 = 9
let NDB_AS_ROWSOWNED: int64 = 10
let NDB_AS_LASTMIG: int64 = 11
let NDB_AS_RW: int64 = 12
let NDB_AS_NROWS: int64 = 13
let NDB_AS_CCIDX: int64 = 14   // block-cache: index van laatst gedecodeerd blok (-1 = leeg)
let NDB_AS_CCBUF: int64 = 15   // block-cache: decompressed buffer (BLOCK_ROWS*rw int64s)
let NDB_AS_UNUSED: int64 = 16

// ---------------- state ----------------
let g_as_tables: int64 = 0          // entry array (NDB_AS_SZ bytes per entry)
let g_as_count: int64 = 0
let g_as_accesses_since_check: int64 = 0
let g_as_migrations: int64 = 0
let g_as_promotes: int64 = 0
let g_as_demotes: int64 = 0
let g_as_bytes_raw: int64 = 0
let g_as_bytes_comp: int64 = 0
let g_as_enabled: int64 = 1
let g_as_init_done: int64 = 0

// ---------------- init / lookup ----------------

fn ndbas_slot(t: int64, slot: int64) -> int64 {
    return ndb_ptr_add_bytes(t, slot * 8)
}

fn ndbas_init() -> void {
    if g_as_init_done == 1 { return }
    g_as_tables = noodle_alloc(NDB_AS_MAX_TABLES * NDB_AS_SZ)
    let i: int64 = 0
    while i < NDB_AS_MAX_TABLES {
        let t: int64 = ndb_ptr_add_bytes(g_as_tables, i * NDB_AS_SZ)
        let s: int64 = 0
        while s < 17 {
            ndb_arr_set(t, s, 0)
            s = s + 1
        }
        ndb_arr_set(t, NDB_AS_TIER, NDB_AS_TIER_WARM)
        ndb_arr_set(t, NDB_AS_CCIDX, -1)
        i = i + 1
    }
    g_as_count = 0
    g_as_migrations = 0
    g_as_promotes = 0
    g_as_demotes = 0
    g_as_bytes_raw = 0
    g_as_bytes_comp = 0
    g_as_enabled = 1
    g_as_init_done = 1
}

// Zoek entry op naam; return entry-offset (byte) in g_as_tables, of 0
fn ndbas_find(name: *int8, len: int64) -> int64 {
    if g_as_init_done == 0 { return 0 }
    let i: int64 = 0
    while i < g_as_count {
        let t: int64 = ndb_ptr_add_bytes(g_as_tables, i * NDB_AS_SZ)
        let nl: int64 = ndb_arr_get(t, NDB_AS_NAMELEN)
        if nl == len {
            let eq: int64 = 1
            let k: int64 = 0
            while k < len {
                let a: int64 = ndb_byte_get(name, k) & 255
                let b: int64 = ndb_byte_get(ndb_arr_get(t, NDB_AS_NAME), k) & 255
                if a != b { eq = 0 }
                k = k + 1
            }
            if eq == 1 { return t }
        }
        i = i + 1
    }
    return 0
}

// ---------------- access tracking ----------------

// Registreer een access op tabel; return de (nieuwe) score.
// O(1): teller +1. Verval gebeurt per globale tick (ndbas_migrate_check):
// eerst classificeren met de huidige score, dan alle scores halveren.
// Een tabel met >= NDB_AS_CHECK_EVERY/2 accesses per tick blijft HOT;
// een rustende tabel zakt in ~4 ticks naar COLD. De ruime hysteresis
// (compress bij <=2, decompress bij >=12) voorkomt thrashen.
pub fn ndbas_access(name: *int8, len: int64) -> int64 {
    if g_as_enabled == 0 { return 0 }
    ndbas_init()
    let t: int64 = ndbas_find(name, len)
    if t == 0 {
        if g_as_count >= NDB_AS_MAX_TABLES { return 0 }
        t = ndb_ptr_add_bytes(g_as_tables, g_as_count * NDB_AS_SZ)
        ndb_arr_set(t, NDB_AS_NAME, name)
        ndb_arr_set(t, NDB_AS_NAMELEN, len)
        ndb_arr_set(t, NDB_AS_SCORE, 0)
        ndb_arr_set(t, NDB_AS_ACCESSES, 0)
        ndb_arr_set(t, NDB_AS_TIER, NDB_AS_TIER_WARM)
        g_as_count = g_as_count + 1
    }
    let sc: int64 = ndb_arr_get(t, NDB_AS_SCORE) + 1
    ndb_arr_set(t, NDB_AS_SCORE, sc)
    ndb_arr_set(t, NDB_AS_ACCESSES, ndb_arr_get(t, NDB_AS_ACCESSES) + 1)
    g_as_accesses_since_check = g_as_accesses_since_check + 1
    if g_as_accesses_since_check >= NDB_AS_CHECK_EVERY {
        g_as_accesses_since_check = 0
        ndbas_migrate_check()
    }
    return sc
}

// ---------------- data laad-/lees-pad ----------------

// Laad row-data van een tabel in de adaptive store.
// rows: *int64 flat row-major [n_rows * row_width]; de buffer blijft van de
// caller zolang de entry HOT/WARM is. Bij promotie wordt een eigen kopie
//gemaakt; bij demotie comprimeren we en laten de caller-buffer vallen.
pub fn ndbas_load(name: *int8, len: int64, rows: int64, n_rows: int64, row_width: int64) -> void {
    ndbas_init()
    let t: int64 = ndbas_find(name, len)
    if t == 0 {
        if g_as_count >= NDB_AS_MAX_TABLES { return }
        t = ndb_ptr_add_bytes(g_as_tables, g_as_count * NDB_AS_SZ)
        ndb_arr_set(t, NDB_AS_NAME, name)
        ndb_arr_set(t, NDB_AS_NAMELEN, len)
        ndb_arr_set(t, NDB_AS_SCORE, 0)
        ndb_arr_set(t, NDB_AS_ACCESSES, 0)
        ndb_arr_set(t, NDB_AS_TIER, NDB_AS_TIER_WARM)
        g_as_count = g_as_count + 1
    }
    // eigen interne buffer vrijgeven, blocks vrijgeven
    if ndb_arr_get(t, NDB_AS_ROWSOWNED) == 1 {
        if ndb_arr_get(t, NDB_AS_ROWSBUF) != 0 {
            noodle_free(ndb_arr_get(t, NDB_AS_ROWSBUF))
        }
    }
    ndbas_free_blocks(t)
    ndb_arr_set(t, NDB_AS_ROWSBUF, rows)
    ndb_arr_set(t, NDB_AS_ROWSOWNED, 0)
    ndb_arr_set(t, NDB_AS_NVALS, n_rows * row_width)
    ndb_arr_set(t, NDB_AS_RW, row_width)
    ndb_arr_set(t, NDB_AS_NROWS, n_rows)
    ndbas_access(name, len)
}

// Interne helper: geef blocks van entry vrij + block-cache invalideren
fn ndbas_free_blocks(t: int64) -> void {
    let n_blocks: int64 = ndb_arr_get(t, NDB_AS_NBLOCKS)
    if n_blocks > 0 {
        let i: int64 = 0
        while i < n_blocks {
            let b: int64 = ndb_arr_get(ndb_arr_get(t, NDB_AS_BLOCKS), i)
            if b != 0 { noodle_free(b) }
            i = i + 1
        }
        if ndb_arr_get(t, NDB_AS_BLOCKS) != 0 { noodle_free(ndb_arr_get(t, NDB_AS_BLOCKS)) }
        if ndb_arr_get(t, NDB_AS_BLEN) != 0 { noodle_free(ndb_arr_get(t, NDB_AS_BLEN)) }
        ndb_arr_set(t, NDB_AS_BLOCKS, 0)
        ndb_arr_set(t, NDB_AS_BLEN, 0)
        ndb_arr_set(t, NDB_AS_NBLOCKS, 0)
    }
    if ndb_arr_get(t, NDB_AS_CCBUF) != 0 {
        noodle_free(ndb_arr_get(t, NDB_AS_CCBUF))
        ndb_arr_set(t, NDB_AS_CCBUF, 0)
    }
    ndb_arr_set(t, NDB_AS_CCIDX, -1)
}

// Interne helper: decodeer blok met single-entry cache (sequentiële scans
// decoderen elk blok 1x i.p.v. per rij). return buffer-offset of 0 bij fout.
fn ndbas_block_cached(t: int64, block_idx: int64) -> int64 {
    if ndb_arr_get(t, NDB_AS_CCIDX) == block_idx {
        if ndb_arr_get(t, NDB_AS_CCBUF) != 0 {
            return ndb_arr_get(t, NDB_AS_CCBUF)
        }
    }
    let row_width: int64 = ndb_arr_get(t, NDB_AS_RW)
    let block_rows: int64 = ndbas_block_rows_at(t, block_idx)
    let nvals: int64 = block_rows * row_width
    if ndb_arr_get(t, NDB_AS_CCBUF) == 0 {
        // cache-buffer op maximaal blokformaat (volgende blokken passen erin)
        ndb_arr_set(t, NDB_AS_CCBUF, noodle_alloc(NDB_AS_BLOCK_ROWS * row_width * 8))
    }
    let comp_buf: int64 = ndb_arr_get(ndb_arr_get(t, NDB_AS_BLOCKS), block_idx)
    let dst: int64 = ndb_arr_get(t, NDB_AS_CCBUF)
    let ok: int64 = ndbc2_pipeline_decode(comp_buf, dst, nvals)
    if ok < 0 {
        ndb_arr_set(t, NDB_AS_CCIDX, -1)
        return 0
    }
    ndb_arr_set(t, NDB_AS_CCIDX, block_idx)
    return dst
}

// Aantal rijen in blok b (laatste blok kan kleiner zijn)
fn ndbas_block_rows_at(t: int64, b: int64) -> int64 {
    let n_rows: int64 = ndb_arr_get(t, NDB_AS_NROWS)
    let start: int64 = b * NDB_AS_BLOCK_ROWS
    let rem: int64 = n_rows - start
    if rem > NDB_AS_BLOCK_ROWS { return NDB_AS_BLOCK_ROWS }
    return rem
}

// Lees een rij (row_idx) uit de store; decomprimeer COLD transparant.
// row_buf: *int64 met ruimte voor row_width waarden. return 1=ok 0=fout.
pub fn ndbas_read_row(name: *int8, len: int64, row_idx: int64, row_buf: *int64, row_width: int64) -> int64 {
    ndbas_init()
    let t: int64 = ndbas_find(name, len)
    if t == 0 { return 0 }
    ndbas_access(name, len)
    let tier: int64 = ndb_arr_get(t, NDB_AS_TIER)
    let n_rows: int64 = ndb_arr_get(t, NDB_AS_NROWS)
    if row_idx < 0 { return 0 }
    if row_idx >= n_rows { return 0 }
    if row_width != ndb_arr_get(t, NDB_AS_RW) { return 0 }
    if tier != NDB_AS_TIER_COLD {
        // HOT/WARM: direct uit flat buffer
        let src: int64 = ndb_ptr_add_bytes(ndb_arr_get(t, NDB_AS_ROWSBUF), row_idx * row_width * 8)
        let k: int64 = 0
        while k < row_width {
            ndb_arr_set(row_buf, k, ndb_arr_get(src, k))
            k = k + 1
        }
        return 1
    }
    // COLD: decomprimeer het blok dat deze rij bevat (met block-cache)
    let block_idx: int64 = row_idx / NDB_AS_BLOCK_ROWS
    if block_idx >= ndb_arr_get(t, NDB_AS_NBLOCKS) { return 0 }
    let scratch: int64 = ndbas_block_cached(t, block_idx)
    if scratch == 0 { return 0 }
    let in_block: int64 = row_idx - block_idx * NDB_AS_BLOCK_ROWS
    let src2: int64 = ndb_ptr_add_bytes(scratch, in_block * row_width * 8)
    let j: int64 = 0
    while j < row_width {
        ndb_arr_set(row_buf, j, ndb_arr_get(src2, j))
        j = j + 1
    }
    return 1
}

// ---------------- migratie ----------------

// Voer compressie uit van entry naar COLD blokken. return 1=ok 0=fout.
// De caller-buffer (rows_buf) blijft van de caller; wij behouden alleen de
// compressed blocks.
fn ndbas_compress_entry(t: int64) -> int64 {
    if ndb_arr_get(t, NDB_AS_NBLOCKS) > 0 { return 1 }  // al cold
    let n_vals: int64 = ndb_arr_get(t, NDB_AS_NVALS)
    if n_vals <= 0 { return 0 }
    let row_width: int64 = ndb_arr_get(t, NDB_AS_RW)
    let n_rows: int64 = ndb_arr_get(t, NDB_AS_NROWS)
    let n_blocks: int64 = (n_rows + NDB_AS_BLOCK_ROWS - 1) / NDB_AS_BLOCK_ROWS
    let blocks: int64 = noodle_alloc(n_blocks * 8)
    let lens: int64 = noodle_alloc(n_blocks * 8)
    let b: int64 = 0
    let raw_bytes: int64 = 0
    let comp_bytes: int64 = 0
    let failed: int64 = 0
    while b < n_blocks {
        let start_row: int64 = b * NDB_AS_BLOCK_ROWS
        let block_rows: int64 = ndbas_block_rows_at(t, b)
        let nvals: int64 = block_rows * row_width
        let src: int64 = ndb_ptr_add_bytes(ndb_arr_get(t, NDB_AS_ROWSBUF), start_row * row_width * 8)
        let bound: int64 = ndbc2_pipeline_bound(nvals)
        let buf: int64 = noodle_alloc(bound)
        let clen: int64 = ndbc2_pipeline_encode(src, nvals, buf)
        if clen <= 0 {
            noodle_free(buf)
            failed = 1
            b = n_blocks
        } else {
            ndb_arr_set(blocks, b, buf)
            ndb_arr_set(lens, b, clen)
            raw_bytes = raw_bytes + nvals * 8
            comp_bytes = comp_bytes + clen
            b = b + 1
        }
    }
    if failed == 1 {
        let j: int64 = 0
        while j < n_blocks {
            let pj: int64 = ndb_arr_get(blocks, j)
            if pj != 0 { noodle_free(pj) }
            j = j + 1
        }
        noodle_free(blocks)
        noodle_free(lens)
        return 0
    }
    ndbas_free_blocks(t)
    ndb_arr_set(t, NDB_AS_BLOCKS, blocks)
    ndb_arr_set(t, NDB_AS_BLEN, lens)
    ndb_arr_set(t, NDB_AS_NBLOCKS, n_blocks)
    ndb_arr_set(t, NDB_AS_TIER, NDB_AS_TIER_COLD)
    if ndb_arr_get(t, NDB_AS_ROWSOWNED) == 1 {
        if ndb_arr_get(t, NDB_AS_ROWSBUF) != 0 {
            noodle_free(ndb_arr_get(t, NDB_AS_ROWSBUF))
        }
    }
    ndb_arr_set(t, NDB_AS_ROWSOWNED, 0)
    ndb_arr_set(t, NDB_AS_ROWSBUF, 0)
    g_as_bytes_raw = g_as_bytes_raw + raw_bytes
    g_as_bytes_comp = g_as_bytes_comp + comp_bytes
    g_as_migrations = g_as_migrations + 1
    g_as_demotes = g_as_demotes + 1
    ndb_arr_set(t, NDB_AS_LASTMIG, -1)
    return 1
}

// Decomprimeer entry terug naar hot buffer (eigen kopie). return 1=ok 0=fout.
fn ndbas_decompress_entry(t: int64) -> int64 {
    if ndb_arr_get(t, NDB_AS_NBLOCKS) <= 0 {
        // al hot — niets doen (geen false promote tellen)
        return 1
    }
    let row_width: int64 = ndb_arr_get(t, NDB_AS_RW)
    let n_rows: int64 = ndb_arr_get(t, NDB_AS_NROWS)
    let n_vals: int64 = ndb_arr_get(t, NDB_AS_NVALS)
    let out: int64 = noodle_alloc(n_vals * 8)
    let b: int64 = 0
    let failed: int64 = 0
    while b < ndb_arr_get(t, NDB_AS_NBLOCKS) {
        let start_row: int64 = b * NDB_AS_BLOCK_ROWS
        let block_rows: int64 = ndbas_block_rows_at(t, b)
        let nvals: int64 = block_rows * row_width
        let comp_buf: int64 = ndb_arr_get(ndb_arr_get(t, NDB_AS_BLOCKS), b)
        let dst: int64 = ndb_ptr_add_bytes(out, start_row * row_width * 8)
        let ok: int64 = ndbc2_pipeline_decode(comp_buf, dst, nvals)
        if ok < 0 {
            failed = 1
            b = ndb_arr_get(t, NDB_AS_NBLOCKS)
        } else {
            b = b + 1
        }
    }
    if failed == 1 {
        noodle_free(out)
        return 0
    }
    ndbas_free_blocks(t)
    ndb_arr_set(t, NDB_AS_ROWSBUF, out)
    ndb_arr_set(t, NDB_AS_ROWSOWNED, 1)
    ndb_arr_set(t, NDB_AS_TIER, NDB_AS_TIER_HOT)
    g_as_migrations = g_as_migrations + 1
    g_as_promotes = g_as_promotes + 1
    ndb_arr_set(t, NDB_AS_LASTMIG, 1)
    return 1
}

// Periodieke check: classificeer + migreer op basis van score, en laat
// daarna alle scores vervallen (halveren). Eén tick = CHECK_EVERY accesses.
pub fn ndbas_migrate_check() -> void {
    if g_as_enabled == 0 { return }
    if g_as_init_done == 0 { return }
    let i: int64 = 0
    while i < g_as_count {
        let t: int64 = ndb_ptr_add_bytes(g_as_tables, i * NDB_AS_SZ)
        let sc: int64 = ndb_arr_get(t, NDB_AS_SCORE)
        let tier: int64 = ndb_arr_get(t, NDB_AS_TIER)
        let has_data: int64 = 0
        if ndb_arr_get(t, NDB_AS_NVALS) > 0 { has_data = 1 }
        if has_data == 1 {
            if sc <= NDB_AS_COLD_MAX {
                if tier != NDB_AS_TIER_COLD {
                    ndbas_compress_entry(t)
                }
            } else {
                if sc >= NDB_AS_HOT_MIN {
                    if tier == NDB_AS_TIER_COLD {
                        ndbas_decompress_entry(t)
                    } else {
                        if tier == NDB_AS_TIER_WARM {
                            // WARM -> HOT: data is al uncompressed, alleen
                            // prioriteitslabel verhogen
                            ndb_arr_set(t, NDB_AS_TIER, NDB_AS_TIER_HOT)
                        }
                    }
                }
            }
        }
        // verval na classificatie
        ndb_arr_set(t, NDB_AS_SCORE, sc / 2)
        i = i + 1
    }
}

// ---------------- publieke API ----------------

pub fn ndbas_get_tier(name: *int8, len: int64) -> int64 {
    ndbas_init()
    let t: int64 = ndbas_find(name, len)
    if t == 0 { return -1 }
    return ndb_arr_get(t, NDB_AS_TIER)
}

pub fn ndbas_get_score(name: *int8, len: int64) -> int64 {
    ndbas_init()
    let t: int64 = ndbas_find(name, len)
    if t == 0 { return -1 }
    return ndb_arr_get(t, NDB_AS_SCORE)
}

pub fn ndbas_stats(migrations: *int64, promotes: *int64, demotes: *int64, cold_tables: *int64) -> void {
    ndbas_init()
    let cold: int64 = 0
    let i: int64 = 0
    while i < g_as_count {
        let t: int64 = ndb_ptr_add_bytes(g_as_tables, i * NDB_AS_SZ)
        if ndb_arr_get(t, NDB_AS_TIER) == NDB_AS_TIER_COLD { cold = cold + 1 }
        i = i + 1
    }
    ndb_arr_set(migrations, 0, g_as_migrations)
    ndb_arr_set(promotes, 0, g_as_promotes)
    ndb_arr_set(demotes, 0, g_as_demotes)
    ndb_arr_set(cold_tables, 0, cold)
}

// Compressieratio (promille) van alles ooit gecomprimeerd
pub fn ndbas_compression_ratio_pm() -> int64 {
    if g_as_bytes_raw <= 0 { return 1000 }
    return (g_as_bytes_comp * 1000) / g_as_bytes_raw
}

pub fn ndbas_set_enabled(on: int64) -> void {
    if on != 0 { g_as_enabled = 1 } else { g_as_enabled = 0 }
}

// Volledige cleanup (tests)
pub fn ndbas_reset() -> void {
    if g_as_init_done == 1 {
        let i: int64 = 0
        while i < g_as_count {
            let t: int64 = ndb_ptr_add_bytes(g_as_tables, i * NDB_AS_SZ)
            ndbas_free_blocks(t)
            if ndb_arr_get(t, NDB_AS_ROWSOWNED) == 1 {
                if ndb_arr_get(t, NDB_AS_ROWSBUF) != 0 {
                    noodle_free(ndb_arr_get(t, NDB_AS_ROWSBUF))
                }
                ndb_arr_set(t, NDB_AS_ROWSBUF, 0)
                ndb_arr_set(t, NDB_AS_ROWSOWNED, 0)
            }
            i = i + 1
        }
        if g_as_tables != 0 { noodle_free(g_as_tables) }
    }
    g_as_tables = 0
    g_as_count = 0
    g_as_accesses_since_check = 0
    g_as_migrations = 0
    g_as_promotes = 0
    g_as_demotes = 0
    g_as_bytes_raw = 0
    g_as_bytes_comp = 0
    g_as_init_done = 0
}
