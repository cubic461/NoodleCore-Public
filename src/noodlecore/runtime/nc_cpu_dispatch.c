/*
 * nc_cpu_dispatch.c — Multi-version CPU dispatch for NoodleCore.
 *
 * Detects CPU features at runtime and dispatches to the fastest version.
 * Pattern: generate SSE4.2, AVX2, and AVX-512 versions of hot functions,
 * then use a function pointer to call the best one.
 *
 * This is how Intel MKL, OpenBLAS, and Eigen work.
 *
 * Copyright (c) 2026 Michael van Erp. All rights reserved.
 */

#include <stddef.h>
#include <string.h>

/* ============================================================
 * CPU Feature Detection (x86/x86_64)
 * ============================================================ */

#if defined(__x86_64__) || defined(__i386__)

#include <cpuid.h>

typedef struct {
    int has_sse2;
    int has_sse42;
    int has_avx;
    int has_avx2;
    int has_avx512f;
    int has_avx512bw;
    int has_avx512dq;
    int has_fma;
    int has_f16c;
    /* Highest available ISA level */
    int max_isa;  /* 0=scalar, 1=SSE2, 2=SSE42, 3=AVX2+FMA, 4=AVX-512 */
} nc_cpu_features_t;

/* Detect AVX requires checking XCR0 (OS support for YMM/ZMM state) */
static int nc_os_supports_avx(void) {
    unsigned int xcr0_eax, xcr0_ebx;
    /* Check if XGETBV is available (CR4.OSXSAVE) */
    unsigned int eax, ebx, ecx, edx;
    if (!__get_cpuid(1, &eax, &ebx, &ecx, &edx))
        return 0;
    if (!(ecx & bit_OSXSAVE))
        return 0;
    /* XGETBV with ECX=0 */
    __asm__ ("xgetbv" : "=a"(xcr0_eax), "=d"(xcr0_ebx) : "c"(0));
    /* Check YMM state (bits 1:0 == 0b11 for XMM+YMM) */
    if ((xcr0_eax & 0x6) != 0x6)
        return 0;
    /* For AVX-512, check opmask, ZMM_Hi256, Hi16_ZMM (bits 5:7) */
    if ((xcr0_eax & 0xE0) == 0xE0)
        return 2;  /* Full AVX-512 OS support */
    return 1;  /* AVX but not AVX-512 */
}

static void nc_detect_cpu(nc_cpu_features_t *feats) {
    memset(feats, 0, sizeof(*feats));

    unsigned int eax, ebx, ecx, edx;

    /* CPUID leaf 1 */
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx)) {
        feats->has_sse2  = (edx & bit_SSE2)  ? 1 : 0;
        feats->has_sse42 = (ecx & bit_SSE4_2) ? 1 : 0;
        feats->has_avx   = (ecx & bit_AVX)   ? 1 : 0;
        feats->has_fma   = (ecx & bit_FMA)   ? 1 : 0;
        feats->has_f16c  = (ecx & bit_F16C)  ? 1 : 0;
    }

    int os_avx = 0;
    if (feats->has_avx) {
        os_avx = nc_os_supports_avx();
        if (!os_avx) {
            feats->has_avx = 0;
            feats->has_fma = 0;
        }
    }

    /* CPUID leaf 7 subleaf 0 — AVX2, AVX-512 */
    unsigned int eax7, ebx7, ecx7, edx7;
    if (__get_cpuid_count(7, 0, &eax7, &ebx7, &ecx7, &edx7)) {
        feats->has_avx2 = (ebx7 & bit_AVX2) ? 1 : 0;
        /* AVX-512 Foundation */
        feats->has_avx512f  = (ebx7 & bit_AVX512F)  ? 1 : 0;
        feats->has_avx512bw = (ebx7 & bit_AVX512BW) ? 1 : 0;
        feats->has_avx512dq = (ebx7 & bit_AVX512DQ) ? 1 : 0;

        if (feats->has_avx512f && os_avx < 2) {
            /* OS doesn't support ZMM state */
            feats->has_avx512f = 0;
            feats->has_avx512bw = 0;
            feats->has_avx512dq = 0;
        }
    }

    /* Determine max ISA level */
    if (feats->has_avx512f)
        feats->max_isa = 4;  /* AVX-512 */
    else if (feats->has_avx2 && feats->has_fma)
        feats->max_isa = 3;  /* AVX2 + FMA */
    else if (feats->has_sse42)
        feats->max_isa = 2;  /* SSE4.2 */
    else if (feats->has_sse2)
        feats->max_isa = 1;  /* SSE2 */
    else
        feats->max_isa = 0;  /* Scalar */
}

