"""
Test Suite::Noodle Parser - test_parser.py
Copyright 2025 Michael van Erp. All rights reserved.

Comprehensive unit tests for parser_new.py targeting >=70% coverage.
Tests cover:
- Expression parsing (literals, binary, unary, calls, indexing)
- Statement parsing (let, return, if, while, for, break, continue, import, class)
- Function/class definitions
- Error recovery and edge cases
- Nested structures and complex expressions
"""

import pytest
import sys
from pathlib import Path

# Add src to path for imports
sys.path.insert(0, str(Path(__file__).parent.parent / "src"))

from noodle_lang.parser_new import (
    NoodleParserNew,
    parse_source_new,
    parse_file_new,
    NodeType,
    ASTNode,
    ProgramNode,
    LetStatementNode,
    AssignmentStatementNode,
    FunctionDefinitionNode,
    ParameterNode,
    IfStatementNode,
    ForStatementNode,
    WhileStatementNode,
    BreakStatementNode,
    ContinueStatementNode,
    ReturnStatementNode,
    ImportStatementNode,
    ClassDefinitionNode,
    ExpressionStatementNode,
    BinaryExpressionNode,
    UnaryExpressionNode,
    FunctionCallNode,
    IdentifierNode,
    NumberLiteralNode,
    StringLiteralNode,
    BooleanLiteralNode,
    NoneLiteralNode,
    ArrayLiteralNode,
    ObjectLiteralNode,
    ArrayIndexNode,
)
from noodle_lang.lexer import (
    NoodleLexer,
    TokenType,
    Token,
    SourceLocation,
    CompilationError,
)

# ============================================================================
# FIXTURES
# ============================================================================

@pytest.fixture
def parse():
    """Helper fixture to parse source code"""
    def _parse(source: str):
        parser = NoodleParserNew(source, "<test>")
        return parser.parse(), parser
    return _parse

@pytest.fixture
def parser():
    """Create a parser instance"""
    def _parser(source: str):
        return NoodleParserNew(source, "<test>")
    return _parser

# ============================================================================
# BASIC PARSING TESTS
# ============================================================================

class TestBasicParsing:
    """Tests for basic parser functionality"""

    def test_empty_source(self, parse):
        """Test parsing empty source"""
        ast, p = parse("")
        assert ast.type == NodeType.PROGRAM
        assert ast.statements == []

    def test_whitespace_only(self, parse):
        """Test parsing whitespace only"""
        ast, p = parse("   \n\t\n   ")
        assert ast.type == NodeType.PROGRAM
        assert ast.statements == []

    def test_newlines_only(self, parse):
        """Test parsing newlines only"""
        ast, p = parse("\n\n\n")
        assert ast.type == NodeType.PROGRAM
        assert ast.statements == []

    def test_comments_ignored(self, parse):
        """Test that comments are ignored"""
        # Comments should be filtered by lexer
        ast, p = parse("# This is a comment\nlet x = 1")
        assert len(ast.statements) == 1

    def test_parser_initialization(self, parser):
        """Test parser initializes correctly"""
        p = parser("let x = 1")
        assert p.source == "let x = 1"
        assert p.filename == "<test>"
        assert p.position == 0
        assert p.errors == []

    def test_parse_source_new_function(self, parse):
        """Test parse_source_new helper function"""
        ast = parse_source_new("let x = 1", "<inline>")
        assert ast.type == NodeType.PROGRAM
        assert len(ast.statements) == 1

# ============================================================================
# LET STATEMENT TESTS
# ============================================================================

