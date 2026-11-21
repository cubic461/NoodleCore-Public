# -*- coding: utf-8 -*-
"""
NIR Model Converter - PyTorch to NIR Integration

Integrates the existing NoodleCore AI converter with NIR.
Allows importing PyTorch models directly into NIR for compilation
to native code via LLVM.

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.

Features:
    - Import PyTorch models to NIR
    - Convert .ncai format to NIR functions
    - Generate NIR code for neural network layers
    - Support for transformer architectures

Usage:
    from noodlecore.nir.converter import PyTorchToNIRConverter

    converter = PyTorchToNIRConverter()
    nir_module = converter.convert(pytorch_model)
    nir_code = nir_module.to_nir()
"""

from typing import Any, Optional, Dict, List
from pathlib import Path
import logging

# Import existing converter from noodlecore.ai
# This REUSES existing code rather than rebuilding
try:
    from ..ai.converter import (
        ModelConverter as AIModelConverter,
        NCAIFormat,
        SimpleModelBuilder,
        ConversionValidator,
    )
    HAS_AI_CONVERTER = True
except ImportError:
    HAS_AI_CONVERTER = False
    logging.warning("noodlecore.ai.converter not available - PyTorch import disabled")

# NIR components for building NIR code
from .generator import NIRBuilder, NIRGenerator
from .parser import Module, Function
from .ast import TensorType

# Configure logging
logger = logging.getLogger(__name__)


# ============================================================================
# Exceptions
# ============================================================================


class ConverterError(Exception):
    """Base exception for converter errors."""
    pass


class ModelNotFoundError(ConverterError):
    """Model file not found."""
    pass


class UnsupportedLayerError(ConverterError):
    """Layer type not supported for conversion."""
    pass


class WeightExtractionError(ConverterError):
    """Failed to extract weights from model."""
    pass


# ============================================================================
# NIR Generator for Neural Network Layers
# ============================================================================


class NIRLayerGenerator:
    """
    Generates NIR code for neural network layers.
    
    This class knows how to translate common layer operations
    into NIR tensor and AI instructions.
    """

    # Map layer types to NIR operations
    LAYER_TO_NIR = {
        "linear": "tensor.matmul",
        "matmul": "tensor.matmul",
        "relu": "act.relu",
        "gelu": "act.gelu",
        "silu": "act.silu",
        "sigmoid": "act.sigmoid",
        "tanh": "act.tanh",
        "softmax": "act.softmax",
        "layer_norm": "norm.layer",
        "batch_norm": "norm.batch",
        "rms_norm": "norm.rms",
        "attention": "attn.scaled_dot",
        "multi_head_attention": "attn.multi_head",
    }

    @staticmethod
    def generate_linear(
        builder: NIRBuilder,
        input_name: str,
        weight_name: str,
        bias_name: Optional[str],
        output_name: str
    ) -> None:
        """Generate NIR for a linear layer: output = input @ weight.T + bias"""
        # Matrix multiplication
        builder.tensor("matmul", [input_name, weight_name], f"{output_name}_matmul")

        # Add bias if present
        if bias_name:
            builder.tensor("add_bias", [f"{output_name}_matmul", bias_name], output_name)
        else:
            # Just rename
            builder.binary("add", f"{output_name}_matmul", "0", output_name)

    @staticmethod
    def generate_attention(
        builder: NIRBuilder,
        query: str,
        key: str,
        value: str,
        output_name: str,
        num_heads: Optional[int] = None
    ) -> None:
        """Generate NIR for attention mechanism."""
        if num_heads:
            builder.ai("attn.multi_head", [query, key, value, str(num_heads)], output_name)
        else:
            builder.ai("attn.scaled_dot", [query, key, value], output_name)

    @staticmethod
    def generate_layer_norm(
        builder: NIRBuilder,
        input_name: str,
        gamma_name: str,
        beta_name: str,
        output_name: str
    ) -> None:
        """Generate NIR for layer normalization."""
        builder.ai("norm.layer", [input_name, gamma_name, beta_name], output_name)

    @staticmethod
    def generate_activation(
        builder: NIRBuilder,
        input_name: str,
        activation: str,
        output_name: str
    ) -> None:
        """Generate NIR for activation function."""
        nir_op = NIRLayerGenerator.LAYER_TO_NIR.get(activation)
        if not nir_op:
            raise UnsupportedLayerError(f"Unknown activation: {activation}")
        builder.ai(nir_op, [input_name], output_name)


