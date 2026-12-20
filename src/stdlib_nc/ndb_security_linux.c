/* ndb_security_linux.c — internal-ref: Linux-port van de NDB security externs.
 *
 * macOS gebruikt ndb_security.c met CommonCrypto; Dell (Ubuntu, geen
 * libssl-dev) krijgt deze portable shim:
 *   - SHA-256: standalone FIPS 180-4 impl (uit nc_runtime_min.c, internal-ref)
 *   - AES-256-CBC + PKCS7: internal-ref portable pure-C impl (FIPS 197),
 *     self-test met FIPS-197 C.3 + SP 800-38A F.2.5 KATs bij dlopen.
 *     Returneert output-lengte (>=0) of negatief bij fout — zelfde
 *     contract als de CommonCrypto-versie op macOS.
 *   - random_bytes: /dev/urandom
 *   - wipe: explicit_bzero-achtig (volatile memset)
 * Onder ASAN geldt dezelfde semantics als op macOS.
 */
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>

#if defined(__APPLE__)
#error "gebruik ndb_security.c (CommonCrypto) op macOS"
#endif

/* -- SHA-256 (FIPS 180-4), geen OpenSSL-afhankelijkheid ------------- */
static const uint32_t K[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,
    0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,
    0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,
    0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,
    0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,
    0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,
    0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,
    0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,
    0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
};
static uint32_t rotr(uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); }

static void nc_sha256_raw(const unsigned char* data, size_t len,
                          unsigned char out[32]) {
    uint32_t h[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,
                     0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    /* padding: 0x80, nullen, 64-bit big-endian lengte */
    size_t total = len + 9;
    size_t padded = ((total + 63) / 64) * 64;
    unsigned char* buf = (unsigned char*)calloc(padded, 1);
    if (!buf) return;
    memcpy(buf, data, len);
    buf[len] = 0x80;
    uint64_t bits = (uint64_t)len * 8;
    for (int i = 0; i < 8; i++)
        buf[padded - 1 - i] = (unsigned char)(bits >> (8 * i));
    for (size_t off = 0; off < padded; off += 64) {
        uint32_t w[64];
        for (int i = 0; i < 16; i++)
            w[i] = ((uint32_t)buf[off + 4*i] << 24) | ((uint32_t)buf[off + 4*i+1] << 16)
                 | ((uint32_t)buf[off + 4*i+2] << 8) | (uint32_t)buf[off + 4*i+3];
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = rotr(w[i-15],7) ^ rotr(w[i-15],18) ^ (w[i-15] >> 3);
            uint32_t s1 = rotr(w[i-2],17) ^ rotr(w[i-2],19) ^ (w[i-2] >> 10);
            w[i] = w[i-16] + s0 + w[i-7] + s1;
        }
        uint32_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = rotr(e,6) ^ rotr(e,11) ^ rotr(e,25);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t t1 = hh + S1 + ch + K[i] + w[i];
            uint32_t S0 = rotr(a,2) ^ rotr(a,13) ^ rotr(a,22);
            uint32_t mj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = S0 + mj;
            hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
        }
        h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
    }
    for (int i = 0; i < 8; i++) {
        out[4*i]   = (unsigned char)(h[i] >> 24);
        out[4*i+1] = (unsigned char)(h[i] >> 16);
        out[4*i+2] = (unsigned char)(h[i] >> 8);
        out[4*i+3] = (unsigned char)(h[i]);
    }
    free(buf);
}

/* -- NDB externs ----------------------------------------------------- */

int64_t ndb_sec_sha256(int64_t data, int64_t data_len, int64_t out32) {
    nc_sha256_raw((const unsigned char*)(intptr_t)data, (size_t)data_len,
                  (unsigned char*)(intptr_t)out32);
    return 0;
}

void ndb_sec_wipe(int64_t buf, int64_t n) {
    volatile unsigned char* p = (volatile unsigned char*)(intptr_t)buf;
    for (int64_t i = 0; i < n; i++) p[i] = 0;
}

int64_t ndb_sec_random_bytes(int64_t buf, int64_t n) {
    unsigned char* p = (unsigned char*)(intptr_t)buf;
    FILE* f = fopen("/dev/urandom", "rb");
    if (!f) return -1;
    size_t got = fread(p, 1, (size_t)n, f);
    fclose(f);
    return got == (size_t)n ? 0 : -1;
}

