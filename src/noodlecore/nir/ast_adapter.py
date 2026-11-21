"""
AST Adapter for NIR

Converts parser AST types to optimizer-compatible AST types.

This allows the parser to use its own simple AST structures while
the optimizer works with the richer ast.py types.

Usage:
    from noodlecore.nir.ast_adapter import adapt_module

    # Parse NIR source
    parser = NIRParser()
    parser_module = parser.parse(source)

    # Adapt to optimizer-compatible AST
    module = adapt_module(parser_module)

    # Now optimize
    optimizer = NIROptimizer()
    optimized = optimizer.optimize(module)
"""

from typing import Any, Optional
from . import ast as nir_ast


def adapt_module(parser_module: Any) -> nir_ast.NIRModule:
    """
    Convert parser Module to optimizer-compatible NIRModule.

    Args:
        parser_module: Module object from parser

    Returns:
        NIRModule compatible with optimizer
    """
    module = nir_ast.NIRModule()

    # Adapt all functions
    if hasattr(parser_module, "functions"):
        for func in parser_module.functions:
            adapted_func = adapt_function(func)
            module.functions.append(adapted_func)

    return module


def adapt_function(parser_func: Any) -> nir_ast.Function:
    """
    Convert parser Function to optimizer-compatible Function.

    Args:
        parser_func: Function object from parser

    Returns:
        Function compatible with optimizer
    """
    # Create parameters
    params = []
    if hasattr(parser_func, "params"):
        for param in parser_func.params:
            adapted_param = adapt_parameter(param)
            params.append(adapted_param)

    # Create function
    func = nir_ast.Function(
        name=getattr(parser_func, "name", "unknown"),
        parameters=params,
        return_type=adapt_type(getattr(parser_func, "return_type", None)),
    )

    # Adapt blocks
    if hasattr(parser_func, "blocks"):
        for block in parser_func.blocks:
            adapted_block = adapt_block(block)
            func.blocks.append(adapted_block)

    return func


def adapt_parameter(parser_param: Any) -> nir_ast.Parameter:
    """
    Convert parser parameter to optimizer-compatible Parameter.

    Args:
        parser_param: Parameter from parser (may be tuple or object)

    Returns:
        Parameter compatible with optimizer
    """
    if isinstance(parser_param, tuple):
        # (name, type) tuple
        name, type_str = parser_param
        reg = nir_ast.Register(name=name.lstrip("%"))
        return nir_ast.Parameter(type=adapt_type_from_str(type_str), register=reg)
    elif hasattr(parser_param, "name"):
        reg = nir_ast.Register(name=parser_param.name.lstrip("%"))
        return nir_ast.Parameter(
            type=adapt_type(getattr(parser_param, "param_type", None)), register=reg
        )
    else:
        # Fallback
        reg = nir_ast.Register(name=str(parser_param).lstrip("%"))
        return nir_ast.Parameter(type=None, register=reg)


def adapt_block(parser_block: Any) -> nir_ast.BasicBlock:
    """
    Convert parser Block to optimizer-compatible BasicBlock.

    Args:
        parser_block: Block object from parser

    Returns:
        BasicBlock compatible with optimizer
    """
    block = nir_ast.BasicBlock(label=getattr(parser_block, "label", "entry"))

    # Adapt instructions
    if hasattr(parser_block, "instructions"):
        for inst in parser_block.instructions:
            adapted_inst = adapt_instruction(inst)
            if adapted_inst:
                block.instructions.append(adapted_inst)

    return block


