// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// multiprocessing.nc - Process management and parallel execution
// Part of the Noodle Standard Library

// ============================================================================
// PROCESS STRUCT
// ============================================================================

// Process represents a spawned subprocess
struct Process {
    pid: int,
    running: bool,
    exit_code: int,
    command: string,
    args: [string],
    env: {string: string},
    cwd: string,
    stdout_pipe: Pipe,
    stderr_pipe: Pipe,
    stdin_pipe: Pipe
}

// ============================================================================
// PROCESS MANAGEMENT FUNCTIONS
// ============================================================================

// Process_start spawns a new process with the given configuration
// Returns a Process struct on success, throws on failure
fn Process_start(command: string, args: [string] = [], options: ProcessOptions = ProcessOptions{}) -> Process {
    // Create pipes for stdin, stdout, stderr
    let stdin_pipe = Pipe.create();
    let stdout_pipe = Pipe.create();
    let stderr_pipe = Pipe.create();
    
    // Build environment (merge with current if specified)
    let env = options.env ? { ...env_get_all(), ...options.env } : env_get_all();
    
    // Spawn the process
    let pid = sys_spawn(
        command,
        args,
        {
            "env": env,
            "cwd": options.cwd ? options.cwd : fs_cwd(),
            "stdin": stdin_pipe.read_end,
            "stdout": stdout_pipe.write_end,
            "stderr": stderr_pipe.write_end,
            "detached": options.detached ? true : false
        }
    );
    
    if pid < 0 {
        throw ProcessError("Failed to start process: " + command);
    }
    
    return Process {
        pid: pid,
        running: true,
        exit_code: -1,
        command: command,
        args: args,
        env: env,
        cwd: options.cwd ? options.cwd : fs_cwd(),
        stdout_pipe: stdout_pipe,
        stderr_pipe: stderr_pipe,
        stdin_pipe: stdin_pipe
    };
}

// Process_join waits for the process to complete and returns the exit code
// timeout_ms: optional timeout in milliseconds (-1 for infinite wait)
fn Process_join(process: Process, timeout_ms: int = -1) -> int {
    if !process.running {
        return process.exit_code;
    }
    
    let result = sys_waitpid(process.pid, timeout_ms);
    
    if result.timed_out {
        throw ProcessTimeout("Process " + str(process.pid) + " did not complete within timeout");
    }
    
    process.running = false;
    process.exit_code = result.exit_code;
    return process.exit_code;
}

// Process_terminate forcefully terminates the process
// force: if true, sends SIGKILL; otherwise sends SIGTERM
fn Process_terminate(process: Process, force: bool = false) -> bool {
    if !process.running {
        return true;
    }
    
    let signal = force ? 9 : 15; // SIGKILL : SIGTERM
    let result = sys_kill(process.pid, signal);
    
    if result == 0 {
        process.running = false;
        process.exit_code = force ? -9 : -15;
        return true;
    }
    
    return false;
}

// Process_is_running checks if the process is still running
fn Process_is_running(process: Process) -> bool {
    if !process.running {
        return false;
    }
    
    // Check if process still exists
    let result = sys_waitpid(process.pid, 0); // Non-blocking check
    if result.completed {
        process.running = false;
        process.exit_code = result.exit_code;
        return false;
    }
    
    return true;
}

// Process_wait waits for process and returns stdout as string
fn Process_wait(process: Process, timeout_ms: int = -1) -> string {
    let exit_code = Process_join(process, timeout_ms);
    let output = process.stdout_pipe.read_all();
    
    if exit_code != 0 {
        let stderr = process.stderr_pipe.read_all();
        throw ProcessError("Process exited with code " + str(exit_code) + ": " + stderr);
    }
    
    return output;
}

// ============================================================================
// PROCESS OPTIONS
// ============================================================================

struct ProcessOptions {
    cwd: string,           // Working directory
    env: {string: string}, // Environment variables
    detached: bool,        // Run detached from parent
    capture_stdout: bool,  // Capture stdout (default: true)
    capture_stderr: bool,  // Capture stderr (default: true)
    capture_stdin: bool    // Provide stdin pipe (default: true)
}

// Default process options
fn ProcessOptions_default() -> ProcessOptions {
    return ProcessOptions {
        cwd: "",
        env: {},
        detached: false,
        capture_stdout: true,
        capture_stderr: true,
        capture_stdin: true
    };
}

// ============================================================================
// QUEUE - Inter-Process Communication
// ============================================================================

// Queue provides thread-safe and process-safe message passing
struct Queue {
    id: string,
    max_size: int,
    _shm_handle: int,
    _lock: Mutex
}

