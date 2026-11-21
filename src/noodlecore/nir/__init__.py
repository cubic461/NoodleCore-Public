# -*- coding: utf-8 -*-
"""
NIR - Noodle Intermediate Representation

NIR is the intermediate representation used by the Noodle compiler.
It provides a low-level, typed IR optimized for AI/ML workloads.

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.

Main Components:
    - Lexer: Tokenizes NIR source code
    - Parser: Parses NIR into an AST
    - AST: Abstract Syntax Tree nodes
    - Generator: Generates NIR from higher-level ASTs
    - Optimizer: Optimization passes for NIR
    - LLVM Generator: Converts NIR to LLVM IR

Quick Start:
    from noodlecore.nir import parse_nir, tokenize_nir

    # Tokenize
    tokens = tokenize_nir(source_code)

    # Parse
    module = parse_nir(source_code)

    # Optimize
    from noodlecore.nir import optimize_module
    optimized, stats = optimize_module(module, level=2)

Builder Pattern:
    from noodlecore.nir import NIRBuilder, PrimitiveType

    builder = NIRBuilder()
    builder.function("add", [("%x", PrimitiveType("i32"))], PrimitiveType("i32"))
    builder.block("entry")
    builder.binary("add", "%x", "%y", "%result")
    builder.ret("%result")

    nir_code = builder.generate()

LLVM IR Generation:
    from noodlecore.nir import generate_llvm_ir

    llvm_ir = generate_llvm_ir(module)

JIT Compilation (requires llvmlite >= 0.40.0):
    from noodlecore.nir.jit import NIRJITPrototype, compile_jit

    # Create JIT and compile
    jit = NIRJITPrototype(opt_level=2)
    jit.add_module(nir_source)
    result = jit.call("main", arg1, arg2)

    # Or one-shot
    result = compile_jit(nir_source).call("main")
"""

# Version
__version__ = "0.1.0"

# ============================================================================
# Token Types (from tokens.py)
# ============================================================================

from .tokens import (
    TokenType,
    Token,
    KEYWORDS,
    TYPE_KEYWORDS,
    ARITHMETIC_INSTRUCTIONS,
    MEMORY_INSTRUCTIONS,
    CONTROL_INSTRUCTIONS,
    TENSOR_INSTRUCTIONS,
    AI_INSTRUCTIONS,
    ALL_INSTRUCTIONS,
)

# ============================================================================
# AST Nodes (from ast.py)
# ============================================================================

from .ast import (
    # Type System
    PrimitiveType,
    NIRType,
    PrimitiveTypeNode,
    TensorType,
    FunctionType,
    # Values and Operands
    NIROperand,
    Register,
    GlobalSymbol,
    Literal,
    MemoryRef,
    DimensionList,
    # Instructions - Base
    NIRInstruction,
    # Instructions - Arithmetic
    ArithmeticInst,
    # Instructions - Memory
    LoadInst,
    StoreInst,
    AllocInst,
    # Instructions - Control Flow
    BranchInst,
    ConditionalBranchInst,
    ReturnInst,
    CallInst,
    ICmpInst,
    # Instructions - Tensor
    TensorNewInst,
    TensorMatmulInst,
    TensorReluInst,
    # Instructions - AI
    AttentionScaledDotInst,
    AttentionMultiHeadInst,
    NormLayerInst,
    NormBatchInst,
    ActivationInst,
    # Structure
    BasicBlock,
    Parameter,
    Function,
    NIRModule,
)

# ============================================================================
# Parser Types (from parser.py) - For backward compatibility
# ============================================================================

from .parser import (
    # Parser-specific AST nodes (simplified versions)
    Type as ParserType,
    PrimitiveType as ParserPrimitiveType,
    TensorType as ParserTensorType,
    FunctionType as ParserFunctionType,
    Operand,
    Instruction,
    BinaryOp,
    LoadOp,
    StoreOp,
    AllocOp,
    CallOp,
    RetOp,
    BranchOp,
    ConditionalBranchOp,
    TensorOp,
    Block,
    Module,
    # Parser and Lexer
    NIRLexer as NIRParserLexer,
    NIRParser,
    # Convenience functions
    parse_nir,
    tokenize_nir,
)

# ============================================================================
# Lexer (from lexer.py)
# ============================================================================

from .lexer import (
    NIRLexer,
    LexerError,
    tokenize,
)

# ============================================================================
# Generator (from generator.py)
# ============================================================================

from .generator import (
    NIRGenerator,
    NIRBuilder,
    generate_nir,
)

# ============================================================================
# Optimizer (from optimizer.py)
# ============================================================================

from .optimizer import (
    # Base classes
    OptimizationPass,
    OptimizationStats,
    # Optimization passes
    ConstantFoldingPass,
    DeadCodeEliminationPass,
    CommonSubexpressionEliminationPass,
    # Main optimizer
    NIROptimizer,
    # Convenience functions
    optimize_module,
    create_optimizer,
)

# ============================================================================
# LLVM IR Generator (from llvm_generator.py)
# ============================================================================

