# -*- coding: utf-8 -*-
"""
LLVM IR Generator - Converts NIR to LLVM IR

This module transforms NIR (Noodle Intermediate Representation) into
LLVM IR for compilation to native code.

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from dataclasses import dataclass, field
from typing import Optional
import re
from .ast import (
    NIRModule,
    BasicBlock,
    NIRType,
    PrimitiveType,
    PrimitiveTypeNode,
    PointerType,
    TensorType,
    FunctionType,
    SIMDType,
    StructType,
    NIROperand,
    Register,
    GlobalSymbol,
    Literal,
    MemoryRef,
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
    SelectInst,
    TensorNewInst,
    TensorMatmulInst,
    TensorReluInst,
    AttentionScaledDotInst,
    AttentionMultiHeadInst,
    NormLayerInst,
    NormBatchInst,
    ActivationInst,
    SIMDLoadInst,
    SIMDStoreInst,
    SIMDArithmeticInst,
    SIMDFMAInst,
    SIMDSqrtInst,
    SIMDMinMaxInst,
    SIMDCompareInst,
    SIMDReduceInst,
    SIMDSwizzleInst,
    SIMDBroadcastInst,
    SIMDExtractInst,
    SIMDInsertInst,
    SIMDMaskedLoadInst,
    SIMDMaskedStoreInst,
    SIMDBlendInst,
    SIMDGatherInst,
    SIMDScatterInst,
)


class LLVMTypeMapper:
    """Maps NIR types to LLVM IR types"""

    PRIMITIVE_MAP = {
        PrimitiveType.I8: "i8",
        PrimitiveType.I16: "i16",
        PrimitiveType.I32: "i32",
        PrimitiveType.I64: "i64",
        PrimitiveType.F16: "half",
        PrimitiveType.F32: "float",
        PrimitiveType.F64: "double",
        PrimitiveType.BOOL: "i1",
        PrimitiveType.VOID: "void",
    }

    # String to LLVM type mapping (for when we receive strings from parser)
    STRING_TYPE_MAP = {
        "i8": "i8",
        "i16": "i16",
        "i32": "i32",
        "i64": "i64",
        "f16": "half",
        "f32": "float",
        "f64": "double",
        "bool": "i1",
        "void": "void",
        "tensor": "float*",  # Default tensor type
        "str": "i8*",  # String type - C char pointer for compatibility
        "string": "i8*",  # Alternative name for string type
    }

    @classmethod
    def map_type(cls, nir_type) -> str:
        """Convert NIR type to LLVM IR type string"""
        # Handle string types (from parser)
        if isinstance(nir_type, str):
            # Handle empty string - default fallback
            if not nir_type:
                return "i64"
            
            # Handle pointer types
            if nir_type.startswith("*"):
                base = nir_type[1:]
                # internal-ref: *void heeft geen pointee — void* is illegaal in
                # getypeerde LLVM IR (geen geheugen-object). NC-ABI: byte-
                # pointer (i8*), zelfde als str/char*. Voor struct-pointers
                # (via PointerType-objecten) blijft map_type('%Name') %Name*.
                if base == "void":
                    return "i8*"
                base_llvm = cls.STRING_TYPE_MAP.get(base, "i64")
                return f"{base_llvm}*"
            
            # Check for known struct types (uppercase or CamelCase)
            if nir_type[0].isupper() and nir_type not in cls.STRING_TYPE_MAP:
                return f"%{nir_type}*"

            return cls.STRING_TYPE_MAP.get(nir_type, "i64")

        # Handle NIRType objects (from AST)
        # IMPORTANT: Check StructType BEFORE PrimitiveTypeNode (both have 'name' attr)
        if isinstance(nir_type, StructType):
            # Struct types are passed by pointer
            return f"%{nir_type.name}*"

        if isinstance(nir_type, PointerType):
            # internal-ref: *void pointee — void* is illegaal; i8* (NC byte-ABI).
            if isinstance(nir_type.pointee_type, PrimitiveTypeNode) \
                    and getattr(nir_type.pointee_type, 'primitive', None) == PrimitiveType.VOID:
                return "i8*"
            # internal-ref: PointerType(pointee=StructType) is EEN pointer naar
            # de struct (%Name*), geen dubbele. map_type(StructType) geeft
            # van zichzelf al "%Name*" (structs gaan by-pointer), dus de
            # generieke tak hieronder zou "%Name**" maken — kollaps hier.
            if isinstance(nir_type.pointee_type, StructType):
                return f"%{nir_type.pointee_type.name}*"
            # Pointer types - get the pointee type and add *
            pointee = cls.map_type(nir_type.pointee_type)
            return f"{pointee}*"

        if isinstance(nir_type, PrimitiveTypeNode):
            return cls.PRIMITIVE_MAP.get(nir_type.primitive, "i64")

        # Handle parser's PrimitiveType dataclass (has 'name' attribute but not PrimitiveTypeNode)
        if hasattr(nir_type, 'name') and isinstance(nir_type.name, str) and not isinstance(nir_type, NIRType):
            return cls.STRING_TYPE_MAP.get(nir_type.name, "i64")

        elif isinstance(nir_type, SIMDType):
            # SIMD vector types
            return cls.map_simd_type(nir_type)

        elif isinstance(nir_type, TensorType):
            # Tensors represented as pointers to memory
            element = cls.map_type(nir_type.element_type)
            # Calculate total size if dimensions are concrete
            total_size = 1
            dynamic = False
            for dim in nir_type.dimensions:
                if dim == "?" or isinstance(dim, str):
                    dynamic = True
                    break
                total_size *= dim

            if dynamic:
                # Dynamic tensor: use pointer with metadata
                return f"{element}*"
            else:
                # Static tensor: array type
                return f"[{total_size} x {element}]*"

        elif isinstance(nir_type, FunctionType):
            # Function pointer type
            params = ", ".join(cls.map_type(p) for p in nir_type.param_types)
            ret = cls.map_type(nir_type.return_type) if nir_type.return_type else "void"
            return f"{ret} ({params})*"

        return "i64"  # Default fallback

    @classmethod
    def map_simd_type(cls, simd_type: SIMDType) -> str:
        """Convert SIMDType to LLVM vector type string"""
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
        elem = elem_map.get(simd_type.element_type, "float")
        return f"<{simd_type.width.value} x {elem}>"

    @classmethod
    def get_element_type(cls, nir_type: NIRType) -> str:
        """Get element type for tensor operations"""
        if isinstance(nir_type, TensorType):
            return cls.map_type(nir_type.element_type)
        return cls.map_type(nir_type)

    @classmethod
    def get_type_size(cls, llvm_type: str) -> int:
        """Get size in bytes for LLVM type"""
        size_map = {
            "i1": 1,
            "i8": 1,
            "i16": 2,
            "i32": 4,
            "i64": 8,
            "half": 2,
            "float": 4,
            "double": 8,
        }
        base_type = llvm_type.rstrip("*").split(" x ")[-1].rstrip("]")
        return size_map.get(base_type, 8)


class LLVMNameMangler:
    """Generates valid LLVM IR names from NIR identifiers"""

    def __init__(self):
        self.counter: dict[str, int] = {}
        self.used_names: set[str] = set()
        self.name_mapping: dict[str, str] = {}  # Track original -> mangled mapping

    def mangle(self, name: str, prefix: str = "") -> str:
        """Create valid LLVM identifier"""
        # Check if already mangled
        if name in self.name_mapping:
            return self.name_mapping[name]

        # LLVM registers start with %
        base = name[1:] if name.startswith("%") else name

        # Sanitize: replace invalid chars
        sanitized = "".join(c if c.isalnum() or c == "_" else "_" for c in base)

        # internal-ref r4: 'entry' is gereserveerd als block-label van de
        # function prologue. Een local %entry collideert daarmee
        # (block-address value) -> "multiple definition of local value
        # named 'entry'". Hernoem naar entry_var.
        if sanitized == "entry":
            sanitized = "entry_var"

        # Ensure uniqueness
        if sanitized in self.used_names:
            count = self.counter.get(sanitized, 1) + 1
            self.counter[sanitized] = count
            sanitized = f"{sanitized}.{count}"

        self.used_names.add(sanitized)
        result = f"%{prefix}{sanitized}" if prefix else f"%{sanitized}"
        self.name_mapping[name] = result
        return result

    def reset(self):
        """Reset for new function"""
        self.counter.clear()
        self.used_names.clear()
        self.name_mapping.clear()


def sanitize_llvm_fn_name(name: str) -> str:
    """internal-ref (trace-klasse): LLVM-namen mogen alleen [A-Za-z0-9$._].
    Generieke NC-fn-namen zoals ``inspect<T>`` zijn illegaal in een
    ``define``/``@ref`` ("expected '(' in function argument list").
    Manglen naar een veilige naam; aanroep-kant gebruikt dezelfde
    mapping zodat define en call blijven matchen.
    """
    import re as _re_fn
    if _re_fn.fullmatch(r"[A-Za-z$._][A-Za-z0-9$._-]*", name or ""):
        return name
    import zlib as _zlib_fn
    mangled = _re_fn.sub(r"[^A-Za-z0-9$._-]", "_", name or "")
    # crc32-suffix maakt de mapping injectief én deterministisch
    return f"{mangled}.{_zlib_fn.crc32(name.encode('utf-8')) & 0xFFFFFF:x}"


@dataclass
class LLVMFunction:
    """Represents an LLVM IR function"""

    name: str
    return_type: str
    parameters: list[str]
    blocks: list[str] = field(default_factory=list)
    declarations: set[str] = field(default_factory=set)
    inline_attr: str = ""  # "", "alwaysinline", or "noinline"

    def add_block(self, block_code: str):
        self.blocks.append(block_code)

    def add_declaration(self, decl: str):
        self.declarations.add(decl)

    def to_string(self) -> str:
        params = ", ".join(self.parameters)
        attr = f" {self.inline_attr}" if getattr(self, 'inline_attr', '') else ""
        # LLVM IR: "define i64 @name(params) alwaysinline {"
        header = f"define {self.return_type} @{self.name}({params}){attr} {{\n"

        body = "\n".join(self.blocks)
        footer = "\n}"

        return header + body + footer


class LLVMIRGenerator:
    """Main LLVM IR generator from NIR"""

    # internal-ref/internal-ref: nc_math_* — bit-georiënteerde double-wiskunde.
    # Runtime-ABI: args EN return zijn i64 RAW DOUBLE BITS (zie
    # _nc_math_pow_impl in nc_runtime_min.c: memcpy(&out,&r,8)).
    _NC_MATH_LLVM = ('nc_math_pow', 'nc_math_sqrt', 'nc_math_sin',
                     'nc_math_cos', 'nc_math_tan', 'nc_math_log',
                     'nc_math_log10', 'nc_math_exp', 'nc_math_floor',
                     'nc_math_ceil', 'nc_math_round', 'nc_math_abs',
                     'nc_math_asin', 'nc_math_acos', 'nc_math_atan',
                     'nc_math_atan2', 'nc_math_min', 'nc_math_max')

    # internal-ref: runtime-callees die RAW DOUBLE BITS in een i64 retourneren
    # (int_to_float-familie: nc_runtime_min.c:2271 memcpy(&out,&d,8);
    # nc_math_*: bitcast in de inline-impl hieronder). Het call-dest is een
    # ECHT double-register (bitcast direct na de call, zoals het bewezen
    # internal-ref cross-backend pad) — anders doet de internal-ref store-coercie
    # sitofp op de BITS: 7.0-bits 0x401C... -> 4.6e18 (P14: fptosi-overloop
    # -> i64-min; P22: 4.63674e+18 i.p.v. 100).
    _RAW_F64_BITS_RET = frozenset(
        {'int_to_float', 'nc_int_to_float', '__builtin_int_to_float',
         # internal-ref: to_float retourneert raw double-bits (internal-ref
         # inline-IR: sitofp + bitcast naar i64). Zonder deze registratie
         # deed de fmul/fadd-coercie sitofp op de BITS (4.6e18 i.p.v. de
         # waarde) — build_2dlut schreef INT64_MIN-rommel in de lut
         # (turboquant mixed exit 219, repro t12.nc).
         'to_float'}
    ) | frozenset(_NC_MATH_LLVM)

    # internal-ref: runtime-callees waarvan de PARAMS i64 raw-double-bits zijn
    # (dus double-args bitcasten, niet fptosi/sitofp). int_to_float zelf
    # hoort hier NIET bij: die neemt een int-WAARDE (i64 7) en geeft bits
    # terug. __builtin_float_to_int/nc_float_to_int: bits in, waarde uit.
    _RAW_F64_BITS_ARGS = frozenset(
        {'nc_float_to_int', '__builtin_float_to_int', '__nc_format_f64',
         'nc_float_to_string'}
    ) | frozenset(_NC_MATH_LLVM)

    def __init__(self):
        self.type_mapper = LLVMTypeMapper()
        self.name_mangler = LLVMNameMangler()
        self.string_constants: dict[str, str] = {}
        self.string_counter = 0
        self.declared_functions: set[str] = set()
        self.temp_counter = 0
        self.var_types: dict[str, str] = {}  # Track variable types
        self.mangled_names: dict[str, str] = {}  # Track already-mangled names for consistency
        self.function_return_types: dict[str, str] = {}  # Track function return types for calls
        self.function_signatures: dict[str, dict] = {}  # Track full function signatures {name: {params: [], return: str}}
        self._module_global_names: set[str] = set()  # internal-ref: module-globals (@name)
        self._emitted_function_defs: dict = {}  # internal-ref r7: dup-fn first-wins
        self._slot_content_types: dict = {}  # internal-ref r7d: slot-content na store

    @staticmethod
    def _value_type(ptr_type: str) -> str:
        """Strip trailing * from a pointer type to get the value type.
        e.g. '%Point*' -> '%Point', 'i64*' -> 'i64'.
        Used for load/return/call where we need the value, not the pointer."""
        # internal-ref: i8* mag NIET naar i8 gestript worden (ret i8 0 = byte).
        # Alleen struct-by-pointer-returns (%S*) hebben value-semantiek nodig.
        if ptr_type.startswith('%') and ptr_type.endswith('*') and not ptr_type.endswith('**'):
            return ptr_type[:-1]
        return ptr_type

    def generate(self, module: NIRModule, inline_profiles: Optional[dict] = None,
                 cross_backend_funcs: Optional[dict] = None) -> str:
        """Generate complete LLVM IR module from NIR module.

        Args:
            module: NIR module to compile.
            inline_profiles: Optional dict from inlining_pass.analyze_inlining().
                             If provided, emits alwaysinline/noinline attributes.
            cross_backend_funcs (internal-ref): mapping {func_name: n_params} van
                functies uit dezelfde module die de C-backend compileert.
                De C-transpiler declareert die als int64_t f(int64_t, ...) —
                dus float (double) argumenten moeten als i64 raw bits worden
                doorgegeven (bitcast double->i64), anders mismatcht de ABI:
                double gaat in een vector-register, callee leest general-
                purpose register (bewijs: hal_mm mixed gaf som=0 i.p.v.
                524288). Idem voor return: i64 raw bits.
        """
        # internal-ref: cross-backend ABI-info vasthouden voor gen_call
        self._cross_backend_funcs = dict(cross_backend_funcs or {})
        # internal-ref mixed-mode: return-type info van cross-backend callees.
        # cross_backend_funcs waarden zijn {n_params} of {(n_params, ret)}.
        # Voor float-returns (double/float/half): de C-callee declareert
        # alles als int64_t, dus het resultaat komt als i64 RAW BITS
        # terug — gen_call markeert het dest-register dan als raw-bits
        # (bitcast i64->double bij later float-gebruik, niet sitofp).
        self._cross_backend_rets: dict = {}
        for _n, _v in self._cross_backend_funcs.items():
            if isinstance(_v, tuple) and len(_v) == 2:
                self._cross_backend_rets[_n] = _v[1]
        # internal-ref r17: functie-lijst voor _max_gep_field_index (struct-def
        # padding bij naam-conflicten) — moet vóór de struct-defs staan.
        self._scan_functions = module.functions
        # internal-ref: struct-lijst voor het sizeof-intercept in gen_call
        # (compile-time size in plaats van undefined @sizeof call).
        self._module_structs = list(getattr(module, 'structs', None) or [])
        self._sizeof_struct_cache: dict = {}
        for _st in self._module_structs:
            try:
                self._sizeof_struct_cache[_st.name] = \
                    8 * len(self._flatten_struct_field_types(_st))
            except Exception:
                pass
        output_parts = []

        # Module header
        output_parts.append("; Generated LLVM IR from NIR")
        output_parts.append("; Noodle Language Compiler")
        output_parts.append("")

        # Generate struct definitions
        if hasattr(module, 'structs') and module.structs:
            output_parts.append("; Struct Definitions")
            for struct in module.structs:
                struct_def = self.generate_struct_definition(struct)
                output_parts.append(struct_def)
            output_parts.append("")
        # internal-ref r10: field-0-type registry — extractvalue {T} %v, 0 levert
        # het DECLARED type van veld 0 (i1 bij Mutex, double bij simd-vecs),
        # niet altijd i64. Coercie na extractie (zext/fptosi) heeft dit nodig.
        self._struct_field0_types: dict = {}
        for struct in getattr(module, 'structs', None) or []:
            try:
                _fts = self._flatten_struct_field_types(struct)
                self._struct_field0_types[struct.name] = _fts[0] if _fts else "i64"
            except Exception:
                self._struct_field0_types[struct.name] = "i64"

        def _field0_to_i64(val: str, struct_ty: str) -> tuple:
            """Coerce een extractvalue-resultaat (field 0) naar i64.
            Retourneert (value_string, extra_lines)."""
            t = struct_ty.lstrip('%')
            f0 = self._struct_field0_types.get(t, "i64")
            if f0 == "i64":
                return val, []
            h = f"%nc_f0c{self.temp_counter}"
            self.temp_counter += 1
            if f0 in ("half", "float", "double"):
                return h, [f"{h} = fptosi {f0} {val} to i64"]
            if f0 == "i1":
                return h, [f"{h} = zext i1 {val} to i64"]
            if f0.endswith('*'):
                return h, [f"{h} = ptrtoint {f0} {val} to i64"]
            # i8/i16/i32 e.d.
            return h, [f"{h} = zext {f0} {val} to i64"]
        self._field0_to_i64 = _field0_to_i64
        
        # internal-ref: module-globals. global_variables: echte LLVM globals
        # (i64 slots); global_constants: compile-time ints — de body load't
        # ze als MemoryRef, dus we emit-ten ook die als initialized globals
        # zodat elke load i64, i64* @NAME kan doen. (C-backend gebruikt
        # _nc_init_globals constructor; hier doen we het direct in de
        # initializer — geen runtime-init nodig voor constanten.)
        global_defs: list[str] = []
        gvars = getattr(module, 'global_variables', None) or {}
        gconsts = getattr(module, 'global_constants', None) or {}
        if gvars or gconsts:
            output_parts.append("; Global Variables")
            # internal-ref r5: LLVM identifiers mogen alleen [A-Za-z0-9._-] —
            # enum-varianten als "(" of ")" krijgen een mangled naam.
            # Alle referenties (loads/stores/GEPs) mappen via dezelfde
            # _module_global_mangle-tabel.
            import re as _re_g
            self._module_global_mangle = {}
            def _mg(n):
                if not _re_g.match(r'^[A-Za-z0-9._]+$', n or ''):
                    if n not in self._module_global_mangle:
                        self._module_global_mangle[n] = f".g{len(self._module_global_mangle)}"
                    return self._module_global_mangle[n]
                return n
            self._module_global_names = set(gvars.keys()) | set(gconsts.keys())
            # internal-ref gap 2c: non-pub module-globals krijgen internal
            # linkage. Include-expansie + de multi-module-route (user-module
            # trekt runtime-definities mee voor extern-resolutie) dupliceert
            # globale namen (@SWEEP, @ASSIGNMENT, @OLD_TO_YOUNG, ...) over
            # aparte .ll-bestanden — clang-link: "duplicate symbol". NC-
            # semantiek (internal-ref): alleen pub/crate_exports bezit het externe
            # symbool; alles overige krijgt internal (per-module kopie —
            # waarden identiek, zelfde bron).
            _pub_globals = getattr(module, 'crate_exports', None) or set()
            def _glink(n):
                return '' if n in _pub_globals else 'internal '
            # NOO-3860: gconsts (compile-time waarden) winnen van gvars
            # (init 0) bij dezelfde naam — anders redefinition van
            # @TYPE_BOOL e.a. Emit gconsts eerst, gvars alleen als
            # de naam nog niet als constante is gedefinieerd.
            for gname, gval in gconsts.items():
                v = gval if isinstance(gval, int) else 0
                global_defs.append(f"@{_mg(gname)} = global i64 {v}")
            for gname, gval in gvars.items():
                if gname in gconsts:
                    continue
                glink = _glink(gname)
                gname = _mg(gname)
                # (type_str, value, type_node) — str-globals zijn i64-handles
                ty = gval[0] if isinstance(gval, tuple) else 'i64'
                val = gval[1] if isinstance(gval, tuple) else gval
                if ty == 'str':
                    global_defs.append(f"@{gname} = global i64 0")
                else:
                    v = val if isinstance(val, int) else 0
                    global_defs.append(f"@{gname} = global i64 {v}")
            output_parts.extend(global_defs)
            output_parts.append("")

        # internal-ref r4: namen van NC-bron extern-fns — runtime-decl- en
        # fallback-decl-paden moeten deze skippen (dubbele declare =
        # "invalid redefinition of function").
        self._module_extern_names: set[str] = set()
        # internal-ref (klasse D): lokaal gedefinieerde fn-namen — een NC-fn kan
        # elders in hetzelfde bestand NOG een `extern fn <zelfde-naam>`
        # dragen (noodledb_sql_executor: fn ndb_str_concat_nc + extern fn
        # ndb_str_concat_nc in ndb653_row_frag). De extern-declare (all-i64)
        # botst met de eigen define (i8*-params): "invalid redefinition of
        # function". De eigen define wint; declare alleen namen die NIET
        # lokaal gedefinieerd zijn.
        _local_fn_names: set[str] = set()
        if hasattr(module, 'functions') and module.functions:
            for _f in module.functions:
                _fn = getattr(_f, 'name', None) or getattr(getattr(_f, 'signature', None), 'name', None)
                if _fn:
                    _local_fn_names.add(_fn)
        # Generate external function declarations from NIRModule.extern_functions
        if hasattr(module, 'extern_functions') and module.extern_functions:
            output_parts.append("; External Function Declarations")
            # internal-ref r15: include-expansie (genest gui/fw gebruik) dupliceert
            # extern-declares — LLVM staat
            # maar één declare per naam toe. Dedup op naam, eerste wint.
            _seen_extern: set[str] = set()
            for extern in module.extern_functions:
                name = extern.get('name', 'unknown')
                if name in _seen_extern:
                    continue
                if name in _local_fn_names:
                    # internal-ref: eigen define — geen declare (wint altijd).
                    continue
                _seen_extern.add(name)
                self._module_extern_names.add(name)
                ret_type = self._map_extern_type(extern.get('return_type', 'void'))
                params = extern.get('params', [])
                param_types = [self._map_extern_type(p) for p in params]
                param_str = ', '.join(param_types) if param_types else ''
                decl = f"declare {ret_type} @{name}({param_str})"
                output_parts.append(decl)
            output_parts.append("")

        # internal-ref: SIGNATURE PRE-PASS. function_signatures werd pas bij
        # definitie-emissie gevuld (generate_function), dus elke call VÓÓR
        # de callee-definitie in de module (forward call, bijv.
        # ndb_warmup_churn -> ndb_api_fetchall_batch in noodledb_sql_api.nc)
        # resolv'de zonder signature naar het generieke i64-pad: de &var
        # out-param werd als geladen WAARDE (0) i.p.v. adres doorgegeven en
        # de callee store'te naar adres 0 -> SEGV (bewezen: crash
        # ndb_api_fetchall_batch +275, 20okt). Pre-pass vult signatures voor
        # ALLE functies vóór emissie; generate_function overschrijft ze
        # idempotent met dezelfde waarden (zelfde regels).
        for _fn in module.functions:
            try:
                _params = getattr(_fn, "parameters", None) \
                    or getattr(_fn, "params", []) or []
                _ptypes = []
                for _p in _params:
                    _pty = getattr(_p, "type", None)
                    if _pty is None and isinstance(_p, tuple) \
                            and len(_p) == 2:
                        _pty = _p[1]
                    if _pty is None:
                        _llvm_ty = "i64"
                    else:
                        _llvm_ty = self.type_mapper.map_type(_pty)
                    _ptypes.append(_llvm_ty)
                if getattr(_fn, "return_type", None):
                    _mapped = self.type_mapper.map_type(_fn.return_type)
                    if isinstance(_fn.return_type, PointerType):
                        _ret = _mapped
                    else:
                        _ret = self._value_type(_mapped)
                else:
                    _has_ret = False
                    for _blk in _fn.blocks:
                        for _inst in _blk.instructions:
                            if isinstance(_inst, ReturnInst) \
                                    and _inst.value:
                                _has_ret = True
                                break
                        if _has_ret:
                            break
                    _ret = "i64" if _has_ret else "void"
                self.function_signatures[_fn.name] = {
                    "params": _ptypes, "return": _ret}
                self.function_return_types[_fn.name] = _ret
            except Exception:
                # Pre-pass is een verbetering, nooit een blokkade: bij
                # onverwachte vormen valt de emissie terug op oud gedrag.
                continue

        # Generate each function
        for func in module.functions:
            self.name_mangler.reset()
            func_ir = self.generate_function(func)
            # internal-ref: NC-fn met libc-kwalificerende naam. memory.nc
            # definieert een eigen free() (speelgoed-allocator: leest een
            # MemoryBlock-header op ptr-16 en next/prev uit GEBRUIKERS-
            # data op offset 0/8). Onder de kale naam @free verdringt de
            # define op link-tijd de libc-free voor de HELE exe: alle
            # C-code (ndb_fast_stubs pools, malloc/calloc-fallbacks,
            # __builtin_* helpers) krijgt dan de speelgoed-semantiek —
            # tn[0]=12345 -> free leest next=0x3039 -> write [next+0x78]
            # -> SEGV op 0x30b1 (bewezen rep5a crash-report + disassembly,
            # 19okt). Zelfde klasse als C-backend RENAME_MAP
            # ('free': 'noodle_free'): hernoem hier naar <name>.ncmem met
            # interne linkage zodat NC-callers (set/tensor-free helpers)
            # de speelgoed-semantiek behouden (alloc+16-header ↔ free-16)
            # en libc-free weer vrijkomt voor C. NB: alleen bij echte
            # lokale defines; extern-declares van libc-fns (malloc e.d.
            # uit C-helpers) moeten NIET aangeraakt worden.
            _ncm_renamed = False
            if func.name in ('free', 'malloc', 'calloc', 'realloc'):
                _ncm = f"{func.name}.ncmem"
                import re as _re1410
                func_ir = _re1410.sub(
                    r'@' + _re1410.escape(func.name) + r'(?![\w.])',
                    f'@{_ncm}', func_ir)
                # internal linkage: define-regel begint altijd met "define "
                func_ir = func_ir.replace(
                    f'define ', f'define internal ', 1)
                if not hasattr(self, '_ncmem_collisions'):
                    self._ncmem_collisions = set()
                self._ncmem_collisions.add(func.name)
                _ncm_renamed = True
                output_parts.append(
                    f"; internal-ref: libc-name collision {func.name} -> {_ncm} (internal)")
            # Apply inlining attribute if profiles are provided
            if inline_profiles and func.name in inline_profiles:
                from noodlecore.nir.inlining_pass import get_inline_attribute
                attr = get_inline_attribute(inline_profiles[func.name])
                if attr:
                    # Insert attr after params, before opening brace
                    # "define i64 @name(...)" → "define i64 @name(...) alwaysinline {"
                    import re as _re
                    func_ir = _re.sub(
                        r'(\))\s*\{',
                        rf'\1 {attr} {{',
                        func_ir,
                        count=1
                    )
            # internal-ref fase 2 (17 aug): mixed-mode C->LLVM float ABI. De
            # C-transpiler declareert ALLE cross-backend calls als
            # int64_t f(int64_t, ...) — NC ABI: floats als i64 raw bits.
            # Een LLVM-functie met float-return/params MISMATCHT die
            # (xmm0 vs rax / vector- vs GP-registers). De c85ab713-fix
            # dekte alleen LLVM->C; deze dekt C->LLVM: rename de echte
            # functie naar <name>.ncf en emit een i64-entry-wrapper die
            # args bitcast en de return naar raw bits. int64-functies
            # (het gewone geval) krijgen geen wrapper (zero overhead).
            # Bewijs: hal_saxpy mixed gaf 5.06e-321 i.p.v. 7168 — sumf32
            # (define float @sumf32) returnede via xmm0, main las rax.
            if (self._cross_backend_funcs and func.name not in
                    self._cross_backend_funcs):
                wrapper = self._float_abi_wrapper(func_ir, func)
                if wrapper:
                    # Rename ALLE referenties naar de oude naam (define-
                    # header + call-sites in deze en eerdere functies)
                    # naar de inner-naam. De wrapper zelf komt DAARNA
                    # in output_parts en wordt dus niet meer geraakt.
                    import re as _re2
                    func_ir = _re2.sub(
                        r'@' + _re2.escape(func.name) + r'\b',
                        f'@{func.name}.ncf', func_ir)
                    for k in range(len(output_parts)):
                        if isinstance(output_parts[k], str):
                            output_parts[k] = _re2.sub(
                                r'@' + _re2.escape(func.name) + r'\b',
                                f'@{func.name}.ncf', output_parts[k])
                    output_parts.append(wrapper)
                    output_parts.append("")
            # internal-ref r7: dubbele functie-definities (forall-loops genereren
            # per instantie een gelijknamige fn; match/closure helpers).
            # LLVM: meerdere `define` van @naam = "invalid redefinition".
            # Strategie: first-wins — de eerste definitie blijft @naam,
            # duplicaten krijgen suffix .dupN en alle call-sites ná de
            # eerste definitie verwijzen naar het duplicaat.
            # NB: (?![\w.]) i.p.v. \b — anders matcht @new ook binnen
            # @new.dup1 en stapelen suffixen (new.dup11.dup10...).
            _fn_key = func.name
            # internal-ref r8: hulp — herschrijf @fn-referenties in eerdere
            # output ALLEEN op call-regels. Define/declare-regels en global-
            # defs (@x = global/constant) mogen NOOIT mee-gerenamed worden:
            # dat maakte twee keer @new.dup1 (define van het 1e exemplaar
            # meegerekend) en @value.fn = global + define @value.fn
            # (redefinition, 6 stdlib-modules).
            def _rewrite_calls_only(parts, _pat, _repl):
                import re as _rel
                for k in range(len(parts)):
                    if not isinstance(parts[k], str):
                        continue
                    lines = parts[k].split('\n')
                    for li in range(len(lines)):
                        s = lines[li].strip()
                        if s.startswith('define ') or s.startswith('declare '):
                            continue
                        if s.startswith('@') and ' = ' in s:
                            continue  # global/constant definitie
                        lines[li] = _rel.sub(_pat, _repl, lines[li])
                    parts[k] = '\n'.join(lines)
            # internal-ref r7b: module-global vs functie-collision (@value global
            # + @value fn): rename fn -> <name>.fn en rewrite call-sites.
            if _fn_key in self._module_global_names:
                _new_name = f"{_fn_key}.fn"
                import re as _re4
                func_ir = _re4.sub(r'@' + _re4.escape(_fn_key) + r'(?![\w.])',
                                   f'@{_new_name}', func_ir)
                _rewrite_calls_only(output_parts,
                                    r'@' + _re4.escape(_fn_key) + r'(?![\w.])',
                                    f'@{_new_name}')
                self._emitted_function_defs[_fn_key + '#globalcollide'] = _new_name
                output_parts.append(f"; internal-ref r7b: fn/global name collision {_fn_key} -> {_new_name}")
            elif _fn_key in self._emitted_function_defs:
                _n = self._emitted_function_defs.get(_fn_key + '#count', 0) + 1
                self._emitted_function_defs[_fn_key + '#count'] = _n
                # NOO-3860: ncmem-hernoeming gebeurde al vóór de dup-check;
                # het duplicaat draagt dan al .ncmem, dus suffix daarop
                # (anders tweede define @free.ncmem = redefinition).
                _eff = f"{_fn_key}.ncmem" if _ncm_renamed else _fn_key
                _new_name = f"{_eff}.dup{_n}"
                import re as _re3
                func_ir = _re3.sub(r'@' + _re3.escape(_eff) + r'(?![\w.])',
                                   f'@{_new_name}', func_ir)
                # call-sites in reeds ge-emitte functies herschrijven naar
                # het duplicaat (laatste definitie wint voor latere code)
                _rewrite_calls_only(output_parts,
                                    r'@' + _re3.escape(_eff) + r'(?![\w.])',
                                    f'@{_new_name}')
                output_parts.append(f"; internal-ref r7: duplicate function renamed {_fn_key} -> {_new_name}")
            else:
                self._emitted_function_defs[_fn_key] = True
            output_parts.append(func_ir)
            output_parts.append("")

        # Add string constants
        if self.string_constants:
            output_parts.append("; String Constants")
            for string, global_name in self.string_constants.items():
                escaped = self.escape_string(string)
                # internal-ref: byte-lengte = originele string + NUL. De escaped
                # tekst (\0A e.d.) is per-char ge-escaped en 2-4x langer —
                # len(escaped)+1 gaf "[4 x i8] c\"\0A\00\"" (mismatch -> clang
                # "constant expression type mismatch").
                # internal-ref: UTF-8 — tel BYTES (len(s.encode('utf-8'))),
                # geen codepoints: 'check' = 5 bytes, geen 1.
                n_bytes = len(string.encode("utf-8")) + 1
                output_parts.append(
                    f'{global_name} = private constant [{n_bytes} x i8] c"{escaped}\\00"'
                )
            output_parts.append("")

        # Add NC runtime function declarations (alloc, get8, set8, etc.)
        # These are functions that LLVM IR calls but are defined in nc_runtime_min.c
        nc_runtime_decls = {
            "alloc": ("i64", ["i64"]),
            "noodle_alloc": ("i64", ["i64"]),  # internal-ref: bytes + zero-init
            "free": ("void", ["i64"]),
            "free_mem": ("void", ["i64"]),
            "get": ("i64", ["i64", "i64"]),
            "set": ("void", ["i64", "i64", "i64"]),
            "get8": ("i64", ["i64", "i64"]),
            "set8": ("i64", ["i64", "i64", "i64"]),
            "get64": ("i64", ["i64", "i64"]),
            "set64": ("void", ["i64", "i64", "i64"]),
            "getf32": ("float", ["i64", "i64"]),
            "setf32": ("void", ["i64", "i64", "float"]),
            "getf64": ("double", ["i64", "i64"]),
            "setf64": ("void", ["i64", "i64", "double"]),
            "vec_dot": ("i64", ["i64", "i64", "i64"]),
            # internal-ref: float-conversie runtime — nc_runtime_min.c definieert
            # nc_int_to_float/nc_float_to_int (C-backend rename-map gebruikt
            # die namen); hier alias-defines emitten onder de NIR-naam.
            "int_to_float": ("i64", ["i64"]),
            "float_to_int": ("i64", ["double"]),
            "nc_int_to_float": ("i64", ["i64"]),
            "nc_float_to_int": ("i64", ["i64"]),
            "nc_print_int": ("void", ["i64"]),
            "nc_print_str": ("void", ["i64"]),
            "print_float": ("void", ["double"]),  # internal-ref: libnoodle_rt.so print_float(double)
            "print": ("void", ["i64"]),
            "print_str": ("void", ["i64"]),
            "print_int": ("void", ["i64"]),
            "print_nl": ("void", []),
            # String runtime functions (defined in nc_runtime_min.c)
            "__nc_string_concat": ("i64", ["i64", "i64"]),
            "string_concat": ("i64", ["i64", "i64"]),
            "__nc_string_equals": ("i64", ["i64", "i64"]),
            "string_equals": ("i64", ["i64", "i64"]),
            "__nc_string_length": ("i64", ["i64"]),
            "length": ("i64", ["i64"]),
            "__nc_string_char_at": ("i64", ["i64", "i64"]),
            "char_at": ("i64", ["i64", "i64"]),
            "__nc_string_substring": ("i64", ["i64", "i64", "i64"]),
            "substring": ("i64", ["i64", "i64", "i64"]),
            "__nc_string_index_of": ("i64", ["i64", "i64"]),
            "index_of": ("i64", ["i64", "i64"]),
            "__nc_format_f64": ("i64", ["i64", "i64"]),  # internal-ref: nc_str(f64) redirect
            "__nc_datetimeserial": ("i64", ["i64", "i64", "i64", "i64", "i64", "i64"]),  # internal-ref
            "__nc_format_date": ("i64", ["i64", "i64"]),  # internal-ref: date-format runtime-helper
            # internal-ref: legacy Err-object emulatie (gedefinieerd in
            # nc_runtime_min.c — state + getters/setters/clear/raise)
            "__nc_err_number": ("i64", []),
            "__nc_err_number_set": ("void", ["i64"]),
            "__nc_err_description": ("i64", []),
            "__nc_err_description_set": ("void", ["i64"]),
            "__nc_err_source": ("i64", []),
            "__nc_err_source_set": ("void", ["i64"]),
            "__nc_err_clear": ("void", []),
            "__nc_err_raise": ("void", ["i64", "i64", "i64"]),
            "__nc_int_to_string": ("i64", ["i64"]),
            "to_string": ("i64", ["i64"]),
            "_nc_fcmp_i": ("i64", ["i64", "i64", "i64"]),
            # Python transpiler utility functions
            "__abs": ("i64", ["i64"]),
            "__min": ("i64", ["i64", "i64"]),
            "__max": ("i64", ["i64", "i64"]),
            "__pow": ("i64", ["i64", "i64"]),
            "__array_sum": ("i64", ["i64", "i64"]),
            "__array_any": ("i64", ["i64", "i64"]),
            "__array_all": ("i64", ["i64", "i64"]),
            "__array_sort": ("i64", ["i64", "i64"]),
            "string_repeat": ("i64", ["i64", "i64"]),
            "string_join": ("i64", ["i64", "i64", "i64"]),
            "string_upper": ("i64", ["i64"]),
            "string_lower": ("i64", ["i64"]),
            "string_trim": ("i64", ["i64"]),
            "string_starts_with": ("i64", ["i64", "i64"]),
            "string_ends_with": ("i64", ["i64", "i64"]),
            "string_contains": ("i64", ["i64", "i64"]),
        }
        # Collect all function names called in the generated IR
        called_funcs: set[str] = set()
        for part in output_parts:
            # Find call instructions: %x = call TYPE @name(...) or call TYPE @name(...)
            import re
            # internal-ref: sanitized namen bevatten '.' (crc-suffix)
            for m in re.finditer(r'call\s+\S+\s+@([\w.$-]+)', part):
                called_funcs.add(m.group(1))
        # Add declarations for any called runtime functions not defined in the module
        defined_funcs = {f.name for f in module.functions} if hasattr(module, 'functions') else set()
        # internal-ref: de define-emissie sanitizes fn-namen (inspect<T>) —
        # de call-scan hieronder ziet de sanitized naam. Vergelijk daarom
        # met de sanitized gedefinieerde namen ( injectief via crc-suffix).
        defined_funcs |= {sanitize_llvm_fn_name(n) for n in defined_funcs}
        # internal-ref (executor-klasse): ook de GE-EMITTE define-namen —
        # dup-hernoeming (internal-ref r7: fn.dup1) en global-collide-renames
        # (fn.fn) bestaan niet in module.functions; de fallback declare-
        # scan zag de call en declareerde @fn.dup1 opnieuw boven de
        # bestaande define -> "invalid redefinition of function".
        for part in output_parts:
            import re as _re5
            # internal-ref: veranker op regelstart (^, M-flag) — de oude regex
            # 'define\s+[^@]*@(\w+)' matchte ook midden in een regel:
            # "store i64 %t, i64* %rc_define\n ... call @print_str" bevat
            # de tekst 'define' (variabele rc_define) + alles-zonder-@
            # tot de eerstvolgende @ — de scan zag print_str/print_int
            # dan als lokaal gedefinieerd, de declare-emissie sloeg over
            # en de link faalde op 'use of undefined value @print_int'
            # (bewezen: nookvm_m1_demo builds iMac+Dell, 15nov).
            for m in _re5.finditer(r'^define\s+[^@]*@([\w.$-]+)', part,
                                   _re5.M):
                defined_funcs.add(m.group(1))
        runtime_added: list[str] = []
        for fname, (ret_type, param_types) in nc_runtime_decls.items():
            if fname in self._module_extern_names:
                continue  # internal-ref r4: al gedeclareerd via extern fn in NC-bron
            if fname in called_funcs and fname not in defined_funcs:
                param_str = ", ".join(param_types)
                decl = f"declare {ret_type} @{fname}({param_str})"
                self.declared_functions.add(decl)
                runtime_added.append(fname)

        # internal-ref: generieke fallback — elke gecalde @functie die noch
        # gedefinieerd noch gedeclareerd is krijgt een declare gebaseerd
        # op het call-site signature (ret + param types staan immers in
        # de call-instructie). Vooral __builtin_* shims uit nc_to_nir.
        declared_names: set[str] = set()
        for part in output_parts:
            import re as _re3
            for m in _re3.finditer(r'declare\s+\S+\s+@([\w.$-]+)', part):
                declared_names.add(m.group(1))
        declared_names |= set(runtime_added)
        import re as _re4
        for part in output_parts:
            for m in _re4.finditer(
                    r'call\s+(\S+)\s+@([\w.$-]+)\(([^)]*)\)', part):
                ret_t, fname, params_s = m.group(1), m.group(2), m.group(3)
                if (fname in defined_funcs or fname in declared_names
                        or fname in self._module_extern_names):
                    continue  # internal-ref r4
                ptypes = []
                for p in params_s.split(','):
                    p = p.strip()
                    if not p:
                        continue
                    ptypes.append(p.split()[0])
                decl = f"declare {ret_t} @{fname}({', '.join(ptypes)})"
                self.declared_functions.add(decl)
                declared_names.add(fname)

        # internal-ref: print_float bestaat niet in de mee-gelinkte runtime files
        # (nc_runtime_inline.ll/strings.c). Definieer hem hier met printf %g,
        # zelfde patroon als de C-backend (__nc_print_float_impl).
        if "print_float" in called_funcs and "print_float" not in defined_funcs:
            self.declared_functions.discard("declare void @print_float(double)")
            impl = (
                "; internal-ref: print_float implementatie (printf %g, zoals C-backend)\n"
                "declare i32 @printf(i8*, ...)\n"
                "@.nc_pf = private constant [4 x i8] c\"%g\\0A\\00\"\n"
                "define void @print_float(double %v) {\n"
                "  %pf = bitcast [4 x i8]* @.nc_pf to i8*\n"
                "  %r = call i32 (i8*, ...) @printf(i8* %pf, double %v)\n"
                "  ret void\n"
                "}"
            )
            output_parts.append(impl)
            runtime_added.append("print_float(impl)")

        # internal-ref: nc_math_* — bit-georiënteerde double-wiskunde; niet in
        # de .ll/strings.c runtimes (wel nc_runtime_min.c). Definieer pow
        # inline zodat de LLVM-backend geen nc_runtime_min.c hoeft te linken
        # (die print_str e.a. dupliceert). Semantiek identiek aan
        # _nc_math_pow_impl in nc_runtime_min.c.
        _NC_MATH_LLVM = ('nc_math_pow', 'nc_math_sqrt', 'nc_math_sin',
                         'nc_math_cos', 'nc_math_tan', 'nc_math_log',
                         'nc_math_log10', 'nc_math_exp', 'nc_math_floor',
                         'nc_math_ceil', 'nc_math_round', 'nc_math_abs',
                         'nc_math_asin', 'nc_math_acos', 'nc_math_atan',
                         'nc_math_atan2', 'nc_math_min', 'nc_math_max')
        _NC_MATH_LIBM = {
            'nc_math_pow': ('pow', 2), 'nc_math_sqrt': ('sqrt', 1),
            'nc_math_sin': ('sin', 1), 'nc_math_cos': ('cos', 1),
            'nc_math_tan': ('tan', 1), 'nc_math_log': ('log', 1),
            'nc_math_log10': ('log10', 1), 'nc_math_exp': ('exp', 1),
            'nc_math_floor': ('floor', 1), 'nc_math_ceil': ('ceil', 1),
            'nc_math_round': ('round', 1), 'nc_math_abs': ('fabs', 1),
            'nc_math_asin': ('asin', 1), 'nc_math_acos': ('acos', 1),
            'nc_math_atan': ('atan', 1), 'nc_math_atan2': ('atan2', 2),
            'nc_math_min': ('fmin', 2), 'nc_math_max': ('fmax', 2),
        }
        for _mf in _NC_MATH_LLVM:
            if _mf in called_funcs and _mf not in defined_funcs:
                # discard eventuele eerdere declare (runtime-tabel) — anders
                # "invalid redefinition" (declare i64 @nc_math_pow + define)
                _ret_ty = 'i64'
                _pt1 = f'declare {_ret_ty} @{_mf}(i64)'
                _pt2 = f'declare {_ret_ty} @{_mf}(i64, i64)'
                self.declared_functions.discard(_pt1)
                self.declared_functions.discard(_pt2)
                _libm, _n = _NC_MATH_LIBM[_mf]
                if _n == 1:
                    _args = "i64 %a"
                    _conv = "  %ad = bitcast i64 %a to double\n"
                    _call = "  %rd = call double @llvm.{LIB}(double %ad)\n"
                else:
                    _args = "i64 %a, i64 %b"
                    _conv = "  %ad = bitcast i64 %a to double\n  %bd = bitcast i64 %b to double\n"
                    _call = "  %rd = call double @llvm.{LIB}(double %ad, double %bd)\n"
                # round: llround-semantiek? nee — nc_runtime gebruikt round() libm
                _llintrinsic = {
                    'pow': 'pow', 'sqrt': 'sqrt', 'sin': 'sin', 'cos': 'cos',
                    'tan': 'tan', 'log': 'log', 'log10': 'log10', 'exp': 'exp',
                    'floor': 'floor', 'ceil': 'ceil', 'round': 'round',
                    'fabs': 'fabs', 'asin': 'asin', 'acos': 'acos',
                    'atan': 'atan', 'atan2': 'atan2', 'fmin': 'minnum',
                    'fmax': 'maxnum',
                }[_libm]
                _call = _call.replace("{LIB}", _llintrinsic)
                impl = (
                    f"; internal-ref: {_mf} implementatie (libm via LLVM intrinsic, zoals _nc_math_pow_impl)\n"
                    f"define i64 @{_mf}({_args}) {{\n"
                    + _conv
                    + _call
                    + "  %r = bitcast double %rd to i64\n"
                    "  ret i64 %r\n"
                    "}"
                )
                output_parts.append(impl)
                runtime_added.append(f"{_mf}(impl)")

        # internal-ref: __nc_format_f64 — nc_str(float) redirect. Niet in de
        # .ll/strings.c runtimes; definieer inline (zelfde semantiek als
        # nc_runtime_min.c: %g via leeg fmt, leading-zero-strip zoals
        # __nc_print_float_impl). i64-bits in → i64 char*-ptr uit.
        if "__nc_format_f64" in called_funcs and "__nc_format_f64" not in defined_funcs:
            self.declared_functions.discard("declare i64 @__nc_format_f64(i64, i64)")
            impl = (
                "; internal-ref: __nc_format_f64 implementatie (printf %g, zoals nc_runtime_min.c)\n"
                "declare i32 @sprintf(i8*, i8*, ...)\n"
                "declare i8* @malloc(i64)\n"
                "@.nc_fmt_f64 = private constant [3 x i8] c\"%g\\00\"\n"
                "define i64 @__nc_format_f64(i64 %bits, i64 %fmt) {\n"
                "  %v = bitcast i64 %bits to double\n"
                "  %pf = bitcast [4 x i8]* @.nc_fmt_f64 to i8*\n"
                "  %buf = call i8* @malloc(i64 32)\n"
                "  %r = call i32 (i8*, ...) @sprintf(i8* %buf, i8* %pf, double %v)\n"
                "  %p = ptrtoint i8* %buf to i64\n"
                "  ret i64 %p\n"
                "}"
            )
            output_parts.append(impl)
            runtime_added.append("__nc_format_f64(impl)")

        # internal-ref: float-conversie runtime ALIASES. NIR callt @int_to_float /
        # @float_to_int; nc_runtime_min.c definieert nc_int_to_float(i64) en
        # nc_float_to_int(i64 raw-bits). Definieer dunne wrappers onder de
        # NIR-naam (zelfde ABI: i64 in, i64 raw-bits uit) zodat linken lukt.
        if "int_to_float" in called_funcs and "int_to_float" not in defined_funcs:
            self.declared_functions.discard("declare i64 @int_to_float(i64)")
            output_parts.append(
                "declare i64 @nc_int_to_float(i64)\n"
                "define i64 @int_to_float(i64 %v) {\n"
                "  %r = call i64 @nc_int_to_float(i64 %v)\n"
                "  ret i64 %r\n"
                "}")
            runtime_added.append("int_to_float(alias)")
        if "float_to_int" in called_funcs and "float_to_int" not in defined_funcs:
            # call-sites geven double mee (getypeerd) — converteer naar raw
            # bits voor de nc_-runtime, conform C-backend ABI.
            output_parts.append(
                "declare i64 @nc_float_to_int(i64)\n"
                "define i64 @float_to_int(double %v) {\n"
                "  %b = bitcast double %v to i64\n"
                "  %r = call i64 @nc_float_to_int(i64 %b)\n"
                "  ret i64 %r\n"
                "}")
            self.declared_functions.discard(
                "declare i64 @float_to_int(double)")
            runtime_added.append("float_to_int(alias)")

        # internal-ref: to_float()/to_int() aliasen op dezelfde runtime. De
        # C-backend intercepteert deze namen naar _nc_to_float/_nc_to_int
        # (static inline), maar het LLVM-backend liet 'declare @to_float'
        # unresolved → 'Undefined symbols _to_float' bij de LLVM-fallback
        # van native-build. Zelfvoorzienende IR (sitofp/bitcast/fptosi),
        # want de LLVM-fallback linkt nc_runtime_inline.ll waar
        # nc_int_to_float/nc_float_to_int NIET in bestaan (internal-ref-aliases
        # hadden datzelfde gat voor int_to_float).
        if "to_float" in called_funcs and "to_float" not in defined_funcs:
            self.declared_functions.discard("declare i64 @to_float(i64)")
            output_parts.append(
                "define i64 @to_float(i64 %v) {\n"
                "  %d = sitofp i64 %v to double\n"
                "  %r = bitcast double %d to i64\n"
                "  ret i64 %r\n"
                "}")
            runtime_added.append("to_float(inline-ir)")
        if "to_int" in called_funcs and "to_int" not in defined_funcs:
            self.declared_functions.discard("declare i64 @to_int(i64)")
            output_parts.append(
                "define i64 @to_int(i64 %v) {\n"
                "  %d = bitcast i64 %v to double\n"
                "  %r = fptosi double %d to i64\n"
                "  ret i64 %r\n"
                "}")
            runtime_added.append("to_int(inline-ir)")

        # internal-ref (P11/P17): runtime-functies die de C-backend als static
        # inline in de gegenereerde header vouwt (nc_runtime_builtins.h /
        # nc_to_c len()-inline), bestaan NIET in de .ll+.strings runtime.
        # Definieer ze hier in-module met internal linkage (geen link-
        # conflicten), hergebruik @noodle_alloc (inline.ll, zero-init) en
        # @__nc_string_length (strings.c):
        #   len(addr)      — NC-array hdr[0] bij heap-ptr, anders strlen
        #   nc_strlen(s)   — s ? strlen(s) : 0
        #   __builtin_array_create_str(n, fill) — [len,cap,data+2]-layout
        #     (internal-ref canoniek, identiek aan nc_runtime_builtins.h)
        _noo132_shims = []
        _shim_ok = lambda f: (f in called_funcs and f not in defined_funcs
                              and f not in self._module_extern_names)
        if _shim_ok('len') or _shim_ok('nc_strlen'):
            self.declared_functions.add("declare i64 @__nc_string_length(i64)")
        if _shim_ok('len'):
            _noo132_shims.append(
                "define internal i64 @len(i64 %addr) {\n"
                "entry:\n"
                "  %isnull = icmp eq i64 %addr, 0\n"
                "  br i1 %isnull, label %z0, label %chk\n"
                "z0:\n"
                "  ret i64 0\n"
                "chk:\n"
                "  %heap = icmp uge i64 %addr, 4294967296\n"
                "  br i1 %heap, label %hdr, label %slbl\n"
                "hdr:\n"
                "  %hp = inttoptr i64 %addr to i64*\n"
                "  %lv = load i64, i64* %hp\n"
                "  %ca = getelementptr i64, i64* %hp, i64 1\n"
                "  %cv = load i64, i64* %ca\n"
                "  %ok1 = icmp sge i64 %lv, 0\n"
                "  %ok2 = icmp sge i64 %cv, %lv\n"
                "  %ok3 = icmp slt i64 %cv, 1000000\n"
                "  %ok12 = and i1 %ok1, %ok2\n"
                "  %ok = and i1 %ok12, %ok3\n"
                "  br i1 %ok, label %rl, label %slbl\n"
                "rl:\n"
                "  ret i64 %lv\n"
                "slbl:\n"
                "  %r = call i64 @__nc_string_length(i64 %addr)\n"
                "  ret i64 %r\n"
                "}")
            runtime_added.append("len(shim)")
        if _shim_ok('nc_strlen'):
            _noo132_shims.append(
                "define internal i64 @nc_strlen(i64 %s) {\n"
                "entry:\n"
                "  %r = call i64 @__nc_string_length(i64 %s)\n"
                "  ret i64 %r\n"
                "}")
            runtime_added.append("nc_strlen(shim)")
        if _shim_ok('__builtin_array_create_str'):
            self.declared_functions.add("declare i64 @noodle_alloc(i64)")
            # call-sites geven de fill als i8* (string-global) — herschrijf
            # DIE call-sites naar een .pts entry-wrapper (ptrtoint). i64-
            # callsites raken de i64-define direct. Alleen herschrijven wat
            # een i8* tweede argument heeft:
            import re as _re5
            for k in range(len(output_parts)):
                if not isinstance(output_parts[k], str):
                    continue
                output_parts[k] = _re5.sub(
                    r'@__builtin_array_create_str\((\s*[^,]+,\s*i8\* )',
                    r'@__builtin_array_create_str.pts(\1',
                    output_parts[k])
            _noo132_shims.append(
                "define internal i64 @__builtin_array_create_str.pts("
                "i64 %n, i8* %fillp) {\n"
                "  %fill = ptrtoint i8* %fillp to i64\n"
                "  %r = call i64 @__builtin_array_create_str(i64 %n, i64 %fill)\n"
                "  ret i64 %r\n"
                "}\n"
                "define internal i64 @__builtin_array_create_str("
                "i64 %n, i64 %fill) {\n"
                "entry:\n"
                "  %neg = icmp slt i64 %n, 0\n"
                "  %nc = select i1 %neg, i64 0, i64 %n\n"
                "  %small = icmp slt i64 %nc, 4\n"
                "  %cap = select i1 %small, i64 4, i64 %nc\n"
                "  %slots = add i64 %cap, 2\n"
                "  %bytes = mul i64 %slots, 8\n"
                "  %base = call i64 @noodle_alloc(i64 %bytes)\n"
                "  %hp = inttoptr i64 %base to i64*\n"
                "  store i64 %nc, i64* %hp\n"
                "  %ca = getelementptr i64, i64* %hp, i64 1\n"
                "  store i64 %cap, i64* %ca\n"
                "  br label %loop\n"
                "loop:\n"
                "  %i = phi i64 [ 0, %entry ], [ %inext, %body ]\n"
                "  %cont = icmp slt i64 %i, %nc\n"
                "  br i1 %cont, label %body, label %done\n"
                "body:\n"
                "  %d0 = getelementptr i64, i64* %hp, i64 2\n"
                "  %di = getelementptr i64, i64* %d0, i64 %i\n"
                "  store i64 %fill, i64* %di\n"
                "  %inext = add i64 %i, 1\n"
                "  br label %loop\n"
                "done:\n"
                "  ret i64 %base\n"
                "}")
            runtime_added.append("__builtin_array_create_str(shim)")
        if _noo132_shims:
            # Verwijder eventuele eerdere declares van deze namen —
            # declare + define vanzelfde naam = invalid module.
            _shim_names = {'len', 'nc_strlen', '__builtin_array_create_str'}
            self.declared_functions = {
                d for d in self.declared_functions
                if d.split('@')[1].split('(')[0] not in _shim_names}
            output_parts.append("; internal-ref P11/P17 runtime shims\n" +
                                "\n".join(_noo132_shims))

        # Add external declarations
        if self.declared_functions:
            output_parts.append("; External Declarations")
            # NOO-3860 r2: skip declares voor namen die al als define in
            # output_parts staan (turboquant: @to_int(i64) gedefinieerd,
            # @to_int(double) declare = invalid redefinition).
            _defined_names = set()
            for _part in output_parts:
                for _ln in str(_part).splitlines():
                    if _ln.startswith('define ') and '@' in _ln:
                        _defined_names.add(_ln.split('@')[1].split('(')[0])
            for decl in sorted(self.declared_functions):
                # NOO-3860: declare van een lokaal gedefinieerde fn
                # (bijv. @to_int(double) naast define @to_int(i64)) is
                # invalid redefinition — de eigen define wint.
                try:
                    _dn = decl.split('@')[1].split('(')[0]
                except Exception:
                    _dn = ''
                if _dn in _local_fn_names or _dn in _defined_names:
                    continue
                output_parts.append(decl)
            output_parts.append("")

        # internal-ref r4: late globals — boxed string-constanten voor onbekende
        # namespace/type-namen (Array, os, native) die tijdens functie-
        # generatie zijn verzameld. .ll vereist globals vóór gebruik, maar
        # onze collectie is pas na de functies compleet: splice ze vlak na
        # de header/global-defs in (positie 0 is het '; ModuleID'-comment).
        late = getattr(self, '_late_globals', [])
        if late:
            # voeg in na de eerste global-defs: zoek laatste @-def vóór
            # eerste '; External' of 'define'
            insert_at = 0
            for idx, part in enumerate(output_parts):
                if part.startswith('define') or part.startswith('; External'):
                    insert_at = idx
                    break
                if part.startswith('@') or part.startswith(';'):
                    insert_at = idx + 1
            for j, g in enumerate(late):
                output_parts.insert(insert_at + j, g)

        # internal-ref: finale libc-collisie-pass. De in-loop rename hierboven
        # verwerkt de define; call-sites in LATER ge-emitte functies (na de
        # collidende define in output_parts) ontsnapten daaraan (bewezen:
        # 'use of undefined value @free' op .ll:4479, calls op 4441+ vs
        # define op 2409). Hernoem hier ALLE overgebleven refs in de
        # definitieve tekst — call-sites én eventuele declares die naar de
        # NC-fn wezen (geen libc-declares: die komen uit C-helpers onder
        # andere namen binnen).
        _ncmem = getattr(self, '_ncmem_collisions', None)
        if _ncmem:
            import re as _re1410f
            _final = "\n".join(output_parts)
            for _cn in sorted(_ncmem):
                _final = _re1410f.sub(
                    r'@' + _re1410f.escape(_cn) + r'(?![\w.])',
                    f'@{_cn}.ncmem', _final)
            return _final
        return "\n".join(output_parts)
    
    def _map_extern_type(self, type_str: str) -> str:
        """Map extern fn type string to LLVM type"""
        if not type_str or type_str == 'void':
            return 'void'
        if type_str == 'int' or type_str == 'int64' or type_str == 'i64':
            return 'i64'
        if type_str == 'int32' or type_str == 'i32':
            return 'i32'
        if type_str == 'float' or type_str == 'f32':
            return 'float'
        if type_str == 'double' or type_str == 'f64':
            return 'double'
        if type_str == 'bool':
            return 'i1'
        if type_str == 'none':
            return 'void'
        # Default to i64 for unknown types
        return 'i64'

    def _flatten_struct_field_types(self, struct: StructType) -> list[str]:
        """internal-ref: flatten veld-types exact zoals flattened_field_index telt.

        By-value geneste StructType-velden nemen N i64-slots in (N =
        flattened_field_count), pointer-velden 1 slot. De .ll struct-def
        moet dezelfde vorm hebben, anders wijzen GEP-indices voorbij het
        einde van de struct ("invalid getelementptr indices").
        """
        out: list[str] = []
        for _fname, ftype, _off in struct.fields:
            if isinstance(ftype, StructType):
                out.extend(self._flatten_struct_field_types(ftype))
            else:
                out.append(self.type_mapper.map_type(ftype))
        return out

    def _max_gep_field_index(self, struct_name: str):
        """internal-ref r17: maximale flattened field-index uit alle GEPInsts
        die deze struct-naam als source_type hebben. None = geen GEPs."""
        if not hasattr(self, '_gep_max_cache'):
            self._gep_max_cache = {}
            try:
                for _f in getattr(self, '_scan_functions', []) or []:
                    for _b in getattr(_f, 'blocks', []) or []:
                        for _ins in getattr(_b, 'instructions', []) or []:
                            _st = getattr(_ins, 'source_type', None)
                            _nm = getattr(_st, 'name', None)
                            if not _nm:
                                continue
                            _cur = self._gep_max_cache.get(_nm)
                            for _idx_a in (getattr(_ins, 'indices', None) or []):
                                _iv = getattr(_idx_a, 'value', _idx_a)
                                if isinstance(_iv, int) and (_cur is None or _iv > _cur):
                                    self._gep_max_cache[_nm] = _iv
            except Exception:
                pass
        return self._gep_max_cache.get(struct_name)

    def generate_struct_definition(self, struct: StructType) -> str:
        """Generate LLVM struct type definition"""
        # Collect field types (no comments in LLVM struct syntax)
        # internal-ref: flatten by-value geneste velden (consistent met
        # flattened_field_index) — zie _flatten_struct_field_types.
        field_types = self._flatten_struct_field_types(struct)
        # internal-ref r17 (bug 3, nc_to_nir.ll): bij een struct-naam-conflict
        # (StructRegistry.conflicts: NIRInstruction 23-vs-9 defs) komen
        # GEP-veldindices uit de ANDERE def (flatten 30) dan de emitted
        # def (registry-first-wins 23). LLVM faalt dan 'invalid
        # getelementptr indices'. De C-backend heeft hier geen last van
        # (pure i64-offset-arithmetic, geen benoemde struct-def).
        # Fix: pad de def naar de maximale flattened-field-index die in
        # de module-NIR voorkomt (i64 slots — NC lay-out is uniform 8B).
        try:
            _max_idx = self._max_gep_field_index(struct.name)
            if _max_idx is not None and _max_idx + 1 > len(field_types):
                field_types = list(field_types) + \
                    ['i64'] * (_max_idx + 1 - len(field_types))
        except Exception:
            pass
        fields_str = ",\n".join(f"    {t}" for t in field_types)
        return f"%{struct.name} = type {{\n{fields_str}\n}}"

    def _float_abi_wrapper(self, func_ir: str, func) -> Optional[str]:
        """internal-ref fase 2: i64-entry-wrapper voor float-ABI in mixed builds.

        Retourneert de wrapper-IR (of None als geen wrapper nodig is:
        int64-signatuur past al bij de C-declare int64_t f(int64_t,...)).

        De echte functie moet daarna hernoemd worden naar <name>.ncf —
        dat gebeurt NIET hier; de caller (generate) rename't func_ir.
        Zie het commentaar bij de call-site voor de ABI-redenering.
        """
        import re as _re
        m = _re.match(r'define\s+(\S+)\s+@([\w.]+)\s*\(([^)]*)\)', func_ir)
        if not m:
            return None
        ret_ty = m.group(1)
        name = m.group(2)
        params_raw = m.group(3).strip()
        float_types = {"double", "float", "half"}
        need_ret = ret_ty in float_types
        params = []
        if params_raw:
            for p in params_raw.split(','):
                p = p.strip()
                # entry-attributen als "i64 noundef %x" — neem type + naam
                parts = p.split()
                if len(parts) >= 2:
                    params.append((parts[0], parts[-1]))
                elif parts:
                    params.append((parts[0], None))
        need_args = any(t in float_types for t, _ in params)
        if not (need_ret or need_args):
            return None

        # paramtypes van de echte functie, maar int64-ABI-varianten voor
        # de wrapper-signatuur
        w = []
        abi_params = []
        body = []
        call_args = []
        i = 0
        for ty, pname in params:
            i += 1
            if ty in float_types:
                abi_params.append(f"i64 %{name}.a{i}")
                # i64 raw bits -> bitcast naar double (gelijke breedte)
                # -> fptrunc naar het echte param-type
                body.append(
                    f"  %nc_abid{i} = bitcast i64 %{name}.a{i} to double")
                if ty != "double":
                    body.append(
                        f"  %nc_abip{i} = fptrunc double %nc_abid{i} to {ty}")
                    call_args.append(f"{ty} %nc_abip{i}")
                else:
                    call_args.append(f"double %nc_abid{i}")
            elif pname:
                abi_params.append(f"{ty} {pname}")
                call_args.append(f"{ty} {pname}")
            else:
                pname = f"%{name}.a{i}"
                abi_params.append(f"{ty} {pname}")
                call_args.append(f"{ty} {pname}")
        sig = ", ".join(abi_params)
        inner = f"{name}.ncf"
        if ret_ty in float_types:
            body.append(f"  %nc_r = call {ret_ty} @{inner}({', '.join(call_args)})")
            if ret_ty == "double":
                body.append("  %nc_rb = bitcast double %nc_r to i64")
            elif ret_ty == "float":
                # bitcast vereist gelijke breedte: float(32) -> double(64)
                # -> i64 raw bits
                body.append("  %nc_ext = fpext float %nc_r to double")
                body.append("  %nc_rb = bitcast double %nc_ext to i64")
            else:  # half
                body.append("  %nc_ext = fpext half %nc_r to double")
                body.append("  %nc_rb = bitcast double %nc_ext to i64")
            body.append("  ret i64 %nc_rb")
            w.append(f"define i64 @{name}({sig}) {{")
        elif ret_ty == 'void':
            body.append(f"  call void @{inner}({', '.join(call_args)})")
            body.append("  ret i64 0")
            w.append(f"define i64 @{name}({sig}) {{")
        else:
            # internal-ref: i64-return met float-params (bv. search_asymmetric:
            # best_idx als int, min_val/max_val als double). De oude code
            # behandelde ALLE niet-float returns als void: `call void
            # @inner(...)` + `ret i64 0` — de echte returnwaarde werd
            # STIL weggegooid (turboquant mixed: asym1/asym2 gaven altijd 0,
            # exit 212). Spreek de return gewoon door.
            body.append(f"  %nc_r = call {ret_ty} @{inner}({', '.join(call_args)})")
            body.append(f"  ret {ret_ty} %nc_r")
            w.append(f"define {ret_ty} @{name}({sig}) {{")
        w.extend(body)
        w.append("}")
        return "\n".join(w)

    def generate_function(self, func) -> str:
        """Generate LLVM IR for a single function"""
        # Reset type tracking for this function
        # internal-ref r10: allocated_vars is per-fn — een ghost-reg of alloca
        # uit een eerdere functie (bijv. %Array ghost in full_repr) mag in
        # een latere functie (abbrev_repr) niet als gedefinieerd tellen,
        # anders load't hij %Array i.p.v. de nc_box string-constante
        # (zelfde semantiek als C-backend SELFHOST-048). Fixt de
        # 'use of undefined value %Array'-klasse (reprlib, pprint, operator).
        self.allocated_vars = set()
        # internal-ref: per-fn reset — gespilde params van een eerdere functie
        # mogen de ghost-scan van deze functie niet beïnvloeden.
        self._spilled_param_slots = set()
        self.var_types = {}
        self.mangled_names = {}  # Reset mangled name tracking
        # internal-ref: reset GEP-tracking (per-function scoping)
        self.gep_result_regs = set()
        self.gep_loaded_value_regs = set()
        # internal-ref r15: array_buffer_vars/ptr_slot_vars waren MODULE-breed.
        # Naam-collisie over functies: een param `v` (i64) in vec8f_get
        # werd als GEP-base-pointer gebruikt omdat een ANDERE functie een
        # lokale `v` als array-buffer alloc'te (getelementptr i64, i64* %v
        # op een i64-param — simd_ffi.ll). Per-fn reset, zelfde semantiek
        # als allocated_vars r10.
        self.array_buffer_vars = set()
        self.ptr_slot_vars = set()
        # internal-ref r4: alle namen die in deze functie als dest gedefinieerd
        # worden — gebruikt door _is_defined_register om echte locals te
        # onderscheiden van namespace/type-namen (Array, os, native).
        self._current_fn_defined_regs = set()
        self._boxed_names = {}  # internal-ref r4: box-temps zijn fn-scoped
        for _blk in func.blocks:
            for _inst in _blk.instructions:
                _d = getattr(_inst, 'dest', None)
                if getattr(_d, 'name', None):
                    self._current_fn_defined_regs.add(_d.name)

        # Pre-scan: detect float arrays and float variables
        # 1. float_arrays: which array pointers store floats (for get() → double)
        # 2. float_vars: which local variables receive float values (for alloca double)
        self.float_arrays = set()
        self.float_vars = set()
        # internal-ref (P15): lightweight type-propagatie over SSA-regs. Weet wat
        # elk value-register is (double of i64) zodat `let z = x + y` (store
        # naar z met Register-value t_3) als double herkend wordt zodra t_3
        # uit float-arith komt. get_operand_type dekt alleen literals/meee; regs
        # hebben propagatie nodig.
        _tmap = {}
        def _op_ty(o):
            if o is None:
                return None
            n = getattr(o, 'name', None)
            if n is not None and n in _tmap:
                return _tmap[n]
            try:
                return self.get_operand_type(o)
            except Exception:
                return None
        for block in func.blocks:
            for inst in block.instructions:
                # internal-ref (P15): alloc-type seeding (f64/f32-slots) + load
                # dest erft slot-type + arith float-wins propagatie.
                _cls = type(inst).__name__
                if _cls == 'AllocInst' and getattr(inst, 'dest', None) is not None:
                    at = getattr(inst, 'alloc_type', None)
                    ats = str(getattr(at, 'name', at) or '')
                    if 'f64' in ats or 'f32' in ats or 'float' in ats or 'double' in ats:
                        _tmap[inst.dest.name] = 'double'
                elif _cls == 'LoadInst' and getattr(inst, 'dest', None) is not None:
                    _a = getattr(inst, 'address', None)
                    _an = getattr(getattr(_a, 'address', None), 'name', None)
                    if _an is not None and _an in _tmap:
                        _tmap[inst.dest.name] = _tmap[_an]
                # propagate arith types (float wins)
                if _cls == 'ArithmeticInst' and getattr(inst, 'dest', None) is not None:
                    lt = _op_ty(getattr(inst, 'left', None))
                    rt = _op_ty(getattr(inst, 'right', None))
                    if lt == 'double' or rt == 'double':
                        _tmap[inst.dest.name] = 'double'
                # Detect float arrays: set(ptr, idx, float)
                if isinstance(inst, CallInst) and inst.function.name in ('set', 'set64', 'setf64'):
                    if len(inst.arguments) >= 3:
                        val_type = self.get_operand_type(inst.arguments[2])
                        if val_type == "double":
                            ptr_arg = inst.arguments[0]
                            if hasattr(ptr_arg, 'name'):
                                self.float_arrays.add(ptr_arg.name)
                # Detect float stores: store [%var], float_value
                if hasattr(inst, 'value') and inst.value is not None:
                    # internal-ref (P15): waarde-register via _tmap (float-arith
                    # propagatie) i.p.v. alléén literal-types.
                    _vn = getattr(inst.value, 'name', None)
                    val_type = _tmap.get(_vn) if _vn is not None else None
                    if val_type is None:
                        try:
                            val_type = self.get_operand_type(inst.value)
                        except Exception:
                            val_type = None
                    if val_type == "double":
                        # Check if address is a MemoryRef to a local var
                        addr = getattr(inst, 'address', None)
                        if addr and hasattr(addr, 'address') and hasattr(addr.address, 'name'):
                            self.float_vars.add(addr.address.name)

        # Store return type for use in return statements
        # Default to i64 instead of void for functions without explicit return type
        # This handles cases where the parser couldn't infer the return type
        if func.return_type:
            mapped = self.type_mapper.map_type(func.return_type)
            # Struct returns: use value type, not pointer (avoid dangling pointer to stack)
            # internal-ref r8: ALLEEN bij echte by-value StructType-returns strippen.
            # PointerType-returns (-> *T, bijv. *FFILibrary) zijn handles die
            # als %T* terugkeren; strippen geeft by-value %T en dan faalt
            # `icmp %T %x, 0` (integer constant must have integer type) op
            # elke null-check van de caller (10 stdlib-modules).
            if isinstance(func.return_type, PointerType):
                self.current_return_type = mapped
            else:
                self.current_return_type = self._value_type(mapped)
        else:
            # Check if any block has a return with a value
            has_return_value = False
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, ReturnInst) and inst.value:
                        has_return_value = True
                        break
                if has_return_value:
                    break
            self.current_return_type = "i64" if has_return_value else "void"

        # Store function return type for call instructions
        self.function_return_types[func.name] = self.current_return_type

        llvm_func = LLVMFunction(
            name=sanitize_llvm_fn_name(func.name),
            return_type=self.current_return_type,
            parameters=[],
        )

        # Track parameters - they are direct values, not allocated memory
        if not hasattr(self, 'parameter_names'):
            self.parameter_names = set()
        self.parameter_names.clear()
        # internal-ref r8: per-functie state resetten. _slot_content_types en
        # var_types lekten tussen functies door (module-emissie loopt in
        # één generator-instantie): een `store i8 ... i8* %v` in functie A
        # vergiftigde de load-typing van de %FFIValue-alloca `v` in
        # functie B (ffi.ll: load i8, i8* %v + ret %FFIValue = i8/i64
        # mismatch, 8 modules). var_types-params worden hieronder opnieuw
        # geregistreerd; alloca-types worden door gen_alloc hersteld.
        self._slot_content_types.clear()
        self.var_types.clear()

        # internal-ref: (raw_name, llvm_type, hdr_name) per parameter — voor shadow-allocas
        param_info: list[tuple[str, str, str]] = []

        # Process parameters - handle both ast.Function (parameters) and parser.Function (params)
        param_names = []
        param_types_list = []  # Track parameter types for signature
        params = getattr(func, "parameters", None) or getattr(func, "params", [])

        for param in params:
            # Handle different parameter formats
            if hasattr(param, "register"):
                # ast.Parameter
                llvm_type = self.type_mapper.map_type(param.type)
                raw_name = param.register.name
                param_name = self.name_mangler.mangle(raw_name)
                # Store both raw name and %-prefixed version
                self.mangled_names[raw_name] = param_name
                self.mangled_names[f"%{raw_name}"] = param_name
                self.var_types[raw_name] = llvm_type
                # Mark as parameter (direct value, no load needed)
                self.parameter_names.add(raw_name)
                param_info.append((raw_name, llvm_type, param_name))
            elif isinstance(param, tuple):
                # parser format: (name, type)
                param_name_raw, param_type = param
                llvm_type = self.type_mapper.map_type(param_type)
                # Use the raw name without % prefix for mangle
                raw_name = param_name_raw.lstrip("%")
                param_name = self.name_mangler.mangle(raw_name)
                # Store all variations
                self.mangled_names[raw_name] = param_name
                self.mangled_names[param_name_raw] = param_name
                self.var_types[raw_name] = llvm_type
                self.var_types[param_name_raw] = llvm_type  # Also store with %
                self.parameter_names.add(raw_name)
                param_info.append((raw_name, llvm_type, param_name))
            else:
                # Unknown format, skip
                continue

            llvm_func.parameters.append(f"{llvm_type} {param_name}")
            param_names.append(param_name)
            param_types_list.append(llvm_type)

        # internal-ref: parameters die in de body opnieuw worden toegewezen
        # (StoreInst met address = param) zijn geen SSA-waarden maar
        # geheugen-slots. LLVM: header-param houdt zijn naam (SSA incoming);
        # body-referenties resolv'en naar een shadow-alloca. De prologue
        # store't de inkomende waarde in het slot.
        # (C-backend gebruikt daar gewoon mutable lokale vars voor.)
        mutable_params = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    a = inst.address
                    if isinstance(a, MemoryRef) and isinstance(a.address, Register) \
                            and a.address.name in self.parameter_names:
                        mutable_params.add(a.address.name)

        if mutable_params:
            prologue_lines = []
            for raw_name, llvm_type, hdr_name in param_info:
                if raw_name not in mutable_params:
                    continue
                # shadow-alloca onder een verse unieke naam
                self.name_mangler.name_mapping.pop(raw_name, None)
                orig = self.name_mangler.mangle(raw_name)
                prologue_lines.append(f"  {orig} = alloca {llvm_type}")
                prologue_lines.append(
                    f"  store {llvm_type} {hdr_name}, {llvm_type}* {orig}")
                # param is nu een geheugen-slot: verwijder uit direct-value set
                self.parameter_names.discard(raw_name)
                # internal-ref: registreer als slot in allocated_vars — anders
                # behandelt de LoadInst P13 copy-through het als waarde-reg
                # en telt hij het ALLOCA-ADRES op (add i64 %ptr.2, 0) i.p.v.
                # de geslotede inhoud te laden. Spiegel van ghost-reg
                # registratie hieronder.
                if not hasattr(self, 'allocated_vars'):
                    self.allocated_vars = set()
                self.allocated_vars.add(raw_name)
                # internal-ref fix2a (self_compile_test): een POINTER-param
                # (head: *Node) krijgt een shadow-alloca %head.2 = alloca
                # %Node* — het slot BEVAT een pointer. Zonder registratie
                # in ptr_slot_vars deed gen_load _value_type('%Node*')
                # -> 'load %Node, %Node* %head.2' en daarna
                # 'icmp ne %Node %load, 0' ("integer constant must have
                # integer type"). r11 ptr-slot-load pad laadt nu de POINTER.
                if llvm_type.endswith('*'):
                    if not hasattr(self, 'ptr_slot_vars'):
                        self.ptr_slot_vars = set()
                    self.ptr_slot_vars.add(raw_name)
                # type-tracking zoals een gewone alloca'de local (value-type)
                self.var_types[raw_name] = llvm_type
                self.var_types[orig.lstrip('%')] = llvm_type
                # internal-ref: registreer als afgehandeld slot — de internal-ref
                # ghost-scan die hieronder draait mag deze naam NIET nogmaals
                # een alloca+store 0 geven: de ghost-pop maakt een tweede
                # vers (nul)-slot de actieve mangle-mapping, waardoor elke
                # load na de spill de inkomende param-waarde leest als 0
                # (memory_test(ptr): load v; store 42 -> ret 0 i.p.v. ptr).
                if not hasattr(self, '_spilled_param_slots'):
                    self._spilled_param_slots = set()
                self._spilled_param_slots.add(raw_name)
            self._param_prologue = "\n".join(prologue_lines)
        else:
            self._param_prologue = None

        # internal-ref: ghost-register fallback (spiegel van C-backend
        # "undeclared reg" => int64_t x = 0;). NIR dropt `let i = from`
        # (param-alias) en cross-fn let-bindingen; het register blijft dan
        # over als bare naam in ICmp/Arith (waarde) én StoreInst-address
        # (slot) zonder ooit gedefinieerd te worden -> LLVM "undefined
        # value %i". Geef elk ghost-reg een entry-alloca met init 0,
        # registreer in allocated_vars zodat waarde-gebruik load't.
        defined_regs = set(self.parameter_names)
        # internal-ref: reeds gespilde mutable params zijn GEEN ghost-regs — ze
        # hebben al een shadow-alloca met de inkomende waarde uit de
        # mutable-param-pass hierboven. Zonder deze skip krijgt zo'n param
        # een tweede alloca+store 0 die de actieve mangle-mapping wordt.
        _spilled = getattr(self, '_spilled_param_slots', set())
        for block in func.blocks:
            for inst in block.instructions:
                for attr in ("dest",):
                    d = getattr(inst, attr, None)
                    if isinstance(d, Register):
                        defined_regs.add(d.name)
        ghost_regs: list[str] = []
        for block in func.blocks:
            for inst in block.instructions:
                # internal-ref r9: scan ALLE dataclass-velden (spiegel van C-backend
                # 'undeclared reg'-scan) — de oude hardcoded lijst
                # (operand1/operand2/value/address) miste CallInst.arguments
                # (lijst), waardoor curry.nc `create(func, arity)` met func
                # uit een andere fn > "use of undefined value %func".
                for attr in list(getattr(inst, '__dataclass_fields__', {}).keys()):
                    if attr in ('result', 'line', 'no_load', 'dest'):
                        continue
                    v = getattr(inst, attr, None)
                    if v is None:
                        continue
                    _vals = v if isinstance(v, list) else [v]
                    for item in _vals:
                        # waarde-gebruiken
                        if isinstance(item, Register) \
                                and item.name not in defined_regs \
                                and item.name not in _spilled \
                                and item.name not in self._module_global_names:
                            ghost_regs.append(item.name)
                        # slot-gebruiken (store/load-targets)
                        if isinstance(item, MemoryRef) \
                                and isinstance(item.address, Register) \
                                and item.address.name not in defined_regs \
                                and item.address.name not in _spilled \
                                and item.address.name not in self._module_global_names:
                            ghost_regs.append(item.address.name)
        if ghost_regs:
            ghost_unique = sorted(set(ghost_regs))
            if not hasattr(self, 'allocated_vars'):
                self.allocated_vars = set()
            ghost_lines = [f"; internal-ref ghost-reg fallback (undefined reg): "
                           f"{', '.join(ghost_unique)}"]
            for gname in ghost_unique:
                # internal-ref r4: mangler-cache pop zoals in gen_alloc — tweede
                # ghost met dezelfde naam (for-loop var in 2e loop) moet een
                # verse %naam krijgen i.p.v. hergebruik (multiple definition).
                self.name_mangler.name_mapping.pop(gname, None)
                g = self.name_mangler.mangle(gname)
                ghost_lines.append(f"  {g} = alloca i64, i64 1")
                ghost_lines.append(f"  store i64 0, i64* {g}")
                self.allocated_vars.add(gname)
                self.var_types[gname] = "i64"
            pro = self._param_prologue
            self._param_prologue = ((pro + "\n" if pro else "")
                                    + "\n".join(ghost_lines))

        # Store function signature for call type inference
        self.function_signatures[func.name] = {
            "params": param_types_list,
            "return": self.current_return_type,
        }

        # Generate basic blocks, tracking which are reachable
        reachable_blocks = set()
        
        # Entry block is always reachable
        if func.blocks:
            reachable_blocks.add(func.blocks[0].label)
        
        # Analyze reachability from each reachable block
        changed = True
        while changed:
            changed = False
            for block in func.blocks:
                if block.label in reachable_blocks:
                    # Check terminators to find successors
                    for inst in block.instructions:
                        if isinstance(inst, BranchInst):
                            if inst.target not in reachable_blocks:
                                reachable_blocks.add(inst.target)
                                changed = True
                        elif isinstance(inst, ConditionalBranchInst):
                            for target in [inst.true_target, inst.false_target]:
                                if target not in reachable_blocks:
                                    reachable_blocks.add(target)
                                    changed = True
        
        # Generate only reachable blocks
        for i, block in enumerate(func.blocks):
            if block.label in reachable_blocks:
                # Find the next reachable block for fall-through semantics
                next_block_label = None
                for j in range(i + 1, len(func.blocks)):
                    if func.blocks[j].label in reachable_blocks:
                        next_block_label = func.blocks[j].label
                        break
                block_ir = self.generate_block(block, llvm_func, i == 0, next_block_label)
                llvm_func.add_block(block_ir)

        return llvm_func.to_string()

    def generate_block(
        self, block: BasicBlock, llvm_func: LLVMFunction, is_entry: bool = False,
        next_block_label: str = None
    ) -> str:
        """Generate LLVM IR for a basic block"""
        lines = [f"{block.label}:"]

        # internal-ref: shadow-alloca prologue voor mutable parameters — alleen
        # in het entry-block, vóór alle andere instructies.
        _prologue = getattr(self, '_param_prologue', None)
        if is_entry and _prologue:
            lines.append(_prologue)
            self._param_prologue = None  # één keer gebruiken

        for inst in block.instructions:
            # Clear pending loads before each instruction
            if hasattr(self, 'pending_loads'):
                self.pending_loads = []
            
            inst_ir = self.generate_instruction(inst, llvm_func)
            
            # Prepend any pending loads that were generated
            if hasattr(self, 'pending_loads') and self.pending_loads:
                for load_inst in self.pending_loads:
                    lines.append(f"  {load_inst}")
            
            if inst_ir:
                lines.append(f"  {inst_ir}")

        # LLVM requires every block to have a terminator.
        # If block is empty, NIR fall-through semantics mean: jump to the next
        # block in the function's block list.
        # internal-ref r4: ook non-empty blocks kunnen zonder terminator achter-
        # blijven (NIR-converter laat trailing statements in for_in_exit
        # landen zonder branch — zip.ll for_in_exit525). Fall-through naar
        # het volgende block in functie-volgorde, zelfde NIR-semantiek.
        has_terminator = any(
            l.strip().startswith(("br ", "ret", "unreachable", "switch",
                                  "indirectbr"))
            for l in lines[1:]
        )
        if not has_terminator:
            if next_block_label:
                lines.append(f"  br label %{next_block_label}")
            else:
                lines.append("  unreachable")

        return "\n".join(lines)

    def generate_instruction(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate LLVM IR for a single instruction"""
        # Get class name to handle both AST and parser instruction types
        inst_type = type(inst).__name__

        # Handle parser instruction types
        if inst_type == "BinaryOp":
            return self.gen_parser_binary(inst, llvm_func)
        elif inst_type == "RetOp":
            return self.gen_parser_ret(inst, llvm_func)
        elif inst_type == "CallOp":
            return self.gen_parser_call(inst, llvm_func)
        elif inst_type == "BranchOp":
            return self.gen_parser_branch(inst, llvm_func)
        elif inst_type == "ConditionalBranchOp":
            return self.gen_parser_cond_branch(inst, llvm_func)
        elif inst_type == "TensorOp":
            return self.gen_parser_tensor(inst, llvm_func)
        elif inst_type == "LoadOp":
            return self.gen_parser_load(inst, llvm_func)
        elif inst_type == "StoreOp":
            return self.gen_parser_store(inst, llvm_func)
        elif inst_type == "AllocOp":
            return self.gen_parser_alloc(inst, llvm_func)

        # Handle AST instruction types
        elif isinstance(inst, ArithmeticInst):
            return self.gen_arithmetic(inst, llvm_func)
        elif isinstance(inst, LoadInst):
            return self.gen_load(inst, llvm_func)
        elif isinstance(inst, StoreInst):
            return self.gen_store(inst, llvm_func)
        elif isinstance(inst, AllocInst):
            return self.gen_alloc(inst, llvm_func)
        elif isinstance(inst, BranchInst):
            return self.gen_branch(inst, llvm_func)
        elif isinstance(inst, ConditionalBranchInst):
            return self.gen_cond_branch(inst, llvm_func)
        elif isinstance(inst, ReturnInst):
            return self.gen_return(inst, llvm_func)
        elif isinstance(inst, CallInst):
            return self.gen_call(inst, llvm_func)
        elif isinstance(inst, ICmpInst):
            return self.gen_icmp(inst, llvm_func)
        elif isinstance(inst, GEPInst):
            return self.gen_gep(inst, llvm_func)
        elif isinstance(inst, BitcastInst):
            return self.gen_bitcast(inst, llvm_func)
        elif isinstance(inst, SelectInst):
            return self.gen_select(inst, llvm_func)
        elif isinstance(inst, TensorNewInst):
            return self.gen_tensor_new(inst, llvm_func)
        elif isinstance(inst, TensorMatmulInst):
            return self.gen_tensor_matmul(inst, llvm_func)
        elif isinstance(inst, TensorReluInst):
            return self.gen_tensor_relu(inst, llvm_func)
        elif isinstance(inst, AttentionScaledDotInst):
            return self.gen_attention_scaled_dot(inst, llvm_func)
        elif isinstance(inst, AttentionMultiHeadInst):
            return self.gen_attention_multihead(inst, llvm_func)
        elif isinstance(inst, NormLayerInst):
            return self.gen_norm_layer(inst, llvm_func)
        elif isinstance(inst, NormBatchInst):
            return self.gen_norm_batch(inst, llvm_func)
        elif isinstance(inst, ActivationInst):
            return self.gen_activation(inst, llvm_func)

        # Handle SIMD instruction types
        elif isinstance(inst, SIMDLoadInst):
            return self.gen_simd_load(inst, llvm_func)
        elif isinstance(inst, SIMDStoreInst):
            return self.gen_simd_store(inst, llvm_func)
        elif isinstance(inst, SIMDArithmeticInst):
            return self.gen_simd_arithmetic(inst, llvm_func)
        elif isinstance(inst, SIMDFMAInst):
            return self.gen_simd_fma(inst, llvm_func)
        elif isinstance(inst, SIMDSqrtInst):
            return self.gen_simd_sqrt(inst, llvm_func)
        elif isinstance(inst, SIMDMinMaxInst):
            return self.gen_simd_minmax(inst, llvm_func)
        elif isinstance(inst, SIMDCompareInst):
            return self.gen_simd_compare(inst, llvm_func)
        elif isinstance(inst, SIMDReduceInst):
            return self.gen_simd_reduce(inst, llvm_func)
        elif isinstance(inst, SIMDSwizzleInst):
            return self.gen_simd_swizzle(inst, llvm_func)
        elif isinstance(inst, SIMDBroadcastInst):
            return self.gen_simd_broadcast(inst, llvm_func)
        elif isinstance(inst, SIMDExtractInst):
            return self.gen_simd_extract(inst, llvm_func)
        elif isinstance(inst, SIMDInsertInst):
            return self.gen_simd_insert(inst, llvm_func)
        elif isinstance(inst, SIMDMaskedLoadInst):
            return self.gen_simd_masked_load(inst, llvm_func)
        elif isinstance(inst, SIMDMaskedStoreInst):
            return self.gen_simd_masked_store(inst, llvm_func)
        elif isinstance(inst, SIMDBlendInst):
            return self.gen_simd_blend(inst, llvm_func)
        elif isinstance(inst, SIMDGatherInst):
            return self.gen_simd_gather(inst, llvm_func)
        elif isinstance(inst, SIMDScatterInst):
            return self.gen_simd_scatter(inst, llvm_func)
        elif isinstance(inst, SIMDSqrtInst):
            return self.gen_simd_sqrt(inst, llvm_func)
        elif isinstance(inst, SIMDMinMaxInst):
            return self.gen_simd_minmax(inst, llvm_func)
        elif isinstance(inst, SIMDCompareInst):
            return self.gen_simd_compare(inst, llvm_func)
        elif isinstance(inst, SIMDReduceInst):
            return self.gen_simd_reduce(inst, llvm_func)
        elif isinstance(inst, SIMDSwizzleInst):
            return self.gen_simd_swizzle(inst, llvm_func)
        elif isinstance(inst, SIMDBroadcastInst):
            return self.gen_simd_broadcast(inst, llvm_func)
        elif isinstance(inst, SIMDExtractInst):
            return self.gen_simd_extract(inst, llvm_func)
        elif isinstance(inst, SIMDInsertInst):
            return self.gen_simd_insert(inst, llvm_func)
        elif isinstance(inst, SIMDMaskedLoadInst):
            return self.gen_simd_masked_load(inst, llvm_func)
        elif isinstance(inst, SIMDMaskedStoreInst):
            return self.gen_simd_masked_store(inst, llvm_func)
        elif isinstance(inst, SIMDBlendInst):
            return self.gen_simd_blend(inst, llvm_func)
        elif isinstance(inst, SIMDGatherInst):
            return self.gen_simd_gather(inst, llvm_func)
        elif isinstance(inst, SIMDScatterInst):
            return self.gen_simd_scatter(inst, llvm_func)

        # internal-ref r4: ?? operator (NullCoalescingInst) — spiegel van C-backend
        # ternary: (nullable != 0) ? nullable : default. Eerste poging: beide
        # operanden als value; select op i1 cond.
        if inst_type == 'NullCoalescingInst':
            dest = self.name_mangler.mangle(
                getattr(inst.result, 'name', None) or self.new_temp().lstrip('%'))
            pend = getattr(self, 'pending_instructions', [])
            self.pending_instructions = []
            nv = self.operand_to_string(inst.nullable)
            p2 = getattr(self, 'pending_instructions', [])
            self.pending_instructions = []
            dv = self.operand_to_string(inst.default)
            p3 = getattr(self, 'pending_instructions', [])
            self.pending_instructions = []
            all_p = pend + p2 + p3
            nt = self.get_operand_type(inst.nullable) or 'i64'
            cnd = f"%nc_nc{self.temp_counter}"
            self.temp_counter += 1
            all_p.append(f"{cnd} = icmp ne {nt} {nv}, 0")
            tail = f"{dest} = select i1 {cnd}, {nt} {nv}, {nt} {dv}"
            out = "\n".join(f"  {x.strip()}" for x in all_p) + "\n  " + tail
            self.var_types[getattr(inst.result, 'name', '') or dest] = nt
            return out
        return f"; Unsupported instruction: {inst_type}"

    # =====================
    # Arithmetic Operations
    # =====================

    def gen_arithmetic(self, inst: ArithmeticInst, llvm_func: LLVMFunction) -> str:
        """Generate arithmetic instruction"""
        if inst is None:
            return "; ERROR: null instruction"
        if inst.dest is None:
            return "; ERROR: null destination"
        if inst.operand1 is None or inst.operand2 is None:
            return "; ERROR: null operand"
        
        dest = self.mangle_dest(inst.dest)

        # Determine if float or integer operation
        # Check BOTH operands — if either is float, the operation is float
        op1_type = self.get_operand_type(inst.operand1)
        op2_type = self.get_operand_type(inst.operand2)
        is_float = op1_type in ("half", "float", "double") or op2_type in ("half", "float", "double")
        # internal-ref: f-opcodes (fadd/fsub/fmul/fdiv) zijn PER DEFINITIE float,
        # ook als beide operands als i64 getypeerd zijn. Float-arrays slaan
        # raw double bits op in i64 slots; get_operand_type ziet dan i64 voor
        # beide GEP-loads -> zonder deze regel wordt 'fmul i64' geemit dat
        # LLVM afkeurt. De f-opcode dwingt float af; de coercion hieronder
        # bitcast'-t GEP-loaded i64 operands naar double.
        if inst.opcode in ('fadd', 'fsub', 'fmul', 'fdiv'):
            is_float = True
        # Respect original float type: F32=float, F64=double
        if is_float:
            # internal-ref fase 2 (17 aug): WIDEST-WINS i.p.v. narrowest-wins.
            # C 'usual arithmetic conversions' promoveren naar het BREEDSTE
            # type; de C-backend (referentie-output) doet dit impliciet en
            # geeft daarom correcte antwoorden op f32-array + f64-scalar
            # menging (sumf32: alloca double + f32 GEP-loads). Narrowest
            # gaf 'fadd float %load(double)' type-errors in LLVM. Smalle
            # operands krijgen hieronder een fpext (of fptrunc).
            _frank = {"half": 0, "float": 1, "double": 2}
            _ftypes = [t for t in (op1_type, op2_type) if t in _frank]
            if _ftypes:
                op_type = sorted(_ftypes, key=lambda t: _frank[t])[-1]
            else:
                op_type = "double"
        else:
            op_type = op1_type
            # internal-ref r14: INTEGER WIDEST-WINS (C usual arithmetic
            # conversions). NC semantiek (C-backend referentie) rekent alle
            # integer-mix in int64: `buf + i` met buf:i8-array-load en
            # i:i64 werd als `add i8 %load(i8), %load(i64)` geemit =
            # type-error (validator/nir_converter int_to_str). Breedste
            # integer operand wint; smalle operanden worden hieronder via
            # de r5-sext prelude verbreed.
            _wi = {"i1": 0, "i8": 1, "i16": 2, "i32": 3, "i64": 4}
            if op1_type in _wi and op2_type in _wi and op1_type != op2_type:
                op_type = max((op1_type, op2_type), key=lambda t: _wi[t])

        # For binary operations, propagate type to result
        self.var_types[inst.dest.name] = op_type

        # Clear pending instructions BEFORE getting operands
        # (operands may generate new pending instructions)
        pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        # Get operands - this may generate pending instructions
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)

        # internal-ref r17: struct-operand coercie moet OOK vuren als op_type
        # al 'i64' is — een struct-VALUE operand (call-result
        # `call %BigInt @gcd`) in integer-arith blijft anders als ruwe
        # %BigInt in de sdiv staan (bigint.ll: sdiv i64 %load, %t_struct).
        # Scan beide operands onafhankelijk van op_type.
        def _is_struct_val_ty(_vt) -> bool:
            return bool(_vt) and _vt not in ("half", "float", "double") \
                and not _vt.lstrip('i').isdigit() and not _vt.endswith('*') \
                and not _vt.startswith('%.')

        _need_s = False
        # internal-ref r17b: hergebruik op1/op2 — operand_to_string() heeft
        # side-effects (pending t_NNN loads); een tweede call emit die
        # dubbel -> 'multiple definition of local value named t_NNN'
        # (geneste include-gui-set).
        _op1s, _op2s = op1, op2
        for _ov in (_op1s, _op2s):
            _m = re.fullmatch(r'%([\w.$-]+)', (_ov or '').strip())
            if not _m:
                continue
            _vt = self.var_types.get(_m.group(1))
            if _is_struct_val_ty(_vt):
                _need_s = True
                break
        if _need_s and (not op_type or op_type in ("i64",)
                        or _is_struct_val_ty(op_type)):
            _pre_s = []

            def _struct_to_i64(val: str, vtyp: str) -> str:
                t = vtyp if vtyp.startswith('%') else f'%{vtyp}'
                h = f"%nc_sv{self.temp_counter}"
                self.temp_counter += 1
                _pre_s.append(f"{h} = extractvalue {t} {val}, 0")
                # internal-ref r10: field-0 kan i1/double/ptr zijn — coerce naar i64
                _v2, _extra = self._field0_to_i64(h, vtyp)
                if _extra:
                    _pre_s.extend(_extra)
                return _v2

            for _idx, _ov in ((0, op1), (1, op2)):
                _m = re.fullmatch(r'%([\w.$-]+)', _ov.strip())
                if not _m:
                    continue
                _vt = self.var_types.get(_m.group(1))
                if _vt and _vt not in ("half", "float", "double") \
                        and not _vt.lstrip('i').isdigit() \
                        and not _vt.endswith('*'):
                    if _idx == 0:
                        op1 = _struct_to_i64(_ov, _vt)
                    else:
                        op2 = _struct_to_i64(_ov, _vt)
            op_type = "i64"
            self.var_types[inst.dest.name] = "i64"
            if _pre_s:
                if not hasattr(self, 'pending_instructions'):
                    self.pending_instructions = []
                self.pending_instructions = ["  " + ln for ln in _pre_s]

        # internal-ref: CSE/constant-folding producereren opcode="mov" (copy).
        # LLVM heeft geen mov — rendert als value-copy (add 0 / fadd 0.0).
        if inst.opcode == "mov":
            vtype = self.var_types.get(inst.dest.name, "i64")
            if vtype in ("half", "float", "double"):
                return f"{dest} = fadd {vtype} {op1}, 0.0"
            # internal-ref: pointer-operand (ptr-slot load die vóór de DCE-fix
            # weg-geoptimaliseerd werd en als spook-nul materialiseerde)
            # moet eerst ptrtoint — anders 'add i64 %load(i8*)' type-error
            # (alloc_bench: %load_334 = add i64 %load_331).
            _op1t = self.get_operand_type(inst.operand1)
            if isinstance(inst.operand1, Register) and _op1t.endswith('*'):
                _pi = f"%nc_p2m{self.temp_counter}"
                self.temp_counter += 1
                self.var_types[inst.dest.name] = "i64"
                return (f"{_pi} = ptrtoint {_op1t} {op1} to i64\n  "
                        f"{dest} = add i64 {_pi}, 0")
            # internal-ref: smalle integer-operanden (i1/i8/i16/i32) verdienen
            # zext/sext vóór de add-0-copy — anders 'defined with type i1
            # but expected i64' (interpreter i1, unicodedata i8). Breedte-
            # conversie is waardegelijk: add 0 verandert niets.
            if isinstance(inst.operand1, Register) and _op1t in ("i1", "i8", "i16", "i32"):
                _w = {"i1": "zext", "i8": "zext", "i16": "sext", "i32": "sext"}
                _ext = f"%nc_m2i{self.temp_counter}"
                self.temp_counter += 1
                self.var_types[inst.dest.name] = "i64"
                return (f"{_ext} = {_w[_op1t]} {_op1t} {op1} to i64\n  "
                        f"{dest} = add i64 {_ext}, 0")
            return f"{dest} = add i64 {op1}, 0"

        # Type coercion: if operation is float but an operand is integer,
        # insert sitofp (int→float) cast to avoid LLVM type mismatch.
        if is_float and inst.opcode in ('add', 'sub', 'mul', 'div', 'fadd', 'fsub', 'fmul', 'fdiv'):
            # internal-ref: f-opcodes (fmul/fadd uit NIR float semantiek) zijn ALTIJD
            # float. Als een operand i64 is:
            # - GEP-geladen array-waarde (gep_loaded_value_regs): de i64 bevat
            #   RAW DOUBLE BITS (double in 8-byte slot) -> bitcast i64->double.
            #   (Zelfde semantiek als C-backend union {int64_t i; double d;}.)
            # - echte integer (index, teller): sitofp conversie.
            f_opcode = inst.opcode.startswith('f')
            gep_loaded = getattr(self, 'gep_loaded_value_regs', set())
            raw_dbl = getattr(self, 'raw_double_slots', set())

            def _to_float(op_str: str, op_t: str) -> str:
                # NOO-3860: kale integer-literal in float-op (fmul double %x, 100)
                # -> float-literal, anders "integer constant must have
                # integer type" (locale.nc). Zelfde als fcmp-pad hieronder.
                if isinstance(op_str, str) and re.fullmatch(r'[+-]?\d+', op_str.strip()):
                    return op_str.strip() + '.0'
                if op_t in ("double", "float", "half"):
                    return op_str
                _bare = op_str.lstrip('%')
                # internal-ref (P15): i64-slot met RAW DOUBLE BITS (store deed
                # bitcast double->i64) -> bitcast terug, NIET sitofp
                # (sitofp leest de integer waarde van de bits = -9.2e18).
                if f_opcode and (_bare in gep_loaded or _bare in raw_dbl):
                    cast = f"%nc_b2f{self.temp_counter}"
                    self.temp_counter += 1
                    self.pending_instructions.append(
                        f"{cast} = bitcast i64 {op_str} to {op_type}")
                    return cast
                cast = f"%nc_s2f{self.temp_counter}"
                self.temp_counter += 1
                self.pending_instructions.append(
                    f"{cast} = sitofp {op_t} {op_str} to {op_type}")
                return cast

            # internal-ref fase 2 (17 aug): float->float breedte-aanpassing.
            # WIDEST-WINS op_type kan breder (of smaller) zijn dan een
            # operand: fpext float->double, fptrunc double->float.
            # Voorbeeld sumf32: op_type=double, GEP-load=float ->
            # fpext. Zonder deze cast: 'fadd double %load(float)' error.
            def _match_float_width(op_str: str, op_t: str) -> str:
                # NOO-3860: kale integer-literal (NIR gaf het een float-type)
                # -> float-literal (locale.nc: fmul double %x, 100).
                if isinstance(op_str, str) and re.fullmatch(r'[+-]?\d+', op_str.strip()):
                    return op_str.strip() + '.0'
                if op_t not in ("half", "float", "double"):
                    return op_str
                if op_t == op_type:
                    return op_str
                cast = f"%nc_fw{self.temp_counter}"
                self.temp_counter += 1
                _rank = {"half": 0, "float": 1, "double": 2}
                if op_type == "half" or (op_type != "double" and
                                         _rank[op_type] < _rank[op_t]):
                    self.pending_instructions.append(
                        f"{cast} = fptrunc {op_t} {op_str} to {op_type}")
                else:
                    self.pending_instructions.append(
                        f"{cast} = fpext {op_t} {op_str} to {op_type}")
                return cast

            if op1_type not in ("double", "float", "half"):
                op1 = _to_float(op1, op1_type)
            else:
                op1 = _match_float_width(op1, op1_type)
            if op2_type not in ("double", "float", "half"):
                op2 = _to_float(op2, op2_type)
            else:
                op2 = _match_float_width(op2, op2_type)
        else:
            prelude = ""

        # Get any new pending instructions from operand conversion
        new_pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        # LLVM opcode mapping
        opcode_map = {
            "add": "fadd" if is_float else "add",
            "sub": "fsub" if is_float else "sub",
            "mul": "fmul" if is_float else "mul",
            "div": "fdiv" if is_float else "sdiv",
            "and": "and",  # Boolean AND (works on i1)
            "or": "or",    # Boolean OR (works on i1)
            # internal-ref: NIR bitwise opcodes — LLVM gebruikt and/or/xor.
            # (nc_to_nir zegt: band/bor/bxor om ze van logisch && || te
            # onderscheiden; de generator moet ze hier terugvertalen.)
            "band": "and",
            "bor": "or",
            "bxor": "xor",
        }

        llvm_op = opcode_map.get(inst.opcode, inst.opcode)
        
        # For boolean operations, convert i64 operands to i1 first
        # REGEL-069: Boolean operators require i1 operands
        if inst.opcode in ('and', 'or'):
            # Get current pending instructions
            bool_pending = list(pending + new_pending)
            
            # Convert left operand: i64 -> i1 (compare != 0)
            if op_type != 'i1':
                bool_left = f"%bool_left_{inst.dest.name}"
                bool_pending.append(f"{bool_left} = icmp ne {op_type} {op1}, 0")
                op1 = bool_left
            
            # Convert right operand: i64 -> i1 (compare != 0)
            right_type = self.get_operand_type(inst.operand2)
            if right_type != 'i1':
                bool_right = f"%bool_right_{inst.dest.name}"
                bool_pending.append(f"{bool_right} = icmp ne {right_type} {op2}, 0")
                op2 = bool_right
            
            op_type = 'i1'
            self.var_types[inst.dest.name] = 'i1'
            
            # Build result with boolean conversion
            result = '\n'.join(bool_pending) + '\n' if bool_pending else ''
            result += f"{dest} = {llvm_op} {op_type} {op1}, {op2}"
            return result
        
        # Build result: first emit ALL pending instructions, then type coercion prelude, then main instruction
        all_pending = pending + new_pending + getattr(self, 'pending_instructions', [])
        result = '\n'.join(all_pending) + '\n' if all_pending else ''
        # internal-ref r5: integer breedte-menging (C integer promotions). NC
        # char-arrays laden als i8; arith met i64 moet de smalle operand
        # sext-en naar de op_type (backup_db_utils: sub i8 c,48 -> add i64).
        # internal-ref r15: band/bor/bxor UIT de exclusie — bitwise ops volgen
        # dezelfde C-promotie (escape_llvm_string: and i64 %load_i8, 15
        # — 'defined with type i8 but expected i64'). and/or (logisch)
        # en mov blijven buiten de gewone weg.
        if not is_float and op_type != "i1" and inst.opcode not in ("and", "or", "mov"):
            _widen = {"i1": 0, "i8": 1, "i16": 2, "i32": 3, "i64": 4}
            if op1_type in _widen and op_type in _widen and _widen[op1_type] < _widen[op_type]:
                c1 = f"%nc_ew{self.temp_counter}"
                self.temp_counter += 1
                result += f"{c1} = sext {op1_type} {op1} to {op_type}\n  "
                op1 = c1
            if op2_type in _widen and op_type in _widen and _widen[op2_type] < _widen[op_type]:
                c2 = f"%nc_ew{self.temp_counter}"
                self.temp_counter += 1
                result += f"{c2} = sext {op2_type} {op2} to {op_type}\n  "
                op2 = c2
        # NOO-3860: pointer-operand in add/sub/mul/div ongeacht welke kant
        # (benchmark_full: add i64 %load, %deref(i64*)). Ptrtoint de
        # pointer-operanden naar i64, dan de integer-op.
        if (not is_float and inst.opcode in ("add", "sub", "mul", "div")
                and ((isinstance(op1_type, str) and op1_type.endswith('*'))
                     or (isinstance(op2_type, str) and op2_type.endswith('*')))):
            _lm = {"add": "add", "sub": "sub", "mul": "mul", "div": "sdiv"}
            _o1, _o2 = op1, op2
            if isinstance(op1_type, str) and op1_type.endswith('*'):
                _h = f"%nc_gp{self.temp_counter}"; self.temp_counter += 1
                result += f"{_h} = ptrtoint {op1_type} {op1} to i64\n  "
                _o1 = _h
            if isinstance(op2_type, str) and op2_type.endswith('*'):
                _h = f"%nc_gp{self.temp_counter}"; self.temp_counter += 1
                result += f"{_h} = ptrtoint {op2_type} {op2} to i64\n  "
                _o2 = _h
            self.var_types[inst.dest.name] = "i64"
            return f"{result}{dest} = {_lm[inst.opcode]} i64 {_o1}, {_o2}"
        # NOO-3860: pointer-div (ffi.nc: sdiv %FFIFunction** %t, 80) —
        # zelfde handle-semantiek als add/sub/mul: ptrtoint beide
        # pointer-operanden naar i64, dan sdiv i64.
        if (not is_float and inst.opcode == "div"
                and (isinstance(op_type, str) and op_type.endswith('*')
                     or isinstance(op2_type, str) and op2_type.endswith('*'))):
            _o1 = op1; _o2 = op2
            if isinstance(op1_type, str) and op1_type.endswith('*'):
                _h = f"%nc_pd1{self.temp_counter}"; self.temp_counter += 1
                result += f"{_h} = ptrtoint {op1_type} {op1} to i64\n  "
                _o1 = _h
            if isinstance(op2_type, str) and op2_type.endswith('*'):
                _h = f"%nc_pd2{self.temp_counter}"; self.temp_counter += 1
                result += f"{_h} = ptrtoint {op2_type} {op2} to i64\n  "
                _o2 = _h
            self.var_types[inst.dest.name] = "i64"
            return f"{result}{dest} = sdiv i64 {_o1}, {_o2}"
        # internal-ref r7: pointer + integer arith. NC string-ptrs (@.str) komen
        # als i8* door NIR; `add i8* @.str.1, 2` is illegaal. C-backend
        # semantiek: int64_t rekenkunde — ptrtoint eerst, dan integer-add.
        # (Niet GEP: het resultaat wordt downstream als I64-index gebruikt,
        # zie sort.ll idx_adj — "(int64_t)@str + 2" is een integer in C.)
        if (not is_float and inst.opcode == "add"
                and isinstance(op_type, str) and op_type.endswith('*')):
            p2i = f"%nc_pa{self.temp_counter}"
            self.temp_counter += 1
            # internal-ref r11: var_types-update (r8-mul deed dit al): het resultaat
            # is een I64-handle; zonder deze regel bleef 'i8*' staan en deed
            # de consumer-store `ptrtoint i8* %t(add-result)` op een i64.
            self.var_types[inst.dest.name] = "i64"
            return (f"{result}"
                    f"{p2i} = ptrtoint {op_type} {op1} to i64\n  "
                    f"{dest} = add i64 {p2i}, {op2}")
        if (not is_float and inst.opcode == "sub"
                and isinstance(op_type, str) and op_type.endswith('*')):
            p2i = f"%nc_pb{self.temp_counter}"
            self.temp_counter += 1
            self.var_types[inst.dest.name] = "i64"  # r11: idem add
            return (f"{result}"
                    f"{p2i} = ptrtoint {op_type} {op1} to i64\n  "
                    f"{dest} = sub i64 {p2i}, {op2}")
        # internal-ref r8: pointer * integer (string-repeat: "ab" * n, pprint.ll)
        # — mul op een pointer is illegaal; C-semantiek: int64 product.
        if (not is_float and inst.opcode == "mul"
                and isinstance(op_type, str) and op_type.endswith('*')):
            p2i = f"%nc_pm{self.temp_counter}"
            self.temp_counter += 1
            self.var_types[inst.dest.name] = "i64"
            return (f"{result}"
                    f"{p2i} = ptrtoint {op_type} {op1} to i64\n  "
                    f"{dest} = mul i64 {p2i}, {op2}")
        # internal-ref r10: string-global (@.str.N, i8*) als operand van I64-arith —
        # `add i64 @.str.4, 2` is illegaal ("global variable reference must
        # have pointer type"). C-backend semantiek: (int64_t)@str + 2.
        if not is_float and not (isinstance(op_type, str) and op_type.endswith('*')):
            for _i, _ov in ((0, op1), (1, op2)):
                if isinstance(_ov, str) and _ov.strip().startswith('@.str'):
                    _h = f"%nc_ga{self.temp_counter}"
                    self.temp_counter += 1
                    result += f"{_h} = ptrtoint i8* {_ov.strip()} to i64\n  "
                    if _i == 0:
                        op1 = _h
                    else:
                        op2 = _h
        result += f"{dest} = {llvm_op} {op_type} {op1}, {op2}"
        return result

    # =====================
    # Memory Operations
    # =====================

    def gen_load(self, inst: LoadInst, llvm_func: LLVMFunction) -> str:
        """Generate load instruction"""
        if inst is None or inst.dest is None or inst.address is None:
            return "; ERROR: null load instruction"
        
        dest = self.name_mangler.mangle(inst.dest.name)
        
        # Get the address - for loads, we want the pointer itself, not a loaded value
        # So we bypass operand_to_string which might generate extra loads
        if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            # Direct register reference - mangle it
            addr_reg = inst.address.address.name
            # internal-ref: module-globals heten @name in LLVM, niet %name
            if addr_reg in self._module_global_names:
                addr = f"@{self._mglobal(addr_reg)}"
                load_type = "i64"
                self.var_types[inst.dest.name] = load_type
                return f"{dest} = load i64, i64* {addr}"
            addr = self.name_mangler.mangle(addr_reg)
            
            # CRITICAL FIX: Check if this is a parameter (direct value, NO load needed)
            if hasattr(self, 'parameter_names') and addr_reg in self.parameter_names:
                # Parameters are values, not pointers - just copy the value
                # REGEL-072: Use parameter's actual type, not dest type
                load_type = self.var_types.get(addr_reg, self.get_operand_type(inst.dest))
                # internal-ref fix: registreer het copy-type zodat downstream stores
                # (bijv. a[i] = v met v: f64 param) weten dat dit double is.
                self.var_types[inst.dest.name] = load_type
                # internal-ref: pointer-parameters kunnen niet met integer `add`
                # gekopieerd worden (LLVM: "integer constant must have
                # integer type"). Legal: getelementptr met index 0.
                if load_type.endswith('*') and not load_type.startswith('%'):
                    return (f"{dest} = getelementptr {load_type[:-1]}, "
                            f"{load_type} {addr}, i64 0  ; copy parameter ptr")
                elif load_type.startswith('%') and load_type.endswith('*'):
                    return (f"{dest} = getelementptr {load_type[:-1]}, "
                            f"{load_type} {addr}, i32 0  ; copy parameter ptr")
                # For floats, use fadd instead of add
                if load_type in ("half", "float", "double"):
                    return f"{dest} = fadd {load_type} {addr}, 0.0  ; copy parameter value"
                else:
                    return f"{dest} = add {load_type} {addr}, 0  ; copy parameter value"
        else:
            # Fallback to normal operand conversion
            addr = self.operand_to_string(inst.address.address)

        # internal-ref (P13-klasse, Bug #48-spiegel): LoadInst met address =
        # waarde-register (NIET alloca'd, NIET param, geen global): de
        # C-backend behandelt dit als copy-through (`int64_t d = ptr_1;`).
        # Semantiek: NIR's `*p` op een i64-reg is een plain copy — LLVM
        # mag hier geen geheugen-load doen (i64* verwacht ptr-type).
        if isinstance(inst.address, MemoryRef) \
                and isinstance(inst.address.address, Register):
            ar = inst.address.address.name
            is_slot = (ar in getattr(self, 'allocated_vars', set())
                       or (hasattr(self, 'parameter_names')
                           and ar in self.parameter_names)
                       or ar in self._module_global_names
                       or ar.startswith('gep'))
            if not is_slot:
                src_ty = self.var_types.get(ar, "i64")
                if src_ty in ("i1", "i8", "i16", "i32", "i64",
                              "half", "float", "double"):
                    if src_ty in ("half", "float", "double"):
                        self.var_types[inst.dest.name] = src_ty
                        return (f"{dest} = fadd {src_ty} "
                                f"{self.name_mangler.mangle(ar)}, 0.0"
                                f"  ; copy-through (value-reg)")
                    self.var_types[inst.dest.name] = src_ty
                    return (f"{dest} = add {src_ty} "
                            f"{self.name_mangler.mangle(ar)}, 0"
                            f"  ; copy-through (value-reg)")
        
        # Get the type of what we're loading
        # REGEL-070: Use var_types from alloca to determine load type
        if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            addr_reg = inst.address.address.name
            # internal-ref r11: pointer-SLOT load (alloca i8*): het slot BEVAT
            # een pointer — laad de pointer zelf (load i8*, i8**) i.p.v.
            # een scalar. (set_description: after_l = strstr-hit + off;
            # latere GEP-bases en strlen-calls verwachten i8*.)
            if addr_reg in getattr(self, 'ptr_slot_vars', set()):
                _pt = self.var_types.get(addr_reg, 'i8*')
                self.var_types[inst.dest.name] = _pt
                _a = self.name_mangler.mangle(addr_reg)
                return (f"{dest} = load {_pt}, {_pt}* {_a}"
                        f"  ; ptr-slot load (r11)")
            # internal-ref r7d: als er een store met gecoerceerd slot-content-
            # type is geweest, is DAT het echte load-type (i64 handle in
            # een %S-alloca). Voorkomt "load %ASTNode" op een slot waar
            # "store i64 %t" is gedaan (parser.ll/nc_to_nir.ll klasse).
            _sc = self._slot_content_types.get(addr_reg)
            if _sc is not None:
                load_type = _sc
                self.var_types[inst.dest.name] = load_type
                _addr_str = self.name_mangler.mangle(addr_reg)
                if load_type == 'i64' and addr_reg in getattr(self, 'allocated_vars', set()):
                    return f"{dest} = load i64, i64* {_addr_str}  ; slot-content"
                return f"{dest} = load {load_type}, {load_type}* {_addr_str}"
            # Check if we know the type from alloca
            if addr_reg in self.var_types:
                raw_type = self.var_types[addr_reg]
                # For struct types stored as pointers, load the VALUE not a pointer-to-pointer
                # e.g. var_types['p'] = '%Point*' means p is an alloca of %Point
                # load should be: load %Point, %Point* %p (not load %Point*, %Point** %p)
                load_type = self._value_type(raw_type)
                # internal-ref: GEP-resultaat op non-struct array (i8*/i64*/f64*):
                # het GEP-adres WIJST naar elementen, dus de load haalt het
                # ELEMENT (i8/i64/f64), niet weer een pointer. _value_type
                # stript bewust geen primitieve pointers (internal-ref i8*-ret);
                # hier (load van GEP-element-adres) is één ster strippen wél
                # correct: load i8, i8* %gep i.p.v. load i8*, i8** %gep.
                if load_type.endswith('*') and not load_type.startswith('%') \
                        and getattr(inst.address, 'address', None) is not None \
                        and addr_reg.startswith('gep'):
                    base_ty = load_type[:-1]
                    if base_ty in ('i8', 'i16', 'i32', 'i64', 'f32', 'f64',
                                   'half', 'float', 'double', 'i1'):
                        load_type = base_ty
            else:
                # Fallback: try to get type from destination
                load_type = self.get_operand_type(inst.dest)
        else:
            load_type = self.get_operand_type(inst.dest)

        # CRITICAL: Store the load type for downstream instructions
        self.var_types[inst.dest.name] = load_type
        
        # Track origin: if loading from a struct alloca, remember the source
        # so call sites can pass the pointer instead of the loaded value
        if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            src_reg = inst.address.address.name
            # internal-ref (P15): slot bevat RAW DOUBLE BITS (store deed
            # bitcast double->i64 wegens i64-alloca). Load de i64 bits en
            # bitcast meteen naar double, en typeer dest als double —
            # downstream f*-opcodes/functie-calls zien dan een echte double
            # i.p.v. sitofp-op-int-bits (= -9.2e18 garbage).
            if src_reg in getattr(self, 'raw_double_slots', set()) and load_type == "i64":
                bits = f"%nc_rdl{self.temp_counter}"
                self.temp_counter += 1
                self.var_types[inst.dest.name] = "double"
                if not hasattr(self, 'gep_loaded_value_regs'):
                    self.gep_loaded_value_regs = set()
                self.gep_loaded_value_regs.add(inst.dest.name)
                # %dest moet ZELF een double zijn (downstream gebruikt die
                # naam): load de raw bits in een temp, bitcast naar dest.
                return (f"{bits} = load i64, i64* {addr}\n  "
                        f"{dest} = bitcast i64 {bits} to double"
                        f"  ; P15 raw-double load")
            if load_type.startswith('%'):
                if not hasattr(self, 'load_origin'):
                    self.load_origin = {}
                self.load_origin[inst.dest.name] = src_reg
            # internal-ref: markeer loads uit GEP-resultaten (array-element loads).
            # Deze registers houden RAW BITS: bij f*-opcode gebruik zijn dit
            # double-bits in een i64 slot -> bitcast, niet sitofp.
            if src_reg in getattr(self, 'gep_result_regs', set()):
                if not hasattr(self, 'gep_loaded_value_regs'):
                    self.gep_loaded_value_regs = set()
                self.gep_loaded_value_regs.add(inst.dest.name)

        return f"{dest} = load {load_type}, {load_type}* {addr}"

    def _mglobal(self, name):
        """internal-ref r5: module-global naam -> geldig LLVM identifier
        (enum-varianten als '(' mangled naar .gN)."""
        return getattr(self, '_module_global_mangle', {}).get(name, name)

    # internal-ref r7: generieke waarde-coercie. Cast een al-geëmitte operand-
    # string `val` met bekend type `src` naar `dst` (LLVM type string).
    # Emit cast-instructies in `lines` (list) en return de (eventueel
    # nieuwe) operand-string. Semantiek volgt de C-backend: alle NC-
    # waarden zijn int64_t; pointers zijn i64-handles; i1 is 0/1; double
    # is raw bits in i64-slots (behalve expliciete float-vars).
    _INT_W = {"i1": 1, "i8": 8, "i16": 16, "i32": 32, "i64": 64}
    _FLT_W = {"half": 16, "32": 32, "float": 32, "double": 64}

    def _norm_ptr(self, ty):
        """'ptr' (LLVM 15+ opaque) en 'i8*' zijn generieke pointers;
        normaliseer naar i8* voor cast-doeleinden."""
        if ty in ("ptr", "i8*"):
            return "i8*"
        return ty

    def _is_struct_ptr(self, ty):
        return ty.startswith('%') and ty.endswith('*')

    def _coerce(self, val, src, dst, lines, ctx=''):
        """Coerce operand `val` (type `src`) naar `dst`. Mutates lines."""
        if src == dst or dst is None or src is None:
            return val
        # String-global direct naar int: @.str.N is i8* -> ptrtoint
        if isinstance(val, str) and val.startswith('@.str') and not dst.endswith('*'):
            h = f"%nc_cS{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = ptrtoint i8* {val} to {dst}")
            return h
        s = self._norm_ptr(src)
        d = self._norm_ptr(dst)
        if s == d:
            return val
        src_ptr = s.endswith('*')
        dst_ptr = d.endswith('*')
        # --- pointer <-> int (handle) ---
        if src_ptr and not dst_ptr and dst not in self._FLT_W:
            # internal-ref r8: %-T* -> %-T (by-value): dit is een element-copy,
            # dus een load van de struct op die pointer (array-element naar
            # struct-slot in ffi.nc). ptrtoint naar struct-type is illegaal.
            if dst.startswith('%') and s == dst + '*':
                h = f"%nc_cl{self.temp_counter}"
                self.temp_counter += 1
                lines.append(f"{h} = load {dst}, {dst}* {val}")
                return h
            # NOO-3860 (ronde 2): pointer van een ANDER type naar struct
            # by-value (i8* -> %Type, repl/typecheck): ptrtoint naar
            # struct-type is illegaal. Via i64-handle: inttoptr naar
            # dst*, dan load.
            if dst.startswith('%'):
                _h = f"%nc_ps{self.temp_counter}"; self.temp_counter += 1
                lines.append(f"{_h} = ptrtoint {s} {val} to i64")
                _p = f"%nc_ps{self.temp_counter}"; self.temp_counter += 1
                lines.append(f"{_p} = inttoptr i64 {_h} to {dst}*")
                _l = f"%nc_ps{self.temp_counter}"; self.temp_counter += 1
                lines.append(f"{_l} = load {dst}, {dst}* {_p}")
                return _l
            if dst == "i1":
                # ptr -> bool: niet-null test (C: (int64_t)p != 0)
                h = f"%nc_ci{self.temp_counter}"
                self.temp_counter += 1
                lines.append(f"{h} = icmp ne {s} {val}, null")
                return h
            h = f"%nc_cp{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = ptrtoint {s} {val} to {dst}")
            return h
        # NOO-3860: pointer -> float: ptrtoint naar i64, dan sitofp.
        if src_ptr and dst in self._FLT_W:
            h = f"%nc_pf{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = ptrtoint {s} {val} to i64")
            h2 = f"%nc_pf{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h2} = sitofp i64 {h} to {dst}")
            return h2
        if dst_ptr and not src_ptr:
            if val.strip() in ("0", "null"):
                return "null"
            # NOO-3860: float -> pointer: eerst bitcast naar i64 (raw bits),
            # dan inttoptr. inttoptr op double is illegaal (yaml.nc).
            if src in self._FLT_W:
                _b = f"%nc_cf{self.temp_counter}"
                self.temp_counter += 1
                lines.append(f"{_b} = bitcast {src} {val} to i64")
                h = f"%nc_ch{self.temp_counter}"
                self.temp_counter += 1
                lines.append(f"{h} = inttoptr i64 {_b} to {d}")
                return h
            # internal-ref r8: by-value STRUCT -> pointer (bijv. %Box -> %Box*).
            # inttoptr werkt niet op struct-typen (alleen ints). De waarde
            # zit in een register (call-result of load) — spilling naar een
            # temp-stack-slot is de enige legale route; gebruik het adres.
            if src.startswith('%') and not src.startswith('%.'):
                slot = f"%nc_sv{self.temp_counter}"
                self.temp_counter += 1
                lines.append(f"{slot} = alloca {src}, i64 1")
                lines.append(f"store {src} {val}, {src}* {slot}")
                return slot
            h = f"%nc_ch{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = inttoptr {src} {val} to {d}")
            return h
        # --- int <-> int ---
        if src in self._INT_W and dst in self._INT_W:
            if self._INT_W[src] < self._INT_W[dst]:
                op = "zext" if src == "i1" else "sext"
            else:
                op = "trunc"
            h = f"%nc_cn{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = {op} {src} {val} to {dst}")
            return h
        # --- float <-> int ---
        if src in self._FLT_W and dst in self._INT_W:
            if dst == "i1":
                # float -> bool: fcmp une 0.0 (C: (int64_t)(d != 0.0))
                h = f"%nc_cf{self.temp_counter}"
                self.temp_counter += 1
                lines.append(f"{h} = fcmp one {src} {val}, 0.0")
                return h
            h = f"%nc_cf{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = fptosi {src} {val} to {dst}")
            return h
        if src in self._INT_W and dst in self._FLT_W:
            h = f"%nc_cs{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = sitofp {src} {val} to {dst}")
            return h
        # --- float <-> float ---
        if src in self._FLT_W and dst in self._FLT_W:
            op = "fpext" if self._FLT_W[src] < self._FLT_W[dst] else "fptrunc"
            h = f"%nc_cw{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = {op} {src} {val} to {dst}")
            return h
        # --- struct-ptr <-> struct-ptr (bitcast) ---
        if src_ptr and dst_ptr:
            h = f"%nc_cb{self.temp_counter}"
            self.temp_counter += 1
            lines.append(f"{h} = bitcast {s} {val} to {d}")
            return h
        # --- struct-by-value <-> iets anders: via generieke pointer.
        # NC semantiek: een %S-waarde IS zijn handle (C-backend pakt
        # structs als int64_t handle). %S -> i64: bitcastachtige? Nee:
        # een by-value struct-register bestaat niet als int; de enige
        # legale route is: store naar mem + ptrtoint, maar dat kan hier
        # niet. Fallback: geef de waarde onaangetast terug — call-sites
        # die %S ontvangen van een callee moeten gelukkig %S doorgeven.
        return val

    def gen_store(self, inst: StoreInst, llvm_func: LLVMFunction) -> str:
        """Generate store instruction"""
        if inst is None or inst.value is None or inst.address is None:
            return "; ERROR: null store instruction"
        
        # Clear pending instructions first
        pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []
        
        # Check if value is a CallInst - must generate it first
        if isinstance(inst.value, CallInst):
            # Generate the call first
            call_result = self.gen_call(inst.value, llvm_func)
            # internal-ref r15: VOID-call als store-value (concurrent.ll
            # `self.queue.push(item)`): gen_call emit `call void @push`
            # zonder resultaat-reg (dest is gedropt, var_types=void); de
            # NIR StoreInst is het residu van de method-call lowering.
            # Een `store void` is illegaal — de call zelf is het
            # statement; store hem niet.
            _cd = getattr(inst.value, 'dest', None)
            if (_cd is not None
                    and self.var_types.get(_cd.name) == "void") \
                    or 'call void' in call_result.splitlines()[-1]:
                return call_result
            # The call stores its result in a temp register
            # Now we need to store that temp to the address
            # Get the call's destination register
            call_dest = inst.value.dest
            if call_dest:
                value_to_store = self.name_mangler.mangle(call_dest.name)
                store_type = self.var_types.get(call_dest.name, "i64")
            else:
                value_to_store = "0"
                store_type = "i64"
            
            # For the address, use the original pointer (not loaded value)
            if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                addr_name = inst.address.address.name
                addr = self.name_mangler.mangle(addr_name)
            else:
                addr = self.operand_to_string(inst.address)
            
            # Return call + store
            # internal-ref r12: ptr-SLOT target (alloca %S*/i8*): het call-result
            # (i64-handle) moet naar pointer-type ge-coerce'd worden —
            # `let found: *SqlRow = null_ptr()` met r12-box. inttoptr naar
            # het slot-type, dan pas storen (spiegel van r11 ptr-slot store).
            _rv_name = None
            if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                _rv_name = inst.address.address.name
            if _rv_name is not None and _rv_name in getattr(self, 'ptr_slot_vars', set()):
                _rv_slot = self.var_types.get(_rv_name, 'i8*')
                if _rv_slot.endswith('*'):
                    _rv_lines = []
                    _rv_val = value_to_store
                    if store_type != _rv_slot:
                        _rv_val = self._coerce(value_to_store, store_type, _rv_slot, _rv_lines, 'callinit')
                    _rv_pre = '\n'.join('  ' + ln for ln in _rv_lines)
                    if _rv_pre:
                        _rv_pre += '\n  '
                    return (f"{call_result}\n  " + _rv_pre +
                            f"store {_rv_slot} {_rv_val}, {_rv_slot}* {addr}")
            # NOO-3860: adres-register is een i64-waarde (cast van een
            # geladen element), geen pointer — inttoptr naar store_type*
            # vóór de store (argparse.nc: store i64 %t, i64* %cast_874).
            _addr_pre = ''
            if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                _at = self.var_types.get(inst.address.address.name)
                if _at and not _at.endswith('*'):
                    _h = f"%nc_ia{self.temp_counter}"; self.temp_counter += 1
                    _addr_pre = f"{_h} = inttoptr {_at} {addr} to {store_type}*\n  "
                    addr = _h
            elif isinstance(inst.address, Register):
                # NOO-3860 r2: direct Register-adres (argparse: %cast_874, i64)
                _at = self.var_types.get(inst.address.name)
                if _at and not _at.endswith('*'):
                    _h = f"%nc_ia{self.temp_counter}"; self.temp_counter += 1
                    _addr_pre = f"{_h} = inttoptr {_at} {addr} to {store_type}*\n  "
                    addr = _h
            else:
                # NOO-3860 r2: adres via operand_to_string (nested cast) —
                # als het geëmite register een int-type draagt, inttoptr.
                _am = re.fullmatch(r'%([\w.$-]+)', (addr or '').strip())
                if _am:
                    _at = self.var_types.get(_am.group(1))
                    if _at and not _at.endswith('*'):
                        _h = f"%nc_ia{self.temp_counter}"; self.temp_counter += 1
                        _addr_pre = f"{_h} = inttoptr {_at} {addr} to {store_type}*\n  "
                        addr = _h
            return f"{call_result}\n{_addr_pre}store {store_type} {value_to_store}, {store_type}* {addr}"
        
        # Normal store (not a call)
        # For the address, use the original pointer (not loaded value)
        if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            addr_name = inst.address.address.name
            # internal-ref: module-global target -> @name
            if addr_name in self._module_global_names:
                addr = f"@{self._mglobal(addr_name)}"
            else:
                addr = self.name_mangler.mangle(addr_name)
        else:
            addr = self.operand_to_string(inst.address)

        # internal-ref: array-buffer als waarde = pointer-as-handle opslaan
        # (C-backend: *a = (int64_t)arr). LLVM: ptrtoint naar i64.
        if isinstance(inst.value, Register) and \
                getattr(inst.value, 'name', None) in getattr(self, 'array_buffer_vars', set()):
            val_name = inst.value.name
            val = self.name_mangler.mangle(val_name)
            h = f"%nc_ptr{self.temp_counter}"
            self.temp_counter += 1
            # internal-ref: boxing/init store — dst-slot bevat nu een handle.
            _bx_dst = None
            if isinstance(inst.address, Register):
                _bx_dst = inst.address.name
            elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                _bx_dst = inst.address.address.name
            if _bx_dst and not _bx_dst.startswith('gep'):
                if not hasattr(self, '_boxed_slot_size'):
                    self._boxed_slot_size = {}
                self._boxed_slot_size[_bx_dst] = getattr(self, '_alloc_bytes', {}).get(val_name, 16)
            return (f"{h} = ptrtoint i64* {val} to i64\n  "
                    f"store i64 {h}, i64* {addr}")
        # internal-ref Fix B: value = Register met BOXED slot (bevat struct/
        # array-handle) -> dst krijgt een SHALLOW CLONE (C-backend
        # internal-ref-pariteit): load handle -> inttoptr -> malloc -> memcpy
        # -> nieuwe handle -> store. Zonder clone: aliasing (m1=99).
        if isinstance(inst.value, Register):
            _v929 = inst.value.name
            if _v929 in getattr(self, '_boxed_slot_size', {}) \
                    and _v929 not in getattr(self, 'parameter_names', set()):
                _b_dst = None
                if isinstance(inst.address, Register):
                    _b_dst = inst.address.name
                elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                    _b_dst = inst.address.address.name
                if (_b_dst is not None and _b_dst != _v929
                        and not _b_dst.startswith('gep')
                        and _b_dst not in getattr(self, 'array_buffer_vars', set())
                        and _b_dst not in getattr(self, 'struct_buffer_vars', set())
                        and _b_dst not in getattr(self, 'parameter_names', set())):
                    _sz = self._boxed_slot_size[_v929]
                    _bl = f"%nc_bl{self.temp_counter}"; self.temp_counter += 1
                    _bo = f"%nc_bo{self.temp_counter}"; self.temp_counter += 1
                    _clone = f"%nc_clone{self.temp_counter}"; self.temp_counter += 1
                    _ch = f"%nc_ch{self.temp_counter}; internal-ref"  # marker
                    _ch = f"%nc_ch{self.temp_counter}"
                    self.temp_counter += 1
                    _src_ptr = self.name_mangler.mangle(_v929)
                    self._boxed_slot_size[_b_dst] = _sz
                    return (
                        f"  {_bl} = load i64, i64* {_src_ptr}\n"
                        f"  {_bo} = inttoptr i64 {_bl} to i8*\n"
                        f"  {_clone} = call i8* @malloc(i64 {_sz})\n"
                        f"  call void @llvm.memcpy.p0i8.p0i8.i64(i8* {_clone}, i8* {_bo}, i64 {_sz}, i1 false)\n"
                        f"  {_ch} = ptrtoint i8* {_clone} to i64\n"
                        f"  store i64 {_ch}, i64* {addr}")

        # internal-ref Fix B: copy-store src=BOXED SLOT -> dst=handle-slot =
        # SHALLOW CLONE (C-backend internal-ref-pariteit). src bevat een handle;
        # zonder clone deelt dst de buffer (aliasing: m1=99 i.p.v. 1).
        # Clone: load handle -> inttoptr -> malloc -> memcpy -> nieuwe
        # handle -> store. Geneste pointer-velden blijven GEDEELD (m6=42),
        # top-level onafhankelijk (m3b=742). GEP-doelen overslaan (veld-
        # store van een handle = legale nested share).
        if isinstance(inst.value, MemoryRef) and isinstance(inst.value.address, Register):
            _b_src = inst.value.address.name
            if _b_src in getattr(self, '_boxed_slot_size', {}):
                _b_dst = None
                if isinstance(inst.address, Register):
                    _b_dst = inst.address.name
                elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                    _b_dst = inst.address.address.name
                if (_b_dst is not None and _b_dst != _b_src
                        and not _b_dst.startswith('gep')
                        and _b_dst not in getattr(self, 'array_buffer_vars', set())
                        and _b_dst not in getattr(self, 'struct_buffer_vars', set())
                        and _b_src not in getattr(self, 'parameter_names', set())
                        and _b_dst not in getattr(self, 'parameter_names', set())):
                    _sz = self._boxed_slot_size[_b_src]
                    _bl = f"%nc_bl{self.temp_counter}"; self.temp_counter += 1
                    _bo = f"%nc_bo{self.temp_counter}"; self.temp_counter += 1
                    _clone = f"%nc_clone{self.temp_counter}"; self.temp_counter += 1
                    _ch = f"%nc_ch{self.temp_counter}"; self.temp_counter += 1
                    _src_ptr = self.name_mangler.mangle(_b_src)
                    _pre = '\n'.join(pending) + '\n' if pending else ''
                    self._boxed_slot_size[_b_dst] = _sz
                    return (_pre +
                            f"  {_bl} = load i64, i64* {_src_ptr}\n"
                            f"  {_bo} = inttoptr i64 {_bl} to i8*\n"
                            f"  {_clone} = call i8* @malloc(i64 {_sz})\n"
                            f"  call void @llvm.memcpy.p0i8.p0i8.i64(i8* {_clone}, i8* {_bo}, i64 {_sz}, i1 false)\n"
                            f"  {_ch} = ptrtoint i8* {_clone} to i64\n"
                            f"  store i64 {_ch}, i64* {addr}")

        # For the value - always load the value, not the pointer
        if isinstance(inst.value, MemoryRef) and isinstance(inst.value.address, Register):
            value_reg = inst.value.address.name
            # Check if this is a parameter (already a value)
            if hasattr(self, 'parameter_names') and value_reg in self.parameter_names:
                # Parameter is already a value, use directly.
                # internal-ref fix: param-type uit var_types (f64 param -> double),
                # was hardcoded "i64" -> "store i64 %double" type-mismatch.
                value = self.name_mangler.mangle(value_reg)
                store_type = self.var_types.get(value_reg, "i64")
            else:
                # Local variable - need to load the value first
                value = self.operand_to_string(inst.value)
                store_type = self.get_operand_type(inst.value)
                # internal-ref r5: get_operand_type(MemoryRef) valt door naar
                # default "i64" — het inner register wordt genegeerd. Als
                # het register een bekend EMITTED pointer-type heeft
                # (GEP-resultaat "i64*"/"%X*"), neem dat over zodat het
                # r5 ptrtoint-blok hieronder de handle-conversie doet.
                if store_type == "i64":
                    vt = self.var_types.get(value_reg)
                    if vt is not None and vt.endswith('*'):
                        store_type = vt
                # internal-ref Fix A: value = struct-BUFFER (alloca %S): de
                # pointer zelf is de waarde. operand_to_string deed
                # `load %S, %S* %buf` (leest veld 0!). t7: veld 0 = 9 werd
                # als pointer gebruikt -> SEGV. Emit ptrtoint van de alloca.
                if value_reg in getattr(self, 'struct_buffer_vars', set()) \
                        and value_reg not in getattr(self, 'parameter_names', set()):
                    _sty = self.var_types.get(value_reg, '')
                    if _sty.startswith('%') and _sty.endswith('*'):
                        _h = f"%nc_ptr{self.temp_counter}"
                        self.temp_counter += 1
                        self.pending_instructions.append(
                            f"  {_h} = ptrtoint {_sty} {self.name_mangler.mangle(value_reg)} to i64")
                        value = _h
                        store_type = "i64"
                        # internal-ref: boxing via MemoryRef-struct-buffer
                        _fa_dst = None
                        if isinstance(inst.address, Register):
                            _fa_dst = inst.address.name
                        elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                            _fa_dst = inst.address.address.name
                        if _fa_dst and not _fa_dst.startswith('gep'):
                            if not hasattr(self, '_boxed_slot_size'):
                                self._boxed_slot_size = {}
                            self._boxed_slot_size[_fa_dst] = getattr(self, '_alloc_bytes', {}).get(value_reg, 16)
        else:
            # Normal value - do operand conversion
            value = self.operand_to_string(inst.value)
            store_type = self.get_operand_type(inst.value)
            # internal-ref r15: void-waarde (Register gedefinieerd door een
            # void-call; gen_call dropt dest en markeert var_types=void).
            # `store void ...` is illegaal — skip de store, de call zelf
            # was het statement (concurrent.ll self.queue.push / threads).
            if store_type == "void":
                _pv = getattr(self, 'pending_instructions', [])
                self.pending_instructions = []
                _r = '\n'.join(pending + _pv)
                return _r if _r else "; void store skipped"

        # Get any pending instructions generated by value conversion
        new_pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        # Build result: emit pending instructions first, then store
        all_pending = pending + new_pending
        result = '\n'.join(all_pending) + '\n' if all_pending else ''

        # internal-ref r11: pointer-SLOT store (alloca i8*): het slot BEVAT een
        # pointer — coerce de waarde naar het pointer-type (i64-handle ->
        # inttoptr; ptr blijft ptr) i.p.v. trunc naar pointee-i8. Spiegel
        # van de r11 ptr-slot load (set_description after_l e.a.).
        _ps_rn = None
        if isinstance(inst.address, Register):
            _ps_rn = inst.address.name
        elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            _ps_rn = inst.address.address.name
        if _ps_rn is not None and _ps_rn in getattr(self, 'ptr_slot_vars', set()):
            _ps_slot = self.var_types.get(_ps_rn, 'i8*')
            if _ps_slot.endswith('*'):
                _ps_lines = []
                _ps_val = value
                if store_type != _ps_slot:
                    _ps_val = self._coerce(value, store_type, _ps_slot, _ps_lines)
                # internal-ref: integer-literal (NC `task = 0` null-init) naar
                # pointer-slot -> `null` emit, geen `store i64* 0, i64** %t`
                # (clang: "integer constant must have integer type").
                if _ps_val.strip().lstrip('-').isdigit():
                    _ps_val = 'null'
                self._slot_content_types[_ps_rn] = _ps_slot
                _pre_ps = '\n'.join('  ' + ln for ln in _ps_lines)
                if _pre_ps:
                    _pre_ps += '\n  '
                return (result + _pre_ps
                        + f"store {_ps_slot} {_ps_val}, {_ps_slot}* {addr}")


        # internal-ref r9: struct-slot store met i64-waarde (arith op struct-
        # handles, bigint.ll: %t_257 = sdiv i64 ...; store -> %BigInt* slot).
        # Semantiek: struct { i64 } — wrap de handle via insertvalue.
        _ar2 = None
        if isinstance(inst.address, Register):
            _ar2 = inst.address.name
        elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            _ar2 = inst.address.address.name
        if _ar2 is not None and store_type == "i64":
            _dp = self.var_types.get(_ar2, "i64")
            if _dp.startswith('%') and not _dp.endswith('*'):
                _vh = f"%nc_iv{self.temp_counter}"
                self.temp_counter += 1
                return result + (
                    f"{_vh} = insertvalue {_dp} poison, i64 {value}, 0\n  "
                    f"store {_dp} {_vh}, {_dp}* {addr}")

        # internal-ref r5 (struct-assignment, mass-compile ptr-vs-X): de waarde
        # is een POINTER (GEP-resultaat / geproduceerd met pointer-type,
        # store_type eindigt op '*') maar het doel-slot is een i64-handle.
        # C-backend semantiek: alles is int64_t — ptrtoint de pointer naar
        # i64 vóór de store. Zonder dit: "defined with type 'ptr' but
        # expected 'i64'" (bigint.ll e.a.).
        if store_type.endswith('*') and not store_type.startswith('%'):
            _arname = None
            if isinstance(inst.address, Register):
                _arname = inst.address.name
            elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                _arname = inst.address.address.name
            dest_pointee = None
            if _arname is not None:
                dp = self.var_types.get(_arname, "i64")
                if dp.endswith('*'):
                    dp = dp[:-1]
                dest_pointee = dp
            if dest_pointee == "i64" or dest_pointee is None:
                h = f"%nc_p2i{self.temp_counter}"
                self.temp_counter += 1
                return result + (
                    f"{h} = ptrtoint {store_type} {value} to i64\n  "
                    f"store i64 {h}, i64* {addr}")

        # internal-ref fix: GEP-address (array element store) — reconcile het
        # store-type met het pointee-type van de GEP-dest. var_types houdt
        # voor GEP-resultaten "double*"/"i64*" bij; een f64-array store moet
        # "store double %v, double* %gep" zijn, niet "store i64".
        # Adres kan MemoryRef(Register) zijn (typisch voor NIR stores).
        addr_reg_name = None
        if isinstance(inst.address, Register):
            addr_reg_name = inst.address.name
        elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            addr_reg_name = inst.address.address.name
        if addr_reg_name is not None:
            pointee = self.var_types.get(addr_reg_name, "i64")
            if pointee.endswith("*"):
                pointee = pointee[:-1]
            if store_type != pointee:
                # internal-ref r9: struct-VALUE (load/call-result) storen naar
                # i64-handle slot (GEP veld-0): extractvalue 0 -> i64.
                if pointee == "i64" and store_type.startswith('%') \
                        and not store_type.endswith('*'):
                    _eh = f"%nc_ev{self.temp_counter}"
                    self.temp_counter += 1
                    _pre = [f"{_eh} = extractvalue {store_type} {value}, 0"]
                    # internal-ref r10: field-0 kan i1/double/ptr zijn — coerce
                    _v2, _extra = self._field0_to_i64(_eh, store_type)
                    _pre.extend(_extra)
                    return result + '\n'.join('  ' + ln for ln in _pre) \
                        + f"\n  store i64 {_v2}, i64* {addr}"
                if pointee == "double" and store_type == "i64":
                    # internal-ref: waarde is int64, slot is double. Kies op
                    # POLARITEIT zoals de C-backend (_float_arg):
                    # - raw-double-bits-bronnen (raw_double_slots /
                    #   gep_loaded_value_regs): bitcast (bits zijn al double)
                    # - echte int (param/teller/literal): sitofp conversie.
                    # Voorheen werd ALTIJD bitcast ge-emit — `let wf: float = w`
                    # in een fn-body storede int-bits als double (2 →
                    # 9.88131e-324) en elke deling erdoor werd inf.
                    _v1039 = value.strip()
                    _is_raw_bits = _v1039.lstrip('%') in getattr(self, 'raw_double_slots', set()) or \
                        _v1039.lstrip('%') in getattr(self, 'gep_loaded_value_regs', set())
                    bc = f"%nc_sc{self.temp_counter}"
                    self.temp_counter += 1
                    if _is_raw_bits:
                        return result + f"{bc} = bitcast i64 {value} to double\n  store double {bc}, double* {addr}"
                    return result + f"{bc} = sitofp i64 {value} to double\n  store double {bc}, double* {addr}"
                elif pointee == "i64" and store_type == "double":
                    # Waarde is double, slot is int: bitcast double -> i64
                    bc = f"%nc_sc{self.temp_counter}"
                    self.temp_counter += 1
                    # internal-ref (P15): slot bevat nu RAW DOUBLE BITS — markeer
                    # zodat loads bitcasten i.p.v. sitofp (semantiek C-backend:
                    # union {i64; double} slots).
                    if not hasattr(self, 'raw_double_slots'):
                        self.raw_double_slots = set()
                    if addr_reg_name:
                        self.raw_double_slots.add(addr_reg_name)
                    return result + f"{bc} = bitcast double {value} to i64\n  store i64 {bc}, i64* {addr}"
                # internal-ref fase 2 (17 aug): float<->double breedte-menging.
                # sumf32: %t_32 is double (widest-wins), %s-slot is double
                # maar f32-arrays storen float. fpext/fptrunc naar pointee.
                elif pointee in ("double", "float", "half") and \
                        store_type in ("double", "float", "half"):
                    _rank = {"half": 0, "float": 1, "double": 2}
                    bc = f"%nc_sc{self.temp_counter}"
                    self.temp_counter += 1
                    if _rank[pointee] > _rank[store_type]:
                        cast_op = "fpext"
                    else:
                        cast_op = "fptrunc"
                    return result + (f"{bc} = {cast_op} {store_type} {value}"
                                     f" to {pointee}\n  "
                                     f"store {pointee} {bc}, {pointee}* {addr}")

        # Type reconciliation: if the value type differs from the alloca type,
        # bitcast to match the alloca. This handles the case where the NIR
        # alloc_type is i64 but the value is double (float array arithmetic).
        # BUT: if the value is an ArithmeticInst whose operands are from float
        # arrays (get on float_arrays), upgrade the alloca to double instead.
        if isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            addr_var_name = inst.address.address.name
            alloca_type = self.var_types.get(addr_var_name, "i64")

            # Check if the store value is float (from float array arithmetic)
            if alloca_type == "i64":
                # Deep check: is this value derived from float arrays?
                val_is_float = self._is_float_derived(inst.value)
                if val_is_float:
                    # Upgrade alloca to double: change var_types so future loads use double
                    self.var_types[addr_var_name] = "double"
                    # Re-emit alloca as double (too late for alloca line, so use store+load trick)
                    # Actually we can't change the alloca. Instead store the double directly.
                    # We need to bitcast to i64 and store as i64 (bit pattern).
                    # The load will load i64, and at return time we need to know it's float.
                    # Mark this var as float for return handling.
                    if not hasattr(self, 'float_vars'):
                        self.float_vars = set()
                    self.float_vars.add(addr_var_name)
                    store_type = "double"
                    # Can't change alloca from i64 to double at this point.
                    # Bitcast double → i64 and store as i64. Float_vars tracking
                    # ensures return converts i64 bit pattern back to int.
                    bc = f"%nc_sc{self.temp_counter}"
                    self.temp_counter += 1
                    return result + f"{bc} = bitcast double {value} to i64\n  store i64 {bc}, i64* {addr}"

            if store_type != alloca_type:
                if store_type == "double" and alloca_type == "i64":
                    bc = f"%nc_sc{self.temp_counter}"
                    self.temp_counter += 1
                    return result + f"{bc} = bitcast double {value} to i64\n  store i64 {bc}, i64* {addr}"
                elif store_type == "i64" and alloca_type == "double":
                    bc = f"%nc_sc{self.temp_counter}"
                    self.temp_counter += 1
                    return result + f"{bc} = bitcast i64 {value} to {op_type}\n  store double {bc}, double* {addr}"

        # internal-ref: narrow-int store (i1/i8/i16/i32) naar een PLAT i64-slot.
        # De C-backend promoot impliciet (int64_t c = s[i]); de LLVM-generator
        # emitte `store i8` in een 8-byte alloca -> 7 bytes blijven
        # ongeinitïaliseerde rommel en elke latere i64-load leest garbage
        # (bewezen: sql_iequals_str in de standalone NDB-exe — keyword-lookup
        # "table"=0, iequals(w,w)=0, char-dump wel gezond). Widening naar het
        # slot-type: sext voor signed narrow ints, zext voor i1. GEP-adressen
        # (byte-array element stores) en pointer-slots vallen buiten deze
        # guard: die MOETEN smal blijven (var_types is daar "i8*" e.d.).
        if store_type in ("i1", "i8", "i16", "i32"):
            _nx_rn = None
            if isinstance(inst.address, Register):
                _nx_rn = inst.address.name
            elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                _nx_rn = inst.address.address.name
            if _nx_rn is not None and not _nx_rn.startswith('gep') \
                    and self.var_types.get(_nx_rn) == "i64" \
                    and _nx_rn not in getattr(self, 'parameter_names', set()):
                _nx_op = "zext" if store_type == "i1" else "sext"
                _nx = f"%nc_nx{self.temp_counter}"
                self.temp_counter += 1
                self._slot_content_types[_nx_rn] = "i64"
                return result + (
                    f"{_nx} = {_nx_op} {store_type} {value} to i64\n  "
                    f"store i64 {_nx}, i64* {addr}")

        # internal-ref r7: laatste generieke reconcile. Slot-pointee (uit
        # var_types van het adres-register) vs waarde-type: coerce de
        # waarde naar het pointee-type (C-backend: alles int64_t, struct-
        # slots krijgen handles). Dekt: i64 -> %S-slot (queue_module),
        # i8 -> i64-slot, i1 <-> i64, string-globals naar i64-slots,
        # double -> %S-slot, etc.
        _addr_rn = None
        if isinstance(inst.address, Register):
            _addr_rn = inst.address.name
        elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
            _addr_rn = inst.address.address.name
        if _addr_rn is not None:
            _slot_ty = self.var_types.get(_addr_rn)
            if _slot_ty and _slot_ty.endswith('*'):
                _pointee = _slot_ty[:-1]
                _val_ty = store_type
                if isinstance(inst.value, Register) and inst.value.name in self.var_types:
                    _val_ty = self.var_types[inst.value.name]
                if isinstance(value, str) and value.startswith('@.str'):
                    _val_ty = 'i8*'
                if _val_ty != _pointee and _pointee:
                    coerce_lines = []
                    new_val = self._coerce(value, _val_ty, _pointee, coerce_lines)
                    if coerce_lines:
                        for cl in coerce_lines:
                            result += cl + '\n  '
                        result += f"store {_pointee} {new_val}, {_pointee}* {addr}"
                        # internal-ref r7d: registreer het SLOT-CONTENT type zodat
                        # latere loads weten wat er echt in zit (i64 handle
                        # in een %S-slot, i.p.v. de struct-typerende load).
                        self._slot_content_types[_addr_rn] = _pointee
                        return result

        # internal-ref: integer-literal (NC `task = 0` null-init) naar pointer-
        # slot -> `null` emit, geen `store i64* 0, i64** %t` (clang: integer
        # constant must have integer type).
        # NOO-3860 r2: adres-register is een int-waarde (argparse: %cast_874
        # i64 uit een bitcast) maar de store verwacht een pointer — inttoptr.
        # Alloca-registers zijn echte pointers (allocated_vars), sla die over.
        if _addr_rn is not None and _addr_rn not in getattr(self, 'allocated_vars', set()):
            _at2 = self.var_types.get(_addr_rn)
            if _at2 and not _at2.endswith('*'):
                _h = f"%nc_ia{self.temp_counter}"; self.temp_counter += 1
                result += f"{_h} = inttoptr {_at2} {addr} to {store_type}*\n  "
                addr = _h
        if store_type.endswith('*') and value.strip().lstrip('-').isdigit():
            value = 'null'
        result += f"store {store_type} {value}, {store_type}* {addr}"
        # internal-ref r7d: slot-content ook bij de default-store registreren
        if _addr_rn is not None and store_type:
            self._slot_content_types[_addr_rn] = store_type
        return result

    def _is_float_derived(self, value) -> bool:
        """Recursively check if a NIR value is derived from float arrays."""
        # Direct float type
        if self.get_operand_type(value) == "double":
            return True
        # ArithmeticInst: check operands
        if hasattr(value, 'operand1') and hasattr(value, 'operand2'):
            return self._is_float_derived(value.operand1) or self._is_float_derived(value.operand2)
        # CallInst to get() on a float array
        if isinstance(value, CallInst) and value.function.name in ('get', 'get64'):
            ptr_arg = value.arguments[0] if value.arguments else None
            ptr_name = getattr(ptr_arg, 'name', '') if hasattr(ptr_arg, 'name') else ''
            if ptr_name in getattr(self, 'float_arrays', set()):
                return True
        return False

    def gen_alloc(self, inst: AllocInst, llvm_func: LLVMFunction) -> str:
        """Generate allocation instruction"""
        # internal-ref r4: tweede declaratie van dezelfde var-naam binnen één
        # functie (bijv. twee `for (entry in obj)` loops) hergebruikte via
        # de mangler-cache dezelfde %naam -> "multiple definition of local
        # value named 'entry'". Schaduwing = nieuwe mangled naam; uses in
        # vervolginstructies resolven via name_mapping naar de nieuwste.
        if inst.dest.name in self.name_mangler.name_mapping:
            self.name_mangler.name_mapping.pop(inst.dest.name)
        dest = self.name_mangler.mangle(inst.dest.name)

        # Track that this variable is allocated (needs load when used)
        if not hasattr(self, 'allocated_vars'):
            self.allocated_vars = set()
        self.allocated_vars.add(inst.dest.name)

        # internal-ref: array-buffer allocs (size > 8) zijn direct GEP-baar.
        # De C-backend behandelt deze dest ook als de buffer zelf
        # (nc_to_c: int64_t* arr = calloc(1, size)). Registreer als
        # array zodat gen_gep de base niet eerst laadt.
        size_val = 1
        if inst.size is not None and getattr(inst.size, 'value', None):
            try:
                size_val = int(inst.size.value)
            except (TypeError, ValueError):
                size_val = 1
        is_array_buffer = size_val > 8
        if not hasattr(self, 'array_buffer_vars'):
            self.array_buffer_vars = set()
        if is_array_buffer:
            self.array_buffer_vars.add(inst.dest.name)
            self.var_types[inst.dest.name] = "i64*"
            # internal-ref: alloc-grootte (bytes) voor boxed-slot tracking
            if not hasattr(self, '_alloc_bytes'):
                self._alloc_bytes = {}
            self._alloc_bytes[inst.dest.name] = size_val

        # Determine type to allocate
        # Check if this variable was identified as float in the pre-scan
        # internal-ref r14: float_vars is een MODULE-brede name-set; een pointer-
        # alloc (var stmt: *ASTNode) met een naam die elders als float
        # leeft (andere functie) kreeg `alloca double` -> latere
        # store %ASTNode* / while-cond load double = invalid casts
        # (validator.ll convert_for_statement). Pointer-allocs zijn NOOIT
        # float: alloc_type heeft voorrang boven de pre-scan.
        if inst.dest.name in getattr(self, 'float_vars', set()) \
                and not isinstance(inst.alloc_type, PointerType) \
                and not (inst.alloc_type is None and is_array_buffer):
            llvm_type = "double"
            self.var_types[inst.dest.name] = "double"
        elif inst.alloc_type:
            # internal-ref: PointerType = pointer-SLOT (1 i64-slot dat een handle
            # bevat), GEEN struct-value-buffer. *MemoryBlock moet dus
            # `alloca %MemoryBlock*` zijn (load'baar), niet `alloca
            # %MemoryBlock` (4-slot value). StructType (by-value) blijft
            # een value-buffer. map_type geeft voor beide al de juiste
            # string (%S* resp. i64-achtige); alleen de "strip *"-regel
            # voor struct-buffers mag hier niet op pointer-slots slaan.
            # internal-ref r15: smalle-int allocs (i8/i16/i32) zijn GEEN
            # smalle slots — de C-backend compileert ze als int64_t
            # (int64_t hex = 0 voor `var hex: int8[8]`; alle arr_loads
            # zijn i64-handles). alloca i8 gaf 'load i8, i8* %hex' waar
            # inttoptr-GEP-bases een volledige i64-handle verwachten
            # (sext kapte de pointer af) en ret/store-paden mismatchten.
            # Uniform i64-slot, zelfde semantiek als C.
            _at_cls = type(inst.alloc_type).__name__
            if _at_cls == 'PrimitiveTypeNode' and \
                    getattr(inst.alloc_type, 'primitive', None) in ('I8', 'I16', 'I32'):
                llvm_type = "i64"
                self.var_types[inst.dest.name] = "i64"
            else:
                at = inst.alloc_type
                is_ptr_slot = isinstance(at, PointerType)
                llvm_type = self.type_mapper.map_type(at)
                if not is_ptr_slot and llvm_type.startswith("%") and llvm_type.endswith("*"):
                    llvm_type = llvm_type[:-1]  # value-buffer: allocate de struct zelf
                # Track the type for this variable (keep as pointer type for loads)
                self.var_types[inst.dest.name] = self.type_mapper.map_type(at)
                # internal-ref: registreer pointer-slots expliciet zodat gen_gep ze
                # eerst load't (handle -> inttoptr) i.p.v. de alloca direct als
                # struct-base te gebruiken.
                if is_ptr_slot and not hasattr(self, 'ptr_slot_vars'):
                    self.ptr_slot_vars = set()
                if is_ptr_slot:
                    self.ptr_slot_vars.add(inst.dest.name)
                # internal-ref: STRUCT-buffer (alloca %S, by-value) registreren.
                # var_types[naam] = %S*. Gebruikt door gen_store Fix A/B.
                if not hasattr(self, 'struct_buffer_vars'):
                    self.struct_buffer_vars = set()
                _smt929 = self.type_mapper.map_type(at)
                if _smt929.startswith('%') and _smt929.endswith('*'):
                    self.struct_buffer_vars.add(inst.dest.name)
                    if not hasattr(self, '_alloc_bytes'):
                        self._alloc_bytes = {}
                    self._alloc_bytes[inst.dest.name] = self._struct_size_bytes(_smt929)
        else:
            llvm_type = "i64"

        # internal-ref: array-buffer alloc reserveert size/8 slots (bytes -> i64
        # elementen), niet 1 slot. Size 48 -> 6 slots. Kleine allocs (8B)
        # blijven scalars (stack-promotie-equivalent).
        count = max(1, size_val // 8) if is_array_buffer else 1
        return f"{dest} = alloca {llvm_type}, i64 {count}"

    # =====================
    # Control Flow
    # =====================

    def gen_branch(self, inst: BranchInst, llvm_func: LLVMFunction) -> str:
        """Generate unconditional branch"""
        return f"br label %{inst.target}"

    def gen_cond_branch(self, inst: ConditionalBranchInst, llvm_func: LLVMFunction) -> str:
        """Generate conditional branch"""
        # If condition is an ICmpInst, we need to generate it first and use its dest
        if isinstance(inst.condition, ICmpInst):
            icmp_ir = self.gen_icmp(inst.condition, llvm_func)
            cond = self.name_mangler.mangle(inst.condition.dest.name)
            # Return both the icmp and the branch
            return f"{icmp_ir}\n  br i1 {cond}, label %{inst.true_target}, label %{inst.false_target}"
        
        # For non-icmp conditions (e.g. CallInst result, i64 variable),
        # convert to i1 via icmp ne 0
        cond_type = self.get_operand_type(inst.condition)
        cond = self.operand_to_string(inst.condition)
        # internal-ref r8: gep-register conditie (struct-field adres als
        # while-cond, queue_module.ll): get_operand_type zegt i64 maar
        # var_types weet dat het register een pointer is — ptrtoint naar
        # i64-handle (C-semantiek: (int64_t)&f != 0).
        _cb_pre = []
        _cb_cond_reg = None
        if isinstance(inst.condition, Register):
            _cb_cond_reg = inst.condition.name
        elif isinstance(inst.condition, MemoryRef) and isinstance(inst.condition.address, Register):
            _cb_cond_reg = inst.condition.address.name
        if _cb_cond_reg and _cb_cond_reg in self.var_types:
            _ct = self.var_types[_cb_cond_reg]
            if _ct.endswith('*') and cond_type == 'i64':
                _h = f"%nc_bp{self.temp_counter}"
                self.temp_counter += 1
                _cb_pre.append(f"{_h} = ptrtoint {_ct} {cond} to i64")
                cond = _h
        if cond_type != "i1":
            # internal-ref r14c: cond is een load-reg (%lN). De load emit `load
            # i1` op een i1-slot (var_types[kent het slot-type), maar
            # cond_type was al berekend vóór de load (default i64).
            # Herschrijf het icmp-type naar het ECHTE register-type.
            # (optimizer.ll: '%l76 = load i1' gevolgd door
            #  'icmp ne i64 %l76, 0'.)
            _reg_name = cond.lstrip('%')
            if _reg_name in self.var_types and self.var_types[_reg_name] in self._INT_W:
                cond_type = self.var_types[_reg_name]
            cast = f"%nc_bc{self.temp_counter}"
            self.temp_counter += 1
            _pre = ('  \n'.join(_cb_pre) + '\n  ') if _cb_pre else ''
            return f"{_pre}{cast} = icmp ne {cond_type} {cond}, 0\n  br i1 {cast}, label %{inst.true_target}, label %{inst.false_target}"
        return f"br i1 {cond}, label %{inst.true_target}, label %{inst.false_target}"

    def gen_return(self, inst: ReturnInst, llvm_func: LLVMFunction) -> str:
        """Generate return instruction"""
        if inst.value:
            value = self.operand_to_string(inst.value)
            # Use the function's declared return type for consistency
            ret_type = getattr(self, 'current_return_type', None) or self.get_operand_type(inst.value)
            if ret_type == "void":
                ret_type = self.get_operand_type(inst.value)
                if ret_type == "void":
                    ret_type = "i64"

            # Type conversion: if ret_type != actual value type, insert a cast
            val_type = self.get_operand_type(inst.value)
            # NOO-3860: post-conversion register-lookup — een CallInst-waarde
            # heeft als get_operand_type de NIR-returntype (%Type), maar de
            # ge-emitte call levert i8*; var_types[dest] is de waarheid
            # (repl/typecheck: ret %Type %t met %t:i8*).
            _vm = re.fullmatch(r'%([\w.$-]+)', (value or '').strip())
            if _vm and _vm.group(1) in self.var_types:
                val_type = self.var_types[_vm.group(1)]

            # Check if returning a float_vars variable (stored as i64 bit pattern)
            # The value looks like i64 but is actually a double bit pattern
            if isinstance(inst.value, MemoryRef) and isinstance(inst.value.address, Register):
                ret_var = inst.value.address.name
                if ret_var in getattr(self, 'float_vars', set()) and val_type == "i64":
                    # Bitcast i64 → double, then fptosi to i64 for return
                    bc = f"%nc_rc{self.temp_counter}"
                    self.temp_counter += 1
                    cast = f"%nc_rf{self.temp_counter}"
                    self.temp_counter += 1
                    return f"{bc} = bitcast i64 {value} to {op_type}\n  {cast} = fptosi double {bc} to i64\n  ret i64 {cast}"

            if ret_type != val_type and val_type != "void" and val_type is not None:
                # internal-ref r7c: %S*-pointer-waarde naar %S by-value return
                # (ffi.ll: inttoptr naar %FFILibrary* in een var, dan `ret
                # %FFILibrary %cast`). Fix: load de struct via de pointer.
                if (ret_type.startswith('%') and not ret_type.endswith('*')
                        and val_type == ret_type + '*'):
                    ld = f"%nc_rv{self.temp_counter}"
                    self.temp_counter += 1
                    return (f"{ld} = load {ret_type}, {val_type} {value}\n"
                            f"  ret {ret_type} {ld}")
                # NOO-3860: struct-return uit een pointer van een ANDER type
                # (i8*-call-result naar %Type-return, repl/typecheck):
                # via i64-handle naar %Type* laden.
                if ret_type.startswith('%') and not ret_type.endswith('*') \
                        and val_type.endswith('*') and val_type != ret_type + '*':
                    _h = f"%nc_rp{self.temp_counter}"; self.temp_counter += 1
                    _p = f"%nc_rq{self.temp_counter}"; self.temp_counter += 1
                    _ld = f"%nc_rr{self.temp_counter}"; self.temp_counter += 1
                    return (f"{_h} = ptrtoint {val_type} {value} to i64\n"
                            f"  {_p} = inttoptr i64 {_h} to {ret_type}*\n"
                            f"  {_ld} = load {ret_type}, {ret_type}* {_p}\n"
                            f"  ret {ret_type} {_ld}")
                # internal-ref r7: struct-by-value (%S, geen *) naar i64-return:
                # ptrtoint (een first-class %S aggregate kan niet direct
                # naar int). Voorkomt "ret i64 %t" met %t:%S (box.ll
                # flatmap, lens.ll, set.ll, match.ll).
                if ret_type == "i64" and val_type.startswith('%') and not val_type.endswith('*'):
                    mem = f"%nc_sr{self.temp_counter}"
                    self.temp_counter += 1
                    pi = f"%nc_sp{self.temp_counter}"
                    self.temp_counter += 1
                    return (f"{mem} = alloca {val_type}\n"
                            f"  store {val_type} {value}, {val_type}* {mem}\n"
                            f"  {pi} = ptrtoint {val_type}* {mem} to i64\n"
                            f"  ret i64 {pi}")
                # internal-ref r7: omgekeerd — i64-handle naar %S-return:
                # inttoptr werkt hier niet (return is by-VALUE); laad de
                # struct via de handle: inttoptr -> load %S.
                if val_type == "i64" and ret_type.startswith('%') and not ret_type.endswith('*'):
                    if value.strip() in ("0", "null"):
                        # null-handle: geef zero-init terug (alloca + load)
                        mem = f"%nc_sr{self.temp_counter}"
                        self.temp_counter += 1
                        sv = f"%nc_sv{self.temp_counter}"
                        self.temp_counter += 1
                        return (f"{mem} = alloca {ret_type}\n"
                                f"  {sv} = load {ret_type}, {ret_type}* {mem}\n"
                                f"  ret {ret_type} {sv}")
                    p = f"%nc_sp{self.temp_counter}"
                    self.temp_counter += 1
                    ld = f"%nc_sl{self.temp_counter}"
                    self.temp_counter += 1
                    return (f"{p} = inttoptr i64 {value} to {ret_type}*\n"
                            f"  {ld} = load {ret_type}, {ret_type}* {p}\n"
                            f"  ret {ret_type} {ld}")
                # internal-ref: i64-handle → pointer-return: inttoptr (return null
                # / pointer-expressies komen als i64 door NIR). `ret i8* 0`
                # is illegaal (integer constant op pointer positie).
                if ret_type.endswith("*") and val_type == "i64":
                    if value.strip() in ("0", "null"):
                        return f"ret {ret_type} null"
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    return (f"{cast_temp} = inttoptr i64 {value} to {ret_type}"
                            f"\n  ret {ret_type} {cast_temp}")
                # pointer → i64-handle return: ptrtoint
                if val_type.endswith("*") and ret_type == "i64":
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    return (f"{cast_temp} = ptrtoint {val_type} {value} to i64"
                            f"\n  ret i64 {cast_temp}")
                # internal-ref: i64 → i1 bool-return (fn ... : bool met i64-call
                # resultaat): trunc naar i1.
                if ret_type == "i1" and val_type == "i64":
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    return (f"{cast_temp} = trunc i64 {value} to i1"
                            f"\n  ret i1 {cast_temp}")
                # internal-ref r4: omgekeerd — fn ... : int/bool-call geeft i1
                # (icmp-resultaat) maar fn-returntype is i64: zext naar
                # i64. `ret i64 %t` met %t:i1 = "defined with type 'i1'
                # but expected 'i64'" (eq_check returns a == b).
                if ret_type == "i64" and val_type == "i1":
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    return (f"{cast_temp} = zext i1 {value} to i64"
                            f"\n  ret i64 {cast_temp}")
                # internal-ref r5: i64 → double return. NC `float(x)` builtin
                # returnt via i64 (raw bits of numeric value — de C-backend
                # defineert float() als static inline met double return,
                # onze LLVM-declare is i64). fn : float moet double ret.
                # Semantiek C-backend: sitofp (waarde, geen raw bits).
                # internal-ref: BEHALVE wanneer de i64 al RAW DOUBLE BITS bevat
                # (GEP-load van float-array / raw-double slot) — dan bitcast
                # (zelfde union-semantiek als gen_icmp; sitofp maakt er
                # 4.6e18-bits-rommel van, loopalloc sum_loop return data[0]).
                if ret_type == "double" and val_type == "i64":
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    _v_bare = getattr(inst.value, 'name', '') \
                        if not isinstance(inst.value, str) else ''
                    _gep_r = getattr(self, 'gep_loaded_value_regs', set())
                    _raw_r = getattr(self, 'raw_double_slots', set())
                    if (_v_bare in _gep_r or _v_bare in _raw_r):
                        return f"{cast_temp} = bitcast i64 {value} to double\n  ret double {cast_temp}"
                    return f"{cast_temp} = sitofp i64 {value} to double\n  ret double {cast_temp}"
                # internal-ref r5: smalle int → brede int (C integer promotions:
                # i8 char-arith met i64). sext i8/i16/i32 -> i64.
                if ret_type == "i64" and val_type in ("i1", "i8", "i16", "i32"):
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    return f"{cast_temp} = sext {val_type} {value} to i64\n  ret i64 {cast_temp}"
                # internal-ref r7: brede int → smalle int-return (fn : i8/i32 met
                # i64-waarde): trunc. (getopt.ll get_optopt, sys.ll, simple_test)
                if val_type == "i64" and ret_type in ("i1", "i8", "i16", "i32"):
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    return f"{cast_temp} = trunc i64 {value} to {ret_type}\n  ret {ret_type} {cast_temp}"
                # internal-ref r15: char-return van een string-literal. NC
                # `return '\0'` (unicodedata lookup) komt als Literal met
                # i8*-type (@.str.N) binnen terwijl de fn : char → i8
                # returnt. `ret i8 @.str` is illegaal (global ref heeft
                # pointer-type). C-backend semantiek: eerste byte van de
                # constante — GEP 0 + load i8.
                if ret_type in ("i8", "i16", "i32", "i64") \
                        and val_type.endswith('*') and val_type != ret_type:
                    if isinstance(inst.value, Literal) and \
                            value.strip().startswith('@'):
                        gp = f"%nc_rg{self.temp_counter}"
                        self.temp_counter += 1
                        ld = f"%nc_rl{self.temp_counter}"
                        self.temp_counter += 1
                        _bt = val_type[:-1]
                        return (f"{gp} = getelementptr {_bt}, {val_type} {value}, i64 0\n"
                                f"  {ld} = load {_bt}, {_bt}* {gp}\n"
                                f"  ret {ret_type} {ld}")
                # double → i64: fptosi
                if ret_type == "i64" and val_type == "double":
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    return f"{cast_temp} = fptosi double {value} to i64\n  ret i64 {cast_temp}"
                # internal-ref fase 2 (17 aug): float-wijdte menging bij return.
                # sumf32: fn-ret float, %load_35 double (widest-wins arith) ->
                # fptrunc double->float. Zonder cast: 'ret float %double'.
                elif ret_type in ("half", "float", "double") and \
                        val_type in ("half", "float", "double") and \
                        ret_type != val_type:
                    _rank = {"half": 0, "float": 1, "double": 2}
                    cast_temp = f"%nc_cast{self.temp_counter}"
                    self.temp_counter += 1
                    if _rank[ret_type] > _rank[val_type]:
                        cast_op = "fpext"
                    else:
                        cast_op = "fptrunc"
                    return (f"{cast_temp} = {cast_op} {val_type} {value} "
                            f"to {ret_type}\n  ret {ret_type} {cast_temp}")

            return f"ret {ret_type} {value}"
        # No return value — emit correct ret based on function return type
        fn_ret = getattr(self, 'current_return_type', None)
        if fn_ret and fn_ret != "void":
            # internal-ref: pointer-returns kunnen niet `ret T* 0` (integer
            # constant); null is de correcte pointer-nul.
            if fn_ret.endswith('*'):
                return f"ret {fn_ret} null"
            return f"ret {fn_ret} 0"
        return "ret void"

    def gen_call(self, inst: CallInst, llvm_func: LLVMFunction) -> str:
        """Generate function call"""
        func_name = inst.function.name
        # internal-ref: emissie-naam sanitizen (inspect<T> -> inspect_T.crc);
        # signature-lookups blijven op de ruwe naam.
        _emit_name = sanitize_llvm_fn_name(func_name)

        # internal-ref link-stap 3: SIZEOF INTERCEPT (pariteit met C-pad
        # nc_to_c.py gen_function_call). NIR emit sizeof(%TypeName) als
        # CallInst met struct-naam argument; zonder intercept wordt dit
        # call i64 @sizeof — een symbool dat nergens gedefinieerd is
        # (C-pad lost het op met __nc_sizeof_flat static-inline; LLVM
        # kreeg 424 undefined @sizeof calls op inc_probe). Nu: resolveer
        # de struct-size en emit een compile-time constante.
        if func_name == 'sizeof' and inst.arguments:
            arg = inst.arguments[0]
            arg_name = getattr(arg, 'name', '') if hasattr(arg, 'name') else ''
            size = None
            if arg_name and hasattr(self, '_sizeof_struct_cache'):
                size = self._sizeof_struct_cache.get(arg_name)
            if size is None:
                # struct-defs van deze module (flatten = 8B-slots, zelfde
                # lay-out als generate_struct_definition)
                for _st in getattr(self, '_module_structs', []) or []:
                    if _st.name == arg_name:
                        try:
                            size = 8 * len(self._flatten_struct_field_types(_st))
                        except Exception:
                            size = None
                        break
            if size is None:
                known_fallback = {
                    'NIRType': 80, 'NIROperand': 64, 'NIRInstruction': 128,
                    'NIRFunction': 80, 'NIRBlock': 48, 'NIRModule': 48,
                    'ASTNode': 344, 'TypeInfo': 64, 'FieldInfo': 32, 'GCObject': 32,
                    'int64': 8, 'int32': 4, 'int16': 2, 'int8': 1,
                    'int': 8, 'double': 8, 'float': 4, 'bool': 8,
                    'SqlRow': 32, 'SqlColumn': 72, 'SqlTable': 72,
                    'SqlDatabase': 48, 'ResultSet': 64,
                }
                size = known_fallback.get(arg_name, 128)
            dest = self.name_mangler.mangle(inst.dest.name) if inst.dest else self.new_temp()
            self.var_types[dest.lstrip('%')] = 'i64'
            return (f"{dest} = add i64 {size}, 0  ; sizeof({arg_name}) "
                    f"-> const (internal-ref intercept)")

        # Clear pending instructions BEFORE processing (same pattern as gen_arith)
        pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        # Intercept _nc_fcmp_i: generate native LLVM fcmp instead of runtime call
        # NIR emits this for float comparisons. op codes: 0==,1=!=,2=<,3=>,4=<=,5=>=
        if func_name == '_nc_fcmp_i' and len(inst.arguments) == 3:
            dest = self.name_mangler.mangle(inst.dest.name) if inst.dest else self.new_temp()
            op_code = inst.arguments[0]
            op_val = int(getattr(op_code, 'value', 0)) if hasattr(op_code, 'value') else 0
            pred_map = {0: 'oeq', 1: 'one', 2: 'olt', 3: 'ogt', 4: 'ole', 5: 'oge'}
            pred = pred_map.get(op_val, 'oeq')
            left = self.operand_to_string(inst.arguments[1])
            right = self.operand_to_string(inst.arguments[2])
            self.var_types[inst.dest.name] = "i1"
            # internal-ref r8: int-literal operanden -> double (fcmp heeft geen
            # integer constants).
            if re.fullmatch(r'[+-]?\d+', right.strip()):
                right = right.strip() + '.0'
            if re.fullmatch(r'[+-]?\d+', left.strip()):
                left = left.strip() + '.0'
            # internal-ref r9: integer-REGISTER-operanden naar double coercen.
            # NC semantiek: int en float vergelijken = (double)int (C:
            # usual arithmetic conversions). Zonder dit: fcmp double
            # %load_16 (i64) — 'defined with type i64 but expected double'
            # (math_ext.ll x > i, parser.ll cond-op i64-slot, 5+ modules).
            # POINTER-regs (gep-copy van *T param, optimizer.ll is_literal
            # `op != null`): fcmp kan niet; ptrtoint + icmp (C: p != 0).
            _pre = []
            _coerced = []
            _int_pred = None
            for _v in (left.strip(), right.strip()):
                _m = re.fullmatch(r'%([\w.$-]+)', _v)
                if _m:
                    _vt = self.var_types.get(_m.group(1))
                    # internal-ref r17b (parser.ll): by-value STRUCT in compare =
                    # handle null-test (C: (int64_t)veld0 != 0). extractvalue
                    # 0, daarna integer-icmp — fcmp double op %ASTNode is
                    # illegaal ('defined with type %ASTNode but expected
                    # double'). Dit intercept is het emissiepad voor ALLE
                    # float-compares (gen_icmp r17-fix dekt alleen het
                    # ICmpInst-NIR-pad).
                    if _vt and _vt.startswith('%') and not _vt.endswith('*'):
                        _h = f"%nc_sv{self.temp_counter}"
                        self.temp_counter += 1
                        _pre.append(f"{_h} = extractvalue {_vt} {_v}, 0")
                        _coerced.append(_h)
                        _int_pred = {0: 'eq', 1: 'ne', 2: 'slt',
                                     3: 'sgt', 4: 'sle', 5: 'sge'}.get(op_val)
                        continue
                    if _vt and _vt in self._INT_W:
                        # internal-ref: raw-double-bits correctie (zelfde als
                        # gen_icmp): GEP-geladen float-array-elementen en
                        # raw-double slots bevatten DOUBLE BITS in een i64 —
                        # bitcast, niet sitofp (sitofp leest 7.0-bits als
                        # 4.6e18 integer waarde; internal-ref topk [0,0,0]).
                        _gep_l = getattr(self, 'gep_loaded_value_regs', set())
                        _raw_l = getattr(self, 'raw_double_slots', set())
                        _h = f"%nc_fc{self.temp_counter}"
                        self.temp_counter += 1
                        if (_m.group(1) in _gep_l or _m.group(1) in _raw_l) \
                                and _vt == "i64":
                            _pre.append(f"{_h} = bitcast {_vt} {_v} to double")
                        else:
                            _pre.append(f"{_h} = sitofp {_vt} {_v} to double")
                        _coerced.append(_h)
                        continue
                    if _vt and _vt.endswith('*'):
                        _h = f"%nc_fp{self.temp_counter}"
                        self.temp_counter += 1
                        _pre.append(f"{_h} = ptrtoint {_vt} {_v} to i64")
                        _coerced.append(_h)
                        _int_pred = {0: 'eq', 1: 'ne', 2: 'slt',
                                     3: 'sgt', 4: 'sle', 5: 'sge'}.get(op_val)
                        continue
                _coerced.append(_v)
            left, right = _coerced[0], _coerced[1]
            if _pre:
                if _int_pred:
                    # int-literal normaliseren: icmp i64 kan geen 0.0
                    if right.strip() == '0.0':
                        right = '0'
                    _body = f"{dest} = icmp {_int_pred} i64 {left}, {right}"
                else:
                    _body = f"{dest} = fcmp {pred} double {left}, {right}"
                return '\n'.join('  ' + p for p in _pre) + f"\n  {_body}"
            return f"{dest} = fcmp {pred} double {left}, {right}"

        # Intercept set() with float value: use double-typed store
        # NIR emits @set(ptr, idx, value). If value is a float literal or
        # float-typed register, cast to i64 bit pattern first.
        if func_name in ('set', 'set64') and len(inst.arguments) >= 3:
            val_arg = inst.arguments[2]
            val_type = self.get_operand_type(val_arg)
            if val_type == "double":
                ptr = self.operand_to_string(inst.arguments[0])
                idx = self.operand_to_string(inst.arguments[1])
                val = self.operand_to_string(val_arg)
                # bitcast double to i64
                bc_temp = f"%nc_bc{self.temp_counter}"
                self.temp_counter += 1
                if inst.dest:
                    self.var_types[inst.dest.name] = "void"
                return f"{bc_temp} = bitcast double {val} to i64\n  call void @set(i64 {ptr}, i64 {idx}, i64 {bc_temp})"

        # Intercept get(): check if ptr is a known float array
        # internal-ref: alleen bij array-get arity (ptr, idx) — modules mogen
        # zelf een `fn get(...)` definieren (macros.nc: get(name) -> Macro).
        if func_name in ('get', 'get64') and inst.dest \
                and len(inst.arguments) >= 2:
            dest_name = inst.dest.name
            ptr = self.operand_to_string(inst.arguments[0])
            idx = self.operand_to_string(inst.arguments[1])
            dest = self.name_mangler.mangle(dest_name)
            # internal-ref r8: string-key args (@.str.N, i8*) als i64 doorgeven
            # aan @get — ptrtoint i.p.v. raw global-ref ("global variable
            # reference must have pointer type", argparse.nc).
            _pre = []
            if ptr.startswith('@.str'):
                _h = f"%nc_gs{self.temp_counter}"; self.temp_counter += 1
                _pre.append(f"{_h} = ptrtoint i8* {ptr} to i64")
                ptr = _h
            if idx.startswith('@.str'):
                _h = f"%nc_gs{self.temp_counter}"; self.temp_counter += 1
                _pre.append(f"{_h} = ptrtoint i8* {idx} to i64")
                idx = _h
            # NOO-3860 r2: pointer-register als @get-arg (ultra: %UltraMemoryManager*
            # -> i64) — ptrtoint naar i64, anders "defined ptr but expected i64".
            for _nm in ('ptr', 'idx'):
                _v = ptr if _nm == 'ptr' else idx
                if isinstance(_v, str) and _v.startswith('%'):
                    _rt = self.var_types.get(_v[1:])
                    if _rt and _rt.endswith('*'):
                        _h = f"%nc_gp{self.temp_counter}"; self.temp_counter += 1
                        _pre.append(f"{_h} = ptrtoint {_rt} {_v} to i64")
                        if _nm == 'ptr':
                            ptr = _h
                        else:
                            idx = _h
            _prefix = ('\n'.join('  ' + p for p in _pre) + '\n  ') if _pre else ''

            # Check if this array was identified as float in the pre-scan
            ptr_arg = inst.arguments[0]
            ptr_name = getattr(ptr_arg, 'name', '') if hasattr(ptr_arg, 'name') else ''
            if ptr_name in getattr(self, 'float_arrays', set()):
                # Float array: bitcast i64 result to double
                get_temp = f"%nc_fg{self.temp_counter}"
                self.temp_counter += 1
                self.var_types[dest_name] = "double"
                return f"{_prefix}{get_temp} = call i64 @get(i64 {ptr}, i64 {idx})\n  {dest} = bitcast i64 {get_temp} to double"

            # Default: i64 return
            self.var_types[dest_name] = "i64"
            return f"{_prefix}{dest} = call i64 @get(i64 {ptr}, i64 {idx})"

        # internal-ref gap 2b: libc-free intercept. De module declare-t
        # `declare void @free(i8*)` (libc-ABI), maar het generieke call-pad
        # emit-t `call i64 @free(i64 %reg)` terwijl de NIR-cast (`as *void`)
        # soms een échte i8*-reg levert — clang: "defined with type 'ptr'
        # but expected 'i64'" (async_runtime.ll, 15 call-sites). Coerce naar
        # de declare: ptr-reg -> direct; i64-handle/literal -> inttoptr.
        if func_name == 'free' and len(inst.arguments) == 1:
            arg = inst.arguments[0]
            aval = self.operand_to_string(arg)
            atype = self.get_operand_type(arg)
            if isinstance(arg, Register):
                atype = self.var_types.get(arg.name, self.var_types.get(arg.name.lstrip('%'), atype))
            _pre = []
            if not atype.endswith('*'):
                _h = f"%nc_fr{self.temp_counter}"
                self.temp_counter += 1
                _pre.append(f"{_h} = inttoptr {atype} {aval} to i8*")
                aval = _h
            if inst.dest:
                self.var_types[inst.dest.name] = "i64"
            _prefix = ('\n'.join('  ' + p for p in _pre) + '\n  ') if _pre else '  '
            return _prefix + f"call void @free(i8* {aval})"

        args = []

        # === INDIRECT CALL (first-class functions / function pointers) ===
        if inst.is_indirect and hasattr(inst, 'function') and isinstance(inst.function, Register):
            # The function is a register holding a function pointer (i64 value)
            fptr = self.operand_to_string(inst.function)
            for i, arg in enumerate(inst.arguments):
                arg_str = self.operand_to_string(arg)
                arg_type = self.get_operand_type(arg)
                args.append(f"{arg_type} {arg_str}")
            args_str = ", ".join(args)
            if inst.dest:
                dest = self.name_mangler.mangle(inst.dest.name)
                self.var_types[inst.dest.name] = "i64"
                # Cast i64 to function pointer, then call indirectly
                cast_temp = f"%nc_fpc{self.temp_counter}"
                self.temp_counter += 1
                n_params = len(args)
                param_sig = ", ".join(["i64"] * n_params)
                return (f"{cast_temp} = inttoptr i64 {fptr} to i64 ({param_sig})*\n"
                        f"  {dest} = call i64 {cast_temp}({args_str})")
            else:
                n_params = len(args)
                param_sig = ", ".join(["i64"] * n_params)
                cast_temp = f"%nc_fpc{self.temp_counter}"
                self.temp_counter += 1
                return (f"{cast_temp} = inttoptr i64 {fptr} to i64 ({param_sig})*\n"
                        f"  call void {cast_temp}({args_str})")

        # Get function signature for type inference if available
        func_signature = self.function_signatures.get(inst.function.name, {})
        param_types = func_signature.get("params", [])
        
        # Builtin function return types
        builtin_return_types = {
            "__builtin_option_is_some": "i1",  # Returns bool
            "__builtin_option_is_none": "i1",  # Returns bool
            "__builtin_option_unwrap": "i64",  # Returns value
            "__builtin_option_expect": "i64",  # Returns value
            "__builtin_option_ok": "i64",      # Returns value
            "__builtin_option_err": "i64",     # Returns value
            "__builtin_array_len": "i64",      # Returns length
            "__builtin_array_contains": "i1",  # Returns bool
            "__builtin_string_len": "i64",     # Returns length
            "__builtin_string_contains": "i1", # Returns bool
            # GC functions - return pointers
            "gc_alloc": "i8*",                 # Returns pointer to allocated memory
            "gc_alloc_array": "i8*",           # Returns pointer to array
            "gc_realloc": "i8*",               # Returns pointer to reallocated memory
            # FFI functions - return pointers or handles
            "ffi_load_library": "i64",         # Returns library handle
            "ffi_get_proc_address": "i64",     # Returns function pointer
            "ffi_string_dup": "i8*",           # Returns pointer to duplicated string
        }

        for i, arg in enumerate(inst.arguments):
            # Use parameter type from signature if available, otherwise infer
            if i < len(param_types):
                arg_type = param_types[i]
            else:
                arg_type = self.get_operand_type(arg)

            # internal-ref: raw-double-bits PARAMS (nc_math_*, nc_float_to_int,
            # __nc_format_f64): de callee leest RDI/i64 als bits — een
            # double-typed arg moet bitcasten (XMM0 -> GPR), NIET via de
            # generieke _coerce (fptosi = waarde-conversie). Bewijs
            # (sigmismatch.ll): call @fmt(double 1830.86) vs define(i64,i64)
            # assembleerde schijnbaar OK maar print 4.9e-324 zodra de
            # register-regie wijzigde — de P22 nc_str-lijn stond op dit
            # randje. C-backend semantiek: bits doorgeven.
            if inst.function.name in self._RAW_F64_BITS_ARGS \
                    and arg_type == "double":
                dval = self.operand_to_string(arg)
                bc = f"%nc_rba{self.temp_counter}"
                self.temp_counter += 1
                if not hasattr(self, 'pending_instructions'):
                    self.pending_instructions = []
                self.pending_instructions.append(
                    f"{bc} = bitcast double {dval} to i64")
                args.append(f"i64 {bc}")
                continue

            # internal-ref r8: arg-register is een POINTER (GEP-dest) maar het
            # call-type is i64 (handle-ABI van NC calls): ptrtoint vóór de
            # call (channel.ll: call @wait(i64 %obj, i64 %gep) met %gep:
            # i64* -> "defined with type ptr but expected i64").
            if arg_type == 'i64' and isinstance(arg, Register) \
                    and arg.name in self.var_types \
                    and self.var_types[arg.name].endswith('*') \
                    and not isinstance(arg, MemoryRef):
                _pv = self.var_types[arg.name]
                _ph = f"%nc_ca{self.temp_counter}"
                self.temp_counter += 1
                self._pending_ptrtoint = getattr(self, '_pending_ptrtoint', [])
                self._pending_ptrtoint.append(
                    f"{_ph} = ptrtoint {_pv} {self.name_mangler.mangle(arg.name)} to i64")
                args.append(f"i64 {_ph}")
                continue

            # internal-ref mixed-mode ABI-fix: callee is C-compiled (cross-backend)
            # en declareert ALLE params als int64_t. Een double argument
            # moet als i64 raw bits (bitcast double->i64) worden doorgegeven,
            # anders gaat de waarde in een vector-register (SSE) en leest de
            # C-callee het verkeerde general-purpose register.
            # Bewijs: hal_mm.nc mixed gaf 0 i.p.v. 524288 zonder deze fix.
            if inst.function.name in getattr(self, '_cross_backend_funcs', {}):
                arg_str_abi = None
                if arg_type == "double":
                    dval = self.operand_to_string(arg)
                    bc = f"%nc_abi{self.temp_counter}"
                    self.temp_counter += 1
                    if not hasattr(self, 'pending_instructions'):
                        self.pending_instructions = []
                    self.pending_instructions.append(
                        f"{bc} = bitcast double {dval} to i64")
                    arg_str_abi = bc
                    arg_type = "i64"
                if arg_str_abi is not None:
                    args.append(f"{arg_type} {arg_str_abi}")
                    continue
            
            # Struct parameters are passed by pointer.
            # If the argument is a MemoryRef to a local struct variable,
            # pass the alloca pointer directly (don't load the value).
            if arg_type.endswith('*') and '%' in arg_type:
                # This is a struct pointer parameter — pass the address directly
                if hasattr(arg, 'address') and hasattr(arg.address, 'name'):
                    arg_str = self.name_mangler.mangle(arg.address.name)
                elif hasattr(arg, 'name'):
                    # Check if this register was loaded from a struct variable
                    # We track alloca sources via load_origin
                    reg_name = arg.name
                    origin = getattr(self, 'load_origin', {}).get(reg_name)
                    if origin:
                        arg_str = self.name_mangler.mangle(origin)
                    elif reg_name in getattr(self, 'allocated_vars', set()):
                        # internal-ref r9: slot-variabele (alloca/ghost) als
                        # VALUE-arg — eerst LADEN i.p.v. raw %slot (pointer)
                        # gebruiken. bigint.ll gcd: inttoptr i64 %math met
                        # %math = alloca (ghost) was 'ptr but expected i64'.
                        # De load levert i64 — daarna inttoptr naar arg_type.
                        _lv = self._generate_load_for_var(reg_name)
                        _lt = self.var_types.get(reg_name, 'i64')
                        if _lt != arg_type:
                            coerce_lines = []
                            arg_str = self._coerce(_lv, _lt, arg_type,
                                                   coerce_lines)
                            for ln in coerce_lines:
                                if not hasattr(self, 'pending_instructions'):
                                    self.pending_instructions = []
                                self.pending_instructions.append('  ' + ln)
                        else:
                            arg_str = _lv
                    else:
                        arg_str = self.name_mangler.mangle(reg_name)
                        # internal-ref r7: het register is een i64 HANDLE (param
                        # of alloc-result), geen pointer. De callee verwacht
                        # %Struct* — generieke coerce (inttoptr) i.p.v. het
                        # r5 handmatige blok. Ook string-globals (@.str.N,
                        # i8*) naar %S* params vangen we hiermee af.
                        _rt = self.var_types.get(reg_name, 'i64')
                        if not _rt.endswith('*'):
                            coerce_lines = []
                            arg_str = self._coerce(arg_str, _rt, arg_type,
                                                   coerce_lines)
                            for ln in coerce_lines:
                                if not hasattr(self, 'pending_instructions'):
                                    self.pending_instructions = []
                                self.pending_instructions.append('  ' + ln)
                        elif not arg_type.endswith('*'):
                            # NOO-3860: pointer-waarde naar int-arg (handle-ABI,
                            # bijv. %UltraMemoryManager* -> i64 @get): ptrtoint.
                            coerce_lines = []
                            arg_str = self._coerce(arg_str, _rt, arg_type,
                                                   coerce_lines)
                            for ln in coerce_lines:
                                if not hasattr(self, 'pending_instructions'):
                                    self.pending_instructions = []
                                self.pending_instructions.append('  ' + ln)
                else:
                    arg_str = self.operand_to_string(arg)
                    # internal-ref r14: integer-literal (NIR Literal 0/null) naar
                    # een struct-pointer-param — `%NIROperand* 0` is illegaal
                    # ("integer constant must have integer type"; C-semantiek
                    # = NULL). vang dit vóór de r8/r13-coercies.
                    if arg_str.strip() in ('0', 'null'):
                        args.append(f"{arg_type} null")
                        continue
                    # NOO-3860 r2: kale int-literal (1, 2) naar pointer-param
                    # (repl: %PrimitiveType* 1) -> inttoptr i64.
                    if arg_type.endswith('*') and re.fullmatch(r'[+-]?\d+', arg_str.strip()):
                        _hp = f"%nc_lit{self.temp_counter}"; self.temp_counter += 1
                        if not hasattr(self, 'pending_instructions'):
                            self.pending_instructions = []
                        self.pending_instructions.append(
                            f"  {_hp} = inttoptr i64 {arg_str.strip()} to {arg_type}")
                        args.append(f"{arg_type} {_hp}")
                        continue
                    # internal-ref r8: geneste CallInst-arg (values(x).to_list(),
                    # set.ll): operand_to_string levert het i64 dest-register
                    # maar arg_type is %S* — inttoptr-coercie nodig.
                    _vt = None
                    if hasattr(arg, 'dest') and arg.dest is not None:
                        _vt = self.var_types.get(arg.dest.name, 'i64')
                    if _vt is not None and not _vt.endswith('*'):
                        coerce_lines = []
                        arg_str = self._coerce(arg_str, _vt, arg_type,
                                               coerce_lines)
                        for ln in coerce_lines:
                            if not hasattr(self, 'pending_instructions'):
                                self.pending_instructions = []
                            self.pending_instructions.append('  ' + ln)
                    # internal-ref r13: &self.mutex-args komen als GEPInst binnen
                    # (is_addr_of lowering in nc_to_nir). var_types[dest] =
                    # 'i64*' (pointer) maar arg_type is i64 (handle-ABI):
                    # ptrtoint nodig. Het r8-blok hierboven deed alleen de
                    # omgekeerde richting; raw %gep in de call gaf
                    # "'%gep_N' defined with type 'ptr' but expected 'i64'"
                    # (channel/semaphore/workerpool wait_timeout, 3+ modules).
                    elif _vt is not None and _vt.endswith('*') and arg_type == 'i64':
                        _ph2 = f"%nc_gi{self.temp_counter}"
                        self.temp_counter += 1
                        if not hasattr(self, 'pending_instructions'):
                            self.pending_instructions = []
                        self.pending_instructions.append(
                            f"  {_ph2} = ptrtoint {_vt} {arg_str} to i64")
                        arg_str = _ph2
            else:
                arg_str = self.operand_to_string(arg)
                # internal-ref r7: argument-type mismatch generiek gecoerceerd.
                # De signature zegt `arg_type` maar de geëmitte operand
                # heeft een ander type (i1 icmp-resultaat, i8 char, double,
                # string-global, i64-handle, pointer). C-backend semantiek:
                # coerce naar het signature-type.
                val_type = self.get_operand_type(arg)
                if isinstance(arg, Register) and arg.name in self.var_types:
                    val_type = self.var_types[arg.name]
                # NOO-3860: geneste CallInst/LoadInst-arg — het ge-emitte
                # register draagt het echte type in var_types (bijv.
                # %t_2905:%UltraMemoryManager* naar i64 @get), terwijl
                # get_operand_type(CallInst) default i64 gaf.
                _am = re.fullmatch(r'%([\w.$-]+)', (arg_str or '').strip())
                if _am and _am.group(1) in self.var_types:
                    val_type = self.var_types[_am.group(1)]
                if arg_str.startswith('@.str'):
                    val_type = 'i8*'
                # internal-ref r8: MemoryRef-arg (is_addr_of) naar een
                # gep-register: het register is een POINTER (i64*), maar
                # get_operand_type zegt 'i64'. Zonder deze correctie wordt
                # de coercie overgeslagen (val_type==arg_type) en komt de
                # raw %gep in de call: 'ptr but expected i64'
                # (channel.ll wait(obj, &self.mutex), 9 modules).
                # internal-ref r9: lookup nu ALGEMEEN (niet alleen pointers) —
                # een MemoryRef naar een double-register (%load = fadd
                # double %ms, 0.0) kreeg val_type 'i64' van
                # get_operand_type, waarna _coerce(i64->i32) een trunc
                # op een double-register emitte (benchmark_noodledb.ll,
                # parser.ll, math_ext.ll: trunc/fptosi-type-conflicten).
                if hasattr(arg, 'address') and hasattr(arg.address, 'name'):
                    _bt3 = self.var_types.get(arg.address.name, '')
                    if _bt3:
                        val_type = _bt3
                # internal-ref r13: MemoryRef naar GEPInst (address-of lowering):
                # GEPInst heeft geen .name maar .dest.name. var_types[dest] =
                # 'i64*' terwijl arg_type i64 is (handle-ABI). Zonder deze
                # lookup bleef val_type 'i64' == arg_type → géén coercie →
                # raw %gep pointer in een i64-call-arg
                # (channel/semaphore/workerpool wait_timeout &self.mutex).
                if hasattr(arg, 'address') and hasattr(arg.address, 'dest') \
                        and arg.address.dest is not None:
                    _bt4 = self.var_types.get(arg.address.dest.name, '')
                    if _bt4 and _bt4 != arg_type:
                        _ph3 = f"%nc_gj{self.temp_counter}"
                        self.temp_counter += 1
                        if not hasattr(self, 'pending_instructions'):
                            self.pending_instructions = []
                        self.pending_instructions.append(
                            f"  {_ph3} = ptrtoint {_bt4} {arg_str} to i64")
                        arg_str = _ph3
                # internal-ref: &var out-param (is_addr_of) naar een LOKAAL
                # slot: operand_to_string geeft de bare alloca (pointer)
                # terug (is_addr_of-fix). De r8-lookup hierboven zet
                # val_type op het CONTENT-type (i32/i64) en de generieke
                # _coerce emit 'inttoptr i32 %shape to i32*' — illegaal,
                # want %shape is al een pointer (bouwfaal l4v6, .ll:11543;
                # idem 'inttoptr i64 %nro to i64*' op de warmup call-site:
                # callee kreeg vóór deze fix adres-waarde-0 i.p.v. slot).
                # Coerce vanaf de alloca (pointer): gelijke pointer =
                # direct, i64-handle-ABI = ptrtoint, andere pointer =
                # bitcast.
                # internal-ref: guard mag alléén INTERN gegenereerde temps
                # skippen (%nc_sa12, %nc_gj7, ...). Een USER-var die toevallig
                # 'nc_r8'/'nc_b'/'nc_l'/'nc_' heet (noodledb_test_noo285:
                # &nc_r8 out-param) heeft alloca %nc_r8 en valt hieronder
                # NIET onder de internen: raw i64* in een i64-arg = clang
                # 'ptr but expected i64' (5 stdlib-modules). Intern temp =
                # %nc_ + 2-letter code + counter; uservars matchen dat
                # patroon (nc_r8 = nc_ + 'r8' zonder cijfer-prefix-regel)
                # vrijwel nooit — dubbelcheck op allocated_vars-lidmaatschap
                # hieronder onderscheidt definitief.
                if getattr(arg, 'is_addr_of', False) \
                        and hasattr(arg, 'address') \
                        and hasattr(arg.address, 'name') \
                        and arg.address.name in self.allocated_vars \
                        and (not arg_str.startswith('%nc_')
                             or arg_str == self.name_mangler.mangle(arg.address.name)):
                    _slot_t = self.var_types.get(arg.address.name, 'i64')
                    _slot_ptr = _slot_t if _slot_t.endswith('*') \
                        else _slot_t + '*'
                    if arg_type == _slot_ptr:
                        # direct: alloca-type == param-type (i32* %shape,
                        # i64* %nro) — semantiek identiek aan C &var.
                        val_type = arg_type
                    elif arg_type == 'i64':
                        _ph4 = f"%nc_sa{self.temp_counter}"
                        self.temp_counter += 1
                        if not hasattr(self, 'pending_instructions'):
                            self.pending_instructions = []
                        self.pending_instructions.append(
                            f"  {_ph4} = ptrtoint {_slot_ptr} {arg_str} to i64")
                        arg_str = _ph4
                        val_type = arg_type
                    elif arg_type.endswith('*'):
                        _ph5 = f"%nc_sb{self.temp_counter}"
                        self.temp_counter += 1
                        if not hasattr(self, 'pending_instructions'):
                            self.pending_instructions = []
                        self.pending_instructions.append(
                            f"  {_ph5} = bitcast {_slot_ptr} {arg_str} to {arg_type}")
                        arg_str = _ph5
                        val_type = arg_type
                if val_type != arg_type:
                    # NB: get_operand_type op params geeft het param-type,
                    # maar de PARAM-VALUE zelf is al correct getypeerd —
                    # alleen casts als het écht een nieuw register is.
                    # internal-ref r9: MemoryRef-args ALTIJD coercen bij mismatch
                    # (r8 had de conditie geïnverteerd: i64-handle naar
                    # pointer-param werd overgeslagen — contextlib.ll
                    # `call i1 @channel_send(i64* %l21, i64 42)` met %l21
                    # i64-load; 5+ modules). inttoptr i64->ptr = handle-ABI,
                    # zelfde semantiek als C-backend (int64_t cast).
                    if not (hasattr(arg, 'name') and hasattr(self, 'parameter_names')
                            and arg.name in self.parameter_names):
                        # internal-ref r14: integer-literal naar POINTER-param:
                        # `%NIROperand* 0` is illegaal ("integer constant
                        # must have integer type"). C-semantiek: NULL.
                        # (validator.ll nir_return(null): NIR Literal 0 naar
                        # een pointer-arg.) Alleen exact '0'/'null' geldt
                        # als null-const; andere ints blijven via _coerce.
                        if (arg_type.endswith('*')
                                and arg_str.strip() in ('0', 'null')):
                            arg_str = 'null'
                        else:
                            coerce_lines = []
                            arg_str = self._coerce(arg_str, val_type, arg_type,
                                                   coerce_lines)
                            for ln in coerce_lines:
                                if not hasattr(self, 'pending_instructions'):
                                    self.pending_instructions = []
                                self.pending_instructions.append('  ' + ln)
            
            args.append(f"{arg_type} {arg_str}")

        args_str = ", ".join(args)
        func_name = inst.function.name

        # internal-ref (klasse F): het r8-pad hierboven parkeerde ptrtoint-regels
        # in self._pending_ptrtoint maar NIEMAND flushte die ooit — de
        # call gebruikte %nc_ca<N> zonder definitie ("use of undefined
        # value '%nc_ca4'", noodledb_test_noo854 streq-call). Voeg ze bij
        # `pending`: alle return-paden hieronder prependen pending via
        # prelude, dus de definitie staat gegarandeerd vóór de call.
        _pti = getattr(self, '_pending_ptrtoint', [])
        if _pti:
            pending = pending + _pti
            self._pending_ptrtoint = []

        if inst.dest:
            dest = self.name_mangler.mangle(inst.dest.name)
            # Check builtin functions first, then function signatures
            func_name = inst.function.name
            if func_name in builtin_return_types:
                ret_type = builtin_return_types[func_name]
            else:
                ret_type = self.function_return_types.get(func_name, "i64")
            # internal-ref: void-callee met NIR-dest (bijv. log_write(...) als
            # statement-expr): LLVM staat geen naam op een void-call toe.
            # Dest droppen; het register is void (later gebruik = bug in
            # upstream NC, maar niet onze zorg hier).
            if ret_type == "void":
                self.var_types[inst.dest.name] = "void"
                new_pending = getattr(self, 'pending_instructions', [])
                self.pending_instructions = []
                all_pending = pending + new_pending
                prelude = '\n'.join(all_pending) + '\n' if all_pending else ''
                return f"{prelude}call void @{_emit_name}({args_str})"
            # internal-ref mixed-mode ABI-fix (return-path): een C-gecompileerde
            # (cross-backend) callee declareert ALLES als int64_t — ook een
            # float-return komt als i64 RAW BITS terug (C-body: _nc_fmul
            # e.d. leveren int64_t). Markeer het dest-register als raw-bits
            # zodat later gebruik in float-arithmetic bitcast i64->double
            # doet (zelfde regel als GEP-geladen array-waarden) i.p.v.
            # sitofp (integer-conversie -> verkeerde waarde).
            # Bewijs: mk(20.0)+2.0 gaf sitofp -> 4.6e18 i.p.v. 42.
            is_cross = func_name in getattr(self, '_cross_backend_funcs', {})
            cross_ret = getattr(self, '_cross_backend_rets',
                                {}).get(func_name)
            cross_float_ret = (is_cross and cross_ret in
                               ("double", "float", "half"))
            if cross_float_ret:
                ret_type = "i64"
            # internal-ref mixed-mode ABI-fix (return-path): de int64_t C-callee
            # retourneert i64 RAW DOUBLE BITS. Vang de call op in een temp
            # en bitcast DIRECT naar double, zodat het dest-register een
            # ECHT float-register is — elke latere f-op/fcmp/store ziet
            # 'double' en blijft op het float-pad (geen mul-i64-op-raw-bits,
            # geen sitofp). Eerdere variant (dest in gep_loaded_value_regs)
            # faalde wanneer BEIDE operands van een binop raw-bits waren:
            # is_float bleef False want beide typen waren i64.
            if cross_float_ret:
                float_ty = cross_ret or "double"  # double/float/half (guarded)
                self.var_types[inst.dest.name] = float_ty
                tmp = f"%nc_call{self.temp_counter}"
                self.temp_counter += 1
                # Prepend any pending instructions from operand conversion
                new_pending = getattr(self, 'pending_instructions', [])
                self.pending_instructions = []
                all_pending = pending + new_pending
                prelude = '\n'.join(all_pending) + '\n' if all_pending else ''
                return (f"{prelude}{tmp} = call i64 @{_emit_name}({args_str})\n"
                        f"  {dest} = bitcast i64 {tmp} to {float_ty}")
            # internal-ref r14: i1-returnende callee. NC/C-ABI kent géén i1-
            # waarden: alle consumers (icmp/store/br/select) nemen i64
            # aan (get_operand_type default). Roep in een temp aan en
            # zext i1->i64 zodat het NIR-dest-register i64 is — exact de
            # C-backend semantiek (bool = int64).
            # Bewijs: validator.ll %c1 = call i1 @is_literal gevolgd door
            # 'icmp eq i64 %c1, 0' (18 modules MISMATCH i1->i64).
            if ret_type == "i1":
                self.var_types[inst.dest.name] = "i64"
                tmp = f"%nc_cb{self.temp_counter}"
                self.temp_counter += 1
                new_pending = getattr(self, 'pending_instructions', [])
                self.pending_instructions = []
                all_pending = pending + new_pending
                prelude = '\n'.join(all_pending) + '\n' if all_pending else ''
                return (f"{prelude}{tmp} = call i1 @{_emit_name}({args_str})\n"
                        f"  {dest} = zext i1 {tmp} to i64")
            # internal-ref: raw-f64-bits runtime-return (int_to_float-familie,
            # nc_math_*): vang op in temp + bitcast naar double zodat het
            # NIR-dest een ECHT float-register is (zelfde patroon als het
            # bewezen internal-ref cross-backend pad hierboven). Zonder dit deed
            # de internal-ref store-coercie sitofp op de bits (P14/P22).
            if func_name in self._RAW_F64_BITS_RET:
                self.var_types[inst.dest.name] = "double"
                tmp = f"%nc_fbr{self.temp_counter}"
                self.temp_counter += 1
                new_pending = getattr(self, 'pending_instructions', [])
                self.pending_instructions = []
                all_pending = pending + new_pending
                prelude = '\n'.join(all_pending) + '\n' if all_pending else ''
                return (f"{prelude}{tmp} = call i64 @{_emit_name}({args_str})\n"
                        f"  {dest} = bitcast i64 {tmp} to double")
            # Store the type for this register
            self.var_types[inst.dest.name] = ret_type
            # Prepend any pending instructions from operand conversion
            new_pending = getattr(self, 'pending_instructions', [])
            self.pending_instructions = []
            all_pending = pending + new_pending
            prelude = '\n'.join(all_pending) + '\n' if all_pending else ''
            return f"{prelude}{dest} = call {ret_type} @{_emit_name}({args_str})"
        else:
            new_pending = getattr(self, 'pending_instructions', [])
            self.pending_instructions = []
            all_pending = pending + new_pending
            prelude = '\n'.join(all_pending) + '\n' if all_pending else ''
            return f"{prelude}call void @{_emit_name}({args_str})"

    def gen_icmp(self, inst: ICmpInst, llvm_func: LLVMFunction) -> str:
        """Generate integer or float comparison"""
        dest = self.name_mangler.mangle(inst.dest.name)

        # Clear pending instructions BEFORE getting operands
        pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        op1 = self.operand_to_string(inst.operand1)
        # Collect any pending instructions from op1 conversion
        new_pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        op2 = self.operand_to_string(inst.operand2)
        more_pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        all_pending = pending + new_pending + more_pending

        op_type = self.get_operand_type(inst.operand1)

        # CRITICAL: ICmpInst result is always i1 - store for later use
        self.var_types[inst.dest.name] = 'i1'

        # REGEL-071: Use fcmp for float/double, icmp for integers
        is_float = op_type in ("half", "float", "double")
        
        if is_float:
            # Float comparison predicates - map both short and signed forms
            pred_map = {
                "eq": "oeq", "seq": "oeq",
                "ne": "une", "sne": "une",
                "gt": "ogt", "sgt": "ogt",
                "ge": "oge", "sge": "oge",
                "lt": "olt", "slt": "olt",
                "le": "ole", "sle": "ole",
            }
            pred = pred_map.get(inst.predicate, inst.predicate)
            # internal-ref r17 (bug 5, parser.ll): struct-VALUE operand in een
            # float-compare (`fcmp one double %load_3821` met %load_3821:
            # %ASTNode). NC handle-ABI: struct in scalar-context = veld 0.
            # Eerst extractvalue 0, daarna de bestaande int/pointer-
            # normalisatie hieronder (sext/ptrtoint) of fcmp direct.
            for _which, _ov in (('op1', op1), ('op2', op2)):
                _m = re.fullmatch(r'%([\w.$-]+)', (_ov or '').strip())
                if not _m:
                    continue
                _vt = self.var_types.get(_m.group(1))
                if _vt and _vt.startswith('%') and not _vt.endswith('*'):
                    _h = f"%nc_sv{self.temp_counter}"
                    self.temp_counter += 1
                    all_pending.append(
                        f"  {_h} = extractvalue {_vt} {_ov}, 0")
                    if _which == 'op1':
                        op1 = _h
                    else:
                        op2 = _h
                    # na extractvalue bevat het register een i64-handle —
                    # zet var_types op 'i64' zodat de _t1-normalisatie
                    # hieronder (sitofp int->float) correct vuurt.
                    self.var_types[_m.group(1)] = 'i64'
            # internal-ref r9: fcmp-pad heeft dezelfde var_types-normalisatie
            # nodig als het int-pad (r8). Optie A: op1-reg is runtime een
            # INT (i64-load) maar NIR zei double — sitofp naar double
            # (ultra_memory_manager.ll: fcmp ogt double %load_95, i64-reg).
            # Optie B: op1-reg is runtime een POINTER (gep-copy van param)
            # maar NIR zei double — geen fcmp mogelijk; val terug op
            # integer-icmp met ptrtoint (optimizer.ll is_literal: cond op
            # %NIROperand* %op; C: (int64_t)op != 0).
            _t1 = self.var_types.get(getattr(inst.operand1, 'name', ''), None) \
                if isinstance(inst.operand1, Register) else None
            if _t1 and _t1 != op_type:
                if _t1 in self._INT_W:
                    # internal-ref: GEP-geladen float-array-element zit als RAW
                    # DOUBLE BITS in een i64-register (union {int64; double}
                    # semantiek, zelfde als C-backend). sitofp leest de bits
                    # als integer waarde (7.0-bits 0x401C... -> 4.6e18) en
                    # maakt elke vergelijking stil onjuist (internal-ref
                    # topk-selectie [0,0,0]). Bitcast i.p.v. sitofp wanneer
                    # het register afkomstig is uit een GEP-load of een
                    # raw-double slot; alleen echte ints (index/teller) zijn
                    # sitofp.
                    _op1_bare = getattr(inst.operand1, 'name', '')
                    _gep_loaded = getattr(self, 'gep_loaded_value_regs', set())
                    _raw_dbl = getattr(self, 'raw_double_slots', set())
                    _h = f"%nc_fc{self.temp_counter}"
                    self.temp_counter += 1
                    if (_op1_bare in _gep_loaded or _op1_bare in _raw_dbl) \
                            and _t1 == "i64" and op_type in ("double", "float", "half"):
                        all_pending.append(f"  {_h} = bitcast {_t1} {op1} to {op_type}")
                    else:
                        all_pending.append(f"  {_h} = sitofp {_t1} {op1} to {op_type}")
                    op1 = _h
                elif _t1.endswith('*'):
                    # pointer-conditie: integer-vergelijking (handle ABI)
                    _h = f"%nc_fp{self.temp_counter}"
                    self.temp_counter += 1
                    all_pending.append(f"  {_h} = ptrtoint {_t1} {op1} to i64")
                    op1 = _h
                    op_type = 'i64'
                    pred = {"oeq": "eq", "one": "ne", "olt": "slt",
                            "ogt": "sgt", "ole": "sle", "oge": "sge",
                            "une": "ne", "ueq": "eq"}.get(pred, pred)
                    if op2.strip() in ('0', '0.0'):
                        op2 = '0'
            # internal-ref r9: op2-reg runtime int -> sitofp (math_ext.ll
            # fcmp oeq double %t_428, %lg9 met %lg9: i64 global-load).
            _t2 = self.var_types.get(getattr(inst.operand2, 'name', ''), None) \
                if isinstance(inst.operand2, Register) else None
            if _t2 and _t2 in self._INT_W and op_type in self._FLT_W:
                # internal-ref: zelfde raw-double-bits correctie als op1 hierboven
                _op2_bare = getattr(inst.operand2, 'name', '')
                _gep_loaded2 = getattr(self, 'gep_loaded_value_regs', set())
                _raw_dbl2 = getattr(self, 'raw_double_slots', set())
                _h2 = f"%nc_fg{self.temp_counter}"
                self.temp_counter += 1
                if (_op2_bare in _gep_loaded2 or _op2_bare in _raw_dbl2) \
                        and _t2 == "i64" and op_type in ("double", "float", "half"):
                    all_pending.append(f"  {_h2} = bitcast {_t2} {op2} to {op_type}")
                else:
                    all_pending.append(f"  {_h2} = sitofp {_t2} {op2} to {op_type}")
                op2 = _h2
            # internal-ref r8: fcmp accepteert GEEN integer literals — untyped
            # `0` is een integer-constant en faalt met "integer constant
            # must have integer type". Maak int-literal operands double.
            if is_float:
                op2 = re.sub(r'(?<![\d.])-?\d+(?![\d.eE])', lambda m: m.group(0) + '.0', op2.strip()) if op2 and not op2.strip().startswith(('%', '@', '0x', 'null')) and re.fullmatch(r'[+-]?\d+', op2.strip()) else op2
            prefix = '\n'.join(all_pending) + '\n  ' if all_pending else ''
            return f"{dest} = fcmp {pred} {op_type} {op1}, {op2}" if not prefix else f"{prefix}{dest} = fcmp {pred} {op_type} {op1}, {op2}"
        else:
            # Integer comparison predicates
            pred_map = {
                "eq": "eq", "seq": "eq",
                "ne": "ne", "sne": "ne",
                "gt": "sgt", "sgt": "sgt",
                "ge": "sge", "sge": "sge",
                "lt": "slt", "slt": "slt",
                "le": "sle", "sle": "sle",
            }
            pred = pred_map.get(inst.predicate, inst.predicate)
            # internal-ref: pointer-vergelijking — integer literal 0 is illegaal
            # bij pointer-typen; gebruik null. (icmp op 2 pointers is legaal.)
            if op_type.endswith('*') and op2.strip() in ('0', 'null'):
                op2 = 'null'
            # internal-ref r8: omgekeerd — int-icmp met null-literal (na
            # ptrtoint-coercie van op1): i64 kent geen null, gebruik 0.
            elif not op_type.endswith('*') and op2.strip() == 'null':
                op2 = '0'
            # internal-ref r7: operand-type menging (i8* param vs i64 handle,
            # i1 vs i64, i8 vs i64). Coerce op2 naar op1's type (of
            # beide naar i64 als een van beide breder is). C-semantiek:
            # alles is int64_t; ptr == int via handle.
            t1 = op_type
            t2 = self.get_operand_type(inst.operand2)
            # NOO-3860: post-conversion register-lookup — operand_to_string
            # kan een geneste LoadInst hebben ge-emit (%l9 = load i1);
            # get_operand_type(LoadInst) gaf default i64, waardoor
            # icmp i64 %l9, 0 ontstond (pprint/reprlib). De pas-gezette
            # var_types van het ge-emitte register is de waarheid.
            for _os, _which in ((op1, 't1'), (op2, 't2')):
                _m = re.fullmatch(r'%([\w.$-]+)', (_os or '').strip())
                if _m and _m.group(1) in self.var_types:
                    if _which == 't1':
                        t1 = self.var_types[_m.group(1)]
                    else:
                        t2 = self.var_types[_m.group(1)]
            if isinstance(inst.operand2, Register) and inst.operand2.name in self.var_types:
                t2 = self.var_types[inst.operand2.name]
            # internal-ref r8: op1 kan een gep-register (pointer) zijn dat
            # get_operand_type als i64 ziet — var_types weet beter (gui.ll:
            # while-cond op struct-field adres: icmp ne i64 %gep, 0).
            if isinstance(inst.operand1, Register) and inst.operand1.name in self.var_types:
                t1 = self.var_types[inst.operand1.name]
            if op1.startswith('@.str'):
                t1 = 'i8*'
            if op2.startswith('@.str'):
                t2 = 'i8*'
            coerce = []
            if t1 != t2:
                if t1 == 'i64' and (t2.endswith('*') or t2.startswith('%')):
                    # vergelijk als pointers: breng op1 naar t2
                    op1 = self._coerce(op1, t1, t2, coerce)
                    op_type = t2
                elif t2 == 'i64' and t1.endswith('*'):
                    # internal-ref r8: op1 is een pointer (GEP-dest als while-
                    # conditie, contextlib.ll): vergelijk als handle —
                    # ptrtoint op1 naar i64 (icmp ne i64 %gep, 0 = nulltest).
                    op1 = self._coerce(op1, t1, 'i64', coerce)
                    op_type = 'i64'
                elif t1 in self._INT_W and t2 in self._INT_W \
                        and t1 != t2:
                    # vs i64 0-literal, validator.ll reach_contains): C
                    # promoveert beide naar int64 — zext i1 naar i64
                    # i.p.v. icmp i1 %c1, 0(i64). Breedste wint.
                    _w2 = self._INT_W
                    if _w2[t1] >= _w2[t2]:
                        op2 = self._coerce(op2, t2, t1, coerce)
                        op_type = t1
                    else:
                        op1 = self._coerce(op1, t1, t2, coerce)
                        op_type = t2
                elif isinstance(t1, str) and t1.startswith('%') and not t1.endswith('*'):
                    # NOO-3860 r2: struct-by-value vs int-literal (parser:
                    # %ASTNode %load != 0) -> veld-0 handle, icmp op i64.
                    _ev = f"%nc_iev{self.temp_counter}"; self.temp_counter += 1
                    coerce.append(f"{_ev} = extractvalue {t1} {op1}, 0")
                    _v2, _extra = self._field0_to_i64(_ev, t1)
                    coerce.extend(_extra)
                    op1 = _v2
                    op_type = 'i64'
                else:
                    # default: op2 naar op1's type
                    op2 = self._coerce(op2, t2, t1, coerce)
            all_pending = all_pending + ['  ' + c for c in coerce]
            # internal-ref r8: post-coercie normalisatie — als op1 via ptrtoint
            # naar i64 is gebracht (handle-vergelijking) is op_type nu int,
            # maar op2 kan dan nog de pointer-literal 'null' bevatten
            # (fib.ll: icmp eq i64 %nc_cp3, null). null is pointer-only;
            # de int-representatie is 0 (C: (int64_t)p == 0).
            if not op_type.endswith('*') and op2.strip() == 'null':
                op2 = '0'
            prefix = '\n'.join(all_pending) + '\n  ' if all_pending else ''
            return f"{prefix}{dest} = icmp {pred} {op_type} {op1}, {op2}"

    def gen_select(self, inst: SelectInst, llvm_func: LLVMFunction) -> str:
        """Generate branchless select instruction.
        
        This is faster than conditional branches for simple value selection
        because it avoids branch misprediction penalties.
        
        LLVM IR: %result = select i1 %cond, i32 %true_val, i32 %false_val
        """
        dest = self.name_mangler.mangle(inst.dest.name)
        pending = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []
        cond = self.operand_to_string(inst.condition)
        new_p1 = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []
        true_val = self.operand_to_string(inst.true_value)
        new_p2 = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []
        false_val = self.operand_to_string(inst.false_value)
        new_p3 = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []
        all_pending = pending + new_p1 + new_p2 + new_p3

        # internal-ref r4: cond kan i64 zijn (string_equals returned i64) —
        # select vereist i1. trunc i64->i1.
        cond_type = self.get_operand_type(inst.condition)
        if cond_type not in ("i1",):
            ct = f"%nc_sel{self.temp_counter}"
            self.temp_counter += 1
            all_pending.append(f"{ct} = trunc {cond_type} {cond} to i1")
            cond = ct

        # Get the type of the values being selected
        val_type = self.get_operand_type(inst.true_value)

        # internal-ref r4: string-literal operands komen als i8* @.str binnen
        # maar de NC-ABI is i64 handles — beide kanten ptrtoint'en zodat
        # select uniform i64 is (store naar i64* verwacht i64).
        def _to_i64(v: str, vt: str) -> str:
            if vt.endswith('*'):
                t = f"%nc_sp{self.temp_counter}"
                self.temp_counter += 1
                all_pending.append(
                    f"{t} = ptrtoint {vt} {v} to i64")
                return t
            return v
        tv_type = self.get_operand_type(inst.true_value)
        fv_type = self.get_operand_type(inst.false_value)
        if tv_type.endswith('*') or fv_type.endswith('*'):
            true_val = _to_i64(true_val, tv_type)
            false_val = _to_i64(false_val, fv_type)
            val_type = "i64"

        # NOO-3860: select-dest type vastleggen (anders default i64 ->
        # downstream store deed sitofp op een double-select, cache.nc)
        # en ongelijke operand-types unificeren (breedste int wint;
        # int+float -> float via sitofp).
        _intw = {"i1": 0, "i8": 1, "i16": 2, "i32": 3, "i64": 4}
        _fltw = {"half": 0, "float": 1, "double": 2}
        if tv_type != fv_type:
            if tv_type in _intw and fv_type in _intw:
                val_type = tv_type if _intw[tv_type] >= _intw[fv_type] else fv_type
                for _which, _v, _vt in (("t", true_val, tv_type), ("f", false_val, fv_type)):
                    if _vt != val_type:
                        _h = f"%nc_su{self.temp_counter}"; self.temp_counter += 1
                        _op = "trunc" if _intw[_vt] > _intw[val_type] else ("zext" if _vt == "i1" else "sext")
                        all_pending.append(f"{_h} = {_op} {_vt} {_v} to {val_type}")
                        if _which == "t":
                            true_val = _h
                        else:
                            false_val = _h
            elif (tv_type in _fltw and fv_type in _intw) or (tv_type in _intw and fv_type in _fltw):
                val_type = tv_type if tv_type in _fltw else fv_type
                for _which, _v, _vt in (("t", true_val, tv_type), ("f", false_val, fv_type)):
                    if _vt in _intw:
                        _h = f"%nc_su{self.temp_counter}"; self.temp_counter += 1
                        all_pending.append(f"{_h} = sitofp {_vt} {_v} to {val_type}")
                        if _which == "t":
                            true_val = _h
                        else:
                            false_val = _h
                    elif _vt in _fltw and _vt != val_type:
                        _h = f"%nc_su{self.temp_counter}"; self.temp_counter += 1
                        _op = "fpext" if _fltw[_vt] < _fltw[val_type] else "fptrunc"
                        all_pending.append(f"{_h} = {_op} {_vt} {_v} to {val_type}")
                        if _which == "t":
                            true_val = _h
                        else:
                            false_val = _h
        if not hasattr(self, 'var_types'):
            self.var_types = {}
        self.var_types[inst.dest.name] = val_type

        tail = f"{dest} = select i1 {cond}, {val_type} {true_val}, {val_type} {false_val}"
        if all_pending:
            return "\n".join(f"  {x.strip()}" for x in all_pending) + "\n  " + tail
        return tail

    # =====================
    # Parser Instruction Handlers
    # =====================

    def gen_parser_binary(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate binary operation from parser BinaryOp"""
        # Handle both comparison and arithmetic operations
        dest = self.name_mangler.mangle(inst.result) if inst.result else self.new_temp()
        left = self._parser_operand_to_string(inst.left)
        right = self._parser_operand_to_string(inst.right)

        # Determine type (default to i64 for integers)
        op_type = self._infer_parser_operand_type(inst.left)
        is_float = op_type in ("half", "float", "double")

        # Map comparison ops to icmp
        cmp_ops = {"gt", "lt", "ge", "le", "eq", "ne"}
        if inst.op in cmp_ops:
            pred_map = {
                "gt": "sgt",
                "lt": "slt",
                "ge": "sge",
                "le": "sle",
                "eq": "eq",
                "ne": "ne",
            }
            pred = pred_map.get(inst.op, inst.op)
            return f"{dest} = icmp {pred} {op_type} {left}, {right}"

        # Map arithmetic ops
        opcode_map = {
            "add": "fadd" if is_float else "add",
            "sub": "fsub" if is_float else "sub",
            "mul": "fmul" if is_float else "mul",
            "div": "fdiv" if is_float else "sdiv",
        }

        llvm_op = opcode_map.get(inst.op, inst.op)
        return f"{dest} = {llvm_op} {op_type} {left}, {right}"

    def gen_gep(self, inst: GEPInst, llvm_func: LLVMFunction) -> str:
        """Generate LLVM getelementptr instruction for struct field access or pointer arithmetic"""
        dest = self.name_mangler.mangle(inst.dest.name)
        
        # Get the struct type name or base type for pointer arithmetic
        if isinstance(inst.source_type, StructType):
            struct_name = inst.source_type.name
            struct_type_str = f"%{struct_name}"
            is_struct = True
        else:
            # For pointer arithmetic (array indexing on pointers)
            struct_type_str = self.type_mapper.map_type(inst.source_type)
            # Remove trailing * if present (we add it back)
            if struct_type_str.endswith("*"):
                struct_type_str = struct_type_str[:-1]
            is_struct = False
        
        # Track the type of this GEP result
        if not hasattr(self, 'var_types'):
            self.var_types = {}
        if is_struct:
            # Struct field access: result is pointer to field value.
            # internal-ref r5: de GEP instructie EMIT een pointer (i64* for NC
            # i64-velden). var_types moet het emitted type reflecteren —
            # "i64" hier zette leidde tot "store i64 %gep" (ptr zonder
            # ptrtoint, 'defined with type ptr but expected i64').
            # Consumers (store r5-blok, load path) doen ptrtoint/inttoptr.
            self.var_types[inst.dest.name] = "i64*"
        else:
            # internal-ref (perf-klasse): non-struct GEP met POINTER-to-STRUCT
            # source (noodledb_sql_perf ct.chunks: **ColumnarChunk = array
            # van HANDLES): elementen zijn i64-handles, GEEN %ColumnarChunk
            # aggregates. GEP dan als i64-array + var_types i64, zodat de
            # downstream load een i64-handle levert (geen 'load %ColumnarChunk'
            # + inttoptr-op-struct). C-backend: gep=(int64_t*)arr+i.
            _st_raw = getattr(inst, 'source_type', None)
            if type(_st_raw).__name__ == 'PointerType':
                _pee = getattr(_st_raw, 'pointee_type', None)
                if _pee is not None and type(_pee).__name__ == 'StructType':
                    struct_type_str = 'i64'
            # internal-ref r17 (bug 6, pathlib.ll): NON-struct GEP met POINTER-
            # typed source (i8* = **int8 array van string-pointers) adresseert
            # POINTERS. NC slaat pointers op als i64-handles; C-backend:
            # gep = (int64_t*)arr + i; *(int64_t*)gep. Dus element-type i64
            # (niet i8!). Byte-buffers hebben source 'i8' (zonder ster) en
            # blijven i8 (noodledb_test_security). Fix moet het EMITTE GEP-
            # type én var_types beiden op i64 zetten — anders mismatch.
            _src_ty = self.type_mapper.map_type(inst.source_type)
            if _src_ty.endswith('*') and not _src_ty.startswith('%'):
                struct_type_str = 'i64'
            self.var_types[inst.dest.name] = f"{struct_type_str}*"
        
        # Get base pointer
        # internal-ref: prefix-regels (handle-conversies) als list — meerdere
        # instructies (load + inttoptr) kunnen nodig zijn.
        gep_prefix_lines = []
        # internal-ref r8: genest-conversie guard. Het global-base pad hierboven
        # emit zelf al inttoptr naar {struct_type_str}* — het tweede
        # i64-handle pad hieronder mag dan NIET nogmaals casten
        # (macros.ll: %nc_gh1 = inttoptr i64 to i64* gevolgd door
        # inttoptr i64 %nc_gh1 — 'defined with type ptr but expected i64').
        _base_already_ptr = False
        if isinstance(inst.base_ptr, Register):
            base_name = inst.base_ptr.name
            _bt = self.var_types.get(base_name, 'i64')
            # internal-ref: module-global base (@name, i64-handle) — load + inttoptr
            if base_name in self._module_global_names:
                h = f"%nc_gh{self.temp_counter}"
                self.temp_counter += 1
                lreg = f"%nc_gl{self.temp_counter}"
                self.temp_counter += 1
                gep_prefix_lines.append(
                    f"{lreg} = load i64, i64* @{self._mglobal(base_name)}")
                gep_prefix_lines.append(
                    f"{h} = inttoptr i64 {lreg} to {struct_type_str}*")
                base = h
                _base_already_ptr = True
            # For struct field access, use the variable directly (don't load)
            # internal-ref: alléén als het een ECHTE struct-alloca is (var_types
            # begint met '%', uit gen_alloc op een StructType-AllocInst).
            elif is_struct and hasattr(self, 'allocated_vars') and base_name in self.allocated_vars \
                    and _bt.startswith('%') \
                    and base_name not in getattr(self, 'ptr_slot_vars', set()):
                base = self.name_mangler.mangle(base_name)
            # internal-ref: pointer-SLOT (let block: *MemoryBlock): de alloca
            # bevat de struct-pointer. Load hem en gebruik direct als
            # GEP-base (geen inttoptr nodig — het is al %S*).
            elif is_struct and base_name in getattr(self, 'ptr_slot_vars', set()):
                h = f"%nc_ps{self.temp_counter}"
                self.temp_counter += 1
                slot_ty = self.var_types.get(base_name, _bt)
                gep_prefix_lines.append(
                    f"{h} = load {slot_ty}, {slot_ty}* {self.name_mangler.mangle(base_name)}")
                # internal-ref r14: het slot kan als I64-handle ge-schreven zijn
                # (r7d slot-content tracking zet var_types op i64 na een
                # store-i64 op dit slot), terwijl deze GEP een %Struct* base
                # nodig heeft. validator.ll convert_ref_expr: het %operand
                # slot kreeg store i64 %ld_1484, load geeft i64, en de GEP
                # base moet dan inttoptr naar struct-type (legaal: int src).
                if not slot_ty.endswith('*'):
                    h2 = f"%nc_pi{self.temp_counter}"
                    self.temp_counter += 1
                    gep_prefix_lines.append(
                        f"{h2} = inttoptr {slot_ty} {h} to {struct_type_str}*")
                    h = h2
                base = h
            # internal-ref: struct-GEP op een i64 HANDLE-slot (let q = p; q.x = v).
            # %q is een alloca-i64 met daarin de heap-handle; GEP heeft de
            # STRUCT-POINTER nodig: load handle + inttoptr. Parameters en
            # gewone i64-regs bevatten de handle direct: alleen inttoptr.
            # (C-backend referentie: p/q zijn daar int64_t* alias-pointers —
            # reference-semantiek, vandaar handle-model.)
            elif is_struct and _bt == 'i64' and (
                    (hasattr(self, 'allocated_vars') and base_name in self.allocated_vars)
                    or (hasattr(self, 'parameter_names') and base_name in self.parameter_names)):
                h = f"%nc_h{self.temp_counter}"
                self.temp_counter += 1
                if hasattr(self, 'allocated_vars') and base_name in self.allocated_vars:
                    lreg = f"%nc_l{self.temp_counter}"
                    self.temp_counter += 1
                    gep_prefix_lines.append(
                        f"{lreg} = load i64, i64* {self.name_mangler.mangle(base_name)}")
                    gep_prefix_lines.append(
                        f"{h} = inttoptr i64 {lreg} to {struct_type_str}*")
                else:
                    gep_prefix_lines.append(
                        f"{h} = inttoptr i64 {self.name_mangler.mangle(base_name)} to {struct_type_str}*")
                base = h
            # internal-ref: array-buffer bases (alloca'd in gen_alloc) zijn
            # zelf al pointers — direct gebruiken, niet laden.
            elif not is_struct and hasattr(self, 'array_buffer_vars') \
                    and base_name in self.array_buffer_vars:
                base = self.name_mangler.mangle(base_name)
            else:
                base = self.operand_to_string(inst.base_ptr)
                # internal-ref r5: struct-GEP base is een i64 HANDLE uit een
                # call-result (noodle_alloc/sizeof) of expressie — de GEP
                # verwacht %Struct*. inttoptr (bug70_test*.ll:
                # getelementptr %TestNode, %TestNode* %t_10971 waar
                # %t_10971 = call i64 @noodle_alloc).
                if is_struct and isinstance(inst.base_ptr, Register):
                    _bt2 = self.var_types.get(base_name, 'i64')
                    if not _bt2.endswith('*'):
                        h = f"%nc_gb{self.temp_counter}"
                        self.temp_counter += 1
                        gep_prefix_lines.append(
                            f"{h} = inttoptr i64 {base} to {struct_type_str}*")
                        base = h
        else:
            base = self.operand_to_string(inst.base_ptr)
            # internal-ref fix2b (noo632): struct-GEP op een INLINE CALL die
            # het STRUCT BY-VALUE retourneert (mk632(3).b). operand_to_string
            # emit `%c1 = call %Rec632 @mk632(...)` in pending_instructions
            # en geeft %c1 terug — een aggregate-WAARDE, geen pointer.
            # GEP-base moet %Rec632* zijn: spill naar een temp alloca en
            # gebruik het slot-adres (zelfde patroon als coerce-pad r8
            # %nc_sv). De spill-regels landen in gep_prefix_lines en de
            # internal-ref flush plaatst de call-def ervóór -> SSA-volgorde
            # call -> alloca -> store -> GEP. Zonder dit:
            # "'%c1' defined with type '%Rec632' but expected 'ptr'"
            # (noodledb_test_noo632, mass-compile-gate internal-ref).
            if is_struct and isinstance(inst.base_ptr, CallInst):
                _callee = getattr(getattr(inst.base_ptr, 'function', None),
                                  'name', '')
                _crt = self.function_return_types.get(_callee, 'i64')
                if _crt.startswith('%') and not _crt.endswith('*'):
                    slot = f"%nc_gs{self.temp_counter}"
                    self.temp_counter += 1
                    gep_prefix_lines.append(f"{slot} = alloca {_crt}, i64 1")
                    gep_prefix_lines.append(
                        f"store {_crt} {base}, {_crt}* {slot}")
                    base = slot

        # internal-ref: NC arrays zijn int64 handles (internal-ref). Als de base een
        # geladen handle is (i64) en geen directe array-buffer/struct,
        # converteer naar pointer: inttoptr vóór de GEP-regel.
        # (C-backend doet dit impliciet via int64_t casts.)
        # internal-ref: schrijft nu in gep_prefix_lines (uniform met bovenstaande).
        if not is_struct and not _base_already_ptr:
            # internal-ref (runtime-klasse): base kan ook een MemoryRef zijn
            # (ghost-alloca slot) waarvan operand_to_string een %l<N> i64-
            # load-temp emit — dan geen Register-base maar WEL een i64-
            # waarde die inttoptr nodig heeft.
            _bp_reg = inst.base_ptr if isinstance(inst.base_ptr, Register) \
                else getattr(inst.base_ptr, 'address', None)
            bn = _bp_reg.name if isinstance(_bp_reg, Register) else None
            _bt_w = self.var_types.get(bn, 'i64') if bn else ''
            # internal-ref r11: smalle int-bases (i8/i16/i32 handles uit char-
            # slots, validator.ll: %load = load i8 uit %buf-alloca) zijn
            # AFGEKAPTE 64-bit handles. C-backend leest ze als int64_t
            # (integer promotion) — sext naar i64, dan inttoptr.
            _narrow = _bt_w in ('i1', 'i8', 'i16', 'i32')
            # internal-ref (runtime-klasse): base ge-emit als %l<N>-load-temp
            # (ghost-alloca slot zoals gep_addr_137509) is een i64-WAARDE,
            # ook al staat var_types op 'i64*' — zonder inttoptr geeft de
            # chained-GEP "getelementptr i64, i64* %l12" met %l12: i64
            # -> "defined with type 'i64' but expected 'ptr'" (runtime.ll
            # jit_compile hot_functions[i].jit_compiled).
            _base_is_loadtemp = (base.startswith('%l') and base[2:].isdigit()
                                 and self.var_types.get(base.lstrip('%'), '') == 'i64')
            if (bn is None or bn not in getattr(self, 'array_buffer_vars', set())) \
                    and (_bt_w == 'i64' or _narrow or _base_is_loadtemp) \
                    and not (bn is not None
                             and hasattr(self, 'allocated_vars')
                             and bn in self.allocated_vars
                             and self.var_types.get(bn, '').startswith('%')):
                h = f"%nc_int{self.temp_counter}"
                self.temp_counter += 1
                if _narrow and base.startswith('%'):
                    _sh2 = f"%nc_bw{self.temp_counter}"
                    self.temp_counter += 1
                    _op2 = "zext" if _bt_w == "i1" else "sext"
                    gep_prefix_lines.append(
                        f"{_sh2} = {_op2} {_bt_w} {base} to i64")
                    base = _sh2
                import os as _os, sys as _sys
                if _os.environ.get('NOO3158_DBG'):
                    print(f"[GEPDBG] base={base} bn={bn} _bt_w={_bt_w!r} "
                          f"vt_bn={self.var_types.get(bn)!r} "
                          f"vt_base={self.var_types.get(base.lstrip('%'))!r} "
                          f"slot_ct={self._slot_content_types.get(bn)!r} "
                          f"ptr_slot={bn in getattr(self,'ptr_slot_vars',set())} "
                          f"arrbuf={bn in getattr(self,'array_buffer_vars',set())}", file=_sys.stderr)
                gep_prefix_lines.append(
                    f"{h} = inttoptr i64 {base} to "
                    f"{struct_type_str}*")
                base = h

        # internal-ref (klasse C): STRUCT-GEP op een base die een geladen
        # HANDLE is (i64) — de elif-keten hierboven dekt globals, echte
        # struct-allocs, ptr-slots en handle-slots, maar NIET het geval
        # waarin operand_to_string een LOAD-temp (%l<N>) teruggeeft voor
        # een gep_addr_*-slot of copy-through: de load emit 'load i64' en
        # de GEP zegt dan '%Struct* %l3' -> "defined with type 'i64' but
        # expected 'ptr'" (nc_to_nir.ll LoopContext, ultra_memory.ll
        # UltraTierStats). C-backend semantiek: handle = pointer-waarde;
        # inttoptr naar het struct-type (zelfde als internal-ref r14-pad).
        if is_struct and base.startswith('%'):
            _bt_c = self.var_types.get(base.lstrip('%'), '')
            if _bt_c in ('i64', 'i1', 'i8', 'i16', 'i32'):
                h = f"%nc_gbc{self.temp_counter}"
                self.temp_counter += 1
                gep_prefix_lines.append(
                    f"{h} = inttoptr {_bt_c} {base} to {struct_type_str}*")
                base = h
        
        # Convert indices to LLVM format
        # - For struct field access: first index is i32 0 (struct offset), then i32 field_idx
        # - For pointer arithmetic: just i64 index
        indices = []
        for idx in inst.indices:
            idx_val = self.operand_to_string(idx)
            # internal-ref r10: smalle int-regs (i8/i16/i32) als GEP-index zijn
            # illegaal — C-backend doet integer promotion (i8-index +
            # 2-header als int). unicodedata.ll: %idx_adj geladen uit een
            # char-slot (i8) moet naar i64 ge-sext vóór gebruik.
            if isinstance(idx, Register):
                _it = self.var_types.get(idx.name, '')
                _widened = {'i1': 0, 'i8': 1, 'i16': 2, 'i32': 3}
                if _it in _widened and idx_val.startswith('%'):
                    _sh = f"%nc_ix{self.temp_counter}"
                    self.temp_counter += 1
                    gep_prefix_lines.append(
                        f"{_sh} = sext {_it} {idx_val} to i64")
                    idx_val = _sh
            # internal-ref r10: @.str-globals als GEP-index (ultra_memory_manager:
            # `i64 @.str.1` — string-key array-lookup) — ptrtoint naar i64
            # eerst, want een GEP-index moet een integer zijn.
            if idx_val.strip().startswith('@.str'):
                _sh = f"%nc_ig{self.temp_counter}"
                self.temp_counter += 1
                gep_prefix_lines.append(
                    f"{_sh} = ptrtoint i8* {idx_val.strip()} to i64")
                idx_val = _sh
            if is_struct:
                # Struct field access uses i32
                # internal-ref (klasse B): index-REGISTER met i64-type moet ook
                # ALS i64 in de GEP staan — "i32 %load" waar %load een i64
                # is geeft "defined with type 'i64' but expected 'i32'"
                # (benchmark_ultramemory results[i], sql_parser tokens[n]).
                # LLVM-GEP indices mogen elk integer-type zijn (LangRef),
                # dus emit het werkelijke register-type. Literal-indexen
                # blijven i32.
                _idx_ll = "i32"
                # internal-ref: raadpleeg var_types voor de EMITTED index-
                # string — bij een Register met onbekende naam (namespace/
                # type) emit operand_to_string een %nc_box-temp (i64 via
                # ptrtoint) en staat het type op de TEMP-naam, niet op
                # idx.name. Zonder deze lookup: "defined with type 'i64'
                # but expected 'i32'" (inc_probe r285867). Geport vanuit
                # publieke staging.
                if idx_val.startswith('%'):
                    _cands = [idx_val.strip().lstrip('%')]
                    if isinstance(idx, Register):
                        _cands.append(idx.name)
                    for _c in _cands:
                        _it2 = self.var_types.get(_c, '')
                        if _it2 in ('i64', 'i32', 'i16', 'i8', 'i1'):
                            _idx_ll = _it2
                            break
                indices.append(f"{_idx_ll} {idx_val}")
            else:
                # Pointer arithmetic uses i64
                indices.append(f"i64 {idx_val}")
        
        # internal-ref: geneste calls als GEP-base (bv. base_ptr=CallInst uit
        # `(ndb_astptrarr_get(a,i)).veld`) landen via operand_to_string ->
        # _generate_nested_call in pending_instructions. gen_gep flushte
        # die NIET: de call-def verscheen pas bij de volgende instructie
        # (gen_icmp), NA de GEP-regel die het resultaat al gebruikt ->
        # use-before-def in LLVM. clang -O0 accepteert dit zonder verifier-
        # error en leest een ongeinitialiseerd spill-slot (bewezen: SEGV in
        # ndb_exec_select op movq 0x190(%rax) met rax=garbage uit een
        # nooit-beschreven -0x7a38(%rbp) slot). Fix: flush pending VÓÓR
        # de GEP-regels. Volgorde is SSA-valid: alle pend-defs (base-call
        # + index-calls) staan vóór hun uses (inttoptr-prefixes + GEP).
        _p1410 = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []
        if _p1410:
            gep_prefix_lines = _p1410 + gep_prefix_lines
        
        # internal-ref: non-struct GEPs met MEERDERE indices zijn ILLEGAAL in LLVM
        # (alleen aggregates mogen multi-index; i64 is geen aggregate). De
        # C-backend chaint die gevallen: _gep1 = base+0; _gep2 = _gep1+0.
        # Zelfde strategie hier: emit één GEP per index, elk op het vorige
        # resultaat. (Komt o.a. voor bij p.x-loads waar de NIR-converter de
        # base als i64-handle ziet en [0,0]-indices meegeeft.)
        if not is_struct and len(indices) > 1:
            # internal-ref r8: var_types + gep_result_regs ook voor het chained-pad
            # (return hieronder sloeg de registratie op regel ~3225 over —
            # channel.ll: %gep_132 was dan 'i64' in var_types en de
            # MemoryRef-arg-coercie vuurde niet: 'ptr but expected i64').
            self.var_types[inst.dest.name] = f"{struct_type_str}*"
            if not hasattr(self, 'gep_result_regs'):
                self.gep_result_regs = set()
            self.gep_result_regs.add(inst.dest.name)
            chained = []
            cur_base = base
            for k, idx_str in enumerate(indices):
                # internal-ref fix: de LAATSTE GEP krijgt de dest-naam — NIR's
                # LoadInst address refereert aan de GEP-dest, dus het finale
                # veld-adres moet op de naam staan (was: eerste index kreeg
                # dest -> load las offset 0 = verkeerd veld, P09 3707 vs 3730).
                if k == len(indices) - 1:
                    d = dest
                else:
                    d = f"%nc_gc{self.temp_counter}"
                    self.temp_counter += 1
                chained.append(
                    f"{d} = getelementptr {struct_type_str}, {struct_type_str}* {cur_base}, {idx_str}")
                cur_base = d
            gep_prefix_lines.extend(chained[:-1])
            return (("\n  ".join(gep_prefix_lines) + "\n  " if gep_prefix_lines else "")
                    + chained[-1])
        
        indices_str = ", ".join(indices)
        
        # (r7f: oud duplicate var_types-blok verwijderd — regel 2949 zet
        # al het correcte emitted type 'i64*'; dit blok schreef het terug
        # naar 'i64' waardoor downstream "inttoptr i64 %gep" op een ptr
        # werd ge-emit — compiler.ll/concurrent klasse.)
        # internal-ref: registreer GEP-resultaatregisters (array element adressen)
        if not hasattr(self, 'gep_result_regs'):
            self.gep_result_regs = set()
        self.gep_result_regs.add(inst.dest.name)
        
        # Generate GEP: getelementptr Type, Type* %base, indices...
        # (gep_prefix_lines bevat evt. handle-conversies + chained GEPs vóór de GEP)
        return (("\n  ".join(gep_prefix_lines) + "\n  " if gep_prefix_lines else "")
                + f"{dest} = getelementptr {struct_type_str}, {struct_type_str}* {base}, {indices_str}")

    def gen_bitcast(self, inst: BitcastInst, llvm_func: LLVMFunction) -> str:
        """Generate type conversion instruction.
        
        Handles different conversion types:
        - bitcast: Pointer to pointer or same category types
        - inttoptr: Integer to pointer conversion
        - ptrtoint: Pointer to integer conversion (including function pointers)
        
        LLVM bitcast CANNOT convert between integers and pointers.
        Use inttoptr/ptrtoint for those cases.
        """
        dest = self.name_mangler.mangle(inst.dest.name)

        # internal-ref r16: pending flush aan het BEGIN — operand_to_string kan
        # geneste GEP-operanden in pending_instructions parkeren (r7-pad).
        # Zonder flush werd de cast-regel ge-emit vóór de GEP-definitie
        # (gui.ll: "%cast = bitcast i64 %t_.. " vóór "%t_.. = getelementptr")
        # -> "instruction forward referenced". Patroon = gen_call/gen_arith.
        _pend0 = getattr(self, 'pending_instructions', [])
        self.pending_instructions = []

        def _flush(body: str) -> str:
            # prepend eerder gespoogde pending-regels (incl. evt. nieuwe
            # pending uit _coerce-paden hieronder)
            _new = getattr(self, 'pending_instructions', [])
            self.pending_instructions = []
            _all = _pend0 + _new
            if not _all:
                return body
            pre = '\n'.join(ln if ln.startswith('  ') else '  ' + ln
                            for ln in _all)
            return pre + '\n' + body

        # Check if value is a GlobalSymbol (function pointer)
        if isinstance(inst.value, GlobalSymbol):
            # Function pointer to integer: use ptrtoint
            func_name = inst.value.name
            value_str = f"@{func_name}"
            dst_type = self.type_mapper.map_type(inst.dst_type)
            
            # Get actual function signature for correct type
            if func_name in self.function_signatures:
                sig = self.function_signatures[func_name]
                ret_type = sig.get('return', 'i64')
                params = sig.get('params', [])
                param_str = ', '.join(params) if params else ''
                func_type = f"{ret_type} ({param_str})*"
            else:
                # Fallback: assume no parameters
                func_type = "i64 ()*"
            
            # Track the result type
            if not hasattr(self, 'var_types'):
                self.var_types = {}
            self.var_types[inst.dest.name] = dst_type
            return _flush(f"{dest} = ptrtoint {func_type} {value_str} to {dst_type}")
        
        # Get the value to cast
        value = self.operand_to_string(inst.value)

        # Get source and destination types
        src_type = self.type_mapper.map_type(inst.src_type)
        dst_type = self.type_mapper.map_type(inst.dst_type)

        # internal-ref: NIR src_type kan 'int' zeggen terwijl de value-reg op
        # runtime een POINTER is (bijv. GEP-copy van een *void param).
        # Gebruik het bekende runtime-type uit var_types.
        # internal-ref r9: lookup ALGEMEEN (niet alleen ptr) — ook FLOAT-regs
        # (fadd double %ms, 0.0 param-copies): NIR zei i64, gen_bitcast
        # emitte dan trunc i64->i32 op een double-reg (benchmark_noodledb,
        # parser, interpreter: 'defined with type double but expected i64').
        # Met runtime-src wordt dit fptosi double->i32 (C: (int32_t)ms).
        # internal-ref r16: ook GEPInst als directe operand (r7 pending-pad in
        # operand_to_string) — het emitted pointer-type staat in
        # var_types[gep.dest.name]. Zonder deze lookup blijft src_type 'i64'
        # en emitte de final bitcast i64->i64 op een PTR-reg
        # (gui-include-ll: "'%t_..' defined with type 'ptr' but expected 'i64'").
        _val_reg_name = None
        if isinstance(inst.value, Register):
            _val_reg_name = inst.value.name
        elif getattr(inst.value, 'dest', None) is not None \
                and hasattr(inst.value.dest, 'name'):
            _val_reg_name = inst.value.dest.name
        if _val_reg_name:
            rt = self.var_types.get(_val_reg_name)
            if rt and rt != src_type:
                # alleen overrideen naar een CONCREET type (geen lege
                # placeholders); struct-by-value (%S) laat int-casts staan
                if rt in ("i1", "i8", "i16", "i32", "i64",
                          "half", "float", "double") or rt.endswith('*'):
                    src_type = rt

        # internal-ref: string-globals (@.str.N) zijn POINTERS, geen ints. Een
        # BitcastInst met src @.str.N en src_type=i64 (NIR dacht: int
        # handle) moet als i8*-naar-doel gaan: alleen ptrtoint is dan nog
        # nodig, of niets als het doel zelf al pointer is.
        if value.startswith('@.str'):
            # echte source: i8* (string global)
            src_type = 'i8*'
            if not dst_type.endswith('*'):
                # internal-ref r17: registreer het resultaat-type VOOR de
                # early-return. Zonder deze regel zag de store-laag een
                # ongetypeerd dest (default i64) en coerce-de daarna nogmaals
                # (trunc i64->i8 op een i8-register = illegaal;
                # noodledb_test_security.ll "g" as int8).
                self.var_types[inst.dest.name] = dst_type
                # doel is int: @.str is al een pointer -> ptrtoint
                return _flush(f"{dest} = ptrtoint i8* {value} to {dst_type}")

        # Track the result type
        if not hasattr(self, 'var_types'):
            self.var_types = {}
        self.var_types[inst.dest.name] = dst_type
        
        # Determine if types are pointers
        src_is_ptr = src_type.endswith('*')
        dst_is_ptr = dst_type.endswith('*')
        
        # Choose the right instruction based on type categories
        if src_is_ptr and not dst_is_ptr:
            # internal-ref: ptr -> double bestaat niet in LLVM (ptrtoint target
            # moet integer zijn). Eerst ptrtoint naar i64; als het doel een
            # float-type is daarna sitofp. Voorheen werd ptrtoint ... to
            # double ge-emit (format: invalid cast opcode, invalid .ll).
            if dst_type in ("double", "float", "half"):
                _pi = f"%nc_p2i{self.temp_counter}"
                self.temp_counter += 1
                return _flush(f"{_pi} = ptrtoint {src_type} {value} to i64\n"
                              f"  {dest} = sitofp i64 {_pi} to {dst_type}")
            # Pointer to integer: use ptrtoint
            return _flush(f"{dest} = ptrtoint {src_type} {value} to {dst_type}")
        elif not src_is_ptr and dst_is_ptr:
            # internal-ref r14b: by-VALUE struct -> pointer naar ( hetzelfde
            # struct-type. inttoptr werkt alleen op ints, niet op structs
            # (validator.ll: "invalid cast opcode for cast from
            # '%SSAUseList' to 'ptr'"). C-semantiek: by-value arg naar
            # *T-param = adresseer de alloca. Spill naar temp-slot en geef
            # het ADRES (spiegel van _coerce's %nc_sv-pad).
            if src_type.startswith('%') and dst_type == src_type + '*':
                slot = f"%nc_sc{self.temp_counter}"
                self.temp_counter += 1
                return _flush((f"{slot} = alloca {src_type}, i64 1\n"
                        f"  store {src_type} {value}, {src_type}* {slot}\n"
                        f"  {dest} = getelementptr {src_type}, "
                        f"{src_type}* {slot}, i32 0"))
            # Integer to pointer: use inttoptr
            # NOO-3860: float -> pointer via bitcast naar i64 eerst
            # (inttoptr double is illegaal, yaml.nc).
            if src_type in ("half", "float", "double"):
                _b = f"%nc_bf{self.temp_counter}"
                self.temp_counter += 1
                return _flush(f"{_b} = bitcast {src_type} {value} to i64\n"
                              f"  {dest} = inttoptr i64 {_b} to {dst_type}")
            return _flush(f"{dest} = inttoptr {src_type} {value} to {dst_type}")
        elif not src_is_ptr and not dst_is_ptr and src_type != dst_type:
            # internal-ref: int->int en float->float casts zijn GEEN bitcast
            # (bitcast vereist gelijke breedte + zelfde category). LLVM
            # gebruikt trunc/zext/sext voor ints, fptrunc/fpext voor
            # floats, sitofp/fptosi voor int<->float.
            int_tys = {"i1", "i8", "i16", "i32", "i64"}
            flt_tys = {"half", "float", "double"}
            widths = {"i1": 1, "i8": 8, "i16": 16, "i32": 32, "i64": 64,
                      "half": 16, "float": 32, "double": 64}
            if src_type in int_tys and dst_type in int_tys:
                op = "trunc" if widths[src_type] > widths[dst_type] else \
                     ("sext" if src_type != "i1" else "zext")
                return _flush(f"{dest} = {op} {src_type} {value} to {dst_type}")
            if src_type in flt_tys and dst_type in flt_tys:
                op = "fptrunc" if widths[src_type] > widths[dst_type] else "fpext"
                return _flush(f"{dest} = {op} {src_type} {value} to {dst_type}")
            if src_type in int_tys and dst_type in flt_tys:
                return _flush(f"{dest} = sitofp {src_type} {value} to {dst_type}")
            if src_type in flt_tys and dst_type in int_tys:
                return _flush(f"{dest} = fptosi {src_type} {value} to {dst_type}")
            # onbekende combinatie: laat LLVM klagen (bitcast-fallback)
        # Both pointers or same type: use bitcast
        return _flush(f"{dest} = bitcast {src_type} {value} to {dst_type}")

    def gen_parser_ret(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate return from parser RetOp"""
        if inst.value:
            value = self._parser_operand_to_string(inst.value)
            # Use the function's declared return type for the return instruction
            # This ensures type consistency with the function signature
            ret_type = llvm_func.return_type
            return f"ret {ret_type} {value}"
        return "ret void"

    def gen_parser_call(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate call from parser CallOp"""
        args = []
        for arg in inst.args:
            arg_str = self._parser_operand_to_string(arg)
            arg_type = self._infer_parser_operand_type(arg)
            args.append(f"{arg_type} {arg_str}")

        args_str = ", ".join(args)
        func_name = inst.func

        if inst.result:
            dest = self.name_mangler.mangle(inst.result)
            # Use function return type as default for calls within the function
            # This ensures type consistency with the containing function's signature
            ret_type = llvm_func.return_type
            self.var_types[inst.result.lstrip("%")] = ret_type
            return f"{dest} = call {ret_type} @{func_name}({args_str})"
        else:
            return f"call void @{func_name}({args_str})"

    def gen_parser_branch(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate branch from parser BranchOp"""
        return f"br label %{inst.target}"

    def gen_parser_cond_branch(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate conditional branch from parser ConditionalBranchOp"""
        cond = self._parser_operand_to_string(inst.condition)
        return f"br i1 {cond}, label %{inst.true_target}, label %{inst.false_target}"

    def gen_parser_tensor(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate tensor operation from parser TensorOp"""
        dest = self.name_mangler.mangle(inst.result) if inst.result else self.new_temp()
        args = [self._parser_operand_to_string(a) for a in inst.args]

        # Map tensor ops to runtime calls
        tensor_ops = {
            "new": ("float*", "noodle_tensor_new", "i64"),
            "matmul": ("float*", "noodle_tensor_matmul", "float*, float*"),
            "relu": ("float*", "noodle_tensor_relu", "float*"),
            "add": ("float*", "noodle_tensor_add", "float*, float*"),
        }

        if inst.op in tensor_ops:
            ret_type, func_name, _ = tensor_ops[inst.op]
            args_str = ", ".join(f"float* {a}" for a in args)

            decl = f"declare {ret_type} @{func_name}({', '.join(['float*'] * len(args))})"
            llvm_func.add_declaration(decl)
            self.declared_functions.add(decl)

            return f"{dest} = call {ret_type} @{func_name}({args_str})"

        # Generic tensor op
        args_str = ", ".join(f"float* {a}" for a in args)
        decl = f"declare float* @noodle_tensor_{inst.op}({', '.join(['float*'] * len(args))})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* @noodle_tensor_{inst.op}({args_str})"

    def gen_parser_load(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate load from parser LoadOp"""
        dest = self.name_mangler.mangle(inst.result) if inst.result else self.new_temp()
        addr = inst.ptr.name if hasattr(inst.ptr, "name") else str(inst.ptr)
        return f"{dest} = load i64, i64* {addr}"

    def gen_parser_store(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate store from parser StoreOp"""
        addr = inst.ptr.name if hasattr(inst.ptr, "name") else str(inst.ptr)
        value = inst.value.name if hasattr(inst.value, "name") else str(inst.value)
        return f"store i64 {value}, i64* {addr}"

    def gen_parser_alloc(self, inst, llvm_func: LLVMFunction) -> str:
        """Generate alloc from parser AllocOp"""
        dest = self.name_mangler.mangle(inst.result) if inst.result else self.new_temp()
        size = inst.size
        return f"{dest} = alloca i8, i64 {size}"

    # =====================
    # Parser Operand Helpers
    # =====================

    def _parser_operand_to_string(self, op) -> str:
        """Convert parser Operand to LLVM string"""
        if hasattr(op, "name"):
            name = op.name
            if name.startswith("%"):
                return self.name_mangler.mangle(name[1:])
            return name
        return str(op)

    def _infer_parser_operand_type(self, op) -> str:
        """Infer LLVM type for parser operand"""
        if hasattr(op, "name"):
            name = op.name
            # Check if we know this variable's type
            if name in self.var_types:
                return self.var_types[name]
            # Strip % and check again
            clean_name = name.lstrip("%")
            if clean_name in self.var_types:
                return self.var_types[clean_name]
            # Check if it's a number
            if name.isdigit() or (name.startswith("-") and name[1:].isdigit()):
                return "i64"
            try:
                float(name)
                return "double"
            except ValueError:
                pass
        return "i64"  # Default

    # =====================
    # Tensor Operations
    # =====================

    def gen_tensor_new(self, inst: TensorNewInst, llvm_func: LLVMFunction) -> str:
        """Generate tensor allocation"""
        dest = self.name_mangler.mangle(inst.dest.name)

        # Calculate size from dimensions
        total_elements = 1
        for dim in inst.dimensions.dimensions:
            if isinstance(dim, int):
                total_elements *= dim

        # Allocate memory for tensor data
        size_bytes = total_elements * 4  # Assume f32 elements

        # Call malloc
        malloc_decl = "declare i8* @malloc(i64)"
        llvm_func.add_declaration(malloc_decl)
        self.declared_functions.add(malloc_decl)

        temp = self.new_temp()
        lines = [
            f"{temp} = call i8* @malloc(i64 {size_bytes})",
            f"{dest} = bitcast i8* {temp} to float*",
        ]
        return "\n  ".join(lines)

    def gen_tensor_matmul(self, inst: TensorMatmulInst, llvm_func: LLVMFunction) -> str:
        """Generate matrix multiplication call"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)

        # Declare external matmul function
        decl = "declare float* @noodle_tensor_matmul(float*, float*)"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* @noodle_tensor_matmul(float* {op1}, float* {op2})"

    def gen_tensor_relu(self, inst: TensorReluInst, llvm_func: LLVMFunction) -> str:
        """Generate ReLU on tensor"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op = self.operand_to_string(inst.operand)

        # Declare external relu function
        decl = "declare float* @noodle_tensor_relu(float*)"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* @noodle_tensor_relu(float* {op})"

    # =====================
    # AI Operations
    # =====================

    def gen_attention_scaled_dot(
        self, inst: AttentionScaledDotInst, llvm_func: LLVMFunction
    ) -> str:
        """Generate scaled dot attention"""
        dest = self.name_mangler.mangle(inst.dest.name)
        q = self.operand_to_string(inst.query)
        k = self.operand_to_string(inst.key)
        v = self.operand_to_string(inst.value)

        decl = "declare float* @noodle_attn_scaled_dot(float*, float*, float*)"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* @noodle_attn_scaled_dot(float* {q}, float* {k}, float* {v})"

    def gen_attention_multihead(self, inst: AttentionMultiHeadInst, llvm_func: LLVMFunction) -> str:
        """Generate multi-head attention"""
        dest = self.name_mangler.mangle(inst.dest.name)
        q = self.operand_to_string(inst.query)
        k = self.operand_to_string(inst.key)
        v = self.operand_to_string(inst.value)
        heads = self.operand_to_string(inst.num_heads)

        decl = "declare float* @noodle_attn_multihead(float*, float*, float*, i32)"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* @noodle_attn_multihead(float* {q}, float* {k}, float* {v}, i32 {heads})"

    def gen_norm_layer(self, inst: NormLayerInst, llvm_func: LLVMFunction) -> str:
        """Generate layer normalization"""
        dest = self.name_mangler.mangle(inst.dest.name)
        x = self.operand_to_string(inst.input)
        gamma = self.operand_to_string(inst.gamma)
        beta = self.operand_to_string(inst.beta)

        decl = "declare float* @noodle_norm_layer(float*, float*, float*)"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* @noodle_norm_layer(float* {x}, float* {gamma}, float* {beta})"

    def gen_norm_batch(self, inst: NormBatchInst, llvm_func: LLVMFunction) -> str:
        """Generate batch normalization"""
        dest = self.name_mangler.mangle(inst.dest.name)
        x = self.operand_to_string(inst.input)
        gamma = self.operand_to_string(inst.gamma)
        beta = self.operand_to_string(inst.beta)

        decl = "declare float* @noodle_norm_batch(float*, float*, float*)"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* @noodle_norm_batch(float* {x}, float* {gamma}, float* {beta})"

    def gen_activation(self, inst: ActivationInst, llvm_func: LLVMFunction) -> str:
        """Generate activation function call"""
        dest = self.name_mangler.mangle(inst.dest.name)
        x = self.operand_to_string(inst.input)

        # Map activation functions to external calls
        func_map = {
            "relu": "@noodle_act_relu",
            "gelu": "@noodle_act_gelu",
            "softmax": "@noodle_act_softmax",
            "sigmoid": "@noodle_act_sigmoid",
            "tanh": "@noodle_act_tanh",
        }

        func_name = func_map.get(inst.opcode, f"@noodle_act_{inst.opcode}")
        decl = f"declare float* {func_name}(float*)"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call float* {func_name}(float* {x})"

    # =====================
    # Helper Methods
    # =====================

    def _is_defined_register(self, name: str) -> bool:
        """internal-ref r4: is deze register-naam ergens gedefinieerd?

        param | alloca (allocated_vars) | global | gedefinieerd als dest in
        een willekeurige instructie van de huidige functie. De ghost-reg
        fallback registreert zich ook in allocated_vars, dus die vallen
        hieronder automatisch mee.
        """
        if hasattr(self, 'parameter_names') and name in self.parameter_names:
            return True
        if name in getattr(self, 'allocated_vars', set()):
            return True
        if name in getattr(self, '_module_global_names', set()):
            return True
        return name in getattr(self, '_current_fn_defined_regs', set())

    def _box_global_counter(self, name: str) -> int:
        """internal-ref r4: stabiele global-index per naam (één @.nc_box_N per
        unieke naam per module); herhaalde calls hergebruiken de global
        maar krijgen een verse temp per call-site."""
        if not hasattr(self, '_box_gidx'):
            self._box_gidx: dict[str, int] = {}
        if name not in self._box_gidx:
            self._box_gidx[name] = len(self._box_gidx)
        return self._box_gidx[name]

    def _box_unknown_name(self, name: str) -> str:
        """internal-ref r4: onbekende naam (namespace/type zoals Array, os,
        native) boxen als string-constante — zelfde semantiek als de
        C-backend (SELFHOST-048). private constant + ptrtoint -> i64."""
        # internal-ref guard: TEMP-namen (new_temp: prefix_counter, zie
        # nc_to_nir new_temp) zijn GEEN user-identifiers. Als zo'n naam
        # hier aankomt is zijn definitie verloren (bewezen geval: DCE
        # verwijderde een LoadInst waarvan de use in een GENESTE GEPInst
        # in Store.value zat — get_operands zag de indices niet). Boxen
        # maakt er stil een pointer-som mee (tok.text = source +
        # adres("load_9146") = 2*source-41611, SEGV). Dan hard falen:
        # build-fout is beter dan een stilletjes verkeerde binary.
        import re as _re
        if _re.fullmatch(r'(t|ld|load|arg|gep|cast|ptrval|sc_res|sc|nc_\w+?)_\d+', name):
            raise RuntimeError(
                f"internal-ref: temp-register '{name}' is niet gedefinieerd "
                f"maar wordt gebruikt — definitie verloren (DCE/geneste-"
                f"instructie-klasse). Bouw met --no-optimize om te "
                f"confirmeren; dit is een compiler-bug, geen user-code.")
        escaped = "".join(
            f"\\{ord(c):02X}" if not (c.isalnum() or c == "_") else c
            for c in name)
        n = len(name)
        gname = f"@.nc_box_{self._box_global_counter(name)}"
        # Global constants verzamelen we via string-globals pad: voeg
        # toe aan module-output als late global (na functies mag niet;
        # we registreren in self._late_globals die generate() emit).
        if not hasattr(self, '_late_globals'):
            self._late_globals: list[str] = []
        if gname not in getattr(self, '_late_global_names', set()):
            if not hasattr(self, '_late_global_names'):
                self._late_global_names = set()
            self._late_global_names.add(gname)
            if not hasattr(self, '_late_globals'):
                self._late_globals: list[str] = []
            self._late_globals.append(
                f'{gname} = private constant [{n} x i8] c"{escaped}"')
        h = f"%nc_box{self.temp_counter}"
        self.temp_counter += 1
        if not hasattr(self, 'pending_instructions'):
            self.pending_instructions = []
        self.pending_instructions.append(
            f"  {h} = ptrtoint i8* {gname} to i64")
        # internal-ref (GEP-index i64/i32): registreer het temp-type — gen_gep
        # raadpleegt var_types voor de EMITTED index-string; zonder deze
        # registratie valt een %nc_box-temp als index terug op i32 terwijl
        # de definitie i64 is (inc_probe r285867: "defined with type 'i64'
        # but expected 'i32'"). Geport vanuit publieke staging.
        if not hasattr(self, 'var_types'):
            self.var_types = {}
        self.var_types[h[1:]] = 'i64'
        return h

    def _struct_size_bytes(self, ptr_ty: str) -> int:
        """internal-ref: byte-grootte van een %Struct* LLVM-type.

        Via type_mapper.struct_info (veld-lijst) indien aanwezig; anders
        16 (veilige default voor kleine structs). Alle NC-velden zijn
        int64-slots (C-backend-pariteit), dus 8 bytes per veld.
        """
        sname = ptr_ty[:-1] if ptr_ty.endswith('*') else ptr_ty
        mapper = getattr(self, 'type_mapper', None)
        if mapper is None:
            return 16
        info = getattr(mapper, 'struct_info', None)
        if isinstance(info, dict) and sname in info:
            try:
                return max(8, 8 * len(info[sname]))
            except TypeError:
                return 16
        types = getattr(mapper, 'struct_types', None)
        if isinstance(types, dict) and sname in types:
            try:
                return max(8, 8 * len(types[sname]))
            except TypeError:
                16
        return 16

    def operand_to_string(self, op: NIROperand) -> str:
        """Convert NIR operand to LLVM IR string"""
        # internal-ref: None-operand (default-init pad, ReturnInst zonder
        # waarde) -> veilige i64 nul, nooit Python-str "None" in de IR.
        if op is None:
            return "0"
        # Handle nested ArithmeticInst - generate inline and return temp
        if isinstance(op, ArithmeticInst):
            return self._generate_nested_arithmetic(op)
        
        # Handle ICmpInst
        if isinstance(op, ICmpInst):
            return self._generate_nested_icmp(op)
        
        # Handle CallInst as operand - generate and return result
        if isinstance(op, CallInst):
            return self._generate_nested_call(op)
        
        if isinstance(op, Register):
            name = op.name
            # internal-ref: module-global gebruikt als waarde -> inline load
            if name in self._module_global_names:
                return self._generate_load_for_global(name)
            # Check if this is a parameter (direct value, NO load needed)
            if hasattr(self, 'parameter_names') and name in self.parameter_names:
                # Parameters are already values, return directly
                if name in self.mangled_names:
                    return self.mangled_names[name]
                mangled = self.name_mangler.mangle(name)
                self.mangled_names[name] = mangled
                return mangled
            # Check if this is an allocated variable (needs load)
            if hasattr(self, 'allocated_vars') and name in self.allocated_vars:
                # Generate load instruction and return the loaded value
                return self._generate_load_for_var(name)
            # Check if we already mangled this name
            if name in self.mangled_names:
                return self.mangled_names[name]
            # Also try with % prefix
            if f"%{name}" in self.mangled_names:
                return self.mangled_names[f"%{name}"]
            # internal-ref r4: onbekende register-naam (type/namespace naam zoals
            # 'Array' in Array.isArray(obj), 'os', 'native'). De C-backend
            # (SELFHOST-048) boxt deze als string-constante; wij doen het
            #zelfde: private constant + ptrtoint -> i64. Voorkomt
            # "use of undefined value %Array".
            if not self._is_defined_register(name):
                h = self._box_unknown_name(name)
                return h
            # New variable - mangle and cache
            mangled = self.name_mangler.mangle(name)
            self.mangled_names[name] = mangled
            self.mangled_names[f"%{name}"] = mangled
            return mangled
        elif isinstance(op, GlobalSymbol):
            # Check if this is a function name used as a value (first-class function)
            # Convert function pointer to i64 for storage in a variable
            if op.name in self.function_return_types or op.name in self.function_signatures:
                # It's a known function → cast to i64 via i8* (generic pointer)
                # Use a constant expression so it can be used inline anywhere
                cast_temp = f"%nc_fpr{self.temp_counter}"
                self.temp_counter += 1
                # Use ptrtoint constant expression — works inline as a constant
                self.pending_instructions.append(
                    f"  {cast_temp} = ptrtoint i64 (i64, i64, i64, i64)* @{op.name} to i64"
                )
                self.var_types[cast_temp] = "i64"
                return cast_temp
            return f"@{op.name}"
        elif isinstance(op, Literal):
            # internal-ref: pariteit met C-backend _resolve_literal — een
            # Literal(value=None) (AST-node met value=None, bv. default-init)
            # moet NOOIT als Python-str "None" in de IR belanden (clang:
            # `add i64 None, 0`). Emit veilige i64 nul.
            if op.value is None:
                return "0"
            if isinstance(op.value, str):
                # String literal - create global constant
                return self.get_string_constant(op.value)
            elif isinstance(op.value, bool):
                return "1" if op.value else "0"
            elif isinstance(op.value, float):
                # Float literal - use correct LLVM syntax
                # internal-ref (parser-klasse): Python '1e+16' is géén geldige
                # LLVM float-const — "integer constant must have integer
                # type". Forceer notatie met punt of exponent-mantisse met
                # punt (1.0e+16 / 0.5); inf/nan als hex-bits.
                fv = op.value
                if fv != fv:  # NaN
                    return "0x7ff8000000000000"
                if fv == float('inf'):
                    return "0x7FF0000000000000"
                if fv == float('-inf'):
                    return "0xFFF0000000000000"
                s = repr(fv)
                if 'e' in s or 'E' in s:
                    mant, _, exp = s.partition('e' if 'e' in s else 'E')
                    if '.' not in mant:
                        mant += '.0'
                    return f"{mant}e{exp}"
                if '.' not in s:
                    s += '.0'
                return s
            elif isinstance(op.value, int):
                # Negative int needs special handling
                if op.value < 0:
                    return str(op.value)
                else:
                    return str(op.value)
            else:
                return str(op.value)
        elif isinstance(op, MemoryRef):
            # internal-ref: &var out-param (is_addr_of) naar een POINTER-param
            # moet het SLOT-ADRES (%x alloca) doorgeven, NIET de geladen
            # waarde. operand_to_string(Register) load't via allocated_vars
            # (_generate_load_for_var) -> waarde 0 -> inttoptr -> callee
            # store't naar adres 0 -> SEGV (bewezen: ndb_warmup_churn ->
            # ndb_api_fetchall_batch crash +275; minirepro_outparam.nc
            # RUN_RC=-4). Voor is_addr_of: mangle de naam direct (het
            # alloca-register IS het adres; params vallen hier nooit
            # omdat &param via shadow-alloca's loopt).
            if getattr(op, 'is_addr_of', False) \
                    and isinstance(op.address, Register) \
                    and op.address.name in self.allocated_vars:
                return self.name_mangler.mangle(op.address.name)
            addr = self.operand_to_string(op.address)
            return addr  # Just return the address
        elif isinstance(op, GEPInst):
            # internal-ref r7: nested GEP als operand (fw_backup.ll e.a.): emit
            # de GEP-instructie zelf in pending_instructions en gebruik het
            # dest-register als operand-string. Vóór deze fix viel dit
            # door naar `return str(op)` en kwam de HELE instructieregel
            # (incl. "%t = gep ...") als operand terecht -> syntax-fail.
            # r7e: ALLE regels (incl. de definitie-regel zelf) in pending;
            # de dest-naam komt uit de laatste regel. (Eerdere variant
            # dropte de laatste regel -> "use of undefined value %t_...".)
            lines = [ln for ln in self.gen_gep(op, None).strip().split('\n') if ln.strip()]
            last = lines[-1].strip()
            d = last.split(' = ')[0]
            for ln in lines:
                self.pending_instructions.append('  ' + ln.strip())
            self.var_types.setdefault(op.dest.name, 'i64*')
            return d

        # Fallback for unknown types - return a placeholder instead of corrupt string
        # This handles AST nodes that shouldn't be in NIR
        if hasattr(op, 'node_type') or hasattr(op, 'type'):
            # This is an AST node - should have been converted to NIR
            # Return placeholder to avoid corrupt LLVM IR
            return "0"
        # internal-ref r7: onbekend operand-object: geef NOOIT de str(op) terug
        # (corrumpeert de IR-regel); veilige i64 nul.
        return "0"
    
    def _generate_nested_arithmetic(self, inst: ArithmeticInst) -> str:
        """Generate nested arithmetic expression, returning temp register"""
        # Recursively convert operands
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)
        
        # Get type (default to i64) — NOO-3860 r2: float als EEN van beide
        # operands float is; kale int-literals in float-op -> .0.
        _t1 = self.get_operand_type(inst.operand1)
        _t2 = self.get_operand_type(inst.operand2)
        op_type = _t1
        is_float = _t1 in ("half", "float", "double") or _t2 in ("half", "float", "double") \
            or inst.opcode in ('fadd', 'fsub', 'fmul', 'fdiv')
        if is_float:
            _fr = {"half": 0, "float": 1, "double": 2}
            _ft = [t for t in (_t1, _t2) if t in _fr]
            op_type = sorted(_ft, key=lambda t: _fr[t])[-1] if _ft else "double"
            for _nm in ('op1', 'op2'):
                _v = locals()[_nm]
                if isinstance(_v, str) and re.fullmatch(r'[+-]?\d+', _v.strip()):
                    if _nm == 'op1':
                        op1 = _v.strip() + '.0'
                    else:
                        op2 = _v.strip() + '.0'
        # Create temp register
        if not hasattr(self, 'nested_counter'):
            self.nested_counter = 0
        self.nested_counter += 1
        temp_reg = f"%n{self.nested_counter}"

        # LLVM opcode
        opcode_map = {
            "add": "fadd" if is_float else "add",
            "sub": "fsub" if is_float else "sub",
            "mul": "fmul" if is_float else "mul",
            "div": "fdiv" if is_float else "sdiv",
            "band": "and", "bor": "or", "bxor": "xor",
        }
        llvm_op = opcode_map.get(inst.opcode, inst.opcode)
        
        # Store for later emission
        if not hasattr(self, 'pending_instructions'):
            self.pending_instructions = []
        # NOO-3860 r2: registreer het resultaat-type (locale: %n1 double
        # werd door een volgende call als i64 gelezen).
        if not hasattr(self, 'var_types'):
            self.var_types = {}
        self.var_types[temp_reg[1:]] = op_type
        self.pending_instructions.append(f"{temp_reg} = {llvm_op} {op_type} {op1}, {op2}")
        
        return temp_reg
    
    def _generate_nested_icmp(self, inst: ICmpInst) -> str:
        """Generate nested comparison, returning temp register"""
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)
        
        if not hasattr(self, 'nested_counter'):
            self.nested_counter = 0
        self.nested_counter += 1
        temp_reg = f"%n{self.nested_counter}"
        
        # Store for later emission
        if not hasattr(self, 'pending_instructions'):
            self.pending_instructions = []
        # internal-ref r14: operand-type volgen i.p.v. hardcoded i64. Een
        # geneste call als operand (bv. reach_contains → i1) gaf
        # 'icmp eq i64 %c1(i1)'. Breedte-integer-promotie: smalle int-
        # operands eerst naar de breedste-sext (spiegel van gen_arithmetic).
        _ot1 = self.get_operand_type(inst.operand1)
        _ot2 = self.get_operand_type(inst.operand2)
        # NOO-3860 r2: struct-by-value operand (parser: %ASTNode != 0) ->
        # i64-handle via extractvalue field 0; icmp op i64.
        for _which in (1, 2):
            _ot = _ot1 if _which == 1 else _ot2
            _v = op1 if _which == 1 else op2
            if isinstance(_ot, str) and _ot.startswith('%') and not _ot.endswith('*') \
                    and _v.startswith('%'):
                _ev = f"%nc_iev{self.temp_counter}"; self.temp_counter += 1
                self.pending_instructions.append(f"{_ev} = extractvalue {_ot} {_v}, 0")
                _v2, _extra = self._field0_to_i64(_ev, _ot)
                for _ln in _extra:
                    self.pending_instructions.append(_ln)
                if _which == 1:
                    op1 = _v2
                else:
                    op2 = _v2
                if _which == 1:
                    _ot1 = "i64"
                else:
                    _ot2 = "i64"
        _cmp_t = _ot1
        _w = {"i1": 0, "i8": 1, "i16": 2, "i32": 3, "i64": 4}
        if _ot1 in _w and _ot2 in _w and _ot1 != _ot2:
            _cmp_t = max((_ot1, _ot2), key=lambda t: _w[t])
        elif _ot1 not in _w:
            _cmp_t = _ot2 if _ot2 in _w else _ot1
        if _cmp_t in _w and _ot1 in _w and _ot1 != _cmp_t and op1.startswith('%'):
            _s1 = f"%nc_ns{self.temp_counter}"
            self.temp_counter += 1
            self.pending_instructions.append(
                f"{_s1} = {'zext' if _ot1 == 'i1' else 'sext'} {_ot1} {op1} to {_cmp_t}")
            op1 = _s1
        self.pending_instructions.append(
            f"{temp_reg} = icmp {inst.predicate} {_cmp_t} {op1}, {op2}")
        
        return temp_reg
    
    def _generate_nested_call(self, inst: CallInst) -> str:
        """Generate a nested call instruction and return the temp register"""
        # Create a unique temp register for this call result
        if not hasattr(self, 'call_counter'):
            self.call_counter = 0
        self.call_counter += 1
        temp_reg = f"%c{self.call_counter}"
        
        # Get function name
        func_name = inst.function.name if hasattr(inst.function, 'name') else str(inst.function)
        
        # internal-ref r14: signature-param-types eerst lookup-en (vóór de
        # arg-loop) zodat elke arg naar het ECHTE param-type gecoerceerd
        # wordt (pointer-ABI) i.p.v. hardcode i64.
        _fsig_pre = self.function_signatures.get(func_name) or {}
        _ptypes_pre = _fsig_pre.get("params", [])

        # Convert arguments
        args = []
        for _ai, arg in enumerate(inst.arguments):
            _want = _ptypes_pre[_ai] if _ai < len(_ptypes_pre) else "i64"
            # Check if this is a Literal (string/int/float/bool)
            if isinstance(arg, Literal):
                arg_str = self.operand_to_string(arg)
                # internal-ref r14: int-literal naar pointer-param = NULL
                if _want.endswith('*') and arg_str.strip() in ('0', 'null'):
                    args.append(f"{_want} null")
                    continue
                arg_type = self.get_operand_type(arg)
                if arg_type != _want and _want.endswith('*'):
                    # int-waarde naar pointer-param: handle-ABI inttoptr
                    _hp = f"%nc_np{self.temp_counter}"
                    self.temp_counter += 1
                    if not hasattr(self, 'pending_instructions'):
                        self.pending_instructions = []
                    self.pending_instructions.append(
                        f"  {_hp} = inttoptr {arg_type} {arg_str} to {_want}")
                    args.append(f"{_want} {_hp}")
                    continue
                args.append(f"{arg_type if not _want.endswith('*') else _want} {arg_str}")
            elif hasattr(arg, 'node_type'):
                # This is an AST node, not a NIR operand
                args.append(f"{_want} {'null' if _want.endswith('*') else '0'}")
            else:
                arg_str = self.operand_to_string(arg)
                _gt = ''
                if hasattr(arg, 'address') and arg.address is not None \
                        and hasattr(arg.address, 'name'):
                    _gt = self.var_types.get(arg.address.name, '')
                elif hasattr(arg, 'name'):
                    _gt = self.var_types.get(arg.name, '')
                # NOO-3860 r2: geneste ArithmeticInst-arg (locale: %n1 double
                # naar i64 @round) — type staat op arg.dest.
                if not _gt and hasattr(arg, 'dest') and getattr(arg, 'dest', None) is not None:
                    _gt = self.var_types.get(arg.dest.name, '')
                # ...of op het geëmite temp-register zelf (%n1, %cN).
                if not _gt and isinstance(arg_str, str) and arg_str.startswith('%'):
                    _gt = self.var_types.get(arg_str[1:], '')
                # Coerce naar het signature-param-type:
                # - _want pointer, waarde i64/reg  -> inttoptr (handle-ABI)
                # - _want i64, waarde pointer      -> ptrtoint (r13-pad)
                # - gelijk                         -> direct
                if _want.endswith('*') and not _gt.endswith('*'):
                    _hp = f"%nc_nt{self.temp_counter}"
                    self.temp_counter += 1
                    if not hasattr(self, 'pending_instructions'):
                        self.pending_instructions = []
                    _src_t = _gt if _gt else 'i64'
                    # internal-ref r14b: by-VALUE struct-arg naar *T-param:
                    # inttoptr is illegaal op structs. Spill naar alloca
                    # en geef het adres (C: by-value arg = &arg).
                    # (validator.ll ssa_use_has_uses(uses, name) met uses:
                    # SSAUseList by-value.)
                    if _src_t.startswith('%') and _want == _src_t + '*':
                        self.pending_instructions.append(
                            f"  {_hp} = alloca {_src_t}, i64 1")
                        self.pending_instructions.append(
                            f"  store {_src_t} {arg_str}, {_src_t}* {_hp}")
                    else:
                        self.pending_instructions.append(
                            f"  {_hp} = inttoptr {_src_t} {arg_str} to {_want}")
                    args.append(f"{_want} {_hp}")
                elif not _want.endswith('*') and _gt.endswith('*'):
                    _ph = f"%nc_gn{self.temp_counter}"
                    self.temp_counter += 1
                    if not hasattr(self, 'pending_instructions'):
                        self.pending_instructions = []
                    self.pending_instructions.append(
                        f"  {_ph} = ptrtoint {_gt} {arg_str} to {_want}")
                    args.append(f"{_want} {_ph}")
                else:
                    # internal-ref r17: geen hardcoded i64 — gebruik het echte
                    # signature-param-type (math_ext.ll: call i1 @is_nan
                    # kreeg `i64 %arg` terwijl de define double %x heeft).
                    # Beide non-pointer maar verschillend (i64 <-> double):
                    # _coerce zoals gen_call dat ook doet.
                    _fmt = _want if _want and _want.endswith('*') else (
                        _want if _want else 'i64')
                    # internal-ref r17 (bug 1, bigint.ll): STRUCT-VALUE naar
                    # int-param. NC handle-ABI: struct in int-context =
                    # veld 0 (spiegel van gen_arith r9: extractvalue 0).
                    # `%c1 = call i64 @str(i64 %t_262)` met %t_262: %BigInt
                    # gaf 'defined with type %BigInt but expected i64'.
                    if _gt.startswith('%') and not _gt.endswith('*') \
                            and not _want.endswith('*'):
                        _ev = f"%nc_ev{self.temp_counter}"
                        self.temp_counter += 1
                        self.pending_instructions.append(
                            f"  {_ev} = extractvalue {_gt} {arg_str}, 0")
                        arg_str = _ev
                        _gt = 'i64'
                    if not _want.endswith('*') and _gt and _gt != _want \
                            and not _gt.endswith('*'):
                        _cl = []
                        arg_str = self._coerce(arg_str, _gt, _want, _cl)
                        for _l in _cl:
                            self.pending_instructions.append('  ' + _l)
                    args.append(f"{_fmt} {arg_str}")
        
        # Determine return type (default to i64)
        # internal-ref r14: gebruik de SIGNATURE i.p.v. hardcoded i64. De
        # geneste call liep buiten gen_call om (via ICmp-operand) en kreeg
        # `call i64 @reach_contains(...)` terwijl de define i1 + %S*/i8*
        # params heeft (validator.ll: 'ptr but expected i64' én later
        # call/define return-type conflict).
        ret_type = "i64"
        _fsig = self.function_signatures.get(func_name)
        if _fsig:
            _rt = _fsig.get("return", "i64")
            if isinstance(_rt, str) and _rt not in ("void",):
                ret_type = _rt
        _ptypes = _fsig.get("params", []) if _fsig else []
        
        # Store for later emission
        if not hasattr(self, 'pending_instructions'):
            self.pending_instructions = []
        # internal-ref r14: i1-return via nested-call pad. Alle consumers van
        # %c{N}-registers nemen i64 aan (NC/C-ABI: bool = int64; zie de
        # gen_call zext-fix). call i1 in een temp, zext naar i64 in het
        # temp_reg. Bewijs: validator.ll `%c1 = call i1 @reach_contains`
        # gevolgd door `icmp eq i64 %c1, 0` (18 modules i1->i64).
        if ret_type == "i1":
            _cbt = f"%nc_cc{self.temp_counter}"
            self.temp_counter += 1
            self.pending_instructions.append(
                f"{_cbt} = call i1 @{func_name}({', '.join(args)})")
            self.pending_instructions.append(
                f"{temp_reg} = zext i1 {_cbt} to i64")
        else:
            self.pending_instructions.append(
                f"{temp_reg} = call {ret_type} @{func_name}({', '.join(args)})")
        
        return temp_reg
    
    def _generate_load_for_global(self, gname: str) -> str:
        """internal-ref: inline load van een module-global (@name, i64-slot)."""
        if not hasattr(self, 'load_counter'):
            self.load_counter = 0
        # internal-ref: zelfde claim-guard als _generate_load_for_var.
        def _claimed_g(n: int) -> bool:
            nm = f"lg{n}"
            return (nm in self.mangled_names
                    or nm in getattr(self, '_current_fn_defined_regs', set())
                    or nm in getattr(self, 'allocated_vars', set()))
        while True:
            self.load_counter += 1
            if not _claimed_g(self.load_counter):
                break
        temp_reg = f"%lg{self.load_counter}"
        load_inst = f"{temp_reg} = load i64, i64* @{self._mglobal(gname)}"
        if not hasattr(self, 'pending_loads'):
            self.pending_loads = []
        self.pending_loads.append(load_inst)
        # internal-ref r9: key ZONDER %-prefix — var_types keys zijn bare
        # register-namen overal elders (var_types.get('lg9'), niet '%lg9');
        # met prefix vonden r9 fcmp/call-lookups het type niet.
        self.var_types[f"lg{self.load_counter}"] = "i64"
        return temp_reg

    def _generate_load_for_var(self, var_name: str) -> str:
        """Generate a load instruction for an allocated variable and return the temp register"""
        # Create a unique temp register for this load
        if not hasattr(self, 'load_counter'):
            self.load_counter = 0
        # internal-ref (executor-klasse): NC-bron kan zelf vars heten die de
        # load-temp-vorm hebben (noodledb_sql_executor.nc `let l329`) —
        # botst met %l{N} -> "multiple definition of local value named
        # 'l329'". Skip tellers die in deze functie al een naam claimen.
        def _claimed(n: int) -> bool:
            nm = f"l{n}"
            return (nm in self.mangled_names
                    or nm in getattr(self, '_current_fn_defined_regs', set())
                    or nm in getattr(self, 'allocated_vars', set()))
        while True:
            self.load_counter += 1
            if not _claimed(self.load_counter):
                break
        temp_reg = f"%l{self.load_counter}"
        
        # Get the mangled name of the variable (pointer)
        ptr_name = self.name_mangler.mangle(var_name)
        
        # Determine type (default to i64)
        var_type = self.var_types.get(var_name, "i64")
        
        # Emit load instruction to current block's extra instructions
        load_inst = f"{temp_reg} = load {var_type}, {var_type}* {ptr_name}"
        if not hasattr(self, 'pending_loads'):
            self.pending_loads = []
        self.pending_loads.append(load_inst)
        
        # Track this temp register's type
        # internal-ref r9: key ZONDER %-prefix (bare naam), consistent met alle
        # andere var_types-writes (gen_load, gen_call, ...).
        self.var_types[f"l{self.load_counter}"] = var_type
        
        return temp_reg

    def operand_to_string_with_type(self, op: NIROperand, expected_type: str) -> str:
        """Convert NIR operand to LLVM IR string with type coercion for literals"""
        # internal-ref: None-guard, zie operand_to_string.
        if op is None:
            return "0"
        if isinstance(op, Literal):
            # For literals, just return the value - type is in the instruction
            if op.value is None:
                return "0"
            if isinstance(op.value, bool):
                return "1" if op.value else "0"
            return str(op.value)
        return self.operand_to_string(op)
    
    def mangle_dest(self, register: Register) -> str:
        """Mangle a destination register and avoid conflicts with existing allocations."""
        name = register.name
        mangled = self.name_mangler.mangle(name)
        
        # Check if this name was already used for an alloca or another instruction
        if mangled in self.mangled_names.values():
            # Conflict! Use a unique suffix
            suffix = 1
            while f"%{name}.{suffix}" in self.mangled_names.values():
                suffix += 1
            mangled = f"%{name}.{suffix}"
        
        self.mangled_names[name] = mangled
        self.mangled_names[f"%{name}"] = mangled
        return mangled

    def get_operand_type(self, op: NIROperand) -> str:
        """Get LLVM type for operand"""
        # Handle GEPInst as operand - returns pointer to source_type
        if isinstance(op, GEPInst):
            pointee = self.type_mapper.map_type(op.source_type)
            return f"{pointee}*"
        
        # Handle ArithmeticInst as operand (result of nested expression)
        if isinstance(op, ArithmeticInst):
            # Boolean operations return i1, others return i64
            if op.opcode in ('and', 'or'):
                return "i1"
            return "i64"
        
        # Handle ICmpInst as operand (result of comparison)
        if isinstance(op, ICmpInst):
            return "i1"
        
        # Check if operand has explicit type
        if hasattr(op, 'type') and op.type:
            return self.type_mapper.map_type(op.type)

        # For Register operands, check var_types first
        if isinstance(op, Register):
            name = op.name
            # Check var_types for this register
            if name in self.var_types:
                return self.var_types[name]
            # Strip % and check again
            clean_name = name.lstrip("%")
            if clean_name in self.var_types:
                return self.var_types[clean_name]

        # Infer from value for literals
        if isinstance(op, Literal):
            if isinstance(op.value, bool):
                return "i1"
            elif isinstance(op.value, int):
                return "i64"
            elif isinstance(op.value, float):
                return "double"
            elif isinstance(op.value, str):
                return "i8*"

        # Default to i64
        return "i64"

    def get_string_constant(self, s: str) -> str:
        """Get or create global string constant"""
        if s not in self.string_constants:
            name = f"@.str.{self.string_counter}"
            self.string_constants[s] = name
            self.string_counter += 1
        return self.string_constants[s]

    def escape_string(self, s: str) -> str:
        """Escape string for LLVM IR (internal-ref: per-BYTE, UTF-8).

        Eerdere versie escapte per Unicode-codepoint: U+2713 werd
        ``\\2713`` (4 hex-cijfers — LLVM \\hh is MAX 2 hex, clang leest
        ``\\27`` + letterlijke '13' -> byte-count mismatch) en de
        declared lengte telde codepoints i.p.v. bytes
        ("constant expression type mismatch: got type '[38 x i8]' but
        expected '[36 x i8]'", noodledb_test_noo648/712/724 + test_toml).
        C-backend-pariteit (c_escape_string): per UTF-8 byte escapen.
        \\hh is exact 2 hex-cijfers zodat elke byte-seq exact parseert.
        """
        escaped = []
        for b in s.encode("utf-8"):
            if b == 0x5C:  # backslash
                escaped.append("\\\\")
            elif b == 0x22:  # double quote
                escaped.append("\\22")
            elif b == 0x0A:
                escaped.append("\\0A")
            elif b == 0x09:
                escaped.append("\\09")
            elif b == 0x0D:
                escaped.append("\\0D")
            elif b < 0x20 or b > 0x7E:
                escaped.append(f"\\{b:02X}")
            else:
                escaped.append(chr(b))
        return "".join(escaped)

    def new_temp(self) -> str:
        """Generate new temporary register"""
        mangled = f"%t.{self.temp_counter}"
        self.temp_counter += 1
        self.mangled_names[mangled] = mangled
        return mangled

    # =====================
    # SIMD Operations
    # =====================

    def gen_simd_load(self, inst: SIMDLoadInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD vector load instruction"""
        dest = self.name_mangler.mangle(inst.dest.name)
        addr = self.operand_to_string(inst.address)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        alignment = inst.alignment if hasattr(inst, 'alignment') and inst.alignment else 32

        return f"{dest} = load {vec_type}, {vec_type}* {addr}, align {alignment}"

    def gen_simd_store(self, inst: SIMDStoreInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD vector store instruction"""
        addr = self.operand_to_string(inst.address)
        value = self.operand_to_string(inst.value)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        alignment = inst.alignment if hasattr(inst, 'alignment') and inst.alignment else 32

        return f"store {vec_type} {value}, {vec_type}* {addr}, align {alignment}"

    def gen_simd_arithmetic(self, inst: SIMDArithmeticInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD vector arithmetic instruction (add, sub, mul, div)"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)

        # Determine if float or integer operation based on element type
        is_float = inst.vector_type.element_type in (
            PrimitiveType.F16, PrimitiveType.F32, PrimitiveType.F64
        )

        # LLVM vector opcode mapping
        opcode_map = {
            "add": "fadd" if is_float else "add",
            "sub": "fsub" if is_float else "sub",
            "mul": "fmul" if is_float else "mul",
            "div": "fdiv" if is_float else "sdiv",
        }

        llvm_op = opcode_map.get(inst.opcode, inst.opcode)
        return f"{dest} = {llvm_op} {vec_type} {op1}, {op2}"

    def gen_simd_fma(self, inst: SIMDFMAInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD fused multiply-add: a * b + c"""
        dest = self.name_mangler.mangle(inst.dest.name)
        a = self.operand_to_string(inst.multiplicand1)
        b = self.operand_to_string(inst.multiplicand2)
        c = self.operand_to_string(inst.addend)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)

        # Use LLVM's fma intrinsic: @llvm.fma.v<N>xf32>
        width = inst.vector_type.width.value
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        intrinsic = f"@llvm.fma.v{width}x{elem_type}"

        # Declare the intrinsic
        decl = f"declare {vec_type} {intrinsic}({vec_type}, {vec_type}, {vec_type})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call {vec_type} {intrinsic}({vec_type} {a}, {vec_type} {b}, {vec_type} {c})"

    def gen_simd_sqrt(self, inst: SIMDSqrtInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD square root"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op = self.operand_to_string(inst.operand)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)

        # Use LLVM's sqrt intrinsic
        width = inst.vector_type.width.value
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        intrinsic = f"@llvm.sqrt.v{width}x{elem_type}"

        decl = f"declare {vec_type} {intrinsic}({vec_type})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call {vec_type} {intrinsic}({vec_type} {op})"

    def gen_simd_minmax(self, inst: SIMDMinMaxInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD min/max"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)

        is_float = inst.vector_type.element_type in (
            PrimitiveType.F16, PrimitiveType.F32, PrimitiveType.F64
        )

        if is_float:
            # Use LLVM's minnum/maxnum intrinsics for floats
            width = inst.vector_type.width.value
            elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
            if inst.opcode == "min":
                intrinsic = f"@llvm.minnum.v{width}x{elem_type}"
            else:
                intrinsic = f"@llvm.maxnum.v{width}x{elem_type}"

            decl = f"declare {vec_type} {intrinsic}({vec_type}, {vec_type})"
            llvm_func.add_declaration(decl)
            self.declared_functions.add(decl)

            return f"{dest} = call {vec_type} {intrinsic}({vec_type} {op1}, {vec_type} {op2})"
        else:
            # For integers, use the cmp + select pattern
            pred = "slt" if inst.opcode == "min" else "sgt"
            cmp_temp = self.new_temp()
            cmp_type = vec_type.replace(elem_type if 'elem_type' in dir() else "i32", "i1")

            lines = [
                f"{cmp_temp} = icmp {pred} {vec_type} {op1}, {op2}",
                f"{dest} = select {cmp_type} {cmp_temp}, {vec_type} {op1}, {vec_type} {op2}"
            ]
            return "\n  ".join(lines)

    def gen_simd_compare(self, inst: SIMDCompareInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD comparison"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)

        is_float = inst.vector_type.element_type in (
            PrimitiveType.F16, PrimitiveType.F32, PrimitiveType.F64
        )

        # For floats use fcmp, for integers use icmp
        cmp_op = "fcmp" if is_float else "icmp"

        # Map predicates
        pred_map = {
            "eq": "oeq" if is_float else "eq",
            "ne": "une" if is_float else "ne",
            "lt": "olt" if is_float else "slt",
            "le": "ole" if is_float else "sle",
            "gt": "ogt" if is_float else "sgt",
            "ge": "oge" if is_float else "sge",
        }
        pred = pred_map.get(inst.predicate, inst.predicate)

        return f"{dest} = {cmp_op} {pred} {vec_type} {op1}, {op2}"

    def gen_simd_reduce(self, inst: SIMDReduceInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD reduction (sum, min, max, dot)"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op = self.operand_to_string(inst.operand)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        width = inst.vector_type.width.value

        # For reductions, use LLVM's experimental vector reductions
        intrinsic_map = {
            "sum": f"@llvm.vector.reduce.fadd.v{width}x{elem_type}",
            "min": f"@llvm.vector.reduce.fmin.v{width}x{elem_type}",
            "max": f"@llvm.vector.reduce.fmax.v{width}x{elem_type}",
        }

        if inst.opcode in intrinsic_map:
            intrinsic = intrinsic_map[inst.opcode]
            decl = f"declare {elem_type} {intrinsic}({elem_type}, {vec_type})"
            llvm_func.add_declaration(decl)
            self.declared_functions.add(decl)

            # For fadd, need an accumulator start value (0)
            if inst.opcode == "sum":
                return f"{dest} = call {elem_type} {intrinsic}({elem_type} 0.0, {vec_type} {op})"
            else:
                return f"{dest} = call {elem_type} {intrinsic}({vec_type} {op})"

        return f"; Unsupported reduction: {inst.opcode}"

    def gen_simd_swizzle(self, inst: SIMDSwizzleInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD shufflevector for swizzle"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op = self.operand_to_string(inst.operand)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        width = inst.vector_type.width.value

        # Build shuffle mask as string of indices
        mask = ", ".join(str(i) for i in inst.indices)

        # shufflevector uses undef as second operand for single input shuffle
        return f"{dest} = shufflevector {vec_type} {op}, {vec_type} undef, <{width} x i32> <{mask}>"

    def gen_simd_broadcast(self, inst: SIMDBroadcastInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD broadcast scalar to vector"""
        dest = self.name_mangler.mangle(inst.dest.name)
        # Support both 'scalar' (AST name) and 'value' (legacy)
        scalar_attr = getattr(inst, 'scalar', None) or getattr(inst, 'value', None)
        value = self.operand_to_string(scalar_attr)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        width = inst.vector_type.width.value

        # Use insertelement + shufflevector for broadcast
        # Or use the broadcast intrinsic if available
        intrinsic = f"@llvm.experimental.vector.broadcast.v{width}x{elem_type}"
        decl = f"declare {vec_type} {intrinsic}({elem_type})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call {vec_type} {intrinsic}({elem_type} {value})"

    def gen_simd_extract(self, inst: SIMDExtractInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD extract element"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op = self.operand_to_string(inst.operand)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        index = inst.index if hasattr(inst, 'index') else 0
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")

        return f"{dest} = extractelement {vec_type} {op}, i32 {index}"

    def gen_simd_insert(self, inst: SIMDInsertInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD insert element"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op = self.operand_to_string(inst.operand)
        value = self.operand_to_string(inst.value)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        index = inst.index if hasattr(inst, 'index') else 0
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")

        return f"{dest} = insertelement {vec_type} {op}, {elem_type} {value}, i32 {index}"

    def gen_simd_masked_load(self, inst: SIMDMaskedLoadInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD masked load"""
        dest = self.name_mangler.mangle(inst.dest.name)
        addr = self.operand_to_string(inst.address)
        mask = self.operand_to_string(inst.mask)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        width = inst.vector_type.width.value
        alignment = inst.alignment if hasattr(inst, 'alignment') and inst.alignment else 32

        # Passthru value (use undef)
        passthru = f"{vec_type} undef"
        mask_type = f"<{width} x i1>"

        # Use the masked load intrinsic
        intrinsic = f"@llvm.masked.load.v{width}x{elem_type}"
        decl = f"declare {vec_type} {intrinsic}({vec_type}*, i32, {mask_type}, {vec_type})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"{dest} = call {vec_type} {intrinsic}({vec_type}* {addr}, i32 {alignment}, {mask_type} {mask}, {passthru})"

    def gen_simd_masked_store(self, inst: SIMDMaskedStoreInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD masked store"""
        addr = self.operand_to_string(inst.address)
        value = self.operand_to_string(inst.value)
        mask = self.operand_to_string(inst.mask)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        width = inst.vector_type.width.value
        alignment = inst.alignment if hasattr(inst, 'alignment') and inst.alignment else 32

        mask_type = f"<{width} x i1>"

        # Use the masked store intrinsic
        intrinsic = f"@llvm.masked.store.v{width}x{elem_type}"
        decl = f"declare void {intrinsic}({vec_type}, {vec_type}*, i32, {mask_type})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        return f"call void {intrinsic}({vec_type} {value}, {vec_type}* {addr}, i32 {alignment}, {mask_type} {mask})"

    def gen_simd_blend(self, inst: SIMDBlendInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD blend (select based on mask)"""
        dest = self.name_mangler.mangle(inst.dest.name)
        op1 = self.operand_to_string(inst.operand1)
        op2 = self.operand_to_string(inst.operand2)
        mask = self.operand_to_string(inst.mask)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        width = inst.vector_type.width.value

        mask_type = f"<{width} x i1>"

        return f"{dest} = select {mask_type} {mask}, {vec_type} {op1}, {vec_type} {op2}"

    def gen_simd_gather(self, inst: SIMDGatherInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD gather (non-contiguous load)"""
        dest = self.name_mangler.mangle(inst.dest.name)
        base = self.operand_to_string(inst.base_address)
        indices = self.operand_to_string(inst.indices)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        width = inst.vector_type.width.value

        # Build pointer vector for gather
        ptr_vec_type = f"<{width} x {elem_type}*>"
        mask_type = f"<{width} x i1>"

        # Use masked.gather intrinsic
        intrinsic = f"@llvm.masked.gather.v{width}x{elem_type}"
        decl = f"declare {vec_type} {intrinsic}(<{width} x {elem_type}*>, i32, {mask_type}, {vec_type})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        # Build pointer vector: getelementptr for each index
        ptr_temp = self.new_temp()
        lines = []

        # Simplified: assume base + index * sizeof(elem) pattern
        # Full implementation would need to construct the pointer vector
        lines.append(f"; SIMD gather from {base} with indices {indices}")
        lines.append(f"{ptr_temp} = insertelement <{width} x {elem_type}*> undef, {elem_type}* {base}, i32 0")
        lines.append(f"{dest} = call {vec_type} {intrinsic}(<{width} x {elem_type}*> {ptr_temp}, i32 4, {mask_type} <{'true, ' * (width-1)}true>, {vec_type} undef)")

        return "\n  ".join(lines)

    def gen_simd_scatter(self, inst: SIMDScatterInst, llvm_func: LLVMFunction) -> str:
        """Generate SIMD scatter (non-contiguous store)"""
        base = self.operand_to_string(inst.base_address)
        value = self.operand_to_string(inst.value)
        indices = self.operand_to_string(inst.indices)
        vec_type = self.type_mapper.map_simd_type(inst.vector_type)
        elem_type = self.type_mapper.PRIMITIVE_MAP.get(inst.vector_type.element_type, "float")
        width = inst.vector_type.width.value

        mask_type = f"<{width} x i1>"

        # Use masked.scatter intrinsic
        intrinsic = f"@llvm.masked.scatter.v{width}x{elem_type}"
        decl = f"declare void {intrinsic}({vec_type}, <{width} x {elem_type}*>, i32, {mask_type})"
        llvm_func.add_declaration(decl)
        self.declared_functions.add(decl)

        # Simplified scatter
        ptr_temp = self.new_temp()
        lines = [
            f"; SIMD scatter to {base} with indices {indices}",
            f"{ptr_temp} = insertelement <{width} x {elem_type}*> undef, {elem_type}* {base}, i32 0",
            f"call void {intrinsic}({vec_type} {value}, <{width} x {elem_type}*> {ptr_temp}, i32 4, {mask_type} <{'true, ' * (width-1)}true>)"
        ]

        return "\n  ".join(lines)


def generate_llvm_ir(module: NIRModule) -> str:
    """Convenience function to generate LLVM IR from NIR module"""
    generator = LLVMIRGenerator()
    return generator.generate(module)
