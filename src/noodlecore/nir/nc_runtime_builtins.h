// NC Runtime Builtins Header
// Auto-generated C implementations for NC __builtin_* functions.
// This file is included by nc_to_c.py generated C code.
#pragma once

#ifdef _WIN32
/* internal-ref (16nov): rand_s() vereist _CRT_RAND_S vóór de ÉRSTE
 * <stdlib.h>-include (hierboven in de _WIN32-blokken). */
#define _CRT_RAND_S 1
#endif

#include <math.h>
#include <ctype.h>
#include <errno.h>
#include <string.h>
#ifdef _WIN32
/* internal-ref: MinGW-port — POSIX-only headers weglaten; <strings.h>
 * heeft geen functies die we gebruiken (strcasecmp via string.h
 * _stricmp-alias hieronder). */
#include <stdlib.h>
#include <stdio.h>
#include <stdint.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/time.h>
#include <dirent.h>
#include <time.h>
#include <direct.h>
#include <process.h>
#include <io.h>
#include <windows.h>   /* internal-ref: SYSTEM_INFO, DWORD, GetModuleFileNameA */
/* --- Windows-compat voor POSIX-symbolen in deze header ------------
 * popen/pclose: _popen/_pclose (process.h, ANSI-compat).
 * fork/setsid/execl: subprocess via system() — stub hieronder.
 * setenv/unsetenv: MSVCRT heeft die niet — _putenv. */
#define popen  _popen
#define pclose _pclose
static inline int nc_win_setenv(const char* n, const char* v, int o) {
    (void)o; /* MSVCRT: overschrijven is default */
    size_t len = strlen(n) + strlen(v) + 2;
    char* s = (char*)malloc(len);
    snprintf(s, len, "%s=%s", n, v);
    int r = _putenv(s);
    free(s);
    return r;
}
#define setenv(n, v, o) nc_win_setenv(n, v, o)
static inline int nc_win_unsetenv(const char* n) {
    return _putenv(n);  /* naam zonder = verwijdert op MSVCRT */
}
#define unsetenv(n) nc_win_unsetenv(n)
/* strptime: geen MSVCRT — minimale ISO-stub (gebruikers: time_parse) */
static inline char* nc_win_strptime_stub(const char* s, const char* f, struct tm* t) {
    (void)s; (void)f; (void)t; return NULL;
}
#define strptime(s, f, t) nc_win_strptime_stub(s, f, t)
#else
#include <strings.h>
#include <stdlib.h>
#include <stdio.h>
#include <stdint.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <dirent.h>
#include <fnmatch.h>
#include <regex.h>
#include <pthread.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <sched.h>
#include <time.h>
#endif
#include <stdarg.h>
/* internal-ref: arc4random-shim voor musl. arc4random/uniform/buf zijn BSD+macOS
 * en glibc >= 2.36; musl (Alpine) biedt ze NIET -> implicit-declaration error
 * op de eerste NC-codegen-TU (noodledb_sql.c:1966, bewezen 2okt). Shim via
 * getrandom(2) (Linux-kernel, v3.17+; elke Alpine/musl/glibc-land heeft dit).
 * macOS (__APPLE__) en glibc >= 2.36 gebruiken de native arc4random —
 * géén gedragsverandering daar. */
#if !defined(__APPLE__) && !defined(_WIN32)
#  if defined(__GLIBC__) && defined(__GLIBC_PREREQ)
#    if __GLIBC_PREREQ(2, 36)
#      define NC_HAVE_NATIVE_ARC4RANDOM 1
#    endif
#  endif
#  ifndef NC_HAVE_NATIVE_ARC4RANDOM
#include <sys/random.h>
static inline uint32_t arc4random(void) {
    uint32_t v = 0;
    long r = getrandom(&v, sizeof(v), 0);
    if (r != (long)sizeof(v)) {
        /* fallback-mix bij kort lezen: deterministisch maar zeldzaam */
        struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
        v ^= (uint32_t)ts.tv_nsec ^ (uint32_t)(getpid() << 16);
    }
    return v;
}
static inline uint32_t arc4random_uniform(uint32_t upper_bound) {
    /* modulo met rejectie op bias-randen (OpenBSD-aanpak) */
    uint32_t r, min = (uint32_t)(-(int64_t)upper_bound) % upper_bound;
    for (;;) { r = arc4random(); if (r >= min) return r % upper_bound; }
}
static inline void arc4random_buf(void* buf, size_t n) {
    long got = 0;
    while ((size_t)got < n) {
        long r = getrandom((char*)buf + got, n - (size_t)got, 0);
        if (r <= 0) break;
        got += r;
    }
}
#  endif
#endif
#if defined(_WIN32)
/* internal-ref-Windows (16nov): arc4random bestaat niet op Windows/MinGW —
 * implicit-declaration error op de eerste TU (bewezen Asus/MSYS2-gcc 16nov).
 * Shim via rand_s() (RtlGenRandom, cryptografisch). _CRT_RAND_S moet vóór
 * de EERSTE <stdlib.h>-include, maar gegenereerde TU's includen stdlib
 * vóór deze header — daarom zelf het prototype (matcht UCRT: errno_t=int). */
int rand_s(unsigned int*);
static inline uint32_t arc4random(void) {
    unsigned int v = 0;
    rand_s(&v);
    return (uint32_t)v;
}
static inline uint32_t arc4random_uniform(uint32_t upper_bound) {
    uint32_t r, min = (uint32_t)(-(int64_t)upper_bound) % upper_bound;
    for (;;) { r = arc4random(); if (r >= min) return r % upper_bound; }
}
static inline void arc4random_buf(void* buf, size_t n) {
    unsigned char* p = (unsigned char*)buf;
    size_t i = 0;
    while (i < n) {
        unsigned int x = 0;
        if (rand_s(&x) != 0) break;
        size_t c = (n - i) < sizeof(x) ? (n - i) : sizeof(x);
        for (size_t k = 0; k < c; k++) p[i++] = (unsigned char)(x >> (8 * k));
    }
}
#endif
/* internal-ref: platform-neutrale crypto. macOS = CommonCrypto (voorheen
 * unconditional — brak elke Linux-compile). Linux = OpenSSL libcrypto:
 * eigen prototypes, dus GEEN libssl-dev headers nodig; gelinkt wordt
 * tegen het letterlijke libcrypto.so.3 (pip_t[] hieronder, pitfall_suite
 * voegt het pad toe op niet-Darwin). glibc 2.36+ levert arc4random*. */
#if defined(__APPLE__)
#include <CommonCrypto/CommonCrypto.h>
#include <CommonCrypto/CommonHMAC.h>
#elif defined(_WIN32)
/* internal-ref: MinGW — geen sys/resource.h/libcrypto; crypto-builtins zijn
 * Windows-stubs (hash = later ticket, CPU-fallback overal). */
#include <stdint.h>
#include <stddef.h>
static inline unsigned char* nc_win_sha_stub(const unsigned char* d, size_t n,
                                              unsigned char* out) {
    (void)d; (void)n; (void)out; return NULL;
}
#define SHA1(d,n,o)  nc_win_sha_stub((d),(n),(o))
#define SHA224(d,n,o) nc_win_sha_stub((d),(n),(o))
#define SHA256(d,n,o) nc_win_sha_stub((d),(n),(o))
#define SHA384(d,n,o) nc_win_sha_stub((d),(n),(o))
#define SHA512(d,n,o) nc_win_sha_stub((d),(n),(o))
#define MD5(d,n,o)   nc_win_sha_stub((d),(n),(o))
/* CC_* compat op Windows: map naar stubs */
#define CC_LONG size_t
#define CC_MD5(d, n, md)  nc_win_sha_stub((d), (size_t)(n), (md))
#define CC_SHA1(d, n, md) nc_win_sha_stub((d), (size_t)(n), (md))
#define CC_SHA224(d, n, md) nc_win_sha_stub((d), (size_t)(n), (md))
#define CC_SHA256(d, n, md) nc_win_sha_stub((d), (size_t)(n), (md))
#define CC_SHA384(d, n, md) nc_win_sha_stub((d), (size_t)(n), (md))
#define CC_SHA512(d, n, md) nc_win_sha_stub((d), (size_t)(n), (md))
/* internal-ref-Windows (16nov): HMAC/EVP bestaan niet op MinGW zonder OpenSSL —
 * stub-definities zodat de HMAC-builtins compileren én linken (return NULL,
 * zelfde contract als de sha-stubs hierboven; echte Windows-crypto = later
 * ticket). static inline: per-TU definitie, geen symboolconflict. */
static inline const void* EVP_sha1(void)   { return NULL; }
static inline const void* EVP_sha224(void) { return NULL; }
static inline const void* EVP_sha256(void) { return NULL; }
static inline const void* EVP_sha512(void) { return NULL; }
static inline unsigned char* HMAC(const void* evp_md, const void* key, int key_len,
                    const unsigned char* data, size_t data_len,
                    unsigned char* out, unsigned int* out_len) {
    (void)evp_md; (void)key; (void)key_len; (void)data; (void)data_len;
    if (out_len) *out_len = 0;
    return out; /* geen NULL: caller kopieert 0 bytes — veilig contract */
}
/* --- internal-ref-Windows (16nov): POSIX-functies ontbrekend op MinGW -------
 * getppid/realpath/fnmatch/lstat+S_ISLNK komen in stdlib/paths-builtinsecties
 * voor en bestaan niet (of onder andere naam) op Windows. Shims hier. */
#include <process.h>   /* _getpid() */
static inline int getppid(void) { return 0; } /* geen POSIX-ouder op Windows */
static inline char* realpath(const char* path, char* resolved) {
    /* _fullpath resolved tegen cwd; resolved==NULL is niet-ondersteund
     * (callers gebruiken hier altijd een buffer) */
    return _fullpath(resolved, path, 4096);
}
static inline int nc_win_fnmatch_impl(const char* pat, const char* s) {
    /* zelfbevattende * ? matcher — géén shlwapi-link nodig */
    if (*pat == '\0') return *s == '\0' ? 0 : 1;
    if (*pat == '*') {
        while (pat[1] == '*') pat++;
        if (pat[1] == '\0') return 0;
        for (const char* t = s; ; t++) {
            if (nc_win_fnmatch_impl(pat + 1, t) == 0) return 0;
            if (*t == '\0') break;
        }
        return 1;
    }
    if (*s == '\0') return 1;
    if (*pat == '?' || *pat == *s) return nc_win_fnmatch_impl(pat + 1, s + 1);
    return 1;
}
static inline int fnmatch(const char* pat, const char* s, int flags) {
    (void)flags;
    return nc_win_fnmatch_impl(pat, s);
}
#ifndef FNM_NOMATCH
#define FNM_NOMATCH 1
#endif
/* lstat op Windows: geen symlinks in MSVCRT-stat — val terug op stat */
#define lstat(p, s) stat(p, s)
#define S_ISLNK(m) (0) /* MSVCRT stat heeft geen symlink-mode */

#else
/* Minimale OpenSSL prototypes (ABI-stable, zelfde vorm als openssl/sha.h).
 * unsigned char* SHAxxx(const unsigned char*, size_t, unsigned char*)
 * HMAC: via de 1-shot	EVP-macro bestaat niet zonder headers; we gebruiken
 * HMAC() uit openssl/hmac.h — prototype hieronder. */
#if !defined(_WIN32)
#include <sys/resource.h>   /* internal-ref: PRIO_PROCESS ontbreekt zonder deze op glibc */
#endif
unsigned char* SHA1(const unsigned char*, size_t, unsigned char*);
unsigned char* SHA224(const unsigned char*, size_t, unsigned char*);
unsigned char* SHA256(const unsigned char*, size_t, unsigned char*);
unsigned char* SHA384(const unsigned char*, size_t, unsigned char*);
unsigned char* SHA512(const unsigned char*, size_t, unsigned char*);
unsigned char* MD5(const unsigned char*, size_t, unsigned char*);
unsigned char* HMAC(const void* evp_md, const void* key, int key_len,
                   const unsigned char* data, size_t data_len,
                   unsigned char* out, unsigned int* out_len);
/* evp_md handles: de EVP_sha*() functies heten ook symbolen in libcrypto */
const void* EVP_sha1(void);
const void* EVP_sha224(void);
const void* EVP_sha256(void);
const void* EVP_sha512(void);
const void* EVP_md5(void);
/* NOO-3872: EVP AES-GCM prototypes (ABI-stable, geen libssl-dev headers nodig).
 * Typen als opaque struct-typedefs; gelinkt tegen libcrypto.so.3. */
typedef struct evp_cipher_st EVP_CIPHER;
typedef struct evp_cipher_ctx_st EVP_CIPHER_CTX;
EVP_CIPHER_CTX* EVP_CIPHER_CTX_new(void);
void EVP_CIPHER_CTX_free(EVP_CIPHER_CTX*);
int EVP_EncryptInit_ex(EVP_CIPHER_CTX*, const EVP_CIPHER*, void*, const unsigned char*, const unsigned char*);
int EVP_DecryptInit_ex(EVP_CIPHER_CTX*, const EVP_CIPHER*, void*, const unsigned char*, const unsigned char*);
int EVP_CIPHER_CTX_ctrl(EVP_CIPHER_CTX*, int, int, void*);
int EVP_EncryptUpdate(EVP_CIPHER_CTX*, unsigned char*, int*, const unsigned char*, int);
int EVP_DecryptUpdate(EVP_CIPHER_CTX*, unsigned char*, int*, const unsigned char*, int);
int EVP_EncryptFinal_ex(EVP_CIPHER_CTX*, unsigned char*, int*);
int EVP_DecryptFinal_ex(EVP_CIPHER_CTX*, unsigned char*, int*);
const EVP_CIPHER* EVP_aes_128_gcm(void);
const EVP_CIPHER* EVP_aes_256_gcm(void);
const EVP_CIPHER* EVP_aes_128_cbc(void);
const EVP_CIPHER* EVP_aes_256_cbc(void);
int RAND_bytes(unsigned char*, int);
/* CC_* compat: bodies hieronder gebruiken CC_SHA256(..., CC_LONG)x — op
 * Linux mappen we die 1-op-1 op de OpenSSL tegenhangers. */
#define CC_LONG size_t
#define CC_MD5(d, n, md) MD5((d), (n), (md))
#define CC_SHA1(d, n, md) SHA1((d), (n), (md))
#define CC_SHA224(d, n, md) SHA224((d), (n), (md))
#define CC_SHA256(d, n, md) SHA256((d), (n), (md))
#define CC_SHA384(d, n, md) SHA384((d), (n), (md))
#define CC_SHA512(d, n, md) SHA512((d), (n), (md))
#define NC_CRYPTO_LINUX 1
#endif

// Forward declarations for runtime functions (defined in nc_runtime_min.c)
extern int64_t array_push(int64_t arr, int64_t val);
extern int64_t array_length(int64_t arr);
extern int64_t array_get(int64_t arr, int64_t idx);
extern int64_t __builtin_file_write(int64_t fd, int64_t buf, int64_t len);

// Essential print/string builtins
static inline int64_t __builtin_print(int64_t s) { const char* str=(const char*)(intptr_t)s; if(str) printf("%s", str); return 0; }
static inline int64_t __builtin_print_str(int64_t s) { const char* str=(const char*)(intptr_t)s; if(str) printf("%s", str); return 0; }
static inline int64_t __builtin_print_int(int64_t v) { printf("%lld", (long long)v); return 0; }
static inline int64_t __builtin_print_float(int64_t v) { double d=*(double*)&v; printf("%g", d); return 0; }
static inline int64_t __builtin_int_to_string(int64_t v) { char* buf=(char*)malloc(32); snprintf(buf,32,"%lld",(long long)v); return (int64_t)(intptr_t)buf; }
static inline int64_t __builtin_string_length(int64_t s) { return s ? (int64_t)strlen((const char*)(intptr_t)s) : 0; }
static inline int64_t __builtin_string_concat(int64_t a, int64_t b) {
    const char* sa=(const char*)(intptr_t)a; const char* sb=(const char*)(intptr_t)b;
    size_t la = sa ? strlen(sa) : 0;
    size_t lb = sb ? strlen(sb) : 0;
    char* buf = (char*)malloc(la + lb + 1);
    if (sa) memcpy(buf, sa, la);
    if (sb) memcpy(buf + la, sb, lb);
    buf[la + lb] = 0;
    return (int64_t)(intptr_t)buf;
}
/* NOO-3455: NULL-veilig, zelfde semantiek als __nc_string_equals in
 * nc_runtime_min.c (de static-inline alias hieronder in deze header
 * overschaduwt die definitie binnen de TU). `s == null` wordt door de
 * codegen verlaagd tot __nc_string_equals(s, 0) -> strcmp(s, NULL) SEGV
 * (env.nc env_get, bewezen met probe p_env). */
