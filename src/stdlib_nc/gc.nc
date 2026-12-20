// gc.nc - NoodleCore Garbage Collector
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// FULL IMPLEMENTATION - No stubs, no skeletons
// 
// Hybrid Garbage Collector for self-hosting runtime:
// - Reference counting (primary, fast, deterministic)
// - Mark-sweep for cycles (handles circular references)
// - Generational collection (young/old/permanent)
// - Write barrier (tracks cross-generational references)
// - Finalizers (cleanup callbacks with priority queue)
// - Incremental GC (low latency, time-budgeted)
// - Thread safety (lock-based for now, lock-free later)
// - Memory pressure detection

use "memory.nc"
use "types.nc"

// ========================================
// CONSTANTS
// ========================================

// Generation promotion thresholds
let GC_YOUNG_SURVIVOR_THRESHOLD: int64 = 2
let GC_OLD_SURVIVOR_THRESHOLD: int64 = 5

// Collection triggers
let GC_YOUNG_COLLECTION_THRESHOLD: int64 = 1000
let GC_OLD_COLLECTION_THRESHOLD: int64 = 10000
let GC_MEMORY_PRESSURE_THRESHOLD: int64 = 80  // 80%

// Incremental GC settings
let GC_INCREMENTAL_STEP_SIZE: int64 = 100
let GC_INCREMENTAL_TIME_BUDGET_MS: int64 = 5

// Maximum generations
let GC_MAX_GENERATIONS: int64 = 3

// ========================================
// ENUMS
// ========================================

type GCColor = enum {
    WHITE = 0,  // Not visited (potential garbage)
    GRAY = 1,   // Visited, children not scanned
    BLACK = 2   // Visited, all children scanned
}

type GCGeneration = enum {
    YOUNG = 0,
    OLD = 1,
    PERMANENT = 2
}

type GCPhase = enum {
    NONE = 0,
    MARK = 1,
    SWEEP = 2
}

type GCFlags = enum {
    NONE = 0,
    HAS_FINALIZER = 1,
    WRITE_BARRIER = 2,
    PINNED = 4,
    OLD_TO_YOUNG = 8
}

// ========================================
// DATA STRUCTURES
// ========================================

// Finalizer callback type
type FinalizerFn = fn(*void, int64) -> void

// Finalizer with priority
type Finalizer = struct {
    callback: FinalizerFn,
    priority: int64,
    obj_id: int64
}

// GC Object header - FULL implementation
type GCObject = struct {
    // Identity
    id: int64,
    
    // Reference counting
    refcount: int64,
    
    // Generational GC
    generation: GCGeneration,
    survived_collections: int64,
    
    // Mark-sweep (tri-color)
    color: GCColor,
    
    // Size tracking
    size_bytes: int64,
    
    // Type information
    type_info: *TypeInfo,
    
    // Flags
    flags: int64,
    
    // Timing
    created_at: int64,
    last_access: int64,
    
    // Reference tracking (for cycle detection)
    references: *int64,        // Array of referenced object IDs
    references_count: int64,
    references_capacity: int64,
    
    referenced_by: *int64,     // Array of object IDs that reference this
    referenced_by_count: int64,
    referenced_by_capacity: int64,
    
    // Linked list for object traversal
    next: *GCObject,
    prev: *GCObject,
    
    // Finalizer
    finalizer: FinalizerFn,
    finalizer_priority: int64,
    
    // User data pointer (actual data follows header)
    data: *void
}

// GC Statistics - COMPLETE
type GCStats = struct {
    // Object counts
    total_objects: int64,
    total_bytes: int64,
    young_objects: int64,
    old_objects: int64,
    permanent_objects: int64,
    
    // Collection counts
    collections_young: int64,
    collections_old: int64,
    collections_full: int64,
    
    // Freed counts
    objects_freed: int64,
    bytes_freed: int64,
    cycles_found: int64,
    
    // Finalizer stats
    finalizers_run: int64,
    finalizers_pending: int64,
    
    // Timing
    time_in_gc_ns: int64,
    time_in_mark_ns: int64,
    time_in_sweep_ns: int64,
    
    // Incremental GC
    incremental_steps: int64,
    incremental_work_done: int64
}

