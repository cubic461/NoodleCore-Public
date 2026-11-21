// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// ============================================================
// turboquant.nc — TurboQuant Vector Quantization (Laag 1-5)
// ============================================================
// Volledige pipeline: normalize → quantize → store → search
// Compileert naar native C via de NC compiler.
// ============================================================

// ============================================================
// Laag 1: L2 Normalisatie
// ============================================================

fn l2_norm(vec: [float], n: int) -> float {
    let sum_sq: float = 0.0
    let i: int = 0
    while (i < n) {
        sum_sq = sum_sq + vec[i] * vec[i]
        i = i + 1
    }
    let x: float = sum_sq * 0.5 + 0.001
    let j: int = 0
    while (j < 20) {
        x = 0.5 * (x + sum_sq / x)
        j = j + 1
    }
    return x
}

fn normalize_to(vec: [float], out: [float], n: int) -> int {
    let norm: float = l2_norm(vec, n)
    let i: int = 0
    while (i < n) {
        out[i] = vec[i] / norm
        i = i + 1
    }
    return 0
}

// ============================================================
// Laag 2: 4-bit Scalar Quantisatie
// ============================================================

fn quantize_scalar(val: float, min_val: float, max_val: float) -> int {
    let range: float = max_val - min_val
    if (range < 0.0001) { return 0 }
    let normalized: float = (val - min_val) / range
    return to_int(normalized * 15.0)
}

fn dequantize_scalar(code: int, min_val: float, max_val: float) -> float {
    let range: float = max_val - min_val
    let step: float = range / 15.0
    return min_val + to_float(code) * step
}

fn quantize_vec(vec: [float], codes: [int], n: int, min_val: float, max_val: float) -> int {
    let i: int = 0
    while (i < n) {
        codes[i] = quantize_scalar(vec[i], min_val, max_val)
        i = i + 1
    }
    return 0
}

// ============================================================
// Laag 3: Dot Product
// ============================================================

pub fn dot_product(a: [float], b: [float], n: int) -> float {
    let result: float = 0.0
    let i: int = 0
    while (i < n) {
        result = result + a[i] * b[i]
        i = i + 1
    }
    return result
}

// ============================================================
// Laag 4: LUT-based Quantized Dot Product
// ============================================================

fn build_lut(lut: [float], min_val: float, max_val: float) -> int {
    let i: int = 0
    while (i < 16) {
        let j: int = 0
        while (j < 16) {
            let a: float = dequantize_scalar(i, min_val, max_val)
            let b: float = dequantize_scalar(j, min_val, max_val)
            lut[i * 16 + j] = a * b
            j = j + 1
        }
        i = i + 1
    }
    return 0
}

fn score_quantized(codes_a: [int], codes_b: [int], n: int, lut: [float]) -> float {
    let score: float = 0.0
    let i: int = 0
    while (i < n) {
        score = score + lut[codes_a[i] * 16 + codes_b[i]]
        i = i + 1
    }
    return score
}

// ============================================================
// Laag 5: Vector Store + Symmetric Search (LUT)
// ============================================================
// Slaat gequantiseerde vectoren op in een flat database array.
// Symmetric search: query wordt ook gequantiseerd, LUT scoring.

// Voeg een vector toe aan de database (quantized codes)
// db: flat array van codes, db[n_stored * dim + d] = code
fn add_vector(db: [int], n_stored: int, codes: [int], dim: int) -> int {
    let d: int = 0
    while (d < dim) {
        db[n_stored * dim + d] = codes[d]
        d = d + 1
    }
    return 0
}

// ============================================================
// Laag 5b: Packed 4-bit Storage (16 codes per int64)
// ============================================================
// Pack 16 4-bit codes in één int64_t.
// 128D vector = 8 int64_t's i.p.v. 128 int64_t's (16× minder memory).

// Pack 16 codes into one int64_t
fn pack_codes16(codes: [int], offset: int) -> int {
    let packed: int = 0
    let i: int = 0
    while (i < 16) {
        packed = packed | (codes[offset + i] << (i * 4))
        i = i + 1
    }
    return packed
}

// Unpack a single 4-bit code from a packed int64_t
fn unpack_code(packed: int, pos: int) -> int {
    return (packed >> (pos * 4)) & 15
}

