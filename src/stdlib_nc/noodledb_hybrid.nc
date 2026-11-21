// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_hybrid.nc -- intern: hybride opslag (prototype intern).
//
// Grote bestanden (>= drempel, default 1 MB) als plain files op de drager;
// catalogus in NDB; kleine bestanden + systeemtoestand blijven volledig NDB.
// Leespad voor grote bestanden = direct pread op de plain file (ext4/page-
// cache-snelheid), NIET de words-tabel (meetrapport intern: 3,5-18,4 MB/s
// vs 708-1300 MB/s raw; geen crossing >= 1 MB).
//
// Publieke API (C-callable vanuit de dylib; cur = live NdbCursor):
//   hybrid_init(cur)                        -> int64  (tabellen)
//   hybrid_route_for(cur, path, size)       -> int64  (0=NDB, 1=plain+cat)
//   hybrid_put(cur, path, buf, len, policy) -> int64  (write plain + pending)
//   hybrid_finalize(cur, path)              -> int64  (hash + complete)
//   hybrid_readall(cur, path, out_len)      -> *int8  (catalogus -> pread)
//   hybrid_read_range(cur, path, off, len, out_len) -> *int8
//   hybrid_read_release()                   -> void   (lees-cache vrijgeven)
//
// READ-CONTRACT (intern perf-fix): hybrid_readall/hybrid_read_range
// retourneren een buffer in MODULE-EIGENDOM — geldig t/m de volgende
// hybrid_read*-call of hybrid_read_release(). De caller freet NIET
// (noodle_free op de retour-pointer = invalid free).
// Reden: first-touch page-faults op een verse alloc per call kosten
// ~3,3ms per 8MB (gemeten 9okt: koud 2563 MB/s vs warm 8473 MB/s,
// pure fault-kost zonder I/O 2100 MB/s) — de module hergebruikt daarom
// een interne buffer, net als Python's open().read() zijn heap hergebruikt.
//   hybrid_scan_heal(cur, datadir, dirlen)  -> int64  (pending-entries helen)
//   hybrid_stats_pending(cur)               -> int64
//   hybrid_stats_complete(cur)              -> int64
//   hybrid_entry_status(cur, path)          -> int64  (0=geen,1=pending,2=complete)
//   hybrid_entry_size(cur, path)            -> int64
//   hybrid_set_threshold(bytes)             -> void
//   hybrid_threshold()                      -> int64
//   hybrid_bench_now()                      -> int64  (C-klok ns)
//
// Ontwerp-regels: geen fn-in-fn (intern), geen append/push (dodenlijst
// 19-20sep), helpers top-level, if-haakjes verplicht, lengte altijd als
// parameter meegeven. Alles .nc (NDB-REGEL): file-IO via de bewezen
// ndb_file_* runtime-externs, timing via ndb741_now_ns.
//
// Ownership-conventie: TEXT-cellen in fetchall_batch-batches zijn eigendom
// van de resultset (noo768/ndb_test-patroon) — elke langlevende waarde wordt
// DIEP GEKOPIEERD vóór een volgende execute op dezelfde cursor (die de
// vorige resultset freed).

// ========================================
// Externe runtime-primitives (bewezen aanwezig: ndb_fast_stubs.c / api)
// ========================================
extern fn ndb_api_execute_simple(cursor: *NdbCursor, sql: *int8, sql_len: int64) -> *NdbCursor
extern fn ndb_api_execute(cursor: *NdbCursor, sql: *int8, sql_len: int64,
                          params: *int64, num_params: int64) -> *NdbCursor
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_file_open(path: int64, mode: int64) -> int64   // 1=rb 2=wb 3=ab 4=r+b
extern fn ndb_file_close(handle: int64) -> int64
extern fn ndb_file_read_bytes(handle: int64, buf: int64, len: int64) -> int64
extern fn ndb_file_write_bytes(handle: int64, data: int64, len: int64) -> int64
extern fn ndb_file_seek(handle: int64, offset: int64) -> int64
extern fn ndb_file_seek_end(handle: int64) -> int64
extern fn ndb_file_tell(handle: int64) -> int64
extern fn ndb_file_sync(handle: int64) -> int64
extern fn ndb_file_exists(path: int64) -> int64
extern fn ndb_file_delete(path: int64) -> int64
extern fn ndb_byte_get(buf: int64, idx: int64) -> int64
extern fn ndb_byte_set(buf: int64, idx: int64, val: int64) -> int64
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_api_fetchall_batch(cursor: *NdbCursor, num_rows_out: *int64,
                                 num_cols_out: *int64) -> *int64
