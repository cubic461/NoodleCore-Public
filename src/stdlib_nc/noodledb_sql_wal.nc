// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_sql_wal.nc - NoodleDB Write-Ahead Log (NC-native)
// Crash recovery via WAL, zoals SQLite's journal mode.
// Copyright (c) 2026 Michael van Erp. All rights reserved.

// File I/O runtime primitives (ndb_fast_stubs.c)
extern fn ndb_file_open(path: int64, mode: int64) -> int64
extern fn ndb_file_close(handle: int64) -> int64
extern fn ndb_file_write_i64(handle: int64, val: int64) -> int64
extern fn ndb_file_read_i64(handle: int64) -> int64
extern fn ndb_file_write_bytes(handle: int64, data: int64, len: int64) -> int64
extern fn ndb_file_read_bytes(handle: int64, buf: int64, len: int64) -> int64
extern fn ndb_file_sync(handle: int64) -> int64
extern fn ndb_file_exists(path: int64) -> int64
extern fn ndb_file_delete(path: int64) -> int64
extern fn ndb_file_seek(handle: int64, offset: int64) -> int64
extern fn ndb_file_seek_end(handle: int64) -> int64
extern fn ndb_file_tell(handle: int64) -> int64
extern fn ndb_file_truncate(handle: int64, size: int64) -> int64
extern fn ndb_file_flush(handle: int64) -> int64  // internal-ref ronde 5: fflush zonder fsync (WAL NORMAL)

// WAL record types
let WAL_REC_SQL: int64 = 1
let WAL_REC_COMMIT: int64 = 2
let WAL_REC_ROLLBACK: int64 = 3
let WAL_HEADER_SIZE: int64 = 16

// Global WAL state
let g_wal_handle: int64 = 0    // 0 = not open, >0 = file handle
let g_wal_recovery: int64 = 0  // 1 = in recovery mode (skip logging)
let g_wal_in_txn: int64 = 0    // internal-ref: track txn state for WAL (0=autocommit, 1=in txn)

// internal-ref: db-pad waarvoor de WAL GEopend is, als EIGEN kopie (internal-ref-les:
// de caller kan een ctypes-temporary meegeven die na return wordt vrijgegeven
// -- een geleende pointer wordt dan garbage). Gebruikt door de save-router in
// de API-laag om te beslissen of een save naar dit pad door de checkpoint-
// route mag (trailer + truncate) i.p.v. de legacy-route (die de sidecar-WAL
// laat staan => volledige replay bovenop het snapshot = elke rij 2x).
let g_wal_db_path: int64 = 0
let g_wal_db_path_len: int64 = 0

fn ndb_wal_remember_path(db_path: int64) -> void {
    let plen: int64 = nc_strlen(db_path as *int8)
    if plen <= 0 { return }
    if g_wal_db_path != 0 { noodle_free(g_wal_db_path) }
    g_wal_db_path = noodle_alloc(plen + 1)
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(g_wal_db_path, i, ndb_byte_get(db_path, i))
        i = i + 1
    }
    ndb_byte_set(g_wal_db_path, plen, 0)
    g_wal_db_path_len = plen
}

// internal-ref: hoort de actieve WAL bij dit db-pad? (byte-exact, incl. lengte)
pub fn ndb_api_wal_matches_path(path: *int8) -> int64 {
    if g_wal_handle == 0 { return 0 }
    if g_wal_db_path == 0 { return 0 }
    let plen: int64 = nc_strlen(path as int64)
    let eq: int64 = 1
    if plen != g_wal_db_path_len { eq = 0 }
    let i: int64 = 0
    while i < plen && eq == 1 {
        if ndb_byte_get(path as int64, i) != ndb_byte_get(g_wal_db_path, i) { eq = 0 }
        i = i + 1
    }
    return eq
}

// internal-ref ronde 5: sync modes (zoals SQLite journal_mode WAL sync)
//   FULL   (0) = fsync per COMMIT  — maximale durability (oud gedrag, default)
//   NORMAL (1) = fsync alleen bij checkpoint/close/expliciete ndb_wal_sync
//                — commits overleven app-crash (OS cache), maar niet per se
//                  power loss. Zelfde afweging als SQLite WAL NORMAL.
let WAL_SYNC_FULL: int64 = 0
let WAL_SYNC_NORMAL: int64 = 1
let g_wal_sync_mode: int64 = 0  // default FULL

