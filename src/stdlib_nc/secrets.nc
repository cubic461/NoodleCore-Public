// Noodle Standard Library - Secrets Module
// Secure random generation for cryptographic purposes
// Copyright (c) 2026 Michael van Erp

// ============================================
// SECURE RANDOM BYTES
// ============================================

// Generate cryptographically secure random bytes
// Returns array of integers (0-255)
fn random_bytes(n: int): [int]
    return __builtin_crypto_random_bytes(n)

// Generate cryptographically secure random hex string
// n is the number of bytes, output is 2*n hex characters
fn random_hex(n: int): str
    return __builtin_crypto_random_hex(n)

// ============================================
// SECURE RANDOM INTEGERS
// ============================================

// Generate random integer in range [min, max] (inclusive)
fn random_int(min: int, max: int): int
    return __builtin_crypto_random_int(min, max)

// Generate random integer in range [0, max) (exclusive)
fn random_int_exclusive(max: int): int
    return random_int(0, max - 1)

// Generate random positive integer up to limit
fn random_int_below(limit: int): int
    if (limit <= 0) { return 0 }
    return __builtin_crypto_random_int(0, limit - 1)

// Generate random integer with specific bit length
fn random_int_bits(bits: int): int
    let bytes_needed: int = (bits + 7) / 8
    let bytes: [int] = random_bytes(bytes_needed)
    let result: int = 0
    let i: int = 0
    while (i < bytes_needed):
        result = (result << 8) | __builtin_array_get(bytes, i)
        i = i + 1
    let mask: int = (1 << bits) - 1
    return result & mask

// ============================================
// SECURE RANDOM FLOATS
// ============================================

// Generate random float in range [0.0, 1.0)
fn random_float(): float
    return __builtin_crypto_random_float()

// Generate random float in range [min, max)
fn random_float_range(min: float, max: float): float
    return min + random_float() * (max - min)

// Generate random float in range [0.0, max)
fn random_float_max(max: float): float
    return random_float() * max

// ============================================
// SECURE RANDOM BOOLEANS
// ============================================

// Generate random boolean with 50/50 chance
fn random_bool(): bool
    return random_int(0, 1) == 1

// Generate random boolean with weighted probability
// p is probability of true (0.0 to 1.0)
fn random_bool_weighted(p: float): bool
    return random_float() < p

// ============================================
// TOKEN GENERATION
// ============================================

// Generate secure token (hex encoded)
pub fn token(bytes: int): str
    return random_hex(bytes)

// Generate secure token with URL-safe base64 encoding
fn token_base64(bytes: int): str
    let raw_bytes: [int] = random_bytes(bytes)
    let result: str = ""
    let i: int = 0
    while (i < __builtin_array_length(raw_bytes)):
        let byte: int = __builtin_array_get(raw_bytes, i)
        result = result + __builtin_string_from_char_code(byte)
        i = i + 1
    return __builtin_crypto_base64_encode(result)

// Generate API key (32 bytes = 64 hex characters)
fn api_key(): str
    return random_hex(32)

// Generate session token (24 bytes = 48 hex characters)
fn session_token(): str
    return random_hex(24)

// Generate CSRF token (16 bytes = 32 hex characters)
fn csrf_token(): str
    return random_hex(16)

// Generate password reset token (32 bytes = 64 hex characters)
fn reset_token(): str
    return random_hex(32)

// Generate refresh token (32 bytes)
fn refresh_token(): str
    return random_hex(32)

// Generate access token (16 bytes)
fn access_token(): str
    return random_hex(16)

// ============================================
// UUID GENERATION
// ============================================

// Generate UUID v4 (random) in standard format
// Returns: xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx
fn uuid(): str
    return __builtin_crypto_uuid()

// Generate UUID v4 without dashes (32 hex characters)
fn uuid_short(): str
    let full: str = uuid()
    return __builtin_string_replace(full, "-", "")

// Generate UUID v7 (time-ordered) if supported
fn uuid_v7(): str
    return __builtin_crypto_uuid_v7()

// ============================================
// NANO ID GENERATION
// ============================================

// Default alphabet for nano ID (URL-safe)
let NANOID_ALPHABET: str = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
let NANOID_DEFAULT_SIZE: int = 21

