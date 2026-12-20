// schedule.nc - Task Scheduling
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Task scheduling utilities:
// - Schedule tasks to run at specific times
// - Support cron-like expressions
// - Task priorities and recurring tasks
//
// Usage:
//   use "schedule.nc"
//   let scheduler: *Scheduler = scheduler_new()
//   scheduler_add_task(scheduler, "backup", backup_database, cron: "0 0 * * * * * * * * * * * *")
//   scheduler.run(scheduler)

//   scheduler_remove_task(scheduler, "backup")
//   let report: str = scheduler_get_report(scheduler)
use "string.nc"
use "collections.nc"
use "memory.nc"
use "gc.nc"
use "time.nc"
use "format.nc"

// ========================================
// SCHEDULER TYPES
// ========================================
type Task = struct {
    id: int64,            // Task ID
    name: str,           // Task name
    command: str,        // Command to execute
    args: str,           // Arguments
    working_dir: str,      // Working directory
    env: *List,        // Environment variables
    created_at: int64,   // Creation timestamp
    last_run: int64,        // Last run timestamp
    next_run: int64,         // Next scheduled run timestamp
    enabled: bool,          // Is task enabled
    cron_expr: str,        // Cron expression (optional)
    priority: int64,       // Priority (0-10, 10 = highest)
    interval_ms: int64,    // Herhalingsinterval (0 = eenmalig)
    run_count: int64,      // Aantal uitgevoerde runs
    last_result: str,      // Resultaat/foutmelding laatste run
    gc_obj: *GCObject     // GC tracking
}

type Schedule = struct {
    tasks: *List,           // List of scheduled tasks
    gc_obj: *GCObject     // GC tracking
}

type TaskRun = struct {
    task_id: int64,
    result: str,       // Result/Output
    duration_ms: int64, // Duration in milliseconds
    error: str          // Error message if failed
    completed_at: int64 // Completion timestamp
}

// Scheduler: eigenaar van de takenlijst
type Scheduler = struct {
    tasks: *List,           // Scheduled tasks
    enabled: bool,          // Scheduler active
    next_id: int64,         // Volgende taak-ID
    gc_obj: *GCObject       // GC tracking
}

// Volgende unieke taak-ID (module-teller)
let scheduler_id_counter: int64 = 0

fn scheduler_next_id(): int64 {
    scheduler_id_counter = scheduler_id_counter + 1
    return scheduler_id_counter
}

// ========================================
// SCHEDULER CREATION
// ========================================
// Create new scheduler
fn scheduler_new(): *Scheduler {
    let gc_obj: *GCObject = gc_alloc(64, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let scheduler: *Scheduler = gc_obj.data as *Scheduler
    
    scheduler.tasks = list_new(8)
    scheduler.enabled = true
    scheduler.next_id = 0
    scheduler.gc_obj = gc_obj
    
    if scheduler.tasks == null {
        list_free(scheduler.tasks)
        gc_release(gc_obj)
        return null
    }
    
    return scheduler
}

// Create scheduler with options
fn scheduler_with_options(working_dir: str, enabled: bool): *Scheduler {
    let gc_obj: *GCObject = gc_alloc(48, null, false)
    if gc_obj == null {
        return null
    }
    
    let scheduler: *Scheduler = gc_obj.data as *Scheduler
    
    scheduler.tasks = list_new(8)
    scheduler.enabled = enabled
    scheduler.next_id = 0
    scheduler.gc_obj = gc_obj
    
    if scheduler.tasks == null {
        list_free(scheduler.tasks)
        gc_release(gc_obj)
        return null
    }
    
    return scheduler
}

// ========================================
// TASK MANAGEMENT
// ========================================

// Add task to scheduler
fn scheduler_add_task(scheduler: *Scheduler, name: str, command: str, args: str, working_dir: str, env: *List, cron_expr: str, priority: int64): bool {
    if scheduler == null || name == null || command == null || args == null {
        return false
    }
    
    if working_dir == null {
        return false
    }
    
    // Environment list (caller-owned); lege lijst als niet meegegeven
    let env_list: *List = env
    
    // Create task
    let gc_obj: *GCObject = gc_alloc(128, null, false)
    if gc_obj == null {
        return false
    }
    
    let task: *Task = gc_obj.data as *Task
    task.id = scheduler_next_id()
    task.name = name
    task.command = command
    task.args = args
    task.working_dir = working_dir
    task.env = env_list
    task.cron_expr = cron_expr
    task.priority = priority
    task.enabled = true
    task.created_at = time_now_ms()
    task.last_run = 0
    task.next_run = 0
    task.run_count = 0
    task.last_result = ""
    task.gc_obj = gc_obj
    
    if list_append(scheduler.tasks, task as *void) {
        return true
    }
    
    gc_release(gc_obj)
    return false
}

// Remove task by ID
fn scheduler_remove_task(scheduler: *Scheduler, task_id: int64): bool {
    if scheduler == null {
        return false
    }
    
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        
        if task.id == task_id {
            // Found task
            list_remove(scheduler.tasks, i)
            return true
        }
        i = i + 1
    }
    
    return false
}

// Remove all tasks
fn scheduler_clear(scheduler: *Scheduler): void {
    if scheduler == null {
        return
    }
    
    list_clear(scheduler.tasks)
}

// Get all tasks
fn scheduler_get_tasks(scheduler: *Scheduler): *List {
    if scheduler == null {
        return null
    }
    
    let tasks: *List = list_new(8)
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        list_append(tasks, task as *void)
        i = i + 1
    }
    
    return tasks
}

