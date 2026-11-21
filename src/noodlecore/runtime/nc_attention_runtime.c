/*
 * nc_attention_runtime.c — Fused attention kernels for NoodleCore.
 *
 * Implements Flash Attention: fuses QK^T scaling, softmax, and V aggregation
 * into tiled passes to minimize memory bandwidth usage.
 *
 * Standard attention (unfused):
 *   S = Q @ K^T          [seq_q x seq_kv]   — materialized
 *   P = softmax(S / sqrt(d)) [seq_q x seq_kv]   — materialized
 *   O = P @ V            [seq_q x d]         — materialized
 *   Total memory: O(n^2) for S and P
 *
 * Flash Attention (fused):
 *   Iterates over blocks of K,V, computes partial softmax online,
 *   never materializes full S or P. Memory: O(n) working set.
 *
 * Copyright (c) 2026 Michael van Erp. All rights reserved.
 */

#include <math.h>
#include <string.h>
#include <stddef.h>
#include <stdlib.h>

#ifndef NC_RESTRICT
#define NC_RESTRICT restrict
#endif

/* ============================================================
 * Naive (unfused) attention — reference implementation
 * ============================================================
 *
 * O = softmax(Q @ K^T / sqrt(d)) @ V
 *
 * Q: [seq_q, d]
 * K: [seq_kv, d]
 * V: [seq_kv, d]
 * O: [seq_q, d]
 */

void nc_attn_naive_f32(
    const float *NC_RESTRICT Q,
    const float *NC_RESTRICT K,
    const float *NC_RESTRICT V,
    float *NC_RESTRICT O,
    int seq_q, int seq_kv, int d
) {
    float scale = 1.0f / sqrtf((float)d);

    /* Allocate score matrix S [seq_q, seq_kv] */
    float *S = (float *)malloc((size_t)seq_q * seq_kv * sizeof(float));

    /* Step 1: S = Q @ K^T * scale */
    for (int i = 0; i < seq_q; i++) {
        const float *q_row = Q + (size_t)i * d;
        for (int j = 0; j < seq_kv; j++) {
            const float *k_row = K + (size_t)j * d;
            float dot = 0.0f;
            #pragma clang loop vectorize(enable) interleave(enable)
            for (int kk = 0; kk < d; kk++)
                dot += q_row[kk] * k_row[kk];
            S[(size_t)i * seq_kv + j] = dot * scale;
        }
    }

    /* Step 2: P = softmax(S) row-wise */
    for (int i = 0; i < seq_q; i++) {
        float *s_row = S + (size_t)i * seq_kv;
        float max_val = s_row[0];
        for (int j = 1; j < seq_kv; j++)
            if (s_row[j] > max_val) max_val = s_row[j];

        float sum = 0.0f;
        for (int j = 0; j < seq_kv; j++) {
            s_row[j] = expf(s_row[j] - max_val);
            sum += s_row[j];
        }
        float inv_sum = 1.0f / sum;
        for (int j = 0; j < seq_kv; j++)
            s_row[j] *= inv_sum;
    }

    /* Step 3: O = P @ V */
    for (int i = 0; i < seq_q; i++) {
        const float *p_row = S + (size_t)i * seq_kv;
        float *o_row = O + (size_t)i * d;
        for (int kk = 0; kk < d; kk++)
            o_row[kk] = 0.0f;
        for (int j = 0; j < seq_kv; j++) {
            float p_val = p_row[j];
            const float *v_row = V + (size_t)j * d;
            #pragma clang loop vectorize(enable) interleave(enable)
            for (int kk = 0; kk < d; kk++)
                o_row[kk] += p_val * v_row[kk];
        }
    }

    free(S);
}

/* ============================================================
 * Flash Attention (fused) — tiled, no S/P materialization
 * ============================================================
 *
 * For each query row i:
 *   - Maintain running max m and running sum l
 *   - Iterate over blocks of K,V (block size Br)
 *   - For each block:
 *       1. Compute S_block = Q[i] @ K[block]^T * scale  (Br scores)
 *       2. Update running max: m_new = max(m_old, max(S_block))
 *       3. Rescale running sum: l = l * exp(m_old - m_new) + sum(exp(S_block - m_new))
 *       4. Rescale output: O = O * exp(m_old - m_new) + softmax_temp @ V_block
 *   - Final: O /= l
 *
 * Memory: O(d + Br) per query — no n^2 matrix.
 */

