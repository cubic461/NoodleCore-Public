/*
 * nc_runtime_min.c — Minimal NC runtime for LLVM backend
 *
 * Provides the runtime functions that LLVM IR generates calls to.
 * This is the LLVM-path equivalent of the C-path runtime stubs.
 *
 * Build: clang -c nc_runtime_min.c -o nc_runtime_min.o
 */

#include <stdint.h>
#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <time.h>
#ifdef _WIN32
#include <windows.h>   /* internal-ref: QPC, Sleep, GetCurrentProcessId, GetModuleFileNameA */
#endif
#ifdef __linux__
#define _POSIX_C_SOURCE 200809L
#endif
#ifdef __APPLE__
#include <mach-o/dyld.h>  /* internal-ref: _NSGetExecutablePath (__builtin_exe_dir) */
#endif
#include <unistd.h>

/* internal-ref: MinGW/PE lost sterke refs niet op tegen weak-defs (PE heeft
 * geen ELF-weak semantiek: .weak.sym.__nc_set_args + weak undef blijven).
 * Op Windows: gewone sterke definities. */
#ifdef _WIN32
#define NC_WEAK
#else
/* internal-ref-intent: weak op ELF/Mach-O. De eerdere "#define NC_WEAK NC_WEAK"
 * was zelf-referentief en liet letterlijke NC_WEAK-tokens in de C-bron staan
 * (20 compile-errors op elk programma via nc_compile.sh, macOS+Linux).
 * Terug naar de bedoelde weak-attribuut-vorm. */
#define NC_WEAK __attribute__((weak))
#endif


/* internal-ref: localtime_r/gmtime_r zijn POSIX, geen MSVCRT/MinGW-standaard
 * (gedeeld static tm-object werkt voor NC's sequentiële datetime-calls;
 * r-varianten bestaan wél in winpthreads-headers maar niet in std msvcrt). */
#ifdef _WIN32
#define localtime_r(t, tm)   ((*(tm) = *(localtime(t))), (tm))
#define gmtime_r(t, tm)      ((*(tm) = *(gmtime(t))), (tm))
#define USECONDS_T_COMPAT
/* internal-ref: MinGW mkdir is _mkdir(path) 1-arg; 2-arg POSIX-vorm mapt
 * daarop (mode wordt genegeerd — Windows ACL's regelen dat zelf). */
#include <direct.h>
#ifndef NC_MINGW_MDIR
#define NC_MINGW_MDIR
static inline int nc_mkdir_2arg(const char* p, int mode) {
    (void)mode;
    return _mkdir(p);
}
#define mkdir(path, mode) nc_mkdir_2arg(path, mode)
#endif
#endif

/* =========================================================================
 * Command-line argument storage (set by main wrapper)
 * ========================================================================= */
static int __nc_argc = 0;
static char** __nc_argv_ptr = NULL;

void __nc_set_args(int argc, char** argv) {
    __nc_argc = argc;
    __nc_argv_ptr = argv;
}

/* internal-ref: TU-zichtbare readers voor de nc_runtime_builtins.h-stubs
 * (static inline forwarders). Niet-weak: altijd gedefinieerd. */
int64_t __nc_main_argc(void) {
    return (int64_t)__nc_argc;
}

int64_t __nc_main_argv(int64_t idx) {
    if (idx < 0 || idx >= __nc_argc || !__nc_argv_ptr) return 0;
    return (int64_t)(intptr_t)__nc_argv_ptr[idx];
}

NC_WEAK int64_t nc_argc(void) {
    return (int64_t)__nc_argc;
}

NC_WEAK int64_t nc_argv(int64_t idx) {
    if (idx < 0 || idx >= __nc_argc || !__nc_argv_ptr) return 0;
    return (int64_t)(intptr_t)__nc_argv_ptr[idx];
}


/* =========================================================================
 * Memory allocation
 * ========================================================================= */

/* alloc(n) — allocate n bytes, return pointer as int64_t.
 * PERF: Use malloc (NOT calloc). All NC callers init their fields explicitly.
 */
int64_t nc_alloc(int64_t n) {
    if (n <= 0) n = 1;
    void* ptr = malloc((size_t)n);
    if (!ptr) {
        fprintf(stderr, "nc_alloc: out of memory (requested %lld bytes)\n", (long long)n);
        exit(1);
    }
    return (int64_t)(intptr_t)ptr;
}

/* free(ptr) — free allocated memory */
void nc_free(int64_t ptr) {
    if (ptr) free((void*)(intptr_t)ptr);
}

/* =========================================================================
 * Exception handling (raise/throw)
 *
 * __nc_throw prints an error message and terminates the program.
 * In the future, with setjmp/longjmp support, it will longjmp back
 * to the nearest enclosing try block instead of exiting.
 *
 * code: 1=generic, 2=ValueError, 3=TypeError, 4=KeyError,
 *       5=RuntimeError, 6=ZeroDivisionError, 7=IOError,
 *       8=FileNotFoundError, 9=NotImplementedError
 * ========================================================================= */

static const char* __nc_exception_name(int64_t code) {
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
        default: return "Exception";
    }
}

/* Global exception jump buffer for try/catch.
 * When NULL, __nc_throw calls exit().
 * When set (via __nc_push_jmp), __nc_throw longjmps back. */
#include <setjmp.h>
static jmp_buf __nc_jmp_stack[32];  /* max 32 nested try blocks */
static int __nc_jmp_top = -1;      /* -1 = no active try */

int64_t __nc_push_jmp(void) {
    /* Push a new jump buffer, return 0 on first setjmp, non-zero on longjmp */
    __nc_jmp_top++;
    if (__nc_jmp_top >= 32) {
        fprintf(stderr, "NC: too many nested try blocks (max 32)\n");
        exit(1);
    }
    int64_t val = setjmp(__nc_jmp_stack[__nc_jmp_top]);
    if (val != 0) {
        /* We got here via longjmp — pop and return the exception code */
        __nc_jmp_top--;
    }
    return val;
}

void __nc_pop_jmp(void) {
    /* Pop jump buffer when leaving try block normally */
    if (__nc_jmp_top >= 0) __nc_jmp_top--;
}

/* Last exception code — set by __nc_throw, readable in catch blocks.
 * -1 = no exception has been thrown yet. */
static int64_t __nc_last_exception_code = -1;

int64_t __nc_last_error(void) {
    return __nc_last_exception_code;
}

const char* __nc_last_error_name(void) {
    return __nc_exception_name(__nc_last_exception_code);
}

int64_t __nc_throw(int64_t code) {
    /* Store code for catch blocks, then longjmp or exit */
    __nc_last_exception_code = code;
    const char* name = __nc_exception_name(code);
    if (__nc_jmp_top >= 0) {
        /* Inside try block — longjmp back */
        longjmp(__nc_jmp_stack[__nc_jmp_top], (int)code);
    }
    /* No try block — print and exit */
    fprintf(stderr, "NC Exception: %s (code %lld)\n", name, (long long)code);
    exit(1);
    return 0;  /* unreachable */
}

/* =========================================================================
 * Byte array access (get8/set8)
 * ========================================================================= */

int64_t nc_get8(int64_t ptr, int64_t index) {
    uint8_t* bytes = (uint8_t*)(intptr_t)ptr;
    return (int64_t)bytes[index];
}

void nc_set8(int64_t ptr, int64_t index, int64_t value) {
    uint8_t* bytes = (uint8_t*)(intptr_t)ptr;
    bytes[index] = (uint8_t)value;
}

/* =========================================================================
 * 64-bit array access (get64/set64)
 * ========================================================================= */

int64_t nc_get64(int64_t ptr, int64_t index) {
    int64_t* values = (int64_t*)(intptr_t)ptr;
    return values[index];
}

void nc_set64(int64_t ptr, int64_t index, int64_t value) {
    int64_t* values = (int64_t*)(intptr_t)ptr;
    values[index] = value;
}

/* =========================================================================
 * Float array access (getf32/setf32, getf64/setf64)
 * ========================================================================= */

float nc_getf32(int64_t ptr, int64_t index) {
    float* values = (float*)(intptr_t)ptr;
    return values[index];
}

void nc_setf32(int64_t ptr, int64_t index, float value) {
    float* values = (float*)(intptr_t)ptr;
    values[index] = value;
}

double nc_getf64(int64_t ptr, int64_t index) {
    double* values = (double*)(intptr_t)ptr;
    return values[index];
}

void nc_setf64(int64_t ptr, int64_t index, double value) {
    double* values = (double*)(intptr_t)ptr;
    values[index] = value;
}

/* =========================================================================
 * Print (integer/string)
 * ========================================================================= */

void nc_print_int(int64_t value) {
    printf("%lld\n", (long long)value);
}

void nc_print_str(int64_t ptr) {
    if (ptr) {
        const char* str = (const char*)(intptr_t)ptr;
        printf("%s\n", str);
    }
}

/* =========================================================================
 * assert (internal-ref): NC stdlib test-functions call assert(cond, msg) as a
 * plain call, but C's assert() is an assert.h macro, not a linkable symbol,
 * so the final link fails with "Undefined symbols: _assert". Standard
 * semantics: message to stderr + exit(1) when the condition is false.
 * ========================================================================= */
int64_t assert(int64_t condition, int64_t message_ptr) {
    if (!condition) {
        const char* msg = (const char*)(intptr_t)message_ptr;
        fprintf(stderr, "assertion failed: %s\n", msg ? msg : "(null)");
        exit(1);
    }
    return 0;
}

/* =========================================================================
 * File I/O (read_file, write_file)
 * ========================================================================= */
NC_WEAK int64_t read_file(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    FILE* f = fopen(path, "r");
    if (!f) return 0;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* buf = (char*)malloc(size + 1);
    if (!buf) { fclose(f); return 0; }
    size_t n = fread(buf, 1, size, f);
    buf[n] = 0;
    fclose(f);
    return (int64_t)(intptr_t)buf;
}

NC_WEAK int64_t write_file(int64_t path_ptr, int64_t content_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    const char* content = (const char*)(intptr_t)content_ptr;
    if (!path || !content) return 0;
    FILE* f = fopen(path, "w");
    if (!f) return 0;
    int64_t result = (int64_t)fprintf(f, "%s", content);
    fclose(f);
    return result;
}

/* =========================================================================
 * NC function name aliases — matches what llvm_generator.py emits
 *
 * The LLVM IR generator uses the raw .nc function names (alloc, get8, set8).
 * These aliases map them to our implementations.
 * ========================================================================= */

/* Primary names used by llvm_generator.py.
 * These are NON-static because generated C code references them via extern.
 * nc_to_c.py renames 'alloc' → 'noodle_alloc' at the C level. */
int64_t alloc(int64_t n) { return nc_alloc(n); }
static void free_mem(int64_t ptr) { nc_free(ptr); }
static int64_t get8(int64_t ptr, int64_t index) { return nc_get8(ptr, index); }
static void set8(int64_t ptr, int64_t index, int64_t value) { nc_set8(ptr, index, value); }
static int64_t get64(int64_t ptr, int64_t index) { return nc_get64(ptr, index); }
static void set64(int64_t ptr, int64_t index, int64_t value) { nc_set64(ptr, index, value); }

/* get/set = 64-bit array access (primary NC array API) */
static int64_t get(int64_t ptr, int64_t index) { return nc_get64(ptr, index); }
static void set(int64_t ptr, int64_t index, int64_t value) { nc_set64(ptr, index, value); }

/* C-transpiler aliases — nc_to_c.py declares these as extern.
 * weak: NC stdlib modules may define their own alloc/free which overrides these.
 * internal-ref: noodle_alloc = BYTES + zero-init (nieuwe standaard; de compiler
 * emitteert noodle_alloc((n+2)*8) voor alloc(n)=n elementen en noodle_alloc(n)
 * voor alloc_bytes(n)). Oude signatuur (int64_t*, n=elementen*8 impliciet)
 * verwijderd — mismatch met de nieuwe extern-decl was link-UB. */
NC_WEAK int64_t noodle_alloc(int64_t bytes) {
    if (bytes <= 0) bytes = 1;
    void* p = calloc(1, (size_t)bytes);
    if (!p) { fprintf(stderr, "noodle_alloc: OOM (%lld bytes)\n", (long long)bytes); exit(1); }
    return (int64_t)(intptr_t)p;
}
NC_WEAK void noodle_free(int64_t ptr) { nc_free(ptr); }

/* vec_dot = SIMD dot product (returns i64 sum of element-wise products) */
int64_t vec_dot(int64_t a_ptr, int64_t b_ptr, int64_t n) {
    int64_t* a = (int64_t*)(intptr_t)a_ptr;
    int64_t* b = (int64_t*)(intptr_t)b_ptr;
    int64_t sum = 0;
    for (int64_t i = 0; i < n; i++) {
        sum += a[i] * b[i];
    }
    return sum;
}

/* =========================================================================
 * String operations
 * ========================================================================= */

/* string_concat(a, b) — concatenate two strings, returns new string as i64 ptr */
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

/* string_equals(a, b) — compare two strings, returns 1 if equal, 0 if not */
int64_t __nc_string_equals(int64_t a, int64_t b) {
    const char* sa = (const char*)(intptr_t)a;
    const char* sb = (const char*)(intptr_t)b;
    if (!sa && !sb) return 1;
    if (!sa || !sb) return 0;
    return (int64_t)(strcmp(sa, sb) == 0);
}

/* string_length(s) — return length of string */
int64_t __nc_string_length(int64_t s) {
    if (!s) return 0;
    return (int64_t)strlen((const char*)(intptr_t)s);
}

/* string_char_at(s, idx) — return ASCII value of char at index */
int64_t __nc_string_char_at(int64_t s, int64_t idx) {
    if (!s) return 0;
    const char* str = (const char*)(intptr_t)s;
    int64_t len = (int64_t)strlen(str);
    if (idx < 0 || idx >= len) return 0;
    return (int64_t)(unsigned char)str[idx];
}

/* string_substring(s, start, end) — return new substring */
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

/* string_index_of(haystack, needle) — find first occurrence, -1 if not found */
int64_t __nc_string_index_of(int64_t haystack, int64_t needle) {
    if (!haystack || !needle) return -1;
    const char* h = (const char*)(intptr_t)haystack;
    const char* n = (const char*)(intptr_t)needle;
    const char* found = strstr(h, n);
    if (!found) return -1;
    return (int64_t)(found - h);
}

/* int_to_string(n) — convert integer to string.
 * Uses a thread-local ring buffer to avoid malloc per call.
 * The returned pointer is valid until the next N calls. */
#define NC_ITS_POOL_SIZE 1024
static __thread char _nc_its_pool[NC_ITS_POOL_SIZE][24];
static __thread int _nc_its_idx = 0;

int64_t __nc_int_to_string(int64_t n) {
    char* buf = _nc_its_pool[_nc_its_idx];
    _nc_its_idx = (_nc_its_idx + 1) & (NC_ITS_POOL_SIZE - 1);
    snprintf(buf, 24, "%lld", (long long)n);
    return (int64_t)(intptr_t)buf;
}

/* NC aliases — both bare and __nc_ prefixed names resolve to the same impl.
 * The __nc_ prefixed names are what nc_to_c.py RUNTIME_RENAME_MAP maps to.
 * NOTE: Made static to avoid duplicate symbols with NC stdlib modules (.nc). */
static int64_t string_concat(int64_t a, int64_t b) { return __nc_string_concat(a, b); }
static int64_t string_equals(int64_t a, int64_t b) { return __nc_string_equals(a, b); }
static int64_t length(int64_t s) { return __nc_string_length(s); }
static int64_t char_at(int64_t s, int64_t idx) { return __nc_string_char_at(s, idx); }
static int64_t substring(int64_t s, int64_t start, int64_t end) { return __nc_string_substring(s, start, end); }
static int64_t index_of(int64_t h, int64_t n) { return __nc_string_index_of(h, n); }
static int64_t to_string(int64_t n) { return __nc_int_to_string(n); }

/* =========================================================================
 * Print and I/O
 * ========================================================================= */
int64_t print(int64_t val) {
    printf("%lld\n", (long long)val);
    return 0;
}

int64_t print_str_impl(int64_t ptr) {
    if (ptr) {
        const char* str = (const char*)(intptr_t)ptr;
        printf("%s\n", str);
    }
    return 0;
}

/* print_nl — print newline */
void nc_print_nl(void) {
    printf("\n");
}

/* print aliases — dispatch from NC print() */
void print_str(int64_t ptr) { nc_print_str(ptr); }
void print_int(int64_t val, ...) { nc_print_int(val); }
void print_nl(void) { nc_print_nl(); }

/* length — string length (when applied to string) */
int64_t nc_str_len(int64_t ptr) {
    if (!ptr) return 0;
    return (int64_t)strlen((const char*)(intptr_t)ptr);
}

/* =========================================================================
 * Float conversion helpers
 * ========================================================================= */

/* to_float: convert int to float bits */
static inline int64_t _nc_to_float(int64_t v) {
    union { double d; int64_t i; } u;
    u.d = (double)v;
    return u.i;
}

/* to_int: convert float bits to int */
int64_t _nc_to_int(int64_t v) {
    double d;
    memcpy(&d, &v, 8);
    return (int64_t)d;
}

/* =========================================================================
 * Float comparison: _nc_fcmp_i(op, a, b)
 * op: 0===, 1=!=, 2=<, 3=>, 4=<=, 5=>=
 * a, b: IEEE 754 double bit patterns stored as int64_t
 * Returns: 1 if true, 0 if false
 * ========================================================================= */
