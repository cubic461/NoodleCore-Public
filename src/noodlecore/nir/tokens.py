# -*- coding: utf-8 -*-
"""
NIR Token Types - Token definitions for NIR lexer

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from enum import Enum, auto
from dataclasses import dataclass
from typing import Optional


class TokenType(Enum):
    # Literals
    INTEGER = auto()
    FLOAT = auto()
    STRING = auto()
    IDENTIFIER = auto()

    # Keywords
    DEFINE = auto()
    ENTRY = auto()
    RET = auto()
    BR = auto()
    CALL = auto()

    # Types
    I8 = auto()
    I16 = auto()
    I32 = auto()
    I64 = auto()
    F16 = auto()
    F32 = auto()
    F64 = auto()
    BOOL = auto()
    TENSOR = auto()
    FN = auto()

    # Instructions - Arithmetic
    ADD = auto()
    SUB = auto()
    MUL = auto()
    DIV = auto()

    # Instructions - Memory
    LOAD = auto()
    STORE = auto()
    ALLOC = auto()

    # Instructions - Control Flow
    ICMP = auto()

    # Instructions - Tensor
    TENSOR_NEW = auto()
    TENSOR_MATMUL = auto()
    TENSOR_RELU = auto()

    # Instructions - AI
    ATTN_SCALED_DOT = auto()
    ATTN_MULTI_HEAD = auto()
    NORM_LAYER = auto()
    NORM_BATCH = auto()
    ACT_RELU = auto()
    ACT_GELU = auto()
    ACT_SOFTMAX = auto()

    # Instructions - SIMD (Vector Operations)
    SIMD_LOAD = auto()
    SIMD_STORE = auto()
    SIMD_ADD = auto()
    SIMD_SUB = auto()
    SIMD_MUL = auto()
    SIMD_DIV = auto()
    SIMD_FMA = auto()
    SIMD_SQRT = auto()
    SIMD_MIN = auto()
    SIMD_MAX = auto()
    SIMD_CMP = auto()
    SIMD_REDUCE = auto()
    SIMD_SWIZZLE = auto()
    SIMD_BROADCAST = auto()
    SIMD_EXTRACT = auto()
    SIMD_INSERT = auto()
    SIMD_MASKED_LOAD = auto()
    SIMD_MASKED_STORE = auto()
    SIMD_BLEND = auto()
    SIMD_GATHER = auto()
    SIMD_SCATTER = auto()

    # SIMD Type keywords
    SIMD_TYPE = auto()  # simd<T, N>
    SIMD_WIDTH = auto()  # x2, x4, x8, x16

    # Symbols
    PERCENT = auto()  # % - register prefix
    AT = auto()  # @ - function name prefix
    COMMA = auto()
    COLON = auto()
    LPAREN = auto()
    RPAREN = auto()
    LBRACKET = auto()
    RBRACKET = auto()
    LBRACE = auto()
    RBRACE = auto()
    ARROW = auto()  # ->
    EQUALS = auto()  # =
    LT = auto()  # < - for tensor types
    GT = auto()  # > - for tensor types

    # Special
    NEWLINE = auto()
    EOF = auto()
    COMMENT = auto()


@dataclass
class Token:
    type: TokenType
    value: str
    line: int
    column: int
    literal_value: Optional[object] = None  # Parsed value for literals

    def __repr__(self):
        if self.literal_value is not None:
            return f"Token({self.type.name}, {self.value!r}, {self.literal_value!r}, L{self.line}:C{self.column})"
        return f"Token({self.type.name}, {self.value!r}, L{self.line}:C{self.column})"


# Keywords mapping
KEYWORDS = {
    "define": TokenType.DEFINE,
    "entry": TokenType.ENTRY,
    "ret": TokenType.RET,
    "br": TokenType.BR,
    "call": TokenType.CALL,
    "i8": TokenType.I8,
    "i16": TokenType.I16,
    "i32": TokenType.I32,
    "i64": TokenType.I64,
    "f16": TokenType.F16,
    "f32": TokenType.F32,
    "f64": TokenType.F64,
    "bool": TokenType.BOOL,
    "tensor": TokenType.TENSOR,
    "fn": TokenType.FN,
    "add": TokenType.ADD,
    "sub": TokenType.SUB,
    "mul": TokenType.MUL,
    "div": TokenType.DIV,
    "load": TokenType.LOAD,
    "store": TokenType.STORE,
    "alloc": TokenType.ALLOC,
    "icmp": TokenType.ICMP,
    "tensor.new": TokenType.TENSOR_NEW,
    "tensor.matmul": TokenType.TENSOR_MATMUL,
    "tensor.relu": TokenType.TENSOR_RELU,
    "attn.scaled_dot": TokenType.ATTN_SCALED_DOT,
    "attn.multi_head": TokenType.ATTN_MULTI_HEAD,
    "norm.layer": TokenType.NORM_LAYER,
    "norm.batch": TokenType.NORM_BATCH,
    "act.relu": TokenType.ACT_RELU,
    "act.gelu": TokenType.ACT_GELU,
    "act.softmax": TokenType.ACT_SOFTMAX,
    # SIMD instructions
    "simd.load": TokenType.SIMD_LOAD,
    "simd.store": TokenType.SIMD_STORE,
    "simd.add": TokenType.SIMD_ADD,
    "simd.sub": TokenType.SIMD_SUB,
    "simd.mul": TokenType.SIMD_MUL,
    "simd.div": TokenType.SIMD_DIV,
    "simd.fma": TokenType.SIMD_FMA,
    "simd.sqrt": TokenType.SIMD_SQRT,
    "simd.min": TokenType.SIMD_MIN,
    "simd.max": TokenType.SIMD_MAX,
    "simd.cmp": TokenType.SIMD_CMP,
    "simd.reduce": TokenType.SIMD_REDUCE,
    "simd.swizzle": TokenType.SIMD_SWIZZLE,
    "simd.broadcast": TokenType.SIMD_BROADCAST,
    "simd.extract": TokenType.SIMD_EXTRACT,
    "simd.insert": TokenType.SIMD_INSERT,
    "simd.masked.load": TokenType.SIMD_MASKED_LOAD,
    "simd.masked.store": TokenType.SIMD_MASKED_STORE,
    "simd.blend": TokenType.SIMD_BLEND,
    "simd.gather": TokenType.SIMD_GATHER,
    "simd.scatter": TokenType.SIMD_SCATTER,
    "simd": TokenType.SIMD_TYPE,
}

# Type keywords
TYPE_KEYWORDS = {
    TokenType.I8,
    TokenType.I16,
    TokenType.I32,
    TokenType.I64,
    TokenType.F16,
    TokenType.F32,
    TokenType.F64,
    TokenType.BOOL,
    TokenType.TENSOR,
    TokenType.FN,
}

# Arithmetic instructions
ARITHMETIC_INSTRUCTIONS = {TokenType.ADD, TokenType.SUB, TokenType.MUL, TokenType.DIV}

# Memory instructions
MEMORY_INSTRUCTIONS = {TokenType.LOAD, TokenType.STORE, TokenType.ALLOC}

# Control flow instructions
CONTROL_INSTRUCTIONS = {TokenType.BR, TokenType.CALL, TokenType.RET, TokenType.ICMP}

# Tensor instructions
TENSOR_INSTRUCTIONS = {TokenType.TENSOR_NEW, TokenType.TENSOR_MATMUL, TokenType.TENSOR_RELU}

# AI instructions
AI_INSTRUCTIONS = {
    TokenType.ATTN_SCALED_DOT,
    TokenType.ATTN_MULTI_HEAD,
    TokenType.NORM_LAYER,
    TokenType.NORM_BATCH,
    TokenType.ACT_RELU,
    TokenType.ACT_GELU,
    TokenType.ACT_SOFTMAX,
}

# SIMD instructions
SIMD_INSTRUCTIONS = {
    TokenType.SIMD_LOAD,
    TokenType.SIMD_STORE,
    TokenType.SIMD_ADD,
    TokenType.SIMD_SUB,
    TokenType.SIMD_MUL,
    TokenType.SIMD_DIV,
    TokenType.SIMD_FMA,
    TokenType.SIMD_SQRT,
    TokenType.SIMD_MIN,
    TokenType.SIMD_MAX,
    TokenType.SIMD_CMP,
    TokenType.SIMD_REDUCE,
    TokenType.SIMD_SWIZZLE,
    TokenType.SIMD_BROADCAST,
    TokenType.SIMD_EXTRACT,
    TokenType.SIMD_INSERT,
    TokenType.SIMD_MASKED_LOAD,
    TokenType.SIMD_MASKED_STORE,
    TokenType.SIMD_BLEND,
    TokenType.SIMD_GATHER,
    TokenType.SIMD_SCATTER,
}

# All instructions
ALL_INSTRUCTIONS = (
    ARITHMETIC_INSTRUCTIONS
    | MEMORY_INSTRUCTIONS
    | CONTROL_INSTRUCTIONS
    | TENSOR_INSTRUCTIONS
    | AI_INSTRUCTIONS
    | SIMD_INSTRUCTIONS
)
