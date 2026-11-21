// cache.nc - In-Memory Caching System
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Generic caching utilities:
// - Simple key-value cache
// - LRU (Least Recently Used) cache
// - TTL (Time-To-Live) cache
// - LFU (Least Frequently Used) cache
//
// Usage:
//   use "cache.nc"
//   let cache: *Cache = cache_lru_new(1000)
//   cache_set(cache, "key", value)
//   let value: *void = cache_get(cache, "key")

use "collections.nc"
use "memory.nc"
use "time.nc"

// ========================================
// CACHE TYPES
// ========================================

// Simple cache entry
type CacheEntry = struct {
    key: *void,           // Cache key
    value: *void,         // Cached value
    created_at: int64,    // Creation timestamp (ms)
    expires_at: int64,    // Expiration timestamp (ms), 0 = never
    access_count: int64,  // Number of times accessed (for LFU)
    last_access: int64    // Last access timestamp (for LRU)
}

// Simple key-value cache
type Cache = struct {
    entries: *Dict,       // Key -> CacheEntry
    max_size: int64,      // Maximum entries (0 = unlimited)
    ttl_ms: int64,        // Default TTL in milliseconds (0 = no TTL)
    hit_count: int64,     // Cache hit count
    miss_count: int64,    // Cache miss count
    gc_obj: *GCObject     // GC tracking
}

// LRU Cache with access ordering
type LRUCache = struct {
    cache: *Cache,        // Base cache
    access_order: *List,  // Keys in access order (MRU first)
    gc_obj: *GCObject     // GC tracking
}

// ========================================
// SIMPLE CACHE
// ========================================

// Create a new simple cache
fn cache_new(): *Cache {
    return cache_new_with_options(0, 0)
}

// Create cache with max size
fn cache_new_with_max_size(max_size: int64): *Cache {
    return cache_new_with_options(max_size, 0)
}

// Create cache with TTL
fn cache_new_with_ttl(ttl_ms: int64): *Cache {
    return cache_new_with_options(0, ttl_ms)
}

// Create cache with options
fn cache_new_with_options(max_size: int64, ttl_ms: int64): *Cache {
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let cache: *Cache = gc_obj.data as *Cache
    
    cache.entries = dict_new()
    cache.max_size = max_size
    cache.ttl_ms = ttl_ms
    cache.hit_count = 0
    cache.miss_count = 0
    cache.gc_obj = gc_obj
    
    if cache.entries == null {
        gc_release(gc_obj)
        return null
    }
    
    return cache
}

// Set value in cache
fn cache_set(cache: *Cache, key: *void, value: *void): bool {
    return cache_set_with_ttl(cache, key, value, 0)
}

// Set value with custom TTL
fn cache_set_with_ttl(cache: *Cache, key: *void, value: *void, ttl_ms: int64): bool {
    if cache == null || key == null {
        return false
    }
    
    // Check if eviction needed
    if cache.max_size > 0 && dict_len(cache.entries) >= cache.max_size {
        if !cache_evict_one(cache) {
            return false
        }
    }
    
    // Create entry
    let entry: *CacheEntry = alloc(48) as *CacheEntry
    if entry == null {
        return false
    }
    
    let now: int64 = time_now_ms()
    
    entry.key = key
    entry.value = value
    entry.created_at = now
    entry.expires_at = if ttl_ms > 0 { now + ttl_ms } else { if cache.ttl_ms > 0 { now + cache.ttl_ms } else { 0 } }
    entry.access_count = 0
    entry.last_access = now
    
    return dict_put(cache.entries, key, entry as *void)
}

// Get value from cache
fn cache_get(cache: *Cache, key: *void): *void {
    if cache == null || key == null {
        return null
    }
    
    let entry: *CacheEntry = dict_get(cache.entries, key) as *CacheEntry
    
    if entry == null {
        cache.miss_count = cache.miss_count + 1
        return null
    }
    
    // Check expiration
    if entry.expires_at > 0 && time_now_ms() > entry.expires_at {
        cache_remove(cache, key)
        cache.miss_count = cache.miss_count + 1
        return null
    }
    
    // Update access stats
    entry.access_count = entry.access_count + 1
    entry.last_access = time_now_ms()
    
    cache.hit_count = cache.hit_count + 1
    return entry.value
}

