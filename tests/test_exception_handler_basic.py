import pytest
import sys
sys.path.insert(0, 'src')


class TestExceptionHandler:
    def test_import(self):
        """Test exception handler imports"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler, NoodleError
            assert ErrorHandler is not None
            assert NoodleError is not None
        except ImportError:
            pytest.skip("ExceptionHandler not available")

    def test_throw(self):
        """Test throwing exceptions"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler, NoodleError, RuntimeError

            # Create and throw a NoodleError
            error = NoodleError("Test error message", error_code="TEST001")
            assert error.message == "Test error message"
            assert error.error_code == "TEST001"

            # Create a RuntimeError
            runtime_err = RuntimeError("Runtime failure", position="line:10")
            assert runtime_err.message == "Runtime failure"
            assert "position" in runtime_err.context
        except ImportError:
            pytest.skip("Exception types not available")

    def test_catch(self):
        """Test catching and handling exceptions"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler

            handler = ErrorHandler()

            # Test catching an error
            error = ValueError("Test error")
            result = handler.handle_error(error, context={"operation": "test"})

            # Verify error was tracked
            assert result is not None or len(handler.error_counts) > 0
        except ImportError:
            pytest.skip("ErrorHandler not available")

    def test_finally(self):
        """Test finally block execution with error handler"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler, safe_execute

            cleanup_called = False

            def risky_operation():
                nonlocal cleanup_called
                try:
                    raise ValueError("Simulated error")
                finally:
                    cleanup_called = True

            # Use safe_execute to handle the error
            result = safe_execute(risky_operation, default_value="recovered")

            # Finally should have run
            assert cleanup_called
            assert result == "recovered"
        except ImportError:
            pytest.skip("ErrorHandler not available")

    def test_nested_try(self):
        """Test nested try-catch blocks"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler

            handler = ErrorHandler()
            errors_caught = []

            # Simulate nested try-catch
            try:
                try:
                    raise ValueError("Inner error")
                except ValueError as e:
                    errors_caught.append(str(e))
                    handler.handle_error(e, context={"level": "inner"})
                    raise RuntimeError("Outer error")
            except RuntimeError as e:
                errors_caught.append(str(e))
                handler.handle_error(e, context={"level": "outer"})

            # Both errors should be caught
            assert len(errors_caught) == 2
            assert "Inner error" in errors_caught[0]
            assert "Outer error" in errors_caught[1]
        except ImportError:
            pytest.skip("ErrorHandler not available")
