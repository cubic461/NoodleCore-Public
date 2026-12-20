// Noodle Standard Library - JSON Module
// JSON parsing and serialization
// Copyright (c) 2026 Michael van Erp

use "collections.nc"
use "string.nc"

// JSON Type Constants
let JSON_NULL: int = 0
let JSON_BOOL: int = 1
let JSON_NUMBER: int = 2
let JSON_STRING: int = 3
let JSON_ARRAY: int = 4
let JSON_OBJECT: int = 5

// JSON Parsing Operations

// Parse JSON string into a JSON value handle
// Returns handle to parsed JSON value, -1 on parse error
// Type-id constanten voor __builtin_get_type_id (runtime-stub, internal-ref)
let TYPE_NULL: int = 0
let TYPE_BOOL: int = 1
let TYPE_INT: int = 2
let TYPE_FLOAT: int = 3
let TYPE_STRING: int = 4
let TYPE_DICT: int = 5
let TYPE_LIST: int = 6


fn parse(json_str: str): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_parse(json_str)

}
// Parse JSON string, returning default on error
fn parse_or_default(json_str: str, default_value: int): int {
    let result: int = parse(json_str)
    if (result < 0) {
        return default_value
    }
    return result

}
// Try to parse JSON, returns true on success
fn try_parse(json_str: str, out_handle: [int]): bool {
    let result: int = parse(json_str)
    if (result < 0) {
        return false
    }
    __builtin_array_set(out_handle, 0, result)
    return true

}
// Validate JSON string without parsing
pub fn is_valid(json_str: str): bool {
    // Built-in fn - implemented in runtime
    return __builtin_json_is_valid(json_str)

}
// Get parse error message (if last parse failed)
fn get_parse_error(): str {
    // Built-in fn - implemented in runtime
    return __builtin_json_get_parse_error()

}
// JSON Type Checking

// Get the type of a JSON value
pub fn get_type(handle: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_get_type(handle)

}
// Check if JSON value is null
pub fn is_null(handle: int): bool {
    return get_type(handle) == JSON_NULL

}
// Check if JSON value is a boolean
pub fn is_bool(handle: int): bool {
    return get_type(handle) == JSON_BOOL

}
// Check if JSON value is a number
pub fn is_number(handle: int): bool {
    return get_type(handle) == JSON_NUMBER

}
// Check if JSON value is a string
pub fn is_string(handle: int): bool {
    return get_type(handle) == JSON_STRING

}
// Check if JSON value is an array
pub fn is_array(handle: int): bool {
    return get_type(handle) == JSON_ARRAY

}
// Check if JSON value is an object
pub fn is_object(handle: int): bool {
    return get_type(handle) == JSON_OBJECT

}
// JSON Value Extraction

// Get boolean value from JSON
fn get_bool(handle: int): bool {
    // Built-in fn - implemented in runtime
    return __builtin_json_get_bool(handle)

}
// Get number as float from JSON
fn get_number(handle: int): float {
    // Built-in fn - implemented in runtime
    return __builtin_json_get_number(handle)

}
// Get number as integer from JSON
fn get_int(handle: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_get_int(handle)

}
// Get string value from JSON
fn get_string(handle: int): str {
    // Built-in fn - implemented in runtime
    return __builtin_json_get_string(handle)

}
// Get value with default fallback
fn get_bool_or(handle: int, default_val: bool): bool {
    if (is_bool(handle)) {
        return get_bool(handle)
    }
    return default_val

}
fn get_number_or(handle: int, default_val: float): float {
    if (is_number(handle)) {
        return get_number(handle)
    }
    return default_val

}
fn get_int_or(handle: int, default_val: int): int {
    if (is_number(handle)) {
        return get_int(handle)
    }
    return default_val

}
fn get_string_or(handle: int, default_val: str): str {
    if (is_string(handle)) {
        return get_string(handle)
    }
    return default_val

}
// JSON Array Operations

// Get length of JSON array
pub fn array_length(handle: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_array_length(handle)

}
// Check if JSON array is empty
fn array_is_empty(handle: int): bool {
    return array_length(handle) == 0

}
// Get element at index from JSON array
pub fn array_get(handle: int, index: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_array_get(handle, index)

}
// Get first element of JSON array
fn array_first(handle: int): int {
    return array_get(handle, 0)

}
// Get last element of JSON array
fn array_last(handle: int): int {
    let length: int = array_length(handle)
    if (length == 0) {
        return -1
    }
    return array_get(handle, length - 1)

}
// Check if index is valid for JSON array
fn array_is_valid_index(handle: int, index: int): bool {
    return index >= 0 && index < array_length(handle)

}
// Iterate through JSON array indices
fn array_each_index(handle: int): [int] {
    let length: int = array_length(handle)
    let result: [int] = __builtin_array_create(length, 0)
    let i: int = 0
    while (i < length) {
        __builtin_array_set(result, i, i)
        i = i + 1
    }
    return result

}
// JSON Object Operations

