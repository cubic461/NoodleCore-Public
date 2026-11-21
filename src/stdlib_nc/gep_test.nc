// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// gep_test.nc — Test SELFHOST-365: *int8 GEP byte indexing
//
// Test of *int8 parameters correcte byte-level indexing gebruiken.

extern fn nc_test_print(val: int64): void
extern fn nc_test_print_str(s: *int8): void

// Count length of *int8 string
fn my_strlen(s: *int8): int64 {
    let n: int64 = 0
    while s[n] != 0 {
        n = n + 1
    }
    return n
}

// Return first char as int (should be 97 for 'a')
pub fn first_char(s: *int8): int64 {
    return s[0]
}

// Copy string byte by byte
fn copy_string(src: *int8, dst: *int8, len: int64): void {
    let i: int64 = 0
    while i < len {
        dst[i] = src[i]
        i = i + 1
    }
    dst[len] = 0
}

fn gep_test_main(): int64 {
    // Test 1: strlen — call directly with string literal
    let len: int64 = my_strlen("application/json")
    nc_test_print(len)  // Expected: 16

    // Test 2: first char
    let c: int64 = first_char("application/json")
    nc_test_print(c)  // Expected: 97

    // Test 3: copy — need a dst buffer
    let dst: *int8 = alloc(32) as *int8
    copy_string("application/json", dst, 16)
    nc_test_print_str(dst)  // Expected: "application/json"

    return 0
}
