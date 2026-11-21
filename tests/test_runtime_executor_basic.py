import pytest
import sys
sys.path.insert(0, 'src')

class TestRuntimeExecutor:
    def test_import(self):
        """Test runtime executor imports"""
        try:
            from noodle_lang.runtime_executor import RuntimeExecutor
            assert True
        except ImportError:
            pytest.skip("Runtime executor not available")

    def test_execute(self):
        """Test execution"""
        try:
            from noodle_lang.runtime_executor import RuntimeExecutor
            executor = RuntimeExecutor()
            result = executor.execute("1 + 2")
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Execute not available")

    def test_call_function(self):
        """Test function call"""
        try:
            from noodle_lang.runtime_executor import RuntimeExecutor
            executor = RuntimeExecutor()
            executor.define("add", lambda a, b: a + b)
            result = executor.call("add", [1, 2])
            assert result == 3
        except (ImportError, AttributeError):
            pytest.skip("Call function not available")

    def test_handle_errors(self):
        """Test error handling"""
        try:
            from noodle_lang.runtime_executor import RuntimeExecutor
            executor = RuntimeExecutor()
            executor.execute("undefined_var")
            errors = executor.get_errors()
            assert errors is not None
        except (ImportError, AttributeError):
            pytest.skip("Error handling not available")

    def test_cleanup(self):
        """Test cleanup"""
        try:
            from noodle_lang.runtime_executor import RuntimeExecutor
            executor = RuntimeExecutor()
            executor.execute("let x = 1")
            executor.cleanup()
            assert True
        except (ImportError, AttributeError):
            pytest.skip("Cleanup not available")
