// format.nc - String Formatting
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// String formatting utilities:
// - Template string interpolation
// - Number formatting (int, float, currency)
// - Date/time formatting
// - Padding and alignment
//
// Usage:
//   use "format.nc"
//   let s: str = format_string("Hello, {name}!", dict)
//   let n: str = format_number(42, 2)  // "42.00"

use "string.nc"
use "collections.nc"
use "memory.nc"

// ========================================
// TEMPLATE FORMATTING
// ========================================

// Format string with named placeholders
// Supports: {name}, {name:format}
fn format_string(template: str, values: *Dict): str {
    if template == null {
        return ""
    }
    
    if values == null {
        return template
    }
    
    let result: str = ""
    let i: int64 = 0
    let len: int64 = string_len(template)
    
    while i < len {
        let char: str = string_char_at(template, i)
        
        if char == "{" && i + 1 < len {
            // Look for closing }
            let end: int64 = string_find_from(template, "}", i + 1)
            if end > i {
                // Extract placeholder
                let placeholder: str = string_substring(template, i + 1, end)
                
                // Check for format specifier
                let colon_pos: int64 = string_find(placeholder, ":")
                let name: str = ""
                let format: str = ""
                
                if colon_pos > 0 {
                    name = string_substring(placeholder, 0, colon_pos)
                    format = string_substring(placeholder, colon_pos + 1, string_len(placeholder))
                } else {
                    name = placeholder
                }
                
                // Get value
                let value: *void = dict_get(values, name as *void)
                
                if value != null {
                    let value_str: str = format_value(value, format)
                    result = string_concat(result, value_str)
                } else {
                    // Keep placeholder if value not found
                    result = string_concat(result, "{")
                    result = string_concat(result, placeholder)
                    result = string_concat(result, "}")
                }
                
                i = end + 1
                continue
            }
        }
        
        // Escape {{ as {
        if char == "{" && i + 1 < len && string_char_at(template, i + 1) == "{" {
            result = string_concat(result, "{")
            i = i + 2
            continue
        }
        
        // Escape }} as }
        if char == "}" && i + 1 < len && string_char_at(template, i + 1) == "}" {
            result = string_concat(result, "}")
            i = i + 2
            continue
        }
        
        result = string_concat(result, char)
        i = i + 1
    }
    
    return result
}

// Format value with format specifier
fn format_value(value: *void, format: str): str {
    if value == null {
        return "null"
    }
    
    // Check format type
    if string_starts_with(format, "d") || string_starts_with(format, "i") {
        // Integer format
        return format_int(value as int64, format)
    }
    
    if string_starts_with(format, "f") || string_starts_with(format, ".") {
        // Float format
        return format_float(value as float, format)
    }
    
    if string_starts_with(format, "s") {
        // String format (with padding)
        return format_string_pad(value as str, format)
    }
    
    if string_equals(format, "upper") {
        return string_to_upper(value as str)
    }
    
    if string_equals(format, "lower") {
        return string_to_lower(value as str)
    }
    
    if string_equals(format, "capitalize") {
        return string_capitalize(value as str)
    }
    
    if string_equals(format, "currency") {
        return format_currency(value as float, "$")
    }
    
    if string_equals(format, "percent") {
        return format_percent(value as float)
    }
    
    // Default: convert to string
    return value as str
}

// ========================================
// NUMBER FORMATTING
// ========================================

// Format integer with optional padding
fn format_int(value: int64, format: str): str {
    let s: str = int64_to_string(value)
    
    // Check for padding
    if string_len(format) > 1 {
        let rest: str = string_substring(format, 1, string_len(format))
        let width: int64 = string_to_int64(rest)
        
        if width > string_len(s) {
            // Pad with zeros for numbers starting with 0, spaces otherwise
            if string_starts_with(format, "0") {
                s = string_pad_left(s, width, "0")
            } else {
                s = string_pad_left(s, width, " ")
            }
        }
    }
    
    return s
}

