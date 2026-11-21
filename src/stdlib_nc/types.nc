// types.nc - NoodleCore Type System
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Type definitions for self-hosting runtime.

// Primitive types
type PrimitiveType = enum {
    VOID = 0,
    INT8 = 1,
    INT16 = 2,
    INT32 = 3,
    INT64 = 4,
    INT = 5,       // Platform int (64-bit)
    FLOAT32 = 6,
    FLOAT64 = 7,
    FLOAT = 8,     // Platform float (64-bit)
    BOOL = 9,
    CHAR = 10,
    STRING = 11,
    POINTER = 12,
    FUNCTION = 13,
    ARRAY = 14,
    STRUCT = 15,
    ENUM = 16,
    ANY = 17
}

// Type info structure
type TypeInfo = struct {
    kind: PrimitiveType,
    name: *int8,
    size: int64,          // Size in bytes
    align: int64,         // Alignment in bytes
    is_signed: bool,
    is_mutable: bool,
    is_optional: bool,
    element_type: *TypeInfo,    // For arrays, pointers
    fields: *FieldInfo,         // For structs
    params: *TypeInfo,          // For functions (params)
    return_type: *TypeInfo      // For functions
}

// Field info for structs
type FieldInfo = struct {
    name: *int8,
    type_info: *TypeInfo,
    offset: int64,
    next: *FieldInfo
}

// Type registry (global)
let type_registry: *TypeInfo = null

// Create primitive type
fn make_primitive(kind: PrimitiveType, name: *int8, size: int64, align: int64): TypeInfo {
    return TypeInfo {
        kind: kind,
        name: name,
        size: size,
        align: align,
        is_signed: true,
        is_mutable: true,
        is_optional: false,
        element_type: null,
        fields: null,
        params: null,
        return_type: null
    }
}

// Create pointer type
fn make_pointer(element: *TypeInfo): TypeInfo {
    return TypeInfo {
        kind: PrimitiveType.POINTER,
        name: "*",
        size: 8,
        align: 8,
        is_signed: false,
        is_mutable: true,
        is_optional: false,
        element_type: element,
        fields: null,
        params: null,
        return_type: null
    }
}

// Create function type
fn make_function(params: *TypeInfo, ret: *TypeInfo): TypeInfo {
    return TypeInfo {
        kind: PrimitiveType.FUNCTION,
        name: "fn",
        size: 8,  // Function pointer
        align: 8,
        is_signed: false,
        is_mutable: false,
        is_optional: false,
        element_type: null,
        fields: null,
        params: params,
        return_type: ret
    }
}

// Get type size
pub fn size_of(type_info: *TypeInfo): int64 {
    if type_info == null {
        return 0
    }
    return type_info.size
}

// Get type alignment
fn align_of(type_info: *TypeInfo): int64 {
    if type_info == null {
        return 1
    }
    return type_info.align
}

// Check if types are compatible
pub fn types_compatible(a: *TypeInfo, b: *TypeInfo): bool {
    if a == null || b == null {
        return false
    }
    
    // Same kind = compatible
    if a.kind == b.kind {
        return true
    }
    
    // Any type is compatible with everything
    if a.kind == PrimitiveType.ANY || b.kind == PrimitiveType.ANY {
        return true
    }
    
    // Numeric conversions allowed
    if is_numeric(a) && is_numeric(b) {
        return true
    }
    
    return false
}

// Check if type is numeric
fn is_numeric(type_info: *TypeInfo): bool {
    if type_info == null {
        return false
    }
    
    let kind: PrimitiveType = type_info.kind
    
    return kind == PrimitiveType.INT8 ||
           kind == PrimitiveType.INT16 ||
           kind == PrimitiveType.INT32 ||
           kind == PrimitiveType.INT64 ||
           kind == PrimitiveType.INT ||
           kind == PrimitiveType.FLOAT32 ||
           kind == PrimitiveType.FLOAT64 ||
           kind == PrimitiveType.FLOAT
}

// Check if type is integer
fn is_integer(type_info: *TypeInfo): bool {
    if type_info == null {
        return false
    }
    
    let kind: PrimitiveType = type_info.kind
    
    return kind == PrimitiveType.INT8 ||
           kind == PrimitiveType.INT16 ||
           kind == PrimitiveType.INT32 ||
           kind == PrimitiveType.INT64 ||
           kind == PrimitiveType.INT
}

// Check if type is float
pub fn is_float(type_info: *TypeInfo): bool {
    if type_info == null {
        return false
    }
    
    let kind: PrimitiveType = type_info.kind
    
    return kind == PrimitiveType.FLOAT32 ||
           kind == PrimitiveType.FLOAT64 ||
           kind == PrimitiveType.FLOAT
}

// Get type name as string
fn type_name(type_info: *TypeInfo): *int8 {
    if type_info == null {
        return "null"
    }
    return type_info.name
}

// Standard types (pre-defined)
let TYPE_VOID: TypeInfo = make_primitive(PrimitiveType.VOID, "void", 0, 1)
let TYPE_INT8: TypeInfo = make_primitive(PrimitiveType.INT8, "int8", 1, 1)
let TYPE_INT16: TypeInfo = make_primitive(PrimitiveType.INT16, "int16", 2, 2)
let TYPE_INT32: TypeInfo = make_primitive(PrimitiveType.INT32, "int32", 4, 4)
let TYPE_INT64: TypeInfo = make_primitive(PrimitiveType.INT64, "int64", 8, 8)
let TYPE_INT: TypeInfo = make_primitive(PrimitiveType.INT, "int", 8, 8)
let TYPE_FLOAT32: TypeInfo = make_primitive(PrimitiveType.FLOAT32, "float32", 4, 4)
let TYPE_FLOAT64: TypeInfo = make_primitive(PrimitiveType.FLOAT64, "float64", 8, 8)
let TYPE_FLOAT: TypeInfo = make_primitive(PrimitiveType.FLOAT, "float", 8, 8)
let TYPE_BOOL: TypeInfo = make_primitive(PrimitiveType.BOOL, "bool", 1, 1)
let TYPE_CHAR: TypeInfo = make_primitive(PrimitiveType.CHAR, "char", 1, 1)
let TYPE_STRING: TypeInfo = make_primitive(PrimitiveType.STRING, "string", 16, 8)
