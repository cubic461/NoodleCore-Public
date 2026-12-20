// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// trace.nc - Debugging and tracing module for Noodle stdlib
// Provides tracing, profiling, and debugging utilities

module trace;

extern fn fmt(template: string, ...): string
use "file.nc"
/// Trace level
pub enum Level {
    None = 0,
    Error = 1,
    Warn = 2,
    Info = 3,
    Debug = 4,
    Trace = 5,
    All = 6
}

/// Trace event record
pub struct Event {
    pub timestamp: i64;
    pub level: Level;
    pub source: string;
    pub message: string;
    pub file: string;
    pub line: i32;
    pub function: string;
    pub thread_id: i64;
}

/// Trace configuration
pub struct Config {
    pub level: Level;
    pub enable_console: bool;
    pub enable_file: bool;
    pub file_path: string;
    pub max_file_size: i64;
    pub max_files: i32;
    pub include_timestamp: bool;
    pub include_location: bool;
    pub include_thread: bool;
    pub timestamp_format: string;
    pub colorize: bool;
}

/// Global trace state
static mut config: Config = Config {
    level: Level::Info,
    enable_console: true,
    enable_file: false,
    file_path: "",
    max_file_size: 10 * 1024 * 1024,
    max_files: 5,
    include_timestamp: true,
    include_location: false,
    include_thread: false,
    timestamp_format: "%Y-%m-%d %H:%M:%S",
    colorize: true
};

static mut buffer: list<Event> = [];
static mut buffer_size: i32 = 10000;
static mut buffer_index: i32 = 0;
static mut buffer_enabled: bool = false;
static mut file_handle: i32 = -1;

/// Initialize tracing with config
pub fn init(cfg: Config) -> void {
    config = cfg;
    
    if cfg.enable_file && cfg.file_path != "" {
        file_handle = open(cfg.file_path, "w");
    }
}

/// Get current configuration
pub fn get_config() -> Config {
    return config;
}

/// Set trace level
pub fn set_level(level: Level) -> void {
    config.level = level;
}

/// Enable/disable console output
pub fn set_console(enabled: bool) -> void {
    config.enable_console = enabled;
}

/// Enable/disable file output
pub fn set_file(enabled: bool, path: string = "") -> void {
    config.enable_file = enabled;
    if path != "" {
        config.file_path = path;
    }
    
    if file_handle >= 0 {
        __builtin_file_close(file_handle);
        file_handle = -1;
    }
    
    if enabled && config.file_path != "" {
        file_handle = open(config.file_path, "w");
    }
}

/// Enable/disable buffer
pub fn set_buffer(enabled: bool, size: i32 = 10000) -> void {
    buffer_enabled = enabled;
    buffer_size = size;
    buffer = [];
    buffer_index = 0;
}

/// Log a trace event
pub fn log(level: Level, source: string, message: string) -> void {
    // Check level
    if level > config.level {
        return;
    }
    
    // Get caller info
    let caller = __builtin_caller_info();
    
    // Create event
    let event = Event {
        timestamp: __builtin_time_ns(),
        level: level,
        source: source,
        message: message,
        file: caller.file,
        line: caller.line,
        function: caller.function,
        thread_id: __builtin_thread_id()
    };
    
    // Add to buffer
    if buffer_enabled {
        if buffer.len() < buffer_size {
            buffer.push(event);
        } else {
            buffer[buffer_index] = event;
            buffer_index = (buffer_index + 1) % buffer_size;
        }
    }
    
    // Format output
    let output = format_event(event);
    
    // Console output
    if config.enable_console {
        if config.colorize {
            print_colored(level, output);
        } else {
            println(output);
        }
    }
    
    // File output
    if config.enable_file && file_handle >= 0 {
        write(file_handle, output);
    }
}

/// Format event for output
fn format_event(event: Event) -> string {
    let mut parts: list<string> = [];
    
    // Timestamp
    if config.include_timestamp {
        let time_str = event.timestamp.to_string();
        parts.push(time_str);
    }
    
    // Level
    parts.push(level_string(event.level));
    
    // Thread ID
    if config.include_thread {
        parts.push("[" + event.thread_id.to_string() + "]");
    }
    
    // Source
    if event.source != "" {
        parts.push("[" + event.source + "]");
    }
    
    // Message
    parts.push(event.message);
    
    // Location
    if config.include_location && event.file != "" {
        parts.push("(" + event.file + ":" + event.line.to_string() + ")");
    }
    
    return parts.join(" ");
}

/// Get level string
fn level_string(level: Level) -> string {
    if level == Level::Error { return "ERROR" }
    else if level == Level::Warn { return "WARN" }
    else if level == Level::Info { return "INFO" }
    else if level == Level::Debug { return "DEBUG" }
    else if level == Level::Trace { return "TRACE" }
    else { return "???" }
}

/// Print colored output
fn print_colored(level: Level, message: string) -> void {
    let color = "";
    if level == Level::Error {
        color = "\x1b[31m";  // Red
    } else if level == Level::Warn {
        color = "\x1b[33m";   // Yellow
    } else if level == Level::Info {
        color = "\x1b[32m";   // Green
    } else if level == Level::Debug {
        color = "\x1b[36m";  // Cyan
    } else if level == Level::Trace {
        color = "\x1b[90m";  // Gray
    } else {
        color = "\x1b[0m";
    }
    let reset = "\x1b[0m";
    println(color + message + reset);
}

/// Convenience functions for each level
pub fn error(message: string) -> void {
    log(Level::Error, "", message);
}

pub fn error_src(source: string, message: string) -> void {
    log(Level::Error, source, message);
}

pub fn warn(message: string) -> void {
    log(Level::Warn, "", message);
}

