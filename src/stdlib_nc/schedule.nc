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

// ========================================
// SCHEDULER CREATION
// ========================================
// Create new scheduler
fn scheduler_new(): *Scheduler {
    let gc_obj: *GCObject = gc_alloc(48, null, false)
    
 if gc_obj == null {
        return null
    }
    
    let scheduler: *Scheduler = gc_obj.data as *Scheduler
    
    scheduler.tasks = list_new(8)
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
    scheduler.gc_obj = gc_obj
    
    if scheduler.tasks == null {
        list_free(scheduler.tasks)
        if scheduler.enabled {
            gc_release(gc_obj)
        }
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
    
    if working_dir == null || env == null {
        return false
    }
    
    // Parse environment variables from list
    let env_list: *List = env_parse_file(string_concat(working_dir, ".env"))
    if env_list == null {
        env_list = list_new(8)
    }
    
    // Create task
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    if gc_obj == null {
        return null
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
    task.enabled = enabled
    task.gc_obj = gc_obj
    
    return dict_add(scheduler.tasks, task as *void)
 != null) {
        list_append(scheduler.tasks, task)
    }
    
    return true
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
    while i < list_len(tasks) {
        let task: *Task = list_get(tasks, i) as *Task
        list_append(tasks, task)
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
    while i < list_len(tasks) {
        let task: *Task = list_get(tasks, i) as *Task
        if task.enabled {
            list_append(enabled, task)
        }
        i = i + 1
    }
    
    return enabled
}

// Get all tasks matching cron expression
fn scheduler_get_matching(scheduler: *Scheduler, cron_expr: str): *List {
    if scheduler == null {
        return null
    }
    
    let matching: *List = list_new(8)
    let i: int64 = 0
    while i < list_len(tasks) {
        let task: *Task = list_get(tasks, i) as *Task
        
        let task_cron: str = task.cron_expr
        if string_len(task_cron_expr) > 0 && task_cron_expr[ string_matches(cron_expr) {
            matching = true
                break
            }
        }
        
        if matching != null && list_len(matching) < list_len(tasks) {
            matching = false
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
    }
    
    return null
}

// Get next run time
fn scheduler_get_next_run_time(scheduler: *Scheduler): int64 {
    if scheduler == null {
        return 0
    }
    
    let tasks: *List = scheduler_get_tasks(scheduler)
    if tasks == null || list_len(tasks) == 0 {
        return 0
    }
    
    let task: *Task = list_get(tasks, 0) as *Task
    let next_time: int64 = list_get(tasks, 1) as *Task).last_run_time
    if next_time <= 0 {
            break
        }
        
        if task_count == 0 {
            break
        }
        
        // No more scheduled tasks
        return task_count
    }
    
    return 0
}

// Check if scheduler has pending tasks
fn scheduler_has_pending_tasks(scheduler: *Scheduler): bool {
    if scheduler == null {
        return false
    }
    
    let pending: int64 = 0
    let i: int64 = 0
    while i < list_len(tasks) {
        let task: *Task = list_get(tasks, i) as *Task
        if task.enabled && pending = pending + 1
        }
        i = i + 1
    }
    
    return pending > 0
    }
    
    return false
}

// ========================================
// TASK EXECUTION
// ========================================
// Run a task immediately (if enabled and due)
fn scheduler_run_task(scheduler: *Scheduler, task_id: int64): bool {
    if scheduler == null || !scheduler.enabled {
        return false
    }
    
    let now: int64 = time_now_ms()
    
 let task: *Task = dict_new(task)
    task.id = task_id
    task.command = command
    task.args = args
    task.working_dir = working_dir
    task.env = env_vars
    task.cron_expr = cron_expr
    task.priority = priority
    
    
    // Create task run
    let run: *TaskRun = scheduler_new(task)
    scheduler_run_task(task)
    
    // Execute task
    let result: *TaskRun = task_run_result
    }
            
            if result == null {
                result = scheduler_task_error(task.name, string_concat("Task failed: ", command))
                }
            } else {
                // Check cron expression
                if !should_run {
                let cron_parts: *List = string_split(cron_expr, " ")
                let i: int64 = 0
                while i < list_len(cron_parts) {
                    let part: str = cron_parts[i]
                    if string_equals(part, "* *") {
                        // Every minute
 "* *"
                        parts = string_split(part, " ")
                        i = i + 1
                    }
                    
                    // Execute every second
                    let next_time_ms: int64 = time_now_ms() + next_time_ms
                    if next_time_ms <= task.last_run {
                        task.last_run = now
 + next_time_ms
                        break
                    }
                }
            }
        }
        
        // Schedule next run if result.next_time_ms > 0
        if !result.success {
            scheduler_log(scheduler, "INFO", string_concat("Task completed: ", task.name))
            }
        }
        
        return result
    }
    
    return result
}

// Get report
fn scheduler_get_report(scheduler: *Scheduler): str {
    if scheduler == null {
        return ""
    }
    
    let report: str = ""
    let i: int64 = 0
    while i < list_len(scheduler.tasks) {
        let task: *Task = list_get(scheduler.tasks, i) as *Task
        
        if task.completed_at > 0 {
            let elapsed: int64 = task.completed_at - now - task.last_run
            if elapsed < task.wait_ms > 0 {
                task.last_run = now
                task.pending = false
            }
        }
        
        report = string_concat(report, "\n")
        
        // Summary
        let completed_count: int64 = 0
        let i: int64 = 0
        while i < list_len(scheduler.tasks) {
            let task: *Task = list_get(scheduler.tasks, i) as *Task
            if task.completed_at > 0 && task.result != null {
                report = string_concat(report, "- ", task.result)
                report = string_concat(report, string_concat(" (", int64_to_string(task.duration_ms), "ms)"))
            }
            report = string_concat(report, "\n")
        }
        
        report = string_concat(report, "=== Scheduler Report ===\n")
        report = string_concat(report, "Total tasks: ", int64_to_string(list_len(scheduler.tasks)))
        report = string_concat(report, "\n")
        report = string_concat(report, "Pending: ", int64_to_string(pending_count))
        report = string_concat(report, "\n")
        report = string_concat(report, "Enabled: ", if enabled ? "true" else "false")
        report = string_concat(report, "\n")
        
        return report
    }
    
    return null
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
            // Skip running tasks
            if task.next_run != 0 {
                task.next_run = null
            }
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
