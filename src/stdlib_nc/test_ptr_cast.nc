// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Test pointer casting - TICKET-158
// This file tests casting between pointer types

// Test 1: Basic pointer type cast
fn test_basic_cast() {
    let x: i64 = 42
    let ptr: *i64 = &x
    
    // Cast i64* to i32*
    let ptr32: *i32 = ptr as *i32
    
    // Dereference and use
    let val: i32 = *ptr32
}

// Test 2: Cast in assignment
fn test_cast_assign() {
    let value: i64 = 100
    let p1: *i64 = &value
    
    // Cast during assignment
    let p2: *i32 = p1 as *i32
}

// Test 3: Multiple pointer levels
fn test_multi_level() {
    let x: i64 = 5
    let ptr: *i64 = &x
    let ptr_ptr: **i64 = &ptr
    
    // Cast double pointer
    let pp32: **i32 = ptr_ptr as **i32
}

// Test 4: Cast with pointer arithmetic
fn test_cast_arith() {
    let arr: i64 = 10
    let base: *i64 = &arr
    
    // Pointer arithmetic then cast
    let offset_ptr: *i64 = base + 2
    let byte_ptr: *i8 = offset_ptr as *i8
}

// Main function
fn main() {
    test_basic_cast()
    test_cast_assign()
    test_multi_level()
    test_cast_arith()
}
