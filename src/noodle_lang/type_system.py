#!/usr/bin/env python3
"""
Noodle Lang::Type System Integration - type_system.py
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Complete type system integration module.
Provides unified API for type checking Noodle programs.
"""

from typing import Dict, List, Optional, Any, Tuple
from dataclasses import dataclass

# Import all type system components
from .type_inference import (
    Type, TypeVar, FunctionType, GenericType, UnionType,
    ArrayType, TupleType, RecordType, PrimitiveType, UnknownType,
    INT_TYPE, FLOAT_TYPE, STRING_TYPE, BOOL_TYPE, NONE_TYPE, UNKNOWN_TYPE,
    TypeInference, UnificationError, TypeEnv, TypeScheme,
    TypeKind, FreshVarGen,
    parse_type, unify_types, create_union_type, create_function_type
)

from .type_registry import (
    TypeRegistry, TypeInfo, FunctionInfo,
    create_type_registry
)

from .typecheck import (
    TypeChecker, TypeCheckResult,
    typecheck_program
)

from .errors import (
    NoodleError, SemanticError, ErrorCode,
    SourceLocation, ErrorReporter
)


# ==================== PUBLIC API ====================

@dataclass
class TypeCheckReport:
    """Complete report of type checking a program"""
    success: bool
    errors: List[NoodleError]
    warnings: List[NoodleError]
    variable_types: Dict[str, Type]
    function_types: Dict[str, Type]
    custom_types: Dict[str, Type]
    statistics: Dict[str, int]
    
    def has_errors(self) -> bool:
        """Check if any errors occurred"""
        return len(self.errors) > 0
    
    def format_report(self, include_warnings: bool = True) -> str:
        """Format complete report as string"""
        lines = []
        
        # Header
        lines.append("=" * 60)
        lines.append("TYPE CHECK RAPPORT")
        lines.append("=" * 60)
        
        # Summary
        lines.append(f"\nResultaat: {'SUCCES' if self.success else 'MISLUKT'}")
        lines.append(f"Fouten: {len(self.errors)}")
        if include_warnings:
            lines.append(f"Waarschuwingen: {len(self.warnings)}")
        
        # Errors
        if self.errors:
            lines.append("\n" + "-" * 60)
            lines.append("FOUTEN:")
            lines.append("-" * 60)
            for error in self.errors:
                lines.append(str(error))
                lines.append("")
        
        # Warnings
        if include_warnings and self.warnings:
            lines.append("\n" + "-" * 60)
            lines.append("WAARSCHUWINGEN:")
            lines.append("-" * 60)
            for warning in self.warnings:
                lines.append(str(warning))
                lines.append("")
        
        # Type information
        if self.success:
            lines.append("\n" + "-" * 60)
            lines.append("TYPE INFORMATIE:")
            lines.append("-" * 60)
            
            if self.variable_types:
                lines.append("\nVariabelen:")
                for name, type_obj in sorted(self.variable_types.items()):
                    lines.append(f"  {name}: {type_obj}")
            
            if self.function_types:
                lines.append("\nFuncties:")
                for name, type_obj in sorted(self.function_types.items()):
                    lines.append(f"  {name}: {type_obj}")
            
            if self.custom_types:
                lines.append("\nCustom Types:")
                for name, type_obj in sorted(self.custom_types.items()):
                    lines.append(f"  {name}: {type_obj}")
        
        # Statistics
        lines.append("\n" + "-" * 60)
        lines.append("STATISTIEKEN:")
        lines.append("-" * 60)
        for key, value in self.statistics.items():
            lines.append(f"  {key}: {value}")
        
        lines.append("\n" + "=" * 60)
        
        return "\n".join(lines)


