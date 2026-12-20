// mysql2ndb.nc - internal-ref: mysqldump-importer, 100% NC-glue tegen libnoodledb_sql.dylib
//
// TYPE-MAPPING MySQL naar NDB (bewijs: roundtrip-SELECTs in run-scratch/noo1251):
//   TINYINT(1) of BOOL of BOOLEAN  -> BOOLEAN  (TINYINT anders -> INTEGER)
//   TINYINT,SMALLINT,MEDIUMINT,INT,INTEGER -> INTEGER    BIGINT -> BIGINT
//   FLOAT -> FLOAT4   DOUBLE,REAL -> FLOAT8   DECIMAL(p,s),NUMERIC(p,s) -> NUMERIC
//   CHAR(n),VARCHAR(n),TINYTEXT,TEXT,MEDIUMTEXT,LONGTEXT,ENUM,SET -> TEXT
//   DATE,DATETIME,TIMESTAMP,TIME,YEAR -> TEXT (ISO-vorm behouden)
//   BINARY,VARBINARY,TINYBLOB,BLOB,MEDIUMBLOB,LONGBLOB -> BLOB   JSON -> TEXT
//   UNSIGNED,ZEROFILL -> genegeerd. AUTO_INCREMENT, DEFAULT, ENGINE, CHARSET,
//   COLLATE, COMMENT, ON UPDATE, REFERENCES, KEY-clauses -> gestroopt (fase 1)
//
// DIALECT-REWRITES (bewezen met probes 5okt tegen libnoodledb_sql.dylib):
//   backticks gestroopt, schema-prefix db. gestroopt
//   MySQL-escapes omgezet: q-backslash wordt dubbele-quote, dubbele backslash wordt
//   enkele backslash, n/r/t worden LF/CR/TAB, b wordt 0x08, Z wordt 0x1A,
//   procent/underscore blijven letterlijk, andere escape wordt letterlijk teken
//   INSERT-modifiers (IGNORE, LOW_PRIORITY en dergelijke) -> gewone INSERT
//   LOCK, UNLOCK, SET, USE, DELIMITER, TRUNCATE -> overgeslagen (geteld)
//   CREATE INDEX, ALTER, DROP INDEX, andere CREATE-vormen -> skipped_idx
//   multi-VALUES INSERTs in chunks van [chunk] tuples (default 1000)
//
// Gebruik: mysql2ndb dump.sql target.ndb [chunk] [max_report]
//   doel .ndb  -> import-runner: herschrijft + executeert direct tegen libnoodledb, SAVE naar .ndb
//   doel .sql  -> NDB-SQL script-modus: herschreven statements wegschrijven (laadbaar in elke NDB)
// Retour: 0 = foutloos. 1,2 = gebruik of dump faalt. 3 = save-fout. 4 = importfouten.
// NDB-REGEL: geen C-module, geen dylib-wijziging. Puur NC-glue.

extern fn nc_argc(): int64
extern fn nc_argv(idx: int64): *int8
extern fn nc_strlen(s: *int8): int64
extern fn print_str(s: *int8)
extern fn print_int(v: int64)
extern fn print_nl()
extern fn __builtin_file_read_all(path: *int8) -> *int8
extern fn __builtin_file_exists(path: *int8) -> int64
extern fn __builtin_file_open_write(path: *int8) -> int64
extern fn __builtin_file_write_str(fd: int64, s: *int8) -> int64
extern fn __builtin_file_close(fd: int64) -> int64
extern fn noodle_alloc(n: int64) -> int64
extern fn noodle_free(p: int64)
extern fn __builtin_time_now_ns(): int64

// NDB API (cursor-gebaseerd, internal-ref-les)
extern fn ndb_api_connect_memory() -> *NdbConnection
extern fn ndb_api_cursor(conn: *NdbConnection) -> *NdbCursor
extern fn ndb_api_execute_simple(cursor: *NdbCursor, sql: *int8, sql_len: int64) -> *NdbCursor
extern fn ndb_api_is_error(cursor: *NdbCursor) -> bool
extern fn ndb_api_error_msg(conn: *NdbConnection) -> *int8
extern fn ndb_api_num_rows(cursor: *NdbCursor) -> int64
extern fn ndb_api_fetchall_batch(cursor: *NdbCursor, num_rows_out: *int64, num_cols_out: *int64) -> *int64
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_api_save(conn: *NdbConnection, path: *int8, path_len: int64) -> int64
extern fn ndb_api_close(conn: *NdbConnection) -> void

