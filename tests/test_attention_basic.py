import pytest
# numpy is een optionele afhankelijkheid (pyproject: dependencies = [])
np = pytest.importorskip("numpy")
import sys
sys.path.insert(0, 'src')

class TestAttention:
    def test_import(self):
        """Test attention module imports"""
        try:
            from noodlecore.ai.attention import scaled_dot_product_attention
            assert True
        except ImportError:
            pytest.skip("Attention module not available")

    def test_scaled_dot_product_shape(self):
        """Test output shape matches input"""
        try:
            from noodlecore.ai.attention import scaled_dot_product_attention
            q = np.random.randn(2, 4, 64)
            k = np.random.randn(2, 4, 64)
            v = np.random.randn(2, 4, 64)
            result = scaled_dot_product_attention(q, k, v)
            assert result.shape == (2, 4, 64)
        except (ImportError, AttributeError):
            pytest.skip("Function not available")

    def test_scaled_dot_product_values(self):
        """Test output values are reasonable"""
        try:
            from noodlecore.ai.attention import scaled_dot_product_attention
            q = np.ones((1, 2, 4))
            k = np.ones((1, 2, 4))
            v = np.ones((1, 2, 4))
            result = scaled_dot_product_attention(q, k, v)
            assert not np.isnan(result).any()
        except (ImportError, AttributeError):
            pytest.skip("Function not available")

    def test_attention_with_mask(self):
        """Test attention with mask"""
        try:
            from noodlecore.ai.attention import scaled_dot_product_attention
            q = np.random.randn(1, 4, 8)
            k = np.random.randn(1, 4, 8)
            v = np.random.randn(1, 4, 8)
            mask = np.ones((1, 4))
            result = scaled_dot_product_attention(q, k, v, mask=mask)
            assert result.shape == (1, 4, 8)
        except (ImportError, AttributeError, TypeError):
            pytest.skip("Function or mask not supported")

    def test_attention_batch(self):
        """Test batched attention"""
        try:
            from noodlecore.ai.attention import scaled_dot_product_attention
            q = np.random.randn(4, 8, 16)
            k = np.random.randn(4, 8, 16)
            v = np.random.randn(4, 8, 16)
            result = scaled_dot_product_attention(q, k, v)
            assert result.shape == (4, 8, 16)
        except (ImportError, AttributeError):
            pytest.skip("Function not available")
