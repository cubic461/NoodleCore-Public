// contextlib.nc - Context Management Utilities for NoodleCore
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Python's contextlib module equivalent for Noodle
// Provides utilities for working with context managers
//
// Features:
// - Context manager base types
// - @contextmanager decorator pattern
// - Abstract context managers
// - Exit stack for dynamic context management
// - Redirect stdout/stderr
// - Timer contexts
// - Lock contexts
// - File-like contexts
//
// Usage:
//   use "contextlib.nc"
//   let ctx = context_manager_new()
//   context_manager_enter(ctx)
//   // ... do work ...
//   context_manager_exit(ctx)

use "ffi.nc"
use "memory.nc"
use "thread.nc"
use "file.nc"
use "gc.nc"

// ========================================
// CONSTANTS
// ========================================

let CONTEXT_MAX_STACK: int64 = 64
let CONTEXT_MAX_REDIRECTS: int64 = 16

// ========================================
// ENUMS
// ========================================

type ContextError = enum {
    OK = 0,
    ALREADY_ENTERED = 1,
    NOT_ENTERED = 2,
    STACK_OVERFLOW = 3,
    STACK_UNDERFLOW = 4,
    CALLBACK_ERROR = 5,
    MEMORY_ERROR = 6,
    INVALID = 7
}

type ExitResult = enum {
    CONTINUE = 0,    // Continue normally
    SUPPRESS = 1,    // Suppress exception
    RETHROW = 2      // Rethrow exception
}

// ========================================
// CONTEXT MANAGER BASE
// ========================================

type ContextManager = struct {
    entered: bool,
    enter_count: int64,
    enter_callback: fn(*void) -> *void,
    exit_callback: fn(*void, *int8) -> bool,
    context_data: *void,
    exception: *int8,
    gc_obj: *GCObject
}

// ========================================
// EXIT STACK
// ========================================

type ExitStackEntry = struct {
    manager: *ContextManager,
    callback: fn(*void, *int8) -> bool,
    context_data: *void
}

type ExitStack = struct {
    entries: *ExitStackEntry,
    count: int64,
    capacity: int64,
    gc_obj: *GCObject
}

// ========================================
// REDIRECT CONTEXT
// ========================================

type RedirectTarget = enum {
    STDOUT = 0,
    STDERR = 1,
    STDIN = 2
}

type RedirectContext = struct {
    target: RedirectTarget,
    original_fd: int64,
    new_fd: int64,
    file_path: *int8,
    active: bool
}

// ========================================
// TIMER CONTEXT
// ========================================

type TimerContext = struct {
    start_time: int64,
    end_time: int64,
    elapsed_ms: int64,
    name: *int8,
    callback: fn(*int8, int64) -> void,
    running: bool
}

// ========================================
// LOCK CONTEXT
// ========================================

type LockContext = struct {
    lock: *Mutex,
    owned: bool,
    acquired: bool
}

// ========================================
// NESTED CONTEXT
// ========================================

type NestedContext = struct {
    managers: **ContextManager,
    count: int64,
    current: int64
}

// ========================================
// SUPPRESS CONTEXT
// ========================================

type SuppressContext = struct {
    exceptions: **int8,
    count: int64,
    suppressed_count: int64
}

// ========================================
// CONTEXT MANAGER FUNCTIONS
// ========================================

// Create new context manager
fn context_manager_new(): *ContextManager {
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    if gc_obj == null {
        return null
    }
    
    let cm: *ContextManager = gc_obj.data as *ContextManager
    
    cm.entered = false
    cm.enter_count = 0
    cm.enter_callback = null
    cm.exit_callback = null
    cm.context_data = null
    cm.exception = null
    cm.gc_obj = gc_obj
    
    return cm
}

// Create context manager with callbacks
fn context_manager_with_callbacks(
    enter_fn: fn(*void) -> *void,
    exit_fn: fn(*void, *int8) -> bool,
    data: *void
): *ContextManager {
    let cm: *ContextManager = context_manager_new()
    if cm == null {
        return null
    }
    
    cm.enter_callback = enter_fn
    cm.exit_callback = exit_fn
    cm.context_data = data
    
    return cm
}