// Pack a full vector into the packed database
// db_packed: flat array of int64_t, 1 per 16 dimensions
fn pack_vector(db_packed: [int], n_stored: int, codes: [int], dim: int) -> int {
    let n_words: int = dim / 16
    let w: int = 0
    while (w < n_words) {
        db_packed[n_stored * n_words + w] = pack_codes16(codes, w * 16)
        w = w + 1
    }
    return 0
}

// Symmetric search over packed database
fn search_packed(db_packed: [int], n_stored: int, query_codes: [int], dim: int, lut: [float]) -> int {
    let n_words: int = dim / 16
    let best_idx: int = 0
    let best_score: float = -999.0
    let v: int = 0
    while (v < n_stored) {
        let score: float = 0.0
        let w: int = 0
        while (w < n_words) {
            let packed: int = db_packed[v * n_words + w]
            let d: int = 0
            while (d < 16) {
                let code: int = (packed >> (d * 4)) & 15
                score = score + lut[query_codes[w * 16 + d] * 16 + code]
                d = d + 1
            }
            w = w + 1
        }
        if (score > best_score) {
            best_score = score
            best_idx = v
        }
        v = v + 1
    }
    return best_idx
}

// Asymmetric search over packed database (float query vs quantized db)
fn search_packed_asym(db_packed: [int], n_stored: int, query: [float], dim: int, min_val: float, max_val: float) -> int {
    let n_words: int = dim / 16
    let best_idx: int = 0
    let best_score: float = -999.0
    let v: int = 0
    while (v < n_stored) {
        let score: float = 0.0
        let w: int = 0
        while (w < n_words) {
            let packed: int = db_packed[v * n_words + w]
            let d: int = 0
            while (d < 16) {
                let code: int = (packed >> (d * 4)) & 15
                let dq_val: float = dequantize_scalar(code, min_val, max_val)
                score = score + dq_val * query[w * 16 + d]
                d = d + 1
            }
            w = w + 1
        }
        if (score > best_score) {
            best_score = score
            best_idx = v
        }
        v = v + 1
    }
    return best_idx
}

// ============================================================
// Laag 5c: Query LUT (QLUT) — Asymmetric search optimized
// ============================================================
// Precompute dequant(code) * query[d] for each (d, code) pair.
// Inner loop becomes pure array lookup: score += qlut[d*16 + code].
// Cost: D*16 multiply+dequant per query (12K for 768D)
// vs D*N dequant+multiply per query (7.68M for 10K×768D)

// Build query LUT: qlut[d*16 + c] = dequant(c) * query[d]
fn build_qlut(query: [float], dim: int, qlut: [float], min_val: float, max_val: float) -> int {
    let d: int = 0
    while (d < dim) {
        let c: int = 0
        while (c < 16) {
            let dq: float = dequantize_scalar(c, min_val, max_val)
            qlut[d * 16 + c] = dq * query[d]
            c = c + 1
        }
        d = d + 1
    }
    return 0
}

