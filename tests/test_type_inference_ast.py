#!/usr/bin/env python3
"""
Tests for AST type inference in type_inference.py.
Target: 80% coverage for type_inference.py

Tests for:
- ASTTypeInference class
- infer_node for various node types
- Type environment
- Type schemes
- Type narrowing from conditions
"""

import pytest
import sys
from pathlib import Path
from typing import Any
from dataclasses import dataclass, field

src_path = Path(__file__).parent.parent / "src"
if str(src_path) not in sys.path:
    sys.path.insert(0, str(src_path))

from noodle_lang.type_inference import (
    Type,
    TypeKind,
    PrimitiveType,
    TypeVar,
    FunctionType,
    GenericType,
    UnionType,
    TupleType,
    RecordType,
    ArrayType,
    UnknownType,
    TypeInference,
    TypeEnv,
    TypeScheme,
    ASTTypeInference,
    INT_TYPE,
    FLOAT_TYPE,
    STRING_TYPE,
    BOOL_TYPE,
    NONE_TYPE,
    UNKNOWN_TYPE,
)


@dataclass
class MockNode:
    """Mock AST node for testing."""
    type: Any = None
    name: str = None
    value: Any = None
    operator: str = None
    left: Any = None
    right: Any = None
    operand: Any = None
    callee: Any = None
    arguments: list = None
    elements: list = None
    properties: list = None
    initializer: Any = None
    type_annotation: str = None
    parameters: list = None
    body: list = None
    return_type: str = None
    condition: Any = None
    then_branch: list = None
    else_branch: Any = None


@dataclass
class MockType:
    """Mock type enum."""
    value: str


class TestTypeEnv:
    """Tests for TypeEnv."""
    
    def test_create_env(self):
        env = TypeEnv()
        assert env.bindings == {}
        assert env.parent is None
    
    def test_bind_and_lookup(self):
        env = TypeEnv()
        env.bind("x", INT_TYPE)
        result = env.lookup("x")
        assert result == INT_TYPE
    
    def test_lookup_nonexistent(self):
        env = TypeEnv()
        result = env.lookup("nonexistent")
        assert result is None
    
    def test_extend_creates_child(self):
        parent = TypeEnv()
        parent.bind("x", INT_TYPE)
        child = parent.extend()
        # Child should see parent bindings
        assert child.lookup("x") == INT_TYPE
        # Parent should not see child bindings
        child.bind("y", STRING_TYPE)
        assert parent.lookup("y") is None
    
    def test_shadow_binding(self):
        parent = TypeEnv()
        parent.bind("x", INT_TYPE)
        child = parent.extend()
        child.bind("x", STRING_TYPE)
        # Child sees its own binding
        assert child.lookup("x") == STRING_TYPE
        # Parent still sees original
        assert parent.lookup("x") == INT_TYPE


class TestTypeScheme:
    """Tests for TypeScheme."""
    
    def test_create_scheme(self):
        scheme = TypeScheme(["a"], TypeVar("a"))
        assert scheme.quantified == ["a"]
        assert scheme.type == TypeVar("a")
    
    def test_instantiate(self):
        scheme = TypeScheme(["a"], TypeVar("a"))
        inf = TypeInference()
        result = scheme.instantiate(inf.fresh_var_gen)
        assert isinstance(result, TypeVar)
        assert result.name != "a"  # Should be fresh
    
    def test_generalize(self):
        env = TypeEnv()
        t = TypeVar("a")
        scheme = TypeScheme([], t)
        result = scheme.generalize(env, t)
        assert isinstance(result, TypeScheme)
    
    def test_bind_scheme(self):
        env = TypeEnv()
        scheme = TypeScheme(["T"], GenericType("List", [TypeVar("T")]))
        env.bind_scheme("mylist", scheme)
        result = env.lookup_scheme("mylist")
        assert result == scheme


class TestASTTypeInferenceLiterals:
    """Tests for AST type inference on literals."""
    
    def test_infer_node_without_type(self):
        ast_inf = ASTTypeInference()
        node = MockNode()  # No type attribute
        delattr(node, 'type')
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE
    
    def test_infer_number_literal_int(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("number_literal"), value=42)
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
    
    def test_infer_number_literal_float(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("number_literal"), value=3.14)
        result = ast_inf.infer_node(node)
        assert result == FLOAT_TYPE
    
    def test_infer_string_literal(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("string_literal"), value="hello")
        result = ast_inf.infer_node(node)
        assert result == STRING_TYPE
    
    def test_infer_boolean_literal(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("boolean_literal"), value=True)
        result = ast_inf.infer_node(node)
        assert result == BOOL_TYPE
    
    def test_infer_none_literal(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("none_literal"))
        result = ast_inf.infer_node(node)
        assert result == NONE_TYPE