// Format float with precision
fn format_float(value: float, format: str): str {
    let precision: int64 = 2  // Default precision
    
    // Parse precision from format like ".2" or "f.2"
    if string_starts_with(format, ".") {
        let prec_str: str = string_substring(format, 1, string_len(format))
        precision = string_to_int64(prec_str)
    } else if string_starts_with(format, "f") && string_len(format) > 1 {
        let prec_str: str = string_substring(format, 1, string_len(format))
        precision = string_to_int64(prec_str)
    }
    
    return float_to_string_fixed(value, precision)
}

// Format number with thousands separator
fn format_number_thousands(value: int64, separator: str): str {
    let s: str = int64_to_string(value)
    let negative: bool = value < 0
    
    if negative {
        s = string_substring(s, 1, string_len(s))
    }
    
    let result: str = ""
    let len: int64 = string_len(s)
    let i: int64 = 0
    
    while i < len {
        let pos_from_end: int64 = len - i
        if i > 0 && pos_from_end % 3 == 0 {
            result = string_concat(result, separator)
        }
        result = string_concat(result, string_char_at(s, i))
        i = i + 1
    }
    
    if negative {
        result = string_concat("-", result)
    }
    
    return result
}

// Format as currency
pub fn format_currency(value: float, symbol: str): str {
    let formatted: str = float_to_string_fixed(value, 2)
    
    if value < 0 {
        formatted = string_substring(formatted, 1, string_len(formatted))
        return string_concat("-", string_concat(symbol, formatted))
    }
    
    return string_concat(symbol, formatted)
}

// Format as percentage
fn format_percent(value: float): str {
    let pct: float = value * 100.0
    let formatted: str = float_to_string_fixed(pct, 2)
    return string_concat(formatted, "%")
}

// Format with units (KB, MB, GB, etc.)
fn format_bytes(value: int64): str {
    let units: str = "B KMGTPE"
    let unit_idx: int64 = 0
    let v: float = value as float
    
    while v >= 1024.0 && unit_idx < 6 {
        v = v / 1024.0
        unit_idx = unit_idx + 1
    }
    
    let unit_char: str = string_char_at(units, unit_idx)
    let formatted: str = float_to_string_fixed(v, 1)
    
    // Remove trailing .0
    if string_ends_with(formatted, ".0") {
        formatted = string_substring(formatted, 0, string_len(formatted) - 2)
    }
    
    if unit_idx == 0 {
        return string_concat(formatted, unit_char)
    }
    
    return string_concat(formatted, string_concat(" ", string_concat(unit_char, "B")))
}

// ========================================
// STRING FORMATTING
// ========================================

// Format string with padding
fn format_string_pad(s: str, format: str): str {
    if s == null {
        return ""
    }
    
    if string_len(format) <= 1 {
        return s
    }
    
    // Parse width
    let rest: str = string_substring(format, 1, string_len(format))
    let width: int64 = string_to_int64(rest)
    
    if width < 0 {
        // Left-align (pad right)
        return string_pad_right(s, 0 - width, " ")
    } else {
        // Right-align (pad left)
        return string_pad_left(s, width, " ")
    }
}

// Capitalize first letter
fn string_capitalize(s: str): str {
    if s == null || string_len(s) == 0 {
        return s
    }
    
    let first: str = string_to_upper(string_char_at(s, 0))
    let rest: str = string_substring(s, 1, string_len(s))
    
    return string_concat(first, rest)
}

// ========================================
// TABLE FORMATTING
// ========================================

