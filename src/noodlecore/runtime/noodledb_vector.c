// noodledb_vector.c -- NoodleDB VECTOR type C runtime
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Vector storage: each vector is a contiguous double[] array.
// Stored in NDB row slot as int64 pointer to the array.
// First int64 in the array metadata is the dimension count.
//
// Layout: [dim_count (int64)] [v0 (double)] [v1 (double)] ... [vN-1 (double)]
// The int64 stored in the row points to the start of the double values.
// dim_count is stored at offset -8 before the doubles.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>

// Forward declaration — defined later in this file
int64_t ndb_vec_parse_literal(const char *text, int64_t text_len);

// ========================================
// VECTOR ALLOCATION
// ========================================

// Allocate a vector of given dimension. Returns pointer to doubles.
// Caller sets values via ndb_vec_set.
int64_t ndb_vec_alloc(int64_t dim) {
    // Allocate: dim_count (int64) + dim doubles
    size_t total = sizeof(int64_t) + dim * sizeof(double);
    char *buf = (char *)malloc(total);
    if (!buf) return 0;
    memset(buf, 0, total);
    int64_t *meta = (int64_t *)buf;
    meta[0] = dim;
    return (int64_t)(buf + sizeof(int64_t));  // pointer to doubles
}

// Get dimension of a vector
int64_t ndb_vec_dim(int64_t vec_ptr) {
    if (!vec_ptr) return 0;
    char *doubles_start = (char *)vec_ptr;
    int64_t *meta = (int64_t *)(doubles_start - sizeof(int64_t));
    return meta[0];
}

// Set element at index
void ndb_vec_set(int64_t vec_ptr, int64_t idx, double val) {
    if (!vec_ptr) return;
    double *v = (double *)vec_ptr;
    v[idx] = val;
}

// Get element at index
double ndb_vec_get(int64_t vec_ptr, int64_t idx) {
    if (!vec_ptr) return 0.0;
    double *v = (double *)vec_ptr;
    return v[idx];
}

// Free a vector
// internal-ref r7: forward declarations — the legacy untyped wrappers are defined
// BEFORE the *2 kernels below (cosine only worked by luck of definition order).
int64_t ndb_vec_cosine_sim2(int64_t a_ptr, int64_t is_str_a,
                            int64_t b_ptr, int64_t is_str_b);
int64_t ndb_vec_dot_product2(int64_t a_ptr, int64_t is_str_a,
                             int64_t b_ptr, int64_t is_str_b);
int64_t ndb_vec_euclidean_dist2(int64_t a_ptr, int64_t is_str_a,
                                int64_t b_ptr, int64_t is_str_b);

void ndb_vec_free(int64_t vec_ptr) {
    if (!vec_ptr) return;
    char *doubles_start = (char *)vec_ptr;
    free(doubles_start - sizeof(int64_t));
}

// ========================================
// SIMILARITY FUNCTIONS
// ========================================

// internal-ref: Auto-detect string literal arguments and parse them into vectors.
// If the pointer looks like a text literal (starts with '[' or '('), parse it.
// Otherwise treat it as an existing vector pointer.
// Returns the vector pointer (may be newly allocated — caller should NOT free
// since we cache the last parsed result for reuse across rows).
/* internal-ref r7: query-literal cache (full-content keyed). */
static int64_t s_last_parsed_query = 0;
static const char* s_last_query_str = NULL;
static int64_t s_last_query_len = 0;

/* internal-ref r7: Typed string resolution — ONLY called when the caller (executor
 * or explicit string context) has established the value IS a string. No
 * heuristic sniffing of unknown pointers (that caused ASAN heap-buffer-overflow
 * when a stored vector's first double byte happened to be '[' and strlen ran
 * past the 520-byte buffer).
 * Cache is full-content (len + memcmp): exec_eval_expr dups string literals
 * per row, so pointer-equality always missed and we re-parsed per row. */
