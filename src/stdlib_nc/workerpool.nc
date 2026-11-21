// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// workerpool.nc - Worker pool for NoodleCore
// Ported from workerpool.py 2026-03-11

// Worker pool type
type WorkerPool = struct {
    num_workers: int,
    task_queue: channel,
    result_queue: channel,
    workers: list,
    active: bool
}

// Task type
type Task = struct {
    id: int,
    fn: function,
    args: list,
    priority: int
}

// Create a new worker pool
pub fn new(num_workers: int) -> WorkerPool {
    let pool = WorkerPool {
        num_workers: num_workers,
        task_queue: channel.new(num_workers * 10),
        result_queue: channel.new(num_workers * 10),
        workers: [],
        active: false
    }
    return pool
}

// Worker function
fn worker_loop(pool: WorkerPool, worker_id: int) -> int {
    while pool.active {
        let task = pool.task_queue.recv()
        if task == none {
            break
        }
        
        try {
            let result = task.fn(task.args)
            pool.result_queue.send({
                "task_id": task.id,
                "worker_id": worker_id,
                "status": "ok",
                "result": result
            })
        } catch e {
            pool.result_queue.send({
                "task_id": task.id,
                "worker_id": worker_id,
                "status": "error",
                "error": str(e)
            })
        }
    }
    return 0
}

// Start the worker pool
pub fn start(pool: WorkerPool) -> WorkerPool {
    pool.active = true
    
    for i in range(0, pool.num_workers) {
        let w = thread.spawn(fn() {
            return worker_loop(pool, i)
        })
        pool.workers.append(w)
    }
    
    return pool
}

// Submit a task
pub fn submit(pool: WorkerPool, fn: function, args: list = [], priority: int = 0) -> int {
    let task_id = time.now_ms()  // Simple ID
    
    let task = Task {
        id: task_id,
        fn: fn,
        args: args,
        priority: priority
    }
    
    pool.task_queue.send(task)
    return task_id
}

// Submit multiple tasks
pub fn submit_all(pool: WorkerPool, tasks: list) -> list {
    let task_ids = []
    for task in tasks {
        let id = submit(pool, task.fn, task.args, task.priority)
        task_ids.append(id)
    }
    return task_ids
}

// Get result (blocking)
pub fn get_result(pool: WorkerPool) -> any {
    return pool.result_queue.recv()
}

// Get result with timeout
pub fn get_result_timeout(pool: WorkerPool, timeout_ms: int) -> any {
    return pool.result_queue.recv_timeout(timeout_ms)
}

// Get all results
pub fn get_all_results(pool: WorkerPool, expected_count: int) -> list {
    let results = []
    for i in range(0, expected_count) {
        results.append(pool.result_queue.recv())
    }
    return results
}

// Map over items using pool
pub fn map(pool: WorkerPool, fn: function, items: list) -> list {
    let task_ids = []
    
    for item in items {
        let id = submit(pool, fn, [item])
        task_ids.append(id)
    }
    
    let results_map = {}
    for i in range(0, items.length()) {
        let result = get_result(pool)
        results_map[result.task_id] = result.result
    }
    
    // Order results by original task order
    let ordered = []
    for id in task_ids {
        ordered.append(results_map[id])
    }
    return ordered
}

// Stop the worker pool
pub fn stop(pool: WorkerPool) -> WorkerPool {
    pool.active = false
    
    // Send stop signals
    for i in range(0, pool.num_workers) {
        pool.task_queue.send(none)
    }
    
    // Wait for workers to finish
    for w in pool.workers {
        thread.join(w)
    }
    
    pool.workers = []
    return pool
}

// Get pool status
pub fn status(pool: WorkerPool) -> dict {
    return {
        "num_workers": pool.num_workers,
        "active": pool.active,
        "pending_tasks": pool.task_queue.len(),
        "pending_results": pool.result_queue.len()
    }
}

// Resize pool
pub fn resize(pool: WorkerPool, new_size: int) -> WorkerPool {
    if pool.active {
        stop(pool)
    }
    
    pool.num_workers = new_size
    return pool
}

// Simple function pool (no explicit pool object)
let _default_pool = none

pub fn init_default(num_workers: int = 4) -> int {
    _default_pool = new(num_workers)
    start(_default_pool)
    return num_workers
}

pub fn submit_default(fn: function, args: list = []) -> int {
    if _default_pool == none {
        init_default()
    }
    return submit(_default_pool, fn, args)
}

pub fn get_default_result() -> any {
    if _default_pool == none {
        return none
    }
    return get_result(_default_pool)
}

pub fn shutdown_default() -> int {
    if _default_pool != none {
        stop(_default_pool)
        _default_pool = none
    }
    return 0
}

// Test function
pub fn test() -> int {
    // Test pool creation
    let pool = new(2)
    assert(pool.num_workers == 2, "workerpool.new failed")
    assert(!pool.active, "workerpool.new active failed")
    
    // Test start
    start(pool)
    assert(pool.active, "workerpool.start failed")
    
    // Test submit
    let task_id = submit(pool, fn(x: int) -> int { return x * 2 }, [21])
    assert(task_id > 0, "workerpool.submit failed")
    
    // Test get result
    let result = get_result_timeout(pool, 5000)
    assert(result.status == "ok", "workerpool.get_result failed")
    assert(result.result == 42, "workerpool.get_result value failed")
    
    // Test stop
    stop(pool)
    assert(!pool.active, "workerpool.stop failed")
    
    print("[OK] workerpool.nc tests passed")
    return 8
}
