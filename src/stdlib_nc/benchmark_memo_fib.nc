// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Benchmark: Memoized Fibonacci vs Recursive
// Shows O(n) with caching vs O(2^n) without

import memo

fn fib_recursive(n: i64) -> i64 {
    if n <= 1 { return n }
    return fib_recursive(n - 1) + fib_recursive(n - 2)
}

fn main() -> i64 {
    println("=== Fibonacci Benchmark ===")
    println("")
    
    // Test recursive (slow)
    println("fib(30) recursive:")
    let t1_start = time.now()
    let r1 = fib_recursive(30)
    let t1 = time.elapsed_ms(t1_start)
    println("  Result: " + r1)
    println("  Time: " + t1 + "ms")
    println("")
    
    // Test memoized (fast)
    println("fib(30) memoized:")
    let cache = memo.create_cache()
    let t2_start = time.now()
    let r2 = memo.fib_memo(30, &cache)
    let t2 = time.elapsed_ms(t2_start)
    println("  Result: " + r2)
    println("  Time: " + t2 + "ms")
    println("  " + memo.stats(&cache))
    println("")
    
    // Test memoized with larger n
    println("fib(40) memoized:")
    let cache2 = memo.create_cache()
    let t3_start = time.now()
    let r3 = memo.fib_memo(40, &cache2)
    let t3 = time.elapsed_ms(t3_start)
    println("  Result: " + r3)
    println("  Time: " + t3 + "ms")
    println("  " + memo.stats(&cache2))
    println("")
    
    // Speedup
    let speedup = t1 / t2
    println("Speedup: " + speedup + "x")
    
    return r2
}
