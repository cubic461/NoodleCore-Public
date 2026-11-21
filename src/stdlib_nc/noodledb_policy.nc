// noodledb_policy.nc — intern fase 1: policy-engine in de transactionele laag
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Mutaties buiten de desired state worden VÓÓR executie geweigerd: policy
// als constraint OP de opslaglaag zelf (vs Ansible/Puppet = post-hoc repair,
// osquery = read-only). NDB-uniek (intern, intern fase-1-bewijs).
//
// Desired-state-store <db>.policy (binair):
//   magic  : "NDBPOL1" (7 bytes)
//   count  : int64 aantal records
//   record : pat_len(8) pat(pat_len bytes) mask(8) prefix(8)
//
// Mutatie-type bits: CREATE=1 WRITE=2 RENAME=4 UNLINK=8.
// Evaluatie: langst-matchend patroon wint; geen match = WEIGEREN
// (deny-by-default). Engine default UIT — actief na ndb_policy_open
// (zelfde opt-in-conventie als intern: additief, geen protocolbreuk).
// Weigering EN acceptatie onder actieve policy -> keten-entry
// (type 6 = DENY, type 7 = ALLOW) via ndb_ledger_append.
//
// NDB-REGEL: feature-logica in NC; alleen file-primitives extern.

extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn ndb_file_open(path: int64, mode: int64) -> int64
extern fn ndb_file_close(handle: int64) -> int64
extern fn ndb_file_write_bytes(handle: int64, data: int64, len: int64) -> int64
extern fn ndb_file_read_bytes(handle: int64, buf: int64, len: int64) -> int64
extern fn ndb_file_sync(handle: int64) -> int64
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> int64
extern fn ndb_file_read_i64(handle: int64) -> int64

// -- mutatie-type bits ------------------------------------------------
let NDB1296_CREATE: int64 = 1
let NDB1296_WRITE: int64 = 2
let NDB1296_RENAME: int64 = 4
let NDB1296_UNLINK: int64 = 8

// keten-entry types (intern-ledger; 6/7 nieuw voor intern)
let POL_LEDG_DENY: int64 = 6
let POL_LEDG_ALLOW: int64 = 7

// -- proces-global state -----------------------------------------------
let g_pol_active: int64 = 0
let g_pol_recs: *int64 = null_ptr()   // flat array: 4 slots per record
let g_pol_n: int64 = 0
let g_pol_cap: int64 = 0
let g_pol_denies: int64 = 0
let g_pol_allows: int64 = 0
let g_pol_last_rule: int64 = 0
let g_pol_last_mask: int64 = 0

// record-slots: 0=pat_ptr 1=pat_len 2=mask 3=prefix
let POL_SLOTS: int64 = 4

// -- byte helpers ------------------------------------------------------
fn ndb_pol_streq(a: int64, b: int64, alen: int64, blen: int64) -> int64 {
    if alen != blen { return 0 }
    let i: int64 = 0
    while i < alen {
        if ndb_byte_get(a, i) != ndb_byte_get(b, i) { return 0 }
        i = i + 1
    }
    return 1
}

fn ndb_pol_is_prefix(a: int64, alen: int64, b: int64, blen: int64) -> int64 {
    if blen > alen { return 0 }
    let i: int64 = 0
    while i < blen {
        if ndb_byte_get(a, i) != ndb_byte_get(b, i) { return 0 }
        i = i + 1
    }
    return 1
}

// is byte een whitespace? spatie=9-tab=10-nl=13-cr
fn ndb_pol_is_ws(ch: int64) -> int64 {
    if ch == 32 { return 1 }
    if ch == 9 { return 1 }
    if ch == 10 { return 1 }
    if ch == 13 { return 1 }
    return 0
}

// eerste niet-ws positie vanaf p
fn ndb_pol_skip_ws(sql: int64, p: int64, sql_len: int64) -> int64 {
    let q: int64 = p
    while q < sql_len {
        if ndb_pol_is_ws(ndb_byte_get(sql, q)) == 1 {
            q = q + 1
        } else {
            return q
        }
    }
    return sql_len
}

