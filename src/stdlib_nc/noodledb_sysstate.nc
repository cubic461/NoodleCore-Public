// noodledb_sysstate.nc -- intern S1: systeem-toestand SQL-queryable.
// Ingest van Linux-systeembronnen in NDB-tabellen (DBOS-provenance-patroon,
// intern): ingest-bron -> NDB-tabellen -> SQL eroverheen.
//
// Bronnen:
//   packages  <- dpkg-query TSV  (name \t version \t status-abbrev, per regel)
//   processes <- /proc/<pid>/stat dump (per regel: "<pid> (<comm>) <state> <ppid> ...")
//   journal   <- journalctl -o json (per regel JSON: __REALTIME_TIMESTAMP, PRIORITY,
//                MESSAGE, _SYSTEMD_UNIT met SYSLOG_IDENTIFIER-fallback)
//
// Publieke API (C-callable vanuit de dylib; cur = live NdbCursor):
//   sysstate_create_tables(cur) -> int64
//   sysstate_load_packages(cur, path)  -> int64  (aantal rijen; negatief = fout)
//   sysstate_load_processes(cur, path) -> int64
//   sysstate_load_journal(cur, path)   -> int64
//
// Alle parsing is pure NC (byte-level, geen libc-regex). Executemany gebruikt
// het intern INSERT-fastpath (prepare-once + prepared batch). String-params
// zijn veilig in TEXT-kolommen: het batch-pad dupliceert via ndb_coerce_text_val
// (col_type==2, val_kind==0 -> direct strdup; bewezen met ctypes-probe 28sep).
//
// Geen fn-in-fn (intern), geen append/push (dodenlijst 19-20sep), helpers
// top-level, if-haakjes verplicht, lengte altijd als parameter meegeven.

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
pub fn sysstate_create_tables(cur: *NdbCursor) -> int64 {
    let q1: *int8 = "CREATE TABLE processes (pid INT, comm TEXT, state TEXT, ppid INT)"
    ndb_api_execute_simple(cur, q1, nc_strlen(q1))
    let q2: *int8 = "CREATE TABLE journal (ts INT, unit TEXT, priority INT, message TEXT)"
    ndb_api_execute_simple(cur, q2, nc_strlen(q2))
    let q3: *int8 = "CREATE TABLE packages (name TEXT, version TEXT, status TEXT)"
    ndb_api_execute_simple(cur, q3, nc_strlen(q3))
    return 0
}

// ========================================
// Byte-level helpers (pure NC)
// ========================================

// Eerste positie van byte c in [from, to); -1 als niet gevonden.
fn ss_find_byte(b: int64, frm: int64, to: int64, c: int64) -> int64 {
    let p: int64 = frm
    while p < to {
        if ndb_byte_get(b, p) == c { return p }
        p = p + 1
    }
    return 0 - 1
}

// Laatste positie van byte c in [from, to); -1 als niet gevonden.
fn ss_last_byte(b: int64, frm: int64, to: int64, c: int64) -> int64 {
    let p: int64 = to - 1
    while p >= frm {
        if ndb_byte_get(b, p) == c { return p }
        p = p - 1
    }
    return 0 - 1
}

