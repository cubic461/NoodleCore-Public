// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// noodledb_sql_persist.nc - NoodleDB Disk Persistence API (NC-native)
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
extern fn ndb_file_rename(old_path: int64, new_path: int64) -> int64  // internal-ref: atomic checkpoint save

// internal-ref: TENSOR runtime (noodledb_tensor.c)
extern fn ndb_tensor_numel(t: int64) -> int64
extern fn ndb_tensor_ndim(t: int64) -> int64
extern fn ndb_tensor_to_text(t: int64, buf: *int8, buf_len: int64) -> int64
extern fn ndb_tensor_parse_literal(text: *int8, text_len: int64) -> int64

// internal-ref ronde 3: c128 stensors in TENSOR-kolommen (noodledb_stensor.c)
extern fn ndb_stensor_is_c128(t: int64) -> int64
extern fn ndb_stensor_numel(t: int64) -> int64
extern fn ndb_stensor_ndim(t: int64) -> int64
extern fn ndb_stensor_to_text(t: int64, buf: *int8, buf_len: int64) -> int64
extern fn ndb_stensor_parse_c128(text: *int8, text_len: int64) -> int64

// internal-ref ronde 3: bevat de tensor-text complexe elementen ("2i"/"3.5j" na
// cijfer)? Zelfde heuristic als ndb_strdup_if_text — bepaalt c128 vs f64 parse.
fn ndb_persist_text_is_complex(tbuf: int64, tlen: int64) -> int64 {
    let k: int64 = 0
    while k < tlen {
        let ch: int64 = ndb_byte_get(tbuf, k)
        if ch == 105 || ch == 106 {
            if k > 0 {
                let prev: int64 = ndb_byte_get(tbuf, k - 1)
                let is_num: int64 = 0
                if prev >= 48 && prev <= 57 { is_num = 1 }
                if prev == 46 { is_num = 1 }
                if is_num == 1 { return 1 }
            }
        }
        k = k + 1
    }
    return 0
}

// File skip helper (reads and discards len bytes)
extern fn ndb_file_skip_bytes(handle: int64, len: int64) -> int64

// Struct field offsets (int64 indices)
// SqlDatabase: tables=0, num_tables=1, max_tables=2, path=3
// SqlTable: name=0, name_len=1, columns=2, num_columns=3, num_rows=4,
//           first_row=5, last_row=6, next_rowid=7, pk_column=8
// SqlRow: rowid=0, data=1, num_cols=2, next=3
// SqlColumn: name=0, name_len=1, type_id=2, constraints=3, default_value=4,
//            is_primary_key=5, is_unique=6, is_not_null=7, is_autoincrement=8
let NDB_SQL_TYPE_TEXT: int64 = 2
// internal-ref: BLOB-cellen leven in-memory als canonieke "\xHEX"-tekst-cel
// (internal-ref-canon, NUL-terminiert) — zelfde persist-vorm als TEXT nodig,
// anders schrijft de save de raw pointer weg (dangling bij herlaad).
let NDB_SQL_TYPE_BLOB: int64 = 4

// Helper: read SqlTable field
fn ndb_tbl_get(table_ptr: int64, idx: int64) -> int64 {
    return ndb_arr_get(table_ptr as *int64, idx)
}

// Helper: write SqlTable field
fn ndb_tbl_set(table_ptr: int64, idx: int64, val: int64) -> void {
    ndb_arr_set(table_ptr as *int64, idx, val)
}

// internal-ref: hex-digit waarde (0-15); -1 = geen hex-digit.
fn ndb_persist_hexval(c: int64) -> int64 {
    if c >= 48 && c <= 57 { return c - 48 }       // 0-9
    if c >= 97 && c <= 102 { return c - 87 }      // a-f
    if c >= 65 && c <= 70 { return c - 55 }       // A-F
    return 0 - 1
}

// internal-ref: is cel een canonieke "\x<hex>"-BLOB-cel? (spiegel van
// ndb839_is_hex in de executor — die is non-pub (internal-ref), dus
// self-contained kopie hier; canon = backslash + x + 2n lowercase-hex.)
// internal-ref r2: C-hotpath (ndb1288_is_hexcanon) — NC per-byte scan van de
// volledige string was de tweede write-rem (171 MB/s meting 10 okt).
extern fn ndb1288_is_hexcanon(s: *int8) -> int64
fn ndb_persist_is_hexcanon(s: int64) -> int64 {
    if s == 0 { return 0 }
    return ndb1288_is_hexcanon(s as *int8)
}

// internal-ref: NDB3-marker — raw byte-lengte met marker-bit; negatieve
// waarde = letterlijke tekst-cel (geen canon), lengte = -v - 1.
fn ndb_persist_blob_len_marker(raw_len: int64) -> int64 {
    return (raw_len << 1) | 1
}

fn ndb_persist_blob_marker_literal(slen: int64) -> int64 {
    return 0 - slen - 1
}

// internal-ref: canonieke cel -> raw bytes (verse alloc, caller free't).
// Retourneert ptr; *out_len krijgt de byte-lengte.
// internal-ref r2: C-hotpath (ndb1288_hex_decode) — de NC per-byte loop haalde
// ~124 MB/s en hield de write-arm op 90 MB/s (meting 10 okt).
extern fn ndb1288_hex_decode(s: *int8, out_buf: *int8, max_out: int64) -> int64

