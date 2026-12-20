#!/usr/bin/env python3
"""
NoodleCore Compiler - Complete Pipeline
Lexer -> Parser -> TypeChecker -> NIR -> LLVM -> Native

Copyright (c) 2025 Michael van Erp. All rights reserved.
Licensed under MIT License.

TICKET-190: Complete LLVM IR Generator Implementation
- All binary expressions (arithmetic, comparison, logical)
- Unary expressions (negation, not)
- Function calls with arguments
- If/else statements
- While loops
- For loops
- Return statements
- Variable declarations and assignments
- External function declarations
- String literals
"""

import os
import sys
import subprocess
import tempfile
from pathlib import Path
import re
from typing import Optional, Any, Dict, List, Set, Tuple
from dataclasses import dataclass, field

# Core components
from .lexer import NoodleLexer, Token, TokenType, tokenize_source
from .parser_new import (
    parse_source_new, ProgramNode, ASTNode, NodeType,
    FunctionDefinitionNode, IfStatementNode, WhileStatementNode,
    ForStatementNode, ReturnStatementNode, LetStatementNode,
    AssignmentStatementNode, ExpressionStatementNode,
    BinaryExpressionNode, UnaryExpressionNode, FunctionCallNode,
    IdentifierNode, NumberLiteralNode, StringLiteralNode,
    BooleanLiteralNode, ArrayLiteralNode, ExternFnDeclarationNode,
    ParameterNode
)
from .typecheck import TypeChecker
from .errors import NoodleError, CompilationError, SourceLocation


@dataclass
class CompilerOptions:
    """Compiler configuration options"""
    output_file: Optional[str] = None
    emit_llvm_ir: bool = False
    emit_object: bool = False
    emit_executable: bool = True
    optimization_level: int = 2  # 0-3
    debug_info: bool = False
    target_triple: Optional[str] = None
    llc_path: Optional[str] = None
    clang_path: Optional[str] = None


@dataclass
class CompilationResult:
    """Result of compilation"""
    success: bool
    output_file: Optional[str] = None
    llvm_ir: Optional[str] = None
    object_file: Optional[str] = None
    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    stats: dict[str, Any] = field(default_factory=dict)


class LLVMGenerator:
    """
    LLVM IR code generator with SSA form support.
    
    TICKET-190: Complete implementation for all AST node types.
    """
    
    def __init__(self):
        self.temp_counter = 0
        self.label_counter = 0
        self.string_constants: List[Tuple[str, str]] = []
        self.string_id_counter = 0
        self.extern_functions: Set[str] = set()
        self.var_types: Dict[str, str] = {}  # Track variable types (source names)
        self.temp_types: Dict[str, str] = {}  # Track temporary register types (%t1, %t2, etc.)
        self.function_signatures: Dict[str, Tuple[str, List[str]]] = {}  # func_name -> (return_type, [param_types])
        self.global_vars: Set[str] = set()  # Track global variable names
        self.local_vars: Set[str] = set()  # Track local variable names (reset per function)
        # internal-ref gap 2d: var_name -> uniek alloca-register binnen deze
        # functie. LLVM-waarden zijn functie-scoped; een `let` in twee
        # while-bodies (async_cleanup: `next`) mag dus niet tweemaal
        # `%next` heten — clang: "multiple definition of local value".
        self.local_regs: Dict[str, str] = {}
        self.local_reg_seq: int = 0
        self.struct_layouts: Dict[str, Dict[str, int]] = {}  # struct_name -> {field_name: index}
        self.struct_field_types: Dict[str, Dict[str, str]] = {}  # struct_name -> {field_name: llvm_type}
        # internal-ref: ruwe NC-annotaties voor fn-type-resolutie van member-calls
        self.struct_field_anns: Dict[str, Dict[str, str]] = {}  # struct_name -> {field_name: nc_annotation}
        self.var_anns: Dict[str, str] = {}  # var/param -> ruwe NC type-annotatie
        self.expr_types: Dict[str, str] = {}  # Track expression result types
        self.current_block_lines: List[str] = []  # Buffer for current block instructions
        
    def new_temp(self) -> str:
        """Generate a new temporary variable name"""
        self.temp_counter += 1
        return f"%t{self.temp_counter}"
    
    def new_label(self, prefix: str = "L") -> str:
        """Generate a new label name"""
        self.label_counter += 1
        return f"{prefix}{self.label_counter}"
    
    def add_string_constant(self, value: str) -> str:
        """Add a string constant and return its reference name"""
        # Escape special characters for LLVM IR
        escaped = self._escape_string(value)
        name = f"@.str.{self.string_id_counter}"
        self.string_id_counter += 1
        self.string_constants.append((name, escaped, len(value) + 1))
        return name
    
    def _escape_string(self, s: str) -> str:
        """Escape string for LLVM IR constant"""
        result = []
        for c in s:
            if c == '\n':
                result.append('\\0A')
            elif c == '\r':
                result.append('\\0D')
            elif c == '\t':
                result.append('\\09')
            elif c == '\\':
                result.append('\\\\')
            elif c == '"':
                result.append('\\22')
            elif ord(c) < 32 or ord(c) > 126:
                result.append(f'\\{ord(c):02X}')
            else:
                result.append(c)
        return ''.join(result)
    
    def map_type(self, noodle_type: Optional[str]) -> str:
        """Map Noodle types to LLVM types"""
        if noodle_type is None:
            return "i64"
        
        # Normalize to lowercase
        noodle_type_lower = noodle_type.lower() if isinstance(noodle_type, str) else noodle_type
        
        # Handle pointer types (^type or *type)
        if noodle_type.startswith("^") or noodle_type.startswith("*"):
            base_type = noodle_type[1:]
            base_llvm = self.map_type(base_type)
            # void* in LLVM is i8* (opaque pointer)
            if base_llvm == "void":
                return "i8*"
            return f"{base_llvm}*"
        
        type_map = {
            "i32": "i32",
            "i64": "i64",
            "f32": "float",
            "f64": "double",
            "bool": "i1",
            "void": "void",
            "str": "i8*",
            "string": "i8*",
            "int": "i64",
            "float": "f64",
            "char": "i8",
            # Pointer type aliases (for when used directly in type annotation)
            "^void": "i8*",
            "*void": "i8*",
            "^i8": "i8*",
            "^i32": "i32*",
            "^i64": "i64*",
            "^f32": "float*",
            "^f64": "double*",
        }
        return type_map.get(noodle_type_lower, "i64")
    
    def get_llvm_op(self, op: str, type_str: str = "i64") -> Tuple[str, str]:
        """Get LLVM instruction and type for an operator"""
        is_float = type_str in ("float", "f64")
        
        op_map = {
            # Arithmetic
            "+": ("fadd" if is_float else "add", type_str),
            "-": ("fsub" if is_float else "sub", type_str),
            "*": ("fmul" if is_float else "mul", type_str),
            "/": ("fdiv" if is_float else "sdiv", type_str),
            "%": ("frem" if is_float else "srem", type_str),
            # Comparison (integers)
            "<": ("icmp slt", "i1"),
            ">": ("icmp sgt", "i1"),
            "<=": ("icmp sle", "i1"),
            ">=": ("icmp sge", "i1"),
            "==": ("icmp eq", "i1"),
            "!=": ("icmp ne", "i1"),
            # Comparison (floats)
            "flt": ("fcmp olt", "i1"),
            "fgt": ("fcmp ogt", "i1"),
            "fle": ("fcmp ole", "i1"),
            "fge": ("fcmp oge", "i1"),
            "feq": ("fcmp oeq", "i1"),
            "fne": ("fcmp one", "i1"),
            # Logical
            "and": ("and", "i1"),
            "or": ("or", "i1"),
            "&&": ("and", "i1"),
            "||": ("or", "i1"),
        }
        return op_map.get(op, ("add", type_str))


