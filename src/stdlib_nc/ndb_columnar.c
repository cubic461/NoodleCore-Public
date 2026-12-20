/*
 * ndb_columnar.c -- NDB Columnar Cache for Vectorized Scans (internal-ref)
 *
 * Problem: NDB stores rows as a linked list. Walking it per-row costs ~5ms
 * for 1M rows (cache misses on every .next pointer). A contiguous array
 * scan costs ~0.5ms for the same data — a 10x difference.
 *
 * Solution: Maintain a columnar cache per table. On the first SELECT scan,
 * gather all column values into contiguous arrays. Subsequent scans on the
 * same table (before any INSERT/UPDATE/DELETE) use the cache directly.
 * The cache is invalidated on any mutation.
 *
 * Architecture:
 *   1. ndb_colcache_build(): Walk linked list once, populate columnar cache
 *   2. ndb_colcache_scan(): Scan cached column with auto-vectorizable loop
 *   3. ndb_colcache_invalidate(): Called on INSERT/UPDATE/DELETE
 *
 * The scan loop is written to be auto-vectorizable by the compiler (-O2/-O3).
 * This gives us SIMD speedup WITHOUT platform-specific intrinsics, and works
 * on ARM (NEON) and x86 (AVX) alike.
 *
 * SqlRow struct layout (must match NC codegen):
 *   offset 0:  rowid    (int64)
 *   offset 8:  data     (pointer to int64 array of column values)
 *   offset 16: num_cols (int64)
 *   offset 24: next     (pointer to next SqlRow)
 *   Total: 32 bytes
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* internal-ref: parallel hooks (ndb_parallel.c). Return -1 -> serieel pad. */
int64_t ndb_par_scan(const int64_t* values, const int64_t* row_ptrs,
                     int64_t n_rows, int64_t op, int64_t literal,
                     int64_t* out_ptrs, int64_t max_out);
/* internal-ref fase 2: GPU aggregate hook (ndb_gpu.c). Return -1 -> CPU-pad. */
int64_t ndb_gpu_aggregate_filtered(const int64_t* const* col_data, int64_t n_cols_avail,
                                    const int64_t* col_idxs, const int64_t* op_codes,
                                    const int64_t* is_real, int64_t n_aggs,
                                    const int64_t* fcol, const int64_t* fop,
                                    const int64_t* fval, int64_t n_preds,
                                    int64_t n_rows, int64_t* out, int64_t* first);
int64_t ndb_gpu_aggregate(const int64_t* const* col_data, int64_t n_cols_avail,
                          const int64_t* col_idxs, const int64_t* op_codes,
                          const int64_t* is_real, int64_t n_aggs,
                          int64_t n_rows, int64_t* out, int64_t* first);
void ndb_gpu_invalidate(void);
int64_t ndb_par_scan_multi(const int64_t* const* col_data, int64_t n_cols_avail,
                           const int64_t* cols, const int64_t* ops,
                           const int64_t* vals, int64_t n_preds,
                           const int64_t* row_ptrs, int64_t n_rows,
                           int64_t* out_ptrs, int64_t max_out);
int64_t ndb_par_aggregate(const int64_t* const* col_data, int64_t n_cols_avail,
                          const int64_t* col_idxs, const int64_t* op_codes,
                          const int64_t* is_real, int64_t n_aggs,
                          int64_t n_rows, int64_t* out, int64_t* first);

#define ROW_DATA_OFFSET 8
#define ROW_NEXT_OFFSET 24
#define ROW_NULL_OFFSET 56  /* internal-ref follow-up: SqlRow.null_mask (field 7) */

#define COLCACHE_MAX_TABLES 64
#define COLCACHE_MAX_COLS   32
#define COLCACHE_INVALID_VERSION 0

/* Operator constants (must match TK_OP_* in NC parser) */
#define CC_OP_EQ 14
#define CC_OP_NE 15
#define CC_OP_LT 16
#define CC_OP_GT 17
#define CC_OP_LE 18
#define CC_OP_GE 19

/*
 * Per-table columnar cache.
 * One entry per table, keyed by table pointer.
 * Stores contiguous arrays of column values.
 */
typedef struct {
    int64_t table_ptr;         /* table identity (pointer) */
    int64_t version;           /* increments on each mutation */
    int64_t num_rows;          /* number of cached rows */
    int64_t num_cols;          /* number of columns cached */
    int64_t first_row_id;      /* PERF: identity of first row at build time (reuse check) */
    int64_t built_max_rows;    /* PERF: table row count reported at build time (reuse check) */
    int64_t* col_data[COLCACHE_MAX_COLS]; /* per-column contiguous arrays */
    int64_t* row_ptrs;         /* row pointers (for result collection) */
    int64_t  row_ptrs_cap;     /* capacity of row_ptrs */
    int64_t* row_nulls;        /* internal-ref follow-up: null_mask per rij */
    int64_t  has_nulls;        /* 1 = ten minste één rij met mask != 0 */
} ColCacheEntry;

static ColCacheEntry g_colcache[COLCACHE_MAX_TABLES];
static int64_t g_colcache_count = 0;

/*
 * Find or create cache entry for a table.
 * Returns index into g_colcache, or -1 if no slots available.
 */
static int64_t colcache_find(int64_t table_ptr) {
    for (int64_t i = 0; i < g_colcache_count; i++) {
        if (g_colcache[i].table_ptr == table_ptr) {
            return i;
        }
    }
    if (g_colcache_count >= COLCACHE_MAX_TABLES) {
        /* Evict slot 0 (simple LRU-ish) */
        int64_t idx = 0;
        ColCacheEntry* e = &g_colcache[idx];
        for (int64_t c = 0; c < e->num_cols; c++) {
            if (e->col_data[c]) { free(e->col_data[c]); e->col_data[c] = NULL; }
        }
        if (e->row_ptrs) { free(e->row_ptrs); e->row_ptrs = NULL; }
        e->table_ptr = 0;
        e->version = 0;
        e->num_rows = 0;
        e->num_cols = 0;
        return idx;
    }
    return g_colcache_count++;
}

/*
 * Build columnar cache for a table by walking the linked list once.
 *
 * Args:
 *   table_ptr  - pointer to first SqlRow in linked list
 *   num_cols   - number of columns per row
 *   max_rows   - max rows to cache
 *
 * Returns: number of rows cached
 */
int64_t ndb_colcache_build(int64_t first_row, int64_t num_cols, int64_t max_rows) {
    if (num_cols <= 0 || num_cols > COLCACHE_MAX_COLS) return 0;

    /* Use slot 0 for simplicity (single-table benchmark) */
    int64_t idx = 0;
    if (g_colcache_count == 0) {
        g_colcache_count = 1;
    }
    ColCacheEntry* e = &g_colcache[idx];

    /* PERF: Reuse valid cache — skip rebuild when nothing mutated since last
     * build. Invalidation (INSERT/UPDATE/DELETE) zeroes num_rows, so a
     * non-zero num_rows with matching identity means the cache is still good.
     * built_max_rows guards against missed invalidation on batch inserts:
     * if the table grew, num_rows differs and we rebuild. */
    if (e->num_rows > 0 && e->first_row_id == first_row && e->num_cols == num_cols
        && e->built_max_rows == max_rows && e->version > 0) {
        return e->num_rows;  /* cache hit — reuse */
    }

    /* Free old data. internal-ref: VRAM-mirror meenemen — hergebruik van het
     * malloc-adres bij rebuild zou anders een stale mirror laten matchen. */
    ndb_gpu_invalidate();
    for (int64_t c = 0; c < e->num_cols; c++) {
        if (e->col_data[c]) { free(e->col_data[c]); e->col_data[c] = NULL; }
    }
    if (e->row_ptrs) { free(e->row_ptrs); e->row_ptrs = NULL; }
    if (e->row_nulls) { free(e->row_nulls); e->row_nulls = NULL; }
    e->has_nulls = 0;

    /* Count rows first */
    int64_t n = 0;
    int64_t cur = first_row;
    while (cur != 0 && n < max_rows) {
        n++;
        cur = *((int64_t*)(cur + ROW_NEXT_OFFSET));
    }

    if (n == 0) {
        e->num_rows = 0;
        e->num_cols = num_cols;
        e->version = 1;
        return 0;
    }

    /* Allocate per-column arrays */
    for (int64_t c = 0; c < num_cols; c++) {
        e->col_data[c] = (int64_t*)malloc(n * sizeof(int64_t));
    }
    e->row_ptrs = (int64_t*)malloc(n * sizeof(int64_t));
    e->row_ptrs_cap = n;
    e->row_nulls = (int64_t*)malloc(n * sizeof(int64_t));  /* internal-ref follow-up */

    /* Walk linked list once, fill all columns */
    cur = first_row;
    int64_t i = 0;
    while (cur != 0 && i < n) {
        int64_t* data = (int64_t*)*((int64_t*)(cur + ROW_DATA_OFFSET));
        for (int64_t c = 0; c < num_cols; c++) {
            e->col_data[c][i] = data[c];
        }
        e->row_ptrs[i] = cur;
        /* internal-ref follow-up: NULL-bitmask overnemen; NULL-cel -> waarde 0
         * in de cache (conservatief — aggregaten skippen via mask) */
        int64_t nm = *((int64_t*)(cur + ROW_NULL_OFFSET));
        e->row_nulls[i] = nm;
        if (nm != 0) {
            e->has_nulls = 1;
            for (int64_t c = 0; c < num_cols; c++) {
                if (nm & (1LL << c)) {
                    e->col_data[c][i] = 0;
                }
            }
        }
        i++;
        cur = *((int64_t*)(cur + ROW_NEXT_OFFSET));
    }

    e->num_rows = n;
    e->num_cols = num_cols;
    e->first_row_id = first_row;
    e->built_max_rows = max_rows;
    e->version++;
    return n;
}

/*
 * Scan a cached column with a simple comparison.
 * Written to be auto-vectorizable by the compiler.
 *
 * Args:
 *   col_idx    - which cached column to scan
 *   op         - comparison operator (CC_OP_*)
 *   literal    - value to compare against
 *   out_ptrs   - output array of matching row pointers (pre-allocated)
 *   max_out    - capacity of out_ptrs
 *
 * Returns: number of matches
 */
