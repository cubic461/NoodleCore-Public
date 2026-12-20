#!/usr/bin/env python3
"""
Noodle Lang::Lexer - lexer.py
Copyright Â© 2025 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Unauthorized copying, distribution, or modification is prohibited.
"""

"""
Noodle Language Lexer

This module implements lexical analysis for the Noodle programming language,
converting source code into a stream of tokens.

Features:
- Complete token set for Noodle language
- Source location tracking
- Error reporting with line/column information
- Support for comments and whitespace
- String literals with escape sequences
- Number literals (integers and floats)
"""

from dataclasses import dataclass
from enum import Enum
from typing import List, Optional

# Import enhanced error system
from .errors import (
    SourceLocation,
    LexerError,
    ErrorCode,
    ErrorReporter,
    unexpected_character_error,
    unterminated_string_error,
    build_source_context,
    ErrorSuggestion
)

# Import CompilationPhase from compiler module
try:
    from .compiler import CompilationPhase
except ImportError:
    # Fallback: define a simple enum if compiler module is not available
    class CompilationPhase(Enum):
        LEXING = "lexing"
        PARSING = "parsing"
        SEMANTIC_ANALYSIS = "semantic_analysis"
        OPTIMIZATION = "optimization"
        CODE_GENERATION = "code_generation"


class TokenType(Enum):
    """Token types for Noodle language"""

    # Keywords
    LET = "LET"
    DEF = "DEF"
    FN = "FN"
    RETURN = "RETURN"
    IF = "IF"
    ELIF = "ELIF"
    ELSE = "ELSE"
    FOR = "FOR"
    IN = "IN"
    WHILE = "WHILE"
    BREAK = "BREAK"
    CONTINUE = "CONTINUE"
    RAISE = "RAISE"
    TRY = "TRY"
    CATCH = "CATCH"
    IMPORT = "IMPORT"
    FROM = "FROM"
    AS = "AS"
    CLASS = "CLASS"
    STRUCT = "STRUCT"
    INTERFACE = "INTERFACE"
    IMPLEMENTS = "IMPLEMENTS"
    TRAIT = "TRAIT"
    DYN = "DYN"
    IMPL = "IMPL"
    EXTENDS = "EXTENDS"
    TYPE = "TYPE"
    ENUM = "ENUM"
    MATCH = "MATCH"
    CASE = "CASE"
    DEFAULT = "DEFAULT"
    ASYNC = "ASYNC"
    AWAIT = "AWAIT"
    YIELD = "YIELD"
    TRUE = "TRUE"
    FALSE = "FALSE"
    NONE = "NONE"
    MUT = "MUT"  # Mutable variable keyword
    EXTERN = "EXTERN"  # FFI keyword
    CONST = "CONST"    # Constant declaration
    TENSOR = "TENSOR"  # Tensor keyword for AI/ML
    MATMUL = "MATMUL"  # Matrix multiply @ operator
    MODEL = "MODEL"    # AI model keyword
    INFER = "INFER"    # Inference keyword
    TRAIN = "TRAIN"    # Training keyword
    FOREIGN = "FOREIGN"  # Multi-language support keyword
    LOOP = "LOOP"  # Infinite loop keyword
    PUB = "PUB"  # internal-ref: public visibility modifier
    PRIV = "PRIV"  # internal-ref: private struct-field modifier

    # Literals
    IDENTIFIER = "IDENTIFIER"
    NUMBER = "NUMBER"
    STRING = "STRING"

    # Operators
    PLUS = "PLUS"
    MINUS = "MINUS"
    MULTIPLY = "MULTIPLY"
    POWER = "POWER"  # internal-ref: '**' exponentiation (was: geen token → * + deref)
    DIVIDE = "DIVIDE"
    MODULO = "MODULO"
    ASSIGN = "ASSIGN"
    EQ = "EQ"
    NE = "NE"
    LT = "LT"
    GT = "GT"
    LE = "LE"
    GE = "GE"
    AND = "AND"
    OR = "OR"
    NOT = "NOT"
    AMPERSAND = "AMPERSAND"  # & for address-of operator / bitwise AND
    CARET = "CARET"  # ^ for pointer types (Rust-style) / bitwise XOR
    PIPE = "PIPE"  # | for bitwise OR / pattern matching
    TILDE = "TILDE"  # ~ for bitwise NOT / destructor
    LSHIFT = "LSHIFT"  # << for left shift
    RSHIFT = "RSHIFT"  # >> for right shift
    DOLLAR = "DOLLAR"  # $ for special variables
    CAST = "CAST"  # as keyword for type casting
    NULL_COALESCE = "NULL_COALESCE"  # ?? for null coalescing
    OPTIONAL = "OPTIONAL"  # ? for optional types

    # Delimiters
    LPAREN = "LPAREN"
    RPAREN = "RPAREN"
    LBRACE = "LBRACE"
    RBRACE = "RBRACE"
    LBRACKET = "LBRACKET"
    RBRACKET = "RBRACKET"
    COMMA = "COMMA"
    DOT = "DOT"
    COLON = "COLON"
    SEMICOLON = "SEMICOLON"
    WALRUS = "WALRUS"  # := operator for variable declaration with assignment
    ARROW = "ARROW"
    FAT_ARROW = "FAT_ARROW"  # => for arrow function bodies
    DOUBLE_COLON = "DOUBLE_COLON"
    DOTDOTDOT = "DOTDOTDOT"  # ... for variadic functions
    DOTDOT = "DOTDOT"  # .. for range expressions

    # Special
    NEWLINE = "NEWLINE"
    INDENT = "INDENT"
    DEDENT = "DEDENT"
    EOF = "EOF"
    UNKNOWN = "UNKNOWN"


