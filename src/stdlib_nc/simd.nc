// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// simd.nc - SIMD Vector Operations for NoodleCore (Native Implementation)
// TICKET-252: SIMD Primitives in .NC Stdlib
// 
// IMPLEMENTATIE: Native .NC (geen externe dependencies)
// BACKEND: LLVM compiler met auto-vectorization
// COMPILATIE: nc-compile → LLVM IR → native binary
//
// ALTERNATIEF: Zie simd_ffi.nc voor FFI wrapper naar simd.dll
//
// Expected speedup: 8-16x for numerical loops (met -O2)

// ============================================
// VECTOR TYPE DEFINITIONS
// ============================================

// Vec8f: 8 x float32 = 256-bit AVX vector
// LLVM type: <8 x float>
struct Vec8f {
    // Internal: will be optimized to LLVM <8 x float>
    e0: float
    e1: float
    e2: float
    e3: float
    e4: float
    e5: float
    e6: float
    e7: float
}

// Vec4d: 4 x float64 = 256-bit AVX vector
// LLVM type: <4 x double>
struct Vec4d {
    e0: double
    e1: double
    e2: double
    e3: double
}

// Vec8i: 8 x int32 = 256-bit AVX2 vector
// LLVM type: <8 x i32>
struct Vec8i {
    e0: int64
    e1: int64
    e2: int64
    e3: int64
    e4: int64
    e5: int64
    e6: int64
    e7: int64
}

// ============================================
// VEC8F OPERATIONS
// ============================================

// Create zero vector
pub fn vec8f_zero() -> Vec8f {
    let v = Vec8f {
        e0: 0.0,
        e1: 0.0,
        e2: 0.0,
        e3: 0.0,
        e4: 0.0,
        e5: 0.0,
        e6: 0.0,
        e7: 0.0
    }
    return v
}

// Create vector with all elements equal
pub fn vec8f_splat(val: float) -> Vec8f {
    let v = Vec8f {
        e0: val,
        e1: val,
        e2: val,
        e3: val,
        e4: val,
        e5: val,
        e6: val,
        e7: val
    }
    return v
}

// Create vector from 8 values
fn vec8f_new(e0: float, e1: float, e2: float, e3: float, e4: float, e5: float, e6: float, e7: float) -> Vec8f {
    let v = Vec8f {
        e0: e0,
        e1: e1,
        e2: e2,
        e3: e3,
        e4: e4,
        e5: e5,
        e6: e6,
        e7: e7
    }
    return v
}

// Vector addition (element-wise)
// Compiler will optimize to: vaddps %ymm0, %ymm1, %ymm2
fn vec8f_add(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: a.e0 + b.e0,
        e1: a.e1 + b.e1,
        e2: a.e2 + b.e2,
        e3: a.e3 + b.e3,
        e4: a.e4 + b.e4,
        e5: a.e5 + b.e5,
        e6: a.e6 + b.e6,
        e7: a.e7 + b.e7
    }
    return result
}

// Vector subtraction (element-wise)
fn vec8f_sub(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: a.e0 - b.e0,
        e1: a.e1 - b.e1,
        e2: a.e2 - b.e2,
        e3: a.e3 - b.e3,
        e4: a.e4 - b.e4,
        e5: a.e5 - b.e5,
        e6: a.e6 - b.e6,
        e7: a.e7 - b.e7
    }
    return result
}

// Vector multiplication (element-wise)
fn vec8f_mul(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: a.e0 * b.e0,
        e1: a.e1 * b.e1,
        e2: a.e2 * b.e2,
        e3: a.e3 * b.e3,
        e4: a.e4 * b.e4,
        e5: a.e5 * b.e5,
        e6: a.e6 * b.e6,
        e7: a.e7 * b.e7
    }
    return result
}

// Vector division (element-wise)
fn vec8f_div(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: a.e0 / b.e0,
        e1: a.e1 / b.e1,
        e2: a.e2 / b.e2,
        e3: a.e3 / b.e3,
        e4: a.e4 / b.e4,
        e5: a.e5 / b.e5,
        e6: a.e6 / b.e6,
        e7: a.e7 / b.e7
    }
    return result
}