// internal-ref ronde 5: scratch buffer om een WAL-record (header+SQL) in één
// fwrite te schrijven i.p.v. drie fwrites per record. Lazy proces-global.
let g_wal_scratch: int64 = 0
let WAL_SCRATCH_CAP: int64 = 512

// internal-ref BEVINDING 3: geen auto-checkpoint — WAL groeit onbegrensd bij
// continue writes (24u soak onmogelijk, recovery-tijd groeit lineair).
// Teller van gelogde SQL-records sinds laatste checkpoint; de API-laag
// checkt bij COMMIT of een checkpoint due is.
let g_wal_rec_count: int64 = 0
let WAL_AUTOCKPT_RECS: int64 = 2000

// internal-ref: checkpoint-epoche + append-offset.
// - g_wal_epoch: staat in de WAL-header (bytes 8..16). Elke geslaagde
//   checkpoint (durable save + truncate) bumpt hem; een .ndb-trailer met
//   een ANDERE epoche betekent "WAL volledig nieuwer" -> alles replayen.
// - g_wal_append_offset: logische schrijfpositie (nodig om de
//   checkpoint-marker-offset aan de .ndb-trailer door te geven zonder
//   seek-tell rondwrites; seek_end aan het eind van open/recover houdt
//   hem synchroon met de werkelijke file).
// - g_wal_replay_failures: zichtbaarheid (S1-klasse): een replay tegen een
//   schema-loze db is voortaan telbaar i.p.v. een kale COUNT-faal.
// - g_wal_test_fault: test-hook (1 = deterministisch stoppen ná de durable
//   save, vóór truncate/epoch-bump = het internal-ref laag-B crash-venster).
let WAL_REC_CHECKPOINT: int64 = 4
let g_wal_epoch: int64 = 0
let g_wal_append_offset: int64 = 0
let g_wal_replay_failures: int64 = 0
let g_wal_test_fault: int64 = 0

pub fn ndb_api_wal_epoch() -> int64 {
    return g_wal_epoch
}

pub fn ndb_api_wal_replay_failures() -> int64 {
    return g_wal_replay_failures
}

pub fn ndb_api_wal_test_fault_set(mode: int64) -> int64 {
    g_wal_test_fault = mode
    return 0
}

// 8-byte magic "NDBWAL01" als proces-global scratch (eenmalig).
let g_wal_hdr_buf: int64 = 0
fn ndb_wal_hdr_bytes() -> int64 {
    if g_wal_hdr_buf == 0 {
        g_wal_hdr_buf = noodle_alloc(8)
        ndb_byte_set(g_wal_hdr_buf, 0, 78)   // N
        ndb_byte_set(g_wal_hdr_buf, 1, 68)   // D
        ndb_byte_set(g_wal_hdr_buf, 2, 66)   // B
        ndb_byte_set(g_wal_hdr_buf, 3, 87)   // W
        ndb_byte_set(g_wal_hdr_buf, 4, 65)   // A
        ndb_byte_set(g_wal_hdr_buf, 5, 76)   // L
        ndb_byte_set(g_wal_hdr_buf, 6, 48)   // 0
        ndb_byte_set(g_wal_hdr_buf, 7, 49)   // 1
    }
    return g_wal_hdr_buf
}

fn ndb_wal_rec_count_nc() -> int64 {
    return g_wal_rec_count
}

pub fn ndb_wal_autockpt_due_nc() -> int64 {
    if g_wal_rec_count >= WAL_AUTOCKPT_RECS { return 1 }
    return 0
}

// internal-ref ronde 5: pack int64 als native LE bytes — bit-compatibel met
// ndb_file_write_i64/ndb_file_read_i64 (fwrite(&val,8) native endianness).
fn ndb_wal_put_i64(buf: int64, off: int64, val: int64) -> void {
    ndb_byte_set(buf, off + 0, val & 255)
    ndb_byte_set(buf, off + 1, (val >> 8) & 255)
    ndb_byte_set(buf, off + 2, (val >> 16) & 255)
    ndb_byte_set(buf, off + 3, (val >> 24) & 255)
    ndb_byte_set(buf, off + 4, (val >> 32) & 255)
    ndb_byte_set(buf, off + 5, (val >> 40) & 255)
    ndb_byte_set(buf, off + 6, (val >> 48) & 255)
    ndb_byte_set(buf, off + 7, (val >> 56) & 255)
}