pub fn warn_src(source: string, message: string) -> void {
    log(Level::Warn, source, message);
}

pub fn info(message: string) -> void {
    log(Level::Info, "", message);
}

pub fn info_src(source: string, message: string) -> void {
    log(Level::Info, source, message);
}

pub fn debug(message: string) -> void {
    log(Level::Debug, "", message);
}

pub fn debug_src(source: string, message: string) -> void {
    log(Level::Debug, source, message);
}

pub fn trace(message: string) -> void {
    log(Level::Trace, "", message);
}

pub fn trace_src(source: string, message: string) -> void {
    log(Level::Trace, source, message);
}

/// Get buffered events
pub fn get_events() -> list<Event> {
    return buffer;
}

/// Clear buffer
pub fn clear_buffer() -> void {
    buffer = [];
    buffer_index = 0;
}

/// Flush file output
pub fn flush_trace() -> void {
    if file_handle >= 0 {
        __builtin_file_flush(file_handle);
    }
}

/// Shutdown tracing
pub fn shutdown() -> void {
    flush_trace();
    if file_handle >= 0 {
        __builtin_file_close(file_handle);
        file_handle = -1;
    }
}

/// Profiling support
static mut profile_data: map<string, ProfileEntry> = {};

pub struct ProfileEntry {
    pub name: string;
    pub start_time: i64;
    pub total_time: i64;
    pub call_count: i32;
    pub min_time: i64;
    pub max_time: i64;
}

/// Start profiling a section
pub fn profile_start(name: string) -> void {
    let entry = profile_data[name];
    if entry == null {
        profile_data[name] = ProfileEntry {
            name: name,
            start_time: __builtin_time_ns(),
            total_time: 0,
            call_count: 0,
            min_time: 9223372036854775807,
            max_time: 0
        };
    } else {
        entry.start_time = __builtin_time_ns();
    }
}

/// End profiling a section
pub fn profile_end(name: string) -> void {
    let entry = profile_data[name];
    if entry == null {
        return;
    }
    
    let elapsed = __builtin_time_ns() - entry.start_time;
    entry.total_time += elapsed;
    entry.call_count += 1;
    
    if elapsed < entry.min_time {
        entry.min_time = elapsed;
    }
    if elapsed > entry.max_time {
        entry.max_time = elapsed;
    }
}

/// Get profile data
pub fn profile_get(name: string) -> ProfileEntry? {
    return profile_data[name];
}

/// Get all profile data
pub fn profile_all() -> map<string, ProfileEntry> {
    return profile_data;
}

/// Clear profile data
pub fn profile_clear() -> void {
    profile_data = {};
}

/// Print profile summary
pub fn profile_summary() -> void {
    info("=== Profile Summary ===");
    for name in profile_data.keys() {
        let entry = profile_data[name];
        if entry == null {
            continue;
        }
        let avg = entry.total_time / entry.call_count;
        info(fmt(
            "{}: calls={}, total={}ms, avg={}ns, min={}ns, max={}ns",
            name,
            entry.call_count,
            entry.total_time / 1000000,
            avg,
            entry.min_time,
            entry.max_time
        ));
    }
}

/// Stack trace support
pub fn stack_trace() -> list<string> {
    return __builtin_stack_trace();
}

/// Print stack trace
pub fn print_stack_trace() -> void {
    let trace = stack_trace();
    println("Stack trace:");
    for i in range(0, trace.len()) {
        let frame = trace[i];
        println(fmt("  #{}: {}", i, frame));
    }
}

/// Function enter/exit tracing
pub fn enter(func: string) -> void {
    if config.level >= Level::Trace {
        trace("ENTER: " + func);
    }
}

pub fn exit(func: string) -> void {
    if config.level >= Level::Trace {
        trace("EXIT: " + func);
    }
}

/// Conditional tracing (only if condition is true)
pub fn trace_if(condition: bool, message: string) -> void {
    if condition {
        trace(message);
    }
}

/// Time execution of a function
pub fn time<T>(name: string, func: fn() -> T) -> T {
    profile_start(name);
    let result = func();
    profile_end(name);
    return result;
}

/// Time execution and log
pub fn time_log<T>(name: string, func: fn() -> T) -> T {
    let start = __builtin_time_ns();
    let result = func();
    let elapsed = __builtin_time_ns() - start;
    info(fmt("{}: {}ms", name, elapsed / 1000000));
    return result;
}

/// Create a scoped trace guard (logs enter/exit automatically)
pub fn scope(name: string) -> ScopeGuard {
    enter(name);
    return ScopeGuard { name: name };
}

pub struct ScopeGuard {
    name: string;
}

impl ScopeGuard {
    pub fn drop(self) -> void {
        exit(self.name);
    }
}

/// Memory tracing (debug allocations)
pub fn trace_alloc(ptr: ptr<u8>, size: i64) -> void {
    if config.level >= Level::Trace {
        trace(fmt("ALLOC: {} bytes at {}", size, __nc_int_to_string(ptr)));
    }
}

pub fn trace_free(ptr: ptr<u8>) -> void {
    if config.level >= Level::Trace {
        trace(fmt("FREE: {}", __nc_int_to_string(ptr)));
    }
}

/// Variable inspection
pub fn inspect<T>(name: string, value: T) -> T {
    debug(fmt("INSPECT {} = {:?}", name, value));
    return value;
}

/// Assert with message
pub fn assert_msg(condition: bool, message: string) -> void {
    if !condition {
        error("ASSERTION FAILED: " + message);
        print_stack_trace();
        __builtin_abort();
    }
}

/// Debug breakpoint
pub fn breakpoint() -> void {
    __builtin_debug_break();
}
