// rate_limit.nc - Rate Limiting
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Rate limiting utilities:
// - Token bucket algorithm
// - Sliding window rate limiting
// - Fixed window rate limiting
// - Configurable limits and windows
//
// Usage:
//   use "rate_limit.nc"
//   let limiter: *RateLimiter = rate_limit_new(100, 60000)  // 100 requests per minute
//   if rate_limit_check(limiter, "user_123") {
//       // Allow request
//   } else {
//       // Rate limit exceeded
//   }

use "string.nc"
use "collections.nc"
use "memory.nc"
use "time.nc"
use "gc.nc"

// ========================================
// RATE LIMITER TYPES
// ========================================

// Token bucket state
type TokenBucket = struct {
    tokens: float,        // Current number of tokens
    max_tokens: float,    // Maximum tokens (bucket size)
    refill_rate: float,   // Tokens added per millisecond
    last_refill: int64,   // Last refill timestamp (ms)
    gc_obj: *GCObject     // GC tracking
}

// Fixed window counter
type FixedWindow = struct {
    count: int64,         // Request count in current window
    window_start: int64,  // Window start timestamp (ms)
    window_size: int64,   // Window size in milliseconds
    limit: int64,         // Max requests per window
    gc_obj: *GCObject     // GC tracking
}

// Sliding window counter
type SlidingWindow = struct {
    timestamps: *List,    // List of request timestamps
    window_size: int64,   // Window size in milliseconds
    limit: int64,         // Max requests per window
    gc_obj: *GCObject     // GC tracking
}

// Rate limiter with multiple algorithms
type RateLimiter = struct {
    algorithm: int64,     // 0=token_bucket, 1=fixed_window, 2=sliding_window
    buckets: *Dict,       // Key -> TokenBucket (for token bucket)
    windows: *Dict,       // Key -> FixedWindow (for fixed window)
    sliding: *Dict,       // Key -> SlidingWindow (for sliding window)
    max_requests: int64,  // Max requests per window
    window_ms: int64,     // Window size in milliseconds
    gc_obj: *GCObject     // GC tracking
}

// ========================================
// RATE LIMITER CREATION
// ========================================

// Create token bucket rate limiter
fn rate_limit_token_bucket(max_requests: int64, window_ms: int64): *RateLimiter {
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    if gc_obj == null {
        return null
    }
    
    let limiter: *RateLimiter = gc_obj.data as *RateLimiter
    
    limiter.algorithm = 0
    limiter.buckets = dict_new()
    limiter.windows = null
    limiter.sliding = null
    limiter.max_requests = max_requests
    limiter.window_ms = window_ms
    limiter.gc_obj = gc_obj
    
    if limiter.buckets == null {
        gc_release(gc_obj)
        return null
    }
    
    return limiter
}

// Create fixed window rate limiter
fn rate_limit_fixed_window(max_requests: int64, window_ms: int64): *RateLimiter {
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    if gc_obj == null {
        return null
    }
    
    let limiter: *RateLimiter = gc_obj.data as *RateLimiter
    
    limiter.algorithm = 1
    limiter.buckets = null
    limiter.windows = dict_new()
    limiter.sliding = null
    limiter.max_requests = max_requests
    limiter.window_ms = window_ms
    limiter.gc_obj = gc_obj
    
    if limiter.windows == null {
        gc_release(gc_obj)
        return null
    }
    
    return limiter
}

// Create sliding window rate limiter
fn rate_limit_sliding_window(max_requests: int64, window_ms: int64): *RateLimiter {
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    if gc_obj == null {
        return null
    }
    
    let limiter: *RateLimiter = gc_obj.data as *RateLimiter
    
    limiter.algorithm = 2
    limiter.buckets = null
    limiter.windows = null
    limiter.sliding = dict_new()
    limiter.max_requests = max_requests
    limiter.window_ms = window_ms
    limiter.gc_obj = gc_obj
    
    if limiter.sliding == null {
        gc_release(gc_obj)
        return null
    }
    
    return limiter
}

// Create rate limiter with default algorithm (fixed window)
fn rate_limit_new(max_requests: int64, window_ms: int64): *RateLimiter {
    return rate_limit_fixed_window(max_requests, window_ms)
}

// ========================================
// RATE LIMITING CHECKS
// ========================================

// Check if request is allowed
fn rate_limit_check(limiter: *RateLimiter, key: str): bool {
    if limiter == null || key == null {
        return false
    }
    
    if limiter.algorithm == 0 {
        return rate_limit_check_token_bucket(limiter, key)
    } else if limiter.algorithm == 1 {
        return rate_limit_check_fixed_window(limiter, key)
    } else {
        return rate_limit_check_sliding_window(limiter, key)
    }
}

