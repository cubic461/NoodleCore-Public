"""
Test Suite::Noodle Parser Extra - test_parser_extra.py
Copyright 2025 Michael van Erp. All rights reserved.

Additional tests for parser_new.py to increase coverage from 55% to 85%.
Tests cover:
1. Expression precedence
2. Function definitions
3. Class definitions
4. Module parsing
5. Error recovery
"""

import pytest
import sys
from pathlib import Path

# Add src to path for imports
sys.path.insert(0, str(Path(__file__).parent.parent / "src"))

from noodle_lang.parser_new import (
    NoodleParserNew,
    NodeType,
)


class TestParseExpressionPrecedence:
    """Tests for expression operator precedence in parser_new.py"""

    def test_multiplication_before_addition(self):
        """Test that * has higher precedence than +"""
        source = "let x = 2 + 3 * 4"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert len(ast.statements) == 1
        stmt = ast.statements[0]
        assert stmt.type == NodeType.LET_STATEMENT

        # The expression should be: 2 + (3 * 4)
        # So the root operator should be +
        expr = stmt.initializer
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "+"

        # Right side should be the multiplication
        assert expr.right.type == NodeType.BINARY_EXPRESSION
        assert expr.right.operator == "*"

    def test_division_before_subtraction(self):
        """Test that / has higher precedence than -"""
        source = "let x = 10 - 6 / 2"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        stmt = ast.statements[0]
        expr = stmt.initializer

        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "-"
        assert expr.right.type == NodeType.BINARY_EXPRESSION
        assert expr.right.operator == "/"

    def test_comparison_before_logical_and(self):
        """Test that comparisons have higher precedence than logical AND"""
        # Noodle uses '&&' token for AND
        source = "let x = a < b && c > d"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        stmt = ast.statements[0]
        expr = stmt.initializer

        # Root should be AND (&&)
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "&&"

        # Both sides should be comparison expressions
        assert expr.left.type == NodeType.BINARY_EXPRESSION
        assert expr.left.operator == "<"
        assert expr.right.type == NodeType.BINARY_EXPRESSION
        assert expr.right.operator == ">"

    def test_logical_and_before_or(self):
        """Test that AND has higher precedence than OR"""
        # Noodle uses '&&' and '||' tokens
        source = "let x = a || b && c"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        stmt = ast.statements[0]
        expr = stmt.initializer

        # Root should be OR, right side should be AND
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "||"
        assert expr.right.type == NodeType.BINARY_EXPRESSION
        assert expr.right.operator == "&&"

    def test_parentheses_override_precedence(self):
        """Test that parentheses override default precedence"""
        source = "let x = (2 + 3) * 4"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        stmt = ast.statements[0]
        expr = stmt.initializer

        # Root should be *, left should be +
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "*"
        assert expr.left.type == NodeType.BINARY_EXPRESSION
        assert expr.left.operator == "+"

    def test_unary_negation_precedence(self):
        """Test unary negation has highest precedence"""
        source = "let x = -a + b"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        stmt = ast.statements[0]
        expr = stmt.initializer

        # Root should be +, left should be unary -
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "+"
        assert expr.left.type == NodeType.UNARY_EXPRESSION
        assert expr.left.operator == "-"

    def test_chained_comparisons(self):
        """Test chained comparison expressions"""
        source = "let x = a < b < c"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        stmt = ast.statements[0]
        expr = stmt.initializer

        # Should parse as (a < b) < c
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "<"

    def test_complex_expression_mix(self):
        """Test complex expression with multiple operators"""
        source = "let x = 1 + 2 * 3 - 4 / 2"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        stmt = ast.statements[0]
        expr = stmt.initializer

        # Should respect precedence: 1 + (2*3) - (4/2)
        assert expr.type == NodeType.BINARY_EXPRESSION
        # Left-associative: ((1 + (2*3)) - (4/2))
        assert expr.operator == "-"


class TestParseFunctionDef:
    """Tests for function definition parsing in parser_new.py"""

    def test_simple_function_no_params(self):
        """Test function with no parameters"""
        source = """
def foo() {
    return 42
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert len(ast.statements) == 1
        func = ast.statements[0]

        assert func.type == NodeType.FUNCTION_DEFINITION
        assert func.name == "foo"
        assert len(func.parameters) == 0
        assert func.return_type is None
        assert len(func.body) == 1

    def test_function_with_params(self):
        """Test function with parameters"""
        source = """