// Opaque handles (identieke pointer-grootte als de echte api-structs)
type NdbConnection = struct { pad: int64 }
type NdbCursor = struct { pad: int64 }

// Module-globals (idiom: g_no844_cname in noodledb_sql_parser.nc)
let g_tnames: *int8 = null_ptr() as *int8
let g_tn_off: *int64 = null_ptr() as *int64
let g_tn_count: int64 = 0
let g_errs: int64 = 0
let g_rows: int64 = 0
let g_skip_idx: int64 =  0
let g_skip_other: int64 = 0
let g_max_report: int64 = 10
let g_sql_out: int64 = 0
let g_fd: int64 = -1

fn ch_at(buf: *int8, i: int64): int64 {
    return buf[i] as int64
}

fn ch_set(buf: *int8, i: int64, c: int64) {
    buf[i] = c as int8
}

fn is_alpha(c: int64): bool {
    if c >= 97 && c <= 122 { return true }
    if c >= 65 && c <= 90 { return true }
    return false
}

fn is_digit(c: int64): bool {
    return c >= 48 && c <= 57
}

fn is_alnum_us(c: int64): bool {
    if is_alpha(c) { return true }
    if is_digit(c) { return true }
    if c == 95 { return true }
    return false
}

fn lower(c: int64): int64 {
    if c >= 65 && c <= 90 { return c + 32 }
    return c
}

fn is_space(c: int64): bool {
    return c == 32 || c == 9 || c == 10 || c == 13
}

// Case-insensitive woord-match. Retourneert index na woord, of -1.
fn match_word(buf: *int8, i: int64, n: int64, word: *int8, wl: int64): int64 {
    if i < 0 { return -1 }
    if i + wl > n { return -1 }
    let j = 0
    while j < wl {
        if lower(ch_at(buf, i + j)) != lower(ch_at(word, j)) { return -1 }
        j = j + 1
    }
    return i + wl
}

// Zoek byte c vanaf i. Retourneert -1 indien afwezig.
fn find_ch(buf: *int8, i: int64, n: int64, c: int64): int64 {
    let k = i
    while k < n {
        if ch_at(buf, k) == c { return k }
        k = k + 1
    }
    return -1
}

// Zoek de byte-combinatie ster-slash vanaf i (einde blokcomment).
// Ongesloten comment: return n (rest van dump overslaan, geen -1-OOB).
fn find_close_comment(buf: *int8, i: int64, n: int64): int64 {
    let k = i
    while k + 1 < n {
        if ch_at(buf, k) == 42 {
            if ch_at(buf, k + 1) == 47 { return k }
        }
        k = k + 1
    }
    return n
}

// Kopieer byte-range naar out vanaf op. Retourneert nieuwe op.
fn copy_range(src: *int8, a: int64, b: int64, out: *int8, op: int64): int64 {
    let k = a
    while k < b {
        ch_set(out, op, ch_at(src, k))
        op = op + 1
        k = k + 1
    }
    return op
}

// Kopieer NUL-string naar out vanaf op. Retourneert nieuwe op.
fn copy_str(src: *int8, out: *int8, op: int64): int64 {
    let k = 0
    while ch_at(src, k) != 0 {
        ch_set(out, op, ch_at(src, k))
        op = op + 1
        k = k + 1
    }
    return op
}

// MySQL-escape naar SQL-standaard. Seg = inhoud tussen enkele quotes.
// Backslash-escape omgezet volgens MySQL-semantiek. Retourneert nieuwe op.
fn conv_str_segment(seg: *int8, a: int64, b: int64, out: *int8, op: int64): int64 {
    let k = a
    while k < b {
        let c = ch_at(seg, k)
        if c == 92 && k + 1 < b {
            let e = ch_at(seg, k + 1)
            if e == 39 { op = copy_str("''", out, op) }
            else if e == 92 { ch_set(out, op, 92) op = op + 1 }
            else if e == 110 { ch_set(out, op, 10) op = op + 1 }
            else if e == 114 { ch_set(out, op, 13) op = op + 1 }
            else if e == 116 { ch_set(out, op, 9) op = op + 1 }
            else if e == 34 { ch_set(out, op, 34) op = op + 1 }
            else if e == 98 { ch_set(out, op, 8) op = op + 1 }
            else if e == 90 { ch_set(out, op, 26) op = op + 1 }
            else if e == 37 { ch_set(out, op, 37) op = op + 1 }
            else if e == 95 { ch_set(out, op, 95) op = op + 1 }
            else if e == 48 { ch_set(out, op, 0) op = op + 1 }
            else { ch_set(out, op, e) op = op + 1 }
            k = k + 2
            continue
        }
        ch_set(out, op, c)
        op = op + 1
        k = k + 1
    }
    return op
}

