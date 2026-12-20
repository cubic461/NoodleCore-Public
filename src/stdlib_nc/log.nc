// log.nc - Logging System
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Flexible logging utilities:
// - Multiple log levels (TRACE, DEBUG, INFO, WARN, ERROR, FATAL)
// - Formatted output with timestamps
// - Multiple output handlers (console, file, custom)
// - Log filtering and categories
//
// Usage:
//   use "log.nc"
//   log_info("Application started")
//   log_error("Failed to open file: " + filename)

use "string.nc"
use "time.nc"
use "collections.nc"
use "memory.nc"

// ========================================
// LOG LEVELS
// ========================================

let LOG_LEVEL_TRACE: int64 = 0
let LOG_LEVEL_DEBUG: int64 = 1
let LOG_LEVEL_INFO: int64 = 2
let LOG_LEVEL_WARN: int64 = 3
let LOG_LEVEL_ERROR: int64 = 4
let LOG_LEVEL_FATAL: int64 = 5

let LOG_LEVEL_NAMES: str = "TRACE DEBUG INFO  WARN  ERROR FATAL "

// ========================================
// LOG TYPES
// ========================================

type LogHandler = struct {
    write_fn: *void,      // Function pointer for writing
    min_level: int64,     // Minimum level to handle
    enabled: bool,        // Is handler enabled
    gc_obj: *GCObject     // GC tracking
}

type LogConfig = struct {
    level: int64,         // Minimum log level
    show_timestamp: bool, // Include timestamp
    show_level: bool,     // Include level name
    show_category: bool,  // Include category
    show_location: bool,  // Include file:line (if available)
    timestamp_format: str,// Timestamp format string
    handlers: *List,      // List of handlers
    gc_obj: *GCObject     // GC tracking
}

type LogEntry = struct {
    level: int64,         // Log level
    message: str,         // Log message
    category: str,        // Log category
    timestamp: int64,     // Unix timestamp in ms
    file: str,            // Source file (optional)
    line: int64           // Source line (optional)
}

// ========================================
// GLOBAL LOG CONFIG
// ========================================

let _log_config: *LogConfig = null

// Initialize logging system
fn log_init(): bool {
    if _log_config != null {
        return true  // Already initialized
    }
    
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    if gc_obj == null {
        return false
    }
    
    _log_config = gc_obj.data as *LogConfig
    
    _log_config.level = LOG_LEVEL_INFO
    _log_config.show_timestamp = true
    _log_config.show_level = true
    _log_config.show_category = true
    _log_config.show_location = false
    _log_config.timestamp_format = "%Y-%m-%d %H:%M:%S"
    _log_config.handlers = list_new(4)
    _log_config.gc_obj = gc_obj
    
    if _log_config.handlers == null {
        gc_release(gc_obj)
        _log_config = null
        return false
    }
    
    // Add default console handler
    log_add_console_handler()
    
    return true
}

// Set global log level
pub fn log_set_level(level: int64): void {
    if _log_config == null {
        log_init()
    }
    if _log_config != null {
        _log_config.level = level
    }
}

// Get global log level
fn log_get_level(): int64 {
    if _log_config == null {
        return LOG_LEVEL_INFO
    }
    return _log_config.level
}

// Enable/disable timestamp
fn log_set_show_timestamp(show: bool): void {
    if _log_config == null {
        log_init()
    }
    if _log_config != null {
        _log_config.show_timestamp = show
    }
}

// ========================================
// LOG HANDLERS
// ========================================

// Add console handler
fn log_add_console_handler(): bool {
    if _log_config == null {
        log_init()
    }
    if _log_config == null {
        return false
    }
    
    let handler: *LogHandler = alloc(32) as *LogHandler
    if handler == null {
        return false
    }
    
    handler.write_fn = _log_console_write as *void
    handler.min_level = LOG_LEVEL_TRACE
    handler.enabled = true
    
    return list_append(_log_config.handlers, handler as *void)
}

// Remove all handlers
fn log_clear_handlers(): void {
    if _log_config == null || _log_config.handlers == null {
        return
    }
    
    let i: int64 = 0
    while i < list_len(_log_config.handlers) {
        let handler: *LogHandler = list_get(_log_config.handlers, i) as *LogHandler
        if handler != null {
            free(handler as *void)
        }
        i = i + 1
    }
    
    list_clear(_log_config.handlers)
}

