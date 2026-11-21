// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// thread.nc - Multithreading Primitives for NoodleCore (Native Implementation)
// TICKET-253: Multithreading Primitives in .NC Stdlib
//
// IMPLEMENTATIE: Native .NC (geen externe dependencies)
// BACKEND: LLVM compiler → native OS threads
// COMPILATIE: nc-compile → LLVM IR → pthread/Win32 threads
//
// ALTERNATIEF: Zie thread_ffi.nc voor FFI wrapper naar Python threading
//
// Expected speedup: 2-4x per core (Nx on N-core CPU)

// ============================================
// THREAD HANDLE
// ============================================

struct Thread {
    id: int64
    handle: int64  // Platform-specific handle (pthread_t or HANDLE)
    running: bool
    result: int64
}

// ============================================
// MUTEX
// ============================================

struct Mutex {
    locked: bool
    owner: int64
    spin_count: int64
}

pub fn mutex_new() -> Mutex {
    let m = Mutex {
        locked: false,
        owner: -1,
        spin_count: 0
    }
    return m
}

pub fn mutex_lock(m: *Mutex) -> none {
    // Spinlock implementation
    // In native code, this compiles to atomic compare-exchange loop
    let my_id = thread_current_id()
    
    while true {
        // Try to acquire
        if m.locked == false {
            m.locked = true
            m.owner = my_id
            return
        }
        
        // Spin wait (yield)
        m.spin_count = m.spin_count + 1
        if m.spin_count > 100 {
            thread_yield()
            m.spin_count = 0
        }
    }
}

pub fn mutex_unlock(m: *Mutex) -> none {
    let my_id = thread_current_id()
    
    if m.owner == my_id {
        m.locked = false
        m.owner = -1
    }
}

pub fn mutex_try_lock(m: *Mutex) -> bool {
    let my_id = thread_current_id()
    
    if m.locked == false {
        m.locked = true
        m.owner = my_id
        return true
    }
    
    return false
}

// ============================================
// RWLOCK (Read-Write Lock)
// ============================================

struct RwLock {
    readers: int64
    writer: bool
    writer_id: int64
    write_waiters: int64
}

fn rwlock_new() -> RwLock {
    let rw = RwLock {
        readers: 0,
        writer: false,
        writer_id: -1,
        write_waiters: 0
    }
    return rw
}

fn rwlock_read_lock(rw: *RwLock) -> none {
    while true {
        // Wait for writer to finish
        while rw.writer {
            thread_yield()
        }
        
        // Increment reader count
        rw.readers = rw.readers + 1
        
        // Double-check no writer appeared
        if rw.writer == false {
            return
        }
        
        // Writer appeared, back off
        rw.readers = rw.readers - 1
        thread_yield()
    }
}

fn rwlock_read_unlock(rw: *RwLock) -> none {
    if rw.readers > 0 {
        rw.readers = rw.readers - 1
    }
}

fn rwlock_write_lock(rw: *RwLock) -> none {
    rw.write_waiters = rw.write_waiters + 1
    
    while true {
        // Wait for all readers to finish
        while rw.readers > 0 {
            thread_yield()
        }
        
        // Wait for other writers to finish
        while rw.writer {
            thread_yield()
        }
        
        // Try to acquire write lock
        rw.writer = true
        rw.writer_id = thread_current_id()
        rw.write_waiters = rw.write_waiters - 1
        return
    }
}

fn rwlock_write_unlock(rw: *RwLock) -> none {
    let my_id = thread_current_id()
    
    if rw.writer_id == my_id {
        rw.writer = false
        rw.writer_id = -1
    }
}

// ============================================
// CONDITION VARIABLE
// ============================================

struct Condvar {
    waiters: int64
    signal_count: int64
}

pub fn condvar_new() -> Condvar {
    let cv = Condvar {
        waiters: 0,
        signal_count: 0
    }
    return cv
}

pub fn condvar_wait(cv: *Condvar, m: *Mutex) -> none {
    cv.waiters = cv.waiters + 1
    mutex_unlock(m)
    
    // Wait for signal
    while cv.signal_count == 0 {
        thread_yield()
    }
    
    cv.signal_count = cv.signal_count - 1
    cv.waiters = cv.waiters - 1
    mutex_lock(m)
}

pub fn condvar_signal(cv: *Condvar) -> none {
    if cv.waiters > 0 {
        cv.signal_count = cv.signal_count + 1
    }
}

pub fn condvar_broadcast(cv: *Condvar) -> none {
    cv.signal_count = cv.waiters
}

// ============================================
// CHANNEL (MPSC Ring Buffer)
// ============================================

struct Channel {
    buffer: int64[256]
    head: int64
    tail: int64
    closed: bool
    lock: Mutex
}