// Registreer tabelnaam [a..b) in g_tnames (NUL-gescheiden, slot 208 per naam).
fn reg_table(st: *int8, a: int64, b: int64) {
    if g_tn_count >= 400 { return }
    let len = b - a
    if len <= 0 { return }
    if len > 200 { return }
    let op = g_tn_count * 208
    let k = a
    while k < b {
        ch_set(g_tnames, op, ch_at(st, k))
        op = op + 1
        k = k + 1
    }
    ch_set(g_tnames, op, 0)
    g_tn_off[g_tn_count] = g_tn_count * 208
    g_tn_count = g_tn_count + 1
}

// Voer NDB-SQL uit (NUL-loos, lengte sql_len). 0 = OK, 1 = fout.
// In sql-out modus: schrijf naar g_fd i.p.v. executen.
fn exec_nsql(cur: *NdbCursor, conn: *NdbConnection, sql: *int8, sql_len: int64): int64 {
    if g_sql_out == 1 {
        __builtin_file_write_str(g_fd, sql)
        __builtin_file_write_str(g_fd, ";\n")
        return 0
    }
    let c = ndb_api_execute_simple(cur, sql, sql_len)
    if ndb_api_is_error(c) == true {
        g_errs = g_errs + 1
        if g_errs <= g_max_report {
            print_str("  SQL-FOUT: ")
            print_str(ndb_api_error_msg(conn))
            print_nl()
            print_str("  SQL: ")
            print_str(sql)
            print_nl()
        }
        return 1
    }
    return 0
}

// Map MySQL-type-token [i..i+tl) naar NDB-type in out vanaf op.
// width_is_one: TINYINT(1)-vorm wordt BOOLEAN. Retourneert aantal bytes.
fn map_type(buf: *int8, i: int64, tl: int64, width_is_one: bool, out: *int8, op: int64): int64 {
    let e = i + tl
    if tl == 3 {
        if match_word(buf, i, e, "int", 3) >= 0 { return copy_str("INTEGER", out, op) - op }
        if match_word(buf, i, e, "set", 3) >= 0 { return copy_str("TEXT", out, op) - op }
    }
    if tl == 4 {
        if match_word(buf, i, e, "bool", 4) >= 0 { return copy_str("BOOLEAN", out, op) - op }
        if match_word(buf, i, e, "char", 4) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "text", 4) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "enum", 4) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "date", 4) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "time", 4) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "year", 4) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "real", 4) >= 0 { return copy_str("FLOAT8", out, op) - op }
        if match_word(buf, i, e, "json", 4) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "blob", 4) >= 0 { return copy_str("BLOB", out, op) - op }
    }
    if tl == 5 {
        if match_word(buf, i, e, "float", 5) >= 0 { return copy_str("FLOAT4", out, op) - op }
    }
    if tl == 6 {
        if match_word(buf, i, e, "bigint", 6) >= 0 { return copy_str("BIGINT", out, op) - op }
        if match_word(buf, i, e, "double", 6) >= 0 { return copy_str("FLOAT8", out, op) - op }
        if match_word(buf, i, e, "binary", 6) >= 0 { return copy_str("BLOB", out, op) - op }
    }
    if tl == 7 {
        if match_word(buf, i, e, "tinyint", 7) >= 0 {
            if width_is_one { return copy_str("BOOLEAN", out, op) - op }
            return copy_str("INTEGER", out, op) - op
        }
        if match_word(buf, i, e, "integer", 7) >= 0 { return copy_str("INTEGER", out, op) - op }
        if match_word(buf, i, e, "decimal", 7) >= 0 { return copy_str("NUMERIC", out, op) - op }
        if match_word(buf, i, e, "numeric", 7) >= 0 { return copy_str("NUMERIC", out, op) - op }
        if match_word(buf, i, e, "varchar", 7) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "boolean", 7) >= 0 { return copy_str("BOOLEAN", out, op) - op }
    }
    if tl == 8 {
        if match_word(buf, i, e, "smallint", 8) >= 0 { return copy_str("INTEGER", out, op) - op }
        if match_word(buf, i, e, "datetime", 8) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "longtext", 8) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "tinytext", 8) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "tinyblob", 8) >= 0 { return copy_str("BLOB", out, op) - op }
        if match_word(buf, i, e, "longblob", 8) >= 0 { return copy_str("BLOB", out, op) - op }
    }
    if tl == 9 {
        if match_word(buf, i, e, "mediumint", 9) >= 0 { return copy_str("INTEGER", out, op) - op }
        if match_word(buf, i, e, "timestamp", 9) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "varbinary", 9) >= 0 { return copy_str("BLOB", out, op) - op }
    }
    if tl == 10 {
        if match_word(buf, i, e, "mediumtext", 10) >= 0 { return copy_str("TEXT", out, op) - op }
        if match_word(buf, i, e, "mediumblob", 10) >= 0 { return copy_str("BLOB", out, op) - op }
    }
    // onbekend type: TEXT als veiligste behoud
    return copy_str("TEXT", out, op) - op
}

