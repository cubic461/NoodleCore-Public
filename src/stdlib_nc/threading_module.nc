// threading_module.nc - Threading Module for NoodleCore
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Python's threading module equivalent for Noodle
// Provides high-level threading interface with synchronization
//
// Features:
// - Thread creation and management
// - Thread-local storage
// - Events and barriers
// - Semaphores
// - Timers
// - Lock, RLock, Condition
// - Thread-safe queues
//
// Uses thread.nc for low-level primitives
// Uses FFI for OS-level thread operations

use "thread.nc"
use "ffi.nc"
use "memory.nc"
use "queue.nc"

// ========================================
// CONSTANTS
// ========================================

let THREADING_MAX_THREADS: int64 = 256
let THREADING_MAX_TLS: int64 = 64
let THREADING_MAX_TIMERS: int64 = 128
let THREADING_MAX_SEMAPHORES: int64 = 64

// ========================================
// ENUMS
// ========================================

type ThreadStatus = enum {
    NEW = 0,
    STARTED = 1,
    RUNNING = 2,
    WAITING = 3,
    COMPLETED = 4,
    ERROR = 5
}

type ThreadingError = enum {
    OK = 0,
    THREAD_LIMIT = 1,
    TLS_LIMIT = 2,
    TIMER_LIMIT = 3,
    SEMAPHORE_LIMIT = 4,
    INVALID_THREAD = 5,
    NOT_STARTED = 6,
    ALREADY_STARTED = 7,
    TIMEOUT = 8,
    DEADLOCK = 9
}

// ========================================
// THREAD STRUCTURE
// ========================================

type ThreadingThread = struct {
    id: int64,
    name: *int8,
    native_thread: Thread,
    status: ThreadStatus,
    target: fn(*void) -> *void,
    args: *void,
    result: *void,
    daemon: bool,
    started_at: int64,
    finished_at: int64,
    exception: *int8
}

// ========================================
// LOCK (Reentrant)
// ========================================

type ThreadingLock = struct {
    mutex: Mutex,
    owner_id: int64,
    lock_count: int64,
    cond: Condvar
}

// ========================================
// RLOCK (Recursive Reentrant Lock)
// ========================================

type ThreadingRLock = struct {
    mutex: Mutex,
    owner_id: int64,
    lock_count: int64,
    waiters: int64
}

// ========================================
// CONDITION
// ========================================

type ThreadingCondition = struct {
    lock: *ThreadingLock,
    cond: Condvar,
    waiters: int64
}

// ========================================
// EVENT
// ========================================

type ThreadingEvent = struct {
    flag: bool,
    lock: Mutex,
    cond: Condvar
}

// ========================================
// BARRIER
// ========================================

type ThreadingBarrier = struct {
    parties: int64,
    count: int64,
    lock: Mutex,
    cond: Condvar,
    generation: int64,
    broken: bool
}

type BarrierResult = enum {
    OK = 0,
    BROKEN = 1,
    TIMEOUT = 2
}

// ========================================
// SEMAPHORE
// ========================================

type ThreadingSemaphore = struct {
    value: int64,
    max_value: int64,
    lock: Mutex,
    cond: Condvar,
    waiters: int64
}

// ========================================
// BOUNDED SEMAPHORE
// ========================================

type ThreadingBoundedSemaphore = struct {
    semaphore: ThreadingSemaphore
}

// ========================================
// TIMER
// ========================================

type ThreadingTimer = struct {
    id: int64,
    interval_ms: int64,
    callback: fn() -> void,
    thread: *ThreadingThread,
    active: bool,
    cancelled: bool,
    repeat: bool
}

// ========================================
// THREAD-LOCAL STORAGE
// ========================================

type TLSKey = struct {
    id: int64,
    name: *int8,
    default_value: *void
}

type TLSEntry = struct {
    key_id: int64,
    value: *void
}

type TLSStorage = struct {
    entries: *TLSEntry,
    count: int64,
    capacity: int64
}

