// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// pub_codemod.nc -- internal-ref: pub-migratie codemod, geschreven in NC zelf.
//
// Doel (ticket stap 2): scan .nc-bestanden, rapporteer welke top-level
// fn-definities cross-file gebruikt worden -> auto-pub-advies. De analyse
// draait VOLLEDIG in NC (deze module, meegelinkt in de NDB-dylib); de
// ctypes-driver levert alleen bestandspaden aan en leest het rapport.
//
// Model (C-backend realiteit, nc_to_c.py internal-ref):
//   - static-marking geldt alleen fn-DEFINITIES (_module_has_pub kijkt naar
//     module.functions); top-level let wordt door de build al static gemaakt,
//     structs zijn types zonder linkage. Analyse = fn-definities.
//   - Zodra een bestand 1 pub fn heeft worden alle non-pub fns static
//     -> cross-file callers krijgen LINKER-fouten. De linker is het orakel;
//     dit rapport is de voorstel-laag.
//
// API (C-callable via ctypes):
//   pc_state_create(arena_cap, name_cap, use_cap) -> state-handle (int64, 0=fout)
//   pc_add_file(state, path)     -> file-id (>=0) of negatieve foutcode
//   pc_report(state, raport_pad) -> totaal adviezen, of negatieve foutcode
//
// Rapport (TSV), alleen regels voor bestanden met advies of bestaande pub:
//   <file>\t<ndefs>\t<npub_al>\t<advies-namen, komma-gescheiden>
//   npub_al = fn's die al pub zijn in dat bestand
// Slotregel: TOTAL\t<nfiles>\t<ndefs>\t<nadvies>\t<npub_al>
//
// Scanner (byte-level, geen regex):
//   def    = regel startend met "fn NAAM(" of "pub fn NAAM(" op kolom 0
//   gebruik= identifier gevolgd door optionele spaties en "(" (calls en
//            extern-fn declaraties vallen hieronder), keywords uitgezonderd
//   advies = def in bestand A, gebruikt in bestand B != A, nog geen pub
//   Conservatief: name( in comments/strings telt mee (kan alleen maar meer
//   pub suggereren, nooit minder -- veilige richting voor gedragbehoud).
//
// Conventies: helpers top-level (internal-ref), if-haakjes, geen append/push,
// x = x + 1, lengtes expliciet, geen mutable top-level let (state-handle).

// ========================================
// Externe runtime-primitives (ndb_fast_stubs.c)
// ========================================
extern fn ndb_file_open(path: int64, mode: int64) -> int64
extern fn ndb_file_close(handle: int64) -> int64
extern fn ndb_file_read_bytes(handle: int64, buf: int64, len: int64) -> int64
extern fn ndb_file_seek_end(handle: int64) -> int64
extern fn ndb_file_seek(handle: int64, offset: int64) -> int64
extern fn ndb_file_write_bytes(handle: int64, data: int64, len: int64) -> int64
extern fn ndb_file_flush(handle: int64) -> int64
extern fn ndb_file_rename(old_path: int64, new_path: int64) -> int64
extern fn ndb_file_delete(path: int64) -> int64
extern fn ndb_byte_get(buf: int64, idx: int64) -> int64
extern fn ndb_byte_set(buf: int64, idx: int64, val: int64) -> int64
extern fn noodle_alloc(size: int64) -> int64
extern fn noodle_free(ptr: int64)

// State-layout (int64 slots):
//  0 arena ptr        1 arena_cap      2 arena_n
//  3 names ptr        4 name_cap       5 nnames
//  6 uses ptr         7 use_cap        8 nuses
//  9 files ptr       10 file_cap      11 nfiles
// 12 hash ptr        13 hash_cap      14 vrij
// names: 6 slots per naam: off, len, def_file, already_pub, hash_chain, cross_used
// uses:  2 slots per gebruik: name_id, file_id
// files: 2 slots per bestand: name_off, name_len

// ========================================
// Kleine primitieven
// ========================================
fn pc_cstr_len(s: int64) -> int64 {
    let n: int64 = 0
    while ndb_byte_get(s, n) != 0 {
        n = n + 1
    }
    return n
}

