// throttle.nc - Function Throttling
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Function throttling utilities:
// - Limit function execution rate
// - Leading/trailing edge execution
// - Configurable wait times
//
// Usage:
//   use "throttle.nc"
//   let throttled: *Throttle = throttle_new(1000)  // 1 second between calls
//   if throttle_check(throttled) {
//       // Execute function
//   }

use "string.nc"
use "collections.nc"
use "memory.nc"
use "time.nc"
use "gc.nc"

// ========================================
// THROTTLE TYPES
// ========================================

type Throttle = struct {
    last_call: int64,       // Last call timestamp (ms)
    wait_ms: int64,         // Minimum time between calls
    leading: bool,          // Execute on leading edge
    trailing: bool,         // Execute on trailing edge
    pending: bool,          // Has pending trailing call
    pending_args: *void,    // Arguments for pending call
    gc_obj: *GCObject       // GC tracking
}

type ThrottleGroup = struct {
    throttles: *Dict,       // Key -> Throttle
    default_wait_ms: int64, // Default wait time
    gc_obj: *GCObject       // GC tracking
}

// ========================================
// THROTTLE CREATION
// ========================================

// Create new throttle
fn throttle_new(wait_ms: int64): *Throttle {
    return throttle_new_with_options(wait_ms, true, true)
}

// Create throttle with options
fn throttle_new_with_options(wait_ms: int64, leading: bool, trailing: bool): *Throttle {
    let gc_obj: *GCObject = gc_alloc(48, null, false)
    if gc_obj == null {
        return null
    }
    
    let throttle: *Throttle = gc_obj.data as *Throttle
    
    throttle.last_call = 0
    throttle.wait_ms = wait_ms
    throttle.leading = leading
    throttle.trailing = trailing
    throttle.pending = false
    throttle.pending_args = null
    throttle.gc_obj = gc_obj
    
    return throttle
}

// Create throttle group
fn throttle_group_new(default_wait_ms: int64): *ThrottleGroup {
    let gc_obj: *GCObject = gc_alloc(24, null, false)
    if gc_obj == null {
        return null
    }
    
    let group: *ThrottleGroup = gc_obj.data as *ThrottleGroup
    
    group.throttles = dict_new()
    group.default_wait_ms = default_wait_ms
    group.gc_obj = gc_obj
    
    if group.throttles == null {
        gc_release(gc_obj)
        return null
    }
    
    return group
}

// ========================================
// THROTTLE CHECKS
// ========================================

// Check if throttle allows execution
fn throttle_check(throttle: *Throttle): bool {
    return throttle_check_with_args(throttle, null)
}

// Check with arguments (for trailing calls)
fn throttle_check_with_args(throttle: *Throttle, args: *void): bool {
    if throttle == null {
        return false
    }
    
    let now: int64 = time_now_ms()
    let elapsed: int64 = now - throttle.last_call
    
    if elapsed >= throttle.wait_ms {
        // Enough time has passed
        throttle.last_call = now
        throttle.pending = false
        throttle.pending_args = null
        return true
    }
    
    // Not enough time, check for trailing
    if throttle.trailing {
        throttle.pending = true
        throttle.pending_args = args
    }
    
    return false
}

// Check throttle in group
fn throttle_group_check(group: *ThrottleGroup, key: str): bool {
    if group == null || key == null {
        return false
    }
    
    let throttle: *Throttle = dict_get(group.throttles, key as *void) as *Throttle
    
    if throttle == null {
        // Create new throttle for this key
        throttle = throttle_new(group.default_wait_ms)
        if throttle == null {
            return false
        }
        dict_put(group.throttles, key as *void, throttle as *void)
    }
    
    return throttle_check(throttle)
}

// Check with custom wait time
fn throttle_group_check_with_wait(group: *ThrottleGroup, key: str, wait_ms: int64): bool {
    if group == null || key == null {
        return false
    }
    
    let throttle: *Throttle = dict_get(group.throttles, key as *void) as *Throttle
    
    if throttle == null {
        throttle = throttle_new(wait_ms)
        if throttle == null {
            return false
        }
        dict_put(group.throttles, key as *void, throttle as *void)
    } else {
        // Update wait time if different
        throttle.wait_ms = wait_ms
    }
    
    return throttle_check(throttle)
}

// ========================================
// THROTTLE INFO
// ========================================

// Get time until next allowed call
fn throttle_time_remaining(throttle: *Throttle): int64 {
    if throttle == null {
        return 0
    }
    
    let now: int64 = time_now_ms()
    let elapsed: int64 = now - throttle.last_call
    
    if elapsed >= throttle.wait_ms {
        return 0
    }
    
    return throttle.wait_ms - elapsed
}

// Check if has pending trailing call
fn throttle_has_pending(throttle: *Throttle): bool {
    if throttle == null {
        return false
    }
    return throttle.pending
}