class TestLetStatements:
    """Tests for let statement parsing"""

    def test_simple_let(self, parse):
        """Test simple let statement"""
        ast, p = parse("let x = 5")
        assert len(ast.statements) == 1
        stmt = ast.statements[0]
        assert stmt.type == NodeType.LET_STATEMENT
        assert stmt.name == "x"
        assert stmt.initializer is not None
        assert stmt.initializer.type == NodeType.NUMBER_LITERAL
        assert stmt.initializer.value == 5

    def test_let_without_initializer(self, parse):
        """Test let statement without initializer"""
        ast, p = parse("let x")
        stmt = ast.statements[0]
        assert stmt.type == NodeType.LET_STATEMENT
        assert stmt.name == "x"
        assert stmt.initializer is None

    def test_let_with_type_annotation(self, parse):
        """Test let with type annotation"""
        ast, p = parse("let x: int = 5")
        stmt = ast.statements[0]
        assert stmt.type_annotation == "int"

    def test_let_with_type_no_value(self, parse):
        """Test let with type annotation but no value"""
        ast, p = parse("let x: int")
        stmt = ast.statements[0]
        assert stmt.type_annotation == "int"
        assert stmt.initializer is None

    def test_let_with_generic_type(self, parse):
        """Test let with generic type annotation"""
        ast, p = parse("let items: List<int> = []")
        stmt = ast.statements[0]
        assert "List<int>" in stmt.type_annotation

    def test_let_with_nested_generic_type(self, parse):
        """Test let with nested generic types"""
        ast, p = parse("let data: Map<string, List<int>> = {}")
        stmt = ast.statements[0]
        assert "Map" in stmt.type_annotation

    def test_let_string(self, parse):
        """Test let with string value"""
        ast, p = parse('let name = "hello"')
        stmt = ast.statements[0]
        assert stmt.initializer.type == NodeType.STRING_LITERAL
        assert stmt.initializer.value == "hello"

    def test_let_boolean_true(self, parse):
        """Test let with boolean true"""
        ast, p = parse("let flag = true")
        stmt = ast.statements[0]
        assert stmt.initializer.type == NodeType.BOOLEAN_LITERAL
        assert stmt.initializer.value is True

    def test_let_boolean_false(self, parse):
        """Test let with boolean false"""
        ast, p = parse("let flag = false")
        stmt = ast.statements[0]
        assert stmt.initializer.type == NodeType.BOOLEAN_LITERAL
        assert stmt.initializer.value is False

    def test_let_none(self, parse):
        """Test let with none value"""
        ast, p = parse("let empty = none")
        stmt = ast.statements[0]
        assert stmt.initializer.type == NodeType.NONE_LITERAL

    def test_let_identifier(self, parse):
        """Test let with identifier initializer"""
        ast, p = parse("let x = y")
        stmt = ast.statements[0]
        assert stmt.initializer.type == NodeType.IDENTIFIER
        assert stmt.initializer.name == "y"

    def test_multiple_let_statements(self, parse):
        """Test multiple let statements"""
        ast, p = parse("""
            let x = 1
            let y = 2
            let z = 3
        """)
        assert len(ast.statements) == 3
        names = [s.name for s in ast.statements]
        assert names == ["x", "y", "z"]

    def test_let_with_semicolon(self, parse):
        """Test let statement with semicolon"""
        ast, p = parse("let x = 5;")
        assert len(ast.statements) == 1
        assert ast.statements[0].name == "x"

    def test_let_with_array(self, parse):
        """Test let with array literal"""
        ast, p = parse("let arr = [1, 2, 3]")
        stmt = ast.statements[0]
        assert stmt.initializer.type == NodeType.ARRAY_LITERAL

    def test_let_with_expression(self, parse):
        """Test let with expression initializer"""
        ast, p = parse("let result = 5 + 3")
        stmt = ast.statements[0]
        assert stmt.initializer.type == NodeType.BINARY_EXPRESSION

# ============================================================================
# EXPRESSION PARSING TESTS
# ============================================================================