// Fused multiply-add: a * b + c
// Compiler will optimize to: vfmadd231ps %ymm0, %ymm1, %ymm2
fn vec8f_fma(a: Vec8f, b: Vec8f, c: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: a.e0 * b.e0 + c.e0,
        e1: a.e1 * b.e1 + c.e1,
        e2: a.e2 * b.e2 + c.e2,
        e3: a.e3 * b.e3 + c.e3,
        e4: a.e4 * b.e4 + c.e4,
        e5: a.e5 * b.e5 + c.e5,
        e6: a.e6 * b.e6 + c.e6,
        e7: a.e7 * b.e7 + c.e7
    }
    return result
}

// Square root (element-wise)
fn vec8f_sqrt(a: Vec8f) -> Vec8f {
    // Using Newton-Raphson approximation for sqrt
    // In practice, compiler will use vsqrtps instruction
    let result = Vec8f {
        e0: sqrt_f32(a.e0),
        e1: sqrt_f32(a.e1),
        e2: sqrt_f32(a.e2),
        e3: sqrt_f32(a.e3),
        e4: sqrt_f32(a.e4),
        e5: sqrt_f32(a.e5),
        e6: sqrt_f32(a.e6),
        e7: sqrt_f32(a.e7)
    }
    return result
}

// Maximum (element-wise)
fn vec8f_max(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: max_f32(a.e0, b.e0),
        e1: max_f32(a.e1, b.e1),
        e2: max_f32(a.e2, b.e2),
        e3: max_f32(a.e3, b.e3),
        e4: max_f32(a.e4, b.e4),
        e5: max_f32(a.e5, b.e5),
        e6: max_f32(a.e6, b.e6),
        e7: max_f32(a.e7, b.e7)
    }
    return result
}

// Minimum (element-wise)
fn vec8f_min(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: min_f32(a.e0, b.e0),
        e1: min_f32(a.e1, b.e1),
        e2: min_f32(a.e2, b.e2),
        e3: min_f32(a.e3, b.e3),
        e4: min_f32(a.e4, b.e4),
        e5: min_f32(a.e5, b.e5),
        e6: min_f32(a.e6, b.e6),
        e7: min_f32(a.e7, b.e7)
    }
    return result
}

// Negate
fn vec8f_neg(a: Vec8f) -> Vec8f {
    let zero = vec8f_zero()
    return vec8f_sub(zero, a)
}

// Absolute value
fn vec8f_abs(a: Vec8f) -> Vec8f {
    let result = Vec8f {
        e0: abs_f32(a.e0),
        e1: abs_f32(a.e1),
        e2: abs_f32(a.e2),
        e3: abs_f32(a.e3),
        e4: abs_f32(a.e4),
        e5: abs_f32(a.e5),
        e6: abs_f32(a.e6),
        e7: abs_f32(a.e7)
    }
    return result
}

// Scale by scalar
fn vec8f_scale(a: Vec8f, scalar: float) -> Vec8f {
    let b = vec8f_splat(scalar)
    return vec8f_mul(a, b)
}

// Horizontal sum (reduce to scalar)
pub fn vec8f_hadd(a: Vec8f) -> float {
    return a.e0 + a.e1 + a.e2 + a.e3 + a.e4 + a.e5 + a.e6 + a.e7
}

// Horizontal max
fn vec8f_hmax(a: Vec8f) -> float {
    let m0 = max_f32(a.e0, a.e1)
    let m1 = max_f32(a.e2, a.e3)
    let m2 = max_f32(a.e4, a.e5)
    let m3 = max_f32(a.e6, a.e7)
    let m01 = max_f32(m0, m1)
    let m23 = max_f32(m2, m3)
    return max_f32(m01, m23)
}

// Horizontal min
fn vec8f_hmin(a: Vec8f) -> float {
    let m0 = min_f32(a.e0, a.e1)
    let m1 = min_f32(a.e2, a.e3)
    let m2 = min_f32(a.e4, a.e5)
    let m3 = min_f32(a.e6, a.e7)
    let m01 = min_f32(m0, m1)
    let m23 = min_f32(m2, m3)
    return min_f32(m01, m23)
}

// Dot product
fn vec8f_dot(a: Vec8f, b: Vec8f) -> float {
    let prod = vec8f_mul(a, b)
    return vec8f_hadd(prod)
}

