// Noodle Standard Library - Seccure Module
// Secure protocol utilities for encrypted communication
// Copyright (c) 2026 Michael van Erp

// ============================================
// CIPHER CONSTANTS
// ============================================

let CIPHER_AES_128_GCM: int = 1
let CIPHER_AES_256_GCM: int = 2
let CIPHER_AES_128_CBC: int = 3
let CIPHER_AES_256_CBC: int = 4
let CIPHER_CHACHA20_POLY1305: int = 5
let CIPHER_XCHACHA20_POLY1305: int = 6

// Nonce/IV lengths in bytes
let NONCE_GCM: int = 12
let NONCE_CHACHA20: int = 12
let NONCE_XCHACHA20: int = 24
let IV_CBC: int = 16

// Key lengths in bytes
let KEY_128: int = 16
let KEY_256: int = 32

// ============================================
// ENCRYPTION/DECRYPTION
// ============================================

// Encrypt data with key using AES-256-GCM
// Returns base64 encoded ciphertext with nonce and tag
fn encrypt(plaintext: str, key: str): str
    return __builtin_crypto_encrypt(plaintext, key)

// Decrypt data with key using AES-256-GCM
fn decrypt(ciphertext: str, key: str): str
    return __builtin_crypto_decrypt(ciphertext, key)

// Encrypt with specified cipher
fn encrypt_with(plaintext: str, key: str, cipher: int): str
    return __builtin_crypto_encrypt_with(plaintext, key, cipher)

// Decrypt with specified cipher
fn decrypt_with(ciphertext: str, key: str, cipher: int): str
    return __builtin_crypto_decrypt_with(ciphertext, key, cipher)

// Encrypt with AES-256-GCM explicitly
fn encrypt_aes256_gcm(plaintext: str, key: str): str
    return encrypt_with(plaintext, key, CIPHER_AES_256_GCM)

// Decrypt with AES-256-GCM explicitly
fn decrypt_aes256_gcm(ciphertext: str, key: str): str
    return decrypt_with(ciphertext, key, CIPHER_AES_256_GCM)

// Encrypt with ChaCha20-Poly1305
fn encrypt_chacha20(plaintext: str, key: str): str
    return encrypt_with(plaintext, key, CIPHER_CHACHA20_POLY1305)

// Decrypt with ChaCha20-Poly1305
fn decrypt_chacha20(ciphertext: str, key: str): str
    return decrypt_with(ciphertext, key, CIPHER_CHACHA20_POLY1305)

// ============================================
// KEY AND NONCE GENERATION
// ============================================

// Generate random encryption key (32 bytes = 256 bits)
fn generate_key(): str
    return random_hex(32)

// Generate random encryption key (16 bytes = 128 bits)
fn generate_key_128(): str
    return random_hex(16)

// Generate random nonce (12 bytes for GCM/ChaCha20)
fn generate_nonce(): str
    return random_hex(12)

// Generate random nonce with custom length
fn generate_nonce_bytes(bytes: int): str
    return random_hex(bytes)

// Generate random IV (16 bytes for CBC)
fn generate_iv(): str
    return random_hex(16)

// ============================================
// AUTHENTICATED ENCRYPTION
// ============================================

// Encrypt with authentication (AES-256-GCM)
// Returns packed format: nonce:ciphertext (both base64)
fn encrypt_authenticated(plaintext: str, key: str): str
    let nonce: str = generate_nonce()
    let encrypted: str = __builtin_crypto_encrypt_with_nonce(plaintext, key, nonce, CIPHER_AES_256_GCM)
    return nonce + ":" + encrypted

// Decrypt and verify authentication
fn decrypt_authenticated(packed: str, key: str): str
    let colon_pos: int = __builtin_string_index_of(packed, ":")
    if (colon_pos < 0) { return "" }
    
    let nonce: str = __builtin_string_substring(packed, 0, colon_pos)
    let ciphertext: str = __builtin_string_substring(packed, colon_pos + 1, __builtin_string_length(packed) - colon_pos - 1)
    
    return __builtin_crypto_decrypt_with_nonce(ciphertext, key, nonce, CIPHER_AES_256_GCM)

// ============================================
// KEY DERIVATION
// ============================================