class TestASTTypeInferenceIdentifiers:
    """Tests for AST type inference on identifiers."""
    
    def test_infer_identifier_with_binding(self):
        ast_inf = ASTTypeInference()
        ast_inf.env.bind("x", INT_TYPE)
        node = MockNode(type=MockType("identifier"), name="x")
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
    
    def test_infer_identifier_without_binding(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("identifier"), name="unknown")
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE
    
    def test_infer_identifier_without_name(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("identifier"))
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE
    
    def test_infer_identifier_with_narrowing(self):
        ast_inf = ASTTypeInference()
        union_type = UnionType([INT_TYPE, STRING_TYPE])
        ast_inf.env.bind("x", union_type)
        ast_inf.inference.narrowing_context["x"] = INT_TYPE
        node = MockNode(type=MockType("identifier"), name="x")
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
    
    def test_infer_identifier_with_scheme(self):
        ast_inf = ASTTypeInference()
        scheme = TypeScheme(["T"], TypeVar("T"))
        ast_inf.env.bind_scheme("id", scheme)
        node = MockNode(type=MockType("identifier"), name="id")
        result = ast_inf.infer_node(node)
        # Should instantiate the scheme
        assert isinstance(result, TypeVar)


class TestASTTypeInferenceBinaryOps:
    """Tests for AST type inference on binary operations."""
    
    def test_infer_binary_arithmetic(self):
        ast_inf = ASTTypeInference()
        left = MockNode(type=MockType("number_literal"), value=1)
        right = MockNode(type=MockType("number_literal"), value=2)
        node = MockNode(type=MockType("binary_expression"), operator="+", left=left, right=right)
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
    
    def test_infer_binary_comparison(self):
        ast_inf = ASTTypeInference()
        left = MockNode(type=MockType("number_literal"), value=1)
        right = MockNode(type=MockType("number_literal"), value=2)
        node = MockNode(type=MockType("binary_expression"), operator="<", left=left, right=right)
        result = ast_inf.infer_node(node)
        assert result == BOOL_TYPE
    
    def test_infer_binary_equality(self):
        ast_inf = ASTTypeInference()
        left = MockNode(type=MockType("number_literal"), value=1)
        right = MockNode(type=MockType("number_literal"), value=2)
        node = MockNode(type=MockType("binary_expression"), operator="==", left=left, right=right)
        result = ast_inf.infer_node(node)
        assert result == BOOL_TYPE
    
    def test_infer_binary_logical(self):
        ast_inf = ASTTypeInference()
        left = MockNode(type=MockType("boolean_literal"), value=True)
        right = MockNode(type=MockType("boolean_literal"), value=False)
        node = MockNode(type=MockType("binary_expression"), operator="&&", left=left, right=right)
        result = ast_inf.infer_node(node)
        assert result == BOOL_TYPE
    
    def test_infer_binary_without_operator(self):
        ast_inf = ASTTypeInference()
        left = MockNode(type=MockType("number_literal"), value=1)
        right = MockNode(type=MockType("number_literal"), value=2)
        node = MockNode(type=MockType("binary_expression"), left=left, right=right)
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE
    
    def test_infer_binary_missing_operand(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("binary_expression"), operator="+")
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE


class TestASTTypeInferenceUnaryOps:
    """Tests for AST type inference on unary operations."""
    
    def test_infer_unary_negation(self):
        ast_inf = ASTTypeInference()
        operand = MockNode(type=MockType("number_literal"), value=5)
        node = MockNode(type=MockType("unary_expression"), operator="-", operand=operand)
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
    
    def test_infer_unary_not(self):
        ast_inf = ASTTypeInference()
        operand = MockNode(type=MockType("boolean_literal"), value=True)
        node = MockNode(type=MockType("unary_expression"), operator="!", operand=operand)
        result = ast_inf.infer_node(node)
        assert result == BOOL_TYPE
    
    def test_infer_unary_without_operator(self):
        ast_inf = ASTTypeInference()
        operand = MockNode(type=MockType("number_literal"), value=5)
        node = MockNode(type=MockType("unary_expression"), operand=operand)
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE
    
    def test_infer_unary_unknown_operator(self):
        ast_inf = ASTTypeInference()
        operand = MockNode(type=MockType("number_literal"), value=5)
        node = MockNode(type=MockType("unary_expression"), operator="~", operand=operand)
        result = ast_inf.infer_node(node)
        # Unknown operator returns fresh type var
        assert isinstance(result, TypeVar)