// internal-ref r3: gefuseerde canon-validate + decode in C — EEN pass i.p.v.
// de r2/r2b-keten (is_hexcanon + nc_strlen + hex_decode = ~3x volledige
// scan). Retour >= 0: blen (canon bewezen, out_buf gevuld); -1: geen canon.
extern fn ndb1288_decode_canon(s: *int8, out_buf: *int8, max_out: int64) -> int64
fn ndb_persist_hex_to_bytes(s: int64, out_len: int64) -> int64 {
    let n: int64 = nc_strlen(s as *int8)
    let blen: int64 = (n - 2) >> 1
    let dst: int64 = 0
    if blen > 0 {
        dst = noodle_alloc(blen)
        let dummy: int64 = ndb1288_hex_decode(s as *int8, dst as *int8, blen)
        dummy = dummy + 0
    }
    if out_len != 0 {
        ndb_arr_set(out_len as *int64, 0, blen)
    }
    return dst
}

// internal-ref: raw bytes -> canonieke "\x<hex>"-cel (verse alloc; spiegel
// van ndb839_render_hex — lowercase hex, NUL-getermineerd).
// internal-ref r2: C-hotpath (ndb1288_hex_encode).
extern fn ndb1288_hex_encode(b: *int8, blen: int64, out_buf: *int8) -> int64
fn ndb_persist_bytes_to_hex(b: int64, blen: int64) -> int64 {
    let dst: int64 = noodle_alloc(blen * 2 + 3)
    let dummy: int64 = ndb1288_hex_encode(b as *int8, blen, dst as *int8)
    dummy = dummy + 0
    return dst
}

// internal-ref BEVINDING 4: save was niet-atomair ("wb" truncteert de oude
// .ndv vóórdat de nieuwe compleet is). kill -9 midden in een auto-checkpoint
// liet een half geschreven .ndb achter terwijl de WAL al getruncteerd was
// => dataverlies. Nieuwe flow: save naar <path>.tmp, fsync, atomisch rename.
// De oude ndb_persist_save_nc blijft bestaan als intern schrijf-naar-pad.
// internal-ref: is deze tabel (raw SqlTable ptr) een derived-table temp?
// Naam = "__ndbtmp" + <serial> (v3; min 8 bytes). Byte-check i.p.v. strcmp —
// persist draait buiten de executor-module en heeft de struct niet.
fn ndb_persist_is_tmp220(tbl_raw: int64) -> int64 {
    if tbl_raw == 0 { return 0 }
    let name_ptr: int64 = ndb_tbl_get(tbl_raw, 0)
    let name_len: int64 = ndb_tbl_get(tbl_raw, 1)
    if name_ptr == 0 || name_len < 8 { return 0 }
    // "__ndbtmp" (8-byte prefix, v3: serial-suffix)
    if ndb_byte_get(name_ptr, 0) != 95 { return 0 }   // _
    if ndb_byte_get(name_ptr, 1) != 95 { return 0 }   // _
    if ndb_byte_get(name_ptr, 2) != 110 { return 0 }  // n
    if ndb_byte_get(name_ptr, 3) != 100 { return 0 }  // d
    if ndb_byte_get(name_ptr, 4) != 98 { return 0 }   // b
    if ndb_byte_get(name_ptr, 5) != 116 { return 0 }  // t
    if ndb_byte_get(name_ptr, 6) != 109 { return 0 }  // m
    if ndb_byte_get(name_ptr, 7) != 112 { return 0 }  // p
    return 1
}

// internal-ref: save_to_nc met optionele checkpoint-trailer. ckpt_epoch < 0 =
// legacy-gedrag (geen trailer). De trailer landt ná de rij-data en vóór de
// fsync, zodat data+markering samen durabel worden; rename blijft atomair.
fn ndb_persist_save_to_nc(db: int64, path: int64) -> int64 {
    return ndb_persist_save_to_full_nc(db, path, 0 - 1, 0 - 1)
}

