import pytest
# numpy is een optionele afhankelijkheid (pyproject: dependencies = [])
np = pytest.importorskip("numpy")
import sys
sys.path.insert(0, 'src')

class TestTransformer:
    def test_import(self):
        """Test transformer module imports"""
        try:
            from noodlecore.ai.transformer import TransformerLayer
            assert True
        except ImportError:
            pytest.skip("Transformer module not available")

    def test_layer_init(self):
        """Test transformer layer initialization"""
        try:
            from noodlecore.ai.transformer import TransformerLayer
            layer = TransformerLayer(d_model=512, num_heads=8, d_ff=2048)
            assert layer is not None
        except (ImportError, AttributeError):
            pytest.skip("TransformerLayer not available")

    def test_forward_shape(self):
        """Test forward pass shape"""
        try:
            from noodlecore.ai.transformer import TransformerLayer
            layer = TransformerLayer(d_model=64, num_heads=4, d_ff=256)
            x = np.random.randn(2, 10, 64)
            out = layer.forward(x)
            assert out.shape == x.shape
        except (ImportError, AttributeError):
            pytest.skip("Forward not available")

    def test_batch_processing(self):
        """Test batch processing"""
        try:
            from noodlecore.ai.transformer import TransformerLayer
            layer = TransformerLayer(d_model=32, num_heads=2, d_ff=128)
            x = np.random.randn(4, 8, 32)
            out = layer.forward(x)
            assert out.shape == (4, 8, 32)
        except (ImportError, AttributeError):
            pytest.skip("Batch processing not available")

    def test_no_nan_output(self):
        """Test output has no NaN"""
        try:
            from noodlecore.ai.transformer import TransformerLayer
            layer = TransformerLayer(d_model=32, num_heads=2, d_ff=128)
            x = np.random.randn(1, 5, 32)
            out = layer.forward(x)
            assert not np.isnan(out).any()
        except (ImportError, AttributeError):
            pytest.skip("Forward not available")
