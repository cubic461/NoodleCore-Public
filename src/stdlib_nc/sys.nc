// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// sys.nc - System interface module for Noodle stdlib
// Provides system calls, process management, and environment access

module stdlib.sys;

/// Exit codes
public const EXIT_SUCCESS: i32 = 0;
public const EXIT_FAILURE: i32 = 1;

/// Process exit
public fn exit(code: i32) -> never {
    __builtin_exit(code);
}

/// Abort program immediately
public fn abort() -> never {
    __builtin_abort();
}

/// Get environment variable
public fn env_get(key: string) -> string? {
    return __builtin_env_get(key);
}

/// Set environment variable
public fn env_set(key: string, value: string) -> bool {
    return __builtin_env_set(key, value);
}

/// Remove environment variable
public fn env_unset(key: string) -> bool {
    return __builtin_env_unset(key);
}

/// Check if environment variable exists
public fn env_exists(key: string) -> bool {
    return env_get(key) != null;
}

/// Get all environment variables as map
public fn env_all() -> map<string, string> {
    let mut result: map<string, string> = {};
    let vars = __builtin_env_all();
    for (key, value) in vars {
        result[key] = value;
    }
    return result;
}

/// Execute system command and return output
public fn exec(command: string, args: string = "") -> string {
    return __builtin_exec(command, args);
}

/// Execute command with arguments array
public fn exec_args(command: string, args: []string) -> string {
    let args_str = string::join(args, " ");
    return exec(command, args_str);
}

/// Execute command and return exit code
public fn exec_code(command: string, args: string = "") -> i32 {
    return __builtin_exec_code(command, args);
}

/// Execute command in background, return PID
public fn exec_async(command: string, args: string = "") -> i32 {
    return __builtin_exec_async(command, args);
}

/// Check if process is running
public fn process_running(pid: i32) -> bool {
    return __builtin_process_running(pid);
}

/// Kill process by PID
public fn process_kill(pid: i32) -> bool {
    return __builtin_process_kill(pid);
}

/// Wait for process to complete
public fn process_wait(pid: i32) -> i32 {
    return __builtin_process_wait(pid);
}

/// Get current process ID
public fn pid() -> i32 {
    return __builtin_pid();
}

/// Get parent process ID
public fn ppid() -> i32 {
    return __builtin_ppid();
}

/// Get current working directory
public fn cwd() -> string {
    return __builtin_cwd();
}

/// Change working directory
public fn chdir(path: string) -> bool {
    return __builtin_chdir(path);
}

/// Get system time in seconds since epoch
public fn time() -> i64 {
    return __builtin_time();
}

/// Get high-resolution time in nanoseconds
public fn time_ns() -> i64 {
    return __builtin_time_ns();
}

/// Get CPU time used by process (in seconds)
public fn cpu_time() -> f64 {
    return __builtin_cpu_time();
}

/// Sleep for given seconds
public fn sleep(seconds: f64) -> void {
    __builtin_sleep(seconds);
}

/// Sleep for given milliseconds
public fn sleep_ms(ms: i64) -> void {
    sleep(f64(ms) / 1000.0);
}

/// Sleep for given microseconds
public fn sleep_us(us: i64) -> void {
    sleep(f64(us) / 1000000.0);
}

/// Get number of CPU cores
public fn cpu_count() -> i32 {
    return __builtin_cpu_count();
}

/// Get system memory info
public struct MemInfo {
    pub total: i64;
    pub free: i64;
    pub available: i64;
    pub used: i64;
}

/// Get memory information
public fn memory_info() -> MemInfo {
    return __builtin_memory_info();
}

/// Get system load average (Unix only)
public fn load_avg() -> (f64, f64, f64) {
    return __builtin_load_avg();
}

/// Get current user name
public fn user() -> string {
    let user = env_get("USER");
    if user != null {
        return user;
    }
    let username = env_get("USERNAME");
    if username != null {
        return username;
    }
    return "unknown";
}

/// Get current user home directory
public fn home() -> string {
    let home = env_get("HOME");
    if home != null {
        return home;
    }
    let userProfile = env_get("USERPROFILE");
    if userProfile != null {
        return userProfile;
    }
    return "";
}

/// Get system locale
public fn locale() -> string {
    let lang = env_get("LANG");
    if lang != null {
        // Parse "en_US.UTF-8" format
        let parts = nc___split(lang, ".");
        return parts[0];
    }
    let lc_all = env_get("LC_ALL");
    if lc_all != null {
        let parts = nc___split(lc_all, ".");
        return parts[0];
    }
    return "C";
}

/// Get system timezone
public fn timezone() -> string {
    let tz = env_get("TZ");
    if tz != null {
        return tz;
    }
    return __builtin_timezone();
}

/// Get system hostname
public fn hostname() -> string {
    return __builtin_hostname();
}

/// Set process priority (nice value on Unix, priority class on Windows)
public fn set_priority(priority: i32) -> bool {
    return __builtin_set_priority(priority);
}

/// Get process priority
public fn get_priority() -> i32 {
    return __builtin_get_priority();
}

/// Get command line arguments
public fn args() -> []string {
    return __builtin_args();
}

/// Get executable path
public fn exe_path() -> string {
    return __builtin_exe_path();
}

/// Get system page size
public fn page_size() -> i32 {
    return __builtin_page_size();
}

/// Allocate memory
public fn alloc(size: i64) -> ptr<u8> {
    return __builtin_alloc(size);
}

/// Free memory
public fn free(ptr: ptr<u8>) -> void {
    __builtin_free(ptr);
}

/// Reallocate memory
public fn realloc(ptr: ptr<u8>, new_size: i64) -> ptr<u8> {
    return __builtin_realloc(ptr, new_size);
}

/// Copy memory
public fn memcpy(dst: ptr<u8>, src: ptr<u8>, size: i64) -> void {
    nc_bi_memcpy(dst, src, size);
}

/// Set memory to value
public fn memset(dst: ptr<u8>, value: u8, size: i64) -> void {
    nc_bi_memset(dst, value, size);
}

/// Compare memory
public fn memcmp(a: ptr<u8>, b: ptr<u8>, size: i64) -> i32 {
    return nc_bi_memcmp(a, b, size);
}

/// System call (low-level)
public fn syscall(num: i64, args: ...i64) -> i64 {
    return __builtin_syscall(num, args);
}

/// Get errno value
public fn errno() -> i32 {
    return __builtin_errno();
}

/// Get error string for errno
public fn strerror(code: i32) -> string {
    return __builtin_strerror(code);
}

/// Spawn a new thread
public fn thread_spawn(func: fn() -> void) -> i64 {
    return __builtin_thread_spawn(func);
}

/// Join thread
public fn thread_join(handle: i64) -> void {
    __builtin_thread_join(handle);
}

/// Get current thread ID
public fn thread_id() -> i64 {
    return __builtin_thread_id();
}

/// Create mutex
public fn mutex_create() -> i64 {
    return __builtin_mutex_create();
}

/// Lock mutex
public fn mutex_lock(handle: i64) -> void {
    __builtin_mutex_lock(handle);
}

/// Unlock mutex
public fn mutex_unlock(handle: i64) -> void {
    __builtin_mutex_unlock(handle);
}

/// Destroy mutex
pub fn mutex_destroy(handle: i64) -> void {
    __builtin_mutex_destroy(handle);
}
