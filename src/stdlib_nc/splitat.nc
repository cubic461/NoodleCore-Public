// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// splitat.nc - Split at utilities for NoodleCore
// Ported from splitat.py 2026-03-11

// Split at index
pub fn index(arr: list, idx: int) -> list {
    return [arr[:idx], arr[idx:]]
}

// Split at first matching predicate
pub fn first(arr: list, predicate: function) -> list {
    for i in range(0, arr.length()) {
        if predicate(arr[i]) {
            return [arr[:i], arr[i:]]
        }
    }
    return [arr.copy(), []]
}

// Split at last matching predicate
pub fn last(arr: list, predicate: function) -> list {
    let last_idx = -1
    for i in range(0, arr.length()) {
        if predicate(arr[i]) {
            last_idx = i
        }
    }
    
    if last_idx < 0 {
        return [arr.copy(), []]
    }
    return [arr[:last_idx], arr[last_idx:]]
}

// Split at all matching positions
pub fn all(arr: list, predicate: function) -> list {
    let result = []
    let start = 0
    
    for i in range(0, arr.length()) {
        if predicate(arr[i]) {
            result.append(arr[start:i])
            start = i + 1
        }
    }
    
    result.append(arr[start:])
    return result
}

// Split string at delimiter
pub fn string(s: string, delimiter: string) -> list {
    return s.split(delimiter)
}

// Split string at first delimiter
pub fn string_first(s: string, delimiter: string) -> list {
    let idx = s.find(delimiter)
    if idx < 0 {
        return [s, ""]
    }
    return [s[:idx], s[idx+delimiter.length():]]
}

// Split into chunks of size n
pub fn chunks(arr: list, size: int) -> list {
    if size <= 0 { return [] }
    
    let result = []
    for i in range(0, arr.length(), size) {
        result.append(arr[i:min(i+size, arr.length())])
    }
    
    return result
}

// Split into two halves
pub fn halves(arr: list) -> list {
    let mid = arr.length() / 2
    return [arr[:mid], arr[mid:]]
}

// Test function
pub fn test() -> int {
    let arr = [1, 2, 3, 4, 5]
    
    let parts = index(arr, 2)
    assert(parts[0] == [1, 2] && parts[1] == [3, 4, 5], "splitat.index failed")
    
    let first_parts = first(arr, fn(x: int) -> bool { return x > 2 })
    assert(first_parts[0] == [1, 2], "splitat.first failed")
    
    let h = halves(arr)
    assert(h[0].length() == 2, "splitat.halves failed")
    
    let c = chunks(arr, 2)
    assert(c.length() == 3, "splitat.chunks failed")
    
    print("[OK] splitat.nc tests passed")
    return 8
}
