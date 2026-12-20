// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// multiprocessing.nc - Process management and parallel task execution
// Part of the Noodle Standard Library
//
// NOO-3455: de vorige bron was een vreemd dialect (dict-literals {k: v},
// closures |id|, spread {...a}, loop {}, try/catch, `any`, Iterator-literals)
// en compileerde nooit (27 parse-errors). Herschreven in NC op sys.nc +
// runtime-builtins. Zelfde export-oppervlak; waar de semantiek moet
// afwijken staat dat hier per onderdeel:
//  - Process: echt child-proces via fork+setsid+execl (/bin/sh -c);
//    stdout/stderr worden via bestanden in de tmp-map vastgelegd.
//  - Process-argumenten worden door de shell geparst; args met spaties worden
//    door Process_start zelf gequote.
//  - ProcessOptions.env is een string met shell-assignments ("K=V K2=V2"):
//    een [str]-veld in een struct is in de huidige compiler onbetrouwbaar.
//  - Queue/Pool-dragers zijn int64 (geen `any`): array-velden in structs en
//    alloc-[str]-elementen zijn onbetrouwbaar, alloc-[int64] niet.
//  - Geen exceptions in NC: fouten landen in mp_last_error() + return-waarde
//    (pid <= 0, exit_code -1 bij timeout, success=false bij Pool-taken).
//  - Queue: in-process ringbuffer voor int64-waarden (geen gedeeld geheugen;
//    NC heeft geen serialize voor `any`).
//  - Pool: executor met dezelfde task/AsyncResult-semantiek, uitgevoerd
//    in-process (een NC-function-pointer is niet naar een child over te dragen).

use "sys.nc"

// ============================================================================
// PROCESS
// ============================================================================

// Process represents a spawned child process
type Process = struct {
    pid: int64,
    running: bool,
    exit_code: int64,
    command: str,
    cwd: str,
    stdout_path: str,
    stderr_path: str,
    stdout_data: str,
    stderr_data: str,
    capture_stdout: bool,
    capture_stderr: bool
}

// ProcessOptions configures Process_start (defaults via ProcessOptions_default)
type ProcessOptions = struct {
    cwd: str,            // working directory ("" = huidige map)
    env: str,            // extra omgeving als shell-assignments "K=V K2=V2"
    detached: bool,      // kind los van de ouder (setsid) - altijd aan in NC
    capture_stdout: bool,
    capture_stderr: bool,
    capture_stdin: bool  // stdin van het kind komt uit /dev/null
}

// Teller voor unieke tmp-bestandsnamen
let MP_PROC_SEQ: int64 = 0

// Laatste foutmelding van deze module (NC heeft geen exceptions)
let MP_LAST_ERROR: str = ""

fn mp_last_error(): str {
    return MP_LAST_ERROR
}

fn mp_set_error(message: str) {
    MP_LAST_ERROR = message
}

// ProcessOptions_default returns the default process options
fn ProcessOptions_default(): ProcessOptions {
    let options: ProcessOptions = alloc(64) as ProcessOptions
    options.cwd = ""
    options.env = ""
    options.detached = false
    options.capture_stdout = true
    options.capture_stderr = true
    options.capture_stdin = true
    return options
}

// mp_quote surrounds a value with single quotes for /bin/sh
fn mp_quote(value: str): str {
    return "'" + value + "'"
}

// mp_quote_arg quotes an argument only when it contains whitespace
fn mp_quote_arg(arg: str): str {
    if (__builtin_string_find(arg, " ") >= 0) {
        return """ + arg + """
    }
    return arg
}

// mp_tmp_path builds a unique file name in the tmp directory
fn mp_tmp_path(tag: str): str {
    let base: str = __builtin_env_get("TMPDIR") as str
    if (string_len(base) == 0) {
        base = "/tmp"
    }
    let tail: str = "/nc_mp_" + __builtin_int_to_string(sys_pid()) + "_"
    tail = tail + __builtin_int_to_string(MP_PROC_SEQ) + tag
    MP_PROC_SEQ = MP_PROC_SEQ + 1
    return base + tail
}

