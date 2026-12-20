// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// gzip.nc - GZIP compression/decompression for Noodle (RFC 1952 + RFC 1951)
// NOO-3455: de vorige versie was Python-dialect (import std.fs, type(),
// buffer?, native.gzip_*, GzipStream-struct met any-velden, loop{}, ?-types)
// met nul definities; parser stopte bij regel 50 (`buffer`). Herschreven op
// het NC-typecontract, zelfde route als pprint.nc/reprlib.nc: binary data
// = *int8-buffers op de GC-heap (gc_alloc), lengths als int64.
//
// SCOPE (eerlijk, geen demo):
//   - Compressie: DEFLATE met STORED-blocks (BTYPE=00). Valide gzip,
//     byte-identieke round-trip, maar GEEN compressie-winst. Volledige
//     LZ77+Huffman-compressor is een aparte commit-bare stap.
//   - Decompressie: VOLLEDIGE INFLATE: stored + fixed Huffman + dynamic
//     Huffman (RFC 1951), bit-lezer LSB-first, length/distance-tabellen,
//     overlappende match-copy, CRC32-verificatie.
//   - Geheugen: output-buffers worden exact gesiseerd via het ISIZE-veld
//     van de gzip-trailer (geen realloc: GC-geheugen mag niet realloc-gebruiken;
//     ISIZE kan liegen -> groei-cap + fout bij overschrijden).
//
// DEVIATIES t.o.v. Python/old-NC-API (gedocumenteerd):
//   - Geen stream-API (gzip_open/read/write): NC-stdlib heeft geen buffer-
//     type; werking is block-oriented: gzip_compress(bytes,len)->*GzBuf,
//     gzip_decompress(bytes,len)->*GzBuf, plus file-convenience.
//   - level-parameter geaccepteerd maar genegeerd (stored-blocks hebben
//     geen niveau); signature behouden voor API-compatibiliteit.
//   - gzip_version() geeft "NC 1.0" i.p.v. een libz-version string.

use "gc.nc"
use "file.nc"
use "format.nc"

// ---------------------------------------------------------------
// Resultaat-type: binary buffer + length
// ---------------------------------------------------------------

pub struct GzBuf {
    data: *int8
    len: int64
}

fn gz_size() -> int64 {
    return 16  // 2 velden * 8 bytes
}

fn gz_new(data: *int8, len: int64) -> *GzBuf {
    let o: *GCObject = gc_alloc(gz_size(), null, false)
    if o == null {
        return null
    }
    let b: *GzBuf = o.data as *GzBuf
    b.data = data
    b.len = len
    return b
}

// ---------------------------------------------------------------
// CRC32 (IEEE 880-4326-1975, reflected, poly 0xEDB88320)
// ---------------------------------------------------------------

fn crc_poly() -> int64 {
    return 3988292384  // 0xEDB88320 (was foutief 3972095203 = 0xECC15CE3; bewezen gz_min2: crc32("123") gaf 1628161223, verwacht 2286445522)
}

fn crc_byte(crc: int64, b: int64) -> int64 {
    let c: int64 = crc ^ (b & 255)
    let k: int64 = 0
    while k < 8 {
        if (c & 1) != 0 {
            c = (c >> 1) ^ crc_poly()
        } else {
            c = c >> 1
        }
        k = k + 1
    }
    return c
}

pub fn crc32(data: *int8, len: int64) -> int64 {
    let crc: int64 = 4294967295  // 0xFFFFFFFF
    let i: int64 = 0
    while i < len {
        crc = crc_byte(crc, data[i] as int64)
        i = i + 1
    }
    return crc ^ 4294967295
}

// ---------------------------------------------------------------
// Bit-lezer (LSB-first, RFC 1951) + bit-schrijver (MSB-first codes)
// ---------------------------------------------------------------

// Stream-state: bits binnen een byte worden LSB-first gelezen; de code-
// stroom zelf (BFINAL/BTYPE) wordt LSB-first geschreven zoals DEFLATE
// voorschrijft; Huffman-codes worden MSB-first gezet via write_code.

fn bit_read(buf: *int8, pos: *int64, n: int64) -> int64 {
    let out: int64 = 0
    let k: int64 = 0
    while k < n {
        let byte_i: int64 = pos[0] / 8
        let byte: int64 = buf[byte_i] as int64 & 255
        let bit: int64 = (byte >> (pos[0] % 8)) & 1
        pos[0] = pos[0] + 1
        out = out | (bit << k)
        k = k + 1
    }
    return out
}

