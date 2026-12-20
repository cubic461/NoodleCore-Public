// Noodle Standard Library - Pickle Module
// Object serialization (Python pickle compatible)
// Copyright (c) 2026 Michael van Erp

use "types.nc"
use "json.nc"
use "base64.nc"

// ============================================
// CONSTANTS
// ============================================

// Pickle protocol versions
let PICKLE_PROTOCOL_HIGHEST: int = 5
let PICKLE_PROTOCOL_DEFAULT: int = 4

// Pickle opcodes (for reference, actual serialization uses JSON)
let PICKLE_MARK: int = 40         // '('
let PICKLE_STOP: int = 46         // '.'
let PICKLE_POP: int = 48          // '0'
let PICKLE_POP_MARK: int = 49     // '1'
let PICKLE_BININT: int = 74       // 'J'
let PICKLE_BINSTRING: int = 83    // 'S'
let PICKLE_SHORT_BINSTRING: int = 85 // 'U'
let PICKLE_NONE: int = 78         // 'N'
let PICKLE_BINPERSID: int = 81    // 'Q'
let PICKLE_BINUNICODE: int = 88   // 'X'

// Pickle error codes
let PICKLE_OK: int = 0
let PICKLE_ERROR_INVALID_DATA: int = 1
let PICKLE_ERROR_UNSUPPORTED_TYPE: int = 2
let PICKLE_ERROR_BUFFER_TOO_SMALL: int = 3
let PICKLE_ERROR_RECURSION_LIMIT: int = 4

// Maximum recursion depth
let PICKLE_MAX_DEPTH: int = 1000

// ============================================
// DATA STRUCTURES
// ============================================

// Pickle state
type PickleState = struct {
    protocol: int,
    buffer: str,
    depth: int,
    memo: [str],
    errors: str
}

// Unpickle state
type UnpickleState = struct {
    buffer: str,
    pos: int,
    depth: int,
    memo: [str],
    errors: str
}

// Serialization result
type SerializeResult = struct {
    data: str,
    success: bool,
    error: str
}

// Deserialization result
type DeserializeResult = struct {
    value: int,  // JSON handle
    success: bool,
    error: str
}

// ============================================
// BASIC SERIALIZATION (JSON-based)
// ============================================

// Serialize a value to pickle format
// Uses JSON internally with type annotations
// Type-id constanten voor __builtin_get_type_id (runtime-stub, internal-ref)
let TYPE_NULL: int = 0
let TYPE_BOOL: int = 1
let TYPE_INT: int = 2
let TYPE_FLOAT: int = 3
let TYPE_STRING: int = 4
let TYPE_DICT: int = 5
let TYPE_LIST: int = 6


fn dumps(value: int, protocol: int): str {
    // For NoodleCore, we use JSON with type markers as our pickle format
    // This is more portable and safer than Python's pickle format

    let type_id: int = __builtin_json_get_type(value)

    // Create type annotation wrapper
    let wrapper: int = __builtin_json_create_object()

    if (type_id == 0) {  // JSON_NULL
        __builtin_json_object_set_string(wrapper, "__type__", "none")
        __builtin_json_object_set(wrapper, "value", value)
    }
    elif (type_id == 1) {  // JSON_BOOL
        __builtin_json_object_set_string(wrapper, "__type__", "bool")
        __builtin_json_object_set(wrapper, "value", value)
    }
    elif (type_id == 2) {  // JSON_NUMBER
        __builtin_json_object_set_string(wrapper, "__type__", "number")
        __builtin_json_object_set(wrapper, "value", value)
    }
    elif (type_id == 3) {  // JSON_STRING
        __builtin_json_object_set_string(wrapper, "__type__", "string")
        __builtin_json_object_set(wrapper, "value", value)
    }
    elif (type_id == 4) {  // JSON_ARRAY
        __builtin_json_object_set_string(wrapper, "__type__", "list")
        __builtin_json_object_set(wrapper, "value", value)
    }
    elif (type_id == 5) {  // JSON_OBJECT
        __builtin_json_object_set_string(wrapper, "__type__", "dict")
        __builtin_json_object_set(wrapper, "value", value)
    }
    else {
        __builtin_json_object_set_string(wrapper, "__type__", "unknown")
        __builtin_json_object_set(wrapper, "value", value)

    }
    let result: str = __builtin_json_stringify(wrapper)
    __builtin_json_free(wrapper)

    // Add pickle header for compatibility
    return "NP1:" + result  // NoodlePickle version 1

}
// Deserialize a value from pickle format
fn loads(data: str): int {
    // Check for NoodlePickle header
    let header: str = __builtin_string_substring(data, 0, 4)

    if (!__builtin_string_equals(header, "NP1:")) {
        // Try parsing as raw JSON
        let result: int = __builtin_json_parse(data)
        return result

    }
    // Strip header and parse JSON
    let json_data: str = __builtin_string_substring(data, 4, __builtin_string_length(data))
    let wrapper: int = __builtin_json_parse(json_data)

    if (wrapper < 0) {
        return -1  // Parse error

    }
    let type_str: str = __builtin_json_object_get_string(wrapper, "__type__")
    let value: int = __builtin_json_object_get(wrapper, "value")

    __builtin_json_free(wrapper)
    return value

}
// ============================================
// FILE-BASED OPERATIONS
// ============================================

