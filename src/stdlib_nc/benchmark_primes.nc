// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_primes.nc — Sieve of Eratosthenes (byte-optimized)
// Uses get8/set8 for 1-byte elements instead of 8-byte int64_t
fn main() -> i64 {
    let n = 1000000
    let sieve = alloc(n)  // alloc gives n*8 bytes, we use first n as byte array
    let i = 0
    while i < n {
        set8(sieve, i, 1)
        i = i + 1
    }
    set8(sieve, 0, 0)
    set8(sieve, 1, 0)

    let p = 2
    while p < n {
        if get8(sieve, p) == 1 {
            let m = p * p
            while m < n {
                set8(sieve, m, 0)
                m = m + p
            }
        }
        p = p + 1
    }

    let count = 0
    i = 0
    while i < n {
        if get8(sieve, i) == 1 {
            count = count + 1
        }
        i = i + 1
    }
    return count
}
