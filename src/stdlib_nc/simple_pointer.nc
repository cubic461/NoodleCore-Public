// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Full pointer test - dereference and modify

fn main() -> i64 {
    let x = 10
    let ptr = &x
    let val = *ptr
    return val  // Should return 10
}