// Get number of keys in JSON object
fn object_length(handle: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_object_length(handle)

}
// Check if JSON object is empty
fn object_is_empty(handle: int): bool {
    return object_length(handle) == 0

}
// Get all keys from JSON object
fn object_keys(handle: int): [str] {
    // Built-in fn - implemented in runtime
    return __builtin_json_object_keys(handle)

}
// Check if JSON object has a key
fn object_has_key(handle: int, key: str): bool {
    // Built-in fn - implemented in runtime
    return __builtin_json_object_has_key(handle, key)

}
// Get value by key from JSON object
fn object_get(handle: int, key: str): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_object_get(handle, key)

}
// Get value by key with default
fn object_get_or(handle: int, key: str, default_handle: int): int {
    if (object_has_key(handle, key)) {
        return object_get(handle, key)
    }
    return default_handle

}
// Get nested value by path (e.g., "user.address.city")
fn object_get_path(handle: int, path: str): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_object_get_path(handle, path)

}
// Get string value by key directly
fn object_get_string(handle: int, key: str): str {
    let value: int = object_get(handle, key)
    if (is_string(value)) {
        return get_string(value)
    }
    return ""

}
// Get number value by key directly
fn object_get_number(handle: int, key: str): float {
    let value: int = object_get(handle, key)
    if (is_number(value)) {
        return get_number(value)
    }
    return 0.0

}
// Get integer value by key directly
fn object_get_int(handle: int, key: str): int {
    let value: int = object_get(handle, key)
    if (is_number(value)) {
        return get_int(value)
    }
    return 0

}
// Get boolean value by key directly
fn object_get_bool(handle: int, key: str): bool {
    let value: int = object_get(handle, key)
    if (is_bool(value)) {
        return get_bool(value)
    }
    return false

}
// JSON Serialization Operations

// Serialize JSON value to string (compact)
fn stringify(handle: int): str {
    // Built-in fn - implemented in runtime
    return __builtin_json_stringify(handle)

}
// Serialize JSON value to string (pretty printed)
fn stringify_pretty(handle: int, indent: int): str {
    // Built-in fn - implemented in runtime
    // __builtin_json_stringify_pretty neemt 1 arg (stub in builtins.h); de
    // indent-parameter negeren we op NC-niveau (NOO-3455).
    return __builtin_json_stringify_pretty(handle)

}
// Serialize with 2-space indentation
fn stringify_pretty_2(handle: int): str {
    return stringify_pretty(handle, 2)

}
// Serialize with 4-space indentation
fn stringify_pretty_4(handle: int): str {
    return stringify_pretty(handle, 4)

}
// JSON Creation Operations

// Create a JSON null value
fn create_null(): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_create_null()

}
// Create a JSON boolean value
fn create_bool(value: bool): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_create_bool(value)

}
// Create a JSON true value
fn create_true(): int {
    return create_bool(true)

}
// Create a JSON false value
fn create_false(): int {
    return create_bool(false)

}
// Create a JSON number value
fn create_number(value: float): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_create_number(value)

}
// Create a JSON integer value
fn create_int(value: int): int {
    return __builtin_json_create_number(__builtin_int_to_float(value))

}
// Create a JSON string value
fn create_string(value: str): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_create_string(value)

}
// Create an empty JSON array
fn create_array(): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_create_array()

}
// JSON Modification Operations

// Push value to JSON array
// (definitie VÓÓR de create_array_from_*-gebruikers: gegenereerde C deed de
// __builtin_array_push-stubs vóór de fwd-decl → implicit declaration, NOO-3455)
pub fn array_push(handle: int, value: int): int {
    // Built-in fn - implemented in runtime
    // int-return (niet void): de __builtin_array_push-stubs in
    // nc_runtime_builtins.h verwachten een int64-result (NOO-3455).
    return __builtin_json_array_push(handle, value)

}
// Create a JSON array from integer array
fn create_array_from_ints(arr: [int]): int {
    let result: int = create_array()
    let length: int = __builtin_array_length(arr)
    let i: int = 0
    while (i < length) {
        let val: int = __builtin_array_get(arr, i)
        array_push(result, create_int(val))
        i = i + 1
    }
    return result

}
// Create a JSON array from float array
fn create_array_from_floats(arr: [float]): int {
    let result: int = create_array()
    let length: int = __builtin_array_length_float(arr)
    let i: int = 0
    while (i < length) {
        let val: float = __builtin_array_get_float(arr, i)
        array_push(result, create_number(val))
        i = i + 1
    }
    return result

}
// Create a JSON array from string array
fn create_array_from_strings(arr: [str]): int {
    let result: int = create_array()
    let length: int = __builtin_array_length_str(arr)
    let i: int = 0
    while (i < length) {
        let val: str = __builtin_array_get_str(arr, i)
        array_push(result, create_string(val))
        i = i + 1
    }
    return result

}
// Create an empty JSON object
fn create_object(): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_create_object()

}
// JSON Modification Operations

