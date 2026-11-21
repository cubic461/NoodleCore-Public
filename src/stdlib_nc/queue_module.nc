// queue_module.nc - Thread-Safe Queue Module for NoodleCore
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Python's queue module equivalent for Noodle
// Provides thread-safe queue implementations for producer-consumer patterns
//
// Features:
// - FIFO Queue (first-in, first-out)
// - LIFO Queue (last-in, first-out, stack)
// - Priority Queue (ordered by priority)
// - Joinable Queue (with task tracking)
// - Thread-safe operations
// - Blocking and non-blocking methods
// - Timeout support
//
// Uses thread.nc for synchronization

use "thread.nc"
use "memory.nc"
use "gc.nc"

// ========================================
// CONSTANTS
// ========================================

let QUEUE_MODULE_MAX_SIZE: int64 = 0  // 0 = unlimited
let QUEUE_MODULE_DEFAULT_SIZE: int64 = 1024
let QUEUE_MODULE_GROWTH_FACTOR: int64 = 2

// ========================================
// ENUMS
// ========================================

type QueueError = enum {
    OK = 0,
    FULL = 1,
    EMPTY = 2,
    TIMEOUT = 3,
    CLOSED = 4,
    MEMORY = 5,
    INVALID = 6
}

// ========================================
// BASE QUEUE (FIFO)
// ========================================

type ThreadSafeQueue = struct {
    data: **void,
    head: int64,
    tail: int64,
    size: int64,
    capacity: int64,
    max_size: int64,
    lock: Mutex,
    not_empty: Condvar,
    not_full: Condvar,
    closed: bool,
    unfinished_tasks: int64,
    all_tasks_done: Condvar,
    gc_obj: *GCObject
}

// ========================================
// LIFO QUEUE (Stack)
// ========================================

type LifoQueue = struct {
    data: **void,
    size: int64,
    capacity: int64,
    max_size: int64,
    lock: Mutex,
    not_empty: Condvar,
    not_full: Condvar,
    closed: bool,
    gc_obj: *GCObject
}

// ========================================
// PRIORITY QUEUE
// ========================================

type PriorityEntry = struct {
    value: *void,
    priority: int64,
    insertion_order: int64
}

type PriorityQueueTS = struct {
    entries: *PriorityEntry,
    size: int64,
    capacity: int64,
    max_size: int64,
    lock: Mutex,
    not_empty: Condvar,
    not_full: Condvar,
    closed: bool,
    insertion_counter: int64,
    gc_obj: *GCObject
}

// ========================================
// SIMPLE QUEUE (unbounded, no tracking)
// ========================================

type SimpleQueue = struct {
    data: **void,
    head: int64,
    tail: int64,
    size: int64,
    capacity: int64,
    lock: Mutex,
    gc_obj: *GCObject
}

// ========================================
// FIFO QUEUE FUNCTIONS
// ========================================

// Create new thread-safe FIFO queue
fn ts_queue_new(max_size: int64): *ThreadSafeQueue {
    let gc_obj: *GCObject = gc_alloc(80, null, false)
    if gc_obj == null {
        return null
    }
    
    let q: *ThreadSafeQueue = gc_obj.data as *ThreadSafeQueue
    
    let cap: int64 = QUEUE_MODULE_DEFAULT_SIZE
    if max_size > 0 && max_size < cap {
        cap = max_size
    }
    
    q.data = alloc(cap * 8) as **void
    if q.data == null {
        gc_release(gc_obj)
        return null
    }
    
    // Initialize data to null
    let i: int64 = 0
    while i < cap {
        q.data[i] = null
        i = i + 1
    }
    
    q.head = 0
    q.tail = 0
    q.size = 0
    q.capacity = cap
    q.max_size = max_size
    q.lock = mutex_new()
    q.not_empty = condvar_new()
    q.not_full = condvar_new()
    q.closed = false
    q.unfinished_tasks = 0
    q.all_tasks_done = condvar_new()
    q.gc_obj = gc_obj
    
    return q
}

