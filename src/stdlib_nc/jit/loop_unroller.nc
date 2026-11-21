// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// loop_unroller.nc - Loop Unrolling Optimization Pass for NoodleCore JIT
// Ported from: noodlecore/jit/loop_unroller.py
//
// Loop unrolling optimization that replicates the loop body multiple times
// to reduce loop overhead and enable further optimizations such as
// instruction scheduling and vectorization.
//
// Benefits:
// - Reduces branch overhead (fewer loop condition checks)
// - Enables instruction scheduling
// - Can enable vectorization/SIMD
// - Improves instruction cache locality for small loops

// ============================================================================
// Imports
// ============================================================================

import "../types.nc"

// ============================================================================
// Constants
// ============================================================================

let DEFAULT_UNROLL_FACTOR: int = 4
let MAX_UNROLL_FACTOR: int = 16
let MAX_UNROLLED_BODY_SIZE: int = 100  // Max statements after unrolling

// ============================================================================
// Data Structures
// ============================================================================

// Statement in the IR (generic representation)
// Can represent different statement types
type Statement = struct {
    stmt_type: int64,           // Type of statement
    op: *int8,                  // Operation name (if applicable)
    operands: *int64,           // Operand list (simplified as int array)
    operand_count: int64,
    result_var: *int8,          // Result variable name
    _unroll_iteration: int64,   // Set during unrolling to track which iteration
    next: *Statement            // Linked list for body
}

// Loop IR (dictionary-based representation)
// This matches the dict-based IR from Python version
type LoopIR = struct {
    // Loop identification
    loop_id: *int8,
    loop_type: *int8,           // "for", "while", etc.
    
    // Loop body
    body: *Statement,           // Linked list of statements
    body_count: int64,          // Number of statements in body
    
    // Alternative: statements field (same as body)
    statements: *Statement,
    statement_count: int64,
    
    // Loop metadata
    iteration_count: int64,     // Known iteration count (0 if unknown)
    loop_var: *int8,            // Loop variable name
    start_value: int64,
    end_value: int64,
    step: int64,                // Loop increment
    
    // Unrolling info
    unroll_factor: int64,       // Factor used for unrolling
    unrolled: bool,             // Whether loop has been unrolled
    original_iteration_count: int64  // Original count before unrolling
}

// Analysis result for unroll benefit
type UnrollAnalysis = struct {
    original_body_size: int64,
    unrolled_body_size: int64,
    factor: int64,
    recommended: bool,
    reason: *int8               // Explanation string
}

// ============================================================================
// LoopUnroller Structure
// ============================================================================

type LoopUnroller = struct {
    default_factor: int64,      // Default unrolling factor
    max_factor: int64           // Maximum allowed factor
}

// ============================================================================
// Statement Operations
// ============================================================================

// Create a new statement
fn statement_create(stmt_type: int64, op: *int8): Statement {
    return Statement {
        stmt_type: stmt_type,
        op: op,
        operands: null,
        operand_count: 0,
        result_var: null,
        _unroll_iteration: 0,
        next: null
    }
}

// Clone a statement for unrolling
// Returns a copy of the statement to avoid reference issues
fn clone_statement(stmt: *Statement): *Statement {
    if stmt == null {
        return null
    }
    
    // Allocate new statement
    var cloned: *Statement = alloc(sizeof(Statement))
    
    // Copy all fields
    cloned.stmt_type = stmt.stmt_type
    cloned.op = stmt.op           // Note: string pointers shared (immutable)
    cloned.operands = stmt.operands  // Note: array shared (simplified)
    cloned.operand_count = stmt.operand_count
    cloned.result_var = stmt.result_var
    cloned._unroll_iteration = stmt._unroll_iteration
    cloned.next = null  // Will be set by caller
    
    return cloned
}

// Clone a linked list of statements
fn clone_statement_list(head: *Statement): *Statement {
    if head == null {
        return null
    }
    
    var new_head: *Statement = clone_statement(head)
    var current: *Statement = new_head
    var original: *Statement = head.next
    
    while original != null {
        current.next = clone_statement(original)
        current = current.next
        original = original.next
    }
    
    return new_head
}

// Count statements in a linked list
fn count_statements(head: *Statement): int64 {
    var count: int64 = 0
    var current: *Statement = head
    
    while current != null {
        count = count + 1
        current = current.next
    }
    
    return count
}