/* -- AES-256 (FIPS 197) — internal-ref portable, geen OpenSSL ------------ */

static uint8_t SBOX[256];
static uint8_t INV_SBOX[256];
static int g_aes_ok = 0;   /* 1 na geslaagde KAT-selftest bij dlopen */

static uint8_t rotl8(uint8_t x, int s) {
    return (uint8_t)((x << s) | (x >> (8 - s)));
}

static uint8_t gmul(uint8_t a, uint8_t b) {
    uint8_t p = 0;
    for (int i = 0; i < 8; i++) {
        if (b & 1) p ^= a;
        uint8_t hi = (uint8_t)(a & 0x80);
        a = (uint8_t)(a << 1);
        if (hi) a ^= 0x1b;
        b >>= 1;
    }
    return p;
}

/* S-box generatie in GF(2^8) (inverse + affiene transformatie) */
static void aes_init_tables(void) {
    uint8_t p = 1, q = 1;
    do {
        /* p *= 3 */
        p = (uint8_t)(p ^ (p << 1) ^ ((p & 0x80) ? 0x1b : 0x00));
        /* q /= 3 (== * 0xf6) */
        q ^= (uint8_t)(q << 1);
        q ^= (uint8_t)(q << 2);
        q ^= (uint8_t)(q << 4);
        if (q & 0x80) q ^= 0x09;
        uint8_t x = (uint8_t)(q ^ rotl8(q,1) ^ rotl8(q,2) ^ rotl8(q,3) ^ rotl8(q,4));
        SBOX[p] = (uint8_t)(x ^ 0x63);
    } while (p != 1);
    SBOX[0] = 0x63;
    for (int i = 0; i < 256; i++) INV_SBOX[SBOX[i]] = (uint8_t)i;
}

/* Key expansion AES-256: Nk=8, Nr=14, 240 bytes round keys */
static void aes256_expand_key(const uint8_t* key, uint8_t* rk) {
    static const uint8_t RCON[8] = {0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80};
    memcpy(rk, key, 32);
    uint8_t t[4];
    for (int i = 8; i < 60; i++) {
        memcpy(t, rk + 4*(i-1), 4);
        if (i % 8 == 0) {
            uint8_t t0 = t[0];
            t[0] = (uint8_t)(SBOX[t[1]] ^ RCON[i/8 - 1]);
            t[1] = SBOX[t[2]];
            t[2] = SBOX[t[3]];
            t[3] = SBOX[t0];
        } else if (i % 8 == 4) {
            t[0] = SBOX[t[0]]; t[1] = SBOX[t[1]];
            t[2] = SBOX[t[2]]; t[3] = SBOX[t[3]];
        }
        rk[4*i+0] = (uint8_t)(rk[4*(i-8)+0] ^ t[0]);
        rk[4*i+1] = (uint8_t)(rk[4*(i-8)+1] ^ t[1]);
        rk[4*i+2] = (uint8_t)(rk[4*(i-8)+2] ^ t[2]);
        rk[4*i+3] = (uint8_t)(rk[4*(i-8)+3] ^ t[3]);
    }
}

static uint8_t xtime(uint8_t x) {
    return (uint8_t)((x << 1) ^ ((x & 0x80) ? 0x1b : 0x00));
}

static void add_round_key(uint8_t* s, const uint8_t* rk) {
    for (int i = 0; i < 16; i++) s[i] ^= rk[i];
}
static void sub_bytes(uint8_t* s)   { for (int i = 0; i < 16; i++) s[i] = SBOX[s[i]]; }
static void inv_sub_bytes(uint8_t* s){ for (int i = 0; i < 16; i++) s[i] = INV_SBOX[s[i]]; }

static void shift_rows(uint8_t* s) {
    uint8_t t;
    t = s[1];  s[1]  = s[5];  s[5]  = s[9];  s[9]  = s[13]; s[13] = t;
    t = s[2];  s[2]  = s[10]; s[10] = t;
    t = s[6];  s[6]  = s[14]; s[14] = t;
    t = s[15]; s[15] = s[11]; s[11] = s[7];  s[7]  = s[3];  s[3]  = t;
}
static void inv_shift_rows(uint8_t* s) {
    uint8_t t;
    t = s[13]; s[13] = s[9];  s[9]  = s[5];  s[5]  = s[1];  s[1]  = t;
    t = s[2];  s[2]  = s[10]; s[10] = t;
    t = s[6];  s[6]  = s[14]; s[14] = t;
    t = s[3];  s[3]  = s[7];  s[7]  = s[11]; s[11] = s[15]; s[15] = t;
}

