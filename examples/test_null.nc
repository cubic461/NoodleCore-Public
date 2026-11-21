// test_null.nc - Null pointer handling tests
// TICKET-157: Verify null keyword and null pointer checks work

// Test 1: Basic null assignment
fn test_null_assign() -> i32 {
    ptr: *i32 = null
    return 0
}

// Test 2: Null comparison with ==
fn test_null_check() -> i32 {
    ptr: *i32 = null
    
    if ptr == null {
        return 1  // Expected: returns 1
    }
    
    return 0
}

// Test 3: Null comparison with !=
fn test_null_not_equal() -> i32 {
    x: i32 = 42
    ptr: *i32 = &x
    
    if ptr != null {
        return 1  // Expected: returns 1 (ptr is not null)
    }
    
    return 0
}

// Test 4: Null in conditional
fn test_null_conditional() -> i32 {
    ptr: *i32 = null
    result: i32 = 0
    
    if ptr == null {
        result = 100
    } else {
        result = 200
    }
    
    return result  // Expected: 100
}

// Test 5: Dereference after null check
fn test_safe_deref() -> i32 {
    x: i32 = 123
    ptr: *i32 = &x
    
    if ptr != null {
        return *ptr  // Expected: 123
    }
    
    return -1
}

// Main function
fn main() -> i32 {
    r1: i32 = test_null_assign()
    r2: i32 = test_null_check()
    r3: i32 = test_null_not_equal()
    r4: i32 = test_null_conditional()
    r5: i32 = test_safe_deref()
    
    // All tests should pass
    if r1 == 0 {
        if r2 == 1 {
            if r3 == 1 {
                if r4 == 100 {
                    if r5 == 123 {
                        return 0  // All tests passed
                    }
                }
            }
        }
    }
    
    return 1  // Some test failed
}