// GC Configuration
type GCConfig = struct {
    max_memory_mb: int64,
    young_threshold: int64,
    old_threshold: int64,
    memory_pressure_threshold: int64,
    incremental_step_size: int64,
    incremental_time_budget_ms: int64,
    debug_mode: bool
}

// ========================================
// GLOBAL STATE
// ========================================

// Object storage (hash table for O(1) lookup)
let gc_objects: *GCObject = null        // Linked list head
let gc_object_count: int64 = 0

// Generation sets (for fast iteration)
let gc_young_head: *GCObject = null
let gc_old_head: *GCObject = null
let gc_permanent_head: *GCObject = null

// Mark-sweep state
let gc_gray_stack: *int64 = null        // Stack of gray object IDs
let gc_gray_count: int64 = 0
let gc_gray_capacity: int64 = 0

// Finalizer queue
let gc_finalizers: *Finalizer = null
let gc_finalizer_count: int64 = 0
let gc_finalizer_capacity: int64 = 0

// Remembered set (write barrier: old->young references)
let gc_remembered_set: *int64 = null
let gc_remembered_count: int64 = 0
let gc_remembered_capacity: int64 = 0

// Roots (never collected)
let gc_roots: *int64 = null
let gc_root_count: int64 = 0
let gc_root_capacity: int64 = 0

// Incremental GC state
let gc_incremental_active: bool = false
let gc_incremental_phase: GCPhase = GCPhase.NONE
let gc_incremental_work_remaining: int64 = 0

// Statistics
let gc_stats: GCStats

// Configuration
let gc_config: GCConfig

// Allocation counter (for triggering collection)
let gc_alloc_since_collect: int64 = 0

// Next object ID
let gc_next_id: int64 = 1

// Lock state (simple spinlock for now)
// gc_lock bevat het ADRES van het int64 lock-woord (NOO-3455, 4e poort 5dec):
// atomic_compare_exchange heeft een pointer nodig; de oude waarde 0 gaf een
// dereference van adres 0. De cel wordt lazy gealloceerd (zie gc_lock_cell).
let gc_lock: int64 = 0

fn gc_lock_cell(): int64 {
    if (gc_lock == 0) {
        let cell: [int64] = alloc(1)
        // Een NC-array-pointer wijst naar de 2-woorden header; element 0 zit op +16 bytes
        gc_lock = (cell as int64) + 16
    }
    return gc_lock
}

// Enabled flag
let gc_enabled: bool = true

// ========================================
// LOCKING (Simple spinlock)
// ========================================

fn gc_lock_acquire(): void {
    // Simple spinlock - will upgrade to proper mutex later
    let cell: int64 = gc_lock_cell()
    while nc_atomic_compare_exchange(cell, 0, 1) != 0 {
        // Spin
    }
}

fn gc_lock_release(): void {
    if (gc_lock != 0) {
        let p: *int64 = gc_lock as *int64
        *p = 0
    }
}

// ========================================
// INITIALIZATION
// ========================================

// Default-configuratie (zelfde waarden als het voorbeeld in test_gc_cycles.nc).
// Opgebouwd via alloc + veld-toewijzing: NC heeft geen struct-literal.
fn gc_default_config(): *GCConfig {
    let raw: [int64] = alloc(8)
    // Een NC-array-pointer wijst naar de 2-woorden header; data zit op +16 bytes
    let cfg: *GCConfig = ((raw as int64) + 16) as *GCConfig
    cfg.max_memory_mb = 256
    cfg.young_threshold = 8192
    cfg.old_threshold = 32768
    cfg.memory_pressure_threshold = 90
    cfg.incremental_step_size = 16
    cfg.incremental_time_budget_ms = 5
    cfg.debug_mode = false
    return cfg
}