fn pc_is_ident(c: int64) -> int64 {
    if (c >= 97) && (c <= 122) { return 1 }
    if (c >= 65) && (c <= 90) { return 1 }
    if (c >= 48) && (c <= 57) { return 1 }
    if (c == 95) { return 1 }
    return 0
}

fn pc_is_ident_start(c: int64) -> int64 {
    if (c >= 97) && (c <= 122) { return 1 }
    if (c >= 65) && (c <= 90) { return 1 }
    if (c == 95) { return 1 }
    return 0
}

// FNV-1a over buf[s..e)
fn pc_hash_range(buf: int64, s: int64, e: int64) -> int64 {
    let h: int64 = 1469598103934665603
    let i: int64 = s
    while i < e {
        h = (h ^ ndb_byte_get(buf, i)) * 1099511628211
        i = i + 1
    }
    return h
}

// range b1[s1..e1) == b2[s2..e2) ?
fn pc_range_eq(b1: int64, s1: int64, e1: int64, b2: int64, s2: int64, e2: int64) -> int64 {
    if (e1 - s1) != (e2 - s2) { return 0 }
    let i: int64 = 0
    while i < (e1 - s1) {
        if ndb_byte_get(b1, s1 + i) != ndb_byte_get(b2, s2 + i) { return 0 }
        i = i + 1
    }
    return 1
}

// keyword-lijst voor call-detectie (| gescheiden)
fn pc_is_keyword(buf: int64, s: int64, e: int64) -> int64 {
    let kw: *int8 = "if|while|for|return|fn|extern|struct|let|pub|use|elif|else|match|alloc"
    let kwp: int64 = kw as int64
    let klen: int64 = pc_cstr_len(kwp)
    let seg: int64 = 0
    let i: int64 = 0
    while i <= klen {
        let at_sep: int64 = 0
        if i < klen {
            if ndb_byte_get(kwp, i) == 124 { at_sep = 1 }
        }
        if (i == klen) || (at_sep == 1) {
            if pc_range_eq(kwp, seg, i, buf, s, e) == 1 { return 1 }
            seg = i + 1
        }
        i = i + 1
    }
    return 0
}

fn pc_skip_ws(buf: int64, p: int64, n: int64) -> int64 {
    let q: int64 = p
    while (q < n) && (ndb_byte_get(buf, q) == 32) {
        q = q + 1
    }
    return q
}

// ========================================
// State
// ========================================
pub fn pc_state_create(arena_cap: int64, name_cap: int64, use_cap: int64) -> int64 {
    let st: int64 = noodle_alloc(16 * 8)
    if st == 0 { return 0 }
    let s: *int64 = st as *int64
    s[0] = noodle_alloc(arena_cap)
    s[1] = arena_cap
    s[2] = 0
    s[3] = noodle_alloc(name_cap * 6 * 8)
    s[4] = name_cap
    s[5] = 0
    s[6] = noodle_alloc(use_cap * 2 * 8)
    s[7] = use_cap
    s[8] = 0
    s[9] = noodle_alloc(8192 * 2 * 8)
    s[10] = 8192
    s[11] = 0
    s[13] = 262144
    s[12] = noodle_alloc(262144 * 8)
    if (s[0] == 0) || (s[3] == 0) || (s[6] == 0) || (s[9] == 0) || (s[12] == 0) {
        return 0
    }
    let h: *int64 = s[12] as *int64
    let i: int64 = 0
    while i < s[13] {
        h[i] = -1
        i = i + 1
    }
    return st
}

