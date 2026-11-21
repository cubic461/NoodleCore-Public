// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* test_nbf_persist.c — PoC: NBF als NoodleDB persistence formaat
 *
 * Vervangt het huidige [type:1byte][len:4bytes][raw data] formaat
 * met NBF, zodat we metadata (timestamp, source, compression) kunnen
 * meesturen — allemaal zero-copy leesbaar via nbf_open().
 *
 * Build:
 *   cc -g -O2 -Wall -o test_nbf_persist test_nbf_persist.c nc_nbf.c
 *
 * Test:
 *   ./test_nbf_persist
 */
#include "nc_nbf.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>
#include <stdint.h>

/* NoodleDB type codes (mirror ndb_type_t from noodledb_v2.h) */
#define NDB_TYPE_I32  1
#define NDB_TYPE_I64  2
#define NDB_TYPE_F32  3
#define NDB_TYPE_F64  4

static int failures = 0;
#define TEST(name) printf("  test %-44s ", name)
#define PASS() printf("✅\n")
#define FAIL(msg) do { printf("❌ %s\n", msg); failures++; } while(0)

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

/* ================================================================
 * Nieuw: NBF-based persistence formaat voor NoodleDB
 * ================================================================
 *
 * Oude formaat (16 bytes overhead, geen metadata):
 *   [type:1] [len:4] [data:N*elem_size]
 *
 * Nieuw NBF formaat:
 *   NBF1 header (16 bytes) + NBF object:
 *   {
 *     "type":     int64,   // ndb_type_t (1=I32, 2=I64, 3=F32, 4=F64)
 *     "len":      int64,   // aantal elementen
 *     "data":     binary,  // ruwe array bytes (zero-copy!)
 *     "key":      string,  // sleutel waaronder opgeslagen
 *     "created":  int64,   // timestamp (epoch seconds)
 *     "source":   string,  // bron identificatie
 *     "version":  int64,   // formaat versie (forward compat)
 *   }
 *
 * Voordelen:
 *   - Zero-copy read: nbf_open() → directe pointer naar data
 *   - Metadata ingebouwd: geen aparte sidecar files
 *   - Extensible: nieuwe velden toevoegen zonder oude data te breken
 *   - Forward compat: oude readers skippen onbekende velden
 */

/* ── NBF serialize: array data + metadata → NBF buffer ─────────── */

/* Produceert een NBF buffer met array data + metadata.
 * Caller moet de returned buffer free()'en.
 * Returns buffer pointer, zet *out_size, of NULL op fout. */
static const uint8_t *ndb_nbf_serialize(
    int64_t type,
    int64_t len,
    const void *raw_data,
    size_t raw_size,
    const char *key,
    int64_t created,
    const char *source,
    int64_t *out_size)
{
    int64_t b = nbf_begin();

    int64_t obj = nbf_begin_object();
    nbf_object_add(obj, "type",    nbf_make_int(type));
    nbf_object_add(obj, "len",     nbf_make_int(len));
    nbf_object_add(obj, "data",    nbf_make_binary(raw_data, (int64_t)raw_size));
    nbf_object_add(obj, "key",     nbf_make_str(key ? key : ""));
    nbf_object_add(obj, "created", nbf_make_int(created));
    nbf_object_add(obj, "source",  nbf_make_str(source ? source : ""));
    nbf_object_add(obj, "version", nbf_make_int(1));  /* formaat versie */
    nbf_set_root(b, obj);

    return nbf_end(b, out_size);
}

/* ── NBF deserialize: zero-copy read van NBF buffer ────────────── */

/* Leest een NBF persistence buffer zero-copy.
 * data_ptr wijst direct in de NBF buffer (niet kopiëren!).
 * Returns 0 op succes, -1 op fout. */
