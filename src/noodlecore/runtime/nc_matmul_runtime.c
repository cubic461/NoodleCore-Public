/*
 * nc_matmul_runtime.c — Optimized matrix multiply runtime for NoodleCore.
 *
 * Provides cache-blocked matmul that clang -O3 -march=native auto-vectorizes.
 *
 * Key optimizations:
 * - Loop order i-k-j (inner j-loop is vectorizable without fast-math)
 * - Cache blocking with L2-tuned block sizes
 * - restrict pointers for alias analysis
 * - #pragma clang loop vectorize(enable) hints
 *
 * Copyright (c) 2026 Michael van Erp. All rights reserved.
 */

#include <string.h>
#include <stddef.h>

#define NC_MIN(a,b) ((a)<(b)?(a):(b))
#ifndef NC_RESTRICT
#define NC_RESTRICT restrict
#endif

/*
 * nc_matmul_f32 — Tiled matrix multiply: C[M,N] = A[M,K] * B[K,N]
 *
 * Loop order: for i, for kk (blocked k), for j (vectorized inner loop)
 *
 * The inner j-loop accesses contiguous C[i*N+j] and B[kk*N+j] —
 * stride-1 access that clang vectorizes to AVX-512 FMA without fast-math.
 */
void nc_matmul_f32(
    const float *NC_RESTRICT A,
    const float *NC_RESTRICT B,
    float *NC_RESTRICT C,
    int M, int K, int N
) {
    /* Clear C */
    memset(C, 0, (size_t)M * N * sizeof(float));

    /*
     * Cache-blocked matmul with i-k-j loop order.
     *
     * The inner j-loop is a SAXPY (A*X+Y) that clang vectorizes to
     * AVX-512 FMA with vectorization width 8, interleave 4.
     *
     * Block sizes tuned for bouwmachine Pro Xeon W-2150B (192KB L2 per core):
     *   BI=32 rows × BK=256 elements = 32KB A block + 256KB B block
     *   fits in L2 with room for C cache lines.
     *
     * For small matrices (< 256×256), blocking overhead is not worth it,
     * so we skip blocking when M*K*N < 16M.
     */
    if (M * K * N < 16 * 1024 * 1024) {
        /* No blocking needed for small matrices */
        for (int i = 0; i < M; i++) {
            const float *NC_RESTRICT a_row = A + (size_t)i * K;
            float *NC_RESTRICT c_row = C + (size_t)i * N;
            for (int k = 0; k < K; k++) {
                float a_val = a_row[k];
                const float *NC_RESTRICT b_row = B + (size_t)k * N;
                #pragma clang loop vectorize(enable) interleave(enable)
                for (int j = 0; j < N; j++) {
                    c_row[j] += a_val * b_row[j];
                }
            }
        }
    } else {
        /* Cache-blocked version for large matrices */
        const int BI = 32;
        const int BK = 256;

        for (int ii = 0; ii < M; ii += BI) {
            int i_end = NC_MIN(ii + BI, M);
            for (int kk = 0; kk < K; kk += BK) {
                int k_end = NC_MIN(kk + BK, K);
                for (int i = ii; i < i_end; i++) {
                    const float *NC_RESTRICT a_row = A + (size_t)i * K;
                    float *NC_RESTRICT c_row = C + (size_t)i * N;
                    for (int k = kk; k < k_end; k++) {
                        float a_val = a_row[k];
                        const float *NC_RESTRICT b_row = B + (size_t)k * N;
                        #pragma clang loop vectorize(enable) interleave(enable)
                        for (int j = 0; j < N; j++) {
                            c_row[j] += a_val * b_row[j];
                        }
                    }
                }
            }
        }
    }
}

/*
 * nc_matmul_naive_f32 — Simple triple-loop matmul (for verification).
 */
void nc_matmul_naive_f32(
    const float *A,
    const float *B,
    float *C,
    int M, int K, int N
) {
    memset(C, 0, (size_t)M * N * sizeof(float));
    for (int i = 0; i < M; i++)
        for (int k = 0; k < K; k++) {
            float a_val = A[(size_t)i * K + k];
            for (int j = 0; j < N; j++)
                C[(size_t)i * N + j] += a_val * B[(size_t)k * N + j];
        }
}

/*
 * nc_matvec_f32 — Matrix-vector multiply: y[M] = A[M,K] * x[K]
 * LLM inference GEMV pattern. clang -O3 unrolls and vectorizes the K loop.
 */
void nc_matvec_f32(
    const float *NC_RESTRICT A,
    const float *NC_RESTRICT x,
    float *NC_RESTRICT y,
    int M, int K
) {
    for (int i = 0; i < M; i++) {
        float sum = 0.0f;
        const float *NC_RESTRICT row = A + (size_t)i * K;

        /* Manual unrolling helps clang vectorize even without fast-math */
        #pragma clang loop vectorize(enable) interleave(enable)
        for (int k = 0; k < K; k++) {
            sum += row[k] * x[k];
        }
        y[i] = sum;
    }
}