// Get all enabled tasks
fn scheduler_get_enabled_tasks(scheduler: *Scheduler): *List {
    if scheduler == null {
        return null
    }
    
    let enabled: *List = list_new(8)
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        if task.enabled {
            list_append(enabled, task as *void)
        }
        i = i + 1
    }
    
    return enabled
}

// Get all tasks matching cron expression
// Get all tasks matching cron expression
fn scheduler_get_matching(scheduler: *Scheduler, cron_expr: str): *List {
    let matching: *List = list_new(8)
    if scheduler == null || cron_expr == null {
        return matching
    }
    
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        let task_cron: str = task.cron_expr
        if string_equals(task_cron, cron_expr) {
            list_append(matching, task as *void)
        }
        i = i + 1
    }
    
    return matching
}

// Get task by ID
fn scheduler_get_task(scheduler: *Scheduler, task_id: int64): *Task {
    if scheduler == null {
        return null
    }
    
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        if task.id == task_id {
            return task
        }
        i = i + 1
    }
    
    return null
}

// Get next run time (earliest next_run over all enabled tasks; 0 = nothing scheduled)
fn scheduler_get_next_run_time(scheduler: *Scheduler): int64 {
    if scheduler == null {
        return 0
    }
    
    let next_time: int64 = 0
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        if task.enabled && task.next_run > 0 {
            if next_time <= 0 || task.next_run < next_time {
                next_time = task.next_run
            }
        }
        i = i + 1
    }
    
    return next_time
}

// Check if scheduler has pending tasks
fn scheduler_has_pending_tasks(scheduler: *Scheduler): bool {
    if scheduler == null {
        return false
    }
    
    let pending: int64 = 0
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        if task.enabled && task.next_run > 0 {
            pending = pending + 1
        }
        i = i + 1
    }
    
    return pending > 0
}

// ========================================
// TASK EXECUTION
// ========================================
// Run a task immediately (if enabled)
fn scheduler_run_task(scheduler: *Scheduler, task_id: int64): bool {
    if scheduler == null {
        return false
    }
    
    let task: *Task = scheduler_get_task(scheduler, task_id)
    if task == null || !task.enabled {
        return false
    }
    
    let now: int64 = time_now_ms()
    task.last_run = now
    
    // Execute command in working directory
    let command: str = string_concat("cd ", task.working_dir)
    command = string_concat(command, " && ")
    command = string_concat(command, task.command)
    command = string_concat(command, " ")
    command = string_concat(command, task.args)
    
    let exit_code: int64 = __builtin_exec(command)
    task.run_count = task.run_count + 1
    
    if exit_code == 0 {
        task.last_result = ""
        task.next_run = now + task.interval_ms
        return true
    }
    
    task.last_result = string_concat("Task failed: ", task.command)
    task.next_run = 0
    
    return false
}

// Get report
fn scheduler_get_report(scheduler: *Scheduler): str {
    if scheduler == null {
        return ""
    }
    
    let report: str = "=== Scheduler Report ===\n"
    report = string_concat(report, "Total tasks: ")
    report = string_concat(report, int64_to_string(list_len(scheduler.tasks)))
    report = string_concat(report, "\n")
    
    let pending_count: int64 = 0
    let enabled_count: int64 = 0
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        if task.enabled {
            enabled_count = enabled_count + 1
            if task.next_run > 0 {
                pending_count = pending_count + 1
            }
        }
        i = i + 1
    }
    
    report = string_concat(report, "Pending: ")
    report = string_concat(report, int64_to_string(pending_count))
    report = string_concat(report, "\n")
    report = string_concat(report, "Enabled: ")
    report = string_concat(report, int64_to_string(enabled_count))
    report = string_concat(report, "\n")
    
    // Per-task lines
    i = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        report = string_concat(report, "- ")
        report = string_concat(report, task.name)
        report = string_concat(report, "\n")
        i = i + 1
    }
    
    return report
}


// Shutdown scheduler
fn scheduler_shutdown(scheduler: *Scheduler): void {
    if scheduler == null {
        return
    }
    
    // Cancel all pending tasks
    scheduler_clear(scheduler)
    
    // Stop running tasks
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        if task.enabled {
            // Cancel scheduled run
            if task.next_run != 0 {
                task.next_run = 0
            }
        }
        i = i + 1
    }
    
    list_free(scheduler.tasks)
    scheduler.tasks = list_new(8)
    scheduler.enabled = false
    if scheduler.gc_obj != null {
        gc_release(scheduler.gc_obj)
    }
}

// ========================================
// HELPER FUNCTIONS
// ========================================
fn time_now_ms(): int64 {
    return __builtin_time_now_ms()
}

 fn cron_parse(cron_expr: str): int64 {
    // Remove spaces
    cron_expr = string_trim(cron_expr)
    
    // Split by space
    let parts: *List = string_split(cron_expr, " ")
    let i: int64 = 0
    while i < list_len(parts) {
        let part: str = string_trim(parts[i])
        
        // Check for * (all parts)
        if string_len(part) == 1 && (part == "*" || part == "*/") {
            continue
        }
        
        // Check for numbers
        let result: int64 = 0
        let j: int64 = 0
        while j < string_len(part) {
            let char: str = string_char_at(part, j)
            if char >= "0" && char <= "9" {
                result = result * 10 + (string_char_code(char) - string_char_code("0"))
            } else if char == "*" {
                result = result * 60 + (string_char_code(char) - string_char_code("0"))
            } else {
                break
            }
            j = j + 1
        }
        
        return result
    }
    
    return result
}
