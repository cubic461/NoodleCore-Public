// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// fill.nc - Fill utilities for NoodleCore
// Ported from fill.py 2026-03-11

// Fill list with value
pub fn list(length: int, value: any) -> list {
    let result = []
    for i in range(0, length) {
        result.append(value)
    }
    return result
}

// Fill with zeros
pub fn zeros(length: int) -> list {
    return list(length, 0)
}

// Fill with ones
pub fn ones(length: int) -> list {
    return list(length, 1)
}

// Fill with default value
pub fn default(length: int) -> list {
    return list(length, 0)
}

// Fill with increasing values
pub fn increasing(length: int, start: int = 0) -> list {
    let result = []
    for i in range(0, length) {
        result.append(start + i)
    }
    return result
}

// Fill with decreasing values
pub fn decreasing(length: int, start: int = 0) -> list {
    let result = []
    for i in range(0, length) {
        result.append(start - i)
    }
    return result
}

// Fill with random values
pub fn random(length: int, min_val: float = 0, max_val: float = 1) -> list {
    let result = []
    for i in range(0, length) {
        result.append(min_val + (max_val - min_val) * rand())
    }
    return result
}

// Fill 2D array
pub fn matrix(rows: int, cols: int, value: any) -> list {
    let result = []
    for i in range(0, rows) {
        let row = []
        for j in range(0, cols) {
            row.append(value)
        }
        result.append(row)
    }
    return result
}

// Fill string with character
pub fn string(length: int, char: string) -> string {
    let result = ""
    for i in range(0, length) {
        result = result + char
    }
    return result
}

// Test function
pub fn test() -> int {
    let arr = list(5, 42)
    assert(arr == [42, 42, 42, 42, 42], "fill.list failed")
    
    let z = zeros(3)
    assert(z == [0, 0, 0], "fill.zeros failed")
    
    let inc = increasing(5, 10)
    assert(inc == [10, 11, 12, 13, 14], "fill.increasing failed")
    
    let m = matrix(2, 3, 0)
    assert(m.length() == 2 && m[0].length() == 3, "fill.matrix failed")
    
    print("[OK] fill.nc tests passed")
    return 8
}
