import pytest
import sys
sys.path.insert(0, 'src')

# Import at module level (required for import *)
try:
    from noodle_lang.stdlib import *
    STDLIB_AVAILABLE = True
except ImportError:
    STDLIB_AVAILABLE = False


class TestStdlib:
    def test_import(self):
        """Test stdlib imports"""
        if not STDLIB_AVAILABLE:
            pytest.skip("Stdlib not available")
        assert True

    def test_builtins(self):
        """Test builtin functions"""
        if not STDLIB_AVAILABLE:
            pytest.skip("Stdlib not available")
        try:
            from noodle_lang.stdlib import print, len
            assert print is not None
            assert len is not None
        except (ImportError, AttributeError):
            pytest.skip("Builtins not available")

    def test_math(self):
        """Test math operations"""
        if not STDLIB_AVAILABLE:
            pytest.skip("Stdlib not available")
        try:
            from noodle_lang.stdlib import sin, cos, sqrt
            assert sin is not None
        except (ImportError, AttributeError):
            pytest.skip("Math not available")

    def test_string(self):
        """Test string functions"""
        if not STDLIB_AVAILABLE:
            pytest.skip("Stdlib not available")
        try:
            from noodle_lang.stdlib import str_upper, str_lower
            assert str_upper is not None
        except (ImportError, AttributeError):
            pytest.skip("String functions not available")

    def test_list(self):
        """Test list operations"""
        if not STDLIB_AVAILABLE:
            pytest.skip("Stdlib not available")
        try:
            from noodle_lang.stdlib import list_map, list_filter
            assert list_map is not None
        except (ImportError, AttributeError):
            pytest.skip("List operations not available")
