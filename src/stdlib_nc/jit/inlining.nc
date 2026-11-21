// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Inlining Pass
// Function inlining optimization for the NoodleCore JIT compiler.

use logging

// Function inlining optimization pass.
// Inlining replaces a function call site with the body of the called function,
// eliminating call overhead and enabling further optimizations.
class Inliner {
    // Maximum nesting depth for recursive inlining
    max_inline_depth: int
    // Maximum number of IR nodes in callee to consider for inlining
    max_callee_size: int
    // Current inline depth counter
    _inline_depth: int = 0

    // Initialize the inliner.
    // max_inline_depth: Maximum nesting depth for recursive inlining
    // max_callee_size: Maximum number of IR nodes in callee to consider for inlining
    fn init(max_inline_depth: int = 3, max_callee_size: int = 100) {
        self.max_inline_depth = max_inline_depth
        self.max_callee_size = max_callee_size
        self._inline_depth = 0
    }

    // Inline a callee function into the caller at call sites.
    // caller: The function containing the call site (IR representation)
    // callee: The function to be inlined (IR representation)
    // Returns: Modified caller with inlined callee body, or None if inlining not possible
    fn inline(caller: Any, callee: Any) -> Option<Any> {
        // Check inline depth to prevent infinite recursion
        if self._inline_depth >= self.max_inline_depth {
            logger.debug("Max inline depth (" + str(self.max_inline_depth) + ") reached, skipping")
            return None
        }

        // Validate inputs
        if caller == None or callee == None {
            logger.warning("Caller or callee is None, cannot inline")
            return None
        }

        // Check if callee is suitable for inlining
        if not self._should_inline(caller, callee) {
            return None
        }

        self._inline_depth += 1

        // Perform the actual inlining transformation
        result = None
        try {
            result = self._perform_inline(caller, callee)
            callee_name = callee.name if hasattr(callee, "name") else "<unknown>"
            caller_name = caller.name if hasattr(caller, "name") else "<unknown>"
            logger.debug("Successfully inlined " + callee_name + " into " + caller_name)
        } catch e {
            logger.error("Inlining failed: " + str(e))
            result = None
        } finally {
            self._inline_depth -= 1
        }

        return result
    }

    // Determine if a callee should be inlined into the caller.
    // caller: The calling function
    // callee: The function to potentially inline
    // Returns: True if inlining should proceed, False otherwise
    fn _should_inline(caller: Any, callee: Any) -> bool {
        // Don't inline recursive calls directly
        caller_name = caller.name if hasattr(caller, "name") else None
        callee_name = callee.name if hasattr(callee, "name") else None

        if caller_name != None and callee_name != None and caller_name == callee_name {
            logger.debug("Skipping recursive inline of " + caller_name)
            return false
        }

        // Check callee size if available
        callee_size = callee.size if hasattr(callee, "size") else None
        if callee_size == None {
            callee_size = callee.instruction_count if hasattr(callee, "instruction_count") else None
        }
        
        if callee_size != None and callee_size > self.max_callee_size {
            logger.debug("Callee too large (" + str(callee_size) + " > " + str(self.max_callee_size) + "), skipping")
            return false
        }

        // Check if callee is marked as no-inline
        if hasattr(callee, "no_inline") and callee.no_inline {
            logger.debug("Callee marked as no-inline")
            return false
        }

        return true
    }

    // Perform the actual inlining transformation.
    // This method should be implemented based on the specific IR structure
    // used by the NoodleCore JIT compiler.
    // caller: The calling function
    // callee: The function to inline
    // Returns: The modified caller with callee inlined
    fn _perform_inline(caller: Any, callee: Any) -> Any {
        // Placeholder implementation - actual logic depends on IR structure
        // This would typically involve:
        // 1. Finding call sites in caller
        // 2. Mapping callee parameters to caller arguments
        // 3. Cloning callee body
        // 4. Replacing call sites with cloned body
        // 5. Fixing up return values

        // For now, return the caller unchanged
        // TODO: Implement based on actual IR structure
        return caller
    }

    // Inline multiple callees into the caller.
    // caller: The function to inline into
    // callees: List of functions to inline
    // Returns: Modified caller with all suitable callees inlined
    fn inline_all(caller: Any, callees: list) -> Any {
        result = caller
        for callee in callees {
            if result != None {
                inlined = self.inline(result, callee)
                if inlined != None {
                    result = inlined
                }
            }
        }
        return result
    }
}
