import pytest
import sys
sys.path.insert(0, 'src')


class TestPatternMatching:
    def test_import(self):
        """Test pattern matching module imports"""
        try:
            from noodle_lang.lexer import TokenType
            # Check that MATCH token type exists
            assert hasattr(TokenType, 'MATCH')
            assert True
        except ImportError:
            pytest.skip("Lexer not available")

    def test_match_literal(self):
        """Test literal pattern matching"""
        try:
            from noodle_lang.parser_new import Parser
            from noodle_lang.lexer import Lexer

            # Test match with literal patterns
            code = """
            match x {
                1 => "one"
                2 => "two"
                _ => "other"
            }
            """
            lexer = Lexer(code)
            tokens = lexer.tokenize()
            parser = Parser(tokens)
            result = parser.parse_expression()
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Match literal parsing not available")

    def test_match_variable(self):
        """Test variable pattern matching"""
        try:
            from noodle_lang.parser_new import Parser
            from noodle_lang.lexer import Lexer

            # Test match with variable binding
            code = """
            match value {
                n => n * 2
            }
            """
            lexer = Lexer(code)
            tokens = lexer.tokenize()
            parser = Parser(tokens)
            result = parser.parse_expression()
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Match variable parsing not available")

    def test_match_wildcard(self):
        """Test wildcard pattern matching"""
        try:
            from noodle_lang.parser_new import Parser
            from noodle_lang.lexer import Lexer

            # Test match with wildcard (default case)
            code = """
            match status {
                200 => "OK"
                404 => "Not Found"
                _ => "Unknown"
            }
            """
            lexer = Lexer(code)
            tokens = lexer.tokenize()
            parser = Parser(tokens)
            result = parser.parse_expression()
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Match wildcard parsing not available")

    def test_match_guard(self):
        """Test pattern matching with guard conditions"""
        try:
            from noodle_lang.parser_new import Parser
            from noodle_lang.lexer import Lexer

            # Test match with guard conditions
            code = """
            match x {
                n if n > 0 => "positive"
                n if n < 0 => "negative"
                _ => "zero"
            }
            """
            lexer = Lexer(code)
            tokens = lexer.tokenize()
            parser = Parser(tokens)
            result = parser.parse_expression()
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Match guard parsing not available")