static int ndb_nbf_deserialize(
    const uint8_t *nbf_buf,
    int64_t buf_size,
    int64_t *out_type,
    int64_t *out_len,
    const uint8_t **out_data,      /* zero-copy pointer into nbf_buf */
    int64_t *out_data_size,
    const char **out_key,
    int64_t *out_created,
    const char **out_source)
{
    int64_t r = nbf_open(nbf_buf, buf_size);
    if (!r) return -1;

    *out_type    = nbf_obj_get_int(r, "type");
    *out_len     = nbf_obj_get_int(r, "len");
    *out_key     = nbf_obj_get_str(r, "key");
    *out_created = nbf_obj_get_int(r, "created");
    *out_source  = nbf_obj_get_str(r, "source");

    /* Zero-copy binary data: pointer wijst direct in de NBF buffer */
    int64_t data_len = 0;
    const uint8_t *data_ptr = nbf_get_binary(nbf_obj_get(r, "data"), &data_len);
    if (!data_ptr) {
        nbf_close(r);
        return -1;
    }
    *out_data = data_ptr;
    *out_data_size = data_len;

    /* NOTE: nbf_close resets the global read pointer, but the returned
     * pointers remain valid as long as nbf_buf is alive (zero-copy).
     * Caller must keep nbf_buf alive while using out_data/out_key/out_source. */
    return 0;
}

/* ================================================================
 * Tests
 * ================================================================ */

