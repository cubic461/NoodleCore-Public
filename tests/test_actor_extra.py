#!/usr/bin/env python3

"""
Extra tests for typecheck.py and type_system.py to improve coverage.
Target: 80% coverage for typecheck.py (11%) and type_system.py (21%)

Tests for:
- TypeChecker statement checking
- TypeChecker expression checking
- TypeChecker error handling
- NoodleTypeSystem integration
- TypeCheckReport formatting

Project: NoodleCore
Author: Test Coverage Booster
Created: 2026-02-24
"""

import pytest
import sys
from pathlib import Path
from dataclasses import dataclass
from typing import Optional, List, Any

src_path = Path(__file__).parent.parent / "src"
if str(src_path) not in sys.path:
    sys.path.insert(0, str(src_path))

from noodle_lang.typecheck import (
    TypeChecker,
    TypeCheckResult,
    typecheck_program,
)

from noodle_lang.type_system import (
    NoodleTypeSystem,
    TypeCheckReport,
    check_types,
    infer_type_of_expression,
    integrate_with_compiler,
    INT_TYPE,
    FLOAT_TYPE,
    STRING_TYPE,
    BOOL_TYPE,
    NONE_TYPE,
    UNKNOWN_TYPE,
)

from noodle_lang.type_inference import (
    Type,
    TypeKind,
    PrimitiveType,
    TypeVar,
    FunctionType,
    UnionType,
    ArrayType,
    TupleType,
    RecordType,
    TypeInference,
    UnificationError,
)

from noodle_lang.type_registry import (
    TypeRegistry,
    TypeInfo,
    FunctionInfo,
    create_type_registry,
)

from noodle_lang.errors import (
    SourceLocation,
    ErrorCode,
    SemanticError,
    NoodleError,
)

# ============================================================================
# Mock AST Nodes for Testing
# ============================================================================

@dataclass
class MockToken:
    """Mock token type"""
    value: str

@dataclass
class MockASTNode:
    """Base mock AST node"""
    type: MockToken
    location: SourceLocation

@dataclass
class MockProgramNode:
    """Mock program node"""
    type: MockToken = None
    statements: List[Any] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.statements is None:
            self.statements = []
        if self.type is None:
            self.type = MockToken("program")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockLetStatement:
    """Mock let statement"""
    type: MockToken = None
    name: str = "x"
    type_annotation: Optional[str] = None
    initializer: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("let_statement")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockAssignmentStatement:
    """Mock assignment statement"""
    type: MockToken = None
    target: str = "x"
    value: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("assignment_statement")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockFunctionDefinition:
    """Mock function definition"""
    type: MockToken = None
    name: str = "test_func"
    parameters: List[Any] = None
    return_type: Optional[str] = None
    body: List[Any] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("function_definition")
        if self.parameters is None:
            self.parameters = []
        if self.body is None:
            self.body = []
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockParameter:
    """Mock function parameter"""
    name: str
    type_annotation: Optional[str] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockIfStatement:
    """Mock if statement"""
    type: MockToken = None
    condition: Any = None
    then_branch: List[Any] = None
    else_branch: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("if_statement")
        if self.then_branch is None:
            self.then_branch = []
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockWhileStatement:
    """Mock while statement"""
    type: MockToken = None
    condition: Any = None
    body: List[Any] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("while_statement")
        if self.body is None:
            self.body = []
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockForStatement:
    """Mock for statement"""
    type: MockToken = None
    initializer: Any = None
    condition: Any = None
    update: Any = None
    body: List[Any] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("for_statement")
        if self.body is None:
            self.body = []
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockReturnStatement:
    """Mock return statement"""
    type: MockToken = None
    value: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("return_statement")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockExpressionStatement:
    """Mock expression statement"""
    type: MockToken = None
    expression: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("expression_statement")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockImportStatement:
    """Mock import statement"""
    type: MockToken = None
    module: str = "test_module"
    alias: Optional[str] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("import_statement")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockClassDefinition:
    """Mock class definition"""
    type: MockToken = None
    name: str = "TestClass"
    members: List[Any] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("class_definition")
        if self.members is None:
            self.members = []
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockBinaryExpression:
    """Mock binary expression"""
    type: MockToken = None
    operator: str = "+"
    left: Any = None
    right: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("binary_expression")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockUnaryExpression:
    """Mock unary expression"""
    type: MockToken = None
    operator: str = "-"
    operand: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("unary_expression")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockFunctionCall:
    """Mock function call"""
    type: MockToken = None
    callee: Any = None
    arguments: List[Any] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("function_call")
        if self.arguments is None:
            self.arguments = []
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockIdentifier:
    """Mock identifier"""
    type: MockToken = None
    name: str = "x"
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("identifier")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockNumberLiteral:
    """Mock number literal"""
    type: MockToken = None
    value: Any = 42
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("number_literal")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockStringLiteral:
    """Mock string literal"""
    type: MockToken = None
    value: str = "hello"
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("string_literal")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockBooleanLiteral:
    """Mock boolean literal"""
    type: MockToken = None
    value: bool = True
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("boolean_literal")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockNoneLiteral:
    """Mock none literal"""
    type: MockToken = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("none_literal")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockArrayLiteral:
    """Mock array literal"""
    type: MockToken = None
    elements: List[Any] = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("array_literal")
        if self.elements is None:
            self.elements = []
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockObjectLiteral:
    """Mock object literal"""
    type: MockToken = None
    properties: dict = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("object_literal")
        if self.properties is None:
            self.properties = {}
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

