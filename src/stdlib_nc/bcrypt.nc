// Noodle Standard Library - Bcrypt Module
// Password hashing using bcrypt algorithm
// Copyright (c) 2026 Michael van Erp

// ============================================
// BCRYPT CONSTANTS
// ============================================

// Valid cost factors (4-31)
let BCRYPT_MIN_COST: int = 4
let BCRYPT_MAX_COST: int = 31
let BCRYPT_DEFAULT_COST: int = 12

// Hash length constants
let BCRYPT_HASH_LENGTH: int = 60   // Full hash string length
let BCRYPT_SALT_LENGTH: int = 29   // Salt portion length (including $2b$XX$)
let BCRYPT_KEY_LENGTH: int = 24    // Key portion length

// Version identifiers
let BCRYPT_VERSION_2A: str = "2a"
let BCRYPT_VERSION_2B: str = "2b"
let BCRYPT_VERSION_2X: str = "2x"
let BCRYPT_VERSION_2Y: str = "2y"

// ============================================
// BCRYPT HASHING
// ============================================

// Hash password with bcrypt using specified cost
// cost: work factor (4-31), higher = slower = more secure
pub fn hash(password: str, cost: int): str {
    // Validate cost factor
    if (cost < BCRYPT_MIN_COST) { cost = BCRYPT_MIN_COST }
    if (cost > BCRYPT_MAX_COST) { cost = BCRYPT_MAX_COST }
    return __builtin_crypto_bcrypt_hash(password, cost)

}
// Hash password with default cost (12)
fn hash_default(password: str): str {
    return hash(password, BCRYPT_DEFAULT_COST)

}
// Hash password with custom cost and version
fn hash_with_version(password: str, cost: int, version: str): str {
    // The version is typically handled by the builtin
    // This function validates inputs
    if (cost < BCRYPT_MIN_COST) { cost = BCRYPT_MIN_COST }
    if (cost > BCRYPT_MAX_COST) { cost = BCRYPT_MAX_COST }
    return __builtin_crypto_bcrypt_hash(password, cost)

}
// Hash password with generated salt
fn hash_with_salt(password: str, salt: str, cost: int): str {
    return __builtin_crypto_bcrypt_hash_with_salt(password, salt, cost)

}
// ============================================
// BCRYPT VERIFICATION
// ============================================

// Verify password against bcrypt hash
pub fn verify(password: str, hash: str): bool {
    return __builtin_crypto_bcrypt_verify(password, hash)

}
// Verify and return true if password needs rehash
fn verify_and_needs_rehash(password: str, hash: str, desired_cost: int): bool {
    if (!verify(password, hash)) { return false }
    return get_cost(hash) != desired_cost

}
// Safe verify (always performs hash operation to prevent timing attacks)
fn safe_verify(password: str, hash: str): bool {
    return __builtin_crypto_bcrypt_verify(password, hash)

}
// ============================================
// BCRYPT HASH PARSING
// ============================================

// Get version from bcrypt hash
fn get_version(hash: str): str {
    if (__builtin_string_length(hash) < 4) { return "" }
    return __builtin_string_substring(hash, 1, 2)

}
// Get cost factor from bcrypt hash
fn get_cost(hash: str): int {
    if (__builtin_string_length(hash) < 7) { return 0 }
    let cost_str: str = __builtin_string_substring(hash, 4, 2)
    return __builtin_string_to_int(cost_str)

}
// Get salt portion from bcrypt hash
fn get_salt(hash: str): str {
    if (__builtin_string_length(hash) < BCRYPT_SALT_LENGTH) { return "" }
    return __builtin_string_substring(hash, 0, BCRYPT_SALT_LENGTH)

}
// Get key/hash portion from bcrypt hash
fn get_key(hash: str): str {
    if (__builtin_string_length(hash) < BCRYPT_HASH_LENGTH) { return "" }
    return __builtin_string_substring(hash, BCRYPT_SALT_LENGTH, BCRYPT_KEY_LENGTH)

}
// ============================================
// BCRYPT VALIDATION
// ============================================

// Check if string is valid bcrypt hash format
fn is_valid_hash(hash: str): bool {
    let length: int = __builtin_string_length(hash)
    if (length != BCRYPT_HASH_LENGTH) { return false }
    
    // Check prefix
    if (!__builtin_string_starts_with(hash, "$2")) { return false }
    
    // Check version character
    let version_char: str = __builtin_string_char_at(hash, 2)
    if (version_char != "a" && version_char != "b" && version_char != "x" && version_char != "y") { return false }
    
    // Check dollar sign after version
    if (__builtin_string_char_at(hash, 3) != "$") { return false }
    
    // Check cost is two digits
    let cost_str: str = __builtin_string_substring(hash, 4, 2)
    let cost: int = __builtin_string_to_int(cost_str)
    if (cost < BCRYPT_MIN_COST || cost > BCRYPT_MAX_COST) { return false }
    
    // Check dollar sign after cost
    if (__builtin_string_char_at(hash, 6) != "$") { return false }
    
    return true

}
// Check if cost factor is valid
fn is_valid_cost(cost: int): bool {
    return cost >= BCRYPT_MIN_COST && cost <= BCRYPT_MAX_COST

}
// ============================================
// BCRYPT SALT GENERATION
// ============================================