// Herschrijf MySQL CREATE TABLE naar NDB-DDL. Retourneert lengte, of -1 bij parse-fout.
fn rewrite_create(st: *int8, n: int64, out: *int8): int64 {
    let i = 0
    let m = match_word(st, 0, n, "create", 6)
    if m < 0 { return -1 }
    i = m
    while i < n && is_space(ch_at(st, i)) { i = i + 1 }
    let m2 = match_word(st, i, n, "table", 5)
    if m2 < 0 { return -1 }
    i = m2
    while i < n && is_space(ch_at(st, i)) { i = i + 1 }
    if match_word(st, i, n, "if", 2) >= 0 {
        let mx = match_word(st, i, n, "if not exists", 13)
        if mx < 0 { return -1 }
        i = mx
        while i < n && is_space(ch_at(st, i)) { i = i + 1 }
    }
    let op = copy_str("CREATE TABLE IF NOT EXISTS ", out, 0)
    if ch_at(st, i) == 96 { i = i + 1 }
    let tn0 = i
    while i < n && (is_alnum_us(ch_at(st, i)) || ch_at(st, i) == 46) { i = i + 1 }
    let nm_end = i
    if ch_at(st, i) == 96 { i = i + 1 }
    let lastdot = -1
    let q = tn0
    while q < nm_end {
        if ch_at(st, q) == 46 { lastdot = q }
        q = q + 1
    }
    if lastdot >= 0 { tn0 = lastdot + 1 }
    reg_table(st, tn0, nm_end)
    let op2 = copy_range(st, tn0, nm_end, out, op)
    let w = copy_str(" (", out, op2)
    while i < n && is_space(ch_at(st, i)) { i = i + 1 }
    if ch_at(st, i) != 40 { return -1 }
    i = i + 1
    let first = true
    while i < n {
        while i < n && (is_space(ch_at(st, i)) || ch_at(st, i) == 44) { i = i + 1 }
        if i >= n { break }
        if ch_at(st, i) == 41 { break }
        let tc = 0
        if match_word(st, i, n, "primary", 7) >= 0 { tc = 1 }
        if match_word(st, i, n, "key", 3) >= 0 { tc = 1 }
        if match_word(st, i, n, "index", 5) >= 0 { tc = 1 }
        if match_word(st, i, n, "unique", 6) >= 0 { tc = 1 }
        if match_word(st, i, n, "constraint", 10) >= 0 { tc = 1 }
        if match_word(st, i, n, "foreign", 7) >= 0 { tc = 1 }
        if match_word(st, i, n, "fulltext", 8) >= 0 { tc = 1 }
        if match_word(st, i, n, "spatial", 7) >= 0 { tc = 1 }
        if match_word(st, i, n, "check", 5) >= 0 { tc = 1 }
        if match_word(st, i, n, "exclude", 7) >= 0 { tc = 1 }
        if tc == 1 {
            g_skip_idx = g_skip_idx + 1
            let d = 0
            while i < n {
                let c = ch_at(st, i)
                if c == 39 {
                    i = i + 1
                    while i < n && ch_at(st, i) != 39 { i = i + 1 }
                    i = i + 1
                    continue
                }
                if c == 40 { d = d + 1 }
                if c == 41 {
                    if d == 0 { break }
                    d = d - 1
                }
                if c == 44 && d == 0 { break }
                i = i + 1
            }
            continue
        }
        let cn0 = i
        if ch_at(st, i) == 96 {
            i = i + 1
            cn0 = i
            while i < n && ch_at(st, i) != 96 { i = i + 1 }
        } else {
            while i < n && is_alnum_us(ch_at(st, i)) { i = i + 1 }
        }
        let cn1 = i
        if ch_at(st, i) == 96 { i = i + 1 }
        while i < n && is_space(ch_at(st, i)) { i = i + 1 }
        let ty0 = i
        while i < n && is_alnum_us(ch_at(st, i)) { i = i + 1 }
        let ty1 = i
        while i < n && is_space(ch_at(st, i)) { i = i + 1 }
        if match_word(st, ty0, ty1, "double", 6) >= 0 {
            let mp = match_word(st, i, n, "precision", 9)
            if mp >= 0 {
                i = mp
                while i < n && is_space(ch_at(st, i)) { i = i + 1 }
            }
        }
        let width_is_one = false
        if ch_at(st, i) == 40 {
            let w0 = i + 1
            let d = 1
            i = i + 1
            while i < n && d > 0 {
                let c = ch_at(st, i)
                if c == 39 {
                    i = i + 1
                    while i < n && ch_at(st, i) != 39 { i = i + 1 }
                    i = i + 1
                    continue
                }
                if c == 40 { d = d + 1 }
                if c == 41 { d = d - 1 }
                i = i + 1
            }
            let v = 0
            let got = false
            let q2 = w0
            while q2 < i {
                let c2 = ch_at(st, q2)
                if c2 >= 48 && c2 <= 57 {
                    v = v * 10 + (c2 - 48)
                    got = true
                } else if got { break }
                q2 = q2 + 1
            }
            if got && v == 1 { width_is_one = true }
            while i < n && is_space(ch_at(st, i)) { i = i + 1 }
        }
        if first == false { w = copy_str(", ", out, w) }
        first = false
        w = copy_range(st, cn0, cn1, out, w)
        w = copy_str(" ", out, w)
        let mapped = map_type(st, ty0, ty1 - ty0, width_is_one, out, w)
        w = w + mapped
        let keep_nn = false
        let keep_pk = false
        let d2 = 0
        while i < n {
            let c = ch_at(st, i)
            if c == 44 && d2 == 0 { break }
            if c == 41 && d2 == 0 { break }
            if c == 39 {
                i = i + 1
                while i < n && ch_at(st, i) != 39 { i = i + 1 }
                i = i + 1
                continue
            }
            if is_space(c) { i = i + 1 }
            else if c == 40 { d2 = d2 + 1; i = i + 1 }
            else if c == 41 { d2 = d2 - 1; i = i + 1 }
            else {
                let w0 = i
                while i < n && is_alnum_us(ch_at(st, i)) { i = i + 1 }
                if i == w0 { i = i + 1 }
                else {
                    let we = i
                    if match_word(st, w0, we, "not", 3) >= 0 {
                        while i < n && is_space(ch_at(st, i)) { i = i + 1 }
                        if match_word(st, i, n, "null", 4) >= 0 {
                            keep_nn = true
                            i = i + 4
                        }
                        continue
                    }
                    if match_word(st, w0, we, "primary", 7) >= 0 {
                        while i < n && is_space(ch_at(st, i)) { i = i + 1 }
                        if match_word(st, i, n, "key", 3) >= 0 {
                            keep_pk = true
                            i = i + 3
                        }
                        continue
                    }
                    if match_word(st, w0, we, "default", 7) >= 0 {
                        while i < n && is_space(ch_at(st, i)) { i = i + 1 }
                        if i >= n { break }
                        let dc = ch_at(st, i)
                        if dc == 39 {
                            i = i + 1
                            while i < n && ch_at(st, i) != 39 { i = i + 1 }
                            i = i + 1
                        } else if dc == 40 {
                            let dd = 1
                            i = i + 1
                            while i < n && dd > 0 {
                                if ch_at(st, i) == 40 { dd = dd + 1 }
                                if ch_at(st, i) == 41 { dd = dd - 1 }
                                i = i + 1
                            }
                        } else {
                            if dc == 45 || dc == 43 { i = i + 1 }
                            while i < n && (is_alnum_us(ch_at(st, i)) || ch_at(st, i) == 46) { i = i + 1 }
                            while i < n && is_space(ch_at(st, i)) { i = i + 1 }
                            if i < n && ch_at(st, i) == 40 {
                                let dd = 1
                                i = i + 1
                                while i < n && dd > 0 {
                                    if ch_at(st, i) == 40 { dd = dd + 1 }
                                    if ch_at(st, i) == 41 { dd = dd - 1 }
                                    i = i + 1
                                }
                            }
                        }
                    }
                }
            }
        }
        if keep_nn == true { w = copy_str(" NOT NULL", out, w) }
        if keep_pk == true { w = copy_str(" PRIMARY KEY", out, w) }
    }
    return copy_str(")", out, w)
}

