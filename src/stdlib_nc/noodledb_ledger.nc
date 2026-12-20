// noodledb_ledger.nc — internal-ref: hash-chained tamper-evident mutatie-ledger
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Fase 1 prototype: append-only ledger NAAST de bestaande WAL. Elke
// mutatie (SQL-write, READ-audit, COPY-marker) wordt als entry geschreven
// met SHA-256 hash-chaining:
//
//   entry-hash = SHA256(prev-hash(32) || seq(8) || type(8) || ts(8) || payload)
//
// Wijzigen/verwijderen van een historische entry breekt de keten erachter
// (tamper-evident per constructie). Een periodieke anchor (root-hash naar
// aparte locatie) maakt ook volledige herschrijving aantoonbaar.
//
// File-formaat <db>.ledger (append-only, NOOIT getruncate):
//   magic  : "NDBLEDG1" (8 bytes)
//   entry  : seq(8) type(8) ts(8) plen(8) | payload(plen) | prev(32) hash(32)
//   anchor : entry met type=9, payload "ANCHOR:<64 hex>" — hex is de
//            chain-top (root-hash) op anker-moment. Zelfde root gaat naar
//            <db>.ledger.anchor (extern bladbewijs, root-compromis-bewijs).
//
// Sync-modes (als WAL): 0=FULL fsync-per-entry, 1=NORMAL flush-per-entry.
//
// NDB-REGEL: feature-logica in NC; alleen crypto/tijd-primitives extern
// (zelfde patroon als noodledb_security.nc). ctypes-vriendelijke pub API.

// - externs: runtime file-API + crypto + tijd -
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64) -> int64
extern fn ndb_file_open(path: int64, mode: int64) -> int64   // 1=rb 2=wb 3=ab 4=r+b
extern fn ndb_file_close(handle: int64) -> int64
extern fn ndb_file_write_bytes(handle: int64, data: int64, len: int64) -> int64
extern fn ndb_file_read_bytes(handle: int64, buf: int64, len: int64) -> int64
extern fn ndb_file_sync(handle: int64) -> int64
extern fn ndb_file_flush(handle: int64) -> int64
extern fn ndb_file_seek(handle: int64, offset: int64) -> int64
extern fn ndb_file_seek_end(handle: int64) -> int64
extern fn ndb_file_tell(handle: int64) -> int64
extern fn ndb_sec_sha256(data: int64, data_len: int64, out32: int64) -> int64
extern fn ndb1293_now_unix() -> int64
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> int64
extern fn ndb_file_read_i64(handle: int64) -> int64

// - entry types -
let LEDG_T_SQL: int64 = 1
let LEDG_T_COMMIT: int64 = 2
let LEDG_T_ROLLBACK: int64 = 3
let LEDG_T_READ: int64 = 4
let LEDG_T_COPY: int64 = 5
let LEDG_T_ANCHOR: int64 = 9

// - proces-global state -
let g_ledg_fh: int64 = 0            // 0 = dicht; handles 1..15
let g_ledg_seq: int64 = 0           // hoogste geldige seq
let g_ledg_prev: int64 = 0          // alloc'd 32B chain-top hash
let g_ledg_anchor_every: int64 = 0  // 0 = auto-anchor uit
let g_ledg_sync: int64 = 0          // 0=FULL, 1=NORMAL
let g_ledg_fault: int64 = 0         // 1 = schrijf stilletjes droppen (sabotage-sim)
let g_ledg_writes: int64 = 0        // PERF-GATE teller
let g_ledg_anchors: int64 = 0
let g_ledg_path: int64 = 0          // eigen kopie van ledger-pad
let g_ledg_path_len: int64 = 0
let g_ledg_scan_seq: int64 = 0      // scan-resultaat: hoogste geldige seq
let g_ledg_scan_n: int64 = 0        // scan-resultaat: aantal entries
let g_ledg_brk_reason: int64 = 0    // debug: 1=seq-gap 2=hash-mismatch 3=prev-link

pub fn ndb_ledger_brk_reason() -> int64 {
    return g_ledg_brk_reason
}