int64_t ndb_colcache_scan(int64_t col_idx, int64_t op, int64_t literal,
                           int64_t* out_ptrs, int64_t max_out) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx >= e->num_cols) return 0;

    /* internal-ref: parallel two-phase scan boven threshold (PRAGMA threads).
     * Return -1 = niet actief/te klein -> seriële loop hieronder. */
    int64_t par = ndb_par_scan(e->col_data[col_idx], e->row_ptrs,
                               e->num_rows, op, literal, out_ptrs, max_out);
    if (par >= 0) return par;

    int64_t* values = e->col_data[col_idx];
    int64_t* row_ptrs = e->row_ptrs;
    int64_t n = e->num_rows;
    int64_t count = 0;

    /* Tight loop — compiler auto-vectorizes with -O2/-O3 */
    switch (op) {
        case CC_OP_EQ:
            for (int64_t i = 0; i < n; i++) {
                if (values[i] == literal) {
                    if (count < max_out) out_ptrs[count] = row_ptrs[i];
                    count++;
                }
            }
            break;
        case CC_OP_NE:
            for (int64_t i = 0; i < n; i++) {
                if (values[i] != literal) {
                    if (count < max_out) out_ptrs[count] = row_ptrs[i];
                    count++;
                }
            }
            break;
        case CC_OP_GT:
            for (int64_t i = 0; i < n; i++) {
                if (values[i] >  literal) {
                    if (count < max_out) out_ptrs[count] = row_ptrs[i];
                    count++;
                }
            }
            break;
        case CC_OP_LT:
            for (int64_t i = 0; i < n; i++) {
                if (values[i] <  literal) {
                    if (count < max_out) out_ptrs[count] = row_ptrs[i];
                    count++;
                }
            }
            break;
        case CC_OP_GE:
            for (int64_t i = 0; i < n; i++) {
                if (values[i] >= literal) {
                    if (count < max_out) out_ptrs[count] = row_ptrs[i];
                    count++;
                }
            }
            break;
        case CC_OP_LE:
            for (int64_t i = 0; i < n; i++) {
                if (values[i] <= literal) {
                    if (count < max_out) out_ptrs[count] = row_ptrs[i];
                    count++;
                }
            }
            break;
        default:
            /* No filter — return all rows */
            for (int64_t i = 0; i < n; i++) {
                if (count < max_out) out_ptrs[count] = row_ptrs[i];
                count++;
            }
            break;
    }

    return count;
}

/*
 * internal-ref ronde 4: Multi-predicate AND scan over the columnar cache.
 *
 * Evaluates ALL predicates per row in ONE pass over the contiguous cached
 * column arrays (short-circuit per row: first failing predicate stops
 * evaluation for that row). Predicate 0 is scanned first; rows passing it
 * are checked against predicates 1..n-1.
 *
 * This replaces the per-row AST-walk (exec_eval_expr -> name-based column
 * resolution per reference per row) for pure AND-chains of
 * (INTEGER col OP int_literal) predicates.
 *
 * Args:
 *   cols    - array of column indexes (one per predicate)
 *   ops     - array of operators (CC_OP_x values, same as TK_OP_x in NC)
 *   vals    - array of literal values (int64)
 *   n_preds - number of predicates (>= 1)
 *   out_row_ptrs - output array of matching ROW POINTERS (pre-allocated)
 *   max_out - capacity of out_row_ptrs
 *
 * Returns: number of matching rows written to out_row_ptrs.
 */
int64_t ndb_colcache_scan_multi(const int64_t* cols, const int64_t* ops,
                                const int64_t* vals, int64_t n_preds,
                                int64_t* out_row_ptrs, int64_t max_out) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0 || n_preds < 1) return 0;

    /* internal-ref: parallel multi-pred scan. n_preds == 1 valt terug op
     * ndb_par_scan binnen scan_run (tight loop) — hier niet dubbel. */
    int64_t par = ndb_par_scan_multi(
        (const int64_t* const*)e->col_data, e->num_cols,
        cols, ops, vals, n_preds, e->row_ptrs, e->num_rows,
        out_row_ptrs, max_out);
    if (par >= 0) return par;

    int64_t n = e->num_rows;
    int64_t count = 0;

    /* Single-predicate degenerate case: plain SIMD scan */
    if (n_preds == 1) {
        return ndb_colcache_scan(cols[0], ops[0], vals[0], out_row_ptrs, max_out);
    }

    /* Predicate 0 pre-filter into a scratch bitmap-style pass.
     * We scan col values of predicate 0; surviving rows are then checked
     * against the remaining predicates. Written so the inner loops are
     * branch-simple for the compiler. */
    int64_t p0_col = cols[0];
    if (p0_col >= e->num_cols) return 0;
    const int64_t* v0 = e->col_data[p0_col];

    for (int64_t i = 0; i < n; i++) {
        /* Predicate 0 */
        int64_t val = v0[i];
        int64_t pass = 0;
        switch (ops[0]) {
            case CC_OP_EQ: pass = (val == vals[0]); break;
            case CC_OP_NE: pass = (val != vals[0]); break;
            case CC_OP_LT: pass = (val <  vals[0]); break;
            case CC_OP_GT: pass = (val >  vals[0]); break;
            case CC_OP_LE: pass = (val <= vals[0]); break;
            case CC_OP_GE: pass = (val >= vals[0]); break;
            default: pass = 0; break;
        }
        if (!pass) continue;

        /* Remaining predicates — short-circuit on first failure */
        int64_t all_pass = 1;
        for (int64_t p = 1; p < n_preds && all_pass; p++) {
            int64_t c = cols[p];
            if (c >= e->num_cols) { all_pass = 0; break; }
            int64_t v = e->col_data[c][i];
            switch (ops[p]) {
                case CC_OP_EQ: if (!(v == vals[p])) all_pass = 0; break;
                case CC_OP_NE: if (!(v != vals[p])) all_pass = 0; break;
                case CC_OP_LT: if (!(v <  vals[p])) all_pass = 0; break;
                case CC_OP_GT: if (!(v >  vals[p])) all_pass = 0; break;
                case CC_OP_LE: if (!(v <= vals[p])) all_pass = 0; break;
                case CC_OP_GE: if (!(v >= vals[p])) all_pass = 0; break;
                default: all_pass = 0; break;
            }
        }
        if (all_pass) {
            if (count < max_out) out_row_ptrs[count] = e->row_ptrs[i];
            count++;
        }
    }
    return count;
}


/*
 * internal-ref Fix F: OR-of-(EQ) scan over the columnar cache.
 * Spiegel van ndb_colcache_scan_multi (AND), maar OR-semantiek:
 * een rij matcht als MINSTENS EEN predicaat true geeft (3VL: false of
 * unknown -> geen match). NULL-cellen (row_nulls-mask) dragen nooit true
 * bij aan die vergelijking (identiek aan ndb1228d_row_match_or_eq).
 * Alleen EQ-bladen (compile_or_eq levert alléén TK_OP_EQ paren).
 */
int64_t ndb_colcache_scan_or(const int64_t* cols, const int64_t* vals,
                             int64_t n_preds,
                             int64_t* out_row_ptrs, int64_t max_out) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0 || n_preds < 1) return 0;

    int64_t n = e->num_rows;
    int64_t count = 0;
    const int64_t* nulls = e->row_nulls;

    for (int64_t i = 0; i < n; i++) {
        int64_t nm = nulls ? nulls[i] : 0;
        int64_t any_pass = 0;
        for (int64_t p = 0; p < n_preds && !any_pass; p++) {
            int64_t c = cols[p];
            if (c >= e->num_cols) continue;
            if (nm & (1LL << c)) continue; /* NULL-cel: unknown -> dropt */
            if (e->col_data[c][i] == vals[p]) any_pass = 1;
        }
        if (any_pass) {
            if (count < max_out) out_row_ptrs[count] = e->row_ptrs[i];
            count++;
        }
    }
    return count;
}

/*
 * internal-ref b7: LIKE substring-scan over de columnar cache.
 * Voor WHERE <textcol> [NOT] LIKE '<pat>' — eén pass over de contiguous
 * col_data array (char* per rij) i.p.v. per-row linked-list deref +
 * per-cell exec_eval_expr (met per-rij heap-dup + strlen van de pattern
 * literal — de gemeten dominant op het LIKE-suite-pad).
 *
 * Semantiek = exact exec_like_match (NC, executor r2488): greedy %
 * backtracking matcher, _ = één char, byte-gewijs. NULL-cel (ptr 0) of
 * TEXT-lengte 0 -> geen match (identiek aan het oude pad: ptr 0 gaf
 * text_len 0 -> alleen match bij leeg-only patroon; die case zit in
 * de matcher). col_is_text=0 -> geen enkele match (guard executor-kant,
 * hier dubbel uit veiligheid).
 *
 * pat_ptr/pat_len wijst naar de parser-eigen string_val van de LIKE
 * pattern-literal (byte + len, géén null-terminator nodig).
 *
 * Returns: aantal matches; out_row_ptrs[0..n-1] gevuld (max max_out),
 * total kan > max_out zijn (zelfde conventie als ndb_colcache_scan).
 */
static int64_t ndb_c_strlen8(const char* s) {
    int64_t n = 0;
    while (s[n] != '\0') n++;
    return n;
}

static int b7_like_match(const char* text, int64_t text_len,
                         const char* pat, int64_t pat_len) {
    int64_t ti = 0, pi = 0, star_pi = -1, star_ti = 0;
    while (ti < text_len) {
        if (pi < pat_len) {
            char pc = pat[pi];
            if (pc == '%') { star_pi = pi; star_ti = ti; pi++; continue; }
            if (pc == '_') { pi++; ti++; continue; }
            if (pc == text[ti]) { pi++; ti++; continue; }
        }
        if (star_pi >= 0) { pi = star_pi + 1; star_ti++; ti = star_ti; continue; }
        return 0;
    }
    while (pi < pat_len && pat[pi] == '%') pi++;
    return pi >= pat_len;
}

int64_t ndb_like_scan(int64_t col_idx, int64_t col_is_text,
                      const char* pat_ptr, int64_t pat_len,
                      int64_t negate, int64_t* out_row_ptrs, int64_t max_out) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx >= e->num_cols) return 0;
    if (col_is_text == 0) return 0;  /* guard: alleen TEXT-kolommen */
    const int64_t* values = e->col_data[col_idx];
    const int64_t* nulls = e->row_nulls ? e->row_nulls : NULL;
    int64_t n = e->num_rows;
    int64_t count = 0;
    for (int64_t i = 0; i < n; i++) {
        /* internal-ref: null-bit gezet voor deze cel -> geen match (SQL NULL) */
        if (nulls && (nulls[i] >> col_idx) & 1LL) continue;
        const char* s = (const char*)(intptr_t)values[i];
        int m = (s != NULL) && b7_like_match(s, ndb_c_strlen8(s), pat_ptr, pat_len);
        if (negate) m = !m;
        if (m) {
            if (count < max_out) out_row_ptrs[count] = e->row_ptrs[i];
            count++;
        }
    }
    return count;
}

