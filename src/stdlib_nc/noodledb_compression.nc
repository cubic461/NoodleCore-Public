// noodledb_compression.nc - NDB Column Compression (internal-ref)
// Scheme's volgens NDB VISION 2030 principe 16: RLE, DELTA+VARINT, DICTIONARY.
// Formaat is byte-gebaseerd, compatibel met Python referentie
// (noodledb/compression/ndb_compression_ref.py).
// Copyright (c) 2026 Michael van Erp. All rights reserved.

// Runtime primitives (ndb_fast_stubs.c)
extern fn noodle_alloc(size: int64) -> int64
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> void
extern fn nc_strlen(s: int64) -> int64

// Cross-module helpers (gedefinieerd in noodledb_sql_executor.nc)
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void

// Scheme ids (zelfde als Python referentie)
let NDBC_SCHEME_RAW: int64 = 0
let NDBC_SCHEME_RLE: int64 = 1
let NDBC_SCHEME_DELTA: int64 = 2
let NDBC_SCHEME_DICT: int64 = 3

// Varint read houdt waarde bij in global (NC kan geen 2 waarden returnen)
let g_ndbc_varint_val: int64 = 0

// Worst-case out-buffer voor n int64 waarden (varint max 10 bytes per waarde)
pub fn ndbc_worst_case_int(n: int64) -> int64 {
    return n * 21 + 16
}

// Zigzag: map signed -> unsigned varint-friendly
// internal-ref: `v << 1` op negatieve v in C is defined (int64 wrap); OK.
fn ndbc_zz_enc(v: int64) -> int64 {
    return (v << 1) ^ (v >> 63)
}

fn ndbc_zz_dec(v: int64) -> int64 {
    // internal-ref FIX (v2): mask na arithmetic >> 1 forceert logische shift.
    // Zonder mask: zz_dec van pattern -1 (= 2^64-1) geeft 0 i.p.v. INT64_MIN.
    return ((v >> 1) & 9223372036854775807) ^ (0 - (v & 1))
}

// Write unsigned varint at buf[pos], return new pos
// internal-ref FIX (v2): de vorige aanpak `(rest & 0x7FFF..FF) >> 7` liet bit 63
// VALLEN: zigzag patronen >= 2^63 (origineel <= -2^62) kregen 9 bytes i.p.v.
// 10 -> stille datacorruptie. Correct: arithmetic >> 7 + mask 2^57-1 (top 7
// sign-vulbits weg). Alle 64 bits blijven behouden.
fn ndbc_varint_write(buf: int64, pos: int64, v: int64) -> int64 {
    let rest: int64 = v
    let p: int64 = pos
    let cont: int64 = 1
    while cont == 1 {
        let b: int64 = rest & 127
        rest = (rest >> 7) & 144115188075855871
        if rest != 0 {
            ndb_byte_set(buf, p, b | 128)
        } else {
            ndb_byte_set(buf, p, b)
            cont = 0
        }
        p = p + 1
    }
    return p
}

// Read varint at buf[pos]; value in g_ndbc_varint_val; return new pos
fn ndbc_varint_read(buf: int64, pos: int64) -> int64 {
    let result: int64 = 0
    let shift: int64 = 0
    let p: int64 = pos
    let cont: int64 = 1
    while cont == 1 {
        let b: int64 = ndb_byte_get(buf, p)
        p = p + 1
        result = result | ((b & 127) << shift)
        if (b & 128) == 0 {
            cont = 0
        }
        shift = shift + 7
    }
    g_ndbc_varint_val = result
    return p
}