// Verwerk INSERT: stroop modifiers/backticks, converteer escapes, chunk multi-VALUES.
// Retourneert aantal tuples (rijen), of -1 bij parse-fout.
fn process_insert(st: *int8, n: int64, cur: *NdbCursor, conn: *NdbConnection, sql: *int8, sql_cap: int64, chunk: int64): int64 {
    let i = match_word(st, 0, n, "insert", 6)
    if i < 0 { return -1 }
    // modifiers strophen tot INTO
    let guard = 0
    let seen_into = false
    while i < n && guard < 10 {
        guard = guard + 1
        while i < n && is_space(ch_at(st, i)) { i = i + 1 }
        if match_word(st, i, n, "ignore", 6) >= 0 { i = i + 6; continue }
        if match_word(st, i, n, "low_priority", 12) >= 0 { i = i + 12; continue }
        if match_word(st, i, n, "delayed", 7) >= 0 { i = i + 7; continue }
        if match_word(st, i, n, "high_priority", 13) >= 0 { i = i + 13; continue }
        if match_word(st, i, n, "into", 4) >= 0 { i = i + 4; seen_into = true; break }
        break
    }
    if seen_into == false { return -1 }
    while i < n && is_space(ch_at(st, i)) { i = i + 1 }
    // zoek VALUES case-insensitief, quote-aware
    let k = i
    let ve = -1
    while k < n {
        if match_word(st, k, n, "values", 6) >= 0 { ve = k; break }
        let c = ch_at(st, k)
        if c == 39 || c == 34 || c == 96 {
            let qc = c
            k = k + 1
            while k < n {
                if ch_at(st, k) == 92 { k = k + 2; continue }
                if ch_at(st, k) == qc { break }
                k = k + 1
            }
        }
        k = k + 1
    }
    if ve < 0 { return -1 }
    let prefix_end = ve
    let values_start = ve + 6
    // prefix kopieren: INSERT INTO naam ( kolommen ) zonder backticks
    let op = copy_str("INSERT INTO ", sql, 0)
    let p = i
    while p < prefix_end {
        let c = ch_at(st, p)
        if c == 96 { p = p + 1; continue }
        ch_set(sql, op, c)
        op = op + 1
        p = p + 1
    }
    ch_set(sql, op, 32)
    op = op + 1
    op = copy_str("VALUES ", sql, op)
    let prefix_len = op
    // tuples parseren en per chunk executen
    let t = values_start
    let total = 0
    while t < n {
        while t < n && is_space(ch_at(st, t)) { t = t + 1 }
        if t >= n { break }
        let c = ch_at(st, t)
        if c == 59 { break }
        if c == 44 { t = t + 1; continue }
        if c != 40 { return -1 }
        // chunk van max [chunk] tuples
        let op2 = prefix_len
        let rows = 0
        let cursor = t
        while cursor < n && rows < chunk {
            while cursor < n && is_space(ch_at(st, cursor)) { cursor = cursor + 1 }
            if cursor >= n { break }
            let cc = ch_at(st, cursor)
            if cc == 59 { break }
            if cc == 44 { cursor = cursor + 1; continue }
            if cc != 40 { return -1 }
            // tuple kopieren: ( ... ) met escape-conversie van '...' inhoud
            if rows > 0 {
                ch_set(sql, op2, 44)
                op2 = op2 + 1
            }
            ch_set(sql, op2, 40)
            op2 = op2 + 1
            cursor = cursor + 1
            let depth = 1
            while cursor < n && depth > 0 {
                let tc2 = ch_at(st, cursor)
                if tc2 == 39 {
                    // string-inhoud: tot slot-quote (met backslash-escapes)
                    let s0 = cursor + 1
                    let s1 = s0
                    let closed = false
                    while s1 < n {
                        if ch_at(st, s1) == 92 { s1 = s1 + 2; continue }
                        if ch_at(st, s1) == 39 { closed = true; break }
                        s1 = s1 + 1
                    }
                    if closed == false { return -1 }
                    ch_set(sql, op2, 39)
                    op2 = op2 + 1
                    op2 = conv_str_segment(st, s0, s1, sql, op2)
                    ch_set(sql, op2, 39)
                    op2 = op2 + 1
                    cursor = s1 + 1
                    continue
                }
                if tc2 == 40 { depth = depth + 1 }
                if tc2 == 41 { depth = depth - 1 }
                ch_set(sql, op2, tc2)
                op2 = op2 + 1
                cursor = cursor + 1
            }
            rows = rows + 1
        }
        t = cursor
        // chunk executen
        ch_set(sql, op2, 0)
        if exec_nsql(cur, conn, sql, op2) != 0 {
            // fout al geteld door exec_nsql
        }
        g_rows = g_rows + rows
        total = total + rows
    }
    return total
}