fn bit_write(out: *int8, pos: *int64, value: int64, n: int64) -> void {
    let k: int64 = 0
    while k < n {
        let byte_i: int64 = pos[0] / 8
        let bit: int64 = (value >> k) & 1
        let cur: int64 = out[byte_i] as int64 & 255
        out[byte_i] = ((cur | (bit << (pos[0] % 8))) & 255) as int8
        pos[0] = pos[0] + 1
        k = k + 1
    }
}

// MSB-first: Huffman-codes worden van de hoogste bit naar laag geschreven.
fn write_code(out: *int8, pos: *int64, code: int64, n: int64) -> void {
    let k: int64 = n - 1
    while k >= 0 {
        let byte_i: int64 = pos[0] / 8
        let bit: int64 = (code >> k) & 1
        let cur: int64 = out[byte_i] as int64 & 255
        out[byte_i] = ((cur | (bit << (pos[0] % 8))) & 255) as int8
        pos[0] = pos[0] + 1
        k = k - 1
    }
}

// ---------------------------------------------------------------
// Length/distance-tabellen (RFC 1951 3.2.5)
// ---------------------------------------------------------------

// extra bits per length-symbol 257..285 (index = sym - 257)
fn len_extra(sym: int64) -> int64 {
    // RFC 1951 3.2.5: 257-264 -> 0 extra, 265-268 -> 1, 269-272 -> 2,
    // 273-276 -> 3, 277-280 -> 4, 281-284 -> 5, 285 -> 0 (vaste 258).
    if sym <= 264 {
        return 0
    }
    if sym <= 268 {
        return 1
    }
    if sym <= 272 {
        return 2
    }
    if sym <= 276 {
        return 3
    }
    if sym <= 280 {
        return 4
    }
    if sym <= 284 {
        return 5
    }
    return 0  // 285
}

fn len_base(sym: int64) -> int64 {
    if sym <= 264 {
        return sym - 254  // 257->3 ... 264->10
    }
    if sym == 265 { return 11 }
    if sym == 266 { return 13 }
    if sym == 267 { return 15 }
    if sym == 268 { return 17 }
    if sym == 269 { return 19 }
    if sym == 270 { return 23 }
    if sym == 271 { return 27 }
    if sym == 272 { return 31 }
    if sym == 273 { return 35 }
    if sym == 274 { return 43 }
    if sym == 275 { return 51 }
    if sym == 276 { return 59 }
    if sym == 277 { return 67 }
    if sym == 278 { return 83 }
    if sym == 279 { return 99 }
    if sym == 280 { return 115 }
    if sym == 281 { return 131 }
    if sym == 282 { return 163 }
    if sym == 283 { return 195 }
    if sym == 284 { return 227 }
    return 258  // 285
}

// distance: RFC 1951 3.2.5: base/extra per dsym 0..29
// dsym:      0  1   2   3   4   5   6   7   8  9  10  11  12  13  14  15
// base:      1  2   3   4   5   7   9  13  17 25  33  49  65  97 129 193
// extra:     0  0   0   0   1   1   1   1   2  2   2   2   3   3   3   3
// dsym:     16 17  18  19  20  21  22  23  24 25  26  27  28  29
// base:   257 385 513 769 1025 1537 2049 3073 ... 4097 6145 8193 12289 16385 24577
// extra:     4  4   4   4   5   5   5   5   6  6   6   6   7   7
fn dist_base(sym: int64) -> int64 {
    if sym == 0 { return 1 }
    if sym == 1 { return 2 }
    if sym == 2 { return 3 }
    if sym == 3 { return 4 }
    if sym == 4 { return 5 }
    if sym == 5 { return 7 }
    if sym == 6 { return 9 }
    if sym == 7 { return 13 }
    if sym == 8 { return 17 }
    if sym == 9 { return 25 }
    if sym == 10 { return 33 }
    if sym == 11 { return 49 }
    if sym == 12 { return 65 }
    if sym == 13 { return 97 }
    if sym == 14 { return 129 }
    if sym == 15 { return 193 }
    if sym == 16 { return 257 }
    if sym == 17 { return 385 }
    if sym == 18 { return 513 }
    if sym == 19 { return 769 }
    if sym == 20 { return 1025 }
    if sym == 21 { return 1537 }
    if sym == 22 { return 2049 }
    if sym == 26 { return 8193 }
    if sym == 23 { return 3073 }
    if sym == 24 { return 4097 }
    if sym == 25 { return 6145 }
    if sym == 27 { return 12289 }
    if sym == 28 { return 16385 }
    return 24577  // 29
}