// Get value or compute if missing
fn cache_get_or_compute(cache: *Cache, key: *void, compute_fn: fn(*void): *void): *void {
    let value: *void = cache_get(cache, key)
    
    if value != null {
        return value
    }
    
    // Compute value
    value = compute_fn(key)
    
    if value != null {
        cache_set(cache, key, value)
    }
    
    return value
}

// Check if key exists
fn cache_has(cache: *Cache, key: *void): bool {
    if cache == null || key == null {
        return false
    }
    
    let entry: *CacheEntry = dict_get(cache.entries, key) as *CacheEntry
    
    if entry == null {
        return false
    }
    
    // Check expiration
    if entry.expires_at > 0 && time_now_ms() > entry.expires_at {
        cache_remove(cache, key)
        return false
    }
    
    return true
}

// Remove key from cache
fn cache_remove(cache: *Cache, key: *void): bool {
    if cache == null || key == null {
        return false
    }
    
    let entry: *CacheEntry = dict_remove(cache.entries, key) as *CacheEntry
    
    if entry != null {
        free(entry as *void)
        return true
    }
    
    return false
}

// Clear all entries
fn cache_clear(cache: *Cache): void {
    if cache == null {
        return
    }
    
    // Free all entries
    let keys: *List = dict_keys(cache.entries)
    if keys != null {
        let i: int64 = 0
        while i < list_len(keys) {
            let key: *void = list_get(keys, i)
            let entry: *CacheEntry = dict_get(cache.entries, key) as *CacheEntry
            if entry != null {
                free(entry as *void)
            }
            i = i + 1
        }
        list_free(keys)
    }
    
    dict_clear(cache.entries)
    cache.hit_count = 0
    cache.miss_count = 0
}

// Get cache size
fn cache_size(cache: *Cache): int64 {
    if cache == null {
        return 0
    }
    return dict_len(cache.entries)
}

// Get cache statistics
fn cache_stats(cache: *Cache): *Dict {
    if cache == null {
        return null
    }
    
    let stats: *Dict = dict_new()
    if stats == null {
        return null
    }
    
    dict_put(stats, "size" as *void, cache_size(cache) as *void)
    dict_put(stats, "max_size" as *void, cache.max_size as *void)
    dict_put(stats, "hit_count" as *void, cache.hit_count as *void)
    dict_put(stats, "miss_count" as *void, cache.miss_count as *void)
    
    let total: int64 = cache.hit_count + cache.miss_count
    let hit_rate: float = if total > 0 { cache.hit_count as float / total as float } else { 0.0 }
    dict_put(stats, "hit_rate" as *void, hit_rate as *void)
    
    return stats
}

// Evict one entry (random for simple cache)
fn cache_evict_one(cache: *Cache): bool {
    if cache == null || dict_len(cache.entries) == 0 {
        return false
    }
    
    let keys: *List = dict_keys(cache.entries)
    if keys == null || list_len(keys) == 0 {
        return false
    }
    
    let key: *void = list_get(keys, 0)
    list_free(keys)
    
    return cache_remove(cache, key)
}

// Remove expired entries
fn cache_cleanup(cache: *Cache): int64 {
    if cache == null {
        return 0
    }
    
    let removed: int64 = 0
    let keys: *List = dict_keys(cache.entries)
    
    if keys == null {
        return 0
    }
    
    let now: int64 = time_now_ms()
    let i: int64 = 0
    
    while i < list_len(keys) {
        let key: *void = list_get(keys, i)
        let entry: *CacheEntry = dict_get(cache.entries, key) as *CacheEntry
        
        if entry != null && entry.expires_at > 0 && now > entry.expires_at {
            cache_remove(cache, key)
            removed = removed + 1
        }
        
        i = i + 1
    }
    
    list_free(keys)
    return removed
}

// Free cache
fn cache_free(cache: *Cache): void {
    if cache == null {
        return
    }
    
    cache_clear(cache)
    
    if cache.entries != null {
        dict_free(cache.entries)
    }
    
    if cache.gc_obj != null {
        gc_release(cache.gc_obj)
    }
}

// ========================================
// LRU CACHE
// ========================================

// Create LRU cache
fn cache_lru_new(max_size: int64): *LRUCache {
    if max_size <= 0 {
        return null
    }
    
    let gc_obj: *GCObject = gc_alloc(24, null, false)
    if gc_obj == null {
        return null
    }
    
    let lru: *LRUCache = gc_obj.data as *LRUCache
    
    lru.cache = cache_new_with_max_size(max_size)
    lru.access_order = list_new(8)
    lru.gc_obj = gc_obj
    
    if lru.cache == null || lru.access_order == null {
        if lru.cache != null {
            cache_free(lru.cache)
        }
        if lru.access_order != null {
            list_free(lru.access_order)
        }
        gc_release(gc_obj)
        return null
    }
    
    return lru
}

