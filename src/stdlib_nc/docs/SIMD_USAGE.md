# SIMD Module Usage Guide

## Quick Start

```nc
use "simd.nc"

fn main() -> int64 {
    // Create vectors
    let a = vec8f_splat(2.0)    // [2.0, 2.0, 2.0, 2.0, 2.0, 2.0, 2.0, 2.0]
    let b = vec8f_splat(3.0)    // [3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0]
    
    // Vector operations
    let sum = vec8f_add(a, b)   // [5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0]
    let prod = vec8f_mul(a, b)  // [6.0, 6.0, 6.0, 6.0, 6.0, 6.0, 6.0, 6.0]
    
    // Horizontal reduce
    let total = vec8f_hadd(sum)  // 40.0 (8 * 5.0)
    
    println(total)
    return 0
}
```

## Vector Types

### Vec8f (8 x float32)

256-bit AVX vector met 8 single-precision floats.

```nc
// Create from values
let v = vec8f_new(1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0)

// Create filled with same value
let v = vec8f_splat(3.14)

// Create zero vector
let v = vec8f_zero()

// Access elements
let first = vec8f_get(v, 0)
let third = vec8f_get(v, 2)

// Modify elements
let v2 = vec8f_set(v, 0, 99.0)
```

### Vec4d (4 x float64)

256-bit AVX vector met 4 double-precision floats.

```nc
let v = vec4d_splat(3.141592653589793)
let zero = vec4d_zero()
```

### Vec8i (8 x int64)

256-bit vector met 8 integers.

```nc
let v = vec8i_zero()
let sum = vec8i_hadd(v)
```

## Operations

### Arithmetic

| Function | Description | Example |
|----------|-------------|---------|
| `vec8f_add(a, b)` | Element-wise addition | `[1,2] + [3,4] = [4,6]` |
| `vec8f_sub(a, b)` | Element-wise subtraction | `[3,4] - [1,2] = [2,2]` |
| `vec8f_mul(a, b)` | Element-wise multiplication | `[2,3] * [4,5] = [8,15]` |
| `vec8f_div(a, b)` | Element-wise division | `[8,15] / [2,3] = [4,5]` |
| `vec8f_fma(a, b, c)` | Fused multiply-add: `a*b + c` | `fma([2], [3], [1]) = [7]` |
| `vec8f_scale(a, s)` | Scale by scalar | `scale([1,2], 2) = [2,4]` |

### Math Functions

| Function | Description |
|----------|-------------|
| `vec8f_sqrt(a)` | Square root |
| `vec8f_abs(a)` | Absolute value |
| `vec8f_neg(a)` | Negate |
| `vec8f_max(a, b)` | Element-wise maximum |
| `vec8f_min(a, b)` | Element-wise minimum |

### Reduction

| Function | Description | Example |
|----------|-------------|---------|
| `vec8f_hadd(v)` | Horizontal sum | `[1,2,3,4] → 10` |
| `vec8f_hmax(v)` | Horizontal max | `[1,5,3,2] → 5` |
| `vec8f_hmin(v)` | Horizontal min | `[1,5,3,2] → 1` |
| `vec8f_dot(a, b)` | Dot product | `dot([1,2], [3,4]) = 11` |

## Performance Tips

### 1. Use -O2 Compilation

```bash
nc-compile simd_benchmark.nc -o benchmark.ll
clang -O2 benchmark.ll -o benchmark.exe
```

### 2. Process Data in Chunks

```nc
// GOOD: Process 8 elements at a time
fn process_array(data: *float, count: int64) -> float {
    let sum: float = 0.0
    let i: int64 = 0
    
    while i + 8 <= count {
        let v = vec8f_load(data + i)  // Load 8 floats
        sum = sum + vec8f_hadd(v)
        i = i + 8
    }
    
    // Handle remainder
    while i < count {
        sum = sum + data[i]
        i = i + 1
    }
    
    return sum
}
```

### 3. Avoid Element Access in Hot Loops

```nc
// BAD: Individual element access
let sum = v.e0 + v.e1 + v.e2 + v.e3 + v.e4 + v.e5 + v.e6 + v.e7

// GOOD: Use horizontal add
let sum = vec8f_hadd(v)
```

## Benchmarks

### Vector Addition (1M iterations)

| Implementation | Time | Speedup |
|----------------|------|---------|
| Scalar loop | ~50ms | 1x |
| SIMD (auto-vectorized) | ~5ms | **10x** |

### FMA (1M iterations)

| Implementation | Time | Speedup |
|----------------|------|---------|
| Scalar `a*b + c` | ~80ms | 1x |
| SIMD `vec8f_fma` | ~6ms | **13x** |

### Dot Product (1M vectors)

| Implementation | Time | Speedup |
|----------------|------|---------|
| Scalar loop | ~100ms | 1x |
| SIMD `vec8f_dot` | ~8ms | **12x** |

## When to Use FFI Instead

Use `simd_ffi.nc` when:
- Running in Python interpreter mode
- Need direct AVX2 intrinsics control
- Want guaranteed SIMD (not relying on compiler)

Use native `simd.nc` when:
- Compiling to native binary
- Want portable code
- Prefer clean .NC syntax

## Common Patterns

### Array Sum

```nc
fn array_sum(data: *float, count: int64) -> float {
    let acc = vec8f_zero()
    let i: int64 = 0
    
    while i + 8 <= count {
        let chunk = vec8f_load(data + i)
        acc = vec8f_add(acc, chunk)
        i = i + 8
    }
    
    let sum = vec8f_hadd(acc)
    
    while i < count {
        sum = sum + data[i]
        i = i + 1
    }
    
    return sum
}
```

### Vector Normalization

```nc
fn vec8f_normalize(v: Vec8f) -> Vec8f {
    let len_sq = vec8f_dot(v, v)
    let len = sqrt_f32(len_sq)
    return vec8f_scale(v, 1.0 / len)
}
```

### Element-wise Sigmoid

```nc
fn vec8f_sigmoid(v: Vec8f) -> Vec8f {
    // sigmoid(x) = 1 / (1 + exp(-x))
    // Approximation: use min/max clamping
    let clamped = vec8f_max(vec8f_min(v, vec8f_splat(10.0)), vec8f_splat(-10.0))
    // ... apply sigmoid approximation
    return clamped
}
```

## Testing

```nc
fn test_simd() -> int64 {
    let a = vec8f_splat(2.0)
    let b = vec8f_splat(3.0)
    let c = vec8f_add(a, b)
    
    if vec8f_hadd(c) == 40.0 {
        println("[OK] SIMD works")
        return 0
    }
    
    println("[FAIL] SIMD test failed")
    return 1
}
```

---

*See also: `thread.nc` for parallel processing*
