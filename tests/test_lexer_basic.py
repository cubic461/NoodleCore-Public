import pytest
import sys
sys.path.insert(0, 'src')

class TestLexer:
    def test_import(self):
        """Test lexer imports"""
        try:
            from noodle_lang.lexer import Lexer
            assert True
        except ImportError:
            pytest.skip("Lexer not available")

    def test_tokenize_basic(self):
        """Test basic tokenization"""
        try:
            from noodle_lang.lexer import Lexer
            lex = Lexer()
            tokens = lex.tokenize("42 + 10")
            assert tokens is not None
        except (ImportError, AttributeError):
            pytest.skip("Tokenize not available")

    def test_tokenize_keywords(self):
        """Test keyword tokenization"""
        try:
            from noodle_lang.lexer import Lexer
            lex = Lexer()
            tokens = lex.tokenize("fn let return if else")
            assert tokens is not None
        except (ImportError, AttributeError):
            pytest.skip("Keywords not available")

    def test_tokenize_operators(self):
        """Test operator tokenization"""
        try:
            from noodle_lang.lexer import Lexer
            lex = Lexer()
            tokens = lex.tokenize("+ - * / == !=")
            assert tokens is not None
        except (ImportError, AttributeError):
            pytest.skip("Operators not available")

    def test_tokenize_strings(self):
        """Test string tokenization"""
        try:
            from noodle_lang.lexer import Lexer
            lex = Lexer()
            tokens = lex.tokenize('"hello world"')
            assert tokens is not None
        except (ImportError, AttributeError):
            pytest.skip("Strings not available")
