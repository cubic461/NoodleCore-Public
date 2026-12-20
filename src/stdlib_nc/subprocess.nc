// Noodle Standard Library - Subprocess Module
// Process spawning and management (Python subprocess compatible)
// Copyright (c) 2026 Michael van Erp

// use "ffi.nc" — verwijderd: subprocess gebruikt alleen __builtin_*; ffi.nc:1122
// (extern fn met fn-type-param) triggert een parser-cascade die string.nc laat vallen.
use "types.nc"
use "string.nc"

// ============================================
// CONSTANTS
// ============================================

// Process creation flags
let SUBPROCESS_CREATE_NEW_CONSOLE: int = 0x00000010
let SUBPROCESS_CREATE_NO_WINDOW: int = 0x08000000
let SUBPROCESS_DETACHED_PROCESS: int = 0x00000008

// Pipe modes
let PIPE_READ: int = 0
let PIPE_WRITE: int = 1

// Standard streams
let STDIN: int = 0
let STDOUT: int = 1
let STDERR: int = 2

// Exit codes
let EXIT_SUCCESS: int = 0
let EXIT_FAILURE: int = 1
let EXIT_SIGNAL: int = -1

// ============================================
// DATA STRUCTURES
// ============================================

// Process handle structure
type ProcessHandle = struct {
    pid: int64,
    stdin_pipe: int64,
    stdout_pipe: int64,
    stderr_pipe: int64,
    is_running: bool,
    exit_code: int64,
    command: str,
    start_time: int64,
    timeout_ms: int64
}

// Completed process result (like subprocess.CompletedProcess)
type CompletedProcess = struct {
    args: str,
    returncode: int64,
    stdout: str,
    stderr: str,
    success: bool
}

// Process configuration
type ProcessConfig = struct {
    command: str,
    args: [str],
    cwd: str,
    env: [str],
    shell: bool,
    capture_output: bool,
    text: bool,
    timeout_ms: int64,
    stdin_data: str,
    hide_window: bool,
    redirect_stdin: bool,
    redirect_stdout: bool,
    redirect_stderr: bool
}

// Pipe handle
type PipeHandle = struct {
    read_fd: int64,
    write_fd: int64,
    is_open: bool
}

// ============================================
// PROCESS CREATION
// ============================================

// Create default process configuration
fn process_config(command: str): ProcessConfig {
    let config: ProcessConfig
    config.command = command
    config.args = __builtin_array_create_str(0, "")
    config.cwd = ""
    config.env = __builtin_array_create_str(0, "")
    config.shell = true
    config.capture_output = true
    config.text = true
    config.timeout_ms = 30000
    config.stdin_data = ""
    config.hide_window = true
    config.redirect_stdin = false
    config.redirect_stdout = true
    config.redirect_stderr = true
    return config

}
// Add argument to configuration
fn config_add_arg(config: ProcessConfig, arg: str): ProcessConfig {
    __builtin_array_push_str(config.args, arg)
    return config

}
// Set working directory
fn config_set_cwd(config: ProcessConfig, cwd: str): ProcessConfig {
    config.cwd = cwd
    return config

}
// Set timeout in milliseconds
fn config_set_timeout(config: ProcessConfig, timeout_ms: int64): ProcessConfig {
    config.timeout_ms = timeout_ms
    return config

}
// Set whether to use shell
fn config_set_shell(config: ProcessConfig, use_shell: bool): ProcessConfig {
    config.shell = use_shell
    return config

}
// Set stdin data
fn config_set_stdin(config: ProcessConfig, data: str): ProcessConfig {
    config.stdin_data = data
    config.redirect_stdin = true
    return config

}
// ============================================
// LOW-LEVEL PROCESS FUNCTIONS
// ============================================

// NOO-3455 (5dec): commando-regel voor spawn(): command + args, argumenten met
// spaties tussen quotes (zelfde regel als in run()).
fn spawn_build_cmdline(command: str, args: [str]) -> str {
    let cmd_line: str = command
    let arg_count: int = __builtin_array_length_str(args)
    let i: int = 0
    while (i < arg_count) {
        let arg: str = __builtin_array_get_str(args, i)
        if (__builtin_string_find(arg, " ") >= 0) {
            cmd_line = cmd_line + " \"" + arg + "\""
        }
        else {
            cmd_line = cmd_line + " " + arg
        }
        i = i + 1
    }
    return cmd_line
}

