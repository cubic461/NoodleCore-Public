// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Type Inference for NoodleCore
//
// Provides static type inference for JIT compilation optimization.
// Infers types from AST/IR to enable better code generation
// and ahead-of-time optimizations.
//
// Project: NoodleCore
// Author: Michael van Erp
// Created: 2026-02-19
// Ported to .nc: 2026-03-03

// ============================================================================
// Type System
// ============================================================================

// Basic inferred types for Noodle JIT
enum InferredType {
    unknown,
    none,
    bool,
    int,
    float,
    string,
    list,
    dict,
    tuple,
    set,
    function,
    class,
    object,
    any
}

// Detailed type information for a variable or expression
struct TypeInfo {
    primary_type: InferredType = InferredType.unknown,
    element_type: InferredType? = null,      // For containers
    key_type: InferredType? = null,          // For dicts
    return_type: InferredType? = null,       // For functions
    param_types: list<InferredType>? = null, // For functions
    class_name: string? = null,              // For class instances
    is_nullable: bool = false,
    is_mutable: bool = true,
    confidence: float = 1.0                  // 0.0 to 1.0
}

// String representation of TypeInfo
fn type_info_to_string(self: TypeInfo) -> string {
    if self.primary_type == InferredType.unknown {
        return "unknown"
    }
    if self.primary_type == InferredType.list and self.element_type != null {
        return "list[" + self.element_type.to_string() + "]"
    }
    if self.primary_type == InferredType.dict and self.key_type != null and self.element_type != null {
        return "dict[" + self.key_type.to_string() + ", " + self.element_type.to_string() + "]"
    }
    if self.primary_type == InferredType.function and self.return_type != null {
        params = ""
        if self.param_types != null {
            params = self.param_types.map(p => p.to_string()).join(", ")
        }
        return "(" + params + ") -> " + self.return_type.to_string()
    }
    if self.primary_type == InferredType.class and self.class_name != null {
        return self.class_name
    }
    return self.primary_type.to_string()
}

// Type environment for tracking variable types in scope
struct TypeEnvironment {
    variables: dict<string, TypeInfo> = {},
    parent: TypeEnvironment? = null
}

// Look up variable type, checking parent scopes
fn env_get(self: TypeEnvironment, name: string) -> TypeInfo? {
    if name in self.variables {
        return self.variables[name]
    }
    if self.parent != null {
        return self.parent.get(name)
    }
    return null
}

// Set variable type in current scope
fn env_set(self: TypeEnvironment, name: string, type_info: TypeInfo) -> void {
    self.variables[name] = type_info
}

// Update variable type, merging with existing if needed
fn env_update(self: TypeEnvironment, name: string, type_info: TypeInfo) -> void {
    existing = self.get(name)
    if existing != null {
        // Merge types - use less specific if conflict
        merged = merge_types(existing, type_info)
        self.variables[name] = merged
    } else {
        self.variables[name] = type_info
    }
}

// Merge two type infos, returning most specific common type
fn merge_types(t1: TypeInfo, t2: TypeInfo) -> TypeInfo {
    if t1.primary_type == t2.primary_type {
        return t1
    }
    
    // Both numeric -> prefer float for safety
    if (t1.primary_type == InferredType.int or t1.primary_type == InferredType.float) and
       (t2.primary_type == InferredType.int or t2.primary_type == InferredType.float) {
        return TypeInfo(primary_type = InferredType.float)
    }
    
    // Conflicting types -> unknown
    return TypeInfo(primary_type = InferredType.unknown)
}

// Create a new child scope
fn env_push_scope(self: TypeEnvironment) -> TypeEnvironment {
    return TypeEnvironment(parent = self)
}

// Create a copy of this environment
fn env_copy(self: TypeEnvironment) -> TypeEnvironment {
    return TypeEnvironment(
        variables = self.variables.copy(),
        parent = self.parent
    )
}

