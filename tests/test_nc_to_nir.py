# -*- coding: utf-8 -*-
"""
Tests for NC → NIR Converter

Tests the conversion from .nc AST to NIR (Noodle Intermediate Representation).
"""

import pytest
import noodlecore.nir.nc_to_nir as _nc_to_nir_mod
from noodlecore.nir.nc_to_nir import NCToNIRConverter, ConversionContext
from noodlecore.nir.ast import (
    NIRModule,
    Function as NIRFunction,
    BasicBlock,
    ArithmeticInst,
    ICmpInst,
    LoadInst,
    StoreInst,
    MemoryRef,
    AllocInst,
    ReturnInst,
    CallInst,
    BranchInst,
    ConditionalBranchInst,
    Register,
    GlobalSymbol,
    Literal,
    PrimitiveType,
    PrimitiveTypeNode,
)

class TestConversionContext:
    """Tests for ConversionContext"""
    
    def test_new_temp(self):
        # NOO-1578: new_temp gebruikt een MODULE-GLOBALE counter
        # (SELFHOST-364: temps uniek over alle modules in een link-unit).
        # De absolute namen t_1/t_2 gelden alleen op een verse counter —
        # reset de module-globalen zodat deze test orde-onafhankelijk is.
        _nc_to_nir_mod._global_temp_counter = 0
        ctx = ConversionContext()
        t1 = ctx.new_temp()
        t2 = ctx.new_temp()
        assert t1.name == "t_1"
        assert t2.name == "t_2"
    
    def test_new_block(self):
        # NOO-1578: idem — _global_block_counter resetten (orde-isolatie).
        _nc_to_nir_mod._global_block_counter = 0
        ctx = ConversionContext()
        b1 = ctx.new_block()
        b2 = ctx.new_block()
        assert b1 == "block1"
        assert b2 == "block2"

class TestLiteralConversion:
    """Tests for literal expression conversion"""
    
    def test_number_literal_int(self):
        """NumberLiteralNode with int value should become Literal(int)"""
        # Mock node
        class MockNumberNode:
            node_type = 'NUMBER_LITERAL'
            value = 42
        
        converter = NCToNIRConverter()
        result = converter._convert_expression(MockNumberNode())
        
        assert isinstance(result, Literal)
        assert result.value == 42
    
    def test_number_literal_float(self):
        """NumberLiteralNode with float value should become Literal(float)"""
        class MockNumberNode:
            node_type = 'NUMBER_LITERAL'
            value = 3.14
        
        converter = NCToNIRConverter()
        result = converter._convert_expression(MockNumberNode())
        
        assert isinstance(result, Literal)
        assert result.value == 3.14
    
    def test_bool_literal(self):
        """BooleanLiteralNode should become Literal(bool)"""
        class MockBoolNode:
            node_type = 'BOOLEAN_LITERAL'
            value = True
        
        converter = NCToNIRConverter()
        result = converter._convert_expression(MockBoolNode())
        
        assert isinstance(result, Literal)
        assert result.value is True

class TestIdentifierConversion:
    """Tests for identifier conversion"""
    
    def test_identifier_to_register(self):
        """IdentifierNode should become Register
        
        NOO-1468: een gedeclareerde variabele (in ctx.variables) wordt nog
        steeds een Register/MemoryRef; een ongedeclareerde naam gooit nu een
        SyntaxError (was: stil null-register).
        """
        class MockIdentifierNode:
            node_type = 'IDENTIFIER'
            name = 'x'
        
        converter = NCToNIRConverter()
        # 'x' declareren zodat de strict-undeclared-check (NOO-1468) niet faalt
        from noodlecore.nir.ast import PrimitiveTypeNode, PrimitiveType
        converter.ctx.variables['x'] = PrimitiveTypeNode(PrimitiveType.I64)
        result = converter._convert_expression(MockIdentifierNode())
        
        assert isinstance(result, (Register, MemoryRef))
        assert getattr(getattr(result, 'address', result), 'name', '') == 'x'
    
    def test_undeclared_identifier_raises(self):
        """Ongedeclareerde identifier gooit SyntaxError i.p.v.
        stil null-register (strict-mode check)."""
        class MockIdentifierNode:
            node_type = 'IDENTIFIER'
            name = 'bestaat_niet'
        
        converter = NCToNIRConverter()
        try:
            converter._convert_expression(MockIdentifierNode())
            assert False, "verwacht SyntaxError (NOO-1468)"
        except SyntaxError as e:
            assert 'undeclared identifier' in str(e) and 'bestaat_niet' in str(e)