// naam uit buf[s..e) internen; retourneert naam-id, -1 leeg, -2 tabel vol
fn pc_intern(st: int64, buf: int64, s: int64, e: int64) -> int64 {
    let sp: *int64 = st as *int64
    if e <= s { return -1 }
    let names: *int64 = sp[3] as *int64
    let hash: *int64 = sp[12] as *int64
    let arena: int64 = sp[0]
    let hmod: int64 = pc_hash_range(buf, s, e) % sp[13]
    if hmod < 0 { hmod = hmod + sp[13] }
    let id: int64 = hash[hmod]
    while id >= 0 {
        let off: int64 = names[id * 6]
        let ln: int64 = names[id * 6 + 1]
        if pc_range_eq(arena, off, off + ln, buf, s, e) == 1 { return id }
        id = names[id * 6 + 4]
    }
    let ln2: int64 = e - s
    if (sp[2] + ln2 + 1 > sp[1]) || (sp[5] + 1 > sp[4]) { return -2 }
    let off2: int64 = sp[2]
    let i: int64 = 0
    while i < ln2 {
        ndb_byte_set(arena, off2 + i, ndb_byte_get(buf, s + i))
        i = i + 1
    }
    ndb_byte_set(arena, off2 + ln2, 0)
    sp[2] = sp[2] + ln2 + 1
    let nid: int64 = sp[5]
    sp[5] = sp[5] + 1
    names[nid * 6] = off2
    names[nid * 6 + 1] = ln2
    names[nid * 6 + 2] = -1
    names[nid * 6 + 3] = 0
    names[nid * 6 + 4] = hash[hmod]
    names[nid * 6 + 5] = 0
    hash[hmod] = nid
    return nid
}

// gebruik boeken (name_id, file_id); -2 = tabel vol
fn pc_add_use(st: int64, nid: int64, fid: int64) -> int64 {
    let sp: *int64 = st as *int64
    if sp[8] + 1 > sp[7] { return -2 }
    let uses: *int64 = sp[6] as *int64
    uses[sp[8] * 2] = nid
    uses[sp[8] * 2 + 1] = fid
    sp[8] = sp[8] + 1
    return 0
}

// ========================================
// Bestandsscanner
// ========================================
pub fn pc_add_file(st: int64, path: *int8) -> int64 {
    let sp: *int64 = st as *int64
    if sp[11] >= sp[10] { return -11 }
    let f: int64 = ndb_file_open(path as int64, 1)
    if f <= 0 { return -12 }
    let n: int64 = ndb_file_seek_end(f)
    if n <= 0 {
        ndb_file_close(f)
        return -13
    }
    ndb_file_seek(f, 0)
    let buf: int64 = noodle_alloc(n + 8)
    let got: int64 = ndb_file_read_bytes(f, buf, n)
    ndb_file_close(f)
    if got != n {
        noodle_free(buf)
        return -14
    }
    let fid: int64 = sp[11]
    let pid: int64 = pc_intern(st, path as int64, 0, pc_cstr_len(path as int64))
    if pid < 0 {
        noodle_free(buf)
        return -15
    }
    let files: *int64 = sp[9] as *int64
    let names: *int64 = sp[3] as *int64
    files[fid * 2] = names[pid * 6]
    files[fid * 2 + 1] = names[pid * 6 + 1]
    sp[11] = sp[11] + 1
    let rc: int64 = pc_scan(st, buf, n, fid)
    noodle_free(buf)
    if rc != 0 { return (0 - 100) - rc }
    return fid
}

// scan buf[0..n) voor bestand fid
fn pc_scan(st: int64, buf: int64, n: int64, fid: int64) -> int64 {
    let p: int64 = 0
    let line_start: int64 = 0
    while p < n {
        let c: int64 = ndb_byte_get(buf, p)
        if c == 10 {
            line_start = p + 1
            p = p + 1
        } else {
            if pc_is_ident_start(c) == 1 {
                let s: int64 = p
                while (p < n) && (pc_is_ident(ndb_byte_get(buf, p)) == 1) {
                    p = p + 1
                }
                // gebruik: ident + [ \t]* + '(' en geen keyword
                let q: int64 = p
                while (q < n) && ((ndb_byte_get(buf, q) == 32) || (ndb_byte_get(buf, q) == 9)) {
                    q = q + 1
                }
                if (q < n) && (ndb_byte_get(buf, q) == 40) {
                    if pc_is_keyword(buf, s, p) == 0 {
                        let nid: int64 = pc_intern(st, buf, s, p)
                        if nid == -2 { return 2 }
                        if pc_add_use(st, nid, fid) == -2 { return 3 }
                    }
                }
                // definitie: alleen op kolom 0
                if s == line_start {
                    let rc2: int64 = pc_try_def(st, buf, s, p, n, fid)
                    if rc2 == 2 { return 2 }
                }
            } else {
                p = p + 1
            }
        }
    }
    return 0
}

