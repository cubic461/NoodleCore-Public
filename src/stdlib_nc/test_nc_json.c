// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* test_nc_json.c — Test nc_json parser and serializer */
#include "nc_json.h"
#include <stdio.h>
#include <string.h>
#include <assert.h>
#include <time.h>

#define TEST(name) printf("  test %-40s ", name)
#define PASS() printf("✅\n")
#define FAIL(msg) do { printf("❌ %s\n", msg); failures++; } while(0)

static int failures = 0;

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

int main(void) {
    printf("=== nc_json Parser Tests ===\n\n");

    /* ── Test 1: Simple object ── */
    {
        TEST("simple object parse");
        const char *json = "{\"name\":\"NoodleDB\",\"version\":42,\"active\":true}";
        int64_t h = nc_json_parse(json);
        if (h == 0) { FAIL("parse returned 0"); goto t2; }

        const char *name = nc_json_get_str(h, "name");
        if (!name || strcmp(name, "NoodleDB") != 0) { FAIL("name mismatch"); nc_json_free(h); goto t2; }

        int64_t ver = nc_json_get_int(h, "version");
        if (ver != 42) { FAIL("version mismatch"); nc_json_free(h); goto t2; }

        int64_t act = nc_json_get_bool(h, "active");
        if (act != 1) { FAIL("active mismatch"); nc_json_free(h); goto t2; }

        nc_json_free(h);
        PASS();
    }
    t2:

    /* ── Test 2: Nested object + array ── */
    {
        TEST("nested object + array");
        const char *json = "{\"config\":{\"ports\":[8080,8905,8090]},\"count\":3}";
        int64_t h = nc_json_parse(json);
        if (h == 0) { FAIL("parse returned 0"); goto t3; }

        /* Use dot notation for nested keys */
        int64_t arr_len = nc_json_arr_len(h, "config.ports");
        if (arr_len != 3) { printf("got %lld ", arr_len); FAIL("array len != 3"); nc_json_free(h); goto t3; }

        nc_json_free(h);
        PASS();
    }
    t3:

    /* ── Test 3: Unicode escapes ── */
    {
        TEST("unicode escape \\u00e9");
        const char *json = "{\"key\":\"caf\\u00e9\"}";
        int64_t h = nc_json_parse(json);
        if (h == 0) { FAIL("parse returned 0"); goto t4; }

        const char *val = nc_json_get_str(h, "key");
        if (!val || strcmp(val, "café") != 0) {
            printf("got: '%s' ", val ? val : "NULL");
            FAIL("");
            nc_json_free(h);
            goto t4;
        }

        nc_json_free(h);
        PASS();
    }
    t4:

    /* ── Test 4: Negative numbers + floats ── */
    {
        TEST("negative + float parse");
        const char *json = "{\"temp\":-42,\"pi\":3.14}";
        int64_t h = nc_json_parse(json);
        if (h == 0) { FAIL("parse returned 0"); goto t5; }

        int64_t temp = nc_json_get_int(h, "temp");
        if (temp != -42) { FAIL("temp != -42"); nc_json_free(h); goto t5; }

        /* Floats come through get_int as truncated */
        int64_t pi = nc_json_get_int(h, "pi");
        if (pi != 3) { FAIL("pi != 3"); nc_json_free(h); goto t5; }

        nc_json_free(h);
        PASS();
    }
    t5:

    /* ── Test 5: Empty object + array ── */
    {
        TEST("empty object + array");
        const char *json = "{\"obj\":{},\"arr\":[]}";
        int64_t h = nc_json_parse(json);
        if (h == 0) { FAIL("parse returned 0"); goto t6; }

        int64_t arr_len = nc_json_arr_len(h, "arr");
        if (arr_len != 0) { FAIL("arr len != 0"); nc_json_free(h); goto t6; }

        nc_json_free(h);
        PASS();
    }
    t6:

    /* ── Test 6: Serializer ── */
    {
        TEST("serializer round-trip");
        int64_t b = nc_json_begin();
        if (b == 0) { FAIL("begin returned 0"); goto t7; }

        nc_json_add_str(b, "name", "test");
        nc_json_add_int(b, "version", 100);
        nc_json_add_bool(b, "active", 1);

        const char *result = nc_json_end(b);
        if (!result) { FAIL("end returned NULL"); goto t7; }

        /* Verify by re-parsing */
        int64_t h = nc_json_parse(result);
        if (h == 0) { FAIL("re-parse failed"); goto t7; }

        const char *name = nc_json_get_str(h, "name");
        if (!name || strcmp(name, "test") != 0) { FAIL("name mismatch on round-trip"); nc_json_free(h); goto t7; }

        int64_t ver = nc_json_get_int(h, "version");
        if (ver != 100) { FAIL("version mismatch on round-trip"); nc_json_free(h); goto t7; }

        nc_json_free(h);
        PASS();
    }
    t7:

    /* ── Test 7: Malformed JSON ── */
    {
        TEST("malformed JSON rejected");
        int64_t h = nc_json_parse("{not valid json}");
        if (h != 0) { FAIL("should reject"); nc_json_free(h); goto t8; }
        PASS();
    }
    t8:

    /* ── Test 8: Null and missing keys ── */
    {
        TEST("null + missing keys");
        const char *json = "{\"a\":null,\"b\":\"hello\"}";
        int64_t h = nc_json_parse(json);
        if (h == 0) { FAIL("parse returned 0"); goto t9; }

        const char *missing = nc_json_get_str(h, "nonexistent");
        if (missing != NULL) { FAIL("missing key should return NULL"); nc_json_free(h); goto t9; }

        nc_json_free(h);
        PASS();
    }
    t9:

    /* ── Test 9: Large real-world JSON (NoodleDB metadata) ── */
    {
        TEST("large nested metadata JSON");
        const char *json =
            "{"
            "\"index_dir\":\"/home/user/Noodle/noodledb_index/\","
            "\"doc_count\":7649,"
            "\"embedding_dim\":768,"
            "\"sources\":[\"noodle\",\"delta\",\"workstation\"],"
            "\"config\":{"
                "\"chunk_size\":512,"
                "\"overlap\":64,"
                "\"min_score\":0.15,"
                "\"max_results\":10"
            "},"
            "\"stats\":{"
                "\"total_chunks\":18432,"
                "\"avg_doc_length\":1247,"
                "\"index_size_mb\":89.3,"
                "\"build_time_s\":120.5"
            "}"
            "}";

        int64_t h = nc_json_parse(json);
        if (h == 0) { FAIL("parse returned 0"); goto t10; }

        int64_t dc = nc_json_get_int(h, "doc_count");
        if (dc != 7649) { FAIL("doc_count mismatch"); nc_json_free(h); goto t10; }

        int64_t arr_len = nc_json_arr_len(h, "sources");
        if (arr_len != 3) { FAIL("sources len != 3"); nc_json_free(h); goto t10; }

        nc_json_free(h);
        PASS();
    }
    t10:

    /* ── Benchmark: Parse speed ── */
    {
        printf("\n=== Benchmark ===\n");

        /* Build a large JSON string */
        char big[8192];
        int off = 0;
        off += sprintf(big+off, "{\"items\":[");
        for (int i = 0; i < 200; i++) {
            if (i > 0) off += sprintf(big+off, ",");
            off += sprintf(big+off, "{\"id\":%d,\"name\":\"item_%d\",\"score\":%d.%d}",
                           i, i, i/10, i%10);
        }
        off += sprintf(big+off, "],\"count\":200}");

        double t0 = now_ms();
        int iters = 10000;
        for (int i = 0; i < iters; i++) {
            int64_t h = nc_json_parse(big);
            nc_json_free(h);
        }
        double elapsed = now_ms() - t0;
        double per_call_us = elapsed * 1000.0 / iters;

        printf("  Parse %d-item JSON × %d iters: %.1f ms (%.1f µs/parse)\n",
               200, iters, elapsed, per_call_us);
    }

    printf("\n=== Results: %d failures ===\n", failures);
    return failures ? 1 : 0;
}