// Zoek einde van SQL-statement: ; buiten quotes/comments. Retourneert index van ; of n.
fn find_stmt_end(buf: *int8, i: int64, n: int64): int64 {
    let k = i
    while k < n {
        let c = ch_at(buf, k)
        if c == 45 && ch_at(buf, k + 1) == 45 {
            while k < n && ch_at(buf, k) != 10 { k = k + 1 }
            continue
        }
        if c == 47 && ch_at(buf, k + 1) == 42 {
            k = find_close_comment(buf, k, n)
            continue
        }
        if c == 35 {
            while k < n && ch_at(buf, k) != 10 { k = k + 1 }
            continue
        }
        if c == 39 || c == 34 || c == 96 {
            let qc = c
            k = k + 1
            while k < n {
                if ch_at(buf, k) == 92 { k = k + 2; continue }
                if ch_at(buf, k) == qc { break }
                k = k + 1
            }
            k = k + 1
            continue
        }
        if c == 59 { return k }
        k = k + 1
    }
    return n
}

// Parse decimale argv-string naar int64 (geen negative-overflow bescherming nodig voor chunk/mr).
fn parse_i64(s: *int8): int64 {
    let v: int64 = 0
    let i = 0
    let started = false
    while true {
        let c = ch_at(s, i)
        if c == 0 { break }
        if is_space(c) && started == false { i = i + 1; continue }
        if c >= 48 && c <= 57 {
            v = v * 10 + (c - 48)
            started = true
        }
        i = i + 1
    }
    return v
}