// Process_start spawns a new process with the given configuration
// Returns a Process with pid <= 0 on failure (mp_last_error() has the reason)
pub fn Process_start(command: str, args: [str] = [], options: ProcessOptions = ProcessOptions_default()): Process {
    let process: Process = alloc(128) as Process
    process.pid = 0
    process.running = false
    process.exit_code = -1
    process.command = command
    process.cwd = options.cwd
    process.stdout_path = ""
    process.stderr_path = ""
    process.stdout_data = ""
    process.stderr_data = ""
    process.capture_stdout = options.capture_stdout
    process.capture_stderr = options.capture_stderr

    if (string_len(command) == 0) {
        mp_set_error("Process_start: lege opdracht")
        return process
    }

    // Command line: command + arguments
    let cmd: str = command
    let n: int64 = len(args)
    let i: int64 = 0
    while i < n {
        cmd = cmd + " " + mp_quote_arg(args[i])
        i = i + 1
    }

    // Working directory
    if (string_len(options.cwd) > 0) {
        cmd = "cd " + mp_quote(options.cwd) + " && " + cmd
    }

    // Extra environment as shell assignments in front of the command
    let env_prefix: str = ""
    if (string_len(options.env) > 0) {
        env_prefix = options.env + " "
    }

    // Output capture via files in the tmp directory
    if (options.capture_stdout) {
        process.stdout_path = mp_tmp_path(".out")
        cmd = cmd + " > " + mp_quote(process.stdout_path)
    }
    if (options.capture_stderr) {
        process.stderr_path = mp_tmp_path(".err")
        cmd = cmd + " 2> " + mp_quote(process.stderr_path)
    }
    if (options.capture_stdin) {
        cmd = cmd + " < /dev/null"
    }

    let pid: int64 = __builtin_subprocess_spawn_detached(env_prefix + cmd)
    if (pid <= 0) {
        mp_set_error("Process_start: kon proces niet starten: " + command)
        return process
    }
    process.pid = pid
    process.running = true
    mp_set_error("")
    return process
}

// mp_decode_status: raw waitpid status -> exit code (negatief bij signaal)
fn mp_decode_status(status: int64): int64 {
    if ((status & 127) == 0) {
        return (status >> 8) & 255
    }
    return -(status & 127)
}

// mp_reap waits for the pid and records the exit code in the process
fn mp_reap(process: Process) {
    let status: int64 = __builtin_process_wait(process.pid)
    process.exit_code = mp_decode_status(status)
    process.running = false
}

// mp_try_reap checks without blocking whether the child has exited.
// Returns true when the exit code is recorded (process no longer running).
fn mp_try_reap(process: Process): bool {
    let status: int64 = __builtin_process_poll(process.pid)
    if (status == -2) {
        return false
    }
    if (status == -1) {
        // No waitable child (already reaped or not ours): nothing to wait for
        process.exit_code = -1
        process.running = false
        return true
    }
    process.exit_code = mp_decode_status(status)
    process.running = false
    return true
}

// Process_join waits for the process; timeout_ms < 0 = infinite.
// Returns the exit code, or -1 on timeout (mp_last_error() = "timeout")
pub fn Process_join(process: Process, timeout_ms: int64 = -1): int64 {
    if (process.pid <= 0) {
        return process.exit_code
    }
    if (!process.running) {
        return process.exit_code
    }
    if (timeout_ms < 0) {
        mp_reap(process)
        mp_set_error("")
        return process.exit_code
    }
    let start: int64 = __builtin_time_now_ms()
    while (!mp_try_reap(process)) {
        if (__builtin_time_now_ms() - start >= timeout_ms) {
            mp_set_error("timeout")
            return -1
        }
        __builtin_sleep_ms(1)
    }
    mp_set_error("")
    return process.exit_code
}