fn ndb_persist_save_to_full_nc(db: int64, path: int64, ckpt_epoch: int64, ckpt_offset: int64) -> int64 {
    let f: int64 = ndb_file_open(path, 2)  // "wb"
    if f == 0 { return 0 - 1 }

    // Header: "NDB3" + num_tables
    // (NDB2 = NDB1 + null_mask per rij — internal-ref follow-up;
    //  NDB3 = NDB2 + binary BLOB-celopslag — internal-ref: BLOB-cellen
    //  persisten als raw bytes i.p.v. \xHEX-tekst: halve byte-stroom,
    //  geen decode bij load. Load leest NDB1/NDB2/NDB3.)
    let magic_buf: int64 = noodle_alloc(8)
    ndb_byte_set(magic_buf, 0, 78)   // N
    ndb_byte_set(magic_buf, 1, 68)   // D
    ndb_byte_set(magic_buf, 2, 66)   // B
    ndb_byte_set(magic_buf, 3, 51)   // 3
    ndb_file_write_bytes(f, magic_buf, 4)
    let tables_ptr: int64 = ndb_arr_get(db as *int64, 0)  // db.tables
    let nt: int64 = ndb_arr_get(db as *int64, 1)           // db.num_tables
    // internal-ref: derived-table temp-tabellen ("__ndbtmp_220" + digit) NIET
    // persistenteren — ze zijn exec-scoped kunstwerk, geen user-data.
    let nt_real: int64 = 0
    let tci: int64 = 0
    while tci < nt {
        let tcp: int64 = ndb_ptr_add_bytes(tables_ptr, tci * 72)
        if ndb_persist_is_tmp220(tcp) == 0 {
            nt_real = nt_real + 1
        }
        tci = tci + 1
    }
    ndb_file_write_i64(f, nt_real)
    // Per table (SqlTable = 9 int64 = 72 bytes)
    let tbl_size: int64 = 72
    let ti: int64 = 0
    while ti < nt {
        let tp: int64 = ndb_ptr_add_bytes(tables_ptr, ti * tbl_size)
        // internal-ref: skip temp-tabellen (count hierboven is al gecorrigeerd)
        if ndb_persist_is_tmp220(tp) == 1 {
            ti = ti + 1
            continue
        }
        // name
        let name_len: int64 = ndb_tbl_get(tp, 1)
        let name_ptr: int64 = ndb_tbl_get(tp, 0)
        ndb_file_write_i64(f, name_len)
        if name_len > 0 {
            ndb_file_write_bytes(f, name_ptr, name_len)
        }
        // metadata
        let num_cols: int64 = ndb_tbl_get(tp, 3)
        ndb_file_write_i64(f, num_cols)
        ndb_file_write_i64(f, ndb_tbl_get(tp, 4))  // num_rows
        ndb_file_write_i64(f, ndb_tbl_get(tp, 7))  // next_rowid
        ndb_file_write_i64(f, ndb_tbl_get(tp, 8))  // pk_column
        // columns (SqlColumn = 9 int64 = 72 bytes)
        let cols_ptr: int64 = ndb_tbl_get(tp, 2)
        let col_size: int64 = 72
        let ci: int64 = 0
        while ci < num_cols {
            let cp: int64 = ndb_ptr_add_bytes(cols_ptr, ci * col_size)
            let cnlen: int64 = ndb_arr_get(cp as *int64, 1)  // name_len
            let cnptr: int64 = ndb_arr_get(cp as *int64, 0)  // name
            ndb_file_write_i64(f, cnlen)
            if cnlen > 0 {
                ndb_file_write_bytes(f, cnptr, cnlen)
            }
            ndb_file_write_i64(f, ndb_arr_get(cp as *int64, 2))  // type_id
            // internal-ref: default_value kan nu een string-ptr zijn
            // (CONSTR_DEF_STR=512) — heap-ptrs zijn NIET serialiseerbaar
            // als i64 (dangling na reload). Formaat-behoudende keuze:
            // bit 512 strippen + waarde 0 wegschrijven (string-default
            // overleeft reload niet — zelfde als pre-internal-ref; uuid/now-bits
            // 128/256 zijn pure bits en persisteren wél).
            let noo590_constr: int64 = ndb_arr_get(cp as *int64, 3)
            let noo590_dval: int64 = ndb_arr_get(cp as *int64, 4)
            if (noo590_constr & 512) != 0 {
                ndb_file_write_i64(f, noo590_constr & (0 - 513))  // 512-bit eraf
                ndb_file_write_i64(f, 0)
            } else {
                ndb_file_write_i64(f, noo590_constr)
                ndb_file_write_i64(f, noo590_dval)  // default_value
            }
            ndb_file_write_i64(f, ndb_arr_get(cp as *int64, 5))  // is_primary_key
            ndb_file_write_i64(f, ndb_arr_get(cp as *int64, 6))  // is_unique
            ndb_file_write_i64(f, ndb_arr_get(cp as *int64, 7))  // is_not_null
            ndb_file_write_i64(f, ndb_arr_get(cp as *int64, 8))  // is_autoincrement
            ci = ci + 1
        }
        // rows (SqlRow = 4 int64 = 32 bytes, linked list via .next)
        let row_size: int64 = 32
        let row_ptr: int64 = ndb_tbl_get(tp, 5)  // first_row
        while row_ptr != 0 {
            let rid: int64 = ndb_arr_get(row_ptr as *int64, 0)  // rowid
            let data_ptr: int64 = ndb_arr_get(row_ptr as *int64, 1)  // data
            ndb_file_write_i64(f, rid)
            // data array
            let di: int64 = 0
            while di < num_cols {
                let val: int64 = ndb_arr_get(data_ptr as *int64, di)
                ndb_file_write_i64(f, val)
                // TEXT column: write string data
                let cp: *int64 = ndb_ptr_add_bytes(cols_ptr, di * col_size)
                let type_id: int64 = ndb_arr_get(cp as *int64, 2)
                // internal-ref: timestamptz-kolommen (type 18) bewaren hun
                // stamps eveneens als TEXT-pointers — dezelfde string-
                // persist. Voorheen viel type 18 door naar de raw-i64-
                // tak: bij herlaad stond het ADRES in de cel (latent
                // corruptie-pad; gefixt samen met de pres-bits).
                // internal-ref: array-kolommen (19-23) zijn tekst-cellen
                // ({10,20}-render, pointer) — zelfde string-persist als
                // TEXT/18, anders schrijft de save het ADRES weg en staat
                // bij herlaad een raw pointer in de cel (internal-ref-klasse).
                // internal-ref: BLOB (4) gaat in NDB3 naar de BINARY-tak
                // hieronder (raw bytes i.p.v. \xHEX-tekst) — de oude
                // \xHEX-persist van internal-ref blijft leesbaar via de
                // NDB2-load-tak (auto-detect op magic).
                if type_id == NDB_SQL_TYPE_BLOB {
                    // internal-ref binary BLOB-celopslag: canonieke cel ->
                    // hex-decode -> raw bytes. Niet-canonieke BLOB-cel
                    // (bijv. escape-vorm van vóór canonisatie): legacy-
                    // marker (negatieve len) + letterlijke tekst-bytes.
                    // internal-ref r3: EEN gefuseerde C-pass (ndb1288_decode_canon)
                    // valideert canon EN decodeert tegelijk — de r2/r2b-vorm
                    // (is_hexcanon + nc_strlen + hex_decode met elk eigen
                    // strlen) scannde de cel ~3x en hield write op 162,5 MB/s.
                    if val != 0 {
                        let slen_r3: int64 = nc_strlen(val as *int8)
                        let blen_r3: int64 = (slen_r3 - 2) >> 1
                        if slen_r3 >= 4 && (slen_r3 - 2) % 2 == 0 && blen_r3 > 0 {
                            let bptr: int64 = noodle_alloc(blen_r3)
                            let dlen: int64 = ndb1288_decode_canon(val as *int8, bptr as *int8, blen_r3)
                            if dlen >= 0 {
                                ndb_file_write_i64(f, ndb_persist_blob_len_marker(dlen))
                                ndb_file_write_bytes(f, bptr, dlen)
                            } else {
                                // geen canon: legacy-marker + letterlijke tekst
                                ndb_file_write_i64(f, ndb_persist_blob_marker_literal(slen_r3))
                                ndb_file_write_bytes(f, val, slen_r3)
                            }
                            noodle_free(bptr)
                        } else {
                            // lege cel (\x zonder paren) of degenerate: legacy
                            ndb_file_write_i64(f, ndb_persist_blob_marker_literal(slen_r3))
                            if slen_r3 > 0 {
                                ndb_file_write_bytes(f, val, slen_r3)
                            }
                        }
                    } else {
                        ndb_file_write_i64(f, 0)  // NULL-BLOB-cel
                    }
                } else {
                    if (type_id == NDB_SQL_TYPE_TEXT || type_id == 18
                        || (type_id >= 19 && type_id <= 23)) && val != 0 {
                        let slen: int64 = nc_strlen(val as *int8)
                        ndb_file_write_i64(f, slen)
                        if slen > 0 {
                            ndb_file_write_bytes(f, val, slen)
                        }
                    } else {
                    // internal-ref: TENSOR — persist as nested-bracket text, re-parse on load.
                    // (VECTOR type 7 remains raw-pointer = not persisted; see follow-up.)
                    if type_id == 8 && val != 0 {
                        // internal-ref ronde 3: c128 stensor -> eigen cap (2 doubles
                        // per element, "re+imi" vorm) en eigen to_text.
                        let is128: int64 = ndb_stensor_is_c128(val)
                        if is128 == 1 {
                            let tn: int64 = ndb_stensor_numel(val)
                            let tnd: int64 = ndb_stensor_ndim(val)
                            // per element: 2x "%.6f" + '+'+'i' + komma ~ 44 chars
                            let cap: int64 = tnd * 2 + tn * 44 + 64
                            let tbuf: int64 = noodle_alloc(cap)
                            let tlen: int64 = ndb_stensor_to_text(val, tbuf as *int8, cap)
                            if tlen > 0 {
                                ndb_file_write_i64(f, tlen)
                                ndb_file_write_bytes(f, tbuf, tlen)
                            } else {
                                ndb_file_write_i64(f, 0)
                            }
                            noodle_free(tbuf)
                        } else {
                        let tn: int64 = ndb_tensor_numel(val)
                        let tnd: int64 = ndb_tensor_ndim(val)
                        // cap: each value <= "-1.234567e-308" ~ 22 chars worst case
                        // ("%.6f" writes more for huge exponents; 32/elt is safe)
                        let cap: int64 = tnd * 2 + tn * 32 + 64
                        let tbuf: int64 = noodle_alloc(cap)
                        let tlen: int64 = ndb_tensor_to_text(val, tbuf as *int8, cap)
                        if tlen > 0 {
                            ndb_file_write_i64(f, tlen)
                            ndb_file_write_bytes(f, tbuf, tlen)
                        } else {
                            // to_text failed — write a 0-length marker (NOT an extra
                            // marker i64: load reads exactly one tlen per TENSOR cell)
                            ndb_file_write_i64(f, 0)
                        }
                        noodle_free(tbuf)
                        }
                    } else {
                        ndb_file_write_i64(f, 0)
                    }
                    }
                }
                di = di + 1
            }
            // internal-ref follow-up (NDB2): null_mask na de kolomwaarden van de rij
            ndb_file_write_i64(f, ndb_arr_get(row_ptr as *int64, 7))  // null_mask
            row_ptr = ndb_arr_get(row_ptr as *int64, 3)  // next
        }
        ti = ti + 1
    }
    // internal-ref: checkpoint-trailer alléén bij geldige epoche (>= 0)
    if ckpt_epoch >= 0 {
        ndb_persist_write_ckpt_trailer(f, ckpt_epoch, ckpt_offset)
    }
    ndb_file_sync(f)
    ndb_file_close(f)
    return 0
}