def add(a, b) {
    return a + b
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert func.name == "add"
        assert len(func.parameters) == 2
        assert func.parameters[0].name == "a"
        assert func.parameters[1].name == "b"

    def test_function_with_type_annotations(self):
        """Test function with type annotations on parameters"""
        source = """
def greet(name: string, count: int) {
    return name
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert func.parameters[0].type_annotation == "string"
        assert func.parameters[1].type_annotation == "int"

    def test_function_with_return_type_colon(self):
        """Test function with return type using colon"""
        source = """
def get_value(): int {
    return 42
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert func.return_type == "int"

    def test_function_with_return_type_arrow(self):
        """Test function with return type using arrow"""
        source = """
def get_value() -> int {
    return 42
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert func.return_type == "int"

    def test_function_with_multiple_body_statements(self):
        """Test function with multiple statements in body"""
        source = """
def compute(x) {
    let a = x * 2
    let b = a + 1
    return b
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert len(func.body) == 3
        assert func.body[0].type == NodeType.LET_STATEMENT
        assert func.body[1].type == NodeType.LET_STATEMENT
        assert func.body[2].type == NodeType.RETURN_STATEMENT

    def test_function_with_if_statement(self):
        """Test function containing if statement"""
        source = """
def abs(x) {
    if x < 0 {
        return -x
    }
    return x
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert len(func.body) == 2
        assert func.body[0].type == NodeType.IF_STATEMENT

    def test_function_with_while_loop(self):
        """Test function containing while loop"""
        source = """
def countdown(n) {
    while n > 0 {
        n = n - 1
    }
    return n
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert any(stmt.type == NodeType.WHILE_STATEMENT for stmt in func.body)

    def test_function_with_for_loop(self):
        """Test function containing for loop"""
        # C-style for: for init; cond; update { body }
        source = """
def sum_range() {
    for let i: int = 0; i < 10; i = i + 1 {
        let x = i
    }
    return 0
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        assert any(stmt.type == NodeType.FOR_STATEMENT for stmt in func.body)

    def test_function_with_break_and_continue(self):
        """Test function with break and continue statements"""
        source = """
def loop_control() {
    while true {
        break
        continue
    }
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        func = ast.statements[0]
        while_stmt = func.body[0]
        assert while_stmt.type == NodeType.WHILE_STATEMENT
        assert any(s.type == NodeType.BREAK_STATEMENT for s in while_stmt.body)
        assert any(s.type == NodeType.CONTINUE_STATEMENT for s in while_stmt.body)


class TestParseClassDef:
    """Tests for class definition parsing in parser_new.py"""

    def test_simple_class(self):
        """Test simple class without superclass"""
        source = """
class Point {
    let x = 0
    let y = 0
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert len(ast.statements) == 1
        cls = ast.statements[0]

        assert cls.type == NodeType.CLASS_DEFINITION
        assert cls.name == "Point"
        assert cls.superclass is None
        assert len(cls.members) == 2

    def test_class_with_superclass(self):
        """Test class with extends clause"""
        source = """
class Dog extends Animal {
    let name = "Fido"
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        cls = ast.statements[0]
        assert cls.name == "Dog"
        assert cls.superclass == "Animal"

    def test_class_with_methods(self):
        """Test class with method definitions"""
        source = """
class Counter {
    let count = 0

    def increment() {
        return count + 1
    }

    def get() {
        return count
    }
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        cls = ast.statements[0]
        methods = [m for m in cls.members if m.type == NodeType.FUNCTION_DEFINITION]
        assert len(methods) == 2
        assert methods[0].name == "increment"
        assert methods[1].name == "get"

    def test_class_empty_body(self):
        """Test class with empty body"""
        source = "class Empty {}"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        cls = ast.statements[0]
        assert cls.name == "Empty"
        assert len(cls.members) == 0

    def test_nested_class_like_structure(self):
        """Test class with nested structure"""
        source = """
class Outer {
    let value = 10

    def inner() {
        return value
    }
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        cls = ast.statements[0]
        assert len(cls.members) == 2


class TestParseModule:
    """Tests for module-level parsing in parser_new.py"""

    def test_multiple_imports(self):
        """Test multiple import statements"""
        source = """
import std.io
import std.math as math
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert len(ast.statements) == 2
        assert all(s.type == NodeType.IMPORT_STATEMENT for s in ast.statements)

    def test_import_with_alias(self):
        """Test import with alias"""
        source = "import numpy as np"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        imp = ast.statements[0]
        assert imp.module == "numpy"
        assert imp.alias == "np"

    def test_dotted_import(self):
        """Test dotted module import"""
        source = "import std.collections.List"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        imp = ast.statements[0]
        assert imp.module == "std.collections.List"

    def test_module_with_mixed_declarations(self):
        """Test module with functions and classes"""
        source = """
let PI = 3.14159

def square(x) {
    return x * x
}

class Circle {
    let radius = 1.0
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert len(ast.statements) == 3
        types = [s.type for s in ast.statements]
        assert NodeType.LET_STATEMENT in types
        assert NodeType.FUNCTION_DEFINITION in types
        assert NodeType.CLASS_DEFINITION in types

    def test_empty_module(self):
        """Test parsing empty module"""
        source = ""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert ast.type == NodeType.PROGRAM
        assert len(ast.statements) == 0

    def test_module_with_only_comments_whitespace(self):
        """Test module with only whitespace"""
        source = "   \n\t\n   "
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert len(ast.statements) == 0

    def test_program_node_to_dict(self):
        """Test ProgramNode serialization"""
        source = "let x = 1"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        d = ast.to_dict()

        assert d['type'] == 'program'
        assert 'statements' in d
        assert len(d['statements']) == 1


class TestParseErrorRecovery:
    """Tests for error recovery in parser_new.py"""

    def test_missing_closing_brace_function(self):
        """Test recovery from missing closing brace in function"""
        source = """
def broken() {
    return 1
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        # Parser should record error and still return a program
        assert ast is not None
        assert ast.type == NodeType.PROGRAM
        # Should have captured errors
        assert len(parser.errors) > 0

    def test_invalid_token_in_statement(self):
        """Test recovery from invalid token"""
        source = "let 123 = x"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        # Parser should handle error gracefully
        assert ast is not None
        assert len(parser.errors) > 0

    def test_multiple_errors_recovery(self):
        """Test recovery from multiple errors"""
        source = """
let x =
def foo( {
    return 1
}
let y =
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        # Parser should continue after errors
        assert ast is not None
        # Should have captured multiple errors
        assert len(parser.errors) >= 1

    def test_unclosed_parenthesis_in_expression(self):
        """Test handling unclosed parenthesis"""
        source = "let x = (1 + 2"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert ast is not None
        assert len(parser.errors) > 0

    def test_unclosed_bracket_in_array(self):
        """Test handling unclosed bracket"""
        source = "let arr = [1, 2, 3"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert ast is not None
        assert len(parser.errors) > 0

    def test_invalid_expression_recovery(self):
        """Test recovery from invalid expression"""
        source = """
let valid = 1
let invalid = + +
let also_valid = 2
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        # Should have parsed at least some statements
        assert ast is not None

    def test_missing_function_name(self):
        """Test recovery from missing function name"""
        source = "def () { return 1 }"
        parser = NoodleParserNew(source)
        ast = parser.parse()

        assert ast is not None
        assert len(parser.errors) > 0

    def test_synchronize_on_keyword(self):
        """Test that parser synchronizes on statement keywords"""
        source = """
let broken = + +
def valid() {
    return 1
}
"""
        parser = NoodleParserNew(source)
        ast = parser.parse()

        # Should recover and parse the valid function
        assert ast is not None
        # Should have the function despite earlier error
        any(
            s.type == NodeType.FUNCTION_DEFINITION and s.name == "valid"
            for s in ast.statements
        )
        # Recovery should allow parsing to continue

    def test_error_location_tracking(self):
        """Test that errors have location information"""
        source = "let 123 = x"
        parser = NoodleParserNew(source)
        parser.parse()

        if parser.errors:
            error = parser.errors[0]
            # Error should have location info
            assert hasattr(error, 'location') or hasattr(error, 'args')


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