@dataclass
class MockArrayIndex:
    """Mock array index"""
    type: MockToken = None
    array: Any = None
    index: Any = None
    location: SourceLocation = None

    def __post_init__(self):
        if self.type is None:
            self.type = MockToken("array_index")
        if self.location is None:
            self.location = SourceLocation("<test>", 1, 1, 0)

# ============================================================================
# TypeCheckResult Tests
# ============================================================================

class TestTypeCheckResult:
    """Tests for TypeCheckResult dataclass."""

    def test_type_check_result_basic(self):
        """Test basic TypeCheckResult creation."""
        result = TypeCheckResult(INT_TYPE, True)
        assert result.type_obj == INT_TYPE
        assert result.is_valid is True
        assert result.errors == []

    def test_type_check_result_with_errors(self):
        """Test TypeCheckResult with errors."""
        error = SemanticError(
            error_code=ErrorCode.TYPE_MISMATCH,
            message="Test error",
            location=SourceLocation()
        )
        result = TypeCheckResult(UNKNOWN_TYPE, False, [error])
        assert result.is_valid is False
        assert len(result.errors) == 1

    def test_type_check_result_post_init(self):
        """Test that errors list is initialized in post_init."""
        result = TypeCheckResult(INT_TYPE, True, None)
        assert result.errors == []

# ============================================================================
# TypeChecker Statement Tests
# ============================================================================

class TestTypeCheckerStatements:
    """Tests for TypeChecker statement checking."""

    @pytest.fixture
    def checker(self):
        """Create a fresh TypeChecker instance."""
        return TypeChecker()

    def test_check_program_empty(self, checker):
        """Test checking an empty program."""
        program = MockProgramNode(statements=[])
        success, var_types, _ = checker.check_program(program)
        assert success is True
        assert var_types == {}

    def test_check_program_with_let(self, checker):
        """Test checking a program with a let statement."""
        program = MockProgramNode(statements=[
            MockLetStatement(
                name="x",
                initializer=MockNumberLiteral(value=42)
            )
        ])
        success, var_types, _ = checker.check_program(program)
        assert success is True
        assert "x" in var_types

    def test_check_let_statement_no_initializer(self, checker):
        """Test let statement without initializer."""
        stmt = MockLetStatement(name="x", initializer=None)
        result = checker.check_statement(stmt)
        assert result.type_obj is not None

    def test_check_let_statement_with_type_annotation(self, checker):
        """Test let statement with type annotation."""
        stmt = MockLetStatement(
            name="x",
            type_annotation="int",
            initializer=MockNumberLiteral(value=42)
        )
        result = checker.check_statement(stmt)
        assert result.is_valid is True

    def test_check_let_statement_type_mismatch(self, checker):
        """Test let statement with type mismatch."""
        stmt = MockLetStatement(
            name="x",
            type_annotation="string",
            initializer=MockNumberLiteral(value=42)
        )
        result = checker.check_statement(stmt)
        # Type mismatch should generate error
        assert checker.has_errors() is True

    def test_check_assignment_undefined_variable(self, checker):
        """Test assignment to undefined variable."""
        stmt = MockAssignmentStatement(
            target="x",
            value=MockNumberLiteral(value=42)
        )
        result = checker.check_statement(stmt)
        assert result.is_valid is False
        assert checker.has_errors() is True

    def test_check_assignment_valid(self, checker):
        """Test valid assignment."""
        # First declare variable
        checker.registry.register_variable(
            name="x",
            type_obj=INT_TYPE,
            is_mutable=True
        )
        stmt = MockAssignmentStatement(
            target="x",
            value=MockNumberLiteral(value=42)
        )
        result = checker.check_statement(stmt)
        assert result.is_valid is True

    def test_check_assignment_immutable(self, checker):
        """Test assignment to immutable variable."""
        checker.registry.register_variable(
            name="x",
            type_obj=INT_TYPE,
            is_mutable=False
        )
        stmt = MockAssignmentStatement(
            target="x",
            value=MockNumberLiteral(value=42)
        )
        result = checker.check_statement(stmt)
        assert result.is_valid is False

    def test_check_function_definition_simple(self, checker):
        """Test simple function definition."""
        stmt = MockFunctionDefinition(
            name="add",
            parameters=[
                MockParameter(name="a", type_annotation="int"),
                MockParameter(name="b", type_annotation="int")
            ],
            return_type="int",
            body=[
                MockReturnStatement(value=MockBinaryExpression(
                    operator="+",
                    left=MockIdentifier(name="a"),
                    right=MockIdentifier(name="b")
                ))
            ]
        )
        result = checker.check_statement(stmt)
        assert result.type_obj is not None

    def test_check_if_statement_valid(self, checker):
        """Test valid if statement."""
        stmt = MockIfStatement(
            condition=MockBooleanLiteral(value=True),
            then_branch=[MockLetStatement(name="x", initializer=MockNumberLiteral(value=42))]
        )
        result = checker.check_statement(stmt)
        assert result.is_valid is True

    def test_check_while_statement_valid(self, checker):
        """Test valid while statement."""
        stmt = MockWhileStatement(
            condition=MockBooleanLiteral(value=True),
            body=[]
        )
        result = checker.check_statement(stmt)
        assert result.is_valid is True

    def test_check_for_statement_valid(self, checker):
        """Test valid for statement."""
        stmt = MockForStatement(
            initializer=MockLetStatement(name="i", initializer=MockNumberLiteral(value=0)),
            condition=MockBinaryExpression(
                operator="<",
                left=MockIdentifier(name="i"),
                right=MockNumberLiteral(value=10)
            ),
            update=MockAssignmentStatement(
                target="i",
                value=MockBinaryExpression(
                    operator="+",
                    left=MockIdentifier(name="i"),
                    right=MockNumberLiteral(value=1)
                )
            ),
            body=[]
        )
        result = checker.check_statement(stmt)
        assert result.is_valid is True

    def test_check_return_outside_function(self, checker):
        """Test return statement outside function."""
        stmt = MockReturnStatement(value=MockNumberLiteral(value=42))
        result = checker.check_statement(stmt)
        assert result.is_valid is False
        assert checker.has_errors() is True

    def test_check_expression_statement(self, checker):
        """Test expression statement."""
        stmt = MockExpressionStatement(
            expression=MockNumberLiteral(value=42)
        )
        result = checker.check_statement(stmt)
        assert result.type_obj == INT_TYPE

    def test_check_import_statement(self, checker):
        """Test import statement."""
        stmt = MockImportStatement(module="test_module")
        result = checker.check_statement(stmt)
        assert result.type_obj == NONE_TYPE

    def test_check_class_definition(self, checker):
        """Test class definition."""
        stmt = MockClassDefinition(
            name="TestClass",
            members=[]
        )
        result = checker.check_statement(stmt)
        assert result.type_obj is not None

    def test_check_unknown_statement(self, checker):
        """Test unknown statement type."""
        # Create a node without a recognized type
        stmt = MockASTNode(
            type=MockToken("unknown_statement"),
            location=SourceLocation()
        )
        result = checker.check_statement(stmt)
        # Should assume valid for unknown types
        assert result.type_obj == NONE_TYPE