// ========================================
// GLOBAL STATE
// ========================================

let threading_threads: *ThreadingThread = null
let threading_thread_count: int64 = 0
let threading_next_thread_id: int64 = 1

let threading_tls_keys: *TLSKey = null
let threading_tls_key_count: int64 = 0
let threading_next_tls_id: int64 = 1

let threading_timers: *ThreadingTimer = null
let threading_timer_count: int64 = 0
let threading_next_timer_id: int64 = 1

let threading_initialized: bool = false
let threading_main_thread_id: int64 = 0

// ========================================
// INITIALIZATION
// ========================================

fn threading_init(): ThreadingError {
    if threading_initialized {
        return ThreadingError.OK
    }
    
    // Allocate thread array
    threading_threads = alloc(THREADING_MAX_THREADS * 96) as *ThreadingThread
    if threading_threads == null {
        return ThreadingError.THREAD_LIMIT
    }
    
    // Allocate TLS keys
    threading_tls_keys = alloc(THREADING_MAX_TLS * 24) as *TLSKey
    if threading_tls_keys == null {
        free(threading_threads as *void)
        return ThreadingError.TLS_LIMIT
    }
    
    // Allocate timers
    threading_timers = alloc(THREADING_MAX_TIMERS * 56) as *ThreadingTimer
    if threading_timers == null {
        free(threading_threads as *void)
        free(threading_tls_keys as *void)
        return ThreadingError.TIMER_LIMIT
    }
    
    threading_main_thread_id = sys_get_thread_id()
    threading_initialized = true
    
    return ThreadingError.OK
}

// ========================================
// THREAD FUNCTIONS
// ========================================

// Create a new thread object
fn threading_thread_new(name: *int8, target: fn(*void) -> *void, args: *void): *ThreadingThread {
    if !threading_initialized {
        threading_init()
    }
    
    if threading_thread_count >= THREADING_MAX_THREADS {
        return null
    }
    
    let idx: int64 = threading_thread_count
    threading_thread_count = threading_thread_count + 1
    
    let t: *ThreadingThread = (threading_threads as int64 + idx * 96) as *ThreadingThread
    
    t.id = threading_next_thread_id
    threading_next_thread_id = threading_next_thread_id + 1
    
    t.name = ffi_string_dup(name)
    t.status = ThreadStatus.NEW
    t.target = target
    t.args = args
    t.result = null
    t.daemon = false
    t.started_at = 0
    t.finished_at = 0
    t.exception = null
    
    return t
}

// Start a thread
fn threading_thread_start(t: *ThreadingThread): ThreadingError {
    if t == null {
        return ThreadingError.INVALID_THREAD
    }
    
    if t.status != ThreadStatus.NEW {
        return ThreadingError.ALREADY_STARTED
    }
    
    // Spawn native thread
    t.native_thread = thread_spawn(threading_thread_wrapper)
    t.status = ThreadStatus.STARTED
    t.started_at = time_now_ns()
    
    return ThreadingError.OK
}

// Thread wrapper function
fn threading_thread_wrapper(): int64 {
    let t: *ThreadingThread = threading_get_current_thread()
    if t == null {
        return -1
    }
    
    t.status = ThreadStatus.RUNNING
    
    // Execute target function
    t.result = t.target(t.args)
    
    t.status = ThreadStatus.COMPLETED
    t.finished_at = time_now_ns()
    
    return 0
}

// Get current thread
fn threading_get_current_thread(): *ThreadingThread {
    let current_id: int64 = sys_get_thread_id()
    
    let i: int64 = 0
    while i < threading_thread_count {
        let t: *ThreadingThread = (threading_threads as int64 + i * 96) as *ThreadingThread
        if t.native_thread.id == current_id {
            return t
        }
        i = i + 1
    }
    
    return null
}

