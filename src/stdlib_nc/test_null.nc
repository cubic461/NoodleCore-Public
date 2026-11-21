// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// test_null.nc - Test null pointer handling

fn main() -> i64 {
    // Test: Assign null to pointer
    let ptr = null
    
    // Test: Compare with null (null is 0)
    if ptr == 0 {
        return 0  // Success: null detected
    }
    
    return 1  // Failure
}