// Append null to JSON array
fn array_push_null(handle: int): void {
    array_push(handle, create_null())

}
// Append boolean to JSON array
fn array_push_bool(handle: int, value: bool): void {
    array_push(handle, create_bool(value))

}
// Append number to JSON array
fn array_push_number(handle: int, value: float): void {
    array_push(handle, create_number(value))

}
// Append string to JSON array
fn array_push_string(handle: int, value: str): void {
    array_push(handle, create_string(value))

}
// Remove last element from JSON array
fn array_pop(handle: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_array_pop(handle)

}
// Set key-value pair in JSON object
fn object_set(handle: int, key: str, value: int): void {
    // Built-in fn - implemented in runtime
    __builtin_json_object_set(handle, key, value)

}
// Set null value for key
fn object_set_null(handle: int, key: str): void {
    object_set(handle, key, create_null())

}
// Set boolean value for key
fn object_set_bool(handle: int, key: str, value: bool): void {
    object_set(handle, key, create_bool(value))

}
// Set number value for key
fn object_set_number(handle: int, key: str, value: float): void {
    object_set(handle, key, create_number(value))

}
// Set string value for key
fn object_set_string(handle: int, key: str, value: str): void {
    object_set(handle, key, create_string(value))

}
// Set integer value for key
fn object_set_int(handle: int, key: str, value: int): void {
    object_set(handle, key, create_int(value))

}
// Remove key from JSON object
fn object_remove(handle: int, key: str): bool {
    // Built-in fn - implemented in runtime
    return __builtin_json_object_remove(handle, key)

}
// Memory Management

// Free a JSON value and all its children
pub fn free(handle: int): void {
    // Built-in fn - implemented in runtime
    __builtin_json_free(handle)

}
// Clone a JSON value (deep copy)
fn clone(handle: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_clone(handle)

}
// Utility Operations

// Check if two JSON values are equal
pub fn equals(handle_a: int, handle_b: int): bool {
    // Built-in fn - implemented in runtime
    return __builtin_json_equals(handle_a, handle_b)

}
// Get string length of JSON string value
pub fn string_length(handle: int): int {
    if (is_string(handle)) {
        let s: str = get_string(handle)
        return __builtin_string_length(s)
    }
    return 0

}
// Deep merge two JSON objects (b overwrites a)
pub fn merge(handle_a: int, handle_b: int): int {
    // Built-in fn - implemented in runtime
    return __builtin_json_merge(handle_a, handle_b)

}
// Check if JSON value is falsy (null, false, 0, "", [])
fn is_falsy(handle: int): bool {
    let t: int = get_type(handle)
    if (t == JSON_NULL) { return true }
    if (t == JSON_BOOL) { return !get_bool(handle) }
    if (t == JSON_NUMBER) { return get_number(handle) == 0.0 }
    if (t == JSON_STRING) { return __builtin_string_length(get_string(handle)) == 0 }
    if (t == JSON_ARRAY) { return array_length(handle) == 0 }
    return false

}
// Check if JSON value is truthy
fn is_truthy(handle: int): bool {
    return !is_falsy(handle)

}
// Convert JSON value to string representation for debugging
fn to_debug_string(handle: int): str {
    if (is_null(handle)) { return "null" }
    if (is_bool(handle)) {
        if (get_bool(handle)) { return "true" }
        return "false"
    }
    if (is_number(handle)) { return __builtin_float_to_string(get_number(handle)) }
    if (is_string(handle)) { return "\"" + get_string(handle) + "\"" }
    return stringify(handle)

}
// ========================================
// HIGH-LEVEL API (Python-style)
// json_encode(dict) -> str
// json_decode(str) -> dict
// ========================================

// External FFI function for JSON encoding via Python
extern fn __ffi_json_dumps(obj: *void) -> *int8

// External FFI function for JSON decoding via Python
extern fn __ffi_json_loads(json_str: *int8) -> *void