fn ndb_wal_scratch_get() -> int64 {
    if g_wal_scratch == 0 {
        g_wal_scratch = noodle_alloc(WAL_SCRATCH_CAP)
    }
    return g_wal_scratch
}

fn ndb_wal_set_sync_mode_nc(mode: int64) -> int64 {
    if mode == WAL_SYNC_FULL || mode == WAL_SYNC_NORMAL {
        g_wal_sync_mode = mode
    }
    return g_wal_sync_mode
}

fn ndb_wal_get_sync_mode_nc() -> int64 {
    return g_wal_sync_mode
}

// Build .wal path from db path
fn ndb_wal_make_path(db_path: int64) -> int64 {
    let slen: int64 = nc_strlen(db_path as *int8)
    let wal_path: int64 = noodle_alloc(slen + 5)
    // Copy db_path
    let i: int64 = 0
    while i < slen {
        ndb_byte_set(wal_path, i, ndb_byte_get(db_path, i))
        i = i + 1
    }
    // Check if ends with ".ndb"
    let has_ndb: int64 = 0
    if slen >= 4 {
        let d0: int64 = ndb_byte_get(db_path, slen - 4)
        let d1: int64 = ndb_byte_get(db_path, slen - 3)
        let d2: int64 = ndb_byte_get(db_path, slen - 2)
        let d3: int64 = ndb_byte_get(db_path, slen - 1)
        if d0 == 46 && d1 == 110 && d2 == 100 && d3 == 98 {
            has_ndb = 1
        }
    }
    if has_ndb == 1 {
        // Replace .ndb with .wal
        ndb_byte_set(wal_path, slen - 4, 46)  // .
        ndb_byte_set(wal_path, slen - 3, 119)  // w
        ndb_byte_set(wal_path, slen - 2, 97)   // a
        ndb_byte_set(wal_path, slen - 1, 108)  // l
        ndb_byte_set(wal_path, slen, 0)
    } else {
        // Append .wal
        ndb_byte_set(wal_path, slen, 46)     // .
        ndb_byte_set(wal_path, slen + 1, 119)  // w
        ndb_byte_set(wal_path, slen + 2, 97)   // a
        ndb_byte_set(wal_path, slen + 3, 108)  // l
        ndb_byte_set(wal_path, slen + 4, 0)
    }
    return wal_path
}

fn ndb_wal_open_nc(db_path: int64) -> int64 {
    if db_path == 0 { return 0 - 1 }
    if ndb_byte_get(db_path, 0) == 0 { return 0 - 1 }
    if g_wal_handle != 0 { return 0 - 2 }
    let wal_path: int64 = ndb_wal_make_path(db_path)
    // internal-ref: Use r+b mode (4) for read+write access.
    // Append mode (3) does NOT support reads on macOS, which breaks recovery.
    // Create file first if it doesn't exist (r+b requires existing file).
    if ndb_file_exists(wal_path) == 0 {
        // Create empty file with "wb"
        let f0: int64 = ndb_file_open(wal_path, 2)
        if f0 == 0 { return 0 - 4 }
        ndb_file_close(f0)
    }
    let f: int64 = ndb_file_open(wal_path, 4)  // "r+b" — read+write
    if f == 0 { return 0 - 4 }
    g_wal_handle = f
    // Check if WAL is new (needs header)
    // Seek to end to get file size
    ndb_file_seek(f, 0)  // seek to start first
    let fsize: int64 = ndb_file_tell(f)
    // Actually seek to end to get size
    // Use large offset seek hack: seek to position 0 from current
    // We need the file size. Read header to check.
    let magic0: int64 = ndb_file_read_i64(f)
    if magic0 == 0 {
        // Empty or new file — write header
        ndb_file_seek(f, 0)
        ndb_file_write_bytes(f, ndb_wal_hdr_bytes(), 8)
        // internal-ref: bytes 8..16 = checkpoint-epoche (vers WAL begint op 0)
        g_wal_epoch = 0
        ndb_file_write_i64(f, g_wal_epoch)
    } else {
        // Bestaande WAL: epoche uit de header lezen (bytes 8..16)
        g_wal_epoch = ndb_file_read_i64(f)
        if g_wal_epoch < 0 { g_wal_epoch = 0 }
    }
    // Seek to end for appending
    g_wal_append_offset = ndb_file_seek_end(f)
    // internal-ref: pad onthouden (eigen kopie) voor de save-router-guard
    ndb_wal_remember_path(db_path)
    return 0
}