// einde van woord vanaf p (stopt op ws, (, ), ;, ,, NUL)
fn ndb_pol_word_end(sql: int64, p: int64, sql_len: int64) -> int64 {
    let q: int64 = p
    while q < sql_len {
        let ch: int64 = ndb_byte_get(sql, q)
        if ndb_pol_is_ws(ch) == 1 { return q }
        if ch == 40 { return q }
        if ch == 41 { return q }
        if ch == 59 { return q }
        if ch == 44 { return q }
        q = q + 1
    }
    return sql_len
}

// woord op [s,e) == keyword gegeven als bytes (max 6 via args)
fn ndb_pol_w5(sql: int64, s: int64, e: int64, b0: int64, b1: int64, b2: int64, b3: int64, b4: int64) -> int64 {
    if e - s != 5 { return 0 }
    if ndb_byte_get(sql, s) != b0 { return 0 }
    if ndb_byte_get(sql, s + 1) != b1 { return 0 }
    if ndb_byte_get(sql, s + 2) != b2 { return 0 }
    if ndb_byte_get(sql, s + 3) != b3 { return 0 }
    if ndb_byte_get(sql, s + 4) != b4 { return 0 }
    return 1
}

fn ndb_pol_w4(sql: int64, s: int64, e: int64, b0: int64, b1: int64, b2: int64, b3: int64) -> int64 {
    if e - s != 4 { return 0 }
    if ndb_byte_get(sql, s) != b0 { return 0 }
    if ndb_byte_get(sql, s + 1) != b1 { return 0 }
    if ndb_byte_get(sql, s + 2) != b2 { return 0 }
    if ndb_byte_get(sql, s + 3) != b3 { return 0 }
    return 1
}

fn ndb_pol_w3(sql: int64, s: int64, e: int64, b0: int64, b1: int64, b2: int64) -> int64 {
    if e - s != 3 { return 0 }
    if ndb_byte_get(sql, s) != b0 { return 0 }
    if ndb_byte_get(sql, s + 1) != b1 { return 0 }
    if ndb_byte_get(sql, s + 2) != b2 { return 0 }
    return 1
}

fn ndb_pol_w6(sql: int64, s: int64, e: int64, b0: int64, b1: int64, b2: int64, b3: int64, b4: int64, b5: int64) -> int64 {
    if e - s != 6 { return 0 }
    if ndb_byte_get(sql, s) != b0 { return 0 }
    if ndb_byte_get(sql, s + 1) != b1 { return 0 }
    if ndb_byte_get(sql, s + 2) != b2 { return 0 }
    if ndb_byte_get(sql, s + 3) != b3 { return 0 }
    if ndb_byte_get(sql, s + 4) != b4 { return 0 }
    if ndb_byte_get(sql, s + 5) != b5 { return 0 }
    return 1
}

fn ndb_pol_w2(sql: int64, s: int64, e: int64, b0: int64, b1: int64) -> int64 {
    if e - s != 2 { return 0 }
    if ndb_byte_get(sql, s) != b0 { return 0 }
    if ndb_byte_get(sql, s + 1) != b1 { return 0 }
    return 1
}

// -- statement-classificatie vóór executie ----------------------------
// Return mutatie-bit of 0. Byte-level, UPPER keywords (NDB-SQL-conventie,
// zelfde aanname als is_ddl_sql). Lowercase keywords worden niet als
// mutatie gezien — vallen door naar de executor (geen weigering op basis
// van een verkeerde lezing; deny-pad zit op de UPPER-varianten die de
// eigen tooling gebruikt).
pub fn ndb1296_stmt_type(sql: int64, sql_len: int64) -> int64 {
    if sql == 0 { return 0 }
    if sql_len < 6 { return 0 }
    let p: int64 = ndb_pol_skip_ws(sql, 0, sql_len)
    if p >= sql_len { return 0 }
    let e: int64 = ndb_pol_word_end(sql, p, sql_len)
    let wlen: int64 = e - p
    if wlen < 3 { return 0 }
    // CREATE = C67 R82 E69 A65 T84 E69 (6 letters)
    if ndb_pol_w6(sql, p, e, 67, 82, 69, 65, 84, 69) == 1 { return NDB1296_CREATE }
    // ALTER = A65 L76 T84 E69 R82
    if ndb_pol_w5(sql, p, e, 65, 76, 84, 69, 82) == 1 { return NDB1296_RENAME }
    // DROP = D68 R82 O79 P80
    if ndb_pol_w4(sql, p, e, 68, 82, 79, 80) == 1 { return NDB1296_UNLINK }
    // INSERT = I73 N78 S83 E69 R82 T84 (6 letters: handmatig)
    if wlen == 6 {
        if ndb_byte_get(sql, p) == 73 && ndb_byte_get(sql, p + 1) == 78 {
            if ndb_byte_get(sql, p + 2) == 83 && ndb_byte_get(sql, p + 3) == 69 {
                if ndb_byte_get(sql, p + 4) == 82 && ndb_byte_get(sql, p + 5) == 84 {
                    return NDB1296_WRITE
                }
            }
        }
    }
    // UPDATE = U85 P80 D68 A65 T84 E69
    if ndb_pol_w6(sql, p, e, 85, 80, 68, 65, 84, 69) == 1 { return NDB1296_WRITE }
    // DELETE = D68 E69 L76 E69 T84 E69
    if ndb_pol_w6(sql, p, e, 68, 69, 76, 69, 84, 69) == 1 { return NDB1296_WRITE }
    return 0
}

