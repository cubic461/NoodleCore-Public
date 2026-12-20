// noodledb_tensor.c -- NoodleDB TENSOR type C runtime (internal-ref)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Tensor storage: N-dimensional double array with shape metadata.
// Layout (single malloc):
//   [ndim (int64)] [d0 (int64)] [d1 (int64)] ... [dN-1 (int64)] [values...]
// The int64 stored in the NDB row slot points to the START of the whole
// buffer (self-describing header; unlike VECTOR which points past metadata).
//
// Literal format (SQL string literal), nested brackets, depth = ndim:
//   '[[1,2],[3,4]]'         -> 2x2 tensor
//   '[[[1],[2]],[[3],[4]]]' -> 2x2x1 tensor
//   '[1,2,3]'               -> 1-D tensor (consistent w/ VECTOR)

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>

#define NDB_TENSOR_MAX_DIMS 8
#define NDB_TENSOR_MAX_ELEMS (8 * 1024 * 1024)  // 8M doubles = 64MB max

// ========================================
// ALLOCATION / ACCESS
// ========================================

// Allocate a tensor with the given shape. Returns buffer start pointer.
int64_t ndb_tensor_alloc(int64_t ndim, const int64_t* dims) {
    if (!dims || ndim <= 0 || ndim > NDB_TENSOR_MAX_DIMS) return 0;
    int64_t total = 1;
    for (int64_t i = 0; i < ndim; i++) {
        if (dims[i] <= 0) return 0;
        total *= dims[i];
        if (total > NDB_TENSOR_MAX_ELEMS) return 0;
    }
    size_t bytes = sizeof(int64_t) * (size_t)(1 + ndim) + (size_t)total * sizeof(double);
    char* buf = (char*)malloc(bytes);
    if (!buf) return 0;
    memset(buf, 0, bytes);
    int64_t* meta = (int64_t*)buf;
    meta[0] = ndim;
    for (int64_t i = 0; i < ndim; i++) meta[1 + i] = dims[i];
    return (int64_t)(intptr_t)buf;
}

// Number of dimensions
int64_t ndb_tensor_ndim(int64_t t) {
    if (!t) return 0;
    return *(int64_t*)(intptr_t)t;
}

// Shape[axis]
int64_t ndb_tensor_shape(int64_t t, int64_t axis) {
    if (!t) return 0;
    int64_t ndim = *(int64_t*)(intptr_t)t;
    if (axis < 0 || axis >= ndim) return 0;
    return ((int64_t*)(intptr_t)t)[1 + axis];
}

// Total element count = product(shape)
int64_t ndb_tensor_numel(int64_t t) {
    if (!t) return 0;
    int64_t* meta = (int64_t*)(intptr_t)t;
    int64_t ndim = meta[0];
    int64_t total = 1;
    for (int64_t i = 0; i < ndim; i++) total *= meta[1 + i];
    return total;
}

// Pointer to the doubles (after the metadata header)
static double* ndb_tensor_values(int64_t t) {
    int64_t ndim = *(int64_t*)(intptr_t)t;
    return (double*)((char*)(intptr_t)t + sizeof(int64_t) * (size_t)(1 + ndim));
}

// IEEE754 double bits <-> int64 type-punning (defined early: get/set use it)
static int64_t ndb_bits_from_double(double d) {
    int64_t bits;
    memcpy(&bits, &d, sizeof(int64_t));
    return bits;
}

// Row-major flat index from (i,j,k); addressing beyond 3D uses i as flat.
static int64_t ndb_tensor_flat_index(int64_t t, int64_t i, int64_t j, int64_t k) {
    int64_t* meta = (int64_t*)(intptr_t)t;
    int64_t ndim = meta[0];
    if (ndim == 1) return i;
    if (ndim == 2) return i * meta[2] + j;
    if (ndim >= 3) return (i * meta[2] + j) * meta[3] + k;
    return 0;
}

