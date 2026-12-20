# -*- coding: utf-8 -*-
"""
NIR AST - Abstract Syntax Tree nodes for NIR

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from dataclasses import dataclass, field
from typing import Optional, Union, Any
from abc import ABC, abstractmethod
from enum import Enum

# =====================
# Type System
# =====================


class PrimitiveType(Enum):
    """Primitive NIR types"""

    VOID = "void"
    I8 = "i8"
    I16 = "i16"
    I32 = "i32"
    I64 = "i64"
    F16 = "f16"
    F32 = "f32"
    F64 = "f64"
    BOOL = "bool"


@dataclass
class NIRType:
    """Base class for NIR types"""

    pass


@dataclass
class PointerType(NIRType):
    """Pointer type: points to another type"""
    
    pointee_type: NIRType = field(default_factory=lambda: PrimitiveTypeNode())
    
    def __str__(self):
        return f"{self.pointee_type}*"


@dataclass
class PrimitiveTypeNode(NIRType):
    """Primitive type (i8, i32, f32, etc.)"""

    primitive: PrimitiveType = field(default=PrimitiveType.I32)

    def __str__(self):
        return self.primitive.value


@dataclass
class TensorType(NIRType):
    """Tensor type: tensor<ELEMENT_TYPE, [DIMS]>"""

    element_type: NIRType = field(default_factory=PrimitiveTypeNode)
    dimensions: list[Union[int, str]] = field(
        default_factory=list
    )  # int for concrete, '?' for dynamic

    def __str__(self):
        dims = ", ".join(str(d) if d != "?" else "?" for d in self.dimensions)
        return f"tensor<{self.element_type}, [{dims}]>"


@dataclass
class VectorType(NIRType):
    """SIMD vector type: vec<ELEMENT_TYPE, WIDTH>

    Represents a fixed-width SIMD vector in the type system.
    Unlike TensorType (abstract), VectorType maps directly to hardware registers:
      - vec<f32, 4>  → __m128  (SSE / NEON)
      - vec<f32, 8>  → __m256  (AVX2)
      - vec<f32, 16> → __m512  (AVX-512)
      - vec<f32, 0>  → dynamic (compiler kiest breedte)

    Element type moet een primitive zijn (f32, f64, i32, etc.)
    """

    element_type: NIRType = field(default_factory=PrimitiveTypeNode)
    width: int = 0  # 0 = DYNAMIC

    @property
    def total_bits(self) -> int:
        """Total bit width of this vector type."""
        prim = self.element_type
        if isinstance(prim, PrimitiveTypeNode):
            size_map = {
                PrimitiveType.F16: 16,
                PrimitiveType.F32: 32,
                PrimitiveType.F64: 64,
                PrimitiveType.I8: 8,
                PrimitiveType.I16: 16,
                PrimitiveType.I32: 32,
                PrimitiveType.I64: 64,
                PrimitiveType.BOOL: 8,
            }
            bits = size_map.get(prim.primitive, 64)
            return bits * self.width
        return 64 * self.width

    def __str__(self):
        return f"vec<{self.element_type}, {self.width}>"


@dataclass
class FunctionType(NIRType):
    """Function type: fn(PARAM_TYPES) -> RETURN_TYPE"""

    param_types: list[NIRType] = field(default_factory=list)
    return_type: Optional[NIRType] = None

    def __str__(self):
        params = ", ".join(str(p) for p in self.param_types)
        ret = f" -> {self.return_type}" if self.return_type else ""
        return f"fn({params}){ret}"


# =====================
# Struct Types
# =====================


@dataclass
class StructType(NIRType):
    """Struct type with field information for GEP support"""
    
    name: str = ""
    fields: list[tuple[str, NIRType, int]] = field(default_factory=list)  # (name, type, offset)
    
    def field_index(self, field_name: str) -> Optional[int]:
        """Get the index of a field by name"""
        for i, (fname, _, _) in enumerate(self.fields):
            if fname == field_name:
                return i
        return None
    
    def field_type(self, field_name: str) -> Optional[NIRType]:
        """Get the type of a field by name"""
        for fname, ftype, _ in self.fields:
            if fname == field_name:
                return ftype
        return None
    
    def field_offset(self, field_name: str) -> Optional[int]:
        """Get the byte offset of a field by name"""
        for fname, _, offset in self.fields:
            if fname == field_name:
                return offset
        return None
    
    def flattened_field_count(self) -> int:
        """Total field count with nested structs expanded to their constituent fields.
        In flat_i64 mode, a nested struct field takes N i64 slots (N = its field count).
        """
        count = 0
        for fname, ftype, _ in self.fields:
            if isinstance(ftype, StructType):
                count += ftype.flattened_field_count()
            else:
                count += 1
        return count
    
    def flattened_field_index(self, field_name: str) -> Optional[int]:
        """Get the GEP index for a field, expanding nested structs.
        
        In flat_i64 mode, LLVM struct types must have nested structs expanded:
        struct Foo { mangler: NameMangler(5 fields), output: StringBuffer(3 fields), count: i64 }
        becomes 5+3+1=9 i64 fields. So output.data is at index 5 (not 1).
        
        For dot-access on nested structs (ctx.output.data), the NIR converter
        handles this as a chained field access, so each level resolves independently.
        This method handles the SINGLE-LEVEL case: ctx.output -> index 5.
        """
        idx = 0
        for fname, ftype, _ in self.fields:
            if fname == field_name:
                return idx
            if isinstance(ftype, StructType):
                idx += ftype.flattened_field_count()
            else:
                idx += 1
        return None
    
    def __str__(self):
        field_strs = []
        for fname, ftype, _ in self.fields:
            field_strs.append(f"{fname}: {ftype}")
        return f"struct {self.name} {{ {', '.join(field_strs)} }}"


# =====================
# SIMD Vector Types
# =====================


class SIMDWidth(Enum):
    """SIMD vector widths"""

    X2 = 2  # 128-bit SSE/NEON half
    X4 = 4  # 128-bit SSE/NEON
    X8 = 8  # 256-bit AVX
    X16 = 16  # 512-bit AVX-512
    DYNAMIC = 0  # Compiler kiest breedte op basis van doelhardware


@dataclass
class SIMDType(NIRType):
    """SIMD vector type: simd<ELEMENT_TYPE, WIDTH>"""

    element_type: PrimitiveType = field(default=PrimitiveType.F32)
    width: SIMDWidth = field(default=SIMDWidth.X4)

    def __str__(self):
        return f"simd<{self.element_type.value}, {self.width.value}>"

    @property
    def total_bits(self) -> int:
        """Get total vector width in bits"""
        elem_sizes = {
            PrimitiveType.I8: 8,
            PrimitiveType.I16: 16,
            PrimitiveType.I32: 32,
            PrimitiveType.I64: 64,
            PrimitiveType.F16: 16,
            PrimitiveType.F32: 32,
            PrimitiveType.F64: 64,
            PrimitiveType.BOOL: 8,
        }
        return elem_sizes.get(self.element_type, 32) * self.width.value

    @property
    def llvm_type(self) -> str:
        """Get LLVM IR vector type string"""
        elem_map = {
            PrimitiveType.I8: "i8",
            PrimitiveType.I16: "i16",
            PrimitiveType.I32: "i32",
            PrimitiveType.I64: "i64",
            PrimitiveType.F16: "half",
            PrimitiveType.F32: "float",
            PrimitiveType.F64: "double",
            PrimitiveType.BOOL: "i1",
        }
        elem = elem_map.get(self.element_type, "float")
        return f"<{self.width.value} x {elem}>"


# Convenience type aliases for common SIMD types
@dataclass
class Float32x4(SIMDType):
    """4x f32 (128-bit SSE/NEON)"""

    element_type: PrimitiveType = field(default=PrimitiveType.F32, init=False)
    width: SIMDWidth = field(default=SIMDWidth.X4, init=False)


@dataclass
class Float32x8(SIMDType):
    """8x f32 (256-bit AVX)"""

    element_type: PrimitiveType = field(default=PrimitiveType.F32, init=False)
    width: SIMDWidth = field(default=SIMDWidth.X8, init=False)


@dataclass
class Float64x4(SIMDType):
    """4x f64 (256-bit AVX)"""

    element_type: PrimitiveType = field(default=PrimitiveType.F64, init=False)
    width: SIMDWidth = field(default=SIMDWidth.X4, init=False)


@dataclass
class Int32x4(SIMDType):
    """4x i32 (128-bit SSE/NEON)"""

    element_type: PrimitiveType = field(default=PrimitiveType.I32, init=False)
    width: SIMDWidth = field(default=SIMDWidth.X4, init=False)


@dataclass
class Int32x8(SIMDType):
    """8x i32 (256-bit AVX2)"""

    element_type: PrimitiveType = field(default=PrimitiveType.I32, init=False)
    width: SIMDWidth = field(default=SIMDWidth.X8, init=False)


@dataclass
class Int8x16(SIMDType):
    """16x i8 (128-bit for byte operations)"""

    element_type: PrimitiveType = field(default=PrimitiveType.I8, init=False)
    width: SIMDWidth = field(default=SIMDWidth.X16, init=False)


# =====================
# Values and Operands
# =====================


@dataclass
class NIROperand:
    """Base class for NIR operands"""

    type: Optional[NIRType] = None


@dataclass
class Register(NIROperand):
    """Register operand: %name"""

    name: str = ""
    # type inherited from NIROperand with default None

    def __str__(self):
        return f"%{self.name}"


@dataclass
class GlobalSymbol(NIROperand):
    """Global symbol: @name"""

    name: str = ""
    # type inherited from NIROperand with default None

    def __str__(self):
        return f"@{self.name}"


@dataclass
class Literal(NIROperand):
    """Literal value (integer, float, string, bool)"""

    value: Any = None
    # type inherited from NIROperand with default None

    def __str__(self):
        if isinstance(self.value, str):
            return f'"{self.value}"'
        return str(self.value)


@dataclass
class MemoryRef(NIROperand):
    """Memory reference: [operand]"""

    address: Optional[NIROperand] = None
    # type inherited from NIROperand with default None
    # When True, this MemoryRef represents an address-of (&) expression.
    # The ADDRESS itself should be passed to functions, not the loaded VALUE.
    is_addr_of: bool = False

    def __str__(self):
        return f"[{self.address}]"


@dataclass
class CastExpr(NIROperand):
    """Type cast expression: expr as TargetType"""
    expr: NIROperand = field(default_factory=Register)  # The expression to cast
    target_type: NIRType = field(default_factory=PrimitiveTypeNode)  # Target type
    cast_kind: str = "bitcast"  # bitcast, inttoptr, ptrtoint, extend, truncate
    
    def __str__(self):
        return f"{self.expr} as {self.target_type}"


@dataclass
class DimensionList:
    """Dimension list for tensors: [3, 4] or [?, ?]"""

    dimensions: list[Union[int, str]] = field(default_factory=list)

    def __str__(self):
        return "[" + ", ".join(str(d) for d in self.dimensions) + "]"


# =====================
# Instructions
# =====================


@dataclass
class NIRInstruction(ABC):
    """Base class for all NIR instructions"""

    result: Optional[Register] = None
    line: int = 0

    @abstractmethod
    def __str__(self) -> str:
        pass


@dataclass
class ArithmeticInst(NIRInstruction):
    """Arithmetic instruction: add, sub, mul, div"""

    opcode: str = "add"  # 'add', 'sub', 'mul', 'div'
    dest: Register = field(default_factory=Register)
    operand1: NIROperand = field(default_factory=Register)
    operand2: NIROperand = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = {self.opcode} {self.operand1}, {self.operand2}"


@dataclass
class LoadInst(NIRInstruction):
    """Load from memory: load %r1, [%r2]"""

    dest: Register = field(default_factory=Register)
    address: MemoryRef = field(default_factory=MemoryRef)

    def __str__(self):
        return f"{self.dest} = load {self.address}"


@dataclass
class StoreInst(NIRInstruction):
    """Store to memory: store [%r1], %r2"""

    address: MemoryRef = field(default_factory=MemoryRef)
    value: NIROperand = field(default_factory=Register)

    def __str__(self):
        return f"store {self.address}, {self.value}"


@dataclass
class AllocInst(NIRInstruction):
    """Allocate memory: alloc %r1, 1024"""

    dest: Register = field(default_factory=Register)
    size: Literal = field(default_factory=Literal)
    alloc_type: Optional[NIRType] = None  # Type being allocated (for structs)

    def __str__(self):
        return f"{self.dest} = alloc {self.size}"


@dataclass
class BranchInst(NIRInstruction):
    """Unconditional branch: br label"""

    target: str = ""  # label name

    def __str__(self):
        return f"br {self.target}"


@dataclass
class ConditionalBranchInst(NIRInstruction):
    """Conditional branch: br.cond %cond, label1, label2"""

    condition: NIROperand = field(default_factory=Register)
    true_target: str = ""
    false_target: str = ""

    def __str__(self):
        return f"br.cond {self.condition}, {self.true_target}, {self.false_target}"


@dataclass
class ReturnInst(NIRInstruction):
    """Return from function: ret %value"""

    value: Optional[NIROperand] = None

    def __str__(self):
        if self.value:
            return f"ret {self.value}"
        return "ret"


@dataclass
class CallInst(NIRInstruction):
    """Function call: call %r1, @func(%arg1, %arg2)
    
    For indirect calls (function pointers), function is a Register instead of GlobalSymbol.
    """

    dest: Optional[Register] = None
    function: Any = field(default_factory=GlobalSymbol)  # GlobalSymbol (direct) or Register (indirect)
    arguments: list[NIROperand] = field(default_factory=list)
    is_indirect: bool = False  # True when calling through a function pointer
    result_type: Optional[NIRType] = None  # Fase E: typed result for alloc() etc.

    def __str__(self):
        args = ", ".join(str(a) for a in self.arguments)
        if self.dest:
            return f"{self.dest} = call {self.function}({args})"
        return f"call {self.function}({args})"


@dataclass
class ICmpInst(NIRInstruction):
    """Integer comparison: icmp.gt %x, 0"""

    predicate: str = "eq"  # 'eq', 'ne', 'gt', 'ge', 'lt', 'le'
    operand1: NIROperand = field(default_factory=Register)
    operand2: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = icmp.{self.predicate} {self.operand1}, {self.operand2}"


@dataclass
class GEPInst(NIRInstruction):
    """GetElementPtr: compute address of struct field or array element
    
    Used for struct field access: obj.field → gep %obj, 0, field_index
    Used for array indexing: arr[i] → gep %arr, 0, i
    Used for pointer arithmetic: ptr + n → gep ptr, n (no_load=True, result is address)
    
    LLVM IR: %ptr = getelementptr %StructType, %StructType* %base, i32 0, i32 field_idx
    """
    dest: Register = field(default_factory=Register)
    base_ptr: NIROperand = field(default_factory=Register)
    source_type: NIRType = field(default_factory=lambda: PrimitiveTypeNode(PrimitiveType.I64))
    indices: list[NIROperand] = field(default_factory=list)
    no_load: bool = False  # If True, skip auto-load (pointer arithmetic — result is address, not value)
    # internal-ref (F5): container-subscript GEP (arr[i] op [len][cap][data]-
    # layout) - kandidaat voor bounds-check-emissie achter NC_BOUNDS=1.
    bounds_check: bool = False
    
    def __str__(self):
        idx_str = ", ".join(str(i) for i in self.indices)
        return f"{self.dest} = gep {self.source_type}, {self.base_ptr}, {idx_str}"


@dataclass
class BitcastInst(NIRInstruction):
    """Bitcast: reinterpret cast between types (no data conversion)
    
    Used for pointer type casting: ptr as *i32 → bitcast i64* %ptr to i32*
    Used for type punning: reinterpret bits without changing data
    
    LLVM IR: %result = bitcast <src_type> <value> to <dst_type>
    
    IMPORTANT: Bitcast only works on:
    - Pointer to pointer
    - Integer to pointer (same size)
    - Pointer to integer (same size)
    - Vector to vector (same size)
    - Does NOT work between different sized types
    
    For sized conversions (i32 to i64), use zext/sext/trunc instead.
    """
    dest: Register = field(default_factory=Register)
    value: NIROperand = field(default_factory=Register)
    src_type: NIRType = field(default_factory=lambda: PointerType())
    dst_type: NIRType = field(default_factory=lambda: PointerType())
    
    def __str__(self):
        return f"{self.dest} = bitcast {self.src_type} {self.value} to {self.dst_type}"


@dataclass
class SelectInst(NIRInstruction):
    """Branchless select: %result = select %cond, %true_val, %false_val
    
    This is used for branchless conditional moves, which are faster
    than conditional branches for simple value selection.
    
    LLVM IR: %result = select i1 %cond, i32 %true_val, i32 %false_val
    """
    condition: NIROperand = field(default_factory=Register)
    true_value: NIROperand = field(default_factory=Register)
    false_value: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=Register)
    type_obj: NIRType = field(default_factory=lambda: PrimitiveTypeNode(PrimitiveType.I32))

    def __str__(self):
        return f"{self.dest} = select {self.condition}, {self.true_value}, {self.false_value}"


# =====================
# Tensor Instructions
# =====================


@dataclass
class TensorNewInst(NIRInstruction):
    """Create new tensor: tensor.new %r1, [3, 4]"""

    dest: Register = field(default_factory=Register)
    dimensions: DimensionList = field(default_factory=DimensionList)

    def __str__(self):
        return f"{self.dest} = tensor.new {self.dimensions}"


@dataclass
class TensorMatmulInst(NIRInstruction):
    """Matrix multiplication: tensor.matmul %r1, %r2, %r3"""

    dest: Register = field(default_factory=Register)
    operand1: NIROperand = field(default_factory=Register)
    operand2: NIROperand = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = tensor.matmul {self.operand1}, {self.operand2}"


@dataclass
class TensorReluInst(NIRInstruction):
    """ReLU activation: tensor.relu %r1, %r2"""

    dest: Register = field(default_factory=Register)
    operand: NIROperand = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = tensor.relu {self.operand}"


# =====================
# AI Instructions
# =====================


@dataclass
class AttentionScaledDotInst(NIRInstruction):
    """Scaled dot attention: attn.scaled_dot %q, %k, %v, %out"""

    query: NIROperand = field(default_factory=Register)
    key: NIROperand = field(default_factory=Register)
    value: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = attn.scaled_dot {self.query}, {self.key}, {self.value}"


@dataclass
class AttentionMultiHeadInst(NIRInstruction):
    """Multi-head attention: attn.multi_head %q, %k, %v, %heads, %out"""

    query: NIROperand = field(default_factory=Register)
    key: NIROperand = field(default_factory=Register)
    value: NIROperand = field(default_factory=Register)
    num_heads: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = attn.multi_head {self.query}, {self.key}, {self.value}, {self.num_heads}"


@dataclass
class NormLayerInst(NIRInstruction):
    """Layer normalization: norm.layer %x, gamma, beta, %out"""

    input: NIROperand = field(default_factory=Register)
    gamma: NIROperand = field(default_factory=Register)
    beta: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = norm.layer {self.input}, {self.gamma}, {self.beta}"


@dataclass
class NormBatchInst(NIRInstruction):
    """Batch normalization: norm.batch %x, gamma, beta, %out"""

    input: NIROperand = field(default_factory=Register)
    gamma: NIROperand = field(default_factory=Register)
    beta: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = norm.batch {self.input}, {self.gamma}, {self.beta}"


@dataclass
class ActivationInst(NIRInstruction):
    """Activation function: act.relu, act.gelu, act.softmax"""

    opcode: str = "relu"
    input: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.dest} = act.{self.opcode} {self.input}"


# =====================
# SIMD Vector Instructions
# =====================


@dataclass
class SIMDLoadInst(NIRInstruction):
    """Load SIMD vector from memory: simd.load %vec, %ptr, align"""

    dest: Register = field(default_factory=Register)
    address: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())
    alignment: int = 16  # 16 for SSE/NEON, 32 for AVX, 64 for AVX-512

    def __str__(self):
        return f"{self.dest} = simd.load {self.address}, align={self.alignment}"


@dataclass
class SIMDStoreInst(NIRInstruction):
    """Store SIMD vector to memory: simd.store %ptr, %vec, align"""

    address: NIROperand = field(default_factory=Register)
    value: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())
    alignment: int = 16

    def __str__(self):
        return f"simd.store {self.address}, {self.value}, align={self.alignment}"


@dataclass
class SIMDArithmeticInst(NIRInstruction):
    """SIMD arithmetic: simd.add, simd.sub, simd.mul, simd.div"""

    opcode: str = "add"  # 'add', 'sub', 'mul', 'div'
    dest: Register = field(default_factory=Register)
    operand1: NIROperand = field(default_factory=Register)
    operand2: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.{self.opcode} {self.operand1}, {self.operand2}"


@dataclass
class SIMDFMAInst(NIRInstruction):
    """SIMD fused multiply-add: simd.fma %a, %b, %c (a * b + c)"""

    dest: Register = field(default_factory=Register)
    multiplicand1: NIROperand = field(default_factory=Register)
    multiplicand2: NIROperand = field(default_factory=Register)
    addend: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.fma {self.multiplicand1}, {self.multiplicand2}, {self.addend}"


@dataclass
class SIMDSqrtInst(NIRInstruction):
    """SIMD square root: simd.sqrt %vec"""

    dest: Register = field(default_factory=Register)
    operand: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.sqrt {self.operand}"


@dataclass
class SIMDMinMaxInst(NIRInstruction):
    """SIMD min/max: simd.min, simd.max"""

    opcode: str = "min"  # 'min' or 'max'
    dest: Register = field(default_factory=Register)
    operand1: NIROperand = field(default_factory=Register)
    operand2: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.{self.opcode} {self.operand1}, {self.operand2}"


@dataclass
class SIMDCompareInst(NIRInstruction):
    """SIMD comparison: simd.cmp.gt, simd.cmp.eq, etc. Returns mask vector"""

    predicate: str = "eq"  # 'eq', 'ne', 'gt', 'ge', 'lt', 'le'
    dest: Register = field(default_factory=Register)
    operand1: NIROperand = field(default_factory=Register)
    operand2: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.cmp.{self.predicate} {self.operand1}, {self.operand2}"


@dataclass
class SIMDReduceInst(NIRInstruction):
    """SIMD reduction: simd.reduce.add, simd.reduce.max, etc."""

    opcode: str = "add"  # 'add', 'mul', 'min', 'max', 'and', 'or'
    dest: Register = field(default_factory=Register)  # Scalar result
    operand: NIROperand = field(default_factory=Register)  # Vector input
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.reduce.{self.opcode} {self.operand}"


@dataclass
class SIMDSwizzleInst(NIRInstruction):
    """SIMD lane swizzle/shuffle: simd.swizzle %vec, [3, 2, 1, 0]"""

    dest: Register = field(default_factory=Register)
    operand: NIROperand = field(default_factory=Register)
    indices: list[int] = field(default_factory=list)  # Lane indices
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        indices_str = ", ".join(str(i) for i in self.indices)
        return f"{self.dest} = simd.swizzle {self.operand}, [{indices_str}]"


@dataclass
class SIMDBroadcastInst(NIRInstruction):
    """Broadcast scalar to all lanes: simd.broadcast %scalar"""

    dest: Register = field(default_factory=Register)
    scalar: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.broadcast {self.scalar}"


@dataclass
class SIMDExtractInst(NIRInstruction):
    """Extract scalar from lane: simd.extract %vec, lane=0"""

    dest: Register = field(default_factory=Register)  # Scalar result
    operand: NIROperand = field(default_factory=Register)  # Vector input
    lane: int = 0  # Lane index
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.extract {self.operand}, lane={self.lane}"


@dataclass
class SIMDInsertInst(NIRInstruction):
    """Insert scalar into lane: simd.insert %vec, %scalar, lane=0"""

    dest: Register = field(default_factory=Register)
    operand: NIROperand = field(default_factory=Register)  # Vector
    value: NIROperand = field(default_factory=Register)  # Scalar to insert
    lane: int = 0
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.insert {self.operand}, {self.value}, lane={self.lane}"


@dataclass
class SIMDMaskedLoadInst(NIRInstruction):
    """Masked SIMD load: simd.masked.load %vec, %ptr, %mask"""

    dest: Register = field(default_factory=Register)
    address: NIROperand = field(default_factory=Register)
    mask: NIROperand = field(default_factory=Register)  # Boolean mask vector
    passthrough: Optional[NIROperand] = None  # Value for masked lanes
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())
    alignment: int = 16

    def __str__(self):
        pt = f", passthrough={self.passthrough}" if self.passthrough else ""
        return f"{self.dest} = simd.masked.load {self.address}, {self.mask}{pt}"


@dataclass
class SIMDMaskedStoreInst(NIRInstruction):
    """Masked SIMD store: simd.masked.store %ptr, %vec, %mask"""

    address: NIROperand = field(default_factory=Register)
    value: NIROperand = field(default_factory=Register)
    mask: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())
    alignment: int = 16

    def __str__(self):
        return f"simd.masked.store {self.address}, {self.value}, {self.mask}"


@dataclass
class SIMDBlendInst(NIRInstruction):
    """Blend vectors based on mask: simd.blend %a, %b, %mask"""

    dest: Register = field(default_factory=Register)
    operand1: NIROperand = field(default_factory=Register)  # Selected where mask=0
    operand2: NIROperand = field(default_factory=Register)  # Selected where mask=1
    mask: NIROperand = field(default_factory=Register)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        return f"{self.dest} = simd.blend {self.operand1}, {self.operand2}, {self.mask}"


@dataclass
class SIMDGatherInst(NIRInstruction):
    """SIMD gather from scattered memory: simd.gather %base, %indices"""

    dest: Register = field(default_factory=Register)
    base: NIROperand = field(default_factory=Register)  # Base pointer
    indices: NIROperand = field(default_factory=Register)  # Vector of offsets
    mask: Optional[NIROperand] = None  # Optional mask
    scale: int = 4  # Scale factor (1, 2, 4, 8)
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        mask_str = f", {self.mask}" if self.mask else ""
        return (
            f"{self.dest} = simd.gather {self.base}, {self.indices}, scale={self.scale}{mask_str}"
        )


@dataclass
class SIMDScatterInst(NIRInstruction):
    """SIMD scatter to scattered memory: simd.scatter %base, %indices, %values"""

    base: NIROperand = field(default_factory=Register)
    indices: NIROperand = field(default_factory=Register)
    values: NIROperand = field(default_factory=Register)
    mask: Optional[NIROperand] = None
    scale: int = 4
    vector_type: SIMDType = field(default_factory=lambda: SIMDType())

    def __str__(self):
        mask_str = f", {self.mask}" if self.mask else ""
        return (
            f"simd.scatter {self.base}, {self.indices}, {self.values}, scale={self.scale}{mask_str}"
        )


# =====================
# Matrix / Tile Instructions (Fase 1.2)
# =====================


@dataclass
class MatrixLoadInst(NIRInstruction):
    """Laad een M x N tile uit geheugen.
    Backend vertaalt naar:
      - AVX-512: meerdere _mm512_loadu_ps
      - AMX: tile load
      - GPU: shared memory load
    """

    base_addr: NIROperand = field(default_factory=Register)
    stride: NIROperand = field(default_factory=Register)  # row stride in bytes
    rows: int = 0
    cols: int = 0
    element_type: PrimitiveType = field(default=PrimitiveType.F32)
    dest: Register = field(default_factory=lambda: Register(name="%tile"))

    def __str__(self):
        return (
            f"matrix.load {self.dest} = [{self.base_addr}, stride={self.stride}, "
            f"{self.rows}x{self.cols} {self.element_type.value}]"
        )


@dataclass
class MatrixStoreInst(NIRInstruction):
    """Sla een M x N tile naar geheugen."""

    src: Register = field(default_factory=lambda: Register(name="%tile"))
    base_addr: NIROperand = field(default_factory=Register)
    stride: NIROperand = field(default_factory=Register)
    rows: int = 0
    cols: int = 0
    element_type: PrimitiveType = field(default=PrimitiveType.F32)

    def __str__(self):
        return (
            f"matrix.store [{self.base_addr}, stride={self.stride}, "
            f"{self.rows}x{self.cols}] = {self.src}"
        )


@dataclass
class MatrixMultiplyInst2(NIRInstruction):
    """Matrix multiply: C += A x B
    A: M x K, B: K x N, C: M x N
    Backend vertaalt naar:
      - AVX-512: blocked FMA loop met broadcast
      - AMX: TDPBSSD tile multiply
      - GPU: tensor core / thread block
    """

    matrix_a: NIROperand = field(default_factory=Register)
    matrix_b: NIROperand = field(default_factory=Register)
    matrix_c: NIROperand = field(default_factory=Register)  # accumulator
    m_dim: NIROperand = field(default_factory=Register)
    k_dim: NIROperand = field(default_factory=Register)
    n_dim: NIROperand = field(default_factory=Register)
    a_transpose: bool = False
    b_transpose: bool = False
    element_type: PrimitiveType = field(default=PrimitiveType.F32)

    def __str__(self):
        at = ".T" if self.a_transpose else ""
        bt = ".T" if self.b_transpose else ""
        return (
            f"matrix.mul {self.matrix_c}{at} += {self.matrix_a}{at} x {self.matrix_b}{bt} "
            f"[{self.m_dim} x {self.k_dim} x {self.n_dim}]"
        )


@dataclass
class MatrixTransposeInst2(NIRInstruction):
    """Transponeer een matrix tile."""

    src: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=lambda: Register(name="%tile_t"))
    rows: int = 0
    cols: int = 0
    element_type: PrimitiveType = field(default=PrimitiveType.F32)

    def __str__(self):
        return f"matrix.transpose {self.dest} = {self.src} [{self.rows}x{self.cols}]"


# =====================
# Cache Hint Instructions (Fase 1.2)
# =====================


@dataclass
class PrefetchInst(NIRInstruction):
    """Prefetch hint: laad data in cache voordat het nodig is.
    Wordt vertaald naar:
      - C: __builtin_prefetch(addr, rw, level)
      - LLVM: @llvm.prefetch
    """

    addr: NIROperand = field(default_factory=Register)
    level: int = 1  # L1, L2, or L3
    mode: str = "read"  # "read" or "write"

    def __str__(self):
        rw = "1" if self.mode == "write" else "0"
        return f"prefetch {self.addr}, level=L{self.level}, mode={self.mode}"


@dataclass
class CacheHintInst(NIRInstruction):
    """Non-temporal store hint: data niet in cache houden.
    Voor streaming workloads die data slechts eenmaal lezen.
    """

    addr: NIROperand = field(default_factory=Register)
    streaming: bool = True

    def __str__(self):
        return f"cache_hint {self.addr}, streaming={'true' if self.streaming else 'false'}"


# =====================
# GPU Instructions (compiler-interne instructies)
# =====================


@dataclass
class GPUKernelBoundaryInst(NIRInstruction):
    """Markeert begin/einde van een GPU kernel.
    Alleen gegenereerd door compiler — programmeur schrijft dit nooit."""

    kernel_name: str = ""
    grid_dims: tuple = (1, 1, 1)
    block_dims: tuple = (256, 1, 1)
    shared_mem_bytes: int = 0

    def __str__(self):
        return (
            f"gpu.kernel {self.kernel_name} "
            f"grid={self.grid_dims} block={self.block_dims} "
            f"shared={self.shared_mem_bytes}B"
        )


@dataclass
class SharedMemoryLoadInst(NIRInstruction):
    """Laad uit GPU shared memory (workgroup memory).
    Alleen gegenereerd door GPU backend."""

    addr: NIROperand = field(default_factory=Register)
    dest: Register = field(default_factory=lambda: Register(name="%sreg"))
    element_type: PrimitiveType = field(default=PrimitiveType.F32)
    sync: bool = True  # barrier needed?

    def __str__(self):
        s = ", sync" if self.sync else ""
        return f"gpu.shared.load {self.dest} = [{self.addr}]{s}"


@dataclass
class SharedMemoryStoreInst(NIRInstruction):
    """Sla op in GPU shared memory."""

    src: Register = field(default_factory=lambda: Register(name="%sreg"))
    addr: NIROperand = field(default_factory=Register)
    element_type: PrimitiveType = field(default=PrimitiveType.F32)
    sync: bool = True

    def __str__(self):
        s = ", sync" if self.sync else ""
        return f"gpu.shared.store [{self.addr}] = {self.src}{s}"


# =====================
# Basic Block
# =====================


@dataclass
class BasicBlock:
    """Basic block with label and instructions.

    metadata: optional dict for passing info from NIR converter to C codegen.
    Used by OPT-005 (OpenMP): marks rc_check/rc_body/rc_update/rc_exit blocks
    with loop_var, start, stop, step, loop_id, and parallel flag.
    """

    label: str = ""
    instructions: list[NIRInstruction] = field(default_factory=list)
    metadata: dict = field(default_factory=dict)

    def __str__(self):
        lines = [f"{self.label}:"]
        for inst in self.instructions:
            lines.append(f"  {inst}")
        return "\n".join(lines)


# =====================
# Function Definition
# =====================


@dataclass
class Parameter:
    """Function parameter with type"""

    type: NIRType = field(default_factory=PrimitiveTypeNode)
    register: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.type} {self.register}"


@dataclass
class Function:
    """NIR function definition"""

    name: str = ""
    parameters: list[Parameter] = field(default_factory=list)
    return_type: Optional[NIRType] = None
    blocks: list[BasicBlock] = field(default_factory=list)
    is_string_return: bool = False  # True if function returns str (i64 pointer to C string)
    is_pub: bool = False  # internal-ref: pub visibility (fase 1)
    is_crate: bool = False  # internal-ref: pub(crate) — publiek binnen crate, verborgen voor gebruikerscode

    def __str__(self):
        params = ", ".join(str(p) for p in self.parameters)
        ret = f" -> {self.return_type}" if self.return_type else ""
        header = f"define @{self.name}({params}){ret} {{"

        lines = [header]
        for block in self.blocks:
            for line in str(block).split("\n"):
                lines.append(f"  {line}")
        lines.append("}")
        return "\n".join(lines)


# =====================
# Null Pointer Instructions
# =====================


@dataclass
class OptionalType(NIRType):
    """Optional type: ?T - either T or null"""
    inner_type: NIRType = field(default_factory=lambda: PrimitiveTypeNode(PrimitiveType.I64))

    def __str__(self):
        return f"?{self.inner_type}"


@dataclass
class NullPtrInst(NIRInstruction):
    """Null pointer literal: null
    
    LLVM IR: store i64* null, i64** %ptr
    """
    result: Register = field(default_factory=Register)

    def __str__(self):
        return f"{self.result} = null"

    @property
    def dest(self):
        return self.result


@dataclass
class IsNullInst(NIRInstruction):
    """Null check: is_null(ptr)
    
    LLVM IR: %is_null = icmp eq i64* %ptr, null
    """
    result: Register = field(default_factory=Register)
    operand: NIROperand = field(default_factory=Register)

    def __str__(self):
        return f"{self.result} = is_null {self.operand}"

    @property
    def dest(self):
        return self.result


@dataclass
class NullCoalescingInst(NIRInstruction):
    """Null coalescing: a ?? b
    
    If a is not null, return a. Otherwise return b.
    LLVM IR: %is_null = icmp eq %a, null
             %result = select i1 %is_null, %b, %a
    """
    result: Register = field(default_factory=Register)
    nullable: NIROperand = field(default_factory=Register)
    default: NIROperand = field(default_factory=Literal)

    def __str__(self):
        return f"{self.result} = {self.nullable} ?? {self.default}"

    @property
    def dest(self):
        return self.result


# =====================
# Module
# =====================


@dataclass
@dataclass
class TraitMethod:
    """A method signature in a trait definition"""
    name: str
    params: list  # list of param info dicts [{name, type}]
    return_type: Optional[str] = None
    has_default: bool = False  # True if trait provides default implementation

@dataclass
class TraitDef:
    """Trait definition: trait Name { fn method1(...); fn method2(...); }"""
    name: str
    methods: list[TraitMethod] = field(default_factory=list)
    super_traits: list[str] = field(default_factory=list)

@dataclass
class TraitImplInfo:
    """Records that TypeName implements TraitName with these mangled method names"""
    trait_name: str
    target_type: str
    method_map: dict[str, str] = field(default_factory=dict)  # method_name -> mangled_name

@dataclass
class NIRModule:
    """Top-level NIR module containing functions and struct definitions"""

    functions: list[Function] = field(default_factory=list)
    structs: list[StructType] = field(default_factory=list)
    extern_functions: list[dict] = field(default_factory=list)  # [{name, params, return_type}]
    global_constants: dict[str, int] = field(default_factory=dict)  # {name: value} - immutable
    global_variables: dict[str, tuple[str, any]] = field(default_factory=dict)  # {name: (type, initial_value)} - mutable
    float_globals: dict[str, str] = field(default_factory=dict)  # internal-ref: {name: 'f64'} - top-level float lets
    float_array_params: dict[str, set] = field(default_factory=dict)  # internal-ref: {func_name: {param names met [float]/[f64]/[f32] elementtype}}
    trait_defs: list[TraitDef] = field(default_factory=list)
    trait_impls: list[TraitImplInfo] = field(default_factory=list)
    # internal-ref: fn-namen met pub(crate)-scope. Publiek binnen de crate
    # (stdlib/module-tree: alle use/include-modules + main), verborgen voor
    # gebruikerscode: in separate-compilation (dylib/obj) krijgt het symbool
    # hidden visibility; in de use-route is een call uit main (niet-crate)
    # een compile-fout. Beheerd door de converter (registreer) + cli (fill).
    crate_exports: set[str] = field(default_factory=set)

    def __str__(self):
        parts = []
        if self.structs:
            parts.append("\n".join(str(s) for s in self.structs))
        parts.append("\n\n".join(str(f) for f in self.functions))
        return "\n\n".join(parts)

    def add_function(self, func: Function):
        self.functions.append(func)
    
    def add_extern_function(self, name: str, params: list, return_type: str):
        """Register an external function declaration"""
        self.extern_functions.append({
            'name': name,
            'params': params,
            'return_type': return_type
        })

    def add_struct(self, struct: StructType):
        self.structs.append(struct)

    def get_function(self, name: str) -> Optional[Function]:
        for func in self.functions:
            if func.name == name:
                return func
        return None

    def get_struct(self, name: str) -> Optional[StructType]:
        for struct in self.structs:
            if struct.name == name:
                return struct
        return None