// Append a statement list to another
fn append_statement_list(dest: **Statement, src: *Statement, iteration: int64): void {
    if dest == null || src == null {
        return
    }
    
    // Clone the source list
    var cloned: *Statement = clone_statement_list(src)
    
    // Set iteration marker on all cloned statements
    var current: *Statement = cloned
    while current != null {
        current._unroll_iteration = iteration
        current = current.next
    }
    
    // Find end of dest list and append
    if *dest == null {
        *dest = cloned
    } else {
        var end: *Statement = *dest
        while end.next != null {
            end = end.next
        }
        end.next = cloned
    }
}

// ============================================================================
// LoopIR Operations
// ============================================================================

// Create a new LoopIR
fn loop_ir_create(loop_id: *int8, loop_type: *int8): LoopIR {
    return LoopIR {
        loop_id: loop_id,
        loop_type: loop_type,
        body: null,
        body_count: 0,
        statements: null,
        statement_count: 0,
        iteration_count: 0,
        loop_var: null,
        start_value: 0,
        end_value: 0,
        step: 1,
        unroll_factor: 0,
        unrolled: false,
        original_iteration_count: 0
    }
}

// Get the body from loop (handles both body and statements fields)
fn loop_get_body(loop: *LoopIR): *Statement {
    if loop == null {
        return null
    }
    
    if loop.body != null {
        return loop.body
    }
    return loop.statements
}

// Get body count from loop
fn loop_get_body_count(loop: *LoopIR): int64 {
    if loop == null {
        return 0
    }
    
    if loop.body != null {
        return loop.body_count
    }
    return loop.statement_count
}

// Set body on loop (updates appropriate field)
fn loop_set_body(loop: *LoopIR, body: *Statement, count: int64): void {
    if loop == null {
        return
    }
    
    // Update whichever field was originally used
    if loop.body != null || loop.statements == null {
        loop.body = body
        loop.body_count = count
    } else {
        loop.statements = body
        loop.statement_count = count
    }
}

// ============================================================================
// LoopUnroller Operations
// ============================================================================

// Create a new LoopUnroller with specified settings
fn loop_unroller_create(default_factor: int64, max_factor: int64): LoopUnroller {
    return LoopUnroller {
        default_factor: default_factor,
        max_factor: max_factor
    }
}

// Create with default settings
fn loop_unroller_create_default(): LoopUnroller {
    return loop_unroller_create(DEFAULT_UNROLL_FACTOR as int64, MAX_UNROLL_FACTOR as int64)
}

// Check if a loop can be unrolled
fn can_unroll(loop: *LoopIR): bool {
    if loop == null {
        return false
    }
    
    // Check if loop has a body
    var body: *Statement = loop_get_body(loop)
    if body != null {
        return true
    }
    
    return false
}

// Perform the actual loop unrolling transformation
// Returns the unrolled loop IR (modifies in place and returns same pointer)
fn perform_unroll(loop: *LoopIR, factor: int64): *LoopIR {
    if loop == null || factor < 1 {
        return null
    }
    
    // Get the loop body
    var body: *Statement = loop_get_body(loop)
    if body == null {
        return loop
    }
    
    var body_count: int64 = loop_get_body_count(loop)
    
    // Create unrolled body by replicating body 'factor' times
    var unrolled_body: *Statement = null
    var unrolled_count: int64 = 0
    
    var i: int64 = 0
    while i < factor {
        append_statement_list(&unrolled_body, body, i)
        unrolled_count = unrolled_count + body_count
        i = i + 1
    }
    
    // Update the loop with unrolled body
    loop_set_body(loop, unrolled_body, unrolled_count)
    
    // Update loop metadata
    loop.unroll_factor = factor
    loop.unrolled = true
    
    // Adjust iteration count if known
    if loop.iteration_count > 0 {
        loop.original_iteration_count = loop.iteration_count
        // After unrolling, we need fewer iterations
        // new_count = ceil(original_count / factor)
        // Using integer math: (count + factor - 1) / factor
        loop.iteration_count = (loop.iteration_count + factor - 1) / factor
    }
    
    return loop
}

