// noodledb_sysstate2.nc -- intern S1-v2: CONTINUE collector-ondersteuning.
// Additief bovenop noodledb_sysstate.nc (intern, blijft ongewijzigd):
// v2 lost de systeemtabellen af met (ts, host) per rij -- append-only.
//
// Schema v2 (ts = epoch-seconds INT, host TEXT, alles append-only):
//   sys_proc      (ts, host, pid, comm, state, ppid, cpu_s, rss_kb)
//   sys_mem       (ts, host, mem_total_kb, mem_avail_kb, swap_total_kb, swap_free_kb)
//   sys_load      (ts, host, load1, load5, load15)     -- INT micro-x100
//   sys_journal   (ts, host, unit, priority, message)  -- ts = us-epoch
//   sys_pkg_events(ts, action, package, version)       -- uit dpkg.log
//
// Loader-invoer = collector-spool (tools/sysstate/collector.py schrijft
// vaste TSV/JSON-bestanden per cyclus; dit zijn de formaten):
//   proc-spool:    "<ts>\t<host>\t<pid>\t<comm>\t<state>\t<ppid>\t<cpu_s>\t<rss_kb>"
//   mem-spool:     "<ts>\t<host>\t<memtot>\t<memavail>\t<swaptot>\t<swapfree>"
//   load-spool:    "<ts>\t<host>\t<load1>\t<load5>\t<load15>" (decimalen, x100)
//   journal-spool: journalctl -o json (1 object per regel; _HOSTNAME -> host)
//   pkg-spool:     dpkg.log-regels "YYYY-MM-DD HH:MM:SS <action> <pkg>:<ver> <arch>"
//
// API (cur = live NdbCursor):
//   sysstate2_create_tables(cur) -> int64  (idempotent: tweede CREATE bewezen
//                                          onschadelijk 1okt, data blijft)
//   sysstate2_load_proc(cur, path) -> int64   (aantal rijen; negatief = fout)
//   sysstate2_load_mem(cur, path) -> int64
//   sysstate2_load_load(cur, path) -> int64
//   sysstate2_load_journal(cur, path) -> int64
//   sysstate2_load_pkglog(cur, path) -> int64
//
// Parsers zijn pure NC (byte-level). Bulk via ndb_api_executemany
// (intern fast-path; TEXT-params bewezen 28sep). Geen fn-in-fn (intern),
// geen append/push (dodenlijst 19-20sep), if-haakjes verplicht, lengte als
// parameter (alloc trackt geen lengte).

// ========================================
// Externe runtime-primitives (C-kant)
// ========================================
extern fn ndb_api_executemany(cursor: *NdbCursor, sql: *int8, sql_len: int64,
                              params_flat: *int64, num_params_per_row: int64,
                              num_rows: int64) -> *NdbCursor
extern fn ndb_api_execute_simple(cursor: *NdbCursor, sql: *int8, sql_len: int64) -> *NdbCursor
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_file_open(path: int64, mode: int64) -> int64
extern fn ndb_file_close(handle: int64) -> int64
extern fn ndb_file_read_bytes(handle: int64, buf: int64, len: int64) -> int64
extern fn ndb_file_seek(handle: int64, offset: int64) -> int64
extern fn ndb_file_seek_end(handle: int64) -> int64
extern fn ndb_byte_get(buf: int64, idx: int64) -> int64
extern fn ndb_byte_set(buf: int64, idx: int64, val: int64) -> int64