class TestASTTypeInferenceCalls:
    """Tests for AST type inference on function calls."""
    
    def test_infer_call_no_callee(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("function_call"))
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE
    
    def test_infer_call_with_function_type(self):
        ast_inf = ASTTypeInference()
        func_type = FunctionType([INT_TYPE], STRING_TYPE)
        ast_inf.env.bind("myfunc", func_type)
        callee = MockNode(type=MockType("identifier"), name="myfunc")
        arg = MockNode(type=MockType("number_literal"), value=42)
        node = MockNode(type=MockType("function_call"), callee=callee, arguments=[arg])
        result = ast_inf.infer_node(node)
        assert result == STRING_TYPE
    
    def test_infer_call_non_function(self):
        ast_inf = ASTTypeInference()
        ast_inf.env.bind("x", INT_TYPE)
        callee = MockNode(type=MockType("identifier"), name="x")
        node = MockNode(type=MockType("function_call"), callee=callee, arguments=[])
        result = ast_inf.infer_node(node)
        assert result == UNKNOWN_TYPE


class TestASTTypeInferenceArrays:
    """Tests for AST type inference on arrays."""
    
    def test_infer_empty_array(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("array_literal"), elements=[])
        result = ast_inf.infer_node(node)
        assert isinstance(result, ArrayType)
    
    def test_infer_homogeneous_array(self):
        ast_inf = ASTTypeInference()
        elem1 = MockNode(type=MockType("number_literal"), value=1)
        elem2 = MockNode(type=MockType("number_literal"), value=2)
        node = MockNode(type=MockType("array_literal"), elements=[elem1, elem2])
        result = ast_inf.infer_node(node)
        assert isinstance(result, ArrayType)
        assert result.element_type == INT_TYPE
    
    def test_infer_heterogeneous_array(self):
        ast_inf = ASTTypeInference()
        elem1 = MockNode(type=MockType("number_literal"), value=1)
        elem2 = MockNode(type=MockType("string_literal"), value="hello")
        node = MockNode(type=MockType("array_literal"), elements=[elem1, elem2])
        result = ast_inf.infer_node(node)
        assert isinstance(result, ArrayType)
        assert isinstance(result.element_type, UnionType)


class TestASTTypeInferenceObjects:
    """Tests for AST type inference on object literals."""
    
    def test_infer_empty_object(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("object_literal"), properties=[])
        result = ast_inf.infer_node(node)
        assert isinstance(result, RecordType)
        assert result.fields == {}
    
    def test_infer_object_with_properties(self):
        ast_inf = ASTTypeInference()
        @dataclass
        class MockProp:
            key: Any
            value: Any
        
        key_node = MockNode(type=MockType("identifier"), name="x")
        value_node = MockNode(type=MockType("number_literal"), value=42)
        prop = MockProp(key=key_node, value=value_node)
        node = MockNode(type=MockType("object_literal"), properties=[prop])
        result = ast_inf.infer_node(node)
        assert isinstance(result, RecordType)
        assert "x" in result.fields


class TestASTTypeInferenceLet:
    """Tests for AST type inference on let statements."""
    
    def test_infer_let_with_annotation(self):
        ast_inf = ASTTypeInference()
        init = MockNode(type=MockType("number_literal"), value=42)
        node = MockNode(type=MockType("let_statement"), name="x", type_annotation="int", initializer=init)
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
        assert ast_inf.env.lookup("x") == INT_TYPE
    
    def test_infer_let_without_annotation(self):
        ast_inf = ASTTypeInference()
        init = MockNode(type=MockType("string_literal"), value="hello")
        node = MockNode(type=MockType("let_statement"), name="y", initializer=init)
        result = ast_inf.infer_node(node)
        assert result == STRING_TYPE
    
    def test_infer_let_no_initializer(self):
        ast_inf = ASTTypeInference()
        node = MockNode(type=MockType("let_statement"), name="z")
        result = ast_inf.infer_node(node)
        assert result == NONE_TYPE