// Search packed DB with pre-built QLUT — pure lookup, no multiply
// Uses 4 independent accumulators to break serial dependency chain.
// CPU can execute 4 vaddsd in parallel (out-of-order execution).
fn search_packed_qlut(db_packed: [int], n_stored: int, dim: int, qlut: [float]) -> int {
    let n_words: int = dim / 16
    let best_idx: int = 0
    let best_score: float = -999.0
    let v: int = 0
    while (v < n_stored) {
        let s0: float = 0.0
        let s1: float = 0.0
        let s2: float = 0.0
        let s3: float = 0.0
        let w: int = 0
        while (w < n_words) {
            let packed: int = db_packed[v * n_words + w]
            // Unrolled 4-way: each sX is independent → CPU pipelines them
            let code0: int = (packed >> 0) & 15
            let code1: int = (packed >> 4) & 15
            let code2: int = (packed >> 8) & 15
            let code3: int = (packed >> 12) & 15
            s0 = s0 + qlut[(w * 16 + 0) * 16 + code0]
            s1 = s1 + qlut[(w * 16 + 1) * 16 + code1]
            s2 = s2 + qlut[(w * 16 + 2) * 16 + code2]
            s3 = s3 + qlut[(w * 16 + 3) * 16 + code3]

            let code4: int = (packed >> 16) & 15
            let code5: int = (packed >> 20) & 15
            let code6: int = (packed >> 24) & 15
            let code7: int = (packed >> 28) & 15
            s0 = s0 + qlut[(w * 16 + 4) * 16 + code4]
            s1 = s1 + qlut[(w * 16 + 5) * 16 + code5]
            s2 = s2 + qlut[(w * 16 + 6) * 16 + code6]
            s3 = s3 + qlut[(w * 16 + 7) * 16 + code7]

            let code8: int = (packed >> 32) & 15
            let code9: int = (packed >> 36) & 15
            let code10: int = (packed >> 40) & 15
            let code11: int = (packed >> 44) & 15
            s0 = s0 + qlut[(w * 16 + 8) * 16 + code8]
            s1 = s1 + qlut[(w * 16 + 9) * 16 + code9]
            s2 = s2 + qlut[(w * 16 + 10) * 16 + code10]
            s3 = s3 + qlut[(w * 16 + 11) * 16 + code11]

            let code12: int = (packed >> 48) & 15
            let code13: int = (packed >> 52) & 15
            let code14: int = (packed >> 56) & 15
            let code15: int = (packed >> 60) & 15
            s0 = s0 + qlut[(w * 16 + 12) * 16 + code12]
            s1 = s1 + qlut[(w * 16 + 13) * 16 + code13]
            s2 = s2 + qlut[(w * 16 + 14) * 16 + code14]
            s3 = s3 + qlut[(w * 16 + 15) * 16 + code15]
            w = w + 1
        }
        let score: float = s0 + s1 + s2 + s3
        if (score > best_score) {
            best_score = score
            best_idx = v
        }
        v = v + 1
    }
    return best_idx
}

// Search packed DB: algebraic decomposition + 4 accumulators.
// Wiskunde trick: score = Σ(min + code*step)*q = min*Σq + step*Σ(code*q)
// min*Σq = constant per query → eenmalig berekenen
// step_q[d] = step * query[d] → eenmalig precompute
// Inner loop: s += to_float(code) * step_q[d] — slechts 2 ops!
fn search_packed_fast(db_packed: [int], n_stored: int, query: [float], dim: int,
                      min_val: float, max_val: float) -> int {
    let n_words: int = dim / 16
    let step: float = (max_val - min_val) / 15.0
    let best_idx: int = 0
    let best_score: float = -999.0

    // Precompute step_q[d] = step * query[d] and sum_q = Σquery[d]
    let step_q: [float] = [0.0; 2048]
    let sum_q: float = 0.0
    let dp: int = 0
    while (dp < dim) {
        step_q[dp] = step * query[dp]
        sum_q = sum_q + query[dp]
        dp = dp + 1
    }
    // Constant offset: min_val * sum_q
    let bias: float = min_val * sum_q

    // dq_lut[16]: float waarden 0.0..15.0. Voorkomt vcvtsi2sd in hot loop.
    let dq_lut: [float] = [0.0; 16]
    let ci: int = 0
    while (ci < 16) {
        dq_lut[ci] = to_float(ci)
        ci = ci + 1
    }

    let v: int = 0
    while (v < n_stored) {
        let s0: float = 0.0
        let s1: float = 0.0
        let s2: float = 0.0
        let s3: float = 0.0
        let base: int = v * n_words
        let w: int = 0
        while (w < n_words) {
            let packed: int = db_packed[base + w]
            let qb: int = w * 16
            // Groep 0: codes 0-3
            let code0: int = packed & 15
            let code1: int = (packed >> 4) & 15
            let code2: int = (packed >> 8) & 15
            let code3: int = (packed >> 12) & 15
            s0 = s0 + dq_lut[code0] * step_q[qb + 0]
            s1 = s1 + dq_lut[code1] * step_q[qb + 1]
            s2 = s2 + dq_lut[code2] * step_q[qb + 2]
            s3 = s3 + dq_lut[code3] * step_q[qb + 3]
            // Groep 1: codes 4-7
            let code4: int = (packed >> 16) & 15
            let code5: int = (packed >> 20) & 15
            let code6: int = (packed >> 24) & 15
            let code7: int = (packed >> 28) & 15
            s0 = s0 + dq_lut[code4] * step_q[qb + 4]
            s1 = s1 + dq_lut[code5] * step_q[qb + 5]
            s2 = s2 + dq_lut[code6] * step_q[qb + 6]
            s3 = s3 + dq_lut[code7] * step_q[qb + 7]
            // Groep 2: codes 8-11
            let code8: int = (packed >> 32) & 15
            let code9: int = (packed >> 36) & 15
            let code10: int = (packed >> 40) & 15
            let code11: int = (packed >> 44) & 15
            s0 = s0 + dq_lut[code8] * step_q[qb + 8]
            s1 = s1 + dq_lut[code9] * step_q[qb + 9]
            s2 = s2 + dq_lut[code10] * step_q[qb + 10]
            s3 = s3 + dq_lut[code11] * step_q[qb + 11]
            // Groep 3: codes 12-15
            let code12: int = (packed >> 48) & 15
            let code13: int = (packed >> 52) & 15
            let code14: int = (packed >> 56) & 15
            let code15: int = (packed >> 60) & 15
            s0 = s0 + dq_lut[code12] * step_q[qb + 12]
            s1 = s1 + dq_lut[code13] * step_q[qb + 13]
            s2 = s2 + dq_lut[code14] * step_q[qb + 14]
            s3 = s3 + dq_lut[code15] * step_q[qb + 15]
            w = w + 1
        }
        let score: float = (s0 + s1 + s2 + s3) + bias
        if (score > best_score) {
            best_score = score
            best_idx = v
        }
        v = v + 1
    }
    return best_idx
}

