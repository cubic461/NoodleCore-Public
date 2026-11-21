// noodledb.nc - NoodleCore Tensor Database
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Native tensor storage and retrieval system.
// Provides in-memory tensor storage with metadata, filtering, and querying.

use "memory.nc"
use "types.nc"
use "errors.nc"
use "string.nc"
use "time.nc"
use "collections.nc"

// ========================================
// CONSTANTS
// ========================================

let TENSOR_TYPE_DENSE: int64 = 0
let TENSOR_TYPE_SPARSE: int64 = 1
let TENSOR_TYPE_QUANTIZED: int64 = 2
let TENSOR_TYPE_BITNET: int64 = 3
let TENSOR_TYPE_QUATERNARY: int64 = 4
let TENSOR_TYPE_EMBEDDING: int64 = 5
let TENSOR_TYPE_GRADIENT: int64 = 6

let DB_MAX_ID_LENGTH: int64 = 255
let DB_DEFAULT_MAX_SIZE: int64 = 1073741824  // 1GB

// ========================================
// DATA STRUCTURES
// ========================================

// Tensor metadata
type TensorMetadata = struct {
    id: *int8,
    id_len: int64,
    shape: *int32,
    shape_len: int64,
    dtype: *int8,
    tensor_type: int64,
    
    // Timestamps
    created_at: int64,
    updated_at: int64,
    
    // Size tracking
    size_bytes: int64,
    
    // Tagging
    tags: *int8,       // Comma-separated tags
    tags_len: int64,
    
    // Lineage
    parent_id: *int8,
    parent_id_len: int64,
    model_name: *int8,
    model_name_len: int64,
    layer_name: *int8,
    layer_name_len: int64,
    
    // Versioning
    version: int64,
    
    // Checksum (simple hash)
    checksum: int64
}

// Tensor data (stored tensor)
type TensorData = struct {
    metadata: TensorMetadata,
    data: *float32,
    data_len: int64,
    next: *TensorData    // Linked list for storage
}

// Tensor filter
type TensorFilter = struct {
    // Type filtering
    tensor_type: int64,
    has_tensor_type: int64,
    
    // Size filtering
    min_size: int64,
    has_min_size: int64,
    max_size: int64,
    has_max_size: int64,
    
    // Time filtering
    created_after: int64,
    has_created_after: int64,
    created_before: int64,
    has_created_before: int64,
    
    // Pagination
    limit: int64,
    offset: int64,
    
    // Tag filter
    tag_filter: *int8,
    tag_filter_len: int64
}

// Memory backend
type MemoryBackend = struct {
    tensors: *TensorData,   // Linked list head
    tensor_count: int64,
    max_size: int64,
    current_size: int64
}

// Backend statistics
type BackendStats = struct {
    count: int64,
    current_size: int64,
    max_size: int64,
    utilization: int64
}

// ========================================
// EXTERN DECLARATIONS (FFI)
// ========================================

extern fn __time_now_unix(): int64

// ========================================
// TENSOR METADATA
// ========================================

// Create new tensor metadata
fn tensor_metadata_new(id: *int8, id_len: int64, shape: *int32, shape_len: int64, dtype: *int8): TensorMetadata {
    let meta: TensorMetadata
    let now: int64 = __time_now_unix()
    
    meta.id = string_dup_len(id, id_len)
    meta.id_len = id_len
    meta.shape = shape
    meta.shape_len = shape_len
    meta.dtype = string_dup_len(dtype, string_len(dtype))
    meta.tensor_type = TENSOR_TYPE_DENSE
    
    meta.created_at = now
    meta.updated_at = now
    
    meta.size_bytes = 0
    meta.tags = null
    meta.tags_len = 0
    meta.parent_id = null
    meta.parent_id_len = 0
    meta.model_name = null
    meta.model_name_len = 0
    meta.layer_name = null
    meta.layer_name_len = 0
    meta.version = 1
    meta.checksum = 0
    
    return meta
}

// Free tensor metadata
fn tensor_metadata_free(meta: *TensorMetadata): void {
    if meta == null {
        return
    }
    
    if meta.id != null {
        free(meta.id as *void)
    }
    if meta.dtype != null {
        free(meta.dtype as *void)
    }
    if meta.tags != null {
        free(meta.tags as *void)
    }
    if meta.parent_id != null {
        free(meta.parent_id as *void)
    }
    if meta.model_name != null {
        free(meta.model_name as *void)
    }
    if meta.layer_name != null {
        free(meta.layer_name as *void)
    }
}

