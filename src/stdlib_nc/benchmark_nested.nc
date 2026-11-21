// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_nested.nc — Nested loops (matrix-style access)
// N*N iterations with inner branching
fn main() -> i64 {
    let n = 3000
    let total = 0
    let i = 0
    while i < n {
        let j = 0
        while j < n {
            if (i + j) % 2 == 0 {
                total = total + i * j
            } else {
                total = total - j
            }
            j = j + 1
        }
        i = i + 1
    }
    return total
}