// kolom-0 ident [s..e): fn-def of pub fn-def registreren; 2 = tabel vol
fn pc_try_def(st: int64, buf: int64, s: int64, e: int64, n: int64, fid: int64) -> int64 {
    let ln: int64 = e - s
    if ln == 2 {
        if (ndb_byte_get(buf, s) == 102) && (ndb_byte_get(buf, s + 1) == 110) {
            return pc_def_after_kw(st, buf, e, n, fid, 0)
        }
        return 0
    }
    if ln == 3 {
        if (ndb_byte_get(buf, s) == 112) && (ndb_byte_get(buf, s + 1) == 117) && (ndb_byte_get(buf, s + 2) == 98) {
            let q: int64 = pc_skip_ws(buf, e, n)
            if (q + 1 < n) && (ndb_byte_get(buf, q) == 102) && (ndb_byte_get(buf, q + 1) == 110) {
                return pc_def_after_kw(st, buf, q + 2, n, fid, 1)
            }
        }
        return 0
    }
    return 0
}

// na "fn": ws, naam, ws, '(' -> definitie in fid
fn pc_def_after_kw(st: int64, buf: int64, after: int64, n: int64, fid: int64, already_pub: int64) -> int64 {
    let q: int64 = pc_skip_ws(buf, after, n)
    if (q >= n) || (pc_is_ident_start(ndb_byte_get(buf, q)) == 0) { return 0 }
    let s: int64 = q
    while (q < n) && (pc_is_ident(ndb_byte_get(buf, q)) == 1) {
        q = q + 1
    }
    let r: int64 = q
    while (r < n) && (ndb_byte_get(buf, r) == 32) {
        r = r + 1
    }
    if (r >= n) || (ndb_byte_get(buf, r) != 40) { return 0 }
    let nid: int64 = pc_intern(st, buf, s, q)
    if nid == -2 { return 2 }
    let sp: *int64 = st as *int64
    let names: *int64 = sp[3] as *int64
    if names[nid * 6 + 2] == -1 {
        names[nid * 6 + 2] = fid
        // pub-vlag hoort bij de geattribueerde (eerste) definitie
        if already_pub == 1 {
            names[nid * 6 + 3] = 1
        }
    }
    return 1
}