// ---------------------------------------------------------------- RLE
// [scheme:1][varint n_runs][per run: varint count, zz-varint value]
pub fn ndbc_rle_encode(values: *int64, n: int64, out: int64) -> int64 {
    ndb_byte_set(out, 0, NDBC_SCHEME_RLE)
    let p: int64 = 1
    // Eerste pass: run count
    let n_runs: int64 = 0
    let i: int64 = 0
    while i < n {
        let v: int64 = ndb_arr_get(values, i)
        let j: int64 = i + 1
        let same: int64 = 1
        while same == 1 {
            if j < n {
                let nv: int64 = ndb_arr_get(values, j)
                if nv == v {
                    j = j + 1
                } else {
                    same = 0
                }
            } else {
                same = 0
            }
        }
        n_runs = n_runs + 1
        i = j
    }
    p = ndbc_varint_write(out, p, n_runs)
    // Tweede pass: schrijf runs
    i = 0
    while i < n {
        let v: int64 = ndb_arr_get(values, i)
        let j: int64 = i + 1
        let same: int64 = 1
        while same == 1 {
            if j < n {
                let nv: int64 = ndb_arr_get(values, j)
                if nv == v {
                    j = j + 1
                } else {
                    same = 0
                }
            } else {
                same = 0
            }
        }
        p = ndbc_varint_write(out, p, j - i)
        p = ndbc_varint_write(out, p, ndbc_zz_enc(v))
        i = j
    }
    return p
}

// Decode RLE naar values-array (capaciteit >= n). Return aantal geschreven waarden.
pub fn ndbc_rle_decode(buf: int64, values: *int64, n: int64) -> int64 {
    let p: int64 = ndbc_varint_read(buf, 1)
    let n_runs: int64 = g_ndbc_varint_val
    let written: int64 = 0
    let r: int64 = 0
    while r < n_runs {
        p = ndbc_varint_read(buf, p)
        let count: int64 = g_ndbc_varint_val
        p = ndbc_varint_read(buf, p)
        let v: int64 = ndbc_zz_dec(g_ndbc_varint_val)
        let k: int64 = 0
        while k < count {
            if written < n {
                ndb_arr_set(values, written, v)
            }
            written = written + 1
            k = k + 1
        }
        r = r + 1
    }
    if written > n {
        return 0 - written
    }
    return written
}

// ---------------------------------------------------------------- DELTA + VARINT
// [scheme:1][varint n][per waarde: zz-varint delta]
pub fn ndbc_delta_encode(values: *int64, n: int64, out: int64) -> int64 {
    ndb_byte_set(out, 0, NDBC_SCHEME_DELTA)
    let p: int64 = ndbc_varint_write(out, 1, n)
    let prev: int64 = 0
    let i: int64 = 0
    while i < n {
        let v: int64 = ndb_arr_get(values, i)
        p = ndbc_varint_write(out, p, ndbc_zz_enc(v - prev))
        prev = v
        i = i + 1
    }
    return p
}

pub fn ndbc_delta_decode(buf: int64, values: *int64, n: int64) -> int64 {
    let p: int64 = ndbc_varint_read(buf, 1)
    let count: int64 = g_ndbc_varint_val
    if count > n {
        return 0 - count
    }
    let prev: int64 = 0
    let i: int64 = 0
    while i < count {
        p = ndbc_varint_read(buf, p)
        prev = prev + ndbc_zz_dec(g_ndbc_varint_val)
        ndb_arr_set(values, i, prev)
        i = i + 1
    }
    return count
}