static int64_t ndb_vec_resolve_string(int64_t ptr) {
    if (!ptr) return 0;
    if (ptr < 0x1000LL) return 0;                        // small ints
    if ((uint64_t)ptr >= 0x800000000000ULL) return 0;    // IEEE754 bits / kernel
    const char* s = (const char*)(intptr_t)ptr;
    while (*s == ' ' || *s == '\t') s++;
    if (*s != '[' && *s != '(') return 0;
    int64_t slen = 0;
    while (s[slen] != '\0') slen++;
    /* full-content cache hit? */
    if (s_last_parsed_query != 0 && s_last_query_str != NULL
        && s_last_query_len == slen
        && memcmp(s_last_query_str, s, (size_t)slen) == 0) {
        return s_last_parsed_query;
    }
    int64_t v = ndb_vec_parse_literal(s, slen);
    if (v != 0) {
        if (s_last_parsed_query != 0) ndb_vec_free(s_last_parsed_query);
        s_last_parsed_query = v;
        s_last_query_str = s;
        s_last_query_len = slen;
    }
    return v;
}

/* Validate a pure vector pointer: userspace range only. dim is read at
 * ptr-8 which is IN-BOUNDS for ndb_vec_alloc/parse_literal allocations. */
static int64_t ndb_vec_valid_ptr(int64_t ptr) {
    if (!ptr) return 0;
    if (ptr < 0x1000LL) return 0;
    if ((uint64_t)ptr >= 0x800000000000ULL) return 0;
    return 1;
}

// Cosine similarity: dot(a,b) / (|a| * |b|)
// Returns double as int64 raw bits (IEEE754)
// internal-ref: Auto-parses string literal arguments into vectors.
int64_t ndb_vec_cosine_sim2(int64_t a_ptr, int64_t is_str_a,
                            int64_t b_ptr, int64_t is_str_b) {
    if (is_str_a) a_ptr = ndb_vec_resolve_string(a_ptr);
    else if (!ndb_vec_valid_ptr(a_ptr)) return 0;
    if (is_str_b) b_ptr = ndb_vec_resolve_string(b_ptr);
    else if (!ndb_vec_valid_ptr(b_ptr)) return 0;
    if (!a_ptr || !b_ptr) return 0;
    double *a = (double *)a_ptr;
    double *b = (double *)b_ptr;
    int64_t dim_a = ndb_vec_dim(a_ptr);
    int64_t dim_b = ndb_vec_dim(b_ptr);
    int64_t dim = dim_a < dim_b ? dim_a : dim_b;

    double dot = 0.0, norm_a = 0.0, norm_b = 0.0;
    for (int64_t i = 0; i < dim; i++) {
        dot += a[i] * b[i];
        norm_a += a[i] * a[i];
        norm_b += b[i] * b[i];
    }

    double denom = sqrt(norm_a) * sqrt(norm_b);
    if (denom == 0.0) return 0;  // avoid div by zero

    double result = dot / denom;
    // Return as raw int64 bits
    int64_t bits;
    memcpy(&bits, &result, sizeof(int64_t));
    return bits;
}


/* Legacy untyped entry points. Kept for existing callers (FTS hybrid passes
 * REAL vector pointers — never strings — so these stay safe). */
int64_t ndb_vec_cosine_sim(int64_t a_ptr, int64_t b_ptr) {
    return ndb_vec_cosine_sim2(a_ptr, 0, b_ptr, 0);
}
int64_t ndb_vec_dot_product(int64_t a_ptr, int64_t b_ptr) {
    return ndb_vec_dot_product2(a_ptr, 0, b_ptr, 0);
}
int64_t ndb_vec_euclidean_dist(int64_t a_ptr, int64_t b_ptr) {
    return ndb_vec_euclidean_dist2(a_ptr, 0, b_ptr, 0);
}

