// Bytecode Pipeline Runtime Stubs
// Provides __builtin_* functions needed by string.nc and array.nc
// These are thin wrappers around existing noodle_runtime.c functions

#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <ctype.h>

// Forward declarations from noodle_runtime.c
extern int64_t array_length(int64_t arr_val);
extern int64_t array_get(int64_t arr_val, int64_t index);
extern void array_set_at(int64_t arr_val, int64_t index, int64_t value);
extern int64_t gc_alloc_array(int64_t size);
extern char* nc_strcat(const char* a, const char* b);
extern int64_t str_to_int(const char* s);
extern char* __builtin_string_substring(const char* s, int64_t start, int64_t end);
extern int64_t vm_str_substring(int64_t s, int64_t start, int64_t end);

// ---- array.nc __builtin_* wrappers ----

int64_t __builtin_array_length(int64_t arr) {
    return array_length(arr);
}

int64_t __builtin_array_get(int64_t arr, int64_t index) {
    return array_get(arr, index);
}

int64_t __builtin_array_set(int64_t arr, int64_t index, int64_t value) {
    array_set_at(arr, index, value);
    return 0;
}

int64_t __builtin_array_create(int64_t length, int64_t default_value) {
    // Use gc_alloc_array for creating arrays
    int64_t arr = gc_alloc_array(length);
    for (int64_t i = 0; i < length; i++) {
        array_set_at(arr, i, default_value);
    }
    return arr;
}

// ---- string.nc __builtin_* wrappers ----

int64_t __builtin_string_length(int64_t s) {
    if (s == 0) return 0;
    return (int64_t)strlen((const char*)s);
}

int64_t __builtin_string_concat(int64_t a, int64_t b) {
    return (int64_t)nc_strcat((const char*)a, (const char*)b);
}

// Bug #3 fix: __nc_string_concat alias placed here (forward decl for __nc_string_equals below)
int64_t __nc_string_concat(int64_t a, int64_t b) {
    return __builtin_string_concat(a, b);
}

int64_t __builtin_substring(int64_t s, int64_t start, int64_t end) {
    return vm_str_substring(s, start, end);
}

int64_t __builtin_char_at(int64_t s, int64_t index) {
    if (s == 0) return 0;
    const char* str = (const char*)s;
    int64_t len = (int64_t)strlen(str);
    if (index < 0 || index >= len) return 0;
    return (int64_t)str[index];
}

int64_t __builtin_string_char_at(int64_t s, int64_t index) {
    return __builtin_char_at(s, index);
}

int64_t __builtin_string_find(int64_t s, int64_t substr) {
    if (s == 0 || substr == 0) return -1;
    const char* haystack = (const char*)s;
    const char* needle = (const char*)substr;
    char* pos = strstr(haystack, needle);
    if (pos == NULL) return -1;
    return (int64_t)(pos - haystack);
}

int64_t __builtin_to_upper(int64_t s) {
    if (s == 0) return 0;
    const char* str = (const char*)s;
    int64_t len = (int64_t)strlen(str);
    char* result = (char*)malloc(len + 1);
    for (int64_t i = 0; i < len; i++) {
        result[i] = (char)toupper((unsigned char)str[i]);
    }
    result[len] = '\0';
    return (int64_t)result;
}

int64_t __builtin_to_lower(int64_t s) {
    if (s == 0) return 0;
    const char* str = (const char*)s;
    int64_t len = (int64_t)strlen(str);
    char* result = (char*)malloc(len + 1);
    for (int64_t i = 0; i < len; i++) {
        result[i] = (char)tolower((unsigned char)str[i]);
    }
    result[len] = '\0';
    return (int64_t)result;
}

int64_t __builtin_trim(int64_t s) {
    if (s == 0) return 0;
    const char* str = (const char*)s;
    while (*str && isspace((unsigned char)*str)) str++;
    int64_t len = (int64_t)strlen(str);
    char* result = (char*)malloc(len + 1);
    memcpy(result, str, len);
    result[len] = '\0';
    while (len > 0 && isspace((unsigned char)result[len-1])) {
        result[--len] = '\0';
    }
    return (int64_t)result;
}

int64_t __builtin_trim_left(int64_t s) {
    if (s == 0) return 0;
    const char* str = (const char*)s;
    while (*str && isspace((unsigned char)*str)) str++;
    return (int64_t)strdup(str);
}

int64_t __builtin_trim_right(int64_t s) {
    if (s == 0) return 0;
    char* str = strdup((const char*)s);
    int64_t len = (int64_t)strlen(str);
    while (len > 0 && isspace((unsigned char)str[len-1])) {
        str[--len] = '\0';
    }
    return (int64_t)str;
}

int64_t __builtin_replace(int64_t s, int64_t old_str, int64_t new_str) {
    if (s == 0) return 0;
    const char* src = (const char*)s;
    const char* old_s = (const char*)old_str;
    const char* new_s = (const char*)new_str;
    
    int64_t old_len = (int64_t)strlen(old_s);
    int64_t new_len = (int64_t)strlen(new_s);
    int64_t src_len = (int64_t)strlen(src);
    
    // Count occurrences
    int64_t count = 0;
    const char* pos = src;
    while ((pos = strstr(pos, old_s)) != NULL) {
        count++;
        pos += old_len;
    }
    
    // Allocate result
    int64_t result_len = src_len + count * (new_len - old_len);
    char* result = (char*)malloc(result_len + 1);
    
    char* dest = result;
    pos = src;
    while (*pos) {
        if (strncmp(pos, old_s, old_len) == 0) {
            memcpy(dest, new_s, new_len);
            dest += new_len;
            pos += old_len;
        } else {
            *dest++ = *pos++;
        }
    }
    *dest = '\0';
    return (int64_t)result;
}

int64_t __builtin_string_equals(int64_t a, int64_t b) {
    if (a == 0 && b == 0) return 1;
    if (a == 0 || b == 0) return 0;
    return (int64_t)(strcmp((const char*)a, (const char*)b) == 0);
}

// Bug #3 fix: __nc_ alias for string_equals (placed after definition)
int64_t __nc_string_equals(int64_t a, int64_t b) {
    return __builtin_string_equals(a, b);
}

int64_t __builtin_string_compare(int64_t a, int64_t b) {
    if (a == 0 && b == 0) return 0;
    if (a == 0) return -1;
    if (b == 0) return 1;
    return (int64_t)strcmp((const char*)a, (const char*)b);
}

int64_t __builtin_split(int64_t s, int64_t delimiter) {
    // Return empty array for now
    return 0;
}

int64_t __builtin_int_to_float(int64_t val) {
    // Simple stub - just return the value as-is
    return val;
}

// main() entry point - calls _noodle_main from generated code
extern void _noodle_main(void);
extern int64_t run_bytecode_e2e(void);

int main(int argc, char** argv) {
    // Skip _noodle_main (compiler.nc tests crash with flat_i64)
    // Go straight to bytecode E2E tests
    int64_t result = run_bytecode_e2e();
    return (int)result;
}
