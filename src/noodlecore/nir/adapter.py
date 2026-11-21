# -*- coding: utf-8 -*-
"""
NIR AST Adapter

Converts parser.py AST types to ast.py types for optimizer compatibility.

This allows the parser to use simplified AST while the optimizer works
with the richer ast.py types.

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.

Usage:
    from noodlecore.nir.adapter import adapt_module
    from noodlecore.nir.parser import parse_nir

    # Parse using parser's AST
    parser_module = parse_nir(source)

    # Adapt to optimizer's AST
    optimizer_module = adapt_module(parser_module)

    # Now can use with optimizer
    optimizer = create_optimizer(2)
    optimized, stats = optimizer.optimize(optimizer_module)
"""

from . import ast
from .parser import (
    Module as ParserModule,
    Function as ParserFunction,
    Block as ParserBlock,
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
    Instruction,
    Type,
    PrimitiveType,
    TensorType,
)


def adapt_type(parser_type: Type) -> ast.NIRType:
    """Convert parser type to AST type."""
    if isinstance(parser_type, PrimitiveType):
        # Map primitive type name to enum
        type_map = {
            "i8": ast.PrimitiveType.I8,
            "i16": ast.PrimitiveType.I16,
            "i32": ast.PrimitiveType.I32,
            "i64": ast.PrimitiveType.I64,
            "f16": ast.PrimitiveType.F16,
            "f32": ast.PrimitiveType.F32,
            "f64": ast.PrimitiveType.F64,
            "bool": ast.PrimitiveType.BOOL,
            "void": ast.PrimitiveType.I32,  # Default for void
        }
        prim = type_map.get(parser_type.name.lower(), ast.PrimitiveType.I32)
        return ast.PrimitiveTypeNode(prim)

    elif isinstance(parser_type, TensorType):
        elem_type = (
            adapt_type(parser_type.elem_type) if parser_type.elem_type else ast.PrimitiveTypeNode()
        )
        return ast.TensorType(element_type=elem_type, dimensions=parser_type.dims)

    # Default fallback
    return ast.PrimitiveTypeNode()


def adapt_operand(operand: Operand) -> ast.NIROperand:
    """Convert parser operand to AST operand."""
    # Check if it's a register (%name)
    if hasattr(operand, "name") and operand.name.startswith("%"):
        return ast.Register(name=operand.name[1:])  # Strip %

    # Check if it's a global (@name)
    if hasattr(operand, "name") and operand.name.startswith("@"):
        return ast.GlobalSymbol(name=operand.name[1:])  # Strip @

    # Check if it's a literal (number or string)
    if hasattr(operand, "name"):
        # Try to parse as number
        try:
            if "." in operand.name:
                return ast.Literal(value=float(operand.name))
            else:
                return ast.Literal(value=int(operand.name))
        except ValueError:
            # It's a variable name (without % prefix in parser)
            return ast.Register(name=operand.name)

    # Fallback
    return ast.Register(name=str(operand))


