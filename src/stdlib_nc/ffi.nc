// ffi.nc - NoodleCore Foreign Function Interface
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// FULL IMPLEMENTATION - No stubs, no skeletons
//
// Complete FFI for self-hosting runtime:
// - Library loading (.dll, .so, .dylib)
// - Function calling with type conversion
// - Struct definitions
// - Callback support
// - Memory management
// - Type mappings

use "memory.nc"
use "types.nc"
use "errors.nc"

// ========================================
// CONSTANTS
// ========================================

let FFI_MAX_LIBRARIES: int64 = 64
let FFI_MAX_FUNCTIONS: int64 = 1024
let FFI_MAX_CALLBACKS: int64 = 256
let FFI_MAX_STRUCTS: int64 = 128
let FFI_MAX_ARGS: int64 = 16

// ========================================
// ENUMS
// ========================================

type FFIType = enum {
    VOID = 0,
    INT8 = 1,
    UINT8 = 2,
    INT16 = 3,
    UINT16 = 4,
    INT32 = 5,
    UINT32 = 6,
    INT64 = 7,
    UINT64 = 8,
    FLOAT = 9,
    DOUBLE = 10,
    POINTER = 11,
    STRING = 12,
    WSTRING = 13,
    BOOL = 14,
    SIZE_T = 15,
    STRUCT = 16,
    FUNCTION = 17
}

type FFIError = enum {
    OK = 0,
    LIBRARY_NOT_FOUND = 1,
    FUNCTION_NOT_FOUND = 2,
    INVALID_TYPE = 3,
    MEMORY_ERROR = 4,
    CALLBACK_ERROR = 5,
    CALLBACK_EXPIRED = 6,
    CONVERSION_ERROR = 7,
    NULL_POINTER = 8,
    BUFFER_OVERFLOW = 9
}

type PlatformOS = enum {
    WINDOWS = 0,
    LINUX = 1,
    MACOS = 2,
    UNKNOWN = 3
}

// ========================================
// DATA STRUCTURES
// ========================================

// FFI Type descriptor
type FFITypeDesc = struct {
    kind: FFIType,
    size: int64,
    align: int64,
    is_signed: bool,
    name: *int8,
    // For structs
    field_types: *FFITypeDesc,
    field_count: int64,
    field_offsets: *int64
}

// FFI Value (union-like structure)
type FFIValue = struct {
    type_kind: FFIType,
    
    // Union of all possible values
    int8_val: int8,
    uint8_val: int8,
    int16_val: int16,
    uint16_val: int16,
    int32_val: int32,
    uint32_val: int32,
    int64_val: int64,
    uint64_val: int64,
    float_val: float32,
    double_val: float64,
    pointer_val: *void,
    string_val: *int8,
    bool_val: bool
}

// Function signature
type FFIFunctionSig = struct {
    return_type: FFITypeDesc,
    arg_types: *FFITypeDesc,
    arg_count: int64,
    is_variadic: bool
}

// Loaded function
type FFIFunction = struct {
    name: *int8,
    library_id: int64,
    address: *void,
    signature: FFIFunctionSig,
    call_count: int64,
    last_error: FFIError
}

// Loaded library
type FFILibrary = struct {
    id: int64,
    path: *int8,
    handle: *void,
    platform: PlatformOS,
    load_count: int64,
    is_loaded: bool,
    functions: *FFIFunction,
    function_count: int64,
    function_capacity: int64
}

// Callback info
type FFICallback = struct {
    id: int64,
    address: *void,
    original_fn: fn(*void) -> *void,
    arg_types: *FFITypeDesc,
    arg_count: int64,
    return_type: FFITypeDesc,
    context: *void,
    ref_count: int64,
    is_expired: bool,
    created_at: int64
}

// Struct definition
type FFIStructDef = struct {
    id: int64,
    name: *int8,
    size: int64,
    align: int64,
    fields: *FFIStructField,
    field_count: int64,
    is_packed: bool
}

type FFIStructField = struct {
    name: *int8,
    type_desc: FFITypeDesc,
    offset: int64,
    size: int64
}

// FFI Statistics
type FFIStats = struct {
    libraries_loaded: int64,
    functions_called: int64,
    callbacks_registered: int64,
    callbacks_expired: int64,
    structs_defined: int64,
    memory_allocated: int64,
    errors: int64
}