fn dist_extra(sym: int64) -> int64 {
    // 0-3 -> 0, 4-7 -> 1, 8-11 -> 2, ... d>=4: (d-2)>>1 afgerond naar
    // boven op paren: extra = ((d - 2) >> 1) - ... eenvoudig tabulair:
    if sym <= 3 {
        return 0
    }
    if sym <= 7 {
        return 1
    }
    if sym <= 11 {
        return 2
    }
    if sym <= 15 {
        return 3
    }
    if sym <= 19 {
        return 4
    }
    if sym <= 23 {
        return 5
    }
    if sym <= 27 {
        return 6
    }
    return 7  // 28-29
}

// ---------------------------------------------------------------
// Compressie: DEFLATE stored-blocks (valide gzip, geen winst)
// ---------------------------------------------------------------

// Eén stored-block: 3 bits header (BFINAL,BTYPE=00) + byte-align + LEN +
// NLEN + ruwe data. MAX_BLOCK = 65535 (LEN is 16-bit).
fn gz_stored_block(out: *int8, pos: *int64, final: bool, data: *int8, off: int64, n: int64) -> void {
    let hdr: int64 = 0
    if final {
        hdr = 1
    }
    bit_write(out, pos, hdr, 1)   // BFINAL
    bit_write(out, pos, 0, 2)     // BTYPE = 00 (stored)
    // byte-align: bits tot volgende byte-grens vullen met 0
    let pad: int64 = (8 - (pos[0] % 8)) % 8
    if pad > 0 {
        bit_write(out, pos, 0, pad)
    }
    // LEN + NLEN (little-endian)
    let lo: int64 = n & 255
    let hi: int64 = (n >> 8) & 255
    out[pos[0] / 8] = ((out[pos[0] / 8] as int64 & 255) | lo) as int8
    pos[0] = pos[0] + 8
    out[pos[0] / 8] = ((out[pos[0] / 8] as int64 & 255) | hi) as int8
    pos[0] = pos[0] + 8
    let nlo: int64 = (~n) & 255
    let nhi: int64 = ((~n) >> 8) & 255
    out[pos[0] / 8] = ((out[pos[0] / 8] as int64 & 255) | nlo) as int8
    pos[0] = pos[0] + 8
    out[pos[0] / 8] = ((out[pos[0] / 8] as int64 & 255) | nhi) as int8
    pos[0] = pos[0] + 8
    // ruwe data
    let i: int64 = 0
    while i < n {
        out[pos[0] / 8 + i] = data[off + i]
        i = i + 1
    }
    pos[0] = pos[0] + n * 8
}

// Compresseer bytes naar een gzip-container (RFC 1952) met stored-blocks.
// level wordt geaccepteerd voor API-compat maar genegeerd (stored).
pub fn gzip_compress(data: *int8, len: int64, level: int64 = 6) -> *GzBuf {
    if data == null {
        return null
    }
    if len < 0 {
        return null
    }
    // Container-grootte: 10 header + (5 + len) stored-block + 8 trailer.
    let cap: int64 = 10 + 5 + len + 8
    let o: *GCObject = gc_alloc(cap, null, false)
    if o == null {
        return null
    }
    let out: *int8 = o.data as *int8
    let pos: *int64 = (o.data + 0) as *int64
    // POSitie-teller op een losse heap-alloc (geen veld in GzBuf):
    let pt: *GCObject = gc_alloc(8, null, false)
    if pt == null {
        return null
    }
    let p: *int64 = pt.data as *int64
    p[0] = 0

    // --- gzip-header (RFC 1952 2.3) ---
    out[0] = 31 as int8   // 0x1f
    out[1] = (-117) as int8  // 0x8b
    out[2] = 8 as int8    // CM = deflate
    out[3] = 0 as int8    // FLG = 0
    out[4] = 0 as int8    // MTIME lo
    out[5] = 0 as int8
    out[6] = 0 as int8
    out[7] = 0 as int8    // MTIME hi
    out[8] = 0 as int8    // XFL = 0
    out[9] = 255 as int8  // OS = unknown
    p[0] = 80  // header is 10 bytes = 80 bits

    // --- DEFLATE-stored-block(s) ---
    // Max 65535 per block; meerdere blocks alleen als len > 65535.
    let done: int64 = 0
    while done < len or done == 0 {
        let chunk: int64 = len - done
        if chunk > 65535 {
            chunk = 65535
        }
        let is_final: bool = (done + chunk) >= len
        gz_stored_block(out, p, is_final, data, done, chunk)
        done = done + chunk
        if is_final {
            break
        }
    }

    // --- trailer: CRC32 + ISIZE (little-endian) ---
    let crc: int64 = crc32(data, len)
    out[p[0] / 8 + 0] = ((crc) & 255) as int8
    out[p[0] / 8 + 1] = ((crc >> 8) & 255) as int8
    out[p[0] / 8 + 2] = ((crc >> 16) & 255) as int8
    out[p[0] / 8 + 3] = ((crc >> 24) & 255) as int8
    out[p[0] / 8 + 4] = (len & 255) as int8
    out[p[0] / 8 + 5] = ((len >> 8) & 255) as int8
    out[p[0] / 8 + 6] = ((len >> 16) & 255) as int8
    out[p[0] / 8 + 7] = ((len >> 24) & 255) as int8
    p[0] = p[0] + 64  // trailer = 8 bytes = 64 bits (gz_new rapporteerde len zonder trailer)

    return gz_new(out, p[0] / 8)
}