from .llvm_generator import (
    LLVMTypeMapper,
    LLVMNameMangler,
    LLVMFunction,
    LLVMIRGenerator,
    generate_llvm_ir,
)

# ============================================================================
# Adapter (from adapter.py)
# ============================================================================

from .adapter import (
    adapt_module,
    adapt_function,
    adapt_block,
    adapt_instruction,
    adapt_operand,
    adapt_type,
    parse_and_adapt,
)

# ============================================================================
# Runtime (from runtime.py)
# ============================================================================

from .runtime import (
    # Exceptions
    NIRRuntimeError,
    TensorOperationError,
    MemoryOperationError,
    AIOperationError,
    UnsupportedOperationError,
    # Memory
    MemoryRegion,
    MemoryManager,
    # Operations
    TensorOperations,
    AIOperations,
    # Runtime
    NIRRuntime,
    create_runtime,
)

# ============================================================================
# Interpreter (from interpreter.py)
# ============================================================================

from .interpreter import (
    # Exceptions
    NIRInterpreterError,
    UndefinedRegisterError,
    UndefinedFunctionError,
    UndefinedBlockError,
    DivisionByZeroError,
    StackOverflowError,
    # Value types
    TensorValue,
    MemoryRef as InterpreterMemoryRef,
    # Interpreter
    NIRInterpreter,
    ExecutionContext,
    # Convenience
    create_interpreter,
    execute_nir,
)

# ============================================================================
# Convenience Functions
# ============================================================================


def parse(source: str) -> Module:
    """
    Parse NIR source code into a Module.

    This is the main entry point for parsing NIR code.

    Args:
        source: NIR source code string

    Returns:
        Module containing the parsed NIR structures

    Example:
        module = parse('''
            define @add(%x: i32, %y: i32) -> i32 {
                entry:
                    %result = add %x, %y
                    ret %result
            }
        ''')
    """
    return parse_nir(source)


def compile_to_llvm(source: str, optimize: bool = True, opt_level: int = 2) -> str:
    """
    Compile NIR source code to LLVM IR.

    Args:
        source: NIR source code string
        optimize: Whether to run optimization passes
        opt_level: Optimization level (0-3)

    Returns:
        LLVM IR string

    Example:
        llvm_ir = compile_to_llvm(nir_source, optimize=True)
    """
    module = parse_nir(source)

    if optimize and opt_level > 0:
        module, _ = optimize_module(module, level=opt_level)

    return generate_llvm_ir(module)


def compile_function(name: str, params: list, return_type, blocks: list) -> str:
    """
    Compile a single function to NIR.

    Args:
        name: Function name
        params: List of (name, type) tuples
        return_type: Return type
        blocks: List of BasicBlock objects

    Returns:
        NIR code string

    Example:
        nir_code = compile_function(
            "add",
            [("%x", "i32"), ("%y", "i32")],
            "i32",
            [Block("entry", [BinaryOp("%result", "add", Operand("%x"), Operand("%y"))])]
        )
    """
    from .parser import Function as ParserFunction

    # Convert string types to Type objects if needed
    converted_params = []
    for param_name, param_type in params:
        if isinstance(param_type, str):
            param_type = ParserPrimitiveType(param_type)
        converted_params.append((param_name, param_type))

    if isinstance(return_type, str):
        return_type = ParserPrimitiveType(return_type)

    func = ParserFunction(name, converted_params, return_type, blocks)
    module = Module([func])
    return generate_nir(module)


# ============================================================================
# Public API
# ============================================================================

