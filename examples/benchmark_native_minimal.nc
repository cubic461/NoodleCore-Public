// Native Performance Benchmark - Minimal (no string concat)
// Tests raw computation speed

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
    // Fibonacci 30
    let fib_result: int64 = fib(30)
    
    // Loop sum 10M
    let sum_result: int64 = loop_sum(10000000)
    
    // Return results (exit codes)
    // fib(30) = 832040
    // sum(10M) = 49999995000000
    return fib_result + sum_result
}