// Execute command and return immediately (non-blocking)
pub fn spawn(command: str, args: [str], cwd: str): ProcessHandle {
    let handle: ProcessHandle
    handle.command = command
    handle.is_running = true
    handle.exit_code = 0
    handle.timeout_ms = 30000

    // NOO-3455 (5dec): runtime-contract __builtin_subprocess_spawn(cmd, args, cwd) leest
    // args NIET (NC-[str]-layout is onbekend in C) -> hier de commando-regel componeren
    // (zelfde quoting als run()), anders startte het kind zonder argumenten.
    let cmd_line: str = spawn_build_cmdline(command, args)
    // Call runtime to spawn process (cwd wordt door de runtime toegepast: 'cd <cwd> && cmd')
    handle.pid = __builtin_subprocess_spawn(cmd_line, args, cwd)

    if (handle.pid <= 0) {
        handle.is_running = false
        handle.exit_code = -1

    }
    handle.start_time = __builtin_time_now_ms()
    return handle

}
// Execute command synchronously and wait for completion
pub fn run(config: ProcessConfig): CompletedProcess {
    let result: CompletedProcess
    result.args = config.command
    result.returncode = -1
    result.stdout = ""
    result.stderr = ""
    result.success = false

    // Build command line
    let cmd_line: str = config.command
    let arg_count: int = __builtin_array_length_str(config.args)
    let i: int = 0

    while (i < arg_count) {
        let arg: str = __builtin_array_get_str(config.args, i)
        // Quote argument if it contains spaces
        if (__builtin_string_find(arg, " ") >= 0) {
            cmd_line = cmd_line + " \"" + arg + "\""
        }
        else {
            cmd_line = cmd_line + " " + arg
        }
        i = i + 1

    }
    // Execute via runtime builtin
    let output: str = __builtin_subprocess_run(
        cmd_line,
        config.cwd,
        config.stdin_data,
        config.timeout_ms,
        config.shell,
        config.hide_window
    )

    // Parse output (format: exitcode|stdout|stderr)
    let sep1: int = __builtin_string_find(output, "|")
    if (sep1 >= 0) {
        let exit_str: str = __builtin_string_substring(output, 0, sep1)
        result.returncode = __builtin_string_to_int(exit_str)

        let rest: str = __builtin_string_substring(output, sep1 + 1, __builtin_string_length(output))
        let sep2: int = __builtin_string_find(rest, "|")

        if (sep2 >= 0) {
            result.stdout = __builtin_string_substring(rest, 0, sep2)
            result.stderr = __builtin_string_substring(rest, sep2 + 1, __builtin_string_length(rest))
        }
        else {
            result.stdout = rest
        }
    }
    else {
        result.stdout = output

    }
    result.success = result.returncode == 0
    return result

}
// ============================================
// HIGH-LEVEL CONVENIENCE FUNCTIONS
// ============================================

// Execute command and return stdout (Python subprocess.getoutput)
fn getoutput(command: str): str {
    let config: ProcessConfig = process_config(command)
    config.capture_output = true
    let result: CompletedProcess = run(config)
    return result.stdout

}
// Execute command and return (exitcode, stdout) tuple
fn getstatusoutput(command: str): [str] {
    let config: ProcessConfig = process_config(command)
    let result: CompletedProcess = run(config)

    let output: [str] = __builtin_array_create_str(2, "")
    __builtin_array_set_str(output, 0, __builtin_int_to_string(result.returncode))
    __builtin_array_set_str(output, 1, result.stdout)
    return output

}
// Run command and check for errors (Python subprocess.check_output)
fn check_output(command: str, args: [str]): str {
    let config: ProcessConfig = process_config(command)
    config.args = args
    let result: CompletedProcess = run(config)

    if (!result.success) {
        // Would throw CalledProcessError in Python
        return "ERROR:" + result.stderr

    }
    return result.stdout

}
// Run command and raise on error (Python subprocess.check_call)
fn check_call(command: str, args: [str]): bool {
    let config: ProcessConfig = process_config(command)
    config.args = args
    let result: CompletedProcess = run(config)

    if (!result.success) {
        return false

    }
    return true

}
// Simple command execution
fn call(command: str): int64 {
    let config: ProcessConfig = process_config(command)
    let result: CompletedProcess = run(config)
    return result.returncode

}
// ============================================
// PROCESS MANAGEMENT
// ============================================

