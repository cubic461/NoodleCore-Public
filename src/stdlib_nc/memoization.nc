// memoization.nc - NoodleCore Memoization Module
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Function result caching for performance optimization.
// Provides cache structures and memoization utilities.

use "memory.nc"
use "collections.nc"
use "string.nc"

// ========================================
// CONSTANTS
// ========================================

let MEMO_CACHE_INITIAL_SIZE: int64 = 64
let MEMO_CACHE_MAX_SIZE: int64 = 1048576  // 1M entries
let MEMO_DEFAULT_TTL_MS: int64 = 3600000  // 1 hour

// ========================================
// DATA STRUCTURES
// ========================================

// Cache entry for int64 -> int64 mapping
type MemoEntryInt64 = struct {
    key: int64,
    value: int64,
    computed: bool,
    timestamp_ms: int64,
    ttl_ms: int64
}

// Cache entry for int64 -> float64 mapping
type MemoEntryFloat = struct {
    key: int64,
    value: float64,
    computed: bool,
    timestamp_ms: int64,
    ttl_ms: int64
}

// Cache entry for int64 -> pointer mapping
type MemoEntryPtr = struct {
    key: int64,
    value: *void,
    computed: bool,
    timestamp_ms: int64,
    ttl_ms: int64
}

// Int64 -> Int64 cache
type MemoCacheInt64 = struct {
    entries: *MemoEntryInt64,
    capacity: int64,
    count: int64,
    hits: int64,
    misses: int64,
    ttl_ms: int64
}

// Int64 -> Float64 cache
type MemoCacheFloat = struct {
    entries: *MemoEntryFloat,
    capacity: int64,
    count: int64,
    hits: int64,
    misses: int64,
    ttl_ms: int64
}

// Int64 -> Pointer cache
type MemoCachePtr = struct {
    entries: *MemoEntryPtr,
    capacity: int64,
    count: int64,
    hits: int64,
    misses: int64,
    ttl_ms: int64
}

// Cache statistics
type MemoStats = struct {
    capacity: int64,
    count: int64,
    hits: int64,
    misses: int64,
    hit_rate: float64,
    size_bytes: int64
}

// ========================================
// EXTERN DECLARATIONS (FFI)
// ========================================

extern fn __time_now_ms(): int64

// ========================================
// INT64 CACHE IMPLEMENTATION
// ========================================

// Create a new int64 cache
pub fn memo_cache_int64_new(): *MemoCacheInt64 {
    return memo_cache_int64_with_capacity(MEMO_CACHE_INITIAL_SIZE)
}

// Create int64 cache with specific capacity
fn memo_cache_int64_with_capacity(capacity: int64): *MemoCacheInt64 {
    let cache: *MemoCacheInt64 = alloc(48) as *MemoCacheInt64
    
    if cache == null {
        return null
    }
    
    cache.entries = alloc(capacity * 40) as *MemoEntryInt64  // 40 bytes per entry
    
    if cache.entries == null {
        free(cache as *void)
        return null
    }
    
    cache.capacity = capacity
    cache.count = 0
    cache.hits = 0
    cache.misses = 0
    cache.ttl_ms = MEMO_DEFAULT_TTL_MS
    
    // Initialize entries
    let i: int64 = 0
    while i < capacity {
        let entry: *MemoEntryInt64 = (cache.entries as int64 + i * 40) as *MemoEntryInt64
        entry.key = 0
        entry.value = 0
        entry.computed = false
        entry.timestamp_ms = 0
        entry.ttl_ms = MEMO_DEFAULT_TTL_MS
        i = i + 1
    }
    
    return cache
}

// Hash key to index
fn memo_hash_int64(key: int64, capacity: int64): int64 {
    // Simple multiplicative hash
    let hash: int64 = key
    hash = hash ^ (hash >> 30)
    hash = hash * 0xbf58476d1ce4e5b9
    hash = hash ^ (hash >> 27)
    hash = hash * 0x94d049bb133111eb
    hash = hash ^ (hash >> 31)
    
    if hash < 0 {
        hash = -hash
    }
    
    return hash % capacity
}

