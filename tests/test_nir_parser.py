# -*- coding: utf-8 -*-
"""
Comprehensive unit tests for NIR Parser

Target: >=70% coverage of noodlecore/nir/parser.py

Focus areas:
- NIR syntax parsing
- Token handling
- AST generation for NIR
- Error recovery
- Edge cases (nested structures)
"""

import pytest
from noodlecore.nir.parser import (
    NIRLexer,
    NIRParser,
    TokenType,
    Token,
    parse_nir,
    tokenize_nir,
    KEYWORDS,
    # AST types
    Type,
    PrimitiveType,
    TensorType,
    FunctionType,
    Operand,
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
    SIMDOp,
    Block,
    Function,
    Module,
)

# ==============================================================================
# LEXER TESTS - Token Handling
# ==============================================================================

class TestNIRLexerBasics:
    """Test basic lexer functionality."""

    def test_lexer_init(self):
        """Test lexer initialization."""
        lexer = NIRLexer("")
        assert lexer.source == ""
        assert lexer.pos == 0
        assert lexer.line == 1
        assert lexer.column == 1
        assert lexer.tokens == []

    def test_lexer_empty_source(self):
        """Test tokenizing empty source."""
        lexer = NIRLexer("")
        tokens = lexer.tokenize()
        assert len(tokens) == 1
        assert tokens[0].type == TokenType.EOF

    def test_lexer_whitespace_only(self):
        """Test tokenizing whitespace only."""
        lexer = NIRLexer("   \t   \r   ")
        tokens = lexer.tokenize()
        assert len(tokens) == 1
        assert tokens[0].type == TokenType.EOF

    def test_lexer_peek_no_offset(self):
        """Test peek without offset."""
        lexer = NIRLexer("abc")
        assert lexer.peek() == "a"
        assert lexer.pos == 0  # Position unchanged

    def test_lexer_peek_with_offset(self):
        """Test peek with offset."""
        lexer = NIRLexer("abc")
        assert lexer.peek(1) == "b"
        assert lexer.peek(2) == "c"
        assert lexer.peek(3) is None

    def test_lexer_peek_beyond_end(self):
        """Test peek beyond source end."""
        lexer = NIRLexer("a")
        assert lexer.peek(10) is None

    def test_lexer_advance(self):
        """Test advancing through source."""
        lexer = NIRLexer("abc")
        assert lexer.advance() == "a"
        assert lexer.pos == 1
        assert lexer.column == 2
        assert lexer.advance() == "b"
        assert lexer.advance() == "c"
        assert lexer.advance() is None

    def test_lexer_advance_newline(self):
        """Test advance with newline updates line/column."""
        lexer = NIRLexer("a\nb")
        lexer.advance()  # 'a'
        assert lexer.line == 1
        assert lexer.column == 2
        lexer.advance()  # '\n'
        assert lexer.line == 2
        assert lexer.column == 1

class TestNIRLexerNumbers:
    """Test number tokenization."""

    def test_tokenize_single_digit(self):
        """Test single digit integer."""
        tokens = tokenize_nir("5")
        assert tokens[0].type == TokenType.INTEGER
        assert tokens[0].value == "5"

    def test_tokenize_multi_digit_integer(self):
        """Test multi-digit integer."""
        tokens = tokenize_nir("12345")
        assert tokens[0].type == TokenType.INTEGER
        assert tokens[0].value == "12345"

    def test_tokenize_zero(self):
        """Test zero."""
        tokens = tokenize_nir("0")
        assert tokens[0].type == TokenType.INTEGER
        assert tokens[0].value == "0"

    def test_tokenize_float(self):
        """Test floating point number."""
        tokens = tokenize_nir("3.14")
        assert tokens[0].type == TokenType.FLOAT
        assert tokens[0].value == "3.14"

    def test_tokenize_float_leading_zero(self):
        """Test float with leading zero."""
        tokens = tokenize_nir("0.5")
        assert tokens[0].type == TokenType.FLOAT
        assert tokens[0].value == "0.5"

    def test_tokenize_multiple_numbers(self):
        """Test multiple numbers."""
        tokens = tokenize_nir("42 3.14 0 99.9")
        assert tokens[0].type == TokenType.INTEGER
        assert tokens[0].value == "42"
        assert tokens[1].type == TokenType.FLOAT
        assert tokens[1].value == "3.14"
        assert tokens[2].type == TokenType.INTEGER
        assert tokens[2].value == "0"
        assert tokens[3].type == TokenType.FLOAT
        assert tokens[3].value == "99.9"

    def test_tokenize_float_not_trailing_dot(self):
        """Test that trailing dot doesn't create float."""
        tokens = tokenize_nir("42.")
        # The lexer should tokenize 42 as integer, then . as DOT
        assert tokens[0].type == TokenType.INTEGER
        assert tokens[0].value == "42"
        assert tokens[1].type == TokenType.DOT

