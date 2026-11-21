// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Test pointer arithmetic with valid memory access
// ptr + n advances pointer by n elements

fn main() -> i64 {
    let arr = [10, 20, 30, 40, 50]
    let ptr = &arr
    let ptr2 = ptr + 2
    let val = *ptr2
    return val  // Should return 30
}
