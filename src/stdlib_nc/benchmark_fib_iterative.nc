// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Benchmark: Iterative vs Recursive Fibonacci
// Shows O(n) vs O(2^n) performance difference

// Iterative Fibonacci - O(n) time
fn fib_iterative(n: i64) -> i64 {
    if n <= 1 { return n }
    
    let a: i64 = 0
    let b: i64 = 1
    
    for i in 2..n+1 {
        let temp: i64 = a + b
        a = b
        b = temp
    }
    
    return b
}

// Recursive Fibonacci - O(2^n) time
pub fn fib_recursive(n: i64) -> i64 {
    if n <= 1 { return n }
    return fib_recursive(n - 1) + fib_recursive(n - 2)
}

fn main() -> i64 {
    // Test iterative with large n (fast)
    let result_iter = fib_iterative(40)
    print("fib_iterative(40) = " + result_iter)
    
    // Test recursive with small n (still reasonable)
    let result_rec = fib_recursive(30)
    print("fib_recursive(30) = " + result_rec)
    
    // Verify both give same results
    let test_n = 20
    let iter_result = fib_iterative(test_n)
    let rec_result = fib_recursive(test_n)
    
    print("Verification fib(" + test_n + "):")
    print("  Iterative: " + iter_result)
    print("  Recursive: " + rec_result)
    print("  Match: " + (iter_result == rec_result))
    
    return iter_result
}
