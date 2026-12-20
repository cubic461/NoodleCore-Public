// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// concurrent.nc - Concurrency utilities for Noodle Language
// Ported 3 dec 2026 van class/namespace-dialect naar idiomatisch NC.
// Thread spawn/join via __builtin_thread_spawn / __builtin_thread_join,
// atomics via mutex-guarded counters.

module concurrent;

/// Thread priority.
pub enum ThreadPriority {
    Low = 0,
    Normal = 1,
    High = 2,
}

/// Handle to a spawned thread.
pub struct Thread {
    pub id: i64;
    pub running: bool;
}

/// Spawn a thread running `task`. Returns a Thread handle.
pub fn spawn(task: fn() -> void) -> Thread {
    let t = Thread {
        id: __builtin_thread_spawn(task, 0),
        running: true
    };
    return t;
}

/// Wait for the thread to finish.
pub fn join(t: Thread) -> void {
    __builtin_thread_join(t.id);
    t.running = false;
}

/// Whether the thread is still marked running (best-effort flag).
pub fn is_running(t: Thread) -> bool {
    return t.running;
}

/// Get the raw thread id.
pub fn get_id(t: Thread) -> i64 {
    return t.id;
}

/// Current thread's OS id.
pub fn current_thread_id() -> i64 {
    return __builtin_thread_id();
}

// ============================================
// ThreadPool (mutex-guarded task counter)
// ============================================

pub struct ThreadPool {
    pub max_workers: int;
    pub active: int;
    pub pending: int;
    pub mutex: i64;
}

pub fn pool_new(max_workers: int) -> ThreadPool {
    let p = ThreadPool {
        max_workers: max_workers,
        active: 0,
        pending: 0,
        mutex: __builtin_mutex_create()
    };
    return p;
}

/// Submit a task to the pool: spawn immediately when a worker slot is free,
/// otherwise record it as pending (simple eager policy, no work-stealing).
pub fn pool_submit(pool: ThreadPool, task: fn() -> void) -> void {
    __builtin_mutex_lock(pool.mutex);
    let started = false;
    if pool.active < pool.max_workers {
        pool.active = pool.active + 1;
        started = true;
    } else {
        pool.pending = pool.pending + 1;
    }
    __builtin_mutex_unlock(pool.mutex);
    if started {
        spawn(task);
    }
}

/// Number of currently active workers.
pub fn pool_active_count(pool: ThreadPool) -> int {
    __builtin_mutex_lock(pool.mutex);
    let n = pool.active;
    __builtin_mutex_unlock(pool.mutex);
    return n;
}

/// Number of queued-but-not-started tasks.
pub fn pool_pending_tasks(pool: ThreadPool) -> int {
    __builtin_mutex_lock(pool.mutex);
    let n = pool.pending;
    __builtin_mutex_unlock(pool.mutex);
    return n;
}

/// Release the pool mutex.
pub fn pool_destroy(pool: ThreadPool) -> void {
    __builtin_mutex_destroy(pool.mutex);
}

// ============================================
// Atomics (mutex-guarded)
// ============================================

pub struct AtomicInteger {
    pub value: int;
    pub mutex: i64;
}

pub fn atomic_new(initial: int) -> AtomicInteger {
    let a = AtomicInteger {
        value: initial,
        mutex: __builtin_mutex_create()
    };
    return a;
}

pub fn atomic_load(a: AtomicInteger) -> int {
    __builtin_mutex_lock(a.mutex);
    let v = a.value;
    __builtin_mutex_unlock(a.mutex);
    return v;
}

pub fn atomic_store(a: AtomicInteger, new_value: int) -> void {
    __builtin_mutex_lock(a.mutex);
    a.value = new_value;
    __builtin_mutex_unlock(a.mutex);
}

pub fn atomic_add(a: AtomicInteger, delta: int) -> int {
    __builtin_mutex_lock(a.mutex);
    a.value = a.value + delta;
    let v = a.value;
    __builtin_mutex_unlock(a.mutex);
    return v;
}

pub fn atomic_sub(a: AtomicInteger, delta: int) -> int {
    __builtin_mutex_lock(a.mutex);
    a.value = a.value - delta;
    let v = a.value;
    __builtin_mutex_unlock(a.mutex);
    return v;
}

pub fn atomic_increment(a: AtomicInteger) -> int {
    return atomic_add(a, 1);
}

pub fn atomic_decrement(a: AtomicInteger) -> int {
    return atomic_sub(a, 1);
}

pub fn atomic_compare_exchange(a: AtomicInteger, expected: int, desired: int) -> bool {
    let swapped = false;
    __builtin_mutex_lock(a.mutex);
    if a.value == expected {
        a.value = desired;
        swapped = true;
    }
    __builtin_mutex_unlock(a.mutex);
    return swapped;
}

pub fn atomic_destroy(a: AtomicInteger) -> void {
    __builtin_mutex_destroy(a.mutex);
}
