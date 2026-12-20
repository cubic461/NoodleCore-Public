// toml.nc - TOML File Parser and Writer
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// TOML (Tom's Obvious Minimal Language) file handling:
// - Parse TOML configuration files
// - Write TOML configuration files
// - Support tables, arrays, strings, numbers, booleans, dates
//
// Usage:
//   use "toml.nc"
//   let config: *Dict = toml_parse_file("config.toml")
//   let db_host: str = toml_get(config, "database.host")

use "string.nc"
use "collections.nc"
use "memory.nc"
use "file.nc"

use "time.nc"

// ========================================
// TOML VALUE TYPES
// ========================================

type TOMLValue = struct {
    type: int64,        // 0=string, 1=int, 2=float, 3=bool, 4=table, 5=array, 6=datetime
    // 7=date, 8=time
    value: *void,        // Pointer to actual value
    gc_obj: *GCObject     // GC tracking
}

 // ========================================
// TOML PARSING
// ========================================

// Parse TOML file
fn toml_parse_file(path: str): *Dict {
    let content: str = file_read(path)
    if content == null {
        return null
    }
    
    return toml_parse(content)
}

// Parse TOML string
pub fn toml_parse(content: str): *Dict {
    if content == null {
        return null
    }
    
    let result: *Dict = dict_new()
    if result == null {
        return null
    }
    
    let lines: *List = string_split(content, "\n")
    if lines == null {
        dict_free(result)
        return null
    }
    
    let current_table: str = ""
    let i: int64 = 0
    
    while i < list_len(lines) {
        let line: str = list_get(lines, i) as str
        line = string_trim(line)
        
        // Skip empty lines and comments
        if string_len(line) == 0 || string_starts_with(line, "#") {
            i = i + 1
            continue
        }
        
        // Table header
        if string_starts_with(line, "[[") {
            // Extract table name
            let end_bracket: int64 = string_find_from(line, "]]", 0)
            if end_bracket > 2 {
                current_table = string_substring(line, 2, end_bracket)
                current_table = string_trim(current_table)
            }
            i = i + 1
            continue
        }
        
        // Section header
        if string_starts_with(line, "[") && string_ends_with(line, "]") {
            current_table = string_substring(line, 1, string_len(line) - 1)
            current_table = string_trim(current_table)
            current_table = string_concat(current_table, ".")
            i = i + 1
            continue
        }
        
        // Key-value pair
        let eq_pos: int64 = string_find(line, "=")
        if eq_pos > 0 {
            let key: str = string_substring(line, 0, eq_pos)
            let value: str = string_substring(line, eq_pos + 1, string_len(line))
            
            key = string_trim(key)
            value = string_trim(value)
            
            // Parse value
            let parsed_value: *TOMLValue = toml_parse_value(value)
            
            // Store with table prefix if in table
            if string_len(current_table) > 0 {
                key = string_concat(current_table, key)
            }
            
            dict_put(result, key as *void, parsed_value as *void)
        }
        
        // Array element (single line array)
        let bracket_pos: int64 = string_find(line, "[")
        if bracket_pos > 0 && !string_ends_with(line, "]") {
            let key: str = string_substring(line, 0, bracket_pos)
            let array_content: str = string_substring(line, bracket_pos + 1, string_len(line) - 1)
            
            key = string_trim(key)
            
            // Parse array
            let array: *List = toml_parse_inline_array(array_content)
            if array != null {
                let toml_val: *TOMLValue = alloc(24) as *TOMLValue
                toml_val.type = 5  // array type
                toml_val.value = array as *void
                
                if string_len(current_table) > 0 {
                    key = string_concat(current_table, key)
                }
                
                dict_put(result, key as *void, toml_val as *void)
            }
        }
        
        i = i + 1
    }
    
    list_free(lines)
    return result
}

// Parse TOML value
fn toml_parse_value(value: str): *TOMLValue {
    let result: *TOMLValue = alloc(24) as *TOMLValue
    if result == null {
        return null
    }
    
    // Check for string
    if string_len(value) >= 2 && (
        (string_starts_with(value, "\"") && string_ends_with(value, "\"")) ||
        (string_starts_with(value, "'") && string_ends_with(value, "'"))
        (string_starts_with(value, "\"\"\"") && string_ends_with(value, "\"\"\""))
    ) {
        result.type = 0  // string type
        let str_val: str = string_substring(value, 1, string_len(value) - 1)
        result.value = str_val as *void
        return result
    }
    
    // Check for boolean
    let lower: str = string_to_lower(value)
    if string_equals(lower, "true") {
        result.type = 3  // bool type
        result.value = true as *void
        return result
    }
    if string_equals(lower, "false") {
        result.type = 3
        result.value = false as *void
        return result
    }
    
    // Check for integer
    if toml_is_integer(value) {
        result.type = 1  // int type
        result.value = string_to_int64(value) as *void
        return result
    }
    
    // Check for float
    if toml_is_float(value) {
        result.type = 2  // float type
        result.value = string_to_float(value) as *void
        return result
    }
    
    // Check for date
    if toml_is_date(value) {
        result.type = 7  // date type
        result.value = value as *void
        return result
    }
    
    // Check for time
    if toml_is_time(value) {
        result.type = 8  // time type
        result.value = value as *void
        return result
    }
    
    // Check for datetime
    if toml_is_datetime(value) {
        result.type = 6  // datetime type
        result.value = value as *void
        return result
    }
    
    // Default to string
    result.type = 0
    result.value = value as *void
    return result
}

