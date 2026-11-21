// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_vecdot.nc — Vectorized dot product (Mojo-style SIMD benchmark)
// Tests AVX-512 auto-vectorization via vec_dot inline function
fn main() -> i64 {
    let n = 10000000
    let a = alloc(n)
    let b = alloc(n)
    let i = 0
    while i < n {
        set(a, i, i % 1000)
        set(b, i, (i * 7) % 1000)
        i = i + 1
    }
    return vec_dot(a, b, n)
}
