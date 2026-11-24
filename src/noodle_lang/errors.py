#!/usr/bin/env python3
"""
Noodle Lang::Errors - errors.py
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

Enhanced error handling system with:
- Error codes (E001, E002...)
- Dutch messages
- Line/column info
- Suggestions ("Bedoelde je...?")
"""

from dataclasses import dataclass, field
from enum import Enum
from typing import Optional, List, Dict, Any


class ErrorCode(Enum):
    """Error codes for Noodle language errors"""
    
    # Lexer Errors (E001-E099)
    UNEXPECTED_CHARACTER = "E001"
    UNTERMINATED_STRING = "E002"
    INVALID_ESCAPE_SEQUENCE = "E003"
    INVALID_NUMBER_FORMAT = "E004"
    UNTERMINATED_COMMENT = "E005"
    INVALID_IDENTIFIER = "E006"
    INVALID_OPERATOR = "E007"
    
    # Parser Errors (E100-E199)
    UNEXPECTED_TOKEN = "E100"
    EXPECTED_TOKEN = "E101"
    MISSING_SEMICOLON = "E102"
    MISSING_CLOSING_BRACE = "E103"
    MISSING_CLOSING_PAREN = "E104"
    MISSING_CLOSING_BRACKET = "E105"
    INVALID_SYNTAX = "E106"
    EXPECTED_IDENTIFIER = "E107"
    EXPECTED_EXPRESSION = "E108"
    EXPECTED_TYPE = "E109"
    DUPLICATE_PARAMETER = "E110"
    INVALID_ASSIGNMENT = "E111"
    MISSING_ARROW = "E112"
    MISSING_COLON = "E113"
    INVALID_FUNCTION_DEF = "E114"
    UNEXPECTED_EOF = "E115"
    
    # Semantic Errors (E200-E299)
    UNDEFINED_VARIABLE = "E200"
    UNDEFINED_FUNCTION = "E201"
    TYPE_MISMATCH = "E202"
    WRONG_NUMBER_OF_ARGUMENTS = "E203"
    UNDEFINED_TYPE = "E204"
    REDECLARATION = "E205"
    NOT_A_FUNCTION = "E206"
    NOT_A_VARIABLE = "E207"
    IMMUTABLE_ASSIGNMENT = "E208"
    SCOPE_ERROR = "E209"
    MISSING_RETURN = "E210"
    INCOMPATIBLE_TYPES = "E211"
    INVALID_OPERATION = "E212"
    
    # Runtime Errors (E300-E399)
    DIVISION_BY_ZERO = "E300"
    INDEX_OUT_OF_BOUNDS = "E301"
    NULL_POINTER = "E302"
    STACK_OVERFLOW = "E303"
    INVALID_OPERATION_RUNTIME = "E304"
    MEMORY_ERROR = "E305"
    RECURSION_LIMIT = "E306"
    IO_ERROR = "E307"
    CONVERSION_ERROR = "E308"
    
    # FFI Errors (E400-E499)
    FFI_LIBRARY_NOT_FOUND = "E400"
    FFI_FUNCTION_NOT_FOUND = "E401"
    FFI_TYPE_CONVERSION = "E402"
    FFI_CALL_FAILED = "E403"
    FFI_INVALID_SIGNATURE = "E404"
    
    # Type Inference Errors (E500-E599)
    CANNOT_INFER_TYPE = "E500"
    AMBIGUOUS_TYPE = "E501"
    CIRCULAR_TYPE = "E502"
    GENERIC_CONSTRAINT = "E503"


