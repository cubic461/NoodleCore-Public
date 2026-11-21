// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// accumulate.nc - Accumulation utilities for NoodleCore
// Ported from accumulate.py 2026-03-11

// Accumulate values with a function
pub fn reduce(fn: function, arr: list, initial: any = none) -> any {
    let result = initial
    let start = 0
    
    if result == none {
        if arr.length() == 0 {
            return none
        }
        result = arr[0]
        start = 1
    }
    
    for i in range(start, arr.length()) {
        result = fn(result, arr[i])
    }
    
    return result
}

// Sum all elements
pub fn sum(arr: list) -> any {
    return reduce(fn(a: any, b: any) -> any { return a + b }, arr, 0)
}

// Product of all elements
pub fn product(arr: list) -> any {
    return reduce(fn(a: any, b: any) -> any { return a * b }, arr, 1)
}

// Count elements matching predicate
pub fn count(arr: list, predicate: function) -> int {
    let c = 0
    for elem in arr {
        if predicate(elem) {
            c = c + 1
        }
    }
    return c
}

// Running accumulation
pub fn scan(fn: function, arr: list, initial: any = none) -> list {
    let result = []
    let acc = initial
    
    if acc == none {
        if arr.length() == 0 {
            return result
        }
        acc = arr[0]
        result.append(acc)
        
        for i in range(1, arr.length()) {
            acc = fn(acc, arr[i])
            result.append(acc)
        }
    } else {
        for elem in arr {
            acc = fn(acc, elem)
            result.append(acc)
        }
    }
    
    return result
}

// Cumulative sums
pub fn cumsum(arr: list) -> list {
    return scan(fn(a: any, b: any) -> any { return a + b }, arr)
}

// Cumulative products
pub fn cumprod(arr: list) -> list {
    return scan(fn(a: any, b: any) -> any { return a * b }, arr)
}

// Test function
pub fn test() -> int {
    // Test reduce
    let nums = [1, 2, 3, 4, 5]
    let sum_result = reduce(fn(a: int, b: int) -> int { return a + b }, nums, 0)
    assert(sum_result == 15, "accumulate.reduce failed")
    
    // Test sum
    let sum2 = sum(nums)
    assert(sum2 == 15, "accumulate.sum failed")
    
    // Test product
    let prod = product([1, 2, 3, 4])
    assert(prod == 24, "accumulate.product failed")
    
    // Test count
    let even_count = count(nums, fn(x: int) -> bool { return x % 2 == 0 })
    assert(even_count == 2, "accumulate.count failed")
    
    // Test scan
    let running = scan(fn(a: int, b: int) -> int { return a + b }, [1, 2, 3, 4], 0)
    assert(running == [1, 3, 6, 10], "accumulate.scan failed")
    
    // Test cumsum
    let cum = cumsum([1, 2, 3])
    assert(cum == [1, 3, 6], "accumulate.cumsum failed")
    
    print("[OK] accumulate.nc tests passed")
    return 6
}