// Put item in queue (blocking)
fn ts_queue_put(q: *ThreadSafeQueue, item: *void, block: bool, timeout_ms: int64): QueueError {
    if q == null {
        return QueueError.INVALID
    }
    
    mutex_lock(&q.lock)
    
    if q.closed {
        mutex_unlock(&q.lock)
        return QueueError.CLOSED
    }
    
    // Wait for space if needed
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while q.max_size > 0 && q.size >= q.max_size {
        if !block {
            mutex_unlock(&q.lock)
            return QueueError.FULL
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_unlock(&q.lock)
                return QueueError.TIMEOUT
            }
        }
        
        mutex_unlock(&q.lock)
        thread_sleep_ms(1)
        mutex_lock(&q.lock)
        
        if q.closed {
            mutex_unlock(&q.lock)
            return QueueError.CLOSED
        }
    }
    
    // Grow if needed
    if q.size >= q.capacity {
        if !ts_queue_grow(q) {
            mutex_unlock(&q.lock)
            return QueueError.MEMORY
        }
    }
    
    // Add item
    q.data[q.tail] = item
    q.tail = (q.tail + 1) % q.capacity
    q.size = q.size + 1
    q.unfinished_tasks = q.unfinished_tasks + 1
    
    condvar_signal(&q.not_empty)
    mutex_unlock(&q.lock)
    
    return QueueError.OK
}

// Put item without blocking
fn ts_queue_put_nowait(q: *ThreadSafeQueue, item: *void): QueueError {
    return ts_queue_put(q, item, false, 0)
}

// Get item from queue (blocking)
fn ts_queue_get(q: *ThreadSafeQueue, block: bool, timeout_ms: int64): *void {
    if q == null {
        return null
    }
    
    mutex_lock(&q.lock)
    
    // Wait for item if needed
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while q.size == 0 {
        if !block {
            mutex_unlock(&q.lock)
            return null
        }
        
        if q.closed {
            mutex_unlock(&q.lock)
            return null
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_unlock(&q.lock)
                return null
            }
        }
        
        mutex_unlock(&q.lock)
        thread_sleep_ms(1)
        mutex_lock(&q.lock)
    }
    
    // Remove item
    let item: *void = q.data[q.head]
    q.data[q.head] = null
    q.head = (q.head + 1) % q.capacity
    q.size = q.size - 1
    
    condvar_signal(&q.not_full)
    mutex_unlock(&q.lock)
    
    return item
}

// Get item without blocking
fn ts_queue_get_nowait(q: *ThreadSafeQueue): *void {
    return ts_queue_get(q, false, 0)
}

// Peek at front item without removing
fn ts_queue_peek(q: *ThreadSafeQueue): *void {
    if q == null {
        return null
    }
    
    mutex_lock(&q.lock)
    
    if q.size == 0 {
        mutex_unlock(&q.lock)
        return null
    }
    
    let item: *void = q.data[q.head]
    mutex_unlock(&q.lock)
    
    return item
}

// Check if queue is empty
fn ts_queue_empty(q: *ThreadSafeQueue): bool {
    if q == null {
        return true
    }
    
    mutex_lock(&q.lock)
    let result: bool = q.size == 0
    mutex_unlock(&q.lock)
    
    return result
}

// Check if queue is full
fn ts_queue_full(q: *ThreadSafeQueue): bool {
    if q == null {
        return true
    }
    
    mutex_lock(&q.lock)
    let result: bool = q.max_size > 0 && q.size >= q.max_size
    mutex_unlock(&q.lock)
    
    return result
}

// Get queue size
fn ts_queue_qsize(q: *ThreadSafeQueue): int64 {
    if q == null {
        return 0
    }
    
    mutex_lock(&q.lock)
    let result: int64 = q.size
    mutex_unlock(&q.lock)
    
    return result
}

// Mark task as done
fn ts_queue_task_done(q: *ThreadSafeQueue): QueueError {
    if q == null {
        return QueueError.INVALID
    }
    
    mutex_lock(&q.lock)
    
    if q.unfinished_tasks <= 0 {
        mutex_unlock(&q.lock)
        return QueueError.INVALID
    }
    
    q.unfinished_tasks = q.unfinished_tasks - 1
    
    if q.unfinished_tasks == 0 {
        condvar_broadcast(&q.all_tasks_done)
    }
    
    mutex_unlock(&q.lock)
    return QueueError.OK
}

// Wait for all tasks to be done
fn ts_queue_join(q: *ThreadSafeQueue, timeout_ms: int64): bool {
    if q == null {
        return false
    }
    
    mutex_lock(&q.lock)
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while q.unfinished_tasks > 0 {
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_unlock(&q.lock)
                return false
            }
        }
        
        mutex_unlock(&q.lock)
        thread_sleep_ms(10)
        mutex_lock(&q.lock)
    }
    
    mutex_unlock(&q.lock)
    return true
}