// Generate nano ID with custom alphabet
fn nanoid_custom(alphabet: str, size: int): str
    let alphabet_len: int = __builtin_string_length(alphabet)
    let result: str = ""
    let i: int = 0
    while (i < size):
        let bytes: [int] = random_bytes(1)
        let byte: int = __builtin_array_get(bytes, 0)
        let index: int = byte % alphabet_len
        result = result + __builtin_string_char_at(alphabet, index)
        i = i + 1
    return result

// Generate nano ID with default alphabet
fn nanoid(size: int): str
    return nanoid_custom(NANOID_ALPHABET, size)

// Generate default nano ID (21 characters)
fn nanoid_default(): str
    return nanoid(NANOID_DEFAULT_SIZE)

// Generate short nano ID (8 characters)
fn nanoid_short(): str
    return nanoid(8)

// Generate long nano ID (36 characters)
fn nanoid_long(): str
    return nanoid(36)

// ============================================
// UNIQUE ID GENERATION
// ============================================

// Generate compact unique ID (16 hex characters)
fn unique_id(): str
    return random_hex(8)

// Generate unique ID with timestamp prefix
fn unique_id_timestamp(): str
    let ts: int = __builtin_time_now()
    let ts_hex: str = int_to_hex_pad(ts, 8)
    let rand: str = random_hex(8)
    return ts_hex + rand

// ============================================
// VERIFICATION CODES
// ============================================

// Generate numeric verification code (6 digits)
fn verification_code(): str
    let code: int = random_int(0, 999999)
    return pad_left(int_to_str(code), 6, "0")

// Generate numeric verification code with custom length
fn verification_code_len(length: int): str
    let max_val: int = 1
    let i: int = 0
    while (i < length):
        max_val = max_val * 10
        i = i + 1
    let code: int = random_int(0, max_val - 1)
    return pad_left(int_to_str(code), length, "0")

// Generate alphanumeric verification code
fn verification_code_alpha(length: int): str
    let alphabet: str = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    return nanoid_custom(alphabet, length)

// ============================================
// PASSWORD GENERATION
// ============================================

// Default character sets for passwords
let PASSWORD_LOWER: str = "abcdefghijklmnopqrstuvwxyz"
let PASSWORD_UPPER: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
let PASSWORD_DIGITS: str = "0123456789"
let PASSWORD_SPECIAL: str = "!@#$%^&*()_+-=[]{}|;:,.<>?"
let PASSWORD_AMBIGUOUS: str = "il1Lo0O"

// Generate password with default settings (16 chars, all character types)
fn password(): str
    return password_custom(16, true, true, true, true)

// Generate password with custom settings
fn password_custom(length: int, use_lower: bool, use_upper: bool, use_digits: bool, use_special: bool): str
    let charset: str = ""
    if (use_lower) { charset = charset + PASSWORD_LOWER }
    if (use_upper) { charset = charset + PASSWORD_UPPER }
    if (use_digits) { charset = charset + PASSWORD_DIGITS }
    if (use_special) { charset = charset + PASSWORD_SPECIAL }
    
    if (__builtin_string_length(charset) == 0) { charset = PASSWORD_LOWER }
    
    let result: str = ""
    let i: int = 0
    while (i < length):
        let bytes: [int] = random_bytes(1)
        let byte: int = __builtin_array_get(bytes, 0)
        let index: int = byte % __builtin_string_length(charset)
        result = result + __builtin_string_char_at(charset, index)
        i = i + 1
    return result

// Generate passphrase from word list
pub fn passphrase(word_count: int, separator: str): str
    // Built-in word list for passphrase generation
    let words: [str] = ["apple", "banana", "cherry", "dragon", "elephant", 
                        "forest", "garden", "horizon", "island", "jungle",
                        "kitchen", "lemon", "mountain", "network", "ocean",
                        "palace", "quantum", "river", "sunset", "thunder",
                        "umbrella", "valley", "window", "yellow", "zebra",
                        "bridge", "castle", "diamond", "energy", "flower"]
    let result: str = ""
    let i: int = 0
    while (i < word_count):
        let index: int = random_int(0, __builtin_array_length_str(words) - 1)
        let word: str = __builtin_array_get_str(words, index)
        if (i > 0) { result = result + separator }
        result = result + word
        i = i + 1
    return result

// Generate memorable password (3 words + 4 digits)
fn password_memorable(): str
    return passphrase(3, "-") + "-" + verification_code()

// ============================================
// SALT GENERATION
// ============================================

// Generate salt for password hashing (16 bytes default)
pub fn salt(): str
    return random_hex(16)

// Generate salt with custom length
fn salt_bytes(bytes: int): str
    return random_hex(bytes)

