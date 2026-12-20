// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// typecheck.nc - Type Checker for NoodleCore
// Ported from typecheck.py (36KB, ~1000 lines)
// Created: 2026-03-05

include "type_inference.nc"
include "errors.nc"
include "collections.nc"

// ==================== TYPE CHECK RESULT ====================

struct TypeCheckResult {
    type_obj: Type
    is_valid: bool
    errors: List<NoodleError>
}

fn type_check_result_init(t: Type, valid: bool) -> TypeCheckResult {
    let result: TypeCheckResult
    result.type_obj = t
    result.is_valid = valid
    result.errors = list_new(8)
    return result
}

fn type_check_result_with_errors(t: Type, valid: bool, errs: List<NoodleError>) -> TypeCheckResult {
    let result: TypeCheckResult
    result.type_obj = t
    result.is_valid = valid
    result.errors = errs
    return result
}

// ==================== TYPE INFO ====================

struct TypeInfo {
    type_obj: Type
    is_mutable: bool
    location: SourceLocation
}

fn type_info_init(t: Type, mutable: bool) -> TypeInfo {
    let info: TypeInfo
    info.type_obj = t
    info.is_mutable = mutable
    return info
}

// ==================== FUNCTION INFO ====================

struct FunctionInfo {
    name: string
    type_obj: FunctionType
    parameters: List<string>
    location: SourceLocation
}

fn function_info_init(n: string, t: FunctionType, params: List<string>) -> FunctionInfo {
    let info: FunctionInfo
    info.name = n
    info.type_obj = t
    info.parameters = params
    return info
}

// ==================== TYPE REGISTRY ====================

struct TypeRegistry {
    variables: Dict<string, TypeInfo>
    functions: Dict<string, FunctionInfo>
    scopes: List<Dict<string, TypeInfo>>
}

fn type_registry_new() -> TypeRegistry {
    let reg: TypeRegistry
    reg.variables = dict_new<string, TypeInfo>()
    reg.functions = dict_new<string, FunctionInfo>()
    reg.scopes = list_new(8)
    return reg
}

fn type_registry_push_scope(reg: TypeRegistry) {
    let scope = dict_new<string, TypeInfo>()
    list_push(reg.scopes, scope)
}

fn type_registry_pop_scope(reg: TypeRegistry) {
    if list_len(reg.scopes) > 0 {
        list_pop(reg.scopes)
    }
}

fn type_registry_register_variable(reg: TypeRegistry, name: string, t: Type, mutable: bool) {
    let info = type_info_init(t, mutable)
    dict_set(reg.variables, name, info)
}

fn type_registry_lookup_variable(reg: TypeRegistry, name: string) -> TypeInfo {
    // Check current scope first
    let scope_count = list_len(reg.scopes)
    let i = scope_count - 1
    while i >= 0 {
        let scope = list_get(reg.scopes, i)
        if dict_has(scope, name) {
            return dict_get(scope, name)
        }
        i = i - 1
    }
    // Check global variables
    if dict_has(reg.variables, name) {
        return dict_get(reg.variables, name)
    }
    // Not found - return empty
    let empty: TypeInfo
    return empty
}

fn type_registry_register_function(reg: TypeRegistry, name: string, t: FunctionType, params: List<string>) {
    let info = function_info_init(name, t, params)
    dict_set(reg.functions, name, info)
}

fn type_registry_lookup_function(reg: TypeRegistry, name: string) -> FunctionInfo {
    if dict_has(reg.functions, name) {
        return dict_get(reg.functions, name)
    }
    let empty: FunctionInfo
    return empty
}

// ==================== TYPE CHECKER ====================

struct TypeChecker {
    registry: TypeRegistry
    inference: TypeInferenceEngine
    errors: List<NoodleError>
    warnings: List<NoodleError>
    current_function: string
    current_function_return_type: Type
}

fn type_checker_new() -> TypeChecker {
    let tc: TypeChecker
    tc.registry = type_registry_new()
    tc.inference = type_inference_engine_new()
    tc.errors = list_new(8)
    tc.warnings = list_new(8)
    tc.current_function = ""
    return tc
}

// ==================== STATEMENT TYPE CHECKERS ====================