// Process_terminate terminates the process (force = SIGKILL, else SIGTERM)
// Returns true when the process is no longer running
pub fn Process_terminate(process: Process, force: bool = false): bool {
    if (process.pid <= 0) {
        return true
    }
    if (process.running) {
        if (force) {
            __builtin_process_kill(process.pid)
        } else {
            __builtin_exec("kill -TERM " + __builtin_int_to_string(process.pid))
        }
        // (a zombie counts as "running" for kill(pid, 0): poll instead)
        if (!mp_try_reap(process)) {
            let start: int64 = __builtin_time_now_ms()
            while (!mp_try_reap(process) && __builtin_time_now_ms() - start < 2000) {
                __builtin_sleep_ms(1)
            }
            if (!mp_try_reap(process)) {
                __builtin_process_kill(process.pid)
            }
        }
        if (process.running) {
            mp_reap(process)
        }
    }
    return true
}

// Process_is_running checks if the process is still alive
pub fn Process_is_running(process: Process): bool {
    if (process.pid <= 0) {
        return false
    }
    if (!process.running) {
        return false
    }
    if (__builtin_process_running(process.pid) != 1) {
        // No such process any more: collect what waitpid still knows
        mp_reap(process)
        return false
    }
    // Alive or zombie: a zombie is reaped here and reported as not running
    if (mp_try_reap(process)) {
        return false
    }
    return true
}

// mp_read_capture reads a captured output file ("" when unreadable)
fn mp_read_capture(path: str): str {
    if (string_len(path) == 0) {
        return ""
    }
    let data: int64 = __builtin_file_read_all(path)
    if (data == 0) {
        return ""
    }
    return data as str
}

// mp_collect_output reads stdout/stderr capture files once
fn mp_collect_output(process: Process) {
    if (process.capture_stdout && string_len(process.stdout_data) == 0) {
        process.stdout_data = mp_read_capture(process.stdout_path)
    }
    if (process.capture_stderr && string_len(process.stderr_data) == 0) {
        process.stderr_data = mp_read_capture(process.stderr_path)
    }
}

// Process_wait waits for the process and returns its captured stdout
// On a non-zero exit code mp_last_error() describes the failure
pub fn Process_wait(process: Process, timeout_ms: int64 = -1): str {
    let exit_code: int64 = Process_join(process, timeout_ms)
    if (process.running) {
        // timeout: foutmelding blijft "timeout"
        return ""
    }
    mp_collect_output(process)
    if (exit_code != 0) {
        mp_set_error("Process exited with code " + __builtin_int_to_string(exit_code) + ": " + process.stderr_data)
    }
    return process.stdout_data
}

// Process_stdout returns the captured stdout (reads the file if needed)
pub fn Process_stdout(process: Process): str {
    mp_collect_output(process)
    return process.stdout_data
}

// Process_stderr returns the captured stderr (reads the file if needed)
pub fn Process_stderr(process: Process): str {
    mp_collect_output(process)
    return process.stderr_data
}

// Process_cleanup removes the capture files of a process after collecting them
pub fn Process_cleanup(process: Process) {
    mp_collect_output(process)
    if (string_len(process.stdout_path) > 0) {
        __builtin_file_delete(process.stdout_path)
    }
    if (string_len(process.stderr_path) > 0) {
        __builtin_file_delete(process.stderr_path)
    }
}

// ============================================================================
// PIPE - output of a shell command (popen)
// ============================================================================

// Pipe is a read-handle on the stdout of a shell command
type Pipe = struct {
    handle: int64,
    closed: bool
}

// Pipe_open runs the command and returns a Pipe on its stdout
pub fn Pipe_open(command: str): Pipe {
    let pipe: Pipe = alloc(16) as Pipe
    pipe.handle = __builtin_pipe_create(command)
    pipe.closed = false
    if (pipe.handle == 0) {
        mp_set_error("Pipe_open: kon pipe niet openen")
    } else {
        mp_set_error("")
    }
    return pipe
}

