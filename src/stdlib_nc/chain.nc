// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// chain.nc - Chain iterator utilities for NoodleCore
// Ported from chain.py 2026-03-11

// Chain multiple iterables together
pub fn create(arrays: list) -> iterator {
    // Returns iterator that yields elements from all arrays in sequence
    let result = []
    for arr in arrays {
        for elem in arr {
            result.append(elem)
        }
    }
    return result.iter()
}

// Chain from an iterable of iterables
pub fn from_iterable(it: iterator) -> iterator {
    let result = []
    for sub in it {
        for elem in sub {
            result.append(elem)
        }
    }
    return result.iter()
}

// Flatten one level of nesting
pub fn flat(arr: list) -> list {
    let result = []
    for sub in arr {
        for elem in sub {
            result.append(elem)
        }
    }
    return result
}

// Recursively flatten all levels of nesting
// NOO-3455: was een geneste fn met capture van `result` en `depth` (NOO-645:
// fn-in-fn; de capture gaf strict-fout). Top-level helper met alle bindings als
// parameter; `result` is een lijst-handle, append muteert dezelfde lijst.
fn _chain_deepflat_into(result: list, obj: any, current_depth: int, depth: int) {
    if depth >= 0 && current_depth > depth {
        result.append(obj)
        return
    }
    
    if is_string(obj) {
        result.append(obj)
        return
    }
    
    if is_list(obj) || is_tuple(obj) {
        for item in obj {
            _chain_deepflat_into(result, item, current_depth + 1, depth)
        }
    } else {
        result.append(obj)
    }
}

pub fn deepflat(arr: list, depth: int = -1) -> list {
    let result = []
    
    _chain_deepflat_into(result, arr, 0, depth)
    return result
}

// Test function
pub fn test() -> int {
    // Test create
    let chained = create([[1, 2], [3, 4]])
    let list1 = chained.to_list()
    assert(list1 == [1, 2, 3, 4], "chain.create failed")
    
    // Test from_iterable
    let nested = [[1, 2], [3, 4], [5, 6]]
    let flat_iter = from_iterable(nested)
    let list2 = flat_iter.to_list()
    assert(list2 == [1, 2, 3, 4, 5, 6], "chain.from_iterable failed")
    
    // Test flat
    let flat_list = flat([[1, 2], [3, 4]])
    assert(flat_list == [1, 2, 3, 4], "chain.flat failed")
    
    // Test deepflat
    let deep = deepflat([1, [2, [3, [4, 5]]]])
    assert(deep == [1, 2, 3, 4, 5], "chain.deepflat failed")
    
    // Test deepflat with depth limit
    let limited = deepflat([1, [2, [3, [4]]]], depth=1)
    assert(limited == [1, 2, [3, [4]]], "chain.deepflat depth limit failed")
    
    print("[OK] chain.nc tests passed")
    return 5
}