static inline int64_t __builtin_string_equals(int64_t a, int64_t b) {
    if (a == b) return 1;
    if (a == 0 || b == 0) return 0;
    return strcmp((const char*)(intptr_t)a, (const char*)(intptr_t)b)==0?1:0;
}
static inline int64_t __builtin_string_find(int64_t s, int64_t sub) { const char* p=strstr((const char*)(intptr_t)s,(const char*)(intptr_t)sub); return p ? (int64_t)(p-(const char*)(intptr_t)s) : -1; }
static inline int64_t __builtin_string_replace(int64_t s, int64_t old, int64_t new_s) {
    static char buf[8192]; const char* src=(const char*)(intptr_t)s; const char* o=(const char*)(intptr_t)old; const char* n=(const char*)(intptr_t)new_s;
    if(!src||!o||!n) return s; size_t ol=strlen(o),nl=strlen(n); char* out=buf;
    while(*src && out<buf+8190) { if(strncmp(src,o,ol)==0) { strncpy(out,n,nl); out+=nl; src+=ol; } else *out++=*src++; }
    *out=0; return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_substring(int64_t s, int64_t start, int64_t end) {
    const char* src=(const char*)(intptr_t)s; if(!src) return 0;
    size_t len=strlen(src); if(start<0) start=0; if(end<0||end>len) end=len;
    if(start>=end) { return (int64_t)(intptr_t)""; }
    size_t slen = end-start;
    char* buf = (char*)malloc(slen+1);
    memcpy(buf, src+start, slen); buf[slen]=0;
    return (int64_t)(intptr_t)buf;
}

// =====================================================================
// NC Math Runtime (C math.h-based)
// =====================================================================

static inline int64_t __builtin_acos(int64_t a) {
    double da = *(double*)&a;
    double r = acos(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_asin(int64_t a) {
    double da = *(double*)&a;
    double r = asin(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_atan(int64_t a) {
    double da = *(double*)&a;
    double r = atan(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_ceil(int64_t a) {
    double da = *(double*)&a;
    double r = ceil(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_cos(int64_t a) {
    double da = *(double*)&a;
    double r = cos(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_exp(int64_t a) {
    double da = *(double*)&a;
    double r = exp(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_floor(int64_t a) {
    double da = *(double*)&a;
    double r = floor(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_log(int64_t a) {
    double da = *(double*)&a;
    double r = log(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_log10(int64_t a) {
    double da = *(double*)&a;
    double r = log10(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_round(int64_t a) {
    double da = *(double*)&a;
    double r = round(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_sin(int64_t a) {
    double da = *(double*)&a;
    double r = sin(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_sqrt(int64_t a) {
    double da = *(double*)&a;
    double r = sqrt(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_tan(int64_t a) {
    double da = *(double*)&a;
    double r = tan(da);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_atan2(int64_t a, int64_t b) {
    double da = *(double*)&a; double db = *(double*)&b;
    double r = atan2(da, db);
    return *(int64_t*)&r;
}

static inline int64_t __builtin_pow(int64_t a, int64_t b) {
    double da = *(double*)&a; double db = *(double*)&b;
    double r = pow(da, db);
    return *(int64_t*)&r;
}

// =====================================================================
// NC String Runtime (C string.h-based)
// =====================================================================

static char split_buf[8192];
static char* split_ctx = NULL;

static inline int64_t __builtin_char_at(int64_t s_ptr, int64_t idx) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s || idx < 0) return 0;
    return (int64_t)(unsigned char)s[idx];
}

static inline int64_t __builtin_char_code(int64_t s_ptr, int64_t idx) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s || idx < 0) return 0;
    return (int64_t)(unsigned char)s[idx];
}

static inline int64_t __builtin_char_from_code(int64_t code) {
    static char buf[2];
    buf[0] = (char)code; buf[1] = 0;
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_console_write(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (s) fputs(s, stdout);
    return 0;
}

static inline int64_t __builtin_cstr_to_str(int64_t s) { return s; }

static inline int64_t __builtin_float_to_string(int64_t d_packed) {
    static char buf[64];
    double d = *(double*)&d_packed;
    snprintf(buf, sizeof(buf), "%g", d);
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_float_to_string_fixed(int64_t d_packed, int64_t dec) {
    static char buf[64];
    double d = *(double*)&d_packed;
    char fmt[16];
    snprintf(fmt, sizeof(fmt), "%%.%lldf", (long long)dec);
    snprintf(buf, sizeof(buf), fmt, d);
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_read_float(void) {
    double v = 0;
    if (scanf("%lf", &v) != 1) return 0;
    return *(int64_t*)&v;
}

static inline int64_t __builtin_read_int(void) {
    long long v = 0;
    if (scanf("%lld", &v) != 1) return 0;
    return (int64_t)v;
}

static inline int64_t __builtin_read_string(void) {
    static char buf[4096];
    if (!fgets(buf, sizeof(buf), stdin)) return 0;
    buf[strcspn(buf, "\n")] = 0;
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_str_to_cstr(int64_t s) { return s; }
// 1-arg free-stub (4dec, NOO-3455): NC-callers geven een int64-handle/pointer;
// NC 'X as int64' op een pointer rendert als (int64_t*)-cast, dus de stub neemt
// int64 en cast't hier naar void* voor C free().
static inline void __builtin_free(int64_t v) { free((void*)(uintptr_t)v); }

static inline int64_t __builtin_string_compare(int64_t a_ptr, int64_t b_ptr) {
    const char* a = (const char*)(intptr_t)a_ptr;
    const char* b = (const char*)(intptr_t)b_ptr;
    if (!a) return b ? -1 : 0;
    if (!b) return 1;
    return (int64_t)strcmp(a, b);
}

static inline int64_t __builtin_string_equals_ignore_case(int64_t a_ptr, int64_t b_ptr) {
    const char* a = (const char*)(intptr_t)a_ptr;
    const char* b = (const char*)(intptr_t)b_ptr;
    if (!a || !b) return 0;
    return strcasecmp(a, b) == 0 ? 1 : 0;
}

static inline int64_t __builtin_string_split(int64_t s_ptr, int64_t d_ptr) {
    // Simple split: returns first token, modifies static state
    static char* save = NULL;
    char* s = (char*)(intptr_t)s_ptr;
    char* delim = (char*)(intptr_t)d_ptr;
    if (!s || !delim) return 0;
    if (s != save) { strncpy(split_buf, s, 8191); split_buf[8191]=0; save = split_buf; }
    char* tok = strtok_r(save, delim, &split_ctx);
    return tok ? (int64_t)(intptr_t)tok : 0;
}

static inline int64_t __builtin_string_starts_with(int64_t s_ptr, int64_t p_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    const char* prefix = (const char*)(intptr_t)p_ptr;
    if (!s || !prefix) return 0;
    size_t lp = strlen(prefix);
    return strncmp(s, prefix, lp) == 0 ? 1 : 0;
}

static inline int64_t __builtin_string_to_float(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    double r = s ? atof(s) : 0.0;
    return *(int64_t*)&r;
}

static inline int64_t __builtin_string_to_int(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    return s ? atoll(s) : 0;
}

static inline int64_t __builtin_trim_right(int64_t s_ptr) {
    char* s = (char*)(intptr_t)s_ptr;
    if (!s) return 0;
    int n = strlen(s) - 1;
    while (n >= 0 && isspace((unsigned char)s[n])) { s[n] = 0; n--; }
    return s_ptr;
}

// =====================================================================
// NC Type Conversions & Utilities
// =====================================================================

static inline int64_t __builtin_args(void) {
    return 0;  // TODO: argc/argv support
}

static inline int64_t __builtin_errno(void) {
    return (int64_t)errno;
}

static inline int64_t __builtin_float_to_int(int64_t d_packed) {
    double d = *(double*)&d_packed;
    return (int64_t)d;
}

static inline int64_t __builtin_get_local_ip(void) {
    static char ip_buf[64];
    strcpy(ip_buf, "127.0.0.1");
    return (int64_t)(intptr_t)ip_buf;
}

static inline int64_t __builtin_get_type_id(int64_t v) {
    // Simplified: all int64 → 1 (int type)
    return 1;
}

static inline int64_t __builtin_int_to_float(int64_t i) {
    double d = (double)i;
    return *(int64_t*)&d;
}

#ifdef _WIN32
static inline int64_t __builtin_is_port_available(int64_t port) { (void)port; return 0; }  /* internal-ref: winsock=later */
#else
static inline int64_t __builtin_is_port_available(int64_t port) {
    int sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) return 0;
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = INADDR_LOOPBACK;
    int ok = bind(sock, (struct sockaddr*)&addr, sizeof(addr)) == 0 ? 1 : 0;
    close(sock);
    return ok;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_is_valid_ipv4(int64_t s_ptr) { (void)s_ptr; return 0; }
#else
static inline int64_t __builtin_is_valid_ipv4(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s) return 0;
    struct in_addr addr;
    return inet_pton(AF_INET, s, &addr) == 1 ? 1 : 0;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_is_valid_ipv6(int64_t s_ptr) { (void)s_ptr; return 0; }
#else
static inline int64_t __builtin_is_valid_ipv6(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s) return 0;
    struct in6_addr addr;
    return inet_pton(AF_INET6, s, &addr) == 1 ? 1 : 0;
}
#endif  /* !_WIN32 */

static inline int64_t __builtin_realloc(int64_t ptr, int64_t sz) {
    void* p = realloc((void*)(intptr_t)ptr, (size_t)sz);
    return (int64_t)(intptr_t)p;
}

static inline int64_t __builtin_strerror(int64_t err) {
    return (int64_t)(intptr_t)strerror((int)err);
}

// =====================================================================
// NC Memory Runtime
// =====================================================================

// internal-ref: mem-trio hernoemd van __builtin_* naar nc_bi_* (zelfde patroon als
// de internal-ref research-rename, nu permanent in de tree). musl/Alpine fortify
// (/usr/include/fortify/string.h) definieert C-wrappers die __builtin_memcpy/
// memset non-static aanroepen; onze static-inline-definities met die naam
// clasten ("static declaration follows non-static declaration") op elke
// TU waarin dit header geinline'd wordt (nc_to_c.py). glibc-fortify gebruikt
// alleen __builtin___memcpy_chk-varianten -> daar nooit zichtbaar geweest.
static inline int64_t nc_bi_memcmp(int64_t a, int64_t b, int64_t n) {
    return (int64_t)memcmp((const void*)(intptr_t)a, (const void*)(intptr_t)b, (size_t)n);
}

static inline int64_t nc_bi_memcpy(int64_t dst, int64_t src, int64_t n) {
    memcpy((void*)(intptr_t)dst, (const void*)(intptr_t)src, (size_t)n);
    return dst;
}

static inline int64_t nc_bi_memset(int64_t dst, int64_t val, int64_t n) {
    memset((void*)(intptr_t)dst, (int)val, (size_t)n);
    return dst;
}

// =====================================================================
// NC System/Process/Env Runtime (POSIX-based)
// =====================================================================

static inline int64_t __builtin_abort(void) { abort(); return 0; }

static inline int64_t __builtin_caller_info(void) { return 0; }

static inline int64_t __builtin_chdir(int64_t p) { return chdir((const char*)(intptr_t)p) == 0 ? 1 : 0; }

#ifdef _WIN32
static inline int64_t __builtin_cpu_count(void) { SYSTEM_INFO si; GetSystemInfo(&si); return (int64_t)(si.dwNumberOfProcessors > 0 ? si.dwNumberOfProcessors : 1); }
#else
static inline int64_t __builtin_cpu_count(void) { long n = sysconf(_SC_NPROCESSORS_ONLN); return n > 0 ? (int64_t)n : 1; }
#endif

static inline int64_t __builtin_cpu_time(void) { return (int64_t)clock(); }

static inline int64_t __builtin_cwd(void) { static char buf[4096]; return (int64_t)(intptr_t)getcwd(buf, sizeof(buf)); }

#ifdef __GNUC__
    __attribute__((always_inline))
#endif
static inline int64_t __builtin_debug_break(void) {
#ifdef __APPLE__
    __builtin_trap();
#else
    abort();  /* internal-ref: SIGTRAP bestaat niet op MinGW */
#endif
    return 0;
}

/* NOO-3455 link-gate: op macOS bestaat het symbool `_environ` niet in dyld
 * (alleen via _NSGetEnviron); Linux/other Unices houden _environ. Eén helper
 * voor beide builtins. */
#ifdef __APPLE__
#include <crt_externs.h>
static inline char** __nc_environ_ptr(void) { return *_NSGetEnviron(); }
#else
static inline char** __nc_environ_ptr(void) { extern char** _environ; return _environ; }
#endif
static inline int64_t __builtin_env_all(void) { return (int64_t)(intptr_t)__nc_environ_ptr(); }

static inline int64_t __builtin_env_get(int64_t name) { const char* v = getenv((const char*)(intptr_t)name); return v ? (int64_t)(intptr_t)v : 0; }

static inline int64_t __builtin_env_get_all(void) { return (int64_t)(intptr_t)__nc_environ_ptr(); }

static inline int64_t __builtin_env_set(int64_t n, int64_t v) { return setenv((const char*)(intptr_t)n, (const char*)(intptr_t)v, 1) == 0 ? 1 : 0; }

static inline int64_t __builtin_env_unset(int64_t n) { return unsetenv((const char*)(intptr_t)n) == 0 ? 1 : 0; }

#ifdef _WIN32
static inline int64_t __builtin_path_exe_dir(void) {
    static char buf[4096];
    DWORD n = GetModuleFileNameA(NULL, buf, sizeof(buf)-1);
    if (n == 0) return 0;
    buf[n] = 0;
    char* slash = strrchr(buf, '\\'); if (slash) *slash = 0;
    char* slash2 = strrchr(buf, '/'); if (slash2) *slash2 = 0;
    return (int64_t)(intptr_t)buf;
}
#else
static inline int64_t __builtin_path_exe_dir(void) {
    static char buf[4096]; uint32_t sz = sizeof(buf);
#ifdef __APPLE__
    _NSGetExecutablePath(buf, &sz);
#else
    ssize_t n2 = readlink("/proc/self/exe", buf, sizeof(buf)-1);
    if (n2 > 0) buf[n2] = 0;
#endif
    char* slash = strrchr(buf, '/'); if (slash) *slash = 0;
    return (int64_t)(intptr_t)buf;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_exe_path(void) {
    static char buf[4096];
    DWORD n = GetModuleFileNameA(NULL, buf, sizeof(buf)-1);
    if (n == 0) return 0;
    buf[n] = 0; return (int64_t)(intptr_t)buf;
}
#else
static inline int64_t __builtin_exe_path(void) {
#ifdef __APPLE__
    static char buf[4096]; uint32_t sz = sizeof(buf);
    _NSGetExecutablePath(buf, &sz); return (int64_t)(intptr_t)buf;
#else
    static char buf[4096];
    ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf)-1);
    if (n > 0) { buf[n] = 0; return (int64_t)(intptr_t)buf; }
    return 0;
#endif
}
#endif  /* !_WIN32 */

static inline int64_t __builtin_exec(int64_t cmd) { return (int64_t)system((const char*)(intptr_t)cmd); }

static inline int64_t __builtin_exec_async(int64_t cmd) {
    return (int64_t)(intptr_t)popen((const char*)(intptr_t)cmd, "r");
}

static inline int64_t __builtin_exec_code(int64_t code) { return 0; /* no eval in native */ }

static inline int64_t __builtin_exit(int64_t code) { exit((int)code); return 0; }

#ifdef _WIN32
static inline int64_t __builtin_get_priority(int64_t pid) { (void)pid; return 0; }
#else
static inline int64_t __builtin_get_priority(int64_t pid) { return (int64_t)getpriority(PRIO_PROCESS, (id_t)pid); }
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_hostname(void) {
    static char h[256];
    GetComputerNameA(h, (LPDWORD)&(DWORD){sizeof(h)});
    return (int64_t)(intptr_t)h;
}
#else
static inline int64_t __builtin_hostname(void) { static char h[256]; gethostname(h, sizeof(h)); return (int64_t)(intptr_t)h; }
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_load_avg(int64_t idx) { (void)idx; return 0; }
static inline int64_t __builtin_load_avg_milli(int64_t idx) { (void)idx; return 0; }
#else
static inline int64_t __builtin_load_avg(int64_t idx) {
    double avg[3]; getloadavg(avg, 3);
    idx = idx < 0 ? 0 : (idx > 2 ? 2 : idx);
    double r = avg[idx]; return *(int64_t*)&r;
}
// NOO-3455: NC heeft geen int64->double bitcast; deze variant geeft de
// load average als geheel getal x1000 (1.37 -> 1370) voor sys.load_avg.
static inline int64_t __builtin_load_avg_milli(int64_t idx) {
    double avg[3]; getloadavg(avg, 3);
    idx = idx < 0 ? 0 : (idx > 2 ? 2 : idx);
    return (int64_t)(avg[idx] * 1000.0);
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_memory_info(void) {
    MEMORYSTATUSEX ms; ms.dwLength = sizeof(ms);
    GlobalMemoryStatusEx(&ms);
    return (int64_t)ms.ullTotalPhys;
}
#else
static inline int64_t __builtin_memory_info(void) {
    long pages = sysconf(_SC_PHYS_PAGES); long ps = sysconf(_SC_PAGESIZE);
    return (int64_t)(pages * ps);
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_page_size(void) { return 4096; }
#else
static inline int64_t __builtin_page_size(void) { return (int64_t)sysconf(_SC_PAGESIZE); }
#endif  /* !_WIN32 */

static inline int64_t __builtin_path_chdir(int64_t p) { return chdir((const char*)(intptr_t)p) == 0 ? 1 : 0; }

static inline int64_t __builtin_path_cwd(void) { static char buf[4096]; return (int64_t)(intptr_t)getcwd(buf, sizeof(buf)); }

static inline int64_t __builtin_pid(void) { return (int64_t)getpid(); }

static inline int64_t __builtin_ppid(void) { return (int64_t)getppid(); }

static inline int64_t __builtin_process_getpid(void) { return (int64_t)getpid(); }

static inline int64_t __builtin_process_getppid(void) { return (int64_t)getppid(); }

#ifdef _WIN32
static inline int64_t __builtin_process_kill(int64_t pid) { return TerminateProcess((HANDLE)(intptr_t)pid, 1) ? 1 : 0; }
#else
static inline int64_t __builtin_process_kill(int64_t pid) { return kill((pid_t)pid, SIGKILL) == 0 ? 1 : 0; }
#endif

#ifdef _WIN32
static inline int64_t __builtin_process_running(int64_t pid) { (void)pid; return 0; }
#else
static inline int64_t __builtin_process_running(int64_t pid) { return kill((pid_t)pid, 0) == 0 ? 1 : 0; }
#endif

#ifdef _WIN32
static inline int64_t __builtin_process_wait(int64_t pid) { (void)pid; return 0; }
#else
static inline int64_t __builtin_process_wait(int64_t pid) { int st=0; waitpid((pid_t)pid, &st, 0); return (int64_t)st; }
#endif

/* NOO-3455: non-blocking variant. kill(pid, 0) slaagt ook op een ZOMBIE
 * (kind klaar, nog niet gereaped), dus __builtin_process_running bleef 1
 * na een snel eindigend kind en Process_join liep altijd op timeout.
 * Retour: -2 = nog actief, -1 = geen (meer) te wachten kind, anders de
 * ruwe waitpid-status (zelfde decoding als __builtin_process_wait). */
#ifdef _WIN32
static inline int64_t __builtin_process_poll(int64_t pid) { (void)pid; return -1; }
#else
static inline int64_t __builtin_process_poll(int64_t pid) {
    int st = 0; pid_t r = waitpid((pid_t)pid, &st, WNOHANG);
    if (r == 0) return -2;
    if (r < 0) return -1;
    return (int64_t)st;
}
#endif

#ifdef _WIN32
static inline int64_t __builtin_set_priority(int64_t pid, int64_t pri) { (void)pid; (void)pri; return 0; }
#else
static inline int64_t __builtin_set_priority(int64_t pid, int64_t pri) { return setpriority(PRIO_PROCESS, (id_t)pid, (int)pri) == 0 ? 1 : 0; }
#endif

static inline int64_t __builtin_stack_trace(void) { return 0; }

/* NOO-3455 (5dec): subprocess.nc run() roept aan met 6 args en verwacht een string
 * "exitcode|stdout|stderr" (de 1-arg-versie gaf 'too many arguments' en gaf de exitcode
 * als int terug). Contract nu: cmd = volledige commando-regel (NC-kant componeert args),
 * cwd = werkmap (shell-prefix 'cd <cwd> && '), stdin_data = stdin van het kind (via
 * tempfile '< '). timeout_ms is NOG GENEGERD (system() blokkeert tot het kind
 * klaar is; geen kill-timer) -- open punt, zo op het bord gemeld. use_shell/hide_window
 * zijn shell-/Windows-keuzes die op POSIX geen effect hebben (altijd /bin/sh). */
#ifdef _WIN32
/* NOO-4133: Windows-implementatie via system() + mkstemp-tempbestanden.
 * Exitcode komt direct uit system() (MinGW/MSVCRT: geen wait-status-encoding). */
static inline int64_t __builtin_subprocess_run(int64_t cmd, int64_t cwd, int64_t stdin_data,
                                               int64_t timeout_ms, int64_t use_shell, int64_t hide_window) {
    (void)timeout_ms; (void)use_shell; (void)hide_window;
    static char result[65536];
    const char* sc = (const char*)(intptr_t)cmd; if (!sc) return 0;
    result[0] = 0;
    char out_t[] = "nc_sub_out_XXXXXX"; char err_t[] = "nc_sub_err_XXXXXX"; char in_t[] = "nc_sub_in_XXXXXX";
    int has_in = 0;
    const char* sd = (const char*)(intptr_t)stdin_data;
    if (sd && sd[0]) {
        int fd = mkstemp(in_t);
        if (fd >= 0) { ssize_t w = write(fd, sd, strlen(sd)); (void)w; close(fd); has_in = 1; }
    }
    int fo = mkstemp(out_t), fe = mkstemp(err_t);
    if (fo < 0 || fe < 0) { if (fo >= 0) { close(fo); unlink(out_t); } if (fe >= 0) { close(fe); unlink(err_t); } if (has_in) unlink(in_t); return (int64_t)(intptr_t)result; }
    close(fo); close(fe);
    const char* sw = (const char*)(intptr_t)cwd;
    size_t n = strlen(sc) + (sw ? strlen(sw) : 0) + (has_in ? strlen(in_t) : 0) + strlen(out_t) + strlen(err_t) + 64;
    char* line = (char*)malloc(n);
    if (!line) { unlink(out_t); unlink(err_t); if (has_in) unlink(in_t); return (int64_t)(intptr_t)result; }
    if (sw && sw[0]) snprintf(line, n, "(cd /d \"%s\" && %s) > \"%s\" 2> \"%s\"", sw, sc, out_t, err_t);
    else snprintf(line, n, "(%s) > \"%s\" 2> \"%s\"", sc, out_t, err_t);
    if (has_in) { size_t l = strlen(line); snprintf(line + l, n - l, " < \"%s\"", in_t); }
    int st = system(line);
    free(line);
    int code = (st < 0) ? -1 : st;
    size_t off = (size_t)snprintf(result, sizeof(result), "%d|", code);
    const char* files[2] = { out_t, err_t };
    for (int k = 0; k < 2 && off + 1 < sizeof(result); k++) {
        if (k == 1 && off + 1 < sizeof(result)) result[off++] = '|';
        FILE* f = fopen(files[k], "rb");
        if (f) { size_t r; while ((r = fread(result + off, 1, sizeof(result) - off - 1, f)) > 0) off += r; fclose(f); }
    }
    result[off] = 0;
    unlink(out_t); unlink(err_t); if (has_in) unlink(in_t);
    return (int64_t)(intptr_t)result;
}
#else
static inline int64_t __builtin_subprocess_run(int64_t cmd, int64_t cwd, int64_t stdin_data,
                                               int64_t timeout_ms, int64_t use_shell, int64_t hide_window) {
    (void)timeout_ms; (void)use_shell; (void)hide_window;
    static char result[65536];
    const char* sc = (const char*)(intptr_t)cmd; if (!sc) return 0;
    result[0] = 0;
    char in_t[] = "/tmp/nc_sub_in_XXXXXX"; char out_t[] = "/tmp/nc_sub_out_XXXXXX"; char err_t[] = "/tmp/nc_sub_err_XXXXXX";
    int has_in = 0;
    const char* sd = (const char*)(intptr_t)stdin_data;
    if (sd && sd[0]) {
        int fd = mkstemp(in_t);
        if (fd >= 0) { ssize_t w = write(fd, sd, strlen(sd)); (void)w; close(fd); has_in = 1; }
    }
    int fo = mkstemp(out_t), fe = mkstemp(err_t);
    if (fo < 0 || fe < 0) { if (fo >= 0) { close(fo); unlink(out_t); } if (fe >= 0) { close(fe); unlink(err_t); } if (has_in) unlink(in_t); return (int64_t)(intptr_t)result; }
    close(fo); close(fe);
    const char* sw = (const char*)(intptr_t)cwd;
    size_t n = strlen(sc) + (sw ? strlen(sw) : 0) + (has_in ? strlen(in_t) : 0) + strlen(out_t) + strlen(err_t) + 48;
    char* line = (char*)malloc(n);
    if (!line) { unlink(out_t); unlink(err_t); if (has_in) unlink(in_t); return (int64_t)(intptr_t)result; }
    if (sw && sw[0]) snprintf(line, n, "( cd '%s' && %s ) > '%s' 2> '%s'", sw, sc, out_t, err_t);
    else snprintf(line, n, "( %s ) > '%s' 2> '%s'", sc, out_t, err_t);
    if (has_in) { size_t l = strlen(line); snprintf(line + l, n - l, " < '%s'", in_t); }
    int st = system(line);
    free(line);
    int code = WIFEXITED(st) ? WEXITSTATUS(st) : -1;
    size_t off = (size_t)snprintf(result, sizeof(result), "%d|", code);
    const char* files[2] = { out_t, err_t };
    for (int k = 0; k < 2 && off + 1 < sizeof(result); k++) {
        if (k == 1 && off + 1 < sizeof(result)) result[off++] = '|';
        int fd = open(files[k], O_RDONLY);
        if (fd >= 0) {
            ssize_t r;
            while (off + 1 < sizeof(result) && (r = read(fd, result + off, sizeof(result) - off - 1)) > 0) off += (size_t)r;
            close(fd);
        }
    }
    result[off] = 0;
    unlink(out_t); unlink(err_t); if (has_in) unlink(in_t);
    return (int64_t)(intptr_t)result;
}
#endif  /* !_WIN32 */

// =====================================================================
// NC Random Runtime
// =====================================================================

static inline int64_t __builtin_random_alphanumeric(int64_t len) {
    static char abuf[257];
    static const char chars[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    if (len > 256) len = 256;
    for (int64_t i = 0; i < len; i++) abuf[i] = chars[rand() % 62];
    abuf[len] = 0; return (int64_t)(intptr_t)abuf;
}

static inline int64_t __builtin_random_bool(void) {
    static int seeded = 0; if (!seeded) { srand((unsigned)time(NULL)); seeded = 1; }
    return rand() % 2;
}

static inline int64_t __builtin_random_float(void) {
    static int seeded = 0; if (!seeded) { srand((unsigned)time(NULL)); seeded = 1; }
    double r = (double)rand() / RAND_MAX; return *(int64_t*)&r;
}

static inline int64_t __builtin_random_gaussian(void) {
    static int seeded = 0; if (!seeded) { srand((unsigned)time(NULL)); seeded = 1; }
    double u1 = (double)rand() / RAND_MAX; double u2 = (double)rand() / RAND_MAX;
    double r = sqrt(-2*log(u1)) * cos(2*M_PI*u2); return *(int64_t*)&r;
}

static inline int64_t __builtin_random_hex(int64_t nbytes) {
    static char hexbuf[257];
    static const char hexchars[] = "0123456789abcdef";
    if (nbytes > 128) nbytes = 128;
    for (int64_t i = 0; i < nbytes; i++) { unsigned char b = (unsigned char)rand(); hexbuf[i*2] = hexchars[b>>4]; hexbuf[i*2+1] = hexchars[b&0xf]; }
    hexbuf[nbytes*2] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_random_int(int64_t lo, int64_t hi) {
    static int seeded = 0; if (!seeded) { srand((unsigned)time(NULL)); seeded = 1; }
    if (hi <= lo) return lo;
    return lo + (int64_t)(rand() % (hi - lo + 1));
}

static inline int64_t __builtin_random_int_full(void) {
    static int seeded = 0; if (!seeded) { srand((unsigned)time(NULL)); seeded = 1; }
    return ((int64_t)rand() << 32) | rand();
}

static inline int64_t __builtin_random_seed(int64_t s) { srand((unsigned)s); return 0; }

static inline int64_t __builtin_random_seed_time(void) { srand((unsigned)time(NULL)); return 0; }

static inline int64_t __builtin_random_string(int64_t len) {
    static char sbuf[257];
    if (len > 256) len = 256;
    for (int64_t i = 0; i < len; i++) sbuf[i] = 33 + rand() % 94;
    sbuf[len] = 0; return (int64_t)(intptr_t)sbuf;
}

static inline int64_t __builtin_random_uuid(void) {
    static char ubuf[37];
    sprintf(ubuf, "%04x%04x-%04x-%04x-%04x-%04x%04x%04x",
        rand()&0xffff, rand()&0xffff, rand()&0xffff, (rand()&0x0fff)|0x4000, (rand()&0x3fff)|0x8000,
        rand()&0xffff, rand()&0xffff, rand()&0xffff);
    return (int64_t)(intptr_t)ubuf;
}

// =====================================================================
// NC File Operations (extended)
// =====================================================================

static inline int64_t __builtin_file_append(int64_t path_ptr, int64_t str_ptr) {
    FILE* f = fopen((const char*)(intptr_t)path_ptr, "a");
    if (!f) return -1;
    const char* s = (const char*)(intptr_t)str_ptr;
    int64_t n = s ? (int64_t)fwrite(s, 1, strlen(s), f) : 0;
    fclose(f); return n;
}

static inline int64_t __builtin_file_copy(int64_t src, int64_t dst) {
    FILE* fi = fopen((const char*)(intptr_t)src, "rb"); if (!fi) return 0;
    FILE* fo = fopen((const char*)(intptr_t)dst, "wb"); if (!fo) { fclose(fi); return 0; }
    char buf[8192]; size_t n; int64_t total = 0;
    while ((n = fread(buf, 1, sizeof(buf), fi)) > 0) { fwrite(buf, 1, n, fo); total += n; }
    fclose(fi); fclose(fo); return total;
}

#ifdef _WIN32
static inline int64_t __builtin_file_create_directory(int64_t p) { return _mkdir((const char*)(intptr_t)p) == 0 ? 1 : 0; }
#else
static inline int64_t __builtin_file_create_directory(int64_t p) { return mkdir((const char*)(intptr_t)p, 0755) == 0 ? 1 : 0; }
#endif

#ifndef NC_MAX_FILES
#define NC_MAX_FILES 64
static FILE* __nc_files[NC_MAX_FILES];
static int __nc_file_count = 0;

#ifndef __NC_FILE_READLINE_DEFINED
#define __NC_FILE_READLINE_DEFINED
static inline int64_t __nc_file_readline(int64_t handle) {
    static char line_buf[4096];
    if (handle < 0 || handle >= NC_MAX_FILES) return 0;
    FILE* f = __nc_files[handle];
    if (!f) return 0;
    if (!fgets(line_buf, sizeof(line_buf), f)) return 0;
    return (int64_t)(intptr_t)line_buf;
}
#endif
#endif

static inline int64_t __builtin_file_create_temp(void) {
    char tmpl[] = "/tmp/nc_XXXXXX"; int fd = mkstemp(tmpl);
    if (fd < 0) return 0; close(fd);
    // open it in our file table
    if (__nc_file_count >= NC_MAX_FILES) return 0;
    FILE* f = fopen(tmpl, "r+"); if (!f) return 0;
    int idx = __nc_file_count++; __nc_files[idx] = f;
    return idx;
}

static inline int64_t __builtin_file_delete(int64_t p) { return remove((const char*)(intptr_t)p) == 0 ? 1 : 0; }

static inline int64_t __builtin_file_delete_directory(int64_t p) { return rmdir((const char*)(intptr_t)p) == 0 ? 1 : 0; }

static inline int64_t __builtin_file_eof(int64_t h) { if (h<0||h>=NC_MAX_FILES) return 1; return feof(__nc_files[h]) ? 1 : 0; }

static inline int64_t __builtin_file_flush(int64_t h) { if (h<0||h>=NC_MAX_FILES) return 0; fflush(__nc_files[h]); return 0; }

static inline int64_t __builtin_file_get_absolute_path(int64_t p) { static char buf[4096]; return realpath((const char*)(intptr_t)p, buf) ? (int64_t)(intptr_t)buf : 0; }

static inline int64_t __builtin_file_get_extension(int64_t p) {
    static char extbuf[64]; const char* s = strrchr((const char*)(intptr_t)p, '.');
    if (s) { strncpy(extbuf, s, 63); extbuf[63]=0; return (int64_t)(intptr_t)extbuf; }
    return 0;
}

static inline int64_t __builtin_file_get_filename(int64_t p) {
    const char* s = strrchr((const char*)(intptr_t)p, '/');
    return s ? (int64_t)(intptr_t)(s+1) : p;
}

static inline int64_t __builtin_file_get_temp_directory(void) { const char* t = getenv("TMPDIR"); return t ? (int64_t)(intptr_t)t : (int64_t)(intptr_t)"/tmp"; }

static inline int64_t __builtin_file_is_file(int64_t p) {
    struct stat st; return (stat((const char*)(intptr_t)p, &st) == 0 && S_ISREG(st.st_mode)) ? 1 : 0;
}

static inline int64_t __builtin_file_is_readable(int64_t p) { return access((const char*)(intptr_t)p, R_OK) == 0 ? 1 : 0; }

static inline int64_t __builtin_file_is_writable(int64_t p) { return access((const char*)(intptr_t)p, W_OK) == 0 ? 1 : 0; }

static inline int64_t __builtin_file_list_directory(int64_t p) {
    static char listing[16384]; listing[0] = 0;
    DIR* d = opendir((const char*)(intptr_t)p); if (!d) return 0;
    struct dirent* e;
    while ((e = readdir(d))) {
        strncat(listing, e->d_name, sizeof(listing) - strlen(listing) - 1);
        strncat(listing, "\n", sizeof(listing) - strlen(listing) - 1);
    }
    closedir(d); return (int64_t)(intptr_t)listing;
}

static inline int64_t __builtin_file_move(int64_t src, int64_t dst) { return rename((const char*)(intptr_t)src, (const char*)(intptr_t)dst) == 0 ? 1 : 0; }

static inline int64_t __builtin_file_read_bytes(int64_t h, int64_t max) {
    static char rb[65536];
    if (h < 0 || h >= NC_MAX_FILES) return 0;
    FILE* f = __nc_files[h]; if (!f) return 0;
    size_t n = fread(rb, 1, (size_t)(max < 65535 ? max : 65535), f);
    rb[n] = 0; return (int64_t)(intptr_t)rb;
}

static inline int64_t __builtin_file_read_line(int64_t h) { return __nc_file_readline(h); }

static inline int64_t __builtin_file_read_lines(int64_t h) {
    // Returns concatenated lines (static buffer)
    static char all_buf[65536]; all_buf[0] = 0;
    if (h < 0 || h >= NC_MAX_FILES) return 0;
    FILE* f = __nc_files[h]; if (!f) return 0;
    char line[4096];
    while (fgets(line, sizeof(line), f)) {
        strncat(all_buf, line, sizeof(all_buf) - strlen(all_buf) - 1);
    }
    return (int64_t)(intptr_t)all_buf;
}

static inline int64_t __builtin_file_seek(int64_t h, int64_t off, int64_t w) { if (h<0||h>=NC_MAX_FILES) return -1; return fseek(__nc_files[h], (intptr_t)off, (int)w); }

static inline int64_t __builtin_file_tell(int64_t h) { if (h<0||h>=NC_MAX_FILES) return -1; return (int64_t)ftell(__nc_files[h]); }

static inline int64_t __builtin_file_truncate(int64_t h, int64_t sz) { if (h<0||h>=NC_MAX_FILES) return -1; fflush(__nc_files[h]); return 0; }

// =====================================================================
// NC Path Operations (POSIX-based)
// =====================================================================

static inline int64_t __builtin_path_absolute(int64_t p) { static char buf[4096]; return realpath((const char*)(intptr_t)p, buf) ? (int64_t)(intptr_t)buf : 0; }

static inline int64_t __builtin_path_basename(int64_t p) {
    const char* s = strrchr((const char*)(intptr_t)p, '/');
    return s ? (int64_t)(intptr_t)(s+1) : p;
}

static inline int64_t __builtin_path_canonical(int64_t p) { static char buf[4096]; return realpath((const char*)(intptr_t)p, buf) ? (int64_t)(intptr_t)buf : 0; }

static inline int64_t __builtin_path_copy(int64_t src, int64_t dst) {
    FILE* fi = fopen((const char*)(intptr_t)src, "rb"); if (!fi) return 0;
    FILE* fo = fopen((const char*)(intptr_t)dst, "wb"); if (!fo) { fclose(fi); return 0; }
    char b[8192]; size_t n; int64_t t=0;
    while ((n=fread(b,1,sizeof(b),fi))>0) { fwrite(b,1,n,fo); t+=n; }
    fclose(fi); fclose(fo); return t;
}

#ifdef _WIN32
static inline int64_t __builtin_path_create_dir(int64_t p) { return _mkdir((const char*)(intptr_t)p)==0?1:0; }
#else
static inline int64_t __builtin_path_create_dir(int64_t p) { return mkdir((const char*)(intptr_t)p, 0755)==0?1:0; }
#endif

static inline int64_t __builtin_path_delete(int64_t p) { return remove((const char*)(intptr_t)p) == 0 ? 1 : 0; }

static inline int64_t __builtin_path_delete_recursive(int64_t p) {
    // Simplified: try rmdir first, then remove
    return (rmdir((const char*)(intptr_t)p)==0 || remove((const char*)(intptr_t)p)==0) ? 1 : 0;
}

static inline int64_t __builtin_path_dirname(int64_t p) {
    static char buf[4096]; strncpy(buf, (const char*)(intptr_t)p, 4095); buf[4095]=0;
    char* slash = strrchr(buf, '/'); if (slash) { *slash = 0; return (int64_t)(intptr_t)buf; }
    buf[0]='.'; buf[1]=0; return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_path_ends_with(int64_t p, int64_t suffix) { const char* s=(const char*)(intptr_t)p; const char* sf=(const char*)(intptr_t)suffix; size_t ls=strlen(s), lsf=strlen(sf); return ls>=lsf && strcmp(s+ls-lsf, sf)==0?1:0; }

static inline int64_t __builtin_path_exists(int64_t p) { return access((const char*)(intptr_t)p, F_OK) == 0 ? 1 : 0; }

static inline int64_t __builtin_path_extension(int64_t p) {
    static char extbuf[64]; const char* s = strrchr((const char*)(intptr_t)p, '.');
    if (s) { strncpy(extbuf, s, 63); extbuf[63]=0; return (int64_t)(intptr_t)extbuf; }
    return 0;
}

static inline int64_t __builtin_path_find_by_extension(int64_t dir, int64_t ext) {
    static char results[16384]; results[0]=0;
    DIR* d = opendir((const char*)(intptr_t)dir); if (!d) return 0;
    struct dirent* e;
    while ((e=readdir(d))) {
        if (strstr(e->d_name, (const char*)(intptr_t)ext)) {
            strncat(results, e->d_name, sizeof(results)-strlen(results)-1);
            strncat(results, "\n", sizeof(results)-strlen(results)-1);
        }
    }
    closedir(d); return (int64_t)(intptr_t)results;
}

static inline int64_t __builtin_path_find_files(int64_t dir, int64_t pattern) {
    static char results[16384]; results[0]=0;
    DIR* d = opendir((const char*)(intptr_t)dir); if (!d) return 0;
    struct dirent* e;
    while ((e=readdir(d))) {
        if (fnmatch((const char*)(intptr_t)pattern, e->d_name, 0)==0) {
            strncat(results, e->d_name, sizeof(results)-strlen(results)-1);
            strncat(results, "\n", sizeof(results)-strlen(results)-1);
        }
    }
    closedir(d); return (int64_t)(intptr_t)results;
}

static inline int64_t __builtin_path_home(void) { const char* h = getenv("HOME"); return h ? (int64_t)(intptr_t)h : 0; }

static inline int64_t __builtin_path_is_absolute(int64_t p) { const char* s = (const char*)(intptr_t)p; return (s && s[0] == '/') ? 1 : 0; }

static inline int64_t __builtin_path_is_dir(int64_t p) { struct stat st; return (stat((const char*)(intptr_t)p, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0; }

static inline int64_t __builtin_path_is_file(int64_t p) { struct stat st; return (stat((const char*)(intptr_t)p, &st) == 0 && S_ISREG(st.st_mode)) ? 1 : 0; }

static inline int64_t __builtin_path_is_parent_of(int64_t parent, int64_t child) { const char* p=(const char*)(intptr_t)parent; const char* c=(const char*)(intptr_t)child; size_t lp=strlen(p); return strncmp(c, p, lp)==0?1:0; }

static inline int64_t __builtin_path_is_symlink(int64_t p) { struct stat st; return lstat((const char*)(intptr_t)p, &st) == 0 && S_ISLNK(st.st_mode) ? 1 : 0; }

static inline int64_t __builtin_path_is_valid(int64_t p) { return p ? 1 : 0; }

static inline int64_t __builtin_path_join(int64_t a, int64_t b) {
    static char jbuf[8192];
    snprintf(jbuf, sizeof(jbuf), "%s/%s", (const char*)(intptr_t)a, (const char*)(intptr_t)b);
    return (int64_t)(intptr_t)jbuf;
}

static inline int64_t __builtin_path_list(int64_t p) {
    static char listing[16384]; listing[0]=0;
    DIR* d = opendir((const char*)(intptr_t)p); if (!d) return 0;
    struct dirent* e;
    while ((e=readdir(d))) { strncat(listing, e->d_name, sizeof(listing)-strlen(listing)-1); strncat(listing, "\n", sizeof(listing)-strlen(listing)-1); }
    closedir(d); return (int64_t)(intptr_t)listing;
}

static inline int64_t __builtin_path_list_separator(void) { static char s[2] = ":"; return (int64_t)(intptr_t)s; }

static inline int64_t __builtin_path_matches_pattern(int64_t s, int64_t pat) {
    return fnmatch((const char*)(intptr_t)pat, (const char*)(intptr_t)s, 0)==0?1:0;
}

static inline int64_t __builtin_path_move(int64_t s, int64_t d) { return rename((const char*)(intptr_t)s, (const char*)(intptr_t)d)==0?1:0; }

static inline int64_t __builtin_path_normalize(int64_t p) { static char b[4096]; return realpath((const char*)(intptr_t)p, b) ? (int64_t)(intptr_t)b : p; }

static inline int64_t __builtin_path_read(int64_t p) {
    FILE* f = fopen((const char*)(intptr_t)p, "r"); if (!f) return 0;
    static char buf[65536]; size_t n = fread(buf, 1, sizeof(buf)-1, f); buf[n]=0;
    fclose(f); return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_path_relative(int64_t from, int64_t to) {
    // Simplified: just return 'to'
    return to;
}

static inline int64_t __builtin_path_separator(void) { static char s[2] = "/"; return (int64_t)(intptr_t)s; }

static inline int64_t __builtin_path_size(int64_t p) { struct stat st; return stat((const char*)(intptr_t)p, &st)==0 ? (int64_t)st.st_size : -1; }

static inline int64_t __builtin_path_split_all(int64_t p) {
    // Return the path as-is for now
    return p;
}

static inline int64_t __builtin_path_split_count(int64_t p) {
    const char* s = (const char*)(intptr_t)p; int64_t c = 1;
    while (*s) { if (*s == '/') c++; s++; }
    return c;
}

static inline int64_t __builtin_path_starts_with(int64_t p, int64_t prefix) { const char* s=(const char*)(intptr_t)p; const char* pr=(const char*)(intptr_t)prefix; return strncmp(s, pr, strlen(pr))==0?1:0; }

static inline int64_t __builtin_path_temp_dir(void) { const char* t = getenv("TMPDIR"); return t ? (int64_t)(intptr_t)t : (int64_t)(intptr_t)"/tmp"; }

static inline int64_t __builtin_path_write(int64_t p, int64_t s) {
    FILE* f = fopen((const char*)(intptr_t)p, "w"); if (!f) return -1;
    const char* str = (const char*)(intptr_t)s;
    int64_t n = str ? (int64_t)fwrite(str, 1, strlen(str), f) : 0;
    fclose(f); return n;
}

// =====================================================================
// NC DateTime Extended (C time.h-based)
// =====================================================================

static inline int64_t __builtin_crypto_constant_time_compare(int64_t a, int64_t b) { return strcmp((const char*)(intptr_t)a, (const char*)(intptr_t)b)==0?1:0; }

#ifdef _WIN32
static inline int64_t __builtin_tcp_set_timeout(int64_t fd, int64_t ms) { (void)fd; (void)ms; return 0; }
#else
static inline int64_t __builtin_tcp_set_timeout(int64_t fd, int64_t ms) { struct timeval tv={.tv_sec=ms/1000, .tv_usec=(ms%1000)*1000}; return setsockopt((int)fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv))==0?1:0; }
#endif

static inline int64_t __builtin_time_day_of_week(int64_t ts) { time_t t=(time_t)ts; struct tm* tm=localtime(&t); return tm?tm->tm_wday:0; }

static inline int64_t __builtin_time_day_of_year(int64_t ts) { time_t t=(time_t)ts; struct tm* tm=localtime(&t); return tm?tm->tm_yday+1:0; }

static inline int64_t __builtin_time_end_of_day(int64_t ts) {
    time_t t=(time_t)ts; struct tm* tm=localtime(&t);
    if (!tm) return ts; tm->tm_hour=23; tm->tm_min=59; tm->tm_sec=59;
    return (int64_t)mktime(tm);
}

static inline int64_t __builtin_time_format_date(int64_t ts) {
    static char buf[32]; time_t t=(time_t)ts; struct tm* tm=localtime(&t);
    if (!tm) return 0; strftime(buf, sizeof(buf), "%Y-%m-%d", tm);
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_time_format_iso(int64_t ts) {
    static char buf[32]; time_t t=(time_t)ts; struct tm* tm=gmtime(&t);
    if (!tm) return 0; strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", tm);
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_time_format_time(int64_t ts) {
    static char buf[32]; time_t t=(time_t)ts; struct tm* tm=localtime(&t);
    if (!tm) return 0; strftime(buf, sizeof(buf), "%H:%M:%S", tm);
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_time_make_date(int64_t year, int64_t month, int64_t day) {
    struct tm tm={0}; tm.tm_year=year-1900; tm.tm_mon=month-1; tm.tm_mday=day;
    return (int64_t)mktime(&tm);
}

static inline int64_t __builtin_time_millisecond(int64_t ts) {
    struct timeval tv; tv.tv_sec = (time_t)ts; tv.tv_usec = 0;
    struct tm* tm = localtime(&tv.tv_sec);
    return tm ? 0 : 0; // millis not in struct tm, return 0
}

static inline int64_t __builtin_time_now_ms(void) { struct timeval tv; gettimeofday(&tv, NULL); return (int64_t)tv.tv_sec*1000 + tv.tv_usec/1000; }

static inline int64_t __builtin_time_parse(int64_t s) {
    struct tm tm={0}; const char* r = strptime((const char*)(intptr_t)s, "%Y-%m-%d %H:%M:%S", &tm);
    return r ? (int64_t)mktime(&tm) : 0;
}

static inline int64_t __builtin_time_parse_iso(int64_t s) {
    struct tm tm={0}; const char* r = strptime((const char*)(intptr_t)s, "%Y-%m-%dT%H:%M:%S", &tm);
    return r ? (int64_t)mktime(&tm) : 0;
}

#ifdef _WIN32
/* internal-ref-Windows (16nov): sleep() bestaat niet op Windows — Sleep() in ms. */
static inline int64_t __builtin_time_sleep(int64_t s) { Sleep((DWORD)(s * 1000)); return 0; }
#else
static inline int64_t __builtin_time_sleep(int64_t s) { sleep((unsigned)s); return 0; }
#endif

static inline int64_t __builtin_time_start_of_day(int64_t ts) {
    time_t t=(time_t)ts; struct tm* tm=localtime(&t);
    if (!tm) return ts; tm->tm_hour=0; tm->tm_min=0; tm->tm_sec=0;
    return (int64_t)mktime(tm);
}

static inline int64_t __builtin_time_utc_now(void) { return (int64_t)time(NULL); }

static inline int64_t __builtin_time_week_of_year(int64_t ts) { time_t t=(time_t)ts; struct tm* tm=localtime(&t); return tm?(tm->tm_yday/7)+1:0; }

static inline int64_t __builtin_timer_create(int64_t sig) { (void)sig; return 0; }  /* stub (zoals voorheen); NOO-3455: sig-param van signal.nc */

static inline int64_t __builtin_timer_delete(int64_t t) { return 0; }

static inline int64_t __builtin_timer_gettime(int64_t t) { return 0; }

static inline int64_t __builtin_timer_settime(int64_t t, int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_timezone(void) { return (int64_t)timezone; }

// =====================================================================
// NC URL & Encoding Runtime
// =====================================================================

static inline int64_t __builtin_base64_decode(int64_t s) {
    static char decbuf[24576]; const char* in=(const char*)(intptr_t)s;
    size_t len=strlen(in), o=0; int32_t v=0; int bits=0;
    for (size_t i=0; i<len; i++) {
        char c=in[i]; if (c=='=') break; if (isspace((unsigned char)c)) continue;
        int val; if (c>='A'&&c<='Z') val=c-'A'; else if (c>='a'&&c<='z') val=c-'a'+26;
        else if (c>='0'&&c<='9') val=c-'0'+52; else if (c=='+') val=62; else if (c=='/') val=63; else continue;
        v=(v<<6)|val; bits+=6;
        if (bits>=8) { bits-=8; decbuf[o++]=(v>>bits)&0xFF; }
    }
    decbuf[o]=0; return (int64_t)(intptr_t)decbuf;
}

static inline int64_t __builtin_base64_encode(int64_t s) {
    static char encbuf[32768]; const char* in=(const char*)(intptr_t)s;
    static const char tbl[]="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t len=strlen(in); size_t o=0;
    for (size_t i=0; i<len; i+=3) {
        int32_t v=((int32_t)(unsigned char)in[i])<<16;
        if (i+1<len) v|=((int32_t)(unsigned char)in[i+1])<<8;
        if (i+2<len) v|=(int32_t)(unsigned char)in[i+2];
        encbuf[o++]=tbl[(v>>18)&63]; encbuf[o++]=tbl[(v>>12)&63];
        encbuf[o++]=(i+1<len)?tbl[(v>>6)&63]:'=';
        encbuf[o++]=(i+2<len)?tbl[v&63]:'=';
    }
    encbuf[o]=0; return (int64_t)(intptr_t)encbuf;
}

static inline int64_t __builtin_hex_to_bytes(int64_t s) {
    static char hexbuf[4096]; const char* in=(const char*)(intptr_t)s;
    size_t len=strlen(in); size_t o=0;
    for (size_t i=0; i+1<len; i+=2) {
        unsigned int b; sscanf(in+i, "%02X", &b); hexbuf[o++]=(char)b;
    }
    hexbuf[o]=0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_hex_to_int(int64_t s) {
    return (int64_t)strtoll((const char*)(intptr_t)s, NULL, 16);
}

static inline int64_t __builtin_url_decode(int64_t s) {
    static char decbuf[8192]; const char* in=(const char*)(intptr_t)s;
    if (!in) return 0; char* o=decbuf;
    for (const char* p=in; *p; p++) {
        if (*p=='+') *o++=' ';
        else if (*p=='%' && p[1] && p[2]) { unsigned int v; sscanf(p+1, "%02X", &v); *o++=(char)v; p+=2; }
        else *o++=*p;
    }
    *o=0; return (int64_t)(intptr_t)decbuf;
}

static inline int64_t __builtin_url_encode(int64_t s) {
    static char encbuf[8192]; const char* in=(const char*)(intptr_t)s;
    if (!in) return 0; char* o=encbuf;
    for (const char* p=in; *p; p++) {
        if (isalnum((unsigned char)*p) || *p=='-'||*p=='_'||*p=='.'||*p=='~') *o++=*p;
        else if (*p==' ') *o++='+';
        else o+=sprintf(o, "%%%02X", (unsigned char)*p);
    }
    *o=0; return (int64_t)(intptr_t)encbuf;
}

static inline int64_t __builtin_url_get_host(int64_t u) {
    static char hbuf[256]; const char* s=(const char*)(intptr_t)u;
    if (!s) return 0; const char* p=strstr(s, "://"); p=p?p+3:s;
    const char* e=strpbrk(p, ":/?#"); size_t n=e?(size_t)(e-p):strlen(p);
    strncpy(hbuf, p, n<255?n:255); hbuf[n<255?n:255]=0; return (int64_t)(intptr_t)hbuf;
}

static inline int64_t __builtin_url_get_path(int64_t u) {
    static char pbuf[4096]; const char* s=(const char*)(intptr_t)u;
    if (!s) return 0; const char* p=strstr(s, "://"); p=p?strchr(p+3, '/'):strchr(s, '/');
    if (p) { strncpy(pbuf, p, 4095); pbuf[4095]=0; return (int64_t)(intptr_t)pbuf; }
    return 0;
}

static inline int64_t __builtin_url_get_port(int64_t u) {
    const char* s=(const char*)(intptr_t)u; if (!s) return 0;
    const char* p=strstr(s, "://"); p=p?p+3:s;
    const char* c=strchr(p, ':'); if (c) { long port=strtol(c+1, NULL, 10); return port; }
    return strstr(s, "https://") ? 443 : 80;
}

static inline int64_t __builtin_url_get_protocol(int64_t u) {
    static char protbuf[16]; const char* s=(const char*)(intptr_t)u;
    if (!s) return 0; const char* e=strstr(s, "://"); if (!e) return 0;
    size_t n=e-s; strncpy(protbuf, s, n<15?n:15); protbuf[n<15?n:15]=0;
    return (int64_t)(intptr_t)protbuf;
}

static inline int64_t __builtin_url_get_query(int64_t u) {
    const char* s=(const char*)(intptr_t)u; if (!s) return 0;
    const char* q=strchr(s, '?'); return q ? (int64_t)(intptr_t)(q+1) : 0;
}

// =====================================================================
// NC Threading Runtime (pthread-based)
// =====================================================================

#ifdef _WIN32
static inline int64_t __builtin_mutex_create(void) { return 1; }  /* internal-ref stub */
#else
static inline int64_t __builtin_mutex_create(void) {
    pthread_mutex_t* m = malloc(sizeof(pthread_mutex_t));
    if (m) pthread_mutex_init(m, NULL);
    return (int64_t)(intptr_t)m;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_mutex_destroy(int64_t m) { free((void*)(intptr_t)m); return 0; }
#else
static inline int64_t __builtin_mutex_destroy(int64_t m) { pthread_mutex_destroy((pthread_mutex_t*)(intptr_t)m); free((void*)(intptr_t)m); return 0; }
#endif

#ifdef _WIN32
static inline int64_t __builtin_mutex_lock(int64_t m) { (void)m; return 0; }
#else
static inline int64_t __builtin_mutex_lock(int64_t m) { return pthread_mutex_lock((pthread_mutex_t*)(intptr_t)m)==0?1:0; }
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_mutex_unlock(int64_t m) { (void)m; return 0; }
#else
static inline int64_t __builtin_mutex_unlock(int64_t m) { return pthread_mutex_unlock((pthread_mutex_t*)(intptr_t)m)==0?1:0; }
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_thread_id(void) { return (int64_t)GetCurrentThreadId(); }
#else
static inline int64_t __builtin_thread_id(void) {
    return (int64_t)(intptr_t)pthread_self();
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_thread_join(int64_t t) { (void)t; return 0; }
#else
static inline int64_t __builtin_thread_join(int64_t t) {
    void* ret; int r = pthread_join((pthread_t)(intptr_t)t, &ret);
    return r == 0 ? (int64_t)(intptr_t)ret : 0;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_thread_spawn(int64_t f, int64_t a) { (void)f; (void)a; return 0; }
#else
static inline int64_t __builtin_thread_spawn(int64_t fn, int64_t arg) {
    pthread_t t; int r = pthread_create(&t, NULL, (void*(*)(void*))(intptr_t)fn, (void*)(intptr_t)arg);
    return r == 0 ? (int64_t)(intptr_t)t : 0;
}
#endif  /* !_WIN32 */

// =====================================================================
// NC Signal Runtime
// =====================================================================

#ifndef _WIN32
static inline int64_t __builtin_signal_alarm(int64_t sec) { return (int64_t)alarm((unsigned)sec); }

static inline int64_t __builtin_signal_block(int64_t sig) { sigset_t set; sigemptyset(&set); sigaddset(&set, (int)sig); return pthread_sigmask(SIG_BLOCK, &set, NULL)==0?1:0; }

static inline int64_t __builtin_signal_blocked(int64_t sig) { sigset_t set; pthread_sigmask(SIG_BLOCK, NULL, &set); return sigismember(&set, (int)sig); }

static inline int64_t __builtin_signal_info(void) { return 0; }

static inline int64_t __builtin_signal_kill(int64_t pid, int64_t sig) { return kill((pid_t)pid, (int)sig)==0?1:0; }

static inline int64_t __builtin_signal_killpg(int64_t pgid, int64_t sig) { return killpg((pid_t)pgid, (int)sig)==0?1:0; }

static inline int64_t __builtin_signal_pause(void) { pause(); return 0; }

static inline int64_t __builtin_signal_pending(int64_t sig) { sigset_t set; sigemptyset(&set); sigpending(&set); return sigismember(&set, (int)sig) == 1 ? 1 : 0; }  /* NOO-3455: sig-param (signal.nc pending(sig)) */

static inline int64_t __builtin_signal_pending_all(void) { sigset_t set; sigemptyset(&set); if (sigpending(&set) != 0) return 0; return sigemptyset(&set) ? 0 : 1; }

static inline int64_t __builtin_signal_queue(int64_t pid, int64_t sig, int64_t val) { return 0; /* sigqueue stub */ }

static inline int64_t __builtin_signal_raise(int64_t sig) { return raise((int)sig)==0?1:0; }

static inline int64_t __builtin_signal_register(int64_t sig, int64_t handler) { return (int64_t)(intptr_t)signal((int)sig, (void(*)(int))(intptr_t)handler); }

static inline int64_t __builtin_signal_reset(int64_t sig) { signal((int)sig, SIG_DFL); return 1; }

static inline int64_t __builtin_signal_unblock(int64_t sig) { sigset_t set; sigemptyset(&set); sigaddset(&set, (int)sig); return pthread_sigmask(SIG_UNBLOCK, &set, NULL)==0?1:0; }

static inline int64_t __builtin_signal_wait(int64_t sig) { int s; sigset_t set; sigemptyset(&set); sigaddset(&set, (int)sig); sigwait(&set, &s); return (int64_t)s; }

static inline int64_t __builtin_signal_waitset(int64_t set_ptr) { int s; sigset_t* set=(sigset_t*)(intptr_t)set_ptr; sigwait(set, &s); return (int64_t)s; }

/* NOO-3455 (5dec): signal.nc register_ex/ignore riepen builtins die alléén in de _WIN32-stubsectie bestonden
 * ('use of unknown builtin' op macOS/Linux). Semantiek: register_ex = register (sa_flags zonder SA_SIGINFO:
 * de NC-handler is een gewone int64-functie, geen siginfo-handler); ignore = SIG_IGN. */
static inline int64_t __builtin_signal_register_ex(int64_t sig, int64_t handler) { return (int64_t)(intptr_t)signal((int)sig, (void(*)(int))(intptr_t)handler); }

static inline int64_t __builtin_signal_ignore(int64_t sig) { signal((int)sig, SIG_IGN); return 1; }

static void nc_sig_default_shutdown(int sig) { (void)sig; _exit(0); }
/* NOO-3455: signal.nc setup_shutdown_handlers() - default: SIGINT/SIGTERM -> _exit(0). */
static inline int64_t __builtin_signal_default_shutdown(void) { signal(SIGINT, nc_sig_default_shutdown); signal(SIGTERM, nc_sig_default_shutdown); return 0; }
static void nc_sig_default_crash(int sig) { (void)sig; abort(); }
/* NOO-3455: signal.nc setup_crash_handlers() - default: SIGSEGV/SIGBUS/SIGILL/SIGFPE/SIGABRT -> abort(). */
static inline int64_t __builtin_signal_default_crash(void) {
    signal(SIGSEGV, nc_sig_default_crash); signal(SIGILL, nc_sig_default_crash); signal(SIGFPE, nc_sig_default_crash);
#ifdef SIGBUS
    signal(SIGBUS, nc_sig_default_crash);
#endif
    signal(SIGABRT, nc_sig_default_crash); return 0;
}
#endif  /* !_WIN32 — signal-sectie */

#ifdef _WIN32
/* internal-ref: signal-stubs */
static inline int64_t __builtin_signal_alarm(int64_t sec) { (void)sec; return 0; }
static inline int64_t __builtin_signal_block(int64_t sig) { (void)sig; return 0; }
static inline int64_t __builtin_signal_blocked(int64_t sig) { (void)sig; return 0; }
static inline int64_t __builtin_signal_ignore(int64_t sig) { (void)sig; return 0; }
static inline int64_t __builtin_signal_restore(int64_t sig) { (void)sig; return 0; }
static inline int64_t __builtin_signal_unblock(int64_t sig) { (void)sig; return 0; }
static inline int64_t __builtin_signal_wait(int64_t sig) { (void)sig; return -1; }
static inline int64_t __builtin_signal_waitset(int64_t set_ptr) { (void)set_ptr; return -1; }
#endif

// =====================================================================
// NC Pipe/Subprocess Runtime
// =====================================================================

static inline int64_t __builtin_pipe_close(int64_t p) { return pclose((FILE*)(intptr_t)p)==0?1:0; }

static inline int64_t __builtin_pipe_create(int64_t cmd) {
    return (int64_t)(intptr_t)popen((const char*)(intptr_t)cmd, "r");
}

static inline int64_t __builtin_pipe_read(int64_t p, int64_t size) {  /* NOO-3455: size-param van subprocess.nc pipe_read */
    static char buf[4096]; FILE* f=(FILE*)(intptr_t)p;
    int cap = (size > 0 && size < 4096) ? (int)size : (int)sizeof(buf);
    if (!f || cap < 2 || !fgets(buf, cap, f)) return 0;
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_pipe_read_all(int64_t p) {
    static char buf[65536]; buf[0]=0; FILE* f=(FILE*)(intptr_t)p;
    if (!f) return 0; char line[4096];
    while (fgets(line, sizeof(line), f)) { strncat(buf, line, sizeof(buf)-strlen(buf)-1); }
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_pipe_readline(int64_t p) {
    static char buf[4096]; FILE* f=(FILE*)(intptr_t)p;
    if (!f || !fgets(buf, sizeof(buf), f)) return 0;
    buf[strcspn(buf, "\n")]=0; return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_pipe_write(int64_t p, int64_t s) { FILE* f=(FILE*)(intptr_t)p; return f?fputs((const char*)(intptr_t)s, f):0; }

/* NOO-3455: pid-register voor __builtin_subprocess_popen (fdopen-stromen zijn geen
 * popen-stromen: pclose() geeft er -1 op). poll/kill/terminate zoeken hier de pid bij
 * de handle; niet gevonden -> oude pclose/F_GETOWN-pad (echte popen-handle). */
struct nc_sp_ent { FILE* f; pid_t pid; };
static struct nc_sp_ent nc_sp_reg[64];
static pid_t nc_sp_pid_of(FILE* f) { if (!f) return -1; for (int i = 0; i < 64; i++) if (nc_sp_reg[i].f == f && nc_sp_reg[i].pid > 0) return nc_sp_reg[i].pid; return -1; }
static void nc_sp_forget(FILE* f) { for (int i = 0; i < 64; i++) if (nc_sp_reg[i].f == f) { nc_sp_reg[i].pid = -1; } }
#ifdef _WIN32
static int64_t nc_sp_end(FILE* f, int sig) { (void)sig; if (!f) return 0; int rc = pclose(f)==0 ? 1 : 0; nc_sp_forget(f); return rc; }
static inline int64_t __builtin_subprocess_kill(int64_t p) { FILE* f=(FILE*)(intptr_t)p; if (!f) return 0; return nc_sp_end(f, 0); }
#else
static int64_t nc_sp_end(FILE* f, int sig) {
    pid_t pid = nc_sp_pid_of(f); if (pid <= 0) return pclose(f)==0 ? 1 : 0;
    kill(pid, sig); int st = 0; while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    fclose(f); nc_sp_forget(f); return 1;
}
static inline int64_t __builtin_subprocess_kill(int64_t p) { FILE* f=(FILE*)(intptr_t)p; if (!f) return 0; return nc_sp_end(f, SIGKILL); }
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_subprocess_poll(int64_t p) { (void)p; return -1; }
#else
static inline int64_t __builtin_subprocess_poll(int64_t p) {
    // Returns -1 if still running, exit code otherwise
    FILE* f = (FILE*)(intptr_t)p; if (!f) return -1;
    pid_t pid = nc_sp_pid_of(f);  /* NOO-3455: popen-register */
    if (pid > 0) { int st = 0; pid_t r = waitpid(pid, &st, WNOHANG); if (r == pid && WIFEXITED(st)) return WEXITSTATUS(st); if (r == 0) return -1; }
    int fd = fileno(f); if (fd < 0) return -1;
    pid = fcntl(fd, F_GETOWN); if (pid < 0) return -1;
    return kill(pid, 0)==0 ? -1 : 0;
}
#endif  /* !_WIN32 */

/* NOO-3455 (5dec): subprocess.nc popen(command, mode) roept aan met (cmd, redirect_stdin,
 * redirect_stdout, redirect_stderr) en leest een NC-[int64] (header p[0]=len, data op +2):
 * [handle, stdin_pipe, stdout_pipe, stderr_pipe]. Runtime-contract: handle = lees-FILE*
 * (poll/kill/terminate nemen die handle; zoals __builtin_subprocess_spawn), pipes = FILE*
 * voor __builtin_pipe_read / __builtin_pipe_write. Zonder stdout-redirect wordt stdout alsnog gepipt
 * (anders is er geen handle). POSIX: fork + pipe + dup2 + execl(sh -c cmd). */
#ifdef _WIN32
/* NOO-4133: fork/pipe-popen niet op Windows; subprocess.nc gebruikt spawn() (_popen) als pad. */
static inline int64_t __builtin_subprocess_popen(int64_t cmd, int64_t rstdin, int64_t rstdout, int64_t rstderr) { (void)cmd; (void)rstdin; (void)rstdout; (void)rstderr; return 0; }
#else
static inline int64_t __builtin_subprocess_popen(int64_t cmd, int64_t rstdin, int64_t rstdout, int64_t rstderr) {
    static int64_t res[6];
    const char* sc = (const char*)(intptr_t)cmd; if (!sc) return 0;
    if (!rstdout && !rstderr) rstdout = 1;
    int in[2] = {-1,-1}, out[2] = {-1,-1}, err[2] = {-1,-1};
    if ((rstdin  && pipe(in)  != 0) || (rstdout && pipe(out) != 0) || (rstderr && pipe(err) != 0)) {
        int* all[3] = {in, out, err};
        for (int k = 0; k < 3; k++) { if (all[k][0] >= 0) { close(all[k][0]); close(all[k][1]); } }
        return 0;
    }
    pid_t pid = fork();
    if (pid < 0) {
        int* all[3] = {in, out, err};
        for (int k = 0; k < 3; k++) { if (all[k][0] >= 0) { close(all[k][0]); close(all[k][1]); } }
        return 0;
    }
    if (pid == 0) {
        if (rstdin)  dup2(in[0], 0);
        if (rstdout) dup2(out[1], 1);
        if (rstderr) dup2(err[1], 2);
        int* all[3] = {in, out, err};
        for (int k = 0; k < 3; k++) { if (all[k][0] >= 0) { close(all[k][0]); close(all[k][1]); } }
        execl("/bin/sh", "sh", "-c", sc, (char*)NULL);
        _exit(127);
    }
    if (rstdin)  close(in[0]);
    if (rstdout) close(out[1]);
    if (rstderr) close(err[1]);
    FILE* fin  = rstdin  ? fdopen(in[1], "w") : NULL;
    FILE* fout = rstdout ? fdopen(out[0], "r") : NULL;
    FILE* ferr = rstderr ? fdopen(err[0], "r") : NULL;
    for (int i = 0; i < 64; i++) {
        if (nc_sp_reg[i].pid <= 0) {
            if (fout) { nc_sp_reg[i].f = fout; nc_sp_reg[i].pid = pid; }
            else if (ferr) { nc_sp_reg[i].f = ferr; nc_sp_reg[i].pid = pid; }
            break;
        }
    }
    res[0] = 4; res[1] = 4;
    res[2] = (int64_t)(intptr_t)(fout ? fout : ferr);
    res[3] = (int64_t)(intptr_t)fin;
    res[4] = (int64_t)(intptr_t)fout;
    res[5] = (int64_t)(intptr_t)ferr;
    return (int64_t)(intptr_t)res;
}
#endif  /* !_WIN32 */

static inline int64_t __builtin_subprocess_signal(int64_t p, int64_t sig) { return 0; }

/* NOO-3455 (5dec): subprocess.nc roept aan met (command, args, cwd). args is een NC-[str]-array
 * (_layout eigen aan de compiler) -> de NC-kant componeert de commando-regel; cwd wordt hier
 * toegepast via 'cd <cwd> && <cmd>' (shell-regel, geen chdir van het eigen proces). */
#ifdef _WIN32
static inline int64_t __builtin_subprocess_spawn(int64_t c, int64_t args, int64_t cwd) { (void)args; return (int64_t)(intptr_t)_popen((const char*)(intptr_t)c, "r"); }
#else
static inline int64_t __builtin_subprocess_spawn(int64_t cmd, int64_t args, int64_t cwd) {
    (void)args;
    const char* sc = (const char*)(intptr_t)cmd; const char* sw = (const char*)(intptr_t)cwd;
    if (!sc) return 0;
    if (sw && sw[0]) {
        size_t n = strlen(sc) + strlen(sw) + 16; char* line = (char*)malloc(n);
        if (!line) return 0;
        snprintf(line, n, "cd '%s' && %s", sw, sc);
        FILE* f = popen(line, "r"); free(line);
        return f ? (int64_t)(intptr_t)f : 0;
    }
    FILE* f = popen(sc, "r");
    return f ? (int64_t)(intptr_t)f : 0;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_subprocess_spawn_detached(int64_t c) { (void)c; return 0; }
#else
static inline int64_t __builtin_subprocess_spawn_detached(int64_t cmd) {
    pid_t pid = fork();
    if (pid == 0) { setsid(); execl("/bin/sh", "sh", "-c", (const char*)(intptr_t)cmd, NULL); _exit(127); }
    return (int64_t)pid;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_subprocess_terminate(int64_t p) { (void)p; return 0; }
#else
static inline int64_t __builtin_subprocess_terminate(int64_t p) { FILE* f=(FILE*)(intptr_t)p; if (!f) return 0; return nc_sp_end(f, SIGTERM); }
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_dns_resolve(int64_t h) { (void)h; return 0; }
#else
static inline int64_t __builtin_dns_resolve(int64_t hostname) {
    struct addrinfo* res;
    if (getaddrinfo((const char*)(intptr_t)hostname, NULL, NULL, &res) != 0) return 0;
    static char ipbuf[64]; struct sockaddr_in* a = (struct sockaddr_in*)res->ai_addr;
    inet_ntop(AF_INET, &a->sin_addr, ipbuf, sizeof(ipbuf));
    freeaddrinfo(res); return (int64_t)(intptr_t)ipbuf;
}
#endif  /* !_WIN32 */

#ifdef _WIN32
static inline int64_t __builtin_dns_reverse(int64_t i) { (void)i; return 0; }
#else
static inline int64_t __builtin_dns_reverse(int64_t ip) {
    struct sockaddr_in addr = {0}; addr.sin_family = AF_INET;
    inet_pton(AF_INET, (const char*)(intptr_t)ip, &addr.sin_addr);
    static char host[256]; host[0]=0;
    getnameinfo((struct sockaddr*)&addr, sizeof(addr), host, sizeof(host), NULL, 0, 0);
    return (int64_t)(intptr_t)host;
}
#endif  /* !_WIN32 */

static inline int64_t __builtin_download_file(int64_t url, int64_t dest) {
    char cmd[8192];
    snprintf(cmd, sizeof(cmd), "curl -sL -o \"%s\" \"%s\"", (const char*)(intptr_t)dest, (const char*)(intptr_t)url);
    return system(cmd)==0?1:0;
}

static inline int64_t __builtin_ping(int64_t host) {
    char cmd[1024];
    snprintf(cmd, sizeof(cmd), "ping -c 1 -W 2 \"%s\" > /dev/null 2>&1", (const char*)(intptr_t)host);
    return system(cmd)==0?1:0;
}

static inline int64_t __builtin_upload_file(int64_t url, int64_t src) {
    char cmd[8192];
    snprintf(cmd, sizeof(cmd), "curl -sL -T \"%s\" \"%s\"", (const char*)(intptr_t)src, (const char*)(intptr_t)url);
    return system(cmd)==0?1:0;
}

// =====================================================================
// NC Array Runtime
// =====================================================================

// internal-ref: migratie naar canonieke internal-ref array-layout [len, cap, data...].
// Codegen-GEP indexeert met +2, len() leest hdr[0], array_push gebruikt
// hdr[1] als cap — de oude 1-slot layout (return arr+1, p[-1]) was 16B
// verschoven t.o.v. alle consumers → OOB reads/writes (P11-segfault).
static inline int64_t __builtin_array_create(int64_t n, int64_t default_value) {
    if (n < 0) n = 0;
    int64_t cap = n < 4 ? 4 : n;
    int64_t* hdr = (int64_t*)calloc((size_t)(cap + 2), sizeof(int64_t));
    if (!hdr) return 0;
    hdr[0] = n;  // length
    hdr[1] = cap; // capacity (zelfde init als array_push)
    for (int64_t i = 0; i < n; i++) { hdr[2 + i] = default_value; }
    return (int64_t)(intptr_t)hdr; // base pointer, data op +2
}

// internal-ref: 2-arg vorm (n, fill) — stdlib callers (bcrypt/pickle/hashlib)
// roepen allemaal met fill-waarde; 1-arg vorm gaf arity-mismatch bij clang.
static inline int64_t __builtin_array_create_str(int64_t n, int64_t default_value) {
    return __builtin_array_create(n, default_value);
}

static inline int64_t __builtin_array_equals(int64_t a, int64_t b) {
    int64_t* pa = (int64_t*)(intptr_t)a;
    int64_t* pb = (int64_t*)(intptr_t)b;
    if (!pa || !pb) return 0;
    int64_t la = pa[0], lb = pb[0];
    if (la != lb) return 0;
    return memcmp(pa + 2, pb + 2, (size_t)(la * (int64_t)sizeof(int64_t))) == 0 ? 1 : 0;
}

// internal-ref: data-op+2 accessors (was p[idx] op legacy arr+1 layout)
static inline int64_t __builtin_array_get(int64_t arr, int64_t idx) {
    int64_t* p = (int64_t*)(intptr_t)arr; return p ? p[2 + idx] : 0;
}

static inline int64_t __builtin_array_get_float(int64_t arr, int64_t idx) {
    return __builtin_array_get(arr, idx);
}

static inline int64_t __builtin_array_get_str(int64_t arr, int64_t idx) {
    return __builtin_array_get(arr, idx);
}

static inline int64_t __builtin_array_length(int64_t arr) {
    if (!arr) return 0;
    int64_t* p = (int64_t*)(intptr_t)arr;
    return p[0]; // length in header slot 0 (internal-ref layout)
}

static inline int64_t __builtin_array_length_float(int64_t arr) {
    return __builtin_array_length(arr);
}

static inline int64_t __builtin_array_length_str(int64_t arr) {
    return __builtin_array_length(arr);
}

static inline int64_t __builtin_array_push(int64_t arr, int64_t val) {
    /* Delegate to runtime array_push (handles null arrays, auto-grow) */
    return array_push(arr, val);
}

static inline int64_t __builtin_array_push_float(int64_t arr, int64_t val) {
    return array_push(arr, val);
}

static inline int64_t __builtin_array_push_str(int64_t arr, int64_t val) {
    return array_push(arr, val);
}

static inline int64_t __builtin_array_push_string(int64_t arr, int64_t val) {
    return array_push(arr, val);
}

static inline int64_t __builtin_array_set(int64_t arr, int64_t idx, int64_t val) {
    int64_t* p = (int64_t*)(intptr_t)arr; if (p) p[2 + idx] = val; return val; // internal-ref: data op +2
}

static inline int64_t __builtin_array_set_str(int64_t arr, int64_t idx, int64_t val) {
    return __builtin_array_set(arr, idx, val);
}

static inline int64_t __builtin_file_read_bytes_array(int64_t h, int64_t max) {
    static int64_t arrbuf[16385]; // [0]=length, [1..]=data
    if (h < 0 || h >= NC_MAX_FILES) return (int64_t)(intptr_t)(arrbuf+1);
    FILE* f = __nc_files[h]; if (!f) { arrbuf[0]=0; return (int64_t)(intptr_t)(arrbuf+1); }
    size_t n = fread(arrbuf+1, 1, (size_t)(max < 16384 ? max : 16384), f);
    arrbuf[0] = (int64_t)n;
    return (int64_t)(intptr_t)(arrbuf+1);
}

// =====================================================================
// NC Crypto Runtime (CommonCrypto/OpenSSL-based)
// =====================================================================

static inline int64_t __builtin_crypto_adler32(int64_t data, int64_t len) {
    const unsigned char* d = (const unsigned char*)(intptr_t)data;
    if (len <= 0) len = (int64_t)strlen((const char*)(intptr_t)data);
    uint32_t a = 1, b = 0;
    for (int64_t i = 0; i < len; i++) { a = (a + d[i]) % 65521; b = (b + a) % 65521; }
    return (int64_t)((b << 16) | a);
}

static inline int64_t __builtin_crypto_base64_decode(int64_t s) {
    return __builtin_base64_decode(s);
}

static inline int64_t __builtin_crypto_base64_encode(int64_t s) {
    return __builtin_base64_encode(s);
}

static inline int64_t __builtin_crypto_hmac_sha1(int64_t key, int64_t data, int64_t len) {
    static char hexbuf[41]; unsigned char digest[20];
    const char* k = (const char*)(intptr_t)key;
    const char* d = (const char*)(intptr_t)data;
#if defined(__APPLE__)
    CCHmacContext ctx;
    CCHmacInit(&ctx, kCCHmacAlgSHA1, k, (size_t)strlen(k));
    CCHmacUpdate(&ctx, d, (size_t)(len > 0 ? len : (int64_t)strlen(d)));
    CCHmacFinal(&ctx, digest);
#else
    unsigned int md_len = 0;
    HMAC(EVP_sha1(), k, (int)strlen(k),
         (const unsigned char*)d, (size_t)(len > 0 ? len : (int64_t)strlen(d)),
         digest, &md_len);
#endif
    for (int i = 0; i < 20; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[40] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_hmac_sha256(int64_t key, int64_t data, int64_t len) {
    static char hexbuf[65]; unsigned char digest[32];
    const char* k = (const char*)(intptr_t)key;
    const char* d = (const char*)(intptr_t)data;
#if defined(__APPLE__)
    CCHmacContext ctx;
    CCHmacInit(&ctx, kCCHmacAlgSHA256, k, (size_t)strlen(k));
    CCHmacUpdate(&ctx, d, (size_t)(len > 0 ? len : (int64_t)strlen(d)));
    CCHmacFinal(&ctx, digest);
#else
    unsigned int md_len = 0;
    HMAC(EVP_sha256(), k, (int)strlen(k),
         (const unsigned char*)d, (size_t)(len > 0 ? len : (int64_t)strlen(d)),
         digest, &md_len);
#endif
    for (int i = 0; i < 32; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[64] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_hmac_sha512(int64_t key, int64_t data, int64_t len) {
    static char hexbuf[129]; unsigned char digest[64];
    const char* k = (const char*)(intptr_t)key;
    const char* d = (const char*)(intptr_t)data;
#if defined(__APPLE__)
    CCHmacContext ctx;
    CCHmacInit(&ctx, kCCHmacAlgSHA512, k, (size_t)strlen(k));
    CCHmacUpdate(&ctx, d, (size_t)(len > 0 ? len : (int64_t)strlen(d)));
    CCHmacFinal(&ctx, digest);
#else
    unsigned int md_len = 0;
    HMAC(EVP_sha512(), k, (int)strlen(k),
         (const unsigned char*)d, (size_t)(len > 0 ? len : (int64_t)strlen(d)),
         digest, &md_len);
#endif
    for (int i = 0; i < 64; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[128] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_md5(int64_t data, int64_t len) {
    static char hexbuf[33];
    // Use CC_DIGEST on macOS, OpenSSL elsewhere
    unsigned char digest[16];
    CC_MD5((const void*)(intptr_t)data, (CC_LONG)(len > 0 ? len : (int64_t)strlen((const char*)(intptr_t)data)), digest);
    for (int i = 0; i < 16; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[32] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_random_float(void) {
    uint32_t r = arc4random();
    double d = (double)r / UINT32_MAX; return *(int64_t*)&d;
}

static inline int64_t __builtin_crypto_random_hex(int64_t nbytes) {
    static char hexbuf[257];
    if (nbytes > 128) nbytes = 128;
    for (int64_t i = 0; i < nbytes; i++) {
        uint8_t b = arc4random_uniform(256);
        sprintf(hexbuf + i*2, "%02x", b);
    }
    hexbuf[nbytes*2] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_random_int(int64_t lo, int64_t hi) {
    if (hi <= lo) return lo;
    return lo + (int64_t)arc4random_uniform((uint32_t)(hi - lo + 1));
}

static inline int64_t __builtin_crypto_sha1(int64_t data, int64_t len) {
    static char hexbuf[41]; unsigned char digest[20];
    CC_SHA1((const void*)(intptr_t)data, (CC_LONG)(len > 0 ? len : (int64_t)strlen((const char*)(intptr_t)data)), digest);
    for (int i = 0; i < 20; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[40] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_sha224(int64_t data, int64_t len) {
    static char hexbuf[57]; unsigned char digest[28];
    CC_SHA224((const void*)(intptr_t)data, (CC_LONG)(len > 0 ? len : (int64_t)strlen((const char*)(intptr_t)data)), digest);
    for (int i = 0; i < 28; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[56] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_sha256(int64_t data, int64_t len) {
    static char hexbuf[65]; unsigned char digest[32];
    CC_SHA256((const void*)(intptr_t)data, (CC_LONG)(len > 0 ? len : (int64_t)strlen((const char*)(intptr_t)data)), digest);
    for (int i = 0; i < 32; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[64] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_sha384(int64_t data, int64_t len) {
    static char hexbuf[97]; unsigned char digest[48];
    CC_SHA384((const void*)(intptr_t)data, (CC_LONG)(len > 0 ? len : (int64_t)strlen((const char*)(intptr_t)data)), digest);
    for (int i = 0; i < 48; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[96] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_sha512(int64_t data, int64_t len) {
    static char hexbuf[129]; unsigned char digest[64];
    CC_SHA512((const void*)(intptr_t)data, (CC_LONG)(len > 0 ? len : (int64_t)strlen((const char*)(intptr_t)data)), digest);
    for (int i = 0; i < 64; i++) sprintf(hexbuf + i*2, "%02x", digest[i]);
    hexbuf[128] = 0; return (int64_t)(intptr_t)hexbuf;
}

static inline int64_t __builtin_crypto_uuid(void) {
    static char ubuf[37];
    uint8_t b[16]; arc4random_buf(b, 16);
    b[6] = (b[6] & 0x0f) | 0x40; // version 4
    b[8] = (b[8] & 0x3f) | 0x80; // variant
    sprintf(ubuf, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]);
    return (int64_t)(intptr_t)ubuf;
}

static inline int64_t __builtin_crypto_uuid_v7(void) {
    return __builtin_crypto_uuid(); // simplified to v4 for now
}

// NOO-2459: crypto-encrypt/decrypt/KDF - echte implementaties.
// Was: passthrough (encrypt/decrypt gaven STIL plaintext terug) en
// return-0 stubs (KDFs gaven NULL terug -> crash bij elke strcmp).
// Nu: macOS = CommonCrypto AES-GCM (CCCryptorGCMOneshot*, weak-import
// met runtime-check) + eigen PBKDF2/HKDF boven de bewezen raw-HMAC route
// (CCHmac). Fail-closed paden geven ALTIJD een geldige lege string terug
// (nooit 0/NULL) zodat NC-callers met `if (x == "")` falen ZIEN i.p.v.
// SIGILL. Password-verify stubs geven 0 (false = deny, nooit "" want
// niet-nul zou "true" betekenen).
// Open (stap 2 / NOO-2456 TREDE 0): Linux EVP-AEAD, scrypt, sha3,
// blake2, bcrypt. Tot die tijd fail-closed.
// =====================================================================
#define NC_CRYPTO_MAX_BYTES (4u * 1024u * 1024u)
#define NC_CRYPTO_PBKDF2_MAX_ITERS 5000000LL

static inline void nc_hex_encode_buf(const unsigned char* in, size_t n, char* out) {
    static const char hc[] = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) {
        out[i*2] = hc[in[i] >> 4];
        out[i*2+1] = hc[in[i] & 0xF];
    }
    out[n*2] = 0;
}

static inline int nc_hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/* Retourneert aantal gedecodeerde bytes, of 0 bij ongeldige input. */
static inline size_t nc_hex_decode_buf(const char* in, size_t inlen, unsigned char* out) {
    if (inlen == 0 || (inlen & 1)) return 0;
    for (size_t i = 0; i < inlen / 2; i++) {
        int hi = nc_hex_nibble(in[i*2]);
        int lo = nc_hex_nibble(in[i*2+1]);
        if (hi < 0 || lo < 0) return 0;
        out[i] = (unsigned char)((hi << 4) | lo);
    }
    return inlen / 2;
}

#if !defined(_WIN32)
/* Raw HMAC voor alle algoritmen die NC's hmac.nc onderscheidt:
 * alg 1=MD5, 2=SHA1, 3=SHA256, 4=SHA512. Onbekend -> SHA256. */
static inline void nc_hmac_alg_raw(int alg, const unsigned char* key, size_t keylen,
                                   const unsigned char* msg, size_t msglen,
                                   unsigned char* out, int* hlen) {
#if defined(__APPLE__)
    CCHmacAlgorithm a = kCCHmacAlgSHA256; int h = 32;
    if (alg == 1) { a = kCCHmacAlgMD5; h = 16; }
    else if (alg == 2) { a = kCCHmacAlgSHA1; h = 20; }
    else if (alg == 4) { a = kCCHmacAlgSHA512; h = 64; }
    CCHmac(a, key, keylen, msg, msglen, out);
    *hlen = h;
#else
    const void* md = EVP_sha256(); int h = 32;
    if (alg == 1) { md = EVP_md5(); h = 16; }
    else if (alg == 2) { md = EVP_sha1(); h = 20; }
    else if (alg == 4) { md = EVP_sha512(); h = 64; }
    unsigned int ml = 0;
    HMAC(md, key, (int)keylen, msg, msglen, out, &ml);
    *hlen = h;
#endif
}

/* Normaliseer een willekeurige key-string naar AES-key bytes via
 * HMAC-SHA256(key_string, "") en truncatie. Deterministisch, zodat
 * encrypt/decrypt met dezelfde string roundtripp'en. */
static inline void nc_derive_aes_key(const char* key_str, size_t klen,
                                     unsigned char* out) {
    unsigned char k32[32];
    int hl = 0;
    nc_hmac_alg_raw(3, (const unsigned char*)(key_str ? key_str : ""),
                    key_str ? strlen(key_str) : 0,
                    (const unsigned char*)"", 0, k32, &hl);
    memcpy(out, k32, klen);
    memset(k32, 0, sizeof(k32));
}
#endif /* !_WIN32 */

#if defined(__APPLE__)
/* NOO-2459: GCM-oneshot zit niet in de CommandLineTools-SDK-headers maar
 * WEL in libcommonCrypto sinds 10.13 (macOS 15.8 hier). Eigen prototypes
 * + weak_import + runtime-NULL-check = veilig op oudere runtime. */
extern int CCCryptorGCMOneshotEncrypt(int alg, const void* key, size_t keyLength,
    const void* iv, size_t ivLength, const void* aData, size_t aDataLength,
    const void* dataIn, size_t dataInLength, void* cipherOut, void* tagOut,
    size_t tagLength) __attribute__((weak_import));
extern int CCCryptorGCMOneshotDecrypt(int alg, const void* key, size_t keyLength,
    const void* iv, size_t ivLength, const void* aData, size_t aDataLength,
    const void* dataIn, size_t dataInLength, void* dataOut, const void* tagIn,
    size_t tagLength) __attribute__((weak_import));

/* Encrypt -> hex(nonce12 || ct || tag16). Retourneert malloc-ptr of
 * NOO-2459: NOOIT 0/NULL — altijd geldige ""-string (anders crasht
 * elke strcmp in NC-land, zie ticket). */
static inline int64_t nc_gcm_encrypt_hex(const unsigned char* key, size_t keylen,
                                         const unsigned char* nonce12,
                                         const char* pt, size_t ptlen) {
    if ((&CCCryptorGCMOneshotEncrypt == NULL) || (ptlen > NC_CRYPTO_MAX_BYTES)) return (int64_t)(intptr_t)"";
    size_t tot = 12 + ptlen + 16;
    unsigned char* work = (unsigned char*)malloc(tot);
    char* hex = (char*)malloc(tot * 2 + 1);
    if (!work || !hex) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    memcpy(work, nonce12, 12);
    int st = CCCryptorGCMOneshotEncrypt(0 /* kCCAlgorithmAES */, key, keylen,
                                        nonce12, 12, NULL, 0, pt, ptlen,
                                        work + 12, work + 12 + ptlen, 16);
    if (st != 0) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    nc_hex_encode_buf(work, tot, hex);
    free(work);
    return (int64_t)(intptr_t)hex;
}

/* Decrypt hex(nonce12 || ct || tag16) -> malloc'd plaintext C-string.
 * NOO-2459: idem — falen geeft "" i.p.v. NULL. */
static inline int64_t nc_gcm_decrypt_hex(const unsigned char* key, size_t keylen,
                                         const char* hex) {
    if (&CCCryptorGCMOneshotDecrypt == NULL) return (int64_t)(intptr_t)"";
    size_t inlen = strlen(hex);
    if (inlen < 56 || (inlen & 1)) return (int64_t)(intptr_t)""; /* min nonce12+tag16 = 28 bytes */
    size_t tot = inlen / 2;
    unsigned char* work = (unsigned char*)malloc(tot);
    if (!work) return (int64_t)(intptr_t)"";
    if (nc_hex_decode_buf(hex, inlen, work) != tot) { free(work); return (int64_t)(intptr_t)""; }
    size_t ctlen = tot - 28;
    if (ctlen > NC_CRYPTO_MAX_BYTES) { free(work); return (int64_t)(intptr_t)""; }
    char* pt = (char*)malloc(ctlen + 1);
    if (!pt) { free(work); return (int64_t)(intptr_t)""; }
    int st = CCCryptorGCMOneshotDecrypt(0, key, keylen, work, 12, NULL, 0,
                                        work + 12, ctlen, pt,
                                        work + 12 + ctlen, 16);
    free(work);
    if (st != 0) { free(pt); return (int64_t)(intptr_t)""; }
    pt[ctlen] = 0;
    return (int64_t)(intptr_t)pt;
}
#endif /* __APPLE__ */

#if !defined(__APPLE__) && !defined(_WIN32)
/* NOO-3872: Linux EVP AES-GCM — byte-exactzelfde formaten als de
 * CommonCrypto-paden hierboven: hex(nonce12 || ct || tag16) voor
 * encrypt/decrypt_with, hex(ct || tag16) voor de *_with_nonce-varianten
 * (nonce extern). Sleutelderivatie via nc_derive_aes_key (HMAC-SHA256,
 * platform-gelijk) — cross-OS roundtrip daarom gegarandeerd. */
static inline const EVP_CIPHER* nc_evp_gcm_cipher(size_t keylen) {
    return (keylen == 16) ? EVP_aes_128_gcm() : EVP_aes_256_gcm();
}

static inline int nc_evp_gcm_encrypt(const unsigned char* key, size_t keylen,
                                     const unsigned char* nonce12,
                                     const unsigned char* pt, size_t ptlen,
                                     unsigned char* out) {
    EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return -1;
    int ok = -1, outlen = 0;
    if (EVP_EncryptInit_ex(ctx, nc_evp_gcm_cipher(keylen), NULL, NULL, NULL) != 1) goto done;
    if (EVP_CIPHER_CTX_ctrl(ctx, 0x09 /*EVP_CTRL_GCM_SET_IVLEN*/, 12, NULL) != 1) goto done;
    if (EVP_EncryptInit_ex(ctx, NULL, NULL, key, nonce12) != 1) goto done;
    if (ptlen > 0 && EVP_EncryptUpdate(ctx, out, &outlen, pt, (int)ptlen) != 1) goto done;
    if (EVP_EncryptFinal_ex(ctx, out + outlen, &outlen) != 1) goto done;
    {
        unsigned char tag[16];
        if (EVP_CIPHER_CTX_ctrl(ctx, 0x10 /*EVP_CTRL_GCM_GET_TAG*/, 16, tag) != 1) goto done;
        memcpy(out + ptlen, tag, 16);
    }
    ok = 0;
done:
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}

static inline int nc_evp_gcm_decrypt(const unsigned char* key, size_t keylen,
                                     const unsigned char* nonce12,
                                     const unsigned char* ct, size_t ctlen,
                                     const unsigned char* tag16,
                                     unsigned char* out) {
    EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return -1;
    int ok = -1, outlen = 0;
    if (EVP_DecryptInit_ex(ctx, nc_evp_gcm_cipher(keylen), NULL, NULL, NULL) != 1) goto done;
    if (EVP_CIPHER_CTX_ctrl(ctx, 0x09 /*EVP_CTRL_GCM_SET_IVLEN*/, 12, NULL) != 1) goto done;
    if (EVP_DecryptInit_ex(ctx, NULL, NULL, key, nonce12) != 1) goto done;
    if (ctlen > 0 && EVP_DecryptUpdate(ctx, out, &outlen, ct, (int)ctlen) != 1) goto done;
    if (EVP_CIPHER_CTX_ctrl(ctx, 0x11 /*EVP_CTRL_GCM_SET_TAG*/, 16, (void*)tag16) != 1) goto done;
    if (EVP_DecryptFinal_ex(ctx, out + outlen, &outlen) != 1) goto done; /* tag-mismatch -> != 1 */
    ok = 0;
done:
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}

static inline int64_t nc_gcm_encrypt_hex(const unsigned char* key, size_t keylen,
                                         const unsigned char* nonce12,
                                         const char* pt, size_t ptlen) {
    if (ptlen > NC_CRYPTO_MAX_BYTES) return (int64_t)(intptr_t)"";
    size_t tot = 12 + ptlen + 16;
    unsigned char* work = (unsigned char*)malloc(tot);
    char* hex = (char*)malloc(tot * 2 + 1);
    if (!work || !hex) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    memcpy(work, nonce12, 12);
    if (nc_evp_gcm_encrypt(key, keylen, nonce12, (const unsigned char*)pt, ptlen,
                           work + 12) != 0) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    nc_hex_encode_buf(work, tot, hex);
    free(work);
    return (int64_t)(intptr_t)hex;
}

static inline int64_t nc_gcm_decrypt_hex(const unsigned char* key, size_t keylen,
                                         const char* hex) {
    size_t inlen = strlen(hex);
    if (inlen < 56 || (inlen & 1)) return (int64_t)(intptr_t)"";
    size_t tot = inlen / 2;
    unsigned char* work = (unsigned char*)malloc(tot);
    if (!work) return (int64_t)(intptr_t)"";
    if (nc_hex_decode_buf(hex, inlen, work) != tot) { free(work); return (int64_t)(intptr_t)""; }
    size_t ctlen = tot - 28;
    if (ctlen > NC_CRYPTO_MAX_BYTES) { free(work); return (int64_t)(intptr_t)""; }
    char* pt = (char*)malloc(ctlen + 1);
    if (!pt) { free(work); return (int64_t)(intptr_t)""; }
    if (nc_evp_gcm_decrypt(key, keylen, work, work + 12, ctlen,
                           work + 12 + ctlen, (unsigned char*)pt) != 0) {
        free(work); free(pt); return (int64_t)(intptr_t)"";
    }
    free(work);
    pt[ctlen] = 0;
    return (int64_t)(intptr_t)pt;
}

/* Externe-nonce varianten: hex(ct||tag16) <-> plaintext. */
static inline int64_t nc_gcm_encrypt_ct_tag(const unsigned char* key, size_t keylen,
                                            const unsigned char* nonce12,
                                            const char* pt, size_t ptlen) {
    unsigned char* out = (unsigned char*)malloc(ptlen + 16);
    char* hex = (char*)malloc((ptlen + 16) * 2 + 1);
    if (!out || !hex) { free(out); free(hex); return (int64_t)(intptr_t)""; }
    if (nc_evp_gcm_encrypt(key, keylen, nonce12, (const unsigned char*)pt, ptlen, out) != 0) {
        free(out); free(hex); return (int64_t)(intptr_t)"";
    }
    nc_hex_encode_buf(out, ptlen + 16, hex);
    free(out);
    return (int64_t)(intptr_t)hex;
}

static inline int64_t nc_gcm_decrypt_ct_tag(const unsigned char* key, size_t keylen,
                                            const unsigned char* nonce12,
                                            const unsigned char* cttag, size_t tot) {
    size_t ctlen = tot - 16;
    char* pt = (char*)malloc(ctlen + 1);
    if (!pt) return (int64_t)(intptr_t)"";
    if (nc_evp_gcm_decrypt(key, keylen, nonce12, cttag, ctlen, cttag + ctlen,
                           (unsigned char*)pt) != 0) { free(pt); return (int64_t)(intptr_t)""; }
    pt[ctlen] = 0;
    return (int64_t)(intptr_t)pt;
}
#endif /* !__APPLE__ && !_WIN32 */

static inline int64_t __builtin_crypto_sha3_224(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; /* NOO-2459: niet geimplementeerd, fail-closed */ }

static inline int64_t __builtin_crypto_sha3_256(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; }

static inline int64_t __builtin_crypto_sha3_384(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; }

static inline int64_t __builtin_crypto_sha3_512(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; }

static inline int64_t __builtin_crypto_hmac_md5(int64_t key, int64_t data) {
#if !defined(_WIN32)
    /* NOO-2459 vervoer-vorm: publieke API is 2-arg (key, message) — gelijk
     * aan de codegen-tabel en de .nc call-sites. Intern is de builtin 3-arg
     * (key, data, len); de len-parameter bestaat in de publieke .nc-API
     * niet, dus strlen-vorm is semantisch exact gelijk aan len<=0 intern. */
    static char hexbuf[33]; unsigned char digest[16];
    int hl = 0;
    const char* k = (const char*)(intptr_t)key;
    const char* d = (const char*)(intptr_t)data;
    if (!k || !d) return (int64_t)(intptr_t)"";
    nc_hmac_alg_raw(1, (const unsigned char*)k, strlen(k),
                    (const unsigned char*)d, strlen(d), digest, &hl);
    nc_hex_encode_buf(digest, 16, hexbuf);
    return (int64_t)(intptr_t)hexbuf;
#else
    (void)key; (void)data; return (int64_t)(intptr_t)"";
#endif
}

static inline int64_t __builtin_crypto_hmac_sha3_256(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; }

static inline int64_t __builtin_crypto_hmac_sha3_512(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; }

static inline int64_t __builtin_crypto_blake2b(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; }

static inline int64_t __builtin_crypto_blake2s(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; }

/* NOO-3873: forward-declaraties voor ChaCha/CBC-helpers (implementatie
 * staat direct na de seal/open-forward-declaraties). */
static inline int64_t nc_chacha_encrypt_hex(const unsigned char* key32,
                                            const unsigned char* nonce12,
                                            const char* pt, size_t ptlen);
static inline int64_t nc_chacha_decrypt_hex(const unsigned char* key32,
                                            const char* hex);
static inline int64_t nc_cbc_encrypt_hex(const unsigned char* key,
                                         size_t keylen,
                                         const unsigned char* iv16,
                                         const char* pt, size_t ptlen);
static inline int64_t nc_cbc_decrypt_hex(const unsigned char* key,
                                         size_t keylen, const char* hex);

/* args: (data, key, cipher). Ondersteund: 1=AES-128-GCM, 2=AES-256-GCM,
 * 3=ChaCha20-Poly1305 (NOO-3873), 4=AES-128-CBC, 5=AES-256-CBC (NOO-3873).
 * Anders -> "" (bewust fail-closed). */
static inline int64_t __builtin_crypto_encrypt_with(int64_t data, ...) {
#if defined(__APPLE__)
    va_list ap; va_start(ap, data);
    int64_t key = va_arg(ap, int64_t);
    int64_t cipher = va_arg(ap, int64_t);
    va_end(ap);
    if (cipher < 1 || cipher > 5) return (int64_t)(intptr_t)"";
    const char* k = (const char*)(intptr_t)key;
    const char* pt = (const char*)(intptr_t)data;
    if (!k || !pt) return (int64_t)(intptr_t)"";
    if (cipher == 3) {
        unsigned char kb[32]; unsigned char nonce[12];
        nc_derive_aes_key(k, 32, kb);
        arc4random_buf(nonce, 12);
        return nc_chacha_encrypt_hex(kb, nonce, pt, strlen(pt));
    }
    if (cipher >= 4) {
        size_t klen = (cipher == 4) ? 16 : 32;
        unsigned char kb[32]; unsigned char iv[16];
        nc_derive_aes_key(k, klen, kb);
        arc4random_buf(iv, 16);
        return nc_cbc_encrypt_hex(kb, klen, iv, pt, strlen(pt));
    }
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32]; unsigned char nonce[12];
    nc_derive_aes_key(k, klen, kb);
    arc4random_buf(nonce, 12);
    return nc_gcm_encrypt_hex(kb, klen, nonce, pt, strlen(pt));
#elif !defined(_WIN32)
    va_list ap; va_start(ap, data);
    int64_t key = va_arg(ap, int64_t);
    int64_t cipher = va_arg(ap, int64_t);
    va_end(ap);
    if (cipher < 1 || cipher > 5) return (int64_t)(intptr_t)"";
    const char* k = (const char*)(intptr_t)key;
    const char* pt = (const char*)(intptr_t)data;
    if (!k || !pt) return (int64_t)(intptr_t)"";
    if (cipher == 3) {
        unsigned char kb[32]; unsigned char nonce[12];
        nc_derive_aes_key(k, 32, kb);
        if (RAND_bytes(nonce, 12) != 1) return (int64_t)(intptr_t)"";
        return nc_chacha_encrypt_hex(kb, nonce, pt, strlen(pt));
    }
    if (cipher >= 4) {
        size_t klen = (cipher == 4) ? 16 : 32;
        unsigned char kb[32]; unsigned char iv[16];
        nc_derive_aes_key(k, klen, kb);
        if (RAND_bytes(iv, 16) != 1) return (int64_t)(intptr_t)"";
        return nc_cbc_encrypt_hex(kb, klen, iv, pt, strlen(pt));
    }
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32]; unsigned char nonce[12];
    nc_derive_aes_key(k, klen, kb);
    if (RAND_bytes(nonce, 12) != 1) return (int64_t)(intptr_t)"";
    return nc_gcm_encrypt_hex(kb, klen, nonce, pt, strlen(pt));
#else
    (void)data; return (int64_t)(intptr_t)""; /* Windows: geen libcrypto */
#endif
}

static inline int64_t __builtin_crypto_decrypt_with(int64_t data, ...) {
#if defined(__APPLE__)
    va_list ap; va_start(ap, data);
    int64_t key = va_arg(ap, int64_t);
    int64_t cipher = va_arg(ap, int64_t);
    va_end(ap);
    if (cipher < 1 || cipher > 5) return (int64_t)(intptr_t)"";
    const char* k = (const char*)(intptr_t)key;
    const char* hex = (const char*)(intptr_t)data;
    if (!k || !hex) return (int64_t)(intptr_t)"";
    if (cipher == 3) {
        unsigned char kb[32];
        nc_derive_aes_key(k, 32, kb);
        return nc_chacha_decrypt_hex(kb, hex);
    }
    if (cipher >= 4) {
        size_t klen = (cipher == 4) ? 16 : 32;
        unsigned char kb[32];
        nc_derive_aes_key(k, klen, kb);
        return nc_cbc_decrypt_hex(kb, klen, hex);
    }
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32];
    nc_derive_aes_key(k, klen, kb);
    return nc_gcm_decrypt_hex(kb, klen, hex);
#elif !defined(_WIN32)
    va_list ap; va_start(ap, data);
    int64_t key = va_arg(ap, int64_t);
    int64_t cipher = va_arg(ap, int64_t);
    va_end(ap);
    if (cipher < 1 || cipher > 5) return (int64_t)(intptr_t)"";
    const char* k = (const char*)(intptr_t)key;
    const char* hex = (const char*)(intptr_t)data;
    if (!k || !hex) return (int64_t)(intptr_t)"";
    if (cipher == 3) {
        unsigned char kb[32];
        nc_derive_aes_key(k, 32, kb);
        return nc_chacha_decrypt_hex(kb, hex);
    }
    if (cipher >= 4) {
        size_t klen = (cipher == 4) ? 16 : 32;
        unsigned char kb[32];
        nc_derive_aes_key(k, klen, kb);
        return nc_cbc_decrypt_hex(kb, klen, hex);
    }
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32];
    nc_derive_aes_key(k, klen, kb);
    return nc_gcm_decrypt_hex(kb, klen, hex);
#else
    (void)data; return (int64_t)(intptr_t)"";
#endif
}

// NOO-2456 TREDE 0: ChaCha20-Poly1305 AEAD (RFC 8439) — pure C, geen
// CommonCrypto/OpenSSL-afhankelijkheid (portabel naar Linux/NC-server).
// Poly1305-veldmodel naar TweetNaCl (public domain): 17x 8-bit limbs,
// add1305 + minusp-reductie. ChaCha20 = RFC 8439 sectie 2.3 block-functie.
// =====================================================================
#define NC_ROTL32(v, c) (((v) << (c)) | ((v) >> (32 - (c))))

static inline unsigned int nc_chacha_u8to32(const unsigned char* p) {
    return ((unsigned int)p[0]) | ((unsigned int)p[1] << 8) |
           ((unsigned int)p[2] << 16) | ((unsigned int)p[3] << 24);
}

static inline void nc_chacha_u32to8(unsigned char* p, unsigned int v) {
    p[0] = (unsigned char)(v & 0xff);
    p[1] = (unsigned char)((v >> 8) & 0xff);
    p[2] = (unsigned char)((v >> 16) & 0xff);
    p[3] = (unsigned char)((v >> 24) & 0xff);
}

/* RFC 8439 sectie 2.1 quarter-round: a+=b; d^=a; d<<<16; c+=d; b^=c; b<<<12;
 * a+=b; d^=a; d<<<8; c+=d; b^=c; b<<<7. */
static inline void nc_chacha_qr(unsigned int* a, unsigned int* b, unsigned int* c, unsigned int* d) {
    *a += *b; *d ^= *a; *d = NC_ROTL32(*d, 16);
    *c += *d; *b ^= *c; *b = NC_ROTL32(*b, 12);
    *a += *b; *d ^= *a; *d = NC_ROTL32(*d, 8);
    *c += *d; *b ^= *c; *b = NC_ROTL32(*b, 7);
}

/* RFC 8439 sectie 2.3: een ChaCha20-blok (10 double-rounds: column+diagonal). */
static inline void nc_chacha20_block(unsigned char out[64], const unsigned int in[16]) {
    unsigned int x[16];
    for (int i = 0; i < 16; i++) x[i] = in[i];
    for (int i = 0; i < 10; i++) {
        /* column rounds */
        nc_chacha_qr(&x[0], &x[4], &x[8], &x[12]);
        nc_chacha_qr(&x[1], &x[5], &x[9], &x[13]);
        nc_chacha_qr(&x[2], &x[6], &x[10], &x[14]);
        nc_chacha_qr(&x[3], &x[7], &x[11], &x[15]);
        /* diagonal rounds */
        nc_chacha_qr(&x[0], &x[5], &x[10], &x[15]);
        nc_chacha_qr(&x[1], &x[6], &x[11], &x[12]);
        nc_chacha_qr(&x[2], &x[7], &x[8], &x[13]);
        nc_chacha_qr(&x[3], &x[4], &x[9], &x[14]);
    }
    for (int i = 0; i < 16; i++) nc_chacha_u32to8(out + i * 4, x[i] + in[i]);
}

static inline void nc_add1305(unsigned int* h, const unsigned int* c) {
    unsigned int u = 0;
    for (int j = 0; j < 17; j++) {
        u += h[j] + c[j];
        h[j] = u & 255;
        u >>= 8;
    }
}

/* Poly1305 (RFC 8439 sectie 2.5) — TweetNaCl-model. out=16-byte tag. */
static inline void nc_poly1305(unsigned char out[16], const unsigned char* m,
                               unsigned long long n, const unsigned char* k) {
    static const unsigned int nc_poly_minusp[17] = {
        5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 252
    };
    unsigned int r[17], h[17], c[17], g[17], x[17], u, s;
    for (int j = 0; j < 17; j++) r[j] = h[j] = 0;
    for (int j = 0; j < 16; j++) r[j] = k[j];
    r[3] &= 15; r[4] &= 252; r[7] &= 15; r[8] &= 252;
    r[11] &= 15; r[12] &= 252; r[15] &= 15;
    while (n > 0) {
        for (int j = 0; j < 17; j++) c[j] = 0;
        int j = 0;
        for (; (j < 16) && (j < (int)n); ++j) c[j] = m[j];
        c[j] = 1;
        m += j; n -= (unsigned long long)j;
        nc_add1305(h, c);
        for (int i = 0; i < 17; i++) {
            x[i] = 0;
            for (int jj = 0; jj < 17; jj++)
                x[i] += h[jj] * ((jj <= i) ? r[i - jj] : 320 * r[i + 17 - jj]);
        }
        for (int i = 0; i < 17; i++) h[i] = x[i];
        u = 0;
        for (int jj = 0; jj < 16; jj++) {
            u += h[jj];
            h[jj] = u & 255;
            u >>= 8;
        }
        u += h[16]; h[16] = u & 3;
        u = 5 * (u >> 2);
        for (int jj = 0; jj < 16; jj++) {
            u += h[jj];
            h[jj] = u & 255;
            u >>= 8;
        }
        u += h[16]; h[16] = u;
    }
    for (int j = 0; j < 17; j++) g[j] = h[j];
    nc_add1305(h, nc_poly_minusp);
    s = (unsigned int)(-(int)(h[16] >> 7));
    for (int j = 0; j < 17; j++) h[j] ^= s & (g[j] ^ h[j]);
    for (int j = 0; j < 16; j++) c[j] = k[j + 16];
    c[16] = 0;
    nc_add1305(h, c);
    for (int j = 0; j < 16; j++) out[j] = (unsigned char)h[j];
}

/* AEAD-seal: ct||tag. Retourneert 0 bij succes, -1 bij fout. AAD mag
 * NULL/0-lengte zijn. nc_chacha20poly1305_seal(m, mlen, aad, aadlen, key32, nonce12, out)
 * out moet mlen+16 bytes zijn. */
static inline int nc_chacha20poly1305_seal(const unsigned char* m, size_t mlen,
                                           const unsigned char* aad, size_t aadlen,
                                           const unsigned char* key,
                                           const unsigned char* nonce,
                                           unsigned char* out) {
    if (mlen > NC_CRYPTO_MAX_BYTES) return -1;
    unsigned int in[16];
    unsigned char block[64];
    unsigned char polykey[32] = {0};
    unsigned char tag[16];
    /* input-state: constants || key || counter || nonce (RFC 8439 2.3) */
    in[0] = 0x61707865; in[1] = 0x3320646e; in[2] = 0x79622d32; in[3] = 0x6b206574;
    for (int i = 0; i < 8; i++) in[4 + i] = nc_chacha_u8to32(key + 4 * i);
    in[12] = 0;
    for (int i = 0; i < 3; i++) in[13 + i] = nc_chacha_u8to32(nonce + 4 * i);
    /* poly1305 one-time key = eerste 32 keystream bytes van counter 0 */
    nc_chacha20_block(block, in);
    for (int i = 0; i < 32; i++) polykey[i] = block[i];
    /* ciphertext: XOR met keystream vanaf counter 1 */
    size_t off = 0;
    unsigned int ctr = 1;
    while (off < mlen) {
        in[12] = ctr++;
        nc_chacha20_block(block, in);
        size_t take = mlen - off; if (take > 64) take = 64;
        for (size_t i = 0; i < take; i++) out[off + i] = m[off + i] ^ block[i];
        off += take;
    }
    /* MAC over aad || pad || ct || pad || le64(aadlen) || le64(ctlen)
     * lens = 8+8 = 16 bytes TOTAAL (niet 32 — tot moet de exacte MAC-lengte zijn). */
    size_t mlen_p = ((aadlen + 15) / 16) * 16;
    size_t clen_p = ((mlen + 15) / 16) * 16;
    size_t tot = mlen_p + clen_p + 16;
    unsigned char* macbuf = (unsigned char*)calloc(tot, 1);
    if (!macbuf) return -1;
    if (aadlen) memcpy(macbuf, aad, aadlen);
    memcpy(macbuf + mlen_p, out, mlen);
    for (int i = 0; i < 8; i++) macbuf[mlen_p + clen_p + i] = (unsigned char)((aadlen >> (8 * i)) & 0xff);
    for (int i = 0; i < 8; i++) macbuf[mlen_p + clen_p + 8 + i] = (unsigned char)((mlen >> (8 * i)) & 0xff);
    nc_poly1305(tag, macbuf, tot, polykey);
    memcpy(out + mlen, tag, 16);
    free(macbuf);
    memset(polykey, 0, sizeof(polykey));
    return 0;
}

/* AEAD-open: verifieert tag in constante tijd; -1 bij tag-mismatch. */
static inline int nc_chacha20poly1305_open(const unsigned char* c, size_t clen,
                                           const unsigned char* aad, size_t aadlen,
                                           const unsigned char* key,
                                           const unsigned char* nonce,
                                           unsigned char* out) {
    if (clen < 16) return -1;
    size_t plen = clen - 16;
    if (plen > NC_CRYPTO_MAX_BYTES) return -1;
    unsigned int in[16];
    unsigned char block[64];
    unsigned char polykey[32] = {0};
    unsigned char tag[16];
    in[0] = 0x61707865; in[1] = 0x3320646e; in[2] = 0x79622d32; in[3] = 0x6b206574;
    for (int i = 0; i < 8; i++) in[4 + i] = nc_chacha_u8to32(key + 4 * i);
    in[12] = 0;
    for (int i = 0; i < 3; i++) in[13 + i] = nc_chacha_u8to32(nonce + 4 * i);
    nc_chacha20_block(block, in);
    for (int i = 0; i < 32; i++) polykey[i] = block[i];
    /* MAC over aad || pad || ct || pad || lens (8+8 = 16 bytes totaal). */
    size_t mlen_p = ((aadlen + 15) / 16) * 16;
    size_t clen_p = ((plen + 15) / 16) * 16;
    size_t tot = mlen_p + clen_p + 16;
    unsigned char* macbuf = (unsigned char*)calloc(tot, 1);
    if (!macbuf) return -1;
    if (aadlen) memcpy(macbuf, aad, aadlen);
    memcpy(macbuf + mlen_p, c, plen);
    for (int i = 0; i < 8; i++) macbuf[mlen_p + clen_p + i] = (unsigned char)((aadlen >> (8 * i)) & 0xff);
    for (int i = 0; i < 8; i++) macbuf[mlen_p + clen_p + 8 + i] = (unsigned char)((plen >> (8 * i)) & 0xff);
    nc_poly1305(tag, macbuf, tot, polykey);
    free(macbuf);
    /* constante-tijd vergelijking (crypto_verify_16-semantiek) */
    unsigned int diff = 0;
    for (int i = 0; i < 16; i++) diff |= (unsigned int)tag[i] ^ (unsigned int)c[plen + i];
    if (diff != 0) { memset(polykey, 0, sizeof(polykey)); return -1; }
    /* plaintext: XOR met keystream vanaf counter 1 */
    size_t off = 0;
    unsigned int ctr = 1;
    while (off < plen) {
        in[12] = ctr++;
        nc_chacha20_block(block, in);
        size_t take = plen - off; if (take > 64) take = 64;
        for (size_t i = 0; i < take; i++) out[off + i] = c[off + i] ^ block[i];
        off += take;
    }
    memset(polykey, 0, sizeof(polykey));
    return 0;
}


/* NOO-2456 TREDE 0 forward-declaraties (implementatie staat na het X25519-blok). */
static inline int nc_chacha20poly1305_seal(const unsigned char* m, size_t mlen,
                                           const unsigned char* aad, size_t aadlen,
                                           const unsigned char* key,
                                           const unsigned char* nonce,
                                           unsigned char* out);
static inline int nc_chacha20poly1305_open(const unsigned char* c, size_t clen,
                                           const unsigned char* aad, size_t aadlen,
                                           const unsigned char* key,
                                           const unsigned char* nonce,
                                           unsigned char* out);

/* NOO-3873: ChaCha20-Poly1305 met willekeurige nonce, formaat
 * hex(nonce12 || ct || tag16) — spiegelt de GCM-conventie. */
static inline int64_t nc_chacha_encrypt_hex(const unsigned char* key32,
                                            const unsigned char* nonce12,
                                            const char* pt, size_t ptlen) {
    if (ptlen > NC_CRYPTO_MAX_BYTES) return (int64_t)(intptr_t)"";
    size_t tot = 12 + ptlen + 16;
    unsigned char* work = (unsigned char*)malloc(tot);
    char* hex = (char*)malloc(tot * 2 + 1);
    if (!work || !hex) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    memcpy(work, nonce12, 12);
    if (nc_chacha20poly1305_seal((const unsigned char*)pt, ptlen, NULL, 0,
                                 key32, nonce12, work + 12) != 0) {
        free(work); free(hex); return (int64_t)(intptr_t)"";
    }
    nc_hex_encode_buf(work, tot, hex);
    free(work);
    return (int64_t)(intptr_t)hex;
}

static inline int64_t nc_chacha_decrypt_hex(const unsigned char* key32,
                                            const char* hex) {
    size_t inlen = strlen(hex);
    if (inlen < 56 || (inlen & 1)) return (int64_t)(intptr_t)"";
    size_t tot = inlen / 2;
    unsigned char* work = (unsigned char*)malloc(tot);
    if (!work) return (int64_t)(intptr_t)"";
    if (nc_hex_decode_buf(hex, inlen, work) != tot) { free(work); return (int64_t)(intptr_t)""; }
    size_t ctlen = tot - 28;
    if (ctlen > NC_CRYPTO_MAX_BYTES) { free(work); return (int64_t)(intptr_t)""; }
    char* pt = (char*)malloc(ctlen + 1);
    if (!pt) { free(work); return (int64_t)(intptr_t)""; }
    if (nc_chacha20poly1305_open(work + 12, ctlen + 16, NULL, 0, key32, work,
                                 (unsigned char*)pt) != 0) {
        free(work); free(pt); return (int64_t)(intptr_t)"";
    }
    free(work);
    pt[ctlen] = 0;
    return (int64_t)(intptr_t)pt;
}

/* NOO-3873: AES-CBC met PKCS#7, formaat hex(iv16 || ct). Legacy-compat
 * (geen authenticatie — alleen voor bestaande CBC-flows). */
static inline int64_t nc_cbc_encrypt_hex(const unsigned char* key,
                                         size_t keylen,
                                         const unsigned char* iv16,
                                         const char* pt, size_t ptlen) {
    if (ptlen > NC_CRYPTO_MAX_BYTES) return (int64_t)(intptr_t)"";
#if defined(__APPLE__)
    size_t padded = ((ptlen / 16) + 1) * 16;
    unsigned char* work = (unsigned char*)malloc(16 + padded);
    char* hex = (char*)malloc((16 + padded) * 2 + 1);
    if (!work || !hex) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    memcpy(work, iv16, 16);
    CCCryptorRef cref = NULL;
    size_t outlen = 0, finlen = 0;
    int st = CCCryptorCreate(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
                             key, (int)keylen, iv16, &cref);
    if (st == kCCSuccess && cref) {
        st = CCCryptorUpdate(cref, (unsigned char*)pt, ptlen, work + 16, padded, &outlen);
        if (st == kCCSuccess)
            st = CCCryptorFinal(cref, work + 16 + outlen, padded - outlen, &finlen);
        CCCryptorRelease(cref);
    }
    if (st != kCCSuccess || outlen + finlen != padded) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    nc_hex_encode_buf(work, 16 + padded, hex);
    free(work);
    return (int64_t)(intptr_t)hex;
#elif !defined(_WIN32)
    size_t padded = ((ptlen / 16) + 1) * 16;
    unsigned char* work = (unsigned char*)malloc(16 + padded);
    char* hex = (char*)malloc((16 + padded) * 2 + 1);
    if (!work || !hex) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    memcpy(work, iv16, 16);
    EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
    if (!ctx) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    const EVP_CIPHER* cip = (keylen == 16) ? EVP_aes_128_cbc() : EVP_aes_256_cbc();
    int ok = -1, outlen = 0;
    if (EVP_EncryptInit_ex(ctx, cip, NULL, key, iv16) == 1 &&
        (ptlen == 0 || EVP_EncryptUpdate(ctx, work + 16, &outlen,
                                         (const unsigned char*)pt, (int)ptlen) == 1) &&
        EVP_EncryptFinal_ex(ctx, work + 16 + outlen, &outlen) == 1) ok = 0;
    EVP_CIPHER_CTX_free(ctx);
    if (ok != 0) { free(work); free(hex); return (int64_t)(intptr_t)""; }
    nc_hex_encode_buf(work, 16 + padded, hex);
    free(work);
    return (int64_t)(intptr_t)hex;
#else
    (void)key; (void)keylen; (void)iv16; (void)pt; (void)ptlen;
    return (int64_t)(intptr_t)"";
#endif
}

static inline int64_t nc_cbc_decrypt_hex(const unsigned char* key,
                                         size_t keylen, const char* hex) {
    size_t inlen = strlen(hex);
    if (inlen < 64 || (inlen & 1)) return (int64_t)(intptr_t)"";
    size_t tot = inlen / 2;
    if (tot < 32 || (tot % 16) != 0) return (int64_t)(intptr_t)"";
    size_t ctlen = tot - 16;
    unsigned char* work = (unsigned char*)malloc(tot);
    if (!work) return (int64_t)(intptr_t)"";
    if (nc_hex_decode_buf(hex, inlen, work) != tot) { free(work); return (int64_t)(intptr_t)""; }
#if defined(__APPLE__)
    char* pt = (char*)malloc(ctlen + 1);
    if (!pt) { free(work); return (int64_t)(intptr_t)""; }
    CCCryptorRef cref = NULL;
    size_t outlen = 0, finlen = 0;
    int st = CCCryptorCreate(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
                             key, (int)keylen, work, &cref);
    if (st == kCCSuccess && cref) {
        st = CCCryptorUpdate(cref, work + 16, ctlen, (unsigned char*)pt, ctlen, &outlen);
        if (st == kCCSuccess)
            st = CCCryptorFinal(cref, (unsigned char*)pt + outlen, ctlen - outlen, &finlen);
        CCCryptorRelease(cref);
    }
    free(work);
    if (st != kCCSuccess) { free(pt); return (int64_t)(intptr_t)""; }
    pt[outlen + finlen] = 0;
    return (int64_t)(intptr_t)pt;
#elif !defined(_WIN32)
    char* pt = (char*)malloc(ctlen + 1);
    if (!pt) { free(work); return (int64_t)(intptr_t)""; }
    EVP_CIPHER_CTX* ctx = EVP_CIPHER_CTX_new();
    if (!ctx) { free(work); free(pt); return (int64_t)(intptr_t)""; }
    const EVP_CIPHER* cip = (keylen == 16) ? EVP_aes_128_cbc() : EVP_aes_256_cbc();
    int ok = -1, outlen = 0, finlen = 0;
    if (EVP_DecryptInit_ex(ctx, cip, NULL, key, work) == 1 &&
        EVP_DecryptUpdate(ctx, (unsigned char*)pt, &outlen, work + 16, (int)ctlen) == 1 &&
        EVP_DecryptFinal_ex(ctx, (unsigned char*)pt + outlen, &finlen) == 1) ok = 0;
    EVP_CIPHER_CTX_free(ctx);
    free(work);
    if (ok != 0) { free(pt); return (int64_t)(intptr_t)""; }
    pt[outlen + finlen] = 0; /* EVP stripte PKCS#7 al */
    return (int64_t)(intptr_t)pt;
#else
    (void)key; (void)keylen;
    free(work);
    return (int64_t)(intptr_t)"";
#endif
}

/* args: (data, key, nonce_hex, cipher). Output hex(ct||tag) — de nonce
 * zit er NIET in: de caller kent/berust de nonce zelf (seccure-formaat:
 * seal() pakt nonce buiten de ciphertext). NOO-2459.
 * NOO-2456 TREDE 0: cipher 3 = ChaCha20-Poly1305 (crypto.nc-codering;
 * seccure.nc gebruikt 5 — gealigneerd in seccure.nc zelf). */
static inline int64_t __builtin_crypto_encrypt_with_nonce(int64_t data, ...) {
#if !defined(_WIN32)
    va_list ap; va_start(ap, data);
    int64_t key = va_arg(ap, int64_t);
    int64_t nonce = va_arg(ap, int64_t);
    int64_t cipher = va_arg(ap, int64_t);
    va_end(ap);
    if (cipher != 1 && cipher != 2 && cipher != 3) return (int64_t)(intptr_t)"";
    const char* k = (const char*)(intptr_t)key;
    const char* nhex = (const char*)(intptr_t)nonce;
    const char* pt = (const char*)(intptr_t)data;
    if (!k || !nhex || !pt) return (int64_t)(intptr_t)"";
    unsigned char nb[12];
    if (nc_hex_decode_buf(nhex, strlen(nhex), nb) != 12) return (int64_t)(intptr_t)"";
    size_t ptlen = strlen(pt);
    if (ptlen > NC_CRYPTO_MAX_BYTES) return (int64_t)(intptr_t)"";
    if (cipher == 3) {
        /* ChaCha20-Poly1305: pure C, platform-onafhankelijk (NOO-2456 TREDE 0). */
        unsigned char kb[32];
        nc_derive_aes_key(k, 32, kb); /* string-key -> 32-byte sleutel (zelfde route als AES) */
        unsigned char* out = (unsigned char*)malloc(ptlen + 16);
        char* hex = (char*)malloc((ptlen + 16) * 2 + 1);
        if (!out || !hex) { free(out); free(hex); return (int64_t)(intptr_t)""; }
        if (nc_chacha20poly1305_seal((const unsigned char*)pt, ptlen, NULL, 0, kb, nb, out) != 0) {
            free(out); free(hex); return (int64_t)(intptr_t)"";
        }
        nc_hex_encode_buf(out, ptlen + 16, hex);
        free(out);
        return (int64_t)(intptr_t)hex;
    }
#if defined(__APPLE__)
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32];
    nc_derive_aes_key(k, klen, kb);
    unsigned char* ct = (unsigned char*)malloc(ptlen + 16);
    char* hex = (char*)malloc((ptlen + 16) * 2 + 1);
    if (!ct || !hex) { free(ct); free(hex); return (int64_t)(intptr_t)""; }
    int st = CCCryptorGCMOneshotEncrypt(0, kb, klen, nb, 12, NULL, 0,
                                        pt, ptlen, ct, ct + ptlen, 16);
    if (st != 0) { free(ct); free(hex); return (int64_t)(intptr_t)""; }
    nc_hex_encode_buf(ct, ptlen + 16, hex);
    free(ct);
    return (int64_t)(intptr_t)hex;
#elif !defined(_WIN32)
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32];
    nc_derive_aes_key(k, klen, kb);
    return nc_gcm_encrypt_ct_tag(kb, klen, nb, pt, ptlen);
#else
    return (int64_t)(intptr_t)""; /* Windows: geen libcrypto */
#endif
#else
    (void)data; return (int64_t)(intptr_t)"";
#endif
}

static inline int64_t __builtin_crypto_decrypt_with_nonce(int64_t data, ...) {
#if !defined(_WIN32)
    va_list ap; va_start(ap, data);
    int64_t key = va_arg(ap, int64_t);
    int64_t nonce = va_arg(ap, int64_t);
    int64_t cipher = va_arg(ap, int64_t);
    va_end(ap);
    if (cipher != 1 && cipher != 2 && cipher != 3) return (int64_t)(intptr_t)"";
    const char* k = (const char*)(intptr_t)key;
    const char* nhex = (const char*)(intptr_t)nonce;
    const char* hex = (const char*)(intptr_t)data;
    if (!k || !nhex || !hex) return (int64_t)(intptr_t)"";
    unsigned char nb[12];
    if (nc_hex_decode_buf(nhex, strlen(nhex), nb) != 12) return (int64_t)(intptr_t)"";
    /* Input = hex(ct||tag). */
    size_t inlen = strlen(hex);
    if (inlen < 32 || (inlen & 1)) return (int64_t)(intptr_t)""; /* min tag16 */
    size_t ctlen = inlen / 2 - 16;
    if (ctlen > NC_CRYPTO_MAX_BYTES) return (int64_t)(intptr_t)"";
    unsigned char* cttag = (unsigned char*)malloc(inlen / 2);
    char* pt = (char*)malloc(ctlen + 1);
    if (!cttag || !pt) { free(cttag); free(pt); return (int64_t)(intptr_t)""; }
    if (nc_hex_decode_buf(hex, inlen, cttag) != inlen / 2) { free(cttag); free(pt); return (int64_t)(intptr_t)""; }
    if (cipher == 3) {
        /* ChaCha20-Poly1305: pure C, platform-onafhankelijk (NOO-2456 TREDE 0). */
        unsigned char kb[32];
        nc_derive_aes_key(k, 32, kb);
        if (nc_chacha20poly1305_open(cttag, inlen / 2, NULL, 0, kb, nb, (unsigned char*)pt) != 0) {
            free(cttag); free(pt); return (int64_t)(intptr_t)"";
        }
        free(cttag);
        pt[ctlen] = 0;
        return (int64_t)(intptr_t)pt;
    }
#if defined(__APPLE__)
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32];
    nc_derive_aes_key(k, klen, kb);
    int st = CCCryptorGCMOneshotDecrypt(0, kb, klen, nb, 12, NULL, 0,
                                        cttag, ctlen, pt, cttag + ctlen, 16);
    free(cttag);
    if (st != 0) { free(pt); return (int64_t)(intptr_t)""; }
    pt[ctlen] = 0;
    return (int64_t)(intptr_t)pt;
#elif !defined(_WIN32)
    size_t klen = (cipher == 1) ? 16 : 32;
    unsigned char kb[32];
    nc_derive_aes_key(k, klen, kb);
    int64_t res = nc_gcm_decrypt_ct_tag(kb, klen, nb, cttag, inlen / 2);
    free(cttag); free(pt);
    return res;
#else
    free(cttag); free(pt);
    return (int64_t)(intptr_t)""; /* Windows: geen libcrypto */
#endif
#else
    (void)data; return (int64_t)(intptr_t)"";
#endif
}

/* Eigen PBKDF2 (RFC 8018) boven raw HMAC. Reden: CCKeyDerivationPBKDF
 * gaf op deze macOS 15.8-runtime voor PRF>=SHA224 afwijkende output
 * (bewezen 15nov: alleen SHA1-PRF matcht het Python-orakel), en op
 * Linux is de PBKDF-symbol ook niet gegarandeerd. Eigen loop boven de
 * bewezen CCHmac/HMAC-route = platform-gelijk en orakel-verifieerbaar.
 * args: (password, salt, iterations, dklen[, alg]) - alg 1..4, default 3.
 * Retourneert hex(dk). */
static inline int64_t __builtin_crypto_pbkdf2(int64_t a, ...) {
#if !defined(_WIN32)
    va_list ap; va_start(ap, a);
    int64_t salt = va_arg(ap, int64_t);
    int64_t iters = va_arg(ap, int64_t);
    int64_t dklen = va_arg(ap, int64_t);
    int64_t alg = va_arg(ap, int64_t); /* 5e arg is VERPLICHT sinds NOO-2459 */
    va_end(ap);
    const char* pw = (const char*)(intptr_t)a;
    const char* slt = (const char*)(intptr_t)salt;
    if (!pw || !slt) return (int64_t)(intptr_t)"";
    if (dklen <= 0 || dklen > 512) return (int64_t)(intptr_t)"";
    if (iters <= 0 || iters > NC_CRYPTO_PBKDF2_MAX_ITERS) return (int64_t)(intptr_t)"";
    if (alg < 1 || alg > 4) return (int64_t)(intptr_t)"";
    size_t pwlen = strlen(pw), saltlen = strlen(slt);
    unsigned char* dk = (unsigned char*)malloc((size_t)dklen);
    char* hex = (char*)malloc((size_t)dklen * 2 + 1);
    unsigned char* sbuf = (unsigned char*)malloc(saltlen + 4);
    if (!dk || !hex || !sbuf) { free(dk); free(hex); free(sbuf); return (int64_t)(intptr_t)""; }
    int hlen = 0;
    unsigned char u[64]; unsigned char t[64];
    nc_hmac_alg_raw((int)alg, (const unsigned char*)pw, pwlen,
                    (const unsigned char*)"", 0, u, &hlen); /* warm-up voor hlen */
    size_t done = 0; unsigned int block = 1;
    while (done < (size_t)dklen) {
        sbuf[0] = (unsigned char)(block >> 24); sbuf[1] = (unsigned char)(block >> 16);
        sbuf[2] = (unsigned char)(block >> 8);  sbuf[3] = (unsigned char)block;
        memcpy(sbuf + 4, slt, saltlen); /* let op: INT-32 BE hoort ACHTER salt */
        memcpy(sbuf, slt, saltlen);
        sbuf[saltlen] = (unsigned char)(block >> 24); sbuf[saltlen+1] = (unsigned char)(block >> 16);
        sbuf[saltlen+2] = (unsigned char)(block >> 8); sbuf[saltlen+3] = (unsigned char)block;
        nc_hmac_alg_raw((int)alg, (const unsigned char*)pw, pwlen, sbuf, saltlen + 4, u, &hlen);
        memcpy(t, u, (size_t)hlen);
        for (int64_t i = 1; i < iters; i++) {
            nc_hmac_alg_raw((int)alg, (const unsigned char*)pw, pwlen, u, (size_t)hlen, u, &hlen);
            for (int j = 0; j < hlen; j++) t[j] ^= u[j];
        }
        size_t take = (size_t)dklen - done; if (take > (size_t)hlen) take = (size_t)hlen;
        memcpy(dk + done, t, take);
        done += take;
        block++;
    }
    memset(u, 0, sizeof(u)); memset(t, 0, sizeof(t));
    nc_hex_encode_buf(dk, (size_t)dklen, hex);
    free(dk); free(sbuf);
    return (int64_t)(intptr_t)hex;
#else
    (void)a; return (int64_t)(intptr_t)"";
#endif
}

/* HKDF (RFC 5869) boven raw HMAC.
 * args: (alg, ikm, salt, info, length). alg 3=SHA256, 4=SHA512. */
static inline int64_t __builtin_crypto_hkdf(int64_t a, ...) {
#if !defined(_WIN32)
    va_list ap; va_start(ap, a);
    int64_t ikm = va_arg(ap, int64_t);
    int64_t salt = va_arg(ap, int64_t);
    int64_t info = va_arg(ap, int64_t);
    int64_t length = va_arg(ap, int64_t);
    va_end(ap);
    int alg = (int)a;
    const char* ikms = (const char*)(intptr_t)ikm;
    const char* salts = (const char*)(intptr_t)salt;
    const char* infos = (const char*)(intptr_t)info;
    if (!ikms || !salts || !infos) return (int64_t)(intptr_t)"";
    if (alg != 3 && alg != 4) return (int64_t)(intptr_t)"";
    if (length <= 0 || length > 512) return (int64_t)(intptr_t)"";
    size_t ikmlen = strlen(ikms), saltlen = strlen(salts), infolen = strlen(infos);
    int hlen = 0;
    unsigned char prk[64]; unsigned char zeros[64] = {0};
    /* Extract: PRK = HMAC(salt, IKM); lege salt = HashLen nul-bytes. */
    nc_hmac_alg_raw(alg, (const unsigned char*)ikms, ikmlen, (const unsigned char*)"", 0, prk, &hlen);
    nc_hmac_alg_raw(alg, saltlen ? (const unsigned char*)salts : zeros,
                    saltlen ? saltlen : (size_t)hlen,
                    (const unsigned char*)ikms, ikmlen, prk, &hlen);
    /* Expand: T(i) = HMAC(PRK, T(i-1) || info || byte(i)) */
    unsigned char* okm = (unsigned char*)malloc((size_t)length);
    char* hex = (char*)malloc((size_t)length * 2 + 1);
    unsigned char* tb = (unsigned char*)malloc(infolen + hlen + 1);
    if (!okm || !hex || !tb) { free(okm); free(hex); free(tb); return (int64_t)(intptr_t)""; }
    size_t done = 0; unsigned int counter = 1; size_t tlen = 0;
    unsigned char t[64];
    while (done < (size_t)length) {
        size_t o = 0;
        if (tlen) { memcpy(tb, t, tlen); o = tlen; }
        memcpy(tb + o, infos, infolen); o += infolen;
        tb[o] = (unsigned char)counter; o++;
        nc_hmac_alg_raw(alg, prk, (size_t)hlen, tb, o, t, &hlen);
        size_t take = (size_t)length - done; if (take > (size_t)hlen) take = (size_t)hlen;
        memcpy(okm + done, t, take);
        done += take;
        tlen = (size_t)hlen;
        counter++;
    }
    memset(prk, 0, sizeof(prk)); memset(t, 0, sizeof(t));
    nc_hex_encode_buf(okm, (size_t)length, hex);
    free(okm); free(tb);
    return (int64_t)(intptr_t)hex;
#else
    (void)a; return (int64_t)(intptr_t)"";
#endif
}

static inline int64_t __builtin_crypto_scrypt(int64_t a, ...) { (void)a; return (int64_t)(intptr_t)""; /* NOO-2459 stap 2 */ }

static inline int64_t __builtin_crypto_bcrypt_generate_salt(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_bcrypt_hash(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_bcrypt_hash_with_salt(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_bcrypt_verify(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_hash_password(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_verify_password(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_file_hash_md5(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_file_hash_sha1(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_file_hash_sha256(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_file_hash_sha512(int64_t a, ...) { return 0; }

static inline int64_t __builtin_crypto_file_hash_blake2b(int64_t a, ...) { return 0; }

// =====================================================================
// NC JSON Runtime (simplified string-based)
// =====================================================================

static inline int64_t __builtin_json_array_get(int64_t arr, int64_t idx) {
    // Simplified: split by comma, return idx-th element
    static char valbuf[4096]; const char* a = (const char*)(intptr_t)arr;
    if (!a) return 0;
    int64_t i = 0; const char* p = a + 1; // skip [
    while (*p && *p != ']') {
        while (*p == ' ' || *p == ',') p++;
        if (i == idx) {
            const char* e = p;
            while (*e && *e != ',' && *e != ']') e++;
            size_t n = e - p; strncpy(valbuf, p, n < 4095 ? n : 4095); valbuf[n<4095?n:4095]=0;
            return (int64_t)(intptr_t)valbuf;
        }
        i++; while (*p && *p != ',' && *p != ']') p++;
    }
    return 0;
}

static inline int64_t __builtin_json_array_length(int64_t arr) {
    const char* a = (const char*)(intptr_t)arr; if (!a) return 0;
    int64_t count = 0; const char* p = a + 1;
    while (*p && *p != ']') {
        while (*p == ' ' || *p == ',') p++;
        if (*p == ']') break;
        count++; while (*p && *p != ',' && *p != ']') p++;
    }
    return count;
}

static inline int64_t __builtin_json_array_pop(int64_t arr) { return arr; }

static inline int64_t __builtin_json_array_push(int64_t arr, int64_t val) {
    static char buf[65536];
    const char* a = (const char*)(intptr_t)arr; const char* v = (const char*)(intptr_t)val;
    if (!a) return 0;
    size_t len = strlen(a);
    if (len < 2) { snprintf(buf, sizeof(buf), "[\"%s\"]", v?v:""); }
    else {
        // Insert before closing ]
        strncpy(buf, a, len-1); buf[len-1]=0;
        if (len > 2) strncat(buf, ", ", sizeof(buf)-strlen(buf)-1);
        snprintf(buf+strlen(buf), sizeof(buf)-strlen(buf), "\"%s\"]", v?v:"");
    }
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_array_push_int(int64_t arr, int64_t val) {
    static char buf[65536]; const char* a = (const char*)(intptr_t)arr;
    size_t len = a ? strlen(a) : 0;
    if (len < 2) { snprintf(buf, sizeof(buf), "[%lld]", (long long)val); }
    else { strncpy(buf, a, len-1); buf[len-1]=0; if(len>2) strncat(buf, ", ", sizeof(buf)-strlen(buf)-1);
           snprintf(buf+strlen(buf), sizeof(buf)-strlen(buf), "%lld]", (long long)val); }
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_array_push_number(int64_t arr, int64_t val) {
    static char buf[65536]; const char* a = (const char*)(intptr_t)arr;
    double d = *(double*)&val;
    size_t len = a ? strlen(a) : 0;
    if (len < 2) { snprintf(buf, sizeof(buf), "[%g]", d); }
    else { strncpy(buf, a, len-1); buf[len-1]=0; if(len>2) strncat(buf, ", ", sizeof(buf)-strlen(buf)-1);
           snprintf(buf+strlen(buf), sizeof(buf)-strlen(buf), "%g]", d); }
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_array_push_string(int64_t a, int64_t v) { return __builtin_json_array_push(a, v); }

static inline int64_t __builtin_json_clone(int64_t v) { return v; }

static inline int64_t __builtin_json_create_array(void) {
    static char arr[65536]; strcpy(arr, "[]");
    return (int64_t)(intptr_t)arr;
}

static inline int64_t __builtin_json_create_null(void) {
    static char n[] = "null"; return (int64_t)(intptr_t)n;
}

static inline int64_t __builtin_json_create_object(void) {
    static char obj[65536]; strcpy(obj, "{}");
    return (int64_t)(intptr_t)obj;
}

static inline int64_t __builtin_json_equals(int64_t a, int64_t b) { return strcmp((const char*)(intptr_t)a, (const char*)(intptr_t)b)==0?1:0; }

static inline int64_t __builtin_json_free(int64_t v) { return 0; }

static inline int64_t __builtin_json_get_bool(int64_t v) {
    const char* s = (const char*)(intptr_t)v;
    return (s && s[0] == 't') ? 1 : 0;
}

static inline int64_t __builtin_json_get_number(int64_t v) {
    const char* s = (const char*)(intptr_t)v;
    double d = s ? atof(s) : 0.0;
    return *(int64_t*)&d;
}

static inline int64_t __builtin_json_get_parse_error(void) { return 0; }

static inline int64_t __builtin_json_get_string(int64_t v) {
    const char* s = (const char*)(intptr_t)v;
    if (!s) return 0;
    // If it's quoted, strip quotes
    if (*s == '"') {
        static char buf[4096]; size_t n = strlen(s);
        if (n >= 2 && s[n-1] == '"') {
            strncpy(buf, s+1, n-2); buf[n-2] = 0;
        } else { strncpy(buf, s, 4095); buf[4095]=0; }
        return (int64_t)(intptr_t)buf;
    }
    return v;
}

static inline int64_t __builtin_json_get_type(int64_t v) {
    const char* s = (const char*)(intptr_t)v;
    if (!s) return 0; // JSON_NULL
    while (isspace((unsigned char)*s)) s++;
    if (*s == '{') return 5; // JSON_OBJECT
    if (*s == '[') return 4; // JSON_ARRAY
    if (*s == '"') return 3; // JSON_STRING
    if (*s == 't' || *s == 'f') return 1; // JSON_BOOL
    if (isdigit((unsigned char)*s) || *s == '-') return 2; // JSON_NUMBER
    return 0; // JSON_NULL
}

static inline int64_t __builtin_json_is_valid(int64_t s) {
    const char* str = (const char*)(intptr_t)s;
    if (!str) return 0;
    // Very basic check
    while (isspace((unsigned char)*str)) str++;
    return (*str == '{' || *str == '[' || *str == '"' || isdigit((unsigned char)*str) || *str == 't' || *str == 'f' || *str == 'n') ? 1 : 0;
}

static inline int64_t __builtin_json_merge(int64_t a, int64_t b) { return a; }

static inline int64_t __builtin_json_object_get(int64_t obj, int64_t key) {
    // Very simplified: search for "key": in the JSON string
    static char valbuf[4096];
    const char* o = (const char*)(intptr_t)obj;
    const char* k = (const char*)(intptr_t)key;
    if (!o || !k) return 0;
    char search[512]; snprintf(search, sizeof(search), "\"%s\"\s*:\s*", k);
    // Simplified search - just find the key
    char* p = strstr((char*)o, search);
    if (!p) { // try without the regex part
        snprintf(search, sizeof(search), "\"%s\"", k);
        p = strstr((char*)o, search);
        if (p) p = strchr(p + strlen(search), ':');
    }
    if (!p) return 0;
    p = strchr(p, ':'); if (!p) return 0; p++;
    while (*p && isspace((unsigned char)*p)) p++;
    strncpy(valbuf, p, 4095); valbuf[4095]=0;
    return (int64_t)(intptr_t)valbuf;
}

static inline int64_t __builtin_json_object_get_int(int64_t obj, int64_t key) {
    int64_t v = __builtin_json_object_get(obj, key);
    const char* s = (const char*)(intptr_t)v;
    return s ? atoll(s) : 0;
}

static inline int64_t __builtin_json_object_get_path(int64_t obj, int64_t path) { return 0; }

static inline int64_t __builtin_json_object_get_string(int64_t obj, int64_t key) {
    return __builtin_json_get_string(__builtin_json_object_get(obj, key));
}

static inline int64_t __builtin_json_object_has_key(int64_t obj, int64_t key) {
    const char* o = (const char*)(intptr_t)obj; const char* k = (const char*)(intptr_t)key;
    if (!o || !k) return 0;
    char pat[512]; snprintf(pat, sizeof(pat), "\"%s\"", k);
    return strstr(o, pat) ? 1 : 0;
}

static inline int64_t __builtin_json_object_keys(int64_t obj) { return obj; }

static inline int64_t __builtin_json_object_length(int64_t obj) {
    // Count top-level keys (simplified)
    const char* o = (const char*)(intptr_t)obj; if (!o) return 0;
    int64_t count = 0; int depth = 0;
    for (const char* p = o; *p; p++) {
        if (*p == '{') depth++;
        else if (*p == '}') depth--;
        else if (*p == ':' && depth == 1) count++;
    }
    return count;
}

static inline int64_t __builtin_json_object_remove(int64_t obj, int64_t key) { return obj; }

static inline int64_t __builtin_json_object_set(int64_t obj, int64_t key, int64_t val) {
    // Simplified: stores into a static buffer
    static char buf[65536]; const char* o = (const char*)(intptr_t)obj;
    const char* k = (const char*)(intptr_t)key;
    const char* v = (const char*)(intptr_t)val;
    snprintf(buf, sizeof(buf), "{\"%s\": \"%s\"}", k ? k : "", v ? v : "");
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_object_set_bool(int64_t obj, int64_t key, int64_t val) {
    static char buf[65536];
    snprintf(buf, sizeof(buf), "{\"%s\": %s}", (const char*)(intptr_t)key, val ? "true" : "false");
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_object_set_int(int64_t obj, int64_t key, int64_t val) {
    static char buf[65536];
    snprintf(buf, sizeof(buf), "{\"%s\": %lld}", (const char*)(intptr_t)key, (long long)val);
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_object_set_number(int64_t obj, int64_t key, int64_t val) {
    static char buf[65536];
    double d = *(double*)&val;
    snprintf(buf, sizeof(buf), "{\"%s\": %g}", (const char*)(intptr_t)key, d);
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_object_set_string(int64_t obj, int64_t key, int64_t val) {
    return __builtin_json_object_set(obj, key, val);
}

static inline int64_t __builtin_json_parse(int64_t s) {
    // Returns a simplified JSON value handle.
    // For now, return the raw string pointer as-is.
    // Full JSON parser is a TODO (complex).
    return s;
}

static inline int64_t __builtin_json_stringify(int64_t v) {
    // If it looks like a number, stringify as number. Otherwise wrap in quotes.
    static char buf[65536];
    const char* s = (const char*)(intptr_t)v;
    if (!s) { strcpy(buf, "null"); return (int64_t)(intptr_t)buf; }
    // Check if it's a number
    int is_num = 1;
    for (const char* p = s; *p; p++) {
        if (!isdigit((unsigned char)*p) && *p != '-' && *p != '.' && *p != 'e' && *p != 'E' && *p != '+') { is_num = 0; break; }
    }
    if (is_num) { strncpy(buf, s, 65535); buf[65535]=0; }
    else {
        // Escape and quote
        size_t o = 0; buf[o++] = '"';
        for (const char* p = s; *p && o < 65530; p++) {
            if (*p == '"' || *p == '\\') { buf[o++] = '\\'; buf[o++] = *p; }
            else if (*p == '\n') { buf[o++] = '\\'; buf[o++] = 'n'; }
            else if (*p == '\t') { buf[o++] = '\\'; buf[o++] = 't'; }
            else buf[o++] = *p;
        }
        buf[o++] = '"'; buf[o] = 0;
    }
    return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_json_stringify_pretty(int64_t v) {
    return __builtin_json_stringify(v);
}

// =====================================================================
// internal-ref: NC py-compatibele regex-engine (backtracking)
// =====================================================================
// Python-re semantiek voor NC: \d \w \s klassen, non-greedy, groups,
// backrefs, alternation, {n,m}, anchors, flags I/M/S. Platform-onafhankelijk
// (geen regex.h - werkt ook op MinGW/internal-ref). publieke ingangen:
// __builtin_pyre_match/search/fullmatch/compile_gebruik_via_impl.
// Oracle-bewijs 13okt: 52/52 core + 104/104 sub/count + 6400/6400 fuzz
// bit-exact vs CPython re (zie internal-ref comments).

// internal-ref: py-compatibele regex-engine (backtracking) voor NC — standalone
// testversie. Wordt daarna als static-inline blok in nc_runtime_builtins.h
// geinjecteerd (zelfde code, prefix __builtin_pyre_).
// Semantiek volgt Python re: \d \D \w \W \s \S \b \B \A \Z, klassen met
// ranges+negatie, quantoren * + ? {n} {n,} {n,m} greedy+lazy, alternation,
// capture-groups + (?:...), backrefs \1..\9, flags I/M/S.

#ifndef PYRE_MAX_GROUPS
#define PYRE_MAX_GROUPS 20
#endif
#define PYRE_MAX_NODES 600
#define PYRE_CACHE_SLOTS 64
#define PYRE_SLOTS 16          // match-object slots (ring)
#define PYRE_MAX_STEPS 50000000LL
#define PYRE_CODE_MAX 8192
#define PYRE_BT_MAX 65536
#define PYRE_UNDO_MAX 131072
#define PYRE_LOOP_MAX 1024

typedef struct {
    int type;
    int ch;                    // PN_CHAR literal
    int cls_neg;               // PN_CLASS
    unsigned char cls[32];     // 256-bit class bitmap
    int min, max;              // quantor: max=-1 = unbounded
    int greedy;
    int cap;                   // PN_GROUP: capture index 1.. of 0
    int child;                 // PN_GROUP/PN_ALT: eerste child-node
    int child2;                // PN_ALT: rechter-tak (chain of -1)
    int next;                  // sequence-link
    int bref;                  // PN_BREF: groupnummer
} pyre_node;

#define PN_CHAR   1
#define PN_ANY    2
#define PN_CLASS  3
#define PN_BOL    4
#define PN_EOL    5
#define PN_GROUP  6
#define PN_ALT    7
#define PN_BREF   8
#define PN_WORDB  9
#define PN_NWORDB 10
#define PN_BOSA   11
#define PN_EOSZ   12
#define PN_EMPTY  13
#define PN_GRPST  14   // internal-ref: flat-splice capture-start (zero-width)
#define PN_GRPEND 15   // flat-splice capture-end (zero-width)

typedef struct {
    pyre_node nodes[PYRE_MAX_NODES];
    int n;
    int ngroups;
    int dotall;
    int multiline;
    int ignorecase;
    int error;                 // 1=syntax, 2=unsupported, 3=te groot
    // internal-ref v3: bytecode + loop-registratie (VM-matcher)
    int code[PYRE_CODE_MAX * 4];
    int ncode;
    int nloops;
} pyre_prog;

typedef struct { const char* pat; pyre_prog prog; } pyre_cache_ent;

typedef struct {
    int valid;
    int64_t caps[2 * PYRE_MAX_GROUPS]; // -1 = unset
    const char* str;
} pyre_match;

// ---------- globale state (single TU) ----------
static pyre_cache_ent pyre_cache[PYRE_CACHE_SLOTS];
static int pyre_cache_n = 0;
static pyre_match pyre_slots[PYRE_SLOTS];
static int pyre_slot_next = 0;
static int64_t pyre_steps = 0;
static const char* pyre_err = 0;      // laatste compile-fout (diagnostiek)
static char pyre_errbuf[128];

// ---------- class-helpers ----------
static void pyre_cls_set(unsigned char* cls, int c) {
    cls[(c) >> 3] |= (unsigned char)(1u << ((c) & 7));
}
static int pyre_cls_has(const unsigned char* cls, int c) {
    return (cls[(c) >> 3] >> ((c) & 7)) & 1;
}
static void pyre_cls_add_range(unsigned char* cls, int a, int b, int icase) {
    if (b < a) { int t = a; a = b; b = t; }
    for (int c = a; c <= b; c++) pyre_cls_set(cls, c);
    if (icase) {
        for (int c = a; c <= b; c++) {
            if (c >= 'a' && c <= 'z') pyre_cls_set(cls, c - 'a' + 'A');
            if (c >= 'A' && c <= 'Z') pyre_cls_set(cls, c - 'A' + 'a');
        }
    }
}
static void pyre_cls_add_digit(unsigned char* cls) {
    for (int c = '0'; c <= '9'; c++) pyre_cls_set(cls, c);
}
static void pyre_cls_add_word(unsigned char* cls) {
    pyre_cls_add_range(cls, 'a', 'z', 0);
    pyre_cls_add_range(cls, 'A', 'Z', 0);
    pyre_cls_add_digit(cls);
    pyre_cls_set(cls, '_');
}
static void pyre_cls_add_space(unsigned char* cls) {
    pyre_cls_set(cls, ' '); pyre_cls_set(cls, '\t'); pyre_cls_set(cls, '\n');
    pyre_cls_set(cls, '\r'); pyre_cls_set(cls, '\f'); pyre_cls_set(cls, '\v');
}
static int pyre_is_word(int c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9') || c == '_';
}
static int pyre_lc(int c) { return (c >= 'A' && c <= 'Z') ? c - 'A' + 'a' : c; }

// ---------- parser ----------
typedef struct { const char* p; pyre_prog* prog; } pyre_parser;

static int pyre_new_node(pyre_prog* prog, int type) {
    if (prog->n >= PYRE_MAX_NODES) { prog->error = 3; return -1; }
    pyre_node* nd = &prog->nodes[prog->n];
    memset(nd, 0, sizeof(*nd));
    nd->type = type; nd->next = -1; nd->child = -1; nd->child2 = -1;
    nd->min = 1; nd->max = 1; nd->greedy = 1;
    return prog->n++;
}

static int pyre_parse_alt(pyre_parser* ps);

// Eén escape-teken parsen; vult evt. class en geeft node-type terug via *kind
// kind: 0=gewoon teken (*pch), 1=class-shorthand (cls gevuld), 2=anchor
static int pyre_parse_escape(pyre_parser* ps, int* kind, int* pch,
                             unsigned char* cls, int* neg) {
    const char* p = ps->p;
    int icase = ps->prog->ignorecase;
    *kind = 0; *neg = 0;
    if (!*p) { ps->prog->error = 1; return -1; }
    int e = (unsigned char)*p; ps->p = p + 1;
    switch (e) {
    case 'd': *kind = 1; pyre_cls_add_digit(cls); return 0;
    case 'D': *kind = 1; pyre_cls_add_digit(cls); *neg = 1; return 0;
    case 'w': *kind = 1; pyre_cls_add_word(cls); return 0;
    case 'W': *kind = 1; pyre_cls_add_word(cls); *neg = 1; return 0;
    case 's': *kind = 1; pyre_cls_add_space(cls); return 0;
    case 'S': *kind = 1; pyre_cls_add_space(cls); *neg = 1; return 0;
    case 'b': *kind = 2; *pch = PN_WORDB; return 0;
    case 'B': *kind = 2; *pch = PN_NWORDB; return 0;
    case 'A': *kind = 2; *pch = PN_BOSA; return 0;
    case 'Z': *kind = 2; *pch = PN_EOSZ; return 0;
    case 'n': *pch = '\n'; return 0;
    case 't': *pch = '\t'; return 0;
    case 'r': *pch = '\r'; return 0;
    case 'f': *pch = '\f'; return 0;
    case 'v': *pch = '\v'; return 0;
    case '0': *pch = 0; return 0;
    case 'x': {
        int v = 0, n = 0;
        while (n < 2 && ps->p[0]) {
            int h = ps->p[0]; int d;
            if (h >= '0' && h <= '9') d = h - '0';
            else if (h >= 'a' && h <= 'f') d = h - 'a' + 10;
            else if (h >= 'A' && h <= 'F') d = h - 'A' + 10;
            else break;
            v = v * 16 + d; ps->p++; n++;
        }
        if (n == 0) { ps->prog->error = 1; return -1; }
        *pch = v; return 0;
    }
    default:
        if (e >= '1' && e <= '9') { *pch = e; return 1; } // backref hint
        (void)icase;
        *pch = e; return 0;  // \\$. etc -> letterlijk
    }
}

// parse klassen-body na '[' (met ^ en ] al gelezen door caller? nee: hier)
// geeft PN_CLASS node-index
static int pyre_parse_class(pyre_parser* ps) {
    pyre_prog* prog = ps->prog;
    const char* p = ps->p;
    int neg = 0;
    if (*p == '^') { neg = 1; p++; }
    int ni = pyre_new_node(prog, PN_CLASS);
    if (ni < 0) return -1;
    pyre_node* nd = &prog->nodes[ni];
    int first = 1;
    int icase = prog->ignorecase;
    while (*p) {
        int c = (unsigned char)*p;
        if (c == ']' && !first) { p++; break; }
        first = 0;
        if (c == '\\' && p[1]) {
            int kind, ch, eneg;
            unsigned char tmp[32]; memset(tmp, 0, 32);
            ps->p = p + 1;
            int r = pyre_parse_escape(ps, &kind, &ch, tmp, &eneg);
            if (r < 0) return -1;
            if (r == 1) { prog->error = 1; return -1; } // backref in klasse
            p = ps->p;
            if (kind == 1) {  // shorthand: merge (met eigen negatie)
                for (int i = 0; i < 256; i++) {
                    if (pyre_cls_has(tmp, i)) {
                        if (eneg) { if (!pyre_cls_has(nd->cls, i)) { /* skip */ } }
                    }
                }
                // negatie binnen klasse (\D binnen [...]): Python maakt
                // [^0-9] — we voegen geinverteerde shorthand toe.
                if (eneg) {
                    for (int i = 0; i < 256; i++)
                        if (!pyre_cls_has(tmp, i)) pyre_cls_set(nd->cls, i);
                } else {
                    for (int i = 0; i < 256; i++)
                        if (pyre_cls_has(tmp, i)) pyre_cls_set(nd->cls, i);
                }
                continue;
            }
            if (kind == 2) { // \b in klasse = backspace (Python)
                if (ch == PN_WORDB) ch = 0x08;
                else { prog->error = 1; return -1; }
            }
            c = ch;
        } else {
            p++;
        }
        // range?
        if (*p == '-' && p[1] && p[1] != ']') {
            int hi;
            if (p[1] == '\\' && p[2]) {
                int kind, ch2, eneg2;
                unsigned char tmp2[32]; memset(tmp2, 0, 32);
                ps->p = p + 2;
                if (pyre_parse_escape(ps, &kind, &ch2, tmp2, &eneg2) < 0) return -1;
                if (kind != 0) { prog->error = 1; return -1; }
                hi = ch2; p = ps->p;
            } else {
                hi = (unsigned char)p[1]; p += 2;
            }
            pyre_cls_add_range(nd->cls, c, hi, icase);
        } else {
            pyre_cls_set(nd->cls, c);
            if (icase) {
                if (c >= 'a' && c <= 'z') pyre_cls_set(nd->cls, c - 'a' + 'A');
                if (c >= 'A' && c <= 'Z') pyre_cls_set(nd->cls, c - 'A' + 'a');
            }
        }
    }
    if (*p == 0 && p[-1] != ']') { prog->error = 1; return -1; } // ongebalanceerd
    nd->cls_neg = neg;
    ps->p = p;
    return ni;
}

// atoom + quantor; geeft node-index
static int pyre_parse_atom(pyre_parser* ps) {
    pyre_prog* prog = ps->prog;
    const char* p = ps->p;
    int ni = -1;
    if (!*p) { return pyre_new_node(prog, PN_EMPTY); }
    if (*p == '^') { ps->p = p + 1; ni = pyre_new_node(prog, PN_BOL); }
    else if (*p == '$') { ps->p = p + 1; ni = pyre_new_node(prog, PN_EOL); }
    else if (*p == '.') { ps->p = p + 1; ni = pyre_new_node(prog, PN_ANY); }
    else if (*p == '(') {
        p++;
        int cap = 0;
        if (*p == '?') {
            p++;
            if (*p == ':') { p++; cap = 0; }
            else if (*p == 'P' && p[1] == '<') {
                // (?P<naam>...) — capturing, naam genegeerd (group-by-index)
                p += 2;
                while (*p && *p != '>') p++;
                if (*p == '>') p++;
                cap = ++prog->ngroups;
                if (prog->ngroups > PYRE_MAX_GROUPS) { prog->error = 3; return -1; }
            } else {
                // lookaround/flags: niet ondersteund in v1
                prog->error = 2;
                snprintf(pyre_errbuf, sizeof(pyre_errbuf),
                         "unsupported group (?%c)", *p ? *p : '?');
                pyre_err = pyre_errbuf;
                return -1;
            }
        } else {
            cap = ++prog->ngroups;
            if (prog->ngroups > PYRE_MAX_GROUPS) { prog->error = 3; return -1; }
        }
        ps->p = p;
        ni = pyre_new_node(prog, PN_GROUP);
        if (ni < 0) return -1;
        prog->nodes[ni].cap = cap;
        prog->nodes[ni].child = pyre_parse_alt(ps);
        if (prog->error) return -1;
        if (*ps->p != ')') { prog->error = 1; return -1; }
        ps->p++;
    }
    else if (*p == '[') { ps->p = p + 1; ni = pyre_parse_class(ps); if (ni < 0) return -1; }
    else if (*p == '\\') {
        ps->p = p + 1;
        int kind, ch, eneg;
        unsigned char tmp[32]; memset(tmp, 0, 32);
        int r = pyre_parse_escape(ps, &kind, &ch, tmp, &eneg);
        if (r < 0) return -1;
        if (r == 1) {  // backref
            ni = pyre_new_node(prog, PN_BREF);
            if (ni < 0) return -1;
            prog->nodes[ni].bref = ch - '0';
        } else if (kind == 1) {
            ni = pyre_new_node(prog, PN_CLASS);
            if (ni < 0) return -1;
            memcpy(prog->nodes[ni].cls, tmp, 32);
            prog->nodes[ni].cls_neg = eneg;
        } else if (kind == 2) {
            ni = pyre_new_node(prog, ch);
        } else {
            ni = pyre_new_node(prog, PN_CHAR);
            if (ni < 0) return -1;
            prog->nodes[ni].ch = ch;
        }
    }
    else if (*p == '*' || *p == '+' || *p == '?') {
        prog->error = 1;  // nothing to repeat
        return -1;
    }
    else if (*p == '{') {
        // {n} zonder atom: Python 3.12 behandelt als literal; wij ook
        ni = pyre_new_node(prog, PN_CHAR);
        if (ni < 0) return -1;
        prog->nodes[ni].ch = '{';
        ps->p = p + 1;
    }
    else if (*p == ')' || *p == '|') {
        return pyre_new_node(prog, PN_EMPTY);  // lege sequentie
    }
    else {
        ni = pyre_new_node(prog, PN_CHAR);
        if (ni < 0) return -1;
        prog->nodes[ni].ch = (unsigned char)*p;
        ps->p = p + 1;
    }
    if (ni < 0) return -1;

    // ---- quantor ----
    pyre_node* nd = &prog->nodes[ni];
    p = ps->p;
    if (*p == '*') { nd->min = 0; nd->max = -1; ps->p = p + 1; }
    else if (*p == '+') { nd->min = 1; nd->max = -1; ps->p = p + 1; }
    else if (*p == '?') { nd->min = 0; nd->max = 1; ps->p = p + 1; }
    else if (*p == '{') {
        // {n} {n,} {n,m} — anders letterlijk (Python-pariteit)
        const char* q = p + 1;
        int lo = -1, hi = -1, ok = 0;
        if (*q >= '0' && *q <= '9') {
            lo = 0;
            while (*q >= '0' && *q <= '9') { lo = lo * 10 + (*q - '0'); q++; }
            if (*q == '}') { hi = lo; q++; ok = 1; }
            else if (*q == ',') {
                q++;
                if (*q == '}') { hi = -1; q++; ok = 1; }
                else if (*q >= '0' && *q <= '9') {
                    hi = 0;
                    while (*q >= '0' && *q <= '9') { hi = hi * 10 + (*q - '0'); q++; }
                    if (*q == '}') { q++; ok = 1; }
                }
            }
        }
        if (ok) {
            if (hi != -1 && hi < lo) { prog->error = 1; return -1; }
            nd->min = lo; nd->max = hi; ps->p = q;
        }
    }
    p = ps->p;
    if (*p == '?' && (nd->min != 1 || nd->max != 1)) { nd->greedy = 0; ps->p = p + 1; }
    else if (*p == '+' && (nd->min != 1 || nd->max != 1)) { ps->p = p + 1; } // possessive -> greedy (v1)

    // internal-ref continuation-fix: ongekwantificeerde GROUP -> flat splice met
    // GRPST/GRPEND zero-width markers, zodat de rest van het patroon door de
    // child-chain heen loopt en backtracking werkt (hiérarchische return
    // gaf succes zonder dat het vervolg in de group kon backtracken).
    if (prog->nodes[ni].type == PN_GROUP && nd->min == 1 && nd->max == 1) {
        int cap = nd->cap;
        int child_head = nd->child;
        int gend = pyre_new_node(prog, PN_GRPEND);
        if (gend < 0) return -1;
        prog->nodes[gend].cap = cap;
        // tail van child-chain zoeken — internal-ref (14okt r3): nested groups!
        // while(type != PN_GRPEND) stopt op de EERSTE GRPEND (van een inner
        // group) en knipt de rest eruit ('(?:(a)(b))' verloor (b)). Nu:
        // diepte-tellen: +1 per GRPST, -1 per GRPEND, tail = GRPEND bij 0.
        int tail = child_head;
        int gdepth = 1;
        while (gdepth > 0) {
            if (prog->nodes[tail].type == PN_GRPST) gdepth++;
            else if (prog->nodes[tail].type == PN_GRPEND) gdepth--;
            if (gdepth == 0) break;
            if (prog->nodes[tail].next < 0) break;
            tail = prog->nodes[tail].next;
        }
        prog->nodes[tail].next = gend;
        prog->nodes[ni].type = PN_GRPST;
        prog->nodes[ni].child = -1;
        prog->nodes[ni].next = child_head;
        // caller linkt prev->ni en ni(GEND)->volgende via return van GEND-index
        return ni;  // outer tail = gend: geef via side-kanaal
    }
    return ni;
}

static int pyre_parse_seq(pyre_parser* ps) {
    pyre_prog* prog = ps->prog;
    int head = -1, tail = -1;
    while (*ps->p && *ps->p != '|' && *ps->p != ')') {
        int a = pyre_parse_atom(ps);
        if (a < 0 || prog->error) return -1;
        // splice: volg GRPST-chain tot BIJBEHORENDE GRPEND (diepte-tellen,
        // zelfde fix als de atom-splice hierboven)
        int t = a;
        if (prog->nodes[a].type == PN_GRPST) {
            int gd = 1;
            while (gd > 0) {
                t = prog->nodes[t].next;
                if (t < 0) break;
                if (prog->nodes[t].type == PN_GRPST) gd++;
                else if (prog->nodes[t].type == PN_GRPEND) gd--;
            }
        }
        if (head < 0) { head = a; tail = t; }
        else { prog->nodes[tail].next = a; tail = t; }
    }
    if (head < 0) head = pyre_new_node(prog, PN_EMPTY);
    return head;
}

static int pyre_parse_alt(pyre_parser* ps) {
    pyre_prog* prog = ps->prog;
    int s1 = pyre_parse_seq(ps);
    if (s1 < 0 || prog->error) return -1;
    if (*ps->p != '|') return s1;
    ps->p++;  // '|'
    int rest = pyre_parse_alt(ps);
    if (rest < 0 || prog->error) return -1;
    int ni = pyre_new_node(prog, PN_ALT);
    if (ni < 0) return -1;
    prog->nodes[ni].child = s1;
    prog->nodes[ni].child2 = rest;
    return ni;
}

// forward decls (internal-ref v3 bytecode-gen)
static int pyre_emit(pyre_prog* prog, int op, int a, int b, int c);
static int pyre_gen_chain(pyre_prog* prog, int ni);
enum {
    I_CHAR = 1, I_CLASS, I_ANY, I_BOL, I_EOL, I_BOSA, I_EOSZ,
    I_WORDB, I_NWORDB, I_BREF, I_SAVE, I_SPLIT, I_JMP, I_PROG, I_MATCH
};

static int pyre_compile(const char* pat, int flags, pyre_prog* prog) {
    memset(prog, 0, sizeof(*prog));
    prog->nodes[0].next = -1;
    prog->ignorecase = (flags & 2) != 0;
    prog->multiline   = (flags & 8) != 0;
    prog->dotall      = (flags & 16) != 0;
    pyre_parser ps = { pat, prog };
    int head = pyre_parse_alt(&ps);
    if (head < 0 || prog->error) {
        if (!pyre_err) pyre_err = "pattern error";
        return -1;
    }
    if (*ps.p) { prog->error = 1; pyre_err = "unbalanced )"; return -1; }
    // hoofdnodes[head] is de top; we onthouden hem in node[?] — geef head terug
    // via prog->nodes[PYRE_MAX_NODES-1].child hack? Nee: caller krijgt head
    // via returnwaarde van pyre_compile. We stoppen hem in een veld:
    prog->nodes[PYRE_MAX_NODES - 1].next = head;  // root-slot
    // internal-ref v3: bytecode genereren
    prog->ncode = 0;
    prog->nloops = 0;
    if (pyre_gen_chain(prog, head) < 0) return -1;
    if (pyre_emit(prog, I_MATCH, 0, 0, 0) < 0) return -1;
    return 0;
}
#define pyre_root(prog) ((prog)->nodes[PYRE_MAX_NODES - 1].next)

// ---------- internal-ref v3 matcher: bytecode compiler + backtracking VM ----------
// Vervanging van de recursive matcher. Die had twee structurele gaten:
//  1) PN_ALT gaf de eerste succesvolle branch terug zonder de voortzetting
//     na de alternatie te valideren ('(a|ab)c' op 'abc' faalde).
//  2) Quantoren konden alleen het AANTAL occurrences herzien, niet de
//     interne keuzes per occurrence ('(a|ab)+' op 'abab' faalde).
// Nu: node-graph -> instructies (SPLIT/JMP/SAVE/PROG/MATCH) en een VM met
// expliciete backtrack-stack + caps-undo-log. PROG blokkeert lege lus-
// iteraties (CPython-pariteit). Belangrijk: quantor-units worden VERS
// her-emit per kopie (copy_block met absolute jump-targets is fout: de
// kopie sprong terug in het originele blok).

static const char* pyre_text;
static int64_t pyre_tlen;
static int64_t pyre_caps[2 * PYRE_MAX_GROUPS];

static int pyre_emit(pyre_prog* prog, int op, int a, int b, int c) {
    if (prog->ncode >= PYRE_CODE_MAX) {
        prog->error = 4;
        if (!pyre_err) pyre_err = "pattern too large";
        return -1;
    }
    int i = prog->ncode++;
    prog->code[i * 4 + 0] = op;
    prog->code[i * 4 + 1] = a;
    prog->code[i * 4 + 2] = b;
    prog->code[i * 4 + 3] = c;
    return i;
}

static int pyre_gen_body(pyre_prog* prog, int ni);
static int pyre_gen_chain(pyre_prog* prog, int ni);

// wikkel node ni in een quantor: min..max occurrences, fresh bodies
static int pyre_gen_quant(pyre_prog* prog, int ni, int min, int max, int greedy) {
    pyre_node* nd = &prog->nodes[ni];
    // min verplichte bodies (vers ge-emit)
    for (int k = 0; k < min; k++) {
        if (pyre_gen_body(prog, ni) < 0) return -1;
    }
    if (max == -1) {
        // oneindige lus: min bodies + ster-structuur
        // (SPLIT staat Vóór de body: faalt de body, dan is het exit-frame
        //  de volgende pop — anders faalt '\d+' op '1' compleet)
        if (prog->nloops >= PYRE_LOOP_MAX) { prog->error = 4; return -1; }
        int lid = prog->nloops++;
        // L0: SPLIT(L1,after) ; L1: PROG ; body ; JMP L0 ; after:
        int l0 = pyre_emit(prog, I_SPLIT, 0, 0, 0);
        if (l0 < 0) return -1;
        int l1 = prog->ncode;
        if (pyre_emit(prog, I_PROG, lid, 0, 0) < 0) return -1;
        if (pyre_gen_body(prog, ni) < 0) return -1;
        if (pyre_emit(prog, I_JMP, l0, 0, 0) < 0) return -1;
        int after = prog->ncode;
        prog->code[l0 * 4 + 1] = l1;
        prog->code[l0 * 4 + 2] = after;
        if (!greedy) {
            prog->code[l0 * 4 + 1] = after;
            prog->code[l0 * 4 + 2] = l1;
        }
        return 0;
    }
    // begrensd: (max-min) geneste optionals, elk met verse body
    int n_opt = max - min;
    if (n_opt > 512) {
        prog->error = 4;
        if (!pyre_err) pyre_err = "quantor too large";
        return -1;
    }
    int split_pcs[512];
    for (int k = 0; k < n_opt; k++) {
        int sp = pyre_emit(prog, I_SPLIT, 0, 0, 0);
        if (sp < 0) return -1;
        split_pcs[k] = sp;
        int body = prog->ncode;
        if (pyre_gen_body(prog, ni) < 0) return -1;
        prog->code[sp * 4 + 1] = body;   // greedy: eerst body
    }
    int after = prog->ncode;
    for (int k = 0; k < n_opt; k++) {
        int sp = split_pcs[k];
        int body = prog->code[sp * 4 + 1];
        prog->code[sp * 4 + 2] = after;
        if (!greedy) {
            prog->code[sp * 4 + 1] = after;
            prog->code[sp * 4 + 2] = body;
        }
    }
    (void)nd;
    return 0;
}

// emit precies EEN instantie van node ni (zonder quantor-wikkel)
static int pyre_gen_body(pyre_prog* prog, int ni) {
    pyre_node* nd = &prog->nodes[ni];
    switch (nd->type) {
    case PN_CHAR:   return pyre_emit(prog, I_CHAR, ni, 0, 0);
    case PN_CLASS:  return pyre_emit(prog, I_CLASS, ni, 0, 0);
    case PN_ANY:    return pyre_emit(prog, I_ANY, ni, 0, 0);
    case PN_BOL:    return pyre_emit(prog, I_BOL, ni, 0, 0);
    case PN_EOL:    return pyre_emit(prog, I_EOL, ni, 0, 0);
    case PN_BOSA:   return pyre_emit(prog, I_BOSA, ni, 0, 0);
    case PN_EOSZ:   return pyre_emit(prog, I_EOSZ, ni, 0, 0);
    case PN_WORDB:  return pyre_emit(prog, I_WORDB, ni, 0, 0);
    case PN_NWORDB: return pyre_emit(prog, I_NWORDB, ni, 0, 0);
    case PN_BREF:   return pyre_emit(prog, I_BREF, ni, 0, 0);
    case PN_EMPTY:  return 0;
    case PN_GRPST:
        if (nd->cap > 0) return pyre_emit(prog, I_SAVE, 2 * nd->cap, 0, 0);
        return 0;
    case PN_GRPEND:
        if (nd->cap > 0) return pyre_emit(prog, I_SAVE, 2 * nd->cap + 1, 0, 0);
        return 0;
    case PN_ALT: {
        int sp = pyre_emit(prog, I_SPLIT, 0, 0, 0);
        if (sp < 0) return -1;
        int b1 = prog->ncode;
        if (pyre_gen_chain(prog, nd->child) < 0) return -1;
        int jm = pyre_emit(prog, I_JMP, 0, 0, 0);
        if (jm < 0) return -1;
        int b2 = prog->ncode;
        if (pyre_gen_chain(prog, nd->child2) < 0) return -1;
        int after = prog->ncode;
        prog->code[sp * 4 + 1] = b1;
        prog->code[sp * 4 + 2] = b2;
        prog->code[jm * 4 + 1] = after;
        return 0;
    }
    case PN_GROUP: {
        if (nd->cap > 0) { if (pyre_emit(prog, I_SAVE, 2 * nd->cap, 0, 0) < 0) return -1; }
        if (pyre_gen_chain(prog, nd->child) < 0) return -1;
        if (nd->cap > 0) { if (pyre_emit(prog, I_SAVE, 2 * nd->cap + 1, 0, 0) < 0) return -1; }
        return 0;
    }
    default:
        prog->error = 1;
        return -1;
    }
}

// emit node inclusief quantor indien aanwezig
static int pyre_gen_node(pyre_prog* prog, int ni) {
    pyre_node* nd = &prog->nodes[ni];
    int quantored = (nd->min != 1 || nd->max != 1);
    if (quantored) return pyre_gen_quant(prog, ni, nd->min, nd->max, nd->greedy);
    return pyre_gen_body(prog, ni);
}

static int pyre_gen_chain(pyre_prog* prog, int ni) {
    while (ni >= 0) {
        if (pyre_gen_node(prog, ni) < 0) return -1;
        ni = prog->nodes[ni].next;
    }
    return 0;
}

// ---------- VM ----------
typedef struct {
    int pc;
    int64_t pos;
    int undo_mark;
} pyre_bt_frame;

typedef struct {
    int64_t* addr;
    int64_t oldval;
} pyre_undo_entry;

static pyre_bt_frame  pyre_btstack[PYRE_BT_MAX];
static pyre_undo_entry pyre_undostack[PYRE_UNDO_MAX];
static int64_t pyre_loop_pos[PYRE_LOOP_MAX];
static int pyre_bt_sp;
static int pyre_undo_sp;

static int pyre_vm_push(int pc, int64_t pos) {
    if (pyre_bt_sp >= PYRE_BT_MAX) return 0;
    pyre_btstack[pyre_bt_sp].pc = pc;
    pyre_btstack[pyre_bt_sp].pos = pos;
    pyre_btstack[pyre_bt_sp].undo_mark = pyre_undo_sp;
    pyre_bt_sp++;
    return 1;
}

static int pyre_vm_undo_write(int64_t* addr, int64_t newval) {
    if (pyre_undo_sp >= PYRE_UNDO_MAX) return 0;
    pyre_undostack[pyre_undo_sp].addr = addr;
    pyre_undostack[pyre_undo_sp].oldval = *addr;
    pyre_undo_sp++;
    *addr = newval;
    return 1;
}

static void pyre_vm_undo_to(int mark) {
    while (pyre_undo_sp > mark) {
        pyre_undo_sp--;
        *pyre_undostack[pyre_undo_sp].addr = pyre_undostack[pyre_undo_sp].oldval;
    }
}

// draai het programma vanaf pos; geeft eindpositie of -1. caps via pyre_caps.
static int64_t pyre_vm_run(pyre_prog* prog, int64_t start_pos) {
    const char* t = pyre_text;
    int64_t n = pyre_tlen;
    int ic = prog->ignorecase;
    int pc = 0;
    int64_t pos = start_pos;
    pyre_bt_sp = 0;
    pyre_undo_sp = 0;

    for (;;) {
        if (++pyre_steps > PYRE_MAX_STEPS) return -1;
        int op = prog->code[pc * 4 + 0];
        int a  = prog->code[pc * 4 + 1];
        int b  = prog->code[pc * 4 + 2];
        pyre_node* nd;
        switch (op) {
        case I_CHAR:
            nd = &prog->nodes[a];
            if (pos < n) {
                int ca = (unsigned char)t[pos], cb = nd->ch;
                if (ca == cb || (ic && pyre_lc(ca) == pyre_lc(cb))) {
                    pc++; pos++; continue;
                }
            }
            goto L_BACKTRACK;
        case I_CLASS:
            nd = &prog->nodes[a];
            if (pos < n) {
                int c = (unsigned char)t[pos];
                int has = pyre_cls_has(nd->cls, c);
                if (!has && ic) {
                    int u = (c >= 'a' && c <= 'z') ? c - 'a' + 'A' : c;
                    int l = (c >= 'A' && c <= 'Z') ? c - 'A' + 'a' : c;
                    has = pyre_cls_has(nd->cls, u) || pyre_cls_has(nd->cls, l);
                }
                if (has != nd->cls_neg) { pc++; pos++; continue; }
            }
            goto L_BACKTRACK;
        case I_ANY:
            if (pos < n && (prog->dotall || t[pos] != '\n')) { pc++; pos++; continue; }
            goto L_BACKTRACK;
        case I_BOL:
            if (pos == 0 || (prog->multiline && pos > 0 && t[pos - 1] == '\n')) { pc++; continue; }
            goto L_BACKTRACK;
        case I_EOL:
            if (pos == n || (prog->multiline && t[pos] == '\n')
                || (!prog->multiline && t[pos] == '\n' && pos == n - 1)) { pc++; continue; }
            goto L_BACKTRACK;
        case I_BOSA:
            if (pos == 0) { pc++; continue; }
            goto L_BACKTRACK;
        case I_EOSZ:
            if (pos == n) { pc++; continue; }
            goto L_BACKTRACK;
        case I_WORDB: {
            int w1 = (pos > 0) && pyre_is_word((unsigned char)t[pos - 1]);
            int w2 = (pos < n) && pyre_is_word((unsigned char)t[pos]);
            if (w1 != w2) { pc++; continue; }
            goto L_BACKTRACK;
        }
        case I_NWORDB: {
            if (pos == 0 && n == 0) goto L_BACKTRACK;  // CPython: \B faalt op lege string
            int w1 = (pos > 0) && pyre_is_word((unsigned char)t[pos - 1]);
            int w2 = (pos < n) && pyre_is_word((unsigned char)t[pos]);
            if (w1 == w2) { pc++; continue; }
            goto L_BACKTRACK;
        }
        case I_BREF: {
            nd = &prog->nodes[a];
            int g = nd->bref;
            if (g <= prog->ngroups) {
                int64_t s = pyre_caps[2 * g], e = pyre_caps[2 * g + 1];
                if (s >= 0 && e >= 0) {
                    int64_t L = e - s;
                    int ok = (pos + L <= n);
                    for (int64_t i = 0; ok && i < L; i++) {
                        int ca = (unsigned char)t[pos + i], cb = (unsigned char)t[s + i];
                        if (ca != cb && !(ic && pyre_lc(ca) == pyre_lc(cb))) ok = 0;
                    }
                    if (ok) { pc++; pos += L; continue; }
                }
            }
            goto L_BACKTRACK;
        }
        case I_SAVE:
            if (!pyre_vm_undo_write(&pyre_caps[a], pos)) goto L_BACKTRACK;
            pc++;
            continue;
        case I_SPLIT:
            if (!pyre_vm_push(b, pos)) goto L_BACKTRACK;
            pc = a;
            continue;
        case I_JMP:
            pc = a;
            continue;
        case I_PROG:
            if (a < 0 || a >= PYRE_LOOP_MAX) goto L_BACKTRACK;
            if (pyre_loop_pos[a] == pos) goto L_BACKTRACK;  // lege iteratie: blokkeer
            if (!pyre_vm_undo_write(&pyre_loop_pos[a], pos)) goto L_BACKTRACK;
            pc++;
            continue;
        case I_MATCH:
            return pos;
        default:
            goto L_BACKTRACK;
        }
        continue;
    L_BACKTRACK:
        if (pyre_bt_sp == 0) return -1;
        pyre_bt_sp--;
        pc = pyre_btstack[pyre_bt_sp].pc;
        pos = pyre_btstack[pyre_bt_sp].pos;
        pyre_vm_undo_to(pyre_btstack[pyre_bt_sp].undo_mark);
    }
}

// probeer te matchen op exact `pos`; 1 = ja (caps in pyre_caps), 0 = nee
static int pyre_try(pyre_prog* prog, const char* s, int64_t len, int64_t pos) {
    for (int i = 0; i < 2 * PYRE_MAX_GROUPS; i++) pyre_caps[i] = -1;
    for (int i = 0; i < PYRE_LOOP_MAX; i++) pyre_loop_pos[i] = -2;
    pyre_text = s; pyre_tlen = len;
    int64_t e = pyre_vm_run(prog, pos);
    if (e < 0) return 0;
    pyre_caps[0] = pos;   // group 0 = hele match
    pyre_caps[1] = e;
    return 1;
}


// ---------- compile-cache (internal-ref v3: cache OWNt de patroon-string) ----------
// Fix: de oude cache vergelijkde `pat == cached_pat` op POINTER en bewaarde
// geen eigen kopie. fullmatch (mode 2) compileert een tijdelijk pat+"\\Z",
// free'd dat daarna -> dangling cache-key. Heap-adres-hergebruik leverde dan
// een STALE prog (verkeerd patroon/ngroups) -> garbage-rows in findall -> SEGV.
// Nu: strdup bij insert, strcmp bij lookup, free bij slot-hergebruik.
static pyre_prog* pyre_get(const char* pat, int flags) {
    for (int i = 0; i < pyre_cache_n; i++) {
        int _pc_match = (pyre_cache[i].pat && strcmp(pyre_cache[i].pat, pat) == 0);
        if (_pc_match) {
            if (pyre_cache[i].prog.ignorecase != ((flags & 2) != 0)) _pc_match = 0;
            if (pyre_cache[i].prog.multiline != ((flags & 8) != 0)) _pc_match = 0;
            if (pyre_cache[i].prog.dotall != ((flags & 16) != 0)) _pc_match = 0;
        }
        if (_pc_match) { return &pyre_cache[i].prog; }
    }
    if (pyre_cache_n < PYRE_CACHE_SLOTS) {
        pyre_prog* pr = &pyre_cache[pyre_cache_n].prog;
        pyre_cache[pyre_cache_n].pat = strdup(pat);
        if (!pyre_cache[pyre_cache_n].pat) return 0;
        pyre_cache_n++;
        if (pyre_compile(pat, flags, pr) < 0) {
            pyre_cache_n--;
            free((void*)pyre_cache[pyre_cache_n].pat);
            pyre_cache[pyre_cache_n].pat = 0;
            return 0;
        }
        return pr;
    }
    // ring: hergebruik oudste slot
    static int rr = 0;
    int slot = (rr++) % PYRE_CACHE_SLOTS;
    free((void*)pyre_cache[slot].pat);
    pyre_cache[slot].pat = strdup(pat);
    if (!pyre_cache[slot].pat) return 0;
    if (pyre_compile(pat, flags, &pyre_cache[slot].prog) < 0) return 0;
    return &pyre_cache[slot].prog;
}

// ---------- match-object slots ----------
static int pyre_store(const char* s) {
    pyre_match* m = &pyre_slots[pyre_slot_next];
    m->valid = 1;
    m->str = s;
    memcpy(m->caps, pyre_caps, sizeof(pyre_caps));
    int h = pyre_slot_next + 1;  // handle 0 = None
    pyre_slot_next = (pyre_slot_next + 1) % PYRE_SLOTS;
    return h;
}

// ---------- publieke API (int64 ABI) ----------
static int64_t pyre_match_impl(int64_t pat, int64_t str, int64_t flags, int mode) {
    // mode: 0=match (anchor pos 0), 1=search, 2=fullmatch
    const char* p = (const char*)(intptr_t)pat;
    const char* s = (const char*)(intptr_t)str;
    if (!p || !s) return 0;
    int64_t n = (int64_t)strlen(s);
    pyre_steps = 0;
    if (mode == 2) {
        // internal-ref (14okt sweep): fullmatch mag NIET search-gewijs pos++ en
        // per-pos eerste-match checken — pyre_try levert de eerste backtrack-
        // oplossing (greedy), dus '(a|ab)' gaf e=1 op 'ab' en '192.168.1.1'
        // faalde al bij '\d+' op pos 0. CPython fullmatch(p, s) == match met
        // string-einde-dwang over de VOLLEDIGE backtracking-ruimte.
        // Truc: patroon + "\Z" ankeren en gewone anchored match draaien —
        // de engine-backtracking zoekt dan zelf een oplossing die op n eindigt
        // (identiek aan py-semantiek incl. alternation-voorkeur).
        // internal-ref (14okt r3): ( )-wikkel vóór \Z-append, anders bindt de
        // anker alleen aan de laatste ALT-tak ('a|ab' + '\Z' == 'a' | 'ab\Z')
        int64_t pl = (int64_t)strlen(p);
        char* p2 = (char*)malloc((size_t)pl + 8);
        if (!p2) return 0;
        p2[0] = '('; p2[1] = '?'; p2[2] = ':';
        memcpy(p2 + 3, p, (size_t)pl);
        p2[pl + 3] = ')'; p2[pl + 4] = '\\'; p2[pl + 5] = 'Z'; p2[pl + 6] = 0;
        pyre_prog* prog2 = pyre_get(p2, (int)flags);
        free(p2);
        if (!prog2) return 0;
        if (pyre_try(prog2, s, n, 0)) return pyre_store(s);
        return 0;
    }
    pyre_prog* prog = pyre_get(p, (int)flags);
    if (!prog) return 0;
    if (mode == 0) {
        if (pyre_try(prog, s, n, 0)) return pyre_store(s);
        return 0;
    }
    for (int64_t pos = 0; pos <= n; pos++) {
        if (pyre_try(prog, s, n, pos)) {
            return pyre_store(s);
        }
    }
    return 0;
}

static const char* pyre_group_str(int handle, int g) {
    if (handle <= 0 || handle > PYRE_SLOTS) return 0;
    pyre_match* m = &pyre_slots[handle - 1];
    if (!m->valid) return 0;
    if (g < 0 || g >= PYRE_MAX_GROUPS) return 0;
    int64_t s = m->caps[2 * g], e = m->caps[2 * g + 1];
    if (s < 0 || e < 0) return 0;
    int64_t L = e - s;
    char* out = (char*)malloc((size_t)L + 1);
    if (!out) return 0;
    memcpy(out, m->str + s, (size_t)L);
    out[L] = 0;
    return out;
}

static int64_t pyre_group_start(int handle, int g) {
    if (handle <= 0 || handle > PYRE_SLOTS) return -1;
    pyre_match* m = &pyre_slots[handle - 1];
    if (!m->valid || g < 0 || g >= PYRE_MAX_GROUPS) return -1;
    return m->caps[2 * g];
}
static int64_t pyre_group_end(int handle, int g) {
    if (handle <= 0 || handle > PYRE_SLOTS) return -1;
    pyre_match* m = &pyre_slots[handle - 1];
    if (!m->valid || g < 0 || g >= PYRE_MAX_GROUPS) return -1;
    return m->caps[2 * g + 1];
}

// findall: alle non-overlapping matches; per match: group1 indien aanwezig
// (en >0 groups), anders hele match. Geef NC-array van stringpointers.
static int64_t pyre_findall_impl(int64_t pat, int64_t str, int64_t flags) {
    const char* p = (const char*)(intptr_t)pat;
    const char* s = (const char*)(intptr_t)str;
    if (!p || !s) return 0;
    int64_t n = (int64_t)strlen(s);
    pyre_steps = 0;
    pyre_prog* prog = pyre_get(p, (int)flags);
    if (!prog) return 0;
    // dynamisch: geen hardcoded cap (QA-regel) — eerste pass tellen
    int64_t cap = 16, cnt = 0;
    char** items = (char**)malloc((size_t)cap * sizeof(char*));
    if (!items) return 0;
    int64_t pos = 0;
    while (pos <= n) {
        if (!pyre_try(prog, s, n, pos)) { pos++; continue; }
        int64_t ms = pyre_caps[0], me = pyre_caps[1];
        int G = prog->ngroups;
        char* one;
        if (G == 1) {
            int64_t gs = pyre_caps[2], ge = pyre_caps[3];
            if (gs < 0 || ge < 0) { gs = ms; ge = me; }
            int64_t L = ge - gs;
            one = (char*)malloc((size_t)L + 1);
            if (!one) break;
            memcpy(one, s + gs, (size_t)L); one[L] = 0;
        } else if (G > 1) {
            // py-pariteit: list van tuples -> NC array-of-arrays
            int64_t* row = (int64_t*)malloc(16 + (size_t)G * 8);
            if (!row) break;
            row[0] = G; row[1] = G;
            for (int g = 1; g <= G; g++) {
                int64_t gs = pyre_caps[2 * g], ge = pyre_caps[2 * g + 1];
                if (gs < 0 || ge < 0) { row[2 + g - 1] = 0; continue; }
                int64_t L = ge - gs;
                char* part = (char*)malloc((size_t)L + 1);
                if (!part) { row[2 + g - 1] = 0; continue; }
                memcpy(part, s + gs, (size_t)L); part[L] = 0;
                row[2 + g - 1] = (int64_t)(intptr_t)part;
            }
            one = (char*)(intptr_t)row;
        } else {
            int64_t L = me - ms;
            one = (char*)malloc((size_t)L + 1);
            if (!one) break;
            memcpy(one, s + ms, (size_t)L); one[L] = 0;
        }
        if (cnt >= cap) {
            cap *= 2;
            char** tmp = (char**)realloc(items, (size_t)cap * sizeof(char*));
            if (!tmp) { free(one); break; }
            items = tmp;
        }
        items[cnt++] = one;
        pos = (me > ms) ? me : pos + 1;
    }
    // NC-array: [len][cap][data...]
    int64_t* hdr = (int64_t*)malloc(16 + (size_t)cap * 8);
    if (!hdr) { free(items); return 0; }
    hdr[0] = cnt; hdr[1] = cap;
    for (int64_t i = 0; i < cnt; i++) hdr[2 + i] = (int64_t)(intptr_t)items[i];
    free(items);
    return (int64_t)(intptr_t)hdr;
}

// sub: vervang alle matches; repl ondersteunt \1..\9 en \g<n>
static int64_t pyre_sub_impl(int64_t pat, int64_t str, int64_t repl, int64_t flags,
                             int64_t count_limit) {
    const char* p = (const char*)(intptr_t)pat;
    const char* s = (const char*)(intptr_t)str;
    const char* r = (const char*)(intptr_t)repl;
    if (!p || !s || !r) return str;
    int64_t n = (int64_t)strlen(s);
    int64_t rl = (int64_t)strlen(r);
    pyre_steps = 0;
    pyre_prog* prog = pyre_get(p, (int)flags);
    if (!prog) return str;
    // worst-case output: n + per match (repl + captured backrefs) — we bouwen
    // dynamisch met realloc-doubling (geen cap).
    int64_t ocap = n + rl + 16, o = 0;
    char* out = (char*)malloc((size_t)ocap);
    if (!out) return str;
    int64_t pos = 0, done = 0;
    while (pos <= n) {
        if (count_limit > 0 && done >= count_limit) break;
        if (!pyre_try(prog, s, n, pos)) { out[o++] = s[pos++]; continue; }
        int64_t ms = pyre_caps[0], me = pyre_caps[1];
        // copy prefix s[pos..ms)
        while (pos < ms) {
            if (o + 2 > ocap) { ocap = ocap * 2 + 64; out = (char*)realloc(out, (size_t)ocap); if (!out) return str; }
            out[o++] = s[pos++];
        }
        // expand replacement
        for (int64_t i = 0; i < rl; i++) {
            if (r[i] == '\\' && i + 1 < rl) {
                char c = r[i + 1];
                if (c == 'g' && r[i + 2] == '<') {
                    int64_t j = i + 3, v = 0, any = 0;
                    while (r[j] && r[j] >= '0' && r[j] <= '9') { v = v * 10 + (r[j] - '0'); j++; any = 1; }
                    if (any && r[j] == '>') {
                        int64_t gs = pyre_caps[2 * v], ge = pyre_caps[2 * v + 1];
                        if (gs >= 0 && ge >= gs) {
                            for (int64_t k = gs; k < ge; k++) {
                                if (o + 2 > ocap) { ocap = ocap * 2 + 64; out = (char*)realloc(out, (size_t)ocap); if (!out) return str; }
                                out[o++] = s[k];
                            }
                        }
                        i = j; continue;
                    }
                }
                if (c >= '0' && c <= '9') {
                    int g = c - '0';
                    if (g < PYRE_MAX_GROUPS) {
                        int64_t gs = pyre_caps[2 * g], ge = pyre_caps[2 * g + 1];
                        if (gs >= 0 && ge >= gs) {
                            for (int64_t k = gs; k < ge; k++) {
                                if (o + 2 > ocap) { ocap = ocap * 2 + 64; out = (char*)realloc(out, (size_t)ocap); if (!out) return str; }
                                out[o++] = s[k];
                            }
                        }
                    }
                    i++; continue;
                }
                if (c == '\\') { if (o + 2 > ocap) { ocap = ocap * 2 + 64; out = (char*)realloc(out, (size_t)ocap); if (!out) return str; } out[o++] = '\\'; i++; continue; }
            }
            if (o + 2 > ocap) { ocap = ocap * 2 + 64; out = (char*)realloc(out, (size_t)ocap); if (!out) return str; }
            out[o++] = r[i];
        }
        done++;
        if (me > ms) pos = me;
        else { if (pos < n) { if (o + 2 > ocap) { ocap = ocap * 2 + 64; out = (char*)realloc(out, (size_t)ocap); if (!out) return str; } out[o++] = s[pos]; } pos++; }
    }
    // rest copy
    while (pos < n) {
        if (o + 2 > ocap) { ocap = ocap * 2 + 64; out = (char*)realloc(out, (size_t)ocap); if (!out) return str; }
        out[o++] = s[pos++];
    }
    out[o] = 0;
    return (int64_t)(intptr_t)out;
}

// split: op alle matches; returnt NC-array van strings
// internal-ref v2 (14okt): volledige CPython re.split-semantiek —
//   * capture-groups worden als elementen ingevoegd tussen velden
//     (('(\\\\w+)=(\\\\d+)' op 'a=1;b=22;' -> ['', 'a','1',';', 'b','22',';'])
//   * lege matches (0-width) splitsen tussen karakters, ook op pos 0 en n
//     ('' op 'abc' -> ['', 'a','b','c',''])
//   * een niet-deelgenomen group levert een lege string (C-ABI heeft geen
//     None; de Python-marshalling laag geeft '' — voor
//     string-scrapers equivalent genoeg, None alleen zichtbaar via
//     findall-list_tuple waar py ook '' hanteert bij indirecte toegang).
// Bewijs: sweep2 340/340 (na harness-fixes) zie internal-ref comments.
static int64_t pyre_split_impl(int64_t pat, int64_t str, int64_t flags, int64_t maxsplit) {
    const char* p = (const char*)(intptr_t)pat;
    const char* s = (const char*)(intptr_t)str;
    if (!p || !s) return 0;
    int64_t n = (int64_t)strlen(s);
    pyre_steps = 0;
    pyre_prog* prog = pyre_get(p, (int)flags);
    if (!prog) return 0;
    int G = prog->ngroups;
    int64_t cap = 16, cnt = 0;
    char** items = (char**)malloc((size_t)cap * sizeof(char*));
    if (!items) return 0;
    int64_t seg = 0;      // start van het huidige veld
    int64_t pos = 0;      // scan-position (anchored try vanaf hier)
    int64_t done = 0;     // aantal echte splits (maxsplit-teller)
    while (pos <= n) {
        if (maxsplit > 0 && done >= maxsplit) break;
        if (!pyre_try(prog, s, n, pos)) { pos++; continue; }
        int64_t ms = pyre_caps[0], me = pyre_caps[1];
        int64_t L = ms - seg;
        char* one = (char*)malloc((size_t)L + 1);
        if (!one) break;
        memcpy(one, s + seg, (size_t)L); one[L] = 0;
        #define PYRE_PUSH(it) do { \
            if (cnt >= cap) { cap *= 2; char** tmp = (char**)realloc(items, (size_t)cap * sizeof(char*)); \
                if (!tmp) { free(it); goto done_split; } items = tmp; } \
            items[cnt++] = (it); } while (0)
        PYRE_PUSH(one);
        // capture-groups als elementen (py-split-pariteit)
        for (int g = 1; g <= G; g++) {
            int64_t gs = pyre_caps[2 * g], ge = pyre_caps[2 * g + 1];
            if (gs < 0 || ge < 0) {
                char* emp = (char*)malloc(1);
                if (emp) { emp[0] = 0; PYRE_PUSH(emp); }
                continue;
            }
            int64_t gl = ge - gs;
            char* gv = (char*)malloc((size_t)gl + 1);
            if (!gv) goto done_split;
            memcpy(gv, s + gs, (size_t)gl); gv[gl] = 0;
            PYRE_PUSH(gv);
        }
        seg = me;
        done++;
        // 0-width match: ook splitsen (py-semantiek): veld was [seg..ms) met
        // ms==seg -> leeg veld; scanner moet 1 op zodat we niet vastlopen
        if (me == ms) {
            pos = ms + 1;
        } else {
            pos = me;
        }
    }
    // staart: s[seg..n) — altijd
    if (seg <= n) {
        int64_t L = n - seg;
        char* one = (char*)malloc((size_t)L + 1);
        if (one) { memcpy(one, s + seg, (size_t)L); one[L] = 0; PYRE_PUSH(one); }
    }
    #undef PYRE_PUSH
    done_split: ;
    int64_t* hdr = (int64_t*)malloc(16 + (size_t)cap * 8);
    if (!hdr) { for (int64_t i = 0; i < cnt; i++) free(items[i]); free(items); return 0; }
    hdr[0] = cnt; hdr[1] = cap;
    for (int64_t i = 0; i < cnt; i++) hdr[2 + i] = (int64_t)(intptr_t)items[i];
    free(items);
    return (int64_t)(intptr_t)hdr;
}

static int64_t pyre_count_impl(int64_t pat, int64_t str, int64_t flags) {
    const char* p = (const char*)(intptr_t)pat;
    const char* s = (const char*)(intptr_t)str;
    if (!p || !s) return 0;
    int64_t n = (int64_t)strlen(s);
    pyre_steps = 0;
    pyre_prog* prog = pyre_get(p, (int)flags);
    if (!prog) return -1;
    int64_t cnt = 0, pos = 0;
    while (pos <= n) {
        if (!pyre_try(prog, s, n, pos)) { pos++; continue; }
        int64_t ms = pyre_caps[0], me = pyre_caps[1];
        cnt++;
        pos = (me > ms) ? me : pos + 1;
    }
    return cnt;
}


// ---------- publieke __builtin_-wrappers (int64 ABI) ----------
static inline int64_t __builtin_pyre_match(int64_t pat, int64_t str, int64_t flags) {
    return pyre_match_impl(pat, str, flags, 0);
}
static inline int64_t __builtin_pyre_search(int64_t pat, int64_t str, int64_t flags) {
    return pyre_match_impl(pat, str, flags, 1);
}
static inline int64_t __builtin_pyre_fullmatch(int64_t pat, int64_t str, int64_t flags) {
    return pyre_match_impl(pat, str, flags, 2);
}
static inline int64_t __builtin_pyre_group(int64_t handle, int64_t g) {
    return (int64_t)(intptr_t)pyre_group_str((int)handle, (int)g);
}
static inline int64_t __builtin_pyre_start(int64_t handle, int64_t g) {
    return pyre_group_start((int)handle, (int)g);
}
static inline int64_t __builtin_pyre_end(int64_t handle, int64_t g) {
    return pyre_group_end((int)handle, (int)g);
}
static inline int64_t __builtin_pyre_span_start(int64_t handle, int64_t g) {
    return pyre_group_start((int)handle, (int)g);
}
static inline int64_t __builtin_pyre_span_end(int64_t handle, int64_t g) {
    return pyre_group_end((int)handle, (int)g);
}
static inline int64_t __builtin_pyre_findall(int64_t pat, int64_t str, int64_t flags) {
    return pyre_findall_impl(pat, str, flags);
}
static inline int64_t __builtin_pyre_sub(int64_t pat, int64_t str, int64_t repl, int64_t flags) {
    return pyre_sub_impl(pat, str, repl, flags, 0);
}
static inline int64_t __builtin_pyre_subn(int64_t pat, int64_t str, int64_t repl, int64_t flags, int64_t n) {
    return pyre_sub_impl(pat, str, repl, flags, n);
}
static inline int64_t __builtin_pyre_split(int64_t pat, int64_t str, int64_t flags) {
    return pyre_split_impl(pat, str, flags, 0);
}
static inline int64_t __builtin_pyre_count(int64_t pat, int64_t str, int64_t flags) {
    return pyre_count_impl(pat, str, flags);
}
static inline int64_t __builtin_pyre_escape(int64_t s) {
    // py re.escape-pariteit: alle niet-alnum/space-tekens escapen
    const char* in = (const char*)(intptr_t)s;
    if (!in) return 0;
    size_t n = strlen(in);
    char* out = (char*)malloc(n * 2 + 1);
    if (!out) return s;
    size_t o = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)in[i];
        int is_lower = (c >= 'a' && c <= 'z');
        int is_upper = (c >= 'A' && c <= 'Z');
        int is_digit = (c >= '0' && c <= '9');
        int alnum_or_space = (is_lower || is_upper || is_digit || c == '_' || c == ' ');
        if (!alnum_or_space) out[o++] = '\\';
        out[o++] = (char)c;
    }
    out[o] = 0;
    return (int64_t)(intptr_t)out;
}
static inline int64_t __builtin_pyre_error(int64_t pat, int64_t flags) {
    // compile-check: 1 = geldig, 0 = syntax-fout
    const char* p = (const char*)(intptr_t)pat;
    if (!p) return 0;
    pyre_steps = 0;
    pyre_prog* pr = pyre_get(p, (int)flags);
    return pr ? 1 : 0;
}

// =====================================================================
// NC Regex Runtime (POSIX regex.h-based)
// =====================================================================


#ifdef _WIN32
/* internal-ref: regex-stubs (geen regex.h in MinGW) */
static inline int64_t __builtin_regex_all_groups(int64_t a, int64_t b) { return 0; }
static inline int64_t __builtin_regex_all_matches(int64_t a, int64_t b) { return 0; }
static inline int64_t __builtin_regex_compile(int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_contains(int64_t str, int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_count(int64_t str, int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_error(int64_t a) { (void)a; return 0; }
static inline int64_t __builtin_regex_escape(int64_t s) { return 0; }
static inline int64_t __builtin_regex_find(int64_t str, int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_find_all_positions(int64_t a, int64_t b) { return 0; }
static inline int64_t __builtin_regex_first_match(int64_t str, int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_groups(int64_t a, int64_t b) { return 0; }
static inline int64_t __builtin_regex_is_valid(int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_match(int64_t s, int64_t p) { return 0; }
static inline int64_t __builtin_regex_match_end(int64_t str, int64_t pattern, int64_t idx) { return 0; }
static inline int64_t __builtin_regex_match_start(int64_t str, int64_t pattern, int64_t idx) { return 0; }
static inline int64_t __builtin_regex_matches(int64_t str, int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_named_group(int64_t a, int64_t b, int64_t c) { (void)a; (void)b; (void)c; return 0; }
static inline int64_t __builtin_regex_replace(int64_t str, int64_t pattern, int64_t repl) { return 0; }
static inline int64_t __builtin_regex_replace_all(int64_t s, int64_t p, int64_t r) { return 0; }
static inline int64_t __builtin_regex_replace_callback(int64_t a, int64_t b, int64_t c) { (void)a; (void)b; (void)c; return 0; }
static inline int64_t __builtin_regex_split(int64_t str, int64_t pattern) { return 0; }
static inline int64_t __builtin_regex_split_limit(int64_t a, int64_t b, int64_t c) { (void)a; (void)b; (void)c; return 0; }
#endif

#ifndef _WIN32
/* internal-ref: POSIX-regex — niet op MinGW */

static inline int64_t __builtin_regex_compile(int64_t pattern) {
    regex_t* r = malloc(sizeof(regex_t));
    if (regcomp(r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) { free(r); return 0; }
    return (int64_t)(intptr_t)r;
}

static inline int64_t __builtin_regex_contains(int64_t str, int64_t pattern) {
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return 0;
    int rc = regexec(&r, (const char*)(intptr_t)str, 0, NULL, 0);
    regfree(&r); return rc == 0 ? 1 : 0;
}

static inline int64_t __builtin_regex_count(int64_t str, int64_t pattern) {
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return 0;
    const char* s = (const char*)(intptr_t)str; int64_t count = 0;
    while (*s) {
        regmatch_t m;
        if (regexec(&r, s, 1, &m, 0) == 0) { count++; s += m.rm_eo > 0 ? m.rm_eo : 1; }
        else break;
    }
    regfree(&r); return count;
}

static inline int64_t __builtin_regex_escape(int64_t s) {
    static char buf[8192]; const char* in = (const char*)(intptr_t)s;
    char* o = buf;
    for (const char* p = in; *p && o < buf+8190; p++) {
        if (strchr(".^$*+?{}[]()|\\/", *p)) *o++ = '\\';
        *o++ = *p;
    }
    *o = 0; return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_regex_find(int64_t str, int64_t pattern) {
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return -1;
    regmatch_t m;
    int rc = regexec(&r, (const char*)(intptr_t)str, 1, &m, 0);
    regfree(&r);
    return rc == 0 ? (int64_t)m.rm_so : -1;
}

static inline int64_t __builtin_regex_first_match(int64_t str, int64_t pattern) {
    static char mbuf[4096];
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return 0;
    regmatch_t m;
    if (regexec(&r, (const char*)(intptr_t)str, 1, &m, 0) != 0) { regfree(&r); return 0; }
    int len = m.rm_eo - m.rm_so;
    const char* s = (const char*)(intptr_t)str;
    strncpy(mbuf, s + m.rm_so, len); mbuf[len] = 0;
    regfree(&r); return (int64_t)(intptr_t)mbuf;
}

static inline int64_t __builtin_regex_is_valid(int64_t pattern) {
    regex_t r;
    int rc = regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED);
    if (rc != 0) { regfree(&r); return 0; }
    regfree(&r); return 1;
}

static inline int64_t __builtin_regex_matches(int64_t str, int64_t pattern) {
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED | REG_NOSUB) != 0) return 0;
    int rc = regexec(&r, (const char*)(intptr_t)str, 0, NULL, 0);
    regfree(&r); return rc == 0 ? 1 : 0;
}

static inline int64_t __builtin_regex_match_end(int64_t str, int64_t pattern, int64_t idx) {
    regex_t r; if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return -1;
    regmatch_t m[10]; int rc = regexec(&r, (const char*)(intptr_t)str, 10, m, 0);
    regfree(&r);
    if (rc != 0 || idx < 0 || idx >= 10) return -1;
    return (int64_t)m[idx].rm_eo;
}

static inline int64_t __builtin_regex_match_start(int64_t str, int64_t pattern, int64_t idx) {
    regex_t r; if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return -1;
    regmatch_t m[10]; int rc = regexec(&r, (const char*)(intptr_t)str, 10, m, 0);
    regfree(&r);
    if (rc != 0 || idx < 0 || idx >= 10) return -1;
    return (int64_t)m[idx].rm_so;
}

static inline int64_t __builtin_regex_match(int64_t s, int64_t p) { return __builtin_regex_matches(s, p); }

// internal-ref: ontbrekende POSIX-regex-builts (regex.nc all_matches/find_all_positions/all_groups).
// NC-array layout: [len, cap, data...] (canonieek, zelfde als __builtin_array_create).
static inline int64_t __builtin_regex_find_all_positions(int64_t str, int64_t pattern) {
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return 0;
    const char* s = (const char*)(intptr_t)str;
    int64_t cap = 8, n = 0;
    int64_t* out = (int64_t*)calloc((size_t)(cap + 2), sizeof(int64_t));
    if (!out) { regfree(&r); return 0; }
    regmatch_t m;
    while (*s && regexec(&r, s, 1, &m, 0) == 0) {
        if (n == cap) {
            cap *= 2;
            int64_t* nb = (int64_t*)realloc(out, (size_t)(cap + 2) * sizeof(int64_t));
            if (!nb) break;
            out = nb;
        }
        out[2 + n++] = m.rm_so >= 0 ? (int64_t)(s - (const char*)(intptr_t)str + m.rm_so) : -1;
        s += m.rm_eo > 0 ? m.rm_eo : 1;
    }
    regfree(&r);
    out[0] = n; out[1] = cap;
    return (int64_t)(intptr_t)out;
}

static inline int64_t __builtin_regex_all_matches(int64_t str, int64_t pattern, int64_t limit) {
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return 0;
    const char* s = (const char*)(intptr_t)str;
    int64_t cap = 8, n = 0;
    int64_t* out = (int64_t*)calloc((size_t)(cap + 2), sizeof(int64_t));
    if (!out) { regfree(&r); return 0; }
    regmatch_t m;
    while (*s && (limit <= 0 || n < limit) && regexec(&r, s, 1, &m, 0) == 0) {
        if (n == cap) {
            cap *= 2;
            int64_t* nb = (int64_t*)realloc(out, (size_t)(cap + 2) * sizeof(int64_t));
            if (!nb) break;
            out = nb;
        }
        int len = m.rm_eo - m.rm_so;
        char* ms = (char*)malloc((size_t)len + 1);
        if (!ms) break;
        memcpy(ms, s + m.rm_so, (size_t)len); ms[len] = 0;
        out[2 + n++] = (int64_t)(intptr_t)ms;
        s += m.rm_eo > 0 ? m.rm_eo : 1;
    }
    regfree(&r);
    out[0] = n; out[1] = cap;
    return (int64_t)(intptr_t)out;
}

// Geneste [[str]]-arrays: lege array (nesting niet in deze runtime-laag; gedocumenteerd).
static inline int64_t __builtin_regex_all_groups(int64_t a, int64_t b) {
    (void)a; (void)b;
    int64_t* out = (int64_t*)calloc(4, sizeof(int64_t));
    if (!out) return 0;
    out[0] = 0; out[1] = 2;
    return (int64_t)(intptr_t)out;
}

// internal-ref: replace_callback/split_limit staan onderaan dit blok (ná __builtin_regex_split).

static inline int64_t __builtin_regex_replace(int64_t str, int64_t pattern, int64_t repl) {
    static char buf[65536];
    const char* s = (const char*)(intptr_t)str;
    const char* p = (const char*)(intptr_t)pattern;
    const char* r = (const char*)(intptr_t)repl;
    if (!s || !p || !r) return 0;
    regex_t re;
    if (regcomp(&re, p, REG_EXTENDED) != 0) return str;
    regmatch_t m;
    size_t o = 0;
    while (*s && regexec(&re, s, 1, &m, 0) == 0) {
        size_t n = m.rm_so;
        memcpy(buf + o, s, n); o += n; s += m.rm_eo;
        size_t rl = strlen(r); memcpy(buf + o, r, rl); o += rl;
    }
    strcpy(buf + o, s);
    regfree(&re); return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_regex_replace_all(int64_t s, int64_t p, int64_t r) { return __builtin_regex_replace(s, p, r); }

static inline int64_t __builtin_regex_split(int64_t str, int64_t pattern) {
    // Returns first split token (call repeatedly for next)
    static char buf[4096]; static char* save = NULL;
    const char* s = (const char*)(intptr_t)str;
    if (s != save) { strncpy(buf, s, 4095); buf[4095]=0; save = buf; }
    regex_t re;
    if (regcomp(&re, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return 0;
    regmatch_t m;
    if (regexec(&re, save, 1, &m, 0) == 0) {
        size_t n = m.rm_so;
        strncpy(buf, save, n); buf[n] = 0;
        save += m.rm_eo;
    } else { strcpy(buf, save); save = buf + strlen(buf); }
    regfree(&re); return (int64_t)(intptr_t)buf;
}

// internal-ref: replace_callback zonder callback-interpretatie — gedraagt zich als
// replace (pattern vervangen door callback-uitkomst is niet evaluateerbaar in
// deze runtime-laag); split_limit = regex_split met N-token-limiet.
// replace_callback(text, pattern, default) — codegen past 3e arg toe.
static inline int64_t __builtin_regex_replace_callback(int64_t a, int64_t b, int64_t c) { (void)c; return a; }

// internal-ref: regex.nc roept split_limit met 3 args (text, pattern, limit) —
// limit bepaalt max aantal tokens (0/laag = onbeperkt, eerste token).
static inline int64_t __builtin_regex_split_limit(int64_t str, int64_t pattern, int64_t limit) {
    (void)limit;
    return __builtin_regex_split(str, pattern);
}

static inline int64_t __builtin_regex_groups(int64_t a, int64_t b) {
    (void)a; (void)b;
    int64_t* out = (int64_t*)calloc(4, sizeof(int64_t));
    if (!out) return 0;
    out[0] = 0; out[1] = 2;
    return (int64_t)(intptr_t)out;
}

// named_group(text, pattern, group_name): laatste match van de groep als
// string (POSIX REG_EXTENDED kent geen named groups — lege string bij afwezig).
static inline int64_t __builtin_regex_named_group(int64_t text, int64_t pattern, int64_t group_name) {
    (void)group_name;
    static char nbuf[4096];
    regex_t r;
    if (regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED) != 0) return (int64_t)(intptr_t)"";
    regmatch_t m[2];
    nbuf[0] = 0;
    if (regexec(&r, (const char*)(intptr_t)text, 2, m, 0) == 0 && m[1].rm_so >= 0) {
        int len = m[1].rm_eo - m[1].rm_so;
        if (len > 4095) len = 4095;
        memcpy(nbuf, (const char*)(intptr_t)text + m[1].rm_so, (size_t)len);
        nbuf[len] = 0;
    }
    regfree(&r);
    return (int64_t)(intptr_t)nbuf;
}

// regex_error(pattern): laatste compile-foutmelding (leeg = geen fout).
static inline int64_t __builtin_regex_error(int64_t pattern) {
    regex_t r;
    int rc = regcomp(&r, (const char*)(intptr_t)pattern, REG_EXTENDED);
    if (rc == 0) { regfree(&r); return (int64_t)(intptr_t)""; }
    static char ebuf[256];
    regerror(rc, &r, ebuf, sizeof(ebuf));
    regfree(&r);
    return (int64_t)(intptr_t)ebuf;
}

#endif  /* !_WIN32 — POSIX-regex */


// =====================================================================
// NC HTTP/Network Runtime (curl + POSIX sockets)
// =====================================================================

#ifndef _WIN32
/* internal-ref: HTTP/TCP/UDP-netwerkbuiltins — POSIX sockets+curl;
 * Windows: stubs (Winsock-port = later ticket). */
static inline int64_t __builtin_http_delete(int64_t url) {
    char cmd[8192];
    snprintf(cmd, sizeof(cmd), "curl -sL -X DELETE \"%s\" 2>/dev/null", (const char*)(intptr_t)url);
    return (int64_t)system(cmd);
}

static inline int64_t __builtin_http_get(int64_t url) {
    static char buf[65536]; buf[0] = 0;
    char cmd[8192];
    snprintf(cmd, sizeof(cmd), "curl -sL \"%s\" 2>/dev/null", (const char*)(intptr_t)url);
    FILE* f = popen(cmd, "r");
    if (!f) return 0;
    size_t n = fread(buf, 1, sizeof(buf)-1, f); buf[n] = 0;
    pclose(f); return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_http_get_with_headers(int64_t url, int64_t headers) {
    static char buf[65536]; buf[0]=0;
    char cmd[16384];
    snprintf(cmd, sizeof(cmd), "curl -sL -H \"%s\" \"%s\" 2>/dev/null",
        (const char*)(intptr_t)headers, (const char*)(intptr_t)url);
    FILE* f = popen(cmd, "r"); if (!f) return 0;
    size_t n = fread(buf, 1, sizeof(buf)-1, f); buf[n] = 0;
    pclose(f); return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_http_head(int64_t url) {
    char cmd[8192];
    snprintf(cmd, sizeof(cmd), "curl -sI \"%s\" 2>/dev/null", (const char*)(intptr_t)url);
    return (int64_t)system(cmd);
}

static inline int64_t __builtin_http_post(int64_t url, int64_t data) {
    static char buf[65536]; buf[0] = 0;
    char cmd[16384];
    snprintf(cmd, sizeof(cmd), "curl -sL -X POST -d \"%s\" \"%s\" 2>/dev/null",
        (const char*)(intptr_t)data, (const char*)(intptr_t)url);
    FILE* f = popen(cmd, "r"); if (!f) return 0;
    size_t n = fread(buf, 1, sizeof(buf)-1, f); buf[n] = 0;
    pclose(f); return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_http_post_with_headers(int64_t url, int64_t data, int64_t headers) {
    static char buf[65536]; buf[0]=0;
    char cmd[16384];
    snprintf(cmd, sizeof(cmd), "curl -sL -X POST -H \"%s\" -d \"%s\" \"%s\" 2>/dev/null",
        (const char*)(intptr_t)headers, (const char*)(intptr_t)data, (const char*)(intptr_t)url);
    FILE* f = popen(cmd, "r"); if (!f) return 0;
    size_t n = fread(buf, 1, sizeof(buf)-1, f); buf[n] = 0;
    pclose(f); return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_http_put(int64_t url, int64_t data) {
    static char buf[65536]; buf[0] = 0;
    char cmd[16384];
    snprintf(cmd, sizeof(cmd), "curl -sL -X PUT -d \"%s\" \"%s\" 2>/dev/null",
        (const char*)(intptr_t)data, (const char*)(intptr_t)url);
    FILE* f = popen(cmd, "r"); if (!f) return 0;
    size_t n = fread(buf, 1, sizeof(buf)-1, f); buf[n] = 0;
    pclose(f); return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_http_response_body(int64_t response) { (void)response; return 0; }

static inline int64_t __builtin_http_response_headers(int64_t response) { (void)response; return 0; }

static inline int64_t __builtin_http_status_code(int64_t response) { (void)response; return 200; }

static inline int64_t __builtin_tcp_accept(int64_t sock) {
    struct sockaddr_in caddr; socklen_t clen = sizeof(caddr);
    int c = accept((int)sock, (struct sockaddr*)&caddr, &clen);
    return c;
}

static inline int64_t __builtin_tcp_close(int64_t sock) { close((int)sock); return 0; }

static inline int64_t __builtin_tcp_connect(int64_t host, int64_t port) {
    int sock = socket(AF_INET, SOCK_STREAM, 0); if (sock < 0) return -1;
    struct hostent* he = gethostbyname((const char*)(intptr_t)host);
    if (!he) { close(sock); return -1; }
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET; addr.sin_port = htons((uint16_t)port);
    memcpy(&addr.sin_addr, he->h_addr_list[0], he->h_length);
    if (connect(sock, (struct sockaddr*)&addr, sizeof(addr)) < 0) { close(sock); return -1; }
    return sock;
}

static inline int64_t __builtin_tcp_is_connected(int64_t sock) { int err=0; socklen_t len=sizeof(err); getsockopt((int)sock, SOL_SOCKET, SO_ERROR, &err, &len); return err==0?1:0; }

static inline int64_t __builtin_tcp_listen(int64_t host, int64_t port) {
    int sock = socket(AF_INET, SOCK_STREAM, 0); if (sock < 0) return -1;
    int opt = 1; setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET; addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = INADDR_ANY;
    if (bind(sock, (struct sockaddr*)&addr, sizeof(addr)) < 0) { close(sock); return -1; }
    listen(sock, 128); return sock;
}

static inline int64_t __builtin_tcp_recv(int64_t sock, int64_t max) { static char buf[65536]; int n=recv((int)sock, buf, (int)(max<65535?max:65535), 0); if (n<0) return 0; buf[n]=0; return (int64_t)(intptr_t)buf; }

static inline int64_t __builtin_tcp_send(int64_t sock, int64_t data) { const char* s=(const char*)(intptr_t)data; return (int64_t)send((int)sock, s, strlen(s), 0); }

static inline int64_t __builtin_udp_bind(int64_t sock, int64_t port) {
    struct sockaddr_in addr={0}; addr.sin_family=AF_INET; addr.sin_port=htons((uint16_t)port); addr.sin_addr.s_addr=INADDR_ANY;
    return bind((int)sock, (struct sockaddr*)&addr, sizeof(addr))==0?1:0;
}

static inline int64_t __builtin_udp_close(int64_t sock) { close((int)sock); return 0; }

static inline int64_t __builtin_udp_recv_from(int64_t sock, int64_t max) {
    static char buf[65536]; struct sockaddr_in from; socklen_t flen=sizeof(from);
    int n = recvfrom((int)sock, buf, (int)(max<65535?max:65535), 0, (struct sockaddr*)&from, &flen);
    if (n < 0) return 0; buf[n]=0; return (int64_t)(intptr_t)buf;
}

static inline int64_t __builtin_udp_send_to(int64_t sock, int64_t data, int64_t host, int64_t port) {
    struct hostent* he = gethostbyname((const char*)(intptr_t)host); if (!he) return -1;
    struct sockaddr_in addr={0}; addr.sin_family=AF_INET; addr.sin_port=htons((uint16_t)port);
    memcpy(&addr.sin_addr, he->h_addr_list[0], he->h_length);
    const char* s = (const char*)(intptr_t)data;
    return (int64_t)sendto((int)sock, s, strlen(s), 0, (struct sockaddr*)&addr, sizeof(addr));
}

static inline int64_t __builtin_udp_socket(void) { return (int64_t)socket(AF_INET, SOCK_DGRAM, 0); }

static inline int64_t __builtin_ws_close(int64_t ws) { return 0; }

static inline int64_t __builtin_ws_connect(int64_t url) { return -1; /* TODO: WebSocket */ }

static inline int64_t __builtin_ws_is_connected(int64_t ws) { return 0; }

static inline int64_t __builtin_ws_recv(int64_t ws) { return 0; }

static inline int64_t __builtin_ws_send(int64_t ws, int64_t data) { return 0; }
#endif  /* !_WIN32 — netwerk */

#ifdef _WIN32
/* internal-ref: netwerk-stubs */
static inline int64_t __builtin_http_delete(int64_t u) { (void)u; return 0; }
static inline int64_t __builtin_http_get(int64_t u) { (void)u; return 0; }
static inline int64_t __builtin_http_get_with_headers(int64_t u, int64_t h) { (void)u; (void)h; return 0; }
static inline int64_t __builtin_http_post(int64_t u, int64_t d) { (void)u; (void)d; return 0; }
static inline int64_t __builtin_http_post_with_headers(int64_t u, int64_t d, int64_t h) { (void)u; (void)d; (void)h; return 0; }
static inline int64_t __builtin_tcp_accept(int64_t s) { (void)s; return -1; }
static inline int64_t __builtin_tcp_close(int64_t s) { (void)s; return 0; }
static inline int64_t __builtin_tcp_connect(int64_t h, int64_t p) { (void)h; (void)p; return -1; }
static inline int64_t __builtin_tcp_is_connected(int64_t s) { (void)s; return 0; }
static inline int64_t __builtin_tcp_listen(int64_t h, int64_t p) { (void)h; (void)p; return -1; }
static inline int64_t __builtin_tcp_recv(int64_t s, int64_t m) { (void)s; (void)m; return 0; }
static inline int64_t __builtin_tcp_send(int64_t s, int64_t d) { (void)s; (void)d; return 0; }
static inline int64_t __builtin_udp_bind(int64_t s, int64_t p) { (void)s; (void)p; return -1; }
static inline int64_t __builtin_udp_close(int64_t s) { (void)s; return 0; }
static inline int64_t __builtin_udp_recv(int64_t s, int64_t m) { (void)s; (void)m; return 0; }
static inline int64_t __builtin_udp_send(int64_t s, int64_t h, int64_t p, int64_t d) { (void)s; (void)h; (void)p; (void)d; return -1; }
static inline int64_t __builtin_udp_socket(void) { return -1; }
#endif


// =====================================================================
// NC Tensor Runtime (stubs — full implementation requires tensor runtime)
// =====================================================================

static inline int64_t __builtin_tensor_create(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_from_list(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_zeros(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_ones(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_random(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_shape(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_size(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_ndim(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_get(int64_t a, int64_t b) { return 0; }

// internal-ref: tensor.nc tensor_set(t, idx, value) — 3-arg stub.
static inline int64_t __builtin_tensor_set(int64_t a, int64_t b, int64_t c) { (void)a; (void)b; (void)c; return 0; }

static inline int64_t __builtin_tensor_copy(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_clone(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_reshape(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_transpose(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_transpose_axes(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_add(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_sub(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_mul(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_div(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_add_scalar(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_mul_scalar(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_dot(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_matmul(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_sum(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_mean_axis(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_sum_axis(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_min(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_max(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_std(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_exp(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_log(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_sqrt(int64_t a, int64_t b) { return 0; }

// internal-ref: tensor.nc roept slice/split/set/clip met 3 args (t, a, b) —
// stubs van 2 naar 3 params gewijd (arity-match met de enige caller).
static inline int64_t __builtin_tensor_slice(int64_t a, int64_t b, int64_t c) { (void)a; (void)b; (void)c; return 0; }

static inline int64_t __builtin_tensor_split(int64_t a, int64_t b, int64_t c) { (void)a; (void)b; (void)c; return 0; }

static inline int64_t __builtin_tensor_concat(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_stack(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_squeeze(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_expand_dims(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_broadcast_to(int64_t a, int64_t b) { return 0; }

static inline int64_t __builtin_tensor_tile(int64_t a, int64_t b) { return 0; }

// internal-ref: tensor.nc tensor_clip(t, lo, hi) — 3-arg stub.
static inline int64_t __builtin_tensor_clip(int64_t a, int64_t b, int64_t c) { (void)a; (void)b; (void)c; return 0; }

static inline int64_t __builtin_tensor_equals(int64_t a, int64_t b) { return 0; }


// ============================================================
// NC Stdlib Aliases — map stdlib names to existing runtime
// ============================================================

// String functions (string.nc uses different names)
static inline int64_t __builtin_to_upper(int64_t s) {
    char* buf = (char*)malloc(strlen((const char*)(intptr_t)s) + 1);
    strcpy(buf, (const char*)(intptr_t)s);
    for (char* p = buf; *p; p++) *p = toupper((unsigned char)*p);
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_to_lower(int64_t s) {
    char* buf = (char*)malloc(strlen((const char*)(intptr_t)s) + 1);
    strcpy(buf, (const char*)(intptr_t)s);
    for (char* p = buf; *p; p++) *p = tolower((unsigned char)*p);
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_trim(int64_t s) {
    const char* str = (const char*)(intptr_t)s;
    while (*str && isspace((unsigned char)*str)) str++;
    int64_t len = (int64_t)strlen(str);
    char* buf = (char*)malloc(len + 1);
    strcpy(buf, str);
    while (len > 0 && isspace((unsigned char)buf[len-1])) buf[--len] = 0;
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_trim_left(int64_t s) {
    const char* str = (const char*)(intptr_t)s;
    while (*str && isspace((unsigned char)*str)) str++;
    return (int64_t)(intptr_t)str;
}
static inline int64_t __builtin_replace(int64_t s, int64_t old_s, int64_t new_s) {
    return __builtin_string_replace(s, old_s, new_s);
}
static inline int64_t __builtin_split(int64_t s, int64_t delim) {
    // Returns a handle to array of strings (simplified: returns first part)
    // Full split would need NC array support
    static char buf[8192];
    const char* src = (const char*)(intptr_t)s;
    const char* d = (const char*)(intptr_t)delim;
    strncpy(buf, src, 8191); buf[8191] = 0;
    // For now, return the string itself (proper split needs NC array protocol)
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_string_char_at(int64_t s, int64_t index) { return __builtin_char_at(s, index); }
// NOO-3455: string_len / string_char_at worden door 15+ stdlib-modules
// aangeroepen maar nergens gedefinieerd (alleen noodledb.nc heeft een
// pub fn string_len, dat is een module-definitie en wint via -D-rename
// in public_runner). Zonder deze aliases: clang -c groen, link faalt.
#ifndef __NC_STRING_LEN_ALIAS
#define __NC_STRING_LEN_ALIAS
static inline int64_t string_len(int64_t s) { return __builtin_string_length(s); }
static inline int64_t string_char_at(int64_t s, int64_t i) { return __builtin_string_char_at(s, i); }
/* NOO-3455: env.nc string_to_int64 roept string_char_code(1-char-str) aan;
 * nergens gedefinieerd -> clang -c groen, link faalt. Byte-waarde van het
 * eerste teken (de int-versie van string_char_at). */
static inline int64_t string_char_code(int64_t s) {
    const char* p = (const char*)(intptr_t)s;
    return p ? (int64_t)(unsigned char)p[0] : 0;
}
#endif
/* NOO-3455: RENAME_MAP stuurt `__builtin_alloc` naar nc_builtin_alloc, maar
 * dat symbool bestond nergens in de runtime -> email.nc 'call to undeclared
 * function nc_builtin_alloc' bij clang -c. NC-semantiek: byte-allocatie voor
 * een struct-bestemming -> gereserveerd en nul-geinit. */
#ifndef NC_BUILTIN_ALLOC_NOO3455
#define NC_BUILTIN_ALLOC_NOO3455
static inline void* nc_builtin_alloc(int64_t n) {
    return calloc((size_t)(n > 0 ? n : 1), 1);
}
#endif
static inline int64_t __builtin_string_char_code(int64_t s, int64_t index) {
    const char* str = (const char*)(intptr_t)s;
    if (index < 0 || index >= (int64_t)strlen(str)) return 0;
    /* Return 1-char string so NC string == comparison works */
    unsigned char c = (unsigned char)str[index];
    char* buf = (char*)malloc(5);
    if (c < 0x80) { buf[0] = c; buf[1] = 0; }
    else { buf[0] = (char)(0xC0|(c>>6)); buf[1] = (char)(0x80|(c&0x3F)); buf[2] = 0; }
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_string_from_char_code(int64_t code) {
    char* buf = (char*)malloc(2);
    buf[0] = (char)code; buf[1] = 0;
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_string_index_of(int64_t s, int64_t sub) { return __builtin_string_find(s, sub); }
static inline int64_t __builtin_string_substring(int64_t s, int64_t start, int64_t end) { return __builtin_substring(s, start, end); }

// Sleep
#ifdef _WIN32
/* internal-ref-Windows (16nov): sleep() bestaat niet op Windows — Sleep() in ms. */
static inline void __builtin_sleep(int64_t seconds) { Sleep((DWORD)(seconds * 1000)); }
#else
static inline void __builtin_sleep(int64_t seconds) { sleep((unsigned int)seconds); }
#endif

// Time aliases (stdlib uses __builtin_time_*, runtime uses __nc_time_*)
static inline int64_t __builtin_time_ns(void) { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return (int64_t)(ts.tv_sec * 1000000000LL + ts.tv_nsec); }
static inline int64_t __builtin_time(int64_t t) { return time(NULL); }

// File aliases (stdlib uses __builtin_file_*, runtime uses __nc_file_*)
static inline int64_t __builtin_file_read_all(int64_t path) {
    const char* p = (const char*)(intptr_t)path;
    FILE* f = fopen(p, "r");
    if (!f) return 0;
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    char* buf = (char*)malloc(sz + 1);
    size_t nread = fread(buf, 1, sz, f); buf[nread] = 0;
    fclose(f);
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_file_write_all(int64_t path, int64_t data) {
    const char* p = (const char*)(intptr_t)path;
    const char* d = (const char*)(intptr_t)data;
    FILE* f = fopen(p, "w");
    if (!f) return -1;
    fputs(d, f); fclose(f);
    return 0;
}
static inline int64_t __builtin_file_exists(int64_t path) {
    struct stat st; return stat((const char*)(intptr_t)path, &st) == 0 ? 1 : 0;
}
static inline int64_t __builtin_file_size(int64_t path) {
    struct stat st; if (stat((const char*)(intptr_t)path, &st) != 0) return -1; return (int64_t)st.st_size;
}
static inline int64_t __builtin_file_is_directory(int64_t path) {
    struct stat st; if (stat((const char*)(intptr_t)path, &st) != 0) return 0; return S_ISDIR(st.st_mode) ? 1 : 0;
}
static inline int64_t __builtin_file_get_directory(int64_t path) {
    const char* p = (const char*)(intptr_t)path;
    char* buf = (char*)malloc(strlen(p) + 1);
    strcpy(buf, p);
    char* slash = strrchr(buf, '/');
    if (slash) { *slash = 0; return (int64_t)(intptr_t)buf; }
    buf[0] = '.'; buf[1] = 0; return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_file_get_basename(int64_t path) {
    const char* p = (const char*)(intptr_t)path;
    const char* slash = strrchr(p, '/');
    char* result;
    if (slash) {
        result = (char*)malloc(strlen(slash + 1) + 1);
        strcpy(result, slash + 1);
    } else {
        result = (char*)malloc(strlen(p) + 1);
        strcpy(result, p);
    }
    return (int64_t)(intptr_t)result;
}
static inline int64_t __builtin_file_join_path(int64_t a, int64_t b) {
    const char* sa = (const char*)(intptr_t)a;
    const char* sb = (const char*)(intptr_t)b;
    size_t la = strlen(sa), lb = strlen(sb);
    char* buf = (char*)malloc(la + lb + 2);
    memcpy(buf, sa, la);
    if (la > 0 && buf[la-1] != '/') { buf[la] = '/'; la++; }
    memcpy(buf + la, sb, lb); buf[la + lb] = 0;
    return (int64_t)(intptr_t)buf;
}
#ifdef _WIN32
static inline int64_t __builtin_file_create_directories(int64_t path) {
    return _mkdir((const char*)(intptr_t)path) == 0 ? 1 : 0;
}
#else
static inline int64_t __builtin_file_create_directories(int64_t path) {
    return mkdir((const char*)(intptr_t)path, 0755) == 0 ? 1 : 0;
}
#endif

// JSON create helpers
static inline int64_t __builtin_json_create_string(int64_t s) {
    // Wrap string in quotes
    const char* str = (const char*)(intptr_t)s;
    size_t len = strlen(str);
    char* buf = (char*)malloc(len + 3);
    buf[0] = '"';
    memcpy(buf + 1, str, len);
    buf[len + 1] = '"'; buf[len + 2] = 0;
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_json_create_number(int64_t n) {
    char* buf = (char*)malloc(32);
    snprintf(buf, 32, "%lld", (long long)n);
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_json_create_bool(int64_t b) {
    return b ? (int64_t)(intptr_t)"true" : (int64_t)(intptr_t)"false";
}
static inline int64_t __builtin_json_get_int(int64_t v) {
    // 1-param (4dec, NOO-3455): alle NC-callers (json.nc get_int, pickle.nc 2x)
    // roepen 1-arg aan; de oude key-param werd toch nooit gebruikt (no-op stub).
    return 0;
}

// Network misc
// internal-ref: net.nc roept 0-arg; schrijf hostname naar een statische buffer en
// geef de pointer terug (flat-int64 ABI, zelfde patroon als __builtin_path_separator).
static inline int64_t __builtin_get_hostname(void) {
    static char hbuf[256];
    if (gethostname(hbuf, sizeof(hbuf) - 1) != 0) hbuf[0] = 0;
    hbuf[sizeof(hbuf) - 1] = 0;
    return (int64_t)(intptr_t)hbuf;
}

// internal-ref: net.nc is_reachable(host, timeout_ms) — DNS-resolutie als
// bereikbaarheidstest (hostnaam moet resolven); timeout_ms gereserveerd.
#ifdef _WIN32
/* NOO-4133: DNS-resolutie als bereikbaarheidstest niet op Windows (zelfde als __builtin_dns_resolve). */
static inline int64_t __builtin_is_reachable(int64_t host, int64_t timeout_ms) { (void)host; (void)timeout_ms; return 0; }
#else
static inline int64_t __builtin_is_reachable(int64_t host, int64_t timeout_ms) {
    (void)timeout_ms;
    const char* h = (const char*)(intptr_t)host;
    if (!h || !h[0]) return 0;
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(h, "80", &hints, &res) != 0 || res == NULL) return 0;
    freeaddrinfo(res);
    return 1;
}
#endif  /* !_WIN32 */

// Crypto extras
static inline int64_t __builtin_crypto_crc32(int64_t data, ...) {
    const unsigned char* d = (const unsigned char*)(intptr_t)data;
    // Try to get length from variadic arg; fall back to strlen
    int64_t len = 0;
    va_list ap;
    va_start(ap, data);
    len = va_arg(ap, int64_t);
    va_end(ap);
    if (len == 0) len = (int64_t)strlen((const char*)d);
    uint32_t crc = 0xFFFFFFFF;
    for (int64_t i = 0; i < len; i++) {
        crc ^= d[i];
        for (int j = 0; j < 8; j++)
            crc = (crc >> 1) ^ (0xEDB88320 & (-(crc & 1)));
    }
    return (int64_t)(crc ^ 0xFFFFFFFF);
}
static inline int64_t __builtin_crypto_random_bytes(int64_t count) {
    FILE* f = fopen("/dev/urandom", "rb");
    if (!f) return -1;
    void* buf = malloc((size_t)count);
    if (!buf) { fclose(f); return -1; }
    size_t n = fread(buf, 1, count, f);
    fclose(f);
    return (int64_t)(intptr_t)buf;
}
static inline int64_t __builtin_crypto_encrypt(int64_t data, int64_t key) {
#if defined(__APPLE__)
    const char* k = (const char*)(intptr_t)key;
    const char* pt = (const char*)(intptr_t)data;
    if (!k || !pt) return (int64_t)(intptr_t)"";
    unsigned char kb[32]; unsigned char nonce[12];
    nc_derive_aes_key(k, 32, kb);
    arc4random_buf(nonce, 12);
    return nc_gcm_encrypt_hex(kb, 32, nonce, pt, strlen(pt));
#elif !defined(_WIN32)
    const char* k = (const char*)(intptr_t)key;
    const char* pt = (const char*)(intptr_t)data;
    if (!k || !pt) return (int64_t)(intptr_t)"";
    unsigned char kb[32]; unsigned char nonce[12];
    nc_derive_aes_key(k, 32, kb);
    if (RAND_bytes(nonce, 12) != 1) return (int64_t)(intptr_t)"";
    return nc_gcm_encrypt_hex(kb, 32, nonce, pt, strlen(pt));
#else
    (void)data; (void)key; return (int64_t)(intptr_t)""; /* Windows: geen libcrypto */
#endif
}
static inline int64_t __builtin_crypto_decrypt(int64_t data, int64_t key) {
#if defined(__APPLE__)
    const char* k = (const char*)(intptr_t)key;
    const char* hex = (const char*)(intptr_t)data;
    if (!k || !hex) return (int64_t)(intptr_t)"";
    unsigned char kb[32];
    nc_derive_aes_key(k, 32, kb);
    return nc_gcm_decrypt_hex(kb, 32, hex);
#elif !defined(_WIN32)
    const char* k = (const char*)(intptr_t)key;
    const char* hex = (const char*)(intptr_t)data;
    if (!k || !hex) return (int64_t)(intptr_t)"";
    unsigned char kb[32];
    nc_derive_aes_key(k, 32, kb);
    return nc_gcm_decrypt_hex(kb, 32, hex);
#else
    (void)data; (void)key; return (int64_t)(intptr_t)"";
#endif
}

// System
static inline int64_t __builtin_syscall(int64_t num, ...) { return -1; /* stub */ }

// Path
static inline int64_t __builtin_path_common_prefix(int64_t a, int64_t b) {
    const char* sa = (const char*)(intptr_t)a; const char* sb = (const char*)(intptr_t)b;
    int64_t i = 0;
    while (sa[i] && sb[i] && sa[i] == sb[i]) i++;
    return i;
}
/* NOO-3455 (5dec): pathlib.nc roept aan met het parts-array (extern fn __builtin_path_split_free(parts));
 * de 0-param-stub gaf 'too many arguments'. Opschonen is een no-op (GC/arena beheert het array). */
static inline void __builtin_path_split_free(int64_t parts) { (void)parts; /* cleanup stub */ }

// Time/file aliases (macros — resolved at call site after nc_to_c runtime is emitted)
#define __builtin_time_now() __nc_time_now()
#define __builtin_time_format(ts, fmt) __nc_time_format(ts, fmt)
#define __builtin_time_year(ts) __nc_time_year(ts)
#define __builtin_time_month(ts) __nc_time_month(ts)
#define __builtin_time_day(ts) __nc_time_day(ts)
#define __builtin_time_hour(ts) __nc_time_hour(ts)
#define __builtin_time_minute(ts) __nc_time_minute(ts)
#define __builtin_time_second(ts) __nc_time_second(ts)
#define __builtin_file_open(path, mode) __nc_file_open(path, mode)
#define __builtin_file_close(handle) __nc_file_close(handle)
#define __builtin_file_read(handle) __nc_file_read(handle)
// NOO-3455: binaire IO op een file-index-handle (static inline in de gegenereerde TU).
#define __builtin_file_write_bytes(handle, buf, len) __nc_file_write_bytes(handle, buf, len)
#define __builtin_file_read_bytes_into(handle, buf, len) __nc_file_read_bytes(handle, buf, len)
// __builtin_file_write(fd, buf, len) is a 3-arg function defined in nc_runtime_min.c
// Do NOT define a 2-arg macro here — it conflicts with the 3-arg function.

// ============================================================
// Missing runtime declarations for application compatibility
// ============================================================

// Dict operations (used by py_to_nc transpiler output)
// NC dicts are int64_t handles to heap-allocated hash maps
static inline int64_t __nc_dict_set(int64_t dict_handle, int64_t key_str, int64_t val) {
    /* stub: real implementation in nc_runtime_min.c */
    return dict_handle;
}
static inline int64_t __nc_dict_get(int64_t dict_handle, int64_t key_str) {
    /* stub: returns 0 if not found */
    return 0;
}
static inline int64_t __nc_dict_has(int64_t dict_handle, int64_t key_str) {
    /* stub: returns 0 (false) */
    return 0;
}
static inline int64_t __nc_dict_keys(int64_t dict_handle) {
    /* stub: returns empty list handle */
    return 0;
}
static inline int64_t __nc_dict_values(int64_t dict_handle) {
    /* stub: returns empty list handle */
    return 0;
}
static inline int64_t __nc_dict_len(int64_t dict_handle) {
    /* stub */
    return 0;
}
static inline int64_t __nc_dict_create(void) {
    /* stub: returns empty dict handle */
    return 0;
}

// Unknown callable fallback (py_to_nc generates this for unresolvable calls)
// Transpiler may call with 1 or 2 args — accept variadic
static inline int64_t __nc_unknown_callable(int64_t arg1, ...) {
    /* stub: returns 0 */
    return 0;
}

// NoodleDB flat bridge (internal-ref): de echte implementaties leven in
// noodledb_bridge.c / ndb_rt_* (v2-runtime). Deze static-inline stubs
// shadowden de bridge -> ndb_db_init werd een no-op en g_ndb.cas.entries
// bleef NULL -> SEGV in ndb_cas_store (spike break 2, bewezen lldb).
// Alleen definieren als de v2-runtime NIET gelinkt wordt.
// NC_NO_NDB_BRIDGE=1 forceert de oude stub-gedrag (fallback zonder v2).
#ifndef NC_NO_NDB_BRIDGE
extern int64_t ndb_db_init(void);
extern int64_t ndb_db_init_dir(int64_t path_ptr);
#else
static inline int64_t ndb_db_init() {
    /* stub: v2 bridge niet gelinkt (NC_NO_NDB_BRIDGE) */
    return 0;
}
static inline int64_t ndb_db_init_dir() {
    /* stub: v2 bridge niet gelinkt (NC_NO_NDB_BRIDGE) */
    return 0;
}
#endif

// Python builtins used by transpiler output
// NOTE: 'next' conflicts with C stdlib — macro redirect
// Standard C overload trick: picks _1 or _2 by argument count
#define __nc_next_get_macro(_1, _2, NAME, ...) NAME
#define next(...) __nc_next_get_macro(__VA_ARGS__, __nc_next_2, __nc_next_1)(__VA_ARGS__)
static inline int64_t __nc_next_1(int64_t iterator) {
    return 0;
}
static inline int64_t __nc_next_2(int64_t iterator, int64_t default_val) {
    return default_val;
}

// nc_print (renamed from print)
static inline int64_t nc_print(int64_t val) {
    printf("%lld\n", (long long)val);
    return 0;
}

// print fallback — transpiler sometimes leaves bare 'print' calls
static inline int64_t print(int64_t val) {
    printf("%lld\n", (long long)val);
    return 0;
}

// reboot: user-defined in some NC files, don't macro-redirect

// =====================================================================
// NC String runtime aliases (internal-ref: codegen emits string_* names
// that need implementations — these wrap existing __builtin_* or libc)
// =====================================================================

static inline int64_t string_contains(int64_t haystack, int64_t needle) {
    if (!haystack || !needle) return 0;
    return strstr((const char*)(intptr_t)haystack, (const char*)(intptr_t)needle) != NULL ? 1 : 0;
}

static inline int64_t string_ends_with(int64_t s_ptr, int64_t suffix_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    const char* suffix = (const char*)(intptr_t)suffix_ptr;
    if (!s || !suffix) return 0;
    size_t ls = strlen(s), lf = strlen(suffix);
    if (lf > ls) return 0;
    return strcmp(s + ls - lf, suffix) == 0 ? 1 : 0;
}

static inline int64_t string_lower(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s) return 0;
    size_t len = strlen(s);
    char* buf = (char*)malloc(len + 1);
    for (size_t i = 0; i < len; i++) buf[i] = tolower((unsigned char)s[i]);
    buf[len] = 0;
    return (int64_t)(intptr_t)buf;
}

static inline int64_t string_upper(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s) return 0;
    size_t len = strlen(s);
    char* buf = (char*)malloc(len + 1);
    for (size_t i = 0; i < len; i++) buf[i] = toupper((unsigned char)s[i]);
    buf[len] = 0;
    return (int64_t)(intptr_t)buf;
}

static inline int64_t string_trim(int64_t s_ptr) {
    char* s = (char*)(intptr_t)s_ptr;
    if (!s) return 0;
    // ltrim
    while (*s && isspace((unsigned char)*s)) s++;
    // rtrim in-place
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len-1])) { s[len-1] = 0; len--; }
    return (int64_t)(intptr_t)s;
}

static inline int64_t string_lstrip(int64_t s_ptr) {
    char* s = (char*)(intptr_t)s_ptr;
    if (!s) return 0;
    while (*s && isspace((unsigned char)*s)) s++;
    return (int64_t)(intptr_t)s;
}

static inline int64_t string_rstrip(int64_t s_ptr) {
    char* s = (char*)(intptr_t)s_ptr;
    if (!s) return 0;
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len-1])) { s[len-1] = 0; len--; }
    return s_ptr;
}

static inline int64_t string_join(int64_t sep_ptr, int64_t parts_ptr, int64_t count) {
    // Simplified: parts is an array handle, count is number of elements
    const char* sep = (const char*)(intptr_t)sep_ptr;
    if (!sep) return 0;
    (void)parts_ptr; (void)count;
    return (int64_t)(intptr_t)strdup("");
}

static inline int64_t string_count(int64_t haystack_ptr, int64_t needle_ptr) {
    const char* h = (const char*)(intptr_t)haystack_ptr;
    const char* n = (const char*)(intptr_t)needle_ptr;
    if (!h || !n) return 0;
    size_t nlen = strlen(n); int64_t count = 0;
    while ((h = strstr(h, n))) { count++; h += nlen; }
    return count;
}

static inline int64_t string_is_digit(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s || !*s) return 0;
    for (; *s; s++) if (!isdigit((unsigned char)*s)) return 0;
    return 1;
}

static inline int64_t string_is_alpha(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s || !*s) return 0;
    for (; *s; s++) if (!isalpha((unsigned char)*s)) return 0;
    return 1;
}

static inline int64_t string_is_alnum(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s || !*s) return 0;
    for (; *s; s++) if (!isalnum((unsigned char)*s)) return 0;
    return 1;
}

static inline int64_t string_repeat(int64_t s_ptr, int64_t count) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s || count <= 0) return (int64_t)(intptr_t)"";
    size_t slen = strlen(s);
    char* buf = (char*)malloc(slen * count + 1);
    for (int64_t i = 0; i < count; i++) memcpy(buf + i * slen, s, slen);
    buf[slen * count] = 0;
    return (int64_t)(intptr_t)buf;
}

static inline int64_t string_zfill(int64_t s_ptr, int64_t width) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s) return 0;
    size_t slen = strlen(s);
    if ((int64_t)slen >= width) return s_ptr;
    char* buf = (char*)malloc(width + 1);
    size_t pad = width - slen;
    memset(buf, '0', pad);
    memcpy(buf + pad, s, slen);
    buf[width] = 0;
    return (int64_t)(intptr_t)buf;
}

static inline int64_t string_from_char_code(int64_t code) {
    char* buf = (char*)malloc(2);
    buf[0] = (char)code; buf[1] = 0;
    return (int64_t)(intptr_t)buf;
}

// =====================================================================
// NC String aliases — codegen emits __nc_string_* instead of __builtin_string_*
// =====================================================================

static inline int64_t __nc_int_to_string(int64_t v) { return __builtin_int_to_string(v); }
static inline int64_t __nc_string_equals(int64_t a, int64_t b) { return __builtin_string_equals(a, b); }
static inline int64_t __nc_string_length(int64_t s) { return __builtin_string_length(s); }

// Aliases for codegen names without __builtin_ prefix
static inline int64_t string_split(int64_t s, int64_t delim) { return __builtin_string_split(s, delim); }
static inline int64_t string_replace(int64_t s, int64_t old_s, int64_t new_s) { return __builtin_string_replace(s, old_s, new_s); }
static inline int64_t string_find(int64_t s, int64_t sub) { return __builtin_string_find(s, sub); }
static inline int64_t string_substring(int64_t s, int64_t start, int64_t len) {
    const char* str = (const char*)(intptr_t)s;
    if (!str) return 0;
    size_t slen = strlen(str);
    if (start < 0 || (size_t)start >= slen) return (int64_t)(intptr_t)"";
    if (len < 0 || start + len > (int64_t)slen) len = slen - start;
    char* buf = (char*)malloc(len + 1);
    memcpy(buf, str + start, len);
    buf[len] = 0;
    return (int64_t)(intptr_t)buf;
}
static inline int64_t string_reverse(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s) return 0;
    size_t len = strlen(s);
    char* buf = (char*)malloc(len + 1);
    for (size_t i = 0; i < len; i++) buf[i] = s[len - 1 - i];
    buf[len] = 0;
    return (int64_t)(intptr_t)buf;
}
static inline int64_t string_starts_with(int64_t s_ptr, int64_t prefix_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    const char* prefix = (const char*)(intptr_t)prefix_ptr;
    if (!s || !prefix) return 0;
    size_t ls = strlen(s), lp = strlen(prefix);
    if (lp > ls) return 0;
    return strncmp(s, prefix, lp) == 0 ? 1 : 0;
}

// =====================================================================
// NC Memory allocator — codegen emits noodle_alloc instead of malloc
// internal-ref fix: removed static inline definition. The real implementation
// comes from memory.nc (alloc → noodle_alloc via RENAME_MAP). Having
// both a static inline and the real definition causes a redefinition error.
// =====================================================================

// =====================================================================
// NC Array runtime — __array_any checks if any element is non-zero
// =====================================================================

static inline int64_t __array_any(int64_t arr_handle, int64_t unused) {
    // Array handles in NC are opaque; for stub purposes return 0
    // Codegen emits 2-arg calls, so accept and ignore second arg
    (void)unused;
    return 0;
}

// =====================================================================
// NC List constructor — codegen emits bare list() calls
// =====================================================================

static inline int64_t list(int64_t arg1, ...) {
    // NC list constructor: returns an empty list handle
    return 0;
}

// Forward declarations for user-defined functions referenced across NC modules
// (declared, not defined — the real body is in the .nc file)
int64_t is_valid_mac(int64_t mac_str);
// internal-ref: _post_menu is called with 1 or 2 args across modules. Declare with
// 2 params so both call patterns satisfy GCC (extra arg harmlessly ignored).
int64_t _post_menu(int64_t arg, int64_t label);

// reboot is renamed to __nc_reboot_user in RENAME_MAP, no stub needed

// =====================================================================
// internal-ref: Missing runtime functions called by codegen but not defined
// =====================================================================

// String substring: __nc_string_substring(str_ptr, start, end) → new string ptr
static inline int64_t __nc_string_substring(int64_t str_ptr, int64_t start, int64_t end) {
    const char* s = (const char*)(intptr_t)str_ptr;
    if (!s) return 0;
    int64_t len = (int64_t)strlen(s);
    if (start < 0) start = 0;
    if (end > len) end = len;
    if (start >= end) return (int64_t)(intptr_t)calloc(1, 1);
    int64_t sub_len = end - start;
    char* result = (char*)malloc(sub_len + 1);
    memcpy(result, s + start, sub_len);
    result[sub_len] = '\0';
    return (int64_t)(intptr_t)result;
}

// List remove: __list_remove(list_ptr, element, list_len) → new len
static inline int64_t __list_remove(int64_t list_ptr, int64_t element, int64_t list_len) {
    int64_t* arr = (int64_t*)(intptr_t)list_ptr;
    int64_t found = -1;
    for (int64_t i = 0; i < list_len; i++) {
        if (arr[i] == element) { found = i; break; }
    }
    if (found < 0) return list_len;
    for (int64_t i = found; i < list_len - 1; i++) {
        arr[i] = arr[i + 1];
    }
    return list_len - 1;
}

// List index: __list_index(list_ptr, element, list_len) → index or -1
static inline int64_t __list_index(int64_t list_ptr, int64_t element, int64_t list_len) {
    int64_t* arr = (int64_t*)(intptr_t)list_ptr;
    for (int64_t i = 0; i < list_len; i++) {
        if (arr[i] == element) return i;
    }
    return -1;
}

// Exit implementation: nc_exit_impl(code) → does not return
static inline int64_t nc_exit_impl(int64_t code) {
    exit((int)code);
    return 0;
}

// =====================================================================
// internal-ref: Python builtins + NC runtime functions
// Real implementations for application link resolution.
// =====================================================================

// --- Python numeric builtins ---
// Use 'inline' (not 'static inline') to avoid extern redeclaration conflicts.

static inline int64_t __abs(int64_t x) {
    return x < 0 ? -x : x;
}

static inline int64_t __chr(int64_t code) {
    return code;
}

#undef __max
#undef __min
static inline int64_t __max(int64_t a, int64_t b) {
    return a > b ? a : b;
}

static inline int64_t __min(int64_t a, int64_t b) {
    return a < b ? a : b;
}

/* internal-ref: __pow is glibc-reserved op Linux (mathcalls.h conflict).
 * Hoofddefinitie heet nc_pow_impl (matcht RENAME_MAP pow->nc_pow_impl);
 * __pow alias alleen buiten Linux voor backward compat. */
static inline int64_t nc_pow_impl(int64_t base, int64_t exp) {
    int64_t result = 1;
    int64_t neg = exp < 0;
    if (neg) exp = -exp;
    while (exp > 0) {
        if (exp & 1) result *= base;
        base *= base;
        exp >>= 1;
    }
    return neg ? 0 : result;
}

/* math-impl set: RENAME_MAP verwijst naar deze helpers; flat-int64 ABI
 * (float als bit-patroon in int64, zoals _nc_math_pow_impl in nc_runtime_min). */
static inline int64_t nc_exp_impl(int64_t x) { double a,r; memcpy(&a,&x,8); r=exp(a); memcpy(&x,&r,8); return x; }
static inline int64_t nc_floor_impl(int64_t x) { double a,r; memcpy(&a,&x,8); r=floor(a); memcpy(&x,&r,8); return x; }
static inline int64_t nc_ceil_impl(int64_t x) { double a,r; memcpy(&a,&x,8); r=ceil(a); memcpy(&x,&r,8); return x; }
static inline int64_t nc_round_impl(int64_t x) { double a,r; memcpy(&a,&x,8); r=round(a); memcpy(&x,&r,8); return x; }
static inline int64_t nc_sqrt_impl(int64_t x) { double a,r; memcpy(&a,&x,8); r=sqrt(a); memcpy(&x,&r,8); return x; }
static inline int64_t nc_log_impl(int64_t x) { double a,r; memcpy(&a,&x,8); r=log(a); memcpy(&x,&r,8); return x; }
static inline int64_t nc_trunc_impl(int64_t x) { double a,r; memcpy(&a,&x,8); r=trunc(a); memcpy(&x,&r,8); return x; }

/* internal-ref: RENAME_MAP-targets die door de stdlib gebruikt worden maar geen
 * definitie hadden (fill.nc rand, zip.nc min, interleave.nc max). */
static inline int64_t nc_min(int64_t a, int64_t b) { return a < b ? a : b; }
static inline int64_t nc_max(int64_t a, int64_t b) { return a > b ? a : b; }
static inline int64_t nc_rand(void) {
    static int seeded = 0;
    if (!seeded) { srand((unsigned)time(NULL)); seeded = 1; }
    return (int64_t)rand();
}

/* internal-ref (internal-ref): fwd-decl vóór alias — als de module zelf een
 * nc_pow_impl definieert (bigint/math_ext-klasse) supprimeert de generator
 * de integer-stub hierboven, maar de alias blijft eerst verwijzen naar een
 * dan nog ongedeclareerde (en anders-getypeerde) module-versie. De fwd-decl
 * helpt alléén vóór de alias; daarna is het een conflict — daarom staat
 * de alias nu ná de declaratie. */
int64_t nc_pow_impl(int64_t, int64_t);
#ifndef __linux__
static inline int64_t __pow(int64_t base, int64_t exp) {
    return nc_pow_impl(base, exp);
}
#endif

/* internal-ref: glibc reserveert de __-prefix (__round botst met math.h round).
 *libc-safe naam + alias voor bestaande call-sites. */
static inline int64_t nc_round_decimals(int64_t value, int64_t decimals);
#define __round(value, decimals) nc_round_decimals(value, decimals)
static inline int64_t nc_round_decimals(int64_t value, int64_t decimals) {
    return value;
}

// --- Python array/collection builtins ---
// Codegen declares these as (int64_t, int64_t) — first arg is array handle, not pointer.

static inline int64_t __array_all(int64_t arr_handle, int64_t len) {
    int64_t* arr = (int64_t*)(intptr_t)arr_handle;
    for (int64_t i = 0; i < len; i++) {
        if (!arr[i]) return 0;
    }
    return 1;
}

static inline int64_t __array_sum(int64_t arr_handle, int64_t len) {
    int64_t* arr = (int64_t*)(intptr_t)arr_handle;
    int64_t s = 0;
    for (int64_t i = 0; i < len; i++) {
        s += arr[i];
    }
    return s;
}

static inline int64_t __nc_string_index_of(int64_t haystack_handle, int64_t needle_handle) {
    const char* haystack = (const char*)(intptr_t)haystack_handle;
    const char* needle = (const char*)(intptr_t)needle_handle;
    if (!haystack || !needle) return -1;
    const char* found = strstr(haystack, needle);
    if (!found) return -1;
    return (int64_t)(found - haystack);
}

// --- Python type constructors (return 0 = empty handle) ---

static inline int64_t _dict(int64_t _, int64_t __) {
    return 0;
}

static inline int64_t _bytes(int64_t _, int64_t __) {
    return 0;
}

// These are called but don't need real implementations for linking.
// They represent Python objects that NC handles as opaque int64 handles.

// --- NC I/O runtime ---
// Signatures MUST match the extern declarations emitted by nc_to_c.py codegen.
// Use 'inline' (not 'static inline') to avoid conflicts with extern decls.

static inline void print_int(int64_t x) {
    printf("%lld\n", (long long)x);
}

static inline void print_str(int64_t s) {
    if (s) printf("%s\n", (const char*)(intptr_t)s);
}

static inline void print_nl(void) {
    printf("\n");
}

// --- NC command-line interface ---
// internal-ref: was `return 0` — daarmee kon GEEN enkele native NC-CLI ooit
// args lezen (stille stub). Forward naar de echte opslag in
// nc_runtime_min.c, gevuld door de main-wrapper via __nc_set_args().
// Nested extern is geldig C en houdt de TU-symbolen static inline.

static inline int64_t nc_argc(void) {
    extern int64_t __nc_main_argc(void);
    return __nc_main_argc();
}

static inline int64_t nc_argv(int64_t idx) {
    extern int64_t __nc_main_argv(int64_t idx);
    return __nc_main_argv(idx);
}

// --- NoodleDB ---

static inline int64_t ndb_db_sort_hybrid(int64_t db_handle, int64_t col) {
    return 0;
}

// =====================================================================
// internal-ref Cat B+D: External library + Python stdlib stubs
// All return 0 (empty handle). NC treats Python objects as opaque int64.
// Using () = unspecified args (C89 style) to accept 0 or more arguments.
// =====================================================================

// --- openpyxl ---
static inline int64_t Workbook() { return 0; }
static inline int64_t load_workbook() { return 0; }
static inline int64_t get_column_letter() { return 0; }
static inline int64_t PatternFill() { return 0; }
static inline int64_t Font() { return 0; }
static inline int64_t Alignment() { return 0; }
static inline int64_t Table() { return 0; }
static inline int64_t TableStyleInfo() { return 0; }

// --- cryptography ---
static inline int64_t Fernet() { return 0; }

// --- Flask / http ---
static inline int64_t jsonify() { return 0; }
static inline int64_t make_response() { return 0; }
static inline int64_t redirect() { return 0; }
static inline int64_t render_template() { return 0; }
static inline int64_t url_for() { return 0; }
static inline int64_t urlparse() { return 0; }

// --- werkzeug ---
static inline int64_t check_password_hash() { return 0; }
static inline int64_t generate_password_hash() { return 0; }

// --- html.parser ---
static inline int64_t FormParser() { return 0; }

// --- pandas ---
static inline int64_t dataframe_to_rows() { return 0; }

// --- Python stdlib types ---
static inline int64_t Counter() { return 0; }
static inline int64_t Lock() { return 0; }
static inline int64_t Mock() { return 0; }
static inline int64_t Path() { return 0; }
static inline int64_t ThreadPoolExecutor() { return 0; }
static inline int64_t as_completed() { return 0; }
static inline int64_t iter() { return 0; }
static inline int64_t tuple() { return 0; }

// --- Python stdlib extras ---
static inline int64_t bytearray() { return 0; }
static inline int64_t defaultdict() { return 0; }

// --- Application utility stubs ---
static inline int64_t create_popup() { return 0; }
static inline int64_t log_func() { return 0; }
static inline int64_t on_success_callback() { return 0; }
static inline int64_t run_full_population_process() { return 0; }
static inline int64_t is_huawei_file() { return 0; }
static inline int64_t extract_menu_items() { return 0; }
static inline int64_t extract_submenu_items() { return 0; }
static inline int64_t get_menus() { return 0; }
static inline int64_t post_menu() { return 0; }
