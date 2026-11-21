"""
NIR JIT Prototype - Minimal working JIT compiler.

This prototype demonstrates:
1. LLVM ORC JIT v2 integration via llvmlite
2. NIR to LLVM IR compilation
3. Runtime compilation and execution
4. Caching compiled functions

Research Implementation for TICKET-023.
Production implementation would be more robust.

Usage:
    from noodlecore.nir.jit import NIRJITPrototype

    jit = NIRJITPrototype(opt_level=2, debug=True)
    jit.add_module(nir_source)
    result = jit.call("main", arg1, arg2)

Requirements:
    llvmlite >= 0.40.0 (LLVM 15+)
"""

from typing import Callable, Any, Optional
import ctypes
import time

try:
    from llvmlite import ir, binding as llvm

    LLVM_AVAILABLE = True
except ImportError:
    LLVM_AVAILABLE = False
    llvm = None
    ir = None

from ..parser import NIRParser, NIRLexer, Module, Function
from ..optimizer import optimize_module
from ..llvm_generator import LLVMIRGenerator

# ============================================================================
# Exceptions
# ============================================================================


class NIRJITError(Exception):
    """Base exception for JIT errors."""

    pass


class JITCompilationError(NIRJITError):
    """Error during JIT compilation."""

    pass


class JITExecutionError(NIRJITError):
    """Error during JIT execution."""

    pass


class JITNotAvailableError(NIRJITError):
    """LLVM/llvmlite not available."""

    pass


class FunctionNotFoundError(NIRJITError):
    """Requested function not found in compiled module."""

    pass


# ============================================================================
# JIT Statistics
# ============================================================================


class JITStats:
    """Statistics for JIT compilation and execution."""

    def __init__(self):
        self.modules_compiled = 0
        self.functions_compiled = 0
        self.total_compilation_time = 0.0
        self.total_execution_time = 0.0
        self.cache_hits = 0
        self.cache_misses = 0

    def record_compilation(self, func_count: int, elapsed: float):
        """Record compilation statistics."""
        self.modules_compiled += 1
        self.functions_compiled += func_count
        self.total_compilation_time += elapsed

    def record_execution(self, elapsed: float):
        """Record execution statistics."""
        self.total_execution_time += elapsed

    def record_cache_hit(self):
        """Record cache hit."""
        self.cache_hits += 1

    def record_cache_miss(self):
        """Record cache miss."""
        self.cache_misses += 1

    def to_dict(self) -> dict[str, Any]:
        """Convert to dictionary."""
        return {
            "modules_compiled": self.modules_compiled,
            "functions_compiled": self.functions_compiled,
            "total_compilation_time": self.total_compilation_time,
            "total_execution_time": self.total_execution_time,
            "cache_hits": self.cache_hits,
            "cache_misses": self.cache_misses,
            "cache_hit_rate": (
                self.cache_hits / (self.cache_hits + self.cache_misses)
                if (self.cache_hits + self.cache_misses) > 0
                else 0
            ),
        }


# ============================================================================
# Memory Management
# ============================================================================


class JITMemoryManager:
    """
    Memory manager for JIT code and data.

    Tracks allocations and provides cleanup.
    In production, would use platform-specific memory mapping.
    """

    def __init__(self):
        self.allocations: dict[int, tuple[int, str]] = {}  # id -> (size, type)
        self._next_id = 1

    def allocate(self, size: int, alloc_type: str = "data") -> int:
        """
        Allocate memory.

        Args:
            size: Size in bytes
            alloc_type: Type of allocation ('code', 'data', 'rodata')

        Returns:
            Allocation ID
        """
        alloc_id = self._next_id
        self._next_id += 1
        self.allocations[alloc_id] = (size, alloc_type)
        return alloc_id

    def deallocate(self, alloc_id: int) -> bool:
        """Deallocate memory by ID."""
        if alloc_id in self.allocations:
            del self.allocations[alloc_id]
            return True
        return False

    def get_stats(self) -> dict[str, Any]:
        """Get memory statistics."""
        by_type = {}
        for size, atype in self.allocations.values():
            by_type[atype] = by_type.get(atype, 0) + size

        return {
            "total_allocations": len(self.allocations),
            "total_bytes": sum(size for size, _ in self.allocations.values()),
            "by_type": by_type,
        }


# ============================================================================
# Main JIT Prototype
# ============================================================================