// ========================================
// Tabellen
// ========================================
pub fn sysstate2_create_tables(cur: *NdbCursor) -> int64 {
    let q1: *int8 = "CREATE TABLE sys_proc (ts INT, host TEXT, pid INT, comm TEXT, state TEXT, ppid INT, cpu_s INT, rss_kb INT)"
    ndb_api_execute_simple(cur, q1, nc_strlen(q1))
    let q2: *int8 = "CREATE TABLE sys_mem (ts INT, host TEXT, mem_total_kb INT, mem_avail_kb INT, swap_total_kb INT, swap_free_kb INT)"
    ndb_api_execute_simple(cur, q2, nc_strlen(q2))
    let q3: *int8 = "CREATE TABLE sys_load (ts INT, host TEXT, load1 INT, load5 INT, load15 INT)"
    ndb_api_execute_simple(cur, q3, nc_strlen(q3))
    let q4: *int8 = "CREATE TABLE sys_journal (ts INT, host TEXT, unit TEXT, priority INT, message TEXT)"
    ndb_api_execute_simple(cur, q4, nc_strlen(q4))
    let q5: *int8 = "CREATE TABLE sys_pkg_events (ts INT, action TEXT, package TEXT, version TEXT)"
    ndb_api_execute_simple(cur, q5, nc_strlen(q5))
    return 0
}

// ========================================
// Byte-level helpers (pure NC; ss2_-prefix = eigen kopie, v2-module
// staat los van noodledb_sysstate.nc om naamconflicten op C-niveau te
// vermijden -- beide modules linken in dezelfde dylib)
// ========================================

// Eerste positie van byte c in [frm, to); -1 als niet gevonden.
fn ss2_find_byte(b: int64, frm: int64, to: int64, c: int64) -> int64 {
    let p: int64 = frm
    while p < to {
        if ndb_byte_get(b, p) == c { return p }
        p = p + 1
    }
    return 0 - 1
}

// digits [s, e) -> int64 (alleen cijfers; geen teken).
fn ss2_parse_digits(b: int64, s: int64, e: int64) -> int64 {
    let v: int64 = 0
    let p: int64 = s
    while p < e {
        let c: int64 = ndb_byte_get(b, p)
        if (c >= 48) && (c <= 57) {
            v = v * 10 + (c - 48)
        }
        p = p + 1
    }
    return v
}

// Vaste-komma parse: "1.23" met scale=100 -> 123; "0.05" -> 5.
// Negatief toegestaan (minteken). Fractie aanvullen tot scale.
fn ss2_parse_fixed(b: int64, s: int64, e: int64, frac_digits: int64) -> int64 {
    let v: int64 = 0
    let neg: int64 = 0
    let p: int64 = s
    if p < e {
        if ndb_byte_get(b, p) == 45 { neg = 1 }
        if neg == 1 { p = p + 1 }
    }
    let seen_dot: int64 = 0
    let frac: int64 = 0
    while p < e {
        let c: int64 = ndb_byte_get(b, p)
        if (c >= 48) && (c <= 57) {
            if seen_dot == 1 {
                if frac < frac_digits {
                    v = v * 10 + (c - 48)
                    frac = frac + 1
                }
            } else {
                v = v * 10 + (c - 48)
            }
        }
        if c == 46 { seen_dot = 1 }
        p = p + 1
    }
    while frac < frac_digits {
        v = v * 10
        frac = frac + 1
    }
    if neg == 1 { return 0 - v }
    return v
}

// Kopieer bytes [s, e) naar verse NUL-terminated buffer (caller freet).
fn ss2_copy_range(b: int64, s: int64, e: int64) -> *int8 {
    let n: int64 = e - s
    if n < 0 { n = 0 }
    let out: *int8 = noodle_alloc(n + 1)
    let i: int64 = 0
    while i < n {
        ndb_byte_set(out as int64, i, ndb_byte_get(b, s + i))
        i = i + 1
    }
    ndb_byte_set(out as int64, n, 0)
    return out
}

// Zoek "key": (JSON) in [frm, to). Positie direct NA de colon, of -1.
fn ss2_find_key(b: int64, frm: int64, to: int64, key: *int8) -> int64 {
    let klen: int64 = nc_strlen(key)
    let p: int64 = frm
    while p + klen + 2 < to {
        if ndb_byte_get(b, p) == 34 {
            let i: int64 = 0
            let eq: int64 = 1
            while (i < klen) && (eq == 1) {
                if ndb_byte_get(b, p + 1 + i) != ndb_byte_get(key, i) { eq = 0 }
                i = i + 1
            }
            if eq == 1 {
                if ndb_byte_get(b, p + 1 + klen) == 34 {
                    if ndb_byte_get(b, p + 2 + klen) == 58 {
                        return p + 3 + klen
                    }
                }
            }
        }
        p = p + 1
    }
    return 0 - 1
}