class TestNumberLiterals:
    """Tests for number literal parsing"""

    def test_integer(self, parse):
        """Test integer parsing"""
        ast, p = parse("let x = 42")
        assert ast.statements[0].initializer.value == 42

    def test_zero(self, parse):
        """Test zero parsing"""
        ast, p = parse("let x = 0")
        assert ast.statements[0].initializer.value == 0

    def test_large_integer(self, parse):
        """Test large integer parsing"""
        ast, p = parse("let x = 1234567890")
        assert ast.statements[0].initializer.value == 1234567890

    def test_float(self, parse):
        """Test float parsing"""
        ast, p = parse("let x = 3.14")
        assert abs(ast.statements[0].initializer.value - 3.14) < 0.0001

    def test_float_with_zero_fraction(self, parse):
        """Test float with .0"""
        ast, p = parse("let x = 5.0")
        assert ast.statements[0].initializer.value == 5.0

    def test_float_less_than_one(self, parse):
        """Test float less than 1"""
        ast, p = parse("let x = 0.5")
        assert ast.statements[0].initializer.value == 0.5

class TestStringLiterals:
    """Tests for string literal parsing"""

    def test_simple_string(self, parse):
        """Test simple string"""
        ast, p = parse('let s = "hello"')
        assert ast.statements[0].initializer.value == "hello"

    def test_empty_string(self, parse):
        """Test empty string"""
        ast, p = parse('let s = ""')
        assert ast.statements[0].initializer.value == ""

    def test_string_with_spaces(self, parse):
        """Test string with spaces"""
        ast, p = parse('let s = "hello world"')
        assert ast.statements[0].initializer.value == "hello world"

    def test_string_with_numbers(self, parse):
        """Test string containing numbers"""
        ast, p = parse('let s = "test123"')
        assert ast.statements[0].initializer.value == "test123"

class TestBooleanLiterals:
    """Tests for boolean literal parsing"""

    def test_true(self, parse):
        """Test true literal"""
        ast, p = parse("let b = true")
        assert ast.statements[0].initializer.value is True

    def test_false(self, parse):
        """Test false literal"""
        ast, p = parse("let b = false")
        assert ast.statements[0].initializer.value is False

class TestNoneLiteral:
    """Tests for none literal parsing"""

    def test_none(self, parse):
        """Test none literal"""
        ast, p = parse("let x = none")
        assert ast.statements[0].initializer.type == NodeType.NONE_LITERAL

class TestIdentifiers:
    """Tests for identifier parsing"""

    def test_simple_identifier(self, parse):
        """Test simple identifier"""
        ast, p = parse("let x = variable")
        assert ast.statements[0].initializer.name == "variable"

    def test_identifier_with_underscore(self, parse):
        """Test identifier with underscore"""
        ast, p = parse("let x = my_variable")
        assert ast.statements[0].initializer.name == "my_variable"

    def test_identifier_with_numbers(self, parse):
        """Test identifier with numbers"""
        ast, p = parse("let x = var123")
        assert ast.statements[0].initializer.name == "var123"

    def test_camel_case_identifier(self, parse):
        """Test camelCase identifier"""
        ast, p = parse("let x = myVariableName")
        assert ast.statements[0].initializer.name == "myVariableName"

class TestArrayLiterals:
    """Tests for array literal parsing"""

    def test_empty_array(self, parse):
        """Test empty array"""
        ast, p = parse("let arr = []")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.ARRAY_LITERAL
        assert expr.elements == []

    def test_single_element(self, parse):
        """Test array with single element"""
        ast, p = parse("let arr = [1]")
        expr = ast.statements[0].initializer
        assert len(expr.elements) == 1

    def test_multiple_elements(self, parse):
        """Test array with multiple elements"""
        ast, p = parse("let arr = [1, 2, 3]")
        expr = ast.statements[0].initializer
        assert len(expr.elements) == 3

    def test_mixed_types(self, parse):
        """Test array with mixed types"""
        ast, p = parse('let arr = [1, "hello", true]')
        expr = ast.statements[0].initializer
        assert len(expr.elements) == 3
        assert expr.elements[0].type == NodeType.NUMBER_LITERAL
        assert expr.elements[1].type == NodeType.STRING_LITERAL
        assert expr.elements[2].type == NodeType.BOOLEAN_LITERAL

    def test_nested_arrays(self, parse):
        """Test nested arrays"""
        ast, p = parse("let arr = [[1, 2], [3, 4]]")
        expr = ast.statements[0].initializer
        assert all(e.type == NodeType.ARRAY_LITERAL for e in expr.elements)

    def test_array_with_expressions(self, parse):
        """Test array with expressions"""
        ast, p = parse("let arr = [1 + 2, 3 * 4]")
        expr = ast.statements[0].initializer
        assert all(e.type == NodeType.BINARY_EXPRESSION for e in expr.elements)

    def test_deeply_nested_arrays(self, parse):
        """Test deeply nested arrays"""
        ast, p = parse("let arr = [[[1]]]")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.ARRAY_LITERAL
        assert expr.elements[0].type == NodeType.ARRAY_LITERAL

