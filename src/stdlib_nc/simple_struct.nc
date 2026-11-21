// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Simple self-compile test - struct only

struct Point {
    x: i64
    y: i64
}

fn main() -> i64 {
    // Create a point on stack
    let p: Point
    
    // Field assignments - no pointers needed!
    p.x = 10
    p.y = 20
    
    // Return sum
    let sum = p.x + p.y
    return sum
}
