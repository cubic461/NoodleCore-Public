// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Test pointer casting
// ptr as *Type syntax

fn main() -> i64 {
    let x = 42
    let ptr = &x
    // Cast *i64 to *i8 (byte pointer)
    let byte_ptr = ptr as *i8
    return 0
}
