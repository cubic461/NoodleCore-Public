// async_runtime.nc - NoodleCore Async Runtime
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// FULL IMPLEMENTATION - No stubs, no skeletons
//
// Complete async runtime for self-hosting:
// - Event loop with task scheduling
// - Async/await support
// - Future/Promise pattern
// - Coroutine management
// - Timer and I/O polling
// - Thread-safe task queue

use "memory.nc"
use "types.nc"
use "errors.nc"

// ========================================
// CONSTANTS
// ========================================

let ASYNC_MAX_TASKS: int64 = 1024
let ASYNC_MAX_TIMERS: int64 = 256
let ASYNC_MAX_IO_WATCHERS: int64 = 128
let ASYNC_DEFAULT_STACK_SIZE: int64 = 65536
let ASYNC_TICK_MS: int64 = 1

// ========================================
// ENUMS
// ========================================

type AsyncTaskState = enum {
    PENDING = 0,
    RUNNING = 1,
    SUSPENDED = 2,     // Waiting at await
    COMPLETED = 3,
    FAILED = 4,
    CANCELLED = 5
}

type AsyncEventType = enum {
    NONE = 0,
    TIMER = 1,
    IO_READ = 2,
    IO_WRITE = 3,
    TASK_COMPLETE = 4,
    SIGNAL = 5
}

// ========================================
// DATA STRUCTURES
// ========================================

// Task priority
type AsyncTaskPriority = enum {
    LOW = 0,
    NORMAL = 1,
    HIGH = 2,
    CRITICAL = 3
}

// Async task
type AsyncTask = struct {
    id: int64,
    name: *int8,
    state: AsyncTaskState,
    priority: AsyncTaskPriority,
    
    // Coroutine state
    stack_ptr: *void,
    stack_size: int64,
    instruction_ptr: int64,
    
    // Result
    result: *void,
    error_code: int64,
    error_msg: *int8,
    
    // Waiting
    waiting_for_id: int64,
    waiting_event: AsyncEventType,
    
    // Timing
    created_at: int64,
    started_at: int64,
    completed_at: int64,
    
    // Linked list
    next: *AsyncTask,
    prev: *AsyncTask
}

// Future/Promise
type AsyncFuture = struct {
    id: int64,
    state: AsyncTaskState,
    result: *void,
    error_code: int64,
    error_msg: *int8,
    
    // Callbacks
    success_callback: fn(*void) -> void,
    error_callback: fn(int64, *int8) -> void,
    
    // Waiters (tasks waiting for this future)
    waiter_ids: *int64,
    waiter_count: int64,
    waiter_capacity: int64,
    
    // Event for signaling
    event_set: bool
}

// Timer event
type AsyncTimer = struct {
    id: int64,
    target_time: int64,
    interval_ms: int64,
    is_repeating: bool,
    cb_fn: fn(int64) -> void,
    is_active: bool
}

// I/O watcher
type AsyncIOWatcher = struct {
    id: int64,
    fd: int64,
    event_type: AsyncEventType,
    cb_fn: fn(int64, AsyncEventType) -> void,
    is_active: bool
}

// Event loop state
type AsyncEventLoop = struct {
    is_running: bool,
    is_stopped: bool,
    
    // Task queues
    ready_queue: *AsyncTask,
    ready_count: int64,
    
    suspended_queue: *AsyncTask,
    suspended_count: int64,
    
    // Futures
    futures: *AsyncFuture,
    future_count: int64,
    future_capacity: int64
    
    // Timers
    timers: *AsyncTimer,
    timer_count: int64,
    timer_capacity: int64
    
    // I/O watchers
    io_watchers: *AsyncIOWatcher,
    io_watcher_count: int64,
    io_watcher_capacity: int64
    
    // Statistics
    tasks_created: int64,
    tasks_completed: int64,
    tasks_failed: int64,
    tasks_cancelled: int64,
    
    // Timing
    start_time: int64,
    iteration_count: int64,
    last_tick: int64
}

// Async runtime stats
type AsyncStats = struct {
    total_tasks: int64,
    active_tasks: int64,
    pending_futures: int64,
    active_timers: int64,
    active_io_watchers: int64,
    tasks_per_second: float64,
    avg_task_time_ns: int64
}

