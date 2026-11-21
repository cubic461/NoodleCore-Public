// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// iterate.nc - Iteration utilities for NoodleCore
// Ported from iterate.py 2026-03-11

// Iterate n times with function
pub fn n_times(initial: any, fn: function, count: int) -> list {
    let result = [initial]
    let current = initial
    
    for i in range(0, count) {
        current = fn(current)
        result.append(current)
    }
    
    return result
}

// Iterate until predicate is false
pub fn until(initial: any, fn: function, predicate: function) -> list {
    let result = [initial]
    let current = initial
    
    while predicate(current) {
        current = fn(current)
        result.append(current)
    }
    
    return result
}

// Iterate while predicate is true
pub fn while_true(initial: any, fn: function, predicate: function) -> list {
    let result = []
    let current = initial
    
    while predicate(current) {
        result.append(current)
        current = fn(current)
    }
    
    return result
}

// Iterate and take first n
pub fn take(initial: any, fn: function, n: int) -> list {
    let result = [initial]
    let current = initial
    
    for i in range(0, n-1) {
        current = fn(current)
        result.append(current)
    }
    
    return result
}

// Unfold - opposite of reduce
pub fn unfold(initial: any, fn: function, predicate: function) -> list {
    let result = []
    let current = initial
    
    while predicate(current) {
        let next = fn(current)
        if next == none { break }
        result.append(next[0])
        current = next[1]
    }
    
    return result
}

// Iterate with index
pub fn with_index(initial: any, fn: function, count: int) -> list {
    let result = []
    let current = initial
    
    for i in range(0, count) {
        result.append([i, current])
        current = fn(current)
    }
    
    return result
}

// Cycle through values
pub fn cycle(values: list, count: int) -> list {
    if values.length() == 0 { return [] }
    
    let result = []
    for i in range(0, count) {
        result.append(values[i % values.length()])
    }
    
    return result
}

// Repeat value
pub fn repeat(value: any, count: int) -> list {
    let result = []
    for i in range(0, count) {
        result.append(value)
    }
    return result
}

// Test function
pub fn test() -> int {
    // Test n_times
    let doubled = n_times(1, fn(x: int) -> int { return x * 2 }, 5)
    assert(doubled == [1, 2, 4, 8, 16, 32], "iterate.n_times failed")
    
    // Test take
    let squares = take(2, fn(x: int) -> int { return x * 2 }, 4)
    assert(squares == [2, 4, 8, 16], "iterate.take failed")
    
    // Test cycle
    let cycled = cycle([1, 2, 3], 7)
    assert(cycled == [1, 2, 3, 1, 2, 3, 1], "iterate.cycle failed")
    
    // Test repeat
    let repeated = repeat(5, 3)
    assert(repeated == [5, 5, 5], "iterate.repeat failed")
    
    print("[OK] iterate.nc tests passed")
    return 8
}
