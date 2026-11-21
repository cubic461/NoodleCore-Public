# -*- coding: utf-8 -*-
"""
test_simd_codegen_integration.py - Test SIMD codegen integration

Tests the full pipeline:
1. NIR SIMD instructions
2. LLVM IR generation
3. SIMD DLL wrapper (runtime verification)

Project: NoodleCore
Ticket: TICKET-076
"""

import pytest
import sys
import os

# Add src to path
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src"))

from noodlecore.nir.ast import (
    SIMDType, SIMDWidth, PrimitiveType,
    SIMDLoadInst, SIMDStoreInst, SIMDArithmeticInst,
    SIMDFMAInst, SIMDSqrtInst, SIMDMinMaxInst,
    SIMDCompareInst, SIMDReduceInst, SIMDSwizzleInst,
    SIMDBroadcastInst, SIMDExtractInst, SIMDInsertInst,
    SIMDMaskedLoadInst, SIMDMaskedStoreInst, SIMDBlendInst,
    SIMDGatherInst, SIMDScatterInst,
    Register, Literal, BasicBlock, Function, NIRModule
)
from noodlecore.nir.llvm_generator import LLVMIRGenerator


class TestSIMDDLLWrapper:
    """Test SIMD DLL wrapper directly."""
    
    @pytest.fixture(scope="class")
    def simd_lib(self):
        """Load SIMD library."""
        try:
            sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src", "noodlecore", "simd"))
            from simd_wrapper import SIMDLIB
            return SIMDLIB
        except FileNotFoundError as e:
            pytest.skip(f"SIMD DLL not found: {e}")
    
    def test_simd_dll_info(self, simd_lib):
        """Test SIMD DLL info."""
        info = simd_lib.get_info()
        assert "AVX2" in info or "SIMD" in info
    
    def test_simd_dll_avx2_support(self, simd_lib):
        """Test AVX2 support detection."""
        assert simd_lib.check_avx2() is True
    
    def test_simd_add_float8(self, simd_lib):
        """Test SIMD float8 addition."""
        import numpy as np
        a = np.array([1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0], dtype=np.float32)
        b = np.array([8.0, 7.0, 6.0, 5.0, 4.0, 3.0, 2.0, 1.0], dtype=np.float32)
        result = simd_lib.add_float8(a, b)
        expected = np.array([9.0, 9.0, 9.0, 9.0, 9.0, 9.0, 9.0, 9.0], dtype=np.float32)
        np.testing.assert_array_almost_equal(result, expected)
    
    def test_simd_mul_float8(self, simd_lib):
        """Test SIMD float8 multiplication."""
        import numpy as np
        a = np.array([1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0], dtype=np.float32)
        b = np.array([1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0], dtype=np.float32)
        result = simd_lib.mul_float8(a, b)
        np.testing.assert_array_almost_equal(result, a)
    
    def test_simd_fma_float8(self, simd_lib):
        """Test SIMD float8 fused multiply-add."""
        import numpy as np
        a = np.array([2.0] * 8, dtype=np.float32)
        b = np.array([3.0] * 8, dtype=np.float32)
        c = np.array([1.0] * 8, dtype=np.float32)
        result = simd_lib.fma_float8(a, b, c)
        # 2 * 3 + 1 = 7
        expected = np.array([7.0] * 8, dtype=np.float32)
        np.testing.assert_array_almost_equal(result, expected)
    
    def test_simd_sqrt_float8(self, simd_lib):
        """Test SIMD float8 square root."""
        import numpy as np
        a = np.array([1.0, 4.0, 9.0, 16.0, 25.0, 36.0, 49.0, 64.0], dtype=np.float32)
        result = simd_lib.sqrt_float8(a)
        expected = np.array([1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0], dtype=np.float32)
        np.testing.assert_array_almost_equal(result, expected, decimal=5)
    
    def test_simd_dot_product(self, simd_lib):
        """Test SIMD dot product."""
        import numpy as np
        a = np.array([1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0], dtype=np.float32)
        b = np.array([1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0], dtype=np.float32)
        result = simd_lib.dot_product_float(a, b)
        expected = 36.0  # 1+2+3+4+5+6+7+8
        assert abs(result - expected) < 0.001


