// uuid.nc - UUID Generation and Parsing
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// UUID (Universally Unique Identifier) handling:
// - Generate UUID v4 (random)
// - Generate UUID v1 (time-based)
// - Parse and validate UUID strings
// - Convert between formats
//
// Usage:
//   use "uuid.nc"
//   let id: str = uuid_v4()
//   let is_valid: bool = uuid_is_valid("550e8400-e29b-41d4-a716-446655440000")

use "string.nc"
use "random.nc"
use "time.nc"

// ========================================
// UUID CONSTANTS
// ========================================

let UUID_LENGTH: int64 = 36          // 8-4-4-4-12 format
let UUID_HEX_LENGTH: int64 = 32      // Without hyphens
let UUID_VERSION_4: int64 = 4        // Random UUID
let UUID_VERSION_1: int64 = 1        // Time-based UUID
let UUID_VARIANT_RFC4122: int64 = 2  // RFC 4122 variant

// ========================================
// UUID GENERATION
// ========================================

// Generate a random UUID v4
// Format: xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx
// Where x is random hex and y is 8, 9, a, or b
fn uuid_v4(): str {
    let result: str = ""
    
    // Generate 32 random hex characters
    let i: int64 = 0
    while i < 32 {
        let hex: str = random_hex(1)
        result = string_concat(result, hex)
        i = i + 1
    }
    
    // Set version to 4 (byte 6, high nibble)
    // Set variant to RFC 4122 (byte 8, high bits = 10xx)
    result = uuid_set_version(result, UUID_VERSION_4)
    result = uuid_set_variant(result)
    
    // Insert hyphens at positions 8, 12, 16, 20
    return uuid_format(result)
}

// Generate a time-based UUID v1
fn uuid_v1(): str {
    // Get current timestamp (100-nanosecond intervals since Oct 15, 1582)
    let timestamp: int64 = uuid_get_timestamp()
    
    // Convert timestamp to hex (15 characters)
    let time_low: str = int64_to_hex(timestamp & 0xFFFFFFFF)
    let time_mid: str = int64_to_hex((timestamp >> 32) & 0xFFFF)
    let time_hi_version: str = int64_to_hex((timestamp >> 48) & 0x0FFF)
    
    // Pad to correct lengths
    time_low = string_pad_left(time_low, 8, "0")
    time_mid = string_pad_left(time_mid, 4, "0")
    time_hi_version = string_pad_left(time_hi_version, 4, "0")
    
    // Generate clock sequence (14 bits) and node ID (48 bits)
    let clock_seq: str = random_hex(4)
    let node_id: str = random_hex(12)
    
    // Set version to 1 in time_hi_version
    let version_nibble: str = "1"
    time_hi_version = string_concat(version_nibble, string_substring(time_hi_version, 1, 4))
    
    // Set variant bit in clock_seq
    let clock_seq_int: int64 = hex_to_int64(clock_seq)
    clock_seq_int = (clock_seq_int & 0x3FFF) | 0x8000  // Set variant 10xx
    clock_seq = int64_to_hex(clock_seq_int)
    clock_seq = string_pad_left(clock_seq, 4, "0")
    
    // Combine parts
    let result: str = string_concat(time_low, string_concat(time_mid, 
                           string_concat(time_hi_version, string_concat(clock_seq, node_id))))
    
    return uuid_format(result)
}

// Generate a nil UUID (all zeros)
fn uuid_nil(): str {
    return "00000000-0000-0000-0000-000000000000"
}

// Generate a max UUID (all ones)
fn uuid_max(): str {
    return "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"
}

// ========================================
// UUID PARSING AND VALIDATION
// ========================================

// Check if string is a valid UUID
fn uuid_is_valid(uuid: str): bool {
    if uuid == null {
        return false
    }
    
    // Check length (with hyphens)
    if string_len(uuid) != UUID_LENGTH {
        return false
    }
    
    // Check hyphen positions
    if string_char_at(uuid, 8) != "-" ||
       string_char_at(uuid, 13) != "-" ||
       string_char_at(uuid, 18) != "-" ||
       string_char_at(uuid, 23) != "-" {
        return false
    }
    
    // Check all other characters are hex digits
    let i: int64 = 0
    while i < UUID_LENGTH {
        if i != 8 && i != 13 && i != 18 && i != 23 {
            let char: str = string_char_at(uuid, i)
            if !is_hex_char(char) {
                return false
            }
        }
        i = i + 1
    }
    
    return true
}

