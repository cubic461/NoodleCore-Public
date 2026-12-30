// Noodle Standard Library - Crypto Module
// Cryptographic operations
// Copyright (c) 2026 Michael van Erp

// ============================================
// HASH CONSTANTS
// ============================================

// Hash algorithm identifiers
let HASH_MD5: int = 1
let HASH_SHA1: int = 2
let HASH_SHA256: int = 3
let HASH_SHA512: int = 4
let HASH_SHA3_256: int = 5
let HASH_SHA3_512: int = 6
let HASH_BLAKE2B: int = 7
let HASH_BLAKE2S: int = 8

// Hash output lengths in bytes
let MD5_LENGTH: int = 16
let SHA1_LENGTH: int = 20
let SHA256_LENGTH: int = 32
let SHA512_LENGTH: int = 64
let SHA3_256_LENGTH: int = 32
let SHA3_512_LENGTH: int = 64
let BLAKE2B_LENGTH: int = 64
let BLAKE2S_LENGTH: int = 32

// ============================================
// BASIC HASH FUNCTIONS
// ============================================

// Calculate MD5 hash of string
// Returns 32-character hex string
pub fn md5(s: str): str
    return __builtin_crypto_md5(s)

// Calculate SHA-1 hash of string
// Returns 40-character hex string
pub fn sha1(s: str): str
    return __builtin_crypto_sha1(s)

// Calculate SHA-256 hash of string
// Returns 64-character hex string
pub fn sha256(s: str): str
    return __builtin_crypto_sha256(s)

// Calculate SHA-512 hash of string
// Returns 128-character hex string
pub fn sha512(s: str): str
    return __builtin_crypto_sha512(s)

// Calculate SHA3-256 hash of string
// Returns 64-character hex string
pub fn sha3_256(s: str): str
    return __builtin_crypto_sha3_256(s)

// Calculate SHA3-512 hash of string
// Returns 128-character hex string
pub fn sha3_512(s: str): str
    return __builtin_crypto_sha3_512(s)

// Calculate BLAKE2b hash of string
// Returns 128-character hex string
pub fn blake2b(s: str): str
    return __builtin_crypto_blake2b(s)

// Calculate BLAKE2s hash of string
// Returns 64-character hex string
pub fn blake2s(s: str): str
    return __builtin_crypto_blake2s(s)

// ============================================
// HASH WITH ALGORITHM SELECTION
// ============================================

// Hash string with specified algorithm
// algorithm: HASH_MD5, HASH_SHA1, HASH_SHA256, etc.
fn hash(s: str, algorithm: int): str
    if (algorithm == HASH_MD5) { return md5(s) }
    if (algorithm == HASH_SHA1) { return sha1(s) }
    if (algorithm == HASH_SHA256) { return sha256(s) }
    if (algorithm == HASH_SHA512) { return sha512(s) }
    if (algorithm == HASH_SHA3_256) { return sha3_256(s) }
    if (algorithm == HASH_SHA3_512) { return sha3_512(s) }
    if (algorithm == HASH_BLAKE2B) { return blake2b(s) }
    if (algorithm == HASH_BLAKE2S) { return blake2s(s) }
    return ""

// Get output length for hash algorithm in bytes
fn hash_length(algorithm: int): int
    if (algorithm == HASH_MD5) { return MD5_LENGTH }
    if (algorithm == HASH_SHA1) { return SHA1_LENGTH }
    if (algorithm == HASH_SHA256) { return SHA256_LENGTH }
    if (algorithm == HASH_SHA512) { return SHA512_LENGTH }
    if (algorithm == HASH_SHA3_256) { return SHA3_256_LENGTH }
    if (algorithm == HASH_SHA3_512) { return SHA3_512_LENGTH }
    if (algorithm == HASH_BLAKE2B) { return BLAKE2B_LENGTH }
    if (algorithm == HASH_BLAKE2S) { return BLAKE2S_LENGTH }
    return 0

// Get hex string length for hash algorithm
fn hash_hex_length(algorithm: int): int
    return hash_length(algorithm) * 2

// ============================================
// RANDOM NUMBER GENERATION
// ============================================

// Generate random bytes as array of integers (0-255)
pub fn random_bytes(n: int): [int]
    return __builtin_crypto_random_bytes(n)