// ========================================
// Rapport
// ========================================
pub fn pc_report(st: int64, path: *int8) -> int64 {
    let sp: *int64 = st as *int64
    if sp[11] == 0 { return -20 }
    let names: *int64 = sp[3] as *int64
    let uses: *int64 = sp[6] as *int64
    let files: *int64 = sp[9] as *int64
    let arena: int64 = sp[0]
    // pass 1: cross_used vlag zetten (gebruik in ander bestand dan def-bestand)
    let i: int64 = 0
    while i < sp[8] {
        let u: int64 = uses[i * 2]
        let uf: int64 = uses[i * 2 + 1]
        if u >= 0 {
            let d: int64 = names[u * 6 + 2]
            if (d >= 0) && (uf != d) {
                names[u * 6 + 5] = 1
            }
        }
        i = i + 1
    }
    // pass 2: per bestand advies-regel
    let f2: int64 = ndb_file_open(path as int64, 2)
    if f2 <= 0 { return -21 }
    let out_cap: int64 = 8388608
    let out: int64 = noodle_alloc(out_cap)
    if out == 0 { return -22 }
    let opos: int64 = 0
    let total_adv: int64 = 0
    let total_pub: int64 = 0
    let total_defs: int64 = 0
    let fid: int64 = 0
    let stop: int64 = 0
    while (fid < sp[11]) && (stop == 0) {
        if opos + 16384 > out_cap {
            stop = 1
        } else {
            let adv_start: int64 = opos
            let nadv: int64 = 0
            let npub: int64 = 0
            let ndefs: int64 = 0
            let nid: int64 = 0
            while nid < sp[5] {
                if names[nid * 6 + 2] == fid {
                    ndefs = ndefs + 1
                    let alpub: int64 = names[nid * 6 + 3]
                    if alpub == 1 { npub = npub + 1 }
                    if (names[nid * 6 + 5] == 1) && (alpub == 0) {
                        if nadv > 0 {
                            ndb_byte_set(out, opos, 44)
                            opos = opos + 1
                        }
                        let off: int64 = names[nid * 6]
                        let lnn: int64 = names[nid * 6 + 1]
                        let k: int64 = 0
                        while k < lnn {
                            ndb_byte_set(out, opos, ndb_byte_get(arena, off + k))
                            opos = opos + 1
                            k = k + 1
                        }
                        nadv = nadv + 1
                    }
                }
                nid = nid + 1
            }
            if nadv + npub > 0 {
                let blen: int64 = opos - adv_start
                if adv_start + blen + 4096 > out_cap {
                    stop = 1
                } else {
                    let tmp: int64 = noodle_alloc(blen + 8)
                    let k2: int64 = 0
                    while k2 < blen {
                        ndb_byte_set(tmp, k2, ndb_byte_get(out, adv_start + k2))
                        k2 = k2 + 1
                    }
                    opos = adv_start
                    opos = pc_emit_range(out, opos, arena, files[fid * 2], files[fid * 2 + 1])
                    opos = pc_emit_byte(out, opos, 9)
                    opos = pc_emit_i64(out, opos, ndefs)
                    opos = pc_emit_byte(out, opos, 9)
                    opos = pc_emit_i64(out, opos, npub)
                    opos = pc_emit_byte(out, opos, 9)
                    let k3: int64 = 0
                    while k3 < blen {
                        ndb_byte_set(out, opos, ndb_byte_get(tmp, k3))
                        opos = opos + 1
                        k3 = k3 + 1
                    }
                    opos = pc_emit_byte(out, opos, 10)
                    noodle_free(tmp)
                }
            }
            total_adv = total_adv + nadv
            total_pub = total_pub + npub
            total_defs = total_defs + ndefs
        }
        fid = fid + 1
    }
    opos = pc_emit_lit5(out, opos, 84, 79, 84, 65, 76)
    opos = pc_emit_byte(out, opos, 9)
    opos = pc_emit_i64(out, opos, sp[11])
    opos = pc_emit_byte(out, opos, 9)
    opos = pc_emit_i64(out, opos, total_defs)
    opos = pc_emit_byte(out, opos, 9)
    opos = pc_emit_i64(out, opos, total_adv)
    opos = pc_emit_byte(out, opos, 9)
    opos = pc_emit_i64(out, opos, total_pub)
    opos = pc_emit_byte(out, opos, 10)
    ndb_file_write_bytes(f2, out, opos)
    ndb_file_flush(f2)
    ndb_file_close(f2)
    noodle_free(out)
    if stop == 1 { return -30 }
    return total_adv
}

// ========================================
// Apply (internal-ref stap 2 vervolg): herschrijf de gescande bestanden
// ========================================
// pc_apply(st, dry) -> totaal toegevoegde "pub "-prefixen, of negatieve fout.
// Voor ELK bestand in de state: elke kolom-0 "fn NAAM("-def waarvan de naam
// cross-file gebruikt wordt (en nog niet pub) krijgt "pub " voor de "fn".
// dry=1: alleen tellen, niets wegschrijven.
// Wegroute per bestand: <pad>.pcnew schrijven -> origineel -> .pcbak ->
// .pcnew -> origineel -> .pcbak verwijderen (ndb_file_rename is atomisch).
// Idempotent: na apply zijn de advies-namen in de state gemarkeerd al-pub.

// pad-byte kopiëren + suffix + NUL; retourneert lengte zonder NUL
fn pc_path_suffix(out: int64, arena: int64, off: int64, ln: int64, s0: int64, s1: int64, s2: int64, s3: int64, s4: int64, s5: int64) -> int64 {
    let i: int64 = 0
    while i < ln {
        ndb_byte_set(out, i, ndb_byte_get(arena, off + i))
        i = i + 1
    }
    ndb_byte_set(out, ln, s0)
    ndb_byte_set(out, ln + 1, s1)
    ndb_byte_set(out, ln + 2, s2)
    ndb_byte_set(out, ln + 3, s3)
    ndb_byte_set(out, ln + 4, s4)
    ndb_byte_set(out, ln + 5, s5)
    ndb_byte_set(out, ln + 6, 0)
    return ln + 6
}

