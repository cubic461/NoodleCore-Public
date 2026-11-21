// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Benchmark: Loop performance
// Compare Python vs Native speed

fn main() -> i64 {
    let sum = 0
    let i = 0
    while i < 10000000 {
        sum = sum + i
        i = i + 1
    }
    return sum
}