// scratch: run-state (32 prev + 32 fprev + 32 fhash + 32 calc + 32 hdr
// + 64 anchor/rapport + payload-cap). Layout in één alloc, vaste offsets.
// internal-ref -> internal-ref (HISTORISCH, gefixt 12okt): top-level reken-lets
// folden sinds nc_to_nir._fold_const_init (internal-ref, commit 675fee9bf) naar
// een constante en emitten niet langer stil als C-global 0. Het destijds
// bewezen falen (_g_LEDG_IMG_CAP = 0 -> noodle_alloc(0) -> malloc-header
// corruptie) is codegen-klasse-gedekt. LEDG_IMG_CAP_LIT blijft ALS
// letterlijke staan (defensief: bewezen draaiend pad, geen reden te wisselen).
let g_ledg_img: int64 = 0
// 224 + 1048576 payload-zone + 56 hash-prefix + 1048576 image-zone:
let LEDG_IMG_CAP_LIT: int64 = 2097432

fn ndb_ledg_scratch() -> int64 {
    if g_ledg_img == 0 {
        g_ledg_img = noodle_alloc(2097432) as int64
    }
    return g_ledg_img
}

// vaste scratch-offsets: run-state + payload-leeszone + hash-image-zone
// (internal-ref bugfix: image MOET een eigen zone hebben — bij de scan lag de
// gelezen payload op dezelfde offset als de preimage, waardoor de hash de
// payload overschreef vóór de copy-lus: keten "brak" op elke eigen entry)
fn ledg_off_prev() -> int64 { return 0 }
fn ledg_off_fprev() -> int64 { return 32 }
fn ledg_off_fhash() -> int64 { return 64 }
fn ledg_off_calc() -> int64 { return 96 }
fn ledg_off_hdr() -> int64 { return 128 }
fn ledg_off_pl() -> int64 { return 160 }
fn ledg_off_img() -> int64 { return 160 + 1048576 }

// - int64 <-> 8 native bytes (zelfde patroon als ndb_wal_put_i64) -
fn ndb_ledg_put_i64(buf: int64, off: int64, val: int64) -> void {
    ndb_byte_set(buf, off + 0, val & 255)
    ndb_byte_set(buf, off + 1, (val >> 8) & 255)
    ndb_byte_set(buf, off + 2, (val >> 16) & 255)
    ndb_byte_set(buf, off + 3, (val >> 24) & 255)
    ndb_byte_set(buf, off + 4, (val >> 32) & 255)
    ndb_byte_set(buf, off + 5, (val >> 40) & 255)
    ndb_byte_set(buf, off + 6, (val >> 48) & 255)
    ndb_byte_set(buf, off + 7, (val >> 56) & 255)
}

fn ndb_ledg_get_i64(buf: int64, off: int64) -> int64 {
    let acc: int64 = ndb_byte_get(buf, off + 7)
    acc = (acc << 8) | ndb_byte_get(buf, off + 6)
    acc = (acc << 8) | ndb_byte_get(buf, off + 5)
    acc = (acc << 8) | ndb_byte_get(buf, off + 4)
    acc = (acc << 8) | ndb_byte_get(buf, off + 3)
    acc = (acc << 8) | ndb_byte_get(buf, off + 2)
    acc = (acc << 8) | ndb_byte_get(buf, off + 1)
    acc = (acc << 8) | ndb_byte_get(buf, off)
    return acc
}

// header-veld lezen: byte-reconstructie met alleen + en * (256-powers via
// vermenigvuldiging — de << variant hierboven bleek niet betrouwbaar in
// deze codegen); idx 0..3 -> veld op byte idx*8
fn ndb_ledg_hdr_get(fh: int64, hdr: int64, idx: int64) -> int64 {
    let b0: int64 = ndb_byte_get(hdr, idx * 8)
    let b1: int64 = ndb_byte_get(hdr, idx * 8 + 1)
    let b2: int64 = ndb_byte_get(hdr, idx * 8 + 2)
    let b3: int64 = ndb_byte_get(hdr, idx * 8 + 3)
    let b4: int64 = ndb_byte_get(hdr, idx * 8 + 4)
    let b5: int64 = ndb_byte_get(hdr, idx * 8 + 5)
    let b6: int64 = ndb_byte_get(hdr, idx * 8 + 6)
    let b7: int64 = ndb_byte_get(hdr, idx * 8 + 7)
    let acc: int64 = b0 + b1 * 256 + b2 * 65536 + b3 * 16777216
    acc = acc + b4 * 4294967296 + b5 * 1099511627776
    acc = acc + b6 * 281474976710656 + b7 * 72057594037927936
    return acc
}