static void mix_columns(uint8_t* s) {
    for (int c = 0; c < 4; c++) {
        uint8_t* p = s + 4*c;
        uint8_t a0 = p[0], a1 = p[1], a2 = p[2], a3 = p[3];
        uint8_t all = (uint8_t)(a0 ^ a1 ^ a2 ^ a3);
        p[0] ^= (uint8_t)(all ^ xtime((uint8_t)(a0 ^ a1)));
        p[1] ^= (uint8_t)(all ^ xtime((uint8_t)(a1 ^ a2)));
        p[2] ^= (uint8_t)(all ^ xtime((uint8_t)(a2 ^ a3)));
        p[3] ^= (uint8_t)(all ^ xtime((uint8_t)(a3 ^ a0)));
    }
}
static void inv_mix_columns(uint8_t* s) {
    for (int c = 0; c < 4; c++) {
        uint8_t* p = s + 4*c;
        uint8_t a0 = p[0], a1 = p[1], a2 = p[2], a3 = p[3];
        p[0] = (uint8_t)(gmul(a0,14) ^ gmul(a1,11) ^ gmul(a2,13) ^ gmul(a3,9));
        p[1] = (uint8_t)(gmul(a0,9)  ^ gmul(a1,14) ^ gmul(a2,11) ^ gmul(a3,13));
        p[2] = (uint8_t)(gmul(a0,13) ^ gmul(a1,9)  ^ gmul(a2,14) ^ gmul(a3,11));
        p[3] = (uint8_t)(gmul(a0,11) ^ gmul(a1,13) ^ gmul(a2,9)  ^ gmul(a3,14));
    }
}

static void aes256_encrypt_block(const uint8_t rk[240], const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    memcpy(s, in, 16);
    add_round_key(s, rk);
    for (int round = 1; round < 14; round++) {
        sub_bytes(s);
        shift_rows(s);
        mix_columns(s);
        add_round_key(s, rk + 16*round);
    }
    sub_bytes(s);
    shift_rows(s);
    add_round_key(s, rk + 16*14);
    memcpy(out, s, 16);
}

static void aes256_decrypt_block(const uint8_t rk[240], const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    memcpy(s, in, 16);
    add_round_key(s, rk + 16*14);
    for (int round = 13; round >= 1; round--) {
        inv_shift_rows(s);
        inv_sub_bytes(s);
        add_round_key(s, rk + 16*round);
        inv_mix_columns(s);
    }
    inv_shift_rows(s);
    inv_sub_bytes(s);
    add_round_key(s, rk);
    memcpy(out, s, 16);
}

/* forward declarations (constructor-selftest staat vóór de definities) */
int64_t ndb_sec_aes_encrypt(int64_t key, int64_t iv, int64_t data,
                            int64_t data_len, int64_t out, int64_t out_cap);
int64_t ndb_sec_aes_decrypt(int64_t key, int64_t iv, int64_t data,
                            int64_t data_len, int64_t out, int64_t out_cap);

/* KAT-selftest bij dlopen (internal-ref): FIPS 197 C.3 (block) + SP 800-38A
 * F.2.5 (CBC) + PKCS7-roundtrip via de publieke entry points. Bij falen
 * blijven de AES-functies uit (-100) zodat corrupte crypto nooit stil
 * wordt gebruikt. */
