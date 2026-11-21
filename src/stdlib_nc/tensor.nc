// Noodle Standard Library - Tensor Module
// Multi-dimensional array operations for AI/ML
// Copyright (c) 2026 Michael van Erp

// NBC Instructions: 0x60-0x6F (Tensor Operations)

// ============================================================================
// TENSOR CREATION
// ============================================================================

// Create new tensor with zeros
fn zeros(shape: [int]): tensor
    // Built-in fn - implemented in runtime
    // NBC Instruction: TENSOR_NEW 0x60
    return __builtin_tensor_zeros(shape)

// Create new tensor with ones
fn ones(shape: [int]): tensor
    return __builtin_tensor_ones(shape)

// Create tensor with random values (uniform -1 to 1)
fn random(shape: [int]): tensor
    return __builtin_tensor_random(shape)

// Create tensor from nested list
fn from_list(data: list): tensor
    // NBC Instruction: TENSOR_FROM_LIST 0x61
    return __builtin_tensor_from_list(data)

// ============================================================================
// TENSOR SHAPE OPERATIONS
// ============================================================================

// Get tensor shape as array of dimensions
pub fn shape(t: tensor): [int]
    // Built-in fn - returns array of dimension sizes
    return __builtin_tensor_shape(t)

// Get number of dimensions
fn ndim(t: tensor): int
    return __builtin_tensor_ndim(t)

// Get total number of elements
fn size(t: tensor): int
    return __builtin_tensor_size(t)

// Reshape tensor to new shape (must preserve total elements)
fn reshape(t: tensor, new_shape: [int]): tensor
    // NBC Instruction: TENSOR_RESHAPE 0x62
    return __builtin_tensor_reshape(t, new_shape)

// Flatten tensor to 1D
fn flatten(t: tensor): tensor
    let total: int = size(t)
    return reshape(t, [total])

// Add dimension at specified axis
fn expand_dims(t: tensor, axis: int): tensor
    return __builtin_tensor_expand_dims(t, axis)

// Remove single-dimensional entries
fn squeeze(t: tensor): tensor
    return __builtin_tensor_squeeze(t)

// ============================================================================
// TENSOR ARITHMETIC
// ============================================================================

// Element-wise addition
fn add(a: tensor, b: tensor): tensor
    return __builtin_tensor_add(a, b)

// Element-wise subtraction
fn sub(a: tensor, b: tensor): tensor
    return __builtin_tensor_sub(a, b)

// Element-wise multiplication
fn mul(a: tensor, b: tensor): tensor
    return __builtin_tensor_mul(a, b)

// Element-wise division
fn div(a: tensor, b: tensor): tensor
    return __builtin_tensor_div(a, b)

// Scalar addition
fn add_scalar(t: tensor, scalar: float): tensor
    return __builtin_tensor_add_scalar(t, scalar)

// Scalar multiplication
fn mul_scalar(t: tensor, scalar: float): tensor
    return __builtin_tensor_mul_scalar(t, scalar)

// ============================================================================
// MATRIX OPERATIONS
// ============================================================================

// Matrix multiplication (generalized for tensors)
// 2D: (m, k) @ (k, n) -> (m, n)
// Batch: (batch, m, k) @ (batch, k, n) -> (batch, m, n)
fn matmul(a: tensor, b: tensor): tensor
    // NBC Instruction: TENSOR_MATMUL 0x63
    return __builtin_tensor_matmul(a, b)

// Dot product for 1D tensors
pub fn dot(a: tensor, b: tensor): float
    return __builtin_tensor_dot(a, b)

// Transpose tensor (swap last two dims by default)
fn transpose(t: tensor): tensor
    // NBC Instruction: TENSOR_TRANSPOSE 0x64
    return __builtin_tensor_transpose(t)

// Transpose with specified axis order
fn transpose_axes(t: tensor, axes: [int]): tensor
    return __builtin_tensor_transpose_axes(t, axes)

// ============================================================================
// TENSOR MANIPULATION
// ============================================================================

// Concatenate tensors along axis
fn concat(tensors: [tensor], axis: int): tensor
    // NBC Instruction: TENSOR_CONCAT 0x65
    return __builtin_tensor_concat(tensors, axis)

// Stack tensors along new axis
pub fn stack(tensors: [tensor], axis: int): tensor
    return __builtin_tensor_stack(tensors, axis)

// Split tensor into N equal parts
fn tensor_split(t: tensor, parts: int, axis: int): [tensor]
    return __builtin_tensor_split(t, parts, axis)

// Slice tensor with start/stop indices per dimension
fn tensor_slice(t: tensor, start: [int], stop: [int]): tensor
    return __builtin_tensor_slice(t, start, stop)

// Get element at indices
fn get(t: tensor, indices: [int]): float
    return __builtin_tensor_get(t, indices)

// Set element at indices
fn set(t: tensor, indices: [int], value: float): void
    __builtin_tensor_set(t, indices, value)

// ============================================================================
// REDUCTION OPERATIONS
// ============================================================================

// Sum all elements
fn sum(t: tensor): float
    return __builtin_tensor_sum(t)

// Sum along axis
fn sum_axis(t: tensor, axis: int): tensor
    return __builtin_tensor_sum_axis(t, axis)

// Mean of all elements
fn mean(t: tensor): float
    let total: int = size(t)
    return sum(t) / __builtin_int_to_float(total)

// Mean along axis
fn mean_axis(t: tensor, axis: int): tensor
    return __builtin_tensor_mean_axis(t, axis)

// Maximum value
fn max(t: tensor): float
    return __builtin_tensor_max(t)

// Minimum value
fn min(t: tensor): float
    return __builtin_tensor_min(t)

// ============================================================================
// TRANSFORMATIONS
// ============================================================================

// Normalize tensor (zero mean, unit variance)
pub fn normalize(t: tensor, epsilon: float): tensor
    let mu: float = mean(t)
    let sigma: float = __builtin_tensor_std(t)
    return div(sub_scalar(t, mu), add_scalar(sigma, epsilon))

// Clip values to range
fn clip(t: tensor, min_val: float, max_val: float): tensor
    return __builtin_tensor_clip(t, min_val, max_val)

// Apply fn to each element (exp, log, etc.)
fn exp(t: tensor): tensor
    return __builtin_tensor_exp(t)

fn log(t: tensor): tensor
    return __builtin_tensor_log(t)

fn sqrt(t: tensor): tensor
    return __builtin_tensor_sqrt(t)

// ============================================================================
// BROADCASTING
// ============================================================================

// Broadcast tensor to target shape
fn broadcast_to(t: tensor, target_shape: [int]): tensor
    return __builtin_tensor_broadcast_to(t, target_shape)

// Tile tensor by repetitions
fn tile(t: tensor, reps: [int]): tensor
    return __builtin_tensor_tile(t, reps)

// ============================================================================
// UTILITY
// ============================================================================

// Check if two tensors have same shape
fn same_shape(a: tensor, b: tensor): bool
    let shape_a: [int] = shape(a)
    let shape_b: [int] = shape(b)
    return __builtin_array_equals(shape_a, shape_b)

// Copy tensor (deep copy)
fn copy(t: tensor): tensor
    return __builtin_tensor_copy(t)

// Check tensor equality (element-wise)
fn equals(a: tensor, b: tensor): bool
    if (!same_shape(a, b)):
        return false
    return __builtin_tensor_equals(a, b)
