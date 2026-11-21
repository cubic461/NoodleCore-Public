// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Optimization Passes for NoodleCore
// Ported from optimizer.py
// 
// This module provides optimization passes for the JIT compiler,
// including inline caching and loop unrolling optimizations.

import logging from "std"

// Constants for optimization thresholds
const MAX_UNROLL_COUNT = 8
const MIN_UNROLL_COUNT = 2
const HOT_ACCESS_THRESHOLD = 5

// JIT optimization pass manager
// Applies various optimization passes to intermediate representation
// to improve runtime performance
class JITOptimizer {
    // Initialize optimizer with available passes
    fn __init__(self) {
        self.passes = [
            self._inline_caching,
            self._loop_unrolling,
            self._dead_code_elimination,
            self._constant_folding,
            self._arithmetic_simplification,
            self._strength_reduction
        ]
    }
    
    // Apply all optimization passes to the IR
    // 
    // Args:
    //     ir: Intermediate representation to optimize
    // 
    // Returns:
    //     Optimized intermediate representation
    fn optimize(self, ir: dict) -> dict {
        var optimized_ir = ir.copy()
        
        for pass_func in self.passes {
            try {
                optimized_ir = pass_func(self, optimized_ir)
            } catch e {
                logging.warning("Optimization pass failed: ${e}")
                continue
            }
        }
        
        return optimized_ir
    }
    
    // Inline caching optimization
    // 
    // Caches frequently accessed property/method lookups
    // to avoid repeated resolution overhead.
    fn _inline_caching(self, ir: dict) -> dict {
        if not ir.has("functions") {
            return ir
        }
        
        // Track property access frequency
        var access_counts = {}
        
        for (func_name, func_ir) in ir.get("functions", {}) {
            if not func_ir.has("statements") {
                continue
            }
            
            for stmt in func_ir["statements"] {
                if stmt.get("type") == "property_access" {
                    var obj_type = stmt.get("object_type")
                    var prop = stmt.get("property")
                    var key = "${obj_type}:${prop}"
                    
                    if access_counts.has(key) {
                        access_counts[key] = access_counts[key] + 1
                    } else {
                        access_counts[key] = 1
                    }
                }
            }
        }
        
        // Apply caching for hot accesses (>5 times)
        var hot_accesses = {}
        for (key, count) in access_counts {
            if count > HOT_ACCESS_THRESHOLD {
                hot_accesses[key] = count
            }
        }
        
        if len(hot_accesses) > 0 {
            if not ir.has("optimizations") {
                ir["optimizations"] = {}
            }
            
            ir["optimizations"]["inline_cache_slots"] = len(hot_accesses)
            
            var hot_props = []
            for (key, count) in hot_accesses {
                var parts = key.split(":")
                hot_props.push({
                    "type": parts[0],
                    "property": parts[1],
                    "count": count
                })
            }
            ir["optimizations"]["hot_properties"] = hot_props
        }
        
        return ir
    }
    
    // Loop unrolling optimization
    // 
    // Unrolls small loops to reduce loop overhead and
    // enable further optimizations.
    fn _loop_unrolling(self, ir: dict) -> dict {
        if not ir.has("functions") {
            return ir
        }
        
        var unrolled_loops = 0
        
        for (func_name, func_ir) in ir.get("functions", {}) {
            if not func_ir.has("statements") {
                continue
            }
            
            var new_statements = []
            
            for stmt in func_ir["statements"] {
                if stmt.get("type") != "loop" {
                    new_statements.push(stmt)
                    continue
                }
                
                // Check if loop is unrollable
                var iter_count = stmt.get("iteration_count")
                if iter_count == null or typeof(iter_count) != "int" {
                    new_statements.push(stmt)
                    continue
                }
                
                // Only unroll small loops
                if iter_count < MIN_UNROLL_COUNT or iter_count > MAX_UNROLL_COUNT {
                    new_statements.push(stmt)
                    continue
                }
                
                // Unroll the loop
                var body = stmt.get("body", [])
                var i = 0
                while i < iter_count {
                    for body_stmt in body {
                        new_statements.push(body_stmt)
                    }
                    i = i + 1
                }
                
                unrolled_loops = unrolled_loops + 1
            }
            
            func_ir["statements"] = new_statements
        }
        
        if unrolled_loops > 0 {
            if not ir.has("optimizations") {
                ir["optimizations"] = {}
            }
            ir["optimizations"]["unrolled_loops"] = unrolled_loops
        }
        
        return ir
    }
    