// Queue_create creates a new inter-process queue
// max_size: maximum number of items in queue (default: 1000)
// name: optional name for named queue (accessible across processes)
fn Queue_create(max_size: int = 1000, name: string = "") -> Queue {
    let id = name ? name : "queue_" + str(uuid_generate());
    let shm_handle = shm_create(id, max_size * 4096); // Allocate shared memory
    
    if shm_handle < 0 {
        throw QueueError("Failed to create shared memory for queue");
    }
    
    let lock = Mutex_create("mutex_" + id);
    
    // Initialize queue header in shared memory
    shm_write(shm_handle, 0, {
        head: 0,
        tail: 0,
        count: 0,
        max_size: max_size
    });
    
    return Queue {
        id: id,
        max_size: max_size,
        _shm_handle: shm_handle,
        _lock: lock
    };
}

// Queue_connect connects to an existing named queue
fn Queue_connect(name: string) -> Queue {
    let shm_handle = shm_open(name);
    
    if shm_handle < 0 {
        throw QueueError("Queue not found: " + name);
    }
    
    let lock = Mutex_connect("mutex_" + name);
    let header = shm_read(shm_handle, 0);
    
    return Queue {
        id: name,
        max_size: header.max_size,
        _shm_handle: shm_handle,
        _lock: lock
    };
}

// Queue_put adds an item to the queue
// timeout_ms: -1 for infinite wait, 0 for non-blocking
// Returns true if item was added, false if queue is full
fn Queue_put(queue: Queue, item: any, timeout_ms: int = -1) -> bool {
    let start_time = time_now_ms();
    
    loop {
        Mutex_lock(queue._lock);
        let header = shm_read(queue._shm_handle, 0);
        
        if header.count < header.max_size {
            // Write item at tail position
            let offset = 64 + (header.tail * 4096);
            shm_write(queue._shm_handle, offset, serialize(item));
            
            // Update header
            header.tail = (header.tail + 1) % header.max_size;
            header.count += 1;
            shm_write(queue._shm_handle, 0, header);
            
            Mutex_unlock(queue._lock);
            return true;
        }
        
        Mutex_unlock(queue._lock);
        
        if timeout_ms == 0 {
            return false;
        }
        
        if timeout_ms > 0 && (time_now_ms() - start_time) >= timeout_ms {
            return false;
        }
        
        time_sleep(1); // Sleep 1ms before retry
    }
}

// Queue_get retrieves an item from the queue
// timeout_ms: -1 for infinite wait, 0 for non-blocking
// Returns the item or throws QueueEmpty if empty
fn Queue_get(queue: Queue, timeout_ms: int = -1) -> any {
    let start_time = time_now_ms();
    
    loop {
        Mutex_lock(queue._lock);
        let header = shm_read(queue._shm_handle, 0);
        
        if header.count > 0 {
            // Read item at head position
            let offset = 64 + (header.head * 4096);
            let data = shm_read(queue._shm_handle, offset);
            
            // Update header
            header.head = (header.head + 1) % header.max_size;
            header.count -= 1;
            shm_write(queue._shm_handle, 0, header);
            
            Mutex_unlock(queue._lock);
            return deserialize(data);
        }
        
        Mutex_unlock(queue._lock);
        
        if timeout_ms == 0 {
            throw QueueEmpty("Queue is empty");
        }
        
        if timeout_ms > 0 && (time_now_ms() - start_time) >= timeout_ms {
            throw QueueTimeout("Queue get timed out");
        }
        
        time_sleep(1); // Sleep 1ms before retry
    }
}

// Queue_size returns the current number of items in the queue
fn Queue_size(queue: Queue) -> int {
    Mutex_lock(queue._lock);
    let header = shm_read(queue._shm_handle, 0);
    let count = header.count;
    Mutex_unlock(queue._lock);
    return count;
}

// Queue_close closes the queue and releases resources
fn Queue_close(queue: Queue) {
    Mutex_close(queue._lock);
    shm_close(queue._shm_handle);
}

// Queue_empty checks if the queue is empty
fn Queue_empty(queue: Queue) -> bool {
    return Queue_size(queue) == 0;
}

// Queue_full checks if the queue is full
fn Queue_full(queue: Queue) -> bool {
    return Queue_size(queue) >= queue.max_size;
}

// ============================================================================
// POOL - Parallel Execution
// ============================================================================

// Pool manages a group of worker processes for parallel task execution
struct Pool {
    num_workers: int,
    workers: [Process],
    task_queue: Queue,
    result_queue: Queue,
    running: bool
}

// Pool_task represents a unit of work for the pool
struct Pool_task {
    id: int,
    func: function,
    args: [any],
    kwargs: {string: any}
}

// Pool_result represents the result of a completed task
struct Pool_result {
    task_id: int,
    success: bool,
    value: any,
    error: string
}