// Get value from int64 cache
pub fn memo_cache_int64_get(cache: *MemoCacheInt64, key: int64): int64 {
    if cache == null {
        return 0
    }
    
    let idx: int64 = memo_hash_int64(key, cache.capacity)
    let start_idx: int64 = idx
    
    // Linear probing
    let attempts: int64 = 0
    while attempts < cache.capacity {
        let entry: *MemoEntryInt64 = (cache.entries as int64 + idx * 40) as *MemoEntryInt64
        
        if !entry.computed {
            // Empty slot - not found
            break
        }
        
        if entry.key == key {
            // Check TTL
            let now: int64 = __time_now_ms()
            if entry.ttl_ms > 0 && (now - entry.timestamp_ms) > entry.ttl_ms {
                // Expired - treat as miss
                break
            }
            
            cache.hits = cache.hits + 1
            return entry.value
        }
        
        idx = (idx + 1) % cache.capacity
        attempts = attempts + 1
    }
    
    cache.misses = cache.misses + 1
    return 0
}

// Check if cache has key
pub fn memo_cache_int64_has(cache: *MemoCacheInt64, key: int64): bool {
    if cache == null {
        return false
    }
    
    let idx: int64 = memo_hash_int64(key, cache.capacity)
    let start_idx: int64 = idx
    
    let attempts: int64 = 0
    while attempts < cache.capacity {
        let entry: *MemoEntryInt64 = (cache.entries as int64 + idx * 40) as *MemoEntryInt64
        
        if !entry.computed {
            return false
        }
        
        if entry.key == key {
            // Check TTL
            let now: int64 = __time_now_ms()
            if entry.ttl_ms > 0 && (now - entry.timestamp_ms) > entry.ttl_ms {
                return false
            }
            return true
        }
        
        idx = (idx + 1) % cache.capacity
        attempts = attempts + 1
    }
    
    return false
}

// Set value in int64 cache
pub fn memo_cache_int64_set(cache: *MemoCacheInt64, key: int64, value: int64): bool {
    return memo_cache_int64_set_ttl(cache, key, value, cache.ttl_ms)
}

// Set value with custom TTL
fn memo_cache_int64_set_ttl(cache: *MemoCacheInt64, key: int64, value: int64, ttl_ms: int64): bool {
    if cache == null {
        return false
    }
    
    // Grow if needed
    if cache.count * 2 >= cache.capacity {
        if !memo_cache_int64_grow(cache) {
            return false
        }
    }
    
    let idx: int64 = memo_hash_int64(key, cache.capacity)
    
    let attempts: int64 = 0
    while attempts < cache.capacity {
        let entry: *MemoEntryInt64 = (cache.entries as int64 + idx * 40) as *MemoEntryInt64
        
        if !entry.computed {
            // Empty slot - insert here
            entry.key = key
            entry.value = value
            entry.computed = true
            entry.timestamp_ms = __time_now_ms()
            entry.ttl_ms = ttl_ms
            cache.count = cache.count + 1
            return true
        }
        
        if entry.key == key {
            // Update existing
            entry.value = value
            entry.timestamp_ms = __time_now_ms()
            entry.ttl_ms = ttl_ms
            return true
        }
        
        idx = (idx + 1) % cache.capacity
        attempts = attempts + 1
    }
    
    return false  // Table full
}

// Grow cache
fn memo_cache_int64_grow(cache: *MemoCacheInt64): bool {
    if cache == null {
        return false
    }
    
    let new_capacity: int64 = cache.capacity * 2
    if new_capacity > MEMO_CACHE_MAX_SIZE {
        return false
    }
    
    let old_entries: *MemoEntryInt64 = cache.entries
    let old_capacity: int64 = cache.capacity
    
    cache.entries = alloc(new_capacity * 40) as *MemoEntryInt64
    
    if cache.entries == null {
        cache.entries = old_entries
        return false
    }
    
    cache.capacity = new_capacity
    cache.count = 0
    
    // Initialize new entries
    let i: int64 = 0
    while i < new_capacity {
        let entry: *MemoEntryInt64 = (cache.entries as int64 + i * 40) as *MemoEntryInt64
        entry.key = 0
        entry.value = 0
        entry.computed = false
        entry.timestamp_ms = 0
        entry.ttl_ms = MEMO_DEFAULT_TTL_MS
        i = i + 1
    }
    
    // Rehash old entries
    i = 0
    while i < old_capacity {
        let old_entry: *MemoEntryInt64 = (old_entries as int64 + i * 40) as *MemoEntryInt64
        
        if old_entry.computed {
            memo_cache_int64_set(cache, old_entry.key, old_entry.value)
        }
        
        i = i + 1
    }
    
    free(old_entries as *void)
    return true
}

