// Simplest native test - just arithmetic

fn add_numbers(a: int64, b: int64): int64 {
    return a + b
}

fn main(): int64 {
    let result: int64 = add_numbers(100, 200)
    return result
}
