// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// curry.nc - Currying utilities for NoodleCore
// Ported from curry.py 2026-03-11
// NOO-3455: parameternaam `fn` en veldnaam `func` zijn gereserveerde woorden in NC -> fn_ref.

// Curried function struct
type Curried = struct {
    fn_ref: function,
    arity: int,
    applied: list
}

// Create a curried version of a function
pub fn create(fn_ref: function, arity: int = -1) -> Curried {
    if arity < 0 {
        // Try to infer arity from function signature
        arity = 2  // Default assumption
    }
    return Curried {
        fn_ref: fn_ref,
        arity: arity,
        applied: []
    }
}

// Apply arguments to a curried function
pub fn apply(c: Curried, args: list) -> any {
    let new_applied = c.applied.copy()
    for arg in args {
        new_applied.append(arg)
    }
    
    // Check if we have all arguments
    if new_applied.length() >= c.arity {
        // Execute the function
        return c.fn_ref(new_applied)
    }
    
    // Return new Curried with applied args
    return Curried {
        fn_ref: c.fn_ref,
        arity: c.arity,
        applied: new_applied
    }
}

// Partial application (alias for apply)
pub fn partial(c: Curried, args: list) -> any {
    return apply(c, args)
}

// Convert curried function back to normal
pub fn uncurry(c: Curried) -> function {
    return fn(args: list) -> any {
        return c.fn_ref(c.applied + args)
    }
}

// Check if value is Curried
pub fn is_curried(value: any) -> bool {
    return is_struct(value, "Curried")
}

// Get total arity
pub fn arity(c: Curried) -> int {
    return c.arity
}

// Get remaining arguments needed
pub fn remaining(c: Curried) -> int {
    return c.arity - c.applied.length()
}

// Flip first two arguments
pub fn flip(c: Curried) -> Curried {
    let flipped_fn = fn(args: list) -> any {
        if args.length() >= 2 {
            let temp = args[0]
            args[0] = args[1]
            args[1] = temp
        }
        return c.fn_ref(args)
    }
    
    return Curried {
        fn_ref: flipped_fn,
        arity: c.arity,
        applied: []
    }
}

// Compose two functions: f(g(x))
pub fn compose(f: function, g: function) -> function {
    return fn(x: any) -> any {
        return f(g(x))
    }
}

// Pipe two functions: g(f(x))
pub fn pipe(f: function, g: function) -> function {
    return fn(x: any) -> any {
        return g(f(x))
    }
}

// Curried callable - allows calling with () syntax
pub fn callable(fn_ref: function, arity: int = -1) -> function {
    let c = create(fn_ref, arity)
    
    return fn(args: list) -> any {
        return apply(c, args)
    }
}

// Test function
pub fn test() -> int {
    // Test create and apply
    let add3 = fn(args: list) -> int {
        return args[0] + args[1] + args[2]
    }
    
    let curried = create(add3, arity=3)
    assert(remaining(curried) == 3, "curry.remaining failed")
    
    let partial1 = apply(curried, [5])
    assert(remaining(partial1) == 2, "curry.apply 1 failed")
    
    let partial2 = apply(partial1, [3])
    assert(remaining(partial2) == 1, "curry.apply 2 failed")
    
    let result = apply(partial2, [2])
    assert(result == 10, "curry.apply final failed")
    
    // Test flip
    let divide = fn(args: list) -> float {
        return args[0] / args[1]
    }
    
    let flipped = flip(create(divide, arity=2))
    let div_result = apply(apply(flipped, [2]), [10])  // 10/2 = 5
    assert(div_result == 5.0, "curry.flip failed")
    
    // Test compose
    let add_one = fn(x: int) -> int { return x + 1 }
    let double = fn(x: int) -> int { return x * 2 }
    let composed = compose(double, add_one)
    assert(composed(3) == 8, "curry.compose failed")  // (3+1)*2 = 8
    
    // Test pipe
    let piped = pipe(add_one, double)
    assert(piped(3) == 8, "curry.pipe failed")  // (3+1)*2 = 8
    
    print("[OK] curry.nc tests passed")
    return 5
}