// Join thread (wait for completion)
fn threading_thread_join(t: *ThreadingThread, timeout_ms: int64): ThreadingError {
    if t == null {
        return ThreadingError.INVALID_THREAD
    }
    
    if t.status == ThreadStatus.NEW {
        return ThreadingError.NOT_STARTED
    }
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while t.status != ThreadStatus.COMPLETED {
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                return ThreadingError.TIMEOUT
            }
        }
        thread_sleep_ms(10)
    }
    
    return ThreadingError.OK
}

// Check if thread is alive
fn threading_thread_is_alive(t: *ThreadingThread): bool {
    if t == null {
        return false
    }
    
    return t.status == ThreadStatus.RUNNING || t.status == ThreadStatus.STARTED
}

// Get thread name
fn threading_thread_get_name(t: *ThreadingThread): *int8 {
    if t == null {
        return null
    }
    return t.name
}

// Set thread name
fn threading_thread_set_name(t: *ThreadingThread, name: *int8): void {
    if t == null {
        return
    }
    if t.name != null {
        free(t.name as *void)
    }
    t.name = ffi_string_dup(name)
}

// Check if daemon thread
fn threading_thread_is_daemon(t: *ThreadingThread): bool {
    if t == null {
        return false
    }
    return t.daemon
}

// Set daemon flag
fn threading_thread_set_daemon(t: *ThreadingThread, daemon: bool): void {
    if t == null || t.status != ThreadStatus.NEW {
        return
    }
    t.daemon = daemon
}

// Get thread result
fn threading_thread_get_result(t: *ThreadingThread): *void {
    if t == null || t.status != ThreadStatus.COMPLETED {
        return null
    }
    return t.result
}

// ========================================
// LOCK (Simple)
// ========================================

fn threading_lock_new(): *ThreadingLock {
    let lock: *ThreadingLock = alloc(40) as *ThreadingLock
    if lock == null {
        return null
    }
    
    lock.mutex = mutex_new()
    lock.owner_id = -1
    lock.lock_count = 0
    lock.cond = condvar_new()
    
    return lock
}

fn threading_lock_acquire(lock: *ThreadingLock, blocking: bool, timeout_ms: int64): bool {
    if lock == null {
        return false
    }
    
    let my_id: int64 = sys_get_thread_id()
    
    // Already owned by us
    if lock.owner_id == my_id {
        lock.lock_count = lock.lock_count + 1
        return true
    }
    
    // Try to acquire
    if !blocking {
        if mutex_try_lock(&lock.mutex) {
            lock.owner_id = my_id
            lock.lock_count = 1
            return true
        }
        return false
    }
    
    // Blocking acquire with optional timeout
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while true {
        if mutex_try_lock(&lock.mutex) {
            lock.owner_id = my_id
            lock.lock_count = 1
            return true
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                return false
            }
        }
        
        thread_sleep_ms(1)
    }
}

fn threading_lock_release(lock: *ThreadingLock): bool {
    if lock == null {
        return false
    }
    
    let my_id: int64 = sys_get_thread_id()
    
    if lock.owner_id != my_id {
        return false  // Not our lock
    }
    
    lock.lock_count = lock.lock_count - 1
    
    if lock.lock_count == 0 {
        lock.owner_id = -1
        mutex_unlock(&lock.mutex)
    }
    
    return true
}

fn threading_lock_locked(lock: *ThreadingLock): bool {
    if lock == null {
        return false
    }
    return lock.owner_id >= 0
}

// ========================================
// RLOCK (Recursive)
// ========================================

fn threading_rlock_new(): *ThreadingRLock {
    let lock: *ThreadingRLock = alloc(32) as *ThreadingRLock
    if lock == null {
        return null
    }
    
    lock.mutex = mutex_new()
    lock.owner_id = -1
    lock.lock_count = 0
    lock.waiters = 0
    
    return lock
}