def adapt_instruction(parser_inst: Any) -> Optional[nir_ast.NIRInstruction]:
    """
    Convert parser instruction to optimizer-compatible instruction.

    Args:
        parser_inst: Instruction object from parser (BinaryOp, RetOp, etc.)

    Returns:
        NIRInstruction compatible with optimizer, or None if unsupported
    """
    inst_type = type(parser_inst).__name__

    # Map parser instruction types to adapter functions
    adapters = {
        "BinaryOp": adapt_binary_op,
        "RetOp": adapt_ret_op,
        "LoadOp": adapt_load_op,
        "StoreOp": adapt_store_op,
        "AllocOp": adapt_alloc_op,
        "BranchOp": adapt_branch_op,
        "CondBranchOp": adapt_cond_branch_op,
        "CallOp": adapt_call_op,
        "ICmpOp": adapt_icmp_op,
        "TensorNewOp": adapt_tensor_new_op,
        "TensorMatmulOp": adapt_tensor_matmul_op,
        "TensorReluOp": adapt_tensor_relu_op,
    }

    adapter = adapters.get(inst_type)
    if adapter:
        return adapter(parser_inst)

    # Unknown instruction type - skip
    return None


def adapt_binary_op(op: Any) -> nir_ast.ArithmeticInst:
    """Convert BinaryOp to ArithmeticInst."""
    # Extract operands
    left = adapt_operand(getattr(op, "left", None))
    right = adapt_operand(getattr(op, "right", None))
    result = adapt_operand(getattr(op, "result", None))

    # Result should be a Register
    if not isinstance(result, nir_ast.Register):
        result = nir_ast.Register(name=str(result))

    # Map operation names
    op_name = getattr(op, "op", "add").lower()

    return nir_ast.ArithmeticInst(
        opcode=op_name, dest=result, operand1=left, operand2=right, result=result
    )


def adapt_ret_op(op: Any) -> nir_ast.ReturnInst:
    """Convert RetOp to ReturnInst."""
    value = adapt_operand(getattr(op, "value", None))

    return nir_ast.ReturnInst(value=value)


def adapt_load_op(op: Any) -> nir_ast.LoadInst:
    """Convert LoadOp to LoadInst."""
    ptr = adapt_operand(getattr(op, "ptr", None))
    result = adapt_operand(getattr(op, "result", None))

    # Result should be a Register
    if not isinstance(result, nir_ast.Register):
        result = nir_ast.Register(name=str(result))

    # ptr should be wrapped in MemoryRef
    if not isinstance(ptr, nir_ast.MemoryRef):
        ptr = nir_ast.MemoryRef(address=ptr)

    return nir_ast.LoadInst(dest=result, address=ptr, result=result)


def adapt_store_op(op: Any) -> nir_ast.StoreInst:
    """Convert StoreOp to StoreInst."""
    value = adapt_operand(getattr(op, "value", None))
    ptr = adapt_operand(getattr(op, "ptr", None))

    # ptr should be wrapped in MemoryRef
    if not isinstance(ptr, nir_ast.MemoryRef):
        ptr = nir_ast.MemoryRef(address=ptr)

    return nir_ast.StoreInst(address=ptr, value=value)


def adapt_alloc_op(op: Any) -> nir_ast.AllocInst:
    """Convert AllocOp to AllocInst."""
    size = adapt_operand(getattr(op, "size", None))
    result = adapt_operand(getattr(op, "result", None))

    # Result should be a Register
    if not isinstance(result, nir_ast.Register):
        result = nir_ast.Register(name=str(result))

    # Size should be a Literal
    if not isinstance(size, nir_ast.Literal):
        size = nir_ast.Literal(value=str(size))

    return nir_ast.AllocInst(dest=result, size=size, result=result)


def adapt_branch_op(op: Any) -> nir_ast.BranchInst:
    """Convert BranchOp to BranchInst."""
    target = getattr(op, "target", "unknown")

    return nir_ast.BranchInst(target=target)


def adapt_cond_branch_op(op: Any) -> nir_ast.ConditionalBranchInst:
    """Convert CondBranchOp to ConditionalBranchInst."""
    cond = adapt_operand(getattr(op, "cond", None))
    true_target = getattr(op, "true_target", "true")
    false_target = getattr(op, "false_target", "false")

    return nir_ast.ConditionalBranchInst(
        condition=cond, true_target=true_target, false_target=false_target
    )