// Enter context
fn context_manager_enter(cm: *ContextManager): *void {
    if cm == null {
        return null
    }
    
    cm.entered = true
    cm.enter_count = cm.enter_count + 1
    
    let result: *void = null
    
    if cm.enter_callback != null {
        result = cm.enter_callback(cm.context_data)
    }
    
    return result
}

// Exit context
fn context_manager_exit(cm: *ContextManager, exception: *int8): bool {
    if cm == null {
        return false
    }
    
    let suppress: bool = false
    
    if cm.exit_callback != null {
        suppress = cm.exit_callback(cm.context_data, exception)
    }
    
    cm.enter_count = cm.enter_count - 1
    
    if cm.enter_count <= 0 {
        cm.entered = false
        cm.enter_count = 0
    }
    
    return suppress
}

// Check if in context
fn context_manager_in_context(cm: *ContextManager): bool {
    if cm == null {
        return false
    }
    return cm.entered
}

// Free context manager
fn context_manager_free(cm: *ContextManager): void {
    if cm == null {
        return
    }
    
    // Exit if still entered
    if cm.entered {
        context_manager_exit(cm, null)
    }
    
    if cm.gc_obj != null {
        gc_release(cm.gc_obj)
    }
}

// ========================================
// EXIT STACK FUNCTIONS
// ========================================

// Create new exit stack
fn exit_stack_new(): *ExitStack {
    let gc_obj: *GCObject = gc_alloc(24, null, false)
    if gc_obj == null {
        return null
    }
    
    let stack: *ExitStack = gc_obj.data as *ExitStack
    
    stack.entries = alloc(CONTEXT_MAX_STACK * 32) as *ExitStackEntry
    if stack.entries == null {
        gc_release(gc_obj)
        return null
    }
    
    stack.count = 0
    stack.capacity = CONTEXT_MAX_STACK
    stack.gc_obj = gc_obj
    
    return stack
}

// Push context onto stack
fn exit_stack_push(stack: *ExitStack, cm: *ContextManager): ContextError {
    if stack == null || cm == null {
        return ContextError.INVALID
    }
    
    if stack.count >= stack.capacity {
        return ContextError.STACK_OVERFLOW
    }
    
    // Enter the context
    context_manager_enter(cm)
    
    let entry: *ExitStackEntry = (stack.entries as int64 + stack.count * 32) as *ExitStackEntry
    entry.manager = cm
    entry.callback = cm.exit_callback
    entry.context_data = cm.context_data
    
    stack.count = stack.count + 1
    
    return ContextError.OK
}

// Push a callback onto stack
fn exit_stack_push_callback(
    stack: *ExitStack,
    callback: fn(*void, *int8) -> bool,
    data: *void
): ContextError {
    if stack == null {
        return ContextError.INVALID
    }
    
    if stack.count >= stack.capacity {
        return ContextError.STACK_OVERFLOW
    }
    
    let entry: *ExitStackEntry = (stack.entries as int64 + stack.count * 32) as *ExitStackEntry
    entry.manager = null
    entry.callback = callback
    entry.context_data = data
    
    stack.count = stack.count + 1
    
    return ContextError.OK
}

// Enter a context and add to stack
fn exit_stack_enter_context(stack: *ExitStack, cm: *ContextManager): *void {
    if stack == null || cm == null {
        return null
    }
    
    let result: *void = context_manager_enter(cm)
    
    let err: ContextError = exit_stack_push(stack, cm)
    if err != ContextError.OK {
        context_manager_exit(cm, null)
        return null
    }
    
    return result
}

// Close all contexts (pop all)
fn exit_stack_close(stack: *ExitStack, exception: *int8): bool {
    if stack == null {
        return false
    }
    
    let suppressed: bool = false
    
    // Pop in reverse order
    while stack.count > 0 {
        stack.count = stack.count - 1
        
        let entry: *ExitStackEntry = (stack.entries as int64 + stack.count * 32) as *ExitStackEntry
        
        if entry.manager != null {
            let suppress: bool = context_manager_exit(entry.manager, exception)
            if suppress {
                suppressed = true
            }
        } else if entry.callback != null {
            let suppress: bool = entry.callback(entry.context_data, exception)
            if suppress {
                suppressed = true
            }
        }
    }
    
    return suppressed
}