// ---------------------------------------------------------------- DICTIONARY
// [scheme:1][varint dict_size][per entry: varint len + bytes]
// [per waarde: varint index]
// Input: strs = *int64 array van char* pointers (int64 handles).
pub fn ndbc_dict_encode(strs: *int64, n: int64, out: int64) -> int64 {
    ndb_byte_set(out, 0, NDBC_SCHEME_DICT)
    // Pass 1: unieke woorden bepalen via lineaire scan (dict grootte is klein)
    let dict_buf: int64 = noodle_alloc(n * 8 + 8)
    let dict_lens: int64 = noodle_alloc(n * 8 + 8)
    let dict_size: int64 = 0
    let ids: int64 = noodle_alloc(n * 8 + 8)
    let i: int64 = 0
    while i < n {
        let s: int64 = ndb_arr_get(strs, i)
        let slen: int64 = nc_strlen(s)
        // Zoek s in dict_buf
        let found: int64 = 0 - 1
        let d: int64 = 0
        let stop: int64 = 0
        while stop == 0 {
            if d < dict_size {
                let cand: int64 = ndb_arr_get(dict_buf, d)
                let clen: int64 = ndb_arr_get(dict_lens, d)
                if clen == slen {
                    let eq: int64 = 1
                    let k: int64 = 0
                    while k < slen {
                        let a: int64 = ndb_byte_get(cand, k)
                        let b: int64 = ndb_byte_get(s, k)
                        if a != b {
                            eq = 0
                        }
                        k = k + 1
                    }
                    if eq == 1 {
                        found = d
                    }
                }
                d = d + 1
            } else {
                stop = 1
            }
        }
        if found < 0 {
            ndb_arr_set(dict_buf, dict_size, s)
            ndb_arr_set(dict_lens, dict_size, slen)
            found = dict_size
            dict_size = dict_size + 1
        }
        ndb_arr_set(ids, i, found)
        i = i + 1
    }
    // Schrijf header + dictionary
    let p: int64 = ndbc_varint_write(out, 1, dict_size)
    let d2: int64 = 0
    while d2 < dict_size {
        let w: int64 = ndb_arr_get(dict_buf, d2)
        let wlen: int64 = ndb_arr_get(dict_lens, d2)
        p = ndbc_varint_write(out, p, wlen)
        let k: int64 = 0
        while k < wlen {
            ndb_byte_set(out, p, ndb_byte_get(w, k))
            p = p + 1
            k = k + 1
        }
        d2 = d2 + 1
    }
    // Schrijf indices
    i = 0
    while i < n {
        p = ndbc_varint_write(out, p, ndb_arr_get(ids, i))
        i = i + 1
    }
    return p
}

// Decode naar out_ptrs: *int64 array van char* handles (nieuw gealloceerde strings).
// Return aantal waarden.
pub fn ndbc_dict_decode(buf: int64, n: int64, out_ptrs: *int64) -> int64 {
    let p: int64 = ndbc_varint_read(buf, 1)
    let dict_size: int64 = g_ndbc_varint_val
    let dict_buf: int64 = noodle_alloc(dict_size * 8 + 8)
    let dict_lens: int64 = noodle_alloc(dict_size * 8 + 8)
    let d: int64 = 0
    while d < dict_size {
        p = ndbc_varint_read(buf, p)
        let wlen: int64 = g_ndbc_varint_val
        let w: int64 = noodle_alloc(wlen + 1)
        let k: int64 = 0
        while k < wlen {
            ndb_byte_set(w, k, ndb_byte_get(buf, p))
            p = p + 1
            k = k + 1
        }
        ndb_byte_set(w, wlen, 0)
        ndb_arr_set(dict_buf, d, w)
        ndb_arr_set(dict_lens, d, wlen)
        d = d + 1
    }
    let i: int64 = 0
    while i < n {
        p = ndbc_varint_read(buf, p)
        let idx: int64 = g_ndbc_varint_val
        // Dupliceer string zodat caller veilig kan vergelijken/free-en
        let w: int64 = ndb_arr_get(dict_buf, idx)
        let wlen: int64 = ndb_arr_get(dict_lens, idx)
        let cp: int64 = noodle_alloc(wlen + 1)
        let k: int64 = 0
        while k < wlen {
            ndb_byte_set(cp, k, ndb_byte_get(w, k))
            k = k + 1
        }
        ndb_byte_set(cp, wlen, 0)
        ndb_arr_set(out_ptrs, i, cp)
        i = i + 1
    }
    return n
}

// ---------------------------------------------------------------- AUTO-selectie
// Kies schema met kleinste encoding voor int-kolom. Return scheme id.
pub fn ndbc_choose_int(values: *int64, n: int64) -> int64 {
    if n == 0 {
        return NDBC_SCHEME_RAW
    }
    let tmp: int64 = noodle_alloc(ndbc_worst_case_int(n))
    let rle_len: int64 = ndbc_rle_encode(values, n, tmp)
    let delta_len: int64 = ndbc_delta_encode(values, n, tmp)
    let raw_len: int64 = n * 8 + 1
    let best: int64 = NDBC_SCHEME_RAW
    let best_len: int64 = raw_len
    if rle_len < best_len {
        best = NDBC_SCHEME_RLE
        best_len = rle_len
    }
    if delta_len < best_len {
        best = NDBC_SCHEME_DELTA
        best_len = delta_len
    }
    return best
}
