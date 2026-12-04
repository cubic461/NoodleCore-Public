# -*- coding: utf-8 -*-
"""
NIR Interpreter - Direct NIR Code Execution

This module provides a direct interpreter for NIR code.
It executes NIR instructions without compilation to another target.

Features:
    - Execute NIR instructions directly
    - Memory management
    - Debug output with tracing
    - Support for arithmetic, control flow, tensor, and AI operations

Usage:
    from noodlecore.nir.interpreter import NIRInterpreter

    interpreter = NIRInterpreter(debug=True)
    result = interpreter.execute(nir_source_code)

    # Or execute a parsed module
    from noodlecore.nir import parse_nir
    module = parse_nir(source)
    result = interpreter.execute_module(module)

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from typing import Any, Optional
from dataclasses import dataclass, field
import logging

# Import NIR components
from .parser import (
    NIRLexer,
    NIRParser,
    Module,
    Function,
    Block,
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
    Operand,
)
from .runtime import NIRRuntime, UnsupportedOperationError

# Configure logging
logger = logging.getLogger(__name__)


# ============================================================================
# Interpreter Exceptions
# ============================================================================


class NIRInterpreterError(Exception):
    """Base exception for interpreter errors."""

    pass


class UndefinedRegisterError(NIRInterpreterError):
    """Register not defined in current scope."""

    pass


class UndefinedFunctionError(NIRInterpreterError):
    """Function not found."""

    pass


class UndefinedBlockError(NIRInterpreterError):
    """Basic block not found."""

    pass


class DivisionByZeroError(NIRInterpreterError):
    """Division by zero in arithmetic operation."""

    pass


class StackOverflowError(NIRInterpreterError):
    """Call stack overflow."""

    pass


# ============================================================================
# Value Types for Interpreter
# ============================================================================


@dataclass
class TensorValue:
    """Represents a tensor value in the interpreter."""

    id: int
    shape: tuple[int, ...]
    dtype: str
    data: Optional[Any] = None  # Actual tensor data (numpy/torch if available)

    def __repr__(self):
        return f"Tensor(id={self.id}, shape={self.shape}, dtype={self.dtype})"


@dataclass
class MemoryRef:
    """Represents a memory reference."""

    region_id: int
    offset: int = 0

    def __repr__(self):
        return f"MemRef(region={self.region_id}, offset={self.offset})"


# ============================================================================
# Execution Context
# ============================================================================


@dataclass
class ExecutionContext:
    """
    Execution context for a single function call.

    Holds:
        - Local registers
        - Function parameters
        - Return value
        - Block pointer
    """

    function_name: str
    registers: dict[str, Any] = field(default_factory=dict)
    parameters: dict[str, Any] = field(default_factory=dict)
    return_value: Any = None
    current_block: str = ""
    instruction_pointer: int = 0

    def get(self, name: str) -> Any:
        """Get a register value."""
        if name not in self.registers:
            raise UndefinedRegisterError(f"Register {name} not defined in {self.function_name}")
        return self.registers[name]

    def set(self, name: str, value: Any) -> None:
        """Set a register value."""
        self.registers[name] = value
        # Remove the % prefix if present for consistency
        if name.startswith("%") and name[1:] not in self.registers:
            self.registers[name[1:]] = value

    def has(self, name: str) -> bool:
        """Check if register exists."""
        return name in self.registers


# ============================================================================
# NIR Interpreter
# ============================================================================




# Sentinel: builtin was called but returned None (void). Distinct from "not found".
_BUILTIN_NOT_FOUND = object()

class NIRInterpreter:
    """
    Direct NIR code interpreter.

    This interpreter executes NIR instructions directly without
    compiling to another target. It uses the runtime stubs for
    tensor and AI operations.
    """

    def __init__(
        self,
        debug: bool = False,
        trace: bool = False,
        max_stack_depth: int = 1000,
        use_numpy: bool = True,
    ):
        """
        Initialize NIR Interpreter.

        Args:
            debug: Enable debug output
            trace: Enable instruction tracing (verbose)
            max_stack_depth: Maximum call stack depth
            use_numpy: Try to use numpy for tensor operations if available
        """
        self.debug = debug
        self.trace = trace
        self.max_stack_depth = max_stack_depth

        # Runtime components
        self.runtime = NIRRuntime()

        # Global state
        self.functions: dict[str, Function] = {}
        self.globals: dict[str, Any] = {}

        # Call stack
        self.call_stack: list[ExecutionContext] = []

        # Execution statistics
        self.stats = {
            "instructions_executed": 0,
            "function_calls": 0,
            "branches_taken": 0,
            "tensor_ops": 0,
            "ai_ops": 0,
            "memory_ops": 0,
        }

        # Try to import numpy for actual tensor operations
        self.numpy = None
        if use_numpy:
            try:
                import numpy

                self.numpy = numpy
                if self.debug:
                    logger.info("[INTERP] NumPy backend available")
            except ImportError:
                pass

    # ================================
    # Debug/Trace Output
    # ================================

    def _log(self, msg: str, level: str = "DEBUG") -> None:
        """Log debug message."""
        if self.debug:
            print(f"[INTERP] {msg}")

    def _trace(self, msg: str) -> None:
        """Log trace message (instruction level)."""
        if self.trace:
            print(f"[TRACE] {msg}")

    def _trace_state(self) -> None:
        """Dump current execution state."""
        if not self.trace:
            return

        ctx = self.current_context
        if ctx:
            print(
                f"  [STATE] Function: {ctx.function_name}, Block: {ctx.current_block}, IP: {ctx.instruction_pointer}"
            )
            print(f"  [STATE] Registers: {list(ctx.registers.keys())}")

    # ================================
    # Context Management
    # ================================

    @property
    def current_context(self) -> Optional[ExecutionContext]:
        """Get current execution context."""
        return self.call_stack[-1] if self.call_stack else None

    def push_context(self, function_name: str) -> ExecutionContext:
        """Push new execution context."""
        if len(self.call_stack) >= self.max_stack_depth:
            raise StackOverflowError(f"Call stack overflow: max depth {self.max_stack_depth}")

        ctx = ExecutionContext(function_name=function_name)
        self.call_stack.append(ctx)
        return ctx

    def pop_context(self) -> Optional[ExecutionContext]:
        """Pop execution context."""
        if self.call_stack:
            return self.call_stack.pop()
        return None

    # ================================
    # Value Resolution
    # ================================

    def resolve_operand(self, operand: Operand) -> Any:
        """
        Resolve an operand to its actual value.

        Handles:
            - Registers (%name)
            - Literals (int, float)
            - Global symbols (@name)
        """
        ctx = self.current_context
        if not ctx:
            raise NIRInterpreterError("No active execution context")

        name = operand.name

        # Register reference
        if name.startswith("%"):
            if ctx.has(name):
                return ctx.get(name)
            # Try without %
            if ctx.has(name[1:]):
                return ctx.get(name[1:])
            raise UndefinedRegisterError(f"Undefined register: {name}")

        # Global symbol
        if name.startswith("@"):
            if name in self.globals:
                return self.globals[name]
            raise NIRInterpreterError(f"Undefined global: {name}")

        # Integer literal
        try:
            if "." in name or "e" in name.lower():
                return float(name)
            return int(name)
        except ValueError:
            pass

        # Boolean
        if name == "true":
            return True
        if name == "false":
            return False

        # String literal (strip quotes)
        if name.startswith('"') and name.endswith('"'):
            return name[1:-1]

        # Could be a register without % prefix
        if ctx.has(name):
            return ctx.get(name)

        # Unknown - treat as literal string
        return name

    def resolve_to_int(self, operand: Operand) -> int:
        """Resolve operand to integer."""
        value = self.resolve_operand(operand)
        if isinstance(value, int):
            return value
        if isinstance(value, float):
            return int(value)
        try:
            return int(value)
        except (ValueError, TypeError):
            raise NIRInterpreterError(f"Cannot convert {value} to integer")

    def resolve_to_float(self, operand: Operand) -> float:
        """Resolve operand to float."""
        value = self.resolve_operand(operand)
        if isinstance(value, (int, float)):
            return float(value)
        try:
            return float(value)
        except (ValueError, TypeError):
            raise NIRInterpreterError(f"Cannot convert {value} to float")

    def resolve_to_bool(self, operand: Operand) -> bool:
        """Resolve operand to boolean."""
        value = self.resolve_operand(operand)
        if isinstance(value, bool):
            return value
        if isinstance(value, (int, float)):
            return bool(value)
        if isinstance(value, str):
            return value.lower() == "true"
        return bool(value)

    def resolve_to_tensor(self, operand: Operand) -> TensorValue:
        """Resolve operand to tensor value."""
        value = self.resolve_operand(operand)
        if isinstance(value, TensorValue):
            return value
        # Try to convert
        if isinstance(value, (int, float)):
            # Scalar -> 0D tensor
            return TensorValue(id=id(value), shape=(), dtype="f32", data=value)
        raise NIRInterpreterError(f"Cannot convert {type(value)} to tensor")

    # ================================
    # Instruction Execution
    # ================================

    def execute_instruction(self, inst: Instruction) -> Optional[Any]:
        """
        Execute a single instruction.

        Returns:
            Return value if instruction is ret, None otherwise
        """
        self.stats["instructions_executed"] += 1

        self._trace(f"Executing: {type(inst).__name__}")
        self._trace_state()

        # Binary operation (add, sub, mul, div, etc.)
        if isinstance(inst, BinaryOp):
            return self._exec_binary_op(inst)

        # Load from memory
        if isinstance(inst, LoadOp):
            return self._exec_load(inst)

        # Store to memory
        if isinstance(inst, StoreOp):
            return self._exec_store(inst)

        # Allocate memory
        if isinstance(inst, AllocOp):
            return self._exec_alloc(inst)

        # Function call
        if isinstance(inst, CallOp):
            return self._exec_call(inst)

        # Return
        if isinstance(inst, RetOp):
            return self._exec_ret(inst)

        # Unconditional branch
        if isinstance(inst, BranchOp):
            return self._exec_branch(inst)

        # Conditional branch
        if isinstance(inst, ConditionalBranchOp):
            return self._exec_conditional_branch(inst)

        # Tensor operation
        if isinstance(inst, TensorOp):
            return self._exec_tensor_op(inst)

        raise UnsupportedOperationError(f"Unknown instruction type: {type(inst).__name__}")

    def _exec_binary_op(self, inst: BinaryOp) -> None:
        """Execute binary arithmetic operation."""
        left = self.resolve_operand(inst.left)
        right = self.resolve_operand(inst.right)
        op = inst.op.lower()

        self._trace(f"  BinaryOp: {left} {op} {right}")

        # Handle tensor operations
        if isinstance(left, TensorValue) or isinstance(right, TensorValue):
            return self._exec_tensor_binary_op(inst, left, right, op)

        # Scalar operations
        if op in ("add", "fadd"):
            result = left + right
        elif op in ("sub", "fsub"):
            result = left - right
        elif op in ("mul", "fmul"):
            result = left * right
        elif op in ("div", "fdiv"):
            if right == 0:
                raise DivisionByZeroError(f"Division by zero: {left} / {right}")
            result = (
                left / right
                if op == "fdiv" or isinstance(left, float) or isinstance(right, float)
                else left // right
            )
        elif op == "mod":
            if right == 0:
                raise DivisionByZeroError(f"Modulo by zero: {left} % {right}")
            result = left % right
        elif op in ("and", "land"):
            result = left and right
        elif op in ("or", "lor"):
            result = left or right
        elif op == "xor":
            result = left ^ right
        elif op == "shl":
            result = left << right
        elif op == "shr":
            result = left >> right
        elif op in ("eq", "icmp.eq"):
            result = left == right
        elif op in ("ne", "icmp.ne"):
            result = left != right
        elif op in ("lt", "icmp.lt"):
            result = left < right
        elif op in ("le", "icmp.le"):
            result = left <= right
        elif op in ("gt", "icmp.gt"):
            result = left > right
        elif op in ("ge", "icmp.ge"):
            result = left >= right
        else:
            raise UnsupportedOperationError(f"Unknown binary operation: {op}")

        # Store result
        if inst.result:
            ctx = self.current_context
            ctx.set(inst.result, result)
            self._trace(f"  -> {inst.result} = {result}")

        return None

    def _exec_tensor_binary_op(self, inst: BinaryOp, left: Any, right: Any, op: str) -> None:
        """Execute tensor binary operation."""
        # Convert to TensorValue if needed
        if not isinstance(left, TensorValue):
            left = TensorValue(id=id(left), shape=(), dtype="f32", data=left)
        if not isinstance(right, TensorValue):
            right = TensorValue(id=id(right), shape=(), dtype="f32", data=right)

        # Use numpy if available
        if self.numpy is not None:
            left_data = left.data if left.data is not None else self.numpy.zeros(left.shape)
            right_data = right.data if right.data is not None else self.numpy.zeros(right.shape)

            if op in ("add", "fadd"):
                result_data = left_data + right_data
            elif op in ("sub", "fsub"):
                result_data = left_data - right_data
            elif op in ("mul", "fmul"):
                result_data = left_data * right_data
            elif op in ("div", "fdiv"):
                result_data = left_data / right_data
            else:
                raise UnsupportedOperationError(f"Tensor operation not supported: {op}")

            result = TensorValue(
                id=id(result_data),
                shape=result_data.shape if hasattr(result_data, "shape") else left.shape,
                dtype=left.dtype,
                data=result_data,
            )
        else:
            # Use stub runtime
            result_id = self.runtime.tensor_op(op, left.id, right.id)
            result = TensorValue(id=result_id, shape=left.shape, dtype=left.dtype)

        # Store result
        if inst.result:
            ctx = self.current_context
            ctx.set(inst.result, result)
            self._trace(f"  -> {inst.result} = {result}")

        self.stats["tensor_ops"] += 1
        return None

    def _exec_load(self, inst: LoadOp) -> None:
        """Execute load instruction."""
        self.stats["memory_ops"] += 1
        ctx = self.current_context

        # Resolve address
        addr = self.resolve_operand(inst.ptr) if isinstance(inst.ptr, Operand) else inst.ptr

        if isinstance(addr, MemoryRef):
            # Load from memory region
            data = self.runtime.mem_load(addr.region_id, addr.offset)
            # Convert to appropriate type (simplified - treat as int)
            value = int.from_bytes(data[:8], "little", signed=True) if data else 0
        else:
            # Simple variable load
            value = self.resolve_operand(Operand(str(addr)))

        if inst.result:
            ctx.set(inst.result, value)
            self._trace(f"  -> {inst.result} = load [{addr}] = {value}")

        return None

    def _exec_store(self, inst: StoreOp) -> None:
        """Execute store instruction."""
        self.stats["memory_ops"] += 1

        value = self.resolve_operand(inst.value)
        addr = self.resolve_operand(inst.ptr) if isinstance(inst.ptr, Operand) else inst.ptr

        if isinstance(addr, MemoryRef):
            # Store to memory region
            data = (
                value.to_bytes(8, "little", signed=True)
                if isinstance(value, int)
                else str(value).encode()
            )
            self.runtime.mem_store(addr.region_id, data, addr.offset)
            self._trace(f"  -> store [{addr}] = {value}")
        else:
            # Simple variable store
            ctx = self.current_context
            ctx.set(str(addr), value)
            self._trace(f"  -> {addr} = {value}")

        return None

    def _exec_alloc(self, inst: AllocOp) -> None:
        """Execute alloc instruction."""
        self.stats["memory_ops"] += 1
        ctx = self.current_context

        size = inst.size
        region_id = self.runtime.mem_alloc(size)

        # Create memory reference
        mem_ref = MemoryRef(region_id=region_id, offset=0)

        if inst.result:
            ctx.set(inst.result, mem_ref)
            self._trace(f"  -> {inst.result} = alloc({size}) = region_{region_id}")

        return None

    def _exec_call(self, inst: CallOp) -> None:
        """Execute function call."""
        self.stats["function_calls"] += 1

        func_name = inst.func
        args = [self.resolve_operand(arg) for arg in inst.args]

        self._trace(f"  Call: @{func_name}({args})")

        # Check for built-in functions
        builtin_result = self._try_builtin_call(func_name, args)
        # sentinel onderscheidt void-builtin (afgehandeld) van niet-gevonden
        if builtin_result is not _BUILTIN_NOT_FOUND:
            if inst.result and builtin_result is not None:
                ctx = self.current_context
                ctx.set(inst.result, builtin_result)
                self._trace(f"  -> {inst.result} = {builtin_result}")
            return None  # void builtin - handled, returns None

        # Look up function
        if func_name not in self.functions:
            raise UndefinedFunctionError(f"Function not found: @{func_name}")

        func = self.functions[func_name]

        # Create new context
        new_ctx = self.push_context(func_name)

        # Bind parameters
        for (param_name, _param_type), arg in zip(func.params, args):
            new_ctx.set(param_name, arg)

        # Execute function
        result = self._execute_function(func)

        # Pop context
        self.pop_context()

        # Store result
        if inst.result and result is not None:
            ctx = self.current_context
            ctx.set(inst.result, result)
            self._trace(f"  -> {inst.result} = {result}")

        return None

    def _try_builtin_call(self, name: str, args: list[Any]) -> Optional[Any]:
        """Try to execute built-in function."""
        # Print function
        if name in ("print", "println"):
            output = " ".join(str(arg) for arg in args)
            if name == "println":
                print(output)
            else:
                print(output, end="")
            return None  # void builtin - handled, returns None

        # Math functions
        if name in ("abs", "min", "max", "sqrt", "sin", "cos", "tan", "exp", "log"):
            import math

            if name == "abs":
                return abs(args[0]) if args else 0
            elif name == "min":
                return min(args) if args else 0
            elif name == "max":
                return max(args) if args else 0
            elif name == "sqrt":
                return math.sqrt(args[0]) if args else 0
            elif name == "sin":
                return math.sin(args[0]) if args else 0
            elif name == "cos":
                return math.cos(args[0]) if args else 0
            elif name == "tan":
                return math.tan(args[0]) if args else 0
            elif name == "exp":
                return math.exp(args[0]) if args else 0
            elif name == "log":
                return math.log(args[0]) if args else 0

        # Tensor creation
        if name == "tensor_new":
            shape = args[0] if args else ()
            dtype = args[1] if len(args) > 1 else "f32"
            # Parse shape from string if needed (e.g. "(2, 3)" -> (2, 3))
            if isinstance(shape, str):
                import ast as _ast
                try:
                    shape = _ast.literal_eval(shape)
                except (ValueError, SyntaxError):
                    shape = (int(shape),)
            # Ensure all elements are ints
            try:
                shape = tuple(int(s) for s in shape)
            except (ValueError, TypeError):
                pass
            return self._create_tensor(shape, dtype)

        return _BUILTIN_NOT_FOUND

    def _create_tensor(self, shape: Any, dtype: str = "f32") -> TensorValue:
        """Create a new tensor."""
        # Parse shape from string if needed (e.g. "(2, 3)" -> (2, 3))
        if isinstance(shape, str):
            import ast
            try:
                shape = ast.literal_eval(shape)
            except (ValueError, SyntaxError):
                shape = (int(shape),)
        # Convert shape to tuple
        shape = tuple(shape) if isinstance(shape, (list, tuple)) else (shape,)
        # Ensure all elements are ints
        try:
            shape = tuple(int(s) for s in shape)
        except (ValueError, TypeError):
            pass

        if self.numpy is not None:
            data = self.numpy.zeros(shape, dtype=dtype.replace("f", "float").replace("i", "int"))
            return TensorValue(id=id(data), shape=shape, dtype=dtype, data=data)
        else:
            tensor_id = self.runtime.tensor_new(shape, dtype)
            return TensorValue(id=tensor_id, shape=shape, dtype=dtype)

    def _exec_ret(self, inst: RetOp) -> Any:
        """Execute return instruction."""
        ctx = self.current_context

        if inst.value:
            value = self.resolve_operand(inst.value)
            ctx.return_value = value
            self._trace(f"  ret {value}")
            return value

        self._trace("  ret void")
        return None

    def _exec_branch(self, inst: BranchOp) -> str:
        """Execute unconditional branch."""
        self.stats["branches_taken"] += 1
        target = inst.target
        self._trace(f"  br {target}")
        return target

    def _exec_conditional_branch(self, inst: ConditionalBranchOp) -> str:
        """Execute conditional branch."""
        self.stats["branches_taken"] += 1

        condition = self.resolve_to_bool(inst.condition)

        if condition:
            target = inst.true_target
            self._trace(f"  br.cond [{condition}] -> {target} (true)")
        else:
            target = inst.false_target
            self._trace(f"  br.cond [{condition}] -> {target} (false)")

        return target

    def _exec_tensor_op(self, inst: TensorOp) -> None:
        """Execute tensor operation."""
        self.stats["tensor_ops"] += 1
        ctx = self.current_context

        op = inst.op.lower()
        args = [self.resolve_operand(arg) for arg in inst.args]

        self._trace(f"  TensorOp: {op}({args})")

        # Convert arguments to TensorValue
        tensor_args = []
        for arg in args:
            if isinstance(arg, TensorValue):
                tensor_args.append(arg)
            elif isinstance(arg, (int, float)):
                tensor_args.append(TensorValue(id=id(arg), shape=(), dtype="f32", data=arg))
            else:
                tensor_args.append(arg)

        result = None

        # Handle specific tensor operations
        if op == "new":
            # tensor.new(shape, dtype)
            shape = args[0] if args else ()
            if isinstance(shape, Operand):
                shape = self.resolve_operand(shape)
            dtype = args[1] if len(args) > 1 else "f32"
            result = self._create_tensor(shape, dtype)

        elif op == "matmul":
            # tensor.matmul(a, b)
            a, b = tensor_args[0], tensor_args[1]
            if self.numpy is not None and a.data is not None and b.data is not None:
                result_data = self.numpy.matmul(a.data, b.data)
                result = TensorValue(
                    id=id(result_data), shape=result_data.shape, dtype=a.dtype, data=result_data
                )
            else:
                try:
                    result_id = self.runtime.tensor_op("matmul", a.id, b.id)
                    result = TensorValue(id=result_id, shape=a.shape[:-1] + b.shape[-1:], dtype=a.dtype)
                except Exception:
                    result = TensorValue(id=0, shape=a.shape[:-1] + b.shape[-1:], dtype=a.dtype, data=None)

        elif op in ("relu", "gelu", "silu", "softmax", "tanh", "sigmoid"):
            # Activation functions
            x = tensor_args[0]
            if self.numpy is not None and x.data is not None:
                if op == "relu":
                    result_data = self.numpy.maximum(x.data, 0)
                elif op == "gelu":
                    # Approximate GELU
                    result_data = (
                        0.5
                        * x.data
                        * (
                            1
                            + self.numpy.tanh(
                                self.numpy.sqrt(2 / self.numpy.pi) * (x.data + 0.044715 * x.data**3)
                            )
                        )
                    )
                elif op == "silu":
                    result_data = x.data * (1 / (1 + self.numpy.exp(-x.data)))
                elif op == "softmax":
                    exp_x = self.numpy.exp(x.data - self.numpy.max(x.data, axis=-1, keepdims=True))
                    result_data = exp_x / self.numpy.sum(exp_x, axis=-1, keepdims=True)
                elif op == "tanh":
                    result_data = self.numpy.tanh(x.data)
                elif op == "sigmoid":
                    result_data = 1 / (1 + self.numpy.exp(-x.data))
                result = TensorValue(
                    id=id(result_data), shape=result_data.shape, dtype=x.dtype, data=result_data
                )
            else:
                try:
                    result_id = self.runtime.tensor_op(op, x.id)
                    result = TensorValue(id=result_id, shape=x.shape, dtype=x.dtype)
                except Exception:
                    # Stub voor omgevingen zonder numpy/data
                    result = TensorValue(id=0, shape=x.shape, dtype=x.dtype, data=None)

        elif op == "transpose":
            x = tensor_args[0]
            perm = args[1] if len(args) > 1 else None
            if self.numpy is not None and x.data is not None:
                if perm:
                    result_data = self.numpy.transpose(x.data, perm)
                else:
                    result_data = self.numpy.transpose(x.data)
                result = TensorValue(
                    id=id(result_data), shape=result_data.shape, dtype=x.dtype, data=result_data
                )
            else:
                try:
                    result_id = self.runtime.tensor_op("transpose", x.id, perm=perm)
                    result = TensorValue(id=result_id, shape=x.shape[::-1], dtype=x.dtype)
                except Exception:
                    result = TensorValue(id=0, shape=x.shape[::-1], dtype=x.dtype, data=None)

        elif op == "reshape":
            x = tensor_args[0]
            new_shape = args[1]
            if self.numpy is not None and x.data is not None:
                result_data = self.numpy.reshape(x.data, new_shape)
                result = TensorValue(
                    id=id(result_data), shape=result_data.shape, dtype=x.dtype, data=result_data
                )
            else:
                try:
                    result_id = self.runtime.tensor_op("reshape", x.id, new_shape=new_shape)
                    result = TensorValue(id=result_id, shape=new_shape, dtype=x.dtype)
                except Exception:
                    result = TensorValue(id=0, shape=tuple(new_shape) if new_shape else x.shape, dtype=x.dtype, data=None)

        elif op in ("add", "sub", "mul", "div"):
            a, b = tensor_args[0], tensor_args[1]
            if self.numpy is not None and a.data is not None and b.data is not None:
                if op == "add":
                    result_data = a.data + b.data
                elif op == "sub":
                    result_data = a.data - b.data
                elif op == "mul":
                    result_data = a.data * b.data
                elif op == "div":
                    result_data = a.data / b.data
                result = TensorValue(
                    id=id(result_data), shape=result_data.shape, dtype=a.dtype, data=result_data
                )
            else:
                try:
                    result_id = self.runtime.tensor_op(op, a.id, b.id)
                    result = TensorValue(id=result_id, shape=a.shape, dtype=a.dtype)
                except Exception:
                    result = TensorValue(id=0, shape=a.shape, dtype=a.dtype, data=None)

        elif op == "concat":
            # tensor.concat(tensors, axis)
            tensors = tensor_args[:-1]
            axis = args[-1] if args else 0
            if self.numpy is not None:
                datas = [t.data for t in tensors if t.data is not None]
                if datas:
                    result_data = self.numpy.concatenate(datas, axis=axis)
                    result = TensorValue(
                        id=id(result_data),
                        shape=result_data.shape,
                        dtype=tensors[0].dtype,
                        data=result_data,
                    )
            else:
                result_id = self.runtime.tensor_op("concat", [t.id for t in tensors], axis=axis)
                result = TensorValue(id=result_id, shape=tensors[0].shape, dtype=tensors[0].dtype)

        else:
            # Generic tensor operation - pass to runtime
            self._trace(f"  Unknown tensor op '{op}', passing to runtime")
            arg_ids = [t.id if isinstance(t, TensorValue) else t for t in tensor_args]
            result_id = self.runtime.tensor_op(op, *arg_ids)
            result = TensorValue(id=result_id, shape=(), dtype="f32")

        # Store result
        if inst.result and result is not None:
            ctx.set(inst.result, result)
            self._trace(f"  -> {inst.result} = {result}")

        return None

    # ================================
    # Function Execution
    # ================================

    def _execute_function(self, func: Function) -> Any:
        """Execute a function."""
        self._log(f"Executing function: @{func.name}")

        ctx = self.current_context
        if not ctx:
            ctx = self.push_context(func.name)

        # Build block map
        blocks: dict[str, Block] = {}
        for block in func.blocks:
            blocks[block.label] = block

        if not blocks:
            return None

        # Start at first block (or 'entry' if exists)
        if "entry" in blocks:
            ctx.current_block = "entry"
        else:
            ctx.current_block = func.blocks[0].label

        ctx.instruction_pointer = 0

        # Execute blocks
        max_iterations = 1000000  # Safety limit
        iterations = 0

        while iterations < max_iterations:
            iterations += 1

            # Get current block
            if ctx.current_block not in blocks:
                raise UndefinedBlockError(f"Block not found: {ctx.current_block}")

            block = blocks[ctx.current_block]

            # Execute instructions in block
            while ctx.instruction_pointer < len(block.instructions):
                inst = block.instructions[ctx.instruction_pointer]
                result = self.execute_instruction(inst)

                # Check for return
                if isinstance(inst, RetOp):
                    return ctx.return_value

                # Check for branch
                if isinstance(inst, BranchOp):
                    ctx.current_block = result
                    ctx.instruction_pointer = 0
                    break

                if isinstance(inst, ConditionalBranchOp):
                    ctx.current_block = result
                    ctx.instruction_pointer = 0
                    break

                ctx.instruction_pointer += 1
            else:
                # Block finished without terminator
                return ctx.return_value

        raise NIRInterpreterError(f"Maximum iterations exceeded in function @{func.name}")

    # ================================
    # Public API
    # ================================

    def execute(self, source: str, entry_point: Optional[str] = None) -> Any:
        """
        Execute NIR source code.

        Args:
            source: NIR source code
            entry_point: Entry function name (default: first function or 'main')

        Returns:
            Return value of entry function
        """
        # Parse source
        lexer = NIRLexer(source)
        tokens = lexer.tokenize()
        parser = NIRParser(tokens)
        module = parser.parse_module()

        return self.execute_module(module, entry_point)

    def execute_module(self, module: Module, entry_point: Optional[str] = None) -> Any:
        """
        Execute a parsed NIR module.

        Args:
            module: Parsed NIR module
            entry_point: Entry function name (default: first function or 'main')

        Returns:
            Return value of entry function
        """
        # Register all functions
        for func in module.functions:
            self.functions[func.name] = func
            self._log(f"Registered function: @{func.name}")

        if not self.functions:
            self._log("No functions found in module")
            return None

        # Determine entry point
        if entry_point:
            if entry_point not in self.functions:
                # Try with @ prefix
                if entry_point.startswith("@") and entry_point[1:] in self.functions:
                    entry_point = entry_point[1:]
                else:
                    raise UndefinedFunctionError(f"Entry point not found: {entry_point}")
        else:
            # Try 'main' first, then first function
            entry_point = "main" if "main" in self.functions else list(self.functions.keys())[0]

        self._log(f"Entry point: @{entry_point}")

        # Execute entry function
        func = self.functions[entry_point]
        ctx = self.push_context(entry_point)

        # Bind default values for function parameters (entry point called with no args)
        for param_name, param_type in func.params:
            default_val = 0
            if param_type and "float" in str(param_type).lower():
                default_val = 0.0
            ctx.set(param_name, default_val)

        result = self._execute_function(func)

        self.pop_context()

        self._log(f"Result: {result}")
        self._log(f"Stats: {self.stats}")

        return result

    def execute_function(self, name: str, args: list[Any] = None) -> Any:
        """
        Execute a specific function with arguments.

        Args:
            name: Function name
            args: Function arguments

        Returns:
            Function return value
        """
        if name not in self.functions:
            raise UndefinedFunctionError(f"Function not found: @{name}")

        func = self.functions[name]
        ctx = self.push_context(name)

        # Bind arguments
        if args:
            for (param_name, _param_type), arg in zip(func.params, args):
                ctx.set(param_name, arg)

        result = self._execute_function(func)
        self.pop_context()

        return result

    def get_stats(self) -> dict[str, Any]:
        """Get execution statistics."""
        return {
            **self.stats,
            "functions_registered": len(self.functions),
            "runtime": self.runtime.get_stats(),
        }

    def reset(self) -> None:
        """Reset interpreter state."""
        self.call_stack.clear()
        self.stats = {
            "instructions_executed": 0,
            "function_calls": 0,
            "branches_taken": 0,
            "tensor_ops": 0,
            "ai_ops": 0,
            "memory_ops": 0,
        }
        self.runtime.clear()
        self._log("Interpreter reset")


# ============================================================================
# Convenience Functions
# ============================================================================


def create_interpreter(debug: bool = False, trace: bool = False) -> NIRInterpreter:
    """
    Create a NIR interpreter instance.

    Args:
        debug: Enable debug output
        trace: Enable instruction tracing

    Returns:
        NIRInterpreter instance
    """
    return NIRInterpreter(debug=debug, trace=trace)


def execute_nir(
    source: str, entry_point: Optional[str] = None, debug: bool = False, trace: bool = False
) -> Any:
    """
    Execute NIR source code.

    Args:
        source: NIR source code
        entry_point: Entry function name
        debug: Enable debug output
        trace: Enable instruction tracing

    Returns:
        Return value of entry function
    """
    interpreter = NIRInterpreter(debug=debug, trace=trace)
    return interpreter.execute(source, entry_point)


# ============================================================================
# Module Exports
# ============================================================================

__all__ = [
    # Exceptions
    "NIRInterpreterError",
    "UndefinedRegisterError",
    "UndefinedFunctionError",
    "UndefinedBlockError",
    "DivisionByZeroError",
    "StackOverflowError",
    # Value types
    "TensorValue",
    "MemoryRef",
    # Interpreter
    "NIRInterpreter",
    "ExecutionContext",
    # Convenience
    "create_interpreter",
    "execute_nir",
]
