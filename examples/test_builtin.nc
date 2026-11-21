// test_builtin.nc

fn main(): int
    let x: str = "hello"
    let parts: [str] = __builtin_split(x, "l")
    let count: int = __builtin_array_length(parts)
    print("Count:")
    print(count)
    return count
