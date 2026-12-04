# -*- coding: utf-8 -*-
"""
NIR Optimizer

Implements optimization passes for NIR (Noodle Intermediate Representation):
- Constant folding
- Dead code elimination
- Common subexpression elimination
- SIMD auto-vectorization (enabled by default)

Usage:
    optimizer = NIROptimizer()
    optimizer.add_default_passes()  # Includes SIMD by default
    optimized_module, stats = optimizer.optimize(module)
    
    # Or disable SIMD:
    optimizer.add_default_passes(enable_simd=False)

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Updated: 2026-03-09 - Added SIMD auto-vectorization to default passes 
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from dataclasses import dataclass
from typing import Optional
from abc import ABC, abstractmethod
from .ast import (
    NIRModule,
    Function,
    BasicBlock,
    NIRInstruction,
    Register,
    Literal,
    NIROperand,
    MemoryRef,
    ArithmeticInst,
    ICmpInst,
    SelectInst,
    LoadInst,
    StoreInst,
    AllocInst,
    CallInst,
    GEPInst,
    BitcastInst,
    BranchInst,
    ConditionalBranchInst,
    ReturnInst,
    TensorMatmulInst,
    TensorReluInst,
    AttentionScaledDotInst,
    AttentionMultiHeadInst,
    NormLayerInst,
    NormBatchInst,
    ActivationInst,
    # Fase 1.2: nieuwe matrix/cache/GPU instructies
    MatrixLoadInst,
    MatrixStoreInst,
    MatrixMultiplyInst2,
    MatrixTransposeInst2,
    PrefetchInst,
    CacheHintInst,
    SharedMemoryLoadInst,
    SharedMemoryStoreInst,
)

# =====================
# Optimization Pass Interface
# =====================


@dataclass
class OptimizationStats:
    """Statistics for optimization passes."""

    instructions_removed: int = 0
    instructions_simplified: int = 0
    constants_folded: int = 0
    dead_code_removed: int = 0
    cse_eliminated: int = 0
    
    # SIMD auto-vectorization stats
    loops_analyzed: int = 0
    loops_vectorized: int = 0
    loops_rejected: int = 0
    scalar_instructions_converted: int = 0
    simd_instructions_generated: int = 0
    estimated_speedup: float = 1.0
    simd_available: bool = False

    def merge(self, other: "OptimizationStats") -> None:
        """Merge statistics from another pass."""
        self.instructions_removed += other.instructions_removed
        self.instructions_simplified += other.instructions_simplified
        self.constants_folded += other.constants_folded
        self.dead_code_removed += other.dead_code_removed
        self.cse_eliminated += other.cse_eliminated
        # SIMD stats
        self.loops_analyzed += other.loops_analyzed
        self.loops_vectorized += other.loops_vectorized
        self.loops_rejected += other.loops_rejected
        self.scalar_instructions_converted += other.scalar_instructions_converted
        self.simd_instructions_generated += other.simd_instructions_generated
        if other.estimated_speedup > 1.0:
            self.estimated_speedup = max(self.estimated_speedup, other.estimated_speedup)
        self.simd_available = self.simd_available or other.simd_available


class InstructionAnalysis:
    """
    Shared utility methods for analyzing NIR instructions.

    This class provides common functionality used by multiple optimization passes
    to avoid code duplication across ConstantFolding, DeadCodeElimination, and CSE.
    """

    @staticmethod
    def get_operands(inst: NIRInstruction) -> list[NIROperand]:
        """
        Get all operands used by an instruction.

        Args:
            inst: The instruction to analyze

        Returns:
            List of operands (Register, Literal, or MemoryRef)
        """
        operands = []

        if isinstance(inst, (ArithmeticInst, ICmpInst)):
            operands.extend([inst.operand1, inst.operand2])
        elif isinstance(inst, SelectInst):
            # select gebruikt condition + beide
            # takken. Zonder deze regel zag DCE de defs van de
            # select-operanden als dood en verwijderde ze (undefined
            # registers in de body — CPU-builds gaven garbage).
            operands.extend(
                [inst.condition, inst.true_value, inst.false_value])
        elif isinstance(inst, LoadInst):
            operands.append(InstructionAnalysis._unwrap_address(inst.address))
        elif isinstance(inst, StoreInst):
            operands.extend([
                InstructionAnalysis._unwrap_address(inst.address),
                inst.value,
            ])
        elif isinstance(inst, GEPInst):
            #  fix: GEP-base + indices zijn uses. Zonder deze
            # regel DCE't de pass LoadInsts waar GEP's van afhangen
            # (undefined value in LLVM output).
            operands.append(inst.base_ptr)
            operands.extend(inst.indices or [])
        elif isinstance(inst, BitcastInst):
            #  fix: bitcast-bron is een use. Zonder deze regel
            # DCE't de pass de LoadInst vóór `x as float` — de C-backend
            # emitte dan een spook-reg (0) en de cast print stíél 0.
            operands.append(inst.value)
        elif isinstance(inst, ConditionalBranchInst):
            operands.append(inst.condition)
        elif isinstance(inst, ReturnInst) and inst.value:
            operands.append(inst.value)
        elif isinstance(inst, CallInst):
            operands.extend(inst.arguments)
        elif isinstance(inst, TensorMatmulInst):
            operands.extend([inst.operand1, inst.operand2])
        elif isinstance(inst, TensorReluInst):
            operands.append(inst.operand)
        elif isinstance(inst, AttentionScaledDotInst):
            operands.extend([inst.query, inst.key, inst.value])
        elif isinstance(inst, AttentionMultiHeadInst):
            operands.extend([inst.query, inst.key, inst.value, inst.num_heads])
        elif isinstance(inst, (NormLayerInst, NormBatchInst)):
            operands.extend([inst.input, inst.gamma, inst.beta])
        elif isinstance(inst, ActivationInst):
            operands.append(inst.input)
        elif isinstance(inst, MatrixLoadInst):
            operands.extend([inst.base_addr, inst.stride])
        elif isinstance(inst, MatrixStoreInst):
            operands.extend([inst.src, inst.base_addr, inst.stride])
        elif isinstance(inst, MatrixMultiplyInst2):
            operands.extend([inst.matrix_a, inst.matrix_b, inst.matrix_c,
                            inst.m_dim, inst.k_dim, inst.n_dim])
        elif isinstance(inst, MatrixTransposeInst2):
            operands.append(inst.src)
        elif isinstance(inst, PrefetchInst):
            operands.append(inst.addr)
        elif isinstance(inst, CacheHintInst):
            operands.append(inst.addr)
        elif isinstance(inst, SharedMemoryLoadInst):
            operands.append(inst.addr)
        elif isinstance(inst, SharedMemoryStoreInst):
            operands.extend([inst.src, inst.addr])

        # GENESTE instructies als operand (nc_to_nir emitteert
        # StoreInst(value=GEPInst(..., no_load=True)) voor pointer-tekst
        # zoals tok.text = source+start). De elif-keten hierboven voegt
        # zo'n value toe als operand-OBJECT, maar hij is geen Register/
        # Literal/MemoryRef — collect_used_registers zag hem daardoor
        # over het hoofd, DCE ruimde de load-def van de GEP-index op en
        # de LLVM-generator viel terug op _box_unknown_name (temp-naam
        # als string-literal + ptrtoint als index -> tok.text =
        # source + adres("load_9146") = 2*source-41611, bewezen 20okt).
        # Fix: elke operand die zelf een NIRInstruction is, recursief
        # openen zodat base_ptr + indices als uses tellen.
        if operands:
            expanded: list[NIROperand] = []
            seen_insts = {id(inst)}
            stack = list(operands)
            while stack:
                op = stack.pop()
                if isinstance(op, NIRInstruction):
                    if id(op) in seen_insts:
                        continue
                    seen_insts.add(id(op))
                    stack.extend(InstructionAnalysis.get_operands(op))
                else:
                    expanded.append(op)
            operands = expanded

        return operands

    @staticmethod
    def get_result_register(inst: NIRInstruction) -> Optional[Register]:
        """
        Get the result/destination register of an instruction, if any.

        Args:
            inst: The instruction to analyze

        Returns:
            The result Register or None if instruction has no result
        """
        if hasattr(inst, "dest") and isinstance(inst.dest, Register):
            return inst.dest
        if hasattr(inst, "result") and isinstance(inst.result, Register):
            return inst.result
        return None

    @staticmethod
    def collect_used_registers(func: Function) -> set[str]:
        """
        Collect all registers that are used as operands in a function.

        Args:
            func: The function to analyze

        Returns:
            Set of register names that are used
        """
        used = set()

        for block in func.blocks:
            for inst in block.instructions:
                for operand in InstructionAnalysis.get_operands(inst):
                    if isinstance(operand, Register):
                        used.add(operand.name)
                    elif isinstance(operand, str):
                        # MemoryRef.address kan een KALE
                        # naam-string zijn (nc_to_nir new_temp, zoals
                        # gep_addr_29136 bij arr[i]-adressering). De def
                        # van die naam is een Register met dezelfde naam.
                        # Zonder deze tak ziet DCE de use niet, verwijdert
                        # de GEP/Arithmetic-def en valt de LLVM-generator
                        # terug op ghost-allocas: elk gebruik wordt dan
                        # adres 0 -> NULL-stores/reads -> SEGV (bewezen
                        # 20okt: sql_parse_select+173620, slot exact NULL).
                        used.add(operand)
                    elif isinstance(operand, MemoryRef):
                        addr = operand.address
                        if isinstance(addr, str):
                            used.add(addr)
                        elif isinstance(addr, Register):
                            used.add(addr.name)

        return used

    @staticmethod
    def operand_key(operand: NIROperand) -> str:
        """
        Get a string key for an operand (used for CSE hashing).

        Args:
            operand: The operand to key

        Returns:
            String key like "reg:x" or "lit:42"
        """
        if isinstance(operand, Register):
            return f"reg:{operand.name}"
        elif isinstance(operand, Literal):
            return f"lit:{operand.value}"
        elif isinstance(operand, MemoryRef):
            if operand.address is not None:
                return f"mem:{InstructionAnalysis.operand_key(operand.address)}"
            return "mem:none"
        else:
            return str(operand)

    @staticmethod
    def _unwrap_address(addr: NIROperand) -> NIROperand:
        """
        Unwrap a MemoryRef to its underlying address operand.
        If addr is not a MemoryRef (e.g. Register or Literal), return as-is.
        """
        if isinstance(addr, MemoryRef):
            return addr.address if addr.address is not None else addr
        return addr


class OptimizationPass(ABC):
    """Base class for all optimization passes."""

    name: str = "base"
    description: str = "Base optimization pass"

    # Shared analysis utilities
    analysis = InstructionAnalysis()

    @abstractmethod
    def run(self, module: NIRModule) -> tuple[NIRModule, OptimizationStats]:
        """
        Run the optimization pass on a module.

        Args:
            module: The NIR module to optimize

        Returns:
            Tuple of (optimized module, optimization statistics)
        """
        pass

    def should_run(self, module: NIRModule) -> bool:
        """
        Check if this pass should run on the given module.
        Override for conditional passes.
        """
        return True


# =====================
# Constant Folding Pass
# =====================


class ConstantFoldingPass(OptimizationPass):
    """
    Constant folding optimization pass.

    Evaluates constant expressions at compile time:
    - Arithmetic operations on literals
    - Comparison operations on literals
    - Simplifies constant expressions
    """

    name = "constant_folding"
    description = "Fold constant expressions at compile time"

    def run(self, module: NIRModule) -> tuple[NIRModule, OptimizationStats]:
        stats = OptimizationStats()

        for func in module.functions:
            for block in func.blocks:
                self._fold_block(block, stats)

        return module, stats

    def _fold_block(self, block: BasicBlock, stats: OptimizationStats) -> None:
        """Fold constants in a basic block."""
        new_instructions = []

        for inst in block.instructions:
            folded = self._fold_instruction(inst, stats)
            if folded:
                new_instructions.append(folded)
            else:
                new_instructions.append(inst)

        block.instructions = new_instructions

    def _fold_instruction(
        self, inst: NIRInstruction, stats: OptimizationStats
    ) -> Optional[NIRInstruction]:
        """Attempt to fold an instruction. Returns new instruction or None if unchanged."""

        if isinstance(inst, ArithmeticInst):
            return self._fold_arithmetic(inst, stats)

        elif isinstance(inst, ICmpInst):
            return self._fold_icmp(inst, stats)

        return None

    def _fold_arithmetic(
        self, inst: ArithmeticInst, stats: OptimizationStats
    ) -> Optional[NIRInstruction]:
        """Fold arithmetic operations on constants."""
        # Check if both operands are literals
        if not isinstance(inst.operand1, Literal) or not isinstance(inst.operand2, Literal):
            return None

        val1 = inst.operand1.value
        val2 = inst.operand2.value

        # Only fold numeric types
        if not (isinstance(val1, (int, float)) and isinstance(val2, (int, float))):
            return None

        result = None
        op = inst.opcode.lower()

        try:
            if op == "add":
                result = val1 + val2
            elif op == "sub":
                result = val1 - val2
            elif op == "mul":
                result = val1 * val2
            elif op == "div":
                if val2 == 0:
                    return None  # Don't fold division by zero
                result = (
                    val1 / val2
                    if isinstance(val1, float) or isinstance(val2, float)
                    else val1 // val2
                )
            elif op == "mod":
                if val2 == 0:
                    return None
                result = val1 % val2
            elif op == "and":
                result = val1 & val2
            elif op == "or":
                result = val1 | val2
            elif op == "xor":
                result = val1 ^ val2
            elif op == "shl":
                result = val1 << val2
            elif op == "shr":
                result = val1 >> val2
            else:
                return None
        except (TypeError, ValueError, OverflowError):
            return None

        stats.constants_folded += 1
        stats.instructions_simplified += 1

        # Create a copy instruction with the folded result
        # Replace the arithmetic with a move to the destination
        folded = ArithmeticInst(
            opcode="mov",
            dest=inst.dest,
            operand1=Literal(value=result),
            operand2=Literal(value=0),  # Second operand unused for mov
            result=inst.result,
            line=inst.line,
        )

        return folded

    def _fold_icmp(self, inst: ICmpInst, stats: OptimizationStats) -> Optional[NIRInstruction]:
        """Fold comparison operations on constants."""
        if not isinstance(inst.operand1, Literal) or not isinstance(inst.operand2, Literal):
            return None

        val1 = inst.operand1.value
        val2 = inst.operand2.value

        if not (isinstance(val1, (int, float, bool)) and isinstance(val2, (int, float, bool))):
            return None

        pred = inst.predicate.lower()
        result = None

        if pred in ("eq", "=="):
            result = val1 == val2
        elif pred in ("ne", "!="):
            result = val1 != val2
        elif pred in ("gt", ">"):
            result = val1 > val2
        elif pred in ("ge", ">="):
            result = val1 >= val2
        elif pred in ("lt", "<"):
            result = val1 < val2
        elif pred in ("le", "<="):
            result = val1 <= val2
        else:
            return None

        stats.constants_folded += 1
        stats.instructions_simplified += 1

        # Replace with literal result
        folded = ICmpInst(
            predicate="eq",
            operand1=Literal(value=1 if result else 0),
            operand2=Literal(value=1),
            dest=inst.dest,
            result=inst.result,
            line=inst.line,
        )

        return folded


# =====================
# Dead Code Elimination Pass
# =====================


class DeadCodeEliminationPass(OptimizationPass):
    """
    Dead code elimination pass.

    Removes instructions that:
    - Have no side effects
    - Their results are never used
    - Are not control flow instructions
    """

    name = "dead_code_elimination"
    description = "Remove dead code (unused computations)"

    # Instructions with side effects that should never be removed
    SIDE_EFFECT_INSTRUCTIONS = {
        StoreInst,
        CallInst,
        BranchInst,
        ConditionalBranchInst,
        ReturnInst,
        AllocInst,
    }

    def run(self, module: NIRModule) -> tuple[NIRModule, OptimizationStats]:
        stats = OptimizationStats()

        for func in module.functions:
            self._eliminate_dead_code(func, stats)

        return module, stats

    def _eliminate_dead_code(self, func: Function, stats: OptimizationStats) -> None:
        """Eliminate dead code in a function."""
        # Iterate until no more changes
        changed = True
        while changed:
            changed = False

            # Collect all used registers
            used_registers = self._collect_used_registers(func)

            # Remove unused instructions
            for block in func.blocks:
                new_instructions = []

                for inst in block.instructions:
                    if self._is_dead(inst, used_registers):
                        stats.dead_code_removed += 1
                        stats.instructions_removed += 1
                        changed = True
                    else:
                        new_instructions.append(inst)

                block.instructions = new_instructions

    def _collect_used_registers(self, func: Function) -> set[str]:
        """Collect all registers that are used in the function."""
        return self.analysis.collect_used_registers(func)

    def _is_dead(self, inst: NIRInstruction, used_registers: set[str]) -> bool:
        """Check if an instruction is dead (can be removed)."""
        # Never remove instructions with side effects
        if type(inst) in self.SIDE_EFFECT_INSTRUCTIONS:
            return False

        # Check if result register is used
        result_reg = self.analysis.get_result_register(inst)
        return bool(result_reg and result_reg.name not in used_registers)


# =====================
# Common Subexpression Elimination Pass
# =====================


class CommonSubexpressionEliminationPass(OptimizationPass):
    """
    Common subexpression elimination pass.

    Identifies and eliminates redundant computations:
    - Same operation with same operands
    - Within the same basic block
    """

    name = "common_subexpression_elimination"
    description = "Eliminate redundant computations"

    # Instructions that can be CSE'd
    CSE_CANDIDATES = {
        ArithmeticInst,
        ICmpInst,
        LoadInst,
        TensorMatmulInst,
        TensorReluInst,
        ActivationInst,
    }

    def run(self, module: NIRModule) -> tuple[NIRModule, OptimizationStats]:
        stats = OptimizationStats()

        for func in module.functions:
            for block in func.blocks:
                self._eliminate_cse_block(block, stats)

        return module, stats

    def _eliminate_cse_block(self, block: BasicBlock, stats: OptimizationStats) -> None:
        """Eliminate common subexpressions in a basic block."""
        # Map from expression hash to result register
        expr_map: dict[str, Register] = {}

        new_instructions = []

        for inst in block.instructions:
            if type(inst) in self.CSE_CANDIDATES:
                expr_key = self._get_expression_key(inst)

                if expr_key and expr_key in expr_map:
                    # Found a duplicate - replace with move from existing result
                    existing_reg = expr_map[expr_key]
                    dest_reg = self.analysis.get_result_register(inst)

                    if dest_reg and dest_reg.name != existing_reg.name:
                        # Replace instruction with a copy
                        stats.cse_eliminated += 1
                        stats.instructions_simplified += 1

                        # Create a move instruction
                        copy_inst = ArithmeticInst(
                            opcode="mov",
                            dest=dest_reg,
                            operand1=existing_reg,
                            operand2=Literal(value=0),
                            result=dest_reg,
                            line=inst.line,
                        )
                        new_instructions.append(copy_inst)
                        continue
                else:
                    # New expression - record it
                    if expr_key:
                        dest_reg = self.analysis.get_result_register(inst)
                        if dest_reg:
                            expr_map[expr_key] = dest_reg
            elif isinstance(inst, StoreInst):
                #  (23aug): CSE-load-invalidatie. Een store naar
                # adres A maakt elke eerder gecachte load van A (en alle
                # daarvan afgeleide expressies) ongeldig. Zonder dit
                # hergebruikte CSE een load van vóór de store voor reads
                # erna -> stille getallencorruptie (x = x + 5; print(x)
                # printte de oude x). Verwijder de exacte load-key van
                # dit adres PLUS alle arith/icmp-keys waar die load in
                # voorkomt (afgeleiden) — conservatief: drop alle keys
                # die de geladen register(s) refereren.
                addr_key = InstructionAnalysis.operand_key(
                    InstructionAnalysis._unwrap_address(inst.address))
                bad_load = f"load:{addr_key}"
                if bad_load in expr_map:
                    loaded = expr_map.pop(bad_load)
                    # afgeleide expressies die het geladen register
                    # gebruiken zijn ook gestale
                    dead = {k for k, r in expr_map.items()
                            if r.name == loaded.name}
                    for k in dead:
                        del expr_map[k]
            elif isinstance(inst, CallInst):
                # Conservatief: een call kan door pointers schrijven.
                # Drop alle gecachte loads (arith/icmp over registers
                # blijven geldig — registers kan een call niet aliassen
                # in NIR single-assignment-gebruik binnen dit pad).
                for k in [k for k in expr_map if k.startswith("load:")]:
                    del expr_map[k]

            new_instructions.append(inst)

        block.instructions = new_instructions

    def _get_expression_key(self, inst: NIRInstruction) -> Optional[str]:
        """Get a hash key for an expression (instruction)."""
        if isinstance(inst, ArithmeticInst):
            return f"arith:{inst.opcode}:{self.analysis.operand_key(inst.operand1)}:{self.analysis.operand_key(inst.operand2)}"

        elif isinstance(inst, ICmpInst):
            return f"icmp:{inst.predicate}:{self.analysis.operand_key(inst.operand1)}:{self.analysis.operand_key(inst.operand2)}"

        elif isinstance(inst, LoadInst):
            return f"load:{self.analysis.operand_key(InstructionAnalysis._unwrap_address(inst.address))}"

        elif isinstance(inst, TensorMatmulInst):
            return f"matmul:{self.analysis.operand_key(inst.operand1)}:{self.analysis.operand_key(inst.operand2)}"

        elif isinstance(inst, TensorReluInst):
            return f"relu:{self.analysis.operand_key(inst.operand)}"

        elif isinstance(inst, ActivationInst):
            return f"act:{inst.opcode}:{self.analysis.operand_key(inst.input)}"

        return None


# =====================
# Main Optimizer
# =====================


class NIROptimizer:
    """
    Main NIR optimizer that runs multiple optimization passes.

    Usage:
        optimizer = NIROptimizer()
        optimizer.add_pass(ConstantFoldingPass())
        optimizer.add_pass(DeadCodeEliminationPass())
        optimizer.add_pass(CommonSubexpressionEliminationPass())

        optimized_module, stats = optimizer.optimize(module)
        print(f"Optimized: {stats.instructions_simplified} simplifications")
    """

    def __init__(self, passes: Optional[list[OptimizationPass]] = None):
        self.passes: list[OptimizationPass] = passes or []
        self.max_iterations: int = 10  # Max iterations for fixed-point optimization

    def add_pass(self, opt_pass: OptimizationPass) -> "NIROptimizer":
        """Add an optimization pass."""
        self.passes.append(opt_pass)
        return self

    def add_default_passes(self, enable_simd: bool = True) -> "NIROptimizer":
        """Add the default set of optimization passes.
        
        Args:
            enable_simd: legacy parameter (genegeerd — zie hieronder)
        
         (21sep): de AutoVectorizerPass is STANDAARD UIT. Bewijs
        (run-scratch/noo1040, clang -c validatie van 452 stdlib .ll-dumps):
        19/19 bestanden met .vector-blocks waren clang-INVALID, 0 valide.
        De pass verwijdert loop-headers, emit vector-stores naar nooit-
        gedefinieerde registers, `%i_vec = add i64 %i_vec, None` (letterlijke
        Python None) en scalaire literals in <8 x float>-stores; int-loops
        worden als F32 gevectoriseerd. Er is géén gemeten geval waarin de
        pass correcte IR produceert. Machine-vectorisatie blijft aan clang
        -O2/-O3 (eigen vectorizer) —zelfde keuze als de C-backend-route
        (cli.py use_simd=False, ). Expliciete opt-in voor onderzoek:
        optimizer.add_pass(AutoVectorizerPass()) zelf aanroepen.
        """
        self.add_pass(ConstantFoldingPass())
        self.add_pass(DeadCodeEliminationPass())
        self.add_pass(CommonSubexpressionEliminationPass())
        
        # SIMD auto-vectorization  — default UIT,
        # zie docstring. Parameter blijft geaccepteerd voor backward-compat.
        _ = enable_simd

        return self

    def optimize(
        self, module: NIRModule, max_iterations: Optional[int] = None
    ) -> tuple[NIRModule, OptimizationStats]:
        """
        Run all optimization passes on a module.

        Args:
            module: The NIR module to optimize
            max_iterations: Maximum number of iterations (default: self.max_iterations)

        Returns:
            Tuple of (optimized module, combined statistics)
        """
        if max_iterations is None:
            max_iterations = self.max_iterations

        total_stats = OptimizationStats()

        # Run passes iteratively until fixed point or max iterations
        for _iteration in range(max_iterations):
            changed = False
            iteration_stats = OptimizationStats()

            for opt_pass in self.passes:
                if opt_pass.should_run(module):
                    module, stats = opt_pass.run(module)
                    iteration_stats.merge(stats)

            # Check if any optimizations were made
            if (
                iteration_stats.instructions_simplified > 0
                or iteration_stats.instructions_removed > 0
            ):
                changed = True
                total_stats.merge(iteration_stats)

            if not changed:
                break

        return module, total_stats

    def optimize_function(self, func: Function) -> tuple[Function, OptimizationStats]:
        """
        Optimize a single function.

        Args:
            func: The function to optimize

        Returns:
            Tuple of (optimized function, optimization statistics)
        """
        # Create a temporary module with just this function
        module = NIRModule(functions=[func])

        # Optimize
        optimized_module, stats = self.optimize(module)

        # Return the optimized function
        return optimized_module.functions[0], stats


# =====================
# Utility Functions
# =====================


def optimize_module(module: NIRModule, level: int = 2) -> tuple[NIRModule, OptimizationStats]:
    """
    Convenience function to optimize a module.

    Args:
        module: The NIR module to optimize
        level: Optimization level (0=none, 1=basic, 2=standard, 3=aggressive)

    Returns:
        Tuple of (optimized module, statistics)
    """
    if level == 0:
        return module, OptimizationStats()

    optimizer = NIROptimizer()

    if level >= 1:
        optimizer.add_pass(ConstantFoldingPass())
        optimizer.add_pass(DeadCodeEliminationPass())

    if level >= 2:
        optimizer.add_pass(CommonSubexpressionEliminationPass())
        # SIMD auto-vectorization:  default UIT — 19/19 gemeten
        # .ll-emissies met .vector-blocks waren clang-invalid (kapotte NIR:
        # headers weg, None-operands, ongedefinieerde vector-regs).
        # Machine-vectorisatie = clang -O2/-O3. Opt-in: zelf add_pass'en.

    if level >= 3:
        # Aggressive: run multiple iterations
        optimizer.max_iterations = 20

    return optimizer.optimize(module)


def create_optimizer(level: int = 2) -> NIROptimizer:
    """
    Create a configured optimizer.

    Args:
        level: Optimization level (0=none, 1=basic, 2=standard, 3=aggressive)

    Returns:
        Configured NIROptimizer instance
    """
    optimizer = NIROptimizer()

    if level >= 1:
        optimizer.add_pass(ConstantFoldingPass())
        optimizer.add_pass(DeadCodeEliminationPass())

    if level >= 2:
        optimizer.add_pass(CommonSubexpressionEliminationPass())
        # SIMD auto-vectorization (8-16x speedup for numerical loops)
        try:
            from ..simd.auto_vectorizer import AutoVectorizerPass
            optimizer.add_pass(AutoVectorizerPass())
        except ImportError:
            pass  # SIMD not available, skip

    if level >= 3:
        optimizer.max_iterations = 20

    return optimizer


# =====================
# Example Usage
# =====================

if __name__ == "__main__":
    # Example: Create and optimize a simple module

    from .ast import NIRModule, Function, BasicBlock, Parameter
    from .ast import Register, Literal, PrimitiveType, PrimitiveTypeNode

    # Create a simple function with constant folding opportunity
    func = Function(
        name="test",
        parameters=[
            Parameter(type=PrimitiveTypeNode(PrimitiveType.I32), register=Register(name="x"))
        ],
        return_type=PrimitiveTypeNode(PrimitiveType.I32),
        blocks=[
            BasicBlock(
                label="entry",
                instructions=[
                    ArithmeticInst(
                        opcode="add",
                        dest=Register(name="t1"),
                        operand1=Literal(5),
                        operand2=Literal(3),
                        result=Register(name="t1"),
                    ),
                    ArithmeticInst(
                        opcode="mul",
                        dest=Register(name="t2"),
                        operand1=Register(name="t1"),
                        operand2=Literal(2),
                        result=Register(name="t2"),
                    ),
                    ReturnInst(value=Register(name="t2")),
                ],
            )
        ],
    )

    module = NIRModule(functions=[func])

    print("Before optimization:")
    print(module)
    print()

    # Optimize
    optimizer = NIROptimizer()
    optimizer.add_default_passes()
    optimized, stats = optimizer.optimize(module)

    print("After optimization:")
    print(optimized)
    print()
    print("Statistics:")
    print(f"  Constants folded: {stats.constants_folded}")
    print(f"  Dead code removed: {stats.dead_code_removed}")
    print(f"  CSE eliminated: {stats.cse_eliminated}")
    print(f"  Instructions simplified: {stats.instructions_simplified}")
