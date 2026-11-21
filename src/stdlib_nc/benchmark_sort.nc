// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_sort.nc — Bubble sort 1000 elements
// Array mutation + branching
fn main() -> i64 {
    let n = 1000
    let arr = alloc(n)

    // Fill with reverse-ordered data (worst case for bubble sort)
    let i = 0
    while i < n {
        set(arr, i, n - i)
        i = i + 1
    }

    // Bubble sort
    let swapped = 1
    while swapped == 1 {
        swapped = 0
        i = 0
        while i < n - 1 {
            if get(arr, i) > get(arr, i + 1) {
                let tmp = get(arr, i)
                set(arr, i, get(arr, i + 1))
                set(arr, i + 1, tmp)
                swapped = 1
            }
            i = i + 1
        }
    }

    // Return middle element
    return get(arr, n / 2)
}
