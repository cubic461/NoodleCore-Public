# NoodleCore — Getting Started Guide

**Version:** 1.1  
**Last Updated:** 2026-12-21  
**Target audience:** Developers new to NoodleCore

NoodleCore is a high-performance programming language that compiles to native C.
You write code with Python-like syntax and get the speed of compiled C — no
manual translation, no C knowledge required.

This guide takes you from zero to your first running NoodleCore program in under
five minutes.

---

## Prerequisites

You need:

- **Python 3.11 or newer** — used by the NoodleCore compiler
- **Clang** (or GCC) — to compile the generated C code into a native binary
- **Git** — to clone the repository

Check that you have them:

```bash
python3 --version    # 3.11 or newer
clang --version      # or: gcc --version
git --version
```

On macOS, Clang is installed with Xcode Command Line Tools:

```bash
xcode-select --install
```

On Linux, install Clang via your package manager:

```bash
sudo apt install clang       # Debian/Ubuntu
sudo dnf install clang       # Fedora/Rocky/RHEL/CentOS
```

On Rocky/RHEL/CentOS 9 the default `python3` is 3.9, which is too old for
NoodleCore (needs 3.11+). Install the parallel package instead:

```bash
sudo dnf install python3.11 python3.11-pip
python3.11 --version
```

---

## Step 1: Install NoodleCore

**Easiest — platform packages from the
[v1.1.1 release](https://github.com/cubic461/NoodleCore-Public/releases/tag/v1.1.1)**
(macOS `.pkg`, Linux `.deb`/`.rpm`, Windows `.zip`); see the
[README](../README.md#install) for the per-platform commands.

Or from a repo checkout:

```bash
git clone https://github.com/cubic461/NoodleCore-Public.git
cd NoodleCore
./install.sh --test
```

`install.sh` creates its own virtual environment, installs the `noodle`
command, prints a version proof and — with `--test` — compiles and runs
`examples/hello.nc` as a final check. Add the printed `bin/` directory to
your `PATH` and you are done.

Manual alternative (development install):

```bash
git clone https://github.com/cubic461/NoodleCore-Public.git
cd NoodleCore
pip install -e .
```

Verify the install:

```bash
noodle --version
```

If `noodle` is not on your PATH, you can invoke the compiler module directly:

```bash
python3.11 -m noodlecore.nir.cli --help
```

---

## Step 2: Write Your First Program

Create a file called `hello.nc`:

```nc
// hello.nc — My first NoodleCore program

fn main() {
    print("Hello, NoodleCore!")
}
```

That is a complete NoodleCore program. Let us break it down:

- `//` starts a line comment (just like in many languages)
- `fn main() { ... }` is the entry point — every program starts here
- `print(...)` prints a string literal to the terminal

---

## Step 3: Compile and Run

### Option A: One-command run (compile + execute)

```bash
noodle run hello.nc
```

Output:

```
Hello, NoodleCore!
```

### Option B: Compile to a native binary, then run it

```bash
noodle compile hello.nc -o hello
./hello
```

Output:

```
Hello, NoodleCore!
```

### Option C: Using the compiler module directly

If `noodle` is not on your PATH:

```bash
cd NoodleCore
PYTHONPATH=src python3.11 -m noodlecore.nir.cli native-build hello.nc -o hello --backend c
./hello
```

---

## Step 4: Add Logic

Here is a slightly larger program that computes Fibonacci numbers:

```nc
// fibonacci.nc — Compute the 10th Fibonacci number

fn fibonacci(n: i32) -> i32 {
    let mut a: i32 = 0
    let mut b: i32 = 1
    let mut i: i32 = 0
    while i < n {
        let temp: i32 = a + b
        a = b
        b = temp
        i = i + 1
    }
    return a
}

fn main() {
    let result: i32 = fibonacci(10)
    print(result)  // Output: 55
}
```

Compile and run:

```bash
noodle run fibonacci.nc
```

Output:

```
55
```

### What is happening here?

- `fn fibonacci(n: i32) -> i32` defines a function that takes a 32-bit integer
  parameter and returns a 32-bit integer
- `let mut a: i32 = 0` declares a **mutable** variable of type `i32`
- `while i < n { ... }` is a while loop
- `return a` returns the result

---

## Step 5: Use Structs

NoodleCore has structs — typed data structures:

```nc
// point.nc — Struct example

type Point = struct {
    x: int64,
    y: int64
}

fn main() {
    let p = Point { x: 42, y: 10 }
    print(p.x)  // 42
    print(p.y)  // 10
}
```

Run it:

```bash
noodle run point.nc
```

Output:

```
42
10
```

---

## Step 6: Error Handling

NoodleCore supports `try` / `catch` / `raise` for exception handling:

```nc
// errors.nc — Exception handling

fn risky_div(a: int64, b: int64) -> int64 {
    if b == 0 {
        raise "Division by zero", 6
    }
    return a / b
}

fn main() {
    try {
        let result: int64 = risky_div(10, 0)
        print(result)
    } catch {
        print_str("Caught exception!")
    }
    print_str("\nAfter catch")
}
```

Output:

```
Caught exception!
After catch
```

---

## Type System Quick Reference

NoodleCore uses explicit C-style types. Here are the most common ones:

| Type     | Description                | Example            |
|----------|----------------------------|--------------------|
| `i32`    | 32-bit signed integer      | `let x: i32 = 42`  |
| `int64`  | 64-bit signed integer      | `let x: int64 = 42`|
| `f64`    | 64-bit floating point      | `let p: f64 = 3.14`|
| `bool`   | Boolean (true/false)       | `let b: bool = true` |
| `*int8`  | String / byte pointer      | `let s: *int8 = "hi"` |
| `void`   | No return value            | `fn f(): void { }`  |

You can also use the type aliases: `int`, `float`, `string`.

### Printing values

- `print(int_value)` — prints an integer
- `print_str(string_value)` — prints a string variable or literal
- `print(float_value)` — prints a float (must be declared as `f64`)

---

## Next Steps

Now that you can write, compile, and run NoodleCore programs:

1. **[Language Specification](grammar/language_specification.md)** — syntax overview (status-marked)
2. **[Standard library source](https://github.com/cubic461/NoodleCore-Public)** — 279 modules in `src/stdlib_nc/`
3. **[Architecture Overview](../README.md#architecture)** — How the compiler pipeline works
4. **[Contributing](../CONTRIBUTING.md)** — How to contribute to NoodleCore

---

## Troubleshooting

### "command not found: noodle"

The `noodle` CLI may not be on your PATH. Use the module invocation instead:

```bash
cd NoodleCore
PYTHONPATH=src python3.11 -m noodlecore.nir.cli native-build file.nc -o output --backend c
```

### Compilation fails with Clang errors

Make sure you have a working C compiler:

```bash
clang --version
```

On macOS, run `xcode-select --install` if Clang is missing.

### Segfault when running

This usually means the program accessed invalid memory. Common causes:

- Accessing a struct field on an uninitialized struct
- Dereferencing a null pointer (`*ptr` when `ptr` is 0/null)
- Array index out of bounds

Check that all variables are initialized before use.

---

## Summary

You now know how to:

1. Install NoodleCore from source
2. Write a `.nc` program with `fn main()`
3. Compile and run it
4. Use functions, loops, structs, and error handling
5. Understand the type system

NoodleCore is easy as Python, fast as C. Welcome aboard.
