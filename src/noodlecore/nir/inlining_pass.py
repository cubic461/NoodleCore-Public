"""
Inlining Decision Pass for NoodleCore.

Analyses the NIR call graph and decides which functions should be inlined
at each call site. This pass runs AFTER backend selection and BEFORE code
generation, so the code generators can emit the right attributes.

Why we do this instead of relying on clang -flto heuristics:
  - We know call frequency (a function inside a 300³ loop = 27M calls)
  - We know function size in NIR instructions (more precise than LLVM IR size)
  - We know purity (a pure function with no side-effects is always safe to inline)
  - We know the call graph (can detect recursion → never inline)

Inlining decision matrix:
  ┌──────────────────────┬──────────┬─────────────────────────────────────┐
  │ Condition            │ Decision │ Reason                              │
  ├──────────────────────┼──────────┼─────────────────────────────────────┤
  │ Single call site     │ INLINE   │ No code bloat — saves call overhead │
  │ ≤ 15 NIR insts       │ INLINE   │ Small enough — clang would too      │
  │ Inside hot loop      │ INLINE   │ Call overhead multiplied by N iters │
  │ Recursive            │ NOINLINE │ Can't inline infinitely             │
  │ > 40 NIR insts +     │ NOINLINE │ Code bloat > call overhead          │
  │   multiple call sites│          │                                     │
  │ Entry point (main)   │ SKIP     │ Nobody calls main                   │
  └──────────────────────┴──────────┴─────────────────────────────────────┘
"""

from typing import Dict, Set, List
from dataclasses import dataclass
from enum import Enum
from noodlecore.nir.ast import CallInst, ConditionalBranchInst


class InlineDecision(Enum):
    """Inlining decision for a single function."""
    ALWAYS_INLINE = "always_inline"
    NOINLINE = "noinline"
    SKIP = "skip"  # entry point or unused — not applicable


@dataclass
class InliningProfile:
    """Inlining analysis result for a single function."""
    name: str
    decision: InlineDecision
    num_call_sites: int          # how many places call this function
    num_instructions: int        # NIR instruction count (body size estimate)
    is_recursive: bool
    is_pure: bool                # no side-effects (no stores to arrays, no allocs)
    called_from_loop: bool       # at least one call site is inside a loop
    estimated_frequency: int     # rough call count estimate (1 if not in loop)
    reason: str


def _count_instructions(func) -> int:
    """Count total NIR instructions across all blocks."""
    return sum(len(b.instructions) for b in getattr(func, 'blocks', []))


def _get_callee_name(inst: CallInst) -> str:
    """Extract callee function name from a CallInst."""
    func_attr = getattr(inst, 'function', None)
    if func_attr is None:
        return ""
    return getattr(func_attr, 'name', str(func_attr))


RUNTIME_FUNCS = frozenset({
    'get', 'set', 'alloc', 'vec_dot',
    'get8', 'set8', 'get16', 'set16',
    'get32', 'set32', 'get64', 'set64',
})


def _build_call_graph(nir_module) -> Dict[str, Set[str]]:
    """Build a call graph: {caller: {callees}}.
    Only includes user-defined functions, not runtime calls.
    """
    call_graph: Dict[str, Set[str]] = {}
    func_names = {f.name for f in nir_module.functions}

    for func in nir_module.functions:
        callees: Set[str] = set()
        for block in getattr(func, 'blocks', []):
            for inst in block.instructions:
                if isinstance(inst, CallInst):
                    callee = _get_callee_name(inst)
                    if callee in func_names:  # only user-defined functions
                        callees.add(callee)
        call_graph[func.name] = callees

    return call_graph


def _detect_recursion(call_graph: Dict[str, Set[str]]) -> Set[str]:
    """Find all functions involved in recursive cycles (direct or mutual)."""
    recursive: Set[str] = set()

    def reaches(start: str, target: str, visited: Set[str]) -> bool:
        if start == target:
            return True
        visited.add(start)
        for callee in call_graph.get(start, set()):
            if callee not in visited:
                if reaches(callee, target, visited):
                    return True
        return False

    for name in call_graph:
        # Direct: does any callee lead back to me?
        for callee in call_graph[name]:
            if callee == name:
                recursive.add(name)
                break
            # Mutual: can callee reach me?
            if reaches(callee, name, set()):
                recursive.add(name)
                break

    return recursive


def _count_call_sites(nir_module, target_name: str) -> int:
    """Count how many call sites reference target_name."""
    count = 0
    for func in nir_module.functions:
        for block in getattr(func, 'blocks', []):
            for inst in block.instructions:
                if isinstance(inst, CallInst) and _get_callee_name(inst) == target_name:
                    count += 1
    return count


def _is_called_from_loop(nir_module, target_name: str) -> bool:
    """Check if any call to target_name is inside a loop body.

    Heuristic: if the call is in a block whose label contains 'while_body'
    or 'while_check', it's inside a loop.
    """
    for func in nir_module.functions:
        for block in getattr(func, 'blocks', []):
            label = getattr(block, 'label', '') or ''
            in_loop = 'while_body' in label or 'while_check' in label
            if not in_loop:
                continue
            for inst in block.instructions:
                if isinstance(inst, CallInst) and _get_callee_name(inst) == target_name:
                    return True
    return False


