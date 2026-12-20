// fib.nc - NoodleCore Fibonacci Module
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Fibonacci number calculations with multiple implementations:
// - Iterative O(n)
// - Recursive O(2^n) - for comparison only
// - Matrix exponentiation O(log n)

use "memoization.nc"
use "math.nc"

// ========================================
// CONSTANTS
// ========================================

let FIB_MAX_SAFE_N: int64 = 92  // Largest n where fib(n) fits in int64

// ========================================
// ITERATIVE IMPLEMENTATION (O(n))
// ========================================

// Calculate nth Fibonacci number iteratively
// This is the recommended implementation for most use cases
// Time: O(n), Space: O(1)
fn fib(n: int64) -> int64 {
    if n < 0 {
        return 0
    }
    if n == 0 {
        return 0
    }
    if n == 1 {
        return 1
    }
    
    let a: int64 = 0
    let b: int64 = 1
    let i: int64 = 2
    
    while i <= n {
        let temp: int64 = a + b
        a = b
        b = temp
        i = i + 1
    }
    
    return b
}

// Iterative with bounds checking
fn fib_safe(n: int64) -> int64 {
    if n < 0 {
        return 0
    }
    if n > FIB_MAX_SAFE_N {
        return -1  // Overflow
    }
    return fib(n)
}

// ========================================
// RECURSIVE IMPLEMENTATION (O(2^n))
// ========================================

// Naive recursive Fibonacci
// WARNING: Extremely slow for n > 35
// Time: O(2^n), Space: O(n) stack
fn fib_recursive(n: int64) -> int64 {
    if n <= 1 {
        return n
    }
    return fib_recursive(n - 1) + fib_recursive(n - 2)
}

// ========================================
// MATRIX EXPONENTIATION (O(log n))
// ========================================

// 2x2 matrix for fast doubling
type FibMatrix = struct {
    a: int64,
    b: int64,
    c: int64,
    d: int64
}

// Multiply two 2x2 matrices
fn fib_matrix_mult(m1: *FibMatrix, m2: *FibMatrix) -> FibMatrix {
    let result: FibMatrix
    
    result.a = m1.a * m2.a + m1.b * m2.c
    result.b = m1.a * m2.b + m1.b * m2.d
    result.c = m1.c * m2.a + m1.d * m2.c
    result.d = m1.c * m2.b + m1.d * m2.d
    
    return result
}

// Matrix exponentiation by squaring
fn fib_matrix_pow(m: *FibMatrix, n: int64) -> FibMatrix {
    if n == 1 {
        return *m
    }
    
    if n % 2 == 0 {
        let half: FibMatrix = fib_matrix_pow(m, n / 2)
        return fib_matrix_mult(&half, &half)
    } else {
        let half: FibMatrix = fib_matrix_pow(m, n / 2)
        let squared: FibMatrix = fib_matrix_mult(&half, &half)
        return fib_matrix_mult(m, &squared)
    }
}

// Fast Fibonacci using matrix exponentiation
// Time: O(log n), Space: O(log n) stack
fn fib_fast(n: int64) -> int64 {
    if n <= 1 {
        return n
    }
    
    // [[1, 1], [1, 0]]^n = [[F(n+1), F(n)], [F(n), F(n-1)]]
    let base: FibMatrix
    base.a = 1
    base.b = 1
    base.c = 1
    base.d = 0
    
    let result: FibMatrix = fib_matrix_pow(&base, n)
    
    return result.b  // F(n)
}

// ========================================
// FAST DOUBLING (O(log n))
// ========================================

// Fast doubling method - most efficient
// Uses identities:
// F(2k) = F(k) * (2*F(k+1) - F(k))
// F(2k+1) = F(k)^2 + F(k+1)^2
// Time: O(log n), Space: O(log n) stack

fn fib_fast_doubling(n: int64) -> int64 {
    if n < 0 {
        return 0
    }
    if n == 0 {
        return 0
    }
    if n == 1 {
        return 1
    }
    
    // Pair is (F(k), F(k+1))
    let pair: *int64 = fib_fast_doubling_helper(n)
    return pair[0]
}

// Returns [F(n), F(n+1)]
fn fib_fast_doubling_helper(n: int64) -> *int64 {
    let result: *int64 = alloc(16)
    
    if n == 0 {
        result[0] = 0
        result[1] = 1
        return result
    }
    
    // Get F(k), F(k+1) where k = n/2
    let half: *int64 = fib_fast_doubling_helper(n / 2)
    let fk: int64 = half[0]
    let fk1: int64 = half[1]
    
    let f2k: int64 = fk * (2 * fk1 - fk)
    let f2k1: int64 = fk * fk + fk1 * fk1
    
    if n % 2 == 0 {
        result[0] = f2k
        result[1] = f2k1
    } else {
        result[0] = f2k1
        result[1] = f2k + f2k1
    }
    
    free(half)
    return result
}

// ========================================
// MEMOIZED IMPLEMENTATION
// ========================================

// Global cache for memoized Fibonacci
let fib_memo_cache: *MemoCacheInt64 = null

// Initialize the global Fibonacci cache
fn fib_memo_init() -> void {
    if fib_memo_cache == null {
        fib_memo_cache = memo_cache_int64_new()
        // Pre-populate with base cases
        memo_cache_int64_set(fib_memo_cache, 0, 0)
        memo_cache_int64_set(fib_memo_cache, 1, 1)
    }
}

