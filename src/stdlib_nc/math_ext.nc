// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// math_ext.nc - Extended math utilities for NoodleCore
// Ported from math_ext.py 2026-03-11

// Constants
pub let PI = 3.141592653589793
pub let E = 2.718281828459045
pub let PHI = 1.618033988749895  // Golden ratio
pub let SQRT2 = 1.4142135623730951
pub let LN2 = 0.6931471805599453
pub let LN10 = 2.302585092994046

// Basic operations
pub fn abs(x: float) -> float {
    if x < 0 { return -x }
    return x
}

pub fn sign(x: float) -> int {
    if x > 0 { return 1 }
    if x < 0 { return -1 }
    return 0
}

pub fn floor(x: float) -> int {
    return int(x)
}

pub fn ceil(x: float) -> int {
    let i = int(x)
    if x > i { return i + 1 }
    return i
}

pub fn round(x: float, decimals: int = 0) -> float {
    let factor = 10 ** decimals
    return int(x * factor + 0.5) / factor
}

pub fn trunc(x: float) -> int {
    if x >= 0 { return int(x) }
    return int(x)
}

// Power and roots
pub fn pow(base: float, exp: float) -> float {
    return base ** exp
}

pub fn sqrt(x: float) -> float {
    return x ** 0.5
}

pub fn cbrt(x: float) -> float {
    return x ** (1.0/3.0)
}

pub fn hypot(a: float, b: float) -> float {
    return sqrt(a*a + b*b)
}

pub fn exp(x: float) -> float {
    return E ** x
}

pub fn exp2(x: float) -> float {
    return 2 ** x
}

pub fn log(x: float, base: float = E) -> float {
    return ln(x) / ln(base)
}

pub fn ln(x: float) -> float {
    // Newton-Raphson approximation
    if x <= 0 { return 0 }
    let result = x
    for i in range(0, 20) {
        result = result - 1 + x / exp(result)
    }
    return result
}

pub fn log2(x: float) -> float {
    return log(x, 2)
}

pub fn log10(x: float) -> float {
    return log(x, 10)
}

// Trigonometric functions
pub fn sin(x: float) -> float {
    // Taylor series approximation
    let result = 0.0
    let term = x
    for n in range(0, 15) {
        result = result + term
        term = -term * x * x / ((2*n+2) * (2*n+3))
    }
    return result
}

pub fn cos(x: float) -> float {
    return sin(x + PI/2)
}

pub fn tan(x: float) -> float {
    return sin(x) / cos(x)
}

pub fn asin(x: float) -> float {
    if x < -1 || x > 1 { return 0 }
    // Taylor series
    let result = x
    let term = x
    for n in range(1, 20) {
        term = term * x * x * (2*n-1) * (2*n-1) / ((2*n) * (2*n+1))
        result = result + term / (2*n+1)
    }
    return result
}

pub fn acos(x: float) -> float {
    return PI/2 - asin(x)
}

pub fn atan(x: float) -> float {
    return asin(x / sqrt(1 + x*x))
}

pub fn atan2(y: float, x: float) -> float {
    if x == 0 {
        if y > 0 { return PI/2 }
        if y < 0 { return -PI/2 }
        return 0
    }
    return atan(y/x)
}

// Hyperbolic functions
pub fn sinh(x: float) -> float {
    return (exp(x) - exp(-x)) / 2
}

pub fn cosh(x: float) -> float {
    return (exp(x) + exp(-x)) / 2
}

pub fn tanh(x: float) -> float {
    return sinh(x) / cosh(x)
}

// Utility functions
pub fn clamp(x: float, min_val: float, max_val: float) -> float {
    if x < min_val { return min_val }
    if x > max_val { return max_val }
    return x
}

pub fn lerp(a: float, b: float, t: float) -> float {
    return a + (b - a) * t
}

pub fn inv_lerp(a: float, b: float, value: float) -> float {
    return (value - a) / (b - a)
}

pub fn remap(value: float, in_min: float, in_max: float, out_min: float, out_max: float) -> float {
    let t = inv_lerp(in_min, in_max, value)
    return lerp(out_min, out_max, t)
}

pub fn deg_to_rad(degrees: float) -> float {
    return degrees * PI / 180
}

pub fn rad_to_deg(radians: float) -> float {
    return radians * 180 / PI
}

pub fn is_nan(x: float) -> bool {
    return x != x
}

pub fn is_inf(x: float) -> bool {
    return x == x + 1
}

pub fn is_finite(x: float) -> bool {
    return !is_nan(x) && !is_inf(x)
}

// Min/Max
pub fn min(a: float, b: float) -> float {
    if a < b { return a }
    return b
}

pub fn max(a: float, b: float) -> float {
    if a > b { return a }
    return b
}

pub fn min_of(arr: list) -> float {
    let result = arr[0]
    for elem in arr {
        if elem < result { result = elem }
    }
    return result
}

pub fn max_of(arr: list) -> float {
    let result = arr[0]
    for elem in arr {
        if elem > result { result = elem }
    }
    return result
}

// Statistics
pub fn sum(arr: list) -> float {
    let result = 0.0
    for elem in arr { result = result + elem }
    return result
}

pub fn mean(arr: list) -> float {
    return sum(arr) / arr.length()
}

pub fn variance(arr: list) -> float {
    let m = mean(arr)
    let result = 0.0
    for elem in arr {
        let diff = elem - m
        result = result + diff * diff
    }
    return result / arr.length()
}

pub fn stddev(arr: list) -> float {
    return sqrt(variance(arr))
}

// Factorial and combinations
pub fn factorial(n: int) -> int {
    if n <= 1 { return 1 }
    let result = 1
    for i in range(2, n+1) {
        result = result * i
    }
    return result
}

pub fn binomial(n: int, k: int) -> int {
    if k < 0 || k > n { return 0 }
    return factorial(n) / (factorial(k) * factorial(n-k))
}

pub fn gcd(a: int, b: int) -> int {
    while b != 0 {
        let t = b
        b = a % b
        a = t
    }
    return a
}

pub fn lcm(a: int, b: int) -> int {
    return abs(a * b) / gcd(a, b)
}

// Test function
pub fn test() -> int {
    // Test basic operations
    assert(abs(-5) == 5, "math_ext.abs failed")
    assert(sign(-10) == -1, "math_ext.sign failed")
    assert(floor(3.7) == 3, "math_ext.floor failed")
    assert(ceil(3.2) == 4, "math_ext.ceil failed")
    
    // Test power
    assert(pow(2, 10) == 1024, "math_ext.pow failed")
    assert(sqrt(16) == 4, "math_ext.sqrt failed")
    
    // Test trig
    let sin_0 = sin(0)
    assert(sin_0 < 0.0001 && sin_0 > -0.0001, "math_ext.sin failed")
    
    // Test utility
    assert(clamp(5, 0, 10) == 5, "math_ext.clamp failed")
    assert(clamp(-5, 0, 10) == 0, "math_ext.clamp min failed")
    assert(clamp(15, 0, 10) == 10, "math_ext.clamp max failed")
    
    assert(lerp(0, 10, 0.5) == 5, "math_ext.lerp failed")
    assert(deg_to_rad(180) == PI, "math_ext.deg_to_rad failed")
    
    // Test factorial
    assert(factorial(5) == 120, "math_ext.factorial failed")
    assert(gcd(48, 18) == 6, "math_ext.gcd failed")
    
    print("[OK] math_ext.nc tests passed")
    return 8
}