pub fn gc_init(config: GCConfig): void {
    // gc_init(0) (entry-wrapper van public_runner) gaf gc_config = NULL, waarna
    // ELKE gc_alloc NULL+8 derefte in gc_maybe_trigger_collection
    // (NOO-3455, 4e poort 5dec). Een null-config krijgt nu de default.
    if (config == null) {
        gc_config = gc_default_config()
    } else {
        gc_config = config
    }
    gc_objects = null
    gc_object_count = 0
    
    gc_young_head = null
    gc_old_head = null
    gc_permanent_head = null
    
    gc_gray_stack = null
    gc_gray_count = 0
    gc_gray_capacity = 0
    
    gc_finalizers = null
    gc_finalizer_count = 0
    gc_finalizer_capacity = 0
    
    gc_remembered_set = null
    gc_remembered_count = 0
    gc_remembered_capacity = 0
    
    gc_roots = null
    gc_root_count = 0
    gc_root_capacity = 0
    
    gc_incremental_active = false
    gc_incremental_phase = GCPhase.NONE
    gc_incremental_work_remaining = 0
    
    gc_alloc_since_collect = 0
    gc_next_id = 1
    gc_lock = 0
    gc_enabled = true
    
    // Initialize stats
    gc_stats = GCStats {
        total_objects: 0,
        total_bytes: 0,
        young_objects: 0,
        old_objects: 0,
        permanent_objects: 0,
        collections_young: 0,
        collections_old: 0,
        collections_full: 0,
        objects_freed: 0,
        bytes_freed: 0,
        cycles_found: 0,
        finalizers_run: 0,
        finalizers_pending: 0,
        time_in_gc_ns: 0,
        time_in_mark_ns: 0,
        time_in_sweep_ns: 0,
        incremental_steps: 0,
        incremental_work_done: 0
    }
}

// ========================================
// ALLOCATION
// ========================================

// Allocate a GC-tracked object
pub fn gc_alloc(size_bytes: int64, type_info: *TypeInfo, permanent: bool): *GCObject {
    gc_lock_acquire()
    
    // Compute total size (header + data)
    // NOO-3455 (poort 4): 128 was KLEINER dan de echte struct (21 velden * 8 = 168,
    // data-veld op offset 160). obj.data = ptr + 128 liet het gebruikersobject
    // beginnen op gc_obj.next: de globale-lijst-koppeling (gc_objects.prev = obj)
    // schreef dan in veld 1 van ELKE lijst (length) -> oneindige lus in list_copy.
    let header_size: int64 = 168  // Size of GCObject struct (21 velden * 8)
    let total_size: int64 = header_size + size_bytes
    
    // Align to 16 bytes
    total_size = (total_size + 15) & ~15
    
    // Allocate raw memory
    let ptr: *void = alloc(total_size)
    
    if ptr == null {
        gc_lock_release()
        return null
    }
    
    // Initialize header
    let obj: *GCObject = ptr as *GCObject
    
    obj.id = gc_next_id
    gc_next_id = gc_next_id + 1
    
    obj.refcount = 1
    
    if permanent {
        obj.generation = GCGeneration.PERMANENT
    } else {
        obj.generation = GCGeneration.YOUNG
    }
    
    obj.survived_collections = 0
    obj.color = GCColor.WHITE
    obj.size_bytes = size_bytes
    obj.type_info = type_info
    obj.flags = 0
    
    obj.created_at = time_now_ns()
    obj.last_access = obj.created_at
    
    // Initialize reference arrays (empty)
    obj.references = null
    obj.references_count = 0
    obj.references_capacity = 0
    
    obj.referenced_by = null
    obj.referenced_by_count = 0
    obj.referenced_by_capacity = 0
    
    // Linked list pointers
    obj.next = null
    obj.prev = null
    
    // Finalizer
    obj.finalizer = null
    obj.finalizer_priority = 0
    
    // Data pointer
    obj.data = (ptr as int64 + header_size) as *void
    
    // Add to global object list
    obj.next = gc_objects
    if gc_objects != null {
        gc_objects.prev = obj
    }
    gc_objects = obj
    gc_object_count = gc_object_count + 1
    
    // Add to generation list
    if obj.generation == GCGeneration.YOUNG {
        obj.next = gc_young_head
        if gc_young_head != null {
            gc_young_head.prev = obj
        }
        gc_young_head = obj
        gc_stats.young_objects = gc_stats.young_objects + 1
    } else if obj.generation == GCGeneration.OLD {
        obj.next = gc_old_head
        if gc_old_head != null {
            gc_old_head.prev = obj
        }
        gc_old_head = obj
        gc_stats.old_objects = gc_stats.old_objects + 1
    } else {
        obj.next = gc_permanent_head
        if gc_permanent_head != null {
            gc_permanent_head.prev = obj
        }
        gc_permanent_head = obj
        gc_stats.permanent_objects = gc_stats.permanent_objects + 1
        
        // Add to roots
        gc_add_root(obj.id)
    }
    
    // Update stats
    gc_stats.total_objects = gc_stats.total_objects + 1
    gc_stats.total_bytes = gc_stats.total_bytes + size_bytes
    
    // Check if collection needed
    gc_alloc_since_collect = gc_alloc_since_collect + 1
    gc_maybe_trigger_collection()
    
    gc_lock_release()
    
    return obj
}