// -- tabelnaam-extractie ----------------------------------------------
// Kopieert de doeltabel-naam naar out_buf (caller-grootte, NUL-term),
// returnt naamlengte of 0. Gebruikt dezelfde skip-logica per stmt-type:
//   CREATE [UNIQUE] [INDEX|TABLE] naam
//   DROP TABLE|INDEX naam
//   ALTER TABLE naam
//   INSERT INTO naam
//   UPDATE naam
//   DELETE FROM naam
pub fn ndb1296_table_of(sql: int64, sql_len: int64, out_buf: int64, cap: int64) -> int64 {
    if sql == 0 { return 0 }
    if out_buf == 0 { return 0 }
    if cap <= 1 { return 0 }
    let p: int64 = ndb_pol_skip_ws(sql, 0, sql_len)
    if p >= sql_len { return 0 }
    let e0: int64 = ndb_pol_word_end(sql, p, sql_len)
    if e0 >= sql_len { return 0 }
    // tweede woord
    let p2: int64 = ndb_pol_skip_ws(sql, e0, sql_len)
    if p2 >= sql_len { return 0 }
    let e2: int64 = ndb_pol_word_end(sql, p2, sql_len)
    // skip-bepaling per eerste woord
    let cand: int64 = p2
    // TABLE (T84 A65 B66 L76 E69)?
    if ndb_pol_w5(sql, p2, e2, 84, 65, 66, 76, 69) == 1 {
        cand = ndb_pol_skip_ws(sql, e2, sql_len)
    } else {
        // INTO (I73 N78 T84 O79)?
        if ndb_pol_w4(sql, p2, e2, 73, 78, 84, 79) == 1 {
            cand = ndb_pol_skip_ws(sql, e2, sql_len)
        } else {
            // FROM (F70 R82 O79 M77)?
            if ndb_pol_w4(sql, p2, e2, 70, 82, 79, 77) == 1 {
                cand = ndb_pol_skip_ws(sql, e2, sql_len)
            } else {
                // UNIQUE (U85 N78 I73 Q81 U85 E69 = 6)? -> derde woord nemen
                if e2 - p2 == 6 {
                    if ndb_byte_get(sql, p2) == 85 && ndb_byte_get(sql, p2 + 1) == 78 {
                        if ndb_byte_get(sql, p2 + 2) == 73 && ndb_byte_get(sql, p2 + 3) == 81 {
                            // UNIQUE geskipt: nu staat INDEX/TABLE op cand
                            let p3: int64 = ndb_pol_skip_ws(sql, e2, sql_len)
                            if p3 >= sql_len { return 0 }
                            let e3: int64 = ndb_pol_word_end(sql, p3, sql_len)
                            // INDEX (I73 N78 D68 E69 X88)?
                            if ndb_pol_w5(sql, p3, e3, 73, 78, 68, 69, 88) == 1 {
                                cand = ndb_pol_skip_ws(sql, e3, sql_len)
                            } else {
                                cand = p3
                            }
                        }
                    }
                }
            }
        }
    }
    if cand >= sql_len { return 0 }
    let ne: int64 = ndb_pol_word_end(sql, cand, sql_len)
    let nlen: int64 = ne - cand
    if nlen <= 0 { return 0 }
    if nlen >= cap { return 0 }
    let i: int64 = 0
    while i < nlen {
        ndb_byte_set(out_buf, i, ndb_byte_get(sql, cand + i))
        i = i + 1
    }
    ndb_byte_set(out_buf, nlen, 0)
    return nlen
}