// ========================================
// LOGGING FUNCTIONS
// ========================================

// Log at specific level
fn log_log(level: int64, message: str): void {
    log_log_with_category(level, "", message)
}

// Log with category
fn log_log_with_category(level: int64, category: str, message: str): void {
    if _log_config == null {
        log_init()
    }
    if _log_config == null {
        return
    }
    
    // Check level
    if level < _log_config.level {
        return
    }
    
    // Format message
    let formatted: str = log_format_entry(level, category, message)
    
    // Write to all handlers
    let i: int64 = 0
    while i < list_len(_log_config.handlers) {
        let handler: *LogHandler = list_get(_log_config.handlers, i) as *LogHandler
        if handler != null && handler.enabled && level >= handler.min_level {
            log_write_to_handler(handler, formatted)
        }
        i = i + 1
    }
}

// Format log entry
fn log_format_entry(level: int64, category: str, message: str): str {
    if _log_config == null {
        return message
    }
    
    let result: str = ""
    
    // Timestamp
    if _log_config.show_timestamp {
        let ts: str = log_format_timestamp(time_now_ms())
        result = string_concat(result, "[")
        result = string_concat(result, ts)
        result = string_concat(result, "] ")
    }
    
    // Level
    if _log_config.show_level {
        let level_name: str = log_level_name(level)
        result = string_concat(result, "[")
        result = string_concat(result, level_name)
        result = string_concat(result, "] ")
    }
    
    // Category
    if _log_config.show_category && string_len(category) > 0 {
        result = string_concat(result, "[")
        result = string_concat(result, category)
        result = string_concat(result, "] ")
    }
    
    // Message
    result = string_concat(result, message)
    
    return result
}

// Format timestamp
fn log_format_timestamp(timestamp_ms: int64): str {
    // Simple format: HH:MM:SS.mmm
    let total_seconds: int64 = timestamp_ms / 1000
    let ms: int64 = timestamp_ms % 1000
    
    let hours: int64 = (total_seconds / 3600) % 24
    let minutes: int64 = (total_seconds / 60) % 60
    let seconds: int64 = total_seconds % 60
    
    let result: str = ""
    result = string_concat(result, int64_pad(hours, 2))
    result = string_concat(result, ":")
    result = string_concat(result, int64_pad(minutes, 2))
    result = string_concat(result, ":")
    result = string_concat(result, int64_pad(seconds, 2))
    result = string_concat(result, ".")
    result = string_concat(result, int64_pad(ms, 3))
    
    return result
}

// Get level name
fn log_level_name(level: int64): str {
    if level < 0 || level > 5 {
        return "UNKNOWN"
    }
    
    // Extract from LOG_LEVEL_NAMES (6 chars per level)
    let start: int64 = level * 6
    let name: str = string_substring(LOG_LEVEL_NAMES, start, start + 5)
    return string_trim(name)
}

// Write to handler
// NOO-3455: een builtin-naam is geen expressie-waarde (`__builtin_console_write as *void`
// gaf strict-fout); expliciete thunk met het write_fn-contract (ptr -> int64).
fn _log_console_write(s: int64): int64 {
    return __builtin_console_write(s as int64)
}

fn log_write_to_handler(handler: *LogHandler, message: str): void {
    if handler == null || handler.write_fn == null {
        return
    }
    
    // Call write function
    // In practice, this would call through a function pointer
    // For now, use builtin print
    __builtin_print(message)
    __builtin_print("\n")
}

// ========================================
// CONVENIENCE FUNCTIONS
// ========================================

// Log trace
fn log_trace(message: str): void {
    log_log(LOG_LEVEL_TRACE, message)
}

// Log debug
pub fn log_debug(message: str): void {
    log_log(LOG_LEVEL_DEBUG, message)
}

// Log info
pub fn log_info(message: str): void {
    log_log(LOG_LEVEL_INFO, message)
}

// Log warning
fn log_warn(message: str): void {
    log_log(LOG_LEVEL_WARN, message)
}

// Log error
pub fn log_error(message: str): void {
    log_log(LOG_LEVEL_ERROR, message)
}