// 2D LUT search: verwerk 2 dimensies per byte-lookup.
// DB stored as packed bytes (2 codes per byte).
// LUT2[byte] = dq_lut[byte&15]*step_q[2*i] + dq_lut[byte>>4]*step_q[2*i+1]
// Inner loop: score += lut2[db_byte] — pure lookup, no compute!
fn build_2dlut(query: [float], dim: int, lut2: [float], min_val: float, max_val: float) -> int {
    let step: float = (max_val - min_val) / 15.0
    let npairs: int = dim / 2
    let i: int = 0
    while (i < npairs) {
        let sq0: float = step * query[i * 2]
        let sq1: float = step * query[i * 2 + 1]
        let lo: int = 0
        while (lo < 16) {
            let hi: int = 0
            while (hi < 16) {
                let byte_val: int = (hi << 4) | lo
                lut2[i * 256 + byte_val] = to_float(lo) * sq0 + to_float(hi) * sq1
                hi = hi + 1
            }
            lo = lo + 1
        }
        i = i + 1
    }
    return 0
}

// Pack codes into bytes (2 codes per byte)
fn pack_codes_to_bytes(db_codes: [int], n_stored: int, dim: int, db_bytes: [int]) -> int {
    let v: int = 0
    while (v < n_stored) {
        let npairs: int = dim / 2
        let b: int = 0
        while (b < npairs) {
            let lo: int = db_codes[v * dim + b * 2]
            let hi: int = db_codes[v * dim + b * 2 + 1]
            db_bytes[v * npairs + b] = (hi << 4) | lo
            b = b + 1
        }
        v = v + 1
    }
    return 0
}

fn search_packed_2dlut(db_bytes: [int], n_stored: int, dim: int, lut2: [float], min_val: float, max_val: float) -> int {
    let npairs: int = dim / 2
    let best_idx: int = 0
    let best_score: float = -999.0

    let v: int = 0
    while (v < n_stored) {
        let score: float = 0.0
        let base: int = v * npairs
        let b: int = 0
        while (b < npairs) {
            let bv: int = db_bytes[base + b]
            score = score + lut2[b * 256 + bv]
            b = b + 1
        }
        if (score > best_score) {
            best_score = score
            best_idx = v
        }
        v = v + 1
    }
    return best_idx
}