// Clear cache
pub fn memo_cache_int64_clear(cache: *MemoCacheInt64): void {
    if cache == null {
        return
    }
    
    let i: int64 = 0
    while i < cache.capacity {
        let entry: *MemoEntryInt64 = (cache.entries as int64 + i * 40) as *MemoEntryInt64
        entry.key = 0
        entry.value = 0
        entry.computed = false
        entry.timestamp_ms = 0
        i = i + 1
    }
    
    cache.count = 0
    cache.hits = 0
    cache.misses = 0
}

// Free cache
pub fn memo_cache_int64_free(cache: *MemoCacheInt64): void {
    if cache == null {
        return
    }
    
    if cache.entries != null {
        free(cache.entries as *void)
    }
    
    free(cache as *void)
}

// ========================================
// FLOAT CACHE IMPLEMENTATION
// ========================================

// Create a new float cache
fn memo_cache_float_new(): *MemoCacheFloat {
    return memo_cache_float_with_capacity(MEMO_CACHE_INITIAL_SIZE)
}

// Create float cache with specific capacity
fn memo_cache_float_with_capacity(capacity: int64): *MemoCacheFloat {
    let cache: *MemoCacheFloat = alloc(48) as *MemoCacheFloat
    
    if cache == null {
        return null
    }
    
    cache.entries = alloc(capacity * 48) as *MemoEntryFloat  // 48 bytes per entry
    
    if cache.entries == null {
        free(cache as *void)
        return null
    }
    
    cache.capacity = capacity
    cache.count = 0
    cache.hits = 0
    cache.misses = 0
    cache.ttl_ms = MEMO_DEFAULT_TTL_MS
    
    // Initialize entries
    let i: int64 = 0
    while i < capacity {
        let entry: *MemoEntryFloat = (cache.entries as int64 + i * 48) as *MemoEntryFloat
        entry.key = 0
        entry.value = 0.0
        entry.computed = false
        entry.timestamp_ms = 0
        entry.ttl_ms = MEMO_DEFAULT_TTL_MS
        i = i + 1
    }
    
    return cache
}

// Get value from float cache
fn memo_cache_float_get(cache: *MemoCacheFloat, key: int64): float64 {
    if cache == null {
        return 0.0
    }
    
    let idx: int64 = memo_hash_int64(key, cache.capacity)
    
    let attempts: int64 = 0
    while attempts < cache.capacity {
        let entry: *MemoEntryFloat = (cache.entries as int64 + idx * 48) as *MemoEntryFloat
        
        if !entry.computed {
            break
        }
        
        if entry.key == key {
            let now: int64 = __time_now_ms()
            if entry.ttl_ms > 0 && (now - entry.timestamp_ms) > entry.ttl_ms {
                break
            }
            
            cache.hits = cache.hits + 1
            return entry.value
        }
        
        idx = (idx + 1) % cache.capacity
        attempts = attempts + 1
    }
    
    cache.misses = cache.misses + 1
    return 0.0
}