// Set value in LRU cache
fn cache_lru_set(lru: *LRUCache, key: *void, value: *void): bool {
    if lru == null {
        return false
    }
    
    // Remove key from access order if exists
    cache_lru_remove_from_order(lru, key)
    
    // Add to front (MRU position)
    list_insert(lru.access_order, 0, key)
    
    return cache_set(lru.cache, key, value)
}

// Get value from LRU cache
fn cache_lru_get(lru: *LRUCache, key: *void): *void {
    if lru == null {
        return null
    }
    
    let value: *void = cache_get(lru.cache, key)
    
    if value != null {
        // Move to front (MRU position)
        cache_lru_remove_from_order(lru, key)
        list_insert(lru.access_order, 0, key)
    }
    
    return value
}

// Remove from access order list
fn cache_lru_remove_from_order(lru: *LRUCache, key: *void): void {
    if lru == null || lru.access_order == null {
        return
    }
    
    let idx: int64 = list_index_of(lru.access_order, key)
    if idx >= 0 {
        list_remove(lru.access_order, idx)
    }
}

// Evict least recently used
fn cache_lru_evict(lru: *LRUCache): bool {
    if lru == null || list_len(lru.access_order) == 0 {
        return false
    }
    
    // Get LRU key (last in list)
    let key: *void = list_last(lru.access_order)
    cache_lru_remove_from_order(lru, key)
    
    return cache_remove(lru.cache, key)
}

// Free LRU cache
fn cache_lru_free(lru: *LRUCache): void {
    if lru == null {
        return
    }
    
    if lru.cache != null {
        cache_free(lru.cache)
    }
    
    if lru.access_order != null {
        list_free(lru.access_order)
    }
    
    if lru.gc_obj != null {
        gc_release(lru.gc_obj)
    }
}

// ========================================
// TTL CACHE (Time-Based Eviction)
// ========================================

// Create TTL cache with default TTL
fn cache_ttl_new(ttl_ms: int64, max_size: int64): *Cache {
    let cache: *Cache = cache_new_with_options(max_size, ttl_ms)
    return cache
}

// Refresh TTL for a key
fn cache_ttl_refresh(cache: *Cache, key: *void, ttl_ms: int64): bool {
    if cache == null || key == null {
        return false
    }
    
    let entry: *CacheEntry = dict_get(cache.entries, key) as *CacheEntry
    if entry == null {
        return false
    }
    
    entry.expires_at = time_now_ms() + ttl_ms
    return true
}

// Get remaining TTL for a key
fn cache_ttl_remaining(cache: *Cache, key: *void): int64 {
    if cache == null || key == null {
        return -1
    }
    
    let entry: *CacheEntry = dict_get(cache.entries, key) as *CacheEntry
    if entry == null {
        return -1
    }
    
    if entry.expires_at == 0 {
        return -1  // No TTL
    }
    
    let remaining: int64 = entry.expires_at - time_now_ms()
    return if remaining > 0 { remaining } else { 0 }
}

// ========================================
// LFU CACHE (Frequency-Based Eviction)
// ========================================

// Evict least frequently used
fn cache_lfu_evict(cache: *Cache): bool {
    if cache == null || dict_len(cache.entries) == 0 {
        return false
    }
    
    let keys: *List = dict_keys(cache.entries)
    if keys == null {
        return false
    }
    
    let lfu_key: *void = null
    let lfu_count: int64 = 9223372036854775807  // Max int64
    
    let i: int64 = 0
    while i < list_len(keys) {
        let key: *void = list_get(keys, i)
        let entry: *CacheEntry = dict_get(cache.entries, key) as *CacheEntry
        
        if entry != null && entry.access_count < lfu_count {
            lfu_count = entry.access_count
            lfu_key = key
        }
        
        i = i + 1
    }
    
    list_free(keys)
    
    if lfu_key != null {
        return cache_remove(cache, lfu_key)
    }
    
    return false
}

// ========================================
// HELPER FUNCTIONS
// ========================================

// Get current time in milliseconds
pub fn time_now_ms(): int64 {
    // Built-in function
    return __builtin_time_now_ms()
}