int64_t _nc_fcmp_i(int64_t op, int64_t a, int64_t b) {
    union { double d; int64_t i; } ua, ub;
    ua.i = a; ub.i = b;
    double da = ua.d, db = ub.d;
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

/* _nc_fadd/_nc_fsub/_nc_fmul/_nc_fdiv: float arithmetic on bit patterns.
 * Used by C backend. The LLVM backend uses native double arithmetic.
 * static inline so the compiler optimizes to native SSE instructions. */
int64_t _nc_fadd(int64_t a, int64_t b) {
    union { double d; int64_t i; } ua, ub, ur;
    ua.i = a; ub.i = b;
    ur.d = ua.d + ub.d;
    return ur.i;
}
int64_t _nc_fsub(int64_t a, int64_t b) {
    union { double d; int64_t i; } ua, ub, ur;
    ua.i = a; ub.i = b;
    ur.d = ua.d - ub.d;
    return ur.i;
}
int64_t _nc_fmul(int64_t a, int64_t b) {
    union { double d; int64_t i; } ua, ub, ur;
    ua.i = a; ub.i = b;
    ur.d = ua.d * ub.d;
    return ur.i;
}
int64_t _nc_fdiv(int64_t a, int64_t b) {
    union { double d; int64_t i; } ua, ub, ur;
    ua.i = a; ub.i = b;
    ur.d = ua.d / ub.d;
    return ur.i;
}

/* Remove the wrapper - the actual functions below are already public */

/* =========================================================================
 * Utility functions for transpiled Python code
 * ========================================================================= */
int64_t __abs(int64_t v) { return v < 0 ? -v : v; }
#undef __min
#undef __max
int64_t __min(int64_t a, int64_t b) { return a < b ? a : b; }
int64_t __max(int64_t a, int64_t b) { return a > b ? a : b; }
/* internal-ref: __pow is een glibc-reserved identifier (mathcalls.h) — op
 * Linux geeft dat 'conflicting types for __pow'. De codegen gebruikt
 * nc_pow_impl (RENAME_MAP pow->nc_pow_impl, static inline in de
 * gegenereerde C via nc_runtime_builtins.h). __pow hier dus alleen
 * buiten Linux voor backward compat. */
#ifndef __linux__
int64_t __pow(int64_t base, int64_t exp) {
    int64_t result = 1;
    while (exp > 0) {
        if (exp & 1) result *= base;
        base *= base;
        exp >>= 1;
    }
    return result;
}
#endif

/* Array utility functions for transpiled Python code. */
/* NC passes pointers as int64_t, so we accept and cast. */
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

/* In-place insertion sort, returns the array pointer. */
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

/* String repeat: "ab" * 3 → "ababab" */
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

/* String join: sep.join([a,b,c]) → "a,b,c"
 * Optimized: single pass with tracking offset instead of strcat (O(n) not O(n²)) */
int64_t string_join(int64_t sep_ptr, int64_t arr_ptr, int64_t n) {
    const char* sep = (const char*)sep_ptr;
    int64_t* arr = (int64_t*)(intptr_t)arr_ptr;
    if (!sep || n <= 0) return (int64_t)strdup("");

    /* Calculate total length */
    int64_t sep_len = strlen(sep);
    int64_t total = 1; /* null terminator */
    for (int64_t i = 0; i < n; i++) {
        if (arr[i]) total += strlen((const char*)(intptr_t)arr[i]);
        if (i < n - 1) total += sep_len;
    }

    char* result = (char*)malloc(total);
    int64_t offset = 0;
    for (int64_t i = 0; i < n; i++) {
        if (arr[i]) {
            const char* s = (const char*)(intptr_t)arr[i];
            int64_t slen = strlen(s);
            memcpy(result + offset, s, slen);
            offset += slen;
        }
        if (i < n - 1) {
            memcpy(result + offset, sep, sep_len);
            offset += sep_len;
        }
    }
    result[offset] = '\0';
    return (int64_t)result;
}

/* String utility functions for transpiled Python code.
 * NC strings are heap-allocated pointers (int64_t). */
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
    int64_t plen = (int64_t)strlen(prefix);
    int64_t slen = (int64_t)strlen(s);
    if (plen > slen) return 0;
    return (int64_t)(strncmp(s, prefix, plen) == 0);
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

/* =========================================================================
 * String split — NC self-hosting support
 * Layout: [magic:8][cap:8][len:8][ptr0, ptr1, ...]
 * Pointer returned points to element [0], len stored 16 bytes before.
 * ========================================================================= */

/* NC self-hosting: str() conversion and unwrap() helper */
NC_WEAK int64_t nc_str(int64_t v) {
    char* buf = (char*)malloc(32);
    snprintf(buf, 32, "%lld", (long long)v);
    return (int64_t)(intptr_t)buf;
}

NC_WEAK int64_t nc_unwrap(int64_t v) {
    return v;
}

/* NC self-hosting: chr() — int64 to single-char string */
NC_WEAK int64_t chr(int64_t code) {
    char* buf = (char*)malloc(5);
    /* Simple ASCII: 0-127 */
    if (code >= 0 && code < 128) {
        buf[0] = (char)code;
        buf[1] = '\0';
    } else {
        /* UTF-8 encoding for code points > 127 */
        if (code < 0x800) {
            buf[0] = (char)(0xC0 | (code >> 6));
            buf[1] = (char)(0x80 | (code & 0x3F));
            buf[2] = '\0';
        } else {
            buf[0] = (char)(0xE0 | (code >> 12));
            buf[1] = (char)(0x80 | ((code >> 6) & 0x3F));
            buf[2] = (char)(0x80 | (code & 0x3F));
            buf[3] = '\0';
        }
    }
    return (int64_t)(intptr_t)buf;
}

/* NC self-hosting: int_nc() — string to int64 */
NC_WEAK int64_t int_nc(int64_t str_handle) {
    const char* s = (const char*)(intptr_t)str_handle;
    if (!s) return 0;
    return (int64_t)strtoll(s, NULL, 10);
}

/* NC self-hosting: file_read() — read entire file as string */
NC_WEAK int64_t file_read(int64_t path_handle) {
    const char* path = (const char*)(intptr_t)path_handle;
    if (!path) return 0;
    FILE* f = fopen(path, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* buf = (char*)malloc(size + 1);
    if (!buf) { fclose(f); return 0; }
    fread(buf, 1, size, f);
    buf[size] = '\0';
    fclose(f);
    return (int64_t)(intptr_t)buf;
}


/* NC self-hosting: additional helpers for lexer.nc */
NC_WEAK int64_t nc___slice(int64_t s, int64_t start, int64_t end) {
    return __nc_string_substring(s, start, end);
}
NC_WEAK int64_t nc_is_some(int64_t v) { return v != 0 ? 1 : 0; }
NC_WEAK int64_t nc_lstrip(int64_t s) {
    const char* str = (const char*)(intptr_t)s;
    while (*str && isspace((unsigned char)*str)) str++;
    return (int64_t)(intptr_t)str;
}
NC_WEAK int64_t nc_pop(int64_t arr) {
    /* Pop: [len, cap, data...] — pointer to header start */
    int64_t* hdr = (int64_t*)(intptr_t)arr;
    int64_t length = hdr[0];
    if (length <= 0) return 0;
    hdr[0] = length - 1;
    return hdr[2 + length - 1];
}
NC_WEAK int64_t nc_push(int64_t arr, int64_t val) {
    /* Push to NC array: [len, cap, data...] — pointer to header start.
     * Auto-grows with realloc when capacity is exceeded.
     * Handles null (empty []) arrays by allocating fresh. */
    int64_t* hdr;
    int64_t length;
    int64_t cap;
    if (!arr) {
        hdr = (int64_t*)malloc((2 + 16) * sizeof(int64_t));
        if (!hdr) return 0;
        hdr[0] = 0;
        hdr[1] = 16;
        for (int i = 2; i < 18; i++) hdr[i] = 0;
        length = 0;
        cap = 16;
    } else {
        hdr = (int64_t*)(intptr_t)arr;
        length = hdr[0];
        cap = hdr[1];
    }
    /* Grow if needed: if cap <= length or cap == 0, realloc to 2x or 16 */
    int64_t needed = length + 1;
    if (cap < needed || cap == 0) {
        int64_t new_cap = cap == 0 ? 16 : cap * 2;
        int64_t new_size = (2 + new_cap) * sizeof(int64_t);
        int64_t* new_hdr = (int64_t*)realloc(hdr, new_size);
        if (!new_hdr) return arr;
        /* Zero new space */
        for (int64_t i = 2 + cap; i < 2 + new_cap; i++) new_hdr[i] = 0;
        new_hdr[1] = new_cap;
        hdr = new_hdr;
    }
    hdr[2 + length] = val;
    hdr[0] = length + 1;
    return (int64_t)(intptr_t)hdr;
}
NC_WEAK int64_t nc_starts_with(int64_t s, int64_t prefix) {
    const char* str = (const char*)(intptr_t)s;
    const char* pre = (const char*)(intptr_t)prefix;
    while (*pre) { if (*str++ != *pre++) return 0; }
    return 1;
}

NC_WEAK int64_t nc_split(int64_t str_handle, int64_t delim_handle) {
    const char* src = (const char*)(intptr_t)str_handle;
    const char* delim = (const char*)(intptr_t)delim_handle;
    if (!src) src = "";
    if (!delim || !*delim) {
        /* No delimiter: return single-element array [len, cap, data...]
         * Return pointer to header START because compiler indexing uses +2 offset */
        int64_t* hdr = (int64_t*)malloc(16 + 8);
        hdr[0] = 1;          /* length */
        hdr[1] = 1;          /* capacity */
        char* copy = strdup(src);
        hdr[2] = (int64_t)(intptr_t)copy;
        return (int64_t)(intptr_t)hdr;
    }
    /* Count parts */
    int64_t count = 1;
    const char* p = src;
    int64_t dlen = (int64_t)strlen(delim);
    while ((p = strstr(p, delim)) != NULL) { count++; p += dlen; }
    /* Alloc array: [len, cap, ptr0, ptr1, ...]
     * Return pointer to header START — compiler indexing uses +2 offset */
    int64_t* hdr = (int64_t*)malloc(16 + count * 8);
    hdr[0] = count;
    hdr[1] = count;
    int64_t* elems = hdr + 2;  /* fill starts at data section */
    /* Split */
    p = src;
    for (int64_t i = 0; i < count; i++) {
        const char* next = strstr(p, delim);
        int64_t plen = next ? (int64_t)(next - p) : (int64_t)strlen(p);
        char* copy = (char*)malloc(plen + 1);
        memcpy(copy, p, plen);
        copy[plen] = 0;
        elems[i] = (int64_t)(intptr_t)copy;
        if (next) p = next + dlen;
    }
    return (int64_t)(intptr_t)hdr;
}

/* =========================================================================
 * internal-ref: string/date runtime-helpers (upstream mappings)
 * Ontbraken volledig (nm-bewijs 22aug: 232 T-symbolen, geen één aanwezig)
 * → modules met UCase/Trim/Split/Hex/DateDiff-achtige calls link-faalde.
 * Conventies: strings = int64 handle → char*; arrays = [len][cap][data...]
 * met pointer naar header-start (zelfde layout als nc_split hierboven).
 * ========================================================================= */
NC_WEAK int64_t __nc_array_length(int64_t arr);      /* fwd: str_join gebruikt */
NC_WEAK int64_t array_length(int64_t arr);           /* fwd: idem (def hieronder) */

/* str_upper(s) / str_lower(s) — upper/lower, ASCII + Latin-1 */
NC_WEAK int64_t __nc_str_upper(int64_t s) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) return s;
    int64_t len = (int64_t)strlen(src);
    char* r = (char*)malloc((size_t)len + 1);
    if (!r) return s;
    for (int64_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c >= 'a' && c <= 'z') c -= 32;
        else if (c >= 0xE0 && c <= 0xFE && c != 0xF7) c -= 32;  /* Latin-1 */
        r[i] = (char)c;
    }
    r[len] = '\0';
    return (int64_t)(intptr_t)r;
}

NC_WEAK int64_t __nc_str_lower(int64_t s) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) return s;
    int64_t len = (int64_t)strlen(src);
    char* r = (char*)malloc((size_t)len + 1);
    if (!r) return s;
    for (int64_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c >= 'A' && c <= 'Z') c += 32;
        else if (c >= 0xC0 && c <= 0xDE && c != 0xD7) c += 32;  /* Latin-1 */
        r[i] = (char)c;
    }
    r[len] = '\0';
    return (int64_t)(intptr_t)r;
}

/* str_trim/ltrim/rtrim — spaties + tabs/newlines */
NC_WEAK int64_t __nc_str_ltrim(int64_t s) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) return s;
    while (*src == ' ' || *src == '\t' || *src == '\r' || *src == '\n') src++;
    return __nc_string_substring((int64_t)(intptr_t)src, 0, (int64_t)strlen(src));
}

NC_WEAK int64_t __nc_str_rtrim(int64_t s) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) return s;
    int64_t len = (int64_t)strlen(src);
    while (len > 0 && (src[len-1] == ' ' || src[len-1] == '\t' ||
                       src[len-1] == '\r' || src[len-1] == '\n')) len--;
    return __nc_string_substring(s, 0, len);
}

NC_WEAK int64_t __nc_str_trim(int64_t s) {
    return __nc_str_rtrim(__nc_str_ltrim(s));
}

/* str_reverse(s) — bytewise reverse */
NC_WEAK int64_t __nc_str_reverse(int64_t s) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) return s;
    int64_t len = (int64_t)strlen(src);
    char* r = (char*)malloc((size_t)len + 1);
    if (!r) return s;
    for (int64_t i = 0; i < len; i++) r[i] = src[len - 1 - i];
    r[len] = '\0';
    return (int64_t)(intptr_t)r;
}

/* str_repeat(s, n) — herhaal s n keer */
NC_WEAK int64_t __nc_str_repeat(int64_t s, int64_t count) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) src = "";
    int64_t slen = (int64_t)strlen(src);
    if (count < 0) count = 0;
    char* r = (char*)malloc((size_t)(count * (slen ? slen : 1)) + 1);
    if (!r) return s;
    int64_t pos = 0;
    for (int64_t i = 0; i < count; i++) {
        memcpy(r + pos, src, (size_t)slen);
        pos += slen;
    }
    r[pos] = '\0';
    return (int64_t)(intptr_t)r;
}

/* char_to_string(code): code → 1-teken string.
 * Deelt UTF-8-encoding met chr() hierboven. */
NC_WEAK int64_t __nc_char_to_string(int64_t code) {
    return chr(code);
}

/* str_split(s, delim) → [len][cap][ptr...]-array.
 * binary compare (bytewise eerste match),
 * net als strstr. Forward naar nc_split (zelfde layout, zelfde semantiek). */
NC_WEAK int64_t __nc_str_split(int64_t s, int64_t delim) {
    return nc_split(s, delim);
}

/* str_join(arr, sep): array van string-handles → string.
 * Layout [len][cap][data]; elementen zijn char*-handles. */
NC_WEAK int64_t __nc_str_join(int64_t arr, int64_t sep) {
    int64_t len = __nc_array_length(arr);
    const char* sep_s = (const char*)(intptr_t)sep;
    if (!sep_s) sep_s = "";
    int64_t sep_len = (int64_t)strlen(sep_s);
    /* Eerste pass: totale lengte */
    int64_t total = 1;
    int64_t* hdr = (int64_t*)(intptr_t)arr;
    for (int64_t i = 0; i < len; i++) {
        const char* el = (const char*)(intptr_t)hdr[2 + i];
        total += el ? (int64_t)strlen(el) : 0;
        if (i + 1 < len) total += sep_len;
    }
    char* r = (char*)malloc((size_t)total);
    if (!r) return 0;
    int64_t pos = 0;
    for (int64_t i = 0; i < len; i++) {
        const char* el = (const char*)(intptr_t)hdr[2 + i];
        if (el) {
            int64_t el_len = (int64_t)strlen(el);
            memcpy(r + pos, el, (size_t)el_len);
            pos += el_len;
        }
        if (i + 1 < len) {
            memcpy(r + pos, sep_s, (size_t)sep_len);
            pos += sep_len;
        }
    }
    r[pos] = '\0';
    return (int64_t)(intptr_t)r;
}

/* array_length(arr) — element-telling / iteratie-emulatie.
 * [len][cap][data]-layout; string-fallback identiek aan array_length(). */
NC_WEAK int64_t __nc_array_length(int64_t arr) {
    return array_length(arr);
}

/* to_hex(v) / to_oct(v) — unsigned interpretatie */
NC_WEAK int64_t __nc_to_hex(int64_t v) {
    char* buf = (char*)malloc(20);
    if (!buf) return 0;
    snprintf(buf, 20, "%llX", (unsigned long long)v);
    return (int64_t)(intptr_t)buf;
}

NC_WEAK int64_t __nc_to_oct(int64_t v) {
    char* buf = (char*)malloc(24);
    if (!buf) return 0;
    snprintf(buf, 24, "%llo", (unsigned long long)v);
    return (int64_t)(intptr_t)buf;
}

/* is_numeric(s): volledige string is getal (trim toegestaan;
 * leading/trailing spaces mag, lege string = False). */
NC_WEAK int64_t __nc_is_numeric(int64_t s) {
    const char* p = (const char*)(intptr_t)s;
    if (!p) return 0;
    while (*p == ' ' || *p == '\t') p++;
    if (*p == '\0') return 0;
    const char* start = p;
    if (*p == '+' || *p == '-') p++;
    int digits = 0, dots = 0;
    for (; *p; p++) {
        if (*p >= '0' && *p <= '9') { digits++; continue; }
        if (*p == '.' && dots == 0) { dots++; continue; }
        break;  /* "&", "E5" etc. worden afgekeurd zonder type-suffix regels */
    }
    while (*p == ' ' || *p == '\t') p++;
    return (int64_t)(digits > 0 && *p == '\0' && p != start + ((*start == '+' || *start == '-') ? 1 : 0));
}

/* datediff(unit, d1, d2) — eenheden "d"/"m"/"yyyy"/"h"/"n"/"s".
 * unit = string-handle; d1/d2 = Unix-timestamps (seconden, zoals nc_datetime_*).
 * Retourneert d2 - d1 in gevraagde eenheid. */
