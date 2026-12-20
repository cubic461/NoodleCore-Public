// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// unique.nc - Unique utilities for NoodleCore
// Ported from unique.py 2026-03-11
// NOO-3455: quick(..) -> quick uit "sort.nc"
use "sort.nc"

// Get unique elements (preserve order)
pub fn list(arr: list) -> list {
    let seen = {}
    let result = []
    
    for elem in arr {
        let key = str(elem)
        if !seen.has(key) {
            seen[key] = true
            result.append(elem)
        }
    }
    
    return result
}

// Get unique elements (sorted)
pub fn sorted(arr: list) -> list {
    return quick(list(arr))
}

// Count occurrences
pub fn count(arr: list) -> dict {
    let result = {}
    
    for elem in arr {
        let key = str(elem)
        if !result.has(key) {
            result[key] = 0
        }
        result[key] = result[key] + 1
    }
    
    return result
}

// Get duplicates
pub fn duplicates(arr: list) -> list {
    let seen = {}
    let dups = []
    let added = {}
    
    for elem in arr {
        let key = str(elem)
        if seen.has(key) && !added.has(key) {
            dups.append(elem)
            added[key] = true
        }
        seen[key] = true
    }
    
    return dups
}

// Remove all instances of value
pub fn remove(arr: list, value: any) -> list {
    let result = []
    for elem in arr {
        if elem != value {
            result.append(elem)
        }
    }
    return result
}

// Check if all elements are unique
pub fn is_unique(arr: list) -> bool {
    return list(arr).length() == arr.length()
}

// Unique by key function
pub fn by(arr: list, key_fn: function) -> list {
    let seen = {}
    let result = []
    
    for elem in arr {
        let key = str(key_fn(elem))
        if !seen.has(key) {
            seen[key] = true
            result.append(elem)
        }
    }
    
    return result
}

// Union of lists (unique elements from both)
pub fn union(a: list, b: list) -> list {
    return list(a + b)
}

// Intersection of lists
pub fn intersection(a: list, b: list) -> list {
    let b_set = {}
    for elem in b {
        b_set[str(elem)] = true
    }
    
    let result = []
    let seen = {}
    for elem in a {
        let key = str(elem)
        if b_set.has(key) && !seen.has(key) {
            seen[key] = true
            result.append(elem)
        }
    }
    
    return result
}

// Difference (in a but not in b)
pub fn difference(a: list, b: list) -> list {
    let b_set = {}
    for elem in b {
        b_set[str(elem)] = true
    }
    
    let result = []
    let seen = {}
    for elem in a {
        let key = str(elem)
        if !b_set.has(key) && !seen.has(key) {
            seen[key] = true
            result.append(elem)
        }
    }
    
    return result
}

// Test function
pub fn test() -> int {
    let arr = [1, 2, 2, 3, 3, 3, 4]
    
    assert(list(arr) == [1, 2, 3, 4], "unique.list failed")
    assert(is_unique([1, 2, 3]), "unique.is_unique failed")
    assert(!is_unique([1, 2, 1]), "unique.is_unique negative failed")
    
    let c = count(arr)
    assert(c["3"] == 3, "unique.count failed")
    
    let dups = duplicates([1, 2, 2, 3, 3])
    assert(dups == [2, 3], "unique.duplicates failed")
    
    let u = union([1, 2], [2, 3])
    assert(u.length() == 3, "unique.union failed")
    
    let i = intersection([1, 2, 3], [2, 3, 4])
    assert(i == [2, 3], "unique.intersection failed")
    
    print("[OK] unique.nc tests passed")
    return 8
}
