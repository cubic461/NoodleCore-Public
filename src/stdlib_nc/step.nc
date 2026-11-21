// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// step.nc - Step utilities for NoodleCore
// Ported from step.py 2026-03-11

// Range with step
pub fn range(start: int, end: int, step: int = 1) -> list {
    let result = []
    if step > 0 {
        let i = start
        while i < end {
            result.append(i)
            i = i + step
        }
    } else if step < 0 {
        let i = start
        while i > end {
            result.append(i)
            i = i + step
        }
    }
    return result
}

// Iterate n times
pub fn times(n: int) -> list {
    return range(0, n)
}

// Take every nth element
pub fn every(arr: list, n: int, offset: int = 0) -> list {
    let result = []
    let i = offset
    while i < arr.length() {
        result.append(arr[i])
        i = i + n
    }
    return result
}

// Step with transformation
pub fn map_step(arr: list, step: int, fn: function) -> list {
    let result = []
    let i = 0
    while i < arr.length() {
        result.append(fn(arr[i], i))
        i = i + step
    }
    return result
}

// Generate sequence
pub fn generate(start: int, fn: function, count: int) -> list {
    let result = []
    let current = start
    for i in range(0, count) {
        result.append(current)
        current = fn(current)
    }
    return result
}

// Test function
pub fn test() -> int {
    let r = range(0, 10, 2)
    assert(r == [0, 2, 4, 6, 8], "step.range failed")
    
    let t = times(5)
    assert(t == [0, 1, 2, 3, 4], "step.times failed")
    
    let arr = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    let ev = every(arr, 3)
    assert(ev == [0, 3, 6, 9], "step.every failed")
    
    let gen = generate(1, fn(x: int) -> int { return x * 2 }, 5)
    assert(gen == [1, 2, 4, 8, 16], "step.generate failed")
    
    print("[OK] step.nc tests passed")
    return 8
}
