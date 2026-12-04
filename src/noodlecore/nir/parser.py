# -*- coding: utf-8 -*-
from __future__ import annotations

"""
NIR - Noodle Intermediate Representation Parser

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.

This module provides a lexer and parser for NIR code.
"""

from dataclasses import dataclass
from enum import Enum, auto


class TokenType(Enum):
    INTEGER = auto()
    FLOAT = auto()
    STRING = auto()
    IDENTIFIER = auto()
    DEFINE = auto()
    ENTRY = auto()
    RET = auto()
    BR = auto()
    CALL = auto()
    ALLOC = auto()
    LOAD = auto()
    STORE = auto()
    TENSOR = auto()
    ATTN = auto()
    NORM = auto()
    ACT = auto()
    SIMD = auto()
    I8 = auto()
    I16 = auto()
    I32 = auto()
    I64 = auto()
    F16 = auto()
    F32 = auto()
    F64 = auto()
    BOOL = auto()
    VOID = auto()
    FN = auto()
    ARROW = auto()
    COMMA = auto()
    LPAREN = auto()
    RPAREN = auto()
    LBRACKET = auto()
    RBRACKET = auto()
    LBRACE = auto()
    RBRACE = auto()
    EQUALS = auto()
    PERCENT = auto()
    AT = auto()
    COLON = auto()
    LT = auto()
    GT = auto()
    DOT = auto()
    QUESTION = auto()
    NEWLINE = auto()
    EOF = auto()


@dataclass
class Token:
    type: TokenType
    value: str
    line: int
    column: int

    def __repr__(self):
        return f"Token({self.type.name}, {self.value!r})"


KEYWORDS = {
    "define": TokenType.DEFINE,
    "entry": TokenType.ENTRY,
    "ret": TokenType.RET,
    "br": TokenType.BR,
    "call": TokenType.CALL,
    "alloc": TokenType.ALLOC,
    "load": TokenType.LOAD,
    "store": TokenType.STORE,
    "tensor": TokenType.TENSOR,
    "attn": TokenType.ATTN,
    "norm": TokenType.NORM,
    "act": TokenType.ACT,
    "simd": TokenType.SIMD,
    "i8": TokenType.I8,
    "i16": TokenType.I16,
    "i32": TokenType.I32,
    "i64": TokenType.I64,
    "f16": TokenType.F16,
    "f32": TokenType.F32,
    "f64": TokenType.F64,
    "bool": TokenType.BOOL,
    "void": TokenType.VOID,
    "fn": TokenType.FN,
}