NC_WEAK int64_t __nc_datediff(int64_t unit, int64_t d1, int64_t d2) {
    const char* u = (const char*)(intptr_t)unit;
    if (!u) return 0;
    if (strcmp(u, "s") == 0) return d2 - d1;
    if (strcmp(u, "n") == 0) return (d2 - d1) / 60;
    if (strcmp(u, "h") == 0) return (d2 - d1) / 3600;
    if (strcmp(u, "d") == 0) return (int64_t)(difftime((time_t)d2, (time_t)d1) / 86400.0 + ((d2 >= d1) ? 0.5 : -0.5));
    if (strcmp(u, "m") == 0 || strcmp(u, "yyyy") == 0) {
        struct tm tm1, tm2;
        time_t t1 = (time_t)d1, t2 = (time_t)d2;
        localtime_r(&t1, &tm1);
        localtime_r(&t2, &tm2);
        int64_t months = (tm2.tm_year - tm1.tm_year) * 12 + (tm2.tm_mon - tm1.tm_mon);
        /* Day-of-month correctie (geen "begonnen" maand meetellen) */
        if (months > 0 && (tm2.tm_mday < tm1.tm_mday)) months--;
        if (months < 0 && (tm2.tm_mday > tm1.tm_mday)) months++;
        if (strcmp(u, "yyyy") == 0) return months / 12;
        return months;
    }
    if (strcmp(u, "w") == 0 || strcmp(u, "ww") == 0) {
        /* w = weekdag-diff, ww = weken (verschil / 7, afgerond naar 0) */
        int64_t dd = (int64_t)(difftime((time_t)d2, (time_t)d1) / 86400.0 + ((d2 >= d1) ? 0.5 : -0.5));
        if (strcmp(u, "ww") == 0) return dd / 7;
        return dd;
    }
    return 0;
}

/* dateadd(unit, n, ts) — kalender-bewust voor
 * yyyy/q/m (mktime normaliseert maand-overflow), dag-based voor de rest.
 * ts = Unix-seconds (consistent met nc_datetime_*). */
NC_WEAK int64_t __nc_dateadd(int64_t unit, int64_t num, int64_t ts) {
    const char* u = (const char*)(intptr_t)unit;
    if (!u) return ts;
    int64_t months = 0;
    if (strcmp(u, "yyyy") == 0) months = num * 12;
    else if (strcmp(u, "q") == 0) months = num * 3;
    else if (strcmp(u, "m") == 0) months = num;
    if (months != 0 || strcmp(u, "yyyy") == 0 || strcmp(u, "q") == 0 || strcmp(u, "m") == 0) {
        time_t t = (time_t)ts;
        struct tm tm_v;
        localtime_r(&t, &tm_v);
        tm_v.tm_mon += (int)months;
        tm_v.tm_isdst = -1;
        time_t r = mktime(&tm_v);
        return (r == (time_t)-1) ? ts : (int64_t)r;
    }
    if (strcmp(u, "ww") == 0) return ts + num * 7 * 86400;
    if (strcmp(u, "w") == 0 || strcmp(u, "d") == 0 || strcmp(u, "y") == 0) return ts + num * 86400;
    if (strcmp(u, "h") == 0) return ts + num * 3600;
    if (strcmp(u, "n") == 0) return ts + num * 60;
    if (strcmp(u, "s") == 0) return ts + num;
    return ts;
}

/* datepart(unit, ts). ww = benaderde weeknummer
 * (yday/7+1; FirstFourDays-rule bewust buiten fase-0 gehouden). */
NC_WEAK int64_t __nc_datepart(int64_t unit, int64_t ts) {
    const char* u = (const char*)(intptr_t)unit;
    if (!u) return 0;
    time_t t = (time_t)ts;
    struct tm tm_v;
    localtime_r(&t, &tm_v);
    if (strcmp(u, "yyyy") == 0) return (int64_t)(tm_v.tm_year + 1900);
    if (strcmp(u, "q") == 0) return (int64_t)(tm_v.tm_mon / 3 + 1);
    if (strcmp(u, "m") == 0) return (int64_t)(tm_v.tm_mon + 1);
    if (strcmp(u, "d") == 0) return (int64_t)tm_v.tm_mday;
    if (strcmp(u, "y") == 0) return (int64_t)(tm_v.tm_yday + 1);
    if (strcmp(u, "w") == 0) return (int64_t)(tm_v.tm_wday + 1);  /* 1=zo .. 7=za */
    if (strcmp(u, "ww") == 0) return (int64_t)(tm_v.tm_yday / 7 + 1);
    if (strcmp(u, "h") == 0) return (int64_t)tm_v.tm_hour;
    if (strcmp(u, "n") == 0) return (int64_t)tm_v.tm_min;
    if (strcmp(u, "s") == 0) return (int64_t)tm_v.tm_sec;
    return 0;
}

/* dateserial(y, m, d) → Unix-seconds (lokale tijd,
 * locale datum-semantiek). */
NC_WEAK int64_t __nc_dateserial(int64_t y, int64_t m, int64_t d) {
    struct tm tm_v;
    memset(&tm_v, 0, sizeof(tm_v));
    tm_v.tm_year = (int)(y - 1900);
    tm_v.tm_mon = (int)(m - 1);
    tm_v.tm_mday = (int)d;
    tm_v.tm_isdst = -1;
    time_t t = mktime(&tm_v);
    if (t == (time_t)-1) return 0;
    return (int64_t)t;
}

/* datetimeserial(y, m, d, hh, mm, ss) — internal-ref: datetime-literal
 * #8/22/2026 2:30:00 PM# → exacte Unix-seconds. Aparte functie (i.p.v.
 * dateserial + sec) zodat transpiler-arithmetiek (dt + n = DAGEN) de
 * tijd-component niet als dagen kan herinterpreteren. */
NC_WEAK int64_t __nc_datetimeserial(int64_t y, int64_t m, int64_t d,
                                    int64_t hh, int64_t mi, int64_t ss) {
    struct tm tm_v;
    memset(&tm_v, 0, sizeof(tm_v));
    tm_v.tm_year = (int)(y - 1900);
    tm_v.tm_mon = (int)(m - 1);
    tm_v.tm_mday = (int)d;
    tm_v.tm_hour = (int)hh;
    tm_v.tm_min = (int)mi;
    tm_v.tm_sec = (int)ss;
    tm_v.tm_isdst = -1;
    time_t t = mktime(&tm_v);
    if (t == (time_t)-1) return 0;
    return (int64_t)t;
}

/* format_date(ts, fmt) — internal-ref: datum-notatie (ts, pattern) waar
 * dateExpr een Date is (int64 Unix-seconds, zie legacy-bron_to_nc _nc_type).
 * Ondersteunde patterns (case-insensitief): yyyy yy mm m dd d hh h nn n
 * ss s + letterlijke separators. 12-uurs AM/PM nog niet (fase 2). */
NC_WEAK int64_t __nc_format_date(int64_t ts, int64_t fmt_ptr) {
    const char* f = (const char*)(intptr_t)fmt_ptr;
    char* r = (char*)malloc(96);
    if (!r) return 0;
    if (!f) f = "dd/mm/yyyy";
    time_t t = (time_t)ts;
    struct tm tm_v;
    localtime_r(&t, &tm_v);
    char* o = r;
    const char* p = f;
    while (*p && (o - r) < 90) {
        if (strncasecmp(p, "yyyy", 4) == 0) {
            o += snprintf(o, 16, "%04d", tm_v.tm_year + 1900);
            p += 4;
        } else if (strncasecmp(p, "yy", 2) == 0) {
            o += snprintf(o, 8, "%02d", (tm_v.tm_year + 1900) % 100);
            p += 2;
        } else if (strncasecmp(p, "mm", 2) == 0) {
            o += snprintf(o, 8, "%02d", tm_v.tm_mon + 1);
            p += 2;
        } else if (strncasecmp(p, "dd", 2) == 0) {
            o += snprintf(o, 8, "%02d", tm_v.tm_mday);
            p += 2;
        } else if (strncasecmp(p, "hh", 2) == 0) {
            o += snprintf(o, 8, "%02d", tm_v.tm_hour);
            p += 2;
        } else if (strncasecmp(p, "nn", 2) == 0) {
            o += snprintf(o, 8, "%02d", tm_v.tm_min);
            p += 2;
        } else if (strncasecmp(p, "ss", 2) == 0) {
            o += snprintf(o, 8, "%02d", tm_v.tm_sec);
            p += 2;
        } else if (strncasecmp(p, "m", 1) == 0) {
            o += snprintf(o, 8, "%d", tm_v.tm_mon + 1);
            p += 1;
        } else if (strncasecmp(p, "d", 1) == 0) {
            o += snprintf(o, 8, "%d", tm_v.tm_mday);
            p += 1;
        } else if (strncasecmp(p, "h", 1) == 0) {
            o += snprintf(o, 8, "%d", tm_v.tm_hour);
            p += 1;
        } else if (strncasecmp(p, "n", 1) == 0) {
            o += snprintf(o, 8, "%d", tm_v.tm_min);
            p += 1;
        } else if (strncasecmp(p, "s", 1) == 0) {
            o += snprintf(o, 8, "%d", tm_v.tm_sec);
            p += 1;
        } else {
            *o++ = *p++;
        }
    }
    *o = '\0';
    return (int64_t)(intptr_t)r;
}

/* =========================================================================
 * internal-ref: Err-object emulatie (Err.Number/Description/Source, Clear,
 * Raise). Gedocumenteerde fase-1-semantiek: NC heeft geen exceptions —
 * raise logt naar stderr en beëindigt het programma (exit 1) zodat
 * fouten luid zijn i.p.v. stil doorgaan; Err.Number/Description zijn
 * globale state die de gegenereerde code leest/schrijft.
 * ========================================================================= */
static int64_t g_err_number = 0;
static char* g_err_description = NULL;   /* malloc'd kopie; NULL = "" */
static char* g_err_source = NULL;

/* err_number() / err_number_set(n) — Err.Number read/write */
NC_WEAK int64_t __nc_err_number(void) { return g_err_number; }
NC_WEAK void __nc_err_number_set(int64_t n) {
    g_err_number = n;
    if (n == 0 && g_err_description) { free(g_err_description); g_err_description = NULL; }
    if (n == 0 && g_err_source) { free(g_err_source); g_err_source = NULL; }
}

/* err_description() / err_description_set(s) — Err.Description read/write */
NC_WEAK int64_t __nc_err_description(void) {
    if (!g_err_description) {
        char* e = (char*)malloc(1);
        if (e) e[0] = '\0';
        return (int64_t)(intptr_t)e;
    }
    int64_t len = (int64_t)strlen(g_err_description);
    char* r = (char*)malloc((size_t)len + 1);
    if (r) memcpy(r, g_err_description, (size_t)len + 1);
    return (int64_t)(intptr_t)r;
}
NC_WEAK void __nc_err_description_set(int64_t s) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) src = "";
    int64_t len = (int64_t)strlen(src);
    char* r = (char*)malloc((size_t)len + 1);
    if (!r) return;
    memcpy(r, src, (size_t)len + 1);
    if (g_err_description) free(g_err_description);
    g_err_description = r;
}

/* err_source() / err_source_set(s) — Err.Source read/write */
NC_WEAK int64_t __nc_err_source(void) {
    if (!g_err_source) {
        char* e = (char*)malloc(1);
        if (e) e[0] = '\0';
        return (int64_t)(intptr_t)e;
    }
    int64_t len = (int64_t)strlen(g_err_source);
    char* r = (char*)malloc((size_t)len + 1);
    if (r) memcpy(r, g_err_source, (size_t)len + 1);
    return (int64_t)(intptr_t)r;
}
NC_WEAK void __nc_err_source_set(int64_t s) {
    const char* src = (const char*)(intptr_t)s;
    if (!src) src = "";
    int64_t len = (int64_t)strlen(src);
    char* r = (char*)malloc((size_t)len + 1);
    if (!r) return;
    memcpy(r, src, (size_t)len + 1);
    if (g_err_source) free(g_err_source);
    g_err_source = r;
}

/* err_clear() — Err.Clear */
NC_WEAK void __nc_err_clear(void) {
    g_err_number = 0;
    if (g_err_description) { free(g_err_description); g_err_description = NULL; }
    if (g_err_source) { free(g_err_source); g_err_source = NULL; }
}

/* err_raise(number, source, description) — raise n, src, desc.
 * No-throw is onmogelijk in NC (geen exceptions): luid stderr-log +
 * exit(1) — bewuste, gedocumenteerde afwijking (stil doorgaan zou de
 * stille-data-corruptie-klasse zijn die internal-ref juist dicht). */
NC_WEAK void __nc_err_raise(int64_t number, int64_t source, int64_t description) {
    const char* src = (const char*)(intptr_t)source;
    const char* desc = (const char*)(intptr_t)description;
    fprintf(stderr, "raise_error %lld: %s (source: %s)\n",
            (long long)number, desc ? desc : "", src ? src : "");
    exit(1);
}

/* format_f64(bits, fmt) — notatie (expr, fmt) waar expr NC-f64-bits
 * bevat (double in int64). Verwerkt numerieke patterns direct met de
 * double (decimaalten op basis van het patroon, duizendtallen bij ',').
 * internal-ref. */
NC_WEAK int64_t __nc_format_f64(int64_t f64_bits, int64_t fmt_ptr) {
    double d;
    memcpy(&d, &f64_bits, 8);
    const char* f = (const char*)(intptr_t)fmt_ptr;
    char* r = (char*)malloc(96);
    if (!r) return 0;
    if (!f || !*f) {
        snprintf(r, 96, "%g", d);
        return (int64_t)(intptr_t)r;
    }
    /* decimaal-posities tellen: alles na '.' dat 0 of # is */
    int decimals = 0;
    const char* dot = strchr(f, '.');
    if (dot) {
        for (const char* c = dot + 1; *c == '0' || *c == '#'; c++) decimals++;
    }
    int use_thousands = strchr(f, ',') != NULL;
    char tmp[64];
    snprintf(tmp, sizeof(tmp), "%.*f", decimals, d);
    if (!use_thousands) {
        snprintf(r, 96, "%s", tmp);
        return (int64_t)(intptr_t)r;
    }
    /* duizendtallen invoegen: trio's vanaf rechts (#,##0-stijl) */
    int neg = tmp[0] == '-';
    const char* digits = neg ? tmp + 1 : tmp;
    const char* tdot = strchr(digits, '.');
    int int_len = tdot ? (int)(tdot - digits) : (int)strlen(digits);
    char* out = r;
    if (neg) *out++ = '-';
    for (int i = 0; i < int_len; i++) {
        *out++ = digits[i];
        int remaining = int_len - 1 - i;   /* cijfers ná deze */
        if (remaining > 0 && remaining % 3 == 0) *out++ = ',';
    }
    if (tdot) { for (const char* c = tdot; *c; c++) *out++ = *c; }
    *out = '\0';
    return (int64_t)(intptr_t)r;
}

/* environ(name_or_idx): naam → getenv; "3" → n-de variabele
 * (POSIX environ-tabel, 1-based, "NAME=VALUE"-vorm). */
NC_WEAK int64_t __nc_environ(int64_t name_or_idx) {
    const char* s = (const char*)(intptr_t)name_or_idx;
    if (!s) return 0;
    const char* q;
    for (q = s; *q; q++) {
        if (*q < '0' || *q > '9') break;
    }
    if (q != s && *q == '\0') {
        /* numeriek → index in environ */
#ifndef _WIN32
        extern char** environ;
        int64_t idx = (int64_t)atoll(s);
        for (char** e = environ; *e; e++) {
            if (--idx == 0) {
                size_t len = strlen(*e);
                char* r = (char*)malloc(len + 1);
                if (!r) return 0;
                memcpy(r, *e, len + 1);
                return (int64_t)(intptr_t)r;
            }
        }
#endif
        return 0;
    }
    const char* val = getenv(s);
    if (!val) {
        char* r = (char*)malloc(1);
        if (r) r[0] = '\0';
        return (int64_t)(intptr_t)r;
    }
    size_t len = strlen(val);
    char* r = (char*)malloc(len + 1);
    if (!r) return 0;
    memcpy(r, val, len + 1);
    return (int64_t)(intptr_t)r;
}

/* format(v, fmt) — notatie-fase-0-subset:
 *  - named formats: General Number, Fixed, Standard, Percent, Scientific,
 *    Currency, Yes/No, True/False, On/Off, Long/Short Date, Long/Short Time
 *  - datum-patterns (yyyy/mm/dd/hh/nn/ss/ddd(d)/mmm(m)/am/pm) → strftime
 *  - numerieke patterns (0/#/. met optionele ,) → decimalen+duizendtallen
 *  - anders: nc_str(v) fallback
 * Geen volledige notatie-semantiek (geen multi-section, geen @/!/&). */
