// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// parser_simple.nc - Simplified parser for self-compile test
// No struct field access in while conditions (too complex for current NIR)

pub fn strlen(s: *i8) -> i64 {
    let len = 0
    let i = 0
    
    // Simple null-terminator check using pointer arithmetic
    // This tests: pointer indexing, while loop, comparison
    while s[i] != 0 {
        len = len + 1
        i = i + 1
    }
    
    return len
}

fn main() -> i64 {
    // Test string literal
    let test = "hello"
    
    // Call strlen
    let result = strlen(test)
    
    // Return length (should be 5)
    return result
}
