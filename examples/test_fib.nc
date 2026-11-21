fn fib(n: i64) -> i64 {
    if n <= 1 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

fn main() -> i32 {
    let result = fib(30)
    printf("fib(30) = %d\n", result)
    return 0
}