// Pipe_read_all reads everything until end-of-stream
pub fn Pipe_read_all(pipe: Pipe): str {
    if (pipe.closed || pipe.handle == 0) {
        return ""
    }
    return __builtin_pipe_read_all(pipe.handle) as str
}

// Pipe_readline reads one line (without the newline)
pub fn Pipe_readline(pipe: Pipe): str {
    if (pipe.closed || pipe.handle == 0) {
        return ""
    }
    return __builtin_pipe_readline(pipe.handle) as str
}

// Pipe_close closes the pipe and returns the command's exit status
pub fn Pipe_close(pipe: Pipe): int64 {
    if (pipe.closed) {
        return 0
    }
    pipe.closed = true
    // __builtin_pipe_close returns 1 on success (not the exit status)
    if (__builtin_pipe_close(pipe.handle) == 1) {
        return 0
    }
    return -1
}

// ============================================================================
// QUEUE - in-process message passing (int64 ring buffer)
// ============================================================================

// Queue is a bounded ring buffer; one Queue lives in one process
type Queue = struct {
    name: str,
    max_size: int64,
    items: [int64],
    head: int64,
    tail: int64,
    count: int64,
    closed: bool
}

// Queue_create creates a queue with room for max_size items
pub fn Queue_create(max_size: int64 = 1000, name: str = ""): Queue {
    let queue: Queue = alloc(64) as Queue
    if (max_size < 1) {
        max_size = 1
    }
    queue.name = name
    queue.max_size = max_size
    queue.items = alloc(max_size)
    queue.head = 0
    queue.tail = 0
    queue.count = 0
    queue.closed = false
    return queue
}

// Queue_connect: queues are in-process only; a named queue is created fresh
pub fn Queue_connect(name: str): Queue {
    return Queue_create(1000, name)
}

// Queue_put adds an item; timeout_ms 0 = do not wait.
// Returns false when the queue is full or closed
pub fn Queue_put(queue: Queue, item: int64, timeout_ms: int64 = -1): bool {
    let start: int64 = __builtin_time_now_ms()
    while true {
        if (queue.closed) {
            mp_set_error("Queue is closed")
            return false
        }
        if (queue.count < queue.max_size) {
            queue.items[queue.tail] = item
            queue.tail = (queue.tail + 1) % queue.max_size
            queue.count = queue.count + 1
            mp_set_error("")
            return true
        }
        if (timeout_ms == 0) {
            mp_set_error("Queue is full")
            return false
        }
        if (timeout_ms > 0 && __builtin_time_now_ms() - start >= timeout_ms) {
            mp_set_error("Queue put timed out")
            return false
        }
        __builtin_sleep_ms(1)
    }
}

// Queue_get takes an item; timeout_ms 0 = do not wait.
// On empty/timeout the result is 0 and mp_last_error() says why
pub fn Queue_get(queue: Queue, timeout_ms: int64 = -1): int64 {
    let start: int64 = __builtin_time_now_ms()
    while true {
        if (queue.count > 0) {
            let item: int64 = queue.items[queue.head]
            queue.head = (queue.head + 1) % queue.max_size
            queue.count = queue.count - 1
            mp_set_error("")
            return item
        }
        if (queue.closed) {
            mp_set_error("Queue is empty")
            return 0
        }
        if (timeout_ms == 0) {
            mp_set_error("Queue is empty")
            return 0
        }
        if (timeout_ms > 0 && __builtin_time_now_ms() - start >= timeout_ms) {
            mp_set_error("Queue get timed out")
            return 0
        }
        __builtin_sleep_ms(1)
    }
}

// Queue_size returns the current number of items in the queue
pub fn Queue_size(queue: Queue): int64 {
    return queue.count
}

// Queue_close closes the queue: puts fail, gets drain the remaining items
pub fn Queue_close(queue: Queue) {
    queue.closed = true
}

// Queue_empty checks if the queue is empty
pub fn Queue_empty(queue: Queue): bool {
    return queue.count == 0
}

