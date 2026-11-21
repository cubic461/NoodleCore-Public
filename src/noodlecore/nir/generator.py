# -*- coding: utf-8 -*-
from __future__ import annotations

"""
NIR Code Generator

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.

Generate NIR from NoodleCore AST.
"""

from .parser import (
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
    Type,
    PrimitiveType,
    TensorType,
    FunctionType,
    Operand,
)


class NIRGenerator:
    """Generate NIR from AST."""

    def __init__(self):
        self.output: list[str] = []
        self.indent_level = 0
        self.temp_counter = 0
        self.label_counter = 0

    def emit(self, line: str):
        """Emit a line of NIR code."""
        indent = "    " * self.indent_level
        self.output.append(f"{indent}{line}")

    def new_temp(self) -> str:
        """Generate a new temporary register name."""
        self.temp_counter += 1
        return f"%t{self.temp_counter}"

    def new_label(self, prefix: str = "L") -> str:
        """Generate a new label name."""
        self.label_counter += 1
        return f"{prefix}{self.label_counter}"

    def type_to_nir(self, t: Type) -> str:
        """Convert Type to NIR string."""
        if isinstance(t, PrimitiveType):
            return t.name
        elif isinstance(t, TensorType):
            shape_str = ", ".join(str(s) for s in t.shape)
            return f"tensor<{t.element_type}, [{shape_str}]>"
        elif isinstance(t, FunctionType):
            params_str = ", ".join(self.type_to_nir(p) for p in t.params)
            ret_str = self.type_to_nir(t.return_type)
            return f"fn({params_str}) -> {ret_str}"
        return "unknown"

    def generate_module(self, module) -> str:
        """Generate NIR for a module."""
        self.output = []

        for func in module.functions:
            self.generate_function(func)
            self.emit("")  # Blank line between functions

        return "\n".join(self.output)

    def generate_function(self, func: Function) -> str:
        """Generate NIR for a function."""
        # Function signature
        params_str = ", ".join(f"{name}: {self.type_to_nir(t)}" for name, t in func.params)
        ret_str = self.type_to_nir(func.return_type)

        self.emit(f"define @{func.name}({params_str}) -> {ret_str} {{")
        self.indent_level += 1

        # Generate blocks
        for i, block in enumerate(func.blocks):
            if i > 0:
                self.emit("")  # Blank line between blocks
            self.generate_block(block)

        self.indent_level -= 1
        self.emit("}")

        return "\n".join(self.output)

    def generate_block(self, block: Block):
        """Generate NIR for a basic block."""
        self.emit(f"{block.label}:")

        for inst in block.instructions:
            self.generate_instruction(inst)

    def generate_instruction(self, inst: Instruction):
        """Generate NIR for an instruction."""
        if isinstance(inst, BinaryOp):
            if inst.result:
                self.emit(f"{inst.result} = {inst.op} {inst.left.name}, {inst.right.name}")
            else:
                self.emit(f"{inst.op} {inst.left.name}, {inst.right.name}")

        elif isinstance(inst, LoadOp):
            self.emit(f"{inst.result} = load {inst.ptr}")

        elif isinstance(inst, StoreOp):
            self.emit(f"store {inst.ptr.name}, {inst.value.name}")

        elif isinstance(inst, AllocOp):
            self.emit(f"{inst.result} = alloc {inst.size}")

        elif isinstance(inst, CallOp):
            args_str = ", ".join(a.name for a in inst.args)
            if inst.result:
                self.emit(f"{inst.result} = call @{inst.func}({args_str})")
            else:
                self.emit(f"call @{inst.func}({args_str})")

        elif isinstance(inst, RetOp):
            if inst.value:
                self.emit(f"ret {inst.value.name}")
            else:
                self.emit("ret")

        elif isinstance(inst, BranchOp):
            self.emit(f"br {inst.target}")

        elif isinstance(inst, ConditionalBranchOp):
            self.emit(f"br ({inst.condition.name}), {inst.true_target}, {inst.false_target}")

        elif isinstance(inst, TensorOp):
            args_str = ", ".join(a.name for a in inst.args)
            if inst.result:
                self.emit(f"{inst.result} = tensor.{inst.op}({args_str})")
            else:
                self.emit(f"tensor.{inst.op}({args_str})")

        elif isinstance(inst, AIOp):
            # Handle AI operations (attn.*, norm.*, act.*)
            args_str = ", ".join(a.name if hasattr(a, 'name') else str(a) for a in inst.args)
            self.emit(f"{inst.result} = {inst.op} {args_str}")


