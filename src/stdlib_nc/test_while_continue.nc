// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// test_while_continue.nc
// Test while loop with continue in nested if

fn main() {
    let i = 0;
    while i < 10 {
        if i == 5 {
            i = i + 1;
            continue;
        }
        print(i);
        i = i + 1;
    }
}
