// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// isempty.nc - Empty checking for NoodleCore
// Ported from isempty.py 2026-03-11

// Check if value is empty
pub fn create(value: any) -> bool {
    if value == none { return true }
    if is_string(value) { return value.length() == 0 }
    if is_list(value) { return value.length() == 0 }
    if is_dict(value) { return value.length() == 0 }
    return false
}

// Check if string is empty
pub fn str(s: string) -> bool {
    return s.length() == 0
}

// Check if string is blank (empty or whitespace)
pub fn str_blank(s: string) -> bool {
    return s.trim().length() == 0
}

// Check if list is empty
pub fn list(arr: list) -> bool {
    return arr.length() == 0
}

// Check if dict is empty
pub fn dict(d: dict) -> bool {
    return d.length() == 0
}

// Check if all are empty
pub fn all(values: list) -> bool {
    for v in values {
        if !create(v) { return false }
    }
    return true
}

// Check if any is empty
pub fn any(values: list) -> bool {
    for v in values {
        if create(v) { return true }
    }
    return false
}

// Count empty values
pub fn count(values: list) -> int {
    let c = 0
    for v in values {
        if create(v) { c = c + 1 }
    }
    return c
}

// Filter empty values
pub fn filter(values: list) -> list {
    let result = []
    for v in values {
        if create(v) { result.append(v) }
    }
    return result
}

// Filter non-empty values
pub fn filter_non(values: list) -> list {
    let result = []
    for v in values {
        if !create(v) { result.append(v) }
    }
    return result
}

// First non-empty
pub fn first(values: list) -> any {
    for v in values {
        if !create(v) { return v }
    }
    return none
}

// Default if empty
pub fn default(value: any, def: any) -> any {
    if create(value) { return def }
    return value
}

// Test function
pub fn test() -> int {
    assert(create(""), "isempty.create string failed")
    assert(create([]), "isempty.create list failed")
    assert(create({}), "isempty.create dict failed")
    assert(!create("hello"), "isempty.create negative failed")
    
    assert(str_blank("   "), "isempty.str_blank failed")
    assert(!str_blank("hello"), "isempty.str_blank negative failed")
    
    assert(all(["", [], {}]), "isempty.all failed")
    assert(!all(["", [1], {}]), "isempty.all negative failed")
    
    assert(any(["", [1], "hi"]), "isempty.any failed")
    
    assert(filter_non(["", [1], "", [2]]) == [[1], [2]], "isempty.filter_non failed")
    
    print("[OK] isempty.nc tests passed")
    return 8
}