// - hash: SHA256(prev || seq || type || ts || payload) -
// image-cap: 56 + plen; hergebruikt ledg_off_pl() zone van de scratch.
fn ndb_ledg_hash(prev: int64, seq: int64, typ: int64, ts: int64,
                 payload: int64, plen: int64, out32: int64) -> int64 {
    let img: int64 = ndb_ledg_scratch() + ledg_off_img()
    let i: int64 = 0
    while i < 32 {
        ndb_byte_set(img, i, ndb_byte_get(prev, i))
        i = i + 1
    }
    ndb_ledg_put_i64(img, 32, seq)
    ndb_ledg_put_i64(img, 40, typ)
    ndb_ledg_put_i64(img, 48, ts)
    let j: int64 = 0
    while j < plen {
        ndb_byte_set(img, 56 + j, ndb_byte_get(payload, j))
        j = j + 1
    }
    return ndb_sec_sha256(img, 56 + plen, out32)
}

fn ndb_ledg_zero32(buf: int64) -> void {
    let i: int64 = 0
    while i < 32 {
        ndb_byte_set(buf, i,  0)
        i = i + 1
    }
}

fn ndb_ledg_byteeq(a: int64, b: int64, n: int64) -> int64 {
    let i: int64 = 0
    while i < n {
        if ndb_byte_get(a, i) != ndb_byte_get(b, i) { return 0 }
        i = i + 1
    }
    return 1
}

fn ndb_ledg_magic_write(fh: int64) -> int64 {
    // "NDBLEDG1"
    let buf: int64 = ndb_ledg_scratch() + ledg_off_pl()
    ndb_byte_set(buf, 0, 78)   // N
    ndb_byte_set(buf, 1, 68)   // D
    ndb_byte_set(buf, 2, 66)   // B
    ndb_byte_set(buf, 3, 76)   // L
    ndb_byte_set(buf, 4, 69)   // E
    ndb_byte_set(buf, 5, 68)   // D
    ndb_byte_set(buf, 6, 71)   // G
    ndb_byte_set(buf, 7, 49)   // 1
    return ndb_file_write_bytes(fh, buf, 8)
}

fn ndb_ledg_magic_ok(mbuf: int64) -> int64 {
    if ndb_byte_get(mbuf, 0) != 78 { return 0 }
    if ndb_byte_get(mbuf, 1) != 68 { return 0 }
    if ndb_byte_get(mbuf, 2) != 66 { return 0 }
    if ndb_byte_get(mbuf, 3) != 76 { return 0 }
    if ndb_byte_get(mbuf, 4) != 69 { return 0 }
    if ndb_byte_get(mbuf, 5) != 68 { return 0 }
    if ndb_byte_get(mbuf, 6) != 71 { return 0 }
    if ndb_byte_get(mbuf, 7) != 49 { return 0 }
    return 1
}