// Symmetric search: beide kanten gequantiseerd, LUT scoring
pub fn search(db: [int], n_stored: int, query_codes: [int], dim: int, lut: [float]) -> int {
    let best_idx: int = 0
    let best_score: float = -999.0
    let v: int = 0
    while (v < n_stored) {
        let score: float = 0.0
        let d: int = 0
        while (d < dim) {
            score = score + lut[query_codes[d] * 16 + db[v * dim + d]]
            d = d + 1
        }
        if (score > best_score) {
            best_score = score
            best_idx = v
        }
        v = v + 1
    }
    return best_idx
}

// ============================================================
// Laag 6: Asymmetric Search (float query vs quantized db)
// ============================================================
// Query blijft full-precision float. Database is 4-bit quantized.
// Score = som van dequant(db_code[d]) * query[d]
// Voordeel: query introduceert geen quantisatiefout → hogere recall.

fn score_asymmetric(db_codes: [int], query: [float], dim: int, min_val: float, max_val: float) -> float {
    let score: float = 0.0
    let d: int = 0
    while (d < dim) {
        let dq: float = dequantize_scalar(db_codes[d], min_val, max_val)
        score = score + dq * query[d]
        d = d + 1
    }
    return score
}

fn search_asymmetric(db: [int], n_stored: int, query: [float], dim: int, min_val: float, max_val: float) -> int {
    let best_idx: int = 0
    let best_score: float = -999.0
    let v: int = 0
    while (v < n_stored) {
        let score: float = 0.0
        let d: int = 0
        while (d < dim) {
            let dq: float = dequantize_scalar(db[v * dim + d], min_val, max_val)
            score = score + dq * query[d]
            d = d + 1
        }
        if (score > best_score) {
            best_score = score
            best_idx = v
        }
        v = v + 1
    }
    return best_idx
}

// ============================================================
// Test Suite (Laag 1-6)
// ============================================================

