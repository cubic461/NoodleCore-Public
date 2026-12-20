// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// signal.nc - Signal handling module for Noodle stdlib
// Provides signal registration, handling, and inter-process communication
// NOO-3455 (4dec): NC-dialect port. Het origineel stond in een Rust-achtig
// dialect (fn-pointer-aliases, static mut maps, lambdas, `sys::exit`,
// match-arms, `module`-decl). Gesporte naar NC: constants -> pub const,
// structs zonder veld-modifiers, match -> if-keten, closure-registratie ->
// runtime-default handlers (closures ondersteunt de compiler nog niet —
// lambda-cluster box/constant; de afwijking staat bij setup_* expliciet).

// ==================== SIGNAL NUMBERS ====================

pub const SIGHUP: i32 = 1        // Hangup
pub const SIGINT: i32 = 2        // Interrupt (Ctrl+C)
pub const SIGQUIT: i32 = 3       // Quit
pub const SIGILL: i32 = 4        // Illegal instruction
pub const SIGTRAP: i32 = 5       // Trace trap
pub const SIGABRT: i32 = 6       // Abort
pub const SIGBUS: i32 = 7        // Bus error
pub const SIGFPE: i32 = 8        // Floating point exception
pub const SIGKILL: i32 = 9       // Kill (cannot be caught)
pub const SIGUSR1: i32 = 10      // User-defined 1
pub const SIGSEGV: i32 = 11      // Segmentation fault
pub const SIGUSR2: i32 = 12      // User-defined 2
pub const SIGPIPE: i32 = 13      // Broken pipe
pub const SIGALRM: i32 = 14      // Alarm clock
pub const SIGTERM: i32 = 15      // Termination request
pub const SIGCHLD: i32 = 17      // Child status changed
pub const SIGCONT: i32 = 18      // Continue
pub const SIGSTOP: i32 = 19      // Stop
pub const SIGTSTP: i32 = 20      // Terminal stop (Ctrl+Z)
pub const SIGTTIN: i32 = 21      // Background read
pub const SIGTTOU: i32 = 22      // Background write
pub const SIGXCPU: i32 = 24      // CPU time limit exceeded
pub const SIGXFSZ: i32 = 25      // File size limit exceeded
pub const SIGVTALRM: i32 = 26    // Virtual alarm clock
pub const SIGPROF: i32 = 27      // Profiling timer
pub const SIGWINCH: i32 = 28     // Window size change

// Special handler waarden (runtime interpreteert deze)
pub const SIG_DFL: i64 = 0       // Default action
pub const SIG_IGN: i64 = 1       // Ignore signal

// ==================== SIGNAL INFO ====================

// Signal info passed to handler
struct SigInfo {
    signo: i32      // Signal number
    code: i32       // Signal code
    pid: i32        // Sending process ID
    uid: i32        // Sending user ID
    addr: i64       // Address that caused fault
    value: i64      // Signal value
}

fn sig_info_new() -> SigInfo {
    let info: SigInfo
    info.signo = 0
    info.code = 0
    info.pid = 0
    info.uid = 0
    info.addr = 0
    info.value = 0
    return info
}

// ==================== CORE REGISTRATION ====================

// Register signal handler (handler-tabel woont in de runtime)
pub fn register(sig: i32, handler: i64) -> bool {
    return __builtin_signal_register(sig, handler)
}

// Register extended signal handler with info
pub fn register_ex(sig: i32, handler: i64) -> bool {
    return __builtin_signal_register_ex(sig, handler)
}

// Ignore a signal
pub fn ignore(sig: i32) -> bool {
    return __builtin_signal_ignore(sig)
}

// Restore default signal handler
pub fn reset(sig: i32) -> bool {
    return __builtin_signal_reset(sig)
}

// ==================== BLOCK / PENDING ====================

// Block a signal (prevent delivery)
pub fn block(sig: i32) -> bool {
    return __builtin_signal_block(sig)
}

// Unblock a signal
pub fn unblock(sig: i32) -> bool {
    return __builtin_signal_unblock(sig)
}

// Get blocked signals
pub fn blocked() -> i64 {
    return __builtin_signal_blocked()
}

