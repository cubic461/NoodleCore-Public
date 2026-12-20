// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// bigint.nc - Arbitrary precision integers for NoodleCore
// Ported from bigint.py 2026-03-11

// BigInt struct - wraps Python's unlimited precision int
type BigInt = struct {
    _value: int
}

// Create a BigInt from int or string
pub fn new(value: any) -> BigInt {
    if is_struct(value, "BigInt") {
        return BigInt { _value: value._value }
    }
    if is_string(value) {
        // Remove trailing 'n' if present
        let cleaned = value.rstrip("n")
        return BigInt { _value: int(cleaned, 10) }
    }
    return BigInt { _value: int(value, 10) }
}

// Arithmetic operations
pub fn add(a: BigInt, b: BigInt) -> BigInt {
    return BigInt { _value: a._value + b._value }
}

pub fn sub(a: BigInt, b: BigInt) -> BigInt {
    return BigInt { _value: a._value - b._value }
}

pub fn mul(a: BigInt, b: BigInt) -> BigInt {
    return BigInt { _value: a._value * b._value }
}

pub fn div(a: BigInt, b: BigInt) -> BigInt {
    if b._value == 0 {
        panic("BigInt division by zero")
    }
    return BigInt { _value: a._value / b._value }
}

pub fn mod(a: BigInt, b: BigInt) -> BigInt {
    if b._value == 0 {
        panic("BigInt modulo by zero")
    }
    return BigInt { _value: a._value % b._value }
}

pub fn bigint_pow(a: BigInt, b: BigInt) -> BigInt {
    if b._value < 0 {
        panic("Negative exponent not supported for BigInt")
    }
    return BigInt { _value: a._value ** b._value }
}

pub fn neg(a: BigInt) -> BigInt {
    return BigInt { _value: -a._value }
}

pub fn abs(a: BigInt) -> BigInt {
    return BigInt { _value: abs(a._value) }
}

// Comparison operations
pub fn eq(a: BigInt, b: BigInt) -> bool {
    return a._value == b._value
}

pub fn lt(a: BigInt, b: BigInt) -> bool {
    return a._value < b._value
}

pub fn le(a: BigInt, b: BigInt) -> bool {
    return a._value <= b._value
}

pub fn gt(a: BigInt, b: BigInt) -> bool {
    return a._value > b._value
}

pub fn ge(a: BigInt, b: BigInt) -> bool {
    return a._value >= b._value
}

// Bitwise operations
pub fn band(a: BigInt, b: BigInt) -> BigInt {
    return BigInt { _value: a._value & b._value }
}

pub fn bor(a: BigInt, b: BigInt) -> BigInt {
    return BigInt { _value: a._value | b._value }
}

pub fn bxor(a: BigInt, b: BigInt) -> BigInt {
    return BigInt { _value: a._value ^ b._value }
}

pub fn bnot(a: BigInt) -> BigInt {
    return BigInt { _value: ~a._value }
}

pub fn shl(a: BigInt, b: BigInt) -> BigInt {
    if b._value < 0 {
        panic("Negative shift count")
    }
    return BigInt { _value: a._value << b._value }
}

pub fn shr(a: BigInt, b: BigInt) -> BigInt {
    if b._value < 0 {
        panic("Negative shift count")
    }
    return BigInt { _value: a._value >> b._value }
}

// Conversions
pub fn bigint_to_int(a: BigInt) -> int {
    return a._value
}

pub fn to_float(a: BigInt) -> float {
    return float(a._value)
}

pub fn to_string(a: BigInt) -> string {
    return str(a._value)
}

pub fn to_hex(a: BigInt) -> string {
    return hex(a._value)
}

pub fn to_binary(a: BigInt) -> string {
    return bin(a._value)
}

pub fn to_octal(a: BigInt) -> string {
    return oct(a._value)
}

// From conversions
pub fn from_hex(hex_string: string) -> BigInt {
    return BigInt { _value: int(hex_string, 16) }
}

pub fn from_binary(bin_string: string) -> BigInt {
    return BigInt { _value: int(bin_string, 2) }
}

pub fn from_octal(oct_string: string) -> BigInt {
    return BigInt { _value: int(oct_string, 8) }
}

// Utility methods
pub fn bit_length(a: BigInt) -> int {
    return a._value.bit_length()
}

pub fn is_even(a: BigInt) -> bool {
    return a._value % 2 == 0
}

pub fn is_odd(a: BigInt) -> bool {
    return a._value % 2 != 0
}

pub fn is_positive(a: BigInt) -> bool {
    return a._value > 0
}

pub fn is_negative(a: BigInt) -> bool {
    return a._value < 0
}

pub fn is_zero(a: BigInt) -> bool {
    return a._value == 0
}


// Euclidische gcd op int (math-ext pendant, intern)
fn _gcd_i(a: int, b: int) -> int {
    let x = a
    let y = b
    if a < 0 { x = -a }
    if b < 0 { y = -b }
    while y != 0 {
        let t = y
        y = x % y
        x = t
    }
    return x
}

pub fn gcd(a: BigInt, b: BigInt) -> BigInt {
    return BigInt { _value: _gcd_i(a._value, b._value) }
}

pub fn lcm(a: BigInt, b: BigInt) -> BigInt {
    if a._value == 0 || b._value == 0 {
        return BigInt { _value: 0 }
    }
    let product = abs(a._value * b._value)
    return BigInt { _value: product / _gcd_i(a._value, b._value) }
}

pub fn len(a: BigInt) -> int {
    return str(abs(a._value)).length()
}

// Check if string is BigInt literal (ends with 'n')
pub fn is_literal(text: string) -> bool {
    return text.endswith("n") && text.length() > 1
}

// Parse BigInt literal
pub fn parse_literal(text: string) -> BigInt {
    if !text.endswith("n") {
        panic("Invalid BigInt literal: " + text)
    }
    let num_part = substring(text, 0, length(text) - 1)
    return BigInt { _value: int(num_part, 0) }
}

// Test function
pub fn test() -> int {
    // Test creation
    let a = new(123)
    let b = new("456")
    assert(bigint_to_int(a) == 123, "bigint.new int failed")
    assert(bigint_to_int(b) == 456, "bigint.new string failed")
    
    // Test arithmetic
    let x = new(100)
    let y = new(7)
    assert(bigint_to_int(add(x, y)) == 107, "bigint.add failed")
    assert(bigint_to_int(sub(x, y)) == 93, "bigint.sub failed")
    assert(bigint_to_int(mul(x, y)) == 700, "bigint.mul failed")
    assert(bigint_to_int(div(x, y)) == 14, "bigint.div failed")
    assert(bigint_to_int(mod(x, y)) == 2, "bigint.mod failed")
    
    // Test large numbers
    let huge = bigint_pow(new(10), new(10))
    assert(huge._value == 10000000000, "bigint.pow failed")
    
    // Test comparisons
    assert(lt(new(5), new(10)), "bigint.lt failed")
    assert(eq(new(5), new(5)), "bigint.eq failed")
    
    // Test conversions
    let n = new(255)
    assert(to_hex(n) == "0xff", "bigint.to_hex failed")
    assert(to_binary(n) == "0b11111111", "bigint.to_binary failed")
    
    // Test literal parsing
    let lit = parse_literal("123n")
    assert(bigint_to_int(lit) == 123, "bigint.parse_literal failed")
    
    print("[OK] bigint.nc tests passed")
    return 8
}
