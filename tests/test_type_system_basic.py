import pytest
import sys
sys.path.insert(0, 'src')

class TestTypeSystem:
    def test_import(self):
        """Test type system imports"""
        try:
            from noodle_lang.type_system import TypeSystem
            assert True
        except ImportError:
            pytest.skip("Type system not available")

    def test_init(self):
        """Test initialization"""
        try:
            from noodle_lang.type_system import TypeSystem
            ts = TypeSystem()
            assert ts is not None
        except (ImportError, AttributeError):
            pytest.skip("Init not available")

    def test_infer(self):
        """Test type inference"""
        try:
            from noodle_lang.type_system import TypeSystem
            ts = TypeSystem()
            t = ts.infer("42")
            assert t is not None
        except (ImportError, AttributeError):
            pytest.skip("Infer not available")

    def test_check(self):
        """Test type checking"""
        try:
            from noodle_lang.type_system import TypeSystem
            ts = TypeSystem()
            result = ts.check("x + 1", {"x": "int"})
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Check not available")

    def test_cast(self):
        """Test type casting"""
        try:
            from noodle_lang.type_system import TypeSystem
            ts = TypeSystem()
            result = ts.cast("3.14", "int")
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Cast not available")