// - open/close -
pub fn ndb_ledger_open(db_path: *int8) -> int64 {
    if db_path == null_ptr() { return 0 - 1 }
    let plen: int64 = nc_strlen(db_path)
    if plen <= 0 { return 0 - 1 }
    if g_ledg_fh != 0 { ndb_ledger_close() }
    // pad <db_path>.ledger (8 chars + NUL)
    let lp: int64 = noodle_alloc(plen + 9) as int64
    if lp == 0 { return 0 - 2 }
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(lp, i, ndb_byte_get(db_path as int64, i))
        i = i + 1
    }
    ndb_byte_set(lp, plen,     46)   // .
    ndb_byte_set(lp, plen + 1, 108)  // l
    ndb_byte_set(lp, plen + 2, 101)  // e
    ndb_byte_set(lp, plen + 3, 100)  // d
    ndb_byte_set(lp, plen + 4, 103)  // g
    ndb_byte_set(lp, plen + 5, 101)  // e
    ndb_byte_set(lp, plen + 6, 114)  // r
    ndb_byte_set(lp, plen + 7, 0)
    // eigen kopie van het pad (internal-ref-les: caller-ptr kan temporary zijn)
    if g_ledg_path != 0 { noodle_free(g_ledg_path) }
    g_ledg_path = noodle_alloc(plen + 9) as int64
    if g_ledg_path == 0 { return 0 - 2 }
    let k: int64 = 0
    while k < plen + 8 {
        ndb_byte_set(g_ledg_path, k, ndb_byte_get(lp, k))
        k = k + 1
    }
    ndb_byte_set(g_ledg_path, plen + 8, 0)
    g_ledg_path_len = plen + 8
    // 32B chain-top state
    if g_ledg_prev == 0 {
        g_ledg_prev = noodle_alloc(32) as int64
        if g_ledg_prev == 0 { return 0 - 2 }
    }
    let fh: int64 = ndb_file_open(lp, 4)  // r+b
    if fh <= 0 {
        let fh2: int64 = ndb_file_open(lp, 2)  // wb
        if fh2 <= 0 { return 0 - 3 }
        ndb_ledg_magic_write(fh2)
        ndb_file_sync(fh2)
        ndb_file_close(fh2)
        let fh3: int64 = ndb_file_open(lp, 4)
        if fh3 <= 0 { return 0 - 5 }
        ndb_file_seek_end(fh3)   // append-invariant: positie NA magic (8)
        g_ledg_fh = fh3
        g_ledg_seq = 0
        ndb_ledg_zero32(g_ledg_prev)
    } else {
        let sz: int64 = ndb_file_seek_end(fh)
        if sz == 0 {
            ndb_ledg_magic_write(fh)
            g_ledg_seq = 0
            ndb_ledg_zero32(g_ledg_prev)
        } else {
            let rc: int64 = ndb_ledger_scan_state(fh, g_ledg_prev)
            if rc != 0 {
                ndb_file_close(fh)
                if rc > 0 { return 1000 + rc }
                return rc
            }
            g_ledg_seq = g_ledg_scan_seq
        }
        ndb_file_seek_end(fh)
        g_ledg_fh = fh
    }
    g_ledg_writes = 0
    g_ledg_anchors = 0
    return 0
}

pub fn ndb_ledger_close() -> int64 {
    if g_ledg_fh == 0 { return 0 }
    ndb_file_sync(g_ledg_fh)
    let rc: int64 = ndb_file_close(g_ledg_fh)
    g_ledg_fh = 0
    return rc
}

pub fn ndb_ledger_is_open() -> int64 {
    if g_ledg_fh != 0 { return 1 }
    return 0
}

pub fn ndb_ledger_seq() -> int64 {
    return g_ledg_seq
}