// Update timestamp
fn tensor_metadata_touch(meta: *TensorMetadata): void {
    if meta != null {
        meta.updated_at = __time_now_unix()
    }
}

// Get tensor type as string
fn tensor_type_to_string(tensor_type: int64): *int8 {
    if tensor_type == TENSOR_TYPE_DENSE { return "dense" }
    if tensor_type == TENSOR_TYPE_SPARSE { return "sparse" }
    if tensor_type == TENSOR_TYPE_QUANTIZED { return "quantized" }
    if tensor_type == TENSOR_TYPE_BITNET { return "bitnet" }
    if tensor_type == TENSOR_TYPE_QUATERNARY { return "quaternary" }
    if tensor_type == TENSOR_TYPE_EMBEDDING { return "embedding" }
    if tensor_type == TENSOR_TYPE_GRADIENT { return "gradient" }
    return "unknown"
}

// ========================================
// TENSOR FILTER
// ========================================

// Create new empty filter
fn tensor_filter_new(): TensorFilter {
    let filter: TensorFilter
    
    filter.tensor_type = 0
    filter.has_tensor_type = 0
    filter.min_size = 0
    filter.has_min_size = 0
    filter.max_size = 0
    filter.has_max_size = 0
    filter.created_after = 0
    filter.has_created_after = 0
    filter.created_before = 0
    filter.has_created_before = 0
    filter.limit = 0
    filter.offset = 0
    filter.tag_filter = null
    filter.tag_filter_len = 0
    
    return filter
}

// Check if metadata matches filter
fn tensor_filter_matches(filter: *TensorFilter, meta: *TensorMetadata): int64 {
    if filter == null || meta == null {
        return 0
    }
    
    // Tensor type filter
    if filter.has_tensor_type {
        if meta.tensor_type != filter.tensor_type {
            return 0
        }
    }
    
    // Size filters
    if filter.has_min_size {
        if meta.size_bytes < filter.min_size {
            return 0
        }
    }
    if filter.has_max_size {
        if meta.size_bytes > filter.max_size {
            return 0
        }
    }
    
    // Time filters
    if filter.has_created_after {
        if meta.created_at < filter.created_after {
            return 0
        }
    }
    if filter.has_created_before {
        if meta.created_at > filter.created_before {
            return 0
        }
    }
    
    return 1
}

// ========================================
// TENSOR DATA
// ========================================

// Create new tensor data
fn tensor_data_new(id: *int8, id_len: int64, shape: *int32, shape_len: int64, data: *float32, data_len: int64): *TensorData {
    let tensor: *TensorData = alloc_bytes(120) as *TensorData
    
    if tensor == null {
        return null
    }
    
    tensor.metadata = tensor_metadata_new(id, id_len, shape, shape_len, "f32")
    tensor.data = data
    tensor.data_len = data_len
    tensor.next = null
    
    // Calculate size
    tensor.metadata.size_bytes = data_len * 4  // float32 = 4 bytes
    
    return tensor
}

// Free tensor data
fn tensor_data_free(tensor: *TensorData): void {
    if tensor == null {
        return
    }
    
    tensor_metadata_free(&tensor.metadata)
    
    if tensor.data != null {
        free(tensor.data as *void)
    }
    
    free(tensor as *void)
}

// ========================================
// MEMORY BACKEND
// ========================================

// Create new memory backend
fn memory_backend_new(): *MemoryBackend {
    let backend: *MemoryBackend = alloc_bytes(32) as *MemoryBackend
    
    if backend == null {
        return null
    }
    
    backend.tensors = null
    backend.tensor_count = 0
    backend.max_size = DB_DEFAULT_MAX_SIZE
    backend.current_size = 0
    
    return backend
}

