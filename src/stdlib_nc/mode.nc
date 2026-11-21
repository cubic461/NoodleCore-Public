// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// mode.nc - Mode (statistics) for NoodleCore
// Ported from mode.py 2026-03-11

// Get mode (most frequent value)
pub fn single(arr: list) -> any {
    if arr.length() == 0 { return none }
    
    let freqs = {}
    let max_count = 0
    let mode_val = arr[0]
    
    for elem in arr {
        let key = str(elem)
        if !freqs.has(key) {
            freqs[key] = 0
        }
        freqs[key] = freqs[key] + 1
        
        if freqs[key] > max_count {
            max_count = freqs[key]
            mode_val = elem
        }
    }
    
    return mode_val
}

// Get all modes (if multiple)
pub fn all(arr: list) -> list {
    if arr.length() == 0 { return [] }
    
    let freqs = {}
    
    for elem in arr {
        let key = str(elem)
        if !freqs.has(key) {
            freqs[key] = {"count": 0, "value": elem}
        }
        freqs[key]["count"] = freqs[key]["count"] + 1
    }
    
    let max_count = 0
    for key in freqs.keys() {
        if freqs[key]["count"] > max_count {
            max_count = freqs[key]["count"]
        }
    }
    
    let modes = []
    for key in freqs.keys() {
        if freqs[key]["count"] == max_count {
            modes.append(freqs[key]["value"])
        }
    }
    
    return modes
}

// Get mode with count
pub fn with_count(arr: list) -> dict {
    if arr.length() == 0 { return {"value": none, "count": 0} }
    
    let freqs = {}
    let max_count = 0
    let mode_val = arr[0]
    
    for elem in arr {
        let key = str(elem)
        if !freqs.has(key) {
            freqs[key] = 0
        }
        freqs[key] = freqs[key] + 1
        
        if freqs[key] > max_count {
            max_count = freqs[key]
            mode_val = elem
        }
    }
    
    return {"value": mode_val, "count": max_count}
}

// Check if multimodal
pub fn is_multimodal(arr: list) -> bool {
    return all(arr).length() > 1
}

// Get frequency distribution
pub fn distribution(arr: list) -> dict {
    let freqs = {}
    
    for elem in arr {
        let key = str(elem)
        if !freqs.has(key) {
            freqs[key] = 0
        }
        freqs[key] = freqs[key] + 1
    }
    
    return freqs
}

// Test function
pub fn test() -> int {
    let arr = [1, 2, 2, 3, 3, 3, 4]
    
    let m = single(arr)
    assert(m == 3, "mode.single failed")
    
    let all_modes = all([1, 1, 2, 2, 3])
    assert(all_modes.length() == 2, "mode.all failed")
    
    let wc = with_count(arr)
    assert(wc["value"] == 3 && wc["count"] == 3, "mode.with_count failed")
    
    assert(!is_multimodal([1, 2, 2, 3]), "mode.is_multimodal false failed")
    assert(is_multimodal([1, 1, 2, 2]), "mode.is_multimodal true failed")
    
    print("[OK] mode.nc tests passed")
    return 8
}