// - keten-scan: valideert + laadt eind-state -
// fh op willekeurige positie (scan doet zelf seek(0)+magic).
// Return 0 = geldig; >0 = break-seq; <0 = IO/structuur-fout.
pub fn ndb_ledger_scan_state(fh: int64, out_prev: int64) -> int64 {
    ndb_file_seek(fh, 0)
    let base: int64 = ndb_ledg_scratch()
    let mbuf: int64 = base + ledg_off_hdr()
    if ndb_file_read_bytes(fh, mbuf, 8) != 8 { return 0 - 2 }
    if ndb_ledg_magic_ok(mbuf) != 1 { return 0 - 3 }
    let prev: int64  = base + ledg_off_prev()
    let fprev: int64 = base + ledg_off_fprev()
    let fhash: int64 = base + ledg_off_fhash()
    let calc: int64  = base + ledg_off_calc()
    let pl: int64    = base + ledg_off_pl()
    ndb_ledg_zero32(prev)
    let expect: int64 = 1
    let n: int64 = 0
    let scanning: int64 = 1
    while scanning == 1 {
        // header-velden direct via read_i64 (fread &val,8 — zelfde pad als
        // de WAL-recovery; byte-reconstructie in NC bleek onbetrouwbaar)
        let seq: int64 = ndb_file_read_i64(fh)
        if seq == 0 && n > 0 {
            // EOF-check: onderscheid echte 0 van einde — peek via tell
            // (een gelezen 0 op EOF: fread geeft 0 bytes, read_i64 -> 0)
            // robuust: houd file-size bij via seek_end eenmalig? Simpel:
            // entry 0 is ongeldig (seq start op 1), dus 0 = einde/garbage.
            scanning = 0
        } else {
            if seq <= 0 && n == 0 { scanning = 0 }
            else {
            let typ: int64 = ndb_file_read_i64(fh)
            let ts: int64 = ndb_file_read_i64(fh)
            let plen: int64 = ndb_file_read_i64(fh)
            if plen < 0 || plen > 1048576 { return 0 - 5 }
            if plen > 0 {
                if ndb_file_read_bytes(fh, pl, plen) != plen { return 0 - 7 }
            }
            if ndb_file_read_bytes(fh, fprev, 32) != 32 { return 0 - 7 }
            if ndb_file_read_bytes(fh, fhash, 32) != 32 { return 0 - 7 }
            if ndb_ledg_hash(prev, seq, typ, ts, pl, plen, calc) != 0 { return 0 - 8 }
            let brk: int64 = 0
            g_ledg_brk_reason = 0
            if seq != expect {
                brk = expect
                g_ledg_brk_reason = 1
            } else {
                if ndb_ledg_byteeq(calc, fhash, 32) != 1 {
                    brk = seq
                    g_ledg_brk_reason = 2
                } else {
                    if ndb_ledg_byteeq(fprev, prev, 32) != 1 {
                        brk = seq
                        g_ledg_brk_reason = 3
                    }
                }
            }
            if brk != 0 {
                g_ledg_scan_n = n
                g_ledg_scan_seq = 0 - brk
                return brk
            }
            let c: int64 = 0
            while c < 32 {
                ndb_byte_set(prev, c, ndb_byte_get(fhash, c))
                c = c + 1
            }
            expect = expect + 1
            n = n + 1
            }
        }
    }
    // exporteer eind-state
    let c2: int64 = 0
    while c2 < 32 {
        ndb_byte_set(out_prev, c2, ndb_byte_get(prev, c2))
        c2 = c2 + 1
    }
    g_ledg_scan_n = n
    g_ledg_scan_seq = n
    return 0
}

pub fn ndb_ledger_scan_last_seq() -> int64 {
    return g_ledg_scan_seq
}

pub fn ndb_ledger_scan_count() -> int64 {
    return g_ledg_scan_n
}

// - append -
// Return: nieuwe seq (>0) of fout (<0).
pub fn ndb_ledger_append(typ: int64, payload: int64, plen: int64) -> int64 {
    if g_ledg_fh == 0 { return 0 - 1 }
    if plen < 0 || plen > 1048576 { return 0 - 2 }
    if plen > 0 && payload == 0 { return 0 - 2 }
    if g_ledg_fault == 1 {
        g_ledg_writes = g_ledg_writes + 1
        return 0 - 90
    }
    let base: int64 = ndb_ledg_scratch()
    let seq: int64 = g_ledg_seq + 1
    let ts: int64 = ndb1293_now_unix()
    let eh: int64 = base + ledg_off_calc()
    if ndb_ledg_hash(g_ledg_prev, seq, typ, ts, payload, plen, eh) != 0 { return 0 - 3 }
    let hdr: int64 = base + ledg_off_hdr()
    ndb_ledg_put_i64(hdr, 0, seq)
    ndb_ledg_put_i64(hdr, 8, typ)
    ndb_ledg_put_i64(hdr, 16, ts)
    ndb_ledg_put_i64(hdr, 24, plen)
    let fh: int64 = g_ledg_fh
    if ndb_file_write_bytes(fh, hdr, 32) != 0 { return 0 - 4 }
    if plen > 0 {
        if ndb_file_write_bytes(fh, payload, plen) != 0 { return 0 - 4 }
    }
    if ndb_file_write_bytes(fh, g_ledg_prev, 32) != 0 { return 0 - 4 }
    if ndb_file_write_bytes(fh, eh, 32) != 0 { return 0 - 4 }
    if g_ledg_sync == 0 {
        ndb_file_sync(fh)
    } else {
        ndb_file_flush(fh)
    }
    g_ledg_seq = seq
    let c: int64 = 0
    while c <  32 {
        ndb_byte_set(g_ledg_prev, c, ndb_byte_get(eh, c))
        c = c + 1
    }
    g_ledg_writes = g_ledg_writes + 1
    // auto-anchor
    if g_ledg_anchor_every > 0 {
        if seq % g_ledg_anchor_every == 0 {
            let arc: int64 = ndb_ledger_anchor_to(ndb_ledg_anchor_path())
            if arc < 0 { return 0 - 6 }
        }
    }
    return seq
}

