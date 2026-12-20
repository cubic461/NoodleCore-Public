// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Full pointer test - swap values via dereference
// NOO-3455: bron was sinds de eerste public-release-commit onleesbaar
// (fragmenten van drie varianten door elkaar); herschreven naar het doel in
// de header: twee waarden wisselen via pointers, zonder tussenkopie van de
// variabelen zelf.

fn swap(a: *int64, b: *int64): void {
    // ptr now points to address of x
    let tmp: int64 = *a
    // Swap values via dereference
    *a = *b
    *b = tmp
}

fn main() -> int64 {
    let x: int64 = 10
    let y: int64 = 20
    swap(&x, &y)

    // Verify: x == 20, y == 10
    if x == 20 && y == 10 {
        return 0
    }
    return 1
}
