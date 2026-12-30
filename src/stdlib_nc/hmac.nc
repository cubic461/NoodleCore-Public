// Noodle Standard Library - HMAC Module
// Keyed-Hash Message Authentication Code
// Copyright (c) 2026 Michael van Erp

// ============================================
// HASH ALGORITHM CONSTANTS
// ============================================

let HMAC_MD5: int = 1
let HMAC_SHA1: int = 2
let HMAC_SHA256: int = 3
let HMAC_SHA512: int = 4
let HMAC_SHA3_256: int = 5
let HMAC_SHA3_512: int = 6

// HMAC output lengths in bytes
let HMAC_MD5_LENGTH: int = 16
let HMAC_SHA1_LENGTH: int = 20
let HMAC_SHA256_LENGTH: int = 32
let HMAC_SHA512_LENGTH: int = 64
let HMAC_SHA3_256_LENGTH: int = 32
let HMAC_SHA3_512_LENGTH: int = 64

// ============================================
// BASIC HMAC FUNCTIONS
// ============================================

// Calculate HMAC-MD5
// Note: Not recommended for security-critical applications
fn hmac_md5(key: str, message: str): str
    return __builtin_crypto_hmac_md5(key, message)

// Calculate HMAC-SHA1
fn hmac_sha1(key: str, message: str): str
    return __builtin_crypto_hmac_sha1(key, message)

// Calculate HMAC-SHA256 (recommended)
fn hmac_sha256(key: str, message: str): str
    return __builtin_crypto_hmac_sha256(key, message)

// Calculate HMAC-SHA512 (recommended for high security)
fn hmac_sha512(key: str, message: str): str
    return __builtin_crypto_hmac_sha512(key, message)

// Calculate HMAC-SHA3-256
fn hmac_sha3_256(key: str, message: str): str
    return __builtin_crypto_hmac_sha3_256(key, message)

// Calculate HMAC-SHA3-512
fn hmac_sha3_512(key: str, message: str): str
    return __builtin_crypto_hmac_sha3_512(key, message)

// ============================================
// GENERIC HMAC FUNCTION
// ============================================

// Calculate HMAC with specified algorithm
fn hmac(key: str, message: str, algorithm: int): str
    if (algorithm == HMAC_MD5) { return hmac_md5(key, message) }
    if (algorithm == HMAC_SHA1) { return hmac_sha1(key, message) }
    if (algorithm == HMAC_SHA256) { return hmac_sha256(key, message) }
    if (algorithm == HMAC_SHA512) { return hmac_sha512(key, message) }
    if (algorithm == HMAC_SHA3_256) { return hmac_sha3_256(key, message) }
    if (algorithm == HMAC_SHA3_512) { return hmac_sha3_512(key, message) }
    return ""

// Get output length for HMAC algorithm in bytes
fn hmac_length(algorithm: int): int
    if (algorithm == HMAC_MD5) { return HMAC_MD5_LENGTH }
    if (algorithm == HMAC_SHA1) { return HMAC_SHA1_LENGTH }
    if (algorithm == HMAC_SHA256) { return HMAC_SHA256_LENGTH }
    if (algorithm == HMAC_SHA512) { return HMAC_SHA512_LENGTH }
    if (algorithm == HMAC_SHA3_256) { return HMAC_SHA3_256_LENGTH }
    if (algorithm == HMAC_SHA3_512) { return HMAC_SHA3_512_LENGTH }
    return 0

// Get hex string length for HMAC algorithm
fn hmac_hex_length(algorithm: int): int
    return hmac_length(algorithm) * 2

// ============================================
// HMAC WITH BYTE ARRAYS
// ============================================

// Calculate HMAC-SHA256 for byte arrays
fn hmac_sha256_bytes(key: [int], message: [int]): str
    let key_str: str = bytes_to_string(key)
    let msg_str: str = bytes_to_string(message)
    return hmac_sha256(key_str, msg_str)

// Calculate HMAC-SHA512 for byte arrays
fn hmac_sha512_bytes(key: [int], message: [int]): str
    let key_str: str = bytes_to_string(key)
    let msg_str: str = bytes_to_string(message)
    return hmac_sha512(key_str, msg_str)

// ============================================
// HMAC VERIFICATION (CONSTANT-TIME)
// ============================================

// Verify HMAC in constant time (prevents timing attacks)
fn verify(expected: str, key: str, message: str, algorithm: int): bool
    let computed: str = hmac(key, message, algorithm)
    return constant_time_compare(expected, computed)

// Verify HMAC-SHA256 in constant time
fn verify_sha256(expected: str, key: str, message: str): bool
    let computed: str = hmac_sha256(key, message)
    return constant_time_compare(expected, computed)