# ============================================================================
# PyTorch to NIR Converter
# ============================================================================


class PyTorchToNIRConverter:
    """
    Convert PyTorch models to NIR code.
    
    This class uses the existing ModelConverter from noodlecore.ai
    to extract weights, then generates NIR functions for each layer.
    
    Workflow:
        1. Extract weights using existing converter
        2. Analyze model architecture
        3. Generate NIR functions for each layer
        4. Create complete NIR module
    
    Example:
        >>> converter = PyTorchToNIRConverter()
        >>> 
        >>> # From PyTorch model
        >>> nir_module = converter.from_pytorch(pytorch_model, "my_model")
        >>> nir_code = nir_module.to_nir()
        >>> 
        >>> # From .ncai file
        >>> nir_module = converter.from_ncai("model.ncai")
        >>> nir_code = nir_module.to_nir()
    """

    def __init__(self, debug: bool = False):
        """
        Initialize converter.
        
        Args:
            debug: Enable debug logging
        """
        self.debug = debug
        self._weights: Dict[str, Any] = {}
        self._config: Dict[str, Any] = {}

        if not HAS_AI_CONVERTER:
            logger.warning(
                "AI converter not available. PyTorch import will be limited. "
                "Ensure noodlecore.ai.converter is accessible."
            )

    def from_pytorch(
        self,
        model: Any,
        model_name: str = "imported_model"
    ) -> "NIRModuleWrapper":
        """
        Convert a PyTorch model to NIR.
        
        Args:
            model: PyTorch nn.Module
            model_name: Name for the generated NIR module
            
        Returns:
            NIRModuleWrapper containing NIR functions
            
        Raises:
            ConverterError: If conversion fails
        """
        if not HAS_AI_CONVERTER:
            raise ConverterError(
                "AI converter not available. Cannot import PyTorch models."
            )

        # Use existing converter to extract weights
        ai_converter = AIModelConverter()
        weights = ai_converter._extract_weights(model)
        config = ai_converter._extract_config(model, model_name, "pytorch")

        # Store for later use
        self._weights = weights
        self._config = config

        if self.debug:
            logger.info(f"Extracted {len(weights)} weight tensors")
            logger.info(f"Config: {config}")

        # Generate NIR module
        return self._generate_nir_module(weights, config, model_name)

    def from_ncai(
        self,
        ncai_path: str,
        model_name: Optional[str] = None
    ) -> "NIRModuleWrapper":
        """
        Convert a .ncai file to NIR.
        
        Args:
            ncai_path: Path to .ncai file
            model_name: Optional name override
            
        Returns:
            NIRModuleWrapper containing NIR functions
        """
        if not HAS_AI_CONVERTER:
            raise ConverterError(
                "AI converter not available. Cannot load .ncai files."
            )

        path = Path(ncai_path)
        if not path.exists():
            raise ModelNotFoundError(f"NCAI file not found: {ncai_path}")

        # Load .ncai using existing format handler
        content = NCAIFormat.load_ncai(ncai_path)
        weights = content["weights"]
        config = content["metadata"]["model_config"]

        # Use filename as model name if not provided
        if model_name is None:
            model_name = path.stem

        self._weights = weights
        self._config = config

        return self._generate_nir_module(weights, config, model_name)

    def _generate_nir_module(
        self,
        weights: Dict[str, Any],
        config: Dict[str, Any],
        model_name: str
    ) -> "NIRModuleWrapper":
        """
        Generate NIR module from weights and config.
        
        This is the core conversion logic that creates NIR functions
        for each layer in the model.
        """
        # Import numpy for shape handling

        builder = NIRBuilder()
        functions = []

        # Extract architecture info
        num_layers = config.get("num_layers", 0)
        hidden_size = config.get("hidden_size", 512)
        num_heads = config.get("num_heads", 8)
        vocab_size = config.get("vocab_size", 10000)

        # Generate embedding function if present
        if "token_embeddings" in weights:
            emb_func = self._generate_embedding_function(
                builder, weights["token_embeddings"], vocab_size, hidden_size
            )
            functions.append(emb_func)

        # Generate layer functions
        for i in range(num_layers):
            layer_weights = {
                k: v for k, v in weights.items()
                if k.startswith(f"layer_{i}_")
            }
            if layer_weights:
                layer_func = self._generate_layer_function(
                    builder, layer_weights, i, hidden_size, num_heads
                )
                functions.append(layer_func)

        # Generate output projection if present
        if "output_projection" in weights:
            out_func = self._generate_output_function(
                builder, weights["output_projection"], hidden_size, vocab_size
            )
            functions.append(out_func)

        # Generate main forward function that ties it all together
        main_func = self._generate_forward_function(
            builder, model_name, functions, config
        )
        functions.insert(0, main_func)

        return NIRModuleWrapper(functions, weights, config)

    def _generate_embedding_function(
        self,
        embeddings: Any,
        vocab_size: int,
        hidden_size: int
    ) -> Function:
        """Generate NIR function for token embeddings."""
        builder = NIRBuilder()
        builder.function(
            "embedding",
            [("%token_ids", TensorType("f32", [None]))],
            TensorType("f32", [None, hidden_size])
        )
        builder.block("entry")
        builder.tensor("lookup", ["%token_ids", "@embeddings"], "%embedded")
        builder.ret("%embedded")

        # Return the function we just built
        return builder.functions[-1]

    def _generate_layer_function(
        self,
        builder: NIRBuilder,
        layer_weights: Dict[str, Any],
        layer_idx: int,
        hidden_size: int,
        num_heads: int
    ) -> Function:
        """Generate NIR function for a transformer layer."""
        builder.reset()

        func_name = f"layer_{layer_idx}"

        builder.function(
            func_name,
            [("%x", f"tensor<f32, [?, ?, {hidden_size}]>")],
            f"tensor<f32, [?, ?, {hidden_size}]>"
        )
        builder.block("entry")

        # Self-attention
        prefix = f"layer_{layer_idx}_"

        # Q, K, V projections
        builder.tensor("matmul", ["%x", f"@{prefix}weight_q"], "%q")
        builder.tensor("matmul", ["%x", f"@{prefix}weight_k"], "%k")
        builder.tensor("matmul", ["%x", f"@{prefix}weight_v"], "%v")

        # Multi-head attention
        builder.ai("attn.multi_head", ["%q", "%k", "%v", str(num_heads)], "%attn_out")

        # Output projection
        builder.tensor("matmul", ["%attn_out", f"@{prefix}weight_o"], "%attn_proj")

        # Residual connection + Layer norm
        builder.binary("add", "%x", "%attn_proj", "%residual1")
        builder.ai("norm.layer", ["%residual1", f"@{prefix}norm1_gamma", f"@{prefix}norm1_beta"], "%norm1")

        # FFN
        builder.tensor("matmul", ["%norm1", f"@{prefix}ffn_w1"], "%ffn_hidden")
        builder.ai("act.gelu", ["%ffn_hidden"], "%ffn_activated")
        builder.tensor("matmul", ["%ffn_activated", f"@{prefix}ffn_w2"], "%ffn_out")

        # Residual connection + Layer norm
        builder.binary("add", "%norm1", "%ffn_out", "%residual2")
        builder.ai("norm.layer", ["%residual2", f"@{prefix}norm2_gamma", f"@{prefix}norm2_beta"], "%output")

        builder.ret("%output")

        return builder.build_function()

    def _generate_output_function(
        self,
        builder: NIRBuilder,
        projection: Any,
        hidden_size: int,
        vocab_size: int
    ) -> Function:
        """Generate NIR function for output projection."""
        builder.reset()
        builder.function(
            "output_projection",
            [("%hidden", f"tensor<f32, [?, ?, {hidden_size}]>")],
            f"tensor<f32, [?, ?, {vocab_size}]>"
        )
        builder.block("entry")
        builder.tensor("matmul", ["%hidden", "@output_projection"], "%logits")
        builder.ret("%logits")

        return builder.build_function()

    def _generate_forward_function(
        self,
        builder: NIRBuilder,
        model_name: str,
        layer_functions: List[Function],
        config: Dict[str, Any]
    ) -> Function:
        """Generate main forward function."""
        builder.reset()

        num_layers = config.get("num_layers", 0)
        hidden_size = config.get("hidden_size", 512)
        vocab_size = config.get("vocab_size", 10000)

        builder.function(
            model_name,
            [("%input_ids", "tensor<i32, [?, ?]>")],
            f"tensor<f32, [?, ?, {vocab_size}]>"
        )
        builder.block("entry")

        # Embeddings
        builder.call("embedding", ["%input_ids"], "%x")

        # Apply each layer
        for i in range(num_layers):
            builder.call(f"layer_{i}", ["%x"], "%x")

        # Output projection
        builder.call("output_projection", ["%x"], "%logits")

        builder.ret("%logits")

        return builder.build_function()

    @property
    def weights(self) -> Dict[str, Any]:
        """Access extracted weights."""
        return self._weights

    @property
    def config(self) -> Dict[str, Any]:
        """Access model configuration."""
        return self._config