// Encode a NoodleCore dict to JSON string
// Uses FFI to Python's json.dumps for robust serialization
fn json_encode(data: *Dict) -> str {
    if data == null {
        return "null"

    }
    // Call FFI function to serialize
    let result_ptr: *int8 = __ffi_json_dumps(data as *void)

    if result_ptr == null {
        return ""

    }
    // Convert C string to Noodle string
    return __builtin_cstr_to_str(result_ptr)

}
// Decode a JSON string to NoodleCore dict
// Uses FFI to Python's json.loads for robust parsing
fn json_decode(json_str: str) -> *Dict {
    if json_str == "" {
        return null

    }
    // Convert Noodle string to C string for FFI
    let cstr: *int8 = __builtin_str_to_cstr(json_str)

    if cstr == null {
        return null

    }
    // Call FFI function to parse
    let result: *void = __ffi_json_loads(cstr)

    // Free the temporary C string
    // __builtin_free: 1-arg free-stub in nc_runtime_builtins.h (4dec, NOO-3455).
    // NIET noodle_free: in de json-TU rendert de eigen free(handle)-definitie,
    // en pointer-as-int64 rendert als (int64_t*)-cast → int-conversion-error.
    __builtin_free(cstr)

    if result == null {
        return null

    }
    return result as *Dict

}
// Encode with pretty printing (indentation)
fn json_encode_pretty(data: *Dict, indent: int) -> str {
    if data == null {
        return "null"

    }
    // For now, use the handle-based approach
    let handle: int = __dict_to_json_handle(data)
    if handle < 0 {
        return ""

    }
    let result: str = stringify_pretty(handle, indent)
    free(handle)
    return result

}
// Decode JSON string, returning default on error
fn json_decode_or_default(json_str: str, default_dict: *Dict) -> *Dict {
    let result: *Dict = json_decode(json_str)
    if result == null {
        return default_dict
    }
    return result

}
// Try to decode JSON, returns true on success
fn json_try_decode(json_str: str, out_dict: **Dict) -> bool {
    let result: *Dict = json_decode(json_str)
    if result == null {
        return false

    }
    // Set output pointer
    out_dict[0] = result
    return true

}
// Validate JSON string without full parsing
fn json_is_valid(json_str: str) -> bool {
    let handle: int = parse(json_str)
    if handle < 0 {
        return false

    }
    free(handle)
    return true

}
// Internal: Convert Dict to JSON handle for handle-based operations
fn __dict_to_json_handle(data: *Dict) -> int {
    let obj: int = create_object()

    if data == null {
        return obj

    }
    // Get all keys from dict
    let keys: [str] = dict_keys(data)
    let count: int = __builtin_array_length_str(keys)

    let i: int = 0
    while i < count {
        let key: str = __builtin_array_get_str(keys, i)
        let val: *void = dict_get(data, key)
        let type_id: int = __builtin_get_type_id(val)

        // Convert value based on type
        if type_id == TYPE_NULL {
            object_set_null(obj, key)
        }
        else if type_id == TYPE_BOOL {
            object_set_bool(obj, key, val as bool)
        }
        else if type_id == TYPE_INT {
            object_set_int(obj, key, val as int)
        }
        else if type_id == TYPE_FLOAT {
            object_set_number(obj, key, val as float)
        }
        else if type_id == TYPE_STRING {
            object_set_string(obj, key, val as str)
        }
        else if type_id == TYPE_DICT {
            let nested: int = __dict_to_json_handle(val as *Dict)
            object_set(obj, key, nested)
        }
        else if type_id == TYPE_LIST {
            let arr: int = __list_to_json_handle(val as *List)
            object_set(obj, key, arr)

        }
        i = i + 1

    }
    return obj

}
// Internal: Convert List to JSON handle
fn __list_to_json_handle(list: *List) -> int {
    let arr: int = create_array()

    if list == null {
        return arr

    }
    let count: int64 = list.length
    let i: int64 = 0

    while i < count {
        let val: *void = list.data[i]
        let type_id: int = __builtin_get_type_id(val)

        if type_id == TYPE_NULL {
            array_push_null(arr)
        }
        else if type_id == TYPE_BOOL {
            array_push_bool(arr, val as bool)
        }
        else if type_id == TYPE_INT {
            array_push_number(arr, __builtin_int_to_float(val as int))
        }
        else if type_id == TYPE_FLOAT {
            array_push_number(arr, val as float)
        }
        else if type_id == TYPE_STRING {
            array_push_string(arr, val as str)
        }
        else if type_id == TYPE_DICT {
            let nested: int = __dict_to_json_handle(val as *Dict)
            array_push(arr, nested)
        }
        else if type_id == TYPE_LIST {
            let nested: int = __list_to_json_handle(val as *List)
            array_push(arr, nested)

        }
        i = i + 1

    }
    return arr
}