def adapt_call_op(op: Any) -> nir_ast.CallInst:
    """Convert CallOp to CallInst."""
    func_name = getattr(op, "func", "unknown")
    args = [adapt_operand(arg) for arg in getattr(op, "args", [])]
    result = adapt_operand(getattr(op, "result", None))

    return nir_ast.CallInst(function_name=func_name, arguments=args, result=result)


def adapt_icmp_op(op: Any) -> nir_ast.ICmpInst:
    """Convert ICmpOp to ICmpInst."""
    predicate = getattr(op, "predicate", "eq")
    left = adapt_operand(getattr(op, "left", None))
    right = adapt_operand(getattr(op, "right", None))
    result = adapt_operand(getattr(op, "result", None))

    # Result should be a Register
    if not isinstance(result, nir_ast.Register):
        result = nir_ast.Register(name=str(result))

    return nir_ast.ICmpInst(
        predicate=predicate, operand1=left, operand2=right, dest=result, result=result
    )


def adapt_tensor_new_op(op: Any) -> nir_ast.TensorNewInst:
    """Convert TensorNewOp to TensorNewInst."""
    element_type = adapt_type(getattr(op, "element_type", None))
    dimensions = getattr(op, "dimensions", [])
    result = adapt_operand(getattr(op, "result", None))

    # Result should be a Register
    if not isinstance(result, nir_ast.Register):
        result = nir_ast.Register(name=str(result))

    return nir_ast.TensorNewInst(
        element_type=element_type, dimensions=dimensions, dest=result, result=result
    )


def adapt_tensor_matmul_op(op: Any) -> nir_ast.TensorMatmulInst:
    """Convert TensorMatmulOp to TensorMatmulInst."""
    left = adapt_operand(getattr(op, "left", None))
    right = adapt_operand(getattr(op, "right", None))
    result = adapt_operand(getattr(op, "result", None))

    # Result should be a Register
    if not isinstance(result, nir_ast.Register):
        result = nir_ast.Register(name=str(result))

    return nir_ast.TensorMatmulInst(operand1=left, operand2=right, dest=result, result=result)


def adapt_tensor_relu_op(op: Any) -> nir_ast.TensorReluInst:
    """Convert TensorReluOp to TensorReluInst."""
    input_tensor = adapt_operand(getattr(op, "input", None))
    result = adapt_operand(getattr(op, "result", None))

    # Result should be a Register
    if not isinstance(result, nir_ast.Register):
        result = nir_ast.Register(name=str(result))

    return nir_ast.TensorReluInst(operand=input_tensor, dest=result, result=result)


def adapt_operand(operand: Any) -> nir_ast.NIROperand:
    """
    Convert parser operand to optimizer-compatible operand.

    Args:
        operand: Operand from parser (Register, Literal, etc.)

    Returns:
        NIROperand compatible with optimizer
    """
    if operand is None:
        return nir_ast.Literal(value=0)

    # Already an ast type?
    if isinstance(
        operand, (nir_ast.Register, nir_ast.Literal, nir_ast.GlobalSymbol, nir_ast.MemoryRef)
    ):
        return operand

    # String operand
    if isinstance(operand, str):
        if operand.startswith("%"):
            reg = nir_ast.Register()
            reg.name = operand[1:]  # Remove % prefix
            return reg
        elif operand.startswith("@"):
            return nir_ast.GlobalSymbol(name=operand[1:])
        else:
            # Try to parse as number
            try:
                if "." in operand:
                    return nir_ast.Literal(value=float(operand))
                else:
                    return nir_ast.Literal(value=int(operand))
            except ValueError:
                return nir_ast.Literal(value=operand)

    # Number operand
    if isinstance(operand, (int, float)):
        return nir_ast.Literal(value=operand)

    # Register object from parser
    if hasattr(operand, "name"):
        name = operand.name

        # Check if it's actually a number (from parser)
        if isinstance(name, str):
            if name.startswith("%"):
                reg = nir_ast.Register()
                reg.name = name[1:]  # Remove % prefix
                reg.type = adapt_type(getattr(operand, "type", None))
                return reg
            elif name.startswith("@"):
                return nir_ast.GlobalSymbol(name=name[1:])
            else:
                # Try to parse as number
                try:
                    if "." in name:
                        return nir_ast.Literal(value=float(name))
                    else:
                        return nir_ast.Literal(value=int(name))
                except ValueError:
                    # It's a variable name without % prefix
                    reg = nir_ast.Register()
                    reg.name = name
                    reg.type = adapt_type(getattr(operand, "type", None))
                    return reg
        else:
            # Non-string name
            reg = nir_ast.Register()
            reg.name = str(name)
            reg.type = adapt_type(getattr(operand, "type", None))
            return reg

    # Fallback
    return nir_ast.Literal(value=str(operand))


