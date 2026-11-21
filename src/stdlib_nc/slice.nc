// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// slice.nc - Slice utilities for NoodleCore
// Ported from slice.py 2026-03-11

// Get slice from list
pub fn from_list(arr: list, start: int, end: int) -> list {
    if start < 0 { start = arr.length() + start }
    if end < 0 { end = arr.length() + end }
    if start < 0 { start = 0 }
    if end > arr.length() { end = arr.length() }
    if start >= end { return [] }
    
    let result = []
    for i in range(start, end) {
        result.append(arr[i])
    }
    return result
}

// Get slice from string
pub fn from_string(s: string, start: int, end: int) -> string {
    return from_list(s.chars(), start, end).join("")
}

// Get every nth element
pub fn step(arr: list, n: int) -> list {
    let result = []
    for i in range(0, arr.length(), n) {
        result.append(arr[i])
    }
    return result
}

// Get elements between start and end with step
pub fn range(arr: list, start: int, end: int, step: int = 1) -> list {
    if step == 0 { return [] }
    
    let result = []
    if step > 0 {
        for i in range(start, end, step) {
            if i >= 0 && i < arr.length() {
                result.append(arr[i])
            }
        }
    } else {
        for i in range(start, end, step) {
            if i >= 0 && i < arr.length() {
                result.append(arr[i])
            }
        }
    }
    return result
}

// Get first n
pub fn first(arr: list, n: int) -> list {
    return from_list(arr, 0, n)
}

// Get last n
pub fn last(arr: list, n: int) -> list {
    return from_list(arr, arr.length() - n, arr.length())
}

// Get all but first n
pub fn drop(arr: list, n: int) -> list {
    return from_list(arr, n, arr.length())
}

// Get all but last n
pub fn drop_last(arr: list, n: int) -> list {
    return from_list(arr, 0, arr.length() - n)
}

// Split at index
pub fn split_at(arr: list, idx: int) -> list {
    return [from_list(arr, 0, idx), from_list(arr, idx, arr.length())]
}

// Test function
pub fn test() -> int {
    let arr = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    
    assert(from_list(arr, 2, 5) == [2, 3, 4], "slice.from_list failed")
    assert(from_list(arr, -3, -1) == [7, 8], "slice.negative failed")
    
    assert(step(arr, 2) == [0, 2, 4, 6, 8], "slice.step failed")
    assert(first(arr, 3) == [0, 1, 2], "slice.first failed")
    assert(last(arr, 3) == [7, 8, 9], "slice.last failed")
    
    let parts = split_at(arr, 5)
    assert(parts[0].length() == 5, "slice.split_at failed")
    
    print("[OK] slice.nc tests passed")
    return 8
}
