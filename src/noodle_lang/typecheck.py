#!/usr/bin/env python3
"""
Noodle Lang::Type Checker - typecheck.py
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Main Type Checker for NoodleCore
- Integrates with parser AST
- Performs static type checking
- Dutch error messages
- Type inference integration
"""

from typing import Dict, List, Optional, Any, Tuple
from dataclasses import dataclass

from .type_inference import (
    Type, TypeVar, FunctionType, UnionType, ArrayType,
    INT_TYPE, FLOAT_TYPE, STRING_TYPE, BOOL_TYPE, NONE_TYPE, UNKNOWN_TYPE,
    TypeInference, UnificationError, TypeEnv
)
from .type_registry import TypeRegistry, TypeInfo, FunctionInfo
from .errors import (
    NoodleError, SemanticError, ErrorCode,
    SourceLocation, ErrorSuggestion, build_source_context
)


@dataclass
class TypeCheckResult:
    """Result of type checking an expression or statement"""
    type_obj: Type
    is_valid: bool
    errors: List[NoodleError] = None

    def __post_init__(self):
        if self.errors is None:
            self.errors = []


class TypeChecker:
    """
    Main Type Checker for Noodle programs.

    Features:
    - Static type checking
    - Type inference
    - Custom type support
    - Generics support
    - Union types
    - Dutch error messages
    - Integration with parser AST
    """

    def __init__(self, use_dutch: bool = True):
        self.use_dutch = use_dutch
        self.registry = TypeRegistry()
        self.inference = TypeInference()
        self.errors: List[NoodleError] = []
        self.warnings: List[NoodleError] = []

        # Track current function for return type checking
        self.current_function: Optional[str] = None
        self.current_function_return_type: Optional[Type] = None

    # ==================== MAIN API ====================

    def check_program(self, ast: Any, source: str = None) -> Tuple[bool, Dict[str, Type], Any]:
        """
        Type check an entire program.

        Args:
            ast: AST from parser (ProgramNode)
            source: Original source code for error messages

        Returns:
            Tuple of (success, variable_types, typed_ast)
            - success: True if no errors, False otherwise
            - variable_types: Dict mapping variable names to their types
            - typed_ast: The input AST (potentially annotated with type info in future)
        """
        self.source = source

        if not hasattr(ast, 'statements'):
            return (False, {}, None)

        # Type check all statements
        for stmt in ast.statements:
            self.check_statement(stmt)

        # Collect all variable types
        var_types = {}
        for name, info in self.registry.variables.items():
            var_types[name] = self.inference.apply_subst(info.type_obj)

        # Return the AST along with type information
        # In a future version, we could annotate the AST with type info
        return (len(self.errors) == 0, var_types, ast)

    def check_statement(self, stmt: Any) -> TypeCheckResult:
        """
        Type check a statement.

        Args:
            stmt: Statement AST node

        Returns:
            TypeCheckResult with type and validity
        """
        if not hasattr(stmt, 'type'):
            return TypeCheckResult(UNKNOWN_TYPE, False)

        stmt_type = stmt.type.value if hasattr(stmt.type, 'value') else str(stmt.type)

        # Dispatch to appropriate handler
        handlers = {
            'let_statement': self._check_let_statement,
            'assignment_statement': self._check_assignment_statement,
            'function_definition': self._check_function_definition,
            'if_statement': self._check_if_statement,
            'for_statement': self._check_for_statement,
            'while_statement': self._check_while_statement,
            'return_statement': self._check_return_statement,
            'expression_statement': self._check_expression_statement,
            'import_statement': self._check_import_statement,
            'class_definition': self._check_class_definition,
        }

        handler = handlers.get(stmt_type)
        if handler:
            return handler(stmt)

        # Unknown statement type
        return TypeCheckResult(NONE_TYPE, True)  # Assume valid if unknown

    def check_expression(self, expr: Any) -> TypeCheckResult:
        """
        Type check an expression.

        Args:
            expr: Expression AST node

        Returns:
            TypeCheckResult with type and validity
        """
        if not hasattr(expr, 'type'):
            return TypeCheckResult(UNKNOWN_TYPE, False)

        expr_type = expr.type.value if hasattr(expr.type, 'value') else str(expr.type)

        # Dispatch to appropriate handler
        handlers = {
            'binary_expression': self._check_binary_expression,
            'unary_expression': self._check_unary_expression,
            'function_call': self._check_function_call,
            'identifier': self._check_identifier,
            'number_literal': self._check_number_literal,
            'string_literal': self._check_string_literal,
            'boolean_literal': self._check_boolean_literal,
            'none_literal': self._check_none_literal,
            'array_literal': self._check_array_literal,
            'object_literal': self._check_object_literal,
            'array_index': self._check_array_index,
        }

        handler = handlers.get(expr_type)
        if handler:
            return handler(expr)

        return TypeCheckResult(UNKNOWN_TYPE, False)

    # ==================== CONVENIENCE METHODS ====================

    def check_literal(self, value) -> "TypeCheckResult":
        """Check type of a literal value."""
        if isinstance(value, bool):
            return TypeCheckResult(BOOL_TYPE, True)
        elif isinstance(value, int):
            return TypeCheckResult(INT_TYPE, True)
        elif isinstance(value, float):
            return TypeCheckResult(FLOAT_TYPE, True)
        elif isinstance(value, str):
            return TypeCheckResult(STRING_TYPE, True)
        elif value is None:
            return TypeCheckResult(NONE_TYPE, True)
        return TypeCheckResult(UNKNOWN_TYPE, False)

    def check_binary_op(self, left_type, op: str, right_type) -> "TypeCheckResult":
        """Check result type of a binary operation."""
        # Comparison operators always return bool
        if op in ('==', '!=', '<', '>', '<=', '>=', 'and', 'or'):
            return TypeCheckResult(BOOL_TYPE, True)

        # Arithmetic operators
        if op in ('+', '-', '*', '/', '%', '**'):
            # String concatenation
            if op == '+' and (left_type == STRING_TYPE or right_type == STRING_TYPE):
                if left_type == STRING_TYPE and right_type == STRING_TYPE:
                    return TypeCheckResult(STRING_TYPE, True)
                err = NoodleError(
                    "E001", "Cannot add " + str(left_type) + " and " + str(right_type)
                )
                self.errors.append(err)
                return TypeCheckResult(UNKNOWN_TYPE, False, [err])

            # Numeric arithmetic
            if left_type in (INT_TYPE, FLOAT_TYPE) and right_type in (INT_TYPE, FLOAT_TYPE):
                if left_type == FLOAT_TYPE or right_type == FLOAT_TYPE:
                    return TypeCheckResult(FLOAT_TYPE, True)
                return TypeCheckResult(INT_TYPE, True)

            err = NoodleError(
                "E002", "Cannot apply " + str(op) + " to " + str(left_type) + " and " + str(right_type)
            )
            self.errors.append(err)
            return TypeCheckResult(UNKNOWN_TYPE, False, [err])

        return TypeCheckResult(UNKNOWN_TYPE, False)

    def check_function_call(self, name: str, arg_types: list) -> "TypeCheckResult":
        """Check a function call by name and argument types.

        Args:
            name: Function name
            arg_types: List of argument types

        Returns:
            TypeCheckResult with return type and validity
        """
        func_info = self.registry.lookup_function(name)
        if func_info is None:
            return TypeCheckResult(UNKNOWN_TYPE, False, [NoodleError(
                "E003", f"Function '{name}' not found"
            )])

        func_type = func_info.type_obj
        if not isinstance(func_type, FunctionType):
            return TypeCheckResult(UNKNOWN_TYPE, False, [NoodleError(
                "E004", f"'{name}' is not a function"
            )])

        # Check argument count
        if len(arg_types) != len(func_type.param_types):
            return TypeCheckResult(UNKNOWN_TYPE, False, [NoodleError(
                "E005", f"Function '{name}' expects {len(func_type.param_types)} args, got {len(arg_types)}"
            )])

        # Check argument types
        for i, (arg_t, param_t) in enumerate(zip(arg_types, func_type.param_types)):
            if arg_t != param_t and arg_t != UNKNOWN_TYPE:
                return TypeCheckResult(UNKNOWN_TYPE, False, [NoodleError(
                    "E006", f"Argument {i+1} of '{name}': expected {param_t}, got {arg_t}"
                )])

        return TypeCheckResult(func_type.return_type, True)

    def get_variable(self, name: str):
        """Backward-compat alias for lookup_variable."""
        return self.registry.lookup_variable(name)

    def check_variable(self, name: str) -> "TypeCheckResult":
        """Check type of a variable by name."""
        if name in self.registry.variables:
            info = self.registry.variables[name]
            return TypeCheckResult(self.inference.apply_subst(info.type_obj), True)
        return TypeCheckResult(UNKNOWN_TYPE, False)

    # ==================== STATEMENT TYPE CHECKERS ====================

    def _check_let_statement(self, stmt: Any) -> TypeCheckResult:
        """Check: let name: type = value"""
        name = stmt.name if hasattr(stmt, 'name') else None
        location = stmt.location if hasattr(stmt, 'location') else None

        # Get type annotation if present
        annotated_type = None
        if hasattr(stmt, 'type_annotation') and stmt.type_annotation:
            annotated_type = self.inference.parse_type_annotation(stmt.type_annotation)

        # Check initializer
        init_type = UNKNOWN_TYPE
        if hasattr(stmt, 'initializer') and stmt.initializer:
            init_result = self.check_expression(stmt.initializer)
            init_type = init_result.type_obj

            if not init_result.is_valid:
                return TypeCheckResult(init_type, False, init_result.errors)

        # Determine final type
        final_type = init_type
        if annotated_type:
            # Verify initializer matches annotation
            try:
                self.inference.unify(annotated_type, init_type)
                final_type = self.inference.apply_subst(annotated_type)
            except UnificationError as e:
                # Type mismatch error
                error = self._create_type_mismatch_error(
                    annotated_type,
                    init_type,
                    location,
                    context="bij initialisatie van variabele"
                )
                self.errors.append(error)
                return TypeCheckResult(annotated_type, False, [error])

        # Register variable
        if name:
            self.registry.register_variable(
                name=name,
                type_obj=final_type,
                is_mutable=True,
                location=location
            )

        return TypeCheckResult(final_type, True)

    def _check_assignment_statement(self, stmt: Any) -> TypeCheckResult:
        """Check: name = value (reassignment)"""
        target = stmt.target if hasattr(stmt, 'target') else None
        location = stmt.location if hasattr(stmt, 'location') else None

        if not target:
            return TypeCheckResult(UNKNOWN_TYPE, False)

        # Look up variable
        var_info = self.registry.lookup_variable(target)
        if not var_info:
            # Undefined variable error
            error = self._create_undefined_variable_error(target, location)
            self.errors.append(error)
            return TypeCheckResult(UNKNOWN_TYPE, False, [error])

        # Check mutability
        if not var_info.is_mutable:
            error = self._create_immutable_error(target, location)
            self.errors.append(error)
            return TypeCheckResult(var_info.type_obj, False, [error])

        # Check value type
        if hasattr(stmt, 'value'):
            value_result = self.check_expression(stmt.value)
            value_type = value_result.type_obj

            try:
                self.inference.unify(var_info.type_obj, value_type)
            except UnificationError:
                error = self._create_type_mismatch_error(
                    var_info.type_obj,
                    value_type,
                    location,
                    context=f"bij toewijzing aan '{target}'"
                )
                self.errors.append(error)
                return TypeCheckResult(var_info.type_obj, False, [error])

        return TypeCheckResult(var_info.type_obj, True)

    def _check_function_definition(self, stmt: Any) -> TypeCheckResult:
        """Check: def name(params): type { body }"""
        name = stmt.name if hasattr(stmt, 'name') else None
        location = stmt.location if hasattr(stmt, 'location') else None

        # Enter new scope
        self.registry.push_scope()

        # Track current function for return checks
        old_function = self.current_function
        old_return_type = self.current_function_return_type
        self.current_function = name

        # Process parameters
        param_types = []
        param_names = []

        if hasattr(stmt, 'parameters'):
            for param in stmt.parameters:
                param_name = param.name if hasattr(param, 'name') else None
                param_annotation = param.type_annotation if hasattr(param, 'type_annotation') else None

                if param_annotation:
                    param_type = self.inference.parse_type_annotation(param_annotation)
                else:
                    param_type = self.inference.fresh_type_var()

                param_types.append(param_type)
                param_names.append(param_name)

                # Register parameter in scope
                if param_name:
                    self.registry.register_variable(
                        name=param_name,
                        type_obj=param_type,
                        is_mutable=False,  # Parameters are immutable by default
                        location=param.location if hasattr(param, 'location') else None
                    )

        # Get return type annotation
        return_type_annotation = None
        if hasattr(stmt, 'return_type') and stmt.return_type:
            return_type_annotation = self.inference.parse_type_annotation(stmt.return_type)

        # Infer return type from body
        inferred_return_type = NONE_TYPE
        if hasattr(stmt, 'body'):
            for body_stmt in stmt.body:
                result = self.check_statement(body_stmt)

                # Last statement's type is the return type (if no explicit return)
                if body_stmt.type.value == 'return_statement':
                    inferred_return_type = result.type_obj
                elif body_stmt.type.value == 'expression_statement':
                    # Expression at end of function is implicit return
                    inferred_return_type = result.type_obj

        # Finalize return type
        final_return_type = inferred_return_type
        if return_type_annotation:
            try:
                self.inference.unify(return_type_annotation, inferred_return_type)
                final_return_type = self.inference.apply_subst(return_type_annotation)
            except UnificationError:
                error = self._create_type_mismatch_error(
                    return_type_annotation,
                    inferred_return_type,
                    location,
                    context=f"return type van functie '{name}'"
                )
                self.errors.append(error)

        self.current_function_return_type = final_return_type

        # Create function type
        func_type = FunctionType(param_types, final_return_type)

        # Exit scope
        self.registry.pop_scope()

        # Register function in outer scope
        if name:
            self.registry.register_function(
                name=name,
                type_obj=func_type,
                parameters=param_names,
                location=location
            )

        # Restore previous function context
        self.current_function = old_function
        self.current_function_return_type = old_return_type

        return TypeCheckResult(func_type, True)

    def _check_if_statement(self, stmt: Any) -> TypeCheckResult:
        """Check: if condition { then } else { else }"""
        location = stmt.location if hasattr(stmt, 'location') else None

        # Check condition
        if hasattr(stmt, 'condition'):
            cond_result = self.check_expression(stmt.condition)

            # Condition must be boolean
            try:
                self.inference.unify(cond_result.type_obj, BOOL_TYPE)
            except UnificationError:
                error = self._create_type_mismatch_error(
                    BOOL_TYPE,
                    cond_result.type_obj,
                    location,
                    context="in if-conditie"
                )
                self.errors.append(error)

        # Enter then branch scope
        self.registry.push_scope()

        # Apply type narrowing if condition allows
        if hasattr(stmt, 'condition'):
            self._apply_type_narrowing(stmt.condition)

        # Check then branch
        then_type = NONE_TYPE
        if hasattr(stmt, 'then_branch'):
            for then_stmt in stmt.then_branch:
                result = self.check_statement(then_stmt)
                then_type = result.type_obj

        # Exit then branch scope
        self.registry.pop_scope()

        # Check else branch
        else_type = NONE_TYPE
        if hasattr(stmt, 'else_branch') and stmt.else_branch:
            self.registry.push_scope()

            for else_stmt in (stmt.else_branch if isinstance(stmt.else_branch, list) else [stmt.else_branch]):
                result = self.check_statement(else_stmt)
                else_type = result.type_obj

            self.registry.pop_scope()

        # If both branches return a value, the if statement has a union type
        if then_type != NONE_TYPE and else_type != NONE_TYPE:
            try:
                self.inference.unify(then_type, else_type)
                return TypeCheckResult(then_type, True)
            except UnificationError:
                return TypeCheckResult(UnionType([then_type, else_type]), True)

        return TypeCheckResult(then_type if then_type != NONE_TYPE else else_type, True)

    def _check_for_statement(self, stmt: Any) -> TypeCheckResult:
        """Check: for (init; condition; update) { body }"""
        location = stmt.location if hasattr(stmt, 'location') else None

        # Enter loop scope
        self.registry.push_scope()

        # Check initializer
        if hasattr(stmt, 'initializer') and stmt.initializer:
            self.check_statement(stmt.initializer)

        # Check condition
        if hasattr(stmt, 'condition') and stmt.condition:
            cond_result = self.check_expression(stmt.condition)

            try:
                self.inference.unify(cond_result.type_obj, BOOL_TYPE)
            except UnificationError:
                error = self._create_type_mismatch_error(
                    BOOL_TYPE,
                    cond_result.type_obj,
                    location,
                    context="in for-conditie"
                )
                self.errors.append(error)

        # Check body
        if hasattr(stmt, 'body'):
            for body_stmt in stmt.body:
                self.check_statement(body_stmt)

        # Check update
        if hasattr(stmt, 'update') and stmt.update:
            self.check_expression(stmt.update)

        # Exit loop scope
        self.registry.pop_scope()

        return TypeCheckResult(NONE_TYPE, True)

    def _check_while_statement(self, stmt: Any) -> TypeCheckResult:
        """Check: while condition { body }"""
        location = stmt.location if hasattr(stmt, 'location') else None

        # Check condition
        if hasattr(stmt, 'condition'):
            cond_result = self.check_expression(stmt.condition)

            try:
                self.inference.unify(cond_result.type_obj, BOOL_TYPE)
            except UnificationError:
                error = self._create_type_mismatch_error(
                    BOOL_TYPE,
                    cond_result.type_obj,
                    location,
                    context="in while-conditie"
                )
                self.errors.append(error)

        # Enter loop scope
        self.registry.push_scope()

        # Check body
        if hasattr(stmt, 'body'):
            for body_stmt in stmt.body:
                self.check_statement(body_stmt)

        # Exit loop scope
        self.registry.pop_scope()

        return TypeCheckResult(NONE_TYPE, True)

    def _check_return_statement(self, stmt: Any) -> TypeCheckResult:
        """Check: return value"""
        location = stmt.location if hasattr(stmt, 'location') else None

        if not self.current_function:
            # Return outside function
            error = SemanticError(
                error_code=ErrorCode.INVALID_OPERATION,
                message="Return statement buiten functie",
                location=location or SourceLocation(),
                severity="error",
                suggestions=[
                    ErrorSuggestion(
                        message="Verplaats dit return statement naar binnen in een functie",
                        confidence=0.95
                    )
                ]
            )
            self.errors.append(error)
            return TypeCheckResult(NONE_TYPE, False, [error])

        # Get return value type
        return_type = NONE_TYPE
        if hasattr(stmt, 'value') and stmt.value:
            result = self.check_expression(stmt.value)
            return_type = result.type_obj

        # Check against function return type
        if self.current_function_return_type:
            try:
                self.inference.unify(self.current_function_return_type, return_type)
            except UnificationError:
                error = self._create_type_mismatch_error(
                    self.current_function_return_type,
                    return_type,
                    location,
                    context=f"return type van functie '{self.current_function}'"
                )
                self.errors.append(error)
                return TypeCheckResult(return_type, False, [error])

        return TypeCheckResult(return_type, True)

    def _check_expression_statement(self, stmt: Any) -> TypeCheckResult:
        """Check expression as statement"""
        if hasattr(stmt, 'expression'):
            return self.check_expression(stmt.expression)
        return TypeCheckResult(NONE_TYPE, True)

    def _check_import_statement(self, stmt: Any) -> TypeCheckResult:
        """Check: import module [as alias]"""
        # Import doesn't have a type, but we register imported types
        module = stmt.module if hasattr(stmt, 'module') else None
        alias = stmt.alias if hasattr(stmt, 'alias') else None

        if module:
            # Register imported types (would need actual module loading)
            pass

        return TypeCheckResult(NONE_TYPE, True)

    def _check_class_definition(self, stmt: Any) -> TypeCheckResult:
        """Check: class Name [extends Super] { members }"""
        # Class definitions create a custom type
        name = stmt.name if hasattr(stmt, 'name') else None
        location = stmt.location if hasattr(stmt, 'location') else None

        # Enter class scope
        self.registry.push_scope()

        # Check members
        if hasattr(stmt, 'members'):
            for member in stmt.members:
                self.check_statement(member)

        # Exit class scope
        self.registry.pop_scope()

        return TypeCheckResult(NONE_TYPE, True)

    # ==================== EXPRESSION TYPE CHECKERS ====================

    def _check_binary_expression(self, expr: Any) -> TypeCheckResult:
        """Check binary operations: a + b, a == b, etc."""
        location = expr.location if hasattr(expr, 'location') else None
        operator = expr.operator if hasattr(expr, 'operator') else None

        # Check left operand
        left_result = self.check_expression(expr.left) if hasattr(expr, 'left') else TypeCheckResult(UNKNOWN_TYPE, False)

        # Check right operand
        right_result = self.check_expression(expr.right) if hasattr(expr, 'right') else TypeCheckResult(UNKNOWN_TYPE, False)

        if not left_result.is_valid or not right_result.is_valid:
            return TypeCheckResult(UNKNOWN_TYPE, False, left_result.errors + right_result.errors)

        left_type = left_result.type_obj
        right_type = right_result.type_obj

        # Infer result type based on operator
        try:
            result_type = self.inference.infer_binary_op(operator, left_type, right_type)
            return TypeCheckResult(result_type, True)
        except UnificationError as e:
            error = self._create_type_mismatch_error(
                left_type,
                right_type,
                location,
                context=f"operator '{operator}'"
            )
            self.errors.append(error)
            return TypeCheckResult(UNKNOWN_TYPE, False, [error])

    def _check_unary_expression(self, expr: Any) -> TypeCheckResult:
        """Check unary operations: -a, !b"""
        operator = expr.operator if hasattr(expr, 'operator') else None

        # Check operand
        operand_result = self.check_expression(expr.operand) if hasattr(expr, 'operand') else TypeCheckResult(UNKNOWN_TYPE, False)

        if not operand_result.is_valid:
            return operand_result

        result_type = self.inference.infer_unary_op(operator, operand_result.type_obj)
        return TypeCheckResult(result_type, True)

    def _check_function_call(self, expr: Any) -> TypeCheckResult:
        """Check function call: func(args)"""
        location = expr.location if hasattr(expr, 'location') else None

        # Check callee
        callee_result = self.check_expression(expr.callee) if hasattr(expr, 'callee') else TypeCheckResult(UNKNOWN_TYPE, False)

        if not callee_result.is_valid:
            return callee_result

        callee_type = callee_result.type_obj

        # Get argument types
        arg_types = []
        arg_errors = []

        if hasattr(expr, 'arguments'):
            for arg in expr.arguments:
                arg_result = self.check_expression(arg)
                arg_types.append(arg_result.type_obj)
                if not arg_result.is_valid:
                    arg_errors.extend(arg_result.errors)

        if arg_errors:
            return TypeCheckResult(UNKNOWN_TYPE, False, arg_errors)

        # Check if callee is a function
        if not isinstance(callee_type, FunctionType):
            # Try to find function in registry
            if hasattr(expr.callee, 'name'):
                func_info = self.registry.lookup_function(expr.callee.name)
                if func_info:
                    callee_type = func_info.type_obj
                else:
                    error = SemanticError(
                        error_code=ErrorCode.NOT_A_FUNCTION,
                        message=f"'{expr.callee.name}' is geen functie",
                        location=location or SourceLocation(),
                        severity="error"
                    )
                    self.errors.append(error)
                    return TypeCheckResult(UNKNOWN_TYPE, False, [error])

        # Type check function call
        if isinstance(callee_type, FunctionType):
            # Check argument count
            expected_args = len(callee_type.param_types)
            actual_args = len(arg_types)

            if expected_args != actual_args:
                error = SemanticError(
                    error_code=ErrorCode.WRONG_NUMBER_OF_ARGUMENTS,
                    message=f"Functie verwachtte {expected_args} argument(en), maar kreeg {actual_args}",
                    location=location or SourceLocation(),
                    severity="error",
                    suggestions=[
                        ErrorSuggestion(
                            message=f"Verwijder {actual_args - expected_args} argument(en)" if actual_args > expected_args else f"Voeg {expected_args - actual_args} argument(en) toe",
                            confidence=0.9
                        )
                    ]
                )
                self.errors.append(error)
                return TypeCheckResult(callee_type.return_type, False, [error])

            # Check argument types
            for i, (param_type, arg_type) in enumerate(zip(callee_type.param_types, arg_types)):
                try:
                    self.inference.unify(param_type, arg_type)
                except UnificationError:
                    error = self._create_type_mismatch_error(
                        param_type,
                        arg_type,
                        location,
                        context=f"argument {i+1}"
                    )
                    self.errors.append(error)

            return TypeCheckResult(callee_type.return_type, len(self.errors) == 0)

        return TypeCheckResult(UNKNOWN_TYPE, False)

    def _check_identifier(self, expr: Any) -> TypeCheckResult:
        """Check identifier reference"""
        name = expr.name if hasattr(expr, 'name') else None
        location = expr.location if hasattr(expr, 'location') else None

        if not name:
            return TypeCheckResult(UNKNOWN_TYPE, False)

        # Look up in registry
        var_info = self.registry.lookup_variable(name)
        if var_info:
            return TypeCheckResult(var_info.type_obj, True)

        # Check if it's a function
        func_info = self.registry.lookup_function(name)
        if func_info:
            return TypeCheckResult(func_info.type_obj, True)

        # Undefined variable error
        error = self._create_undefined_variable_error(name, location)
        self.errors.append(error)
        return TypeCheckResult(UNKNOWN_TYPE, False, [error])

    def _check_number_literal(self, expr: Any) -> TypeCheckResult:
        """Check number literal"""
        value = expr.value if hasattr(expr, 'value') else None

        if isinstance(value, float):
            return TypeCheckResult(FLOAT_TYPE, True)
        return TypeCheckResult(INT_TYPE, True)

    def _check_string_literal(self, expr: Any) -> TypeCheckResult:
        """Check string literal"""
        return TypeCheckResult(STRING_TYPE, True)

    def _check_boolean_literal(self, expr: Any) -> TypeCheckResult:
        """Check boolean literal"""
        return TypeCheckResult(BOOL_TYPE, True)

    def _check_none_literal(self, expr: Any) -> TypeCheckResult:
        """Check none literal"""
        return TypeCheckResult(NONE_TYPE, True)

    def _check_array_literal(self, expr: Any) -> TypeCheckResult:
        """Check array literal: [1, 2, 3]"""
        location = expr.location if hasattr(expr, 'location') else None

        if not hasattr(expr, 'elements') or not expr.elements:
            return TypeCheckResult(ArrayType(self.inference.fresh_type_var()), True)

        # Check all elements
        element_types = []
        errors = []

        for elem in expr.elements:
            result = self.check_expression(elem)
            element_types.append(result.type_obj)
            if not result.is_valid:
                errors.extend(result.errors)

        if errors:
            return TypeCheckResult(UNKNOWN_TYPE, False, errors)

        # Unify all element types
        unified_type = element_types[0]
        for et in element_types[1:]:
            try:
                self.inference.unify(unified_type, et)
            except UnificationError:
                # Create union type if elements don't unify
                unified_type = UnionType([unified_type, et])

        return TypeCheckResult(ArrayType(unified_type), True)

    def _check_object_literal(self, expr: Any) -> TypeCheckResult:
        """Check object literal: { key: value }"""
        from type_inference import RecordType

        fields = {}

        if hasattr(expr, 'properties'):
            for key, value_expr in expr.properties.items():
                result = self.check_expression(value_expr)
                fields[key] = result.type_obj

        return TypeCheckResult(RecordType(fields), True)

    def _check_array_index(self, expr: Any) -> TypeCheckResult:
        """Check array indexing: arr[index]"""
        location = expr.location if hasattr(expr, 'location') else None

        # Check array
        array_result = self.check_expression(expr.array) if hasattr(expr, 'array') else TypeCheckResult(UNKNOWN_TYPE, False)

        if not array_result.is_valid:
            return array_result

        array_type = array_result.type_obj

        # Check index
        index_result = self.check_expression(expr.index) if hasattr(expr, 'index') else TypeCheckResult(UNKNOWN_TYPE, False)

        if not index_result.is_valid:
            return index_result

        # Index must be int
        try:
            self.inference.unify(index_result.type_obj, INT_TYPE)
        except UnificationError:
            error = self._create_type_mismatch_error(
                INT_TYPE,
                index_result.type_obj,
                location,
                context="array index"
            )
            self.errors.append(error)

        # Get element type
        if isinstance(array_type, ArrayType):
            return TypeCheckResult(array_type.element_type, True)

        return TypeCheckResult(UNKNOWN_TYPE, False)

    # ==================== TYPE NARROWING ====================

    def _apply_type_narrowing(self, condition: Any) -> None:
        """Apply type narrowing based on condition"""
        # This is a simplified version - full implementation would analyze AST
        # For now, we just handle simple cases like "x != None"
        pass

    # ==================== ERROR CREATION ====================

    def _create_type_mismatch_error(
        self,
        expected: Type,
        found: Type,
        location: Optional[SourceLocation],
        context: str = ""
    ) -> SemanticError:
        """Create a type mismatch error with Dutch message"""
        msg = f"Type komt niet overeen: verwachtte '{expected}', vond '{found}'"
        if context:
            msg += f" ({context})"

        source_lines = None
        if hasattr(self, 'source') and self.source and location:
            source_lines = build_source_context(self.source, location)

        return SemanticError(
            error_code=ErrorCode.TYPE_MISMATCH,
            message=msg,
            location=location or SourceLocation(),
            severity="error",
            source_lines=source_lines,
            suggestions=[
                ErrorSuggestion(
                    message=f"Converteer de waarde naar type '{expected}'",
                    confidence=0.8
                )
            ]
        )

    def _create_undefined_variable_error(
        self,
        name: str,
        location: Optional[SourceLocation]
    ) -> SemanticError:
        """Create undefined variable error with Dutch message"""
        source_lines = None
        if hasattr(self, 'source') and self.source and location:
            source_lines = build_source_context(self.source, location)

        # Get available variables for suggestions
        available = list(self.registry.variables.keys())[:10]  # Limit suggestions

        return SemanticError(
            error_code=ErrorCode.UNDEFINED_VARIABLE,
            message=f"Variabele '{name}' is niet gedefinieerd",
            location=location or SourceLocation(),
            severity="error",
            source_lines=source_lines,
            suggestions=[
                ErrorSuggestion(
                    message=f"Controleer de spelling van '{name}'",
                    confidence=0.7
                ),
                ErrorSuggestion(
                    message="Zorg dat de variabele is gedeclareerd voordat je hem gebruikt",
                    confidence=0.8
                )
            ]
        )

    def _create_immutable_error(
        self,
        name: str,
        location: Optional[SourceLocation]
    ) -> SemanticError:
        """Create immutable assignment error"""
        source_lines = None
        if hasattr(self, 'source') and self.source and location:
            source_lines = build_source_context(self.source, location)

        return SemanticError(
            error_code=ErrorCode.IMMUTABLE_ASSIGNMENT,
            message=f"Kan immutable waarde '{name}' niet wijzigen",
            location=location or SourceLocation(),
            severity="error",
            source_lines=source_lines,
            suggestions=[
                ErrorSuggestion(
                    message="Deze variabele kan niet worden gewijzigd",
                    confidence=0.9
                )
            ]
        )

    # ==================== RESULTS ====================

    def get_all_errors(self) -> List[NoodleError]:
        """Get all errors and warnings"""
        return self.errors + self.warnings

    def has_errors(self) -> bool:
        """Check if any errors occurred"""
        return len(self.errors) > 0

    def format_errors(self) -> str:
        """Format all errors for display"""
        lines = []

        if self.errors:
            lines.append(f"\n{'='*60}")
            lines.append(f"Type checking mislukt met {len(self.errors)} fout(en)")
            lines.append(f"{'='*60}\n")

            for error in self.errors:
                lines.append(str(error))
                lines.append("")

        if self.warnings:
            lines.append(f"\n{'~'*60}")
            lines.append(f"Waarschuwingen ({len(self.warnings)}):")
            lines.append(f"{'~'*60}\n")

            for warning in self.warnings:
                lines.append(str(warning))
                lines.append("")

        return "\n".join(lines)

    def get_type_info(self) -> Dict[str, Any]:
        """Get complete type information for the program"""
        return {
            "variables": {
                name: str(self.inference.apply_subst(info.type_obj))
                for name, info in self.registry.variables.items()
            },
            "functions": {
                name: str(info.type_obj)
                for name, info in self.registry.functions.items()
            },
            "custom_types": {
                name: str(info.type_obj)
                for name, info in self.registry.custom_types.items()
            }
        }


# ==================== CONVENIENCE FUNCTIONS ====================

def typecheck_program(ast: Any, source: str = None) -> Tuple[bool, Dict[str, Type], Any]:
    """
    Convenience function to type check a program.

    Args:
        ast: AST from parser
        source: Original source code

    Returns:
        Tuple of (success, variable_types, typed_ast)
    """
    checker = TypeChecker()
    return checker.check_program(ast, source)
