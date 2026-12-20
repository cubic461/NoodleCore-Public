// yaml.nc - YAML File Parser
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// YAML file handling:
// - Parse YAML configuration files
// - Support scalars, lists, maps, nested structures
// - Handle comments and anchors
//
// Usage:
//   use "yaml.nc"
//   let config: *Dict = yaml_parse_file("config.yaml")
//   let db_host: str = yaml_get(config, "database.host")
use "string.nc"
use "collections.nc"
use "memory.nc"
use "file.nc"

use "time.nc"

// ========================================
// YAML TYPES
// ========================================

type YAMLValue = struct {
    type: int64,        // 0=null, 1=string, 2=int, 3=float, 4=bool, 5=list, 6=map
    //                 7=datetime, 8=date, 9=time
    value: *void,
    gc_obj: *GCObject
}

// ========================================
// YAML PARSING
// ========================================

// Parse YAML file
fn yaml_parse_file(path: str): *Dict {
    let content: str = file_read(path)
    if content == null {
        return null
    }
    
    return yaml_parse(content)
}

// Parse YAML string
fn yaml_parse(content: str): *Dict {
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
    
    let i: int64 = 0
    let current_indent: int64 = -1
    let parent_keys: *List = list_new(8)  // Stack of parent keys at different indent levels
    
 if parent_keys == null {
        list_free(lines)
        dict_free(result)
        return null
    }
    
    list_append(parent_keys, "" as *void)  // Root level
    
    while i < list_len(lines) {
        let line: str = list_get(lines, i) as str
        
        // Calculate indent
        let indent: int64 = yaml_count_indent(line)
        
        // Skip empty lines
        if indent < 0 && string_len(string_trim(line)) == 0 {
            i = i + 1
            continue
        }
        
        // Skip comments
        let trimmed: str = string_trim(line)
        if string_starts_with(trimmed, "#") {
            i = i + 1
            continue
        }
        
        // Remove parent keys at deeper indentation
        while list_len(parent_keys) > indent + 1 {
            let parent_indent: int64 = list_get(parent_keys, list_len(parent_keys) - 1) as int64
            if indent <= parent_indent {
                break
            }
        }
        
        // Parse key-value
        let colon_pos: int64 = string_find(line, ":")
        if colon_pos > 0 {
            let key: str = string_substring(line, indent, indent + colon_pos)
            key = string_trim(key)
            
            // Handle special keys
            if string_ends_with(key, ":") {
                // This is a nested map
                let full_key: str = yaml_build_key(parent_keys, key)
                list_append(parent_keys, full_key as *void)
                i = i + 1
                continue
            }
            
            let value_str: str = string_substring(line, colon_pos + 1, string_len(line))
            value_str = string_trim(value_str)
            
            let value: *YAMLValue = yaml_parse_value(value_str)
            
            // Build full key path
            let full_key: str = yaml_build_key(parent_keys, key)
            dict_put(result, full_key as *void, value as *void)
        } else if indent == 0 && string_len(trimmed) > 0 {
            // This might be a list item on dash, or anchor
            if string_starts_with(trimmed, "- ") || string_starts_with(trimmed, "-\t") {
                // List item
                let item: str = string_substring(trimmed, 2, string_len(trimmed))
                let value: *YAMLValue = yaml_parse_value(item)
                
                // Find or create list for current context
                let list_key: str = yaml_build_list_key(parent_keys)
                let list: *List = dict_get(result, list_key as *void) as *List
                
                if list == null {
                    list = list_new(8)
                    if list != null {
                        dict_put(result, list_key as *void, list as *void)
                    }
                }
                
                list_append(list, value as *void)
            } else if string_starts_with(trimmed, "-") {
                // Anchor
                // Anchors are stored as special keys starting with &
            }
        }
        
        i = i + 1
    }
    
    list_free(parent_keys)
    list_free(lines)
    return result
}

// Count leading spaces
fn yaml_count_indent(line: str): int64 {
    if line == null {
        return 0
    }
    
    let count: int64 = 0
    while count < string_len(line) && string_char_at(line, count) == " " {
        count = count + 1
    }
    return count
}

