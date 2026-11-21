// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// simd_ffi.nc - FFI Bindings for SIMD Operations
// TICKET-252: SIMD Primitives in .NC Stdlib
//
// IMPLEMENTATIE: FFI wrapper naar simd.dll (AVX2)
// BACKEND: Python interpreter runtime met ctypes
// GEBRUIK: Interpreter mode, snelle hardware access
//
// ALTERNATIEF: Zie simd.nc voor native .NC implementatie
//
// LET OP: Vereist simd.dll in PATH of naast executable

use "ffi.nc"
use "simd.nc"

// ============================================
// SIMD DLL HANDLE
// ============================================

let SIMD_DLL_NAME: string = "simd.dll"

// Global library handle (initialized on first use)
var simd_lib: *FFILibrary = 0

// ============================================
// INITIALIZATION
// ============================================

// Load SIMD library and cache function pointers
fn simd_init() -> FFIError {
    if simd_lib != 0 {
        return FFIError.OK
    }
    
    let result = ffi_load_library(SIMD_DLL_NAME)
    if result.error != FFIError.OK {
        return result.error
    }
    
    simd_lib = result.library
    return FFIError.OK
}

// Check if SIMD is available
fn simd_is_available() -> bool {
    let err = simd_init()
    return err == FFIError.OK
}

// ============================================
// FLOAT8 OPERATIONS (8 x float32)
// ============================================

// add_float8(a: *float, b: *float, result: *float) -> void
fn ffi_vec8f_add(a: *Vec8f, b: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    // Prepare args: a.data, b.data, result.data
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "add_float8", args, 3, FFIType.VOID)
    return call_result.error
}

// sub_float8(a: *float, b: *float, result: *float) -> void
fn ffi_vec8f_sub(a: *Vec8f, b: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "sub_float8", args, 3, FFIType.VOID)
    return call_result.error
}

// mul_float8(a: *float, b: *float, result: *float) -> void
fn ffi_vec8f_mul(a: *Vec8f, b: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "mul_float8", args, 3, FFIType.VOID)
    return call_result.error
}

// div_float8(a: *float, b: *float, result: *float) -> void
fn ffi_vec8f_div(a: *Vec8f, b: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "div_float8", args, 3, FFIType.VOID)
    return call_result.error
}

// fma_float8(a: *float, b: *float, c: *float, result: *float) -> void
fn ffi_vec8f_fma(a: *Vec8f, b: *Vec8f, c: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[4]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = c.data
    
    args[3].type_kind = FFIType.POINTER
    args[3].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "fma_float8", args, 4, FFIType.VOID)
    return call_result.error
}

// sqrt_float8(a: *float, result: *float) -> void
fn ffi_vec8f_sqrt(a: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[2]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "sqrt_float8", args, 2, FFIType.VOID)
    return call_result.error
}

// max_float8(a: *float, b: *float, result: *float) -> void
fn ffi_vec8f_max(a: *Vec8f, b: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "max_float8", args, 3, FFIType.VOID)
    return call_result.error
}

// min_float8(a: *float, b: *float, result: *float) -> void
fn ffi_vec8f_min(a: *Vec8f, b: *Vec8f, result: *Vec8f) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "min_float8", args, 3, FFIType.VOID)
    return call_result.error
}

// dot_product_float(a: *float, b: *float, size: int64) -> float
fn ffi_vec8f_dot(a: *float, b: *float, size: int64) -> float {
    let err = simd_init()
    if err != FFIError.OK {
        return 0.0
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b
    
    args[2].type_kind = FFIType.INT64
    args[2].int64_val = size
    
    let call_result = ffi_call(simd_lib, "dot_product_float", args, 3, FFIType.FLOAT)
    if call_result.error != FFIError.OK {
        return 0.0
    }
    
    return call_result.return_value.float_val
}

// ============================================
// DOUBLE4 OPERATIONS (4 x float64)
// ============================================

// add_double4(a: *double, b: *double, result: *double) -> void
fn ffi_vec4d_add(a: *Vec4d, b: *Vec4d, result: *Vec4d) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "add_double4", args, 3, FFIType.VOID)
    return call_result.error
}