// Serialize and write to file
pub fn dump(value: int, filepath: str, protocol: int): bool {
    let data: str = dumps(value, protocol)

    // Write with size header for binary safety
    let header: str = "NP1\n"
    let size_str: str = __builtin_int_to_string(__builtin_string_length(data)) + "\n"

    let full_data: str = header + size_str + data
    return __builtin_path_write(filepath, full_data)

}
// Read from file and deserialize
pub fn load(filepath: str): int {
    let content: str = __builtin_path_read(filepath)

    if (__builtin_string_length(content) == 0) {
        return -1

    }
    // Parse header
    let newline1: int = __builtin_string_find(content, "\n")
    if (newline1 < 0) {
        return loads(content)

    }
    let header: str = __builtin_string_substring(content, 0, newline1)

    if (!__builtin_string_equals(header, "NP1")) {
        return loads(content)

    }
    // Parse size
    let rest1: str = __builtin_string_substring(content, newline1 + 1, __builtin_string_length(content))
    let newline2: int = __builtin_string_find(rest1, "\n")

    if (newline2 < 0) {
        return loads(rest1)

    }
    let data: str = __builtin_string_substring(rest1, newline2 + 1, __builtin_string_length(rest1))
    return loads(data)

}
// ============================================
// TYPE-SPECIFIC SERIALIZERS
// ============================================

// Serialize integer
fn dumps_int(value: int): str {
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "int")
    __builtin_json_object_set_int(wrapper, "value", value)
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)
    __builtin_json_free(wrapper)
    return result

}
// Serialize float
fn dumps_float(value: float): str {
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "float")
    __builtin_json_object_set_number(wrapper, "value", value)
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)
    __builtin_json_free(wrapper)
    return result

}
// Serialize string
fn dumps_str(value: str): str {
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "str")
    __builtin_json_object_set_string(wrapper, "value", value)
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)
    __builtin_json_free(wrapper)
    return result

}
// Serialize boolean
fn dumps_bool(value: bool): str {
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "bool")
    __builtin_json_object_set_bool(wrapper, "value", value)
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)
    __builtin_json_free(wrapper)
    return result

}
// Serialize None/null
fn dumps_none(): str {
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "none")
    __builtin_json_object_set(wrapper, "value", __builtin_json_create_null())
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)
    __builtin_json_free(wrapper)
    return result

}
// ============================================
// COMPLEX TYPE SERIALIZERS
// ============================================