// Get one element — returns IEEE754 double bits in int64 (NC ABI:
// nc_to_c emits every extern as int64_t, so doubles travel as bits;
// same convention as ndb_vec_magnitude).
int64_t ndb_tensor_get(int64_t t, int64_t i, int64_t j, int64_t k) {
    if (!t) return 0;
    int64_t flat = ndb_tensor_flat_index(t, i, j, k);
    int64_t n = ndb_tensor_numel(t);
    if (flat < 0 || flat >= n) return 0;
    return ndb_bits_from_double(ndb_tensor_values(t)[flat]);
}

// Set one element — v is IEEE754 double bits in int64.
void ndb_tensor_set(int64_t t, int64_t i, int64_t j, int64_t k, int64_t v_bits) {
    if (!t) return;
    double v; memcpy(&v, &v_bits, sizeof(double));
    int64_t flat = ndb_tensor_flat_index(t, i, j, k);
    int64_t n = ndb_tensor_numel(t);
    if (flat < 0 || flat >= n) return;
    ndb_tensor_values(t)[flat] = v;
}

// Get by flat index — returns IEEE754 double bits.
int64_t ndb_tensor_get_flat(int64_t t, int64_t flat) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    if (flat < 0 || flat >= n) return 0;
    return ndb_bits_from_double(ndb_tensor_values(t)[flat]);
}

// Set by flat index — v is IEEE754 double bits.
void ndb_tensor_set_flat(int64_t t, int64_t flat, int64_t v_bits) {
    if (!t) return;
    double v; memcpy(&v, &v_bits, sizeof(double));
    int64_t n = ndb_tensor_numel(t);
    if (flat < 0 || flat >= n) return;
    ndb_tensor_values(t)[flat] = v;
}

void ndb_tensor_free(int64_t t) {
    if (!t) return;
    free((void*)(intptr_t)t);
}

// ========================================
// PARSING FROM SQL LITERAL
// ========================================
//
// Shape detection: per-axis extent measured from the FIRST sub-list at each
// depth ("first-child chain"). Homogeneous shape assumed; ragged input is
// rejected by the product==leaf_count consistency check.
//   dims[axis] = number of direct children of the first list at depth axis+1.
//   - inside_first[d] = 1 while the current list at depth d is reached via
//     first-child links from the root; only then do its children count.
//   - a ',' does not count anything; the NEXT element ('[' or number) counts
//     itself exactly once (fixes the old ','-pre-count + self-count double bug
//     where '[[1,2],[3,4]]' produced dims [3,6]).
// Examples:
//   '[1,2,3]'           -> dims [3]
//   '[[1,2],[3,4]]'     -> dims [2,2]
//   '[[[1],[2]],[[3]]]' -> dims [2,2,1]
//   '[[1,2],[3]]'       -> product 4 != 3 leaves -> rejected