// Dot product
// Returns double as int64 raw bits
// internal-ref: Auto-parses string literal arguments into vectors.
int64_t ndb_vec_dot_product2(int64_t a_ptr, int64_t is_str_a,
                            int64_t b_ptr, int64_t is_str_b) {
    if (is_str_a) a_ptr = ndb_vec_resolve_string(a_ptr);
    else if (!ndb_vec_valid_ptr(a_ptr)) return 0;
    if (is_str_b) b_ptr = ndb_vec_resolve_string(b_ptr);
    else if (!ndb_vec_valid_ptr(b_ptr)) return 0;
    if (!a_ptr || !b_ptr) return 0;
    double *a = (double *)a_ptr;
    double *b = (double *)b_ptr;
    int64_t dim_a = ndb_vec_dim(a_ptr);
    int64_t dim_b = ndb_vec_dim(b_ptr);
    int64_t dim = dim_a < dim_b ? dim_a : dim_b;

    double dot = 0.0;
    for (int64_t i = 0; i < dim; i++) {
        dot += a[i] * b[i];
    }

    int64_t bits;
    memcpy(&bits, &dot, sizeof(int64_t));
    return bits;
}

// Euclidean distance (L2)
// Returns double as int64 raw bits
// internal-ref: Auto-parses string literal arguments into vectors.
int64_t ndb_vec_euclidean_dist2(int64_t a_ptr, int64_t is_str_a,
                                int64_t b_ptr, int64_t is_str_b) {
    if (is_str_a) a_ptr = ndb_vec_resolve_string(a_ptr);
    else if (!ndb_vec_valid_ptr(a_ptr)) return 0;
    if (is_str_b) b_ptr = ndb_vec_resolve_string(b_ptr);
    else if (!ndb_vec_valid_ptr(b_ptr)) return 0;
    if (!a_ptr || !b_ptr) return 0;
    double *a = (double *)a_ptr;
    double *b = (double *)b_ptr;
    int64_t dim_a = ndb_vec_dim(a_ptr);
    int64_t dim_b = ndb_vec_dim(b_ptr);
    int64_t dim = dim_a < dim_b ? dim_a : dim_b;

    double sum_sq = 0.0;
    for (int64_t i = 0; i < dim; i++) {
        double diff = a[i] - b[i];
        sum_sq += diff * diff;
    }

    double dist = sqrt(sum_sq);
    int64_t bits;
    memcpy(&bits, &dist, sizeof(int64_t));
    return bits;
}

// ========================================
// VECTOR PARSING FROM SQL LITERAL
// ========================================

// Parse a vector from a text literal like "[0.1,0.2,0.3]"
// Returns pointer to allocated vector, or 0 on failure.
// Format: [v1,v2,...,vN] or (v1,v2,...,vN)
int64_t ndb_vec_parse_literal(const char *text, int64_t text_len) {
    if (!text || text_len < 3) return 0;

    // Skip leading whitespace
    int64_t start = 0;
    while (start < text_len && (text[start] == ' ' || text[start] == '\t')) start++;

    if (start >= text_len) return 0;

    // Must start with [ or (
    char open_bracket = text[start];
    if (open_bracket != '[' && open_bracket != '(') return 0;

    // Count commas to estimate dimension
    int64_t dim = 1;
    int64_t depth = 0;
    for (int64_t i = start; i < text_len; i++) {
        if (text[i] == '[' || text[i] == '(') depth++;
        if (text[i] == ']' || text[i] == ')') depth--;
        if (text[i] == ',' && depth == 1) dim++;
    }

    if (dim > 10000 || dim < 1) return 0;

    // Allocate vector
    int64_t vec_ptr = ndb_vec_alloc(dim);
    if (!vec_ptr) return 0;

    // Parse values
    int64_t idx = 0;
    int64_t i = start + 1;  // skip opening bracket
    while (i < text_len && idx < dim) {
        // Skip whitespace
        while (i < text_len && (text[i] == ' ' || text[i] == '\t' || text[i] == ',')) i++;
        if (i >= text_len) break;
        if (text[i] == ']' || text[i] == ')') break;

        // Parse double
        char *endptr;
        double val = strtod(text + i, &endptr);
        if (endptr == text + i) {
            // Failed to parse
            i++;
            continue;
        }
        ndb_vec_set(vec_ptr, idx, val);
        idx++;
        i = (int64_t)(endptr - text);
    }

    return vec_ptr;
}