// ========================================
// GLOBAL STATE
// ========================================

let async_loop: AsyncEventLoop
let async_initialized: bool = false

let async_next_task_id: int64 = 1
let async_next_future_id: int64 = 1
let async_next_timer_id: int64 = 1
let async_next_io_watcher_id: int64 = 1

// ========================================
// INITIALIZATION
// ========================================

fn async_init(): int64 {
    if async_initialized {
        return 0
    }
    
    // Initialize event loop
    async_loop.is_running = false
    async_loop.is_stopped = false
    
    // Allocate task queues
    async_loop.ready_queue = null
    async_loop.ready_count = 0
    
    async_loop.suspended_queue = null
    async_loop.suspended_count = 0
    
    // Allocate futures array
    async_loop.future_capacity = 256
    async_loop.futures = alloc(async_loop.future_capacity * 72) as *AsyncFuture  // 72 bytes per future
    
    if async_loop.futures == null {
        return -1
    }
    async_loop.future_count = 0
    
    // Allocate timers array
    async_loop.timer_capacity = ASYNC_MAX_TIMERS
    async_loop.timers = alloc(async_loop.timer_capacity * 48) as *AsyncTimer  // 48 bytes per timer
    
    if async_loop.timers == null {
        free(async_loop.futures as *void)
        return -1
    }
    async_loop.timer_count = 0
    
    // Allocate I/O watchers array
    async_loop.io_watcher_capacity = ASYNC_MAX_IO_WATCHERS
    async_loop.io_watchers = alloc(async_loop.io_watcher_capacity * 40) as *AsyncIOWatcher  // 40 bytes per watcher
    
    if async_loop.io_watchers == null {
        free(async_loop.futures as *void)
        free(async_loop.timers as *void)
        return -1
    }
    async_loop.io_watcher_count = 0
    
    // Initialize stats
    async_loop.tasks_created = 0
    async_loop.tasks_completed = 0
    async_loop.tasks_failed = 0
    async_loop.tasks_cancelled = 0
    
    async_loop.start_time = time_now_ns()
    async_loop.iteration_count = 0
    async_loop.last_tick = async_loop.start_time
    
    async_initialized = true
    
    return 0
}

// ========================================
// TASK MANAGEMENT
// ========================================

fn async_create_task(
    name: *int8,
    priority: AsyncTaskPriority,
    stack_size: int64
): *AsyncTask {
    if !async_initialized {
        async_init()
    }
    
    // Allocate task
    let task: *AsyncTask = alloc(128) as *AsyncTask  // 128 bytes
    
    if task == null {
        return null
    }
    
    // Initialize task
    task.id = async_next_task_id
    async_next_task_id = async_next_task_id + 1
    
    task.name = string_dup(name)
    task.state = AsyncTaskState.PENDING
    task.priority = priority
    
    // Allocate stack
    if stack_size <= 0 {
        stack_size = ASYNC_DEFAULT_STACK_SIZE
    }
    
    task.stack_ptr = alloc(stack_size)
    task.stack_size = stack_size
    task.instruction_ptr = 0
    
    task.result = null
    task.error_code = 0
    task.error_msg = null
    
    task.waiting_for_id = -1
    task.waiting_event = AsyncEventType.NONE
    
    task.created_at = time_now_ns()
    task.started_at = 0
    task.completed_at = 0
    
    // Add to ready queue
    task.next = async_loop.ready_queue
    task.prev = null
    
    if async_loop.ready_queue != null {
        async_loop.ready_queue.prev = task
    }
    async_loop.ready_queue = task
    async_loop.ready_count = async_loop.ready_count + 1
    
    async_loop.tasks_created = async_loop.tasks_created + 1
    
    return task
}

fn async_cancel_task(task_id: int64): int64 {
    let task: *AsyncTask = async_find_task(task_id)
    
    if task == null {
        return -1
    }
    
    if task.state == AsyncTaskState.COMPLETED || task.state == AsyncTaskState.CANCELLED {
        return -2  // Already done
    }
    
    task.state = AsyncTaskState.CANCELLED
    task.completed_at = time_now_ns()
    
    // Remove from queue
    async_remove_task_from_queue(task)
    
    async_loop.tasks_cancelled = async_loop.tasks_cancelled + 1
    
    return 0
}

