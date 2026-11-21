"""
NIR JIT Compilation Module

Provides Just-In-Time compilation for NIR code using LLVM ORC v2.

Main Classes:
    NIRJITPrototype - JIT engine for NIR compilation and execution

Convenience Functions:
    create_jit - Create a JIT instance
    compile_jit - Compile NIR source to JIT
    execute_jit - One-shot compile and execute

Requirements:
    llvmlite >= 0.40.0 (LLVM 15+)

Usage:
    from noodlecore.nir.jit import NIRJITPrototype, compile_jit, execute_jit

    # Method 1: Create JIT and compile
    jit = NIRJITPrototype(opt_level=2, debug=True)
    jit.add_module(nir_source)
    result = jit.call("main", arg1, arg2)

    # Method 2: One-shot compilation
    jit = compile_jit(nir_source)
    result = jit.call("main")

    # Method 3: One-shot execution
    result = execute_jit(nir_source, entry="main", args=(arg1, arg2))
"""

# Check availability
try:
    from llvmlite import binding as llvm

    LLVM_AVAILABLE = True
except ImportError:
    LLVM_AVAILABLE = False
    llvm = None

# Import main components
from .prototype import (
    # Main class
    NIRJITPrototype,
    # Exceptions
    NIRJITError,
    JITCompilationError,
    JITExecutionError,
    JITNotAvailableError,
    FunctionNotFoundError,
    # Utilities
    JITStats,
    JITMemoryManager,
    # Convenience functions
    create_jit,
    compile_jit,
    execute_jit,
)

# Version
__version__ = "0.1.0"

# Public API
__all__ = [
    # Version
    "__version__",
    # Availability
    "LLVM_AVAILABLE",
    # Main class
    "NIRJITPrototype",
    # Exceptions
    "NIRJITError",
    "JITCompilationError",
    "JITExecutionError",
    "JITNotAvailableError",
    "FunctionNotFoundError",
    # Utilities
    "JITStats",
    "JITMemoryManager",
    # Convenience functions
    "create_jit",
    "compile_jit",
    "execute_jit",
]


def check_requirements() -> dict:
    """
    Check JIT requirements and return status.

    Returns:
        Dict with availability status and versions
    """
    result = {
        "llvm_available": LLVM_AVAILABLE,
        "llvmlite_version": None,
        "llvm_version": None,
        "target_triple": None,
        "native_target": False,
    }

    if LLVM_AVAILABLE:
        try:
            import llvmlite

            result["llvmlite_version"] = llvmlite.__version__
            result["llvm_version"] = llvm.llvm_version
            result["target_triple"] = llvm.get_default_triple()

            llvm.initialize_native_target()
            result["native_target"] = True
        except Exception as e:
            result["error"] = str(e)

    return result


def get_jit_info() -> str:
    """
    Get JIT information string.

    Returns:
        Human-readable info about JIT capabilities
    """
    status = check_requirements()

    lines = [
        "NIR JIT Compilation",
        "=" * 40,
    ]

    if status["llvm_available"]:
        lines.extend(
            [
                "LLVM Available: Yes",
                f"llvmlite Version: {status['llvmlite_version']}",
                f"LLVM Version: {status['llvm_version']}",
                f"Target Triple: {status['target_triple']}",
                f"Native Target: {'Yes' if status['native_target'] else 'No'}",
            ]
        )
    else:
        lines.extend(
            [
                "LLVM Available: No",
                "",
                "To enable JIT compilation, install llvmlite:",
                "  pip install llvmlite>=0.40.0",
            ]
        )

    return "\n".join(lines)