// Wait for process to complete
fn wait(handle: ProcessHandle, timeout_ms: int64): int64 {
    if (!handle.is_running) {
        return handle.exit_code

    }
    let start: int64 = __builtin_time_now_ms()

    while (handle.is_running) {
        let elapsed: int64 = __builtin_time_now_ms() - start
        if (timeout_ms > 0 && elapsed >= timeout_ms) {
            // Timeout - kill process
            kill(handle)
            return -1

        }
        // Poll process status
        let status: int64 = __builtin_subprocess_poll(handle.pid)
        if (status >= 0) {
            handle.is_running = false
            handle.exit_code = status
            return status

        }
        // Sleep briefly to avoid busy wait
        __builtin_sleep_ms(10)

    }
    return handle.exit_code

}
// Poll process (check if still running, return exit code if done)
pub fn poll(handle: ProcessHandle): int64 {
    if (!handle.is_running) {
        return handle.exit_code

    }
    let status: int64 = __builtin_subprocess_poll(handle.pid)

    if (status >= 0) {
        handle.is_running = false
        handle.exit_code = status

    }
    return status

}
// Terminate process (SIGTERM equivalent)
fn terminate(handle: ProcessHandle): bool {
    if (!handle.is_running) {
        return true

    }
    let result: bool = __builtin_subprocess_terminate(handle.pid)
    if (result) {
        handle.is_running = false
        handle.exit_code = -15  // SIGTERM

    }
    return result

}
// Kill process (SIGKILL equivalent)
fn kill(handle: ProcessHandle): bool {
    if (!handle.is_running) {
        return true

    }
    let result: bool = __builtin_subprocess_kill(handle.pid)
    if (result) {
        handle.is_running = false
        handle.exit_code = -9  // SIGKILL

    }
    return result

}
// Send signal to process
fn send_signal(handle: ProcessHandle, signal: int): bool {
    if (!handle.is_running) {
        return false

    }
    return __builtin_subprocess_signal(handle.pid, signal)

}
// ============================================
// PIPE OPERATIONS
// ============================================

// Create a pipe
fn create_pipe(): PipeHandle {
    let pipe: PipeHandle
    let fds: [int64] = __builtin_pipe_create()
    pipe.read_fd = __builtin_array_get(fds, 0)
    pipe.write_fd = __builtin_array_get(fds, 1)
    pipe.is_open = true
    return pipe

}
// Read from pipe
fn pipe_read(pipe: PipeHandle, size: int): str {
    if (!pipe.is_open) {
        return ""
    }
    return __builtin_pipe_read(pipe.read_fd, size)

}
// Write to pipe
fn pipe_write(pipe: PipeHandle, data: str): int {
    if (!pipe.is_open) {
        return -1
    }
    return __builtin_pipe_write(pipe.write_fd, data)

}
// Close pipe
fn pipe_close(pipe: PipeHandle): void {
    if (pipe.is_open) {
        __builtin_pipe_close(pipe.read_fd)
        __builtin_pipe_close(pipe.write_fd)
        pipe.is_open = false

    }
}
// Close read end of pipe
fn pipe_close_read(pipe: PipeHandle): void {
    if (pipe.is_open) {
        __builtin_pipe_close(pipe.read_fd)

    }
}
// Close write end of pipe
fn pipe_close_write(pipe: PipeHandle): void {
    if (pipe.is_open) {
        __builtin_pipe_close(pipe.write_fd)

    }
}
// ============================================
// COMMUNICATE (stdin/stdout/stderr)
// ============================================

// Communicate with process (send stdin, get stdout/stderr)
fn communicate(handle: ProcessHandle, input: str): [str] {
    let result: [str] = __builtin_array_create_str(2, "")

    if (__builtin_string_length(input) > 0 && handle.stdin_pipe > 0) {
        __builtin_pipe_write(handle.stdin_pipe, input)
        __builtin_pipe_close(handle.stdin_pipe)

    }
    // Read stdout
    let stdout_data: str = ""
    if (handle.stdout_pipe > 0) {
        stdout_data = __builtin_pipe_read_all(handle.stdout_pipe)

    }
    // Read stderr
    let stderr_data: str = ""
    if (handle.stderr_pipe > 0) {
        stderr_data = __builtin_pipe_read_all(handle.stderr_pipe)

    }
    __builtin_array_set_str(result, 0, stdout_data)
    __builtin_array_set_str(result, 1, stderr_data)

    return result

}
// ============================================
// POPEN-STYLE INTERFACE
// ============================================