// ---------------------------------------------------------------
// Decompressie: volledige INFLATE (stored + fixed + dynamic)
// ---------------------------------------------------------------

// Bouw een Huffman-decodeboom uit code-lengtes (RFC 1951 3.2.2):
// next-code-array + per-bit node-uitbreiding. Bomen als *int64-arrays:
// [node*3+0]=left, [node*3+1]=right, [node*3+2]=sym (-1 = internal).
fn huff_build(lens: *int64, nsym: int64, max_nodes: int64) -> *int64 {
    let o: *GCObject = gc_alloc(max_nodes * 3 * 8, null, false)
    if o == null {
        return null
    }
    let tree: *int64 = o.data as *int64
    let i: int64 = 0
    while i < max_nodes * 3 {
        tree[i] = -1
        i = i + 1
    }
    // code-lengte-telling + next_code (RFC 1951 3.2.2)
    let co: *GCObject = gc_alloc(16 * 8 + 16 * 8, null, false)
    if co == null {
        return null
    }
    let count: *int64 = co.data as *int64
    let next: *int64 = (co.data + 16 * 8) as *int64
    i = 0
    while i < 16 {
        count[i] = 0
        next[i] = 0
        i = i + 1
    }
    i = 0
    while i < nsym {
        if lens[i] > 0 {
            count[lens[i]] = count[lens[i]] + 1
        }
        i = i + 1
    }
    i = 1
    while i < 16 {
        next[i] = (next[i - 1] + count[i - 1]) << 1
        i = i + 1
    }
    // Vul de boom met LINEAIRE node-allocatie: node 0 = root (bladrijke
    // symbolen krijgen verse nodes).
    // NOO-3455 root cause: de vorige versie certainde nieuwe child-nodes
    // via een huff_used()-herscan die bij een lege boom 0 opleverde: de
    // eerste child kreeg index 0 = DE ROOT ZELF. Elke volgende insert
    // liep via die self-loop terug naar de root en overschreef
    // tree[root+2], zodat ALLE codes naar het laatst ingevoegde symbool
    // decodeerden (dynamische headers bleven oneindig 18-repeats lezen,
    // bewijs gz_dbg3 M1_ERR_14).
    let next_node: int64 = 1
    i = 0
    while i < nsym {
        let l: int64 = lens[i]
        if l > 0 {
            let code: int64 = next[l]
            next[l] = next[l] + 1
            let node: int64 = 0
            let k: int64 = l - 1
            while k >= 0 {
                let bit: int64 = (code >> k) & 1
                let child: int64 = 0
                if bit == 0 {
                    child = tree[node * 3]
                } else {
                    child = tree[node * 3 + 1]
                }
                if child == -1 {
                    if next_node >= max_nodes {
                        return null
                    }
                    child = next_node
                    next_node = next_node + 1
                    if bit == 0 {
                        tree[node * 3] = child
                    } else {
                        tree[node * 3 + 1] = child
                    }
                }
                node = child
                k = k - 1
            }
            tree[node * 3 + 2] = i
        }
        i = i + 1
    }
    return tree
}

