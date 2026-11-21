// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Test pointer arithmetic
// ptr + n advances pointer by n elements

fn main() -> i64 {
    let x = 10
    let ptr = &x
    let ptr2 = ptr + 2
    let val = *ptr2
    return val
}