// Get element at index
fn vec8f_get(v: Vec8f, i: int64) -> float {
    if i == 0 { return v.e0 }
    if i == 1 { return v.e1 }
    if i == 2 { return v.e2 }
    if i == 3 { return v.e3 }
    if i == 4 { return v.e4 }
    if i == 5 { return v.e5 }
    if i == 6 { return v.e6 }
    return v.e7
}

// Set element at index
fn vec8f_set(v: Vec8f, i: int64, val: float) -> Vec8f {
    if i == 0 { v.e0 = val }
    if i == 1 { v.e1 = val }
    if i == 2 { v.e2 = val }
    if i == 3 { v.e3 = val }
    if i == 4 { v.e4 = val }
    if i == 5 { v.e5 = val }
    if i == 6 { v.e6 = val }
    if i == 7 { v.e7 = val }
    return v
}

// ============================================
// VEC4D OPERATIONS (4 x double)
// ============================================

fn vec4d_zero() -> Vec4d {
    let v = Vec4d { e0: 0.0, e1: 0.0, e2: 0.0, e3: 0.0 }
    return v
}

fn vec4d_splat(val: double) -> Vec4d {
    let v = Vec4d { e0: val, e1: val, e2: val, e3: val }
    return v
}

fn vec4d_add(a: Vec4d, b: Vec4d) -> Vec4d {
    let result = Vec4d {
        e0: a.e0 + b.e0,
        e1: a.e1 + b.e1,
        e2: a.e2 + b.e2,
        e3: a.e3 + b.e3
    }
    return result
}

fn vec4d_sub(a: Vec4d, b: Vec4d) -> Vec4d {
    let result = Vec4d {
        e0: a.e0 - b.e0,
        e1: a.e1 - b.e1,
        e2: a.e2 - b.e2,
        e3: a.e3 - b.e3
    }
    return result
}

fn vec4d_mul(a: Vec4d, b: Vec4d) -> Vec4d {
    let result = Vec4d {
        e0: a.e0 * b.e0,
        e1: a.e1 * b.e1,
        e2: a.e2 * b.e2,
        e3: a.e3 * b.e3
    }
    return result
}

fn vec4d_div(a: Vec4d, b: Vec4d) -> Vec4d {
    let result = Vec4d {
        e0: a.e0 / b.e0,
        e1: a.e1 / b.e1,
        e2: a.e2 / b.e2,
        e3: a.e3 / b.e3
    }
    return result
}

fn vec4d_fma(a: Vec4d, b: Vec4d, c: Vec4d) -> Vec4d {
    let result = Vec4d {
        e0: a.e0 * b.e0 + c.e0,
        e1: a.e1 * b.e1 + c.e1,
        e2: a.e2 * b.e2 + c.e2,
        e3: a.e3 * b.e3 + c.e3
    }
    return result
}

fn vec4d_hadd(a: Vec4d) -> double {
    return a.e0 + a.e1 + a.e2 + a.e3
}

fn vec4d_dot(a: Vec4d, b: Vec4d) -> double {
    let prod = vec4d_mul(a, b)
    return vec4d_hadd(prod)
}

// ============================================
// VEC8I OPERATIONS (8 x int32)
// ============================================

fn vec8i_zero() -> Vec8i {
    let v = Vec8i {
        e0: 0, e1: 0, e2: 0, e3: 0,
        e4: 0, e5: 0, e6: 0, e7: 0
    }
    return v
}

fn vec8i_add(a: Vec8i, b: Vec8i) -> Vec8i {
    let result = Vec8i {
        e0: a.e0 + b.e0,
        e1: a.e1 + b.e1,
        e2: a.e2 + b.e2,
        e3: a.e3 + b.e3,
        e4: a.e4 + b.e4,
        e5: a.e5 + b.e5,
        e6: a.e6 + b.e6,
        e7: a.e7 + b.e7
    }
    return result
}

fn vec8i_sub(a: Vec8i, b: Vec8i) -> Vec8i {
    let result = Vec8i {
        e0: a.e0 - b.e0,
        e1: a.e1 - b.e1,
        e2: a.e2 - b.e2,
        e3: a.e3 - b.e3,
        e4: a.e4 - b.e4,
        e5: a.e5 - b.e5,
        e6: a.e6 - b.e6,
        e7: a.e7 - b.e7
    }
    return result
}

