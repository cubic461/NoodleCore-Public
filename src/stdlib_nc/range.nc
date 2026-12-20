// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// range.nc - Range utilities for NoodleCore
// Ported from range.py 2026-03-11

// Create range from start to end (exclusive end)
pub fn create(start: int, end: int, step: int = 1) -> list {
    if step <= 0 { return [] }
    if step > 0 && start >= end { return [] }
    if step < 0 && start <= end { return [] }
    
    let result = []
    let i = start
    if step > 0 {
        while i < end {
            result.append(i)
            i = i + step
        }
    } else {
        while i > end {
            result.append(i)
            i = i + step
        }
    }
    return result
}

// Range from 0 to n
pub fn to(n: int) -> list {
    return create(0, n, 1)
}

// Range inclusive (includes end)
pub fn inclusive(start: int, end: int, step: int = 1) -> list {
    if step <= 0 { return [] }
    
    let result = []
    let i = start
    if step > 0 {
        while i <= end {
            result.append(i)
                i = i + step
        }
    } else {
        while i >= end {
            result.append(i)
            i = i + step
        }
    }
    return result
}

// Range of characters in string
pub fn chars(s: string) -> list {
    let result = []
    for i in range(0, s.length()) {
        result.append(s[i])
    }
    return result
}

// Check if value in range
pub fn contains(start: int, end: int, value: int) -> bool {
    if start < end {
        return value >= start && value < end
    } else {
        return value >= end && value < start
    }
}

// Check if value in range (inclusive)
pub fn contains_inclusive(start: int, end: int, value: int) -> bool {
    return value >= min(start, end) && value <= max(start, end)
}

// Clamp value to range
pub fn clamp(start: int, end: int, value: int) -> int {
    if start > end {
        let temp = start
        start = end
        end = temp
    }
    if value < start { return start }
    if value > end { return end }
    return value
}

// Range length
pub fn length(start: int, end: int, step: int = 1) -> int {
    if step == 0 { return 0 }
    return nc_math_abs((end - start) / step)
}

// Reverse range
pub fn reverse(start: int, end: int, step: int = 1) -> list {
    return create(end, start, -step)
}

// Test function
pub fn test() -> int {
    let r = create(0, 5)
    assert(r == [0, 1, 2, 3, 4], "range.create failed")
    
    let r2 = create(0, 10, 2)
    assert(r2 == [0, 2, 4, 6, 8], "range.step failed")
    
    let inc = inclusive(1, 5)
    assert(inc == [1, 2, 3, 4, 5], "range.inclusive failed")
    
    assert(contains(0, 10, 5), "range.contains failed")
    assert(!contains(0, 10, 15), "range.contains negative failed")
    
    assert(clamp(0, 10, -5) == 0, "range.clamp min failed")
    assert(clamp(0, 10, 15) == 9, "range.clamp max failed")
    
    print("[OK] range.nc tests passed")
    return 8
}