// anchor-pad: <ledger-pad>.anchor
let g_ledg_anchorpath: int64 = 0
fn ndb_ledg_anchor_path() -> *int8 {
    if g_ledg_path == 0 { return null_ptr() }
    if g_ledg_anchorpath != 0 { noodle_free(g_ledg_anchorpath) }
    g_ledg_anchorpath = noodle_alloc(g_ledg_path_len + 9) as int64
    let i: int64 = 0
    while i < g_ledg_path_len {
        ndb_byte_set(g_ledg_anchorpath, i, ndb_byte_get(g_ledg_path, i))
        i = i + 1
    }
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len,     46)   // .
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len + 1, 97)   // a
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len + 2, 110)  // n
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len + 3, 99)   // c
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len + 4, 104)  // h
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len + 5, 111)  // o
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len + 6, 114)  // r
    ndb_byte_set(g_ledg_anchorpath, g_ledg_path_len + 7, 0)
    return g_ledg_anchorpath as *int8
}

// - anchor (bewijs-3): ANCHOR-entry + extern bladbewijs -
pub fn ndb_ledger_anchor_to(anchor_path: *int8) -> int64 {
    if g_ledg_fh == 0 { return 0 - 1 }
    if anchor_path == null_ptr() { return 0 - 2 }
    let base: int64 = ndb_ledg_scratch()
    // payload "ANCHOR:<root-hex>"
    let pl: int64 = base + ledg_off_pl()
    ndb_ledg_str7(pl, 65, 78, 67, 72, 79, 82, 58)  // "ANCHOR:"
    ndb_ledg_root_hex(pl + 7)
    let seq: int64 = ndb_ledger_append(LEDG_T_ANCHOR, pl, 7 + 64)
    if seq < 0 { return seq }
    g_ledg_anchors = g_ledg_anchors + 1
    // extern bladbewijs: root-hex + newline
    let fh: int64 = ndb_file_open(anchor_path as int64, 2)
    if fh <= 0 { return 0 - 3 }
    let out: int64 = base + ledg_off_pl()
    ndb_ledg_root_hex(out)
    ndb_byte_set(out, 64, 10)
    if ndb_file_write_bytes(fh, out, 65) != 0 {
        ndb_file_close(fh)
        return 0 - 4
    }
    ndb_file_sync(fh)
    ndb_file_close(fh)
    return seq
}

fn ndb_ledg_str7(buf: int64, a: int64, b: int64, c: int64, d: int64,
                 e: int64, f: int64, g: int64) -> void {
    ndb_byte_set(buf, 0, a)
    ndb_byte_set(buf, 1, b)
    ndb_byte_set(buf, 2, c)
    ndb_byte_set(buf, 3, d)
    ndb_byte_set(buf, 4, e)
    ndb_byte_set(buf, 5, f)
    ndb_byte_set(buf, 6, g)
}

// root-hex (64 chars) van chain-top naar out
fn ndb_ledg_root_hex(out: int64) -> void {
    let hexchars: int64 = ndb_ledg_hexchars()
    let i: int64 = 0
    while i < 32 {
        let b: int64 = ndb_byte_get(g_ledg_prev, i)
        ndb_byte_set(out, i * 2,     ndb_byte_get(hexchars, (b >> 4) & 15))
        ndb_byte_set(out, i * 2 + 1, ndb_byte_get(hexchars, b & 15))
        i = i + 1
    }
}