// ========================================
// VECTOR TO TEXT (for SELECT output)
// ========================================

// Format a vector as text: "[0.100000,0.200000,0.300000]"
// Writes into buf, returns actual length written.
// buf must be at least dim * 16 + 4 bytes.
int64_t ndb_vec_to_text(int64_t vec_ptr, char *buf, int64_t buf_len) {
    if (!vec_ptr || !buf || buf_len < 4) return 0;

    int64_t dim = ndb_vec_dim(vec_ptr);
    int64_t pos = 0;

    buf[pos++] = '[';

    for (int64_t i = 0; i < dim; i++) {
        if (i > 0) {
            if (pos >= buf_len - 1) break;
            buf[pos++] = ',';
        }
        double val = ndb_vec_get(vec_ptr, i);
        // Use snprintf for reliable double formatting
        int written = snprintf(buf + pos, buf_len - pos - 2, "%.6f", val);
        if (written < 0) break;
        pos += written;
    }

    if (pos < buf_len - 1) {
        buf[pos++] = ']';
    }
    buf[pos] = '\0';
    return pos;
}

// Get vector magnitude (L2 norm) as raw bits
int64_t ndb_vec_magnitude(int64_t vec_ptr) {
    if (!vec_ptr) return 0;
    double *v = (double *)vec_ptr;
    int64_t dim = ndb_vec_dim(vec_ptr);

    double sum_sq = 0.0;
    for (int64_t i = 0; i < dim; i++) {
        sum_sq += v[i] * v[i];
    }
    double mag = sqrt(sum_sq);

    int64_t bits;
    memcpy(&bits, &mag, sizeof(int64_t));
    return bits;
}

// ========================================
// internal-ref r7: KNN TOP-K FAST PATH (SQL ORDER BY similarity LIMIT k)
// ========================================
// SqlRow layout (noodledb_sql.nc): rowid@0, data@8, num_cols@16, next@24,
// xmin@32, xmax@40, prev_version@48. SqlTable (72B): first_row@40.
// MVCC visibility via ndb_mvcc_is_visible (same rule as executor scans).

extern int64_t ndb_mvcc_is_visible(int64_t row, int64_t snapshot_id);

#define NDB_ROW_DATA_OFF   8
#define NDB_ROW_NEXT_OFF   24
#define NDB_TABLE_FIRST_ROW_OFF 40

typedef struct {
    double score;
    int64_t row;
} KnnEntry;

/* internal-ref r7: qsort comparator — ascending by score (row as tie-break for
 * determinism, matching the old insertion sort's stable behaviour on the
 * pre-sorted heap input). */
static int knn_entry_cmp(const void* a, const void* b) {
    const KnnEntry* ea = (const KnnEntry*)a;
    const KnnEntry* eb = (const KnnEntry*)b;
    if (ea->score < eb->score) return -1;
    if (ea->score > eb->score) return 1;
    if (ea->row < eb->row) return -1;
    if (ea->row > eb->row) return 1;
    return 0;
}

/* Scan the row list, compute cosine similarity of column `vec_col` against
 * the (already parsed) query vector, keep the k best rows in a bounded
 * min-heap. Returns number of entries written to out_rows (ascending by
 * score is NOT guaranteed; caller sorts k entries). Scores are written as
 * IEEE754 bits to out_scores (aligned with out_rows). */