// Pop last context
fn exit_stack_pop(stack: *ExitStack, exception: *int8): bool {
    if stack == null || stack.count == 0 {
        return false
    }
    
    stack.count = stack.count - 1
    
    let entry: *ExitStackEntry = (stack.entries as int64 + stack.count * 32) as *ExitStackEntry
    
    if entry.manager != null {
        return context_manager_exit(entry.manager, exception)
    } else if entry.callback != null {
        return entry.callback(entry.context_data, exception)
    }
    
    return false
}

// Get stack depth
fn exit_stack_depth(stack: *ExitStack): int64 {
    if stack == null {
        return 0
    }
    return stack.count
}

// Free exit stack
fn exit_stack_free(stack: *ExitStack): void {
    if stack == null {
        return
    }
    
    // Close all remaining contexts
    exit_stack_close(stack, null)
    
    if stack.entries != null {
        free(stack.entries as *void)
    }
    
    if stack.gc_obj != null {
        gc_release(stack.gc_obj)
    }
}

// ========================================
// TIMER CONTEXT FUNCTIONS
// ========================================

fn timer_context_new(name: *int8, callback: fn(*int8, int64) -> void): *TimerContext {
    let timer: *TimerContext = alloc(48) as *TimerContext
    if timer == null {
        return null
    }
    
    timer.start_time = 0
    timer.end_time = 0
    timer.elapsed_ms = 0
    timer.name = ffi_string_dup(name)
    timer.callback = callback
    timer.running = false
    
    return timer
}

fn timer_context_start(timer: *TimerContext): void {
    if timer == null {
        return
    }
    
    timer.start_time = time_now_ns()
    timer.running = true
}

fn timer_context_stop(timer: *TimerContext): int64 {
    if timer == null {
        return 0
    }
    
    timer.end_time = time_now_ns()
    timer.running = false
    timer.elapsed_ms = (timer.end_time - timer.start_time) / 1000000
    
    if timer.callback != null {
        timer.callback(timer.name, timer.elapsed_ms)
    }
    
    return timer.elapsed_ms
}

fn timer_context_elapsed(timer: *TimerContext): int64 {
    if timer == null {
        return 0
    }
    
    if timer.running {
        return (time_now_ns() - timer.start_time) / 1000000
    }
    
    return timer.elapsed_ms
}

// Create timer as context manager
fn timer_context_as_manager(timer: *TimerContext): *ContextManager {
    return context_manager_with_callbacks(
        timer_enter_wrapper,
        timer_exit_wrapper,
        timer as *void
    )
}

fn timer_enter_wrapper(data: *void): *void {
    let timer: *TimerContext = data as *TimerContext
    timer_context_start(timer)
    return data
}

fn timer_exit_wrapper(data: *void, exception: *int8): bool {
    let timer: *TimerContext = data as *TimerContext
    timer_context_stop(timer)
    return false  // Don't suppress exceptions
}

fn timer_context_free(timer: *TimerContext): void {
    if timer == null {
        return
    }
    
    if timer.name != null {
        free(timer.name as *void)
    }
    
    free(timer as *void)
}

// ========================================
// LOCK CONTEXT FUNCTIONS
// ========================================

fn lock_context_new(lock: *Mutex): *LockContext {
    let ctx: *LockContext = alloc(24) as *LockContext
    if ctx == null {
        return null
    }
    
    ctx.lock = lock
    ctx.owned = false
    ctx.acquired = false
    
    return ctx
}

fn lock_context_acquire(ctx: *LockContext): bool {
    if ctx == null || ctx.lock == null {
        return false
    }
    
    mutex_lock(ctx.lock)
    ctx.acquired = true
    ctx.owned = true
    
    return true
}