// internal-ref follow-up: rij-loop met NULL-mask schrijf (gedeeld door NDB2 save).
// Schrijft na de kolomwaarden van één rij het int64 null_mask (index 7).

// internal-ref: atomische save — public entry. Schrijft naar <path>.tmp,
// fsync, rename naar <path> (atomisch op POSIX). Crash midden in de
// save laat de OUDE .ndb intact; de .tmp is dan garbage maar wordt
// bij de volgende save overschreven.
pub fn ndb_persist_save_nc(db: int64, path: int64) -> int64 {
    let plen: int64 = nc_strlen(path as *int8)
    if plen <= 0 || plen > 480 { return 0 - 2 }
    let tmp_path: int64 = noodle_alloc(plen + 5)
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(tmp_path, i, ndb_byte_get(path, i))
        i = i + 1
    }
    // ".tmp" = 46 116 109 112
    ndb_byte_set(tmp_path, plen, 46)
    ndb_byte_set(tmp_path, plen + 1, 116)
    ndb_byte_set(tmp_path, plen + 2, 109)
    ndb_byte_set(tmp_path, plen + 3, 112)
    ndb_byte_set(tmp_path, plen + 4, 0)
    let rc: int64 = ndb_persist_save_to_nc(db, tmp_path)
    if rc != 0 {
        noodle_free(tmp_path)
        return rc
    } else {
        // niets — ga door naar rename
    }
    let rr: int64 = ndb_file_rename(tmp_path, path)
    noodle_free(tmp_path)
    if rr != 0 { return 0 - 3 }
    return 0
}