let g_ledg_hexbuf: int64 = 0
fn ndb_ledg_hexchars() -> int64 {
    if g_ledg_hexbuf == 0 {
        g_ledg_hexbuf = noodle_alloc(17) as int64
        // "0123456789abcdef"
        ndb_byte_set(g_ledg_hexbuf, 0, 48)
        ndb_byte_set(g_ledg_hexbuf, 1, 49)
        ndb_ledg_hex_rest(g_ledg_hexbuf)
    }
    return g_ledg_hexbuf
}

fn ndb_ledg_hex_rest(buf: int64) -> void {
    ndb_byte_set(buf, 2, 50)
    ndb_byte_set(buf, 3, 51)
    ndb_byte_set(buf, 4, 52)
    ndb_byte_set(buf, 5, 53)
    ndb_byte_set(buf, 6, 54)
    ndb_byte_set(buf, 7, 55)
    ndb_byte_set(buf, 8, 56)
    ndb_byte_set(buf, 9, 57)
    ndb_byte_set(buf, 10, 97)
    ndb_byte_set(buf, 11, 98)
    ndb_byte_set(buf, 12, 99)
    ndb_byte_set(buf, 13, 100)
    ndb_byte_set(buf, 14, 101)
    ndb_byte_set(buf, 15, 102)
    ndb_byte_set(buf, 16, 0)
}

// - validatie (bewijs-1): onafhankelijke lees-open -
pub fn ndb_ledger_validate(ledger_path: *int8, out_n: *int64) -> int64 {
    if out_n != null_ptr() { out_n[0] = 0 }
    if ledger_path == null_ptr() { return 0 - 1 }
    let fh: int64 = ndb_file_open(ledger_path as int64, 1)  // rb
    if fh <= 0 { return 0 - 2 }
    let base: int64 = ndb_ledg_scratch()
    let prevbuf: int64 = base + ledg_off_fprev()
    let rc: int64 = ndb_ledger_scan_state(fh, prevbuf)
    if rc == 0 {
        if out_n != null_ptr() { out_n[0] = g_ledg_scan_n }
    }
    ndb_file_close(fh)
    return rc
}

// - forensic dump (bewijs-2) -
// headers (seq,type,ts,plen per entry) naar out_hdr, payloads naar out_pl.
// Return aantal entries of <0.
pub fn ndb_ledger_dump(ledger_path: *int8, out_hdr: int64, hdr_cap: int64,
                       out_pl: int64, pl_cap: int64) -> int64 {
    if ledger_path == null_ptr() { return 0 - 1 }
    let fh: int64 = ndb_file_open(ledger_path as int64, 1)
    if fh <= 0 { return 0 - 2 }
    let base: int64 = ndb_ledg_scratch()
    let mbuf: int64 = base + ledg_off_hdr()
    if ndb_file_read_bytes(fh, mbuf, 8) != 8 { ndb_file_close(fh); return 0 - 3 }
    if ndb_ledg_magic_ok(mbuf) != 1 { ndb_file_close(fh); return 0 - 4 }
    let n: int64 = 0
    let pl_used: int64 = 0
    let scanning: int64 = 1
    while scanning == 1 {
        let r: int64 = ndb_file_read_bytes(fh, mbuf, 32)
        if r == 0 {
            scanning = 0
        } else {
            if r != 32 { ndb_file_close(fh); return 0 - 5 }
            let seq: int64 = ndb_ledg_hdr_get(fh, mbuf, 0)
            let typ: int64 = ndb_ledg_hdr_get(fh, mbuf, 1)
            let ts: int64 = ndb_ledg_hdr_get(fh, mbuf, 2)
            let plen: int64 = ndb_ledg_hdr_get(fh, mbuf, 3)
            if plen < 0 || plen > 1048576 { ndb_file_close(fh); return 0 - 6 }
            if n < hdr_cap {
                ndb_ledg_put_i64(out_hdr + n * 32, 0, seq)
                ndb_ledg_put_i64(out_hdr + n * 32, 8, typ)
                ndb_ledg_put_i64(out_hdr + n * 32, 16, ts)
                ndb_ledg_put_i64(out_hdr + n * 32, 24, plen)
            }
            if plen > 0 {
                let dst: int64 = 0
                if pl_used + plen <= pl_cap {
                    dst = out_pl + pl_used
                } else {
                    dst = base + ledg_off_pl()
                }
                if ndb_file_read_bytes(fh, dst, plen) != plen {
                    ndb_file_close(fh)
                    return 0 - 8
                }
                pl_used = pl_used + plen
            }
            // skip prev+hash
            if ndb_file_read_bytes(fh, mbuf, 32) != 32 { ndb_file_close(fh); return 0 - 9 }
            if ndb_file_read_bytes(fh, mbuf, 32) != 32 { ndb_file_close(fh); return 0 - 9 }
            n = n + 1
        }
    }
    ndb_file_close(fh)
    return n
}