// Log fatal
fn log_fatal(message: str): void {
    log_log(LOG_LEVEL_FATAL, message)
}

// ========================================
// CATEGORY LOGGING
// ========================================

// Log trace with category
fn log_trace_cat(category: str, message: str): void {
    log_log_with_category(LOG_LEVEL_TRACE, category, message)
}

// Log debug with category
fn log_debug_cat(category: str, message: str): void {
    log_log_with_category(LOG_LEVEL_DEBUG, category, message)
}

// Log info with category
fn log_info_cat(category: str, message: str): void {
    log_log_with_category(LOG_LEVEL_INFO, category, message)
}

// Log warn with category
fn log_warn_cat(category: str, message: str): void {
    log_log_with_category(LOG_LEVEL_WARN, category, message)
}

// Log error with category
fn log_error_cat(category: str, message: str): void {
    log_log_with_category(LOG_LEVEL_ERROR, category, message)
}

// Log fatal with category
fn log_fatal_cat(category: str, message: str): void {
    log_log_with_category(LOG_LEVEL_FATAL, category, message)
}

// ========================================
// FORMATTED LOGGING
// ========================================

// Log formatted info (simplified sprintf-like)
fn log_infof(format: str, args: *List): void {
    let message: str = log_format_string(format, args)
    log_info(message)
}

// Log formatted error
fn log_errorf(format: str, args: *List): void {
    let message: str = log_format_string(format, args)
    log_error(message)
}

// Format string with arguments
fn log_format_string(format: str, args: *List): str {
    if format == null {
        return ""
    }
    
    let result: str = ""
    let i: int64 = 0
    let arg_idx: int64 = 0
    let len: int64 = string_len(format)
    
    while i < len {
        let char: str = string_char_at(format, i)
        
        if char == "{" && i + 1 < len {
            // Look for closing }
            let end: int64 = string_find_from(format, "}", i + 1)
            if end > i {
                // Extract placeholder index
                let placeholder: str = string_substring(format, i + 1, end)
                let idx: int64 = string_to_int64(placeholder)
                
                if args != null && idx >= 0 && idx < list_len(args) {
                    let arg: *void = list_get(args, idx)
                    result = string_concat(result, log_value_to_string(arg))
                }
                
                i = end + 1
                continue
            }
        }
        
        result = string_concat(result, char)
        i = i + 1
    }
    
    return result
}

// Find substring from position
fn string_find_from(s: str, substr: str, start: int64): int64 {
    if s == null || substr == null {
        return -1
    }
    
    let len: int64 = string_len(s)
    let sublen: int64 = string_len(substr)
    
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

// Convert value to string
fn log_value_to_string(value: *void): str {
    // This is a simplified version
    // In practice, would need type information
    if value == null {
        return "null"
    }
    return value as str
}

// ========================================
// HELPER FUNCTIONS
// ========================================

// Pad integer with zeros
fn int64_pad(value: int64, width: int64): str {
    let s: str = int64_to_string(value)
    while string_len(s) < width {
        s = string_concat("0", s)
    }
    return s
}

// Convert int64 to string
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
        result = string_concat(int64_digit_to_char(digit), result)
        value = value / 10
    }
    
    if negative {
        result = string_concat("-", result)
    }
    
    return result
}

// Convert digit to character
fn int64_digit_to_char(digit: int64): str {
    let digits: str = "0123456789"
    // string_char_at geeft een ASCII-CODE (int) terug, geen string-pointer
    // (zelfde fix als format.nc, NOO-3455 4e poort 5dec).
    return substring(digits, digit, digit + 1)
}

// Convert string to int64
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
        result = 0 - result
    }
    
    return result
}

// Get current time in milliseconds
fn time_now_ms(): int64 {
    return __builtin_time_now_ms()
}

// ========================================
// LOG CLEANUP
// ========================================

// Shutdown logging
fn log_shutdown(): void {
    if _log_config == null {
        return
    }
    
    log_clear_handlers()
    
    if _log_config.handlers != null {
        list_free(_log_config.handlers)
    }
    
    if _log_config.gc_obj != null {
        gc_release(_log_config.gc_obj)
    }
    
    _log_config = null
}
