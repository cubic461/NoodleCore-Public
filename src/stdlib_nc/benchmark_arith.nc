// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Benchmark: Arithmetic operations
// Tests basic math performance

fn main() -> i64 {
    let result = 0
    let i = 0
    while i < 1000000 {
        result = result + i * 2 - i / 2
        i = i + 1
    }
    return result
}