fn type_checker_check_let_statement(tc: TypeChecker, name: string, annotated_type: Type, init_type: Type) -> TypeCheckResult {
    // Determine final type
    let final_type = init_type
    
    if type_is_valid(annotated_type) {
        // Verify initializer matches annotation
        let unify_result = type_inference_unify(tc.inference, annotated_type, init_type)
        if not unify_result.is_valid {
            // Type mismatch error
            let error = noodle_error_type_mismatch(annotated_type, init_type, "bij initialisatie van variabele")
            list_push(tc.errors, error)
            return type_check_result_with_errors(annotated_type, false, tc.errors)
        }
        final_type = type_inference_apply_subst(tc.inference, annotated_type)
    }
    
    // Register variable
    type_registry_register_variable(tc.registry, name, final_type, true)
    
    return type_check_result_init(final_type, true)
}

fn type_checker_check_assignment(tc: TypeChecker, target: string, value_type: Type) -> TypeCheckResult {
    // Look up variable
    let var_info = type_registry_lookup_variable(tc.registry, target)
    
    if not type_is_valid(var_info.type_obj) {
        // Undefined variable error
        let error = noodle_error_undefined_variable(target)
        list_push(tc.errors, error)
        return type_check_result_with_errors(get_unknown_type(), false, tc.errors)
    }
    
    // Check mutability
    if not var_info.is_mutable {
        let error = noodle_error_immutable_variable(target)
        list_push(tc.errors, error)
        return type_check_result_with_errors(var_info.type_obj, false, tc.errors)
    }
    
    // Unify types
    let unify_result = type_inference_unify(tc.inference, var_info.type_obj, value_type)
    if not unify_result.is_valid {
        let error = noodle_error_type_mismatch(var_info.type_obj, value_type, "bij toewijzing aan '" + target + "'")
        list_push(tc.errors, error)
        return type_check_result_with_errors(var_info.type_obj, false, tc.errors)
    }
    
    return type_check_result_init(var_info.type_obj, true)
}

fn type_checker_check_if_statement(tc: TypeChecker, cond_type: Type, then_type: Type, else_type: Type) -> TypeCheckResult {
    // Condition must be boolean
    let unify_result = type_inference_unify(tc.inference, cond_type, BOOL_TYPE())
    if not unify_result.is_valid {
        let error = noodle_error_type_mismatch(BOOL_TYPE(), cond_type, "in if-conditie")
        list_push(tc.errors, error)
    }
    
    // If both branches return a value, the if statement has a union type
    if type_is_valid(then_type) and type_is_valid(else_type) {
        let branch_unify = type_inference_unify(tc.inference, then_type, else_type)
        if branch_unify.is_valid {
            return type_check_result_init(then_type, true)
        }
        return type_check_result_init(union_type_new_two(then_type, else_type), true)
    }
    
    if type_is_valid(then_type) {
        return type_check_result_init(then_type, true)
    }
    return type_check_result_init(else_type, true)
}

fn type_checker_check_while_statement(tc: TypeChecker, cond_type: Type) -> TypeCheckResult {
    // Condition must be boolean
    let unify_result = type_inference_unify(tc.inference, cond_type, BOOL_TYPE())
    if not unify_result.is_valid {
        let error = noodle_error_type_mismatch(BOOL_TYPE(), cond_type, "in while-conditie")
        list_push(tc.errors, error)
    }
    
    return type_check_result_init(NONE_TYPE(), true)
}

fn type_checker_check_for_statement(tc: TypeChecker, cond_type: Type) -> TypeCheckResult {
    // Condition must be boolean
    let unify_result = type_inference_unify(tc.inference, cond_type, BOOL_TYPE())
    if not unify_result.is_valid {
        let error = noodle_error_type_mismatch(BOOL_TYPE(), cond_type, "in for-conditie")
        list_push(tc.errors, error)
    }
    
    return type_check_result_init(NONE_TYPE(), true)
}

fn type_checker_check_return_statement(tc: TypeChecker, value_type: Type) -> TypeCheckResult {
    if string_len(tc.current_function) == 0 {
        // Return outside function
        let error = noodle_error_return_outside_function()
        list_push(tc.errors, error)
        return type_check_result_with_errors(value_type, false, tc.errors)
    }
    
    // Check against declared return type
    if type_is_valid(tc.current_function_return_type) {
        let unify_result = type_inference_unify(tc.inference, tc.current_function_return_type, value_type)
        if not unify_result.is_valid {
            let error = noodle_error_type_mismatch(tc.current_function_return_type, value_type, "return type van functie")
            list_push(tc.errors, error)
            return type_check_result_with_errors(value_type, false, tc.errors)
        }
    }
    
    return type_check_result_init(value_type, true)
}