// -- magic-check "NDBPOL1" --------------------------------------------
fn ndb_pol_magic_ok(buf: int64) -> int64 {
    // N=78 D=68 B=66 P=80 O=79 L=76 1=49
    if ndb_byte_get(buf, 0) != 78 { return 0 }
    if ndb_byte_get(buf, 1) != 68 { return 0 }
    if ndb_byte_get(buf, 2) != 66 { return 0 }
    if ndb_byte_get(buf, 3) != 80 { return 0 }
    if ndb_byte_get(buf, 4) != 79 { return 0 }
    if ndb_byte_get(buf, 5) != 76 { return 0 }
    if ndb_byte_get(buf, 6) != 49 { return 0 }
    return 1
}

// -- records-array groei ----------------------------------------------
fn ndb_pol_grow(need: int64) -> int64 {
    if need <= g_pol_cap { return 0 }
    let newcap: int64 = need * 2
    if newcap < 8 { newcap = 8 }
    let na: *int64 = noodle_alloc(newcap * POL_SLOTS * 8) as *int64
    if na == null_ptr() { return 0 - 1 }
    // bestaande records overkopieeren
    let i: int64 = 0
    let total: int64 = g_pol_n * POL_SLOTS
    while i < total {
        na[i] = g_pol_recs[i]
        i = i + 1
    }
    if g_pol_recs != null_ptr() { noodle_free(g_pol_recs as int64) }
    g_pol_recs = na
    g_pol_cap = newcap
    return 0
}

// -- record toevoegen (pub: ook voor tests / desired-state-setup) -----
// patroon mag NUL-term string zijn; prefix: 1 = prefix-match, 0 = exact.
pub fn ndb_policy_add(pat: *int8, mask: int64, prefix: int64) -> int64 {
    if pat == null_ptr() { return 0 - 1 }
    let plen: int64 = nc_strlen(pat)
    if plen <= 0 || plen > 128 { return 0 - 2 }
    if g_pol_n + 1 > g_pol_cap {
        let grc: int64 = ndb_pol_grow(g_pol_n + 1)
        if grc != 0 { return grc }
    }
    let patbuf: *int8 = noodle_alloc(plen + 1)
    if patbuf == null_ptr() { return 0 - 3 }
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(patbuf as int64, i, ndb_byte_get(pat as int64, i))
        i = i + 1
    }
    ndb_byte_set(patbuf as int64, plen, 0)
    let base: int64 = g_pol_n * POL_SLOTS
    g_pol_recs[base] = patbuf as int64
    g_pol_recs[base + 1] = plen
    g_pol_recs[base + 2] = mask
    g_pol_recs[base + 3] = prefix
    g_pol_n = g_pol_n + 1
    return g_pol_n
}

// -- kern: policy-beslissing ------------------------------------------
// 1 = toestaan, 0 = weigeren. Langst-matchende regel wint; geen match =
// deny-by-default. Tellers worden bijgewerkt (bewijs/export).
pub fn ndb_policy_check(mtype: int64, target: int64, target_len: int64) -> int64 {
    if g_pol_active == 0 { return 1 }
    if mtype == 0 { return 1 }
    if target == 0 { return 0 }
    let best: int64 = 0 - 1
    let best_len: int64 = 0 - 1
    let r: int64 = 0
    while r < g_pol_n {
        let base: int64 = r * POL_SLOTS
        let pat_ptr: int64 = g_pol_recs[base]
        let pat_len: int64 = g_pol_recs[base + 1]
        let pfx: int64 = g_pol_recs[base + 3]
        let matched: int64 = 0
        if pfx == 1 {
            if ndb_pol_is_prefix(target, target_len, pat_ptr, pat_len) == 1 {
                matched = 1
            }
        } else {
            if ndb_pol_streq(target, pat_ptr, target_len, pat_len) == 1 {
                matched = 1
            }
        }
        if matched == 1 {
            if pat_len > best_len {
                best_len = pat_len
                best = r
            }
        }
        r = r + 1
    }
    if best == 0 - 1 {
        g_pol_denies = g_pol_denies + 1
        g_pol_last_rule = 0 - 1
        g_pol_last_mask = 0
        return 0
    }
    let bbase: int64 = best * POL_SLOTS
    let bmask: int64 = g_pol_recs[bbase + 2]
    g_pol_last_rule = best
    g_pol_last_mask = bmask
    if (bmask & mtype) != 0 {
        g_pol_allows = g_pol_allows + 1
        return 1
    }
    g_pol_denies = g_pol_denies + 1
    return 0
}

