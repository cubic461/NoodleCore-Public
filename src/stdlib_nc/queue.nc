// queue.nc - Queue Data Structure (FIFO)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Queue implementation with:
// - Standard FIFO queue
// - Priority queue
// - Circular buffer for efficient operations
// - Thread-safe operations (when used with threading)
//
// Usage:
//   use "queue.nc"
//   let q: *Queue = queue_new()
//   queue_enqueue(q, item)
//   let item: *void = queue_dequeue(q)

use "collections.nc"
use "memory.nc"
use "gc.nc"

// ========================================
// QUEUE CONSTANTS
// ========================================

let QUEUE_INITIAL_CAPACITY: int64 = 16
let QUEUE_GROWTH_FACTOR: int64 = 2

// ========================================
// QUEUE TYPES
// ========================================

// Standard FIFO Queue
type Queue = struct {
    data: **void,         // Array of pointers
    head: int64,          // Index of first element
    tail: int64,          // Index of next insertion point
    size: int64,          // Number of elements
    capacity: int64,      // Allocated capacity
    gc_obj: *GCObject     // GC tracking
}

// Priority Queue Entry
type PQEntry = struct {
    value: *void,         // The value
    priority: int64       // Priority (lower = higher priority)
}

// Priority Queue
type PriorityQueue = struct {
    entries: *PQEntry,    // Array of entries (heap)
    size: int64,          // Number of elements
    capacity: int64,      // Allocated capacity
    gc_obj: *GCObject     // GC tracking
}

// ========================================
// STANDARD QUEUE
// ========================================