NC_WEAK int64_t __nc_format(int64_t v, int64_t fmt_ptr) {
    const char* f = (const char*)(intptr_t)fmt_ptr;
    char* r;
    if (!f || *f == '\0') return nc_str(v);

    /* Named formats (case-insensitive) */
    if (strcasecmp(f, "General Number") == 0) return nc_str(v);
    if (strcasecmp(f, "Fixed") == 0) {
        r = (char*)malloc(64); if (!r) return 0;
        snprintf(r, 64, "%.2f", (double)v); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "Standard") == 0 || strcasecmp(f, "Currency") == 0) {
        r = (char*)malloc(80); if (!r) return 0;
        char tmp[64];
        snprintf(tmp, sizeof(tmp), "%.2f", (double)v < 0 ? -(double)v : (double)v);
        /* duizendtallen invoegen */
        char* dot = strchr(tmp, '.');
        int int_len = dot ? (int)(dot - tmp) : (int)strlen(tmp);
        int ncommas = (int_len - 1) / 3;
        int neg = (double)v < 0;
        char* out = r;
        if (neg) *out++ = '-';
        int pos = 0;
        for (int i = 0; i < int_len; i++) {
            *out++ = tmp[i];
            pos++;
            if (ncommas > 0 && pos < int_len && (int_len - pos) % 3 == 0) { *out++ = ','; ncommas--; }
        }
        if (dot) { *out++ = '.'; for (char* c = dot + 1; *c; c++) *out++ = *c; }
        *out = '\0';
        return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "Percent") == 0) {
        r = (char*)malloc(72); if (!r) return 0;
        snprintf(r, 72, "%.2f%%", (double)v * 100.0); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "Scientific") == 0) {
        r = (char*)malloc(64); if (!r) return 0;
        snprintf(r, 64, "%E", (double)v); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "Yes/No") == 0) {
        r = (char*)malloc(4); if (!r) return 0;
        strcpy(r, v != 0 ? "Yes" : "No"); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "True/False") == 0) {
        r = (char*)malloc(6); if (!r) return 0;
        strcpy(r, v != 0 ? "True" : "False"); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "On/Off") == 0) {
        r = (char*)malloc(4); if (!r) return 0;
        strcpy(r, v != 0 ? "On" : "Off"); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "Long Date") == 0) {
        r = (char*)malloc(80); if (!r) return 0;
        time_t t = (time_t)v; struct tm tm_v; localtime_r(&t, &tm_v);
        strftime(r, 80, "%A %d %B %Y", &tm_v); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "Short Date") == 0) {
        r = (char*)malloc(40); if (!r) return 0;
        time_t t = (time_t)v; struct tm tm_v; localtime_r(&t, &tm_v);
        strftime(r, 40, "%d-%m-%Y", &tm_v); return (int64_t)(intptr_t)r;
    }
    if (strcasecmp(f, "Long Time") == 0 || strcasecmp(f, "Short Time") == 0) {
        r = (char*)malloc(32); if (!r) return 0;
        time_t t = (time_t)v; struct tm tm_v; localtime_r(&t, &tm_v);
        strftime(r, 32, "%H:%M:%S", &tm_v); return (int64_t)(intptr_t)r;
    }

    /* Datum-token pattern? (yyyy/yy/dddd/ddd/dd/d/mmmm/mmm/mm/m/hh/h/nn/n/ss/s/am/pm) */
    static const struct { const char* vb; const char* sf; } DTOK[] = {
        {"yyyy", "%Y"}, {"dddd", "%A"}, {"ddddd", "%d-%m-%Y"},
        {"mmmm", "%B"}, {"ddd", "%a"}, {"ampm", "%p"}, {"AMPM", "%p"},
        {"dd", "%d"}, {"mm", "%m"}, {"yy", "%y"}, {"hh", "%H"},
        {"nn", "%M"}, {"ss", "%S"}, {"ttttt", "%H:%M:%S"},
    };
    int has_date_tok = 0;
    for (int i = 0; !has_date_tok && f[i]; i++) {
        char c = f[i] | 0x20;  /* lowercase */
        if (c == 'y' || c == 'd' || c == 'm' || c == 'h' || c == 'n' || c == 's') has_date_tok = 1;
        if (strncasecmp(f + i, "am/pm", 5) == 0) has_date_tok = 1;
    }
    if (has_date_tok) {
        /* Langste-token-eerst vertaling naar strftime-format */
        char sf[128];
        int si = 0, fi = 0;
        int flen = (int)strlen(f);
        while (fi < flen && si < (int)sizeof(sf) - 8) {
            int matched = 0;
            if (strncasecmp(f + fi, "am/pm", 5) == 0) {
                si += (int)snprintf(sf + si, 8, "%%p"); fi += 5; matched = 1;
            }
            if (!matched) {
                for (size_t k = 0; k < sizeof(DTOK)/sizeof(DTOK[0]); k++) {
                    size_t tl = strlen(DTOK[k].vb);
                    if (strncasecmp(f + fi, DTOK[k].vb, tl) == 0) {
                        si += (int)snprintf(sf + si, 8, "%s", DTOK[k].sf);
                        fi += (int)tl; matched = 1; break;
                    }
                }
            }
            if (!matched) {
                /* losse d/m/h/n/s zonder dubbel → %-vormen zijn niet overal
                 * beschikbaar; gebruik dan maar de 0-gevulde variant */
                char c = f[fi] | 0x20;
                if (c == 'd') si += snprintf(sf + si, 8, "%%d");
                else if (c == 'm') si += snprintf(sf + si, 8, "%%m");
                else if (c == 'h') si += snprintf(sf + si, 8, "%%H");
                else if (c == 'n') si += snprintf(sf + si, 8, "%%M");
                else if (c == 's') si += snprintf(sf + si, 8, "%%S");
                else if (c == 'y') si += snprintf(sf + si, 8, "%%y");
                else sf[si++] = f[fi];
                fi++;
            }
        }
        sf[si] = '\0';
        r = (char*)malloc(128); if (!r) return 0;
        time_t t = (time_t)v; struct tm tm_v; localtime_r(&t, &tm_v);
        strftime(r, 128, sf, &tm_v);
        return (int64_t)(intptr_t)r;
    }

    /* Numeriek pattern: decimalen na '.', duizendtallen bij ',' */
    if (strchr(f, '0') || strchr(f, '#')) {
        const char* dot = strchr(f, '.');
        int decimals = 0;
        int thousands = strchr(f, ',') != NULL;
        if (dot) {
            for (const char* c = dot + 1; *c && (*c == '0' || *c == '#'); c++) decimals++;
        }
        r = (char*)malloc(96); if (!r) return 0;
        char tmp[64];
        snprintf(tmp, sizeof(tmp), "%.*f", decimals, (double)v < 0 ? -(double)v : (double)v);
        if (!thousands) {
            snprintf(r, 96, "%s%s", (double)v < 0 ? "-" : "", tmp);
        } else {
            char* td = strchr(tmp, '.');
            int int_len = td ? (int)(td - tmp) : (int)strlen(tmp);
            int neg = (double)v < 0;
            char* out = r;
            if (neg) *out++ = '-';
            for (int i = 0; i < int_len; i++) {
                *out++ = tmp[i];
                if ((int_len - i - 1) > 0 && (int_len - i - 1) % 3 == 0) *out++ = ',';
            }
            if (td) { *out++ = '.'; for (char* c = td + 1; *c; c++) *out++ = *c; }
            *out = '\0';
        }
        return (int64_t)(intptr_t)r;
    }

    return nc_str(v);
}

/* =========================================================================
 * Array helpers (used by NC stdlib: array_length, array_get, array_push)
 * NC array format: [len:8][cap:8][data...]  pointer → header start
 * ========================================================================= */
NC_WEAK int64_t array_length(int64_t arr) {
    if (!arr) return 0;
    int64_t* hdr = (int64_t*)(intptr_t)arr;
    int64_t length = hdr[0];
    int64_t cap = hdr[1];
    if (length >= 0 && cap >= length && cap < 1000000) return length;
    /* Not an NC array — treat as string */
    return (int64_t)strlen((const char*)(intptr_t)arr);
}

NC_WEAK int64_t array_get(int64_t arr, int64_t idx) {
    if (!arr) return 0;
    int64_t* hdr = (int64_t*)(intptr_t)arr;
    return hdr[2 + idx];  /* +2 skips [len][cap] header */
}

NC_WEAK int64_t array_push(int64_t arr, int64_t val) {
    /* Same logic as nc_push: auto-grow with realloc.
     * Handle null (empty) arrays by allocating a fresh one. */
    int64_t* hdr;
    int64_t length;
    int64_t cap;
    if (!arr) {
        /* Empty array [] = null pointer → allocate fresh [len=0][cap=4] */
        hdr = (int64_t*)malloc(16 + 4 * 8);
        if (!hdr) return 0;
        hdr[0] = 0;
        hdr[1] = 4;
        length = 0;
        cap = 4;
    } else {
        hdr = (int64_t*)(intptr_t)arr;
        length = hdr[0];
        cap = hdr[1];
    }
    if (length >= cap) {
        int64_t new_cap = (cap < 4) ? 4 : cap * 2;
        int64_t* new_hdr = (int64_t*)realloc(hdr, 16 + new_cap * 8);
        if (!new_hdr) return arr;  /* OOM — keep old array */
        new_hdr[1] = new_cap;
        hdr = new_hdr;
    }
    hdr[2 + length] = val;
    hdr[0] = length + 1;
    return (int64_t)(intptr_t)hdr;
}

/* Aliases used by NC stdlib: array_push_int / array_pop_int */
NC_WEAK int64_t array_push_int(int64_t arr, int64_t val) {
    return array_push(arr, val);
}

NC_WEAK int64_t array_pop_int(int64_t arr) {
    if (!arr) return 0;
    int64_t* hdr = (int64_t*)(intptr_t)arr;
    int64_t length = hdr[0];
    if (length <= 0) return 0;
    hdr[0] = length - 1;
    return hdr[2 + length - 1];
}

/* =========================================================================
 * Timing
 * ========================================================================= */

NC_WEAK int64_t nc_time_ms(void) {
#ifdef _WIN32
    /* internal-ref: MinGW heeft clock_gettime pas met newer winpthreads;
     * QueryPerformanceCounter is overal beschikbaar en monotoon. */
    LARGE_INTEGER freq, cnt;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&cnt);
    return (int64_t)(cnt.QuadPart * 1000LL / freq.QuadPart);
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)(ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL);
#endif
}

/* =========================================================================
 * Network FFI stubs — resolved at link time via -lssh2 / system libs
 * ========================================================================= */

#ifndef _WIN32
/* POSIX socket functions — provided by libc on all platforms */
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#endif

int64_t sys_socket(int64_t family, int64_t socktype, int64_t protocol) {
#ifdef _WIN32
    return -1;  /* internal-ref: POSIX socket-FFI niet op Windows */
#else
    return (int64_t)socket((int)family, (int)socktype, (int)protocol);
#endif
}

int64_t sys_connect(int64_t fd, int64_t addr_ptr, int64_t port) {
#ifdef _WIN32
    (void)fd; (void)addr_ptr; (void)port;
    return -1;  /* internal-ref */
#else
    /* Simplified: connect to IPv4 address string */
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    const char* ip_str = (const char*)(intptr_t)addr_ptr;
    inet_pton(AF_INET, ip_str, &addr.sin_addr);
    return (int64_t)connect((int)fd, (struct sockaddr*)&addr, sizeof(addr));
#endif
}

int64_t sys_close(int64_t fd) {
#ifdef _WIN32
    (void)fd;
    return -1;  /* internal-ref */
#else
    return (int64_t)close((int)fd);
#endif
}

int64_t sys_gethostbyname(int64_t name_ptr, int64_t addrs_out) {
#ifdef _WIN32
    (void)name_ptr; (void)addrs_out;
    return -1;  /* internal-ref */
#else
    const char* name = (const char*)(intptr_t)name_ptr;
    struct hostent* he = gethostbyname(name);
    if (!he || he->h_addr_list[0] == NULL) return -1;
    /* Copy first IPv4 address as string */
    struct in_addr** addr_list = (struct in_addr**)he->h_addr_list;
    strcpy((char*)(intptr_t)addrs_out, inet_ntoa(*addr_list[0]));
    return 0;
#endif
}

/* libssh2 functions — resolved at link time via -lssh2 */
/* These are NOT stubs — they are the real libssh2 functions.
 * The NC extern declarations link to these via the C linker.
 * If libssh2 is not linked, -undefined dynamic_lookup allows
 * the binary to still load (calls will crash — expected). */

/* NC-internal string copy/concat to avoid libc signature conflicts */
int64_t __nc_strcpy(char* dst, const char* src) { strcpy(dst, src); return 0; }
int64_t __nc_strcat(char* dst, const char* src) { strcat(dst, src); return 0; }
int64_t __nc_strlen(const char* s) { return (int64_t)strlen(s); }

/* Read a single byte from a string at position i, return as int64 */
int64_t __nc_str_get_char(const char* s, int64_t i) {
    return (int64_t)(unsigned char)s[i];
}

/* Write a single byte to a string at position i */
int64_t __nc_str_set_char(char* s, int64_t i, int64_t c) {
    s[i] = (char)c;
    return 0;
}

/* =========================================================================
 * libssh2 wrapper functions
 * libssh2 uses macros for many functions (e.g. libssh2_channel_open_session
 * is a macro expanding to libssh2_channel_open_ex). NC extern declarations
 * can't use macros, so we provide thin C wrappers.
 * These only link if -lssh2 is provided. Otherwise they're unresolved
 * (dynamic_lookup allows the binary to load but calls will crash).
 * ========================================================================= */
/* internal-ref-Windows (16nov): MSYS2 levert de libssh2-headers maar de lib is
 * niet automatisch te linken (link_flags leeg op mingw-targets) → undefined
 * reference. Op Windows de stub-route nemen; echte Windows-SSH = later ticket
 * (zelfde lijn als internal-ref TCP-stubs). */
#if !defined(_WIN32) && __has_include(<libssh2.h>)
#include <libssh2.h>
#define NC_HAS_SSH2 1
#else
#define NC_HAS_SSH2 0
/* Stubs that crash gracefully when libssh2 is not linked */
typedef void LIBSSH2_SESSION;
typedef void LIBSSH2_CHANNEL;
#endif

#if NC_HAS_SSH2

int64_t nc_ssh2_init(int64_t flags) {
    return (int64_t)libssh2_init((int)flags);
}
void nc_ssh2_exit(void) {
    libssh2_exit();
}
int64_t nc_ssh2_session_init(void) {
    return (int64_t)(intptr_t)libssh2_session_init_ex(NULL, NULL, NULL, NULL);
}
int64_t nc_ssh2_session_free(int64_t session) {
    return (int64_t)libssh2_session_free((LIBSSH2_SESSION*)(intptr_t)session);
}
int64_t nc_ssh2_session_handshake(int64_t session, int64_t socket) {
    return (int64_t)libssh2_session_handshake((LIBSSH2_SESSION*)(intptr_t)session, (libssh2_socket_t)socket);
}
void nc_ssh2_session_set_blocking(int64_t session, int64_t blocking) {
    libssh2_session_set_blocking((LIBSSH2_SESSION*)(intptr_t)session, (int)blocking);
}
int64_t nc_ssh2_userauth_password(int64_t session, const char* user, const char* pass) {
    return (int64_t)libssh2_userauth_password((LIBSSH2_SESSION*)(intptr_t)session, user, pass);
}
int64_t nc_ssh2_userauth_authenticated(int64_t session) {
    return (int64_t)libssh2_userauth_authenticated((LIBSSH2_SESSION*)(intptr_t)session);
}
int64_t nc_ssh2_channel_open_session(int64_t session) {
    return (int64_t)(intptr_t)libssh2_channel_open_session((LIBSSH2_SESSION*)(intptr_t)session);
}
int64_t nc_ssh2_channel_close(int64_t channel) {
    return (int64_t)libssh2_channel_close((LIBSSH2_CHANNEL*)(intptr_t)channel);
}
int64_t nc_ssh2_channel_free(int64_t channel) {
    return (int64_t)libssh2_channel_free((LIBSSH2_CHANNEL*)(intptr_t)channel);
}
int64_t nc_ssh2_channel_write(int64_t channel, const char* data, int64_t len) {
    return (int64_t)libssh2_channel_write((LIBSSH2_CHANNEL*)(intptr_t)channel, data, (size_t)len);
}
int64_t nc_ssh2_channel_read(int64_t channel, char* buf, int64_t bufsize) {
    return (int64_t)libssh2_channel_read((LIBSSH2_CHANNEL*)(intptr_t)channel, buf, (size_t)bufsize);
}
int64_t nc_ssh2_channel_send_eof(int64_t channel) {
    return (int64_t)libssh2_channel_send_eof((LIBSSH2_CHANNEL*)(intptr_t)channel);
}
int64_t nc_ssh2_channel_wait_eof(int64_t channel) {
    return (int64_t)libssh2_channel_wait_eof((LIBSSH2_CHANNEL*)(intptr_t)channel);
}
const char* nc_ssh2_last_error(int64_t session) {
    char* errmsg = NULL;
    int errlen = 0;
    libssh2_session_last_error((LIBSSH2_SESSION*)(intptr_t)session, &errmsg, &errlen, 0);
    return errmsg ? errmsg : "(no error)";
}

#endif /* NC_HAS_SSH2 */

/* =========================================================================
 * PTY-based SSH — uses system ssh binary via forkpty()
 * No external library needed. Works on macOS and Linux.
 * This provides the same interactive shell pattern as paramiko's invoke_shell.
 * ========================================================================= */
#ifndef _WIN32
#include <sys/wait.h>
#include <signal.h>
#if __has_include(<util.h>)
#include <util.h>       /* macOS: forkpty */
#elif __has_include(<pty.h>)
#include <pty.h>        /* Linux: forkpty */
#endif
#endif

/* Global state for the single SSH connection (sufficient for a sequential single-connection pattern) */
#ifndef _WIN32
static int _nc_ssh_master_fd = -1;
static pid_t _nc_ssh_child_pid = -1;
#endif

/* nc_ssh_connect(hostname, port, username, password) → master_fd (>0) or error (<0)
 * Spawns: ssh -p <port> -o StrictHostKeyChecking=no -o PreferredAuthentications=password <user>@<host>
 * Then writes password to PTY when prompted.
 */
