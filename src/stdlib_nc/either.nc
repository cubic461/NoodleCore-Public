// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// either.nc - Either type for NoodleCore
// Ported from either.py 2026-03-11

// Either type - represents Left or Right value
type Either = struct {
    is_left: bool,
    value: any
}

// Create a Left value
pub fn left(value: any) -> Either {
    return Either {
        is_left: true,
        value: value
    }
}

// Create a Right value
pub fn right(value: any) -> Either {
    return Either {
        is_left: false,
        value: value
    }
}

// Check if Either is Left
pub fn is_left(e: Either) -> bool {
    return e.is_left
}

// Check if Either is Right
pub fn is_right(e: Either) -> bool {
    return !e.is_left
}

// Get Left value (throws if Right)
pub fn from_left(e: Either) -> any {
    if !e.is_left {
        panic("Called from_left on Right value")
    }
    return e.value
}

// Get Right value (throws if Left)
pub fn from_right(e: Either) -> any {
    if e.is_left {
        panic("Called from_right on Left value")
    }
    return e.value
}

// Get Left value or default
pub fn left_or(e: Either, default: any) -> any {
    if e.is_left {
        return e.value
    }
    return default
}

// Get Right value or default
pub fn right_or(e: Either, default: any) -> any {
    if !e.is_left {
        return e.value
    }
    return default
}

// Map over Left value
pub fn map_left(e: Either, fn: function) -> Either {
    if e.is_left {
        return left(fn(e.value))
    }
    return e
}

// Map over Right value
pub fn map_right(e: Either, fn: function) -> Either {
    if !e.is_left {
        return right(fn(e.value))
    }
    return e
}

// Map over either value
pub fn map(e: Either, left_fn: function, right_fn: function) -> Either {
    if e.is_left {
        return left(left_fn(e.value))
    }
    return right(right_fn(e.value))
}

// Fold either value
pub fn fold(e: Either, left_fn: function, right_fn: function) -> any {
    if e.is_left {
        return left_fn(e.value)
    }
    return right_fn(e.value)
}

// Swap Left and Right
pub fn swap(e: Either) -> Either {
    if e.is_left {
        return right(e.value)
    }
    return left(e.value)
}

// Test function
pub fn test() -> int {
    // Test left/right creation
    let l = left(42)
    assert(is_left(l), "either.is_left failed")
    assert(!is_right(l), "either.is_right failed")
    
    let r = right("error")
    assert(!is_left(r), "either.is_left on Right failed")
    assert(is_right(r), "either.is_right failed")
    
    // Test from_left/from_right
    assert(from_left(l) == 42, "either.from_left failed")
    assert(from_right(r) == "error", "either.from_right failed")
    
    // Test left_or/right_or
    assert(left_or(l, 0) == 42, "either.left_or failed")
    assert(left_or(r, 0) == 0, "either.left_or on Right failed")
    
    // Test map_left
    let mapped = map_left(l, fn(x: int) -> int { return x * 2 })
    assert(from_left(mapped) == 84, "either.map_left failed")
    
    // Test fold
    let folded = fold(l, 
        fn(x: int) -> string { return str(x) },
        fn(x: any) -> string { return "error: " + str(x) }
    )
    assert(folded == "42", "either.fold failed")
    
    print("[OK] either.nc tests passed")
    return 7
}
