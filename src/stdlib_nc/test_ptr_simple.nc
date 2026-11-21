// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Simple pointer arithmetic test
// ptr + n adds n * sizeof(type) bytes

fn main() -> i64 {
    let x = 10
    let y = 20
    let ptr = &x
    // For now, just test that &x works
    let val = *ptr
    return val
}