// Derive key from password using PBKDF2
// NOO-2459: 5e arg alg=3 (HMAC-SHA256) is VERPLICHT sinds de echte
// implementatie - de oude 4-arg call raakte een return-0 stub die
// bovendien als NULL-pointer door elke strcmp heen crashte.
fn derive_key(password: str, salt: str, iterations: int): str
    return __builtin_crypto_pbkdf2(password, salt, iterations, 32, 3)

// Derive key with default parameters
fn derive_key_default(password: str, salt: str): str
    return derive_key(password, salt, 100000)

// Derive key using scrypt
fn derive_key_scrypt(password: str, salt: str): str
    return __builtin_crypto_scrypt(password, salt, 16384, 8, 1, 32)

// Derive key using HKDF
fn derive_key_hkdf(ikm: str, salt: str, info: str): str
    return __builtin_crypto_hkdf(3, ikm, salt, info, 32) // 3 = SHA-256

// ============================================
// SECURE MESSAGE PROTOCOL
// ============================================

// Create encrypted message with metadata
// Format: version:timestamp:nonce:ciphertext
pub fn seal(plaintext: str, key: str): str
    let version: str = "1"
    let timestamp: str = int_to_str(__builtin_time_now())
    let nonce: str = generate_nonce()
    let ciphertext: str = __builtin_crypto_encrypt_with_nonce(plaintext, key, nonce, CIPHER_AES_256_GCM)
    return version + ":" + timestamp + ":" + nonce + ":" + ciphertext

// Open sealed message
fn unseal(packed: str, key: str): str
    let parts: [str] = __builtin_string_split(packed, ":")
    if (__builtin_array_length_str(parts) != 4) { return "" }
    
    let version: str = __builtin_array_get_str(parts, 0)
    if (version != "1") { return "" } // Unsupported version
    
    let timestamp: str = __builtin_array_get_str(parts, 1)
    let nonce: str = __builtin_array_get_str(parts, 2)
    let ciphertext: str = __builtin_array_get_str(parts, 3)
    
    return __builtin_crypto_decrypt_with_nonce(ciphertext, key, nonce, CIPHER_AES_256_GCM)

// Check if sealed message is expired
fn is_expired(packed: str, max_age_seconds: int): bool
    let parts: [str] = __builtin_string_split(packed, ":")
    if (__builtin_array_length_str(parts) != 4) { return true }
    
    let timestamp_str: str = __builtin_array_get_str(parts, 1)
    let timestamp: int = str_to_int(timestamp_str)
    let now: int = __builtin_time_now()
    
    return (now - timestamp) > max_age_seconds

// ============================================
// SECURE CHANNEL
// ============================================

// Channel state for secure communication
let channel_key: str = ""
let channel_nonce_counter: int = 0

// Initialize secure channel with shared secret
fn channel_init(shared_secret: str): void
    channel_key = derive_key_hkdf(shared_secret, "channel-init", "noodle-seccure-v1")
    channel_nonce_counter = 0

// Send message through secure channel
pub fn channel_send(plaintext: str): str
    if (channel_key == "") { return "" }
    
    let nonce: str = generate_nonce()
    let counter_bytes: str = int_to_bytes_be(channel_nonce_counter)
    channel_nonce_counter = channel_nonce_counter + 1
    
    let ciphertext: str = __builtin_crypto_encrypt_with_nonce(plaintext, channel_key, nonce, CIPHER_AES_256_GCM)
    return counter_bytes + ":" + nonce + ":" + ciphertext

// Receive message through secure channel
fn channel_receive(packed: str): str
    if (channel_key == "") { return "" }
    
    let first_colon: int = __builtin_string_index_of(packed, ":")
    if (first_colon < 0) { return "" }
    
    let second_colon: int = __builtin_string_index_of(__builtin_string_substring(packed, first_colon + 1, __builtin_string_length(packed) - first_colon - 1), ":")
    if (second_colon < 0) { return "" }
    second_colon = first_colon + 1 + second_colon
    
    let counter_str: str = __builtin_string_substring(packed, 0, first_colon)
    let nonce: str = __builtin_string_substring(packed, first_colon + 1, second_colon - first_colon - 1)
    let ciphertext: str = __builtin_string_substring(packed, second_colon + 1, __builtin_string_length(packed) - second_colon - 1)
    
    let counter: int = str_to_int(counter_str)
    // Optionally verify counter for replay protection
    
    return __builtin_crypto_decrypt_with_nonce(ciphertext, channel_key, nonce, CIPHER_AES_256_GCM)

// ============================================
// ENVELOPE ENCRYPTION
// ============================================

