// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// reverse.nc - Reverse utilities for NoodleCore
// Ported from reverse.py 2026-03-11

// Reverse a list
pub fn list(arr: list) -> list {
    let result = []
    for i in range(arr.length()-1, -1, -1) {
        result.append(arr[i])
    }
    return result
}

// Reverse a string
pub fn string(s: string) -> string {
    let chars = s.chars()
    let result = ""
    for i in range(chars.length()-1, -1, -1) {
        result = result + chars[i]
    }
    return result
}

// Reverse each word in string
pub fn words(s: string) -> string {
    let parts = s.split(" ")
    let result = []
    for part in parts {
        result.append(string(part))
    }
    return result.join(" ")
}

// Reverse dictionary (swap keys and values)
pub fn dict(d: dict) -> dict {
    let result = {}
    for key in d.keys() {
        result[str(d[key])] = key
    }
    return result
}

// Reverse with index
pub fn with_index(arr: list) -> list {
    let result = []
    for i in range(arr.length()-1, -1, -1) {
        result.append([i, arr[i]])
    }
    return result
}

// Test function
pub fn test() -> int {
    assert(list([1, 2, 3]) == [3, 2, 1], "reverse.list failed")
    assert(string("hello") == "olleh", "reverse.string failed")
    assert(words("hello world") == "olleh dlrow", "reverse.words failed")
    
    print("[OK] reverse.nc tests passed")
    return 8
}
