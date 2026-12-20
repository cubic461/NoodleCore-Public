# -*- coding: utf-8 -*-
"""
NIR Types - Type registry and utilities for NIR

Project: NoodleCore
Author: Michael van Erp
Created: 2026-03-02
Copyright: (c) 2026 Michael van Erp. All rights reserved.

Updated: 2026-04-27 - Extended for typed codegen (TYPED_CODEGEN_DESIGN.md Fase 1)
"""

from typing import Optional, Any
from .ast import StructType, NIRType, PrimitiveTypeNode, PrimitiveType, PointerType


# ============================================================================
# NOODLE TYPE ENUM - Semantic types for NoodleCore
# ============================================================================

class NoodleType:
    """Semantic type categories for NoodleCore values.
    
    These map to concrete LLVM types via get_llvm_type().
    The distinction matters for runtime: string != int64, array != pointer.
    """
    INT64 = "int64"
    FLOAT64 = "float64"
    BOOL = "bool"
    STRING = "string"      # -> i8* in LLVM (raw C string pointer)
    ARRAY = "array"        # -> %NoodleArray* (pointer to array struct)
    STRUCT = "struct"      # -> %StructName* (pointer to struct)
    POINTER = "pointer"    # -> T* (typed pointer)
    NULL = "null"
    VOID = "void"
    ANY = "any"            # -> i64 (fallback for unknown types)


# ============================================================================
# LLVM TYPE MAPPING
# ============================================================================

def get_llvm_type(noodle_type: str, type_info: Any = None) -> str:
    """Convert a NoodleType string to an LLVM IR type string.
    
    Args:
        noodle_type: One of NoodleType.* constants
        type_info: Optional extra info (struct name, element type, etc.)
    
    Returns:
        LLVM IR type string like "i64", "i8*", "%LexerState*", etc.
    """
    if noodle_type == NoodleType.INT64:
        return "i64"
    elif noodle_type == NoodleType.FLOAT64:
        return "double"
    elif noodle_type == NoodleType.BOOL:
        return "i1"
    elif noodle_type == NoodleType.STRING:
        return "i8*"
    elif noodle_type == NoodleType.ARRAY:
        return "%NoodleArray*"
    elif noodle_type == NoodleType.STRUCT:
        if type_info and isinstance(type_info, str):
            return f"%{type_info}*"
        return "i64"  # fallback
    elif noodle_type == NoodleType.POINTER:
        if type_info and isinstance(type_info, str):
            return f"{type_info}*"
        return "i8*"
    elif noodle_type == NoodleType.VOID:
        return "void"
    elif noodle_type == NoodleType.NULL:
        return "i8*"  # null is a pointer type
    elif noodle_type == NoodleType.ANY:
        return "i64"
    else:
        return "i64"  # safe fallback


def classify_type(type_str: str) -> str:
    """Classify a type annotation string into a NoodleType category.
    
    This is the bridge from parser type_annotation strings to semantic types.
    
    Args:
        type_str: Type string from parser like "string", "int64", "[Token]", "LexerState"
    
    Returns:
        One of NoodleType.* constants
    """
    if not type_str:
        return NoodleType.ANY
    
    orig = type_str.strip()
    lowered = orig.lower()
    
    # String types
    if lowered in ("string", "str"):
        return NoodleType.STRING
    
    # Integer types
    if lowered in ("int64", "int", "i64", "i32", "i16", "i8", "int32", "int16", "int8"):
        return NoodleType.INT64
    
    # Float types
    if lowered in ("float64", "float", "f64", "f32", "double"):
        return NoodleType.FLOAT64
    
    # Bool
    if lowered in ("bool", "boolean"):
        return NoodleType.BOOL
    
    # Void
    if lowered in ("void", "none"):
        return NoodleType.VOID
    
    # Array types: [T], list<T>, List<T>, array<T>
    if orig.startswith("[") or lowered.startswith("list") or lowered.startswith("array"):
        return NoodleType.ARRAY
    
    # Pointer types: *T
    if orig.startswith("*"):
        return NoodleType.POINTER
    
    # Struct types: CamelCase names (LexerState, Token, ASTNode, etc.)
    # Check original case BEFORE lowercasing
    if orig and orig[0].isupper():
        return NoodleType.STRUCT
    
    # Fallback
    return NoodleType.ANY