#ifndef _WIN32
int64_t nc_ssh_connect(int64_t hostname_ptr, int64_t port, int64_t username_ptr, int64_t password_ptr) {
    const char* hostname = (const char*)(intptr_t)hostname_ptr;
    const char* username = (const char*)(intptr_t)username_ptr;
    const char* password = (const char*)(intptr_t)password_ptr;

    if (!hostname || !username || !password) return -1;

    /* Build user@host string */
    char userhost[512];
    snprintf(userhost, sizeof(userhost), "%s@%s", username, hostname);

    /* Build port arg */
    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%lld", (long long)port);

    int master_fd = -1;
    pid_t pid = forkpty(&master_fd, NULL, NULL, NULL);
    if (pid < 0) {
        return -2;  /* fork failed */
    }
    if (pid == 0) {
        /* Child: exec ssh */
        execlp("ssh", "ssh",
               "-p", port_str,
               "-o", "StrictHostKeyChecking=no",
               "-o", "UserKnownHostsFile=/dev/null",
               "-o", "PreferredAuthentications=password",
               "-o", "PubkeyAuthentication=no",
               "-o", "ConnectTimeout=10",
               userhost,
               (char*)NULL);
        /* If exec fails */
        _exit(127);
    }

    /* Parent: wait for password prompt, then send password */
    _nc_ssh_master_fd = master_fd;
    _nc_ssh_child_pid = pid;

    /* Read until we see "password:" prompt or timeout (5 seconds) */
    char buf[4096];
    int total_read = 0;
    time_t start = time(NULL);
    int got_prompt = 0;

    while (time(NULL) - start < 5) {
        fd_set fds;
        struct timeval tv;
        FD_ZERO(&fds);
        FD_SET(master_fd, &fds);
        tv.tv_sec = 1;
        tv.tv_usec = 0;
        int rv = select(master_fd + 1, &fds, NULL, NULL, &tv);
        if (rv <= 0) continue;
        ssize_t n = read(master_fd, buf + total_read, sizeof(buf) - total_read - 1);
        if (n <= 0) break;
        total_read += n;
        buf[total_read] = '\0';
        /* Check for password prompt (case-insensitive) */
        if (strstr(buf, "assword:") || strstr(buf, "ASSWORD:")) {
            got_prompt = 1;
            break;
        }
    }

    if (got_prompt) {
        /* Send password followed by newline */
        char passbuf[512];
        snprintf(passbuf, sizeof(passbuf), "%s\n", password);
        write(master_fd, passbuf, strlen(passbuf));
        /* Wait a bit for auth to complete */
        usleep(2000000);  /* 2 seconds */
        /* Check if child is still alive (didn't exit due to auth failure) */
        int status;
        pid_t w = waitpid(pid, &status, WNOHANG);
        if (w == pid) {
            /* Child exited = auth failed */
            close(master_fd);
            _nc_ssh_master_fd = -1;
            _nc_ssh_child_pid = -1;
            return -3;  /* authentication failed */
        }
    }
    /* Wait for shell to be ready */
    usleep(1000000);  /* 1 second */

    return (int64_t)master_fd;
}

/* nc_ssh_send(master_fd, data) → bytes written or error */
int64_t nc_ssh_send(int64_t fd, int64_t data_ptr) {
    const char* data = (const char*)(intptr_t)data_ptr;
    if (fd < 0 || !data) return -1;
    size_t len = strlen(data);
    /* Append newline if not present */
    char* buf = (char*)malloc(len + 2);
    memcpy(buf, data, len);
    if (len > 0 && buf[len-1] != '\n') {
        buf[len] = '\n';
        buf[len+1] = '\0';
        len++;
    }
    ssize_t written = write((int)fd, buf, len);
    free(buf);
    return (int64_t)written;
}

/* nc_ssh_recv(master_fd, buf_ptr, buf_size) → bytes read (0 = no data, <0 = error) */
int64_t nc_ssh_recv(int64_t fd, int64_t buf_ptr, int64_t buf_size) {
    if (fd < 0 || buf_ptr == 0 || buf_size <= 0) return -1;
    char* buf = (char*)(intptr_t)buf_ptr;

    fd_set fds;
    struct timeval tv;
    FD_ZERO(&fds);
    FD_SET((int)fd, &fds);
    tv.tv_sec = 1;
    tv.tv_usec = 0;
    int rv = select((int)fd + 1, &fds, NULL, NULL, &tv);
    if (rv <= 0) return 0;  /* timeout, no data */

    ssize_t n = read((int)fd, buf, (size_t)buf_size - 1);
    if (n <= 0) return -1;  /* connection closed */
    buf[n] = '\0';
    return (int64_t)n;
}

/* nc_ssh_close(master_fd) → 0 on success */
int64_t nc_ssh_close(int64_t fd) {
    if (fd < 0) return -1;
    /* Send exit command to shell */
    write((int)fd, "exit\n", 5);
    usleep(500000);  /* 0.5s */
    close((int)fd);
    if (_nc_ssh_child_pid > 0) {
        kill(_nc_ssh_child_pid, SIGTERM);
        int status;
        waitpid(_nc_ssh_child_pid, &status, 0);
        _nc_ssh_child_pid = -1;
    }
    _nc_ssh_master_fd = -1;
    return 0;
}

/* nc_ssh_is_connected(master_fd) → 1 if connected, 0 if not */
int64_t nc_ssh_is_connected(int64_t fd) {
    if (fd < 0) return 0;
    if (_nc_ssh_child_pid > 0) {
        int status;
        pid_t w = waitpid(_nc_ssh_child_pid, &status, WNOHANG);
        if (w == _nc_ssh_child_pid) return 0;  /* child exited */
        return 1;
    }
    return 0;
}
#endif /* !_WIN32 — PTY-SSH sectie */

#ifdef _WIN32
/* internal-ref: Windows-stubs voor de PTY-SSH ABI (ConnectEx/ConPTY is een
 * later ticket; NC-programma's linken, ssh-builtins geven -1). */
int64_t nc_ssh_connect(int64_t hostname_ptr, int64_t port, int64_t username_ptr, int64_t password_ptr) {
    (void)hostname_ptr; (void)port; (void)username_ptr; (void)password_ptr;
    return -1;
}
int64_t nc_ssh_send(int64_t fd, int64_t data_ptr) {
    (void)fd; (void)data_ptr;
    return -1;
}
int64_t nc_ssh_recv(int64_t fd, int64_t buf_ptr, int64_t buf_size) {
    (void)fd; (void)buf_ptr; (void)buf_size;
    return -1;
}
int64_t nc_ssh_close(int64_t fd) {
    (void)fd;
    return -1;
}
int64_t nc_ssh_is_connected(int64_t fd) {
    (void)fd;
    return 0;
}
#endif

/* =========================================================================
 * Math builtins — float operations using IEEE 754 bit patterns
 * NC stores floats as int64_t containing IEEE 754 double bits.
 * ========================================================================= */
#include <math.h>

/* NOTE: These use static inline because they're called from the same
 * compilation unit (nc_runtime_min.c is compiled alongside the program). */