class TestNIRLexerIdentifiers:
    """Test identifier and keyword tokenization."""

    def test_tokenize_simple_identifier(self):
        """Test simple identifier."""
        tokens = tokenize_nir("foo")
        assert tokens[0].type == TokenType.IDENTIFIER
        assert tokens[0].value == "foo"

    def test_tokenize_identifier_with_underscore(self):
        """Test identifier with underscore."""
        tokens = tokenize_nir("_foo_bar")
        assert tokens[0].type == TokenType.IDENTIFIER
        assert tokens[0].value == "_foo_bar"

    def test_tokenize_identifier_with_numbers(self):
        """Test identifier containing numbers."""
        tokens = tokenize_nir("var123")
        assert tokens[0].type == TokenType.IDENTIFIER
        assert tokens[0].value == "var123"

    def test_tokenize_identifier_with_dot(self):
        """Test identifier containing dot."""
        tokens = tokenize_nir("icmp.gt")
        assert tokens[0].type == TokenType.IDENTIFIER
        assert tokens[0].value == "icmp.gt"

    def test_tokenize_keyword_define(self):
        """Test 'define' keyword."""
        tokens = tokenize_nir("define")
        assert tokens[0].type == TokenType.DEFINE

    def test_tokenize_keyword_entry(self):
        """Test 'entry' keyword."""
        tokens = tokenize_nir("entry")
        assert tokens[0].type == TokenType.ENTRY

    def test_tokenize_keyword_ret(self):
        """Test 'ret' keyword."""
        tokens = tokenize_nir("ret")
        assert tokens[0].type == TokenType.RET

    def test_tokenize_keyword_br(self):
        """Test 'br' keyword."""
        tokens = tokenize_nir("br")
        assert tokens[0].type == TokenType.BR

    def test_tokenize_keyword_call(self):
        """Test 'call' keyword."""
        tokens = tokenize_nir("call")
        assert tokens[0].type == TokenType.CALL

    def test_tokenize_keyword_alloc(self):
        """Test 'alloc' keyword."""
        tokens = tokenize_nir("alloc")
        assert tokens[0].type == TokenType.ALLOC

    def test_tokenize_keyword_load(self):
        """Test 'load' keyword."""
        tokens = tokenize_nir("load")
        assert tokens[0].type == TokenType.LOAD

    def test_tokenize_keyword_store(self):
        """Test 'store' keyword."""
        tokens = tokenize_nir("store")
        assert tokens[0].type == TokenType.STORE

    def test_tokenize_keyword_tensor(self):
        """Test 'tensor' keyword."""
        tokens = tokenize_nir("tensor")
        assert tokens[0].type == TokenType.TENSOR

    def test_tokenize_keyword_attn(self):
        """Test 'attn' keyword."""
        tokens = tokenize_nir("attn")
        assert tokens[0].type == TokenType.ATTN

    def test_tokenize_keyword_norm(self):
        """Test 'norm' keyword."""
        tokens = tokenize_nir("norm")
        assert tokens[0].type == TokenType.NORM

    def test_tokenize_keyword_act(self):
        """Test 'act' keyword."""
        tokens = tokenize_nir("act")
        assert tokens[0].type == TokenType.ACT

    def test_tokenize_keyword_simd(self):
        """Test 'simd' keyword."""
        tokens = tokenize_nir("simd")
        assert tokens[0].type == TokenType.SIMD

    def test_tokenize_type_keywords(self):
        """Test all type keywords."""
        type_keywords = [
            ("i8", TokenType.I8),
            ("i16", TokenType.I16),
            ("i32", TokenType.I32),
            ("i64", TokenType.I64),
            ("f16", TokenType.F16),
            ("f32", TokenType.F32),
            ("f64", TokenType.F64),
            ("bool", TokenType.BOOL),
            ("void", TokenType.VOID),
            ("fn", TokenType.FN),
        ]
        for kw, expected_type in type_keywords:
            tokens = tokenize_nir(kw)
            assert tokens[0].type == expected_type, f"Failed for keyword: {kw}"

class TestNIRLexerOperators:
    """Test operator tokenization."""

    def test_tokenize_arrow(self):
        """Test arrow operator."""
        tokens = tokenize_nir("->")
        assert tokens[0].type == TokenType.ARROW
        assert tokens[0].value == "->"

    def test_tokenize_comma(self):
        """Test comma."""
        tokens = tokenize_nir(",")
        assert tokens[0].type == TokenType.COMMA

    def test_tokenize_parens(self):
        """Test parentheses."""
        tokens = tokenize_nir("()")
        assert tokens[0].type == TokenType.LPAREN
        assert tokens[1].type == TokenType.RPAREN

    def test_tokenize_brackets(self):
        """Test square brackets."""
        tokens = tokenize_nir("[]")
        assert tokens[0].type == TokenType.LBRACKET
        assert tokens[1].type == TokenType.RBRACKET

    def test_tokenize_braces(self):
        """Test curly braces."""
        tokens = tokenize_nir("{}")
        assert tokens[0].type == TokenType.LBRACE
        assert tokens[1].type == TokenType.RBRACE

    def test_tokenize_equals(self):
        """Test equals sign."""
        tokens = tokenize_nir("=")
        assert tokens[0].type == TokenType.EQUALS

    def test_tokenize_percent(self):
        """Test percent sign."""
        tokens = tokenize_nir("%")
        assert tokens[0].type == TokenType.PERCENT

    def test_tokenize_at(self):
        """Test at sign."""
        tokens = tokenize_nir("@")
        assert tokens[0].type == TokenType.AT

    def test_tokenize_colon(self):
        """Test colon."""
        tokens = tokenize_nir(":")
        assert tokens[0].type == TokenType.COLON

    def test_tokenize_angle_brackets(self):
        """Test angle brackets."""
        tokens = tokenize_nir("<>")
        assert tokens[0].type == TokenType.LT
        assert tokens[1].type == TokenType.GT

    def test_tokenize_dot(self):
        """Test dot."""
        tokens = tokenize_nir(".")
        assert tokens[0].type == TokenType.DOT

    def test_tokenize_question(self):
        """Test question mark."""
        tokens = tokenize_nir("?")
        assert tokens[0].type == TokenType.QUESTION

    def test_tokenize_star_as_identifier(self):
        """Test star is tokenized as identifier."""
        tokens = tokenize_nir("*")
        assert tokens[0].type == TokenType.IDENTIFIER
        assert tokens[0].value == "*"

    def test_tokenize_minus_as_identifier(self):
        """Test minus is tokenized as identifier."""
        tokens = tokenize_nir(" - ")
        assert tokens[0].type == TokenType.IDENTIFIER
        assert tokens[0].value == "-"

class TestNIRLexerStrings:
    """Test string literal tokenization."""

    def test_tokenize_empty_string(self):
        """Test empty string."""
        tokens = tokenize_nir('""')
        assert tokens[0].type == TokenType.STRING
        assert tokens[0].value == '""'

    def test_tokenize_simple_string(self):
        """Test simple string."""
        tokens = tokenize_nir('"hello"')
        assert tokens[0].type == TokenType.STRING
        assert tokens[0].value == '"hello"'

    def test_tokenize_string_with_spaces(self):
        """Test string with spaces."""
        tokens = tokenize_nir('"hello world"')
        assert tokens[0].type == TokenType.STRING
        assert tokens[0].value == '"hello world"'

    def test_tokenize_unclosed_string(self):
        """Test unclosed string (lexer doesn't error, just ends)."""
        tokens = tokenize_nir('"hello')
        assert tokens[0].type == TokenType.STRING
        assert tokens[0].value == '"hello'