// Store tensor in backend
fn memory_backend_store(backend: *MemoryBackend, id: *int8, id_len: int64, shape: *int32, shape_len: int64, data: *float32, data_len: int64): int64 {
    if backend == null {
        return -1
    }
    
    // Validate ID
    if id_len == 0 || id_len > DB_MAX_ID_LENGTH {
        return -2  // Invalid ID
    }
    
    // Calculate size
    let size: int64 = data_len * 4
    
    // Check capacity
    if backend.current_size + size > backend.max_size {
        return -3  // Out of memory
    }
    
    // Check if ID already exists (update)
    let existing: *TensorData = memory_backend_find(backend, id, id_len)
    
    if existing != null {
        // Free old data
        if existing.data != null {
            backend.current_size = backend.current_size - existing.metadata.size_bytes
            free(existing.data as *void)
        }
        
        // Update
        existing.data = data
        existing.data_len = data_len
        existing.metadata.size_bytes = size
        existing.metadata.updated_at = __time_now_unix()
        backend.current_size = backend.current_size + size
        
        return 0
    }
    
    // Create new tensor
    let tensor: *TensorData = tensor_data_new(id, id_len, shape, shape_len, data, data_len)
    
    if tensor == null {
        return -4  // Allocation failed
    }
    
    // Add to linked list
    tensor.next = backend.tensors
    backend.tensors = tensor
    backend.tensor_count = backend.tensor_count + 1
    backend.current_size = backend.current_size + size
    
    return 0
}

// Find tensor by ID
fn memory_backend_find(backend: *MemoryBackend, id: *int8, id_len: int64): *TensorData {
    if backend == null || id == null {
        return null
    }
    
    let tensor: *TensorData = backend.tensors
    
    while tensor != null {
        if tensor.metadata.id_len == id_len {
            if string_n_equals(tensor.metadata.id, id, id_len) {
                return tensor
            }
        }
        tensor = tensor.next
    }
    
    return null
}

// Get tensor data
fn memory_backend_get(backend: *MemoryBackend, id: *int8, id_len: int64, out_data: **float32, out_len: *int64): int64 {
    if backend == null || id == null || out_data == null || out_len == null {
        return -1
    }
    
    let tensor: *TensorData = memory_backend_find(backend, id, id_len)
    
    if tensor == null {
        return -2  // Not found
    }
    
    out_data[0] = tensor.data
    out_len[0] = tensor.data_len
    
    return 0
}

// Delete tensor
fn memory_backend_delete(backend: *MemoryBackend, id: *int8, id_len: int64): int64 {
    if backend == null || id == null {
        return -1
    }
    
    let prev: *TensorData = null
    let tensor: *TensorData = backend.tensors
    
    while tensor != null {
        if tensor.metadata.id_len == id_len {
            if string_n_equals(tensor.metadata.id, id, id_len) {
                // Found - remove from list
                if prev == null {
                    backend.tensors = tensor.next
                } else {
                    prev.next = tensor.next
                }
                
                // Update stats
                backend.tensor_count = backend.tensor_count - 1
                backend.current_size = backend.current_size - tensor.metadata.size_bytes
                
                // Free
                tensor.data = null  // Don't free data, caller's responsibility
                tensor_data_free(tensor)
                
                return 0
            }
        }
        
        prev = tensor
        tensor = tensor.next
    }
    
    return -2  // Not found
}

// List tensors matching filter
fn memory_backend_list(backend: *MemoryBackend, filter: *TensorFilter, out_ids: **int8, out_lens: *int64, max_count: int64): int64 {
    if backend == null || out_ids == null || out_lens == null {
        return -1
    }
    
    let count: int64 = 0
    let skipped: int64 = 0
    let tensor: *TensorData = backend.tensors
    
    while tensor != null && count < max_count {
        if tensor_filter_matches(filter, &tensor.metadata) {
            if skipped >= filter.offset {
                out_ids[count] = tensor.metadata.id
                out_lens[count] = tensor.metadata.id_len
                count = count + 1
                
                if filter.limit > 0 && count >= filter.limit {
                    break
                }
            } else {
                skipped = skipped + 1
            }
        }
        tensor = tensor.next
    }
    
    return count
}

// Get backend statistics
fn memory_backend_stats(backend: *MemoryBackend): BackendStats {
    let stats: BackendStats
    
    if backend == null {
        stats.count = 0
        stats.current_size = 0
        stats.max_size = 0
        stats.utilization = 0
        return stats
    }
    
    stats.count = backend.tensor_count
    stats.current_size = backend.current_size
    stats.max_size = backend.max_size
    
    if backend.max_size > 0 {
        stats.utilization = (backend.current_size * 100) / backend.max_size
    } else {
        stats.utilization = 0
    }
    
    return stats
}