static inline int64_t _nc_math_sqrt_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = sqrt(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_pow_impl(int64_t base, int64_t exp_v) { double a,b; memcpy(&a,&base,8); memcpy(&b,&exp_v,8); double r = pow(a,b); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_sin_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = sin(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_cos_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = cos(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_tan_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = tan(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_log_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = log(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_log10_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = log10(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_exp_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = exp(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_floor_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = floor(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_ceil_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = ceil(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_round_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = round(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_abs_impl(int64_t v) { return v < 0 ? -v : v; }
static inline int64_t _nc_math_asin_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = asin(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_atan_impl(int64_t v) { double d; memcpy(&d,&v,8); double r = atan(d); int64_t out; memcpy(&out,&r,8); return out; }
static inline int64_t _nc_math_atan2_impl(int64_t v1, int64_t v2) { double a,b; memcpy(&a,&v1,8); memcpy(&b,&v2,8); double r = atan2(a,b); int64_t out; memcpy(&out,&r,8); return out; }

/* Public wrappers */
int64_t nc_math_sqrt(int64_t v) { return _nc_math_sqrt_impl(v); }
int64_t nc_math_pow(int64_t a, int64_t b) { return _nc_math_pow_impl(a, b); }
int64_t nc_math_sin(int64_t v) { return _nc_math_sin_impl(v); }
int64_t nc_math_cos(int64_t v) { return _nc_math_cos_impl(v); }
int64_t nc_math_tan(int64_t v) { return _nc_math_tan_impl(v); }
int64_t nc_math_log(int64_t v) { return _nc_math_log_impl(v); }
int64_t nc_math_log10(int64_t v) { return _nc_math_log10_impl(v); }
int64_t nc_math_exp(int64_t v) { return _nc_math_exp_impl(v); }
int64_t nc_math_floor(int64_t v) { return _nc_math_floor_impl(v); }
int64_t nc_math_ceil(int64_t v) { return _nc_math_ceil_impl(v); }
int64_t nc_math_round(int64_t v) { return _nc_math_round_impl(v); }
int64_t nc_math_abs(int64_t v) { return _nc_math_abs_impl(v); }
int64_t nc_math_asin(int64_t v) { return _nc_math_asin_impl(v); }
int64_t nc_math_atan(int64_t v) { return _nc_math_atan_impl(v); }
int64_t nc_math_atan2(int64_t v1, int64_t v2) { return _nc_math_atan2_impl(v1, v2); }

/* Float/Int conversion builtins */
int64_t nc_int_to_float(int64_t v) {
    double d = (double)v;
    int64_t out; memcpy(&out, &d, 8);
    return out;
}
int64_t nc_float_to_int(int64_t v) {
    double d; memcpy(&d, &v, 8);
    return (int64_t)d;
}
int64_t nc_float_to_string(int64_t v) {
    double d; memcpy(&d, &v, 8);
    char* buf = (char*)malloc(64);
    snprintf(buf, 64, "%g", d);
    return (int64_t)(intptr_t)buf;
}
int64_t nc_float_to_string_fixed(int64_t v, int64_t decimals) {
    double d; memcpy(&d, &v, 8);
    char fmt[16];
    snprintf(fmt, sizeof(fmt), "%%.%lldf", (long long)decimals);
    char* buf = (char*)malloc(64);
    snprintf(buf, 64, fmt, d);
    return (int64_t)(intptr_t)buf;
}
int64_t nc_int_to_string(int64_t v) {
    char* buf = (char*)malloc(32);
    snprintf(buf, 32, "%lld", (long long)v);
    return (int64_t)(intptr_t)buf;
}
int64_t nc_string_to_int(int64_t str_ptr) {
    const char* s = (const char*)(intptr_t)str_ptr;
    if (!s) return 0;
    return (int64_t)atoll(s);
}
int64_t nc_string_to_float(int64_t str_ptr) {
    const char* s = (const char*)(intptr_t)str_ptr;
    if (!s) return 0;
    double d = atof(s);
    int64_t out; memcpy(&out, &d, 8);
    return out;
}

/* =========================================================================
 * String builtins — to_upper, to_lower, trim, replace, char operations
 * NC strings are *int8 (C char*).
 * ========================================================================= */
#include <ctype.h>

int64_t nc_to_upper(int64_t str_ptr) {
    const char* s = (const char*)(intptr_t)str_ptr;
    if (!s) return 0;
    /* Copy to new buffer (string literals may be read-only) */
    size_t len = strlen(s);
    char* result = (char*)malloc(len + 1);
    for (size_t i = 0; i < len; i++) result[i] = toupper((unsigned char)s[i]);
    result[len] = '\0';
    return (int64_t)(intptr_t)result;
}
int64_t nc_to_lower(int64_t str_ptr) {
    const char* s = (const char*)(intptr_t)str_ptr;
    if (!s) return 0;
    size_t len = strlen(s);
    char* result = (char*)malloc(len + 1);
    for (size_t i = 0; i < len; i++) result[i] = tolower((unsigned char)s[i]);
    result[len] = '\0';
    return (int64_t)(intptr_t)result;
}
int64_t nc_trim(int64_t str_ptr) {
    const char* s = (const char*)(intptr_t)str_ptr;
    if (!s) return 0;
    while (isspace((unsigned char)*s)) s++;
    if (*s == 0) {
        char* empty = (char*)malloc(1);
        empty[0] = '\0';
        return (int64_t)(intptr_t)empty;
    }
    const char* end = s + strlen(s) - 1;
    while (end > s && isspace((unsigned char)*end)) end--;
    size_t len = end - s + 1;
    char* result = (char*)malloc(len + 1);
    memcpy(result, s, len);
    result[len] = '\0';
    return (int64_t)(intptr_t)result;
}
int64_t nc_trim_left(int64_t str_ptr) {
    char* s = (char*)(intptr_t)str_ptr;
    if (!s) return 0;
    while (isspace((unsigned char)*s)) s++;
    return (int64_t)(intptr_t)s;
}
int64_t nc_trim_right(int64_t str_ptr) {
    char* s = (char*)(intptr_t)str_ptr;
    if (!s) return 0;
    char* end = s + strlen(s) - 1;
    while (end >= s && isspace((unsigned char)*end)) end--;
    *(end + 1) = '\0';
    return str_ptr;
}
int64_t nc_char_at(int64_t str_ptr, int64_t index) {
    char* s = (char*)(intptr_t)str_ptr;
    if (!s) return 0;
    return (int64_t)(unsigned char)s[index];
}
int64_t nc_char_code(int64_t str_ptr, int64_t index) {
    return nc_char_at(str_ptr, index);
}
int64_t nc_char_from_code(int64_t code) {
    static char buf[2];
    buf[0] = (char)code;
    buf[1] = '\0';
    return (int64_t)(intptr_t)buf;
}
int64_t nc_string_contains(int64_t haystack_ptr, int64_t needle_ptr) {
    const char* h = (const char*)(intptr_t)haystack_ptr;
    const char* n = (const char*)(intptr_t)needle_ptr;
    if (!h || !n) return 0;
    return strstr(h, n) != NULL ? 1 : 0;
}
int64_t nc_string_find(int64_t haystack_ptr, int64_t needle_ptr) {
    const char* h = (const char*)(intptr_t)haystack_ptr;
    const char* n = (const char*)(intptr_t)needle_ptr;
    if (!h || !n) return -1;
    const char* found = strstr(h, n);
    return found ? (int64_t)(found - h) : -1;
}

/* NOO-3455: `val in seq` (operator.nc contains) — sequentie-lidmaatschap.
 * NC-array ([len][cap][data]; zelfde herkenning als array_length): lineaire
 * scan op elementen. Anders: string -> substring-test. */
NC_WEAK int64_t __nc_in(int64_t seq, int64_t val) {
    if (!seq) return 0;
    int64_t* hdr = (int64_t*)(intptr_t)seq;
    int64_t length = hdr[0];
    int64_t cap = hdr[1];
    if (length >= 0 && cap >= length && cap < 1000000) {
        for (int64_t i = 0; i < length; i++) {
            if (hdr[2 + i] == val) return 1;
        }
        return 0;
    }
    return nc_string_contains(seq, val);
}

/* NOO-3455: is_array — header-herkenning van array_length als predikaat. */
NC_WEAK int64_t __nc_is_array(int64_t v) {
    if (!v) return 0;
    int64_t* hdr = (int64_t*)(intptr_t)v;
    int64_t length = hdr[0];
    int64_t cap = hdr[1];
    return (length >= 0 && cap >= length && cap < 1000000) ? 1 : 0;
}

/* NOO-3455: `delete seq[key]` — element op index/key verwijderen: NC-array ->
 * shift + len-- (cap en data-slot blijven, geen realloc). Strings (immutable)
 * en out-of-range index: no-op, retourneert 0; succes = 1. */
NC_WEAK int64_t __nc_delete_at(int64_t seq, int64_t key) {
    if (!seq) return 0;
    int64_t* hdr = (int64_t*)(intptr_t)seq;
    int64_t length = hdr[0];
    int64_t cap = hdr[1];
    if (!(length >= 0 && cap >= length && cap < 1000000)) return 0;
    if (key < 0 || key >= length) return 0;
    for (int64_t i = key; i < length - 1; i++) hdr[2 + i] = hdr[3 + i];
    hdr[0] = length - 1;
    return 1;
}
int64_t nc_string_replace(int64_t str_ptr, int64_t old_ptr, int64_t new_ptr) {
    const char* s = (const char*)(intptr_t)str_ptr;
    const char* old_s = (const char*)(intptr_t)old_ptr;
    const char* new_s = (const char*)(intptr_t)new_ptr;
    if (!s || !old_s || !new_s) return str_ptr;
    size_t old_len = strlen(old_s);
    size_t new_len = strlen(new_s);
    if (old_len == 0) return str_ptr;
    /* Count occurrences */
    int count = 0;
    const char* p = s;
    while ((p = strstr(p, old_s)) != NULL) { count++; p += old_len; }
    if (count == 0) return str_ptr;
    /* Allocate result */
    size_t result_len = strlen(s) + count * (new_len - old_len) + 1;
    char* result = (char*)malloc(result_len);
    char* dst = result;
    p = s;
    const char* next;
    while ((next = strstr(p, old_s)) != NULL) {
        memcpy(dst, p, next - p);
        dst += next - p;
        memcpy(dst, new_s, new_len);
        dst += new_len;
        p = next + old_len;
    }
    strcpy(dst, p);
    return (int64_t)(intptr_t)result;
}
int64_t nc_string_substring(int64_t str_ptr, int64_t start, int64_t length) {
    const char* s = (const char*)(intptr_t)str_ptr;
    if (!s) return 0;
    int64_t slen = (int64_t)strlen(s);
    if (start < 0) start = 0;
    if (start >= slen) {
        char* empty = (char*)malloc(1);
        empty[0] = '\0';
        return (int64_t)(intptr_t)empty;
    }
    if (length < 0 || start + length > slen) length = slen - start;
    char* result = (char*)malloc(length + 1);
    memcpy(result, s + start, length);
    result[length] = '\0';
    return (int64_t)(intptr_t)result;
}

/* =========================================================================
 * File I/O builtins — read, write, exists, directory operations
 * ========================================================================= */
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>

int64_t nc_file_read_all(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    FILE* f = fopen(path, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* buf = (char*)malloc(size + 1);
    fread(buf, 1, size, f);
    buf[size] = '\0';
    fclose(f);
    return (int64_t)(intptr_t)buf;
}
int64_t nc_file_write_all(int64_t path_ptr, int64_t content_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    const char* content = (const char*)(intptr_t)content_ptr;
    if (!path || !content) return 0;
    FILE* f = fopen(path, "wb");
    if (!f) return 0;
    size_t len = strlen(content);
    size_t written = fwrite(content, 1, len, f);
    fclose(f);
    return (written == len) ? 1 : 0;
}
int64_t nc_file_append(int64_t path_ptr, int64_t content_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    const char* content = (const char*)(intptr_t)content_ptr;
    if (!path || !content) return 0;
    FILE* f = fopen(path, "ab");
    if (!f) return 0;
    size_t len = strlen(content);
    size_t written = fwrite(content, 1, len, f);
    fclose(f);
    return (written == len) ? 1 : 0;
}
int64_t nc_file_exists(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    struct stat st;
    return (stat(path, &st) == 0) ? 1 : 0;
}
int64_t nc_file_is_directory(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    struct stat st;
    if (stat(path, &st) != 0) return 0;
    return S_ISDIR(st.st_mode) ? 1 : 0;
}
int64_t nc_file_size(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return -1;
    struct stat st;
    if (stat(path, &st) != 0) return -1;
    return (int64_t)st.st_size;
}
int64_t nc_file_delete(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    return (remove(path) == 0) ? 1 : 0;
}
int64_t nc_file_mkdir(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    return (mkdir(path, 0755) == 0) ? 1 : 0;
}
int64_t nc_path_join(int64_t a_ptr, int64_t b_ptr) {
    const char* a = (const char*)(intptr_t)a_ptr;
    const char* b = (const char*)(intptr_t)b_ptr;
    if (!a || !b) return 0;
    size_t alen = strlen(a);
    size_t blen = strlen(b);
    char* result = (char*)malloc(alen + blen + 2);
    if (alen > 0 && a[alen-1] == '/') {
        snprintf(result, alen + blen + 2, "%s%s", a, b);
    } else {
        snprintf(result, alen + blen + 2, "%s/%s", a, b);
    }
    return (int64_t)(intptr_t)result;
}
int64_t nc_cwd(int64_t buf_ptr) {
    char* buf = (char*)(intptr_t)buf_ptr;
    if (!buf) return 0;
    return (getcwd(buf, 4096) != NULL) ? 1 : 0;
}
int64_t nc_chdir(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    return (chdir(path) == 0) ? 1 : 0;
}
int64_t nc_dir_list(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    DIR* d = opendir(path);
    if (!d) return 0;
    /* Build newline-separated string */
    size_t capacity = 8192;
    char* result = (char*)malloc(capacity);
    result[0] = '\0';
    size_t total_len = 0;
    struct dirent* entry;
    while ((entry = readdir(d)) != NULL) {
        if (entry->d_name[0] == '.') continue;  /* skip hidden */
        size_t name_len = strlen(entry->d_name);
        if (total_len + name_len + 2 >= capacity) {
            capacity *= 2;
            result = (char*)realloc(result, capacity);
        }
        if (total_len > 0) { result[total_len++] = '\n'; result[total_len] = '\0'; }
        strcpy(result + total_len, entry->d_name);
        total_len += name_len;
    }
    closedir(d);
    return (int64_t)(intptr_t)result;
}

/* =========================================================================
 * System builtins — exec, env_get, sleep, pid, hostname
 * ========================================================================= */
#ifndef _WIN32
#include <sys/utsname.h>
#endif

int64_t nc_exec(int64_t cmd_ptr) {
    const char* cmd = (const char*)(intptr_t)cmd_ptr;
    if (!cmd) return -1;
    /* Run synchronously, return exit code */
    int result = system(cmd);
    return (int64_t)result;
}
int64_t nc_env_get(int64_t name_ptr) {
    const char* name = (const char*)(intptr_t)name_ptr;
    if (!name) return 0;
    const char* val = getenv(name);
    return val ? (int64_t)(intptr_t)val : 0;
}
void nc_sleep_ms(int64_t ms) {
    if (ms > 0) {
#ifdef _WIN32
        Sleep((DWORD)(ms > 3000000 ? 3000000 : ms));  /* internal-ref */
#else
        useconds_t us = (ms > 3000000) ? 3000000 : (useconds_t)(ms * 1000);
        usleep(us);
#endif
    }
}
int64_t nc_pid(void) {
#ifdef _WIN32
    return (int64_t)GetCurrentProcessId();  /* internal-ref */
#else
    return (int64_t)getpid();
#endif
}
int64_t nc_hostname(int64_t buf_ptr) {
    char* buf = (char*)(intptr_t)buf_ptr;
    if (!buf) return 0;
#ifdef _WIN32
    return (GetComputerNameA(buf, (LPDWORD)&(DWORD){256}) != 0) ? 1 : 0;
#else
    return (gethostname(buf, 256) == 0) ? 1 : 0;
#endif
}
int64_t nc_cpu_count(void) {
#ifdef _WIN32
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    return (int64_t)si.dwNumberOfProcessors;  /* internal-ref */
#else
    return (int64_t)sysconf(_SC_NPROCESSORS_ONLN);
#endif
}

/* =========================================================================
 * Random number builtins
 * ========================================================================= */
#include <stdlib.h>

static int _nc_rand_seeded = 0;
static void _nc_ensure_seed(void) {
    if (!_nc_rand_seeded) {
        srand((unsigned)time(NULL));
        _nc_rand_seeded = 1;
    }
}
int64_t nc_random_int(int64_t min_val, int64_t max_val) {
    _nc_ensure_seed();
    if (max_val <= min_val) return min_val;
    return min_val + (rand() % (max_val - min_val + 1));
}
int64_t nc_random_seed(int64_t seed) {
    srand((unsigned)seed);
    _nc_rand_seeded = 1;
    return 0;
}

/* =========================================================================
 * Regex builtins — POSIX regex.h wrappers
 * internal-ref: MinGW heeft geen regex.h — Windows krijgt overal 0/-1-stubs
 * (trema's als "geen match"; een echte Windows-regex = later ticket).
 * ========================================================================= */
#ifndef _WIN32
#include <regex.h>
#endif

#ifndef _WIN32
int64_t nc_regex_match(int64_t text_ptr, int64_t pattern_ptr) {
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!text || !pattern) return 0;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED | REG_NOSUB) != 0) return 0;
    int result = regexec(&re, text, 0, NULL, 0);
    regfree(&re);
    return (result == 0) ? 1 : 0;
}

int64_t nc_regex_contains(int64_t text_ptr, int64_t pattern_ptr) {
    return nc_regex_match(text_ptr, pattern_ptr);
}

int64_t nc_regex_find(int64_t text_ptr, int64_t pattern_ptr) {
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!text || !pattern) return -1;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return -1;
    regmatch_t match;
    if (regexec(&re, text, 1, &match, 0) == 0) {
        regfree(&re);
        return (int64_t)match.rm_so;
    }
    regfree(&re);
    return -1;
}

int64_t nc_regex_is_valid(int64_t pattern_ptr) {
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!pattern) return 0;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return 0;
    regfree(&re);
    return 1;
}

int64_t nc_regex_count(int64_t text_ptr, int64_t pattern_ptr) {
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!text || !pattern) return 0;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return 0;
    int count = 0;
    const char* p = text;
    regmatch_t match;
    while (regexec(&re, p, 1, &match, 0) == 0) {
        count++;
        if (match.rm_eo == match.rm_so) p++; /* empty match — advance */
        else p += match.rm_eo;
    }
    regfree(&re);
    return count;
}

int64_t nc_regex_replace_all(int64_t text_ptr, int64_t pattern_ptr, int64_t repl_ptr) {
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    const char* repl = (const char*)(intptr_t)repl_ptr;
    if (!text || !pattern || !repl) return 0;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return text_ptr;
    
    size_t repl_len = strlen(repl);
    size_t capacity = strlen(text) + 256;
    char* result = (char*)malloc(capacity);
    result[0] = '\0';
    size_t result_len = 0;
    
    const char* p = text;
    regmatch_t match;
    while (regexec(&re, p, 1, &match, 0) == 0) {
        /* Append text before match */
        size_t before = match.rm_so;
        if (result_len + before + repl_len + 1 >= capacity) {
            capacity = (result_len + before + repl_len + 1) * 2;
            result = (char*)realloc(result, capacity);
        }
        memcpy(result + result_len, p, before);
        result_len += before;
        memcpy(result + result_len, repl, repl_len);
        result_len += repl_len;
        result[result_len] = '\0';
        
        /* Advance past match */
        if (match.rm_eo == match.rm_so) p += match.rm_so + 1;
        else p += match.rm_eo;
    }
    /* Append remaining text */
    size_t remaining = strlen(p);
    if (result_len + remaining + 1 >= capacity) {
        capacity = result_len + remaining + 1;
        result = (char*)realloc(result, capacity);
    }
    strcpy(result + result_len, p);
    
    regfree(&re);
    return (int64_t)(intptr_t)result;
}

int64_t nc_regex_replace(int64_t text_ptr, int64_t pattern_ptr, int64_t repl_ptr) {
    /* Replace first occurrence only */
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    const char* repl = (const char*)(intptr_t)repl_ptr;
    if (!text || !pattern || !repl) return 0;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return text_ptr;
    
    regmatch_t match;
    if (regexec(&re, text, 1, &match, 0) != 0) {
        regfree(&re);
        return text_ptr;
    }
    
    size_t repl_len = strlen(repl);
    size_t matched = match.rm_eo - match.rm_so;
    size_t total = strlen(text) - matched + repl_len;
    char* result = (char*)malloc(total + 1);
    
    memcpy(result, text, match.rm_so);
    memcpy(result + match.rm_so, repl, repl_len);
    strcpy(result + match.rm_so + repl_len, text + match.rm_eo);
    
    regfree(&re);
    return (int64_t)(intptr_t)result;
}

int64_t nc_regex_first_match(int64_t text_ptr, int64_t pattern_ptr) {
    /* Returns the first match as a new string, or NULL (0) if no match */
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!text || !pattern) return 0;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return 0;
    regmatch_t match;
    if (regexec(&re, text, 1, &match, 0) != 0) {
        regfree(&re);
        return 0;
    }
    size_t len = match.rm_eo - match.rm_so;
    char* result = (char*)malloc(len + 1);
    memcpy(result, text + match.rm_so, len);
    result[len] = '\0';
    regfree(&re);
    return (int64_t)(intptr_t)result;
}

int64_t nc_regex_match_start(int64_t text_ptr, int64_t pattern_ptr, int64_t match_idx) {
    /* Returns start position of match at index, or -1 */
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!text || !pattern) return -1;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return -1;
    const char* p = text;
    regmatch_t match;
    int64_t offset = 0;
    for (int64_t i = 0; i <= match_idx; i++) {
        if (regexec(&re, p, 1, &match, 0) != 0) {
            regfree(&re);
            return -1;
        }
        if (i == match_idx) {
            regfree(&re);
            return offset + match.rm_so;
        }
        if (match.rm_eo == match.rm_so) p++;
        else { p += match.rm_eo; offset += match.rm_eo; }
    }
    regfree(&re);
    return -1;
}

int64_t nc_regex_match_end(int64_t text_ptr, int64_t pattern_ptr, int64_t match_idx) {
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!text || !pattern) return -1;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return -1;
    const char* p = text;
    regmatch_t match;
    int64_t offset = 0;
    for (int64_t i = 0; i <= match_idx; i++) {
        if (regexec(&re, p, 1, &match, 0) != 0) {
            regfree(&re);
            return -1;
        }
        if (i == match_idx) {
            regfree(&re);
            return offset + match.rm_eo;
        }
        if (match.rm_eo == match.rm_so) p++;
        else { p += match.rm_eo; offset += match.rm_eo; }
    }
    regfree(&re);
    return -1;
}

int64_t nc_regex_matches(int64_t text_ptr, int64_t pattern_ptr) {
    /* Returns 1 if the pattern matches the ENTIRE text */
    const char* text = (const char*)(intptr_t)text_ptr;
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!text || !pattern) return 0;
    regex_t re;
    if (regcomp(&re, pattern, REG_EXTENDED) != 0) return 0;
    regmatch_t match;
    int result = regexec(&re, text, 1, &match, 0);
    int full = (result == 0 && match.rm_so == 0 && match.rm_eo == (regoff_t)strlen(text));
    regfree(&re);
    return full ? 1 : 0;
}

int64_t nc_regex_escape(int64_t pattern_ptr) {
    /* Escape special regex chars in a string */
    const char* s = (const char*)(intptr_t)pattern_ptr;
    if (!s) return 0;
    size_t len = strlen(s);
    /* Worst case: every char escaped = 2x + null */
    char* result = (char*)malloc(len * 2 + 1);
    char* dst = result;
    for (size_t i = 0; i < len; i++) {
        if (strchr(".^$*+?{}[]()|\\", s[i])) {
            *dst++ = '\\';
        }
        *dst++ = s[i];
    }
    *dst = '\0';
    return (int64_t)(intptr_t)result;
}

int64_t nc_regex_error(int64_t pattern_ptr) {
    /* Returns error string for invalid regex, or 0 if valid */
    const char* pattern = (const char*)(intptr_t)pattern_ptr;
    if (!pattern) return 0;
    regex_t re;
    int err = regcomp(&re, pattern, REG_EXTENDED);
    if (err == 0) {
        regfree(&re);
        return 0;
    }
    char* buf = (char*)malloc(256);
    regerror(err, &re, buf, 256);
    regfree(&re);
    return (int64_t)(intptr_t)buf;
}
#else
/* internal-ref: Windows-stubs voor de regex-ABI (geen regex.h in MinGW). */
int64_t nc_regex_match(int64_t t, int64_t p) { (void)t; (void)p; return 0; }
int64_t nc_regex_contains(int64_t t, int64_t p) { (void)t; (void)p; return 0; }
int64_t nc_regex_find(int64_t t, int64_t p) { (void)t; (void)p; return -1; }
int64_t nc_regex_is_valid(int64_t p) { (void)p; return 1; }
int64_t nc_regex_count(int64_t t, int64_t p) { (void)t; (void)p; return 0; }
int64_t nc_regex_replace_all(int64_t t, int64_t p, int64_t r) { (void)p; (void)r; return t; }
int64_t nc_regex_replace(int64_t t, int64_t p, int64_t r) { (void)p; (void)r; return t; }
int64_t nc_regex_first_match(int64_t t, int64_t p) { (void)t; (void)p; return 0; }
int64_t nc_regex_match_start(int64_t t, int64_t p, int64_t i) { (void)t; (void)p; (void)i; return -1; }
int64_t nc_regex_match_end(int64_t t, int64_t p, int64_t i) { (void)t; (void)p; (void)i; return -1; }
int64_t nc_regex_matches(int64_t t, int64_t p) { (void)t; (void)p; return 0; }
int64_t nc_regex_escape(int64_t p) { return p; }
int64_t nc_regex_error(int64_t p) { (void)p; return 0; }
#endif /* !_WIN32 regex */

/* =========================================================================
 * Datetime builtins — date/time formatting and conversion
 * Uses POSIX time.h: time(), localtime_r(), strftime()
 * ========================================================================= */

int64_t nc_datetime_now(void) {
    /* Returns Unix timestamp in seconds */
    return (int64_t)time(NULL);
}

int64_t nc_datetime_now_ms(void) {
    /* Returns Unix timestamp in milliseconds */
#ifdef _WIN32
    /* internal-ref: MinGW — FILETIME (100ns sinds 1601) → Unix ms */
    FILETIME ft;
    ULARGE_INTEGER u;
    GetSystemTimeAsFileTime(&ft);
    u.LowPart = ft.dwLowDateTime;
    u.HighPart = ft.dwHighDateTime;
    return (int64_t)((u.QuadPart - 116444736000000000ULL) / 10000ULL);
#else
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

int64_t nc_datetime_year(int64_t timestamp) {
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    return (int64_t)(tm_val.tm_year + 1900);
}

int64_t nc_datetime_month(int64_t timestamp) {
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    return (int64_t)(tm_val.tm_mon + 1);  /* tm_mon is 0-based */
}

int64_t nc_datetime_day(int64_t timestamp) {
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    return (int64_t)tm_val.tm_mday;
}

int64_t nc_datetime_hour(int64_t timestamp) {
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    return (int64_t)tm_val.tm_hour;
}

int64_t nc_datetime_minute(int64_t timestamp) {
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    return (int64_t)tm_val.tm_min;
}

int64_t nc_datetime_second(int64_t timestamp) {
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    return (int64_t)tm_val.tm_sec;
}

int64_t nc_datetime_weekday(int64_t timestamp) {
    /* Returns day of week: 0=Sunday, 1=Monday, ..., 6=Saturday */
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    return (int64_t)tm_val.tm_wday;
}

int64_t nc_datetime_format(int64_t timestamp, int64_t fmt_ptr) {
    /* Format timestamp using strftime format string.
       Returns new string. */
    const char* fmt = (const char*)(intptr_t)fmt_ptr;
    if (!fmt) return 0;
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    char* buf = (char*)malloc(256);
    strftime(buf, 256, fmt, &tm_val);
    return (int64_t)(intptr_t)buf;
}

int64_t nc_datetime_to_iso(int64_t timestamp) {
    /* Format as ISO 8601: "2026-07-30T14:30:00" */
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    char* buf = (char*)malloc(32);
    snprintf(buf, 32, "%04d-%02d-%02dT%02d:%02d:%02d",
             tm_val.tm_year + 1900, tm_val.tm_mon + 1, tm_val.tm_mday,
             tm_val.tm_hour, tm_val.tm_min, tm_val.tm_sec);
    return (int64_t)(intptr_t)buf;
}

int64_t nc_datetime_to_date_str(int64_t timestamp) {
    /* Format as "2026-07-30" */
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    char* buf = (char*)malloc(16);
    snprintf(buf, 16, "%04d-%02d-%02d",
             tm_val.tm_year + 1900, tm_val.tm_mon + 1, tm_val.tm_mday);
    return (int64_t)(intptr_t)buf;
}

int64_t nc_datetime_to_time_str(int64_t timestamp) {
    /* Format as "14:30:00" */
    time_t t = (time_t)timestamp;
    struct tm tm_val;
    localtime_r(&t, &tm_val);
    char* buf = (char*)malloc(16);
    snprintf(buf, 16, "%02d:%02d:%02d",
             tm_val.tm_hour, tm_val.tm_min, tm_val.tm_sec);
    return (int64_t)(intptr_t)buf;
}

int64_t nc_datetime_make(int64_t year, int64_t month, int64_t day,
                          int64_t hour, int64_t minute, int64_t second) {
    /* Create Unix timestamp from components */
    struct tm tm_val;
    memset(&tm_val, 0, sizeof(tm_val));
    tm_val.tm_year = (int)(year - 1900);
    tm_val.tm_mon = (int)(month - 1);
    tm_val.tm_mday = (int)day;
    tm_val.tm_hour = (int)hour;
    tm_val.tm_min = (int)minute;
    tm_val.tm_sec = (int)second;
    tm_val.tm_isdst = -1;  /* Let mktime determine DST */
    return (int64_t)mktime(&tm_val);
}

int64_t nc_datetime_diff_days(int64_t ts1, int64_t ts2) {
    /* Difference in days between two timestamps */
    return (ts2 - ts1) / 86400;
}

int64_t nc_datetime_diff_seconds(int64_t ts1, int64_t ts2) {
    /* Difference in seconds between two timestamps */
    return ts2 - ts1;
}

int64_t nc_datetime_add_days(int64_t timestamp, int64_t days) {
    /* Add N days to timestamp */
    return timestamp + (days * 86400);
}

int64_t nc_datetime_add_hours(int64_t timestamp, int64_t hours) {
    /* Add N hours to timestamp */
    return timestamp + (hours * 3600);
}

/* =========================================================================
 * Remaining utility builtins — string helpers, system, memory
 * ========================================================================= */

/* Note: nc_strcat is defined as static inline in nc_to_c.py (string builder) */

int64_t nc_strequals(int64_t a_ptr, int64_t b_ptr) {
    /* Compare two strings for equality */
    const char* a = (const char*)(intptr_t)a_ptr;
    const char* b = (const char*)(intptr_t)b_ptr;
    if (!a) a = "";
    if (!b) b = "";
    return (int64_t)(strcmp(a, b) == 0);
}

int64_t nc_chr(int64_t code) {
    /* Convert int (ASCII/Unicode codepoint) to single-char string */
    char* buf = (char*)malloc(5);  /* max 4 bytes UTF-8 + null */
    if (code < 0x80) {
        buf[0] = (char)code;
        buf[1] = '\0';
    } else if (code < 0x800) {
        buf[0] = (char)(0xC0 | (code >> 6));
        buf[1] = (char)(0x80 | (code & 0x3F));
        buf[2] = '\0';
    } else {
        buf[0] = (char)(0xE0 | (code >> 12));
        buf[1] = (char)(0x80 | ((code >> 6) & 0x3F));
        buf[2] = (char)(0x80 | (code & 0x3F));
        buf[3] = '\0';
    }
    return (int64_t)(intptr_t)buf;
}

void nc_exit(int64_t code) {
    /* Terminate program with exit code */
    exit((int)code);
}

void __builtin_sleep_ms(int64_t ms) {
    /* Sleep for N milliseconds */
#ifdef _WIN32
    Sleep((DWORD)ms);  /* internal-ref */
#else
    useconds_t us = (useconds_t)(ms * 1000);
    usleep(us);
#endif
}

int64_t __builtin_time_now_ns(void) {
    /* Get current time in nanoseconds */
#ifdef _WIN32
    /* internal-ref: QPC in ns */
    LARGE_INTEGER freq, cnt;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&cnt);
    return (int64_t)(cnt.QuadPart * 1000000000LL / freq.QuadPart);
#else
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
#endif
}

int64_t __builtin_sys_exec(int64_t cmd_ptr) {
    /* Execute system command, return exit code */
    const char* cmd = (const char*)(intptr_t)cmd_ptr;
    if (!cmd) return -1;
    return (int64_t)system(cmd);
}

int64_t __builtin_exe_dir(void) {
    /* Get executable directory path */
    char path[4096];
    /* internal-ref: _NSGetExecutablePath is macOS-only. Linux: readlink
     * /proc/self/exe. Windows: GetModuleFileNameA (internal-ref). */
#ifdef _WIN32
    DWORD len = GetModuleFileNameA(NULL, path, sizeof(path) - 1);
    if (len == 0 || len >= sizeof(path) - 1) {
        getcwd(path, sizeof(path));
    }
#elif defined(__APPLE__)
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) != 0) {
        /* Fallback: cwd */
        getcwd(path, sizeof(path));
    }
#else
    ssize_t len = readlink("/proc/self/exe", path, sizeof(path) - 1);
    if (len <= 0) {
        getcwd(path, sizeof(path));
    } else {
        path[len] = '\0';
    }
#endif
    /* Strip executable name, keep directory */
    char* last_slash = strrchr(path, '/');
    if (last_slash) {
        *last_slash = '\0';
    }
    char* result = (char*)malloc(strlen(path) + 1);
    strcpy(result, path);
    return (int64_t)(intptr_t)result;
}

void nc_mem_free(int64_t ptr) {
    /* Free heap memory */
    void* p = (void*)(intptr_t)ptr;
    if (p) free(p);
}

void nc_mem_copy(int64_t dst, int64_t src, int64_t n) {
    /* Copy n bytes from src to dst */
    if (n > 0) {
        memcpy((void*)(intptr_t)dst, (void*)(intptr_t)src, (size_t)n);
    }
}

int64_t __builtin_range(int64_t start, int64_t end) {
    /* Create an array of sequential integers [start..end) */
    int64_t count = end - start;
    if (count < 0) count = 0;
    int64_t* arr = (int64_t*)calloc((size_t)(count + 1), sizeof(int64_t));
    arr[0] = count;  /* length at [0] */
    for (int64_t i = 0; i < count; i++) {
        arr[i + 1] = start + i;
    }
    return (int64_t)(intptr_t)(arr + 1);  /* return data pointer */
}

int64_t __builtin_dir_list(int64_t path_ptr) {
    /* List directory contents, return newline-separated string */
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    DIR* dir = opendir(path);
    if (!dir) return 0;
    /* Build result string */
    size_t capacity = 4096;
    char* result = (char*)malloc(capacity);
    result[0] = '\0';
    size_t len = 0;
    struct dirent* entry;
    while ((entry = readdir(dir)) != NULL) {
        const char* name = entry->d_name;
        if (name[0] == '.') continue;  /* skip hidden */
        size_t nl = strlen(name);
        if (len + nl + 2 > capacity) {
            capacity *= 2;
            result = (char*)realloc(result, capacity);
        }
        memcpy(result + len, name, nl);
        len += nl;
        result[len++] = '\n';
        result[len] = '\0';
    }
    closedir(dir);
    return (int64_t)(intptr_t)result;
}

int64_t __builtin_path_split(int64_t path_ptr) {
    /* Split path into directory + filename, return as "dir\nfile" string */
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    const char* last_slash = strrchr(path, '/');
    if (!last_slash) {
        /* No slash — all filename */
        char* buf = (char*)malloc(strlen(path) + 2);
        sprintf(buf, ".\n%s", path);
        return (int64_t)(intptr_t)buf;
    }
    size_t dir_len = last_slash - path;
    char* buf = (char*)malloc(dir_len + 1 + strlen(last_slash + 1) + 2);
    memcpy(buf, path, dir_len);
    buf[dir_len] = '\0';
    strcat(buf, "\n");
    strcat(buf, last_slash + 1);
    return (int64_t)(intptr_t)buf;
}

/* =========================================================================
 * XLSX (.xlsx) reader — replaces openpyxl
 * .xlsx = ZIP archive containing XML files.
 * Uses libz/libzip for decompression + simple XML extraction.
 * ========================================================================= */
#if __has_include(<zip.h>) && __has_include(<zlib.h>)
#include <zlib.h>
#include <zip.h>
#define NC_HAS_XLSX 1
#else
#define NC_HAS_XLSX 0
#endif

#if NC_HAS_XLSX

/* Read an .xlsx file and extract cell values from sheet 1.
 * Returns a string with cells separated by tabs and rows by newlines.
 * This is a minimal implementation: reads sharedStrings.xml + sheet1.xml.
 * Caller must free() the returned string. */

/* Helper: unzip a specific file from a ZIP archive */
static char* nc_unzip_file(const char* zip_path, const char* file_in_zip, int64_t* out_size) {
    int err = 0;
    struct zip* za = zip_open(zip_path, ZIP_RDONLY, &err);
    if (!za) return NULL;

    /* Find file by name */
    int64_t num_entries = zip_get_num_entries(za, 0);
    int found_idx = -1;
    for (int64_t i = 0; i < num_entries; i++) {
        const char* name = zip_get_name(za, i, 0);
        if (name && strcmp(name, file_in_zip) == 0) {
            found_idx = (int)i;
            break;
        }
    }

    if (found_idx < 0) {
        zip_close(za);
        return NULL;
    }

    /* Get uncompressed size */
    struct zip_stat st;
    zip_stat_init(&st);
    zip_stat_index(za, found_idx, 0, &st);

    /* Allocate buffer and read */
    char* buf = (char*)malloc(st.size + 1);
    if (!buf) { zip_close(za); return NULL; }

    struct zip_file* zf = zip_fopen_index(za, found_idx, 0);
    if (!zf) { free(buf); zip_close(za); return NULL; }

    int64_t total = 0;
    while (total < (int64_t)st.size) {
        int n = zip_fread(zf, buf + total, st.size - total);
        if (n <= 0) break;
        total += n;
    }
    buf[total] = '\0';
    *out_size = total;

    zip_fclose(zf);
    zip_close(za);
    return buf;
}

/* Simple XML tag value extractor.
 * Finds <tag>value</tag> and returns value (must be freed by caller).
 * Returns NULL if tag not found. */
static char* nc_xml_tag_value(const char* xml, const char* tag) {
    char open_tag[256];
    snprintf(open_tag, sizeof(open_tag), "<%s>", tag);
    char close_tag[256];
    snprintf(close_tag, sizeof(close_tag), "</%s>", tag);

    const char* start = strstr(xml, open_tag);
    if (!start) return NULL;
    start += strlen(open_tag);

    const char* end = strstr(start, close_tag);
    if (!end) return NULL;

    int64_t len = end - start;
    char* result = (char*)malloc(len + 1);
    memcpy(result, start, len);
    result[len] = '\0';
    return result;
}

/* Read .xlsx file: returns cell data as tab-separated rows (newline-separated).
 * Limited to string and number cells. */
/* Extract raw sheet XML from XLSX (ZIP decompress only, no XML parsing).
 * NC does the XML parsing in pure NC now. */
int64_t nc_xlsx_extract_xml(const char* filepath, int64_t sheet_num) {
    char path_buf[256];
    snprintf(path_buf, sizeof(path_buf), "xl/worksheets/sheet%lld.xml", (long long)sheet_num);
    int64_t sz = 0;
    char* xml = nc_unzip_file(filepath, path_buf, &sz);
    if (!xml) return 0;
    return (int64_t)(intptr_t)xml;
}

/* Extract sharedStrings XML from XLSX */
int64_t nc_xlsx_extract_shared(const char* filepath) {
    int64_t sz = 0;
    char* xml = nc_unzip_file(filepath, "xl/sharedStrings.xml", &sz);
    if (!xml) return 0;
    return (int64_t)(intptr_t)xml;
}

/* =========================================================================
 * Legacy XLSX reader (kept for backward compatibility)
 * ========================================================================= */
int64_t nc_xlsx_read(const char* filepath) {
    int64_t shared_size = 0;
    char* shared_xml = nc_unzip_file(filepath, "xl/sharedStrings.xml", &shared_size);
    /* shared_xml may be NULL if file uses inlineStr only */

    int64_t sheet_size = 0;
    char* sheet_xml = nc_unzip_file(filepath, "xl/worksheets/sheet1.xml", &sheet_size);
    if (!sheet_xml) {
        if (shared_xml) free(shared_xml);
        return 0;
    }

    /* Parse sheet XML — handles both inlineStr and sharedStrings formats.
     *
     * inlineStr:  <c r="A1" t="inlineStr"><is><t>Hostname</t></is></c>
     * sharedStr:  <c r="A1" t="s"><v>0</v></c>  (index into sharedStrings)
     * number:     <c r="A1"><v>42</v></c>
     */

    /* Build shared strings lookup table if available */
    /* Simple approach: extract all <t> or <v> values in document order,
     * detecting row boundaries from </row> tags. */

    /* Parse sheet XML using strstr-based scanning.
     * Handles: inlineStr (<t>text</t>), numbers (<v>42</v>),
     * row boundaries (</row>). */

    char* result = (char*)malloc(sheet_size + 4096);
    result[0] = '\0';
    int64_t offset = 0;
    int col = 0;
    int has_data = 0;

    /* Find start of sheetData */
    const char* p = strstr(sheet_xml, "<sheetData>");
    if (!p) p = sheet_xml;

    while (1) {
        /* Find next interesting tag */
        const char* next_t = strstr(p, "<t>");
        const char* next_v = strstr(p, "<v>");
        const char* next_row = strstr(p, "</row>");

        /* Pick the earliest match */
        const char* next = NULL;
        int tag_type = 0; /* 1=t, 2=v, 3=row */
        if (next_t && (!next || next_t < next)) { next = next_t; tag_type = 1; }
        if (next_v && (!next || next_v < next)) { next = next_v; tag_type = 2; }
        if (next_row && (!next || next_row < next)) { next = next_row; tag_type = 3; }

        if (!next) break; /* No more tags */

        if (tag_type == 3) {
            /* Row boundary */
            if (has_data) {
                result[offset++] = '\n';
            }
            col = 0;
            has_data = 0;
            p = next_row + 6;
        } else if (tag_type == 1) {
            /* <t>text</t> */
            const char* start = next_t + 3;
            const char* end = strstr(start, "</t>");
            if (!end) break;
            if (col > 0 && has_data) {
                result[offset++] = '\t';
            }
            int64_t vlen = end - start;
            memcpy(result + offset, start, vlen);
            offset += vlen;
            col++;
            has_data = 1;
            p = end + 4;
        } else {
            /* <v>value</v> */
            const char* start = next_v + 3;
            const char* end = strstr(start, "</v>");
            if (!end) break;
            if (col > 0 && has_data) {
                result[offset++] = '\t';
            }
            int64_t vlen = end - start;
            memcpy(result + offset, start, vlen);
            offset += vlen;
            col++;
            has_data = 1;
            p = end + 4;
        }
    }

    result[offset] = '\0';

    free(sheet_xml);
    if (shared_xml) free(shared_xml);
    return (int64_t)(intptr_t)result;
}

/* Read a specific cell (row, col) from sheet 1 of .xlsx file.
 * Returns the cell value as a string (caller-owned). */
int64_t nc_xlsx_read_cell(const char* filepath, int64_t row, int64_t col) {
    int64_t data_ptr = nc_xlsx_read(filepath);
    if (!data_ptr) return (int64_t)(intptr_t)strdup("");

    const char* data = (const char*)(intptr_t)data_ptr;
    const char* p = data;
    int64_t current_row = 0;
    int64_t current_col = 0;

    /* Navigate to the right row */
    while (current_row < row && *p) {
        if (*p == '\n') current_row++;
        p++;
    }
    if (!*p) { free((void*)data); return (int64_t)(intptr_t)strdup(""); }

    /* Navigate to the right column */
    while (current_col < col && *p && *p != '\n') {
        if (*p == '\t') current_col++;
        p++;
    }
    if (*p == '\n' || !*p) { free((void*)data); return (int64_t)(intptr_t)strdup(""); }

    /* Extract value */
    const char* start = p;
    while (*p && *p != '\t' && *p != '\n') p++;
    int64_t vlen = p - start;

    char* result = (char*)malloc(vlen + 1);
    memcpy(result, start, vlen);
    result[vlen] = '\0';

    free((void*)data);
    return (int64_t)(intptr_t)result;
}

/* Get sheet names from .xlsx file.
 * Returns newline-separated sheet names. */
int64_t nc_xlsx_sheet_names(const char* filepath) {
    int64_t wb_size = 0;
    char* wb_xml = nc_unzip_file(filepath, "xl/workbook.xml", &wb_size);
    if (!wb_xml) return 0;

    /* Extract all <sheet name="..."/> entries */
    char* result = (char*)malloc(wb_size);
    result[0] = '\0';
    int64_t offset = 0;

    const char* p = wb_xml;
    while ((p = strstr(p, "<sheet ")) != NULL) {
        const char* name_start = strstr(p, "name=\"");
        if (!name_start) { p += 7; continue; }
        name_start += 6;
        const char* name_end = strchr(name_start, '"');
        if (!name_end) break;

        int64_t nlen = name_end - name_start;
        if (offset > 0) result[offset++] = '\n';
        memcpy(result + offset, name_start, nlen);
        offset += nlen;

        p = name_end;
    }
    result[offset] = '\0';

    free(wb_xml);
    return (int64_t)(intptr_t)result;
}

/* Get number of sheets in .xlsx file */
int64_t nc_xlsx_sheet_count(const char* filepath) {
    int64_t names_ptr = nc_xlsx_sheet_names(filepath);
    if (!names_ptr) return 0;
    const char* names = (const char*)(intptr_t)names_ptr;
    int64_t count = 1;
    for (const char* p = names; *p; p++) {
        if (*p == '\n') count++;
    }
    free((void*)(intptr_t)names_ptr);
    return count;
}

#endif /* NC_HAS_XLSX */

/* =========================================================================
 * TSV/CSV parser — converts tab-separated text to flat int64 array.
 * NC cannot do char-by-char pointer arithmetic (ptr+1 = +8 bytes),
 * so this must live in C.
 *
 * Two-function API to avoid NC pointer output params:
 *   nc_tsv_dims(text, has_header) → (nrows << 32) | ncols
 *   nc_tsv_data(text, has_header, nrows, ncols) → flat int64 array ptr
 * ========================================================================= */

/* Pack nrows and ncols into a single int64 (high32=nrows, low32=ncols) */
int64_t nc_tsv_dims(const char* text, int64_t has_header) {
    if (!text || !*text) return 0;

    int64_t nrows = 0;
    int64_t ncols = 0;
    int64_t current_cols = 1;
    const char* p = text;

    while (*p) {
        if (*p == '\t') current_cols++;
        if (*p == '\n') {
            if (current_cols > ncols) ncols = current_cols;
            current_cols = 1;
            nrows++;
        }
        p++;
    }
    if (p > text && *(p-1) != '\n') {
        if (current_cols > ncols) ncols = current_cols;
        nrows++;
    }

    int64_t data_rows = has_header ? nrows - 1 : nrows;
    if (data_rows < 0) data_rows = 0;

    return (data_rows << 32) | (ncols & 0xFFFFFFFF);
}

/* Current Unix timestamp */
int64_t nc_time_unix(void) {
    return (int64_t)time(NULL);
}

/* =========================================================================
 * String utilities used by stdlib modules
 * ========================================================================= */

int64_t __nc_strstr(const char* haystack, const char* needle) {
    const char* found = strstr(haystack, needle);
    return found ? (int64_t)(intptr_t)found : 0;
}

int64_t __nc_parse_int(const char* str, int64_t len) {
    int64_t result = 0;
    int64_t i = 0;
    int neg = 0;
    if (i < len && str[i] == '-') { neg = 1; i++; }
    while (i < len) {
        if (str[i] >= '0' && str[i] <= '9') {
            result = result * 10 + (str[i] - '0');
        } else break;
        i++;
    }
    return neg ? -result : result;
}

/* =========================================================================
 * TCP / HTTP builtins — used by gui.nc, net.nc, http.nc
 * Minimal implementations using POSIX sockets.
 * internal-ref: Windows-build krijgt stubs (WSA/Winsock-port is apart ticket);
 * de internal-ref E2E gebruikt geen TCP.
 * ========================================================================= */
#ifndef _WIN32
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#endif

#ifndef _WIN32
int64_t __builtin_tcp_listen(int64_t family, int64_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    int opt = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = INADDR_ANY;
    addr.sin_port = htons((uint16_t)port);

    if (bind(fd, (struct sockaddr*)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }
    if (listen(fd, 16) < 0) {
        close(fd);
        return -1;
    }
    return (int64_t)fd;
}

int64_t __builtin_tcp_accept(int64_t server_fd) {
    struct sockaddr_in client_addr;
    socklen_t client_len = sizeof(client_addr);
    int fd = accept((int)server_fd, (struct sockaddr*)&client_addr, &client_len);
    return (int64_t)fd;
}

/* Read from socket with timeout */
int64_t __builtin_tcp_recv(int64_t fd, int64_t bufsize) {
    char* buf = (char*)malloc(bufsize + 1);
    if (!buf) return 0;

    /* Set recv timeout */
    struct timeval tv;
    tv.tv_sec = 2;
    tv.tv_usec = 0;
    setsockopt((int)fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    int64_t total = 0;
    while (total < bufsize) {
        int n = recv((int)fd, buf + total, bufsize - total, 0);
        if (n <= 0) break;
        total += n;
        /* Check for end of HTTP request */
        if (total >= 4 && strstr(buf, "\r\n\r\n")) break;
    }
    buf[total] = '\0';
    return (int64_t)(intptr_t)buf;
}

int64_t __builtin_tcp_send(int64_t fd, const char* data) {
    int64_t len = (int64_t)strlen(data);
    int64_t total = 0;
    while (total < len) {
        int n = send((int)fd, data + total, len - total, 0);
        if (n <= 0) break;
        total += n;
    }
    return total;
}

void __builtin_tcp_close(int64_t fd) {
    close((int)fd);
}

/* Extract HTTP path from request line: "GET /path HTTP/1.1\r\n..." */
int64_t nc_http_path(const char* request) {
    /* Skip "GET " or "POST " */
    const char* p = request;
    while (*p && *p != ' ') p++;
    if (*p != ' ') return (int64_t)(intptr_t)strdup("/");
    p++; /* skip space */
    const char* start = p;
    while (*p && *p != ' ' && *p != '\r' && *p != '\n') p++;
    int64_t len = p - start;
    char* path = (char*)malloc(len + 1);
    memcpy(path, start, len);
    path[len] = '\0';
    return (int64_t)(intptr_t)path;
}
#endif /* !_WIN32 TCP-implementaties */

/* HTTP response accessors — stubs (real HTTP client not yet implemented) */
int64_t __builtin_http_status_code(int64_t response) { return 200; }
int64_t __builtin_http_response_headers(int64_t response) { return 0; }

#ifdef _WIN32
/* internal-ref: TCP-stubs voor Windows (Winsock-port = later ticket) */
int64_t __builtin_tcp_listen(int64_t family, int64_t port) {
    (void)family; (void)port; return -1;
}
int64_t __builtin_tcp_accept(int64_t server_fd) {
    (void)server_fd; return -1;
}
int64_t __builtin_tcp_recv(int64_t fd, int64_t bufsize) {
    (void)fd; (void)bufsize; return -1;
}
int64_t __builtin_tcp_send(int64_t fd, const char* data) {
    (void)fd; (void)data; return -1;
}
void __builtin_tcp_close(int64_t fd) { (void)fd; }
int64_t nc_http_path(const char* request) {
    (void)request; return (int64_t)(intptr_t)"";
}
#endif

/* =========================================================================
 * NC TCP aliases — clang treats __builtin_* names as compiler builtins.
 * NC code uses nc_tcp_* names instead, which resolve to the same functions.
 * ========================================================================= */
int64_t nc_tcp_listen_impl(int64_t family, int64_t port) {
    return __builtin_tcp_listen(family, port);
}
int64_t nc_tcp_accept_impl(int64_t server_fd) {
    return __builtin_tcp_accept(server_fd);
}
int64_t nc_tcp_recv_impl(int64_t fd, int64_t bufsize) {
    return __builtin_tcp_recv(fd, bufsize);
}
int64_t nc_tcp_send_impl(int64_t fd, const char* data) {
    return __builtin_tcp_send(fd, data);
}
void nc_tcp_close_impl(int64_t fd) {
    __builtin_tcp_close(fd);
}
int64_t nc_http_extract_path_impl(const char* request) {
    return nc_http_path(request);
}
int64_t __builtin_http_response_body(int64_t response) { return 0; }

/* =========================================================================
 * File I/O builtins — file descriptor based (open/read/write/close)
 * Used by other stdlib modules.
 * ========================================================================= */

/* Open file for reading (mode=0: read, mode=1: write/truncate, mode=2: append) */
int64_t __builtin_file_open(const char* path, int64_t mode) {
    const char* m;
    if (mode == 0) m = "rb";
    else if (mode == 1) m = "wb";
    else m = "ab";
    FILE* f = fopen(path, m);
    return f ? (int64_t)(intptr_t)f : -1;
}

int64_t __builtin_file_open_read(const char* path) {
    return __builtin_file_open(path, 0);
}

int64_t __builtin_file_open_write(const char* path) {
    return __builtin_file_open(path, 1);
}

int64_t __builtin_file_open_append(const char* path) {
    return __builtin_file_open(path, 2);
}

/* Read up to bufsize bytes from file into buf. Returns bytes read. */
int64_t __builtin_file_read(int64_t fd, char* buf, int64_t bufsize) {
    FILE* f = (FILE*)(intptr_t)fd;
    if (!f) return -1;
    size_t n = fread(buf, 1, (size_t)bufsize, f);
    return (int64_t)n;
}

/* Write a string to file. Returns bytes written. */
int64_t __builtin_file_write_str(int64_t fd, const char* str) {
    FILE* f = (FILE*)(intptr_t)fd;
    if (!f) return -1;
    size_t len = strlen(str);
    size_t n = fwrite(str, 1, len, f);
    return (int64_t)n;
}

/* Write bytes to file. Returns bytes written. */
int64_t __builtin_file_write(int64_t fd, const char* buf, int64_t len) {
    FILE* f = (FILE*)(intptr_t)fd;
    if (!f) return -1;
    size_t n = fwrite(buf, 1, (size_t)len, f);
    return (int64_t)n;
}

/* Close file */
void __builtin_file_close(int64_t fd) {
    FILE* f = (FILE*)(intptr_t)fd;
    if (f) fclose(f);
}

/* Get file size in bytes. Returns -1 if file not found. */
int64_t __builtin_file_size(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) return -1;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fclose(f);
    return (int64_t)size;
}

/* Check if file exists. Returns 1 if exists, 0 if not. */
int64_t __builtin_file_exists(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) return 0;
    fclose(f);
    return 1;
}

/* Create directory (returns 0 on success) */
#include <sys/stat.h>
#include <sys/types.h>
int64_t __builtin_mkdir(const char* path) {
#ifdef _WIN32
    return (int64_t)_mkdir(path);
#else
    return (int64_t)mkdir(path, 0755);
#endif
}

/* =========================================================================
 * NC user-level file I/O functions (called as file_read/file_write/etc)
 * These are the NC-facing names that map to __builtin_file_* C functions.
 * ========================================================================= */

/* file_exists(path) → 1 or 0 */
int64_t file_exists(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) return 0;
    fclose(f);
    return 1;
}