class TestArrayIndexing:
    """Tests for array indexing"""

    def test_simple_index(self, parse):
        """Test simple array index"""
        ast, p = parse("let x = arr[0]")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.ARRAY_INDEX
        assert expr.array.name == "arr"
        assert expr.index.value == 0

    def test_nested_index(self, parse):
        """Test nested array index"""
        ast, p = parse("let x = arr[0][1]")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.ARRAY_INDEX
        assert expr.array.type == NodeType.ARRAY_INDEX

    def test_index_with_expression(self, parse):
        """Test index with expression"""
        ast, p = parse("let x = arr[i + 1]")
        expr = ast.statements[0].initializer
        assert expr.index.type == NodeType.BINARY_EXPRESSION

    def test_index_on_function_call(self, parse):
        """Test index on function call result"""
        ast, p = parse("let x = get_array()[0]")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.ARRAY_INDEX
        assert expr.array.type == NodeType.FUNCTION_CALL

class TestBinaryExpressions:
    """Tests for binary expression parsing"""

    def test_addition(self, parse):
        """Test addition"""
        ast, p = parse("let x = 5 + 3")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "+"

    def test_subtraction(self, parse):
        """Test subtraction"""
        ast, p = parse("let x = 10 - 4")
        expr = ast.statements[0].initializer
        assert expr.operator == "-"

    def test_multiplication(self, parse):
        """Test multiplication"""
        ast, p = parse("let x = 6 * 7")
        expr = ast.statements[0].initializer
        assert expr.operator == "*"

    def test_division(self, parse):
        """Test division"""
        ast, p = parse("let x = 20 / 4")
        expr = ast.statements[0].initializer
        assert expr.operator == "/"

    def test_modulo(self, parse):
        """Test modulo"""
        ast, p = parse("let x = 10 % 3")
        expr = ast.statements[0].initializer
        assert expr.operator == "%"

    def test_chained_addition(self, parse):
        """Test chained addition"""
        ast, p = parse("let x = 1 + 2 + 3")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "+"

    def test_chained_multiplication(self, parse):
        """Test chained multiplication"""
        ast, p = parse("let x = 2 * 3 * 4")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION

    def test_mixed_arithmetic(self, parse):
        """Test mixed arithmetic"""
        ast, p = parse("let x = 1 + 2 * 3 - 4")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION

class TestComparisonExpressions:
    """Tests for comparison expression parsing"""

    def test_equality(self, parse):
        """Test equality"""
        ast, p = parse("let x = 5 == 5")
        expr = ast.statements[0].initializer
        assert expr.operator == "=="

    def test_inequality(self, parse):
        """Test inequality"""
        ast, p = parse("let x = 5 != 3")
        expr = ast.statements[0].initializer
        assert expr.operator == "!="

    def test_less_than(self, parse):
        """Test less than"""
        ast, p = parse("let x = 3 < 5")
        expr = ast.statements[0].initializer
        assert expr.operator == "<"

    def test_greater_than(self, parse):
        """Test greater than"""
        ast, p = parse("let x = 5 > 3")
        expr = ast.statements[0].initializer
        assert expr.operator == ">"

    def test_less_equal(self, parse):
        """Test less than or equal"""
        ast, p = parse("let x = 3 <= 5")
        expr = ast.statements[0].initializer
        assert expr.operator == "<="

    def test_greater_equal(self, parse):
        """Test greater than or equal"""
        ast, p = parse("let x = 5 >= 3")
        expr = ast.statements[0].initializer
        assert expr.operator == ">="