def get_struct_field_llvm_type(struct_name: str, field_name: str, 
                                registry: 'TypedStructRegistry') -> str:
    """Get the LLVM type for a specific struct field.
    
    Args:
        struct_name: Name of the struct
        field_name: Name of the field
        registry: The TypedStructRegistry to look up types from
    
    Returns:
        LLVM IR type string
    """
    field_info = registry.get_field_info(struct_name, field_name)
    if field_info:
        return get_llvm_type(field_info['noodle_type'], field_info.get('type_info'))
    return "i64"  # fallback


# ============================================================================
# TYPED STRUCT REGISTRY
# ============================================================================

class TypedStructRegistry:
    """Extended struct registry with full type information per field.
    
    This is the central type authority for the compilation pipeline.
    It knows the semantic type (string, int64, array, struct) of every
    struct field, function parameter, and return type.
    
    Used by:
    - nc_to_nir.py: attach type info to NIR instructions
    - llvm_generator.py: generate typed LLVM IR
    - JIT compiler: type info for runtime specialisation
    """
    
    def __init__(self):
        # Struct definitions: struct_name -> {field_name: field_info}
        self.structs: dict[str, dict[str, dict]] = {}
        
        # Variable types: var_name -> noodle_type
        # (for function-local variables, parameters, globals)
        self.var_types: dict[str, str] = {}
        
        # Function signatures: func_name -> {params: [...], return_type: str}
        self.func_sigs: dict[str, dict] = {}
        
        # String-typed fields: struct_name -> set of field names
        self.string_fields: dict[str, set] = {}
        
        # Legacy compatibility: flat struct registry
        self.flat_registry = StructRegistry()
    
    def register_struct(self, name: str, fields: list[tuple[str, str]]) -> None:
        """Register a struct with typed fields.
        
        Args:
            name: Struct name (e.g., "LexerState")
            fields: List of (field_name, type_annotation) tuples
                    type_annotation is the raw string from the parser
                    e.g., ("source", "string"), ("position", "int64")
        """
        self.structs[name] = {}
        self.string_fields[name] = set()
        flat_fields = []
        
        for field_name, type_str in fields:
            noodle_type = classify_type(type_str)
            type_info = None
            
            # For struct types, the type_info is the struct name (original case)
            if noodle_type == NoodleType.STRUCT:
                orig_type = type_str.strip()
                if orig_type and orig_type[0].isupper():
                    type_info = orig_type
            
            # For array types, extract element type if possible
            if noodle_type == NoodleType.ARRAY and type_str.startswith("["):
                # [Token] -> element type = Token
                inner = type_str[1:].rstrip("]").strip()
                if inner:
                    type_info = inner
            
            self.structs[name][field_name] = {
                'noodle_type': noodle_type,
                'type_str': type_str,
                'type_info': type_info,
                'field_name': field_name,
            }
            
            # Track string fields (for string comparison detection)
            if noodle_type == NoodleType.STRING:
                self.string_fields[name].add(field_name)
            
            # Also register in flat registry for backward compatibility
            flat_fields.append((field_name, self.flat_registry._parse_type_string(type_str)))
        
        # Register in flat registry too
        if flat_fields:
            self.flat_registry.register(name, flat_fields)
    
    def register_struct_from_ast(self, struct_def: Any) -> None:
        """Register a struct from a parser AST node.
        
        Args:
            struct_def: StructDefinitionNode from parser with .name and .fields
        """
        name = struct_def.name
        fields = []
        for field in struct_def.fields:
            # Handle both AST nodes (with .name) and tuples (name, type)
            if isinstance(field, tuple):
                field_name = field[0]
                type_str = field[1] if len(field) > 1 else "i64"
            else:
                field_name = field.name
                type_str = getattr(field, 'type_annotation', None) or "i64"
            fields.append((field_name, type_str))
        self.register_struct(name, fields)
    
    def get_field_info(self, struct_name: str, field_name: str) -> Optional[dict]:
        """Get type info for a specific struct field.
        
        Returns dict with keys: noodle_type, type_str, type_info, field_name
        or None if struct/field not found.
        """
        struct = self.structs.get(struct_name)
        if struct:
            return struct.get(field_name)
        return None
    
    def get_field_noodle_type(self, struct_name: str, field_name: str) -> str:
        """Get the NoodleType category for a struct field.
        
        Returns NoodleType.* string, defaults to ANY if unknown.
        """
        info = self.get_field_info(struct_name, field_name)
        return info['noodle_type'] if info else NoodleType.ANY
    
    def get_field_llvm_type(self, struct_name: str, field_name: str) -> str:
        """Get the LLVM IR type for a struct field.
        
        Returns LLVM type string like "i8*", "i64", "%Token*", etc.
        """
        info = self.get_field_info(struct_name, field_name)
        if info:
            return get_llvm_type(info['noodle_type'], info.get('type_info'))
        return "i64"
    
    def is_string_field(self, struct_name: str, field_name: str) -> bool:
        """Check if a struct field is a string type."""
        return field_name in self.string_fields.get(struct_name, set())
    
    def register_var_type(self, var_name: str, noodle_type: str, type_info: Any = None) -> None:
        """Register the type of a variable (local, parameter, or global)."""
        self.var_types[var_name] = noodle_type
    
    def get_var_noodle_type(self, var_name: str) -> str:
        """Get the NoodleType for a variable. Defaults to ANY."""
        return self.var_types.get(var_name, NoodleType.ANY)
    
    def register_func_sig(self, func_name: str, params: list[tuple[str, str]], 
                          return_type: str) -> None:
        """Register a function signature.
        
        Args:
            func_name: Function name
            params: List of (param_name, noodle_type) tuples
            return_type: NoodleType for return value
        """
        self.func_sigs[func_name] = {
            'params': params,
            'return_type': return_type,
        }
    
    def get_struct_field_names(self, struct_name: str) -> list[str]:
        """Get ordered list of field names for a struct."""
        struct = self.structs.get(struct_name)
        if struct:
            return list(struct.keys())
        return []
    
    def get_struct_field_count(self, struct_name: str) -> int:
        """Get number of fields in a struct."""
        struct = self.structs.get(struct_name)
        return len(struct) if struct else 0
    
    def generate_llvm_struct_def(self, struct_name: str) -> str:
        """Generate an LLVM IR struct type definition.
        
        Example output:
            %LexerState = type { i8*, i8*, i64, i64, i64, %NoodleArray*, %NoodleArray*, %NoodleArray* }
        """
        struct = self.structs.get(struct_name)
        if not struct:
            return f"%{struct_name} = type {{ i64 }}"  # fallback
        
        llvm_types = []
        for field_name, info in struct.items():
            llvm_types.append(get_llvm_type(info['noodle_type'], info.get('type_info')))
        
        return f"%{struct_name} = type {{ {', '.join(llvm_types)} }}"
    
    def has_struct(self, name: str) -> bool:
        """Check if a struct type exists."""
        return name in self.structs
    
    def all_struct_names(self) -> list[str]:
        """Get all registered struct names."""
        return list(self.structs.keys())
    
    def __str__(self) -> str:
        lines = ["TypedStructRegistry:"]
        for name, fields in self.structs.items():
            field_strs = []
            for fname, info in fields.items():
                llvm = get_llvm_type(info['noodle_type'], info.get('type_info'))
                field_strs.append(f"{fname}: {info['noodle_type']} ({llvm})")
            lines.append(f"  {name}:")
            for fs in field_strs:
                lines.append(f"    {fs}")
        return "\n".join(lines)