// Serialize array/list
fn dumps_list(arr: [int]): str {
    let json_arr: int = __builtin_json_create_array()
    let length: int = __builtin_array_length(arr)
    let i: int = 0

    while (i < length) {
        let val: int = __builtin_array_get(arr, i)
        __builtin_json_array_push_int(json_arr, val)
        i = i + 1

    }
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "list")
    __builtin_json_object_set(wrapper, "value", json_arr)
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)

    __builtin_json_free(json_arr)
    __builtin_json_free(wrapper)
    return result

}
// Serialize string array
fn dumps_str_list(arr: [str]): str {
    let json_arr: int = __builtin_json_create_array()
    let length: int = __builtin_array_length_str(arr)
    let i: int = 0

    while (i < length) {
        let val: str = __builtin_array_get_str(arr, i)
        __builtin_json_array_push_string(json_arr, val)
        i = i + 1

    }
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "list_str")
    __builtin_json_object_set(wrapper, "value", json_arr)
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)

    __builtin_json_free(json_arr)
    __builtin_json_free(wrapper)
    return result

}
// Serialize float array
fn dumps_float_list(arr: [float]): str {
    let json_arr: int = __builtin_json_create_array()
    let length: int = __builtin_array_length_float(arr)
    let i: int = 0

    while (i < length) {
        let val: float = __builtin_array_get_float(arr, i)
        __builtin_json_array_push_number(json_arr, val)
        i = i + 1

    }
    let wrapper: int = __builtin_json_create_object()
    __builtin_json_object_set_string(wrapper, "__type__", "list_float")
    __builtin_json_object_set(wrapper, "value", json_arr)
    let result: str = "NP1:" + __builtin_json_stringify(wrapper)

    __builtin_json_free(json_arr)
    __builtin_json_free(wrapper)
    return result

}
// ============================================
// DESERIALIZATION HELPERS
// ============================================

// Get type of serialized data
fn get_type(data: str): str {
    let header: str = __builtin_string_substring(data, 0, 4)

    if (!__builtin_string_equals(header, "NP1:")) {
        return "raw"

    }
    let json_data: str = __builtin_string_substring(data, 4, __builtin_string_length(data))
    let wrapper: int = __builtin_json_parse(json_data)

    if (wrapper < 0) {
        return "error"

    }
    let type_str: str = __builtin_json_object_get_string(wrapper, "__type__")
    __builtin_json_free(wrapper)
    return type_str

}
// Deserialize to integer
fn loads_int(data: str): int {
    let handle: int = loads(data)
    if (handle < 0) {
        return 0
    }
    let result: int = __builtin_json_get_int(handle)
    __builtin_json_free(handle)
    return result

}
// Deserialize to float
fn loads_float(data: str): float {
    let handle: int = loads(data)
    if (handle < 0) {
        return 0.0
    }
    let result: float = __builtin_json_get_number(handle)
    __builtin_json_free(handle)
    return result

}
// Deserialize to string
fn loads_str(data: str): str {
    let handle: int = loads(data)
    if (handle < 0) {
        return ""
    }
    let result: str = __builtin_json_get_string(handle)
    __builtin_json_free(handle)
    return result

}
// Deserialize to boolean
fn loads_bool(data: str): bool {
    let handle: int = loads(data)
    if (handle < 0) {
        return false
    }
    let result: bool = __builtin_json_get_bool(handle)
    __builtin_json_free(handle)
    return result

}
// Deserialize to int array
fn loads_int_list(data: str): [int] {
    let handle: int = loads(data)
    if (handle < 0) {
        return __builtin_array_create(0, 0)

    }
    let value: int = __builtin_json_object_get(handle, "value")
    let length: int = __builtin_json_array_length(value)
    let result: [int] = __builtin_array_create(length, 0)

    let i: int = 0
    while (i < length) {
        let item: int = __builtin_json_array_get(value, i)
        __builtin_array_set(result, i, __builtin_json_get_int(item))
        i = i + 1

    }
    __builtin_json_free(handle)
    return result

}
// Deserialize to string array
fn loads_str_list(data: str): [str] {
    let handle: int = loads(data)
    if (handle < 0) {
        return __builtin_array_create_str(0, "")

    }
    let value: int = __builtin_json_object_get(handle, "value")
    let length: int = __builtin_json_array_length(value)
    let result: [str] = __builtin_array_create_str(length, "")

    let i: int = 0
    while (i < length) {
        let item: int = __builtin_json_array_get(value, i)
        __builtin_array_set_str(result, i, __builtin_json_get_string(item))
        i = i + 1

    }
    __builtin_json_free(handle)
    return result

}
// ============================================
// ADVANCED FEATURES
// ============================================

