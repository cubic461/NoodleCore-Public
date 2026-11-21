// base64.nc - Base64 Encoding and Decoding
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Base64 encoding/decoding for binary-to-text conversion:
// - Standard Base64 (RFC 4648)
// - URL-safe Base64
// - Base64 without padding
//
// Usage:
//   use "base64.nc"
//   let encoded: str = base64_encode("Hello, World!")
//   let decoded: str = base64_decode("SGVsbG8sIFdvcmxkIQ==")

use "string.nc"
use "memory.nc"

// ========================================
// BASE64 CONSTANTS
// ========================================

// Standard Base64 character set
let BASE64_CHARS: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

// URL-safe Base64 character set
let BASE64_URL_CHARS: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

// Padding character
let BASE64_PADDING: str = "="

// ========================================
// ENCODING FUNCTIONS
// ========================================

// Encode string to Base64
pub fn base64_encode(data: str): str {
    return base64_encode_with_alphabet(data, BASE64_CHARS, true)
}

// Encode string to URL-safe Base64
fn base64_url_encode(data: str): str {
    return base64_encode_with_alphabet(data, BASE64_URL_CHARS, false)
}

// Encode string to Base64 without padding
fn base64_encode_no_padding(data: str): str {
    return base64_encode_with_alphabet(data, BASE64_CHARS, false)
}

// Encode with custom alphabet
fn base64_encode_with_alphabet(data: str, alphabet: str, use_padding: bool): str {
    if data == null || alphabet == null {
        return ""
    }
    
    let result: str = ""
    let len: int64 = string_len(data)
    let i: int64 = 0
    
    while i < len {
        // Read 3 bytes at a time
        let byte1: int64 = string_char_code(string_char_at(data, i))
        let byte2: int64 = 0
        let byte3: int64 = 0
        
        let padding_count: int64 = 0
        
        if i + 1 < len {
            byte2 = string_char_code(string_char_at(data, i + 1))
        } else {
            padding_count = 2
        }
        
        if i + 2 < len {
            byte3 = string_char_code(string_char_at(data, i + 2))
        } else if padding_count == 0 {
            padding_count = 1
        }
        
        // Combine 3 bytes into 24-bit value
        let value: int64 = (byte1 << 16) | (byte2 << 8) | byte3
        
        // Extract 4 6-bit values
        let index1: int64 = (value >> 18) & 0x3F
        let index2: int64 = (value >> 12) & 0x3F
        let index3: int64 = (value >> 6) & 0x3F
        let index4: int64 = value & 0x3F
        
        // Convert to Base64 characters
        result = string_concat(result, string_char_at(alphabet, index1))
        result = string_concat(result, string_char_at(alphabet, index2))
        
        if padding_count < 2 {
            result = string_concat(result, string_char_at(alphabet, index3))
        } else if use_padding {
            result = string_concat(result, BASE64_PADDING)
        }
        
        if padding_count < 1 {
            result = string_concat(result, string_char_at(alphabet, index4))
        } else if use_padding {
            result = string_concat(result, BASE64_PADDING)
        }
        
        i = i + 3
    }
    
    return result
}

// Encode bytes (list of int64) to Base64
fn base64_encode_bytes(bytes: *List): str {
    if bytes == null {
        return ""
    }
    
    let result: str = ""
    let len: int64 = list_len(bytes)
    let i: int64 = 0
    
    while i < len {
        let byte1: int64 = list_get(bytes, i) as int64
        let byte2: int64 = 0
        let byte3: int64 = 0
        
        let padding_count: int64 = 0
        
        if i + 1 < len {
            byte2 = list_get(bytes, i + 1) as int64
        } else {
            padding_count = 2
        }
        
        if i + 2 < len {
            byte3 = list_get(bytes, i + 2) as int64
        } else if padding_count == 0 {
            padding_count = 1
        }
        
        let value: int64 = (byte1 << 16) | (byte2 << 8) | byte3
        
        let index1: int64 = (value >> 18) & 0x3F
        let index2: int64 = (value >> 12) & 0x3F
        let index3: int64 = (value >> 6) & 0x3F
        let index4: int64 = value & 0x3F
        
        result = string_concat(result, string_char_at(BASE64_CHARS, index1))
        result = string_concat(result, string_char_at(BASE64_CHARS, index2))
        
        if padding_count < 2 {
            result = string_concat(result, string_char_at(BASE64_CHARS, index3))
        } else {
            result = string_concat(result, BASE64_PADDING)
        }
        
        if padding_count < 1 {
            result = string_concat(result, string_char_at(BASE64_CHARS, index4))
        } else {
            result = string_concat(result, BASE64_PADDING)
        }
        
        i = i + 3
    }
    
    return result
}

