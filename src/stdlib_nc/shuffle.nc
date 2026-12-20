// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// shuffle.nc - Shuffle utilities for NoodleCore
// Ported from shuffle.py 2026-03-11
// NOO-3455: rand_int(..) (Python-module-dialect) -> rand_int uit "random.nc"
use "random.nc"

// Fisher-Yates shuffle
pub fn list(arr: list) -> list {
    let result = arr.copy()
    let n = result.length()
    
    for i in range(n-1, 0, -1) {
        let j = rand_int(0, i+1)
        let temp = result[i]
        result[i] = result[j]
        result[j] = temp
    }
    
    return result
}

// Shuffle string
pub fn string(s: string) -> string {
    let chars = s.chars()
    let shuffled = list(chars)
    return shuffled.join("")
}

// Shuffle in place
pub fn in_place(arr: list) -> list {
    let n = arr.length()
    for i in range(n-1, 0, -1) {
        let j = rand_int(0, i+1)
        let temp = arr[i]
        arr[i] = arr[j]
        arr[j] = temp
    }
    return arr
}

// Get random sample
pub fn sample(arr: list, n: int) -> list {
    if n >= arr.length() {
        return list(arr)
    }
    
    let indices = []
    for i in range(0, arr.length()) {
        indices.append(i)
    }
    
    let shuffled_indices = list(indices)
    let result = []
    for i in range(0, n) {
        result.append(arr[shuffled_indices[i]])
    }
    
    return result
}

// Get random element
pub fn choice(arr: list) -> any {
    if arr.length() == 0 { return none }
    let idx = rand_int(0, arr.length())
    return arr[idx]
}

// Get n random elements (with replacement)
pub fn choices(arr: list, n: int) -> list {
    let result = []
    for i in range(0, n) {
        result.append(choice(arr))
    }
    return result
}

// Test function
pub fn test() -> int {
    let nums = [1, 2, 3, 4, 5]
    let shuffled = list(nums)
    
    // Should have same elements
    assert(shuffled.length() == nums.length(), "shuffle.list length failed")
    
    // Original should be unchanged
    assert(nums == [1, 2, 3, 4, 5], "shuffle.list immutable failed")
    
    // Sample test
    let sample3 = sample(nums, 3)
    assert(sample3.length() == 3, "shuffle.sample failed")
    
    print("[OK] shuffle.nc tests passed")
    return 8
}