extern fn ndb741_now_ns() -> int64
// ndb_sec_sha256(data, len, out32) -> int64 (macOS CommonCrypto + Linux shim)
extern fn ndb_sec_sha256(data: int64, data_len: int64, out32: int64) -> int64

// ========================================
// Constanten
// ========================================
let HYB_ROUTE_NDB: int64 = 0      // route: klein/systeem -> volledig NDB
let HYB_ROUTE_PLAIN: int64 = 1    // route: plain file + catalogus
let HYB_ST_PENDING: int64 = 1     // entry-status: plain geschreven, hash loopt
let HYB_ST_COMPLETE: int64 = 2    // entry-status: hash gereed

let hyb_g_threshold: int64 = 1048576   // 1 MB (intern: geen crossing >= 1 MB)
let HYB_CHUNK: int64 = 131072          // 128 KB IO-chunk (intern-methode)

// Interne lees-cache (perf-fix 9okt): first-touch page-faults op een verse
// buffer per call kosten meer dan de fread zelf (gemeten: 8MB koud 3272us
// vs warm 990us). De leesroute hergebruikt deze buffer; groeit bij behoefte.
let hyb_g_rbuf: int64 = 0              // 0 = nog niet gealloceerd
let hyb_g_rbuf_cap: int64 = 0          // huidige capaciteit in bytes

pub fn hybrid_set_threshold(bytes: int64) -> void {
    if bytes < 1024 { return }   // sanity: minimaal 1 KB
    hyb_g_threshold = bytes
}

pub fn hybrid_threshold() -> int64 { return hyb_g_threshold }

pub fn hybrid_bench_now() -> int64 { return ndb741_now_ns() }

// ========================================
// Kleine string-helpers (pure NC)
// ========================================

// bytes kopiiren src -> dst [0, len); retourneert len
fn hyb_copy_bytes(dst: int64, src: int64, len: int64) -> int64 {
    let i: int64 = 0
    while i < len {
        ndb_byte_set(dst, i, ndb_byte_get(src, i))
        i = i + 1
    }
    return len
}

// startswith(p, pre) met pre_len = nc_strlen(pre)
fn hyb_starts_with(p: *int8, pre: *int8, pre_len: int64) -> int64 {
    let n: int64 = nc_strlen(p)
    if n < pre_len { return 0 }
    let i: int64 = 0
    while i < pre_len {
        if ndb_byte_get(p as int64, i) != ndb_byte_get(pre as int64, i) { return 0 }
        i = i + 1
    }
    return 1
}

// concatenatie van twee NUL-terminated strings (caller freet)
fn hyb_concat(a: *int8, b: *int8) -> *int8 {
    let la: int64 = nc_strlen(a)
    let lb: int64 = nc_strlen(b)
    let out: *int8 = noodle_alloc(la + lb + 1)
    let o: int64 = out as int64
    let w: int64 = hyb_copy_bytes(o, a as int64, la)
    hyb_copy_bytes(o + w, b as int64, lb)
    ndb_byte_set(o, la + lb, 0)
    return out
}

// SQL-'...'-quoting rond pad-string (elke ' verdubbeld; caller freet)
fn hyb_quote(path: *int8) -> *int8 {
    let n: int64 = nc_strlen(path)
    let out: *int8 = noodle_alloc(2 * n + 3)
    let o: int64 = out as int64
    let p: int64 = path as int64
    let i: int64 = 0
    let w: int64 = 0
    ndb_byte_set(o, w, 39)
    w = w + 1
    while i < n {
        let c: int64 = ndb_byte_get(p, i)
        ndb_byte_set(o, w, c)
        w = w + 1
        if c == 39 {
            ndb_byte_set(o, w, 39)
            w = w + 1
        }
        i = i + 1
    }
    ndb_byte_set(o, w, 39)
    w = w + 1
    ndb_byte_set(o, w, 0)
    return out
}

// 32 raw bytes -> 64-char lowercase hex + NUL (caller freet)
fn hyb_hex_from_bytes(raw: int64) -> *int8 {
    let out: *int8 = noodle_alloc(65)
    let o: int64 = out as int64
    let hexdigits: *int8 = "0123456789abcdef"
    let h: int64 = hexdigits as int64
    let i: int64 = 0
    while i < 32 {
        let b: int64 = ndb_byte_get(raw, i)
        let hi: int64 = b / 16
        let lo: int64 = b - hi * 16
        ndb_byte_set(o, i * 2, ndb_byte_get(h, hi))
        ndb_byte_set(o, i * 2 + 1, ndb_byte_get(h, lo))
        i = i + 1
    }
    ndb_byte_set(o, 64, 0)
    return out
}

