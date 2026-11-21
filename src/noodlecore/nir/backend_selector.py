"""
Adaptive Backend Selector for NoodleCore.

Analyses NIR functions and selects the optimal backend:
  - C-transpiler: fast compile, good for simple/linear code
  - LLVM direct: best for loops + memory ops (alwaysinline + LTO)
  - MLIR: for future tensor/affine work (memref types)

Selection heuristics based on empirical benchmarks (24 jul 2026):
  - fib(100M):      C=29ms, LLVM=29ms, MLIR=29ms  → all equal
  - primes(1M):     C=7ms,  LLVM=8ms               → C slightly better
  - bubblesort(1K): C=4.5ms, LLVM=5ms              → C slightly better
  - array(1M):      C=8.8ms, LLVM=8.6ms            → equal
  - vecdot(10M):    C=101ms, LLVM=107ms            → C slightly better
  - matmul(300²):   C=52ms,  LLVM=20ms             → LLVM 2.6x faster!

Rule: if a function has nested loops + array get/set calls → LLVM.
      otherwise → C-transpiler (simpler, faster compile, equal perf).
"""

from typing import Dict, List
from dataclasses import dataclass
from enum import Enum


class Backend(Enum):
    C = "c"
    LLVM = "llvm"
    MLIR = "mlir"


@dataclass
class FunctionProfile:
    """Analysis result for a single NIR function."""
    name: str
    backend: Backend
    has_loops: bool
    has_nested_loops: bool
    has_array_ops: bool
    loop_depth: int
    array_op_count: int
    reason: str


def analyze_function(func) -> FunctionProfile:
    """Analyze a single NIR function and recommend a backend.

    Args:
        func: NIRFunction with .name, .blocks (list of blocks with .instructions)

    Returns:
        FunctionProfile with recommended backend and analysis details.
    """
    name = getattr(func, 'name', 'unknown')
    blocks = getattr(func, 'blocks', [])

    # Detect loops by looking for while_check/back-branch patterns
    loop_headers = set()
    for i, block in enumerate(blocks):
        label = getattr(block, 'label', '') or ''
        if 'while_check' in label:
            loop_headers.add(i)

    # Estimate loop nesting depth by looking for multiple while_check
    # blocks where inner ones are between outer body and exit
    loop_depth = 0
    if loop_headers:
        # Simple heuristic: count while_check blocks. If 1 → single loop,
        # if 2+ → likely nested (NIR generates one check per loop level)
        loop_depth = len(loop_headers)

    has_loops = loop_depth >= 1
    has_nested_loops = loop_depth >= 2

    # Detect array operations (calls to @get, @set, @alloc, @vec_dot)
    array_op_count = 0
    for block in blocks:
        for inst in block.instructions:
            # NIR CallInst.function is a GlobalSymbol with .name attribute
            func_attr = getattr(inst, 'function', None)
            if func_attr is None:
                continue
            callee = getattr(func_attr, 'name', str(func_attr))
            if callee in ('get', 'set', 'alloc', 'vec_dot'):
                array_op_count += 1

    has_array_ops = array_op_count >= 2  # At least 2 array ops to matter

    # Selection logic (based on empirical benchmarks 24 jul 2026):
    #   matmul(300²):  LLVM=20ms vs C=52ms  → LLVM 2.6x faster (nested loops + arrays)
    #   vecdot(10M):   LLVM=107ms vs C=101ms → C slightly faster (single loop + arrays)
    #   fib(100M):     LLVM=29ms vs C=29ms   → equal (no arrays, compute only)
    #   primes(1M):    LLVM=8ms vs C=7ms     → C slightly faster
    #
    # Rule: LLVM wins BIG when there are nested loops (≥2) + array ops.
    #       For single-loop or no-loop code, C is equal or slightly better.
    if has_nested_loops and has_array_ops:
        backend = Backend.LLVM
        reason = f"nested loops(depth={loop_depth}) + {array_op_count} array ops → LLVM (matmul pattern: 2.6x faster)"
    elif has_loops and has_array_ops and array_op_count >= 4:
        backend = Backend.LLVM
        reason = f"loops + {array_op_count} array ops → LLVM (heavy array access benefits from inline get/set)"
    elif has_loops and not has_array_ops:
        backend = Backend.C
        reason = f"loops(depth={loop_depth}) compute-only → C (equal perf, faster compile)"
    else:
        backend = Backend.C
        reason = "no loops or minimal array ops → C (equal perf, faster compile)"

    return FunctionProfile(
        name=name,
        backend=backend,
        has_loops=has_loops,
        has_nested_loops=has_nested_loops,
        has_array_ops=has_array_ops,
        loop_depth=loop_depth,
        array_op_count=array_op_count,
        reason=reason,
    )


def select_backends(nir_module) -> Dict[str, FunctionProfile]:
    """Analyse all functions in a NIR module and select backends.

    Args:
        nir_module: NIR module with .functions list

    Returns:
        Dict mapping function name → FunctionProfile
    """
    profiles = {}
    functions = getattr(nir_module, 'functions', [])

    for func in functions:
        profile = analyze_function(func)
        profiles[profile.name] = profile

    return profiles


def get_module_backend(profiles: Dict[str, FunctionProfile],
                       force: str = "") -> Backend:
    """Determine the overall module backend.

    If all functions agree on the same backend, use that.
    If functions disagree, use LLVM (safe default, handles everything).

    Args:
        profiles: Output from select_backends()
        force: Override — "c", "llvm", or "mlir"

    Returns:
        Backend to use for compilation
    """
    if force:
        force = force.lower().strip()
        if force in ('c', 'llvm', 'mlir'):
            return Backend(force)
        raise ValueError(f"Unknown backend: {force}. Use: c, llvm, mlir")

    if not profiles:
        return Backend.C

    # If any function needs LLVM, compile the whole module with LLVM
    # (mixed backend requires separate compilation units — future work)
    backends_used = {p.backend for p in profiles.values()}
    if Backend.LLVM in backends_used:
        return Backend.LLVM
    return Backend.C
