// Test string return type
fn get_greeting(): str
    return "hello"

fn main(): int
    let s: str = get_greeting()
    print(s)
    return 0