// ============================================================================
// Type Inferencer
// ============================================================================

// Static type inference for JIT compilation
// Analyzes functions and their usage patterns to infer types,
// enabling better code generation and optimization
class TypeInferencer {
    _type_cache: dict<string, dict<string, TypeInfo>> = {}
    _global_env: TypeEnvironment = TypeEnvironment()
    _builtin_types: dict<string, TypeInfo> = init_builtins()
    
    // Initialize builtin type information
    fn init_builtins() -> dict<string, TypeInfo> {
        return {
            "int": TypeInfo(primary_type = InferredType.class, class_name = "int"),
            "float": TypeInfo(primary_type = InferredType.class, class_name = "float"),
            "str": TypeInfo(primary_type = InferredType.class, class_name = "str"),
            "bool": TypeInfo(primary_type = InferredType.class, class_name = "bool"),
            "list": TypeInfo(primary_type = InferredType.class, class_name = "list"),
            "dict": TypeInfo(primary_type = InferredType.class, class_name = "dict"),
            "set": TypeInfo(primary_type = InferredType.class, class_name = "set"),
            "tuple": TypeInfo(primary_type = InferredType.class, class_name = "tuple"),
            "len": TypeInfo(
                primary_type = InferredType.function,
                param_types = [InferredType.any],
                return_type = InferredType.int
            ),
            "print": TypeInfo(
                primary_type = InferredType.function,
                param_types = [InferredType.any],
                return_type = InferredType.none
            ),
            "range": TypeInfo(
                primary_type = InferredType.function,
                param_types = [InferredType.int, InferredType.int],
                return_type = InferredType.object
            )
        }
    }
    
    // Infer types for all variables in a function
    // Returns: Dictionary mapping variable names to their inferred types
    fn infer(self, func: any) -> dict<string, TypeInfo> {
        if func == null {
            return {}
        }
        
        // Check cache
        func_name = self.get_func_name(func)
        if func_name != null and func_name in self._type_cache {
            return self._type_cache[func_name]
        }
        
        // Create type environment for function
        env = TypeEnvironment(parent = self._global_env)
        
        // Add builtin types
        for name, type_info in self._builtin_types {
            env.set(name, type_info)
        }
        
        // Analyze function parameters
        params = self.get_params(func)
        param_types = self.infer_param_types(func, params)
        for i, param in params.enumerate() {
            env.set(param, param_types[i])
        }
        
        // Analyze function body
        body = self.get_body(func)
        if body != null {
            self.infer_statements(body, env)
        }
        
        // Cache results
        result = env.variables.copy()
        if func_name != null {
            self._type_cache[func_name] = result
        }
        
        return result
    }
    
    // Infer the return type of a function
    fn infer_return_type(self, func: any) -> TypeInfo {
        if func == null {
            return TypeInfo(primary_type = InferredType.unknown)
        }
        
        // Analyze function for return statements
        env = TypeEnvironment(parent = self._global_env)
        returns = self.collect_return_types(func, env)
        
        if returns.is_empty() {
            return TypeInfo(primary_type = InferredType.none)
        }
        
        // Merge all return types
        result = returns[0]
        for rt in returns[1..] {
            result = self.merge_type_infos(result, rt)
        }
        
        return result
    }
    
    // Infer the type of an expression
    fn infer_expression(self, expr: any, env: TypeEnvironment? = null) -> TypeInfo {
        if env == null {
            env = self._global_env
        }
        
        if expr == null {
            return TypeInfo(primary_type = InferredType.none)
        }
        
        expr_type = self.get_expr_type(expr)
        
        match expr_type {
            "literal" => return self.infer_literal(expr),
            "variable" => return self.infer_variable(expr, env),
            "binary" => return self.infer_binary_op(expr, env),
            "unary" => return self.infer_unary_op(expr, env),
            "call" => return self.infer_call(expr, env),
            "subscript" => return self.infer_subscript(expr, env),
            "attribute" => return self.infer_attribute(expr, env),
            "list" => return self.infer_list_literal(expr, env),
            "dict" => return self.infer_dict_literal(expr, env),
            "tuple" => return self.infer_tuple_literal(expr, env),
            _ => return TypeInfo(primary_type = InferredType.unknown)
        }
    }
    