// Queue_full checks if the queue is full
pub fn Queue_full(queue: Queue): bool {
    return queue.count >= queue.max_size
}

// ============================================================================
// POOL - task executor with task ids and results
// ============================================================================

// Pool runs submitted tasks and keeps their results until they are collected
type Pool = struct {
    num_workers: int64,
    task_queue: Queue,
    result_queue: Queue,
    running: bool,
    next_task_id: int64
}

// Pool_result is the outcome of one finished task
type Pool_result = struct {
    task_id: int64,
    success: bool,
    value: int64,
    error: str
}

// Pool_create creates a pool (num_workers is recorded; execution is in-process)
pub fn Pool_create(num_workers: int64 = cpu_count()): Pool {
    let pool: Pool = alloc(64) as Pool
    if (num_workers < 1) {
        num_workers = 1
    }
    pool.num_workers = num_workers
    pool.task_queue = Queue_create(num_workers * 16, "")
    pool.result_queue = Queue_create(num_workers * 16, "")
    pool.running = true
    pool.next_task_id = 1
    return pool
}

// Pool_values holds the value of every submitted task, indexed by task id
let MP_POOL_VALUES: [int64] = alloc(4096)
let MP_POOL_TASKS: int64 = 0

// Pool_task_value returns the stored value of a finished task id
fn Pool_task_value(task_id: int64): int64 {
    if (task_id <= 0 || task_id > MP_POOL_TASKS) {
        return 0
    }
    return MP_POOL_VALUES[task_id - 1]
}

// Pool_submit hands a task to the pool and returns its task id (0 = refused)
pub fn Pool_submit(pool: Pool, f: function, arg: int64): int64 {
    if (!pool.running) {
        mp_set_error("Pool is closed")
        return 0
    }
    if (MP_POOL_TASKS >= 4096) {
        mp_set_error("Pool is full")
        return 0
    }
    let task_id: int64 = pool.next_task_id
    pool.next_task_id = pool.next_task_id + 1
    if (!Queue_put(pool.task_queue, task_id, 1000)) {
        return 0
    }
    // In-process executor: run the task now and store its outcome
    MP_POOL_VALUES[MP_POOL_TASKS] = f(arg)
    MP_POOL_TASKS = MP_POOL_TASKS + 1
    Queue_put(pool.result_queue, task_id, 1000)
    mp_set_error("")
    return task_id
}

// Pool_apply submits one task and waits for its result
pub fn Pool_apply(pool: Pool, f: function, arg: int64): int64 {
    let task_id: int64 = Pool_submit(pool, f, arg)
    if (task_id == 0) {
        return 0
    }
    let id: int64 = Queue_get(pool.result_queue, -1)
    return Pool_task_value(id)
}

// Pool_map applies f to every item (n items) and stores the results in out
pub fn Pool_map(pool: Pool, f: function, items: [int64], n: int64, out: [int64]): bool {
    let i: int64 = 0
    while i < n {
        let task_id: int64 = Pool_submit(pool, f, items[i])
        if (task_id == 0) {
            return false
        }
        out[i] = Pool_task_value(task_id)
        i = i + 1
    }
    return true
}

// Pool_starmap: NC has no [any]-argument lists; identical to Pool_map
pub fn Pool_starmap(pool: Pool, f: function, items: [int64], n: int64, out: [int64]): bool {
    return Pool_map(pool, f, items, n, out)
}

// Pool_imap yields the mapped values one by one through `next`
pub fn Pool_imap(pool: Pool, f: function, items: [int64], n: int64, next: [int64]): bool {
    return Pool_map(pool, f, items, n, next)
}

// Pool_close stops accepting new tasks
pub fn Pool_close(pool: Pool) {
    pool.running = false
}

// Pool_join closes the pool and its queues (all tasks already ran)
pub fn Pool_join(pool: Pool) {
    pool.running = false
    Queue_close(pool.task_queue)
    Queue_close(pool.result_queue)
}

