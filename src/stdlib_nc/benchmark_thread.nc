// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Thread benchmark - Parallel execution test

fn worker(n: i64) -> i64 {
    let sum = 0
    let i = 0
    while i < n {
        sum = sum + i
        i = i + 1
    }
    return sum
}

fn main() -> i64 {
    // Sequential (single thread)
    let result1 = worker(100000)
    let result2 = worker(100000)
    let result3 = worker(100000)
    let result4 = worker(100000)
    
    return result1 + result2 + result3 + result4
}
