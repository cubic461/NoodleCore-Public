/*
 * nc_llvm_ndb_shim.c — internal-ref link-stap 3: pariteitssymbolen die het
 * C-pad via static-inline emits oplost (nc_to_c.py BENCH-FIX laag) maar
 * het LLVM-pad als gewone extern-call emit en dus nooit definieert.
 *
 * Dekking (gemeten 18okt op inc_probe, missing_after_step1b.txt):
 *   - mem_read    (C-pad: static-inline, nc_to_c.py:2415)
 *   - nc_strcat   (C-pad: nc_runtime_min.c __nc_strcat variant)
 *   - __builtin_{char_at,replace,string_find,substring,to_lower,
 *     to_upper,trim,string_char_code} (wonen in bytecode_stubs.c —
 *     dat bestand deelt __nc_string_concat/__nc_string_equals met
 *     nc_runtime_min.c en kan daarom niet heel meegelinkt worden;
 *     deze shim definieert alleen de ontbrekende; char_code =
 *     (unsigned char)s[i], zelfde semantiek als nc_char_at in
 *     nc_runtime_min.c:2152)
 *
 * sizeof is NIET hierin: de LLVM-generator lost dat sinds internal-ref
 * op met een compile-time-constante intercept (gen_call) — pariteit
 * met het C-pad (nc_to_c.py sizeof-intercept).
 *
 * Alle functies zijn flat int64 C-ABI (NC-conventie).
 * Wordt ALLEEN gelinkt bij uses_ndb (NDB-boom genereert de calls);
 * gewone NC-modules lossen mem_read inline op en linken deze shim
 * niet (geen duplicate-symbol risico).
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

/* mem_read(addr) — statische-inline in C-pad; hier echte definitie. */
int64_t mem_read(int64_t addr) {
    return *((int64_t*)(intptr_t)addr);
}

/* nc_strcat(dst, src) — nc_runtime_min.c heeft __nc_strcat met
 * zelfde semantiek; LLVM-IR roept nc_strcat aan (flat i64 ABI). */
int64_t nc_strcat(int64_t dst, int64_t src) {
    strcat((char*)(intptr_t)dst, (const char*)(intptr_t)src);
    return 0;
}

/* __builtin_* string helpers — identieke implementaties als
 * bytecode_stubs.c (daar niet heel linkbaar: dup-symbolen met
 * nc_runtime_min.c). Flat i64: pointers als int64. */

int64_t __builtin_char_at(int64_t s, int64_t i) {
    const char* p = (const char*)(intptr_t)s;
    int64_t n = (int64_t)strlen(p);
    if (i < 0 || i >= n) return 0;
    return (int64_t)(unsigned char)p[i];
}

int64_t __builtin_substring(int64_t s, int64_t start, int64_t end) {
    const char* p = (const char*)(intptr_t)s;
    int64_t n = (int64_t)strlen(p);
    if (start < 0) start = 0;
    if (end > n) end = n;
    if (end < start) end = start;
    int64_t len = end - start;
    char* out = (char*)malloc((size_t)len + 1);
    if (!out) return 0;
    memcpy(out, p + start, (size_t)len);
    out[len] = '\0';
    return (int64_t)(intptr_t)out;
}

int64_t __builtin_string_find(int64_t hay, int64_t needle) {
    const char* h = (const char*)(intptr_t)hay;
    const char* nd = (const char*)(intptr_t)needle;
    const char* r = strstr(h, nd);
    if (!r) return -1;
    return (int64_t)(r - h);
}

int64_t __builtin_to_lower(int64_t s) {
    const char* p = (const char*)(intptr_t)s;
    int64_t n = (int64_t)strlen(p);
    char* out = (char*)malloc((size_t)n + 1);
    if (!out) return 0;
    for (int64_t i = 0; i < n; i++) out[i] = (char)tolower((unsigned char)p[i]);
    out[n] = '\0';
    return (int64_t)(intptr_t)out;
}

int64_t __builtin_to_upper(int64_t s) {
    const char* p = (const char*)(intptr_t)s;
    int64_t n = (int64_t)strlen(p);
    char* out = (char*)malloc((size_t)n + 1);
    if (!out) return 0;
    for (int64_t i = 0; i < n; i++) out[i] = (char)toupper((unsigned char)p[i]);
    out[n] = '\0';
    return (int64_t)(intptr_t)out;
}

int64_t __builtin_trim(int64_t s) {
    const char* p = (const char*)(intptr_t)s;
    int64_t n = (int64_t)strlen(p);
    int64_t b = 0;
    int64_t e = n;
    while (b < e && isspace((unsigned char)p[b])) b++;
    while (e > b && isspace((unsigned char)p[e - 1])) e--;
    int64_t len = e - b;
    char* out = (char*)malloc((size_t)len + 1);
    if (!out) return 0;
    memcpy(out, p + b, (size_t)len);
    out[len] = '\0';
    return (int64_t)(intptr_t)out;
}