class TestASTTypeInferenceFunctions:
    """Tests for AST type inference on function definitions."""
    
    def test_infer_function_no_params(self):
        ast_inf = ASTTypeInference()
        body_stmt = MockNode(type=MockType("number_literal"), value=42)
        node = MockNode(
            type=MockType("function_definition"),
            parameters=[],
            body=[body_stmt]
        )
        result = ast_inf.infer_node(node)
        assert isinstance(result, FunctionType)
        assert result.param_types == []
        assert result.return_type == INT_TYPE
    
    def test_infer_function_with_params(self):
        ast_inf = ASTTypeInference()
        @dataclass
        class MockParam:
            name: str
            type_annotation: str = None
        
        param = MockParam(name="x", type_annotation="int")
        body_stmt = MockNode(type=MockType("identifier"), name="x")
        node = MockNode(
            type=MockType("function_definition"),
            parameters=[param],
            body=[body_stmt]
        )
        result = ast_inf.infer_node(node)
        assert isinstance(result, FunctionType)
        assert len(result.param_types) == 1
    
    def test_infer_function_with_return_annotation(self):
        ast_inf = ASTTypeInference()
        body_stmt = MockNode(type=MockType("number_literal"), value=42)
        node = MockNode(
            type=MockType("function_definition"),
            parameters=[],
            body=[body_stmt],
            return_type="int"
        )
        result = ast_inf.infer_node(node)
        assert isinstance(result, FunctionType)


class TestASTTypeInferenceIf:
    """Tests for AST type inference on if statements."""
    
    def test_infer_if_both_branches(self):
        ast_inf = ASTTypeInference()
        cond = MockNode(type=MockType("boolean_literal"), value=True)
        then_stmt = MockNode(type=MockType("number_literal"), value=1)
        else_stmt = MockNode(type=MockType("number_literal"), value=2)
        node = MockNode(
            type=MockType("if_statement"),
            condition=cond,
            then_branch=[then_stmt],
            else_branch=[else_stmt]
        )
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
    
    def test_infer_if_no_else(self):
        ast_inf = ASTTypeInference()
        cond = MockNode(type=MockType("boolean_literal"), value=True)
        then_stmt = MockNode(type=MockType("number_literal"), value=1)
        node = MockNode(
            type=MockType("if_statement"),
            condition=cond,
            then_branch=[then_stmt],
            else_branch=None
        )
        result = ast_inf.infer_node(node)
        assert result == INT_TYPE
    
    def test_infer_if_union_return(self):
        ast_inf = ASTTypeInference()
        cond = MockNode(type=MockType("boolean_literal"), value=True)
        then_stmt = MockNode(type=MockType("number_literal"), value=1)
        else_stmt = MockNode(type=MockType("string_literal"), value="hello")
        node = MockNode(
            type=MockType("if_statement"),
            condition=cond,
            then_branch=[then_stmt],
            else_branch=[else_stmt]
        )
        result = ast_inf.infer_node(node)
        assert isinstance(result, UnionType)


class TestTypeInferenceInferLiteral:
    """Tests for TypeInference.infer_literal."""
    
    def test_infer_literal_bool(self):
        ti = TypeInference()
        result = ti.infer_literal(True)
        assert result == BOOL_TYPE
    
    def test_infer_literal_int(self):
        ti = TypeInference()
        result = ti.infer_literal(42)
        assert result == INT_TYPE
    
    def test_infer_literal_float(self):
        ti = TypeInference()
        result = ti.infer_literal(3.14)
        assert result == FLOAT_TYPE
    
    def test_infer_literal_string(self):
        ti = TypeInference()
        result = ti.infer_literal("hello")
        assert result == STRING_TYPE
    
    def test_infer_literal_none(self):
        ti = TypeInference()
        result = ti.infer_literal(None)
        assert result == NONE_TYPE
    
    def test_infer_literal_unknown(self):
        ti = TypeInference()
        result = ti.infer_literal(object())
        assert isinstance(result, TypeVar)