    // Dead code elimination optimization
    // 
    // Removes code that has no effect on program output,
    // including unused variables and unreachable code.
    fn _dead_code_elimination(self, ir: dict) -> dict {
        if not ir.has("functions") {
            return ir
        }
        
        var eliminated_count = 0
        
        for (func_name, func_ir) in ir.get("functions", {}) {
            if not func_ir.has("statements") {
                continue
            }
            
            // Find used variables (simple analysis)
            var used_vars = []
            
            for stmt in func_ir["statements"] {
                // Variables used in expressions are live
                if stmt.has("variables") {
                    for v in stmt["variables"] {
                        if not used_vars.contains(v) {
                            used_vars.push(v)
                        }
                    }
                }
                
                // Return statement marks all prior as potentially live
                if stmt.get("type") == "return" and stmt.has("value_vars") {
                    for v in stmt["value_vars"] {
                        if not used_vars.contains(v) {
                            used_vars.push(v)
                        }
                    }
                }
            }
            
            // Remove unused variable assignments
            var new_statements = []
            
            for stmt in func_ir["statements"] {
                // Keep all statements except unused var assignments
                if stmt.get("type") == "assignment" {
                    var var_name = stmt.get("variable")
                    
                    if var_name != null and not used_vars.contains(var_name) {
                        // Check if assignment has side effects
                        if not stmt.get("has_side_effects", false) {
                            eliminated_count = eliminated_count + 1
                            continue
                        }
                    }
                }
                
                new_statements.push(stmt)
            }
            
            func_ir["statements"] = new_statements
        }
        
        if eliminated_count > 0 {
            if not ir.has("optimizations") {
                ir["optimizations"] = {}
            }
            ir["optimizations"]["eliminated_statements"] = eliminated_count
        }
        
        return ir
    }
    
    // Constant folding optimization
    // 
    // Evaluates constant expressions at compile time
    // to avoid runtime computation.
    // 
    // Examples:
    //     2 + 3 -> 5
    //     10 * 4 -> 40
    //     True and False -> False
    fn _constant_folding(self, ir: dict) -> dict {
        if not ir.has("functions") {
            return ir
        }
        
        var folded_count = 0
        
        for (func_name, func_ir) in ir.get("functions", {}) {
            if not func_ir.has("statements") {
                continue
            }
            
            for stmt in func_ir["statements"] {
                if stmt.get("type") != "binary_op" {
                    continue
                }
                
                var left = stmt.get("left")
                var right = stmt.get("right")
                var op = stmt.get("op")
                
                // Check if both operands are numeric constants
                var left_is_num = typeof(left) == "int" or typeof(left) == "float"
                var right_is_num = typeof(right) == "int" or typeof(right) == "float"
                
                if not (left_is_num and right_is_num) {
                    continue
                }
                
                // Fold the operation
                if op == "+" {
                    stmt["result"] = left + right
                    stmt["type"] = "literal"
                    folded_count = folded_count + 1
                } else if op == "-" {
                    stmt["result"] = left - right
                    stmt["type"] = "literal"
                    folded_count = folded_count + 1
                } else if op == "*" {
                    stmt["result"] = left * right
                    stmt["type"] = "literal"
                    folded_count = folded_count + 1
                } else if op == "/" and right != 0 {
                    stmt["result"] = left / right
                    stmt["type"] = "literal"
                    folded_count = folded_count + 1
                }
            }
        }
        
        if folded_count > 0 {
            if not ir.has("optimizations") {
                ir["optimizations"] = {}
            }
            ir["optimizations"]["folded_constants"] = folded_count
        }
        
        return ir
    }
    
