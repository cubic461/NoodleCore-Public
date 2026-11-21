# -*- coding: utf-8 -*-
"""
NIR Validator - Comprehensive validation for NIR modules

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""
"""
NIR Validator - Comprehensive validation for NIR modules

This module provides validation for NIR (Noodle Intermediate Representation):
- Type checking: Ensures all operations use correct types
- SSA validation: Validates Static Single Assignment form
- Control flow validation: Ensures well-formed control flow graphs

Usage:
    from noodlecore.nir.validator import validate_module, NIRValidator
    
    # Quick validation
    is_valid, errors = validate_module(module)
    
    # Detailed validation with options
    validator = NIRValidator(strict_ssa=True)
    result = validator.validate(module)
    print(result.report())
"""

from dataclasses import dataclass, field
from typing import Dict, List, Set, Optional, Tuple
from enum import Enum
from collections import defaultdict

from .ast import (
    NIRModule, Function, BasicBlock, NIRInstruction,
    Register, Literal, NIROperand,
    NIRType, PrimitiveTypeNode, PrimitiveType,
    TensorType, FunctionType,
    ArithmeticInst, ICmpInst,
    LoadInst, StoreInst, AllocInst, CallInst,
    BranchInst, ConditionalBranchInst, ReturnInst,
    TensorNewInst, TensorMatmulInst, TensorReluInst,
    AttentionScaledDotInst, AttentionMultiHeadInst,
    NormLayerInst, NormBatchInst, ActivationInst
)


# ============================================================================
# Validation Errors
# ============================================================================

class ValidationErrorSeverity(Enum):
    """Severity levels for validation errors"""
    ERROR = "error"
    WARNING = "warning"
    INFO = "info"


@dataclass
class ValidationError:
    """Represents a validation error"""
    code: str
    message: str
    severity: ValidationErrorSeverity = ValidationErrorSeverity.ERROR
    location: Optional[str] = None  # function.block or function
    line: int = 0
    context: Optional[str] = None

    def __str__(self):
        loc = f"[{self.location}] " if self.location else ""
        line = f":{self.line}" if self.line > 0 else ""
        return f"{loc}{self.severity.value.upper()}{line}: [{self.code}] {self.message}"


# ============================================================================
# Validation Result
# ============================================================================

@dataclass
class ValidationResult:
    """Result of validation"""
    is_valid: bool
    errors: List[ValidationError] = field(default_factory=list)
    warnings: List[ValidationError] = field(default_factory=list)

    def add_error(self, code: str, message: str, location: Optional[str] = None,
                  line: int = 0, context: Optional[str] = None):
        """Add a validation error"""
        self.errors.append(ValidationError(
            code=code,
            message=message,
            severity=ValidationErrorSeverity.ERROR,
            location=location,
            line=line,
            context=context
        ))
        self.is_valid = False

    def add_warning(self, code: str, message: str, location: Optional[str] = None,
                    line: int = 0, context: Optional[str] = None):
        """Add a validation warning"""
        self.warnings.append(ValidationError(
            code=code,
            message=message,
            severity=ValidationErrorSeverity.WARNING,
            location=location,
            line=line,
            context=context
        ))

    def merge(self, other: 'ValidationResult'):
        """Merge another validation result into this one"""
        self.errors.extend(other.errors)
        self.warnings.extend(other.warnings)
        if not other.is_valid:
            self.is_valid = False

    def report(self) -> str:
        """Generate a human-readable report"""
        lines = []

        if self.is_valid:
            lines.append("[OK] Validation passed")
        else:
            lines.append("[ERROR] Validation failed")

        if self.errors:
            lines.append(f"\nErrors ({len(self.errors)}):")
            for err in self.errors:
                lines.append(f"  {err}")

        if self.warnings:
            lines.append(f"\nWarnings ({len(self.warnings)}):")
            for warn in self.warnings:
                lines.append(f"  {warn}")

        return '\n'.join(lines)

    def get_errors_by_code(self, code: str) -> List[ValidationError]:
        """Get all errors with a specific code"""
        return [e for e in self.errors if e.code == code]

    def has_error_code(self, code: str) -> bool:
        """Check if any error has the given code"""
        return any(e.code == code for e in self.errors)


# ============================================================================
# SSA Validator
# ============================================================================

class SSAValidator:
    """
    Validates Static Single Assignment (SSA) form.
    
    SSA Rules:
    1. Each variable is assigned exactly once
    2. Each use of a variable must be dominated by its definition
    3. Phi nodes are required at join points (not yet implemented in NIR)
    """

    def __init__(self, strict: bool = True):
        """
        Initialize SSA validator.
        
        Args:
            strict: If True, enforce strict SSA (no reassignments allowed)
        """
        self.strict = strict

    def validate_function(self, func: Function) -> ValidationResult:
        """Validate SSA form for a function"""
        result = ValidationResult(is_valid=True)

        # Track all definitions
        definitions: Dict[str, List[Tuple[str, int, NIRInstruction]]] = defaultdict(list)
        # Track all uses
        uses: Dict[str, List[Tuple[str, int, NIRInstruction]]] = defaultdict(list)

        # Collect definitions and uses
        for block in func.blocks:
            for i, inst in enumerate(block.instructions):
                self._collect_definitions(inst, block.label, i, definitions)
                self._collect_uses(inst, block.label, i, uses)

        # Check SSA property: single definition per variable
        for var_name, defs in definitions.items():
            if len(defs) > 1:
                if self.strict:
                    result.add_error(
                        code="SSA_MULTIPLE_DEFS",
                        message=f"Variable %{var_name} defined {len(defs)} times (SSA requires single definition)",
                        location=f"{func.name}",
                        context=f"Definitions at: {', '.join(f'{b}:{i}' for b, i, _ in defs)}"
                    )
                else:
                    result.add_warning(
                        code="SSA_MULTIPLE_DEFS",
                        message=f"Variable %{var_name} defined {len(defs)} times",
                        location=f"{func.name}"
                    )

        # Check that all uses have a preceding definition
        param_names = {p.register.name for p in func.parameters}

        for var_name, var_uses in uses.items():
            if var_name not in definitions and var_name not in param_names:
                result.add_error(
                    code="SSA_UNDEFINED_USE",
                    message=f"Variable %{var_name} used but never defined",
                    location=f"{func.name}",
                    context=f"First use at: {var_uses[0][0]}:{var_uses[0][1]}"
                )

        # Check for unused definitions
        for var_name, defs in definitions.items():
            if var_name not in uses and var_name not in param_names:
                # Check if this is a function result
                is_return = any(
                    isinstance(inst, ReturnInst) and
                    hasattr(inst, 'value') and
                    isinstance(inst.value, Register) and
                    inst.value.name == var_name
                    for _, _, inst in defs
                )
                if not is_return:
                    result.add_warning(
                        code="SSA_UNUSED_DEF",
                        message=f"Variable %{var_name} defined but never used",
                        location=f"{func.name}"
                    )

        return result

    def _collect_definitions(self, inst: NIRInstruction, block_label: str,
                             inst_idx: int, definitions: Dict):
        """Collect all definitions made by an instruction"""
        dest = self._get_destination(inst)
        if dest and isinstance(dest, Register) and dest.name:
            definitions[dest.name].append((block_label, inst_idx, inst))

    def _collect_uses(self, inst: NIRInstruction, block_label: str,
                      inst_idx: int, uses: Dict):
        """Collect all uses made by an instruction"""
        for operand in self._get_operands(inst):
            if isinstance(operand, Register) and operand.name:
                uses[operand.name].append((block_label, inst_idx, inst))

    def _get_destination(self, inst: NIRInstruction) -> Optional[Register]:
        """Get the destination register of an instruction"""
        if isinstance(inst, ArithmeticInst):
            return inst.dest
        elif isinstance(inst, LoadInst):
            return inst.dest
        elif isinstance(inst, AllocInst):
            return inst.dest
        elif isinstance(inst, CallInst):
            return inst.dest
        elif isinstance(inst, ICmpInst):
            return inst.dest
        elif isinstance(inst, TensorNewInst):
            return inst.dest
        elif isinstance(inst, TensorMatmulInst):
            return inst.dest
        elif isinstance(inst, TensorReluInst):
            return inst.dest
        elif isinstance(inst, AttentionScaledDotInst):
            return inst.dest
        elif isinstance(inst, AttentionMultiHeadInst):
            return inst.dest
        elif isinstance(inst, NormLayerInst):
            return inst.dest
        elif isinstance(inst, NormBatchInst):
            return inst.dest
        elif isinstance(inst, ActivationInst):
            return inst.dest
        return None

    def _get_operands(self, inst: NIRInstruction) -> List[NIROperand]:
        """Get all operands used by an instruction"""
        operands = []

        if isinstance(inst, ArithmeticInst):
            operands.extend([inst.operand1, inst.operand2])
        elif isinstance(inst, ICmpInst):
            operands.extend([inst.operand1, inst.operand2])
        elif isinstance(inst, LoadInst):
            if inst.address and inst.address.address:
                operands.append(inst.address.address)
        elif isinstance(inst, StoreInst):
            if inst.address and inst.address.address:
                operands.append(inst.address.address)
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
        elif isinstance(inst, NormLayerInst):
            operands.extend([inst.input, inst.gamma, inst.beta])
        elif isinstance(inst, NormBatchInst):
            operands.extend([inst.input, inst.gamma, inst.beta])
        elif isinstance(inst, ActivationInst):
            operands.append(inst.input)

        return operands


# ============================================================================
# Control Flow Validator
# ============================================================================

class ControlFlowValidator:
    """
    Validates control flow graph properties.
    
    Checks:
    - All blocks are reachable from entry
    - All blocks have proper terminators
    - All branch targets exist
    - No unreachable code
    - Entry block is first
    - Single entry, single exit (optional)
    """

    def __init__(self, require_single_exit: bool = False):
        """
        Initialize control flow validator.
        
        Args:
            require_single_exit: If True, require single exit block
        """
        self.require_single_exit = require_single_exit

    def validate_function(self, func: Function) -> ValidationResult:
        """Validate control flow for a function"""
        result = ValidationResult(is_valid=True)

        if not func.blocks:
            result.add_error(
                code="CFG_NO_BLOCKS",
                message=f"Function @{func.name} has no basic blocks",
                location=func.name
            )
            return result

        # Collect block labels
        block_labels = {b.label for b in func.blocks}

        # Check entry block is first
        entry_block = func.blocks[0]
        if not entry_block.label:
            result.add_error(
                code="CFG_ENTRY_UNLABELED",
                message="Entry block has no label",
                location=func.name
            )

        # Build CFG: successors and predecessors
        successors: Dict[str, Set[str]] = defaultdict(set)
        predecessors: Dict[str, Set[str]] = defaultdict(set)
        exit_blocks: List[str] = []

        for block in func.blocks:
            if not block.label:
                continue

            term = self._get_terminator(block)

            if term is None:
                result.add_error(
                    code="CFG_NO_TERMINATOR",
                    message=f"Block '{block.label}' has no terminator instruction",
                    location=f"{func.name}.{block.label}"
                )
                continue

            # Collect successors
            succs = self._get_successors(term)
            for succ in succs:
                if succ not in block_labels:
                    result.add_error(
                        code="CFG_INVALID_TARGET",
                        message=f"Block '{block.label}' branches to non-existent block '{succ}'",
                        location=f"{func.name}.{block.label}"
                    )
                else:
                    successors[block.label].add(succ)
                    predecessors[succ].add(block.label)

            # Track exit blocks
            if isinstance(term, ReturnInst):
                exit_blocks.append(block.label)

        # Check reachability from entry
        reachable = self._find_reachable(entry_block.label, successors)
        unreachable = block_labels - reachable

        for block_label in unreachable:
            result.add_warning(
                code="CFG_UNREACHABLE",
                message=f"Block '{block_label}' is unreachable from entry",
                location=f"{func.name}.{block_label}"
            )

        # Check for multiple exits if required
        if self.require_single_exit and len(exit_blocks) > 1:
            result.add_warning(
                code="CFG_MULTIPLE_EXITS",
                message=f"Function has {len(exit_blocks)} exit blocks: {', '.join(exit_blocks)}",
                location=func.name
            )

        # Check for blocks without predecessors (except entry)
        for block in func.blocks:
            if block.label and block.label != entry_block.label:
                if block.label not in predecessors or not predecessors[block.label]:
                    if block.label in reachable:
                        result.add_warning(
                            code="CFG_NO_PREDECESSORS",
                            message=f"Block '{block.label}' has no predecessors but is reachable",
                            location=f"{func.name}.{block.label}"
                        )

        return result

    def _get_terminator(self, block: BasicBlock) -> Optional[NIRInstruction]:
        """Get the terminator instruction of a block"""
        if not block.instructions:
            return None

        last = block.instructions[-1]
        if isinstance(last, (ReturnInst, BranchInst, ConditionalBranchInst)):
            return last
        return None

    def _get_successors(self, term: NIRInstruction) -> List[str]:
        """Get successor block labels from a terminator"""
        if isinstance(term, ReturnInst):
            return []
        elif isinstance(term, BranchInst):
            return [term.target] if term.target else []
        elif isinstance(term, ConditionalBranchInst):
            succs = []
            if term.true_target:
                succs.append(term.true_target)
            if term.false_target:
                succs.append(term.false_target)
            return succs
        return []

    def _find_reachable(self, start: str, successors: Dict[str, Set[str]]) -> Set[str]:
        """Find all blocks reachable from start using BFS"""
        reachable = set()
        queue = [start]

        while queue:
            block = queue.pop(0)
            if block in reachable:
                continue
            reachable.add(block)
            queue.extend(successors.get(block, []))

        return reachable


# ============================================================================
# Type Validator
# ============================================================================

class TypeValidator:
    """
    Validates type consistency throughout NIR code.
    
    Checks:
    - Type correctness for all operations
    - Type compatibility in assignments
    - Function signature consistency
    - Proper use of tensor types
    """

    # Valid arithmetic operations
    ARITHMETIC_OPS = {'add', 'sub', 'mul', 'div', 'mod', 'and', 'or', 'xor', 'shl', 'shr', 'mov'}

    # Valid comparison predicates
    CMP_PREDICATES = {'eq', 'ne', 'gt', 'ge', 'lt', 'le', '==', '!=', '>', '>=', '<', '<='}

    # Valid activation functions
    ACTIVATION_OPS = {'relu', 'gelu', 'sigmoid', 'tanh', 'softmax', 'silu', 'leaky_relu'}

    def validate_module(self, module: NIRModule) -> ValidationResult:
        """Validate types for a module"""
        result = ValidationResult(is_valid=True)

        # Build function signature table
        func_sigs: Dict[str, FunctionType] = {}
        for func in module.functions:
            param_types = [p.type for p in func.parameters]
            func_sigs[func.name] = FunctionType(param_types, func.return_type)

        # Validate each function
        for func in module.functions:
            func_result = self.validate_function(func, func_sigs)
            result.merge(func_result)

        return result

    def validate_function(self, func: Function,
                          func_sigs: Optional[Dict[str, FunctionType]] = None) -> ValidationResult:
        """Validate types for a function"""
        result = ValidationResult(is_valid=True)

        # Build type environment
        type_env: Dict[str, NIRType] = {}

        # Add parameters
        for param in func.parameters:
            if param.register.name:
                if param.type is None:
                    result.add_error(
                        code="TYPE_PARAM_NO_TYPE",
                        message=f"Parameter %{param.register.name} has no type annotation",
                        location=func.name
                    )
                else:
                    type_env[param.register.name] = param.type

        # Validate return type
        if func.return_type is None:
            result.add_warning(
                code="TYPE_NO_RETURN",
                message=f"Function @{func.name} has no return type",
                location=func.name
            )

        # Validate each block
        for block in func.blocks:
            for inst in block.instructions:
                inst_result = self._validate_instruction(
                    inst, type_env, func.name, block.label, func_sigs or {}
                )
                result.merge(inst_result)

        return result

    def _validate_instruction(self, inst: NIRInstruction, type_env: Dict[str, NIRType],
                              func_name: str, block_label: str,
                              func_sigs: Dict[str, FunctionType]) -> ValidationResult:
        """Validate types for an instruction"""
        result = ValidationResult(is_valid=True)
        loc = f"{func_name}.{block_label}"

        if isinstance(inst, ArithmeticInst):
            result.merge(self._validate_arithmetic(inst, type_env, loc))
            if inst.dest and inst.dest.name:
                type_env[inst.dest.name] = self._infer_arithmetic_type(inst, type_env)

        elif isinstance(inst, ICmpInst):
            result.merge(self._validate_icmp(inst, type_env, loc))
            if inst.dest and inst.dest.name:
                type_env[inst.dest.name] = PrimitiveTypeNode(PrimitiveType.BOOL)

        elif isinstance(inst, LoadInst):
            result.merge(self._validate_load(inst, type_env, loc))
            # Infer type from address or explicit annotation

        elif isinstance(inst, StoreInst):
            result.merge(self._validate_store(inst, type_env, loc))

        elif isinstance(inst, AllocInst):
            result.merge(self._validate_alloc(inst, type_env, loc))
            if inst.dest and inst.dest.name:
                type_env[inst.dest.name] = PrimitiveTypeNode(PrimitiveType.I64)  # Pointer

        elif isinstance(inst, CallInst):
            result.merge(self._validate_call(inst, type_env, loc, func_sigs))
            if inst.dest and inst.function.name in func_sigs:
                ret_type = func_sigs[inst.function.name].return_type
                if ret_type:
                    type_env[inst.dest.name] = ret_type

        elif isinstance(inst, ConditionalBranchInst):
            result.merge(self._validate_cond_branch(inst, type_env, loc))

        elif isinstance(inst, ReturnInst):
            result.merge(self._validate_return(inst, type_env, loc))

        elif isinstance(inst, TensorNewInst):
            result.merge(self._validate_tensor_new(inst, type_env, loc))
            if inst.dest and inst.dest.name:
                elem_type = PrimitiveTypeNode(PrimitiveType.F32)  # Default
                type_env[inst.dest.name] = TensorType(elem_type, inst.dimensions.dimensions)

        elif isinstance(inst, TensorMatmulInst):
            result.merge(self._validate_tensor_matmul(inst, type_env, loc))
            # Result type inferred from operands

        elif isinstance(inst, TensorReluInst):
            result.merge(self._validate_tensor_relu(inst, type_env, loc))
            # Result same as input

        elif isinstance(inst, AttentionScaledDotInst):
            result.merge(self._validate_attention(inst, type_env, loc))

        elif isinstance(inst, AttentionMultiHeadInst):
            result.merge(self._validate_multi_head_attention(inst, type_env, loc))

        elif isinstance(inst, (NormLayerInst, NormBatchInst)):
            result.merge(self._validate_norm(inst, type_env, loc))

        elif isinstance(inst, ActivationInst):
            result.merge(self._validate_activation(inst, type_env, loc))

        return result

    def _validate_arithmetic(self, inst: ArithmeticInst,
                             type_env: Dict[str, NIRType],
                             loc: str) -> ValidationResult:
        """Validate arithmetic instruction"""
        result = ValidationResult(is_valid=True)

        # Check opcode
        if inst.opcode not in self.ARITHMETIC_OPS:
            result.add_error(
                code="TYPE_INVALID_OPCODE",
                message=f"Unknown arithmetic opcode '{inst.opcode}'",
                location=loc,
                line=inst.line
            )

        # Check operand types
        for operand in [inst.operand1, inst.operand2]:
            if isinstance(operand, Register):
                if operand.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined variable %{operand.name}",
                        location=loc,
                        line=inst.line
                    )
                elif not self._is_numeric_type(type_env[operand.name]):
                    result.add_error(
                        code="TYPE_MISMATCH",
                        message=f"Arithmetic operation requires numeric types, got {type_env[operand.name]}",
                        location=loc,
                        line=inst.line
                    )

        # Check destination
        if not inst.dest or not inst.dest.name:
            result.add_error(
                code="TYPE_NO_DEST",
                message="Arithmetic instruction has no destination register",
                location=loc,
                line=inst.line
            )

        return result

    def _validate_icmp(self, inst: ICmpInst,
                       type_env: Dict[str, NIRType],
                       loc: str) -> ValidationResult:
        """Validate integer comparison instruction"""
        result = ValidationResult(is_valid=True)

        # Check predicate
        if inst.predicate not in self.CMP_PREDICATES:
            result.add_error(
                code="TYPE_INVALID_PREDICATE",
                message=f"Invalid comparison predicate '{inst.predicate}'",
                location=loc,
                line=inst.line
            )

        # Check operand types
        for operand in [inst.operand1, inst.operand2]:
            if isinstance(operand, Register):
                if operand.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined variable %{operand.name}",
                        location=loc,
                        line=inst.line
                    )

        return result

    def _validate_load(self, inst: LoadInst,
                       type_env: Dict[str, NIRType],
                       loc: str) -> ValidationResult:
        """Validate load instruction"""
        result = ValidationResult(is_valid=True)

        if inst.address and inst.address.address:
            if isinstance(inst.address.address, Register):
                if inst.address.address.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined address register %{inst.address.address.name}",
                        location=loc,
                        line=inst.line
                    )

        if not inst.dest or not inst.dest.name:
            result.add_error(
                code="TYPE_NO_DEST",
                message="Load instruction has no destination register",
                location=loc,
                line=inst.line
            )

        return result

    def _validate_store(self, inst: StoreInst,
                        type_env: Dict[str, NIRType],
                        loc: str) -> ValidationResult:
        """Validate store instruction"""
        result = ValidationResult(is_valid=True)

        if inst.address and inst.address.address:
            if isinstance(inst.address.address, Register):
                if inst.address.address.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined address register %{inst.address.address.name}",
                        location=loc,
                        line=inst.line
                    )

        if isinstance(inst.value, Register):
            if inst.value.name not in type_env:
                result.add_error(
                    code="TYPE_UNDEF_VAR",
                    message=f"Undefined value register %{inst.value.name}",
                    location=loc,
                    line=inst.line
                )

        return result

    def _validate_alloc(self, inst: AllocInst,
                        type_env: Dict[str, NIRType],
                        loc: str) -> ValidationResult:
        """Validate allocation instruction"""
        result = ValidationResult(is_valid=True)

        if isinstance(inst.size, Literal):
            if not isinstance(inst.size.value, int):
                result.add_error(
                    code="TYPE_INVALID_SIZE",
                    message=f"Allocation size must be integer, got {type(inst.size.value).__name__}",
                    location=loc,
                    line=inst.line
                )

        if not inst.dest or not inst.dest.name:
            result.add_error(
                code="TYPE_NO_DEST",
                message="Alloc instruction has no destination register",
                location=loc,
                line=inst.line
            )

        return result

    def _validate_call(self, inst: CallInst,
                       type_env: Dict[str, NIRType],
                       loc: str,
                       func_sigs: Dict[str, FunctionType]) -> ValidationResult:
        """Validate function call instruction"""
        result = ValidationResult(is_valid=True)

        func_name = inst.function.name

        if func_name not in func_sigs:
            result.add_error(
                code="TYPE_UNDEF_FUNC",
                message=f"Undefined function @{func_name}",
                location=loc,
                line=inst.line
            )
            return result

        sig = func_sigs[func_name]

        # Check argument count
        if len(inst.arguments) != len(sig.param_types):
            result.add_error(
                code="TYPE_ARG_COUNT",
                message=f"Function @{func_name} expects {len(sig.param_types)} arguments, got {len(inst.arguments)}",
                location=loc,
                line=inst.line
            )

        # Check argument types
        for i, (arg, expected) in enumerate(zip(inst.arguments, sig.param_types)):
            if isinstance(arg, Register):
                if arg.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined argument %{arg.name}",
                        location=loc,
                        line=inst.line
                    )
                elif expected and not self._types_compatible(type_env[arg.name], expected):
                    result.add_warning(
                        code="TYPE_ARG_MISMATCH",
                        message=f"Argument {i} type mismatch: expected {expected}, got {type_env[arg.name]}",
                        location=loc,
                        line=inst.line
                    )

        return result

    def _validate_cond_branch(self, inst: ConditionalBranchInst,
                              type_env: Dict[str, NIRType],
                              loc: str) -> ValidationResult:
        """Validate conditional branch instruction"""
        result = ValidationResult(is_valid=True)

        if isinstance(inst.condition, Register):
            if inst.condition.name not in type_env:
                result.add_error(
                    code="TYPE_UNDEF_VAR",
                    message=f"Undefined condition register %{inst.condition.name}",
                    location=loc,
                    line=inst.line
                )

        if not inst.true_target:
            result.add_error(
                code="CFG_NO_TRUE_TARGET",
                message="Conditional branch has no true target",
                location=loc,
                line=inst.line
            )

        if not inst.false_target:
            result.add_error(
                code="CFG_NO_FALSE_TARGET",
                message="Conditional branch has no false target",
                location=loc,
                line=inst.line
            )

        return result

    def _validate_return(self, inst: ReturnInst,
                         type_env: Dict[str, NIRType],
                         loc: str) -> ValidationResult:
        """Validate return instruction"""
        result = ValidationResult(is_valid=True)

        if inst.value:
            if isinstance(inst.value, Register):
                if inst.value.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined return value %{inst.value.name}",
                        location=loc,
                        line=inst.line
                    )

        return result

    def _validate_tensor_new(self, inst: TensorNewInst,
                             type_env: Dict[str, NIRType],
                             loc: str) -> ValidationResult:
        """Validate tensor creation instruction"""
        result = ValidationResult(is_valid=True)

        if not inst.dimensions or not inst.dimensions.dimensions:
            result.add_error(
                code="TYPE_NO_DIMENSIONS",
                message="Tensor creation has no dimensions",
                location=loc,
                line=inst.line
            )

        for dim in inst.dimensions.dimensions:
            if isinstance(dim, int) and dim <= 0:
                result.add_error(
                    code="TYPE_INVALID_DIM",
                    message=f"Tensor dimension must be positive, got {dim}",
                    location=loc,
                    line=inst.line
                )

        return result

    def _validate_tensor_matmul(self, inst: TensorMatmulInst,
                                type_env: Dict[str, NIRType],
                                loc: str) -> ValidationResult:
        """Validate matrix multiplication instruction"""
        result = ValidationResult(is_valid=True)

        for operand in [inst.operand1, inst.operand2]:
            if isinstance(operand, Register):
                if operand.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined tensor %{operand.name}",
                        location=loc,
                        line=inst.line
                    )

        return result

    def _validate_tensor_relu(self, inst: TensorReluInst,
                              type_env: Dict[str, NIRType],
                              loc: str) -> ValidationResult:
        """Validate tensor ReLU instruction"""
        result = ValidationResult(is_valid=True)

        if isinstance(inst.operand, Register):
            if inst.operand.name not in type_env:
                result.add_error(
                    code="TYPE_UNDEF_VAR",
                    message=f"Undefined tensor %{inst.operand.name}",
                    location=loc,
                    line=inst.line
                    )

        return result

    def _validate_attention(self, inst: AttentionScaledDotInst,
                            type_env: Dict[str, NIRType],
                            loc: str) -> ValidationResult:
        """Validate scaled dot attention instruction"""
        result = ValidationResult(is_valid=True)

        for name, operand in [('query', inst.query), ('key', inst.key), ('value', inst.value)]:
            if isinstance(operand, Register):
                if operand.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined {name} tensor %{operand.name}",
                        location=loc,
                        line=inst.line
                    )

        return result

    def _validate_multi_head_attention(self, inst: AttentionMultiHeadInst,
                                       type_env: Dict[str, NIRType],
                                       loc: str) -> ValidationResult:
        """Validate multi-head attention instruction"""
        result = ValidationResult(is_valid=True)

        for name, operand in [('query', inst.query), ('key', inst.key),
                               ('value', inst.value), ('num_heads', inst.num_heads)]:
            if isinstance(operand, Register):
                if operand.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined {name} %{operand.name}",
                        location=loc,
                        line=inst.line
                    )

        return result

    def _validate_norm(self, inst: NIRInstruction,
                       type_env: Dict[str, NIRType],
                       loc: str) -> ValidationResult:
        """Validate normalization instruction"""
        result = ValidationResult(is_valid=True)

        operands = []
        if isinstance(inst, NormLayerInst):
            operands = [('input', inst.input), ('gamma', inst.gamma), ('beta', inst.beta)]
        elif isinstance(inst, NormBatchInst):
            operands = [('input', inst.input), ('gamma', inst.gamma), ('beta', inst.beta)]

        for name, operand in operands:
            if isinstance(operand, Register):
                if operand.name not in type_env:
                    result.add_error(
                        code="TYPE_UNDEF_VAR",
                        message=f"Undefined {name} %{operand.name}",
                        location=loc,
                        line=inst.line
                    )

        return result

    def _validate_activation(self, inst: ActivationInst,
                             type_env: Dict[str, NIRType],
                             loc: str) -> ValidationResult:
        """Validate activation instruction"""
        result = ValidationResult(is_valid=True)

        if inst.opcode not in self.ACTIVATION_OPS:
            result.add_error(
                code="TYPE_INVALID_ACTIVATION",
                message=f"Unknown activation function '{inst.opcode}'",
                location=loc,
                line=inst.line
            )

        if isinstance(inst.input, Register):
            if inst.input.name not in type_env:
                result.add_error(
                    code="TYPE_UNDEF_VAR",
                    message=f"Undefined input %{inst.input.name}",
                    location=loc,
                    line=inst.line
                )

        return result

    def _infer_arithmetic_type(self, inst: ArithmeticInst,
                               type_env: Dict[str, NIRType]) -> NIRType:
        """Infer the result type of an arithmetic operation"""
        type1 = self._get_operand_type(inst.operand1, type_env)
        type2 = self._get_operand_type(inst.operand2, type_env)

        # If both have types, use common type
        if type1 and type2:
            return self._get_common_type(type1, type2)

        return type1 or type2 or PrimitiveTypeNode()

    def _get_operand_type(self, operand: NIROperand,
                          type_env: Dict[str, NIRType]) -> Optional[NIRType]:
        """Get the type of an operand"""
        if isinstance(operand, Literal):
            return operand.type or self._infer_literal_type(operand)
        elif isinstance(operand, Register):
            if operand.type:
                return operand.type
            return type_env.get(operand.name)
        return None

    def _infer_literal_type(self, literal: Literal) -> NIRType:
        """Infer type from a literal value"""
        val = literal.value
        if isinstance(val, bool):
            return PrimitiveTypeNode(PrimitiveType.BOOL)
        elif isinstance(val, int):
            if -128 <= val <= 127:
                return PrimitiveTypeNode(PrimitiveType.I8)
            elif -32768 <= val <= 32767:
                return PrimitiveTypeNode(PrimitiveType.I16)
            elif -2147483648 <= val <= 2147483647:
                return PrimitiveTypeNode(PrimitiveType.I32)
            else:
                return PrimitiveTypeNode(PrimitiveType.I64)
        elif isinstance(val, float):
            return PrimitiveTypeNode(PrimitiveType.F32)
        return PrimitiveTypeNode()

    def _is_numeric_type(self, nir_type: NIRType) -> bool:
        """Check if a type is numeric"""
        if not isinstance(nir_type, PrimitiveTypeNode):
            return isinstance(nir_type, TensorType)  # Tensors are also numeric

        numeric = {
            PrimitiveType.I8, PrimitiveType.I16, PrimitiveType.I32, PrimitiveType.I64,
            PrimitiveType.F16, PrimitiveType.F32, PrimitiveType.F64,
        }
        return nir_type.primitive in numeric

    def _get_common_type(self, type1: NIRType, type2: NIRType) -> NIRType:
        """Get common type for binary operation"""
        if not type1:
            return type2
        if not type2:
            return type1

        # If types are equal, use that
        if self._types_equal(type1, type2):
            return type1

        # For now, use first type (could implement more sophisticated type promotion)
        return type1

    def _types_equal(self, type1: NIRType, type2: NIRType) -> bool:
        """Check if two types are equal"""
        if type(type1) != type(type2):
            return False

        if isinstance(type1, PrimitiveTypeNode):
            return type1.primitive == type2.primitive

        if isinstance(type1, TensorType):
            return (self._types_equal(type1.element_type, type2.element_type) and
                    type1.dimensions == type2.dimensions)

        return False

    def _types_compatible(self, actual: NIRType, expected: NIRType) -> bool:
        """Check if types are compatible (for arguments)"""
        # For now, just check equality
        return self._types_equal(actual, expected)


# ============================================================================
# Main Validator
# ============================================================================

class NIRValidator:
    """
    Main NIR validator that combines all validation passes.
    
    Usage:
        validator = NIRValidator(strict_ssa=True, require_single_exit=False)
        result = validator.validate(module)
        
        if result.is_valid:
            print("Module is valid!")
        else:
            print(result.report())
    """

    def __init__(self, strict_ssa: bool = True, require_single_exit: bool = False,
                 validate_types: bool = True, validate_ssa: bool = True,
                 validate_cfg: bool = True):
        """
        Initialize NIR validator.
        
        Args:
            strict_ssa: Enforce strict SSA (no reassignments)
            require_single_exit: Require single exit block
        """