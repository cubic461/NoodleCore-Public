// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// find.nc - Search utilities for NoodleCore
// Ported from find.py 2026-03-11

// Find first element matching predicate
pub fn first(arr: list, predicate: function) -> any {
    for elem in arr {
        if predicate(elem) {
            return elem
        }
    }
    return none
}

// Find last element matching predicate
pub fn last(arr: list, predicate: function) -> any {
    let result = none
    for elem in arr {
        if predicate(elem) {
            result = elem
        }
    }
    return result
}

// Find all elements matching predicate
pub fn all(arr: list, predicate: function) -> list {
    let result = []
    for elem in arr {
        if predicate(elem) {
            result.append(elem)
        }
    }
    return result
}

// Find index of first matching element
pub fn index(arr: list, predicate: function) -> int {
    for i in range(0, arr.length()) {
        if predicate(arr[i]) {
            return i
        }
    }
    return -1
}

// Find index of last matching element
pub fn last_index(arr: list, predicate: function) -> int {
    let result = -1
    for i in range(0, arr.length()) {
        if predicate(arr[i]) {
            result = i
        }
    }
    return result
}

// Find all indices matching predicate
pub fn indices(arr: list, predicate: function) -> list {
    let result = []
    for i in range(0, arr.length()) {
        if predicate(arr[i]) {
            result.append(i)
        }
    }
    return result
}

// Check if any element matches
pub fn any(arr: list, predicate: function) -> bool {
    for elem in arr {
        if predicate(elem) {
            return true
        }
    }
    return false
}

// Check if all elements match
pub fn every(arr: list, predicate: function) -> bool {
    for elem in arr {
        if !predicate(elem) {
            return false
        }
    }
    return true
}

// Check if none match
pub fn none(arr: list, predicate: function) -> bool {
    for elem in arr {
        if predicate(elem) {
            return false
        }
    }
    return true
}

// Find with default value
pub fn first_or(arr: list, predicate: function, default: any) -> any {
    for elem in arr {
        if predicate(elem) {
            return elem
        }
    }
    return default
}

// Test function
pub fn test() -> int {
    let nums = [1, 2, 3, 4, 5, 6, 7, 8, 9]
    
    // Test first
    let even = first(nums, fn(x: int) -> bool { return x % 2 == 0 })
    assert(even == 2, "find.first failed")
    
    // Test last
    let last_even = last(nums, fn(x: int) -> bool { return x % 2 == 0 })
    assert(last_even == 8, "find.last failed")
    
    // Test all
    let all_even = all(nums, fn(x: int) -> bool { return x % 2 == 0 })
    assert(all_even == [2, 4, 6, 8], "find.all failed")
    
    // Test index
    let idx = index(nums, fn(x: int) -> bool { return x > 5 })
    assert(idx == 5, "find.index failed")
    
    // Test any/every
    assert(any(nums, fn(x: int) -> bool { return x > 8 }), "find.any failed")
    assert(every(nums, fn(x: int) -> bool { return x > 0 }), "find.every failed")
    assert(none(nums, fn(x: int) -> bool { return x > 10 }), "find.none failed")
    
    print("[OK] find.nc tests passed")
    return 8
}