// - tamper-testhook (bewijs-1): flip 1 byte in historische entry -
pub fn ndb_ledger_tamper_flip(ledger_path: *int8, entry_seq: int64, byte_off: int64) -> int64 {
    if ledger_path == null_ptr() { return 0 - 1 }
    if entry_seq < 1 || byte_off < 0 { return 0 - 2 }
    let fh: int64 = ndb_file_open(ledger_path as int64, 4)
    if fh <= 0 { return 0 - 3 }
    let base: int64 = ndb_ledg_scratch()
    let mbuf: int64 = base + ledg_off_hdr()
    if ndb_file_read_bytes(fh, mbuf, 8) != 8 { ndb_file_close(fh); return 0 - 4 }
    let pos: int64 = 8
    let found: int64 = 0
    let s: int64 = 1
    while s <= entry_seq && found == 0 {
        if ndb_file_read_bytes(fh, mbuf, 32) != 32 { ndb_file_close(fh); return 0 - 5 }
        let plen: int64 = ndb_ledg_hdr_get(fh, mbuf, 3)
        if s == entry_seq {
            if byte_off >= plen + 64 { ndb_file_close(fh); return 0 - 6 }
            found = 1
        } else {
            pos = pos + 32 + plen + 64
            ndb_file_seek(fh, pos)
        }
        s = s + 1
    }
    if found == 0 { ndb_file_close(fh); return 0 - 8 }
    let target: int64 = pos +  32 + byte_off
    ndb_file_seek(fh, target)
    if ndb_file_read_bytes(fh, mbuf, 1) != 1 { ndb_file_close(fh); return 0 - 10 }
    let nb: int64 = ndb_byte_get(mbuf, 0) ^ 255
    ndb_file_seek(fh, target)
    ndb_ledg_put_byte(fh, target, nb)
    ndb_file_sync(fh)
    ndb_file_close(fh)
    return 0
}

fn ndb_ledg_put_byte(fh: int64, pos: int64, b: int64) -> void {
    ndb_file_seek(fh, pos)
    let base: int64 = ndb_ledg_scratch()
    ndb_byte_set(base, 0, b & 255)
    ndb_file_write_bytes(fh, base, 1)
}

// - configuratie + stats -
pub fn ndb_ledger_sync_mode_set(m: int64) -> int64 {
    if m == 1 { g_ledg_sync = 1 } else { g_ledg_sync = 0 }
    return 0
}

pub fn ndb_ledger_anchor_every_set(n: int64) -> int64 {
    if n > 0 { g_ledg_anchor_every = n } else { g_ledg_anchor_every = 0 }
    return 0
}

pub fn ndb_ledger_fault_set(m: int64) -> int64 {
    if m == 1 { g_ledg_fault = 1 } else { g_ledg_fault = 0 }
    return 0
}

pub fn ndb_ledger_writes() -> int64 {
    return g_ledg_writes
}

pub fn ndb_ledger_anchors() -> int64 {
    return g_ledg_anchors
}

pub fn ndb_ledger_root_hex_out(out_buf: int64) -> int64 {
    if out_buf == 0 { return 0 - 1 }
    ndb_ledg_root_hex(out_buf)
    ndb_byte_set(out_buf, 64, 0)
    return 0
}