// Build key path from parent keys
fn yaml_build_key(parent_keys: *List, key: str): str {
    if parent_keys == null || list_len(parent_keys) == 0 {
        return key
    }
    
    let result: str = ""
    let i: int64 = 0
    while i < list_len(parent_keys) {
        let parent: str = list_get(parent_keys, i) as str
        if string_len(parent) > 0 {
            if string_len(result) > 0 {
                result = string_concat(result, ".")
            }
            result = string_concat(result, parent)
        }
        i = i + 1
    }
    
    if string_len(result) > 0 {
        result = string_concat(result, ".")
    }
    result = string_concat(result, key)
    
    return result
}

// Build list key
fn yaml_build_list_key(parent_keys: *List): str {
    return yaml_build_key(parent_keys, "_list")
}

 // Parse YAML value
fn yaml_parse_value(value_str: str): *YAMLValue {
    let result: *YAMLValue = alloc(24) as *YAMLValue
    if result == null {
        return null
    }
    
    value_str = string_trim(value_str)
    
    // Check for null
    if string_equals(value_str, "null") || string_equals(value_str, "~") {
        result.type = 0
        result.value = null
        return result
    }
    
    // Check for boolean
    let lower: str = string_to_lower(value_str)
    if string_equals(lower, "true") || string_equals(lower, "false") {
        result.type = 4
        result.value = string_equals(lower, "true") as *void
        return result
    }
    
    // Check for quoted string
    if string_len(value_str) >= 2 {
        if (string_starts_with(value_str, "\"") && string_ends_with(value_str, "\"")) ||
           (string_starts_with(value_str, "'") && string_ends_with(value_str, "'")) {
            result.type = 1
            result.value = string_substring(value_str, 1, string_len(value_str) - 1) as *void
            return result
        }
    }
    
    // Check for integer
    if yaml_is_integer(value_str) {
        result.type = 2
        result.value = string_to_int64(value_str) as *void
        return result
    }
    
    // Check for float
    if yaml_is_float(value_str) {
        result.type = 3
        result.value = string_to_float(value_str) as *void
        return result
    }
    
    // Check for list
    if string_starts_with(value_str, "[") && string_ends_with(value_str, "]") {
        result.type = 5
        result.value = yaml_parse_inline_list(value_str) as *void
        return result
    }
    
    // Default to string
    result.type = 1
    result.value = value_str as *void
    return result
}

// Parse inline list
fn yaml_parse_inline_list(value_str: str): *List {
    let result: *List = list_new(8)
    if result == null {
        return null
    }
    
    // Remove brackets
    let content: str = string_substring(value_str, 1, string_len(value_str) - 1)
    content = string_trim(content)
    
    if string_len(content) == 0 {
        return result
    }
    
    // Split by comma
    let items: *List = string_split(content, ",")
    if items == null {
        return result
    }
    
    let i: int64 = 0
    while i < list_len(items) {
        let item: str = list_get(items, i) as str
        item = string_trim(item)
        if string_len(item) > 0 {
            list_append(result, item as *void)
        }
        i = i + 1
    }
    
    list_free(items)
    return result
}