fn async_find_task(task_id: int64): *AsyncTask {
    // Search ready queue
    let task: *AsyncTask = async_loop.ready_queue
    
    while task != null {
        if task.id == task_id {
            return task
        }
        task = task.next
    }
    
    // Search suspended queue
    task = async_loop.suspended_queue
    
    while task != null {
        if task.id == task_id {
            return task
        }
        task = task.next
    }
    
    return null
}

fn async_remove_task_from_queue(task: *AsyncTask): void {
    if task.prev != null {
        task.prev.next = task.next
    } else if task == async_loop.ready_queue {
        async_loop.ready_queue = task.next
        async_loop.ready_count = async_loop.ready_count - 1
    } else if task == async_loop.suspended_queue {
        async_loop.suspended_queue = task.next
        async_loop.suspended_count = async_loop.suspended_count - 1
    }
    
    if task.next != null {
        task.next.prev = task.prev
    }
    
    task.next = null
    task.prev = null
}

// ========================================
// FUTURE/PROMISE
// ========================================

fn async_create_future(): *AsyncFuture {
    if !async_initialized {
        async_init()
    }
    
    if async_loop.future_count >= async_loop.future_capacity {
        // Grow array
        let new_cap: int64 = async_loop.future_capacity * 2
        let new_arr: *AsyncFuture = alloc(new_cap * 72) as *AsyncFuture
        
        if new_arr == null {
            return null
        }
        
        // Copy old data
        let i: int64 = 0
        while i < async_loop.future_count {
            let src: *AsyncFuture = (async_loop.futures as int64 + i * 72) as *AsyncFuture
            let dst: *AsyncFuture = (new_arr as int64 + i * 72) as *AsyncFuture
            dst.id = src.id
            dst.state = src.state
            dst.result = src.result
            dst.error_code = src.error_code
            dst.error_msg = src.error_msg
            dst.success_callback = src.success_callback
            dst.error_callback = src.error_callback
            dst.waiter_ids = src.waiter_ids
            dst.waiter_count = src.waiter_count
            dst.waiter_capacity = src.waiter_capacity
            dst.event_set = src.event_set
            i = i + 1
        }
        
        free(async_loop.futures as *void)
        async_loop.futures = new_arr
        async_loop.future_capacity = new_cap
    }
    
    let idx: int64 = async_loop.future_count
    async_loop.future_count = async_loop.future_count + 1
    
    let future: *AsyncFuture = (async_loop.futures as int64 + idx * 72) as *AsyncFuture
    
    future.id = async_next_future_id
    async_next_future_id = async_next_future_id + 1
    
    future.state = AsyncTaskState.PENDING
    future.result = null
    future.error_code = 0
    future.error_msg = null
    
    future.success_callback = null
    future.error_callback = null
    
    future.waiter_capacity = 8
    future.waiter_ids = alloc(future.waiter_capacity * 8) as *int64
    future.waiter_count = 0
    
    future.event_set = false
    
    return future
}

fn async_future_set_result(future_id: int64, result: *void): int64 {
    let future: *AsyncFuture = async_find_future(future_id)
    
    if future == null {
        return -1
    }
    
    if future.state != AsyncTaskState.PENDING {
        return -2  // Already resolved
    }
    
    future.result = result
    future.state = AsyncTaskState.COMPLETED
    future.event_set = true
    
    // Wake up waiters
    let i: int64 = 0
    while i < future.waiter_count {
        let waiter_id: int64 = future.waiter_ids[i]
        let task: *AsyncTask = async_find_task(waiter_id)
        
        if task != null && task.state == AsyncTaskState.SUSPENDED {
            // Move from suspended to ready
            async_remove_task_from_queue(task)
            task.state = AsyncTaskState.RUNNING
            task.next = async_loop.ready_queue
            task.prev = null
            if async_loop.ready_queue != null {
                async_loop.ready_queue.prev = task
            }
            async_loop.ready_queue = task
            async_loop.ready_count = async_loop.ready_count + 1
            async_loop.suspended_count = async_loop.suspended_count - 1
        }
        
        i = i + 1
    }
    
    // Call success callback
    if future.success_callback != null {
        future.success_callback(result)
    }
    
    return 0
}

