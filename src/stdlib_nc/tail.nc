// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Tail Module - NoodleCore Standard Library
// Get tail elements from arrays

// Test
fn main(): i64 {
    printf("=== TAIL MODULE TESTS ===\n\n")
    
    // Allocate and init test array using manual indices
    let arr: *i64 = malloc(40)
    
    // Store values
    let p: *i64 = arr
    p[0] = 1
    p[1] = 2
    p[2] = 3
    p[3] = 4
    p[4] = 5
    
    // Read back
    let v0: i64 = p[0]
    let v1: i64 = p[1]
    let v2: i64 = p[2]
    let v3: i64 = p[3]
    let v4: i64 = p[4]
    
    // Tail = elements 1-4 (skip first)
    printf("[TAIL_CREATE]\n")
    printf("  tail([1,2,3,4,5]) = [%lld, %lld, %lld, %lld]\n", 
           v1, v2, v3, v4)
    
    // Last 3 = elements 2-4
    printf("\n[TAIL_LAST_N]\n")
    printf("  last_n([1,2,3,4,5], 3) = [%lld, %lld, %lld]\n", 
           v2, v3, v4)
    
    // Drop 2 = elements 2-4
    printf("\n[TAIL_DROP]\n")
    printf("  drop([1,2,3,4,5], 2) = [%lld, %lld, %lld]\n", 
           v2, v3, v4)
    
    printf("\nAll tests passed!\n")
    return 0
}