/* file_size(path) → bytes or -1 */
int64_t file_size(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) return -1;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fclose(f);
    return (int64_t)size;
}

/* file_write(path, content) → bytes written */
int64_t file_write(const char* path, const char* content) {
    FILE* f = fopen(path, "wb");
    if (!f) return -1;
    size_t len = strlen(content);
    size_t n = fwrite(content, 1, len, f);
    fclose(f);
    return (int64_t)n;
}

/* file_append(path, content) → bytes written */
int64_t file_append(const char* path, const char* content) {
    FILE* f = fopen(path, "ab");
    if (!f) return -1;
    size_t len = strlen(content);
    size_t n = fwrite(content, 1, len, f);
    fclose(f);
    return (int64_t)n;
}

/* file_delete(path) → 0 on success */
int64_t file_delete(const char* path) {
    return (int64_t)remove(path);
}

/* =========================================================================
 * NC Key-Value Store (file-backed, for user-level NC programs)
 * Each table is a directory, each key is a file.
 * Named nc_db_* to avoid conflicts with NoodleDB bridge (ndb_db_*).
 * ========================================================================= */

#include <sys/stat.h>
#include <errno.h>
#include <dirent.h>

static char nc_db_base_path[512] = ".ndb";

static void nc_db_ensure_table_dir(const char* table) {
    char path[512];
    snprintf(path, sizeof(path), "%s/%s", nc_db_base_path, table);
    mkdir(nc_db_base_path, 0755);
    mkdir(path, 0755);
}

