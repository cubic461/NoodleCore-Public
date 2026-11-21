// Native Performance Benchmark - No Python Runtime
// Compile: clang benchmark_native.ll -o benchmark_native.exe -O2

use "stdio.nc"

fn fib(n: int64): int64 {
    if n <= 1 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

fn loop_sum(n: int64): int64 {
    let sum: int64 = 0
    let i: int64 = 0
    while i < n {
        sum = sum + i
        i = i + 1
    }
    return sum
}

fn main(): int64 {
    print("=== Native Performance Benchmark ===")
    
    // Fibonacci 30
    let start_fib: int64 = time_ms()
    let fib_result: int64 = fib(30)
    let end_fib: int64 = time_ms()
    print("fib(30) = " + fib_result + " in " + (end_fib - start_fib) + "ms")
    
    // Loop sum 10M
    let start_sum: int64 = time_ms()
    let sum_result: int64 = loop_sum(10000000)
    let end_sum: int64 = time_ms()
    print("loop_sum(10M) = " + sum_result + " in " + (end_sum - start_sum) + "ms")
    
    return 0
}
