# -*- coding: utf-8 -*-
"""
NIR Lexer - Tokenizes NIR source code

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from typing import Optional
from collections.abc import Iterator
from .tokens import Token, TokenType, KEYWORDS


class LexerError(Exception):
    """Raised when lexer encounters an error"""

    def __init__(self, message: str, line: int, column: int):
        self.message = message
        self.line = line
        self.column = column
        super().__init__(f"Lexer error at L{line}:C{column}: {message}")


class NIRLexer:
    """
    Lexer for NIR (Noodle Intermediate Representation).

    Usage:
        lexer = NIRLexer(source_code)
        tokens = lexer.tokenize()

        # Or iterate
        for token in lexer:
            print(token)
    """

    def __init__(self, source: str):
        self.source = source
        self.pos = 0
        self.line = 1
        self.column = 1
        self.tokens: list[Token] = []

    def tokenize(self) -> list[Token]:
        """Tokenize the entire source and return list of tokens"""
        self.tokens = []
        self.pos = 0
        self.line = 1
        self.column = 1

        while not self._is_at_end():
            token = self._next_token()
            if token:
                self.tokens.append(token)

        # Add EOF token
        self.tokens.append(Token(type=TokenType.EOF, value="", line=self.line, column=self.column))

        return self.tokens

    def __iter__(self) -> Iterator[Token]:
        """Allow iteration over tokens"""
        if not self.tokens:
            self.tokenize()
        return iter(self.tokens)

    # =====================
    # Private helper methods
    # =====================

    def _is_at_end(self) -> bool:
        return self.pos >= len(self.source)

    def _peek(self, offset: int = 0) -> str:
        """Look ahead offset characters without consuming"""
        pos = self.pos + offset
        if pos >= len(self.source):
            return "\0"
        return self.source[pos]

    def _advance(self) -> str:
        """Consume and return current character"""
        char = self._peek()
        self.pos += 1
        if char == "\n":
            self.line += 1
            self.column = 1
        else:
            self.column += 1
        return char

    def _match(self, expected: str) -> bool:
        """Conditionally consume if matches"""
        if self._is_at_end() or self._peek() != expected:
            return False
        self._advance()
        return True

    def _skip_whitespace(self):
        """Skip spaces and tabs (not newlines)"""
        while self._peek() in " \t\r":
            self._advance()

    def _skip_line(self):
        """Skip until end of line (for comments)"""
        while not self._is_at_end() and self._peek() != "\n":
            self._advance()

    def _make_token(
        self, token_type: TokenType, value: str, literal_value: Optional[object] = None
    ) -> Token:
        """Create a token at current position"""
        return Token(
            type=token_type,
            value=value,
            line=self.line,
            column=self.column - len(value),
            literal_value=literal_value,
        )

    # =====================
    # Tokenization methods
    # =====================

    def _next_token(self) -> Optional[Token]:
        """Get next token, skipping whitespace"""
        self._skip_whitespace()

        if self._is_at_end():
            return None

        start_line = self.line
        start_col = self.column
        char = self._peek()

        # Comments
        if char == ";":
            self._skip_line()
            return None  # Skip comments entirely

        # Newlines
        if char == "\n":
            self._advance()
            return Token(TokenType.NEWLINE, "\n", start_line, start_col)

        # Symbols
        if char == "%":
            self._advance()
            return Token(TokenType.PERCENT, "%", start_line, start_col)
        if char == "@":
            self._advance()
            return Token(TokenType.AT, "@", start_line, start_col)
        if char == ",":
            self._advance()
            return Token(TokenType.COMMA, ",", start_line, start_col)
        if char == ":":
            self._advance()
            return Token(TokenType.COLON, ":", start_line, start_col)
        if char == "(":
            self._advance()
            return Token(TokenType.LPAREN, "(", start_line, start_col)
        if char == ")":
            self._advance()
            return Token(TokenType.RPAREN, ")", start_line, start_col)
        if char == "[":
            self._advance()
            return Token(TokenType.LBRACKET, "[", start_line, start_col)
        if char == "]":
            self._advance()
            return Token(TokenType.RBRACKET, "]", start_line, start_col)
        if char == "{":
            self._advance()
            return Token(TokenType.LBRACE, "{", start_line, start_col)
        if char == "}":
            self._advance()
            return Token(TokenType.RBRACE, "}", start_line, start_col)
        if char == "=":
            self._advance()
            return Token(TokenType.EQUALS, "=", start_line, start_col)
        if char == "<":
            self._advance()
            return Token(TokenType.LT, "<", start_line, start_col)
        if char == ">":
            self._advance()
            return Token(TokenType.GT, ">", start_line, start_col)

        # Arithmetic operators (can be identifiers in some contexts)
        if char in ["*", "+", "/", "&", "^"]:
            self._advance()
            return Token(TokenType.IDENTIFIER, char, start_line, start_col)

        # Arrow ->
        if char == "-" and self._peek(1) == ">":
            self._advance()
            self._advance()
            return Token(TokenType.ARROW, "->", start_line, start_col)

        # Numbers
        if char.isdigit() or (char == "-" and self._peek(1).isdigit()):
            return self._number()

        # Strings
        if char == '"':
            return self._string()

        # Identifiers and keywords
        if char.isalpha() or char == "_" or char == ".":
            return self._identifier()

        # Question mark for dynamic tensor dimensions
        if char == "?":
            self._advance()
            return Token(TokenType.IDENTIFIER, "?", start_line, start_col)

        # Unknown character
        raise LexerError(f"Unexpected character: {char!r}", start_line, start_col)

    def _number(self) -> Token:
        """Parse integer or float literal"""
        start_line = self.line
        start_col = self.column

        # Handle negative sign
        is_negative = False
        if self._peek() == "-":
            is_negative = True
            self._advance()

        num_str = ""

        # Integer part
        while self._peek().isdigit():
            num_str += self._advance()

        # Check for float
        if self._peek() == "." and self._peek(1).isdigit():
            num_str += self._advance()  # consume '.'
            while self._peek().isdigit():
                num_str += self._advance()

            value = float(num_str)
            if is_negative:
                value = -value
            return Token(TokenType.FLOAT, num_str, start_line, start_col, value)

        # Integer
        value = int(num_str)
        if is_negative:
            value = -value
        return Token(TokenType.INTEGER, num_str, start_line, start_col, value)

    def _string(self) -> Token:
        """Parse string literal"""
        start_line = self.line
        start_col = self.column

        self._advance()  # consume opening quote
        value = ""

        while not self._is_at_end() and self._peek() != '"':
            if self._peek() == "\n":
                raise LexerError("Unterminated string", start_line, start_col)
            if self._peek() == "\\":
                self._advance()  # consume backslash
                escape_char = self._advance()
                if escape_char == "n":
                    value += "\n"
                elif escape_char == "t":
                    value += "\t"
                elif escape_char == '"':
                    value += '"'
                elif escape_char == "\\":
                    value += "\\"
                else:
                    raise LexerError(
                        f"Unknown escape sequence: \\{escape_char}", start_line, start_col
                    )
            else:
                value += self._advance()

        if self._is_at_end():
            raise LexerError("Unterminated string", start_line, start_col)

        self._advance()  # consume closing quote
        return Token(TokenType.STRING, f'"{value}"', start_line, start_col, value)

    def _identifier(self) -> Token:
        """Parse identifier or keyword"""
        start_line = self.line
        start_col = self.column

        # Collect identifier chars (including dots for compound keywords like tensor.matmul)
        value = ""
        while not self._is_at_end():
            char = self._peek()
            if char.isalnum() or char in "_.":
                value += self._advance()
            else:
                break

        # Check for keywords (including compound ones)
        token_type = KEYWORDS.get(value)
        if token_type:
            return Token(token_type, value, start_line, start_col)

        # Regular identifier
        return Token(TokenType.IDENTIFIER, value, start_line, start_col)


def tokenize(source: str) -> list[Token]:
    """Convenience function to tokenize NIR source"""
    lexer = NIRLexer(source)
    return lexer.tokenize()