// digits [s, e) -> int64 (alleen cijfers; geen teken — pids/ts zijn positief).
fn ss_parse_digits(b: int64, s: int64, e: int64) -> int64 {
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

// Kopieer bytes [s, e) naar verse NUL-terminated buffer (caller freet).
fn ss_copy_range(b: int64, s: int64, e: int64) -> *int8 {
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

// Zoek "key": (JSON) in [from, to). Retourneert positie direct NA de colon,
// of -1. key = NUL-terminated.
fn ss_find_key(b: int64, frm: int64, to: int64, key: *int8) -> int64 {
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

// JSON string-waarde van key binnen [from, to) -> verse kopie (caller freet).
// Ontbreekt/geen string: defval komt terug (doorgegeven pointer, niet gefreed).
fn ss_json_str(b: int64, frm: int64, to: int64, key: *int8, defval: *int8) -> *int8 {
    let v: int64 = ss_find_key(b, frm, to, key)
    if v < 0 { return defval }
    while (v < to) && (ndb_byte_get(b, v) == 32) { v = v + 1 }
    if ndb_byte_get(b, v) != 34 { return defval }
    let s: int64 = v + 1
    let e: int64 = s
    while e < to {
        let c: int64 = ndb_byte_get(b, e)
        if c == 34 { return ss_copy_range(b, s, e) }
        if c == 92 { e = e + 2 } else { e = e + 1 }
    }
    return defval
}

// JSON integer-waarde van key binnen [from, to); defval bij ontbreken.
fn ss_json_int(b: int64, frm: int64, to: int64, key: *int8, defval: int64) -> int64 {
    let v: int64 = ss_find_key(b, frm, to, key)
    if v < 0 { return defval }
    let s: int64 = v
    while (s < to) && (ndb_byte_get(b, s) == 32) { s = s + 1 }
    if ndb_byte_get(b, s) == 34 { s = s + 1 }
    let e: int64 = s
    while e < to {
        let c: int64 = ndb_byte_get(b, e)
        if (c >= 48) && (c <= 57) { e = e + 1 } else { return ss_parse_digits(b, s, e) }
    }
    return ss_parse_digits(b, s, e)
}

// Bestand volledig inlezen -> buffer (caller freet via noodle_free);
// *out_len krijgt de grootte. Retourneert 0 bij fout.
fn ss_read_file(path: *int8, out_len: *int64) -> int64 {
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

// ========================================
// Loader: packages (dpkg-query TSV)
// name \t version \t status-abbrev
// ========================================
pub fn sysstate_load_packages(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }

    // Pass 1: regels tellen
    let nrows: int64 = 0
    let p: int64 = 0
    let line_start: int64 = 0
    while p <= n_len {
        let at_end: int64 = 0
        if p == n_len { at_end = 1 }
        if (at_end == 1) || (ndb_byte_get(b, p) == 10) {
            if p > line_start { nrows = nrows + 1 }
            line_start = p + 1
        }
        p = p + 1
    }
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    // Pass 2: vullen
    let flat: *int64 = noodle_alloc(nrows * 3 * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let t1: int64 = ss_find_byte(b, ls, le, 9)
        if t1 < 0 { t1 = le }
        let t2: int64 = ss_find_byte(b, t1 + 1, le, 9)
        if t2 < 0 { t2 = le }
        flat[r * 3] = ss_copy_range(b, ls, t1) as int64
        flat[r * 3 + 1] = ss_copy_range(b, t1 + 1, t2) as int64
        flat[r * 3 + 2] = ss_copy_range(b, t2 + 1, le) as int64
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO packages VALUES (?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, 3, nrows)

    // Opruimen: string-kopieen (de executor dupliceert bij insert) + flat + bron
    let k: int64 = 0
    while k < nrows * 3 {
        noodle_free(flat[k])
        k = k + 1
    }
    noodle_free(flat as int64)
    noodle_free(b)
    if res == null_ptr() { return 0 - 2 }
    return nrows
}

// ========================================
// Loader: processes (/proc/<pid>/stat dump)
// Regel: "<pid> (<comm>) <state> <ppid> ..."  (state = token na laatste ')')
// ========================================
pub fn sysstate_load_processes(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }

    let nrows: int64 = 0
    let p: int64 = 0
    let line_start: int64 = 0
    while p <= n_len {
        let at_end: int64 = 0
        if p == n_len { at_end = 1 }
        if (at_end == 1) || (ndb_byte_get(b, p) == 10) {
            if p > line_start { nrows = nrows + 1 }
            line_start = p + 1
        }
        p = p + 1
    }
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    let flat: *int64 = noodle_alloc(nrows * 4 * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let p_open: int64 = ss_find_byte(b, ls, le, 40)
        let p_close: int64 = ss_last_byte(b, ls, le, 41)
        let pid: int64 = 0
        let comm: *int8 = ""
        let state: *int8 = ""
        let ppid: int64 = 0
        if (p_open > ls) && (p_close > p_open) {
            pid = ss_parse_digits(b, ls, p_open - 1)
            comm = ss_copy_range(b, p_open + 1, p_close)
            // state-token start na ") "
            let s1: int64 = p_close + 2
            let e1: int64 = ss_find_byte(b, s1, le, 32)
            if e1 < 0 { e1 = le }
            state = ss_copy_range(b, s1, e1)
            // ppid-token direct daarna
            let s2: int64 = e1 + 1
            let e2: int64 = ss_find_byte(b, s2, le, 32)
            if e2 < 0 { e2 = le }
            ppid = ss_parse_digits(b, s2, e2)
        }
        flat[r * 4] = pid
        flat[r * 4 + 1] = comm as int64
        flat[r * 4 + 2] = state as int64
        flat[r * 4 + 3] = ppid
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO processes VALUES (?,?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, 4, nrows)

    let k: int64 = 0
    while k < nrows * 4 {
        let cell: int64 = flat[k]
        // alleen string-cellen (kolommen 1 en 2) free-en; ints overslaan
        if (k % 4 == 1) || (k % 4 == 2) {
            if nc_strlen(cell as *int8) > 0 {
                noodle_free(cell)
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
// Loader: journal (journalctl -o json, 1 JSON-object per regel)
// ts = __REALTIME_TIMESTAMP (us), priority = PRIORITY, unit =
// _SYSTEMD_UNIT met SYSLOG_IDENTIFIER-fallback, message = MESSAGE
// ========================================
pub fn sysstate_load_journal(cur: *NdbCursor, path: *int8) -> int64 {
    let n_len: int64 = 0
    let b: int64 = ss_read_file(path, &n_len)
    if b == 0 { return 0 - 1 }

    let nrows: int64 = 0
    let p: int64 = 0
    let line_start: int64 = 0
    while p <= n_len {
        let at_end: int64 = 0
        if p == n_len { at_end = 1 }
        if (at_end == 1) || (ndb_byte_get(b, p) == 10) {
            if p > line_start { nrows = nrows + 1 }
            line_start = p + 1
        }
        p = p + 1
    }
    if nrows == 0 {
        noodle_free(b)
        return 0
    }

    let flat: *int64 = noodle_alloc(nrows * 4 * 8) as *int64
    let r: int64 = 0
    let ls: int64 = 0
    let le: int64 = 0
    while r < nrows {
        le = ss_find_byte(b, ls, n_len, 10)
        if le < 0 { le = n_len }
        let ts: int64 = ss_json_int(b, ls, le, "__REALTIME_TIMESTAMP", 0)
        let prio: int64 = ss_json_int(b, ls, le, "PRIORITY", 99)
        let empty: *int8 = ""
        let unit: *int8 = ss_json_str(b, ls, le, "_SYSTEMD_UNIT", empty)
        if nc_strlen(unit) == 0 {
            unit = ss_json_str(b, ls, le, "SYSLOG_IDENTIFIER", empty)
        }
        let msg: *int8 = ss_json_str(b, ls, le, "MESSAGE", empty)
        flat[r * 4] = ts
        flat[r * 4 + 1] = unit as int64
        flat[r * 4 + 2] = prio
        flat[r * 4 + 3] = msg as int64
        ls = le + 1
        r = r + 1
    }

    let sql: *int8 = "INSERT INTO journal VALUES (?,?,?,?)"
    let res: *NdbCursor = ndb_api_executemany(cur, sql, nc_strlen(sql), flat, 4, nrows)

    let k: int64 = 0
    while k < nrows * 4 {
        let cell: int64 = flat[k]
        if (k % 4 == 1) || (k % 4 == 3) {
            if nc_strlen(cell as *int8) > 0 {
                noodle_free(cell)
            }
        }
        k = k + 1
    }
    noodle_free(flat as int64)
    noodle_free(b)
    if res == null_ptr() { return 0 - 2 }
    return nrows
}