class NoodleTypeSystem:
    """
    Complete type system for Noodle language.
    
    Provides unified interface for:
    - Type checking programs
    - Type inference
    - Type registry management
    - Error reporting
    """
    
    def __init__(self, use_dutch: bool = True):
        self.use_dutch = use_dutch
        self.checker = TypeChecker(use_dutch=use_dutch)
    
    def check_program(self, ast: Any, source: str = None) -> TypeCheckReport:
        """
        Type check a complete program.
        
        Args:
            ast: AST from parser (ProgramNode)
            source: Original source code for error messages
        
        Returns:
            TypeCheckReport with results
        """
        success, var_types, _ = self.checker.check_program(ast, source)
        
        type_info = self.checker.get_type_info()
        
        stats = self.checker.registry.get_statistics()
        stats['total_errors'] = len(self.checker.errors)
        stats['total_warnings'] = len(self.checker.warnings)
        
        return TypeCheckReport(
            success=success,
            errors=self.checker.errors.copy(),
            warnings=self.checker.warnings.copy(),
            variable_types=var_types,
            function_types={
                name: self.checker.registry.functions[name].type_obj
                for name in type_info['functions'].keys()
            },
            custom_types={
                name: self.checker.registry.custom_types[name].type_obj
                for name in type_info['custom_types'].keys()
            },
            statistics=stats
        )
    
    def check_expression(self, expr: Any) -> TypeCheckResult:
        """Type check a single expression"""
        return self.checker.check_expression(expr)
    
    def check_statement(self, stmt: Any) -> TypeCheckResult:
        """Type check a single statement"""
        return self.checker.check_statement(stmt)
    
    def parse_type(self, type_str: str) -> Type:
        """Parse a type annotation string"""
        return self.checker.inference.parse_type_annotation(type_str)
    
    def get_type_registry(self) -> TypeRegistry:
        """Get the type registry"""
        return self.checker.registry
    
    def reset(self) -> None:
        """Reset the type system for a new program"""
        self.checker = TypeChecker(use_dutch=self.use_dutch)


# ==================== INTEGRATION WITH COMPILER ====================

def integrate_with_compiler(compiler_class: type) -> type:
    """
    Decorator to integrate type checking with a compiler class.
    
    Usage:
        @integrate_with_compiler
        class MyCompiler:
            def compile(self, source):
                # ... existing compile logic ...
                pass
    
    The compiler will automatically type check before compilation.
    """
    original_compile = compiler_class.compile
    
    def compile_with_typecheck(self, source: str, skip_typecheck: bool = False, **kwargs):
        """Compile with optional type checking"""
        
        if not skip_typecheck:
            # Parse first
            from .parser_new import parse_source_new
            ast = parse_source_new(source)
            
            # Type check
            type_system = NoodleTypeSystem()
            report = type_system.check_program(ast, source)
            
            if not report.success:
                # Report type errors
                error_msg = report.format_report()
                raise TypeError(f"Type checking failed:\n{error_msg}")
            
            # Store type info for later use
            self.type_info = {
                'variables': report.variable_types,
                'functions': report.function_types,
                'custom_types': report.custom_types
            }
        
        # Continue with original compile
        return original_compile(self, source, **kwargs)
    
    compiler_class.compile = compile_with_typecheck
    return compiler_class


# ==================== CONVENIENCE FUNCTIONS ====================

def check_types(ast: Any, source: str = None) -> TypeCheckReport:
    """
    Quick type check of a program.
    
    Args:
        ast: AST from parser
        source: Original source code
    
    Returns:
        TypeCheckReport
    """
    system = NoodleTypeSystem()
    return system.check_program(ast, source)


def infer_type_of_expression(expr: Any) -> Type:
    """
    Infer the type of a single expression.
    
    Args:
        expr: Expression AST node
    
    Returns:
        Inferred type
    """
    system = NoodleTypeSystem()
    result = system.check_expression(expr)
    return result.type_obj


# ==================== EXPORTS ====================