# ============================================================================
# NIR Module Wrapper
# ============================================================================


class NIRModuleWrapper:
    """
    Wrapper for NIR module with weights and metadata.
    
    Provides convenient access to NIR code generation and
    integration with the NIR compiler pipeline.
    """

    def __init__(
        self,
        functions: List[Function],
        weights: Dict[str, Any],
        config: Dict[str, Any]
    ):
        """
        Initialize wrapper.
        
        Args:
            functions: List of NIR functions
            weights: Model weights dictionary
            config: Model configuration
        """
        self.functions = functions
        self.weights = weights
        self.config = config
        self._module: Optional[Module] = None

    def to_nir(self) -> str:
        """
        Generate NIR source code.
        
        Returns:
            NIR source code string
        """
        if self._module is None:
            self._module = Module(self.functions)

        generator = NIRGenerator()
        return generator.generate(self._module)

    def to_llvm_ir(self, optimize: bool = True, opt_level: int = 2) -> str:
        """
        Generate LLVM IR from the NIR module.
        
        Args:
            optimize: Whether to optimize
            opt_level: Optimization level (0-3)
            
        Returns:
            LLVM IR string
        """
        from . import compile_to_llvm

        nir_source = self.to_nir()
        return compile_to_llvm(nir_source, optimize=optimize, opt_level=opt_level)

    def get_weight_declarations(self) -> str:
        """
        Generate NIR global declarations for weights.
        
        Returns:
            NIR source with weight declarations
        """
        lines = []
        lines.append("; Model weights")
        lines.append("")

        for name, weight in self.weights.items():
            import numpy as np
            if isinstance(weight, np.ndarray):
                shape = weight.shape
                dtype = "f32" if weight.dtype == np.float32 else "f64"
                if len(shape) == 1:
                    type_str = f"tensor<{dtype}, [{shape[0]}]>"
                elif len(shape) == 2:
                    type_str = f"tensor<{dtype}, [{shape[0]}, {shape[1]}]>"
                else:
                    dims = ", ".join(str(d) for d in shape)
                    type_str = f"tensor<{dtype}, [{dims}]>"

                lines.append(f"@{name}: {type_str} ; shape={shape}")

        lines.append("")
        return "\n".join(lines)

    @property
    def module(self) -> Module:
        """Get the NIR Module object."""
        if self._module is None:
            self._module = Module(self.functions)
        return self._module


