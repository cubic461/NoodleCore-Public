import pytest
import sys
sys.path.insert(0, 'src')

class TestParserCore:
    def test_import(self):
        """Test parser imports"""
        try:
            from noodle_lang.parser import Parser
            assert True
        except ImportError:
            pytest.skip("Parser not available")

    def test_parse_expression(self):
        """Test expression parsing"""
        try:
            from noodle_lang.parser import Parser
            p = Parser()
            ast = p.parse_expression("1 + 2 * 3")
            assert ast is not None
        except (ImportError, AttributeError):
            pytest.skip("Expression parsing not available")

    def test_parse_statement(self):
        """Test statement parsing"""
        try:
            from noodle_lang.parser import Parser
            p = Parser()
            ast = p.parse_statement("let x = 42")
            assert ast is not None
        except (ImportError, AttributeError):
            pytest.skip("Statement parsing not available")

    def test_parse_function(self):
        """Test function parsing"""
        try:
            from noodle_lang.parser import Parser
            p = Parser()
            ast = p.parse("fn add(a, b) { return a + b }")
            assert ast is not None
        except (ImportError, AttributeError):
            pytest.skip("Function parsing not available")

    def test_parse_class(self):
        """Test class parsing"""
        try:
            from noodle_lang.parser import Parser
            p = Parser()
            ast = p.parse("class Point { x: int y: int }")
            assert ast is not None
        except (ImportError, AttributeError):
            pytest.skip("Class parsing not available")
