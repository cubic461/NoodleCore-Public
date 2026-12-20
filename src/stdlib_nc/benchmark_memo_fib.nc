// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Benchmark: Memoized Fibonacci vs Recursive
// Shows O(n) with caching vs O(2^n) without

// NOO-3455: `import memo` + memo.create_cache()/memo.fib_memo(n, &cache)  (Python-API) bestaat niet;
// de NC-tegenhanger is memoization.nc: memo_cache_int64_new(), memo_fib(cache, n), memo_cache_int64_stats().
use "memoization.nc"
use "time.nc"

fn fib_recursive(n: i64) -> i64 {
    if n <= 1 { return n }
    return fib_recursive(n - 1) + fib_recursive(n - 2)
}

fn main() -> i64 {
    println("=== Fibonacci Benchmark ===")
    println("")
    
    // Test recursive (slow)
    println("fib(30) recursive:")
    let t1_start = time_now_ms()
    let r1 = fib_recursive(30)
    let t1 = time_elapsed_ms(t1_start, time_now_ms())
    println("  Result: " + r1)
    println("  Time: " + t1 + "ms")
    println("")
    
    // Test memoized (fast)
    println("fib(30) memoized:")
    let cache = memo_cache_int64_new()
    let t2_start = time_now_ms()
    let r2 = memo_fib(cache, 30)
    let t2 = time_elapsed_ms(t2_start, time_now_ms())
    println("  Result: " + r2)
    println("  Time: " + t2 + "ms")
    let s2 = memo_cache_int64_stats(cache)
    println("  cache: " + s2.count + " entries, hits: " + s2.hits + ", misses: " + s2.misses)
    println("")
    
    // Test memoized with larger n
    println("fib(40) memoized:")
    let cache2 = memo_cache_int64_new()
    let t3_start = time_now_ms()
    let r3 = memo_fib(cache2, 40)
    let t3 = time_elapsed_ms(t3_start, time_now_ms())
    println("  Result: " + r3)
    println("  Time: " + t3 + "ms")
    let s3 = memo_cache_int64_stats(cache2)
    println("  cache: " + s3.count + " entries, hits: " + s3.hits + ", misses: " + s3.misses)
    println("")
    
    // Speedup
    let speedup = t1 / t2
    println("Speedup: " + speedup + "x")
    
    return r2
}
