// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* test_nc_nbf.c — Test NBF serialization + benchmark vs JSON */
#include "nc_nbf.h"
#include "nc_json.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>

static int failures = 0;
#define TEST(name) printf("  test %-40s ", name)
#define PASS() printf("✅\n")
#define FAIL(msg) do { printf("❌ %s\n", msg); failures++; } while(0)

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

int main(void) {
    printf("=== NBF Serializer/Deserializer Tests ===\n\n");

    /* ── Test 1: Simple object ── */
    {
        TEST("simple object build + read");
        int64_t b = nbf_begin();

        int64_t obj = nbf_begin_object();
        nbf_object_add(obj, "name", nbf_make_str("NoodleDB"));
        nbf_object_add(obj, "version", nbf_make_int(42));
        nbf_object_add(obj, "active", nbf_make_bool(1));
        nbf_set_root(b, obj);

        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        if (!buf || sz < 24) { FAIL("end returned NULL"); goto t2; }

        /* Verify header */
        if (memcmp(buf, "NBF1", 4) != 0) { FAIL("bad magic"); free((void*)buf); goto t2; }

        /* Read back */
        int64_t r = nbf_open(buf, sz);
        if (!r) { FAIL("open failed"); free((void*)buf); goto t2; }

        const char *name = nbf_obj_get_str(r, "name");
        if (!name || strcmp(name, "NoodleDB") != 0) { FAIL("name mismatch"); nbf_close(r); free((void*)buf); goto t2; }

        int64_t ver = nbf_obj_get_int(r, "version");
        if (ver != 42) { printf("got %lld ", ver); FAIL("version mismatch"); nbf_close(r); free((void*)buf); goto t2; }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t2:

    /* ── Test 2: Nested object ── */
    {
        TEST("nested object (dot notation)");
        int64_t b = nbf_begin();

        int64_t inner = nbf_begin_object();
        nbf_object_add(inner, "port", nbf_make_int(8905));
        nbf_object_add(inner, "host", nbf_make_str("localhost"));

        int64_t outer = nbf_begin_object();
        nbf_object_add(outer, "server", inner);
        nbf_object_add(outer, "debug", nbf_make_bool(0));
        nbf_set_root(b, outer);

        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);

        int64_t r = nbf_open(buf, sz);

        int64_t port = nbf_obj_get_int(r, "server.port");
        if (port != 8905) { printf("got %lld ", port); FAIL("port mismatch"); nbf_close(r); free((void*)buf); goto t3; }

        const char *host = nbf_obj_get_str(r, "server.host");
        if (!host || strcmp(host, "localhost") != 0) { FAIL("host mismatch"); nbf_close(r); free((void*)buf); goto t3; }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t3:

    /* ── Test 3: Array ── */
    {
        TEST("array of integers");
        int64_t b = nbf_begin();

        int64_t arr = nbf_begin_array();
        nbf_array_add(arr, nbf_make_int(8080));
        nbf_array_add(arr, nbf_make_int(8905));
        nbf_array_add(arr, nbf_make_int(8090));
        nbf_set_root(b, arr);

        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);

        int64_t count = nbf_arr_count(r);
        if (count != 3) { printf("got %lld ", count); FAIL("count != 3"); nbf_close(r); free((void*)buf); goto t4; }

        int64_t v0 = nbf_arr_get_int(r, 0);
        int64_t v1 = nbf_arr_get_int(r, 1);
        int64_t v2 = nbf_arr_get_int(r, 2);
        if (v0 != 8080 || v1 != 8905 || v2 != 8090) {
            printf("got %lld,%lld,%lld ", v0, v1, v2);
            FAIL("values mismatch");
            nbf_close(r); free((void*)buf); goto t4;
        }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t4:

    /* ── Test 4: Array of strings ── */
    {
        TEST("array of strings");
        int64_t b = nbf_begin();

        int64_t arr = nbf_begin_array();
        nbf_array_add(arr, nbf_make_str("noodle"));
        nbf_array_add(arr, nbf_make_str("delta"));
        nbf_array_add(arr, nbf_make_str("workstation"));
        nbf_set_root(b, arr);

        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);

        int64_t count = nbf_arr_count(r);
        if (count != 3) { FAIL("count != 3"); nbf_close(r); free((void*)buf); goto t5; }

        const char *s0 = nbf_arr_get_str(r, 0);
        if (!s0 || strcmp(s0, "noodle") != 0) { printf("got '%s' ", s0?s0:"NULL"); FAIL("s0 mismatch"); nbf_close(r); free((void*)buf); goto t5; }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t5:

    /* ── Test 5: Float values ── */
    {
        TEST("float64 precision");
        int64_t b = nbf_begin();

        int64_t obj = nbf_begin_object();
        nbf_object_add(obj, "pi", nbf_make_float(3.14159265358979));
        nbf_object_add(obj, "neg", nbf_make_float(-42.5));
        nbf_set_root(b, obj);

        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);

        double pi = nbf_obj_get_float(r, "pi");
        if (pi != 3.14159265358979) { printf("got %.15g ", pi); FAIL("pi mismatch"); nbf_close(r); free((void*)buf); goto t6; }

        double neg = nbf_obj_get_float(r, "neg");
        if (neg != -42.5) { FAIL("neg mismatch"); nbf_close(r); free((void*)buf); goto t6; }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t6:

    /* ── Test 6: Null and bool ── */
    {
        TEST("null and bool values");
        int64_t b = nbf_begin();

        int64_t obj = nbf_begin_object();
        nbf_object_add(obj, "nothing", nbf_make_null());
        nbf_object_add(obj, "yes", nbf_make_bool(1));
        nbf_object_add(obj, "no", nbf_make_bool(0));
        nbf_set_root(b, obj);

        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);

        uint8_t null_type = nbf_type(nbf_obj_get(r, "nothing"));
        if (null_type != NBF_NULL) { FAIL("null type wrong"); nbf_close(r); free((void*)buf); goto t7; }

        uint8_t yes_type = nbf_type(nbf_obj_get(r, "yes"));
        if (yes_type != NBF_TRUE) { FAIL("true type wrong"); nbf_close(r); free((void*)buf); goto t7; }

        uint8_t no_type = nbf_type(nbf_obj_get(r, "no"));
        if (no_type != NBF_FALSE) { FAIL("false type wrong"); nbf_close(r); free((void*)buf); goto t7; }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t7:

    /* ── Test 7: Complex nested (like NoodleDB metadata) ── */
    {
        TEST("complex nested metadata");
        int64_t b = nbf_begin();

        /* config object */
        int64_t config = nbf_begin_object();
        nbf_object_add(config, "chunk_size", nbf_make_int(512));
        nbf_object_add(config, "max_results", nbf_make_int(10));

        /* sources array */
        int64_t sources = nbf_begin_array();
        nbf_array_add(sources, nbf_make_str("noodle"));
        nbf_array_add(sources, nbf_make_str("delta"));
        nbf_array_add(sources, nbf_make_str("workstation"));

        /* root object */
        int64_t root = nbf_begin_object();
        nbf_object_add(root, "doc_count", nbf_make_int(7649));
        nbf_object_add(root, "sources", sources);
        nbf_object_add(root, "config", config);
        nbf_set_root(b, root);

        int64_t sz;
        const uint8_t *buf = nbf_end(b, &sz);
        int64_t r = nbf_open(buf, sz);

        int64_t dc = nbf_obj_get_int(r, "doc_count");
        if (dc != 7649) { FAIL("doc_count mismatch"); nbf_close(r); free((void*)buf); goto t8; }

        int64_t src_count = nbf_arr_count(nbf_obj_get(r, "sources"));
        if (src_count != 3) { printf("got %lld ", src_count); FAIL("sources count"); nbf_close(r); free((void*)buf); goto t8; }

        int64_t chunk = nbf_obj_get_int(r, "config.chunk_size");
        if (chunk != 512) { FAIL("config.chunk_size"); nbf_close(r); free((void*)buf); goto t8; }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t8:

    /* ── Test 8: NBF→JSON conversion (interop) ── */
    {
        TEST("NBF round-trip preserves data");
        /* Build NBF */
        int64_t b = nbf_begin();
        int64_t obj = nbf_begin_object();
        nbf_object_add(obj, "name", nbf_make_str("test"));
        nbf_object_add(obj, "count", nbf_make_int(100));
        nbf_set_root(b, obj);

        int64_t nbf_sz;
        const uint8_t *nbf_buf = nbf_end(b, &nbf_sz);

        /* Read NBF */
        int64_t r = nbf_open(nbf_buf, nbf_sz);
        const char *name = nbf_obj_get_str(r, "name");
        int64_t count = nbf_obj_get_int(r, "count");

        /* Serialize to JSON */
        int64_t jb = nc_json_begin();
        nc_json_add_str(jb, "name", name);
        nc_json_add_int(jb, "count", count);
        const char *json_str = nc_json_end(jb);

        /* Re-parse JSON */
        int64_t jh = nc_json_parse(json_str);
        const char *rt_name = nc_json_get_str(jh, "name");
        int64_t rt_count = nc_json_get_int(jh, "count");

        if (!rt_name || strcmp(rt_name, "test") != 0) { FAIL("rt name"); nbf_close(r); free((void*)nbf_buf); goto t9; }
        if (rt_count != 100) { FAIL("rt count"); nbf_close(r); free((void*)nbf_buf); nc_json_free(jh); goto t9; }

        nc_json_free(jh);
        nbf_close(r);
        free((void*)nbf_buf);
        PASS();
    }
    t9:

    /* ── Benchmark: NBF vs JSON ── */
    {
        printf("\n=== Benchmark: NBF vs JSON ===\n");

        /* Build equivalent data in both formats */
        /* JSON equivalent */
        char json_buf[8192];
        int off = 0;
        off += sprintf(json_buf+off, "{\"items\":[");
        for (int i = 0; i < 200; i++) {
            if (i > 0) off += sprintf(json_buf+off, ",");
            off += sprintf(json_buf+off, "{\"id\":%d,\"name\":\"item_%d\"}", i, i);
        }
        off += sprintf(json_buf+off, "],\"count\":200}");

        /* NBF equivalent */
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

        int64_t nbf_sz;
        const uint8_t *nbf_data = nbf_end(b, &nbf_sz);

        printf("  JSON size: %zu bytes\n", strlen(json_buf));
        printf("  NBF  size: %lld bytes (%.1f%% of JSON)\n",
               (long long)nbf_sz, (double)nbf_sz / strlen(json_buf) * 100.0);

        /* Benchmark JSON parse */
        int iters = 10000;
        double t0 = now_ms();
        for (int i = 0; i < iters; i++) {
            int64_t h = nc_json_parse(json_buf);
            nc_json_free(h);
        }
        double json_time = now_ms() - t0;

        /* Benchmark NBF open + scan all items */
        t0 = now_ms();
        for (int i = 0; i < iters;  i++) {
            int64_t r = nbf_open(nbf_data, nbf_sz);
            /* Access all 200 items to simulate real usage */
            int64_t items = nbf_obj_get(r, "items");
            int64_t count = nbf_arr_count(items);
            for (int j = 0; j < count; j++) {
                int64_t item = nbf_arr_get(items, j);
                nbf_obj_get_int(item, "id");
                nbf_obj_get_str(item, "name");
            }
            nbf_close(r);
        }
        double nbf_time = now_ms() - t0;

        printf("\n  JSON parse  %d items × %d: %.1f ms (%.1f µs/op)\n",
               200, iters, json_time, json_time * 1000.0 / iters);
        printf("  NBF  open+%d items × %d: %.1f ms (%.1f µs/op)\n",
               200, iters, nbf_time, nbf_time * 1000.0 / iters);
        printf("  NBF is %.1fx faster\n", json_time / nbf_time);
    }

    printf("\n=== Results: %d failures ===\n", failures);
    return failures ? 1 : 0;
}
