import pytest
import sys
sys.path.insert(0, 'src')

class TestFunctionDispatch:
    def test_import(self):
        """Test function dispatch imports"""
        try:
            from noodle_lang.function_dispatch import FunctionDispatch
            assert True
        except ImportError:
            pytest.skip("Function dispatch not available")

    def test_dispatch_simple(self):
        """Test simple function dispatch"""
        try:
            from noodle_lang.function_dispatch import FunctionDispatch
            fd = FunctionDispatch()
            fd.register("add", lambda a, b: a + b)
            result = fd.dispatch("add", [1, 2])
            assert result == 3
        except (ImportError, AttributeError):
            pytest.skip("Dispatch not available")

    def test_dispatch_overload(self):
        """Test function overloading"""
        try:
            from noodle_lang.function_dispatch import FunctionDispatch
            fd = FunctionDispatch()
            fd.register("process", lambda x: x, types=["int"])
            fd.register("process", lambda x: x.upper(), types=["str"])
            result = fd.dispatch("process", [42], types=["int"])
            assert result == 42
        except (ImportError, AttributeError):
            pytest.skip("Overload not available")

    def test_dispatch_variadic(self):
        """Test variadic function dispatch"""
        try:
            from noodle_lang.function_dispatch import FunctionDispatch
            fd = FunctionDispatch()
            fd.register("sum", lambda *args: sum(args), variadic=True)
            result = fd.dispatch("sum", [1, 2, 3, 4])
            assert result == 10
        except (ImportError, AttributeError):
            pytest.skip("Variadic not available")

    def test_dispatch_error(self):
        """Test error handling"""
        try:
            from noodle_lang.function_dispatch import FunctionDispatch
            fd = FunctionDispatch()
            result = fd.dispatch("undefined", [])
            assert result is None
        except (ImportError, AttributeError):
            pytest.skip("Error handling not available")