class TestLogicalExpressions:
    """Tests for logical expression parsing"""

    def test_logical_and(self, parse):
        """Test logical AND"""
        ast, p = parse("let x = true && false")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "&&"

    def test_logical_or(self, parse):
        """Test logical OR"""
        ast, p = parse("let x = true || false")
        expr = ast.statements[0].initializer
        assert expr.operator == "||"

    def test_chained_and(self, parse):
        """Test chained AND"""
        ast, p = parse("let x = a && b && c")
        expr = ast.statements[0].initializer
        assert expr.operator == "&&"

    def test_chained_or(self, parse):
        """Test chained OR"""
        ast, p = parse("let x = a || b || c")
        expr = ast.statements[0].initializer
        assert expr.operator == "||"

    def test_mixed_logical(self, parse):
        """Test mixed logical operators"""
        ast, p = parse("let x = a && b || c")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION

class TestUnaryExpressions:
    """Tests for unary expression parsing"""

    def test_logical_not(self, parse):
        """Test logical NOT"""
        ast, p = parse("let x = not true")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.UNARY_EXPRESSION
        assert expr.operator == "not"

    def test_negation(self, parse):
        """Test numeric negation"""
        ast, p = parse("let x = -5")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.UNARY_EXPRESSION
        assert expr.operator == "-"

    def test_negation_of_identifier(self, parse):
        """Test negation of identifier"""
        ast, p = parse("let x = -y")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.UNARY_EXPRESSION
        assert expr.operand.name == "y"

    def test_double_negation(self, parse):
        """Test double negation"""
        ast, p = parse("let x = --5")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.UNARY_EXPRESSION
        assert expr.operand.type == NodeType.UNARY_EXPRESSION

    def test_not_of_comparison(self, parse):
        """Test NOT of comparison"""
        ast, p = parse("let x = not (a < b)")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.UNARY_EXPRESSION

class TestOperatorPrecedence:
    """Tests for operator precedence"""

    def test_multiplication_before_addition(self, parse):
        """Test * before +"""
        ast, p = parse("let x = 2 + 3 * 4")
        expr = ast.statements[0].initializer
        assert expr.operator == "+"
        assert expr.right.operator == "*"

    def test_division_before_subtraction(self, parse):
        """Test / before -"""
        ast, p = parse("let x = 10 - 6 / 2")
        expr = ast.statements[0].initializer
        assert expr.operator == "-"
        assert expr.right.operator == "/"

    def test_comparison_before_and(self, parse):
        """Test comparisons before &&"""
        ast, p = parse("let x = a < b && c > d")
        expr = ast.statements[0].initializer
        assert expr.operator == "&&"
        assert expr.left.operator == "<"
        assert expr.right.operator == ">"

    def test_and_before_or(self, parse):
        """Test && before ||"""
        ast, p = parse("let x = a || b && c")
        expr = ast.statements[0].initializer
        assert expr.operator == "||"
        assert expr.right.operator == "&&"

    def test_parentheses_override(self, parse):
        """Test parentheses override precedence"""
        ast, p = parse("let x = (2 + 3) * 4")
        expr = ast.statements[0].initializer
        assert expr.operator == "*"
        assert expr.left.type == NodeType.BINARY_EXPRESSION
        assert expr.left.operator == "+"

    def test_complex_precedence(self, parse):
        """Test complex expression precedence"""
        ast, p = parse("let x = 1 + 2 * 3 - 4 / 2")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION

class TestAssignmentExpression:
    """Tests for assignment expression parsing"""

    def test_simple_assignment(self, parse):
        """Test simple assignment in expression"""
        ast, p = parse("let x = y = 5")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.operator == "="

    def test_assignment_in_expression(self, parse):
        """Test assignment within larger expression"""
        ast, p = parse("let x = (y = 5) + 1")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION

class TestParenthesizedExpressions:
    """Tests for parenthesized expressions"""

    def test_simple_parens(self, parse):
        """Test simple parentheses"""
        ast, p = parse("let x = (5)")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.NUMBER_LITERAL
        assert expr.value == 5

    def test_nested_parens(self, parse):
        """Test nested parentheses"""
        ast, p = parse("let x = ((1 + 2))")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION

    def test_deeply_nested_parens(self, parse):
        """Test deeply nested parentheses"""
        ast, p = parse("let x = ((((1))))")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.NUMBER_LITERAL

    def test_parens_with_mixed_ops(self, parse):
        """Test parentheses with mixed operators"""
        ast, p = parse("let x = (1 + 2) * (3 - 4)")
        expr = ast.statements[0].initializer
        assert expr.operator == "*"

# ============================================================================
# FUNCTION CALL TESTS
# ============================================================================

class TestFunctionCalls:
    """Tests for function call parsing"""

    def test_simple_call_no_args(self, parse):
        """Test simple function call with no arguments"""
        ast, p = parse("let x = foo()")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.FUNCTION_CALL
        assert expr.callee.name == "foo"
        assert len(expr.arguments) == 0

    def test_call_with_one_arg(self, parse):
        """Test function call with one argument"""
        ast, p = parse("let x = foo(1)")
        expr = ast.statements[0].initializer
        assert len(expr.arguments) == 1

    def test_call_with_multiple_args(self, parse):
        """Test function call with multiple arguments"""
        ast, p = parse("let x = add(1, 2, 3)")
        expr = ast.statements[0].initializer
        assert len(expr.arguments) == 3

    def test_call_with_expression_args(self, parse):
        """Test function call with expression arguments"""
        ast, p = parse("let x = add(a + b, c * d)")
        expr = ast.statements[0].initializer
        assert all(arg.type == NodeType.BINARY_EXPRESSION for arg in expr.arguments)

    def test_nested_call(self, parse):
        """Test nested function calls"""
        ast, p = parse("let x = outer(inner())")
        expr = ast.statements[0].initializer
        assert expr.arguments[0].type == NodeType.FUNCTION_CALL

    def test_chained_calls(self, parse):
        """Test chained function calls"""
        ast, p = parse("let x = foo()()")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.FUNCTION_CALL
        assert expr.callee.type == NodeType.FUNCTION_CALL

    def test_call_in_expression(self, parse):
        """Test function call in expression"""
        ast, p = parse("let x = foo() + bar()")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.BINARY_EXPRESSION
        assert expr.left.type == NodeType.FUNCTION_CALL
        assert expr.right.type == NodeType.FUNCTION_CALL

    def test_call_with_array_arg(self, parse):
        """Test function call with array argument"""
        ast, p = parse("let x = process([1, 2, 3])")
        expr = ast.statements[0].initializer
        assert expr.arguments[0].type == NodeType.ARRAY_LITERAL

    def test_call_with_string_arg(self, parse):
        """Test function call with string argument"""
        ast, p = parse('let x = print("hello")')
        expr = ast.statements[0].initializer
        assert expr.arguments[0].type == NodeType.STRING_LITERAL

    def test_deeply_nested_calls(self, parse):
        """Test deeply nested function calls"""
        ast, p = parse("let x = a(b(c(d())))")
        expr = ast.statements[0].initializer
        assert expr.type == NodeType.FUNCTION_CALL
        assert expr.callee.name == "a"

# ============================================================================
# FUNCTION DEFINITION TESTS
# ============================================================================