// Generate random hex string of specified length
// n is the number of bytes, output is 2*n hex characters
pub fn random_hex(n: int): str
    return __builtin_crypto_random_hex(n)

// Generate random integer in range [min, max] (inclusive)
pub fn random_int(min: int, max: int): int
    return __builtin_crypto_random_int(min, max)

// Generate random float in range [0.0, 1.0)
pub fn random_float(): float
    return __builtin_crypto_random_float()

// Generate random float in range [min, max)
pub fn random_float_range(min: float, max: float): float
    return min + random_float() * (max - min)

// Generate random boolean with 50/50 chance
pub fn random_bool(): bool
    return random_int(0, 1) == 1

// Generate random boolean with weighted probability
// p is probability of true (0.0 to 1.0)
pub fn random_bool_weighted(p: float): bool
    return random_float() < p

// Shuffle array in place using Fisher-Yates algorithm
pub fn shuffle_array(arr: [int]): [int]
    let length: int = __builtin_array_length(arr)
    let i: int = length - 1
    while (i > 0):
        let j: int = random_int(0, i)
        let temp: int = __builtin_array_get(arr, i)
        __builtin_array_set(arr, i, __builtin_array_get(arr, j))
        __builtin_array_set(arr, j, temp)
        i = i - 1
    return arr

// Pick random element from array
fn random_choice(arr: [int]): int
    let length: int = __builtin_array_length(arr)
    if (length == 0) { return 0 }
    let index: int = random_int(0, length - 1)
    return __builtin_array_get(arr, index)

// Pick random element from string array
fn random_choice_str(arr: [str]): str
    let length: int = __builtin_array_length_str(arr)
    if (length == 0) { return "" }
    let index: int = random_int(0, length - 1)
    return __builtin_array_get_str(arr, index)

// ============================================
// UUID GENERATION
// ============================================

// Generate UUID v4 (random) in standard format
// Returns: xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx
pub fn uuid(): str
    return __builtin_crypto_uuid()

// Generate UUID v4 without dashes (32 hex characters)
pub fn uuid_short(): str
    let full: str = uuid()
    // Remove dashes from positions 8, 13, 18, 23
    return __builtin_string_replace(full, "-", "")

// Generate UUID v7 (time-ordered) if supported
// Falls back to v4 if not available
pub fn uuid_v7(): str
    return __builtin_crypto_uuid_v7()

// Generate compact unique ID (16 hex characters)
pub fn unique_id(): str
    return random_hex(8)

// Generate nano ID style unique identifier
// Default 21 characters using URL-safe alphabet
pub fn nanoid(size: int): str
    let alphabet: str = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
    let result: str = ""
    let i: int = 0
    while (i < size):
        let bytes: [int] = random_bytes(1)
        let byte: int = __builtin_array_get(bytes, 0)
        let index: int = byte % 64
        result = result + __builtin_string_char_at(alphabet, index)
        i = i + 1
    return result

// Generate default nano ID (21 characters)
pub fn nanoid_default(): str
    return nanoid(21)

// ============================================
// PASSWORD HASHING
// ============================================

// Password hashing constants
let PASSWORD_HASH_DEFAULT: int = 0
let PASSWORD_HASH_BCRYPT: int = 1
let PASSWORD_HASH_ARGON2: int = 2
let PASSWORD_HASH_SCRYPT: int = 3

// Generate salt for password hashing
// Default 16 bytes (32 hex characters)
fn generate_salt(bytes: int): str
    return random_hex(bytes)

// Generate default salt (16 bytes)
fn generate_salt_default(): str
    return generate_salt(16)

// Hash password with salt using secure algorithm
// Returns hash string suitable for storage
fn hash_password(password: str, salt: str): str
    return __builtin_crypto_hash_password(password, salt)

// Hash password with automatic salt generation
// Returns object with hash and salt
fn hash_password_auto(password: str): str
    let salt: str = generate_salt_default()
    let hash: str = hash_password(password, salt)
    return salt + ":" + hash

// Verify password against stored hash
fn verify_password(password: str, hash: str): bool
    return __builtin_crypto_verify_password(password, hash)