// internal-ref: checkpoint-save met WAL-trailer. De trailer (28 bytes, achteraan
// het .ndb-bestand) legt vast tot-en-met welke WAL-offset de gesnapshotte
// data reikt: magic NDCK(4) + versie(8) + wal_epoch(8) + wal_offset(8).
// Recovery leest de trailer en replayt alléén records strikt ná die offset
// (zelfde WAL-epoche) — een crash tussen de durable save en de WAL-truncate
// (het internal-ref laag-B-venster) dupliceert dan nooit meer rijen.
let NDB_CKPT_MAGIC_0: int64 = 78   // N
let NDB_CKPT_MAGIC_1: int64 = 68   // D
let NDB_CKPT_MAGIC_2: int64 = 67   // C
let NDB_CKPT_MAGIC_3: int64 = 75   // K
let NDB_CKPT_VERSION: int64 = 1

// Trailer-toestand van de laatst GElaadde db (owner-module patroon, vgl.
// internal-ref): -1 = geen trailer gevonden (legacy-bestand of vers bestand).
let g_persist_ckpt_wal_epoch: int64 = 0 - 1
let g_persist_ckpt_wal_offset: int64 = 0 - 1

pub fn ndb_persist_ckpt_trailer_epoch() -> int64 {
    return g_persist_ckpt_wal_epoch
}

pub fn ndb_persist_ckpt_trailer_offset() -> int64 {
    return g_persist_ckpt_wal_offset
}

// Magic-bytes als proces-global scratch (4 bytes, eenmalig).
let g_persist_trailer_buf: int64 = 0
fn ndb_persist_trailer_bytes() -> int64 {
    if g_persist_trailer_buf == 0 {
        g_persist_trailer_buf = noodle_alloc(4)
        ndb_byte_set(g_persist_trailer_buf, 0, NDB_CKPT_MAGIC_0)
        ndb_byte_set(g_persist_trailer_buf, 1, NDB_CKPT_MAGIC_1)
        ndb_byte_set(g_persist_trailer_buf, 2, NDB_CKPT_MAGIC_2)
        ndb_byte_set(g_persist_trailer_buf, 3, NDB_CKPT_MAGIC_3)
    }
    return g_persist_trailer_buf
}

// Trailer schrijven op de huidige schrijfpositie (direct na de datablob,
// vóór de fsync — dan landen data en offset-markering atomisch samen).
fn ndb_persist_write_ckpt_trailer(f: int64, wal_epoch: int64, wal_offset: int64) -> int64 {
    ndb_file_write_bytes(f, ndb_persist_trailer_bytes(), 4)
    ndb_file_write_i64(f, NDB_CKPT_VERSION)
    ndb_file_write_i64(f, wal_epoch)
    ndb_file_write_i64(f, wal_offset)
    return 0
}

// internal-ref: atomaire checkpoint-save mét trailer. Zelfde .tmp+fsync+rename
// contract als ndb_persist_save_nc; wal_epoch < 0 = zonder trailer (legacy).
pub fn ndb_persist_save_ckpt_nc(db: int64, path: int64, wal_epoch: int64, wal_offset: int64) -> int64 {
    let plen: int64 = nc_strlen(path as *int8)
    if plen <= 0 || plen > 480 { return 0 - 2 }
    let tmp_path: int64 = noodle_alloc(plen + 5)
    let i: int64 = 0
    while i < plen {
        ndb_byte_set(tmp_path, i, ndb_byte_get(path, i))
        i = i + 1
    }
    // ".tmp" = 46 116 109 112
    ndb_byte_set(tmp_path, plen, 46)
    ndb_byte_set(tmp_path, plen + 1, 116)
    ndb_byte_set(tmp_path, plen + 2, 109)
    ndb_byte_set(tmp_path, plen + 3, 112)
    ndb_byte_set(tmp_path, plen + 4, 0)
    let rc: int64 = ndb_persist_save_to_full_nc(db, tmp_path, wal_epoch, wal_offset)
    if rc != 0 {
        noodle_free(tmp_path)
        return rc
    }
    let rr: int64 = ndb_file_rename(tmp_path, path)
    noodle_free(tmp_path)
    if rr != 0 { return 0 - 3 }
    return 0
}

