// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Test pointer subtraction - GEP with negative index
// This test verifies that ptr - n generates GEP with negated index

fn main() -> i64 {
    let x = 10
    let ptr = &x
    let ptr2 = ptr - 3
    return 0
}
