// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// negate.nc - Negation utilities for NoodleCore
// Ported from negate.py 2026-03-11

// Negate a predicate
pub fn predicate(fn: function) -> function {
    return fn(x: any) -> bool {
        return !fn(x)
    }
}

// Negate a number
pub fn number(x: float) -> float {
    return -x
}

// Negate a boolean
pub fn bool(x: bool) -> bool {
    return !x
}

// Negate all in list
pub fn list(arr: list) -> list {
    let result = []
    for elem in arr {
        if is_bool(elem) {
            result.append(!elem)
        } else if is_number(elem) {
            result.append(-elem)
        } else {
            result.append(elem)
        }
    }
    return result
}

// Not equal
pub fn not_equal(a: any, b: any) -> bool {
    return a != b
}

// Not in
pub fn not_in(arr: list, value: any) -> bool {
    for elem in arr {
        if elem == value { return false }
    }
    return true
}

// Not empty
pub fn not_empty(arr: list) -> bool {
    return arr.length() > 0
}

// Not none
pub fn not_none(value: any) -> bool {
    return value != none
}

// Not all (at least one false)
pub fn not_all(arr: list, predicate: function) -> bool {
    for elem in arr {
        if !predicate(elem) { return true }
    }
    return false
}

// Not any (all false)
pub fn not_any(arr: list, predicate: function) -> bool {
    for elem in arr {
        if predicate(elem) { return false }
    }
    return true
}

// Test function
pub fn test() -> int {
    let is_even = fn(x: int) -> bool { return x % 2 == 0 }
    let is_odd = predicate(is_even)
    
    assert(is_odd(3), "negate.predicate failed")
    assert(!is_odd(4), "negate.predicate even failed")
    
    assert(number(5) == -5, "negate.number failed")
    assert(bool(true) == false, "negate.bool failed")
    
    assert(not_in([1, 2, 3], 5), "negate.not_in failed")
    assert(!not_in([1, 2, 3], 2), "negate.not_in negative failed")
    
    print("[OK] negate.nc tests passed")
    return 8
}