class TestTypeInferenceOps:
    """Tests for TypeInference binary and unary operations."""
    
    def test_infer_binary_arithmetic(self):
        ti = TypeInference()
        result = ti.infer_binary_op("+", INT_TYPE, INT_TYPE)
        assert result == INT_TYPE
    
    def test_infer_binary_comparison(self):
        ti = TypeInference()
        result = ti.infer_binary_op("<", INT_TYPE, INT_TYPE)
        assert result == BOOL_TYPE
    
    def test_infer_binary_equality(self):
        ti = TypeInference()
        result = ti.infer_binary_op("==", INT_TYPE, STRING_TYPE)
        assert result == BOOL_TYPE
    
    def test_infer_binary_logical(self):
        ti = TypeInference()
        result = ti.infer_binary_op("&&", BOOL_TYPE, BOOL_TYPE)
        assert result == BOOL_TYPE
    
    def test_infer_binary_unknown_op(self):
        ti = TypeInference()
        result = ti.infer_binary_op("??", INT_TYPE, INT_TYPE)
        assert isinstance(result, TypeVar)
    
    def test_infer_unary_negation(self):
        ti = TypeInference()
        result = ti.infer_unary_op("-", INT_TYPE)
        assert result == INT_TYPE
    
    def test_infer_unary_not(self):
        ti = TypeInference()
        result = ti.infer_unary_op("!", BOOL_TYPE)
        assert result == BOOL_TYPE
    
    def test_infer_unary_unknown_op(self):
        ti = TypeInference()
        result = ti.infer_unary_op("~", INT_TYPE)
        assert isinstance(result, TypeVar)


class TestTypeNarrowingMethods:
    """Tests for type narrowing methods."""
    
    def test_narrow_type_union(self):
        ti = TypeInference()
        env = TypeEnv()
        union = UnionType([INT_TYPE, STRING_TYPE])
        result = ti.narrow_type(union, "x > 0", env)
        # Should return narrowed type
        assert isinstance(result, (UnionType, PrimitiveType))
    
    def test_narrow_type_non_union(self):
        ti = TypeInference()
        env = TypeEnv()
        result = ti.narrow_type(INT_TYPE, "x > 0", env)
        assert result == INT_TYPE
    
    def test_narrow_after_type_check_positive(self):
        ti = TypeInference()
        union = UnionType([INT_TYPE, STRING_TYPE, NONE_TYPE])
        result = ti.narrow_after_type_check(union, INT_TYPE, is_positive=True)
        assert result == INT_TYPE
    
    def test_narrow_after_type_check_negative(self):
        ti = TypeInference()
        union = UnionType([INT_TYPE, STRING_TYPE])
        result = ti.narrow_after_type_check(union, INT_TYPE, is_positive=False)
        assert result == STRING_TYPE


class TestParseTypeAnnotation:
    """Tests for parse_type_annotation."""
    
    def test_parse_record(self):
        ti = TypeInference()
        result = ti.parse_type_annotation("{ name: string, age: int }")
        assert isinstance(result, RecordType)
        assert "name" in result.fields
        assert "age" in result.fields
    
    def test_parse_empty_record(self):
        ti = TypeInference()
        result = ti.parse_type_annotation("{}")
        assert isinstance(result, RecordType)
        assert result.fields == {}
    
    def test_parse_type_var_quote(self):
        ti = TypeInference()
        result = ti.parse_type_annotation("'a")
        assert isinstance(result, TypeVar)
        assert result.name == "a"
    
    def test_parse_unknown_type(self):
        ti = TypeInference()
        result = ti.parse_type_annotation("CustomType")
        assert isinstance(result, PrimitiveType)
        assert result.name == "CustomType"
    
    def test_parse_float(self):
        ti = TypeInference()
        result = ti.parse_type_annotation("float")
        assert result == FLOAT_TYPE
    
    def test_parse_void(self):
        ti = TypeInference()
        result = ti.parse_type_annotation("void")
        assert result == NONE_TYPE
    
    def test_parse_null(self):
        ti = TypeInference()
        result = ti.parse_type_annotation("null")
        assert result == NONE_TYPE


class TestApplySubst:
    """Tests for apply_subst."""
    
    def test_apply_subst_type_var(self):
        ti = TypeInference()
        ti.unify(TypeVar("a"), INT_TYPE)
        result = ti.apply_subst(TypeVar("a"))
        assert result == INT_TYPE
    
    def test_apply_subst_no_change(self):
        ti = TypeInference()
        result = ti.apply_subst(INT_TYPE)
        assert result == INT_TYPE


class TestSplitTypeParams:
    """Tests for _split_type_params."""
    
    def test_split_simple(self):
        ti = TypeInference()
        result = ti._split_type_params("int, string")
        assert result == ["int", "string"]
    
    def test_split_nested(self):
        ti = TypeInference()
        result = ti._split_type_params("List<int>, Map<string, int>")
        assert result == ["List<int>", "Map<string, int>"]
    
    def test_split_empty(self):
        ti = TypeInference()
        result = ti._split_type_params("")
        assert result == []


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