// Verify HMAC-SHA512 in constant time
fn verify_sha512(expected: str, key: str, message: str): bool
    let computed: str = hmac_sha512(key, message)
    return constant_time_compare(expected, computed)

// Constant-time string comparison
fn constant_time_compare(a: str, b: str): bool
    return __builtin_crypto_constant_time_compare(a, b)

// ============================================
// MESSAGE AUTHENTICATION
// ============================================

// Create authenticated message (message + HMAC)
// Format: base64(message) + "." + hmac
pub fn sign(message: str, key: str, algorithm: int): str
    let encoded: str = __builtin_crypto_base64_encode(message)
    let signature: str = hmac(key, encoded, algorithm)
    return encoded + "." + signature

// Verify and extract authenticated message
fn verify_and_extract(signed: str, key: str, algorithm: int): str
    let dot_pos: int = __builtin_string_index_of(signed, ".")
    if (dot_pos < 0) { return "" }
    
    let encoded: str = __builtin_string_substring(signed, 0, dot_pos)
    let signature: str = __builtin_string_substring(signed, dot_pos + 1, __builtin_string_length(signed) - dot_pos - 1)
    
    let expected: str = hmac(key, encoded, algorithm)
    if (!constant_time_compare(signature, expected)) { return "" }
    
    return __builtin_crypto_base64_decode(encoded)

// ============================================
// KEY DERIVATION WITH HMAC
// ============================================

// HKDF extract step
fn hkdf_extract(salt: str, ikm: str, algorithm: int): str
    return hmac(salt, ikm, algorithm)

// HKDF expand step
fn hkdf_expand(prk: str, info: str, length: int, algorithm: int): str
    let hash_len: int = hmac_length(algorithm)
    let n: int = (length + hash_len - 1) / hash_len
    
    let result: str = ""
    let t: str = ""
    let i: int = 1
    while (i <= n):
        t = hmac(prk, t + info + __builtin_string_from_char_code(i), algorithm)
        result = result + t
        i = i + 1
    
    return __builtin_string_substring(result, 0, length * 2)

// Full HKDF (HMAC-based Key Derivation Function)
fn hkdf(algorithm: int, ikm: str, salt: str, info: str, length: int): str
    return __builtin_crypto_hkdf(algorithm, ikm, salt, info, length)

// HKDF with SHA-256
fn hkdf_sha256(ikm: str, salt: str, info: str, length: int): str
    return hkdf(HMAC_SHA256, ikm, salt, info, length)

// HKDF with SHA-512
fn hkdf_sha512(ikm: str, salt: str, info: str, length: int): str
    return hkdf(HMAC_SHA512, ikm, salt, info, length)

// ============================================
// PBKDF2 (PASSWORD-BASED KEY DERIVATION)
// ============================================

// Derive key from password using PBKDF2-HMAC
// NOO-2459: alg doorgeven aan de builtin (was 4-arg -> return-0 stub)
fn pbkdf2(password: str, salt: str, iterations: int, key_length: int, algorithm: int): str
    return __builtin_crypto_pbkdf2(password, salt, iterations, key_length, algorithm)

// PBKDF2 with SHA-256
fn pbkdf2_sha256(password: str, salt: str, iterations: int, key_length: int): str
    return pbkdf2(password, salt, iterations, key_length, HMAC_SHA256)

// PBKDF2 with SHA-512
fn pbkdf2_sha512(password: str, salt: str, iterations: int, key_length: int): str
    return pbkdf2(password, salt, iterations, key_length, HMAC_SHA512)

// PBKDF2 with default parameters (100000 iterations, 32 bytes, SHA-256)
fn pbkdf2_default(password: str, salt: str): str
    return pbkdf2_sha256(password, salt, 100000, 32)

// ============================================
// JWT-STYLE TOKENS (SIMPLIFIED)
// ============================================

// Create signed token (header.payload.signature)
// Uses HMAC-SHA256
fn token_sign(payload: str, key: str): str
    let header: str = __builtin_crypto_base64_encode("{\"alg\":\"HS256\",\"typ\":\"JWT\"}")
    let payload_b64: str = __builtin_crypto_base64_encode(payload)
    let signing_input: str = header + "." + payload_b64
    let signature: str = hmac_sha256(key, signing_input)
    return signing_input + "." + signature

// Verify signed token and extract payload
fn token_verify(token: str, key: str): str
    let parts: [str] = __builtin_string_split(token, ".")
    if (__builtin_array_length_str(parts) != 3) { return "" }
    
    let header: str = __builtin_array_get_str(parts, 0)
    let payload: str = __builtin_array_get_str(parts, 1)
    let signature: str = __builtin_array_get_str(parts, 2)
    
    let signing_input: str = header + "." + payload
    let expected: str = hmac_sha256(key, signing_input)
    
    if (!constant_time_compare(signature, expected)) { return "" }
    
    return __builtin_crypto_base64_decode(payload)