class NoodleCompiler:
    """
    Complete NoodleCore compiler pipeline.
    
    Stages:
    1. Lexing: Source -> Tokens
    2. Parsing: Tokens -> AST
    3. Type Checking: AST -> Typed AST
    4. NIR Generation: Typed AST -> NIR
    5. LLVM Generation: NIR -> LLVM IR
    6. Native Code: LLVM IR -> Object/Executable
    """
    
    def __init__(self, options: Optional[CompilerOptions] = None):
        self.options = options or CompilerOptions()
        self._find_toolchain()
    
    def _find_toolchain(self):
        """Locate LLVM tools (clang required, llc optional on Windows)"""
        # Try common locations
        llvm_paths = [
            r"C:\Program Files\LLVM\bin",
            "/usr/bin",
            "/usr/local/bin",
            "/opt/homebrew/bin",
        ]
        
        for path in llvm_paths:
            llc = os.path.join(path, "llc.exe" if sys.platform == "win32" else "llc")
            clang = os.path.join(path, "clang.exe" if sys.platform == "win32" else "clang")
            
            if os.path.exists(llc) and self.options.llc_path is None:
                self.options.llc_path = llc
            if os.path.exists(clang) and self.options.clang_path is None:
                self.options.clang_path = clang
        
        # Check PATH
        if self.options.llc_path is None:
            self.options.llc_path = self._find_in_path("llc")
        if self.options.clang_path is None:
            self.options.clang_path = self._find_in_path("clang")
        
        # On Windows, clang is sufficient (can compile .ll files directly)
        # llc is optional - not included in standard Windows LLVM installer
    
    def _find_in_path(self, tool: str) -> Optional[str]:
        """Find tool in system PATH"""
        if sys.platform == "win32":
            tool = f"{tool}.exe"
        
        for path_dir in os.environ.get("PATH", "").split(os.pathsep):
            full_path = os.path.join(path_dir, tool)
            if os.path.exists(full_path):
                return full_path
        return None
    
    def compile(self, source: str, filename: str = "<source>") -> CompilationResult:
        """
        Compile Noodle source code to native executable.
        
        Args:
            source: Noodle source code
            filename: Source filename for error reporting
            
        Returns:
            CompilationResult with output file or errors
        """
        result = CompilationResult(success=False)
        
        try:
            # Stage 1: Lexing
            tokens = tokenize_source(source, filename)
            result.stats["tokens"] = len(tokens)
            
            # Stage 2: Parsing
            ast = parse_source_new(source, filename)
            result.stats["ast_nodes"] = self._count_nodes(ast)
            
            # Stage 3: Type Checking (validates and returns typed AST)
            type_checker = TypeChecker()
            typed_ast = ast  # Default to original AST
            try:
                success, var_types, typed_ast = type_checker.check_program(ast, source)
                if type_checker.has_errors():
                    # Log but continue for now
                    for err in type_checker.get_all_errors():
                        result.warnings.append(str(err))
                # Use typed AST for code generation
                ast = typed_ast if typed_ast is not None else ast
            except Exception as e:
                result.warnings.append(f"Type checking skipped: {e}")
            
            result.stats["functions"] = len([n for n in ast.statements 
                                             if hasattr(n, 'type') and n.type == NodeType.FUNCTION_DEFINITION])
            
            # Stage 4: Generate LLVM IR
            llvm_ir = self._generate_llvm_ir(ast)
            result.llvm_ir = llvm_ir
            result.stats["llvm_lines"] = len(llvm_ir.split('\n'))
            
            # Stage 5: Compile to native (if requested)
            if self.options.emit_executable:
                output = self._compile_to_native(llvm_ir, filename)
                if output:
                    result.output_file = output
                    result.success = True
                else:
                    result.success = False
                    result.errors.append("Native compilation failed - no output produced")
            elif self.options.emit_llvm_ir:
                # Just emit LLVM IR, no native compilation
                result.success = True
            else:
                # Default: emit LLVM IR only
                result.success = True
            
        except NoodleError as e:
            result.errors.append(str(e))
        except Exception as e:
            result.errors.append(f"Internal compiler error: {e}")
            import traceback
            result.errors.append(traceback.format_exc())
        
        return result
    
    def compile_file(self, filepath: str) -> CompilationResult:
        """Compile a Noodle file"""
        with open(filepath, encoding='utf-8') as f:
            source = f.read()
        
        if self.options.output_file is None:
            base = os.path.splitext(filepath)[0]
            self.options.output_file = f"{base}.exe" if sys.platform == "win32" else base
        
        return self.compile(source, filepath)
    
    def _count_nodes(self, node: ASTNode) -> int:
        """Count total AST nodes"""
        count = 1
        for attr in vars(node).values():
            if isinstance(attr, ASTNode):
                count += self._count_nodes(attr)
            elif isinstance(attr, list):
                for item in attr:
                    if isinstance(item, ASTNode):
                        count += self._count_nodes(item)
        return count
    
    def _flatten_nodes(self, node: ASTNode) -> list[ASTNode]:
        """Flatten AST to list of nodes"""
        nodes = [node]
        for attr in vars(node).values():
            if isinstance(attr, ASTNode):
                nodes.extend(self._flatten_nodes(attr))
            elif isinstance(attr, list):
                for item in attr:
                    if isinstance(item, ASTNode):
                        nodes.extend(self._flatten_nodes(item))
        return nodes
    
    def _generate_llvm_ir(self, ast: ProgramNode) -> str:
        """Generate LLVM IR from typed AST.
        
        If the AST contains IMPL_BLOCK nodes, uses the NIR pipeline
        (NCToNIRConverter + LLVMIRGenerator) which handles impl methods,
        struct constructors, and typed structs correctly.
        Otherwise, falls back to the legacy AST-walking pipeline.
        """
        # Detect if AST has impl blocks -> use NIR pipeline
        has_impl = any(
            hasattr(stmt, 'type') and stmt.type == NodeType.IMPL_BLOCK
            for stmt in ast.statements
        )
        if has_impl:
            return self._generate_llvm_ir_nir(ast)
        
        return self._generate_llvm_ir_legacy(ast)
    
    def _generate_llvm_ir_nir(self, ast: ProgramNode) -> str:
        """Generate LLVM IR via NIR pipeline (handles impl blocks, struct constructors).
        
        Uses flat_i64=True because the NIR converter treats everything as i64 handles.
        Non-flat mode has type mismatches where loaded i64 values are used as pointers.
        """
        from noodlecore.nir.nc_to_nir import NCToNIRConverter
        from noodlecore.nir.llvm_generator import LLVMIRGenerator as NIR_LLVMGenerator
        
        converter = NCToNIRConverter()
        nir = converter.convert(ast)
        
        gen = NIR_LLVMGenerator(flat_i64=True)
        if hasattr(converter, 'struct_registry'):
            gen.struct_registry = converter.struct_registry
        ir = gen.generate(nir)
        return ir
    
    def _generate_llvm_ir_legacy(self, ast: ProgramNode) -> str:
        """Generate LLVM IR from typed AST (legacy pipeline, no impl support)"""
        gen = LLVMGenerator()
        
        lines = [
            "; NoodleCore Compiled Output",
            f"; Generated by NoodleCore Compiler",
            "",
            "; Target triple",
            f"target triple = \"{self.options.target_triple or self._get_default_triple()}\"",
            "",
        ]
        
        # Collect extern declarations and generate them
        extern_lines = ["; External declarations"]
        for stmt in ast.statements:
            if stmt.type == NodeType.EXTERN_FN_DECLARATION:
                extern_ir = self._generate_extern_decl(stmt, gen)
                extern_lines.append(extern_ir)
        
        # Add default externs if not already declared
        if "@printf" not in gen.extern_functions:
            extern_lines.append("declare i32 @printf(i8*, ...)")
        if "@puts" not in gen.extern_functions:
            extern_lines.append("declare i32 @puts(i8*)")
        if "@malloc" not in gen.extern_functions:
            extern_lines.append("declare i8* @malloc(i64)")
        if "@free" not in gen.extern_functions:
            extern_lines.append("declare void @free(i8*)")
        
        extern_lines.append("")
        lines.extend(extern_lines)
        
        # Generate struct type definitions (must come before globals/functions)
        struct_lines = ["", "; Struct types"]
        for stmt in ast.statements:
            if stmt.type == NodeType.STRUCT_DEFINITION:
                struct_ir = self._generate_struct_def(stmt, gen)
                struct_lines.append(struct_ir)
        struct_lines.append("")
        lines.extend(struct_lines)
        
        # Generate global variables
        global_lines = ["; Global variables"]
        for stmt in ast.statements:
            if stmt.type == NodeType.LET_STATEMENT:
                # This is a global variable
                global_ir = self._generate_global_var(stmt, gen)
                global_lines.append(global_ir)
        global_lines.append("")
        lines.extend(global_lines)
        
        # Generate functions
        # internal-ref: alle signatures vóóraf registreren. Een callee die ná de
        # caller in de module staat (forward reference) kreeg anders de
        # i64-default en de call emit-te met het verkeerde ret-type
        # (clang: '%t2' defined with type 'i64' but expected 'ptr').
        for sig_func in ast.statements:
            if sig_func.type == NodeType.FUNCTION_DEFINITION:
                sig_ret = gen.map_type(sig_func.return_type or "void")
                sig_params = [gen.map_type(p.type_annotation) for p in (sig_func.parameters or [])]
                gen.function_signatures[sig_func.name] = (sig_ret, sig_params)
        func_lines = []
        for func in ast.statements:
            if func.type == NodeType.FUNCTION_DEFINITION:
                func_ir = self._generate_function(func, gen)
                func_lines.append(func_ir)
        
        # Prepend string constants
        if gen.string_constants:
            const_lines = ["", "; String constants"]
            for name, escaped, length in gen.string_constants:
                const_lines.append(f'{name} = private constant [{length} x i8] c"{escaped}\\00"')
            const_lines.append("")
            lines.extend(const_lines)
        
        # internal-ref gap 3: declares voor extern-geresolveerde callees. Een
        # user-module die functies uit een aparte module aanroept (bv.
        # async_runtime) emit-ter nu zelf `declare`-regels, afgeleid uit de
        # emit-tede call-sites (ret-type + arg-types komen exact overeen met
        # het gebruik, dus de ABI klopt met de gelinkte module).
        all_func_ir = "\n".join(func_lines)
        extern_ir_text = "\n".join(extern_lines)
        defined = set(re.findall(r'^define [^@]*@([\w.]+)\(', all_func_ir, re.M))
        already_declared = set(re.findall(r'^declare [^@]*@([\w.]+)\(', extern_ir_text, re.M))
        needed_declares: Dict[str, str] = {}
        for m in re.finditer(r'\bcall\s+(\w+)\s+@([\w.]+)\(([^)]*)\)', all_func_ir):
            ret_type, callee, args_raw = m.group(1), m.group(2), m.group(3)
            if callee in defined or callee in already_declared:
                continue
            if callee.startswith('llvm.'):
                continue
            param_types = [p.strip().split(' ')[0] for p in args_raw.split(',') if p.strip()]
            needed_declares[callee] = f"declare {ret_type} @{callee}({', '.join(param_types)})"
        if needed_declares:
            lines.append("")
            lines.append("; External module functions (resolved at link time)")
            lines.extend(needed_declares.values())
        
        lines.extend(func_lines)
        
        return "\n".join(lines)
    
    def _get_default_triple(self) -> str:
        """Get default target triple"""
        if sys.platform == "win32":
            return "x86_64-pc-windows-msvc"
        elif sys.platform == "darwin":
            return "arm64-apple-darwin"
        else:
            return "x86_64-pc-linux-gnu"
    

    def _generate_struct_def(self, stmt, gen):
        """Generate LLVM struct type definition."""
        struct_name = stmt.name
        fields = []
        for field in stmt.fields:
            ft = getattr(field, 'type_annotation', 'i64') or 'i64'
            fields.append(gen.map_type(ft))
        field_str = ', '.join(fields)
        # Store field layout
        gen.struct_layouts[struct_name] = {f.name: i for i, f in enumerate(stmt.fields)}
        gen.struct_field_types[struct_name] = {}
        for field in stmt.fields:
            ft = getattr(field, 'type_annotation', 'i64') or 'i64'
            gen.struct_field_types[struct_name][field.name] = gen.map_type(ft)
            gen.struct_field_anns.setdefault(struct_name, {})[field.name] = ft
        return f'%struct.{struct_name} = type {{ {field_str} }}'

    def _generate_global_var(self, stmt: LetStatementNode, gen: LLVMGenerator) -> str:
        """Generate LLVM IR for a global variable"""
        var_name = stmt.name
        var_type = gen.map_type(stmt.type_annotation)
        
        # Track global variable type and mark it as global
        gen.var_types[var_name] = var_type
        gen.global_vars.add(var_name)
        gen.var_anns[var_name] = stmt.type_annotation  # internal-ref
        
        # Generate initializer value
        if stmt.initializer:
            if stmt.initializer.type == NodeType.NUMBER_LITERAL:
                init_value = str(stmt.initializer.value)
            elif stmt.initializer.type == NodeType.BOOLEAN_LITERAL:
                init_value = "1" if stmt.initializer.value else "0"
            elif stmt.initializer.type == NodeType.STRING_LITERAL:
                # String literals need special handling
                str_name = gen.add_string_constant(stmt.initializer.value)
                length = len(stmt.initializer.value) + 1
                init_value = f"getelementptr inbounds ([{length} x i8], [{length} x i8]* {str_name}, i64 0, i64 0)"
                # For strings, the global is a pointer
                var_type = "i8*"
            else:
                # Complex initializer - use zeroinitializer for now
                init_value = "zeroinitializer"
        else:
            init_value = "zeroinitializer"
        
        # Generate global variable definition
        return f"@{var_name} = global {var_type} {init_value}"
    
    def _generate_extern_decl(self, extern: ExternFnDeclarationNode, gen: LLVMGenerator) -> str:
        """Generate external function declaration"""
        gen.extern_functions.add(f"@{extern.name}")
        
        # Map return type
        ret_type = gen.map_type(extern.return_type)
        
        # Map parameters
        if extern.parameters:
            params = []
            for p in extern.parameters:
                ptype = gen.map_type(p.type_annotation)
                params.append(ptype)
            if extern.is_variadic:
                params.append("...")
            params_str = ", ".join(params)
        else:
            params_str = "..." if extern.is_variadic else ""
        
        # Register extern function signature for call site type checking
        param_types = [gen.map_type(p.type_annotation) for p in extern.parameters] if extern.parameters else []
        gen.function_signatures[extern.name] = (ret_type, param_types)
        
        return f"declare {ret_type} @{extern.name}({params_str})"
    
    def _generate_function(self, func: FunctionDefinitionNode, gen: LLVMGenerator) -> str:
        """Generate LLVM IR for a function"""
        lines = []
        
        func_name = func.name
        params = func.parameters or []
        return_type = func.return_type or "void"
        
        # Reset generator state for this function (keep global_vars)
        gen.temp_counter = 0
        gen.label_counter = 0
        gen.local_vars = set()  # Reset local variables
        gen.local_regs = {}  # internal-ref gap 2d: unieke alloca-registers per functie
        gen.local_reg_seq = 0
        gen.temp_types = {}  # Reset temp types for new function
        gen.current_block_lines = []  # Clear instruction buffer
        # internal-ref: per-function state — locals weg, globals blijven. Zonder
        # deze prune lekt een param-mapping ({name}_addr) naar latere
        # functies en routed een lokale `let x` naar een niet-bestaande
        # %x.addr-alloca (clang: use of undefined value '%x.addr').
        for _k in list(gen.var_types.keys()):
            if _k in gen.global_vars:
                continue
            if _k.endswith("_addr"):
                if _k[:-5] not in gen.global_vars:
                    del gen.var_types[_k]
            else:
                del gen.var_types[_k]
        for _k in list(gen.var_anns.keys()):
            if _k not in gen.global_vars:
                del gen.var_anns[_k]
        # Note: var_types is NOT reset - it contains both global and local types
        
        # Map Noodle types to LLVM types
        llvm_return = gen.map_type(return_type)
        
        # Register function signature for call site type checking
        param_types = [gen.map_type(p.type_annotation) for p in params]
        gen.function_signatures[func_name] = (llvm_return, param_types)
        
        # Build parameter list
        if func_name == "main":
            # Main function - use the actual return type from source
            # (C main returns int, but we allow int64 for consistency)
            lines.append(f"define {llvm_return} @main() {{")
        else:
            param_parts = []
            for p in params:
                ptype = gen.map_type(p.type_annotation)
                param_parts.append(f"{ptype} %{p.name}")
                gen.var_types[p.name] = ptype
                gen.var_anns[p.name] = p.type_annotation  # internal-ref
            params_str = ", ".join(param_parts)
            lines.append(f"define {llvm_return} @{func_name}({params_str}) {{")
        
        # Entry block
        lines.append("entry:")
        
        # Allocate stack space for parameters (so they can be modified)
        # Store parameter addresses with .addr suffix
        for p in params:
            ptype = gen.map_type(p.type_annotation)
            lines.append(f"  %{p.name}.addr = alloca {ptype}")
            lines.append(f"  store {ptype} %{p.name}, {ptype}* %{p.name}.addr")
            # Map parameter name to its .addr alloca
            gen.var_types[p.name] = ptype
            gen.var_types[f"{p.name}_addr"] = f"%{p.name}.addr"  # Track the alloca address
        
        # Generate function body
        has_explicit_return = False
        
        if func.body:
            for stmt in func.body:
                stmt_ir, is_return = self._generate_statement(stmt, gen, return_type)
                if stmt_ir:
                    lines.append(stmt_ir)
                if is_return:
                    has_explicit_return = True
        
        # Default return (only if no explicit return)
        if not has_explicit_return:
            if func_name == "main":
                # Match the define-type emitted above; a void main with
                # `ret i32 0` is invalid IR and fails at clang stage.
                lines.append("  ret void" if llvm_return == "void" else f"  ret {llvm_return} 0")
            elif return_type == "void":
                lines.append("  ret void")
            else:
                # internal-ref: pointer-retour zonder expliciete return -> null
                default_val = "null" if llvm_return.endswith("*") else "0"
                lines.append(f"  ret {llvm_return} {default_val}")
        
        lines.append("}")
        lines.append("")
        
        return "\n".join(lines)
    
    def _generate_statement(self, stmt: ASTNode, gen: LLVMGenerator, return_type: str = "i64") -> Tuple[str, bool]:
        """
        Generate LLVM IR for a statement.
        Returns (ir_code, is_return_statement)
        """
        if stmt.type == NodeType.RETURN_STATEMENT:
            return self._generate_return(stmt, gen, return_type), True
        
        elif stmt.type == NodeType.LET_STATEMENT:
            return self._generate_let(stmt, gen), False
        
        elif stmt.type == NodeType.ASSIGNMENT_STATEMENT:
            return self._generate_assignment(stmt, gen), False
        
        elif stmt.type == NodeType.IF_STATEMENT:
            return self._generate_if(stmt, gen, return_type), False
        
        elif stmt.type == NodeType.WHILE_STATEMENT:
            return self._generate_while(stmt, gen, return_type)

        elif stmt.type == NodeType.FOR_STATEMENT:
            return self._generate_for(stmt, gen, return_type)
        
        elif stmt.type == NodeType.EXPRESSION_STATEMENT:
            # Check if this is an assignment (binary expression with = operator)
            if hasattr(stmt, 'expression') and stmt.expression.type == NodeType.BINARY_EXPRESSION:
                if hasattr(stmt.expression, 'operator') and stmt.expression.operator == '=':
                    # This is an assignment - generate it properly
                    target = stmt.expression.left
                    value = stmt.expression.right
                    
                    if target.type == NodeType.IDENTIFIER:
                        var_name = target.name
                        var_type = gen.var_types.get(var_name, "i64")
                        
                        lines = []
                        
                        # Generate the value expression
                        value_result = self._generate_expr(value, gen)
                        
                        # Emit any instructions generated
                        if gen.current_block_lines:
                            lines.extend(gen.current_block_lines)
                            gen.current_block_lines = []
                        
                        # internal-ref: pointer-var assignment met letterlijke 0
                        # (`task = task.next` waar member-access nog niet
                        # ondersteund is -> fallback "0") -> `null`
                        if var_type.endswith("*") and value_result == "0":
                            value_result = "null"
                        
                        # Store the result - check if global or local
                        # internal-ref: parameter -> store naar {name}.addr-alloca
                        if var_name in gen.global_vars:
                            lines.append(f"  store {var_type} {value_result}, {var_type}* @{var_name}")
                        elif f"{var_name}_addr" in gen.var_types and var_name not in gen.local_vars:
                            lines.append(f"  store {var_type} {value_result}, {var_type}* %{var_name}.addr")
                        else:
                            lines.append(f"  store {var_type} {value_result}, {var_type}* %{gen.local_regs.get(var_name, var_name)}")
                        return "\n".join(lines), False
            
            # Just evaluate the expression (side effects only)
            self._generate_expr(stmt.expression, gen)
            # Emit any instructions generated
            lines = gen.current_block_lines[:]
            gen.current_block_lines = []
            if lines:
                return "\n".join(lines), False
            return "", False
        
        elif stmt.type == NodeType.BREAK_STATEMENT:
            # Jump to after loop (needs loop context - simplified for now)
            return "  br label %after_loop", False
        
        elif stmt.type == NodeType.CONTINUE_STATEMENT:
            # Jump to loop condition (needs loop context - simplified for now)
            return "  br label %loop_cond", False
        
        return "", False
    
    def _generate_return(self, stmt: ReturnStatementNode, gen: LLVMGenerator, return_type: str) -> str:
        """Generate return statement"""
        lines = []
        
        # First, emit any pending instructions from expression evaluation
        if gen.current_block_lines:
            lines.extend(gen.current_block_lines)
            gen.current_block_lines = []
        
        if stmt.value is None:
            lines.append("  ret void")
            return "\n".join(lines)
        
        # Generate the return value expression
        result = self._generate_expr(stmt.value, gen)
        
        # Emit any instructions generated by the expression
        if gen.current_block_lines:
            lines.extend(gen.current_block_lines)
            gen.current_block_lines = []
        
        llvm_type = gen.map_type(return_type)
        # internal-ref: null-literal in pointer-return -> LLVM 'null'
        # (`ret i64* 0` is invalid IR: integer constant must have integer type)
        if llvm_type.endswith("*") and result == "0":
            result = "null"
        lines.append(f"  ret {llvm_type} {result}")
        
        return "\n".join(lines)
    
    def _generate_let(self, stmt: LetStatementNode, gen: LLVMGenerator) -> str:
        """Generate let statement (variable declaration)"""
        var_name = stmt.name
        var_type = gen.map_type(stmt.type_annotation)
        
        # Track variable type and mark as local
        gen.var_types[var_name] = var_type
        gen.local_vars.add(var_name)
        gen.var_anns[var_name] = stmt.type_annotation  # internal-ref
        
        # internal-ref gap 2d: uniek register binnen deze functie. Een her-decla-
        # ratie van dezelfde naam in een latere scope (tweede while-body) kan
        # de vorige %name-alloca niet hergebruiken — LLVM-waarden zijn
        # functie-scoped. Sequentiële emit: alle verwijzingen ná deze let
        # resolven via gen.local_regs naar het nieuwe register.
        reg = var_name
        if var_name in gen.local_regs:
            gen.local_reg_seq += 1
            reg = f"{var_name}.{gen.local_reg_seq}"
        gen.local_regs[var_name] = reg

        lines = []

        # Allocate space for the variable
        lines.append(f"  %{reg} = alloca {var_type}")
        
        # Generate initializer if present
        if stmt.initializer:
            init_result = self._generate_expr(stmt.initializer, gen)
            # Emit any instructions generated by the expression
            if gen.current_block_lines:
                lines.extend(gen.current_block_lines)
                gen.current_block_lines = []
            # Pointer-var met letterlijke 0-init -> null (LLVM eist een
            # pointer-constant; internal-ref async_find_task).
            if var_type.endswith("*") and init_result == "0":
                init_result = "null"
            lines.append(f"  store {var_type} {init_result}, {var_type}* %{gen.local_regs.get(var_name, var_name)}")
        else:
            # Zero-initialize. Pointers moeten letterlijk `null` zijn in LLVM
            # (i64* 0 is een type-error; internal-ref, async_find_task).
            init_val = "null" if var_type.endswith("*") else "0"
            lines.append(f"  store {var_type} {init_val}, {var_type}* %{gen.local_regs.get(var_name, var_name)}")
        
        return "\n".join(lines)
    
    def _generate_assignment(self, stmt: AssignmentStatementNode, gen: LLVMGenerator) -> str:
        """Generate assignment statement"""
        var_name = stmt.target
        var_type = gen.var_types.get(var_name, "i64")
        
        lines = []
        
        # Generate the value expression
        value_result = self._generate_expr(stmt.value, gen)
        
        # Emit any instructions generated by the expression
        if gen.current_block_lines:
            lines.extend(gen.current_block_lines)
            gen.current_block_lines = []

        # internal-ref: pointer-var assignment met letterlijke 0 (`task = 0`
        # null-reset in loop) -> `null` (LLVM: i64* 0 is een type-error).
        if var_type.endswith("*") and value_result == "0":
            value_result = "null"

        # Determine if global or local. internal-ref: een parameter heeft een
        # `{name}.addr`-alloca — store naar die addr, niet naar de SSA-param
        # (`store i64 %v, i64* %param` is een LLVM type-error: param is i64).
        if var_name in gen.global_vars:
            lines.append(f"  store {var_type} {value_result}, {var_type}* @{var_name}")
        elif f"{var_name}_addr" in gen.var_types and var_name not in gen.local_vars:
            lines.append(f"  store {var_type} {value_result}, {var_type}* %{var_name}.addr")
        else:
            lines.append(f"  store {var_type} {value_result}, {var_type}* %{gen.local_regs.get(var_name, var_name)}")
        
        return "\n".join(lines)
    
    def _generate_if(self, stmt: IfStatementNode, gen: LLVMGenerator, return_type: str) -> str:
        """Generate if/else statement with proper control flow"""
        lines = []
        
        # Generate labels
        then_label = gen.new_label("then")
        else_label = gen.new_label("else") if stmt.else_branch else None
        end_label = gen.new_label("endif")
        
        # Generate condition
        cond_result = self._generate_expr(stmt.condition, gen)
        
        # Emit any instructions generated by the condition expression
        if gen.current_block_lines:
            lines.extend(gen.current_block_lines)
            gen.current_block_lines = []
        
        cond_temp = self._cond_as_i1(cond_result, gen, lines)
        
        # Branch based on condition
        if else_label:
            lines.append(f"  br i1 {cond_temp}, label %{then_label}, label %{else_label}")
        else:
            lines.append(f"  br i1 {cond_temp}, label %{then_label}, label %{end_label}")
        
        # Then block
        lines.append(f"{then_label}:")
        then_has_return = False
        for then_stmt in stmt.then_branch:
            stmt_ir, is_return = self._generate_statement(then_stmt, gen, return_type)
            if stmt_ir:
                lines.append(stmt_ir)
            if is_return:
                then_has_return = True
        
        if not then_has_return:
            lines.append(f"  br label %{end_label}")
        
        # Else block (if present)
        if else_label:
            lines.append(f"{else_label}:")
            else_has_return = False
            
            if stmt.else_branch:
                if isinstance(stmt.else_branch, list):
                    for else_stmt in stmt.else_branch:
                        stmt_ir, is_return = self._generate_statement(else_stmt, gen, return_type)
                        if stmt_ir:
                            lines.append(stmt_ir)
                        if is_return:
                            else_has_return = True
                else:
                    # Single statement (could be another if)
                    stmt_ir, is_return = self._generate_statement(stmt.else_branch, gen, return_type)
                    if stmt_ir:
                        lines.append(stmt_ir)
                    if is_return:
                        else_has_return = True
            
            if not else_has_return:
                lines.append(f"  br label %{end_label}")
        
        # End label
        lines.append(f"{end_label}:")
        
        return "\n".join(lines)
    
    def _generate_while(self, stmt: WhileStatementNode, gen: LLVMGenerator, return_type: str = "i64") -> Tuple[str, bool]:
        """Generate while loop with proper control flow.
        Geeft (ir, body_had_return) terug zodat een expliciete return in de
        loop-body de function-return-propagatie haalt (internal-ref)."""
        lines = []
        
        # Generate labels
        cond_label = gen.new_label("while_cond")
        body_label = gen.new_label("while_body")
        end_label = gen.new_label("while_end")
        
        # Jump to condition check
        lines.append(f"  br label %{cond_label}")
        
        # Condition block
        lines.append(f"{cond_label}:")
        cond_result = self._generate_expr(stmt.condition, gen)
        
        # Emit any instructions generated by the condition expression
        if gen.current_block_lines:
            lines.extend(gen.current_block_lines)
            gen.current_block_lines = []
        
        cond_temp = self._cond_as_i1(cond_result, gen, lines)
        lines.append(f"  br i1 {cond_temp}, label %{body_label}, label %{end_label}")
        
        # Body block
        lines.append(f"{body_label}:")
        body_returned = False
        for body_stmt in stmt.body:
            stmt_ir, is_ret = self._generate_statement(body_stmt, gen, return_type)
            if stmt_ir:
                lines.append(stmt_ir)
            if is_ret:
                body_returned = True
        lines.append(f"  br label %{cond_label}")
        
        # End block
        lines.append(f"{end_label}:")
        
        return "\n".join(lines), body_returned
    
    def _generate_for(self, stmt: ForStatementNode, gen: LLVMGenerator) -> str:
        """Generate C-style for loop"""
        lines = []
        
        # Generate labels
        cond_label = gen.new_label("for_cond")
        body_label = gen.new_label("for_body")
        update_label = gen.new_label("for_update")
        end_label = gen.new_label("for_end")
        
        # Initializer
        if stmt.initializer:
            init_ir, _ = self._generate_statement(stmt.initializer, gen)
            if init_ir:
                lines.append(init_ir)
        
        # Jump to condition check
        lines.append(f"  br label %{cond_label}")
        
        # Condition block
        lines.append(f"{cond_label}:")
        if stmt.condition:
            cond_result = self._generate_expr(stmt.condition, gen)
            
            # Emit any instructions generated by the condition expression
            if gen.current_block_lines:
                lines.extend(gen.current_block_lines)
                gen.current_block_lines = []
            
            cond_temp = self._cond_as_i1(cond_result, gen, lines)
            lines.append(f"  br i1 {cond_temp}, label %{body_label}, label %{end_label}")
        else:
            # No condition = infinite loop (break to exit)
            lines.append(f"  br label %{body_label}")
        
        # Body block
        lines.append(f"{body_label}:")
        for body_stmt in stmt.body:
            stmt_ir, _ = self._generate_statement(body_stmt, gen)
            if stmt_ir:
                lines.append(stmt_ir)
        lines.append(f"  br label %{update_label}")
        
        # Update block
        lines.append(f"{update_label}:")
        if stmt.update:
            update_ir, _ = self._generate_statement(stmt.update, gen)
            if update_ir:
                lines.append(update_ir)
        lines.append(f"  br label %{cond_label}")
        
        # End block
        lines.append(f"{end_label}:")
        
        return "\n".join(lines)
    
    def _generate_expr(self, expr: ASTNode, gen: LLVMGenerator) -> str:
        """Generate LLVM IR for an expression and return the result register/value"""
        
        if expr.type == NodeType.NUMBER_LITERAL:
            # Return the literal value directly
            return str(expr.value)
        
        elif expr.type == NodeType.STRING_LITERAL:
            # Create string constant and return pointer
            str_name = gen.add_string_constant(expr.value)
            length = len(expr.value) + 1
            temp = gen.new_temp()
            # Get pointer to the string constant
            # Note: This returns a pointer expression that can be passed to printf
            # The getelementptr syntax requires 'inbounds' and parentheses
            return f"getelementptr inbounds ([{length} x i8], [{length} x i8]* {str_name}, i64 0, i64 0)"
        
        elif expr.type == NodeType.BOOLEAN_LITERAL:
            return "1" if expr.value else "0"
        
        elif expr.type == NodeType.NONE_LITERAL:
            return "0"
        
        elif expr.type == NodeType.IDENTIFIER:
            # Load the variable value from its address
            var_name = expr.name
            var_type = gen.var_types.get(var_name, "i64")
            temp = gen.new_temp()
            # Track the type of this temporary
            gen.temp_types[temp] = var_type
            
            # Determine if this is a global or local variable
            if var_name in gen.global_vars:
                # Global variable - use @ prefix
                gen.current_block_lines.append(f"  {temp} = load {var_type}, {var_type}* @{var_name}")
            elif f"{var_name}_addr" in gen.var_types:
                # Load from the parameter's .addr alloca
                gen.current_block_lines.append(f"  {temp} = load {var_type}, {var_type}* %{var_name}.addr")
            elif var_name in gen.local_vars:
                # Local variable - use % prefix
                gen.current_block_lines.append(f"  {temp} = load {var_type}, {var_type}* %{gen.local_regs.get(var_name, var_name)}")
            else:
                # Unknown - assume local (will fail at LLVM compile time if wrong)
                gen.current_block_lines.append(f"  {temp} = load {var_type}, {var_type}* %{gen.local_regs.get(var_name, var_name)}")
            return temp
        
        elif expr.type == NodeType.BINARY_EXPRESSION:
            return self._generate_binary_expr(expr, gen)
        
        elif expr.type == NodeType.UNARY_EXPRESSION:
            return self._generate_unary_expr(expr, gen)
        
        elif expr.type == NodeType.FUNCTION_CALL:
            return self._generate_call_expr(expr, gen)
        
        elif expr.type == NodeType.ARRAY_LITERAL:
            # Simplified: allocate array on stack and return pointer
            return self._generate_array_literal(expr, gen)
        
        elif expr.type == NodeType.CAST_EXPRESSION:
            return self._generate_cast_expr(expr, gen)
        
        elif expr.type == NodeType.ARRAY_INDEX:
            return self._generate_array_index(expr, gen)

        # Default fallback
        return "0"
    
    def _generate_binary_expr(self, expr: BinaryExpressionNode, gen: LLVMGenerator) -> str:
        """Generate binary expression with proper SSA form - returns instruction + result register"""
        # Generate operands (these may emit instructions via gen.current_block_lines)
        left = self._generate_expr(expr.left, gen)
        right = self._generate_expr(expr.right, gen)
        op = expr.operator
        
        # Determine operand type from:
        # 1. Temporary register types (if left/right are temps from loads)
        # 2. Variable types (if left/right are direct variable refs)
        # 3. Default to i64
        op_type = "i64"  # Default fallback
        
        if left.startswith('%') and left in gen.temp_types:
            op_type = gen.temp_types[left]
        elif right.startswith('%') and right in gen.temp_types:
            op_type = gen.temp_types[right]
        elif hasattr(expr.left, 'name') and expr.left.name in gen.var_types:
            op_type = gen.var_types[expr.left.name]
        elif hasattr(expr.right, 'name') and expr.right.name in gen.var_types:
            op_type = gen.var_types[expr.right.name]
        
        # Handle logical operators specially
        if op in ("and", "or", "&&", "||"):
            # Convert to i1 (boolean). Is een operand al i1 (bv. load van een
            # bool-global of een direct bool-var), gebruik hem dan direct —
            # een `icmp ne i64` op een i1-waarde is een LLVM type-error.
            lty = self._operand_type(left, gen)
            if lty == "i1":
                left_bool = left
            else:
                left_bool = gen.new_temp()
                gen.current_block_lines.append(f"  {left_bool} = icmp ne {lty} {left}, 0")
            rty = self._operand_type(right, gen)
            if rty == "i1":
                right_bool = right
            else:
                right_bool = gen.new_temp()
                gen.current_block_lines.append(f"  {right_bool} = icmp ne {rty} {right}, 0")
            bool_result = gen.new_temp()
            result_temp = gen.new_temp()
            
            llvm_op = "and" if op in ("and", "&&") else "or"
            
            gen.current_block_lines.append(f"  {bool_result} = {llvm_op} i1 {left_bool}, {right_bool}")
            gen.current_block_lines.append(f"  {result_temp} = zext i1 {bool_result} to i64")
            return result_temp
        
        # Get the LLVM operation
        llvm_op, result_type = gen.get_llvm_op(op, op_type)
        
        if op in ("<", ">", "<=", ">=", "==", "!="):
            # Comparison returns i1, extend to i64
            cmp_temp = gen.new_temp()
            result_temp = gen.new_temp()
            
            # Handle null pointer comparisons - use 'null' instead of '0' for pointer types
            right_val = right
            if op_type.endswith("*") and right == "0":
                right_val = "null"
            
            gen.current_block_lines.append(f"  {cmp_temp} = {llvm_op} {op_type} {left}, {right_val}")
            gen.current_block_lines.append(f"  {result_temp} = zext i1 {cmp_temp} to i64")
            gen.temp_types[result_temp] = "i64"  # Result is always i64 after zext
            return result_temp
        else:
            # Arithmetic operation
            result_temp = gen.new_temp()
            gen.current_block_lines.append(f"  {result_temp} = {llvm_op} {op_type} {left}, {right}")
            gen.temp_types[result_temp] = op_type  # Result has same type as operands
            return result_temp
    
    def _generate_unary_expr(self, expr: UnaryExpressionNode, gen: LLVMGenerator) -> str:
        """Generate unary expression - emits instructions and returns result register"""
        operand = self._generate_expr(expr.operand, gen)
        op = expr.operator
        
        result_temp = gen.new_temp()
        
        if op == "-":
            # Negation
            gen.current_block_lines.append(f"  {result_temp} = sub i64 0, {operand}")
            return result_temp
        elif op in ("!", "not"):
            # Logical not. Operand-type volgen: een i1-waarde (bool-global,
            # bool-var, icmp-resultaat) moet met `icmp eq i1` getest worden —
            # hardcode `icmp eq i64` is een LLVM type-error op i1-operands.
            oty = self._operand_type(operand, gen)
            cmp_temp = gen.new_temp()
            gen.current_block_lines.append(f"  {cmp_temp} = icmp eq {oty} {operand}, 0")
            gen.current_block_lines.append(f"  {result_temp} = zext i1 {cmp_temp} to i64")
            return result_temp
        elif op == "~":
            # Bitwise not
            gen.current_block_lines.append(f"  {result_temp} = xor i64 {operand}, -1")
            return result_temp
        
        return operand
    
    def _cond_as_i1(self, cond_result: str, gen: LLVMGenerator, lines: List[str]) -> str:
        """internal-ref: vertaal een branch-conditie naar i1.

        Is de conditie al i1 (bv. load van een i1-global of icmp-resultaat
        dat direct als cond-temp dient), gebruik hem dan direct — een
        `trunc i64 %tN to i1` op een i1-waarde is een LLVM type-error.
        Anders: trunc vanuit i64 (legacy flat-i64 conventie).
        """
        if gen.temp_types.get(cond_result) == 'i1':
            return cond_result
        cond_temp = gen.new_temp()
        lines.append(f"  {cond_temp} = trunc i64 {cond_result} to i1")
        return cond_temp

    def _generate_member_call_expr(self, expr: FunctionCallNode, gen: LLVMGenerator) -> str:
        """internal-ref: call via fn-type struct-veld -> indirecte LLVM-call.

        Resolueert de struct via de ruwe NC-annotatie van het object, haalt
        de fn-signature uit de veld-annotatie (`fn(a, b) -> r`) en emit-t:
        bitcast/inttoptr object-ptr -> %struct.X* -> GEP veld -> load fn-ptr
        -> `call ret %fp(args)`. Bij niet-resolueerbaar object: geen call
        (valid IR, callback-overslag gedocumenteerd als bekende beperking).
        """
        callee = expr.callee
        field_name = callee.field_name
        obj = callee.object

        struct_name = None
        if obj.type == NodeType.IDENTIFIER:
            raw_ann = gen.var_anns.get(obj.name, "") or ""
            base = raw_ann.lstrip("*^").strip()
            if base in gen.struct_layouts:
                struct_name = base
        if struct_name is None:
            # fallback: uniek struct met díé fn-veld
            cands = [s for s, layout in gen.struct_layouts.items() if field_name in layout]
            if len(cands) == 1:
                struct_name = cands[0]
        if struct_name is None:
            return "0"

        obj_reg = self._generate_expr(obj, gen)
        reg_ty = gen.temp_types.get(obj_reg, "i64")
        st = f"%struct.{struct_name}"

        if reg_ty.endswith("*"):
            if reg_ty != st + "*":
                cast = gen.new_temp()
                gen.current_block_lines.append(f"  {cast} = bitcast {reg_ty} {obj_reg} to {st}*")
                sp = cast
            else:
                sp = obj_reg
        else:
            cast = gen.new_temp()
            gen.current_block_lines.append(f"  {cast} = inttoptr i64 {obj_reg} to {st}*")
            sp = cast

        raw_field_ann = gen.struct_field_anns.get(struct_name, {}).get(field_name, "") or ""
        m = re.match(r"^\s*fn\s*\((.*?)\)\s*->\s*(.+?)\s*$", raw_field_ann)
        if m:
            arg_anns = [a.strip() for a in m.group(1).split(",") if a.strip()]
            ret_ann = m.group(2).strip()
        else:
            arg_anns, ret_ann = [], "void"
        arg_ll = [gen.map_type(a) for a in arg_anns]
        ret_ll = gen.map_type(ret_ann)
        fnty = f"{ret_ll} ({', '.join(arg_ll)})*"
        field_ll = gen.struct_field_types[struct_name][field_name]

        idx = gen.struct_layouts[struct_name][field_name]
        gep = gen.new_temp()
        gen.current_block_lines.append(f"  {gep} = getelementptr {st}, {st}* {sp}, i64 0, i32 {idx}")
        gepc = gep
        if field_ll != fnty:
            gepc = gen.new_temp()
            gen.current_block_lines.append(f"  {gepc} = bitcast {field_ll}* {gep} to {fnty}*")
        fp = gen.new_temp()
        gen.current_block_lines.append(f"  {fp} = load {fnty}, {fnty}* {gepc}")

        arg_parts = []
        for i, arg in enumerate(expr.arguments):
            val = self._generate_expr(arg, gen)
            val_ty = gen.temp_types.get(val, "i64")
            sig_ty = arg_ll[i] if i < len(arg_ll) else val_ty
            if sig_ty.endswith("*") and not val_ty.endswith("*"):
                conv = gen.new_temp()
                gen.current_block_lines.append(f"  {conv} = inttoptr i64 {val} to {sig_ty}")
                val = conv
            elif not sig_ty.endswith("*") and sig_ty != "void" and val_ty.endswith("*"):
                conv = gen.new_temp()
                gen.current_block_lines.append(f"  {conv} = ptrtoint {val_ty} {val} to {sig_ty}")
                val = conv
            arg_parts.append(f"{sig_ty} {val}")

        args_str = ", ".join(arg_parts)
        if ret_ll == "void":
            gen.current_block_lines.append(f"  call void {fp}({args_str})")
            return "0"
        rt = gen.new_temp()
        gen.current_block_lines.append(f"  {rt} = call {ret_ll} {fp}({args_str})")
        gen.temp_types[rt] = ret_ll
        return rt

    def _generate_call_expr(self, expr: FunctionCallNode, gen: LLVMGenerator) -> str:
        """Generate function call expression - emits instructions and returns result register"""
        # internal-ref: callee via fn-type struct-veld (bv. future.success_callback(x))
        # -> indirecte call met de fn-type-signature; een directe `call @unknown`
        # is invalid IR (undefined symbol) en brak de binary-link.
        if expr.callee.type == NodeType.FIELD_ACCESS:
            return self._generate_member_call_expr(expr, gen)
        # Get function name
        if expr.callee.type == NodeType.IDENTIFIER:
            func_name = expr.callee.name
        else:
            # Complex callee (method call, etc.) - simplified
            func_name = "unknown"
        
        # Get function signature if available
        func_sig = gen.function_signatures.get(func_name)
        return_type = "i64"  # Default
        param_types = []
        if func_sig:
            return_type, param_types = func_sig
        
        # Generate arguments with proper types
        arg_parts = []
        for i, arg in enumerate(expr.arguments):
            arg_result = self._generate_expr(arg, gen)
            
            # Determine arg type based on function signature or expression type
            if i < len(param_types):
                # Use function signature type
                arg_type = param_types[i]
                # internal-ref: pointer-param coerce. Letterlijke 0 (null-literal)
                # op een pointer-param is invalid IR (`i8* 0`, clang: integer
                # constant must have integer type) -> `null`. Pointer-operand
                # met ander pointertype -> bitcast; i64-operand -> inttoptr.
                if arg_type.endswith("*"):
                    if arg_result == "0" or arg_result == "null":
                        arg_result = "null"
                    else:
                        oty = self._operand_type(arg_result, gen)
                        if oty.endswith("*") and oty != arg_type:
                            conv = gen.new_temp()
                            gen.current_block_lines.append(f"  {conv} = bitcast {oty} {arg_result} to {arg_type}")
                            gen.temp_types[conv] = arg_type
                            arg_result = conv
                        elif oty == "i64" and arg_result.startswith("%"):
                            conv = gen.new_temp()
                            gen.current_block_lines.append(f"  {conv} = inttoptr i64 {arg_result} to {arg_type}")
                            gen.temp_types[conv] = arg_type
                            arg_result = conv
                    arg_parts.append(f"{arg_type} {arg_result}")
                else:
                    arg_parts.append(f"{arg_type} {arg_result}")
            elif arg.type == NodeType.STRING_LITERAL:
                # String literals are i8* (pointer)
                length = len(arg.value) + 1
                arg_parts.append(f"i8* {arg_result}")
            elif arg.type == NodeType.BOOLEAN_LITERAL:
                arg_parts.append(f"i1 {arg_result}")
            else:
                # Default to i64
                arg_parts.append(f"i64 {arg_result}")
        
        args_str = ", ".join(arg_parts)
        
        # Handle libc free: declare is `declare void @free(i8*)`. NC-args
        # komen als i8*-ptr (via `as *void`-cast, inttoptr) of als ruwe i64
        # (veld-ref) — coerce naar i8* anders is de call een type-error.
        if func_name == "free":
            arg_reg = arg_parts[0].split(" ", 1)[1] if arg_parts else "null"
            arg_ty = gen.temp_types.get(arg_reg, "")
            if not arg_ty.endswith("*"):
                conv = gen.new_temp()
                gen.current_block_lines.append(f"  {conv} = inttoptr i64 {arg_reg} to i8*")
                arg_reg = conv
            gen.current_block_lines.append(f"  call void @free(i8* {arg_reg})")
            return "0"
        
        # Handle printf specially (variadic)
        if func_name == "printf":
            result_temp = gen.new_temp()
            gen.current_block_lines.append(f"  {result_temp} = call i32 (i8*, ...) @printf({args_str})")
            gen.temp_types[result_temp] = "i32"
            return result_temp

        # Handle builtin print: lower to printf. `print` is a VM-stdlib
        # builtin (stdlib.py print_stdout) but native codegen had no @print
        # implementation, so every print() failed to link (undefined @print).
        if func_name == "print":
            fmt_chars = []
            value_parts = []
            supported = True
            for i, arg in enumerate(expr.arguments):
                arg_val = arg_parts[i].split(" ", 1)[1]
                if arg.type == NodeType.STRING_LITERAL:
                    fmt_chars.append("%s")
                    value_parts.append(arg_parts[i])
                elif arg.type == NodeType.BOOLEAN_LITERAL:
                    zt = gen.new_temp()
                    gen.current_block_lines.append(f"  {zt} = zext i1 {arg_val} to i64")
                    value_parts.append(f"i64 {zt}")
                    fmt_chars.append("%lld")
                elif arg.type == NodeType.NUMBER_LITERAL and isinstance(arg.value, int):
                    fmt_chars.append("%lld")
                    value_parts.append(f"i64 {arg_val}")
                else:
                    # Type from the generating expression, if known
                    atype = gen.temp_types.get(arg_val.lstrip('%')) if arg_val.startswith('%') else None
                    if atype == "i64" or (atype in ("i32", "i8")):
                        fmt_chars.append("%lld")
                        value_parts.append(f"i64 {arg_val}")
                    elif atype == "double":
                        fmt_chars.append("%f")
                        value_parts.append(f"double {arg_val}")
                    elif atype == "i8*":
                        fmt_chars.append("%s")
                        value_parts.append(f"i8* {arg_val}")
                    else:
                        supported = False
                        break
            if supported:
                fmt_str = " ".join(fmt_chars) + "\n"
                fmt_name = gen.add_string_constant(fmt_str)
                flen = len(fmt_str) + 1
                fmt_ptr = (f"getelementptr inbounds ([{flen} x i8], "
                           f"[{flen} x i8]* {fmt_name}, i64 0, i64 0)")
                result_temp = gen.new_temp()
                call_args = ", ".join(["i8* " + fmt_ptr] + value_parts)
                gen.current_block_lines.append(
                    f"  {result_temp} = call i32 (i8*, ...) @printf({call_args})")
                gen.temp_types[result_temp] = "i32"
                return result_temp
            # Unsupported print arg: fall through to the plain @print call
            # below (clear undefined-symbol error at link time, same as before).
        
        # Handle void return type - no result register
        if return_type == "void":
            gen.current_block_lines.append(f"  call void @{func_name}({args_str})")
            return "0"  # Return dummy value for void calls
        
        # Regular function call with return value
        result_temp = gen.new_temp()
        gen.current_block_lines.append(f"  {result_temp} = call {return_type} @{func_name}({args_str})")
        gen.temp_types[result_temp] = return_type
        return result_temp
    
    def _generate_array_literal(self, expr: ArrayLiteralNode, gen: LLVMGenerator) -> str:
        """Generate array literal - simplified stack allocation"""
        if not expr.elements:
            return "0"  # Null pointer for empty array
        
        # Calculate size
        num_elements = len(expr.elements)
        element_size = 8  # i64 = 8 bytes
        total_size = num_elements * element_size
        
        # Allocate memory
        ptr_temp = gen.new_temp()
        gen.current_block_lines.append(f"  {ptr_temp} = call i8* @malloc(i64 {total_size})")
        
        # Cast to i64*
        arr_temp = gen.new_temp()
        gen.current_block_lines.append(f"  {arr_temp} = bitcast i8* {ptr_temp} to i64*")
        
        # Store each element
        for i, elem in enumerate(expr.elements):
            elem_result = self._generate_expr(elem, gen)
            # Emit any instructions generated by the element expression
            if gen.current_block_lines:
                pass  # Already emitted
            elem_ptr = gen.new_temp()
            gen.current_block_lines.append(f"  {elem_ptr} = getelementptr i64, i64* {arr_temp}, i64 {i}")
            gen.current_block_lines.append(f"  store i64 {elem_result}, i64* {elem_ptr}")
        
        # Return the array pointer (as i64 for simplicity)
        result_temp = gen.new_temp()
        gen.current_block_lines.append(f"  {result_temp} = ptrtoint i64* {arr_temp} to i64")
        
        return result_temp
    
    def _generate_cast_expr(self, expr: ASTNode, gen: LLVMGenerator) -> str:
        """Generate type cast expression"""
        operand = self._generate_expr(expr.operand, gen)
        target_type = gen.map_type(expr.target_type)
        result_temp = gen.new_temp()
        
        if target_type == "i64":
            # internal-ref: cast-bron type bewaken. Een pointer (bv.
            # `new_arr as int64` voor pointer-arith) is ptrtoint, een echte
            # i32 is sext, een i64 is een no-op. Blind `sext i32 <ptr> to
            # i64` is een LLVM type-error (async_runtime.nc timer-functies).
            oty = self._operand_type(operand, gen)
            if oty.endswith("*"):
                gen.current_block_lines.append(f"  {result_temp} = ptrtoint {oty} {operand} to i64")
            elif oty == "i64":
                gen.current_block_lines.append(f"  {result_temp} = add i64 {operand}, 0")
            else:
                gen.current_block_lines.append(f"  {result_temp} = sext i32 {operand} to i64")
            return result_temp
        elif target_type == "i32":
            gen.current_block_lines.append(f"  {result_temp} = trunc i64 {operand} to i32")
            return result_temp
        elif target_type == "f64":
            gen.current_block_lines.append(f"  {result_temp} = sitofp i64 {operand} to double")
            return result_temp
        elif target_type == "i1":
            # Al i1? Dan is er niets te doen (icmp ne i64 op i1 = type-error).
            if self._operand_type(operand, gen) == "i1":
                return operand
            gen.current_block_lines.append(f"  {result_temp} = icmp ne i64 {operand}, 0")
            return result_temp
        elif target_type.endswith("*"):
            # internal-ref: cast naar pointer-type (bv. `alloc(n) as *AsyncTask`).
            # i64-waarde (alloc-result) -> inttoptr; pointer -> pointer bitcast.
            oty = self._operand_type(operand, gen)
            if oty == target_type:
                return operand
            if oty == "i64":
                gen.current_block_lines.append(
                    f"  {result_temp} = inttoptr i64 {operand} to {target_type}")
                gen.temp_types[result_temp] = target_type
                return result_temp
            if oty.endswith("*"):
                gen.current_block_lines.append(
                    f"  {result_temp} = bitcast {oty} {operand} to {target_type}")
                gen.temp_types[result_temp] = target_type
                return result_temp
        
        return operand
    
    def _operand_type(self, operand: str, gen: "LLVMGenerator") -> str:
        """internal-ref: type van een reeds-genererde operand (temp of literal)."""
        if operand.startswith("%"):
            return gen.temp_types.get(operand, "i64")
        return "i64"
    
    def _generate_array_index(self, expr, gen: LLVMGenerator) -> str:
        """Generate array index expression - load element from array"""
        # Get array pointer (stored as i64)
        array_val = self._generate_expr(expr.array, gen)

        # internal-ref: de array-basis kan al een pointer zijn (bv. `let new_arr:
        # *int64 = alloc(n) as *int64` — de identifier-load levert dan i64*,
        # geregistreerd in temp_types). Blind `inttoptr i64` op een pointer-
        # operand is een LLVM type-error (clang: '%t31' defined with type
        # 'ptr' but expected 'i64'). Pointer -> direct gebruiken (bitcast bij
        # een ander pointertype); echte i64 -> inttoptr.
        oty = self._operand_type(array_val, gen)
        arr_ptr = gen.new_temp()
        if oty == "i64*":
            arr_ptr = array_val
        elif oty.endswith("*"):
            gen.current_block_lines.append(f"  {arr_ptr} = bitcast {oty} {array_val} to i64*")
            gen.temp_types[arr_ptr] = "i64*"
        else:
            gen.current_block_lines.append(f"  {arr_ptr} = inttoptr i64 {array_val} to i64*")
            gen.temp_types[arr_ptr] = "i64*"
        
        # Generate index
        index_val = self._generate_expr(expr.index, gen)
        
        # Get element pointer
        elem_ptr = gen.new_temp()
        gen.current_block_lines.append(f"  {elem_ptr} = getelementptr i64, i64* {arr_ptr}, i64 {index_val}")
        
        # Load the element
        result_temp = gen.new_temp()
        gen.current_block_lines.append(f"  {result_temp} = load i64, i64* {elem_ptr}")
        
        return result_temp
    
    def _compile_to_native(self, llvm_ir: str, source_name: str) -> Optional[str]:
        """Compile LLVM IR to native executable"""
        # Prefer clang-only compilation (works on Windows without llc.exe)
        if self.options.clang_path:
            return self._compile_to_native_clang_only(llvm_ir, source_name)
        
        # Fallback to llc + clang (requires llc.exe)
        if self.options.llc_path:
            return self._compile_to_native_llc_clang(llvm_ir, source_name)
        
        return None
    
    def _find_runtime_dir(self) -> Optional[str]:
        """Find the NoodleCore runtime directory"""
        # Look relative to the compiler module
        module_dir = os.path.dirname(os.path.abspath(__file__))
        # src/noodle_lang/compiler.py -> src/noodlecore/runtime/
        candidates = [
            os.path.join(module_dir, '..', 'noodlecore', 'runtime'),
            os.path.join(module_dir, '..', '..', 'src', 'noodlecore', 'runtime'),
        ]
        for candidate in candidates:
            entry = os.path.join(candidate, '_noodle_entry.c')
            runtime_o = os.path.join(candidate, 'noodle_runtime.o')
            if os.path.exists(entry) and os.path.exists(runtime_o):
                return os.path.abspath(candidate)
        return None
    
    def _compile_to_native_clang_only(self, llvm_ir: str, source_name: str) -> Optional[str]:
        """Compile LLVM IR to native using clang directly (clang can compile .ll files)"""
        base = os.path.splitext(self.options.output_file or source_name)[0]
        ll_file = f"{base}.ll"
        exe_file = f"{base}.exe" if sys.platform == "win32" else base
        
        try:
            # Write LLVM IR
            with open(ll_file, 'w') as f:
                f.write(llvm_ir)
            
            # Compile and link in one step with clang
            # clang can compile LLVM IR (.ll) files directly
            # OPT-004: -march=native for AVX2 autovectorization
            clang_args = [
                self.options.clang_path,
                ll_file,
                "-o", exe_file,
                f"-O{self.options.optimization_level}",
                "-march=native"
            ]
            
            # Link with NoodleCore runtime if available (needed for NIR pipeline)
            runtime_dir = self._find_runtime_dir()
            if runtime_dir:
                entry_c = os.path.join(runtime_dir, '_noodle_entry.c')
                runtime_o = os.path.join(runtime_dir, 'noodle_runtime.o')
                lib_rt = os.path.join(runtime_dir, 'libnoodle_rt.a')
                
                if os.path.exists(entry_c):
                    clang_args.append(entry_c)
                if os.path.exists(runtime_o):
                    clang_args.append(runtime_o)
                elif os.path.exists(lib_rt):
                    clang_args.append(lib_rt)
                clang_args.extend(["-Wl,--allow-multiple-definition"])
            
            if sys.platform != "win32":
                clang_args.extend(["-lm", "-lpthread", "-ldl"])
            
            result = subprocess.run(clang_args, check=True, capture_output=True, text=True)
            
            # Cleanup intermediate file
            os.remove(ll_file)
            
            return exe_file
            
        except subprocess.CalledProcessError as e:
            error_msg = e.stderr or e.stdout or str(e)
            # Use RuntimeError instead of CompilationError (requires SourceLocation)
            raise RuntimeError(f"Native compilation failed: {error_msg}")
        except Exception as e:
            raise RuntimeError(f"Compilation error: {e}")
    
    def _compile_to_native_llc_clang(self, llvm_ir: str, source_name: str) -> Optional[str]:
        """Compile LLVM IR to native using llc + clang (traditional approach)"""
        base = os.path.splitext(self.options.output_file or source_name)[0]
        ll_file = f"{base}.ll"
        obj_file = f"{base}.o" if sys.platform != "win32" else f"{base}.obj"
        exe_file = f"{base}.exe" if sys.platform == "win32" else base
        
        try:
            # Write LLVM IR
            with open(ll_file, 'w') as f:
                f.write(llvm_ir)
            
            # Compile to object — OPT-004: -O3 for autovectorization
            llc_args = [self.options.llc_path, "-filetype=obj", "-O3", ll_file, "-o", obj_file]
            subprocess.run(llc_args, check=True, capture_output=True)
            
            # Link to executable — OPT-004: -march=native for AVX2
            clang_args = [self.options.clang_path, obj_file, "-o", exe_file, "-march=native"]
            if sys.platform != "win32":
                clang_args.append("-lm")
            subprocess.run(clang_args, check=True, capture_output=True)
            
            # Cleanup intermediate files
            os.remove(ll_file)
            os.remove(obj_file)
            
            return exe_file
            
        except subprocess.CalledProcessError as e:
            raise CompilationError(f"Native compilation failed: {e.stderr.decode()}")
        except Exception as e:
            raise CompilationError(f"Compilation error: {e}")