    // ========================================================================
    // Internal Methods
    // ========================================================================
    
    // Extract function name from AST/IR
    fn get_func_name(self, func: any) -> string? {
        if func is dict {
            return func.get("name")
        }
        if func has "name" {
            return func.name
        }
        return null
    }
    
    // Extract parameter names from function
    fn get_params(self, func: any) -> list<string> {
        if func is dict {
            params = func.get("params", [])
            return params.map((p, i) => {
                if p is dict {
                    return p.get("name", "param" + i.to_string())
                }
                return p.to_string()
            })
        }
        if func has "params" {
            return func.params.map(p => {
                if p has "name" {
                    return p.name
                }
                return p.to_string()
            })
        }
        return []
    }
    
    // Extract function body statements
    fn get_body(self, func: any) -> list<any>? {
        if func is dict {
            return func.get("body", [])
        }
        if func has "body" {
            if func.body is list {
                return func.body
            }
            return [func.body]
        }
        return null
    }
    
    // Infer types for function parameters
    fn infer_param_types(self, func: any, params: list<string>) -> list<TypeInfo> {
        // Check for explicit type annotations
        if func is dict {
            param_list = func.get("params", [])
            types = []
            for p in param_list {
                if p is dict and p has "type" {
                    types.append(self.parse_type_annotation(p["type"]))
                } else {
                    types.append(TypeInfo(primary_type = InferredType.unknown))
                }
            }
            return types
        }
        
        // No annotations - return unknown for all
        return params.map(_ => TypeInfo(primary_type = InferredType.unknown))
    }
    
    // Parse a type annotation string into TypeInfo
    fn parse_type_annotation(self, annotation: string) -> TypeInfo {
        if annotation == null or annotation == "" {
            return TypeInfo(primary_type = InferredType.unknown)
        }
        
        annotation = annotation.strip().lower()
        
        type_map = {
            "int": TypeInfo(primary_type = InferredType.int),
            "float": TypeInfo(primary_type = InferredType.float),
            "str": TypeInfo(primary_type = InferredType.string),
            "string": TypeInfo(primary_type = InferredType.string),
            "bool": TypeInfo(primary_type = InferredType.bool),
            "list": TypeInfo(primary_type = InferredType.list),
            "dict": TypeInfo(primary_type = InferredType.dict),
            "set": TypeInfo(primary_type = InferredType.set),
            "tuple": TypeInfo(primary_type = InferredType.tuple),
            "none": TypeInfo(primary_type = InferredType.none),
            "any": TypeInfo(primary_type = InferredType.any)
        }
        
        // Handle generic types like list[int], dict[str, int]
        if "[" in annotation {
            base_type = annotation.split("[")[0].strip()
            inner = annotation[annotation.index("[") + 1..annotation.rindex("]")]
            
            base_info = type_map.get(base_type, TypeInfo(primary_type = InferredType.unknown))
            base_info.element_type = self.parse_type_annotation(inner.split(",")[-1].strip()).primary_type
            
            if "," in inner {
                base_info.key_type = self.parse_type_annotation(inner.split(",")[0].strip()).primary_type
            }
            
            return base_info
        }
        
        return type_map.get(annotation, TypeInfo(primary_type = InferredType.unknown))
    }
    
    // Infer types for a list of statements
    fn infer_statements(self, statements: list<any>, env: TypeEnvironment) -> void {
        for stmt in statements {
            self.infer_statement(stmt, env)
        }
    }
    
