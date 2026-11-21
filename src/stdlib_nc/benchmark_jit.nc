// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Benchmark - Hot Loop Detection
// Tests: Loop optimization via JIT

fn hot_loop(n: i64) -> i64 {
    let sum = 0
    let i = 0
    while i < n {
        sum = sum + i * 2 - i / 2
        i = i + 1
    }
    return sum
}

fn main() -> i64 {
    // Cold run (interpreter)
    let cold = hot_loop(1000)
    
    // Hot run (should trigger JIT)
    let hot1 = hot_loop(100000)
    let hot2 = hot_loop(100000)
    let hot3 = hot_loop(100000)
    
    return hot3
}
