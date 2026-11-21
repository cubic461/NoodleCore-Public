// test_builtin2.nc

fn main(): int
    let x: str = "hello"
    let count: int = __builtin_length(x)
    print("Length:")
    print(count)
    return count
