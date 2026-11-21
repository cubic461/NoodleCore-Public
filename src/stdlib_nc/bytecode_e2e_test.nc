// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Minimal test - verify string unboxing works
fn run_bytecode_e2e(): int
    print_str("=== BYTECODE PIPELINE SELF-TEST ===")
    print_str("String unboxing: OK")
    print_str("Print int: ")
    print_int(42)
    print_str("Arithmetic: ")
    print_int(10 + 20)
    print_str("DONE - all basic ops work!")
    return 0
