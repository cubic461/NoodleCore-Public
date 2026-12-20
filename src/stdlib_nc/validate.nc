// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// validate.nc - Data validation for NoodleCore
// Ported from validate.py 2026-03-11
// NOO-3455: regex.replace/count hadden Python-argumentvolgorde (pattern, text); regex.nc = (text, pattern, ..)
use "regex.nc"

// Validate email address
pub fn email(value: string) -> bool {
    if !is_string(value) {
        return false
    }
    if value.length() == 0 || value.length() > 254 {
        return false
    }
    
    // Basic pattern: local@domain.tld
    let pattern = "^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}$"
    return nc_regex_match(pattern, value)
}

// Validate URL
pub fn url(value: string) -> bool {
    if !is_string(value) {
        return false
    }
    if value.length() == 0 {
        return false
    }
    
    // Protocol required (http or https)
    let pattern = "^https?://(www\\.)?[a-zA-Z0-9-]+(\\.[a-zA-Z0-9-]+)*\\.[a-zA-Z]{2,}(:\\d+)?(/[^\\s]*)?(\\?[^\\s]*)?(#[^\\s]*)?$"
    return nc_regex_match(pattern, value)
}

// Validate phone number
pub fn phone(value: string) -> bool {
    if !is_string(value) {
        return false
    }
    if value.length() == 0 {
        return false
    }
    
    // Remove common separators
    let cleaned = replace(value, "[\\s\\-\\(\\)\\.]", "")
    
    // Must start with + or digit
    if !nc_regex_match("^\\+?\\d", cleaned) {
        return false
    }
    
    // Valid length: 7-15 digits
    let digit_count = count(cleaned, "\\d")
    if digit_count < 7 || digit_count > 15 {
        return false
    }
    
    // Check format
    let pattern = "^\\+?[\\d\\s\\-\\(\\)\\.]+$"
    return nc_regex_match(pattern, value)
}

// Type checkers
fn check_type(value: any, type_name: string) -> bool {
    if type_name == "str" {
        return is_string(value)
    }
    if type_name == "int" {
        return is_int(value) && !is_bool(value)
    }
    if type_name == "float" {
        return is_number(value) && !is_bool(value)
    }
    if type_name == "bool" {
        return is_bool(value)
    }
    if type_name == "list" {
        return is_list(value)
    }
    if type_name == "dict" {
        return is_dict(value)
    }
    if type_name == "any" {
        return true
    }
    return false
}

// Validate object against schema
pub fn schema(obj: dict, schema_def: dict) -> bool {
    if !is_dict(obj) {
        return false
    }
    if !is_dict(schema_def) {
        return false
    }
    
    for field_name in schema_def.keys() {
        let field_def = schema_def[field_name]
        
        // Check if required
        let required = field_def.__get("required", true)
        
        // Field missing
        if !obj.has(field_name) {
            if required {
                return false
            }
            continue
        }
        
        let value = obj[field_name]
        
        // Type check
        let field_type = field_def.__get("type", "any")
        if !check_type(value, field_type) {
            return false
        }
        
        // Min validation
        if field_def.has("min") {
            let min_val = field_def["min"]
            if field_type == "str" || field_type == "list" {
                if value.length() < min_val {
                    return false
                }
            } else if field_type == "int" || field_type == "float" {
                if value < min_val {
                    return false
                }
            }
        }
        
        // Max validation
        if field_def.has("max") {
            let max_val = field_def["max"]
            if field_type == "str" || field_type == "list" {
                if value.length() > max_val {
                    return false
                }
            } else if field_type == "int" || field_type == "float" {
                if value > max_val {
                    return false
                }
            }
        }
        
        // Pattern validation (for strings)
        if field_def.has("pattern") && field_type == "str" {
            if !nc_regex_match(field_def["pattern"], value) {
                return false
            }
        }
        
        // Choices validation
        if field_def.has("choices") {
            let choices = field_def["choices"]
            let found = false
            for choice in choices {
                if value == choice {
                    found = true
                    break
                }
            }
            if !found {
                return false
            }
        }
        
        // Nested schema (for dicts)
        if field_def.has("schema") && field_type == "dict" {
            if !schema(value, field_def["schema"]) {
                return false
            }
        }
        
        // Item type (for lists)
        if field_def.has("item_type") && field_type == "list" {
            let item_type = field_def["item_type"]
            for item in value {
                if !check_type(item, item_type) {
                    return false
                }
            }
        }
    }
    
    return true
}

// Test function
pub fn test() -> int {
    // Test email
    assert(email("test@example.com"), "validate.email valid failed")
    assert(!email("invalid-email"), "validate.email invalid failed")
    assert(!email("@"), "validate.email short failed")
    
    // Test URL
    assert(url("https://example.com"), "validate.url valid failed")
    assert(url("http://www.example.com/path"), "validate.url with path failed")
    assert(!url("not-a-url"), "validate.url invalid failed")
    
    // Test phone
    assert(phone("+31 6 12345678"), "validate.phone international failed")
    assert(phone("06-12345678"), "validate.phone dutch failed")
    assert(!phone("123"), "validate.phone short failed")
    
    // Test schema
    let person_schema = {
        "name": {"type": "str", "min": 1},
        "age": {"type": "int", "min": 0, "max": 150},
        "email": {"type": "str", "required": false}
    }
    
    let valid_person = {"name": "Alice", "age": 30}
    let invalid_person = {"name": "", "age": -5}
    
    assert(schema(valid_person, person_schema), "validate.schema valid failed")
    assert(!schema(invalid_person, person_schema), "validate.schema invalid failed")
    
    print("[OK] validate.nc tests passed")
    return 8
}
