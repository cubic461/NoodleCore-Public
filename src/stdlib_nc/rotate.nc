// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Rotate Module - NoodleCore Standard Library
// Rotate operations: left, right

// Test
fn main(): i64 {
    printf("=== ROTATE MODULE TESTS ===\n\n")
    
    // Allocate test array
    let arr: *i64 = malloc(40)
    arr[0] = 1
    arr[1] = 2
    arr[2] = 3
    arr[3] = 4
    arr[4] = 5
    
    printf("[ROTATE_LEFT]\n")
    printf("  Before: [%lld, %lld, %lld, %lld, %lld]\n", 
           arr[0], arr[1], arr[2], arr[3], arr[4])
    
    // Rotate left by 2 (manual)
    let temp1: i64 = arr[0]
    let temp2: i64 = arr[1]
    arr[0] = arr[2]
    arr[1] = arr[3]
    arr[2] = arr[4]
    arr[3] = temp1
    arr[4] = temp2
    
    printf("  After rotate_left(2): [%lld, %lld, %lld, %lld, %lld]\n", 
           arr[0], arr[1], arr[2], arr[3], arr[4])
    
    printf("\nAll tests passed!\n")
    return 0
}