fn main() -> int {
    let errors: int = 0
    
    // --- Laag 1: L2 Normalisation ---
    let v1: [float] = [3.0, 4.0]
    if (to_int(l2_norm(v1, 2)) != 5) { return 201 }
    
    let normalized: [float] = [0.0, 0.0]
    normalize_to(v1, normalized, 2)
    if (to_int(l2_norm(normalized, 2) * 10.0) != 10) { return 202 }
    
    // --- Laag 2: Quantisation ---
    if (quantize_scalar(0.6, -1.0, 1.0) != 12) { return 203 }
    if (to_int(dequantize_scalar(12, -1.0, 1.0) * 10.0) != 6) { return 204 }
    
    // --- Laag 3: Dot Product ---
    let a: [float] = [1.0, 2.0, 3.0]
    let b: [float] = [4.0, 5.0, 6.0]
    if (to_int(dot_product(a, b, 3)) != 32) { return 205 }
    
    // --- Laag 4: LUT ---
    let lut: [float] = [
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
    ]
    build_lut(lut, -1.0, 1.0)
    if (to_int(lut[15 * 16 + 15] * 10.0) != 10) { return 206 }
    
    // --- Laag 5: Vector Store + Symmetric Search ---
    let dim: int = 2
    let db: [int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]  // 5 vectors * 2 dim = 10 slots
    
    let vec0: [float] = [1.0, 0.0]
    let codes0: [int] = [0, 0]
    quantize_vec(vec0, codes0, dim, -1.0, 1.0)
    add_vector(db, 0, codes0, dim)
    
    let vec1: [float] = [0.0, 1.0]
    let codes1: [int] = [0, 0]
    quantize_vec(vec1, codes1, dim, -1.0, 1.0)
    add_vector(db, 1, codes1, dim)
    
    let vec2: [float] = [-1.0, 0.0]
    let codes2: [int] = [0, 0]
    quantize_vec(vec2, codes2, dim, -1.0, 1.0)
    add_vector(db, 2, codes2, dim)
    
    // Symmetric: query [0.9, 0.1] → match vector 0
    let query: [float] = [0.9, 0.1]
    let query_codes: [int] = [0, 0]
    quantize_vec(query, query_codes, dim, -1.0, 1.0)
    let best: int = search(db, 3, query_codes, dim, lut)
    if (best != 0) { return 209 }
    
    let query2: [float] = [-0.9, 0.1]
    let query2_codes: [int] = [0, 0]
    quantize_vec(query2, query2_codes, dim, -1.0, 1.0)
    let best2: int = search(db, 3, query2_codes, dim, lut)
    if (best2 != 2) { return 210 }
    
    // --- Laag 6: Asymmetric Search ---
    // float query [0.95, 0.05] → should match vector 0 ([1.0, 0.0])
    // Asymmetric gebruikt float query, geen quantization noise op query
    let query_float: [float] = [0.95, 0.05]
    let best_asym: int = search_asymmetric(db, 3, query_float, dim, -1.0, 1.0)
    if (best_asym != 0) { return 211 }
    
    // float query [-0.95, 0.05] → should match vector 2 ([-1.0, 0.0])
    let query_float2: [float] = [-0.95, 0.05]
    let best_asym2: int = search_asymmetric(db, 3, query_float2, dim, -1.0, 1.0)
    if (best_asym2 != 2) { return 212 }
    
    // Asymmetric score test: score_asymmetric([15, 7], [1.0, 0.0])
    // = dequant(15)*1.0 + dequant(7)*0.0 = 1.0*1.0 + (-0.067)*0.0 = 1.0
    // to_int(1.0*10) = 10
    let single_codes: [int] = [15, 7]
    let single_query: [float] = [1.0, 0.0]
    let asym_score: float = score_asymmetric(single_codes, single_query, 2, -1.0, 1.0)
    if (to_int(asym_score * 10.0) != 10) { return 213 }
    
    // Asymmetric should resolve ties better than symmetric.
    // With dim=2, query [0.4, 0.9]:
    //   vs vec0 [1,0]: dequant(15)*0.4 + dequant(7)*0.9 = 1.0*0.4 + (-0.067)*0.9 = 0.34
    //   vs vec1 [0,1]: dequant(7)*0.4 + dequant(15)*0.9 = (-0.067)*0.4 + 1.0*0.9 = 0.873
    //   vs vec2 [-1,0]: dequant(0)*0.4 + dequant(7)*0.9 = (-1.0)*0.4 + (-0.067)*0.9 = -0.46
    // → best = vec1 (index 1)
    let query_float3: [float] = [0.4, 0.9]
    let best_asym3: int = search_asymmetric(db, 3, query_float3, dim, -1.0, 1.0)
    if (best_asym3 != 1) { return 214 }
    
    // --- Laag 5b: Packed 4-bit Storage ---
    // Pack test: pack 16 codes [0,1,2,...,15] into one int64
    let codes16: [int] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    let packed: int = pack_codes16(codes16, 0)
    // Unpack a few positions
    if (unpack_code(packed, 0) != 0) { return 215 }
    if (unpack_code(packed, 5) != 5) { return 216 }
    if (unpack_code(packed, 12) != 12) { return 217 }
    if (unpack_code(packed, 15) != 15) { return 218 }
    
    // --- Laag 5d: 2D LUT ---
    // Test build_2dlut: dim=4, query=[0.5, -0.3, 0.8, -0.1]
    let q2d: [float] = [0.5, -0.3, 0.8, -0.1]
    let lut2: [float] = [0.0; 512]
    let _br: int = build_2dlut(q2d, 4, lut2, -1.0, 1.0)
    // step = 2.0/15 = 0.1333
    // pair 0: sq0 = 0.1333*0.5 = 0.0667, sq1 = 0.1333*(-0.3) = -0.04
    // lut2[0*256 + 9] = 9*0.0667 + 0*(-0.04) = 0.6
    let v_lut: float = lut2[0 * 256 + 9]
    if (v_lut < 0.59 || v_lut > 0.61) { return 219 }
    
    // Test pack_codes_to_bytes: codes [9,0,4,3] → bytes [9, 52]
    let codes_2d: [int] = [9, 0, 4, 3]
    let db_bytes: [int] = [0; 2]
    let _pr: int = pack_codes_to_bytes(codes_2d, 1, 4, db_bytes)
    // pair 0: lo=9, hi=0 → byte = (0<<4)|9 = 9
    // pair 1: lo=4, hi=3 → byte = (3<<4)|4 = 52
    if (db_bytes[0] != 9) { return 220 }
    if (db_bytes[1] != 52) { return 221 }
    
    return 0  // ALL TESTS PASS
}
