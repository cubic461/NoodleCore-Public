/*
 * noodledb_bridge.c — NC-to-NoodleDB flat int64_t bridge
 *
 * Wraps NoodleDB v2's typed API into NC-compatible flat int64_t signatures.
 * NC code calls ndb_db_* functions, which are registered as builtins in nc_to_c.py.
 *
 * Build: clang -O2 -c noodledb_bridge.c -o noodledb_bridge.o
 * Link: with noodledb_v2*.o and noodledb_runtime.o
 */

#include "noodledb_runtime.h"
#include "noodledb_v2_phase6.h"
#include <string.h>
#include <stdlib.h>

/* ============================================================
 * Initialization
 * ============================================================ */

int64_t ndb_db_init(void) {
    ndb_rt_init();
    return 0;
}

int64_t ndb_db_init_dir(int64_t path_ptr) {
    /* F2: init met custom data directory voor persistence + recovery */
    const char *path = (const char*)(uintptr_t)path_ptr;
    ndb_rt_init_dir(path);
    return 0;
}

int64_t ndb_db_shutdown(void) {
    ndb_rt_shutdown();
    return 0;
}

/* ============================================================
 * Array Operations (Phase 1: CAS + CoW + ARC)
 * ============================================================ */

int64_t ndb_db_alloc(int64_t n) {
    return (int64_t)ndb_rt_alloc_i64((uint32_t)n);
}

int64_t ndb_db_get(int64_t handle, int64_t index) {
    return ndb_rt_get_i64((ndb_handle_t)handle, (uint32_t)index);
}

int64_t ndb_db_set(int64_t handle, int64_t index, int64_t value) {
    return (int64_t)ndb_rt_set_i64((ndb_handle_t)handle, (uint32_t)index, value);
}

int64_t ndb_db_len(int64_t handle) {
    return (int64_t)ndb_rt_len((ndb_handle_t)handle);
}

int64_t ndb_db_clone(int64_t handle) {
    return (int64_t)ndb_rt_clone((ndb_handle_t)handle);
}

/* ============================================================
 * Transient Arrays (Phase 1f: zero-overhead mutation)
 *
 * NC usage pattern:
 *   buf = ndb_db_transient_alloc(n)    -- raw int64_t* (fast as malloc)
 *   for i in range(n):
 *       set(buf, i, i * 2)             -- direct pointer write, zero overhead
 *   h = ndb_db_transient_freeze(buf, n) -- hash once, get CAS handle (CoW+dedup)
 *
 * Or: use buf for pure compute, then ndb_db_transient_free(buf) without freeze.
 * ============================================================ */

int64_t ndb_db_transient_alloc(int64_t n) {
    return ndb_rt_transient_alloc(n);
}

int64_t ndb_db_transient_freeze(int64_t buf_ptr, int64_t n) {
    return ndb_rt_transient_freeze(buf_ptr, n);
}

int64_t ndb_db_transient_freeze_fast(int64_t buf_ptr, int64_t n) {
    /* Fast freeze via runtime wrapper */
    return ndb_rt_transient_freeze_fast(buf_ptr, n);
}

void ndb_db_transient_free(int64_t buf_ptr) {
    ndb_rt_transient_free(buf_ptr);
}

int64_t ndb_db_dedup_start(void) {
    ndb_dedup_start();
    return 0;
}

int64_t ndb_db_dedup_run(void) {
    return ndb_dedup_run();
}

int64_t ndb_db_dedup_status(void) {
    return ndb_dedup_status();
}

/* ============================================================
 * Parallel Sort (Phase 1g)
 * ============================================================ */

int64_t ndb_db_sort_parallel(int64_t buf_ptr, int64_t n) {
    /* Sort a transient buffer in-place (ascending). */
    ndb_sort_parallel((int64_t*)(intptr_t)buf_ptr, n, 1);
    return buf_ptr;
}

int64_t ndb_db_sort_parallel_desc(int64_t buf_ptr, int64_t n) {
    ndb_sort_parallel((int64_t*)(intptr_t)buf_ptr, n, 0);
    return buf_ptr;
}

int64_t ndb_db_sort_async(int64_t buf_ptr, int64_t n) {
    ndb_sort_async((int64_t*)(intptr_t)buf_ptr, n, 1);
    return 0;
}

int64_t ndb_db_sort_status(void) {
    return ndb_sort_status();
}

int64_t ndb_db_sort_quick(int64_t buf_ptr, int64_t n) {
    ndb_sort_quicksort((int64_t*)(intptr_t)buf_ptr, n, 1);
    return buf_ptr;
}

int64_t ndb_db_sort_radix(int64_t buf_ptr, int64_t n) {
    ndb_sort_radix_parallel((int64_t*)(intptr_t)buf_ptr, n, 1);
    return buf_ptr;
}

int64_t ndb_db_sort_hybrid(int64_t buf_ptr, int64_t n) {
    ndb_sort_hybrid((int64_t*)(intptr_t)buf_ptr, n, 1);
    return buf_ptr;
}

/* ============================================================
 * Persistence (Phase 3: LSM Cold Store) — F2 stubs
 * ============================================================ */

int64_t ndb_db_persist(int64_t handle, int64_t key_str) {
    /* key_str is an NC string handle (char*). */
    const char *key = (const char *)key_str;
    if (!key) return -1;
    return (int64_t)ndb_rt_persist((ndb_handle_t)handle, key);
}