fn threading_rlock_acquire(lock: *ThreadingRLock, blocking: bool, timeout_ms: int64): bool {
    if lock == null {
        return false
    }
    
    let my_id: int64 = sys_get_thread_id()
    
    // Already owned
    if lock.owner_id == my_id {
        lock.lock_count = lock.lock_count + 1
        return true
    }
    
    if !blocking {
        if mutex_try_lock(&lock.mutex) {
            lock.owner_id = my_id
            lock.lock_count = 1
            return true
        }
        return false
    }
    
    lock.waiters = lock.waiters + 1
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while true {
        if mutex_try_lock(&lock.mutex) {
            lock.owner_id = my_id
            lock.lock_count = 1
            lock.waiters = lock.waiters - 1
            return true
        }
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                lock.waiters = lock.waiters - 1
                return false
            }
        }
        
        thread_sleep_ms(1)
    }
}

fn threading_rlock_release(lock: *ThreadingRLock): bool {
    if lock == null {
        return false
    }
    
    let my_id: int64 = sys_get_thread_id()
    
    if lock.owner_id != my_id {
        return false
    }
    
    lock.lock_count = lock.lock_count - 1
    
    if lock.lock_count == 0 {
        lock.owner_id = -1
        mutex_unlock(&lock.mutex)
    }
    
    return true
}

// ========================================
// CONDITION
// ========================================

fn threading_condition_new(lock: *ThreadingLock): *ThreadingCondition {
    let cond: *ThreadingCondition = alloc(32) as *ThreadingCondition
    if cond == null {
        return null
    }
    
    cond.lock = lock
    cond.cond = condvar_new()
    cond.waiters = 0
    
    return cond
}

fn threading_condition_acquire(cond: *ThreadingCondition): bool {
    if cond == null || cond.lock == null {
        return false
    }
    return threading_lock_acquire(cond.lock, true, 0)
}

fn threading_condition_release(cond: *ThreadingCondition): bool {
    if cond == null || cond.lock == null {
        return false
    }
    return threading_lock_release(cond.lock)
}

fn threading_condition_wait(cond: *ThreadingCondition, timeout_ms: int64): bool {
    if cond == null || cond.lock == null {
        return false
    }
    
    cond.waiters = cond.waiters + 1
    condvar_wait(&cond.cond, &cond.lock.mutex)
    cond.waiters = cond.waiters - 1
    
    return true
}

fn threading_condition_notify(cond: *ThreadingCondition, n: int64): void {
    if cond == null {
        return
    }
    
    if n == 1 {
        condvar_signal(&cond.cond)
    } else {
        condvar_broadcast(&cond.cond)
    }
}

fn threading_condition_notify_all(cond: *ThreadingCondition): void {
    if cond == null {
        return
    }
    condvar_broadcast(&cond.cond)
}

// ========================================
// EVENT
// ========================================

fn threading_event_new(): *ThreadingEvent {
    let event: *ThreadingEvent = alloc(24) as *ThreadingEvent
    if event == null {
        return null
    }
    
    event.flag = false
    event.lock = mutex_new()
    event.cond = condvar_new()
    
    return event
}

fn threading_event_is_set(event: *ThreadingEvent): bool {
    if event == null {
        return false
    }
    
    mutex_lock(&event.lock)
    let result: bool = event.flag
    mutex_unlock(&event.lock)
    
    return result
}

fn threading_event_set(event: *ThreadingEvent): void {
    if event == null {
        return
    }
    
    mutex_lock(&event.lock)
    event.flag = true
    condvar_broadcast(&event.cond)
    mutex_unlock(&event.lock)
}

fn threading_event_clear(event: *ThreadingEvent): void {
    if event == null {
        return
    }
    
    mutex_lock(&event.lock)
    event.flag = false
    mutex_unlock(&event.lock)
}

fn threading_event_wait(event: *ThreadingEvent, timeout_ms: int64): bool {
    if event == null {
        return false
    }
    
    mutex_lock(&event.lock)
    
    if event.flag {
        mutex_unlock(&event.lock)
        return true
    }
    
    if timeout_ms == 0 {
        mutex_unlock(&event.lock)
        return false
    }
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while !event.flag {
        mutex_unlock(&event.lock)
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                return false
            }
        }
        
        thread_sleep_ms(1)
        mutex_lock(&event.lock)
    }
    
    mutex_unlock(&event.lock)
    return true
}