// Pool_create creates a new worker pool
// num_workers: number of parallel workers (default: CPU count)
fn Pool_create(num_workers: int = cpu_count()) -> Pool {
    let task_queue = Queue_create(num_workers * 10, "");
    let result_queue = Queue_create(num_workers * 10, "");
    
    let workers = [];
    for i in range(num_workers) {
        // Each worker runs the pool worker loop
        let worker = Process_start("noodle", ["--pool-worker", task_queue.id, result_queue.id]);
        workers.push(worker);
    }
    
    return Pool {
        num_workers: num_workers,
        workers: workers,
        task_queue: task_queue,
        result_queue: result_queue,
        running: true
    };
}

// Pool_apply submits a single task and waits for the result
fn Pool_apply(pool: Pool, func: function, args: [any] = [], kwargs: {string: any} = {}) -> any {
    let task_id = random_int();
    
    let task = Pool_task {
        id: task_id,
        func: func,
        args: args,
        kwargs: kwargs
    };
    
    Queue_put(pool.task_queue, task);
    
    // Wait for result
    loop {
        let result = Queue_get(pool.result_queue);
        if result.task_id == task_id {
            if !result.success {
                throw PoolError(result.error);
            }
            return result.value;
        }
        // Put back result for other waiters
        Queue_put(pool.result_queue, result);
        time_sleep(1);
    }
}

// Pool_apply_async submits a task and returns immediately with an AsyncResult
fn Pool_apply_async(pool: Pool, func: function, args: [any] = [], kwargs: {string: any} = {}) -> AsyncResult {
    let task_id = random_int();
    
    let task = Pool_task {
        id: task_id,
        func: func,
        args: args,
        kwargs: kwargs
    };
    
    Queue_put(pool.task_queue, task);
    
    return AsyncResult {
        pool: pool,
        task_id: task_id,
        ready: false,
        value: null,
        error: null
    };
}

// Pool_map applies a function to all items in an iterable
fn Pool_map(pool: Pool, func: function, iterable: [any], chunk_size: int = 1) -> [any] {
    let tasks = [];
    let task_ids = [];
    
    // Submit all tasks
    for item in iterable {
        let task_id = random_int();
        task_ids.push(task_id);
        
        let task = Pool_task {
            id: task_id,
            func: func,
            args: [item],
            kwargs: {}
        };
        
        Queue_put(pool.task_queue, task);
    }
    
    // Collect all results
    let results = {};
    let remaining = task_ids;
    
    while remaining.length > 0 {
        let result = Queue_get(pool.result_queue);
        if task_ids.contains(result.task_id) {
            results[result.task_id] = result;
            remaining = remaining.filter(|id| id != result.task_id);
        } else {
            // Put back for other waiters
            Queue_put(pool.result_queue, result);
        }
    }
    
    // Return results in order
    return task_ids.map(|id| {
        let r = results[id];
        if !r.success {
            throw PoolError(r.error);
        }
        return r.value;
    });
}

// Pool_starmap like map but unpacks arguments from each item
fn Pool_starmap(pool: Pool, func: function, iterable: [[any]]) -> [any] {
    let tasks = [];
    let task_ids = [];
    
    for args in iterable {
        let task_id = random_int();
        task_ids.push(task_id);
        
        let task = Pool_task {
            id: task_id,
            func: func,
            args: args,
            kwargs: {}
        };
        
        Queue_put(pool.task_queue, task);
    }
    
    let results = {};
    let remaining = task_ids;
    
    while remaining.length > 0 {
        let result = Queue_get(pool.result_queue);
        if task_ids.contains(result.task_id) {
            results[result.task_id] = result;
            remaining = remaining.filter(|id| id != result.task_id);
        } else {
            Queue_put(pool.result_queue, result);
        }
    }
    
    return task_ids.map(|id| {
        let r = results[id];
        if !r.success {
            throw PoolError(r.error);
        }
        return r.value;
    });
}

// Pool_imap returns an iterator that yields results as they complete
fn Pool_imap(pool: Pool, func: function, iterable: [any]) -> Iterator {
    let task_ids = [];
    
    for item in iterable {
        let task_id = random_int();
        task_ids.push(task_id);
        
        let task = Pool_task {
            id: task_id,
            func: func,
            args: [item],
            kwargs: {}
        };
        
        Queue_put(pool.task_queue, task);
    }
    
    let results = {};
    let yielded_count = 0;
    
    return Iterator {
        next: fn() {
            while yielded_count < task_ids.length {
                // First check if we already have the next result
                if results.has(task_ids[yielded_count]) {
                    let r = results[task_ids[yielded_count]];
                    yielded_count += 1;
                    if !r.success {
                        throw PoolError(r.error);
                    }
                    return r.value;
                }
                
                // Wait for any result
                let result = Queue_get(pool.result_queue);
                if task_ids.contains(result.task_id) {
                    results[result.task_id] = result;
                }
            }
            throw StopIteration;
        }
    };
}