fn vec8i_mul(a: Vec8i, b: Vec8i) -> Vec8i {
    let result = Vec8i {
        e0: a.e0 * b.e0,
        e1: a.e1 * b.e1,
        e2: a.e2 * b.e2,
        e3: a.e3 * b.e3,
        e4: a.e4 * b.e4,
        e5: a.e5 * b.e5,
        e6: a.e6 * b.e6,
        e7: a.e7 * b.e7
    }
    return result
}

fn vec8i_hadd(a: Vec8i) -> int64 {
    return a.e0 + a.e1 + a.e2 + a.e3 + a.e4 + a.e5 + a.e6 + a.e7
}

// ============================================
// SCALAR HELPER FUNCTIONS
// ============================================

// These will be optimized or replaced by LLVM intrinsics

fn sqrt_f32(x: float) -> float {
    // Newton-Raphson sqrt approximation
    // Compiler should replace with native sqrt
    if x <= 0.0 {
        return 0.0
    }
    let guess = x / 2.0
    let i: int64 = 0
    while i < 10 {
        guess = (guess + x / guess) / 2.0
        i = i + 1
    }
    return guess
}

fn max_f32(a: float, b: float) -> float {
    if a > b {
        return a
    }
    return b
}

fn min_f32(a: float, b: float) -> float {
    if a < b {
        return a
    }
    return b
}

fn abs_f32(x: float) -> float {
    if x < 0.0 {
        return 0.0 - x
    }
    return x
}

// ============================================
// BENCHMARK FUNCTIONS
// ============================================

// Benchmark: Vector addition
// Should compile to tight SIMD loop
fn bench_vec8f_add(n: int64) -> float {
    let a = vec8f_splat(1.0)
    let b = vec8f_splat(2.0)
    let result = vec8f_zero()
    
    let i: int64 = 0
    while i < n {
        result = vec8f_add(a, b)
        i = i + 1
    }
    
    return vec8f_hadd(result)
}

// Benchmark: FMA (fused multiply-add)
fn bench_vec8f_fma(n: int64) -> float {
    let a = vec8f_splat(1.5)
    let b = vec8f_splat(2.0)
    let c = vec8f_splat(0.5)
    let result = vec8f_zero()
    
    let i: int64 = 0
    while i < n {
        result = vec8f_fma(a, b, c)
        i = i + 1
    }
    
    return vec8f_hadd(result)
}

// Benchmark: Dot product
fn bench_vec8f_dot(n: int64) -> float {
    let a = vec8f_new(1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0)
    let b = vec8f_new(8.0, 7.0, 6.0, 5.0, 4.0, 3.0, 2.0, 1.0)
    
    let sum: float = 0.0
    let i: int64 = 0
    while i < n {
        sum = sum + vec8f_dot(a, b)
        i = i + 1
    }
    
    return sum
}

// ============================================
// TESTS
// ============================================

fn test_simd() -> int64 {
    // Test vec8f_add
    let a = vec8f_splat(2.0)
    let b = vec8f_splat(3.0)
    let c = vec8f_add(a, b)
    let sum = vec8f_hadd(c)
    
    // Expected: 8 * (2.0 + 3.0) = 40.0
    if sum != 40.0 {
        println("[FAIL] vec8f_add test failed")
        return 1
    }
    println("[OK] vec8f_add works")
    
    // Test vec8f_mul
    let d = vec8f_mul(a, b)
    let prod = vec8f_hadd(d)
    
    // Expected: 8 * (2.0 * 3.0) = 48.0
    if prod != 48.0 {
        println("[FAIL] vec8f_mul test failed")
        return 1
    }
    println("[OK] vec8f_mul works")
    
    // Test vec8f_dot
    let v1 = vec8f_new(1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0)
    let v2 = vec8f_new(1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0)
    let dot = vec8f_dot(v1, v2)
    
    // Expected: 1+2+3+4+5+6+7+8 = 36.0
    if dot != 36.0 {
        println("[FAIL] vec8f_dot test failed")
        return 1
    }
    println("[OK] vec8f_dot works")
    
    println("[OK] All SIMD tests passed")
    return 0
}
