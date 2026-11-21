// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// constant.nc - Constant wrapper for NoodleCore
// Ported from constant.py 2026-03-11

// Constant type - immutable value
type Constant = struct {
    value: any
}

// Create a constant
pub fn new(value: any) -> Constant {
    return Constant { value: value }
}

// Get the value
pub fn get(c: Constant) -> any {
    return c.value
}

// Map over constant (returns new constant)
pub fn map(c: Constant, fn: function) -> Constant {
    return new(func(c.value))
}

// Apply function to constant
pub fn apply(c: Constant, fn: function) -> any {
    return func(c.value)
}

// Check if value is constant
pub fn is_constant(value: any) -> bool {
    return is_struct(value, "Constant")
}

// Create multiple constants
pub fn of(values: list) -> list {
    let result = []
    for v in values {
        result.append(new(v))
    }
    return result
}

// Test function
pub fn test() -> int {
    let c = new(42)
    assert(get(c) == 42, "constant.new/get failed")
    
    let doubled = map(c, func(x: int) -> int { return x * 2 })
    assert(get(doubled) == 84, "constant.map failed")
    
    print("[OK] constant.nc tests passed")
    return 8
}