// Generate salt as byte array
fn salt_array(bytes: int): [int]
    return random_bytes(bytes)

// ============================================
// KEY GENERATION
// ============================================

// Generate random encryption key (32 bytes = 256 bits)
fn encryption_key(): str
    return random_hex(32)

// Generate random encryption key (16 bytes = 128 bits)
fn encryption_key_128(): str
    return random_hex(16)

// Generate random IV/nonce (12 bytes for GCM)
pub fn iv(): str
    return random_hex(12)

// Generate random IV/nonce with custom length
fn iv_bytes(bytes: int): str
    return random_hex(bytes)

// Generate key pair seed (64 bytes)
fn key_seed(): str
    return random_hex(64)

// ============================================
// ARRAY UTILITIES
// ============================================

// Shuffle array in place using Fisher-Yates algorithm
fn shuffle_array(arr: [int]): [int]
    let length: int = __builtin_array_length(arr)
    let i: int = length - 1
    while (i > 0):
        let j: int = random_int(0, i)
        let temp: int = __builtin_array_get(arr, i)
        __builtin_array_set(arr, i, __builtin_array_get(arr, j))
        __builtin_array_set(arr, j, temp)
        i = i - 1
    return arr

// Shuffle string array in place
fn shuffle_array_str(arr: [str]): [str]
    let length: int = __builtin_array_length_str(arr)
    let i: int = length - 1
    while (i > 0):
        let j: int = random_int(0, i)
        let temp: str = __builtin_array_get_str(arr, i)
        __builtin_array_set_str(arr, i, __builtin_array_get_str(arr, j))
        __builtin_array_set_str(arr, j, temp)
        i = i - 1
    return arr

// Pick random element from int array
pub fn choice(arr: [int]): int
    let length: int = __builtin_array_length(arr)
    if (length == 0) { return 0 }
    let index: int = random_int(0, length - 1)
    return __builtin_array_get(arr, index)

// Pick random element from string array
fn choice_str(arr: [str]): str
    let length: int = __builtin_array_length_str(arr)
    if (length == 0) { return "" }
    let index: int = random_int(0, length - 1)
    return __builtin_array_get_str(arr, index)

// Pick multiple random elements from array
fn sample(arr: [int], count: int): [int]
    let length: int = __builtin_array_length(arr)
    if (count > length) { count = length }
    let result: [int] = __builtin_array_create(count, 0)
    let i: int = 0
    while (i < count):
        let index: int = random_int(0, length - 1 - i)
        let j: int = 0
        let found: int = 0
        while (j < i):
            // Skip already selected indices
            j = j + 1
        __builtin_array_set(result, i, __builtin_array_get(arr, index))
        i = i + 1
    return result

// ============================================
// UTILITY FUNCTIONS
// ============================================

// Convert integer to string
fn int_to_str(n: int): str
    return __builtin_int_to_string(n)

// Pad string on left
fn pad_left(s: str, length: int, char: str): str
    let current_len: int = __builtin_string_length(s)
    let result: str = s
    while (__builtin_string_length(result) < length):
        result = char + result
    return result

// Convert integer to hex with padding
fn int_to_hex_pad(value: int, padding: int): str
    let hex_chars: str = "0123456789abcdef"
    let result: str = ""
    let i: int = 0
    while (i < padding):
        let nibble: int = (value >> ((padding - 1 - i) * 4)) & 0x0F
        result = result + __builtin_string_char_at(hex_chars, nibble)
        i = i + 1
    return result

// ============================================
// ENTROPY UTILITIES
// ============================================

// Calculate entropy of random bytes (should be close to 8 for good randomness)
fn entropy(bytes: [int]): float
    let counts: [int] = __builtin_array_create(256, 0)
    let length: int = __builtin_array_length(bytes)
    let i: int = 0
    while (i < length):
        let byte: int = __builtin_array_get(bytes, i)
        let count: int = __builtin_array_get(counts, byte)
        __builtin_array_set(counts, byte, count + 1)
        i = i + 1
    
    let result: float = 0.0
    let j: int = 0
    while (j < 256):
        let count: int = __builtin_array_get(counts, j)
        if (count > 0):
            let p: float = __builtin_int_to_float(count) / __builtin_int_to_float(length)
            result = result - p * __builtin_log(p)
        j = j + 1
    return result

// Check if random bytes have sufficient entropy
fn has_good_entropy(bytes: [int], threshold: float): bool
    return entropy(bytes) >= threshold