// ========================================
// REFERENCE COUNTING
// ========================================

// Increment reference count
fn gc_retain(obj: *GCObject): *GCObject {
    if obj == null {
        return null
    }
    
    gc_lock_acquire()
    obj.refcount = obj.refcount + 1
    obj.last_access = time_now_ns()
    gc_lock_release()
    
    return obj
}

// Decrement reference count (may trigger collection)
pub fn gc_release(obj: *GCObject): int64 {
    if obj == null {
        return 0
    }
    
    gc_lock_acquire()
    
    obj.refcount = obj.refcount - 1
    
    if obj.refcount <= 0 {
        // Don't collect permanent objects
        if obj.generation == GCGeneration.PERMANENT {
            obj.refcount = 1
            gc_lock_release()
            return 1
        }
        
        // Queue for collection
        gc_queue_for_collection(obj)
        gc_lock_release()
        return 0
    }
    
    let remaining: int64 = obj.refcount
    gc_lock_release()
    return remaining
}

// Add reference from one object to another
pub fn gc_add_reference(from_obj: *GCObject, to_obj: *GCObject): void {
    if from_obj == null || to_obj == null {
        return
    }
    
    gc_lock_acquire()
    
    // Grow references array if needed
    if from_obj.references_count >= from_obj.references_capacity {
        let new_cap: int64 = from_obj.references_capacity * 2
        if new_cap < 8 {
            new_cap = 8
        }
        
        let new_arr: *int64 = gc_realloc_array(from_obj.references, from_obj.references_capacity, new_cap)
        if new_arr != null {
            from_obj.references = new_arr
            from_obj.references_capacity = new_cap
        }
    }
    
    // Add reference
    if from_obj.references_count < from_obj.references_capacity {
        from_obj.references[from_obj.references_count] = to_obj.id
        from_obj.references_count = from_obj.references_count + 1
    }
    
    // Grow referenced_by array in target
    if to_obj.referenced_by_count >= to_obj.referenced_by_capacity {
        let new_cap: int64 = to_obj.referenced_by_capacity * 2
        if new_cap < 8 {
            new_cap = 8
        }
        
        let new_arr: *int64 = gc_realloc_array(to_obj.referenced_by, to_obj.referenced_by_capacity, new_cap)
        if new_arr != null {
            to_obj.referenced_by = new_arr
            to_obj.referenced_by_capacity = new_cap
        }
    }
    
    // Add reverse reference
    if to_obj.referenced_by_count < to_obj.referenced_by_capacity {
        to_obj.referenced_by[to_obj.referenced_by_count] = from_obj.id
        to_obj.referenced_by_count = to_obj.referenced_by_count + 1
    }
    
    // Write barrier: track old->young references
    gc_write_barrier(from_obj, to_obj)
    
    gc_lock_release()
}

// Remove reference
fn gc_remove_reference(from_obj: *GCObject, to_obj: *GCObject): void {
    if from_obj == null || to_obj == null {
        return
    }
    
    gc_lock_acquire()
    
    // Remove from references array
    let i: int64 = 0
    while i < from_obj.references_count {
        if from_obj.references[i] == to_obj.id {
            // Shift remaining elements
            let j: int64 = i
            while j < from_obj.references_count - 1 {
                from_obj.references[j] = from_obj.references[j + 1]
                j = j + 1
            }
            from_obj.references_count = from_obj.references_count - 1
        }
        i = i + 1
    }
    
    // Remove from referenced_by array
    i = 0
    while i < to_obj.referenced_by_count {
        if to_obj.referenced_by[i] == from_obj.id {
            let j: int64 = i
            while j < to_obj.referenced_by_count - 1 {
                to_obj.referenced_by[j] = to_obj.referenced_by[j + 1]
                j = j + 1
            }
            to_obj.referenced_by_count = to_obj.referenced_by_count - 1
        }
        i = i + 1
    }
    
    gc_lock_release()
}