__all__ = [
    # Main API
    'NoodleTypeSystem',
    'TypeCheckReport',
    'check_types',
    'infer_type_of_expression',
    'integrate_with_compiler',
    
    # Type classes (from type_inference)
    'Type',
    'TypeVar',
    'FunctionType',
    'GenericType',
    'UnionType',
    'ArrayType',
    'TupleType',
    'RecordType',
    'PrimitiveType',
    'UnknownType',
    
    # Type constants
    'INT_TYPE',
    'FLOAT_TYPE',
    'STRING_TYPE',
    'BOOL_TYPE',
    'NONE_TYPE',
    'UNKNOWN_TYPE',
    
    # Type utilities
    'TypeInference',
    'TypeRegistry',
    'TypeChecker',
    'parse_type',
    'unify_types',
    'create_union_type',
    'create_function_type',
    
    # Error handling
    'TypeCheckResult',
    'UnificationError',
]


# ==================== EXAMPLE USAGE ====================

if __name__ == "__main__":
    print("Noodle Type System - Voorbeeld Gebruik")
    print("=" * 60)
    
    # Example 1: Simple type checking
    print("\n[VOORBEELD 1] Simpel Programma")
    print("-" * 60)
    
    from parser_new import (
        ProgramNode, LetStatementNode, FunctionDefinitionNode,
        IdentifierNode, NumberLiteralNode, BinaryExpressionNode,
        ReturnStatementNode, ParameterNode,
        SourceLocation
    )
    
    loc = SourceLocation("<voorbeeld>", 1, 1, 0)
    
    # Create AST for:
    # let x = 42
    # def add(a: int, b: int): int {
    #     return a + b
    # }
    
    program = ProgramNode([
        # let x = 42
        LetStatementNode(
            name="x",
            type_annotation=None,  # Infer from initializer
            initializer=NumberLiteralNode(42, loc),
            location=loc
        ),
        
        # def add(a: int, b: int): int { return a + b }
        FunctionDefinitionNode(
            name="add",
            parameters=[
                ParameterNode("a", "int", loc),
                ParameterNode("b", "int", loc)
            ],
            return_type="int",
            body=[
                ReturnStatementNode(
                    BinaryExpressionNode(
                        operator="+",
                        left=IdentifierNode("a", loc),
                        right=IdentifierNode("b", loc),
                        location=loc
                    ),
                    loc
                )
            ],
            location=loc
        )
    ], loc)
    
    # Type check
    type_system = NoodleTypeSystem()
    report = type_system.check_program(program)
    
    print(report.format_report())
    
    # Example 2: Type inference
    print("\n[VOORBEELD 2] Type Inference")
    print("-" * 60)
    
    expr = BinaryExpressionNode(
        operator="+",
        left=NumberLiteralNode(10, loc),
        right=NumberLiteralNode(20, loc),
        location=loc
    )
    
    inferred_type = infer_type_of_expression(expr)
    print(f"Expressie: 10 + 20")
    print(f"Inferred type: {inferred_type}")
    
    # Example 3: Parse type annotations
    print("\n[VOORBEELD 3] Type Annotations Parseren")
    print("-" * 60)
    
    type_annotations = [
        "int",
        "string",
        "int | string",
        "int | string | None",
        "(int, string) -> bool",
        "[int]",
        "List<int>",
        "{ naam: string, leeftijd: int }"
    ]
    
    for annotation in type_annotations:
        parsed = parse_type(annotation)
        print(f"  {annotation:30} -> {parsed}")
    
    # Example 4: Type errors
    print("\n[VOORBEELD 4] Type Fouten")
    print("-" * 60)
    
    # Program with type error:
    # let x: int = "hello"
    
    program_with_error = ProgramNode([
        LetStatementNode(
            name="x",
            type_annotation="int",
            initializer=StringLiteralNode("hello", loc),  # Wrong type!
            location=loc
        )
    ], loc)
    
    from parser_new import StringLiteralNode
    
    report_with_error = type_system.check_program(program_with_error)
    
    if report_with_error.has_errors():
        print("Type fouten gevonden:")
        for error in report_with_error.errors:
            print(f"  - {error.message}")
    
    print("\n" + "=" * 60)
    print("Voorbeelden voltooid!")