int64_t ndb_tensor_parse_literal(const char* text, int64_t text_len) {
    if (!text || text_len < 3) return 0;
    int64_t start = 0;
    while (start < text_len && (text[start] == ' ' || text[start] == '\t')) start++;
    if (start >= text_len) return 0;
    if (text[start] != '[') return 0;

    // Max nesting depth = candidate ndim
    int64_t depth = 0, max_depth = 0;
    for (int64_t i = start; i < text_len; i++) {
        if (text[i] == '[') {
            depth++;
            if (depth > max_depth) max_depth = depth;
        } else if (text[i] == ']') {
            depth--;
        }
    }
    if (max_depth < 1 || max_depth > NDB_TENSOR_MAX_DIMS) return 0;

    // Single walk: dims from the first-child chain, leaf_count for validation
    int64_t dims[NDB_TENSOR_MAX_DIMS];
    memset(dims, 0, sizeof(dims));
    int64_t inside_first[NDB_TENSOR_MAX_DIMS + 1];  // index by depth 1..MAX_DIMS
    int64_t child_seen[NDB_TENSOR_MAX_DIMS + 1];    // children started in current list at depth
    memset(inside_first, 0, sizeof(inside_first));
    memset(child_seen, 0, sizeof(child_seen));
    depth = 0;
    int64_t expect_element = 1;   // true right after '[' or ','
    int64_t leaf_count = 0;
    for (int64_t i = start; i < text_len; i++) {
        char c = text[i];
        if (c == '[') {
            depth++;
            if (depth == 1) {
                inside_first[1] = 1;
            } else {
                int64_t is_first = (child_seen[depth - 1] == 0) ? 1 : 0;
                inside_first[depth] = (inside_first[depth - 1] && is_first) ? 1 : 0;
                if (expect_element) {
                    // sub-list child of the list at depth-1 -> axis depth-2
                    if (inside_first[depth - 1]) dims[depth - 2]++;
                    child_seen[depth - 1]++;
                }
            }
            child_seen[depth] = 0;
            expect_element = 1;
        } else if (c == ']') {
            depth--;
            expect_element = 0;
        } else if (c == ',') {
            expect_element = 1;
        } else if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
            // whitespace: keep state
        } else {
            // number char — leaf child of the current list
            if (expect_element && depth >= 1) {
                if (inside_first[depth]) dims[depth - 1]++;
                child_seen[depth]++;
                leaf_count++;
            }
            expect_element = 0;
        }
    }

    // ndim = nesting depth; validate: every axis measured, product == leaves
    int64_t ndim = max_depth;
    int64_t prod = 1;
    for (int64_t d = 0; d < ndim; d++) {
        if (dims[d] <= 0) return 0;   // axis never measured (e.g. '[[1,2],3]')
        prod *= dims[d];
    }
    if (prod != leaf_count || leaf_count == 0) return 0;  // ragged/inconsistent

    int64_t t = ndb_tensor_alloc(ndim, dims);
    if (!t) return 0;

    // Fill values in row-major order (same walk, strtod on leaves)
    double* vals = ndb_tensor_values(t);
    int64_t n = ndb_tensor_numel(t);
    int64_t vi = 0;
    int64_t i = start;
    while (i < text_len) {
        char c = text[i];
        if (c == '[' || c == ']' || c == ',' || c == ' ' || c == '\t'
            || c == '\n' || c == '\r') {
            i++;
        } else {
            char* endptr = NULL;
            double v = strtod(text + i, &endptr);
            if (endptr == text + i) { i++; continue; }
            if (vi < n) vals[vi++] = v;
            i = (int64_t)(endptr - text);
        }
    }
    // Fewer values parsed than expected -> rest stay 0 (memset)
    return t;
}

// ========================================
// TENSOR -> TEXT (SELECT output)
// ========================================

// Format: nested brackets, %.6f values (same as VECTOR).
// Writes into buf (caller provides), returns bytes written.
int64_t ndb_tensor_to_text(int64_t t, char* buf, int64_t buf_len) {
    if (!t || !buf || buf_len < 4) return 0;
    int64_t* meta = (int64_t*)(intptr_t)t;
    int64_t ndim = meta[0];
    int64_t n = ndb_tensor_numel(t);
    const double* v = ndb_tensor_values(t);

    int64_t pos = 0;
    for (int64_t d = 0; d < ndim; d++) {
        if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
        buf[pos++] = '[';
    }
    for (int64_t e = 0; e < n; e++) {
        if (e > 0) {
            // internal-ref fix: brackets to close between elements e-1 and e =
            // number of trailing zero digits of e in row-major mixed radix
            // (deepest axes that rolled over). The OUTERMOST bracket (axis 0)
            // never closes mid-stream. Old code closed down to axis 0,
            // emitting "]], [[" instead of "], [" for 2D — round-trip broke.
            int64_t close_count = 0;
            int64_t stride = 1;
            for (int64_t d = ndim - 1; d >= 1; d--) {
                stride *= meta[1 + d];
                if (stride > 0 && (e % stride) == 0) close_count++;
                else break;
            }
            for (int64_t i = 0; i < close_count; i++) {
                if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
                buf[pos++] = ']';
            }
            if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
            buf[pos++] = ',';
            for (int64_t i = 0; i < close_count; i++) {
                if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
                buf[pos++] = '[';
            }
        }
        int written = snprintf(buf + pos, (size_t)(buf_len - pos - 1), "%.6f", v[e]);
        if (written < 0) break;
        pos += written;
    }
    for (int64_t d = 0; d < ndim; d++) {
        if (pos >= buf_len - 1) break;
        buf[pos++] = ']';
    }
    buf[pos] = '\0';
    return pos;
}