// ========================================
// Policy / routing
// ========================================

// Systeempaden forceren NDB (onafhankelijk van grootte)
fn hyb_is_system_path(path: *int8) -> int64 {
    if hyb_starts_with(path, "/etc/", 5) == 1 { return 1 }
    if hyb_starts_with(path, "/usr/", 5) == 1 { return 1 }
    if hyb_starts_with(path, "/var/", 5) == 1 { return 1 }
    if hyb_starts_with(path, "/proc", 5) == 1 { return 1 }
    if hyb_starts_with(path, "/sys", 4) == 1 { return 1 }
    if hyb_starts_with(path, "/dev/", 5) == 1 { return 1 }
    if hyb_starts_with(path, "/bin", 4) == 1 { return 1 }
    if hyb_starts_with(path, "/sbin", 5) == 1 { return 1 }
    if hyb_starts_with(path, "/lib", 4) == 1 { return 1 }
    return 0
}

// Route-beslissing: 0 = NDB, 1 = plain+catalogus
pub fn hybrid_route_for(cur: *NdbCursor, path: *int8, size: int64) -> int64 {
    if hyb_is_system_path(path) == 1 { return HYB_ROUTE_NDB }
    if size >= hyb_g_threshold { return HYB_ROUTE_PLAIN }
    return HYB_ROUTE_NDB
}

// ========================================
// Init
// ========================================
pub fn hybrid_init(cur: *NdbCursor) -> int64 {
    if cur == null_ptr() { return 0 - 1 }
    let q1: *int8 = "CREATE TABLE hybrid_files (path TEXT, size INT, hash TEXT, status INT, extref TEXT, policy INT)"
    ndb_api_execute_simple(cur, q1, nc_strlen(q1))
    let q2: *int8 = "CREATE TABLE hybrid_policy (id INT, path_prefix TEXT, mode INT, threshold INT)"
    ndb_api_execute_simple(cur, q2, nc_strlen(q2))
    return 0
}

// ========================================
// Catalogus-helpers
// ========================================

// Eén int64-waarde uit een 1-rij/1-kolom SELECT. defval bij 0 rijen;
// defval-1 bij error. INT-kolommen only (status/size/COUNT).
fn hyb_scalar_i64(cur: *NdbCursor, sql: *int8, defval: int64) -> int64 {
    if cur == null_ptr() { return defval - 1 }
    let c2: *NdbCursor = ndb_api_execute_simple(cur, sql, nc_strlen(sql))
    if c2 == null_ptr() { return defval - 1 }
    let nr: int64 = 0
    let ncc: int64 = 0
    let batch: *int64 = ndb_api_fetchall_batch(c2, &nr, &ncc)
    if batch == null_ptr() as *int64 { return defval }
    if nr < 1 { return defval }
    return ndb_arr_get(batch, 0)
}

// SQL-bouw met quoting (caller freet teruggegeven buffer)
fn hyb_q_status(path: *int8) -> *int8 {
    let q: *int8 = hyb_quote(path)
    let pre: *int8 = "SELECT status FROM hybrid_files WHERE path = "
    let sql: *int8 = hyb_concat(pre, q)
    noodle_free(q as int64)
    return sql
}

fn hyb_q_size(path: *int8) -> *int8 {
    let q: *int8 = hyb_quote(path)
    let pre: *int8 = "SELECT size FROM hybrid_files WHERE path = "
    let sql: *int8 = hyb_concat(pre, q)
    noodle_free(q as int64)
    return sql
}

pub fn hybrid_entry_status(cur: *NdbCursor, path: *int8) -> int64 {
    let sql: *int8 = hyb_q_status(path)
    let v: int64 = hyb_scalar_i64(cur, sql, 0)
    noodle_free(sql as int64)
    return v
}

pub fn hybrid_entry_size(cur: *NdbCursor, path: *int8) -> int64 {
    let sql: *int8 = hyb_q_size(path)
    let v: int64 = hyb_scalar_i64(cur, sql, 0 - 1)
    noodle_free(sql as int64)
    return v
}

pub fn hybrid_stats_pending(cur: *NdbCursor) -> int64 {
    let sql: *int8 = "SELECT COUNT(*) FROM hybrid_files WHERE status = 1"
    return hyb_scalar_i64(cur, sql, 0)
}