class NIRJITPrototype:
    """
    Minimal JIT prototype for NIR using LLVM ORC v2.

    This is a research prototype demonstrating the feasibility
    of JIT compilation for NIR. Production implementation would
    include:
    - Better error handling
    - Thread safety
    - Proper type marshalling
    - Security hardening
    - Debugging support

    Attributes:
        opt_level: Optimization level (0-3)
        debug: Enable debug output
        stats: Compilation and execution statistics

    Example:
        >>> jit = NIRJITPrototype(opt_level=2)
        >>> jit.add_module('''
        ...     define @add(%x: i64, %y: i64) -> i64 {
        ...     entry:
        ...         %r = add %x, %y
        ...         ret %r
        ...     }
        ... ''')
        >>> jit.call("add", 10, 20)
        30
    """

    def __init__(self, opt_level: int = 2, debug: bool = False):
        """
        Initialize JIT prototype.

        Args:
            opt_level: Optimization level (0-3)
            debug: Enable debug output

        Raises:
            JITNotAvailableError: If llvmlite is not installed
        """
        if not LLVM_AVAILABLE:
            raise JITNotAvailableError(
                "llvmlite is not installed. Install with: pip install llvmlite>=0.40.0"
            )

        self.opt_level = min(max(opt_level, 0), 3)
        self.debug = debug

        # Initialize LLVM
        self._init_llvm()

        # JIT instance
        self.jit = None
        self._create_jit()

        # Function cache
        self.functions: dict[str, Callable] = {}
        self.modules: dict[str, Module] = {}
        self.llvm_modules: dict[str, Any] = {}

        # Memory manager
        self.memory = JITMemoryManager()

        # Statistics
        self.stats = JITStats()

    def _log(self, msg: str):
        """Log debug message."""
        if self.debug:
            print(f"[JIT] {msg}")

    def _init_llvm(self):
        """Initialize LLVM native target."""
        # LLVM initialization is now automatic in newer llvmlite versions
        # Only call if methods exist (for backwards compatibility)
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

        # Get target info
        target = llvm.Target.from_default_triple()
        self.target_machine = target.create_target_machine(opt=self.opt_level)
        self.target_triple = llvm.get_default_triple()

        self._log(f"Target: {self.target_triple}")
        self._log(f"Optimization level: O{self.opt_level}")

    def _create_jit(self):
        """Create LLJIT instance."""
        # Use LLJIT (ORC v2) - handle both old and new llvmlite API
        if hasattr(llvm, 'create_lljit_compiler'):
            self.jit = llvm.create_lljit_compiler()
        elif hasattr(llvm, 'create_lljit'):
            self.jit = llvm.create_lljit()
        else:
            # Fallback to MCJIT
            self.jit = llvm.create_mcjit_compiler()
        self._log("Created LLJIT instance")

    def add_module(self, nir_source: str, module_name: str = None) -> dict[str, Callable]:
        """
        Compile NIR source module.

        Args:
            nir_source: NIR source code
            module_name: Optional module identifier

        Returns:
            Dict mapping function names to callables

        Raises:
            JITCompilationError: If compilation fails
        """
        start_time = time.perf_counter()

        module_id = module_name or f"module_{len(self.modules)}"
        self._log(f"Compiling module: {module_id}")

        try:
            # 1. Parse NIR
            lexer = NIRLexer(nir_source)
            tokens = lexer.tokenize()
            parser = NIRParser(tokens)
            module = parser.parse_module()

            self._log(f"Parsed {len(module.functions)} functions")

            # 2. Optimize NIR
            if self.opt_level > 0:
                module, opt_stats = optimize_module(module, level=self.opt_level)
                self._log(
                    f"Optimized: {opt_stats.instructions_simplified} simplifications, "
                    f"{opt_stats.constants_folded} constants folded"
                )

            # 3. Generate LLVM IR
            generator = LLVMIRGenerator()
            llvm_ir = generator.generate(module)

            self._log(f"Generated LLVM IR ({len(llvm_ir)} bytes)")

            if self.debug:
                # Save IR for debugging
                self.llvm_modules[module_id] = llvm_ir

            # 4. Parse LLVM IR
            llvm_mod = llvm.parse_assembly(llvm_ir)
            llvm_mod.verify()

            # 5. Create thread-safe module
            ts_mod = llvm.ThreadSafeModule(llvm_mod)

            # 6. Add to JIT
            self.jit.add_irmodule(ts_mod)

            # 7. Get function pointers
            compiled = {}
            for func in module.functions:
                try:
                    ptr = self.jit.lookup(func.name)
                    callable_fn = self._wrap_function(ptr, func)
                    compiled[func.name] = callable_fn
                    self.functions[func.name] = callable_fn
                except Exception as e:
                    self._log(f"Warning: Could not resolve {func.name}: {e}")

            # Store module
            self.modules[module_id] = module

            elapsed = time.perf_counter() - start_time
            self.stats.record_compilation(len(compiled), elapsed)

            self._log(f"Compiled {len(compiled)} functions in {elapsed:.3f}s")

            return compiled

        except Exception as e:
            raise JITCompilationError(f"Compilation failed: {e}") from e

    def add_parsed_module(self, module: Module, module_name: str = None) -> dict[str, Callable]:
        """
        Compile a pre-parsed NIR module.

        Args:
            module: Parsed NIR Module
            module_name: Optional module identifier

        Returns:
            Dict mapping function names to callables
        """
        start_time = time.perf_counter()

        module_id = module_name or f"module_{len(self.modules)}"
        self._log(f"Compiling parsed module: {module_id}")

        try:
            # Optimize
            if self.opt_level > 0:
                module, opt_stats = optimize_module(module, level=self.opt_level)
                self._log(f"Optimized: {opt_stats.instructions_simplified} simplifications")

            # Generate LLVM IR
            generator = LLVMIRGenerator()
            llvm_ir = generator.generate(module)

            self._log(f"Generated LLVM IR ({len(llvm_ir)} bytes)")

            # Parse and compile
            llvm_mod = llvm.parse_assembly(llvm_ir)
            llvm_mod.verify()
            ts_mod = llvm.ThreadSafeModule(llvm_mod)
            self.jit.add_irmodule(ts_mod)

            # Get function pointers
            compiled = {}
            for func in module.functions:
                try:
                    ptr = self.jit.lookup(func.name)
                    callable_fn = self._wrap_function(ptr, func)
                    compiled[func.name] = callable_fn
                    self.functions[func.name] = callable_fn
                except Exception as e:
                    self._log(f"Warning: Could not resolve {func.name}: {e}")

            self.modules[module_id] = module

            elapsed = time.perf_counter() - start_time
            self.stats.record_compilation(len(compiled), elapsed)

            self._log(f"Compiled {len(compiled)} functions in {elapsed:.3f}s")

            return compiled

        except Exception as e:
            raise JITCompilationError(f"Compilation failed: {e}") from e

    def _wrap_function(self, ptr: int, func_info: Function) -> Callable:
        """
        Wrap a function pointer as a Python callable.

        Creates a ctypes function wrapper based on function signature.
        """
        # Analyze function parameters
        param_count = len(func_info.params)

        # Build ctypes function type
        # For simplicity, use int64 for all types
        # Production version would use actual types
        cfunc_type = ctypes.CFUNCTYPE(
            ctypes.c_int64, *[ctypes.c_int64] * param_count  # Return type  # Parameter types
        )

        cfunc = cfunc_type(ptr)

        def wrapper(*args) -> int:
            """
            Wrapped function call.

            Args:
                *args: Function arguments

            Returns:
                Function result
            """
            start = time.perf_counter()

            # Convert args
            cargs = []
            for arg in args:
                if isinstance(arg, bool):
                    cargs.append(ctypes.c_int64(int(arg)))
                elif isinstance(arg, int):
                    cargs.append(ctypes.c_int64(arg))
                elif isinstance(arg, float):
                    cargs.append(ctypes.c_int64(int(arg)))  # Truncate for now
                else:
                    cargs.append(ctypes.c_int64(arg))

            # Pad to expected param count
            while len(cargs) < param_count:
                cargs.append(ctypes.c_int64(0))

            result = cfunc(*cargs)

            elapsed = time.perf_counter() - start
            self.stats.record_execution(elapsed)

            return result

        # Set function name for debugging
        wrapper.__name__ = func_info.name
        wrapper.__qualname__ = f"NIRJIT.{func_info.name}"

        return wrapper

    def get_function(self, name: str) -> Optional[Callable]:
        """
        Get compiled function by name.

        Args:
            name: Function name (without @ prefix)

        Returns:
            Callable or None if not found
        """
        func = self.functions.get(name)
        if func:
            self.stats.record_cache_hit()
        else:
            self.stats.record_cache_miss()
        return func

    def call(self, name: str, *args) -> Any:
        """
        Call a compiled function.

        Args:
            name: Function name
            *args: Function arguments

        Returns:
            Function return value

        Raises:
            FunctionNotFoundError: If function not found
            JITExecutionError: If execution fails
        """
        if name not in self.functions:
            raise FunctionNotFoundError(
                f"Function '{name}' not found. " f"Available: {list(self.functions.keys())}"
            )

        try:
            return self.functions[name](*args)
        except Exception as e:
            raise JITExecutionError(f"Execution failed: {e}") from e

    def has_function(self, name: str) -> bool:
        """Check if function is compiled."""
        return name in self.functions

    def list_functions(self) -> list:
        """List compiled functions."""
        return list(self.functions.keys())

    def get_llvm_ir(self, module_name: str = None) -> Optional[str]:
        """
        Get LLVM IR for a module.

        Args:
            module_name: Module name (None for most recent)

        Returns:
            LLVM IR string or None
        """
        if module_name:
            return self.llvm_modules.get(module_name)
        elif self.llvm_modules:
            return list(self.llvm_modules.values())[-1]
        return None

    def clear(self):
        """Clear JIT cache and reinitialize."""
        self.functions.clear()
        self.modules.clear()
        self.llvm_modules.clear()
        self.memory = JITMemoryManager()
        self.stats = JITStats()

        # Re-create JIT instance
        self._create_jit()

        self._log("Cleared cache and reinitialized")

    def get_stats(self) -> dict[str, Any]:
        """
        Get JIT statistics.

        Returns:
            Dict with compilation and execution stats
        """
        return {
            **self.stats.to_dict(),
            "memory": self.memory.get_stats(),
            "functions_available": len(self.functions),
            "modules_loaded": len(self.modules),
            "opt_level": self.opt_level,
            "target_triple": self.target_triple,
        }

    def __repr__(self) -> str:
        return f"NIRJITPrototype(opt_level={self.opt_level}, " f"functions={len(self.functions)})"


