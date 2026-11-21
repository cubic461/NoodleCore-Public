// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* test_nc_nbf2.c — Clean NBF test suite (no JSON interop, no benchmark) */
#include "nc_nbf.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>

static int failures = 0;
#define TEST(name) printf("  test %-40s ", name)
#define PASS() printf("✅\n")
#define FAIL(msg) do { printf("❌ %s\n", msg); failures++; } while(0)

int main(void) {
    printf("=== NBF Tests (clean) ===\n\n");

    /* 1: simple object */
    {
        TEST("simple object");
        int64_t b = nbf_begin();
        int64_t obj = nbf_begin_object();
        nbf_object_add(obj, "name", nbf_make_str("NoodleDB"));
        nbf_object_add(obj, "version", nbf_make_int(42));
        nbf_object_add(obj, "active", nbf_make_bool(1));
        nbf_set_root(b, obj);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        const char *name = nbf_obj_get_str(r, "name");
        int64_t ver = nbf_obj_get_int(r, "version");
        if (!name || strcmp(name, "NoodleDB") != 0) { FAIL("name"); goto e1; }
        if (ver != 42) { FAIL("version"); goto e1; }
        PASS();
        e1: nbf_close(r); free((void*)buf);
    }

    /* 2: nested */
    {
        TEST("nested dot notation");
        int64_t b = nbf_begin();
        int64_t inner = nbf_begin_object();
        nbf_object_add(inner, "port", nbf_make_int(8905));
        nbf_object_add(inner, "host", nbf_make_str("localhost"));
        int64_t outer = nbf_begin_object();
        nbf_object_add(outer, "server", inner);
        nbf_object_add(outer, "debug", nbf_make_bool(0));
        nbf_set_root(b, outer);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        int64_t port = nbf_obj_get_int(r, "server.port");
        const char *host = nbf_obj_get_str(r, "server.host");
        if (port != 8905) { printf("got %lld ", (long long)port); FAIL("port"); goto e2; }
        if (!host || strcmp(host, "localhost") != 0) { FAIL("host"); goto e2; }
        PASS();
        e2: nbf_close(r); free((void*)buf);
    }

    /* 3: array of int */
    {
        TEST("array of int");
        int64_t b = nbf_begin();
        int64_t arr = nbf_begin_array();
        nbf_array_add(arr, nbf_make_int(8080));
        nbf_array_add(arr, nbf_make_int(8905));
        nbf_array_add(arr, nbf_make_int(8090));
        nbf_set_root(b, arr);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        int64_t cnt = nbf_arr_count(r);
        if (cnt != 3) { FAIL("count"); goto e3; }
        if (nbf_arr_get_int(r,0)!=8080 || nbf_arr_get_int(r,1)!=8905 || nbf_arr_get_int(r,2)!=8090) { FAIL("vals"); goto e3; }
        PASS();
        e3: nbf_close(r); free((void*)buf);
    }

    /* 4: array of string */
    {
        TEST("array of string");
        int64_t b = nbf_begin();
        int64_t arr = nbf_begin_array();
        nbf_array_add(arr, nbf_make_str("noodle"));
        nbf_array_add(arr, nbf_make_str("delta"));
        nbf_array_add(arr, nbf_make_str("bouwmachine"));
        nbf_set_root(b, arr);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        const char *s0 = nbf_arr_get_str(r, 0);
        const char *s2 = nbf_arr_get_str(r, 2);
        if (!s0 || strcmp(s0, "noodle") != 0) { printf("got '%s' ", s0?s0:"NULL"); FAIL("s0"); goto e4; }
        if (!s2 || strcmp(s2, "bouwmachine") != 0) { FAIL("s2"); goto e4; }
        PASS();
        e4: nbf_close(r); free((void*)buf);
    }

    /* 5: float */
    {
        TEST("float64");
        int64_t b = nbf_begin();
        int64_t obj = nbf_begin_object();
        nbf_object_add(obj, "pi", nbf_make_float(3.14159265358979));
        nbf_object_add(obj, "neg", nbf_make_float(-42.5));
        nbf_set_root(b, obj);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        double pi = nbf_obj_get_float(r, "pi");
        double neg = nbf_obj_get_float(r, "neg");
        if (pi != 3.14159265358979) { FAIL("pi"); goto e5; }
        if (neg != -42.5) { FAIL("neg"); goto e5; }
        PASS();
        e5: nbf_close(r); free((void*)buf);
    }

    /* 6: null/bool */
    {
        TEST("null and bool");
        int64_t b = nbf_begin();
        int64_t obj = nbf_begin_object();
        nbf_object_add(obj, "nothing", nbf_make_null());
        nbf_object_add(obj, "yes", nbf_make_bool(1));
        nbf_object_add(obj, "no", nbf_make_bool(0));
        nbf_set_root(b, obj);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        if (nbf_type(nbf_obj_get(r, "nothing")) != NBF_NULL) { FAIL("null"); goto e6; }
        if (nbf_type(nbf_obj_get(r, "yes")) != NBF_TRUE) { FAIL("true"); goto e6; }
        if (nbf_type(nbf_obj_get(r, "no")) != NBF_FALSE) { FAIL("false"); goto e6; }
        PASS();
        e6: nbf_close(r); free((void*)buf);
    }

    /* 7: complex nested */
    {
        TEST("complex nested metadata");
        int64_t b = nbf_begin();
        int64_t config = nbf_begin_object();
        nbf_object_add(config, "chunk_size", nbf_make_int(512));
        nbf_object_add(config, "max_results", nbf_make_int(10));
        int64_t sources = nbf_begin_array();
        nbf_array_add(sources, nbf_make_str("noodle"));
        nbf_array_add(sources, nbf_make_str("delta"));
        nbf_array_add(sources, nbf_make_str("bouwmachine"));
        int64_t root = nbf_begin_object();
        nbf_object_add(root, "doc_count", nbf_make_int(7649));
        nbf_object_add(root, "sources", sources);
        nbf_object_add(root, "config", config);
        nbf_set_root(b, root);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);
        if (nbf_obj_get_int(r, "doc_count") != 7649) { FAIL("doc_count"); goto e7; }
        int64_t sc = nbf_arr_count(nbf_obj_get(r, "sources"));
        if (sc != 3) { FAIL("sources"); goto e7; }
        if (nbf_obj_get_int(r, "config.chunk_size") != 512) { FAIL("chunk"); goto e7; }
        PASS();
        e7: nbf_close(r); free((void*)buf);
    }

    /* 8: benchmark */
    {
        printf("\n=== Benchmark: 200-item array ===\n");
        int64_t b = nbf_begin();
        int64_t arr = nbf_begin_array();
        for (int i = 0; i < 200; i++) {
            int64_t item = nbf_begin_object();
            char name[32]; sprintf(name, "item_%d", i);
            nbf_object_add(item, "id", nbf_make_int(i));
            nbf_object_add(item, "name", nbf_make_str(name));
            nbf_array_add(arr, item);
        }
        int64_t root = nbf_begin_object();
        nbf_object_add(root, "items", arr);
        nbf_object_add(root, "count", nbf_make_int(200));
        nbf_set_root(b, root);
        int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
        printf("  NBF size: %lld bytes\n", (long long)sz);

        struct timespec t0, t1;
        clock_gettime(CLOCK_MONOTONIC, &t0);
        int iters = 10000;
        for (int i = 0; i < iters; i++) {
            int64_t r = nbf_open(buf, sz);
            int64_t items = nbf_obj_get(r, "items");
            int64_t cnt = nbf_arr_count(items);
            for (int j = 0; j < cnt; j++) {
                int64_t item = nbf_arr_get(items, j);
                nbf_obj_get_int(item, "id");
                nbf_obj_get_str(item, "name");
            }
            nbf_close(r);
        }
        clock_gettime(CLOCK_MONOTONIC, &t1);
        double ms = (t1.tv_sec - t0.tv_sec) * 1000.0 + (t1.tv_nsec - t0.tv_nsec) / 1e6;
        printf("  NBF: %d ops in %.1f ms (%.2f µs/op)\n", iters, ms, ms * 1000.0 / iters);
        free((void*)buf);
    }

    printf("\n=== Results: %d failures ===\n", failures);
    return failures ? 1 : 0;
}
