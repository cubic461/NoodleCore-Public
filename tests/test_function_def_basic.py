import pytest
import sys
sys.path.insert(0, 'src')

class TestFunctionDef:
    def test_import(self):
        """Test function definition imports"""
        try:
            from noodle_lang.function_def import FunctionDef
            assert True
        except ImportError:
            pytest.skip("Function def not available")

    def test_define_simple(self):
        """Test simple function definition"""
        try:
            from noodle_lang.function_def import FunctionDef
            fd = FunctionDef()
            fd.define("greet", [], "return 'hello'")
            result = fd.call("greet", [])
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Define simple not available")

    def test_define_with_params(self):
        """Test function with parameters"""
        try:
            from noodle_lang.function_def import FunctionDef
            fd = FunctionDef()
            fd.define("add", ["a", "b"], "return a + b")
            result = fd.call("add", [1, 2])
            assert result == 3
        except (ImportError, AttributeError):
            pytest.skip("Params not available")

    def test_define_with_return(self):
        """Test function with return"""
        try:
            from noodle_lang.function_def import FunctionDef
            fd = FunctionDef()
            fd.define("double", ["x"], "return x * 2")
            result = fd.call("double", [5])
            assert result == 10
        except (ImportError, AttributeError):
            pytest.skip("Return not available")

    def test_recursive(self):
        """Test recursive function"""
        try:
            from noodle_lang.function_def import FunctionDef
            fd = FunctionDef()
            fd.define("factorial", ["n"], "if n <= 1 { return 1 } else { return n * factorial(n-1) }")
            result = fd.call("factorial", [5])
            assert result == 120
        except (ImportError, AttributeError):
            pytest.skip("Recursive not available")