// ============================================
// API REQUEST SIGNING
// ============================================

// Sign API request with timestamp
fn sign_request(method: str, path: str, body: str, key: str): str
    let timestamp: str = int_to_str(__builtin_time_now())
    let message: str = method + "\n" + path + "\n" + timestamp + "\n" + body
    return hmac_sha256(key, message)

// Verify API request signature
fn verify_request(method: str, path: str, body: str, timestamp: str, signature: str, key: str): bool
    let message: str = method + "\n" + path + "\n" + timestamp + "\n" + body
    let expected: str = hmac_sha256(key, message)
    return constant_time_compare(signature, expected)

// ============================================
// HMAC-BASED OTP (HOTP/TOTP)
// ============================================

// Generate HOTP (HMAC-based One-Time Password)
// Based on RFC 4226
fn hotp(key: str, counter: int, digits: int): str
    let counter_bytes: str = int_to_bytes_be(counter)
    let hmac_result: str = hmac_sha256(key, counter_bytes)
    
    // Dynamic truncation
    let offset: int = hex_char_to_int(__builtin_string_char_at(hmac_result, __builtin_string_length(hmac_result) - 1))
    let binary: int = hex_to_int(__builtin_string_substring(hmac_result, offset * 2, 8))
    binary = binary & 0x7FFFFFFF
    
    let code: int = binary % __builtin_pow(10, digits)
    return pad_left(int_to_str(code), digits, "0")

// Generate TOTP (Time-based One-Time Password)
// Based on RFC 6238
fn totp(key: str, time_step: int, digits: int): str
    let counter: int = __builtin_time_now() / time_step
    return hotp(key, counter, digits)

// Generate TOTP with default parameters (30 second step, 6 digits)
fn totp_default(key: str): str
    return totp(key, 30, 6)

// Verify TOTP with window (allow for clock skew)
fn verify_totp(key: str, code: str, window: int): bool
    let time_step: int = 30
    let counter: int = __builtin_time_now() / time_step
    
    let i: int = -window
    while (i <= window):
        let expected: str = hotp(key, counter + i, 6)
        if (constant_time_compare(code, expected)) { return true }
        i = i + 1
    return false

// ============================================
// WEBHOOK SIGNATURE
// ============================================

// Create webhook signature header
fn webhook_signature(payload: str, key: str): str
    let signature: str = hmac_sha256(key, payload)
    return "sha256=" + signature

// Verify webhook signature header
fn verify_webhook(payload: str, signature_header: str, key: str): bool
    if (!__builtin_string_starts_with(signature_header, "sha256=")) { return false }
    let provided: str = __builtin_string_substring(signature_header, 7, __builtin_string_length(signature_header) - 7)
    let expected: str = hmac_sha256(key, payload)
    return constant_time_compare(provided, expected)

// ============================================
// UTILITY FUNCTIONS
// ============================================

// Convert bytes to string
fn bytes_to_string(bytes: [int]): str
    let result: str = ""
    let length: int = __builtin_array_length(bytes)
    let i: int = 0
    while (i < length):
        let byte: int = __builtin_array_get(bytes, i)
        result = result + __builtin_string_from_char_code(byte)
        i = i + 1
    return result

// Convert integer to string
pub fn int_to_str(n: int): str
    return __builtin_int_to_string(n)

// Pad string on left
pub fn pad_left(s: str, length: int, char: str): str
    let result: str = s
    while (__builtin_string_length(result) < length):
        result = char + result
    return result

// Convert integer to big-endian bytes string
pub fn int_to_bytes_be(n: int): str
    let result: str = ""
    let i: int = 0
    while (i < 8):
        result = __builtin_string_from_char_code((n >> (56 - i * 8)) & 0xFF) + result
        i = i + 1
    return result

// Convert hex character to integer
fn hex_char_to_int(c: str): int
    let code: int = __builtin_string_char_code(c, 0)
    if (code >= 48 && code <= 57) { return code - 48 }
    if (code >= 65 && code <= 70) { return code - 55 }
    if (code >= 97 && code <= 102) { return code - 87 }
    return 0

// Convert hex string to integer
fn hex_to_int(hex: str): int
    let result: int = 0
    let length: int = __builtin_string_length(hex)
    let i: int = 0
    while (i < length):
        let c: int = __builtin_string_char_code(hex, i)
        let digit: int = 0
        if (c >= 48 && c <= 57) { digit = c - 48 }
        if (c >= 65 && c <= 70) { digit = c - 55 }
        if (c >= 97 && c <= 102) { digit = c - 87 }
        result = (result << 4) | digit
        i = i + 1
    return result