/*
 * Fast count-only scan — no row pointer collection needed.
 * Maximally auto-vectorizable (no data dependencies on output).
 */
int64_t ndb_colcache_count(int64_t col_idx, int64_t op, int64_t literal) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx >= e->num_cols) return 0;

    int64_t* values = e->col_data[col_idx];
    int64_t n = e->num_rows;
    int64_t count = 0;

    switch (op) {
        case CC_OP_EQ: for (int64_t i = 0; i < n; i++) count += (values[i] == literal); break;
        case CC_OP_NE: for (int64_t i = 0; i < n; i++) count += (values[i] != literal); break;
        case CC_OP_GT: for (int64_t i = 0; i < n; i++) count += (values[i] >  literal); break;
        case CC_OP_LT: for (int64_t i = 0; i < n; i++) count += (values[i] <  literal); break;
        case CC_OP_GE: for (int64_t i = 0; i < n; i++) count += (values[i] >= literal); break;
        case CC_OP_LE: for (int64_t i = 0; i < n; i++) count += (values[i] <= literal); break;
        default: count = n; break;
    }

    return count;
}

/*
 * Fast sum scan — sum values where filter matches.
 */
int64_t ndb_colcache_sum(int64_t col_idx, int64_t op, int64_t literal) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx >= e->num_cols) return 0;

    int64_t* values = e->col_data[col_idx];
    int64_t n = e->num_rows;
    int64_t sum = 0;

    switch (op) {
        case CC_OP_EQ: for (int64_t i = 0; i < n; i++) if (values[i] == literal) sum += values[i]; break;
        case CC_OP_NE: for (int64_t i = 0; i < n; i++) if (values[i] != literal) sum += values[i]; break;
        case CC_OP_GT: for (int64_t i = 0; i < n; i++) if (values[i] >  literal) sum += values[i]; break;
        case CC_OP_LT: for (int64_t i = 0; i < n; i++) if (values[i] <  literal) sum += values[i]; break;
        case CC_OP_GE: for (int64_t i = 0; i < n; i++) if (values[i] >= literal) sum += values[i]; break;
        case CC_OP_LE: for (int64_t i = 0; i < n; i++) if (values[i] <= literal) sum += values[i]; break;
        default: for (int64_t i = 0; i < n; i++) sum += values[i]; break;
    }

    return sum;
}

/*
 * Get cached row pointer at index.
 */
int64_t ndb_colcache_row_ptr(int64_t row_index) {
    ColCacheEntry* e = &g_colcache[0];
    if (row_index < 0 || row_index >= e->num_rows) return 0;
    return e->row_ptrs[row_index];
}

/*
 * PERF (aggregate fast path): Compute COUNT(non-null)/SUM/MAX/MIN in ONE pass
 * over the cached column, for a list of aggregate specs.
 *
 * Mirrors exec_build_aggregate semantics exactly:
 *   - KW_COUNT(=276?) uses caller constants; op codes passed by caller to
 *     avoid coupling: op_code 0=COUNT_NONZERO, 1=SUM, 2=MAX, 3=MIN.
 *   - is_real: values are IEEE754 double bits — compare via bitcast for
 *     MAX/MIN (ndb_i64_to_f64_cmp semantics), pass-through for SUM.
 *   - first[i] in/out: 1 = accumulator untouched (MAX/MIN seed value).
 *
 * n_aggs entries; out[i] receives the final value. first[] is updated so the
 * caller can distinguish "no rows" (MAX/MIN stay 0 with first=1).
 * Returns number of rows processed (= cache num_rows).
 */
int64_t ndb_colcache_aggregate(const int64_t* col_idxs, const int64_t* op_codes,
                               const int64_t* is_real, int64_t n_aggs,
                               int64_t* out, int64_t* first) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0) return 0;

    /* internal-ref follow-up: NULL-tabellen -> geen GPU/parallel pad (die kennen
     * geen masks). Serieel pad hieronder verwerkt row_nulls correct. */
    if (e->has_nulls) {
        int64_t n0 = e->num_rows;
        for (int64_t a = 0; a < n_aggs; a++) {
            int64_t col = col_idxs[a];
            if (col < 0 || col >= e->num_cols) continue;
            int64_t op = op_codes[a];
            int64_t* v = e->col_data[col];
            int64_t* nm = e->row_nulls;
            int64_t bit = 1LL << col;
            if (op == 5) {         /* count-all */
                out[a] = n0;
                continue;
            }
            if (op == 0) {         /* COUNT non-null (mask-aware) */
                int64_t cnt = 0;
                for (int64_t i = 0; i < n0; i++) {
                    if ((nm[i] & bit) == 0) cnt++;
                }
                out[a] = cnt;
            } else if (op == 1) {  /* SUM — skip NULL */
                int64_t s = 0;
                int64_t seen = 0;
                if (is_real[a]) {
                    union { double d; int64_t i; } u;
                    double acc = 0.0;
                    for (int64_t i = 0; i < n0; i++) {
                        if (nm[i] & bit) continue;
                        u.i = v[i]; acc += u.d; seen = 1;
                    }
                    u.d = acc; s = u.i;
                } else {
                    for (int64_t i = 0; i < n0; i++) {
                        if (nm[i] & bit) continue;
                        s += v[i]; seen = 1;
                    }
                }
                out[a] = s;
                first[a] = seen ? 0 : 1;  /* alles NULL -> empty set */
            } else if (op == 2) {  /* MAX — skip NULL */
                int64_t m = 0;
                int64_t found = 0;
                if (is_real[a]) {
                    union { double d; int64_t i; } u;
                    for (int64_t i = 0; i < n0; i++) {
                        if (nm[i] & bit) continue;
                        if (!found) { m = v[i]; found = 1; continue; }
                        u.i = v[i]; double dv = u.d;
                        u.i = m;     double dm = u.d;
                        /* internal-ref: PG total order — NaN is grootste */
                        if (dv != dv) m = v[i];
                        else if (dm != dm) ;
                        else if (dv > dm) m = v[i];
                    }
                } else {
                    for (int64_t i = 0; i < n0; i++) {
                        if (nm[i] & bit) continue;
                        if (!found) { m = v[i]; found = 1; continue; }
                        if (v[i] > m) m = v[i];
                    }
                }
                if (found) { out[a] = m; first[a] = 0; }
            } else if (op == 3) {  /* MIN — skip NULL */
                int64_t m = 0;
                int64_t found = 0;
                if (is_real[a]) {
                    union { double d; int64_t i; } u;
                    for (int64_t i = 0; i < n0; i++) {
                        if (nm[i] & bit) continue;
                        if (!found) { m = v[i]; found = 1; continue; }
                        u.i = v[i]; double dv = u.d;
                        u.i = m;     double dm = u.d;
                        /* internal-ref: PG total order — NaN verliest MIN nooit
                         * (NaN > alles, dus alleen vervangen als m zelf NaN
                         * is kan niet; nieuwe NaN vervangt wél) */
                        if (dm != dm) ;
                        else if (dv < dm) m = v[i];
                    }
                } else {
                    for (int64_t i = 0; i < n0; i++) {
                        if (nm[i] & bit) continue;
                        if (!found) { m = v[i]; found = 1; continue; }
                        if (v[i] < m) m = v[i];
                    }
                }
                if (found) { out[a] = m; first[a] = 0; }
            }
        }
        return n0;
    }

    /* internal-ref fase 2: GPU-pad via metal_bridge (PRAGMA gpu=1, default UIT).
     * -1 = niet actief/mogelijk -> par/serieel hieronder. */
    int64_t gpu = ndb_gpu_aggregate(
        (const int64_t* const*)e->col_data, e->num_cols,
        col_idxs, op_codes, is_real, n_aggs, e->num_rows, out, first);
    if (gpu >= 0) return gpu;

    /* internal-ref: parallel partial+merge boven threshold (PRAGMA threads).
     * -1 = serieel pad (default). */
    int64_t par = ndb_par_aggregate(
        (const int64_t* const*)e->col_data, e->num_cols,
        col_idxs, op_codes, is_real, n_aggs, e->num_rows, out, first);
    if (par >= 0) return par;

    int64_t n = e->num_rows;
    for (int64_t a = 0; a < n_aggs; a++) {
        int64_t col = col_idxs[a];
        if (col < 0 || col >= e->num_cols) continue;
        int64_t op = op_codes[a];
        int64_t* v = e->col_data[col];

        if (op == 0) {          /* COUNT non-zero (NULL = 0 sentinel) */
            int64_t cnt = 0;
            for (int64_t i = 0; i < n; i++) cnt += (v[i] != 0);
            out[a] = cnt;
        } else if (op == 1) {   /* SUM (int add; REAL = bitcast double add, mirrors ndb_fadd) */
            int64_t s = 0;
            if (is_real[a]) {
                union { double d; int64_t i; } u;
                double acc = 0.0;
                for (int64_t i = 0; i < n; i++) {
                    u.i = v[i]; acc += u.d;
                }
                u.d = acc; s = u.i;
            } else {
                for (int64_t i = 0; i < n; i++) s += v[i];
            }
            out[a] = s;
        } else if (op == 2) {   /* MAX */
            if (n == 0) continue;
            int64_t m = v[0];
            if (is_real[a]) {
                union { double d; int64_t i; } u;
                for (int64_t i = 1; i < n; i++) {
                    u.i = v[i]; double dv = u.d;
                    u.i = m;     double dm = u.d;
                    /* internal-ref: NaN = grootste (PG total order) */
                    if (dv != dv) m = v[i];
                    else if (dm != dm) ;
                    else if (dv > dm) m = v[i];
                }
            } else {
                for (int64_t i = 1; i < n; i++) if (v[i] > m) m = v[i];
            }
            out[a] = m;
            first[a] = 0;
        } else if (op == 3) {   /* MIN */
            if (n == 0) continue;
            int64_t m = v[0];
            if (is_real[a]) {
                union { double d; int64_t i; } u;
                for (int64_t i = 1; i < n; i++) {
                    u.i = v[i]; double dv = u.d;
                    u.i = m;     double dm = u.d;
                    /* internal-ref: MIN behoudt NaN nooit (NaN > alles) */
                    if (dm != dm) ;
                    else if (dv < dm) m = v[i];
                }
            } else {
                for (int64_t i = 1; i < n; i++) if (v[i] < m) m = v[i];
            }
            out[a] = m;
            first[a] = 0;
        }
    }
    return n;
}

