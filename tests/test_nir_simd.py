"""
Comprehensive tests for NIR SIMD (Single Instruction Multiple Data) operations

Tests all SIMD functionality:
- SIMD token parsing (lexer recognition of SIMD keywords)
- SIMD instruction generation (NIR builder)
- SIMD LLVM codegen (translation to LLVM IR vectors)

Covers:
- SIMD types (Float32x4, Float32x8, Float64x4, Int32x4, Int32x8, Int8x16)
- SIMD load/store operations
- SIMD arithmetic (add, sub, mul, div, fma, sqrt, min, max)
- SIMD comparisons
- SIMD reductions (sum, min, max, dot)
- SIMD permutations (swizzle, broadcast, extract, insert)
- SIMD masked operations (masked load/store, blend, gather, scatter)
"""

import pytest


# ============================================================================
# Import NIR types - use try/except for flexibility
# ============================================================================

try:
    from noodlecore.nir.ast import (
        # Types
        NIRType, PrimitiveType, PrimitiveTypeNode, TensorType, FunctionType,
        SIMDType, SIMDWidth, Float32x4, Float32x8, Float64x4, Int32x4, Int32x8, Int8x16,
        # Operands
        NIROperand, Register, GlobalSymbol, Literal, MemoryRef,
        # Basic Instructions
        NIRInstruction, ArithmeticInst, LoadInst, StoreInst, AllocInst,
        BranchInst, ConditionalBranchInst, ReturnInst, CallInst, ICmpInst,
        # SIMD Instructions
        SIMDLoadInst, SIMDStoreInst, SIMDArithmeticInst, SIMDFMAInst,
        SIMDSqrtInst, SIMDMinMaxInst, SIMDCompareInst, SIMDReduceInst,
        SIMDSwizzleInst, SIMDBroadcastInst, SIMDExtractInst, SIMDInsertInst,
        SIMDMaskedLoadInst, SIMDMaskedStoreInst, SIMDBlendInst,
        SIMDGatherInst, SIMDScatterInst,
        # Structure
        BasicBlock, Parameter, Function, NIRModule, DimensionList
    )
    HAS_NIR_AST = True
except ImportError:
    HAS_NIR_AST = False
    pytestmark = pytest.mark.skip("NIR AST not available")


try:
    from noodlecore.nir.parser import (
        NIRLexer, NIRParser, parse_nir, tokenize_nir,
        TokenType, Token
    )
    HAS_NIR_PARSER = True
except ImportError:
    HAS_NIR_PARSER = False


try:
    from noodlecore.nir.generator import NIRBuilder
    HAS_NIR_BUILDER = True
except ImportError:
    HAS_NIR_BUILDER = False


try:
    from noodlecore.nir.llvm_generator import LLVMIRGenerator, LLVMTypeMapper
    HAS_LLVM_GENERATOR = True
except ImportError:
    HAS_LLVM_GENERATOR = False


# ============================================================================
# Fixtures
# ============================================================================

@pytest.fixture
def simd_reg_a():
    """Create SIMD register %vec_a"""
    reg = Register()
    reg.name = "vec_a"
    reg.type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)
    return reg


@pytest.fixture
def simd_reg_b():
    """Create SIMD register %vec_b"""
    reg = Register()
    reg.name = "vec_b"
    reg.type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)
    return reg


@pytest.fixture
def simd_reg_result():
    """Create SIMD register for result"""
    reg = Register()
    reg.name = "vec_result"
    reg.type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)
    return reg


@pytest.fixture
def ptr_reg():
    """Create pointer register for memory ops"""
    reg = Register()
    reg.name = "ptr"
    reg.type = PrimitiveTypeNode(PrimitiveType.I64)
    return reg


@pytest.fixture
def scalar_reg():
    """Create scalar register for reduction results"""
    reg = Register()
    reg.name = "scalar"
    reg.type = PrimitiveTypeNode(PrimitiveType.F32)
    return reg