// Create encrypted envelope (data key encrypted with master key)
fn envelope_encrypt(plaintext: str, master_key: str): str
    // Generate data key
    let data_key: str = generate_key()
    
    // Encrypt data with data key
    let encrypted_data: str = encrypt(plaintext, data_key)
    
    // Encrypt data key with master key
    let encrypted_key: str = encrypt(data_key, master_key)
    
    // Return packed format
    return encrypted_key + ":" + encrypted_data

// Decrypt envelope
fn envelope_decrypt(packed: str, master_key: str): str
    let colon_pos: int = __builtin_string_index_of(packed, ":")
    if (colon_pos < 0) { return "" }
    
    let encrypted_key: str = __builtin_string_substring(packed, 0, colon_pos)
    let encrypted_data: str = __builtin_string_substring(packed, colon_pos + 1, __builtin_string_length(packed) - colon_pos - 1)
    
    // Decrypt data key
    let data_key: str = decrypt(encrypted_key, master_key)
    if (data_key == "") { return "" }
    
    // Decrypt data
    return decrypt(encrypted_data, data_key)

// ============================================
// HYBRID ENCRYPTION (SIMPLIFIED)
// ============================================

// Generate key pair seed (for deterministic key generation)
fn generate_key_seed(): str
    return random_hex(64)

// Derive public key from seed (simplified)
fn derive_public_key(seed: str): str
    return __builtin_crypto_sha256(seed)

// Encrypt for recipient (hybrid)
fn encrypt_for_recipient(plaintext: str, recipient_public_key: str, sender_seed: str): str
    // Derive shared secret using simplified ECDH-like approach
    let sender_public: str = derive_public_key(sender_seed)
    let shared: str = __builtin_crypto_sha256(sender_public + recipient_public_key)
    
    // Generate ephemeral key for this message
    let message_key: str = derive_key_hkdf(shared, "msg-key", sender_public)
    
    // Encrypt message
    let encrypted: str = encrypt(plaintext, message_key)
    
    // Return sender public key + encrypted message
    return sender_public + ":" + encrypted

// Decrypt from sender (hybrid)
fn decrypt_from_sender(packed: str, recipient_seed: str): str
    let colon_pos: int = __builtin_string_index_of(packed, ":")
    if (colon_pos < 0) { return "" }
    
    let sender_public: str = __builtin_string_substring(packed, 0, colon_pos)
    let encrypted: str = __builtin_string_substring(packed, colon_pos + 1, __builtin_string_length(packed) - colon_pos - 1)
    
    // Derive recipient public key
    let recipient_public: str = derive_public_key(recipient_seed)
    
    // Derive shared secret
    let shared: str = __builtin_crypto_sha256(recipient_public + sender_public)
    
    // Derive message key
    let message_key: str = derive_key_hkdf(shared, "msg-key", recipient_public)
    
    return decrypt(encrypted, message_key)

// ============================================
// SECURE STORAGE
// ============================================

// Encrypt and encode for storage
fn storage_encrypt(data: str, key: str): str
    let version: str = "SECCURE1"
    let encrypted: str = encrypt_authenticated(data, key)
    return version + ":" + encrypted

// Decrypt from storage
fn storage_decrypt(packed: str, key: str): str
    if (!__builtin_string_starts_with(packed, "SECCURE1:")) { return "" }
    
    let data: str = __builtin_string_substring(packed, 9, __builtin_string_length(packed) - 9)
    return decrypt_authenticated(data, key)

// Check if stored data is valid format
fn is_seccure_format(packed: str): bool
    return __builtin_string_starts_with(packed, "SECCURE1:")

// ============================================
// UTILITY FUNCTIONS
// ============================================

// Random hex generation
fn random_hex(n: int): str
    return __builtin_crypto_random_hex(n)

// Integer to string
fn int_to_str(n: int): str
    return __builtin_int_to_string(n)

// String to integer
fn str_to_int(s: str): int
    return __builtin_string_to_int(s)

// Integer to big-endian bytes string
fn int_to_bytes_be(n: int): str
    let result: str = ""
    let i: int = 0
    while (i < 8):
        result = result + __builtin_string_from_char_code((n >> (56 - i * 8)) & 0xFF)
        i = i + 1
    return result

// Constant-time compare
fn constant_time_compare(a: str, b: str): bool
    return __builtin_crypto_constant_time_compare(a, b)