def adapt_instruction(inst: Instruction) -> ast.NIRInstruction:
    """Convert parser instruction to AST instruction."""

    if isinstance(inst, BinaryOp):
        result_reg = ast.Register(
            name=(
                inst.result[1:]
                if inst.result and inst.result.startswith("%")
                else inst.result or ""
            )
        )
        return ast.ArithmeticInst(
            opcode=inst.op,
            result=result_reg,
            dest=result_reg,
            operand1=adapt_operand(inst.left),
            operand2=adapt_operand(inst.right),
        )

    elif isinstance(inst, LoadOp):
        return ast.LoadInst(
            result=ast.Register(
                name=inst.result[1:] if inst.result.startswith("%") else inst.result
            ),
            address=adapt_operand(inst.ptr),
        )

    elif isinstance(inst, StoreOp):
        return ast.StoreInst(address=adapt_operand(inst.ptr), value=adapt_operand(inst.value))

    elif isinstance(inst, AllocOp):
        return ast.AllocInst(
            result=ast.Register(
                name=inst.result[1:] if inst.result.startswith("%") else inst.result
            ),
            size=inst.size,
        )

    elif isinstance(inst, CallOp):
        return ast.CallInst(
            dest=(
                ast.Register(
                    name=(
                        inst.result[1:]
                        if inst.result and inst.result.startswith("%")
                        else inst.result or ""
                    )
                )
                if inst.result
                else None
            ),
            function=ast.GlobalSymbol(name=inst.func),
            arguments=[adapt_operand(arg) for arg in inst.args],
        )

    elif isinstance(inst, RetOp):
        return ast.ReturnInst(value=adapt_operand(inst.value) if inst.value else None)

    elif isinstance(inst, BranchOp):
        return ast.BranchInst(target=inst.target)

    elif isinstance(inst, ConditionalBranchOp):
        return ast.ConditionalBranchInst(
            condition=adapt_operand(inst.condition),
            true_target=inst.true_target,
            false_target=inst.false_target,
        )

    elif isinstance(inst, TensorOp):
        # Map tensor operations
        op_map = {
            "new": ast.TensorNewInst,
            "matmul": ast.TensorMatmulInst,
            "relu": ast.TensorReluInst,
        }

        inst_class = op_map.get(inst.op, ast.TensorNewInst)

        if inst_class == ast.TensorMatmulInst:
            return ast.TensorMatmulInst(
                result=ast.Register(
                    name=inst.result[1:] if inst.result.startswith("%") else inst.result
                ),
                operand_a=adapt_operand(inst.args[0]) if len(inst.args) > 0 else ast.Register(),
                operand_b=adapt_operand(inst.args[1]) if len(inst.args) > 1 else ast.Register(),
            )
        elif inst_class == ast.TensorReluInst:
            return ast.TensorReluInst(
                result=ast.Register(
                    name=inst.result[1:] if inst.result.startswith("%") else inst.result
                ),
                operand=adapt_operand(inst.args[0]) if len(inst.args) > 0 else ast.Register(),
            )
        else:
            return ast.TensorNewInst(
                result=ast.Register(
                    name=inst.result[1:] if inst.result.startswith("%") else inst.result
                ),
                dimensions=[],
            )

    # Fallback - return a generic instruction
    return ast.ArithmeticInst(
        opcode="add",
        result=ast.Register(name=""),
        dest=ast.Register(name=""),
        operand1=ast.Literal(value=0),
        operand2=ast.Literal(value=0),
    )


def adapt_block(block: ParserBlock) -> ast.BasicBlock:
    """Convert parser block to AST block."""
    return ast.BasicBlock(
        label=block.label, instructions=[adapt_instruction(inst) for inst in block.instructions]
    )


def adapt_function(func) -> ast.Function:
    """Convert parser function to AST function.
    
    Handles both:
    - ParserFunction (from parser.py) with .params as list of (name, type) tuples
    - NIRFunction (from ast.py or nc_to_nir) with .parameters as Parameter objects
    """
    # Check if this is already a NIRFunction with Parameter objects
    if hasattr(func, 'parameters') and func.parameters:
        first_param = func.parameters[0]
        if hasattr(first_param, 'register'):
            # Already in NIRFunction format, just need to adapt blocks
            return ast.Function(
                name=func.name,
                parameters=func.parameters,
                return_type=func.return_type,
                blocks=[adapt_block(block) for block in func.blocks],
            )
    
    # Parser function with params as tuples
    parameters = []
    params_source = getattr(func, 'params', []) or getattr(func, 'parameters', [])
    for item in params_source:
        if isinstance(item, tuple):
            name, ptype = item
            param_name = name[1:] if name.startswith("%") else name  # Strip %
            reg = ast.Register(name=param_name)
            parameters.append(ast.Parameter(type=adapt_type(ptype), register=reg))
        else:
            # Already a Parameter object
            parameters.append(item)

    return ast.Function(
        name=func.name,
        parameters=parameters,
        return_type=adapt_type(func.return_type) if func.return_type else None,
        blocks=[adapt_block(block) for block in func.blocks],
    )


def adapt_module(module: ParserModule) -> ast.NIRModule:
    """
    Convert parser module to AST module.

    This is the main entry point for adaptation.

    Args:
        module: Parser module from parse_nir()

    Returns:
        NIRModule compatible with optimizer
    """
    return ast.NIRModule(functions=[adapt_function(func) for func in module.functions])


# Convenience function
def parse_and_adapt(source: str) -> ast.NIRModule:
    """
    Parse NIR source and adapt to optimizer-compatible AST.

    Args:
        source: NIR source code

    Returns:
        NIRModule ready for optimization
    """
    from .parser import parse_nir

    parser_module = parse_nir(source)
    return adapt_module(parser_module)
