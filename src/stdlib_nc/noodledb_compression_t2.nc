// noodledb_compression_t2.nc - NDB Compression Tier-2 (internal-ref)
// General-purpose codecs volgens NDB VISION 2030 principe 16 (vervolg internal-ref):
//   - LZ4 block format (greedy hash matcher, deterministisch)
//   - FOR bit-packing (frame-of-reference, 0-64 bits, LSB-first bitstream)
//   - PIPELINE: semantic encoding (RLE/DELTA/FOR) -> LZ4 (zoals Parquet)
// Byte-compatibel met Python referentie noodledb/compression/ndb_compression_t2_ref.py.
// Copyright (c) 2026 Michael van Erp. All rights reserved.

// Runtime primitives (ndb_fast_stubs.c)
extern fn noodle_alloc(size: int64) -> int64
extern fn noodle_free(ptr: int64)
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> void

// Cross-module helpers: functies WEL geexporteerd, globals/let-constanten NIET
// (build script maakt g_/static per module) -> tier-2 heeft eigen varint state.
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void
extern fn ndbc_rle_encode(values: *int64, n: int64, out: int64) -> int64
extern fn ndbc_rle_decode(buf: int64, values: *int64, n: int64) -> int64
extern fn ndbc_delta_encode(values: *int64, n: int64, out: int64) -> int64
extern fn ndbc_delta_decode(buf: int64, values: *int64, n: int64) -> int64

// Scheme ids (inline literals: cross-module let-constanten evalueren naar 0)
let NDBC2_SCHEME_RAW: int64 = 0
let NDBC2_SCHEME_RLE: int64 = 1
let NDBC2_SCHEME_DELTA: int64 = 2
let NDBC2_SCHEME_FOR: int64 = 4
let NDBC2_SCHEME_LZ4: int64 = 5
let NDBC2_SCHEME_PIPELINE: int64 = 6

// Eigen varint state (g_ globals zijn static per module)
let g_ndbc2_varint_val: int64 = 0

pub fn ndbc2_zz_enc(v: int64) -> int64 {
    return (v << 1) ^ (v >> 63)
}

pub fn ndbc2_zz_dec(v: int64) -> int64 {
    // Bit-63 fix: pattern >= 2^63 is in C een negatieve int64; >> is arithmetic
    // en zet de topbit. Mask na de shift forceert logisch gedrag (zelfde als
    // Python (v >> 1) op unsigned patroon). Zonder mask: zz_dec(-1) = 0 (fout,
    // verwacht INT64_MIN) -> fullrange FOR test faalt.
    return ((v >> 1) & 9223372036854775807) ^ (0 - (v & 1))
}