// Generate bcrypt-compatible salt
pub fn generate_salt(): str {
    return __builtin_crypto_bcrypt_generate_salt(BCRYPT_DEFAULT_COST)

}
// Generate bcrypt salt with specified cost
fn generate_salt_with_cost(cost: int): str {
    if (cost < BCRYPT_MIN_COST) { cost = BCRYPT_MIN_COST }
    if (cost > BCRYPT_MAX_COST) { cost = BCRYPT_MAX_COST }
    return __builtin_crypto_bcrypt_generate_salt(cost)

}
// ============================================
// COST FACTOR UTILITIES
// ============================================

// Calculate recommended cost based on target time (ms)
// Higher cost = more secure but slower
fn calculate_cost_for_time(target_ms: int): int {
    // This is a rough estimate; actual times vary by hardware
    // Cost 10 ≈ 100ms, Cost 12 ≈ 400ms, Cost 14 ≈ 1.5s
    if (target_ms <= 100) { return 10 }
    if (target_ms <= 250) { return 11 }
    if (target_ms <= 500) { return 12 }
    if (target_ms <= 1000) { return 13 }
    if (target_ms <= 2000) { return 14 }
    return 15

}
// Estimate hash time for given cost (in milliseconds)
fn estimate_time(cost: int): int {
    // Rough estimate based on 2^cost iterations
    // Base time ~0.1ms at cost 4
    let base: float = 0.1
    let iterations: int = 1
    let i: int = 0
    while (i < cost - 4):
        iterations = iterations * 2
        i = i + 1
    return __builtin_float_to_int(base * __builtin_int_to_float(iterations))

}
// Check if hash needs upgrade to higher cost
fn needs_upgrade(hash: str, desired_cost: int): bool {
    return get_cost(hash) < desired_cost

}
// ============================================
// PASSWORD VALIDATION
// ============================================

// Minimum password length for bcrypt
let MIN_PASSWORD_LENGTH: int = 8
let MAX_PASSWORD_LENGTH: int = 72  // bcrypt truncates at 72 bytes

// Check if password meets minimum requirements
fn is_valid_password(password: str): bool {
    let length: int = __builtin_string_length(password)
    return length >= MIN_PASSWORD_LENGTH && length <= MAX_PASSWORD_LENGTH

}
// Get password strength score (0-4)
fn password_strength(password: str): int {
    let score: int = 0
    let length: int = __builtin_string_length(password)
    
    // Length check
    if (length >= 8) { score = score + 1 }
    if (length >= 12) { score = score + 1 }
    if (length >= 16) { score = score + 1 }
    
    // Character variety check
    let has_lower: bool = false
    let has_upper: bool = false
    let has_digit: bool = false
    let has_special: bool = false
    
    let i: int = 0
    while (i < length):
        let c: int = __builtin_string_char_code(password, i)
        if (c >= 97 && c <= 122) { has_lower = true }
        if (c >= 65 && c <= 90) { has_upper = true }
        if (c >= 48 && c <= 57) { has_digit = true }
        if (c < 48 || (c > 57 && c < 65) || (c > 90 && c < 97) || c > 122) { has_special = true }
        i = i + 1
    
    if (has_lower && has_upper) { score = score + 1 }
    if (has_digit) { score = score + 1 }
    if (has_special) { score = score + 1 }
    
    // Cap at 4
    if (score > 4) { score = 4 }
    return score

}
// Get password strength description
fn password_strength_desc(password: str): str {
    let score: int = password_strength(password)
    if (score == 0) { return "very weak" }
    if (score == 1) { return "weak" }
    if (score == 2) { return "fair" }
    if (score == 3) { return "strong" }
    return "very strong"

}
// ============================================
// PASSWORD HASHING WORKFLOW
// ============================================

// Hash password with automatic salt generation
// Returns hash string ready for storage
pub fn hash_password(password: str): str {
    return hash_default(password)

}
// Hash password with custom cost
fn hash_password_with_cost(password: str, cost: int): str {
    return hash(password, cost)

}
// Verify password against stored hash
pub fn verify_password(password: str, stored_hash: str): bool {
    return verify(password, stored_hash)

}
// Rehash password if needed (upgrade cost)
fn rehash_if_needed(password: str, stored_hash: str, desired_cost: int): str {
    if (!verify(password, stored_hash)) { return "" }
    if (get_cost(stored_hash) >= desired_cost) { return stored_hash }
    return hash(password, desired_cost)

}
// ============================================
// BATCH OPERATIONS
// ============================================

// Hash multiple passwords
fn hash_passwords(passwords: [str], cost: int): [str] {
    let count: int = __builtin_array_length_str(passwords)
    let results: [str] = __builtin_array_create_str(count, "")
    let i: int = 0
    while (i < count) {
        let hash_val: str = hash(__builtin_array_get_str(passwords, i), cost)
        __builtin_array_set_str(results, i, hash_val)
        i = i + 1
    }
    return results
}

// Verify password against multiple hashes (e.g., rotated keys)
fn verify_against_hashes(password: str, hashes: [str]): bool {
    let count: int = __builtin_array_length_str(hashes)
    let i: int = 0
    while (i < count):
        if (verify(password, __builtin_array_get_str(hashes, i))) { return true }
        i = i + 1
    return false

}
// ============================================
// CONSTANT-TIME OPERATIONS
// ============================================

// Constant-time string comparison
pub fn constant_time_compare(a: str, b: str): bool {
    return __builtin_crypto_constant_time_compare(a, b)

}
// Safe hash comparison
fn safe_compare_hash(hash_a: str, hash_b: str): bool {
    return constant_time_compare(hash_a, hash_b)

}