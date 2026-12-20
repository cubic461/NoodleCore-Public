// ini.nc - INI File Parser and Writer
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// INI file handling:
// - Parse INI configuration files
// - Write INI configuration files
// - Support sections, keys, and values
// - Handle comments and line continuations
//
// Usage:
//   use "ini.nc"
//   let config: *Dict = ini_parse_file("config.ini")
//   let db_host: str = ini_get(config, "database", "host")

use "string.nc"
use "collections.nc"
use "memory.nc"
use "file.nc"

// ========================================
// INI TYPES
// ========================================

// INI configuration (Dict of sections, each section is a Dict of key-value pairs)
// Section names are stored with a prefix "section:"
// Keys without section are stored with prefix "global:"

// ========================================
// INI PARSING
// ========================================

// Parse INI file
fn ini_parse_file(path: str): *Dict {
    let content: str = file_read(path)
    if content == null {
        return null
    }
    
    return ini_parse(content)
}

// Parse INI string
fn ini_parse(content: str): *Dict {
    if content == null {
        return null
    }
    
    let config: *Dict = dict_new()
    if config == null {
        return null
    }
    
    let current_section: str = ""
    let lines: *List = string_split(content, "\n")
    
    if lines == null {
        dict_free(config)
        return null
    }
    
    let i: int64 = 0
    while i < list_len(lines) {
        let line: str = list_get(lines, i) as str
        line = string_trim(line)
        
        // Skip empty lines and comments
        if string_len(line) == 0 || string_starts_with(line, "#") || string_starts_with(line, ";") {
            i = i + 1
            continue
        }
        
        // Section header
        if string_starts_with(line, "[") && string_ends_with(line, "]") {
            current_section = string_substring(line, 1, string_len(line) - 1)
            current_section = string_trim(current_section)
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
            
            // Remove quotes from value
            if string_len(value) >= 2 {
                if (string_starts_with(value, "\"") && string_ends_with(value, "\"")) ||
                   (string_starts_with(value, "'") && string_ends_with(value, "'")) {
                    value = string_substring(value, 1, string_len(value) - 1)
                }
            }
            
            // Store with section prefix
            let full_key: str = ""
            if string_len(current_section) > 0 {
                full_key = string_concat(current_section, ":")
                full_key = string_concat(full_key, key)
            } else {
                full_key = string_concat("global:", key)
            }
            
            dict_put(config, full_key as *void, value as *void)
        }
        
        i = i + 1
    }
    
    list_free(lines)
    return config
}

// ========================================
// INI ACCESS
// ========================================

// Get value from INI config
fn ini_get(config: *Dict, section: str, key: str): str {
    if config == null {
        return ""
    }
    
    let full_key: str = ""
    if section != null && string_len(section) > 0 {
        full_key = string_concat(section, ":")
        full_key = string_concat(full_key, key)
    } else {
        full_key = string_concat("global:", key)
    }
    
    return dict_get(config, full_key as *void) as str
}

// Get value with default
fn ini_get_or_default(config: *Dict, section: str, key: str, default_value: str): str {
    let value: str = ini_get(config, section, key)
    if value == null || string_len(value) == 0 {
        return default_value
    }
    return value
}

// Get value as integer
fn ini_get_int(config: *Dict, section: str, key: str, default_value: int64): int64 {
    let value: str = ini_get(config, section, key)
    if value == null || string_len(value) == 0 {
        return default_value
    }
    return string_to_int64(value)
}

// Get value as boolean
fn ini_get_bool(config: *Dict, section: str, key: str, default_value: bool): bool {
    let value: str = ini_get(config, section, key)
    if value == null || string_len(value) == 0 {
        return default_value
    }
    
    let lower: str = string_to_lower(value)
    return string_equals(lower, "true") || string_equals(lower, "1") || string_equals(lower, "yes") || string_equals(lower, "on")
}

// Get value as float
fn ini_get_float(config: *Dict, section: str, key: str, default_value: float): float {
    let value: str = ini_get(config, section, key)
    if value == null || string_len(value) == 0 {
        return default_value
    }
    return string_to_float(value)
}

// Check if key exists
fn ini_has(config: *Dict, section: str, key: str): bool {
    if config == null {
        return false
    }
    
    let full_key: str = ""
    if section != null && string_len(section) > 0 {
        full_key = string_concat(section, ":")
        full_key = string_concat(full_key, key)
    } else {
        full_key = string_concat("global:", key)
    }
    
    return dict_contains(config, full_key as *void)
}

// Get all section names
fn ini_sections(config: *Dict): *List {
    if config == null {
        return null
    }
    
    let sections: *List = list_new(8)
    if sections == null {
        return null
    }
    
    let keys: *List = dict_keys(config)
    if keys == null {
        return sections
    }
    
    let i: int64 = 0
    while i < list_len(keys) {
        let key: str = list_get(keys, i) as str
        let colon_pos: int64 = string_find(key, ":")
        
        if colon_pos > 0 {
            let section: str = string_substring(key, 0, colon_pos)
            
            // Skip "global" section
            if !string_equals(section, "global") {
                // Check if already in list
                if !list_contains(sections, section as *void) {
                    list_append(sections, section as *void)
                }
            }
        }
        
        i = i + 1
    }
    
    list_free(keys)
    return sections
}

