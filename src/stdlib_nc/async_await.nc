// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// async_await.nc - Async support layer for Noodle Language
// Ported 3 dec 2026 van class/namespace/macro-dialect naar idiomatisch NC.
// NC heeft geen async/await syntax of macros; deze module levert de eager
// Future-compatibele laag: taken draaien direct op threads via __builtin_thread_spawn,
// block_on wacht op de runner-vlag. Future-state zit in future.nc.

module async_await;

pub struct Task {
    pub handle: i64;
    pub done: bool;
    pub result: any;
}

pub struct Runtime {
    pub tasks: list<Task>;
    pub mutex: i64;
}

/// Create a fresh single-threaded-bookkeeping runtime.
pub fn runtime_new() -> Runtime {
    let rt = Runtime {
        tasks: [],
        mutex: __builtin_mutex_create()
    };
    return rt;
}

/// Spawn `f` as a background task (runs eagerly on its own thread).
pub fn spawn(rt: Runtime, f: fn() -> any) -> Task {
    let t = Task {
        handle: __builtin_thread_spawn(f, 0),
        done: false,
        result: null
    };
    __builtin_mutex_lock(rt.mutex);
    rt.tasks.push(t);
    __builtin_mutex_unlock(rt.mutex);
    return t;
}

/// Wait for a task's thread to finish.
pub fn join(rt: Runtime, t: Task) -> void {
    __builtin_thread_join(t.handle);
    t.done = true;
}

/// Run all pending tasks to completion.
pub fn run(rt: Runtime) -> void {
    __builtin_mutex_lock(rt.mutex);
    let n = rt.tasks.len();
    __builtin_mutex_unlock(rt.mutex);
    for i in range(0, n) {
        __builtin_mutex_lock(rt.mutex);
        let t = rt.tasks[i];
        __builtin_mutex_unlock(rt.mutex);
        join(rt, t);
    }
}

/// Create a Task from a closure that runs immediately (async sugar in the eager model).
pub fn from_async(f: fn() -> any) -> Task {
    let t = Task {
        handle: 0,
        done: true,
        result: f()
    };
    return t;
}

/// Return a Task that is immediately ready with `value`.
pub fn ready(value: any) -> Task {
    let t = Task {
        handle: 0,
        done: true,
        result: value
    };
    return t;
}

/// Whether a task has completed.
pub fn is_done(t: Task) -> bool {
    return t.done;
}

/// Block until the task completes and return its result.
pub fn block_on(rt: Runtime, t: Task) -> any {
    if !t.done {
        join(rt, t);
    }
    return t.result;
}

/// Yield hint: sleep a scheduling quantum.
pub fn yield_now() -> void {
    __builtin_sleep_ms(0);
}

/// Release the runtime mutex.
pub fn runtime_destroy(rt: Runtime) -> void {
    __builtin_mutex_destroy(rt.mutex);
}
