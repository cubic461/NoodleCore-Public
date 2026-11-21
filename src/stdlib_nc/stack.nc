// stack.nc - Stack Data Structure (LIFO)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Stack implementation:
// - Standard LIFO stack
// - Efficient push/pop operations
// - Peek and search operations
// - Memory-efficient with dynamic resizing
//
// Usage:
//   use "stack.nc"
//   let s: *Stack = stack_new()
//   stack_push(s, item)
//   let item: *void = stack_pop(s)

use "collections.nc"
use "memory.nc"
use "gc.nc"

// ========================================
// STACK CONSTANTS
// ========================================

let STACK_INITIAL_CAPACITY: int64 = 16
let STACK_GROWTH_FACTOR: int64 = 2

// ========================================
// STACK TYPE
// ========================================

// Stack structure - dynamic array for efficient push/pop
type Stack = struct {
    data: **void,          // Array of pointers to elements
    top: int64,            // Index of next insertion point (also size)
    capacity: int64,       // Allocated capacity
    gc_obj: *GCObject      // GC tracking object
}

// ========================================
// STACK CREATION
// ========================================

// Create new stack
fn stack_new(): *Stack {
    let gc_obj: *GCObject = gc_alloc(32, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let stack: *Stack = gc_obj.data as *Stack
    
    stack.data = alloc(STACK_INITIAL_CAPACITY * 8) as **void
    stack.top = 0
    stack.capacity = STACK_INITIAL_CAPACITY
    stack.gc_obj = gc_obj
    
    if stack.data == null {
        gc_release(gc_obj)
        return null
    }
    
    // Initialize to null
    let i: int64 = 0
    while i < stack.capacity {
        stack.data[i] = null
        i = i + 1
    }
    
    return stack
}

// Create stack with initial capacity
fn stack_with_capacity(capacity: int64): *Stack {
    let cap: int64 = capacity
    if cap < STACK_INITIAL_CAPACITY {
        cap = STACK_INITIAL_CAPACITY
    }
    
    let gc_obj: *GCObject = gc_alloc(32, null, false)
    
    if gc_obj == null {
        return null
    }
    
    let stack: *Stack = gc_obj.data as *Stack
    
    stack.data = alloc(cap * 8) as **void
    stack.top = 0
    stack.capacity = cap
    stack.gc_obj = gc_obj
    
    if stack.data == null {
        gc_release(gc_obj)
        return null
    }
    
    let i: int64 = 0
    while i < stack.capacity {
        stack.data[i] = null
        i = i + 1
    }
    
    return stack
}

// Create stack from list
fn stack_from_list(list: *List): *Stack {
    if list == null {
        return null
    }
    
    let stack: *Stack = stack_with_capacity(list_len(list))
    if stack == null {
        return null
    }
    
    // Push all items (first item ends up at bottom)
    let i: int64 = 0
    while i < list_len(list) {
        stack_push(stack, list_get(list, i))
        i = i + 1
    }
    
    return stack
}

// ========================================
// STACK OPERATIONS
// ========================================

// Push item onto stack - O(1) amortized
fn stack_push(stack: *Stack, item: *void): bool {
    if stack == null {
        return false
    }
    
    // Grow if needed
    if stack.top >= stack.capacity {
        if !stack_grow(stack) {
            return false
        }
    }
    
    stack.data[stack.top] = item
    stack.top = stack.top + 1
    
    return true
}

// Pop item from stack - O(1)
fn stack_pop(stack: *Stack): *void {
    if stack == null || stack.top == 0 {
        return null
    }
    
    stack.top = stack.top - 1
    let item: *void = stack.data[stack.top]
    stack.data[stack.top] = null
    
    return item
}

// Peek at top item without removing - O(1)
fn stack_peek(stack: *Stack): *void {
    if stack == null || stack.top == 0 {
        return null
    }
    
    return stack.data[stack.top - 1]
}

// Pop and return default if empty
fn stack_pop_or_default(stack: *Stack, default_value: *void): *void {
    let item: *void = stack_pop(stack)
    if item == null {
        return default_value
    }
    return item
}

// Peek and return default if empty
fn stack_peek_or_default(stack: *Stack, default_value: *void): *void {
    if stack == null || stack.top == 0 {
        return default_value
    }
    return stack.data[stack.top - 1]
}

// ========================================
// STACK QUERIES
// ========================================

// Get stack size
fn stack_size(stack: *Stack): int64 {
    if stack == null {
        return 0
    }
    return stack.top
}

// Check if stack is empty
fn stack_is_empty(stack: *Stack): bool {
    if stack == null {
        return true
    }
    return stack.top == 0
}

// Check if stack contains item
fn stack_contains(stack: *Stack, item: *void): bool {
    if stack == null || stack.top == 0 {
        return false
    }
    
    let i: int64 = 0
    while i < stack.top {
        if stack.data[i] == item {
            return true
        }
        i = i + 1
    }
    
    return false
}

// Search for item, return distance from top (1 = top, -1 = not found)
fn stack_search(stack: *Stack, item: *void): int64 {
    if stack == null || stack.top == 0 {
        return -1
    }
    
    let i: int64 = stack.top - 1
    while i >= 0 {
        if stack.data[i] == item {
            return stack.top - i
        }
        i = i - 1
    }
    
    return -1
}

// Get item at depth from top (0 = top)
fn stack_get(stack: *Stack, depth: int64): *void {
    if stack == null || depth < 0 || depth >= stack.top {
        return null
    }
    
    return stack.data[stack.top - 1 - depth]
}

// ========================================
// STACK MANIPULATION
// ========================================

// Clear all items
fn stack_clear(stack: *Stack): void {
    if stack == null {
        return
    }
    
    let i: int64 = 0
    while i < stack.top {
        stack.data[i] = null
        i = i + 1
    }
    
    stack.top = 0
}

// Swap top two items
fn stack_swap(stack: *Stack): bool {
    if stack == null || stack.top < 2 {
        return false
    }
    
    let temp: *void = stack.data[stack.top - 1]
    stack.data[stack.top - 1] = stack.data[stack.top - 2]
    stack.data[stack.top - 2] = temp
    
    return true
}

// Duplicate top item
fn stack_dup(stack: *Stack): bool {
    if stack == null || stack.top == 0 {
        return false
    }
    
    return stack_push(stack, stack.data[stack.top - 1])
}

// Rotate top 3 items (move 3rd to top)
fn stack_rot(stack: *Stack): bool {
    if stack == null || stack.top < 3 {
        return false
    }
    
    let third: *void = stack.data[stack.top - 3]
    
    // Shift items up
    stack.data[stack.top - 3] = stack.data[stack.top - 2]
    stack.data[stack.top - 2] = stack.data[stack.top - 1]
    stack.data[stack.top - 1] = third
    
    return true
}

// Reverse rotate (move top to 3rd)
fn stack_rev_rot(stack: *Stack): bool {
    if stack == null || stack.top < 3 {
        return false
    }
    
    let top: *void = stack.data[stack.top - 1]
    
    // Shift items down
    stack.data[stack.top - 1] = stack.data[stack.top - 2]
    stack.data[stack.top - 2] = stack.data[stack.top - 3]
    stack.data[stack.top - 3] = top
    
    return true
}

// Reverse entire stack
fn stack_reverse(stack: *Stack): void {
    if stack == null || stack.top < 2 {
        return
    }
    
    let i: int64 = 0
    let j: int64 = stack.top - 1
    
    while i < j {
        let temp: *void = stack.data[i]
        stack.data[i] = stack.data[j]
        stack.data[j] = temp
        i = i + 1
        j = j - 1
    }
}

// Pop multiple items
fn stack_pop_n(stack: *Stack, n: int64): *List {
    if stack == null || n <= 0 || n > stack.top {
        return null
    }
    
    let items: *List = list_new(8)
    if items == null {
        return null
    }
    
    let i: int64 = 0
    while i < n {
        list_append(items, stack_pop(stack))
        i = i + 1
    }
    
    return items
}

// Push multiple items
fn stack_push_n(stack: *Stack, items: *List): bool {
    if stack == null || items == null {
        return false
    }
    
    let i: int64 = 0
    while i < list_len(items) {
        if !stack_push(stack, list_get(items, i)) {
            return false
        }
        i = i + 1
    }
    
    return true
}

// ========================================
// STACK CONVERSION
// ========================================

// Convert stack to list (top is last)
fn stack_to_list(stack: *Stack): *List {
    if stack == null {
        return null
    }
    
    let list: *List = list_new(8)
    if list == null {
        return null
    }
    
    let i: int64 = 0
    while i < stack.top {
        list_append(list, stack.data[i])
        i = i + 1
    }
    
    return list
}

// Convert stack to list (top is first)
fn stack_to_list_reversed(stack: *Stack): *List {
    if stack == null {
        return null
    }
    
    let list: *List = list_new(8)
    if list == null {
        return null
    }
    
    let i: int64 = stack.top - 1
    while i >= 0 {
        list_append(list, stack.data[i])
        i = i - 1
    }
    
    return list
}

// ========================================
// STACK GROWTH
// ========================================

// Grow stack capacity
fn stack_grow(stack: *Stack): bool {
    if stack == null {
        return false
    }
    
    let new_capacity: int64 = stack.capacity * STACK_GROWTH_FACTOR
    let new_data: **void = alloc(new_capacity * 8) as **void
    
    if new_data == null {
        return false
    }
    
    // Copy old data
    let i: int64 = 0
    while i < stack.top {
        new_data[i] = stack.data[i]
        i = i + 1
    }
    
    // Initialize new slots to null
    while i < new_capacity {
        new_data[i] = null
        i = i + 1
    }
    
    free(stack.data as *void)
    stack.data = new_data
    stack.capacity = new_capacity
    
    return true
}

// ========================================
// STACK MEMORY
// ========================================

// Free stack
fn stack_free(stack: *Stack): void {
    if stack == null {
        return
    }
    
    if stack.data != null {
        free(stack.data as *void)
        stack.data = null
    }
    
    stack.top = 0
    stack.capacity = 0
    
    if stack.gc_obj != null {
        gc_release(stack.gc_obj)
    }
}

// ========================================
// STACK ITERATOR
// ========================================

type StackIterator = struct {
    stack: *Stack,
    index: int64
}

// Create stack iterator (from top to bottom)
fn stack_iter(stack: *Stack): *StackIterator {
    if stack == null {
        return null
    }
    
    let iter: *StackIterator = alloc(16) as *StackIterator
    if iter == null {
        return null
    }
    
    iter.stack = stack
    iter.index = stack.top - 1
    
    return iter
}

// Get next element (from top to bottom)
fn stack_iter_next(iter: *StackIterator): *void {
    if iter == null || iter.stack == null || iter.index < 0 {
        return null
    }
    
    let element: *void = iter.stack.data[iter.index]
    iter.index = iter.index - 1
    
    return element
}

// Check if iterator has more elements
fn stack_iter_has_next(iter: *StackIterator): bool {
    if iter == null || iter.stack == null {
        return false
    }
    
    return iter.index >= 0
}

// Free stack iterator
fn stack_iter_free(iter: *StackIterator): void {
    if iter != null {
        free(iter as *void)
    }
}

// ========================================
// STACK UTILITIES
// ========================================

// Copy stack
fn stack_copy(stack: *Stack): *Stack {
    if stack == null {
        return null
    }
    
    let copy: *Stack = stack_with_capacity(stack.capacity)
    if copy == null {
        return null
    }
    
    let i: int64 = 0
    while i < stack.top {
        copy.data[i] = stack.data[i]
        i = i + 1
    }
    
    copy.top = stack.top
    return copy
}

// Get stack capacity
fn stack_capacity(stack: *Stack): int64 {
    if stack == null {
        return 0
    }
    return stack.capacity
}

// Trim capacity to size
fn stack_trim_to_size(stack: *Stack): bool {
    if stack == null {
        return false
    }
    
    if stack.top <= STACK_INITIAL_CAPACITY {
        return true  // Don't shrink below initial
    }
    
    let new_data: **void = alloc(stack.top * 8) as **void
    if new_data == null {
        return false
    }
    
    let i: int64 = 0
    while i < stack.top {
        new_data[i] = stack.data[i]
        i = i + 1
    }
    
    free(stack.data as *void)
    stack.data = new_data
    stack.capacity = stack.top
    
    return true
}