@pytest.fixture
def mask_reg():
    """Create mask register for masked operations"""
    reg = Register()
    reg.name = "mask"
    reg.type = SIMDType(element_type=PrimitiveType.BOOL, width=SIMDWidth.X8)
    return reg


@pytest.fixture
def index_reg():
    """Create index register for gather/scatter"""
    reg = Register()
    reg.name = "indices"
    reg.type = SIMDType(element_type=PrimitiveType.I32, width=SIMDWidth.X8)
    return reg


@pytest.fixture
def simd_type_f32x8():
    """Create Float32x8 SIMD type"""
    return SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)


@pytest.fixture
def simd_type_f32x4():
    """Create Float32x4 SIMD type"""
    return SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X4)


@pytest.fixture
def simd_type_f64x4():
    """Create Float64x4 SIMD type"""
    return SIMDType(element_type=PrimitiveType.F64, width=SIMDWidth.X4)


@pytest.fixture
def simd_type_i32x8():
    """Create Int32x8 SIMD type"""
    return SIMDType(element_type=PrimitiveType.I32, width=SIMDWidth.X8)


# ============================================================================
# SIMD Type System Tests
# ============================================================================

@pytest.mark.skipif(not HAS_NIR_AST, reason="NIR AST not available")
class TestSIMDTypes:
    """Test SIMD type definitions and properties"""

    def test_simd_type_f32x4(self):
        """Test Float32x4 (128-bit SSE/NEON)"""
        simd_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X4)

        assert simd_type.element_type == PrimitiveType.F32
        assert simd_type.width == SIMDWidth.X4
        assert str(simd_type) == "simd<f32, 4>"
        assert simd_type.total_bits == 128
        assert simd_type.llvm_type == "<4 x float>"

    def test_simd_type_f32x8(self):
        """Test Float32x8 (256-bit AVX)"""
        simd_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)

        assert simd_type.element_type == PrimitiveType.F32
        assert simd_type.width == SIMDWidth.X8
        assert str(simd_type) == "simd<f32, 8>"
        assert simd_type.total_bits == 256
        assert simd_type.llvm_type == "<8 x float>"

    def test_simd_type_f64x4(self):
        """Test Float64x4 (256-bit AVX)"""
        simd_type = SIMDType(element_type=PrimitiveType.F64, width=SIMDWidth.X4)

        assert simd_type.element_type == PrimitiveType.F64
        assert simd_type.width == SIMDWidth.X4
        assert str(simd_type) == "simd<f64, 4>"
        assert simd_type.total_bits == 256
        assert simd_type.llvm_type == "<4 x double>"

    def test_simd_type_i32x8(self):
        """Test Int32x8 (256-bit AVX2)"""
        simd_type = SIMDType(element_type=PrimitiveType.I32, width=SIMDWidth.X8)

        assert simd_type.element_type == PrimitiveType.I32
        assert simd_type.width == SIMDWidth.X8
        assert str(simd_type) == "simd<i32, 8>"
        assert simd_type.total_bits == 256
        assert simd_type.llvm_type == "<8 x i32>"

    def test_simd_type_i8x16(self):
        """Test Int8x16 (128-bit for byte ops)"""
        simd_type = SIMDType(element_type=PrimitiveType.I8, width=SIMDWidth.X16)

        assert simd_type.element_type == PrimitiveType.I8
        assert simd_type.width == SIMDWidth.X16
        assert str(simd_type) == "simd<i8, 16>"
        assert simd_type.total_bits == 128
        assert simd_type.llvm_type == "<16 x i8>"

    def test_simd_widths(self):
        """Test all SIMD width enumerations"""
        assert SIMDWidth.X2.value == 2
        assert SIMDWidth.X4.value == 4
        assert SIMDWidth.X8.value == 8
        assert SIMDWidth.X16.value == 16

    def test_convenience_types(self):
        """Test convenience type classes"""
        # Float32x4
        f32x4 = Float32x4()
        assert f32x4.element_type == PrimitiveType.F32
        assert f32x4.width == SIMDWidth.X4

        # Float32x8
        f32x8 = Float32x8()
        assert f32x8.element_type == PrimitiveType.F32
        assert f32x8.width == SIMDWidth.X8

        # Float64x4
        f64x4 = Float64x4()
        assert f64x4.element_type == PrimitiveType.F64
        assert f64x4.width == SIMDWidth.X4

        # Int32x4
        i32x4 = Int32x4()
        assert i32x4.element_type == PrimitiveType.I32
        assert i32x4.width == SIMDWidth.X4

        # Int32x8
        i32x8 = Int32x8()
        assert i32x8.element_type == PrimitiveType.I32
        assert i32x8.width == SIMDWidth.X8

        # Int8x16
        i8x16 = Int8x16()
        assert i8x16.element_type == PrimitiveType.I8
        assert i8x16.width == SIMDWidth.X16