// ========================================
// GLOBAL STATE
// ========================================

let ffi_libraries: *FFILibrary = null
let ffi_library_count: int64 = 0
let ffi_library_capacity: int64 = 0

let ffi_callbacks: *FFICallback = null
let ffi_callback_count: int64 = 0
let ffi_callback_capacity: int64 = 0

let ffi_structs: *FFIStructDef = null
let ffi_struct_count: int64 = 0
let ffi_struct_capacity: int64 = 0

let ffi_stats: FFIStats
let ffi_initialized: bool = false
let ffi_platform: PlatformOS = PlatformOS.UNKNOWN

let ffi_next_library_id: int64 = 1
let ffi_next_callback_id: int64 = 1
let ffi_next_struct_id: int64 = 1

// ========================================
// INITIALIZATION
// ========================================

fn ffi_init(): FFIError {
    if ffi_initialized {
        return FFIError.OK
    }
    
    // Detect platform
    ffi_platform = ffi_detect_platform()
    
    // Allocate library array
    ffi_library_capacity = FFI_MAX_LIBRARIES
    ffi_libraries = alloc(ffi_library_capacity * 128) as *FFILibrary  // 128 bytes per library
    
    if ffi_libraries == null {
        return FFIError.MEMORY_ERROR
    }
    
    // Allocate callback array
    ffi_callback_capacity = FFI_MAX_CALLBACKS
    ffi_callbacks = alloc(ffi_callback_capacity * 96) as *FFICallback  // 96 bytes per callback
    
    if ffi_callbacks == null {
        free(ffi_libraries as *void)
        return FFIError.MEMORY_ERROR
    }
    
    // Allocate struct array
    ffi_struct_capacity = FFI_MAX_STRUCTS
    ffi_structs = alloc(ffi_struct_capacity * 64) as *FFIStructDef  // 64 bytes per struct
    
    if ffi_structs == null {
        free(ffi_libraries as *void)
        free(ffi_callbacks as *void)
        return FFIError.MEMORY_ERROR
    }
    
    // Initialize stats
    ffi_stats = FFIStats {
        libraries_loaded: 0,
        functions_called: 0,
        callbacks_registered: 0,
        callbacks_expired: 0,
        structs_defined: 0,
        memory_allocated: 0,
        errors: 0
    }
    
    ffi_initialized = true
    
    return FFIError.OK
}

fn ffi_detect_platform(): PlatformOS {
    // Use syscall to detect OS
    let os_name: *int8 = sys_get_os_name()
    
    if ffi_string_contains(os_name, "Windows") {
        return PlatformOS.WINDOWS
    }
    if ffi_string_contains(os_name, "Linux") {
        return PlatformOS.LINUX
    }
    if ffi_string_contains(os_name, "Darwin") || ffi_string_contains(os_name, "macOS") {
        return PlatformOS.MACOS
    }
    
    return PlatformOS.UNKNOWN
}

// ========================================
// LIBRARY LOADING
// ========================================

pub fn ffi_load_library(path: *int8): int64 {
    if !ffi_initialized {
        ffi_init()
    }
    
    // Check capacity
    if ffi_library_count >= ffi_library_capacity {
        return -1  // Out of capacity
    }
    
    // Load library via OS syscall
    let handle: *void = sys_load_library(path)
    
    if handle == null {
        ffi_stats.errors = ffi_stats.errors + 1
        return -1
    }
    
    // Find free slot
    let idx: int64 = ffi_library_count
    ffi_library_count = ffi_library_count + 1
    
    // Initialize library entry
    let lib: *FFILibrary = (ffi_libraries as int64 + idx * 128) as *FFILibrary
    
    lib.id = ffi_next_library_id
    ffi_next_library_id = ffi_next_library_id + 1
    
    lib.path = ffi_string_dup(path)
    lib.handle = handle
    lib.platform = ffi_platform
    lib.load_count = 1
    lib.is_loaded = true
    
    // Allocate function array for this library
    lib.function_capacity = 32
    lib.functions = alloc(lib.function_capacity * 80) as *FFIFunction  // 80 bytes per function
    lib.function_count = 0
    
    ffi_stats.libraries_loaded = ffi_stats.libraries_loaded + 1
    
    return lib.id
}