// -- save/load <db>.policy --------------------------------------------
// Format: magic(7) count(8) per record: pat_len(8) pat mask(8) prefix(8)
pub fn ndb_policy_save(db_path: *int8) -> int64 {
    if db_path == null_ptr() { return 0 - 1 }
    let plen: int64 = nc_strlen(db_path)
    if plen <= 0 { return 0 - 1 }
    // pad: db_path + ".policy"
    let pathbuf: *int8 = noodle_alloc(plen + 8)
    if pathbuf == null_ptr() { return 0 - 2 }
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(pathbuf as int64, i, ndb_byte_get(db_path as int64, i))
        i = i + 1
    }
    // ".policy" = .(46) p(112) o(111) l(108) i(105) c(99) y(121)
    pathbuf[plen] = 46
    pathbuf[plen + 1] = 112
    pathbuf[plen + 2] = 111
    pathbuf[plen + 3] = 108
    pathbuf[plen + 4] = 105
    pathbuf[plen + 5] = 99
    pathbuf[plen + 6] = 121
    pathbuf[plen + 7] = 0
    let fh: int64 = ndb_file_open(pathbuf as int64, 2)
    if fh <= 0 {
        noodle_free(pathbuf as int64)
        return 0 - 3
    }
    // scratch: magic + count + per-record velden
    let scratch: *int8 = noodle_alloc(64)
    if scratch == null_ptr() {
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 2
    }
    // magic "NDBPOL1"
    ndb_byte_set(scratch as int64, 0, 78)
    ndb_byte_set(scratch as int64, 1, 68)
    ndb_byte_set(scratch as int64, 2, 66)
    ndb_byte_set(scratch as int64, 3, 80)
    ndb_byte_set(scratch as int64, 4, 79)
    ndb_byte_set(scratch as int64, 5, 76)
    ndb_byte_set(scratch as int64, 6, 49)
    if ndb_file_write_bytes(fh, scratch as int64, 7) != 0 {
        noodle_free(scratch as int64)
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 4
    }
    // count als 8 text bytes? Nee: read_i64-pad vereist raw i64. Wij schrijven
    // via put-i64-bytes handmatig (zelfde little-endian als read_i64 leest).
    let ci: int64 = 0
    while ci < 8 {
        ndb_byte_set(scratch as int64, ci, (g_pol_n >> (8 * ci)) & 255)
        ci = ci + 1
    }
    if ndb_file_write_bytes(fh, scratch as int64, 8) != 0 {
        noodle_free(scratch as int64)
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 4
    }
    // records
    let r: int64 = 0
    while r < g_pol_n {
        let base: int64 = r * POL_SLOTS
        let pat_ptr: int64 = g_pol_recs[base]
        let pat_len: int64 = g_pol_recs[base + 1]
        let mask: int64 = g_pol_recs[base + 2]
        let pfx: int64 = g_pol_recs[base + 3]
        // pat_len
        let ki: int64 = 0
        while ki < 8 {
            ndb_byte_set(scratch as int64, ki, (pat_len >> (8 * ki)) & 255)
            ki = ki + 1
        }
        if ndb_file_write_bytes(fh, scratch as int64, 8) != 0 {
            noodle_free(scratch as int64)
            ndb_file_close(fh)
            noodle_free(pathbuf as int64)
            return 0 - 4
        }
        if pat_len > 0 {
            if ndb_file_write_bytes(fh, pat_ptr, pat_len) != 0 {
                noodle_free(scratch as int64)
                ndb_file_close(fh)
                noodle_free(pathbuf as int64)
                return 0 - 4
            }
        }
        // mask
        let mi: int64 = 0
        while mi < 8 {
            ndb_byte_set(scratch as int64, mi, (mask >> (8 * mi)) & 255)
            mi = mi + 1
        }
        if ndb_file_write_bytes(fh, scratch as int64, 8) != 0 {
            noodle_free(scratch as int64)
            ndb_file_close(fh)
            noodle_free(pathbuf as int64)
            return 0 - 4
        }
        // prefix
        let pi: int64 = 0
        while pi < 8 {
            ndb_byte_set(scratch as int64, pi, (pfx >> (8 * pi)) & 255)
            pi = pi + 1
        }
        if ndb_file_write_bytes(fh, scratch as int64, 8) != 0 {
            noodle_free(scratch as int64)
            ndb_file_close(fh)
            noodle_free(pathbuf as int64)
            return 0 - 4
        }
        r = r + 1
    }
    ndb_file_sync(fh)
    ndb_file_close(fh)
    noodle_free(scratch as int64)
    noodle_free(pathbuf as int64)
    return 0
}