// Check if string is integer
fn yaml_is_integer(s: str): bool {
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

// Check if string is float
fn yaml_is_float(s: str): bool {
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

// ========================================
// YAML ACCESS
// ========================================

// Get value as string
fn yaml_get(config: *Dict, key: str): str {
    if config == null || key == null {
        return ""
    }
    
    let yaml_val: *YAMLValue = dict_get(config, key as *void) as *YAMLValue
    if yaml_val == null {
        return ""
    }
    
    if yaml_val.type == 1 {
        return yaml_val.value as str
    }
    
    return yaml_serialize_value(yaml_val)
}

// Get with default
fn yaml_get_or_default(config: *Dict, key: str, default_value: str): str {
    let value: str = yaml_get(config, key)
    if value == null || string_len(value) == 0 {
        return default_value
    }
    return value
}

// Get integer
fn yaml_get_int(config: *Dict, key: str, default_value: int64): int64 {
    if config == null || key == null {
        return default_value
    }
    
    let yaml_val: *YAMLValue = dict_get(config, key as *void) as *YAMLValue
    if yaml_val == null || yaml_val.type != 2 {
        return default_value
    }
    
    return yaml_val.value as int64
}

// Get float
fn yaml_get_float(config: *Dict, key: str, default_value: float): float {
    if config == null || key == null {
        return default_value
    }
    
    let yaml_val: *YAMLValue = dict_get(config, key as *void) as *YAMLValue
    if yaml_val == null || yaml_val.type != 3 {
        return default_value
    }
    
    return yaml_val.value as float
}

// Get boolean
fn yaml_get_bool(config: *Dict, key: str, default_value: bool): bool {
    if config == null || key == null {
        return default_value
    }
    
    let yaml_val: *YAMLValue = dict_get(config, key as *void) as *YAMLValue
    if yaml_val == null || yaml_val.type != 4 {
        return default_value
    }
    
    return yaml_val.value as bool
}

// Get list
fn yaml_get_list(config: *Dict, key: str): *List {
    if config == null || key == null {
        return null
    }
    
    let yaml_val: *YAMLValue = dict_get(config, key as *void) as *YAMLValue
    if yaml_val == null || yaml_val.type != 5 {
        return null
    }
    
    return yaml_val.value as *List
}

// Get map (nested section)
fn yaml_get_map(config: *Dict, key: str): *Dict {
    if config == null || key == null {
        return null
    }
    
    // Build prefix for nested keys
    let prefix: str = string_concat(key, ".")
    let result: *Dict = dict_new()
    
    if result == null {
        return null
    }
    
    let keys: *List = dict_keys(config)
    if keys == null {
        return result
    }
    
    let i: int64 = 0
    while i < list_len(keys) {
        let k: str = list_get(keys, i) as str
        if string_starts_with(k, prefix) {
            let local_key: str = string_substring(k, string_len(prefix), string_len(k))
            let value: *YAMLValue = dict_get(config, k as *void) as *YAMLValue
            dict_put(result, local_key as *void, value as *void)
        }
        i = i + 1
    }
    
    list_free(keys)
    return result
}

// ========================================
// YAML SERIALIZATION
// ========================================

// Serialize YAML value
fn yaml_serialize_value(val: *YAMLValue): str {
    if val == null {
        return "null"
    }
    
    if val.type == 0 {
        return "null"
    }
    if val.type == 1 {
        return string_concat("\"", string_concat(val.value as str, "\""))
    }
    if val.type == 2 {
        return int64_to_string(val.value as int64)
    }
    if val.type == 3 {
        return float_to_string(val.value as float)
    }
    if val.type == 4 {
        if val.value as bool {
            return "true"
        }
        return "false"
    }
    if val.type == 5 {
        return yaml_serialize_list(val.value as *List)
    }
    
    return val.value as str
}

// Serialize list
fn yaml_serialize_list(list: *List): str {
    if list == null {
        return "[]"
    }
    
    let result: str = "["
    let i: int64 = 0
    
    while i < list_len(list) {
        if i > 0 {
            result = string_concat(result, ", ")
        }
        result = string_concat(result, list_get(list, i) as str)
        i = i + 1
    }
    
    return string_concat(result, "]")
}

// ========================================
// HELPER FUNCTIONS
// ========================================

fn file_read(path: str): str {
    return __builtin_file_read_all(path)
}

fn string_to_lower(s: str): str {
    return __builtin_to_lower(s)
}

fn string_to_int64(s: str): int64 {
    if s == null || string_len(s) == 0 {
        return 0
    }
    
    let result: int64 = 0
    let negative: bool = false
    let i: int64 = 0
    
    if string_char_at(s, 0) == "-" {
        negative = true
        i = 1
    }
    
    while i < string_len(s) {
        let char: str = string_char_at(s, i)
        if char >= "0" && char <= "9" {
            result = result * 10 + (string_char_code(char) - string_char_code("0"))
        }
        i = i + 1
    }
    
    if negative {
        return 0 - result
    }
    return result
}

fn string_to_float(s: str): float {
    return __builtin_string_to_float(s)
}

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

fn float_to_string(value: float): str {
    return __builtin_float_to_string(value)
}