fn ndb_wal_close_nc() -> int64 {
    if g_wal_handle != 0 {
        ndb_file_sync(g_wal_handle)
        ndb_file_close(g_wal_handle)
        g_wal_handle = 0
        // internal-ref: pad-kopie vrijgeven (matches_path guardt al op handle,
        // maar lekken is onnodig -- internal-ref-les)
        if g_wal_db_path != 0 {
            noodle_free(g_wal_db_path)
            g_wal_db_path = 0
            g_wal_db_path_len = 0
        }
    }
    return 0
}

fn ndb_wal_is_active_nc() -> int64 {
    if g_wal_handle != 0 { return 1 }
    return 0
}

fn ndb_wal_delete_nc(db_path: int64) -> int64 {
    if db_path == 0 { return 0 - 1 }
    let wal_path: int64 = ndb_wal_make_path(db_path)
    return ndb_file_delete(wal_path)
}

fn ndb_wal_log_sql_nc(sql: int64, sql_len: int64) -> int64 {
    if g_wal_handle == 0 { return 0 }
    if g_wal_recovery == 1 { return 0 }
    if sql == 0 || sql_len <= 0 { return 0 }
    // internal-ref ronde 5: geen seek_end hier — de file-positie is ALTIJD op EOF
    // tijdens logging (append-only invariant; open/recovery/checkpoint
    // zetten de positie expliciet terug). De oude per-record fseek flushte
    // de stdio-buffer -> extra write-syscall per record.
    // Header (type+len) en SQL in één fwrite via scratch buffer.
    if sql_len + 16 <= WAL_SCRATCH_CAP {
        let buf: int64 = ndb_wal_scratch_get()
        ndb_wal_put_i64(buf, 0, WAL_REC_SQL)
        ndb_wal_put_i64(buf, 8, sql_len)
        let i: int64 = 0
        while i < sql_len {
            ndb_byte_set(buf, 16 + i, ndb_byte_get(sql, i))
            i = i + 1
        }
        ndb_file_write_bytes(g_wal_handle, buf, sql_len + 16)
    } else {
        // Lange statements: header apart, payload direct (2 fwrites)
        ndb_file_write_i64(g_wal_handle, WAL_REC_SQL)
        ndb_file_write_i64(g_wal_handle, sql_len)
        ndb_file_write_bytes(g_wal_handle, sql, sql_len)
    }
    // internal-ref: teller voor auto-checkpoint (onbegrensde WAL-groei voorkomen)
    g_wal_rec_count = g_wal_rec_count + 1
    // internal-ref: logische append-positie bijwerken (trailer-offset bron)
    g_wal_append_offset = g_wal_append_offset + 16 + sql_len
    return 0
}

fn ndb_wal_log_commit_nc() -> int64 {
    if g_wal_handle == 0 { return 0 }
    if g_wal_recovery == 1 { return 0 }
    ndb_file_write_i64(g_wal_handle, WAL_REC_COMMIT)
    // internal-ref ronde 5: sync mode. FULL = fsync per commit (oud gedrag).
    // NORMAL = fflush per commit (data naar OS: overleeft app-crash),
    // fsync pas bij checkpoint/close.
    if g_wal_sync_mode == WAL_SYNC_FULL {
        ndb_file_sync(g_wal_handle)
    } else {
        ndb_file_flush(g_wal_handle)
    }
    return 0
}

fn ndb_wal_log_rollback_nc() -> int64 {
    if g_wal_handle == 0 { return 0 }
    if g_wal_recovery == 1 { return 0 }
    ndb_file_write_i64(g_wal_handle, WAL_REC_ROLLBACK)
    return 0
}