__attribute__((constructor))
static void ndb_sec_aes_selftest(void) {
    static const uint8_t k1[32] = {
        0x60,0x3d,0xeb,0x10,0x15,0xca,0x71,0xbe,0x2b,0x73,0xae,0xf0,0x85,0x7d,0x77,0x81,
        0x1f,0x35,0x2c,0x07,0x3b,0x61,0x08,0xd7,0x2d,0x98,0x10,0xa3,0x09,0x14,0xdf,0xf4};
    static const uint8_t pt1[16] = {
        0x6b,0xc1,0xbe,0xe2,0x2e,0x40,0x9f,0x96,0xe9,0x3d,0x7e,0x11,0x73,0x93,0x17,0x2a};
    static const uint8_t ct1[16] = {
        0xf3,0xee,0xd1,0xbd,0xb5,0xd2,0xa0,0x3c,0x06,0x4b,0x5a,0x7e,0x3d,0xb1,0x81,0xf8};
    static const uint8_t iv1[16] = {
        0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,0x08,0x09,0x0a,0x0b,0x0c,0x0d,0x0e,0x0f};
    static const uint8_t cbc1[16] = {
        0xf5,0x8c,0x4c,0x04,0xd6,0xe5,0xf1,0xba,0x77,0x9e,0xab,0xfb,0x5f,0x7b,0xfb,0xd6};

    aes_init_tables();
    uint8_t rk[240];
    aes256_expand_key(k1, rk);

    /* FIPS 197 C.3: AES-256 single block ECB */
    uint8_t buf[16];
    aes256_encrypt_block(rk, pt1, buf);
    if (memcmp(buf, ct1, 16) != 0) return;
    aes256_decrypt_block(rk, ct1, buf);
    if (memcmp(buf, pt1, 16) != 0) return;

    /* SP 800-38A F.2.5: CBC eerste blok */
    uint8_t xin[16];
    for (int i = 0; i < 16; i++) xin[i] = (uint8_t)(pt1[i] ^ iv1[i]);
    aes256_encrypt_block(rk, xin, buf);
    if (memcmp(buf, cbc1, 16) != 0) return;
    aes256_decrypt_block(rk, cbc1, buf);
    for (int i = 0; i < 16; i++) buf[i] ^= iv1[i];
    if (memcmp(buf, pt1, 16) != 0) return;

    /* PKCS7 roundtrip via de publieke functies (16 -> 32 -> 16).
     * NB: zet de vlag eerst aan — de publieke entry points checken
     * g_aes_ok zelf (constructor-deadlock anders); bij falen weer uit. */
    g_aes_ok = 1;
    uint8_t rt[32];
    int64_t elen = ndb_sec_aes_encrypt((int64_t)(intptr_t)k1, (int64_t)(intptr_t)iv1,
                                       (int64_t)(intptr_t)pt1, 16,
                                       (int64_t)(intptr_t)rt, 32);
    if (elen != 32) { g_aes_ok = 0; return; }
    uint8_t back[32];
    int64_t dlen = ndb_sec_aes_decrypt((int64_t)(intptr_t)k1, (int64_t)(intptr_t)iv1,
                                       (int64_t)(intptr_t)rt, elen,
                                       (int64_t)(intptr_t)back, 32);
    if (dlen != 16 || memcmp(back, pt1, 16) != 0) { g_aes_ok = 0; return; }
}

/* AES + PBKDF2 externs. PBKDF2-HMAC-SHA256 met de standalone SHA-256. */
int64_t ndb_sec_aes_encrypt(int64_t key, int64_t iv, int64_t data,
                            int64_t data_len, int64_t out, int64_t out_cap) {
    if (!g_aes_ok) return -100;  /* KAT-selftest gefaald (internal-ref) */
    if (!key || !iv || !data || !out) return -1;
    if (data_len < 0 || out_cap < data_len + 16) return -2;
    const uint8_t* k = (const uint8_t*)(intptr_t)key;
    const uint8_t* v = (const uint8_t*)(intptr_t)iv;
    const uint8_t* d = (const uint8_t*)(intptr_t)data;
    uint8_t* o = (uint8_t*)(intptr_t)out;
    uint8_t rk[240];
    aes256_expand_key(k, rk);
    uint8_t prev[16], blk[16];
    memcpy(prev, v, 16);
    int64_t total = data_len + (16 - (data_len % 16));  /* volledig blok extra */
    int64_t off = 0;
    while (off < total) {
        int64_t chunk = data_len - off;
        int64_t fill = (chunk >= 16) ? 16 : chunk;  /* echte data in dit blok */
        if (fill < 0) fill = 0;
        uint8_t padv = (uint8_t)(16 - fill);         /* PKCS7: 1..16 */
        for (int i = 0; i < 16; i++) {
            uint8_t b = (i < fill) ? d[off + i] : padv;
            blk[i] = (uint8_t)(b ^ prev[i]);
        }
        aes256_encrypt_block(rk, blk, o + off);
        memcpy(prev, o + off, 16);
        off += 16;
    }
    return total;
}

