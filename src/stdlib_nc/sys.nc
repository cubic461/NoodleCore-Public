// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// sys.nc - System interface module for Noodle stdlib
// Provides system calls, process management, and environment access
//
// NOO-3455: bron was TypeScript/Rust-dialect (module, never, map<..>,
// tuple-return, tuple-destructuring, varargs, ptr<u8>) en compileerde
// nooit. Herschreven in NC op de runtime-builtins uit
// nc_runtime_builtins.h. API-vormen die NC niet heeft:
//   - env_all() -> *List van "KEY=VALUE"-strings (env.nc-layout)
//   - load_avg(idx) -> int64 x1000 (NC heeft geen int64->double bitcast)
//   - memcpy/memset/memcmp -> verwijderd; gebruik memory.nc
//   - syscall(num, ...args) -> verwijderd (varargs); geen runtime

use "collections.nc"
use "env.nc"

// Exit codes
pub const SYS_EXIT_SUCCESS: int64 = 0
pub const SYS_EXIT_FAILURE: int64 = 1

// Process exit
pub fn sys_exit(code: int64) -> void {
    __builtin_exit(code)
}

// Abort program immediately
pub fn sys_abort() -> void {
    __builtin_abort()
}

// Get environment variable ("" when not set)
pub fn sys_env_get(key: str): str {
    return env_get(key)
}

// Set environment variable
pub fn sys_env_set(key: str, value: str) -> bool {
    return __builtin_env_set(key, value) == 1
}

// Remove environment variable
pub fn sys_env_unset(key: str) -> bool {
    return __builtin_env_unset(key) == 1
}

// Check if environment variable exists
pub fn sys_env_exists(key: str) -> bool {
    return string_len(env_get(key)) > 0
}

// All environment variables as a list of "KEY=VALUE" strings
pub fn sys_env_all() -> *List {
    let result: *List = list_new(8)
    let envp: *int64 = __builtin_env_all()
    if envp == null {
        return result
    }
    let i: int64 = 0
    while true {
        let slot: *int64 = envp + i
        let entry: int64 = *slot
        if entry == 0 {
            break
        }
        list_append(result, entry)
        i = i + 1
    }
    return result
}

// Execute system command, return its exit code
pub fn sys_exec(command: str, args: str) -> int64 {
    let cmd: str = command
    if string_len(args) > 0 {
        cmd = string_concat(command, " ")
        cmd = string_concat(cmd, args)
    }
    return __builtin_exec(cmd)
}

// Execute command with arguments list (each element one argument)
pub fn sys_exec_args(command: str, args: *List) -> int64 {
    let cmd: str = command
    let i: int64 = 0
    while i < list_len(args) {
        cmd = string_concat(cmd, " ")
        cmd = string_concat(cmd, list_get(args, i))
        i = i + 1
    }
    return __builtin_exec(cmd)
}

// Execute command in background, return pipe handle (0 on failure)
pub fn sys_exec_async(command: str, args: str) -> int64 {
    let cmd: str = command
    if string_len(args) > 0 {
        cmd = string_concat(command, " ")
        cmd = string_concat(cmd, args)
    }
    return __builtin_exec_async(cmd)
}

// Check if process is running
pub fn sys_process_running(pid: int64) -> bool {
    return __builtin_process_running(pid) == 1
}

// Kill process by PID
pub fn sys_process_kill(pid: int64) -> bool {
    return __builtin_process_kill(pid) == 1
}

// Wait for process to complete (returns raw waitpid status)
pub fn sys_process_wait(pid: int64) -> int64 {
    return __builtin_process_wait(pid)
}

// Get current process ID
pub fn sys_pid() -> int64 {
    return __builtin_pid()
}

// Get parent process ID
pub fn sys_ppid() -> int64 {
    return __builtin_ppid()
}

// Get current working directory
pub fn sys_cwd() -> str {
    return __builtin_cwd()
}

// Change working directory
pub fn sys_chdir(path: str) -> bool {
    return __builtin_chdir(path) == 1
}

// Get system time in seconds since epoch
pub fn sys_time() -> int64 {
    return __builtin_time(0)
}

// Get high-resolution time in nanoseconds
pub fn sys_time_ns() -> int64 {
    return __builtin_time_ns()
}

// Get CPU time used by process (clock ticks; CLOCKS_PER_SEC units)
pub fn sys_cpu_time() -> int64 {
    return __builtin_cpu_time()
}

// Sleep for given seconds
pub fn sys_sleep(seconds: int64) -> void {
    __builtin_sleep_ms(seconds * 1000)
}

