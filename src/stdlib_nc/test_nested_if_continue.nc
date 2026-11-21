// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// test_nested_if_continue.nc
// Nested if with continue in while

fn main() {
    let x = 0;
    while x < 5 {
        let y = 0;
        while y < 3 {
            if y == 1 {
                y = y + 1;
                continue;
            }
            print(y);
            y = y + 1;
        }
        x = x + 1;
    }
}