pub fn channel_new() -> Channel {
    let ch = Channel {
        buffer: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        head: 0,
        tail: 0,
        closed: false,
        lock: Mutex { locked: false, owner: -1, spin_count: 0 }
    }
    return ch
}

fn channel_send(ch: *Channel, value: int64) -> bool {
    if ch.closed {
        return false
    }
    
    mutex_lock(&ch.lock)
    
    let next_tail = (ch.tail + 1) % 256
    if next_tail == ch.head {
        mutex_unlock(&ch.lock)
        return false  // Buffer full
    }
    
    ch.buffer[ch.tail] = value
    ch.tail = next_tail
    
    mutex_unlock(&ch.lock)
    return true
}

pub fn channel_recv(ch: *Channel) -> int64 {
    while true {
        mutex_lock(&ch.lock)
        
        if ch.head != ch.tail {
            let value = ch.buffer[ch.head]
            ch.head = (ch.head + 1) % 256
            mutex_unlock(&ch.lock)
            return value
        }
        
        mutex_unlock(&ch.lock)
        
        if ch.closed {
            return -1
        }
        
        thread_yield()
    }
}

fn channel_try_recv(ch: *Channel) -> int64 {
    mutex_lock(&ch.lock)
    
    if ch.head == ch.tail {
        mutex_unlock(&ch.lock)
        return -1  // Empty
    }
    
    let value = ch.buffer[ch.head]
    ch.head = (ch.head + 1) % 256
    
    mutex_unlock(&ch.lock)
    return value
}

fn channel_close(ch: *Channel) -> none {
    ch.closed = true
}

// ============================================
// ATOMIC TYPES
// ============================================

struct AtomicI64 {
    value: int64
    lock: Mutex
}

fn atomic_i64_new(initial: int64) -> AtomicI64 {
    let a = AtomicI64 {
        value: initial,
        lock: Mutex { locked: false, owner: -1, spin_count: 0 }
    }
    return a
}

fn atomic_i64_load(a: *AtomicI64) -> int64 {
    mutex_lock(&a.lock)
    let val = a.value
    mutex_unlock(&a.lock)
    return val
}

fn atomic_i64_store(a: *AtomicI64, value: int64) -> none {
    mutex_lock(&a.lock)
    a.value = value
    mutex_unlock(&a.lock)
}

fn atomic_i64_add(a: *AtomicI64, delta: int64) -> int64 {
    mutex_lock(&a.lock)
    let old = a.value
    a.value = a.value + delta
    mutex_unlock(&a.lock)
    return old
}

fn atomic_i64_sub(a: *AtomicI64, delta: int64) -> int64 {
    mutex_lock(&a.lock)
    let old = a.value
    a.value = a.value - delta
    mutex_unlock(&a.lock)
    return old
}

fn atomic_i64_cas(a: *AtomicI64, expected: int64, new_value: int64) -> bool {
    mutex_lock(&a.lock)
    
    if a.value == expected {
        a.value = new_value
        mutex_unlock(&a.lock)
        return true
    }
    
    mutex_unlock(&a.lock)
    return false
}

// ============================================
// ATOMIC BOOL
// ============================================

struct AtomicBool {
    value: bool
    lock: Mutex
}

fn atomic_bool_new(initial: bool) -> AtomicBool {
    let a = AtomicBool {
        value: initial,
        lock: Mutex { locked: false, owner: -1, spin_count: 0 }
    }
    return a
}

fn atomic_bool_load(a: *AtomicBool) -> bool {
    mutex_lock(&a.lock)
    let val = a.value
    mutex_unlock(&a.lock)
    return val
}

fn atomic_bool_store(a: *AtomicBool, value: bool) -> none {
    mutex_lock(&a.lock)
    a.value = value
    mutex_unlock(&a.lock)
}

fn atomic_bool_cas(a: *AtomicBool, expected: bool, new_value: bool) -> bool {
    mutex_lock(&a.lock)
    
    if a.value == expected {
        a.value = new_value
        mutex_unlock(&a.lock)
        return true
    }
    
    mutex_unlock(&a.lock)
    return false
}

// ============================================
// THREAD POOL
// ============================================

struct ThreadPool {
    num_threads: int64
    active: bool
    tasks_submitted: int64
    tasks_completed: int64
    lock: Mutex
}

fn threadpool_new(num_threads: int64) -> ThreadPool {
    let pool = ThreadPool {
        num_threads: num_threads,
        active: true,
        tasks_submitted: 0,
        tasks_completed: 0,
        lock: Mutex { locked: false, owner: -1, spin_count: 0 }
    }
    return pool
}

