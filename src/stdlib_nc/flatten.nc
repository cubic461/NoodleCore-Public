// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// flatten.nc - Flatten utilities for NoodleCore
// Ported from flatten.py 2026-03-11

// Flatten one level
pub fn one(arr: list) -> list {
    let result = []
    for elem in arr {
        if is_list(elem) {
            for sub in elem {
                result.append(sub)
            }
        } else {
            result.append(elem)
        }
    }
    return result
}

// Flatten all levels
// NOO-3455: was een geneste fn met capture van `result` (NOO-645: fn-in-fn).
// Top-level helper; `result` is een lijst-handle, append muteert dezelfde lijst.
fn _flatten_deep_into(result: list, item: any) {
    if is_list(item) {
        for sub in item {
            _flatten_deep_into(result, sub)
        }
    } else {
        result.append(item)
    }
}

pub fn deep(arr: list) -> list {
    let result = []
    
    _flatten_deep_into(result, arr)
    return result
}

// Flatten to depth n
pub fn to_depth(arr: list, depth: int) -> list {
    if depth <= 0 { return arr.copy() }
    
    let result = []
    for elem in arr {
        if is_list(elem) && depth > 0 {
            let flattened = to_depth(elem, depth - 1)
            for sub in flattened {
                result.append(sub)
            }
        } else {
            result.append(elem)
        }
    }
    return result
}

// Flatten dict values
pub fn dict_values(d: dict) -> list {
    let result = []
    for key in d.keys() {
        result.append(d[key])
    }
    return result
}

// Flatten dict to pairs
pub fn dict_pairs(d: dict) -> list {
    let result = []
    for key in d.keys() {
        result.append([key, d[key]])
    }
    return result
}

// Flatten with separator
pub fn with_sep(arr: list, sep: any) -> list {
    let result = []
    let first = true
    for elem in arr {
        if is_list(elem) {
            for sub in elem {
                if !first { result.append(sep) }
                result.append(sub)
                first = false
            }
        } else {
            if !first { result.append(sep) }
            result.append(elem)
            first = false
        }
    }
    return result
}

// Test function
pub fn test() -> int {
    let nested = [[1, 2], [3, [4, 5]], 6]
    
    let flat1 = one(nested)
    assert(flat1.length() == 5, "flatten.one failed")
    
    let flat_deep = deep(nested)
    assert(flat_deep == [1, 2, 3, 4, 5, 6], "flatten.deep failed")
    
    let flat2 = to_depth([1, [2, [3, [4]]]], 2)
    assert(flat2 == [1, 2, 3, [4]], "flatten.to_depth failed")
    
    let d = {"a": 1, "b": 2}
    let vals = dict_values(d)
    assert(vals.length() == 2, "flatten.dict_values failed")
    
    print("[OK] flatten.nc tests passed")
    return 8
}