// Create new queue
fn queue_new(): *Queue {
    let gc_obj: *GCObject = gc_alloc(40, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let queue: *Queue = gc_obj.data as *Queue
    
    queue.data = alloc(QUEUE_INITIAL_CAPACITY * 8) as **void
    queue.head = 0
    queue.tail = 0
    queue.size = 0
    queue.capacity = QUEUE_INITIAL_CAPACITY
    queue.gc_obj = gc_obj
    
    if queue.data == null {
        gc_release(gc_obj)
        return null
    }
    
    // Initialize to null
    let i: int64 = 0
    while i < queue.capacity {
        queue.data[i] = null
        i = i + 1
    }
    
    return queue
}

// Create queue with initial capacity
fn queue_with_capacity(capacity: int64): *Queue {
    let cap: int64 = capacity
    if cap < QUEUE_INITIAL_CAPACITY {
        cap = QUEUE_INITIAL_CAPACITY
    }
    
    let gc_obj: *GCObject = gc_alloc(40, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let queue: *Queue = gc_obj.data as *Queue
    
    queue.data = alloc(cap * 8) as **void
    queue.head = 0
    queue.tail = 0
    queue.size = 0
    queue.capacity = cap
    queue.gc_obj = gc_obj
    
    if queue.data == null {
        gc_release(gc_obj)
        return null
    }
    
    let i: int64 = 0
    while i < queue.capacity {
        queue.data[i] = null
        i = i + 1
    }
    
    return queue
}

// Enqueue item (add to back)
fn queue_enqueue(queue: *Queue, item: *void): bool {
    if queue == null {
        return false
    }
    
    // Grow if needed
    if queue.size >= queue.capacity {
        if !queue_grow(queue) {
            return false
        }
    }
    
    queue.data[queue.tail] = item
    queue.tail = (queue.tail + 1) % queue.capacity
    queue.size = queue.size + 1
    
    return true
}

// Dequeue item (remove from front)
fn queue_dequeue(queue: *Queue): *void {
    if queue == null || queue.size == 0 {
        return null
    }
    
    let item: *void = queue.data[queue.head]
    queue.data[queue.head] = null
    queue.head = (queue.head + 1) % queue.capacity
    queue.size = queue.size - 1
    
    return item
}

// Peek at front item without removing
fn queue_peek(queue: *Queue): *void {
    if queue == null || queue.size == 0 {
        return null
    }
    
    return queue.data[queue.head]
}

// Peek at back item without removing
fn queue_peek_back(queue: *Queue): *void {
    if queue == null || queue.size == 0 {
        return null
    }
    
    let back_index: int64 = (queue.tail - 1 + queue.capacity) % queue.capacity
    return queue.data[back_index]
}

// Get queue size
fn queue_size(queue: *Queue): int64 {
    if queue == null {
        return 0
    }
    return queue.size
}

// Check if queue is empty
fn queue_is_empty(queue: *Queue): bool {
    if queue == null {
        return true
    }
    return queue.size == 0
}

// Clear queue
fn queue_clear(queue: *Queue): void {
    if queue == null {
        return
    }
    
    let i: int64 = 0
    while i < queue.capacity {
        queue.data[i] = null
        i = i + 1
    }
    
    queue.head = 0
    queue.tail = 0
    queue.size = 0
}

// Check if queue contains item
fn queue_contains(queue: *Queue, item: *void): bool {
    if queue == null || queue.size == 0 {
        return false
    }
    
    let i: int64 = 0
    let idx: int64 = queue.head
    
    while i < queue.size {
        if queue.data[idx] == item {
            return true
        }
        idx = (idx + 1) % queue.capacity
        i = i + 1
    }
    
    return false
}

// Remove specific item from queue
fn queue_remove(queue: *Queue, item: *void): bool {
    if queue == null || queue.size == 0 {
        return false
    }
    
    // Find item
    let found_idx: int64 = -1
    let i: int64 = 0
    let idx: int64 = queue.head
    
    while i < queue.size {
        if queue.data[idx] == item {
            found_idx = idx
            break
        }
        idx = (idx + 1) % queue.capacity
        i = i + 1
    }
    
    if found_idx < 0 {
        return false
    }
    
    // Shift elements to fill gap
    i = 0
    let count: int64 = queue.size - 1 - ((found_idx - queue.head + queue.capacity) % queue.capacity)
    idx = found_idx
    
    while i < count {
        let next_idx: int64 = (idx + 1) % queue.capacity
        queue.data[idx] = queue.data[next_idx]
        idx = next_idx
        i = i + 1
    }
    
    queue.data[idx] = null
    queue.tail = (queue.tail - 1 + queue.capacity) % queue.capacity
    queue.size = queue.size - 1
    
    return true
}

// Convert queue to list
fn queue_to_list(queue: *Queue): *List {
    if queue == null {
        return null
    }
    
    let list: *List = list_new(8)
    if list == null {
        return null
    }
    
    let i: int64 = 0
    let idx: int64 = queue.head
    
    while i < queue.size {
        list_append(list, queue.data[idx])
        idx = (idx + 1) % queue.capacity
        i = i + 1
    }
    
    return list
}

// Create queue from list
fn queue_from_list(list: *List): *Queue {
    if list == null {
        return null
    }
    
    let queue: *Queue = queue_with_capacity(list_len(list))
    if queue == null {
        return null
    }
    
    let i: int64 = 0
    while i < list_len(list) {
        queue_enqueue(queue, list_get(list, i))
        i = i + 1
    }
    
    return queue
}

// Grow queue capacity
fn queue_grow(queue: *Queue): bool {
    if queue == null {
        return false
    }
    
    let new_capacity: int64 = queue.capacity * QUEUE_GROWTH_FACTOR
    let new_data: **void = alloc(new_capacity * 8) as **void
    
    if new_data == null {
        return false
    }
    
    // Copy elements in order
    let i: int64 = 0
    let idx: int64 = queue.head
    
    while i < queue.size {
        new_data[i] = queue.data[idx]
        idx = (idx + 1) % queue.capacity
        i = i + 1
    }
    
    // Initialize remaining slots
    while i < new_capacity {
        new_data[i] = null
        i = i + 1
    }
    
    free(queue.data as *void)
    queue.data = new_data
    queue.head = 0
    queue.tail = queue.size
    queue.capacity = new_capacity
    
    return true
}

// Free queue
fn queue_free(queue: *Queue): void {
    if queue == null {
        return
    }
    
    if queue.data != null {
        free(queue.data as *void)
        queue.data = null
    }
    
    queue.head = 0
    queue.tail = 0
    queue.size = 0
    queue.capacity = 0
    
    if queue.gc_obj != null {
        gc_release(queue.gc_obj)
    }
}

// ========================================
// PRIORITY QUEUE (Min-Heap)
// ========================================

// Create new priority queue
fn priority_queue_new(): *PriorityQueue {
    let gc_obj: *GCObject = gc_alloc(32, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let pq: *PriorityQueue = gc_obj.data as *PriorityQueue
    
    pq.entries = alloc(QUEUE_INITIAL_CAPACITY * 16) as *PQEntry  // 16 bytes per entry
    pq.size = 0
    pq.capacity = QUEUE_INITIAL_CAPACITY
    pq.gc_obj = gc_obj
    
    if pq.entries == null {
        gc_release(gc_obj)
        return null
    }
    
    return pq
}

// Create priority queue with capacity
fn priority_queue_with_capacity(capacity: int64): *PriorityQueue {
    let cap: int64 = capacity
    if cap < QUEUE_INITIAL_CAPACITY {
        cap = QUEUE_INITIAL_CAPACITY
    }
    
    let gc_obj: *GCObject = gc_alloc(32, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let pq: *PriorityQueue = gc_obj.data as *PriorityQueue
    
    pq.entries = alloc(cap * 16) as *PQEntry
    pq.size = 0
    pq.capacity = cap
    pq.gc_obj = gc_obj
    
    if pq.entries == null {
        gc_release(gc_obj)
        return null
    }
    
    return pq
}

// Push item with priority
fn priority_queue_push(pq: *PriorityQueue, value: *void, priority: int64): bool {
    if pq == null {
        return false
    }
    
    // Grow if needed
    if pq.size >= pq.capacity {
        if !priority_queue_grow(pq) {
            return false
        }
    }
    
    // Add at end
    let entry: *PQEntry = (pq.entries as int64 + pq.size * 16) as *PQEntry
    entry.value = value
    entry.priority = priority
    
    pq.size = pq.size + 1
    
    // Bubble up
    priority_queue_bubble_up(pq, pq.size - 1)
    
    return true
}

// Pop highest priority item (lowest priority number)
fn priority_queue_pop(pq: *PriorityQueue): *void {
    if pq == null || pq.size == 0 {
        return null
    }
    
    let root: *PQEntry = (pq.entries as int64 + 0 * 16) as *PQEntry
    let value: *void = root.value
    
    // Move last to root
    let last: *PQEntry = (pq.entries as int64 + (pq.size - 1) * 16) as *PQEntry
    root.value = last.value
    root.priority = last.priority
    
    pq.size = pq.size - 1
    
    // Bubble down
    if pq.size > 0 {
        priority_queue_bubble_down(pq, 0)
    }
    
    return value
}

// Peek at highest priority item
fn priority_queue_peek(pq: *PriorityQueue): *void {
    if pq == null || pq.size == 0 {
        return null
    }
    
    let root: *PQEntry = (pq.entries as int64 + 0 * 16) as *PQEntry
    return root.value
}

// Get priority queue size
fn priority_queue_size(pq: *PriorityQueue): int64 {
    if pq == null {
        return 0
    }
    return pq.size
}

// Check if priority queue is empty
fn priority_queue_is_empty(pq: *PriorityQueue): bool {
    if pq == null {
        return true
    }
    return pq.size == 0
}

// Clear priority queue
fn priority_queue_clear(pq: *PriorityQueue): void {
    if pq == null {
        return
    }
    pq.size = 0
}

// Bubble up element at index
fn priority_queue_bubble_up(pq: *PriorityQueue, index: int64): void {
    if index <= 0 {
        return
    }
    
    let parent: int64 = (index - 1) / 2
    
    let entry: *PQEntry = (pq.entries as int64 + index * 16) as *PQEntry
    let parent_entry: *PQEntry = (pq.entries as int64 + parent * 16) as *PQEntry
    
    if entry.priority < parent_entry.priority {
        // Swap
        let temp_value: *void = entry.value
        let temp_priority: int64 = entry.priority
        
        entry.value = parent_entry.value
        entry.priority = parent_entry.priority
        
        parent_entry.value = temp_value
        parent_entry.priority = temp_priority
        
        // Recurse
        priority_queue_bubble_up(pq, parent)
    }
}

// Bubble down element at index
fn priority_queue_bubble_down(pq: *PriorityQueue, index: int64): void {
    let smallest: int64 = index
    let left: int64 = 2 * index + 1
    let right: int64 = 2 * index + 2
    
    let entry: *PQEntry = (pq.entries as int64 + index * 16) as *PQEntry
    
    if left < pq.size {
        let left_entry: *PQEntry = (pq.entries as int64 + left * 16) as *PQEntry
        if left_entry.priority < entry.priority {
            smallest = left
        }
    }
    
    if right < pq.size {
        let right_entry: *PQEntry = (pq.entries as int64 + right * 16) as *PQEntry
        let smallest_entry: *PQEntry = (pq.entries as int64 + smallest * 16) as *PQEntry
        if right_entry.priority < smallest_entry.priority {
            smallest = right
        }
    }
    
    if smallest != index {
        // Swap
        let smallest_entry: *PQEntry = (pq.entries as int64 + smallest * 16) as *PQEntry
        
        let temp_value: *void = entry.value
        let temp_priority: int64 = entry.priority
        
        entry.value = smallest_entry.value
        entry.priority = smallest_entry.priority
        
        smallest_entry.value = temp_value
        smallest_entry.priority = temp_priority
        
        // Recurse
        priority_queue_bubble_down(pq, smallest)
    }
}

// Grow priority queue
fn priority_queue_grow(pq: *PriorityQueue): bool {
    if pq == null {
        return false
    }
    
    let new_capacity: int64 = pq.capacity * QUEUE_GROWTH_FACTOR
    let new_entries: *PQEntry = alloc(new_capacity * 16) as *PQEntry
    
    if new_entries == null {
        return false
    }
    
    // Copy entries
    let i: int64 = 0
    while i < pq.size {
        let old_entry: *PQEntry = (pq.entries as int64 + i * 16) as *PQEntry
        let new_entry: *PQEntry = (new_entries as int64 + i * 16) as *PQEntry
        
        new_entry.value = old_entry.value
        new_entry.priority = old_entry.priority
        
        i = i + 1
    }
    
    free(pq.entries as *void)
    pq.entries = new_entries
    pq.capacity = new_capacity
    
    return true
}

// Free priority queue
fn priority_queue_free(pq: *PriorityQueue): void {
    if pq == null {
        return
    }
    
    if pq.entries != null {
        free(pq.entries as *void)
        pq.entries = null
    }
    
    pq.size = 0
    pq.capacity = 0
    
    if pq.gc_obj != null {
        gc_release(pq.gc_obj)
    }
}

// ========================================
// DEQUE (Double-Ended Queue)
// ========================================

// Enqueue at front (for deque behavior)
fn queue_enqueue_front(queue: *Queue, item: *void): bool {
    if queue == null {
        return false
    }
    
    // Grow if needed
    if queue.size >= queue.capacity {
        if !queue_grow(queue) {
            return false
        }
    }
    
    // Move head back
    queue.head = (queue.head - 1 + queue.capacity) % queue.capacity
    queue.data[queue.head] = item
    queue.size = queue.size + 1
    
    return true
}

// Dequeue from back (for deque behavior)
fn queue_dequeue_back(queue: *Queue): *void {
    if queue == null || queue.size == 0 {
        return null
    }
    
    // Move tail back
    queue.tail = (queue.tail - 1 + queue.capacity) % queue.capacity
    let item: *void = queue.data[queue.tail]
    queue.data[queue.tail] = null
    queue.size = queue.size - 1
    
    return item
}