// Free backend
fn memory_backend_free(backend: *MemoryBackend): void {
    if backend == null {
        return
    }
    
    // Free all tensors (but not their data - caller's responsibility)
    let tensor: *TensorData = backend.tensors
    
    while tensor != null {
        let next: *TensorData = tensor.next
        tensor.data = null  // Don't free data
        tensor_data_free(tensor)
        tensor = next
    }
    
    free(backend as *void)
}

// Clear all tensors
fn memory_backend_clear(backend: *MemoryBackend): void {
    if backend == null {
        return
    }
    
    // Free all tensors
    let tensor: *TensorData = backend.tensors
    
    while tensor != null {
        let next: *TensorData = tensor.next
        tensor_data_free(tensor)
        tensor = next
    }
    
    backend.tensors = null
    backend.tensor_count = 0
    backend.current_size = 0
}

// Set max size
fn memory_backend_set_max_size(backend: *MemoryBackend, max_size: int64): void {
    if backend != null {
        backend.max_size = max_size
    }
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

// String duplication with length
pub fn string_dup_len(src: *int8, len: int64): *int8 {
    if src == null || len <= 0 {
        return null
    }
    
    let dst: *int8 = alloc_bytes(len + 1) as *int8
    
    if dst == null {
        return null
    }
    
    let i: int64 = 0
    while i < len {
        dst[i] = src[i]
        i = i + 1
    }
    dst[len] = 0
    
    return dst
}

// String length
pub fn string_len(s: *int8): int64 {
    if s == null {
        return 0
    }
    
    let len: int64 = 0
    while s[len] != 0 {
        len = len + 1
    }
    
    return len
}

// String equals with length
pub fn string_n_equals(a: *int8, b: *int8, len: int64): int64 {
    if a == null || b == null {
        return 0
    }
    
    let i: int64 = 0
    while i < len {
        if a[i] != b[i] {
            return 0
        }
        i = i + 1
    }
    
    return 1
}

// Simple hash function
fn tensor_hash(data: *float32, len: int64): int64 {
    if data == null || len == 0 {
        return 0
    }
    
    let hash: int64 = 5381
    let bytes: *int8 = data as *int8
    let byte_len: int64 = len * 4
    
    let i: int64 = 0
    while i < byte_len {
        hash = ((hash << 5) + hash) + bytes[i]
        i = i + 1
    }
    
    return hash
}

// ========================================
// TESTS
// ========================================

// Test memory backend
fn test_memory_backend(): int64 {
    let backend: *MemoryBackend = memory_backend_new()
    
    if backend == null {
        return 1  // Failed to create backend
    }
    
    // Create test data
    let data: *float32 = alloc_bytes(16) as *float32
    data[0] = 1.0
    data[1] = 2.0
    data[2] = 3.0
    data[3] = 4.0
    
    let shape: int32 = 4
    
    // Store tensor
    let result: int64 = memory_backend_store(backend, "test_tensor", 12, &shape, 1, data, 4)
    
    if result != 0 {
        memory_backend_free(backend)
        return 2  // Store failed
    }
    
    // Get tensor
    let out_data: *float32 = null
    let out_len: int64 = 0
    
    result = memory_backend_get(backend, "test_tensor", 12, &out_data, &out_len)
    
    if result != 0 {
        memory_backend_free(backend)
        return 3  // Get failed
    }
    
    if out_len != 4 {
        memory_backend_free(backend)
        return 4  // Wrong data length
    }
    
    // Check stats
    let stats: BackendStats = memory_backend_stats(backend)
    
    if stats.count != 1 {
        memory_backend_free(backend)
        return 5  // Wrong count
    }
    
    // Delete tensor
    result = memory_backend_delete(backend, "test_tensor", 12)
    
    if result != 0 {
        memory_backend_free(backend)
        return 6  // Delete failed
    }
    
    stats = memory_backend_stats(backend)
    
    if stats.count != 0 {
        memory_backend_free(backend)
        return 7  // Count should be 0
    }
    
    memory_backend_free(backend)
    
    return 0  // All tests passed
}