// Get all keys in section
fn ini_keys(config: *Dict, section: str): *List {
    if config == null {
        return null
    }
    
    let keys: *List = list_new(8)
    if keys == null {
        return null
    }
    
    let prefix: str = ""
    if section != null && string_len(section) > 0 {
        prefix = string_concat(section, ":")
    } else {
        prefix = "global:"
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
            list_append(keys, local_key as *void)
        }
        
        i = i + 1
    }
    
    list_free(all_keys)
    return keys
}

// ========================================
// INI WRITING
// ========================================

// Set value in INI config
fn ini_set(config: *Dict, section: str, key: str, value: str): bool {
    if config == null {
        return false
    }
    
    let full_key: str = ""
    if section != null && string_len(section) > 0 {
        full_key = string_concat(section, ":")
        full_key = string_concat(full_key, key)
    } else {
        full_key = string_concat("global:", key)
    }
    
    return dict_put(config, full_key as *void, value as *void)
}

// Remove key from INI config
fn ini_remove(config: *Dict, section: str, key: str): bool {
    if config == null {
        return false
    }
    
    let full_key: str = ""
    if section != null && string_len(section) > 0 {
        full_key = string_concat(section, ":")
        full_key = string_concat(full_key, key)
    } else {
        full_key = string_concat("global:", key)
    }
    
    return dict_remove(config, full_key as *void) != null
}

// Serialize INI config to string
fn ini_serialize(config: *Dict): str {
    if config == null {
        return ""
    }
    
    let result: str = ""
    let sections: *List = ini_sections(config)
    
    // Write global keys first
    let global_keys: *List = ini_keys(config, "")
    if global_keys != null && list_len(global_keys) > 0 {
        let i: int64 = 0
        while i < list_len(global_keys) {
            let key: str = list_get(global_keys, i) as str
            let value: str = ini_get(config, "", key)
            result = string_concat(result, key)
            result = string_concat(result, " = ")
            result = string_concat(result, value)
            result = string_concat(result, "\n")
            i = i + 1
        }
        result = string_concat(result, "\n")
    }
    
    // Write sections
    if sections != null {
        let i: int64 = 0
        while i < list_len(sections) {
            let section: str = list_get(sections, i) as str
            
            // Write section header
            result = string_concat(result, "[")
            result = string_concat(result, section)
            result = string_concat(result, "]\n")
            
            // Write keys in section
            let keys: *List = ini_keys(config, section)
            if keys != null {
                let j: int64 = 0
                while j < list_len(keys) {
                    let key: str = list_get(keys, j) as str
                    let value: str = ini_get(config, section, key)
                    result = string_concat(result, key)
                    result = string_concat(result, " = ")
                    result = string_concat(result, value)
                    result = string_concat(result, "\n")
                    j = j + 1
                }
            }
            
            result = string_concat(result, "\n")
            i = i + 1
        }
    }
    
    if global_keys != null {
        list_free(global_keys)
    }
    if sections != null {
        list_free(sections)
    }
    
    return result
}

// Write INI config to file
fn ini_write_file(config: *Dict, path: str): bool {
    if config == null || path == null {
        return false
    }
    
    let content: str = ini_serialize(config)
    return file_write(path, content)
}

// ========================================
// HELPER FUNCTIONS
// ========================================

// Read file content
fn file_read(path: str): str {
    // Built-in function
    return __builtin_file_read_all(path)
}

// Write file content
pub fn file_write(path: str, content: str): bool {
    // Built-in function
    return __builtin_file_write(path, content)
}

// String to int64
fn string_to_int64(s: str): int64 {
    if s == null || string_len(s) == 0 {
        return 0
    }
    
    let result: int64 = 0
    let negative: bool = false
    let i: int64 = 0
    
    s = string_trim(s)
    
    if string_char_at(s, 0) == "-" {
        negative = true
        i = 1
    } else if string_char_at(s, 0) == "+" {
        i = 1
    }
    
    while i < string_len(s) {
        let char: str = string_char_at(s, i)
        if char >= "0" && char <= "9" {
            result = result * 10 + (string_char_code(char) - string_char_code("0"))
        } else {
            break
        }
        i = i + 1
    }
    
    if negative {
        result = 0 - result
    }
    
    return result
}

// String to float
fn string_to_float(s: str): float {
    if s == null || string_len(s) == 0 {
        return 0.0
    }
    
    // Built-in function
    return __builtin_string_to_float(s)
}

// Get character code
fn string_char_code(char: str): int64 {
    // Built-in function
    return __builtin_char_code(char)
}