class NIRLexer:
    def __init__(self, source: str) -> None:
        self.source = source
        self.pos = 0
        self.line = 1
        self.column = 1
        self.tokens: list[Token] = []

    def error(self, msg: str) -> None:
        raise SyntaxError(f"Lexer error at line {self.line}, column {self.column}: {msg}")

    def peek(self, offset: int = 0) -> str | None:
        pos = self.pos + offset
        if pos >= len(self.source):
            return None
        return self.source[pos]

    def advance(self) -> str | None:
        if self.pos >= len(self.source):
            return None
        ch = self.source[self.pos]
        self.pos += 1
        if ch == "\n":
            self.line += 1
            self.column = 1
        else:
            self.column += 1
        return ch

    def skip_whitespace(self) -> None:
        while self.peek() and self.peek() in " \t\r":
            self.advance()

    def skip_comment(self) -> None:
        if self.peek() == ";":
            while self.peek() and self.peek() != "\n":
                self.advance()

    def read_number(self) -> Token:
        start_line = self.line
        start_col = self.column
        num_str = ""
        while self.peek() and self.peek().isdigit():
            num_str += self.advance()
        if self.peek() == "." and self.peek(1) and self.peek(1).isdigit():
            num_str += self.advance()
            while self.peek() and self.peek().isdigit():
                num_str += self.advance()
            return Token(TokenType.FLOAT, num_str, start_line, start_col)
        return Token(TokenType.INTEGER, num_str, start_line, start_col)

    def read_identifier(self) -> Token:
        start_line = self.line
        start_col = self.column
        ident = ""
        while self.peek() and (self.peek().isalnum() or self.peek() in "_."):
            ident += self.advance()
        token_type = KEYWORDS.get(ident, TokenType.IDENTIFIER)
        return Token(token_type, ident, start_line, start_col)

    def tokenize(self) -> list[Token]:
        while self.pos < len(self.source):
            self.skip_whitespace()
            self.skip_comment()
            if self.pos >= len(self.source):
                break
            ch = self.peek()
            start_line = self.line
            start_col = self.column
            if ch == "\n":
                self.advance()
                self.tokens.append(Token(TokenType.NEWLINE, "\n", start_line, start_col))
            elif ch.isdigit():
                self.tokens.append(self.read_number())
            elif ch.isalpha() or ch == "_":
                self.tokens.append(self.read_identifier())
            elif ch == "-" and self.peek(1) == ">":
                self.advance()
                self.advance()
                self.tokens.append(Token(TokenType.ARROW, "->", start_line, start_col))
            elif ch == ",":
                self.advance()
                self.tokens.append(Token(TokenType.COMMA, ",", start_line, start_col))
            elif ch == "(":
                self.advance()
                self.tokens.append(Token(TokenType.LPAREN, "(", start_line, start_col))
            elif ch == ")":
                self.advance()
                self.tokens.append(Token(TokenType.RPAREN, ")", start_line, start_col))
            elif ch == "[":
                self.advance()
                self.tokens.append(Token(TokenType.LBRACKET, "[", start_line, start_col))
            elif ch == "]":
                self.advance()
                self.tokens.append(Token(TokenType.RBRACKET, "]", start_line, start_col))
            elif ch == "{":
                self.advance()
                self.tokens.append(Token(TokenType.LBRACE, "{", start_line, start_col))
            elif ch == "}":
                self.advance()
                self.tokens.append(Token(TokenType.RBRACE, "}", start_line, start_col))
            elif ch == "=":
                self.advance()
                self.tokens.append(Token(TokenType.EQUALS, "=", start_line, start_col))
            elif ch == "%":
                self.advance()
                self.tokens.append(Token(TokenType.PERCENT, "%", start_line, start_col))
            elif ch == "@":
                self.advance()
                self.tokens.append(Token(TokenType.AT, "@", start_line, start_col))
            elif ch == ":":
                self.advance()
                self.tokens.append(Token(TokenType.COLON, ":", start_line, start_col))
            elif ch == "<":
                self.advance()
                self.tokens.append(Token(TokenType.LT, "<", start_line, start_col))
            elif ch == ">":
                self.advance()
                self.tokens.append(Token(TokenType.GT, ">", start_line, start_col))
            elif ch == ".":
                self.advance()
                self.tokens.append(Token(TokenType.DOT, ".", start_line, start_col))
            elif ch == "?":
                self.advance()
                self.tokens.append(Token(TokenType.QUESTION, "?", start_line, start_col))
            elif ch == "*":
                self.advance()
                self.tokens.append(Token(TokenType.IDENTIFIER, "*", start_line, start_col))
            elif ch == "+":
                self.advance()
                self.tokens.append(Token(TokenType.IDENTIFIER, "+", start_line, start_col))
            elif ch == "-":
                self.advance()
                self.tokens.append(Token(TokenType.IDENTIFIER, "-", start_line, start_col))
            elif ch == '"':
                # Handle string literals
                self.advance()
                value = ""
                while self.peek() and self.peek() != '"':
                    value += self.advance()
                if self.peek() == '"':
                    self.advance()
                    self.tokens.append(Token(TokenType.STRING, f'"{value}"', start_line, start_col))
                else:
                    # Unclosed string - don't add closing quote
                    self.tokens.append(Token(TokenType.STRING, f'"{value}', start_line, start_col))
            else:
                self.error(f"Unexpected character: {ch}")
        self.tokens.append(Token(TokenType.EOF, "", self.line, self.column))
        return self.tokens


@dataclass
class Type:
    pass


@dataclass
class PrimitiveType(Type):
    name: str


@dataclass
class TensorType(Type):
    element_type: str
    shape: list[int | str]  # int for fixed size, str for named dimensions


@dataclass
class FunctionType(Type):
    params: list[Type]
    return_type: Type


@dataclass
class Operand:
    name: str


@dataclass
class Instruction:
    pass


@dataclass
class BinaryOp(Instruction):
    result: str | None
    op: str
    left: Operand
    right: Operand


@dataclass
class LoadOp(Instruction):
    result: str
    ptr: Operand


@dataclass
class StoreOp(Instruction):
    ptr: Operand
    value: Operand


@dataclass
class AllocOp(Instruction):
    result: str
    size: int


@dataclass
class CallOp(Instruction):
    result: str | None
    func: str
    args: list[Operand]


@dataclass
class RetOp(Instruction):
    value: Operand | None


@dataclass
class BranchOp(Instruction):
    target: str


@dataclass
class ConditionalBranchOp(Instruction):
    condition: Operand
    true_target: str
    false_target: str


@dataclass
class TensorOp(Instruction):
    result: str
    op: str
    args: list[Operand]


@dataclass
class SIMDOp(Instruction):
    result: str | None
    op: str
    args: list[Operand]


@dataclass
class Block:
    label: str
    instructions: list[Instruction]


@dataclass
class Function:
    name: str
    params: list[tuple]
    return_type: Type
    blocks: list[Block]


@dataclass
class Module:
    functions: list[Function]