class TestBinaryExpressionConversion:
    """Tests for binary expression conversion"""
    
    def test_addition(self):
        """BinaryExpressionNode + should become ArithmeticInst"""
        class MockBinaryNode:
            node_type = 'BINARY_EXPRESSION'
            operator = '+'
            left = type('MockLeft', (), {'node_type': 'NUMBER_LITERAL', 'value': 1})()
            right = type('MockRight', (), {'node_type': 'NUMBER_LITERAL', 'value': 2})()
        
        converter = NCToNIRConverter()
        result = converter._convert_expression(MockBinaryNode())
        
        assert isinstance(result, ArithmeticInst)
        assert result.opcode == 'add'
    
    def test_comparison(self):
        """BinaryExpressionNode < should become ICmpInst"""
        class MockBinaryNode:
            node_type = 'BINARY_EXPRESSION'
            operator = '<'
            left = type('MockLeft', (), {'node_type': 'IDENTIFIER', 'name': 'x'})()
            right = type('MockRight', (), {'node_type': 'NUMBER_LITERAL', 'value': 10})()
        
        converter = NCToNIRConverter()
        # NOO-1468: 'x' declareren (strict-undeclared-check)
        from noodlecore.nir.ast import PrimitiveTypeNode, PrimitiveType
        converter.ctx.variables['x'] = PrimitiveTypeNode(PrimitiveType.I64)
        result = converter._convert_expression(MockBinaryNode())
        
        assert isinstance(result, ICmpInst)
        assert result.predicate == 'slt'

class TestFunctionCallConversion:
    """Tests for function call conversion"""
    
    def test_function_call(self):
        """FunctionCallNode should become CallInst"""
        class MockCallNode:
            node_type = 'FUNCTION_CALL'
            callee = type('MockCallee', (), {'name': 'add'})()
            arguments = [
                type('MockArg1', (), {'node_type': 'NUMBER_LITERAL', 'value': 10})(),
                type('MockArg2', (), {'node_type': 'NUMBER_LITERAL', 'value': 20})(),
            ]
        
        converter = NCToNIRConverter()
        result = converter._convert_expression(MockCallNode())
        
        assert isinstance(result, CallInst)
        assert result.function.name == 'add'
        assert len(result.arguments) == 2

class TestTypeConversion:
    """Tests for type conversion"""
    
    def test_int_type(self):
        converter = NCToNIRConverter()
        result = converter._convert_type('int')
        assert isinstance(result, PrimitiveTypeNode)
        assert result.primitive == PrimitiveType.I64
    
    def test_float_type(self):
        converter = NCToNIRConverter()
        result = converter._convert_type('float')
        assert isinstance(result, PrimitiveTypeNode)
        assert result.primitive == PrimitiveType.F64
    
    def test_bool_type(self):
        converter = NCToNIRConverter()
        result = converter._convert_type('bool')
        assert isinstance(result, PrimitiveTypeNode)
        assert result.primitive == PrimitiveType.BOOL
    
    def test_unknown_type_defaults_to_i64(self):
        converter = NCToNIRConverter()
        result = converter._convert_type('unknown')
        assert isinstance(result, PrimitiveTypeNode)
        assert result.primitive == PrimitiveType.I64
    
    def test_none_type_defaults_to_i64(self):
        converter = NCToNIRConverter()
        result = converter._convert_type(None)
        assert isinstance(result, PrimitiveTypeNode)
        assert result.primitive == PrimitiveType.I64

class TestStatementConversion:
    """Tests for statement conversion"""
    
    def test_return_statement(self):
        """ReturnStatementNode should become ReturnInst"""
        class MockReturnNode:
            node_type = 'RETURN_STATEMENT'
            value = type('MockValue', (), {'node_type': 'NUMBER_LITERAL', 'value': 42})()
        
        converter = NCToNIRConverter()
        result = converter._convert_return(MockReturnNode())
        
        assert isinstance(result, ReturnInst)
        assert result.value.value == 42
    
    def test_return_void(self):
        """ReturnStatementNode without value should become ReturnInst with None"""
        class MockReturnNode:
            node_type = 'RETURN_STATEMENT'
            value = None
        
        converter = NCToNIRConverter()
        result = converter._convert_return(MockReturnNode())
        
        assert isinstance(result, ReturnInst)
        assert result.value is None

if __name__ == '__main__':
    pytest.main([__file__, '-v'])