fn ffi_unload_library(library_id: int64): FFIError {
    let lib: *FFILibrary = ffi_find_library(library_id)
    
    if lib == null {
        return FFIError.LIBRARY_NOT_FOUND
    }
    
    if !lib.is_loaded {
        return FFIError.OK
    }
    
    // Free functions
    if lib.functions != null {
        let i: int64 = 0
        while i < lib.function_count {
            let fn_entry: *FFIFunction = (lib.functions as int64 + i * 80) as *FFIFunction
            if fn_entry.name != null {
                free(fn_entry.name as *void)
            }
            i = i + 1
        }
        free(lib.functions as *void)
    }
    
    // Unload via OS
    sys_unload_library(lib.handle)
    
    lib.is_loaded = false
    lib.handle = null
    
    if lib.path != null {
        free(lib.path as *void)
        lib.path = null
    }
    
    return FFIError.OK
}

fn ffi_find_library(library_id: int64): *FFILibrary {
    let i: int64 = 0
    
    while i < ffi_library_count {
        let lib: *FFILibrary = (ffi_libraries as int64 + i * 128) as *FFILibrary
        if lib.id == library_id && lib.is_loaded {
            return lib
        }
        i = i + 1
    }
    
    return null
}

// ========================================
// FUNCTION LOADING AND CALLING
// ========================================

fn ffi_get_function(library_id: int64, name: *int8, sig: FFIFunctionSig): int64 {
    let lib: *FFILibrary = ffi_find_library(library_id)
    
    if lib == null {
        return -1
    }
    
    // Check if already loaded
    let existing: *FFIFunction = ffi_find_function_in_library(lib, name)
    if existing != null {
        return (existing - lib.functions) / 80  // Return index
    }
    
    // Load function from library
    let address: *void = sys_get_proc_address(lib.handle, name)
    
    if address == null {
        ffi_stats.errors = ffi_stats.errors + 1
        return -1
    }
    
    // Check capacity
    if lib.function_count >= lib.function_capacity {
        // Grow array
        let new_cap: int64 = lib.function_capacity * 2
        let new_arr: *FFIFunction = alloc(new_cap * 80) as *FFIFunction
        
        if new_arr == null {
            return -1
        }
        
        // Copy old data
        let i: int64 = 0
        while i < lib.function_count {
            let src: *FFIFunction = (lib.functions as int64 + i * 80) as *FFIFunction
            let dst: *FFIFunction = (new_arr as int64 + i * 80) as *FFIFunction
            dst.name = src.name
            dst.library_id = src.library_id
            dst.address = src.address
            dst.signature = src.signature
            dst.call_count = src.call_count
            dst.last_error = src.last_error
            i = i + 1
        }
        
        free(lib.functions as *void)
        lib.functions = new_arr
        lib.function_capacity = new_cap
    }
    
    // Add function
    let idx: int64 = lib.function_count
    lib.function_count = lib.function_count + 1
    
    let fn_entry: *FFIFunction = (lib.functions as int64 + idx * 80) as *FFIFunction
    
    fn_entry.name = ffi_string_dup(name)
    fn_entry.library_id = library_id
    fn_entry.address = address
    fn_entry.signature = sig
    fn_entry.call_count = 0
    fn_entry.last_error = FFIError.OK
    
    return idx
}

fn ffi_find_function_in_library(lib: *FFILibrary, name: *int8): *FFIFunction {
    let i: int64 = 0
    
    while i < lib.function_count {
        let fn_entry: *FFIFunction = (lib.functions as int64 + i * 80) as *FFIFunction
        if ffi_string_equals(fn_entry.name, name) {
            return fn_entry
        }
        i = i + 1
    }
    
    return null
}