// JSON string-waarde van key binnen [frm, to) -> verse kopie (caller freet).
fn ss2_json_str(b: int64, frm: int64, to: int64, key: *int8, defval: *int8) -> *int8 {
    let v: int64 = ss2_find_key(b, frm, to, key)
    if v < 0 { return defval }
    while (v < to) && (ndb_byte_get(b, v) == 32) { v = v + 1 }
    if ndb_byte_get(b, v) != 34 { return defval }
    let s: int64 = v + 1
    let e: int64 = s
    while e < to {
        let c: int64 = ndb_byte_get(b, e)
        if c == 34 { return ss2_copy_range(b, s, e) }
        if c == 92 { e = e + 2 } else { e = e + 1 }
    }
    return defval
}

// JSON integer-waarde van key binnen [frm, to); defval bij ontbreken.
fn ss2_json_int(b: int64, frm: int64, to: int64, key: *int8, defval: int64) -> int64 {
    let v: int64 = ss2_find_key(b, frm, to, key)
    if v < 0 { return defval }
    let s: int64 = v
    while (s < to) && (ndb_byte_get(b, s) == 32) { s = s + 1 }
    if ndb_byte_get(b, s) == 34 { s = s + 1 }
    let e: int64 = s
    while e < to {
        let c: int64 = ndb_byte_get(b, e)
        if (c >= 48) && (c <= 57) { e = e + 1 } else { return ss2_parse_digits(b, s, e) }
    }
    return ss2_parse_digits(b, s, e)
}

// Bestand volledig inlezen -> buffer (caller freet via noodle_free);
// *out_len krijgt de grootte. Retourneert 0 bij fout.
fn ss2_read_file(path: *int8, out_len: *int64) -> int64 {
    let f: int64 = ndb_file_open(path as int64, 1)
    if f <= 0 { return 0 }
    let n: int64 = ndb_file_seek_end(f)
    if n <= 0 {
        ndb_file_close(f)
        return 0
    }
    ndb_file_seek(f, 0)
    let buf: int64 = noodle_alloc(n + 1) as int64
    let got: int64 = ndb_file_read_bytes(f, buf, n)
    ndb_file_close(f)
    if got != n {
        noodle_free(buf)
        return 0
    }
    ndb_byte_set(buf, n, 0)
    out_len[0] = n
    return buf
}

// Aantal niet-lege regels in [0, n]
fn ss2_count_lines(b: int64, n: int64) -> int64 {
    let nrows: int64 = 0
    let p: int64 = 0
    let line_start: int64 = 0
    while p <= n {
        let at_end: int64 = 0
        if p == n { at_end = 1 }
        if (at_end == 1) || (ndb_byte_get(b, p) == 10) {
            if p > line_start { nrows = nrows + 1 }
            line_start = p + 1
        }
        p = p + 1
    }
    return nrows
}

