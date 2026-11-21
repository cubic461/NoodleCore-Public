// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// head.nc - Head utilities for NoodleCore
// Ported from head.py 2026-03-11

// Get first n elements
pub fn take(arr: list, n: int) -> list {
    if n <= 0 { return [] }
    if n >= arr.length() { return arr.copy() }
    return arr[:n]
}

// Get first element
pub fn first(arr: list) -> any {
    if arr.length() == 0 { return none }
    return arr[0]
}

// Get first element or default
pub fn first_or(arr: list, default: any) -> any {
    if arr.length() == 0 { return default }
    return arr[0]
}

// Get first matching predicate
pub fn first_where(arr: list, predicate: function) -> any {
    for elem in arr {
        if predicate(elem) {
            return elem
        }
    }
    return none
}

// Take while predicate is true
pub fn take_while(arr: list, predicate: function) -> list {
    let result = []
    for elem in arr {
        if !predicate(elem) {
            break
        }
        result.append(elem)
    }
    return result
}

// Span - split at first false
pub fn span(arr: list, predicate: function) -> list {
    let matching = []
    let rest = []
    let found_false = false
    
    for elem in arr {
        if !found_false && predicate(elem) {
            matching.append(elem)
        } else {
            found_false = true
            rest.append(elem)
        }
    }
    
    return [matching, rest]
}

// Break - split at first true (opposite of span)
pub fn break_at(arr: list, predicate: function) -> list {
    return span(arr, fn(x: any) -> bool { return !predicate(x) })
}

// Test function
pub fn test() -> int {
    let nums = [1, 2, 3, 4, 5]
    
    // Test take
    let first3 = take(nums, 3)
    assert(first3 == [1, 2, 3], "head.take failed")
    
    // Test first
    assert(first(nums) == 1, "head.first failed")
    assert(first([]) == none, "head.first empty failed")
    
    // Test first_or
    assert(first_or([], 0) == 0, "head.first_or failed")
    
    // Test first_where
    let even = first_where(nums, fn(x: int) -> bool { return x % 2 == 0 })
    assert(even == 2, "head.first_where failed")
    
    // Test take_while
    let taken = take_while([1, 2, 3, 10, 4, 5], fn(x: int) -> bool { return x < 10 })
    assert(taken == [1, 2, 3], "head.take_while failed")
    
    // Test span
    let parts = span([1, 2, 3, 10, 4], fn(x: int) -> bool { return x < 10 })
    assert(parts[0] == [1, 2, 3], "head.span failed")
    
    print("[OK] head.nc tests passed")
    return 8
}