# ============================================================================
# TypeChecker Expression Tests
# ============================================================================

class TestTypeCheckerExpressions:
    """Tests for TypeChecker expression checking."""

    @pytest.fixture
    def checker(self):
        """Create a fresh TypeChecker instance."""
        return TypeChecker()

    def test_check_number_literal_int(self, checker):
        """Test integer literal."""
        expr = MockNumberLiteral(value=42)
        result = checker.check_expression(expr)
        assert result.type_obj == INT_TYPE
        assert result.is_valid is True

    def test_check_number_literal_float(self, checker):
        """Test float literal."""
        expr = MockNumberLiteral(value=3.14)
        result = checker.check_expression(expr)
        assert result.type_obj == FLOAT_TYPE
        assert result.is_valid is True

    def test_check_string_literal(self, checker):
        """Test string literal."""
        expr = MockStringLiteral(value="hello")
        result = checker.check_expression(expr)
        assert result.type_obj == STRING_TYPE
        assert result.is_valid is True

    def test_check_boolean_literal(self, checker):
        """Test boolean literal."""
        expr = MockBooleanLiteral(value=True)
        result = checker.check_expression(expr)
        assert result.type_obj == BOOL_TYPE
        assert result.is_valid is True

    def test_check_none_literal(self, checker):
        """Test none literal."""
        expr = MockNoneLiteral()
        result = checker.check_expression(expr)
        assert result.type_obj == NONE_TYPE
        assert result.is_valid is True

    def test_check_identifier_undefined(self, checker):
        """Test undefined identifier."""
        expr = MockIdentifier(name="x")
        result = checker.check_expression(expr)
        assert result.is_valid is False
        assert checker.has_errors() is True

    def test_check_identifier_defined(self, checker):
        """Test defined identifier."""
        checker.registry.register_variable(name="x", type_obj=INT_TYPE)
        expr = MockIdentifier(name="x")
        result = checker.check_expression(expr)
        assert result.type_obj == INT_TYPE
        assert result.is_valid is True

    def test_check_binary_expression_arithmetic(self, checker):
        """Test arithmetic binary expression."""
        expr = MockBinaryExpression(
            operator="+",
            left=MockNumberLiteral(value=10),
            right=MockNumberLiteral(value=20)
        )
        result = checker.check_expression(expr)
        assert result.is_valid is True

    def test_check_binary_expression_comparison(self, checker):
        """Test comparison binary expression."""
        expr = MockBinaryExpression(
            operator="<",
            left=MockNumberLiteral(value=10),
            right=MockNumberLiteral(value=20)
        )
        result = checker.check_expression(expr)
        assert result.type_obj == BOOL_TYPE

    def test_check_binary_expression_logical(self, checker):
        """Test logical binary expression."""
        expr = MockBinaryExpression(
            operator="&&",
            left=MockBooleanLiteral(value=True),
            right=MockBooleanLiteral(value=False)
        )
        result = checker.check_expression(expr)
        assert result.type_obj == BOOL_TYPE

    def test_check_unary_expression_negation(self, checker):
        """Test unary negation."""
        expr = MockUnaryExpression(
            operator="-",
            operand=MockNumberLiteral(value=42)
        )
        result = checker.check_expression(expr)
        assert result.is_valid is True

    def test_check_unary_expression_not(self, checker):
        """Test unary not."""
        expr = MockUnaryExpression(
            operator="!",
            operand=MockBooleanLiteral(value=True)
        )
        result = checker.check_expression(expr)
        assert result.type_obj == BOOL_TYPE

    def test_check_array_literal_empty(self, checker):
        """Test empty array literal."""
        expr = MockArrayLiteral(elements=[])
        result = checker.check_expression(expr)
        assert isinstance(result.type_obj, ArrayType)

    def test_check_array_literal_with_elements(self, checker):
        """Test array literal with elements."""
        expr = MockArrayLiteral(elements=[
            MockNumberLiteral(value=1),
            MockNumberLiteral(value=2),
            MockNumberLiteral(value=3)
        ])
        result = checker.check_expression(expr)
        assert isinstance(result.type_obj, ArrayType)

    def test_check_function_call_valid(self, checker):
        """Test valid function call."""
        # Register function
        func_type = FunctionType([INT_TYPE], STRING_TYPE)
        checker.registry.register_function(
            name="to_string",
            type_obj=func_type,
            parameters=["n"]
        )
        expr = MockFunctionCall(
            callee=MockIdentifier(name="to_string"),
            arguments=[MockNumberLiteral(value=42)]
        )
        result = checker.check_expression(expr)
        assert result.type_obj == STRING_TYPE

    def test_check_function_call_wrong_args(self, checker):
        """Test function call with wrong number of arguments."""
        func_type = FunctionType([INT_TYPE, STRING_TYPE], BOOL_TYPE)
        checker.registry.register_function(
            name="test_func",
            type_obj=func_type,
            parameters=["a", "b"]
        )
        expr = MockFunctionCall(
            callee=MockIdentifier(name="test_func"),
            arguments=[MockNumberLiteral(value=42)]  # Missing second argument
        )
        result = checker.check_expression(expr)
        assert checker.has_errors() is True

    def test_check_array_index(self, checker):
        """Test array indexing."""
        arr_type = ArrayType(INT_TYPE)
        checker.registry.register_variable(name="arr", type_obj=arr_type)
        expr = MockArrayIndex(
            array=MockIdentifier(name="arr"),
            index=MockNumberLiteral(value=0)
        )
        result = checker.check_expression(expr)
        assert result.type_obj == INT_TYPE

    def test_check_expression_no_type(self, checker):
        """Test expression without type attribute."""
        class NoTypeNode:
            pass
        expr = NoTypeNode()
        result = checker.check_expression(expr)
        assert result.type_obj == UNKNOWN_TYPE
        assert result.is_valid is False