// Close queue
fn ts_queue_close(q: *ThreadSafeQueue): void {
    if q == null {
        return
    }
    
    mutex_lock(&q.lock)
    q.closed = true
    condvar_broadcast(&q.not_empty)
    condvar_broadcast(&q.not_full)
    mutex_unlock(&q.lock)
}

// Grow queue capacity
fn ts_queue_grow(q: *ThreadSafeQueue): bool {
    if q == null {
        return false
    }
    
    let new_cap: int64 = q.capacity * QUEUE_MODULE_GROWTH_FACTOR
    if q.max_size > 0 && new_cap > q.max_size {
        new_cap = q.max_size
    }
    
    if new_cap <= q.capacity {
        return false  // Can't grow
    }
    
    let new_data: **void = alloc(new_cap * 8) as **void
    if new_data == null {
        return false
    }
    
    // Copy items in order
    let i: int64 = 0
    let idx: int64 = q.head
    while i < q.size {
        new_data[i] = q.data[idx]
        idx = (idx + 1) % q.capacity
        i = i + 1
    }
    
    // Initialize rest to null
    while i < new_cap {
        new_data[i] = null
        i = i + 1
    }
    
    free(q.data as *void)
    q.data = new_data
    q.head = 0
    q.tail = q.size
    q.capacity = new_cap
    
    return true
}

// Free queue
fn ts_queue_free(q: *ThreadSafeQueue): void {
    if q == null {
        return
    }
    
    ts_queue_close(q)
    
    if q.data != null {
        free(q.data as *void)
    }
    
    if q.gc_obj != null {
        gc_release(q.gc_obj)
    }
}

// ========================================
// LIFO QUEUE FUNCTIONS (Stack)
// ========================================

fn lifo_queue_new(max_size: int64): *LifoQueue {
    let gc_obj: *GCObject = gc_alloc(64, null, false)
    if gc_obj == null {
        return null
    }
    
    let q: *LifoQueue = gc_obj.data as *LifoQueue
    
    let cap: int64 = QUEUE_MODULE_DEFAULT_SIZE
    if max_size > 0 && max_size < cap {
        cap = max_size
    }
    
    q.data = alloc(cap * 8) as **void
    if q.data == null {
        gc_release(gc_obj)
        return null
    }
    
    let i: int64 = 0
    while i < cap {
        q.data[i] = null
        i = i + 1
    }
    
    q.size = 0
    q.capacity = cap
    q.max_size = max_size
    q.lock = mutex_new()
    q.not_empty = condvar_new()
    q.not_full = condvar_new()
    q.closed = false
    q.gc_obj = gc_obj
    
    return q
}

fn lifo_queue_put(q: *LifoQueue, item: *void, block: bool, timeout_ms: int64): QueueError {
    if q == null {
        return QueueError.INVALID
    }
    
    mutex_lock(&q.lock)
    
    if q.closed {
        mutex_unlock(&q.lock)
        return QueueError.CLOSED
    }
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while q.max_size > 0 && q.size >= q.max_size {
        if !block {
            mutex_unlock(&q.lock)
            return QueueError.FULL
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_unlock(&q.lock)
                return QueueError.TIMEOUT
            }
        }
        
        mutex_unlock(&q.lock)
        thread_sleep_ms(1)
        mutex_lock(&q.lock)
    }
    
    // Grow if needed
    if q.size >= q.capacity {
        let new_cap: int64 = q.capacity * QUEUE_MODULE_GROWTH_FACTOR
        if q.max_size > 0 && new_cap > q.max_size {
            new_cap = q.max_size
        }
        
        if new_cap > q.capacity {
            let new_data: **void = alloc(new_cap * 8) as **void
            if new_data != null {
                let i: int64 = 0
                while i < q.size {
                    new_data[i] = q.data[i]
                    i = i + 1
                }
                free(q.data as *void)
                q.data = new_data
                q.capacity = new_cap
            }
        }
    }
    
    if q.size >= q.capacity {
        mutex_unlock(&q.lock)
        return QueueError.FULL
    }
    
    // Push to top (end of array)
    q.data[q.size] = item
    q.size = q.size + 1
    
    condvar_signal(&q.not_empty)
    mutex_unlock(&q.lock)
    
    return QueueError.OK
}