// Get pending arguments
fn throttle_get_pending_args(throttle: *Throttle): *void {
    if throttle == null {
        return null
    }
    return throttle.pending_args
}

// Reset throttle
fn throttle_reset(throttle: *Throttle): void {
    if throttle == null {
        return
    }
    
    throttle.last_call = 0
    throttle.pending = false
    throttle.pending_args = null
}

// Flush pending call (execute trailing immediately)
fn throttle_flush(throttle: *Throttle): bool {
    if throttle == null || !throttle.pending {
        return false
    }
    
    throttle.last_call = time_now_ms()
    throttle.pending = false
    throttle.pending_args = null
    return true
}

// Cancel pending call
fn throttle_cancel(throttle: *Throttle): void {
    if throttle == null {
        return
    }
    
    throttle.pending = false
    throttle.pending_args = null
}

// ========================================
// THROTTLE CLEANUP
// ========================================

// Free throttle
fn throttle_free(throttle: *Throttle): void {
    if throttle == null {
        return
    }
    
    if throttle.gc_obj != null {
        gc_release(throttle.gc_obj)
    }
}

// Free throttle group
fn throttle_group_free(group: *ThrottleGroup): void {
    if group == null {
        return
    }
    
    if group.throttles != null {
        let keys: *List = dict_keys(group.throttles)
        if keys != null {
            let i: int64 = 0
            while i < list_len(keys) {
                let throttle: *Throttle = dict_get(group.throttles, list_get(keys, i)) as *Throttle
                if throttle != null {
                    throttle_free(throttle)
                }
                i = i + 1
            }
            list_free(keys)
        }
        dict_free(group.throttles)
    }
    
    if group.gc_obj != null {
        gc_release(group.gc_obj)
    }
}

// ========================================
// DEBOUNCE (related to throttle)
// ========================================

type Debounce = struct {
    last_call: int64,       // Last call timestamp
    wait_ms: int64,         // Wait time before execution
    leading: bool,          // Execute on leading edge
    trailing: bool,         // Execute on trailing edge
    pending: bool,          // Has pending call
    pending_args: *void,    // Arguments for pending call
    gc_obj: *GCObject       // GC tracking
}

// Create new debounce
fn debounce_new(wait_ms: int64): *Debounce {
    return debounce_new_with_options(wait_ms, false, true)
}

// Create debounce with options
fn debounce_new_with_options(wait_ms: int64, leading: bool, trailing: bool): *Debounce {
    let gc_obj: *GCObject = gc_alloc(48, null, false)
    if gc_obj == null {
        return null
    }
    
    let debounce: *Debounce = gc_obj.data as *Debounce
    
    debounce.last_call = 0
    debounce.wait_ms = wait_ms
    debounce.leading = leading
    debounce.trailing = trailing
    debounce.pending = false
    debounce.pending_args = null
    debounce.gc_obj = gc_obj
    
    return debounce
}

// Check debounce (returns true when should execute)
fn debounce_check(debounce: *Debounce): bool {
    return debounce_check_with_args(debounce, null)
}

// Check with arguments
fn debounce_check_with_args(debounce: *Debounce, args: *void): bool {
    if debounce == null {
        return false
    }
    
    let now: int64 = time_now_ms()
    let elapsed: int64 = now - debounce.last_call
    
    // First call - check leading
    if debounce.last_call == 0 && debounce.leading {
        debounce.last_call = now
        debounce.pending = false
        return true
    }
    
    // Update last call time
    debounce.last_call = now
    debounce.pending = true
    debounce.pending_args = args
    
    // Check if enough time has passed since last call
    if elapsed >= debounce.wait_ms && debounce.trailing {
        debounce.pending = false
        debounce.pending_args = null
        return true
    }
    
    return false
}

// Check if should flush
fn debounce_should_flush(debounce: *Debounce): bool {
    if debounce == null || !debounce.pending {
        return false
    }
    
    let now: int64 = time_now_ms()
    return now - debounce.last_call >= debounce.wait_ms
}

// Flush debounce
fn debounce_flush(debounce: *Debounce): bool {
    if debounce == null || !debounce.pending {
        return false
    }
    
    debounce.pending = false
    let args: *void = debounce.pending_args
    debounce.pending_args = null
    return true
}

// Cancel debounce
fn debounce_cancel(debounce: *Debounce): void {
    if debounce == null {
        return
    }
    
    debounce.pending = false
    debounce.pending_args = null
}

// Reset debounce
fn debounce_reset(debounce: *Debounce): void {
    if debounce == null {
        return
    }
    
    debounce.last_call = 0
    debounce.pending = false
    debounce.pending_args = null
}

// Free debounce
fn debounce_free(debounce: *Debounce): void {
    if debounce == null {
        return
    }
    
    if debounce.gc_obj != null {
        gc_release(debounce.gc_obj)
    }
}

// ========================================
// HELPER FUNCTIONS
// ========================================

fn time_now_ms(): int64 {
    return __builtin_time_now_ms()
}
