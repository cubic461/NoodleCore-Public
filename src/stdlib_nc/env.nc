// env.nc - Environment Variable Access
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Environment variable utilities:
// - Get/set environment variables
// - Parse environment values to types
// - Load .env files
//
// Usage:
//   use "env.nc"
//   let home: str = env_get("HOME")
//   let debug: bool = env_get_bool("DEBUG", false)

use "string.nc"
use "collections.nc"
use "memory.nc"
use "file.nc"

// ========================================
// ENVIRONMENT VARIABLE ACCESS
// ========================================

// Get environment variable as string
pub fn env_get(key: str): str {
    if key == null {
        return ""
    }
    
    // Built-in function - implemented in runtime
    return __builtin_env_get(key)
}

// Get environment variable with default value
fn env_get_or_default(key: str, default: str): str {
    let value: str = env_get(key)
    
    if value == null || string_len(value) == 0 {
        return default
    }
    
    return value
}

// Set environment variable
pub fn env_set(key: str, value: str): bool {
    if key == null {
        return false
    }
    
    // Built-in function - implemented in runtime
    return __builtin_env_set(key, value)
}

// Unset environment variable
pub fn env_unset(key: str): bool {
    if key == null {
        return false
    }
    
    return __builtin_env_set(key, null)
}

// Check if environment variable exists
fn env_has(key: str): bool {
    if key == null {
        return false
    }
    
    let value: str = env_get(key)
    return value != null && string_len(value) > 0
}

// ========================================
// TYPED ACCESS
// ========================================

// Get environment variable as boolean
fn env_get_bool(key: str, default: bool): bool {
    let value: str = env_get(key)
    
    if value == null || string_len(value) == 0 {
        return default
    }
    
    let lower: str = string_to_lower(value)
    
    if lower == "true" || lower == "1" || lower == "yes" || lower == "on" {
        return true
    }
    
    if lower == "false" || lower == "0" || lower == "no" || lower == "off" {
        return false
    }
    
    return default
}

// Get environment variable as integer
fn env_get_int(key: str, default: int64): int64 {
    let value: str = env_get(key)
    
    if value == null || string_len(value) == 0 {
        return default
    }
    
    return string_to_int64(value)
}

// Get environment variable as float
fn env_get_float(key: str, default: float): float {
    let value: str = env_get(key)
    
    if value == null || string_len(value) == 0 {
        return default
    }
    
    return string_to_float(value)
}

// Get environment variable as list (comma-separated)
fn env_get_list(key: str, separator: str): *List {
    let value: str = env_get(key)
    
    if value == null || string_len(value) == 0 {
        return list_new(8)
    }
    
    return string_split(value, separator)
}

// ========================================
// ENV FILE LOADING (.env)
// ========================================

// Load environment variables from .env file
fn env_load_file(path: str): *List {
    if path == null {
        return null
    }
    
    let content: str = file_read(path)
    if content == null {
        return null
    }
    
    return env_parse(content)
}

// Load .env from current directory
fn env_load(): *List {
    return env_load_file(".env")
}

// Parse environment file content
fn env_parse(content: str): *List {
    if content == null {
        return null
    }
    
    let loaded: *List = list_new(8)
    if loaded == null {
        return null
    }
    
    let lines: *List = string_split(content, "\n")
    if lines == null {
        return loaded
    }
    
    let i: int64 = 0
    while i < list_len(lines) {
        let line: str = list_get(lines, i) as str
        
        // Skip empty lines and comments
        line = string_trim(line)
        if string_len(line) == 0 || string_starts_with(line, "#") {
            i = i + 1
            continue
        }
        
        // Parse KEY=VALUE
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
            
            // Set environment variable
            env_set(key, value)
            list_append(loaded, key as *void)
        }
        
        i = i + 1
    }
    
    return loaded
}

// ========================================
// ENVIRONMENT DUMP
// ========================================

// Get all environment variables as dict
pub fn env_all(): *Dict {
    // Built-in function - returns all env vars as dict
    return __builtin_env_all()
}

