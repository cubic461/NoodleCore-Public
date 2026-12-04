"""
Tests for NoodleCore AI Model Converter

Tests cover:
    - Module imports
    - Converter initialization
    - Simple value conversion
    - Array conversion
    - Nested structure conversion
    - Error handling
    - Edge cases (empty, large)
"""
import sys
import os
import tempfile

import pytest
# numpy is een optionele afhankelijkheid (pyproject: dependencies = [])
np = pytest.importorskip("numpy")

# Ensure we can import from src
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'src'))

# Import with skip if not available
try:
    from noodlecore.ai.converter import (
        ModelConverter,
        NCAIFormat,
        SimpleModelBuilder,
        ConversionValidator,
    )
    from noodlecore.ai.transformer import TransformerModel
    CONVERTER_AVAILABLE = True
except ImportError as e:
    CONVERTER_AVAILABLE = False
    IMPORT_ERROR = str(e)


pytestmark = pytest.mark.skipif(
    not CONVERTER_AVAILABLE,
    reason=f"Converter module not available: {IMPORT_ERROR if not CONVERTER_AVAILABLE else ''}"
)


class TestConverterImport:
    """Test 1: Module imports correctly"""

    def test_converter_import(self):
        """Test that all converter components can be imported."""
        assert CONVERTER_AVAILABLE, "Converter module should be importable"

        # Verify main classes exist
        assert ModelConverter is not None
        assert NCAIFormat is not None
        assert SimpleModelBuilder is not None
        assert ConversionValidator is not None

    def test_ncai_format_constants(self):
        """Test NCAI format constants are defined correctly."""
        assert NCAIFormat.MAGIC == b"NCAI", "Magic number should be NCAI"
        assert NCAIFormat.VERSION == 1, "Version should be 1"

    def test_converter_module_attributes(self):
        """Test that module has expected attributes."""
        # Check ModelConverter has expected methods
        assert hasattr(ModelConverter, 'convert_pytorch_model')
        assert hasattr(ModelConverter, 'load_ncai_to_noodlecore')
        assert hasattr(ModelConverter, '_extract_weights')
        assert hasattr(ModelConverter, '_validate_weights')

        # Check SimpleModelBuilder has expected methods
        assert hasattr(SimpleModelBuilder, 'create_simple_transformer')


class TestConverterInit:
    """Test 2: Converter initialization"""

    def test_converter_init(self):
        """Test ModelConverter initializes correctly."""
        converter = ModelConverter()

        assert converter is not None
        assert hasattr(converter, 'converted_models')
        assert isinstance(converter.converted_models, list)
        assert len(converter.converted_models) == 0

    def test_converter_init_multiple(self):
        """Test multiple converter instances are independent."""
        converter1 = ModelConverter()
        converter2 = ModelConverter()

        # Modify one
        converter1.converted_models.append({"test": "data"})

        # Other should be unaffected
        assert len(converter1.converted_models) == 1
        assert len(converter2.converted_models) == 0

    def test_simple_model_builder_init(self):
        """Test SimpleModelBuilder is available."""
        builder = SimpleModelBuilder()
        assert builder is not None