// Verify password with separate salt
fn verify_password_with_salt(password: str, salt: str, hash: str): bool
    let computed: str = hash_password(password, salt)
    return constant_time_compare(computed, hash)

// Hash password with bcrypt (cost factor 4-31)
fn bcrypt_hash(password: str, cost: int): str
    return __builtin_crypto_bcrypt_hash(password, cost)

// Verify password against bcrypt hash
fn bcrypt_verify(password: str, hash: str): bool
    return __builtin_crypto_bcrypt_verify(password, hash)

// ============================================
// HMAC (KEYED-HASHING)
// ============================================

// Calculate HMAC-SHA256
pub fn hmac_sha256(key: str, message: str): str
    return __builtin_crypto_hmac_sha256(key, message)

// Calculate HMAC-SHA512
pub fn hmac_sha512(key: str, message: str): str
    return __builtin_crypto_hmac_sha512(key, message)

// Calculate HMAC-MD5 (not recommended for security)
pub fn hmac_md5(key: str, message: str): str
    return __builtin_crypto_hmac_md5(key, message)

// Calculate HMAC-SHA1
pub fn hmac_sha1(key: str, message: str): str
    return __builtin_crypto_hmac_sha1(key, message)

// Calculate HMAC with specified algorithm
pub fn hmac(key: str, message: str, algorithm: int): str
    if (algorithm == HASH_MD5) { return hmac_md5(key, message) }
    if (algorithm == HASH_SHA1) { return hmac_sha1(key, message) }
    if (algorithm == HASH_SHA256) { return hmac_sha256(key, message) }
    if (algorithm == HASH_SHA512) { return hmac_sha512(key, message) }
    return ""

// ============================================
// CONSTANT-TIME OPERATIONS
// ============================================

// Compare two strings in constant time (prevents timing attacks)
fn constant_time_compare(a: str, b: str): bool
    return __builtin_crypto_constant_time_compare(a, b)

// Compare two byte arrays in constant time
fn constant_time_compare_bytes(a: [int], b: [int]): bool
    let len_a: int = __builtin_array_length(a)
    let len_b: int = __builtin_array_length(b)

    // Length mismatch still leaks, but that's acceptable
    if (len_a != len_b) { return false }

    let result: int = 0
    let i: int = 0
    while (i < len_a):
        let byte_a: int = __builtin_array_get(a, i)
        let byte_b: int = __builtin_array_get(b, i)
        result = result | (byte_a ^ byte_b)
        i = i + 1
    return result == 0

// ============================================
// FILE HASHING
// ============================================

// Calculate MD5 hash of file contents
fn file_hash_md5(path: str): str
    return __builtin_crypto_file_hash_md5(path)

// Calculate SHA-256 hash of file contents
fn file_hash_sha256(path: str): str
    return __builtin_crypto_file_hash_sha256(path)

// Calculate SHA-512 hash of file contents
fn file_hash_sha512(path: str): str
    return __builtin_crypto_file_hash_sha512(path)

// Calculate SHA-1 hash of file contents
fn file_hash_sha1(path: str): str
    return __builtin_crypto_file_hash_sha1(path)

// Calculate BLAKE2b hash of file contents
fn file_hash_blake2b(path: str): str
    return __builtin_crypto_file_hash_blake2b(path)

// Hash file with specified algorithm
fn file_hash(path: str, algorithm: int): str
    if (algorithm == HASH_MD5) { return file_hash_md5(path) }
    if (algorithm == HASH_SHA1) { return file_hash_sha1(path) }
    if (algorithm == HASH_SHA256) { return file_hash_sha256(path) }
    if (algorithm == HASH_SHA512) { return file_hash_sha512(path) }
    if (algorithm == HASH_BLAKE2B) { return file_hash_blake2b(path) }
    return ""

// Verify file integrity against expected hash
fn file_verify_hash(path: str, expected_hash: str, algorithm: int): bool
    let computed: str = file_hash(path, algorithm)
    return constant_time_compare(computed, expected_hash)

// Verify file against MD5 checksum
fn file_verify_md5(path: str, expected: str): bool
    return file_verify_hash(path, expected, HASH_MD5)

// Verify file against SHA-256 checksum
fn file_verify_sha256(path: str, expected: str): bool
    return file_verify_hash(path, expected, HASH_SHA256)