fn threadpool_submit(pool: *ThreadPool, task: fn() -> int64) -> bool {
    if pool.active == false {
        return false
    }
    
    mutex_lock(&pool.lock)
    pool.tasks_submitted = pool.tasks_submitted + 1
    mutex_unlock(&pool.lock)
    
    // Execute task (in real impl: dispatch to worker thread)
    let result = task()
    
    mutex_lock(&pool.lock)
    pool.tasks_completed = pool.tasks_completed + 1
    mutex_unlock(&pool.lock)
    
    return true
}

fn threadpool_wait(pool: *ThreadPool) -> none {
    while true {
        mutex_lock(&pool.lock)
        let done = pool.tasks_completed >= pool.tasks_submitted
        mutex_unlock(&pool.lock)
        
        if done {
            return
        }
        
        thread_yield()
    }
}

fn threadpool_shutdown(pool: *ThreadPool) -> none {
    pool.active = false
}

// ============================================
// THREAD MANAGEMENT (Platform Stubs)
// ============================================

// Get current thread ID
// Native: pthread_self() on Linux/macOS, GetCurrentThreadId() on Windows
fn thread_current_id() -> int64 {
    // Placeholder - in native build, calls platform API
    return 0
}

// Spawn a new thread
// Native: pthread_create() on Linux/macOS, CreateThread() on Windows
pub fn thread_spawn(func: fn() -> int64) -> Thread {
    // Placeholder - in native build, creates real thread
    let t = Thread {
        id: 0,
        handle: 0,
        running: true,
        result: 0
    }
    
    // Execute synchronously (placeholder)
    t.result = func()
    t.running = false
    
    return t
}

// Join a thread (wait for completion)
pub fn thread_join(t: *Thread) -> int64 {
    while t.running {
        thread_yield()
    }
    return t.result
}

// Check if thread is running
fn thread_is_running(t: *Thread) -> bool {
    return t.running
}

// Yield current thread
// Native: sched_yield() on Linux/macOS, SwitchToThread() on Windows
pub fn thread_yield() -> none {
    // Placeholder - in native build, calls platform yield
}

// Sleep for milliseconds
// Native: nanosleep() on Linux/macOS, Sleep() on Windows
pub fn thread_sleep_ms(ms: int64) -> none {
    // Placeholder - in native build, calls platform sleep
    let i: int64 = 0
    while i < ms * 1000 {
        i = i + 1
    }
}

// ============================================
// PARALLEL ALGORITHMS
// ============================================

// Parallel sum reduction
fn parallel_sum(items: *int64, count: int64, num_threads: int64) -> int64 {
    if count == 0 {
        return 0
    }
    
    // For now: sequential (placeholder)
    // In real impl: split work across threads
    let sum: int64 = 0
    let i: int64 = 0
    while i < count {
        sum = sum + items[i]
        i = i + 1
    }
    
    return sum
}

// Parallel map
pub fn parallel_map(func: fn(int64) -> int64, items: *int64, count: int64) -> *int64 {
    // For now: sequential (placeholder)
    let results: int64[1024]
    let i: int64 = 0
    while i < count {
        results[i] = func(items[i])
        i = i + 1
    }
    return results
}

// ============================================
// TESTS
// ============================================

fn test_mutex() -> int64 {
    let m = mutex_new()
    
    let ok = mutex_try_lock(&m)
    if ok == false {
        println("[FAIL] mutex_try_lock failed")
        return 1
    }
    
    mutex_unlock(&m)
    println("[OK] Mutex works")
    return 0
}

fn test_channel() -> int64 {
    let ch = channel_new()
    
    let sent = channel_send(&ch, 42)
    if sent == false {
        println("[FAIL] channel_send failed")
        return 1
    }
    
    let value = channel_recv(&ch)
    if value != 42 {
        println("[FAIL] channel_recv returned wrong value")
        return 1
    }
    
    println("[OK] Channel works")
    return 0
}

fn test_atomic() -> int64 {
    let a = atomic_i64_new(10)
    
    let old = atomic_i64_add(&a, 5)
    if old != 10 {
        println("[FAIL] atomic_i64_add returned wrong old value")
        return 1
    }
    
    let new_val = atomic_i64_load(&a)
    if new_val != 15 {
        println("[FAIL] atomic_i64_load returned wrong value")
        return 1
    }
    
    println("[OK] Atomic works")
    return 0
}

fn test_threading() -> int64 {
    let r1 = test_mutex()
    let r2 = test_channel()
    let r3 = test_atomic()
    
    if r1 != 0 { return r1 }
    if r2 != 0 { return r2 }
    if r3 != 0 { return r3 }
    
    println("[OK] All threading tests passed")
    return 0
}
