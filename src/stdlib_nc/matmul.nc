# matmul.nc — NoodleCore Matrix Operations Module
#
# Builtin matrix operations that compile to optimized C runtime functions.
# The C backend links nc_matmul_runtime.c automatically.
#
# Usage:
#   import matmul
#   matmul.nc_matmul_f32(A, B, C, M, K, N)
#
# Copyright (c) 2026 Michael van Erp. All rights reserved.

# Matrix multiply: C[M,N] = A[M,K] * B[K,N]
# Uses cache-blocked tiling for optimal cache utilization.
# clang -O3 -march=native auto-vectorizes to AVX2/AVX-512 FMA.
extern fn nc_matmul_f32(a: *f32, b: *f32, c: *f32, m: i64, k: i64, n: i64) -> void

# Matrix-vector multiply: y[M] = A[M,K] * x[K]
# Used in LLM inference (weight * activation GEMV).
extern fn nc_matvec_f32(a: *f32, x: *f32, y: *f32, m: i64, k: i64) -> void
