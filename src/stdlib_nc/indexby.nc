// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// indexby.nc - Index by key for NoodleCore
// Ported from indexby.py 2026-03-11

// Index list by property
pub fn by_prop(arr: list, prop_name: string) -> dict {
    let result = {}
    for i in range(0, arr.length()) {
        let key = arr[i][prop_name]
        result[key] = i
    }
    return result
}

// Index by function
pub fn by_fn(arr: list, key_fn: function) -> dict {
    let result = {}
    for i in range(0, arr.length()) {
        let key = key_fn(arr[i])
        result[key] = i
    }
    return result
}

// Index multiple items by key (returns lists)
pub fn multi_by_prop(arr: list, prop_name: string) -> dict {
    let result = {}
    for elem in arr {
        let key = elem[prop_name]
        if !result.has(key) {
            result[key] = []
        }
        result[key].append(elem)
    }
    return result
}

// Index by position in nested list
pub fn by_position(arr: list, pos: int) -> dict {
    let result = {}
    for i in range(0, arr.length()) {
        let key = arr[i][pos]
        result[key] = i
    }
    return result
}

// Test function
pub fn test() -> int {
    let people = [
        {"name": "Alice", "age": 30},
        {"name": "Bob", "age": 25}
    ]
    
    let by_name = by_prop(people, "name")
    assert(by_name["Alice"] == 0, "indexby.by_prop failed")
    assert(by_name["Bob"] == 1, "indexby.by_prop second failed")
    
    let by_age = by_fn(people, fn(p: dict) -> int { return p["age"] })
    assert(by_age[30] == 0, "indexby.by_fn failed")
    
    print("[OK] indexby.nc tests passed")
    return 8
}
