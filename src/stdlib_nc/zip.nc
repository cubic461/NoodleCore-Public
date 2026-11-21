// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// zip.nc - Zip utilities for NoodleCore
// Ported from zip.py 2026-03-11

// Zip two lists together
pub fn two(a: list, b: list) -> list {
    let result = []
    let len = min(a.length(), b.length())
    
    for i in range(0, len) {
        result.append([a[i], b[i]])
    }
    
    return result
}

// Zip multiple lists
pub fn many(lists: list) -> list {
    if lists.length() == 0 { return [] }
    
    let min_len = lists[0].length()
    for lst in lists {
        if lst.length() < min_len {
            min_len = lst.length()
        }
    }
    
    let result = []
    for i in range(0, min_len) {
        let tuple = []
        for lst in lists {
            tuple.append(lst[i])
        }
        result.append(tuple)
    }
    
    return result
}

// Zip with index
pub fn with_index(arr: list, start: int = 0) -> list {
    let result = []
    for i in range(0, arr.length()) {
        result.append([start + i, arr[i]])
    }
    return result
}

// Zip with custom function
pub fn with_fn(a: list, b: list, fn: function) -> list {
    let result = []
    let len = min(a.length(), b.length())
    
    for i in range(0, len) {
        result.append(fn(a[i], b[i]))
    }
    
    return result
}

// Zip longest (fill with default)
pub fn longest(a: list, b: list, fill: any = none) -> list {
    let max_len = max(a.length(), b.length())
    let result = []
    
    for i in range(0, max_len) {
        let va = i < a.length() ? a[i] : fill
        let vb = i < b.length() ? b[i] : fill
        result.append([va, vb])
    }
    
    return result
}

// Zip dict (keys and values)
pub fn dict(keys: list, values: list) -> dict {
    let result = {}
    let len = min(keys.length(), values.length())
    
    for i in range(0, len) {
        result[keys[i]] = values[i]
    }
    
    return result
}

// Test function
pub fn test() -> int {
    let a = [1, 2, 3]
    let b = [4, 5, 6]
    
    let zipped = two(a, b)
    assert(zipped == [[1, 4], [2, 5], [3, 6]], "zip.two failed")
    
    let indexed = with_index(a)
    assert(indexed == [[0, 1], [1, 2], [2, 3]], "zip.with_index failed")
    
    let summed = with_fn(a, b, fn(x: int, y: int) -> int { return x + y })
    assert(summed == [5, 7, 9], "zip.with_fn failed")
    
    let d = dict(["a", "b"], [1, 2])
    assert(d["a"] == 1, "zip.dict failed")
    
    print("[OK] zip.nc tests passed")
    return 8
}
