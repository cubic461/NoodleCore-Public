// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Threading test - Simple parallel execution
// Uses FFI for Windows CreateThread

use "ffi.nc"

// Simple worker function
fn worker(data: *i64) -> i64 {
    let sum = 0
    let i = 0
    let n = *data
    while i < n {
        sum = sum + i
        i = i + 1
    }
    return sum
}

fn main() -> i64 {
    // Sequential baseline
    let n1 = 100000
    let n2 = 100000
    
    let r1 = worker(&n1)
    let r2 = worker(&n2)
    
    return r1 + r2
}