// ==================== EXPRESSION TYPE CHECKERS ====================

fn type_checker_check_binary_expression(tc: TypeChecker, left_type: Type, right_type: Type, op: string) -> TypeCheckResult {
    // Arithmetic operators: both sides must be int or float
    if op == "+" or op == "-" or op == "*" or op == "/" {
        // Try int first
        let left_int = type_inference_unify(tc.inference, left_type, INT_TYPE())
        let right_int = type_inference_unify(tc.inference, right_type, INT_TYPE())
        
        if left_int.is_valid and right_int.is_valid {
            return type_check_result_init(INT_TYPE(), true)
        }
        
        // Try float
        let left_float = type_inference_unify(tc.inference, left_type, FLOAT_TYPE())
        let right_float = type_inference_unify(tc.inference, right_type, FLOAT_TYPE())
        
        if left_float.is_valid and right_float.is_valid {
            return type_check_result_init(FLOAT_TYPE(), true)
        }
        
        let error = noodle_error_type_mismatch(INT_TYPE(), left_type, "in binaire expressie")
        list_push(tc.errors, error)
        return type_check_result_with_errors(get_unknown_type(), false, tc.errors)
    }
    
    // Comparison operators: return bool
    if op == "==" or op == "!=" or op == "<" or op == ">" or op == "<=" or op == ">=" {
        return type_check_result_init(BOOL_TYPE(), true)
    }
    
    // Logical operators: both sides must be bool
    if op == "and" or op == "or" {
        let left_bool = type_inference_unify(tc.inference, left_type, BOOL_TYPE())
        let right_bool = type_inference_unify(tc.inference, right_type, BOOL_TYPE())
        
        if left_bool.is_valid and right_bool.is_valid {
            return type_check_result_init(BOOL_TYPE(), true)
        }
        
        let error = noodle_error_type_mismatch(BOOL_TYPE(), left_type, "in logische expressie")
        list_push(tc.errors, error)
        return type_check_result_with_errors(get_unknown_type(), false, tc.errors)
    }
    
    return type_check_result_init(get_unknown_type(), false)
}

fn type_checker_check_unary_expression(tc: TypeChecker, operand_type: Type, op: string) -> TypeCheckResult {
    if op == "-" {
        // Negation: int or float
        let int_result = type_inference_unify(tc.inference, operand_type, INT_TYPE())
        if int_result.is_valid {
            return type_check_result_init(INT_TYPE(), true)
        }
        
        let float_result = type_inference_unify(tc.inference, operand_type, FLOAT_TYPE())
        if float_result.is_valid {
            return type_check_result_init(FLOAT_TYPE(), true)
        }
        
        let error = noodle_error_type_mismatch(INT_TYPE(), operand_type, "in unaire expressie")
        list_push(tc.errors, error)
        return type_check_result_with_errors(get_unknown_type(), false, tc.errors)
    }
    
    if op == "not" {
        // Logical not: must be bool
        let bool_result = type_inference_unify(tc.inference, operand_type, BOOL_TYPE())
        if bool_result.is_valid {
            return type_check_result_init(BOOL_TYPE(), true)
        }
        
        let error = noodle_error_type_mismatch(BOOL_TYPE(), operand_type, "in logische expressie")
        list_push(tc.errors, error)
        return type_check_result_with_errors(get_unknown_type(), false, tc.errors)
    }
    
    return type_check_result_init(get_unknown_type(), false)
}

fn type_checker_check_function_call(tc: TypeChecker, func_name: string, arg_types: List<Type>) -> TypeCheckResult {
    let func_info = type_registry_lookup_function(tc.registry, func_name)
    
    if not type_is_valid(func_info.type_obj.base) {
        let error = noodle_error_undefined_function(func_name)
        list_push(tc.errors, error)
        return type_check_result_with_errors(get_unknown_type(), false, tc.errors)
    }
    
    // Check argument count
    let expected_count = list_len(func_info.type_obj.param_types)
    let actual_count = list_len(arg_types)
    
    if expected_count != actual_count {
        let error = noodle_error_wrong_arg_count(func_name, expected_count, actual_count)
        list_push(tc.errors, error)
        return type_check_result_with_errors(func_info.type_obj.return_type, false, tc.errors)
    }
    
    // Check argument types
    let i = 0
    while i < actual_count {
        let expected = list_get(func_info.type_obj.param_types, i)
        let actual = list_get(arg_types, i)
        
        let unify_result = type_inference_unify(tc.inference, expected, actual)
        if not unify_result.is_valid {
            let error = noodle_error_type_mismatch(expected, actual, "in functie argument")
            list_push(tc.errors, error)
        }
        i = i + 1
    }
    
    return type_check_result_init(func_info.type_obj.return_type, true)
}