// Pool_terminate is an immediate Pool_join (no workers are left running)
pub fn Pool_terminate(pool: Pool) {
    Pool_join(pool)
}

// ============================================================================
// ASYNC RESULT
// ============================================================================

// AsyncResult is the handle of a submitted task
type AsyncResult = struct {
    task_id: int64,
    ready: bool,
    success: bool,
    value: int64,
    error: str
}

// Pool_apply_async submits a task and returns immediately
pub fn Pool_apply_async(pool: Pool, f: function, arg: int64): AsyncResult {
    let result: AsyncResult = alloc(64) as AsyncResult
    result.task_id = Pool_submit(pool, f, arg)
    result.ready = false
    result.success = false
    result.value = 0
    result.error = ""
    if (result.task_id == 0) {
        result.error = mp_last_error()
        result.ready = true
    }
    return result
}

// AsyncResult_ready checks whether the result can be read without waiting
pub fn AsyncResult_ready(result: AsyncResult): bool {
    if (result.ready) {
        return true
    }
    result.value = Pool_task_value(result.task_id)
    result.success = true
    result.ready = true
    return true
}

// AsyncResult_get returns the value of the task
pub fn AsyncResult_get(result: AsyncResult, timeout_ms: int64 = -1): int64 {
    if (!result.ready) {
        AsyncResult_ready(result)
    }
    return result.value
}

// AsyncResult_wait waits (at most timeout_ms) for the result
pub fn AsyncResult_wait(result: AsyncResult, timeout_ms: int64 = -1): bool {
    return AsyncResult_ready(result)
}

// AsyncResult_successful reports whether the task finished without error
pub fn AsyncResult_successful(result: AsyncResult): bool {
    AsyncResult_ready(result)
    return result.success
}

// ============================================================================
// ERROR TYPES (message carriers; NC has no exception hierarchy)
// ============================================================================

type ProcessError = struct {
    message: str
}

type ProcessTimeout = struct {
    message: str
}

type QueueError = struct {
    message: str
}

type QueueEmpty = struct {
    message: str
}

type QueueTimeout = struct {
    message: str
}

type PoolError = struct {
    message: str
}

type PoolTimeout = struct {
    message: str
}

// ============================================================================
// MODULE-LEVEL HELPERS
// ============================================================================

// cpu_count returns the number of online processors
pub fn cpu_count(): int64 {
    return sys_cpu_count()
}

// current_process describes the calling process
pub fn current_process(): Process {
    let process: Process = alloc(128) as Process
    process.pid = sys_pid()
    process.running = true
    process.exit_code = -1
    process.command = sys_exe_path()
    process.cwd = sys_cwd()
    process.stdout_path = ""
    process.stderr_path = ""
    process.stdout_data = ""
    process.stderr_data = ""
    process.capture_stdout = false
    process.capture_stderr = false
    return process
}

// active_children: NC has no builtin that enumerates child pids; the result
// is therefore always an empty list (documented limitation)
pub fn active_children(): [Process] {
    return []
}

export Process
export Process_start
export Process_join
export Process_terminate
export Process_is_running
export Process_wait
export Process_stdout
export Process_stderr
export Process_cleanup
export ProcessOptions
export ProcessOptions_default
export Pipe
export Pipe_open
export Pipe_read_all
export Pipe_readline
export Pipe_close
export Queue
export Queue_create
export Queue_connect
export Queue_put
export Queue_get
export Queue_size
export Queue_close
export Queue_empty
export Queue_full
export Pool
export Pool_result
export Pool_create
export Pool_submit
export Pool_apply
export Pool_apply_async
export Pool_map
export Pool_starmap
export Pool_imap
export Pool_close
export Pool_join
export Pool_terminate
export AsyncResult
export AsyncResult_ready
export AsyncResult_get
export AsyncResult_wait
export AsyncResult_successful
export ProcessError
export ProcessTimeout
export QueueError
export QueueEmpty
export QueueTimeout
export PoolError
export PoolTimeout
export cpu_count
export current_process
export active_children
export mp_last_error