// Get all environment variable names
fn env_keys(): *List {
    let all: *Dict = env_all()
    if all == null {
        return list_new(8)
    }
    return dict_keys(all)
}

// Dump environment to string (for debugging)
fn env_dump(): str {
    let keys: *List = env_keys()
    if keys == null || list_len(keys) == 0 {
        return ""
    }
    
    let result: str = ""
    let i: int64 = 0
    
    while i < list_len(keys) {
        let key: str = list_get(keys, i) as str
        let value: str = env_get(key)
        
        if i > 0 {
            result = string_concat(result, "\n")
        }
        
        result = string_concat(result, key)
        result = string_concat(result, "=")
        result = string_concat(result, value)
        
        i = i + 1
    }
    
    return result
}

// ========================================
// PATH UTILITIES
// ========================================

// Get PATH environment variable as list
fn env_path(): *List {
    return env_get_list("PATH", ":")
}

// Add directory to PATH
fn env_path_add(directory: str, prepend: bool): bool {
    if directory == null {
        return false
    }
    
    let current: str = env_get("PATH")
    
    if current == null || string_len(current) == 0 {
        return env_set("PATH", directory)
    }
    
    let new_path: str = ""
    if prepend {
        new_path = string_concat(directory, string_concat(":", current))
    } else {
        new_path = string_concat(current, string_concat(":", directory))
    }
    
    return env_set("PATH", new_path)
}

// Check if directory is in PATH
fn env_path_contains(directory: str): bool {
    let paths: *List = env_path()
    if paths == null {
        return false
    }
    
    let i: int64 = 0
    while i < list_len(paths) {
        let path: str = list_get(paths, i) as str
        if string_equals(path, directory) {
            return true
        }
        i = i + 1
    }
    
    return false
}

// ========================================
// COMMON ENVIRONMENT VARIABLES
// ========================================

// Get HOME directory
fn env_home(): str {
    return env_get_or_default("HOME", env_get_or_default("USERPROFILE", "/"))
}

// Get USER name
fn env_user(): str {
    return env_get_or_default("USER", env_get_or_default("USERNAME", "unknown"))
}

// Get SHELL
fn env_shell(): str {
    return env_get_or_default("SHELL", "/bin/sh")
}

// Get PWD (current working directory)
fn env_pwd(): str {
    return env_get_or_default("PWD", env_get_or_default("CD", "."))
}

// Get TEMP directory
fn env_temp(): str {
    return env_get_or_default("TMPDIR", 
           env_get_or_default("TMP", 
           env_get_or_default("TEMP", "/tmp")))
}

// Get hostname
fn env_hostname(): str {
    return env_get_or_default("HOSTNAME", 
           env_get_or_default("COMPUTERNAME", "localhost"))
}

// Check if running in CI environment
fn env_is_ci(): bool {
    return env_has("CI") || env_has("BUILD_NUMBER") || env_has("GITHUB_ACTIONS")
}

// Check if running in Docker
fn env_is_docker(): bool {
    return file_exists("/.dockerenv") || env_has("DOCKER_CONTAINER")
}

// ========================================
// HELPER FUNCTIONS
// ========================================

// Convert string to int64
pub fn string_to_int64(s: str): int64 {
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

// Convert string to float
pub fn string_to_float(s: str): float {
    if s == null || string_len(s) == 0 {
        return 0.0
    }
    
    // Built-in function
    return __builtin_string_to_float(s)
}

// Check if file exists
pub fn file_exists(path: str): bool {
    // Built-in function
    return __builtin_file_exists(path)
}

// Read file content
pub fn file_read(path: str): str {
    // Built-in function
    return __builtin_file_read_all(path)
}

// Split string
pub fn string_split(s: str, delimiter: str): *List {
    // Built-in function
    return __builtin_split(s, delimiter)
}

// String to lower
pub fn string_to_lower(s: str): str {
    // Built-in function
    return __builtin_to_lower(s)
}