@dataclass
class SourceLocation:
    """Source code location information"""
    file: str
    line: int
    column: int
    offset: int

    def __str__(self) -> str:
        return f"{self.file}:{self.line}:{self.column}"


@dataclass
class Token:
    """Token representing a lexical unit"""
    type: TokenType
    value: str
    location: SourceLocation

    def __str__(self) -> str:
        return f"Token({self.type.value}, '{self.value}', {self.location})"

    def __repr__(self) -> str:
        return self.__str__()


class CompilationError(Exception):
    """Compilation error with location and message - Legacy compatibility wrapper"""
    
    def __init__(self, location: SourceLocation, message: str, severity: str = "error"):
        self.location = location
        self.message = message
        self.severity = severity
        # Create a NoodleError internally for consistency
        self._noodle_error = LexerError(
            error_code=ErrorCode.INVALID_SYNTAX,
            message=message,
            location=location,
            severity=severity
        )
        super().__init__(f"{location.file}:{location.line}:{location.column}: {severity}: {message}")


class NoodleLexer:
    """Lexical analyzer for Noodle language"""

    # Keyword to token type mapping
    KEYWORDS = {
        'let': TokenType.LET,
        'var': TokenType.LET,  # Alias for let (mutable-looking syntax)
        'laat': TokenType.LET,  # Dutch alias for let
        'def': TokenType.DEF,
        'fn': TokenType.FN,  # Shorter alias for def
        'function': TokenType.DEF,  # Alias for def
        'return': TokenType.RETURN,
        'if': TokenType.IF,
        'elif': TokenType.ELIF,
        'else': TokenType.ELSE,
        'for': TokenType.FOR,
        'in': TokenType.IN,
        'while': TokenType.WHILE,
        'break': TokenType.BREAK,
        'continue': TokenType.CONTINUE,
        'raise': TokenType.RAISE,
        'try': TokenType.TRY,
        'catch': TokenType.CATCH,
        'import': TokenType.IMPORT,
        'from': TokenType.FROM,
        'as': TokenType.AS,
        'class': TokenType.CLASS,
        'struct': TokenType.STRUCT,
        'interface': TokenType.INTERFACE,
        'implements': TokenType.IMPLEMENTS,
        'trait': TokenType.TRAIT,
        'dyn': TokenType.DYN,
        'impl': TokenType.IMPL,
        'extends': TokenType.EXTENDS,
        'type': TokenType.TYPE,
        'enum': TokenType.ENUM,
        'match': TokenType.MATCH,
        'case': TokenType.CASE,
        'default': TokenType.DEFAULT,
        'async': TokenType.ASYNC,
        'await': TokenType.AWAIT,
        'yield': TokenType.YIELD,
        'true': TokenType.TRUE,
        'tensor': TokenType.IDENTIFIER,  # Not a reserved keyword - allowed as variable name
        'matmul': TokenType.MATMUL,
        'model': TokenType.MODEL,
        'infer': TokenType.INFER,
        'train': TokenType.TRAIN,
        'false': TokenType.FALSE,
        'none': TokenType.NONE,
        'null': TokenType.NONE,  # Alias for none
        'const': TokenType.CONST,  # Constant declaration
        'and': TokenType.AND,    # Boolean AND
        'or': TokenType.OR,      # Boolean OR
        'not': TokenType.NOT,    # Boolean NOT
        'mut': TokenType.MUT,  # Mutable variable keyword
        'extern': TokenType.EXTERN,  # FFI keyword
        'model': TokenType.MODEL,    # AI model keyword
        'infer': TokenType.INFER,    # AI inference keyword
        'train': TokenType.TRAIN,    # AI training keyword
        'foreign': TokenType.FOREIGN,  # Multi-language support keyword
        'loop': TokenType.LOOP,  # Infinite loop
        'pub': TokenType.PUB,  # internal-ref: public visibility modifier
        'priv': TokenType.PRIV,  # internal-ref: private struct-field modifier
        'python': TokenType.IDENTIFIER,  # Language identifiers
        'js': TokenType.IDENTIFIER,
        'javascript': TokenType.IDENTIFIER,
        'typescript': TokenType.IDENTIFIER,
        'rust': TokenType.IDENTIFIER,
        'go': TokenType.IDENTIFIER,
        'c': TokenType.IDENTIFIER,
        'cpp': TokenType.IDENTIFIER,
    }

    # Single-character tokens
    SINGLE_CHAR_TOKENS = {
        '+': TokenType.PLUS,
        '-': TokenType.MINUS,
        '*': TokenType.MULTIPLY,
        '/': TokenType.DIVIDE,
        '%': TokenType.MODULO,
        '=': TokenType.ASSIGN,
        '<': TokenType.LT,
        '>': TokenType.GT,
        '!': TokenType.NOT,
        '(': TokenType.LPAREN,
        ')': TokenType.RPAREN,
        '{': TokenType.LBRACE,
        '}': TokenType.RBRACE,
        '[': TokenType.LBRACKET,
        ']': TokenType.RBRACKET,
        ',': TokenType.COMMA,
        '.': TokenType.DOT,
        ':': TokenType.COLON,
        ';': TokenType.SEMICOLON,
        '&': TokenType.AMPERSAND,  # Address-of operator
        '^': TokenType.CARET,  # Pointer type prefix (Rust-style)
        '|': TokenType.PIPE,  # Bitwise OR / pattern matching
        '~': TokenType.TILDE,  # Bitwise NOT / destructor
        '$': TokenType.DOLLAR,  # Special variables
        '?': TokenType.OPTIONAL,  # Optional type prefix (?T)
        '@': TokenType.MATMUL,  # Matrix multiply / decorator
    }

    # Multi-character operators
    MULTI_CHAR_OPERATORS = {
        ':=': TokenType.WALRUS,  # Variable declaration with assignment
        '==': TokenType.EQ,
        '!=': TokenType.NE,
        '<=': TokenType.LE,
        '>=': TokenType.GE,
        '&&': TokenType.AND,
        '||': TokenType.OR,
        '<<': TokenType.LSHIFT,  # Left shift
        '>>': TokenType.RSHIFT,  # Right shift
        '->': TokenType.ARROW,
        '=>': TokenType.FAT_ARROW,  # Arrow function bodies: fn add(a, b) => a + b
        '::': TokenType.DOUBLE_COLON,
        '//': TokenType.DIVIDE,
        # internal-ref: '**' moest vóór '*' gematcht worden (langste eerst) —
        # anders lexet de lexer `x ** 0.5` als `x * (*0.5)` en wordt de
        # tweede '*' een deref: ** degradeerde stil tot vermenigvuldiging.
        '**': TokenType.POWER,
        '...': TokenType.DOTDOTDOT,  # Variadic functions
        '..': TokenType.DOTDOT,  # Range operator
        '??': TokenType.NULL_COALESCE,  # Null coalescing operator
    }

    def __init__(self, source: str, filename: str = "<input>"):
        # Strip UTF-8 BOM if present
        if source and source[0] == '\ufeff':
            source = source[1:]
        self.source = source
        self.filename = filename
        self.position = 0
        self.line = 1
        self.column = 1
        self.tokens = []
        self.errors = []
        # Enhanced error reporter
        self.error_reporter = ErrorReporter()

    def error(self, message: str, position: int = None, error_code: ErrorCode = None):
        """Record a lexing error with enhanced error reporting"""
        if position is None:
            position = self.position

        line_num, col_num = self._get_line_column(position)
        location = SourceLocation(self.filename, line_num, col_num, position)
        
        # Create enhanced error
        error = LexerError(
            error_code=error_code or ErrorCode.UNEXPECTED_CHARACTER,
            message=message,
            location=location,
            severity="error",
            source_lines=build_source_context(self.source, location) if self.source else []
        )
        
        self.errors.append(error)
        self.error_reporter.add_error(error)

    def warning(self, message: str, position: int = None):
        """Record a lexing warning"""
        if position is None:
            position = self.position

        line_num, col_num = self._get_line_column(position)
        location = SourceLocation(self.filename, line_num, col_num, position)
        
        # Create warning (still using LexerError but with severity="warning")
        error = LexerError(
            error_code=ErrorCode.UNEXPECTED_CHARACTER,
            message=message,
            location=location,
            severity="warning",
            source_lines=build_source_context(self.source, location) if self.source else []
        )
        
        self.errors.append(error)

    def _get_line_column(self, position: int) -> tuple[int, int]:
        """Get line and column for a position in the source - OPTIMIZED with binary search"""
        # Build line start cache if not exists
        if not hasattr(self, '_line_cache') or self._line_cache_source != self.source:
            self._line_cache = [0]  # Line 1 starts at position 0
            self._line_cache_source = self.source
            for i, ch in enumerate(self.source):
                if ch == '\n':
                    self._line_cache.append(i + 1)
        
        # Binary search for line number (O(log n) instead of O(n))
        import bisect
        line = bisect.bisect_right(self._line_cache, position)
        
        # Column is position minus line start
        line_start = self._line_cache[line - 1] if line > 0 else 0
        column = position - line_start + 1
        
        return line, column

    def _current_char(self) -> str:
        """Get current character"""
        if self.position >= len(self.source):
            return '\0'
        return self.source[self.position]

    def _peek_char(self, offset: int = 1) -> str:
        """Peek at character at offset"""
        pos = self.position + offset
        if pos >= len(self.source):
            return '\0'
        return self.source[pos]

    def _peek_string(self, length: int) -> str:
        """Peek at a string of given length"""
        end = self.position + length
        if end > len(self.source):
            return self.source[self.position:]
        return self.source[self.position:end]

    def _skip_whitespace(self):
        """Skip whitespace characters"""
        while self._current_char() in ' \t\r':
            self.position += 1
            self.column += 1

    def _skip_comment(self):
        """Skip comment - supports //, #, and /* */ style"""
        # Check for /* */ block comments
        if self._current_char() == '/' and self._peek_char() == '*':
            self.position += 2
            self.column += 2
            while self.position < len(self.source):
                if self._current_char() == '*' and self._peek_char() == '/':
                    self.position += 2
                    self.column += 2
                    return True
                if self._current_char() == '\n':
                    self.line += 1
                    self.column = 1
                else:
                    self.column += 1
                self.position += 1
            # Unterminated block comment - skip to end
            return True
        # Check for // style comments (V3 syntax)
        if self._current_char() == '/' and self._peek_char() == '/':
            while self._current_char() not in '\n\0':
                self.position += 1
            return True
        # Check for # style comments (legacy)
        if self._current_char() == '#':
            while self._current_char() not in '\n\0':
                self.position += 1
            return True
        return False

    def _read_identifier(self) -> str:
        """Read an identifier"""
        start = self.position
        while (self._current_char().isalnum() or self._current_char() == '_'):
            self.position += 1
            self.column += 1

        return self.source[start:self.position]

    def _read_number(self) -> str:
        """Read a number literal (decimal, float, hex, binary, octal)"""
        start = self.position

        # Hex/Binary/Octal prefix: 0x, 0X, 0b, 0B, 0o, 0O
        if (self._current_char() == '0' and self.position + 1 < len(self.source)):
            next_char = self.source[self.position + 1]
            if next_char in 'xX':
                # Hex literal: 0xDEADBEEF
                self.position += 2  # skip 0x
                self.column += 2
                while self._current_char() in '0123456789abcdefABCDEF_':
                    self.position += 1
                    self.column += 1
                return self.source[start:self.position]
            elif next_char in 'bB':
                # Binary literal: 0b1010
                self.position += 2  # skip 0b
                self.column += 2
                while self._current_char() in '01_':
                    self.position += 1
                    self.column += 1
                return self.source[start:self.position]
            elif next_char in 'oO':
                # Octal literal: 0o777
                self.position += 2  # skip 0o
                self.column += 2
                while self._current_char() in '01234567_':
                    self.position += 1
                    self.column += 1
                return self.source[start:self.position]

        # Integer part (decimal)
        while self._current_char().isdigit():
            self.position += 1
            self.column += 1

        # Fractional part
        if self._current_char() == '.' and self._peek_char().isdigit():
            self.position += 1
            self.column += 1
            while self._current_char().isdigit():
                self.position += 1
                self.column += 1

        # Exponent part
        if self._current_char() in 'eE':
            self.position += 1
            self.column += 1
            if self._current_char() in '+-':
                self.position += 1
                self.column += 1
            while self._current_char().isdigit():
                self.position += 1
                self.column += 1

        return self.source[start:self.position]

    def _read_string(self, quote_char: str) -> str:
        """Read a string literal with enhanced error reporting"""
        start = self.position
        start_line, start_col = self._get_line_column(start)
        self.position += 1  # Skip opening quote
        self.column += 1

        value = ""
        while self._current_char() != quote_char and self._current_char() != '\0':
            if self._current_char() == '\\':
                # Escape sequence
                self.position += 1
                self.column += 1
                if self._current_char() == '\0':
                    # Create detailed unterminated string error
                    location = SourceLocation(self.filename, start_line, start_col, start)
                    error = LexerError(
                        error_code=ErrorCode.UNTERMINATED_STRING,
                        message="Unterminated string literal",
                        location=location,
                        severity="error",
                        source_lines=build_source_context(self.source, location),
                        suggestions=[
                            ErrorSuggestion(
                                message="Add a closing quote to terminate the string",
                                confidence=0.95
                            )
                        ],
                        help_text="String literals must be terminated with a matching quote"
                    )
                    self.errors.append(error)
                    self.error_reporter.add_error(error)
                    break

                escape_char = self._current_char()
                if escape_char == 'n':
                    value += '\n'
                elif escape_char == 't':
                    value += '\t'
                elif escape_char == 'r':
                    value += '\r'
                elif escape_char == '0':
                    value += '\0'  # NUL byte escape
                elif escape_char == '\\':
                    value += '\\'
                elif escape_char == quote_char:
                    value += quote_char
                elif escape_char == 'u':
                    # NOO-3455: unicode escape \uXXXX (bv. '\ufeff' BOM in lexer.nc)
                    # Position is on 'u', read 4 hex chars AFTER it
                    hex_start = self.position + 1
                    hex_digits = self.source[hex_start:hex_start + 4] if hex_start + 4 <= len(self.source) else self.source[hex_start:]
                    if len(hex_digits) == 4 and all(c in '0123456789abcdefABCDEF' for c in hex_digits):
                        value += chr(int(hex_digits, 16))
                        self.position += 4
                        self.column += 4
                    else:
                        location = SourceLocation(self.filename, self.line, self.column, self.position)
                        error = LexerError(
                            error_code=ErrorCode.INVALID_ESCAPE_SEQUENCE,
                            message=f"Invalid unicode escape sequence: \\u{hex_digits}",
                            location=location,
                            severity="error",
                            source_lines=build_source_context(self.source, location),
                            suggestions=[
                                ErrorSuggestion(
                                    message="Use four hex digits after \\u (e.g., \\uFEFF)",
                                    confidence=0.9
                                )
                            ],
                            help_text="Unicode escape sequences must be in the format \\uNNNN"
                        )
                        self.errors.append(error)
                        self.error_reporter.add_error(error)
                        value += escape_char
                elif escape_char == 'x':
                    # Hex escape sequence: \xNN
                    # Position is on 'x', read 2 chars AFTER it
                    hex_start = self.position + 1
                    hex_digits = self.source[hex_start:hex_start + 2] if hex_start + 2 <= len(self.source) else self.source[hex_start:]
                    if len(hex_digits) == 2 and all(c in '0123456789abcdefABCDEF' for c in hex_digits):
                        value += chr(int(hex_digits, 16))
                        self.position += 2
                        self.column += 2
                    else:
                        # Enhanced error for invalid hex escape
                        location = SourceLocation(self.filename, self.line, self.column, self.position)
                        error = LexerError(
                            error_code=ErrorCode.INVALID_ESCAPE_SEQUENCE,
                            message=f"Invalid hex escape sequence: \\x{hex_digits}",
                            location=location,
                            severity="error",
                            source_lines=build_source_context(self.source, location),
                            suggestions=[
                                ErrorSuggestion(
                                    message="Use two hex digits after \\x (e.g., \\x1F)",
                                    confidence=0.9
                                )
                            ],
                            help_text="Hex escape sequences must be in the format \\xNN where N is a hex digit"
                        )
                        self.errors.append(error)
                        self.error_reporter.add_error(error)
                        value += escape_char
                else:
                    # Unknown escape - provide suggestion
                    location = SourceLocation(self.filename, self.line, self.column, self.position)
                    suggestions = find_escape_sequence_suggestions(escape_char)
                    
                    error = LexerError(
                        error_code=ErrorCode.INVALID_ESCAPE_SEQUENCE,
                        message=f"Unknown escape sequence: \\{escape_char}",
                        location=location,
                        severity="warning",
                        source_lines=build_source_context(self.source, location),
                        suggestions=suggestions,
                        help_text="Valid escape sequences: \\n, \\t, \\r, \\\\, \\\", \\', \\xNN"
                    )
                    self.errors.append(error)
                    self.error_reporter.add_error(error)
                    value += escape_char
            else:
                value += self._current_char()

            self.position += 1
            self.column += 1

        if self._current_char() == quote_char:
            self.position += 1  # Skip closing quote
            self.column += 1
        else:
            # Unterminated string - create detailed error
            location = SourceLocation(self.filename, start_line, start_col, start)
            error = LexerError(
                error_code=ErrorCode.UNTERMINATED_STRING,
                message="Unterminated string literal",
                location=location,
                severity="error",
                source_lines=build_source_context(self.source, location),
                suggestions=[
                    ErrorSuggestion(
                        message="Add a closing quote to terminate the string",
                        confidence=0.95
                    )
                ],
                help_text="String literals must be terminated with a matching quote"
            )
            self.errors.append(error)
            self.error_reporter.add_error(error)

        return value

    def _create_token(self, token_type: TokenType, value: str, position: int = None) -> Token:
        """Create a token with location information"""
        if position is None:
            position = self.position - len(value)

        line_num, col_num = self._get_line_column(position)
        location = SourceLocation(self.filename, line_num, col_num, position)
        return Token(token_type, value, location)

    def tokenize_with_indentation(self) -> list[Token]:
        """Tokenize with INDENT/DEDENT support for V3 syntax
        
        Tracks brace/bracket depth across lines to avoid emitting spurious
        INDENT/DEDENT tokens inside multi-line dict literals ({...}) or
        array literals ([...]).  Only top-level indentation changes produce
        INDENT/DEDENT tokens.
        """
        self.tokens = []
        self.errors = []
        self.indent_stack = [0]  # Stack of indentation levels
        
        lines = self.source.split('\n')
        
        # Track nesting depth of braces {} and brackets [] across lines
        # so that indentation changes *inside* multi-line literals are
        # not misinterpreted as block structure.
        brace_depth = 0    # { } nesting (dict literals, struct bodies)
        bracket_depth = 0  # [ ] nesting (array literals, type annotations)
        
        for line_num, line in enumerate(lines, 1):
            # Skip empty lines and comment-only lines
            stripped = line.lstrip()
            if not stripped or stripped.startswith('//') or stripped.startswith('#'):
                continue
            
            # Calculate indentation level (number of leading spaces / 4)
            indent = len(line) - len(stripped)
            indent_level = indent // 4
            
            # Only emit INDENT/DEDENT when we are NOT inside a brace or
            # bracket construct (dict literal, array literal, etc.).
            # Inside such constructs indentation is cosmetic and must not
            # be interpreted as block structure.
            if brace_depth == 0 and bracket_depth == 0:
                if indent_level > self.indent_stack[-1]:
                    # Increased indentation - emit INDENT token
                    self.indent_stack.append(indent_level)
                    location = SourceLocation(self.filename, line_num, 1, 0)
                    self.tokens.append(Token(TokenType.INDENT, '', location))
                elif indent_level < self.indent_stack[-1]:
                    # Decreased indentation - emit DEDENT tokens
                    while self.indent_stack and indent_level < self.indent_stack[-1]:
                        self.indent_stack.pop()
                        location = SourceLocation(self.filename, line_num, 1, 0)
                        self.tokens.append(Token(TokenType.DEDENT, '', location))
            
            # Tokenize the line content
            self.position = 0
            self.source = stripped
            self.line = line_num
            self.column = indent + 1
            
            while self.position < len(stripped):
                self._skip_whitespace_inline()
                
                # NOO-3455: skip_whitespace kan op het regel-eind uitkomen
                # (trailing space) — dan is deze regel klaar, lees NIET voorbij
                # het einde ('\0' phantom-fout).
                if self.position >= len(stripped):
                    break
                
                # Skip comments
                if self._current_char() == '/' and self._peek_char() == '/':
                    break  # Rest of line is comment
                
                if self._current_char() == '#':
                    break  # Rest of line is comment
                
                start_pos = self.position
                
                # Multi-character operators
                two_char = self._peek_string(2)
                if two_char in self.MULTI_CHAR_OPERATORS:
                    token_type = self.MULTI_CHAR_OPERATORS[two_char]
                    self.tokens.append(self._create_token_inline(token_type, two_char, line_num, indent + start_pos + 1))
                    self.position += 2
                    continue
                
                # Single-character operators
                current_char = self._current_char()
                if current_char in self.SINGLE_CHAR_TOKENS:
                    token_type = self.SINGLE_CHAR_TOKENS[current_char]
                    self.tokens.append(self._create_token_inline(token_type, current_char, line_num, indent + start_pos + 1))
                    self.position += 1
                    continue
                
                # Identifiers and keywords
                if current_char.isalpha() or current_char == '_':
                    identifier = self._read_identifier_inline()
                    token_type = self.KEYWORDS.get(identifier, TokenType.IDENTIFIER)
                    self.tokens.append(self._create_token_inline(token_type, identifier, line_num, indent + start_pos + 1))
                    continue
                
                # Numbers
                if current_char.isdigit():
                    number = self._read_number_inline()
                    self.tokens.append(self._create_token_inline(TokenType.NUMBER, number, line_num, indent + start_pos + 1))
                    continue
                
                # Strings
                if current_char in '"\'':
                    string_value = self._read_string_inline(current_char)
                    self.tokens.append(self._create_token_inline(TokenType.STRING, string_value, line_num, indent + start_pos + 1))
                    continue
                
                # Unknown character
                self.errors.append(f"Unknown character: {current_char!r} (line {line_num} pos={self.position}/{len(stripped)} tail={stripped[-12:]!r})")
                self.position += 1
            
            # After tokenizing the line, update brace/bracket depth by
            # counting unmatched { } and [ ] on this line.  We must
            # respect string boundaries so that braces inside string
            # literals are not counted.
            self.position = 0
            in_string = False
            string_char = None
            while self.position < len(stripped):
                ch = stripped[self.position]
                if in_string:
                    if ch == '\\':
                        self.position += 1  # skip escaped char
                    elif ch == string_char:
                        in_string = False
                else:
                    if ch in ('"', "'"):
                        in_string = True
                        string_char = ch
                    elif ch == '{':
                        brace_depth += 1
                    elif ch == '}':
                        brace_depth -= 1
                    elif ch == '[':
                        bracket_depth += 1
                    elif ch == ']':
                        bracket_depth -= 1
                self.position += 1
        
        # Emit remaining DEDENT tokens at end of file
        while len(self.indent_stack) > 1:
            self.indent_stack.pop()
            location = SourceLocation(self.filename, len(lines), 1, 0)
            self.tokens.append(Token(TokenType.DEDENT, '', location))
        
        # Add EOF token
        location = SourceLocation(self.filename, len(lines), 1, 0)
        self.tokens.append(Token(TokenType.EOF, '', location))
        
        return self.tokens
    
    def _skip_whitespace_inline(self):
        """Skip whitespace within a line"""
        while self.position < len(self.source) and self.source[self.position] in ' \t':
            self.position += 1
    
    def _read_identifier_inline(self) -> str:
        """Read identifier within inline context"""
        start = self.position
        while self.position < len(self.source) and (self.source[self.position].isalnum() or self.source[self.position] == '_'):
            self.position += 1
        return self.source[start:self.position]
    
    def _read_number_inline(self) -> str:
        """Read number within inline context (decimal, float, hex, binary, octal)"""
        start = self.position

        # Hex/Binary/Octal prefix: 0x, 0X, 0b, 0B, 0o, 0O
        if (self.position + 1 < len(self.source) and self.source[self.position] == '0'):
            next_char = self.source[self.position + 1]
            if next_char in 'xX':
                self.position += 2
                while self.position < len(self.source) and self.source[self.position] in '0123456789abcdefABCDEF_':
                    self.position += 1
                return self.source[start:self.position]
            elif next_char in 'bB':
                self.position += 2
                while self.position < len(self.source) and self.source[self.position] in '01_':
                    self.position += 1
                return self.source[start:self.position]
            elif next_char in 'oO':
                self.position += 2
                while self.position < len(self.source) and self.source[self.position] in '01234567_':
                    self.position += 1
                return self.source[start:self.position]

        # Decimal integer part
        while self.position < len(self.source) and self.source[self.position].isdigit():
            self.position += 1
        # Check for fractional part, but NOT if it's a range operator (..)
        if (self.position < len(self.source) and self.source[self.position] == '.'
                and self.position + 1 < len(self.source) and self.source[self.position + 1].isdigit()):
            self.position += 1  # consume the dot
            while self.position < len(self.source) and self.source[self.position].isdigit():
                self.position += 1
        return self.source[start:self.position]
    
    def _read_string_inline(self, quote: str) -> str:
        """Read string within inline context"""
        self.position += 1  # Skip opening quote
        start = self.position
        while self.position < len(self.source) and self.source[self.position] != quote:
            if self.source[self.position] == '\\':
                self.position += 1  # Skip escape character
            self.position += 1
        value = self.source[start:self.position]
        self.position += 1  # Skip closing quote
        return value
    
    def _create_token_inline(self, token_type: TokenType, value: str, line: int, column: int) -> Token:
        """Create token for inline tokenization"""
        location = SourceLocation(self.filename, line, column, 0)
        return Token(token_type, value, location)

    def tokenize(self) -> list[Token]:
        """Tokenize the source code"""
        self.tokens = []
        self.errors = []

        while self.position < len(self.source):
            self._skip_whitespace()

            # Skip comments
            if self._skip_comment():
                continue

            start_pos = self.position

            # End of file
            if self._current_char() == '\0':
                self.tokens.append(self._create_token(TokenType.EOF, "", start_pos))
                break

            # Newline
            if self._current_char() == '\n':
                # FIX: Skip NEWLINE tokens - don't create them (whitespace)
                # self.tokens.append(self._create_token(TokenType.NEWLINE, '\n', start_pos))
                self.position += 1
                self.line += 1
                self.column = 1
                continue

            # Multi-character operators (check longest first)
            three_char = self._peek_string(3)
            if three_char in self.MULTI_CHAR_OPERATORS:
                token_type = self.MULTI_CHAR_OPERATORS[three_char]
                self.tokens.append(self._create_token(token_type, three_char, start_pos))
                self.position += 3
                self.column += 3
                continue

            two_char = self._peek_string(2)
            if two_char in self.MULTI_CHAR_OPERATORS:
                token_type = self.MULTI_CHAR_OPERATORS[two_char]
                self.tokens.append(self._create_token(token_type, two_char, start_pos))
                self.position += 2
                self.column += 2
                continue

            # Single-character operators
            current_char = self._current_char()
            if current_char in self.SINGLE_CHAR_TOKENS:
                token_type = self.SINGLE_CHAR_TOKENS[current_char]
                self.tokens.append(self._create_token(token_type, current_char, start_pos))
                self.position += 1
                self.column += 1
                continue

            # Identifiers and keywords
            if current_char.isalpha() or current_char == '_':
                identifier = self._read_identifier()
                token_type = self.KEYWORDS.get(identifier, TokenType.IDENTIFIER)
                self.tokens.append(self._create_token(token_type, identifier, start_pos))
                continue

            # Numbers
            if current_char.isdigit():
                number = self._read_number()
                self.tokens.append(self._create_token(TokenType.NUMBER, number, start_pos))
                continue

            # Strings
            if current_char in '"\'':
                string_value = self._read_string(current_char)
                self.tokens.append(self._create_token(TokenType.STRING, string_value, start_pos))
                continue

            # Unknown character - provide helpful error with suggestions
            suggestions = []
            
            # Check for common mistakes
            if current_char in ['@', '#', '$']:
                suggestions.append(ErrorSuggestion(
                    message=f"Character '{current_char}' is not used in Noodle",
                    confidence=0.9
                ))
            elif current_char == '`':
                suggestions.append(ErrorSuggestion(
                    message="Use double quotes (\") for strings, not backticks",
                    replacement='"',
                    confidence=0.95
                ))
            elif ord(current_char) > 127:
                suggestions.append(ErrorSuggestion(
                    message="Non-ASCII character detected. Use UTF-8 encoding or remove special characters",
                    confidence=0.8
                ))
            
            self.error(
                f"Unexpected character: '{current_char}'",
                error_code=ErrorCode.UNEXPECTED_CHARACTER
            )
            self.position += 1
            self.column += 1

        return self.tokens

    def get_tokens_with_types(self) -> list[tuple[str, str, SourceLocation]]:
        """Get tokens as tuples for compatibility with existing code"""
        result = []
        for token in self.tokens:
            result.append((token.type.value, token.value, token.location))
        return result


