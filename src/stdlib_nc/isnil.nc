// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// isnil.nc - Nil checking for NoodleCore
// Ported from isnil.py 2026-03-11

// Check if value is nil
pub fn create(value: any) -> bool {
    return value == none
}

// Check if value is nil or empty
pub fn or_empty(value: any) -> bool {
    if value == none { return true }
    if is_string(value) { return value.length() == 0 }
    if is_list(value) { return value.length() == 0 }
    if is_dict(value) { return value.length() == 0 }
    return false
}

// Check if all values are nil
pub fn all(values: list) -> bool {
    for v in values {
        if v != none { return false }
    }
    return true
}

// Check if any value is nil
pub fn any(values: list) -> bool {
    for v in values {
        if v == none { return true }
    }
    return false
}

// Return value or default if nil
pub fn default(value: any, def: any) -> any {
    if value == none { return def }
    return value
}

// Coalesce - first non-nil value
pub fn coalesce(values: list) -> any {
    for v in values {
        if v != none { return v }
    }
    return none
}

// Count nil values
pub fn count(values: list) -> int {
    let c = 0
    for v in values {
        if v == none { c = c + 1 }
    }
    return c
}

// Filter out nil values
pub fn filter(values: list) -> list {
    let result = []
    for v in values {
        if v != none { result.append(v) }
    }
    return result
}

// Test function
pub fn test() -> int {
    assert(create(none), "isnil.create failed")
    assert(!create(42), "isnil.create negative failed")
    
    assert(all([none, none, none]), "isnil.all failed")
    assert(!all([none, 1, none]), "isnil.all negative failed")
    
    assert(any([1, none, 3]), "isnil.any failed")
    assert(!any([1, 2, 3]), "isnil.any negative failed")
    
    assert(default(none, 42) == 42, "isnil.default failed")
    assert(default(10, 42) == 10, "isnil.default negative failed")
    
    assert(coalesce([none, none, 5]) == 5, "isnil.coalesce failed")
    
    print("[OK] isnil.nc tests passed")
    return 8
}
