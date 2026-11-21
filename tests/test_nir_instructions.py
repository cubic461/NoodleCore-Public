"""
Comprehensive tests for NIR instruction types

Tests all NIR instructions:
- Arithmetic operations (add, sub, mul, div, mod, etc.)
- Memory operations (load, store, alloc)
- Control flow operations (ret, br, br.cond, call)
- Comparison operations (icmp)
- Tensor operations (new, matmul, relu, etc.)
- AI operations (attention, normalization, activation)
"""

import pytest


# ============================================================================
# Import NIR types - use try/except for flexibility
# ============================================================================

try:
    from noodlecore.nir.ast import (
        # Types
        NIRType, PrimitiveType, PrimitiveTypeNode, TensorType, FunctionType,
        # Operands
        NIROperand, Register, GlobalSymbol, Literal, MemoryRef,
        # Instructions
        NIRInstruction, ArithmeticInst, LoadInst, StoreInst, AllocInst,
        BranchInst, ConditionalBranchInst, ReturnInst, CallInst, ICmpInst,
        TensorNewInst, TensorMatmulInst, TensorReluInst,
        AttentionScaledDotInst, AttentionMultiHeadInst,
        NormLayerInst, NormBatchInst, ActivationInst,
        # Structure
        BasicBlock, Parameter, Function, NIRModule, DimensionList
    )
    HAS_NIR_AST = True
except ImportError:
    HAS_NIR_AST = False
    pytestmark = pytest.mark.skip("NIR AST not available")


# ============================================================================
# Fixtures
# ============================================================================

@pytest.fixture
def reg_a():
    """Create register %a"""
    reg = Register()
    reg.name = "a"
    reg.type = PrimitiveTypeNode(PrimitiveType.I32)
    return reg


@pytest.fixture
def reg_b():
    """Create register %b"""
    reg = Register()
    reg.name = "b"
    reg.type = PrimitiveTypeNode(PrimitiveType.I32)
    return reg


@pytest.fixture
def reg_result():
    """Create register for result"""
    reg = Register()
    reg.name = "result"
    reg.type = PrimitiveTypeNode(PrimitiveType.I32)
    return reg


@pytest.fixture
def float_reg():
    """Create float register"""
    reg = Register()
    reg.name = "fval"
    reg.type = PrimitiveTypeNode(PrimitiveType.F32)
    return reg


@pytest.fixture
def tensor_reg():
    """Create tensor register"""
    reg = Register()
    reg.name = "tensor"
    reg.type = TensorType(
        element_type=PrimitiveTypeNode(PrimitiveType.F32),
        dimensions=[3, 4]
    )
    return reg


@pytest.fixture
def literal_int():
    """Create integer literal"""
    lit = Literal()
    lit.value = 42
    lit.type = PrimitiveTypeNode(PrimitiveType.I32)
    return lit


@pytest.fixture
def literal_float():
    """Create float literal"""
    lit = Literal()
    lit.value = 3.14
    lit.type = PrimitiveTypeNode(PrimitiveType.F32)
    return lit


@pytest.fixture
def memory_ref(reg_a):
    """Create memory reference"""
    ref = MemoryRef()
    ref.address = reg_a
    return ref


@pytest.fixture
def global_func():
    """Create global function symbol"""
    sym = GlobalSymbol()
    sym.name = "my_function"
    return sym


# ============================================================================
# Arithmetic Instruction Tests
# ============================================================================

