// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// threading_runtime.nc - Threading primitives using noodle_threading.dll
// This is the FFI wrapper that actually works

extern fn noodle_thread_spawn(func: int64, arg: int64) -> int64
extern fn noodle_thread_join(thread: int64) -> int64
extern fn noodle_thread_current_id() -> int64
extern fn noodle_thread_yield() -> none

// Thread handle wrapper
struct Thread {
    handle: int64
}

// Spawn a new thread
fn thread_spawn(func: int64, arg: int64) -> Thread {
    let handle = noodle_thread_spawn(func, arg)
    let t = Thread { handle: handle }
    return t
}

// Join a thread and get result
fn thread_join(t: Thread) -> int64 {
    return noodle_thread_join(t.handle)
}

// Get current thread ID
pub fn thread_id() -> int64 {
    return noodle_thread_current_id()
}

// Yield current thread
fn thread_yield() -> none {
    noodle_thread_yield()
}