pub fn hybrid_stats_complete(cur: *NdbCursor) -> int64 {
    let sql: *int8 = "SELECT COUNT(*) FROM hybrid_files WHERE status = 2"
    return hyb_scalar_i64(cur, sql, 0)
}

// extref van entry als DIEPE KOPIE (caller freet); null = geen entry.
// Diep kopiëren omdat de resultset de cel bezit en de volgende execute
// op dezelfde cursor hem freed.
fn hyb_cat_extref(cur: *NdbCursor, path: *int8) -> *int8 {
    let q: *int8 = hyb_quote(path)
    let pre: *int8 = "SELECT extref FROM hybrid_files WHERE path = "
    let sql: *int8 = hyb_concat(pre, q)
    noodle_free(q as int64)
    let c2: *NdbCursor = ndb_api_execute_simple(cur, sql, nc_strlen(sql))
    noodle_free(sql as int64)
    if c2 == null_ptr() { return null_ptr() }
    let nr: int64 = 0
    let ncc: int64 = 0
    let batch: *int64 = ndb_api_fetchall_batch(c2, &nr, &ncc)
    if batch == null_ptr() as *int64 { return null_ptr() }
    if nr < 1 { return null_ptr() }
    let v: int64 = ndb_arr_get(batch, 0)
    if v == 0 { return null_ptr() }
    let n: int64 = nc_strlen(v as *int8)
    let cp: *int8 = noodle_alloc(n + 1)
    hyb_copy_bytes(cp as int64, v, n)
    ndb_byte_set(cp as int64, n, 0)
    return cp
}

// Entry wegschrijven: INSERT (prototype: unieke paden; duplicaat-pad via
// crash-venster handled door caller/scan — status-query pakt eerste rij).
fn hyb_cat_insert(cur: *NdbCursor, path: *int8, size: int64, hash: *int8,
                  status: int64, extref: *int8, policy: int64) -> int64 {
    let sql: *int8 = "INSERT INTO hybrid_files VALUES (?,?,?,?,?,?)"
    let params: *int64 = noodle_alloc(6 * 8) as *int64
    params[0] = path as int64
    params[1] = size
    params[2] = hash as int64
    params[3] = status
    params[4] = extref as int64
    params[5] = policy
    let res: *NdbCursor = ndb_api_execute(cur, sql, nc_strlen(sql), params, 6)
    noodle_free(params as int64)
    if res == null_ptr() { return 0 - 1 }
    return 1
}

// ========================================
// File-helpers
// ========================================

// bestandsgrootte via seek_end + tell (handle blijft open)
fn hyb_fsize(h: int64) -> int64 {
    ndb_file_seek_end(h)
    return ndb_file_tell(h)
}

// volledige lezing van open handle in buf (herhaling bij partial reads)
fn hyb_read_full(h: int64, buf: int64, want: int64) -> int64 {
    let got: int64 = 0
    while got < want {
        let r: int64 = ndb_file_read_bytes(h, buf + got, want - got)
        if r <= 0 { return 0 - 1 }
        got = got + r
    }
    return got
}

// pread-aquivalent: seek + full read op [off, off+n)
fn hyb_pread_range(h: int64, buf: int64, off: int64, n: int64) -> int64 {
    ndb_file_seek(h, off)
    return hyb_read_full(h, buf, n)
}

// ========================================
// Ingest: write -> plain file + pending-entry; finalize -> hash + complete
// ========================================
pub fn hybrid_put(cur: *NdbCursor, path: *int8, buf: int64, len: int64,
                  policy: int64) -> int64 {
    if cur == null_ptr() { return 0 - 1 }
    if path == null_ptr() { return 0 - 2 }
    // 1. plain file schrijven + fsync (crash daarna = orphan zonder entry
    //    of entry blijft weg; crash ná entry = pending, scan healt)
    let h: int64 = ndb_file_open(path as int64, 2)  // wb
    if h < 0 { return 0 - 3 }
    let off: int64 = 0
    while off < len {
        let chunk: int64 = len - off
        if chunk > HYB_CHUNK { chunk = HYB_CHUNK }
        // ndb_file_write_bytes retourneert 0=OK / -1=fout (geen byte-count,
        // ndb_fast_stubs.c-contract) — niet vergelijken met chunk.
        let w: int64 = ndb_file_write_bytes(h, buf + off, chunk)
        if w < 0 {
            ndb_file_close(h)
            return 0 - 4
        }
        off = off + chunk
    }
    ndb_file_sync(h)
    ndb_file_close(h)
    // 2. pending-entry (extref = plain pad; status=1).
    // intern les: hash als param 0 (NULL), NIET '' — save schrijft een
    // lege TEXT-cel als stale pointer weg en de loader herstelt die dode
    // pointer in de cel; de eerste UPDATE/free daarop abort (bewezen repro:
    // child put+save+kill9 -> parent finalize abort; NULL rondtript clean).
    return hyb_cat_insert(cur, path, len, null_ptr(), HYB_ST_PENDING, path, policy)
}