// Check token bucket
fn rate_limit_check_token_bucket(limiter: *RateLimiter, key: str): bool {
    let bucket: *TokenBucket = dict_get(limiter.buckets, key as *void) as *TokenBucket
    
    if bucket == null {
        // Create new bucket
        bucket = alloc(40) as *TokenBucket
        if bucket == null {
            return false
        }
        
        bucket.tokens = limiter.max_requests as float
        bucket.max_tokens = limiter.max_requests as float
        bucket.refill_rate = limiter.max_requests as float / limiter.window_ms as float
        bucket.last_refill = time_now_ms()
        
        dict_put(limiter.buckets, key as *void, bucket as *void)
    }
    
    // Refill tokens
    let now: int64 = time_now_ms()
    let elapsed: int64 = now - bucket.last_refill
    bucket.tokens = bucket.tokens + elapsed as float * bucket.refill_rate
    
    if bucket.tokens > bucket.max_tokens {
        bucket.tokens = bucket.max_tokens
    }
    
    bucket.last_refill = now
    
    // Check if token available
    if bucket.tokens >= 1.0 {
        bucket.tokens = bucket.tokens - 1.0
        return true
    }
    
    return false
}

// Check fixed window
fn rate_limit_check_fixed_window(limiter: *RateLimiter, key: str): bool {
    let window: *FixedWindow = dict_get(limiter.windows, key as *void) as *FixedWindow
    
    if window == null {
        // Create new window
        window = alloc(40) as *FixedWindow
        if window == null {
            return false
        }
        
        window.count = 0
        window.window_start = time_now_ms()
        window.window_size = limiter.window_ms
        window.limit = limiter.max_requests
        
        dict_put(limiter.windows, key as *void, window as *void)
    }
    
    // Check if window expired
    let now: int64 = time_now_ms()
    if now - window.window_start >= window.window_size {
        window.count = 0
        window.window_start = now
    }
    
    // Check limit
    if window.count < window.limit {
        window.count = window.count + 1
        return true
    }
    
    return false
}

// Check sliding window
fn rate_limit_check_sliding_window(limiter: *RateLimiter, key: str): bool {
    let window: *SlidingWindow = dict_get(limiter.sliding, key as *void) as *SlidingWindow
    
    if window == null {
        // Create new window
        window = alloc(32) as *SlidingWindow
        if window == null {
            return false
        }
        
        window.timestamps = list_new(8)
        window.window_size = limiter.window_ms
        window.limit = limiter.max_requests
        
        if window.timestamps == null {
            free(window as *void)
            return false
        }
        
        dict_put(limiter.sliding, key as *void, window as *void)
    }
    
    // Remove expired timestamps
    let now: int64 = time_now_ms()
    let cutoff: int64 = now - window.window_size
    
    // Create new list with valid timestamps
    let valid: *List = list_new(8)
    if valid == null {
        return false
    }
    
    let i: int64 = 0
    while i < list_len(window.timestamps) {
        let ts: int64 = list_get(window.timestamps, i) as int64
        if ts > cutoff {
            list_append(valid, ts as *void)
        }
        i = i + 1
    }
    
    list_free(window.timestamps)
    window.timestamps = valid
    
    // Check limit
    if list_len(window.timestamps) < window.limit {
        list_append(window.timestamps, now as *void)
        return true
    }
    
    return false
}

// ========================================
// RATE LIMITER INFO
// ========================================

// Get remaining requests for key
fn rate_limit_remaining(limiter: *RateLimiter, key: str): int64 {
    if limiter == null || key == null {
        return 0
    }
    
    if limiter.algorithm == 0 {
        let bucket: *TokenBucket = dict_get(limiter.buckets, key as *void) as *TokenBucket
        if bucket != null {
            return bucket.tokens as int64
        }
    } else if limiter.algorithm == 1 {
        let window: *FixedWindow = dict_get(limiter.windows, key as *void) as *FixedWindow
        if window != null {
            return window.limit - window.count
        }
    } else {
        let window: *SlidingWindow = dict_get(limiter.sliding, key as *void) as *SlidingWindow
        if window != null {
            return window.limit - list_len(window.timestamps)
        }
    }
    
    return limiter.max_requests
}