static void nc_db_key_path(char* buf, size_t bufsz, const char* table, const char* key) {
    snprintf(buf, bufsz, "%s/%s/%s", nc_db_base_path, table, key);
}

int64_t nc_db_init(int64_t db_path) {
    const char* path = (const char*)(intptr_t)db_path;
    strncpy(nc_db_base_path, path, sizeof(nc_db_base_path) - 1);
    nc_db_base_path[sizeof(nc_db_base_path) - 1] = 0;
    mkdir(path, 0755);
    return 0;
}

int64_t nc_db_store(int64_t table_ptr, int64_t key_ptr, int64_t value_ptr) {
    const char* table = (const char*)(intptr_t)table_ptr;
    const char* key = (const char*)(intptr_t)key_ptr;
    const char* value = (const char*)(intptr_t)value_ptr;
    nc_db_ensure_table_dir(table);
    char path[512];
    nc_db_key_path(path, sizeof(path), table, key);
    FILE* f = fopen(path, "wb");
    if (!f) return -1;
    fwrite(value, 1, strlen(value), f);
    fclose(f);
    return 0;
}

int64_t nc_db_lookup(int64_t table_ptr, int64_t key_ptr) {
    const char* table = (const char*)(intptr_t)table_ptr;
    const char* key = (const char*)(intptr_t)key_ptr;
    char path[512];
    nc_db_key_path(path, sizeof(path), table, key);
    FILE* f = fopen(path, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* buf = (char*)malloc(size + 1);
    fread(buf, 1, size, f);
    buf[size] = 0;
    fclose(f);
    return (int64_t)buf;
}

int64_t nc_db_count(int64_t table_ptr) {
    const char* table = (const char*)(intptr_t)table_ptr;
    char path[512];
    snprintf(path, sizeof(path), "%s/%s", nc_db_base_path, table);
    DIR* d = opendir(path);
    if (!d) return 0;
    int64_t count = 0;
    struct dirent* ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        count++;
    }
    closedir(d);
    return count;
}

int64_t nc_db_delete(int64_t table_ptr, int64_t key_ptr) {
    const char* table = (const char*)(intptr_t)table_ptr;
    const char* key = (const char*)(intptr_t)key_ptr;
    char path[512];
    nc_db_key_path(path, sizeof(path), table, key);
    return (int64_t)remove(path);
}

/* =========================================================================
 * SHA-256 hash using OpenSSL (already linked via -lcrypto)
 * internal-ref: op systemen zonder OpenSSL dev headers (Dell Ubuntu zonder
 * libssl-dev) valt dit terug op nc_sha256_stub.c-achtige eigen impl.
 * ========================================================================= */
/* internal-ref had al een standalone FIPS 180-4 fallback voor systemen zonder
 * OpenSSL dev-headers (Dell). Op macOS is Homebrew-openssl geinstalleerd
 * maar NIET in de default include-path van clang — __has_include detecteert
 * dit netjes: geen header gevonden -> standalone fallback (zelfde interface). */
/* internal-ref-Windows (16nov): MSYS2 levert openssl-headers maar link_flags
 * blijft leeg op mingw → undefined reference SHA256. Op Windows de
 * standalone FIPS 180-4 fallback gebruiken (zelfde interface, géén lib). */
#if !defined(_WIN32) && (defined(NC_HAS_OPENSSL) || (defined(__has_include) && __has_include(<openssl/sha.h>)))
#include <openssl/sha.h>
#define NC_SHA256_OPENSSL 1
#else
/* Minimale standalone SHA-256 (FIPS 180-4) voor platformen zonder
 * OpenSSL headers. Zelfde interface: 32-byte digest. */
#include <string.h>
static void nc_sha256_raw(const unsigned char* data, size_t len,
                          unsigned char out[32]) {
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
        0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2};
    uint32_t h[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,
                     0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    /* padding: 0x80, nullen, 64-bit big-endian lengte */
    size_t total = len + 1 + 8;
    size_t padded_len = ((total + 63) / 64) * 64;
    unsigned char* buf = (unsigned char*)calloc(padded_len, 1);
    if (!buf) { memset(out, 0, 32); return; }
    memcpy(buf, data, len);
    buf[len] = 0x80;
    uint64_t bits = (uint64_t)len * 8;
    for (int i = 0; i < 8; i++)
        buf[padded_len - 1 - i] = (unsigned char)(bits >> (8 * i));
    for (size_t off = 0; off < padded_len; off += 64) {
        uint32_t w[64];
        for (int i = 0; i < 16; i++)
            w[i] = ((uint32_t)buf[off+4*i] << 24) | ((uint32_t)buf[off+4*i+1] << 16)
                 | ((uint32_t)buf[off+4*i+2] << 8) | (uint32_t)buf[off+4*i+3];
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = ((w[i-15] >> 7) | (w[i-15] << 25))
                        ^ ((w[i-15] >> 18) | (w[i-15] << 14)) ^ (w[i-15] >> 3);
            uint32_t s1 = ((w[i-2] >> 17) | (w[i-2] << 15))
                        ^ ((w[i-2] >> 19) | (w[i-2] << 13)) ^ (w[i-2] >> 10);
            w[i] = w[i-16] + s0 + w[i-7] + s1;
        }
        uint32_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4],f=h[5],g=h[6],hh=h[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = ((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21))
                        ^ ((e >> 25) | (e << 7));
            uint32_t ch = (e & f) ^ (~e & g);
            uint32_t t1 = hh + S1 + ch + K[i] + w[i];
            uint32_t S0 = ((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19))
                        ^ ((a >> 22) | (a << 10));
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = S0 + maj;
            hh=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
        }
        h[0]+=a; h[1]+=b; h[2]+=c; h[3]+=d; h[4]+=e; h[5]+=f; h[6]+=g; h[7]+=hh;
    }
    free(buf);
    for (int i = 0; i < 8; i++) {
        out[4*i]   = (unsigned char)(h[i] >> 24);
        out[4*i+1] = (unsigned char)(h[i] >> 16);
        out[4*i+2] = (unsigned char)(h[i] >> 8);
        out[4*i+3] = (unsigned char)(h[i]);
    }
}
#define SHA256_DIGEST_LENGTH 32
typedef struct { } SHA256_CTX;  /* dummy: fallback gebruikt nc_sha256_raw */
#endif

int64_t __builtin_crypto_hash_sha256(const char* data, int64_t len) {
    unsigned char hash[SHA256_DIGEST_LENGTH];
#if NC_SHA256_OPENSSL
    SHA256((const unsigned char*)data, (size_t)len, hash);
#else
    nc_sha256_raw((const unsigned char*)data, (size_t)len, hash);
#endif
    /* Convert to hex string */
    char* hex = (char*)malloc(65);
    for (int i = 0; i < 32; i++) {
        sprintf(hex + i * 2, "%02x", hash[i]);
    }
    hex[64] = 0;
    return (int64_t)hex;
}
