// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Self-compile test - minimal compiler component
// Tests: structs, pointers, loops, arithmetic

// Simple AST Node
struct Node {
    value: i64
    next: *Node
}

// Count nodes in list
fn count_nodes(head: *Node) -> i64 {
    let count = 0
    
    while head != null {
        count = count + 1
        head = head.next
    }
    
    return count
}

// Main entry point
fn main() -> i64 {
    // Create test nodes
    let n1: Node
    n1.value = 10
    n1.next = null
    
    let n2: Node
    n2.value = 20
    n2.next = &n1
    
    // Count
    let total = count_nodes(&n2)
    return total
}
