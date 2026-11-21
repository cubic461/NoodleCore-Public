// Fibonacci berekening in Noodle
// Test loops en variabelen

fn fibonacci(n: int): int
    if (n <= 1):
        return n

    let a: int = 0
    let b: int = 1
    let i: int = 2

    while (i <= n):
        let temp: int = a + b
        a = b
        b = temp
        i = i + 1

    return b

fn main(): int
    print("Fibonacci test:")

    let n: int = 10
    let result: int = fibonacci(n)

    print("Fibonacci(")
    print(n)
    print(") = ")
    print(result)

    return result
