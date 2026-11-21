// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// sliding.nc - Sliding window utilities for NoodleCore
// Ported from sliding.py 2026-03-11

// Sliding window of size n
pub fn window(arr: list, size: int) -> list {
    if size <= 0 || size > arr.length() { return [] }
    
    let result = []
    for i in range(0, arr.length() - size + 1) {
        let window = []
        for j in range(0, size) {
            window.append(arr[i + j])
        }
        result.append(window)
    }
    return result
}

// Sliding window with step
pub fn window_step(arr: list, size: int, step: int = 1) -> list {
    if size <= 0 || step <= 0 { return [] }
    
    let result = []
    let i = 0
    while i + size <= arr.length() {
        let window = []
        for j in range(0, size) {
            window.append(arr[i + j])
        }
        result.append(window)
        i = i + step
    }
    return result
}

// Pairs (window of 2)
pub fn pairs(arr: list) -> list {
    return window(arr, 2)
}

// Triples (window of 3)
pub fn triples(arr: list) -> list {
    return window(arr, 3)
}

// Overlapping chunks
pub fn chunks(arr: list, size: int, overlap: int = 0) -> list {
    return window_step(arr, size, size - overlap)
}

// Test function
pub fn test() -> int {
    let arr = [1, 2, 3, 4, 5]
    
    let windows = window(arr, 3)
    assert(windows.length() == 3, "sliding.window failed")
    assert(windows[0] == [1, 2, 3], "sliding.window first failed")
    
    let p = pairs(arr)
    assert(p.length() == 4, "sliding.pairs failed")
    
    let stepped = window_step(arr, 2, 2)
    assert(stepped.length() == 2, "sliding.window_step failed")
    
    print("[OK] sliding.nc tests passed")
    return 8
}