// Decodeer één symbool uit de stroom via de boom (MSB-first codes).
fn huff_decode(tree: *int64, buf: *int8, pos: *int64) -> int64 {
    let node: int64 = 0
    let guard: int64 = 0
    while tree[node * 3 + 2] == -1 {
        if pos[0] >= buf_len_bytes(buf) * 8 {
            return -1
        }
        let bit: int64 = bit_read(buf, pos, 1)
        if bit == 0 {
            node = tree[node * 3]
        } else {
            node = tree[node * 3 + 1]
        }
        if node == -1 {
            return -1
        }
        guard = guard + 1
        if guard > 4096 {
            return -1
        }
    }
    return tree[node * 3 + 2]
}

// helper: lengte in bytes van een *int8-buffer (weknown-lengte meegedaan)
fn buf_len_bytes(buf: *int8) -> int64 {
    return BUFLEN[0]
}

// globale buffer-lengte voor de inflate-stroom (set per aanroep)
let BUFLEN: *int64 = null

fn set_buflen(n: int64) -> void {
    if BUFLEN == null {
        let o: *GCObject = gc_alloc(8, null, false)
        BUFLEN = o.data as *int64
    }
    BUFLEN[0] = n
}

// Dynamic-Huffman header-decode (RFC 1951 3.2.7): HLIT/HDIST/HCLEN +
// code-lengtes. Geeft -1 bij fout.
fn inflate_dynamic_header(buf: *int8, pos: *int64, out: *int8, out_pos: *int64, out_cap: int64) -> int64 {
    let hlit: int64 = bit_read(buf, pos, 5) + 257
    let hdist: int64 = bit_read(buf, pos, 5) + 1
    let hclen: int64 = bit_read(buf, pos, 4) + 4
    if hlit > 288 or hdist > 30 {
        return -1
    }
    let cl_order_o: *GCObject = gc_alloc(19 * 8, null, false)
    if cl_order_o == null {
        return -1
    }
    let cl_order: *int64 = cl_order_o.data as *int64
    // RFC 1951 3.2.7 canonieke volgorde (19 entries):
    // 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15
    cl_order[0] = 16
    cl_order[1] = 17
    cl_order[2] = 18
    cl_order[3] = 0
    cl_order[4] = 8
    cl_order[5] = 7
    cl_order[6] = 9
    cl_order[7] = 6
    cl_order[8] = 10
    cl_order[9] = 5
    cl_order[10] = 11
    cl_order[11] = 4
    cl_order[12] = 12
    cl_order[13] = 3
    cl_order[14] = 13
    cl_order[15] = 2
    cl_order[16] = 14
    cl_order[17] = 1
    cl_order[18] = 15
    let cl_lens_o: *GCObject = gc_alloc(19 * 8, null, false)
    if cl_lens_o == null {
        return -1
    }
    let cl_lens: *int64 = cl_lens_o.data as *int64
    let i: int64 = 0
    while i < 19 {
        cl_lens[i] = 0
        i = i + 1
    }
    i = 0
    while i < hclen {
        cl_lens[cl_order[i]] = bit_read(buf, pos, 3)
        i = i + 1
    }
    let cl_tree: *int64 = huff_build(cl_lens, 19, 40)
    if cl_tree == null {
        return -1
    }
    // decode HLIT+HDIST code-lengtes
    let total: int64 = hlit + hdist
    let ll_o: *GCObject = gc_alloc(288 * 8, null, false)
    if ll_o == null {
        return -1
    }
    let litlen: *int64 = ll_o.data as *int64
    let ld_o: *GCObject = gc_alloc(32 * 8, null, false)
    if ld_o == null {
        return -1
    }
    let dists: *int64 = ld_o.data as *int64
    i = 0
    while i < total {
        if i >= hlit + 32 {
            return -1
        }
        let sym: int64 = huff_decode(cl_tree, buf, pos)
        if sym == -1 {
            return -1
        }
        if sym < 16 {
            if i < hlit {
                litlen[i] = sym
            } else {
                dists[i - hlit] = sym
            }
            i = i + 1
        } else if sym == 16 {
            let prev: int64 = 0
            if i > 0 {
                prev = litlen[i - 1]
            }
            let rep: int64 = 3 + bit_read(buf, pos, 2)
            let j: int64 = 0
            while j < rep {
                if i >= hlit + 32 {
                    return -1
                }
                if i < hlit {
                    litlen[i] = prev
                } else {
                    dists[i - hlit] = prev
                }
                i = i + 1
                j = j + 1
            }
        } else if sym == 17 {
            let rep: int64 = 3 + bit_read(buf, pos, 3)
            let j: int64 = 0
            while j < rep {
                if i >= hlit + 32 {
                    return -1
                }
                if i < hlit {
                    litlen[i] = 0
                } else {
                    dists[i - hlit] = 0
                }
                i = i + 1
                j = j + 1
            }
        } else {
            // 18
            let rep: int64 = 11 + bit_read(buf, pos, 7)
            let j: int64 = 0
            while j < rep {
                if i >= hlit + 32 {
                    return -1
                }
                if i < hlit {
                    litlen[i] = 0
                } else {
                    dists[i - hlit] = 0
                }
                i = i + 1
                j = j + 1
            }
        }
    }
    // bouw de twee echte bomen
    let lt: *int64 = huff_build(litlen, hlit, 600)
    if lt == null {
        return -1
    }
    let dt: *int64 = huff_build(dists, hdist, 64)
    if dt == null {
        return -1
    }
    return sym_loop(lt, dt, buf, pos, out, out_pos, out_cap, 0)
}

