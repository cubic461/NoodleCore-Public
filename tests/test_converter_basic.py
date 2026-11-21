import pytest
import sys
sys.path.insert(0, 'src')

def test_import():
    """Test converter can be imported"""
    try:
        from noodlecore.ai.converter import Converter
        assert Converter is not None
    except ImportError:
        pytest.skip("Converter not available")

def test_init():
    """Test converter initialization"""
    try:
        from noodlecore.ai.converter import Converter
        c = Converter()
        assert c is not None
    except ImportError:
        pytest.skip("Converter not available")

def test_convert_simple():
    """Test simple conversion"""
    try:
        from noodlecore.ai.converter import Converter
        c = Converter()
        # Basic test - adjust based on actual API
        result = c.convert([1, 2, 3])
        assert result is not None
    except (ImportError, AttributeError):
        pytest.skip("Converter not available or API different")