class TestArithmeticInstructions:
    """Test all arithmetic instruction types"""

    def test_add_instruction(self, reg_result, reg_a, reg_b):
        """Test add instruction"""
        inst = ArithmeticInst(
            opcode="add",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "add"
        assert str(inst) == "%result = add %a, %b"

    def test_sub_instruction(self, reg_result, reg_a, reg_b):
        """Test sub instruction"""
        inst = ArithmeticInst(
            opcode="sub",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "sub"
        assert str(inst) == "%result = sub %a, %b"

    def test_mul_instruction(self, reg_result, reg_a, reg_b):
        """Test mul instruction"""
        inst = ArithmeticInst(
            opcode="mul",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "mul"
        assert str(inst) == "%result = mul %a, %b"

    def test_div_instruction(self, reg_result, reg_a, reg_b):
        """Test div instruction"""
        inst = ArithmeticInst(
            opcode="div",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "div"
        assert str(inst) == "%result = div %a, %b"

    def test_mod_instruction(self, reg_result, reg_a, reg_b):
        """Test mod instruction"""
        inst = ArithmeticInst(
            opcode="mod",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "mod"
        assert str(inst) == "%result = mod %a, %b"

    def test_and_instruction(self, reg_result, reg_a, reg_b):
        """Test bitwise and instruction"""
        inst = ArithmeticInst(
            opcode="and",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "and"
        assert str(inst) == "%result = and %a, %b"

    def test_or_instruction(self, reg_result, reg_a, reg_b):
        """Test bitwise or instruction"""
        inst = ArithmeticInst(
            opcode="or",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "or"
        assert str(inst) == "%result = or %a, %b"

    def test_xor_instruction(self, reg_result, reg_a, reg_b):
        """Test bitwise xor instruction"""
        inst = ArithmeticInst(
            opcode="xor",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        assert inst.opcode == "xor"
        assert str(inst) == "%result = xor %a, %b"

    def test_shl_instruction(self, reg_result, reg_a, literal_int):
        """Test shift left instruction"""
        inst = ArithmeticInst(
            opcode="shl",
            dest=reg_result,
            operand1=reg_a,
            operand2=literal_int,
            result=reg_result
        )
        assert inst.opcode == "shl"
        assert str(inst) == "%result = shl %a, 42"

    def test_shr_instruction(self, reg_result, reg_a, literal_int):
        """Test shift right instruction"""
        inst = ArithmeticInst(
            opcode="shr",
            dest=reg_result,
            operand1=reg_a,
            operand2=literal_int,
            result=reg_result
        )
        assert inst.opcode == "shr"
        assert str(inst) == "%result = shr %a, 42"

    def test_fadd_instruction(self, float_reg, reg_a, reg_b):
        """Test float add instruction"""
        inst = ArithmeticInst(
            opcode="fadd",
            dest=float_reg,
            operand1=reg_a,
            operand2=reg_b,
            result=float_reg
        )
        assert inst.opcode == "fadd"

    def test_fsub_instruction(self, float_reg, reg_a, reg_b):
        """Test float sub instruction"""
        inst = ArithmeticInst(
            opcode="fsub",
            dest=float_reg,
            operand1=reg_a,
            operand2=reg_b,
            result=float_reg
        )
        assert inst.opcode == "fsub"

    def test_fmul_instruction(self, float_reg, reg_a, reg_b):
        """Test float mul instruction"""
        inst = ArithmeticInst(
            opcode="fmul",
            dest=float_reg,
            operand1=reg_a,
            operand2=reg_b,
            result=float_reg
        )
        assert inst.opcode == "fmul"

    def test_fdiv_instruction(self, float_reg, reg_a, reg_b):
        """Test float div instruction"""
        inst = ArithmeticInst(
            opcode="fdiv",
            dest=float_reg,
            operand1=reg_a,
            operand2=reg_b,
            result=float_reg
        )
        assert inst.opcode == "fdiv"

    def test_neg_instruction(self, reg_result, reg_a):
        """Test negation instruction"""
        reg_b = Register()
        reg_b.name = "0"
        inst = ArithmeticInst(
            opcode="sub",
            dest=reg_result,
            operand1=reg_b,  # 0 - a = -a
            operand2=reg_a,
            result=reg_result
        )
        assert inst.opcode == "sub"


# ============================================================================
# Memory Instruction Tests
# ============================================================================

class TestMemoryInstructions:
    """Test all memory instruction types"""

    def test_alloc_instruction(self, reg_result, literal_int):
        """Test alloc instruction"""
        inst = AllocInst(
            dest=reg_result,
            size=literal_int,
            result=reg_result
        )
        assert str(inst) == "%result = alloc 42"

    def test_alloc_small_size(self, reg_result):
        """Test alloc with small size"""
        size = Literal()
        size.value = 4
        inst = AllocInst(
            dest=reg_result,
            size=size,
            result=reg_result
        )
        assert str(inst) == "%result = alloc 4"

    def test_alloc_large_size(self, reg_result):
        """Test alloc with large size"""
        size = Literal()
        size.value = 1048576  # 1MB
        inst = AllocInst(
            dest=reg_result,
            size=size,
            result=reg_result
        )
        assert str(inst) == "%result = alloc 1048576"

    def test_load_instruction(self, reg_result, memory_ref):
        """Test load instruction"""
        inst = LoadInst(
            dest=reg_result,
            address=memory_ref,
            result=reg_result
        )
        assert str(inst) == "%result = load [%a]"

    def test_store_instruction(self, reg_a, literal_int):
        """Test store instruction"""
        ref = MemoryRef()
        ref.address = reg_a
        inst = StoreInst(
            address=ref,
            value=literal_int,
            result=None
        )
        assert str(inst) == "store [%a], 42"

    def test_store_register(self, reg_a, reg_b):
        """Test storing register to memory"""
        ref = MemoryRef()
        ref.address = reg_a
        inst = StoreInst(
            address=ref,
            value=reg_b,
            result=None
        )
        assert str(inst) == "store [%a], %b"

    def test_memory_roundtrip(self, reg_result, reg_a, literal_int):
        """Test alloc -> store -> load pattern"""
        # Alloc
        alloc_inst = AllocInst(
            dest=reg_result,
            size=literal_int,
            result=reg_result
        )
        assert "alloc" in str(alloc_inst)

        # Store
        ref = MemoryRef()
        ref.address = reg_result
        store_inst = StoreInst(
            address=ref,
            value=reg_a,
            result=None
        )
        assert "store" in str(store_inst)

        # Load
        load_inst = LoadInst(
            dest=reg_result,
            address=ref,
            result=reg_result
        )
        assert "load" in str(load_inst)


# ============================================================================
# Control Flow Instruction Tests
# ============================================================================

class TestControlFlowInstructions:
    """Test all control flow instruction types"""

    def test_return_void(self):
        """Test void return instruction"""
        inst = ReturnInst(value=None)
        assert str(inst) == "ret"

    def test_return_value(self, reg_a):
        """Test return with value"""
        inst = ReturnInst(value=reg_a)
        assert str(inst) == "ret %a"

    def test_return_literal(self, literal_int):
        """Test return with literal"""
        inst = ReturnInst(value=literal_int)
        assert str(inst) == "ret 42"

    def test_unconditional_branch(self):
        """Test unconditional branch"""
        inst = BranchInst(target="end")
        assert str(inst) == "br end"

    def test_branch_to_entry(self):
        """Test branch to entry block"""
        inst = BranchInst(target="entry")
        assert str(inst) == "br entry"

    def test_conditional_branch(self, reg_a):
        """Test conditional branch"""
        inst = ConditionalBranchInst(
            condition=reg_a,
            true_target="then",
            false_target="else"
        )
        assert str(inst) == "br.cond %a, then, else"

    def test_conditional_branch_with_literal(self, literal_int):
        """Test conditional branch with literal condition"""
        inst = ConditionalBranchInst(
            condition=literal_int,
            true_target="true_block",
            false_target="false_block"
        )
        assert "true_block" in str(inst)
        assert "false_block" in str(inst)

    def test_call_no_args(self, global_func, reg_result):
        """Test function call with no arguments"""
        inst = CallInst(
            dest=reg_result,
            function=global_func,
            arguments=[],
            result=reg_result
        )
        assert str(inst) == "%result = call @my_function()"

    def test_call_with_args(self, global_func, reg_result, reg_a, reg_b):
        """Test function call with arguments"""
        inst = CallInst(
            dest=reg_result,
            function=global_func,
            arguments=[reg_a, reg_b],
            result=reg_result
        )
        assert str(inst) == "%result = call @my_function(%a, %b)"

    def test_call_void(self, global_func, reg_a):
        """Test void function call"""
        inst = CallInst(
            dest=None,
            function=global_func,
            arguments=[reg_a],
            result=None
        )
        assert str(inst) == "call @my_function(%a)"

    def test_call_with_literal(self, global_func, reg_result, literal_int):
        """Test function call with literal argument"""
        inst = CallInst(
            dest=reg_result,
            function=global_func,
            arguments=[literal_int],
            result=reg_result
        )
        assert str(inst) == "%result = call @my_function(42)"

    def test_recursive_call(self, reg_result):
        """Test recursive function call"""
        func = GlobalSymbol()
        func.name = "factorial"
        inst = CallInst(
            dest=reg_result,
            function=func,
            arguments=[reg_result],
            result=reg_result
        )
        assert "@factorial" in str(inst)


# ============================================================================
# Comparison Instruction Tests
# ============================================================================

class TestComparisonInstructions:
    """Test all comparison instruction types"""

    def test_icmp_eq(self, reg_result, reg_a, reg_b):
        """Test integer equality comparison"""
        inst = ICmpInst(
            predicate="eq",
            operand1=reg_a,
            operand2=reg_b,
            dest=reg_result,
            result=reg_result
        )
        assert str(inst) == "%result = icmp.eq %a, %b"

    def test_icmp_ne(self, reg_result, reg_a, reg_b):
        """Test integer inequality comparison"""
        inst = ICmpInst(
            predicate="ne",
            operand1=reg_a,
            operand2=reg_b,
            dest=reg_result,
            result=reg_result
        )
        assert str(inst) == "%result = icmp.ne %a, %b"

    def test_icmp_gt(self, reg_result, reg_a, reg_b):
        """Test greater than comparison"""
        inst = ICmpInst(
            predicate="gt",
            operand1=reg_a,
            operand2=reg_b,
            dest=reg_result,
            result=reg_result
        )
        assert str(inst) == "%result = icmp.gt %a, %b"

    def test_icmp_ge(self, reg_result, reg_a, reg_b):
        """Test greater or equal comparison"""
        inst = ICmpInst(
            predicate="ge",
            operand1=reg_a,
            operand2=reg_b,
            dest=reg_result,
            result=reg_result
        )
        assert str(inst) == "%result = icmp.ge %a, %b"

    def test_icmp_lt(self, reg_result, reg_a, reg_b):
        """Test less than comparison"""
        inst = ICmpInst(
            predicate="lt",
            operand1=reg_a,
            operand2=reg_b,
            dest=reg_result,
            result=reg_result
        )
        assert str(inst) == "%result = icmp.lt %a, %b"

    def test_icmp_le(self, reg_result, reg_a, reg_b):
        """Test less or equal comparison"""
        inst = ICmpInst(
            predicate="le",
            operand1=reg_a,
            operand2=reg_b,
            dest=reg_result,
            result=reg_result
        )
        assert str(inst) == "%result = icmp.le %a, %b"

    def test_icmp_with_literal(self, reg_result, reg_a, literal_int):
        """Test comparison with literal"""
        inst = ICmpInst(
            predicate="gt",
            operand1=reg_a,
            operand2=literal_int,
            dest=reg_result,
            result=reg_result
        )
        assert str(inst) == "%result = icmp.gt %a, 42"

    def test_comparison_for_loop(self, reg_result, reg_a):
        """Test comparison pattern for loop"""
        counter = Register()
        counter.name = "i"

        limit = Literal()
        limit.value = 100

        inst = ICmpInst(
            predicate="lt",
            operand1=counter,
            operand2=limit,
            dest=reg_result,
            result=reg_result
        )
        assert "icmp.lt" in str(inst)


# ============================================================================
# Tensor Instruction Tests
# ============================================================================

class TestTensorInstructions:
    """Test all tensor instruction types"""

    def test_tensor_new_fixed_dims(self, tensor_reg):
        """Test creating new tensor with fixed dimensions"""
        dims = DimensionList(dimensions=[3, 4])
        inst = TensorNewInst(
            dest=tensor_reg,
            dimensions=dims,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = tensor.new [3, 4]"

    def test_tensor_new_dynamic_dims(self, tensor_reg):
        """Test creating new tensor with dynamic dimensions"""
        dims = DimensionList(dimensions=["?", "?"])
        inst = TensorNewInst(
            dest=tensor_reg,
            dimensions=dims,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = tensor.new [?, ?]"

    def test_tensor_new_mixed_dims(self, tensor_reg):
        """Test creating tensor with mixed dimensions"""
        dims = DimensionList(dimensions=[3, "?", 5])
        inst = TensorNewInst(
            dest=tensor_reg,
            dimensions=dims,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = tensor.new [3, ?, 5]"

    def test_tensor_new_1d(self, tensor_reg):
        """Test creating 1D tensor (vector)"""
        dims = DimensionList(dimensions=[100])
        inst = TensorNewInst(
            dest=tensor_reg,
            dimensions=dims,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = tensor.new [100]"

    def test_tensor_new_3d(self, tensor_reg):
        """Test creating 3D tensor"""
        dims = DimensionList(dimensions=[2, 3, 4])
        inst = TensorNewInst(
            dest=tensor_reg,
            dimensions=dims,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = tensor.new [2, 3, 4]"

    def test_tensor_matmul(self, tensor_reg, reg_a, reg_b):
        """Test matrix multiplication"""
        inst = TensorMatmulInst(
            dest=tensor_reg,
            operand1=reg_a,
            operand2=reg_b,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = tensor.matmul %a, %b"

    def test_tensor_matmul_chain(self, tensor_reg, reg_a, reg_b):
        """Test chained matrix multiplications"""
        # First matmul
        inst1 = TensorMatmulInst(
            dest=tensor_reg,
            operand1=reg_a,
            operand2=reg_b,
            result=tensor_reg
        )

        # Second matmul using result of first
        result_reg = Register()
        result_reg.name = "out"

        inst2 = TensorMatmulInst(
            dest=result_reg,
            operand1=tensor_reg,
            operand2=reg_a,
            result=result_reg
        )

        assert "tensor.matmul" in str(inst1)
        assert "tensor.matmul" in str(inst2)

    def test_tensor_relu(self, tensor_reg, reg_a):
        """Test ReLU activation"""
        inst = TensorReluInst(
            dest=tensor_reg,
            operand=reg_a,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = tensor.relu %a"

    def test_tensor_relu_in_place(self, tensor_reg):
        """Test ReLU in place"""
        inst = TensorReluInst(
            dest=tensor_reg,
            operand=tensor_reg,
            result=tensor_reg
        )
        assert "tensor.relu" in str(inst)


# ============================================================================
# AI Instruction Tests
# ============================================================================

class TestAttentionInstructions:
    """Test attention mechanism instructions"""

    def test_scaled_dot_attention(self, tensor_reg, reg_a, reg_b):
        """Test scaled dot product attention"""
        query = Register()
        query.name = "q"
        key = Register()
        key.name = "k"
        value = Register()
        value.name = "v"

        inst = AttentionScaledDotInst(
            query=query,
            key=key,
            value=value,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = attn.scaled_dot %q, %k, %v"

    def test_multi_head_attention(self, tensor_reg):
        """Test multi-head attention"""
        query = Register()
        query.name = "q"
        key = Register()
        key.name = "k"
        value = Register()
        value.name = "v"
        heads = Register()
        heads.name = "num_heads"

        inst = AttentionMultiHeadInst(
            query=query,
            key=key,
            value=value,
            num_heads=heads,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = attn.multi_head %q, %k, %v, %num_heads"

    def test_attention_with_weights(self, tensor_reg):
        """Test attention that outputs weights"""
        query = Register()
        query.name = "query"
        key = Register()
        key.name = "key"
        value = Register()
        value.name = "value"

        inst = AttentionScaledDotInst(
            query=query,
            key=key,
            value=value,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert "attn.scaled_dot" in str(inst)


class TestNormalizationInstructions:
    """Test normalization instructions"""

    def test_layer_norm(self, tensor_reg, reg_a, reg_b):
        """Test layer normalization"""
        gamma = Register()
        gamma.name = "gamma"
        beta = Register()
        beta.name = "beta"

        inst = NormLayerInst(
            input=reg_a,
            gamma=gamma,
            beta=beta,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = norm.layer %a, %gamma, %beta"

    def test_batch_norm(self, tensor_reg, reg_a, reg_b):
        """Test batch normalization"""
        gamma = Register()
        gamma.name = "scale"
        beta = Register()
        beta.name = "bias"

        inst = NormBatchInst(
            input=reg_a,
            gamma=gamma,
            beta=beta,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = norm.batch %a, %scale, %bias"

    def test_norm_chain(self, tensor_reg):
        """Test normalization chain (layer norm -> batch norm)"""
        input_reg = Register()
        input_reg.name = "x"
        gamma = Register()
        gamma.name = "g"
        beta = Register()
        beta.name = "b"

        # Layer norm
        layer_norm = NormLayerInst(
            input=input_reg,
            gamma=gamma,
            beta=beta,
            dest=tensor_reg,
            result=tensor_reg
        )

        # Batch norm on result
        batch_norm = NormBatchInst(
            input=tensor_reg,
            gamma=gamma,
            beta=beta,
            dest=tensor_reg,
            result=tensor_reg
        )

        assert "norm.layer" in str(layer_norm)
        assert "norm.batch" in str(batch_norm)


class TestActivationInstructions:
    """Test activation function instructions"""

    def test_relu_activation(self, tensor_reg, reg_a):
        """Test ReLU activation"""
        inst = ActivationInst(
            opcode="relu",
            input=reg_a,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = act.relu %a"

    def test_gelu_activation(self, tensor_reg, reg_a):
        """Test GELU activation"""
        inst = ActivationInst(
            opcode="gelu",
            input=reg_a,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = act.gelu %a"

    def test_softmax_activation(self, tensor_reg, reg_a):
        """Test softmax activation"""
        inst = ActivationInst(
            opcode="softmax",
            input=reg_a,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = act.softmax %a"

    def test_sigmoid_activation(self, tensor_reg, reg_a):
        """Test sigmoid activation"""
        inst = ActivationInst(
            opcode="sigmoid",
            input=reg_a,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = act.sigmoid %a"

    def test_tanh_activation(self, tensor_reg, reg_a):
        """Test tanh activation"""
        inst = ActivationInst(
            opcode="tanh",
            input=reg_a,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = act.tanh %a"

    def test_leaky_relu_activation(self, tensor_reg, reg_a):
        """Test leaky ReLU activation"""
        inst = ActivationInst(
            opcode="leaky_relu",
            input=reg_a,
            dest=tensor_reg,
            result=tensor_reg
        )
        assert str(inst) == "%tensor = act.leaky_relu %a"

    def test_activation_chain(self, tensor_reg):
        """Test chain of activations"""
        input_reg = Register()
        input_reg.name = "hidden"

        # Apply GELU
        gelu = ActivationInst(
            opcode="gelu",
            input=input_reg,
            dest=tensor_reg,
            result=tensor_reg
        )

        # Apply softmax
        softmax = ActivationInst(
            opcode="softmax",
            input=tensor_reg,
            dest=tensor_reg,
            result=tensor_reg
        )

        assert "act.gelu" in str(gelu)
        assert "act.softmax" in str(softmax)


# ============================================================================
# Type System Tests
# ============================================================================

class TestTypes:
    """Test NIR type system"""

    def test_primitive_types(self):
        """Test primitive type representation"""
        types = ["i8", "i16", "i32", "i64", "f16", "f32", "f64", "bool"]
        for t in types:
            prim = PrimitiveTypeNode(PrimitiveType(t))
            assert str(prim) == t

    def test_tensor_type_fixed(self):
        """Test tensor type with fixed dimensions"""
        elem = PrimitiveTypeNode(PrimitiveType.F32)
        tensor = TensorType(
            element_type=elem,
            dimensions=[3, 4, 5]
        )
        assert str(tensor) == "tensor<f32, [3, 4, 5]>"

    def test_tensor_type_dynamic(self):
        """Test tensor type with dynamic dimensions"""
        elem = PrimitiveTypeNode(PrimitiveType.I32)
        tensor = TensorType(
            element_type=elem,
            dimensions=["?", "?"]
        )
        assert str(tensor) == "tensor<i32, [?, ?]>"

    def test_function_type_no_params(self):
        """Test function type with no parameters"""
        ret = PrimitiveTypeNode(PrimitiveType.VOID)
        func = FunctionType(
            param_types=[],
            return_type=ret
        )
        assert "-> void" in str(func)

    def test_function_type_with_params(self):
        """Test function type with parameters"""
        p1 = PrimitiveTypeNode(PrimitiveType.I32)
        p2 = PrimitiveTypeNode(PrimitiveType.F32)
        ret = PrimitiveTypeNode(PrimitiveType.I32)

        func = FunctionType(
            param_types=[p1, p2],
            return_type=ret
        )
        assert "i32" in str(func)
        assert "f32" in str(func)


# ============================================================================
# Operand Tests
# ============================================================================

class TestOperands:
    """Test NIR operands"""

    def test_register_str(self, reg_a):
        """Test register string representation"""
        assert str(reg_a) == "%a"

    def test_global_symbol_str(self, global_func):
        """Test global symbol string representation"""
        assert str(global_func) == "@my_function"

    def test_literal_int_str(self, literal_int):
        """Test integer literal string representation"""
        assert str(literal_int) == "42"

    def test_literal_float_str(self, literal_float):
        """Test float literal string representation"""
        assert str(literal_float) == "3.14"

    def test_literal_string(self):
        """Test string literal"""
        lit = Literal()
        lit.value = "hello"
        assert str(lit) == '"hello"'

    def test_memory_ref_str(self, memory_ref):
        """Test memory reference string representation"""
        assert str(memory_ref) == "[%a]"


# ============================================================================
# Basic Block Tests
# ============================================================================

class TestBasicBlock:
    """Test basic block construction"""

    def test_empty_block(self):
        """Test empty basic block"""
        block = BasicBlock(label="entry", instructions=[])
        assert str(block) == "entry:"

    def test_block_with_single_instruction(self, reg_a):
        """Test block with single instruction"""
        inst = ReturnInst(value=reg_a)
        block = BasicBlock(label="entry", instructions=[inst])
        block_str = str(block)
        assert "entry:" in block_str
        assert "ret %a" in block_str

    def test_block_with_multiple_instructions(self, reg_result, reg_a, reg_b):
        """Test block with multiple instructions"""
        add = ArithmeticInst(
            opcode="add",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        ret = ReturnInst(value=reg_result)

        block = BasicBlock(
            label="compute",
            instructions=[add, ret]
        )

        block_str = str(block)
        assert "compute:" in block_str
        assert "add" in block_str
        assert "ret" in block_str

    def test_if_then_else_blocks(self, reg_result, reg_a, reg_b):
        """Test if-then-else block structure"""
        cond = Register()
        cond.name = "cond"

        # Entry block
        cmp_inst = ICmpInst(
            predicate="gt",
            operand1=reg_a,
            operand2=reg_b,
            dest=cond,
            result=cond
        )
        br = ConditionalBranchInst(
            condition=cond,
            true_target="then",
            false_target="else"
        )
        entry = BasicBlock(label="entry", instructions=[cmp_inst, br])

        # Then block
        add = ArithmeticInst(
            opcode="add",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        br_then = BranchInst(target="end")
        then_block = BasicBlock(label="then", instructions=[add, br_then])

        # Else block
        sub = ArithmeticInst(
            opcode="sub",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        br_else = BranchInst(target="end")
        else_block = BasicBlock(label="else", instructions=[sub, br_else])

        # End block
        ret = ReturnInst(value=reg_result)
        end_block = BasicBlock(label="end", instructions=[ret])

        assert "entry:" in str(entry)
        assert "then:" in str(then_block)
        assert "else:" in str(else_block)
        assert "end:" in str(end_block)


# ============================================================================
# Function Tests
# ============================================================================

class TestFunction:
    """Test function construction"""

    def test_empty_function(self):
        """Test empty function"""
        func = Function(
            name="empty",
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.VOID),
            blocks=[]
        )
        assert "define @empty" in str(func)

    def test_function_with_params(self, reg_a, reg_b):
        """Test function with parameters"""
        p1 = Parameter(
            type=PrimitiveTypeNode(PrimitiveType.I32),
            register=reg_a
        )
        p2 = Parameter(
            type=PrimitiveTypeNode(PrimitiveType.I32),
            register=reg_b
        )

        func = Function(
            name="add",
            parameters=[p1, p2],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[]
        )

        func_str = str(func)
        assert "define @add" in func_str
        assert "i32" in func_str

    def test_simple_function(self, reg_result, reg_a, reg_b):
        """Test simple function with body"""
        add = ArithmeticInst(
            opcode="add",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        ret = ReturnInst(value=reg_result)

        block = BasicBlock(label="entry", instructions=[add, ret])

        p1 = Parameter(
            type=PrimitiveTypeNode(PrimitiveType.I32),
            register=reg_a
        )
        p2 = Parameter(
            type=PrimitiveTypeNode(PrimitiveType.I32),
            register=reg_b
        )

        func = Function(
            name="add",
            parameters=[p1, p2],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[block]
        )

        func_str = str(func)
        assert "define @add" in func_str
        assert "entry:" in func_str
        assert "add" in func_str
        assert "ret" in func_str


# ============================================================================
# Module Tests
# ============================================================================

class TestModule:
    """Test NIR module construction"""

    def test_empty_module(self):
        """Test empty module"""
        module = NIRModule(functions=[])
        assert str(module) == ""

    def test_module_with_single_function(self, reg_result, reg_a):
        """Test module with single function"""
        ret = ReturnInst(value=reg_a)
        block = BasicBlock(label="entry", instructions=[ret])

        func = Function(
            name="identity",
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[block]
        )

        module = NIRModule(functions=[func])
        module_str = str(module)

        assert "define @identity" in module_str
        assert "entry:" in module_str

    def test_module_with_multiple_functions(self, reg_result, reg_a, reg_b):
        """Test module with multiple functions"""
        # First function: add
        add = ArithmeticInst(
            opcode="add",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        ret1 = ReturnInst(value=reg_result)
        block1 = BasicBlock(label="entry", instructions=[add, ret1])
        func1 = Function(
            name="add",
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[block1]
        )

        # Second function: sub
        sub = ArithmeticInst(
            opcode="sub",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        ret2 = ReturnInst(value=reg_result)
        block2 = BasicBlock(label="entry", instructions=[sub, ret2])
        func2 = Function(
            name="sub",
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[block2]
        )

        module = NIRModule(functions=[func1, func2])
        module_str = str(module)

        assert "define @add" in module_str
        assert "define @sub" in module_str

    def test_module_add_function(self, reg_result, reg_a, reg_b):
        """Test adding functions to module using add_function method"""
        # Create empty module
        module = NIRModule(functions=[])
        assert len(module.functions) == 0

        # Create first function
        add = ArithmeticInst(
            opcode="add",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        ret1 = ReturnInst(value=reg_result)
        block1 = BasicBlock(label="entry", instructions=[add, ret1])
        func1 = Function(
            name="add",
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[block1]
        )

        # Add function to module
        module.add_function(func1)
        assert len(module.functions) == 1
        assert module.get_function("add") is func1

        # Create and add second function
        mul = ArithmeticInst(
            opcode="mul",
            dest=reg_result,
            operand1=reg_a,
            operand2=reg_b,
            result=reg_result
        )
        ret2 = ReturnInst(value=reg_result)
        block2 = BasicBlock(label="entry", instructions=[mul, ret2])
        func2 = Function(
            name="mul",
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[block2]
        )

        module.add_function(func2)
        assert len(module.functions) == 2
        assert module.get_function("mul") is func2

        # Verify string representation
        module_str = str(module)
        assert "define @add" in module_str
        assert "define @mul" in module_str

    def test_module_get_function(self, reg_result, reg_a):
        """Test get_function method"""
        ret = ReturnInst(value=reg_a)
        block = BasicBlock(label="entry", instructions=[ret])
        func = Function(
            name="test_func",
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.I32),
            blocks=[block]
        )

        module = NIRModule(functions=[func])

        # Test getting existing function
        found = module.get_function("test_func")
        assert found is func

        # Test getting non-existent function
        not_found = module.get_function("nonexistent")
        assert not_found is None