/*
 * Get cached column value at (row, col).
 */
/* internal-ref fase 4b: predicaat-match op rij i (TK_OP 14..19). */
static int ndb_pred_match(ColCacheEntry* e, int64_t i,
                          int64_t ci, int64_t op, int64_t lit) {
    int64_t v = e->col_data[ci][i];
    switch (op) {
        case 14: return v == lit;
        case 15: return v != lit;
        case 16: return v < lit;
        case 17: return v > lit;
        case 18: return v <= lit;
        case 19: return v >= lit;
    }
    return 0;
}

/*
 * internal-ref fase 4b: gefilterde aggregate (WHERE-pushdown) over cache[0].
 * Predicaten: (fcol, fop TK_OP 14..19, fval int64) — INTEGER-only, afgedwongen
 * door exec_where_collect_preds aan de executor-zijde.
 * Semantiek identiek aan ndb_colcache_aggregate, maar dan over de rijen die
 * aan ALLE predicaten voldoen (AND). COUNT(*) = op 5 -> match-count, onafhankelijk
 * van agg-kolom.
 * Eerst GPU (ndb_gpu_aggregate_filtered, PRAGMA gpu=1), dan CPU-fallback.
 * Return: aantal gescande rijen (cache num_rows), of -1 bij foute input.
 */
int64_t ndb_colcache_aggregate_filtered(const int64_t* col_idxs, const int64_t* op_codes,
                                        const int64_t* is_real, int64_t n_aggs,
                                        const int64_t* fcol, const int64_t* fop,
                                        const int64_t* fval, int64_t n_preds,
                                        int64_t* out, int64_t* first) {
    ColCacheEntry* e = &g_colcache[0];
    if (e->num_rows == 0) return 0;
    if (n_preds < 1 || n_preds > 8) return -1;

    /* internal-ref follow-up: NULL-tabellen -> GPU-pad overslaan (geen masks). */
    int64_t gpu = e->has_nulls ? -1 : ndb_gpu_aggregate_filtered(
        (const int64_t* const*)e->col_data, e->num_cols,
        col_idxs, op_codes, is_real, n_aggs,
        fcol, fop, fval, n_preds, e->num_rows, out, first);
    if (gpu >= 0) return gpu;

    int64_t n = e->num_rows;

    /* CPU: eerst match-mask bepalen is niet nodig — per rij predicaat-check
     * inline in elke agg-loop is cache-vriendelijker. Maar match-count eerst:
     * die bepaalt NULL-semantiek voor alle aggs. */
    int64_t match_total = 0;
    for (int64_t i = 0; i < n; i++) {
        int ok = 1;
        for (int64_t p = 0; p < n_preds && ok; p++) {
            int64_t ci = fcol[p];
            if (ci < 0 || ci >= e->num_cols) return -1;
            int64_t v = e->col_data[ci][i];
            int64_t lit = fval[p];
            switch (fop[p]) {
                case 14: ok = (v == lit); break;   /* TK_OP_EQ  */
                case 15: ok = (v != lit); break;   /* TK_OP_NE  */
                case 16: ok = (v < lit);  break;   /* TK_OP_LT  */
                case 17: ok = (v > lit);  break;   /* TK_OP_GT  */
                case 18: ok = (v <= lit); break;   /* TK_OP_LE  */
                case 19: ok = (v >= lit); break;   /* TK_OP_GE  */
                default: return -1;
            }
        }
        if (ok) match_total++;
    }

    for (int64_t a = 0; a < n_aggs; a++) {
        int64_t op = op_codes[a];
        if (op == 5) {              /* COUNT(*) = match-count */
            out[a] = match_total;
            first[a] = 0;
            continue;
        }
        if (match_total == 0) {     /* SQL: agg over lege set = NULL(0), first=1 */
            out[a] = 0;
            first[a] = 1;
            continue;
        }
        int64_t col = col_idxs[a];
        if (col < 0 || col >= e->num_cols) continue;
        int64_t* v = e->col_data[col];
        /* internal-ref follow-up: mask-aware over deze agg-kolom */
        int64_t* nm = e->row_nulls;
        int64_t bit = e->row_nulls ? (1LL << col) : 0;

        if (op == 0) {          /* COUNT non-null */
            int64_t cnt = 0;
            for (int64_t i = 0; i < n; i++) {
                int ok = 1;
                for (int64_t p = 0; p < n_preds && ok; p++)
                    ok = ndb_pred_match(e, i, fcol[p], fop[p], fval[p]);
                if (ok && (nm[i] & bit) == 0) cnt++;
            }
            out[a] = cnt;
        } else if (op == 1) {   /* SUM (int; gefilterde REAL SUM kwam hier niet) */
            int64_t s = 0;
            union { double d; int64_t i; } u;
            double acc = 0.0;
            for (int64_t i = 0; i < n; i++) {
                int ok = 1;
                for (int64_t p = 0; p < n_preds && ok; p++)
                    ok = ndb_pred_match(e, i, fcol[p], fop[p], fval[p]);
                if (!ok) continue;
                if (nm[i] & bit) continue;  /* internal-ref: NULL skippen */
                if (is_real[a]) { u.i = v[i]; acc += u.d; }
                else s += v[i];
            }
            if (is_real[a]) { u.d = acc; s = u.i; }
            out[a] = s;
        } else if (op == 2) {   /* MAX */
            int64_t m = 0;
            int seen = 0;
            for (int64_t i = 0; i < n; i++) {
                int ok = 1;
                for (int64_t p = 0; p < n_preds && ok; p++)
                    ok = ndb_pred_match(e, i, fcol[p], fop[p], fval[p]);
                if (!ok) continue;
                if (nm[i] & bit) continue;  /* internal-ref: NULL skippen */
                if (!seen) { m = v[i]; seen = 1; continue; }
                if (is_real[a]) {
                    union { double d; int64_t i; } uv, um;
                    uv.i = v[i]; um.i = m;
                    /* internal-ref: NaN = grootste (PG total order) */
                    if (uv.d != uv.d) m = v[i];
                    else if (um.d != um.d) ;
                    else if (uv.d > um.d) m = v[i];
                } else {
                    if (v[i] > m) m = v[i];
                }
            }
            out[a] = m;
            first[a] = 0;
        } else if (op == 3) {   /* MIN */
            int64_t m = 0;
            int seen = 0;
            for (int64_t i = 0; i < n; i++) {
                int ok = 1;
                for (int64_t p = 0; p < n_preds && ok; p++)
                    ok = ndb_pred_match(e, i, fcol[p], fop[p], fval[p]);
                if (!ok) continue;
                if (nm[i] & bit) continue;  /* internal-ref: NULL skippen */
                if (!seen) { m = v[i]; seen = 1; continue; }
                if (is_real[a]) {
                    union { double d; int64_t i; } uv, um;
                    uv.i = v[i]; um.i = m;
                    /* internal-ref: MIN behoudt NaN nooit (NaN > alles) */
                    if (um.d != um.d) ;
                    else if (uv.d < um.d) m = v[i];
                } else {
                    if (v[i] < m) m = v[i];
                }
            }
            out[a] = m;
            first[a] = 0;
        }
    }
    return n;
}

int64_t ndb_colcache_value(int64_t row_index, int64_t col_idx) {
    ColCacheEntry* e = &g_colcache[0];
    if (row_index < 0 || row_index >= e->num_rows || col_idx >= e->num_cols) return 0;
    return e->col_data[col_idx][row_index];
}

/*
 * Get number of cached rows.
 */
int64_t ndb_colcache_num_rows(void) {
    return g_colcache[0].num_rows;
}

/*
 * Invalidate cache (call on INSERT/UPDATE/DELETE).
 */
void ndb_colcache_invalidate(void) {
    /* internal-ref: VRAM-mirror eerst laten vallen (host buffers worden hieronder
     * gefreed; cache-identiteit = host_ptr dus mirror moet mee). */
    ndb_gpu_invalidate();
    /* internal-ref b: trigram-index is afgeleid van de colcache — mee laten
     * vervallen (forward: definitie staat onderaan dit bestand). */
    extern void ndb1228b_trigram_drop(void);
    ndb1228b_trigram_drop();
    for (int64_t i = 0; i < g_colcache_count; i++) {
        ColCacheEntry* e = &g_colcache[i];
        for (int64_t c = 0; c < e->num_cols; c++) {
            if (e->col_data[c]) { free(e->col_data[c]); e->col_data[c] = NULL; }
        }
        if (e->row_ptrs) { free(e->row_ptrs); e->row_ptrs = NULL; }
        e->num_rows = 0;
        e->version = 0;
    }
}

/* ========================================================================
 * internal-ref: COLUMNAR STORAGE ENGINE
 *
 * Unlike the ColCache above (which is a transient optimization for row-store
 * tables), this is the actual columnar *storage* for tables created with
 * CREATE TABLE WITH (storage=columnar).
 *
 * Data is stored in contiguous per-column arrays. New rows are appended.
 * The primary advantage is for SUM/COUNT/AVG/scan which iterate one column
 * without touching other columns' memory — maximally cache-friendly and
 * auto-vectorizable.
 *
 * Each table that uses columnar storage gets a ColStoreEntry keyed by table
 * pointer. INSERT appends to all column arrays. SELECT/aggregation reads
 * column arrays directly.
 *
 * A *mirrored* SqlRow linked list is also maintained so existing row-based
 * executors (SELECT *, WHERE, etc.) work unchanged.
 * ======================================================================== */

#define COLSTORE_MAX_TABLES 64
#define COLSTORE_MAX_COLS   32