int64_t ndb_db_load(int64_t key_str) {
    const char *key = (const char *)key_str;
    if (!key) return 0;
    return (int64_t)ndb_rt_load(key);
}

/* ============================================================
 * String Interning (Phase 6)
 * ============================================================ */

int64_t ndb_db_str_intern(int64_t str_ptr) {
    const char *s = (const char *)str_ptr;
    if (!s) return 0;
    return (int64_t)ndb_str_intern_cstr(s);
}

int64_t ndb_db_str_eq(int64_t a, int64_t b) {
    return (int64_t)ndb_str_eq((ndb_str_t)a, (ndb_str_t)b);
}

int64_t ndb_db_str_data(int64_t s) {
    return (int64_t)ndb_str_data((ndb_str_t)s);
}

/* ============================================================
 * HAMT Dict (Phase 6)
 * ============================================================ */

/* Dict operations use stack-allocated ndb_hamt_dict_t structs.
 * We maintain a small pool of dicts accessible by index.
 *
 * Thread-safety: a dedicated mutex protects the pool. Dicts are shared
 * resources (created in one call, accessed in another), so thread-local
 * storage would break the sharing model. */
#define NDB_DICT_POOL_SIZE 256
static ndb_hamt_dict_t _dict_pool[NDB_DICT_POOL_SIZE];
static int _dict_pool_used[NDB_DICT_POOL_SIZE];
static pthread_mutex_t _dict_pool_mutex = PTHREAD_MUTEX_INITIALIZER;

int64_t ndb_db_dict_new(void) {
    pthread_mutex_lock(&_dict_pool_mutex);
    for (int i = 1; i < NDB_DICT_POOL_SIZE; i++) {
        if (!_dict_pool_used[i]) {
            ndb_hamt_init(&_dict_pool[i]);
            _dict_pool_used[i] = 1;
            pthread_mutex_unlock(&_dict_pool_mutex);
            return (int64_t)i;
        }
    }
    pthread_mutex_unlock(&_dict_pool_mutex);
    return 0; /* pool full */
}

int64_t ndb_db_dict_set(int64_t dict_id, int64_t key_str, int64_t value) {
    if (dict_id < 1 || dict_id >= NDB_DICT_POOL_SIZE || !_dict_pool_used[dict_id])
        return -1;
    /* key_str is an interned string handle */
    pthread_mutex_lock(&_dict_pool_mutex);
    _dict_pool[dict_id] = ndb_hamt_set(&_dict_pool[dict_id], (ndb_str_t)key_str, value);
    pthread_mutex_unlock(&_dict_pool_mutex);
    return dict_id;
}

int64_t ndb_db_dict_get(int64_t dict_id, int64_t key_str) {
    if (dict_id < 1 || dict_id >= NDB_DICT_POOL_SIZE || !_dict_pool_used[dict_id])
        return 0;
    int found = 0;
    pthread_mutex_lock(&_dict_pool_mutex);
    int64_t val = ndb_hamt_get(&_dict_pool[dict_id], (ndb_str_t)key_str, &found);
    pthread_mutex_unlock(&_dict_pool_mutex);
    return found ? val : 0;
}

int64_t ndb_db_dict_size(int64_t dict_id) {
    if (dict_id < 1 || dict_id >= NDB_DICT_POOL_SIZE || !_dict_pool_used[dict_id])
        return 0;
    pthread_mutex_lock(&_dict_pool_mutex);
    int64_t sz = (int64_t)ndb_hamt_size(&_dict_pool[dict_id]);
    pthread_mutex_unlock(&_dict_pool_mutex);
    return sz;
}

/* ============================================================
 * Vector Search (Phase 4: HNSW)
 * ============================================================ */

int64_t ndb_db_vec_add(int64_t handle) {
    return (int64_t)ndb_rt_vec_add((ndb_handle_t)handle);
}

/* Returns node ID of i-th nearest neighbor, or -1 if out of bounds.
 * NC code calls this in a loop: for i in range(k) { id = db_vec_result(i); }
 *
 * Thread-safety: results are thread-local so concurrent searches don't
 * clobber each other's results. */
static __thread int32_t _vec_search_ids[256];
static __thread float _vec_search_dists[256];
static __thread int _vec_search_count = 0;

int64_t ndb_db_vec_search(int64_t query_handle, int64_t k) {
    if (k > 256) k = 256;
    _vec_search_count = ndb_rt_vec_search((ndb_handle_t)query_handle, (int)k,
                                           _vec_search_ids, _vec_search_dists);
    return (int64_t)_vec_search_count;
}

int64_t ndb_db_vec_result(int64_t i) {
    if (i < 0 || i >= _vec_search_count) return -1;
    return (int64_t)_vec_search_ids[i];
}

int64_t ndb_db_vec_result_dist(int64_t i) {
    if (i < 0 || i >= _vec_search_count) return 0;
    /* Return distance as fixed-point int64 (multiply by 1M for precision) */
    return (int64_t)(_vec_search_dists[i] * 1000000.0);
}

/* ============================================================
 * Compression (Phase 3)
 * ============================================================ */

int64_t ndb_db_compress(int64_t handle) {
    return (int64_t)ndb_rt_compress((ndb_handle_t)handle);
}

/* ============================================================
 * Statistics
 * ============================================================ */

int64_t ndb_db_stats(void) {
    ndb_rt_print_stats();
    return 0;
}