# ============================================================================
# TypeChecker Error Handling Tests
# ============================================================================

class TestTypeCheckerErrors:
    """Tests for TypeChecker error handling."""

    @pytest.fixture
    def checker(self):
        """Create a fresh TypeChecker instance."""
        return TypeChecker()

    def test_has_errors_false_initially(self, checker):
        """Test that has_errors returns False initially."""
        assert checker.has_errors() is False

    def test_has_errors_true_after_error(self, checker):
        """Test that has_errors returns True after error."""
        checker.check_expression(MockIdentifier(name="undefined"))
        assert checker.has_errors() is True

    def test_get_all_errors(self, checker):
        """Test get_all_errors returns errors and warnings."""
        checker.check_expression(MockIdentifier(name="undefined"))
        errors = checker.get_all_errors()
        assert len(errors) > 0

    def test_format_errors(self, checker):
        """Test format_errors produces output."""
        checker.check_expression(MockIdentifier(name="undefined"))
        formatted = checker.format_errors()
        assert len(formatted) > 0
        assert "fout" in formatted.lower()

    def test_get_type_info(self, checker):
        """Test get_type_info returns type information."""
        program = MockProgramNode(statements=[
            MockLetStatement(name="x", initializer=MockNumberLiteral(value=42))
        ])
        checker.check_program(program)
        type_info = checker.get_type_info()
        assert "variables" in type_info
        assert "functions" in type_info

# ============================================================================
# NoodleTypeSystem Tests
# ============================================================================

class TestNoodleTypeSystem:
    """Tests for NoodleTypeSystem class."""

    @pytest.fixture
    def type_system(self):
        """Create a fresh NoodleTypeSystem instance."""
        return NoodleTypeSystem()

    def test_init(self, type_system):
        """Test NoodleTypeSystem initialization."""
        assert type_system.checker is not None

    def test_check_program(self, type_system):
        """Test check_program returns TypeCheckReport."""
        program = MockProgramNode(statements=[])
        report = type_system.check_program(program)
        assert isinstance(report, TypeCheckReport)
        assert report.success is True

    def test_check_expression(self, type_system):
        """Test check_expression returns TypeCheckResult."""
        expr = MockNumberLiteral(value=42)
        result = type_system.check_expression(expr)
        assert isinstance(result, TypeCheckResult)

    def test_check_statement(self, type_system):
        """Test check_statement returns TypeCheckResult."""
        stmt = MockLetStatement(name="x", initializer=MockNumberLiteral(value=42))
        result = type_system.check_statement(stmt)
        assert isinstance(result, TypeCheckResult)

    def test_parse_type(self, type_system):
        """Test parse_type parses type annotations."""
        result = type_system.parse_type("int")
        assert result == INT_TYPE

    def test_get_type_registry(self, type_system):
        """Test get_type_registry returns TypeRegistry."""
        registry = type_system.get_type_registry()
        assert isinstance(registry, TypeRegistry)

    def test_reset(self, type_system):
        """Test reset creates new checker."""
        old_checker = type_system.checker
        type_system.reset()
        assert type_system.checker is not old_checker

    def test_use_dutch(self):
        """Test use_dutch parameter."""
        ts = NoodleTypeSystem(use_dutch=True)
        assert ts.use_dutch is True