typedef struct {
    int64_t  table_ptr;          /* table identity (pointer to SqlTable) */
    int64_t  active;             /* 1 if this slot is in use */
    int64_t  num_cols;           /* number of columns */
    int64_t  num_rows;           /* current row count */
    int64_t  cap;                /* allocated capacity */
    int64_t*  cols[COLSTORE_MAX_COLS]; /* per-column contiguous arrays */
    int64_t*  rowids;            /* rowid per row */
    /* Mirror linked list pointers (kept in sync with columnar arrays) */
    int64_t  first_row;          /* pointer to first SqlRow (for row-based read) */
    int64_t  last_row;           /* pointer to last SqlRow */
    int64_t  next_rowid;         /* AUTOINCREMENT counter (copied from table) */
} ColStoreEntry;

static ColStoreEntry g_colstore[COLSTORE_MAX_TABLES];

/*
 * Find ColStoreEntry by table pointer. Returns index or -1.
 */
static int64_t colstore_find(int64_t table_ptr) {
    for (int64_t i = 0; i < COLSTORE_MAX_TABLES; i++) {
        if (g_colstore[i].active && g_colstore[i].table_ptr == table_ptr) {
            return i;
        }
    }
    return -1;
}

/*
 * Initialize columnar storage for a table.
 * Called from CREATE TABLE WITH (storage=columnar).
 *
 * Args:
 *   table_ptr  - pointer to SqlTable
 *   num_cols   - number of columns
 *   next_rowid - initial AUTOINCREMENT value (usually 1)
 *
 * Returns: 1 on success, 0 on failure (too many tables)
 */
int64_t ndb_colstore_init(int64_t table_ptr, int64_t num_cols, int64_t next_rowid) {
    if (num_cols <= 0 || num_cols > COLSTORE_MAX_COLS) return 0;

    /* Check if already initialized */
    if (colstore_find(table_ptr) >= 0) return 1;

    /* Find free slot */
    int64_t idx = -1;
    for (int64_t i = 0; i < COLSTORE_MAX_TABLES; i++) {
        if (!g_colstore[i].active) { idx = i; break; }
    }
    if (idx < 0) return 0;

    ColStoreEntry* e = &g_colstore[idx];
    e->table_ptr = table_ptr;
    e->active = 1;
    e->num_cols = num_cols;
    e->num_rows = 0;
    e->cap = 0;
    e->first_row = 0;
    e->last_row = 0;
    e->next_rowid = next_rowid;
    for (int64_t c = 0; c < num_cols; c++) {
        e->cols[c] = NULL;
    }
    e->rowids = NULL;
    return 1;
}

/*
 * Check if a table uses columnar storage.
 * Args:
 *   table_ptr - pointer to SqlTable
 * Returns: 1 if columnar, 0 if row-oriented
 */
int64_t ndb_colstore_is_columnar(int64_t table_ptr) {
    return (colstore_find(table_ptr) >= 0) ? 1 : 0;
}

/*
 * Get number of rows in columnar store for a table.
 */
int64_t ndb_colstore_num_rows(int64_t table_ptr) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    return g_colstore[idx].num_rows;
}

/*
 * Get a column value at (row_index, col_idx) from columnar store.
 */
int64_t ndb_colstore_get(int64_t table_ptr, int64_t row_idx, int64_t col_idx) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];
    if (row_idx < 0 || row_idx >= e->num_rows || col_idx >= e->num_cols) return 0;
    return e->cols[col_idx][row_idx];
}

/*
 * Append a row to the columnar store.
 * Allocates/grows column arrays as needed.
 *
 * Args:
 *   table_ptr - pointer to SqlTable
 *   values    - pointer to int64 array of column values (num_cols entries)
 *   num_cols  - number of columns in values
 *   row_ptr   - pointer to the SqlRow that mirrors this data (for row-based reads)
 *
 * Returns: assigned rowid (>0) on success, 0 on failure
 */
int64_t ndb_colstore_append(int64_t table_ptr, int64_t* values, int64_t num_cols,
                             int64_t row_ptr) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];

    /* Grow arrays if needed (doubling strategy) */
    if (e->num_rows >= e->cap) {
        int64_t new_cap = (e->cap == 0) ? 64 : e->cap * 2;
        for (int64_t c = 0; c < e->num_cols; c++) {
            int64_t* new_arr = (int64_t*)malloc(new_cap * sizeof(int64_t));
            if (e->cols[c] && e->num_rows > 0) {
                memcpy(new_arr, e->cols[c], e->num_rows * sizeof(int64_t));
                free(e->cols[c]);
            }
            e->cols[c] = new_arr;
        }
        /* Grow rowids */
        int64_t* new_rowids = (int64_t*)malloc(new_cap * sizeof(int64_t));
        if (e->rowids && e->num_rows > 0) {
            memcpy(new_rowids, e->rowids, e->num_rows * sizeof(int64_t));
            free(e->rowids);
        }
        e->rowids = new_rowids;
        e->cap = new_cap;
    }

    /* Append values to each column */
    int64_t row_idx = e->num_rows;
    for (int64_t c = 0; c < e->num_cols && c < num_cols; c++) {
        e->cols[c][row_idx] = values[c];
    }
    e->rowids[row_idx] = e->next_rowid;
    e->next_rowid++;
    e->num_rows++;

    /* Update mirror linked list */
    if (row_ptr != 0) {
        if (e->last_row != 0) {
            /* Set last_row->next = row_ptr (offset 24 in SqlRow) */
            *((int64_t*)(e->last_row + ROW_NEXT_OFFSET)) = row_ptr;
        } else {
            e->first_row = row_ptr;
        }
        e->last_row = row_ptr;
    }

    return e->rowids[row_idx];
}

/*
 * Columnar SUM(col) — sum all values in a column.
 * Maximally auto-vectorizable: just a tight loop over contiguous int64s.
 *
 * Args:
 *   table_ptr - pointer to SqlTable
 *   col_idx   - column index to sum
 *
 * Returns: sum of all values in that column
 */
int64_t ndb_colstore_sum(int64_t table_ptr, int64_t col_idx) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];
    if (col_idx < 0 || col_idx >= e->num_cols || e->num_rows == 0) return 0;

    int64_t* values = e->cols[col_idx];
    int64_t n = e->num_rows;
    int64_t sum = 0;

    /* Tight auto-vectorizable loop */
    for (int64_t i = 0; i < n; i++) {
        sum += values[i];
    }
    return sum;
}

/*
 * Columnar COUNT(*) — return number of rows.
 * O(1): just return num_rows.
 */
int64_t ndb_colstore_count(int64_t table_ptr) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    return g_colstore[idx].num_rows;
}

/*
 * Columnar MIN(col) — find minimum value in a column.
 */
int64_t ndb_colstore_min(int64_t table_ptr, int64_t col_idx) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];
    if (col_idx < 0 || col_idx >= e->num_cols || e->num_rows == 0) return 0;

    int64_t* values = e->cols[col_idx];
    int64_t n = e->num_rows;
    int64_t mn = values[0];
    for (int64_t i = 1; i < n; i++) {
        if (values[i] < mn) mn = values[i];
    }
    return mn;
}

/*
 * Columnar MAX(col) — find maximum value in a column.
 */
int64_t ndb_colstore_max(int64_t table_ptr, int64_t col_idx) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];
    if (col_idx < 0 || col_idx >= e->num_cols || e->num_rows == 0) return 0;

    int64_t* values = e->cols[col_idx];
    int64_t n = e->num_rows;
    int64_t mx = values[0];
    for (int64_t i = 1; i < n; i++) {
        if (values[i] > mx) mx = values[i];
    }
    return mx;
}

/*
 * Columnar WHERE scan: filter a column, return matching row indices.
 *
 * Args:
 *   table_ptr   - pointer to SqlTable
 *   col_idx     - column to filter on
 *   op          - comparison operator (CC_OP_*)
 *   literal     - value to compare against
 *   out_row_ptrs - output: array of SqlRow pointers for matching rows
 *   max_out     - capacity of out_row_ptrs
 *
 * Returns: number of matches
 */
int64_t ndb_colstore_scan(int64_t table_ptr, int64_t col_idx, int64_t op,
                           int64_t literal, int64_t* out_row_ptrs, int64_t max_out) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];
    if (col_idx < 0 || col_idx >= e->num_cols || e->num_rows == 0) return 0;

    /* Walk the mirror linked list to get row pointers */
    int64_t* values = e->cols[col_idx];
    int64_t n = e->num_rows;
    int64_t count = 0;
    int64_t cur = e->first_row;

    for (int64_t i = 0; i < n && cur != 0; i++) {
        int64_t matches = 0;
        switch (op) {
            case CC_OP_EQ: matches = (values[i] == literal); break;
            case CC_OP_NE: matches = (values[i] != literal); break;
            case CC_OP_LT: matches = (values[i] <  literal); break;
            case CC_OP_GT: matches = (values[i] >  literal); break;
            case CC_OP_LE: matches = (values[i] <= literal); break;
            case CC_OP_GE: matches = (values[i] >= literal); break;
            default: matches = 1; break;
        }
        if (matches) {
            if (count < max_out) out_row_ptrs[count] = cur;
            count++;
        }
        cur = *((int64_t*)(cur + ROW_NEXT_OFFSET));
    }
    return count;
}

/*
 * Columnar WHERE count-only: filter a column, return count of matches.
 * No row pointer collection — maximally vectorizable.
 */
int64_t ndb_colstore_count_where(int64_t table_ptr, int64_t col_idx, int64_t op,
                                  int64_t literal) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];
    if (col_idx < 0 || col_idx >= e->num_cols || e->num_rows == 0) return 0;

    int64_t* values = e->cols[col_idx];
    int64_t n = e->num_rows;
    int64_t count = 0;

    switch (op) {
        case CC_OP_EQ: for (int64_t i = 0; i < n; i++) count += (values[i] == literal); break;
        case CC_OP_NE: for (int64_t i = 0; i < n; i++) count += (values[i] != literal); break;
        case CC_OP_LT: for (int64_t i = 0; i < n; i++) count += (values[i] <  literal); break;
        case CC_OP_GT: for (int64_t i = 0; i < n; i++) count += (values[i] >  literal); break;
        case CC_OP_LE: for (int64_t i = 0; i < n; i++) count += (values[i] <= literal); break;
        case CC_OP_GE: for (int64_t i = 0; i < n; i++) count += (values[i] >= literal); break;
        default: count = n; break;
    }
    return count;
}

/*
 * Columnar SUM with WHERE filter: sum values where filter matches.
 */