// Set value in float cache
fn memo_cache_float_set(cache: *MemoCacheFloat, key: int64, value: float64): bool {
    if cache == null {
        return false
    }
    
    // Grow if needed
    if cache.count * 2 >= cache.capacity {
        let new_capacity: int64 = cache.capacity * 2
        if new_capacity > MEMO_CACHE_MAX_SIZE {
            return false
        }
        
        // Realloc logic would go here
        // For now, just return false if full
        return false
    }
    
    let idx: int64 = memo_hash_int64(key, cache.capacity)
    
    let attempts: int64 = 0
    while attempts < cache.capacity {
        let entry: *MemoEntryFloat = (cache.entries as int64 + idx * 48) as *MemoEntryFloat
        
        if !entry.computed {
            entry.key = key
            entry.value = value
            entry.computed = true
            entry.timestamp_ms = __time_now_ms()
            cache.count = cache.count + 1
            return true
        }
        
        if entry.key == key {
            entry.value = value
            entry.timestamp_ms = __time_now_ms()
            return true
        }
        
        idx = (idx + 1) % cache.capacity
        attempts = attempts + 1
    }
    
    return false
}

// Free float cache
fn memo_cache_float_free(cache: *MemoCacheFloat): void {
    if cache == null {
        return
    }
    
    if cache.entries != null {
        free(cache.entries as *void)
    }
    
    free(cache as *void)
}

// ========================================
// POINTER CACHE IMPLEMENTATION
// ========================================

// Create a new pointer cache
fn memo_cache_ptr_new(): *MemoCachePtr {
    return memo_cache_ptr_with_capacity(MEMO_CACHE_INITIAL_SIZE)
}

// Create pointer cache with specific capacity
fn memo_cache_ptr_with_capacity(capacity: int64): *MemoCachePtr {
    let cache: *MemoCachePtr = alloc(48) as *MemoCachePtr
    
    if cache == null {
        return null
    }
    
    cache.entries = alloc(capacity * 48) as *MemoEntryPtr  // 48 bytes per entry
    
    if cache.entries == null {
        free(cache as *void)
        return null
    }
    
    cache.capacity = capacity
    cache.count = 0
    cache.hits = 0
    cache.misses = 0
    cache.ttl_ms = MEMO_DEFAULT_TTL_MS
    
    // Initialize entries
    let i: int64 = 0
    while i < capacity {
        let entry: *MemoEntryPtr = (cache.entries as int64 + i * 48) as *MemoEntryPtr
        entry.key = 0
        entry.value = null
        entry.computed = false
        entry.timestamp_ms = 0
        entry.ttl_ms = MEMO_DEFAULT_TTL_MS
        i = i + 1
    }
    
    return cache
}

// Get value from pointer cache
fn memo_cache_ptr_get(cache: *MemoCachePtr, key: int64): *void {
    if cache == null {
        return null
    }
    
    let idx: int64 = memo_hash_int64(key, cache.capacity)
    
    let attempts: int64 = 0
    while attempts < cache.capacity {
        let entry: *MemoEntryPtr = (cache.entries as int64 + idx * 48) as *MemoEntryPtr
        
        if !entry.computed {
            break
        }
        
        if entry.key == key {
            let now: int64 = __time_now_ms()
            if entry.ttl_ms > 0 && (now - entry.timestamp_ms) > entry.ttl_ms {
                break
            }
            
            cache.hits = cache.hits + 1
            return entry.value
        }
        
        idx = (idx + 1) % cache.capacity
        attempts = attempts + 1
    }
    
    cache.misses = cache.misses + 1
    return null
}

// Set value in pointer cache
fn memo_cache_ptr_set(cache: *MemoCachePtr, key: int64, value: *void): bool {
    if cache == null {
        return false
    }
    
    if cache.count * 2 >= cache.capacity {
        return false
    }
    
    let idx: int64 = memo_hash_int64(key, cache.capacity)
    
    let attempts: int64 = 0
    while attempts < cache.capacity {
        let entry: *MemoEntryPtr = (cache.entries as int64 + idx * 48) as *MemoEntryPtr
        
        if !entry.computed {
            entry.key = key
            entry.value = value
            entry.computed = true
            entry.timestamp_ms = __time_now_ms()
            cache.count = cache.count + 1
            return true
        }
        
        if entry.key == key {
            entry.value = value
            entry.timestamp_ms = __time_now_ms()
            return true
        }
        
        idx = (idx + 1) % cache.capacity
        attempts = attempts + 1
    }
    
    return false
}