def _estimate_frequency(nir_module, target_name: str,
                        profiles: Dict) -> int:
    """Rough estimate of how often this function is called.

    If called from a loop with known iteration count, multiply.
    Otherwise 1 per call site.
    """
    freq = 0
    for func in nir_module.functions:
        for block in getattr(func, 'blocks', []):
            label = getattr(block, 'label', '') or ''
            for inst in block.instructions:
                if isinstance(inst, CallInst) and _get_callee_name(inst) == target_name:
                    if 'while_body' in label or 'while_check' in label:
                        # Inside a loop — estimate at least 100 iterations
                        freq += 100
                    else:
                        freq += 1
    return max(freq, 1)


def _is_pure(func) -> bool:
    """Check if a function is pure (no side effects).

    A pure function:
    - Does not call @set/@set8 (no array writes)
    - Does not call @alloc (no memory allocation)
    - Does not store to any pointer
    """
    from noodlecore.nir.ast import StoreInst
    for block in getattr(func, 'blocks', []):
        for inst in block.instructions:
            if isinstance(inst, StoreInst):
                return False
            if isinstance(inst, CallInst):
                callee = _get_callee_name(inst)
                if callee in ('set', 'set8', 'set16', 'set32', 'set64', 'alloc'):
                    return False
    return True


# Decision thresholds (tunable)
SMALL_FUNC_THRESHOLD = 15     # ≤ 15 NIR instructions = small
LARGE_FUNC_THRESHOLD = 40     # > 40 NIR instructions = large
HOT_LOOP_FREQUENCY = 50       # called ≥ 50 times (estimated) = hot


def analyze_inlining(nir_module,
                     backend_profiles: Dict = None) -> Dict[str, InliningProfile]:  # type: ignore
    """Analyze all functions and produce inlining decisions.

    Args:
        nir_module: NIR module with .functions list
        backend_profiles: Optional output from select_backends() for context

    Returns:
        Dict mapping function name → InliningProfile
    """
    call_graph = _build_call_graph(nir_module)
    recursive_funcs = _detect_recursion(call_graph)
    func_names = {f.name for f in nir_module.functions}

    profiles: Dict[str, InliningProfile] = {}

    for func in nir_module.functions:
        name = func.name
        num_insts = _count_instructions(func)
        num_sites = _count_call_sites(nir_module, name)
        is_rec = name in recursive_funcs
        is_pure = _is_pure(func)
        from_loop = _is_called_from_loop(nir_module, name)
        freq = _estimate_frequency(nir_module, name, backend_profiles or {})

        # ── Decision logic ──
        if name == 'main' or num_sites == 0:
            # Entry point or dead code — nobody calls it
            decision = InlineDecision.SKIP
            reason = "entry point or unused — no call sites"

        elif is_rec:
            # Recursive — can't inline
            decision = InlineDecision.NOINLINE
            reason = "recursive — cannot inline"

        elif num_sites == 1:
            # Only called once — always inline (no code bloat, saves call)
            decision = InlineDecision.ALWAYS_INLINE
            reason = f"single call site — inline saves call overhead, zero bloat"

        elif num_insts <= SMALL_FUNC_THRESHOLD:
            # Small function — inline regardless of call count
            decision = InlineDecision.ALWAYS_INLINE
            reason = f"small ({num_insts} insts ≤ {SMALL_FUNC_THRESHOLD}) — inline even with {num_sites} sites"

        elif from_loop and freq >= HOT_LOOP_FREQUENCY:
            # Called from inside a hot loop — inline to save per-iteration overhead
            decision = InlineDecision.ALWAYS_INLINE
            reason = f"hot loop ({freq} est calls) — inline to eliminate loop call overhead"

        elif num_insts > LARGE_FUNC_THRESHOLD and num_sites > 2:
            # Large function called many times — keep as call
            decision = InlineDecision.NOINLINE
            reason = f"large ({num_insts} insts > {LARGE_FUNC_THRESHOLD}) + {num_sites} sites — keep as call"

        else:
            # Default: let clang decide (mark as no-hint, clang -flto handles it)
            decision = InlineDecision.NOINLINE
            reason = f"medium ({num_insts} insts, {num_sites} sites) — let clang -flto decide"

        profiles[name] = InliningProfile(
            name=name,
            decision=decision,
            num_call_sites=num_sites,
            num_instructions=num_insts,
            is_recursive=is_rec,
            is_pure=is_pure,
            called_from_loop=from_loop,
            estimated_frequency=freq,
            reason=reason,
        )

    return profiles


def get_inline_attribute(profile: InliningProfile) -> str:
    """Get the LLVM IR attribute string for an inlining decision.

    Returns one of:
      - "alwaysinline"   → force inline
      - "noinline"       → prevent inline
      - ""               → no hint (clang decides)
    """
    if profile.decision == InlineDecision.ALWAYS_INLINE:
        return "alwaysinline"
    elif profile.decision == InlineDecision.NOINLINE:
        return "noinline"
    return ""


def get_c_inline_attribute(profile: InliningProfile) -> str:
    """Get the C attribute string for an inlining decision.

    Returns one of:
      - "__attribute__((always_inline)) static inline"
      - "__attribute__((noinline))"
      - ""
    """
    if profile.decision == InlineDecision.ALWAYS_INLINE:
        return "__attribute__((always_inline)) static inline"
    elif profile.decision == InlineDecision.NOINLINE:
        return "__attribute__((noinline))"
    return ""