class TestSIMDLLVMCodegen:
    """Test SIMD LLVM IR code generation."""
    
    @pytest.fixture
    def generator(self):
        """Create LLVM IR generator."""
        return LLVMIRGenerator()
    
    @pytest.fixture
    def float8_type(self):
        """Create SIMD float8 type."""
        return SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)
    
    @pytest.fixture
    def double4_type(self):
        """Create SIMD double4 type."""
        return SIMDType(element_type=PrimitiveType.F64, width=SIMDWidth.X4)
    
    def test_simd_load_codegen(self, generator, float8_type):
        """Test SIMD load LLVM IR generation."""
        inst = SIMDLoadInst(
            dest=Register(name="vec"),
            address=Register(name="ptr"),
            vector_type=float8_type,
            alignment=32
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "load" in result
        assert "<8 x float>" in result
        assert "align 32" in result
    
    def test_simd_store_codegen(self, generator, float8_type):
        """Test SIMD store LLVM IR generation."""
        inst = SIMDStoreInst(
            address=Register(name="ptr"),
            value=Register(name="vec"),
            vector_type=float8_type,
            alignment=32
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "store" in result
        assert "<8 x float>" in result
        assert "align 32" in result
    
    def test_simd_add_codegen(self, generator, float8_type):
        """Test SIMD add LLVM IR generation."""
        inst = SIMDArithmeticInst(
            opcode="add",
            dest=Register(name="result"),
            operand1=Register(name="a"),
            operand2=Register(name="b"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "fadd" in result
        assert "<8 x float>" in result
    
    def test_simd_mul_codegen(self, generator, float8_type):
        """Test SIMD mul LLVM IR generation."""
        inst = SIMDArithmeticInst(
            opcode="mul",
            dest=Register(name="result"),
            operand1=Register(name="a"),
            operand2=Register(name="b"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "fmul" in result
        assert "<8 x float>" in result
    
    def test_simd_fma_codegen(self, generator, float8_type):
        """Test SIMD FMA LLVM IR generation."""
        inst = SIMDFMAInst(
            dest=Register(name="result"),
            multiplicand1=Register(name="a"),
            multiplicand2=Register(name="b"),
            addend=Register(name="c"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "llvm.fma" in result
        assert "<8 x float>" in result
    
    def test_simd_sqrt_codegen(self, generator, float8_type):
        """Test SIMD sqrt LLVM IR generation."""
        inst = SIMDSqrtInst(
            dest=Register(name="result"),
            operand=Register(name="a"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "llvm.sqrt" in result
        assert "<8 x float>" in result
    
    def test_simd_min_codegen(self, generator, float8_type):
        """Test SIMD min LLVM IR generation."""
        inst = SIMDMinMaxInst(
            opcode="min",
            dest=Register(name="result"),
            operand1=Register(name="a"),
            operand2=Register(name="b"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "llvm.minnum" in result
        assert "<8 x float>" in result
    
    def test_simd_compare_codegen(self, generator, float8_type):
        """Test SIMD compare LLVM IR generation."""
        inst = SIMDCompareInst(
            predicate="gt",
            dest=Register(name="mask"),
            operand1=Register(name="a"),
            operand2=Register(name="b"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "fcmp" in result
        assert "ogt" in result
    
    def test_simd_reduce_codegen(self, generator, float8_type):
        """Test SIMD reduce LLVM IR generation."""
        inst = SIMDReduceInst(
            opcode="sum",
            dest=Register(name="scalar"),
            operand=Register(name="vec"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "llvm.vector.reduce" in result
        assert "fadd" in result
    
    def test_simd_broadcast_codegen(self, generator, float8_type):
        """Test SIMD broadcast LLVM IR generation."""
        inst = SIMDBroadcastInst(
            dest=Register(name="vec"),
            scalar=Register(name="val"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "broadcast" in result.lower()
        assert "<8 x float>" in result
    
    def test_simd_swizzle_codegen(self, generator, float8_type):
        """Test SIMD swizzle LLVM IR generation."""
        inst = SIMDSwizzleInst(
            dest=Register(name="vec"),
            operand=Register(name="input"),
            indices=[7, 6, 5, 4, 3, 2, 1, 0],
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "shufflevector" in result
    
    def test_simd_blend_codegen(self, generator, float8_type):
        """Test SIMD blend LLVM IR generation."""
        inst = SIMDBlendInst(
            dest=Register(name="result"),
            operand1=Register(name="a"),
            operand2=Register(name="b"),
            mask=Register(name="mask"),
            vector_type=float8_type
        )
        
        llvm_func = type('LLVMFunction', (), {
            'add_declaration': lambda self, decl: None,
            'declarations': set()
        })()
        
        result = generator.generate_instruction(inst, llvm_func)
        
        assert "select" in result


class TestSIMDModuleGeneration:
    """Test full SIMD module generation."""
    
    def test_simd_vector_add_function(self):
        """Test generating a complete SIMD vector add function."""
        float8_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)
        
        # Create function with SIMD operations
        block = BasicBlock(
            label="entry",
            instructions=[
                SIMDLoadInst(
                    dest=Register(name="a"),
                    address=Register(name="ptr_a"),
                    vector_type=float8_type
                ),
                SIMDLoadInst(
                    dest=Register(name="b"),
                    address=Register(name="ptr_b"),
                    vector_type=float8_type
                ),
                SIMDArithmeticInst(
                    opcode="add",
                    dest=Register(name="result"),
                    operand1=Register(name="a"),
                    operand2=Register(name="b"),
                    vector_type=float8_type
                ),
                SIMDStoreInst(
                    address=Register(name="ptr_result"),
                    value=Register(name="result"),
                    vector_type=float8_type
                )
            ]
        )
        
        func = Function(
            name="simd_vector_add",
            parameters=[],
            return_type=None,
            blocks=[block]
        )
        
        module = NIRModule(functions=[func])
        
        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)
        
        # Verify generated IR contains SIMD operations
        assert "load <8 x float>" in llvm_ir
        assert "fadd <8 x float>" in llvm_ir
        assert "store <8 x float>" in llvm_ir
        assert "define void @simd_vector_add" in llvm_ir
    
    def test_simd_fma_function(self):
        """Test generating a SIMD FMA function."""
        float8_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)
        
        block = BasicBlock(
            label="entry",
            instructions=[
                SIMDFMAInst(
                    dest=Register(name="result"),
                    multiplicand1=Register(name="a"),
                    multiplicand2=Register(name="b"),
                    addend=Register(name="c"),
                    vector_type=float8_type
                )
            ]
        )
        
        func = Function(
            name="simd_fma",
            parameters=[],
            return_type=None,
            blocks=[block]
        )
        
        module = NIRModule(functions=[func])
        
        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)
        
        # LLVM intrinsic uses 'float' not 'f32' in the name
        assert "llvm.fma" in llvm_ir
        assert "declare <8 x float> @llvm.fma" in llvm_ir


class TestSIMDTypeMapping:
    """Test SIMD type to LLVM type mapping."""
    
    def test_float32x8_llvm_type(self):
        """Test float32x8 LLVM type string."""
        simd_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)
        assert simd_type.llvm_type == "<8 x float>"
    
    def test_float64x4_llvm_type(self):
        """Test float64x4 LLVM type string."""
        simd_type = SIMDType(element_type=PrimitiveType.F64, width=SIMDWidth.X4)
        assert simd_type.llvm_type == "<4 x double>"
    
    def test_int32x8_llvm_type(self):
        """Test int32x8 LLVM type string."""
        simd_type = SIMDType(element_type=PrimitiveType.I32, width=SIMDWidth.X8)
        assert simd_type.llvm_type == "<8 x i32>"
    
    def test_int8x16_llvm_type(self):
        """Test int8x16 LLVM type string."""
        simd_type = SIMDType(element_type=PrimitiveType.I8, width=SIMDWidth.X16)
        assert simd_type.llvm_type == "<16 x i8>"


if __name__ == "__main__":
    pytest.main([__file__, "-v"])
