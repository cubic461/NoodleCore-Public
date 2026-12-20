// Noodle Standard Library - Hashlib Module
// Secure hash algorithms (Python hashlib compatible)
// Copyright (c) 2026 Michael van Erp

// use "crypto.nc" — verwijderd: hashlib gebruikt geen crypto-symbolen (alleen
// __builtin_crypto_*); crypto.nc definieert dezelfde namen (md5/sha256/blake2b/…)
// als str-functies, wat ariteit-collisions veroorzaakte met de HashState-factories hier.

// ============================================
// HASH ALGORITHM CONSTANTS
// ============================================

let HASHLIB_MD5: int = 1
let HASHLIB_SHA1: int = 2
let HASHLIB_SHA224: int = 3
let HASHLIB_SHA256: int = 4
let HASHLIB_SHA384: int = 5
let HASHLIB_SHA512: int = 6
let HASHLIB_SHA3_224: int = 7
let HASHLIB_SHA3_256: int = 8
let HASHLIB_SHA3_384: int = 9
let HASHLIB_SHA3_512: int = 10
let HASHLIB_BLAKE2B: int = 11
let HASHLIB_BLAKE2S: int = 12
let HASHLIB_SHAKE_128: int = 13
let HASHLIB_SHAKE_256: int = 14

// Hash digest sizes in bytes
let MD5_DIGEST_SIZE: int = 16
let SHA1_DIGEST_SIZE: int = 20
let SHA224_DIGEST_SIZE: int = 28
let SHA256_DIGEST_SIZE: int = 32
let SHA384_DIGEST_SIZE: int = 48
let SHA512_DIGEST_SIZE: int = 64
let SHA3_224_DIGEST_SIZE: int = 28
let SHA3_256_DIGEST_SIZE: int = 32
let SHA3_384_DIGEST_SIZE: int = 48
let SHA3_512_DIGEST_SIZE: int = 64
let BLAKE2B_DIGEST_SIZE: int = 64
let BLAKE2S_DIGEST_SIZE: int = 32

// Block sizes in bytes
let MD5_BLOCK_SIZE: int = 64
let SHA1_BLOCK_SIZE: int = 64
let SHA224_BLOCK_SIZE: int = 64
let SHA256_BLOCK_SIZE: int = 64
let SHA384_BLOCK_SIZE: int = 128
let SHA512_BLOCK_SIZE: int = 128

// ============================================
// HASH OBJECT TYPE
// ============================================

// Hash algorithm state structure
type HashState = struct {
    algorithm: int,
    digest_size: int,
    block_size: int,
    name: str,
    data: str,
    is_finalized: bool,
    finalized_digest: str
}

// ============================================
// HASH OBJECT CREATION
// ============================================

