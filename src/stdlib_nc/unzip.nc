// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// unzip.nc - Unzip utilities for NoodleCore
// Ported from unzip.py 2026-03-11

// Unzip list of pairs into two lists
pub fn two(arr: list) -> list {
    let left = []
    let right = []
    
    for pair in arr {
        left.append(pair[0])
        right.append(pair[1])
    }
    
    return [left, right]
}

// Unzip list of tuples into n lists
pub fn many(arr: list) -> list {
    if arr.length() == 0 { return [] }
    
    let n = arr[0].length()
    let results = []
    
    for i in range(0, n) {
        results.append([])
    }
    
    for tuple in arr {
        for i in range(0, n) {
            results[i].append(tuple[i])
        }
    }
    
    return results
}

// Unzip dict into keys and values
pub fn dict(d: dict) -> list {
    let keys = []
    let values = []
    
    for key in d.keys() {
        keys.append(key)
        values.append(d[key])
    }
    
    return [keys, values]
}

// Unzip with index
pub fn with_index(arr: list) -> list {
    let indices = []
    let values = []
    
    for tuple in arr {
        indices.append(tuple[0])
        values.append(tuple[1])
    }
    
    return [indices, values]
}

// Test function
pub fn test() -> int {
    let zipped = [[1, "a"], [2, "b"], [3, "c"]]
    
    let parts = two(zipped)
    assert(parts[0] == [1, 2, 3], "unzip.two left failed")
    assert(parts[1] == ["a", "b", "c"], "unzip.two right failed")
    
    let d = {"a": 1, "b": 2}
    let kv = dict(d)
    assert(kv[0].length() == 2, "unzip.dict failed")
    
    print("[OK] unzip.nc tests passed")
    return 8
}
