// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_fib_iterative.nc — Iterative fibonacci (no recursion)
// Tests loop + arithmetic without function call overhead
fn main() -> i64 {
    let a = 0
    let b = 1
    let i = 0
    while i < 100000000 {
        let tmp = a + b
        a = b
        b = tmp
        i = i + 1
    }
    return b
}