// Vaste Huffman-boom (RFC 1951 3.2.6): lengtes 0-143=8, 144-255=9,
// 256-279=7, 280-287=8; distances 0-29 = 5 bits (alleen 0-29 geldig).
// Kern-symbol-lus voor één Huffman-block (fixed of dynamic): de bomen zijn
// al gebouwd, bfinal/btype zijn al geconsumeerd door inflate_blocks.
// Decodeert literal/length/distance-symbolen tot end-of-block (256).
// Geeft aantal geschreven bytes terug (aanvullend op wrote0), -1 bij fout.
fn sym_loop(lt: *int64, dt: *int64, buf: *int8, pos: *int64, out: *int8, out_pos: *int64, out_cap: int64, wrote0: int64) -> int64 {
    let wrote: int64 = wrote0
    let running: bool = true
    while running {
        let sym: int64 = huff_decode(lt, buf, pos)
        if sym == -1 {
            return -1
        }
        if sym == 256 {
            running = false
        } else if sym < 256 {
            if wrote >= out_cap {
                return -1
            }
            out[out_pos[0]] = sym as int8
            out_pos[0] = out_pos[0] + 1
            wrote = wrote + 1
        } else {
            // length/distance-match (overlappend toegestaan: byte-voor-byte)
            let length: int64 = len_base(sym) + bit_read(buf, pos, len_extra(sym))
            let dsym: int64 = huff_decode(dt, buf, pos)
            if dsym == -1 or dsym > 29 {
                return -1
            }
            let dist: int64 = dist_base(dsym) + bit_read(buf, pos, dist_extra(dsym))
            if dist > wrote {
                return -1
            }
            let i: int64 = 0
            while i < length {
                if wrote >= out_cap {
                    return -1
                }
                out[out_pos[0]] = out[out_pos[0] - dist]
                out_pos[0] = out_pos[0] + 1
                wrote = wrote + 1
                i = i + 1
            }
        }
    }
    return wrote
}

// ---------------------------------------------------------------
// Publieke decompressie-API
// ---------------------------------------------------------------