// Parse UUID string to normalized format
fn uuid_parse(uuid: str): str {
    if uuid == null {
        return ""
    }
    
    // Remove all non-hex characters
    let hex_only: str = ""
    let i: int64 = 0
    let len: int64 = string_len(uuid)
    
    while i < len {
        let char: str = string_char_at(uuid, i)
        if is_hex_char(char) {
            hex_only = string_concat(hex_only, string_to_upper(char))
        }
        i = i + 1
    }
    
    // Check length
    if string_len(hex_only) != UUID_HEX_LENGTH {
        return ""
    }
    
    return uuid_format(hex_only)
}

// Get UUID version (1-5)
fn uuid_version(uuid: str): int64 {
    let normalized: str = uuid_parse(uuid)
    if string_len(normalized) == 0 {
        return -1
    }
    
    // Version is in character at position 14 (after removing hyphens, position 12)
    let version_char: str = string_char_at(normalized, 14)
    return hex_char_to_int(version_char)
}

// Get UUID variant
fn uuid_variant(uuid: str): int64 {
    let normalized: str = uuid_parse(uuid)
    if string_len(normalized) == 0 {
        return -1
    }
    
    // Variant is in character at position 19 (after removing hyphens, position 16)
    let variant_char: str = string_char_at(normalized, 19)
    let variant_bits: int64 = hex_char_to_int(variant_char)
    
    // Determine variant
    if (variant_bits & 0x8) == 0 {
        return 0  // Reserved, NCS backward compatibility
    } else if (variant_bits & 0xC) == 0x8 {
        return 2  // RFC 4122
    } else if (variant_bits & 0xE) == 0xC {
        return 6  // Microsoft Corporation
    } else if (variant_bits & 0xE) == 0xE {
        return 7  // Reserved for future
    }
    
    return -1
}

// ========================================
// UUID COMPARISON
// ========================================

// Compare two UUIDs
// Returns: -1 if a < b, 0 if equal, 1 if a > b
fn uuid_compare(a: str, b: str): int64 {
    let norm_a: str = uuid_parse(a)
    let norm_b: str = uuid_parse(b)
    
    if string_len(norm_a) == 0 || string_len(norm_b) == 0 {
        return -2  // Invalid
    }
    
    return string_compare(norm_a, norm_b)
}

// Check if two UUIDs are equal
fn uuid_equals(a: str, b: str): bool {
    return uuid_compare(a, b) == 0
}

// Check if UUID is nil (all zeros)
fn uuid_is_nil(uuid: str): bool {
    return uuid_equals(uuid, uuid_nil())
}

// Check if UUID is max (all ones)
fn uuid_is_max(uuid: str): bool {
    return uuid_equals(uuid, uuid_max())
}

// ========================================
// UUID CONVERSION
// ========================================

// Convert UUID to bytes (16-byte array)
fn uuid_to_bytes(uuid: str): *List {
    let normalized: str = uuid_parse(uuid)
    if string_len(normalized) == 0 {
        return null
    }
    
    let bytes: *List = list_new(1)  // 16 bytes
    if bytes == null {
        return null
    }
    
    let i: int64 = 0
    while i < 16 {
        let hex_start: int64 = i * 2
        let hex_str: str = string_substring(normalized, hex_start, hex_start + 2)
        let byte_val: int64 = hex_to_int64(hex_str)
        list_append(bytes, byte_val as *void)
        i = i + 1
    }
    
    return bytes
}

// Convert bytes (16-byte array) to UUID
fn uuid_from_bytes(bytes: *List): str {
    if bytes == null || list_len(bytes) != 16 {
        return ""
    }
    
    let hex_str: str = ""
    let i: int64 = 0
    
    while i < 16 {
        let byte_val: int64 = list_get(bytes, i) as int64
        let hex: str = int64_to_hex(byte_val)
        hex_str = string_concat(hex_str, string_pad_left(hex, 2, "0"))
        i = i + 1
    }
    
    return uuid_format(hex_str)
}

// Convert UUID to 128-bit integer (as two 64-bit parts)
fn uuid_to_int128(uuid: str, high: *int64, low: *int64): bool {
    let normalized: str = uuid_parse(uuid)
    if string_len(normalized) == 0 {
        return false
    }
    
    // Extract high 64 bits (first 16 hex chars)
    let high_hex: str = string_substring(normalized, 0, 16)
    *high = hex_to_int64(high_hex)
    
    // Extract low 64 bits (last 16 hex chars)
    let low_hex: str = string_substring(normalized, 16, 32)
    *low = hex_to_int64(low_hex)
    
    return true
}

// ========================================
// UUID UTILITY FUNCTIONS
// ========================================

