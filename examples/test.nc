// Simple test file for .nc to LLVM IR compilation

fn add(a: int, b: int) -> int {
return a + b
}

fn main() -> int {
let x: int = 10
let y: int = 20
let result: int = add(x, y)
return result
}