# ============================================================================
# Convenience Functions
# ============================================================================


def convert_pytorch_to_nir(
    model: Any,
    model_name: str = "imported_model",
    debug: bool = False
) -> NIRModuleWrapper:
    """
    Convert a PyTorch model to NIR.
    
    This is a convenience function that wraps PyTorchToNIRConverter.
    
    Args:
        model: PyTorch nn.Module
        model_name: Name for the generated module
        debug: Enable debug output
        
    Returns:
        NIRModuleWrapper
        
    Example:
        >>> import torch
        >>> model = torch.nn.Linear(10, 5)
        >>> nir_module = convert_pytorch_to_nir(model, "linear_layer")
        >>> print(nir_module.to_nir())
    """
    converter = PyTorchToNIRConverter(debug=debug)
    return converter.from_pytorch(model, model_name)


def convert_ncai_to_nir(
    ncai_path: str,
    model_name: Optional[str] = None,
    debug: bool = False
) -> NIRModuleWrapper:
    """
    Convert a .ncai file to NIR.
    
    Args:
        ncai_path: Path to .ncai file
        model_name: Optional name override
        debug: Enable debug output
        
    Returns:
        NIRModuleWrapper
        
    Example:
        >>> nir_module = convert_ncai_to_nir("model.ncai")
        >>> llvm_ir = nir_module.to_llvm_ir(optimize=True)
    """
    converter = PyTorchToNIRConverter(debug=debug)
    return converter.from_ncai(ncai_path, model_name)