// ========================================
// TENSOR OPS (return IEEE754 double bits as int64, or new tensor ptr)
// ========================================

// Sum of all elements
int64_t ndb_tensor_sum(int64_t t) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    const double* v = ndb_tensor_values(t);
    double s = 0.0;
    for (int64_t i = 0; i < n; i++) s += v[i];
    return ndb_bits_from_double(s);
}

// Mean of all elements
int64_t ndb_tensor_mean(int64_t t) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    if (n == 0) return 0;
    const double* v = ndb_tensor_values(t);
    double s = 0.0;
    for (int64_t i = 0; i < n; i++) s += v[i];
    return ndb_bits_from_double(s / (double)n);
}

// Frobenius norm
int64_t ndb_tensor_norm(int64_t t) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    const double* v = ndb_tensor_values(t);
    double s = 0.0;
    for (int64_t i = 0; i < n; i++) s += v[i] * v[i];
    return ndb_bits_from_double(sqrt(s));
}

// L1 norm (sum of absolute values)
int64_t ndb_tensor_abs_sum(int64_t t) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    const double* v = ndb_tensor_values(t);
    double s = 0.0;
    for (int64_t i = 0; i < n; i++) s += fabs(v[i]);
    return ndb_bits_from_double(s);
}

// Max element
int64_t ndb_tensor_max(int64_t t) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    if (n == 0) return 0;
    const double* v = ndb_tensor_values(t);
    double m = v[0];
    for (int64_t i = 1; i < n; i++) if (v[i] > m) m = v[i];
    return ndb_bits_from_double(m);
}

// Min element
int64_t ndb_tensor_min(int64_t t) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    if (n == 0) return 0;
    const double* v = ndb_tensor_values(t);
    double m = v[0];
    for (int64_t i = 1; i < n; i++) if (v[i] < m) m = v[i];
    return ndb_bits_from_double(m);
}

// Shape check helper: same ndim + same extents
static int ndb_tensor_same_shape(int64_t a, int64_t b) {
    int64_t* ma = (int64_t*)(intptr_t)a;
    int64_t* mb = (int64_t*)(intptr_t)b;
    if (ma[0] != mb[0]) return 0;
    for (int64_t d = 0; d < ma[0]; d++) {
        if (ma[1 + d] != mb[1 + d]) return 0;
    }
    return 1;
}

// Element-wise add (same shape required). Returns new tensor.
int64_t ndb_tensor_add(int64_t a, int64_t b) {
    if (!a || !b) return 0;
    if (!ndb_tensor_same_shape(a, b)) return 0;
    int64_t* ma = (int64_t*)(intptr_t)a;
    int64_t n = ndb_tensor_numel(a);
    int64_t t = ndb_tensor_alloc(ma[0], ma + 1);
    if (!t) return 0;
    const double* va = ndb_tensor_values(a);
    const double* vb = ndb_tensor_values(b);
    double* vt = ndb_tensor_values(t);
    for (int64_t i = 0; i < n; i++) vt[i] = va[i] + vb[i];
    return t;
}

// Element-wise subtract (a - b). Returns new tensor.
int64_t ndb_tensor_sub(int64_t a, int64_t b) {
    if (!a || !b) return 0;
    if (!ndb_tensor_same_shape(a, b)) return 0;
    int64_t* ma = (int64_t*)(intptr_t)a;
    int64_t n = ndb_tensor_numel(a);
    int64_t t = ndb_tensor_alloc(ma[0], ma + 1);
    if (!t) return 0;
    const double* va = ndb_tensor_values(a);
    const double* vb = ndb_tensor_values(b);
    double* vt = ndb_tensor_values(t);
    for (int64_t i = 0; i < n; i++) vt[i] = va[i] - vb[i];
    return t;
}

