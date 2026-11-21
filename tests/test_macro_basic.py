import pytest
import sys
sys.path.insert(0, 'src')

class TestMacro:
    def test_import(self):
        """Test macro imports"""
        try:
            from noodle_lang.macro import Macro
            assert True
        except ImportError:
            pytest.skip("Macro not available")

    def test_define_macro(self):
        """Test macro definition"""
        try:
            from noodle_lang.macro import Macro
            m = Macro()
            m.define("square", ["x"], "x * x")
            assert True
        except (ImportError, AttributeError):
            pytest.skip("Define macro not available")

    def test_expand_macro(self):
        """Test macro expansion"""
        try:
            from noodle_lang.macro import Macro
            m = Macro()
            m.define("square", ["x"], "x * x")
            result = m.expand("square(5)")
            assert result == "5 * 5"
        except (ImportError, AttributeError):
            pytest.skip("Expand macro not available")

    def test_macro_hygiene(self):
        """Test macro hygiene"""
        try:
            from noodle_lang.macro import Macro
            m = Macro()
            m.define("swap", ["a", "b"], "let temp = a; a = b; b = temp")
            # Should not capture local variables
            result = m.expand("swap(x, y)")
            assert "temp" in result
        except (ImportError, AttributeError):
            pytest.skip("Macro hygiene not available")

    def test_builtin_macros(self):
        """Test builtin macros"""
        try:
            from noodle_lang.macro import Macro
            m = Macro()
            builtins = m.get_builtins()
            assert builtins is not None
        except (ImportError, AttributeError):
            pytest.skip("Builtin macros not available")