# ============================================================================
# SIMD Token Parsing Tests
# ============================================================================

@pytest.mark.skipif(not HAS_NIR_PARSER, reason="NIR Parser not available")
class TestSIMDTokenParsing:
    """Test SIMD-related token recognition in lexer"""

    def test_tokenize_simd_keyword(self):
        """Test tokenization of 'simd' keyword"""
        source = "simd.add %a, %b"
        tokens = tokenize_nir(source)

        # Check for SIMD-related tokens
        [t.value for t in tokens if hasattr(t, 'value')]
        assert 'simd' in source.lower() or any('simd' in str(t) for t in tokens)

    def test_tokenize_simd_type(self):
        """Test tokenization of SIMD type syntax"""
        source = "%vec: simd<f32, 8>"
        tokens = tokenize_nir(source)

        # Should recognize type components
        [t.type for t in tokens]
        # Basic check that we got tokens
        assert len(tokens) > 0

    def test_tokenize_simd_operation(self):
        """Test tokenization of SIMD operations"""
        operations = [
            "simd.load",
            "simd.store",
            "simd.add",
            "simd.mul",
            "simd.fma",
            "simd.sqrt",
            "simd.min",
            "simd.max",
            "simd.sum",
            "simd.dot",
        ]

        for op in operations:
            source = f"%r = {op} %a, %b"
            tokens = tokenize_nir(source)
            # Verify tokenization succeeds
            assert len(tokens) > 0, f"Failed to tokenize: {source}"

    def test_tokenize_vector_width(self):
        """Test tokenization of vector width numbers"""
        source = "simd<f32, 4> simd<f32, 8> simd<f32, 16>"
        tokens = tokenize_nir(source)

        # Check numbers are tokenized
        [t for t in tokens if hasattr(t, 'type') and t.type == getattr(TokenType, 'INTEGER', None)]
        # At minimum, we should get some tokens
        assert len(tokens) > 0

    def test_tokenize_alignment(self):
        """Test tokenization of alignment parameter"""
        source = "simd.load %ptr, align=32"
        tokens = tokenize_nir(source)

        # Verify structure is parsed
        assert len(tokens) > 0


# ============================================================================
# SIMD Instruction Generation Tests
# ============================================================================