// lookup: def na "fn" op kolom 0 in fid, cross-used, nog niet pub -> nid (en
// markeer al-pub in de state); anders -1. Mutatie alleen bij hit.
fn pc_def_lookup(st: int64, buf: int64, after: int64, n: int64, fid: int64, dry: int64) -> int64 {
    let q: int64 = pc_skip_ws(buf, after, n)
    if (q >= n) || (pc_is_ident_start(ndb_byte_get(buf, q)) == 0) { return -1 }
    let s: int64 = q
    while (q < n) && (pc_is_ident(ndb_byte_get(buf, q)) == 1) {
        q = q + 1
    }
    let r: int64 = q
    while (r < n) && (ndb_byte_get(buf, r) == 32) {
        r = r + 1
    }
    if (r >= n) || (ndb_byte_get(buf, r) != 40) { return -1 }
    let nid: int64 = pc_intern(st, buf, s, q)
    if nid < 0 { return -1 }
    let sp: *int64 = st as *int64
    let names: *int64 = sp[3] as *int64
    if names[nid * 6 + 2] != fid { return -1 }
    if names[nid * 6 + 3] == 1 { return -1 }
    if names[nid * 6 + 5] != 1 { return -1 }
    // internal-ref: markeren ook in dry-mode — overloads (dezelfde naam meerdere
    // keren op kolom-0, bv. push x5 in turboquant.nc) moeten 1x tellen, niet
    // per def. dry is forward-only: betekent "wat doet apply op deze state".
    names[nid * 6 + 3] = 1
    return nid
}

fn pc_rewrite_file(st: int64, fid: int64, dry: int64) -> int64 {
    let sp: *int64 = st as *int64
    let files: *int64 = sp[9] as *int64
    let arena: int64 = sp[0]
    let off: int64 = files[fid * 2]
    let ln: int64 = files[fid * 2 + 1]
    let pbuf: int64 = noodle_alloc(ln + 8)
    let plen: int64 = pc_path_suffix(pbuf, arena, off, ln, 0, 0, 0, 0, 0, 0)
    // NUL direct na het pad zetten (suffix-lengte 0 -> alleen pad+NUL)
    let f: int64 = ndb_file_open(pbuf, 1)
    if f <= 0 { noodle_free(pbuf); return -40 }
    let n: int64 = ndb_file_seek_end(f)
    if n <= 0 {
        ndb_file_close(f)
        noodle_free(pbuf)
        return -41
    }
    ndb_file_seek(f, 0)
    let buf: int64 = noodle_alloc(n + 16)
    if ndb_file_read_bytes(f, buf, n) != n {
        ndb_file_close(f)
        noodle_free(buf)
        noodle_free(pbuf)
        return -42
    }
    ndb_file_close(f)
    let out: int64 = noodle_alloc(n + 65536)
    let opos: int64 = 0
    let p: int64 = 0
    let line_start: int64 = 0
    let added: int64 = 0
    while p < n {
        let c: int64 = ndb_byte_get(buf, p)
        if c == 10 {
            ndb_byte_set(out, opos, c)
            opos = opos + 1
            line_start = p + 1
            p = p + 1
        } else {
            if pc_is_ident_start(c) == 1 {
                let s: int64 = p
                while (p < n) && (pc_is_ident(ndb_byte_get(buf, p)) == 1) {
                    p = p + 1
                }
                if s == line_start {
                    let is_fn: int64 = 0
                    if (s + 2 == p) && (ndb_byte_get(buf, s) == 102) && (ndb_byte_get(buf, s + 1) == 110) {
                        is_fn = 1
                    }
                    if is_fn == 1 {
                        if pc_def_lookup(st, buf, p, n, fid, dry) >= 0 {
                            ndb_byte_set(out, opos, 112)
                            ndb_byte_set(out, opos + 1, 117)
                            ndb_byte_set(out, opos + 2, 98)
                            ndb_byte_set(out, opos + 3, 32)
                            opos = opos + 4
                            added = added + 1
                        }
                        ndb_byte_set(out, opos, 102)
                        ndb_byte_set(out, opos + 1, 110)
                        opos = opos + 2
                    } else {
                        opos = pc_emit_range(out, opos, buf, s, p - s)
                    }
                } else {
                    opos = pc_emit_range(out, opos, buf, s, p - s)
                }
            } else {
                ndb_byte_set(out, opos, c)
                opos = opos + 1
                p = p + 1
            }
        }
    }
    if dry == 1 {
        noodle_free(buf)
        noodle_free(out)
        noodle_free(pbuf)
        return added
    }
    let nbuf: int64 = noodle_alloc(plen + 16)
    pc_path_suffix(nbuf, arena, off, ln, 46, 112, 99, 110, 101, 119)
    let bbuf: int64 = noodle_alloc(plen + 16)
    pc_path_suffix(bbuf, arena, off, ln, 46, 112, 99, 98, 97, 107)
    let fo: int64 = ndb_file_open(nbuf, 2)
    if fo <= 0 {
        noodle_free(buf)
        noodle_free(out)
        noodle_free(pbuf)
        noodle_free(nbuf)
        noodle_free(bbuf)
        return -43
    }
    if ndb_file_write_bytes(fo, out, opos) < 0 {
        ndb_file_close(fo)
        noodle_free(buf)
        noodle_free(out)
        noodle_free(pbuf)
        noodle_free(nbuf)
        noodle_free(bbuf)
        return -44
    }
    ndb_file_flush(fo)
    ndb_file_close(fo)
    ndb_file_rename(pbuf, bbuf)
    ndb_file_rename(nbuf, pbuf)
    ndb_file_delete(bbuf)
    noodle_free(buf)
    noodle_free(out)
    noodle_free(pbuf)
    noodle_free(nbuf)
    noodle_free(bbuf)
    return added
}

