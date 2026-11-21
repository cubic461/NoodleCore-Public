// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// freq.nc - Frequency analysis for NoodleCore
// Ported from freq.py 2026-03-11

// Count frequencies
pub fn count(arr: list) -> dict {
    let result = {}
    
    for elem in arr {
        let key = str(elem)
        if !result.has(key) {
            result[key] = 0
        }
        result[key] = result[key] + 1
    }
    
    return result
}

// Most frequent element
pub fn most(arr: list) -> any {
    let freqs = count(arr)
    let max_count = 0
    let max_elem = none
    
    for key in freqs.keys() {
        if freqs[key] > max_count {
            max_count = freqs[key]
            max_elem = key
        }
    }
    
    return max_elem
}

// Least frequent element
pub fn least(arr: list) -> any {
    let freqs = count(arr)
    let min_count = 999999999
    let min_elem = none
    
    for key in freqs.keys() {
        if freqs[key] < min_count {
            min_count = freqs[key]
            min_elem = key
        }
    }
    
    return min_elem
}

// Top n most frequent
pub fn top(arr: list, n: int) -> list {
    let freqs = count(arr)
    let items = []
    
    for key in freqs.keys() {
        items.append([key, freqs[key]])
    }
    
    // Sort by count descending
    items.sort(fn(a: list, b: list) -> int {
        return b[1] - a[1]
    })
    
    return items[:n]
}

// Bottom n least frequent
pub fn bottom(arr: list, n: int) -> list {
    let freqs = count(arr)
    let items = []
    
    for key in freqs.keys() {
        items.append([key, freqs[key]])
    }
    
    // Sort by count ascending
    items.sort(fn(a: list, b: list) -> int {
        return a[1] - b[1]
    })
    
    return items[:n]
}

// Elements with count > n
pub fn more_than(arr: list, n: int) -> list {
    let freqs = count(arr)
    let result = []
    
    for key in freqs.keys() {
        if freqs[key] > n {
            result.append(key)
        }
    }
    
    return result
}

// Elements with count == n
pub fn exactly(arr: list, n: int) -> list {
    let freqs = count(arr)
    let result = []
    
    for key in freqs.keys() {
        if freqs[key] == n {
            result.append(key)
        }
    }
    
    return result
}

// Unique elements (count == 1)
pub fn unique(arr: list) -> list {
    return exactly(arr, 1)
}

// Duplicates (count > 1)
pub fn duplicates(arr: list) -> list {
    return more_than(arr, 1)
}

// Frequency table as sorted list
pub fn table(arr: list) -> list {
    return top(arr, count(arr).length())
}

// Test function
pub fn test() -> int {
    let arr = [1, 2, 2, 3, 3, 3, 4, 4, 4, 4]
    
    let c = count(arr)
    assert(c["3"] == 3, "freq.count failed")
    assert(c["4"] == 4, "freq.count 4 failed")
    
    let m = most(arr)
    assert(m == "4", "freq.most failed")
    
    let t = top(arr, 2)
    assert(t[0][0] == "4", "freq.top failed")
    
    let u = unique(arr)
    assert(u == ["1"], "freq.unique failed")
    
    let d = duplicates(arr)
    assert(d.length() == 3, "freq.duplicates failed")
    
    print("[OK] freq.nc tests passed")
    return 8
}
