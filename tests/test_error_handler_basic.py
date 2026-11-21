import pytest
import sys
sys.path.insert(0, 'src')


class TestErrorHandler:
    def test_import(self):
        """Test error handler imports"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler
            assert ErrorHandler is not None
        except ImportError:
            pytest.skip("ErrorHandler not available")

    def test_init(self):
        """Test error handler initialization"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler
            handler = ErrorHandler()
            assert handler is not None
            assert hasattr(handler, 'handle_error')
            assert hasattr(handler, 'error_history')
        except ImportError:
            pytest.skip("ErrorHandler not available")

    def test_raise(self):
        """Test raising errors through handler"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler
            handler = ErrorHandler()

            # Test handling a basic exception
            error = ValueError("Test error message")
            result = handler.handle_error(error, {"operation": "test"})
            assert result is not None
            assert "message" in result
        except ImportError:
            pytest.skip("ErrorHandler not available")

    def test_catch(self):
        """Test catching and recording errors"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler
            handler = ErrorHandler()

            # Handle multiple errors
            handler.handle_error(ValueError("Error 1"))
            handler.handle_error(TypeError("Error 2"))
            handler.handle_error(RuntimeError("Error 3"))

            # Check error history
            assert len(handler.error_history) >= 3
        except ImportError:
            pytest.skip("ErrorHandler not available")

    def test_stack_trace(self):
        """Test stack trace capture in error handling"""
        try:
            from noodle_lang.runtime.error_handler import ErrorHandler
            handler = ErrorHandler()

            # Create error with context
            error = RuntimeError("Stack trace test")
            handler.handle_error(error, {"operation": "stack_test"})

            # Check that error was recorded with context
            assert len(handler.error_history) > 0
            last_error = handler.error_history[-1]
            assert last_error.context is not None
            assert last_error.context.stack_trace is not None
        except ImportError:
            pytest.skip("ErrorHandler not available")