// Achtergrondtaak: SHA-256 over de plain file, entry -> complete.
// Retourneert 1 bij succes, negatief bij fout.
pub fn hybrid_finalize(cur: *NdbCursor, path: *int8) -> int64 {
    if cur == null_ptr() { return 0 - 1 }
    let extref: *int8 = hyb_cat_extref(cur, path)
    if extref == null_ptr() { return 0 - 2 }
    let h: int64 = ndb_file_open(extref as int64, 1)  // rb
    if h < 0 {
        noodle_free(extref as int64)
        return 0 - 3
    }
    ndb_file_seek(h, 0)
    let size: int64 = hyb_fsize(h)
    if size < 0 {
        ndb_file_close(h)
        noodle_free(extref as int64)
        return 0 - 4
    }
    ndb_file_seek(h, 0)  // hyb_fsize laat de pointer op EOF — terug naar start
    // one-shot SHA-256 over de volledige inhoud (prototype-scope; de
    // streaming-variant is een follow-up zodra er een incremental primitive
    // is — intern-geheugenretentie zit op range-SELECT, niet op plain IO)
    let data: *int8 = noodle_alloc(size + 1)
    let got: int64 = hyb_read_full(h, data as int64, size)
    ndb_file_close(h)
    if got != size {
        noodle_free(data as int64)
        noodle_free(extref as int64)
        return 0 - 5
    }
    let raw: *int8 = noodle_alloc(32)
    ndb_sec_sha256(data as int64, size, raw as int64)
    noodle_free(data as int64)
    let hex: *int8 = hyb_hex_from_bytes(raw as int64)
    noodle_free(raw as int64)
    // UPDATE in twee stappen (één-kolom SET = bewezen executor-pad):
    //   UPDATE hybrid_files SET hash = '<hex>' WHERE path = '<p>'
    //   UPDATE hybrid_files SET status = 2 WHERE path = '<p>'
    let qpath: *int8 = hyb_quote(path)
    let qhex: *int8 = hyb_quote(hex)
    let p1: *int8 = "UPDATE hybrid_files SET hash = "
    let p2: *int8 = " WHERE path = "
    let m1: *int8 = hyb_concat(p1, qhex)
    let s1: *int8 = hyb_concat(m1, p2)
    let u1: *int8 = hyb_concat(s1, qpath)
    let r1: *NdbCursor = ndb_api_execute_simple(cur, u1, nc_strlen(u1))
    noodle_free(m1 as int64)
    noodle_free(s1 as int64)
    noodle_free(u1 as int64)
    noodle_free(qhex as int64)
    let p3: *int8 = "UPDATE hybrid_files SET status = 2 WHERE path = "
    let u2: *int8 = hyb_concat(p3, qpath)
    let r2: *NdbCursor = ndb_api_execute_simple(cur, u2, nc_strlen(u2))
    noodle_free(u2 as int64)
    noodle_free(qpath as int64)
    noodle_free(hex as int64)
    noodle_free(extref as int64)
    if r1 == null_ptr() { return 0 - 6 }
    if r2 == null_ptr() { return 0 - 7 }
    return 1
}

// ========================================
// Leesroute: catalogus -> direct pread op de plain file
// ========================================
pub fn hybrid_readall(cur: *NdbCursor, path: *int8, out_len: *int64) -> *int8 {
    return hybrid_read_range(cur, path, 0, 0 - 1, out_len)
}

// Geeft de module-eigen lees-buffer vrij (optioneel; de buffer groeit per
// behoefte en wordt pas ge-freed bij expliciete release). Idempotent.
pub fn hybrid_read_release() -> void {
    if hyb_g_rbuf != 0 {
        noodle_free(hyb_g_rbuf)
        hyb_g_rbuf = 0
    }
    hyb_g_rbuf_cap = 0
}

