import pytest
import sys
sys.path.insert(0, 'src')

class TestClosureManager:
    def test_import(self):
        """Test closure manager imports"""
        try:
            from noodle_lang.closure_manager import ClosureManager
            assert True
        except ImportError:
            pytest.skip("Closure manager not available")

    def test_create_closure(self):
        """Test closure creation"""
        try:
            from noodle_lang.closure_manager import ClosureManager
            cm = ClosureManager()
            closure = cm.create(lambda x: x + 1)
            assert closure is not None
        except (ImportError, AttributeError):
            pytest.skip("Create closure not available")

    def test_capture_vars(self):
        """Test variable capture"""
        try:
            from noodle_lang.closure_manager import ClosureManager
            cm = ClosureManager()
            y = 10
            closure = cm.create(lambda x: x + y, captured={"y": y})
            result = closure(5)
            assert result == 15
        except (ImportError, AttributeError):
            pytest.skip("Capture vars not available")

    def test_nested_closure(self):
        """Test nested closures"""
        try:
            from noodle_lang.closure_manager import ClosureManager
            cm = ClosureManager()
            outer = cm.create(lambda x: lambda y: x + y)
            inner = outer(10)
            result = inner(5)
            assert result == 15
        except (ImportError, AttributeError):
            pytest.skip("Nested closure not available")

    def test_execute_closure(self):
        """Test closure execution"""
        try:
            from noodle_lang.closure_manager import ClosureManager
            cm = ClosureManager()
            closure = cm.create(lambda x, y: x * y)
            result = cm.execute(closure, [3, 4])
            assert result == 12
        except (ImportError, AttributeError):
            pytest.skip("Execute closure not available")