#elif defined(__aarch64__) || defined(__arm__)

typedef struct {
    int has_neon;
    int has_sve;
    int has_sve2;
    int max_isa;  /* 0=scalar, 1=NEON, 2=SVE */
} nc_cpu_features_t;

static void nc_detect_cpu(nc_cpu_features_t *feats) {
    memset(feats, 0, sizeof(*feats));
    /* ARM64 always has NEON */
    feats->has_neon = 1;
    feats->max_isa = 1;
    /* SVE detection would require HWCAP parsing — not needed for now */
}

#elif defined(__APPLE__) && defined(__aarch64__)

typedef struct {
    int has_neon;
    int has_fp16;
    int max_isa;
} nc_cpu_features_t;

static void nc_detect_cpu(nc_cpu_features_t *feats) {
    memset(feats, 0, sizeof(*feats));
    feats->has_neon = 1;
    feats->max_isa = 1;  /* Apple Silicon NEON */
}

#else

/* Fallback: no SIMD */
typedef struct {
    int max_isa;
} nc_cpu_features_t;

static void nc_detect_cpu(nc_cpu_features_t *feats) {
    memset(feats, 0, sizeof(*feats));
}

#endif

/* ============================================================
 * Public API: nc_cpu_get_isa_level()
 * ============================================================ */

/* Returns: 0=scalar, 1=SSE2/NEON, 2=SSE4.2, 3=AVX2+FMA, 4=AVX-512 */
int nc_cpu_get_isa_level(void) {
    static int cached_level = -1;
    if (cached_level >= 0)
        return cached_level;

    nc_cpu_features_t feats;
    nc_detect_cpu(&feats);
    cached_level = feats.max_isa;
    return cached_level;
}

/* Human-readable ISA name */
const char *nc_cpu_isa_name(void) {
    int level = nc_cpu_get_isa_level();
    switch (level) {
        case 4: return "AVX-512";
        case 3: return "AVX2+FMA";
        case 2: return "SSE4.2";
        case 1: return "SSE2/NEON";
        default: return "Scalar";
    }
}

/* ============================================================
 * Multi-version matmul: nc_matmul_f32
 * ============================================================
 *
 * clang compiles each function with the target attribute,
 * producing SSE, AVX2, and AVX-512 versions.
 * The dispatcher picks the best at first call.
 *
 * On ARM, only the default version is used (NEON auto-vectorized by clang).
 */

#if defined(__x86_64__) || defined(__i386__)

/* --- Version 1: SSE4.2 (128-bit vectors, 4 floats) --- */
__attribute__((target("sse4.2")))
static void nc_matmul_sse42(
    const float *restrict A, const float *restrict B, float *restrict C,
    int M, int K, int N
) {
    memset(C, 0, (size_t)M * N * sizeof(float));
    for (int i = 0; i < M; i++) {
        const float *restrict a_row = A + (size_t)i * K;
        float *restrict c_row = C + (size_t)i * N;
        for (int k = 0; k < K; k++) {
            float a_val = a_row[k];
            const float *restrict b_row = B + (size_t)k * N;
            #pragma clang loop vectorize(enable) interleave(enable)
            for (int j = 0; j < N; j++)
                c_row[j] += a_val * b_row[j];
        }
    }
}