def compile_source(source: str, output: Optional[str] = None) -> CompilationResult:
    """Convenience function to compile source"""
    options = CompilerOptions(output_file=output)
    compiler = NoodleCompiler(options)
    return compiler.compile(source)


def compile_file(filepath: str, output: Optional[str] = None) -> CompilationResult:
    """Convenience function to compile a file"""
    options = CompilerOptions(output_file=output)
    compiler = NoodleCompiler(options)
    return compiler.compile_file(filepath)


# CLI entry point
def main():
    import argparse
    
    parser = argparse.ArgumentParser(description="NoodleCore Compiler")
    parser.add_argument("input", help="Input .nc file")
    parser.add_argument("-o", "--output", help="Output file")
    parser.add_argument("-O", "--optimize", type=int, default=2, help="Optimization level (0-3)")
    parser.add_argument("--emit-llvm", action="store_true", help="Emit LLVM IR only")
    parser.add_argument("-v", "--verbose", action="store_true", help="Verbose output")
    
    args = parser.parse_args()
    
    options = CompilerOptions(
        output_file=args.output,
        emit_llvm_ir=args.emit_llvm,
        emit_executable=not args.emit_llvm,
        optimization_level=args.optimize
    )
    
    compiler = NoodleCompiler(options)
    result = compiler.compile_file(args.input)
    
    if result.success:
        print("Compilation successful!")
        if result.output_file:
            print(f"Output: {result.output_file}")
        if args.verbose:
            print(f"Stats: {result.stats}")
        if args.emit_llvm and result.llvm_ir:
            print(result.llvm_ir)
    else:
        print("Compilation failed!")
        for error in result.errors:
            print(f"  Error: {error}")
        sys.exit(1)


if __name__ == "__main__":
    main()