// ============================================
// ENCODING/DECODING UTILITIES
// ============================================

// Encode bytes to base64 string
fn base64_encode(data: str): str
    return __builtin_crypto_base64_encode(data)

// Decode base64 string to bytes
fn base64_decode(data: str): str
    return __builtin_crypto_base64_decode(data)

// Encode URL-safe base64 (no padding)
fn base64url_encode(data: str): str
    let encoded: str = base64_encode(data)
    let result: str = __builtin_string_replace(encoded, "+", "-")
    result = __builtin_string_replace(result, "/", "_")
    result = __builtin_string_replace(result, "=", "")
    return result

// Decode URL-safe base64
fn base64url_decode(data: str): str
    // Add back padding if needed
    let padding: int = __builtin_string_length(data) % 4
    if (padding > 0):
        let i: int = 0
        while (i < 4 - padding):
            data = data + "="
            i = i + 1
    let result: str = __builtin_string_replace(data, "-", "+")
    result = __builtin_string_replace(result, "_", "/")
    return base64_decode(result)

// Encode bytes to hex string
fn hex_encode(bytes: [int]): str
    let hex_chars: str = "0123456789abcdef"
    let result: str = ""
    let i: int = 0
    let length: int = __builtin_array_length(bytes)
    while (i < length):
        let byte: int = __builtin_array_get(bytes, i)
        let high: int = (byte >> 4) & 0x0F
        let low: int = byte & 0x0F
        result = result + __builtin_string_char_at(hex_chars, high)
        result = result + __builtin_string_char_at(hex_chars, low)
        i = i + 1
    return result

// Decode hex string to bytes
fn hex_decode(hex: str): [int]
    let length: int = __builtin_string_length(hex)
    let bytes: [int] = __builtin_array_create(length / 2, 0)
    let i: int = 0
    let j: int = 0
    while (i < length):
        let high: int = hex_char_to_int(__builtin_string_char_at(hex, i))
        let low: int = hex_char_to_int(__builtin_string_char_at(hex, i + 1))
        let byte: int = (high << 4) | low
        __builtin_array_set(bytes, j, byte)
        i = i + 2
        j = j + 1
    return bytes

// Convert hex character to integer value
pub fn hex_char_to_int(c: str): int
    let code: int = __builtin_string_char_code(c, 0)
    if (code >= 48 && code <= 57) { return code - 48 }      // 0-9
    if (code >= 65 && code <= 70) { return code - 55 }      // A-F
    if (code >= 97 && code <= 102) { return code - 87 }     // a-f
    return 0

// ============================================
// KEY DERIVATION
// ============================================

// Derive key from password using PBKDF2
// NOO-2459: 5e arg alg=3 (HMAC-SHA256) is verplicht sinds de echte implementatie
pub fn pbkdf2(password: str, salt: str, iterations: int, key_length: int): str
    return __builtin_crypto_pbkdf2(password, salt, iterations, key_length, 3)

// Derive key with default parameters (100000 iterations, 32 bytes)
pub fn pbkdf2_default(password: str, salt: str): str
    return pbkdf2(password, salt, 100000, 32)

// Derive key from password using scrypt
fn scrypt(password: str, salt: str, n: int, r: int, p: int, key_length: int): str
    return __builtin_crypto_scrypt(password, salt, n, r, p, key_length)

// Derive key with scrypt default parameters
fn scrypt_default(password: str, salt: str): str
    // N=16384, r=8, p=1, key_length=32
    return scrypt(password, salt, 16384, 8, 1, 32)

// Derive key using HKDF
pub fn hkdf(hash_algo: int, ikm: str, salt: str, info: str, length: int): str
    return __builtin_crypto_hkdf(hash_algo, ikm, salt, info, length)

// ============================================
// SIMPLE ENCRYPTION/DECRYPTION
// ============================================

// Symmetric encryption constants
let CIPHER_AES_128_GCM: int = 1
let CIPHER_AES_256_GCM: int = 2
let CIPHER_CHACHA20_POLY1305: int = 3

// Encrypt data with key using AES-256-GCM
// Returns base64 encoded ciphertext with nonce and tag
pub fn encrypt(plaintext: str, key: str): str
    return __builtin_crypto_encrypt(plaintext, key)