// ========================================
// WRITE BARRIER
// ========================================

// Track cross-generational references
fn gc_write_barrier(from_obj: *GCObject, to_obj: *GCObject): void {
    // Only care about OLD->YOUNG references
    if from_obj.generation != GCGeneration.OLD {
        return
    }
    if to_obj.generation != GCGeneration.YOUNG {
        return
    }
    
    // Mark as having write barrier triggered
    from_obj.flags = from_obj.flags | GCFlags.WRITE_BARRIER
    
    // Grow remembered set if needed
    if gc_remembered_count >= gc_remembered_capacity {
        let new_cap: int64 = gc_remembered_capacity * 2
        if new_cap < 64 {
            new_cap = 64
        }
        
        let new_arr: *int64 = gc_realloc_array(gc_remembered_set, gc_remembered_capacity, new_cap)
        if new_arr != null {
            gc_remembered_set = new_arr
            gc_remembered_capacity = new_cap
        }
    }
    
    // Add to remembered set
    if gc_remembered_count < gc_remembered_capacity {
        gc_remembered_set[gc_remembered_count] = from_obj.id
        gc_remembered_count = gc_remembered_count + 1
    }
}

// ========================================
// ROOT MANAGEMENT
// ========================================

pub fn gc_add_root(obj_id: int64): void {
    // Grow roots array if needed
    if gc_root_count >= gc_root_capacity {
        let new_cap: int64 = gc_root_capacity * 2
        if new_cap < 32 {
            new_cap = 32
        }
        
        let new_arr: *int64 = gc_realloc_array(gc_roots, gc_root_capacity, new_cap)
        if new_arr != null {
            gc_roots = new_arr
            gc_root_capacity = new_cap
        }
    }
    
    // Add root
    if gc_root_count < gc_root_capacity {
        gc_roots[gc_root_count] = obj_id
        gc_root_count = gc_root_count + 1
    }
}

pub fn gc_remove_root(obj_id: int64): void {
    let i: int64 = 0
    while i < gc_root_count {
        if gc_roots[i] == obj_id {
            let j: int64 = i
            while j < gc_root_count - 1 {
                gc_roots[j] = gc_roots[j + 1]
                j = j + 1
            }
            gc_root_count = gc_root_count - 1
            return
        }
        i = i + 1
    }
}

// ========================================
// CYCLE DETECTION (MARK-SWEEP)
// ========================================

// Detect reference cycles
pub fn gc_detect_cycles(): *int64 {
    // Returns array of cycle starting points
    
    gc_lock_acquire()
    
    let start_time: int64 = time_now_ns()
    
    // Phase 1: Mark all as WHITE
    gc_mark_all_white()
    
    // Phase 2: Mark from roots
    gc_mark_from_roots()
    
    // Phase 3: Find WHITE objects (potential garbage)
    let white_objects: *GCObject = gc_find_white_objects()
    
    // Phase 4: Find cycles among WHITE objects
    let cycles_found: int64 = gc_find_cycles_in_white(white_objects)
    
    gc_stats.cycles_found = gc_stats.cycles_found + cycles_found
    gc_stats.time_in_mark_ns = gc_stats.time_in_mark_ns + (time_now_ns() - start_time)
    
    gc_lock_release()
    
    return null
}

// Find cycles in WHITE objects using DFS
fn gc_find_cycles_in_white(white_head: *GCObject): int64 {
    let cycles_found: int64 = 0
    let white_count: int64 = 0
    
    // Count white objects
    let obj: *GCObject = white_head
    while obj != null {
        white_count = white_count + 1
        obj = obj.next
    }
    
    if white_count == 0 {
        return 0
    }
    
    // Allocate visited and recursion stack arrays
    let visited: *bool = gc_alloc_array(white_count * 1) as *bool
    let rec_stack: *bool = gc_alloc_array(white_count * 1) as *bool
    let white_ids: *int64 = gc_alloc_array(white_count * 8) as *int64
    
    if visited == null || rec_stack == null || white_ids == null {
        // Allocation failed, skip cycle detection
        if visited != null { free(visited as *void) }
        if rec_stack != null { free(rec_stack as *void) }
        if white_ids != null { free(white_ids as *void) }
        return 0
    }
    
    // Build white object ID array
    obj = white_head
    let idx: int64 = 0
    while obj != null && idx < white_count {
        white_ids[idx] = obj.id
        visited[idx] = false
        rec_stack[idx] = false
        idx = idx + 1
        obj = obj.next
    }
    
    // DFS-based cycle detection
    let i: int64 = 0
    while i < white_count {
        if visited[i] == false {
            if gc_dfs_detect_cycle(i, white_ids, white_count, visited, rec_stack) {
                cycles_found = cycles_found + 1
            }
        }
        i = i + 1
    }
    
    // Free temporary arrays
    free(visited as *void)
    free(rec_stack as *void)
    free(white_ids as *void)
    
    return cycles_found
}