int64_t ndb_colstore_sum_where(int64_t table_ptr, int64_t col_idx, int64_t op,
                                int64_t literal) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    ColStoreEntry* e = &g_colstore[idx];
    if (col_idx < 0 || col_idx >= e->num_cols || e->num_rows == 0) return 0;

    int64_t* values = e->cols[col_idx];
    int64_t n = e->num_rows;
    int64_t sum = 0;

    switch (op) {
        case CC_OP_EQ: for (int64_t i = 0; i < n; i++) if (values[i] == literal) sum += values[i]; break;
        case CC_OP_NE: for (int64_t i = 0; i < n; i++) if (values[i] != literal) sum += values[i]; break;
        case CC_OP_LT: for (int64_t i = 0; i < n; i++) if (values[i] <  literal) sum += values[i]; break;
        case CC_OP_GT: for (int64_t i = 0; i < n; i++) if (values[i] >  literal) sum += values[i]; break;
        case CC_OP_LE: for (int64_t i = 0; i < n; i++) if (values[i] <= literal) sum += values[i]; break;
        case CC_OP_GE: for (int64_t i = 0; i < n; i++) if (values[i] >= literal) sum += values[i]; break;
        default: for (int64_t i = 0; i < n; i++) sum += values[i]; break;
    }
    return sum;
}

/*
 * Reset/destroy columnar storage for a table.
 * Frees all column arrays. Called on DROP TABLE.
 */
void ndb_colstore_destroy(int64_t table_ptr) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return;
    ColStoreEntry* e = &g_colstore[idx];
    for (int64_t c = 0; c < e->num_cols; c++) {
        if (e->cols[c]) { free(e->cols[c]); e->cols[c] = NULL; }
    }
    if (e->rowids) { free(e->rowids); e->rowids = NULL; }
    e->active = 0;
    e->num_rows = 0;
    e->cap = 0;
    e->table_ptr = 0;
    e->first_row = 0;
    e->last_row = 0;
}

/*
 * Get the first SqlRow pointer for a columnar table (for row-based scans).
 * Returns 0 if table has no rows.
 */
int64_t ndb_colstore_first_row(int64_t table_ptr) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    return g_colstore[idx].first_row;
}

/*
 * Sync num_rows back to the SqlTable struct after appends.
 * (NC side reads table.num_rows for SELECT * etc.)
 */
int64_t ndb_colstore_sync_table(int64_t table_ptr) {
    int64_t idx = colstore_find(table_ptr);
    if (idx < 0) return 0;
    /* Write num_rows and first_row/last_row into the SqlTable struct.
     * SqlTable layout (NC codegen, offset from start):
     *   0:  name (*int8)
     *   8:  name_len (int64)
     *  16:  columns (*SqlColumn)
     *  24:  num_columns (int64)
     *  32:  num_rows (int64)
     *  40:  first_row (*SqlRow)
     *  48:  last_row (*SqlRow)
     *  56:  next_rowid (int64)
     *  64:  pk_column (int64)
     *  Total: 72 bytes
     */
    ColStoreEntry* e = &g_colstore[idx];
    *((int64_t*)(table_ptr + 32)) = e->num_rows;
    *((int64_t*)(table_ptr + 40)) = e->first_row;
    *((int64_t*)(table_ptr + 48)) = e->last_row;
    *((int64_t*)(table_ptr + 56)) = e->next_rowid;
    return e->num_rows;
}

/*
 * internal-ref scan-pad: TEXT-eq vector-scan over de colcache (zonder index).
 *
 * Categorie-c uit de internal-ref-matrix: WHERE <textcol> = <param of literal>
 * zonder index. Het generieke pad evalueert per rij exec_eval_where via
 * de AST (naam-resolutie + typing + heap-dup per rij) = gemeten 65ms op
 * 100k rijen (c1). Dit pad: hash de lookup EENMALIG (FNV-1a, zelfde
 * mix als ndb1228_text_key_len in ndb_fast_stubs.c), vergelijk per rij
 * de cel-hash (int64-compare), en bij een hit pas de byte-exacte verify
 * (cel = engine-strdup NUL-terminated, lookup-lengte bekend -> geen
 * msync nodig; zelfde redenering als ndb1228_verify_cell 30sep).
 *
 * Semantiek: EQ op TEXT-kolom; lookup-lengte >= 0 (param via wrapper-
 * conventie: params-array [ptr,len] --- de executor levert de lengte;
 * literal via string_val_len). NULL-cel (null-bit of ptr 0) matcht
 * nooit. Retourneert total aantal matches; out_rows gevuld tot max_out.
 */
extern int64_t ndb1228_text_key_len(const char *s, int64_t len);
static int b7_like_match(const char *s, int64_t slen, const char *pat, int64_t plen);

int64_t ndb1228_texteq_scan(int64_t col_idx, int64_t col_is_text,
                            const char *lookup_ptr, int64_t lookup_len,
                            int64_t *out_rows, int64_t max_out) {
    ColCacheEntry *e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx >= e->num_cols) return 0;
    if (col_is_text == 0 || !lookup_ptr || lookup_len < 0) return 0;
    const int64_t *values = e->col_data[col_idx];
    const int64_t *nulls = e->row_nulls ? e->row_nulls : NULL;
    int64_t n = e->num_rows;
    int64_t key = ndb1228_text_key_len(lookup_ptr, lookup_len);
    if (lookup_len > 65536) lookup_len = 65536;
    int64_t count = 0;
    for (int64_t i = 0; i < n; i++) {
        if (nulls && (nulls[i] >> col_idx) & 1LL) continue;
        int64_t cell = values[i];
        if (!cell) continue;
        const char *c = (const char *)(intptr_t)cell;
        /* lengte-check: cel is NUL-terminated strdup */
        int64_t clen = 0;
        while (clen < 65536 && c[clen] != 0) clen++;
        if (clen != lookup_len) continue;
        /* byte-exact */
        int64_t eq = 1;
        for (int64_t b = 0; b < lookup_len; b++) {
            if (c[b] != lookup_ptr[b]) { eq = 0; break; }
        }
        if (!eq) continue;
        if (count < max_out) out_rows[count] = e->row_ptrs[i];
        count++;
    }
    (void)key; /* key alleen voor documentatie-pariteit; exact-len pad hierboven */
    return count;
}

/*
 * internal-ref b-categorie (substring): LIKE '%naald%' conjunct-scan over de
 * colcache — spiegel van ndb1228_texteq_scan hierboven, maar dan substring
 * i.p.v. equality. Patroon-vormvalidatie gebeurt hier in C (NC doet geen
 * pointer-arithmetiek): alléén exact '%<naald>%' met een naald zonder
 * % _ \ is byte-exacte substring-match (memmem). Elke andere vorm (prefix/
 * suffix-only, _ wildcard, backslash, te kort) retourneert -1 -> executor
 * valt terug op het generieke pad (semantiek ongewijzigd, internal-ref-discipline).
 *
 * Cel = engine-strdup NUL-terminated (zelfde redenering als texteq_scan:
 * geen msync nodig); NULL-cel (null-bit of ptr 0) matcht nooit.
 * Retourneert totaal aantal matches (out_rows gevuld tot max_out), of -1
 * wanneer het patroon niet in de snelpad-vorm is.
 */
static int64_t ndb1228b_memmem(const char *h, int64_t hl,
                               const char *nd, int64_t nl) {
    if (nl <= 0) return 0;
    if (hl < nl) return -1;
    const char *r = memmem(h, (size_t)hl, nd, (size_t)nl);
    return r ? (int64_t)(r - h) : -1;
}

int64_t ndb1228b_like_conj_scan(int64_t col_idx, int64_t col_is_text,
                                const char *pat, int64_t pat_len,
                                int64_t *out_rows, int64_t max_out) {
    ColCacheEntry *e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx < 0 || col_idx >= e->num_cols) return -1;
    if (col_is_text == 0 || !pat || pat_len < 3) return -1;
    if (pat[0] != '%' || pat[pat_len - 1] != '%') return -1;
    const char *needle = pat + 1;
    int64_t nlen = pat_len - 2;
    if (nlen < 1) return -1;
    for (int64_t b = 0; b < nlen; b++) {
        unsigned char ch = (unsigned char)needle[b];
        if (ch == '%' || ch == '_' || ch == '\\') return -1;
    }
    const int64_t *values = e->col_data[col_idx];
    const int64_t *nulls = e->row_nulls ? e->row_nulls : NULL;
    int64_t n = e->num_rows;
    int64_t count = 0;
    for (int64_t i = 0; i < n; i++) {
        if (nulls && (nulls[i] >> col_idx) & 1LL) continue;
        int64_t cell = values[i];
        if (!cell) continue;
        const char *c = (const char *)(intptr_t)cell;
        int64_t clen = 0;
        while (clen < 65536 && c[clen] != 0) clen++;
        if (ndb1228b_memmem(c, clen, needle, nlen) < 0) continue;
        if (count < max_out) out_rows[count] = e->row_ptrs[i];
        count++;
    }
    return count;
}

/*
 * internal-ref b-categorie stap 2: trigram-substring-index over de colcache
 * (richting internal-ref: eigen indexmodel, geen SQLite-kopie). Eén index per
 * colcache-slot; de bouw bepaalt col_idx/num_rows en een query met andere
 * kolom of na een rebuild herbouwt (gratis lifecycle: colcache-invalidate
 * op INSERT/UPDATE/DELETE reset num_rows -> trigram-index vervalt mee).
 *
 * Layout: postings als EEN int64-array, elementen (gram24 << 40) | rowidx.
 * Eerst per gram groepsgewijs (rowidx oplopend binnen gram), daarna radix-
 * sort op 3 bytes (b7,b6,b5 van gram24) -> gram-secties zijn aaneengesloten
 * en binair vindbaar. Geen per-gram row-caps: rowidx past in 40 bits
 * (1,1e12 rijen ruim), gram24 in 24 bits (16,7M gram-varianten).
 *
 * Query (ndb1228b_trigram_lookup): gram24 van naald-posities 0..nlen-3,
 * kleinste postings-sectie = kandidaten (AND-semantiek: elke gram van de
 * naald moet in de cel zitten), per kandidaat exacte memmem-verify
 * (orakel-exact; de index is een pure prefilter). Retourneert aantal
 * kandidaten dat de verify doorstaat; out_rows tot max_out.
 */