class NIRParser:
    def __init__(self, tokens: list[Token] | str | None = None) -> None:
        """
        Initialize NIRParser.

        Args:
            tokens: Either a list of tokens from NIRLexer, or a string of NIR source code.
                   If source code is provided, it will be tokenized automatically.
        """
        if isinstance(tokens, str):
            # Tokenize source code automatically
            lexer = NIRLexer(tokens)
            self.tokens = lexer.tokenize()
        elif tokens is None:
            # Allow empty initialization for flexibility
            self.tokens = [Token(TokenType.EOF, "", 0, 0)]
        else:
            self.tokens = tokens
        self.pos = 0

    def error(self, msg: str) -> None:
        token = self.current()
        raise SyntaxError(f"Parser error at line {token.line}, column {token.column}: {msg}")

    def current(self) -> Token:
        if self.pos >= len(self.tokens):
            return self.tokens[-1]
        return self.tokens[self.pos]

    def peek(self, offset: int = 0) -> Token:
        pos = self.pos + offset
        if pos >= len(self.tokens):
            return self.tokens[-1]
        return self.tokens[pos]

    def advance(self) -> Token:
        token = self.current()
        self.pos += 1
        return token

    def expect(self, token_type: TokenType) -> Token:
        token = self.current()
        if token.type != token_type:
            self.error(f"Expected {token_type.name}, got {token.type.name}")
        return self.advance()

    def skip_newlines(self) -> None:
        while self.current().type == TokenType.NEWLINE:
            self.advance()

    def _accept_identifier(self) -> str:
        """Accept IDENTIFIER or keyword tokens that can serve as identifiers."""
        ct = self.current().type
        if ct == TokenType.IDENTIFIER or ct in (
            TokenType.ATTN, TokenType.NORM, TokenType.ACT,
            TokenType.TENSOR, TokenType.SIMD, TokenType.ENTRY
        ):
            return self.advance().value
        self.error(f"Expected IDENTIFIER, got {ct.name}")

    def parse_type(self) -> Type:
        token = self.current()
        if token.type in (
            TokenType.I8,
            TokenType.I16,
            TokenType.I32,
            TokenType.I64,
            TokenType.F16,
            TokenType.F32,
            TokenType.F64,
            TokenType.BOOL,
            TokenType.VOID,
        ):
            self.advance()
            return PrimitiveType(token.value)
        if token.type == TokenType.STRING:
            self.advance()
            return PrimitiveType("string")
        # Tokenizer may return 'string' as IDENTIFIER
        if token.type == TokenType.IDENTIFIER and token.value == "string":
            self.advance()
            return PrimitiveType("string")
        if token.type == TokenType.TENSOR:
            self.advance()
            self.expect(TokenType.LT)
            elem_type = self.current().value
            self.advance()
            self.expect(TokenType.COMMA)
            self.expect(TokenType.LBRACKET)
            shape: list[int | str] = []
            while self.current().type not in (TokenType.RBRACKET, TokenType.GT):
                if self.current().type == TokenType.INTEGER:
                    shape.append(int(self.current().value))
                    self.advance()
                elif self.current().type == TokenType.QUESTION:
                    shape.append(-1)
                    self.advance()
                elif self.current().type == TokenType.IDENTIFIER:
                    # Named dimension like 'batch', 'heads', etc.
                    shape.append(self.current().value)
                    self.advance()
                if self.current().type == TokenType.COMMA:
                    self.advance()
            if self.current().type == TokenType.RBRACKET:
                self.advance()
            if self.current().type == TokenType.GT:
                self.advance()
            return TensorType(elem_type, shape)
        self.error(f"Expected type, got {token.type.name}")

    def parse_operand(self) -> Operand:
        token = self.current()
        # Handle unary minus for negative numbers
        if token.type == TokenType.IDENTIFIER and token.value == "-":
            self.advance()
            next_tok = self.current()
            if next_tok.type == TokenType.INTEGER:
                self.advance()
                return Operand("-" + next_tok.value)
            elif next_tok.type == TokenType.FLOAT:
                self.advance()
                return Operand("-" + next_tok.value)
            return Operand("-")
        if token.type == TokenType.PERCENT:
            self.advance()
            name = self._accept_identifier()
            return Operand(f"%{name}")
        if token.type == TokenType.IDENTIFIER:
            self.advance()
            return Operand(token.value)
        if token.type == TokenType.INTEGER:
            self.advance()
            return Operand(token.value)
        if token.type == TokenType.FLOAT:
            self.advance()
            return Operand(token.value)
        if token.type == TokenType.STRING:
            self.advance()
            return Operand(token.value)
        # Type keywords as operands (for dtype=f32 kwargs)
        if token.type in (TokenType.I8, TokenType.I16, TokenType.I32, TokenType.I64,
                          TokenType.F16, TokenType.F32, TokenType.F64, TokenType.BOOL,
                          TokenType.TENSOR, TokenType.SIMD, TokenType.VOID):
            self.advance()
            return Operand(token.value)
        if token.type == TokenType.LBRACKET:
            # Array operand: [elem1, elem2, ...] including slices and null
            self.advance()
            elements = []
            while self.current().type != TokenType.RBRACKET:
                # Handle null keyword as operand
                if self.current().type == TokenType.IDENTIFIER and self.current().value == "null":
                    self.advance()
                    elem_str = "null"
                    # Check for slice after null: null:start
                    if self.current().type == TokenType.COLON:
                        self.advance()
                        slice_end = self.parse_operand()
                        elem_str = f"null:{slice_end.name}"
                    elements.append(elem_str)
                else:
                    elem = self.parse_operand()
                    elem_str = elem.name
                    # Check for slice syntax: a:b
                    if self.current().type == TokenType.COLON:
                        self.advance()
                        slice_end = self.parse_operand()
                        elem_str = f"{elem_str}:{slice_end.name}"
                    elements.append(elem_str)
                if self.current().type == TokenType.COMMA:
                    self.advance()
            self.expect(TokenType.RBRACKET)
            joined = ", ".join(elements)
            return Operand(f"[{joined}]")
        self.error(f"Expected operand, got {token.type.name}")

    def _peek_equals(self) -> bool:
        """Check if the token after current is EQUALS (for kwarg detection)."""
        if self.pos + 1 < len(self.tokens):
            return self.tokens[self.pos + 1].type == TokenType.EQUALS
        return False

    def parse_instruction(self) -> Instruction:
        self.skip_newlines()
        token = self.current()
        if token.type == TokenType.RET:
            self.advance()
            # Handle tuple return: ret (%a, %b) - return first element
            if self.current().type == TokenType.LPAREN:
                self.advance()  # consume (
                value = self.parse_operand()
                # Skip remaining tuple elements
                while self.current().type == TokenType.COMMA:
                    self.advance()
                    self.parse_operand()  # discard
                if self.current().type == TokenType.RPAREN:
                    self.advance()  # consume )
                return RetOp(value)
            if self.current().type in (
                TokenType.PERCENT,
                TokenType.INTEGER,
                TokenType.FLOAT,
                TokenType.IDENTIFIER,
                TokenType.STRING,
            ):
                value = self.parse_operand()
                return RetOp(value)
            return RetOp(None)
        if token.type == TokenType.BR:
            self.advance()
            if self.current().type == TokenType.LPAREN:
                self.advance()
                condition = self.parse_operand()
                self.expect(TokenType.COMMA)
                true_target = self.expect(TokenType.IDENTIFIER).value
                self.expect(TokenType.COMMA)
                false_target = self.expect(TokenType.IDENTIFIER).value
                self.expect(TokenType.RPAREN)
                return ConditionalBranchOp(condition, true_target, false_target)
            # Support 'br label' or 'br <target>' syntax
            if self.current().type == TokenType.IDENTIFIER and self.current().value == "label":
                self.advance()
                if self.current().type == TokenType.IDENTIFIER:
                    target = self.advance().value
                else:
                    target = "label"
            else:
                target = self.expect(TokenType.IDENTIFIER).value
            return BranchOp(target)
        if token.type == TokenType.CALL:
            self.advance()
            # Handle @function_name syntax
            if self.current().type == TokenType.AT:
                self.advance()
            func = self.expect(TokenType.IDENTIFIER).value
            self.expect(TokenType.LPAREN)
            args: list[Operand] = []
            while self.current().type != TokenType.RPAREN:
                # Handle keyword arguments: name=value
                if self.current().type == TokenType.IDENTIFIER and self.peek(1).type == TokenType.EQUALS:
                    kwarg_name = self.advance().value  # consume name
                    self.advance()  # consume =
                    kwarg_val = self.parse_operand()
                    args.append(Operand(f"{kwarg_name}={kwarg_val.name}"))
                else:
                    args.append(self.parse_operand())
                if self.current().type == TokenType.COMMA:
                    self.advance()
            self.expect(TokenType.RPAREN)
            return CallOp(None, func, args)
        if token.type == TokenType.ALLOC:
            self.advance()
            # Handle alloc i32 (type-based) or alloc 4 (size-based)
            if self.current().type == TokenType.INTEGER:
                size = int(self.current().value)
                self.advance()
                return AllocOp(None, size)
            else:
                # Type-based allocation - get the type and use its size
                type_token = self.current()
                if type_token.type in (TokenType.I8, TokenType.I16, TokenType.I32, TokenType.I64,
                                       TokenType.F16, TokenType.F32, TokenType.F64, TokenType.BOOL):
                    self.advance()
                    # Map type to size (in bytes)
                    type_sizes = {
                        TokenType.I8: 1, TokenType.I16: 2, TokenType.I32: 4, TokenType.I64: 8,
                        TokenType.F16: 2, TokenType.F32: 4, TokenType.F64: 8, TokenType.BOOL: 1
                    }
                    size = type_sizes.get(type_token.type, 4)
                    return AllocOp(None, size)
                self.error(f"Expected type or integer for alloc, got {type_token.type.name}")
        if token.type == TokenType.LOAD:
            self.advance()
            ptr = self.parse_operand()
            return LoadOp(None, ptr.name)
        if token.type == TokenType.STORE:
            self.advance()
            ptr = self.parse_operand()
            self.expect(TokenType.COMMA)
            # Check for tensor function call as value: tensor.zeros(...), tensor.ones(...)
            # Tokenizer may return tensor.X as IDENTIFIER or as TENSOR + DOT + IDENTIFIER
            ct = self.current().type
            cv = self.current().value
            if ct == TokenType.TENSOR or (ct == TokenType.IDENTIFIER and cv.startswith("tensor.")):
                if ct == TokenType.IDENTIFIER:
                    # Already has full name like tensor.zeros
                    self.advance()
                    fn_name = cv.split(".", 1)[1] if "." in cv else cv
                else:
                    self.advance()
                    self.expect(TokenType.DOT)
                    fn_name = self.expect(TokenType.IDENTIFIER).value
                self.expect(TokenType.LPAREN)
                args = []
                while self.current().type != TokenType.RPAREN:
                    args.append(self.parse_operand())
                    if self.current().type == TokenType.COMMA:
                        self.advance()
                self.expect(TokenType.RPAREN)
                value = Operand(f"tensor.{fn_name}")
            else:
                value = self.parse_operand()
            return StoreOp(ptr, value)
        if token.type == TokenType.TENSOR:
            self.advance()
            self.expect(TokenType.DOT)
            op_name = self.expect(TokenType.IDENTIFIER).value
            self.expect(TokenType.LPAREN)
            args = []
            while self.current().type != TokenType.RPAREN:
                args.append(self.parse_operand())
                if self.current().type == TokenType.COMMA:
                    self.advance()
            self.expect(TokenType.RPAREN)
            return TensorOp(None, op_name, args)
        if token.type == TokenType.SIMD:
            self.advance()
            self.expect(TokenType.DOT)
            op_name = self.expect(TokenType.IDENTIFIER).value
            self.expect(TokenType.LPAREN)
            args = []
            while self.current().type != TokenType.RPAREN:
                args.append(self.parse_operand())
                if self.current().type == TokenType.COMMA:
                    self.advance()
            self.expect(TokenType.RPAREN)
            return SIMDOp(None, op_name, args)
        # Handle icmp.X patterns (icmp.gt, icmp.lt, icmp.eq, icmp.le, icmp.ge, icmp.ne)
        if token.type == TokenType.IDENTIFIER and token.value.startswith("icmp."):
            self.advance()
            cmp_op = token.value[5:]  # Extract 'gt', 'lt', 'eq', etc.
            left = self.parse_operand()
            self.expect(TokenType.COMMA)
            right = self.parse_operand()
            # Return as BinaryOp with the comparison operator
            return BinaryOp(None, f"icmp.{cmp_op}", left, right)
        # Handle br.cond pattern
        if token.type == TokenType.IDENTIFIER and token.value == "br.cond":
            self.advance()
            condition = self.parse_operand()
            self.expect(TokenType.COMMA)
            true_target = self.expect(TokenType.IDENTIFIER).value
            self.expect(TokenType.COMMA)
            false_target = self.expect(TokenType.IDENTIFIER).value
            return ConditionalBranchOp(condition, true_target, false_target)
        # Handle tensor.X patterns (tensor.matmul, tensor.reshape, etc.)
        if token.type == TokenType.IDENTIFIER and token.value.startswith("tensor."):
            self.advance()
            op_name = token.value[7:]
            if self.current().type == TokenType.LPAREN:
                self.advance()
                args = []
                while self.current().type != TokenType.RPAREN:
                    args.append(self.parse_operand())
                    if self.current().type == TokenType.COMMA:
                        self.advance()
                self.expect(TokenType.RPAREN)
            else:
                left = self.parse_operand()
                args = [left]
                while self.current().type == TokenType.COMMA:
                    self.advance()
                    args.append(self.parse_operand())
            return TensorOp(None, op_name, args)
        # Handle attn.X patterns (attn.scaled_dot, attn.multi_head, etc.)
        if token.type == TokenType.IDENTIFIER and token.value.startswith("attn."):
            self.advance()
            op_name = token.value[5:]  # Extract 'scaled_dot', 'multi_head', etc.
            left = self.parse_operand()
            args = [left]
            while self.current().type == TokenType.COMMA:
                self.advance()
                args.append(self.parse_operand())
            return TensorOp(None, f"attn.{op_name}", args)
        # Handle act.X patterns (act.relu, act.gelu, act.softmax, etc.)
        if token.type == TokenType.IDENTIFIER and token.value.startswith("act."):
            self.advance()
            op_name = token.value[4:]  # Extract 'relu', 'gelu', 'softmax', etc.
            operand = self.parse_operand()
            args = [operand]
            # Handle optional dim parameter (e.g., act.softmax %x, dim=-1)
            while self.current().type == TokenType.COMMA:
                self.advance()
                # Skip named parameters like dim=-1 for now (they're just identifiers)
                if self.current().type == TokenType.IDENTIFIER:
                    self.advance()
                else:
                    args.append(self.parse_operand())
            return TensorOp(None, f"act.{op_name}", args)
        # Handle norm.X patterns (norm.layer, norm.batch, etc.)
        if token.type == TokenType.IDENTIFIER and token.value.startswith("norm."):
            self.advance()
            op_name = token.value[5:]  # Extract 'layer', 'batch', etc.
            operand = self.parse_operand()
            args = [operand]
            while self.current().type == TokenType.COMMA:
                self.advance()
                args.append(self.parse_operand())
            return TensorOp(None, f"norm.{op_name}", args)
        # Handle simd.XXX() when lexer tokenizes as single identifier
        if token.type == TokenType.IDENTIFIER and token.value.startswith("simd."):
            self.advance()
            op_name = token.value[5:]  # Extract 'add', 'mul', 'dot', etc.
            self.expect(TokenType.LPAREN)
            args = []
            while self.current().type != TokenType.RPAREN:
                args.append(self.parse_operand())
                if self.current().type == TokenType.COMMA:
                    self.advance()
            self.expect(TokenType.RPAREN)
            return SIMDOp(None, op_name, args)
        if token.type == TokenType.PERCENT:
            self.advance()
            result = self._accept_identifier()
            self.expect(TokenType.EQUALS)
            next_token = self.current()
            if next_token.type == TokenType.IDENTIFIER:
                op = self.advance().value
                # Check for simd.op pattern (simd.add, simd.mul, simd.dot)
                if op.startswith("simd."):
                    op_name = op[5:]  # Extract 'add', 'mul', 'dot', etc.
                    self.expect(TokenType.LPAREN)
                    args = []
                    while self.current().type != TokenType.RPAREN:
                        args.append(self.parse_operand())
                        if self.current().type == TokenType.COMMA:
                            self.advance()
                    self.expect(TokenType.RPAREN)
                    return SIMDOp(f"%{result}", op_name, args)
                # Check for icmp.X pattern (icmp.gt, icmp.lt, icmp.eq, etc.)
                if op.startswith("icmp."):
                    left = self.parse_operand()
                    self.expect(TokenType.COMMA)
                    right = self.parse_operand()
                    return BinaryOp(f"%{result}", op, left, right)
                # Check for tensor.X pattern
                if op.startswith("tensor."):
                    if self.current().type == TokenType.LPAREN:
                        self.advance()
                        args = []
                        while self.current().type != TokenType.RPAREN:
                            self.skip_newlines()
                            # Check for keyword argument
                            if self.current().type == TokenType.IDENTIFIER:
                                saved_pos = self.pos
                                self.advance()
                                if self.current().type == TokenType.EQUALS:
                                    self.advance()
                                    self.parse_operand()
                                    if self.current().type == TokenType.COMMA:
                                        self.advance()
                                    continue
                                else:
                                    self.pos = saved_pos
                            args.append(self.parse_operand())
                            if self.current().type == TokenType.COMMA:
                                self.advance()
                        self.expect(TokenType.RPAREN)
                    else:
                        left = self.parse_operand()
                        args = [left]
                        while self.current().type == TokenType.COMMA or (self.current().type == TokenType.IDENTIFIER and self._peek_equals()):
                            if self.current().type == TokenType.COMMA:
                                self.advance()
                            # Check for keyword argument
                            if self.current().type == TokenType.IDENTIFIER:
                                saved_pos = self.pos
                                self.advance()
                                if self.current().type == TokenType.EQUALS:
                                    self.advance()
                                    self.parse_operand()
                                    continue
                                else:
                                    self.pos = saved_pos
                            args.append(self.parse_operand())
                    return TensorOp(f"%{result}", op[7:], args)
                # Check for attn.X pattern
                if op.startswith("attn."):
                    left = self.parse_operand()
                    args = [left]
                    while self.current().type == TokenType.COMMA or (self.current().type == TokenType.IDENTIFIER and self._peek_equals()):
                        if self.current().type == TokenType.COMMA:
                            self.advance()
                            self.skip_newlines()
                        # Check for keyword argument: name=value
                        if self.current().type == TokenType.IDENTIFIER:
                            saved_pos = self.pos
                            self.advance()
                            if self.current().type == TokenType.EQUALS:
                                self.advance()
                                self.parse_operand()
                                continue
                            else:
                                self.pos = saved_pos

                        args.append(self.parse_operand())
                    return TensorOp(f"%{result}", op, args)
                # Check for act.X pattern
                if op.startswith("act."):
                    operand = self.parse_operand()
                    args = [operand]
                    while self.current().type == TokenType.COMMA:
                        self.advance()
                        # Check for keyword argument: name=value
                        if self.current().type == TokenType.IDENTIFIER:
                            saved_pos = self.pos
                            self.advance()
                            if self.current().type == TokenType.EQUALS:
                                self.advance()
                                self.parse_operand()
                                continue
                            else:
                                self.pos = saved_pos

                        args.append(self.parse_operand())
                    return TensorOp(f"%{result}", op, args)
                # Check for norm.X pattern
                if op.startswith("norm."):
                    operand = self.parse_operand()
                    args = [operand]
                    while self.current().type == TokenType.COMMA or (self.current().type == TokenType.IDENTIFIER and self._peek_equals()):
                        if self.current().type == TokenType.COMMA:
                            self.advance()
                            self.skip_newlines()
                        # Check for keyword argument: name=value
                        if self.current().type == TokenType.IDENTIFIER:
                            saved_pos = self.pos
                            self.advance()
                            if self.current().type == TokenType.EQUALS:
                                self.advance()
                                self.parse_operand()
                                continue
                            else:
                                self.pos = saved_pos

                        args.append(self.parse_operand())
                    return TensorOp(f"%{result}", op, args)
                # Generic catch-all: any remaining dotted operation
                if "." in op:
                    operand = self.parse_operand()
                    args = [operand]
                    while self.current().type == TokenType.COMMA or (self.current().type == TokenType.IDENTIFIER and self._peek_equals()):
                        if self.current().type == TokenType.COMMA:
                            self.advance()
                            self.skip_newlines()
                        # Check for keyword argument: name=value
                        if self.current().type == TokenType.IDENTIFIER:
                            saved_pos = self.pos
                            self.advance()
                            if self.current().type == TokenType.EQUALS:
                                self.advance()
                                self.parse_operand()
                                continue
                            else:
                                self.pos = saved_pos

                        args.append(self.parse_operand())
                    return TensorOp(f"%{result}", op, args)
                # Validate that op is a known binary operation
                valid_binops = {"add", "sub", "mul", "div", "mod", "and", "or", "xor",
                               "shl", "shr", "icmp.eq", "icmp.ne", "icmp.lt", "icmp.gt",
                               "icmp.le", "icmp.ge", "fadd", "fsub", "fmul", "fdiv"}
                if op not in valid_binops and not op.startswith(("icmp.", "tensor.", "attn.", "act.", "norm.")):
                    if self.current().type in (TokenType.PERCENT, TokenType.IDENTIFIER, TokenType.INTEGER, TokenType.LBRACKET):
                        left = self.parse_operand()
                        args = [left]
                        while self.current().type == TokenType.COMMA or (self.current().type == TokenType.IDENTIFIER and self._peek_equals()):
                            if self.current().type == TokenType.COMMA:
                                self.advance()
                                self.skip_newlines()
                            # Check for keyword argument: name=value
                            if self.current().type == TokenType.IDENTIFIER:
                                saved_pos = self.pos
                                self.advance()
                                if self.current().type == TokenType.EQUALS:
                                    self.advance()
                                    self.parse_operand()
                                    continue
                                else:
                                    self.pos = saved_pos

                            args.append(self.parse_operand())
                        return TensorOp(f"%{result}", op, args)
                    self.error(f"Unknown operation: {op}")
                left = self.parse_operand()
                self.expect(TokenType.COMMA)
                right = self.parse_operand()
                return BinaryOp(f"%{result}", op, left, right)
            if next_token.type == TokenType.CALL:
                self.advance()
                # Handle @function_name syntax
                if self.current().type == TokenType.AT:
                    self.advance()
                func = self.expect(TokenType.IDENTIFIER).value
                self.expect(TokenType.LPAREN)
                args = []
                while self.current().type != TokenType.RPAREN:
                    # Handle keyword arguments: name=value
                    if self.current().type == TokenType.IDENTIFIER and self.peek(1).type == TokenType.EQUALS:
                        kwarg_name = self.advance().value
                        self.advance()  # consume =
                        kwarg_val = self.parse_operand()
                        args.append(Operand(f"{kwarg_name}={kwarg_val.name}"))
                    else:
                        args.append(self.parse_operand())
                    if self.current().type == TokenType.COMMA:
                        self.advance()
                self.expect(TokenType.RPAREN)
                return CallOp(f"%{result}", func, args)
            if next_token.type == TokenType.ALLOC:
                self.advance()
                # Handle alloc i32 (type-based) or alloc 4 (size-based)
                if self.current().type == TokenType.INTEGER:
                    size = int(self.current().value)
                    self.advance()
                    return AllocOp(f"%{result}", size)
                else:
                    # Type-based allocation - get the type and use its size
                    type_token = self.current()
                    if type_token.type in (TokenType.I8, TokenType.I16, TokenType.I32, TokenType.I64,
                                           TokenType.F16, TokenType.F32, TokenType.F64, TokenType.BOOL):
                        self.advance()
                        # Map type to size (in bytes)
                        type_sizes = {
                            TokenType.I8: 1, TokenType.I16: 2, TokenType.I32: 4, TokenType.I64: 8,
                            TokenType.F16: 2, TokenType.F32: 4, TokenType.F64: 8, TokenType.BOOL: 1
                        }
                        size = type_sizes.get(type_token.type, 4)
                        return AllocOp(f"%{result}", size)
                    # Allow tensor type alloc (dynamic size, use 0 as placeholder)
                    if type_token.type == TokenType.TENSOR:
                        # parse_type handles TENSOR token itself (including advance)
                        self.parse_type()
                        return AllocOp(f"%{result}", 0)  # Dynamic tensor allocation
                    # Allow STRING type alloc
                    if type_token.type == TokenType.STRING:
                        self.advance()
                        return AllocOp(f"%{result}", 8)  # Pointer size
                    self.error(f"Expected type or integer for alloc, got {type_token.type.name}")
            if next_token.type == TokenType.TENSOR:
                self.advance()
                self.expect(TokenType.DOT)
                op_name = self.expect(TokenType.IDENTIFIER).value
                self.expect(TokenType.LPAREN)
                args = []
                while self.current().type != TokenType.RPAREN:
                    args.append(self.parse_operand())
                    if self.current().type == TokenType.COMMA:
                        self.advance()
                self.expect(TokenType.RPAREN)
                return TensorOp(f"%{result}", op_name, args)
            if next_token.type == TokenType.SIMD:
                self.advance()
                self.expect(TokenType.DOT)
                op_name = self.expect(TokenType.IDENTIFIER).value
                self.expect(TokenType.LPAREN)
                args = []
                while self.current().type != TokenType.RPAREN:
                    args.append(self.parse_operand())
                    if self.current().type == TokenType.COMMA:
                        self.advance()
                self.expect(TokenType.RPAREN)
                return SIMDOp(f"%{result}", op_name, args)
            if next_token.type == TokenType.LOAD:
                self.advance()
                ptr = self.parse_operand()
                return LoadOp(f"%{result}", ptr.name)
            if next_token.type == TokenType.STORE:
                self.advance()
                ptr = self.parse_operand()
                self.expect(TokenType.COMMA)
                value = self.parse_operand()
                return StoreOp(ptr, value)
            self.error(f"Unknown operation: {next_token.type.name}")
        self.error(f"Unexpected token: {token.type.name}")

    def parse_block(self) -> Block:
        token = self.current()
        if token.type == TokenType.IDENTIFIER or token.type == TokenType.ENTRY:
            label = self.advance().value
        else:
            self.error(f"Expected block label, got {token.type.name}")
        self.expect(TokenType.COLON)
        self.skip_newlines()
        instructions: list[Instruction] = []
        while True:
            if self.current().type in (TokenType.EOF, TokenType.RBRACE):
                break
            if (
                self.current().type == TokenType.IDENTIFIER
                or self.current().type == TokenType.ENTRY
            ) and self.peek(1).type == TokenType.COLON:
                break
            if self.current().type == TokenType.NEWLINE:
                self.advance()
                continue
            instructions.append(self.parse_instruction())
        return Block(label, instructions)

    def parse_function(self) -> Function:
        self.skip_newlines()
        self.expect(TokenType.DEFINE)
        if self.current().type == TokenType.AT:
            self.advance()
        name = self.expect(TokenType.IDENTIFIER).value
        self.expect(TokenType.LPAREN)
        self.skip_newlines()  # Skip newlines for multi-line function signatures
        params: list[tuple[str, Type]] = []
        while self.current().type != TokenType.RPAREN:
            self.skip_newlines()  # Skip newlines at start of each param
            # Check if this is actually the closing paren (after skipping newlines)
            if self.current().type == TokenType.RPAREN:
                break
            # Support both syntaxes:
            # - Legacy: i32 %name (type followed by register)
            # - Current: %name: i32 (register with type annotation)
            if self.current().type == TokenType.PERCENT:
                # Current syntax: %name: type
                self.advance()
                param_name = self.expect(TokenType.IDENTIFIER).value
                self.expect(TokenType.COLON)
                param_type = self.parse_type()
            else:
                # Legacy syntax: type %name
                param_type = self.parse_type()
                self.skip_newlines()  # Skip newlines between type and register
                self.expect(TokenType.PERCENT)
                param_name = self.expect(TokenType.IDENTIFIER).value
            params.append((f"%{param_name}", param_type))
            if self.current().type == TokenType.COMMA:
                self.advance()
                self.skip_newlines()  # Skip newlines after comma
        self.expect(TokenType.RPAREN)
        self.skip_newlines()
        self.expect(TokenType.ARROW)
        # Handle tuple return types: (type1, type2, ...) - use first type as primary
        if self.current().type == TokenType.LPAREN:
            self.advance()  # consume (
            return_type = self.parse_type()
            # Skip remaining tuple types
            while self.current().type == TokenType.COMMA:
                self.advance()
                self.parse_type()  # parse and discard
            if self.current().type == TokenType.RPAREN:
                self.advance()  # consume )
        else:
            return_type = self.parse_type()
        self.skip_newlines()
        self.expect(TokenType.LBRACE)
        self.skip_newlines()
        blocks: list[Block] = []
        while self.current().type != TokenType.RBRACE:
            blocks.append(self.parse_block())
            self.skip_newlines()
        self.expect(TokenType.RBRACE)
        return Function(name, params, return_type, blocks)

    def parse_module(self) -> Module:
        functions: list[Function] = []
        self.skip_newlines()
        while self.current().type != TokenType.EOF:
            if self.current().type == TokenType.DEFINE:
                functions.append(self.parse_function())
            else:
                self.advance()
            self.skip_newlines()
        return Module(functions)

    def parse(self, source: str | None = None) -> Module:
        """
        Convenience method to parse NIR source code.

        Args:
            source: NIR source code string. If provided, re-tokenizes and parses.
                   If None, parses the tokens already provided in constructor.

        Returns:
            Module AST
        """
        if source is not None:
            lexer = NIRLexer(source)
            self.tokens = lexer.tokenize()
            self.pos = 0
        return self.parse_module()


def parse_nir(source: str) -> Module:
    lexer = NIRLexer(source)
    tokens = lexer.tokenize()
    parser = NIRParser(tokens)
    return parser.parse_module()


def tokenize_nir(source: str) -> list[Token]:
    lexer = NIRLexer(source)
    return lexer.tokenize()