// Memoized Fibonacci
// Time: O(n) first call, O(1) subsequent calls
pub fn fib_memo(n: int64) -> int64 {
    fib_memo_init()
    
    if n < 0 {
        return 0
    }
    
    // Check cache
    if memo_cache_int64_has(fib_memo_cache, n) {
        return memo_cache_int64_get(fib_memo_cache, n)
    }
    
    // Compute recursively (will use cache for smaller values)
    let a: int64 = fib_memo(n - 1)
    let b: int64 = fib_memo(n - 2)
    let result: int64 = a + b
    
    // Cache result
    memo_cache_int64_set(fib_memo_cache, n, result)
    
    return result
}

// Clear the memoization cache
fn fib_memo_clear() -> void {
    if fib_memo_cache != null {
        memo_cache_int64_clear(fib_memo_cache)
        memo_cache_int64_set(fib_memo_cache, 0, 0)
        memo_cache_int64_set(fib_memo_cache, 1, 1)
    }
}

// Free the memoization cache
fn fib_memo_free() -> void {
    if fib_memo_cache != null {
        memo_cache_int64_free(fib_memo_cache)
        fib_memo_cache = null
    }
}

// ========================================
// SEQUENCE GENERATION
// ========================================

// Generate first n Fibonacci numbers as array
// Returns allocated array, caller must free
fn fib_sequence(n: int64) -> *int64 {
    if n <= 0 {
        return null
    }
    
    let result: *int64 = alloc(n * 8)
    
    if result == null {
        return null
    }
    
    if n >= 1 {
        result[0] = 0
    }
    if n >= 2 {
        result[1] = 1
    }
    
    let i: int64 = 2
    while i < n {
        result[i] = result[i - 1] + result[i - 2]
        i = i + 1
    }
    
    return result
}

// Generate Fibonacci sequence up to max_value
// Returns count of numbers generated
fn fib_sequence_up_to(max_value: int64, out: *int64, max_count: int64) -> int64 {
    if max_value < 0 || out == null || max_count <= 0 {
        return 0
    }
    
    out[0] = 0
    if max_count == 1 {
        return 1
    }
    
    out[1] = 1
    if max_count == 2 {
        return 2
    }
    
    let count: int64 = 2
    
    while count < max_count {
        let next: int64 = out[count - 1] + out[count - 2]
        if next > max_value {
            break
        }
        out[count] = next
        count = count + 1
    }
    
    return count
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

// Check if n is a Fibonacci number
// A number is Fibonacci iff one or both of (5*n^2 + 4) or (5*n^2 - 4) is a perfect square
fn fib_is_fibonacci(n: int64) -> bool {
    if n < 0 {
        return false
    }
    
    let check1: int64 = 5 * n * n + 4
    let check2: int64 = 5 * n * n - 4
    
    return fib_is_perfect_square(check1) || fib_is_perfect_square(check2)
}

// Check if n is a perfect square
fn fib_is_perfect_square(n: int64) -> bool {
    if n < 0 {
        return false
    }
    if n == 0 {
        return true
    }
    
    let root: int64 = fib_isqrt(n)
    return root * root == n
}

// Integer square root
fn fib_isqrt(n: int64) -> int64 {
    if n < 0 {
        return 0
    }
    if n == 0 {
        return 0
    }
    
    // Newton's method
    let x: int64 = n
    let y: int64 = (x + 1) / 2
    
    while y < x {
        x = y
        y = (x + n / x) / 2
    }
    
    return x
}

// Find the index of a Fibonacci number
// Returns -1 if n is not a Fibonacci number
fn fib_index(n: int64) -> int64 {
    if n < 0 {
        return -1
    }
    if n == 0 {
        return 0
    }
    if n == 1 {
        return 1
    }
    
    if !fib_is_fibonacci(n) {
        return -1
    }
    
    // Binary search for the index
    let low: int64 = 0
    let high: int64 = FIB_MAX_SAFE_N
    
    while low <= high {
        let mid: int64 = (low + high) / 2
        let fib_mid: int64 = fib(mid)
        
        if fib_mid == n {
            return mid
        }
        if fib_mid < n {
            low = mid + 1
        } else {
            high = mid - 1
        }
    }
    
    return -1
}

// Get the ratio of consecutive Fibonacci numbers (approaches golden ratio)
fn fib_ratio(n: int64) -> float64 {
    if n <= 0 {
        return 0.0
    }
    
    let fib_n: int64 = fib(n)
    let fib_n1: int64 = fib(n - 1)
    
    if fib_n1 == 0 {
        return 0.0
    }
    
    return ((float)fib_n) / ((float)fib_n1)
}

// Get the golden ratio
fn fib_golden_ratio() -> float64 {
    return 1.618033988749895
}

// Sum of first n Fibonacci numbers
// F(0) + F(1) + ... + F(n) = F(n+2) - 1
fn fib_sum(n: int64) -> int64 {
    if n < 0 {
        return 0
    }
    return fib(n + 2) - 1
}

// Get Fibonacci number mod m (useful for large n)
fn fib_mod(n: int64, m: int64) -> int64 {
    if n <= 0 {
        return 0
    }
    if m <= 0 {
        return -1
    }
    
    let a: int64 = 0
    let b: int64 = 1
    let i: int64 = 2
    
    while i <= n {
        let temp: int64 = (a + b) % m
        a = b
        b = temp
        i = i + 1
    }
    
    return b % m
}

// Pisano period - length of cycle in fib sequence mod m
fn fib_pisano_period(m: int64) -> int64 {
    if m <= 0 {
        return 0
    }
    if m == 1 {
        return 1
    }
    
    let prev: int64 = 0
    let curr: int64 = 1
    let period: int64 = 0
    
    while true {
        let next: int64 = (prev + curr) % m
        prev = curr
        curr = next
        period = period + 1
        
        // Period ends when we see 0, 1 again
        if prev == 0 && curr == 1 {
            break
        }
        
        // Safety limit
        if period > m * m {
            break
        }
    }
    
    return period
}