// ========================================
// Loader: sys_proc (proc-spool TSV, 8 kolommen)
// "<ts>\t<host>\t<pid>\t<comm>\t<state>\t<ppid>\t<cpu_s>\t<rss_kb>"
// ========================================
pub fn sysstate2_load_proc(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss2_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }
    let nrows: int64 = ss2_count_lines(b, n_len)
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    let nc_: int64 = 8
    let flat: *int64 = noodle_alloc(nrows * nc_ * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss2_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let t0: int64 = ss2_find_byte(b, ls, le, 9)
        if t0 < 0 { t0 = le }
        let t1: int64 = ss2_find_byte(b, t0 + 1, le, 9)
        if t1 < 0 { t1 = le }
        let t2: int64 = ss2_find_byte(b, t1 + 1, le, 9)
        if t2 < 0 { t2 = le }
        let t3: int64 = ss2_find_byte(b, t2 + 1, le, 9)
        if t3 < 0 { t3 = le }
        let t4: int64 = ss2_find_byte(b, t3 + 1, le, 9)
        if t4 < 0 { t4 = le }
        let t5: int64 = ss2_find_byte(b, t4 + 1, le, 9)
        if t5 < 0 { t5 = le }
        let t6: int64 = ss2_find_byte(b, t5 + 1, le, 9)
        if t6 < 0 { t6 = le }
        flat[r * nc_ + 0] = ss2_parse_digits(b, ls, t0)
        flat[r * nc_ + 1] = ss2_copy_range(b, t0 + 1, t1) as int64
        flat[r * nc_ + 2] = ss2_parse_digits(b, t1 + 1, t2)
        flat[r * nc_ + 3] = ss2_copy_range(b, t2 + 1, t3) as int64
        flat[r * nc_ + 4] = ss2_copy_range(b, t3 + 1, t4) as int64
        flat[r * nc_ + 5] = ss2_parse_digits(b, t4 + 1, t5)
        flat[r * nc_ + 6] = ss2_parse_digits(b, t5 + 1, t6)
        flat[r * nc_ + 7] = ss2_parse_digits(b, t6 + 1, le)
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO sys_proc VALUES (?,?,?,?,?,?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, nc_, nrows)

    // TEXT-kolommen (1=host, 3=comm, 4=state) free-en; ints overslaan
    let k: int64 = 0
    while k < nrows * nc_ {
        let m: int64 = k - (k / nc_) * nc_
        if (m == 1) || (m == 3) || (m == 4) {
            if nc_strlen(flat[k] as *int8) > 0 {
                noodle_free(flat[k])
            }
        }
        k = k + 1
    }
    noodle_free(flat as int64)
    noodle_free(b)
    if res == null_ptr() { return 0 - 2 }
    return nrows
}

// ========================================
// Loader: sys_mem (mem-spool TSV, 6 kolommen)
// ========================================
pub fn sysstate2_load_mem(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss2_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }
    let nrows: int64 = ss2_count_lines(b, n_len)
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    let nc_: int64 = 6
    let flat: *int64 = noodle_alloc(nrows * nc_ * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss2_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let t0: int64 = ss2_find_byte(b, ls, le, 9)
        if t0 < 0 { t0 = le }
        let t1: int64 = ss2_find_byte(b, t0 + 1, le, 9)
        if t1 < 0 { t1 = le }
        let t2: int64 = ss2_find_byte(b, t1 + 1, le, 9)
        if t2 < 0 { t2 = le }
        let t3: int64 = ss2_find_byte(b, t2 + 1, le, 9)
        if t3 < 0 { t3 = le }
        let t4: int64 = ss2_find_byte(b, t3 + 1, le, 9)
        if t4 < 0 { t4 = le }
        flat[r * nc_ + 0] = ss2_parse_digits(b, ls, t0)
        flat[r * nc_ + 1] = ss2_copy_range(b, t0 + 1, t1) as int64
        flat[r * nc_ + 2] = ss2_parse_digits(b, t1 + 1, t2)
        flat[r * nc_ + 3] = ss2_parse_digits(b, t2 + 1, t3)
        flat[r * nc_ + 4] = ss2_parse_digits(b, t3 + 1, t4)
        flat[r * nc_ + 5] = ss2_parse_digits(b, t4 + 1, le)
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO sys_mem VALUES (?,?,?,?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, nc_, nrows)

    let k: int64 = 0
    while k < nrows * nc_ {
        let m: int64 = k - (k / nc_) * nc_
        if m == 1 {
            if nc_strlen(flat[k] as *int8) > 0 {
                noodle_free(flat[k])
            }
        }
        k = k + 1
    }
    noodle_free(flat as int64)
    noodle_free(b)
    if res == null_ptr() { return 0 - 2 }
    return nrows
}

