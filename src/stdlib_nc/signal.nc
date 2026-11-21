// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// signal.nc - Signal handling module for Noodle stdlib
// Provides signal registration, handling, and inter-process communication

module stdlib.signal;

/// Signal numbers (Unix-compatible, mapped on Windows)
public const SIGINT: i32 = 2;       // Interrupt (Ctrl+C)
public const SIGILL: i32 = 4;       // Illegal instruction
public const SIGFPE: i32 = 8;       // Floating point exception
public const SIGSEGV: i32 = 11;     // Segmentation fault
public const SIGTERM: i32 = 15;     // Termination request
pub const SIGABRT: i32 = 6;       // Abort
pub const SIGPIPE: i32 = 13;      // Broken pipe
pub const SIGALRM: i32 = 14;      // Alarm clock
pub const SIGUSR1: i32 = 10;      // User-defined 1
pub const SIGUSR2: i32 = 12;      // User-defined 2
pub const SIGCHLD: i32 = 17;      // Child status changed
pub const SIGCONT: i32 = 18;      // Continue
pub const SIGSTOP: i32 = 19;      // Stop
pub const SIGTSTP: i32 = 20;      // Terminal stop (Ctrl+Z)
pub const SIGTTIN: i32 = 21;      // Background read
pub const SIGTTOU: i32 = 22;      // Background write
pub const SIGBUS: i32 = 7;        // Bus error
pub const SIGTRAP: i32 = 5;       // Trace trap
pub const SIGXCPU: i32 = 24;      // CPU time limit exceeded
pub const SIGXFSZ: i32 = 25;      // File size limit exceeded
pub const SIGVTALRM: i32 = 26;    // Virtual alarm clock
pub const SIGPROF: i32 = 27;      // Profiling timer
pub const SIGWINCH: i32 = 28;     // Window size change

/// Signal handler type
pub type SignalHandler = fn(i32) -> void;

/// Special handlers
pub const SIG_DFL: SignalHandler = null;  // Default action
pub const SIG_IGN: SignalHandler = fn(i32) {}; // Ignore signal

/// Signal info passed to handler
pub struct SigInfo {
    pub signo: i32;      // Signal number
    pub code: i32;       // Signal code
    pub pid: i32;        // Sending process ID
    pub uid: i32;        // Sending user ID
    pub addr: ptr<u8>;   // Address that caused fault
    pub value: i64;      // Signal value
}

/// Extended signal handler type with info
pub type SignalHandlerEx = fn(SigInfo) -> void;

/// Internal handler storage
static mut handlers: map<i32, SignalHandler> = {};
static mut handlers_ex: map<i32, SignalHandlerEx> = {};

/// Register signal handler
pub fn register(sig: i32, handler: SignalHandler) -> bool {
    // Store handler
    handlers[sig] = handler;
    
    // Register with runtime
    return __builtin_signal_register(sig, handler);
}

/// Register extended signal handler with info
pub fn register_ex(sig: i32, handler: SignalHandlerEx) -> bool {
    handlers_ex[sig] = handler;
    
    // Create wrapper that constructs SigInfo
    let wrapper = fn(sig_num: i32) {
        let info = __builtin_signal_info(sig_num);
        if handlers_ex[sig_num] != null {
            handlers_ex[sig_num](info);
        }
    };
    
    return __builtin_signal_register(sig, wrapper);
}

/// Ignore a signal
pub fn ignore(sig: i32) -> bool {
    return register(sig, SIG_IGN);
}

/// Restore default signal handler
pub fn reset(sig: i32) -> bool {
    handlers[sig] = null;
    handlers_ex[sig] = null;
    return __builtin_signal_reset(sig);
}

/// Block a signal (prevent delivery)
pub fn block(sig: i32) -> bool {
    return __builtin_signal_block(sig);
}

/// Unblock a signal
pub fn unblock(sig: i32) -> bool {
    return __builtin_signal_unblock(sig);
}

/// Get blocked signals
pub fn blocked() -> []i32 {
    return __builtin_signal_blocked();
}

/// Check if signal is pending
pub fn pending(sig: i32) -> bool {
    return __builtin_signal_pending(sig);
}

/// Get all pending signals
pub fn pending_all() -> []i32 {
    return __builtin_signal_pending_all();
}

/// Send signal to current process
pub fn raise(sig: i32) -> bool {
    return __builtin_signal_raise(sig);
}

/// Send signal to process
pub fn kill(pid: i32, sig: i32) -> bool {
    return __builtin_signal_kill(pid, sig);
}

/// Send signal to process group
pub fn killpg(pgid: i32, sig: i32) -> bool {
    return __builtin_signal_killpg(pgid, sig);
}

/// Send signal with value (queueable)
pub fn queue(pid: i32, sig: i32, value: i64) -> bool {
    return __builtin_signal_queue(pid, sig, value);
}

/// Set alarm timer (seconds)
pub fn alarm(seconds: i32) -> i32 {
    return __builtin_signal_alarm(seconds);
}

/// Set interval timer
pub struct TimerSpec {
    pub interval: i64;   // Interval in nanoseconds
    pub value: i64;      // Initial value in nanoseconds
}

/// Set timer (POSIX timers)
pub fn timer_create(sig: i32) -> i64 {
    return __builtin_timer_create(sig);
}