// ========================================
// DECODING FUNCTIONS
// ========================================

// Decode Base64 string to original data
pub fn base64_decode(encoded: str): str {
    return base64_decode_with_alphabet(encoded, BASE64_CHARS)
}

// Decode URL-safe Base64 string
fn base64_url_decode(encoded: str): str {
    // Convert URL-safe characters to standard
    let standard: str = string_replace(encoded, "-", "+")
    standard = string_replace(standard, "_", "/")
    
    // Add padding if needed
    let padding_needed: int64 = (4 - (string_len(standard) % 4)) % 4
    let i: int64 = 0
    while i < padding_needed {
        standard = string_concat(standard, BASE64_PADDING)
        i = i + 1
    }
    
    return base64_decode_with_alphabet(standard, BASE64_CHARS)
}

// Decode with custom alphabet
fn base64_decode_with_alphabet(encoded: str, alphabet: str): str {
    if encoded == null || alphabet == null {
        return ""
    }
    
    // Remove whitespace and padding
    let clean: str = ""
    let len: int64 = string_len(encoded)
    let i: int64 = 0
    
    while i < len {
        let char: str = string_char_at(encoded, i)
        if char != " " && char != "\n" && char != "\r" && char != BASE64_PADDING {
            clean = string_concat(clean, char)
        }
        i = i + 1
    }
    
    // Decode
    let result: str = ""
    let clean_len: int64 = string_len(clean)
    i = 0
    
    while i < clean_len {
        // Get 4 Base64 characters
        let index1: int64 = base64_char_to_index(string_char_at(clean, i), alphabet)
        let index2: int64 = 0
        let index3: int64 = 0
        let index4: int64 = 0
        
        let has_char3: bool = false
        let has_char4: bool = false
        
        if i + 1 < clean_len {
            index2 = base64_char_to_index(string_char_at(clean, i + 1), alphabet)
        }
        
        if i + 2 < clean_len {
            index3 = base64_char_to_index(string_char_at(clean, i + 2), alphabet)
            has_char3 = true
        }
        
        if i + 3 < clean_len {
            index4 = base64_char_to_index(string_char_at(clean, i + 3), alphabet)
            has_char4 = true
        }
        
        // Combine into 24-bit value
        let value: int64 = (index1 << 18) | (index2 << 12) | (index3 << 6) | index4
        
        // Extract 3 bytes
        let byte1: int64 = (value >> 16) & 0xFF
        let byte2: int64 = (value >> 8) & 0xFF
        let byte3: int64 = value & 0xFF
        
        // Add bytes to result
        result = string_concat(result, char_from_code(byte1))
        
        if has_char3 {
            result = string_concat(result, char_from_code(byte2))
        }
        
        if has_char4 {
            result = string_concat(result, char_from_code(byte3))
        }
        
        i = i + 4
    }
    
    return result
}

