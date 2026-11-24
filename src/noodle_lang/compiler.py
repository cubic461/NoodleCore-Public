#!/usr/bin/env python3
"""
NoodleCore Compiler - Complete Pipeline
Lexer -> Parser -> TypeChecker -> NIR -> LLVM -> Native

Copyright (c) 2025-2026 Michael van Erp. All rights reserved.
Licensed under the PolyForm Noncommercial License 1.0.0.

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
        self.struct_layouts: Dict[str, Dict[str, int]] = {}  # struct_name -> {field_name: index}
        self.struct_field_types: Dict[str, Dict[str, str]] = {}  # struct_name -> {field_name: llvm_type}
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
        return f'%struct.{struct_name} = type {{ {field_str} }}'

    def _generate_global_var(self, stmt: LetStatementNode, gen: LLVMGenerator) -> str:
        """Generate LLVM IR for a global variable"""
        var_name = stmt.name
        var_type = gen.map_type(stmt.type_annotation)
        
        # Track global variable type and mark it as global
        gen.var_types[var_name] = var_type
        gen.global_vars.add(var_name)
        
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
        gen.temp_types = {}  # Reset temp types for new function
        gen.current_block_lines = []  # Clear instruction buffer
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
                lines.append("  ret i32 0")
            elif return_type == "void":
                lines.append("  ret void")
            else:
                lines.append(f"  ret {llvm_return} 0")
        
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
            return self._generate_while(stmt, gen), False
        
        elif stmt.type == NodeType.FOR_STATEMENT:
            return self._generate_for(stmt, gen), False
        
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
                        
                        # Store the result - check if global or local
                        if var_name in gen.global_vars:
                            lines.append(f"  store {var_type} {value_result}, {var_type}* @{var_name}")
                        else:
                            lines.append(f"  store {var_type} {value_result}, {var_type}* %{var_name}")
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
        lines.append(f"  ret {llvm_type} {result}")
        
        return "\n".join(lines)
    
    def _generate_let(self, stmt: LetStatementNode, gen: LLVMGenerator) -> str:
        """Generate let statement (variable declaration)"""
        var_name = stmt.name
        var_type = gen.map_type(stmt.type_annotation)
        
        # Track variable type and mark as local
        gen.var_types[var_name] = var_type
        gen.local_vars.add(var_name)
        
        lines = []
        
        # Allocate space for the variable
        lines.append(f"  %{var_name} = alloca {var_type}")
        
        # Generate initializer if present
        if stmt.initializer:
            init_result = self._generate_expr(stmt.initializer, gen)
            # Emit any instructions generated by the expression
            if gen.current_block_lines:
                lines.extend(gen.current_block_lines)
                gen.current_block_lines = []
            lines.append(f"  store {var_type} {init_result}, {var_type}* %{var_name}")
        else:
            # Zero-initialize
            lines.append(f"  store {var_type} 0, {var_type}* %{var_name}")
        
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
        
        # Determine if global or local
        if var_name in gen.global_vars:
            lines.append(f"  store {var_type} {value_result}, {var_type}* @{var_name}")
        else:
            lines.append(f"  store {var_type} {value_result}, {var_type}* %{var_name}")
        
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
        
        cond_temp = gen.new_temp()
        lines.append(f"  {cond_temp} = trunc i64 {cond_result} to i1")
        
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
    
    def _generate_while(self, stmt: WhileStatementNode, gen: LLVMGenerator) -> str:
        """Generate while loop with proper control flow"""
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
        
        cond_temp = gen.new_temp()
        lines.append(f"  {cond_temp} = trunc i64 {cond_result} to i1")
        lines.append(f"  br i1 {cond_temp}, label %{body_label}, label %{end_label}")
        
        # Body block
        lines.append(f"{body_label}:")
        for body_stmt in stmt.body:
            stmt_ir, _ = self._generate_statement(body_stmt, gen)
            if stmt_ir:
                lines.append(stmt_ir)
        lines.append(f"  br label %{cond_label}")
        
        # End block
        lines.append(f"{end_label}:")
        
        return "\n".join(lines)
    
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
            
            cond_temp = gen.new_temp()
            lines.append(f"  {cond_temp} = trunc i64 {cond_result} to i1")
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
                gen.current_block_lines.append(f"  {temp} = load {var_type}, {var_type}* %{var_name}")
            else:
                # Unknown - assume local (will fail at LLVM compile time if wrong)
                gen.current_block_lines.append(f"  {temp} = load {var_type}, {var_type}* %{var_name}")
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
            # Convert to i1 (boolean)
            left_bool = gen.new_temp()
            right_bool = gen.new_temp()
            bool_result = gen.new_temp()
            result_temp = gen.new_temp()
            
            llvm_op = "and" if op in ("and", "&&") else "or"
            
            gen.current_block_lines.append(f"  {left_bool} = icmp ne i64 {left}, 0")
            gen.current_block_lines.append(f"  {right_bool} = icmp ne i64 {right}, 0")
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
            # Logical not
            cmp_temp = gen.new_temp()
            gen.current_block_lines.append(f"  {cmp_temp} = icmp eq i64 {operand}, 0")
            gen.current_block_lines.append(f"  {result_temp} = zext i1 {cmp_temp} to i64")
            return result_temp
        elif op == "~":
            # Bitwise not
            gen.current_block_lines.append(f"  {result_temp} = xor i64 {operand}, -1")
            return result_temp
        
        return operand
    
    def _generate_call_expr(self, expr: FunctionCallNode, gen: LLVMGenerator) -> str:
        """Generate function call expression - emits instructions and returns result register"""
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
        
        # Handle printf specially (variadic)
        if func_name == "printf":
            result_temp = gen.new_temp()
            gen.current_block_lines.append(f"  {result_temp} = call i32 (i8*, ...) @printf({args_str})")
            gen.temp_types[result_temp] = "i32"
            return result_temp
        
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
            gen.current_block_lines.append(f"  {result_temp} = sext i32 {operand} to i64")
            return result_temp
        elif target_type == "i32":
            gen.current_block_lines.append(f"  {result_temp} = trunc i64 {operand} to i32")
            return result_temp
        elif target_type == "f64":
            gen.current_block_lines.append(f"  {result_temp} = sitofp i64 {operand} to double")
            return result_temp
        elif target_type == "i1":
            gen.current_block_lines.append(f"  {result_temp} = icmp ne i64 {operand}, 0")
            return result_temp
        
        return operand
    
    def _generate_array_index(self, expr, gen: LLVMGenerator) -> str:
        """Generate array index expression - load element from array"""
        # Get array pointer (stored as i64)
        array_val = self._generate_expr(expr.array, gen)
        
        # Convert back to i64* pointer
        arr_ptr = gen.new_temp()
        gen.current_block_lines.append(f"  {arr_ptr} = inttoptr i64 {array_val} to i64*")
        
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