fn lifo_queue_get(q: *LifoQueue, block: bool, timeout_ms: int64): *void {
    if q == null {
        return null
    }
    
    mutex_lock(&q.lock)
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while q.size == 0 {
        if !block || q.closed {
            mutex_unlock(&q.lock)
            return null
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_unlock(&q.lock)
                return null
            }
        }
        
        mutex_unlock(&q.lock)
        thread_sleep_ms(1)
        mutex_lock(&q.lock)
    }
    
    // Pop from top
    q.size = q.size - 1
    let item: *void = q.data[q.size]
    q.data[q.size] = null
    
    condvar_signal(&q.not_full)
    mutex_unlock(&q.lock)
    
    return item
}

fn lifo_queue_empty(q: *LifoQueue): bool {
    if q == null {
        return true
    }
    
    mutex_lock(&q.lock)
    let result: bool = q.size == 0
    mutex_unlock(&q.lock)
    
    return result
}

fn lifo_queue_qsize(q: *LifoQueue): int64 {
    if q == null {
        return 0
    }
    
    mutex_lock(&q.lock)
    let result: int64 = q.size
    mutex_unlock(&q.lock)
    
    return result
}

fn lifo_queue_close(q: *LifoQueue): void {
    if q == null {
        return
    }
    
    mutex_lock(&q.lock)
    q.closed = true
    condvar_broadcast(&q.not_empty)
    mutex_unlock(&q.lock)
}

fn lifo_queue_free(q: *LifoQueue): void {
    if q == null {
        return
    }
    
    lifo_queue_close(q)
    
    if q.data != null {
        free(q.data as *void)
    }
    
    if q.gc_obj != null {
        gc_release(q.gc_obj)
    }
}

// ========================================
// PRIORITY QUEUE FUNCTIONS
// ========================================

fn priority_queue_ts_new(max_size: int64): *PriorityQueueTS {
    let gc_obj: *GCObject = gc_alloc(72, null, false)
    if gc_obj == null {
        return null
    }
    
    let q: *PriorityQueueTS = gc_obj.data as *PriorityQueueTS
    
    let cap: int64 = QUEUE_MODULE_DEFAULT_SIZE
    if max_size > 0 && max_size < cap {
        cap = max_size
    }
    
    q.entries = alloc(cap * 24) as *PriorityEntry  // 24 bytes per entry
    if q.entries == null {
        gc_release(gc_obj)
        return null
    }
    
    q.size = 0
    q.capacity = cap
    q.max_size = max_size
    q.lock = mutex_new()
    q.not_empty = condvar_new()
    q.not_full = condvar_new()
    q.closed = false
    q.insertion_counter = 0
    q.gc_obj = gc_obj
    
    return q
}

fn priority_queue_ts_put(q: *PriorityQueueTS, item: *void, priority: int64, block: bool, timeout_ms: int64): QueueError {
    if q == null {
        return QueueError.INVALID
    }
    
    mutex_lock(&q.lock)
    
    if q.closed {
        mutex_unlock(&q.lock)
        return QueueError.CLOSED
    }
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while q.max_size > 0 && q.size >= q.max_size {
        if !block {
            mutex_unlock(&q.lock)
            return QueueError.FULL
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_unlock(&q.lock)
                return QueueError.TIMEOUT
            }
        }
        
        mutex_unlock(&q.lock)
        thread_sleep_ms(1)
        mutex_lock(&q.lock)
    }
    
    // Grow if needed
    if q.size >= q.capacity {
        let new_cap: int64 = q.capacity * QUEUE_MODULE_GROWTH_FACTOR
        if q.max_size > 0 && new_cap > q.max_size {
            new_cap = q.max_size
        }
        
        if new_cap > q.capacity {
            let new_entries: *PriorityEntry = alloc(new_cap * 24) as *PriorityEntry
            if new_entries != null {
                let i: int64 = 0
                while i < q.size {
                    let src: *PriorityEntry = (q.entries as int64 + i * 24) as *PriorityEntry
                    let dst: *PriorityEntry = (new_entries as int64 + i * 24) as *PriorityEntry
                    dst.value = src.value
                    dst.priority = src.priority
                    dst.insertion_order = src.insertion_order
                    i = i + 1
                }
                free(q.entries as *void)
                q.entries = new_entries
                q.capacity = new_cap
            }
        }
    }
    
    if q.size >= q.capacity {
        mutex_unlock(&q.lock)
        return QueueError.FULL
    }
    
    // Add entry
    let entry: *PriorityEntry = (q.entries as int64 + q.size * 24) as *PriorityEntry
    entry.value = item
    entry.priority = priority
    entry.insertion_order = q.insertion_counter
    q.insertion_counter = q.insertion_counter + 1
    q.size = q.size + 1
    
    // Bubble up
    let idx: int64 = q.size - 1
    while idx > 0 {
        let parent: int64 = (idx - 1) / 2
        
        let curr_e: *PriorityEntry = (q.entries as int64 + idx * 24) as *PriorityEntry
        let parent_e: *PriorityEntry = (q.entries as int64 + parent * 24) as *PriorityEntry
        
        // Compare priority, then insertion order for stability
        let should_swap: bool = false
        if curr_e.priority < parent_e.priority {
            should_swap = true
        } else if curr_e.priority == parent_e.priority && curr_e.insertion_order < parent_e.insertion_order {
            should_swap = true
        }
        
        if !should_swap {
            break
        }
        
        // Swap
        let temp_value: *void = curr_e.value
        let temp_priority: int64 = curr_e.priority
        let temp_order: int64 = curr_e.insertion_order
        
        curr_e.value = parent_e.value
        curr_e.priority = parent_e.priority
        curr_e.insertion_order = parent_e.insertion_order
        
        parent_e.value = temp_value
        parent_e.priority = temp_priority
        parent_e.insertion_order = temp_order
        
        idx = parent
    }
    
    condvar_signal(&q.not_empty)
    mutex_unlock(&q.lock)
    
    return QueueError.OK
}