// Decrypt data with key using AES-256-GCM
pub fn decrypt(ciphertext: str, key: str): str
    return __builtin_crypto_decrypt(ciphertext, key)

// Encrypt with specified cipher
pub fn encrypt_with(plaintext: str, key: str, cipher: int): str
    return __builtin_crypto_encrypt_with(plaintext, key, cipher)

// Decrypt with specified cipher
pub fn decrypt_with(ciphertext: str, key: str, cipher: int): str
    return __builtin_crypto_decrypt_with(ciphertext, key, cipher)

// Generate random encryption key (32 bytes = 256 bits)
fn generate_key(): str
    return random_hex(32)

// Generate random IV/nonce (12 bytes for GCM)
pub fn generate_iv(): str
    return random_hex(12)

// ============================================
// HASH UTILITIES
// ============================================

// Check if string is valid hex
pub fn is_hex(s: str): bool
    let length: int = __builtin_string_length(s)
    if (length == 0) { return false }
    let i: int = 0
    while (i < length):
        let c: int = __builtin_string_char_code(s, i)
        let is_digit: bool = c >= 48 && c <= 57
        let is_upper: bool = c >= 65 && c <= 70
        let is_lower: bool = c >= 97 && c <= 102
        if (!is_digit && !is_upper && !is_lower) { return false }
        i = i + 1
    return true

// Check if string looks like valid MD5 hash
fn is_valid_md5(s: str): bool
    return __builtin_string_length(s) == 32 && is_hex(s)

// Check if string looks like valid SHA-256 hash
fn is_valid_sha256(s: str): bool
    return __builtin_string_length(s) == 64 && is_hex(s)

// Check if string looks like valid SHA-512 hash
fn is_valid_sha512(s: str): bool
    return __builtin_string_length(s) == 128 && is_hex(s)

// ============================================
// CHECKSUM CALCULATIONS
// ============================================

// Calculate CRC32 checksum
fn crc32(data: str): int
    return __builtin_crypto_crc32(data)

// Calculate CRC32 and return as hex string
fn crc32_hex(data: str): str
    let checksum: int = crc32(data)
    return int_to_hex(checksum, 8)

// Calculate Adler-32 checksum
fn adler32(data: str): int
    return __builtin_crypto_adler32(data)

// Calculate simple checksum (sum of bytes mod 256)
fn simple_checksum(data: str): int
    let sum: int = 0
    let length: int = __builtin_string_length(data)
    let i: int = 0
    while (i < length):
        sum = sum + __builtin_string_char_code(data, i)
        i = i + 1
    return sum % 256

// ============================================
// UTILITY FUNCTIONS
// ============================================

// Convert integer to hex string with padding
fn int_to_hex(value: int, padding: int): str
    let hex_chars: str = "0123456789abcdef"
    let result: str = ""
    let i: int = 0
    while (i < padding):
        let nibble: int = (value >> ((padding - 1 - i) * 4)) & 0x0F
        result = result + __builtin_string_char_at(hex_chars, nibble)
        i = i + 1
    return result

// XOR two byte arrays
fn xor_bytes(a: [int], b: [int]): [int]
    let len_a: int = __builtin_array_length(a)
    let len_b: int = __builtin_array_length(b)
    let min_len: int = len_a
    if (len_b < min_len) { min_len = len_b }

    let result: [int] = __builtin_array_create(min_len, 0)
    let i: int = 0
    while (i < min_len):
        let byte_a: int = __builtin_array_get(a, i)
        let byte_b: int = __builtin_array_get(b, i)
        __builtin_array_set(result, i, byte_a ^ byte_b)
        i = i + 1
    return result

// Rotate left (circular bit shift)
pub fn rotate_left(value: int, shift: int, bits: int): int
    shift = shift % bits
    let left: int = (value << shift) & ((1 << bits) - 1)
    let right: int = (value >> (bits - shift)) & ((1 << shift) - 1)
    return left | right

// Rotate right (circular bit shift)
fn rotate_right(value: int, shift: int, bits: int): int
    shift = shift % bits
    return rotate_left(value, bits - shift, bits)

// ============================================
// SECURE TOKEN GENERATION
// ============================================

