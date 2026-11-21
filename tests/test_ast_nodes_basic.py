#!/usr/bin/env python3
"""
Test Suite::Tests - test_ast_nodes_basic.py
Copyright 2025 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Unauthorized copying, distribution, or modification is prohibited.
"""

"""
Basic AST Node Tests

Tests for Abstract Syntax Tree node functionality:
1. test_import - Test AST node module imports
2. test_create_node - Test AST node creation
3. test_traverse - Test AST tree traversal
4. test_serialize - Test AST serialization to dict
5. test_validate - Test AST node validation
"""

import pytest

# Import AST components from the parser module
from noodle_lang.parser_new import (
    ASTNode, NodeType, ProgramNode, LetStatementNode,
    FunctionDefinitionNode, ParameterNode,
    BinaryExpressionNode, IdentifierNode, NumberLiteralNode,
    SourceLocation
)


class TestASTNodesBasic:
    """Basic test suite for AST node functionality"""

    def test_import(self):
        """Test 1: Verify AST node module imports correctly"""
        # Test that all necessary AST components can be imported
        assert NodeType is not None
        assert ASTNode is not None
        assert ProgramNode is not None
        assert LetStatementNode is not None
        assert FunctionDefinitionNode is not None
        assert BinaryExpressionNode is not None
        assert IdentifierNode is not None
        assert NumberLiteralNode is not None
        assert SourceLocation is not None

        # Test NodeType enum has expected values
        assert hasattr(NodeType, 'PROGRAM')
        assert hasattr(NodeType, 'LET_STATEMENT')
        assert hasattr(NodeType, 'FUNCTION_DEFINITION')
        assert hasattr(NodeType, 'BINARY_EXPRESSION')
        assert hasattr(NodeType, 'IDENTIFIER')
        assert hasattr(NodeType, 'NUMBER_LITERAL')

        # Test enum values are strings
        assert NodeType.PROGRAM.value == "program"
        assert NodeType.LET_STATEMENT.value == "let_statement"

    def test_create_node(self):
        """Test 2: Test AST node creation"""
        # Create a source location
        location = SourceLocation(
            file="test.nc",
            line=1,
            column=1,
            offset=0
        )

        # Test creating a number literal node
        num_node = NumberLiteralNode(
            value=42.0,
            location=location
        )
        assert num_node.type == NodeType.NUMBER_LITERAL
        assert num_node.value == 42.0
        assert num_node.location.line == 1

        # Test creating an identifier node
        id_node = IdentifierNode(
            name="x",
            location=location
        )
        assert id_node.type == NodeType.IDENTIFIER
        assert id_node.name == "x"

        # Test creating a binary expression node
        bin_node = BinaryExpressionNode(
            operator="+",
            left=num_node,
            right=id_node,
            location=location
        )
        assert bin_node.type == NodeType.BINARY_EXPRESSION
        assert bin_node.operator == "+"
        assert bin_node.left.value == 42.0
        assert bin_node.right.name == "x"

        # Test creating a let statement node
        let_node = LetStatementNode(
            name="result",
            type_annotation="int",
            initializer=bin_node,
            location=location
        )
        assert let_node.type == NodeType.LET_STATEMENT
        assert let_node.name == "result"
        assert let_node.type_annotation == "int"
        assert let_node.initializer is not None

    def test_traverse(self):
        """Test 3: Test AST tree traversal"""
        location = SourceLocation(file="test.nc", line=1, column=1, offset=0)

        # Build a small AST: let x = 10 + 20
        left_num = NumberLiteralNode(value=10.0, location=location)
        right_num = NumberLiteralNode(value=20.0, location=location)

        bin_expr = BinaryExpressionNode(
            operator="+",
            left=left_num,
            right=right_num,
            location=location
        )

        let_stmt = LetStatementNode(
            name="x",
            type_annotation=None,
            initializer=bin_expr,
            location=location
        )

        program = ProgramNode(
            statements=[let_stmt],
            location=location
        )

        # Test traversal - collect all nodes
        def traverse(node, collected):
            """Recursively traverse AST and collect nodes"""
            collected.append(node)

            # Traverse children based on node type
            if isinstance(node, ProgramNode):
                for stmt in node.statements:
                    traverse(stmt, collected)
            elif isinstance(node, LetStatementNode):
                if node.initializer:
                    traverse(node.initializer, collected)
            elif isinstance(node, BinaryExpressionNode):
                traverse(node.left, collected)
                traverse(node.right, collected)

        nodes = []
        traverse(program, nodes)

        # Verify we collected all nodes
        assert len(nodes) == 5  # program, let, bin_expr, left_num, right_num
        assert isinstance(nodes[0], ProgramNode)
        assert isinstance(nodes[1], LetStatementNode)
        assert isinstance(nodes[2], BinaryExpressionNode)
        assert isinstance(nodes[3], NumberLiteralNode)
        assert isinstance(nodes[4], NumberLiteralNode)

    def test_serialize(self):
        """Test 4: Test AST serialization to dictionary"""
        location = SourceLocation(
            file="test.nc",
            line=5,
            column=10,
            offset=50
        )

        # Create a simple AST: 42
        num_node = NumberLiteralNode(value=42.0, location=location)

        # Test serialization
        serialized = num_node.to_dict()

        # Verify structure
        assert isinstance(serialized, dict)
        assert serialized['type'] == 'number_literal'
        assert serialized['value'] == 42.0
        assert 'location' in serialized
        assert serialized['location']['line'] == 5
        assert serialized['location']['column'] == 10
        assert serialized['location']['file'] == 'test.nc'

        # Test more complex serialization: x + y
        location2 = SourceLocation(file="test.nc", line=2, column=1, offset=20)

        id1 = IdentifierNode(name="x", location=location2)
        id2 = IdentifierNode(name="y", location=location2)

        bin_expr = BinaryExpressionNode(
            operator="+",
            left=id1,
            right=id2,
            location=location2
        )

        serialized = bin_expr.to_dict()

        # Verify nested serialization
        assert serialized['type'] == 'binary_expression'
        assert serialized['operator'] == '+'
        assert 'left' in serialized
        assert 'right' in serialized
        assert serialized['left']['type'] == 'identifier'
        assert serialized['left']['name'] == 'x'
        assert serialized['right']['type'] == 'identifier'
        assert serialized['right']['name'] == 'y'

    def test_validate(self):
        """Test 5: Test AST node validation"""
        location = SourceLocation(file="test.nc", line=1, column=1, offset=0)

        # Test valid nodes
        valid_num = NumberLiteralNode(value=42.0, location=location)
        assert valid_num.type == NodeType.NUMBER_LITERAL
        assert isinstance(valid_num.value, (int, float))
        assert valid_num.value >= 0 or valid_num.value < 0  # Any number is valid

        # Test valid identifier
        valid_id = IdentifierNode(name="valid_name", location=location)
        assert valid_id.type == NodeType.IDENTIFIER
        assert isinstance(valid_id.name, str)
        assert len(valid_id.name) > 0
        assert valid_id.name.isidentifier() or valid_id.name[0].isalpha() or valid_id.name[0] == '_'

        # Test valid binary expression with matching types
        left = NumberLiteralNode(value=10.0, location=location)
        right = NumberLiteralNode(value=20.0, location=location)
        valid_bin = BinaryExpressionNode(
            operator="+",
            left=left,
            right=right,
            location=location
        )

        assert valid_bin.type == NodeType.BINARY_EXPRESSION
        assert valid_bin.operator in ['+', '-', '*', '/', '%', '==', '!=', '<', '>', '<=', '>=']
        assert isinstance(valid_bin.left, ASTNode)
        assert isinstance(valid_bin.right, ASTNode)

        # Test valid function definition
        param = ParameterNode(
            name="x",
            type_annotation="int",
            location=location
        )

        func_def = FunctionDefinitionNode(
            name="add_one",
            parameters=[param],
            return_type="int",
            body=[],
            location=location
        )

        assert func_def.type == NodeType.FUNCTION_DEFINITION
        assert isinstance(func_def.name, str)
        assert len(func_def.name) > 0
        assert isinstance(func_def.parameters, list)
        assert len(func_def.parameters) == 1
        assert func_def.parameters[0].name == "x"

        # Test that location is always present
        assert hasattr(valid_num, 'location')
        assert hasattr(valid_id, 'location')
        assert hasattr(valid_bin, 'location')
        assert hasattr(func_def, 'location')

        # Test location validity
        assert valid_num.location.line > 0
        assert valid_num.location.column > 0
        assert isinstance(valid_num.location.file, str)


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
