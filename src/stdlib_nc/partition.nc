// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// partition.nc - Partition utilities for NoodleCore
// Ported from partition.py 2026-03-11

// Partition by predicate
pub fn by(arr: list, predicate: function) -> list {
    let pass = []
    let fail = []
    
    for elem in arr {
        if predicate(elem) {
            pass.append(elem)
        } else {
            fail.append(elem)
        }
    }
    
    return [pass, fail]
}

// Partition at index
pub fn at(arr: list, idx: int) -> list {
    return [arr[:idx], arr[idx:]]
}

// Partition by sign
pub fn by_sign(arr: list) -> list {
    return by(arr, fn(x: any) -> bool {
        if is_number(x) { return x >= 0 }
        return false
    })
}

// Partition by type
pub fn by_type(arr: list) -> dict {
    let result = {}
    
    for elem in arr {
        let type_name = "unknown"
        if is_int(elem) { type_name = "int" }
        else if is_float(elem) { type_name = "float" }
        else if is_string(elem) { type_name = "str" }
        else if is_bool(elem) { type_name = "bool" }
        else if is_list(elem) { type_name = "list" }
        else if is_dict(elem) { type_name = "dict" }
        
        if !result.has(type_name) {
            result[type_name] = []
        }
        result[type_name].append(elem)
    }
    
    return result
}

// Partition into n groups
pub fn into_n(arr: list, n: int) -> list {
    let result = []
    let size = (arr.length() + n - 1) / n
    
    for i in range(0, n) {
        let start = i * size
        let end = min(start + size, arr.length())
        result.append(arr[start:end])
    }
    
    return result
}

// Partition by chunks of size n
pub fn chunks(arr: list, size: int) -> list {
    if size <= 0 { return [] }
    
    let result = []
    for i in range(0, arr.length(), size) {
        result.append(arr[i:min(i+size, arr.length())])
    }
    
    return result
}

// Partition by key function
pub fn by_key(arr: list, key_fn: function) -> dict {
    let result = {}
    
    for elem in arr {
        let key = str(key_fn(elem))
        if !result.has(key) {
            result[key] = []
        }
        result[key].append(elem)
    }
    
    return result
}

// Span - partition while predicate is true
pub fn span(arr: list, predicate: function) -> list {
    let pass = []
    let i = 0
    
    while i < arr.length() && predicate(arr[i]) {
        pass.append(arr[i])
        i = i + 1
    }
    
    return [pass, arr[i:]]
}

// Break - partition until predicate is true
pub fn break_at(arr: list, predicate: function) -> list {
    let before = []
    let i = 0
    
    while i < arr.length() && !predicate(arr[i]) {
        before.append(arr[i])
        i = i + 1
    }
    
    return [before, arr[i:]]
}

// Test function
pub fn test() -> int {
    let nums = [1, 2, 3, 4, 5, 6, 7, 8, 9]
    
    let parts = by(nums, fn(x: int) -> bool { return x % 2 == 0 })
    assert(parts[0] == [2, 4, 6, 8], "partition.by even failed")
    assert(parts[1] == [1, 3, 5, 7, 9], "partition.by odd failed")
    
    let chunks = into_n(nums, 3)
    assert(chunks.length() == 3, "partition.into_n failed")
    
    let c = chunks(nums, 3)
    assert(c.length() == 3, "partition.chunks failed")
    
    let sp = span([1, 2, 3, 10, 4], fn(x: int) -> bool { return x < 10 })
    assert(sp[0] == [1, 2, 3], "partition.span failed")
    
    print("[OK] partition.nc tests passed")
    return 8
}