/// Set timer expiration
pub fn timer_settime(timer_id: i64, spec: TimerSpec) -> bool {
    return __builtin_timer_settime(timer_id, spec.interval, spec.value);
}

/// Get timer expiration
pub fn timer_gettime(timer_id: i64) -> TimerSpec {
    return __builtin_timer_gettime(timer_id);
}

/// Delete timer
pub fn timer_delete(timer_id: i64) -> bool {
    return __builtin_timer_delete(timer_id);
}

/// Pause until signal received
pub fn pause() -> void {
    __builtin_signal_pause();
}

/// Synchronous signal wait
pub fn wait(sig: i32) -> SigInfo {
    return __builtin_signal_wait(sig);
}

/// Wait for any signal from set
pub fn waitset(signals: []i32) -> SigInfo {
    return __builtin_signal_waitset(signals);
}

/// Get signal name
pub fn name(sig: i32) -> string {
    match sig {
        2 => return "SIGINT";
        4 => return "SIGILL";
        5 => return "SIGTRAP";
        6 => return "SIGABRT";
        7 => return "SIGBUS";
        8 => return "SIGFPE";
        10 => return "SIGUSR1";
        11 => return "SIGSEGV";
        12 => return "SIGUSR2";
        13 => return "SIGPIPE";
        14 => return "SIGALRM";
        15 => return "SIGTERM";
        17 => return "SIGCHLD";
        18 => return "SIGCONT";
        19 => return "SIGSTOP";
        20 => return "SIGTSTP";
        21 => return "SIGTTIN";
        22 => return "SIGTTOU";
        24 => return "SIGXCPU";
        25 => return "SIGXFSZ";
        26 => return "SIGVTALRM";
        27 => return "SIGPROF";
        28 => return "SIGWINCH";
        _ => return "UNKNOWN";
    }
}

/// Get signal from name
pub fn from_name(name: string) -> i32 {
    let upper = string::to_upper(name);
    match upper {
        "SIGINT" => return 2;
        "SIGILL" => return 4;
        "SIGTRAP" => return 5;
        "SIGABRT" => return 6;
        "SIGBUS" => return 7;
        "SIGFPE" => return 8;
        "SIGUSR1" => return 10;
        "SIGSEGV" => return 11;
        "SIGUSR2" => return 12;
        "SIGPIPE" => return 13;
        "SIGALRM" => return 14;
        "SIGTERM" => return 15;
        "SIGCHLD" => return 17;
        "SIGCONT" => return 18;
        "SIGSTOP" => return 19;
        "SIGTSTP" => return 20;
        "SIGTTIN" => return 21;
        "SIGTTOU" => return 22;
        "SIGXCPU" => return 24;
        "SIGXFSZ" => return 25;
        "SIGVTALRM" => return 26;
        "SIGPROF" => return 27;
        "SIGWINCH" => return 28;
        _ => return -1;
    }
}

/// Get signal description
pub fn description(sig: i32) -> string {
    match sig {
        2 => return "Interrupt (Ctrl+C)";
        4 => return "Illegal instruction";
        5 => return "Trace trap";
        6 => return "Abort";
        7 => return "Bus error";
        8 => return "Floating point exception";
        10 => return "User-defined signal 1";
        11 => return "Segmentation fault";
        12 => return "User-defined signal 2";
        13 => return "Broken pipe";
        14 => return "Alarm clock";
        15 => return "Termination request";
        17 => return "Child process status changed";
        18 => return "Continue";
        19 => return "Stop";
        20 => return "Terminal stop (Ctrl+Z)";
        21 => return "Background read from terminal";
        22 => return "Background write to terminal";
        24 => return "CPU time limit exceeded";
        25 => return "File size limit exceeded";
        26 => return "Virtual alarm clock";
        27 => return "Profiling timer expired";
        28 => return "Window size changed";
        _ => return "Unknown signal";
    }
}

/// Set up common handlers for graceful shutdown
pub fn setup_shutdown_handlers(on_shutdown: fn() -> void) -> void {
    // Handle SIGINT (Ctrl+C)
    register(SIGINT, fn(sig: i32) {
        on_shutdown();
        sys::exit(0);
    });
    
    // Handle SIGTERM
    register(SIGTERM, fn(sig: i32) {
        on_shutdown();
        sys::exit(0);
    });
}

/// Setup crash handlers for debugging
pub fn setup_crash_handlers(on_crash: fn(string) -> void) -> void {
    // Handle SIGSEGV
    register_ex(SIGSEGV, fn(info: SigInfo) {
        on_crash("Segmentation fault at " + ptr::to_string(info.addr));
        sys::abort();
    });
    
    // Handle SIGABRT
    register(SIGABRT, fn(sig: i32) {
        on_crash("Program aborted");
        sys::abort();
    });
    
    // Handle SIGFPE
    register(SIGFPE, fn(sig: i32) {
        on_crash("Floating point exception");
        sys::abort();
    });
    
    // Handle SIGBUS
    register_ex(SIGBUS, fn(info: SigInfo) {
        on_crash("Bus error at " + ptr::to_string(info.addr));
        sys::abort();
    });
    
    // Handle SIGILL
    register_ex(SIGILL, fn(info: SigInfo) {
        on_crash("Illegal instruction at " + ptr::to_string(info.addr));
        sys::abort();
    });
}