// Decode Base64 string to bytes (list of int64)
fn base64_decode_to_bytes(encoded: str): *List {
    if encoded == null {
        return null
    }
    
    let bytes: *List = list_new(1)
    if bytes == null {
        return null
    }
    
    // Remove whitespace and padding
    let clean: str = ""
    let len: int64 = string_len(encoded)
    let i: int64 = 0
    
    while i < len {
        let char: str = string_char_at(encoded, i)
        if char != " " && char != "\n" && char != "\r" && char != BASE64_PADDING {
            clean = string_concat(clean, char)
        }
        i = i + 1
    }
    
    let clean_len: int64 = string_len(clean)
    i = 0
    
    while i < clean_len {
        let index1: int64 = base64_char_to_index(string_char_at(clean, i), BASE64_CHARS)
        let index2: int64 = 0
        let index3: int64 = 0
        let index4: int64 = 0
        
        let has_char3: bool = false
        let has_char4: bool = false
        
        if i + 1 < clean_len {
            index2 = base64_char_to_index(string_char_at(clean, i + 1), BASE64_CHARS)
        }
        
        if i + 2 < clean_len {
            index3 = base64_char_to_index(string_char_at(clean, i + 2), BASE64_CHARS)
            has_char3 = true
        }
        
        if i + 3 < clean_len {
            index4 = base64_char_to_index(string_char_at(clean, i + 3), BASE64_CHARS)
            has_char4 = true
        }
        
        let value: int64 = (index1 << 18) | (index2 << 12) | (index3 << 6) | index4
        
        let byte1: int64 = (value >> 16) & 0xFF
        let byte2: int64 = (value >> 8) & 0xFF
        let byte3: int64 = value & 0xFF
        
        list_append(bytes, byte1 as *void)
        
        if has_char3 {
            list_append(bytes, byte2 as *void)
        }
        
        if has_char4 {
            list_append(bytes, byte3 as *void)
        }
        
        i = i + 4
    }
    
    return bytes
}

// ========================================
// VALIDATION FUNCTIONS
// ========================================

// Check if string is valid Base64
fn base64_is_valid(encoded: str): bool {
    if encoded == null {
        return false
    }
    
    let len: int64 = string_len(encoded)
    
    // Must be multiple of 4 (with padding)
    if len % 4 != 0 {
        // Allow without padding if length % 4 is not 0 but chars are valid
        let clean_len: int64 = 0
        let i: int64 = 0
        while i < len {
            let char: str = string_char_at(encoded, i)
            if char != BASE64_PADDING && char != " " && char != "\n" && char != "\r" {
                clean_len = clean_len + 1
            }
            i = i + 1
        }
        
        // Check each character
        i = 0
        while i < len {
            let char: str = string_char_at(encoded, i)
            if char != BASE64_PADDING && char != " " && char != "\n" && char != "\r" {
                if !base64_is_valid_char(char) {
                    return false
                }
            }
            i = i + 1
        }
        
        return true
    }
    
    // Check each character
    let padding_started: bool = false
    let i: int64 = 0
    
    while i < len {
        let char: str = string_char_at(encoded, i)
        
        if char == BASE64_PADDING {
            padding_started = true
        } else if padding_started {
            // Character after padding
            return false
        } else if !base64_is_valid_char(char) && char != " " && char != "\n" && char != "\r" {
            return false
        }
        
        i = i + 1
    }
    
    return true
}

// Check if character is valid Base64
fn base64_is_valid_char(char: str): bool {
    if char == null || string_len(char) != 1 {
        return false
    }
    
    let c: str = char
    return (c >= "A" && c <= "Z") ||
           (c >= "a" && c <= "z") ||
           (c >= "0" && c <= "9") ||
           c == "+" || c == "/" ||
           c == "-" || c == "_"
}

// ========================================
// HELPER FUNCTIONS
// ========================================

// Convert Base64 character to index
fn base64_char_to_index(char: str, alphabet: str): int64 {
    if char == null || alphabet == null {
        return 0
    }
    
    let i: int64 = 0
    let len: int64 = string_len(alphabet)
    
    while i < len {
        if string_char_at(alphabet, i) == char {
            return i
        }
        i = i + 1
    }
    
    return 0  // Invalid character
}

// Convert character code to character
fn char_from_code(code: int64): str {
    // Built-in function
    return __builtin_char_from_code(code)
}

// Get character code from string
pub fn string_char_code(char: str): int64 {
    // Built-in function
    return __builtin_char_code(char)
}

// ========================================
// CONVENIENCE FUNCTIONS
// ========================================

// Calculate encoded length
fn base64_encoded_length(data_length: int64): int64 {
    return ((data_length + 2) / 3) * 4
}

// Calculate decoded length
fn base64_decoded_length(encoded: str): int64 {
    if encoded == null {
        return 0
    }
    
    let len: int64 = string_len(encoded)
    let padding: int64 = 0
    
    // Count padding characters
    if len > 0 && string_char_at(encoded, len - 1) == BASE64_PADDING {
        padding = 1
    }
    if len > 1 && string_char_at(encoded, len - 2) == BASE64_PADDING {
        padding = 2
    }
    
    return (len / 4) * 3 - padding
}