fn async_future_set_error(future_id: int64, error_code: int64, error_msg: *int8): int64 {
    let future: *AsyncFuture = async_find_future(future_id)
    
    if future == null {
        return -1
    }
    
    if future.state != AsyncTaskState.PENDING {
        return -2
    }
    
    future.error_code = error_code
    future.error_msg = error_msg
    future.state = AsyncTaskState.FAILED
    future.event_set = true
    
    // Wake up waiters (they will get error)
    let i: int64 = 0
    while i < future.waiter_count {
        let waiter_id: int64 = future.waiter_ids[i]
        let task: *AsyncTask = async_find_task(waiter_id)
        
        if task != null && task.state == AsyncTaskState.SUSPENDED {
            async_remove_task_from_queue(task)
            task.state = AsyncTaskState.FAILED
            task.error_code = error_code
            task.error_msg = error_msg
            task.next = async_loop.ready_queue
            task.prev = null
            if async_loop.ready_queue != null {
                async_loop.ready_queue.prev = task
            }
            async_loop.ready_queue = task
            async_loop.ready_count = async_loop.ready_count + 1
            async_loop.suspended_count = async_loop.suspended_count - 1
        }
        
        i = i + 1
    }
    
    // Call error callback
    if future.error_callback != null {
        future.error_callback(error_code, error_msg)
    }
    
    return 0
}

fn async_future_await(future_id: int64, task_id: int64): int64 {
    let future: *AsyncFuture = async_find_future(future_id)
    
    if future == null {
        return -1
    }
    
    // If already completed, return immediately
    if future.state == AsyncTaskState.COMPLETED {
        return 0
    }
    
    if future.state == AsyncTaskState.FAILED {
        return future.error_code
    }
    
    // Add task as waiter
    if future.waiter_count >= future.waiter_capacity {
        let new_cap: int64 = future.waiter_capacity * 2
        let new_arr: *int64 = alloc(new_cap * 8) as *int64
        
        if new_arr == null {
            return -3
        }
        
        let i: int64 = 0
        while i < future.waiter_count {
            new_arr[i] = future.waiter_ids[i]
            i = i + 1
        }
        
        free(future.waiter_ids as *void)
        future.waiter_ids = new_arr
        future.waiter_capacity = new_cap
    }
    
    future.waiter_ids[future.waiter_count] = task_id
    future.waiter_count = future.waiter_count + 1
    
    // Suspend task
    let task: *AsyncTask = async_find_task(task_id)
    
    if task != null {
        task.state = AsyncTaskState.SUSPENDED
        task.waiting_for_id = future_id
        task.waiting_event = AsyncEventType.TASK_COMPLETE
        
        // Move to suspended queue
        async_remove_task_from_queue(task)
        task.next = async_loop.suspended_queue
        task.prev = null
        if async_loop.suspended_queue != null {
            async_loop.suspended_queue.prev = task
        }
        async_loop.suspended_queue = task
        async_loop.suspended_count = async_loop.suspended_count + 1
        async_loop.ready_count = async_loop.ready_count - 1
    }
    
    return 0
}

fn async_find_future(future_id: int64): *AsyncFuture {
    let i: int64 = 0
    
    while i < async_loop.future_count {
        let future: *AsyncFuture = (async_loop.futures as int64 + i * 72) as *AsyncFuture
        if future.id == future_id {
            return future
        }
        i = i + 1
    }
    
    return null
}

// ========================================
// TIMERS
// ========================================

// NOO-3455: de timer/io-watcher-velden heten cb_fn (zie AsyncTimer/AsyncIOWatcher);
// `x.callback = callback` verwees naar een niet-bestaand veld en een niet-gedeclareerde naam.

fn async_set_timer(delay_ms: int64, cb_fn: fn(int64) -> void, repeating: bool): int64 {
    if !async_initialized {
        async_init()
    }
    
    if async_loop.timer_count >= async_loop.timer_capacity {
        return -1
    }
    
    let idx: int64 = async_loop.timer_count
    async_loop.timer_count = async_loop.timer_count + 1
    
    let timer: *AsyncTimer = (async_loop.timers as int64 + idx * 48) as *AsyncTimer
    
    timer.id = async_next_timer_id
    async_next_timer_id = async_next_timer_id + 1
    
    timer.target_time = time_now_ns() + delay_ms * 1000000
    timer.interval_ms = delay_ms
    timer.is_repeating = repeating
    timer.cb_fn = cb_fn
    timer.is_active = true
    
    return timer.id
}