fn priority_queue_ts_get(q: *PriorityQueueTS, block: bool, timeout_ms: int64): *void {
    if q == null {
        return null
    }
    
    mutex_lock(&q.lock)
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while q.size == 0 {
        if !block || q.closed {
            mutex_unlock(&q.lock)
            return null
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_unlock(&q.lock)
                return null
            }
        }
        
        mutex_unlock(&q.lock)
        thread_sleep_ms(1)
        mutex_lock(&q.lock)
    }
    
    // Get root (highest priority = lowest number)
    let root: *PriorityEntry = (q.entries as int64 + 0 * 24) as *PriorityEntry
    let value: *void = root.value
    
    // Move last to root
    let last: *PriorityEntry = (q.entries as int64 + (q.size - 1) * 24) as *PriorityEntry
    root.value = last.value
    root.priority = last.priority
    root.insertion_order = last.insertion_order
    
    q.size = q.size - 1
    
    // Bubble down
    if q.size > 0 {
        let idx: int64 = 0
        while true {
            let smallest: int64 = idx
            let left: int64 = 2 * idx + 1
            let right: int64 = 2 * idx + 2
            
            let curr_e: *PriorityEntry = (q.entries as int64 + idx * 24) as *PriorityEntry
            
            if left < q.size {
                let left_e: *PriorityEntry = (q.entries as int64 + left * 24) as *PriorityEntry
                if left_e.priority < curr_e.priority {
                    smallest = left
                } else if left_e.priority == curr_e.priority {
                    let smallest_e: *PriorityEntry = (q.entries as int64 + smallest * 24) as *PriorityEntry
                    if left_e.insertion_order < smallest_e.insertion_order {
                        smallest = left
                    }
                }
            }
            
            if right < q.size {
                let right_e: *PriorityEntry = (q.entries as int64 + right * 24) as *PriorityEntry
                let smallest_e: *PriorityEntry = (q.entries as int64 + smallest * 24) as *PriorityEntry
                if right_e.priority < smallest_e.priority {
                    smallest = right
                } else if right_e.priority == smallest_e.priority && right_e.insertion_order < smallest_e.insertion_order {
                    smallest = right
                }
            }
            
            if smallest == idx {
                break
            }
            
            // Swap
            let swap_e: *PriorityEntry = (q.entries as int64 + smallest * 24) as *PriorityEntry
            
            let temp_value: *void = curr_e.value
            let temp_priority: int64 = curr_e.priority
            let temp_order: int64 = curr_e.insertion_order
            
            curr_e.value = swap_e.value
            curr_e.priority = swap_e.priority
            curr_e.insertion_order = swap_e.insertion_order
            
            swap_e.value = temp_value
            swap_e.priority = temp_priority
            swap_e.insertion_order = temp_order
            
            idx = smallest
        }
    }
    
    condvar_signal(&q.not_full)
    mutex_unlock(&q.lock)
    
    return value
}