// Generate secure token for API keys (32 bytes)
fn generate_api_key(): str
    return random_hex(32)

// Generate secure token for sessions (24 bytes)
fn generate_session_token(): str
    return random_hex(24)

// Generate CSRF token (16 bytes)
fn generate_csrf_token(): str
    return random_hex(16)

// Generate password reset token (32 bytes)
fn generate_reset_token(): str
    return random_hex(32)

// Generate verification code (numeric, 6 digits)
fn generate_verification_code(): str
    let code: int = random_int(0, 999999)
    let result: str = ""
    let i: int = 0
    while (i < 6):
        let digit: int = code % 10
        code = code / 10
        result = __builtin_string_char_at("0123456789", digit) + result
        i = i + 1
    return result

// ============================================
// HASH CHAINING
// ============================================

// Apply hash multiple times (key stretching)
fn hash_iterate(s: str, algorithm: int, iterations: int): str
    let result: str = hash(s, algorithm)
    let i: int = 1
    while (i < iterations):
        result = hash(result, algorithm)
        i = i + 1
    return result

// Double hash (hash of hash) for extra security
fn double_hash(s: str, algorithm: int): str
    return hash(hash(s, algorithm), algorithm)

// Hash with pepper (secret appended before hashing)
fn hash_with_pepper(s: str, pepper: str, algorithm: int): str
    return hash(s + pepper, algorithm)

// ============================================
// BYTE ARRAY UTILITIES
// ============================================

// Convert string to byte array
fn string_to_bytes(s: str): [int]
    let length: int = __builtin_string_length(s)
    let result: [int] = __builtin_array_create(length, 0)
    let i: int = 0
    while (i < length):
        __builtin_array_set(result, i, __builtin_string_char_code(s, i))
        i = i + 1
    return result

// Convert byte array to string
pub fn bytes_to_string(bytes: [int]): str
    let result: str = ""
    let length: int = __builtin_array_length(bytes)
    let i: int = 0
    while (i < length):
        let byte: int = __builtin_array_get(bytes, i)
        result = result + __builtin_string_from_char_code(byte)
        i = i + 1
    return result

// Get byte at index from byte array
pub fn get_byte(bytes: [int], index: int): int
    return __builtin_array_get(bytes, index)

// Set byte at index in byte array
pub fn set_byte(bytes: [int], index: int, value: int): void
    __builtin_array_set(bytes, index, value & 0xFF)

// Concatenate two byte arrays
fn concat_bytes(a: [int], b: [int]): [int]
    let len_a: int = __builtin_array_length(a)
    let len_b: int = __builtin_array_length(b)
    let result: [int] = __builtin_array_create(len_a + len_b, 0)
    let i: int = 0
    while (i < len_a):
        __builtin_array_set(result, i, __builtin_array_get(a, i))
        i = i + 1
    let j: int = 0
    while (j < len_b):
        __builtin_array_set(result, i + j, __builtin_array_get(b, j))
        j = j + 1
    return result

// Slice byte array
fn slice_bytes(bytes: [int], start: int, end: int): [int]
    let length: int = end - start
    let result: [int] = __builtin_array_create(length, 0)
    let i: int = 0
    while (i < length):
        __builtin_array_set(result, i, __builtin_array_get(bytes, start + i))
        i = i + 1
    return result

// ============================================
// LEGACY COMPATIBILITY
// ============================================

// Alias for backward compatibility
fn checksum(data: str): str
    return md5(data)

// Simple hash for non-security purposes
fn simple_hash(data: str): int
    let hash_val: int = 0
    let length: int = __builtin_string_length(data)
    let i: int = 0
    while (i < length):
        let c: int = __builtin_string_char_code(data, i)
        hash_val = ((hash_val << 5) - hash_val) + c
        hash_val = hash_val & 0xFFFFFFFF
        i = i + 1
    return hash_val

// DJB2 hash algorithm (fast string hash)
fn djb2_hash(data: str): int
    let hash_val: int = 5381
    let length: int = __builtin_string_length(data)
    let i: int = 0
    while (i < length):
        let c: int = __builtin_string_char_code(data, i)
        hash_val = ((hash_val << 5) + hash_val) + c
        i = i + 1
    return hash_val