// Create MD5 hash object
fn md5(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_MD5
    state.digest_size = MD5_DIGEST_SIZE
    state.block_size = MD5_BLOCK_SIZE
    state.name = "md5"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA1 hash object
fn sha1(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA1
    state.digest_size = SHA1_DIGEST_SIZE
    state.block_size = SHA1_BLOCK_SIZE
    state.name = "sha1"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA224 hash object
fn sha224(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA224
    state.digest_size = SHA224_DIGEST_SIZE
    state.block_size = SHA224_BLOCK_SIZE
    state.name = "sha224"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA256 hash object
fn sha256(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA256
    state.digest_size = SHA256_DIGEST_SIZE
    state.block_size = SHA256_BLOCK_SIZE
    state.name = "sha256"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA384 hash object
fn sha384(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA384
    state.digest_size = SHA384_DIGEST_SIZE
    state.block_size = SHA384_BLOCK_SIZE
    state.name = "sha384"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA512 hash object
fn sha512(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA512
    state.digest_size = SHA512_DIGEST_SIZE
    state.block_size = SHA512_BLOCK_SIZE
    state.name = "sha512"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA3-224 hash object
fn sha3_224(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA3_224
    state.digest_size = SHA3_224_DIGEST_SIZE
    state.block_size = 144
    state.name = "sha3_224"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA3-256 hash object
fn sha3_256(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA3_256
    state.digest_size = SHA3_256_DIGEST_SIZE
    state.block_size = 136
    state.name = "sha3_256"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA3-384 hash object
fn sha3_384(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA3_384
    state.digest_size = SHA3_384_DIGEST_SIZE
    state.block_size = 104
    state.name = "sha3_384"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create SHA3-512 hash object
fn sha3_512(data: str): HashState {
    let state: HashState
    state.algorithm = HASHLIB_SHA3_512
    state.digest_size = SHA3_512_DIGEST_SIZE
    state.block_size = 72
    state.name = "sha3_512"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create BLAKE2b hash object
fn blake2b(data: str, digest_size: int): HashState {
    let state: HashState
    state.algorithm = HASHLIB_BLAKE2B
    if (digest_size <= 0 || digest_size > 64) {
        digest_size = 64
    }
    state.digest_size = digest_size
    state.block_size = 128
    state.name = "blake2b"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// Create BLAKE2s hash object
fn blake2s(data: str, digest_size: int): HashState {
    let state: HashState
    state.algorithm = HASHLIB_BLAKE2S
    if (digest_size <= 0 || digest_size > 32) {
        digest_size = 32
    }
    state.digest_size = digest_size
    state.block_size = 64
    state.name = "blake2s"
    state.data = data
    state.is_finalized = false
    state.finalized_digest = ""
    return state

}
// ============================================
// HASH OBJECT METHODS
// ============================================

// Update hash object with more data
fn hash_update(state: HashState, data: str): HashState {
    if (state.is_finalized) {
        // Cannot update finalized hash, return copy with new data
        let new_state: HashState
        new_state.algorithm = state.algorithm
        new_state.digest_size = state.digest_size
        new_state.block_size = state.block_size
        new_state.name = state.name
        new_state.data = state.finalized_digest + data
        new_state.is_finalized = false
        new_state.finalized_digest = ""
        return new_state
    }
    state.data = state.data + data
    return state

}
// Get hex digest of hash (finalizes the hash)
fn hash_hexdigest(state: HashState): str {
    if (state.is_finalized) {
        return state.finalized_digest

    }
    // Compute the hash using crypto module
    let result: str = ""
    if (state.algorithm == HASHLIB_MD5) {
        result = __builtin_crypto_md5(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA1) {
        result = __builtin_crypto_sha1(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA224) {
        result = __builtin_crypto_sha224(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA256) {
        result = __builtin_crypto_sha256(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA384) {
        result = __builtin_crypto_sha384(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA512) {
        result = __builtin_crypto_sha512(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA3_224) {
        result = __builtin_crypto_sha3_224(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA3_256) {
        result = __builtin_crypto_sha3_256(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA3_384) {
        result = __builtin_crypto_sha3_384(state.data)
    }
    elif (state.algorithm == HASHLIB_SHA3_512) {
        result = __builtin_crypto_sha3_512(state.data)
    }
    elif (state.algorithm == HASHLIB_BLAKE2B) {
        result = __builtin_crypto_blake2b(state.data)
    }
    elif (state.algorithm == HASHLIB_BLAKE2S) {
        result = __builtin_crypto_blake2s(state.data)

    }
    state.finalized_digest = result
    state.is_finalized = true
    return result

}
// Get digest as bytes (represented as int array)
fn hash_digest(state: HashState): [int] {
    let hex: str = hash_hexdigest(state)
    let len: int = __builtin_string_length(hex) / 2
    let result: [int] = __builtin_array_create(len, 0)
    let i: int = 0
    while (i < len) {
        let hex_byte: str = __builtin_string_substring(hex, i * 2, i * 2 + 2)
        __builtin_array_set(result, i, __builtin_hex_to_int(hex_byte))
        i = i + 1
    }
    return result

}
// Copy hash state (allows continuing with different updates)
fn hash_copy(state: HashState): HashState {
    let new_state: HashState
    new_state.algorithm = state.algorithm
    new_state.digest_size = state.digest_size
    new_state.block_size = state.block_size
    new_state.name = state.name
    new_state.data = state.data
    new_state.is_finalized = state.is_finalized
    new_state.finalized_digest = state.finalized_digest
    return new_state

}
// Get hash name
fn hash_name(state: HashState): str {
    return state.name

}
// Get digest size in bytes
fn hash_digest_size(state: HashState): int {
    return state.digest_size

}
// Get block size in bytes
fn hash_block_size(state: HashState): int {
    return state.block_size

}
// ============================================
// CONVENIENCE FUNCTIONS
// ============================================

// Quick MD5 hash
fn md5_hex(data: str): str {
    return __builtin_crypto_md5(data)

}
// Quick SHA1 hash
fn sha1_hex(data: str): str {
    return __builtin_crypto_sha1(data)

}
// Quick SHA256 hash
fn sha256_hex(data: str): str {
    return __builtin_crypto_sha256(data)

}
// Quick SHA512 hash
fn sha512_hex(data: str): str {
    return __builtin_crypto_sha512(data)

}
// ============================================
// FILE HASHING
// ============================================

// Hash file contents with MD5
fn md5_file(filepath: str): str {
    let content: str = __builtin_path_read(filepath)
    return __builtin_crypto_md5(content)

}
// Hash file contents with SHA1
fn sha1_file(filepath: str): str {
    let content: str = __builtin_path_read(filepath)
    return __builtin_crypto_sha1(content)

}
// Hash file contents with SHA256
fn sha256_file(filepath: str): str {
    let content: str = __builtin_path_read(filepath)
    return __builtin_crypto_sha256(content)

}
// Hash file contents with SHA512
fn sha512_file(filepath: str): str {
    let content: str = __builtin_path_read(filepath)
    return __builtin_crypto_sha512(content)

}
// Hash file with specified algorithm
fn hash_file(filepath: str, algorithm: int): str {
    let content: str = __builtin_path_read(filepath)
    let state: HashState

    if (algorithm == HASHLIB_MD5) {
        state = md5(content)
    }
    elif (algorithm == HASHLIB_SHA1) {
        state = sha1(content)
    }
    elif (algorithm == HASHLIB_SHA256) {
        state = sha256(content)
    }
    elif (algorithm == HASHLIB_SHA512) {
        state = sha512(content)
    }
    elif (algorithm == HASHLIB_SHA224) {
        state = sha224(content)
    }
    elif (algorithm == HASHLIB_SHA384) {
        state = sha384(content)
    }
    else {
        state = sha256(content)

    }
    return hash_hexdigest(state)

}
// ============================================
// HMAC SUPPORT
// ============================================

// Compute HMAC with specified hash algorithm
fn hmac(key: str, message: str, algorithm: int): str {
    // Get block size for algorithm
    let block_size: int = 64
    if (algorithm == HASHLIB_SHA384 || algorithm == HASHLIB_SHA512) {
        block_size = 128

    }
    // Prepare key
    let key_bytes: str = key
    let key_len: int = __builtin_string_length(key)

    if (key_len > block_size) {
        // Hash key if too long
        if (algorithm == HASHLIB_MD5) {
            key_bytes = __builtin_crypto_md5(key)
        }
        elif (algorithm == HASHLIB_SHA1) {
            key_bytes = __builtin_crypto_sha1(key)
        }
        elif (algorithm == HASHLIB_SHA256) {
            key_bytes = __builtin_crypto_sha256(key)
        }
        elif (algorithm == HASHLIB_SHA512) {
            key_bytes = __builtin_crypto_sha512(key)
        }
        else {
            key_bytes = __builtin_crypto_sha256(key)

        }
    }
    // Pad key if too short
    let i: int = __builtin_string_length(key_bytes)
    while (i < block_size) {
        key_bytes = key_bytes + __builtin_char_from_code(0)
        i = i + 1

    }
    // Create inner and outer padded keys
    let o_key_pad: str = ""
    let i_key_pad: str = ""
    let j: int = 0

    while (j < block_size) {
        let c: str = __builtin_string_substring(key_bytes, j, j + 1)
        let code: int = __builtin_char_code(c)
        o_key_pad = o_key_pad + __builtin_char_from_code(code ^ 0x5c)
        i_key_pad = i_key_pad + __builtin_char_from_code(code ^ 0x36)
        j = j + 1

    }
    // Compute inner hash
    let inner_data: str = i_key_pad + message
    let inner_hash: str = ""

    if (algorithm == HASHLIB_MD5) {
        inner_hash = __builtin_crypto_md5(inner_data)
    }
    elif (algorithm == HASHLIB_SHA1) {
        inner_hash = __builtin_crypto_sha1(inner_data)
    }
    elif (algorithm == HASHLIB_SHA256) {
        inner_hash = __builtin_crypto_sha256(inner_data)
    }
    elif (algorithm == HASHLIB_SHA512) {
        inner_hash = __builtin_crypto_sha512(inner_data)
    }
    else {
        inner_hash = __builtin_crypto_sha256(inner_data)

    }
    // Compute outer hash
    let outer_data: str = o_key_pad + __builtin_hex_to_bytes(inner_hash)

    if (algorithm == HASHLIB_MD5) {
        return __builtin_crypto_md5(outer_data)
    }
    elif (algorithm == HASHLIB_SHA1) {
        return __builtin_crypto_sha1(outer_data)
    }
    elif (algorithm == HASHLIB_SHA256) {
        return __builtin_crypto_sha256(outer_data)
    }
    elif (algorithm == HASHLIB_SHA512) {
        return __builtin_crypto_sha512(outer_data)

    }
    return __builtin_crypto_sha256(outer_data)

}
// HMAC-MD5
fn hmac_md5(key: str, message: str): str {
    return hmac(key, message, HASHLIB_MD5)

}
// HMAC-SHA1
fn hmac_sha1(key: str, message: str): str {
    return hmac(key, message, HASHLIB_SHA1)

}
// HMAC-SHA256
fn hmac_sha256(key: str, message: str): str {
    return hmac(key, message, HASHLIB_SHA256)

}
// HMAC-SHA512
fn hmac_sha512(key: str, message: str): str {
    return hmac(key, message, HASHLIB_SHA512)

}
// ============================================
// PASSWORD HASHING
// ============================================

// Simple password hash with salt (PBKDF2-like)
fn password_hash(password: str, salt: str, iterations: int, algorithm: int): str {
    let hash: str = password + salt
    let i: int = 0

    while (i < iterations) {
        if (algorithm == HASHLIB_SHA256) {
            hash = __builtin_crypto_sha256(hash + salt)
        }
        elif (algorithm == HASHLIB_SHA512) {
            hash = __builtin_crypto_sha512(hash + salt)
        }
        else {
            hash = __builtin_crypto_sha256(hash + salt)
        }
        i = i + 1

    }
    return salt + ":" + hash

}
// Verify password hash
fn password_verify(password: str, stored_hash: str, iterations: int, algorithm: int): bool {
    // Split salt and hash
    let colon_pos: int = __builtin_string_find(stored_hash, ":")
    if (colon_pos < 0) {
        return false

    }
    let salt: str = __builtin_string_substring(stored_hash, 0, colon_pos)
    let expected: str = __builtin_string_substring(stored_hash, colon_pos + 1, __builtin_string_length(stored_hash))

    let computed: str = password_hash(password, salt, iterations, algorithm)
    let computed_hash: str = __builtin_string_substring(computed, colon_pos + 1, __builtin_string_length(computed))

    return __builtin_string_equals(computed_hash, expected)

}
// ============================================
// UTILITY FUNCTIONS
// ============================================

// Check if algorithm is available
fn is_algorithm_available(name: str): bool {
    if (__builtin_string_equals_ignore_case(name, "md5")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha1")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha224")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha256")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha384")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha512")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha3_224")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha3_256")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha3_384")) { return true }
    if (__builtin_string_equals_ignore_case(name, "sha3_512")) { return true }
    if (__builtin_string_equals_ignore_case(name, "blake2b")) { return true }
    if (__builtin_string_equals_ignore_case(name, "blake2s")) { return true }
    return false

}
// Get available algorithms
fn algorithms_available(): [str] {
    let result: [str] = __builtin_array_create_str(12, "")
    __builtin_array_set_str(result, 0, "md5")
    __builtin_array_set_str(result, 1, "sha1")
    __builtin_array_set_str(result, 2, "sha224")
    __builtin_array_set_str(result, 3, "sha256")
    __builtin_array_set_str(result, 4, "sha384")
    __builtin_array_set_str(result, 5, "sha512")
    __builtin_array_set_str(result, 6, "sha3_224")
    __builtin_array_set_str(result, 7, "sha3_256")
    __builtin_array_set_str(result, 8, "sha3_384")
    __builtin_array_set_str(result, 9, "sha3_512")
    __builtin_array_set_str(result, 10, "blake2b")
    __builtin_array_set_str(result, 11, "blake2s")
    return result

}
// Create hash by name
fn new_hash(name: str, data: str): HashState {
    if (__builtin_string_equals_ignore_case(name, "md5")) { return md5(data) }
    if (__builtin_string_equals_ignore_case(name, "sha1")) { return sha1(data) }
    if (__builtin_string_equals_ignore_case(name, "sha224")) { return sha224(data) }
    if (__builtin_string_equals_ignore_case(name, "sha256")) { return sha256(data) }
    if (__builtin_string_equals_ignore_case(name, "sha384")) { return sha384(data) }
    if (__builtin_string_equals_ignore_case(name, "sha512")) { return sha512(data) }
    if (__builtin_string_equals_ignore_case(name, "sha3_224")) { return sha3_224(data) }
    if (__builtin_string_equals_ignore_case(name, "sha3_256")) { return sha3_256(data) }
    if (__builtin_string_equals_ignore_case(name, "sha3_384")) { return sha3_384(data) }
    if (__builtin_string_equals_ignore_case(name, "sha3_512")) { return sha3_512(data) }
    if (__builtin_string_equals_ignore_case(name, "blake2b")) { return blake2b(data, 64) }
    if (__builtin_string_equals_ignore_case(name, "blake2s")) { return blake2s(data, 32) }
    // Default to SHA256
    return sha256(data)
}