void nc_attn_flash_f32(
    const float *NC_RESTRICT Q,
    const float *NC_RESTRICT K,
    const float *NC_RESTRICT V,
    float *NC_RESTRICT O,
    int seq_q, int seq_kv, int d
) {
    float scale = 1.0f / sqrtf((float)d);
    /* Block size: tune for L2 cache.
     * Each block reads Br*d floats from K and V.
     * For d=256, Br=32: 32*256*4 = 32KB per block — fits L1.
     * For d=64, Br=64: 64*64*4 = 16KB per block — fits L1.
     */
    const int Br = (d > 128) ? 32 : 64;

    /* Allocate temporary buffers */
    float *s_block = (float *)malloc(Br * sizeof(float));
    float *o_acc = (float *)malloc(d * sizeof(float));

    for (int i = 0; i < seq_q; i++) {
        const float *q_row = Q + (size_t)i * d;

        /* Initialize running stats */
        float m_prev = -INFINITY;
        float l_prev = 0.0f;
        memset(o_acc, 0, d * sizeof(float));

        /* Iterate over K,V blocks */
        for (int jj = 0; jj < seq_kv; jj += Br) {
            int block_end = jj + Br;
            if (block_end > seq_kv) block_end = seq_kv;
            int block_len = block_end - jj;

            /* Step 1: Compute scores for this block */
            float m_block = -INFINITY;
            for (int j = jj; j < block_end; j++) {
                const float *k_row = K + (size_t)j * d;
                float dot = 0.0f;
                #pragma clang loop vectorize(enable) interleave(enable)
                for (int kk = 0; kk < d; kk++)
                    dot += q_row[kk] * k_row[kk];
                float score = dot * scale;
                s_block[j - jj] = score;
                if (score > m_block) m_block = score;
            }

            /* Step 2: Update running max */
            float m_new = (m_prev > m_block) ? m_prev : m_block;

            /* Step 3: Compute correction factors */
            float corr_prev = expf(m_prev - m_new);
            float l_new = l_prev * corr_prev;

            /* Step 4: Add block contributions to running sum */
            for (int j = 0; j < block_len; j++) {
                float p = expf(s_block[j] - m_new);
                s_block[j] = p;
                l_new += p;
            }

            /* Step 5: Rescale accumulated output and add new block */
            float corr_factor = corr_prev;  /* rescale o_acc by this */
            for (int kk = 0; kk < d; kk++)
                o_acc[kk] *= corr_factor;

            for (int j = jj; j < block_end; j++) {
                float p = s_block[j - jj];
                const float *v_row = V + (size_t)j * d;
                #pragma clang loop vectorize(enable) interleave(enable)
                for (int kk = 0; kk < d; kk++)
                    o_acc[kk] += p * v_row[kk];
            }

            /* Update running stats */
            m_prev = m_new;
            l_prev = l_new;
        }

        /* Final normalization: O[i] = o_acc / l */
        float inv_l = 1.0f / l_prev;
        float *o_row = O + (size_t)i * d;
        #pragma clang loop vectorize(enable) interleave(enable)
        for (int kk = 0; kk < d; kk++)
            o_row[kk] = o_acc[kk] * inv_l;
    }

    free(s_block);
    free(o_acc);
}

/* ============================================================
 * Fused LayerNorm + Linear: common in transformer FFN
 * ============================================================
 *
 * Fuses layer normalization with a following linear projection,
 * eliminating one full read/write pass over the data.
 *
 * y[i] = (sum_j W[i,j] * norm(x)) + b[i]
 *   where norm(x) = (x - mean) / sqrt(var + eps) * gamma + beta
 */

void nc_layernorm_f32(
    const float *NC_RESTRICT x,
    const float *NC_RESTRICT gamma,
    const float *NC_RESTRICT beta,
    float *NC_RESTRICT y,
    int d, float eps
) {
    /* Compute mean */
    float mean = 0.0f;
    #pragma clang loop vectorize(enable) interleave(enable)
    for (int i = 0; i < d; i++)
        mean += x[i];
    mean /= d;

    /* Compute variance */
    float var = 0.0f;
    #pragma clang loop vectorize(enable) interleave(enable)
    for (int i = 0; i < d; i++) {
        float diff = x[i] - mean;
        var += diff * diff;
    }
    var /= d;

    /* Normalize + scale + shift */
    float inv_std = 1.0f / sqrtf(var + eps);
    #pragma clang loop vectorize(enable) interleave(enable)
    for (int i = 0; i < d; i++)
        y[i] = (x[i] - mean) * inv_std * gamma[i] + beta[i];
}

/* ============================================================
 * Fused GELU activation (exact and tanh approximation)
 * ============================================================ */

void nc_gelu_f32(const float *NC_RESTRICT x, float *NC_RESTRICT y, int n) {
    /* tanh approximation: 0.5x(1 + tanh(sqrt(2/pi)(x + 0.044715x^3))) */
    float c = sqrtf(2.0f / 3.14159265358979f);
    #pragma clang loop vectorize(enable) interleave(enable)
    for (int i = 0; i < n; i++) {
        float xi = x[i];
        float inner = c * (xi + 0.044715f * xi * xi * xi);
        y[i] = 0.5f * xi * (1.0f + tanhf(inner));
    }
}

/* ============================================================
 * SwiGLU activation: swiglu(x) = silu(x_gate) * x_up
 * Used in LLaMA / Qwen style FFN: FFN(x) = down(silu(gate(x)) * up(x))
 * ============================================================ */

void nc_swiglu_f32(
    const float *NC_RESTRICT gate,
    const float *NC_RESTRICT up,
    float *NC_RESTRICT out,
    int n
) {
    /* silu(x) = x * sigmoid(x) = x / (1 + exp(-x)) */
    #pragma clang loop vectorize(enable) interleave(enable)
    for (int i = 0; i < n; i++) {
        float g = gate[i];
        float silu = g / (1.0f + expf(-g));
        out[i] = silu * up[i];
    }
}
