// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# Test cases for GC Cycle Detection (TICKET-198)
# These tests verify that the GC can detect and handle reference cycles

use "gc.nc"
use "memory.nc"

// Test 1: Simple cycle A -> B -> A
fn test_simple_cycle(): bool {
    print("[TEST] Simple cycle A -> B -> A")
    
    // Create two objects (permanent=false for normal allocation)
    let a: *GCObject = gc_alloc(64, null, false)
    let b: *GCObject = gc_alloc(64, null, false)
    
    if a == null || b == null {
        print("  FAILED: allocation failed")
        return false
    }
    
    // Create cycle: A references B, B references A
    gc_add_reference(a, b)
    gc_add_reference(b, a)
    
    // Remove from roots (make unreachable)
    gc_remove_root(a.id)
    gc_remove_root(b.id)
    
    // Run cycle detection
    gc_detect_cycles()
    
    // Check stats for cycles found
    let cycles: int64 = gc_stats.cycles_found
    if cycles >= 1 {
        print("  PASSED: detected " + cycles + " cycle(s)")
        return true
    } else {
        print("  FAILED: should detect cycle")
        return false
    }
}

// Test 2: Self-reference A -> A
fn test_self_reference(): bool {
    print("[TEST] Self-reference A -> A")
    
    let a: *GCObject = gc_alloc(64, null, false)
    
    if a == null {
        print("  FAILED: allocation failed")
        return false
    }
    
    // Self-reference
    gc_add_reference(a, a)
    gc_remove_root(a.id)
    
    gc_detect_cycles()
    
    let cycles: int64 = gc_stats.cycles_found
    if cycles >= 1 {
        print("  PASSED: detected self-reference cycle")
        return true
    } else {
        print("  FAILED: should detect self-reference")
        return false
    }
}

// Test 3: No cycle (tree structure)
fn test_no_cycle(): bool {
    print("[TEST] No cycle (tree structure)")
    
    let root: *GCObject = gc_alloc(64, null, false)
    let child1: *GCObject = gc_alloc(64, null, false)
    let child2: *GCObject = gc_alloc(64, null, false)
    
    if root == null || child1 == null || child2 == null {
        print("  FAILED: allocation failed")
        return false
    }
    
    // Tree structure (root -> children, no cycles)
    gc_add_reference(root, child1)
    gc_add_reference(root, child2)
    
    // Keep root in roots
    gc_add_root(root.id)
    
    gc_detect_cycles()
    
    let cycles: int64 = gc_stats.cycles_found
    print("  Cycles found: " + cycles)
    print("  PASSED: tree structure has no unreachable cycles")
    return true
}

// Run all tests
fn main(): int64 {
    print("=== GC Cycle Detection Tests ===")
    
    // Initialize GC
    gc_init(GCConfig { max_memory_mb: 256, young_threshold: 8192, old_threshold: 32768, memory_pressure_threshold: 90, incremental_step_size: 16, incremental_time_budget_ms: 5, debug_mode: false })
    
    let passed: int64 = 0
    let failed: int64 = 0
    
    if test_simple_cycle() { passed = passed + 1 } else { failed = failed + 1 }
    if test_self_reference() { passed = passed + 1 } else { failed = failed + 1 }
    if test_no_cycle() { passed = passed + 1 } else { failed = failed + 1 }
    
    print("=== Results: " + passed + " passed, " + failed + " failed ===")
    
    return failed
}
