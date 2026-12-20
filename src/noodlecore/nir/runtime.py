# -*- coding: utf-8 -*-
"""
NIR Runtime - Stub Runtime for NIR Execution

This module provides runtime stubs for executing NIR instructions.
These are placeholder implementations that can be replaced with
actual backends (PyTorch, TensorFlow, custom hardware).

Runtime Components:
    - Tensor Operations: Tensor creation, manipulation, math
    - Memory Operations: Allocation, load/store, memory management
    - AI Operations: Attention, normalization, activations

Usage:
    from noodlecore.nir.runtime import NIRRuntime

    runtime = NIRRuntime()
    result = runtime.execute_tensor("matmul", [tensor_a, tensor_b])

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from typing import Any, Optional
from dataclasses import dataclass
import logging

# Configure logging
logger = logging.getLogger(__name__)


# ============================================================================
# Runtime Exceptions
# ============================================================================


class NIRRuntimeError(Exception):
    """Base exception for NIR runtime errors."""

    pass


class TensorOperationError(NIRRuntimeError):
    """Error during tensor operation execution."""

    pass


class MemoryOperationError(NIRRuntimeError):
    """Error during memory operation execution."""

    pass


class AIOperationError(NIRRuntimeError):
    """Error during AI operation execution."""

    pass


class UnsupportedOperationError(NIRRuntimeError):
    """Operation not supported by the runtime."""

    pass


# ============================================================================
# Memory Management
# ============================================================================


@dataclass
class MemoryRegion:
    """Represents an allocated memory region."""

    id: int
    size: int
    data: Optional[bytes] = None
    element_type: str = "i8"
    shape: tuple[int, ...] = ()
    allocated_at: float = 0.0


class MemoryManager:
    """
    Manages memory allocation and deallocation for NIR runtime.

    This is a stub implementation using Python dict for storage.
    Real implementations would use GPU memory, shared memory, etc.
    """

    def __init__(self):
        self._regions: dict[int, MemoryRegion] = {}
        self._next_id: int = 1
        self._total_allocated: int = 0
        self._peak_allocated: int = 0

    def alloc(self, size: int, element_type: str = "i8", shape: tuple[int, ...] = ()) -> int:
        """
        Allocate a memory region.

        Args:
            size: Size in bytes
            element_type: Type of elements (i8, i32, f32, f64, etc.)
            shape: Shape of tensor if applicable

        Returns:
            Memory region ID
        """
        import time

        region_id = self._next_id
        self._next_id += 1

        region = MemoryRegion(
            id=region_id,
            size=size,
            element_type=element_type,
            shape=shape,
            allocated_at=time.time(),
        )

        self._regions[region_id] = region
        self._total_allocated += size
        self._peak_allocated = max(self._peak_allocated, self._total_allocated)

        logger.debug(f"[MEM] Allocated region {region_id}: {size} bytes, type={element_type}")
        return region_id

    def free(self, region_id: int) -> bool:
        """
        Free a memory region.

        Args:
            region_id: Memory region ID to free

        Returns:
            True if freed successfully, False if not found
        """
        if region_id not in self._regions:
            logger.warning(f"[MEM] Attempted to free unknown region {region_id}")
            return False

        region = self._regions[region_id]
        self._total_allocated -= region.size
        del self._regions[region_id]

        logger.debug(f"[MEM] Freed region {region_id}: {region.size} bytes")
        return True

    def load(self, region_id: int, offset: int = 0, size: Optional[int] = None) -> bytes:
        """
        Load data from a memory region.

        Args:
            region_id: Memory region ID
            offset: Byte offset to start reading from
            size: Number of bytes to read (None = all)

        Returns:
            Raw bytes from memory
        """
        if region_id not in self._regions:
            raise MemoryOperationError(f"Unknown memory region: {region_id}")

        region = self._regions[region_id]

        if region.data is None:
            raise MemoryOperationError(f"Memory region {region_id} has no data")

        if size is None:
            return region.data[offset:]

        return region.data[offset : offset + size]

    def store(self, region_id: int, data: bytes, offset: int = 0) -> None:
        """
        Store data to a memory region.

        Args:
            region_id: Memory region ID
            data: Data to store
            offset: Byte offset to start writing at
        """
        if region_id not in self._regions:
            raise MemoryOperationError(f"Unknown memory region: {region_id}")

        region = self._regions[region_id]

        if region.data is None:
            region.data = bytes(region.size)

        # Convert to mutable bytearray, write, convert back
        mutable_data = bytearray(region.data)
        mutable_data[offset : offset + len(data)] = data
        region.data = bytes(mutable_data)

        logger.debug(f"[MEM] Stored {len(data)} bytes to region {region_id} at offset {offset}")

    def get_stats(self) -> dict[str, Any]:
        """Get memory statistics."""
        return {
            "active_regions": len(self._regions),
            "total_allocated": self._total_allocated,
            "peak_allocated": self._peak_allocated,
            "regions": {
                rid: {"size": r.size, "type": r.element_type, "shape": r.shape}
                for rid, r in self._regions.items()
            },
        }


# ============================================================================
# Tensor Operations (Stubs)
# ============================================================================


class TensorOperations:
    """
    Stub implementations for tensor operations.

    These are placeholder methods that simulate tensor operations.
    Real implementations would use PyTorch, NumPy, or custom backends.
    """

    @staticmethod
    def tensor_new(
        shape: tuple[int, ...], dtype: str = "f32", fill_value: Optional[float] = None
    ) -> dict[str, Any]:
        """
        Create a new tensor.

        Args:
            shape: Tensor shape
            dtype: Data type (f32, f64, i32, i64, etc.)
            fill_value: Optional value to fill tensor with

        Returns:
            Tensor metadata dict
        """
        import time

        # Calculate total elements
        total_elements = 1
        for dim in shape:
            total_elements *= dim

        # Calculate size based on dtype
        dtype_sizes = {
            "i8": 1,
            "i16": 2,
            "i32": 4,
            "i64": 8,
            "f32": 4,
            "f64": 8,
            "bf16": 2,
            "f16": 2,
        }
        element_size = dtype_sizes.get(dtype, 4)
        total_size = total_elements * element_size

        tensor_id = int(time.time() * 1000000) % (2**31)

        logger.debug(
            f"[TENSOR] Created tensor {tensor_id}: shape={shape}, dtype={dtype}, size={total_size}"
        )

        return {
            "id": tensor_id,
            "shape": shape,
            "dtype": dtype,
            "size": total_size,
            "elements": total_elements,
            "fill_value": fill_value,
            "backend": "stub",
        }

    @staticmethod
    def tensor_matmul(a: dict[str, Any], b: dict[str, Any]) -> dict[str, Any]:
        """
        Matrix multiplication: C = A @ B

        Args:
            a: Tensor A metadata
            b: Tensor B metadata

        Returns:
            Result tensor metadata
        """
        # Validate shapes for matmul
        a_shape = a.get("shape", ())
        b_shape = b.get("shape", ())

        if len(a_shape) < 1 or len(b_shape) < 1:
            raise TensorOperationError("MatMul requires at least 1D tensors")

        # For 2D: (M, K) @ (K, N) = (M, N)
        if len(a_shape) == 2 and len(b_shape) == 2:
            m, k1 = a_shape
            k2, n = b_shape
            if k1 != k2:
                raise TensorOperationError(f"MatMul shape mismatch: ({m}, {k1}) @ ({k2}, {n})")
            result_shape = (m, n)
        else:
            # Broadcast/batch handling (simplified)
            result_shape = a_shape[:-1] + b_shape[-1:]

        logger.debug(f"[TENSOR] MatMul: {a_shape} @ {b_shape} = {result_shape}")

        return TensorOperations.tensor_new(result_shape, a.get("dtype", "f32"))

    @staticmethod
    def tensor_add(a: dict[str, Any], b: dict[str, Any]) -> dict[str, Any]:
        """Element-wise addition: C = A + B"""
        a_shape = a.get("shape", ())
        b_shape = b.get("shape", ())

        # Simple broadcasting check
        result_shape = a_shape if len(a_shape) >= len(b_shape) else b_shape

        logger.debug(f"[TENSOR] Add: {a_shape} + {b_shape} = {result_shape}")

        return TensorOperations.tensor_new(result_shape, a.get("dtype", "f32"))

    @staticmethod
    def tensor_mul(a: dict[str, Any], b: dict[str, Any]) -> dict[str, Any]:
        """Element-wise multiplication: C = A * B"""
        a_shape = a.get("shape", ())
        b_shape = b.get("shape", ())

        result_shape = a_shape if len(a_shape) >= len(b_shape) else b_shape

        logger.debug(f"[TENSOR] Mul: {a_shape} * {b_shape} = {result_shape}")

        return TensorOperations.tensor_new(result_shape, a.get("dtype", "f32"))

    @staticmethod
    def tensor_div(a: dict[str, Any], b: dict[str, Any]) -> dict[str, Any]:
        """Element-wise division: C = A / B"""
        a_shape = a.get("shape", ())
        b_shape = b.get("shape", ())

        result_shape = a_shape if len(a_shape) >= len(b_shape) else b_shape

        logger.debug(f"[TENSOR] Div: {a_shape} / {b_shape} = {result_shape}")

        return TensorOperations.tensor_new(result_shape, a.get("dtype", "f32"))

    @staticmethod
    def tensor_relu(tensor: dict[str, Any]) -> dict[str, Any]:
        """ReLU activation: max(0, x)"""
        shape = tensor.get("shape", ())

        logger.debug(f"[TENSOR] ReLU: {shape}")

        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def tensor_softmax(tensor: dict[str, Any], axis: int = -1) -> dict[str, Any]:
        """Softmax along specified axis"""
        shape = tensor.get("shape", ())

        logger.debug(f"[TENSOR] Softmax: axis={axis}, shape={shape}")

        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def tensor_transpose(
        tensor: dict[str, Any], perm: Optional[tuple[int, ...]] = None
    ) -> dict[str, Any]:
        """Transpose tensor dimensions"""
        shape = tensor.get("shape", ())

        if perm is None:
            # Default: reverse dimensions
            perm = tuple(reversed(range(len(shape))))

        result_shape = tuple(shape[i] for i in perm)

        logger.debug(f"[TENSOR] Transpose: {shape} -> {result_shape}")

        return TensorOperations.tensor_new(result_shape, tensor.get("dtype", "f32"))

    @staticmethod
    def tensor_reshape(tensor: dict[str, Any], new_shape: tuple[int, ...]) -> dict[str, Any]:
        """Reshape tensor to new shape"""
        old_elements = tensor.get("elements", 1)

        # Calculate new elements
        new_elements = 1
        for dim in new_shape:
            new_elements *= dim

        if old_elements != new_elements:
            raise TensorOperationError(
                f"Reshape element count mismatch: {old_elements} -> {new_elements}"
            )

        logger.debug(f"[TENSOR] Reshape: {tensor.get('shape')} -> {new_shape}")

        return TensorOperations.tensor_new(new_shape, tensor.get("dtype", "f32"))

    @staticmethod
    def tensor_concat(tensors: list[dict[str, Any]], axis: int = 0) -> dict[str, Any]:
        """Concatenate tensors along axis"""
        if not tensors:
            raise TensorOperationError("Cannot concatenate empty list")

        shapes = [t.get("shape", ()) for t in tensors]

        # Verify compatible shapes (except concat dimension)
        base_shape = list(shapes[0])
        concat_dim_size = 0

        for shape in shapes:
            concat_dim_size += shape[axis]
            for i, (s1, s2) in enumerate(zip(base_shape, shape)):
                if i != axis and s1 != s2:
                    raise TensorOperationError(f"Concat shape mismatch: {base_shape} vs {shape}")

        result_shape = tuple(
            concat_dim_size if i == axis else dim for i, dim in enumerate(base_shape)
        )

        logger.debug(f"[TENSOR] Concat: {len(tensors)} tensors -> {result_shape}")

        return TensorOperations.tensor_new(result_shape, tensors[0].get("dtype", "f32"))

    @staticmethod
    def tensor_slice(
        tensor: dict[str, Any], starts: tuple[int, ...], ends: tuple[int, ...]
    ) -> dict[str, Any]:
        """Slice tensor"""
        shape = tensor.get("shape", ())

        result_shape = tuple(min(ends[i], shape[i]) - starts[i] for i in range(len(shape)))

        logger.debug(f"[TENSOR] Slice: {shape} -> {result_shape}")

        return TensorOperations.tensor_new(result_shape, tensor.get("dtype", "f32"))


# ============================================================================
# AI Operations (Stubs)
# ============================================================================


class AIOperations:
    """
    Stub implementations for AI/ML operations.

    These simulate transformer and neural network operations.
    Real implementations would use optimized kernels.
    """

    @staticmethod
    def attention_scaled_dot(
        query: dict[str, Any],
        key: dict[str, Any],
        value: dict[str, Any],
        scale: Optional[float] = None,
        mask: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        """
        Scaled dot-product attention.

        Attention(Q, K, V) = softmax(Q @ K^T / sqrt(d_k)) @ V

        Args:
            query: Query tensor (batch, seq_len, head_dim)
            key: Key tensor (batch, seq_len, head_dim)
            value: Value tensor (batch, seq_len, head_dim)
            scale: Optional scale factor (default: 1/sqrt(head_dim))
            mask: Optional attention mask

        Returns:
            Attention output tensor
        """
        q_shape = query.get("shape", ())

        # Infer head_dim for scaling
        if scale is None and len(q_shape) >= 1:
            head_dim = q_shape[-1]
            scale = 1.0 / (head_dim**0.5)

        # Result has same shape as query
        result_shape = q_shape

        logger.debug(f"[AI] ScaledDotAttention: Q={q_shape}, scale={scale:.4f}")

        return TensorOperations.tensor_new(result_shape, query.get("dtype", "f32"))

    @staticmethod
    def attention_multihead(
        query: dict[str, Any],
        key: dict[str, Any],
        value: dict[str, Any],
        num_heads: int = 8,
        head_dim: Optional[int] = None,
    ) -> dict[str, Any]:
        """
        Multi-head attention.

        Args:
            query: Query tensor (batch, seq_len, embed_dim)
            key: Key tensor (batch, seq_len, embed_dim)
            value: Value tensor (batch, seq_len, embed_dim)
            num_heads: Number of attention heads
            head_dim: Dimension per head (default: embed_dim / num_heads)

        Returns:
            Multi-head attention output
        """
        q_shape = query.get("shape", ())

        if head_dim is None and len(q_shape) >= 1:
            embed_dim = q_shape[-1]
            head_dim = embed_dim // num_heads

        # Result has same shape as query
        result_shape = q_shape

        logger.debug(f"[AI] MultiHeadAttention: heads={num_heads}, head_dim={head_dim}")

        return TensorOperations.tensor_new(result_shape, query.get("dtype", "f32"))

    @staticmethod
    def layer_norm(
        tensor: dict[str, Any],
        normalized_shape: tuple[int, ...],
        eps: float = 1e-5,
        weight: Optional[dict[str, Any]] = None,
        bias: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        """
        Layer normalization.

        Args:
            tensor: Input tensor
            normalized_shape: Shape of normalized dimensions
            eps: Epsilon for numerical stability
            weight: Optional scale parameter (gamma)
            bias: Optional shift parameter (beta)

        Returns:
            Normalized tensor
        """
        shape = tensor.get("shape", ())

        logger.debug(f"[AI] LayerNorm: shape={shape}, norm_shape={normalized_shape}")

        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def batch_norm(
        tensor: dict[str, Any],
        num_features: int,
        eps: float = 1e-5,
        momentum: float = 0.1,
        training: bool = False,
    ) -> dict[str, Any]:
        """
        Batch normalization.

        Args:
            tensor: Input tensor (batch, channels, ...)
            num_features: Number of channels (C)
            eps: Epsilon for numerical stability
            momentum: Running stats momentum
            training: Whether in training mode

        Returns:
            Normalized tensor
        """
        shape = tensor.get("shape", ())

        logger.debug(f"[AI] BatchNorm: features={num_features}, training={training}")

        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def rms_norm(
        tensor: dict[str, Any],
        normalized_shape: tuple[int, ...],
        eps: float = 1e-5,
        weight: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        """
        RMS normalization (used in LLaMA, etc.).

        Args:
            tensor: Input tensor
            normalized_shape: Shape of normalized dimensions
            eps: Epsilon for numerical stability
            weight: Optional scale parameter

        Returns:
            Normalized tensor
        """
        shape = tensor.get("shape", ())

        logger.debug(f"[AI] RMSNorm: shape={shape}")

        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def gelu(tensor: dict[str, Any], approximate: str = "none") -> dict[str, Any]:
        """
        GELU activation.

        Args:
            tensor: Input tensor
            approximate: Approximation mode ("none", "tanh")

        Returns:
            Activated tensor
        """
        shape = tensor.get("shape", ())

        logger.debug(f"[AI] GELU: approximate={approximate}")

        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def silu(tensor: dict[str, Any]) -> dict[str, Any]:
        """
        SiLU (Swish) activation: x * sigmoid(x)

        Args:
            tensor: Input tensor

        Returns:
            Activated tensor
        """
        shape = tensor.get("shape", ())

        logger.debug(f"[AI] SiLU: shape={shape}")

        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def tanh(tensor: dict[str, Any]) -> dict[str, Any]:
        """Hyperbolic tangent activation."""
        shape = tensor.get("shape", ())
        logger.debug(f"[AI] Tanh: shape={shape}")
        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def sigmoid(tensor: dict[str, Any]) -> dict[str, Any]:
        """Sigmoid activation: 1 / (1 + e^-x)."""
        shape = tensor.get("shape", ())
        logger.debug(f"[AI] Sigmoid: shape={shape}")
        return TensorOperations.tensor_new(shape, tensor.get("dtype", "f32"))

    @staticmethod
    def softmax_cross_entropy(
        logits: dict[str, Any], labels: dict[str, Any], reduction: str = "mean"
    ) -> dict[str, Any]:
        """
        Softmax cross-entropy loss.

        Args:
            logits: Predicted logits (batch, num_classes)
            labels: Target labels (batch,) or (batch, num_classes)
            reduction: "mean", "sum", or "none"

        Returns:
            Loss tensor
        """
        logits_shape = logits.get("shape", ())

        result_shape = logits_shape[:-1] if reduction == "none" else ()

        logger.debug(f"[AI] CrossEntropy: logits={logits_shape}, reduction={reduction}")

        return TensorOperations.tensor_new(result_shape, logits.get("dtype", "f32"))

    @staticmethod
    def embedding(
        indices: dict[str, Any], weight: dict[str, Any], padding_idx: Optional[int] = None
    ) -> dict[str, Any]:
        """
        Embedding lookup.

        Args:
            indices: Index tensor
            weight: Embedding matrix (vocab_size, embed_dim)
            padding_idx: Optional padding index to ignore

        Returns:
            Embedded tensor
        """
        indices_shape = indices.get("shape", ())
        weight_shape = weight.get("shape", ())

        embed_dim = weight_shape[-1]
        result_shape = indices_shape + (embed_dim,)

        logger.debug(f"[AI] Embedding: indices={indices_shape}, weight={weight_shape}")

        return TensorOperations.tensor_new(result_shape, weight.get("dtype", "f32"))


# ============================================================================
# Main Runtime Class
# ============================================================================


class NIRRuntime:
    """
    Main NIR Runtime class.

    Provides a unified interface for executing NIR instructions
    using the tensor, memory, and AI operation stubs.
    """

    def __init__(self, backend: str = "stub", enable_jit: bool = True):
        """
        Initialize NIR Runtime.

        Args:
            backend: Backend type ("stub", "torch", "numpy", etc.)
            enable_jit: If True, enable JIT speculation and PIC (default: True)
        """
        self.backend = backend
        self.memory = MemoryManager()
        self._tensors: dict[int, dict[str, Any]] = {}
        
        # JIT optimization (TICKET-247)
        self._speculator = None
        self._pic = None
        self._jit_metrics = None
        
        if enable_jit:
            try:
                from ..jit.speculator import JITSpeculator
                from ..jit.inline_cache import PolymorphicInlineCache
                from ..jit.metrics import get_global_metrics
                
                self._speculator = JITSpeculator()
                self._pic = PolymorphicInlineCache()
                self._jit_metrics = get_global_metrics()
                
                logger.info("[RUNTIME] JIT speculation and PIC enabled")
            except ImportError as e:
                logger.warning(f"[RUNTIME] JIT not available: {e}")

        logger.info(f"[RUNTIME] Initialized NIR Runtime with backend: {backend}")

    # ================================
    # Memory Operations
    # ================================

    def mem_alloc(self, size: int, element_type: str = "i8", shape: tuple[int, ...] = ()) -> int:
        """Allocate memory region."""
        return self.memory.alloc(size, element_type, shape)

    def mem_free(self, region_id: int) -> bool:
        """Free memory region."""
        return self.memory.free(region_id)

    def mem_load(self, region_id: int, offset: int = 0, size: Optional[int] = None) -> bytes:
        """Load from memory region."""
        return self.memory.load(region_id, offset, size)

    def mem_store(self, region_id: int, data: bytes, offset: int = 0) -> None:
        """Store to memory region."""
        self.memory.store(region_id, data, offset)

    # ================================
    # Tensor Operations
    # ================================

    def tensor_new(
        self, shape: tuple[int, ...], dtype: str = "f32", fill_value: Optional[float] = None
    ) -> int:
        """Create new tensor and return its ID."""
        tensor = TensorOperations.tensor_new(shape, dtype, fill_value)
        tensor_id = tensor["id"]
        self._tensors[tensor_id] = tensor
        return tensor_id

    def tensor_op(self, op: str, *args, **kwargs) -> int:
        """
        Execute tensor operation.

        Args:
            op: Operation name
            *args: Operation arguments (tensor IDs or values)
            **kwargs: Operation keyword arguments

        Returns:
            Result tensor ID
        """
        # Resolve tensor IDs to tensor dicts
        resolved_args = []
        for arg in args:
            if isinstance(arg, int) and arg in self._tensors:
                resolved_args.append(self._tensors[arg])
            else:
                resolved_args.append(arg)

        # Dispatch to operation
        ops = {
            "new": TensorOperations.tensor_new,
            "matmul": TensorOperations.tensor_matmul,
            "add": TensorOperations.tensor_add,
            "mul": TensorOperations.tensor_mul,
            "div": TensorOperations.tensor_div,
            "relu": TensorOperations.tensor_relu,
            "softmax": TensorOperations.tensor_softmax,
            "transpose": TensorOperations.tensor_transpose,
            "reshape": TensorOperations.tensor_reshape,
            "concat": TensorOperations.tensor_concat,
            "slice": TensorOperations.tensor_slice,
            "gelu": AIOperations.gelu,
            "silu": AIOperations.silu,
            "tanh": AIOperations.tanh,
            "sigmoid": AIOperations.sigmoid,
        }

        if op not in ops:
            raise UnsupportedOperationError(f"Unknown tensor operation: {op}")

        result = ops[op](*resolved_args, **kwargs)
        result_id = result["id"]
        self._tensors[result_id] = result

        return result_id

    # ================================
    # AI Operations
    # ================================

    def ai_op(self, op: str, *args, **kwargs) -> int:
        """
        Execute AI operation.

        Args:
            op: Operation name
            *args: Operation arguments (tensor IDs or values)
            **kwargs: Operation keyword arguments

        Returns:
            Result tensor ID
        """
        # Resolve tensor IDs to tensor dicts
        resolved_args = []
        for arg in args:
            if isinstance(arg, int) and arg in self._tensors:
                resolved_args.append(self._tensors[arg])
            else:
                resolved_args.append(arg)

        # Dispatch to operation
        ops = {
            "attention_scaled_dot": AIOperations.attention_scaled_dot,
            "attention_multihead": AIOperations.attention_multihead,
            "layer_norm": AIOperations.layer_norm,
            "batch_norm": AIOperations.batch_norm,
            "rms_norm": AIOperations.rms_norm,
            "gelu": AIOperations.gelu,
            "silu": AIOperations.silu,
            "tanh": AIOperations.tanh,
            "sigmoid": AIOperations.sigmoid,
            "softmax_cross_entropy": AIOperations.softmax_cross_entropy,
            "embedding": AIOperations.embedding,
        }

        if op not in ops:
            raise UnsupportedOperationError(f"Unknown AI operation: {op}")

        result = ops[op](*resolved_args, **kwargs)
        result_id = result["id"]
        self._tensors[result_id] = result

        return result_id

    # ================================
    # Utility Methods
    # ================================

    def get_tensor(self, tensor_id: int) -> Optional[dict[str, Any]]:
        """Get tensor metadata by ID."""
        return self._tensors.get(tensor_id)

    def get_stats(self) -> dict[str, Any]:
        """Get runtime statistics."""
        stats = {
            "backend": self.backend,
            "memory": self.memory.get_stats(),
            "tensors": len(self._tensors),
            "tensor_ids": list(self._tensors.keys()),
            "jit_enabled": self._speculator is not None,
        }
        
        # Add JIT metrics if available (TICKET-247)
        if self._jit_metrics:
            stats["jit_metrics"] = self._jit_metrics.get_stats()
        
        if self._pic:
            pic_stats = self._pic.get_stats() if hasattr(self._pic, 'get_stats') else {}
            stats["pic_stats"] = pic_stats
        
        return stats

    def clear(self) -> None:
        """Clear all tensors and free memory."""
        self._tensors.clear()
        self.memory = MemoryManager()
        logger.info("[RUNTIME] Cleared all tensors and memory")


# ============================================================================
# Convenience Functions
# ============================================================================


def create_runtime(backend: str = "stub") -> NIRRuntime:
    """
    Create a NIR runtime instance.

    Args:
        backend: Backend type ("stub", "torch", "numpy")

    Returns:
        NIRRuntime instance
    """
    return NIRRuntime(backend=backend)


# ============================================================================
# Module Exports
# ============================================================================

__all__ = [
    # Exceptions
    "NIRRuntimeError",
    "TensorOperationError",
    "MemoryOperationError",
    "AIOperationError",
    "UnsupportedOperationError",
    # Memory
    "MemoryRegion",
    "MemoryManager",
    # Operations
    "TensorOperations",
    "AIOperations",
    # Runtime
    "NIRRuntime",
    "create_runtime",
]