// Calculate size of pickled data
fn size(data: str): int {
    return __builtin_string_length(data)

}
// Validate pickle data
fn is_valid(data: str): bool {
    let header: str = __builtin_string_substring(data, 0, 4)

    if (!__builtin_string_equals(header, "NP1:")) {
        return __builtin_json_is_valid(data)

    }
    let json_data: str = __builtin_string_substring(data, 4, __builtin_string_length(data))
    return __builtin_json_is_valid(json_data)

}
// Compress pickle data (using base64 for safety)
fn compress(data: str): str {
    // For now, just base64 encode
    // Future: add actual compression
    return __builtin_base64_encode(data)

}
// Decompress pickle data
fn decompress(data: str): str {
    return __builtin_base64_decode(data)

}
// ============================================
// PYTHON COMPATIBILITY LAYER
// ============================================

// Pickler class-like interface
type Pickler = struct {
    protocol: int,
    buffer: str,
    memo_keys: [str],
    memo_values: [int]
}

// Create Pickler
fn Pickler_new(protocol: int): Pickler {
    let p: Pickler
    p.protocol = protocol
    p.buffer = ""
    p.memo_keys = __builtin_array_create_str(0, "")
    p.memo_values = __builtin_array_create(0, 0)
    return p

}
// Dump value to Pickler
fn Pickler_dump(p: Pickler, value: int): void {
    let data: str = dumps(value, p.protocol)
    p.buffer = p.buffer + data + "\n"

}
// Get Pickler buffer
fn Pickler_getvalue(p: Pickler): str {
    return p.buffer

}
// Unpickler class-like interface
type Unpickler = struct {
    buffer: str,
    pos: int
}

// Create Unpickler
fn Unpickler_new(data: str): Unpickler {
    let u: Unpickler
    u.buffer = data
    u.pos = 0
    return u

}
// Load next value from Unpickler
fn Unpickler_load(u: Unpickler): int {
    // Find next newline
    let remaining: str = __builtin_string_substring(u.buffer, u.pos, __builtin_string_length(u.buffer))
    let newline: int = __builtin_string_find(remaining, "\n")

    let data: str = ""
    if (newline < 0) {
        data = remaining
        u.pos = __builtin_string_length(u.buffer)
    }
    else {
        data = __builtin_string_substring(remaining, 0, newline)
        u.pos = u.pos + newline + 1

    }
    return loads(data)

}
// ============================================
// UTILITY FUNCTIONS
// ============================================

// Get protocol version from data
fn get_protocol(data: str): int {
    let header: str = __builtin_string_substring(data, 0, 4)

    if (__builtin_string_equals(header, "NP1:")) {
        return 1

    }
    // Check for Python pickle markers
    let first_byte: str = __builtin_string_substring(data, 0, 1)
    if (__builtin_string_equals(first_byte, "\x80")) {
        // Python protocol 2+
        let version: str = __builtin_string_substring(data, 1, 2)
        return __builtin_char_code(version)

    }
    return 0  // Legacy/unknown

}
// Check if type is picklable
fn is_picklable(type_name: str): bool {
    if (__builtin_string_equals(type_name, "int")) { return true }
    if (__builtin_string_equals(type_name, "float")) { return true }
    if (__builtin_string_equals(type_name, "str")) { return true }
    if (__builtin_string_equals(type_name, "bool")) { return true }
    if (__builtin_string_equals(type_name, "none")) { return true }
    if (__builtin_string_equals(type_name, "list")) { return true }
    if (__builtin_string_equals(type_name, "dict")) { return true }
    if (__builtin_string_equals(type_name, "list_str")) { return true }
    if (__builtin_string_equals(type_name, "list_float")) { return true }
    return false

}
// Get supported types
fn supported_types(): [str] {
    let result: [str] = __builtin_array_create_str(9, "")
    __builtin_array_set_str(result, 0, "int")
    __builtin_array_set_str(result, 1, "float")
    __builtin_array_set_str(result, 2, "str")
    __builtin_array_set_str(result, 3, "bool")
    __builtin_array_set_str(result, 4, "none")
    __builtin_array_set_str(result, 5, "list")
    __builtin_array_set_str(result, 6, "dict")
    __builtin_array_set_str(result, 7, "list_str")
    __builtin_array_set_str(result, 8, "list_float")
    return result

}
// Get highest protocol version
fn highest_protocol(): int {
    return PICKLE_PROTOCOL_HIGHEST

}
// Get default protocol version
fn default_protocol(): int {
    return PICKLE_PROTOCOL_DEFAULT
}