// Unsigned varint write; v is bit-pattern (logische shift, ALLE 64 bits).
// internal-ref FIX (v2): de vorige aanpak `(rest & 0x7FFF..FF) >> 7` liet bit 63
// VALLEN: zigzag patronen >= 2^63 (origineel <= -2^62, bijv. INT64_MIN) kregen
// 9 bytes i.p.v. 10 -> stille datacorruptie. Correcte logische shift:
// arithmetic >> 7 en dan de top-7 bits (sign-vulling) wegmasken: 2^57-1.
pub fn ndbc2_varint_write(buf: int64, pos: int64, v: int64) -> int64 {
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

pub fn ndbc2_varint_read(buf: int64, pos: int64) -> int64 {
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
    g_ndbc2_varint_val = result
    return p
}

// Laatst gelezen varint-waarde (g_ is module-static; tests lezen via deze accessor)
pub fn ndbc2_varint_last() -> int64 {
    return g_ndbc2_varint_val
}

// Lengte van een varint zonder schrijven (voor worst-case buffers)
pub fn ndbc2_varint_len(v: int64) -> int64 {
    let rest: int64 = v
    let n: int64 = 1
    let cont: int64 = 1
    while cont == 1 {
        // zelfde logische-shift-alle-64-bits fix als varint_write
        rest = (rest >> 7) & 144115188075855871
        if rest != 0 {
            n = n + 1
        } else {
            cont = 0
        }
    }
    return n
}

// ---------------------------------------------------------------- LZ4 block
// Deterministische spec (identiek aan Python ref):
//   hash(v) = ((v * 2654435761) mod 2^32) >> 20, v = LE32 @ pos
//   split-16 multiply vermijdt signed overflow in int64
//   tabel 4096 entries met pos+1 (0 = leeg), directe lookup zonder chains
//   matchzoek zolang i + 12 <= n; match max n - 5 - i; geen hashing binnen match

fn ndbc2_le32(src: int64, i: int64) -> int64 {
    // internal-ref FIX (v3): ndb_byte_get is SIGNED int8 -> bytes >= 0x80 worden
    // negatief en corrumperen de hash-input (valse matches, bewezen byte 1074
    // van de LZ4COL fixture). Mask elke byte naar 0..255.
    let b0: int64 = ndb_byte_get(src, i) & 255
    let b1: int64 = ndb_byte_get(src, i + 1) & 255
    let b2: int64 = ndb_byte_get(src, i + 2) & 255
    let b3: int64 = ndb_byte_get(src, i + 3) & 255
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

fn ndbc2_hash32(v: int64) -> int64 {
    // (v * 2654435761) mod 2^32 >> 20 zonder 64-bit overflow:
    // (v & 0xFFFF) * M + ((v >> 16) & 0xFFFF) * ((M << 16) mod 2^32)
    let t1: int64 = (v & 65535) * 2654435761
    let t2: int64 = ((v >> 16) & 65535) * 2041643008
    return ((t1 + t2) & 4294967295) >> 20
}

// LZ4 worst-case output: n + n/255 + 16
pub fn ndbc2_lz4_bound(n: int64) -> int64 {
    return n + n / 255 + 16
}

// Compress src[0..n) naar out. Return outputlengte, of negatief bij fout.
pub fn ndbc2_lz4_compress(src: int64, n: int64, out: int64) -> int64 {
    if n == 0 {
        ndb_byte_set(out, 0, 0)
        return 1
    }
    let table: int64 = noodle_alloc(4096 * 8)
    let i: int64 = 0
    let lit_start: int64 = 0
    let p: int64 = 0
    let running: int64 = 1
    while running == 1 {
        if i + 12 <= n {
            let v: int64 = ndbc2_le32(src, i)
            let hv: int64 = ndbc2_hash32(v)
            let candp1: int64 = ndb_arr_get(table, hv)
            ndb_arr_set(table, hv, i + 1)
            let cand: int64 = candp1 - 1
            let matched: int64 = 0
            if cand >= 0 {
                if i - cand <= 65535 {
                    if ndbc2_le32(src, cand) == v {
                        matched = 1
                    }
                }
            }
            if matched == 1 {
                let maxlen: int64 = n - 5 - i
                let mlen: int64 = 4
                let extending: int64 = 1
                while extending == 1 {
                    if mlen < maxlen {
                        if ndb_byte_get(src, cand + mlen) == ndb_byte_get(src, i + mlen) {
                            mlen = mlen + 1
                        } else {
                            extending = 0
                        }
                    } else {
                        extending = 0
                    }
                }
                let lit_len: int64 = i - lit_start
                let tok: int64 = 0
                if lit_len < 15 {
                    tok = (lit_len << 4) | (mlen - 4)
                }
                if lit_len >= 15 {
                    if mlen - 4 < 15 {
                        tok = 240 | (mlen - 4)
                    }
                }
                if lit_len >= 15 {
                    if mlen - 4 >= 15 {
                        tok = 255
                    }
                }
                if lit_len < 15 {
                    if mlen - 4 >= 15 {
                        tok = (lit_len << 4) | 15
                    }
                }
                ndb_byte_set(out, p, tok)
                p = p + 1
                if lit_len >= 15 {
                    let rem: int64 = lit_len - 15
                    let writing: int64 = 1
                    while writing == 1 {
                        if rem >= 255 {
                            ndb_byte_set(out, p, 255)
                            p = p + 1
                            rem = rem - 255
                        } else {
                            ndb_byte_set(out, p, rem)
                            p = p + 1
                            writing = 0
                        }
                    }
                }
                let k: int64 = 0
                while k < lit_len {
                    ndb_byte_set(out, p, ndb_byte_get(src, lit_start + k))
                    p = p + 1
                    k = k + 1
                }
                let off: int64 = i - cand
                ndb_byte_set(out, p, off & 255)
                ndb_byte_set(out, p + 1, (off >> 8) & 255)
                p = p + 2
                if mlen - 4 >= 15 {
                    let rem2: int64 = mlen - 4 - 15
                    let writing2: int64 = 1
                    while writing2 == 1 {
                        if rem2 >= 255 {
                            ndb_byte_set(out, p, 255)
                            p = p + 1
                            rem2 = rem2 - 255
                        } else {
                            ndb_byte_set(out, p, rem2)
                            p = p + 1
                            writing2 = 0
                        }
                    }
                }
                i = i + mlen
                lit_start = i
            } else {
                i = i + 1
            }
        } else {
            running = 0
        }
    }
    // Laatste literals
    let lit_len: int64 = n - lit_start
    if lit_len < 15 {
        ndb_byte_set(out, p, lit_len << 4)
        p = p + 1
    }
    if lit_len >= 15 {
        ndb_byte_set(out, p, 240)
        p = p + 1
        let rem: int64 = lit_len - 15
        let writing: int64 = 1
        while writing == 1 {
            if rem >= 255 {
                ndb_byte_set(out, p, 255)
                p = p + 1
                rem = rem - 255
            } else {
                ndb_byte_set(out, p, rem)
                p = p + 1
                writing = 0
            }
        }
    }
    let k2: int64 = 0
    while k2 < lit_len {
        ndb_byte_set(out, p, ndb_byte_get(src, lit_start + k2))
        p = p + 1
        k2 = k2 + 1
    }
    noodle_free(table)
    return p
}

// Decompress src[0..src_len) naar out (capaciteit out_cap). Return outputlengte,
// negatief bij structurele fout (truncatie, offset 0, offset > historie, cap overrun).
pub fn ndbc2_lz4_decompress(src: int64, src_len: int64, out: int64, out_cap: int64) -> int64 {
    let i: int64 = 0
    let olen: int64 = 0
    let running: int64 = 1
    while running == 1 {
        if i < src_len {
            // internal-ref FIX (v3): token byte masken naar unsigned; token >= 0x80
            // gaf lit_len = token>>4 als NEGATIEF (arithmetic shift op int8).
            let token: int64 = ndb_byte_get(src, i) & 255
            i = i + 1
            let lit_len: int64 = token >> 4
            if lit_len == 15 {
                let more: int64 = 1
                while more == 1 {
                    if i >= src_len {
                        return 0 - 1
                    }
                    // internal-ref FIX (v3): & 255 — extender 0xff las als -1
                    let b: int64 = ndb_byte_get(src, i) & 255
                    i = i + 1
                    lit_len = lit_len + b
                    if b != 255 {
                        more = 0
                    }
                }
            }
            if i + lit_len > src_len {
                return 0 - 2
            }
            if olen + lit_len > out_cap {
                return 0 - 5
            }
            let k: int64 = 0
            while k < lit_len {
                ndb_byte_set(out, olen, ndb_byte_get(src, i + k))
                olen = olen + 1
                k = k + 1
            }
            i = i + lit_len
            if i == src_len {
                running = 0
            } else {
                if i + 2 > src_len {
                    return 0 - 3
                }
                let off: int64 = (ndb_byte_get(src, i) & 255) | ((ndb_byte_get(src, i + 1) & 255) << 8)
                i = i + 2
                if off == 0 {
                    return 0 - 4
                }
                if off > olen {
                    return 0 - 4
                }
                let mlen: int64 = (token & 15) + 4
                if (token & 15) == 15 {
                    let more2: int64 = 1
                    while more2 == 1 {
                        if i >= src_len {
                            return 0 - 1
                        }
                        // internal-ref FIX (v3): & 255 — extender 0xff las als -1
                        let b2: int64 = ndb_byte_get(src, i) & 255
                        i = i + 1
                        mlen = mlen + b2
                        if b2 != 255 {
                            more2 = 0
                        }
                    }
                }
                if olen + mlen > out_cap {
                    return 0 - 5
                }
                let start: int64 = olen - off
                let k2: int64 = 0
                while k2 < mlen {
                    ndb_byte_set(out, olen, ndb_byte_get(out, start + k2))
                    olen = olen + 1
                    k2 = k2 + 1
                }
            }
        } else {
            running = 0
        }
    }
    return olen
}

// ---------------------------------------------------------------- FOR bitpack
// [4][varint n][zz-varint min][varint bits][bitstream LSB-first]

// Worst-case FOR buffer voor n waarden
fn ndbc2_for_bound(n: int64) -> int64 {
    return n * 8 + 24
}

pub fn ndbc2_for_encode(values: *int64, n: int64, out: int64) -> int64 {
    ndb_byte_set(out, 0, 4)
    if n == 0 {
        return ndbc2_varint_write(out, 1, 0)
    }
    let mn: int64 = ndb_arr_get(values, 0)
    let mx: int64 = mn
    let i: int64 = 1
    while i < n {
        let v: int64 = ndb_arr_get(values, i)
        if v < mn {
            mn = v
        }
        if v >= mx {
            mx = v
        }
        i = i + 1
    }
    let rng: int64 = mx - mn
    let bits: int64 = 0
    if rng < 0 {
        // echte range >= 2^63 (int64 wrap) -> 64 bits
        bits = 64
    } else {
        let r: int64 = rng
        let counting: int64 = 1
        while counting == 1 {
            if r > 0 {
                bits = bits + 1
                r = r / 2
            } else {
                counting = 0
            }
        }
    }
    let p: int64 = ndbc2_varint_write(out, 1, n)
    p = ndbc2_varint_write(out, p, ndbc2_zz_enc(mn))
    p = ndbc2_varint_write(out, p, bits)
    // bitstream LSB-first
    // internal-ref FIX (v3): stream-expliciet zeroen — de oude code vertrouwde op
    // een calloc-verse buffer, maar callers hergebruiken buffers (benchmark,
    // kolom-segments). Bitset gebruikt OR: oude bits bleven staan en
    // corrumpeerden de decode (bewezen: hergebruikte buffer gaf d[0]=510).
    let stream: int64 = p
    let stream_len: int64 = (n * bits + 7) / 8
    let zi: int64 = 0
    while zi < stream_len {
        ndb_byte_set(out, stream + zi, 0)
        zi = zi + 1
    }
    let bitpos: int64 = 0
    let i2: int64 = 0
    while i2 < n {
        let d: int64 = ndb_arr_get(values, i2) - mn
        let k: int64 = 0
        while k < bits {
            if ((d >> k) & 1) == 1 {
                let bidx: int64 = (bitpos + k) >> 3
                ndb_byte_set(out, stream + bidx, ndb_byte_get(out, stream + bidx) | (1 << ((bitpos + k) & 7)))
            }
            k = k + 1
        }
        bitpos = bitpos + bits
        i2 = i2 + 1
    }
    p = stream + ((n * bits + 7) / 8)
    return p
}

pub fn ndbc2_for_decode(buf: int64, values: *int64, n: int64) -> int64 {
    let p: int64 = ndbc2_varint_read(buf, 1)
    let count: int64 = g_ndbc2_varint_val
    if count != n {
        return 0 - count
    }
    if n == 0 {
        return 0
    }
    p = ndbc2_varint_read(buf, p)
    let mn: int64 = ndbc2_zz_dec(g_ndbc2_varint_val)
    p = ndbc2_varint_read(buf, p)
    let bits: int64 = g_ndbc2_varint_val
    let stream: int64 = p
    let bitpos: int64 = 0
    // internal-ref FIX (v3): `1 << k` codegen't als 32-bits int-shift -> voor
    // k >= 32 UB (x86: bits 31..63 gezet). Int64 var forceert 64-bits shl.
    let one: int64 = 1
    let i: int64 = 0
    while i < n {
        let d: int64 = 0
        let k: int64 = 0
        while k < bits {
            if ((ndb_byte_get(buf, stream + ((bitpos + k) >> 3)) >> ((bitpos + k) & 7)) & 1) == 1 {
                d = d | (one << k)
            }
            k = k + 1
        }
        ndb_arr_set(values, i, mn + d)
        bitpos = bitpos + bits
        i = i + 1
    }
    return n
}

// ---------------------------------------------------------------- kolom-LZ4 (scheme 5)
// [5][varint n][varint comp_len][lz4 block van n * LE64]

fn ndbc2_lz4col_bound(n: int64) -> int64 {
    // raw n*8 -> lz4 worst case daaroverheen + headers
    let raw: int64 = n * 8
    return 1 + 21 + ndbc2_lz4_bound(raw) + 16
}

pub fn ndbc2_lz4col_encode(values: *int64, n: int64, out: int64) -> int64 {
    ndb_byte_set(out, 0, 5)
    let raw: int64 = noodle_alloc(n * 8 + 16)
    let i: int64 = 0
    while i < n {
        let v: int64 = ndb_arr_get(values, i)
        let base: int64 = n * 8 + 8 // dummy om codegen tevreden te houden
        base = 0
        let b0: int64 = (v) & 255
        let b1: int64 = (v >> 8) & 255
        let b2: int64 = (v >> 16) & 255
        let b3: int64 = (v >> 24) & 255
        let b4: int64 = (v >> 32) & 255
        let b5: int64 = (v >> 40) & 255
        let b6: int64 = (v >> 48) & 255
        let b7: int64 = (v >> 56) & 255
        ndb_byte_set(raw, i * 8, b0)
        ndb_byte_set(raw, i * 8 + 1, b1)
        ndb_byte_set(raw, i * 8 + 2, b2)
        ndb_byte_set(raw, i * 8 + 3, b3)
        ndb_byte_set(raw, i * 8 + 4, b4)
        ndb_byte_set(raw, i * 8 + 5, b5)
        ndb_byte_set(raw, i * 8 + 6, b6)
        ndb_byte_set(raw, i * 8 + 7, b7)
        i = i + 1
    }
    let comp: int64 = noodle_alloc(ndbc2_lz4_bound(n * 8) + 16)
    let comp_len: int64 = ndbc2_lz4_compress(raw, n * 8, comp)
    let p: int64 = ndbc2_varint_write(out, 1, n)
    p = ndbc2_varint_write(out, p, comp_len)
    let k: int64 = 0
    while k < comp_len {
        ndb_byte_set(out, p, ndb_byte_get(comp, k))
        p = p + 1
        k = k + 1
    }
    noodle_free(raw)
    noodle_free(comp)
    return p
}

pub fn ndbc2_lz4col_decode(buf: int64, values: *int64, n: int64) -> int64 {
    let p: int64 = ndbc2_varint_read(buf, 1)
    let count: int64 = g_ndbc2_varint_val
    if count != n {
        return 0 - count
    }
    p = ndbc2_varint_read(buf, p)
    let comp_len: int64 = g_ndbc2_varint_val
    let raw: int64 = noodle_alloc(n * 8 + 16)
    let olen: int64 = ndbc2_lz4_decompress(buf + p, comp_len, raw, n * 8 + 8)
    if olen != n * 8 {
        noodle_free(raw)
        return 0 - 100 - olen
    }
    let i: int64 = 0
    while i < n {
        let o: int64 = i * 8
        // internal-ref FIX (v3): alle bytes masken — ndb_byte_get is signed int8,
        // bytes >= 0x80 sloegen de reconstructie volledig om.
        let base: int64 = (ndb_byte_get(raw, o) & 255) | ((ndb_byte_get(raw, o + 1) & 255) << 8) | ((ndb_byte_get(raw, o + 2) & 255) << 16) | ((ndb_byte_get(raw, o + 3) & 255) << 24) | ((ndb_byte_get(raw, o + 4) & 255) << 32) | ((ndb_byte_get(raw, o + 5) & 255) << 40) | ((ndb_byte_get(raw, o + 6) & 255) << 48)
        // top byte zonder signed overflow: (top-256)*2^56 voor top >= 128
        let top: int64 = ndb_byte_get(raw, o + 7)
        if top >= 128 {
            top = top - 256
        }
        ndb_arr_set(values, i, base + top * 72057594037927936)
        i = i + 1
    }
    noodle_free(raw)
    return n
}

// ---------------------------------------------------------------- PIPELINE (scheme 6)
// Beste semantic inner (RLE_v / DELTA / FOR) -> LZ4 eroverheen.
// [6][varint inner_len][varint comp_len][lz4 block] als dat kleiner is,
// anders de inner encoding zelf (scheme 1/2/4).

pub fn ndbc2_pipeline_bound(n: int64) -> int64 {
    let inner: int64 = ndbc2_for_bound(n)
    if inner < n * 21 + 32 {
        inner = n * 21 + 32
    }
    return 1 + 21 + ndbc2_lz4_bound(inner) + 16
}

pub fn ndbc2_pipeline_encode(values: *int64, n: int64, out: int64) -> int64 {
    if n == 0 {
        ndb_byte_set(out, 0, 4)
        return ndbc2_varint_write(out, 1, 0)
    }
    let buf_rle: int64 = noodle_alloc(n * 21 + 32)
    let buf_delta: int64 = noodle_alloc(n * 21 + 32)
    let buf_for: int64 = noodle_alloc(ndbc2_for_bound(n))
    let rle_len: int64 = ndbc_rle_encode(values, n, buf_rle)
    let delta_len: int64 = ndbc_delta_encode(values, n, buf_delta)
    let for_len: int64 = ndbc2_for_encode(values, n, buf_for)
    let inner_buf: int64 = buf_rle
    let inner_len: int64 = rle_len
    if delta_len < inner_len {
        inner_buf = buf_delta
        inner_len = delta_len
    }
    if for_len < inner_len {
        inner_buf = buf_for
        inner_len = for_len
    }
    let comp: int64 = noodle_alloc(ndbc2_lz4_bound(inner_len) + 16)
    let comp_len: int64 = ndbc2_lz4_compress(inner_buf, inner_len, comp)
    // beslissing EXACT als Python ref: 1 + vlen(inner_len) + comp_len + 2 < inner_len
    let total: int64 = 1 + ndbc2_varint_len(inner_len) + comp_len + 2
    let result: int64 = inner_len
    if total < inner_len {
        ndb_byte_set(out, 0, 6)
        let p: int64 = ndbc2_varint_write(out, 1, inner_len)
        p = ndbc2_varint_write(out, p, comp_len)
        let k: int64 = 0
        while k < comp_len {
            ndb_byte_set(out, p, ndb_byte_get(comp, k))
            p = p + 1
            k = k + 1
        }
        result = p
    } else {
        let k2: int64 = 0
        while k2 < inner_len {
            ndb_byte_set(out, k2, ndb_byte_get(inner_buf, k2))
            k2 = k2 + 1
        }
        result = inner_len
    }
    noodle_free(buf_rle)
    noodle_free(buf_delta)
    noodle_free(buf_for)
    noodle_free(comp)
    return result
}

// Decode scheme 6 (of direct 1/2/4 inner). Return aantal waarden, negatief bij fout.
pub fn ndbc2_pipeline_decode(buf: int64, values: *int64, n: int64) -> int64 {
    let scheme: int64 = ndb_byte_get(buf, 0)
    if scheme == 6 {
        let p: int64 = ndbc2_varint_read(buf, 1)
        let inner_len: int64 = g_ndbc2_varint_val
        p = ndbc2_varint_read(buf, p)
        let comp_len: int64 = g_ndbc2_varint_val
        let inner: int64 = noodle_alloc(inner_len + 16)
        let olen: int64 = ndbc2_lz4_decompress(buf + p, comp_len, inner, inner_len + 1)
        if olen != inner_len {
            noodle_free(inner)
            return 0 - 200 - olen
        }
        let inner_scheme: int64 = ndb_byte_get(inner, 0)
        let rc: int64 = 0
        if inner_scheme == 1 {
            rc = ndbc_rle_decode(inner, values, n)
        } else {
            if inner_scheme == 2 {
                rc = ndbc_delta_decode(inner, values, n)
            } else {
                rc = ndbc2_for_decode(inner, values, n)
            }
        }
        noodle_free(inner)
        return rc
    }
    if scheme == 1 {
        return ndbc_rle_decode(buf, values, n)
    }
    if scheme == 2 {
        return ndbc_delta_decode(buf, values, n)
    }
    if scheme == 4 {
        return ndbc2_for_decode(buf, values, n)
    }
    return 0 - 300
}

// ---------------------------------------------------------------- AUTO tier-2
// Kies scheme met kleinste encoding. Return scheme id (0/1/2/4/5/6).
pub fn ndbc2_choose_int(values: *int64, n: int64) -> int64 {
    if n == 0 {
        return NDBC2_SCHEME_RAW
    }
    let tmp: int64 = noodle_alloc(ndbc2_pipeline_bound(n) + 16)
    let rle_len: int64 = ndbc_rle_encode(values, n, tmp)
    let delta_len: int64 = ndbc_delta_encode(values, n, tmp)
    let for_len: int64 = ndbc2_for_encode(values, n, tmp)
    let lz_len: int64 = ndbc2_lz4col_encode(values, n, tmp)
    let pipe_len: int64 = ndbc2_pipeline_encode(values, n, tmp)
    noodle_free(tmp)
    let best: int64 = NDBC2_SCHEME_RAW
    let best_len: int64 = n * 8 + 1
    if rle_len < best_len {
        best = NDBC2_SCHEME_RLE
        best_len = rle_len
    }
    if delta_len < best_len {
        best = NDBC2_SCHEME_DELTA
        best_len = delta_len
    }
    if for_len < best_len {
        best = NDBC2_SCHEME_FOR
        best_len = for_len
    }
    if lz_len < best_len {
        best = NDBC2_SCHEME_LZ4
        best_len = lz_len
    }
    if pipe_len < best_len {
        best = NDBC2_SCHEME_PIPELINE
    }
    return best
}

// ---------------------------------------------------------------- segment API
// Drop-in integratiepunt voor columnar storage (internal-ref) en persistence:
// comprimeer n int64 waarden naar een self-describing block (scheme 6),
// decomprimeer terug. Compatibel met ndbc2_pipeline_encode/decode.

pub fn ndbc2_segment_encode(values: *int64, n: int64, out: int64) -> int64 {
    return ndbc2_pipeline_encode(values, n, out)
}

pub fn ndbc2_segment_decode(buf: int64, values: *int64, n: int64) -> int64 {
    return ndbc2_pipeline_decode(buf, values, n)
}

fn ndbc2_segment_bound(n: int64) -> int64 {
    return ndbc2_pipeline_bound(n)
}