// Check if signal is pending
pub fn pending(sig: i32) -> bool {
    return __builtin_signal_pending(sig)
}

// Get all pending signals
pub fn pending_all() -> i64 {
    return __builtin_signal_pending_all()
}

// ==================== SENDING ====================

// Send signal to current process
pub fn raise(sig: i32) -> bool {
    return __builtin_signal_raise(sig)
}

// Send signal to process
pub fn kill(pid: i32, sig: i32) -> bool {
    return __builtin_signal_kill(pid, sig)
}

// Send signal to process group
pub fn killpg(pgid: i32, sig: i32) -> bool {
    return __builtin_signal_killpg(pgid, sig)
}

// Send signal with value (queueable)
pub fn queue(pid: i32, sig: i32, value: i64) -> bool {
    return __builtin_signal_queue(pid, sig, value)
}

// ==================== TIMERS ====================

// Set alarm timer (seconds)
pub fn alarm(seconds: i32) -> i32 {
    return __builtin_signal_alarm(seconds)
}

// Set interval timer
struct TimerSpec {
    interval: i64   // Interval in nanoseconds
    value: i64      // Initial value in nanoseconds
}

fn timer_spec_new() -> TimerSpec {
    let t: TimerSpec
    t.interval = 0
    t.value = 0
    return t
}

// Set timer (POSIX timers). Naam met nc_-prefix: de kale naam botst op
// Linux met de glibc timer_create-prototype uit <time.h> onder _GNU_SOURCE
// (macOS/Darwin heeft die prototypes niet, daar maskeerde het zichzelf).
pub fn nc_timer_create(sig: i32) -> i64 {
    return __builtin_timer_create(sig)
}

// Set timer expiration
pub fn nc_timer_settime(timer_id: i64, interval: i64, value: i64) -> bool {
    return __builtin_timer_settime(timer_id, interval, value)
}

// Get timer expiration
pub fn nc_timer_gettime(timer_id: i64) -> TimerSpec {
    return __builtin_timer_gettime(timer_id)
}

// Delete timer
pub fn nc_timer_delete(timer_id: i64) -> bool {
    return __builtin_timer_delete(timer_id)
}

// ==================== WAITING ====================

// Pause until signal received
pub fn pause() {
    __builtin_signal_pause()
}

// Synchronous signal wait
pub fn wait(sig: i32) -> SigInfo {
    return __builtin_signal_wait(sig)
}

// Wait for any signal from set
pub fn waitset(signals: i64) -> SigInfo {
    return __builtin_signal_waitset(signals)
}

// ==================== NAMES ====================

// Get signal name
pub fn name(sig: i32) -> string {
    if sig == SIGHUP { return "SIGHUP" }
    if sig == SIGINT { return "SIGINT" }
    if sig == SIGQUIT { return "SIGQUIT" }
    if sig == SIGILL { return "SIGILL" }
    if sig == SIGTRAP { return "SIGTRAP" }
    if sig == SIGABRT { return "SIGABRT" }
    if sig == SIGBUS { return "SIGBUS" }
    if sig == SIGFPE { return "SIGFPE" }
    if sig == SIGKILL { return "SIGKILL" }
    if sig == SIGUSR1 { return "SIGUSR1" }
    if sig == SIGSEGV { return "SIGSEGV" }
    if sig == SIGUSR2 { return "SIGUSR2" }
    if sig == SIGPIPE { return "SIGPIPE" }
    if sig == SIGALRM { return "SIGALRM" }
    if sig == SIGTERM { return "SIGTERM" }
    if sig == SIGCHLD { return "SIGCHLD" }
    if sig == SIGCONT { return "SIGCONT" }
    if sig == SIGSTOP { return "SIGSTOP" }
    if sig == SIGTSTP { return "SIGTSTP" }
    if sig == SIGTTIN { return "SIGTTIN" }
    if sig == SIGTTOU { return "SIGTTOU" }
    if sig == SIGXCPU { return "SIGXCPU" }
    if sig == SIGXFSZ { return "SIGXFSZ" }
    if sig == SIGVTALRM { return "SIGVTALRM" }
    if sig == SIGPROF { return "SIGPROF" }
    if sig == SIGWINCH { return "SIGWINCH" }
    return "UNKNOWN"
}