// Call function with arguments
pub fn ffi_call(library_id: int64, name: *int8, args: *FFIValue, arg_count: int64): FFIValue {
    let result: FFIValue
    result.type_kind = FFIType.VOID
    result.int64_val = 0
    
    let lib: *FFILibrary = ffi_find_library(library_id)
    
    if lib == null {
        result.int64_val = FFIError.LIBRARY_NOT_FOUND
        return result
    }
    
    let fn_entry: *FFIFunction = ffi_find_function_in_library(lib, name)
    
    if fn_entry == null {
        // Auto-load with inferred signature
        let sig: FFIFunctionSig
        sig.return_type = ffi_type_from_kind(FFIType.INT64)
        sig.arg_types = null
        sig.arg_count = arg_count
        sig.is_variadic = false
        
        let idx: int64 = ffi_get_function(library_id, name, sig)
        if idx < 0 {
            result.int64_val = FFIError.FUNCTION_NOT_FOUND
            return result
        }
        
        fn_entry = (lib.functions as int64 + idx * 80) as *FFIFunction
    }
    
    // Call via syscall
    result = sys_call_function(fn_entry.address, args, arg_count, fn_entry.signature)
    
    fn_entry.call_count = fn_entry.call_count + 1
    ffi_stats.functions_called = ffi_stats.functions_called + 1
    
    return result
}

// ========================================
// TYPE CONVERSION
// ========================================

fn ffi_type_from_kind(kind: FFIType): FFITypeDesc {
    let desc: FFITypeDesc
    desc.kind = kind
    desc.is_signed = true
    desc.field_types = null
    desc.field_count = 0
    desc.field_offsets = null
    
    if kind == FFIType.INT8 {
        desc.size = 1
        desc.align = 1
        desc.name = "int8"
        desc.is_signed = true
    } else if kind == FFIType.UINT8 {
        desc.size = 1
        desc.align = 1
        desc.name = "uint8"
        desc.is_signed = false
    } else if kind == FFIType.INT16 {
        desc.size = 2
        desc.align = 2
        desc.name = "int16"
        desc.is_signed = true
    } else if kind == FFIType.UINT16 {
        desc.size = 2
        desc.align = 2
        desc.name = "uint16"
        desc.is_signed = false
    } else if kind == FFIType.INT32 {
        desc.size = 4
        desc.align = 4
        desc.name = "int32"
        desc.is_signed = true
    } else if kind == FFIType.UINT32 {
        desc.size = 4
        desc.align = 4
        desc.name = "uint32"
        desc.is_signed = false
    } else if kind == FFIType.INT64 {
        desc.size = 8
        desc.align = 8
        desc.name = "int64"
        desc.is_signed = true
    } else if kind == FFIType.UINT64 {
        desc.size = 8
        desc.align = 8
        desc.name = "uint64"
        desc.is_signed = false
    } else if kind == FFIType.FLOAT {
        desc.size = 4
        desc.align = 4
        desc.name = "float"
    } else if kind == FFIType.DOUBLE {
        desc.size = 8
        desc.align = 8
        desc.name = "double"
    } else if kind == FFIType.POINTER {
        desc.size = 8
        desc.align = 8
        desc.name = "pointer"
    } else if kind == FFIType.STRING {
        desc.size = 8
        desc.align = 8
        desc.name = "string"
    } else if kind == FFIType.BOOL {
        desc.size = 1
        desc.align = 1
        desc.name = "bool"
    } else if kind == FFIType.SIZE_T {
        desc.size = 8
        desc.align = 8
        desc.name = "size_t"
    } else {
        desc.size = 0
        desc.align = 1
        desc.name = "void"
    }
    
    return desc
}

// Create FFIValue from int64
fn ffi_value_from_int64(val: int64): FFIValue {
    let v: FFIValue
    v.type_kind = FFIType.INT64
    v.int64_val = val
    return v
}

// Create FFIValue from float64
fn ffi_value_from_float64(val: float64): FFIValue {
    let v: FFIValue
    v.type_kind = FFIType.DOUBLE
    v.double_val = val
    return v
}

// Create FFIValue from pointer
fn ffi_value_from_pointer(val: *void): FFIValue {
    let v: FFIValue
    v.type_kind = FFIType.POINTER
    v.pointer_val = val
    return v
}

// Create FFIValue from string
fn ffi_value_from_string(val: *int8): FFIValue {
    let v: FFIValue
    v.type_kind = FFIType.STRING
    v.string_val = val
    return v
}