# ============================================================================
# LEGACY StructRegistry (backward compatible)
# ============================================================================

class StructRegistry:
    """Registry for struct types with field offset calculation.
    
    Legacy registry for backward compatibility. New code should use
    TypedStructRegistry instead.

    internal-ref: supports SHARED registries across modules (one per link
    unit). Duplicate registrations are FIRST-WINS: the first definition
    of a name is authoritative, later conflicting definitions keep the
    original layout and are recorded in `conflicts`. This makes the
    module order in the build script deterministic: the module that
    DEFINES a struct (e.g. noodledb_sql_parser.nc defines AstNode)
    must precede modules that redeclare it locally (executor's shorter
    AstNode copy). Without first-wins, the last registration would win
    and sizeof()/GEP offsets would silently change per build order.
    """
    
    def __init__(self):
        self.structs: dict[str, StructType] = {}
        self.conflicts: list[tuple[str, int, int]] = []  # (name, kept_fields, rejected_fields)
        # NOO-3455: ruwe veld-annotatie per struct-veld (struct -> field ->
        # annotatie-string, bijv. '[int64]'). _parse_type_string verliest
        # '[T]' (wordt i64), terwijl de index-codegen '[T]' (NoodleArray-
        # handle, +2 header) en '*T' (raw pointer) verschillend moet behandelen.
        self.raw_field_types: dict[str, dict[str, str]] = {}
        # NOO-3455: names registered via register() (hard-coded tables in
        # nc_to_nir._add_known_structs). A definition parsed from SOURCE always
        # replaces these: the hard-coded tables go stale when the stdlib struct
        # changes (GCObject: 21 fields, wrong order -> every field store landed
        # on the wrong index). Source is truth; the override is recorded.
        self.manual: set[str] = set()
        self.overrides: list[tuple[str, int, int]] = []  # (name, manual_fields, source_fields)
        
    def _layout_signature(self, fields) -> tuple:
        return tuple(getattr(f, 'name', f[0] if isinstance(f, (list, tuple)) else str(f))
                     for f in fields)

    def register_from_ast(self, struct_def: Any) -> None:
        """Register a struct from parser AST node"""
        name = struct_def.name
        if name in self.structs and name in self.manual:
            self.overrides.append((name, len(self.structs[name].fields), len(struct_def.fields)))
            del self.structs[name]
            self.manual.discard(name)
        if name in self.structs:
            # internal-ref: first-wins. Compare layouts: identical redeclaration
            # is a no-op; conflicting layouts are recorded (never silent).
            existing_names = self._layout_signature(self.structs[name].fields)
            new_names = self._layout_signature(struct_def.fields)
            if existing_names != new_names:
                self.conflicts.append((name, len(existing_names), len(new_names)))
            return
        fields = []
        offset = 0
        raw_fields: dict[str, str] = {}
        
        for field in struct_def.fields:
            field_name = field.name
            field_type_str = field.type_annotation or "i64"
            field_type = self._parse_type_string(field_type_str)
            field_size = 8  # FLAT_I64: all fields 8 bytes
            raw_fields[field_name] = str(field_type_str).strip()  # NOO-3455
            
            fields.append((field_name, field_type, offset))
            offset += field_size
        
        self.structs[name] = StructType(name=name, fields=fields)
        self.raw_field_types[name] = raw_fields  # NOO-3455
    
    def register(self, name: str, fields: list[tuple[str, NIRType]]) -> None:
        """Register a struct manually (first-wins, see class docstring)

        Manual = fallback only: a later source definition (register_from_ast)
        replaces it and is recorded in self.overrides (NOO-3455)."""
        self.manual.add(name)
        if name in self.structs:
            existing_names = self._layout_signature(self.structs[name].fields)
            new_names = self._layout_signature(fields)
            if existing_names != new_names:
                self.conflicts.append((name, len(existing_names), len(new_names)))
            return
        offset = 0
        field_list = []
        
        for fname, ftype in fields:
            field_size = 8
            field_list.append((fname, ftype, offset))
            offset += field_size
        
        self.structs[name] = StructType(name=name, fields=field_list)
    
    def get(self, name: str) -> Optional[StructType]:
        return self.structs.get(name)
    
    def has(self, name: str) -> bool:
        return name in self.structs
    
    def _parse_type_string(self, type_str: str) -> NIRType:
        type_str = type_str.strip()
        type_map = {
            "i8": PrimitiveType.I8, "i16": PrimitiveType.I16,
            "i32": PrimitiveType.I32, "i64": PrimitiveType.I64,
            "f16": PrimitiveType.F16, "f32": PrimitiveType.F32,
            "f64": PrimitiveType.F64, "bool": PrimitiveType.BOOL,
            "void": PrimitiveType.VOID, "string": PrimitiveType.I64,
            "int": PrimitiveType.I64, "float": PrimitiveType.F64,
        }
        if type_str in type_map:
            return PrimitiveTypeNode(primitive=type_map[type_str])
        if "<" in type_str:
            return PrimitiveTypeNode(primitive=PrimitiveType.I64)
        # internal-ref: pointer-velden (*T) zijn 1 slot (handle), geen by-value
        # nested struct. Zonder dit exp_andeerde flattened_field_index
        # *MemoryBlock-velden by-value: prev kreeg GEP-index 6 i.p.v. 3,
        # terwijl de .ll struct-def 1 slot per veld emit (out-of-bounds GEP).
        if type_str.startswith('*') and len(type_str) > 1:
            pointee = self._parse_type_string(type_str[1:].strip())
            # Rekursieve/verwijzende velden (next: *MemoryBlock in MemoryBlock)
            # mogen de StructType nog niet kennen — pointee is dan i64, wat
            # correct is: het SLOT is altijd 8 bytes/1 i64 (flat-i64 ABI).
            return PointerType(pointee_type=pointee)
        if type_str in self.structs:
            return self.structs[type_str]
        return PrimitiveTypeNode(primitive=PrimitiveType.I64)
    
    def __str__(self) -> str:
        lines = ["StructRegistry:"]
        for name, stype in self.structs.items():
            lines.append(f"  {name}: {len(stype.fields)} fields")
        return "\n".join(lines)
