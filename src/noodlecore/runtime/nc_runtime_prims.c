/* internal-ref: publieke runtime-primitieven voor het single-TU pad.
 *
 * De NC-stdlib (gc.nc, memory.nc, noodledb.nc, ...) declareert een klein
 * aantal `extern fn` runtime-primitieven die intern door de multi-TU
 * runtime-library (noodle_runtime.c / libnoodle_rt) worden geleverd.
 * Het publieke single-TU pad linkt nc_runtime_min.c, dat deze zes niet
 * bevat — dit bestand levert ze in dezelfde stijl (int64 machine words,
 * malloc-gebaseerd, geen andere runtime-afhankelijkheden).
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(__APPLE__)
#include <mach/mach_time.h>
#endif

/* Monotone klok in nanoseconden (gc.nc, async_runtime.nc, jit_compiler.nc). */
int64_t time_now_ns(void) {
#if defined(__APPLE__)
    static mach_timebase_info_data_t _tb;
    static int _tb_init = 0;
    if (!_tb_init) {
        mach_timebase_info(&_tb);
        _tb_init = 1;
    }
    return (int64_t)((double)mach_absolute_time()
                     * ((double)_tb.numer / (double)_tb.denom));
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ((int64_t)ts.tv_sec * 1000000000LL) + (int64_t)ts.tv_nsec;
#endif
}

/* Unix epoch in seconden (noodledb.nc). */
int64_t __time_now_unix(void) {
    return (int64_t)time(NULL);
}

/* GC-array allocatie (gc.nc): gewoon heap-geheugen met length-tracking in
 * de runtime; single-TU publiek pad gebruikt plain calloc — de GC-module
 * beheert zijn eigen object-registers. */
int64_t gc_alloc_array(int64_t size) {
    if (size <= 0) {
        size = 1;
    }
    void *p = calloc((size_t)size, 1);
    return (int64_t)(intptr_t)p;
}

/* Syscall-allocator (memory.nc): directe pagina-achtige allocatie. */
int64_t syscall_alloc(int64_t size) {
    if (size <= 0) {
        size = 1;
    }
    void *p = malloc((size_t)size);
    if (p) {
        memset(p, 0, (size_t)size);
    }
    return (int64_t)(intptr_t)p;
}

/* Aantal gealloceerde bytes bijhouden (memory.nc statistiek). Volledig
 * publiek pad draait zonder tracking: het process-accounting-veld staat
 * op 0 tot de interne runtime-library beschikbaar is. */
int64_t alloc_bytes(void) {
    return 0;
}

/* Compare-and-swap op een int64-slot onder een UNIEKE naam (gc.nc lock-cel,
 * NOO-3455). De naam `atomic_compare_exchange` wordt geleverd door de
 * NC-functie uit concurrent.nc (AtomicInteger-methode) en kan dus niet als
 * extern-slot-CAS worden gebruikt. ptr = adres van een int64-slot. */
int64_t nc_atomic_compare_exchange(int64_t ptr, int64_t expected, int64_t new_val) {
    int64_t *slot = (int64_t *)(intptr_t)ptr;
    if (!slot) {
        return expected;
    }
    return __sync_val_compare_and_swap(slot, expected, new_val);
}

/* Compare-and-swap op een int64-slot (gc.nc lock-bits, jit_compiler.nc). */
int64_t atomic_compare_exchange(int64_t ptr, int64_t expected, int64_t new_val) {
    int64_t *slot = (int64_t *)(intptr_t)ptr;
    if (!slot) {
        return expected;
    }
    int64_t old = __sync_val_compare_and_swap(slot, expected, new_val);
    return old;
}

/* ============================================================
 * internal-ref: NoodleDB v2 bridge shim (publiek single-TU pad).
 *
 * Intern levert noodledb_bridge.c deze functies bovenop de v2 C-runtime
 * (noodle_rt_*). Die runtime hoort bij de private v2-track en zit niet
 * in de publieke repo. Zelfde patroon als ndb_security_linux.c intern:
 * een portable shim die linkt en veilig gedraagt; het publieke
 * SQL-pad draait volledig NC-native (auto-linked stdlib). De
 * transient-buffer calls uit noodledb_v2store.nc zijn pure
 * pointer-operaties en werken echt; de v2-store calls (get/init/
 * persist) returnen 0/-1: het v2 C-backend is in deze build niet
 * beschikbaar.
 * ============================================================ */

int64_t ndb_db_init(void) { return 0; }
int64_t ndb_db_init_dir(int64_t path_ptr) { (void)path_ptr; return 0; }
int64_t ndb_db_get(int64_t handle, int64_t key) { (void)handle; (void)key; return 0; }
int64_t ndb_db_persist(void) { return 0; }

int64_t ndb_db_transient_alloc(int64_t n) {
    if (n <= 0) n = 1;
    void *p = malloc((size_t)n * 8);
    if (p) memset(p, 0, (size_t)n * 8);
    return (int64_t)(intptr_t)p;
}

int64_t ndb_db_transient_set(int64_t buf_ptr, int64_t index, int64_t value) {
    ((int64_t *)(intptr_t)buf_ptr)[index] = value;
    return buf_ptr;
}

int64_t ndb_db_transient_get(int64_t buf_ptr, int64_t index) {
    return ((int64_t *)(intptr_t)buf_ptr)[index];
}

/* Freeze: FNV-1a hash als content-handle (CoW/dedup-semantiek licht). */
int64_t ndb_db_transient_freeze(int64_t buf_ptr, int64_t n) {
    const int64_t *p = (const int64_t *)(intptr_t)buf_ptr;
    uint64_t h = 1469598103934665603ULL;
    for (int64_t i = 0; i < n; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return (int64_t)h;
}

int64_t ndb_db_transient_freeze_fast(int64_t buf_ptr, int64_t n) {
    return ndb_db_transient_freeze(buf_ptr, n);
}

void ndb_db_transient_free(int64_t buf_ptr) {
    free((void *)(intptr_t)buf_ptr);
}
