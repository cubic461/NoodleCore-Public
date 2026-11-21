// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// last.nc - Last utilities for NoodleCore
// Ported from last.py 2026-03-11

// Get last n elements
pub fn take(arr: list, n: int) -> list {
    if n <= 0 { return [] }
    if n >= arr.length() { return arr.copy() }
    return arr[arr.length()-n:]
}

// Get last element
pub fn last(arr: list) -> any {
    if arr.length() == 0 { return none }
    return arr[arr.length()-1]
}

// Get last element or default
pub fn last_or(arr: list, default: any) -> any {
    if arr.length() == 0 { return default }
    return arr[arr.length()-1]
}

// Get last matching predicate
pub fn last_where(arr: list, predicate: function) -> any {
    let result = none
    for elem in arr {
        if predicate(elem) {
            result = elem
        }
    }
    return result
}

// Take last while predicate is true (from end)
pub fn take_while(arr: list, predicate: function) -> list {
    let result = []
    for i in range(arr.length()-1, -1, -1) {
        if !predicate(arr[i]) {
            break
        }
        result.insert(0, arr[i])
    }
    return result
}

// Test function
pub fn test() -> int {
    let nums = [1, 2, 3, 4, 5]
    
    assert(take(nums, 2) == [4, 5], "last.take failed")
    assert(last(nums) == 5, "last.last failed")
    assert(last_or([], 0) == 0, "last.last_or failed")
    
    let last_even = last_where(nums, fn(x: int) -> bool { return x % 2 == 0 })
    assert(last_even == 4, "last.last_where failed")
    
    print("[OK] last.nc tests passed")
    return 8
}