def adapt_type(type_obj: Any) -> Optional[nir_ast.NIRType]:
    """
    Convert parser type to optimizer-compatible type.

    Args:
        type_obj: Type from parser

    Returns:
        NIRType compatible with optimizer, or None
    """
    if type_obj is None:
        return None

    # Already an ast type?
    if isinstance(type_obj, nir_ast.NIRType):
        return type_obj

    # String type
    if isinstance(type_obj, str):
        return adapt_type_from_str(type_obj)

    # Type object with name
    if hasattr(type_obj, "name"):
        return adapt_type_from_str(type_obj.name)

    return None


def adapt_type_from_str(type_str: str) -> Optional[nir_ast.NIRType]:
    """
    Convert type string to optimizer-compatible type.

    Args:
        type_str: Type string (e.g., "i32", "f32", "tensor<f32, [?,?]>")

    Returns:
        NIRType compatible with optimizer
    """
    if not type_str:
        return None

    type_str = type_str.strip().lower()

    # Primitive types
    primitive_map = {
        "i8": nir_ast.PrimitiveType.I8,
        "i16": nir_ast.PrimitiveType.I16,
        "i32": nir_ast.PrimitiveType.I32,
        "i64": nir_ast.PrimitiveType.I64,
        "f16": nir_ast.PrimitiveType.F16,
        "f32": nir_ast.PrimitiveType.F32,
        "f64": nir_ast.PrimitiveType.F64,
        "bool": nir_ast.PrimitiveType.BOOL,
        "void": None,
    }

    if type_str in primitive_map:
        prim_type = primitive_map[type_str]
        if prim_type is None:
            return None
        return nir_ast.PrimitiveTypeNode(primitive=prim_type)

    # Tensor type (simplified parsing)
    if type_str.startswith("tensor"):
        # For now, create a simple tensor type
        # Full parsing would need more complex logic
        return nir_ast.TensorType(
            element_type=nir_ast.PrimitiveTypeNode(primitive_type=nir_ast.PrimitiveType.F32),
            dimensions=[-1, -1],  # Dynamic dimensions
        )

    # Function type
    if type_str.startswith("fn"):
        # Simplified - would need full parsing
        return nir_ast.FunctionType(
            param_types=[],
            return_type=nir_ast.PrimitiveTypeNode(primitive_type=nir_ast.PrimitiveType.I32),
        )

    # Unknown - default to i32
    return nir_ast.PrimitiveTypeNode(primitive_type=nir_ast.PrimitiveType.I32)


# Convenience function for full pipeline
def parse_and_adapt(source: str) -> nir_ast.NIRModule:
    """
    Parse NIR source and adapt to optimizer-compatible AST.

    Args:
        source: NIR source code

    Returns:
        NIRModule ready for optimization
    """
    from .lexer import NIRLexer
    from .parser import NIRParser

    # Tokenize
    lexer = NIRLexer()
    tokens = lexer.tokenize(source)

    # Parse
    parser = NIRParser()
    parser_module = parser.parse(tokens)

    # Adapt
    return adapt_module(parser_module)
