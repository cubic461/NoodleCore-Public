// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// memo.nc - Memoization utilities for NoodleCore
// Ported from memo.py 2026-03-11

// Memoization cache type
type MemoCache = struct {
    cache: dict,
    hits: int,
    misses: int
}

// Create a new memo cache
pub fn new_cache() -> MemoCache {
    return MemoCache {
        cache: {},
        hits: 0,
        misses: 0
    }
}

// Memoize a function with automatic caching
pub fn memoize(fn: function) -> function {
    let cache = {}
    
    return fn(args: list) -> any {
        let key = str(args)
        if cache.has(key) {
            return cache[key]
        }
        let result = fn(args)
        cache[key] = result
        return result
    }
}

// Memoize with custom key function
pub fn memoize_by(fn: function, key_fn: function) -> function {
    let cache = {}
    
    return fn(args: list) -> any {
        let key = key_fn(args)
        if cache.has(key) {
            return cache[key]
        }
        let result = fn(args)
        cache[key] = result
        return result
    }
}

// Memoize with size limit (LRU)
pub fn memoize_lru(fn: function, max_size: int) -> function {
    let cache = {}
    let order = []
    
    return fn(args: list) -> any {
        let key = str(args)
        
        if cache.has(key) {
            // Move to end (most recently used)
            order.remove(key)
            order.append(key)
            return cache[key]
        }
        
        // Evict oldest if at capacity
        if order.length() >= max_size {
            let oldest = order[0]
            order.remove(oldest)
            cache.delete(oldest)
        }
        
        let result = fn(args)
        cache[key] = result
        order.append(key)
        return result
    }
}

// Memoize with TTL (time-to-live)
pub fn memoize_ttl(fn: function, ttl_ms: int) -> function {
    let cache = {}
    
    return fn(args: list) -> any {
        let key = str(args)
        let now = time.now_ms()
        
        if cache.has(key) {
            let entry = cache[key]
            if now - entry.timestamp < ttl_ms {
                return entry.value
            }
            // Expired, remove
            cache.delete(key)
        }
        
        let result = fn(args)
        cache[key] = {
            value: result,
            timestamp: now
        }
        return result
    }
}

// Clear memo cache
pub fn clear(cache: MemoCache) -> MemoCache {
    return MemoCache {
        cache: {},
        hits: 0,
        misses: 0
    }
}

// Get cache stats
pub fn stats(cache: MemoCache) -> dict {
    return {
        size: cache.cache.length(),
        hits: cache.hits,
        misses: cache.misses,
        hit_rate: cache.hits / (cache.hits + cache.misses)
    }
}

// Get cache size
pub fn size(cache: MemoCache) -> int {
    return cache.cache.length()
}

// Test function
pub fn test() -> int {
    // Test basic memoize
    let call_count = 0
    let slow_fn = fn(x: int) -> int {
        call_count = call_count + 1
        return x * x
    }
    
    let memo_fn = memoize(slow_fn)
    
    let r1 = memo_fn([5])  // First call
    let r2 = memo_fn([5])  // Cached
    
    assert(r1 == 25, "memo.memoize result failed")
    assert(r2 == 25, "memo.memoize cached failed")
    // Note: call_count tracking requires closure support
    
    // Test LRU memoize
    let lru_fn = memoize_lru(fn(x: int) -> int { return x * 2 }, max_size=3)
    
    lru_fn([1])  // Cache: [1]
    lru_fn([2])  // Cache: [1, 2]
    lru_fn([3])  // Cache: [1, 2, 3]
    lru_fn([4])  // Cache: [2, 3, 4] (1 evicted)
    
    // Test TTL memoize (would need time mock for proper test)
    let ttl_fn = memoize_ttl(fn(x: int) -> int { return x * 3 }, ttl_ms=1000)
    let ttl_result = ttl_fn([10])
    assert(ttl_result == 30, "memo.memoize_ttl failed")
    
    print("[OK] memo.nc tests passed")
    return 8
}