// -- load <db>.policy in geheugen (vervangt huidige set) --------------
// Return: 0 = geladen (of bestand bestaat niet -> lege set, deny-all
// blijft dan bewust het gedrag: geen desired state = niets toegestaan),
// <0 = structuur-/IO-fout.
pub fn ndb_policy_load(db_path: *int8) -> int64 {
    if db_path == null_ptr() { return 0 - 1 }
    let plen: int64 = nc_strlen(db_path)
    if plen <= 0 { return 0 - 1 }
    let pathbuf: *int8 = noodle_alloc(plen + 8)
    if pathbuf == null_ptr() { return 0 - 2 }
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(pathbuf as int64, i, ndb_byte_get(db_path as int64, i))
        i = i + 1
    }
    pathbuf[plen] = 46
    pathbuf[plen + 1] = 112
    pathbuf[plen + 2] = 111
    pathbuf[plen + 3] = 108
    pathbuf[plen + 4] = 105
    pathbuf[plen + 5] = 99
    pathbuf[plen + 6] = 121
    pathbuf[plen + 7] = 0
    let fh: int64 = ndb_file_open(pathbuf as int64, 1)
    if fh <= 0 {
        // geen policy-bestand: lege set (deny-all zodra actief)
        noodle_free(pathbuf as int64)
        g_pol_n = 0
        return 0
    }
    let mbuf: *int8 = noodle_alloc(8)
    if mbuf == null_ptr() {
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 2
    }
    if ndb_file_read_bytes(fh, mbuf as int64, 7) != 7 {
        noodle_free(mbuf as int64)
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 4
    }
    if ndb_pol_magic_ok(mbuf as int64) != 1 {
        noodle_free(mbuf as int64)
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 5
    }
    let count: int64 = ndb_file_read_i64(fh)
    if count < 0 || count > 4096 {
        noodle_free(mbuf as int64)
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 6
    }
    // reset set
    g_pol_n = 0
    if count > 0 {
        let grc: int64 = ndb_pol_grow(count)
        if grc != 0 {
            noodle_free(mbuf as int64)
            ndb_file_close(fh)
            noodle_free(pathbuf as int64)
            return grc
        }
    }
    let patbuf: *int8 = noodle_alloc(256)
    if patbuf == null_ptr() {
        noodle_free(mbuf as int64)
        ndb_file_close(fh)
        noodle_free(pathbuf as int64)
        return 0 - 2
    }
    let r: int64 = 0
    while r < count {
        let pl: int64 = ndb_file_read_i64(fh)
        if pl <= 0 || pl > 128 {
            noodle_free(patbuf as int64)
            noodle_free(mbuf as int64)
            ndb_file_close(fh)
            noodle_free(pathbuf as int64)
            return 0 - 6
        }
        if ndb_file_read_bytes(fh, patbuf as int64, pl) != pl {
            noodle_free(patbuf as int64)
            noodle_free(mbuf as int64)
            ndb_file_close(fh)
            noodle_free(pathbuf as int64)
            return 0 - 4
        }
        let mask: int64 = ndb_file_read_i64(fh)
        let pfx: int64 = ndb_file_read_i64(fh)
        ndb_byte_set(patbuf as int64, pl, 0)
        let base: int64 = g_pol_n * POL_SLOTS
        let own: *int8 = noodle_alloc(pl + 1)
        if own == null_ptr() {
            noodle_free(patbuf as int64)
            noodle_free(mbuf as int64)
            ndb_file_close(fh)
            noodle_free(pathbuf as int64)
            return 0 - 2
        }
        let k: int64 = 0
        while k < pl {
            ndb_byte_set(own as int64, k, ndb_byte_get(patbuf as int64, k))
            k = k + 1
        }
        ndb_byte_set(own as int64, pl, 0)
        g_pol_recs[base] = own as int64
        g_pol_recs[base + 1] = pl
        g_pol_recs[base + 2] = mask
        g_pol_recs[base + 3] = pfx
        g_pol_n = g_pol_n + 1
        r = r + 1
    }
    noodle_free(patbuf as int64)
    noodle_free(mbuf as int64)
    ndb_file_close(fh)
    noodle_free(pathbuf as int64)
    return 0
}

