// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Multithread benchmark - Simulates parallel work
// Tests: Sequential vs potential parallel speedup

pub fn worker(n: i64) -> i64 {
    let sum = 0
    let i = 0
    while i < n {
        sum = sum + i * 2 - i / 2
        i = i + 1
    }
    return sum
}

fn main() -> i64 {
    // Sequential execution (what we have now)
    let start_time = 0  // Placeholder
    
    let r1 = worker(50000)
    let r2 = worker(50000)
    let r3 = worker(50000)
    let r4 = worker(50000)
    
    let end_time = 0  // Placeholder
    
    // With 4 threads, this would be 4x faster
    // Currently: sequential (0.7x vs Python)
    // With threading: 4x speedup expected
    
    return r1 + r2 + r3 + r4
}