// Verwerk één statement: dispatch op eerste woord, skip-lijst, counters.
fn exec_stmt(stmt: *int8, sn: int64, cur: *NdbCursor, conn: *NdbConnection, sql: *int8, sql_cap: int64, chunk: int64, out: *int8, out_cap: int64): int64 {
    let i = 0
    while i < sn && is_space(ch_at(stmt, i)) { i = i + 1 }
    if i >= sn { return 0 }
    // skip-lijst
    if match_word(stmt, i, sn, "lock tables", 11) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "unlock tables", 13) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "set ", 4) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i,  sn, "use ", 4) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "truncate", 8) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "delimiter", 9) >= 0 { g_skip_other = 1 + g_skip_other; return 0 }
    if match_word(stmt, i, sn, "create database", 16) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "drop database", 14) >= 0 { g_skip_other = g_skip_other + 1; return  0 }
    if match_word(stmt, i, sn, "alter table", 11) >= 0 { g_skip_idx = g_skip_idx + 1; return 0 }
    if match_word(stmt, i, sn, "create index", 12) >= 0 { g_skip_idx = g_skip_idx + 1; return 0 }
    if match_word(stmt, i, sn, "drop index", 10) >=  0 { g_skip_idx = g_skip_idx + 1; return 0 }
    if match_word(stmt, i, sn, "create view", 11) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt,  i, sn, "create trigger", 14) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "create procedure", 16) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "create function", 15) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "create temporary", 16) >= 0 { g_skip_other = g_skip_other + 1; return 0 }
    if match_word(stmt, i, sn, "insert", 6) >= 0 {
        let r = process_insert(stmt, sn, cur, conn, sql, sql_cap, chunk)
        if r < 0 {
            g_errs = g_errs + 1
            if g_errs <= g_max_report {
                print_str("FOUT insert parse")
                print_nl()
            }
        }
        return r
    }
    if match_word(stmt, i, sn, "create table", 12) >= 0 {
        let w = rewrite_create(stmt, sn, out)
        if w < 0 {
            g_errs = g_errs + 1
            if g_errs <= g_max_report {
                print_str("FOUT create parse")
                print_nl()
            }
            return -1
        }
        ch_set(out, w, 0)
        return exec_nsql(cur, conn, out, w)
    }
    if match_word(stmt, i, sn, "delete from", 11) >= 0 {
        // DELETE FROM t: stryip backticks
        let w = copy_str("DELETE FROM ", out, 0)
        let p = i + 11
        while p < sn {
            let c = ch_at(stmt, p)
            if c == 96 { p = p + 1; continue }
            ch_set(out, w, c)
            w = w + 1
            p = p + 1
        }
        ch_set(out, w, 0)
        return exec_nsql(cur, conn, out, w)
    }
    // default: onbekend statement overslaan
    g_skip_other = g_skip_other + 1
    return 0
}