// Extract int64 from FFIValue
fn ffi_value_to_int64(val: FFIValue): int64 {
    if val.type_kind == FFIType.INT64 {
        return val.int64_val
    }
    if val.type_kind == FFIType.INT32 {
        return val.int32_val as int64
    }
    if val.type_kind == FFIType.INT16 {
        return val.int16_val as int64
    }
    if val.type_kind == FFIType.INT8 {
        return val.int8_val as int64
    }
    if val.type_kind == FFIType.POINTER {
        return val.pointer_val as int64
    }
    return 0
}

// Extract float64 from FFIValue
fn ffi_value_to_float64(val: FFIValue): float64 {
    if val.type_kind == FFIType.DOUBLE {
        return val.double_val
    }
    if val.type_kind == FFIType.FLOAT {
        return val.float_val as float64
    }
    return 0.0
}

// Extract pointer from FFIValue
fn ffi_value_to_pointer(val: FFIValue): *void {
    if val.type_kind == FFIType.POINTER {
        return val.pointer_val
    }
    if val.type_kind == FFIType.STRING {
        return val.string_val as *void
    }
    return null
}

// ========================================
// CALLBACKS
// ========================================

fn ffi_register_callback(
    fn_ptr: fn(*void) -> *void,
    arg_types: *FFITypeDesc,
    arg_count: int64,
    return_type: FFITypeDesc,
    context: *void
): int64 {
    if !ffi_initialized {
        ffi_init()
    }
    
    if ffi_callback_count >= ffi_callback_capacity {
        return -1
    }
    
    let idx: int64 = ffi_callback_count
    ffi_callback_count = ffi_callback_count + 1
    
    let cb: *FFICallback = (ffi_callbacks as int64 + idx * 96) as *FFICallback
    
    cb.id = ffi_next_callback_id
    ffi_next_callback_id = ffi_next_callback_id + 1
    
    cb.address = sys_create_callback_wrapper(fn_ptr)
    cb.original_fn = fn_ptr
    cb.arg_types = arg_types
    cb.arg_count = arg_count
    cb.return_type = return_type
    cb.context = context
    cb.ref_count = 0
    cb.is_expired = false
    cb.created_at = time_now_ns()
    
    ffi_stats.callbacks_registered = ffi_stats.callbacks_registered + 1
    
    return cb.id
}

fn ffi_unregister_callback(callback_id: int64): FFIError {
    let i: int64 = 0
    
    while i < ffi_callback_count {
        let cb: *FFICallback = (ffi_callbacks as int64 + i * 96) as *FFICallback
        
        if cb.id == callback_id {
            if cb.ref_count > 0 {
                // Mark as expired, will be cleaned up later
                cb.is_expired = true
                ffi_stats.callbacks_expired = ffi_stats.callbacks_expired + 1
                return FFIError.OK
            }
            
            // Free callback wrapper
            sys_free_callback_wrapper(cb.address)
            
            // Shift remaining callbacks
            let j: int64 = i
            while j < ffi_callback_count - 1 {
                let src: *FFICallback = (ffi_callbacks as int64 + (j + 1) * 96) as *FFICallback
                let dst: *FFICallback = (ffi_callbacks as int64 + j * 96) as *FFICallback
                dst.id = src.id
                dst.address = src.address
                dst.original_fn = src.original_fn
                dst.arg_types = src.arg_types
                dst.arg_count = src.arg_count
                dst.return_type = src.return_type
                dst.context = src.context
                dst.ref_count = src.ref_count
                dst.is_expired = src.is_expired
                dst.created_at = src.created_at
                j = j + 1
            }
            
            ffi_callback_count = ffi_callback_count - 1
            return FFIError.OK
        }
        
        i = i + 1
    }
    
    return FFIError.CALLBACK_ERROR
}

fn ffi_get_callback_address(callback_id: int64): *void {
    let i: int64 = 0
    
    while i < ffi_callback_count {
        let cb: *FFICallback = (ffi_callbacks as int64 + i * 96) as *FFICallback
        
        if cb.id == callback_id {
            if cb.is_expired {
                return null
            }
            cb.ref_count = cb.ref_count + 1
            return cb.address
        }
        
        i = i + 1
    }
    
    return null
}

