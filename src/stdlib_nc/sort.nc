// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// sort.nc - Sort utilities for NoodleCore
// Ported from sort.py 2026-03-11

// Quick sort
pub fn quick(arr: list, compare: function = default_compare) -> list {
    if arr.length() <= 1 { return arr.copy() }
    
    let pivot = arr[arr.length() / 2]
    let less = []
    let equal = []
    let greater = []
    
    for elem in arr {
        let cmp = compare(elem, pivot)
        if cmp < 0 { less.append(elem) }
        else if cmp > 0 { greater.append(elem) }
        else { equal.append(elem) }
    }
    
    return quick(less, compare) + equal + quick(greater, compare)
}

// Merge sort
pub fn merge(arr: list, compare: function = default_compare) -> list {
    if arr.length() <= 1 { return arr.copy() }
    
    let mid = arr.length() / 2
    let left = merge(arr[:mid], compare)
    let right = merge(arr[mid:], compare)
    
    return merge_arrays(left, right, compare)
}

fn merge_arrays(left: list, right: list, compare: function) -> list {
    let result = []
    let i = 0
    let j = 0
    
    while i < left.length() && j < right.length() {
        if compare(left[i], right[j]) <= 0 {
            result.append(left[i])
            i = i + 1
        } else {
            result.append(right[j])
            j = j + 1
        }
    }
    
    return result + left[i:] + right[j:]
}

// Default comparison
fn default_compare(a: any, b: any) -> int {
    if a < b { return -1 }
    if a > b { return 1 }
    return 0
}

// Sort by key function
pub fn by(arr: list, key_fn: function) -> list {
    return quick(arr, fn(a: any, b: any) -> int {
        return default_compare(key_fn(a), key_fn(b))
    })
}

// Sort descending
pub fn descending(arr: list) -> list {
    return quick(arr, fn(a: any, b: any) -> int {
        return -default_compare(a, b)
    })
}

// Sort by property
pub fn by_prop(arr: list, prop: string) -> list {
    return by(arr, fn(x: any) -> any { return x[prop] })
}

// Stable sort (merge sort)
pub fn stable(arr: list, compare: function = default_compare) -> list {
    return merge(arr, compare)
}

// Test function
pub fn test() -> int {
    let nums = [3, 1, 4, 1, 5, 9, 2, 6]
    
    let sorted = quick(nums)
    assert(sorted == [1, 1, 2, 3, 4, 5, 6, 9], "sort.quick failed")
    
    let desc = descending(nums)
    assert(desc[0] == 9, "sort.descending failed")
    
    let people = [{"name": "Bob"}, {"name": "Alice"}]
    let by_name = by_prop(people, "name")
    assert(by_name[0]["name"] == "Alice", "sort.by_prop failed")
    
    print("[OK] sort.nc tests passed")
    return 8
}