fn lock_context_release(ctx: *LockContext): bool {
    if ctx == null || ctx.lock == null {
        return false
    }
    
    if ctx.owned {
        mutex_unlock(ctx.lock)
        ctx.owned = false
        ctx.acquired = false
    }
    
    return true
}

// Create lock as context manager
fn lock_context_as_manager(ctx: *LockContext): *ContextManager {
    return context_manager_with_callbacks(
        lock_enter_wrapper,
        lock_exit_wrapper,
        ctx as *void
    )
}

fn lock_enter_wrapper(data: *void): *void {
    let ctx: *LockContext = data as *LockContext
    lock_context_acquire(ctx)
    return data
}

fn lock_exit_wrapper(data: *void, exception: *int8): bool {
    let ctx: *LockContext = data as *LockContext
    lock_context_release(ctx)
    return false  // Don't suppress exceptions
}

fn lock_context_free(ctx: *LockContext): void {
    if ctx == null {
        return
    }
    
    lock_context_release(ctx)
    free(ctx as *void)
}

// ========================================
// SUPPRESS CONTEXT FUNCTIONS
// ========================================

fn suppress_context_new(exceptions: **int8, count: int64): *SuppressContext {
    let ctx: *SuppressContext = alloc(24) as *SuppressContext
    if ctx == null {
        return null
    }
    
    ctx.exceptions = exceptions
    ctx.count = count
    ctx.suppressed_count = 0
    
    return ctx
}

fn suppress_context_should_suppress(ctx: *SuppressContext, exception: *int8): bool {
    if ctx == null || exception == null {
        return false
    }
    
    let i: int64 = 0
    while i < ctx.count {
        if ffi_string_equals(ctx.exceptions[i], exception) {
            return true
        }
        i = i + 1
    }
    
    return false
}

// Create suppress as context manager
fn suppress_context_as_manager(ctx: *SuppressContext): *ContextManager {
    return context_manager_with_callbacks(
        suppress_enter_wrapper,
        suppress_exit_wrapper,
        ctx as *void
    )
}

fn suppress_enter_wrapper(data: *void): *void {
    return data
}

fn suppress_exit_wrapper(data: *void, exception: *int8): bool {
    if exception == null {
        return false
    }
    
    let ctx: *SuppressContext = data as *SuppressContext
    
    if suppress_context_should_suppress(ctx, exception) {
        ctx.suppressed_count = ctx.suppressed_count + 1
        return true  // Suppress
    }
    
    return false
}

fn suppress_context_free(ctx: *SuppressContext): void {
    if ctx == null {
        return
    }
    
    free(ctx as *void)
}

// ========================================
// NESTED CONTEXT FUNCTIONS
// ========================================

fn nested_context_new(managers: **ContextManager, count: int64): *NestedContext {
    let ctx: *NestedContext = alloc(24) as *NestedContext
    if ctx == null {
        return null
    }
    
    ctx.managers = managers
    ctx.count = count
    ctx.current = 0
    
    return ctx
}

fn nested_context_enter_all(ctx: *NestedContext): bool {
    if ctx == null {
        return false
    }
    
    let i: int64 = 0
    while i < ctx.count {
        let result: *void = context_manager_enter(ctx.managers[i])
        if result == null && ctx.managers[i].enter_callback != null {
            // Enter failed, rollback
            let j: int64 = i - 1
            while j >= 0 {
                context_manager_exit(ctx.managers[j], null)
                j = j - 1
            }
            return false
        }
        ctx.current = i + 1
        i = i + 1
    }
    
    return true
}

fn nested_context_exit_all(ctx: *NestedContext, exception: *int8): bool {
    if ctx == null {
        return false
    }
    
    let suppressed: bool = false
    
    // Exit in reverse order
    let i: int64 = ctx.current - 1
    while i >= 0 {
        let suppress: bool = context_manager_exit(ctx.managers[i], exception)
        if suppress {
            suppressed = true
        }
        i = i - 1
    }
    
    ctx.current = 0
    
    return suppressed
}

// Create nested as context manager
fn nested_context_as_manager(ctx: *NestedContext): *ContextManager {
    return context_manager_with_callbacks(
        nested_enter_wrapper,
        nested_exit_wrapper,
        ctx as *void
    )
}