class TestConvertSimpleValue:
    """Test 3: Simple value conversion"""

    def test_convert_simple_value(self):
        """Test conversion of a simple model with basic values."""
        converter = ModelConverter()

        # Create a minimal mock model
        class MinimalModel:
            def named_parameters(self):
                yield "weight1", MockParam(np.array([[1.0, 2.0]], dtype=np.float32))
                yield "bias1", MockParam(np.array([0.5], dtype=np.float32))

            def named_buffers(self):
                return []

            @property
            def config(self):
                return {"hidden_size": 2}

        class MockParam:
            def __init__(self, data):
                self.data = data
            def detach(self):
                return self
            def cpu(self):
                return self
            def numpy(self):
                return self.data

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "simple_model.ncai")

            metadata = converter.convert_pytorch_model(
                pt_model=MinimalModel(),
                output_path=output_path,
                model_name="simple_test",
                model_type="mlp"
            )

            # Verify conversion
            assert metadata is not None
            assert metadata["model_name"] == "simple_test"
            assert metadata["model_type"] == "mlp"
            assert os.path.exists(output_path)
            assert len(converter.converted_models) == 1

    def test_convert_simple_transformer(self):
        """Test conversion of a simple transformer model."""
        builder = SimpleModelBuilder()
        converter = ModelConverter()

        # Create small model for testing
        mock_model = builder.create_simple_transformer(
            vocab_size=100,
            d_model=64,
            num_layers=2,
            num_heads=2,
            d_ff=128
        )

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "simple_transformer.ncai")

            metadata = converter.convert_pytorch_model(
                pt_model=mock_model,
                output_path=output_path,
                model_name="test_transformer",
                model_type="transformer"
            )

            assert metadata["model_name"] == "test_transformer"
            assert metadata["num_parameters"] > 0
            assert os.path.exists(output_path)


class TestConvertArray:
    """Test 4: Array conversion"""

    def test_convert_array(self):
        """Test conversion handles arrays correctly."""
        converter = ModelConverter()

        class ArrayModel:
            def named_parameters(self):
                # Various array shapes
                yield "embeddings", MockParam(
                    np.random.randn(100, 64).astype(np.float32)
                )
                yield "weights_2d", MockParam(
                    np.random.randn(32, 64).astype(np.float32)
                )
                yield "weights_1d", MockParam(
                    np.random.randn(128).astype(np.float32)
                )
                yield "weights_3d", MockParam(
                    np.random.randn(4, 8, 16).astype(np.float32)
                )

            def named_buffers(self):
                return []

            @property
            def config(self):
                return {"hidden_size": 64}

        class MockParam:
            def __init__(self, data):
                self.data = data
            def detach(self):
                return self
            def cpu(self):
                return self
            def numpy(self):
                return self.data

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "array_model.ncai")

            converter.convert_pytorch_model(
                pt_model=ArrayModel(),
                output_path=output_path,
                model_name="array_test",
                model_type="mlp"
            )

            assert os.path.exists(output_path)

            # Load and verify arrays
            content = NCAIFormat.load_ncai(output_path)
            weights = content["weights"]

            assert "embeddings" in weights
            assert weights["embeddings"].shape == (100, 64)
            assert weights["weights_2d"].shape == (32, 64)
            assert weights["weights_1d"].shape == (128,)
            assert weights["weights_3d"].shape == (4, 8, 16)


class TestConvertNested:
    """Test 5: Nested structure conversion"""

    def test_convert_nested(self):
        """Test conversion handles nested layer structures."""
        builder = SimpleModelBuilder()
        converter = ModelConverter()

        # Create model with multiple layers
        mock_model = builder.create_simple_transformer(
            vocab_size=100,
            d_model=64,
            num_layers=4,
            num_heads=2,
            d_ff=128
        )

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "nested_model.ncai")

            converter.convert_pytorch_model(
                pt_model=mock_model,
                output_path=output_path,
                model_name="nested_test",
                model_type="transformer"
            )

            # Load and verify nested structure
            content = NCAIFormat.load_ncai(output_path)
            weights = content["weights"]

            # Check layer weights exist
            layer_0_keys = [k for k in weights if k.startswith("layer_0_")]
            layer_1_keys = [k for k in weights if k.startswith("layer_1_")]

            assert len(layer_0_keys) > 0, "Layer 0 weights should exist"
            assert len(layer_1_keys) > 0, "Layer 1 weights should exist"

            # Check nested config in metadata
            model_config = content["metadata"]["model_config"]
            assert "num_layers" in model_config


