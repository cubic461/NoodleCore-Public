// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// box.nc - Box type for NoodleCore
// Ported from box.py 2026-03-11

// Box type - wraps a mutable value
type Box = struct {
    value: any
}

// Create a new Box
pub fn new(value: any) -> Box {
    return Box {
        value: value
    }
}

// Get the boxed value
pub fn get(b: Box) -> any {
    return b.value
}

// Set the boxed value
pub fn set(b: Box, value: any) -> any {
    b.value = value
    return value
}

// Update the boxed value with a function
pub fn update(b: Box, fn: function) -> any {
    b.value = func(b.value)
    return b.value
}

// Swap the boxed value
pub fn swap(b: Box, new_value: any) -> any {
    let old = b.value
    b.value = new_value
    return old
}

// Check if Box is empty (contains none)
pub fn is_empty(b: Box) -> bool {
    return b.value == none
}

// Map over the boxed value
pub fn map(b: Box, fn: function) -> Box {
    return new(func(b.value))
}

// FlatMap over the boxed value
pub fn flatmap(b: Box, fn: function) -> any {
    let result = func(b.value)
    if is_struct(result, "Box") {
        return result
    }
    return new(result)
}

// Clone the box
pub fn clone(b: Box) -> Box {
    return new(b.value)
}

// Box methods as functions for chaining
pub fn box(value: any) -> Box {
    return new(value)
}

// Test function
pub fn test() -> int {
    // Test new and get
    let b = new(42)
    assert(get(b) == 42, "box.get failed")
    
    // Test set
    set(b, 100)
    assert(get(b) == 100, "box.set failed")
    
    // Test update
    let doubled = update(b, func(x: int) -> int { return x * 2 })
    assert(doubled == 200, "box.update failed")
    
    // Test swap
    let old = swap(b, 50)
    assert(old == 200, "box.swap old failed")
    assert(get(b) == 50, "box.swap new failed")
    
    // Test is_empty
    let empty = new(none)
    assert(is_empty(empty), "box.is_empty failed")
    assert(!is_empty(b), "box.is_empty non-empty failed")
    
    // Test map
    let mapped = map(b, func(x: int) -> string { return str(x) })
    assert(get(mapped) == "50", "box.map failed")
    
    print("[OK] box.nc tests passed")
    return 7
}