/* --- Version 2: AVX2 + FMA (256-bit vectors, 8 floats) --- */
__attribute__((target("avx2,fma")))
static void nc_matmul_avx2(
    const float *restrict A, const float *restrict B, float *restrict C,
    int M, int K, int N
) {
    memset(C, 0, (size_t)M * N * sizeof(float));
    /* Cache-blocked for large matrices */
    if (M * K * N < 16 * 1024 * 1024) {
        for (int i = 0; i < M; i++) {
            const float *restrict a_row = A + (size_t)i * K;
            float *restrict c_row = C + (size_t)i * N;
            for (int k = 0; k < K; k++) {
                float a_val = a_row[k];
                const float *restrict b_row = B + (size_t)k * N;
                #pragma clang loop vectorize(enable) interleave(enable)
                for (int j = 0; j < N; j++)
                    c_row[j] += a_val * b_row[j];
            }
        }
    } else {
        const int BI = 32, BK = 256;
        for (int ii = 0; ii < M; ii += BI) {
            int i_end = (ii + BI < M) ? ii + BI : M;
            for (int kk = 0; kk < K; kk += BK) {
                int k_end = (kk + BK < K) ? kk + BK : K;
                for (int i = ii; i < i_end; i++) {
                    const float *restrict a_row = A + (size_t)i * K;
                    float *restrict c_row = C + (size_t)i * N;
                    for (int k = kk; k < k_end; k++) {
                        float a_val = a_row[k];
                        const float *restrict b_row = B + (size_t)k * N;
                        #pragma clang loop vectorize(enable) interleave(enable)
                        for (int j = 0; j < N; j++)
                            c_row[j] += a_val * b_row[j];
                    }
                }
            }
        }
    }
}

/* --- Version 3: AVX-512 (512-bit vectors, 16 floats) --- */
__attribute__((target("avx512f,avx512bw,avx512dq")))
static void nc_matmul_avx512(
    const float *restrict A, const float *restrict B, float *restrict C,
    int M, int K, int N
) {
    memset(C, 0, (size_t)M * N * sizeof(float));
    /* Cache-blocked for large matrices */
    if (M * K * N < 16 * 1024 * 1024) {
        for (int i = 0; i < M; i++) {
            const float *restrict a_row = A + (size_t)i * K;
            float *restrict c_row = C + (size_t)i * N;
            for (int k = 0; k < K; k++) {
                float a_val = a_row[k];
                const float *restrict b_row = B + (size_t)k * N;
                #pragma clang loop vectorize(enable) interleave(enable)
                for (int j = 0; j < N; j++)
                    c_row[j] += a_val * b_row[j];
            }
        }
    } else {
        const int BI = 32, BK = 256;
        for (int ii = 0; ii < M; ii += BI) {
            int i_end = (ii + BI < M) ? ii + BI : M;
            for (int kk = 0; kk < K; kk += BK) {
                int k_end = (kk + BK < K) ? kk + BK : K;
                for (int i = ii; i < i_end; i++) {
                    const float *restrict a_row = A + (size_t)i * K;
                    float *restrict c_row = C + (size_t)i * N;
                    for (int k = kk; k < k_end; k++) {
                        float a_val = a_row[k];
                        const float *restrict b_row = B + (size_t)k * N;
                        #pragma clang loop vectorize(enable) interleave(enable)
                        for (int j = 0; j < N; j++)
                            c_row[j] += a_val * b_row[j];
                    }
                }
            }
        }
    }
}

/* --- Scalar fallback (no SIMD) --- */
static void nc_matmul_scalar(
    const float *restrict A, const float *restrict B, float *restrict C,
    int M, int K, int N
) {
    memset(C, 0, (size_t)M * N * sizeof(float));
    for (int i = 0; i < M; i++) {
        const float *restrict a_row = A + (size_t)i * K;
        float *restrict c_row = C + (size_t)i * N;
        for (int k = 0; k < K; k++) {
            float a_val = a_row[k];
            const float *restrict b_row = B + (size_t)k * N;
            for (int j = 0; j < N; j++)
                c_row[j] += a_val * b_row[j];
        }
    }
}

/* --- Dispatcher: picks best version on first call --- */
typedef void (*nc_matmul_fn_t)(const float *restrict, const float *restrict,
                                float *restrict, int, int, int);

static nc_matmul_fn_t nc_matmul_dispatch(void) {
    int isa = nc_cpu_get_isa_level();
    switch (isa) {
        case 4:  return nc_matmul_avx512;
        case 3:  return nc_matmul_avx2;
        case 2:  return nc_matmul_sse42;
        case 1:  return nc_matmul_sse42;  /* SSE4.2 on SSE2 hardware is okay */
        default: return nc_matmul_scalar;
    }
}