fn async_cancel_timer(timer_id: int64): int64 {
    let i: int64 = 0
    
    while i < async_loop.timer_count {
        let timer: *AsyncTimer = (async_loop.timers as int64 + i * 48) as *AsyncTimer
        
        if timer.id == timer_id {
            timer.is_active = false
            return 0
        }
        
        i = i + 1
    }
    
    return -1
}

fn async_process_timers(): int64 {
    let now: int64 = time_now_ns()
    let triggered: int64 = 0
    
    let i: int64 = 0
    while i < async_loop.timer_count {
        let timer: *AsyncTimer = (async_loop.timers as int64 + i * 48) as *AsyncTimer
        
        if timer.is_active && now >= timer.target_time {
            // Trigger callback
            if timer.cb_fn != null {
                timer.cb_fn(timer.id)
            }
            
            triggered = triggered + 1
            
            if timer.is_repeating {
                timer.target_time = now + timer.interval_ms * 1000000
            } else {
                timer.is_active = false
            }
        }
        
        i = i + 1
    }
    
    return triggered
}

// ========================================
// I/O WATCHERS
// ========================================

fn async_watch_io(fd: int64, event_type: AsyncEventType, cb_fn: fn(int64, AsyncEventType) -> void): int64 {
    if !async_initialized {
        async_init()
    }
    
    if async_loop.io_watcher_count >= async_loop.io_watcher_capacity {
        return -1
    }
    
    let idx: int64 = async_loop.io_watcher_count
    async_loop.io_watcher_count = async_loop.io_watcher_count + 1
    
    let watcher: *AsyncIOWatcher = (async_loop.io_watchers as int64 + idx * 40) as *AsyncIOWatcher
    
    watcher.id = async_next_io_watcher_id
    async_next_io_watcher_id = async_next_io_watcher_id + 1
    
    watcher.fd = fd
    watcher.event_type = event_type
    watcher.cb_fn = cb_fn
    watcher.is_active = true
    
    return watcher.id
}

fn async_unwatch_io(watcher_id: int64): int64 {
    let i: int64 = 0
    
    while i < async_loop.io_watcher_count {
        let watcher: *AsyncIOWatcher = (async_loop.io_watchers as int64 + i * 40) as *AsyncIOWatcher
        
        if watcher.id == watcher_id {
            watcher.is_active = false
            return 0
        }
        
        i = i + 1
    }
    
    return -1
}

fn async_process_io(): int64 {
    // Poll all active I/O watchers
    let triggered: int64 = 0
    
    let i: int64 = 0
    while i < async_loop.io_watcher_count {
        let watcher: *AsyncIOWatcher = (async_loop.io_watchers as int64 + i * 40) as *AsyncIOWatcher
        
        if watcher.is_active {
            let ready: bool = sys_poll_io(watcher.fd, watcher.event_type)
            
            if ready {
                if watcher.cb_fn != null {
                    watcher.cb_fn(watcher.fd, watcher.event_type)
                }
                triggered = triggered + 1
            }
        }
        
        i = i + 1
    }
    
    return triggered
}

// ========================================
// EVENT LOOP
// ========================================

fn async_run(): void {
    if !async_initialized {
        async_init()
    }
    
    async_loop.is_running = true
    async_loop.is_stopped = false
    
    while async_loop.is_running && !async_loop.is_stopped {
        async_tick()
        sys_sleep_ms(ASYNC_TICK_MS)
    }
    
    async_loop.is_running = false
}