__all__ = [
    # Version
    "__version__",
    # Token types
    "TokenType",
    "Token",
    "KEYWORDS",
    "TYPE_KEYWORDS",
    "ARITHMETIC_INSTRUCTIONS",
    "MEMORY_INSTRUCTIONS",
    "CONTROL_INSTRUCTIONS",
    "TENSOR_INSTRUCTIONS",
    "AI_INSTRUCTIONS",
    "ALL_INSTRUCTIONS",
    # AST - Types
    "PrimitiveType",
    "NIRType",
    "PrimitiveTypeNode",
    "TensorType",
    "FunctionType",
    # AST - Operands
    "NIROperand",
    "Register",
    "GlobalSymbol",
    "Literal",
    "MemoryRef",
    "DimensionList",
    # AST - Instructions
    "NIRInstruction",
    "ArithmeticInst",
    "LoadInst",
    "StoreInst",
    "AllocInst",
    "BranchInst",
    "ConditionalBranchInst",
    "ReturnInst",
    "CallInst",
    "ICmpInst",
    "TensorNewInst",
    "TensorMatmulInst",
    "TensorReluInst",
    "AttentionScaledDotInst",
    "AttentionMultiHeadInst",
    "NormLayerInst",
    "NormBatchInst",
    "ActivationInst",
    # AST - Structure
    "BasicBlock",
    "Parameter",
    "Function",
    "NIRModule",
    # Parser types (simplified)
    "ParserType",
    "ParserPrimitiveType",
    "ParserTensorType",
    "ParserFunctionType",
    "Operand",
    "Instruction",
    "BinaryOp",
    "LoadOp",
    "StoreOp",
    "AllocOp",
    "CallOp",
    "RetOp",
    "BranchOp",
    "ConditionalBranchOp",
    "TensorOp",
    "Block",
    "Module",
    # Lexer
    "NIRLexer",
    "LexerError",
    "tokenize",
    # Parser
    "NIRParserLexer",
    "NIRParser",
    "parse_nir",
    "tokenize_nir",
    # Generator
    "NIRGenerator",
    "NIRBuilder",
    "generate_nir",
    # Optimizer
    "OptimizationPass",
    "OptimizationStats",
    "ConstantFoldingPass",
    "DeadCodeEliminationPass",
    "CommonSubexpressionEliminationPass",
    "NIROptimizer",
    "optimize_module",
    "create_optimizer",
    # LLVM Generator
    "LLVMTypeMapper",
    "LLVMNameMangler",
    "LLVMFunction",
    "LLVMIRGenerator",
    "generate_llvm_ir",
    # NIR to LLVM Converter
    "NIRToLLVMError",
    "ParseError",
    "OptimizationError",
    "CodeGenerationError",
    "VerificationError",
    "CompilationError",
    "ExecutionError",
    "ConversionOptions",
    "ConversionResult",
    "CompilationStats",
    "NIRToLLVMConverter",
    "CompiledModule",
    "convert_nir_to_llvm",
    "compile_nir",
    "nir_to_object_file",
    # Convenience functions
    "parse",
    "compile_to_llvm",
    "compile_function",
    # Adapter (parser AST to optimizer AST)
    "adapt_module",
    "adapt_function",
    "adapt_block",
    "adapt_instruction",
    "adapt_operand",
    "adapt_type",
    "parse_and_adapt",
    # Runtime
    "NIRRuntimeError",
    "TensorOperationError",
    "MemoryOperationError",
    "AIOperationError",
    "UnsupportedOperationError",
    "MemoryRegion",
    "MemoryManager",
    "TensorOperations",
    "AIOperations",
    "NIRRuntime",
    "create_runtime",
    # Interpreter
    "NIRInterpreterError",
    "UndefinedRegisterError",
    "UndefinedFunctionError",
    "UndefinedBlockError",
    "DivisionByZeroError",
    "StackOverflowError",
    "TensorValue",
    "InterpreterMemoryRef",
    "NIRInterpreter",
    "ExecutionContext",
    "create_interpreter",
    "execute_nir",
    # JIT (lazy import)
    "get_jit",
    "create_jit_engine",
    # Model Converter
    "ConverterError",
    "ModelNotFoundError",
    "UnsupportedLayerError",
    "WeightExtractionError",
    "NIRLayerGenerator",
    "PyTorchToNIRConverter",
    "NIRModuleWrapper",
    "convert_pytorch_to_nir",
    "convert_ncai_to_nir",
    "validate_nir_conversion",
    "HAS_AI_CONVERTER",
]

# ============================================================================
# Model Converter (from converter.py) - PyTorch to NIR
# ============================================================================

from .converter import (
    # Exceptions
    ConverterError,
    ModelNotFoundError,
    UnsupportedLayerError,
    WeightExtractionError,
    # Classes
    NIRLayerGenerator,
    PyTorchToNIRConverter,
    NIRModuleWrapper,
    # Functions
    convert_pytorch_to_nir,
    convert_ncai_to_nir,
    validate_nir_conversion,
    # Availability flag
    HAS_AI_CONVERTER,
)

# ============================================================================
# NIR to LLVM Converter (from nir_to_llvm.py)
# ============================================================================

from .nir_to_llvm import (
    # Exceptions
    NIRToLLVMError,
    ParseError,
    OptimizationError,
    CodeGenerationError,
    VerificationError,
    CompilationError,
    ExecutionError,
    # Options and Results
    ConversionOptions,
    ConversionResult,
    CompilationStats,
    # Classes
    NIRToLLVMConverter,
    CompiledModule,
    # Convenience functions
    convert_nir_to_llvm,
    compile_nir,
    nir_to_object_file,
)

# ============================================================================
# JIT Compilation (lazy import - requires llvmlite)
# ============================================================================


def _import_jit():
    """
    Lazy import of JIT module.

    Only imports when JIT functionality is requested.
    Raises ImportError if llvmlite is not installed.
    """
    try:
        from . import jit

        return jit
    except ImportError as e:
        raise ImportError(
            "JIT compilation requires llvmlite. " "Install with: pip install llvmlite>=0.40.0"
        ) from e


def get_jit():
    """
    Get JIT module.

    Returns:
        jit module if available

    Raises:
        ImportError: If llvmlite not installed
    """
    return _import_jit()


def create_jit_engine(opt_level: int = 2, debug: bool = False):
    """
    Create a JIT engine instance.

    Convenience function for creating JIT engine.
    Requires llvmlite >= 0.40.0.

    Args:
        opt_level: Optimization level (0-3)
        debug: Enable debug output

    Returns:
        NIRJITPrototype instance

    Raises:
        ImportError: If llvmlite not installed
    """
    jit = _import_jit()
    return jit.create_jit(opt_level=opt_level, debug=debug)