// Get time until reset (ms)
fn rate_limit_reset_in(limiter: *RateLimiter, key: str): int64 {
    if limiter == null || key == null {
        return 0
    }
    
    if limiter.algorithm == 0 {
        // Token bucket: calculate time to next token
        let bucket: *TokenBucket = dict_get(limiter.buckets, key as *void) as *TokenBucket
        if bucket != null && bucket.tokens < 1.0 {
            let needed: float = 1.0 - bucket.tokens
            return (needed / bucket.refill_rate) as int64
        }
        return 0
    } else if limiter.algorithm == 1 {
        let window: *FixedWindow = dict_get(limiter.windows, key as *void) as *FixedWindow
        if window != null {
            let elapsed: int64 = time_now_ms() - window.window_start
            return window.window_size - elapsed
        }
    } else {
        let window: *SlidingWindow = dict_get(limiter.sliding, key as *void) as *SlidingWindow
        if window != null && list_len(window.timestamps) > 0 {
            let oldest: int64 = list_get(window.timestamps, 0) as int64
            return window.window_size - (time_now_ms() - oldest)
        }
    }
    
    return 0
}

// Reset rate limit for key
fn rate_limit_reset(limiter: *RateLimiter, key: str): void {
    if limiter == null || key == null {
        return
    }
    
    if limiter.algorithm == 0 && limiter.buckets != null {
        let bucket: *TokenBucket = dict_remove(limiter.buckets, key as *void) as *TokenBucket
        if bucket != null {
            free(bucket as *void)
        }
    } else if limiter.algorithm == 1 && limiter.windows != null {
        let window: *FixedWindow = dict_remove(limiter.windows, key as *void) as *FixedWindow
        if window != null {
            free(window as *void)
        }
    } else if limiter.sliding != null {
        let window: *SlidingWindow = dict_remove(limiter.sliding, key as *void) as *SlidingWindow
        if window != null {
            if window.timestamps != null {
                list_free(window.timestamps)
            }
            free(window as *void)
        }
    }
}

// ========================================
// RATE LIMITER CLEANUP
// ========================================

// Free rate limiter
fn rate_limit_free(limiter: *RateLimiter): void {
    if limiter == null {
        return
    }
    
    if limiter.buckets != null {
        let keys: *List = dict_keys(limiter.buckets)
        if keys != null {
            let i: int64 = 0
            while i < list_len(keys) {
                let bucket: *TokenBucket = dict_get(limiter.buckets, list_get(keys, i)) as *TokenBucket
                if bucket != null {
                    free(bucket as *void)
                }
                i = i + 1
            }
            list_free(keys)
        }
        dict_free(limiter.buckets)
    }
    
    if limiter.windows != null {
        let keys: *List = dict_keys(limiter.windows)
        if keys != null {
            let i: int64 = 0
            while i < list_len(keys) {
                let window: *FixedWindow = dict_get(limiter.windows, list_get(keys, i)) as *FixedWindow
                if window != null {
                    free(window as *void)
                }
                i = i + 1
            }
            list_free(keys)
        }
        dict_free(limiter.windows)
    }
    
    if limiter.sliding != null {
        let keys: *List = dict_keys(limiter.sliding)
        if keys != null {
            let i: int64 = 0
            while i < list_len(keys) {
                let window: *SlidingWindow = dict_get(limiter.sliding, list_get(keys, i)) as *SlidingWindow
                if window != null {
                    if window.timestamps != null {
                        list_free(window.timestamps)
                    }
                    free(window as *void)
                }
                i = i + 1
            }
            list_free(keys)
        }
        dict_free(limiter.sliding)
    }
    
    if limiter.gc_obj != null {
        gc_release(limiter.gc_obj)
    }
}

// Cleanup expired entries
fn rate_limit_cleanup(limiter: *RateLimiter): int64 {
    if limiter == null {
        return 0
    }
    
    let cleaned: int64 = 0
    let now: int64 = time_now_ms()
    
    if limiter.algorithm == 1 && limiter.windows != null {
        let keys: *List = dict_keys(limiter.windows)
        if keys != null {
            let i: int64 = 0
            while i < list_len(keys) {
                let key: *void = list_get(keys, i)
                let window: *FixedWindow = dict_get(limiter.windows, key) as *FixedWindow
                if window != null && now - window.window_start >= window.window_size * 2 {
                    dict_remove(limiter.windows, key)
                    free(window as *void)
                    cleaned = cleaned + 1
                }
                i = i + 1
            }
            list_free(keys)
        }
    }
    
    return cleaned
}

// ========================================
// HELPER FUNCTIONS
// ========================================

fn time_now_ms(): int64 {
    return __builtin_time_now_ms()
}