pub fn gzip_decompress(data: *int8, len: int64) -> *GzBuf {
    if data == null || len < 10 {
        return null
    }
    // magic + CM
    if (data[0] as int64 & 255) != 31 {
        return null
    }
    if (data[1] as int64 & 255) != 139 {
        return null
    }
    if (data[2] as int64 & 255) != 8 {
        return null
    }
    // header-skip: FLG-bits FEXTRA/FNAME/FCOMMENT
    let flg: int64 = data[3] as int64 & 255
    let hpos: int64 = 10
    if (flg & 4) != 0 {
        if hpos + 2 > len {
            return null
        }
        let xlen: int64 = (data[hpos] as int64 & 255) | ((data[hpos + 1] as int64 & 255) << 8)
        hpos = hpos + 2 + xlen
    }
    if (flg & 8) != 0 {
        while hpos < len and data[hpos] as int64 != 0 {
            hpos = hpos + 1
        }
        hpos = hpos + 1
    }
    if (flg & 16) != 0 {
        while hpos < len and data[hpos] as int64 != 0 {
            hpos = hpos + 1
        }
        hpos = hpos + 1
    }
    if hpos + 8 > len {
        return null
    }
    // ISIZE uit trailer (ongeacht FHCRC: trailer is laatste 8 bytes)
    let isize: int64 = (data[len - 4] as int64 & 255) | ((data[len - 3] as int64 & 255) << 8) | ((data[len - 2] as int64 & 255) << 16) | ((data[len - 1] as int64 & 255) << 24)
    if isize < 0 {
        return null
    }
    // output exact gesiseerd via ISIZE, + safety-margin voor ISIZE-leugels
    let cap: int64 = isize + 64
    let o: *GCObject = gc_alloc(cap, null, false)
    if o == null {
        return null
    }
    let out: *int8 = o.data as *int8
    let pos_o: *int64 = (o + cap + 8) as *int64
    // POSitie-tellers op heap:
    let pt: *GCObject = gc_alloc(16, null, false)
    if pt == null {
        return null
    }
    let pp: *int64 = pt.data as *int64
    pp[0] = hpos * 8
    pp[1] = 0
    set_buflen(len)
    // pp + 1 = adres van pp[1] (element-offset op *int64); was foutief pp + 8
    // (= byte 64, buiten de 16-byte alloc -> inflate schreef out_pos elders ->
    // decompress gaf null terug)
    let r: *GzBuf = inflate_run(data, pp, out, pp + 1, cap)
    if r == null {
        return null
    }
    // Trailer-verificatie (RFC 1952): CRC32 + ISIZE zijn de laatste 8 bytes.
    // Tot hier werd alleen ISIZE gelezen (voor de capaciteit) en de CRC
    // genegeerd: een 1-byte-CRC-mutant gaf stil een geldig resultaat terug
    // (bewijs gz_probe crc_corrupt_null). Nu: CRC over de decompressed output
    // moet exact de trailer-CRC zijn en de output-lengte exact ISIZE, anders
    // null.
    let want: int64 = (data[len - 8] as int64 & 255)
        | ((data[len - 7] as int64 & 255) << 8)
        | ((data[len - 6] as int64 & 255) << 16)
        | ((data[len - 5] as int64 & 255) << 24)
    if crc32(r.data, r.len) != want {
        return null
    }
    if r.len != isize {
        return null
    }
    return r
}

// Entrypoint voor de inflate-machinery (houdt posities in pp[0]=bitpos,
// pp[1]=out_pos).
fn inflate_run(buf: *int8, pp: *int64, out: *int8, out_pos: *int64, out_cap: int64) -> *GzBuf {
    let r: int64 = inflate_blocks(buf, pp, out, out_pos, out_cap)
    if r == -1 {
        return null
    }
    return gz_new(out, out_pos[0])
}

// Block-loop: stored/fixed/dynamic tot BFINAL.
fn inflate_blocks(buf: *int8, pp: *int64, out: *int8, out_pos: *int64, out_cap: int64) -> int64 {
    let wrote: int64 = 0
    let running: bool = true
    while running {
        let bfinal: int64 = bit_read(buf, pp, 1)
        let btype: int64 = bit_read(buf, pp, 2)
        if btype == 0 {
            let align: int64 = pp[0] % 8
            if align != 0 {
                bit_read(buf, pp, 8 - align)
            }
            let byte_i: int64 = pp[0] / 8
            let blen: int64 = (buf[byte_i] as int64 & 255) | ((buf[byte_i + 1] as int64 & 255) << 8)
            // pp[0] stond op byte_i (na LEN lo); spring naar ná LEN(2)+NLEN(2):
            pp[0] = (byte_i + 4) * 8
            byte_i = byte_i + 4
            let i: int64 = 0
            while i < blen {
                if wrote + i >= out_cap {
                    return -1
                }
                out[out_pos[0]] = buf[byte_i]
                out_pos[0] = out_pos[0] + 1
                byte_i = byte_i + 1
                i = i + 1
            }
            // pp[0] meenemen tot ná de gekopieerde data: zonder deze regel
            // bleef de bitpositie op de blok-header staan en werd de volgende
            // blok-header uit de DAT A gelezen (NOO-3455: multi-block random
            // 70000 faalde; zeros passeerden bij toeval doordat lege 5-byte
            // blokken door de nullen heen skippen tot de echte blok-2-header;
            // bewijs gz_tr + gz_rob).
            pp[0] = pp[0] + blen * 8
            wrote = wrote + blen
        } else if btype == 1 {
            let r: int64 = inflate_fixed_stream(buf, pp, out, out_pos, out_cap, wrote)
            if r == -1 {
                return -1
            }
            wrote = r
        } else if btype == 2 {
            let r: int64 = inflate_dynamic_header(buf, pp, out, out_pos, out_cap)
            if r == -1 {
                return -1
            }
            wrote = r
        } else {
            return -1
        }
        if bfinal == 1 {
            running = false
        }
    }
    return wrote
}