// Free pointer cache
fn memo_cache_ptr_free(cache: *MemoCachePtr): void {
    if cache == null {
        return
    }
    
    if cache.entries != null {
        free(cache.entries as *void)
    }
    
    free(cache as *void)
}

// ========================================
// MEMOIZATION HELPERS
// ========================================

// Get-or-compute pattern for int64
// Returns cached value or computes and caches new value
fn memo_get_or_compute_int64(cache: *MemoCacheInt64, key: int64, compute_fn: fn(int64) -> int64): int64 {
    // Check cache first
    if memo_cache_int64_has(cache, key) {
        return memo_cache_int64_get(cache, key)
    }
    
    // Compute value
    let result: int64 = compute_fn(key)
    
    // Cache result
    memo_cache_int64_set(cache, key, result)
    
    return result
}

// ========================================
// FIBONACCI MEMOIZATION EXAMPLE
// ========================================

// Memoized Fibonacci - iterative with cache
fn memo_fib(cache: *MemoCacheInt64, n: int64): int64 {
    if n <= 1 {
        return n
    }
    
    // Check cache
    if memo_cache_int64_has(cache, n) {
        return memo_cache_int64_get(cache, n)
    }
    
    // Compute iteratively
    let a: int64 = 0
    let b: int64 = 1
    let i: int64 = 2
    
    // First check if we have cached values
    if memo_cache_int64_has(cache, n - 1) && memo_cache_int64_has(cache, n - 2) {
        let prev1: int64 = memo_cache_int64_get(cache, n - 1)
        let prev2: int64 = memo_cache_int64_get(cache, n - 2)
        let result: int64 = prev1 + prev2
        memo_cache_int64_set(cache, n, result)
        return result
    }
    
    // Build up from smaller values
    while i <= n {
        if !memo_cache_int64_has(cache, i) {
            memo_cache_int64_set(cache, i, a + b)
        }
        let temp: int64 = a + b
        a = b
        b = temp
        i = i + 1
    }
    
    return memo_cache_int64_get(cache, n)
}

// Simple memoized Fibonacci without external cache
// Uses global cache
let fib_cache: *MemoCacheInt64 = null

fn memo_fib_simple(n: int64): int64 {
    if fib_cache == null {
        fib_cache = memo_cache_int64_new()
    }
    
    if n <= 1 {
        return n
    }
    
    if memo_cache_int64_has(fib_cache, n) {
        return memo_cache_int64_get(fib_cache, n)
    }
    
    let a: int64 = memo_fib_simple(n - 1)
    let b: int64 = memo_fib_simple(n - 2)
    let result: int64 = a + b
    
    memo_cache_int64_set(fib_cache, n, result)
    
    return result
}

// ========================================
// STATISTICS
// ========================================

// Get cache statistics
fn memo_cache_int64_stats(cache: *MemoCacheInt64): MemoStats {
    let stats: MemoStats
    
    if cache == null {
        stats.capacity = 0
        stats.count = 0
        stats.hits = 0
        stats.misses = 0
        stats.hit_rate = 0.0
        stats.size_bytes = 0
        return stats
    }
    
    stats.capacity = cache.capacity
    stats.count = cache.count
    stats.hits = cache.hits
    stats.misses = cache.misses
    
    let total: int64 = cache.hits + cache.misses
    if total > 0 {
        stats.hit_rate = (cache.hits as float64) / (total as float64) * 100.0
    } else {
        stats.hit_rate = 0.0
    }
    
    stats.size_bytes = cache.capacity * 40  // 40 bytes per entry
    
    return stats
}

// Format stats as string
fn memo_stats_to_string(stats: MemoStats): *int8 {
    // This would require sprintf-style formatting
    // For now, return a simple description
    return "Cache stats: capacity, count, hits, misses, hit_rate%"
}

// Reset statistics (keep data)
fn memo_cache_int64_reset_stats(cache: *MemoCacheInt64): void {
    if cache != null {
        cache.hits = 0
        cache.misses = 0
    }
}

// Set TTL for cache
fn memo_cache_int64_set_ttl_only(cache: *MemoCacheInt64, ttl_ms: int64): void {
    if cache != null {
        cache.ttl_ms = ttl_ms
    }
}