class TestConvertErrorHandling:
    """Test 6: Error handling"""

    def test_convert_error_handling_invalid_weights(self):
        """Test converter raises error on invalid weights (NaN)."""
        converter = ModelConverter()

        class InvalidModel:
            def named_parameters(self):
                yield "bad_weight", MockParam(
                    np.array([np.nan, 1.0], dtype=np.float32)
                )

            def named_buffers(self):
                return []

            @property
            def config(self):
                return {}

        class MockParam:
            def __init__(self, data):
                self.data = data
            def detach(self):
                return self
            def cpu(self):
                return self
            def numpy(self):
                return self.data

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "invalid_model.ncai")

            with pytest.raises(ValueError, match="NaN"):
                converter.convert_pytorch_model(
                    pt_model=InvalidModel(),
                    output_path=output_path,
                    model_name="invalid_test"
                )

    def test_convert_error_handling_inf_values(self):
        """Test converter raises error on Inf values."""
        converter = ModelConverter()

        class InfModel:
            def named_parameters(self):
                yield "inf_weight", MockParam(
                    np.array([np.inf, 1.0], dtype=np.float32)
                )

            def named_buffers(self):
                return []

            @property
            def config(self):
                return {}

        class MockParam:
            def __init__(self, data):
                self.data = data
            def detach(self):
                return self
            def cpu(self):
                return self
            def numpy(self):
                return self.data

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "inf_model.ncai")

            with pytest.raises(ValueError, match="Inf"):
                converter.convert_pytorch_model(
                    pt_model=InfModel(),
                    output_path=output_path,
                    model_name="inf_test"
                )

    def test_convert_error_handling_no_weights(self):
        """Test converter raises error when no weights found."""
        converter = ModelConverter()

        class EmptyModel:
            def named_parameters(self):
                return []

            def named_buffers(self):
                return []

            @property
            def config(self):
                return {}

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "empty_model.ncai")

            with pytest.raises(ValueError, match="No weights"):
                converter.convert_pytorch_model(
                    pt_model=EmptyModel(),
                    output_path=output_path,
                    model_name="empty_test"
                )

    def test_load_invalid_ncai_file(self):
        """Test loading an invalid NCAI file raises error."""
        with tempfile.TemporaryDirectory() as tmpdir:
            invalid_path = os.path.join(tmpdir, "invalid.ncai")

            # Write invalid data
            with open(invalid_path, 'wb') as f:
                f.write(b"INVALID")

            with pytest.raises(ValueError, match="magic number"):
                NCAIFormat.load_ncai(invalid_path)


class TestConvertEdgeCaseEmpty:
    """Test 7: Edge case - empty/minimal values"""

    def test_convert_edge_case_empty_buffers(self):
        """Test conversion with empty buffers list."""
        converter = ModelConverter()

        class NoBufferModel:
            def named_parameters(self):
                yield "weight", MockParam(np.array([1.0], dtype=np.float32))

            def named_buffers(self):
                # Explicitly empty
                return []

            @property
            def config(self):
                return {}

        class MockParam:
            def __init__(self, data):
                self.data = data
            def detach(self):
                return self
            def cpu(self):
                return self
            def numpy(self):
                return self.data

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "no_buffer.ncai")

            metadata = converter.convert_pytorch_model(
                pt_model=NoBufferModel(),
                output_path=output_path,
                model_name="no_buffer_test"
            )

            assert metadata is not None
            assert os.path.exists(output_path)

    def test_convert_edge_case_single_weight(self):
        """Test conversion with single scalar weight."""
        converter = ModelConverter()

        class SingleWeightModel:
            def named_parameters(self):
                yield "single", MockParam(np.array([0.5], dtype=np.float32))

            def named_buffers(self):
                return []

            @property
            def config(self):
                return {"minimal": True}

        class MockParam:
            def __init__(self, data):
                self.data = data
            def detach(self):
                return self
            def cpu(self):
                return self
            def numpy(self):
                return self.data

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "single.ncai")

            metadata = converter.convert_pytorch_model(
                pt_model=SingleWeightModel(),
                output_path=output_path,
                model_name="single_weight_test"
            )

            assert metadata["num_parameters"] == 1