// Main unroll function
// Unroll a loop by the specified factor
// Returns unrolled loop IR, or null if unrolling is not possible
fn unroll(unroller: *LoopUnroller, loop: *LoopIR, factor: int64): *LoopIR {
    if unroller == null {
        return null
    }
    
    // Use default factor if not specified (0 or negative means use default)
    var actual_factor: int64 = factor
    if actual_factor < 1 {
        actual_factor = unroller.default_factor
    }
    
    // Validate factor
    if actual_factor < 1 {
        // Invalid factor
        return null
    }
    
    // Cap at max factor
    if actual_factor > unroller.max_factor {
        actual_factor = unroller.max_factor
    }
    
    // Validate loop
    if loop == null {
        return null
    }
    
    // Check if loop is suitable for unrolling
    if !can_unroll(loop) {
        return null
    }
    
    // Perform the unrolling
    return perform_unroll(loop, actual_factor)
}

// Unroll multiple loops
// Returns count of successfully unrolled loops
fn unroll_all(
    unroller: *LoopUnroller,
    loops: **LoopIR,
    loop_count: int64,
    factor: int64,
    results: **LoopIR
): int64 {
    if unroller == null || loops == null || results == null {
        return 0
    }
    
    var success_count: int64 = 0
    var i: int64 = 0
    
    while i < loop_count {
        var loop: *LoopIR = loops[i]
        var unrolled: *LoopIR = unroll(unroller, loop, factor)
        
        if unrolled != null {
            results[success_count] = unrolled
            success_count = success_count + 1
        }
        i = i + 1
    }
    
    return success_count
}

// ============================================================================
// Analysis Functions
// ============================================================================

// Analyze the potential benefit of unrolling a loop
// Returns analysis with recommendation
fn analyze_unroll_benefit(loop: *LoopIR, factor: int64): UnrollAnalysis {
    var result: UnrollAnalysis = UnrollAnalysis {
        original_body_size: 0,
        unrolled_body_size: 0,
        factor: factor,
        recommended: false,
        reason: null
    }
    
    if loop == null {
        result.reason = "Loop is null"
        return result
    }
    
    // Get body size
    var body: *Statement = loop_get_body(loop)
    var body_size: int64 = count_statements(body)
    
    result.original_body_size = body_size
    result.unrolled_body_size = body_size * factor
    
    // Determine if recommended
    if result.unrolled_body_size <= MAX_UNROLLED_BODY_SIZE && factor <= 8 {
        result.recommended = true
        result.reason = "Code size acceptable"
    } else {
        result.recommended = false
        result.reason = "Code size too large, may hurt I-cache"
    }
    
    return result
}

// Check if unrolling is recommended for a loop
fn is_unroll_recommended(loop: *LoopIR, factor: int64): bool {
    var analysis: UnrollAnalysis = analyze_unroll_benefit(loop, factor)
    return analysis.recommended
}

// Get optimal unroll factor for a loop
// Considers body size and max factor
fn get_optimal_factor(loop: *LoopIR, max_factor: int64): int64 {
    if loop == null {
        return 1
    }
    
    var body: *Statement = loop_get_body(loop)
    var body_size: int64 = count_statements(body)
    
    if body_size == 0 {
        return 1
    }
    
    // Find largest factor that keeps unrolled size under limit
    var factor: int64 = 1
    var best_factor: int64 = 1
    
    while factor <= max_factor {
        var unrolled_size: int64 = body_size * factor
        if unrolled_size <= MAX_UNROLLED_BODY_SIZE {
            best_factor = factor
        }
        factor = factor + 1
    }
    
    return best_factor
}

// ============================================================================
// Advanced Unrolling Strategies
// ============================================================================

// Unroll with optimal factor (automatically determines best factor)
fn unroll_optimal(unroller: *LoopUnroller, loop: *LoopIR): *LoopIR {
    if unroller == null || loop == null {
        return null
    }
    
    var optimal_factor: int64 = get_optimal_factor(loop, unroller.max_factor)
    return unroll(unroller, loop, optimal_factor)
}

// Partial unroll - unroll only part of the loop
// Useful when full unrolling would be too large
fn partial_unroll(unroller: *LoopUnroller, loop: *LoopIR, target_size: int64): *LoopIR {
    if unroller == null || loop == null || target_size < 1 {
        return null
    }
    
    var body: *Statement = loop_get_body(loop)
    var body_size: int64 = count_statements(body)
    
    if body_size == 0 {
        return null
    }
    
    // Calculate max factor that fits target size
    var max_factor_for_target: int64 = target_size / body_size
    if max_factor_for_target < 1 {
        max_factor_for_target = 1
    }
    if max_factor_for_target > unroller.max_factor {
        max_factor_for_target = unroller.max_factor
    }
    
    return unroll(unroller, loop, max_factor_for_target)
}