fn type_checker_check_identifier(tc: TypeChecker, name: string) -> TypeCheckResult {
    let var_info = type_registry_lookup_variable(tc.registry, name)
    
    if type_is_valid(var_info.type_obj) {
        return type_check_result_init(var_info.type_obj, true)
    }
    
    // Try function
    let func_info = type_registry_lookup_function(tc.registry, name)
    if type_is_valid(func_info.type_obj.base) {
        return type_check_result_init(func_info.type_obj.base, true)
    }
    
    let error = noodle_error_undefined_variable(name)
    list_push(tc.errors, error)
    return type_check_result_with_errors(get_unknown_type(), false, tc.errors)
}

fn type_checker_check_array_literal(tc: TypeChecker, element_types: List<Type>) -> TypeCheckResult {
    if list_len(element_types) == 0 {
        return type_check_result_init(array_type_new(get_unknown_type()), true)
    }
    
    // All elements should have the same type
    let first_type = list_get(element_types, 0)
    let i = 1
    while i < list_len(element_types) {
        let elem_type = list_get(element_types, i)
        let unify_result = type_inference_unify(tc.inference, first_type, elem_type)
        if not unify_result.is_valid {
            let error = noodle_error_type_mismatch(first_type, elem_type, "in array literal")
            list_push(tc.errors, error)
        }
        i = i + 1
    }
    
    return type_check_result_init(array_type_new(first_type), true)
}

fn type_checker_check_array_index(tc: TypeChecker, array_type: Type, index_type: Type) -> TypeCheckResult {
    // Index must be int
    let unify_result = type_inference_unify(tc.inference, index_type, INT_TYPE())
    if not unify_result.is_valid {
        let error = noodle_error_type_mismatch(INT_TYPE(), index_type, "in array index")
        list_push(tc.errors, error)
    }
    
    // Return element type
    if array_type.kind == TypeKind.ARRAY {
        return type_check_result_init(array_type.element_type, true)
    }
    
    return type_check_result_init(get_unknown_type(), false)
}

// ==================== LITERAL TYPE CHECKERS ====================

fn type_checker_check_number_literal(value: int) -> TypeCheckResult {
    return type_check_result_init(INT_TYPE(), true)
}

fn type_checker_check_float_literal(value: float) -> TypeCheckResult {
    return type_check_result_init(FLOAT_TYPE(), true)
}

fn type_checker_check_string_literal(value: string) -> TypeCheckResult {
    return type_check_result_init(STRING_TYPE(), true)
}

fn type_checker_check_boolean_literal(value: bool) -> TypeCheckResult {
    return type_check_result_init(BOOL_TYPE(), true)
}

fn type_checker_check_none_literal() -> TypeCheckResult {
    return type_check_result_init(NONE_TYPE(), true)
}

// ==================== PROGRAM TYPE CHECKER ====================

fn type_checker_check_program(tc: TypeChecker, statements: List<Any>) -> TypeCheckResult {
    // Type check all statements
    let i = 0
    while i < list_len(statements) {
        // Would dispatch to appropriate handler based on statement type
        // This is a simplified version - full version would handle all statement types
        i = i + 1
    }
    
    if list_len(tc.errors) > 0 {
        return type_check_result_with_errors(NONE_TYPE(), false, tc.errors)
    }
    
    return type_check_result_init(NONE_TYPE(), true)
}

// ==================== UTILITY FUNCTIONS ====================

fn type_checker_has_errors(tc: TypeChecker) -> bool {
    return list_len(tc.errors) > 0
}

fn type_checker_get_error_count(tc: TypeChecker) -> int {
    return list_len(tc.errors)
}

fn type_checker_clear_errors(tc: TypeChecker) {
    tc.errors = list_new(8)
}

fn type_checker_get_all_variables(tc: TypeChecker) -> Dict<string, TypeInfo> {
    return tc.registry.variables
}

fn type_checker_get_all_functions(tc: TypeChecker) -> Dict<string, FunctionInfo> {
    return tc.registry.functions
}