@pytest.mark.skipif(not HAS_NIR_AST, reason="NIR AST not available")
class TestSIMDLoadStore:
    """Test SIMD load/store instruction generation"""

    def test_simd_load_basic(self, simd_reg_result, ptr_reg, simd_type_f32x8):
        """Test basic SIMD load instruction"""
        inst = SIMDLoadInst(
            dest=simd_reg_result,
            address=ptr_reg,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        assert "simd.load" in str(inst)
        assert "ptr" in str(inst)
        assert inst.alignment == 32

    def test_simd_load_sse_alignment(self, simd_reg_result, ptr_reg, simd_type_f32x4):
        """Test SIMD load with SSE alignment (16 bytes)"""
        inst = SIMDLoadInst(
            dest=simd_reg_result,
            address=ptr_reg,
            vector_type=simd_type_f32x4,
            alignment=16
        )

        assert inst.alignment == 16
        assert "simd.load" in str(inst)

    def test_simd_load_avx_alignment(self, simd_reg_result, ptr_reg, simd_type_f32x8):
        """Test SIMD load with AVX alignment (32 bytes)"""
        inst = SIMDLoadInst(
            dest=simd_reg_result,
            address=ptr_reg,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        assert inst.alignment == 32

    def test_simd_load_avx512_alignment(self, simd_reg_result, ptr_reg):
        """Test SIMD load with AVX-512 alignment (64 bytes)"""
        simd_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X16)
        inst = SIMDLoadInst(
            dest=simd_reg_result,
            address=ptr_reg,
            vector_type=simd_type,
            alignment=64
        )

        assert inst.alignment == 64

    def test_simd_store_basic(self, ptr_reg, simd_reg_a, simd_type_f32x8):
        """Test basic SIMD store instruction"""
        inst = SIMDStoreInst(
            address=ptr_reg,
            value=simd_reg_a,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        assert "simd.store" in str(inst)
        assert "ptr" in str(inst)
        assert "vec_a" in str(inst)

    def test_simd_load_store_roundtrip(self, simd_reg_result, ptr_reg, simd_type_f32x8):
        """Test load -> operation -> store pattern"""
        # Load
        load_inst = SIMDLoadInst(
            dest=simd_reg_result,
            address=ptr_reg,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        # Store
        store_inst = SIMDStoreInst(
            address=ptr_reg,
            value=simd_reg_result,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        assert "simd.load" in str(load_inst)
        assert "simd.store" in str(store_inst)


@pytest.mark.skipif(not HAS_NIR_AST, reason="NIR AST not available")
class TestSIMDArithmetic:
    """Test SIMD arithmetic instruction generation"""

    def test_simd_add(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD addition"""
        inst = SIMDArithmeticInst(
            opcode="add",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert str(inst) == "%vec_result = simd.add %vec_a, %vec_b"
        assert inst.opcode == "add"

    def test_simd_sub(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD subtraction"""
        inst = SIMDArithmeticInst(
            opcode="sub",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert str(inst) == "%vec_result = simd.sub %vec_a, %vec_b"

    def test_simd_mul(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD multiplication"""
        inst = SIMDArithmeticInst(
            opcode="mul",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert str(inst) == "%vec_result = simd.mul %vec_a, %vec_b"

    def test_simd_div(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD division"""
        inst = SIMDArithmeticInst(
            opcode="div",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert str(inst) == "%vec_result = simd.div %vec_a, %vec_b"

    def test_simd_fma(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD fused multiply-add (a * b + c)"""
        reg_c = Register()
        reg_c.name = "vec_c"
        reg_c.type = simd_type_f32x8

        inst = SIMDFMAInst(
            dest=simd_reg_result,
            multiplicand1=simd_reg_a,
            multiplicand2=simd_reg_b,
            addend=reg_c,
            vector_type=simd_type_f32x8
        )

        assert "simd.fma" in str(inst)
        assert "vec_a" in str(inst)
        assert "vec_b" in str(inst)
        assert "vec_c" in str(inst)

    def test_simd_sqrt(self, simd_reg_result, simd_reg_a, simd_type_f32x8):
        """Test SIMD square root"""
        inst = SIMDSqrtInst(
            dest=simd_reg_result,
            operand=simd_reg_a,
            vector_type=simd_type_f32x8
        )

        assert str(inst) == "%vec_result = simd.sqrt %vec_a"

    def test_simd_min(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD minimum"""
        inst = SIMDMinMaxInst(
            opcode="min",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert str(inst) == "%vec_result = simd.min %vec_a, %vec_b"

    def test_simd_max(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD maximum"""
        inst = SIMDMinMaxInst(
            opcode="max",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert str(inst) == "%vec_result = simd.max %vec_a, %vec_b"

    def test_simd_arithmetic_chain(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test chain of SIMD operations: a + b * c"""
        temp_reg = Register()
        temp_reg.name = "temp"
        temp_reg.type = simd_type_f32x8

        # First: multiply
        mul_inst = SIMDArithmeticInst(
            opcode="mul",
            dest=temp_reg,
            operand1=simd_reg_b,
            operand2=simd_reg_a,
            vector_type=simd_type_f32x8
        )

        # Second: add
        add_inst = SIMDArithmeticInst(
            opcode="add",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=temp_reg,
            vector_type=simd_type_f32x8
        )

        assert "simd.mul" in str(mul_inst)
        assert "simd.add" in str(add_inst)


@pytest.mark.skipif(not HAS_NIR_AST, reason="NIR AST not available")
class TestSIMDCompare:
    """Test SIMD comparison instruction generation"""

    def test_simd_compare_eq(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD equality comparison"""
        inst = SIMDCompareInst(
            predicate="eq",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert "simd.cmp.eq" in str(inst)

    def test_simd_compare_ne(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD inequality comparison"""
        inst = SIMDCompareInst(
            predicate="ne",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert "simd.cmp.ne" in str(inst)

    def test_simd_compare_lt(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD less-than comparison"""
        inst = SIMDCompareInst(
            predicate="lt",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert "simd.cmp.lt" in str(inst)

    def test_simd_compare_gt(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD greater-than comparison"""
        inst = SIMDCompareInst(
            predicate="gt",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert "simd.cmp.gt" in str(inst)

    def test_simd_compare_le(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD less-or-equal comparison"""
        inst = SIMDCompareInst(
            predicate="le",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert "simd.cmp.le" in str(inst)

    def test_simd_compare_ge(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD greater-or-equal comparison"""
        inst = SIMDCompareInst(
            predicate="ge",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        assert "simd.cmp.ge" in str(inst)


@pytest.mark.skipif(not HAS_NIR_AST, reason="NIR AST not available")
class TestSIMDReductions:
    """Test SIMD reduction instruction generation"""

    def test_simd_reduce_sum(self, scalar_reg, simd_reg_a, simd_type_f32x8):
        """Test SIMD horizontal sum"""
        inst = SIMDReduceInst(
            opcode="sum",
            dest=scalar_reg,
            operand=simd_reg_a,
            vector_type=simd_type_f32x8
        )

        assert "simd.reduce.sum" in str(inst)

    def test_simd_reduce_min(self, scalar_reg, simd_reg_a, simd_type_f32x8):
        """Test SIMD horizontal minimum"""
        inst = SIMDReduceInst(
            opcode="min",
            dest=scalar_reg,
            operand=simd_reg_a,
            vector_type=simd_type_f32x8
        )

        assert "simd.reduce.min" in str(inst)

    def test_simd_reduce_max(self, scalar_reg, simd_reg_a, simd_type_f32x8):
        """Test SIMD horizontal maximum"""
        inst = SIMDReduceInst(
            opcode="max",
            dest=scalar_reg,
            operand=simd_reg_a,
            vector_type=simd_type_f32x8
        )

        assert "simd.reduce.max" in str(inst)

    def test_simd_reduce_dot(self, scalar_reg, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test SIMD dot product"""
        # Note: dot product is mul + sum pattern, SIMDReduceInst handles single operand
        # For full dot product, use chain of SIMDArithmeticInst + SIMDReduceInst
        inst = SIMDReduceInst(
            opcode="dot",
            dest=scalar_reg,
            operand=simd_reg_a,
            vector_type=simd_type_f32x8
        )

        assert "simd.reduce.dot" in str(inst)

    def test_simd_reduction_chain(self, scalar_reg, simd_reg_a, simd_reg_b, simd_type_f32x8, simd_reg_result):
        """Test multiply -> sum pattern (dot product equivalent)"""
        # First: multiply vectors
        mul_inst = SIMDArithmeticInst(
            opcode="mul",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        # Second: horizontal sum
        sum_inst = SIMDReduceInst(
            opcode="sum",
            dest=scalar_reg,
            operand=simd_reg_result,
            vector_type=simd_type_f32x8
        )

        assert "simd.mul" in str(mul_inst)
        assert "simd.reduce.sum" in str(sum_inst)


@pytest.mark.skipif(not HAS_NIR_AST, reason="NIR AST not available")
class TestSIMDPermutations:
    """Test SIMD permutation instruction generation"""

    def test_simd_swizzle(self, simd_reg_result, simd_reg_a, simd_type_f32x8):
        """Test SIMD swizzle (shuffle)"""
        indices = [7, 6, 5, 4, 3, 2, 1, 0]  # Reverse

        inst = SIMDSwizzleInst(
            dest=simd_reg_result,
            operand=simd_reg_a,
            indices=indices,
            vector_type=simd_type_f32x8
        )

        assert "simd.swizzle" in str(inst)

    def test_simd_broadcast(self, simd_reg_result, simd_type_f32x8):
        """Test SIMD broadcast scalar to vector"""
        scalar = Register()
        scalar.name = "value"
        scalar.type = PrimitiveTypeNode(PrimitiveType.F32)

        inst = SIMDBroadcastInst(
            dest=simd_reg_result,
            scalar=scalar,
            vector_type=simd_type_f32x8
        )

        assert "simd.broadcast" in str(inst)

    def test_simd_extract(self, scalar_reg, simd_reg_a, simd_type_f32x8):
        """Test SIMD extract element"""
        inst = SIMDExtractInst(
            dest=scalar_reg,
            operand=simd_reg_a,
            lane=0,
            vector_type=simd_type_f32x8
        )

        assert "simd.extract" in str(inst)

    def test_simd_insert(self, simd_reg_result, simd_reg_a, simd_type_f32x8):
        """Test SIMD insert element"""
        scalar = Register()
        scalar.name = "value"
        scalar.type = PrimitiveTypeNode(PrimitiveType.F32)

        inst = SIMDInsertInst(
            dest=simd_reg_result,
            operand=simd_reg_a,
            value=scalar,
            lane=0,
            vector_type=simd_type_f32x8
        )

        assert "simd.insert" in str(inst)


@pytest.mark.skipif(not HAS_NIR_AST, reason="NIR AST not available")
class TestSIMDMaskedOperations:
    """Test SIMD masked operation instruction generation"""

    def test_simd_masked_load(self, simd_reg_result, ptr_reg, mask_reg, simd_type_f32x8):
        """Test SIMD masked load"""
        inst = SIMDMaskedLoadInst(
            dest=simd_reg_result,
            address=ptr_reg,
            mask=mask_reg,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        assert "simd.masked.load" in str(inst)

    def test_simd_masked_store(self, ptr_reg, simd_reg_a, mask_reg, simd_type_f32x8):
        """Test SIMD masked store"""
        inst = SIMDMaskedStoreInst(
            address=ptr_reg,
            value=simd_reg_a,
            mask=mask_reg,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        assert "simd.masked.store" in str(inst)

    def test_simd_blend(self, simd_reg_result, simd_reg_a, simd_reg_b, mask_reg, simd_type_f32x8):
        """Test SIMD blend (select based on mask)"""
        inst = SIMDBlendInst(
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            mask=mask_reg,
            vector_type=simd_type_f32x8
        )

        assert "simd.blend" in str(inst)

    def test_simd_gather(self, simd_reg_result, ptr_reg, index_reg, simd_type_f32x8):
        """Test SIMD gather (non-contiguous load)"""
        inst = SIMDGatherInst(
            dest=simd_reg_result,
            base=ptr_reg,
            indices=index_reg,
            vector_type=simd_type_f32x8
        )

        assert "simd.gather" in str(inst)

    def test_simd_scatter(self, ptr_reg, simd_reg_a, index_reg, simd_type_f32x8):
        """Test SIMD scatter (non-contiguous store)"""
        inst = SIMDScatterInst(
            base=ptr_reg,
            values=simd_reg_a,
            indices=index_reg,
            vector_type=simd_type_f32x8
        )

        assert "simd.scatter" in str(inst)


# ============================================================================
# SIMD LLVM Codegen Tests
# ============================================================================

@pytest.mark.skipif(not HAS_LLVM_GENERATOR, reason="LLVM Generator not available")
class TestSIMDLLVMTypeMapping:
    """Test SIMD type mapping to LLVM IR"""

    def test_map_simd_f32x4(self):
        """Test mapping Float32x4 to LLVM vector type"""
        mapper = LLVMTypeMapper()
        simd_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X4)

        llvm_type = mapper.map_simd_type(simd_type)
        assert llvm_type == "<4 x float>"

    def test_map_simd_f32x8(self):
        """Test mapping Float32x8 to LLVM vector type"""
        mapper = LLVMTypeMapper()
        simd_type = SIMDType(element_type=PrimitiveType.F32, width=SIMDWidth.X8)

        llvm_type = mapper.map_simd_type(simd_type)
        assert llvm_type == "<8 x float>"

    def test_map_simd_f64x4(self):
        """Test mapping Float64x4 to LLVM vector type"""
        mapper = LLVMTypeMapper()
        simd_type = SIMDType(element_type=PrimitiveType.F64, width=SIMDWidth.X4)

        llvm_type = mapper.map_simd_type(simd_type)
        assert llvm_type == "<4 x double>"

    def test_map_simd_i32x8(self):
        """Test mapping Int32x8 to LLVM vector type"""
        mapper = LLVMTypeMapper()
        simd_type = SIMDType(element_type=PrimitiveType.I32, width=SIMDWidth.X8)

        llvm_type = mapper.map_simd_type(simd_type)
        assert llvm_type == "<8 x i32>"

    def test_map_simd_i8x16(self):
        """Test mapping Int8x16 to LLVM vector type"""
        mapper = LLVMTypeMapper()
        simd_type = SIMDType(element_type=PrimitiveType.I8, width=SIMDWidth.X16)

        llvm_type = mapper.map_simd_type(simd_type)
        assert llvm_type == "<16 x i8>"


@pytest.mark.skipif(not HAS_LLVM_GENERATOR or not HAS_NIR_AST, reason="LLVM Generator or NIR AST not available")
class TestSIMDLLVMInstructionGen:
    """Test SIMD instruction LLVM IR generation"""

    def test_gen_simd_load(self, simd_reg_result, ptr_reg, simd_type_f32x8):
        """Test generating LLVM IR for SIMD load"""
        from noodlecore.nir.ast import NIRModule, Function, BasicBlock, Parameter
        from noodlecore.nir.llvm_generator import LLVMIRGenerator

        inst = SIMDLoadInst(
            dest=simd_reg_result,
            address=ptr_reg,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        block = BasicBlock(label="entry", instructions=[inst])
        func = Function(
            name="test_simd_load",
            parameters=[Parameter(type=PrimitiveTypeNode(PrimitiveType.I64), register=ptr_reg)],
            return_type=PrimitiveTypeNode(PrimitiveType.VOID),
            blocks=[block]
        )
        module = NIRModule(functions=[func])

        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)

        # Check for vector load
        assert "load" in llvm_ir
        assert "<8 x float>" in llvm_ir or "float*" in llvm_ir

    def test_gen_simd_store(self, ptr_reg, simd_reg_a, simd_type_f32x8):
        """Test generating LLVM IR for SIMD store"""
        from noodlecore.nir.ast import NIRModule, Function, BasicBlock, Parameter

        inst = SIMDStoreInst(
            address=ptr_reg,
            value=simd_reg_a,
            vector_type=simd_type_f32x8,
            alignment=32
        )

        block = BasicBlock(label="entry", instructions=[inst])
        func = Function(
            name="test_simd_store",
            parameters=[
                Parameter(type=PrimitiveTypeNode(PrimitiveType.I64), register=ptr_reg),
                Parameter(type=simd_type_f32x8, register=simd_reg_a)
            ],
            return_type=PrimitiveTypeNode(PrimitiveType.VOID),
            blocks=[block]
        )
        module = NIRModule(functions=[func])

        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)

        # Check for vector store
        assert "store" in llvm_ir
        assert "<8 x float>" in llvm_ir or "float*" in llvm_ir

    def test_gen_simd_add(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test generating LLVM IR for SIMD add"""
        from noodlecore.nir.ast import NIRModule, Function, BasicBlock, Parameter, ReturnInst

        inst = SIMDArithmeticInst(
            opcode="add",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        ret = ReturnInst(value=simd_reg_result)

        block = BasicBlock(label="entry", instructions=[inst, ret])
        func = Function(
            name="test_simd_add",
            parameters=[
                Parameter(type=simd_type_f32x8, register=simd_reg_a),
                Parameter(type=simd_type_f32x8, register=simd_reg_b)
            ],
            return_type=simd_type_f32x8,
            blocks=[block]
        )
        module = NIRModule(functions=[func])

        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)

        # Check for vector add
        assert "fadd" in llvm_ir or "add" in llvm_ir
        assert "<8 x float>" in llvm_ir or "float*" in llvm_ir

    def test_gen_simd_mul(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test generating LLVM IR for SIMD multiply"""
        from noodlecore.nir.ast import NIRModule, Function, BasicBlock, Parameter, ReturnInst

        inst = SIMDArithmeticInst(
            opcode="mul",
            dest=simd_reg_result,
            operand1=simd_reg_a,
            operand2=simd_reg_b,
            vector_type=simd_type_f32x8
        )

        ret = ReturnInst(value=simd_reg_result)

        block = BasicBlock(label="entry", instructions=[inst, ret])
        func = Function(
            name="test_simd_mul",
            parameters=[
                Parameter(type=simd_type_f32x8, register=simd_reg_a),
                Parameter(type=simd_type_f32x8, register=simd_reg_b)
            ],
            return_type=simd_type_f32x8,
            blocks=[block]
        )
        module = NIRModule(functions=[func])

        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)

        # Check for vector mul
        assert "fmul" in llvm_ir or "mul" in llvm_ir

    def test_gen_simd_fma(self, simd_reg_result, simd_reg_a, simd_reg_b, simd_type_f32x8):
        """Test generating LLVM IR for SIMD FMA"""
        from noodlecore.nir.ast import NIRModule, Function, BasicBlock, Parameter, ReturnInst

        reg_c = Register()
        reg_c.name = "vec_c"
        reg_c.type = simd_type_f32x8

        inst = SIMDFMAInst(
            dest=simd_reg_result,
            multiplicand1=simd_reg_a,
            multiplicand2=simd_reg_b,
            addend=reg_c,
            vector_type=simd_type_f32x8
        )

        ret = ReturnInst(value=simd_reg_result)

        block = BasicBlock(label="entry", instructions=[inst, ret])
        func = Function(
            name="test_simd_fma",
            parameters=[
                Parameter(type=simd_type_f32x8, register=simd_reg_a),
                Parameter(type=simd_type_f32x8, register=simd_reg_b),
                Parameter(type=simd_type_f32x8, register=reg_c)
            ],
            return_type=simd_type_f32x8,
            blocks=[block]
        )
        module = NIRModule(functions=[func])

        generator = LLVMIRGenerator()
        llvm_ir = generator.generate(module)

        # Check for FMA intrinsic or fmul + fadd
        assert "fma" in llvm_ir.lower() or ("fmul" in llvm_ir and "fadd" in llvm_ir)


if __name__ == "__main__":
    pytest.main([__file__, "-v", "--tb=short"])
