// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// compose.nc - Function composition for NoodleCore
// Ported from compose.py 2026-03-11

// Composition struct
type Composition = struct {
    functions: list,
    direction: string,  // "left" or "right"
    name: string
}

// Create a new composition from function list
pub fn create(fns: list, direction: string = "right", name: string = "") -> Composition {
    return Composition {
        functions: fns,
        direction: direction,
        name: name
    }
}

// Create left-to-right composition (pipe)
pub fn left(fns: list) -> Composition {
    return create(fns, direction="left")
}

// Create right-to-left composition (mathematical)
pub fn right(fns: list) -> Composition {
    return create(fns, direction="right")
}

// Add function to composition
pub fn add(c: Composition, func: function) -> Composition {
    let new_fns = c.functions.copy()
    new_fns.append(func)
    return Composition {
        functions: new_fns,
        direction: c.direction,
        name: c.name
    }
}

// Execute composition
pub fn call(c: Composition, arg: any) -> any {
    if c.functions.length() == 0 {
        return none
    }
    
    if c.direction == "left" {
        // Left-to-right: first function first
        let result = c.functions[0](arg)
        for i in range(1, c.functions.length()) {
            result = c.functions[i](result)
        }
        return result
    } else {
        // Right-to-left: last function first
        let result = c.functions[c.functions.length() - 1](arg)
        for i in range(c.functions.length() - 2, -1, -1) {
            result = c.functions[i](result)
        }
        return result
    }
}

// Identity function
pub fn identity(x: any) -> any {
    return x
}

// Always returns the same value
pub fn always(x: any) -> function {
    return fn() -> any {
        return x
    }
}

// Tap for side effects
pub fn tap(func: function) -> function {
    return fn(value: any) -> any {
        fn(value)
        return value
    }
}

// Test function
pub fn test() -> int {
    // Test left-to-right composition
    let double = fn(x: int) -> int { return x * 2 }
    let add_one = fn(x: int) -> int { return x + 1 }
    
    let pipe_comp = left([double, add_one])
    let result1 = call(pipe_comp, 3)  // double(3)=6, add_one(6)=7
    assert(result1 == 7, "compose.left failed")
    
    // Test right-to-left composition
    let math_comp = right([add_one, double])
    let result2 = call(math_comp, 3)  // double(3)=6, add_one(6)=7
    assert(result2 == 7, "compose.right failed")
    
    // Test add
    let comp = create([double])
    let comp2 = add(comp, add_one)
    let result3 = call(comp2, 3)
    assert(result3 == 7, "compose.add failed")
    
    // Test identity
    let id_result = identity(42)
    assert(id_result == 42, "compose.identity failed")
    
    print("[OK] compose.nc tests passed")
    return 5
}