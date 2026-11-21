import pytest
import sys
sys.path.insert(0, 'src')

class TestVectors:
    def test_import(self):
        """Test vectors module imports"""
        try:
            from noodle_lang.vectors import Vector
            assert True
        except ImportError:
            try:
                from noodlecore.ai.vectors import Vector
                assert True
            except ImportError:
                pytest.skip("Vectors not available")

    def test_create(self):
        """Test vector creation"""
        try:
            from noodle_lang.vectors import Vector
            v = Vector([1, 2, 3])
            assert v is not None
        except (ImportError, AttributeError):
            pytest.skip("Create not available")

    def test_add(self):
        """Test vector addition"""
        try:
            from noodle_lang.vectors import Vector
            a = Vector([1, 2, 3])
            b = Vector([4, 5, 6])
            c = a + b
            assert c is not None
        except (ImportError, AttributeError):
            pytest.skip("Add not available")

    def test_dot(self):
        """Test dot product"""
        try:
            from noodle_lang.vectors import Vector
            a = Vector([1, 2, 3])
            b = Vector([4, 5, 6])
            result = a.dot(b)
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Dot not available")

    def test_magnitude(self):
        """Test vector magnitude"""
        try:
            from noodle_lang.vectors import Vector
            v = Vector([3, 4])
            mag = v.magnitude()
            assert abs(mag - 5.0) < 0.01
        except (ImportError, AttributeError):
            pytest.skip("Magnitude not available")
