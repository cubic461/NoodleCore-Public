// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* main_gep_test.c — Test harness for GEP byte indexing fix (SELFHOST-365) */
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* NC functions */
extern int64_t gep_test_main(void);

void nc_test_print(int64_t val) {
    printf("  -> %lld\n", (long long)val);
}

void nc_test_print_str(int8_t* s) {
    printf("  -> str: \"%s\"\n", (char*)s);
}

int64_t nc_test_strlen(int8_t* s) {
    return (int64_t)strlen((char*)s);
}

void print(int64_t val) {
    if (val != 0) printf("[print] %s\n", (char*)(uintptr_t)val);
}

/* noodle_alloc — NC heap allocator (calloc-based) */
int64_t* noodle_alloc(int64_t size) {
    /* Size is in int64 units — convert to bytes */
    int64_t bytes = size * 8;
    return (int64_t*)calloc(bytes, 1);
}

int main(void) {
    printf("=== GEP Byte Indexing Test (SELFHOST-365) ===\n\n");
    printf("Expected results:\n");
    printf("  strlen = 16, first_char = 97\n");
    printf("  copy = \"application/json\"\n");
    printf("  bytes[0-3] = 97, 112, 112, 108\n\n");
    
    gep_test_main();
    
    printf("\n=== Test complete ===\n");
    return 0;
}
