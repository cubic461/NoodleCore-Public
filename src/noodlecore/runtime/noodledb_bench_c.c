// noodledb_bench_c.c — C helpers for NC benchmark
// Timing (clock_gettime) and SQL string builders.
#include <stdint.h>
#include <time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Returns current time in nanoseconds
int64_t ndb_bench_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

// Print benchmark result: tag = ms
void ndb_bench_print(const char* tag, int64_t ms) {
    printf("  %-30s %6lld ms\n", tag, (long long)ms);
    fflush(stdout);
}

void ndb_bench_print_int(const char* tag, int64_t val) {
    printf("  %-30s %lld\n", tag, (long long)val);
    fflush(stdout);
}

// strlen for NC
int64_t ndb_bench_strlen(const char* s) {
    return (int64_t)strlen(s);
}

// Build "INSERT INTO t1 VALUES (id, val)" — caller must not free (static buffer)
char* ndb_bench_build_insert_sql(int64_t id, int64_t val) {
    static char buf[128];
    snprintf(buf, sizeof(buf), "INSERT INTO t1 VALUES (%lld, %lld)",
             (long long)id, (long long)val);
    return buf;
}

// Build "SELECT id, v FROM t2 WHERE id = N" — static buffer
char* ndb_bench_build_select_pk(int64_t id) {
    static char buf[128];
    snprintf(buf, sizeof(buf), "SELECT id, v FROM t2 WHERE id = %lld",
             (long long)id);
    return buf;
}
