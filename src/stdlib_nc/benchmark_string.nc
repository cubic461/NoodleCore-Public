// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// benchmark_string.nc — String concatenation in a loop
// Tests string allocation + copying overhead
fn main() -> i64 {
    let s = "x"
    let i = 0
    while i < 10000 {
        s = nc_strcat(s, "ab")
        i = i + 1
    }
    return length(s)
}