    // Infer types for a single statement
    fn infer_statement(self, stmt: any, env: TypeEnvironment) -> void {
        if stmt == null {
            return
        }
        
        stmt_type = self.get_stmt_type(stmt)
        
        match stmt_type {
            "assignment" => self.infer_assignment(stmt, env),
            "if" => self.infer_if(stmt, env),
            "while" => self.infer_while(stmt, env),
            "for" => self.infer_for(stmt, env),
            "return" => {},  // Return types handled separately
            "expression" => self.infer_expression(stmt.get("expression"), env),
            _ => {}
        }
    }
    
    // Infer type for assignment statement
    fn infer_assignment(self, stmt: any, env: TypeEnvironment) -> void {
        var_name = self.get_assign_target(stmt)
        if var_name != null {
            value = self.get_assign_value(stmt)
            type_info = self.infer_expression(value, env)
            env.update(var_name, type_info)
        }
    }
    
    // Infer types for if statement branches
    fn infer_if(self, stmt: any, env: TypeEnvironment) -> void {
        // Then branch
        then_body = self.get_then_body(stmt)
        if then_body != null {
            then_env = env.push_scope()
            self.infer_statements(then_body, then_env)
        }
        
        // Else branch
        else_body = self.get_else_body(stmt)
        if else_body != null {
            else_env = env.push_scope()
            self.infer_statements(else_body, else_env)
        }
    }
    
    // Infer types for while loop body
    fn infer_while(self, stmt: any, env: TypeEnvironment) -> void {
        body = self.get_loop_body(stmt)
        if body != null {
            loop_env = env.push_scope()
            self.infer_statements(body, loop_env)
        }
    }
    
    // Infer types for for loop
    fn infer_for(self, stmt: any, env: TypeEnvironment) -> void {
        iter_var = self.get_for_iter_var(stmt)
        iterable = self.get_for_iterable(stmt)
        
        if iter_var != null and iterable != null {
            iter_type = self.infer_expression(iterable, env)
            
            // Determine element type
            elem_type = TypeInfo(primary_type = InferredType.unknown)
            if iter_type.element_type != null {
                elem_type = TypeInfo(primary_type = iter_type.element_type)
            } else if iter_type.primary_type in [InferredType.list, InferredType.set, InferredType.tuple] {
                elem_type = TypeInfo(primary_type = InferredType.unknown)
            } else if iter_type.primary_type == InferredType.string {
                elem_type = TypeInfo(primary_type = InferredType.string)
            } else if iter_type.primary_type == InferredType.dict {
                elem_type = TypeInfo(primary_type = iter_type.key_type or InferredType.unknown)
            }
            
            loop_env = env.push_scope()
            loop_env.set(iter_var, elem_type)
            
            body = self.get_loop_body(stmt)
            if body != null {
                self.infer_statements(body, loop_env)
            }
        }
    }
    
    // Collect all possible return types from a function
    fn collect_return_types(self, func: any, env: TypeEnvironment) -> list<TypeInfo> {
        returns = []
        body = self.get_body(func)
        
        if body != null {
            for stmt in body {
                self.collect_returns(stmt, env, returns)
            }
        }
        
        return returns
    }
    
    // Recursively collect return statements
    fn collect_returns(self, stmt: any, env: TypeEnvironment, returns: list<TypeInfo>) -> void {
        if stmt == null {
            return
        }
        
        stmt_type = self.get_stmt_type(stmt)
        
        match stmt_type {
            "return" => {
                value = self.get_return_value(stmt)
                if value != null {
                    returns.append(self.infer_expression(value, env))
                } else {
                    returns.append(TypeInfo(primary_type = InferredType.none))
                }
            },
            "if" => {
                then_body = self.get_then_body(stmt)
                if then_body != null {
                    for s in then_body {
                        self.collect_returns(s, env, returns)
                    }
                }
                else_body = self.get_else_body(stmt)
                if else_body != null {
                    for s in else_body {
                        self.collect_returns(s, env, returns)
                    }
                }
            },
            "while" or "for" => {
                body = self.get_loop_body(stmt)
                if body != null {
                    for s in body {
                        self.collect_returns(s, env, returns)
                    }
                }
            },
            _ => {}
        }
    }
    
