// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Cache Manager - Thread-safe LRU cache for compiled JIT artifacts
// 
// Provides O(1) get/set operations with automatic eviction when max size is reached.
// Includes statistics tracking and eviction callbacks for cleanup.

import threading.RLock
import collections.OrderedDict

/// Thread-safe LRU cache for JIT compiled code and artifacts.
/// 
/// Features:
/// - O(1) get/set operations using OrderedDict
/// - Configurable max size with automatic LRU eviction
/// - Thread-safe via reentrant lock
/// - Hit/miss statistics for monitoring
/// - Optional eviction callback for cleanup
/// 
/// Usage:
///     var cache = JITCache(max_size=1000)
///     cache.put("func_hash", compiled_code)
///     var result = cache.get("func_hash")
///     var stats = cache.get_stats()
class JITCache {
    // Private fields
    _max_size: int
    _cache: OrderedDict[str, any]
    _lock: RLock
    _eviction_callback: fn(str, any) -> void?
    _hits: int
    _misses: int

    /// Initialize the LRU cache.
    /// 
    /// Args:
    ///     max_size: Maximum number of entries before eviction (default: 1000)
    ///     eviction_callback: Optional callback(key, value) called on eviction
    ///                       for cleanup of evicted entries
    fn init(max_size: int = 1000, eviction_callback: fn(str, any) -> void? = null) {
        if max_size <= 0 {
            raise ValueError("max_size must be positive")
        }
        
        this._max_size = max_size
        this._cache = OrderedDict()
        this._lock = RLock()
        this._eviction_callback = eviction_callback
        
        // Statistics
        this._hits = 0
        this._misses = 0
    }

    /// Retrieve a cached value by key.
    /// 
    /// Updates access order for LRU tracking. O(1) operation.
    /// 
    /// Args:
    ///     key: Cache key to look up
    ///     
    /// Returns:
    ///     Cached value if found, None otherwise
    fn get(key: str) -> any? {
        with this._lock {
            if key in this._cache {
                // Move to end (most recently used)
                this._cache.move_to_end(key)
                this._hits += 1
                return this._cache[key]
            } else {
                this._misses += 1
                return null
            }
        }
    }

    /// Store a value in the cache.
    /// 
    /// If key exists, updates value and access order.
    /// If at capacity, evicts least recently used entry.
    /// O(1) operation.
    /// 
    /// Args:
    ///     key: Cache key
    ///     value: Value to cache
    fn put(key: str, value: any) -> void {
        with this._lock {
            if key in this._cache {
                // Update existing: remove old, add new at end
                delete this._cache[key]
            } else if len(this._cache) >= this._max_size {
                // Evict least recently used (first item)
                this._evict_lru()
            }
            
            this._cache[key] = value
        }
    }

    /// Evict the least recently used entry.
    /// 
    /// Must be called with lock held.
    fn _evict_lru() -> void {
        if not this._cache {
            return
        }
        
        // popitem(last=False) removes first (oldest) item
        var (key, value) = this._cache.popitem(last=false)
        
        if this._eviction_callback != null {
            try {
                this._eviction_callback(key, value)
            } catch Exception {
                // Don't let callback errors break cache operation
            }
        }
    }

    /// Check if a key exists in the cache.
    /// 
    /// Args:
    ///     key: Cache key to check
    ///     
    /// Returns:
    ///     True if key exists, False otherwise
    fn contains(key: str) -> bool {
        with this._lock {
            return key in this._cache
        }
    }

    /// Remove a specific key from the cache.
    /// 
    /// Args:
    ///     key: Cache key to remove
    ///     
    /// Returns:
    ///     True if key was removed, False if not found
    fn remove(key: str) -> bool {
        with this._lock {
            if key in this._cache {
                delete this._cache[key]
                return true
            }
            return false
        }
    }

    /// Clear all entries from the cache.
    /// 
    /// Returns:
    ///     Number of entries that were cleared
    fn clear() -> int {
        with this._lock {
            var count = len(this._cache)
            this._cache.clear()
            return count
        }
    }

    /// Get current number of entries in cache.
    /// 
    /// Returns:
    ///     Current cache size
    fn size() -> int {
        with this._lock {
            return len(this._cache)
        }
    }

    /// Get cache statistics.
    /// 
    /// Returns:
    ///     Dictionary with hits, misses, hit_rate, size, max_size
    fn get_stats() -> dict[str, any] {
        with this._lock {
            var total = this._hits + this._misses
            var hit_rate = 0.0
            if total > 0 {
                hit_rate = (this._hits / total) * 100.0
            }
            
            return {
                "hits": this._hits,
                "misses": this._misses,
                "hit_rate": round(hit_rate, 2),
                "size": len(this._cache),
                "max_size": this._max_size
            }
        }
    }

    /// Reset hit/miss statistics to zero.
    fn reset_stats() -> void {
        with this._lock {
            this._hits = 0
            this._misses = 0
        }
    }

    /// Resize the cache capacity.
    /// 
    /// Evicts entries if new size is smaller than current size.
    /// 
    /// Args:
    ///     new_max_size: New maximum capacity
    ///     
    /// Returns:
    ///     Number of entries evicted during resize
    fn resize(new_max_size: int) -> int {
        if new_max_size <= 0 {
            raise ValueError("new_max_size must be positive")
        }
        
        with this._lock {
            this._max_size = new_max_size
            var evicted = 0
            
            while len(this._cache) > this._max_size {
                this._evict_lru()
                evicted += 1
            }
            
            return evicted
        }
    }

    /// Get all cache keys in LRU order (oldest first).
    /// 
    /// Returns:
    ///     List of cache keys
    fn get_all_keys() -> list[str] {
        with this._lock {
            return list(this._cache.keys())
        }
    }

    /// Get value without updating LRU order.
    /// 
    /// Does not count as hit or miss.
    /// 
    /// Args:
    ///     key: Cache key to look up
    ///     
    /// Returns:
    ///     Cached value if found, None otherwise
    fn peek(key: str) -> any? {
        with this._lock {
            return this._cache.get(key)
        }
    }

    /// Return current cache size.
    fn __len__() -> int {
        return this.size()
    }

    /// Support 'in' operator.
    fn __contains__(key: str) -> bool {
        return this.contains(key)
    }

    /// Return string representation.
    fn __repr__() -> str {
        var stats = this.get_stats()
        return "JITCache(size={}/{}, hits={}, misses={}, hit_rate={}%)".format(
            stats["size"], stats["max_size"], stats["hits"], 
            stats["misses"], stats["hit_rate"]
        )
    }
}


// Default global cache instance for JIT pipeline
var _default_cache: JITCache? = null
var _default_lock = RLock()

/// Get or create the default global JIT cache.
/// 
/// Returns:
///     Default JITCache instance (max_size=1000)
fn get_default_cache() -> JITCache {
    with _default_lock {
        if _default_cache == null {
            _default_cache = JITCache(max_size=1000)
        }
        return _default_cache
    }
}

/// Reset the default global cache (mainly for testing).
fn reset_default_cache() -> void {
    with _default_lock {
        _default_cache = null
    }
}