// Sleep for given milliseconds
pub fn sys_sleep_ms(ms: int64) -> void {
    __builtin_sleep_ms(ms)
}

// Sleep for given microseconds
pub fn sys_sleep_us(us: int64) -> void {
    let ms: int64 = us / 1000
    __builtin_sleep_ms(ms)
}

// Get number of CPU cores
pub fn sys_cpu_count() -> int64 {
    return __builtin_cpu_count()
}

// Get system memory info
pub struct MemInfo {
    total: int64,
    free: int64,
    available: int64,
    used: int64
}

// Get memory information. The runtime only reports total physical bytes;
// free/available/used are 0 (not provided by the builtin).
pub fn sys_memory_info() -> *MemInfo {
    let gc_obj: *GCObject = gc_alloc(32, null, false)
    if gc_obj == null {
        return null
    }
    let info: *MemInfo = gc_obj.data as *MemInfo
    info.total = __builtin_memory_info()
    info.free = 0
    info.available = 0
    info.used = 0
    return info
}

// Get system load average (1/5/15 min) scaled x1000: idx 0..2
pub fn sys_load_avg(idx: int64) -> int64 {
    return __builtin_load_avg_milli(idx)
}

// Get current user name
pub fn sys_user() -> str {
    let user: str = env_get("USER")
    if string_len(user) > 0 {
        return user
    }
    let username: str = env_get("USERNAME")
    if string_len(username) > 0 {
        return username
    }
    return "unknown"
}

// Get current user home directory
pub fn sys_home() -> str {
    let home: str = env_get("HOME")
    if string_len(home) > 0 {
        return home
    }
    let user_profile: str = env_get("USERPROFILE")
    if string_len(user_profile) > 0 {
        return user_profile
    }
    return ""
}

// Get system locale (language part of $LANG / $LC_ALL, "C" when unset)
pub fn sys_locale() -> str {
    let lang: str = env_get("LANG")
    if string_len(lang) > 0 {
        let parts: *List = string_split(lang, ".")
        return list_get(parts, 0)
    }
    let lc_all: str = env_get("LC_ALL")
    if string_len(lc_all) > 0 {
        let parts: *List = string_split(lc_all, ".")
        return list_get(parts, 0)
    }
    return "C"
}

// Get system timezone ($TZ, else the runtime timezone offset)
pub fn sys_timezone() -> str {
    let tz: str = env_get("TZ")
    if string_len(tz) > 0 {
        return tz
    }
    return __builtin_timezone()
}

// Get system hostname
pub fn sys_hostname() -> str {
    return __builtin_hostname()
}

// Set process priority (nice value on Unix)
pub fn sys_set_priority(priority: int64) -> bool {
    return __builtin_set_priority(0, priority) == 1
}

// Get process priority
pub fn sys_get_priority() -> int64 {
    return __builtin_get_priority(0)
}

// Get executable path
pub fn sys_exe_path() -> str {
    return __builtin_exe_path()
}

// Get system page size
pub fn sys_page_size() -> int64 {
    return __builtin_page_size()
}

// Allocate memory (size bytes; free with sys_free)
pub fn sys_alloc(size: int64) -> *int64 {
    return alloc(size) as *int64
}

// Free memory
pub fn sys_free(ptr: *int64) -> void {
    __builtin_free(ptr)
}

// Reallocate memory
pub fn sys_realloc(ptr: *int64, new_size: int64) -> *int64 {
    return __builtin_realloc(ptr, new_size)
}

// Get errno value
pub fn sys_errno() -> int64 {
    return __builtin_errno()
}

// Get error string for errno
pub fn sys_strerror(code: int64) -> str {
    return __builtin_strerror(code)
}

// Spawn a new thread (fn: int64 handle of a C-style thread entry taking one
// int64 argument; returns 0 on failure)
pub fn sys_thread_spawn(func: int64, arg: int64) -> int64 {
    return __builtin_thread_spawn(func, arg)
}

// Join thread
pub fn sys_thread_join(handle: int64) -> void {
    __builtin_thread_join(handle)
}

// Get current thread ID
pub fn sys_thread_id() -> int64 {
    return __builtin_thread_id()
}

// Create mutex
pub fn sys_mutex_create() -> int64 {
    return __builtin_mutex_create()
}

// Lock mutex
pub fn sys_mutex_lock(handle: int64) -> bool {
    return __builtin_mutex_lock(handle) == 1
}

// Unlock mutex
pub fn sys_mutex_unlock(handle: int64) -> bool {
    return __builtin_mutex_unlock(handle) == 1
}

// Destroy mutex
pub fn sys_mutex_destroy(handle: int64) -> void {
    __builtin_mutex_destroy(handle)
}