    // Determine expression type from AST/IR
    fn get_expr_type(self, expr: any) -> string {
        if expr is dict {
            return expr.get("type", "unknown")
        }
        if expr has "node_type" {
            return expr.node_type
        }
        if expr has "type" {
            return expr.type
        }
        return "unknown"
    }
    
    // Determine statement type from AST/IR
    fn get_stmt_type(self, stmt: any) -> string {
        if stmt is dict {
            return stmt.get("type", "unknown")
        }
        if stmt has "stmt_type" {
            return stmt.stmt_type
        }
        if stmt has "type" {
            return stmt.type
        }
        return "unknown"
    }
    
    // Infer type of literal expression
    fn infer_literal(self, expr: any) -> TypeInfo {
        value = null
        if expr is dict {
            value = expr.get("value")
        } else if expr has "value" {
            value = expr.value
        }
        
        if value == null {
            return TypeInfo(primary_type = InferredType.none)
        }
        if value is bool {
            return TypeInfo(primary_type = InferredType.bool)
        }
        if value is int {
            return TypeInfo(primary_type = InferredType.int)
        }
        if value is float {
            return TypeInfo(primary_type = InferredType.float)
        }
        if value is string {
            return TypeInfo(primary_type = InferredType.string)
        }
        if value is list {
            return TypeInfo(primary_type = InferredType.list)
        }
        if value is dict {
            return TypeInfo(primary_type = InferredType.dict)
        }
        if value is set {
            return TypeInfo(primary_type = InferredType.set)
        }
        if value is tuple {
            return TypeInfo(primary_type = InferredType.tuple)
        }
        
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // Infer type of variable reference
    fn infer_variable(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        name = null
        if expr is dict {
            name = expr.get("name")
        } else if expr has "name" {
            name = expr.name
        }
        
        if name != null {
            type_info = env.get(name)
            if type_info != null {
                return type_info
            }
        }
        
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // Infer type of binary operation
    fn infer_binary_op(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        left = null
        right = null
        op = null
        
        if expr is dict {
            left = expr.get("left")
            right = expr.get("right")
            op = expr.get("operator")
        } else if expr has "left" {
            left = expr.left
            right = expr.right
            op = expr.operator
        }
        
        left_type = self.infer_expression(left, env)
        right_type = self.infer_expression(right, env)
        
        // Comparison operators always return bool
        if op in ["==", "!=", "<", ">", "<=", ">=", "is", "is not", "in", "not in"] {
            return TypeInfo(primary_type = InferredType.bool)
        }
        
        // Logical operators
        if op in ["and", "or"] {
            return left_type  // Return type of left operand
        }
        
        // Arithmetic operators
        if op in ["+", "-", "*", "/", "//", "%", "**"] {
            // String concatenation
            if op == "+" and (left_type.primary_type == InferredType.string or
                              right_type.primary_type == InferredType.string) {
                return TypeInfo(primary_type = InferredType.string)
            }
            
            // Division always returns float
            if op == "/" {
                return TypeInfo(primary_type = InferredType.float)
            }
            
            // Int + Int = Int (except division)
            if left_type.primary_type == InferredType.int and right_type.primary_type == InferredType.int {
                return TypeInfo(primary_type = InferredType.int)
            }
            
            // Numeric with float = float
            if (left_type.primary_type in [InferredType.int, InferredType.float]) and
               (right_type.primary_type in [InferredType.int, InferredType.float]) {
                return TypeInfo(primary_type = InferredType.float)
            }
        }
        
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // Infer type of unary operation
    fn infer_unary_op(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        operand = null
        op = null
        
        if expr is dict {
            operand = expr.get("operand")
            op = expr.get("operator")
        } else if expr has "operand" {
            operand = expr.operand
            op = expr.operator
        }
        
        operand_type = self.infer_expression(operand, env)
        
        if op == "not" {
            return TypeInfo(primary_type = InferredType.bool)
        }
        if op == "-" and operand_type.primary_type in [InferredType.int, InferredType.float] {
            return operand_type
        }
        if op == "+" and operand_type.primary_type in [InferredType.int, InferredType.float] {
            return operand_type
        }
        
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // Infer type of function call
    fn infer_call(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        func_expr = null
        if expr is dict {
            func_expr = expr.get("function")
        } else if expr has "function" {
            func_expr = expr.function
        }
        
        func_type = self.infer_expression(func_expr, env)
        
        if func_type.return_type != null {
            return TypeInfo(primary_type = func_type.return_type)
        }
        
        // Check builtins
        func_name = null
        if func_expr is dict {
            func_name = func_expr.get("name")
        } else if func_expr has "name" {
            func_name = func_expr.name
        }
        
        if func_name != null and func_name in self._builtin_types {
            builtin = self._builtin_types[func_name]
            if builtin.return_type != null {
                return TypeInfo(primary_type = builtin.return_type)
            }
        }
        
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // Infer type of subscript access
    fn infer_subscript(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        value = null
        if expr is dict {
            value = expr.get("value")
        } else if expr has "value" {
            value = expr.value
        }
        
        value_type = self.infer_expression(value, env)
        
        if value_type.element_type != null {
            return TypeInfo(primary_type = value_type.element_type)
        }
        
        if value_type.primary_type == InferredType.list {
            return TypeInfo(primary_type = InferredType.unknown)
        }
        if value_type.primary_type == InferredType.string {
            return TypeInfo(primary_type = InferredType.string)
        }
        if value_type.primary_type == InferredType.dict {
            return TypeInfo(primary_type = InferredType.unknown)
        }
        if value_type.primary_type == InferredType.tuple {
            return TypeInfo(primary_type = InferredType.unknown)
        }
        
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // Infer type of attribute access
    fn infer_attribute(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        // TODO: Implement proper attribute type inference
        // This would require class type information
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // Infer type of list literal
    fn infer_list_literal(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        elements = []
        if expr is dict {
            elements = expr.get("elements", [])
        } else if expr has "elements" {
            elements = expr.elements
        }
        
        if elements.is_empty() {
            return TypeInfo(
                primary_type = InferredType.list,
                element_type = InferredType.unknown
            )
        }
        
        // Infer element type from first element
        first_type = self.infer_expression(elements[0], env)
        
        // Check if all elements have same type
        elem_type = first_type.primary_type
        for elem in elements[1..] {
            elem_info = self.infer_expression(elem, env)
            if elem_info.primary_type != elem_type {
                elem_type = InferredType.unknown
                break
            }
        }
        
        return TypeInfo(
            primary_type = InferredType.list,
            element_type = elem_type
        )
    }
    
    // Infer type of dict literal
    fn infer_dict_literal(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        pairs = []
        if expr is dict {
            pairs = expr.get("pairs", [])
        } else if expr has "pairs" {
            pairs = expr.pairs
        }
        
        if pairs.is_empty() {
            return TypeInfo(
                primary_type = InferredType.dict,
                key_type = InferredType.unknown,
                element_type = InferredType.unknown
            )
        }
        
        // Infer key and value types from first pair
        first_pair = pairs[0]
        first_key = first_pair[0]
        first_val = first_pair[1]
        key_type = self.infer_expression(first_key, env).primary_type
        val_type = self.infer_expression(first_val, env).primary_type
        
        // Check consistency
        for pair in pairs[1..] {
            key = pair[0]
            val = pair[1]
            k_type = self.infer_expression(key, env).primary_type
            v_type = self.infer_expression(val, env).primary_type
            if k_type != key_type {
                key_type = InferredType.unknown
            }
            if v_type != val_type {
                val_type = InferredType.unknown
            }
        }
        
        return TypeInfo(
            primary_type = InferredType.dict,
            key_type = key_type,
            element_type = val_type
        )
    }
    
    // Infer type of tuple literal
    fn infer_tuple_literal(self, expr: any, env: TypeEnvironment) -> TypeInfo {
        // Tuples can have heterogeneous types
        return TypeInfo(primary_type = InferredType.tuple)
    }
    
    // Merge two TypeInfos, finding common type
    fn merge_type_infos(self, t1: TypeInfo, t2: TypeInfo) -> TypeInfo {
        if t1.primary_type == t2.primary_type {
            return t1
        }
        
        // Numeric types can be merged to float
        if (t1.primary_type in [InferredType.int, InferredType.float]) and
           (t2.primary_type in [InferredType.int, InferredType.float]) {
            return TypeInfo(primary_type = InferredType.float)
        }
        
        // No common type
        return TypeInfo(primary_type = InferredType.unknown)
    }
    
    // ========================================================================
    // Helper Methods for AST/IR Extraction
    // ========================================================================
    
    // Get assignment target variable name
    fn get_assign_target(self, stmt: any) -> string? {
        if stmt is dict {
            target = stmt.get("target")
            if target is dict {
                return target.get("name")
            }
            if target is string {
                return target
            }
        }
        if stmt has "target" {
            target = stmt.target
            if target has "name" {
                return target.name
            }
            if target is string {
                return target
            }
        }
        return null
    }
    
    // Get assignment value expression
    fn get_assign_value(self, stmt: any) -> any {
        if stmt is dict {
            return stmt.get("value")
        }
        if stmt has "value" {
            return stmt.value
        }
        return null
    }
    
    // Get return statement value
    fn get_return_value(self, stmt: any) -> any {
        if stmt is dict {
            return stmt.get("value")
        }
        if stmt has "value" {
            return stmt.value
        }
        return null
    }
    
    // Get if statement then body
    fn get_then_body(self, stmt: any) -> list<any>? {
        if stmt is dict {
            body = stmt.get("then_body") or stmt.get("body")
            return body
        }
        if stmt has "then_body" {
            if stmt.then_body is list {
                return stmt.then_body
            }
            return [stmt.then_body]
        }
        if stmt has "body" {
            if stmt.body is list {
                return stmt.body
            }
            return [stmt.body]
        }
        return null
    }
    
    // Get if statement else body
    fn get_else_body(self, stmt: any) -> list<any>? {
        if stmt is dict {
            return stmt.get("else_body")
        }
        if stmt has "else_body" {
            if stmt.else_body is list {
                return stmt.else_body
            }
            return [stmt.else_body]
        }
        return null
    }
    
    // Get loop statement body
    fn get_loop_body(self, stmt: any) -> list<any>? {
        if stmt is dict {
            return stmt.get("body")
        }
        if stmt has "body" {
            if stmt.body is list {
                return stmt.body
            }
            return [stmt.body]
        }
        return null
    }
    
    // Get for loop iterator variable name
    fn get_for_iter_var(self, stmt: any) -> string? {
        if stmt is dict {
            var = stmt.get("var") or stmt.get("iterator")
            if var is dict {
                return var.get("name")
            }
            return var
        }
        if stmt has "var" {
            if stmt.var has "name" {
                return stmt.var.name
            }
            return stmt.var
        }
        if stmt has "iterator" {
            if stmt.iterator has "name" {
                return stmt.iterator.name
            }
            return stmt.iterator
        }
        return null
    }
    
    // Get for loop iterable expression
    fn get_for_iterable(self, stmt: any) -> any {
        if stmt is dict {
            return stmt.get("iterable")
        }
        if stmt has "iterable" {
            return stmt.iterable
        }
        return null
    }
    
    // Clear the type inference cache
    fn clear_cache(self) -> void {
        self._type_cache.clear()
    }
}
