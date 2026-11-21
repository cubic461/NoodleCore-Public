// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// take.nc - Take utilities for NoodleCore
// Ported from take.py 2026-03-11

// Take first n elements
pub fn first(arr: list, n: int) -> list {
    if n <= 0 { return [] }
    if n >= arr.length() { return arr.copy() }
    return arr[:n]
}

// Take last n elements
pub fn last(arr: list, n: int) -> list {
    if n <= 0 { return [] }
    if n >= arr.length() { return arr.copy() }
    return arr[arr.length()-n:]
}

// Take while predicate is true
pub fn while_true(arr: list, predicate: function) -> list {
    let result = []
    for elem in arr {
        if !predicate(elem) { break }
        result.append(elem)
    }
    return result
}

// Take until predicate is true
pub fn until_true(arr: list, predicate: function) -> list {
    let result = []
    for elem in arr {
        if predicate(elem) { break }
        result.append(elem)
    }
    return result
}

// Take n from start
pub fn from_start(arr: list, n: int) -> list {
    return first(arr, n)
}

// Take n from end
pub fn from_end(arr: list, n: int) -> list {
    return last(arr, n)
}

// Take every nth
pub fn every(arr: list, n: int) -> list {
    if n <= 0 { return [] }
    let result = []
    for i in range(0, arr.length(), n) {
        result.append(arr[i])
    }
    return result
}

// Take between indices
pub fn between(arr: list, start: int, end: int) -> list {
    if start < 0 { start = 0 }
    if end > arr.length() { end = arr.length() }
    if start >= end { return [] }
    return arr[start:end]
}

// Test function
pub fn test() -> int {
    let arr = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    
    assert(first(arr, 3) == [1, 2, 3], "take.first failed")
    assert(last(arr, 3) == [8, 9, 10], "take.last failed")
    
    let tw = while_true(arr, fn(x: int) -> bool { return x < 5 })
    assert(tw == [1, 2, 3, 4], "take.while_true failed")
    
    let tu = until_true(arr, fn(x: int) -> bool { return x > 5 })
    assert(tu == [1, 2, 3, 4, 5], "take.until_true failed")
    
    assert(every(arr, 3) == [1, 4, 7, 10], "take.every failed")
    
    print("[OK] take.nc tests passed")
    return 8
}