class AIOp:
    """AI operation for NIRBuilder - maps to tensor/AI instructions."""

    def __init__(self, result: str, op: str, args: list):
        self.result = result
        self.op = op  # e.g., "attn.multi_head", "norm.layer", "act.gelu"
        self.args = args

    def __str__(self):
        args_str = ", ".join(str(a) for a in self.args)
        return f"{self.result} = {self.op} {args_str}"


class NIRBuilder:
    """Builder for constructing NIR programmatically."""

    def __init__(self):
        self.functions: list[Function] = []
        self.current_function: Function | None = None
        self.current_block: Block | None = None
        self.temp_counter = 0

    def reset(self) -> NIRBuilder:
        """Reset builder state for a new module."""
        self.functions = []
        self.current_function = None
        self.current_block = None
        self.temp_counter = 0
        return self

    def new_temp(self) -> str:
        """Generate a new temporary register."""
        self.temp_counter += 1
        return f"%t{self.temp_counter}"

    def function(self, name: str, params: list[tuple], return_type: Type) -> NIRBuilder:
        """Start a new function."""
        func = Function(name, params, return_type, [])
        self.functions.append(func)
        self.current_function = func
        return self

    def block(self, label: str) -> NIRBuilder:
        """Start a new basic block."""
        block = Block(label, [])
        if self.current_function:
            self.current_function.blocks.append(block)
        self.current_block = block
        return self

    def binary(self, op: str, left: str, right: str, result: str | None = None) -> NIRBuilder:
        """Add a binary operation."""
        if result is None:
            result = self.new_temp()
        inst = BinaryOp(result, op, Operand(left), Operand(right))
        if self.current_block:
            self.current_block.instructions.append(inst)
        return self

    def ret(self, value: str | None = None) -> NIRBuilder:
        """Add a return instruction."""
        operand = Operand(value) if value else None
        inst = RetOp(operand)
        if self.current_block:
            self.current_block.instructions.append(inst)
        return self

    def call(self, func: str, args: list[str], result: str | None = None) -> NIRBuilder:
        """Add a function call."""
        operands = [Operand(a) for a in args]
        inst = CallOp(result, func, operands)
        if self.current_block:
            self.current_block.instructions.append(inst)
        return self

    def br(self, target: str) -> NIRBuilder:
        """Add an unconditional branch."""
        inst = BranchOp(target)
        if self.current_block:
            self.current_block.instructions.append(inst)
        return self

    def br_cond(self, condition: str, true_target: str, false_target: str) -> NIRBuilder:
        """Add a conditional branch."""
        inst = ConditionalBranchOp(Operand(condition), true_target, false_target)
        if self.current_block:
            self.current_block.instructions.append(inst)
        return self

    def tensor(self, op: str, args: list[str], result: str | None = None) -> NIRBuilder:
        """Add a tensor operation."""
        operands = [Operand(a) for a in args]
        inst = TensorOp(result or self.new_temp(), op, operands)
        if self.current_block:
            self.current_block.instructions.append(inst)
        return self

    def ai(self, op: str, args: list[str], result: str | None = None) -> NIRBuilder:
        """
        Add an AI operation.
        
        AI ops include:
        - attn.scaled_dot: Scaled dot-product attention
        - attn.multi_head: Multi-head attention
        - norm.layer: Layer normalization
        - norm.batch: Batch normalization
        - norm.rms: RMS normalization
        - act.relu: ReLU activation
        - act.gelu: GELU activation
        - act.silu: SiLU/Swish activation
        - act.softmax: Softmax activation
        - act.sigmoid: Sigmoid activation
        - act.tanh: Tanh activation
        
        Args:
            op: Operation name (e.g., "attn.multi_head", "norm.layer")
            args: List of operand names
            result: Result register name (auto-generated if None)
        
        Returns:
            self for method chaining
        """
        if result is None:
            result = self.new_temp()

        # Create AI operation as a custom instruction
        operands = [Operand(a) for a in args]
        inst = AIOp(result, op, operands)
        if self.current_block:
            self.current_block.instructions.append(inst)
        return self

    def build(self) -> Module:
        """Build the final module."""
        return Module(self.functions)

    def build_function(self) -> Function:
        """Build and return the current function."""
        if self.current_function is None:
            raise ValueError("No function started - call function() first")
        return self.current_function

    def generate(self) -> str:
        """Generate NIR code."""
        generator = NIRGenerator()
        return generator.generate_module(self.build())


# Convenience function
def generate_nir(module: Module) -> str:
    """Generate NIR code from a module."""
    generator = NIRGenerator()
    return generator.generate_module(module)