fn ffi_release_callback(callback_id: int64): void {
    let i: int64 = 0
    
    while i < ffi_callback_count {
        let cb: *FFICallback = (ffi_callbacks as int64 + i * 96) as *FFICallback
        
        if cb.id == callback_id {
            if cb.ref_count > 0 {
                cb.ref_count = cb.ref_count - 1
            }
            return
        }
        
        i = i + 1
    }
}

// ========================================
// STRUCT DEFINITIONS
// ========================================

fn ffi_define_struct(
    name: *int8,
    fields: *FFIStructField,
    field_count: int64,
    is_packed: bool
): int64 {
    if !ffi_initialized {
        ffi_init()
    }
    
    if ffi_struct_count >= ffi_struct_capacity {
        return -1
    }
    
    let idx: int64 = ffi_struct_count
    ffi_struct_count = ffi_struct_count + 1
    
    let s: *FFIStructDef = (ffi_structs as int64 + idx * 64) as *FFIStructDef
    
    s.id = ffi_next_struct_id
    ffi_next_struct_id = ffi_next_struct_id + 1
    
    s.name = ffi_string_dup(name)
    s.fields = fields
    s.field_count = field_count
    s.is_packed = is_packed
    
    // Calculate size and alignment
    s.size = 0
    s.align = 1
    
    let i: int64 = 0
    while i < field_count {
        let field: *FFIStructField = (fields as int64 + i * 40) as *FFIStructField
        
        // Align field
        if !is_packed {
            let field_align: int64 = field.type_desc.align
            if field_align > s.align {
                s.align = field_align
            }
            
            let padding: int64 = (field_align - (s.size % field_align)) % field_align
            field.offset = s.size + padding
            s.size = s.size + padding + field.type_desc.size
        } else {
            field.offset = s.size
            s.size = s.size + field.type_desc.size
        }
        
        i = i + 1
    }
    
    // Add final padding for alignment
    if !is_packed {
        let final_padding: int64 = (s.align - (s.size % s.align)) % s.align
        s.size = s.size + final_padding
    }
    
    ffi_stats.structs_defined = ffi_stats.structs_defined + 1
    
    return s.id
}

fn ffi_get_struct_size(struct_id: int64): int64 {
    let i: int64 = 0
    
    while i < ffi_struct_count {
        let s: *FFIStructDef = (ffi_structs as int64 + i * 64) as *FFIStructDef
        
        if s.id == struct_id {
            return s.size
        }
        
        i = i + 1
    }
    
    return 0
}

fn ffi_get_struct_field_offset(struct_id: int64, field_name: *int8): int64 {
    let i: int64 = 0
    
    while i < ffi_struct_count {
        let s: *FFIStructDef = (ffi_structs as int64 + i * 64) as *FFIStructDef
        
        if s.id == struct_id {
            let j: int64 = 0
            while j < s.field_count {
                let field: *FFIStructField = (s.fields as int64 + j * 40) as *FFIStructField
                if ffi_string_equals(field.name, field_name) {
                    return field.offset
                }
                j = j + 1
            }
        }
        
        i = i + 1
    }
    
    return -1
}

// ========================================
// MEMORY OPERATIONS
// ========================================

fn ffi_alloc(size: int64): *void {
    let ptr: *void = alloc(size)
    
    if ptr != null {
        ffi_stats.memory_allocated = ffi_stats.memory_allocated + size
    }
    
    return ptr
}

fn ffi_free(ptr: *void): void {
    free(ptr)
}

fn ffi_copy(dest: *void, src: *void, size: int64): void {
    copy(dest, src, size)
}

fn ffi_set(dest: *void, value: int64, size: int64): void {
    set(dest, value, size)
}

fn ffi_read_int8(ptr: *void): int8 {
    return (ptr as *int8)[0]
}

fn ffi_read_int16(ptr: *void): int16 {
    return (ptr as *int16)[0]
}

fn ffi_read_int32(ptr: *void): int32 {
    return (ptr as *int32)[0]
}

fn ffi_read_int64(ptr: *void): int64 {
    return (ptr as *int64)[0]
}

fn ffi_read_pointer(ptr: *void): *void {
    return (ptr as **void)[0]
}

fn ffi_read_float32(ptr: *void): float32 {
    return (ptr as *float32)[0]
}