int64_t __builtin_replace(int64_t s, int64_t from, int64_t to) {
    const char* p = (const char*)(intptr_t)s;
    const char* f = (const char*)(intptr_t)from;
    const char* t = (const char*)(intptr_t)to;
    if (!f || !*f) {
        int64_t n = (int64_t)strlen(p);
        char* out = (char*)malloc((size_t)n + 1);
        if (!out) return 0;
        strcpy(out, p);
        return (int64_t)(intptr_t)out;
    }
    int64_t flen = (int64_t)strlen(f);
    int64_t tlen = (int64_t)strlen(t);
    /* eerste pass: tel voorkomens */
    int64_t count = 0;
    const char* cur = p;
    const char* hit;
    while ((hit = strstr(cur, f)) != NULL) {
        count++;
        cur = hit + flen;
    }
    int64_t outlen = (int64_t)strlen(p) + count * (tlen - flen);
    char* out = (char*)malloc((size_t)outlen + 1);
    if (!out) return 0;
    char* w = out;
    cur = p;
    while ((hit = strstr(cur, f)) != NULL) {
        memcpy(w, cur, (size_t)(hit - cur));
        w += hit - cur;
        memcpy(w, t, (size_t)tlen);
        w += tlen;
        cur = hit + flen;
    }
    strcpy(w, cur);
    return (int64_t)(intptr_t)out;
}

/* __builtin_string_char_code(s, i) — char-code op index; zelfde semantiek
 * als nc_char_code/nc_char_at (nc_runtime_min.c): (unsigned char)s[i]. */
int64_t __builtin_string_char_code(int64_t s, int64_t i) {
    const char* p = (const char*)(intptr_t)s;
    if (!p) return 0;
    return (int64_t)(unsigned char)p[i];
}

/* == Kleine runtime-primitieves (internal-ref stap-2 vervolg) =================
 * Dezelfde 9 symbolen die de inc-IR als extern declareert en die in de
 * dylib-build uit nc_runtime_min.c komen. Hier opgenomen omdat min.c niet
 * heel meelinkbaar is in de exe-route: het deelt noodle_alloc/noodle_free/
 * _nc_fcmp_i met ndb_fast_stubs.c en print_str/string_equals/__abs/... met
 * nc_runtime_strings.c (132-dup-klasse, gemeten 18okt link_full.log).
 * Semantiek 1:1 overgenomen uit nc_runtime_min.c (regelnummers daar). */

#include <setjmp.h>
#include <stdio.h>
#include <unistd.h>
#include <time.h>
#if defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L  /* clock_gettime zichtbaar op macOS */
#endif

/* __nc_last_error(): laatste exception-code; -1 = geen (min.c:~2230). */
static int64_t __ncs_last_exception_code = -1;
int64_t __nc_last_error(void) { return __ncs_last_exception_code; }

/* __nc_last_error_name(): naam van exception (min.c __nc_exception_name). */
static const char* __ncs_exception_name(int64_t code) {
    switch (code) {
        case 1: return "Exception";
        case 2: return "ValueError";
        case 3: return "TypeError";
        case 4: return "KeyError";
        case 5: return "RuntimeError";
        case 6: return "ZeroDivisionError";
        case 7: return "IOError";
        case 8: return "FileNotFoundError";
        case 9: return "NotImplementedError";
        default: return "UnknownError";
    }
}
int64_t __nc_last_error_name(void) {
    return (int64_t)(intptr_t)__ncs_exception_name(__ncs_last_exception_code);
}

/* __nc_throw(code): buiten try-blok = exit met code (min.c-longjmp-pad
 * is niet nodig: inc-IR gebruikt geen __nc_push_jmp, gemeten 0 refs). */
int64_t __nc_throw(int64_t code) {
    __ncs_last_exception_code = code;
    fprintf(stderr, "NC: uncaught exception %lld (%s)\n",
            (long long)code, __ncs_exception_name(code));
    exit(1);
}

/* nc_int_to_float(v): int -> float bits (min.c:~2320). */
int64_t nc_int_to_float(int64_t v) {
    double d = (double)v;
    int64_t out;
    memcpy(&out, &d, 8);
    return out;
}

/* nc_sleep_ms(ms): slaap, cap 3s per iteratie (min.c:2364, internal-ref). */
void nc_sleep_ms(int64_t ms) {
    if (ms > 0) {
        useconds_t us = (ms > 3000000) ? 3000000 : (useconds_t)(ms * 1000);
        usleep(us);
    }
}

/* nc_strequals(a,b): strcmp==0, NULL->"" (min.c). */
int64_t nc_strequals(int64_t a_ptr, int64_t b_ptr) {
    const char* a = (const char*)(intptr_t)a_ptr;
    const char* b = (const char*)(intptr_t)b_ptr;
    if (!a) a = "";
    if (!b) b = "";
    return (int64_t)(strcmp(a, b) == 0);
}

/* nc_time_ms(): monotone klok in ms (min.c NC_WEAK, POSIX-route). */
int64_t nc_time_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

/* print_str(ptr): NC print() op string (min.c:457). */
void print_str(int64_t ptr) {
    if (ptr) printf("%s\n", (const char*)(intptr_t)ptr);
}

/* string_equals(a,b): delegate naar __nc_string_equals-semantiek (min.c). */
int64_t string_equals(int64_t a, int64_t b) { return nc_strequals(a, b); }