fn ndb_wal_sync_nc() -> int64 {
    if g_wal_handle != 0 {
        ndb_file_sync(g_wal_handle)
        return 0
    }
    return 0 - 1
}

fn ndb_wal_set_recovery_mode_nc(mode: int64) -> int64 {
    g_wal_recovery = mode
    return 0
}

fn ndb_wal_in_recovery_mode_nc() -> int64 {
    return g_wal_recovery
}

// internal-ref: Track transaction state for WAL logging
fn ndb_wal_begin_txn_nc() -> int64 {
    g_wal_in_txn = 1
    return 0
}

fn ndb_wal_in_txn_nc() -> int64 {
    return g_wal_in_txn
}

fn ndb_wal_reset_txn_nc() -> int64 {
    g_wal_in_txn = 0
    return 0
}

fn ndb_wal_checkpoint_nc(db_ptr: int64) -> int64 {
    if g_wal_handle == 0 { return 0 }
    if db_ptr == 0 { return 0 - 1 }
    // Get db path from SqlDatabase struct
    // SqlDatabase layout: tables(0), num_tables(1), max_tables(2), path(3), ...
    let path_val: int64 = ndb_arr_get(db_ptr as *int64, 3)
    if path_val == 0 { return 0 }  // in-memory db, nothing to checkpoint
    return ndb_wal_checkpoint_full_nc(db_ptr, path_val)
}

// internal-ref: echte checkpoint-flow — marker + durable save + trailer +
// truncate + epoch-bump. Afgesplitst zodat zowel de oude
// checkpoint_with_path-route (API-laag) als de interne route dezelfde
// atomiciteit krijgen.
fn ndb_wal_checkpoint_full_nc(db_ptr: int64, db_path: int64) -> int64 {
    if g_wal_handle == 0 { return 0 }
    if db_ptr == 0 { return 0 - 1 }
    if db_path == 0 { return 0 }
    // 1. CHECKPOINT-marker in de WAL vóór de save (duurzaam: fsync)
    ndb_file_write_i64(g_wal_handle, WAL_REC_CHECKPOINT)
    ndb_file_write_i64(g_wal_handle, g_wal_epoch)
    ndb_file_sync(g_wal_handle)
    // 2. Durable save mét trailer (epoch + offset tot-en-met de marker).
    //    save_ckpt doet zelf .tmp + fsync + atomisch rename.
    let rc: int64 = ndb_persist_save_ckpt_nc(db_ptr, db_path, g_wal_epoch, g_wal_append_offset)
    if rc != 0 { return rc }
    // internal-ref test-hook: deterministisch crash-venster simuleren —
    // ná de durable save, vóór truncate/epoch-bump (alleen tests).
    if g_wal_test_fault == 1 {
        return 0 - 100
    }
    // 3. Truncate naar header + epoch bumpen (header bytes 8..16)
    ndb_file_truncate(g_wal_handle, WAL_HEADER_SIZE)
    ndb_file_seek(g_wal_handle, 8)
    g_wal_epoch = g_wal_epoch + 1
    ndb_file_write_i64(g_wal_handle, g_wal_epoch)
    ndb_file_sync(g_wal_handle)
    ndb_file_seek(g_wal_handle, WAL_HEADER_SIZE)
    // internal-ref: auto-checkpoint teller resetten + append-offset terug
    g_wal_rec_count = 0
    g_wal_append_offset = WAL_HEADER_SIZE
    return 0
}

// internal-ref: Checkpoint with explicit path (avoids cross-module struct GEP issues)
fn ndb_wal_checkpoint_with_path_nc(db_ptr: int64, db_path: int64) -> int64 {
    if g_wal_handle == 0 { return 0 }
    if db_ptr == 0 { return 0 - 1 }
    if db_path == 0 { return 0 }
    return ndb_wal_checkpoint_full_nc(db_ptr, db_path)
}

// Recovery: replay committed SQL statements
// Uses ndb_execute_simple from executor to replay each committed SQL
extern fn ndb_execute_simple(db: *SqlDatabase, sql: *int8, sql_len: int64) -> int64
// internal-ref: trailer-toestand + error-check uit zustermodules
extern fn ndb_persist_ckpt_trailer_epoch() -> int64
extern fn ndb_persist_ckpt_trailer_offset() -> int64
extern fn ndb_resultset_is_error(rs: int64) -> int64

