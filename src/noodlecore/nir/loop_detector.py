#!/usr/bin/env python3
"""
MLIR Affine Loop Detector — Detects while-loop patterns in NIR and converts
them to affine.for loops for MLIR optimization (fusion, tiling, vectorization).

Pattern recognized (NC while-loop):
  while_check:  %t = load [%iter]; %c = cmp.slt %t, %bound; cond_br %c, body, exit
  while_body:   ... ; br while_check  (for innermost loop)
  while_exit:   %step = add %iter_loaded, 1; store [%iter], %step; br outer_check

For nested loops:
  while_body:   ... ; br next_check  (falls through to inner loop)
"""

from typing import Dict, List, Optional, Tuple, Set
from dataclasses import dataclass, field

from .ast import (
    NIRModule,
    Function as NIRFunction,
    BasicBlock,
    AllocInst, LoadInst, StoreInst, ArithmeticInst,
    BranchInst, ConditionalBranchInst, ReturnInst,
    CallInst, ICmpInst,
    Register, GlobalSymbol, Literal, MemoryRef,
)


@dataclass
class LoopInfo:
    """Information about a detected while-loop"""
    header_label: str          # while_check block
    body_label: str            # while_body block
    exit_label: str            # while_exit block
    iter_var: str              # name of iteration variable (e.g. "row", "k")
    bound_var: Optional[str]   # name of bound variable, or None if literal
    bound_literal: Optional[int]  # literal bound value, or None
    step: int = 1              # step value (usually 1)
    predicate: str = "slt"     # comparison predicate
    # For nested loops
    parent: Optional['LoopInfo'] = None
    children: List['LoopInfo'] = field(default_factory=list)
    # All blocks in the loop body (between header and exit)
    body_blocks: List[str] = field(default_factory=list)


class LoopDetector:
    """Detects while-loop patterns in NIR functions"""

    def detect(self, func: NIRFunction) -> List[LoopInfo]:
        """Detect all loops in a function. Returns list of outermost loops."""
        label_to_idx = {b.label: i for i, b in enumerate(func.blocks)}

        loops = []
        for i, block in enumerate(func.blocks):
            loop = self._try_detect_loop(func, block, label_to_idx)
            if loop:
                loops.append(loop)

        # Build nesting relationships
        outer_loops = self._build_nesting(loops)
        return outer_loops

    def _try_detect_loop(self, func: NIRFunction, block: BasicBlock,
                         label_to_idx: Dict[str, int]) -> Optional[LoopInfo]:
        """Try to detect a loop starting from this block (as header)"""
        term = block.instructions[-1] if block.instructions else None
        if not isinstance(term, ConditionalBranchInst):
            return None

        # Find the comparison instruction
        cmp = None
        for inst in block.instructions:
            if isinstance(inst, ICmpInst):
                cmp = inst
                break
        if not cmp:
            return None

        # Extract iteration variable: trace cmp.operand1 back to its load
        iter_var = self._trace_load_to_memvar(block, cmp.operand1)
        if not iter_var:
            return None

        # Extract bound
        bound_var = None
        bound_literal = None
        if isinstance(cmp.operand2, Literal):
            bound_literal = cmp.operand2.value
        elif isinstance(cmp.operand2, Register):
            bound_var = self._trace_load_to_memvar(block, cmp.operand2)
            # If bound is a parameter (no load in this block), it's a direct SSA value
            if not bound_var:
                bound_var = cmp.operand2.name

        body_label = term.true_target
        exit_label = term.false_target

        # Find the step: search all blocks for iter_var += step
        step = self._find_step(func, iter_var, label_to_idx)

        # Collect all body blocks (between header and exit, including nested)
        body_blocks = self._collect_body_blocks(func, body_label, exit_label, label_to_idx)

        return LoopInfo(
            header_label=block.label,
            body_label=body_label,
            exit_label=exit_label,
            iter_var=iter_var,
            bound_var=bound_var,
            bound_literal=bound_literal,
            step=step,
            predicate=cmp.predicate,
            body_blocks=body_blocks,
        )

    def _trace_load_to_memvar(self, block: BasicBlock, operand) -> Optional[str]:
        """Trace a Register operand back to the memory variable it was loaded from"""
        if not isinstance(operand, Register):
            return None
        reg_name = operand.name
        for inst in block.instructions:
            if isinstance(inst, LoadInst) and inst.dest and inst.dest.name == reg_name:
                if isinstance(inst.address, MemoryRef):
                    if hasattr(inst.address, 'address') and hasattr(inst.address.address, 'name'):
                        return inst.address.address.name
        return None

    def _find_step(self, func: NIRFunction, iter_var: str,
                   label_to_idx: Dict[str, int]) -> int:
        """Find the step value for the iteration variable.

        The step is in a store like: %step = add %iter_loaded, CONST; store [%iter], %step
        NOT in the initialization: store [%iter], 0
        """
        for block in func.blocks:
            for i, inst in enumerate(block.instructions):
                if not isinstance(inst, StoreInst):
                    continue
                addr_name = None
                if isinstance(inst.address, MemoryRef) and hasattr(inst.address, 'address'):
                    addr_name = inst.address.address.name
                if addr_name != iter_var:
                    continue
                # Found store to iter_var — check if it's iter + constant
                if isinstance(inst.value, Literal):
                    # This is initialization (store 0) — skip if there's another store
                    continue
                elif isinstance(inst.value, Register):
                    step_reg = inst.value.name
                    # Find the arithmetic inst that produced step_reg in same block
                    for inst2 in block.instructions:
                        if (isinstance(inst2, ArithmeticInst)
                                and inst2.dest and inst2.dest.name == step_reg
                                and inst2.opcode == "add"
                                and isinstance(inst2.operand2, Literal)):
                            return inst2.operand2.value
        return 1  # default step

    def _collect_body_blocks(self, func: NIRFunction, body_label: str,
                             exit_label: str, label_to_idx: Dict[str, int]) -> List[str]:
        """Collect all block labels that belong to the loop body"""
        visited = set()
        queue = [body_label]
        result = []
        while queue:
            label = queue.pop(0)
            if label in visited or label == exit_label:
                continue
            visited.add(label)
            result.append(label)

            idx = label_to_idx.get(label)
            if idx is None:
                continue
            block = func.blocks[idx]
            term = block.instructions[-1] if block.instructions else None
            if isinstance(term, BranchInst):
                queue.append(term.target)
            elif isinstance(term, ConditionalBranchInst):
                queue.append(term.true_target)
                queue.append(term.false_target)
        return result

    def _build_nesting(self, loops: List[LoopInfo]) -> List[LoopInfo]:
        """Build parent-child relationships between loops.

        For each loop, find its TIGHTEST enclosing loop (smallest body that contains it).
        """
        if len(loops) <= 1:
            return loops

        for loop in loops:
            best_parent = None
            best_body_size = float('inf')
            for other in loops:
                if other == loop:
                    continue
                if loop.header_label in other.body_blocks:
                    if len(other.body_blocks) < best_body_size:
                        best_body_size = len(other.body_blocks)
                        best_parent = other
            if best_parent:
                loop.parent = best_parent
                best_parent.children.append(loop)

        outer = [l for l in loops if l.parent is None]
        return outer