// Unroll for vectorization - choose factor that matches SIMD width
fn unroll_for_simd(unroller: *LoopUnroller, loop: *LoopIR, simd_width: int64): *LoopIR {
    if unroller == null || loop == null || simd_width < 1 {
        return null
    }
    
    // Use SIMD width as factor, but cap at max
    var factor: int64 = simd_width
    if factor > unroller.max_factor {
        factor = unroller.max_factor
    }
    
    // Check if this would be too large
    var analysis: UnrollAnalysis = analyze_unroll_benefit(loop, factor)
    if !analysis.recommended {
        // Fall back to optimal factor
        return unroll_optimal(unroller, loop)
    }
    
    return unroll(unroller, loop, factor)
}

// ============================================================================
// Utility Functions
// ============================================================================

// Check if loop has known iteration count
fn has_known_iteration_count(loop: *LoopIR): bool {
    if loop == null {
        return false
    }
    return loop.iteration_count > 0
}

// Get effective iteration count after unrolling
fn get_effective_iteration_count(loop: *LoopIR): int64 {
    if loop == null {
        return 0
    }
    return loop.iteration_count
}

// Get original iteration count (before unrolling)
fn get_original_iteration_count(loop: *LoopIR): int64 {
    if loop == null {
        return 0
    }
    if loop.original_iteration_count > 0 {
        return loop.original_iteration_count
    }
    return loop.iteration_count
}

// Check if loop has been unrolled
fn is_unrolled(loop: *LoopIR): bool {
    if loop == null {
        return false
    }
    return loop.unrolled
}

// Get unroll factor used
fn get_unroll_factor(loop: *LoopIR): int64 {
    if loop == null {
        return 0
    }
    return loop.unroll_factor
}

// Reset unrolling (mark as not unrolled)
fn reset_unrolling(loop: *LoopIR): void {
    if loop == null {
        return
    }
    
    loop.unrolled = false
    loop.unroll_factor = 0
    
    // Restore original iteration count if available
    if loop.original_iteration_count > 0 {
        loop.iteration_count = loop.original_iteration_count
        loop.original_iteration_count = 0
    }
}

// ============================================================================
// Helper: Memory allocation stub
// ============================================================================

// Placeholder for memory allocation
// In real implementation, this would use the GC
fn alloc(size: int64): *int8 {
    // This is a stub - the real implementation would call into the GC
    return null
}

// ============================================================================
// Global Instance (for convenience)
// ============================================================================

var global_unroller: LoopUnroller = loop_unroller_create_default()

// Get global unroller instance
fn get_global_unroller(): *LoopUnroller {
    return &global_unroller
}

// Reset global unroller to defaults
fn reset_global_unroller(): void {
    global_unroller = loop_unroller_create_default()
}

// ============================================================================
// Convenience Functions using Global Unroller
// ============================================================================

// Unroll a loop using the global unroller with specified factor
fn global_unroll(loop: *LoopIR, factor: int64): *LoopIR {
    return unroll(&global_unroller, loop, factor)
}

// Unroll a loop using the global unroller with optimal factor
fn global_unroll_optimal(loop: *LoopIR): *LoopIR {
    return unroll_optimal(&global_unroller, loop)
}

// Analyze loop using global unroller settings
fn global_analyze_benefit(loop: *LoopIR, factor: int64): UnrollAnalysis {
    return analyze_unroll_benefit(loop, factor)
}

// ============================================================================
// Exports
// ============================================================================

// Statement struct
// LoopIR struct
// UnrollAnalysis struct
// LoopUnroller struct

// Functions:
// - statement_create, clone_statement, clone_statement_list
// - count_statements, append_statement_list
// - loop_ir_create, loop_get_body, loop_get_body_count, loop_set_body
// - loop_unroller_create, loop_unroller_create_default
// - can_unroll, perform_unroll, unroll, unroll_all
// - analyze_unroll_benefit, is_unroll_recommended, get_optimal_factor
// - unroll_optimal, partial_unroll, unroll_for_simd
// - has_known_iteration_count, get_effective_iteration_count
// - get_original_iteration_count, is_unrolled, get_unroll_factor, reset_unrolling
// - get_global_unroller, reset_global_unroller
// - global_unroll, global_unroll_optimal, global_analyze_benefit
