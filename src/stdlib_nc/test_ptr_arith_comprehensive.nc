// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Comprehensive pointer arithmetic test
// Tests: ptr + n, ptr - n, nested expressions

fn test_basic_add() -> i64 {
    let x = 10
    let ptr = &x
    let ptr2 = ptr + 5
    return 0
}

fn test_basic_sub() -> i64 {
    let x = 20
    let ptr = &x
    let ptr2 = ptr - 3
    return 0
}

fn test_nested_expr() -> i64 {
    let x = 30
    let ptr = &x
    let offset = 2
    let ptr2 = ptr + offset
    return 0
}

fn main() -> i64 {
    let r1 = test_basic_add()
    let r2 = test_basic_sub()
    let r3 = test_nested_expr()
    return 0
}