fn ndb_wal_recover_db_nc(db_ptr: int64) -> int64 {
    if g_wal_handle == 0 { return 0 - 1 }
    // internal-ref: checkpoint-afbakening. De .ndb-trailer (geschreven door de
    // laatste geslaagde checkpoint-save) zegt: alles tot-en-met dit offset,
    // in dezelfde WAL-epoche, zit al in de .ndb.
    // - trailer-epoch == WAL-header-epoch: skip tot offset, replay de rest
    //   (post-checkpoint writes; crash tussen save en truncate hoort hier).
    // - epoche's verschillen: de WAL is of leeg-verse (na geslaagde
    //   checkpoint is de header-epoch al gebumpt) of de trailer is ouder —
    //   in beide gevallen is de .ndb nooit "verder" dan de WAL, dus alles
    //   replayen vanaf de header is duplicaat-vrij.
    let t_epoch: int64 = ndb_persist_ckpt_trailer_epoch()
    let t_offset: int64 = ndb_persist_ckpt_trailer_offset()
    let scan_from: int64 = WAL_HEADER_SIZE
    if t_epoch >= 0 && t_offset > WAL_HEADER_SIZE {
        if t_epoch == g_wal_epoch {
            scan_from = t_offset
        } else {
            scan_from = WAL_HEADER_SIZE
        }
    }
    // Seek naar scan-start
    ndb_file_seek(g_wal_handle, scan_from)
    // internal-ref BEVINDING 2: de oude recovery gebruikte fixed arrays met
    // max_recs=4096 — alles daarna werd STIL genegeerd (dataverlies na
    // crash, bewezen door kill -9 drill: exact 4095 rijen hersteld).
    // Nieuwe aanpak: streaming replay, O(1) geheugen. SQL-records binnen
    // een transactie liggen aaneengesloten vóór hun COMMIT-marker, dus
    // volstaat 1 start-offset per pending groep; bij COMMIT seeken we
    // terug en replayen we de groep record-voor-record.
    let count: int64 = 0
    let scanning: int64 = 1
    let pending_start: int64 = 0
    let prev_recovery: int64 = g_wal_recovery
    g_wal_recovery = 1
    // internal-ref: zelfhelend torn-tail. good_off = offset na het laatst
    // structuur-geldige commit-punt (COMMIT/ROLLBACK/CHECKPOINT). Bij
    // parse-faal (torn/garbage) kappen we de WAL fysiek terug naar good_off
    // + fsync — volgende append begint dan op een schone grens i.p.v. de
    // corruptie permanent mee te slepen (runK: 299 uncommitted + torn).
    let good_off: int64 = scan_from
    g_wal_replay_failures = 0
    while scanning == 1 {
        let rec_type: int64 = ndb_file_read_i64(g_wal_handle)
        if rec_type == WAL_REC_SQL {
            let sql_len: int64 = ndb_file_read_i64(g_wal_handle)
            if sql_len <= 0 || sql_len >= 16777216 {
                scanning = 0
            } else {
                let cur_off: int64 = ndb_file_tell(g_wal_handle)
                if pending_start == 0 {
                    pending_start = cur_off - 16
                }
                ndb_file_seek(g_wal_handle, cur_off + sql_len)
            }
        } else {
            if rec_type == WAL_REC_COMMIT {
                let resume_off: int64 = ndb_file_tell(g_wal_handle)
                if pending_start != 0 {
                    ndb_file_seek(g_wal_handle, pending_start)
                    let replaying: int64 = 1
                    while replaying == 1 {
                        let rt: int64 = ndb_file_read_i64(g_wal_handle)
                        if rt == WAL_REC_SQL {
                            let sl: int64 = ndb_file_read_i64(g_wal_handle)
                            if sl > 0 && sl < 16777216 {
                                let sql_buf: int64 = noodle_alloc(sl + 1)
                                ndb_file_read_bytes(g_wal_handle, sql_buf, sl)
                                ndb_byte_set(sql_buf, sl, 0)
                                let rs: int64 = ndb_execute_simple(db_ptr as *SqlDatabase, sql_buf as *int8, sl)
                                // internal-ref: replay-fouten tellen (S1-klasse
                                // zichtbaarheid) — een schema-loze replay is
                                // voortaan meetbaar i.p.v. een kale COUNT-faal
                                if rs == 0 {
                                    g_wal_replay_failures = g_wal_replay_failures + 1
                                } else {
                                    if ndb_resultset_is_error(rs) != 0 {
                                        g_wal_replay_failures = g_wal_replay_failures + 1
                                    }
                                }
                                noodle_free(sql_buf)
                                count = count + 1
                            } else {
                                replaying = 0
                            }
                        } else {
                            replaying = 0
                        }
                    }
                }
                pending_start = 0
                good_off = resume_off
                ndb_file_seek(g_wal_handle, resume_off)
            } else {
                if rec_type == WAL_REC_CHECKPOINT {
                    // internal-ref: checkpoint-marker (epoch) — structuur-geldig
                    // scan-punt, geen replay-data
                    let m_epoch: int64 = ndb_file_read_i64(g_wal_handle)
                    pending_start = 0
                    good_off = ndb_file_tell(g_wal_handle)
                } else {
                    if rec_type == WAL_REC_ROLLBACK {
                        pending_start = 0
                        good_off = ndb_file_tell(g_wal_handle)
                    } else {
                        scanning = 0
                    }
                }
            }
        }
    }
    g_wal_recovery = prev_recovery
    // internal-ref: torn-tail opruimen — fysiek truncate naar het laatste
    // geldige commit-punt + fsync. Alleen als er echt iets achter staat.
    let end_off: int64 = ndb_file_seek_end(g_wal_handle)
    if end_off > good_off {
        ndb_file_truncate(g_wal_handle, good_off)
        ndb_file_sync(g_wal_handle)
    }
    // append-offset bijhouden met de (mogelijk gecapte) werkelijkheid
    g_wal_append_offset = good_off
    return count
}

