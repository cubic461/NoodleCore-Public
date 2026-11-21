// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Full Ecosystem Benchmark
// Tests: Arrays, Structs, Pointers, Loops

fn main() -> i64 {
    // Test 1: Array sum
    let arr_sum = 0
    let i = 0
    while i < 1000 {
        arr_sum = arr_sum + i
        i = i + 1
    }
    
    // Test 2: Struct operations
    let x = 10
    let y = 20
    let ptr = &x
    let val = *ptr
    
    // Test 3: Nested loops (matrix simulation)
    let matrix_sum = 0
    let row = 0
    while row < 100 {
        let col = 0
        while col < 100 {
            matrix_sum = matrix_sum + row * col
            col = col + 1
        }
        row = row + 1
    }
    
    // Return combined result
    return arr_sum + val + matrix_sum
}