// Format data as table
fn format_table(rows: *List, headers: *List): str {
    if rows == null || list_len(rows) == 0 {
        return ""
    }
    
    // Calculate column widths
    let col_count: int64 = if headers != null { list_len(headers) } else { 0 }
    
    if col_count == 0 {
        let first_row: *List = list_get(rows, 0) as *List
        if first_row != null {
            col_count = list_len(first_row)
        }
    }
    
    if col_count == 0 {
        return ""
    }
    
    // Calculate max width for each column
    let widths: *List = list_new(8)
    let i: int64 = 0
    while i < col_count {
        list_append(widths, 0 as *void)
        i = i + 1
    }
    
    // Check header widths
    if headers != null {
        i = 0
        while i < list_len(headers) && i < col_count {
            let header: str = list_get(headers, i) as str
            let width: int64 = list_get(widths, i) as int64
            if string_len(header) > width {
                list_set(widths, i, string_len(header) as *void)
            }
            i = i + 1
        }
    }
    
    // Check row widths
    i = 0
    while i < list_len(rows) {
        let row: *List = list_get(rows, i) as *List
        if row != null {
            let j: int64 = 0
            while j < list_len(row) && j < col_count {
                let cell: str = list_get(row, j) as str
                let width: int64 = list_get(widths, j) as int64
                if string_len(cell) > width {
                    list_set(widths, j, string_len(cell) as *void)
                }
                j = j + 1
            }
        }
        i = i + 1
    }
    
    // Build table
    let result: str = ""
    
    // Headers
    if headers != null {
        i = 0
        while i < list_len(headers) && i < col_count {
            let header: str = list_get(headers, i) as str
            let width: int64 = list_get(widths, i) as int64
            let padded: str = string_pad_right(header, width, " ")
            
            if i > 0 {
                result = string_concat(result, " | ")
            }
            result = string_concat(result, padded)
            i = i + 1
        }
        result = string_concat(result, "\n")
        
        // Separator
        i = 0
        while i < col_count {
            let width: int64 = list_get(widths, i) as int64
            let sep: str = string_repeat("-", width)
            
            if i > 0 {
                result = string_concat(result, "-+-")
            }
            result = string_concat(result, sep)
            i = i + 1
        }
        result = string_concat(result, "\n")
    }
    
    // Rows
    i = 0
    while i < list_len(rows) {
        let row: *List = list_get(rows, i) as *List
        if row != null {
            let j: int64 = 0
            while j < list_len(row) && j < col_count {
                let cell: str = list_get(row, j) as str
                let width: int64 = list_get(widths, j) as int64
                let padded: str = string_pad_right(cell, width, " ")
                
                if j > 0 {
                    result = string_concat(result, " | ")
                }
                result = string_concat(result, padded)
                j = j + 1
            }
        }
        result = string_concat(result, "\n")
        i = i + 1
    }
    
    list_free(widths)
    
    return result
}

// ========================================
// HELPER FUNCTIONS
// ========================================

// Find substring from position
pub fn string_find_from(s: str, substr: str, start: int64): int64 {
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

// Convert int64 to string
pub fn int64_to_string(value: int64): str {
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

// Convert digit to char
pub fn int64_digit_to_char(digit: int64): str {
    let digits: str = "0123456789"
    // string_char_at geeft een ASCII-CODE (int) terug, geen string-pointer:
    // als `str` doorgegeven aan string_concat -> strlen op een code als adres
    // (NOO-3455, 4e poort 5dec). substring levert een echte 1-teken-string.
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

// Convert float to string with fixed precision
fn float_to_string_fixed(value: float, precision: int64): str {
    // Built-in function
    return __builtin_float_to_string_fixed(value, precision)
}

// Pad left
pub fn string_pad_left(s: str, length: int64, pad_char: str): str {
    if s == null {
        return ""
    }
    
    let current_len: int64 = string_len(s)
    if current_len >= length {
        return s
    }
    
    let result: str = s
    let pad_count: int64 = length - current_len
    let i: int64 = 0
    
    while i < pad_count {
        result = string_concat(pad_char, result)
        i = i + 1
    }
    
    return result
}

// Pad right
fn string_pad_right(s: str, length: int64, pad_char: str): str {
    if s == null {
        return ""
    }
    
    let current_len: int64 = string_len(s)
    if current_len >= length {
        return s
    }
    
    let result: str = s
    let pad_count: int64 = length - current_len
    let i: int64 = 0
    
    while i < pad_count {
        result = string_concat(result, pad_char)
        i = i + 1
    }
    
    return result
}

// Repeat string
fn string_repeat(s: str, count: int64): str {
    if s == null || count <= 0 {
        return ""
    }
    
    let result: str = ""
    let i: int64 = 0
    
    while i < count {
        result = string_concat(result, s)
        i = i + 1
    }
    
    return result
}