/* Public entry point — calls the best version */
void nc_matmul_f32(const float *restrict A, const float *restrict B,
                   float *restrict C, int M, int K, int N) {
    static nc_matmul_fn_t best = NULL;
    if (__builtin_expect(best == NULL, 0))
        best = nc_matmul_dispatch();
    best(A, B, C, M, K, N);
}

#else  /* Non-x86: single version (ARM NEON auto-vectorized by clang) */

void nc_matmul_f32(const float *restrict A, const float *restrict B,
                   float *restrict C, int M, int K, int N) {
    memset(C, 0, (size_t)M * N * sizeof(float));
    for (int i = 0; i < M; i++) {
        const float *restrict a_row = A + (size_t)i * K;
        float *restrict c_row = C + (size_t)i * N;
        for (int k = 0; k < K; k++) {
            float a_val = a_row[k];
            const float *restrict b_row = B + (size_t)k * N;
            #pragma clang loop vectorize(enable) interleave(enable)
            for (int j = 0; j < N; j++)
                c_row[j] += a_val * b_row[j];
        }
    }
}

#endif

/* ============================================================
 * Multi-version GEMV: nc_matvec_f32
 * ============================================================ */

#if defined(__x86_64__) || defined(__i386__)

__attribute__((target("sse4.2")))
static void nc_matvec_sse42(const float *restrict A, const float *restrict x,
                            float *restrict y, int M, int K) {
    for (int i = 0; i < M; i++) {
        float sum = 0.0f;
        const float *restrict row = A + (size_t)i * K;
        #pragma clang loop vectorize(enable) interleave(enable)
        for (int k = 0; k < K; k++)
            sum += row[k] * x[k];
        y[i] = sum;
    }
}

__attribute__((target("avx2,fma")))
static void nc_matvec_avx2(const float *restrict A, const float *restrict x,
                           float *restrict y, int M, int K) {
    for (int i = 0; i < M; i++) {
        float sum = 0.0f;
        const float *restrict row = A + (size_t)i * K;
        #pragma clang loop vectorize(enable) interleave(enable)
        for (int k = 0; k < K; k++)
            sum += row[k] * x[k];
        y[i] = sum;
    }
}

__attribute__((target("avx512f,avx512bw,avx512dq")))
static void nc_matvec_avx512(const float *restrict A, const float *restrict x,
                             float *restrict y, int M, int K) {
    for (int i = 0; i < M; i++) {
        float sum = 0.0f;
        const float *restrict row = A + (size_t)i * K;
        #pragma clang loop vectorize(enable) interleave(enable)
        for (int k = 0; k < K; k++)
            sum += row[k] * x[k];
        y[i] = sum;
    }
}

static void nc_matvec_scalar(const float *restrict A, const float *restrict x,
                             float *restrict y, int M, int K) {
    for (int i = 0; i < M; i++) {
        float sum = 0.0f;
        const float *restrict row = A + (size_t)i * K;
        for (int k = 0; k < K; k++)
            sum += row[k] * x[k];
        y[i] = sum;
    }
}

typedef void (*nc_matvec_fn_t)(const float *restrict, const float *restrict,
                                float *restrict, int, int);

static nc_matvec_fn_t nc_matvec_dispatch(void) {
    int isa = nc_cpu_get_isa_level();
    switch (isa) {
        case 4:  return nc_matvec_avx512;
        case 3:  return nc_matvec_avx2;
        case 2:  return nc_matvec_sse42;
        default: return nc_matvec_scalar;
    }
}

void nc_matvec_f32(const float *restrict A, const float *restrict x,
                   float *restrict y, int M, int K) {
    static nc_matvec_fn_t best = NULL;
    if (__builtin_expect(best == NULL, 0))
        best = nc_matvec_dispatch();
    best(A, x, y, M, K);
}

#else  /* Non-x86 */

void nc_matvec_f32(const float *restrict A, const float *restrict x,
                   float *restrict y, int M, int K) {
    for (int i = 0; i < M; i++) {
        float sum = 0.0f;
        const float *restrict row = A + (size_t)i * K;
        #pragma clang loop vectorize(enable) interleave(enable)
        for (int k = 0; k < K; k++)
            sum += row[k] * x[k];
        y[i] = sum;
    }
}

#endif