// ========================================
// BARRIER
// ========================================

fn threading_barrier_new(parties: int64): *ThreadingBarrier {
    let barrier: *ThreadingBarrier = alloc(40) as *ThreadingBarrier
    if barrier == null {
        return null
    }
    
    barrier.parties = parties
    barrier.count = 0
    barrier.lock = mutex_new()
    barrier.cond = condvar_new()
    barrier.generation = 0
    barrier.broken = false
    
    return barrier
}

fn threading_barrier_wait(barrier: *ThreadingBarrier): BarrierResult {
    if barrier == null {
        return BarrierResult.BROKEN
    }
    
    mutex_lock(&barrier.lock)
    
    if barrier.broken {
        mutex_unlock(&barrier.lock)
        return BarrierResult.BROKEN
    }
    
    let gen: int64 = barrier.generation
    barrier.count = barrier.count + 1
    
    if barrier.count == barrier.parties {
        // Last thread - release all
        barrier.count = 0
        barrier.generation = barrier.generation + 1
        condvar_broadcast(&barrier.cond)
        mutex_unlock(&barrier.lock)
        return BarrierResult.OK
    }
    
    // Wait for others
    while gen == barrier.generation && !barrier.broken {
        mutex_unlock(&barrier.lock)
        thread_sleep_ms(1)
        mutex_lock(&barrier.lock)
    }
    
    let result: BarrierResult = BarrierResult.OK
    if barrier.broken {
        result = BarrierResult.BROKEN
    }
    
    mutex_unlock(&barrier.lock)
    return result
}

fn threading_barrier_abort(barrier: *ThreadingBarrier): void {
    if barrier == null {
        return
    }
    
    mutex_lock(&barrier.lock)
    barrier.broken = true
    condvar_broadcast(&barrier.cond)
    mutex_unlock(&barrier.lock)
}

fn threading_barrier_reset(barrier: *ThreadingBarrier): void {
    if barrier == null {
        return
    }
    
    mutex_lock(&barrier.lock)
    barrier.count = 0
    barrier.broken = false
    barrier.generation = barrier.generation + 1
    condvar_broadcast(&barrier.cond)
    mutex_unlock(&barrier.lock)
}

// ========================================
// SEMAPHORE
// ========================================

fn threading_semaphore_new(value: int64): *ThreadingSemaphore {
    let sem: *ThreadingSemaphore = alloc(40) as *ThreadingSemaphore
    if sem == null {
        return null
    }
    
    sem.value = value
    sem.max_value = value
    sem.lock = mutex_new()
    sem.cond = condvar_new()
    sem.waiters = 0
    
    return sem
}

fn threading_semaphore_acquire(sem: *ThreadingSemaphore, blocking: bool, timeout_ms: int64): bool {
    if sem == null {
        return false
    }
    
    mutex_lock(&sem.lock)
    
    if sem.value > 0 {
        sem.value = sem.value - 1
        mutex_unlock(&sem.lock)
        return true
    }
    
    if !blocking {
        mutex_unlock(&sem.lock)
        return false
    }
    
    sem.waiters = sem.waiters + 1
    
    let start_time: int64 = time_now_ns()
    let timeout_ns: int64 = timeout_ms * 1000000
    
    while sem.value == 0 {
        mutex_unlock(&sem.lock)
        
        if timeout_ms > 0 {
            let elapsed: int64 = time_now_ns() - start_time
            if elapsed >= timeout_ns {
                mutex_lock(&sem.lock)
                sem.waiters = sem.waiters - 1
                mutex_unlock(&sem.lock)
                return false
            }
        }
        
        thread_sleep_ms(1)
        mutex_lock(&sem.lock)
    }
    
    sem.value = sem.value - 1
    sem.waiters = sem.waiters - 1
    mutex_unlock(&sem.lock)
    
    return true
}

