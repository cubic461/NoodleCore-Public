// Native Benchmarks - Complete Suite
// Tests: fib, loop_sum, vector ops, arithmetic
// Output: Uses printf for large numbers (Windows exit code limited to 32-bit)

// External declarations
extern fn printf(format: *i8, ...): i32

// ==================== FIBONACCI ====================
fn fib(n: int64): int64 {
    if n <= 1 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

// ==================== LOOP SUM ====================
fn loop_sum(n: int64): int64 {
    let sum: int64 = 0
    let i: int64 = 0
    while i < n {
        sum = sum + i
        i = i + 1
    }
    return sum
}

// ==================== VECTOR OPS ====================
fn vector_add(n: int64): int64 {
    let result: int64 = 0
    let i: int64 = 0
    while i < n {
        result = result + i + i
        i = i + 1
    }
    return result
}

// ==================== ARITHMETIC ====================
fn arithmetic(n: int64): int64 {
    let x: int64 = 0
    let i: int64 = 0
    while i < n {
        x = x + 1
        i = i + 1
    }
    return x
}

// ==================== MAIN ====================
fn main(): int64 {
    // Run benchmarks with 10M iterations (10,000 * 1,000 = 10,000,000)
    let n: int64 = 10000000
    
    // fib(30)
    let fib_result: int64 = fib(30)
    printf("fib(30) = %lld\n", fib_result)
    
    // loop_sum(10M)
    let sum_result: int64 = loop_sum(n)
    printf("loop_sum(10M) = %lld\n", sum_result)
    
    // vector_add(10M)
    let vec_result: int64 = vector_add(n)
    printf("vector_add(10M) = %lld\n", vec_result)
    
    // arithmetic(10M)
    let arith_result: int64 = arithmetic(n)
    printf("arithmetic(10M) = %lld\n", arith_result)
    
    return 0
}