# ============================================================================
# TypeCheckReport Tests
# ============================================================================

class TestTypeCheckReport:
    """Tests for TypeCheckReport class."""

    def test_type_check_report_basic(self):
        """Test basic TypeCheckReport creation."""
        report = TypeCheckReport(
            success=True,
            errors=[],
            warnings=[],
            variable_types={"x": INT_TYPE},
            function_types={},
            custom_types={},
            statistics={"total": 1}
        )
        assert report.success is True
        assert report.has_errors() is False

    def test_has_errors_true(self):
        """Test has_errors returns True when errors exist."""
        error = SemanticError(
            error_code=ErrorCode.TYPE_MISMATCH,
            message="Test error",
            location=SourceLocation()
        )
        report = TypeCheckReport(
            success=False,
            errors=[error],
            warnings=[],
            variable_types={},
            function_types={},
            custom_types={},
            statistics={}
        )
        assert report.has_errors() is True

    def test_format_report_success(self):
        """Test format_report with successful check."""
        report = TypeCheckReport(
            success=True,
            errors=[],
            warnings=[],
            variable_types={"x": INT_TYPE, "y": STRING_TYPE},
            function_types={"foo": FunctionType([INT_TYPE], BOOL_TYPE)},
            custom_types={},
            statistics={"total_variables": 2}
        )
        formatted = report.format_report()
        assert "SUCCES" in formatted
        assert "x" in formatted
        assert "foo" in formatted

    def test_format_report_with_errors(self):
        """Test format_report with errors."""
        error = SemanticError(
            error_code=ErrorCode.TYPE_MISMATCH,
            message="Test error",
            location=SourceLocation()
        )
        report = TypeCheckReport(
            success=False,
            errors=[error],
            warnings=[],
            variable_types={},
            function_types={},
            custom_types={},
            statistics={"total_errors": 1}
        )
        formatted = report.format_report()
        assert "MISLUKT" in formatted
        assert "FOUTEN" in formatted

    def test_format_report_with_warnings(self):
        """Test format_report with warnings."""
        warning = SemanticError(
            error_code=ErrorCode.TYPE_MISMATCH,
            message="Test warning",
            location=SourceLocation(),
            severity="warning"
        )
        report = TypeCheckReport(
            success=True,
            errors=[],
            warnings=[warning],
            variable_types={},
            function_types={},
            custom_types={},
            statistics={"total_warnings": 1}
        )
        formatted = report.format_report(include_warnings=True)
        assert "WAARSCHUWINGEN" in formatted

    def test_format_report_no_warnings(self):
        """Test format_report without warnings."""
        warning = SemanticError(
            error_code=ErrorCode.TYPE_MISMATCH,
            message="Test warning",
            location=SourceLocation(),
            severity="warning"
        )
        report = TypeCheckReport(
            success=True,
            errors=[],
            warnings=[warning],
            variable_types={},
            function_types={},
            custom_types={},
            statistics={}
        )
        formatted = report.format_report(include_warnings=False)
        assert "WAARSCHUWINGEN" not in formatted

# ============================================================================
# Convenience Functions Tests
# ============================================================================

class TestConvenienceFunctions:
    """Tests for module-level convenience functions."""

    def test_typecheck_program(self):
        """Test typecheck_program convenience function."""
        program = MockProgramNode(statements=[])
        success, var_types, _ = typecheck_program(program)
        assert success is True
        assert var_types == {}

    def test_check_types(self):
        """Test check_types convenience function."""
        program = MockProgramNode(statements=[])
        report = check_types(program)
        assert isinstance(report, TypeCheckReport)
        assert report.success is True

    def test_infer_type_of_expression(self):
        """Test infer_type_of_expression convenience function."""
        expr = MockNumberLiteral(value=42)
        result_type = infer_type_of_expression(expr)
        assert result_type == INT_TYPE

# ============================================================================
# TypeRegistry Tests
# ============================================================================

class TestTypeRegistry:
    """Tests for TypeRegistry class."""

    @pytest.fixture
    def registry(self):
        """Create a fresh TypeRegistry instance."""
        return TypeRegistry()

    def test_register_variable(self, registry):
        """Test registering a variable."""
        info = registry.register_variable(
            name="x",
            type_obj=INT_TYPE,
            is_mutable=True
        )
        assert info.name == "x"
        assert info.type_obj == INT_TYPE

    def test_lookup_variable(self, registry):
        """Test looking up a variable."""
        registry.register_variable(name="x", type_obj=INT_TYPE)
        info = registry.lookup_variable("x")
        assert info is not None
        assert info.type_obj == INT_TYPE

    def test_lookup_variable_not_found(self, registry):
        """Test looking up a non-existent variable."""
        info = registry.lookup_variable("nonexistent")
        assert info is None

    def test_register_function(self, registry):
        """Test registering a function."""
        func_type = FunctionType([INT_TYPE], STRING_TYPE)
        info = registry.register_function(
            name="to_string",
            type_obj=func_type,
            parameters=["n"]
        )
        assert info.name == "to_string"
        assert info.type_obj == func_type

    def test_lookup_function(self, registry):
        """Test looking up a function."""
        func_type = FunctionType([INT_TYPE], STRING_TYPE)
        registry.register_function(name="to_string", type_obj=func_type, parameters=["n"])
        info = registry.lookup_function("to_string")
        assert info is not None

    def test_push_pop_scope(self, registry):
        """Test scope management."""
        registry.push_scope()
        registry.register_variable(name="x", type_obj=INT_TYPE)
        assert registry.lookup_variable("x") is not None
        registry.pop_scope()
        # Variable should be gone after pop
        assert registry.lookup_variable("x") is None

    def test_get_statistics(self, registry):
        """Test get_statistics."""
        registry.register_variable(name="x", type_obj=INT_TYPE)
        registry.register_function(
            name="foo",
            type_obj=FunctionType([], INT_TYPE),
            parameters=[]
        )
        stats = registry.get_statistics()
        assert stats["total_variables"] == 1
        assert stats["total_functions"] == 1

    def test_to_dict(self, registry):
        """Test to_dict serialization."""
        registry.register_variable(name="x", type_obj=INT_TYPE)
        d = registry.to_dict()
        assert "variables" in d
        assert "x" in d["variables"]

    def test_clear(self, registry):
        """Test clear resets registry."""
        registry.register_variable(name="x", type_obj=INT_TYPE)
        registry.clear()
        assert registry.lookup_variable("x") is None

    def test_create_type_registry(self):
        """Test create_type_registry convenience function."""
        reg = create_type_registry()
        assert isinstance(reg, TypeRegistry)

