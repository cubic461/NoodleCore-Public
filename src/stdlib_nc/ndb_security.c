// ndb_security.c — internal-ref: Security runtime (C shim voor NC-native security module)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Alles is NC-native (noodledb_security.nc); dit bestand bevat ALLEEN de
// crypto-primitives die niet in NC geschreven kunnen worden, via macOS
// CommonCrypto (libSystem — geen externe dependencies).
//
// Bevat:
//   - ndb_sec_pbkdf2_sha256  — password hashing (PBKDF2-HMAC-SHA256)
//   - ndb_sec_sha256         — SHA-256 hash (32 bytes) voor key derivatie
//   - ndb_sec_aes_encrypt / ndb_sec_aes_decrypt — AES-256-CBC met
//     PKCS7 padding (encryption at rest)
//
// Conventies: NC pointers komen binnen als int64, buffers zijn
// caller-allocated. Return 0 = OK, negatief = fout.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <CommonCrypto/CommonCrypto.h>
#include <CommonCrypto/CommonRandom.h>

// ── PBKDF2-HMAC-SHA256 ────────────────────────────────────────────────
// Derived key van password+salt. out32 = 32 bytes buffer.
// iterations typisch 100000. Return 0 = OK.
int ndb_sec_pbkdf2_sha256(int64_t pw, int64_t pw_len,
                          int64_t salt, int64_t salt_len,
                          int64_t iterations,
                          int64_t out32) {
    if (!pw || !salt || !out32) return -1;
    if (pw_len < 0 || salt_len < 0) return -2;
    int rc = CCKeyDerivationPBKDF(
        kCCPBKDF2,
        (const char*)(intptr_t)pw, (size_t)pw_len,
        (const uint8_t*)(intptr_t)salt, (size_t)salt_len,
        kCCPRFHmacAlgSHA256,
        (unsigned)iterations,
        (uint8_t*)(intptr_t)out32,
        32);
    return (rc == kCCSuccess) ? 0 : -3;
}

// ── SHA-256 ───────────────────────────────────────────────────────────
// Hash van data (len bytes) naar out32 (32 bytes). Return 0 = OK.
// internal-ref: int -> int64_t (unificatie met Linux-shim; NC-module
// noodledb_security.nc declareert al -> int64 — impliceert ABI-mismatch
// op macOS bij hoge-bits-garbage).
int64_t ndb_sec_sha256(int64_t data, int64_t data_len, int64_t out32) {
    if (!data || !out32) return -1;
    if (data_len < 0) return -2;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    CC_SHA256_Update(&ctx, (const void*)(intptr_t)data, (CC_LONG)data_len);
    CC_SHA256_Final((unsigned char*)(intptr_t)out32, &ctx);
    return 0;
}

// ── AES-256-CBC met PKCS7 padding ─────────────────────────────────────
// key = 32 bytes, iv = 16 bytes. Return output length (>=0) of negatief.
// out buffer moet data_len + 16 bytes ruimte hebben (encrypt) of
// data_len bytes (decrypt).
int ndb_sec_aes_encrypt(int64_t key, int64_t iv,
                        int64_t data, int64_t data_len,
                        int64_t out, int64_t out_cap) {
    if (!key || !iv || !data || !out) return -1;
    if (data_len < 0 || out_cap < data_len + 16) return -2;
    size_t moved = 0;
    CCCryptorStatus rc = CCCrypt(
        kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
        (const void*)(intptr_t)key, kCCKeySizeAES256,
        (const void*)(intptr_t)iv,
        (const void*)(intptr_t)data, (size_t)data_len,
        (void*)(intptr_t)out, (size_t)out_cap, &moved);
    if (rc != kCCSuccess) return -3;
    return (int)moved;
}

int ndb_sec_aes_decrypt(int64_t key, int64_t iv,
                        int64_t data, int64_t data_len,
                        int64_t out, int64_t out_cap) {
    if (!key || !iv || !data || !out) return -1;
    if (data_len <= 0 || out_cap < data_len) return -2;
    size_t moved = 0;
    CCCryptorStatus rc = CCCrypt(
        kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
        (const void*)(intptr_t)key, kCCKeySizeAES256,
        (const void*)(intptr_t)iv,
        (const void*)(intptr_t)data, (size_t)data_len,
        (void*)(intptr_t)out, (size_t)out_cap, &moved);
    if (rc != kCCSuccess) return -3;
    return (int)moved;
}

// ── Secure random ─────────────────────────────────────────────────────
// Vul buf met n cryptografisch veilige random bytes. Return 0 = OK.
int ndb_sec_random_bytes(int64_t buf, int64_t n) {
    if (!buf || n <= 0) return -1;
    int rc = CCRandomGenerateBytes((void*)(intptr_t)buf, (size_t)n);
    return (rc == kCCSuccess) ? 0 : -2;
}

// ── internal-ref fase 2: wipe-on-destroy ───────────────────────────────────
// Veilig Wissen van key-materiaal en plaintext-images vóór free. memset
// kan door de compiler weggeoptimaliseerd worden; volatile store-wloop
// niet. Wordt aangeroepen door de NC-code vóór elke noodle_free() op
// key/iv/img buffers in encrypt/decrypt-paden.
void ndb_sec_wipe(int64_t buf, int64_t len) {
    if (!buf || len <= 0) return;
    volatile uint8_t *p = (volatile uint8_t*)(intptr_t)buf;
    for (int64_t i = 0; i < len; i++) {
        p[i] = 0;
    }
}
