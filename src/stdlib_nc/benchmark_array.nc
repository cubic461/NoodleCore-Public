// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_array.nc — Array sum: memory access patterns
// Allocates 1M elements, fills them, sums them
fn main() -> i64 {
    let n = 1000000
    let arr = alloc(n)
    let i = 0
    while i < n {
        set(arr, i, i * 3 + 7)
        i = i + 1
    }
    let sum = 0
    i = 0
    while i < n {
        sum = sum + get(arr, i)
        i = i + 1
    }
    return sum
}