// Fixed-Huffman-stream tot end-of-block; geeft totale wrote terug.
fn inflate_fixed_stream(buf: *int8, pp: *int64, out: *int8, out_pos: *int64, out_cap: int64, wrote0: int64) -> int64 {
    let lt: *int64 = fixed_tree()
    if lt == null {
        return -1
    }
    let dt: *int64 = fixed_dist_tree()
    if dt == null {
        return -1
    }
    return sym_loop(lt, dt, buf, pp, out, out_pos, out_cap, wrote0)
}

let FIXED_LT: *int64 = null
let FIXED_DT: *int64 = null

fn fixed_tree() -> *int64 {
    if FIXED_LT != null {
        return FIXED_LT
    }
    let ll_o: *GCObject = gc_alloc(288 * 8, null, false)
    if ll_o == null {
        return null
    }
    let litlen: *int64 = ll_o.data as *int64
    let i: int64 = 0
    while i < 288 {
        if i < 144 {
            litlen[i] = 8
        } else if i < 256 {
            litlen[i] = 9
        } else if i < 280 {
            litlen[i] = 7
        } else {
            litlen[i] = 8
        }
        i = i + 1
    }
    FIXED_LT = huff_build(litlen, 288, 600)
    return FIXED_LT
}

fn fixed_dist_tree() -> *int64 {
    if FIXED_DT != null {
        return FIXED_DT
    }
    let dt_o: *GCObject = gc_alloc(32 * 8, null, false)
    if dt_o == null {
        return null
    }
    let dists: *int64 = dt_o.data as *int64
    let i: int64 = 0
    while i < 30 {
        dists[i] = 5
        i = i + 1
    }
    FIXED_DT = huff_build(dists, 30, 64)
    return FIXED_DT
}

// ---------------------------------------------------------------
// File-convenience (oude API-vorm zoveel mogelijk behouden)
// ---------------------------------------------------------------

// Comprimeer een bestand naar gzip (stored-blocks).
pub fn gzip_file(source: str, dest: str) -> bool {
    let fh: int = open(source, "r")
    if fh < 0 {
        return false
    }
    let sz: int64 = size(source)
    close(fh)
    if sz <= 0 {
        return false
    }
    let o: *GCObject = gc_alloc(sz, null, false)
    if o == null {
        return false
    }
    let data: *int8 = o.data as *int8
    let fh2: int = open(source, "rb")
    if fh2 < 0 {
        return false
    }
    let nread: int = read_bytes_into(fh2, data as int64, sz)
    close(fh2)
    if nread != sz as int {
        return false
    }
    let gz: *GzBuf = gzip_compress(data, sz, 6)
    if gz == null {
        return false
    }
    let ofh: int = open(dest, "wb")
    if ofh < 0 {
        return false
    }
    let nwritten: int = write_bytes(ofh, gz.data as int64, gz.len)
    close(ofh)
    return nwritten == gz.len as int
}

// Decomprimeer een gzip-bestand.
pub fn gunzip_file(source: str, dest: str) -> bool {
    let fh: int = open(source, "rb")
    if fh < 0 {
        return false
    }
    let sz: int64 = size(source)
    close(fh)
    if sz <= 0 {
        return false
    }
    let o: *GCObject = gc_alloc(sz, null, false)
    if o == null {
        return false
    }
    let data: *int8 = o.data as *int8
    let fh2: int = open(source, "rb")
    if fh2 < 0 {
        return false
    }
    let nread: int = read_bytes_into(fh2, data as int64, sz)
    close(fh2)
    if nread != sz as int {
        return false
    }
    let plain: *GzBuf = gzip_decompress(data, sz)
    if plain == null {
        return false
    }
    let ofh: int = open(dest, "wb")
    if ofh < 0 {
        return false
    }
    let nwritten: int = write_bytes(ofh, plain.data as int64, plain.len)
    close(ofh)
    return nwritten == plain.len as int
}

pub fn gzip_is_compressed(data: *int8, len: int64) -> bool {
    if data == null || len < 2 {
        return false
    }
    return (data[0] as int64 & 255) == 31 and (data[1] as int64 & 255) == 139
}

pub fn gzip_version() -> str {
    return "NC 1.0"
}