// Pool_close prevents new tasks from being submitted
fn Pool_close(pool: Pool) {
    pool.running = false;
}

// Pool_join waits for all workers to complete
fn Pool_join(pool: Pool) {
    // Send termination signals to workers
    for worker in pool.workers {
        Queue_put(pool.task_queue, Pool_task {
            id: -1,  // Sentinel value for termination
            func: null,
            args: [],
            kwargs: {}
        });
    }
    
    // Wait for all workers to exit
    for worker in pool.workers {
        Process_join(worker, 5000);
    }
    
    // Clean up queues
    Queue_close(pool.task_queue);
    Queue_close(pool.result_queue);
}

// Pool_terminate forcefully terminates all workers
fn Pool_terminate(pool: Pool) {
    pool.running = false;
    
    for worker in pool.workers {
        Process_terminate(worker, true);
    }
    
    Queue_close(pool.task_queue);
    Queue_close(pool.result_queue);
}

// ============================================================================
// ASYNC RESULT
// ============================================================================

struct AsyncResult {
    pool: Pool,
    task_id: int,
    ready: bool,
    value: any,
    error: string
}

// AsyncResult_ready checks if the result is available
fn AsyncResult_ready(result: AsyncResult) -> bool {
    if result.ready {
        return true;
    }
    
    // Non-blocking check
    let pool_result = Queue_get(result.pool.result_queue, 0);
    if pool_result && pool_result.task_id == result.task_id {
        result.ready = true;
        result.value = pool_result.value;
        result.error = pool_result.error;
        return true;
    }
    
    // Put back if it wasn't our result
    if pool_result {
        Queue_put(result.pool.result_queue, pool_result);
    }
    
    return false;
}

// AsyncResult_get waits for and returns the result
fn AsyncResult_get(result: AsyncResult, timeout_ms: int = -1) -> any {
    if result.ready {
        if result.error {
            throw PoolError(result.error);
        }
        return result.value;
    }
    
    let start_time = time_now_ms();
    
    loop {
        let pool_result = Queue_get(result.pool.result_queue, 0);
        
        if pool_result {
            if pool_result.task_id == result.task_id {
                result.ready = true;
                result.value = pool_result.value;
                result.error = pool_result.error;
                
                if result.error {
                    throw PoolError(result.error);
                }
                return result.value;
            } else {
                // Put back for other waiters
                Queue_put(result.pool.result_queue, pool_result);
            }
        }
        
        if timeout_ms > 0 && (time_now_ms() - start_time) >= timeout_ms {
            throw PoolTimeout("AsyncResult get timed out");
        }
        
        time_sleep(1);
    }
}

// AsyncResult_wait waits for the result without returning it
fn AsyncResult_wait(result: AsyncResult, timeout_ms: int = -1) -> bool {
    if result.ready {
        return true;
    }
    
    try {
        AsyncResult_get(result, timeout_ms);
        return true;
    } catch PoolTimeout {
        return false;
    }
}

// AsyncResult_successful checks if the task completed successfully
fn AsyncResult_successful(result: AsyncResult) -> bool {
    if !result.ready {
        AsyncResult_get(result);
    }
    return !result.error;
}

// ============================================================================
// ERRORS
// ============================================================================

struct ProcessError {
    message: string
}

struct ProcessTimeout {
    message: string
}

struct QueueError {
    message: string
}

struct QueueEmpty {
    message: string
}

struct QueueTimeout {
    message: string
}

struct PoolError {
    message: string
}

struct PoolTimeout {
    message: string
}

// ============================================================================
// UTILITY FUNCTIONS
// ============================================================================

// cpu_count returns the number of CPU cores
pub fn cpu_count() -> int {
    return sys_cpu_count();
}

// current_process returns the current process info
fn current_process() -> Process {
    return Process {
        pid: sys_getpid(),
        running: true,
        exit_code: -1,
        command: sys_get_exe_path(),
        args: sys_get_argv(),
        env: env_get_all(),
        cwd: fs_cwd(),
        stdout_pipe: null,
        stderr_pipe: null,
        stdin_pipe: null
    };
}

// active_children returns list of child processes
fn active_children() -> [Process] {
    let pids = sys_get_child_pids();
    return pids.map(|pid| Process {
        pid: pid,
        running: true,
        exit_code: -1,
        command: "",
        args: [],
        env: {},
        cwd: "",
        stdout_pipe: null,
        stderr_pipe: null,
        stdin_pipe: null
    });
}

// ============================================================================
// MODULE EXPORTS
// ============================================================================

export Process
export Process_start
export Process_join
export Process_terminate
export Process_is_running
export Process_wait
export ProcessOptions
export ProcessOptions_default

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
export Pool_task
export Pool_result
export Pool_create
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