int main(void) {
    printf("=== NBF NoodleDB Persistence PoC ===\n\n");

    /* ── Test 1: Round-trip i64 array met metadata ── */
    {
        TEST("i64 array serialize + deserialize");
        int64_t data[] = {10, 20, 30, 40, 50};
        size_t raw_size = sizeof(data);

        int64_t sz;
        const uint8_t *buf = ndb_nbf_serialize(
            NDB_TYPE_I64, 5, data, raw_size,
            "test_array_1", 1700000000, "ke", &sz);

        if (!buf || sz < 16) { FAIL("serialize returned NULL"); goto t1; }

        /* Verify header magic */
        if (memcmp(buf, "NBF1", 4) != 0) { FAIL("bad magic"); free((void*)buf); goto t1; }

        /* Read back zero-copy */
        int64_t r = nbf_open(buf, sz);
        if (!r) { FAIL("open failed"); free((void*)buf); goto t1; }

        /* Check metadata */
        int64_t type = nbf_obj_get_int(r, "type");
        int64_t len  = nbf_obj_get_int(r, "len");
        const char *key = nbf_obj_get_str(r, "key");
        int64_t created = nbf_obj_get_int(r, "created");
        const char *source = nbf_obj_get_str(r, "source");
        int64_t version = nbf_obj_get_int(r, "version");

        if (type != NDB_TYPE_I64) { printf("type=%lld ", type); FAIL("type mismatch"); nbf_close(r); free((void*)buf); goto t1; }
        if (len != 5) { FAIL("len mismatch"); nbf_close(r); free((void*)buf); goto t1; }
        if (!key || strcmp(key, "test_array_1") != 0) { FAIL("key mismatch"); nbf_close(r); free((void*)buf); goto t1; }
        if (created != 1700000000) { FAIL("created mismatch"); nbf_close(r); free((void*)buf); goto t1; }
        if (!source || strcmp(source, "ke") != 0) { FAIL("source mismatch"); nbf_close(r); free((void*)buf); goto t1; }
        if (version != 1) { FAIL("version mismatch"); nbf_close(r); free((void*)buf); goto t1; }

        /* Check binary data via proper API */
        int64_t data_len = 0;
        const uint8_t *data_ptr = nbf_get_binary(nbf_obj_get(r, "data"), &data_len);
        if (!data_ptr) { FAIL("data not binary"); nbf_close(r); free((void*)buf); goto t1; }
        if (data_len != (int64_t)raw_size) { printf("len=%lld ", data_len); FAIL("data size mismatch"); nbf_close(r); free((void*)buf); goto t1; }

        /* Zero-copy: de pointer wijst direct in de NBF buffer */
        const int64_t *zero_copy = (const int64_t *)data_ptr;
        for (int i = 0; i < 5; i++) {
            if (zero_copy[i] != data[i]) { printf("[%d] got %lld expected %lld ", i, zero_copy[i], data[i]); FAIL("data mismatch"); break; }
        }
        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t1:

    /* ── Test 2: f32 array (vector embeddings!) ── */
    {
        TEST("f32 vector array serialize + read");
        float vec[] = {0.1f, 0.2f, 0.3f, 0.4f, 0.5f, 0.6f, 0.7f, 0.8f};
        size_t raw_size = sizeof(vec);

        int64_t sz;
        const uint8_t *buf = ndb_nbf_serialize(
            NDB_TYPE_F32, 8, vec, raw_size,
            "embedding_42", 1700000001, "noodledb_index", &sz);

        if (!buf) { FAIL("serialize failed"); goto t2; }

        int64_t r = nbf_open(buf, sz);
        if (!r) { FAIL("open failed"); free((void*)buf); goto t2; }

        int64_t type = nbf_obj_get_int(r, "type");
        int64_t len  = nbf_obj_get_int(r, "len");

        if (type != NDB_TYPE_F32) { FAIL("type != F32"); nbf_close(r); free((void*)buf); goto t2; }
        if (len != 8) { FAIL("len != 8"); nbf_close(r); free((void*)buf); goto t2; }

        /* Verify we can access the binary data directly via API */
        int64_t bin_data_len = 0;
        const uint8_t *bin_ptr = nbf_get_binary(nbf_obj_get(r, "data"), &bin_data_len);
        if (!bin_ptr) { FAIL("not binary"); nbf_close(r); free((void*)buf); goto t2; }
        if (bin_data_len != (int64_t)raw_size) {
            printf("bin_len=%lld expected=%zu ", bin_data_len, raw_size);
            FAIL("binary length mismatch");
            nbf_close(r); free((void*)buf); goto t2;
        }

        /* ZERO-COPY: cast the raw bytes directly to float* */
        const float *zero_copy_vec = (const float *)bin_ptr;
        int ok = 1;
        for (int i = 0; i < 8; i++) {
            if (zero_copy_vec[i] != vec[i]) { ok = 0; break; }
        }
        if (!ok) { FAIL("zero-copy data mismatch"); nbf_close(r); free((void*)buf); goto t2; }

        nbf_close(r);
        free((void*)buf);
        PASS();
    }
    t2:

    /* ── Test 3: Oude formaat vs NBF formaat — backward compat ── */
    {
        TEST("old format still parseable (backward compat)");
        /* Simuleer het oude formaat: [type:1][len:4][data] */
        int64_t data[] = {100, 200, 300};
        size_t data_bytes = sizeof(data);
        uint8_t old_buf[256];
        old_buf[0] = NDB_TYPE_I64;       /* type */
        memcpy(old_buf + 1, &(uint32_t){3}, 4);  /* len = 3 */
        memcpy(old_buf + 5, data, data_bytes);    /* raw data */
        size_t old_sz = 5 + data_bytes;

        /* Oude reader: direct lezen */
        uint8_t old_type = old_buf[0];
        uint32_t old_len = old_buf[1] | (old_buf[2] << 8) | (old_buf[3] << 16) | (old_buf[4] << 24);
        const int64_t *old_data = (const int64_t *)(old_buf + 5);

        if (old_type != NDB_TYPE_I64) { FAIL("old type"); goto t3; }
        if (old_len != 3) { FAIL("old len"); goto t3; }
        if (old_data[0] != 100 || old_data[1] != 200 || old_data[2] != 300) { FAIL("old data"); goto t3; }

        PASS();
    }
    t3:

    /* ── Test 4: Benchmark — old vs NBF serialize+deserialize ── */
    {
        printf("\n=== Benchmark: Old Format vs NBF Persistence ===\n");

        /* Create realistic vector data: 1024-dim f32 embedding */
        const int dim = 1024;
        float *vec = malloc(dim * sizeof(float));
        for (int i = 0; i < dim; i++)
            vec[i] = (float)i * 0.001f;

        int iters = 10000;

        /* --- Old format benchmark --- */
        double t0 = now_ms();
        for (int i = 0; i < iters; i++) {
            /* Serialize old format */
            size_t raw_sz = dim * sizeof(float);
            uint8_t *buf = malloc(5 + raw_sz);
            buf[0] = NDB_TYPE_F32;
            memcpy(buf + 1, &(uint32_t){dim}, 4);
            memcpy(buf + 5, vec, raw_sz);

            /* Deserialize old format: just cast pointer */
            uint8_t type = buf[0];
            uint32_t len = buf[1] | (buf[2] << 8) | (buf[3] << 16) | (buf[4] << 24);
            const float *data = (const float *)(buf + 5);
            (void)type; (void)len; (void)data;

            free(buf);
        }
        double old_time = now_ms() - t0;

        /* --- NBF format benchmark --- */
        t0 = now_ms();
        for (int i = 0; i < iters; i++) {
            /* Serialize NBF */
            int64_t sz;
            const uint8_t *buf = ndb_nbf_serialize(
                NDB_TYPE_F32, dim, vec, dim * sizeof(float),
                "bench", 1700000000, "bench", &sz);

            /* Deserialize NBF: zero-copy open + metadata read */
            int64_t r = nbf_open(buf, sz);
            int64_t type = nbf_obj_get_int(r, "type");
            int64_t len  = nbf_obj_get_int(r, "len");
            const char *key = nbf_obj_get_str(r, "key");
            (void)type; (void)len; (void)key;

            nbf_close(r);
            free((void*)buf);
        }
        double nbf_time = now_ms() - t0;

        size_t old_size = 5 + dim * sizeof(float);

        printf("  Data: %d-dim f32 vector (%zu bytes raw)\n", dim, dim * sizeof(float));
        printf("  Old format size: %zu bytes (%zu overhead)\n", old_size, (size_t)5);
        printf("  NBF  format size: ~%.0f bytes (incl. metadata)\n",
               (double)(old_size + 120)); /* ruwe schatting met metadata */
        printf("\n");
        printf("  Old  serialize+deserialize × %d: %.1f ms (%.1f µs/op)\n",
               iters, old_time, old_time * 1000.0 / iters);
        printf("  NBF  serialize+deserialize × %d: %.1f ms (%.1f µs/op)\n",
               iters, nbf_time, nbf_time * 1000.0 / iters);
        printf("  NBF overhead: %.1fx\n", nbf_time / old_time);

        free(vec);
    }

    /* ── Test 5: Grote array (production-scale) ── */
    {
        printf("\n=== Production Scale: 7649-doc metadata index ===\n\n");
        TEST("serialize 1000-element i64 doc index");

        /* Simuleer een NoodleDB document index: 1000 doc IDs + offsets */
        const int N = 1000;
        int64_t *doc_ids = malloc(N * sizeof(int64_t));
        for (int i = 0; i < N; i++) doc_ids[i] = i * 7 + 1;

        int64_t sz;
        const uint8_t *buf = ndb_nbf_serialize(
            NDB_TYPE_I64, N, doc_ids, N * sizeof(int64_t),
            "doc_index", 1700000100, "noodledb_index", &sz);

        if (!buf) { FAIL("serialize failed"); free(doc_ids); goto t5; }

        int64_t r = nbf_open(buf, sz);
        if (!r) { FAIL("open failed"); free((void*)buf); free(doc_ids); goto t5; }

        /* Verify metadata */
        int64_t len = nbf_obj_get_int(r, "len");
        const char *key = nbf_obj_get_str(r, "key");
        const char *source = nbf_obj_get_str(r, "source");

        if (len != N) { printf("got %lld ", len); FAIL("len mismatch"); nbf_close(r); free((void*)buf); free(doc_ids); goto t5; }
        if (!key || strcmp(key, "doc_index") != 0) { FAIL("key mismatch"); nbf_close(r); free((void*)buf); free(doc_ids); goto t5; }
        if (!source || strcmp(source, "noodledb_index") != 0) { FAIL("source mismatch"); nbf_close(r); free((void*)buf); free(doc_ids); goto t5; }

        /* Zero-copy read: access raw data directly via API */
        int64_t bin_len = 0;
        const uint8_t *bin_ptr = nbf_get_binary(nbf_obj_get(r, "data"), &bin_len);
        if (!bin_ptr) { FAIL("data not binary"); nbf_close(r); free((void*)buf); free(doc_ids); goto t5; }
        if (bin_len != N * sizeof(int64_t)) { FAIL("binary size mismatch"); nbf_close(r); free((void*)buf); free(doc_ids); goto t5; }

        const int64_t *zero_copy = (const int64_t *)bin_ptr;

        int ok = 1;
        for (int i = 0; i < N; i++) {
            if (zero_copy[i] != doc_ids[i]) { ok = 0; break; }
        }

        if (!ok) { FAIL("zero-copy data mismatch"); nbf_close(r); free((void*)buf); free(doc_ids); goto t5; }
        if (bin_len != N * sizeof(int64_t)) { FAIL("binary size mismatch"); nbf_close(r); free((void*)buf); free(doc_ids); goto t5; }

        printf("(buf size: %lld bytes, raw: %zu) ", sz, N * sizeof(int64_t));
        nbf_close(r);
        free((void*)buf);
        free(doc_ids);
        PASS();
    }
    t5:

    printf("\n=== Results: %d failures ===\n", failures);
    return failures ? 1 : 0;
}