int64_t ndb_sec_aes_decrypt(int64_t key, int64_t iv, int64_t data,
                            int64_t data_len, int64_t out, int64_t out_cap) {
    if (!g_aes_ok) return -100;  /* KAT-selftest gefaald (internal-ref) */
    if (!key || !iv || !data || !out) return -1;
    if (data_len <= 0 || (data_len % 16) != 0 || out_cap < data_len) return -2;
    const uint8_t* k = (const uint8_t*)(intptr_t)key;
    const uint8_t* v = (const uint8_t*)(intptr_t)iv;
    const uint8_t* d = (const uint8_t*)(intptr_t)data;
    uint8_t* o = (uint8_t*)(intptr_t)out;
    uint8_t rk[240];
    aes256_expand_key(k, rk);
    uint8_t prev[16], cur[16];
    memcpy(prev, v, 16);
    for (int64_t off = 0; off < data_len; off += 16) {
        memcpy(cur, d + off, 16);
        aes256_decrypt_block(rk, cur, o + off);
        for (int i = 0; i < 16; i++) o[off + i] ^= prev[i];
        memcpy(prev, cur, 16);
    }
    /* PKCS7-validate. Bij foute padding blijft de garbage in out staan
     * (zelfde semantics als CommonCrypto one-shot): callers die de buffer
     * na een fout-code lezen, zien dan géén oude plaintext meer. */
    uint8_t pad = o[data_len - 1];
    if (pad < 1 || pad > 16) return -3;
    for (int i = 1; i <= pad; i++) {
        if (o[data_len - i] != pad) return -3;
    }
    return data_len - pad;
}

int64_t ndb_sec_pbkdf2_sha256(int64_t pw, int64_t pw_len,
                              int64_t salt, int64_t salt_len,
                              int64_t iter, int64_t out) {
    /* PBKDF2-HMAC-SHA256 met de standalone SHA-256 — volledig portable. */
    unsigned char* o = (unsigned char*)(intptr_t)out;
    const unsigned char* p = (const unsigned char*)(intptr_t)pw;
    const unsigned char* s = (const unsigned char*)(intptr_t)salt;

    /* HMAC key = pw (korter dan block: zero-pad; langer: hash) */
    unsigned char key[64] = {0};
    if (pw_len <= 64) {
        memcpy(key, p, (size_t)pw_len);
    } else {
        nc_sha256_raw(p, (size_t)pw_len, key);
    }
    unsigned char ipad[64+32], opad[64+32];
    for (int i = 0; i < 64; i++) {
        ipad[i] = key[i] ^ 0x36;
        opad[i] = key[i] ^ 0x5c;
    }
    /* 1 output-blok (32 bytes) is genoeg voor NDB key-derivatie */
    unsigned char cnt[4] = {0,0,0,1};
    /* U1 = HMAC(pw, salt || 0001). internal-ref fix: de oude code berekende
     * alléén de inner hash (SHA(ipad||salt||cnt)) en miste de outer pass
     * (SHA(opad||inner)) — afwijkende keys t.o.v. macOS/CommonCrypto, dus
     * NDB2-containers niet cross-platform leesbaar. Nu RFC 2898-correct. */
    unsigned char u[32];
    {
        size_t innerlen = 64 + (size_t)salt_len + 4;
        size_t msglen = innerlen > 96 ? innerlen : 96;  /* outer = 64+32 */
        unsigned char* msg = (unsigned char*)malloc(msglen);
        if (!msg) return -1;
        memcpy(msg, ipad, 64);
        memcpy(msg + 64, s, (size_t)salt_len);
        memcpy(msg + 64 + salt_len, cnt, 4);
        nc_sha256_raw(msg, innerlen, u);        /* inner */
        memcpy(msg, opad, 64);
        memcpy(msg + 64, u, 32);
        nc_sha256_raw(msg, 96, u);              /* outer */
        free(msg);
    }
    unsigned char ret[32];
    memcpy(ret, u, 32);
    for (int64_t it = 1; it < iter; it++) {
        /* HMAC(pw, U_{it}) */
        size_t msglen = 64 + 32;
        unsigned char* msg = (unsigned char*)malloc(msglen);
        if (!msg) return -1;
        memcpy(msg, ipad, 64);
        memcpy(msg + 64, u, 32);
        nc_sha256_raw(msg, msglen, u);
        memcpy(msg, opad, 64);
        memcpy(msg + 64, u, 32);
        nc_sha256_raw(msg, 64 + 32, u);
        free(msg);
        for (int i = 0; i < 32; i++) ret[i] ^= u[i];
    }
    memcpy(o, ret, 32);
    ndb_sec_wipe((int64_t)(intptr_t)ret, 32);
    return 0;
}