# English error messages (DEFAULT)
ENGLISH_MESSAGES = {
    # Lexer
    ErrorCode.UNEXPECTED_CHARACTER: "Unexpected character",
    ErrorCode.UNTERMINATED_STRING: "Unterminated string",
    ErrorCode.INVALID_ESCAPE_SEQUENCE: "Invalid escape sequence",
    ErrorCode.INVALID_NUMBER_FORMAT: "Invalid number format",
    ErrorCode.UNTERMINATED_COMMENT: "Unterminated comment",
    ErrorCode.INVALID_IDENTIFIER: "Invalid identifier",
    ErrorCode.INVALID_OPERATOR: "Invalid operator",
    
    # Parser
    ErrorCode.UNEXPECTED_TOKEN: "Unexpected token",
    ErrorCode.EXPECTED_TOKEN: "Expected token",
    ErrorCode.MISSING_SEMICOLON: "Missing semicolon",
    ErrorCode.MISSING_CLOSING_BRACE: "Missing closing brace",
    ErrorCode.MISSING_CLOSING_PAREN: "Missing closing parenthesis",
    ErrorCode.MISSING_CLOSING_BRACKET: "Missing closing bracket",
    ErrorCode.INVALID_SYNTAX: "Invalid syntax",
    ErrorCode.EXPECTED_IDENTIFIER: "Expected identifier",
    ErrorCode.EXPECTED_EXPRESSION: "Expected expression",
    ErrorCode.EXPECTED_TYPE: "Expected type",
    ErrorCode.DUPLICATE_PARAMETER: "Duplicate parameter",
    ErrorCode.INVALID_ASSIGNMENT: "Invalid assignment",
    ErrorCode.MISSING_ARROW: "Missing arrow (=>)",
    ErrorCode.MISSING_COLON: "Missing colon",
    ErrorCode.INVALID_FUNCTION_DEF: "Invalid function definition",
    ErrorCode.UNEXPECTED_EOF: "Unexpected end of file",
    
    # Semantic
    ErrorCode.UNDEFINED_VARIABLE: "Undefined variable",
    ErrorCode.UNDEFINED_FUNCTION: "Undefined function",
    ErrorCode.TYPE_MISMATCH: "Type mismatch",
    ErrorCode.WRONG_NUMBER_OF_ARGUMENTS: "Wrong number of arguments",
    ErrorCode.UNDEFINED_TYPE: "Undefined type",
    ErrorCode.REDECLARATION: "Redeclaration",
    ErrorCode.NOT_A_FUNCTION: "Not a function",
    ErrorCode.NOT_A_VARIABLE: "Not a variable",
    ErrorCode.IMMUTABLE_ASSIGNMENT: "Cannot modify immutable value",
    ErrorCode.SCOPE_ERROR: "Scope error",
    ErrorCode.MISSING_RETURN: "Missing return",
    ErrorCode.INCOMPATIBLE_TYPES: "Incompatible types",
    ErrorCode.INVALID_OPERATION: "Invalid operation",
    
    # Runtime
    ErrorCode.DIVISION_BY_ZERO: "Division by zero",
    ErrorCode.INDEX_OUT_OF_BOUNDS: "Index out of bounds",
    ErrorCode.NULL_POINTER: "Null pointer",
    ErrorCode.STACK_OVERFLOW: "Stack overflow",
    ErrorCode.INVALID_OPERATION_RUNTIME: "Invalid operation",
    ErrorCode.MEMORY_ERROR: "Memory error",
    ErrorCode.RECURSION_LIMIT: "Recursion limit reached",
    ErrorCode.IO_ERROR: "I/O error",
    ErrorCode.CONVERSION_ERROR: "Conversion error",
    
    # FFI
    ErrorCode.FFI_LIBRARY_NOT_FOUND: "Library not found",
    ErrorCode.FFI_FUNCTION_NOT_FOUND: "Function not found",
    ErrorCode.FFI_TYPE_CONVERSION: "Type conversion error",
    ErrorCode.FFI_CALL_FAILED: "Function call failed",
    ErrorCode.FFI_INVALID_SIGNATURE: "Invalid signature",
    
    # Type Inference
    ErrorCode.CANNOT_INFER_TYPE: "Cannot infer type",
    ErrorCode.AMBIGUOUS_TYPE: "Ambiguous type",
    ErrorCode.CIRCULAR_TYPE: "Circular type dependency",
    ErrorCode.GENERIC_CONSTRAINT: "Generic constraint violation",
}