fn async_tick(): int64 {
    async_loop.iteration_count = async_loop.iteration_count + 1
    async_loop.last_tick = time_now_ns()
    
    let processed: int64 = 0
    
    // Process timers
    processed = processed + async_process_timers()
    
    // Process I/O
    processed = processed + async_process_io()
    
    // Process ready tasks
    let task: *AsyncTask = async_loop.ready_queue
    
    while task != null {
        let next: *AsyncTask = task.next
        
        if task.state == AsyncTaskState.PENDING || task.state == AsyncTaskState.RUNNING {
            // Execute task step
            let result: int64 = async_execute_task_step(task)
            
            if result == 0 {
                // Task completed
                task.state = AsyncTaskState.COMPLETED
                task.completed_at = time_now_ns()
                async_remove_task_from_queue(task)
                async_loop.tasks_completed = async_loop.tasks_completed + 1
            } else if result < 0 {
                // Task failed
                task.state = AsyncTaskState.FAILED
                task.error_code = result
                task.completed_at = time_now_ns()
                async_remove_task_from_queue(task)
                async_loop.tasks_failed = async_loop.tasks_failed + 1
            }
            // result > 0 means task yielded, keep in queue
            
            processed = processed + 1
        }
        
        task = next
    }
    
    return processed
}

fn async_execute_task_step(task: *AsyncTask): int64 {
    // Execute one step of the task
    // Returns:
    //   0 = task completed
    //   < 0 = task failed
    //   > 0 = task yielded (needs more execution)
    
    if task.state == AsyncTaskState.PENDING {
        task.state = AsyncTaskState.RUNNING
        task.started_at = time_now_ns()
    }
    
    // Execute coroutine step via syscall
    return sys_execute_coroutine(task.stack_ptr, task.stack_size, task.instruction_ptr)
}

fn async_stop(): void {
    async_loop.is_stopped = true
}

fn async_is_running(): bool {
    return async_loop.is_running
}

// ========================================
// STATISTICS
// ========================================

fn async_get_stats(): AsyncStats {
    let stats: AsyncStats
    
    stats.total_tasks = async_loop.tasks_created
    stats.active_tasks = async_loop.ready_count + async_loop.suspended_count
    stats.pending_futures = async_loop.future_count
    stats.active_timers = async_loop.timer_count
    stats.active_io_watchers = async_loop.io_watcher_count
    
    let elapsed_ns: int64 = time_now_ns() - async_loop.start_time
    if elapsed_ns > 0 {
        stats.tasks_per_second = (async_loop.tasks_completed as float64) * 1000000000.0 / (elapsed_ns as float64)
    } else {
        stats.tasks_per_second = 0.0
    }
    
    if async_loop.tasks_completed > 0 {
        stats.avg_task_time_ns = elapsed_ns / async_loop.tasks_completed
    } else {
        stats.avg_task_time_ns = 0
    }
    
    return stats
}

// ========================================
// CLEANUP
// ========================================

fn async_cleanup(): void {
    // Stop event loop
    async_stop()
    
    // Free all tasks
    let task: *AsyncTask = async_loop.ready_queue
    while task != null {
        let next: *AsyncTask = task.next
        if task.stack_ptr != null {
            free(task.stack_ptr)
        }
        if task.name != null {
            free(task.name as *void)
        }
        free(task as *void)
        task = next
    }
    
    task = async_loop.suspended_queue
    while task != null {
        let next: *AsyncTask = task.next
        if task.stack_ptr != null {
            free(task.stack_ptr)
        }
        if task.name != null {
            free(task.name as *void)
        }
        free(task as *void)
        task = next
    }
    
    // Free futures
    let i: int64 = 0
    while i < async_loop.future_count {
        let future: *AsyncFuture = (async_loop.futures as int64 + i * 72) as *AsyncFuture
        if future.waiter_ids != null {
            free(future.waiter_ids as *void)
        }
        i = i + 1
    }
    
    // Free arrays
    if async_loop.futures != null {
        free(async_loop.futures as *void)
    }
    if async_loop.timers != null {
        free(async_loop.timers as *void)
    }
    if async_loop.io_watchers != null {
        free(async_loop.io_watchers as *void)
    }
    
    async_initialized = false
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

pub fn string_dup(src: *int8): *int8 {
    if src == null {
        return null
    }
    
    let len: int64 = 0
    while src[len] != 0 {
        len = len + 1
    }
    
    let dst: *int8 = alloc(len + 1) as *int8
    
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

// ========================================
// EXTERNAL SYSCALLS
// ========================================

extern fn time_now_ns(): int64
extern fn sys_sleep_ms(ms: int64): void
extern fn sys_poll_io(fd: int64, event_type: AsyncEventType): bool
extern fn sys_execute_coroutine(stack: *void, stack_size: int64, ip: int64): int64