fn main(): int64 {
    if nc_argc() < 3 {
        print_str("gebruik: mysql2ndb dump.sql target.ndb [chunk] [max_report]")
        print_nl()
        return 1
    }
    let dump_path = nc_argv(1)
    let ndb_path = nc_argv(2)
    let chunk = 1000
    let mr = 10
    if nc_argc() >= 4 { chunk = parse_i64(nc_argv(3)) }
    if nc_argc() >= 5 { mr = parse_i64(nc_argv(4)) }
    if chunk < 1 { chunk = 1 }
    if chunk > 100000 { chunk = 100000 }
    g_max_report = mr
    // sql-out modus: doel eindigt op .sql -> herschreven NDB-SQL wegschrijven
    let lp = nc_strlen(ndb_path)
    if lp >= 4 {
        if ch_at(ndb_path, lp - 4) == 46 && ch_at(ndb_path, lp - 3) == 115 && ch_at(ndb_path, lp - 2) == 113 && ch_at(ndb_path, lp - 1) == 108 {
            g_sql_out = 1
            g_fd = __builtin_file_open_write(ndb_path)
            if g_fd < 0 {
                print_str("kan sql-out niet openen")
                print_nl()
                return 2
            }
        }
    }
    if __builtin_file_exists(dump_path) == 0 {
        print_str("dump niet gevonden")
        print_nl()
        return 2
    }
    let src = __builtin_file_read_all(dump_path)
    let n = nc_strlen(src)
    if n <= 0 {
        print_str("dump leeg")
        print_nl()
        return 2
    }
    let t0 = __builtin_time_now_ns()
    // tabel-register alloceren vóór eerste gebruik (reg_table)
    g_tnames = noodle_alloc(400 * 208) as *int8
    g_tn_off = noodle_alloc(400 * 8) as *int64
    let conn = ndb_api_connect_memory()
    let cur = ndb_api_cursor(conn)
    let sql_cap = 8388608
    let sql = noodle_alloc(sql_cap) as *int8
    let stmt = noodle_alloc(n + 16) as *int8
    let out = noodle_alloc(n + 64) as *int8
    let done = 0
    let i = 0
    while i < n {
        while i < n && is_space(ch_at(src, i)) { i = i + 1 }
        if i >= n { break }
        if ch_at(src, i) == 45 && ch_at(src, i + 1) == 45 {
            while i < n && ch_at(src, i) != 10 { i = i + 1 }
            continue
        }
        if ch_at(src, i) == 47 && ch_at(src, i + 1) == 42 {
            i = find_close_comment(src, i, n)
            continue
        }
        if ch_at(src, i) == 35 {
            while i < n && ch_at(src, i) != 10 { i = i + 1 }
            continue
        }
        let end = find_stmt_end(src, i, n)
        let sn = end - i
        if sn <= 0 { i = end + 1; continue }
        let p = i
        let q = 0
        while p < end {
            ch_set(stmt, q, ch_at(src, p))
            q = q + 1
            p = p + 1
        }
        exec_stmt(stmt, q, cur, conn, sql, sql_cap, chunk, out, n + 64)
        done = done + 1
        i = end + 1
    }
    let t1 = __builtin_time_now_ns()
    if g_sql_out == 1 {
        __builtin_file_close(g_fd)
        print_str("NDB-SQL script geschreven: statements=")
        print_int(done)
        print_str(" rijen=")
        print_int(g_rows)
        print_str(" fouten=")
        print_int(g_errs)
        print_nl()
        if g_errs > 0 { return 4 }
        return 0
    }
    let save_ok = ndb_api_save(conn, ndb_path, nc_strlen(ndb_path))
    if save_ok != 0 {
        print_str("SAVE MISLUKT")
        print_nl()
        return 3
    }
    print_str("geimporteerd: statements=")
    print_int(done)
    print_str(" rijen=")
    print_int(g_rows)
    print_str(" tabellen=")
    print_int(g_tn_count)
    print_str(" skip_idx=")
    print_int(g_skip_idx)
    print_str(" skip_other=")
    print_int(g_skip_other)
    print_str(" fouten=")
    print_int(g_errs)
    print_str(" ms=")
    print_int((t1 - t0) / 1000000)
    print_nl()
    if g_errs > 0 { return 4 }
    return 0
}