int64_t ndb_knn_topk_c(int64_t table_ptr, int64_t vec_col, int64_t q_ptr,
                       int64_t k, int64_t snapshot_id,
                       int64_t* out_rows, double* out_scores) {
    if (!table_ptr || !q_ptr || k <= 0) return 0;

    const double* q = (const double*)(intptr_t)q_ptr;
    int64_t qdim = ndb_vec_dim(q_ptr);
    if (qdim <= 0) return 0;
    double qnorm = 0.0;
    for (int64_t i = 0; i < qdim; i++) qnorm += q[i] * q[i];
    qnorm = sqrt(qnorm);
    if (qnorm == 0.0) return 0;

    /* bounded min-heap of size k */
    KnnEntry* heap = (KnnEntry*)malloc((size_t)k * sizeof(KnnEntry));
    if (!heap) return 0;
    int64_t hn = 0;

    int64_t row = *(int64_t*)((char*)(intptr_t)table_ptr + NDB_TABLE_FIRST_ROW_OFF);
    int64_t ncand = 0;

    while (row) {
        if (ndb_mvcc_is_visible(row, snapshot_id)) {
            int64_t data = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_DATA_OFF);
            int64_t vptr = *(int64_t*)((char*)(intptr_t)data + vec_col * 8);
            /* Canonical-userspace plausibility (see ndb_vec_auto_resolve):
             * [0x1000, 2^47) — covers nano zone AND mmap'd large vectors. */
            int plausible = (vptr >= 0x1000LL && (uint64_t)vptr < 0x800000000000ULL);
            if (plausible) {
                const double* v = (const double*)(intptr_t)vptr;
                int64_t dim = ndb_vec_dim(vptr);
                int64_t n = dim < qdim ? dim : qdim;
                double dot = 0.0, vn = 0.0;
                for (int64_t i = 0; i < n; i++) {
                    dot += v[i] * q[i];
                    vn += v[i] * v[i];
                }
                if (vn > 0.0) {
                    double score = dot / (sqrt(vn) * qnorm);
                    if (hn < k) {
                        /* heap not full: insert */
                        int64_t i = hn++;
                        heap[i].score = score;
                        heap[i].row = row;
                        while (i > 0) {
                            int64_t p = (i - 1) / 2;
                            if (heap[p].score <= heap[i].score) break;
                            KnnEntry t = heap[p]; heap[p] = heap[i]; heap[i] = t;
                            i = p;
                        }
                    } else if (score > heap[0].score) {
                        /* replace the worst */
                        heap[0].score = score;
                        heap[0].row = row;
                        int64_t i = 0;
                        for (;;) {
                            int64_t l = 2 * i + 1, r = l + 1, m = i;
                            if (l < hn && heap[l].score < heap[m].score) m = l;
                            if (r < hn && heap[r].score < heap[m].score) m = r;
                            if (m == i) break;
                            KnnEntry t = heap[m]; heap[m] = heap[i]; heap[i] = t;
                            i = m;
                        }
                    }
                    ncand++;
                }
            }
        }
        row = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
    }

    /* ascending sort of the k entries. Insertion sort for small k (branch-
     * friendly); qsort above threshold — insertion sort on k=5000 was O(k^2)
     * = 25M ops and dominated the whole scan (internal-ref r7 regression). */
    if (hn > 64) {
        /* sort heap-array by score using qsort on a temporary index-free
         * approach: qsort the KnnEntry array directly */
        int64_t tmpn = hn; /* capture for comparator via global (qsort_r not
                            * portable across our targets; scores+rows travel
                            * together in KnnEntry so plain qsort works) */
        (void)tmpn;
        qsort(heap, (size_t)hn, sizeof(KnnEntry), knn_entry_cmp);
    } else {
        for (int64_t i = 1; i < hn; i++) {
            KnnEntry key = heap[i];
            int64_t j = i - 1;
            while (j >= 0 && heap[j].score > key.score) {
                heap[j + 1] = heap[j];
                j--;
            }
            heap[j + 1] = key;
        }
    }

    for (int64_t i = 0; i < hn; i++) {
        out_rows[i] = heap[i].row;
        out_scores[i] = heap[i].score;
    }
    int64_t result = hn;
    free(heap);
    return result;
}