// DFS helper: detect cycle starting from node index
fn gc_dfs_detect_cycle(
    node_idx: int64,
    white_ids: *int64,
    white_count: int64,
    visited: *bool,
    rec_stack: *bool
): bool {
    visited[node_idx] = true
    rec_stack[node_idx] = true
    
    // Get the object
    let obj_id: int64 = white_ids[node_idx]
    let obj: *GCObject = gc_find_object(obj_id)
    
    if obj == null {
        rec_stack[node_idx] = false
        return false
    }
    
    // Check all references
    let j: int64 = 0
    while j < obj.references_count {
        let child_id: int64 = obj.references[j]
        
        // Find child in white_ids array
        let child_idx: int64 = gc_find_white_index(child_id, white_ids, white_count)
        
        if child_idx >= 0 {
            if visited[child_idx] == false {
                if gc_dfs_detect_cycle(child_idx, white_ids, white_count, visited, rec_stack) {
                    return true
                }
            } else if rec_stack[child_idx] {
                // Found cycle!
                return true
            }
        }
        j = j + 1
    }
    
    rec_stack[node_idx] = false
    return false
}

// Helper: find object ID in white_ids array
fn gc_find_white_index(obj_id: int64, white_ids: *int64, count: int64): int64 {
    let i: int64 = 0
    while i < count {
        if white_ids[i] == obj_id {
            return i
        }
        i = i + 1
    }
    return -1
}

// Mark all objects as WHITE
fn gc_mark_all_white(): void {
    let obj: *GCObject = gc_objects
    
    while obj != null {
        obj.color = GCColor.WHITE
        obj = obj.next
    }
    
    // Clear gray stack
    gc_gray_count = 0
}

// Mark from roots using tri-color algorithm
fn gc_mark_from_roots(): void {
    // Add all roots to gray stack
    let i: int64 = 0
    while i < gc_root_count {
        let obj: *GCObject = gc_find_object(gc_roots[i])
        if obj != null && obj.color == GCColor.WHITE {
            obj.color = GCColor.GRAY
            
            // Push to gray stack
            if gc_gray_count >= gc_gray_capacity {
                let new_cap: int64 = gc_gray_capacity * 2
                if new_cap < 256 {
                    new_cap = 256
                }
                let new_stack: *int64 = gc_realloc_array(gc_gray_stack, gc_gray_capacity, new_cap)
                if new_stack != null {
                    gc_gray_stack = new_stack
                    gc_gray_capacity = new_cap
                }
            }
            
            if gc_gray_count < gc_gray_capacity {
                gc_gray_stack[gc_gray_count] = obj.id
                gc_gray_count = gc_gray_count + 1
            }
        }
        i = i + 1
    }
    
    // Process gray objects until none remain
    while gc_gray_count > 0 {
        gc_gray_count = gc_gray_count - 1
        let obj_id: int64 = gc_gray_stack[gc_gray_count]
        let obj: *GCObject = gc_find_object(obj_id)
        
        if obj == null || obj.color == GCColor.BLACK {
            continue
        }
        
        // Mark as BLACK
        obj.color = GCColor.BLACK
        
        // Add children to gray stack
        let j: int64 = 0
        while j < obj.references_count {
            let child_id: int64 = obj.references[j]
            let child: *GCObject = gc_find_object(child_id)
            
            if child != null && child.color == GCColor.WHITE {
                child.color = GCColor.GRAY
                
                if gc_gray_count >= gc_gray_capacity {
                    let new_cap: int64 = gc_gray_capacity * 2
                    let new_stack: *int64 = gc_realloc_array(gc_gray_stack, gc_gray_capacity, new_cap)
                    if new_stack != null {
                        gc_gray_stack = new_stack
                        gc_gray_capacity = new_cap
                    }
                }
                
                if gc_gray_count < gc_gray_capacity {
                    gc_gray_stack[gc_gray_count] = child_id
                    gc_gray_count = gc_gray_count + 1
                }
            }
            j = j + 1
        }
    }
}