// Get signal from name
pub fn from_name(name: string) -> i32 {
    if name == "SIGHUP" { return 1 }
    if name == "SIGINT" { return 2 }
    if name == "SIGQUIT" { return 3 }
    if name == "SIGILL" { return 4 }
    if name == "SIGTRAP" { return 5 }
    if name == "SIGABRT" { return 6 }
    if name == "SIGBUS" { return 7 }
    if name == "SIGFPE" { return 8 }
    if name == "SIGKILL" { return 9 }
    if name == "SIGUSR1" { return 10 }
    if name == "SIGSEGV" { return 11 }
    if name == "SIGUSR2" { return 12 }
    if name == "SIGPIPE" { return 13 }
    if name == "SIGALRM" { return 14 }
    if name == "SIGTERM" { return 15 }
    if name == "SIGCHLD" { return 17 }
    if name == "SIGCONT" { return 18 }
    if name == "SIGSTOP" { return 19 }
    if name == "SIGTSTP" { return 20 }
    if name == "SIGTTIN" { return 21 }
    if name == "SIGTTOU" { return 22 }
    if name == "SIGXCPU" { return 24 }
    if name == "SIGXFSZ" { return 25 }
    if name == "SIGVTALRM" { return 26 }
    if name == "SIGPROF" { return 27 }
    if name == "SIGWINCH" { return 28 }
    return -1
}

// Get signal description
pub fn description(sig: i32) -> string {
    if sig == SIGHUP { return "Hangup" }
    if sig == SIGINT { return "Interrupt (Ctrl+C)" }
    if sig == SIGQUIT { return "Quit" }
    if sig == SIGILL { return "Illegal instruction" }
    if sig == SIGTRAP { return "Trace trap" }
    if sig == SIGABRT { return "Abort" }
    if sig == SIGBUS { return "Bus error" }
    if sig == SIGFPE { return "Floating point exception" }
    if sig == SIGKILL { return "Killed" }
    if sig == SIGUSR1 { return "User-defined signal 1" }
    if sig == SIGSEGV { return "Segmentation fault" }
    if sig == SIGUSR2 { return "User-defined signal 2" }
    if sig == SIGPIPE { return "Broken pipe" }
    if sig == SIGALRM { return "Alarm clock" }
    if sig == SIGTERM { return "Termination request" }
    if sig == SIGCHLD { return "Child process status changed" }
    if sig == SIGCONT { return "Continue" }
    if sig == SIGSTOP { return "Stop" }
    if sig == SIGTSTP { return "Terminal stop (Ctrl+Z)" }
    if sig == SIGTTIN { return "Background read from terminal" }
    if sig == SIGTTOU { return "Background write to terminal" }
    if sig == SIGXCPU { return "CPU time limit exceeded" }
    if sig == SIGXFSZ { return "File size limit exceeded" }
    if sig == SIGVTALRM { return "Virtual alarm clock" }
    if sig == SIGPROF { return "Profiling timer expired" }
    if sig == SIGWINCH { return "Window size changed" }
    return "Unknown signal"
}

// ==================== SETUP HELPERS ====================

// NOO-3455: het origineel registreerde hier closures (`fn(sig) { on_shutdown();
// sys::exit(0) }`). Closure-argumenten ondersteunt de compiler nog niet
// (lambda-cluster box/constant). Vereenvoudigde variant: runtime-default
// shutdown-handlers op SIGINT/SIGTERM; de on_shutdown-callback komt terug
// zodra lambda-argumenten ondersteund worden.
pub fn setup_shutdown_handlers() {
    __builtin_signal_default_shutdown()
}

// NOO-3455: zelfde vereenvoudiging: runtime-default crash handlers
// (abort op SIGSEGV/SIGBUS/SIGILL/SIGFPE/SIGABRT) zonder on_crash-callback.
pub fn setup_crash_handlers() {
    __builtin_signal_default_crash()
}