// ========================================
// API wrappers
// ========================================

pub fn ndb_api_wal_open(db_path: *int8) -> int64 {
    return ndb_wal_open_nc(db_path as int64)
}

pub fn ndb_api_wal_close() -> int64 {
    return ndb_wal_close_nc()
}

pub fn ndb_api_wal_is_active() -> int64 {
    return ndb_wal_is_active_nc()
}

pub fn ndb_api_wal_delete(db_path: *int8) -> int64 {
    return ndb_wal_delete_nc(db_path as int64)
}

pub fn ndb_api_wal_log(sql: *int8, sql_len: int64) -> int64 {
    return ndb_wal_log_sql_nc(sql as int64, sql_len)
}

pub fn ndb_api_wal_log_commit() -> int64 {
    return ndb_wal_log_commit_nc()
}

pub fn ndb_api_wal_log_rollback() -> int64 {
    return ndb_wal_log_rollback_nc()
}

fn ndb_api_wal_checkpoint(db: *SqlDatabase) -> int64 {
    return ndb_wal_checkpoint_nc(db as int64)
}

pub fn ndb_api_wal_checkpoint_with_path(db: *SqlDatabase, path: *int8) -> int64 {
    return ndb_wal_checkpoint_with_path_nc(db as int64, path as int64)
}

pub fn ndb_api_wal_recover(db: *SqlDatabase) -> int64 {
    return ndb_wal_recover_db_nc(db as int64)
}

pub fn ndb_api_wal_begin_txn() -> int64 {
    return ndb_wal_begin_txn_nc()
}

pub fn ndb_api_wal_in_txn() -> int64 {
    return ndb_wal_in_txn_nc()
}

pub fn ndb_api_wal_reset_txn() -> int64 {
    return ndb_wal_reset_txn_nc()
}

// internal-ref ronde 5: sync-mode API (0=FULL fsync-per-commit, 1=NORMAL fsync-at-checkpoint)
fn ndb_api_wal_set_sync_mode(mode: int64) -> int64 {
    return ndb_wal_set_sync_mode_nc(mode)
}

fn ndb_api_wal_get_sync_mode() -> int64 {
    return ndb_wal_get_sync_mode_nc()
}
