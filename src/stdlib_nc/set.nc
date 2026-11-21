// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// set.nc - Set operations for NoodleCore
// Ported from set.py 2026-03-11

// Set type (backed by dict for O(1) lookup)
type Set = struct {
    items: dict
}

// Create empty set
pub fn new() -> Set {
    return Set { items: {} }
}

// Create set from list
pub fn from_list(items: list) -> Set {
    let s = new()
    for item in items {
        s.items[str(item)] = item
    }
    return s
}

// Create set from values
pub fn of(values: list) -> Set {
    return from_list(values)
}

// Add item to set
pub fn add(s: Set, item: any) -> Set {
    let key = str(item)
    s.items[key] = item
    return s
}

// Remove item from set
pub fn remove(s: Set, item: any) -> Set {
    let key = str(item)
    s.items.delete(key)
    return s
}

// Check if item in set
pub fn has(s: Set, item: any) -> bool {
    return s.items.has(str(item))
}

// Get set size
pub fn size(s: Set) -> int {
    return s.items.length()
}

// Check if set is empty
pub fn is_empty(s: Set) -> bool {
    return s.items.length() == 0
}

// Convert to list
pub fn to_list(s: Set) -> list {
    return s.items.values().to_list()
}

// Union of two sets
pub fn union(a: Set, b: Set) -> Set {
    let result = new()
    for key in a.items.keys() {
        result.items[key] = a.items[key]
    }
    for key in b.items.keys() {
        result.items[key] = b.items[key]
    }
    return result
}

// Intersection of two sets
pub fn intersection(a: Set, b: Set) -> Set {
    let result = new()
    for key in a.items.keys() {
        if b.items.has(key) {
            result.items[key] = a.items[key]
        }
    }
    return result
}

// Difference (a - b)
pub fn difference(a: Set, b: Set) -> Set {
    let result = new()
    for key in a.items.keys() {
        if !b.items.has(key) {
            result.items[key] = a.items[key]
        }
    }
    return result
}

// Symmetric difference
pub fn symmetric_difference(a: Set, b: Set) -> Set {
    return union(difference(a, b), difference(b, a))
}

// Check if a is subset of b
pub fn is_subset(a: Set, b: Set) -> bool {
    for key in a.items.keys() {
        if !b.items.has(key) {
            return false
        }
    }
    return true
}

// Check if a is superset of b
pub fn is_superset(a: Set, b: Set) -> bool {
    return is_subset(b, a)
}

// Check if sets are disjoint
pub fn is_disjoint(a: Set, b: Set) -> bool {
    for key in a.items.keys() {
        if b.items.has(key) {
            return false
        }
    }
    return true
}

// Check equality
pub fn eq(a: Set, b: Set) -> bool {
    if a.items.length() != b.items.length() {
        return false
    }
    return is_subset(a, b)
}

// Filter set
pub fn filter(s: Set, predicate: function) -> Set {
    let result = new()
    for key in s.items.keys() {
        if predicate(s.items[key]) {
            result.items[key] = s.items[key]
        }
    }
    return result
}

// Map over set
pub fn map(s: Set, callback_fn: function) -> Set {
    let result = new()
    for key in s.items.keys() {
        let new_item = callback_fn(s.items[key], 0)
        result.items[str(new_item)] = new_item
    }
    return result
}

// Reduce set
pub fn reduce(s: Set, callback_fn: function, initial: any) -> any {
    let acc = initial
    for key in s.items.keys() {
        acc = callback_fn(acc, s.items[key])
    }
    return acc
}

// For each
pub fn foreach(s: Set, callback_fn: function) -> int {
    for key in s.items.keys() {
        callback_fn(s.items[key], 0)
    }
    return s.items.length()
}

// Clear set
pub fn clear(s: Set) -> Set {
    s.items = {}
    return s
}

// Copy set
pub fn copy(s: Set) -> Set {
    let result = new()
    for key in s.items.keys() {
        result.items[key] = s.items[key]
    }
    return result
}

// Test function
pub fn test() -> int {
    // Test creation
    let s = from_list([1, 2, 3, 2, 1])
    assert(size(s) == 3, "set.from_list failed")
    
    // Test add/remove
    add(s, 4)
    assert(size(s) == 4, "set.add failed")
    assert(has(s, 4), "set.has failed")
    
    remove(s, 2)
    assert(!has(s, 2), "set.remove failed")
    
    // Test union/intersection
    let a = from_list([1, 2, 3])
    let b = from_list([2, 3, 4])
    
    let u = union(a, b)
    assert(size(u) == 4, "set.union failed")
    
    let i = intersection(a, b)
    assert(size(i) == 2, "set.intersection failed")
    
    let d = difference(a, b)
    assert(size(d) == 1 && has(d, 1), "set.difference failed")
    
    // Test subset
    let c = from_list([1, 2])
    assert(is_subset(c, a), "set.is_subset failed")
    assert(!is_subset(a, c), "set.is_subset negative failed")
    
    print("[OK] set.nc tests passed")
    return 8
}