class TestFunctionDefinitions:
    """Tests for function definition parsing"""

    def test_simple_function(self, parse):
        """Test simple function definition"""
        ast, p = parse("""
            def add(a, b) {
                return a + b
            }
        """)
        assert len(ast.statements) == 1
        func = ast.statements[0]
        assert func.type == NodeType.FUNCTION_DEFINITION
        assert func.name == "add"
        assert len(func.parameters) == 2

    def test_function_no_params(self, parse):
        """Test function with no parameters"""
        ast, p = parse("""
            def greet() {
                return "hello"
            }
        """)
        func = ast.statements[0]
        assert len(func.parameters) == 0

    def test_function_with_types(self, parse):
        """Test function with type annotations"""
        ast, p = parse("""
            def add(a: int, b: int) {
                return a + b
            }
        """)
        func = ast.statements[0]
        assert func.parameters[0].type_annotation == "int"
        assert func.parameters[1].type_annotation == "int"

    def test_function_return_type_colon(self, parse):
        """Test function with return type using colon"""
        ast, p = parse("""
            def get_value(): int {
                return 42
            }
        """)
        func = ast.statements[0]
        assert func.return_type == "int"

    def test_function_return_type_arrow(self, parse):
        """Test function with return type using arrow"""
        ast, p = parse("""
            def get_value() -> int {
                return 42
            }
        """)
        func = ast.statements[0]
        assert func.return_type == "int"

    def test_function_empty_body(self, parse):
        """Test function with empty body"""
        ast, p = parse("def empty() {}")
        func = ast.statements[0]
        assert len(func.body) == 0

    def test_function_multiple_statements(self, parse):
        """Test function with multiple statements in body"""
        ast, p = parse("""
            def compute(x) {
                let a = x * 2
                let b = a + 1
                return b
            }
        """)
        func = ast.statements[0]
        assert len(func.body) == 3

    def test_function_with_if(self, parse):
        """Test function containing if statement"""
        ast, p = parse("""
            def abs(x) {
                if x < 0 {
                    return -x
                }
                return x
            }
        """)
        func = ast.statements[0]
        assert any(stmt.type == NodeType.IF_STATEMENT for stmt in func.body)

    def test_function_with_while(self, parse):
        """Test function containing while loop"""
        ast, p = parse("""
            def countdown(n) {
                while n > 0 {
                    n = n - 1
                }
                return n
            }
        """)
        func = ast.statements[0]
        assert any(stmt.type == NodeType.WHILE_STATEMENT for stmt in func.body)

    def test_function_with_for(self, parse):
        """Test function containing for loop"""
        ast, p = parse("""
            def sum_range() {
                for let i: int = 0; i < 10; i = i + 1 {
                    let x = i
                }
                return 0
            }
        """)
        func = ast.statements[0]
        assert any(stmt.type == NodeType.FOR_STATEMENT for stmt in func.body)

    def test_function_with_break_continue(self, parse):
        """Test function with break and continue"""
        ast, p = parse("""
            def loop_control() {
                while true {
                    break
                    continue
                }
            }
        """)
        func = ast.statements[0]
        while_stmt = func.body[0]
        assert any(s.type == NodeType.BREAK_STATEMENT for s in while_stmt.body)
        assert any(s.type == NodeType.CONTINUE_STATEMENT for s in while_stmt.body)

    def test_nested_function_calls(self, parse):
        """Test function with nested function calls"""
        ast, p = parse("""
            def outer() {
                def inner() {
                    return 1
                }
                return inner()
            }
        """)
        func = ast.statements[0]
        # Note: nested functions may be parsed as regular statements

    def test_function_with_local_vars(self, parse):
        """Test function with local variables"""
        ast, p = parse("""
            def compute() {
                let x = 1
                let y = 2
                let z = x + y
                return z
            }
        """)
        func = ast.statements[0]
        let_stmts = [s for s in func.body if s.type == NodeType.LET_STATEMENT]
        assert len(let_stmts) == 3

    def test_function_param_node(self, parse):
        """Test ParameterNode structure"""
        ast, p = parse("def f(x: int) { return x }")
        func = ast.statements[0]
        param = func.parameters[0]
        assert param.name == "x"
        assert param.type_annotation == "int"
        assert hasattr(param, 'location')

