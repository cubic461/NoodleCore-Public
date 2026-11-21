// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// interleave.nc - Interleave utilities for NoodleCore
// Ported from interleave.py 2026-03-11

// Interleave two lists
pub fn two(a: list, b: list) -> list {
    let result = []
    let max_len = max(a.length(), b.length())
    
    for i in range(0, max_len) {
        if i < a.length() { result.append(a[i]) }
        if i < b.length() { result.append(b[i]) }
    }
    
    return result
}

// Interleave multiple lists
pub fn many(lists: list) -> list {
    if lists.length() == 0 { return [] }
    
    let max_len = 0
    for lst in lists {
        if lst.length() > max_len { max_len = lst.length() }
    }
    
    let result = []
    for i in range(0, max_len) {
        for lst in lists {
            if i < lst.length() {
                result.append(lst[i])
            }
        }
    }
    
    return result
}

// Interleave with separator
pub fn with_sep(arr: list, sep: any) -> list {
    if arr.length() == 0 { return [] }
    
    let result = [arr[0]]
    for i in range(1, arr.length()) {
        result.append(sep)
        result.append(arr[i])
    }
    return result
}

// Interleave with function
pub fn with_fn(a: list, b: list, fn: function) -> list {
    let result = []
    let len = min(a.length(), b.length())
    
    for i in range(0, len) {
        result.append(fn(a[i], b[i]))
    }
    
    return result
}

// Round-robin from lists
pub fn round_robin(lists: list) -> list {
    return many(lists)
}

// Test function
pub fn test() -> int {
    let a = [1, 2, 3]
    let b = [4, 5, 6]
    
    let interleaved = two(a, b)
    assert(interleaved == [1, 4, 2, 5, 3, 6], "interleave.two failed")
    
    let with_comma = with_sep(a, 0)
    assert(with_comma == [1, 0, 2, 0, 3], "interleave.with_sep failed")
    
    let many_result = many([[1, 2], [3, 4], [5, 6]])
    assert(many_result == [1, 3, 5, 2, 4, 6], "interleave.many failed")
    
    print("[OK] interleave.nc tests passed")
    return 8
}