class TestNIRLexerComments:
    """Test comment handling."""

    def test_tokenize_line_comment(self):
        """Test line comment."""
        tokens = tokenize_nir("; this is a comment\n42")
        # Comment is skipped
        assert tokens[0].type == TokenType.NEWLINE
        assert tokens[1].type == TokenType.INTEGER
        assert tokens[1].value == "42"

    def test_tokenize_comment_at_end(self):
        """Test comment at end of source."""
        tokens = tokenize_nir("42 ; comment")
        assert tokens[0].type == TokenType.INTEGER
        assert tokens[1].type == TokenType.EOF

    def test_tokenize_multiple_comments(self):
        """Test multiple comments."""
        tokens = tokenize_nir("; comment 1\n; comment 2\n42")
        assert tokens[0].type == TokenType.NEWLINE
        assert tokens[1].type == TokenType.NEWLINE
        assert tokens[2].type == TokenType.INTEGER

class TestNIRLexerNewlines:
    """Test newline handling."""

    def test_tokenize_single_newline(self):
        """Test single newline."""
        tokens = tokenize_nir("\n")
        assert tokens[0].type == TokenType.NEWLINE

    def test_tokenize_multiple_newlines(self):
        """Test multiple newlines."""
        tokens = tokenize_nir("\n\n\n")
        assert tokens[0].type == TokenType.NEWLINE
        assert tokens[1].type == TokenType.NEWLINE
        assert tokens[2].type == TokenType.NEWLINE

    def test_newline_line_counting(self):
        """Test line counting with newlines."""
        lexer = NIRLexer("a\nb\nc")
        tokens = lexer.tokenize()
        # Find 'a', 'b', 'c' tokens and check their line numbers
        a_token = next(t for t in tokens if t.value == "a")
        b_token = next(t for t in tokens if t.value == "b")
        c_token = next(t for t in tokens if t.value == "c")
        assert a_token.line == 1
        assert b_token.line == 2
        assert c_token.line == 3

class TestNIRLexerErrors:
    """Test lexer error handling."""

    def test_error_unexpected_character(self):
        """Test error on unexpected character."""
        lexer = NIRLexer("#")
        with pytest.raises(SyntaxError) as exc_info:
            lexer.tokenize()
        assert "Unexpected character" in str(exc_info.value)
        assert "#" in str(exc_info.value)

class TestTokenRepr:
    """Test Token representation."""

    def test_token_repr(self):
        """Test token __repr__ method."""
        token = Token(TokenType.INTEGER, "42", 1, 5)
        repr_str = repr(token)
        assert "Token" in repr_str
        assert "INTEGER" in repr_str
        assert "42" in repr_str

# ==============================================================================
# PARSER TESTS - AST Generation
# ==============================================================================

class TestNIRParserBasics:
    """Test basic parser functionality."""

    def test_parser_init_with_tokens(self):
        """Test parser initialization with token list."""
        tokens = tokenize_nir("42")
        parser = NIRParser(tokens)
        assert parser.tokens == tokens
        assert parser.pos == 0

    def test_parser_init_with_string(self):
        """Test parser initialization with source string."""
        parser = NIRParser("42")
        assert len(parser.tokens) > 0
        assert parser.tokens[0].type == TokenType.INTEGER

    def test_parser_init_with_none(self):
        """Test parser initialization with None."""
        parser = NIRParser(None)
        assert len(parser.tokens) == 1
        assert parser.tokens[0].type == TokenType.EOF

    def test_parser_current(self):
        """Test current token access."""
        parser = NIRParser("42")
        assert parser.current().type == TokenType.INTEGER

    def test_parser_current_at_end(self):
        """Test current at end returns last token."""
        parser = NIRParser("42")
        parser.advance()
        assert parser.current().type == TokenType.EOF

    def test_parser_peek(self):
        """Test peek token access."""
        parser = NIRParser("42 43")
        assert parser.peek().type == TokenType.INTEGER
        assert parser.peek(1).type == TokenType.INTEGER
        assert parser.peek(1).value == "43"

    def test_parser_peek_beyond_end(self):
        """Test peek beyond end returns EOF."""
        parser = NIRParser("42")
        assert parser.peek(10).type == TokenType.EOF

    def test_parser_advance(self):
        """Test advance method."""
        parser = NIRParser("42 43")
        token = parser.advance()
        assert token.type == TokenType.INTEGER
        assert token.value == "42"
        assert parser.pos == 1

    def test_parser_expect_success(self):
        """Test expect with matching type."""
        parser = NIRParser("42")
        token = parser.expect(TokenType.INTEGER)
        assert token.value == "42"

    def test_parser_expect_failure(self):
        """Test expect with non-matching type."""
        parser = NIRParser("42")
        with pytest.raises(SyntaxError) as exc_info:
            parser.expect(TokenType.FLOAT)
        assert "Expected FLOAT" in str(exc_info.value)

    def test_parser_skip_newlines(self):
        """Test skipping newlines."""
        parser = NIRParser("\n\n42")
        parser.skip_newlines()
        assert parser.current().type == TokenType.INTEGER

    def test_parser_parse_method(self):
        """Test parse convenience method."""
        parser = NIRParser("")
        module = parser.parse("define @foo() -> void { entry: }")
        assert len(module.functions) == 1
        assert module.functions[0].name == "foo"

class TestParseType:
    """Test type parsing."""

    def test_parse_primitive_i32(self):
        """Test parsing i32 type."""
        parser = NIRParser("i32")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, PrimitiveType)
        assert type_obj.name == "i32"

    def test_parse_primitive_f64(self):
        """Test parsing f64 type."""
        parser = NIRParser("f64")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, PrimitiveType)
        assert type_obj.name == "f64"

    def test_parse_primitive_bool(self):
        """Test parsing bool type."""
        parser = NIRParser("bool")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, PrimitiveType)
        assert type_obj.name == "bool"

    def test_parse_primitive_void(self):
        """Test parsing void type."""
        parser = NIRParser("void")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, PrimitiveType)
        assert type_obj.name == "void"

    def test_parse_all_primitive_types(self):
        """Test parsing all primitive types."""
        types = ["i8", "i16", "i32", "i64", "f16", "f32", "f64", "bool", "void"]
        for t in types:
            parser = NIRParser(t)
            type_obj = parser.parse_type()
            assert isinstance(type_obj, PrimitiveType), f"Failed for type: {t}"
            assert type_obj.name == t

    def test_parse_tensor_type_with_fixed_shape(self):
        """Test parsing tensor type with fixed shape."""
        parser = NIRParser("tensor<f32, [128, 64]>")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, TensorType)
        assert type_obj.element_type == "f32"
        assert type_obj.shape == [128, 64]

    def test_parse_tensor_type_with_dynamic_dim(self):
        """Test parsing tensor type with dynamic dimension."""
        parser = NIRParser("tensor<f32, [?, 64]>")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, TensorType)
        assert type_obj.shape[0] == -1  # Dynamic dimension
        assert type_obj.shape[1] == 64

    def test_parse_tensor_type_with_named_dim(self):
        """Test parsing tensor type with named dimension."""
        parser = NIRParser("tensor<f32, [batch, heads]>")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, TensorType)
        assert type_obj.shape == ["batch", "heads"]

    def test_parse_tensor_type_mixed_shape(self):
        """Test parsing tensor type with mixed shape."""
        parser = NIRParser("tensor<f32, [batch, 128, ?>")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, TensorType)
        assert type_obj.shape == ["batch", 128, -1]

    def test_parse_type_error(self):
        """Test parse_type error on invalid type."""
        parser = NIRParser("invalid_type")
        with pytest.raises(SyntaxError) as exc_info:
            parser.parse_type()
        assert "Expected type" in str(exc_info.value)