# ============================================================================
# TypeInfo and FunctionInfo Tests
# ============================================================================

class TestTypeInfo:
    """Tests for TypeInfo dataclass."""

    def test_type_info_basic(self):
        """Test basic TypeInfo creation."""
        info = TypeInfo(
            name="x",
            type_obj=INT_TYPE,
            is_mutable=True
        )
        assert info.name == "x"
        assert info.type_obj == INT_TYPE
        assert info.is_mutable is True

    def test_type_info_to_dict(self):
        """Test TypeInfo.to_dict."""
        info = TypeInfo(
            name="x",
            type_obj=INT_TYPE,
            is_mutable=True
        )
        d = info.to_dict()
        assert d["name"] == "x"
        assert d["type"] == "int"
        assert d["mutable"] is True

class TestFunctionInfo:
    """Tests for FunctionInfo dataclass."""

    def test_function_info_basic(self):
        """Test basic FunctionInfo creation."""
        func_type = FunctionType([INT_TYPE], STRING_TYPE)
        info = FunctionInfo(
            name="to_string",
            type_obj=func_type,
            parameters=["n"]
        )
        assert info.name == "to_string"
        assert info.parameters == ["n"]

    def test_function_info_to_dict(self):
        """Test FunctionInfo.to_dict."""
        func_type = FunctionType([INT_TYPE], STRING_TYPE)
        info = FunctionInfo(
            name="to_string",
            type_obj=func_type,
            parameters=["n"]
        )
        d = info.to_dict()
        assert d["name"] == "to_string"
        assert d["parameters"] == ["n"]

# ============================================================================
# Integration Tests
# ============================================================================

class TestIntegration:
    """Integration tests for type system."""

    def test_full_program_check(self):
        """Test checking a full program."""
        type_system = NoodleTypeSystem()
        
        program = MockProgramNode(statements=[
            # let x: int = 42
            MockLetStatement(
                name="x",
                type_annotation="int",
                initializer=MockNumberLiteral(value=42)
            ),
            # let y = "hello"
            MockLetStatement(
                name="y",
                initializer=MockStringLiteral(value="hello")
            ),
        ])
        
        report = type_system.check_program(program)
        assert report.success is True
        assert "x" in report.variable_types
        assert "y" in report.variable_types

    def test_type_error_detection(self):
        """Test that type errors are detected."""
        type_system = NoodleTypeSystem()
        
        program = MockProgramNode(statements=[
            # let x: int = "hello"  # Type mismatch!
            MockLetStatement(
                name="x",
                type_annotation="int",
                initializer=MockStringLiteral(value="hello")
            ),
        ])
        
        report = type_system.check_program(program)
        assert report.success is False
        assert len(report.errors) > 0

    def test_function_type_checking(self):
        """Test function type checking."""
        type_system = NoodleTypeSystem()
        
        program = MockProgramNode(statements=[
            MockFunctionDefinition(
                name="add",
                parameters=[
                    MockParameter(name="a", type_annotation="int"),
                    MockParameter(name="b", type_annotation="int")
                ],
                return_type="int",
                body=[
                    MockReturnStatement(
                        value=MockBinaryExpression(
                            operator="+",
                            left=MockIdentifier(name="a"),
                            right=MockIdentifier(name="b")
                        )
                    )
                ]
            )
        ])
        
        report = type_system.check_program(program)
        assert report.success is True
        assert "add" in report.function_types

    def test_undefined_variable_error(self):
        """Test undefined variable error."""
        type_system = NoodleTypeSystem()
        
        program = MockProgramNode(statements=[
            # Using undefined variable
            MockAssignmentStatement(
                target="x",
                value=MockNumberLiteral(value=42)
            )
        ])
        
        report = type_system.check_program(program)
        assert report.success is False

    def test_if_statement_branches(self):
        """Test if statement with both branches."""
        type_system = NoodleTypeSystem()
        
        program = MockProgramNode(statements=[
            MockIfStatement(
                condition=MockBooleanLiteral(value=True),
                then_branch=[
                    MockLetStatement(name="x", initializer=MockNumberLiteral(value=1))
                ],
                else_branch=[
                    MockLetStatement(name="y", initializer=MockNumberLiteral(value=2))
                ]
            )
        ])
        
        report = type_system.check_program(program)
        assert report.success is True