// internal-ref nevenbevinding (pre-existing, bewezen op pre-fix dylib 8okt):
// de trailer-globals moeten ook gereset worden als een load NIET plaatvindt
// (bestand bestaat niet / open faalt) — een verse db erft anders de
// trailer-toestand van de laatst geladen db: de recovery skipt dan tot een
// stale WAL-offset en committed records worden STIL overgeslagen
// (WAL-suite test 6+7: got=0 exp=5; trailer_carry2.py-probe).
fn ndb_persist_ckpt_state_reset() -> void {
    g_persist_ckpt_wal_epoch = 0 - 1
    g_persist_ckpt_wal_offset = 0 - 1
}

pub fn ndb_persist_load_nc(path: int64) -> int64 {
    // internal-ref: reset vóór de eerste early-return (f==0), anders lekt de
    // trailer-toestand van een vorige load door naar de volgende db.
    ndb_persist_ckpt_state_reset()
    let f: int64 = ndb_file_open(path, 1)  // "rb"
    if f == 0 { return 0 }
    // internal-ref: checkpoint-trailer (NDCK) achteraan? Dan trailer lezen en
    // de leesgrens op data-einde leggen (size - 28). Zonder trailer (legacy
    // NDB1/NDB2) is data_einde = size en blijven epoch/offset -1.
    let fsize: int64 = ndb_file_seek_end(f)
    let ckpt_epoch: int64 = 0 - 1
    let ckpt_offset: int64 = 0 - 1
    let data_end: int64 = fsize
    if fsize >= 44 {  // 16 header + 28 trailer = minimale trailer-db
        ndb_file_seek(f, fsize - 28)
        let tm: int64 = noodle_alloc(4)
        ndb_file_read_bytes(f, tm, 4)
        let t0: int64 = ndb_byte_get(tm, 0)
        let t1: int64 = ndb_byte_get(tm, 1)
        let t2: int64 = ndb_byte_get(tm, 2)
        let t3: int64 = ndb_byte_get(tm, 3)
        noodle_free(tm)
        if t0 == 78 && t1 == 68 && t2 == 67 && t3 == 75 {  // N D C K
            let tver: int64 = ndb_file_read_i64(f)
            if tver == NDB_CKPT_VERSION {
                ckpt_epoch = ndb_file_read_i64(f)
                ckpt_offset = ndb_file_read_i64(f)
                data_end = fsize - 28
            }
        }
    }
    ndb_file_seek(f, 0)
    g_persist_ckpt_wal_epoch = ckpt_epoch
    g_persist_ckpt_wal_offset = ckpt_offset
    // Read magic
    let magic_buf: int64 = noodle_alloc(4)
    ndb_file_read_bytes(f, magic_buf, 4)
    let m0: int64 = ndb_byte_get(magic_buf, 0)
    let m1: int64 = ndb_byte_get(magic_buf, 1)
    let m2: int64 = ndb_byte_get(magic_buf, 2)
    let m3: int64 = ndb_byte_get(magic_buf, 3)
    // internal-ref follow-up: NDB1 (legacy, mask=0) en NDB2 (met null_mask per rij)
    // internal-ref: NDB3 = NDB2 + binary BLOB-celopslag (raw bytes, marker-
    // int64: positief oneven = raw len<<1|1; negatief = letterlijke tekst
    // len = -v-1; 0 = NULL-cel). Load-tak hieronder leest alle drie.
    let is_v2: int64 = 0
    let is_v3: int64 = 0
    if m0 != 78 || m1 != 68 || m2 != 66 {
        ndb_file_close(f)
        return 0
    }
    if m3 == 51 {
        is_v3 = 1
        is_v2 = 1
    } else {
        if m3 == 50 {
            is_v2 = 1
        } else {
            if m3 != 49 {
                ndb_file_close(f)
                return 0
            }
        }
    }
    let num_tables: int64 = ndb_file_read_i64(f)
    if num_tables <= 0 || num_tables > 1000 {
        ndb_file_close(f)
        return 0
    }
    // Allocate database (internal-ref: SqlDatabase = 11 int64 = 88 bytes; 72
    // zou het geheugen blok afkappen en path_len/encrypted afknijpen)
    // internal-ref FIX: noodle_alloc is malloc (NOT zeroed) — fields 3..10 were
    // left as garbage. Initialize ALL fields explicitly.
    // internal-ref: SqlDatabase is nu 12 int64 = 96 bytes (magic op index 11).
    let db: int64 = noodle_alloc(96)
    // internal-ref: capaciteit naar aanleiding van de header, niet hardcoded 64.
    // 174-tabellen orchestrator-schema overflowde de 64-slot allocatie stil
    // (heap-corruptie -> SEGV pas bij eerste autosave/persist na load).
    // Runtime-cap is SQL_MAX_TABLES=256; groei-hoofdruimte tot die cap,
    // minimaal 64 (kleine db's betalen geen grote allocatie).
    let max_tables: int64 = num_tables + 64
    if max_tables > 256 { max_tables = 256 }
    let tbl_size: int64 = 72
    let tables: int64 = noodle_alloc(max_tables * tbl_size)
    ndb_arr_set(db as *int64, 0, tables)     // db.tables
    ndb_arr_set(db as *int64, 1, num_tables)  // db.num_tables
    ndb_arr_set(db as *int64, 2, max_tables)  // db.max_tables
    ndb_arr_set(db as *int64, 3, 0)           // db.path (in-memory na load)
    ndb_arr_set(db as *int64, 4, 0)           // db.in_transaction
    ndb_arr_set(db as *int64, 5, 1)           // db.autoincrement_counter
    // internal-ref: views (SqlView = 4 int64 = 32 bytes)
    let views: int64 = noodle_alloc(64 * 32)
    ndb_arr_set(db as *int64, 6, views)       // db.views
    ndb_arr_set(db as *int64, 7, 0)           // db.num_views
    ndb_arr_set(db as *int64, 8, 64)          // db.max_views
    // internal-ref: pad 9..10 (path_len, encrypted)
    ndb_arr_set(db as *int64, 9, 0)           // db.path_len
    ndb_arr_set(db as *int64, 10, 0)          // db.encrypted
    // internal-ref: magic op index 11 (literal 5191860002 == NDB_MAGIC_DB)
    ndb_arr_set(db as *int64, 11, 5191860002)
    // Per table
    let ti: int64 = 0
    while ti < num_tables {
        let tp: int64 = ndb_ptr_add_bytes(tables, ti * tbl_size)
        // name
        let name_len: int64 = ndb_file_read_i64(f)
        let name_buf: int64 = noodle_alloc(name_len + 1)
        if name_len > 0 {
            ndb_file_read_bytes(f, name_buf, name_len)
        }
        ndb_byte_set(name_buf, name_len, 0)
        ndb_tbl_set(tp, 0, name_buf)     // name
        ndb_tbl_set(tp, 1, name_len)     // name_len
        // metadata
        let num_cols: int64 = ndb_file_read_i64(f)
        let num_rows: int64 = ndb_file_read_i64(f)
        let next_rowid: int64 = ndb_file_read_i64(f)
        let pk_col: int64 = ndb_file_read_i64(f)
        ndb_tbl_set(tp, 3, num_cols)
        ndb_tbl_set(tp, 4, num_rows)
        ndb_tbl_set(tp, 7, next_rowid)
        ndb_tbl_set(tp, 8, pk_col)
        // columns
        let col_size: int64 = 72
        let cols: int64 = noodle_alloc(num_cols * col_size)
        ndb_tbl_set(tp, 2, cols)    // columns
        let ci: int64 = 0
        while ci < num_cols {
            let cp: int64 = ndb_ptr_add_bytes(cols, ci * col_size)
            let cnlen: int64 = ndb_file_read_i64(f)
            let cnbuf: int64 = noodle_alloc(cnlen + 1)
            if cnlen > 0 {
                ndb_file_read_bytes(f, cnbuf, cnlen)
            }
            ndb_byte_set(cnbuf, cnlen, 0)
            ndb_arr_set(cp as *int64, 0, cnbuf)    // name
            ndb_arr_set(cp as *int64, 1, cnlen)     // name_len
            ndb_arr_set(cp as *int64, 2, ndb_file_read_i64(f))  // type_id
            ndb_arr_set(cp as *int64, 3, ndb_file_read_i64(f))  // constraints
            ndb_arr_set(cp as *int64, 4, ndb_file_read_i64(f))  // default_value
            ndb_arr_set(cp as *int64, 5, ndb_file_read_i64(f))  // is_primary_key
            ndb_arr_set(cp as *int64, 6, ndb_file_read_i64(f))  // is_unique
            ndb_arr_set(cp as *int64, 7, ndb_file_read_i64(f))  // is_not_null
            ndb_arr_set(cp as *int64, 8, ndb_file_read_i64(f))  // is_autoincrement
            ci = ci + 1
        }
        // rows
        // internal-ref FIX: SqlRow = 7 int64 = 56 bytes (rowid, data, num_cols,
        // next, xmin, xmax, prev_version — internal-ref MVCC fields). Old code
        // allocated 32 bytes and left xmin/xmax/prev_version as heap garbage:
        // ndb_mvcc_is_visible chased garbage prev_version pointers.
        // internal-ref follow-up: +1 veld null_mask (index 7) = 64 bytes.
        let row_size: int64 = 64
        let prev_ptr: int64 = 0
        let ri: int64 = 0
        while ri < num_rows {
            let rp: int64 = noodle_alloc(row_size)
            let rid: int64 = ndb_file_read_i64(f)
            ndb_arr_set(rp as *int64, 0, rid)    // rowid
            let data: int64 = noodle_alloc(num_cols * 8)
            ndb_arr_set(rp as *int64, 1, data)   // data
            ndb_arr_set(rp as *int64, 2, num_cols) // num_cols
            ndb_arr_set(rp as *int64, 3, 0)      // next = NULL
            ndb_arr_set(rp as *int64, 4, 0)      // xmin = 0 (zichtbaar voor alle snapshots)
            ndb_arr_set(rp as *int64, 5, 0)      // xmax = 0 (niet gedeleted)
            ndb_arr_set(rp as *int64, 6, 0)      // prev_version = NULL
            ndb_arr_set(rp as *int64, 7, 0)      // null_mask = 0 (default)
            // read data
            let di: int64 = 0
            while di < num_cols {
                let val: int64 = ndb_file_read_i64(f)
                let cp: *int64 = ndb_ptr_add_bytes(cols, di * col_size)
                let type_id: int64 = ndb_arr_get(cp as *int64, 2)
                // internal-ref: timestamptz (18) herlaadt als string (spiegel
                // van de write-tak hierboven).
                // internal-ref: array-kolommen (19-23) herladen als string
                // (spiegel van de write-tak hierboven).
                // internal-ref: BLOB (4) herlaadt als \xHEX-tekst-cel (spiegel
                // van de write-tak; canon internal-ref — geen hex-decode nodig,
                // de executor leest de cel exact zoals bij INSERT).
                // internal-ref: in NDB3 schrijft de save BLOB als raw bytes
                // (marker: >0 oneven = len<<1|1; <0 = letterlijke tekst
                // len=-v-1; 0 = NULL). Load: raw -> hex-encode -> canon-
                // cel (spiegel van de NDB3-write-tak). NDB1/NDB2-legacy
                // \xHEX-vorm leest via de oude tak hieronder — oude
                // bestanden blijven zonder migratie laden (auto-detect).
                if type_id == NDB_SQL_TYPE_BLOB && is_v3 == 1 {
                    let marker: int64 = ndb_file_read_i64(f)
                    if marker > 0 {
                        // raw binary: (marker-1)>>1 bytes -> canon-cel
                        let blen: int64 = (marker - 1) >> 1
                        if blen > 0 {
                            let bbuf: int64 = noodle_alloc(blen)
                            ndb_file_read_bytes(f, bbuf, blen)
                            let canon: int64 = ndb_persist_bytes_to_hex(bbuf, blen)
                            noodle_free(bbuf)
                            ndb_arr_set(data as *int64, di, canon)
                        } else {
                            // lege canon-cel "\x"
                            let canon: int64 = ndb_persist_bytes_to_hex(0, 0)
                            ndb_arr_set(data as *int64, di, canon)
                        }
                    } else {
                        if marker < 0 {
                            // letterlijke tekst-cel (pre-canon escape-vorm)
                            let slen: int64 = (0 - marker) - 1
                            if slen > 0 {
                                let sbuf: int64 = noodle_alloc(slen + 1)
                                ndb_file_read_bytes(f, sbuf, slen)
                                ndb_byte_set(sbuf as *int8, slen, 0)
                                ndb_arr_set(data as *int64, di, sbuf)
                            } else {
                                ndb_arr_set(data as *int64, di, 0)
                            }
                        } else {
                            ndb_arr_set(data as *int64, di, 0)  // NULL-cel
                        }
                    }
                } else {
                    if type_id == NDB_SQL_TYPE_TEXT || type_id == 18
                        || type_id == NDB_SQL_TYPE_BLOB
                        || (type_id >= 19 && type_id <= 23) {
                        let slen: int64 = ndb_file_read_i64(f)
                        if slen > 0 && val != 0 {
                            let sbuf: int64 = noodle_alloc(slen + 1)
                            ndb_file_read_bytes(f, sbuf, slen)
                            ndb_byte_set(sbuf as *int8, slen, 0)
                            ndb_arr_set(data as *int64, di, sbuf)
                        } else {
                            ndb_arr_set(data as *int64, di, val)
                        }
                    } else {
                    // internal-ref: TENSOR — read back text, re-parse to tensor ptr
                    if type_id == 8 {
                        let tlen: int64 = ndb_file_read_i64(f)
                        if tlen > 0 && val != 0 {
                            let tbuf: int64 = noodle_alloc(tlen + 1)
                            ndb_file_read_bytes(f, tbuf, tlen)
                            ndb_byte_set(tbuf, tlen, 0)
                            // internal-ref ronde 3: complexe text -> c128 parser
                            let is_complex: int64 = ndb_persist_text_is_complex(tbuf, tlen)
                            let tptr: int64 = 0
                            if is_complex == 1 {
                                tptr = ndb_stensor_parse_c128(tbuf as *int8, tlen)
                            }
                            if tptr == 0 {
                                tptr = ndb_tensor_parse_literal(tbuf as *int8, tlen)
                            }
                            if tptr != 0 {
                                ndb_arr_set(data as *int64, di, tptr)
                            } else {
                                ndb_arr_set(data as *int64, di, 0)
                            }
                            noodle_free(tbuf)
                        } else {
                            // val is a stale pointer from save-time; drop it
                            if tlen > 0 { ndb_file_skip_bytes(f, tlen) }
                            ndb_arr_set(data as *int64, di, 0)
                        }
                    } else {
                        ndb_arr_set(data as *int64, di, val)
                        ndb_file_read_i64(f)  // skip string marker
                    }
                    }
                }
                di = di + 1
            }
            // internal-ref follow-up: null_mask na de kolomwaarden (alleen NDB2;
            // NDB1-bestanden hebben geen mask — default 0 = geen NULLs)
            if is_v2 == 1 {
                ndb_arr_set(rp as *int64, 7, ndb_file_read_i64(f))
            }
            // link row
            if prev_ptr == 0 {
                ndb_tbl_set(tp, 5, rp)    // first_row
            } else {
                ndb_arr_set(prev_ptr as *int64, 3, rp)  // prev.next
            }
            prev_ptr = rp
            ri = ri + 1
        }
        ndb_tbl_set(tp, 6, prev_ptr)  // last_row
        ti = ti + 1
    }
    ndb_file_close(f)
    return db
}

// API wrappers (called from noodledb_sql_api.nc)
pub fn ndb_persist_api_save(db: int64, path: int64) -> int64 {  // internal-ref: pub — ctypes-callers buiten de corpus (persist_test)
    return ndb_persist_save_nc(db, path)
}

pub fn ndb_persist_api_load(path: int64) -> int64 {
    // internal-ref: reset óók hier — de exists-early-return slaat de reset in
    // load_nc anders over (zelfde leak-klasse als de f==0-tak).
    ndb_persist_ckpt_state_reset()
    if ndb_file_exists(path) == 0 { return 0 }
    return ndb_persist_load_nc(path)
}
