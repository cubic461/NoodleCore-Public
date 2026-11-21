// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_matmul.nc — Matrix multiply (Mojo-style SIMD+parallel benchmark)
// C = A × B where A,B,C are N×N matrices (row-major)
pub fn matmul(N: i64, A: i64, B: i64, C: i64) -> i64 {
    let row = 0
    while row < N {
        let col = 0
        while col < N {
            let acc = 0
            let k = 0
            while k < N {
                acc = acc + get(A, row * N + k) * get(B, k * N + col)
                k = k + 1
            }
            set(C, row * N + col, acc)
            col = col + 1
        }
        row = row + 1
    }
    return 0
}

pub fn checksum(N: i64, C: i64) -> i64 {
    let total = 0
    let i = 0
    while i < N * N {
        total = total + get(C, i)
        i = i + 1
    }
    return total
}

fn main() -> i64 {
    let N = 300
    let A = alloc(N * N)
    let B = alloc(N * N)
    let C = alloc(N * N)
    let i = 0
    while i < N * N {
        set(A, i, (i * 3 + 7) % 100)
        set(B, i, (i * 5 + 3) % 100)
        i = i + 1
    }
    matmul(N, A, B, C)
    return checksum(N, C)
}