# Dutch error messages (LEGACY - use ENGLISH_MESSAGES for new code)
DUTCH_MESSAGES = {
    # Lexer
    ErrorCode.UNEXPECTED_CHARACTER: "Onverwacht teken",
    ErrorCode.UNTERMINATED_STRING: "String niet afgesloten",
    ErrorCode.INVALID_ESCAPE_SEQUENCE: "Ongeldige escape-reeks",
    ErrorCode.INVALID_NUMBER_FORMAT: "Ongeldig nummerformaat",
    ErrorCode.UNTERMINATED_COMMENT: "Commentaar niet afgesloten",
    ErrorCode.INVALID_IDENTIFIER: "Ongeldige identifier",
    ErrorCode.INVALID_OPERATOR: "Ongeldige operator",
    
    # Parser
    ErrorCode.UNEXPECTED_TOKEN: "Onverwacht token",
    ErrorCode.EXPECTED_TOKEN: "Token verwacht",
    ErrorCode.MISSING_SEMICOLON: "Puntkomma ontbreekt",
    ErrorCode.MISSING_CLOSING_BRACE: "Sluitende accolade ontbreekt",
    ErrorCode.MISSING_CLOSING_PAREN: "Sluitend haakje ontbreekt",
    ErrorCode.MISSING_CLOSING_BRACKET: "Sluitende bracket ontbreekt",
    ErrorCode.INVALID_SYNTAX: "Ongeldige syntax",
    ErrorCode.EXPECTED_IDENTIFIER: "Identifier verwacht",
    ErrorCode.EXPECTED_EXPRESSION: "Expressie verwacht",
    ErrorCode.EXPECTED_TYPE: "Type verwacht",
    ErrorCode.DUPLICATE_PARAMETER: "Dubbele parameter",
    ErrorCode.INVALID_ASSIGNMENT: "Ongeldige toewijzing",
    ErrorCode.MISSING_ARROW: "Pijl (=>) ontbreekt",
    ErrorCode.MISSING_COLON: "Dubbele punt ontbreekt",
    ErrorCode.INVALID_FUNCTION_DEF: "Ongeldige functiedefinitie",
    ErrorCode.UNEXPECTED_EOF: "Onverwacht einde van bestand",
    
    # Semantic
    ErrorCode.UNDEFINED_VARIABLE: "Variabele niet gedefinieerd",
    ErrorCode.UNDEFINED_FUNCTION: "Functie niet gedefinieerd",
    ErrorCode.TYPE_MISMATCH: "Type komt niet overeen",
    ErrorCode.WRONG_NUMBER_OF_ARGUMENTS: "Verkeerd aantal argumenten",
    ErrorCode.UNDEFINED_TYPE: "Type niet gedefinieerd",
    ErrorCode.REDECLARATION: "Herdeclaratie",
    ErrorCode.NOT_A_FUNCTION: "Geen functie",
    ErrorCode.NOT_A_VARIABLE: "Geen variabele",
    ErrorCode.IMMUTABLE_ASSIGNMENT: "Kan immutable waarde niet wijzigen",
    ErrorCode.SCOPE_ERROR: "Scope fout",
    ErrorCode.MISSING_RETURN: "Return ontbreekt",
    ErrorCode.INCOMPATIBLE_TYPES: "Incompatibele types",
    ErrorCode.INVALID_OPERATION: "Ongeldige bewerking",
    
    # Runtime
    ErrorCode.DIVISION_BY_ZERO: "Delen door nul",
    ErrorCode.INDEX_OUT_OF_BOUNDS: "Index buiten bereik",
    ErrorCode.NULL_POINTER: "Null pointer",
    ErrorCode.STACK_OVERFLOW: "Stack overflow",
    ErrorCode.INVALID_OPERATION_RUNTIME: "Ongeldige bewerking",
    ErrorCode.MEMORY_ERROR: "Geheugenfout",
    ErrorCode.RECURSION_LIMIT: "Recursielimiet bereikt",
    ErrorCode.IO_ERROR: "I/O fout",
    ErrorCode.CONVERSION_ERROR: "Conversiefout",
    
    # FFI
    ErrorCode.FFI_LIBRARY_NOT_FOUND: "Bibliotheek niet gevonden",
    ErrorCode.FFI_FUNCTION_NOT_FOUND: "Functie niet gevonden",
    ErrorCode.FFI_TYPE_CONVERSION: "Type conversie fout",
    ErrorCode.FFI_CALL_FAILED: "Functieaanroep mislukt",
    ErrorCode.FFI_INVALID_SIGNATURE: "Ongeldige handtekening",
    
    # Type Inference
    ErrorCode.CANNOT_INFER_TYPE: "Kan type niet afleiden",
    ErrorCode.AMBIGUOUS_TYPE: "Ambigu type",
    ErrorCode.CIRCULAR_TYPE: "Circulaire type afhankelijkheid",
    ErrorCode.GENERIC_CONSTRAINT: "Generic constraint overtreding",
}


@dataclass
class SourceLocation:
    """Source code location information"""
    file: str = "<unknown>"
    line: int = 0
    column: int = 0
    offset: int = 0

    def __str__(self) -> str:
        return f"{self.file}:{self.line}:{self.column}"


@dataclass
class ErrorSuggestion:
    """Suggestion for fixing an error"""
    message: str  # Dutch message
    replacement: Optional[str] = None
    confidence: float = 1.0  # 0.0 to 1.0


@dataclass
class SourceLine:
    """A line of source code with context"""
    line_number: int
    content: str
    error_start: Optional[int] = None  # Column where error starts
    error_end: Optional[int] = None    # Column where error ends