class TestParseOperand:
    """Test operand parsing."""

    def test_parse_register_operand(self):
        """Test parsing register operand."""
        parser = NIRParser("%var")
        operand = parser.parse_operand()
        assert isinstance(operand, Operand)
        assert operand.name == "%var"

    def test_parse_identifier_operand(self):
        """Test parsing identifier operand."""
        parser = NIRParser("foo")
        operand = parser.parse_operand()
        assert operand.name == "foo"

    def test_parse_integer_operand(self):
        """Test parsing integer operand."""
        parser = NIRParser("42")
        operand = parser.parse_operand()
        assert operand.name == "42"

    def test_parse_float_operand(self):
        """Test parsing float operand."""
        parser = NIRParser("3.14")
        operand = parser.parse_operand()
        assert operand.name == "3.14"

    def test_parse_operand_error(self):
        """Test parse_operand error on invalid operand."""
        parser = NIRParser(",")
        with pytest.raises(SyntaxError) as exc_info:
            parser.parse_operand()
        assert "Expected operand" in str(exc_info.value)

class TestParseInstructions:
    """Test instruction parsing."""

    def test_parse_ret_with_value(self):
        """Test parsing return with value."""
        parser = NIRParser("ret %result")
        inst = parser.parse_instruction()
        assert isinstance(inst, RetOp)
        assert inst.value.name == "%result"

    def test_parse_ret_void(self):
        """Test parsing void return."""
        parser = NIRParser("ret")
        inst = parser.parse_instruction()
        assert isinstance(inst, RetOp)
        assert inst.value is None

    def test_parse_branch_simple(self):
        """Test parsing simple branch."""
        parser = NIRParser("br label")
        inst = parser.parse_instruction()
        assert isinstance(inst, BranchOp)
        assert inst.target == "label"

    def test_parse_branch_with_label_keyword(self):
        """Test parsing branch with 'label' keyword."""
        parser = NIRParser("br label target")
        inst = parser.parse_instruction()
        assert isinstance(inst, BranchOp)
        assert inst.target == "target"

    def test_parse_conditional_branch(self):
        """Test parsing conditional branch."""
        parser = NIRParser("br(%cond, then_block, else_block)")
        inst = parser.parse_instruction()
        assert isinstance(inst, ConditionalBranchOp)
        assert inst.condition.name == "%cond"
        assert inst.true_target == "then_block"
        assert inst.false_target == "else_block"

    def test_parse_br_cond_pattern(self):
        """Test parsing br.cond pattern."""
        parser = NIRParser("br.cond %cond, then_block, else_block")
        inst = parser.parse_instruction()
        assert isinstance(inst, ConditionalBranchOp)
        assert inst.condition.name == "%cond"
        assert inst.true_target == "then_block"
        assert inst.false_target == "else_block"

    def test_parse_call_no_result(self):
        """Test parsing call without result."""
        parser = NIRParser("call @foo(%a, %b)")
        inst = parser.parse_instruction()
        assert isinstance(inst, CallOp)
        assert inst.result is None
        assert inst.func == "foo"
        assert len(inst.args) == 2

    def test_parse_call_with_result(self):
        """Test parsing call with result assignment."""
        parser = NIRParser("%result = call @foo(%a)")
        inst = parser.parse_instruction()
        assert isinstance(inst, CallOp)
        assert inst.result == "%result"
        assert inst.func == "foo"
        assert inst.args[0].name == "%a"

    def test_parse_call_without_at(self):
        """Test parsing call without @ symbol."""
        parser = NIRParser("call foo(%a)")
        inst = parser.parse_instruction()
        assert isinstance(inst, CallOp)
        assert inst.func == "foo"

    def test_parse_alloc_size_based(self):
        """Test parsing size-based allocation."""
        parser = NIRParser("alloc 4")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.result is None
        assert inst.size == 4

    def test_parse_alloc_type_based_i32(self):
        """Test parsing type-based allocation (i32)."""
        parser = NIRParser("alloc i32")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 4  # i32 = 4 bytes

    def test_parse_alloc_type_based_i64(self):
        """Test parsing type-based allocation (i64)."""
        parser = NIRParser("alloc i64")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 8  # i64 = 8 bytes

    def test_parse_alloc_type_based_f32(self):
        """Test parsing type-based allocation (f32)."""
        parser = NIRParser("alloc f32")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 4  # f32 = 4 bytes

    def test_parse_alloc_type_based_f64(self):
        """Test parsing type-based allocation (f64)."""
        parser = NIRParser("alloc f64")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 8  # f64 = 8 bytes

    def test_parse_alloc_type_based_bool(self):
        """Test parsing type-based allocation (bool)."""
        parser = NIRParser("alloc bool")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 1  # bool = 1 byte

    def test_parse_alloc_type_based_i8(self):
        """Test parsing type-based allocation (i8)."""
        parser = NIRParser("alloc i8")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 1  # i8 = 1 byte

    def test_parse_alloc_type_based_i16(self):
        """Test parsing type-based allocation (i16)."""
        parser = NIRParser("alloc i16")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 2  # i16 = 2 bytes

    def test_parse_alloc_type_based_f16(self):
        """Test parsing type-based allocation (f16)."""
        parser = NIRParser("alloc f16")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.size == 2  # f16 = 2 bytes

    def test_parse_alloc_with_result(self):
        """Test parsing allocation with result assignment."""
        parser = NIRParser("%ptr = alloc 4")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.result == "%ptr"
        assert inst.size == 4

    def test_parse_alloc_type_with_result(self):
        """Test parsing type-based allocation with result."""
        parser = NIRParser("%ptr = alloc i32")
        inst = parser.parse_instruction()
        assert isinstance(inst, AllocOp)
        assert inst.result == "%ptr"
        assert inst.size == 4

    def test_parse_load(self):
        """Test parsing load instruction."""
        parser = NIRParser("load %ptr")
        inst = parser.parse_instruction()
        assert isinstance(inst, LoadOp)
        assert inst.result is None
        assert inst.ptr == "%ptr"

    def test_parse_load_with_result(self):
        """Test parsing load with result."""
        parser = NIRParser("%val = load %ptr")
        inst = parser.parse_instruction()
        assert isinstance(inst, LoadOp)
        assert inst.result == "%val"
        assert inst.ptr == "%ptr"

    def test_parse_store(self):
        """Test parsing store instruction."""
        parser = NIRParser("store %ptr, %val")
        inst = parser.parse_instruction()
        assert isinstance(inst, StoreOp)
        assert inst.ptr.name == "%ptr"
        assert inst.value.name == "%val"

    def test_parse_store_with_result(self):
        """Test parsing store with result (unusual but handled)."""
        parser = NIRParser("%x = store %ptr, %val")
        inst = parser.parse_instruction()
        assert isinstance(inst, StoreOp)

    def test_parse_binary_op(self):
        """Test parsing binary operation."""
        parser = NIRParser("%result = add %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, BinaryOp)
        assert inst.result == "%result"
        assert inst.op == "add"
        assert inst.left.name == "%a"
        assert inst.right.name == "%b"

    def test_parse_icmp_standalone(self):
        """Test parsing standalone icmp operation."""
        parser = NIRParser("icmp.gt %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, BinaryOp)
        assert inst.op == "icmp.gt"
        assert inst.left.name == "%a"
        assert inst.right.name == "%b"

    def test_parse_icmp_with_result(self):
        """Test parsing icmp with result assignment."""
        parser = NIRParser("%cmp = icmp.lt %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, BinaryOp)
        assert inst.result == "%cmp"
        assert inst.op == "icmp.lt"

    def test_parse_icmp_eq(self):
        """Test parsing icmp.eq."""
        parser = NIRParser("%cmp = icmp.eq %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, BinaryOp)
        assert inst.op == "icmp.eq"

    def test_parse_icmp_le(self):
        """Test parsing icmp.le."""
        parser = NIRParser("icmp.le %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, BinaryOp)
        assert inst.op == "icmp.le"

    def test_parse_icmp_ge(self):
        """Test parsing icmp.ge."""
        parser = NIRParser("icmp.ge %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, BinaryOp)
        assert inst.op == "icmp.ge"

    def test_parse_icmp_ne(self):
        """Test parsing icmp.ne."""
        parser = NIRParser("icmp.ne %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, BinaryOp)
        assert inst.op == "icmp.ne"

    def test_parse_tensor_dot_op(self):
        """Test parsing tensor.dot operation."""
        parser = NIRParser("tensor.matmul(%a, %b)")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.result is None
        assert inst.op == "matmul"
        assert len(inst.args) == 2

    def test_parse_tensor_op_with_result(self):
        """Test parsing tensor operation with result."""
        parser = NIRParser("%result = tensor.add(%a, %b)")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.result == "%result"
        assert inst.op == "add"

    def test_parse_tensor_standalone_pattern(self):
        """Test parsing tensor.X standalone pattern."""
        parser = NIRParser("tensor.matmul %a, %b")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.op == "matmul"

    def test_parse_tensor_reshape(self):
        """Test parsing tensor.reshape."""
        parser = NIRParser("%reshaped = tensor.reshape(%x, 1, 2)")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.op == "reshape"
        assert len(inst.args) == 3

    def test_parse_simd_dot_op(self):
        """Test parsing simd.dot operation."""
        parser = NIRParser("simd.add(%a, %b)")
        inst = parser.parse_instruction()
        assert isinstance(inst, SIMDOp)
        assert inst.result is None
        assert inst.op == "add"

    def test_parse_simd_op_with_result(self):
        """Test parsing simd operation with result."""
        parser = NIRParser("%result = simd.mul(%a, %b)")
        inst = parser.parse_instruction()
        assert isinstance(inst, SIMDOp)
        assert inst.result == "%result"
        assert inst.op == "mul"

    def test_parse_simd_standalone_pattern(self):
        """Test parsing simd.X standalone pattern."""
        parser = NIRParser("simd.add(%a, %b)")
        inst = parser.parse_instruction()
        assert isinstance(inst, SIMDOp)
        assert inst.op == "add"

    def test_parse_simd_dot(self):
        """Test parsing simd.dot operation."""
        parser = NIRParser("%dot = simd.dot(%a, %b)")
        inst = parser.parse_instruction()
        assert isinstance(inst, SIMDOp)
        assert inst.op == "dot"

    def test_parse_attn_standalone(self):
        """Test parsing attn.X standalone pattern."""
        parser = NIRParser("attn.scaled_dot %q, %k, %v")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.op == "attn.scaled_dot"
        assert len(inst.args) == 3

    def test_parse_attn_with_result(self):
        """Test parsing attn.X with result."""
        parser = NIRParser("%attn = attn.multi_head %q, %k, %v")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.result == "%attn"
        assert inst.op == "attn.multi_head"

    def test_parse_act_standalone(self):
        """Test parsing act.X standalone pattern."""
        parser = NIRParser("act.relu %x")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.op == "act.relu"

    def test_parse_act_with_result(self):
        """Test parsing act.X with result."""
        parser = NIRParser("%activated = act.gelu %x")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.result == "%activated"
        assert inst.op == "act.gelu"

    def test_parse_act_softmax_with_dim(self):
        """Test parsing act.softmax with dim parameter."""
        parser = NIRParser("act.softmax %x, dim=-1")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.op == "act.softmax"

    def test_parse_norm_standalone(self):
        """Test parsing norm.X standalone pattern."""
        parser = NIRParser("norm.layer %x")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.op == "norm.layer"

    def test_parse_norm_with_result(self):
        """Test parsing norm.X with result."""
        parser = NIRParser("%normalized = norm.batch %x")
        inst = parser.parse_instruction()
        assert isinstance(inst, TensorOp)
        assert inst.result == "%normalized"
        assert inst.op == "norm.batch"

class TestParseBlock:
    """Test block parsing."""

    def test_parse_simple_block(self):
        """Test parsing simple block."""
        parser = NIRParser("entry:\nret")
        block = parser.parse_block()
        assert block.label == "entry"
        assert len(block.instructions) == 1
        assert isinstance(block.instructions[0], RetOp)

    def test_parse_block_with_multiple_instructions(self):
        """Test parsing block with multiple instructions."""
        parser = NIRParser("entry:\n%a = add %b, %c\nret %a")
        block = parser.parse_block()
        assert block.label == "entry"
        assert len(block.instructions) == 2

    def test_parse_block_entry_keyword(self):
        """Test parsing block with 'entry' keyword as label."""
        parser = NIRParser("entry:\nret")
        block = parser.parse_block()
        assert block.label == "entry"

    def test_parse_block_label_error(self):
        """Test block parsing error without label."""
        parser = NIRParser("ret")
        with pytest.raises(SyntaxError) as exc_info:
            parser.parse_block()
        assert "Expected block label" in str(exc_info.value)

class TestParseFunction:
    """Test function parsing."""

    def test_parse_simple_function(self):
        """Test parsing simple function."""
        parser = NIRParser("define @foo() -> void { entry: ret }")
        func = parser.parse_function()
        assert func.name == "foo"
        assert len(func.params) == 0
        assert isinstance(func.return_type, PrimitiveType)
        assert func.return_type.name == "void"
        assert len(func.blocks) == 1

    def test_parse_function_with_params_current_syntax(self):
        """Test parsing function with parameters (current syntax)."""
        parser = NIRParser("define @add(%a: i32, %b: i32) -> i32 { entry: ret %a }")
        func = parser.parse_function()
        assert func.name == "add"
        assert len(func.params) == 2
        assert func.params[0][0] == "%a"
        assert func.params[1][0] == "%b"

    def test_parse_function_with_params_legacy_syntax(self):
        """Test parsing function with parameters (legacy syntax)."""
        parser = NIRParser("define @add(i32 %a, i32 %b) -> i32 { entry: ret %a }")
        func = parser.parse_function()
        assert func.name == "add"
        assert len(func.params) == 2

    def test_parse_function_without_at(self):
        """Test parsing function without @ symbol."""
        parser = NIRParser("define foo() -> void { entry: ret }")
        func = parser.parse_function()
        assert func.name == "foo"

    def test_parse_function_with_multiple_blocks(self):
        """Test parsing function with multiple blocks."""
        parser = NIRParser("""
            define @test() -> i32 {
                entry:
                    br loop
                loop:
                    br exit
                exit:
                    ret
            }
        """)
        func = parser.parse_function()
        assert len(func.blocks) == 3
        assert func.blocks[0].label == "entry"
        assert func.blocks[1].label == "loop"
        assert func.blocks[2].label == "exit"

    def test_parse_function_with_tensor_return(self):
        """Test parsing function with tensor return type."""
        parser = NIRParser("define @process() -> tensor<f32, [128, 64]> { entry: ret }")
        func = parser.parse_function()
        assert isinstance(func.return_type, TensorType)
        assert func.return_type.element_type == "f32"

class TestParseModule:
    """Test module parsing."""

    def test_parse_empty_module(self):
        """Test parsing empty module."""
        parser = NIRParser("")
        module = parser.parse_module()
        assert isinstance(module, Module)
        assert len(module.functions) == 0

    def test_parse_module_with_single_function(self):
        """Test parsing module with single function."""
        parser = NIRParser("define @foo() -> void { entry: ret }")
        module = parser.parse_module()
        assert len(module.functions) == 1
        assert module.functions[0].name == "foo"

    def test_parse_module_with_multiple_functions(self):
        """Test parsing module with multiple functions."""
        source = """
            define @foo() -> void { entry: ret }
            define @bar() -> void { entry: ret }
            define @baz() -> void { entry: ret }
        """
        parser = NIRParser(source)
        module = parser.parse_module()
        assert len(module.functions) == 3
        assert module.functions[0].name == "foo"
        assert module.functions[1].name == "bar"
        assert module.functions[2].name == "baz"

    def test_parse_module_skips_non_define(self):
        """Test that parse_module skips non-define tokens."""
        source = "42 define @foo() -> void { entry: ret }"
        parser = NIRParser(source)
        module = parser.parse_module()
        assert len(module.functions) == 1

class TestParseNIRHelper:
    """Test parse_nir helper function."""

    def test_parse_nir_simple(self):
        """Test parse_nir helper with simple source."""
        source = "define @main() -> void { entry: ret }"
        module = parse_nir(source)
        assert isinstance(module, Module)
        assert len(module.functions) == 1

    def test_parse_nir_complex(self):
        """Test parse_nir helper with complex source."""
        source = """
            define @add(%a: i32, %b: i32) -> i32 {
                entry:
                    %result = add %a, %b
                    ret %result
            }
        """
        module = parse_nir(source)
        assert len(module.functions) == 1
        func = module.functions[0]
        assert func.name == "add"
        assert len(func.blocks[0].instructions) == 2

# ==============================================================================
# EDGE CASES - Nested Structures
# ==============================================================================

class TestNestedStructures:
    """Test parsing of nested and complex structures."""

    def test_nested_tensor_operations(self):
        """Test nested tensor operations."""
        source = """
            define @transform(%x: tensor<f32, [?, 64]>) -> tensor<f32, [?, 64]> {
                entry:
                    %norm = norm.layer %x
                    %act = act.relu %norm
                    ret %act
            }
        """
        module = parse_nir(source)
        assert len(module.functions) == 1
        assert len(module.functions[0].blocks[0].instructions) == 3

    def test_complex_attention_pattern(self):
        """Test complex attention pattern."""
        source = """
            define @attention(%q: tensor<f32, [batch, heads, seq, dim]>, 
                              %k: tensor<f32, [batch, heads, seq, dim]>,
                              %v: tensor<f32, [batch, heads, seq, dim]>) 
                -> tensor<f32, [batch, heads, seq, dim]> {
                entry:
                    %attn = attn.scaled_dot %q, %k, %v
                    ret %attn
            }
        """
        module = parse_nir(source)
        assert len(module.functions) == 1
        func = module.functions[0]
        assert len(func.params) == 3

    def test_multiple_simd_operations(self):
        """Test multiple SIMD operations in sequence."""
        source = """
            define @simd_ops(%a: tensor<f32, [128]>, %b: tensor<f32, [128]>) 
                -> tensor<f32, [128]> {
                entry:
                    %add = simd.add(%a, %b)
                    %mul = simd.mul(%add, %a)
                    %dot = simd.dot(%mul, %b)
                    ret %dot
            }
        """
        module = parse_nir(source)
        block = module.functions[0].blocks[0]
        assert len(block.instructions) == 4

    def test_conditional_flow(self):
        """Test conditional control flow."""
        source = """
            define @conditional(%cond: bool, %a: i32, %b: i32) -> i32 {
                entry:
                    br(%cond, then_block, else_block)
                then_block:
                    ret %a
                else_block:
                    ret %b
            }
        """
        module = parse_nir(source)
        assert len(module.functions[0].blocks) == 3

    def test_function_with_many_params(self):
        """Test function with many parameters."""
        source = """
            define @many_params(%a: i32, %b: i32, %c: i32, %d: i32, 
                                %e: f32, %f: f32, %g: bool) -> i32 {
                entry:
                    ret %a
            }
        """
        module = parse_nir(source)
        assert len(module.functions[0].params) == 7

    def test_deeply_nested_tensor_type(self):
        """Test parsing tensor with complex shape."""
        parser = NIRParser("tensor<f32, [batch, heads, seq_len, head_dim]>")
        type_obj = parser.parse_type()
        assert isinstance(type_obj, TensorType)
        assert len(type_obj.shape) == 4
        assert type_obj.shape == ["batch", "heads", "seq_len", "head_dim"]

    def test_tensor_with_all_dynamic(self):
        """Test tensor with all dynamic dimensions."""
        parser = NIRParser("tensor<f32, [?, ?, ?, ?]>")
        type_obj = parser.parse_type()
        assert type_obj.shape == [-1, -1, -1, -1]

    def test_multiline_function_signature(self):
        """Test function with multiline signature."""
        source = """
            define @multiline(
                %a: i32,
                %b: i32,
                %c: i32
            ) -> i32 {
                entry:
                    ret %a
            }
        """
        module = parse_nir(source)
        assert len(module.functions[0].params) == 3

# ==============================================================================
# ERROR RECOVERY TESTS
# ==============================================================================

class TestErrorRecovery:
    """Test error handling and recovery."""

    def test_error_invalid_operand(self):
        """Test error on invalid operand."""
        parser = NIRParser("add")
        with pytest.raises(SyntaxError):
            parser.parse_instruction()

    def test_error_missing_colon_in_block(self):
        """Test error when block label missing colon."""
        parser = NIRParser("entry\nret")
        with pytest.raises(SyntaxError):
            parser.parse_block()

    def test_error_invalid_type(self):
        """Test error on invalid type."""
        parser = NIRParser("invalid_type")
        with pytest.raises(SyntaxError) as exc_info:
            parser.parse_type()
        assert "Expected type" in str(exc_info.value)

    def test_error_unclosed_paren_in_call(self):
        """Test error on unclosed parenthesis in call."""
        parser = NIRParser("call @foo(%a")
        # This should either error or handle gracefully
        with pytest.raises(SyntaxError):
            parser.parse_instruction()

    def test_lexer_error_line_column(self):
        """Test that lexer errors include line and column info."""
        lexer = NIRLexer("abc\n#")
        with pytest.raises(SyntaxError) as exc_info:
            lexer.tokenize()
        # Should mention line 2 since # is on second line
        assert "line 2" in str(exc_info.value)

    def test_parser_error_line_column(self):
        """Test that parser errors include line and column info."""
        parser = NIRParser("define @foo")
        with pytest.raises(SyntaxError) as exc_info:
            parser.parse_function()
        # Should include line/column info
        assert "line" in str(exc_info.value)

class TestInstructionErrors:
    """Test instruction parsing errors."""

    def test_error_unknown_instruction(self):
        """Test that unknown instruction is handled gracefully."""
        # Parser is permissive - unknown ops become generic TensorOps
        parser = NIRParser("%x = unknown_op %a, %b")
        result = parser.parse_instruction()
        assert result is not None

    def test_error_alloc_invalid_type(self):
        """Test error on alloc with invalid type."""
        parser = NIRParser("alloc invalid")
        with pytest.raises(SyntaxError) as exc_info:
            parser.parse_instruction()
        assert "Expected type or integer for alloc" in str(exc_info.value)

# ==============================================================================
# CONVENIENCE FUNCTION TESTS
# ==============================================================================

class TestTokenizeNIR:
    """Test tokenize_nir helper function."""

    def test_tokenize_nir_basic(self):
        """Test tokenize_nir with basic input."""
        tokens = tokenize_nir("define @foo")
        assert len(tokens) > 0
        assert tokens[0].type == TokenType.DEFINE

    def test_tokenize_nir_returns_list(self):
        """Test that tokenize_nir returns a list."""
        tokens = tokenize_nir("42")
        assert isinstance(tokens, list)

class TestKEYWORDS:
    """Test KEYWORDS mapping."""

    def test_keywords_contains_all(self):
        """Test that KEYWORDS contains all expected keywords."""
        expected = [
            "define", "entry", "ret", "br", "call", "alloc", "load", "store",
            "tensor", "attn", "norm", "act", "simd",
            "i8", "i16", "i32", "i64", "f16", "f32", "f64", "bool", "void", "fn"
        ]
        for kw in expected:
            assert kw in KEYWORDS, f"Missing keyword: {kw}"

    def test_keywords_map_to_correct_types(self):
        """Test that KEYWORDS map to correct token types."""
        assert KEYWORDS["define"] == TokenType.DEFINE
        assert KEYWORDS["ret"] == TokenType.RET
        assert KEYWORDS["i32"] == TokenType.I32
        assert KEYWORDS["tensor"] == TokenType.TENSOR

# ==============================================================================
# AST DATA CLASS TESTS
# ==============================================================================

class TestDataClasses:
    """Test AST data class instantiation."""

    def test_operand_creation(self):
        """Test Operand creation."""
        op = Operand("%x")
        assert op.name == "%x"

    def test_primitive_type_creation(self):
        """Test PrimitiveType creation."""
        t = PrimitiveType("i32")
        assert t.name == "i32"

    def test_tensor_type_creation(self):
        """Test TensorType creation."""
        t = TensorType("f32", [128, 64])
        assert t.element_type == "f32"
        assert t.shape == [128, 64]

    def test_function_type_creation(self):
        """Test FunctionType creation."""
        t = FunctionType([PrimitiveType("i32")], PrimitiveType("void"))
        assert len(t.params) == 1
        assert isinstance(t.return_type, PrimitiveType)

    def test_binary_op_creation(self):
        """Test BinaryOp creation."""
        op = BinaryOp("%result", "add", Operand("%a"), Operand("%b"))
        assert op.result == "%result"
        assert op.op == "add"

    def test_load_op_creation(self):
        """Test LoadOp creation."""
        op = LoadOp("%val", "%ptr")
        assert op.result == "%val"
        assert op.ptr == "%ptr"

    def test_store_op_creation(self):
        """Test StoreOp creation."""
        op = StoreOp(Operand("%ptr"), Operand("%val"))
        assert op.ptr.name == "%ptr"
        assert op.value.name == "%val"

    def test_alloc_op_creation(self):
        """Test AllocOp creation."""
        op = AllocOp("%ptr", 4)
        assert op.result == "%ptr"
        assert op.size == 4

    def test_call_op_creation(self):
        """Test CallOp creation."""
        op = CallOp("%result", "foo", [Operand("%a")])
        assert op.result == "%result"
        assert op.func == "foo"

    def test_ret_op_creation(self):
        """Test RetOp creation."""
        op = RetOp(Operand("%result"))
        assert op.value.name == "%result"
        op_void = RetOp(None)
        assert op_void.value is None

    def test_branch_op_creation(self):
        """Test BranchOp creation."""
        op = BranchOp("target")
        assert op.target == "target"

    def test_conditional_branch_op_creation(self):
        """Test ConditionalBranchOp creation."""
        op = ConditionalBranchOp(Operand("%cond"), "then", "else")
        assert op.condition.name == "%cond"
        assert op.true_target == "then"
        assert op.false_target == "else"

    def test_tensor_op_creation(self):
        """Test TensorOp creation."""
        op = TensorOp("%result", "matmul", [Operand("%a"), Operand("%b")])
        assert op.result == "%result"
        assert op.op == "matmul"
        assert len(op.args) == 2

    def test_simd_op_creation(self):
        """Test SIMDOp creation."""
        op = SIMDOp("%result", "add", [Operand("%a"), Operand("%b")])
        assert op.result == "%result"
        assert op.op == "add"

    def test_block_creation(self):
        """Test Block creation."""
        block = Block("entry", [RetOp(None)])
        assert block.label == "entry"
        assert len(block.instructions) == 1

    def test_function_creation(self):
        """Test Function creation."""
        func = Function("main", [], PrimitiveType("void"), [Block("entry", [])])
        assert func.name == "main"
        assert len(func.params) == 0
        assert len(func.blocks) == 1

    def test_module_creation(self):
        """Test Module creation."""
        module = Module([])
        assert len(module.functions) == 0

# ==============================================================================
# INTEGRATION TESTS
# ==============================================================================

class TestIntegration:
    """Integration tests with realistic NIR code."""

    def test_full_function_definition(self):
        """Test parsing a complete function."""
        source = """
            define @vector_add(%a: tensor<f32, [1024]>, 
                               %b: tensor<f32, [1024]>) 
                -> tensor<f32, [1024]> {
                entry:
                    %result = simd.add(%a, %b)
                    ret %result
            }
        """
        module = parse_nir(source)
        assert len(module.functions) == 1
        func = module.functions[0]
        assert func.name == "vector_add"
        assert len(func.params) == 2
        assert isinstance(func.return_type, TensorType)

    def test_mlp_forward_pass(self):
        """Test parsing MLP forward pass."""
        source = """
            define @mlp_forward(%x: tensor<f32, [batch, 784]>) 
                -> tensor<f32, [batch, 10]> {
                entry:
                    %h1 = tensor.matmul(%x, %w1)
                    %n1 = norm.layer %h1
                    %a1 = act.relu %n1
                    %h2 = tensor.matmul(%a1, %w2)
                    %out = act.softmax %h2
                    ret %out
            }
        """
        module = parse_nir(source)
        block = module.functions[0].blocks[0]
        # entry, 5 tensor ops, ret
        assert len(block.instructions) == 6

    def test_function_with_memory_ops(self):
        """Test parsing function with memory operations."""
        source = """
            define @memory_ops() -> i32 {
                entry:
                    %ptr = alloc i32
                    store %ptr, 42
                    %val = load %ptr
                    ret %val
            }
        """
        module = parse_nir(source)
        block = module.functions[0].blocks[0]
        assert isinstance(block.instructions[0], AllocOp)
        assert isinstance(block.instructions[1], StoreOp)
        assert isinstance(block.instructions[2], LoadOp)
        assert isinstance(block.instructions[3], RetOp)

    def test_full_module_with_multiple_functions(self):
        """Test parsing module with multiple functions."""
        source = """
            define @helper(%x: i32) -> i32 {
                entry:
                    ret %x
            }
            
            define @main(%a: i32, %b: i32) -> i32 {
                entry:
                    %c = call @helper(%a)
                    %result = add %c, %b
                    ret %result
            }
        """
        module = parse_nir(source)
        assert len(module.functions) == 2
        assert module.functions[0].name == "helper"
        assert module.functions[1].name == "main"

    def test_transformer_attention_block(self):
        """Test parsing transformer attention block."""
        source = """
            define @attention_block(
                %x: tensor<f32, [batch, seq, hidden]>,
                %wq: tensor<f32, [hidden, heads, dim]>,
                %wk: tensor<f32, [hidden, heads, dim]>,
                %wv: tensor<f32, [hidden, heads, dim]>
            ) -> tensor<f32, [batch, seq, hidden]> {
                entry:
                    %q = tensor.matmul(%x, %wq)
                    %k = tensor.matmul(%x, %wk)
                    %v = tensor.matmul(%x, %wv)
                    %attn = attn.scaled_dot %q, %k, %v
                    %norm = norm.layer %attn
                    ret %norm
            }
        """
        module = parse_nir(source)
        func = module.functions[0]
        assert len(func.params) == 4
        assert len(func.blocks[0].instructions) == 6

# ==============================================================================
# RUN TESTS
# ==============================================================================

if __name__ == "__main__":
    pytest.main([__file__, "-v", "--tb=short"])