// Scalar multiply: out = t * s. s is IEEE754 double bits. Returns new tensor.
int64_t ndb_tensor_scale(int64_t t, int64_t s_bits) {
    if (!t) return 0;
    double s; memcpy(&s, &s_bits, sizeof(double));
    int64_t* meta = (int64_t*)(intptr_t)t;
    int64_t ndim = meta[0];
    int64_t out = ndb_tensor_alloc(ndim, meta + 1);
    if (!out) return 0;
    int64_t n = ndb_tensor_numel(t);
    const double* v = ndb_tensor_values(t);
    double* vo = ndb_tensor_values(out);
    for (int64_t i = 0; i < n; i++) vo[i] = v[i] * s;
    return out;
}

// Dot product over flat values (shape-agnostic inner product)
int64_t ndb_tensor_dot(int64_t a, int64_t b) {
    if (!a || !b) return 0;
    int64_t na = ndb_tensor_numel(a);
    int64_t nb = ndb_tensor_numel(b);
    int64_t n = na < nb ? na : nb;
    const double* va = ndb_tensor_values(a);
    const double* vb = ndb_tensor_values(b);
    double s = 0.0;
    for (int64_t i = 0; i < n; i++) s += va[i] * vb[i];
    return ndb_bits_from_double(s);
}

// 2-D matrix multiply (a: MxK, b: KxN). Returns MxN tensor or 0.
int64_t ndb_tensor_matmul(int64_t a, int64_t b) {
    if (!a || !b) return 0;
    int64_t* ma = (int64_t*)(intptr_t)a;
    int64_t* mb = (int64_t*)(intptr_t)b;
    if (ma[0] != 2 || mb[0] != 2) return 0;
    int64_t M = ma[1], K = ma[2], K2 = mb[1], N = mb[2];
    if (K != K2) return 0;
    int64_t dims[2] = {M, N};
    int64_t out = ndb_tensor_alloc(2, dims);
    if (!out) return 0;
    const double* va = ndb_tensor_values(a);
    const double* vb = ndb_tensor_values(b);
    double* vo = ndb_tensor_values(out);
    for (int64_t i = 0; i < M; i++) {
        for (int64_t j = 0; j < N; j++) {
            double acc = 0.0;
            for (int64_t kk = 0; kk < K; kk++) {
                acc += va[i * K + kk] * vb[kk * N + j];
            }
            vo[i * N + j] = acc;
        }
    }
    return out;
}

// Reshape: same values, new shape (product must match). Returns new tensor.
int64_t ndb_tensor_reshape(int64_t t, int64_t new_ndim, const int64_t* new_dims) {
    if (!t || !new_dims) return 0;
    int64_t old_n = ndb_tensor_numel(t);
    int64_t new_n = 1;
    for (int64_t i = 0; i < new_ndim; i++) {
        if (new_dims[i] <= 0) return 0;
        new_n *= new_dims[i];
    }
    if (old_n != new_n) return 0;
    int64_t out = ndb_tensor_alloc(new_ndim, new_dims);
    if (!out) return 0;
    memcpy(ndb_tensor_values(out), ndb_tensor_values(t), (size_t)old_n * sizeof(double));
    return out;
}

// Flatten to 1-D (returns new tensor)
int64_t ndb_tensor_flatten(int64_t t) {
    if (!t) return 0;
    int64_t n = ndb_tensor_numel(t);
    int64_t dims[1] = {n};
    int64_t out = ndb_tensor_alloc(1, dims);
    if (!out) return 0;
    memcpy(ndb_tensor_values(out), ndb_tensor_values(t), (size_t)n * sizeof(double));
    return out;
}

// Cosine similarity over flattened values (tensor vs tensor)
int64_t ndb_tensor_cosine(int64_t a, int64_t b) {
    if (!a || !b) return 0;
    int64_t na = ndb_tensor_numel(a);
    int64_t nb = ndb_tensor_numel(b);
    int64_t n = na < nb ? na : nb;
    const double* va = ndb_tensor_values(a);
    const double* vb = ndb_tensor_values(b);
    double dot = 0.0, na2 = 0.0, nb2 = 0.0;
    for (int64_t i = 0; i < n; i++) {
        dot += va[i] * vb[i];
        na2 += va[i] * va[i];
        nb2 += vb[i] * vb[i];
    }
    double denom = sqrt(na2) * sqrt(nb2);
    if (denom == 0.0) return 0;
    return ndb_bits_from_double(dot / denom);
}