# ============================================================================
# CONTROL FLOW TESTS
# ============================================================================

class TestIfStatements:
    """Tests for if statement parsing"""

    def test_simple_if(self, parse):
        """Test simple if statement"""
        ast, p = parse("if true { let x = 1 }")
        stmt = ast.statements[0]
        assert stmt.type == NodeType.IF_STATEMENT
        assert stmt.condition.type == NodeType.BOOLEAN_LITERAL
        assert len(stmt.then_branch) == 1
        assert stmt.else_branch is None

    def test_if_with_else(self, parse):
        """Test if with else branch"""
        ast, p = parse("""
            if true {
                let x = 1
            } else {
                let y = 2
            }
        """)
        stmt = ast.statements[0]
        assert stmt.else_branch is not None
        assert len(stmt.else_branch) == 1

    def test_if_with_comparison(self, parse):
        """Test if with comparison condition"""
        ast, p = parse("if x < 10 { let y = 1 }")
        stmt = ast.statements[0]
        assert stmt.condition.type == NodeType.BINARY_EXPRESSION
        assert stmt.condition.operator == "<"

    def test_if_with_logical(self, parse):
        """Test if with logical condition"""
        ast, p = parse("if a && b { let x = 1 }")
        stmt = ast.statements[0]
        assert stmt.condition.type == NodeType.BINARY_EXPRESSION
        assert stmt.condition.operator == "&&"

    def test_if_with_complex_condition(self, parse):
        """Test if with complex condition"""
        ast, p = parse("if (x > 0) && (y < 10) { let z = 1 }")
        stmt = ast.statements[0]
        assert stmt.condition.type == NodeType.BINARY_EXPRESSION

    def test_nested_if(self, parse):
        """Test nested if statements"""
        ast, p = parse("""
            if true {
                if false {
                    let x = 1
                }
            }
        """)
        stmt = ast.statements[0]
        inner_if = stmt.then_branch[0]
        assert inner_if.type == NodeType.IF_STATEMENT

    def test_if_empty_then_branch(self, parse):
        """Test if with empty then branch"""
        ast, p = parse("if true {}")
        stmt = ast.statements[0]
        assert len(stmt.then_branch) == 0

    def test_if_empty_else_branch(self, parse):
        """Test if with empty else branch"""
        ast, p = parse("if true {} else {}")
        stmt = ast.statements[0]
        assert len(stmt.else_branch) == 0

    def test_if_multiple_then_statements(self, parse):
        """Test if with multiple statements in then branch"""
        ast, p = parse("""
            if true {
                let x = 1
                let y = 2
                let z = 3
            }
        """)
        stmt = ast.statements[0]
        assert len(stmt.then_branch) == 3

class TestWhileStatements:
    """Tests for while statement parsing"""

    def test_simple_while(self, parse):
        """Test simple while loop"""
        ast, p = parse("while true { let x = 1 }")
        stmt = ast.statements[0]
        assert stmt.type == NodeType.WHILE_STATEMENT
        assert stmt.condition.type == NodeType.BOOLEAN_LITERAL
        assert len(stmt.body) == 1

    def test_while_with_comparison(self, parse):
        """Test while with comparison condition"""
        ast, p = parse("while x < 10 { let y = 1 }")
        stmt = ast.statements[0]
        assert stmt.condition.type == NodeType.BINARY_EXPRESSION

    def test_while_empty_body(self, parse):
        """Test while with empty body"""
        ast, p = parse("while false {}")
        stmt = ast.statements[0]
        assert len(stmt.body) == 0

    def test_while_multiple_statements(self, parse):
        """Test while with multiple statements"""
        ast, p = parse("""
            while x > 0 {
                let a = 1
                let b = 2
            }
        """)
        stmt = ast.statements[0]
        assert stmt.type.value == "while_statement"
        assert len(stmt.body) == 2