// ========================================
// Loader: sys_load (load-spool TSV, 5 kolommen; load als micro-x100 INT)
// ========================================
pub fn sysstate2_load_load(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss2_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }
    let nrows: int64 = ss2_count_lines(b, n_len)
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    let nc_: int64 = 5
    let flat: *int64 = noodle_alloc(nrows * nc_ * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss2_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let t0: int64 = ss2_find_byte(b, ls, le, 9)
        if t0 < 0 { t0 = le }
        let t1: int64 = ss2_find_byte(b, t0 + 1, le, 9)
        if t1 < 0 { t1 = le }
        let t2: int64 = ss2_find_byte(b, t1 + 1, le, 9)
        if t2 < 0 { t2 = le }
        let t3: int64 = ss2_find_byte(b, t2 + 1, le, 9)
        if t3 < 0 { t3 = le }
        flat[r * nc_ + 0] = ss2_parse_digits(b, ls, t0)
        flat[r * nc_ + 1] = ss2_copy_range(b, t0 + 1, t1) as int64
        flat[r * nc_ + 2] = ss2_parse_fixed(b, t1 + 1, t2, 2)
        flat[r * nc_ + 3] = ss2_parse_fixed(b, t2 + 1, t3, 2)
        flat[r * nc_ + 4] = ss2_parse_fixed(b, t3 + 1, le, 2)
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO sys_load VALUES (?,?,?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, nc_, nrows)

    let k: int64 = 0
    while k < nrows * nc_ {
        let m: int64 = k - (k / nc_) * nc_
        if m == 1 {
            if nc_strlen(flat[k] as *int8) > 0 {
                noodle_free(flat[k])
            }
        }
        k = k + 1
    }
    noodle_free(flat as int64)
    noodle_free(b)
    if res == null_ptr() { return 0 - 2 }
    return nrows
}

// ========================================
// Loader: sys_journal (journalctl -o json; ts = us -> sec, host = _HOSTNAME)
// ========================================
pub fn sysstate2_load_journal(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss2_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }
    let nrows: int64 = ss2_count_lines(b, n_len)
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    let nc_: int64 = 5
    let flat: *int64 = noodle_alloc(nrows * nc_ * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss2_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let tsus: int64 = ss2_json_int(b, ls, le, "__REALTIME_TIMESTAMP", 0)
        let tssec: int64 = tsus / 1000000
        let empty: *int8 = ""
        let host: *int8 = ss2_json_str(b, ls, le, "_HOSTNAME", empty)
        if nc_strlen(host) == 0 {
            host = ss2_json_str(b, ls, le, "_COMM", empty)
        }
        let unit: *int8 = ss2_json_str(b, ls, le, "_SYSTEMD_UNIT", empty)
        if nc_strlen(unit) == 0 {
            unit = ss2_json_str(b, ls, le, "SYSLOG_IDENTIFIER", empty)
        }
        let prio: int64 = ss2_json_int(b, ls, le, "PRIORITY", 99)
        let msg: *int8 = ss2_json_str(b, ls, le, "MESSAGE", empty)
        flat[r * nc_ + 0] = tssec
        flat[r * nc_ + 1] = host as int64
        flat[r * nc_ + 2] = unit as int64
        flat[r * nc_ + 3] = prio
        flat[r * nc_ + 4] = msg as int64
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO sys_journal VALUES (?,?,?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, nc_, nrows)

    let k: int64 = 0
    while k < nrows * nc_ {
        let m: int64 = k - (k / nc_) * nc_
        if (m == 1) || (m == 2) || (m == 4) {
            if nc_strlen(flat[k] as *int8) > 0 {
                noodle_free(flat[k])
            }
        }
        k = k + 1
    }
    noodle_free(flat as int64)
    noodle_free(b)
    if res == null_ptr() { return 0 - 2 }
    return nrows
}