class TestConvertEdgeCaseLarge:
    """Test 8: Edge case - large values/models"""

    def test_convert_edge_case_large_model(self):
        """Test conversion handles larger models."""
        builder = SimpleModelBuilder()
        converter = ModelConverter()

        # Larger but still reasonable for unit tests
        mock_model = builder.create_simple_transformer(
            vocab_size=1000,
            d_model=256,
            num_layers=6,
            num_heads=8,
            d_ff=1024
        )

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "large_model.ncai")

            metadata = converter.convert_pytorch_model(
                pt_model=mock_model,
                output_path=output_path,
                model_name="large_test",
                model_type="transformer"
            )

            # Verify large model converted
            assert metadata["num_parameters"] > 100000

            # Verify file size is reasonable
            file_size = os.path.getsize(output_path)
            assert file_size > 0

            # Validate the model
            validator = ConversionValidator()
            results = validator.validate_conversion(output_path)

            assert results["valid"] is True
            assert results["num_weights"] > 0

    def test_convert_edge_case_large_weights(self):
        """Test conversion handles large weight arrays."""
        converter = ModelConverter()

        class LargeWeightModel:
            def named_parameters(self):
                # Large embedding-like matrix
                yield "large_embedding", MockParam(
                    np.random.randn(10000, 512).astype(np.float32) * 0.01
                )

            def named_buffers(self):
                return []

            @property
            def config(self):
                return {"vocab_size": 10000, "hidden_size": 512}

        class MockParam:
            def __init__(self, data):
                self.data = data
            def detach(self):
                return self
            def cpu(self):
                return self
            def numpy(self):
                return self.data

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "large_weights.ncai")

            metadata = converter.convert_pytorch_model(
                pt_model=LargeWeightModel(),
                output_path=output_path,
                model_name="large_weights_test"
            )

            # Should have 10000 * 512 = 5,120,000 parameters
            assert metadata["num_parameters"] == 5_120_000


class TestConversionValidator:
    """Additional tests for ConversionValidator"""

    def test_validator_valid_model(self):
        """Test validator returns correct results for valid model."""
        builder = SimpleModelBuilder()
        converter = ModelConverter()
        validator = ConversionValidator()

        mock_model = builder.create_simple_transformer(
            vocab_size=100,
            d_model=64,
            num_layers=2,
            num_heads=2,
            d_ff=128
        )

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "valid.ncai")
            converter.convert_pytorch_model(
                pt_model=mock_model,
                output_path=output_path,
                model_name="valid_test"
            )

            results = validator.validate_conversion(output_path)

            assert results["valid"] is True
            assert "model_name" in results
            assert "num_parameters" in results
            assert "weight_shapes" in results
            assert len(results["checks"]) > 0


class TestNCAIFormat:
    """Additional tests for NCAIFormat"""

    def test_ncai_format_roundtrip(self):
        """Test NCAI format save/load roundtrip preserves data."""
        weights = {
            "w1": np.random.randn(10, 20).astype(np.float32),
            "b1": np.random.randn(20).astype(np.float32),
        }
        metadata = {
            "model_name": "roundtrip_test",
            "model_type": "mlp"
        }

        with tempfile.TemporaryDirectory() as tmpdir:
            output_path = os.path.join(tmpdir, "roundtrip.ncai")

            NCAIFormat.save_ncai(weights, metadata, output_path)
            loaded = NCAIFormat.load_ncai(output_path)

            assert loaded["metadata"]["model_config"]["model_name"] == "roundtrip_test"
            assert "w1" in loaded["weights"]
            assert loaded["weights"]["w1"].shape == (10, 20)
            np.testing.assert_array_almost_equal(
                loaded["weights"]["w1"], weights["w1"]
            )


# Run tests if executed directly
if __name__ == '__main__':
    pytest.main([__file__, '-v'])
