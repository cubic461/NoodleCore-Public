# NoodleCore FFI Tutorial

**Last Updated:** 2026-03-13

---

## What is FFI?

FFI (Foreign Function Interface) allows NoodleCore to call functions from other languages like C, Python, JavaScript, Rust, and more.

---

## 1. Basic C FFI

### Import a C function

```nc
// Import printf from C standard library
foreign c "printf" as c_printf

fn main() {
    c_printf("Hello from C!\n")
    c_printf("The answer is %d\n", 42)
}
```

### Import from a shared library

```nc
// Import from custom DLL/SO
foreign c "mylib.dll" as mylib
foreign c "mylib.calculate" as calculate

fn main() {
    let result = calculate(10, 20)
    print(result)
}
```

---

## 2. Python FFI

### Import Python modules

```nc
// Import Python's math module
foreign python "math" as math

fn main() {
    let pi = math.pi
    let root = math.sqrt(16.0)
    
    print(pi)     // 3.14159...
    print(root)   // 4.0
}
```

### Import custom Python functions

```nc
// Import from local Python file
foreign python "utils.py" as utils
foreign python "utils.process_data" as process_data

fn main() {
    let data = [1, 2, 3, 4, 5]
    let result = process_data(data)
    print(result)
}
```

---

## 3. JavaScript FFI

```nc
// Import Node.js module
foreign js "fs" as fs

fn main() {
    let content = fs.readFileSync("test.txt", "utf8")
    print(content)
}
```

---

## 4. Rust FFI

```nc
// Import from Rust library
foreign rust "native.rs" as native
foreign rust "native.fast_compute" as fast_compute

fn main() {
    let result = fast_compute(1000000)
    print(result)
}
```

---

## 5. Type Mapping

| NoodleCore | C | Python | Rust |
|------------|---|--------|------|
| `int64` | `long` | `int` | `i64` |
| `float64` | `double` | `float` | `f64` |
| `bool` | `int` | `bool` | `bool` |
| `string` | `char*` | `str` | `&str` |
| `*T` | `T*` | - | `*mut T` |

---

## 6. Callbacks (C to NoodleCore)

```nc
// Define callback type
type Callback = fn(int64) -> int64

// Export NoodleCore function to C
export fn double(x: int64) -> int64 {
    return x * 2
}

fn main() {
    // Pass callback to C function
    foreign c "process_with_callback" as process
    let result = process(double, 21)
    print(result)  // 42
}
```

---

## 7. Memory Safety

### Ownership

```nc
// NoodleCore manages memory automatically
// FFI boundaries require explicit ownership transfer

foreign c "malloc" as c_malloc
foreign c "free" as c_free

fn main() {
    // Allocate in C
    let ptr = c_malloc(100)
    
    // Use the memory
    // ...
    
    // Free in C (IMPORTANT!)
    c_free(ptr)
}
```

### Thread Safety

```nc
// FFI callbacks are thread-safe by default
// Use ffi.nc for advanced patterns

import ffi

fn main() {
    // Register thread-safe callback
    ffi.register_callback("my_handler", handler)
}
```

---

## 8. Error Handling

```nc
fn main() {
    // FFI calls can fail
    foreign python "maybe_raises" as maybe_raises
    
    let result = maybe_raises()
    if result is None {
        print("Python function raised an exception")
    } else {
        print(result)
    }
}
```

---

## 9. Performance Tips

1. **Batch calls** - Minimize FFI overhead by batching operations
2. **Use native types** - Convert to native types before crossing FFI boundary
3. **Cache imports** - Import once, use many times

```nc
// Good: Batch operations
foreign python "numpy.sum" as np_sum
let result = np_sum([1, 2, 3, 4, 5])

// Avoid: Many small calls
for item in items {
    foreign python "process" as process
    process(item)  // Slow! FFI overhead per call
}
```

---

## 10. Full Example: NumPy Integration

```nc
foreign python "numpy" as np

fn main() {
    // Create arrays
    let a = np.array([1, 2, 3, 4, 5])
    let b = np.array([10, 20, 30, 40, 50])
    
    // Vector operations
    let sum = a + b
    let product = a * b
    
    // Statistics
    let mean = np.mean(a)
    let std = np.std(a)
    
    print("Sum:", sum)
    print("Product:", product)
    print("Mean:", mean)
    print("Std:", std)
}
```

---

## Next Steps

1. Try the FFI examples in [examples/](../../examples/) (ffi-, extern- en
   foreign-import-vormen)
2. Bekijk [STATUS.md](../STATUS.md) voor wat bewezen werkt

---

*NoodleCore - Seamless Multi-Language Integration*
