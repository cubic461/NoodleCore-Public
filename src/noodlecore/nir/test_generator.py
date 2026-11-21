# -*- coding: utf-8 -*-
"""
Test NIR Generator - Tests for NIR code generator

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

import sys
from pathlib import Path

# Add parent directory to path for imports
sys.path.insert(0, str(Path(__file__).parent.parent.parent))

from noodlecore.nir.generator import NIRGenerator, generate_nir
from noodlecore.nir.ast import NIRModule, Literal


class MockASTNode:
    """Mock AST node for testing"""

    pass


class MockFunctionDef(MockASTNode):
    """Mock function definition"""

    def __init__(self, name, params=None, body=None, return_type=None):
        self.name = name
        self.params = params or []
        self.body = body or []
        self.return_type = return_type


class MockVarDecl(MockASTNode):
    """Mock variable declaration"""

    def __init__(self, name, init=None):
        self.name = name
        self.init = init


class MockAssignStmt(MockASTNode):
    """Mock assignment statement"""

    def __init__(self, target, value):
        self.target = target
        self.value = value


class MockReturnStmt(MockASTNode):
    """Mock return statement"""

    def __init__(self, value=None):
        self.value = value


class MockLiteralExpr(MockASTNode):
    """Mock literal expression"""

    def __init__(self, value):
        self.value = value


class MockBinaryExpr(MockASTNode):
    """Mock binary expression"""

    def __init__(self, left, op, right):
        self.left = left
        self.operator = op
        self.right = right


class MockIdentifierExpr(MockASTNode):
    """Mock identifier expression"""

    def __init__(self, name):
        self.name = name


class MockParam(MockASTNode):
    """Mock parameter"""

    def __init__(self, name, type_annotation=None):
        self.name = name
        self.type_annotation = type_annotation


def test_simple_function():
    """Test generating a simple function"""
    # Create mock AST
    func = MockFunctionDef(
        name="add",
        params=[MockParam("a", "int"), MockParam("b", "int")],
        body=[
            MockReturnStmt(MockBinaryExpr(MockIdentifierExpr("a"), "+", MockIdentifierExpr("b")))
        ],
        return_type="int",
    )

    # Generate NIR
    generator = NIRGenerator()
    generator._generate_function(func)

    # Verify
    assert generator.current_function is not None
    assert generator.current_function.name == "add"
    assert len(generator.current_function.parameters) == 2
    assert len(generator.current_function.blocks) > 0

    print("[OK] Simple function generation")
    print(f"Generated function: {generator.current_function}")


def test_literal_generation():
    """Test generating literals"""
    generator = NIRGenerator()

    # Integer literal
    lit = MockLiteralExpr(42)
    result = generator._generate_literal(lit)
    assert isinstance(result, Literal)
    assert result.value == 42

    print("[OK] Literal generation")


def test_register_generation():
    """Test unique register generation"""
    generator = NIRGenerator()

    reg1 = generator._new_register()
    reg2 = generator._new_register()
    reg3 = generator._new_register("arg")

    assert reg1.name != reg2.name
    assert reg3.name.startswith("arg")

    print("[OK] Register generation")


def test_basic_block_generation():
    """Test basic block creation"""
    generator = NIRGenerator()

    block1 = generator._new_block()
    block2 = generator._new_block("custom_label")

    assert block1.label != block2.label
    assert block2.label == "custom_label"

    print("[OK] Basic block generation")


def test_arithmetic_expression():
    """Test arithmetic expression generation"""
    # Create mock function context
    func = MockFunctionDef(
        name="test_arith",
        params=[],
        body=[MockReturnStmt(MockBinaryExpr(MockLiteralExpr(10), "+", MockLiteralExpr(20)))],
    )

    generator = NIRGenerator()
    generator._generate_function(func)

    # Verify function has instructions
    assert len(generator.current_function.blocks) > 0
    entry_block = generator.current_function.blocks[0]
    assert len(entry_block.instructions) > 0

    print("[OK] Arithmetic expression generation")
    print(f"Generated: {entry_block}")


def test_full_program():
    """Test generating a complete program"""
    # Create mock program
    program = MockASTNode()
    program.statements = [
        MockFunctionDef(
            name="main",
            params=[],
            body=[MockVarDecl("x", MockLiteralExpr(5)), MockReturnStmt(MockIdentifierExpr("x"))],
            return_type="int",
        )
    ]

    # Generate NIR
    module = generate_nir(program)

    # Verify
    assert isinstance(module, NIRModule)
    assert len(module.functions) == 1
    assert module.functions[0].name == "main"

    print("[OK] Full program generation")
    print(f"\nGenerated module:\n{module}")


def run_tests():
    """Run all tests"""
    print("=" * 60)
    print("NIR Generator Tests")
    print("=" * 60)
    print()

    try:
        test_register_generation()
        test_basic_block_generation()
        test_literal_generation()
        test_simple_function()
        test_arithmetic_expression()
        test_full_program()

        print()
        print("=" * 60)
        print("[SUCCESS] All tests passed!")
        print("=" * 60)

    except Exception as e:
        print()
        print("=" * 60)
        print(f"[FAILED] Test failed: {e}")
        print("=" * 60)
        import traceback

        traceback.print_exc()


if __name__ == "__main__":
    run_tests()
