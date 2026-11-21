// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// test_validator.nc - Test suite for NIR Validator
// TICKET-178: Complete validator.nc implementation

use "validator.nc"
use "nir_converter.nc"
use "memory.nc"

// ========================================
// TEST HELPERS
// ========================================

var tests_passed: int64 = 0
var tests_failed: int64 = 0

fn test_start(name: *int8): void {
    print("Testing: ")
    print(name)
    print("... ")
}

fn test_pass(): void {
    print("[PASS]\n")
    tests_passed = tests_passed + 1
}

fn test_fail(reason: *int8): void {
    print("[FAIL] ")
    print(reason)
    print("\n")
    tests_failed = tests_failed + 1
}

// ========================================
// TEST: VALIDATE EMPTY MODULE
// ========================================

fn test_empty_module(): void {
    test_start("Empty module validation")
    
    var module: *NIRModule = nir_create_module()
    var result: ValidationResult
    val_result_init(result)
    
    var is_valid: bool = validate_module(module, result)
    
    if is_valid {
        test_pass()
    } else {
        test_fail("Empty module should be valid")
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: VALIDATE SIMPLE FUNCTION
// ========================================

fn test_simple_function(): void {
    test_start("Simple function validation")
    
    // Create module with main function
    var module: *NIRModule = nir_create_module()
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("main", return_type)
    
    // Create entry block
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // Add return 0
    var ret: *NIRInstruction = nir_return(nir_int_literal(0))
    nir_append_inst(entry, ret)
    
    nir_add_function(module, func)
    
    // Validate
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if is_valid {
        test_pass()
    } else {
        test_fail("Simple function should be valid")
        val_print_report(result)
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: DETECT UNDEFINED VARIABLE
// ========================================

fn test_undefined_variable(): void {
    test_start("Undefined variable detection")
    
    // Create module with function using undefined variable
    var module: *NIRModule = nir_create_module()
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("test", return_type)
    
    // Create entry block
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // Add arithmetic with undefined variable
    var dest: *NIROperand = nir_register("result")
    var undef: *NIROperand = nir_register("undefined_var")
    var lit: *NIROperand = nir_int_literal(5)
    
    var add: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.ADD, dest, undef, lit)
    nir_append_inst(entry, add)
    
    // Add return
    var ret: *NIRInstruction = nir_return(dest)
    nir_append_inst(entry, ret)
    
    nir_add_function(module, func)
    
    // Validate - should detect undefined variable
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if !is_valid && val_has_error_code(result, "TYPE_UNDEF_VAR") {
        test_pass()
    } else {
        test_fail("Should detect undefined variable")
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: DETECT MISSING TERMINATOR
// ========================================

fn test_missing_terminator(): void {
    test_start("Missing terminator detection")
    
    // Create module with function lacking terminator
    var module: *NIRModule = nir_create_module()
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("test", return_type)
    
    // Create entry block WITHOUT terminator
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // Add some instruction but no terminator
    var dest: *NIROperand = nir_register("x")
    var alloc: *NIRInstruction = nir_alloc(dest, nir_primitive_type(NIRPrimitiveType.I64))
    nir_append_inst(entry, alloc)
    
    nir_add_function(module, func)
    
    // Validate - should detect missing terminator
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if !is_valid && val_has_error_code(result, "CFG_NO_TERMINATOR") {
        test_pass()
    } else {
        test_fail("Should detect missing terminator")
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: DETECT INVALID BRANCH TARGET
// ========================================

fn test_invalid_branch_target(): void {
    test_start("Invalid branch target detection")
    
    // Create module with function branching to non-existent block
    var module: *NIRModule = nir_create_module()
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("test", return_type)
    
    // Create entry block
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // Add branch to non-existent block
    var br: *NIRInstruction = nir_branch("nonexistent")
    nir_append_inst(entry, br)
    
    nir_add_function(module, func)
    
    // Validate - should detect invalid target
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if !is_valid && val_has_error_code(result, "CFG_INVALID_TARGET") {
        test_pass()
    } else {
        test_fail("Should detect invalid branch target")
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: VALIDATE FUNCTION WITH PARAMETERS
// ========================================

fn test_function_with_params(): void {
    test_start("Function with parameters")
    
    // Create module with function taking parameters
    var module: *NIRModule = nir_create_module()
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("add", return_type)
    
    // Add parameters
    nir_add_param(func, "a", nir_primitive_type(NIRPrimitiveType.I64))
    nir_add_param(func, "b", nir_primitive_type(NIRPrimitiveType.I64))
    
    // Create entry block
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // Add a + b
    var dest: *NIROperand = nir_register("result")
    var a: *NIROperand = nir_register("a")
    var b: *NIROperand = nir_register("b")
    
    var add: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.ADD, dest, a, b)
    nir_append_inst(entry, add)
    
    // Return result
    var ret: *NIRInstruction = nir_return(dest)
    nir_append_inst(entry, ret)
    
    nir_add_function(module, func)
    
    // Validate - should be valid
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if is_valid {
        test_pass()
    } else {
        test_fail("Function with params should be valid")
        val_print_report(result)
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: DETECT MULTIPLE SSA DEFS (STRICT)
// ========================================

fn test_multiple_ssa_defs(): void {
    test_start("Multiple SSA definitions (strict mode)")
    
    // Create module with function defining same variable twice
    var module: *NIRModule = nir_create_module()
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("test", return_type)
    
    // Create entry block
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // First definition
    var x: *NIROperand = nir_register("x")
    var lit1: *NIROperand = nir_int_literal(5)
    var def1: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.ADD, x, lit1, lit1)
    nir_append_inst(entry, def1)
    
    // Second definition of same variable (SSA violation)
    var lit2: *NIROperand = nir_int_literal(10)
    var def2: *NIRInstruction = nir_arithmetic(NIRArithmeticOp.ADD, x, lit2, lit2)
    nir_append_inst(entry, def2)
    
    // Return
    var ret: *NIRInstruction = nir_return(x)
    nir_append_inst(entry, ret)
    
    nir_add_function(module, func)
    
    // Validate with strict SSA - should detect violation
    var result: ValidationResult
    val_result_init(result)
    var validator: NIRValidator
    val_init(validator)
    val_set_strict_ssa(validator, true)
    val_validate_module(validator, module, result)
    
    if !result.is_valid && val_has_error_code(result, "SSA_MULTIPLE_DEFS") {
        test_pass()
    } else {
        test_fail("Should detect multiple SSA definitions")
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: CONDITIONAL BRANCH
// ========================================

fn test_conditional_branch(): void {
    test_start("Conditional branch validation")
    
    // Create module with if/else
    var module: *NIRModule = nir_create_module()
    var return_type: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var func: *NIRFunction = nir_create_function("test", return_type)
    
    // Entry block
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(func, entry)
    
    // Create condition
    var cond: *NIROperand = nir_int_literal(1)  // true
    var cond_br: *NIRInstruction = nir_cond_branch(cond, "then", "else")
    nir_append_inst(entry, cond_br)
    
    // Then block
    var then_block: *NIRBasicBlock = nir_create_block("then")
    nir_add_block(func, then_block)
    var then_val: *NIROperand = nir_int_literal(1)
    var then_br: *NIRInstruction = nir_branch("end")
    nir_append_inst(then_block, then_br)
    
    // Else block
    var else_block: *NIRBasicBlock = nir_create_block("else")
    nir_add_block(func, else_block)
    var else_val: *NIROperand = nir_int_literal(0)
    var else_br: *NIRInstruction = nir_branch("end")
    nir_append_inst(else_block, else_br)
    
    // End block
    var end_block: *NIRBasicBlock = nir_create_block("end")
    nir_add_block(func, end_block)
    var ret: *NIRInstruction = nir_return(then_val)
    nir_append_inst(end_block, ret)
    
    nir_add_function(module, func)
    
    // Validate
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if is_valid {
        test_pass()
    } else {
        test_fail("Conditional branch should be valid")
        val_print_report(result)
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: FUNCTION CALL VALIDATION
// ========================================

fn test_function_call(): void {
    test_start("Function call validation")
    
    // Create module with two functions
    var module: *NIRModule = nir_create_module()
    
    // Helper function
    var helper_ret: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var helper: *NIRFunction = nir_create_function("helper", helper_ret)
    nir_add_param(helper, "x", nir_primitive_type(NIRPrimitiveType.I64))
    
    var helper_entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(helper, helper_entry)
    var helper_ret_inst: *NIRInstruction = nir_return(nir_register("x"))
    nir_append_inst(helper_entry, helper_ret_inst)
    nir_add_function(module, helper)
    
    // Main function
    var main_ret: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var main: *NIRFunction = nir_create_function("main", main_ret)
    
    var main_entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(main, main_entry)
    
    // Call helper(42)
    var dest: *NIROperand = nir_register("result")
    var arg: *NIRCallArg = mem_alloc(sizeof(NIRCallArg)) as *NIRCallArg
    arg.value = nir_int_literal(42)
    arg.next = null
    
    var call: *NIRInstruction = nir_call(dest, "helper", arg, 1)
    nir_append_inst(main_entry, call)
    
    var ret: *NIRInstruction = nir_return(dest)
    nir_append_inst(main_entry, ret)
    
    nir_add_function(module, main)
    
    // Validate
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if is_valid {
        test_pass()
    } else {
        test_fail("Function call should be valid")
        val_print_report(result)
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: DETECT UNDEFINED FUNCTION CALL
// ========================================

fn test_undefined_function_call(): void {
    test_start("Undefined function call detection")
    
    // Create module calling non-existent function
    var module: *NIRModule = nir_create_module()
    
    var main_ret: *NIRType = nir_primitive_type(NIRPrimitiveType.I64)
    var main: *NIRFunction = nir_create_function("main", main_ret)
    
    var entry: *NIRBasicBlock = nir_create_block("entry")
    nir_add_block(main, entry)
    
    // Call undefined function
    var dest: *NIROperand = nir_register("result")
    var call: *NIRInstruction = nir_call(dest, "undefined_func", null, 0)
    nir_append_inst(entry, call)
    
    var ret: *NIRInstruction = nir_return(dest)
    nir_append_inst(entry, ret)
    
    nir_add_function(module, main)
    
    // Validate - should detect undefined function
    var result: ValidationResult
    val_result_init(result)
    var is_valid: bool = validate_module(module, result)
    
    if !is_valid && val_has_error_code(result, "TYPE_UNDEF_FUNC") {
        test_pass()
    } else {
        test_fail("Should detect undefined function")
    }
    
    nir_free_module(module)
}

// ========================================
// TEST: ERROR REPORTING
// ========================================

fn test_error_reporting(): void {
    test_start("Error reporting")
    
    var result: ValidationResult
    val_result_init(result)
    
    // Add some errors
    val_add_error(result, "TEST_ERROR_1", "First test error", "test_func", 10, "context1")
    val_add_error(result, "TEST_ERROR_2", "Second test error", "test_func", 20, null)
    val_add_warning(result, "TEST_WARN", "Test warning", "test_func", 5, null)
    
    // Verify counts
    if result.error_count == 2 && result.warning_count == 1 && !result.is_valid {
        // Check error lookup
        if val_has_error_code(result, "TEST_ERROR_1") && 
           val_count_errors_by_code(result, "TEST_ERROR_1") == 1 {
            test_pass()
        } else {
            test_fail("Error code lookup failed")
        }
    } else {
        test_fail("Error/warning counts incorrect")
    }
}

// ========================================
// RUN ALL TESTS
// ========================================

fn run_validator_tests(): void {
    print("\n========================================\n")
    print("NIR Validator Test Suite\n")
    print("========================================\n\n")
    
    tests_passed = 0
    tests_failed = 0
    
    // Run tests
    test_empty_module()
    test_simple_function()
    test_undefined_variable()
    test_missing_terminator()
    test_invalid_branch_target()
    test_function_with_params()
    test_multiple_ssa_defs()
    test_conditional_branch()
    test_function_call()
    test_undefined_function_call()
    test_error_reporting()
    
    // Summary
    print("\n========================================\n")
    print("Test Results:\n")
    print("  Passed: ")
    print(int_to_str(tests_passed))
    print("\n  Failed: ")
    print(int_to_str(tests_failed))
    print("\n========================================\n")
    
    if tests_failed == 0 {
        print("\n[OK] All tests passed!\n")
    } else {
        print("\n[ERROR] Some tests failed\n")
    }
}

// Entry point
fn main(): int64 {
    run_validator_tests()
    return tests_failed > 0 ? 1 : 0
}
