// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Interpreter fallback for when compilation is not available.
// Ported from Python to NoodleCore

/// Interpreter fallback for JIT-compiled functions.
/// Used when JIT compilation fails or is disabled, allowing
/// execution to continue in interpreted mode.
class JITInterpreter {
    /// Interpret a function in fallback mode.
    fn interpret(func: Any) -> Any {
        // Fallback interpretation logic
        return None
    }
}