// Parse inline array
fn toml_parse_inline_array(content: str): *List {
    let result: *List = list_new(8)
    if result == null {
        return null
    }
    
    content = string_trim(content)
    
    // Split by comma, respect strings
    let current: str = ""
    let in_string: bool = false
    let string_char: str = ""
    let i: int64 = 0
    
    while i < string_len(content) {
        let char: str = string_char_at(content, i)
        
        if !in_string && (char == "\"" || char == "'") {
            in_string = true
            string_char = char
            current = string_concat(current, char)
        } else if in_string && char == string_char {
            in_string = false
            current = string_concat(current, char)
        } else if in_string {
            current = string_concat(current, char)
        } else if char == "," {
            // Add current element
            current = string_trim(current)
            if string_len(current) > 0 {
                list_append(result, current as *void)
            }
            current = ""
        } else {
            current = string_concat(current, char)
        }
        
        i = i + 1
    }
    
    // Add last element
    current = string_trim(current)
    if string_len(current) > 0 {
        list_append(result, current as *void)
    }
    
    return result
}

// ========================================
// VALUE TYPE CHECKS
// ========================================

fn toml_is_integer(s: str): bool {
    if s == null || string_len(s) == 0 {
        return false
    }
    
    let i: int64 = 0
    if string_char_at(s, 0) == "-" || string_char_at(s, 0) == "+" {
        i = 1
    }
    
    while i < string_len(s) {
        let char: str = string_char_at(s, i)
        if char < "0" || char > "9" {
            return false
        }
        i = i + 1
    }
    
    return true
}

fn toml_is_float(s: str): bool {
    if s == null || string_len(s) == 0 {
        return false
    }
    
    let has_dot: bool = false
    let i: int64 = 0
    
    if string_char_at(s, 0) == "-" || string_char_at(s, 0) == "+" {
        i = 1
    }
    
    while i < string_len(s) {
        let char: str = string_char_at(s, i)
        if char == "." {
            if has_dot {
                return false
            }
            has_dot = true
        } else if char < "0" || char > "9" {
            return false
        }
        i = i + 1
    }
    
    return has_dot
}

fn toml_is_date(s: str): bool {
    // Format: YYYY-MM-DD
    if string_len(s) != 10 {
        return false
    }
    
    return string_char_at(s, 4) == "-" && string_char_at(s, 7) == "-"
}

fn toml_is_time(s: str): bool {
    // Format: HH:MM:SS or HH:MM:SS.sss
    let colon_pos: int64 = string_find(s, ":")
    if colon_pos != 2 {
        return false
    }
    
    let second_colon: int64 = string_find_from(s, ":", colon_pos + 1)
    return second_colon == 5
}

fn toml_is_datetime(s: str): bool {
    // Format: YYYY-MM-DDTHH:MM:SS or with space
    let t_pos: int64 = string_find(s, "T")
    if t_pos == 10 {
        return toml_is_date(string_substring(s, 0, 10)) && toml_is_time(string_substring(s, 11, string_len(s)))
    }
    
    let space_pos: int64 = string_find(s, " ")
    if space_pos == 10 {
        return toml_is_date(string_substring(s, 0, 10)) && toml_is_time(string_substring(s, 11, string_len(s)))
    }
    
    return false
}

// ========================================
// TOML ACCESS
// ========================================

// Get string value
fn toml_get(config: *Dict, key: str): str {
    if config == null || key == null {
        return ""
    }
    
    let toml_val: *TOMLValue = dict_get(config, key as *void) as *TOMLValue
    if toml_val == null {
        return ""
    }
    
    if toml_val.type == 0 {
        return toml_val.value as str
    }
    
    return toml_serialize_value(toml_val)
}

// Get string with default
fn toml_get_or_default(config: *Dict, key: str, default_value: str): str {
    let value: str = toml_get(config, key)
    if value == null || string_len(value) == 0 {
        return default_value
    }
    return value
}

