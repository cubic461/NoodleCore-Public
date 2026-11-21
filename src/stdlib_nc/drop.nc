// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// drop.nc - Drop utilities for NoodleCore
// Ported from drop.py 2026-03-11

// Drop first n elements
pub fn first(arr: list, n: int) -> list {
    if n <= 0 { return arr.copy() }
    if n >= arr.length() { return [] }
    return arr[n:]
}

// Drop last n elements
pub fn last(arr: list, n: int) -> list {
    if n <= 0 { return arr.copy() }
    if n >= arr.length() { return [] }
    return arr[:arr.length()-n]
}

// Drop while predicate is true
pub fn while_true(arr: list, predicate: function) -> list {
    let i = 0
    while i < arr.length() && predicate(arr[i]) {
        i = i + 1
    }
    return arr[i:]
}

// Drop until predicate is true
pub fn until_true(arr: list, predicate: function) -> list {
    let i = 0
    while i < arr.length() && !predicate(arr[i]) {
        i = i + 1
    }
    return arr[i:]
}

// Drop at index
pub fn at(arr: list, idx: int) -> list {
    if idx < 0 || idx >= arr.length() { return arr.copy() }
    return arr[:idx] + arr[idx+1:]
}

// Drop all matching predicate
pub fn where(arr: list, predicate: function) -> list {
    let result = []
    for elem in arr {
        if !predicate(elem) {
            result.append(elem)
        }
    }
    return result
}

// Drop first matching predicate
pub fn first_where(arr: list, predicate: function) -> list {
    let result = []
    let dropped = false
    for elem in arr {
        if !dropped && predicate(elem) {
            dropped = true
        } else {
            result.append(elem)
        }
    }
    return result
}

// Drop duplicates
pub fn duplicates(arr: list) -> list {
    let seen = {}
    let result = []
    for elem in arr {
        let key = str(elem)
        if !seen.has(key) {
            seen[key] = true
            result.append(elem)
        }
    }
    return result
}

// Test function
pub fn test() -> int {
    let arr = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    
    assert(first(arr, 3) == [4, 5, 6, 7, 8, 9, 10], "drop.first failed")
    assert(last(arr, 3) == [1, 2, 3, 4, 5, 6, 7], "drop.last failed")
    
    let dw = while_true(arr, fn(x: int) -> bool { return x < 5 })
    assert(dw[0] == 5, "drop.while_true failed")
    
    let di = at(arr, 2)
    assert(di.length() == 9 && di[1] == 2 && di[2] == 4, "drop.at failed")
    
    let dups = duplicates([1, 2, 2, 3, 3, 3])
    assert(dups == [1, 2, 3], "drop.duplicates failed")
    
    print("[OK] drop.nc tests passed")
    return 8
}