def tokenize_source(source: str, filename: str = "<source>") -> list[Token]:
    """Tokenize Noodle source code with indentation support"""
    lexer = NoodleLexer(source, filename)
    return lexer.tokenize_with_indentation()


def tokenize_file(filepath: str) -> list[Token]:
    """Tokenize a Noodle file"""
    try:
        with open(filepath, encoding='utf-8') as f:
            source = f.read()
        return tokenize_source(source, filepath)
    except Exception as e:
        raise Exception(f"Failed to read file {filepath}: {str(e)}") from e


def find_escape_sequence_suggestions(char: str) -> list:
    """Find similar escape sequences for suggestions"""
    valid_escapes = {
        'n': 'newline',
        't': 'tab',
        'r': 'carriage return',
        '\\': 'backslash',
        '"': 'double quote',
        "'": 'single quote',
        '0': 'null character'
    }
    
    suggestions = []
    
    # Check for common mistakes
    common_mistakes = {
        'a': ('\\n', 'Did you mean newline (\\n)?'),
        'A': ('\\n', 'Did you mean newline (\\n)?'),
        'b': ('\\t', 'Did you mean tab (\\t)?'),
        'B': ('\\t', 'Did you mean tab (\\t)?'),
    }
    
    if char in common_mistakes:
        replacement, message = common_mistakes[char]
        suggestions.append(ErrorSuggestion(
            message=message,
            replacement=replacement,
            confidence=0.8
        ))
    
    # General help
    suggestions.append(ErrorSuggestion(
        message="Valid escape sequences: \\n, \\t, \\r, \\\\, \\\", \\', \\xNN",
        confidence=0.5
    ))
    
    return suggestions


if __name__ == '__main__':
    import sys
    import json

    if len(sys.argv) < 2:
        print("Usage: python lexer.py <file>")
        sys.exit(1)

    filepath = sys.argv[1]

    try:
        tokens = tokenize_file(filepath)

        # Convert to JSON-serializable format
        token_data = []
        for token in tokens:
            token_data.append({
                'type': token.type.value,
                'value': token.value,
                'location': {
                    'file': token.location.file,
                    'line': token.location.line,
                    'column': token.location.column,
                    'offset': token.location.offset
                }
            })

        print(json.dumps(token_data, indent=2))

        # Print errors if any
        lexer = NoodleLexer(open(filepath).read(), filepath)
        lexer.tokenize()
        if lexer.errors:
            print("\nErrors:")
            for error in lexer.errors:
                print(f"{error.location}: {error.message}")

    except Exception as e:
        print(f"Error: {str(e)}")
        sys.exit(1)