// mul_double4(a: *double, b: *double, result: *double) -> void
fn ffi_vec4d_mul(a: *Vec4d, b: *Vec4d, result: *Vec4d) -> FFIError {
    let err = simd_init()
    if err != FFIError.OK {
        return err
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a.data
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b.data
    
    args[2].type_kind = FFIType.POINTER
    args[2].pointer_val = result.data
    
    let call_result = ffi_call(simd_lib, "mul_double4", args, 3, FFIType.VOID)
    return call_result.error
}

// dot_product_double(a: *double, b: *double, size: int64) -> double
fn ffi_vec4d_dot(a: *double, b: *double, size: int64) -> double {
    let err = simd_init()
    if err != FFIError.OK {
        return 0.0
    }
    
    let args: FFIValue[3]
    args[0].type_kind = FFIType.POINTER
    args[0].pointer_val = a
    
    args[1].type_kind = FFIType.POINTER
    args[1].pointer_val = b
    
    args[2].type_kind = FFIType.INT64
    args[2].int64_val = size
    
    let call_result = ffi_call(simd_lib, "dot_product_double", args, 3, FFIType.DOUBLE)
    if call_result.error != FFIError.OK {
        return 0.0
    }
    
    return call_result.return_value.double_val
}

// ============================================
// UTILITY
// ============================================

// check_avx2_support() -> int
fn ffi_check_avx2() -> bool {
    let err = simd_init()
    if err != FFIError.OK {
        return false
    }
    
    let args: FFIValue[0]
    let call_result = ffi_call(simd_lib, "check_avx2_support", args, 0, FFIType.INT32)
    
    if call_result.error != FFIError.OK {
        return false
    }
    
    return call_result.return_value.int32_val != 0
}

// get_simd_info() -> *char
fn ffi_get_simd_info() -> string {
    let err = simd_init()
    if err != FFIError.OK {
        return "SIMD not available"
    }
    
    let args: FFIValue[0]
    let call_result = ffi_call(simd_lib, "get_simd_info", args, 0, FFIType.STRING)
    
    if call_result.error != FFIError.OK {
        return "Error getting SIMD info"
    }
    
    return call_result.return_value.string_val
}

// ============================================
// WRAPPER FUNCTIONS (High-level API)
// ============================================

// Safe vector add with error checking
fn simd_vec8f_add(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = vec8f_zero()
    let err = ffi_vec8f_add(&a, &b, &result)
    
    if err != FFIError.OK {
        // Fallback to scalar
        let i: int64 = 0
        while i < 8 {
            result.data[i] = a.data[i] + b.data[i]
            i = i + 1
        }
    }
    
    return result
}

// Safe vector mul with error checking
fn simd_vec8f_mul(a: Vec8f, b: Vec8f) -> Vec8f {
    let result = vec8f_zero()
    let err = ffi_vec8f_mul(&a, &b, &result)
    
    if err != FFIError.OK {
        // Fallback to scalar
        let i: int64 = 0
        while i < 8 {
            result.data[i] = a.data[i] * b.data[i]
            i = i + 1
        }
    }
    
    return result
}

// Safe vector dot product
fn simd_vec8f_dot_product(a: *float, b: *float, size: int64) -> float {
    if ffi_check_avx2() {
        return ffi_vec8f_dot(a, b, size)
    }
    
    // Fallback to scalar
    let sum: float = 0.0
    let i: int64 = 0
    while i < size {
        sum = sum + a[i] * b[i]
        i = i + 1
    }
    return sum
}

// ============================================
// TEST
// ============================================

fn test_simd_ffi() -> int64 {
    // Check SIMD availability
    if simd_is_available() == false {
        println("[SKIP] SIMD not available on this system")
        return 0
    }
    
    // Check AVX2 support
    let has_avx2 = ffi_check_avx2()
    if has_avx2 {
        println("[OK] AVX2 support detected")
    } else {
        println("[WARN] No AVX2 support, using scalar fallback")
    }
    
    // Get SIMD info
    let info = ffi_get_simd_info()
    print("SIMD Info: ")
    println(info)
    
    // Test vector operations
    let a = vec8f_splat(2.0)
    let b = vec8f_splat(3.0)
    let c = simd_vec8f_add(a, b)
    let sum = vec8f_hadd(c)
    
    // Expected: 8 * (2.0 + 3.0) = 40.0
    if sum == 40.0 {
        println("[OK] SIMD FFI add works")
        return 0
    }
    
    println("[FAIL] SIMD FFI test failed")
    return 1
}
