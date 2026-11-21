// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* min2_test.c — test nested + array cases */
#include "nc_nbf.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

int main(void) {
    /* Test 1: nested object */
    fprintf(stderr, "=== Test: nested dot notation ===\n");
    {
        int64_t b = nbf_begin();
        int64_t inner = nbf_begin_object();
        nbf_object_add(inner, "port", nbf_make_int(8905));
        int64_t outer = nbf_begin_object();
        nbf_object_add(outer, "server", inner);
        nbf_set_root(b, outer);
        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        fprintf(stderr, "  server.port type=0x%02x\n", nbf_type(nbf_obj_get(r, "server")));
        int64_t port = nbf_obj_get_int(r, "server.port");
        fprintf(stderr, "  port=%lld (expect 8905)\n", (long long)port);
        nbf_close(r);
        free((void*)buf);
    }

    /* Test 2: array */
    fprintf(stderr, "\n=== Test: array ===\n");
    {
        int64_t b = nbf_begin();
        int64_t arr = nbf_begin_array();
        nbf_array_add(arr, nbf_make_int(10));
        nbf_array_add(arr, nbf_make_int(20));
        nbf_array_add(arr, nbf_make_int(30));
        nbf_set_root(b, arr);
        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        int64_t cnt = nbf_arr_count(r);
        fprintf(stderr, "  count=%lld (expect 3)\n", (long long)cnt);
        for (int i = 0; i < cnt; i++) {
            fprintf(stderr, "  [%d]=%lld\n", i, (long long)nbf_arr_get_int(r, i));
        }
        nbf_close(r);
        free((void*)buf);
    }

    /* Test 3: array of strings */
    fprintf(stderr, "\n=== Test: array of strings ===\n");
    {
        int64_t b = nbf_begin();
        int64_t arr = nbf_begin_array();
        nbf_array_add(arr, nbf_make_str("noodle"));
        nbf_array_add(arr, nbf_make_str("delta"));
        nbf_set_root(b, arr);
        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        int64_t cnt = nbf_arr_count(r);
        fprintf(stderr, "  count=%lld\n", (long long)cnt);
        for (int i = 0; i < cnt; i++) {
            const char *s = nbf_arr_get_str(r, i);
            fprintf(stderr, "  [%d]='%s'\n", i, s ? s : "NULL");
        }
        nbf_close(r);
        free((void*)buf);
    }

    fprintf(stderr, "\nALL DONE\n");
    return 0;
}