static int64_t *g_tri_posts = NULL;
static int64_t  g_tri_n = 0;          /* aantal postings */
static int64_t  g_tri_col = -1;       /* kolom van de index */
static int64_t  g_tri_rows = 0;       /* num_rows bij bouw */
static int64_t  g_tri_rowid = -1;     /* colcache first_row_id bij bouw */

static int64_t ndb1228b_gram24(const unsigned char *p) {
    return ((int64_t)p[0] << 16) | ((int64_t)p[1] << 8) | (int64_t)p[2];
}

int64_t ndb1228b_trigram_build(int64_t col_idx) {
    ColCacheEntry *e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx < 0 || col_idx >= e->num_cols) return -1;
    if (g_tri_posts && g_tri_col == col_idx && g_tri_rows == e->num_rows
        && g_tri_rowid == e->first_row_id) {
        return g_tri_n;  /* index nog geldig */
    }
    const int64_t *values = e->col_data[col_idx];
    const int64_t *nulls = e->row_nulls ? e->row_nulls : NULL;
    int64_t n = e->num_rows;
    /* telling: aantal gram-postings over alle cellen */
    int64_t total = 0;
    for (int64_t i = 0; i < n; i++) {
        if (nulls && (nulls[i] >> col_idx) & 1LL) continue;
        int64_t cell = values[i];
        if (!cell) continue;
        const char *c = (const char *)(intptr_t)cell;
        int64_t clen = 0;
        while (clen < 65536 && c[clen] != 0) clen++;
        if (clen >= 3) total += clen - 2;
    }
    if (total <= 0) {
        if (g_tri_posts) { free(g_tri_posts); g_tri_posts = NULL; }
        g_tri_n = 0; g_tri_col = -1; g_tri_rows = 0; g_tri_rowid = -1;
        return 0;
    }
    int64_t *posts = (int64_t*)malloc((size_t)total * sizeof(int64_t));
    if (!posts) return -1;
    int64_t w = 0;
    for (int64_t i = 0; i < n; i++) {
        if (nulls && (nulls[i] >> col_idx) & 1LL) continue;
        int64_t cell = values[i];
        if (!cell) continue;
        const unsigned char *c = (const unsigned char *)(intptr_t)cell;
        int64_t clen = 0;
        while (clen < 65536 && c[clen] != 0) clen++;
        for (int64_t o = 0; o + 2 < clen; o++) {
            posts[w++] = (ndb1228b_gram24(c + o) << 40) | (int64_t)i;
        }
    }
    /* radix sort op gram-bytes, LSD-first (pass0 = laagste gram-byte op
     * shift 40, dan 48, dan 56) — eindsortering is numeriek op gram24,
     * waar de binaire zoekto op werkt. (Eerste versie sorteerde MSD-first
     * -> sortering stond op (p2,p1,p0) en de lookup vond niks.) */
    int64_t *tmp = (int64_t*)malloc((size_t)total * sizeof(int64_t));
    if (!tmp) { free(posts); return -1; }
    int64_t cnt[257];
    for (int pass = 0; pass < 3; pass++) {
        int64_t shift = 40 + 8 * pass;  /* pass0: gram-byte 0 (LSB), pass2: byte 2 (MSB) */
        for (int64_t k = 0; k <= 256; k++) cnt[k] = 0;
        for (int64_t j = 0; j < total; j++) {
            cnt[((posts[j] >> shift) & 0xFF) + 1]++;
        }
        for (int64_t k = 0; k < 256; k++) cnt[k + 1] += cnt[k];
        for (int64_t j = 0; j < total; j++) {
            tmp[cnt[(posts[j] >> shift) & 0xFF]++] = posts[j];
        }
        int64_t *sw = posts; posts = tmp; tmp = sw;
    }
    free(tmp);
    if (g_tri_posts) free(g_tri_posts);
    g_tri_posts = posts;
    g_tri_n = total;
    g_tri_col = col_idx;
    g_tri_rows = e->num_rows;
    g_tri_rowid = e->first_row_id;
    return total;
}

/*
 * Binaire zoek naar de boundaries [lo,hi) van gram g in de gesorteerde
 * postings (gram in de top-24 bits van het element).
 */
static void ndb1228b_tri_bounds(int64_t g, int64_t *lo, int64_t *hi) {
    int64_t l = 0, h = g_tri_n;
    while (l < h) {
        int64_t m = l + (h - l) / 2;
        if ((g_tri_posts[m] >> 40) < g) l = m + 1; else h = m;
    }
    *lo = l;
    h = g_tri_n;
    int64_t r = l;
    while (r < h) {
        int64_t m = r + (h - r) / 2;
        if ((g_tri_posts[m] >> 40) <= g) r = m + 1; else h = m;
    }
    *hi = r;
}

int64_t ndb1228b_trigram_lookup(int64_t col_idx, int64_t col_is_text,
                                const char *pat, int64_t pat_len,
                                int64_t *out_rows, int64_t max_out) {
    ColCacheEntry *e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx < 0 || col_idx >= e->num_cols) return -1;
    if (col_is_text == 0 || !pat || pat_len < 3) return -1;
    if (pat[0] != '%' || pat[pat_len - 1] != '%') return -1;
    const char *needle = pat + 1;
    int64_t nlen = pat_len - 2;
    if (nlen < 1) return -1;
    for (int64_t b = 0; b < nlen; b++) {
        if (needle[b] == '\\') return -1;  /* escape-semantiek: generiek pad */
    }
    /* Segmenten: naald opsplitsen op wildcard-karakters (_ en inner %).
     * Elke cel die matcht moet ELK segment als substring bevatten. Pre-
     * filter draait op grammen van segmenten met >=3 bytes; segmenten <3
     * bytes (bijv. 'a%b') -> geen bruikbare gram -> generiek pad. */
    int64_t seg_lo[64], seg_hi[64];
    int64_t n_segs = 0;
    {
        int64_t s = 0;
        for (int64_t b = 0; b <= nlen; b++) {
            if (b == nlen || needle[b] == '_' || needle[b] == '%') {
                if (b > s && n_segs < 64) { seg_lo[n_segs] = s; seg_hi[n_segs] = b; n_segs++; }
                s = b + 1;
            }
        }
    }
    int64_t any_seg3 = 0;
    for (int64_t sg = 0; sg < n_segs; sg++) {
        if (seg_hi[sg] - seg_lo[sg] >= 3) { any_seg3 = 1; break; }
    }
    if (!any_seg3) return -1;
    int64_t nb = ndb1228b_trigram_build(col_idx);
    if (nb < 0) return -1;
    if (nb == 0) return 0;  /* index leeg: geen enkele cel met >=3 bytes */
    /* Twee rapste gram-secties over ALLE segmenten; kandidaat = rij in
     * BEIDE secties (merge-intersect, beide oplopend op rowidx) — snijdt
     * false positives weg tot vrijwel het ware aantal matches. */
    int64_t b1_lo = 0, b1_hi = 0, b1_len = -1;
    int64_t b2_lo = 0, b2_hi = 0, b2_len = -1;
    for (int64_t sg = 0; sg < n_segs; sg++) {
        for (int64_t o = seg_lo[sg]; o + 2 < seg_hi[sg]; o++) {
            int64_t g = ndb1228b_gram24((const unsigned char *)needle + o);
            int64_t lo, hi;
            ndb1228b_tri_bounds(g, &lo, &hi);
            if (hi <= lo) return 0;  /* gram komt nergens voor -> geen match */
            int64_t d = hi - lo;
            if (b1_len < 0 || d < b1_len) {
                b2_len = b1_len; b2_lo = b1_lo; b2_hi = b1_hi;
                b1_len = d; b1_lo = lo; b1_hi = hi;
            } else if (b2_len < 0 || d < b2_len) {
                b2_len = d; b2_lo = lo; b2_hi = hi;
            }
        }
    }
    if (b1_len < 0) return 0;
    /* kandidaat-verify: exacte LIKE-semantiek via b7_like_match (zelfde
     * matcher als ndb_like_scan/generiek pad) over het VOLLEDIGE patroon —
     * dekt _ en inner % correct; prefilter is puur een kandidaat-snijder.
     * internal-ref-les: adjacent-dedupe (cel met gram vaker -> meerdere
     * postings zelfde rowidx, aaneengesloten per sectie). */
    const int64_t *values = e->col_data[col_idx];
    const int64_t *nulls = e->row_nulls ? e->row_nulls : NULL;
    int64_t count = 0;
    int64_t p1 = b1_lo, p2 = b2_len >= 0 ? b2_lo : b1_hi;
    int64_t e1 = b1_hi, e2 = b2_len >= 0 ? b2_hi : b1_hi;
    int64_t prev_i = -1;
    while (p1 < e1 && p2 < e2) {
        int64_t i1 = g_tri_posts[p1] & 0xFFFFFFFFFFLL;
        int64_t i2 = g_tri_posts[p2] & 0xFFFFFFFFFFLL;
        int64_t i;
        if (i1 < i2) { p1++; continue; }
        if (i2 < i1) { p2++; continue; }
        p1++; p2++;
        i = i1;
        if (i == prev_i) continue;
        prev_i = i;
        if (nulls && (nulls[i] >> col_idx) & 1LL) continue;
        int64_t cell = values[i];
        if (!cell) continue;
        const char *c = (const char *)(intptr_t)cell;
        int64_t clen = 0;
        while (clen < 65536 && c[clen] != 0) clen++;
        if (!b7_like_match(c, clen, pat, pat_len)) continue;
        if (count < max_out) out_rows[count] = e->row_ptrs[i];
        count++;
    }
    return count;
}

/*
 * Trigram-index laten vervallen (gebruikt door ndb_colcache_invalidate:
 * num_rows reset -> volgende build herbouwt; hier expliciet meegeven zodat
 * een rebuild na writes geen stale postings kan serveren).
 */
static int64_t g_tri_mono_col = -1;
static int64_t g_tri_mono_rowid = -1;
static int64_t g_tri_mono_rows = 0;
static int64_t g_tri_mono_val = -2;
static int64_t g_dir_last_i = -1;   /* laatste rowidx in de dir-walk (dedupe, incl. call-grens) */

void ndb1228b_trigram_drop(void) {
    if (g_tri_posts) { free(g_tri_posts); g_tri_posts = NULL; }
    g_tri_n = 0; g_tri_col = -1; g_tri_rows = 0; g_tri_rowid = -1;
    g_tri_mono_col = -1; g_tri_mono_rowid = -1; g_tri_mono_rows = 0;
    g_tri_mono_val = -2;
    g_dir_last_i = -1;
}