// ========================================
// Loader: sys_pkg_events (dpkg.log)
// "2026-10-01 09:00:01 install vim:amd64 <old> <new>"
//  veld1=datum veld2=tijd veld3=action veld4=pkg veld5+=versies
// ========================================
pub fn sysstate2_load_pkglog(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss2_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }
    let nrows: int64 = ss2_count_lines(b, n_len)
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    let nc_: int64 = 4
    let flat: *int64 = noodle_alloc(nrows * nc_ * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss2_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let ts: int64 = ss2_dpkg_ts(b, ls, le)
        // velden op spatie: datum(1) tijd(2) action(3) pkg(4) rest(5..)
        // sp1..sp5 = spatie-posities 1..5; veld k = [sp(k-1)+1, sp(k))
        let sp1: int64 = ss2_find_byte(b, ls, le, 32)
        let sp2: int64 = 0 - 1
        let sp3: int64 = 0 - 1
        let sp4: int64 = 0 - 1
        let sp5: int64 = 0 - 1
        if sp1 >= 0 { sp2 = ss2_find_byte(b, sp1 + 1, le, 32) }
        if sp2 >= 0 { sp3 = ss2_find_byte(b, sp2 + 1, le, 32) }
        if sp3 >= 0 { sp4 = ss2_find_byte(b, sp3 + 1, le, 32) }
        if sp4 >= 0 { sp5 = ss2_find_byte(b, sp4 + 1, le, 32) }
        let action: *int8 = ""
        let pkg: *int8 = ""
        let ver: *int8 = ""
        // action = veld 3 = [sp2+1, sp3)
        if sp3 > sp2 {
            action = ss2_copy_range(b, sp2 + 1, sp3)
        }
        // pkg = veld 4 = [sp3+1, sp4) of tot regeleinde
        if sp3 > sp2 {
            if sp4 > sp3 {
                pkg = ss2_copy_range(b, sp3 + 1, sp4)
            } else {
                pkg = ss2_copy_range(b, sp3 + 1, le)
            }
        }
        // ver = LAATSTE veld (install/upgrade: nieuwe versie; remove: <none>)
        if sp5 > sp4 {
            ver = ss2_copy_range(b, sp5 + 1, le)
        } else {
            if sp4 > sp3 {
                ver = ss2_copy_range(b, sp4 + 1, le)
            }
        }
        flat[r * nc_ + 0] = ts
        flat[r * nc_ + 1] = action as int64
        flat[r * nc_ + 2] = pkg as int64
        flat[r * nc_ + 3] = ver as int64
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO sys_pkg_events VALUES (?,?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, nc_, nrows)

    let k: int64 = 0
    while k < nrows * nc_ {
        let m: int64 = k - (k / nc_) * nc_
        if (m == 1) || (m == 2) || (m == 3) {
            if nc_strlen(flat[k] as *int8) > 0 {
                noodle_free(flat[k])
            }
        }
        k = k + 1
    }
    noodle_free(flat as int64)
    noodle_free(b)
    if res == null_ptr() { return 0 - 2 }
    return nrows
}

// dpkg.log-timestamp "YYYY-MM-DD HH:MM:SS" -> epoch-sec (UTC-interpretatie;
// de collector schrijft lokale tijd -- spool draagt de juiste offset niet,
// dus vergelijk A/B-tijden binnen dezelfde bron).
fn ss2_dpkg_ts(b: int64, ls: int64, le: int64) -> int64 {
    if le - ls < 19 { return 0 }
    let y: int64 = ss2_parse_digits(b, ls, ls + 4)
    let mo: int64 = ss2_parse_digits(b, ls + 5, ls + 7)
    let d: int64 = ss2_parse_digits(b, ls + 8, ls + 10)
    let h: int64 = ss2_parse_digits(b, ls + 11, ls + 13)
    let mi: int64 = ss2_parse_digits(b, ls + 14, ls + 16)
    let se: int64 = ss2_parse_digits(b, ls + 17, ls + 19)
    // dagen-sinds-epoch via civil-days-algoritme (Howard Hinnant)
    let yy: int64 = y
    let mp: int64 = mo - 3
    if mo <= 2 {
        yy = y - 1
        mp = mo + 9
    }
    let era: int64 = yy / 400
    let yoe: int64 = yy - era * 400
    let doy: int64 = (153 * mp + 2) / 5
    let doe: int64 = yoe * 365 + yoe / 4 - yoe / 100 + doy + d - 1
    let days: int64 = era * 146097 + doe - 719468
    return days * 86400 + h * 3600 + mi * 60 + se
}
