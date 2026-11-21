// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Test pointer arithmetic - array access via pointer
// ptr + n should point to n-th element

fn main() -> i64 {
    // Simple test: ptr + 0 should be same as ptr
    let x = 42
    let ptr = &x
    let ptr2 = ptr + 0  // Same address
    let val = *ptr2
    return val  // Should be 42
}
