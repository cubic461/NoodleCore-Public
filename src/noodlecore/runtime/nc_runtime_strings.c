/*
 * nc_runtime_strings.c — String + float helper runtime functions
 *
 * These functions are NOT in nc_runtime_inline.ll, so they can be safely
 * linked alongside it without duplicate symbol errors.
 *
 * Used by: LLVM backend (linked with nc_runtime_inline.ll)
 * Also linked by: C backend (via nc_runtime_min.c which has copies —
 *   but when both are linked, this file provides the string functions)
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

/* =========================================================================
 * String operations
 * ========================================================================= */

int64_t __nc_string_concat(int64_t a, int64_t b) {
    const char* sa = (const char*)(intptr_t)a;
    const char* sb = (const char*)(intptr_t)b;
    if (!sa) sa = "";
    if (!sb) sb = "";
    size_t la = strlen(sa);
    size_t lb = strlen(sb);
    char* result = (char*)malloc(la + lb + 1);
    memcpy(result, sa, la);
    memcpy(result + la, sb, lb);
    result[la + lb] = '\0';
    return (int64_t)(intptr_t)result;
}

int64_t __nc_string_equals(int64_t a, int64_t b) {
    const char* sa = (const char*)(intptr_t)a;
    const char* sb = (const char*)(intptr_t)b;
    if (!sa && !sb) return 1;
    if (!sa || !sb) return 0;
    return (int64_t)(strcmp(sa, sb) == 0);
}

int64_t __nc_string_length(int64_t s) {
    if (!s) return 0;
    return (int64_t)strlen((const char*)(intptr_t)s);
}

int64_t __nc_string_char_at(int64_t s, int64_t idx) {
    if (!s) return 0;
    const char* str = (const char*)(intptr_t)s;
    int64_t len = (int64_t)strlen(str);
    if (idx < 0 || idx >= len) return 0;
    return (int64_t)(unsigned char)str[idx];
}

int64_t __nc_string_substring(int64_t s, int64_t start, int64_t end) {
    if (!s) return 0;
    const char* str = (const char*)(intptr_t)s;
    int64_t len = (int64_t)strlen(str);
    if (start < 0) start = 0;
    if (end > len) end = len;
    if (start >= end) {
        char* empty = (char*)malloc(1);
        empty[0] = '\0';
        return (int64_t)(intptr_t)empty;
    }
    int64_t sublen = end - start;
    char* result = (char*)malloc(sublen + 1);
    memcpy(result, str + start, sublen);
    result[sublen] = '\0';
    return (int64_t)(intptr_t)result;
}

int64_t __nc_string_index_of(int64_t haystack, int64_t needle) {
    if (!haystack || !needle) return -1;
    const char* h = (const char*)(intptr_t)haystack;
    const char* n = (const char*)(intptr_t)needle;
    const char* found = strstr(h, n);
    if (!found) return -1;
    return (int64_t)(found - h);
}

int64_t __nc_int_to_string(int64_t n) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%lld", (long long)n);
    char* result = (char*)malloc(strlen(buf) + 1);
    strcpy(result, buf);
    return (int64_t)(intptr_t)result;
}

/* NC aliases */
int64_t string_concat(int64_t a, int64_t b) { return __nc_string_concat(a, b); }
int64_t string_equals(int64_t a, int64_t b) { return __nc_string_equals(a, b); }
int64_t length(int64_t s) { return __nc_string_length(s); }
int64_t char_at(int64_t s, int64_t idx) { return __nc_string_char_at(s, idx); }
int64_t substring(int64_t s, int64_t start, int64_t end) { return __nc_string_substring(s, start, end); }
int64_t index_of(int64_t h, int64_t n) { return __nc_string_index_of(h, n); }
int64_t to_string(int64_t n) { return __nc_int_to_string(n); }

/* =========================================================================
 * Float helpers (used by C backend)
 * ========================================================================= */

int64_t _nc_to_float(int64_t v) {
    double d = (double)v;
    int64_t out;
    memcpy(&out, &d, 8);
    return out;
}