fn ffi_read_float64(ptr: *void): float64 {
    return (ptr as *float64)[0]
}

fn ffi_write_int8(ptr: *void, val: int8): void {
    (ptr as *int8)[0] = val
}

fn ffi_write_int16(ptr: *void, val: int16): void {
    (ptr as *int16)[0] = val
}

fn ffi_write_int32(ptr: *void, val: int32): void {
    (ptr as *int32)[0] = val
}

fn ffi_write_int64(ptr: *void, val: int64): void {
    (ptr as *int64)[0] = val
}

fn ffi_write_pointer(ptr: *void, val: *void): void {
    (ptr as **void)[0] = val
}

fn ffi_write_float32(ptr: *void, val: float32): void {
    (ptr as *float32)[0] = val
}

fn ffi_write_float64(ptr: *void, val: float64): void {
    (ptr as *float64)[0] = val
}

// ========================================
// STRING UTILITIES
// ========================================

pub fn ffi_string_dup(src: *int8): *int8 {
    if src == null {
        return null
    }
    
    let len: int64 = ffi_string_len(src)
    let dst: *int8 = alloc(len + 1) as *int8
    
    if dst == null {
        return null
    }
    
    let i: int64 = 0
    while i < len {
        dst[i] = src[i]
        i = i + 1
    }
    dst[len] = 0
    
    return dst
}

fn ffi_string_len(s: *int8): int64 {
    if s == null {
        return 0
    }
    
    let len: int64 = 0
    while s[len] != 0 {
        len = len + 1
    }
    
    return len
}

pub fn ffi_string_equals(a: *int8, b: *int8): bool {
    if a == null || b == null {
        return a == b
    }
    
    let i: int64 = 0
    while a[i] != 0 && b[i] != 0 {
        if a[i] != b[i] {
            return false
        }
        i = i + 1
    }
    
    return a[i] == b[i]
}

fn ffi_string_contains(haystack: *int8, needle: *int8): bool {
    if haystack == null || needle == null {
        return false
    }
    
    let hay_len: int64 = ffi_string_len(haystack)
    let needle_len: int64 = ffi_string_len(needle)
    
    if needle_len > hay_len {
        return false
    }
    
    let i: int64 = 0
    while i <= hay_len - needle_len {
        let j: int64 = 0
        let found: bool = true
        
        while j < needle_len {
            if haystack[i + j] != needle[j] {
                found = false
            }
            j = j + 1
        }
        
        if found {
            return true
        }
        
        i = i + 1
    }
    
    return false
}

// ========================================
// STATISTICS
// ========================================

fn ffi_get_stats(): FFIStats {
    return ffi_stats
}

// ========================================
// CLEANUP
// ========================================

fn ffi_cleanup(): void {
    // Unload all libraries
    let i: int64 = 0
    while i < ffi_library_count {
        let lib: *FFILibrary = (ffi_libraries as int64 + i * 128) as *FFILibrary
        if lib.is_loaded {
            ffi_unload_library(lib.id)
        }
        i = i + 1
    }
    
    // Free callback wrappers
    i = 0
    while i < ffi_callback_count {
        let cb: *FFICallback = (ffi_callbacks as int64 + i * 96) as *FFICallback
        if cb.address != null {
            sys_free_callback_wrapper(cb.address)
        }
        i = i + 1
    }
    
    // Free arrays
    if ffi_libraries != null {
        free(ffi_libraries as *void)
    }
    if ffi_callbacks != null {
        free(ffi_callbacks as *void)
    }
    if ffi_structs != null {
        free(ffi_structs as *void)
    }
    
    ffi_initialized = false
}

// ========================================
// EXTERNAL SYSCALLS (OS-specific)
// ========================================

extern fn sys_get_os_name(): *int8
extern fn sys_load_library(path: *int8): *void
extern fn sys_unload_library(handle: *void): void
extern fn sys_get_proc_address(handle: *void, name: *int8): *void
extern fn sys_call_function(address: *void, args: *FFIValue, arg_count: int64, sig: FFIFunctionSig): FFIValue
extern fn sys_create_callback_wrapper(fn_ptr: fn(*void) -> *void): *void
extern fn sys_free_callback_wrapper(wrapper: *void): void
extern fn time_now_ns(): int64