fn threading_semaphore_release(sem: *ThreadingSemaphore): bool {
    if sem == null {
        return false
    }
    
    mutex_lock(&sem.lock)
    
    if sem.value < sem.max_value {
        sem.value = sem.value + 1
        condvar_signal(&sem.cond)
    }
    
    mutex_unlock(&sem.lock)
    return true
}

fn threading_semaphore_get_value(sem: *ThreadingSemaphore): int64 {
    if sem == null {
        return 0
    }
    
    mutex_lock(&sem.lock)
    let val: int64 = sem.value
    mutex_unlock(&sem.lock)
    
    return val
}

// ========================================
// BOUNDED SEMAPHORE
// ========================================

fn threading_bounded_semaphore_new(value: int64): *ThreadingBoundedSemaphore {
    let sem: *ThreadingBoundedSemaphore = alloc(40) as *ThreadingBoundedSemaphore
    if sem == null {
        return null
    }
    
    sem.semaphore = ThreadingSemaphore {
        value: value,
        max_value: value,
        lock: mutex_new(),
        cond: condvar_new(),
        waiters: 0
    }
    
    return sem
}

fn threading_bounded_semaphore_acquire(sem: *ThreadingBoundedSemaphore, blocking: bool, timeout_ms: int64): bool {
    if sem == null {
        return false
    }
    return threading_semaphore_acquire(&sem.semaphore, blocking, timeout_ms)
}

fn threading_bounded_semaphore_release(sem: *ThreadingBoundedSemaphore): bool {
    if sem == null {
        return false
    }
    return threading_semaphore_release(&sem.semaphore)
}

// ========================================
// TIMER
// ========================================

fn threading_timer_new(interval_ms: int64, callback: fn() -> void, repeat: bool): *ThreadingTimer {
    if !threading_initialized {
        threading_init()
    }
    
    if threading_timer_count >= THREADING_MAX_TIMERS {
        return null
    }
    
    let idx: int64 = threading_timer_count
    threading_timer_count = threading_timer_count + 1
    
    let timer: *ThreadingTimer = (threading_timers as int64 + idx * 56) as *ThreadingTimer
    
    timer.id = threading_next_timer_id
    threading_next_timer_id = threading_next_timer_id + 1
    
    timer.interval_ms = interval_ms
    timer.callback = callback
    timer.thread = null
    timer.active = false
    timer.cancelled = false
    timer.repeat = repeat
    
    return timer
}

fn threading_timer_start(timer: *ThreadingTimer): ThreadingError {
    if timer == null {
        return ThreadingError.INVALID_THREAD
    }
    
    if timer.active {
        return ThreadingError.ALREADY_STARTED
    }
    
    timer.active = true
    timer.cancelled = false
    
    // Create thread for timer
    timer.thread = threading_thread_new("timer", threading_timer_run, timer as *void)
    if timer.thread == null {
        timer.active = false
        return ThreadingError.THREAD_LIMIT
    }
    
    return threading_thread_start(timer.thread)
}

fn threading_timer_run(args: *void): *void {
    let timer: *ThreadingTimer = args as *ThreadingTimer
    
    while timer.active && !timer.cancelled {
        thread_sleep_ms(timer.interval_ms)
        
        if !timer.cancelled {
            timer.callback()
        }
        
        if !timer.repeat {
            timer.active = false
            break
        }
    }
    
    return null
}

fn threading_timer_cancel(timer: *ThreadingTimer): void {
    if timer == null {
        return
    }
    
    timer.cancelled = true
    timer.active = false
}

// ========================================
// THREAD-LOCAL STORAGE
// ========================================