int64_t _nc_to_int(int64_t v) {
    double d;
    memcpy(&d, &v, 8);
    return (int64_t)d;
}

int64_t _nc_fcmp_i(int64_t op, int64_t a, int64_t b) {
    double da, db;
    memcpy(&da, &a, 8);
    memcpy(&db, &b, 8);
    switch (op) {
        case 0: return da == db ? 1 : 0;
        case 1: return da != db ? 1 : 0;
        case 2: return da <  db ? 1 : 0;
        case 3: return da >  db ? 1 : 0;
        case 4: return da <= db ? 1 : 0;
        case 5: return da >= db ? 1 : 0;
        default: return 0;
    }
}

int64_t _nc_fadd(int64_t a, int64_t b) {
    double da, db, dr;
    memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = da + db;
    int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t _nc_fsub(int64_t a, int64_t b) {
    double da, db, dr;
    memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = da - db;
    int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t _nc_fmul(int64_t a, int64_t b) {
    double da, db, dr;
    memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = da * db;
    int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t _nc_fdiv(int64_t a, int64_t b) {
    double da, db, dr;
    memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = da / db;
    int64_t out; memcpy(&out, &dr, 8); return out;
}

/* Print functions (for LLVM backend)
 * nc_print_int is already in nc_runtime_inline.ll, so we only add
 * nc_print_str, nc_print_nl, and the NC print() dispatch aliases here.
 */
#include <stdio.h>
extern void nc_print_int(int64_t value);  /* defined in nc_runtime_inline.ll */
/* printf_int — called by nc_print_int in nc_runtime_inline.ll */
void printf_int(int64_t value) {
    printf("%lld\n", (long long)value);
}
void nc_print_str(int64_t ptr) {
    if (ptr) {
        const char* str = (const char*)(intptr_t)ptr;
        printf("%s\n", str);
    }
}
void nc_print_nl(void) {
    printf("\n");
}
/* NC print() dispatch aliases */
void print_str(int64_t ptr) { nc_print_str(ptr); }
/* print_int dispatches to nc_print_int (defined in nc_runtime_inline.ll) */
void print_int(int64_t val) { nc_print_int(val); }
void print_nl(void) { nc_print_nl(); }

/* Utility functions for transpiled Python code */
int64_t __abs(int64_t v) { return v < 0 ? -v : v; }
int64_t __min(int64_t a, int64_t b) { return a < b ? a : b; }
int64_t __max(int64_t a, int64_t b) { return a > b ? a : b; }
int64_t __pow(int64_t base, int64_t exp) {
    int64_t result = 1;
    while (exp > 0) {
        if (exp & 1) result *= base;
        base *= base;
        exp >>= 1;
    }
    return result;
}

/* Array utility functions */
int64_t __array_sum(int64_t ptr, int64_t n) {
    int64_t* arr = (int64_t*)(intptr_t)ptr;
    int64_t s = 0;
    for (int64_t i = 0; i < n; i++) s += arr[i];
    return s;
}

int64_t __array_any(int64_t ptr, int64_t n) {
    int64_t* arr = (int64_t*)(intptr_t)ptr;
    for (int64_t i = 0; i < n; i++) {
        if (arr[i] != 0) return 1;
    }
    return 0;
}

int64_t __array_all(int64_t ptr, int64_t n) {
    int64_t* arr = (int64_t*)(intptr_t)ptr;
    for (int64_t i = 0; i < n; i++) {
        if (arr[i] == 0) return 0;
    }
    return 1;
}

int64_t __array_sort(int64_t ptr, int64_t n) {
    int64_t* arr = (int64_t*)(intptr_t)ptr;
    for (int64_t i = 1; i < n; i++) {
        int64_t key = arr[i];
        int64_t j = i - 1;
        while (j >= 0 && arr[j] > key) {
            arr[j+1] = arr[j];
            j--;
        }
        arr[j+1] = key;
    }
    return ptr;
}

int64_t string_repeat(int64_t ptr, int64_t count) {
    if (!ptr || count <= 0) return 0;
    const char* s = (const char*)ptr;
    int64_t slen = strlen(s);
    char* result = (char*)malloc(slen * count + 1);
    for (int64_t i = 0; i < count; i++) {
        memcpy(result + i * slen, s, slen);
    }
    result[slen * count] = '\0';
    return (int64_t)result;
}

int64_t string_join(int64_t sep_ptr, int64_t arr_ptr, int64_t n) {
    const char* sep = (const char*)sep_ptr;
    int64_t* arr = (int64_t*)(intptr_t)arr_ptr;
    if (!sep || n <= 0) return (int64_t)strdup("");
    int64_t sep_len = strlen(sep);
    int64_t total = 1;
    for (int64_t i = 0; i < n; i++) {
        if (arr[i]) total += strlen((const char*)(intptr_t)arr[i]);
        if (i < n - 1) total += sep_len;
    }
    char* result = (char*)malloc(total);
    result[0] = '\0';
    for (int64_t i = 0; i < n; i++) {
        if (arr[i]) strcat(result, (const char*)(intptr_t)arr[i]);
        if (i < n - 1) strcat(result, sep);
    }
    return (int64_t)result;
}

int64_t string_upper(int64_t ptr) {
    if (!ptr) return 0;
    char* s = (char*)(intptr_t)ptr;
    int64_t len = (int64_t)strlen(s);
    char* out = (char*)malloc(len + 1);
    for (int64_t i = 0; i < len; i++) {
        char c = s[i];
        out[i] = (c >= 'a' && c <= 'z') ? c - 32 : c;
    }
    out[len] = '\0';
    return (int64_t)(intptr_t)out;
}
int64_t string_lower(int64_t ptr) {
    if (!ptr) return 0;
    char* s = (char*)(intptr_t)ptr;
    int64_t len = (int64_t)strlen(s);
    char* out = (char*)malloc(len + 1);
    for (int64_t i = 0; i < len; i++) {
        char c = s[i];
        out[i] = (c >= 'A' && c <= 'Z') ? c + 32 : c;
    }
    out[len] = '\0';
    return (int64_t)(intptr_t)out;
}
int64_t string_trim(int64_t ptr) {
    if (!ptr) return 0;
    char* s = (char*)(intptr_t)ptr;
    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
    int64_t len = (int64_t)strlen(s);
    while (len > 0 && (s[len-1] == ' ' || s[len-1] == '\t' || s[len-1] == '\n' || s[len-1] == '\r'))
        len--;
    char* out = (char*)malloc(len + 1);
    memcpy(out, s, len);
    out[len] = '\0';
    return (int64_t)(intptr_t)out;
}
int64_t string_starts_with(int64_t ptr, int64_t prefix_ptr) {
    if (!ptr || !prefix_ptr) return 0;
    const char* s = (const char*)(intptr_t)ptr;
    const char* prefix = (const char*)(intptr_t)prefix_ptr;
    return (int64_t)(strncmp(s, prefix, strlen(prefix)) == 0);
}
int64_t string_ends_with(int64_t ptr, int64_t suffix_ptr) {
    if (!ptr || !suffix_ptr) return 0;
    const char* s = (const char*)(intptr_t)ptr;
    const char* suffix = (const char*)(intptr_t)suffix_ptr;
    int64_t slen = (int64_t)strlen(s);
    int64_t suflen = (int64_t)strlen(suffix);
    if (suflen > slen) return 0;
    return (int64_t)(strcmp(s + slen - suflen, suffix) == 0);
}
int64_t string_contains(int64_t ptr, int64_t sub_ptr) {
    if (!ptr || !sub_ptr) return 0;
    const char* s = (const char*)(intptr_t)ptr;
    const char* sub = (const char*)(intptr_t)sub_ptr;
    return (int64_t)(strstr(s, sub) != NULL);
}