// Format 32-char hex string as UUID (with hyphens)
fn uuid_format(hex_str: str): str {
    if string_len(hex_str) != UUID_HEX_LENGTH {
        return ""
    }
    
    let part1: str = string_substring(hex_str, 0, 8)
    let part2: str = string_substring(hex_str, 8, 12)
    let part3: str = string_substring(hex_str, 12, 16)
    let part4: str = string_substring(hex_str, 16, 20)
    let part5: str = string_substring(hex_str, 20, 32)
    
    return string_concat(part1, string_concat("-",
                       string_concat(part2, string_concat("-",
                       string_concat(part3, string_concat("-",
                       string_concat(part4, string_concat("-", part5))))))))
}

// Strip hyphens from UUID
fn uuid_strip_hyphens(uuid: str): str {
    if uuid == null {
        return ""
    }
    
    let result: str = ""
    let i: int64 = 0
    let len: int64 = string_len(uuid)
    
    while i < len {
        let char: str = string_char_at(uuid, i)
        if char != "-" {
            result = string_concat(result, char)
        }
        i = i + 1
    }
    
    return result
}

// Set version nibble in UUID
fn uuid_set_version(hex_str: str, version: int64): str {
    if string_len(hex_str) != UUID_HEX_LENGTH {
        return hex_str
    }
    
    // Version is at position 12 (6th byte, high nibble)
    let version_hex: str = int64_to_hex(version & 0x0F)
    let result: str = string_substring(hex_str, 0, 12)
    result = string_concat(result, version_hex)
    result = string_concat(result, string_substring(hex_str, 13, 32))
    
    return result
}

// Set variant bits in UUID
fn uuid_set_variant(hex_str: str): str {
    if string_len(hex_str) != UUID_HEX_LENGTH {
        return hex_str
    }
    
    // Variant is at position 16 (8th byte, high bits)
    let variant_char: str = string_char_at(hex_str, 16)
    let variant_val: int64 = hex_char_to_int(variant_char)
    
    // Set variant to RFC 4122 (10xx)
    variant_val = (variant_val & 0x3) | 0x8
    
    let variant_hex: str = int64_to_hex(variant_val)
    let result: str = string_substring(hex_str, 0, 16)
    result = string_concat(result, variant_hex)
    result = string_concat(result, string_substring(hex_str, 17, 32))
    
    return result
}

// Get timestamp for UUID v1
fn uuid_get_timestamp(): int64 {
    // Get current time
    let now_ms: int64 = time_now_ms()
    
    // Convert to 100-nanosecond intervals since Unix epoch
    let unix_timestamp: int64 = now_ms * 10000
    
    // Add offset from Gregorian epoch (Oct 15, 1582) to Unix epoch (Jan 1, 1970)
    // This is 122192928000000000 (100ns intervals)
    let gregorian_offset: int64 = 122192928000000000
    
    return unix_timestamp + gregorian_offset
}

// ========================================
// HELPER FUNCTIONS
// ========================================

// Check if character is a hex digit
fn is_hex_char(char: str): bool {
    if char == null || string_len(char) != 1 {
        return false
    }
    
    let c: str = string_to_upper(char)
    return (c >= "0" && c <= "9") || (c >= "A" && c <= "F")
}

// Convert hex character to integer
fn hex_char_to_int(char: str): int64 {
    if char == null || string_len(char) != 1 {
        return 0
    }
    
    let c: str = string_to_upper(char)
    
    if c >= "0" && c <= "9" {
        return string_char_code(c) - string_char_code("0")
    }
    if c >= "A" && c <= "F" {
        return string_char_code(c) - string_char_code("A") + 10
    }
    
    return 0
}

// Convert hex string to int64
fn hex_to_int64(hex: str): int64 {
    if hex == null {
        return 0
    }
    
    let result: int64 = 0
    let i: int64 = 0
    let len: int64 = string_len(hex)
    
    while i < len {
        let char: str = string_char_at(hex, i)
        let digit: int64 = hex_char_to_int(char)
        result = result * 16 + digit
        i = i + 1
    }
    
    return result
}

// Convert int64 to hex string
fn int64_to_hex(value: int64): str {
    if value == 0 {
        return "0"
    }
    
    let hex_chars: str = "0123456789ABCDEF"
    let result: str = ""
    let v: int64 = value
    
    // Handle negative values
    if v < 0 {
        v = 0 - v
    }
    
    while v > 0 {
        let digit: int64 = v % 16
        let hex_char: str = string_char_at(hex_chars, digit)
        result = string_concat(hex_char, result)
        v = v / 16
    }
    
    return result
}

// Get character code
fn string_char_code(char: str): int64 {
    // Built-in function - implemented in runtime
    return __builtin_char_code(char)
}

// Pad string on left
fn string_pad_left(s: str, length: int64, pad_char: str): str {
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

// Convert string to uppercase
pub fn string_to_upper(s: str): str {
    // Built-in function
    return __builtin_to_upper(s)
}
