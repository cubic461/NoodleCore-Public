// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// func.nc - Function utilities for NoodleCore
// Ported from func.py 2026-03-11

// Identity function
pub fn identity(x: any) -> any {
    return x
}

// Always return the same value
pub fn always(x: any) -> function {
    return fn() -> any {
        return x
    }
}

// Negate a predicate
pub fn not(predicate: function) -> function {
    return fn(x: any) -> bool {
        return !predicate(x)
    }
}

// Flip arguments of a two-argument function
pub fn flip(fn: function) -> function {
    return fn(a: any, b: any) -> any {
        return fn(b, a)
    }
}

// Memoize a function (cache results)
pub fn memoize(fn: function) -> function {
    let cache = {}
    
    return fn(args: list) -> any {
        let key = str(args)
        if cache.has(key) {
            return cache[key]
        }
        let result = fn(args)
        cache[key] = result
        return result
    }
}

// Throttle a function (limit calls per time period)
pub fn throttle(fn: function, interval_ms: int) -> function {
    let last_call = 0
    
    return fn(args: list) -> any {
        let now = time.now_ms()
        if now - last_call >= interval_ms {
            last_call = now
            return fn(args)
        }
        return none
    }
}

// Debounce a function (delay until quiet period)
pub fn debounce(fn: function, wait_ms: int) -> function {
    let timeout_id = -1
    
    return fn(args: list) -> any {
        if timeout_id >= 0 {
            time.cancel_timeout(timeout_id)
        }
        timeout_id = time.set_timeout(wait_ms, fn() {
            fn(args)
        })
        return none
    }
}

// Once - only execute once
pub fn once(fn: function) -> function {
    let called = false
    let result = none
    
    return fn(args: list) -> any {
        if !called {
            called = true
            result = fn(args)
        }
        return result
    }
}

// Partial application
pub fn partial(fn: function, fixed_args: list) -> function {
    return fn(args: list) -> any {
        let all_args = fixed_args + args
        return fn(all_args)
    }
}

// Test function
pub fn test() -> int {
    // Test identity
    assert(identity(42) == 42, "func.identity failed")
    
    // Test always
    let always5 = always(5)
    assert(always5() == 5, "func.always failed")
    
    // Test not
    let is_even = fn(x: int) -> bool { return x % 2 == 0 }
    let is_odd = not(is_even)
    assert(is_odd(3), "func.not failed")
    assert(!is_odd(4), "func.not failed")
    
    // Test flip
    let divide = fn(a: int, b: int) -> float { return a / b }
    let divide_flipped = flip(divide)
    assert(divide_flipped(2, 10) == 5.0, "func.flip failed")
    
    // Test once
    let counter = 0
    let increment_once = once(fn() -> int {
        counter = counter + 1
        return counter
    })
    assert(increment_once() == 1, "func.once first failed")
    assert(increment_once() == 1, "func.once second failed")
    
    print("[OK] func.nc tests passed")
    return 6
}