// len < 0 = tot bestandseinde. Retourneert module-buffer (zie READ-CONTRACT
// in de header: geldig t/m de volgende hybrid_read*-call; caller freet NIET)
// of null bij fout (out_len = -1) of leeg bereik (out_len = 0).
pub fn hybrid_read_range(cur: *NdbCursor, path: *int8, off: int64, len: int64,
                         out_len: *int64) -> *int8 {
    out_len[0] = 0 - 1
    if cur == null_ptr() { return null_ptr() }
    if path == null_ptr() { return null_ptr() }
    let extref: *int8 = hyb_cat_extref(cur, path)
    if extref == null_ptr() { return null_ptr() }
    let h: int64 = ndb_file_open(extref as int64, 1)  // rb
    if h < 0 {
        noodle_free(extref as int64)
        return null_ptr()
    }
    let size: int64 = hyb_fsize(h)
    if size < 0 {
        ndb_file_close(h)
        noodle_free(extref as int64)
        return null_ptr()
    }
    let o: int64 = off
    if o < 0 { o = 0 }
    let n: int64 = len
    if n < 0 { n = size - o }
    if o + n > size { n = size - o }
    if n <= 0 {
        ndb_file_close(h)
        noodle_free(extref as int64)
        out_len[0] = 0
        return null_ptr()
    }
    // Perf-pad (intern, gemeten 9okt): fread rechtstreeks in de module-
    // eigen lees-buffer. First-touch page-faults op een verse alloc per call
    // kostten meer dan de fread zelf (8MB: koud 3272us vs warm 990us).
    // Cache te klein -> groei naar n (geen verdubbeling: bestanden groeien
    // zelden geleidelijk; dubbele alloc-kost is éénmalig per nieuw maximum).
    if n > hyb_g_rbuf_cap {
        if hyb_g_rbuf != 0 { noodle_free(hyb_g_rbuf) }
        hyb_g_rbuf = noodle_alloc(n) as int64
        hyb_g_rbuf_cap = 0
        if hyb_g_rbuf != 0 {
            hyb_g_rbuf_cap = n
        }
    }
    if hyb_g_rbuf == 0 {
        ndb_file_close(h)
        noodle_free(extref as int64)
        return null_ptr()
    }
    let got: int64 = hyb_pread_range(h, hyb_g_rbuf, o, n)
    ndb_file_close(h)
    noodle_free(extref as int64)
    if got != n {
        out_len[0] = 0 - 1
        return null_ptr()
    }
    out_len[0] = n
    return hyb_g_rbuf as *int8
}

// ========================================
// Scan/heal
// ========================================
// Heelt alle pending-entries (hash + complete). kill -9-case: de pending-
// entry stond al in de catalogus, de plain file is de waarheid -> finalize.
// intern scope-notitie: orphan-ADOPTIE (plain file zónder entry) vergt
// een readdir-primitive die de ndb_file_*-set niet heeft; dat is bewust
// een follow-up, het AC noemt "of herstelt de pending-entry".
pub fn hybrid_scan_heal(cur: *NdbCursor, datadir: *int8, dirlen: int64) -> int64 {
    let sql_p: *int8 = "SELECT path FROM hybrid_files WHERE status = 1"
    let c2: *NdbCursor = ndb_api_execute_simple(cur, sql_p, nc_strlen(sql_p))
    if c2 == null_ptr() { return 0 - 1 }
    let nr: int64 = 0
    let ncc: int64 = 0
    let batch: *int64 = ndb_api_fetchall_batch(c2, &nr, &ncc)
    if batch == null_ptr() as *int64 { return 0 }
    if nr < 1 { return 0 }
    // paden DIEP kopiëren vóór mutate (volgende execute freed de resultset)
    let paths: *int64 = noodle_alloc(nr * 8) as *int64
    let i: int64 = 0
    while i < nr {
        let src: int64 = ndb_arr_get(batch, i)
        let plen: int64 = nc_strlen(src as *int8)
        let cp: *int8 = noodle_alloc(plen + 1)
        hyb_copy_bytes(cp as int64, src, plen)
        ndb_byte_set(cp as int64, plen, 0)
        paths[i] = cp as int64
        i = i + 1
    }
    let healed: int64 = 0
    let k: int64 = 0
    while k < nr {
        let p: *int8 = paths[k] as *int8
        let st: int64 = hybrid_entry_status(cur, p)
        if st == HYB_ST_PENDING {
            let r: int64 = hybrid_finalize(cur, p)
            if r == 1 { healed = healed + 1 }
        }
        noodle_free(paths[k])
        k = k + 1
    }
    noodle_free(paths as int64)
    return healed
}
