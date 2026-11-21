// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Swap Module - Minimal Test
fn main(): i64 {
    printf("=== SWAP TEST ===\n")
    
    // Allocate single integer
    let x: *i64 = malloc(8)
    x[0] = 42
    
    printf("x[0] = %lld\n", x[0])
    printf("Done!\n")
    return 0
}
