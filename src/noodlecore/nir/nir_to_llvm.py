# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-NC-1.0.0
# -*- coding: utf-8 -*-
"""
NIR to LLVM IR Converter

This module provides the main pipeline for converting NIR (Noodle Intermediate
Representation) to LLVM IR, and optionally to native machine code.

Pipeline:
    NIR Source -> Parser -> NIR AST -> Optimizer -> LLVM IR Generator -> LLVM IR
                                                                              |
                                                                              v
                                                                     Native Code (via llvmlite)

Usage:
    from noodlecore.nir.nir_to_llvm import NIRToLLVMConverter

    # Create converter
    converter = NIRToLLVMConverter(opt_level=2)

    # Convert NIR source to LLVM IR
    llvm_ir = converter.convert(nir_source)

    # Or compile to native and execute
    result = converter.compile_and_run(nir_source, "main", arg1, arg2)

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from typing import Any, Optional, Union
from dataclasses import dataclass
import time
import logging

# Local imports
from .lexer import NIRLexer, LexerError
from .parser import NIRParser, Module as ParserModule
from .ast import NIRModule
from .ast_adapter import adapt_module
from .optimizer import optimize_module, OptimizationStats
from .llvm_generator import LLVMIRGenerator

# Check LLVM availability
try:
    from llvmlite import binding as llvm, ir as llvm_ir

    LLVM_AVAILABLE = True
except ImportError:
    LLVM_AVAILABLE = False
    llvm = None
    llvm_ir = None

logger = logging.getLogger(__name__)


# ============================================================================
# Exceptions
# ============================================================================


class NIRToLLVMError(Exception):
    """Base exception for NIR to LLVM conversion errors."""

    pass


class ParseError(NIRToLLVMError):
    """Error during NIR parsing."""

    pass


class OptimizationError(NIRToLLVMError):
    """Error during optimization."""

    pass


class CodeGenerationError(NIRToLLVMError):
    """Error during LLVM IR generation."""

    pass


class VerificationError(NIRToLLVMError):
    """Error during LLVM IR verification."""

    pass


class CompilationError(NIRToLLVMError):
    """Error during native compilation."""

    pass


class ExecutionError(NIRToLLVMError):
    """Error during execution."""

    pass


# ============================================================================
# Conversion Options
# ============================================================================


@dataclass
class ConversionOptions:
    """Options for NIR to LLVM conversion."""

    opt_level: int = 2  # Optimization level (0-3)
    debug: bool = False  # Enable debug output
    verify: bool = True  # Verify LLVM IR after generation
    include_metadata: bool = True  # Include metadata in output
    target_triple: Optional[str] = None  # Target triple (None = auto)
    emit_llvm_ir: bool = True  # Emit LLVM IR text
    emit_bitcode: bool = False  # Emit LLVM bitcode
    emit_native: bool = False  # Emit native assembly/object


@dataclass
class ConversionResult:
    """Result of NIR to LLVM conversion."""

    llvm_ir: Optional[str] = None  # LLVM IR text
    bitcode: Optional[bytes] = None  # LLVM bitcode
    native_code: Optional[bytes] = None  # Native machine code
    optimization_stats: Optional[OptimizationStats] = None
    compilation_time: float = 0.0
    function_count: int = 0
    instruction_count: int = 0


@dataclass
class CompilationStats:
    """Statistics for the compilation pipeline."""

    parse_time: float = 0.0
    optimize_time: float = 0.0
    codegen_time: float = 0.0
    total_time: float = 0.0
    functions_parsed: int = 0
    blocks_parsed: int = 0
    instructions_parsed: int = 0
    optimizations_applied: int = 0

    def to_dict(self) -> dict:
        return {
            "parse_time": self.parse_time,
            "optimize_time": self.optimize_time,
            "codegen_time": self.codegen_time,
            "total_time": self.total_time,
            "functions_parsed": self.functions_parsed,
            "blocks_parsed": self.blocks_parsed,
            "instructions_parsed": self.instructions_parsed,
            "optimizations_applied": self.optimizations_applied,
        }


# ============================================================================
# Main Converter Class
# ============================================================================


class NIRToLLVMConverter:
    """
    Converts NIR to LLVM IR and optionally to native code.

    This is the main entry point for the NIR -> LLVM pipeline.

    Features:
        - NIR parsing from source code
        - Optional optimization passes
        - LLVM IR generation
        - LLVM IR verification
        - Native code compilation (requires llvmlite)
        - JIT execution (requires llvmlite)

    Example:
        >>> converter = NIRToLLVMConverter(opt_level=2)
        >>> llvm_ir = converter.convert(nir_source)
        >>> print(llvm_ir)
        ; Generated LLVM IR from NIR
        define i64 @add(i64 %x, i64 %y) {
        entry:
            %result = add i64 %x, %y
            ret i64 %result
        }
    """

    def __init__(
        self,
        opt_level: int = 2,
        debug: bool = False,
        target_triple: Optional[str] = None,
    ):
        """
        Initialize the converter.

        Args:
            opt_level: Optimization level (0-3)
            debug: Enable debug output
            target_triple: Target triple (None = auto-detect)
        """
        self.opt_level = min(max(opt_level, 0), 3)
        self.debug = debug
        self.target_triple = target_triple

        # Initialize LLVM if available
        if LLVM_AVAILABLE:
            self._init_llvm()

        # Statistics
        self.stats = CompilationStats()

        # Cache
        self._llvm_generator = LLVMIRGenerator()

    def _log(self, msg: str) -> None:
        """Log debug message."""
        if self.debug:
            logger.debug(f"[NIRToLLVM] {msg}")
            print(f"[NIRToLLVM] {msg}")

    def _init_llvm(self) -> None:
        """Initialize LLVM native target."""
        if not LLVM_AVAILABLE:
            return

        # LLVM initialization is now automatic in newer llvmlite versions
        # Only call if the methods exist (for backwards compatibility)
        if hasattr(llvm, 'initialize'):
            try:
                llvm.initialize()
            except RuntimeError:
                pass  # Deprecated, ignore
        if hasattr(llvm, 'initialize_native_target'):
            try:
                llvm.initialize_native_target()
            except RuntimeError:
                pass
        if hasattr(llvm, 'initialize_native_asmprinter'):
            try:
                llvm.initialize_native_asmprinter()
            except RuntimeError:
                pass

        self._target_triple = self.target_triple or llvm.get_default_triple()
        self._log(f"Initialized LLVM for target: {self._target_triple}")

    # ========================================================================
    # Main Conversion Methods
    # ========================================================================

    def convert(
        self,
        nir_source: str,
        opt_level: Optional[int] = None,
    ) -> str:
        """
        Convert NIR source to LLVM IR.

        This is the main entry point for conversion.

        Args:
            nir_source: NIR source code string
            opt_level: Override optimization level (None = use default)

        Returns:
            LLVM IR string

        Raises:
            ParseError: If NIR parsing fails
            OptimizationError: If optimization fails
            CodeGenerationError: If LLVM IR generation fails
        """
        start_time = time.perf_counter()

        opt_level = opt_level if opt_level is not None else self.opt_level

        try:
            # 1. Parse NIR
            self._log("Parsing NIR source...")
            parse_start = time.perf_counter()
            module = self._parse_nir(nir_source)
            self.stats.parse_time = time.perf_counter() - parse_start
            self._log(f"Parsed {len(module.functions)} functions")

            # 2. Optimize
            if opt_level > 0:
                self._log(f"Optimizing at level {opt_level}...")
                opt_start = time.perf_counter()
                module, opt_stats = optimize_module(module, level=opt_level)
                self.stats.optimize_time = time.perf_counter() - opt_start
                self.stats.optimizations_applied = (
                    opt_stats.instructions_simplified
                    + opt_stats.constants_folded
                    + opt_stats.dead_code_removed
                )
                self._log(
                    f"Optimized: {opt_stats.instructions_simplified} simplifications, "
                    f"{opt_stats.constants_folded} constants folded"
                )
            else:
                self.stats.optimize_time = 0
                self.stats.optimizations_applied = 0

            # 3. Generate LLVM IR
            self._log("Generating LLVM IR...")
            codegen_start = time.perf_counter()
            llvm_ir = self._generate_llvm_ir(module)
            self.stats.codegen_time = time.perf_counter() - codegen_start
            self._log(f"Generated {len(llvm_ir)} bytes of LLVM IR")

            # 4. Verify
            if LLVM_AVAILABLE:
                self._log("Verifying LLVM IR...")
                self._verify_llvm_ir(llvm_ir)
                self._log("Verification passed")

            self.stats.total_time = time.perf_counter() - start_time

            return llvm_ir

        except LexerError as e:
            raise ParseError(f"NIR lexing failed: {e}") from e
        except Exception as e:
            if isinstance(e, NIRToLLVMError):
                raise
            raise CodeGenerationError(f"Conversion failed: {e}") from e

    def convert_module(
        self,
        module: Union[ParserModule, NIRModule],
        opt_level: Optional[int] = None,
    ) -> str:
        """
        Convert a pre-parsed NIR module to LLVM IR.

        Args:
            module: Parsed NIR module (parser or AST format)
            opt_level: Override optimization level

        Returns:
            LLVM IR string
        """
        opt_level = opt_level if opt_level is not None else self.opt_level

        # Adapt parser module to AST if needed
        if isinstance(module, ParserModule):
            module = adapt_module(module)

        # Optimize
        if opt_level > 0:
            module, _ = optimize_module(module, level=opt_level)

        # Generate
        return self._generate_llvm_ir(module)

    def convert_and_compile(
        self,
        nir_source: str,
        opt_level: Optional[int] = None,
    ) -> "CompiledModule":
        """
        Convert NIR to LLVM IR and compile to native code.

        Requires llvmlite to be installed.

        Args:
            nir_source: NIR source code
            opt_level: Override optimization level

        Returns:
            CompiledModule with native code and execution capability

        Raises:
            CompilationError: If compilation fails
        """
        if not LLVM_AVAILABLE:
            raise CompilationError(
                "Native compilation requires llvmlite. "
                "Install with: pip install llvmlite>=0.40.0"
            )

        # Convert to LLVM IR
        llvm_ir = self.convert(nir_source, opt_level)

        # Compile to native
        return self._compile_llvm_ir(llvm_ir)

    # ========================================================================
    # Pipeline Stages
    # ========================================================================

    def _parse_nir(self, source: str) -> NIRModule:
        """Parse NIR source to AST module."""
        # Tokenize
        lexer = NIRLexer(source)
        tokens = lexer.tokenize()

        # Parse
        parser = NIRParser(tokens)
        parser_module = parser.parse_module()

        # Count statistics
        self.stats.functions_parsed = len(parser_module.functions)
        for func in parser_module.functions:
            self.stats.blocks_parsed += len(func.blocks)
            for block in func.blocks:
                self.stats.instructions_parsed += len(block.instructions)

        # Adapt to AST format
        return adapt_module(parser_module)

    def _generate_llvm_ir(self, module: NIRModule) -> str:
        """Generate LLVM IR from NIR module."""
        generator = LLVMIRGenerator()
        return generator.generate(module)

    def _verify_llvm_ir(self, llvm_ir: str) -> bool:
        """Verify LLVM IR is valid."""
        if not LLVM_AVAILABLE:
            return True

        try:
            mod = llvm.parse_assembly(llvm_ir)
            mod.verify()
            return True
        except Exception as e:
            raise VerificationError(f"LLVM IR verification failed: {e}") from e

    def _compile_llvm_ir(self, llvm_ir: str) -> "CompiledModule":
        """Compile LLVM IR to native code using llvmlite."""
        if not LLVM_AVAILABLE:
            raise CompilationError("llvmlite not available")

        try:
            # Parse LLVM IR
            mod = llvm.parse_assembly(llvm_ir)
            mod.verify()

            # Create target machine
            target = llvm.Target.from_default_triple()
            target_machine = target.create_target_machine(opt=self.opt_level)

            # Create JIT
            jit = llvm.create_lljit()

            # Add module
            ts_mod = llvm.ThreadSafeModule(mod)
            jit.add_irmodule(ts_mod)

            return CompiledModule(
                llvm_ir=llvm_ir,
                jit=jit,
                target_machine=target_machine,
            )

        except Exception as e:
            raise CompilationError(f"Native compilation failed: {e}") from e

    # ========================================================================
    # Utility Methods
    # ========================================================================

    def get_stats(self) -> dict:
        """Get compilation statistics."""
        return self.stats.to_dict()

    def reset_stats(self) -> None:
        """Reset compilation statistics."""
        self.stats = CompilationStats()

    @staticmethod
    def is_llvm_available() -> bool:
        """Check if LLVM/llvmlite is available."""
        return LLVM_AVAILABLE

    @staticmethod
    def get_llvm_version() -> Optional[str]:
        """Get LLVM version if available."""
        if LLVM_AVAILABLE:
            return llvm.llvm_version
        return None

    @staticmethod
    def get_target_triple() -> Optional[str]:
        """Get default target triple if LLVM available."""
        if LLVM_AVAILABLE:
            return llvm.get_default_triple()
        return None


# ============================================================================
# Compiled Module
# ============================================================================


class CompiledModule:
    """
    A compiled NIR module with native code and execution capability.

    Created by NIRToLLVMConverter.convert_and_compile().
    """

    def __init__(
        self,
        llvm_ir: str,
        jit: Any = None,
        target_machine: Any = None,
    ):
        self.llvm_ir = llvm_ir
        self._jit = jit
        self._target_machine = target_machine
        self._functions: dict[str, Any] = {}

    def get_function(self, name: str) -> Optional[Any]:
        """
        Get a compiled function by name.

        Args:
            name: Function name (without @ prefix)

        Returns:
            Callable function or None
        """
        if not self._jit:
            return None

        try:
            ptr = self._jit.lookup(name)
            return ptr
        except Exception:
            return None

    def call(self, name: str, *args) -> Any:
        """
        Call a compiled function.

        Args:
            name: Function name
            *args: Function arguments

        Returns:
            Function result

        Raises:
            ExecutionError: If execution fails
        """
        import ctypes

        if not self._jit:
            raise ExecutionError("JIT not available")

        try:
            # Look up function
            ptr = self._jit.lookup(name)

            # Create ctypes function (assuming int64 return and params)
            cfunc_type = ctypes.CFUNCTYPE(
                ctypes.c_int64, *[ctypes.c_int64] * len(args)
            )
            cfunc = cfunc_type(ptr)

            # Convert args
            cargs = [ctypes.c_int64(int(a)) for a in args]

            # Call
            return cfunc(*cargs)

        except Exception as e:
            raise ExecutionError(f"Execution failed: {e}") from e

    def get_native_code(self) -> Optional[bytes]:
        """
        Get native machine code.

        Returns:
            Native code bytes or None if not compiled
        """
        if not self._target_machine:
            return None

        # This would emit object code
        # For now, return None
        return None

    def get_llvm_ir(self) -> str:
        """Get the LLVM IR."""
        return self.llvm_ir


# ============================================================================
# Convenience Functions
# ============================================================================


def convert_nir_to_llvm(
    nir_source: str,
    opt_level: int = 2,
    debug: bool = False,
) -> str:
    """
    Convert NIR source to LLVM IR.

    Convenience function for quick conversion.

    Args:
        nir_source: NIR source code
        opt_level: Optimization level (0-3)
        debug: Enable debug output

    Returns:
        LLVM IR string

    Example:
        >>> nir = "define @add(%x: i64, %y: i64) -> i64 { entry: %r = add %x, %y; ret %r }"
        >>> llvm_ir = convert_nir_to_llvm(nir)
    """
    converter = NIRToLLVMConverter(opt_level=opt_level, debug=debug)
    return converter.convert(nir_source)


def compile_nir(
    nir_source: str,
    opt_level: int = 2,
    debug: bool = False,
) -> CompiledModule:
    """
    Compile NIR source to native code.

    Requires llvmlite.

    Args:
        nir_source: NIR source code
        opt_level: Optimization level (0-3)
        debug: Enable debug output

    Returns:
        CompiledModule for execution

    Example:
        >>> compiled = compile_nir(nir_source)
        >>> result = compiled.call("main", 42)
    """
    converter = NIRToLLVMConverter(opt_level=opt_level, debug=debug)
    return converter.convert_and_compile(nir_source)


def nir_to_object_file(
    nir_source: str,
    output_path: str,
    opt_level: int = 2,
) -> bool:
    """
    Compile NIR to native object file.

    Args:
        nir_source: NIR source code
        output_path: Path for output .o/.obj file
        opt_level: Optimization level (0-3)

    Returns:
        True if successful

    Note:
        This is a placeholder for future implementation.
        Full object file emission requires additional LLVM bindings.
    """
    if not LLVM_AVAILABLE:
        raise CompilationError("llvmlite required for object file emission")

    converter = NIRToLLVMConverter(opt_level=opt_level)
    llvm_ir = converter.convert(nir_source)

    # Parse and verify
    mod = llvm.parse_assembly(llvm_ir)
    mod.verify()

    # Create target machine
    target = llvm.Target.from_default_triple()
    tm = target.create_target_machine(opt=opt_level)

    # Emit object code
    obj_code = tm.emit_object(mod)

    # Write to file
    with open(output_path, "wb") as f:
        f.write(obj_code)

    return True


# ============================================================================
# Test / Demo
# ============================================================================


def _demo():
    """Demonstration of NIR to LLVM conversion."""

    # Sample NIR program
    nir_source = """
    define @add(%x: i64, %y: i64) -> i64 {
    entry:
        %result = add %x, %y
        ret %result
    }

    define @multiply(%a: i64, %b: i64) -> i64 {
    entry:
        %result = mul %a, %b
        ret %result
    }

    define @factorial(%n: i64) -> i64 {
    entry:
        %cmp = gt %n, 1
        br %cmp, recurse, base
    recurse:
        %n1 = sub %n, 1
        %rec = call @factorial(%n1)
        %result = mul %n, %rec
        ret %result
    base:
        ret 1
    }
    """

    print("=" * 60)
    print("NIR to LLVM IR Converter Demo")
    print("=" * 60)

    # Create converter
    converter = NIRToLLVMConverter(opt_level=2, debug=True)

    print("\n[Converting NIR to LLVM IR...]")
    llvm_ir = converter.convert(nir_source)

    print("\n[Generated LLVM IR:]")
    print("-" * 40)
    print(llvm_ir)
    print("-" * 40)

    # Print stats
    print("\n[Statistics:]")
    stats = converter.get_stats()
    for key, value in stats.items():
        print(f"  {key}: {value}")

    # Check LLVM availability
    print("\n[LLVM Status:]")
    print(f"  Available: {NIRToLLVMConverter.is_llvm_available()}")
    if NIRToLLVMConverter.is_llvm_available():
        print(f"  Version: {NIRToLLVMConverter.get_llvm_version()}")
        print(f"  Target: {NIRToLLVMConverter.get_target_triple()}")

    print("\n" + "=" * 60)
    print("Demo complete!")
    print("=" * 60)


if __name__ == "__main__":
    _demo()