pub fn pc_apply(st: int64, dry: int64) -> int64 {
    let sp: *int64 = st as *int64
    if sp[11] == 0 { return -20 }
    let names: *int64 = sp[3] as *int64
    let uses: *int64 = sp[6] as *int64
    // cross_used-pass (identiek aan pc_report pass 1)
    let i: int64 = 0
    while i < sp[8] {
        let u: int64 = uses[i * 2]
        let uf: int64 = uses[i * 2 + 1]
        if u >= 0 {
            let d: int64 = names[u * 6 + 2]
            if (d >= 0) && (uf != d) {
                names[u * 6 + 5] = 1
            }
        }
        i = i + 1
    }
    let total: int64 = 0
    let fid: int64 = 0
    while fid < sp[11] {
        let r: int64 = pc_rewrite_file(st, fid, dry)
        if r < 0 { return r }
        total = total + r
        fid = fid + 1
    }
    return total
}

// ========================================
// Emit-hulpjes
// ========================================
fn pc_emit_range(out: int64, opos: int64, src: int64, s: int64, ln: int64) -> int64 {
    let i: int64 = 0
    while i < ln {
        ndb_byte_set(out, opos + i, ndb_byte_get(src, s + i))
        i = i + 1
    }
    return opos + ln
}

fn pc_emit_byte(out: int64, opos: int64, b: int64) -> int64 {
    ndb_byte_set(out, opos, b)
    return opos + 1
}

fn pc_emit_lit5(out: int64, opos: int64, b0: int64, b1: int64, b2: int64, b3: int64, b4: int64) -> int64 {
    ndb_byte_set(out, opos, b0)
    ndb_byte_set(out, opos + 1, b1)
    ndb_byte_set(out, opos + 2, b2)
    ndb_byte_set(out, opos + 3, b3)
    ndb_byte_set(out, opos + 4, b4)
    return opos + 5
}

fn pc_emit_i64(out: int64, opos: int64, v: int64) -> int64 {
    let tmp: int64 = noodle_alloc(24)
    let n: int64 = 0
    if v == 0 {
        ndb_byte_set(tmp, 0, 48)
        n = 1
    } else {
        let val: int64 = v
        while val > 0 {
            ndb_byte_set(tmp, n, 48 + (val % 10))
            n = n + 1
            val = val / 10
        }
    }
    let i: int64 = n - 1
    while i >= 0 {
        ndb_byte_set(out, opos + (n - 1 - i), ndb_byte_get(tmp, i))
        i = i - 1
    }
    noodle_free(tmp)
    return opos + n
}