// Open process with pipes (like Python Popen)
fn popen(command: str, mode: str): ProcessHandle {
    let handle: ProcessHandle
    handle.command = command
    handle.is_running = true
    handle.exit_code = 0
    handle.timeout_ms = 0  // No timeout

    // Parse mode
    let redirect_stdin: bool = false
    let redirect_stdout: bool = false
    let redirect_stderr: bool = false

    let i: int = 0
    let mode_len: int = __builtin_string_length(mode)
    while (i < mode_len) {
        let c: str = __builtin_string_substring(mode, i, i + 1)
        if (c == "r") {
            redirect_stdout = true
        }
        elif (c == "w") {
            redirect_stdin = true
        }
        elif (c == "e") {
            redirect_stderr = true
        }
        i = i + 1

    }
    // Create process with pipes via runtime
    let proc_data: [int64] = __builtin_subprocess_popen(command, redirect_stdin, redirect_stdout, redirect_stderr)

    handle.pid = __builtin_array_get(proc_data, 0)
    handle.stdin_pipe = __builtin_array_get(proc_data, 1)
    handle.stdout_pipe = __builtin_array_get(proc_data, 2)
    handle.stderr_pipe = __builtin_array_get(proc_data, 3)

    if (handle.pid <= 0) {
        handle.is_running = false
        handle.exit_code = -1

    }
    handle.start_time = __builtin_time_now_ms()
    return handle

}
// Read line from process stdout
fn readline(handle: ProcessHandle): str {
    if (handle.stdout_pipe <= 0) {
        return ""
    }
    return __builtin_pipe_readline(handle.stdout_pipe)

}
// Read all from process stdout
fn read_all(handle: ProcessHandle): str {
    if (handle.stdout_pipe <= 0) {
        return ""
    }
    return __builtin_pipe_read_all(handle.stdout_pipe)

}
// Write to process stdin
fn write(handle: ProcessHandle, data: str): int {
    if (handle.stdin_pipe <= 0) {
        return -1
    }
    return __builtin_pipe_write(handle.stdin_pipe, data)

}
// ============================================
// PROCESS INFORMATION
// ============================================

// Get process ID
fn getpid(handle: ProcessHandle): int64 {
    return handle.pid

}
// Check if process is running
pub fn is_running(handle: ProcessHandle): bool {
    if (!handle.is_running) {
        return false

    }
    let status: int64 = __builtin_subprocess_poll(handle.pid)

    if (status >= 0) {
        handle.is_running = false
        handle.exit_code = status
        return false

    }
    return true

}
// Get exit code
fn exit_code(handle: ProcessHandle): int64 {
    if (handle.is_running) {
        return -1
    }
    return handle.exit_code

}
// Get current process ID
fn current_pid(): int64 {
    return __builtin_process_getpid()

}
// Get parent process ID
fn parent_pid(): int64 {
    return __builtin_process_getppid()

}
// ============================================
// ENVIRONMENT UTILITIES
// ============================================

// Get environment variable
fn get_env(name: str): str {
    return __builtin_env_get(name)

}
// Set environment variable
fn set_env(name: str, value: str): void {
    __builtin_env_set(name, value)

}
// Delete environment variable
fn unset_env(name: str): void {
    __builtin_env_unset(name)

}
// Get all environment variables
fn get_env_all(): [str] {
    return __builtin_env_get_all()

}
// ============================================
// SHELL UTILITIES
// ============================================

// Quote argument for shell
pub fn quote(arg: str): str {
    // If argument contains no special characters, no quoting needed
    let needs_quote: bool = false
    let i: int = 0
    let len: int = __builtin_string_length(arg)

    while (i < len) {
        let c: str = __builtin_string_substring(arg, i, i + 1)
        if (c == " " || c == "\t" || c == "\n" || c == "'" || c == "\"" || c == "\\" || c == "|") {
            needs_quote = true
            i = len  // break
        }
        i = i + 1

    }
    if (!needs_quote) {
        return arg

    }
    // Quote with single quotes and escape existing single quotes
    let result: str = "'"
    let j: int = 0
    while (j < len) {
        let c: str = __builtin_string_substring(arg, j, j + 1)
        if (c == "'") {
            result = result + "'\"'\"'"
        }
        else {
            result = result + c
        }
        j = j + 1

    }
    result = result + "'"
    return result

}
// Quote for Windows cmd
fn quote_windows(arg: str): str {
    let needs_quote: bool = __builtin_string_find(arg, " ") >= 0 || __builtin_string_find(arg, "\t") >= 0

    if (!needs_quote) {
        return arg

    }
    // Escape existing quotes
    let escaped: str = __builtin_string_replace(arg, "\"", "\\\"")
    return "\"" + escaped + "\""

}
// ============================================
// SYSTEM UTILITIES
// ============================================

// Execute shell command and return exit code
fn system(command: str): int64 {
    let config: ProcessConfig = process_config(command)
    let result: CompletedProcess = run(config)
    return result.returncode

}
// Execute command in background (detached)
fn spawn_detached(command: str): int64 {
    return __builtin_subprocess_spawn_detached(command)

}
// Sleep for milliseconds
pub fn sleep_ms(ms: int64): void {
    __builtin_sleep_ms(ms)

}
// Sleep for seconds
pub fn sleep(seconds: float): void {
    __builtin_sleep_ms(__builtin_float_to_int(seconds * 1000.0))
}