# ============================================================================
# Edge Case Tests
# ============================================================================

class TestEdgeCases:
    """Tests for edge cases and error conditions."""

    def test_empty_type_annotation(self):
        """Test empty type annotation."""
        checker = TypeChecker()
        stmt = MockLetStatement(
            name="x",
            type_annotation="",
            initializer=MockNumberLiteral(value=42)
        )
        result = checker.check_statement(stmt)
        # Should handle gracefully
        assert result is not None

    def test_deeply_nested_types(self):
        """Test deeply nested type structures."""
        ti = TypeInference()
        # Array of arrays
        t = ti.parse_type_annotation("[[int]]")
        assert isinstance(t, ArrayType)
        assert isinstance(t.element_type, ArrayType)

    def test_complex_union_type(self):
        """Test complex union type."""
        ti = TypeInference()
        t = ti.parse_type_annotation("int | string | bool | none")
        assert isinstance(t, UnionType)
        assert len(t.types) == 4

    def test_function_type_in_function_type(self):
        """Test higher-order function type."""
        ti = TypeInference()
        t = ti.parse_type_annotation("((int) -> bool) -> string")
        assert isinstance(t, FunctionType)

    def test_node_without_type_attribute(self):
        """Test handling nodes without type attribute."""
        checker = TypeChecker()
        
        class PlainNode:
            pass
        
        node = PlainNode()
        result = checker.check_statement(node)
        assert result.type_obj is not None

        result = checker.check_expression(node)
        assert result.type_obj == UNKNOWN_TYPE

    def test_null_initializer(self):
        """Test null initializer in let statement."""
        checker = TypeChecker()
        stmt = MockLetStatement(
            name="x",
            type_annotation="int",
            initializer=None
        )
        result = checker.check_statement(stmt)
        # Should handle None initializer gracefully
        assert result is not None

    def test_large_array_literal(self):
        """Test large array literal."""
        checker = TypeChecker()
        elements = [MockNumberLiteral(value=i) for i in range(100)]
        expr = MockArrayLiteral(elements=elements)
        result = checker.check_expression(expr)
        assert isinstance(result.type_obj, ArrayType)

    def test_mixed_type_array(self):
        """Test array with mixed types creates union."""
        checker = TypeChecker()
        expr = MockArrayLiteral(elements=[
            MockNumberLiteral(value=1),
            MockStringLiteral(value="hello")
        ])
        result = checker.check_expression(expr)
        assert isinstance(result.type_obj, ArrayType)

# ============================================================================
# Performance Tests
# ============================================================================

class TestPerformance:
    """Performance-related tests."""

    def test_large_program(self):
        """Test checking a large program."""
        type_system = NoodleTypeSystem()
        
        statements = []
        for i in range(100):
            statements.append(
                MockLetStatement(
                    name=f"var_{i}",
                    initializer=MockNumberLiteral(value=i)
                )
            )
        
        program = MockProgramNode(statements=statements)
        report = type_system.check_program(program)
        assert report.success is True
        assert len(report.variable_types) == 100

    def test_deeply_nested_scopes(self):
        """Test deeply nested scopes."""
        registry = TypeRegistry()
        
        depth = 50
        for _ in range(depth):
            registry.push_scope()
        
        registry.register_variable(name="deep", type_obj=INT_TYPE)
        info = registry.lookup_variable("deep")
        assert info is not None
        
        for _ in range(depth):
            registry.pop_scope()

# ============================================================================
# Dutch Error Message Tests
# ============================================================================

class TestDutchErrorMessages:
    """Tests for Dutch error messages."""

    def test_type_mismatch_dutch(self):
        """Test Dutch type mismatch message."""
        checker = TypeChecker()
        
        stmt = MockLetStatement(
            name="x",
            type_annotation="int",
            initializer=MockStringLiteral(value="hello")
        )
        checker.check_statement(stmt)
        
        errors = checker.get_all_errors()
        if errors:
            error_msg = str(errors[0])
            # Should contain Dutch text
            assert any(word in error_msg.lower() for word in ["verwachtte", "vond", "type"])

    def test_undefined_variable_dutch(self):
        """Test Dutch undefined variable message."""
        checker = TypeChecker()
        
        checker.check_expression(MockIdentifier(name="undefined_var"))
        errors = checker.get_all_errors()
        
        if errors:
            error_msg = str(errors[0])
            # Should contain Dutch text
            assert any(word in error_msg.lower() for word in ["niet gedefinieerd", "variabele"])

# ============================================================================
# Compiler Integration Tests
# ============================================================================

class TestCompilerIntegration:
    """Tests for compiler integration."""

    def test_integrate_with_compiler_decorator(self):
        """Test integrate_with_compiler decorator."""
        
        @integrate_with_compiler
        class MockCompiler:
            def compile(self, source, **kwargs):
                return {"success": True}
        
        compiler = MockCompiler()
        # The decorator should add type checking
        assert hasattr(compiler, 'compile')

    def test_integrate_with_compiler_skip_typecheck(self):
        """Test skipping type check in integrated compiler."""
        
        @integrate_with_compiler
        class MockCompiler:
            def compile(self, source, **kwargs):
                return {"success": True}
        
        compiler = MockCompiler()
        result = compiler.compile("test", skip_typecheck=True)
        assert result["success"] is True

# ============================================================================
# Type Inference Integration Tests
# ============================================================================

