// test_loader.nc - Simple test for NC loader

fn add(a: int, b: int): int
    return a + b

fn main(): int
    let x: int = 5
    let y: int = 3
    let result: int = add(x, y)
    print(result)
    return result