# ============================================================================
# Convenience Functions
# ============================================================================


def create_jit(opt_level: int = 2, debug: bool = False) -> NIRJITPrototype:
    """
    Create a JIT instance.

    Args:
        opt_level: Optimization level (0-3)
        debug: Enable debug output

    Returns:
        NIRJITPrototype instance

    Raises:
        JITNotAvailableError: If llvmlite not installed
    """
    return NIRJITPrototype(opt_level=opt_level, debug=debug)


def compile_jit(source: str, opt_level: int = 2, debug: bool = False) -> NIRJITPrototype:
    """
    Compile NIR source and return JIT engine.

    Args:
        source: NIR source code
        opt_level: Optimization level (0-3)
        debug: Enable debug output

    Returns:
        NIRJITPrototype with compiled functions
    """
    jit = create_jit(opt_level=opt_level, debug=debug)
    jit.add_module(source)
    return jit


def execute_jit(
    source: str, entry: str = "main", args: tuple = None, opt_level: int = 2, debug: bool = False
) -> Any:
    """
    Compile and execute NIR source.

    One-shot compilation and execution.

    Args:
        source: NIR source code
        entry: Entry function name
        args: Function arguments
        opt_level: Optimization level (0-3)
        debug: Enable debug output

    Returns:
        Execution result
    """
    jit = compile_jit(source, opt_level=opt_level, debug=debug)
    return jit.call(entry, *(args or ()))


# ============================================================================
# Example Usage
# ============================================================================


def _example():
    """Example usage of JIT prototype."""

    # Simple NIR program
    nir_source = """
    define @add(%x: i64, %y: i64) -> i64 {
    entry:
        %result = add %x, %y
        ret %result
    }

    define @square(%x: i64) -> i64 {
    entry:
        %result = mul %x, %x
        ret %result
    }
    """

    print("=" * 60)
    print("NIR JIT Prototype Example")
    print("=" * 60)

    # Create JIT
    jit = NIRJITPrototype(opt_level=2, debug=True)

    # Compile
    print("\n[Compiling module...]")
    compiled = jit.add_module(nir_source)
    print(f"Compiled functions: {list(compiled.keys())}")

    # Call functions
    print("\n[Calling add(10, 20)]")
    result = jit.call("add", 10, 20)
    print(f"Result: {result}")

    print("\n[Calling square(7)]")
    result = jit.call("square", 7)
    print(f"Result: {result}")

    # Get stats
    print("\n[Statistics]")
    stats = jit.get_stats()
    for key, value in stats.items():
        print(f"  {key}: {value}")

    print("\n" + "=" * 60)
    print("Example complete!")
    print("=" * 60)


if __name__ == "__main__":
    _example()