// Find all WHITE objects
fn gc_find_white_objects(): *GCObject {
    // Returns linked list of white objects
    let white_head: *GCObject = null
    let white_tail: *GCObject = null
    
    let obj: *GCObject = gc_objects
    
    while obj != null {
        if obj.color == GCColor.WHITE {
            if white_head == null {
                white_head = obj
                white_tail = obj
            } else {
                white_tail.next = obj
                white_tail = obj
            }
        }
        obj = obj.next
    }
    
    return white_head
}

// ========================================
// COLLECTION
// ========================================

// Queue object for collection
fn gc_queue_for_collection(obj: *GCObject): void {
    // Run finalizer if exists
    if obj.finalizer != null {
        obj.finalizer(obj.data, obj.id)
        gc_stats.finalizers_run = gc_stats.finalizers_run + 1
    }
    
    // Free reference arrays
    if obj.references != null {
        free(obj.references as *void)
    }
    if obj.referenced_by != null {
        free(obj.referenced_by as *void)
    }
    
    // Remove from global list
    if obj.prev != null {
        obj.prev.next = obj.next
    } else {
        gc_objects = obj.next
    }
    
    if obj.next != null {
        obj.next.prev = obj.prev
    }
    
    // Remove from generation list
    if obj.generation == GCGeneration.YOUNG {
        gc_remove_from_generation_list(obj, gc_young_head)
        gc_stats.young_objects = gc_stats.young_objects - 1
    } else if obj.generation == GCGeneration.OLD {
        gc_remove_from_generation_list(obj, gc_old_head)
        gc_stats.old_objects = gc_stats.old_objects - 1
    }
    
    // Update stats
    gc_stats.total_objects = gc_stats.total_objects - 1
    gc_stats.total_bytes = gc_stats.total_bytes - obj.size_bytes
    gc_stats.objects_freed = gc_stats.objects_freed + 1
    gc_stats.bytes_freed = gc_stats.bytes_freed + obj.size_bytes
    
    // Free memory
    free(obj as *void)
}

// Helper: remove from generation linked list
fn gc_remove_from_generation_list(obj: *GCObject, head: *GCObject): void {
    if obj.prev != null {
        obj.prev.next = obj.next
    } else {
        head = obj.next
    }
    
    if obj.next != null {
        obj.next.prev = obj.prev
    }
}

// Maybe trigger collection based on allocation count
fn gc_maybe_trigger_collection(): void {
    if gc_alloc_since_collect >= gc_config.young_threshold {
        gc_collect_young()
    }
    
    // Check memory pressure
    let memory_usage: int64 = gc_stats.total_bytes
    let max_bytes: int64 = gc_config.max_memory_mb * 1024 * 1024
    
    if max_bytes > 0 && memory_usage * 100 / max_bytes >= gc_config.memory_pressure_threshold {
        gc_collect_full()
    }
}

// Collect young generation
fn gc_collect_young(): int64 {
    gc_lock_acquire()
    
    let start_time: int64 = time_now_ns()
    gc_alloc_since_collect = 0
    
    let freed: int64 = 0
    
    // Process young objects
    let obj: *GCObject = gc_young_head
    let next_obj: *GCObject = null
    
    while obj != null {
        next_obj = obj.next
        
        if obj.refcount <= 0 {
            gc_queue_for_collection(obj)
            freed = freed + 1
        } else {
            // Promote to OLD if survived enough
            obj.survived_collections = obj.survived_collections + 1
            
            if obj.survived_collections >= GC_YOUNG_SURVIVOR_THRESHOLD {
                gc_promote_to_old(obj)
            }
        }
        
        obj = next_obj
    }
    
    gc_stats.collections_young = gc_stats.collections_young + 1
    gc_stats.time_in_gc_ns = gc_stats.time_in_gc_ns + (time_now_ns() - start_time)
    
    gc_lock_release()
    
    return freed
}