/*
 * internal-ref b-categorie stap 3: monotoniciteitsgate + richtings-loop.
 *
 * ndb1228b_colcache_mono: is de INT-kolom col_idx in de colcache monotoon
 * niet-dalend (physical row-volgorde)? Resultaat per colcache-generatie
 * gecached (first_row_id + num_rows + col): -2 = nog niet gemeten, 0/1 =
 * gemeten waarde. NULL-cellen (null-bit of ptr 0) schenden de gate niet
 * (INT NULL representatie), maar een dalende int64-waarde wel.
 *
 * Waarom: met een monotone ORDER BY-kolom is de physical volgorde GEEN
 * aanname maar per generatie bewezen feit — DESC = vanaf het einde walken
 * geeft de top-N zonder volledige sort. Schending of TEXT -> 0 -> de
 * executor valt terug op het bestaande volledige pad.
 */
int64_t ndb1228b_colcache_mono(int64_t col_idx, int64_t col_is_text) {
    ColCacheEntry *e = &g_colcache[0];
    if (e->num_rows == 0 || col_idx < 0 || col_idx >= e->num_cols) return 0;
    if (col_is_text != 0) return 0;
    if (g_tri_mono_col == col_idx && g_tri_mono_rowid == e->first_row_id
        && g_tri_mono_rows == e->num_rows && g_tri_mono_val >= 0) {
        return g_tri_mono_val;  /* zelfde generatie: bewezen antwoord */
    }
    const int64_t *values = e->col_data[col_idx];
    int64_t n = e->num_rows;
    int64_t mono = 1;
    int64_t prev = 0;
    int64_t have_prev = 0;
    for (int64_t i = 0; i < n; i++) {
        int64_t v = values[i];
        if (have_prev && v < prev) { mono = 0; break; }
        prev = v;
        have_prev = 1;
    }
    g_tri_mono_col = col_idx;
    g_tri_mono_rowid = e->first_row_id;
    g_tri_mono_rows = n;
    g_tri_mono_val = mono;
    return mono;
}

/*
 * ndb1228b_trigram_lookup_dir: zelfde prefilter als trigram_lookup, maar
 * de merge-intersect-walk draait in RIJRICHTING (desc != 0 = vanaf het
 * einde, i.e. hoogste rowidx eerst) en stopt zodra want kandidaten zijn
 * geverifieerd sinds call-start. Fase-protocol (geen out-params, internal-ref):
 * phase 0 = (her)start de stroom (vorm-validatie; -1 = geen snelpad),
 * phase 1 = vervolg vanaf de bewaarde walk-pointers (g_dir_p1/p2).
 * Retour: -1 = vorm geen snelpad (alleen phase 0); anders
 * (aantal matches) * 2 + meer-vlag: bit0 = 1 betekent "stroom nog niet
 * uitgeput" (volgende phase-1 call levert mogelijk meer).
 *
 * want = hoeveel kandidaten deze call moet verifiëren (typisch de LIMIT
 * minus wat de recheck al afwees). Verify: pure naald (geen _ / inner %
 * in de naald) -> memmem (equivalent voor die vorm); anders b7_like_match.
 */
static int64_t g_dir_p1 = 0, g_dir_p2 = 0;
static int64_t g_dir_e1 = 0, g_dir_e2 = 0;
static int64_t g_dir_on = 0;        /* 1 = walk-stroom actief */

int64_t ndb1228b_trigram_lookup_dir(int64_t col_idx, int64_t col_is_text,
                                    const char *pat, int64_t pat_len,
                                    int64_t desc, int64_t want,
                                    int64_t *out_rows, int64_t max_out,
                                    int64_t phase) {
    ColCacheEntry *e = &g_colcache[0];
    if (phase == 0) {
        /* (her)start: vorm-validatie + prefilter-setup (zelfde voorwaarden
         * als trigram_lookup; -1 = geen snelpad -> generiek pad). */
        g_dir_on = 0;
        if (e->num_rows == 0 || col_idx < 0 || col_idx >= e->num_cols) return -1;
        if (col_is_text == 0 || !pat || pat_len < 3) return -1;
        if (pat[0] != '%' || pat[pat_len - 1] != '%') return -1;
        const char *needle0 = pat + 1;
        int64_t nlen0 = pat_len - 2;
        if (nlen0 < 1) return -1;
        for (int64_t b = 0; b < nlen0; b++) {
            if (needle0[b] == '\\') return -1;  /* escape-semantiek: generiek pad */
        }
        int64_t seg_lo[64], seg_hi[64];
        int64_t n_segs = 0;
        {
            int64_t s = 0;
            for (int64_t b = 0; b <= nlen0; b++) {
                if (b == nlen0 || needle0[b] == '_' || needle0[b] == '%') {
                    if (b > s && n_segs < 64) { seg_lo[n_segs] = s; seg_hi[n_segs] = b; n_segs++; }
                    s = b + 1;
                }
            }
        }
        int64_t any_seg3 = 0;
        for (int64_t sg = 0; sg < n_segs; sg++) {
            if (seg_hi[sg] - seg_lo[sg] >= 3) { any_seg3 = 1; break; }
        }
        if (!any_seg3) return -1;
        int64_t nb = ndb1228b_trigram_build(col_idx);
        if (nb < 0) return -1;
        if (nb == 0) return 0;  /* index leeg: 0 matches, stroom klaar */
        int64_t b1_lo = 0, b1_hi = 0, b1_len = -1;
        int64_t b2_lo = 0, b2_hi = 0, b2_len = -1;
        for (int64_t sg = 0; sg < n_segs; sg++) {
            for (int64_t o = seg_lo[sg]; o + 2 < seg_hi[sg]; o++) {
                int64_t g = ndb1228b_gram24((const unsigned char *)needle0 + o);
                int64_t lo, hi;
                ndb1228b_tri_bounds(g, &lo, &hi);
                if (hi <= lo) return 0;  /* gram ontbreekt: 0 matches, klaar */
                int64_t d = hi - lo;
                if (b1_len < 0 || d < b1_len) {
                    b2_len = b1_len; b2_lo = b1_lo; b2_hi = b1_hi;
                    b1_len = d; b1_lo = lo; b1_hi = hi;
                } else if (b2_len < 0 || d < b2_len) {
                    b2_len = d; b2_lo = lo; b2_hi = hi;
                }
            }
        }
        if (b1_len < 0) return 0;
        if (desc != 0) {
            g_dir_p1 = b1_hi - 1;
            g_dir_p2 = b2_len >= 0 ? b2_hi - 1 : b1_hi - 1;
            g_dir_e1 = b1_lo - 1;
            g_dir_e2 = b2_len >= 0 ? b2_lo - 1 : b1_lo - 1;
        } else {
            g_dir_p1 = b1_lo;
            g_dir_p2 = b2_len >= 0 ? b2_lo : b1_hi;
            g_dir_e1 = b1_hi;
            g_dir_e2 = b2_len >= 0 ? b2_hi : b1_hi;
        }
        g_dir_last_i = -1;
        g_dir_on = 1;
    }
    if (!g_dir_on) return 0;
    if (want < 1) want = 1;
    /* walk (phase 0: vanaf de net gezette pointers; phase 1: hervatten) */
    const char *needle = pat + 1;
    int64_t nlen = pat_len - 2;
    int64_t has_wild = 0;
    for (int64_t b = 0; b < nlen; b++) {
        if (needle[b] == '_' || needle[b] == '%') has_wild = 1;
    }
    const int64_t *values = e->col_data[col_idx];
    const int64_t *nulls = e->row_nulls ? e->row_nulls : NULL;
    int64_t count = 0;
    int64_t verified_since_start = 0;
    int64_t p1 = g_dir_p1, p2 = g_dir_p2;
    while (desc == 0 ? (p1 < g_dir_e1 && p2 < g_dir_e2) : (p1 > g_dir_e1 && p2 > g_dir_e2)) {
        int64_t i1 = g_tri_posts[p1] & 0xFFFFFFFFFFLL;
        int64_t i2 = g_tri_posts[p2] & 0xFFFFFFFFFFLL;
        int64_t i;
        if (desc == 0) {
            /* oplopende merge: kleinste kant moet inhalen */
            if (i1 < i2) { p1++; continue; }
            if (i2 < i1) { p2++; continue; }
            p1++; p2++;
        } else {
            /* aflopende merge (achteruit lezen): GROOTSTE kant moet
             * zakken naar de andere — spiegel van het oplopende pad.
             * (Eerste versie had dit omgekeerd: pointers desyncen ->
             * stroom 'uitgeput' na enkele matches, b2 gaf 2 i.p.v. 20.) */
            if (i1 > i2) { p1--; continue; }
            if (i2 > i1) { p2--; continue; }
            p1--; p2--;
        }
        i = i1;
        /* adjacent-dedupe over de call-grens heen: zelfde rowidx komt
         * aaneengesloten in de walk-richting (internal-ref-les). */
        int64_t dupe = (i == g_dir_last_i);
        if (!dupe) g_dir_last_i = i;
        if (dupe) continue;
        verified_since_start++;
        if (nulls && (nulls[i] >> col_idx) & 1LL) {
            if (verified_since_start >= want) break;
            continue;
        }
        int64_t cell = values[i];
        if (!cell) {
            if (verified_since_start >= want) break;
            continue;
        }
        const char *c = (const char *)(intptr_t)cell;
        int64_t clen = 0;
        while (clen < 65536 && c[clen] != 0) clen++;
        int64_t ok;
        if (has_wild) {
            ok = b7_like_match(c, clen, pat, pat_len) ? 1 : 0;
        } else {
            ok = (ndb1228b_memmem(c, clen, needle, nlen) >= 0) ? 1 : 0;
        }
        if (!ok) {
            if (verified_since_start >= want) break;
            continue;
        }
        if (count < max_out) out_rows[count] = e->row_ptrs[i];
        count++;
        if (verified_since_start >= want) break;
    }
    /* stroom uitgeput? (loop-einde zonder break) */
    int64_t exhausted = desc == 0 ? !(p1 < g_dir_e1 && p2 < g_dir_e2)
                                  : !(p1 > g_dir_e1 && p2 > g_dir_e2);
    if (exhausted) {
        g_dir_on = 0;
    } else {
        g_dir_p1 = p1;
        g_dir_p2 = p2;
    }
    return count * 2 + (exhausted ? 0 : 1);
}
