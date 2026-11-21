// memory.nc - NoodleCore Memory Management Primitives
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Low-level memory operations for self-hosting runtime.
// These are the building blocks for GC, FFI, and native code.

// Memory allocation types
type MemoryError = enum {
    OUT_OF_MEMORY,
    INVALID_POINTER,
    DOUBLE_FREE,
    BUFFER_OVERFLOW,
    NULL_POINTER
}

// Memory block header (for tracking allocations)
type MemoryBlock = struct {
    size: int64,
    flags: int64,
    next: *MemoryBlock,
    prev: *MemoryBlock
}

// Global memory state
let total_allocated: int64 = 0
let block_count: int64 = 0
let first_block: *MemoryBlock = null

// Allocate memory (malloc equivalent)
// Returns pointer to allocated memory, or null on failure
fn alloc(size: int64): *void {
    if size <= 0 {
        return null
    }
    
    // Align to 8 bytes
    let aligned_size: int64 = (size + 7) & ~7
    
    // Allocate via FFI to C runtime
    // In self-hosted mode, this will call the OS directly
    let ptr: *void = syscall_alloc(aligned_size + 16)  // +16 for header
    
    if ptr == null {
        return null
    }
    
    // Initialize header
    let block: *MemoryBlock = ptr as *MemoryBlock
    block.size = aligned_size
    block.flags = 0
    block.next = first_block
    block.prev = null
    
    if first_block != null {
        first_block.prev = block
    }
    first_block = block
    
    total_allocated = total_allocated + aligned_size
    block_count = block_count + 1
    
    // Return pointer after header
    return (ptr as int64 + 16) as *void
}

// Free memory (free equivalent)
fn free(ptr: *void): void {
    if ptr == null {
        return
    }
    
    // Get header
    let block: *MemoryBlock = (ptr as int64 - 16) as *MemoryBlock
    
    // Validate block
    if block.size <= 0 {
        return  // Invalid or already freed
    }
    
    // Remove from linked list
    if block.prev != null {
        block.prev.next = block.next
    } else {
        first_block = block.next
    }
    
    if block.next != null {
        block.next.prev = block.prev
    }
    
    // Update stats
    total_allocated = total_allocated - block.size
    block_count = block_count - 1
    
    // Mark as freed (but don't actually free for now - simple allocator)
    block.size = -block.size
}

// Copy memory (memcpy equivalent)
fn copy(dest: *void, src: *void, size: int64): *void {
    if dest == null || src == null || size <= 0 {
        return dest
    }
    
    let d: *int8 = dest as *int8
    let s: *int8 = src as *int8
    let i: int64 = 0
    
    while i < size {
        d[i] = s[i]
        i = i + 1
    }
    
    return dest
}

// Set memory (memset equivalent)
fn set(dest: *void, value: int64, size: int64): *void {
    if dest == null || size <= 0 {
        return dest
    }
    
    let d: *int8 = dest as *int8
    let v: int8 = (value & 255) as int8
    let i: int64 = 0
    
    while i < size {
        d[i] = v
        i = i + 1
    }
    
    return dest
}

// Get memory statistics
pub fn get_stats(): MemoryStats {
    return MemoryStats {
        total_allocated: total_allocated,
        block_count: block_count
    }
}

type MemoryStats = struct {
    total_allocated: int64,
    block_count: int64
}

// External syscall for allocation (will be provided by runtime)
extern fn syscall_alloc(size: int64): *void