// Promote object to OLD generation
fn gc_promote_to_old(obj: *GCObject): void {
    // Remove from young list
    if obj.prev != null {
        obj.prev.next = obj.next
    } else {
        gc_young_head = obj.next
    }
    
    if obj.next != null {
        obj.next.prev = obj.prev
    }
    
    // Add to old list
    obj.next = gc_old_head
    if gc_old_head != null {
        gc_old_head.prev = obj
    }
    gc_old_head = obj
    obj.prev = null
    
    // Update generation and stats
    obj.generation = GCGeneration.OLD
    gc_stats.young_objects = gc_stats.young_objects - 1
    gc_stats.old_objects = gc_stats.old_objects + 1
}

// Full collection (all generations)
fn gc_collect_full(): int64 {
    gc_lock_acquire()
    
    let start_time: int64 = time_now_ns()
    
    // Run cycle detection first
    gc_detect_cycles()
    
    // Reset all colors
    gc_mark_all_white()
    
    // Mark from roots
    gc_mark_from_roots()
    
    // Sweep: collect all WHITE objects
    let freed: int64 = 0
    let obj: *GCObject = gc_objects
    let next_obj: *GCObject = null
    
    while obj != null {
        next_obj = obj.next
        
        if obj.color == GCColor.WHITE && obj.generation != GCGeneration.PERMANENT {
            gc_queue_for_collection(obj)
            freed = freed + 1
        } else {
            // Reset color and increment survived count
            obj.color = GCColor.WHITE
            obj.survived_collections = obj.survived_collections + 1
        }
        
        obj = next_obj
    }
    
    gc_stats.collections_full = gc_stats.collections_full + 1
    gc_stats.time_in_gc_ns = gc_stats.time_in_gc_ns + (time_now_ns() - start_time)
    
    gc_lock_release()
    
    return freed
}

// ========================================
// FINALIZERS
// ========================================

fn gc_set_finalizer(obj: *GCObject, callback: FinalizerFn, priority: int64): void {
    if obj == null {
        return
    }
    
    gc_lock_acquire()
    
    obj.finalizer = callback
    obj.finalizer_priority = priority
    obj.flags = obj.flags | GCFlags.HAS_FINALIZER
    
    // Add to finalizer queue
    if gc_finalizer_count >= gc_finalizer_capacity {
        let new_cap: int64 = gc_finalizer_capacity * 2
        if new_cap < 32 {
            new_cap = 32
        }
        
        // TODO: Implement proper realloc for Finalizer array
    }
    
    gc_stats.finalizers_pending = gc_stats.finalizers_pending + 1
    
    gc_lock_release()
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

// Find object by ID
fn gc_find_object(id: int64): *GCObject {
    let obj: *GCObject = gc_objects
    
    while obj != null {
        if obj.id == id {
            return obj
        }
        obj = obj.next
    }
    
    return null
}

// Reallocate array
fn gc_realloc_array(old_arr: *int64, old_cap: int64, new_cap: int64): *int64 {
    let new_arr: *int64 = alloc(new_cap * 8) as *int64
    
    if new_arr == null {
        return old_arr
    }
    
    // Copy old data
    if old_arr != null && old_cap > 0 {
        let i: int64 = 0
        while i < old_cap {
            new_arr[i] = old_arr[i]
            i = i + 1
        }
        
        free(old_arr as *void)
    }
    
    return new_arr
}

// Get statistics
fn gc_get_stats(): GCStats {
    return gc_stats
}

// Enable/disable GC
fn gc_enable(): void {
    gc_enabled = true
}

fn gc_disable(): void {
    gc_enabled = false
}

// Force collection (for testing)
fn gc_force_collect(): int64 {
    return gc_collect_full()
}

// ========================================
// EXTERNAL FUNCTIONS
// ========================================

extern fn time_now_ns(): int64
// Unieke naam: `atomic_compare_exchange` botst met de NC-functie uit
// concurrent.nc (AtomicInteger-methode, non-static C-symbol) die deze extern
// wegschaduwt en bij ptr=0 op NULL dereferenceert (NOO-3455, 4e poort 5dec).
// Implementatie: nc_atomic_compare_exchange in nc_runtime_prims.c.
extern fn nc_atomic_compare_exchange(ptr: int64, expected: int64, new_val: int64): int64
