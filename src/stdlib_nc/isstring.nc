// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// isstring.nc - String type checking for NoodleCore
// Ported from isstring.py 2026-03-11

// Check if value is a string
pub fn create(value: any) -> bool {
    return is_string(value)
}

// Check if all values are strings
pub fn all(values: list) -> bool {
    for v in values {
        if !is_string(v) { return false }
    }
    return true
}

// Check if any value is a string
pub fn any(values: list) -> bool {
    for v in values {
        if is_string(v) { return true }
    }
    return false
}

// Check if string is numeric
pub fn is_numeric(s: string) -> bool {
    if s.length() == 0 { return false }
    
    let has_digit = false
    let has_dot = false
    let has_e = false
    
    for i in range(0, s.length()) {
        let c = s[i]
        
        // First char can be sign
        if i == 0 && (c == '-' || c == '+') {
            continue
        }
        
        // Digits
        if c >= '0' && c <= '9' {
            has_digit = true
            continue
        }
        
        // Decimal point
        if c == '.' && !has_dot {
            has_dot = true
            continue
        }
        
        // Scientific notation
        if (c == 'e' || c == 'E') && !has_e && has_digit {
            has_e = true
            has_digit = false  // Need digit after e
            continue
        }
        
        // Sign after e
        if has_e && !has_digit && (c == '-' || c == '+') {
            continue
        }
        
        return false
    }
    
    return has_digit
}

// Check if string is integer
pub fn is_integer(s: string) -> bool {
    if s.length() == 0 { return false }
    
    for i in range(0, s.length()) {
        let c = s[i]
        if i == 0 && (c == '-' || c == '+') { continue }
        if c < '0' || c > '9' { return false }
    }
    
    return true
}

// Count strings
pub fn count(values: list) -> int {
    let c = 0
    for v in values {
        if is_string(v) { c = c + 1 }
    }
    return c
}

// Filter strings
pub fn filter(values: list) -> list {
    let result = []
    for v in values {
        if is_string(v) { result.append(v) }
    }
    return result
}

// First string
pub fn first(values: list) -> any {
    for v in values {
        if is_string(v) { return v }
    }
    return none
}

// Test function
pub fn test() -> int {
    assert(create("hello"), "isstring.create failed")
    assert(!create(42), "isstring.create negative failed")
    
    assert(all(["a", "b", "c"]), "isstring.all failed")
    assert(!all(["a", 1, "c"]), "isstring.all negative failed")
    
    assert(any([1, "two", 3]), "isstring.any failed")
    
    assert(is_numeric("42"), "isstring.is_numeric int failed")
    assert(is_numeric("3.14"), "isstring.is_numeric float failed")
    assert(is_numeric("1e10"), "isstring.is_numeric scientific failed")
    assert(!is_numeric("hello"), "isstring.is_numeric negative failed")
    
    assert(is_integer("42"), "isstring.is_integer failed")
    assert(!is_integer("3.14"), "isstring.is_integer negative failed")
    
    print("[OK] isstring.nc tests passed")
    return 8
}