fn nested_enter_wrapper(data: *void): *void {
    let ctx: *NestedContext = data as *NestedContext
    nested_context_enter_all(ctx)
    return data
}

fn nested_exit_wrapper(data: *void, exception: *int8): bool {
    let ctx: *NestedContext = data as *NestedContext
    return nested_context_exit_all(ctx, exception)
}

fn nested_context_free(ctx: *NestedContext): void {
    if ctx == null {
        return
    }
    
    nested_context_exit_all(ctx, null)
    free(ctx as *void)
}

// ========================================
// REDIRECT CONTEXT FUNCTIONS
// ========================================

fn redirect_context_new(target: RedirectTarget, file_path: *int8): *RedirectContext {
    let ctx: *RedirectContext = alloc(40) as *RedirectContext
    if ctx == null {
        return null
    }
    
    ctx.target = target
    ctx.original_fd = -1
    ctx.new_fd = -1
    ctx.file_path = ffi_string_dup(file_path)
    ctx.active = false
    
    return ctx
}

fn redirect_context_start(ctx: *RedirectContext): bool {
    if ctx == null {
        return false
    }
    
    // Save original file descriptor
    if ctx.target == RedirectTarget.STDOUT {
        ctx.original_fd = 1
    } else if ctx.target == RedirectTarget.STDERR {
        ctx.original_fd = 2
    } else {
        ctx.original_fd = 0
    }
    
    // Open new file
    ctx.new_fd = sys_open_file(ctx.file_path, 1)  // O_WRONLY | O_CREAT
    if ctx.new_fd < 0 {
        return false
    }
    
    // Redirect
    if sys_dup2(ctx.new_fd, ctx.original_fd) < 0 {
        sys_close_fd(ctx.new_fd)
        ctx.new_fd = -1
        return false
    }
    
    ctx.active = true
    return true
}

fn redirect_context_stop(ctx: *RedirectContext): bool {
    if ctx == null || !ctx.active {
        return false
    }
    
    // Restore original
    sys_dup2(ctx.original_fd, ctx.original_fd)
    
    // Close new file
    if ctx.new_fd >= 0 {
        sys_close_fd(ctx.new_fd)
        ctx.new_fd = -1
    }
    
    ctx.active = false
    return true
}

// Create redirect as context manager
fn redirect_context_as_manager(ctx: *RedirectContext): *ContextManager {
    return context_manager_with_callbacks(
        redirect_enter_wrapper,
        redirect_exit_wrapper,
        ctx as *void
    )
}

fn redirect_enter_wrapper(data: *void): *void {
    let ctx: *RedirectContext = data as *RedirectContext
    redirect_context_start(ctx)
    return data
}

fn redirect_exit_wrapper(data: *void, exception: *int8): bool {
    let ctx: *RedirectContext = data as *RedirectContext
    redirect_context_stop(ctx)
    return false
}

fn redirect_context_free(ctx: *RedirectContext): void {
    if ctx == null {
        return
    }
    
    redirect_context_stop(ctx)
    
    if ctx.file_path != null {
        free(ctx.file_path as *void)
    }
    
    free(ctx as *void)
}

// ========================================
// CONVENIENCE FUNCTIONS
// ========================================

// Create a simple scoped context
fn scoped_context(enter_fn: fn(*void) -> *void, exit_fn: fn(*void, *int8) -> bool, data: *void): *ContextManager {
    return context_manager_with_callbacks(enter_fn, exit_fn, data)
}

// Create null context (does nothing)
fn null_context(): *ContextManager {
    return context_manager_new()
}

// ========================================
// EXTERNAL SYSCALLS
// ========================================

extern fn time_now_ns(): int64
extern fn sys_open_file(path: *int8, flags: int64): int64
extern fn sys_close_fd(fd: int64): void
extern fn sys_dup2(old_fd: int64, new_fd: int64): int64

// FFI string utilities
extern fn ffi_string_dup(src: *int8): *int8
extern fn ffi_string_equals(a: *int8, b: *int8): bool
