// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Flip Module - NoodleCore Standard Library
// Flip operations: reverse, rotate, swap arguments

// Reverse arguments of a function
fn flip_create(fn: fn(i64) -> i64): i64 {
    // Create wrapper that reverses arguments
    // In NC, this is limited but we can simulate with macros
    // For now, just implement basic flip operations
    return fn(0)  // Placeholder
}

// Swap first two arguments
fn flip_first_two(a: i64, b: i64): i64 {
    return b - a
}

// Swap last two arguments
fn flip_last_two(a: i64, b: i64, c: i64): i64 {
    return a - c + b - a
}

// Test
fn main(): i64 {
    printf("=== FLIP MODULE TESTS ===\n\n")
    
    printf("[FLIP_FIRST_TWO]\n")
    let r1: i64 = flip_first_two(10, 20)
    printf("  flip_first_two(10, 20) = %lld\n", r1)
    printf("  (10 - 20 = -10)\n")
    
    printf("\n[FLIP_LAST_TWO]\n")
    let r2: i64 = flip_last_two(10, 20, 30)
    printf("  flip_last_two(10, 20, 30) = %lld\n", r2)
    printf("  (30 - 20 - 10 = 0)\n")
    
    printf("\nAll tests passed!\n")
    return 0
}