def validate_nir_conversion(
    nir_module: NIRModuleWrapper,
    test_input: Optional[Any] = None
) -> Dict[str, Any]:
    """
    Validate a converted NIR module.
    
    Args:
        nir_module: Converted NIR module
        test_input: Optional test input tensor
        
    Returns:
        Validation results dictionary
    """
    results = {
        "valid": True,
        "num_functions": len(nir_module.functions),
        "num_weights": len(nir_module.weights),
        "config": nir_module.config,
        "errors": [],
        "warnings": []
    }

    # Check functions
    for func in nir_module.functions:
        if not func.blocks:
            results["errors"].append(f"Function {func.name} has no blocks")
            results["valid"] = False

    # Check weights
    import numpy as np
    for name, weight in nir_module.weights.items():
        if isinstance(weight, np.ndarray):
            if np.isnan(weight).any():
                results["warnings"].append(f"Weight {name} contains NaN")
            if np.isinf(weight).any():
                results["warnings"].append(f"Weight {name} contains Inf")

    # TODO: Test inference if input provided
    if test_input is not None:
        results["inference_test"] = {
            "success": False,
            "error": "Inference testing not yet implemented"
        }

    return results


# ============================================================================
# Exports
# ============================================================================


__all__ = [
    # Exceptions
    "ConverterError",
    "ModelNotFoundError",
    "UnsupportedLayerError",
    "WeightExtractionError",
    # Classes
    "NIRLayerGenerator",
    "PyTorchToNIRConverter",
    "NIRModuleWrapper",
    # Functions
    "convert_pytorch_to_nir",
    "convert_ncai_to_nir",
    "validate_nir_conversion",
    # Re-export from ai.converter if available
    "HAS_AI_CONVERTER",
]

if HAS_AI_CONVERTER:
    __all__.extend([
        "AIModelConverter",
        "NCAIFormat",
        "SimpleModelBuilder",
        "ConversionValidator",
    ])
