# -*- coding: utf-8 -*-
"""
.nc to NIR Converter

Converts NoodleCore .nc AST (from parser_new.py) to NIR (Noodle Intermediate Representation)
for LLVM compilation to native code.

Project: NoodleCore
Author: JARVIS + Michael van Erp
Created: 2026-02-26
Copyright: (c) 2026 Michael van Erp. All rights reserved.

Usage:
    from noodlecore.nir.nc_to_nir import NCToNIRConverter
    from noodle_lang.parser_new import parse
    
    # Parse .nc file
    ast = parse(source_code)
    
    # Convert to NIR
    converter = NCToNIRConverter()
    nir_module = converter.convert(ast)
    
    # Generate NIR source
    nir_source = nir_module.to_nir()
"""

from dataclasses import dataclass, field
from typing import Any, Optional, List, Dict
import re as _re_module  # internal-ref: include-marker parsing in build_line_file_map

# Import NIR AST types
from .ast import (
    NIRModule,
    Function as NIRFunction,
    Parameter,
    BasicBlock,
    NIRInstruction,
    ArithmeticInst,
    LoadInst,
    StoreInst,
    AllocInst,
    BranchInst,
    ConditionalBranchInst,
    ReturnInst,
    CallInst,
    ICmpInst,
    GEPInst,
    BitcastInst,
    Register,
    GlobalSymbol,
    Literal,
    MemoryRef,
    NIRType,
    NIROperand,
    PrimitiveType,
    PrimitiveTypeNode,
    PointerType,
    StructType,
    # Null pointer instructions
    OptionalType,
    NullPtrInst,
    IsNullInst,
    NullCoalescingInst,
)

# Import StructRegistry
from .types import StructRegistry

# SELFHOST-364 FIX: Global temp counter that does NOT reset between converter
# instantiations. When build_self_hosted.py creates a new NCToNIRConverter per
# .nc file, the old per-instance temp_counter reset to 0, causing temp register
# names (t1, t2, ...) to collide across modules. All modules are concatenated
# into one C file, so GCC sees duplicate names, and the fixpoint loop then
# corrupts valid code by replacing "undeclared" temps with 0.
_global_temp_counter = 0
_global_block_counter = 0

# Import .nc AST types (from parser_new.py)
# These will be passed as generic nodes initially


@dataclass
class LoopContext:
    """Context for break/continue inside loops"""
    continue_target: str  # Label for continue (loop condition or update)
    break_target: str     # Label for break (exit block)


@dataclass
class ConversionContext:
    """Tracks state during .nc → NIR conversion"""
    current_function: Optional[str] = None
    current_block: Optional[str] = None
    variables: Dict[str, NIRType] = field(default_factory=dict)  # unique_name → type
    string_vars: set = field(default_factory=set)  # names of string-typed variables
    float_vars: set = field(default_factory=set)   # names of f64-typed variables
    block_counter: int = 0
    temp_counter: int = 0
    loop_stack: List[LoopContext] = field(default_factory=list)  # Stack for nested loops
    # CRITICAL: Maps original variable name (as written in .nc source) to the
    # *latest* unique NIR name. When multiple `let x = ...` exist in the same
    # function (e.g. in different if-branches), each gets a unique alloca
    # (node, node1, node2, ...). This mapping ensures `return x` or any
    # identifier reference resolves to the MOST RECENT binding, not the first.
    original_to_unique: Dict[str, str] = field(default_factory=dict)
    # internal-ref: struct name → StructType, shared across modules in a link unit
    struct_types: dict = field(default_factory=dict)
    
    def new_temp(self, prefix: str = "t") -> Register:
        """Generate a new temporary register
        
        IMPORTANT: Avoids conflicts with existing variable names.
        SELFHOST-364: Uses global counter so temps are unique across all modules.
        """
        global _global_temp_counter
        _global_temp_counter += 1
        self.temp_counter = _global_temp_counter
        base_name = f"{prefix}_{_global_temp_counter}"
        
        # Check if this name conflicts with an existing variable
        # If so, add suffix until we find a unique name
        if hasattr(self, 'variables') and base_name in self.variables:
            suffix = 0
            while f"{base_name}_{suffix}" in self.variables:
                suffix += 1
            base_name = f"{base_name}_{suffix}"
        
        return Register(name=base_name)
    
    def new_block(self, prefix: str = "block") -> str:
        """Generate a new block label. SELFHOST-364: global counter."""
        global _global_block_counter
        _global_block_counter += 1
        self.block_counter = _global_block_counter
        return f"{prefix}{_global_block_counter}"
    
    def push_loop(self, continue_target: str, break_target: str) -> None:
        """Push a new loop context onto the stack"""
        self.loop_stack.append(LoopContext(continue_target, break_target))
    
    def pop_loop(self) -> Optional[LoopContext]:
        """Pop the current loop context"""
        if self.loop_stack:
            return self.loop_stack.pop()
        return None
    
    @property
    def current_loop(self) -> Optional[LoopContext]:
        """Get the current innermost loop context"""
        return self.loop_stack[-1] if self.loop_stack else None


class _InitLiteral:
    """internal-ref: constant-gefolden global-initializer (unary-minus). Draagt
    alleen .value zodat de bestaande const-detectie hieronder hem als
    NumberLiteral behandelt."""
    __slots__ = ('value',)
    def __init__(self, value):
        self.value = value


# internal-ref: operators die de constant-folder veilig kan evaluaten.
# Shifts/bitwise worden met Python-int (willekeurige precisie) gedaan maar
# NA de operatie naar int64 gewrapped zodat C-emissie identiek is aan de
# runtime-semantiek van NC (i64 arithmetiek, including overflow-wrap).
_NOO1300_BINOPS = {
    '+': lambda a, b: a + b,
    '-': lambda a, b: a - b,
    '*': lambda a, b: a * b,
    '/': None,   # deling door 0 = crash: NOOIT folden, runtime moet raisen
    '%': None,   # idem modulo door 0
    '<<': lambda a, b: a << b,
    '>>': lambda a, b: a >> b,
    '&': lambda a, b: a & b,
    '|': lambda a, b: a | b,
    '^': lambda a, b: a ^ b,
}
_INT64_MIN = -(1 << 63)
_INT64_MAX = (1 << 63) - 1


# NOO-3455: binaire operatoren waarvan het resultaat altijd int/bool is
# (vergelijking en logica). print() van zo'n expressie is nooit print_str,
# ook niet met een string-literal in de expressie.
_PRINT_BOOL_BINOPS = frozenset({'==', '!=', '<', '>', '<=', '>=', '&&', '||',
                                'and', 'or'})


def _is_int_type_str(s: str) -> bool:
    """internal-ref: herken int-type in type-string (klassenaam of annotation).
    Spiegel van de float-checks in _is_float_operand."""
    return ('int' in s or 'i8' in s or 'i16' in s or 'i32' in s or 'i64' in s) \
        and 'point' not in s


def _wrap_i64(v: int) -> int:
    """Wrap een Python-int naar signed int64-range (two's complement),
    matchend met C int64_t overflow-gedrag."""
    v &= (1 << 64) - 1
    if v > _INT64_MAX:
        v -= (1 << 64)
    return v


def _fold_const_init(node, _depth: int = 0):
    """internal-ref: fold een top-level initializer-expressie naar een numerieke
    constante (int of float), of return None als het geen pure reken-constante
    is (identifiers, calls, strings -> runtime-expressie, geen folding).

    Dekt: NumberLiteral, unary +/- op literal, en binaire +,-,*,<<,>>,&,|,^
    op recursive-gefoldde operanden (ook genest en met floats). Divisie en
    modulo folden bewust NIET (delen door 0 moet runtime-fout blijven, geen
    stil-ingevoerde NaN/crash op compile-tijd).

    _depth guardt tegen pathologische/geneste input (max 64).
    """
    if node is None or _depth > 64:
        return None
    # NumberLiteral / reeds-gefolden _InitLiteral
    if hasattr(node, 'value') and isinstance(node.value, (int, float)) \
            and not isinstance(node.value, bool) \
            and type(node).__name__ in ('NumberLiteralNode', '_InitLiteral'):
        return node.value
    # Unary +/- op een foldbare operand
    t = type(node).__name__
    if t == 'UnaryExpressionNode' and getattr(node, 'operator', None) in ('-', '+') \
            and hasattr(node, 'operand'):
        v = _fold_const_init(node.operand, _depth + 1)
        if v is None:
            return None
        if node.operator == '-':
            v = -v
        return v
    # Binaire reken-operators op foldbare operanden
    if t == 'BinaryExpressionNode':
        op = getattr(node, 'operator', None)
        fn = _NOO1300_BINOPS.get(op) if isinstance(op, str) else None
        if fn is None:
            return None
        a = _fold_const_init(node.left, _depth + 1)
        if a is None:
            return None
        b = _fold_const_init(node.right, _depth + 1)
        if b is None:
            return None
        # Shift-met-negatieve of te grote shift is UB in C (>= breedte):
        # niet folden, laat runtime beslissen. Check vóór de berekening.
        if op in ('<<', '>>') and (not isinstance(b, int) or b < 0 or b > 63):
            return None
        try:
            r = fn(a, b)
        except (OverflowError, ValueError):
            return None
        # int64-semantiek alleen voor int-operanden; floats laten staan
        if isinstance(a, int) and isinstance(b, int) and isinstance(r, int):
            r = _wrap_i64(r)
        return r
    return None


class NCToNIRConverter:
    """Converts .nc AST to NIR Module"""
    
    def __init__(self, shared_struct_registry: Optional['StructRegistry'] = None,
                 shared_struct_types: Optional[dict] = None):
        self.ctx = ConversionContext()
        self.functions: List[NIRFunction] = []
        self.blocks: List[BasicBlock] = []
        # internal-ref: cross-module struct visibility. Build scripts compiling a
        # link unit (multiple .nc modules → one dylib) pass ONE shared
        # StructRegistry so struct definitions resolve across module
        # boundaries. Previously each module compiled blind: AstNode
        # (defined in noodledb_sql_parser.nc) was unknown to the converter
        # compiling noodledb_query_builder.nc → SELFHOST-362 fallback
        # assigned sequential per-variable offsets → wrong byte offsets.
        self._owns_struct_registry = shared_struct_registry is None
        self.struct_registry = shared_struct_registry if shared_struct_registry is not None else StructRegistry()
        self.enum_registry: Dict[str, Dict[str, Any]] = {}  # enum_name -> {variant_name -> value (int or str)}
        self.func_param_counts: Dict[str, int] = {}  # mangled_name -> param_count (for self-arg fix)
        self.string_fields: Dict[str, set] = {}  # struct_name -> set of field names with str/string type
        # internal-ref fase-2: private struct-velden (module-privacy).
        # _priv_fields: struct_name -> set van private veldnamen.
        # _struct_def_line: struct_name -> (file, line) van de definitie.
        # _line_file_map: gesorteerde lijst (start_line, end_line, file) uit de
        # include-regio-markers; toegang-nodes mappen via node.location.line.
        # _main_file: het bestand dat gecompileerd wordt (root van de include-boom).
        self._priv_fields: Dict[str, set] = {}
        self._struct_def_line: Dict[str, tuple] = {}
        self._line_file_map: list = []
        self._main_file: str = ""
        # internal-ref: pub(crate)-registry. _crate_fns: naam → True (fn-bestaat).
        # _crate_fn_def_file: naam → definitiebestand (voor de her-export-
        # interpretatie van `pub use`). _pub_use_reexports: her-export-mapping
        # (doelnaam == bronnaam; gebruikt voor crate-grens-uitbreiding).
        self._crate_fns: Dict[str, bool] = {}
        self._crate_fn_def_file: Dict[str, str] = {}
        self._pub_use_reexports: Dict[str, str] = {}
        self.func_return_types: Dict[str, Any] = {}  # func_name -> return type (for type inference)
        self.trait_registry: Dict[str, Dict[str, Any]] = {}  # trait_name -> {methods: [...], impls: {...}}
        self.trait_defs_list: List[Any] = []   # TraitDef objects for NIRModule
        self.trait_impls_list: List[Any] = []  # TraitImplInfo objects for NIRModule
        self._raw_type_annotations: Dict[str, str] = {}  # var_name -> raw type annotation string (e.g. '[float]')
        self._float_array_params: Dict[str, set] = {}  # internal-ref: func_name -> {param names met [float]-elementtype}
        
        # Fase C: params used as array bases (arr[i]) — treated as pointers, skip box
        self._skip_box_params: set = set()
        
        # internal-ref: interproceduraal bewezen raw-params — set van
        # (mangled_fn_name, param_name). Untyped array-params waarvan élke
        # call-site een bewijsbaar raw argument geeft (alloc-let of transitief
        # bewezen raw-param) volgen de raw-conventie (geen +2 GEP-header),
        # conform internal-ref/133 (alloc()=raw). Conservatief: twijfel = +2.
        self._interproc_raw_params: set = set()
        
        # internal-ref: shared ctx.struct_types (type name → StructType) for
        # method-call/type resolution across modules, same lifetime as the
        # shared registry. Kept on self so convert()'s context reset can
        # re-attach the same table object.
        self._shared_struct_types = shared_struct_types
        if shared_struct_types is not None:
            self.ctx.struct_types = shared_struct_types
        
        # WORKAROUND: Add known enums that parser doesn't extract from type definitions
        # These will be used when GCPhase.NONE, GCColor.WHITE, etc. are encountered
        self._add_known_enums()
        self._add_known_structs()
    
    def export_struct_layouts(self) -> Dict[str, Dict[str, Any]]:
        """internal-ref: export full struct layouts (name → fields + offsets + size).

        Consumed by build scripts to write a JSON type table alongside the
        NIR modules. This is the module-overstijgende type-tabel: one source
        of truth per link unit. Field offsets are authoritative for GEP
        lowering (flat_i64: every field = 8 bytes).
        """
        layouts: Dict[str, Dict[str, Any]] = {}
        for name, stype in self.struct_registry.structs.items():
            fields = []
            try:
                for fname, _ftype, foff in stype.fields:
                    fields.append({'name': fname, 'offset': foff})
            except (ValueError, TypeError):
                # fields entries may be 2-tuples defensively
                for f in stype.fields:
                    fields.append({'name': getattr(f, 'name', str(f)), 'offset': 0})
            layouts[name] = {
                'size': len(stype.fields) * 8,
                'n_fields': len(stype.fields),
                'fields': fields,
            }
        return layouts
    
    def _add_known_enums(self) -> None:
        """Add known enum definitions that parser doesn't extract from type definitions"""
        # From gc.nc
        self.enum_registry['GCColor'] = {'WHITE': 0, 'GRAY': 1, 'BLACK': 2}
        self.enum_registry['GCGeneration'] = {'YOUNG': 0, 'OLD': 1, 'PERMANENT': 2}
        self.enum_registry['GCPhase'] = {'NONE': 0, 'MARK': 1, 'SWEEP': 2}
        self.enum_registry['GCFlags'] = {'NONE': 0, 'HAS_FINALIZER': 1, 'WRITE_BARRIER': 2, 'PINNED': 4, 'OLD_TO_YOUNG': 8}
        # From types.nc (type PrimitiveType = enum { ... })
        self.enum_registry['PrimitiveType'] = {
            'VOID': 0, 'INT8': 1, 'INT16': 2, 'INT32': 3, 'INT64': 4, 'INT': 5,
            'FLOAT32': 6, 'FLOAT64': 7, 'FLOAT': 8, 'BOOL': 9, 'CHAR': 10,
            'STRING': 11, 'POINTER': 12, 'FUNCTION': 13, 'ARRAY': 14,
            'STRUCT': 15, 'ENUM': 16, 'ANY': 17
        }
        # From ast_nodes.nc: class NodeType(Enum) - string-valued enum for AST node types
        # IMPORTANT: In self-hosted mode, the .nc parser stores type_kind as integer constants
        # (NODE_PROGRAM=0, NODE_LET_STATEMENT=1, etc). These MUST match for comparisons to work.
        self.enum_registry['NodeType'] = {
            'PROGRAM': 0,
            'LET_STATEMENT': 1,
            'ASSIGNMENT_STATEMENT': 2,
            'ASSIGNMENT': 2,
            'FUNCTION_DEFINITION': 3,
            'FUNCTION_DEF': 3,
            'IF_STATEMENT': 4,
            'FOR_STATEMENT': 5,
            'WHILE_STATEMENT': 6,
            'BREAK_STATEMENT': 7,
            'CONTINUE_STATEMENT': 8,
            'RETURN_STATEMENT': 9,
            'RAISE_STATEMENT': 38,
            'TRY_STATEMENT': 39,
            'MATCH_STATEMENT': 40,
            'IMPORT_STATEMENT': 10,
            'CLASS_DEFINITION': 11,
            'EXPRESSION_STATEMENT': 12,
            'EXPR_STATEMENT': 12,
            'EXTERN_FN_DECLARATION': 13,
            'BINARY_EXPRESSION': 14,
            'BINARY_EXPR': 14,
            'UNARY_EXPRESSION': 15,
            'UNARY_EXPR': 15,
            'FUNCTION_CALL': 16,
            'IDENTIFIER': 17,
            'IDENTIFIER_EXPR': 17,
            'NUMBER_LITERAL': 18,
            'INT_LITERAL': 18,
            'FLOAT_LITERAL': 18,  # Parser uses NUMBER_LITERAL for both int and float
            'STRING_LITERAL': 19,
            'BOOLEAN_LITERAL': 20,
            'BOOL_LITERAL': 20,
            'NONE_LITERAL': 21,
            'NULL_LITERAL': 21,
            'ARRAY_LITERAL': 22,
            'OBJECT_LITERAL': 23,
            'ARRAY_INDEX': 24,
            'INDEX_ACCESS': 24,
            'STRUCT_DEFINITION': 25,
            'STRUCT_DEF': 25,
            'STRUCT_INSTANTIATION': 26,
            'FIELD_ACCESS': 27,
            'MEMBER_ACCESS': 27,
            'FIELD_ASSIGNMENT': 28,
            'FOREIGN_IMPORT_STATEMENT': 29,
            'INFER_EXPRESSION': 30,
            'TRAIN_EXPRESSION': 31,
            'ENUM_DEFINITION': 32,
            'CAST_EXPRESSION': 33,
            'CAST_EXPR': 33,
            'IMPL_BLOCK': 34,
            'SLICE': 35,
            'NULL_COALESCE_EXPR': 50,
            'NULL_COALESCE': 50,
            'PARAMETER': 100,
            'REF_EXPR': 101,
            'DEREF_EXPR': 102,
            'TYPE_ANNOTATION': 103,
            'TYPE_ALIAS': 104,
            'ENUM_VARIANT': 105,
        }
    
    def _add_known_structs(self) -> None:
        """Add known struct definitions that parser doesn't extract from type definitions
        
        The parser handles standalone 'struct Name { ... }' but not 'type Name = struct { ... }'.
        These are manually registered here so field access GEP indices are computed correctly.
        """
        # From types.nc: type TypeInfo = struct { ... }
        self.struct_registry.register('TypeInfo', [
            ('kind', PrimitiveTypeNode(PrimitiveType.I64)),         # PrimitiveType enum (i64)
            ('name', PrimitiveTypeNode(PrimitiveType.I64)),         # *int8 (pointer = i64)
            ('size', PrimitiveTypeNode(PrimitiveType.I64)),         # int64
            ('align', PrimitiveTypeNode(PrimitiveType.I64)),        # int64
            ('is_signed', PrimitiveTypeNode(PrimitiveType.BOOL)),   # bool
            ('is_mutable', PrimitiveTypeNode(PrimitiveType.BOOL)),  # bool
            ('is_optional', PrimitiveTypeNode(PrimitiveType.BOOL)), # bool
            ('element_type', PrimitiveTypeNode(PrimitiveType.I64)), # *TypeInfo
            ('fields', PrimitiveTypeNode(PrimitiveType.I64)),       # *FieldInfo
            ('params', PrimitiveTypeNode(PrimitiveType.I64)),       # *TypeInfo
            ('return_type', PrimitiveTypeNode(PrimitiveType.I64)),  # *TypeInfo
        ])
        # From types.nc: type FieldInfo = struct { ... }
        self.struct_registry.register('FieldInfo', [
            ('name', PrimitiveTypeNode(PrimitiveType.I64)),         # *int8
            ('type_info', PrimitiveTypeNode(PrimitiveType.I64)),    # *TypeInfo
            ('offset', PrimitiveTypeNode(PrimitiveType.I64)),       # int64
            ('next', PrimitiveTypeNode(PrimitiveType.I64)),         # *FieldInfo
        ])
        # From gc.nc: type GCObject = struct { ... } (16 fields)
        self.struct_registry.register('GCObject', [
            ('id', PrimitiveTypeNode(PrimitiveType.I64)),           # int64
            ('size_bytes', PrimitiveTypeNode(PrimitiveType.I64)),   # int64
            ('data', PrimitiveTypeNode(PrimitiveType.I64)),         # *void
            ('type_info', PrimitiveTypeNode(PrimitiveType.I64)),    # **TypeInfo
            ('refcount', PrimitiveTypeNode(PrimitiveType.I64)),     # int64
            ('color', PrimitiveTypeNode(PrimitiveType.I64)),        # GCColor enum
            ('generation', PrimitiveTypeNode(PrimitiveType.I64)),   # GCGeneration enum
            ('flags', PrimitiveTypeNode(PrimitiveType.I64)),        # GCFlags
            ('references', PrimitiveTypeNode(PrimitiveType.I64)),   # *int64 (array of ref IDs)
            ('references_count', PrimitiveTypeNode(PrimitiveType.I64)),
            ('references_capacity', PrimitiveTypeNode(PrimitiveType.I64)),
            ('referenced_by', PrimitiveTypeNode(PrimitiveType.I64)),  # *int64
            ('referenced_by_count', PrimitiveTypeNode(PrimitiveType.I64)),
            ('referenced_by_capacity', PrimitiveTypeNode(PrimitiveType.I64)),
            ('next', PrimitiveTypeNode(PrimitiveType.I64)),         # *GCObject
            ('prev', PrimitiveTypeNode(PrimitiveType.I64)),         # *GCObject
            ('finalizer', PrimitiveTypeNode(PrimitiveType.I64)),    # FinalizerFn
            ('finalizer_priority', PrimitiveTypeNode(PrimitiveType.I64)),
            ('created_at', PrimitiveTypeNode(PrimitiveType.I64)),   # int64 timestamp
            ('last_access', PrimitiveTypeNode(PrimitiveType.I64)),  # int64 timestamp
            ('survived_collections', PrimitiveTypeNode(PrimitiveType.I64)),
        ])
        # From gc.nc: type GCStats = struct { ... }
        self.struct_registry.register('GCStats', [
            ('total_objects', PrimitiveTypeNode(PrimitiveType.I64)),
            ('total_bytes', PrimitiveTypeNode(PrimitiveType.I64)),
            ('young_objects', PrimitiveTypeNode(PrimitiveType.I64)),
            ('old_objects', PrimitiveTypeNode(PrimitiveType.I64)),
            ('permanent_objects', PrimitiveTypeNode(PrimitiveType.I64)),
            ('objects_freed', PrimitiveTypeNode(PrimitiveType.I64)),
            ('bytes_freed', PrimitiveTypeNode(PrimitiveType.I64)),
            ('cycles_found', PrimitiveTypeNode(PrimitiveType.I64)),
            ('collections_run', PrimitiveTypeNode(PrimitiveType.I64)),
            ('collections_young', PrimitiveTypeNode(PrimitiveType.I64)),
            ('collections_full', PrimitiveTypeNode(PrimitiveType.I64)),
            ('time_in_gc_ns', PrimitiveTypeNode(PrimitiveType.I64)),
            ('time_in_mark_ns', PrimitiveTypeNode(PrimitiveType.I64)),
            ('time_in_sweep_ns', PrimitiveTypeNode(PrimitiveType.I64)),
            ('incremental_steps', PrimitiveTypeNode(PrimitiveType.I64)),
            ('incremental_work_done', PrimitiveTypeNode(PrimitiveType.I64)),
            ('finalizers_run', PrimitiveTypeNode(PrimitiveType.I64)),
            ('finalizers_pending', PrimitiveTypeNode(PrimitiveType.I64)),
        ])
        # From gc.nc: type Finalizer = struct { ... }
        self.struct_registry.register('Finalizer', [
            ('callback', PrimitiveTypeNode(PrimitiveType.I64)),     # FinalizerFn
            ('priority', PrimitiveTypeNode(PrimitiveType.I64)),     # int64
            ('obj_id', PrimitiveTypeNode(PrimitiveType.I64)),       # int64
            ('next', PrimitiveTypeNode(PrimitiveType.I64)),         # *Finalizer
        ])
        
        # ASTNode struct from parser.nc - needed by nir_converter.nc for field access GEP indices
        # Must match the exact field order in parser.nc's struct ASTNode definition
        _i64 = PrimitiveTypeNode(PrimitiveType.I64)
        _bool = PrimitiveTypeNode(PrimitiveType.BOOL)
        _f64 = PrimitiveTypeNode(PrimitiveType.F64)
        self.struct_registry.register('ASTNode', [
            ('type_kind', _i64),         # 0: int
            ('value', _i64),             # 1: str
            ('name', _i64),              # 2: str
            ('type_annotation', _i64),   # 3: str
            ('return_type', _i64),       # 4: str
            ('operator', _i64),          # 5: str
            ('line', _i64),              # 6: int
            ('col', _i64),               # 7: int
            ('children', _i64),          # 8: [ASTNode]
            ('left', _i64),              # 9: ASTNode
            ('right', _i64),             # 10: ASTNode
            ('target', _i64),            # 11: ASTNode
            ('condition', _i64),         # 12: ASTNode
            ('then_branch', _i64),       # 13: [ASTNode]
            ('else_branch', _i64),       # 14: [ASTNode]
            ('initializer', _i64),       # 15: ASTNode
            ('update', _i64),            # 16: ASTNode
            ('body', _i64),              # 17: [ASTNode]
            ('parameters', _i64),        # 18: [ASTNode]
            ('arguments', _i64),         # 19: [ASTNode]
            ('array', _i64),             # 20: ASTNode
            ('index', _i64),             # 21: ASTNode
            ('elements', _i64),          # 22: [ASTNode]
            ('properties', _i64),        # 23: [ASTNode]
            ('superclass', _i64),        # 24: str
            ('alias', _i64),             # 25: str
            ('is_variadic', _bool),      # 26: bool
            ('fields', _i64),            # 27: [ASTNode]
            ('struct_name', _i64),       # 28: str
            ('field_name', _i64),        # 29: str
            ('field_values', _i64),      # 30: [ASTNode]
            ('language', _i64),          # 31: str
            ('module_path', _i64),       # 32: str
            ('model', _i64),             # 33: ASTNode
            ('input_data', _i64),        # 34: ASTNode
            ('epochs', _i64),            # 35: ASTNode
            ('learning_rate', _i64),     # 36: ASTNode
            ('first_child', _i64),       # 37: ASTNode (linked-list view)
            ('next_sibling', _i64),      # 38: ASTNode (linked-list view)
            ('int_value', _i64),         # 39: int
            ('float_value', _f64),       # 40: float
            ('bool_value', _bool),       # 41: bool
            ('type_name', _i64),         # 42: str
        ])
        
        # ========================================
        # NIR structs from nir_converter.nc
        # These MUST match the exact field order and count in nir_converter.nc
        # because GEP offsets are sequential (field 0 = offset 0, field 1 = offset 1, etc.)
        # ========================================
        
        # NIRType (11 fields) - from nir_converter.nc lines 47-71
        self.struct_registry.register('NIRType', [
            ('kind', _i64),              # 0: NIRTypeKind enum
            ('primitive', _i64),         # 1: NIRPrimitiveType enum
            ('pointee', _i64),           # 2: *NIRType (pointer)
            ('struct_name', _i64),       # 3: *int8 (pointer)
            ('struct_fields', _i64),     # 4: *NIRStructField (pointer)
            ('field_count', _i64),       # 5: int64
            ('element_type', _i64),      # 6: *NIRType (pointer)
            ('dimensions', _i64),        # 7: *int64 (pointer)
            ('dim_count', _i64),         # 8: int64
            ('simd_width', _i64),        # 9: int64
            ('size', _i64),              # 10: int64
        ])
        
        # NIRStructField (4 fields) - from nir_converter.nc lines 73-78
        self.struct_registry.register('NIRStructField', [
            ('name', _i64),              # 0: *int8 (pointer)
            ('field_type', _i64),        # 1: *NIRType (pointer)
            ('offset', _i64),            # 2: int64
            ('next', _i64),              # 3: *NIRStructField (pointer)
        ])
        
        # NIROperand (9 fields) - from nir_converter.nc lines 91-110
        self.struct_registry.register('NIROperand', [
            ('kind', _i64),              # 0: NIROperandKind enum
            ('reg_name', _i64),          # 1: *int8 (pointer)
            ('global_name', _i64),       # 2: *int8 (pointer)
            ('int_value', _i64),         # 3: int64
            ('float_value', _f64),       # 4: float64
            ('is_float', _bool),         # 5: bool
            ('address', _i64),           # 6: *NIROperand (pointer)
            ('operand_type', _i64),      # 7: *NIRType (pointer)
        ])
        
        # NIRCallArg (2 fields) - from nir_converter.nc lines 212-215
        self.struct_registry.register('NIRCallArg', [
            ('value', _i64),             # 0: *NIROperand (pointer)
            ('next', _i64),              # 1: *NIRCallArg (pointer)
        ])
        
        # NIRInstruction (23 fields) - from nir_converter.nc lines 168-210
        self.struct_registry.register('NIRInstruction', [
            ('kind', _i64),              # 0: NIRInstKind enum
            ('dest', _i64),              # 1: *NIROperand
            ('arith_op', _i64),          # 2: NIRArithmeticOp enum
            ('operand1', _i64),          # 3: *NIROperand
            ('operand2', _i64),          # 4: *NIROperand
            ('icmp_pred', _i64),         # 5: NIRICmpPredicate enum
            ('address', _i64),           # 6: *NIROperand
            ('value', _i64),             # 7: *NIROperand
            ('alloc_type', _i64),        # 8: *NIRType
            ('condition', _i64),         # 9: *NIROperand
            ('true_label', _i64),        # 10: *int8
            ('false_label', _i64),       # 11: *int8
            ('target_label', _i64),      # 12: *int8
            ('func_name', _i64),         # 13: *int8
            ('args', _i64),              # 14: *NIRCallArg
            ('arg_count', _i64),         # 15: int64
            ('base_ptr', _i64),          # 16: *NIROperand
            ('source_type', _i64),       # 17: *NIRType
            ('indices', _i64),           # 18: *NIROperand
            ('index_count', _i64),       # 19: int64
            ('src_type', _i64),          # 20: *NIRType
            ('dst_type', _i64),          # 21: *NIRType
            ('next', _i64),              # 22: *NIRInstruction
        ])
        
        # NIRBasicBlock (5 fields) - from nir_converter.nc lines 221-227
        self.struct_registry.register('NIRBasicBlock', [
            ('label', _i64),             # 0: *int8
            ('instructions', _i64),      # 1: *NIRInstruction
            ('last_instruction', _i64),  # 2: *NIRInstruction
            ('is_terminated', _bool),    # 3: bool
            ('next', _i64),              # 4: *NIRBasicBlock
        ])
        
        # NIRParameter (3 fields) - from nir_converter.nc lines 233-237
        self.struct_registry.register('NIRParameter', [
            ('name', _i64),              # 0: *int8
            ('param_type', _i64),        # 1: *NIRType
            ('next', _i64),              # 2: *NIRParameter
        ])
        
        # NIRFunction (9 fields) - from nir_converter.nc lines 239-249
        self.struct_registry.register('NIRFunction', [
            ('name', _i64),              # 0: *int8
            ('parameters', _i64),        # 1: *NIRParameter
            ('param_count', _i64),       # 2: int64
            ('return_type', _i64),       # 3: *NIRType
            ('blocks', _i64),            # 4: *NIRBasicBlock
            ('block_count', _i64),       # 5: int64
            ('first_block', _i64),       # 6: *NIRBasicBlock
            ('current_block', _i64),     # 7: *NIRBasicBlock
            ('next', _i64),              # 8: *NIRFunction
        ])
        
        # NIRModule (4 fields) - from nir_converter.nc lines 255-260
        self.struct_registry.register('NIRModule', [
            ('functions', _i64),         # 0: *NIRFunction
            ('function_count', _i64),    # 1: int64
            ('structs', _i64),           # 2: *NIRStructDef
            ('struct_count', _i64),      # 3: int64
        ])
        
        # NIRStructDef (5 fields) - from nir_converter.nc lines 262-268
        self.struct_registry.register('NIRStructDef', [
            ('name', _i64),              # 0: *int8
            ('fields', _i64),            # 1: *NIRStructField
            ('field_count', _i64),       # 2: int64
            ('size', _i64),              # 3: int64
            ('next', _i64),              # 4: *NIRStructDef
        ])
        
        # LoopContext (3 fields) - from nir_converter.nc lines 274-278
        self.struct_registry.register('LoopContext', [
            ('continue_target', _i64),   # 0: *int8
            ('break_target', _i64),      # 1: *int8
            ('next', _i64),              # 2: *LoopContext
        ])
        
        # VariableEntry (3 fields) - from nir_converter.nc lines 280-284
        self.struct_registry.register('VariableEntry', [
            ('name', _i64),              # 0: *int8
            ('var_type', _i64),          # 1: *NIRType
            ('next', _i64),              # 2: *VariableEntry
        ])
        
        # FuncReturnTypeEntry (3 fields) - from nir_converter.nc
        self.struct_registry.register('FuncReturnTypeEntry', [
            ('name', _i64),              # 0: *int8
            ('return_type', _i64),       # 1: *NIRType
            ('next', _i64),              # 2: *FuncReturnTypeEntry
        ])
        
        # ConversionContext (13 fields) - from nir_converter.nc lines 357-395
        self.struct_registry.register('ConversionContext', [
            ('current_function', _i64),  # 0: *NIRFunction
            ('current_block', _i64),     # 1: *NIRBasicBlock
            ('variables', _i64),         # 2: *VariableEntry
            ('func_return_types', _i64), # 3: *FuncReturnTypeEntry
            ('impl_methods', _i64),      # 4: *ImplMethodEntry
            ('global_names', _i64),      # 5: *GlobalNameEntry
            ('temp_counter', _i64),      # 6: int64
            ('block_counter', _i64),     # 7: int64
            ('loop_stack', _i64),        # 8: *LoopContext
            ('pending_allocas', _i64),   # 9: *NIRInstruction
            ('last_alloca', _i64),       # 10: *NIRInstruction
            ('error_count', _i64),       # 11: int64
            ('module', _i64),            # 12: *NIRModule
        ])
    
    def convert(self, program_ast: Any) -> NIRModule:
        """
        Convert .nc program AST to NIR Module.
        
        Args:
            program_ast: ProgramNode from parser_new.py
            
        Returns:
            NIRModule ready for LLVM code generation
        """
        # Reset context
        self.ctx = ConversionContext()
        self.ctx.extern_functions = []  # Track external functions
        self.functions = []
        # internal-ref fase-2: reset priv-tracking per convert()-run (de converter
        # kan hergebruikt worden voor meerdere modules in een link-unit).
        # NB: _line_file_map/_main_file worden hier NIET gereset — die worden
        # extern gezet via build_line_file_map() VÓÓR convert() en moeten
        # de hele conversie gelden. _priv_fields/_struct_def_line worden
        # opnieuw opgebouwd door _register_structs.
        self._priv_fields = {}
        self._struct_def_line = {}
        # internal-ref: crate-registry reset per convert()-run; her-export-mapping
        # ook (per-module opbouw).
        self._crate_fns = {}
        self._crate_fn_def_file = {}
        self._pub_use_reexports = {}
        # internal-ref: arity-info per convert()-run opschonen (prescan hieronder
        # vult hem opnieuw; multi-module hergebruik mag geen stale entries zien).
        self._fn_arity_info = {}
        # internal-ref: re-attach the SHARED struct_types table after the context
        # reset — a shared link-unit table survives across convert() calls
        # so struct types registered by module A resolve in module B.
        if self._shared_struct_types is not None:
            self.ctx.struct_types = self._shared_struct_types
        
        # Register struct definitions FIRST so struct types are available for
        # global variable type resolution. Without this, ConversionContext from
        # nc_to_nir.nc gets the wrong (pre-registered) field layout, causing
        # ctx.loop_stack_count to be emitted as bare identifier instead of GEP+LOAD.
        self._register_structs(program_ast)
        
        # Pre-register global variables in ctx.variables so functions can resolve types
        # This MUST happen after _register_structs so type resolution is correct
        self._register_global_variables(program_ast)
        
        # Register enum definitions so Type::Variant access can be resolved
        self._register_enums(program_ast)
        
        # internal-ref (F1): payload-enums in pack-registry (no-op bij vlag UIT)
        self._register_enum_pack(program_ast)
        
        # Pre-scan all impl blocks to populate impl_methods registry BEFORE body conversion.
        # This ensures that method dispatch can resolve e.g. current.is_alpha() -> string_is_alpha
        # even if the impl string block appears later in source order than the caller.
        self._prescan_impl_methods(program_ast)
        
        # internal-ref: prescan van alle functie-signaturen (top-level, impl- en
        # trait-methods) vóór body-conversie. De body-conversie loopt in bron-
        # volgorde, dus func_param_counts is bij een call vaak nog niet gevuld;
        # de prescan maakt de arity-check order-onafhankelijk.
        self._prescan_fn_arities(program_ast)
        
        # internal-ref: prescan van alle legitiem-referentieerbare namen vóór de
        # body-conversie, zodat de strict-undeclared-check geen false positives
        # geeft op consts/enums/functies/globals (zie _prescan_known_names).
        self._prescan_known_names(program_ast)
        
        # internal-ref: interprocedurale raw-param prescan — vóór alle body-conversie.
        # Bewijst per untyped array-param of élke call-site raw args geeft;
        # bewezen params krijgen PointerType en raw-GEP (geen +2 header),
        # conservatief identiek aan oud gedrag bij twijfel.
        self._prescan_interproc_raw_params(program_ast)
        
        # Check if there are any function definitions
        has_functions = any(
            getattr(stmt, 'node_type', None) in ('FUNCTION_DEFINITION', 'function_definition')
            or type(stmt).__name__ in ('FunctionDefinitionNode', 'FUNCTION_DEFINITION')
            for stmt in program_ast.statements
        )
        
        # If no functions, wrap top-level statements in a main function
        if not has_functions:
            self._create_main_wrapper(program_ast.statements)
        else:
            # Process each statement in the program
            # NOO-3455: een top-level `let X: [T] = alloc(n)` (elke niet-constante
            # initializer: call, berekening met identifiers) werd STIL tot
            # `int64_t _g_X = 0;` — de teller hieronder nam init_val = 0 en het
            # statement zelf had geen functie-context. Gevolg: NULL-array bij
            # eerste index-store in een stdlib-module (multiprocessing.nc
            # MP_POOL_VALUES). Die lets worden nu in bronvolgorde ook naar een
            # synthetische init-functie geconverteerd; nc_to_c roept die aan
            # vanuit de _nc_init_globals-constructor. Zonder functies in het
            # programma loopt het bestaande main-wrapper-pad (locals) ongewijzigd.
            expr_inits = []
            for statement in program_ast.statements:
                if self._is_global_expr_init_stmt(statement):
                    expr_inits.append(statement)
                self._convert_statement(statement)
            if expr_inits:
                self._create_global_expr_init(expr_inits)
        
        # Build list of struct types from registry
        struct_list = list(self.struct_registry.structs.values())
        
        # Collect global let constants (top-level let statements with constant values)
        global_constants = {}
        global_variables = {}  # Mutable global variables
        for stmt in program_ast.statements:
            stmt_type = getattr(stmt, 'node_type', type(stmt).__name__)
            if stmt_type in ('LET_STATEMENT', 'LetStatementNode'):
                name = getattr(stmt, 'name', None)
                initializer = getattr(stmt, 'initializer', None)
                type_annotation = getattr(stmt, 'type_annotation', None)
                mutable = getattr(stmt, 'mutable', False)
                
                if name and name.isidentifier():
                    # Resolve the type using _convert_type (handles *Struct, etc.)
                    resolved_var_type = self._convert_type(type_annotation) if type_annotation else None
                    if resolved_var_type is None:
                        resolved_var_type = PrimitiveTypeNode(PrimitiveType.I64)
                    
                    # Register in ctx.variables so functions can resolve field access types
                    self.ctx.variables[name] = resolved_var_type
                    
                    # internal-ref: unary-minus initializers (let g: int64 = -1) zijn
                    # constante expressies — fold naar een negatieve literal vóór
                    # de const-detectie hieronder. Zonder folding viel '= -1' door
                    # naar de mutable-global-tak met default 0: C emit
                    # 'int64_t _g_g = 0;' (.bss) — het NICHT-vergeten van de -1
                    # maakte o.a. g_617_coerce_scale bij proces-start 0 ( geldige
                    # scale!) waardoor (1.5::real)::text afwisselend '2' renderde.
                    if (initializer is not None
                            and type(initializer).__name__ == 'UnaryExpressionNode'
                            and getattr(initializer, 'operator', None) == '-'
                            and hasattr(initializer, 'operand')):
                        _op = initializer.operand
                        if hasattr(_op, 'value') and isinstance(_op.value, (int, float)) \
                                and not isinstance(_op.value, bool):
                            initializer = _InitLiteral(_op.value * -1)

                    # internal-ref: reken-initializers (binaire +,-,*,shifts,
                    # bitwise) op literalen folden naar een numerieke
                    # constante. Zonder folding viel de expressie door naar
                    # de mutable-global-tak die de initializer STIL dropt en
                    # C-global `_g_X = 0` emitteert: sentinel-semantiek
                    # (`0 - 1` = "nog niet gezet") en som-constanten
                    # (LEDG_IMG_CAP-klasse, internal-ref) werden 0 bij
                    # proces-start. De folder is bewust conservatief:
                    # alleen pure numerieke literalen-exprs; identifiers,
                    # calls, strings, / en % folden niet.
                    _folded = _fold_const_init(initializer)
                    if _folded is not None and not isinstance(_folded, bool):
                        initializer = _InitLiteral(_folded)
                    
                    if initializer and hasattr(initializer, 'value') and isinstance(initializer.value, (int, float)):
                        # internal-ref/P20 BUG A: int() truncatie is alleen cor-
                        # rect voor int-globals. Float-getypeerde globals met
                        # float-literal moeten IEEE754 double-bits krijgen
                        # (2.5 -> 0x4004000000000000), int-literal in float-
                        # global wordt via _nc_to_float-semantiek afgehandeld.
                        is_float_global = False
                        if type_annotation is not None:
                            ta_s = str(type_annotation).lower()
                            is_float_global = ('float' in ta_s or 'f64' in ta_s
                                               or 'f32' in ta_s or 'double' in ta_s)
                        if is_float_global and isinstance(initializer.value, float):
                            import struct as _struct
                            bits = _struct.unpack('q', _struct.pack('d', float(initializer.value)))[0]
                            global_constants[name] = ('float_bits', bits, float(initializer.value))
                        elif is_float_global and isinstance(initializer.value, int) and not isinstance(initializer.value, bool):
                            global_constants[name] = ('float_bits_from_int', initializer.value)
                        else:
                            global_constants[name] = int(initializer.value)
                    elif initializer and hasattr(initializer, 'value') and isinstance(initializer.value, str):
                        # String literal global — store as string (C codegen emits as (int64_t)(uintptr_t)"str")
                        global_variables[name] = (type_annotation or '*int8', initializer.value, resolved_var_type)
                    elif initializer is None:
                        # Uninitialized global - add to global_variables with NIR type
                        global_variables[name] = (type_annotation or 'i64', 0, resolved_var_type)
                    else:
                        # Has initializer but not a simple constant (null, struct, etc.)
                        # Add to global_variables with default value and NIR type
                        init_val = 0
                        if hasattr(initializer, 'name') and initializer.name in ('null', 'None'):
                            init_val = 0  # null becomes 0
                        # Check for array literal initializer
                        init_node_type = getattr(initializer, 'node_type', type(initializer).__name__)
                        if init_node_type in ('ARRAY_LITERAL', 'ArrayLiteralNode'):
                            # Store array elements for runtime initialization
                            arr_elements = getattr(initializer, 'elements', [])
                            element_vals = []
                            for el in arr_elements:
                                if hasattr(el, 'value') and isinstance(el.value, (int, float)):
                                    if isinstance(el.value, float):
                                        # Encode as IEEE 754 bit pattern
                                        import struct as _struct
                                        element_vals.append(('float', float(el.value)))
                                    else:
                                        element_vals.append(('int', int(el.value)))
                                else:
                                    element_vals.append(('int', 0))
                            global_variables[name] = (type_annotation or '[i64]', ('array', element_vals), resolved_var_type)
                        else:
                            global_variables[name] = (type_annotation or 'i64', init_val, resolved_var_type)
        
        # SELFHOST-053: Add all enum variants as global constants
        # Enum variants like TOKEN_RBRACE=17, NODE_FIELD_ACCESS=27 etc.
        # were not being registered, causing all globals to be 0 in generated C
        for enum_name, variants in self.enum_registry.items():
            for variant_name, variant_value in variants.items():
                if variant_name not in global_constants and isinstance(variant_value, int):
                    global_constants[variant_name] = variant_value
        
        # Build list of extern functions from context
        extern_list = list(self.ctx.extern_functions) if hasattr(self.ctx, 'extern_functions') else []
        
        # Collect trait definitions and implementations
        trait_defs_list = getattr(self, 'trait_defs_list', [])
        trait_impls_list = getattr(self, 'trait_impls_list', [])
        # internal-ref: float-global registratie — namen van top-level lets met float/f64-type
        # (bv. legacy REAL-fields 'let amount: float'). nc_to_c seedt deze in _var_type_map zodat
        # call-sites weten dat _g_amount al IEEE754-bits bevat (geen _nc_to_float dubbelcast)
        # en integer arithmetic er niet per ongeluk float van maakt.
        float_globals = {}
        for stmt in program_ast.statements:
            stmt_type = getattr(stmt, 'node_type', type(stmt).__name__)
            if stmt_type in ('LET_STATEMENT', 'LetStatementNode'):
                gname = getattr(stmt, 'name', None)
                gta = getattr(stmt, 'type_annotation', None)
                gta_s = str(gta).lower() if gta else ''
                if gname and ('float' in gta_s or 'f64' in gta_s or 'f32' in gta_s or 'double' in gta_s):
                    float_globals[gname] = 'f64'

        # internal-ref: [float]-array-params per functie doorgeven aan de backend.
        float_array_params = dict(getattr(self, '_float_array_params', {}))

        # internal-ref: pub(crate)-namen op de module zetten voor de backends.
        # Ook NIR-functies krijgen is_crate (boven bij de NIRFunction-constructie).
        crate_exports = set(getattr(self, '_crate_fns', {}).keys())

        return NIRModule(functions=self.functions, structs=struct_list, extern_functions=extern_list, global_constants=global_constants, global_variables=global_variables, trait_defs=trait_defs_list, trait_impls=trait_impls_list, float_globals=float_globals, float_array_params=float_array_params, crate_exports=crate_exports)
    
    # =====================
    # internal-ref fase-2: private struct-velden (module-privacy)
    # =====================

    def _register_priv_info(self, statement: Any) -> None:
        """Registreer priv-velden + definitie-locatie van een struct-definitie.

        Wordt aangeroepen vanuit _register_structs voor elke struct. De
        definitie-locatie komt uit statement.location (file, line) — bij
        include-samengeplakte sources zijn dat de linenrs in de totale
        gespreide tekst, consistent met access-node locaties.
        """
        # internal-ref: pub(crate)-fns registreren (fn + definitiebestand).
        # Wordt aangeroepen vanuit _register_structs voor elke top-level
        # FunctionDefinitionNode — vóór body-conversie, zodat de call-site-
        # check in _convert_function_call volledige info heeft.
        # (Los van _register_priv_info: die draait op struct-statements.)

    def _register_crate_fn(self, statement: Any) -> None:
        """internal-ref: registreer een pub(crate)-fn + definitiebestand."""
        if getattr(statement, 'is_pub', False) and getattr(statement, 'is_crate', False):
            fname = getattr(statement, 'name', None)
            if fname:
                self._crate_fns[fname] = True
                loc = getattr(statement, 'location', None)
                if loc is not None:
                    ln = getattr(loc, 'line', 0) or 0
                    if ln and self._line_file_map:
                        f, _rel = self._file_at_line(ln)
                    else:
                        f = getattr(loc, 'file', None) or self._main_file
                    self._crate_fn_def_file[fname] = f

    def _register_pub_use(self, statement: Any) -> None:
        """internal-ref: registreer `pub use naam` als her-export.

        De naam mag dan ook vanuit main (gebruikerscode) aangeroepen worden —
        de __init__.nc-gestuurde her-export uit het proposal (TL;DR). De check
        in _convert_function_call raadpleegt _pub_use_reexports.
        """
        if type(statement).__name__ == 'PubUseNode':
            name = getattr(statement, 'name', None)
            if name:
                self._pub_use_reexports[name] = ''

    def _register_priv_info(self, statement: Any) -> None:
        """Registreer priv-velden + definitie-locatie van een struct-definitie."""
        sname = getattr(statement, 'name', None)
        if not sname:
            return
        priv = set()
        for f in getattr(statement, 'fields', []) or []:
            if getattr(f, 'is_priv', False):
                priv.add(f.name)
        if priv:
            self._priv_fields[sname] = priv
        loc = getattr(statement, 'location', None)
        if loc is not None:
            ln = getattr(loc, 'line', 0) or 0
            # internal-ref: de parser zet op alle tokens het MEDEGEGEVEN filename
            # (van de samengeplakte source). De definitie-regel moet dus via
            # dezelfde line-map naar het bronbestand gemapt worden als de
            # access-nodes — niet loc.file vertrouwen.
            if ln and self._line_file_map:
                f, _rel = self._file_at_line(ln)
            else:
                f = getattr(loc, 'file', None) or self._main_file
            self._struct_def_line[sname] = (f, ln)

    def _file_at_line(self, line: int):
        """Map een regelnummer in de gespreide source naar (bronbestand, relatieve regel).

        Gebruikt de include-regio-map (_line_file_map, gebouwd door
        build_line_file_map uit de '// === include: x ===' markers). Buiten
        alle regio's = het main-bestand (_main_file); de relatieve regel
        compenseert de hoogte van alle include-regio's ervóór.

        internal-ref-fix: bij GENESTE includes (main use wrapper use deep) is de
        map een op-een-na-gesorteerde lijst met OVERLAPPENDE regio's; de oude
        bisect op startlijn pakte de laatste regio die vóór de regel start,
        ook als die regio de regel NIET bevat (einde < regel) → regel werd
        fout aan main toegeschreven en de crate-check schoot toeslaand uit.
        Nu: kies de BINNENSTE (kortste) regio die de regel werkelijk bevat.
        """
        if line and self._line_file_map:
            candidates = [r for r in self._line_file_map
                          if r[0] <= line <= r[1]]
            if candidates:
                # Binnenste regio = kleinste omvattende (geneste include wint)
                start_line, end_line, path = min(
                    candidates, key=lambda r: r[1] - r[0])
                return (path, line - start_line)
            # Buiten alle regio's: main-bestand. Elke regio beslaat
            # (end-start+1) gespreide regels maar vervangt precies 1
            # originele regel (de use/include-richting):
            # origineel = gespreid - som(hoogtes) + aantal_regio's.
            total_h = sum(r[1] - r[0] + 1 for r in self._line_file_map)
            return (self._main_file, line - total_h + len(self._line_file_map))
        return (self._main_file, line)

    def build_line_file_map(self, source: str, main_file: str = "") -> None:
        """Bouw de regel->bestand-map uit include-regio-markers.

        De include-preprocessor (_resolve_includes in cli.py) plakt modules
        in met markers:
            // === include: <pad> ===
            ...inhoud...
            // === end include: <pad> ===
        Deze functie indexeert die regio's zodat veld-toegang-nodes (die
        linenrs in de samengeplakte tekst dragen) teruggevoerd kunnen
        worden op hun bronbestand voor de privacy-check.
        """
        self._main_file = main_file
        self._line_file_map = []
        include_pattern = _re_module.compile(r'^\s*//\s*===\s*include:\s*(.+?)\s*===\s*$')
        end_pattern = _re_module.compile(r'^\s*//\s*===\s*end include:\s*(.+?)\s*===\s*$')
        stack = []  # (start_line, pad) — geneste includes
        for lineno, line in enumerate(source.split('\n'), start=1):
            m = include_pattern.match(line)
            if m:
                stack.append((lineno, m.group(1)))
                continue
            m = end_pattern.match(line)
            if m:
                if stack:
                    start_line, path = stack.pop()
                    self._line_file_map.append((start_line, lineno, path))
        # Sorteer op start_line voor bisect
        self._line_file_map.sort(key=lambda r: r[0])

    def _check_field_privacy(self, struct_type, field_name: str, node: Any, access_kind: str = "access") -> None:
        """internal-ref: werp een compile-fout bij illegale priv-veld-toegang.

        Semantiek (module-privacy, conform ENCAPSULATION_PROPOSAL v1.2 par. 2):
        - priv veld = alleen toegankelijk binnen het DEFINIËRENDE bestand.
        - Legacy: structs zonder priv-velden kennen geen restrictie.
        - Zonder include-map (single-file compile) is alles zelfde bestand:
          check is dan een no-op (zero-break garandeerd).
        - Fallback typeresolutie (internal-ref-pad, type onbekend): nooit een
          priv-fout werpen op onzekere type-informatie.
        """
        if not field_name:
            return
        sname = getattr(struct_type, 'name', None)
        if not sname:
            return
        priv_set = self._priv_fields.get(sname)
        if not priv_set or field_name not in priv_set:
            return
        # Priv veld geraakt: alleen fout als de TOEGANG uit een ander bestand
        # komt dan de definitie.
        def_file = self._struct_def_line.get(sname, (None, None))[0]
        if def_file is None:
            # Geen locatie-info van de definitie (legacy/extern pad): niet
            # afdwingen — bewijs boven vermoeden.
            return
        # Toegang-locatie (via dezelfde line-map als de definitie)
        acc_file = self._main_file
        rel_line = 0
        loc = getattr(node, 'location', None)
        line = getattr(loc, 'line', 0) or 0
        if line:
            if self._line_file_map:
                acc_file, rel_line = self._file_at_line(line)
            else:
                acc_file = getattr(loc, 'file', None) or self._main_file
                rel_line = line
        if not acc_file:
            acc_file = self._main_file
        if acc_file == def_file:
            return  # zelfde bestand = binnen de module-grens
        # Normaliseer paden voor vergelijking (basename volstaat: de marker
        # draagt het pad zoals in de use-richting, de def via location.file).
        import os as _os
        def_base = _os.path.basename(str(def_file)) if def_file else def_file
        acc_base = _os.path.basename(str(acc_file)) if acc_file else acc_file
        if def_base and acc_base and def_base == acc_base:
            return
        loc_str = f":{rel_line}" if rel_line else ""
        raise SyntaxError(
            f"internal-ref: field '{field_name}' of struct '{sname}' is private "
            f"to '{def_base}' ({access_kind} in '{acc_base}'{loc_str}). "
            f"Private velden zijn alleen toegankelijk binnen het definierende "
            f"bestand — gebruik een pub fn uit die module."
        )

    def _register_structs(self, program_ast: Any) -> None:
        """First pass: register all struct definitions from AST"""
        for statement in program_ast.statements:
            stmt_type = getattr(statement, 'node_type', None) or type(statement).__name__

            # internal-ref: pub(crate)-fns in dezelfde eerste pass registreren —
            # vóór body-conversie, zodat de call-site-check volledige info heeft.
            fn_def_type = getattr(statement, 'node_type', None) or type(statement).__name__
            if fn_def_type in ('FUNCTION_DEFINITION', 'function_definition') \
                    or type(statement).__name__ == 'FunctionDefinitionNode':
                self._register_crate_fn(statement)
            # internal-ref: `pub use naam`-herexports in dezelfde eerste pass.
            if type(statement).__name__ == 'PubUseNode':
                self._register_pub_use(statement)
            
            # Check for struct definition (multiple ways to detect it)
            # Exclude extern structs - they are declarations only
            is_extern_struct = (
                stmt_type in ('EXTERN_STRUCT_DECLARATION', 'extern_struct_declaration', 'ExternStructDeclarationNode')
            )
            is_struct = (
                stmt_type in ('STRUCT_DEFINITION', 'struct_definition', 'StructDefinitionNode')
                or 'StructDefinition' in str(type(statement))
                or (hasattr(statement, 'name') and hasattr(statement, 'fields') and not hasattr(statement, 'parameters'))
            ) and not is_extern_struct
            
            if is_struct:
                self.struct_registry.register_from_ast(statement)
                # internal-ref fase-2: registreer private velden + definitie-locatie
                # voor de cross-file toegangscheck.
                self._register_priv_info(statement)
                # Also register in ctx.struct_types for method call resolution
                # (e.g., LexerState.new() needs to find LexerState as a type)
                if not hasattr(self.ctx, 'struct_types'):
                    self.ctx.struct_types = {}
                from .ast import StructType
                struct_name = getattr(statement, 'name', None)
                if struct_name:
                    # Build fields list from AST node
                    ast_fields = getattr(statement, 'fields', [])
                    nir_fields = []
                    for f in ast_fields:
                        fname = getattr(f, 'name', f[0] if isinstance(f, (list, tuple)) else str(f))
                        ftype = getattr(f, 'type_annotation', f[1] if isinstance(f, (list, tuple)) else 'i64')
                        nir_type = self._convert_type(ftype) if ftype else PrimitiveTypeNode(PrimitiveType.I64)
                        nir_fields.append((fname, nir_type, len(nir_fields)))
                    st = StructType(name=struct_name, fields=nir_fields)
                    self.ctx.struct_types[struct_name] = st
                    # Track which fields have string type for string comparison detection
                    str_fields = set()
                    for f in ast_fields:
                        fname = getattr(f, 'name', f[0] if isinstance(f, (list, tuple)) else str(f))
                        ftype = getattr(f, 'type_annotation', f[1] if isinstance(f, (list, tuple)) else 'i64')
                        if ftype and ftype.strip().lower() in ('str', 'string'):
                            str_fields.add(fname)
                    if str_fields:
                        self.string_fields[struct_name] = str_fields
                    # internal-ref (F4, NC_RELPTR): rel-velden registreren.
                    # "rel"-annotatie = offset-veld; host-vorm 8B, wire-vorm
                    # 1/2/4B (pack-laag). Bij vlag UIT geen registratie.
                    if self._relptr_enabled():
                        rel = self._rel_fields_registry().setdefault(struct_name, set())
                        for f in ast_fields:
                            fa = getattr(f, 'type_annotation', None)
                            if isinstance(fa, str) and fa.strip() == 'rel':
                                rel.add(getattr(f, 'name', ''))

    def _expr_contains_string_literal(self, expr, depth: int = 0) -> bool:
        """internal-ref: bevat (recursief) een string-literal? Voor print-dispatch
        van ternaries/casts rond string-exprs (legacy IIf)."""
        if depth > 8 or expr is None:
            return False
        cls = type(expr).__name__
        if cls in ('STRING_LITERAL', 'StringLiteralNode'):
            return True
        for attr in ('left', 'right', 'condition', 'then_expr', 'else_expr',
                     'true_expr', 'false_expr', 'operand', 'expression', 'value'):
            child = getattr(expr, attr, None)
            if child is not None and hasattr(child, '__dict__'):
                if self._expr_contains_string_literal(child, depth + 1):
                    return True
        for attr in ('arguments', 'args', 'elements'):
            children = getattr(expr, attr, None)
            if isinstance(children, (list, tuple)):
                for ch in children:
                    if ch is not None and hasattr(ch, '__dict__'):
                        if self._expr_contains_string_literal(ch, depth + 1):
                            return True
        return False

    def _register_enums(self, program_ast: Any) -> None:
        """First pass: register all enum definitions from AST"""
        for statement in program_ast.statements:
            stmt_type = getattr(statement, 'node_type', None) or type(statement).__name__
            
            # Check for enum definition
            is_enum = (
                stmt_type in ('ENUM_DEFINITION', 'enum_definition', 'EnumDefinitionNode')
                or 'EnumDefinition' in str(type(statement))
                or (hasattr(statement, 'name') and hasattr(statement, 'variants'))
            )
            
            if is_enum:
                enum_name = getattr(statement, 'name', None)
                variants = getattr(statement, 'variants', [])
                
                if enum_name and variants:
                    # Build variant dict
                    variant_dict = {}
                    for idx, variant in enumerate(variants):
                        # Variant can be a string or an object with name/value
                        if isinstance(variant, str):
                            variant_dict[variant] = idx
                        elif hasattr(variant, 'name'):
                            vname = variant.name
                            vvalue = getattr(variant, 'value', idx)
                            if vvalue is None:
                                vvalue = idx
                            # Extract actual numeric value from AST nodes like NumberLiteralNode
                            if hasattr(vvalue, 'value') and not isinstance(vvalue, (int, float)):
                                vvalue = vvalue.value
                            # Try to convert string values to int (e.g., "10" -> 10)
                            if isinstance(vvalue, str):
                                try:
                                    vvalue = int(vvalue)
                                except (ValueError, TypeError):
                                    vvalue = idx
                            if not isinstance(vvalue, (int, float)):
                                vvalue = idx
                            variant_dict[vname] = vvalue
                    
                    self.enum_registry[enum_name] = variant_dict
    
    def _register_global_variables(self, program_ast: Any) -> None:
        """Pre-register global variable types in ctx.variables so functions can resolve field access types.
        This MUST be called before function body processing."""
        self._global_var_names = set()  # Track which names are globals
        for stmt in program_ast.statements:
            stmt_type = getattr(stmt, 'node_type', type(stmt).__name__)
            if stmt_type in ('LET_STATEMENT', 'LetStatementNode'):
                name = getattr(stmt, 'name', None)
                type_annotation = getattr(stmt, 'type_annotation', None)
                if name and type_annotation and name.isidentifier():
                    resolved = self._convert_type(type_annotation)
                    if resolved is not None:
                        self.ctx.variables[name] = resolved
                        self._global_var_names.add(name)
                        # Also store raw type annotation for float detection
                        raw_ta = str(type_annotation) if type_annotation else ''
                        self._raw_type_annotations[name] = raw_ta
    
    def _create_main_wrapper(self, statements: List[Any]) -> None:
        """Wrap top-level statements in a main function"""
        self.ctx.current_function = '_noodle_main'
        # Save global variable types before resetting local scope
        saved_globals = {k: v for k, v in self.ctx.variables.items()
                        if k in self._global_var_names}
        self.ctx.variables = {}
        self.ctx.variables.update(saved_globals)
        self.blocks = []
        
        # Create entry block and add to self.blocks IMMEDIATELY
        # so _get_current_block() can find it during statement processing
        entry_block = BasicBlock(label="entry", instructions=[])
        self.blocks.append(entry_block)
        self.ctx.current_block = "entry"

        # Inject _nc_init_globals() call to initialize global arrays before user code runs.
        # Without this, global array variables are NULL pointers, causing segfaults.
        _init_call = CallInst(
            dest=None,
            function=GlobalSymbol(name="_nc_init_globals"),
            arguments=[]
        )
        entry_block.instructions.append(_init_call)

        # Pre-pass: collect all let statements to hoist allocas to entry
        self.ctx.pending_allocas = []
        
        # Process all statements - stop if block becomes terminated
        for stmt in statements:
            # Check if current position is unreachable
            if self.ctx.current_block is None:
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                break
            inst = self._convert_statement(stmt)
            if inst:
                # Get current block (may have changed due to nested structures)
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Add implicit return only if block is not already terminated
        if self.ctx.current_block is not None:
            current = self._get_current_block()
            if current and not self._block_is_terminated(current):
                current.instructions.append(ReturnInst(value=Literal(value=0)))
        
        # Prepend all allocas to entry block (for LLVM mem2reg optimization)
        for alloc_inst in self.ctx.pending_allocas:
            entry_block.instructions.insert(0, alloc_inst)
        
        # NOTE: entry_block is already in self.blocks (added at the top)
        # If other blocks were added during statement processing, entry_block
        # is already at position 0 since it was added first.
        
        # Create main function
        main_func = NIRFunction(
            name='_noodle_main',
            parameters=[],
            return_type=PrimitiveTypeNode(PrimitiveType.I64),
            blocks=self.blocks
        )
        
        self.functions.append(main_func)
    
    # NOO-3455 ---------------------------------------------------------------
    def _normalize_global_init(self, initializer: Any) -> Any:
        """Zelfde literal-folding als de global-constants-verzameling in
        convert(): unary-minus op literal + pure literal-berekening."""
        if (initializer is not None
                and type(initializer).__name__ == 'UnaryExpressionNode'
                and getattr(initializer, 'operator', None) == '-'
                and hasattr(initializer, 'operand')):
            _op = initializer.operand
            if hasattr(_op, 'value') and isinstance(_op.value, (int, float)) \
                    and not isinstance(_op.value, bool):
                initializer = _InitLiteral(_op.value * -1)
        _folded = _fold_const_init(initializer)
        if _folded is not None and not isinstance(_folded, bool):
            initializer = _InitLiteral(_folded)
        return initializer

    def _is_global_expr_init_stmt(self, stmt: Any) -> bool:
        """Top-level let waarvan de initializer alleen at runtime te evalueren
        is (geen getal/string/null/array-literal)."""
        st = getattr(stmt, 'node_type', type(stmt).__name__)
        if st not in ('LET_STATEMENT', 'LetStatementNode'):
            return False
        name = getattr(stmt, 'name', None)
        init = getattr(stmt, 'initializer', None)
        if not name or not name.isidentifier() or init is None:
            return False
        init = self._normalize_global_init(init)
        if hasattr(init, 'value') and isinstance(init.value, (int, float, str)):
            return False
        if getattr(init, 'name', None) in ('null', 'None'):
            return False
        if getattr(init, 'node_type', type(init).__name__) in ('ARRAY_LITERAL', 'ArrayLiteralNode'):
            return False
        return True

    def _create_global_expr_init(self, stmts: List[Any]) -> None:
        """Synthetische `fn __nc_global_expr_init()` met per top-level let een
        toewijzing `X = <initializer>` (bronvolgorde). Conversie via de gewone
        _convert_function_def, dus alle naam-/type-resolutie geldt."""
        loc = getattr(stmts[0], 'location', None)
        from noodle_lang.parser_new import (AssignmentStatementNode, ReturnStatementNode,
                                            FunctionDefinitionNode)
        body = []
        for st in stmts:
            name = st.name
            self._global_var_names.add(name)
            if name not in self.ctx.variables:
                _rt = self._convert_type(getattr(st, 'type_annotation', None))
                if _rt is None:
                    _rt = PrimitiveTypeNode(PrimitiveType.I64)
                self.ctx.variables[name] = _rt
            if getattr(st, 'type_annotation', None) is not None:
                self._raw_type_annotations[name] = str(st.type_annotation)
            body.append(AssignmentStatementNode(name, st.initializer, getattr(st, 'location', loc)))
        body.append(ReturnStatementNode(None, loc))
        node = FunctionDefinitionNode('__nc_global_expr_init', [], 'int64', body, loc)
        self._convert_function_def(node)
    # NOO-3455 ---------------------------------------------------------------

    def _convert_statement(self, node: Any) -> Optional[NIRInstruction]:
        """Convert a .nc statement to NIR instruction(s)"""
        node_type = getattr(node, 'node_type', None) or type(node).__name__
        
        # Dispatch based on node type
        handler = self._get_statement_handler(node_type)
        if handler:
            return handler(node)
        
        # Unknown node type - skip for now
        return None
    
    def _get_statement_handler(self, node_type: str):
        """Get handler function for statement type"""
        handlers = {
            'FUNCTION_DEFINITION': self._convert_function_def,
            'FunctionDefinitionNode': self._convert_function_def,
            'LET_STATEMENT': self._convert_let,
            'LetStatementNode': self._convert_let,
            'ASSIGNMENT_STATEMENT': self._convert_assignment,
            'AssignmentStatementNode': self._convert_assignment,
            'FIELD_ASSIGNMENT': self._convert_field_assignment_stmt,
            'FieldAssignmentNode': self._convert_field_assignment_stmt,
            'IF_STATEMENT': self._convert_if,
            'IfStatementNode': self._convert_if,
            'WHILE_STATEMENT': self._convert_while,
            'WhileStatementNode': self._convert_while,
            'FOR_STATEMENT': self._convert_for,
            'ForStatementNode': self._convert_for,
            'ForInStatementNode': self._convert_for_in,
            'RETURN_STATEMENT': self._convert_return,
            'ReturnStatementNode': self._convert_return,
            'EXPRESSION_STATEMENT': self._convert_expression_stmt,
            'ExpressionStatementNode': self._convert_expression_stmt,
            'BREAK_STATEMENT': self._convert_break,
            'BreakStatementNode': self._convert_break,
            'CONTINUE_STATEMENT': self._convert_continue,
            'ContinueStatementNode': self._convert_continue,
            'RAISE_STATEMENT': self._convert_raise,
            'RaiseStatementNode': self._convert_raise,
            'TRY_STATEMENT': self._convert_try,
            'MatchStatementNode': self._convert_match,
            'TryStatementNode': self._convert_try,
            # NEW: Import statements
            'IMPORT_STATEMENT': self._convert_import,
            'ImportStatementNode': self._convert_import,
            'FOREIGN_IMPORT_STATEMENT': self._convert_foreign_import,
            'ForeignImportStatementNode': self._convert_foreign_import,
            # NEW: Struct definition
            'STRUCT_DEFINITION': self._convert_struct_def,
            'StructDefinitionNode': self._convert_struct_def,
            # NEW: Extern fn declaration
            'EXTERN_FN_DECLARATION': self._convert_extern_fn,
            'ExternFnDeclarationNode': self._convert_extern_fn,
            'EXTERN_STRUCT_DECLARATION': self._convert_extern_struct,
            'ExternStructDeclarationNode': self._convert_extern_struct,
            'EXTERN_CALL_DELEGATE': self._convert_extern_call_delegate,
            'ExternCallDelegateNode': self._convert_extern_call_delegate,
            # NEW: Enum definition
            'ENUM_DEFINITION': self._convert_enum_def,
            'EnumDefinitionNode': self._convert_enum_def,
            # NEW: Class definition (OOP - limited support)
            'CLASS_DEFINITION': self._convert_class_def,
            'ClassDefinitionNode': self._convert_class_def,
            # NEW: Impl block
            'IMPL_BLOCK': self._convert_impl_block,
            'ImplBlockNode': self._convert_impl_block,
            # NEW: Trait definition and trait impl
            'TRAIT_DEFINITION': self._convert_trait_definition,
            'TraitDefinitionNode': self._convert_trait_definition,
            'TRAIT_IMPL': self._convert_trait_impl,
            'TraitImplNode': self._convert_trait_impl,
            # Loop statement (infinite loop: loop { body })
            'LOOP_STATEMENT': self._convert_loop,
            'LoopStatementNode': self._convert_loop,
        }
        return handlers.get(node_type)
    
    # === Statement Converters ===
    
    def _detect_array_params(self, func_node: Any) -> set:
        """Fase C: detect which parameters are used as array bases (param[i])."""
        from noodle_lang.parser_new import ArrayIndexNode, IdentifierNode
        param_names = {p.name for p in func_node.parameters}
        found = set()
        
        def scan(node, visited):
            if id(node) in visited:
                return
            visited.add(id(node))
            if isinstance(node, ArrayIndexNode):
                arr = getattr(node, 'array', None)
                if isinstance(arr, IdentifierNode) and arr.name in param_names:
                    found.add(arr.name)
            if hasattr(node, '__dict__'):
                for attr in vars(node).values():
                    if hasattr(attr, '__dict__'):
                        scan(attr, visited)
                    elif isinstance(attr, list):
                        for item in attr:
                            if hasattr(item, '__dict__'):
                                scan(item, visited)
        
        for stmt in func_node.body:
            scan(stmt, set())
        return found
    
    def _prescan_interproc_raw_params(self, program_ast: Any) -> None:
        """internal-ref: interprocedurale raw-param bewijzing.
        
        Untyped array-params (param zonder type-annotatie, gebruikt als
        arr[i]-base) zijn alleen dan raw pointers (geen +2 NoodleArray-header
        in de GEP) wanneer élke call-site een bewijsbaar raw argument geeft:
        - directe alloc-family call (alloc/noodle_alloc/alloc_bytes)
        - cast-expression
        - identifier gebonden aan een let met alloc-init of *T-annotatie
          (laatste binding in de caller-body telt)
        - identifier die zelf een interproc-raw param van de caller is
          (transitief, fixpoint)
        Method-calls via FieldAccess (impl) zijn niet bewijsbaar → +2.
        Geen call-sites → geen bewijs → conservatief +2 (internal-ref/133).
        """
        ALLOC_FAMILY = {'alloc', 'noodle_alloc', 'alloc_bytes'}
        
        def mangled(fn):
            if getattr(fn, 'trait_name', None) and getattr(fn, 'impl_target', None):
                return f"{fn.impl_target}__{fn.trait_name}__{fn.name}"
            if getattr(fn, 'impl_target', None):
                return f"{fn.impl_target}_{fn.name}"
            return fn.name
        
        def alloc_callee_name(init):
            if type(init).__name__ == 'FunctionCallNode':
                callee = getattr(init, 'callee', None)
                if callee is not None and not hasattr(callee, 'field_name'):
                    return getattr(callee, 'name', '') or ''
            return ''
        
        # 1. Collect function definitions (recursive over statements).
        fns = {}
        def collect_fn(node, visited):
            if node is None or not hasattr(node, '__dict__') or id(node) in visited:
                return
            visited.add(id(node))
            if type(node).__name__ in ('FunctionDefinitionNode', 'FUNCTION_DEFINITION') \
                    or getattr(node, 'node_type', None) in ('FUNCTION_DEFINITION', 'function_definition'):
                try:
                    fns[mangled(node)] = node
                except Exception:
                    pass
            for attr in vars(node).values():
                if hasattr(attr, '__dict__'):
                    collect_fn(attr, visited)
                elif isinstance(attr, list):
                    for item in attr:
                        if hasattr(item, '__dict__'):
                            collect_fn(item, visited)
        for stmt in program_ast.statements:
            collect_fn(stmt, set())
        
        # 2. Per fn: laatste let-binding per naam (annotation, initializer).
        #    Source-volgorde; laatste binding wint (conservatief voor loops).
        def last_let_bindings(fnode):
            bindings = {}
            def scan(node, visited):
                if node is None or not hasattr(node, '__dict__') or id(node) in visited:
                    return
                visited.add(id(node))
                if type(node).__name__ in ('LetStatementNode', 'LET_STATEMENT'):
                    nm = getattr(node, 'name', None)
                    if nm:
                        bindings[nm] = node
                for attr in vars(node).values():
                    if hasattr(attr, '__dict__'):
                        scan(attr, visited)
                    elif isinstance(attr, list):
                        for item in attr:
                            if hasattr(item, '__dict__'):
                                scan(item, visited)
            for stmt in getattr(fnode, 'body', []):
                scan(stmt, set())
            return bindings
        
        # 3. Collect direct-name call sites per caller: callee -> [(caller, args)]
        calls_by_callee = {}
        def collect_calls(fname, fnode):
            def scan(node, visited):
                if node is None or not hasattr(node, '__dict__') or id(node) in visited:
                    return
                visited.add(id(node))
                if type(node).__name__ in ('FunctionDefinitionNode', 'FUNCTION_DEFINITION') \
                        or getattr(node, 'node_type', None) in ('FUNCTION_DEFINITION', 'function_definition'):
                    return  # internal-refb: niet aftakken in geneste fn-defs — hun
                            # call-sites horen bij die fn, niet bij deze caller.
                if type(node).__name__ == 'FunctionCallNode':
                    callee = getattr(node, 'callee', None)
                    cname = ''
                    if callee is not None and not hasattr(callee, 'field_name'):
                        cname = getattr(callee, 'name', '') or ''
                    if cname in fns:
                        calls_by_callee.setdefault(cname, []).append((fname, node))
                for attr in vars(node).values():
                    if hasattr(attr, '__dict__'):
                        scan(attr, visited)
                    elif isinstance(attr, list):
                        for item in attr:
                            if hasattr(item, '__dict__'):
                                scan(item, visited)
            for stmt in getattr(fnode, 'body', []):
                scan(stmt, set())
        
        bindings_by_fn = {}
        for fname, fnode in fns.items():
            bindings_by_fn[fname] = last_let_bindings(fnode)
            collect_calls(fname, fnode)
        
        # internal-ref: top-level statements draaien in de _noodle_main-wrapper —
        # hun call-sites zijn echte call-sites (voorkomt valse raw-bewijzen
        # wanneer een fn alléén vanuit top-level met een handle wordt aangeroepen).
        class _Wrapper:
            def __init__(self, body):
                self.body = body
        wrapper = _Wrapper(list(getattr(program_ast, 'statements', [])))
        bindings_by_fn['_noodle_main'] = last_let_bindings(wrapper)
        collect_calls('_noodle_main', wrapper)
        
        # 4. Fixpoint: raw args bewijzen over call-sites heen.
        raw_params = set()  # (fn_name, param_name)
        
        # internal-ref: *T-param bewijsing (handle-passing detectie). De GEP-
        # classificatie behandelt *T-params vandaag onvoorwaardelijk als raw
        # (geen +2), maar de calling-conventie geeft voor untyped alloc(n)-
        # arrays de HANDLE (header-start) door. Stille verschoven lezingen
        # (array_sum(a,3) -> 10 i.p.v. 60) het gevolg. Spiegel-regel van de
        # raw-bewijsing hierboven: een *T-param die als arr[i]-base wordt
        # gebruikt krijgt alléén dan +2 wanneer ÉLKE zichtbare call-site een
        # bewijsbaar HANDLE-argument geeft:
        #   - identifier gebonden aan een [T]-let (NoodleArray-handle)
        #   - cast-expression rond zo'n identifier (cast geeft de handle
        #     ongewijzigd door — bewezen internal-ref probe_cast)
        #   - identifier die zelf een bewezen handle-param van de caller is
        #     (transitief, fixpoint)
        # Raw call-sites (typed-alloc/cast/`*T`-let/noodle_alloc) en gemengde
        # of onzichtbare sites (methods, indirect) laten de *T-param op de
        # status-quo raw-GEP staan — de legacy-wereld (args.nc e.d.) verandert
        # niet. Symmetrisch aan raw_params: alleen ALL-handle bewijst.
        handle_params = set()  # (fn_name, param_name) -> +2 in de GEP
        PTR_ANNOT_PREFIX = '*'
        
        def arg_is_handle(caller_name, arg):
            # cast rond een identifier: kijk naar de INNER identifier
            if type(arg).__name__ == 'CastExpressionNode':
                inner = getattr(arg, 'expression', None) or getattr(arg, 'operand', None) or getattr(arg, 'value', None)
                if inner is not None:
                    return arg_is_handle(caller_name, inner)
                return False
            if type(arg).__name__ != 'IdentifierNode':
                return False
            nm = getattr(arg, 'name', '')
            # transitief: arg is zelf een bewezen handle-param van de caller
            if (caller_name, nm) in handle_params:
                return True
            letn = bindings_by_fn.get(caller_name, {}).get(nm)
            if letn is not None:
                ta = getattr(letn, 'type_annotation', None)
                if ta is not None and str(ta).startswith('['):
                    return True
                # *T-let is raw (noodle_alloc-afgeleid) → geen handle
            return False
        
        changed = True
        while changed:
            changed = False
            for fname, fnode in fns.items():
                try:
                    aparams = self._detect_array_params(fnode)
                except Exception:
                    continue
                # internal-refb (spiegel van internal-refb): bewijs álle *T-params, niet
                # alleen array-bases — pass-through params (niet zelf
                # geïndexeerd, wel doorgegeven aan callees) zijn nodig voor de
                # transitieve keten (main -> wrapper(*T) -> ps(*T)). De GEP-
                # classificatie consulteert _interproc_handle_params alléén in
                # de *T-param-tak, dus pass-through bewijzen zonder eigen GEP
                # zijn codegen-neutraal.
                ptr_params = [p for p in getattr(fnode, 'parameters', [])
                              if str(getattr(p, 'type_annotation', '') or '').strip().startswith(PTR_ANNOT_PREFIX)]
                if not ptr_params:
                    continue
                sites = calls_by_callee.get(fname, [])
                if not sites:
                    continue  # geen zichtbare call-site → geen bewijs → status quo raw
                param_index = {p.name: i for i, p in enumerate(getattr(fnode, 'parameters', []))}
                for p in ptr_params:
                    if (fname, p.name) in handle_params:
                        continue
                    idx = param_index[p.name]
                    proven = True
                    for caller_name, call_node in sites:
                        args = getattr(call_node, 'arguments', [])
                        if idx >= len(args):
                            proven = False
                            break
                        if not arg_is_handle(caller_name, args[idx]):
                            if __import__('os').environ.get('NOO1911_DEBUG'):
                                print('DBG nooit-handle: %s.%s caller=%s arg=%r' % (fname, p.name, caller_name, args[idx]))
                            proven = False
                            break
                    if proven:
                        handle_params.add((fname, p.name))
                        changed = True
        
        self._interproc_handle_params = handle_params

        def arg_is_raw(caller_name, arg):
            if arg is None:
                return False
            if type(arg).__name__ == 'CastExpressionNode':
                # internal-ref: een cast geeft zijn operand ongewijzigd door
                # (handle-stripping bestaat niet). Alleen dan raw-bewijs als
                # de INNER expressie raw is: alloc-family/noodle_alloc-cast
                # (legacy `alloc(56) as *ArgDef`) blijft raw, maar een cast
                # rond een [T]-let-identifier (NoodleArray-handle) is NIET
                # raw — anders leest de callee verschoven (10 i.p.v. 60).
                inner = getattr(arg, 'expression', None) or getattr(arg, 'operand', None) or getattr(arg, 'value', None)
                if inner is not None:
                    if type(inner).__name__ == 'IdentifierNode':
                        nm_i = getattr(inner, 'name', '')
                        if (caller_name, nm_i) in self._interproc_handle_params:
                            return False
                        letn_i = bindings_by_fn.get(caller_name, {}).get(nm_i)
                        if letn_i is not None:
                            ta_i = getattr(letn_i, 'type_annotation', None)
                            if ta_i is not None and str(ta_i).startswith('['):
                                return False  # [T]-let-handle door cast → geen raw
                        # geen [T]-binding: identifier-cast blijft raw-bewijs
                        return True
                    if type(inner).__name__ == 'CastExpressionNode':
                        return arg_is_raw(caller_name, inner)
                return True
            if alloc_callee_name(arg) in ALLOC_FAMILY:
                return True
            if type(arg).__name__ == 'IdentifierNode':
                nm = getattr(arg, 'name', '')
                # transitief: arg is zelf een interproc-raw param van de caller
                if (caller_name, nm) in raw_params:
                    return True
                letn = bindings_by_fn.get(caller_name, {}).get(nm)
                if letn is not None:
                    ta = getattr(letn, 'type_annotation', None)
                    if ta is not None and str(ta).startswith('*'):
                        return True
                    if ta is None:
                        init = getattr(letn, 'initializer', None)
                        if alloc_callee_name(init) in ALLOC_FAMILY:
                            return True
                return False
            return False
        
        changed = True
        while changed:
            changed = False
            for fname, fnode in fns.items():
                try:
                    aparams = self._detect_array_params(fnode)
                except Exception:
                    continue
                # internal-refb: bewijs álle untyped params, niet alleen array-bases:
                # pass-through params (niet zelf geïndexeerd, wel doorgegeven
                # aan callees) zijn nodig voor de transitieve keten. De GEP-
                # classificatie consulteert _interproc_raw_params alléén voor
                # params in _skip_box_params (= array-bases), dus pass-through
                # bewijzen zijn codegen-neutraal.
                # internal-ref DEFECT 2: het legacy-pointer-idiomeen `fn fill(a: i64)`
                # — scalaire i64-annotatie, wél als arr[i]-base gebruikt — viel
                # buiten de bewijzing (nooit kwalificeerbaar) en kreeg dus ALTIJD
                # conservatief +2, ook als élke call-site raw alloc()-args geeft:
                # de typed/untyped index-dubbelwereld (internal-ref-klasse). Kwalificeer
                # scalaire i64-annotaties die als array-base worden gebruikt mee;
                # *T/[T]-annotaties blijven buiten de prescan (expliciet getypeerd)
                # en overige scalaire annotaties (f64, str, bool, i32, …) niet.
                SCALAR_I64 = {'i64', 'int64', 'int'}
                untyped = [p for p in getattr(fnode, 'parameters', [])
                           if getattr(p, 'type_annotation', None) is None
                           or (p.name in aparams
                               and str(getattr(p, 'type_annotation', '')).strip() in SCALAR_I64)]
                if not untyped:
                    continue
                sites = calls_by_callee.get(fname, [])
                if not sites:
                    continue  # geen call-site → geen bewijs
                param_index = {p.name: i for i, p in enumerate(getattr(fnode, 'parameters', []))}
                for p in untyped:
                    if (fname, p.name) in raw_params:
                        continue
                    idx = param_index[p.name]
                    proven = True
                    for caller_name, call_node in sites:
                        args = getattr(call_node, 'arguments', [])
                        if idx >= len(args):
                            proven = False
                            break
                        if not arg_is_raw(caller_name, args[idx]):
                            if __import__('os').environ.get('NOO155_DEBUG'):
                                print('DBG nooit-raw: %s.%s caller=%s arg=%r' % (fname, p.name, caller_name, args[idx]))
                            proven = False
                            break
                    if proven:
                        raw_params.add((fname, p.name))
                        changed = True
        
        self._interproc_raw_params = raw_params
        
    
    def _detect_reassigned_vars(self, func_node: Any) -> set:
        """internal-ref r12: detect vars die na hun eerste let-declaratie
        opnieuw gebonden worden. Drie normalisatie-vormen in de AST:
        (a) her-assign als LetStatement (zonder 'let'), (b) Expression-
        Statement met BinaryExpression(operator='='), (c) Assignment-
        StatementNode. Alles wat een reeds gedeclareerde naam opnieuw
        bindt = reassign -> mutable box vereist."""
        declared = set()
        found = set()
        for stmt in func_node.body:
            self._scan_reassign(stmt, declared, found, set())
        return found

    def _scan_reassign(self, node: Any, declared: set, found: set, visited: set) -> None:
        from noodle_lang.parser_new import (LetStatementNode, AssignmentStatementNode,
                                            BinaryExpressionNode)
        if node is None or not hasattr(node, '__dict__') or id(node) in visited:
            return
        visited.add(id(node))
        nm = None
        if isinstance(node, LetStatementNode):
            nm = getattr(node, 'name', None)
            if nm and nm in declared:
                found.add(nm)
        elif isinstance(node, AssignmentStatementNode):
            nm = getattr(node, 'target', None)
            if isinstance(nm, str) and nm in declared:
                found.add(nm)
        elif isinstance(node, BinaryExpressionNode) \
                and str(getattr(node, 'operator', '')) == '=':
            # x = expr als expression-statement
            from noodle_lang.parser_new import IdentifierNode
            lhs = getattr(node, 'left', None)
            if isinstance(lhs, IdentifierNode):
                nm = lhs.name
                if nm in declared:
                    found.add(nm)
        if nm:
            declared.add(nm)
        for attr in vars(node).values():
            if hasattr(attr, '__dict__'):
                self._scan_reassign(attr, declared, found, visited)
            elif isinstance(attr, list):
                for item in attr:
                    if hasattr(item, '__dict__'):
                        self._scan_reassign(item, declared, found, visited)

    def _convert_function_def(self, node: Any) -> None:
        """Convert FunctionDefinitionNode to NIRFunction"""
        # SELFHOST-362: Reset per-function fallback field offsets
        self._fallback_field_offsets = {}
        # Name mangling:
        # - if trait_name is set: TypeName$TraitName$method_name (trait impl)
        # - if impl_target is set: TypeName_method_name (regular impl block)
        # - otherwise: just the function name
        if hasattr(node, 'trait_name') and node.trait_name and hasattr(node, 'impl_target') and node.impl_target:
            mangled_name = f"{node.impl_target}__{node.trait_name}__{node.name}"
        elif hasattr(node, 'impl_target') and node.impl_target:
            mangled_name = f"{node.impl_target}_{node.name}"
        else:
            mangled_name = node.name

        # Save outer function state (critical for nested function definitions)
        # Without this, a nested _convert_function_def call overwrites self.blocks
        # and corrupts the outer function's IR (causing premature ret 0, lost blocks)
        saved_state = {
            'blocks': self.blocks,
            'current_block': self.ctx.current_block,
            'current_function': self.ctx.current_function,
            'variables': dict(self.ctx.variables),
            'loop_stack': list(self.ctx.loop_stack),
            'pending_allocas': list(getattr(self.ctx, 'pending_allocas', [])),
            'parameter_names': set(getattr(self, 'parameter_names', set())),
            'allocated_vars': set(getattr(self, 'allocated_vars', set())),
            'var_types': dict(getattr(self, 'var_types', {})),
            'mangled_names': dict(getattr(self, 'mangled_names', {})),
            'original_to_unique': dict(self.ctx.original_to_unique),
        }

        self.ctx.current_function = mangled_name
        
        # internal-ref: let-initializers per functie bijhouden voor
        # _is_float_operand-transitiviteit. `let freq = accesses / age_hours`
        # (unannotated, auto-float) gaf print(freq) → print_int omdat de
        # identifier zelf geen float-type had; via de initializer-keten
        # (age_hours is f64) is de print-dispatch nu correct.
        self._current_let_inits = {}
        def _collect_lets_1042(n, _visited):
            if n is None or not hasattr(n, '__dict__') or id(n) in _visited:
                return
            _visited.add(id(n))
            if type(n).__name__ in ('LetStatementNode', 'LET_STATEMENT'):
                _nm = getattr(n, 'name', None)
                if _nm:
                    self._current_let_inits[_nm] = getattr(n, 'initializer', None)
            for _a in vars(n).values():
                if hasattr(_a, '__dict__'):
                    _collect_lets_1042(_a, _visited)
                elif isinstance(_a, list):
                    for _it in _a:
                        if hasattr(_it, '__dict__'):
                            _collect_lets_1042(_it, _visited)
        for _stmt in getattr(node, 'body', []) or []:
            _collect_lets_1042(_stmt, set())
        
        # Track current function parameters for for-in iterable resolution
        self._current_params = set()
        
        # Save ONLY global variable types before resetting local scope
        # Do NOT save locals from previous function (causes name conflicts)
        saved_globals = {k: v for k, v in self.ctx.variables.items()
                        if k in self._global_var_names}
        self.ctx.variables = {}
        self.ctx.variables.update(saved_globals)
        
        # Reset original-to-unique mapping for new function scope
        self.ctx.original_to_unique = {}
        
        self.ctx.loop_stack = []
        self.blocks = []
        
        # Create entry block
        entry_block = BasicBlock(label="entry", instructions=[])
        self.blocks.append(entry_block)
        self.ctx.current_block = "entry"
        
        # Initialize pending_allocas for hoisting to entry block
        self.ctx.pending_allocas = []
        
        # Process parameters
        params = []
        impl_target = getattr(node, 'impl_target', None)
        
        # Fase C pre-pass: detect which params are used as array bases (arr[i]).
        # These params are pointers — skip box (no MemoryRef/load needed).
        array_params = self._detect_array_params(node)
        for ap in array_params:
            self._skip_box_params.add(ap)
        # internal-ref r12: pre-scan REASSIGNED vars. `let found: *SqlRow =
        # null_ptr()` bindt skip_box direct aan het call-result-register
        # (`found` IS dan %t_62673). Een latere her-assign `found = row`
        # probeert dan naar dat VALUE-register te storen (SSA-conflict:
        # "'%t_62673' defined with type 'i64' but expected 'ptr'"). C-semantiek
        # = mutable box: geef reassigned pointer-vars alsnog een pointer-slot
        # (alloca i8*/%S*) zodat her-assign gewoon store't. Spiegel van de
        # bestaande skip_box_params-logica (die hetzelfde doet voor params).
        self._reassigned_vars = self._detect_reassigned_vars(node)
        for param in node.parameters:
            param_type = self._convert_type(param.type_annotation)
            # Track string-typed parameters for string comparison detection
            param_type_str = getattr(param, 'type_annotation', None)
            if param_type_str and param_type_str.strip().lower() in ('str', 'string'):
                self.ctx.string_vars.add(param.name)
            # Track f64/float-typed parameters for float print detection
            if param_type_str and param_type_str.strip().lower() in ('f64', 'float', 'double'):
                self.ctx.float_vars.add(param.name)
            # If this is 'self' in an impl method and has no type annotation,
            # register the impl target name for method resolution but use i64
            # as the LLVM type (NoodleCore passes structs as opaque i64 handles)
            if param.name == 'self' and param.type_annotation is None and impl_target:
                # Resolve impl_target to StructType for proper GEP field resolution
                resolved_self = self._resolve_type_to_struct(impl_target)
                self.ctx.variables[param.name] = resolved_self if resolved_self else impl_target
                param_type = PrimitiveTypeNode(PrimitiveType.I64)  # Proper NIRType, not string
            else:
                # Never pass None as param_type - default to i64 for compiled binary safety
                if param_type is None:
                    # internal-ref: interproceduraal bewezen raw-param (élke call-site
                    # geeft alloc-afgeleid/*T argument) → PointerType i64, zelfde
                    # klasse als getypeerd `*i64`-param: skip_box + raw-GEP (geen
                    # +2 header). Anders conservatief i64 + NoodleArray-GEP (+2).
                    if (self.ctx.current_function, param.name) in self._interproc_raw_params:
                        param_type = PointerType(pointee_type=PrimitiveTypeNode(primitive=PrimitiveType.I64))
                    else:
                        param_type = PrimitiveTypeNode(PrimitiveType.I64)
                self.ctx.variables[param.name] = param_type
            # Parameters are their own unique name (never renamed)
            self.ctx.original_to_unique[param.name] = param.name
            self._current_params.add(param.name)
            # Track raw type annotation for array/float detection
            param_ta = getattr(param, 'type_annotation', None)
            if param_ta:
                self._raw_type_annotations[param.name] = str(param_ta)
                # internal-ref: [float]-array-params registreren per functie.
                # nc_to_c kent op NIR-niveau het elementtype niet meer (param
                # wordt i64) maar de internal-ref call-wrap moet WETEN dat een
                # GEP-load op deze base al IEEE754-bits bevat — anders
                # dubbel-_nc_to_float op al-float bits (4.6e18-rommel).
                _ptas = str(param_ta).lower()
                if _ptas.startswith('[') and ('float' in _ptas or 'f64' in _ptas or 'f32' in _ptas or 'double' in _ptas):
                    self._float_array_params.setdefault(self.ctx.current_function, set()).add(param.name)
            params.append(Parameter(
                type=param_type,
                register=Register(name=param.name)
            ))
        
        # Process body statements
        for stmt in node.body:
            inst = self._convert_statement(stmt)
            if inst:
                # Add instruction to current block (might have changed due to if/while)
                current_block = self._get_current_block()
                if current_block and not self._block_is_terminated(current_block):
                    current_block.instructions.append(inst)
        
        # Ensure last block has a terminator (add ret with default value if needed)
        # Only if we have reachable code (current_block is not None)
        if self.blocks and self.ctx.current_block is not None:
            last_block = self.blocks[-1]
            if not self._block_is_terminated(last_block):
                # Get return type and create appropriate default value
                return_type = self._convert_type(node.return_type)
                # Check for void: None, or PrimitiveTypeNode with primitive=VOID
                is_void = return_type is None
                if not is_void and hasattr(return_type, 'primitive'):
                    is_void = return_type.primitive == PrimitiveType.VOID
                if is_void:
                    default_value = None  # void return
                else:
                    # Return appropriate default for the type
                    default_value = Literal(value=0)  # Default to 0 for all non-void types
                last_block.instructions.append(ReturnInst(value=default_value))
        
        # HOIST ALL ALLOCAS TO ENTRY BLOCK
        # This allows LLVM's mem2reg pass to promote them to registers
        if hasattr(self.ctx, 'pending_allocas'):
            for alloc_inst in reversed(self.ctx.pending_allocas):
                entry_block.instructions.insert(0, alloc_inst)
        
        # Create NIR function
        return_type = self._convert_type(node.return_type)
        # Never pass None as return_type - default to i64 for compiled binary safety
        if return_type is None:
            return_type = PrimitiveTypeNode(PrimitiveType.I64)
        # Track if function returns str (for LLVM string concat detection)
        is_str_return = False
        if node.return_type:
            rt = str(node.return_type).strip().lower()
            is_str_return = rt in ('str', 'string')
        nir_func = NIRFunction(
            name=mangled_name,
            parameters=params,
            return_type=return_type,
            blocks=self.blocks,
            is_string_return=is_str_return,
            is_pub=bool(getattr(node, 'is_pub', False)),  # internal-ref
            is_crate=bool(getattr(node, 'is_crate', False)),  # internal-ref
        )
        
        # internal-ref: registreer str-returning functies voor print-dispatch
        if is_str_return:
            if not hasattr(self, 'functions_is_str_return'):
                self.functions_is_str_return = set()
            # registreer zowel mangled als originele naam
            self.functions_is_str_return.add(mangled_name)
            self.functions_is_str_return.add(node.name)
        
        self.functions.append(nir_func)

        # Register function parameter count for call_arg_fix (self-arg detection)
        self.func_param_counts[mangled_name] = len(params)
        
        # Register return type for type inference (let x = func())
        if return_type is not None:
            self.func_return_types[mangled_name] = return_type
            # Also register with original name (before mangling) for cross-function lookup
            if hasattr(node, 'name') and node.name:
                self.func_return_types[node.name] = return_type
        
        # Restore outer function state (critical for nested function definitions)
        self.blocks = saved_state['blocks']
        self.ctx.current_block = saved_state['current_block']
        self.ctx.current_function = saved_state['current_function']
        self.ctx.variables = saved_state['variables']
        self.ctx.loop_stack = saved_state['loop_stack']
        self.ctx.pending_allocas = saved_state['pending_allocas']
        self.ctx.original_to_unique = saved_state['original_to_unique']
        self.parameter_names = saved_state['parameter_names']
        self.allocated_vars = saved_state['allocated_vars']
        self.var_types = saved_state['var_types']
        self.mangled_names = saved_state['mangled_names']
        
        return None
    
    def _convert_let(self, node: Any) -> Optional[AllocInst]:
        """Convert LetStatementNode to AllocInst + optional StoreInst
        
        IMPORTANT: Allocas are hoisted to entry block for LLVM mem2reg optimization.
        """
        var_name = node.name
        
        # UNIQUE NAME FIX: If this variable name already exists, generate a unique name
        # This handles cases like multiple `let result = ...` in different scopes
        if var_name in self.ctx.variables:
            counter = 1
            while f"{var_name}{counter}" in self.ctx.variables:
                counter += 1
            var_name = f"{var_name}{counter}"
        
        var_type = self._convert_type(node.type_annotation)
        
        # internal-ref FIX: _convert_type(None) returns I64 (not None), so the
        # alloc()→PointerType inference further down never ran for untyped
        # `let d = alloc(n)`. The var stayed I64 and main-locale GEP reads
        # classified it as NoodleArray (+2 header) while the buffer is RAW
        # (internal-ref/131/133: alloc() = raw; +2 alleen voor echte
        # NoodleArrays/array-literals/[T]-params). Narrow fix at AST level:
        # untyped alloc-family initializer ⇒ PointerType(i64), identiek aan
        # getypeerd `let d: *i64 = alloc(n)` (zelfde skip_box/GEP-pad).
        has_no_annotation = (node.type_annotation is None)
        if has_no_annotation and getattr(node, 'initializer', None) is not None:
            _init = node.initializer
            if type(_init).__name__ == 'FunctionCallNode':
                _callee = getattr(_init, 'callee', None)
                _cname = ''
                if _callee is not None and not hasattr(_callee, 'field_name'):
                    _cname = getattr(_callee, 'name', '') or ''
                if _cname in ('alloc', 'noodle_alloc', 'alloc_bytes'):
                    var_type = PointerType(pointee_type=PrimitiveTypeNode(primitive=PrimitiveType.I64))
                    # internal-ref: typed-alloc initializer alloc(T, n) → var_type =
                    # PointerType(T). De lowering in _convert_function_call
                    # zet CallInst.result_type; hier vóór de call-conversie kan
                    # dat nog niet, dus leid het type direct af van de arg-node
                    # (zelfde naam-lijst als daar).
                    if _cname == 'alloc' and len(getattr(_init, 'arguments', [])) == 2:
                        _targ = _init.arguments[0]
                        _tspec = None
                        _tcls = type(_targ).__name__
                        if _tcls == 'IdentifierNode':
                            _tspec = str(getattr(_targ, 'name', '') or '')
                        elif _tcls == 'UnaryExpressionNode' and str(getattr(_targ, 'operator', '')) == '*':
                            _tspec = '*' + str(getattr(getattr(_targ, 'operand', None), 'name', '') or '')
                        if _tspec:
                            _KNOWN = {'i8', 'i16', 'i32', 'i64', 'int',
                                      'f16', 'f32', 'f64', 'float', 'double', 'bool'}
                            _base = _tspec.lstrip('*')
                            if _base in _KNOWN or self.struct_registry.has(_base):
                                _ty = self._convert_type(_tspec)
                                if _ty is not None:
                                    # buffer-var = pointer-naar-T (raw, geen box)
                                    _pt = _ty.pointee_type if isinstance(_ty, PointerType) else _ty
                                    var_type = PointerType(pointee_type=_pt)
                                    # dtype-tracking voor index-toegang-typecheck
                                    try:
                                        self._typed_alloc_vars[node.name] = _tspec
                                    except AttributeError:
                                        self._typed_alloc_vars = {node.name: _tspec}
        
        # === internal-ref FIX D: untyped let-typeclassificatie ===
        # Het inferentie-blok hieronder draaide NOOIT voor literal/expr-
        # initializers: _convert_type(None) geeft I64 terug (internal-ref), dus
        # var_type was al gezet en de string_vars/float_vars-registratie
        # werd overgeslagen. Gevolg: let naam = "Hav" en let x = 1.5*2
        # bleven ongeclassificeerd → print(naam) gaf het pointer-adres als
        # getal (stil fout). Registreer de typeklasse expliciet bij untyped
        # let; keten-inferentie (let b = a waarbij a al geregistreerd) meegenomen.
        if has_no_annotation and getattr(node, 'initializer', None) is not None:
            _init180 = node.initializer
            _it180 = type(_init180).__name__
            if _it180 == 'StringLiteralNode':
                self.ctx.string_vars.add(var_name)
            elif _it180 == 'NumberLiteralNode' and isinstance(getattr(_init180, 'value', None), float):
                self.ctx.float_vars.add(var_name)
            elif _it180 == 'IdentifierNode':
                _in180 = getattr(_init180, 'name', '')
                if _in180 in self.ctx.string_vars:
                    self.ctx.string_vars.add(var_name)
                elif _in180 in self.ctx.float_vars:
                    self.ctx.float_vars.add(var_name)
            elif _it180 == 'BinaryExpressionNode':
                # alleen +/concat-exprs met string-literal zijn string-result
                # (internal-ref: nc_strlen("x") als call mag NIET string worden —
                # P17-segv: print_str(int) — de arg-literal zegt niks over
                # het retourtype van de call).
                if self._expr_contains_string_literal(_init180):
                    self.ctx.string_vars.add(var_name)
                elif self._is_float_operand(_init180):
                    self.ctx.float_vars.add(var_name)

            elif _it180 == 'StructInstantiationNode':
                # internal-ref: untyped `let o = Outer{...}` kreeg var_type=I64
                # (internal-ref: _convert_type(None)->I64) waardoor het
                # inferentieblok hieronder (guard `var_type is None`) NOOIT
                # draaide. Gevolg: elke struct-literal ging als i64 door het
                # leven -> _resolve_field_access_type faalt -> internal-ref-fallback
                # GEP met PrimitiveType.I64-placeholder -> nested veld-toegang
                # leest pointervals / schrijft naar verkeerde basis.
                _sname926 = getattr(_init180, 'struct_name', None)
                if _sname926 and getattr(self, 'struct_registry', None) \
                        and self.struct_registry.has(_sname926):
                    # var_type NIET zetten: de box blijft een 8-byte i64-slot
                    # (LLVM-backend verwacht dat; internal-ref v1 gaf %Outer-typed
                    # box -> "defined with type %Outer but expected i64").
                    # Alleen de raw-annotatie registreren zodat
                    # _resolve_field_access_type (Case 1) het struct-type
                    # vindt en de GEP-chain correct against het slot werkt.
                    self._raw_type_annotations[var_name] = _sname926
                    # internal-ref (F4): zelfde registratie-route voor het
                    # rel-veld van de instantie (demotie op de box).
                    # (Inactief: host-layout legacy, zie let-pad-comment.)
                    # _sf926 = self._rel_fields_registry().get(_sname926)
                    # if _sf926:
                    #     if not hasattr(self, '_rel_box_vars'):
                    #         self._rel_box_vars = set()
                    #     self._rel_box_vars.add(var_name)
            else:
                if self._is_float_operand(_init180):
                    self.ctx.float_vars.add(var_name)

        # internal-ref (F4, NC_RELPTR): typed `let o: Outer = Outer{...}` van een
        # struct met rel-veld  box-demotie (size 1), zodat de C-generator
        # de struct direct alloceert i.p.v. een 8B-box met pointer.
        # (Verwijderd: host-layout blijft legacy - Goose par.11 "loading yields
        # an ordinary T&". De pack/verify-laag draagt de offset-vorm.)
        # Type inference: if no type annotation but has initializer, infer type
        if var_type is None and hasattr(node, 'initializer') and node.initializer:
            init = node.initializer
            init_type = type(init).__name__
            
            # Address-of operator returns pointer type
            if init_type == 'UnaryExpressionNode' and hasattr(init, 'operator') and init.operator == '&':
                # Get the type of the operand
                operand = init.operand
                if hasattr(operand, 'name'):
                    operand_type = self.ctx.variables.get(operand.name)
                    if operand_type:
                        # Pointer to the operand's type
                        var_type = PointerType(pointee_type=operand_type)
                    else:
                        # Unknown operand type - default to i64*
                        var_type = PointerType(pointee_type=PrimitiveTypeNode(primitive=PrimitiveType.I64))
                else:
                    # Unknown operand - default to i64*
                    var_type = PointerType(pointee_type=PrimitiveTypeNode(primitive=PrimitiveType.I64))
            
            # Number literal — detect float vs int from Python value type
            elif init_type == 'NumberLiteralNode':
                raw_val = getattr(node.initializer, 'value', 0)
                if isinstance(raw_val, float):
                    var_type = PrimitiveTypeNode(primitive=PrimitiveType.F64)
                    self.ctx.float_vars.add(var_name)
                else:
                    var_type = PrimitiveTypeNode(primitive=PrimitiveType.I64)
            
            # Boolean literal
            elif init_type == 'BooleanLiteralNode':
                var_type = PrimitiveTypeNode(primitive=PrimitiveType.BOOL)
            
            # String literal
            elif init_type == 'StringLiteralNode':
                var_type = PrimitiveTypeNode(primitive=PrimitiveType.I64)  # String as pointer
                self.ctx.string_vars.add(var_name)
            
            # String concatenation: "a" + "b" → string variable
            elif init_type == 'BinaryExpressionNode':
                op = getattr(node.initializer, 'operator', '') or getattr(node.initializer, 'op', '')
                if op == '+':
                    left = getattr(node.initializer, 'left', None)
                    left_type = getattr(left, 'node_type', None) or type(left).__name__ if left else ''
                    if left_type in ('StringLiteralNode', 'STRING_LITERAL'):
                        var_type = PrimitiveTypeNode(primitive=PrimitiveType.I64)
                        self.ctx.string_vars.add(var_name)
            
            # Struct instantiation (e.g., Point{x: 42, y: 99})
            elif init_type == 'StructInstantiationNode':
                struct_name = getattr(node.initializer, 'struct_name', None)
                if struct_name and hasattr(self, 'struct_registry') and self.struct_registry and self.struct_registry.has(struct_name):
                    var_type = self.struct_registry.get(struct_name)

            # Binary expression — infer from operands (float if any operand is float)
            elif init_type == 'BinaryExpressionNode':
                if self._is_float_operand(node.initializer):
                    var_type = PrimitiveTypeNode(primitive=PrimitiveType.F64)
        
        # If still unknown and has initializer, convert expression to check for GEPInst
        # This handles cases like: let ptr2 = ptr + 2 (which becomes GEP)
        # Cache the result to avoid double conversion (which causes duplicate GEPs)
        cached_init_value = None
        if var_type is None and hasattr(node, 'initializer') and node.initializer:
            cached_init_value = self._convert_expression(node.initializer)
            if isinstance(cached_init_value, GEPInst):
                # GEP returns pointer to source_type
                var_type = PointerType(pointee_type=cached_init_value.source_type)
        
        # Try to infer type from CallInst result (e.g. let x = create_module())
        if var_type is None and cached_init_value is not None:
            # Use type name check to avoid import shadowing CallInst at line 932
            if type(cached_init_value).__name__ == 'CallInst':
                func_name = getattr(cached_init_value.function, 'name', '')
                # 0. alloc() → PointerType — array allocation
                # Fase E: If type annotation already set var_type (e.g. f64[] → PointerType(F64)),
                # keep it. Only default to I64 if no type annotation was parsed.
                # internal-ref: alloc()=raw (internal-ref/131/133) — PointerType zorgt
                # ervoor dat de GEP-classificatie (main-locale reads) de var
                # als raw pointer behandelt (geen +2 header-adjust).
                if func_name in ('alloc', 'noodle_alloc'):
                    if not isinstance(var_type, PointerType):
                        var_type = PointerType(pointee_type=PrimitiveTypeNode(primitive=PrimitiveType.I64))
                # 1. Check func_return_types registry (most reliable)
                ret_type = self.func_return_types.get(func_name)
                if ret_type is not None:
                    # Resolve string type names to StructType
                    if isinstance(ret_type, str):
                        resolved = self._resolve_type_to_struct(ret_type)
                        var_type = resolved if resolved else ret_type
                    else:
                        var_type = ret_type
                # 2. Fallback: guess from naming patterns (TypeName_new, etc.)
                if var_type is None and hasattr(self, 'struct_registry') and func_name:
                    for stype in self.struct_registry.structs.values():
                        sname = stype.name if hasattr(stype, 'name') else str(stype)
                        if func_name == f'{sname}_new' or func_name == f'{sname}_create' or \
                           func_name == f'create_{sname}' or func_name == f'{sname}_init' or \
                           func_name == f'make_{sname}' or func_name.endswith(f'_{sname}_new'):
                            var_type = stype
                            break
        
        # Default to i64 if still unknown
        if var_type is None:
            var_type = PrimitiveTypeNode(PrimitiveType.I64)
        
        # Track variable
        self.ctx.variables[var_name] = var_type
        
        # Track raw type annotation for float-array element type detection
        raw_ta = getattr(node, 'type_annotation', None)
        if raw_ta:
            self._raw_type_annotations[var_name] = str(raw_ta)
        
        # CRITICAL: Update original-to-unique mapping so that identifier
        # references like `return node` resolve to this latest binding.
        self.ctx.original_to_unique[node.name] = var_name
        
        # Track string-typed variables for string concat detection
        if hasattr(node, 'type_annotation') and node.type_annotation in ('string', 'str', 'String'):
            self.ctx.string_vars.add(var_name)
        # internal-ref: Track string-array variables (e.g., [str]) so that arr[i] == "x"
        # is detected as string comparison, not integer/char comparison.
        if hasattr(node, 'type_annotation') and node.type_annotation:
            ta = str(node.type_annotation).strip().lower()
            if ta in ('[str]', '[string]', 'str[]', 'string[]'):
                self.ctx.string_vars.add(var_name)
        # Track f64-typed variables for float print detection
        if hasattr(node, 'type_annotation') and node.type_annotation in ('f64', 'float', 'double'):
            self.ctx.float_vars.add(var_name)
        
        # Create allocation with type info
        # Calculate allocation size based on type:
        # - StructType: flattened_field_count * 8 bytes (nested structs expanded)
        # - Pointer to struct: 8 bytes (just the pointer)
        # - PointerType (array): NO box — direct bind to call result
        # - Everything else: 8 bytes (default i64)
        from noodlecore.nir.ast import StructType as ASTStructType
        
        # Type-aware: arrays (PointerType from alloc()) don't need a box.
        # The variable IS the pointer, not a box containing a pointer.
        # internal-ref: MAAR alleen als er een initializer IS die de pointer
        # direct bindt (alloc()/call/GEP). Een kale declaratie
        # `let level_str: *int8` (later toegekend via `level_str = "X"`)
        # heeft WEL een box nodig: een pointer-slot waarin gestored wordt.
        # Zonder box: "use of undefined value '%level_str'".
        has_ptr_binding_init = (
            isinstance(var_type, PointerType)
            and hasattr(node, 'initializer') and node.initializer is not None
        )
        skip_box = has_ptr_binding_init
        # internal-ref r12: reassigned pointer-vars krijgen ALTIJD een box —
        # directe binding aan call-result is immutable (SSA), her-assign
        # zou naar een value-register storen. (noodledb_sharding found/row.)
        if skip_box and node.name in getattr(self, '_reassigned_vars', set()):
            skip_box = False
        # internal-ref fix3 (dominance-familie, 17 modules): een skip_box-
        # pointer-let BINNEN control-flow (non-entry block) bindt direct
        # aan het SSA-temp van de initializer (call/cast). NC-lets zijn
        # function-scoped: de bron gebruikt de var ook ná het if/while-
        # blok (noodledb_sql_parser: `inode` in het INTERVAL-pad — ret in
        # de error-tak; `gs698_universe` — gebruik in de else-tak van
        # `if gs698_done == 0`). C-backend: stil OK (function-scope
        # int64_t). LLVM SSA: def-blok domineert de use-blokken niet ->
        # "Instruction does not dominate all uses" (mass-compile 17x).
        # Zelfde remedie als r12: box (alloca+store) i.p.v. SSA-binding;
        # de alloca wordt gehoist naar entry (pending_allocas) en
        # domineert alles. -O3/mem2reg promoot het slot terug waar
        # mogelijk. Alleen voor non-entry blocks: entry-lets hebben per
        # definitie alle uses ná de def (dominance gegarandeerd).
        if skip_box and getattr(self.ctx, 'current_block', 'entry') != 'entry':
            skip_box = False
        
        if not skip_box:
            # internal-ref (F4): struct met rel-veld  scalar-demotie (size 8,
            # alloc_type None), zodat de C-generator de struct-scalar-vorm
            # kiest (GEP werkt direct op de var i.p.v. via *box-deref).
            # (Inactief: host-layout blijft legacy - Goose par.11.)
            _rel_scalar = False
            if isinstance(var_type, PointerType):
                # Pointer-slot: 8-byte box die de pointer bevat
                alloc_size = 8
            else:
                alloc_size = 8
                if isinstance(var_type, ASTStructType) and hasattr(var_type, 'fields') and var_type.fields:
                    if hasattr(var_type, 'flattened_field_count'):
                        alloc_size = var_type.flattened_field_count() * 8
                    else:
                        alloc_size = len(var_type.fields) * 8
            
            dest = Register(name=var_name)
            alloc = AllocInst(dest=dest, size=Literal(value=alloc_size),
                              alloc_type=None if _rel_scalar else var_type)
            
            # Add to pending allocas list (will be prepended to entry block)
            if hasattr(self.ctx, 'pending_allocas'):
                self.ctx.pending_allocas.append(alloc)
        
        # If there's an initializer, return a store instruction
        if hasattr(node, 'initializer') and node.initializer:
            # Reuse cached value from type inference to avoid duplicate GEP generation
            value = cached_init_value if cached_init_value is not None else self._convert_expression(node.initializer)
            
            # Type-aware: for array variables (skip_box), bind directly.
            # The variable IS the pointer — no box alloc, no store.
            if skip_box:
                # If value is an instruction, emit it first
                if isinstance(value, (CallInst, ArithmeticInst, ICmpInst, GEPInst)):
                    current_block = self._get_current_block()
                    if current_block:
                        # Fase E: propagate element type to alloc() CallInst
                        # so C codegen knows the correct C type (double*, int32_t*, etc.)
                        if isinstance(value, CallInst) and isinstance(var_type, PointerType):
                            value.result_type = var_type
                        current_block.instructions.append(value)
                    # Register the var name as alias to the call result register.
                    # All references to 'arr' will resolve to the actual pointer register.
                    self.ctx.original_to_unique[var_name] = value.dest.name
                    return None  # No store needed — arr IS the pointer
                elif isinstance(value, Register):
                    # Already a register — direct alias
                    self.ctx.original_to_unique[var_name] = value.name
                    return None
                # Fallback: still need a store (shouldn't happen for arrays)
            
            # If value is an instruction, emit it first
            if isinstance(value, (CallInst, ArithmeticInst, ICmpInst, GEPInst)):
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(value)
                value = value.dest
            elif isinstance(value, MemoryRef):
                # Only load if MemoryRef comes from a GEP (field access).
                # Identifier MemoryRef (variable reference) should NOT be loaded —
                # the address IS the value (pointer to allocated memory).
                if isinstance(value.address, Register) and value.address.name.startswith('gep'):
                    load_dest = self.ctx.new_temp(prefix="ld")
                    load = LoadInst(dest=load_dest, address=value)
                    current_block = self._get_current_block()
                    if current_block:
                        current_block.instructions.append(load)
                    value = load_dest
                else:
                    # Identifier MemoryRef — use the variable address directly.
                    # internal-ref drager 3: MAAR alleen als de bron géén 8-byte
                    # pointer-box is. Bij `let ktbl: *SqlTable = table` in een
                    # non-entry block (fix3: skip_box uit) is `%table` zelf een
                    # box (AllocInst 8B) — de WAARDE van de let is de box-
                    # inhoud (de pointer), niet het box-adres. Zonder load
                    # ontstond `store [%ktbl], %table` en emitte nc_to_c
                    # `*ktbl = table` = box-adres → garbage SqlTable* →
                    # internal-ref-klasse SEGV/heap-overflow. Check: de identifier
                    # resolvest naar een var die als PointerType in een box
                    # leeft (geen gep, wél pointer-getypeerd in ctx.variables).
                    _src_reg = value.address if isinstance(value.address, Register) else None
                    _src_name = _src_reg.name if _src_reg is not None else ''
                    _src_var_type = self.ctx.variables.get(_src_name) if _src_name else None
                    _src_is_ptr = isinstance(_src_var_type, PointerType)
                    if _src_is_ptr:
                        load_dest = self.ctx.new_temp(prefix="ld")
                        load = LoadInst(dest=load_dest, address=value)
                        current_block = self._get_current_block()
                        if current_block:
                            current_block.instructions.append(load)
                        value = load_dest
                    else:
                        value = value.address
            
            ptr = MemoryRef(address=Register(name=var_name))
            return StoreInst(address=ptr, value=value)
        
        return None  # No initialization needed
    
    def _convert_assignment(self, node: Any) -> StoreInst:
        """Convert AssignmentStatementNode to StoreInst
        
        IMPORTANT: If the value is a CallInst, we must emit it to the current block
        first and use only the destination register.
        """
        var_name = node.target
        # Resolve original name to unique NIR name (handles re-bound variables)
        var_name = self.ctx.original_to_unique.get(var_name, var_name)
        # internal-ref FIX: Transitive resolution for skip_box aliases
        for _ in range(5):
            next_name = self.ctx.original_to_unique.get(var_name)
            if next_name is None or next_name == var_name:
                break
            var_name = next_name
        # internal-ref: schrijven naar een ongedeclareerde target was eveneens
        # stil (store naar niet-bestaand alloca -> nc_to_c 'undeclared memref'
        # of null-reg). Harde fout, tenzij in legacy-mode.
        if getattr(self, '_undeclared_ident_mode', 'strict') != 'legacy':
            _known = getattr(self, '_known_value_names', None) or set()
            _arity = getattr(self, '_fn_arity_info', None) or {}
            if (var_name not in self.ctx.variables
                    and var_name not in getattr(self, '_global_var_names', set())
                    and var_name not in _known
                    and var_name not in _arity):
                raise self._undeclared_identifier_error(
                    node.target, getattr(node, 'location', None), kind='assign')
        value = self._convert_expression(node.value)
        var_type = self.ctx.variables.get(var_name, PrimitiveTypeNode(PrimitiveType.I64))
        
        # If value is an instruction (CallInst, ArithmeticInst, ICmpInst, GEPInst), emit it first
        if isinstance(value, (CallInst, ArithmeticInst, ICmpInst, GEPInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(value)
            # Use the destination register as the value
            value = value.dest
        elif isinstance(value, MemoryRef):
            # Only load if MemoryRef comes from a GEP (field access).
            # Identifier MemoryRef (variable reference) should NOT be loaded.
            if isinstance(value.address, Register) and value.address.name.startswith('gep'):
                load_dest = self.ctx.new_temp(prefix="ld")
                load = LoadInst(dest=load_dest, address=value)
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(load)
                value = load_dest
            else:
                # Identifier MemoryRef — use the variable address directly.
                # internal-ref drager 4: MAAR alleen als de bron géén 8-byte
                # pointer-box is (fix3 boxt pointer-lets in non-entry
                # blocks). Bij `g_ndb220_sub_err = buf` is `%buf` zelf een
                # box (AllocInst 8B, PointerType) — de toegewezen WAARDE is
                # de box-inhoud (de pointer), niet het box-adres. Zonder
                # load ontstond `store [%g_ndb220_sub_err], %buf` en emitte
                # nc_to_c `_g_g_ndb220_sub_err = buf` = box-adres -> alle
                # internal-ref over-arity-foutberichten waren garbage bytes
                # (_h-run 4nov: 7 nieuwe fails, TOTAL 10 i.p.v. 3). Zelfde
                # check als drager 3 (let-init-pad), nu op het assign-pad.
                _src_reg = value.address if isinstance(value.address, Register) else None
                _src_name = _src_reg.name if _src_reg is not None else ''
                _src_var_type = self.ctx.variables.get(_src_name) if _src_name else None
                _src_is_ptr = isinstance(_src_var_type, PointerType)
                if _src_is_ptr:
                    load_dest = self.ctx.new_temp(prefix="ld")
                    load = LoadInst(dest=load_dest, address=value)
                    current_block = self._get_current_block()
                    if current_block:
                        current_block.instructions.append(load)
                    value = load_dest
                else:
                    value = value.address
        
        ptr = MemoryRef(address=Register(name=var_name))
        return StoreInst(address=ptr, value=value)
    
    def _convert_field_assignment_stmt(self, node: Any) -> Optional[StoreInst]:
        """Convert FieldAssignmentNode (obj.field = value) to GEP + Store"""
        # Get field info
        obj = node.object  # The object (e.g., 'p')
        field_name = node.field_name  # The field name (e.g., 'x')
        value = node.value  # The value to assign (e.g., 10)
        
        # Convert object to register
        if hasattr(obj, 'name') and not hasattr(obj, 'array'):
            # Simple identifier (e.g. node, p) — resolve to NIR register
            # NOTE: ArrayIndexNode also has no 'name', but we check 'array' to
            # distinguish it from simple identifiers.
            # Resolve original name to unique NIR name
            resolved = self.ctx.original_to_unique.get(obj.name, obj.name)
            # internal-ref FIX: Transitive resolution for skip_box aliases.
            for _ in range(5):
                next_name = self.ctx.original_to_unique.get(resolved)
                if next_name is None or next_name == resolved:
                    break
                resolved = next_name
            obj_reg = Register(name=resolved)
        elif hasattr(obj, 'array'):
            # ArrayIndexNode (e.g. items[i]): generate GEP for address, NO load.
            # BUGFIX: Calling _convert_expression would emit a Load, giving us
            # the VALUE at items[i] instead of the ADDRESS. For field stores
            # (items[i].field = x), we need the address to chain a GEP onto.
            obj_reg = self._convert_array_index_addr(obj)
        elif hasattr(obj, 'field_name') and hasattr(obj, 'object'):
            # internal-ref: geneste field-lvalue (o.inner.a = 7). De parent-chain
            # (o.inner) converteert naar een MemoryRef naar het SLOT
            # (&outer.inner). De instantiator slaat geneste structs als
            # POINTER op in dat slot — de oude code gebruikte het
            # slot-adres direct als GEP-basis, waardoor de store de
            # parent-pointer zelf overschreef (stil corrupt: alle latere
            # lezingen geven garbage). Fix: eerst de pointer LADEN uit het
            # slot, die geladen waarde is de basis voor de laatste GEP.
            ref = self._convert_field_access(obj)
            if isinstance(ref, MemoryRef):
                ld_dest = self.ctx.new_temp(prefix="chain_ld")
                load = LoadInst(dest=ld_dest, address=ref)
                cb = self._get_current_block()
                if cb:
                    cb.instructions.append(load)
                obj_reg = ld_dest if isinstance(ld_dest, Register) else Register(name=ld_dest)
            else:
                obj_reg = ref
        else:
            obj_reg = self._convert_expression(obj)
        
        # Convert value
        value_result = self._convert_expression(value)
        if isinstance(value_result, (ArithmeticInst, ICmpInst, CallInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(value_result)
            value_result = value_result.dest
        elif isinstance(value_result, MemoryRef):
            # internal-ref: LAADT de waarde — ook voor Identifier-MemoryRef.
            # De oude 7355faee-logica gebruikte value_result.address direct
            # (het box-adres van reassigned pointer-vars), waardoor een
            # field-write `node.children = cnode` de heap-BOX (8-byte
            # calloc-slot) i.p.v. de pointer zelf opslaat. De executor leest
            # het veld raw terug (internal-ref-aanname) → garbage (internal-ref).
            # De load laat de C-backend beslissen over de juiste representatie:
            #   - boxed var  → *var (deref box, levert de echte pointer)
            #   - raw var    → *var op int64-slot (zelfde C-vorm)
            # Var-assign (regel ~4290) en _convert_index_assignment laden
            # al onvoorwaardelijk; dit brengt het field-pad op één lijn.
            load_dest = self.ctx.new_temp(prefix="ld")
            load = LoadInst(dest=load_dest, address=value_result)
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(load)
            value_result = load_dest
        
        # Get struct type from context
        # BUGFIX: For ArrayIndexNode (items[i].field = x), we need the type
        # of the ARRAY VARIABLE (items), not of the ArrayIndexNode itself.
        if hasattr(obj, 'array'):
            # ArrayIndexNode: get name from the array identifier
            inner = obj.array
            if hasattr(inner, 'name'):
                obj_name = inner.name
            else:
                obj_name = None
        elif hasattr(obj, 'name'):
            obj_name = obj.name
        else:
            obj_name = None
        # Resolve to unique name for type lookup
        orig_obj_name = obj_name
        if obj_name:
            obj_name = self.ctx.original_to_unique.get(obj_name, obj_name)
        obj_type = self.ctx.variables.get(obj_name) if obj_name else None
        
        # internal-ref: If the resolved name doesn't have a type, try the original name.
        # Skip_box aliasing (let node = ...) can cause the resolved unique name
        # (e.g., "node5") to not be in variables, but the original ("node") is.
        if obj_type is None and orig_obj_name:
            obj_type = self.ctx.variables.get(orig_obj_name)
        
        # Resolve string type name to StructType (e.g., "LexerState" stored for 'self' params)
        if isinstance(obj_type, str) and hasattr(self.ctx, 'struct_types'):
            struct_from_registry = self.ctx.struct_types.get(obj_type)
            if struct_from_registry and isinstance(struct_from_registry, StructType):
                obj_type = struct_from_registry
        
        # Unwrap pointer type: if obj is *Struct, get the StructType for GEP
        resolved_type = obj_type
        if isinstance(obj_type, PointerType):
            resolved_type = obj_type.pointee_type
        
        # SELFHOST-041: If type not resolved, try to find struct by field name.
        # This handles cases where the variable's type was overwritten by a later
        # binding with the same name (e.g., `let op: *NIROperand = ...` then later
        # `let op: *int8 = ...` — the unique name mapping points to the wrong one).
        # internal-ref FIX: Prefer the struct whose name matches the variable's declared type.
        # The old code picked the FIRST struct with a matching field name, which could
        # be the wrong one (e.g., SqlToken.int_val=4 instead of AstNode.int_val=3).
        if not isinstance(resolved_type, StructType) and field_name and hasattr(self, 'struct_registry') and self.struct_registry:
            # Try to find the declared type name from original variable binding
            declared_type_name = None
            if obj_name and obj_name in self.ctx.variables:
                vtype = self.ctx.variables[obj_name]
                if isinstance(vtype, str):
                    declared_type_name = vtype
                elif isinstance(vtype, PointerType) and isinstance(vtype.pointee_type, str):
                    declared_type_name = vtype.pointee_type
            
            # First pass: exact type name match
            if declared_type_name:
                for stype in self.struct_registry.structs.values():
                    if hasattr(stype, 'name') and stype.name == declared_type_name:
                        if hasattr(stype, 'flattened_field_index') and stype.flattened_field_index(field_name) is not None:
                            resolved_type = stype
                            break
            
            # Second pass: fallback to first struct with matching field (old behavior)
            if not isinstance(resolved_type, StructType):
                for stype in self.struct_registry.structs.values():
                    if hasattr(stype, 'flattened_field_index') and stype.flattened_field_index(field_name) is not None:
                        resolved_type = stype
                        break
        
        # Generate GEP
        if isinstance(resolved_type, StructType):
            field_idx = resolved_type.flattened_field_index(field_name)
            if field_idx is not None:
                # internal-ref fase-2: priv-veld schrijf-toegangscheck.
                self._check_field_privacy(resolved_type, field_name, node, access_kind="write")
                gep_dest = self.ctx.new_temp(prefix="gep")
                gep = GEPInst(
                    dest=gep_dest,
                    base_ptr=obj_reg,
                    source_type=resolved_type,
                    indices=[Literal(value=0), Literal(value=field_idx)]
                )
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(gep)
                
                # Store to field address
                # internal-ref (F4): rel-veld host-vorm = rauwe pointer (Goose:
                # "loading yields an ordinary T&"); de 1/2/4B-offsetvorm
                # ontstaat in de pack/verify-laag (nc_rel_pack_*). Registry
                # registreert het veld voor F5-store-checks.
                return StoreInst(address=MemoryRef(address=gep_dest), value=value_result)
        
        # Fallback: direct store to register
        # SELFHOST-362: Instead of corrupting the pointer, generate a GEP with
        # a per-variable running offset. This ensures fields are stored at
        # incrementing offsets even when the struct type is unknown.
        if not hasattr(self, '_fallback_field_offsets'):
            self._fallback_field_offsets = {}  # var_name → next_offset
        field_offset = self._fallback_field_offsets.get(obj_name, 0)
        self._fallback_field_offsets[obj_name] = field_offset + 1
        
        gep_dest = self.ctx.new_temp(prefix="gep")
        gep = GEPInst(
            dest=gep_dest,
            base_ptr=obj_reg,
            source_type=resolved_type,  # May be None, that's OK for flat_i64
            indices=[Literal(value=0), Literal(value=field_offset)]
        )
        current_block = self._get_current_block()
        if current_block:
            current_block.instructions.append(gep)
        return StoreInst(address=MemoryRef(address=gep_dest), value=value_result)
    
    def _is_rel_field(self, stype: Any, field_name: str) -> bool:
        """internal-ref (F4): is dit veld gedeclareerd als `rel T<N>`? Alleen bij
        NC_RELPTR=1 en alleen voor bekende structs. `stype` wat binnenkomt
        kan str | StructType | None zijn. (F5-store-checks; de host-vorm
        blijft rauwe pointer - Goose par.11.)"""
        reg = self._rel_fields_registry()
        if not reg:
            return False
        name = None
        if hasattr(stype, 'name'):
            name = getattr(stype, 'name', None)
        elif isinstance(stype, str):
            name = stype
        if not name:
            return False
        fields = reg.get(name)
        return bool(fields and field_name in fields)

    def _emit_rel_field_store(self, field_gep_name, root_reg, value_result,
                              node: Any) -> StoreInst:
        """internal-ref (F4): gereserveerd voor F5 (store-geometrie-checks).

        De host-vorm van een rel-veld is een rauwe pointer-slot (Goose par.11:
        "Loading one yields an ordinary T&"); de 1/2/4B-offsetvorm leeft in
        de pack/verify-laag (nc_rel_pack_* in nc_to_c.py / nc_runtime_min.c).
        Deze lowering wordt in F5 (root-inferentie) aangevuld met de
        same-array-root-check bij store. Nu: niet-actief (raise bij
        aanroep zodat stille no-ops onmogelijk zijn).
        """
        raise NotImplementedError(
            "internal-ref F4: rel-store lowering is F5-scope; host-vorm is raw")

    def _convert_field_assignment_as_expr(self, node: Any) -> Optional[StoreInst]:
        """Convert FieldAssignmentNode when used as expression (inside ExpressionStatement)"""
        return self._convert_field_assignment_stmt(node)
    
    def _convert_if(self, node: Any) -> None:
        """
        Convert IfStatementNode to ConditionalBranchInst + blocks.
        
        .nc:
            if (x > 0) {
                print("positive")
            } else {
                print("negative")
            }
        
        NIR blocks:
            entry: br.cond %cond, then_block, else_block
            then_block: call @print("positive"), br end_block
            else_block: call @print("negative"), br end_block
            end_block: (continue)
        
        IMPORTANT: If all branches terminate (return/break/continue), no end block
        is created and subsequent code is unreachable.
        """
        # Generate block labels
        then_label = self.ctx.new_block("if_then")
        else_label = self.ctx.new_block("if_else")
        end_label = self.ctx.new_block("if_end")
        
        # Convert condition in current block
        condition = self._convert_expression(node.condition)
        
        # If condition is an instruction (CallInst, ArithmeticInst, ICmpInst), emit it first
        if isinstance(condition, (CallInst, ArithmeticInst, ICmpInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(condition)
            # Use the destination register as the condition
            condition = condition.dest
        
        # BUGFIX: If condition is a MemoryRef (e.g. from struct field access
        # like `if ast.has_limit`), we must emit a Load to get the VALUE,
        # not the address. Without this, the C codegen uses the field address
        # as the boolean — which is always non-zero (always true).
        if isinstance(condition, MemoryRef):
            current_block = self._get_current_block()
            load_reg = self.ctx.new_temp(prefix="cond_load")
            load_inst = LoadInst(dest=load_reg, address=condition)
            if current_block:
                current_block.instructions.append(load_inst)
            condition = load_reg
        
        # Add conditional branch to current block
        # Note: We return None because this generates multiple blocks
        # The caller needs to handle the current block properly
        
        # Determine if we have an else branch
        # else_branch can be: None, a list of statements, or a single IfStatementNode (else-if chain)
        if node.else_branch is None:
            has_else = False
            else_stmts = []
        elif isinstance(node.else_branch, list):
            has_else = len(node.else_branch) > 0
            else_stmts = node.else_branch
        else:
            # Single IfStatementNode (else-if chain)
            has_else = True
            else_stmts = [node.else_branch]
        
        # If no else, use end_label as false target
        false_target = else_label if has_else else end_label
        
        # Create conditional branch instruction
        cond_br = ConditionalBranchInst(
            condition=condition,
            true_target=then_label,
            false_target=false_target
        )
        
        # Store the current block reference
        current_block = self._get_current_block()
        if current_block:
            current_block.instructions.append(cond_br)
        
        # Create then block
        then_block = BasicBlock(label=then_label, instructions=[])
        self.blocks.append(then_block)
        self.ctx.current_block = then_label
        
        # Process then body - stop if block becomes terminated
        # internal-ref: Only stop for ReturnInst (return/break/continue make subsequent
        # code unreachable). A BranchInst in the current block is normal after a
        # nested if-else chain — the block was set as the merge point and should
        # continue receiving statements. Previously checking for BranchInst too,
        # which caused the outer loop to silently drop statements after nested ifs.
        then_aborted = False  # Track if processing was aborted due to unreachable code
        for stmt in node.then_branch:
            # Check if current position is unreachable
            if self.ctx.current_block is None:
                then_aborted = True
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                # Only abort for return/break/continue, not for branches
                last_inst = current.instructions[-1] if current.instructions else None
                if isinstance(last_inst, ReturnInst):
                    break
                # BranchInst or ConditionalBranchInst: keep going, the current
                # block is a merge point from a nested if
                inst = self._convert_statement(stmt)
                if inst:
                    current2 = self._get_current_block()
                    if current2:
                        current2.instructions.append(inst)
                continue
            inst = self._convert_statement(stmt)
            if inst:
                # Get current block (may have changed due to nested structures)
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Track if then branch terminates
        # If processing was aborted (current_block = None), all paths in then body terminate
        # IMPORTANT: After processing then body, ctx.current_block may point to a DIFFERENT
        # block than then_block (e.g., a nested if's merge block). We must check the ACTUAL
        # current block for termination, not the original then_block.
        then_current = self._get_current_block()
        then_terminated = then_aborted or (
            then_current is not None and self._block_is_terminated(then_current)
        ) or (then_current is None and then_aborted)
        
        # Add unconditional branch to end (if not already terminated)
        # Only if processing wasn't aborted (otherwise there's no path to end)
        if not then_terminated and not then_aborted and then_current is not None:
            then_current.instructions.append(BranchInst(target=end_label))
        
        # Create else block (if exists)
        else_terminated = False
        else_aborted = False
        if has_else:
            else_block = BasicBlock(label=else_label, instructions=[])
            self.blocks.append(else_block)
            self.ctx.current_block = else_label
            
            # Process else body - stop if block becomes terminated
            for stmt in else_stmts:
                # Check if current position is unreachable
                if self.ctx.current_block is None:
                    else_aborted = True
                    break
                current = self._get_current_block()
                if current and self._block_is_terminated(current):
                    # internal-ref: Only abort for ReturnInst, not BranchInst
                    last_inst = current.instructions[-1] if current.instructions else None
                    if isinstance(last_inst, ReturnInst):
                        break
                    # BranchInst: merge point from nested if, keep going
                    inst = self._convert_statement(stmt)
                    if inst:
                        current2 = self._get_current_block()
                        if current2:
                            current2.instructions.append(inst)
                    continue
                inst = self._convert_statement(stmt)
                if inst:
                    # Get current block (may have changed due to nested structures)
                    current = self._get_current_block()
                    if current:
                        current.instructions.append(inst)
            
            # Track if else branch terminates
            # If processing was aborted (current_block = None), all paths in else body terminate
            # IMPORTANT: After processing else body (which may contain nested if/else-if chains),
            # ctx.current_block may point to a DIFFERENT block than else_block.
            # We must check the ACTUAL current block for termination.
            else_current = self._get_current_block()
            else_terminated = else_aborted or (
                else_current is not None and self._block_is_terminated(else_current)
            ) or (else_current is None and else_aborted)
            
            # Add unconditional branch to end
            # Only if processing wasn't aborted (otherwise there's no path to end)
            if not else_terminated and not else_aborted and else_current is not None:
                else_current.instructions.append(BranchInst(target=end_label))
        
        # Check if all branches terminate (making end block unreachable)
        # IMPORTANT: If there's no else branch, the false path goes to end_label
        # So even if then terminates, end is reachable via false path
        if has_else:
            all_branches_terminate = then_terminated and else_terminated
        else:
            # No else - false branch goes to end, so end is always reachable
            all_branches_terminate = False
        
        # Only create end block if at least one branch can reach it
        if not all_branches_terminate:
            # Create end block (merge point)
            end_block = BasicBlock(label=end_label, instructions=[])
            self.blocks.append(end_block)
            self.ctx.current_block = end_label
        else:
            # All branches terminate - mark current position as unreachable
            # by setting current_block to None (will prevent further code generation)
            self.ctx.current_block = None
        
        return None
    
    def _get_current_block(self) -> Optional[BasicBlock]:
        """Get the current basic block being built"""
        if self.ctx.current_block:
            for block in self.blocks:
                if block.label == self.ctx.current_block:
                    return block
        return None
    
    def _block_is_terminated(self, block: BasicBlock) -> bool:
        """Check if a block already has a terminator instruction"""
        if not block.instructions:
            return False
        last_inst = block.instructions[-1]
        return isinstance(last_inst, (BranchInst, ConditionalBranchInst, ReturnInst))
    
    def _get_expression_type(self, node: Any) -> Any:
        """Get the type of an expression node for type-based decisions.
        
        Returns a type object (StructType, PrimitiveTypeNode, PointerType, etc.)
        or None if the type cannot be determined.
        """
        # Identifier node - look up in variables
        if hasattr(node, 'name') and not hasattr(node, 'field_name'):
            var_type = self.ctx.variables.get(node.name)
            if var_type is not None:
                return var_type
            
            # Check if the name is a known struct type (e.g., LexerState.new())
            # This handles static method calls like TypeName.method()
            if hasattr(self.ctx, 'struct_types'):
                struct_type = self.ctx.struct_types.get(node.name)
                if struct_type is not None:
                    return struct_type
        
        # Field access node - resolve the struct type
        if hasattr(node, 'field_name') and hasattr(node, 'object'):
            obj_type = self._get_expression_type(node.object)
            if obj_type is None:
                return None
            # Unwrap pointer type
            from .ast import PointerType as PtrType
            if isinstance(obj_type, PtrType):
                obj_type = obj_type.pointee_type
            # Look up the field in the struct
            if hasattr(obj_type, 'fields'):
                for field_info in obj_type.fields:
                    if field_info[0] == node.field_name:
                        return field_info[1] if len(field_info) >= 2 else None
            return obj_type
        
        # Dereference node (*ptr)
        if hasattr(node, 'operand') and hasattr(node, 'operator'):
            if node.operator == '*':
                inner = self._get_expression_type(node.operand)
                from .ast import PointerType as PtrType2
                if isinstance(inner, PtrType2):
                    return inner.pointee_type
                return inner
        
        return None
    
    def _convert_while(self, node: Any) -> None:
        """
        Convert WhileStatementNode to loop blocks.
        
        The key insight: body statements should be added to whichever block
        is current at the time of conversion. Nested whiles will create
        new blocks and update ctx.current_block, so subsequent statements
        go to the right place.
        """
        # Generate block labels
        check_label = self.ctx.new_block("while_check")
        body_label = self.ctx.new_block("while_body")
        exit_label = self.ctx.new_block("while_exit")
        
        # Jump from current block to check block
        current_block = self._get_current_block()
        if current_block and not self._block_is_terminated(current_block):
            current_block.instructions.append(BranchInst(target=check_label))
        
        # Push loop context for break/continue
        self.ctx.push_loop(continue_target=check_label, break_target=exit_label)
        
        # Create check block
        check_block = BasicBlock(label=check_label, instructions=[])
        self.blocks.append(check_block)
        self.ctx.current_block = check_label
        
        # Evaluate condition
        # NOTE: _convert_expression may create new blocks (e.g., for short-circuit && / ||).
        # After evaluation, ctx.current_block may point to a different block than check_block.
        # We must use the CURRENT block for appending instructions, not the saved check_block.
        condition = self._convert_expression(node.condition)
        
        # Get the CURRENT block (may differ from check_block due to short-circuit evaluation)
        cond_block = self._get_current_block()
        
        # If condition is an instruction (CallInst, ArithmeticInst, ICmpInst), emit it first
        if isinstance(condition, (CallInst, ArithmeticInst, ICmpInst)):
            if cond_block:
                cond_block.instructions.append(condition)
            condition = condition.dest
        
        # Conditional branch — append to the current block (after any short-circuit blocks)
        if cond_block:
            cond_block.instructions.append(ConditionalBranchInst(
                condition=condition,
                true_target=body_label,
                false_target=exit_label
            ))
        
        # Create body block
        body_block = BasicBlock(label=body_label, instructions=[])
        self.blocks.append(body_block)
        self.ctx.current_block = body_label
        
        # Track where we need to add the back-jump
        # This is the last block of the body (might be body_block or a nested block)
        blocks_before_body = len(self.blocks)
        
        # Process body statements - stop if block becomes terminated
        for stmt in node.body:
            # Check if current position is unreachable
            if self.ctx.current_block is None:
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                break
            inst = self._convert_statement(stmt)
            if inst:
                # Add to current block (which might have changed due to nested loops)
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Find the last block in the body (where we need the back-jump)
        # It's either body_block or the last block created by nested structures
        last_body_block = self.blocks[-1]
        
        # But we need to skip exit blocks from nested loops
        # The last non-exit block that doesn't have a terminator
        for block in reversed(self.blocks[blocks_before_body-1:]):
            if not self._block_is_terminated(block):
                last_body_block = block
                break
        
        # Add back-jump to check block if not terminated
        if not self._block_is_terminated(last_body_block):
            last_body_block.instructions.append(BranchInst(target=check_label))
        
        # Pop loop context
        self.ctx.pop_loop()
        
        # Create exit block
        exit_block = BasicBlock(label=exit_label, instructions=[])
        self.blocks.append(exit_block)
        self.ctx.current_block = exit_label
        
        return None
    
    def _convert_loop(self, node: Any) -> None:
        """
        Convert LoopStatementNode to infinite loop blocks (while true).
        
        loop { body }
        
        NIR blocks:
            entry: br loop_body
            loop_body: body...
                       br loop_body  (back-jump if not terminated)
            loop_exit: (target for break)
        """
        # Generate block labels
        body_label = self.ctx.new_block("loop_body")
        exit_label = self.ctx.new_block("loop_exit")
        
        # Jump from current block to body
        current_block = self._get_current_block()
        if current_block and not self._block_is_terminated(current_block):
            current_block.instructions.append(BranchInst(target=body_label))
        
        # Push loop context for break/continue
        # continue goes back to body, break goes to exit
        self.ctx.push_loop(continue_target=body_label, break_target=exit_label)
        
        # Create body block
        body_block = BasicBlock(label=body_label, instructions=[])
        self.blocks.append(body_block)
        self.ctx.current_block = body_label
        
        # Process body statements
        blocks_before_body = len(self.blocks)
        for stmt in node.body:
            if self.ctx.current_block is None:
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                break
            inst = self._convert_statement(stmt)
            if inst:
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Find last non-terminated block in body for back-jump
        last_body_block = self.blocks[-1]
        for block in reversed(self.blocks[blocks_before_body - 1:]):
            if not self._block_is_terminated(block):
                last_body_block = block
                break
        
        # Add back-jump to body if not terminated
        if not self._block_is_terminated(last_body_block):
            last_body_block.instructions.append(BranchInst(target=body_label))
        
        # Pop loop context
        self.ctx.pop_loop()
        
        # Create exit block
        exit_block = BasicBlock(label=exit_label, instructions=[])
        self.blocks.append(exit_block)
        self.ctx.current_block = exit_label
        
        return None
    
    def _convert_for(self, node: Any) -> None:
        """
        Convert ForStatementNode to loop blocks.
        
        .nc:
            for (let i = 0; i < 10; i = i + 1) {
                print(i)
            }
        
        NIR blocks:
            entry: alloc %i, store 0 -> %i
                   br check_block
            check_block: %cond = icmp.lt %i, 10
                         br.cond %cond, body_block, exit_block
            body_block: call @print(%i)
                        br update_block
            update_block: %tmp = add %i, 1
                          store %tmp -> %i
                          br check_block
            exit_block: (continue)
        """
        # Generate block labels
        check_label = self.ctx.new_block("for_check")
        body_label = self.ctx.new_block("for_body")
        update_label = self.ctx.new_block("for_update")
        exit_label = self.ctx.new_block("for_exit")
        
        # Process initializer in current block (e.g., i = 0 or let i = 0)
        # The initializer may be a BinaryExpressionNode (operator '=') if the
        # parser produces "i = 0" rather than an AssignmentStatementNode.
        if node.initializer:
            # If the loop variable doesn't have an alloca yet, create one.
            # This happens with C-style for loops: "for i = 0; ..." (no `let`).
            init_node = node.initializer
            if (hasattr(init_node, 'operator') and init_node.operator == '='
                    and hasattr(init_node.left, 'name')):
                loop_var = init_node.left.name
                if loop_var not in self.ctx.variables:
                    # Allocate the loop variable
                    dest = Register(name=loop_var)
                    alloc_inst = AllocInst(dest=dest, size=Literal(value=1))
                    current_block = self._get_current_block()
                    if current_block:
                        current_block.instructions.append(alloc_inst)
                    self.ctx.variables[loop_var] = dest

            elif type(init_node).__name__ == 'LetStatementNode':
                # internal-ref fix: `for (let i = 3; ...)` — the parser wraps the
                # init in a LetStatementNode. Reuse the regular let lowering
                # (alloc + store) instead of silently dropping the initializer.
                let_result = self._convert_let(init_node)
                if isinstance(let_result, StoreInst):
                    cb = self._get_current_block()
                    if cb:
                        cb.instructions.append(let_result)

            init_result = self._convert_expression(node.initializer)
            # _convert_expression returns a StoreInst for assignments but does
            # NOT add it to any block — we must append it ourselves.
            current_block = self._get_current_block()
            if current_block:
                if isinstance(init_result, StoreInst):
                    current_block.instructions.append(init_result)
                elif isinstance(init_result, (ArithmeticInst, ICmpInst, CallInst, LoadInst)):
                    current_block.instructions.append(init_result)
        
        # Jump from current block to check block
        current_block = self._get_current_block()
        if current_block and not self._block_is_terminated(current_block):
            current_block.instructions.append(BranchInst(target=check_label))
        
        # Push loop context - continue goes to update block
        self.ctx.push_loop(continue_target=update_label, break_target=exit_label)
        
        # Create check block
        check_block = BasicBlock(label=check_label, instructions=[])
        self.blocks.append(check_block)
        self.ctx.current_block = check_label
        
        # Evaluate condition
        condition = self._convert_expression(node.condition)
        
        # If condition is an instruction (CallInst, ArithmeticInst, ICmpInst), emit it first
        if isinstance(condition, (CallInst, ArithmeticInst, ICmpInst)):
            check_block.instructions.append(condition)
            condition = condition.dest
        
        # Conditional branch: if true -> body, if false -> exit
        check_block.instructions.append(ConditionalBranchInst(
            condition=condition,
            true_target=body_label,
            false_target=exit_label
        ))
        
        # Create body block
        body_block = BasicBlock(label=body_label, instructions=[])
        self.blocks.append(body_block)
        self.ctx.current_block = body_label
        
        # Process body statements - stop if block becomes terminated
        for stmt in node.body:
            # Check if current position is unreachable
            if self.ctx.current_block is None:
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                break
            inst = self._convert_statement(stmt)
            if inst:
                # Add to current block (which might have changed due to nested structures)
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Jump to update block (if not already terminated)
        # Check the CURRENT block (which may differ from body_block if the body
        # contained nested control flow like an inner loop — the inner loop's
        # exit block becomes current_block, and THAT needs the fall-through branch).
        current = self._get_current_block()
        if current and not self._block_is_terminated(current):
            current.instructions.append(BranchInst(target=update_label))
        if not self._block_is_terminated(body_block):
            body_block.instructions.append(BranchInst(target=update_label))
        
        # Create update block
        update_block = BasicBlock(label=update_label, instructions=[])
        self.blocks.append(update_block)
        self.ctx.current_block = update_label
        
        # Process update statement (e.g., i = i + 1)
        # The update is parsed as a BinaryExpressionNode (operator '='),
        # NOT an AssignmentStatementNode — so _convert_statement returns None.
        # Use _convert_expression which handles the '=' operator (line ~3108).
        if node.update:
            update_result = self._convert_expression(node.update)
            # _convert_expression returns a StoreInst for assignments but does
            # NOT add it to any block — we must append it ourselves.
            update_block = self._get_current_block()
            if update_block and isinstance(update_result, StoreInst):
                update_block.instructions.append(update_result)
            elif update_block and isinstance(update_result, (ArithmeticInst, ICmpInst, CallInst, LoadInst)):
                update_block.instructions.append(update_result)
        
        # Jump back to check
        if not self._block_is_terminated(update_block):
            update_block.instructions.append(BranchInst(target=check_label))
        
        # Pop loop context
        self.ctx.pop_loop()
        
        # Create exit block
        exit_block = BasicBlock(label=exit_label, instructions=[])
        self.blocks.append(exit_block)
        self.ctx.current_block = exit_label
        
        return None
    
    def _convert_for_in(self, node: Any) -> None:
        """Convert ForInStatementNode (Python-style for-in) to while loop.
        
        for item in items { body }
        
        Desugars to:
            let __idx = 0
            while __idx < len(items) {
                let item = items[__idx]
                body
                __idx = __idx + 1
            }
        
        Special case: for i in start..end { body } desugars to:
            let i = start
            while i < end {
                body
                i = i + 1
            }
        """
        # Check if iterable is a range expression (BinaryExpressionNode with "..")
        iterable_node = node.iterable
        iterable_nt = getattr(iterable_node, 'node_type', None) or type(iterable_node).__name__
        if iterable_nt in ('BINARY_EXPRESSION', 'BinaryExpressionNode') and getattr(iterable_node, 'operator', '') == '..':
            # Convert NC range syntax (a..b) to same path as range(a, b)
            # This enables OpenMP parallelisation via _convert_for_in_range_call
            start_node = getattr(iterable_node, 'left', None)
            stop_node = getattr(iterable_node, 'right', None)
            # Temporarily set node.iterable to look like a range() call
            node._range_start = start_node
            node._range_stop = stop_node
            return self._convert_for_in_range_call(node, is_nc_range=True)
        
        # === OPT-003: range() call fast path — lower to counter loop, no array ===
        # for i in range(stop) or range(start, stop) or range(start, stop, step)
        # desugars to: i = start; while i < stop { body; i += step }
        # This avoids allocating an N-element array just for iteration.
        if iterable_nt in ('FUNCTION_CALL', 'FunctionCallNode') and not getattr(node, '_opt003_skip_range', False):
            callee = getattr(iterable_node, 'callee', None)
            callee_name = ''
            if callee is not None:
                callee_name = getattr(callee, 'name', '')
            if callee_name == 'range':
                return self._convert_for_in_range_call(node)
        
        # Generate block labels
        check_label = self.ctx.new_block("for_in_check")
        body_label = self.ctx.new_block("for_in_body")
        update_label = self.ctx.new_block("for_in_update")
        exit_label = self.ctx.new_block("for_in_exit")
        
        # Create index variable: let __idx = 0
        idx_name = self.ctx.new_temp(prefix="idx").name
        idx_var = Register(name=idx_name)
        
        # Allocate and initialize index
        current_block = self._get_current_block()
        if current_block:
            alloc = AllocInst(dest=idx_var, size=Literal(value=8), alloc_type=PrimitiveTypeNode(PrimitiveType.I64))
            current_block.instructions.append(alloc)
            store = StoreInst(address=MemoryRef(address=idx_var), value=Literal(value=0))
            current_block.instructions.append(store)
        
        # Track the index variable
        self.ctx.variables[idx_name] = PrimitiveTypeNode(PrimitiveType.I64)
        self.ctx.original_to_unique[idx_name] = idx_name
        
        # Pre-allocate the loop variable in the pre-loop block so it dominates
        # both the loop body and the exit block. Without this, the loop variable
        # only exists in for_in_body causing SSA dominance errors when used after
        # the loop (in for_in_exit).
        item_name = node.var_name
        item_var = Register(name=item_name)
        if current_block:
            item_alloc = AllocInst(dest=item_var, size=Literal(value=8), alloc_type=PrimitiveTypeNode(PrimitiveType.I64))
            current_block.instructions.append(item_alloc)
        if not hasattr(self, 'allocated_vars'):
            self.allocated_vars = set()
        self.allocated_vars.add(item_name)
        self.ctx.variables[item_name] = PrimitiveTypeNode(PrimitiveType.I64)
        self.ctx.original_to_unique[item_name] = item_name
        
        # === OPT-001 FIX: Hoist iterable + len() to pre-loop block ===
        # BUG: range() was evaluated in check_block → executed per iteration → O(N²).
        # FIX: Evaluate iterable and len() ONCE in the pre-loop block, BEFORE the branch.
        # The check_block only does idx < len_val (cheap comparison).
        
        # Evaluate iterable in pre-loop block (BEFORE the jump to check)
        iterable = self._convert_expression(node.iterable)
        if current_block and isinstance(iterable, (CallInst, ArithmeticInst, ICmpInst)):
            current_block.instructions.append(iterable)
            iterable = iterable.dest
        
        # BUG-001 FIX: If iterable is a MemoryRef, load the heap pointer first
        if current_block and isinstance(iterable, MemoryRef):
            iter_load = LoadInst(
                dest=self.ctx.new_temp(prefix="iter_ptr"),
                address=iterable
            )
            current_block.instructions.append(iter_load)
            iterable = iter_load.dest
        
        # Create len() call — also in pre-loop block (hoisted out of loop)
        if current_block:
            len_call = CallInst(
                dest=self.ctx.new_temp(prefix="len"),
                function=GlobalSymbol(name="len"),
                arguments=[iterable]
            )
            current_block.instructions.append(len_call)
            len_val = len_call.dest
        else:
            len_val = iterable  # Fallback: no block to emit to
        
        # === END OPT-001 FIX ===
        
        # Jump to check block
        if current_block and not self._block_is_terminated(current_block):
            current_block.instructions.append(BranchInst(target=check_label))
        
        # Push loop context - continue goes to update block (so increment runs before re-check)
        self.ctx.push_loop(continue_target=update_label, break_target=exit_label)
        
        # Create check block
        check_block = BasicBlock(label=check_label, instructions=[])
        self.blocks.append(check_block)
        self.ctx.current_block = check_label
        
        # Condition: __idx < len(items)
        # Load index
        idx_load = LoadInst(dest=self.ctx.new_temp(prefix="idx_val"), address=MemoryRef(address=idx_var))
        check_block.instructions.append(idx_load)
        idx_val = idx_load.dest
        
        # Compare: idx < len
        cond = ICmpInst(
            dest=self.ctx.new_temp(prefix="cond"),
            predicate="slt",  # signed less than
            operand1=idx_val,
            operand2=len_val
        )
        check_block.instructions.append(cond)
        
        # Conditional branch
        check_block.instructions.append(ConditionalBranchInst(
            condition=cond.dest,
            true_target=body_label,
            false_target=exit_label
        ))
        
        # Create body block
        body_block = BasicBlock(label=body_label, instructions=[])
        self.blocks.append(body_block)
        self.ctx.current_block = body_label
        
        # Load index again for array access
        idx_load2 = LoadInst(dest=self.ctx.new_temp(prefix="idx2"), address=MemoryRef(address=idx_var))
        body_block.instructions.append(idx_load2)
        
        # Array indexing: [len, cap, data...] — skip 2-element header
        idx_plus_two = ArithmeticInst(
            dest=self.ctx.new_temp(prefix="idx_adj"),
            opcode="add",
            operand1=idx_load2.dest,
            operand2=Literal(value=2)
        )
        body_block.instructions.append(idx_plus_two)
        idx_adjusted = idx_plus_two.dest
        
        # Create loop variable reference (already allocated in pre-loop block)
        item_name = node.var_name
        item_var = Register(name=item_name)
        
        # Load the heap pointer from the alloca (for-in iterable is always a NoodleArray)
        # If iterable is a Register (direct SSA value like range() result), use it as-is
        # If iterable is a MemoryRef to a parameter, use the parameter directly (it's already i64)
        # If iterable is a MemoryRef to an allocated var (alloca), load the heap pointer
        # iterable is now guaranteed to be a Register (loaded above if it was MemoryRef)
        arr_ptr = iterable
        
        # GEP to get array element (no header offset — Fase C)
        gep_dest = self.ctx.new_temp(prefix="gep")
        gep = GEPInst(
            dest=gep_dest,
            base_ptr=arr_ptr,
            source_type=PrimitiveTypeNode(PrimitiveType.I64),
            indices=[idx_adjusted]
        )
        body_block.instructions.append(gep)
        
        # Load the element and store it into the loop variable's alloca
        item_load = LoadInst(dest=self.ctx.new_temp(prefix="item_val"), address=MemoryRef(address=gep_dest))
        body_block.instructions.append(item_load)
        item_store = StoreInst(address=MemoryRef(address=item_var), value=item_load.dest)
        body_block.instructions.append(item_store)
        
        # Process body statements
        for stmt in node.body:
            if self.ctx.current_block is None:
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                break
            inst = self._convert_statement(stmt)
            if inst:
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Branch from body to update block (if not already terminated by break/return)
        current = self._get_current_block()
        if current and not self._block_is_terminated(current):
            current.instructions.append(BranchInst(target=update_label))
        
        # Increment index: __idx = __idx + 1
        # This runs in the update block, so continue also hits the increment
        update_block = BasicBlock(label=update_label, instructions=[])
        self.blocks.append(update_block)
        self.ctx.current_block = update_label
        
        # Load current index
        idx_load3 = LoadInst(dest=self.ctx.new_temp(prefix="idx3"), address=MemoryRef(address=idx_var))
        update_block.instructions.append(idx_load3)
        
        # Add 1
        inc = ArithmeticInst(
            dest=self.ctx.new_temp(prefix="inc"),
            opcode="add",
            operand1=idx_load3.dest,
            operand2=Literal(value=1)
        )
        update_block.instructions.append(inc)
        
        # Store back
        store_inc = StoreInst(address=MemoryRef(address=idx_var), value=inc.dest)
        update_block.instructions.append(store_inc)
        
        # Jump back to check
        update_block.instructions.append(BranchInst(target=check_label))
        
        # Pop loop context
        self.ctx.pop_loop()
        
        # Create exit block
        exit_block = BasicBlock(label=exit_label, instructions=[])
        self.blocks.append(exit_block)
        self.ctx.current_block = exit_label
        
        return None
    
    def _convert_for_in_range(self, node: Any) -> None:
        """Convert for-in with range expression: for i in start..end { body }
        
        Desugars to:
            let i = start
            while i < end {
                body
                i = i + 1
            }
        """
        iterable_node = node.iterable
        start_expr = iterable_node.left
        end_expr = iterable_node.right
        var_name = node.var_name
        
        # Generate block labels
        check_label = self.ctx.new_block("range_check")
        body_label = self.ctx.new_block("range_body")
        update_label = self.ctx.new_block("range_update")
        exit_label = self.ctx.new_block("range_exit")
        
        # Allocate loop variable: let i = start
        loop_var = Register(name=var_name)
        current_block = self._get_current_block()
        if current_block:
            alloc = AllocInst(dest=loop_var, size=Literal(value=8), alloc_type=PrimitiveTypeNode(PrimitiveType.I64))
            current_block.instructions.append(alloc)
            
            # Evaluate start expression
            start_val = self._convert_expression(start_expr)
            if isinstance(start_val, (CallInst, ArithmeticInst, ICmpInst)):
                current_block.instructions.append(start_val)
                start_val = start_val.dest
            elif isinstance(start_val, Literal):
                pass  # use directly
            
            store_init = StoreInst(address=MemoryRef(address=loop_var), value=start_val)
            current_block.instructions.append(store_init)
        
        # Track the variable
        self.ctx.variables[var_name] = PrimitiveTypeNode(PrimitiveType.I64)
        self.ctx.original_to_unique[var_name] = var_name
        
        # Jump to check block
        if current_block and not self._block_is_terminated(current_block):
            current_block.instructions.append(BranchInst(target=check_label))
        
        # Push loop context - continue goes to update block
        self.ctx.push_loop(continue_target=update_label, break_target=exit_label)
        
        # Create check block
        check_block = BasicBlock(label=check_label, instructions=[])
        self.blocks.append(check_block)
        self.ctx.current_block = check_label
        
        # Load loop variable
        var_load = LoadInst(dest=self.ctx.new_temp(prefix="rv"), address=MemoryRef(address=loop_var))
        check_block.instructions.append(var_load)
        
        # Evaluate end expression
        end_val = self._convert_expression(end_expr)
        if isinstance(end_val, (CallInst, ArithmeticInst, ICmpInst)):
            check_block.instructions.append(end_val)
            end_val = end_val.dest
        
        # Compare: var < end
        cond = ICmpInst(
            dest=self.ctx.new_temp(prefix="range_cond"),
            predicate="slt",
            operand1=var_load.dest,
            operand2=end_val
        )
        check_block.instructions.append(cond)
        
        # Conditional branch
        check_block.instructions.append(ConditionalBranchInst(
            condition=cond.dest,
            true_target=body_label,
            false_target=exit_label
        ))
        
        # Create body block
        body_block = BasicBlock(label=body_label, instructions=[])
        self.blocks.append(body_block)
        self.ctx.current_block = body_label
        
        # Process body statements
        for stmt in node.body:
            if self.ctx.current_block is None:
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                break
            inst = self._convert_statement(stmt)
            if inst:
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Jump to update block (if not terminated)
        if not self._block_is_terminated(body_block):
            body_block.instructions.append(BranchInst(target=update_label))
        # internal-ref: idem rc_-variant — de body kan eindigen in een non-range_
        # blok (if_end bij if als laatste statement). Oude reversed-scan met
        # range_-prefix-filter liet dat blok zonder branch naar range_update:
        # update onbereikbaar, LLVM prunt increment+back-edge, for-loop draait
        # max. 1 iteratie (stille loop-carried-write verlies, internal-ref).
        # Fix: branch vanaf het CURRENT block naar update (patroon van
        # _convert_for / _convert_for_in).
        _cur = self._get_current_block()
        if _cur and not self._block_is_terminated(_cur):
            _cur.instructions.append(BranchInst(target=update_label))
        
        # Create update block: i = i + 1
        update_block = BasicBlock(label=update_label, instructions=[])
        self.blocks.append(update_block)
        self.ctx.current_block = update_label
        
        # Load, increment, store
        var_load2 = LoadInst(dest=self.ctx.new_temp(prefix="rv2"), address=MemoryRef(address=loop_var))
        update_block.instructions.append(var_load2)
        
        inc = ArithmeticInst(
            dest=self.ctx.new_temp(prefix="inc"),
            opcode='add',
            operand1=var_load2.dest,
            operand2=Literal(value=1)
        )
        update_block.instructions.append(inc)
        
        store_inc = StoreInst(address=MemoryRef(address=loop_var), value=inc.dest)
        update_block.instructions.append(store_inc)
        
        # Jump back to check
        update_block.instructions.append(BranchInst(target=check_label))
        
        # Pop loop context
        self.ctx.pop_loop()
        
        # Create exit block
        exit_block = BasicBlock(label=exit_label, instructions=[])
        self.blocks.append(exit_block)
        self.ctx.current_block = exit_label
        
        return None
    
    def _convert_for_in_range_call(self, node: Any, is_nc_range: bool = False) -> None:
        """OPT-003: Lower for i in range(...) to counter loop — NO array allocation.
        
        for i in range(stop) { body }              → i=0; while i<stop { body; i+=1 }
        for i in range(start, stop) { body }        → i=start; while i<stop { body; i+=1 }
        for i in range(start, stop, step) { body }  → i=start; while i<stop { body; i+=step }
        for i in a..b { body }                      → same as range(a, b) [is_nc_range=True]
        
        Negative step: while i>stop (not implemented — falls back to array path)
        """
        if is_nc_range:
            start_expr = getattr(node, '_range_start', None)
            stop_expr = getattr(node, '_range_stop', None)
        else:
            iterable_node = node.iterable
            args = getattr(iterable_node, 'arguments', [])
            
            # Parse range args: range(stop) / range(start, stop) / range(start, stop, step)
            if len(args) >= 2:
                start_expr = args[0]
                stop_expr = args[1]
            else:
                start_expr = None  # default 0
                stop_expr = args[0] if args else Literal(value=0)
        var_name = node.var_name
        
        step_val = Literal(value=1)
        is_negative_step = False
        if not is_nc_range:
            args = getattr(iterable_node, 'arguments', [])
            if len(args) >= 3:
                step_expr = args[2]
                # Fast-path for literal steps (positive AND negative).
                # Zero step is invalid — fall back to generic for-in.
                # Handle both NumberLiteralNode(-2) and UnaryExpressionNode(-, NumberLiteralNode(2)).
                step_raw = getattr(step_expr, 'value', None)
                # Check for unary minus on a literal: -N
                if step_raw is None and getattr(step_expr, 'operator', None) == '-':
                    inner = getattr(step_expr, 'operand', None)
                    inner_val = getattr(inner, 'value', None)
                    if isinstance(inner_val, (int, float)):
                        step_raw = -abs(inner_val)
                if isinstance(step_raw, (int, float)):
                    if step_raw == 0:
                        # Zero step — invalid, fall back to generic for-in
                        return self._convert_for_in_generic_range(node)
                    if step_raw < 0:
                        is_negative_step = True
                    step_val = Literal(value=int(step_raw))
                else:
                    # Non-literal step — fall back
                    return self._convert_for_in_generic_range(node)
            # REGRESSIEFIX (internal-ref): len(args) < 3 (range(stop) /
            # range(start, stop)) hoort hier NIET terug te vallen naar
            # de generic array-path. De else hierboven hoort bij
            # isinstance(step_raw). 6cb44fa1 koppelde hem per ongeluk
            # aan len(args) >= 3, waardoor range(300) weer een
            # 300-element array alloceerde (OPT-003 dood) en de
            # LLVM-generator %t = call i64 @range(...) als pointer
            # gebruikte (getelementptr i64, i64* %t_2 -> invalid IR).
        
        # Generate block labels
        check_label = self.ctx.new_block("rc_check")
        body_label = self.ctx.new_block("rc_body")
        update_label = self.ctx.new_block("rc_update")
        exit_label = self.ctx.new_block("rc_exit")
        
        # Allocate loop variable: let i = start
        loop_var = Register(name=var_name)
        current_block = self._get_current_block()
        if current_block:
            alloc = AllocInst(dest=loop_var, size=Literal(value=8), alloc_type=PrimitiveTypeNode(PrimitiveType.I64))
            current_block.instructions.append(alloc)
            
            # Evaluate start expression (default: 0)
            if start_expr is not None:
                start_val = self._convert_expression(start_expr)
                if isinstance(start_val, (CallInst, ArithmeticInst, ICmpInst)):
                    current_block.instructions.append(start_val)
                    start_val = start_val.dest
                elif isinstance(start_val, Literal):
                    pass  # use directly
            else:
                start_val = Literal(value=0)
            
            store_init = StoreInst(address=MemoryRef(address=loop_var), value=start_val)
            current_block.instructions.append(store_init)
        
        # Track the variable
        self.ctx.variables[var_name] = PrimitiveTypeNode(PrimitiveType.I64)
        self.ctx.original_to_unique[var_name] = var_name
        if not hasattr(self, 'allocated_vars'):
            self.allocated_vars = set()
        self.allocated_vars.add(var_name)

        # HOIST FIX: Evaluate stop expression in pre-loop block to prevent
        # O(N²) re-evaluation when stop is a call like len(arr).
        # Previously this was evaluated per-iteration in the check block.
        if current_block:
            stop_val = self._convert_expression(stop_expr)
            if isinstance(stop_val, (CallInst, ArithmeticInst, ICmpInst)):
                current_block.instructions.append(stop_val)
                stop_val = stop_val.dest
            elif isinstance(stop_val, MemoryRef):
                # internal-ref r13: struct-field als range-stop levert een
                # MemoryRef naar een reeds geëmitte GEP-dest (pointer naar
                # het veld). Zonder load vergelijkt de range-check een
                # pointer met een int (workerpool.ll: icmp slt i64 %rv,
                # %gep_35 — "'%gep_35' defined with type 'ptr' but
                # expected 'i64'"). Load het veld in een temp.
                _fld_load = LoadInst(
                    dest=self.ctx.new_temp(prefix="rc_stop"),
                    address=stop_val)
                current_block.instructions.append(_fld_load)
                stop_val = _fld_load.dest
            elif isinstance(stop_val, GEPInst):
                # internal-ref r13: idem maar de GEP is nog niet geëmit —
                # append + load.
                current_block.instructions.append(stop_val)
                _fld_load = LoadInst(
                    dest=self.ctx.new_temp(prefix="rc_stop"),
                    address=MemoryRef(address=stop_val.dest, is_addr_of=True))
                current_block.instructions.append(_fld_load)
                stop_val = _fld_load.dest
        else:
            stop_val = self._convert_expression(stop_expr)
            if isinstance(stop_val, (CallInst, ArithmeticInst, ICmpInst)):
                stop_val = stop_val.dest

        # OPT-005: Pre-compute metadata values for OpenMP codegen
        _sv = locals().get('start_val', Literal(value=0))
        start_meta = _sv.value if isinstance(_sv, Literal) else getattr(_sv, 'name', str(_sv))
        step_meta = step_val.value if isinstance(step_val, Literal) else getattr(step_val, 'name', str(step_val))
        # For NC range (a..b): resolve stop from AST node name directly
        stop_meta = None
        if is_nc_range:
            stop_name = getattr(stop_expr, 'name', None)
            if stop_name:
                stop_meta = stop_name
                start_name = getattr(start_expr, 'name', None) if start_expr else None
                start_val_node = getattr(start_expr, 'value', None) if start_expr else 0
                if start_name:
                    start_meta = start_name
                elif start_val_node is not None:
                    start_meta = start_val_node
        
        # Jump to check block
        if current_block and not self._block_is_terminated(current_block):
            current_block.instructions.append(BranchInst(target=check_label))
        
        # Push loop context
        self.ctx.push_loop(continue_target=update_label, break_target=exit_label)
        
        # Create check block
        check_block = BasicBlock(label=check_label, instructions=[])
        self.blocks.append(check_block)
        self.ctx.current_block = check_label
        
        # Load loop variable
        var_load = LoadInst(dest=self.ctx.new_temp(prefix="rv"), address=MemoryRef(address=loop_var))
        check_block.instructions.append(var_load)
        
        # stop_val is now hoisted — evaluated once in the pre-loop block above

        # Compare: var < stop
        # Compare: var < stop (positive step) or var > stop (negative step)
        cmp_predicate = "sgt" if is_negative_step else "slt"
        cond = ICmpInst(
            dest=self.ctx.new_temp(prefix="rc_cond"),
            predicate=cmp_predicate,
            operand1=var_load.dest,
            operand2=stop_val
        )
        check_block.instructions.append(cond)
        
        # Conditional branch
        check_block.instructions.append(ConditionalBranchInst(
            condition=cond.dest,
            true_target=body_label,
            false_target=exit_label
        ))
        
        # Create body block
        body_block = BasicBlock(label=body_label, instructions=[])
        self.blocks.append(body_block)
        self.ctx.current_block = body_label
        
        # Process body statements
        for stmt in node.body:
            if self.ctx.current_block is None:
                break
            current = self._get_current_block()
            if current and self._block_is_terminated(current):
                break
            inst = self._convert_statement(stmt)
            if inst:
                current = self._get_current_block()
                if current:
                    current.instructions.append(inst)
        
        # Jump to update block (if not terminated)
        if not self._block_is_terminated(body_block):
            body_block.instructions.append(BranchInst(target=update_label))
        # internal-ref: the body may end in a non-rc_ block (e.g. if_end when the
        # last body statement is an if). The old reversed-scan only looked at
        # rc_-prefixed blocks, so if_end never got its branch to rc_update:
        # the update block (increment + back-edge) became unreachable, LLVM
        # pruned it, and the loop ran at most ONE iteration — silently losing
        # every loop-carried write after iteration 0 (internal-ref bf_top=[0,0,0]).
        # Fix: branch from the CURRENT block (the one the body actually ended
        # in — if_end, a nested rc_exit, etc.) to update, same pattern as
        # _convert_for / _convert_for_in.
        _cur = self._get_current_block()
        if _cur and not self._block_is_terminated(_cur):
            _cur.instructions.append(BranchInst(target=update_label))
        
        # Create update block: i = i + step
        update_block = BasicBlock(label=update_label, instructions=[])
        self.blocks.append(update_block)
        self.ctx.current_block = update_label
        
        # Load, add step, store
        var_load2 = LoadInst(dest=self.ctx.new_temp(prefix="rv2"), address=MemoryRef(address=loop_var))
        update_block.instructions.append(var_load2)
        
        inc = ArithmeticInst(
            dest=self.ctx.new_temp(prefix="inc"),
            opcode='add',
            operand1=var_load2.dest,
            operand2=step_val
        )
        update_block.instructions.append(inc)
        
        store_inc = StoreInst(address=MemoryRef(address=loop_var), value=inc.dest)
        update_block.instructions.append(store_inc)
        
        # Jump back to check
        update_block.instructions.append(BranchInst(target=check_label))
        
        # Pop loop context
        self.ctx.pop_loop()
        
        # Create exit block
        exit_block = BasicBlock(label=exit_label, instructions=[])
        self.blocks.append(exit_block)
        self.ctx.current_block = exit_label

        # OPT-005: Tag all 4 range-loop blocks with OpenMP metadata.
        # The C codegen (_emit_function) reads this to detect the rc_* pattern
        # and collapse goto blocks into a C for-loop + #pragma omp parallel for.
        # stop_meta was pre-computed above (handles both range() calls and NC a..b syntax)
        if stop_meta is None:
            if isinstance(stop_expr, Literal):
                stop_meta = stop_expr.value
            else:
                stop_name = getattr(stop_expr, 'name', None)
                if stop_name:
                    stop_meta = stop_name
                else:
                    stop_meta = getattr(stop_val, 'name', str(stop_val))

        loop_meta = {
            'loop_var': var_name,
            'start': start_meta,
            'stop': stop_meta,
            'step': step_meta,
            'loop_id': check_label,  # unique per loop
            'is_negative_step': is_negative_step,  # OPT-005: direction for OMP codegen
        }
        check_block.metadata['omp_range_loop'] = {**loop_meta, 'role': 'check'}
        body_block.metadata['omp_range_loop'] = {**loop_meta, 'role': 'body'}
        update_block.metadata['omp_range_loop'] = {**loop_meta, 'role': 'update'}
        exit_block.metadata['omp_range_loop'] = {**loop_meta, 'role': 'exit'}

        return None

    def _convert_for_in_generic_range(self, node: Any) -> None:
        """Fallback for non-literal/negative step: re-enter _convert_for_in 
        after temporarily marking the iterable as non-range."""
        # Mark this node's iterable as non-range so _convert_for_in skips the fast-path
        node._opt003_skip_range = True
        return self._convert_for_in(node)
    
    def _convert_return(self, node: Any) -> ReturnInst:
        """Convert ReturnStatementNode to ReturnInst"""
        value = None
        if node.value:
            expr_result = self._convert_expression(node.value)
            # If the expression is an instruction (like ArithmeticInst), 
            # emit it to current block and use its result register
            if isinstance(expr_result, NIRInstruction):
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(expr_result)
                # Use the destination register as the return value
                if hasattr(expr_result, 'dest'):
                    value = expr_result.dest
                else:
                    value = expr_result
            elif isinstance(expr_result, MemoryRef):
                # MemoryRef needs to be loaded first
                current_block = self._get_current_block()
                if current_block:
                    load_dest = self.ctx.new_temp(prefix="load")
                    load_inst = LoadInst(dest=load_dest, address=expr_result)
                    current_block.instructions.append(load_inst)
                    value = load_dest
            elif isinstance(expr_result, Register):
                value = expr_result
            elif isinstance(expr_result, Literal):
                value = expr_result
            else:
                # AST node or other object leaking through - wrap in Literal
                if hasattr(expr_result, 'value') and hasattr(expr_result, 'node_type'):
                    # AST literal node (NumberLiteralNode, etc.) - extract value
                    value = Literal(value=expr_result.value)
                elif isinstance(expr_result, (int, float)):
                    value = Literal(value=expr_result)
                else:
                    value = expr_result
        return ReturnInst(value=value)
    
    def _convert_break(self, node: Any) -> BranchInst:
        """
        Convert BreakStatementNode to unconditional branch to exit block.
        
        Must be inside a loop (while/for), otherwise emit a warning and skip.
        """
        loop_ctx = self.ctx.current_loop
        if loop_ctx is None:
            # No enclosing loop - skip this break (can happen in closures/inlined code)
            return None
        
        return BranchInst(target=loop_ctx.break_target)
    
    def _convert_continue(self, node: Any) -> BranchInst:
        """
        Convert ContinueStatementNode to unconditional branch to loop start.
        
        Must be inside a loop (while/for), otherwise emit a warning and skip.
        For while: jumps to check block
        For for: jumps to update block
        """
        loop_ctx = self.ctx.current_loop
        if loop_ctx is None:
            # No enclosing loop - skip this continue (can happen in closures/inlined code)
            return None
        
        return BranchInst(target=loop_ctx.continue_target)
    
    def _convert_raise(self, node: Any) -> Optional[NIRInstruction]:
        """Convert RaiseStatementNode to __nc_throw call.
        
        raise "message"         → __nc_throw(ptr_to_message)
        raise "message", 42     → __nc_throw(code=42)
        raise                   → __nc_throw(1)  (generic)
        
        Without try/catch: __nc_throw calls exit(1) after printing the message.
        With try/catch: __nc_throw does longjmp back to the try block.
        """
        current_block = self._get_current_block()
        if current_block is None:
            return None
        
        # Get error code (default = 1 for generic exception)
        code_val = 1
        if hasattr(node, 'code') and node.code is not None:
            code_result = self._convert_expression(node.code)
            if isinstance(code_result, Literal):
                code_val = code_result.value
        
        # Build the throw call
        throw_call = CallInst(
            dest=self.ctx.new_temp(prefix="throw"),
            function=GlobalSymbol(name="__nc_throw"),
            arguments=[Literal(value=code_val)]
        )
        current_block.instructions.append(throw_call)
        
        # Add unreachable return after throw (control flow ends)
        ret_inst = ReturnInst(value=Literal(value=0))
        current_block.instructions.append(ret_inst)
        
        return None
    
    def _convert_try(self, node: Any) -> Optional[NIRInstruction]:
        """Convert TryStatementNode to setjmp/longjmp pattern.
        
        try { body } catch { handler }
        
        Uses __nc_push_jmp/__nc_pop_jmp/__nc_throw from the C runtime.
        __nc_push_jmp() returns 0 on first call, non-zero on longjmp.
        """
        try_body = getattr(node, 'try_body', [])
        catch_body = getattr(node, 'catch_body', [])
        
        # Generate block labels
        try_label = self.ctx.new_block("try_body")
        catch_label = self.ctx.new_block("catch_body")
        end_label = self.ctx.new_block("try_end")
        
        # In current block: call __nc_push_jmp(), branch based on result
        setjmp_call = CallInst(
            dest=self.ctx.new_temp(prefix="sj"),
            function=GlobalSymbol(name="__nc_try"),
            arguments=[]
        )
        current = self._get_current_block()
        if current:
            current.instructions.append(setjmp_call)
        
        # if sj != 0 → exception, go to catch. Else go to try body.
        cond_br = ConditionalBranchInst(
            condition=setjmp_call.dest,
            true_target=catch_label,
            false_target=try_label
        )
        if current:
            current.instructions.append(cond_br)
        
        # Try body block
        try_block = BasicBlock(label=try_label, instructions=[])
        self.blocks.append(try_block)
        self.ctx.current_block = try_label
        
        for stmt in try_body:
            if self.ctx.current_block is None:
                break
            cur = self._get_current_block()
            if cur and self._block_is_terminated(cur):
                break
            inst = self._convert_statement(stmt)
            if inst:
                cur = self._get_current_block()
                if cur:
                    cur.instructions.append(inst)
        
        # Pop jmp buffer on normal exit, then go to end
        try_current = self._get_current_block()
        if try_current and not self._block_is_terminated(try_current):
            pop_call = CallInst(
                dest=self.ctx.new_temp(prefix="pop"),
                function=GlobalSymbol(name="__nc_try_end"),
                arguments=[]
            )
            try_current.instructions.append(pop_call)
            try_current.instructions.append(BranchInst(target=end_label))
        
        # Catch body block
        catch_block = BasicBlock(label=catch_label, instructions=[])
        self.blocks.append(catch_block)
        self.ctx.current_block = catch_label
        
        # NOO-3455: exception-variabele (`catch e { ... }`) — bindt de naam aan
        # de exception-naam van de runtime (__nc_last_error_name, min.c: leesbaar
        # in catch-blokken). Alloc + call + store, geregistreerd als gewone
        # let-variabele zodat IdentifierNode `e` als MemoryRef laadt.
        error_var = getattr(node, 'error_var', None)
        if error_var:
            _ev_name = error_var
            _ev_counter = 1
            while _ev_name in self.ctx.variables:
                _ev_name = f"{error_var}{_ev_counter}"
                _ev_counter += 1
            _ev_dest = Register(name=_ev_name)
            catch_block.instructions.append(AllocInst(dest=_ev_dest, size=Literal(value=1)))
            _ev_call = CallInst(
                dest=self.ctx.new_temp(prefix="exc"),
                function=GlobalSymbol(name="__nc_last_error_name"),
                arguments=[]
            )
            catch_block.instructions.append(_ev_call)
            catch_block.instructions.append(StoreInst(address=MemoryRef(address=_ev_dest), value=_ev_call.dest))
            self.ctx.variables[_ev_name] = _ev_dest
            self.ctx.original_to_unique[error_var] = _ev_name
        
        for stmt in catch_body:
            if self.ctx.current_block is None:
                break
            cur = self._get_current_block()
            if cur and self._block_is_terminated(cur):
                break
            inst = self._convert_statement(stmt)
            if inst:
                cur = self._get_current_block()
                if cur:
                    cur.instructions.append(inst)
        
        catch_current = self._get_current_block()
        if catch_current and not self._block_is_terminated(catch_current):
            catch_current.instructions.append(BranchInst(target=end_label))
        
        # End block
        end_block = BasicBlock(label=end_label, instructions=[])
        self.blocks.append(end_block)
        self.ctx.current_block = end_label
        
        return None

    def _convert_match(self, node: Any) -> Optional[NIRInstruction]:
        """Convert MatchStatementNode to if/else chain.

        match expr { case 1 { ... } case 2 { ... } case _ { ... } }

        Becomes:
            if expr == 1: <case 1 body>
            elif expr == 2: <case 2 body>
            else: <default body>
        """
        # Evaluate the match expression once, store in a temp
        match_val = self._convert_expression(node.expr)
        if isinstance(match_val, (CallInst, ArithmeticInst, ICmpInst)):
            current = self._get_current_block()
            if current:
                current.instructions.append(match_val)
            match_val = match_val.dest

        end_label = self.ctx.new_block("match_end")

        for i, case in enumerate(node.cases):
            if case.is_default:
                # Default case — just emit the body
                case_block_label = self.ctx.new_block(f"match_case_{i}")
                next_label = end_label
                # Branch to default
                cur = self._get_current_block()
                if cur and not self._block_is_terminated(cur):
                    cur.instructions.append(BranchInst(target=case_block_label))
                # Create case block
                case_block = BasicBlock(label=case_block_label, instructions=[])
                self.blocks.append(case_block)
                self.ctx.current_block = case_block_label
                # Emit body
                for stmt in case.body:
                    if self.ctx.current_block is None:
                        break
                    cur = self._get_current_block()
                    if cur and self._block_is_terminated(cur):
                        break
                    inst = self._convert_statement(stmt)
                    if inst:
                        cur = self._get_current_block()
                        if cur:
                            cur.instructions.append(inst)
                # Branch to end
                cur = self._get_current_block()
                if cur and not self._block_is_terminated(cur):
                    cur.instructions.append(BranchInst(target=end_label))
            else:
                # Regular case: compare match_val == case.value
                case_val = self._convert_expression(case.value)
                if isinstance(case_val, (CallInst, ArithmeticInst, ICmpInst)):
                    current = self._get_current_block()
                    if current:
                        current.instructions.append(case_val)
                    case_val = case_val.dest

                # Compare
                cmp_dest = self.ctx.new_temp(prefix="m_cmp")
                cmp_inst = ICmpInst(
                    dest=cmp_dest,
                    predicate="eq",
                    operand1=match_val,
                    operand2=case_val
                )
                cur = self._get_current_block()
                if cur:
                    cur.instructions.append(cmp_inst)

                case_label = self.ctx.new_block(f"match_case_{i}")
                next_label = self.ctx.new_block(f"match_next_{i}")

                # Conditional branch
                cond_br = ConditionalBranchInst(
                    condition=cmp_dest,
                    true_target=case_label,
                    false_target=next_label
                )
                if cur:
                    cur.instructions.append(cond_br)

                # Case body block
                case_block = BasicBlock(label=case_label, instructions=[])
                self.blocks.append(case_block)
                self.ctx.current_block = case_label
                for stmt in case.body:
                    if self.ctx.current_block is None:
                        break
                    cur2 = self._get_current_block()
                    if cur2 and self._block_is_terminated(cur2):
                        break
                    inst = self._convert_statement(stmt)
                    if inst:
                        cur2 = self._get_current_block()
                        if cur2:
                            cur2.instructions.append(inst)
                # Branch to end
                cur2 = self._get_current_block()
                if cur2 and not self._block_is_terminated(cur2):
                    cur2.instructions.append(BranchInst(target=end_label))

                # Next block (for next case or fallthrough)
                next_block = BasicBlock(label=next_label, instructions=[])
                self.blocks.append(next_block)
                self.ctx.current_block = next_label

        # End block
        end_block = BasicBlock(label=end_label, instructions=[])
        self.blocks.append(end_block)
        self.ctx.current_block = end_label

        return None

    def _convert_expression_stmt(self, node: Any) -> Optional[NIRInstruction]:
        """Convert ExpressionStatementNode — including raise statements"""
        expr = getattr(node, 'expression', None)
        
        # internal-ref: kale directive-keywords (module/use/export) levert de
        # parser als ExpressieStatement met een kale IdentifierNode (de
        # parser-directive is al verwerkt; dit is het restant). Legacy
        # slikte ze stil door als null-register — skip ze expliciet.
        # 'module <naam>;' levert TWEE statements (keyword + naam): de naam
        # direct na het module-keyword is ook directive-restant.
        _expr_cls = type(expr).__name__
        _expr_name = getattr(expr, 'name', '') if _expr_cls == 'IdentifierNode' else ''
        if _expr_name == 'module':
            self._noo1468_module_directive_pending = True
            return None
        if _expr_name in ('use', 'export'):
            return None
        if _expr_name and getattr(self, '_noo1468_module_directive_pending', False):
            self._noo1468_module_directive_pending = False
            return None
        
        # Check for raise statement patterns
        try:
            from noodle_lang.parser_new import IdentifierNode, FunctionCallNode, StringLiteralNode
            
            # Pattern: raise (IdentifierNode "raise") — bare raise or start of raise ExceptionName("msg")
            if isinstance(expr, IdentifierNode) and getattr(expr, 'name', '') == 'raise':
                # Bare raise = re-throw generic exception
                current_block = self._get_current_block()
                if current_block:
                    throw_call = CallInst(
                        dest=self.ctx.new_temp(prefix="throw"),
                        function=GlobalSymbol(name="__nc_throw"),
                        arguments=[Literal(value=1)]  # Exception = 1
                    )
                    current_block.instructions.append(throw_call)
                return None
            
            # Pattern: ExceptionName("msg") after raise — this is the second statement
            # that the parser split from 'raise ExceptionName("msg")'
            # Map known exception types to codes
            EXCEPTION_CODES = {
                'ValueError': 2, 'TypeError': 3, 'KeyError': 4,
                'RuntimeError': 5, 'ZeroDivisionError': 6,
                'Exception': 1, 'IOError': 7, 'FileNotFoundError': 8,
                'NotImplementedError': 9, 'OverflowError': 10,
            }
            if isinstance(expr, FunctionCallNode):
                callee = getattr(expr, 'callee', None)
                if isinstance(callee, IdentifierNode):
                    func_name = getattr(callee, 'name', '')
                    if func_name in EXCEPTION_CODES:
                        # This is raise ExceptionName("msg") — throw with code
                        current_block = self._get_current_block()
                        if current_block:
                            throw_call = CallInst(
                                dest=self.ctx.new_temp(prefix="throw"),
                                function=GlobalSymbol(name="__nc_throw"),
                                arguments=[Literal(value=EXCEPTION_CODES[func_name])]
                            )
                            current_block.instructions.append(throw_call)
                        return None
            
            # Pattern: raise "error string" — string after raise keyword
            if isinstance(expr, StringLiteralNode):
                # Check if this might be a raise message (heuristic: skip, let normal expr handle it)
                pass
                
        except ImportError:
            pass
        
        return self._convert_expression(expr)
    
    # === Expression Converters ===
    
    def _convert_expression(self, node: Any) -> Any:
        """Convert .nc expression to NIR operand/instruction"""
        if node is None:
            return None
        
        node_type = getattr(node, 'node_type', None) or type(node).__name__
        
        handlers = {
            'NUMBER_LITERAL': self._convert_number_literal,
            'NumberLiteralNode': self._convert_number_literal,
            'STRING_LITERAL': self._convert_string_literal,
            'StringLiteralNode': self._convert_string_literal,
            'BOOLEAN_LITERAL': self._convert_bool_literal,
            'BooleanLiteralNode': self._convert_bool_literal,
            'IDENTIFIER': self._convert_identifier,
            'IdentifierNode': self._convert_identifier,
            'TERNARY_EXPRESSION': self._convert_ternary_expr,
            'TernaryExpressionNode': self._convert_ternary_expr,
            'BINARY_EXPRESSION': self._convert_binary_expr,
            'BinaryExpressionNode': self._convert_binary_expr,
            'UNARY_EXPRESSION': self._convert_unary_expr,
            'UnaryExpressionNode': self._convert_unary_expr,
            'CAST_EXPRESSION': self._convert_cast_expr,
            'CastExpressionNode': self._convert_cast_expr,
            'FUNCTION_CALL': self._convert_function_call,
            'FunctionCallNode': self._convert_function_call,
            'FIELD_ACCESS': self._convert_field_access,
            'FieldAccessNode': self._convert_field_access,
            'ARRAY_INDEX': self._convert_array_index,
            'ArrayIndexNode': self._convert_array_index,
            'FIELD_ASSIGNMENT': self._convert_field_assignment_as_expr,
            'FieldAssignmentNode': self._convert_field_assignment_as_expr,
            # NEW: Missing literal handlers
            'NONE_LITERAL': self._convert_none_literal,
            'NoneLiteralNode': self._convert_none_literal,
            'ARRAY_LITERAL': self._convert_array_literal,
            'ArrayLiteralNode': self._convert_array_literal,
            'OBJECT_LITERAL': self._convert_object_literal,
            'ObjectLiteralNode': self._convert_object_literal,
            # NEW: Struct instantiation
            'STRUCT_INSTANTIATION': self._convert_struct_instantiation,
            'StructInstantiationNode': self._convert_struct_instantiation,
            # NEW: AI expressions (future)
            'INFER_EXPRESSION': self._convert_infer_expr,
            'InferExpressionNode': self._convert_infer_expr,
            'TRAIN_EXPRESSION': self._convert_train_expr,
            'TrainExpressionNode': self._convert_train_expr,
        }
        
        handler = handlers.get(node_type)
        if handler:
            return handler(node)
        
        # Fallback
        return Literal(value=0)
    
    def _convert_field_assignment_as_expr(self, node: Any) -> Optional[StoreInst]:
        """Convert FieldAssignmentNode as expression (for expression statements)"""
        # Delegate to the stmt handler which now has PointerType unwrapping
        return self._convert_field_assignment_stmt(node)
    
    def _convert_number_literal(self, node: Any) -> Literal:
        """Convert NumberLiteralNode to Literal"""
        value = node.value
        if isinstance(value, float):
            return Literal(value=value)  # Will be typed as f64
        return Literal(value=int(value))  # Will be typed as i64
    
    def _convert_string_literal(self, node: Any) -> Literal:
        """Convert StringLiteralNode to Literal"""
        return Literal(value=node.value)
    
    def _convert_bool_literal(self, node: Any) -> Literal:
        """Convert BooleanLiteralNode to Literal"""
        return Literal(value=node.value)
    
    def _prescan_known_names(self, program_ast: Any) -> None:
        """internal-ref: verzamel vóór body-conversie alle legitiem-referentieerbare
        namen (params, locals zijn runtime-known via ctx.variables; hier de
        compile-time werelden): top-level let/const-namen, global var-namen,
        enum-varianten (ook bare), functienamen (plain + mangled), externs,
        struct-/trait-namen. De strict-undeclared-check in
        _convert_identifier/_convert_assignment mag op géén van deze namen
        vuren — anders zou legitieme (legacy-)code breken.
        """
        known = getattr(self, '_known_value_names', None)
        if known is None:
            known = set()
            self._known_value_names = known
        for stmt in getattr(program_ast, 'statements', []) or []:
            st = getattr(stmt, 'node_type', None) or type(stmt).__name__
            # Top-level let (const en mutable): alle namen, ook untyped —
            # untyped top-level lets vallen in nc_to_c door naar
            # global_constants/global_variables, niet naar ctx.variables.
            if st in ('LET_STATEMENT', 'LetStatementNode'):
                nm = getattr(stmt, 'name', None)
                if nm and isinstance(nm, str):
                    known.add(nm)
            # Enum-varianten als bare constanten (SELFHOST-053-pariteit met
            # de global_constants-vulling in convert()).
            elif st in ('ENUM_STATEMENT', 'EnumStatementNode', 'EnumDefinitionNode'):
                variants = getattr(stmt, 'variants', None) or []
                for v in variants:
                    vn = getattr(v, 'name', None)
                    if vn and isinstance(vn, str):
                        known.add(vn)
            # Functies: plain + mangled (impl/trait-mangling zoals
            # _convert_function_def die bouwt).
            elif st in ('FUNCTION_DEFINITION', 'FunctionDefinitionNode'):
                nm = getattr(stmt, 'name', None)
                if nm:
                    known.add(nm)
                impl_t = getattr(stmt, 'impl_target', None)
                trait_t = getattr(stmt, 'trait_name', None)
                if impl_t and trait_t:
                    known.add(f"{impl_t}__{trait_t}__{nm}")
                elif impl_t:
                    known.add(f"{impl_t}_{nm}")
            elif st in ('IMPL_BLOCK', 'ImplBlockNode'):
                tgt = getattr(stmt, 'target', None) or getattr(stmt, 'target_name', None)
                for m in getattr(stmt, 'methods', []) or []:
                    mn = getattr(m, 'name', None)
                    if mn and tgt:
                        known.add(f"{tgt}_{mn}")
                    elif mn:
                        known.add(mn)
            elif st in ('STRUCT_STATEMENT', 'StructDefinitionNode', 'StructNode'):
                nm = getattr(stmt, 'name', None)
                if nm:
                    known.add(nm)
        # Enum-varianten uit het registry (ook de ingebouwde enums, bv.
        # NodeType/GCColor): FieldAccess resolvet via enum_registry, bare
        # variant-namen vallen door naar _convert_identifier.
        for _variants in getattr(self, 'enum_registry', {}).values():
            for vn in _variants:
                known.add(vn)
        # Struct-namen uit het (gedeelde) registry — cast/alloc-args.
        try:
            known.update(getattr(self.struct_registry, 'structs', {}).keys())
        except Exception:
            pass

    def _undeclared_identifier_error(self, name: str, location: Any,
                                     kind: str = 'read') -> SyntaxError:
        """internal-ref: bouw de harde compile-error voor een ongedeclareerde
        identifier. kind is 'read' (expressie) of 'assign' (schrijf-target)."""
        loc = getattr(location, 'line', 0) or 0
        col = getattr(location, 'column', 0) or 0
        fname = getattr(location, 'file', '') or ''
        where = f"{fname}:{loc}" + (f":{col}" if col else "") if fname else f"line {loc}"
        act = 'read' if kind == 'read' else 'assignment target'
        return SyntaxError(
            f"internal-ref: undeclared identifier '{name}' ({act}) at {where}: "
            f"variabele '{name}' is niet gedeclareerd (geen param, let, "
            f"global of const). Eerder werd dit stil gecompileerd als "
            f"'{name} = 0' (null-register) — declareer de variabele of "
            f"corrigeer de typfout."
        )

    def _convert_identifier(self, node: Any) -> Any:
        """Convert IdentifierNode to Register or special value
        
        IMPORTANT: For tracked variables (allocated with let), returns MemoryRef
        so the value gets loaded from memory when used in expressions.
        For function names, returns GlobalSymbol for use as function pointer.
        
        Resolution order: local variables shadow function names (name shadowing).
        A loop variable 'row' takes precedence over a function named 'row'.
        
        CRITICAL: When multiple `let x = ...` exist in a function, the NIR
        converter generates unique alloca names (x, x1, x2, ...). The
        original_to_unique mapping ensures we resolve to the LATEST binding.
        """
        name = node.name
        
        # Handle 'null' as null pointer (0)
        if name == 'null':
            return Literal(value=0)
        # 'nil' is eveneens een letterlijke nulla (geen variabele-referentie)
        if name == 'nil':
            return Literal(value=0)
        # internal-ref: 'self' zonder type in niet-impl context kan hier niet
        # declaratief resolven — behandel als bekende naam, laat de bestaande
        # downstream-resolutie zijn werk doen (zelfde gedrag als vóór de check).
        if name == 'self':
            pass
        
        # Resolve original name to unique NIR name
        resolved_name = self.ctx.original_to_unique.get(name, name)
        
        # internal-ref FIX: Transitive resolution for skip_box aliases.
        # When skip_box aliases var_name → temp_register, the mapping is:
        #   original_name → var_name → temp_register
        # But the first lookup only resolves one step. Follow the chain.
        # Safety: limit to 5 hops to prevent infinite loops.
        for _ in range(5):
            next_name = self.ctx.original_to_unique.get(resolved_name)
            if next_name is None or next_name == resolved_name:
                break
            resolved_name = next_name
        
        # Check if this is a tracked variable (allocated with let, for-in loop vars, etc.)
        # LOCAL VARIABLES SHADOW FUNCTION NAMES - check this BEFORE function lookup.
        # This fixes the case where a loop variable (e.g., 'row') has the same name
        # as a function (e.g., fn row(...)) - the local must win.
        if resolved_name in self.ctx.variables:
            # Fase C: array params are pointers — return Register directly, not MemoryRef
            # internal-ref drager 4: MAAR de bare-name set _skip_box_params lekt over
            # functiegrenzen (add-only, converter-breed): een array-param `buf`
            # in ndb972_append_int maakte dat de LOKALE pointer-let `buf` in
            # ndb972_set_sub_err (fix3-box, PointerType) hier als kaal Register
            # terugkwam — assign `g_ndb220_sub_err = buf` sloeg toen het
            # BOX-ADRES op i.p.v. de inhoud op (internal-ref 7 garbage-msg fails,
            # _h-run 4nov). Zelfde P12-kwalificatie (internal-refb) als de GEP-paden
            # (r.7060/7566): alleen wanneer het ook een param van de ACTUELE
            # functie is (let-locals zijn dat per definitie niet; échte
            # pointer-params blijven kaal Register zoals voorheen).
            if (resolved_name in self._skip_box_params
                    and resolved_name in getattr(self, '_current_params', set())):
                return Register(name=resolved_name)
            # Return MemoryRef so it gets loaded from memory
            return MemoryRef(address=Register(name=resolved_name))
        
        # Also check the raw name in case it was never renamed
        # BUT: skip_box variables (arrays) are aliased — don't MemoryRef them
        if name != resolved_name and name in self.ctx.variables:
            # If this variable was aliased (skip_box), resolved_name points to
            # the actual value register. Return it directly, not MemoryRef.
            if resolved_name not in self.ctx.variables:
                # resolved_name is a temp register (the actual array pointer)
                return Register(name=resolved_name)
            return MemoryRef(address=Register(name=name))
        
        # Check if this is a function name (for function pointers)
        for func in self.functions:
            if func.name == name:
                return GlobalSymbol(name=name)
        
        # Check if this is an extern function
        for extern in getattr(self.ctx, 'extern_functions', []):
            if extern.get('name') == name:
                return GlobalSymbol(name=name)
        
        # internal-ref: harde compile-error i.p.v. stil null-register. Voorheen
        # viel een onbekende naam hier door naar Register(name) en emitteerde
        # nc_to_c 'int64_t x = 0; // undeclared reg' — een typfout werd zo een
        # stille 0-read (bewezen incident: ndb796_count_fields las 'sep'
        # zonder param, internal-ref/internal-ref ASAN-run rc=132). Phantom-temps
        # (t_NNN) en codegen-interne namen komen hier niet langs: die worden
        # door de codegen zelf gemaakt, niet via IdentifierNode's uit de
        # parser. User-code met een niet-bestende naam moet hard falen met
        # bestandsnaam+regel. Legacy-escapeluik: zet
        # converter._undeclared_ident_mode = 'legacy' voor oud gedrag.
        if getattr(self, '_undeclared_ident_mode', 'strict') != 'legacy':
            _known = getattr(self, '_known_value_names', None) or set()
            _arity = getattr(self, '_fn_arity_info', None) or {}
            if name not in _known and name not in _arity:
                raise self._undeclared_identifier_error(
                    name, getattr(node, 'location', None), kind='read')
        
        return Register(name=name)
    
    def _is_float_operand(self, node: Any, depth: int = 0) -> bool:
        """Check if an AST node represents a float value.
        
        Detects:
        - Float literal (NumberLiteralNode with float value)
        - Variable with float type annotation in ctx.variables
        - BinaryOp where either side is float (recursive, max depth 10)
        - ArrayIndexNode on a float-typed array (v[i] where v: [float])
        - Parenthesized expression wrapping a float expression
        """
        if node is None or depth > 10:
            return False
        
        node_type_name = type(node).__name__
        
        # NumberLiteralNode with float value
        if hasattr(node, 'value') and isinstance(getattr(node, 'value', None), float):
            return True
        
        # BinaryOp — recurse into children
        if hasattr(node, 'left') and hasattr(node, 'right'):
            return self._is_float_operand(node.left, depth + 1) or \
                   self._is_float_operand(node.right, depth + 1)
        
        # ArrayIndexNode: check if the array variable has a float element type
        # e.g., v[i] where v: [float] → the element is float
        if node_type_name == 'ArrayIndexNode' or \
           (hasattr(node, 'array') and hasattr(node, 'index') and not hasattr(node, 'left')):
            # Get the array expression (usually an Identifier)
            array_node = getattr(node, 'array', None)
            if array_node and hasattr(array_node, 'name'):
                arr_name = array_node.name
                raw_ta = self._raw_type_annotations.get(arr_name, '')
                if 'float' in raw_ta.lower() or 'f64' in raw_ta.lower() or 'f32' in raw_ta.lower():
                    return True
                # Also check ctx.variables resolved type
                if arr_name in self.ctx.variables:
                    vt = self.ctx.variables[arr_name]
                    vt_str = str(vt).lower()
                    if 'float' in vt_str or 'f64' in vt_str or 'f32' in vt_str:
                        return True
        
        # Identifier — look up declared type from ctx.variables
        if hasattr(node, 'name') and not hasattr(node, 'array'):
            var_name = node.name
            if hasattr(self.ctx, 'variables') and var_name in self.ctx.variables:
                var_type = self.ctx.variables[var_name]
                type_str = str(var_type).lower()
                if 'float' in type_str or 'f64' in type_str or 'f32' in type_str or 'double' in type_str:
                    return True
                # Check PrimitiveType enum
                ptype = getattr(var_type, 'value', None) or getattr(var_type, 'type', None)
                if ptype:
                    pt_str = str(ptype).lower()
                    if 'f64' in pt_str or 'f32' in pt_str or 'float' in pt_str:
                        return True
            # Also check raw type annotations for plain float variables.
            # internal-ref: alleen als ctx.variables het type NIET kent — de raw-annotatie
            # mapt op NAAM, niet op scope, dus een float-parameter versie infecteerde puti's
            # en main's int-n met 'float' → n+1 werd fadd → double-bits als index → segfault.
            if var_name not in getattr(self.ctx, 'variables', {}):
                raw_ta = self._raw_type_annotations.get(var_name, '')
                if 'float' in raw_ta.lower() or 'f64' in raw_ta.lower() or 'f32' in raw_ta.lower():
                    return True
            # internal-ref: let-init transitiviteit. `let freq = accesses /
            # age_hours` heeft geen annotatie én (nog) geen ctx.variables-
            # type wanneer de print-dispatch vraagt — maar de initializer
            # is wél float. Depth-guard voorkomt cycli (depth > 10 stopt
            # elders al). Alleen raken als de initializer bestaat.
            if var_name in getattr(self, '_current_let_inits', {}):
                _li = self._current_let_inits.get(var_name)
                if _li is not None and _li is not node:
                    if self._is_float_operand(_li, depth + 1):
                        return True
        
        # CallExpressionNode — float als de callee een float return-type
        # heeft (func_return_types registry). internal-ref: zonder deze check
        # werd `s + scale(3.0) * b[..]` als INTEGER mul geconverteerd in
        # NIR (t_39 = mul i64 op raw double bits) — pure-C gaf 0 i.p.v.
        # 2304, en de LLVM-kant moest het met bitcasts redden.
        if node_type_name == 'CallExpressionNode' or \
           (hasattr(node, 'callee') and hasattr(node, 'arguments') and
                not hasattr(node, 'left')):
            callee = getattr(node, 'callee', None)
            callee_name = getattr(callee, 'name', None) or (
                str(callee) if callee is not None else '')
            if callee_name:
                ret_type = self.func_return_types.get(callee_name)
                if ret_type is not None:
                    rt_str = str(ret_type).lower()
                    if ('float' in rt_str or 'f64' in rt_str or
                            'f32' in rt_str or 'double' in rt_str):
                        return True

        # Parenthesized expression — recurse into inner
        if hasattr(node, 'expr') and not hasattr(node, 'left') and not hasattr(node, 'array'):
            return self._is_float_operand(node.expr, depth + 1)

        # internal-ref: CastExpressionNode (`x as float` / `(float)x`). Het
        # cast-doeltype bepaalt de typeklasse: een cast naar float/f64/double
        # is een float-operand. Zonder deze check viel `let f = (float)w;
        # print(f)` door naar print_int → raw bits als getal geprint.
        if node_type_name in ('CastExpressionNode', 'CAST_EXPRESSION', 'CastExpr') \
                and hasattr(node, 'target_type'):
            tt = str(getattr(node, 'target_type', '') or '').lower()
            if 'float' in tt or 'f64' in tt or 'double' in tt or 'f32' in tt:
                return True

        return False

    def _is_int_operand(self, node: Any, depth: int = 0) -> bool:
        """internal-ref: spiegel van _is_float_operand voor BEWEZEN int-waarden.

        Alleen uitsluitend-bewijsbare bronnen (geen 'twijfel = int' — dat is
        precies hoe stil-0-bugs ontstaan):
          - int-literal (NumberLiteralNode met int value)
          - int-getypeerde var (ctx.variables of raw annotation)
          - int-returnende fn-call (func_return_types registry)
          - int-lid van binary expr (recursief, depth-guard)
          - (int)x-cast (CastExpressionNode target_type int/iNN)
        ArrayIndexNode op int-buffer laat ik bewust buiten (de GEP-load
        klasse is niet uniform geregistreerd) — twijfel = geen hard error.
        """
        if node is None or depth > 10:
            return False

        node_type_name = type(node).__name__

        # NumberLiteralNode met int value (bool is subclass van int: uitsluiten)
        _v = getattr(node, 'value', None)
        if _v is not None and not isinstance(_v, bool) and isinstance(_v, int):
            return True

        # BinaryOp — recurse into children
        if hasattr(node, 'left') and hasattr(node, 'right'):
            return self._is_int_operand(node.left, depth + 1) or \
                   self._is_int_operand(node.right, depth + 1)

        # Identifier — declared int type
        if hasattr(node, 'name') and not hasattr(node, 'array'):
            var_name = node.name
            if hasattr(self.ctx, 'variables') and var_name in self.ctx.variables:
                vt = self.ctx.variables[var_name]
                vt_str = str(vt).lower()
                if _is_int_type_str(vt_str):
                    return True
            raw_ta = self._raw_type_annotations.get(var_name, '')
            if _is_int_type_str(raw_ta.lower()):
                return True

        # CallExpressionNode — int-returnende callee
        if node_type_name == 'CallExpressionNode' or \
           (hasattr(node, 'callee') and hasattr(node, 'arguments') and
                not hasattr(node, 'left')):
            callee = getattr(node, 'callee', None)
            callee_name = getattr(callee, 'name', None) or ''
            if callee_name:
                ret_type = self.func_return_types.get(callee_name)
                if ret_type is not None:
                    if _is_int_type_str(str(ret_type).lower()):
                        return True

        # Parenthesized expression — recurse
        if hasattr(node, 'expr') and not hasattr(node, 'left') and not hasattr(node, 'array'):
            return self._is_int_operand(node.expr, depth + 1)

        # (int)x-cast
        if node_type_name in ('CastExpressionNode', 'CAST_EXPRESSION', 'CastExpr') \
                and hasattr(node, 'target_type'):
            if _is_int_type_str(str(getattr(node, 'target_type', '') or '').lower()):
                return True

        return False

    def _field_access_is_string(self, node: Any) -> bool:
        """NOO-3455: is een FieldAccessNode (obj.veld) een `str`-veld?

        Eerst via het declared object-type (ctx.variables: 'MP', '*MP' of
        StructType); kent geen enkel geregistreerd struct het veld als str, dan
        is het geen string. Heeft een ander struct hetzelfde veld niet-str, dan
        is de fallback ambigu -> False (print_int op een echte string is lelijk,
        print_str op een int is een SEGV)."""
        field = getattr(node, 'field_name', '') or getattr(node, 'field', '') or getattr(node, 'member', '')
        if not field:
            return False
        str_fields = getattr(self, 'string_fields', {})
        if not str_fields:
            return False
        declared = None
        obj = getattr(node, 'object', None)
        oname = getattr(obj, 'name', '') if obj is not None else ''
        if oname:
            variables = getattr(self.ctx, 'variables', {})
            for key in (oname, getattr(self.ctx, 'original_to_unique', {}).get(oname, oname)):
                vt = variables.get(key)
                if isinstance(vt, str):
                    declared = vt
                elif isinstance(vt, PointerType) and isinstance(vt.pointee_type, StructType):
                    declared = getattr(vt.pointee_type, 'name', None)
                elif isinstance(vt, PointerType) and isinstance(vt.pointee_type, str):
                    declared = vt.pointee_type
                elif isinstance(vt, StructType):
                    declared = getattr(vt, 'name', None)
                if declared:
                    break
        if declared:
            dname = declared.lstrip('*')
            if dname in str_fields:
                return field in str_fields[dname]
            return False
        # Object-type onbekend: veld moet in >=1 struct str zijn en in GEEN
        # geregistreerd struct een niet-str-veld met dezelfde naam.
        if not any(field in fs for fs in str_fields.values()):
            return False
        for stype in getattr(self.ctx, 'struct_types', {}).values():
            if stype.name not in str_fields or field not in str_fields[stype.name]:
                for f in getattr(stype, 'fields', []):
                    if getattr(f, 'name', f[0] if isinstance(f, (list, tuple)) else f) == field:
                        return False
        return True

    def _is_string_concat_side(self, node: Any, _depth: int = 0) -> bool:
        """NOO-3455: is deze operand van een `+` aantoonbaar een string?
        Precies bewezen typen alleen (een vals positief = print_str op een
        int = SEGV): str-letteraal, var/param met str-annotatie (raw) of in
        ctx.string_vars, str-veld via _field_access_is_string, call naar een
        functie met str-return (functions_is_str_return), geneste `+`."""
        if node is None or _depth > 8:
            return False
        from noodle_lang.parser_new import (StringLiteralNode, IdentifierNode, FieldAccessNode,
                                            BinaryExpressionNode)
        tn = type(node).__name__
        if isinstance(node, StringLiteralNode) or tn in ('STRING_LITERAL', 'StringLiteralNode'):
            return True
        if isinstance(node, IdentifierNode):
            nm = getattr(node, 'name', '')
            rta = str(getattr(self, '_raw_type_annotations', {}).get(nm, '') or '').strip().lower()
            if rta:
                return rta in ('str', 'string')
            return nm in getattr(self.ctx, 'string_vars', set())
        if isinstance(node, FieldAccessNode):
            return self._field_access_is_string(node)
        if tn in ('FUNCTION_CALL', 'FunctionCallNode', 'CallExpressionNode'):
            callee = getattr(node, 'callee', None) or getattr(node, 'function', None)
            cn = getattr(callee, 'name', '') or getattr(callee, 'field_name', '')
            if cn == 'str':
                return True
            return cn in getattr(self, 'functions_is_str_return', set()) or cn in getattr(self, 'functions_is_str_return', ())
        if isinstance(node, BinaryExpressionNode) and getattr(node, 'operator', '') == '+':
            return (self._is_string_concat_side(getattr(node, 'left', None), _depth + 1)
                    or self._is_string_concat_side(getattr(node, 'right', None), _depth + 1))
        return False

    def _is_string_expr(self, left_node: Any, right_node: Any) -> bool:
        """Check if a + b is string concatenation (not integer addition).
        
        Detects by looking at the original AST nodes:
        - StringLiteralNode means it's definitely a string
        - CallExpressionNode to str() means string result
        - IdentifierNode for a tracked string variable
        """
        def _is_string(node) -> bool:
            if node is None:
                return False
            node_type = getattr(node, 'type', None)
            if node_type is None:
                node_type = type(node).__name__
            else:
                node_type = getattr(node_type, 'value', str(node_type))
            
            # String literal
            if node_type in ('string_literal', 'StringLiteralNode'):
                return True
            # str() call
            if node_type in ('call_expression', 'CallExpressionNode'):
                callee = getattr(node, 'callee', None) or getattr(node, 'function', None)
                if callee and getattr(callee, 'name', '') == 'str':
                    return True
            # Check if identifier refers to a known string variable
            if node_type in ('identifier', 'IdentifierNode'):
                var_name = getattr(node, 'name', '')
                # NOO-3455: raw-annotatie eerst (spiegel van
                # _is_string_concat_side). ctx.string_vars is een bare-name-set
                # over de hele link-unit: pp_str_lt(a: str, b: str) registreert
                # 'a'/'b', en de int64-loops a/b in pp_render_map kregen daardoor
                # < als strcmp(i,i) -> SEGV (bewezen in pp_step3c).
                _rta_cmp = str(getattr(self, '_raw_type_annotations', {}).get(var_name, '') or '').strip().lower()
                if _rta_cmp:
                    return _rta_cmp in ('str', 'string')
                if var_name in self.ctx.string_vars:
                    return True
            # Binary + with a string operand (recursive for chained concat)
            if node_type in ('binary_expression', 'BinaryExpressionNode'):
                op = getattr(node, 'operator', getattr(node, 'op', ''))
                if op == '+':
                    # If either side is string, the whole thing is string concat
                    return _is_string(node.left) or _is_string(node.right)
            # Member access like self.value, func.name (could be string field)
            if node_type in ('member_access', 'MemberAccessNode', 'FieldAccessNode'):
                field = getattr(node, 'field', getattr(node, 'member', ''))
                if field in ('value', 'location'):
                    return True
                # Check if the field is a known string field in any registered struct
                for struct_name, str_field_set in self.string_fields.items():
                    if field in str_field_set:
                        return True
            # internal-ref: String array element access (arr[i] where arr is [str])
            # The result of indexing a string array is a full string, not a char code.
            if node_type in ('index_expression', 'IndexExpressionNode', 'IndexNode', 'array_index'):
                arr = getattr(node, 'array', getattr(node, 'object', None))
                if arr is not None:
                    arr_inner_type = type(arr).__name__
                    if arr_inner_type in ('identifier', 'IdentifierNode'):
                        arr_name = getattr(arr, 'name', '')
                        unique_name = self.ctx.original_to_unique.get(arr_name, arr_name)
                        # Check if this variable is declared as [str] / [string]
                        raw_ta = getattr(self, '_raw_type_annotations', {}).get(arr_name, '') or \
                                 getattr(self, '_raw_type_annotations', {}).get(unique_name, '')
                        if raw_ta and raw_ta.strip().lower() in ('[str]', '[string]', 'str[]', 'string[]'):
                            return True
            return False
        
        return _is_string(left_node) or _is_string(right_node)

    def _has_char_literal(self, left_node: Any, right_node: Any) -> bool:
        """Check if either side of a comparison is a true char literal (integer byte value).
        
        IMPORTANT: StringLiteralNode with len==1 is NOT a char literal in flat_i64 mode.
        In flat_i64, all strings are int64_t pointers to heap data. Comparing them with
        >= or <= requires strcmp, not integer comparison. Only return True for nodes that
        genuinely hold an integer byte value (e.g., from __builtin_string_char_code).
        
        ALSO: if one side is an int-typed identifier and the other is a 1-char string literal,
        this is a char_code comparison (e.g., ch == " " where ch = string_char_code(...)).
        """
        def _is_char(node) -> bool:
            if node is None:
                return False
            node_type = getattr(node, 'type', None)
            if node_type is not None:
                node_type = getattr(node_type, 'value', str(node_type))
            else:
                node_type = type(node).__name__
            # CharLiteralNode or char_literal type (if the language has this)
            if node_type in ('char_literal', 'CharLiteralNode'):
                return True
            # CallExpressionNode to __builtin_string_char_code returns an integer
            if node_type in ('call_expression', 'CallExpressionNode'):
                callee = getattr(node, 'callee', None) or getattr(node, 'function', None)
                if callee and getattr(callee, 'name', '') == '__builtin_string_char_code':
                    return True
            return False
        
        def _is_int_identifier(node) -> bool:
            """Check if node is an identifier that holds an int (not a string)."""
            if node is None:
                return False
            node_type = getattr(node, 'type', None)
            if node_type is not None:
                node_type = getattr(node_type, 'value', str(node_type))
            else:
                node_type = type(node).__name__
            if node_type in ('identifier', 'IdentifierNode'):
                var_name = getattr(node, 'name', '')
                # If it's tracked as a string var, it's NOT an int
                # internal-ref: Also check uniquified name and raw type annotation
                unique_name = self.ctx.original_to_unique.get(var_name, var_name)
                if var_name in self.ctx.string_vars or unique_name in self.ctx.string_vars:
                    return False
                # internal-ref: Check raw type annotation — str/string/[str] = NOT int
                raw_ta = getattr(self, '_raw_type_annotations', {}).get(var_name, '') or \
                         getattr(self, '_raw_type_annotations', {}).get(unique_name, '')
                if raw_ta and raw_ta.strip().lower() in ('str', 'string', '[str]', '[string]', 'str[]', 'string[]'):
                    return False
                # If it's a known variable (in declared or parameters), it's likely int
                return True
            return False
        
        def _is_single_char_string(node) -> bool:
            """Check if node is a string literal with exactly 1 character."""
            if node is None:
                return False
            node_type = getattr(node, 'type', None)
            if node_type is not None:
                node_type = getattr(node_type, 'value', str(node_type))
            else:
                node_type = type(node).__name__
            if node_type in ('string_literal', 'StringLiteralNode'):
                val = getattr(node, 'value', '')
                return len(val) == 1
            return False
        
        # Direct char literal detection
        if _is_char(left_node) or _is_char(right_node):
            return True
        
        # int identifier compared with 1-char string literal: char_code comparison
        if _is_int_identifier(left_node) and _is_single_char_string(right_node):
            return True
        if _is_single_char_string(left_node) and _is_int_identifier(right_node):
            return True
        
        # String index expression (str[i]) compared with 1-char string literal
        # str[i] is converted to __builtin_string_char_code() which returns int64.
        # Comparing that int with a string literal via string_equals() crashes.
        #
        # internal-ref CRITICAL: This must NOT match arr[i] where arr is a STRING ARRAY
        # ([str] type). arr[i] returns a full string (pointer), not a char code.
        # Only match when the array being indexed is itself a scalar string variable
        # (str[i] = char extraction), not when it's a string array element access.
        def _is_string_index(node) -> bool:
            """Check if node is str[i] index expression (returns int64 char code)."""
            if node is None:
                return False
            node_type = getattr(node, 'type', None)
            if node_type is not None:
                node_type = getattr(node_type, 'value', str(node_type))
            else:
                node_type = type(node).__name__
            if node_type in ('index_expression', 'IndexExpressionNode', 'IndexNode', 'array_index'):
                # Check if the array being indexed is a string
                arr = getattr(node, 'array', getattr(node, 'object', None))
                if arr is not None:
                    arr_type = getattr(arr, 'type', None)
                    if arr_type is not None:
                        arr_type = getattr(arr_type, 'value', str(arr_type))
                    else:
                        arr_type = type(arr).__name__
                    # Member access on self/identifier that's a string field
                    if arr_type in ('member_access', 'MemberAccessNode', 'FieldAccessNode'):
                        return True
                    if arr_type in ('identifier', 'IdentifierNode'):
                        arr_name = getattr(arr, 'name', '')
                        # internal-ref: Only treat as string-index (char code) if the
                        # variable is a SCALAR string — NOT a string array ([str]).
                        # String array elements are full strings, not char codes.
                        # Check both original and uniquified names in string_vars.
                        unique_name = self.ctx.original_to_unique.get(arr_name, arr_name)
                        is_str_var = arr_name in self.ctx.string_vars or unique_name in self.ctx.string_vars
                        if is_str_var:
                            # Check raw type annotation: if it's [str] or [string],
                            # this is array element access, not char extraction.
                            raw_ta = getattr(self, '_raw_type_annotations', {}).get(arr_name, '') or \
                                     getattr(self, '_raw_type_annotations', {}).get(unique_name, '')
                            if raw_ta and raw_ta.strip().startswith('['):
                                return False  # String array element — NOT char code
                            return True
                    # internal-ref: Index expression on a scalar string variable (str[i])
                    # compared with 1-char string literal = char code comparison.
                    # But NOT for string arrays ([str]) — those are string element access.
                    other_node = right_node if node is left_node else left_node
                    if _is_single_char_string(other_node):
                        # Check if the array is a string array — if so, skip (it's string element access)
                        arr_id = getattr(arr, 'name', '') if arr_type in ('identifier', 'IdentifierNode') else ''
                        if arr_id:
                            unique_name = self.ctx.original_to_unique.get(arr_id, arr_id)
                            raw_ta = getattr(self, '_raw_type_annotations', {}).get(arr_id, '') or \
                                     getattr(self, '_raw_type_annotations', {}).get(unique_name, '')
                            if raw_ta and raw_ta.strip().lower() in ('[str]', '[string]', 'str[]', 'string[]'):
                                return False  # String array element — NOT char code
                        return True
            return False
        
        if _is_string_index(left_node) and _is_single_char_string(right_node):
            return True
        if _is_single_char_string(left_node) and _is_string_index(right_node):
            return True
        
        return False


    def _convert_char_literal_to_int(self, ast_node: Any, nir_operand: Any) -> Any:
        """Convert a 1-char string literal to its ASCII int value for integer comparison.
        
        When comparing char_code results (int64) with string literals like " ",
        we need to use the ASCII value (32) instead of the string pointer.
        """
        if ast_node is None:
            return nir_operand
        node_type = getattr(ast_node, 'type', None)
        if node_type is not None:
            node_type = getattr(node_type, 'value', str(node_type))
        else:
            node_type = type(ast_node).__name__
        if node_type in ('string_literal', 'StringLiteralNode'):
            val = getattr(ast_node, 'value', '')
            if len(val) == 1:
                return Literal(value=ord(val[0]))
        if node_type in ('char_literal', 'CharLiteralNode'):
            val = getattr(ast_node, 'value', 0)
            if isinstance(val, str) and len(val) == 1:
                return Literal(value=ord(val[0]))
            return Literal(value=int(val))
        return nir_operand

    def _convert_ternary_expr(self, node: Any) -> Any:
        """Convert ternary expression: condition ? true_expr : false_expr
        Desugars to NIR select instruction."""
        from noodlecore.nir.ast import SelectInst
        
        condition = self._convert_expression(getattr(node, 'condition', None))
        true_val = self._convert_expression(getattr(node, 'true_expr', None))
        false_val = self._convert_expression(getattr(node, 'false_expr', None))
        
        if condition is None:
            return Literal(value=0)
        
        # Flatten any instruction results from sub-expressions
        def flatten(expr):
            if isinstance(expr, (ArithmeticInst, ICmpInst, CallInst)):
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(expr)
                return expr.dest
            elif isinstance(expr, MemoryRef):
                current_block = self._get_current_block()
                if current_block:
                    load_dest = self.ctx.new_temp(prefix="load")
                    load_inst = LoadInst(dest=load_dest, address=expr)
                    current_block.instructions.append(load_inst)
                    return load_dest
            return expr
        
        cond_val = flatten(condition)
        true_v = flatten(true_val) if true_val is not None else Literal(value=0)
        false_v = flatten(false_val) if false_val is not None else Literal(value=0)
        
        # Emit select instruction: result = select cond, true, false
        dest_reg = self.ctx.new_temp()  # Returns Register(name="t123")
        select = SelectInst(condition=cond_val, true_value=true_v, false_value=false_v, dest=dest_reg)
        current_block = self._get_current_block()
        if current_block:
            current_block.instructions.append(select)
        return dest_reg

    def _resolve_ptr_var_type(self, reg: Any) -> Optional[Any]:
        """internal-ref: resolve PointerType for a Register, following SSA aliases.

        skip_box pointer-lets (let buf: *int8 = alloc(n)) alias the var name
        to the temp register (o2u: buf -> t_1). The pointer-arith pad in
        _convert_binary_expr looks up ctx.variables[register-name], which is
        empty for the temp — the pointer-type GEP never fired and the +
        became a plain integer add (and *(buf+i) then silently dropped).
        Follow the alias chain back to the original var with a type.
        """
        name = getattr(reg, 'name', None)
        if not name:
            return None
        # direct hit
        vt = self.ctx.variables.get(name)
        if isinstance(vt, PointerType):
            return vt
        # internal-ref: reverse-walk the SSA alias map — find the original var
        # (with a type) whose unique/temp name is this register.
        seen = {name}
        for _ in range(5):
            prevs = [orig for orig, uniq in self.ctx.original_to_unique.items()
                     if uniq == name and orig not in seen]
            if not prevs:
                break
            found = False
            for prev in prevs:
                seen.add(prev)
                vt = self.ctx.variables.get(prev)
                if isinstance(vt, PointerType):
                    return vt
            name = prevs[0]
        return None

    def _convert_power_expr(self, node: Any) -> Any:
        """internal-ref: base ** exp lowering.

        Float-context → nc_math_pow(raw double bits, raw double bits) —
        libm pow, identieke semantiek als _nc_math_pow_impl (internal-ref).
        Int-context → __nc_ipow(base, exp) — exacte integer-macht via
        square-and-multiply (geen float-drift; `2 ** 10` = 1024 exact).

        Int-literals in float-context (sqrt-patroon `x ** 0.5`, `2 ** x`
        met float x) worden naar double-bits gepromoot — zelfde familie
        als internal-ref FIX B voor nc_math_* call-args.
        """
        import struct as _struct

        left = self._convert_expression(node.left)
        current_block = self._get_current_block()
        if isinstance(left, (ArithmeticInst, ICmpInst, CallInst, GEPInst)):
            if current_block:
                current_block.instructions.append(left)
            left = left.dest
        elif isinstance(left, MemoryRef):
            load_dest = self.ctx.new_temp(prefix="powl")
            load_inst = LoadInst(dest=load_dest, address=left)
            if current_block:
                current_block.instructions.append(load_inst)
            left = load_dest

        right = self._convert_expression(node.right)
        current_block = self._get_current_block()
        if isinstance(right, (ArithmeticInst, ICmpInst, CallInst, GEPInst)):
            if current_block:
                current_block.instructions.append(right)
            right = right.dest
        elif isinstance(right, MemoryRef):
            load_dest = self.ctx.new_temp(prefix="powr")
            load_inst = LoadInst(dest=load_dest, address=right)
            if current_block:
                current_block.instructions.append(load_inst)
            right = load_dest

        # Float-context beslissen op de AST-kant (niet op NIR-waarden):
        # _is_float_operand dekt literals, float-vars, f64-return-calls,
        # [float]-indexering en recursieve binaire exprs.
        is_float = (self._is_float_operand(node.left)
                    or self._is_float_operand(node.right))

        if is_float:
            # Promoot int-literals naar double-bits (internal-ref FIX B-familie):
            # `2 ** x` met float x: 2 moet double-bits zijn, geen i64-2.
            def _to_f64_bits(arg_node, arg_val):
                if (type(arg_node).__name__ == 'NumberLiteralNode'
                        and isinstance(getattr(arg_node, 'value', None), int)
                        and not isinstance(arg_node.value, bool)
                        and isinstance(arg_val, Literal)):
                    bits = _struct.unpack('q', _struct.pack('d', float(arg_node.value)))[0]
                    return Literal(value=bits)
                # Int-variabele/reg in float-context: nc_int_to_float
                # (int-waarde → double-bits), zoals call-args bij
                # gemengde expressies.
                if (arg_node is not None
                        and not isinstance(arg_val, Literal)
                        and type(arg_node).__name__ not in (
                            'NumberLiteralNode',)
                        and not self._is_float_operand(arg_node)):
                    conv = CallInst(
                        dest=self.ctx.new_temp(prefix="i2f"),
                        function=GlobalSymbol(name="nc_int_to_float"),
                        arguments=[arg_val]
                    )
                    cb = self._get_current_block()
                    if cb:
                        cb.instructions.append(conv)
                    return conv.dest
                return arg_val

            base_val = _to_f64_bits(node.left, left)
            exp_val = _to_f64_bits(node.right, right)
            return CallInst(
                dest=self.ctx.new_temp(prefix="pow"),
                function=GlobalSymbol(name="nc_math_pow"),
                arguments=[base_val, exp_val]
            )

        # Int-context: exacte integer-macht.
        return CallInst(
            dest=self.ctx.new_temp(prefix="ipow"),
            function=GlobalSymbol(name="__nc_ipow"),
            arguments=[left, right]
        )

    def _convert_binary_expr(self, node: Any) -> Any:
        """Convert BinaryExpressionNode to ArithmeticInst, ICmpInst, or StoreInst
        
        IMPORTANT: Flattens nested expressions to ensure proper SSA form.
        Any expression that produces an instruction (like CallInst or nested ArithmeticInst)
        is first emitted to the current block, then its result is used.
        """
        op = node.operator
        
        # Handle pointer dereference load: ptr @ idx
        # Generates GEP (compute address) + LoadInst (load value from address).
        if op == '@':
            # Convert the pointer expression
            ptr_val = self._convert_expression(node.left)
            # Convert the index expression
            idx_val = self._convert_expression(node.right)

            # Flatten if needed
            if isinstance(ptr_val, (ArithmeticInst, ICmpInst, CallInst, GEPInst)):
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(ptr_val)
                ptr_val = ptr_val.dest

            # Generate GEP: compute element address
            gep_dest = self.ctx.new_temp(prefix="gep_at")
            gep_inst = GEPInst(dest=gep_dest, base_ptr=ptr_val, indices=[idx_val])
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(gep_inst)

            # Generate LoadInst: load value from the computed address
            # Wrap the GEP result in a MemoryRef so the C backend can dereference it.
            load_dest = self.ctx.new_temp(prefix="deref")
            load_inst = LoadInst(dest=load_dest, address=MemoryRef(address=gep_dest))
            if current_block:
                current_block.instructions.append(load_inst)

            return load_dest

        # Handle null coalescing: a ?? b
        if op == '??' or op == 'NULL_COALESCE':
            left = self._convert_expression(node.left)
            right = self._convert_expression(node.right)
            
            # Flatten nested instructions
            if isinstance(left, (ArithmeticInst, ICmpInst, CallInst, NullPtrInst)):
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(left)
                left = left.dest
            elif isinstance(left, MemoryRef):
                current_block = self._get_current_block()
                if current_block:
                    load_dest = self.ctx.new_temp(prefix="load")
                    load_inst = LoadInst(dest=load_dest, address=left)
                    current_block.instructions.append(load_inst)
                    left = load_dest
            
            if isinstance(right, (ArithmeticInst, ICmpInst, CallInst, NullPtrInst)):
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(right)
                right = right.dest
            elif isinstance(right, MemoryRef):
                current_block = self._get_current_block()
                if current_block:
                    load_dest = self.ctx.new_temp(prefix="load")
                    load_inst = LoadInst(dest=load_dest, address=right)
                    current_block.instructions.append(load_inst)
                    right = load_dest
            
            # Generate NullCoalescingInst
            result = self.ctx.new_temp(prefix="coalesce")
            inst = NullCoalescingInst(result=result, nullable=left, default=right)
            
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(inst)
            
            return result  # Return the result Register, not the inst object
        
        # === internal-ref: '**' power-operator lowering ===
        # Voorheen lexete `x ** 0.5` als `x * (*0.5)` (deref) en werd het
        # stille vermenigvuldiging. Nu: POWER-token + deze lowering.
        #   - float-context (literal/var/call met float-type aan weerszijden):
        #     nc_math_pow(base_bits, exp_bits) — libm pow op raw bits
        #     (zelfde bit-semantiek als internal-ref _nc_math_pow_impl).
        #   - int-context: __nc_ipow(base, exp) — exacte integer-macht
        #     (acceptatie internal-ref: `2 ** 10` → 1024 zonder float-drift).
        if op == '**':
            return self._convert_power_expr(node)

        # Handle assignment: i = value
        if op == '=':
            # Check if left side is a field access (struct.field = value)
            left_node_type = getattr(node.left, 'node_type', None) or type(node.left).__name__
            
            if left_node_type in ('FIELD_ACCESS', 'FieldAccessNode'):
                # Struct field assignment: obj.field = value
                return self._convert_field_assignment(node.left, node.right)
            
            # Check if left side is an array index access (arr[i] = value)
            if left_node_type in ('ARRAY_INDEX', 'ArrayIndexNode'):
                return self._convert_index_assignment(node.left, node.right)
            
            # Check if left side is a pointer dereference (*p = value)
            if left_node_type in ('UNARY_EXPRESSION', 'UnaryExpressionNode'):
                left_op = getattr(node.left, 'operator', None)
                if left_op == '*':
                    return self._convert_deref_assignment(node.left, node.right)
            
            # Left side is the target variable
            if hasattr(node.left, 'name'):
                var_name = node.left.name
                # Resolve original name to unique NIR name
                var_name = self.ctx.original_to_unique.get(var_name, var_name)
                # internal-ref FIX: Transitive resolution for skip_box aliases
                for _ in range(5):
                    next_name = self.ctx.original_to_unique.get(var_name)
                    if next_name is None or next_name == var_name:
                        break
                    var_name = next_name
                # First convert the right side (may produce multiple instructions)
                value = self._convert_expression(node.right)
                
                # If value is an instruction (like ArithmeticInst), we need to
                # add it to the current block first, then store the result
                if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
                    current_block = self._get_current_block()
                    if current_block:
                        current_block.instructions.append(value)
                    # Store the destination register, not the instruction itself
                    ptr = MemoryRef(address=Register(name=var_name))
                    return StoreInst(address=ptr, value=value.dest)
                elif isinstance(value, MemoryRef):
                    # RHS is a MemoryRef (e.g., from field access like child.next_sibling).
                    # Must LOAD the value from the address before storing.
                    current_block = self._get_current_block()
                    load_dest = self.ctx.new_temp(prefix="ld")
                    load_inst = LoadInst(dest=load_dest, address=value)
                    if current_block:
                        current_block.instructions.append(load_inst)
                    ptr = MemoryRef(address=Register(name=var_name))
                    return StoreInst(address=ptr, value=load_dest)
                else:
                    # Direct value (literal, register)
                    ptr = MemoryRef(address=Register(name=var_name))
                    return StoreInst(address=ptr, value=value)
        
        # Convert left operand - may produce instruction that needs to be emitted
        left = self._convert_expression(node.left)
        left_original = left  # Keep original for pointer arithmetic check

        # If left is a CallInst, emit it and use dest as the Register
        if isinstance(left, CallInst):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(left)
            left = left.dest
            left_original_is_call = True
        else:
            left_original_is_call = False

        # POINTER ARITHMETIC CHECK - Must happen BEFORE any load conversion
        # Check if left is a Register with pointer type (e.g., variable holding a pointer)
        if isinstance(left, Register) and op in ('+', '-', 'add', 'sub'):
            var_type = self.ctx.variables.get(left.name)
            # internal-ref: skip_box-alias (let buf: *T = alloc(..) → temp) heeft
            # geen variables-entry onder de temp-naam — resolve via alias-keten.
            # MAAR: alleen voor '+'. Bij '-' is het idiom vaak ptr - ptr
            # (bv. ffi.nc:394 `(existing - lib.functions) / 80` = index via
            # byte-diff) — dan moet de ruwe int-subtractie blijven.
            if not isinstance(var_type, PointerType) and op in ('+', 'add'):
                var_type = self._resolve_ptr_var_type(left) or var_type
            # Also check if left is a CallInst result — look up function return type
            if not var_type and left_original_is_call and isinstance(left_original, CallInst):
                fn_name = ''
                if isinstance(left_original.function, GlobalSymbol):
                    fn_name = left_original.function.name
                elif hasattr(left_original.function, 'name'):
                    fn_name = left_original.function.name
                if fn_name:
                    var_type = self.func_return_types.get(fn_name)
            # internal-ref (NOO-3455): str-call + string-literal is string-CONCAT,
            # geen pointer-arithmetic: `substring(s,0,n) + "..."` had hier GEP
            # i8 met de literal als index -> SEGV. _is_string_expr vangt literal/
            # string-var aan de rechterkant; puur-int offset-buffers blijven GEP.
            _str_cat = op in ('+', 'add') and self._is_string_expr(node.left, node.right)
            if isinstance(var_type, PointerType) and not _str_cat:
                # This is pointer arithmetic - generate GEP instead of add/sub
                right = self._convert_expression(node.right)
                if isinstance(right, (ArithmeticInst, ICmpInst, CallInst)):
                    current_block = self._get_current_block()
                    if current_block:
                        current_block.instructions.append(right)
                    right = right.dest
                elif isinstance(right, MemoryRef):
                    current_block = self._get_current_block()
                    if current_block:
                        load_dest = self.ctx.new_temp(prefix="load")
                        load_inst = LoadInst(dest=load_dest, address=right)
                        current_block.instructions.append(load_inst)
                        right = load_dest
                
                dest = self.ctx.new_temp()
                if op in ('-', 'sub'):
                    # Negate the index for subtraction
                    neg_index = self.ctx.new_temp(prefix="neg")
                    current_block = self._get_current_block()
                    if current_block:
                        neg_inst = ArithmeticInst(dest=neg_index, opcode='sub', 
                                                   operand1=Literal(value=0), operand2=right)
                        current_block.instructions.append(neg_inst)
                        right = neg_index
                
                return GEPInst(
                    dest=dest,
                    base_ptr=left,
                    source_type=var_type.pointee_type,
                    indices=[right],
                    no_load=True  # Pointer arithmetic — result is address, not value
                )
        
        if isinstance(left, (ArithmeticInst, ICmpInst, CallInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(left)
            left = left.dest  # Use the result register
        elif isinstance(left, MemoryRef):
            # Check for pointer arithmetic BEFORE loading (for address-of results like &x)
            # If this is ptr + n, we want GEP not load + add
            if isinstance(left.address, Register):
                var_type = self.ctx.variables.get(left.address.name)
                # internal-ref: alias-resolutie ook hier (MemoryRef-vorm van een
                # ge-aliaste pointer-var).
                if not isinstance(var_type, PointerType) and op in ('+', 'add'):
                    # internal-ref: alias-resolutie — maar alléén voor '+'. Bij '-'
                    # is het vaak ptr-ptr byte-diff (ffi.nc:394) → ruwe sub.
                    var_type = self._resolve_ptr_var_type(left.address) or var_type
                # internal-ref (NOO-3455): zelfde guard als de Register-tak —
                # str-var + string-literal is concat, geen byte-GEP.
                _str_cat_mr = op in ('+', 'add') and self._is_string_expr(node.left, node.right)
                if isinstance(var_type, PointerType) and op in ('+', '-', 'add', 'sub') and not _str_cat_mr:
                    # This is pointer arithmetic on a *T variable.
                    # The variable HOLDS a pointer (e.g., s = "Hello"; s + 1).
                    # We must LOAD the variable first to get the actual pointer value,
                    # then do byte-level GEP on that loaded address.
                    # (Previous bug: used stack slot address directly → segfault.)
                    current_block = self._get_current_block()
                    if current_block:
                        ptr_load_dest = self.ctx.new_temp(prefix="ptrval")
                        ptr_load = LoadInst(dest=ptr_load_dest, address=left)
                        current_block.instructions.append(ptr_load)
                    else:
                        ptr_load_dest = left.address
                    # Convert right operand
                    right = self._convert_expression(node.right)
                    if isinstance(right, (ArithmeticInst, ICmpInst, CallInst)):
                        current_block = self._get_current_block()
                        if current_block:
                            current_block.instructions.append(right)
                        right = right.dest
                    elif isinstance(right, MemoryRef):
                        current_block = self._get_current_block()
                        if current_block:
                            load_dest = self.ctx.new_temp(prefix="load")
                            load_inst = LoadInst(dest=load_dest, address=right)
                            current_block.instructions.append(load_inst)
                            right = load_dest
                    
                    dest = self.ctx.new_temp()
                    if op in ('-', 'sub'):
                        # Negate the index for subtraction
                        neg_index = self.ctx.new_temp(prefix="neg")
                        current_block = self._get_current_block()
                        if current_block:
                            neg_inst = ArithmeticInst(dest=neg_index, opcode='sub', 
                                                       operand1=Literal(value=0), operand2=right)
                            current_block.instructions.append(neg_inst)
                            right = neg_index
                    
                    return GEPInst(
                        dest=dest,
                        base_ptr=ptr_load_dest,
                        source_type=var_type.pointee_type,
                        indices=[right],
                        no_load=True  # Pointer arithmetic — result is address, not value
                    )
            
            # Not pointer arithmetic - load the value
            current_block = self._get_current_block()
            if current_block:
                load_dest = self.ctx.new_temp(prefix="load")
                load_inst = LoadInst(dest=load_dest, address=left)
                current_block.instructions.append(load_inst)
                left = load_dest
        
        # SHORT-CIRCUIT EVALUATION for && and ||
        # Must happen BEFORE evaluating right operand to prevent null dereference crashes.
        # E.g., `ptr != null && ptr.field` must NOT evaluate `ptr.field` if ptr is null.
        # This is the Python pipeline equivalent of Fix Round 38's nir_converter.nc fix.
        # It ensures the self-hosted binary's own code has proper short-circuit evaluation.
        op_resolved = {'+': 'add', '-': 'sub', '*': 'mul', '/': 'div', '%': 'srem'}.get(op, op)
        if op_resolved in ('and', 'or', '&&', '||'):
            is_and = op_resolved in ('and', '&&')
            current_block = self._get_current_block()
            if current_block is None:
                # Fallback: no current block (shouldn't happen normally)
                right = self._convert_expression(node.right)
                if isinstance(right, (ArithmeticInst, ICmpInst, CallInst)):
                    right = right.dest
                elif isinstance(right, MemoryRef):
                    load_dest = self.ctx.new_temp(prefix="load")
                    right = load_dest
                dest = self.ctx.new_temp()
                opcode = 'and' if is_and else 'or'
                return ArithmeticInst(dest=dest, opcode=opcode, operand1=left, operand2=right)

            # Create result alloca + initial store
            result_alloca = self.ctx.new_temp(prefix="sc_res")
            current_block.instructions.append(AllocInst(dest=result_alloca, size=Literal(value=1)))

            # For &&: store 0 (false) initially; for ||: store 1 (true) initially
            init_val = Literal(value=0) if is_and else Literal(value=1)
            current_block.instructions.append(StoreInst(address=MemoryRef(address=result_alloca), value=init_val))

            # Create blocks
            rhs_label = self.ctx.new_block("sc_rhs")
            merge_label = self.ctx.new_block("sc_merge")

            # Conditional branch:
            # &&: if left is true -> rhs (evaluate right); false -> merge (short-circuit, result=0)
            # ||: if left is true -> merge (short-circuit, result=1); false -> rhs (evaluate right)
            if is_and:
                cond_br = ConditionalBranchInst(condition=left, true_target=rhs_label, false_target=merge_label)
            else:
                cond_br = ConditionalBranchInst(condition=left, true_target=merge_label, false_target=rhs_label)
            current_block.instructions.append(cond_br)

            # RHS block: evaluate right operand ONLY here, store result, branch to merge
            rhs_block_obj = BasicBlock(label=rhs_label, instructions=[])
            self.blocks.append(rhs_block_obj)
            self.ctx.current_block = rhs_label

            right = self._convert_expression(node.right)

            # Materialize right operand
            rhs_cur = self._get_current_block()
            if isinstance(right, (ArithmeticInst, ICmpInst, CallInst)):
                rhs_cur.instructions.append(right)
                right = right.dest
            elif isinstance(right, MemoryRef):
                load_dest = self.ctx.new_temp(prefix="load")
                rhs_cur.instructions.append(LoadInst(dest=load_dest, address=right))
                right = load_dest

            # Store right operand result into alloca
            rhs_cur.instructions.append(StoreInst(address=MemoryRef(address=result_alloca), value=right))
            rhs_cur.instructions.append(BranchInst(target=merge_label))

            # Merge block: load result from alloca
            merge_block_obj = BasicBlock(label=merge_label, instructions=[])
            self.blocks.append(merge_block_obj)
            self.ctx.current_block = merge_label

            load_result = self.ctx.new_temp(prefix="sc")
            merge_block_obj.instructions.append(LoadInst(dest=load_result, address=MemoryRef(address=result_alloca)))

            return load_result
        
        # Convert right operand - may produce instruction that needs to be emitted
        right = self._convert_expression(node.right)
        if isinstance(right, (ArithmeticInst, ICmpInst, CallInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(right)
            right = right.dest  # Use the result register
        elif isinstance(right, MemoryRef):
            # MemoryRef needs to be loaded first
            current_block = self._get_current_block()
            if current_block:
                load_dest = self.ctx.new_temp(prefix="load")
                load_inst = LoadInst(dest=load_dest, address=right)
                current_block.instructions.append(load_inst)
                right = load_dest
        
        dest = self.ctx.new_temp()
        
        # Map symbolic operators to NIR opcode names
        # NOTE: bitwise & | ^ use 'band'/'bor'/'bxor' to distinguish from
        # logical && || which map to 'and'/'or' (boolean, normalized != 0)
        op_map = {
            '+': 'add',
            '-': 'sub',
            '*': 'mul',
            '/': 'div',
            '%': 'srem',
            '&': 'band',
            '|': 'bor',
            '^': 'bxor',
            '<<': 'shl',
            '>>': 'ashr',
        }
        
        # Convert symbolic operators to named opcodes
        op = op_map.get(op, op)
        
        # String concatenation: if op is 'add' and either operand is a string,
        # emit string_concat call instead of integer add.
        if op == 'add' and self._is_string_expr(node.left, node.right):
            # Emit: dest = string_concat(left, right)
            return CallInst(
                dest=dest,
                function=GlobalSymbol(name="string_concat"),
                arguments=[left, right]
            )
        
        # Arithmetic operators
        if op in ('add', 'sub', 'mul', 'div', 'srem'):
            # FLOAT DETECTION: if either operand is a float literal or float-typed,
            # use float opcodes (fadd/fsub/fmul/fdiv) so the C codegen knows to
            # emit _nc_fop() instead of integer arithmetic.
            is_float_op = self._is_float_operand(node.left) or self._is_float_operand(node.right)
            if is_float_op:
                float_op_map = {'add': 'fadd', 'sub': 'fsub', 'mul': 'fmul', 'div': 'fdiv', 'srem': 'srem'}
                op = float_op_map.get(op, op)
            return ArithmeticInst(dest=dest, opcode=op, operand1=left, operand2=right)
        
        # Bitwise operators — integer ops, not boolean-normalized
        if op in ('band', 'bor', 'bxor', 'shl', 'ashr'):
            return ArithmeticInst(dest=dest, opcode=op, operand1=left, operand2=right)
        
        # Boolean operators - and/or work on i1 (boolean) values
        # Result of comparisons (ICmpInst) is i1, so and/or combine them
        # Parser uses && and || for and/or keywords
        if op in ('and', 'or', '&&', '||'):
            opcode = 'and' if op in ('and', '&&') else 'or'
            return ArithmeticInst(dest=dest, opcode=opcode, operand1=left, operand2=right)
        
        # Comparison operators - map to LLVM icmp predicates
        cmp_map = {
            '==': 'eq',
            '!=': 'ne',
            '<': 'slt',
            '>': 'sgt',
            '<=': 'sle',
            '>=': 'sge',
        }
        
        if op in cmp_map:
            # String comparison: use string_equals/strcmp instead of pointer icmp
            # But NOT for char literal comparisons like ch >= 'a' which use integer bytes
            is_str_cmp = self._is_string_expr(node.left, node.right)
            has_char = self._has_char_literal(node.left, node.right)
            if is_str_cmp and not has_char:
                if op in ('==', '!='):
                    # Equality: use string_equals()
                    call = CallInst(
                        dest=dest,
                        function=GlobalSymbol(name="string_equals"),
                        arguments=[left, right]
                    )
                    if op == '!=':
                        # For !=, invert the result: dest = (dest == 0)
                        return ICmpInst(dest=dest, predicate='eq',
                                        operand1=call, operand2=Literal(value=0))
                    return call
                else:
                    # Ordering: < > <= >= use __nc_wrap_strcmp then compare result to 0
                    strcmp_dest = self.ctx.new_temp(prefix="strcmp")
                    strcmp_call = CallInst(
                        dest=strcmp_dest,
                        function=GlobalSymbol(name="__nc_wrap_strcmp"),
                        arguments=[left, right]
                    )
                    # Emit the strcmp call to current block
                    current_block = self._get_current_block()
                    if current_block:
                        current_block.instructions.append(strcmp_call)
                    # Map ordering predicates to comparison with 0
                    # strcmp < 0 means a < b, strcmp > 0 means a > b
                    order_pred_map = {
                        '<': 'slt', '>': 'sgt', '<=': 'sle', '>=': 'sge',
                    }
                    return ICmpInst(dest=dest, predicate=order_pred_map[op],
                                    operand1=strcmp_dest, operand2=Literal(value=0))
            # If this is a char_code comparison, convert any 1-char string literals to their ASCII int value
            # so we get (charcode_int == 32) instead of (charcode_int == string_ptr) 
            if has_char:
                right = self._convert_char_literal_to_int(node.right, right)
                left = self._convert_char_literal_to_int(node.left, left)
            
            # Float comparison: if either operand is float, use _nc_fcmp_i instead of integer ICmpInst
            if self._is_float_operand(node.left) or self._is_float_operand(node.right):
                fcmp_op_map = {'==': 0, '!=': 1, '<': 2, '>': 3, '<=': 4, '>=': 5}
                call = CallInst(
                    dest=dest,
                    function=GlobalSymbol(name="_nc_fcmp_i"),
                    arguments=[
                        Literal(value=fcmp_op_map[op]),
                        left,
                        right
                    ]
                )
                return call
            
            return ICmpInst(dest=dest, predicate=cmp_map[op], operand1=left, operand2=right)
        
        # Fallback
        return ArithmeticInst(dest=dest, opcode='add', operand1=left, operand2=right)
    
    def _convert_unary_expr(self, node: Any) -> Any:
        """Convert UnaryExpressionNode to NIR instruction"""
        op = node.operator

        # internal-ref r14b: &arr[i] — adres-context lowering VÓÓR de operand-
        # conversie. _convert_expression op de IndexExpr emit GEP+Load
        # (waarde), waarna & een MemoryRef op de geladen WAARDE maakte —
        # out-params kregen element-bezit i.p.v. adres (validator.ll
        # ssa_get_operands '&operands[0]'-arg). Gebruik de bestaande
        # addr-lowering (GEP, geen load) en geef het adres door.
        from noodle_lang.parser_new import ArrayIndexNode
        if op == '&' and isinstance(node.operand, ArrayIndexNode):
            return self._convert_array_index_addr(node.operand)

        operand = self._convert_expression(node.operand)
        
        # internal-ref: value-operands (-, !, ~) op een field-access (obj.f)
        # krijgen een MemoryRef (veld-ADRES uit de GEP). Zonder load gaat
        # de generator het ADRES in de arithmetic gebruiken (sub i64 0,
        # %gep -> type-error ptr vs i64). Binary exprs laden expliciet
        # (regel FIELD_ACCESS in _convert_binary); unaries hier ook.
        if op in ('-', '!', '~') and isinstance(operand, MemoryRef) \
                and not getattr(operand, 'is_addr_of', False):
            load_dest = self.ctx.new_temp(prefix="un_ld")
            load_inst = LoadInst(address=operand, dest=load_dest)
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(load_inst)
            operand = load_dest
        
        # Address-of operator: &var returns pointer to variable
        if op == '&':
            # Return MemoryRef (pointer) to the operand, marked as address-of
            # so that function call arguments pass the ADDRESS, not the loaded value
            if isinstance(operand, Register):
                return MemoryRef(address=operand, is_addr_of=True)
            elif isinstance(operand, MemoryRef):
                # && case - already a pointer, just return it (preserve addr_of flag)
                operand.is_addr_of = True
                return operand
            elif isinstance(operand, GEPInst):
                # internal-ref r14b: &arr[i] — de GEP IS het adres (no_load=True).
                # Vroeger viel dit door naar de lege-'addr'-tempfallback,
                # waarna de call-site het adres alsnog laadt (load i64, i64*
                # %gep) en de out-param het element-BEZIT kreeg i.p.v. het
                # adres (validator.ll ssa_get_operands(inst, &operands[0],
                # &op_count): '%load_130934' defined with type 'i64' but
                # expected 'ptr'). Return de GEP zélf; call-args geven het
                # gep-register als pointer door (r13-pad).
                return operand
            else:
                # Fallback: create a temp for the address
                return MemoryRef(address=self.ctx.new_temp(prefix="addr"), is_addr_of=True)
        
        # Dereference operator: *ptr loads value from pointer
        # This requires TWO loads in LLVM:
        # 1. Load the pointer from the variable
        # 2. Load the value from that pointer
        if op == '*':
            current_block = self._get_current_block()

            # internal-ref: *(ptr + i) — de operand is pointer-arithmetic die als
            # GEPInst terugkomt (nog NIET aan het blok toegevoegd; het
            # ptr-arith-pad in _convert_binary geeft de GEP terug zonder emit).
            # De GEP IS het element-adres (no_load=True). Voeg hem toe en laad
            # de waarde daarvan. Vóór deze fix viel dit door naar
            # Literal(0) — de load verdween STIL (let c = *(buf+i) → c = 0).
            if isinstance(operand, GEPInst):
                if current_block:
                    current_block.instructions.append(operand)
                # Byte-level detectie (*int8 pointee) hoeft hier NIET: de
                # C-backend markeert de GEP-dest zelf via source_type in
                # _gen_gep (_byte_gep_results) — dit pad hergebruikt die route.
                load_dest2 = self.ctx.new_temp(prefix="deref")
                load_inst2 = LoadInst(dest=load_dest2, address=MemoryRef(address=operand.dest))
                if current_block:
                    current_block.instructions.append(load_inst2)
                return load_dest2

            if current_block:
                # First load: get the pointer from the variable
                ptr_temp = self.ctx.new_temp(prefix="ptr")
                if isinstance(operand, MemoryRef):
                    load_ptr = LoadInst(dest=ptr_temp, address=operand)
                elif isinstance(operand, Register):
                    load_ptr = LoadInst(dest=ptr_temp, address=MemoryRef(address=operand))
                else:
                    return Literal(value=0)
                current_block.instructions.append(load_ptr)
                
                # Second load: get the value from that pointer
                dest = self.ctx.new_temp(prefix="deref")
                load_val = LoadInst(dest=dest, address=MemoryRef(address=ptr_temp))
                current_block.instructions.append(load_val)
                
                return dest
            return Literal(value=0)
        
        # For negation, we do 0 - operand
        if op == '-':
            dest = self.ctx.new_temp()
            # REGEL-073: Use correct zero type (0.0 for floats, 0 for ints)
            if isinstance(operand, Literal) and isinstance(operand.value, float):
                zero = Literal(value=0.0)
            else:
                zero = Literal(value=0)
            return ArithmeticInst(dest=dest, opcode='sub', operand1=zero, operand2=operand)
        
        # Unary plus is a no-op — return operand directly
        if op == '+':
            return operand
        
        # For logical not, we use icmp eq with 0
        # ('not' keyword — internal-ref: viel eerder door naar de add-fallback = stille no-op)
        if op == '!' or op == 'not':
            dest = self.ctx.new_temp()
            zero = Literal(value=0)
            return ICmpInst(dest=dest, predicate='eq', operand1=operand, operand2=zero)
        
        # Bitwise NOT: ~expr → XOR with -1 (all bits set)
        if op == '~':
            dest = self.ctx.new_temp()
            neg_one = Literal(value=-1)
            return ArithmeticInst(dest=dest, opcode='bxor', operand1=operand, operand2=neg_one)
        
        # Fallback
        dest = self.ctx.new_temp()
        return ArithmeticInst(dest=dest, opcode='add', operand1=operand, operand2=Literal(value=0))
    
    def _convert_cast_expr(self, node: Any) -> Any:
        """Convert CastExpressionNode to BitcastInst
        
        Handles type casting: expr as Type
        
        Examples:
        - ptr as *i32     -> bitcast i64* %ptr to i32*
        - *ptr as i64     -> load then bitcast
        - value as f64    -> bitcast i64 %value to f64
        
        IMPORTANT: Bitcast only reinterprets bits - it does NOT convert values.
        For real conversions (i32 to i64), LLVM uses zext/sext/trunc/fpext/fptoui etc.
        For pointer casts, bitcast is safe and zero-cost.
        """
        # Convert the operand
        operand = self._convert_expression(node.operand)
        target_type_str = node.target_type
        
        # If operand is an instruction, emit it first
        if isinstance(operand, (ArithmeticInst, ICmpInst, CallInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(operand)
            operand = operand.dest
        elif isinstance(operand, MemoryRef):
            # For MemoryRef (pointer), load it first
            current_block = self._get_current_block()
            if current_block:
                load_dest = self.ctx.new_temp(prefix="load")
                load_inst = LoadInst(dest=load_dest, address=operand)
                current_block.instructions.append(load_inst)
                operand = load_dest
        
        # Convert target type string to NIRType
        dst_type = self._convert_type(target_type_str)
        if dst_type is None:
            dst_type = PrimitiveTypeNode(PrimitiveType.I64)
        
        # Determine source type
        src_type = None
        if isinstance(operand, Register):
            # Try to get type from context
            src_type = self.ctx.variables.get(operand.name)
        
        if src_type is None:
            # internal-ref: NC's default is int64 HANDLES (arena/pool-pointers als
            # i64), geen geheugenpointers. De oude fallback verzon een
            # PointerType(i64*)-bron voor pointer-doelen, waardoor gen_bitcast
            # "bitcast i64* <i64-reg> to %S**" emittteerde — type-error en
            # semantisch fout (bitcast hertypeert bits; inttoptr converteert).
            # Correct: i64-bron; gen_bitcast kiest dan inttoptr.
            src_type = PrimitiveTypeNode(PrimitiveType.I64)
        
        # Create bitcast instruction
        dest = self.ctx.new_temp(prefix="cast")
        bitcast = BitcastInst(
            dest=dest,
            value=operand,
            src_type=src_type,
            dst_type=dst_type
        )
        
        # Emit bitcast to current block
        current_block = self._get_current_block()
        if current_block:
            current_block.instructions.append(bitcast)
        
        # Track the new variable type
        # Use a unique name for the cast result
        self.ctx.variables[f"_cast_{dest.name}"] = dst_type
        
        return dest
    
    def _convert_function_call(self, node: Any) -> CallInst:
        """Convert FunctionCallNode to CallInst
        
        IMPORTANT: Flattens nested expressions in arguments.
        Each argument that produces an instruction is emitted first,
        then its result register is used.
        
        Handles both direct calls (func()) and method calls (obj.method()).
        """
        # Get function name - handle both direct calls and method calls
        callee = node.callee
        
        # Method call: obj.method() - callee is FieldAccessNode
        if hasattr(callee, 'field_name') and hasattr(callee, 'object'):
            # Check if this is an indirect call through a function pointer field
            # vs a method call on a known type
            callee_obj = callee.object
            method_name = callee.field_name
            
            # internal-ref (F1, NC_ENUM_PACK): enum-variant-constructor
            # EnumName::Variant(args) — bij vlag AAN en Variant heeft payload:
            # alloceer tagged box [tag, payload...] met eigen maat (1+argc)*8.
            # Zonder payload is het al een Literal via enum_registry (zie
            # _convert_field_access) en komt hier niet terecht.
            _ep = self._enum_pack_registry()
            if _ep and hasattr(callee_obj, 'name') and callee_obj.name in _ep:
                _variants = _ep[callee_obj.name]
                if method_name in _variants:
                    return self._convert_enum_pack_construct(
                        callee_obj.name, method_name, _variants[method_name], node.arguments)
            
            # Try to determine if the field is a function pointer
            obj_type = self._get_expression_type(callee_obj)
            is_func_ptr_field = False
            
            # Unwrap pointer types to get to the struct
            resolved_type = obj_type
            from .ast import PointerType as PtrType
            while isinstance(resolved_type, PtrType):
                resolved_type = resolved_type.pointee_type
            
            if resolved_type and hasattr(resolved_type, 'fields'):
                # It's a struct - check if method_name is a field (function pointer)
                # rather than a known method. Fields are tuples: (name, type, offset)
                for field_info in resolved_type.fields:
                    field_name = field_info[0] if len(field_info) >= 1 else None
                    if field_name == method_name:
                        # It's a struct field, not a method -> indirect call
                        is_func_ptr_field = True
                        break
            
            if is_func_ptr_field:
                # INDIRECT CALL: obj.finalizer(args) where finalizer is a struct field
                # Load the function pointer from the struct field
                field_result = self._convert_field_access(callee)  # Returns MemoryRef
                current_block = self._get_current_block()
                
                # Load the function pointer value
                if isinstance(field_result, MemoryRef):
                    fn_ptr_dest = self.ctx.new_temp(prefix="fnptr")
                    load_inst = LoadInst(dest=fn_ptr_dest, address=field_result)
                    if current_block:
                        current_block.instructions.append(load_inst)
                    fn_ptr_reg = fn_ptr_dest
                elif isinstance(field_result, Register):
                    fn_ptr_reg = field_result
                else:
                    fn_ptr_reg = field_result
                
                # Convert arguments (NO implicit self/obj arg for indirect calls)
                args = []
                for arg in node.arguments:
                    converted = self._convert_expression(arg)
                    if isinstance(converted, (ArithmeticInst, ICmpInst, CallInst)):
                        current_block = self._get_current_block()
                        if current_block:
                            current_block.instructions.append(converted)
                        args.append(converted.dest)
                    elif isinstance(converted, GEPInst):
                        # internal-ref r14b: &arr[i]-arg — emit de GEP, geef het
                        # dest-register (het adres) als arg (spiegel directe
                        # call-loop).
                        current_block = self._get_current_block()
                        if current_block:
                            current_block.instructions.append(converted)
                        args.append(converted.dest)
                    elif isinstance(converted, MemoryRef):
                        # Check if this is an address-of (&) argument
                        # Address-of args should pass the ADDRESS, not the loaded value
                        if getattr(converted, 'is_addr_of', False):
                            # Pass the address directly as an argument (GEP result)
                            args.append(converted)
                        else:
                            # Regular MemoryRef - load the value first
                            current_block = self._get_current_block()
                            if current_block:
                                load_dest = self.ctx.new_temp(prefix="arg")
                                load_inst = LoadInst(dest=load_dest, address=converted)
                                current_block.instructions.append(load_inst)
                                args.append(load_dest)
                    elif isinstance(converted, Register):
                        current_block = self._get_current_block()
                        if current_block and hasattr(self.ctx, 'variables'):
                            var_type = self.ctx.variables.get(converted.name)
                            if var_type is not None:
                                load_dest = self.ctx.new_temp(prefix="arg")
                                load_inst = LoadInst(dest=load_dest, address=MemoryRef(address=converted))
                                current_block.instructions.append(load_inst)
                                args.append(load_dest)
                            else:
                                args.append(converted)
                        else:
                            args.append(converted)
                    else:
                        args.append(converted)
                
                # Create indirect call instruction
                dest = self.ctx.new_temp()
                return CallInst(
                    dest=dest,
                    function=fn_ptr_reg,  # Register, not GlobalSymbol
                    arguments=args,
                    is_indirect=True
                )
            
            # REGULAR METHOD CALL (not a function pointer field)
            
            # Check if this is a STATIC method call (Type::method) vs instance method (obj.method)
            # Static calls: object is a type name (known struct), NO self argument
            is_static_call = False
            if hasattr(callee_obj, 'name') and hasattr(self.ctx, 'struct_types'):
                if callee_obj.name in self.ctx.struct_types:
                    is_static_call = True
            
            if is_static_call:
                # Static call: Type::method(args) -> no self argument
                type_name = callee_obj.name
                func_name = f"{type_name}_{method_name}"
                args = []
            else:
                # Instance method call: obj.method(args) -> self is first argument
                obj_result = self._convert_expression(callee_obj)
                
                # Track MemoryRef for push writeback (store result back to struct field)
                # BUG-012 FIX: Always initialize to None
                push_writeback_ref = None
                
                # Method call handler continues below
                
                # Handle the object result - may be MemoryRef (from GEP) or Register
                current_block = self._get_current_block()
                if isinstance(obj_result, MemoryRef):
                     # Need to load the value from the MemoryRef (pointer to field)
                    load_dest = self.ctx.new_temp(prefix="obj")
                    load_inst = LoadInst(dest=load_dest, address=obj_result)
                    if current_block:
                        current_block.instructions.append(load_inst)
                    obj_arg = load_dest
                    # Save the MemoryRef for push writeback
                    if method_name == 'push':
                        push_writeback_ref = obj_result
                elif isinstance(obj_result, Register):
                    # Already a register - use directly
                    obj_arg = obj_result
                    # BUG-012 FIX: Add writeback for push on Register too
                    if method_name == 'push':
                        push_writeback_ref = MemoryRef(address=obj_result)
                else:
                    # Unknown type - use as-is
                    obj_arg = obj_result
                
                # For Option methods (is_some, unwrap), use built-in
                type_name = None  # Initialize for all paths
                if method_name in ('is_some', 'unwrap', 'is_none', 'expect', 'ok', 'err'):
                    func_name = f"__builtin_option_{method_name}"
                elif method_name in ('push', 'pop', 'len', 'length'):
                    # Array builtin methods -> C runtime
                    _ARRAY_METHOD_MAP = {
                        'push': 'array_push',
                        'pop': 'array_pop_int',
                        'len': 'array_length',
                        'length': 'array_length',
                    }
                    func_name = _ARRAY_METHOD_MAP[method_name]
                elif method_name in ('split', 'lstrip', 'rstrip', 'strip', 'starts_with', 'ends_with',
                                     'is_alpha', 'is_digit', 'is_alnum', 'is_hex', 'is_upper', 'is_lower',
                                     'upper', 'lower', 'trim', 'replace', 'contains', 'find'):
                    # String builtin methods -> C runtime
                    _STRING_METHOD_MAP = {
                        'split': '__builtin_split',
                        'lstrip': 'lstrip',
                        'rstrip': 'string_trim',
                        'strip': 'string_trim',
                        'starts_with': 'vm_str_starts_with',
                        'ends_with': 'vm_str_ends_with',
                        'is_alpha': 'is_alpha',
                        'is_digit': 'is_digit',
                        'is_alnum': 'is_alnum',
                        'is_hex': 'is_hex',
                        'is_upper': 'is_upper',
                        'is_lower': 'is_lower',
                        'upper': 'string_upper',
                        'lower': 'string_lower',
                        'trim': 'string_trim',
                        'replace': 'string_replace',
                        'contains': 'string_contains',
                        'find': '__builtin_string_find',
                    }
                    func_name = _STRING_METHOD_MAP.get(method_name, method_name)
                else:
                    # Generic method call - resolve to TypeName_method_name
                    # obj_type was computed above via _get_expression_type
                    type_name = None
                    if obj_type:
                        from .ast import PointerType as PtrType
                        rt = obj_type
                        while isinstance(rt, PtrType):
                            rt = rt.pointee_type
                        if hasattr(rt, 'name'):
                            type_name = rt.name
                        elif isinstance(rt, str):
                            type_name = rt
                
                # Check if TypeName_method_name exists in compiled functions
                if type_name:
                    prefixed = f"{type_name}_{method_name}"
                    func_name = prefixed
                    
                    # Check if the regular impl function actually exists in compiled functions.
                    # If it doesn't, look for trait-qualified impls instead.
                    regular_func_exists = any(f.name == prefixed for f in self.functions)
                    
                    if not regular_func_exists and hasattr(self, 'trait_registry'):
                        for tname, tdata in self.trait_registry.items():
                            if type_name in tdata.get('impls', {}):
                                for msig in tdata.get('methods', []):
                                    if msig['name'] == method_name:
                                        func_name = f"{type_name}__{tname}__{method_name}"
                                        break
                else:
                    # No type info - try reverse lookup via impl_methods registry
                    # Find which type implements this method name
                    if hasattr(self.ctx, 'impl_methods') and method_name in self.ctx.impl_methods:
                        candidates = self.ctx.impl_methods[method_name]
                        if len(candidates) == 1:
                            # Only one type has this method - unambiguous
                            func_name = f"{candidates[0]}_{method_name}"
                        else:
                            # Multiple types - use heuristic: match variable name to type name
                            # e.g., variable 'token' matches type 'Token' (case-insensitive prefix)
                            obj_name = getattr(callee_obj, 'name', '').lower()
                            resolved = None
                            for candidate in candidates:
                                if candidate.lower() == obj_name or candidate.lower().startswith(obj_name):
                                    resolved = candidate
                                    break
                            if not resolved and candidates:
                                resolved = candidates[0]  # Fallback to first
                            func_name = f"{resolved}_{method_name}" if resolved else method_name
                    else:
                        # BUG-006 FIX: Fallback when impl_methods registry not available
                        # Try to resolve method name without type prefix
                        func_name = f"{method_name}"  # No type info available
                
                # First argument is the object itself (for instance method calls)
                # But check if the callee actually expects a self parameter
                expected_params = self.func_param_counts.get(func_name, -1)
                explicit_arg_count = len(node.arguments) if hasattr(node, 'arguments') else 0
                if expected_params >= 0 and expected_params == explicit_arg_count:
                    # Callee defined without self param - don't prepend obj_arg
                    args = []
                else:
                    args = [obj_arg]
        elif hasattr(callee, 'name'):
            # Direct function call
            func_name = callee.name
            # internal-ref (F4, NC_RELPTR): rel-geometrie-intrinsics. Alleen bij
            # NC_RELPTR=1; bij UIT volgen deze calls het klassieke pad
            # (onbekende functie / normale lowering).
            if self._relptr_enabled() and func_name == 'nc_rel_base':
                arg0 = self._convert_expression(node.arguments[0]) \
                    if getattr(node, 'arguments', None) else Literal(value=0)
                if isinstance(arg0, (ArithmeticInst, ICmpInst, CallInst)):
                    cb = self._get_current_block()
                    if cb:
                        cb.instructions.append(arg0)
                    arg0 = arg0.dest
                if arg0 is None:
                    arg0 = Literal(value=0)
                dest = self.ctx.new_temp(prefix="relbase")
                return CallInst(dest=dest, function=GlobalSymbol(name="nc_rel_base"),
                                arguments=[arg0])

            # internal-ref: pub(crate)-handhaving op de use-route. Een crate-fn
            # is aanroepbaar vanuit ELK bestand van de crate (alle modules +
            # de use/include-tree zelf), maar NIET uit main (gebruikerscode,
            # niet-crate) tenzij de module her-exporteert via `pub use`.
            # Zonder include-map (single-file compile) is de check een
            # no-op — legacy/zero-break conform internal-ref-semantiek.
            if func_name in getattr(self, '_crate_fns', {}) and getattr(self, '_line_file_map', None):
                call_node = getattr(node, 'callee', None)
                call_line = getattr(getattr(call_node, 'location', None), 'line', 0) or \
                    getattr(getattr(node, 'location', None), 'line', 0) or 0
                if call_line:
                    call_file, _ = self._file_at_line(call_line)
                    def_file = self._crate_fn_def_file.get(func_name)
                    if call_file and def_file:
                        import os as _os1163
                        cb = _os1163.path.basename(str(call_file))
                        db = _os1163.path.basename(str(def_file))
                        if cb != db:
                            # Andere bestanden zijn beide crate; alleen main
                            # (het bestand dat NIET ge-include wordt, root)
                            # valt buiten de crate-grens.
                            if cb == _os1163.path.basename(str(getattr(self, '_main_file', ''))):
                                if func_name not in getattr(self, '_pub_use_reexports', {}):
                                    raise SyntaxError(
                                        f"internal-ref: function '{func_name}' is pub(crate) "
                                        f"to '{db}' and not re-exported (call in "
                                        f"'{cb}'). Gebruik `pub use` in de module "
                                        f"of maak de fn volledig pub."
                                    )

            # === FIRST-CLASS FUNCTION SUPPORT ===
            # If callee name is a local variable (not a known function), treat as indirect call.
            # This enables: let f = my_func; f(42)
            resolved_callee = self.ctx.original_to_unique.get(func_name, func_name)
            is_known_function = any(f.name == func_name for f in self.functions)
            is_known_extern = any(e.get('name') == func_name for e in getattr(self.ctx, 'extern_functions', []))
            is_local_var = resolved_callee in self.ctx.variables or func_name in self.ctx.variables
            is_known_builtin = func_name in ('alloc', 'len', 'print', 'print_str', 'print_int',
                                             'print_nl', 'to_string', 'string_concat', 'string_upper',
                                             'string_lower', 'string_trim', 'string_repeat',
                                             'string_join', 'string_contains', 'string_replace',
                                             'string_start_with', 'string_ends_with',
                                             '__abs', '__min', '__max', '__pow',
                                             '__array_sum', '__array_any', '__array_all', '__array_sort',
                                             'set', 'get', '__nc_fcmp_i', '__nc_wrap_strcmp')

            if is_local_var and not is_known_function and not is_known_extern and not is_known_builtin:
                # INDIRECT CALL via function pointer stored in a variable
                current_block = self._get_current_block()
                # Load the function pointer from the variable
                fn_ptr_dest = self.ctx.new_temp(prefix="fnptr")
                load_inst = LoadInst(dest=fn_ptr_dest, address=MemoryRef(address=Register(name=resolved_callee)))
                if current_block:
                    current_block.instructions.append(load_inst)

                # Convert arguments
                args = []
                for arg in node.arguments:
                    converted = self._convert_expression(arg)
                    if isinstance(converted, (ArithmeticInst, ICmpInst, CallInst)):
                        current_block = self._get_current_block()
                        if current_block:
                            current_block.instructions.append(converted)
                        args.append(converted.dest)
                    elif isinstance(converted, GEPInst):
                        # internal-ref r14b: &arr[i]-arg — emit de GEP, geef het
                        # dest-register (het adres) als arg (spiegel directe
                        # call-loop).
                        current_block = self._get_current_block()
                        if current_block:
                            current_block.instructions.append(converted)
                        args.append(converted.dest)
                    elif isinstance(converted, MemoryRef):
                        current_block = self._get_current_block()
                        if current_block:
                            load_dest = self.ctx.new_temp(prefix="arg")
                            load_inst = LoadInst(dest=load_dest, address=converted)
                            current_block.instructions.append(load_inst)
                            args.append(load_dest)
                    elif isinstance(converted, Register):
                        current_block = self._get_current_block()
                        if current_block and hasattr(self.ctx, 'variables'):
                            var_type = self.ctx.variables.get(converted.name)
                            if var_type is not None:
                                load_dest = self.ctx.new_temp(prefix="arg")
                                load_inst = LoadInst(dest=load_dest, address=MemoryRef(address=converted))
                                current_block.instructions.append(load_inst)
                                args.append(load_dest)
                            else:
                                args.append(converted)
                        else:
                            args.append(converted)
                    else:
                        args.append(converted)

                dest = self.ctx.new_temp()
                return CallInst(
                    dest=dest,
                    function=fn_ptr_dest,  # Register holding the function pointer
                    arguments=args,
                    is_indirect=True
                )

            # === internal-ref: arity-check op calls naar BEKENDE functies ===
            # Een pub-fn-call met verkeerd aantal argumenten werd hiervoor
            # STIL doorgelaten: nc_to_c _gen_call pad'de onder-arity aan met
            # '0'-literals naar de signatuur (ndb_api_connect() werd
            # ndb_api_connect(0, 0) -> NULL-path -> deterministische SEGV bij
            # de gebruiker). Python geeft hiervoor een TypeError; NC geeft nu
            # een compile-fout op de call-regel.
            # Scope (bewust nauw, zero-break):
            #   - alleen callee's met een BEKENDE signatuur (prescan:
            #     _fn_arity_info; runtime-fns en externen zonder signatuur
            #     vallen door naar het bestaande padding-mechanisme);
            #   - over-arity = altijd fout; under-arity alleen onder het
            #     aantal required-params (default-waarden zijn nog niet in
            #     de taal, vandaar de aparte telling);
            #   - self-achtige receivers zijn hier al afgehandeld: bij
            #     method-calls met correcte arity zette de dispatch hierboven
            #     al args=[], en local fn-calls (niet-method) hebben geen
            #     impliciete self.
            self._check_call_arity(func_name, node)

            args = []
        else:
            # Unknown callee type - convert as indirect call expression
            # BUG FIX (internal-ref): str(callee) on AST nodes creates giant debug symbol names
            # that become undefined C symbols. Instead, try to convert callee as expression.
            callee_result = self._convert_expression(callee)
            current_block = self._get_current_block()
            if isinstance(callee_result, (ArithmeticInst, ICmpInst, CallInst)):
                if current_block:
                    current_block.instructions.append(callee_result)
                func_name = "__nc_unknown_callable"
            elif isinstance(callee_result, Register):
                func_name = "__nc_unknown_callable"
            elif isinstance(callee_result, MemoryRef):
                func_name = "__nc_unknown_callable"
            else:
                # Last resort: use callee name if extractable, else safe placeholder
                raw_name = getattr(callee, "name", None) or getattr(callee, "field_name", None)
                func_name = raw_name if raw_name and isinstance(raw_name, str) and len(raw_name) < 256 else "__nc_unknown_callable"
            args = []
        
        # internal-ref: sizeof(T) neemt een TYPE, geen value. De parser levert T
        # als kale IdentifierNode; nc_to_c's SIZEOF INTERCEPT resolvet de
        # Register-naam tegen struct-sizes/primitives (nc_to_c ~6463). Een
        # strict-undeclared-check op deze naam is een false positive (bewezen:
        # 20x sizeof(int64), sizeof(SqlColumn) in de stdlib-mass-compile).
        # Type-strictheid van sizeof-namen is een aparte toekomst-verbetering;
        # hier alleen de value-lees-check omzeilen voor dit ene patroon.
        _sizeof_type_args = []
        if func_name == 'sizeof' and node.arguments:
            _a0 = node.arguments[0]
            if type(_a0).__name__ == 'IdentifierNode':
                _sizeof_type_args.append(Register(name=str(getattr(_a0, 'name', '') or '')))
        
        # internal-ref fix A: alloc(T, n) — de eerste arg is een TYPE-naam
        # (i8..f64/bool/struct), geen value. De generieke arg-lus hieronder
        # converteert elke IdentifierNode als value en internal-ref's
        # strict-undeclared-check (23okt) weigert dan 'i32'/'f32' als
        # undeclared identifier — vóórdat het internal-ref typed-alloc intercept
        # (regel ~6187, dat node.arguments[0] zelf als type uitleest) kans
        # ziet. Gevolg: typed-alloc was 23okt-28okt volledig onbruikbaar
        # (noo138-suite 0/7). Zelfde bypass-vorm als sizeof hierboven: geef
        # de kale naam als Register door; het intercept leest zelf de AST.
        _typed_alloc_first_arg = False
        if func_name == 'alloc' and len(node.arguments) == 2:
            _a0 = node.arguments[0]
            _a0cls = type(_a0).__name__
            if _a0cls == 'IdentifierNode':
                _KNOWN_DT = {'i8', 'i16', 'i32', 'i64', 'int',
                             'f16', 'f32', 'f64', 'float', 'double', 'bool'}
                _nm = str(getattr(_a0, 'name', '') or '')
                if _nm in _KNOWN_DT or self.struct_registry.has(_nm):
                    _typed_alloc_first_arg = True
            elif _a0cls == 'UnaryExpressionNode' \
                    and str(getattr(_a0, 'operator', '')) == '*':
                _typed_alloc_first_arg = True
        if _typed_alloc_first_arg:
            _ta = node.arguments[0]
            _ta_name = str(getattr(_ta, 'name', '') or '')
            if not _ta_name and getattr(_ta, 'operand', None) is not None:
                _ta_name = '*' + str(getattr(_ta.operand, 'name', '') or '')
            args.append(Register(name=_ta_name))
        
        # Convert additional arguments - flatten any nested expressions
        for _arg_idx, arg in enumerate(node.arguments):
            if _typed_alloc_first_arg and _arg_idx == 0:
                continue
            if _arg_idx < len(_sizeof_type_args):
                args.append(_sizeof_type_args[_arg_idx])
                continue
            converted = self._convert_expression(arg)
            
            # If the argument is an instruction, emit it first
            if isinstance(converted, (ArithmeticInst, ICmpInst, CallInst)):
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(converted)
                args.append(converted.dest)  # Use the result register
            elif isinstance(converted, GEPInst):
                # internal-ref r14b: &arr[i]-arg (returned door de &-lowering):
                # emit de GEP en gebruik het dest-register (het adres) als
                # arg. Voorheen viel dit in de else-tak: de GEP werd NOOIT
                # ge-emit en het kale GEPInst-object kwam in de args-lijst.
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(converted)
                args.append(converted.dest)  # Use the result register
            elif isinstance(converted, MemoryRef):
                # Check if this is an address-of (&) argument
                # Address-of args should pass the ADDRESS, not the loaded value
                if getattr(converted, 'is_addr_of', False):
                    # Pass the address directly as an argument (GEP result)
                    args.append(converted)
                else:
                    # Regular MemoryRef - load the value first
                    current_block = self._get_current_block()
                    if current_block:
                        load_dest = self.ctx.new_temp(prefix="arg")
                        load_inst = LoadInst(dest=load_dest, address=converted)
                        current_block.instructions.append(load_inst)
                        args.append(load_dest)
            elif isinstance(converted, Register):
                # Check if this register is an allocated variable (needs load)
                current_block = self._get_current_block()
                if current_block and hasattr(self.ctx, 'variables'):
                    var_type = self.ctx.variables.get(converted.name)
                    if var_type is not None:
                        # This is a tracked variable - needs load from memory
                        load_dest = self.ctx.new_temp(prefix="arg")
                        load_inst = LoadInst(dest=load_dest, address=MemoryRef(address=converted))
                        current_block.instructions.append(load_inst)
                        args.append(load_dest)
                    else:
                        # Not a tracked variable - use directly (it's already a temp)
                        args.append(converted)
                else:
                    args.append(converted)
            else:
                args.append(converted)
        
        # Intercept print() to dispatch to print_str or print_int
        if func_name == 'print' and node.arguments:
            first_arg = node.arguments[0]
            # internal-ref FIX A: untyped float-expressies (fn-call met f64-return,
            # float-literal-aritmetiek, nc_math_* etc.) vielen door de per-
            # node-type else-keten naar print_int — de bits van een double
            # printen als %lld (4655767036515615925 i.p.v. 1830.86).
            # _is_float_operand() is het bewezen type-inferentie-mechanisme
            # (internal-ref/157): literals, float-vars, f64-returns uit
            # func_return_types, recursieve binaire exprs, [float]-indexering.
            # String-exprs gaan vóór: "a"+x blijft string-concat/print_str.
            # internal-ref FIX A: string-vars eerst (identifier zonder literal):
            # let naam = "Hav"; print(naam) moet print_str blijven (de waarde
            # is een char*-pointer, print_int toont het adres als getal).
            _fa_id_name = getattr(first_arg, 'name', '')
            if (type(first_arg).__name__ == 'IdentifierNode'
                    and _fa_id_name in getattr(self.ctx, 'string_vars', set())):
                func_name = 'print_str'
            elif (type(first_arg).__name__ == 'IdentifierNode'
                    and _fa_id_name in getattr(self.ctx, 'float_vars', set())):
                func_name = 'print_float'
            elif (type(first_arg).__name__ == 'FieldAccessNode'
                    and self._field_access_is_string(first_arg)):
                # NOO-3455: print(obj.veld) met een `str`-veld viel door naar
                # print_int -> het char*-adres als getal (4351783428 i.p.v. 'proc').
                func_name = 'print_str'
            elif (type(first_arg).__name__ == 'BinaryExpressionNode'
                  and getattr(first_arg, 'operator', '') == '+'
                  and (self._is_string_concat_side(getattr(first_arg, 'left', None))
                       or self._is_string_concat_side(getattr(first_arg, 'right', None)))):
                # NOO-3455: print(a + b) met a/b str-VARIABELEN (of een call met
                # str-return) viel door naar print_int -> char*-adres als getal
                # (105553159569816 i.p.v. '/tmp/abc'); alleen een letteraal aan
                # de linkerkant gaf print_str. Zelfde bewijs-regel als de
                # identifier-tak hierboven: declared annotatie > string_vars.
                func_name = 'print_str'
            elif (type(first_arg).__name__ == 'BinaryExpressionNode'
                  and getattr(first_arg, 'operator', '') in _PRINT_BOOL_BINOPS):
                # NOO-3455: print(s == "x") / print(cmp(a, b) > 0). Een
                # vergelijking of logische operator levert int/bool, ook als er
                # een string-literal in de expressie staat. De literal-tak
                # hieronder stuurde dit naar print_str -> de 0/1 als char*
                # gedefereerd = SEGV (minimalrepro probe/boolp.nc).
                func_name = 'print_int'
            elif (type(first_arg).__name__ in ('TERNARY_EXPRESSION',
                                               'TernaryExpressionNode')):
                # NOO-3455: print(cond ? a : b) — het resultaattype van een
                # ternary wordt bepaald door de TWEE branches (a/b), NOOIT door
                # de conditie. Een string-literal in de conditie (of in de args
                # van een branch-call) zegt niets over het resultaattype.
                # Bewijs pp_my.nc: print(myeq("abc","abc") ? 1 : 0) — de
                # string-literal-branch stuurde dit naar print_str -> 0/1 als
                # char* gedereferend = SEGV. Branches via de bewezen
                # _is_string_concat_side (literal/annot/var/call/veld/+-nest).
                if (self._is_string_concat_side(getattr(first_arg, 'true_expr', None))
                        or self._is_string_concat_side(getattr(first_arg, 'false_expr', None))):
                    func_name = 'print_str'
                else:
                    func_name = 'print_int'
            elif self._expr_contains_string_literal(first_arg):
                # internal-ref FIX (segv): een call-expr met string-literal ARGS
                # (vb. __nc_datediff("d", a, b)) zegt NIETS over het retour-
                # type — de arg-literal mag de dispatch niet naar print_str
                # trekken (print_str(int64) = segv, bewezen t_b/t_e/t_f).
                # Alleen non-call exprs (ternaries/casts/binaries rond
                # literals — de oorspronkelijke internal-ref IIf-cases) mogen
                # via literal-classificatie naar print_str.
                _n181 = type(first_arg).__name__
                _is_call181 = (_n181 in ('FUNCTION_CALL', 'FunctionCallNode',
                                         'CallExpressionNode'))
                if _is_call181:
                    func_name = 'print_int'
                else:
                    func_name = 'print_str'
            elif self._is_float_operand(first_arg):
                func_name = 'print_float'
            else:
                func_name = 'print_int'
            # internal-ref FIX A (nadrukkelijke volgorde-regels): bovenstaande
            # dekt de brede gevallen; onderstaande per-node-type checks
            # blijven als verfijning voor calls met BEKENDE semantiek
            # (str-returning builtins, NC-functies met -> str annotatie).
            if func_name == 'print_int':
                arg_node_type = getattr(first_arg, 'node_type', None) or type(first_arg).__name__
                # Function call with known string-returning callee → print_str
                if arg_node_type in ('FUNCTION_CALL', 'FunctionCallNode', 'CallExpressionNode'):
                    callee = getattr(first_arg, 'callee', None)
                    callee_name = getattr(callee, 'name', '') if callee else ''
                    if not callee_name:
                        callee_name = getattr(callee, 'field_name', '') if callee else ''
                    string_returning = (
                        callee_name in ('to_string', 'substring', 'string_concat',
                                        'str', 'string_upper', 'string_lower',
                                        'string_trim', 'string_replace', 'str_dup',
                                        'read_file', 'read_line', 'input',
                                        'int_to_str', 'int64_to_string',
                                        'float_to_str', 'bool_to_str',
                                        '__nc_str_upper', '__nc_str_lower',
                                        '__nc_str_trim', '__nc_str_ltrim',
                                        '__nc_str_rtrim', '__nc_str_reverse',
                                        '__nc_str_repeat', '__nc_str_join',
                                        '__nc_char_to_string', '__nc_to_hex',
                                        '__nc_to_oct', '__nc_environ',
                                        '__nc_err_description',
                                        '__nc_err_source',
                                        '__nc_format_date',
                                        '__nc_format', '__nc_format_f64',
                                        '__nc_string_substring',
                                        '__nc_string_concat', 'nc_str')
                        or callee_name.endswith('_to_string')
                        or callee_name.endswith('_to_str')
                        or callee_name.endswith('__str__')
                        or callee_name.endswith('__repr__')
                        or callee_name.endswith('to_string')
                        or (callee_name in getattr(self, 'functions_is_str_return', set()))
                    )
                    if string_returning:
                        func_name = 'print_str'
                # Ternary/cast-expr met string-literal in de sub-expressie.
                # NOO-3455: bool-binops (==/!=/<>/&&/||) blijven print_int:
                # de string-literal in de operand zegt niets over het
                # int/bool-resultaat (proof boolp.nc: print(s == "ab") gaf
                # print_str -> 0/1 als char* gedereferend, SEGV).
                elif (not (type(first_arg).__name__ in ('TERNARY_EXPRESSION',
                                                        'TernaryExpressionNode'))
                      and not (type(first_arg).__name__ == 'BinaryExpressionNode'
                               and getattr(first_arg, 'operator', '') in _PRINT_BOOL_BINOPS)
                      and self._expr_contains_string_literal(first_arg)):
                    func_name = 'print_str'
        elif func_name == 'print' and not node.arguments:
            func_name = 'print_nl'

        # Create call instruction
        dest = self.ctx.new_temp()

        # === internal-ref: typed-alloc suikerlaag ===
        # alloc(<type>, n): raw typed buffer van n <type>-elementen.
        #   - type arg: IdentifierNode ('i8'..'f64','bool','int','float',struct)
        #     of UnaryExpressionNode('*') voor pointer-elementen (*i64).
        #   - size-arg: n = AANTAL ELEMENTEN (niet bytes; internal-ref-semantiek).
        # Lowering: noodle_alloc(n * sizeof(T)) + CallInst.result_type =
        # PointerType(T) → GEP/load/store gebruiken het echte element-type
        # (nc_to_c OPT-002-pad), var_type in _convert_let = PointerType(T).
        # RAW buffer (geen [len,cap]-header): zelfde als untyped alloc(n).
        _ta_result_type = None
        if func_name == 'alloc' and len(node.arguments) == 2:
            _targ = node.arguments[0]
            _tspec = None
            _tcls = type(_targ).__name__
            if _tcls == 'IdentifierNode':
                _tspec = str(getattr(_targ, 'name', '') or '')
            elif _tcls == 'UnaryExpressionNode' and str(getattr(_targ, 'operator', '')) == '*':
                _inner = getattr(_targ, 'operand', None)
                _tspec = '*' + str(getattr(_inner, 'name', '') or '')
            # Alleen gepubliceerde dtype-namen (geen willekeurige identifiers
            # laten we vallen op deze lijst — anders zou alloc(foo, 2) met
            # foo een variabele stil van betekenis verwisselen).
            if _tspec is not None:
                _KNOWN = {'i8', 'i16', 'i32', 'i64', 'int',
                          'f16', 'f32', 'f64', 'float', 'double', 'bool'}
                _base = _tspec.lstrip('*')
                if _base in _KNOWN or self.struct_registry.has(_base):
                    _ty = self._convert_type(_tspec)
                    if _ty is not None:
                        # GEP/load/store verwachten PointerType(T) als result
                        _ta_result_type = PointerType(pointee_type=_ty) if not isinstance(_ty, PointerType) else _ty
                        # size-arg = tweede argument
                        _size_arg = self._convert_expression(node.arguments[1])
                        _cb = self._get_current_block()
                        if isinstance(_size_arg, (ArithmeticInst, ICmpInst, CallInst)):
                            if _cb:
                                _cb.instructions.append(_size_arg)
                            _size_arg = _size_arg.dest
                        if isinstance(_size_arg, MemoryRef):
                            _ld = self.ctx.new_temp(prefix="taload")
                            if _cb:
                                _cb.instructions.append(LoadInst(address=_size_arg, dest=_ld))
                            _size_arg = _ld
                        _elem_bytes = 8
                        _pty = _ta_result_type  # altijd PointerType hier
                        if isinstance(_pty, PointerType):
                            _pt = _pty.pointee_type
                            _SZ = {'i8': 1, 'i16': 2, 'i32': 4, 'i64': 8,
                                   'int': 8, 'f16': 2, 'f32': 4, 'f64': 8,
                                   'float': 8, 'double': 8, 'bool': 1}
                            _pn = getattr(_pt, 'name', None) or ''
                            if hasattr(_pt, 'primitive'):
                                _pn = {PrimitiveType.I8: 'i8', PrimitiveType.I16: 'i16',
                                       PrimitiveType.I32: 'i32', PrimitiveType.I64: 'i64',
                                       PrimitiveType.F16: 'f16', PrimitiveType.F32: 'f32',
                                       PrimitiveType.F64: 'f64',
                                       PrimitiveType.BOOL: 'bool'}.get(_pt.primitive, 'i64')
                            elif hasattr(_pt, 'fields'):
                                try:
                                    _elem_bytes = _pt.flattened_field_count() * 8
                                except Exception:
                                    _elem_bytes = 8
                            if _pn in _SZ and _elem_bytes == 8:
                                _elem_bytes = _SZ[_pn]
                        _bytes_reg = self.ctx.new_temp(prefix="allocbytes")
                        _cb = self._get_current_block()
                        if _cb:
                            if _elem_bytes == 8:
                                # bytes = (n + 0) * 8 → gewoon n*8, geen add nodig
                                _mul = ArithmeticInst(dest=_bytes_reg, opcode='mul',
                                                      operand1=_size_arg if isinstance(_size_arg, (Register, Literal)) else Literal(value=int(str(_size_arg))),
                                                      operand2=Literal(value=8))
                                _cb.instructions.append(_mul)
                            else:
                                _mul = ArithmeticInst(dest=_bytes_reg, opcode='mul',
                                                      operand1=_size_arg if isinstance(_size_arg, (Register, Literal)) else Literal(value=int(str(_size_arg))),
                                                      operand2=Literal(value=_elem_bytes))
                                _cb.instructions.append(_mul)
                        call_inst = CallInst(
                            dest=dest,
                            function=GlobalSymbol(name="noodle_alloc"),
                            arguments=[_bytes_reg],
                            result_type=_ta_result_type
                        )
                        # internal-ref warning-register: laat typecheck-pad weten
                        # dat deze call-site een typed buffer maakt.
                        try:
                            self._typed_alloc_sites[dest.name] = _tspec
                        except AttributeError:
                            self._typed_alloc_sites = {dest.name: _tspec}
                        call_inst = CallInst(
                            dest=dest,
                            function=GlobalSymbol(name="noodle_alloc"),
                            arguments=[_bytes_reg],
                            result_type=_ta_result_type
                        )
                        # NIET emit — caller (_convert_let/call-sites) apends,
                        # zelfde contract als de normale return onderaan.
                        return call_inst
        # Typed-alloc is afgehandeld bovenaan (vroege return); dit pad is
        # alleen voor alloc(n)/alloc_bytes(n)/gewone calls.

        # === internal-ref: alloc(n) = n int64 ELEMENTEN ===
        # alloc(n) → noodle_alloc((n+2)*8): n elementen + 2 legacy GEP-header
        # slots (C-backend GEP emits idx+2 sinds oudsher; array literals doen
        # dit al: (2+n)*8). alloc_bytes(n) → noodle_alloc(n) raw bytes.
        # Expliciete noodle_alloc(b)-calls blijven BYTES (compat).
        if func_name == 'alloc' and len(args) == 1:
            hdr_reg = self.ctx.new_temp(prefix="allochdr")
            bytes_reg = self.ctx.new_temp(prefix="allocbytes")
            current_block = self._get_current_block()
            if current_block:
                # bytes = (n + 2) * 8
                current_block.instructions.append(ArithmeticInst(
                    dest=hdr_reg, opcode='add',
                    operand1=args[0], operand2=Literal(value=2)))
                current_block.instructions.append(ArithmeticInst(
                    dest=bytes_reg, opcode='mul',
                    operand1=hdr_reg, operand2=Literal(value=8)))
            # internal-ref (F6 Gate-1): bij NC_BOUNDS=1 de [len][cap]-header van
            # alloc(n)-arrays vullen via nc_alloc_hdr_init(ptr, n). Root
            # cause 18nov: alloc(n) reserveert n+2 slots (legacy GEP-header)
            # maar calloc laat hdr[0]/hdr[1] op 0 — de NC_BOUNDS-check leest
            # hdr[0] als lengte -> ELKE index "schending" -> fallback
            # element 0 -> stil verkeerde output (graphbfs total=0 i.p.v.
            # 26.163.200; 820.000 vals-positieve schendingen). Array-
            # literals schrijven de header al wel; dit aligneert alloc()
            # met dat contract, alléén achter de vlag (additief).
            import os as _os
            if _os.environ.get("NC_BOUNDS", "0") == "1" and dest is not None:
                cb = self._get_current_block()
                if cb is not None:
                    cb.instructions.append(CallInst(
                        dest=dest,
                        function=GlobalSymbol(name="noodle_alloc"),
                        arguments=[bytes_reg]))
                    cb.instructions.append(CallInst(
                        function=GlobalSymbol(name="nc_alloc_hdr_init"),
                        arguments=[dest, args[0]]))
                return dest
            call_inst = CallInst(
                dest=dest,
                function=GlobalSymbol(name="noodle_alloc"),
                arguments=[bytes_reg]
            )
        elif func_name == 'alloc_bytes' and len(args) == 1:
            call_inst = CallInst(
                dest=dest,
                function=GlobalSymbol(name="noodle_alloc"),
                arguments=args
            )
        else:
            # === internal-ref FIX C (NIR-niveau): nc_str(float_bits) → __nc_format_f64 ===
            # nc_str() formatteert %lld van zijn arg; voor bewezen float-args
            # (f64-var, float-expr, f64-call-return) moet dat __nc_format_f64
            # zijn (1830.86 i.p.v. 4655767036515615925). Redirect al op
            # NIR-niveau zodat C- én LLVM-backend de correcte call krijgen.
            # C-generator-intercept (nc_to_c) blijft als fallback.
            if (func_name == 'nc_str' and len(node.arguments) == 1
                    and self._is_float_operand(node.arguments[0])):
                from noodle_lang.parser_new import NumberLiteralNode as _NLN
                from noodle_lang.errors import SourceLocation as _SL
                func_name = '__nc_format_f64'
                node.arguments.append(_NLN(0, _SL(0, 0, 0)))
            # === internal-ref FIX B: nc_math_* bit-semantiek args ===
            # De nc_math_-runtime implementeert de double-wiskunde op de
            # RAW BITS (memcpy in/out), dus int-literal args (nc_math_pow(10,2)
            # → bits 10 = denormaal 4.94e-323 → pow ≈ 1.0 STIL FOUT) moeten
            # naar IEEE754 double-bits literal worden gepromoot. Conformeert
            # untyped int-literals aan de float-context van de callee —
            # zelfde familie als internal-ref (gemengde expressies) maar dan voor
            # call-args. _is_float_operand dekt vars/exprs; dit pad zet
            # LITERALS om (bare NumberLiteralNode met int-value).
            _NC_MATH_FNS = ('nc_math_pow', 'nc_math_sqrt', 'nc_math_sin',
                            'nc_math_cos', 'nc_math_tan', 'nc_math_log',
                            'nc_math_log10', 'nc_math_exp', 'nc_math_floor',
                            'nc_math_ceil', 'nc_math_round', 'nc_math_abs',
                            'nc_math_asin', 'nc_math_acos', 'nc_math_atan',
                            'nc_math_atan2', 'nc_math_min', 'nc_math_max')
            if func_name in _NC_MATH_FNS and args:
                promoted_args = []
                # tuple-nodig: arg-node en NIR-value parallel
                for _arg_node, _arg_val in zip(node.arguments, args):
                    _promoted = _arg_val
                    if (type(_arg_node).__name__ == 'NumberLiteralNode'
                            and isinstance(getattr(_arg_node, 'value', None), int)
                            and not isinstance(_arg_node.value, bool)
                            and isinstance(_arg_val, Literal)):
                        import struct as _struct
                        _bits = _struct.unpack('q', _struct.pack('d', float(_arg_node.value)))[0]
                        _promoted = Literal(value=_bits)
                    promoted_args.append(_promoted)
                args = promoted_args
            call_inst = CallInst(
                dest=dest,
                function=GlobalSymbol(name=func_name),
                arguments=args
            )
        
        # For push() calls on instance methods, store result back to the original field
        # (push returns the new array, must be written back to the struct)
        # BUG-012 FIX: Use try/except instead of fragile locals().get()
        # push_writeback_ref is set above when method_name == 'push'
        try:
            wb_ref = push_writeback_ref
        except NameError:
            wb_ref = None
        if wb_ref is not None:
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(call_inst)
                store_inst = StoreInst(value=dest, address=push_writeback_ref)
                current_block.instructions.append(store_inst)
                return dest  # Return the register name for further use
            return call_inst
        
        return call_inst
    
    def _convert_field_access(self, node: Any) -> Any:
        """
        Convert FieldAccessNode to NIR using GEP instruction.
        
        Handles both single field access (obj.field) and nested access (a.b.c).
        
        For nested access a.b.c:
        1. Recursively convert a.b -> returns MemoryRef (pointer to field b in a)
        2. GEP on result to access field c
        
        This generates chained GEP instructions:
        - GEP for a.b: %gep1 = gep %a, 0, field_b_index
        - GEP for (a.b).c: %gep2 = gep %gep1, 0, field_c_index
        """
        # Get the object being accessed
        obj = node.object
        field_name = node.field_name
        
        # CHECK FOR ENUM ACCESS: EnumName.VARIANT
        # If obj is a simple identifier and it's in enum_registry, treat as enum access
        if hasattr(obj, 'name') and obj.name in self.enum_registry:
            enum_variants = self.enum_registry[obj.name]
            if field_name in enum_variants:
                # internal-ref (F1, NC_ENUM_PACK): unit-variant van een
                # payload-enum krijgt een tag-only box (8B) i.p.v. een kale
                # Literal — zodat de variant overal als pointer door het
                # zelfde dispatch-pasd kan (get(s,0) = tag). Alleen bij
                # vlag AAN én alléén voor enums mét payload-varianten.
                _ep = self._enum_pack_registry()
                if _ep and obj.name in _ep and field_name in _ep[obj.name]:
                    return self._convert_enum_pack_construct(
                        obj.name, field_name, _ep[obj.name][field_name], [])
                # This is an enum variant - return the literal value
                return Literal(value=enum_variants[field_name])
        
        # Convert the object expression (may be nested FieldAccessNode)
        # This recursively handles nested access like a.b.c
        #
        # BUGFIX: If obj is an ArrayIndexNode (e.g. order_items[i]),
        # we must NOT call _convert_expression() because that will
        # emit a Load instruction — giving us the VALUE at that array
        # slot, not the ADDRESS. For field access (arr[i].field),
        # we need the address to chain a GEP onto.
        #
        # Instead, we manually generate a GEP for the array index,
        # which gives us the element ADDRESS as a MemoryRef.
        from noodle_lang.parser_new import ArrayIndexNode
        if isinstance(obj, ArrayIndexNode):
            # Generate GEP for arr[idx] — address only, no load
            obj_result = self._convert_array_index_addr(obj)
        else:
            obj_result = self._convert_expression(obj)
        
        # Resolve the type of the object
        obj_type = self._resolve_field_access_type(obj)
        
        # Unwrap pointer type to get inner struct type
        # If obj is *Struct (pointer to struct), unwrap to get Struct
        unwrapped_type = obj_type
        if isinstance(obj_type, PointerType):
            unwrapped_type = obj_type.pointee_type
        
        # Check if it's a struct type (either directly or unwrapped from pointer)
        if isinstance(unwrapped_type, StructType):
            obj_type = unwrapped_type
            field_idx = obj_type.flattened_field_index(field_name)
            if field_idx is not None:
                # internal-ref fase-2: priv-veld toegangscheck (module-privacy).
                self._check_field_privacy(obj_type, field_name, node, access_kind="read")
                # Generate GEP instruction
                gep_dest = self.ctx.new_temp(prefix="gep")                
                # Handle base pointer: could be Register or MemoryRef (from chained GEP)
                if isinstance(obj_result, MemoryRef):
                    # BUGFIX: Chained field access like ctx.row.data where
                    # ctx.row is a POINTER field (*SqlRow). The MemoryRef from
                    # the previous GEP points to the FIELD ADDRESS, but we need
                    # the VALUE (the pointer itself) to chain the next GEP.
                    # Without this LOAD, the next GEP uses the field address
                    # directly, producing wrong offsets.
                    # Check if the intermediate field is a pointer type
                    intermediate_type = self._resolve_field_access_type(obj)
                    needs_load = False
                    if isinstance(intermediate_type, PointerType):
                        needs_load = True
                    elif isinstance(intermediate_type, str):
                        if intermediate_type.startswith('*'):
                            needs_load = True
                    elif isinstance(intermediate_type, StructType):
                        # internal-ref: de instantiator slaat geneste struct-velden
                        # ALS POINTER op (store [%gep], [%inner]) maar de
                        # flattened-GEP behandelde het slot als inline basis.
                        # Eerst de pointer LADEN, dan pas de volgende level
                        # GEP-en (zelfde mechanisme als PointerType-velden).
                        # internal-ref: MAAR allleen bij echte geneste chains
                        # (obj is zelf FieldAccess). Bij ArrayIndex-basis
                        # (rows[i].field) bevat het slot een WAARDE (C-helpers
                        # bouwen rijen, geen 926-instantiator) - de extra load
                        # las data als adres -> ASAN heap-buffer-overflow in
                        # ndb_exec_select (executor row-scan).
                        from noodle_lang.parser_new import FieldAccessNode
                        if isinstance(obj, FieldAccessNode):
                            needs_load = True
                    if needs_load:
                        load_dest = self.ctx.new_temp(prefix="chain_ld")
                        load_inst = LoadInst(address=obj_result, dest=load_dest)
                        current_block = self._get_current_block()
                        if current_block:
                            current_block.instructions.append(load_inst)
                        base_ptr = load_dest
                    else:
                        base_ptr = obj_result.address
                else:
                    # Direct access: use object as base
                    base_ptr = obj_result
                
                gep = GEPInst(
                    dest=gep_dest,
                    base_ptr=base_ptr,
                    source_type=obj_type,
                    indices=[Literal(value=0), Literal(value=field_idx)]
                )
                
                # Emit GEP to current block
                current_block = self._get_current_block()
                if current_block:
                    current_block.instructions.append(gep)
                
                # Return MemoryRef (pointer to field)
                # The caller will load from it if needed
                # For nested access, this MemoryRef can be used as base for next GEP
                return MemoryRef(address=gep_dest)
        
        # Fallback for untyped field access.
        # internal-ref: When type resolution fails, we try to find the field index
        # by searching the struct_registry. Previously this picked the FIRST
        # struct with a matching field name — which is WRONG when multiple
        # structs share field names (e.g. 'name' exists in AstNode, SqlColumn,
        # TypeInfo, NdbColDesc at different indices).
        #
        # Fix: restrict the search to structs that could plausibly own this
        # field, and emit a warning so the developer knows type resolution
        # failed.  If exactly one struct has the field, use it. If multiple
        # structs have it, prefer the largest one (most fields) since that's
        # usually the main domain struct. If none have it, error out.
        fallback_idx = None
        if field_name and hasattr(self, 'struct_registry') and self.struct_registry:
            candidates = []
            for sname, stype in self.struct_registry.structs.items():
                idx = stype.flattened_field_index(field_name)
                if idx is not None:
                    candidates.append((sname, idx, len(stype.fields)))
            if len(candidates) == 1:
                fallback_idx = candidates[0][1]
            elif len(candidates) > 1:
                # Multiple structs have this field. Prefer the one with the
                # most fields (main domain struct heuristic).
                candidates.sort(key=lambda c: c[2], reverse=True)
                fallback_idx = candidates[0][1]
                import sys as _sys
                print(f"WARNING internal-ref: field '{field_name}' found in {len(candidates)} structs "
                      f"({[c[0] for c in candidates]}), using '{candidates[0][0]}' idx {fallback_idx}. "
                      f"Add type annotation to resolve.", file=_sys.stderr)
        
        if fallback_idx is None:
            import sys as _sys
            print(f"ERROR internal-ref: Cannot resolve field '{field_name}' — not found in any struct. "
                  f"Type resolution failed and no struct has this field.", file=_sys.stderr)
            fallback_idx = 0  # Last resort: use offset 0 (will read wrong field)
        
        if isinstance(obj_result, Register):
            # Create a GEP instruction even without type info
            gep_dest = self.ctx.new_temp(prefix="gep")
            gep = GEPInst(
                dest=gep_dest,
                base_ptr=obj_result,
                source_type=PrimitiveType.I64,  # Placeholder type
                indices=[Literal(value=0), Literal(value=fallback_idx)]
            )
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(gep)
            return MemoryRef(address=gep_dest)
        elif isinstance(obj_result, MemoryRef):
            # Chained access without type info - create another GEP
            gep_dest = self.ctx.new_temp(prefix="gep")
            gep = GEPInst(
                dest=gep_dest,
                base_ptr=obj_result.address,
                source_type=PrimitiveType.I64,
                indices=[Literal(value=0), Literal(value=fallback_idx)]
            )
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(gep)
            return MemoryRef(address=gep_dest)
        else:
            return self.ctx.new_temp(prefix="field")
    
    def _resolve_type_to_struct(self, type_val) -> Optional[StructType]:
        """Resolve a type value (string, StructType, or other) to a StructType if possible.
        
        In NoodleCore, struct types can be stored as:
        - StructType objects (properly resolved)
        - Strings like "LexerState" (from impl_target in method parameters)
        
        This method resolves strings to actual StructType objects using
        ctx.struct_types and self.struct_registry.
        """
        if isinstance(type_val, StructType):
            return type_val
        if isinstance(type_val, str):
            # Try ctx.struct_types first (populated during struct definition processing)
            if hasattr(self.ctx, 'struct_types') and type_val in self.ctx.struct_types:
                resolved = self.ctx.struct_types[type_val]
                if isinstance(resolved, StructType):
                    return resolved
            # Try struct_registry
            if hasattr(self, 'struct_registry'):
                # Strip pointer prefixes: *ASTNode -> ASTNode, **ASTNode -> ASTNode
                lookup_name = type_val.lstrip('*')
                from .types import StructRegistry
                if isinstance(self.struct_registry, StructRegistry):
                    struct_def = self.struct_registry.structs.get(lookup_name)
                    if struct_def:
                        # struct_def is already a StructType from registry
                        if isinstance(struct_def, StructType):
                            return struct_def
                        # Fallback for dict format (shouldn't happen)
                        if isinstance(struct_def, dict):
                            fields = []
                            for field_info in struct_def.get('fields', []):
                                if isinstance(field_info, tuple) and len(field_info) >= 2:
                                    fname, ftype = field_info[0], field_info[1]
                                    offset = field_info[2] if len(field_info) >= 3 else len(fields)
                                    fields.append((fname, ftype, offset))
                            return StructType(name=type_val, fields=fields)
        return None

    def _resolve_field_access_type(self, obj: Any) -> Any:
        """
        Recursively resolve the type of a field access expression.
        
        For nested access like obj.l2.l3, this returns the type of L2 struct.
        For simple access like obj, this returns obj's type.
        """
        # Case 0: ArrayIndexNode (arr[idx]) — resolve element type
        # BUGFIX: Without this, arr[idx].field falls through to the untyped
        # fallback path, which picks a random field index from the wrong struct.
        from noodle_lang.parser_new import ArrayIndexNode
        if isinstance(obj, ArrayIndexNode):
            # Resolve the array type (e.g. container.items → *InnerItem)
            array_type = self._resolve_field_access_type(obj.array)
            if isinstance(array_type, str):
                # Unwrap pointer prefix: *InnerItem → InnerItem
                if array_type.startswith('*'):
                    array_type = array_type[1:]
                array_type = self._resolve_type_to_struct(array_type)
            # Unwrap pointer: *InnerItem → InnerItem
            if isinstance(array_type, PointerType):
                array_type = array_type.pointee_type
            if isinstance(array_type, str) and array_type.startswith('*'):
                inner_name = array_type[1:]
                resolved = self._resolve_type_to_struct(inner_name)
                if resolved:
                    return resolved
            return array_type
        
        # Case 1: Simple identifier (obj)
        if hasattr(obj, 'name') and not hasattr(obj, 'field_name'):
            resolved_name = self.ctx.original_to_unique.get(obj.name, obj.name)
            var_type = self.ctx.variables.get(resolved_name)
            # BUGFIX: NC compiles all pointers to i64, so the variable type
            # is often PrimitiveType(I64) instead of the struct type.
            # Check _raw_type_annotations for the original type annotation.
            # Try both resolved (unique) and original names.
            raw_ta = self._raw_type_annotations.get(resolved_name, '')
            if not raw_ta:
                raw_ta = self._raw_type_annotations.get(obj.name, '')
            if raw_ta:
                # Unwrap pointer prefix
                ta = raw_ta[1:] if raw_ta.startswith('*') else raw_ta
                resolved = self._resolve_type_to_struct(ta)
                if resolved:
                    return resolved
                # Return the raw type string so callers can handle it
                return raw_ta
            # Try to resolve string type names to actual StructType objects
            if isinstance(var_type, str):
                if var_type.startswith('*'):
                    var_type = var_type[1:]
                resolved = self._resolve_type_to_struct(var_type)
                if resolved:
                    return resolved
            return var_type
        
        # Case 1b (internal-ref): function call (mk(3).b) — resolve via the
        # func_return_types registry. Zonder dit geval returned de resolver
        # None en viel _convert_field_access door naar de stille
        # new_temp("field")-fallback: de CallInst werd NOOIT geëmit,
        # de callee verdween STIL uit de output (if-cond / let-init /
        # call-arg — alleen de twee-staps let-vorm werkte).
        if type(obj).__name__ in ('FunctionCallNode', 'FUNCTION_CALL', 'CallExpressionNode'):
            _callee = getattr(obj, 'callee', None)
            _cname = ''
            if _callee is not None and not hasattr(_callee, 'field_name'):
                _cname = getattr(_callee, 'name', '') or ''
            if not _cname:
                _cname = getattr(_callee, 'field_name', '') or ''
            if _cname:
                _rt = self.func_return_types.get(_cname)
                if isinstance(_rt, str):
                    _resolved = self._resolve_type_to_struct(_rt[1:] if _rt.startswith('*') else _rt)
                    if _resolved:
                        return _resolved
                return _rt
        
        # Case 2: Field access (obj.field or nested obj.field1.field2)
        if hasattr(obj, 'field_name') and hasattr(obj, 'object'):
            # Recursively get the type of the base object
            base_type = self._resolve_field_access_type(obj.object)
            
            # Resolve base type to StructType if it's a string or pointer
            if isinstance(base_type, PointerType):
                base_type = base_type.pointee_type
            if isinstance(base_type, str):
                # Unwrap pointer prefix: *Struct → Struct
                if base_type.startswith('*'):
                    base_type = base_type[1:]
                base_type = self._resolve_type_to_struct(base_type)
            
            if isinstance(base_type, StructType):
                # Get the type of the field being accessed
                field_type = base_type.field_type(obj.field_name)
                # Also resolve field types that are strings
                if isinstance(field_type, str):
                    resolved = self._resolve_type_to_struct(field_type)
                    if resolved:
                        return resolved
                return field_type
        
        # Could not resolve type
        return None
    
    def _convert_field_assignment(self, field_node: Any, value_node: Any) -> Optional[StoreInst]:
        """
        Convert struct field assignment (obj.field = value) to GEP + Store.
        
        This handles:
        - Simple field assignment: n1.value = 10
        - Nested field assignment: node.next.value = 20
        """
        # Get the field access result (MemoryRef pointing to field)
        field_ref = self._convert_field_access(field_node)
        
        # Convert the value being assigned
        value = self._convert_expression(value_node)
        
        # If value is an instruction, emit it first
        if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(value)
            value = value.dest
        
        # If value is a MemoryRef (e.g. from a field access like child.next_sibling),
        # we need to LOAD the actual value first — the MemoryRef is an address, not a value.
        if isinstance(value, MemoryRef):
            current_block = self._get_current_block()
            load_dest = self.ctx.new_temp(prefix="ld")
            load_inst = LoadInst(dest=load_dest, address=value)
            if current_block:
                current_block.instructions.append(load_inst)
            value = load_dest
        
        # Generate Store instruction
        if isinstance(field_ref, MemoryRef):
            return StoreInst(address=field_ref, value=value)
        elif isinstance(field_ref, Register):
            # Fallback: treat register as address
            return StoreInst(address=MemoryRef(address=field_ref), value=value)
        
        return None
    
    def _typed_alloc_mismatch_error(self, var_name: str, buffer_tspec: str,
                                    value_desc: str, location: Any) -> SyntaxError:
        """internal-ref: harde compile-error voor evident type-mismatch op store
        naar typed-alloc buffer. Volgt het internal-ref-foutformaat."""
        loc_node = getattr(location, 'location', None) or location
        loc = getattr(loc_node, 'line', 0) or 0
        col = getattr(loc_node, 'column', 0) or 0
        fname = getattr(loc_node, 'file', '') or ''
        where = f"{fname}:{loc}" + (f":{col}" if col else "") if fname else f"line {loc}"
        return SyntaxError(
            f"internal-ref: type mismatch op store naar typed buffer at {where}: "
            f"{value_desc} in alloc({buffer_tspec})-buffer '{var_name}' — "
            f"NC doet GEEN impliciete conversie op typed buffers (de waarde "
            f"leest stil terug als 0). Gebruik een literal van het juiste "
            f"type (7.0 i.p.v. 7) of een expliciete cast: (float)x / "
            f"waarde-annotatie `let v: float = x`."
        )

    def _warn_typed_alloc_store_mismatch(self, var_name: str, value_node: Any) -> None:
        """internal-ref (was internal-ref punt 3): compile-time check bij store naar
        typed-alloc buffer (alloc(T, n)).

        Bewezen risico (20aug): int-literal in f32-buffer (en float in
        i32-buffer) schrijft niets zinnigs — readback geeft stil 0. Er is
        geen impliciete conversie. Sinds internal-ref (29okt) zijn EVIDENTE
        mismatches een HARDE compile-error (Michaels vraag: memory-safe-
        claim hard maken; een warning bleef onzichtbaar onder build-ruis):
          - int-literal  -> float-buffer  : hard error
          - float-literal -> int-buffer   : hard error
          - float-expressie -> int-buffer : hard error (_is_float_operand,
            bewezen inferentie internal-ref/157)
          - int-expressie -> float-buffer (non-literal): WARNING (int-
            inferentie op fn-calls is nog niet bewezen betrouwbaar; geen
            false-positive hard errors op twijfelgevallen).
        Onbekende expressie-types blijven stil. Hard error nooit stil 0.
        """
        _tspec = getattr(self, '_typed_alloc_vars', {}).get(var_name)
        if not _tspec:
            return
        _base = str(_tspec).lstrip('*')
        _FLOAT = {'f16', 'f32', 'f64', 'float', 'double'}
        _INT = {'i8', 'i16', 'i32', 'i64', 'int'}
        if _base not in _FLOAT and _base not in _INT:
            return
        # 1) NumberLiteralNode: evident, direct classificeren -> hard error
        _val = getattr(value_node, 'value', None)
        if _val is not None and not isinstance(_val, bool) \
                and isinstance(_val, (int, float)):
            _is_float_lit = isinstance(_val, float)
            if _base in _FLOAT and not _is_float_lit:
                raise self._typed_alloc_mismatch_error(
                    var_name, _base, f"int-literal {_val}", value_node)
            elif _base in _INT and _is_float_lit:
                raise self._typed_alloc_mismatch_error(
                    var_name, _base, f"float-literal {_val}", value_node)
            return
        # 2) float-expressie -> int-buffer: hard error (breuk gaat verloren,
        #    readback kan 0 zijn; _is_float_operand = bewezen mechanisme)
        if _base in _INT and self._is_float_operand(value_node):
            raise self._typed_alloc_mismatch_error(
                var_name, _base, "float-waardige expressie", value_node)
        # 3) int-expressie -> float-buffer: hard error alléén bij bewezen
        #    int (_is_int_operand: int-literal/type/fn-return/cast). Twijfel
        #    (onbekend type) = geen error: geen false positives, maar ook
        #    hier NOOIT stil door laten gaan zonder signaal — twijfelgevallen
        #    krijgen een warning.
        if _base in _FLOAT:
            if self._is_int_operand(value_node):
                raise self._typed_alloc_mismatch_error(
                    var_name, _base, "int-waardige expressie", value_node)
            # twijfel-warning alleen voor NIET-geclassificeerde expressies:
            # bewezen float (_is_float_operand) is legaal en moet stil zijn.
            if not self._is_float_operand(value_node) \
                    and type(value_node).__name__ != 'NumberLiteralNode':
                _vn = type(value_node).__name__
                if _vn in ('IdentifierNode', 'BinaryExpressionNode',
                           'FunctionCallNode', 'CallExpressionNode'):
                    import sys as _sys
                    print(f"WARNING internal-ref: mogelijk int-waardige expressie "
                          f"stored into alloc({_base})-buffer '{var_name}' — "
                          f"geen impliciete conversie (readback kan 0 zijn); "
                          f"cast expliciet met (float)x als dit de bedoeling is",
                          file=_sys.stderr)

    def _convert_index_assignment(self, index_node: Any, value_node: Any) -> Optional[StoreInst]:
        """
        Convert array index assignment (arr[i] = value) to GEP + Store.
        
        Handles: d[i] = s[i], arr[idx] = 42, etc.
        """
        current_block = self._get_current_block()
        
        # internal-ref punt 3: compile-time mismatch-waarschuwing op stores naar
        # typed-alloc buffers (vóór conversie; alleen identifier-bases).
        try:
            from noodle_lang.parser_new import IdentifierNode as _IdN
            if isinstance(index_node.array, _IdN):
                self._warn_typed_alloc_store_mismatch(
                    getattr(index_node.array, 'name', ''), value_node)
        except (ImportError, AttributeError):
            pass
        
        # Get the array base and index from the ArrayIndexNode
        array_expr = index_node.array   # e.g., IdentifierNode(name='d')
        index_expr = index_node.index   # e.g., IdentifierNode(name='i')
        
        # Convert the array base to get the pointer
        array_result = self._convert_expression(array_expr)
        if isinstance(array_result, MemoryRef):
            # Load the pointer from the alloca
            load_dest = self.ctx.new_temp(prefix="load")
            load_inst = LoadInst(dest=load_dest, address=array_result)
            if current_block:
                current_block.instructions.append(load_inst)
            array_ptr = load_dest
        elif isinstance(array_result, Register):
            array_ptr = array_result
        else:
            array_ptr = array_result
        
        # Convert the index expression
        index_result = self._convert_expression(index_expr)
        if isinstance(index_result, MemoryRef):
            load_dest = self.ctx.new_temp(prefix="load")
            load_inst = LoadInst(dest=load_dest, address=index_result)
            if current_block:
                current_block.instructions.append(load_inst)
            index_result = load_dest
        elif isinstance(index_result, (ArithmeticInst, ICmpInst, CallInst)):
            if current_block:
                current_block.instructions.append(index_result)
            index_result = index_result.dest
        
        # Array element store: need +2 header offset for NoodleArray
        # Raw pointers (from mem_alloc, typed as *T) have NO header -> skip +2
        # Same offset logic as _convert_array_index for reads
        # Array parameters typed as [type] (e.g. [int], [float]) are NoodleArray handles — need +2
        is_raw_pointer_store = False
        try:
            from noodle_lang.parser_new import FieldAccessNode, IdentifierNode
            if isinstance(array_expr, IdentifierNode):
                var_name = getattr(array_expr, 'name', '')
                # Check raw type annotation first (same logic as _convert_array_index)
                raw_ta = self._raw_type_annotations.get(var_name, '')
                if raw_ta.startswith('['):
                    # Array type annotation like [int], [float] → NoodleArray with header
                    is_raw_pointer_store = False
                elif raw_ta.startswith('*') or raw_ta in ('*int8', '*i64', '*i8', '*void', '*char'):
                    # internal-ref: *T-FUNCTIE-PARAMS volgen de interprocedurale
                    # handle-bewijsing (spiegel van het read-pad in
                    # _convert_array_index): élke zichtbare call-site geeft een
                    # [T]-let-handle → +2 header-GEP; locale *T-lets en
                    # niet-bewezen params blijven raw (status quo).
                    is_raw_pointer_store = not (var_name in getattr(self, '_current_params', set())
                                                and (self.ctx.current_function, var_name) in getattr(self, '_interproc_handle_params', set()))
                elif var_name in self._skip_box_params and var_name in getattr(self, '_current_params', set()):
                    # internal-ref: idem load-pad — interprocedurale bewijzing.
                    # internal-refb: idem P12-collisie-guard met _current_params.
                    if (self.ctx.current_function, var_name) in self._interproc_raw_params:
                        is_raw_pointer_store = True
                    else:
                        is_raw_pointer_store = False
                elif var_name in self.ctx.variables:
                    var_type = self.ctx.variables[var_name]
                    if isinstance(var_type, str):
                        if var_type.startswith('*') or var_type in ('*int8', '*i64', '*i8', '*void', '*char'):
                            is_raw_pointer_store = True
                    elif isinstance(var_type, PointerType):
                        is_raw_pointer_store = True
            elif isinstance(array_expr, FieldAccessNode):
                field_name = getattr(array_expr, 'field_name', '')
                POINTER_FIELDS = {'data'}  # StringBuffer.data is *int8 (raw pointer)
                if field_name in POINTER_FIELDS:
                    is_raw_pointer_store = True
                else:
                    # internal-ref (14aug): struct field met pointer type = raw buffer, geen
                    # NoodleArray header. Zelfde fix als _convert_array_index_addr read-pad.
                    try:
                        ft = self._resolve_field_access_type(array_expr)
                        if isinstance(ft, str) and ft.startswith('*'):
                            is_raw_pointer_store = True
                        elif isinstance(ft, PointerType):
                            is_raw_pointer_store = True
                    except Exception:
                        pass
        except (ImportError, AttributeError):
            pass
        
        gep_index = index_result
        if not is_raw_pointer_store:
            header_offset = Literal(value=2)
            add_dest = self.ctx.new_temp(prefix="idx_adj")
            add_inst = ArithmeticInst(
                dest=add_dest,
                opcode="add",
                operand1=index_result,
                operand2=header_offset
            )
            if current_block:
                current_block.instructions.append(add_inst)
            gep_index = add_dest
        
        # Generate GEP: getelementptr i64, i64* %array_ptr, i64 (%index + 2)
        # For raw pointers (*int8): use I8 as element type (byte access)
        # For NoodleArray handles: use I64 as element type (i64 slots)
        if is_raw_pointer_store:
            gep_source_type = PrimitiveTypeNode(PrimitiveType.I64)  # default
            try:
                from noodle_lang.parser_new import IdentifierNode, FieldAccessNode
                if isinstance(array_expr, IdentifierNode):
                    var_name = getattr(array_expr, 'name', '')
                    if var_name in self.ctx.variables:
                        var_type = self.ctx.variables[var_name]
                        if isinstance(var_type, PointerType):
                            pointee = getattr(var_type, 'pointee_type', None)
                            if pointee and isinstance(pointee, PrimitiveTypeNode):
                                gep_source_type = pointee
                elif isinstance(array_expr, FieldAccessNode):
                    field_name = getattr(array_expr, 'field_name', '')
                    # NOO-3455 (poort 4, collections.nc list_append): de naam-heuristiek
                    # 'data' = I8 gaf hier BYTE-grootte terwijl het LEES-pad
                    # (_convert_array_index, zelfde expressie) het echte veldtype
                    # opzoekt en 8-byte slots gebruikt. Gevolg: `list.data[list.length]
                    # = element` (data: **void) schreef 1 byte op (char*)data + length
                    # (byte-offset) -> gelezen waarde weg / buffer-overschrijding.
                    # Eerst het echte pointee-type; alleen bij ONBEKEND type de
                    # naam-heuristiek (StringBuffer.data is *int8).
                    _fpt = self._lookup_field_pointee_type(array_expr)
                    if _fpt is not None:
                        from noodlecore.nir.ast import PointerType as _PT, PrimitiveTypeNode as _PN
                        if isinstance(_fpt, _PT):
                            # **T / **void: pointer-slots van 8 bytes
                            gep_source_type = PrimitiveTypeNode(PrimitiveType.I64)
                        elif isinstance(_fpt, (_PN, PrimitiveType)):
                            gep_source_type = _fpt if isinstance(_fpt, _PN) else PrimitiveTypeNode(_fpt)
                        else:
                            # struct-elementen: laat de C-backend via source_type schalen
                            gep_source_type = _fpt
                    elif field_name in ('data',):
                        gep_source_type = PrimitiveTypeNode(PrimitiveType.I8)
            except (ImportError, AttributeError):
                pass
        else:
            gep_source_type = PrimitiveTypeNode(PrimitiveType.I64)
        
        gep_dest = self.ctx.new_temp(prefix="gep")
        gep = GEPInst(
            dest=gep_dest,
            base_ptr=array_ptr,
            source_type=gep_source_type,
            indices=[gep_index],
            bounds_check=(not is_raw_pointer_store)  # internal-ref: container-subscript
        )
        if current_block:
            current_block.instructions.append(gep)
        
        # Convert the value being assigned
        value = self._convert_expression(value_node)
        
        # If value is an instruction, emit it first
        if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(value)
            value = value.dest
        elif isinstance(value, MemoryRef):
            load_dest = self.ctx.new_temp(prefix="load")
            load_inst = LoadInst(dest=load_dest, address=value)
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(load_inst)
            value = load_dest
        
        # Store the value at the GEP address
        return StoreInst(address=MemoryRef(address=gep_dest), value=value)
    
    def _convert_deref_assignment(self, deref_node: Any, value_node: Any) -> Optional[StoreInst]:
        """Convert pointer dereference assignment (*p = value) to Load ptr + Store.
        
        Generates:
            %ptr = load the pointer value from the operand
            store value through %ptr
        """
        current_block = self._get_current_block()
        
        # Get the pointer operand from the dereference expression
        operand = deref_node.operand
        
        # Convert the operand to get the pointer value
        ptr_result = self._convert_expression(operand)

        # internal-ref: *(ptr + i) = value — de operand is pointer-arithmetic die
        # als GEPInst terugkomt (nog NIET aan het blok toegevoegd). De GEP is
        # het element-adres; emit de GEP en store naar diens dest. Vóór deze
        # fix werd MemoryRef(address=GEPInst) gebouwd, waar de C-backend geen
        # addr_name uit kon afleiden → 8-byte *(int64_t*) store op een
        # byte-GEP-adres → heap-corruptie / 0xC0000005 (internal-ref/1052/1053).
        if isinstance(ptr_result, GEPInst):
            if current_block:
                current_block.instructions.append(ptr_result)
            value = self._convert_expression(value_node)
            if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
                if current_block:
                    current_block.instructions.append(value)
                value = value.dest
            elif isinstance(value, MemoryRef):
                load_dest = self.ctx.new_temp(prefix="ld")
                load_inst = LoadInst(dest=load_dest, address=value)
                if current_block:
                    current_block.instructions.append(load_inst)
                value = load_dest
            if value is None:
                value = Literal(value=0)
            return StoreInst(address=MemoryRef(address=ptr_result.dest), value=value)

        if isinstance(ptr_result, MemoryRef):
            # Load the pointer from the alloca slot
            load_dest = self.ctx.new_temp(prefix="ptr")
            load_inst = LoadInst(dest=load_dest, address=ptr_result)
            if current_block:
                current_block.instructions.append(load_inst)
            ptr_value = load_dest
        elif isinstance(ptr_result, Register):
            ptr_value = ptr_result
        else:
            ptr_value = ptr_result
        
        # Convert the value to store
        value = self._convert_expression(value_node)
        if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
            if current_block:
                current_block.instructions.append(value)
            value = value.dest
        elif isinstance(value, MemoryRef):
            # Load the value if it's a memory reference
            load_dest = self.ctx.new_temp(prefix="ld")
            load_inst = LoadInst(dest=load_dest, address=value)
            if current_block:
                current_block.instructions.append(load_inst)
            value = load_dest
        
        # Store through the pointer: *ptr = value
        return StoreInst(address=MemoryRef(address=ptr_value), value=value)
    
    def _lookup_field_pointee_type(self, field_access_node: Any) -> Optional[Any]:
        """Look up the pointee type of a struct field for correct GEP element sizing.
        
        Given a FieldAccessNode like p.tokens, determine that tokens is *SqlToken
        and return the StructType for SqlToken.
        """
        try:
            from noodle_lang.parser_new import FieldAccessNode, IdentifierNode
            field_name = getattr(field_access_node, 'field_name', '')
            obj = getattr(field_access_node, 'object', None)
            
            # Walk up to find the base variable name and its type
            base_type_name = None
            while obj:
                if isinstance(obj, IdentifierNode):
                    var_name = getattr(obj, 'name', '')
                    var_type = self.ctx.variables.get(var_name)
                    if isinstance(var_type, str):
                        base_type_name = var_type
                    elif isinstance(var_type, PointerType):
                        pt = getattr(var_type, 'pointee_type', None)
                        if pt and hasattr(pt, 'name'):
                            base_type_name = pt.name
                    break
                elif isinstance(obj, FieldAccessNode):
                    obj = getattr(obj, 'object', None)
                else:
                    break
            
            if not base_type_name:
                return None
            
            # Look up struct in ctx.struct_types
            struct_type = getattr(self.ctx, 'struct_types', {}).get(base_type_name)
            if not struct_type:
                return None
            
            # Find the field and return its pointee type
            for (fname, ftype, _) in getattr(struct_type, 'fields', []):
                if fname == field_name:
                    if isinstance(ftype, PointerType):
                        pt = getattr(ftype, 'pointee_type', None)
                        return pt
                    break
            return None
        except Exception:
            return None
    
    def _convert_array_index_addr(self, node: Any) -> Any:
        """
        Convert ArrayIndexNode to NIR for ADDRESS context (no load).
        
        Used when the array index is the object of a field access:
        e.g. arr[i].field = value  or  arr[i].field
        
        Returns a MemoryRef pointing to the array element (NOT the loaded value).
        This is critical for struct array field stores: arr[i].field = x
        must store to the field address, not load-then-deref the old value.
        """
        current_block = self._get_current_block()
        
        array = self._convert_expression(node.array)
        
        # Convert index
        index = self._convert_expression(node.index)
        if isinstance(index, (ArithmeticInst, ICmpInst, CallInst)):
            if current_block:
                current_block.instructions.append(index)
            index = index.dest
        if isinstance(index, MemoryRef):
            load_dest = self.ctx.new_temp(prefix="idx_load")
            load_inst = LoadInst(address=index, dest=load_dest)
            if current_block:
                current_block.instructions.append(load_inst)
            index = load_dest
        
        # Load array base if it's a MemoryRef
        if isinstance(array, MemoryRef):
            load_arr_dest = self.ctx.new_temp(prefix="arr_load")
            load_arr_inst = LoadInst(address=array, dest=load_arr_dest)
            if current_block:
                current_block.instructions.append(load_arr_inst)
            array_addr = load_arr_dest
        elif isinstance(array, CallInst):
            # internal-ref r8: call-base (chars(x)[0], getopt.ll) — de CallInst
            # is door _convert_expression nog NIET toegevoegd aan het blok
            # (alleen geretourneerd), terwijl de GEP hieronder ernaar
            # verwijst. Eerst appenden, anders 'forward referenced'.
            if current_block:
                current_block.instructions.append(array)
            array_addr = array.dest
        else:
            array_addr = array
        
        # Determine raw pointer vs NoodleArray (same logic as _convert_array_index)
        is_raw_pointer = False
        from noodle_lang.parser_new import IdentifierNode, FieldAccessNode
        try:
            from noodle_lang.parser_new import CastExpressionNode
        except ImportError:
            CastExpressionNode = ()
        if isinstance(node.array, CastExpressionNode):
            # internal-ref r8: (expr as *T)[i] — een cast produceert een RAW
            # pointer (bitcast op handle/adres), GEEN NoodleArray met
            # [len,cap]-header. +2 adjust leest hier element i+2 (ffi.nc:
            # (ptr as *float32)[0] las slot 2). Raw GEP zonder header.
            is_raw_pointer = True
        elif isinstance(node.array, IdentifierNode):
            var_name = getattr(node.array, 'name', '')
            raw_ta = self._raw_type_annotations.get(var_name, '')
            if raw_ta.startswith('*') or raw_ta in ('*int8', '*i64', '*i8', '*void', '*char'):
                is_raw_pointer = True
        elif isinstance(node.array, FieldAccessNode):
            # internal-ref (14aug): struct field met pointer type (bv ix.doc_lens: *int64)
            # is een raw buffer (noodle_alloc), GEEN NoodleArray met [len,cap] header.
            # Zonder deze check kreeg ix.doc_lens[rowid-1] een +2 header offset
            # -> heap-buffer-overflow bij schrijven op de laatste slots.
            try:
                ft = self._resolve_field_access_type(node.array)
                if isinstance(ft, str) and ft.startswith('*'):
                    is_raw_pointer = True
                elif isinstance(ft, PointerType):
                    is_raw_pointer = True
            except Exception:
                pass
        
        # BUGFIX: For struct arrays (e.g. *InnerItem), each element occupies
        # multiple i64 slots. The GEP index must be multiplied by the struct's
        # flattened_field_count() to get the correct byte offset.
        # Without this, items[1] overlaps items[0]'s fields.
        struct_elem_size = 1
        resolved_elem_type = self._resolve_field_access_type(node.array)
        # internal-ref: typed-alloc var (alloc(Point, n)) zonder annotatie —
        # dtype staat in _typed_alloc_vars.
        _ta_gep_src = None
        if resolved_elem_type is None and isinstance(node.array, IdentifierNode):
            _tv = getattr(self, '_typed_alloc_vars', {}).get(getattr(node.array, 'name', ''), None)
            if _tv:
                _rt = self._convert_type(_tv)
                if isinstance(_rt, PointerType):
                    _rt = _rt.pointee_type
                if isinstance(_rt, StructType):
                    # GEEN NIR-side index-scaling (resolved_elem_type laten None):
                    # de C-backend schaalt zelf via source_type StructType
                    # (char* + idx*flattened*8). Beide kanten = dubbele scaling.
                    _ta_gep_src = _rt
        if resolved_elem_type is not None:
            if isinstance(resolved_elem_type, str):
                if resolved_elem_type.startswith('*'):
                    resolved_elem_type = resolved_elem_type[1:]
                resolved_elem_type = self._resolve_type_to_struct(resolved_elem_type)
            elif isinstance(resolved_elem_type, PointerType):
                resolved_elem_type = resolved_elem_type.pointee_type
            if isinstance(resolved_elem_type, StructType):
                struct_elem_size = resolved_elem_type.flattened_field_count()
        
        # Calculate offset: raw pointers use idx directly, NoodleArrays use idx+2
        if struct_elem_size > 1:
            # Struct array: index * struct_size
            if isinstance(index, Literal):
                offset_expr = Literal(value=index.value * struct_elem_size)
            else:
                # Runtime multiplication: index * struct_size
                mul_dest = self.ctx.new_temp(prefix="arr_idx_scaled")
                mul_inst = ArithmeticInst(
                    dest=mul_dest,
                    opcode="mul",
                    operand1=index,
                    operand2=Literal(value=struct_elem_size)
                )
                if current_block:
                    current_block.instructions.append(mul_inst)
                offset_expr = mul_dest
        elif is_raw_pointer:
            offset_expr = index
        else:
            offset_expr = index  # +2 header handled by GEP source_type
        
        # GEP to element address (no load!)
        gep_dest = self.ctx.new_temp(prefix="gep_addr")
        # internal-ref r8: cast-base ((p as *T)[i]) — gebruik de pointee van de
        # cast als GEP source_type, anders default de GEP naar i64-slots
        # (ffi.nc: gep i64, i64* %cast_float_ptr leest 8 bytes i.p.v. float).
        _cast_gep_src = None
        if is_raw_pointer and hasattr(node, 'array'):
            try:
                from noodle_lang.parser_new import CastExpressionNode
                if isinstance(node.array, CastExpressionNode):
                    _tt = self._convert_type(node.array.target_type)
                    if isinstance(_tt, PointerType):
                        _pt = _tt.pointee_type
                        if isinstance(_pt, (PrimitiveTypeNode, StructType)):
                            _cast_gep_src = _pt
            except Exception:
                pass
        gep = GEPInst(
            dest=gep_dest,
            base_ptr=array_addr,
            source_type=_cast_gep_src if _cast_gep_src is not None else _ta_gep_src,
            indices=[offset_expr]
        )
        if current_block:
            current_block.instructions.append(gep)
        
        # internal-ref r14b: is_addr_of zetten — field-access op arr[i] laadt de
        # waarde via deze MemoryRef (correct), maar een &arr[i]-call-arg
        # moet het ADRES doorgeven (unary &-pad stuurt hier naartoe).
        return MemoryRef(address=gep_dest, is_addr_of=True)
    
    def _convert_array_index(self, node: Any) -> Any:
        """
        Convert ArrayIndexNode to NIR.
        
        Array indexing like arr[index]:
        - For strings: call __builtin_string_substring(str, index, index+1) -> returns char*
          (String indexing in .nc returns a 1-char substring, not a byte value)
        - For arrays (i64*): getelementptr i64, i64* %arr, i64 (index+2) -> load i64
          (Arrays have [length, capacity, elem0, ...] layout, +2 skips header)
        
        Heuristic: if node.array is a FieldAccessNode accessing a string-like field
        (source, filename, name, value, message, content, text, code), use string path.
        Otherwise default to array path (i64 with +2 offset).
        """
        array = self._convert_expression(node.array)

        # Check for negative literal index: UnaryExpression(-, NumberLiteral)
        # arr[-1] should resolve to arr[len(arr)-1], not arr[0-1+2] = arr[1] = header[cap]
        idx_is_negative_literal = False
        neg_literal_value = 0
        try:
            from noodle_lang.parser_new import UnaryExpressionNode, NumberLiteralNode
            raw_idx = getattr(node, 'index', None)
            if isinstance(raw_idx, UnaryExpressionNode) and getattr(raw_idx, 'operator', '') == '-':
                inner = getattr(raw_idx, 'operand', None)
                if isinstance(inner, NumberLiteralNode):
                    val = getattr(inner, 'value', 0)
                    if isinstance(val, (int, float)):
                        idx_is_negative_literal = True
                        neg_literal_value = -int(abs(val))
        except (ImportError, AttributeError):
            pass

        if idx_is_negative_literal:
            index = Literal(value=neg_literal_value)
        else:
            index = self._convert_expression(node.index)
        
        # If index is an instruction (like arithmetic), emit it first
        if isinstance(index, (ArithmeticInst, ICmpInst, CallInst)):
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(index)
            index = index.dest
        
        # If index is a MemoryRef (field address), we need to LOAD the value first
        # e.g., self.source[self.position] → position is an address, not a value
        if isinstance(index, MemoryRef):
            load_dest = self.ctx.new_temp(prefix="idx_load")
            load_inst = LoadInst(address=index, dest=load_dest)
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(load_inst)
            index = load_dest
        
        # If array is a MemoryRef (e.g. module.functions from a field access),
        # we must LOAD the value first to get the actual array handle.
        # Using the raw address would index into the struct, not the array.
        if isinstance(array, MemoryRef):
            load_arr_dest = self.ctx.new_temp(prefix="arr_load")
            load_arr_inst = LoadInst(address=array, dest=load_arr_dest)
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(load_arr_inst)
            array_addr = load_arr_dest
        elif isinstance(array, CallInst):
            # internal-ref r8: call-base (chars(x)[0]) — CallInst eerst appenden
            # (mirror van _convert_array_index_addr), anders forward-referenced GEP.
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(array)
            array_addr = array.dest
        else:
            array_addr = array

        # Determine if this is string indexing or array indexing
        # Heuristic 1: FieldAccessNode on a string-like field -> string
        # Heuristic 2: IdentifierNode referencing a variable of type "string" (e.g. self in impl string)
        STRING_FIELDS = {'source', 'filename', 'name', 'value', 'message', 'content', 'text', 'code', 'path', 'input', 'output'}
        is_string_index = False
        
        try:
            from noodle_lang.parser_new import FieldAccessNode, IdentifierNode
            
            if isinstance(node.array, FieldAccessNode):
                field_name = getattr(node.array, 'field_name', '')
                if field_name in STRING_FIELDS:
                    is_string_index = True
            
            # Check if node.array is a variable reference to a string-typed variable
            # This handles self[0] in impl string methods like is_alpha, is_digit, etc.
            if not is_string_index and isinstance(node.array, IdentifierNode):
                var_name = getattr(node.array, 'name', '')
                # NOO-3455 (5dec): een var/param met een ARRAY-annotatie ([str],
                # [int64]) is nooit een string-index. ctx.string_vars is een
                # bare-name-set over de hele link-unit: zodra een willekeurige
                # module een str-var/param met dezelfde naam heeft (file.nc: `a`),
                # werd arr[i] op een [str]-PARAM verlaagd tot
                # __builtin_string_char_code(arr, i) -> header-bytes als element.
                _raw_ta_si = str(self._raw_type_annotations.get(var_name, '') or '').strip()
                if _raw_ta_si.startswith('['):
                    is_string_index = False
                # Check string_vars set (variables declared/annotated as string)
                elif var_name in self.ctx.string_vars:
                    is_string_index = True
                # Check if the variable's registered type is "string" (impl_target for self)
                elif var_name in self.ctx.variables:
                    var_type = self.ctx.variables[var_name]
                    if isinstance(var_type, str) and var_type.lower() == 'string':
                        is_string_index = True
        except ImportError:
            pass
        
        # Determine if this is a raw pointer (no NoodleArray header) vs NoodleArray
        # Raw pointers from mem_alloc, inttoptr, or typed as *int8/*i64 should NOT get +2 offset
        # NoodleArray handles (from array_create) have [length, capacity, elem0, ...] layout -> need +2
        # Array parameters typed as [type] (e.g. [int], [float]) are NoodleArray handles — need +2
        is_raw_pointer = False
        try:
            from noodle_lang.parser_new import FieldAccessNode, IdentifierNode
            try:
                from noodle_lang.parser_new import CastExpressionNode
            except ImportError:
                CastExpressionNode = ()
            
            if isinstance(node.array, CastExpressionNode):
                # internal-ref r8: cast-base = raw pointer, geen NoodleArray-header
                is_raw_pointer = True
            elif isinstance(node.array, IdentifierNode):
                var_name = getattr(node.array, 'name', '')
                # Check raw type annotation first: [type] = NoodleArray (needs +2), *type = raw pointer (no +2)
                raw_ta = self._raw_type_annotations.get(var_name, '')
                if raw_ta.startswith('['):
                    # Array type annotation like [int], [float] → NoodleArray with header
                    is_raw_pointer = False
                elif raw_ta.startswith('*') or raw_ta in ('*int8', '*i64', '*i8', '*void', '*char'):
                    # internal-ref: *T-FUNCTIE-PARAMS volgen de interprocedurale
                    # handle-bewijsing: élke zichtbare call-site geeft een
                    # [T]-let-handle (of cast daarvan) → +2 header-GEP (de
                    # caller geeft immers de NoodleArray-handle door). Locale
                    # *T-lets en niet-bewezen params blijven raw (status quo).
                    is_raw_pointer = not (var_name in getattr(self, '_current_params', set())
                                          and (self.ctx.current_function, var_name) in getattr(self, '_interproc_handle_params', set()))
                elif var_name in self._skip_box_params and var_name in getattr(self, '_current_params', set()):
                    # internal-ref: untyped array-params volgen de interprocedurale
                    # bewijzing — élke call-site geeft een bewijsbaar raw arg
                    # (alloc-afgeleid/*T) ⇒ raw-GEP (geen +2 header), anders
                    # NoodleArray-handle (+2, internal-ref/131 conservatief).
                    # internal-refb: _skip_box_params is een bare-name set over de
                    # hele link-unit — een main-let met dezelfde naam als een
                    # param van een ándere fn mag hier niet invallen (P12:
                    # let a collisie met first_neg(a)) → kwalificeer met
                    # _current_params van de actuele functie.
                    if (self.ctx.current_function, var_name) in self._interproc_raw_params:
                        is_raw_pointer = True
                    else:
                        is_raw_pointer = False
                elif var_name in self.ctx.variables:
                    var_type = self.ctx.variables[var_name]
                    # Check if variable type is a pointer type (*T)
                    if isinstance(var_type, str):
                        if var_type.startswith('*') or var_type in ('*int8', '*i64', '*i8', '*void', '*char'):
                            is_raw_pointer = True
                    elif isinstance(var_type, PointerType):
                        is_raw_pointer = True
            elif isinstance(node.array, FieldAccessNode):
                # Field access like buf.data[i], p.tokens[i], table.columns[i]
                # ALL field accesses are raw pointers (malloc'd arrays in C structs).
                # NoodleArray handles (with +2 header) are only used via variables, not fields.
                field_name = getattr(node.array, 'field_name', '')
                is_raw_pointer = True
                # NOO-3455: asymmetrie met het store-pad (_convert_array_index
                # store-tak): daar is een field alleen raw bij POINTER_FIELDS
                # ('data') of een *T/PointerType-annotatie; een [T]-veld krijgt
                # +2 (NoodleArray-handle uit alloc()). Het read-pad nam ALTIJD
                # raw -> q.items[i] = 42 (schrijft op +2) en daarna q.items[i]
                # lezen (leest op +0) gaf 0/rommel (multiprocessing.nc Queue).
                # Nu dezelfde regel aan beide kanten: [T]-veld = handle (+2),
                # *T/'data'/onbekend = raw (status quo).
                try:
                    _fa_base = self._resolve_field_access_type(node.array.object)
                    if isinstance(_fa_base, PointerType):
                        _fa_base = _fa_base.pointee_type
                    elif isinstance(_fa_base, str):
                        _fa_base = self._resolve_type_to_struct(_fa_base.lstrip('*'))
                    if isinstance(_fa_base, StructType):
                        _fa_raw = self.struct_registry.raw_field_types.get(_fa_base.name, {}).get(field_name, '')
                        if str(_fa_raw).strip().startswith('['):
                            is_raw_pointer = False
                except Exception:
                    pass
                # Try to determine the field's pointee type for correct GEP element size
                self._current_array_field = field_name  # used below for gep_source_type
        except (ImportError, AttributeError):
            pass
        
        current_block = self._get_current_block()
        
        if is_string_index:
            # String indexing: str[i] -> __builtin_string_char_code(str, i)
            # Returns the byte value as i64 (e.g. 'a' -> 97), suitable for
            # comparison with char literals and arithmetic.
            # NOTE: __builtin_string_char_at returns a boxed 1-char string,
            # which breaks comparisons and arithmetic in the self-hosted build.
            
            # Ensure index is a usable operand (Register or Literal, NOT bare str/int)
            idx_operand = index if isinstance(index, (Register, Literal)) else Literal(value=int(str(index)))
            
            # Ensure array operand is usable
            arr_operand = array_addr if isinstance(array_addr, (Register, Literal)) else Register(name=str(array_addr))
            
            # Call __builtin_string_char_code(str, index)
            call_dest = self.ctx.new_temp(prefix="charcode")
            call = CallInst(
                dest=call_dest,
                function=GlobalSymbol(name="__builtin_string_char_code"),
                arguments=[
                    arr_operand,
                    idx_operand,
                ]
            )
            if current_block:
                current_block.instructions.append(call)
            
            return call_dest
        
        # Array indexing: GEP i64 with +2 header offset for NoodleArray
        # Raw pointers (from mem_alloc, typed as *T) have NO header -> skip +2
        # NoodleArray handles have [length, capacity, elem0, ...] layout -> need +2
        if not is_raw_pointer:
            # Check for negative literal index (e.g. arr[-1] = last element)
            # Negative index: actual = len(arr) + index, then +2 for header
            idx_is_negative_literal = False
            try:
                if isinstance(index, Literal) and isinstance(index.value, (int, float)) and int(index.value) < 0:
                    idx_is_negative_literal = True
            except (TypeError, ValueError):
                pass

            if idx_is_negative_literal:
                # arr[-n] -> len(arr) + (-n) + 2 = len(arr) - n + 2
                len_dest = self.ctx.new_temp(prefix="arr_len")
                len_call = CallInst(
                    dest=len_dest,
                    function=GlobalSymbol(name="len"),
                    arguments=[array_addr if isinstance(array_addr, (Register, Literal)) else Register(name=str(array_addr))]
                )
                if current_block:
                    current_block.instructions.append(len_call)

                add_dest = self.ctx.new_temp(prefix="idx_adj")
                idx_operand_arr = index if isinstance(index, (Register, Literal)) else Literal(value=int(str(index)))
                add_inst = ArithmeticInst(
                    dest=add_dest,
                    opcode="add",
                    operand1=len_call.dest,
                    operand2=idx_operand_arr  # negative value
                )
                if current_block:
                    current_block.instructions.append(add_inst)

                add2_dest = self.ctx.new_temp(prefix="idx_adj2")
                add2_inst = ArithmeticInst(
                    dest=add2_dest,
                    opcode="add",
                    operand1=add_dest,
                    operand2=Literal(value=2)
                )
                if current_block:
                    current_block.instructions.append(add2_inst)
                index = add2_dest
            else:
                header_offset = Literal(value=2)
                add_dest = self.ctx.new_temp(prefix="idx_adj")
                idx_operand_arr = index if isinstance(index, (Register, Literal)) else Literal(value=int(str(index)))
                add_inst = ArithmeticInst(
                    dest=add_dest,
                    opcode="add",
                    operand1=idx_operand_arr,
                    operand2=header_offset
                )
                if current_block:
                    current_block.instructions.append(add_inst)
                index = add_dest
        
        # Generate GEP to calculate address
        # For raw pointers (*int8): use I8 as element type (byte access)
        # For NoodleArray handles: use I64 as element type (i64 slots)
        if is_raw_pointer:
            # Try to determine pointee type from the variable type
            gep_source_type = PrimitiveTypeNode(PrimitiveType.I64)  # default i64
            try:
                from noodle_lang.parser_new import IdentifierNode, FieldAccessNode
                try:
                    from noodle_lang.parser_new import CastExpressionNode
                except ImportError:
                    CastExpressionNode = ()
                if isinstance(node.array, CastExpressionNode):
                    # internal-ref r8: cast pointee is de GEP element-type
                    _tt = self._convert_type(node.array.target_type)
                    if isinstance(_tt, PointerType):
                        _pt = _tt.pointee_type
                        if isinstance(_pt, (PrimitiveTypeNode, StructType)):
                            gep_source_type = _pt
                elif isinstance(node.array, IdentifierNode):
                    var_name = getattr(node.array, 'name', '')
                    if var_name in self.ctx.variables:
                        var_type = self.ctx.variables[var_name]
                        if isinstance(var_type, PointerType):
                            pointee = getattr(var_type, 'pointee_type', None)
                            if pointee and isinstance(pointee, PrimitiveTypeNode):
                                gep_source_type = pointee
                            elif pointee and hasattr(pointee, 'name'):
                                # Struct pointer (e.g., *SqlToken) — use struct as element type
                                gep_source_type = pointee
                    # SELFHOST-365: Also check _raw_type_annotations for function
                    # parameters typed as *int8/*i8 — these are not in ctx.variables
                    # but their type annotation IS tracked here.
                    raw_ta = self._raw_type_annotations.get(var_name, '')
                    if raw_ta in ('*int8', '*i8', '*char'):
                        gep_source_type = PrimitiveTypeNode(PrimitiveType.I8)
                # For field access like buf.data where buf is StringBuffer
                # The .data field is *int8, so byte access
                elif isinstance(node.array, FieldAccessNode):
                    field_name = getattr(node.array, 'field_name', '')
                    # BUGFIX: First try to look up the actual field type from the
                    # struct definition. Only fall back to the name heuristic if
                    # the struct type is unknown.
                    field_pt = self._lookup_field_pointee_type(node.array)
                    if field_pt:
                        gep_source_type = field_pt
                    elif field_name in ('source', 'text', 'buf', 'buffer', 'raw', 'bytes'):
                        # These field names are conventionally *int8 (char buffers)
                        gep_source_type = PrimitiveTypeNode(PrimitiveType.I8)
                    elif field_name == 'data':
                        # 'data' is ambiguous — could be *int64 (SqlRow.data) or *int8.
                        # Default to I64 (most common in NC structs). The byte-level
                        # case (StringBuffer.data) is handled by _lookup_field_pointee_type.
                        gep_source_type = PrimitiveTypeNode(PrimitiveType.I64)
            except (ImportError, AttributeError):
                pass
        else:
            gep_source_type = PrimitiveTypeNode(PrimitiveType.I64)
        
        gep_dest = self.ctx.new_temp(prefix="gep")
        gep = GEPInst(
            dest=gep_dest,
            base_ptr=array_addr,
            source_type=gep_source_type,
            indices=[index],
            bounds_check=(not is_raw_pointer)  # internal-ref: container-subscript
        )
        if current_block:
            current_block.instructions.append(gep)
        
        # Load the value at the calculated address
        load_dest = self.ctx.new_temp(prefix="load")
        load = LoadInst(
            dest=load_dest,
            address=MemoryRef(address=gep_dest)
        )
        if current_block:
            current_block.instructions.append(load)
        
        return load_dest
    
    # === Type Converters ===
    
    def _convert_type(self, type_str: Optional[str]) -> Optional[NIRType]:
        """Convert .nc type string to NIR type
        
        Returns None if no type annotation, allowing type inference to run.
        
        Supports:
        - Primitive types: i8, i16, i32, i64, f16, f32, f64, bool
        - Pointer types: *i32, *i64, *MyStruct
        - Struct types: MyStruct (registered in struct_registry)
        - Generic types: Option<T>, Array<T> (treated as i64 pointer for now)
        """
        if type_str is None:
            return PrimitiveTypeNode(PrimitiveType.I64)  # Default to i64
        
        type_str = type_str.strip()
        
        # Fase E: Handle array types: type[] (e.g., f64[], i32[], i64[])
        # Returns PointerType with the element type as pointee.
        if type_str.endswith('[]'):
            base_str = type_str[:-2].strip()
            base_type = self._convert_type(base_str)
            if base_type is None:
                base_type = PrimitiveTypeNode(PrimitiveType.I64)
            return PointerType(pointee_type=base_type)
        
        # Handle pointer types: *Type (recursively)
        if type_str.startswith('*'):
            pointee_str = type_str[1:].strip()
            pointee_type = self._convert_type(pointee_str)
            if pointee_type is None:
                pointee_type = PrimitiveTypeNode(PrimitiveType.I64)  # Default to i64
            # internal-ref: behoud PointerType. Eerdere WIP-collapse (return kale
            # StructType) maakte *MemoryBlock tot een by-VALUE type:
            # (a) flattened_field_index exp_andeerde pointer-velden van
            #     andere structs by-value (prev kreeg index 6 i.p.v. 3),
            #     terwijl de .ll struct-def 1 slot per veld emit;
            # (b) gen_alloc alloceerde value-buffers (alloca %S) voor
            #     pointer-variabelen.
            # Pointer = 1 slot (handle), ALTIJD. map_type en gen_alloc
            # lossen PointerType(pointee=StructType) correct op (%S*).
            return PointerType(pointee_type=pointee_type)
        
        # Check if it's a registered struct
        if self.struct_registry.has(type_str):
            return self.struct_registry.get(type_str)
        
        # Check for generic types (Option<T>, Array<T>, etc.)
        if '<' in type_str:
            # Vector type: vec<f32, 8> or vec<f64, 4>
            if type_str.startswith('vec<') and type_str.endswith('>'):
                inner = type_str[4:-1].strip()
                parts = [p.strip() for p in inner.split(',')]
                if len(parts) == 2:
                    elem_type = self._convert_type(parts[0])
                    if elem_type is None:
                        elem_type = PrimitiveTypeNode(PrimitiveType.F32)
                    try:
                        width = int(parts[1])
                    except ValueError:
                        width = 0  # DYNAMIC
                    from noodlecore.nir.ast import VectorType
                    return VectorType(element_type=elem_type, width=width)

            # Matrix type: mat<f32, 64, 64>
            if type_str.startswith('mat<') and type_str.endswith('>'):
                # For now, treat as pointer (matrix data lives in memory)
                return PrimitiveTypeNode(PrimitiveType.I64)

            # Other generic types: Option<T>, Array<T>, etc.
            # For now, treat as i64 (pointer)
            return PrimitiveTypeNode(PrimitiveType.I64)
        
        type_map = {
            'int': PrimitiveType.I64,
            'float': PrimitiveType.F64,
            'double': PrimitiveType.F64,  # Alias for f64
            'bool': PrimitiveType.BOOL,
            'string': PrimitiveType.I64,  # Pointer
            'void': PrimitiveType.VOID,   # CRITICAL: Return VOID type, not None
            'i8': PrimitiveType.I8,
            'i16': PrimitiveType.I16,
            'i32': PrimitiveType.I32,
            'i64': PrimitiveType.I64,
            'f16': PrimitiveType.F16,
            'f32': PrimitiveType.F32,
            'f64': PrimitiveType.F64,
            # internal-ref: NoodleCore long-form type names (used in .nc source)
            # These map to the same primitives so _convert_type("*int8") → PointerType(I8) works
            'int8': PrimitiveType.I8,
            'int16': PrimitiveType.I16,
            'int32': PrimitiveType.I32,
            'int64': PrimitiveType.I64,
            'float16': PrimitiveType.F16,
            'float32': PrimitiveType.F32,
            'float64': PrimitiveType.F64,
            'char': PrimitiveType.I8,
            'byte': PrimitiveType.I8,
        }
        
        prim = type_map.get(type_str.lower(), PrimitiveType.I64)
        return PrimitiveTypeNode(prim) if prim else None
    
    # === Import/Declaration Handlers (stub implementations) ===
    
    def _convert_import(self, node: Any) -> None:
        """Convert ImportStatementNode - inline import module"""
        # TICKET-252/253: Module import implementation
        # For now: Parse and inline the imported module
        
        if not hasattr(node, 'module') and not hasattr(node, 'path'):
            return None
        
        # Get module path
        module_path = getattr(node, 'module', None) or getattr(node, 'path', None)
        if not module_path:
            return None
        
        # Strip quotes if present
        if module_path.startswith('"') and module_path.endswith('"'):
            module_path = module_path[1:-1]
        
        # Try to find the module file
        import os
        from pathlib import Path
        
        # Search paths
        search_paths = [
            Path("stdlib_nc"),
            Path("src/stdlib_nc"),
            Path("."),
        ]
        
        module_file = None
        for search_path in search_paths:
            candidate = search_path / f"{module_path}.nc"
            if candidate.exists():
                module_file = candidate
                break
        
        if not module_file:
            # Module not found - skip silently (will fail at runtime if used)
            return None
        
        # Parse the module
        try:
            from noodle_lang.parser_new import parse
            module_source = module_file.read_text(encoding='utf-8')
            module_ast = parse(module_source)
            
            # Register structs from module
            if hasattr(module_ast, 'statements'):
                for stmt in module_ast.statements:
                    stmt_type = getattr(stmt, 'node_type', None) or type(stmt).__name__
                    if stmt_type in ('STRUCT_DEFINITION', 'StructDefinitionNode'):
                        # Register struct
                        struct_name = getattr(stmt, 'name', None)
                        if struct_name and hasattr(self, 'struct_registry'):
                            # Already registered in first pass, skip
                            pass
                    
                    # Convert function definitions from imported module
                    if stmt_type in ('FUNCTION_DEF', 'FunctionDefNode'):
                        func_name = getattr(stmt, 'name', None)
                        if func_name:
                            # Convert and add to module
                            self._convert_statement(stmt)
        except Exception as e:
            # Import failed - skip silently
            pass
        
        return None
    
    def _convert_foreign_import(self, node: Any) -> None:
        """Convert ForeignImportStatementNode - stub for now"""
        # Foreign imports (extern declarations) are handled elsewhere
        return None
    
    def _convert_struct_def(self, node: Any) -> None:
        """Convert StructDefinitionNode - already registered in first pass"""
        # Structs are registered in _register_structs, no additional code needed
        return None
    
    def _convert_extern_fn(self, node: Any) -> None:
        """Convert ExternFnDeclarationNode - register external function"""
        # Extract function info
        name = node.name if hasattr(node, 'name') else ''
        return_type = node.return_type if hasattr(node, 'return_type') else 'void'
        
        # Extract parameter types
        params = []
        if hasattr(node, 'parameters'):
            for param in node.parameters:
                param_type = getattr(param, 'param_type', 'i64') or 'i64'
                params.append(param_type)
        
        # Register in module (we need access to the module)
        # For now, store in context for later retrieval
        if not hasattr(self.ctx, 'extern_functions'):
            self.ctx.extern_functions = []
        self.ctx.extern_functions.append({
            'name': name,
            'params': params,
            'return_type': return_type,
            # internal-ref (internal-ref): is_variadic doorsluizen naar de
            # C-generator zodat `extern fn f(a: T, ...)` ook als variadic
            # gedeclareerd wordt (was alleen een naam-lijstje in nc_to_c).
            'is_variadic': bool(getattr(node, 'is_variadic', False)),
        })
        
        return None
    
    def _convert_extern_struct(self, node: Any) -> None:
        """Convert ExternStructDeclarationNode - register external struct type"""
        name = node.name if hasattr(node, 'name') else ''
        # Register as a struct type in the context
        if not hasattr(self.ctx, 'extern_structs'):
            self.ctx.extern_structs = []
        fields = node.fields if hasattr(node, 'fields') else []
        self.ctx.extern_structs.append({
            'name': name,
            'fields': fields
        })
        return None
    
    def _convert_extern_call_delegate(self, node: Any) -> Any:
        """Convert ExternCallDelegateNode - generate call to external function
        
        extern "function_name" inside a fn body means: call the external function
        with the current function's parameters and return its result.
        """
        callee = node.callee if hasattr(node, 'callee') else ''
        
        # Get current function parameters to pass through
        args = []
        if hasattr(self, '_current_params'):
            for param_name in self._current_params:
                args.append(Register(name=param_name))
        
        # Generate a call to the external function
        dest = self.ctx.new_temp()
        call_inst = CallInst(
            dest=dest,
            function=GlobalSymbol(name=callee),
            arguments=args
        )
        
        current_block = self._get_current_block()
        if current_block:
            current_block.instructions.append(call_inst)
        
        return dest
    
    def _convert_enum_def(self, node: Any) -> None:
        """Convert EnumDefinitionNode - stub for now"""
        # Enum definitions don't generate code in the current implementation
        return None
    
    # ------------------------------------------------------------------
    # internal-ref (F4): relative references achter NC_RELPTR=1
    # ------------------------------------------------------------------

    def _relptr_enabled(self) -> bool:
        import os
        return os.environ.get("NC_RELPTR", "0") == "1"

    def _rel_fields_registry(self) -> dict:
        """struct_naam -> {veldnaam -> brengt niets bij} - alleen aanwezigheid
        telt (veld is een rel-offset-veld). Leeg bij vlag UIT."""
        if not self._relptr_enabled():
            return {}
        if getattr(self, '_rel_fields_cache', None) is None:
            self._rel_fields_cache = {}
        return self._rel_fields_cache

    # ------------------------------------------------------------------
    # internal-ref (F1): variable-sized enums achter NC_ENUM_PACK=1
    # ------------------------------------------------------------------
    
    def _enum_pack_enabled(self) -> bool:
        import os
        return os.environ.get("NC_ENUM_PACK", "0") == "1"
    
    def _enum_pack_registry(self) -> dict:
        """enum_naam -> {variant_naam -> tag(int)} alléén voor payload-enums,
        alléén bij NC_ENUM_PACK=1. Lege dict bij vlag UIT (geen enkele
        codegen-wijziging)."""
        if not self._enum_pack_enabled():
            return {}
        if getattr(self, '_enum_pack_cache', None) is None:
            self._enum_pack_cache = {}
        return self._enum_pack_cache
    
    def _register_enum_pack(self, program_ast: Any) -> None:
        """First pass: verzamel payload-enums (varianten mét payload_types)
        in het pack-registry. Tag = variant-index (gelijk aan enum_registry),
        zodat bestaande Type::Variant-lookups dezelfde waarde zien."""
        if not self._enum_pack_enabled():
            return
        reg = self._enum_pack_registry()
        for statement in program_ast.statements:
            if not hasattr(statement, 'variants') or not hasattr(statement, 'name'):
                continue
            payload_variants = {}
            has_payload = False
            for idx, variant in enumerate(statement.variants):
                if not hasattr(variant, 'name'):
                    continue
                payload = getattr(variant, 'payload_types', None)
                if payload is not None:
                    has_payload = True
                payload_variants[variant.name] = idx
            if has_payload:
                reg[statement.name] = payload_variants
    
    def _convert_enum_pack_construct(self, enum_name: str, variant_name: str,
                                     tag: int, arguments) -> Any:
        """EnumName::Variant(args) bij NC_ENUM_PACK=1:
        tagged box [tag, payload...] met eigen maat (1+argc)*8 — de variant
        betaalt alleen wat hij is (F1/Goose A4), niet de max-vorm.
        internal-ref: de box komt via een noodle_alloc-CALL, niet via AllocInst —
        AllocInsts hoist de C-generator naar functie-start, waardoor een
        construct in een loop EEN gedeelde box geeft (aliasing: alle slots
        wijzen naar dezelfde 3 boxen — bewezen in de A/B-meting). Een call
        alloceert per executie een verse box. Raw bytes (alloc_bytes-stijl):
        géén +2 GEP-header, GEP-index hieronder is absoluut."""
        current_block = self._get_current_block()
        dest = self.ctx.new_temp(prefix=f"{enum_name.lower()}_{variant_name.lower()}")
        size = (1 + len(arguments)) * 8
        call_inst = CallInst(
            dest=dest,
            function=GlobalSymbol(name="noodle_alloc"),
            arguments=[Literal(value=size)]
        )
        if current_block:
            current_block.instructions.append(call_inst)
        # slot 0 = tag
        gep_tag = self.ctx.new_temp(prefix="ep_tag")
        gep0 = GEPInst(dest=gep_tag, base_ptr=dest,
                       source_type=PrimitiveTypeNode(primitive=PrimitiveType.I64),
                       indices=[Literal(value=0)])
        store_tag = StoreInst(address=MemoryRef(address=gep_tag), value=Literal(value=tag))
        if current_block:
            current_block.instructions.append(gep0)
            current_block.instructions.append(store_tag)
        # slot 1.. = payload
        for i, arg in enumerate(arguments):
            value = self._convert_expression(arg)
            if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
                if current_block:
                    current_block.instructions.append(value)
                value = value.dest
            gep_i = self.ctx.new_temp(prefix="ep_arg")
            gepn = GEPInst(dest=gep_i, base_ptr=dest,
                           source_type=PrimitiveTypeNode(primitive=PrimitiveType.I64),
                           indices=[Literal(value=1 + i)])
            store_i = StoreInst(address=MemoryRef(address=gep_i),
                                value=value if isinstance(value, NIROperand) else Literal(value=value))
            if current_block:
                current_block.instructions.append(gepn)
                current_block.instructions.append(store_i)
        return dest
    
    def _prescan_impl_methods(self, program_ast: Any) -> None:
        """Pre-scan all impl blocks and trait impls to register method names before body conversion.
        
        This ensures that method dispatch can resolve e.g. current.is_alpha() -> string_is_alpha
        even if the impl string block appears later in source order than the code that calls it.
        Also registers trait impl methods with TypeName$TraitName$method_name mangling.
        """
        if not hasattr(self.ctx, 'impl_methods'):
            self.ctx.impl_methods = {}
        
        for stmt in program_ast.statements:
            stmt_type = type(stmt).__name__
            if stmt_type == 'ImplBlockNode':
                target_name = getattr(stmt, 'target', None) or getattr(stmt, 'target_name', None)
                methods = getattr(stmt, 'methods', [])
                for method in methods:
                    method_name = getattr(method, 'name', None)
                    if target_name and method_name:
                        if method_name not in self.ctx.impl_methods:
                            self.ctx.impl_methods[method_name] = []
                        if target_name not in self.ctx.impl_methods[method_name]:
                            self.ctx.impl_methods[method_name].append(target_name)
            elif stmt_type == 'TraitImplNode':
                # Register trait impl methods: impl TraitName for TypeName { fn method(...) }
                trait_name = getattr(stmt, 'trait_name', None)
                target_name = getattr(stmt, 'target_type', None)
                methods = getattr(stmt, 'methods', [])
                # Register with mangled name TypeName$TraitName$method_name
                for method in methods:
                    method_name = getattr(method, 'name', None)
                    if target_name and method_name:
                        mangled = f"{target_name}__{trait_name}__{method_name}"
                        if mangled not in self.ctx.impl_methods:
                            self.ctx.impl_methods[mangled] = [target_name]
                        # Also register under plain method name for reverse lookup
                        if method_name not in self.ctx.impl_methods:
                            self.ctx.impl_methods[method_name] = []
                        if target_name not in self.ctx.impl_methods[method_name]:
                            self.ctx.impl_methods[method_name].append(target_name)
    
    def _check_call_arity(self, func_name: str, node: Any) -> None:
        """internal-ref: compile-fout bij call-arity-mismatch t.o.v. de signatuur.
        
        Gebruikt de _prescan_fn_arities-tabel. Raise SyntaxError (zelfde
        kanaal als internal-ref pub(crate)-handhaving) met fn-naam, call-regel,
        verwachte en gegeven arity — cli.py vangt hem als
        '[ERROR] Compilation error: ...' met exit 1.
        """
        info = getattr(self, '_fn_arity_info', {}).get(func_name)
        if info is None:
            return
        n_given = len(getattr(node, 'arguments', []) or [])
        loc = getattr(node, 'location', None) or getattr(
            getattr(node, 'callee', None), 'location', None)
        call_line = getattr(loc, 'line', 0) or 0
        # NOO-3455: overload-op-arity. nc_to_c mangle't gelijknamige definities
        # naar <naam>__<nparams> (file.nc copy/2 + memory.nc copy/3 in
        # jit_compiler.nc via use + auto-link) en lost een call op arity op.
        # De check hier liep achter (alléén de EERSTE definitie) en wees een
        # correcte call naar de andere overloading af. Een call is geldig als
        # ÉÉN van de definities haar arity-dekking heeft.
        _defs = info if isinstance(info, list) else [info]
        for n_params, n_required, def_line in _defs:
            if n_required <= n_given <= n_params:
                return
        n_params, n_required, def_line = _defs[0]
        if len(_defs) > 1:
            _alt = ', '.join(f'{r}..{p} (line {l})' for p, r, l in _defs[1:])
            raise SyntaxError(
                f"internal-ref: arity-mismatch: function '{func_name}' expects "
                f"{n_required}..{n_params} argument(s) (defined at line {def_line}) "
                f"or one of: {_alt}, "
                f"got {n_given} (call at line {call_line})"
            )
        if n_given < n_required or n_given > n_params:
            raise SyntaxError(
                f"internal-ref: arity-mismatch: function '{func_name}' expects "
                f"{n_required}..{n_params} argument(s) (defined at line {def_line}), "
                f"got {n_given} (call at line {call_line})"
            )
    
    def _prescan_fn_arities(self, program_ast: Any) -> None:
        """internal-ref: verzamel arity-info van alle functie-signaturen vóór de
        body-conversie.
        
        Registreert per (mangled) naam: lijst van (param_count, n_required, locatie).
        n_required = params zonder default_value (default is momenteel een
        gereserveerd veld in de parser, maar als het ooit gevuld wordt is de
        check nu al correct: under-arity tot n_required is legaal).
        NOO-3455: meerdere definities met verschillende arity zijn overloading
        (nc_to_c: <naam>__<nparams>); alle varianten worden geregistreerd.
        """
        def _reg(fn_node: Any) -> None:
            name = getattr(fn_node, 'name', None)
            if not name:
                return
            params = getattr(fn_node, 'parameters', None) or []
            n_params = len(params)
            n_required = sum(
                1 for _p in params
                if getattr(_p, 'default_value', None) is None
            )
            loc = getattr(fn_node, 'location', None)
            line = getattr(loc, 'line', 0) or 0
            _lst = self._fn_arity_info.setdefault(name, [])
            if isinstance(_lst, tuple):
                _lst = self._fn_arity_info[name] = [_lst]
            if not any(p == n_params and r == n_required for p, r, _l in _lst):
                _lst.append((n_params, n_required, line))
        
        for stmt in program_ast.statements:
            stmt_type = type(stmt).__name__
            if stmt_type in ('FunctionDefinitionNode', 'FUNCTION_DEFINITION'):
                _reg(stmt)
            elif stmt_type == 'ExternFnDeclarationNode':
                # internal-ref (internal-ref): variadic extern-fns (format/print-klasse)
                # mogen geen arity-plafond krijgen: registreer als onbegrensd
                # (n_params heel groot) zodat calls met extra args niet falen.
                _ename = getattr(stmt, 'name', None)
                if _ename and _ename not in self._fn_arity_info:
                    _eloc = getattr(stmt, 'location', None)
                    self._fn_arity_info[_ename] = (
                        10**6, 0, getattr(_eloc, 'line', 0) or 0)
            elif stmt_type == 'ImplBlockNode':
                for method in getattr(stmt, 'methods', []) or []:
                    # zelfde mangling als _convert_function_def
                    _target = getattr(stmt, 'target', None) or getattr(stmt, 'target_name', None)
                    _mname = getattr(method, 'name', None)
                    if _target and _mname:
                        _mangled = f"{_target}_{_mname}"
                        if _mangled not in self._fn_arity_info:
                            params = getattr(method, 'parameters', None) or []
                            n_req = sum(
                                1 for _p in params
                                if getattr(_p, 'default_value', None) is None
                            )
                            loc = getattr(method, 'location', None)
                            self._fn_arity_info[_mangled] = (
                                len(params), n_req, getattr(loc, 'line', 0) or 0)
            elif stmt_type == 'TraitImplNode':
                _tname = getattr(stmt, 'trait_name', None)
                _target = getattr(stmt, 'target_type', None)
                for method in getattr(stmt, 'methods', []) or []:
                    _mname = getattr(method, 'name', None)
                    if _target and _tname and _mname:
                        _mangled = f"{_target}__{_tname}__{_mname}"
                        if _mangled not in self._fn_arity_info:
                            params = getattr(method, 'parameters', None) or []
                            n_req = sum(
                                1 for _p in params
                                if getattr(_p, 'default_value', None) is None
                            )
                            loc = getattr(method, 'location', None)
                            self._fn_arity_info[_mangled] = (
                                len(params), n_req, getattr(loc, 'line', 0) or 0)
    
    def _convert_impl_block(self, node: Any) -> None:
        """Convert ImplBlockNode: iterate methods, each has impl_target set"""
        target_name = getattr(node, 'target', None) or getattr(node, 'target_name', None)
        methods = getattr(node, 'methods', [])
        
        # Register methods for reverse method dispatch lookup
        # (pre-scan may have already registered them, so skip duplicates)
        if target_name and not hasattr(self.ctx, 'impl_methods'):
            self.ctx.impl_methods = {}
        for method in methods:
            method_name = getattr(method, 'name', None)
            if target_name and method_name:
                if method_name not in self.ctx.impl_methods:
                    self.ctx.impl_methods[method_name] = []
                if target_name not in self.ctx.impl_methods[method_name]:
                    self.ctx.impl_methods[method_name].append(target_name)
        
        for method in methods:
            # impl_target is already set on each FunctionDefinitionNode by the parser
            self._convert_function_def(method)
        return None

    def _convert_class_def(self, node: Any) -> None:
        """Convert ClassDefinitionNode - stub for now"""
        # Class definitions are not yet supported
        return None
    
    def _convert_trait_definition(self, node: Any) -> None:
        """Convert TraitDefinitionNode - register trait metadata for type checking.
        
        Stores trait definition in trait_registry so that trait impls can be validated
        and trait bounds on generic params can be checked during compilation.
        Trait definitions themselves generate no NIR/LLVM code - they are purely compile-time.
        """
        trait_name = getattr(node, 'name', None)
        methods = getattr(node, 'methods', [])
        
        if not trait_name:
            return None
        
        # Extract method signatures
        method_sigs = []
        for m in methods:
            m_name = getattr(m, 'name', None)
            m_params = getattr(m, 'params', [])
            m_return = getattr(m, 'return_type', None)
            m_has_body = getattr(m, 'has_body', False)
            m_body = getattr(m, 'body', None)
            if m_name:
                method_sigs.append({
                    'name': m_name,
                    'params': m_params,
                    'return_type': m_return,
                    'has_body': m_has_body,
                    'body': m_body,
                })
        
        self.trait_registry[trait_name] = {
            'methods': method_sigs,
            'impls': {},  # type_name -> True (populated by _convert_trait_impl)
        }
        
        # Create TraitDef NIR object for the module
        from noodlecore.nir.ast import TraitDef, TraitMethod
        nir_methods = []
        for ms in method_sigs:
            nir_methods.append(TraitMethod(
                name=ms['name'],
                params=ms.get('params', []),
                return_type=ms.get('return_type'),
                has_default=ms.get('has_body', False),
            ))
        trait_def = TraitDef(name=trait_name, methods=nir_methods)
        self.trait_defs_list.append(trait_def)
        
        # If any method has a default body, generate it as a function
        # that trait impls can fall back to (Phase 2 feature - stub for now)
        return None
    
    def _convert_trait_impl(self, node: Any) -> None:
        """Convert TraitImplNode: impl TraitName for TypeName { fn method(...) { ... } }
        
        For Phase 1 (static dispatch), each method is converted as a regular function
        with name mangling: TypeName$TraitName$method_name
        
        This follows the same pattern as _convert_impl_block but with trait-qualified naming.
        """
        trait_name = getattr(node, 'trait_name', None)
        target_type = getattr(node, 'target_type', None)
        methods = getattr(node, 'methods', [])
        
        if not trait_name or not target_type:
            return None
        
        # Register this impl in the trait registry
        if trait_name in self.trait_registry:
            self.trait_registry[trait_name]['impls'][target_type] = True
        
        # Register methods for reverse method dispatch lookup
        if not hasattr(self.ctx, 'impl_methods'):
            self.ctx.impl_methods = {}
        for method in methods:
            method_name = getattr(method, 'name', None)
            if method_name:
                mangled = f"{target_type}__{trait_name}__{method_name}"
                if mangled not in self.ctx.impl_methods:
                    self.ctx.impl_methods[mangled] = [target_type]
                if method_name not in self.ctx.impl_methods:
                    self.ctx.impl_methods[method_name] = []
                if target_type not in self.ctx.impl_methods[method_name]:
                    self.ctx.impl_methods[method_name].append(target_type)
        
        # Convert each method with trait-qualified impl_target
        # Build method_map for TraitImplInfo
        method_map = {}
        for method in methods:
            method_name = getattr(method, 'name', None)
            if not method_name:
                continue
            
            mangled = f"{target_type}__{trait_name}__{method_name}"
            method_map[method_name] = mangled
            
            # Set impl_target with trait-qualified name for proper mangling
            # The function will be named: TypeName$TraitName$method_name
            # We set impl_target to target_type so 'self' param resolves correctly,
            # but we also set trait_name so the name mangling includes it.
            method.impl_target = target_type
            method.trait_name = trait_name  # Custom attribute for name mangling
            
            self._convert_function_def(method)
        
        # Create TraitImplInfo NIR object for the module
        from noodlecore.nir.ast import TraitImplInfo
        trait_impl_info = TraitImplInfo(
            trait_name=trait_name,
            target_type=target_type,
            method_map=method_map,
        )
        self.trait_impls_list.append(trait_impl_info)
        
        return None
    
    # === Literal Handlers ===
    
    def _convert_none_literal(self, node: Any) -> Literal:
        """Convert NoneLiteralNode to Literal(0) for null value"""
        return Literal(value=0)
    
    def _convert_array_literal(self, node: Any) -> Any:
        """Convert ArrayLiteralNode to runtime allocation + element stores
        
        Array memory layout: [length, capacity, elem0, elem1, ...]
        Length at index 0, capacity at index 1, elements start at index 2.
        """
        # Get array elements
        elements = node.elements if hasattr(node, 'elements') else []
        num_elements = len(elements)

        # Allocate array with header: malloc((2 + num_elements) * 8)
        # Even empty arrays need a valid allocation with header [0, 0]
        element_size = 8
        
        # Create allocation
        # In NoodleCore's memory model, arrays are i64 handles
        # Use PrimitiveTypeNode(I64) so LLVM generator uses i64 (not i64*)
        dest = self.ctx.new_temp(prefix="arr")
        alloc_type = PrimitiveTypeNode(primitive=PrimitiveType.I64)
        # Arrays need extra space: header (length, capacity) + elements
        # Total: (2 + num_elements) * 8 bytes
        total_alloc = (2 + num_elements) * element_size
        alloc = AllocInst(dest=dest, size=Literal(value=total_alloc), alloc_type=alloc_type)
        
        # Track variable type
        self.ctx.variables[dest.name] = alloc_type
        
        # Emit allocation
        current_block = self._get_current_block()
        if current_block:
            current_block.instructions.append(alloc)
        
        # Store header: length at index 0
        gep_len = self.ctx.new_temp(prefix="gep")
        gep = GEPInst(
            dest=gep_len,
            base_ptr=dest,
            source_type=PrimitiveType.I64,
            indices=[Literal(value=0)]
        )
        if current_block:
            current_block.instructions.append(gep)
        store_len = StoreInst(
            address=MemoryRef(address=gep_len),
            value=Literal(value=num_elements)
        )
        if current_block:
            current_block.instructions.append(store_len)
        
        # Store header: capacity at index 1
        gep_cap = self.ctx.new_temp(prefix="gep")
        gep = GEPInst(
            dest=gep_cap,
            base_ptr=dest,
            source_type=PrimitiveType.I64,
            indices=[Literal(value=1)]
        )
        if current_block:
            current_block.instructions.append(gep)
        store_cap = StoreInst(
            address=MemoryRef(address=gep_cap),
            value=Literal(value=num_elements)
        )
        if current_block:
            current_block.instructions.append(store_cap)
        
        # Store each element (elements start at index 2, after header)
        for i, elem in enumerate(elements):
            # Convert element
            value = self._convert_expression(elem)
            if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
                if current_block:
                    current_block.instructions.append(value)
                value = value.dest
            
            # GEP to get element address at index (i + 2)
            gep_dest = self.ctx.new_temp(prefix="gep")
            gep = GEPInst(
                dest=gep_dest,
                base_ptr=dest,
                source_type=PrimitiveType.I64,
                indices=[Literal(value=i + 2)]
            )
            if current_block:
                current_block.instructions.append(gep)
            
            # Store element
            store = StoreInst(
                address=MemoryRef(address=gep_dest),
                value=value if isinstance(value, NIROperand) else Literal(value=value)
            )
            if current_block:
                current_block.instructions.append(store)
        
        return dest
    
    def _convert_object_literal(self, node: Any) -> Literal:
        """Convert ObjectLiteralNode - return pointer for now"""
        # Object literals need runtime allocation
        # For now, return null pointer
        return Literal(value=0)
    
    def _convert_struct_instantiation(self, node: Any) -> Any:
        """Convert StructInstantiationNode to allocation + field stores"""
        # Get struct type from registry
        struct_name = node.struct_name if hasattr(node, 'struct_name') else None
        if struct_name and self.struct_registry.has(struct_name):
            struct_type = self.struct_registry.get(struct_name)
            
            # Allocate memory for the struct
            num_fields = struct_type.flattened_field_count() if hasattr(struct_type, 'flattened_field_count') else (len(struct_type.fields) if hasattr(struct_type, 'fields') and struct_type.fields else 1)
            dest = self.ctx.new_temp(prefix=struct_name.lower())
            alloc = AllocInst(dest=dest, size=Literal(value=num_fields * 8), alloc_type=struct_type)
            
            # Track the variable type
            self.ctx.variables[dest.name] = struct_type
            
            # Emit allocation
            current_block = self._get_current_block()
            if current_block:
                current_block.instructions.append(alloc)
            
            # Initialize fields
            # Parser uses 'field_values' for StructInstantiationNode
            field_dict = None
            if hasattr(node, 'field_values') and node.field_values:
                field_dict = node.field_values
            elif hasattr(node, 'fields') and node.fields:
                field_dict = node.fields
            
            if field_dict:
                for field_name, field_value in field_dict.items():
                    # internal-ref fase-2: priv-veld initialisatie-check (cross-file
                    # constructie met private velden = inkapseling doorbreken).
                    self._check_field_privacy(struct_type, field_name, node, access_kind="instantiation")
                    # Convert field value
                    value = self._convert_expression(field_value)
                    if isinstance(value, (ArithmeticInst, ICmpInst, CallInst)):
                        if current_block:
                            current_block.instructions.append(value)
                        value = value.dest
                    
                    # Get field index
                    field_idx = struct_type.flattened_field_index(field_name)
                    if field_idx is not None:
                        # Generate GEP to get field address
                        gep_dest = self.ctx.new_temp(prefix="gep")
                        gep = GEPInst(
                            dest=gep_dest,
                            base_ptr=dest,
                            source_type=struct_type,
                            indices=[Literal(value=0), Literal(value=field_idx)]
                        )
                        if current_block:
                            current_block.instructions.append(gep)
                        
                        # Store value to field
                        # internal-ref (F4): rel-veld host-vorm = rauwe pointer
                        # (Goose par.11: "loading yields an ordinary T&");
                        # offset-vorm alleen in de pack-image.
                        store = StoreInst(address=MemoryRef(address=gep_dest), value=value)
                        if current_block:
                            current_block.instructions.append(store)
            
            # Return MemoryRef to the allocated struct
            return MemoryRef(address=dest)
        
        # Fallback
        return Literal(value=0)
    
    def _convert_infer_expr(self, node: Any) -> Literal:
        """Convert InferExpressionNode - stub for AI inference"""
        # AI inference not yet implemented
        return Literal(value=0)
    
    def _convert_train_expr(self, node: Any) -> Literal:
        """Convert TrainExpressionNode - stub for AI training"""
        # AI training not yet implemented
        return Literal(value=0)
