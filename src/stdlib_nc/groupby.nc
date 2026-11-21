// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// groupby.nc - Grouping utilities for NoodleCore
// Ported from groupby.py 2026-03-11

// Group elements by key function
pub fn create(arr: list, key_fn: function) -> dict {
    let result = {}
    
    for elem in arr {
        let key = key_fn(elem)
        if !result.has(key) {
            result[key] = []
        }
        result[key].append(elem)
    }
    
    return result
}

// Group by property name
pub fn by_prop(arr: list, prop_name: string) -> dict {
    return create(arr, fn(elem: any) -> any {
        return elem[prop_name]
    })
}

// Group by index (for lists of lists)
pub fn by_index(arr: list, idx: int) -> dict {
    return create(arr, fn(elem: list) -> any {
        return elem[idx]
    })
}

// Group and transform
pub fn map(arr: list, key_fn: function, value_fn: function) -> dict {
    let result = {}
    
    for elem in arr {
        let key = key_fn(elem)
        if !result.has(key) {
            result[key] = []
        }
        result[key].append(value_fn(elem))
    }
    
    return result
}

// Group and reduce
pub fn reduce(arr: list, key_fn: function, reduce_fn: function, initial: any) -> dict {
    let groups = create(arr, key_fn)
    let result = {}
    
    for key in groups.keys() {
        let acc = initial
        for elem in groups[key] {
            acc = reduce_fn(acc, elem)
        }
        result[key] = acc
    }
    
    return result
}

// Count by key
pub fn count(arr: list, key_fn: function) -> dict {
    let result = {}
    
    for elem in arr {
        let key = key_fn(elem)
        if !result.has(key) {
            result[key] = 0
        }
        result[key] = result[key] + 1
    }
    
    return result
}

// Get group keys
pub fn keys(groups: dict) -> list {
    return groups.keys().to_list()
}

// Get group values
pub fn values(groups: dict) -> list {
    return groups.values().to_list()
}

// Get group size
pub fn size(groups: dict, key: any) -> int {
    if groups.has(key) {
        return groups[key].length()
    }
    return 0
}

// Flatten groups back to list
pub fn flatten(groups: dict) -> list {
    let result = []
    for key in groups.keys() {
        for elem in groups[key] {
            result.append(elem)
        }
    }
    return result
}

// Test function
pub fn test() -> int {
    let people = [
        {"name": "Alice", "age": 30},
        {"name": "Bob", "age": 25},
        {"name": "Charlie", "age": 30},
        {"name": "Diana", "age": 25}
    ]
    
    // Test groupby
    let by_age = create(people, fn(p: dict) -> int { return p["age"] })
    assert(by_age[30].length() == 2, "groupby.create failed")
    assert(by_age[25].length() == 2, "groupby.create failed")
    
    // Test count
    let counts = count(people, fn(p: dict) -> int { return p["age"] })
    assert(counts[30] == 2, "groupby.count failed")
    assert(counts[25] == 2, "groupby.count failed")
    
    // Test by_prop
    let grouped = by_prop(people, "age")
    assert(grouped[30].length() == 2, "groupby.by_prop failed")
    
    print("[OK] groupby.nc tests passed")
    return 8
}