fn priority_queue_ts_empty(q: *PriorityQueueTS): bool {
    if q == null {
        return true
    }
    
    mutex_lock(&q.lock)
    let result: bool = q.size == 0
    mutex_unlock(&q.lock)
    
    return result
}

fn priority_queue_ts_qsize(q: *PriorityQueueTS): int64 {
    if q == null {
        return 0
    }
    
    mutex_lock(&q.lock)
    let result: int64 = q.size
    mutex_unlock(&q.lock)
    
    return result
}

fn priority_queue_ts_close(q: *PriorityQueueTS): void {
    if q == null {
        return
    }
    
    mutex_lock(&q.lock)
    q.closed = true
    condvar_broadcast(&q.not_empty)
    mutex_unlock(&q.lock)
}

fn priority_queue_ts_free(q: *PriorityQueueTS): void {
    if q == null {
        return
    }
    
    priority_queue_ts_close(q)
    
    if q.entries != null {
        free(q.entries as *void)
    }
    
    if q.gc_obj != null {
        gc_release(q.gc_obj)
    }
}

// ========================================
// SIMPLE QUEUE (unbounded, minimal overhead)
// ========================================

fn simple_queue_new(): *SimpleQueue {
    let gc_obj: *GCObject = gc_alloc(48, null, false)
    if gc_obj == null {
        return null
    }
    
    let q: *SimpleQueue = gc_obj.data as *SimpleQueue
    
    q.data = alloc(QUEUE_MODULE_DEFAULT_SIZE * 8) as **void
    if q.data == null {
        gc_release(gc_obj)
        return null
    }
    
    let i: int64 = 0
    while i < QUEUE_MODULE_DEFAULT_SIZE {
        q.data[i] = null
        i = i + 1
    }
    
    q.head = 0
    q.tail = 0
    q.size = 0
    q.capacity = QUEUE_MODULE_DEFAULT_SIZE
    q.lock = mutex_new()
    q.gc_obj = gc_obj
    
    return q
}

fn simple_queue_put(q: *SimpleQueue, item: *void): bool {
    if q == null {
        return false
    }
    
    mutex_lock(&q.lock)
    
    // Grow if needed
    if q.size >= q.capacity {
        let new_cap: int64 = q.capacity * QUEUE_MODULE_GROWTH_FACTOR
        let new_data: **void = alloc(new_cap * 8) as **void
        
        if new_data == null {
            mutex_unlock(&q.lock)
            return false
        }
        
        // Copy in order
        let i: int64 = 0
        let idx: int64 = q.head
        while i < q.size {
            new_data[i] = q.data[idx]
            idx = (idx + 1) % q.capacity
            i = i + 1
        }
        
        while i < new_cap {
            new_data[i] = null
            i = i + 1
        }
        
        free(q.data as *void)
        q.data = new_data
        q.head = 0
        q.tail = q.size
        q.capacity = new_cap
    }
    
    q.data[q.tail] = item
    q.tail = (q.tail + 1) % q.capacity
    q.size = q.size + 1
    
    mutex_unlock(&q.lock)
    return true
}

fn simple_queue_get(q: *SimpleQueue): *void {
    if q == null {
        return null
    }
    
    mutex_lock(&q.lock)
    
    if q.size == 0 {
        mutex_unlock(&q.lock)
        return null
    }
    
    let item: *void = q.data[q.head]
    q.data[q.head] = null
    q.head = (q.head + 1) % q.capacity
    q.size = q.size - 1
    
    mutex_unlock(&q.lock)
    return item
}

fn simple_queue_empty(q: *SimpleQueue): bool {
    if q == null {
        return true
    }
    
    mutex_lock(&q.lock)
    let result: bool = q.size == 0
    mutex_unlock(&q.lock)
    
    return result
}

fn simple_queue_qsize(q: *SimpleQueue): int64 {
    if q == null {
        return 0
    }
    
    mutex_lock(&q.lock)
    let result: int64 = q.size
    mutex_unlock(&q.lock)
    
    return result
}

fn simple_queue_free(q: *SimpleQueue): void {
    if q == null {
        return
    }
    
    if q.data != null {
        free(q.data as *void)
    }
    
    if q.gc_obj != null {
        gc_release(q.gc_obj)
    }
}

// ========================================
// EXTERNAL FUNCTIONS
// ========================================

extern fn time_now_ns(): int64