fn threading_local_new(name: *int8, default_value: *void): int64 {
    if !threading_initialized {
        threading_init()
    }
    
    if threading_tls_key_count >= THREADING_MAX_TLS {
        return -1
    }
    
    let idx: int64 = threading_tls_key_count
    threading_tls_key_count = threading_tls_key_count + 1
    
    let key: *TLSKey = (threading_tls_keys as int64 + idx * 24) as *TLSKey
    
    key.id = threading_next_tls_id
    threading_next_tls_id = threading_next_tls_id + 1
    key.name = ffi_string_dup(name)
    key.default_value = default_value
    
    return key.id
}

fn threading_local_get(key_id: int64): *void {
    // Get thread-local storage for current thread
    let tls: *TLSStorage = sys_get_tls()
    if tls == null {
        // Return default
        let i: int64 = 0
        while i < threading_tls_key_count {
            let key: *TLSKey = (threading_tls_keys as int64 + i * 24) as *TLSKey
            if key.id == key_id {
                return key.default_value
            }
            i = i + 1
        }
        return null
    }
    
    let i: int64 = 0
    while i < tls.count {
        let entry: *TLSEntry = (tls.entries as int64 + i * 16) as *TLSEntry
        if entry.key_id == key_id {
            return entry.value
        }
        i = i + 1
    }
    
    // Return default
    let j: int64 = 0
    while j < threading_tls_key_count {
        let key: *TLSKey = (threading_tls_keys as int64 + j * 24) as *TLSKey
        if key.id == key_id {
            return key.default_value
        }
        j = j + 1
    }
    
    return null
}

fn threading_local_set(key_id: int64, value: *void): bool {
    let tls: *TLSStorage = sys_get_tls()
    if tls == null {
        return false
    }
    
    // Find existing entry
    let i: int64 = 0
    while i < tls.count {
        let entry: *TLSEntry = (tls.entries as int64 + i * 16) as *TLSEntry
        if entry.key_id == key_id {
            entry.value = value
            return true
        }
        i = i + 1
    }
    
    // Add new entry
    if tls.count >= tls.capacity {
        return false
    }
    
    let entry: *TLSEntry = (tls.entries as int64 + tls.count * 16) as *TLSEntry
    entry.key_id = key_id
    entry.value = value
    tls.count = tls.count + 1
    
    return true
}

// ========================================
// ACTIVE COUNT
// ========================================

fn threading_active_count(): int64 {
    let count: int64 = 0
    let i: int64 = 0
    
    while i < threading_thread_count {
        let t: *ThreadingThread = (threading_threads as int64 + i * 96) as *ThreadingThread
        if threading_thread_is_alive(t) {
            count = count + 1
        }
        i = i + 1
    }
    
    return count
}

// ========================================
// MAIN THREAD
// ========================================

fn threading_main_thread(): int64 {
    return threading_main_thread_id
}

fn threading_current_thread(): int64 {
    return sys_get_thread_id()
}

// ========================================
// CLEANUP
// ========================================

fn threading_cleanup(): void {
    // Cancel all timers
    let i: int64 = 0
    while i < threading_timer_count {
        let timer: *ThreadingTimer = (threading_timers as int64 + i * 56) as *ThreadingTimer
        threading_timer_cancel(timer)
        i = i + 1
    }
    
    // Wait for all threads
    i = 0
    while i < threading_thread_count {
        let t: *ThreadingThread = (threading_threads as int64 + i * 96) as *ThreadingThread
        if threading_thread_is_alive(t) && !t.daemon {
            threading_thread_join(t, 5000)
        }
        i = i + 1
    }
    
    // Free arrays
    if threading_threads != null {
        free(threading_threads as *void)
    }
    if threading_tls_keys != null {
        free(threading_tls_keys as *void)
    }
    if threading_timers != null {
        free(threading_timers as *void)
    }
    
    threading_initialized = false
}

// ========================================
// EXTERNAL SYSCALLS
// ========================================

extern fn sys_get_thread_id(): int64
extern fn sys_get_tls(): *TLSStorage
extern fn time_now_ns(): int64

// FFI string utilities
extern fn ffi_string_dup(src: *int8): *int8