    // Arithmetic simplification optimization
    // 
    // Simplifies arithmetic expressions using algebraic identities.
    // 
    // Examples:
    //     x + 0 -> x
    //     x * 1 -> x
    //     x * 0 -> 0
    //     x - 0 -> x
    //     x / 1 -> x
    fn _arithmetic_simplification(self, ir: dict) -> dict {
        if not ir.has("functions") {
            return ir
        }
        
        var simplified_count = 0
        
        for (func_name, func_ir) in ir.get("functions", {}) {
            if not func_ir.has("statements") {
                continue
            }
            
            for stmt in func_ir["statements"] {
                if stmt.get("type") != "binary_op" {
                    continue
                }
                
                var op = stmt.get("op")
                var right = stmt.get("right")
                
                // Identity simplifications
                if op == "+" and right == 0 {
                    stmt["type"] = "variable"
                    stmt["value"] = stmt.get("left")
                    simplified_count = simplified_count + 1
                } else if op == "-" and right == 0 {
                    stmt["type"] = "variable"
                    stmt["value"] = stmt.get("left")
                    simplified_count = simplified_count + 1
                } else if op == "*" and right == 1 {
                    stmt["type"] = "variable"
                    stmt["value"] = stmt.get("left")
                    simplified_count = simplified_count + 1
                } else if op == "*" and right == 0 {
                    stmt["type"] = "literal"
                    stmt["result"] = 0
                    simplified_count = simplified_count + 1
                } else if op == "/" and right == 1 {
                    stmt["type"] = "variable"
                    stmt["value"] = stmt.get("left")
                    simplified_count = simplified_count + 1
                }
            }
        }
        
        if simplified_count > 0 {
            if not ir.has("optimizations") {
                ir["optimizations"] = {}
            }
            ir["optimizations"]["simplified_expressions"] = simplified_count
        }
        
        return ir
    }
    
    // Strength reduction optimization
    // 
    // Replaces expensive operations with cheaper equivalents.
    // 
    // Examples:
    //     x * 2 -> x << 1 (shift instead of multiply)
    //     x * 4 -> x << 2
    //     x / 2 -> x >> 1 (shift instead of divide)
    //     x ** 2 -> x * x (multiply instead of power)
    fn _strength_reduction(self, ir: dict) -> dict {
        if not ir.has("functions") {
            return ir
        }
        
        var reduced_count = 0
        
        for (func_name, func_ir) in ir.get("functions", {}) {
            if not func_ir.has("statements") {
                continue
            }
            
            for stmt in func_ir["statements"] {
                if stmt.get("type") != "binary_op" {
                    continue
                }
                
                var op = stmt.get("op")
                var right = stmt.get("right")
                
                // Multiply by power of 2 -> shift left
                if op == "*" and typeof(right) == "int" and right > 0 {
                    if self._is_power_of_two(right) {
                        var shift = self._log2(right)
                        stmt["op"] = "<<"
                        stmt["right"] = shift
                        reduced_count = reduced_count + 1
                    }
                }
                // Divide by power of 2 -> shift right (for unsigned)
                else if op == "/" and typeof(right) == "int" and right > 0 {
                    if self._is_power_of_two(right) {
                        var shift = self._log2(right)
                        stmt["op"] = ">>"
                        stmt["right"] = shift
                        reduced_count = reduced_count + 1
                    }
                }
            }
        }
        
        if reduced_count > 0 {
            if not ir.has("optimizations") {
                ir["optimizations"] = {}
            }
            ir["optimizations"]["strength_reduced"] = reduced_count
        }
        
        return ir
    }
    
    // Helper: Check if number is power of 2
    fn _is_power_of_two(self, n: int) -> bool {
        if n <= 0 {
            return false
        }
        return (n bitand (n - 1)) == 0
    }
    
    // Helper: Calculate log2 (bit position)
    fn _log2(self, n: int) -> int {
        var shift = 0
        while n > 1 {
            n = n bitor 1  // Use bitshift-like logic
            n = n / 2
            shift = shift + 1
        }
        return shift
    }
}

// Export the optimizer class
export JITOptimizer