// Get integer value
pub fn toml_get_int(config: *Dict, key: str, default_value: int64): int64 {
    if config == null || key == null {
        return default_value
    }
    
    let toml_val: *TOMLValue = dict_get(config, key as *void) as *TOMLValue
    if toml_val == null {
        return default_value
    }
    
    if toml_val.type == 1 {
        return toml_val.value as int64
    }
    
    return default_value
}

// Get float value
pub fn toml_get_float(config: *Dict, key: str, default_value: float): float {
    if config == null || key == null {
        return default_value
    }
    
    let toml_val: *TOMLValue = dict_get(config, key as *void) as *TOMLValue
    if toml_val == null {
        return default_value
    }
    
    if toml_val.type == 2 {
        return toml_val.value as float
    }
    
    return default_value
}

// Get boolean value
pub fn toml_get_bool(config: *Dict, key: str, default_value: bool): bool {
    if config == null || key == null {
        return default_value
    }
    
    let toml_val: *TOMLValue = dict_get(config, key as *void) as *TOMLValue
    if toml_val == null {
        return default_value
    }
    
    if toml_val.type == 3 {
        return toml_val.value as bool
    }
    
    return default_value
}

// Get array value
pub fn toml_get_array(config: *Dict, key: str): *List {
    if config == null || key == null {
        return null
    }
    
    let toml_val: *TOMLValue = dict_get(config, key as *void) as *TOMLValue
    if toml_val == null || toml_val.type != 5 {
        return null
    }
    
    return toml_val.value as *List
}

// Get table (section) keys
fn toml_get_table_keys(config: *Dict, table: str): *List {
    if config == null || table == null {
        return null
    }
    
    let prefix: str = string_concat(table, ".")
    let keys: *List = list_new(8)
    
    if keys == null {
        return null
    }
    
    let all_keys: *List = dict_keys(config)
    if all_keys == null {
        return keys
    }
    
    let i: int64 = 0
    while i < list_len(all_keys) {
        let key: str = list_get(all_keys, i) as str
        if string_starts_with(key, prefix) {
            let local_key: str = string_substring(key, string_len(prefix), string_len(key))
            // Only add direct children (no more dots)
            if string_find(local_key, ".") < 0 {
                list_append(keys, local_key as *void)
            }
        }
        i = i + 1
    }
    
    list_free(all_keys)
    return keys
}

// ========================================
// TOML SERIALIZATION
// ========================================

// Serialize TOML value to string
fn toml_serialize_value(val: *TOMLValue): str {
    if val == null {
        return ""
    }
    
    if val.type == 0 {
        // String - quote it
        return string_concat("\"", string_concat(val.value as str, "\""))
    }
    if val.type == 1 {
        return int64_to_string(val.value as int64)
    }
    if val.type == 2 {
        return float_to_string(val.value as float)
    }
    if val.type == 3 {
        return if val.value as bool { "true" } else { "false" }
    }
    if val.type == 5 {
        return toml_serialize_array(val.value as *List)
    }
    
    return val.value as str
}

// Serialize array
fn toml_serialize_array(arr: *List): str {
    if arr == null {
        return "[]"
    }
    
    let result: str = "["
    let i: int64 = 0
    
    while i < list_len(arr) {
        if i > 0 {
            result = string_concat(result, ", ")
        }
        let elem: *void = list_get(arr, i)
        result = string_concat(result, elem as str)
        i = i + 1
    }
    
    result = string_concat(result, "]")
    return result
}

// Int64 to string
fn int64_to_string(value: int64): str {
    if value == 0 {
        return "0"
    }
    
    let negative: bool = value < 0
    if negative {
        value = 0 - value
    }
    
    let result: str = ""
    while value > 0 {
        let digit: int64 = value % 10
        result = string_concat(string_char_at("0123456789", digit), result)
        value = value / 10
    }
    
    if negative {
        result = string_concat("-", result)
    }
    
    return result
}

// Float to string
pub fn float_to_string(value: float): str {
    return __builtin_float_to_string(value)
}

// ========================================
// HELPER FUNCTIONS
// ========================================

fn file_read(path: str): str {
    return __builtin_file_read_all(path)
}

fn string_find_from(s: str, substr: str, start: int64): int64 {
    if s == null || substr == null {
        return -1
    }
    
    let len: int64 = string_len(s)
    let sublen: int64 = string_len(substr)
    
    if start < 0 || start >= len {
        return -1
    }
    
    let i: int64 = start
    while i <= len - sublen {
        let match: bool = true
        let j: int64 = 0
        while j < sublen {
            if string_char_at(s, i + j) != string_char_at(substr, j) {
                match = false
                break
            }
            j = j + 1
        }
        
        if match {
            return i
        }
        i = i + 1
    }
    
    return -1
}