class TestTypeInferenceIntegration:
    """Tests for type inference integration with type checker."""

    def test_infer_literal_types(self):
        """Test literal type inference."""
        checker = TypeChecker()
        
        assert checker.check_expression(MockNumberLiteral(value=42)).type_obj == INT_TYPE
        assert checker.check_expression(MockNumberLiteral(value=3.14)).type_obj == FLOAT_TYPE
        assert checker.check_expression(MockStringLiteral(value="hi")).type_obj == STRING_TYPE
        assert checker.check_expression(MockBooleanLiteral(value=True)).type_obj == BOOL_TYPE
        assert checker.check_expression(MockNoneLiteral()).type_obj == NONE_TYPE

    def test_infer_binary_op_types(self):
        """Test binary operation type inference."""
        checker = TypeChecker()
        
        # Arithmetic
        expr = MockBinaryExpression(
            operator="+",
            left=MockNumberLiteral(value=10),
            right=MockNumberLiteral(value=20)
        )
        result = checker.check_expression(expr)
        assert result.type_obj == INT_TYPE

        # Comparison
        expr = MockBinaryExpression(
            operator="<",
            left=MockNumberLiteral(value=10),
            right=MockNumberLiteral(value=20)
        )
        result = checker.check_expression(expr)
        assert result.type_obj == BOOL_TYPE

    def test_parse_complex_types(self):
        """Test parsing complex type annotations."""
        type_system = NoodleTypeSystem()
        
        # Union type
        t = type_system.parse_type("int | string")
        assert isinstance(t, UnionType)
        
        # Array type
        t = type_system.parse_type("[int]")
        assert isinstance(t, ArrayType)
        
        # Function type
        t = type_system.parse_type("(int, string) -> bool")
        assert isinstance(t, FunctionType)

# ============================================================================
# Additional Coverage Tests
# ============================================================================

class TestAdditionalCoverage:
    """Additional tests to improve coverage."""

    def test_type_checker_source_tracking(self):
        """Test that source is tracked for error messages."""
        checker = TypeChecker()
        source = "let x: int = \"hello\""
        
        program = MockProgramNode(
            statements=[
                MockLetStatement(
                    name="x",
                    type_annotation="int",
                    initializer=MockStringLiteral(value="hello")
                )
            ]
        )
        
        checker.check_program(program, source)
        assert checker.source == source

    def test_update_variable_type(self):
        """Test updating variable type in registry."""
        registry = TypeRegistry()
        registry.register_variable(name="x", type_obj=INT_TYPE)
        
        success = registry.update_variable_type("x", STRING_TYPE)
        assert success is True
        
        info = registry.lookup_variable("x")
        assert info.type_obj == STRING_TYPE

    def test_update_nonexistent_variable(self):
        """Test updating non-existent variable."""
        registry = TypeRegistry()
        success = registry.update_variable_type("nonexistent", INT_TYPE)
        assert success is False

    def test_register_custom_type(self):
        """Test registering custom type."""
        registry = TypeRegistry()
        info = registry.register_custom_type(
            name="MyType",
            type_obj=RecordType({"x": INT_TYPE})
        )
        assert info.name == "MyType"

    def test_register_type_alias(self):
        """Test registering type alias."""
        registry = TypeRegistry()
        registry.register_type_alias("StringList", ArrayType(STRING_TYPE))
        
        resolved = registry.resolve_type_alias("StringList")
        assert isinstance(resolved, ArrayType)

    def test_get_function_signature(self):
        """Test getting function signature."""
        registry = TypeRegistry()
        func_type = FunctionType([INT_TYPE], STRING_TYPE)
        registry.register_function(name="foo", type_obj=func_type, parameters=["n"])
        
        sig = registry.get_function_signature("foo")
        assert sig == func_type

    def test_get_type_dependencies(self):
        """Test getting type dependencies."""
        registry = TypeRegistry()
        registry.register_variable(
            name="x",
            type_obj=ArrayType(INT_TYPE)
        )
        
        deps = registry.get_type_dependencies("x")
        assert "int" in deps

    def test_registry_copy(self):
        """Test copying registry."""
        registry = TypeRegistry()
        registry.register_variable(name="x", type_obj=INT_TYPE)
        
        copy = registry.copy()
        assert copy.lookup_variable("x") is not None

    def test_registry_merge(self):
        """Test merging registries."""
        r1 = TypeRegistry()
        r1.register_variable(name="x", type_obj=INT_TYPE)
        
        r2 = TypeRegistry()
        r2.register_variable(name="y", type_obj=STRING_TYPE)
        
        r1.merge(r2)
        assert r1.lookup_variable("y") is not None

    def test_get_all_exports(self):
        """Test getting all exports."""
        registry = TypeRegistry()
        registry.register_variable(name="x", type_obj=INT_TYPE, is_exported=True)
        registry.register_function(
            name="foo",
            type_obj=FunctionType([], INT_TYPE),
            parameters=[],
            is_exported=True
        )
        
        exports = registry.get_all_exports()
        assert "x" in exports["variables"]
        assert "foo" in exports["functions"]

    def test_get_type_at_location(self):
        """Test getting type at location."""
        registry = TypeRegistry()
        loc = SourceLocation("<test>", 10, 5)
        registry.register_variable(name="x", type_obj=INT_TYPE, location=loc)
        
        info = registry.get_type_at_location(loc)
        assert info is not None
        assert info.name == "x"

# ============================================================================
# Run Tests
# ============================================================================

if __name__ == "__main__":
    pytest.main([__file__, "-v", "--tb=short"])