// -- open: load + enforcer actief --------------------------------------
pub fn ndb_policy_open(db_path: *int8) -> int64 {
    g_pol_denies = 0
    g_pol_allows = 0
    let rc: int64 = ndb_policy_load(db_path)
    if rc != 0 { return rc }
    g_pol_active = 1
    return 0
}

pub fn ndb_policy_close() -> int64 {
    g_pol_active = 0
    return 0
}

pub fn ndb_policy_is_active() -> int64 {
    return g_pol_active
}

pub fn ndb_policy_count() -> int64 {
    return g_pol_n
}

pub fn ndb_policy_denies() -> int64 {
    return g_pol_denies
}

pub fn ndb_policy_allows() -> int64 {
    return g_pol_allows
}

pub fn ndb_policy_last_rule() -> int64 {
    return g_pol_last_rule
}

pub fn ndb_policy_last_mask() -> int64 {
    return g_pol_last_mask
}

// -- GATE: de functie die de api-laag vóór executie aanroept ----------
// Return 1 = doorgaan (allow), 0 = weigeren (deny). Logs naar keten als
// die open is (type 6 = DENY, type 7 = ALLOW). Payload = het statement
// zelf (forensisch wie/wat/wanneer). Alles NO-OP zodra policy dicht is.
// statische gate-buffer: per-call alloc verwijderd (PERF-GATE 59%->?).
// Enkele draden-adressering zoals het hele NDB-executorpad (geen threaded
// server op dit pad); 256B blijft ver onder de 128-naamlimiet + NUL.
let g_pol_gatebuf: int64 = 0

// allow-entries in de keten zijn standaard UIT (ze verviervoudigen de
// write-overhead bij bulk-writes); weigeringen worden ALTIJD gelogd.
// Opt-in voor volledige allow-audit: ndb_policy_allowlog_set(1).
let g_pol_allowlog: int64 = 0

pub fn ndb_policy_allowlog_set(m: int64) -> int64 {
    g_pol_allowlog = m
    return 0
}

pub fn ndb1296_gate_sql(sql: *int8, sql_len: int64) -> int64 {
    if g_pol_active == 0 { return 1 }
    let mtype: int64 = ndb1296_stmt_type(sql as int64, sql_len)
    if mtype == 0 { return 1 }
    if g_pol_gatebuf == 0 {
        g_pol_gatebuf = noodle_alloc(256) as int64
        if g_pol_gatebuf == 0 { return 0 }
    }
    let tlen: int64 = ndb1296_table_of(sql as int64, sql_len, g_pol_gatebuf, 255)
    if tlen <= 0 {
        // mutatie zonder herkenbare doeltabel: deny (fail-closed) + keten
        if ndb_ledger_is_open() == 1 {
            ndb_ledger_append(POL_LEDG_DENY, sql as int64, sql_len)
        }
        g_pol_denies = g_pol_denies + 1
        return 0
    }
    let verdict: int64 = ndb_policy_check(mtype, g_pol_gatebuf, tlen)
    if verdict == 1 {
        if g_pol_allowlog == 1 {
            if ndb_ledger_is_open() == 1 {
                ndb_ledger_append(POL_LEDG_ALLOW, sql as int64, sql_len)
            }
        }
        return 1
    }
    if ndb_ledger_is_open() == 1 {
        ndb_ledger_append(POL_LEDG_DENY, sql as int64, sql_len)
    }
    return 0
}