class NoodleError(Exception):
    """
    Base error class for Noodle language with enhanced features:
    - Error codes (E001, E002, etc.)
    - Dutch messages
    - Line/column info
    - Suggestions ("Bedoelde je...?")
    - Detailed source context
    """
    
    def __init__(
        self,
        error_code=None,
        message=None,
        location=None,
        severity: str = "error",
        suggestions: List[ErrorSuggestion] = None,
        source_lines: List[SourceLine] = None,
        help_text: Optional[str] = None,
        use_dutch: bool = False  # Default to English
    ):
        # Allow message-only construction: NoodleError("msg") or ParserError("msg")
        if isinstance(error_code, str) and message is None:
            message = error_code
            error_code = getattr(self, 'default_error_code', ErrorCode.UNEXPECTED_TOKEN)
        self.error_code = error_code or ErrorCode.UNEXPECTED_TOKEN
        self.message = message or ""
        self.location = location
        self.severity = severity
        self.suggestions = suggestions or []
        self.source_lines = source_lines or []
        self.help_text = help_text
        self.use_dutch = use_dutch
        
        # Build full message
        full_message = self._build_message()
        super().__init__(full_message)
    
    def _build_message(self) -> str:
        """Build the full error message (English by default)"""
        parts = []
        
        # Error header with code
        if self.use_dutch:
            severity_text = {
                "error": "FOUT",
                "warning": "WAARSCHUWING",
                "info": "INFO"
            }.get(self.severity.lower(), "FOUT")
        else:
            severity_text = {
                "error": "ERROR",
                "warning": "WARNING",
                "info": "INFO"
            }.get(self.severity.lower(), "ERROR")
        
        code_str = self.error_code.value if hasattr(self.error_code, "value") else str(self.error_code)
        parts.append(f"{severity_text}[{code_str}]: {self.message}")
        
        # Location
        if self.location:
            parts.append(f"  --> {self.location}")
        
        # Source context with line numbers and pointer
        if self.source_lines:
            parts.append("")
            for line in self.source_lines:
                parts.append(f"{line.line_number:4} | {line.content}")
                if line.error_start is not None:
                    # Add underline/pointer
                    pointer = " " * line.error_start + "^"
                    if line.error_end is not None:
                        pointer += "~" * max(0, line.error_end - line.error_start - 1)
                    parts.append(f"     | {pointer}")
        
        # Suggestions
        if self.suggestions:
            parts.append("")
            if self.use_dutch:
                parts.append("Suggesties:")
                for suggestion in self.suggestions:
                    if suggestion.replacement:
                        parts.append(f"  - Bedoelde je '{suggestion.replacement}'? {suggestion.message}")
                    else:
                        parts.append(f"  - {suggestion.message}")
            else:
                parts.append("Suggestions:")
                for suggestion in self.suggestions:
                    if suggestion.replacement:
                        parts.append(f"  - Did you mean '{suggestion.replacement}'? {suggestion.message}")
                    else:
                        parts.append(f"  - {suggestion.message}")
        
        # Help text
        if self.help_text:
            parts.append("")
            if self.use_dutch:
                parts.append(f"Hulp: {self.help_text}")
            else:
                parts.append(f"Help: {self.help_text}")
        
        return "\n".join(parts)
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert error to dictionary for serialization"""
        return {
            "error_code": self.error_code.value,
            "message": self.message,
            "location": {
                "file": self.location.file,
                "line": self.location.line,
                "column": self.location.column,
                "offset": self.location.offset
            },
            "severity": self.severity,
            "suggestions": [
                {
                    "message": s.message,
                    "replacement": s.replacement,
                    "confidence": s.confidence
                }
                for s in self.suggestions
            ],
            "help_text": self.help_text
        }


class LexerError(NoodleError):
    """Lexer-specific errors"""
    pass


class ParserError(NoodleError):
    """Parser-specific errors"""
    pass


class SemanticError(NoodleError):
    """Semantic analysis errors"""
    pass


class RuntimeError(NoodleError):
    """Runtime execution errors"""
    pass


class FFIError(NoodleError):
    """Foreign Function Interface errors"""
    pass


class TypeError_(NoodleError):
    """Type inference errors"""
    pass


# ============================================================================
# ERROR BUILDER UTILITIES
# ============================================================================

def build_source_context(
    source: str,
    location: SourceLocation,
    context_lines: int = 2
) -> List[SourceLine]:
    """
    Build source context around an error location.
    
    Args:
        source: Full source code
        location: Error location
        context_lines: Number of lines before/after to include
    
    Returns:
        List of SourceLine objects with context
    """
    if not source:
        return []
    
    lines = source.split('\n')
    result = []
    
    start_line = max(0, location.line - 1 - context_lines)
    end_line = min(len(lines), location.line + context_lines)
    
    for i in range(start_line, end_line):
        line_num = i + 1
        content = lines[i] if i < len(lines) else ""
        
        # Mark error position on the error line
        error_start = None
        error_end = None
        if line_num == location.line:
            error_start = location.column - 1
            error_end = location.column
        
        result.append(SourceLine(line_num, content, error_start, error_end))
    
    return result


def find_similar_keywords(identifier: str, keywords: List[str]) -> List[ErrorSuggestion]:
    """
    Find similar keywords for typo suggestions using Levenshtein distance.
    
    Args:
        identifier: The potentially misspelled identifier
        keywords: List of valid keywords/identifiers
    
    Returns:
        List of suggestions sorted by confidence (Dutch messages)
    """
    def levenshtein_distance(s1: str, s2: str) -> int:
        if len(s1) < len(s2):
            return levenshtein_distance(s2, s1)
        
        if len(s2) == 0:
            return len(s1)
        
        previous_row = range(len(s2) + 1)
        for i, c1 in enumerate(s1):
            current_row = [i + 1]
            for j, c2 in enumerate(s2):
                insertions = previous_row[j + 1] + 1
                deletions = current_row[j] + 1
                substitutions = previous_row[j] + (c1 != c2)
                current_row.append(min(insertions, deletions, substitutions))
            previous_row = current_row
        
        return previous_row[-1]
    
    suggestions = []
    identifier_lower = identifier.lower()
    
    for keyword in keywords:
        distance = levenshtein_distance(identifier_lower, keyword.lower())
        max_len = max(len(identifier), len(keyword))
        
        # Calculate similarity (0.0 to 1.0)
        if max_len == 0:
            similarity = 1.0
        else:
            similarity = 1.0 - (distance / max_len)
        
        # Only suggest if similarity is above threshold
        if similarity >= 0.6:
            suggestions.append(ErrorSuggestion(
                message=f"Lijkt op '{keyword}'",
                replacement=keyword,
                confidence=similarity
            ))
    
    # Sort by confidence (highest first)
    suggestions.sort(key=lambda s: s.confidence, reverse=True)
    
    # Return top 3 suggestions
    return suggestions[:3]


def suggest_missing_token(expected: str, found: str) -> List[ErrorSuggestion]:
    """Generate suggestions for missing tokens (Dutch)"""
    suggestions = []
    
    # Common missing token scenarios
    if expected in [';', 'semicolon', 'SEMICOLON']:
        suggestions.append(ErrorSuggestion(
            message="Voeg een puntkomma toe aan het einde van de regel",
            replacement=";",
            confidence=0.95
        ))
    
    if expected in ['{', '}']:
        suggestions.append(ErrorSuggestion(
            message="Controleer op ontbrekende of niet-overeenkomende accolades",
            confidence=0.8
        ))
    
    if expected in ['(', ')']:
        suggestions.append(ErrorSuggestion(
            message="Controleer op ontbrekende of niet-overeenkomende haakjes",
            confidence=0.8
        ))
    
    if expected in ['[', ']']:
        suggestions.append(ErrorSuggestion(
            message="Controleer op ontbrekende of niet-overeenkomende brackets",
            confidence=0.8
        ))
    
    if expected in ['=>', 'arrow', 'ARROW']:
        suggestions.append(ErrorSuggestion(
            message="Voeg '=>' toe voor de functie body",
            replacement="=>",
            confidence=0.9
        ))
    
    if expected in [':', 'colon', 'COLON']:
        suggestions.append(ErrorSuggestion(
            message="Voeg een dubbele punt toe",
            replacement=":",
            confidence=0.9
        ))
    
    return suggestions


# ============================================================================
# CONVENIENCE FUNCTIONS FOR COMMON ERRORS
# ============================================================================

def unexpected_character_error(
    char: str,
    location: SourceLocation,
    source: Optional[str] = None
) -> LexerError:
    """Create an unexpected character error"""
    source_lines = build_source_context(source, location) if source else []
    
    # Check for common character mistakes
    suggestions = []
    
    # Smart quotes vs regular quotes
    if char in ['"', '"']:
        suggestions.append(ErrorSuggestion(
            message="Gebruik rechte aanhalingstekens (\") in plaats van gekrulde",
            replacement='"',
            confidence=0.95
        ))
    
    # En dash vs minus
    if char == '–':
        suggestions.append(ErrorSuggestion(
            message="Gebruik een min-teken (-) in plaats van een gedachtestreep",
            replacement='-',
            confidence=0.95
        ))
    
    return LexerError(
        error_code=ErrorCode.UNEXPECTED_CHARACTER,
        message=f"Onverwacht teken '{char}'",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines,
        help_text="Dit teken is niet geldig in Noodle syntax"
    )


def unterminated_string_error(
    location: SourceLocation,
    source: Optional[str] = None
) -> LexerError:
    """Create an unterminated string error"""
    source_lines = build_source_context(source, location) if source else []
    
    return LexerError(
        error_code=ErrorCode.UNTERMINATED_STRING,
        message="String niet afgesloten",
        location=location,
        severity="error",
        source_lines=source_lines,
        suggestions=[
            ErrorSuggestion(
                message="Voeg een sluitend aanhalingsteken toe",
                confidence=0.95
            )
        ],
        help_text="String literals moeten worden afgesloten met een passend aanhalingsteken"
    )


def invalid_escape_sequence_error(
    sequence: str,
    location: SourceLocation,
    source: Optional[str] = None
) -> LexerError:
    """Create an invalid escape sequence error"""
    source_lines = build_source_context(source, location) if source else []
    
    # Suggest valid escape sequences
    valid_escapes = ['\\n', '\\t', '\\r', '\\\\', '\\"', "\\'", '\\0']
    suggestions = find_similar_keywords(sequence, valid_escapes)
    
    if not suggestions:
        suggestions.append(ErrorSuggestion(
            message="Geldige escape-reeksen: \\n, \\t, \\r, \\\\, \\\", \\'",
            confidence=0.7
        ))
    
    return LexerError(
        error_code=ErrorCode.INVALID_ESCAPE_SEQUENCE,
        message=f"Ongeldige escape-reeks '{sequence}'",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines
    )


def invalid_number_error(
    number: str,
    reason: str,
    location: SourceLocation,
    source: Optional[str] = None
) -> LexerError:
    """Create an invalid number format error"""
    source_lines = build_source_context(source, location) if source else []
    
    suggestions = []
    if 'underscore' in reason.lower():
        suggestions.append(ErrorSuggestion(
            message="Underscores mogen alleen tussen cijfers staan",
            confidence=0.9
        ))
    if 'decimal' in reason.lower():
        suggestions.append(ErrorSuggestion(
            message="Controleer het decimaalteken",
            confidence=0.9
        ))
    
    return LexerError(
        error_code=ErrorCode.INVALID_NUMBER_FORMAT,
        message=f"Ongeldig nummerformaat: {reason}",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines,
        help_text="Gebruik formaat: 123, 123.45, 0x1F, 0b1010, of 1_000_000"
    )


def unexpected_token_error(
    expected: str,
    found: str,
    location: SourceLocation,
    source: Optional[str] = None
) -> ParserError:
    """Create an unexpected token error"""
    source_lines = build_source_context(source, location) if source else []
    
    suggestions = suggest_missing_token(expected, found)
    
    return ParserError(
        error_code=ErrorCode.UNEXPECTED_TOKEN,
        message=f"Verwachtte {expected}, vond '{found}'",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines
    )


def expected_identifier_error(
    context: str,
    location: SourceLocation,
    source: Optional[str] = None
) -> ParserError:
    """Create an expected identifier error"""
    source_lines = build_source_context(source, location) if source else []
    
    return ParserError(
        error_code=ErrorCode.EXPECTED_IDENTIFIER,
        message=f"Identifier verwacht {context}",
        location=location,
        severity="error",
        source_lines=source_lines,
        help_text="Een identifier is een naam voor een variabele, functie, of type"
    )


def missing_semicolon_error(
    location: SourceLocation,
    source: Optional[str] = None
) -> ParserError:
    """Create a missing semicolon error"""
    source_lines = build_source_context(source, location) if source else []
    
    return ParserError(
        error_code=ErrorCode.MISSING_SEMICOLON,
        message="Puntkomma (;) ontbreekt",
        location=location,
        severity="error",
        suggestions=[
            ErrorSuggestion(
                message="Voeg ';' toe aan het einde van de regel",
                replacement=";",
                confidence=0.95
            )
        ],
        source_lines=source_lines
    )


def missing_brace_error(
    brace_type: str,
    location: SourceLocation,
    source: Optional[str] = None
) -> ParserError:
    """Create a missing brace error"""
    source_lines = build_source_context(source, location) if source else []
    
    if brace_type == '{':
        code = ErrorCode.MISSING_CLOSING_BRACE
        msg = "Sluitende accolade (}) ontbreekt"
    elif brace_type == '(':
        code = ErrorCode.MISSING_CLOSING_PAREN
        msg = "Sluitend haakje ()) ontbreekt"
    elif brace_type == '[':
        code = ErrorCode.MISSING_CLOSING_BRACKET
        msg = "Sluitende bracket (]) ontbreekt"
    else:
        code = ErrorCode.INVALID_SYNTAX
        msg = f"Ontbrekend sluitend teken voor '{brace_type}'"
    
    return ParserError(
        error_code=code,
        message=msg,
        location=location,
        severity="error",
        suggestions=[
            ErrorSuggestion(
                message=f"Voeg een sluitend '{brace_type}' toe",
                confidence=0.9
            )
        ],
        source_lines=source_lines
    )


def undefined_variable_error(
    var_name: str,
    location: SourceLocation,
    source: Optional[str] = None,
    available_vars: List[str] = None
) -> SemanticError:
    """Create an undefined variable error with suggestions"""
    source_lines = build_source_context(source, location) if source else []
    
    suggestions = []
    if available_vars:
        suggestions = find_similar_keywords(var_name, available_vars)
    
    if not suggestions:
        suggestions.append(ErrorSuggestion(
            message=f"Controleer de spelling van '{var_name}'",
            confidence=0.7
        ))
        suggestions.append(ErrorSuggestion(
            message="Zorg dat de variabele is gedeclareerd voordat je hem gebruikt",
            confidence=0.8
        ))
    
    return SemanticError(
        error_code=ErrorCode.UNDEFINED_VARIABLE,
        message=f"Variabele '{var_name}' is niet gedefinieerd",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines,
        help_text="Declareer de variabele eerst met 'laat' of 'const'"
    )


def undefined_function_error(
    func_name: str,
    location: SourceLocation,
    source: Optional[str] = None,
    available_funcs: List[str] = None
) -> SemanticError:
    """Create an undefined function error with suggestions"""
    source_lines = build_source_context(source, location) if source else []
    
    suggestions = []
    if available_funcs:
        suggestions = find_similar_keywords(func_name, available_funcs)
    
    if not suggestions:
        suggestions.append(ErrorSuggestion(
            message=f"Controleer de spelling van '{func_name}'",
            confidence=0.7
        ))
        suggestions.append(ErrorSuggestion(
            message="Zorg dat de functie is gedefinieerd voordat je hem aanroept",
            confidence=0.8
        ))
    
    return SemanticError(
        error_code=ErrorCode.UNDEFINED_FUNCTION,
        message=f"Functie '{func_name}' is niet gedefinieerd",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines,
        help_text="Definieer de functie eerst met 'fn'"
    )


def type_mismatch_error(
    expected: str,
    found: str,
    location: SourceLocation,
    source: Optional[str] = None,
    context: str = ""
) -> SemanticError:
    """Create a type mismatch error"""
    source_lines = build_source_context(source, location) if source else []
    
    msg = f"Type komt niet overeen: verwachtte '{expected}', vond '{found}'"
    if context:
        msg += f" ({context})"
    
    suggestions = []
    suggestions.append(ErrorSuggestion(
        message=f"Converteer de waarde naar type '{expected}'",
        confidence=0.8
    ))
    
    return SemanticError(
        error_code=ErrorCode.TYPE_MISMATCH,
        message=msg,
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines,
        help_text=f"Zorg dat de expressie evalueert tot type '{expected}'"
    )


def wrong_number_of_arguments_error(
    func_name: str,
    expected: int,
    found: int,
    location: SourceLocation,
    source: Optional[str] = None
) -> SemanticError:
    """Create a wrong number of arguments error"""
    source_lines = build_source_context(source, location) if source else []
    
    suggestions = []
    if found < expected:
        suggestions.append(ErrorSuggestion(
            message=f"Voeg {expected - found} argument(en) toe",
            confidence=0.9
        ))
    else:
        suggestions.append(ErrorSuggestion(
            message=f"Verwijder {found - expected} argument(en)",
            confidence=0.9
        ))
    
    return SemanticError(
        error_code=ErrorCode.WRONG_NUMBER_OF_ARGUMENTS,
        message=f"Functie '{func_name}' verwachtte {expected} argument(en), maar kreeg {found}",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines
    )


def redeclaration_error(
    name: str,
    location: SourceLocation,
    source: Optional[str] = None,
    original_location: Optional[SourceLocation] = None
) -> SemanticError:
    """Create a redeclaration error"""
    source_lines = build_source_context(source, location) if source else []
    
    help_text = f"'{name}' is al gedeclareerd"
    if original_location:
        help_text += f" op {original_location}"
    
    return SemanticError(
        error_code=ErrorCode.REDECLARATION,
        message=f"'{name}' is al gedeclareerd",
        location=location,
        severity="error",
        suggestions=[
            ErrorSuggestion(
                message="Kies een andere naam",
                confidence=0.8
            ),
            ErrorSuggestion(
                message="Of gebruik de bestaande variabele",
                confidence=0.7
            )
        ],
        source_lines=source_lines,
        help_text=help_text
    )


def division_by_zero_error(
    location: SourceLocation,
    source: Optional[str] = None
) -> RuntimeError:
    """Create a division by zero error"""
    source_lines = build_source_context(source, location) if source else []
    
    return RuntimeError(
        error_code=ErrorCode.DIVISION_BY_ZERO,
        message="Delen door nul is niet toegestaan",
        location=location,
        severity="error",
        source_lines=source_lines,
        suggestions=[
            ErrorSuggestion(
                message="Controleer of de deler nul kan zijn",
                confidence=0.9
            ),
            ErrorSuggestion(
                message="Voeg een check toe: als deler != 0",
                confidence=0.85
            )
        ]
    )


def index_out_of_bounds_error(
    index: int,
    size: int,
    location: SourceLocation,
    source: Optional[str] = None
) -> RuntimeError:
    """Create an index out of bounds error"""
    source_lines = build_source_context(source, location) if source else []
    
    suggestions = []
    if size > 0:
        suggestions.append(ErrorSuggestion(
            message=f"Geldige indices: 0 tot {size - 1}",
            confidence=0.9
        ))
    else:
        suggestions.append(ErrorSuggestion(
            message="De lijst is leeg",
            confidence=0.9
        ))
    
    return RuntimeError(
        error_code=ErrorCode.INDEX_OUT_OF_BOUNDS,
        message=f"Index {index} is buiten bereik (grootte: {size})",
        location=location,
        severity="error",
        suggestions=suggestions,
        source_lines=source_lines
    )


def cannot_infer_type_error(
    expression: str,
    location: SourceLocation,
    source: Optional[str] = None
) -> TypeError_:
    """Create a type inference error"""
    source_lines = build_source_context(source, location) if source else []
    
    return TypeError_(
        error_code=ErrorCode.CANNOT_INFER_TYPE,
        message=f"Kan type niet afleiden voor expressie: {expression}",
        location=location,
        severity="error",
        suggestions=[
            ErrorSuggestion(
                message="Voeg een expliciet type toe",
                confidence=0.9
            ),
            ErrorSuggestion(
                message="Of geef meer context voor type inference",
                confidence=0.8
            )
        ],
        source_lines=source_lines,
        help_text="Noodle kan het type van deze expressie niet automatisch bepalen"
    )


# ============================================================================
# ERROR REPORTER
# ============================================================================

class ErrorReporter:
    """
    Collects and formats compilation errors.
    
    Usage:
        reporter = ErrorReporter()
        reporter.add_error(error)
        
        if reporter.has_errors():
            print(reporter.format_errors())
    """
    
    def __init__(self, max_errors: int = 100):
        self.errors: List[NoodleError] = []
        self.warnings: List[NoodleError] = []
        self.max_errors = max_errors
    
    def add_error(self, error: NoodleError) -> None:
        """Add an error to the reporter"""
        # Skip string errors - they can't be processed
        if isinstance(error, str):
            return
        if error.severity == "warning":
            if len(self.warnings) < self.max_errors:
                self.warnings.append(error)
        else:
            if len(self.errors) < self.max_errors:
                self.errors.append(error)
    
    def has_errors(self) -> bool:
        """Check if any errors were reported"""
        return len(self.errors) > 0
    
    def has_warnings(self) -> bool:
        """Check if any warnings were reported"""
        return len(self.warnings) > 0
    
    def error_count(self) -> int:
        """Get the number of errors"""
        return len(self.errors)
    
    def warning_count(self) -> int:
        """Get the number of warnings"""
        return len(self.warnings)
    
    def format_errors(self) -> str:
        """Format all errors for display"""
        lines = []
        lines.append(f"\n{'='*60}")
        lines.append(f"Compilatie mislukt met {self.error_count()} fout(en)")
        if self.has_warnings():
            lines.append(f"en {self.warning_count()} waarschuwing(en)")
        lines.append(f"{'='*60}\n")
        
        for i, error in enumerate(self.errors, 1):
            lines.append(f"\nFout {i}/{self.error_count()}:")
            lines.append(str(error))
            lines.append("")
        
        if self.has_warnings():
            lines.append(f"\n{'~'*60}")
            lines.append("Waarschuwingen:")
            lines.append(f"{'~'*60}\n")
            for i, warning in enumerate(self.warnings, 1):
                lines.append(f"\nWaarschuwing {i}/{self.warning_count()}:")
                lines.append(str(warning))
                lines.append("")
        
        return "\n".join(lines)
    
    def to_dict(self) -> Dict[str, Any]:
        """Convert all errors to dictionary format"""
        return {
            "error_count": self.error_count(),
            "warning_count": self.warning_count(),
            "errors": [error.to_dict() for error in self.errors],
            "warnings": [warning.to_dict() for warning in self.warnings]
        }
    
    def clear(self) -> None:
        """Clear all errors and warnings"""
        self.errors.clear()
        self.warnings.clear()


# ============================================================================
# LEGACY COMPATIBILITY
# ============================================================================

class CompilationError(Exception):
    """
    Legacy error class for backward compatibility.
    Wraps NoodleError for existing code.
    """
    
    def __init__(self, location: SourceLocation, message: str, severity: str = "error"):
        # Create a generic NoodleError
        self.noodle_error = NoodleError(
            error_code=ErrorCode.INVALID_SYNTAX,
            message=message,
            location=location,
            severity=severity
        )
        super().__init__(str(self.noodle_error))


# Export commonly used items
__all__ = [
    # Enums
    'ErrorCode',
    'DUTCH_MESSAGES',
    
    # Error classes
    'NoodleError',
    'LexerError',
    'ParserError',
    'SemanticError',
    'RuntimeError',
    'FFIError',
    'TypeError_',
    'CompilationError',
    
    # Data classes
    'SourceLocation',
    'ErrorSuggestion',
    'SourceLine',
    
    # Utilities
    'build_source_context',
    'find_similar_keywords',
    'suggest_missing_token',
    
    # Convenience functions
    'unexpected_character_error',
    'unterminated_string_error',
    'invalid_escape_sequence_error',
    'invalid_number_error',
    'unexpected_token_error',
    'expected_identifier_error',
    'missing_semicolon_error',
    'missing_brace_error',
    'undefined_variable_error',
    'undefined_function_error',
    'type_mismatch_error',
    'wrong_number_of_arguments_error',
    'redeclaration_error',
    'division_by_zero_error',
    'index_out_of_bounds_error',
    'cannot_infer_type_error',
    
    # Reporter
    'ErrorReporter',
]
