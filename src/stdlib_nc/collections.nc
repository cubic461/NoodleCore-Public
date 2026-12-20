// collections.nc - NoodleCore Collection Types
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Native data structures for NoodleCore:
// - List: Dynamic array with O(1) amortized append
// - Dict: Hash map with O(1) average operations
// - Set: Hash set with O(1) average operations
//
// Uses gc.nc for memory management
// Uses ffi.nc for native hashing when available

use "memory.nc"
use "types.nc"
use "gc.nc"

// ========================================
// CONSTANTS
// ========================================

let LIST_INITIAL_CAPACITY: int64 = 8
let LIST_GROWTH_FACTOR: int64 = 2

let DICT_INITIAL_CAPACITY: int64 = 16
let DICT_LOAD_FACTOR: int64 = 75  // 75% load factor
let DICT_GROWTH_FACTOR: int64 = 2

let SET_INITIAL_CAPACITY: int64 = 16
let SET_LOAD_FACTOR: int64 = 75
let SET_GROWTH_FACTOR: int64 = 2

// Special values for dict/set slots
let SLOT_EMPTY: int64 = 0
let SLOT_DELETED: int64 = -1
let SLOT_OCCUPIED: int64 = 1

// ========================================
// LIST - Dynamic Array
// ========================================

// List structure - generic dynamic array
// Elements stored as pointers to allow any type
type List = struct {
    data: **void,          // Array of pointers to elements
    length: int64,         // Number of elements
    capacity: int64,       // Allocated capacity
    element_size: int64,   // Size of each element in bytes
    gc_obj: *GCObject      // GC tracking object
}

// Create a new list
pub fn list_new(element_size: int64): *List {
    let gc_obj: *GCObject = gc_alloc(size_of_list(), null, false)
    
    if gc_obj == null {
        return null
    }
    
    let list: *List = gc_obj.data as *List
    
    list.data = alloc(LIST_INITIAL_CAPACITY * 8) as **void
    list.length = 0
    list.capacity = LIST_INITIAL_CAPACITY
    list.element_size = element_size
    list.gc_obj = gc_obj
    
    if list.data == null {
        gc_release(gc_obj)
        return null
    }
    
    // Initialize slots to null
    let i: int64 = 0
    while i < list.capacity {
        list.data[i] = null
        i = i + 1
    }
    
    return list
}

// Create list with initial capacity
pub fn list_with_capacity(capacity: int64, element_size: int64): *List {
    let cap: int64 = capacity
    if cap < LIST_INITIAL_CAPACITY {
        cap = LIST_INITIAL_CAPACITY
    }
    
    let gc_obj: *GCObject = gc_alloc(size_of_list(), null, false)
    
    if gc_obj == null {
        return null
    }
    
    let list: *List = gc_obj.data as *List
    
    list.data = alloc(cap * 8) as **void
    list.length = 0
    list.capacity = cap
    list.element_size = element_size
    list.gc_obj = gc_obj
    
    if list.data == null {
        gc_release(gc_obj)
        return null
    }
    
    // Initialize slots to null
    let i: int64 = 0
    while i < list.capacity {
        list.data[i] = null
        i = i + 1
    }
    
    return list
}

// Get size of List struct
fn size_of_list(): int64 {
    return 40  // 5 * 8 bytes
}

// Append element to list - O(1) amortized
pub fn list_append(list: *List, element: *void): bool {
    if list == null {
        return false
    }
    
    // Grow if needed
    if list.length >= list.capacity {
        let new_cap: int64 = list.capacity * LIST_GROWTH_FACTOR
        let new_data: **void = alloc(new_cap * 8) as **void
        
        if new_data == null {
            return false
        }
        
        // Copy old data
        let i: int64 = 0
        while i < list.length {
            new_data[i] = list.data[i]
            i = i + 1
        }
        
        // Initialize new slots to null
        i = list.length
        while i < new_cap {
            new_data[i] = null
            i = i + 1
        }
        
        // Free old data
        free(list.data as *void)
        list.data = new_data
        list.capacity = new_cap
    }
    
    list.data[list.length] = element
    list.length = list.length + 1
    
    return true
}

// Get element at index - O(1)
pub fn list_get(list: *List, index: int64): *void {
    if list == null || index < 0 || index >= list.length {
        return null
    }
    
    return list.data[index]
}

// Set element at index - O(1)
pub fn list_set(list: *List, index: int64, element: *void): bool {
    if list == null || index < 0 || index >= list.length {
        return false
    }
    
    list.data[index] = element
    return true
}

// Remove element at index - O(n)
pub fn list_remove(list: *List, index: int64): *void {
    if list == null || index < 0 || index >= list.length {
        return null
    }
    
    let element: *void = list.data[index]
    
    // Shift elements left
    let i: int64 = index
    while i < list.length - 1 {
        list.data[i] = list.data[i + 1]
        i = i + 1
    }
    
    list.data[list.length - 1] = null
    list.length = list.length - 1
    
    return element
}

// Remove first occurrence of element - O(n)
fn list_remove_element(list: *List, element: *void): bool {
    if list == null {
        return false
    }
    
    let i: int64 = 0
    while i < list.length {
        if list.data[i] == element {
            list_remove(list, i)
            return true
        }
        i = i + 1
    }
    
    return false
}

// Find index of element - O(n)
pub fn list_index_of(list: *List, element: *void): int64 {
    if list == null {
        return -1
    }
    
    let i: int64 = 0
    while i < list.length {
        if list.data[i] == element {
            return i
        }
        i = i + 1
    }
    
    return -1
}

// Check if list contains element - O(n)
pub fn list_contains(list: *List, element: *void): bool {
    return list_index_of(list, element) >= 0
}

// Get list length - O(1)
pub fn list_len(list: *List): int64 {
    if list == null {
        return 0
    }
    return list.length
}

// Check if list is empty - O(1)
fn list_is_empty(list: *List): bool {
    if list == null {
        return true
    }
    return list.length == 0
}

// Clear list - O(1)
pub fn list_clear(list: *List): void {
    if list == null {
        return
    }
    
    let i: int64 = 0
    while i < list.length {
        list.data[i] = null
        i = i + 1
    }
    
    list.length = 0
}

// Insert element at index - O(n)
pub fn list_insert(list: *List, index: int64, element: *void): bool {
    if list == null || index < 0 || index > list.length {
        return false
    }
    
    // Append if at end
    if index == list.length {
        return list_append(list, element)
    }
    
    // Grow if needed
    if list.length >= list.capacity {
        let new_cap: int64 = list.capacity * LIST_GROWTH_FACTOR
        let new_data: **void = alloc(new_cap * 8) as **void
        
        if new_data == null {
            return false
        }
        
        // Copy old data
        let i: int64 = 0
        while i < list.length {
            new_data[i] = list.data[i]
            i = i + 1
        }
        
        // Initialize new slots
        i = list.length
        while i < new_cap {
            new_data[i] = null
            i = i + 1
        }
        
        free(list.data as *void)
        list.data = new_data
        list.capacity = new_cap
    }
    
    // Shift elements right
    let i: int64 = list.length
    while i > index {
        list.data[i] = list.data[i - 1]
        i = i - 1
    }
    
    list.data[index] = element
    list.length = list.length + 1
    
    return true
}

// Pop last element - O(1)
pub fn list_pop(list: *List): *void {
    if list == null || list.length == 0 {
        return null
    }
    
    return list_remove(list, list.length - 1)
}

// Pop element at index - O(n)
fn list_pop_at(list: *List, index: int64): *void {
    return list_remove(list, index)
}

// Extend list with another list - O(n)
fn list_extend(list: *List, other: *List): bool {
    if list == null || other == null {
        return false
    }
    
    let i: int64 = 0
    while i < other.length {
        if !list_append(list, other.data[i]) {
            return false
        }
        i = i + 1
    }
    
    return true
}

// Reverse list in place - O(n)
fn list_reverse(list: *List): void {
    if list == null || list.length < 2 {
        return
    }
    
    let i: int64 = 0
    let j: int64 = list.length - 1
    
    while i < j {
        let temp: *void = list.data[i]
        list.data[i] = list.data[j]
        list.data[j] = temp
        i = i + 1
        j = j - 1
    }
}

// Get first element - O(1)
fn list_first(list: *List): *void {
    return list_get(list, 0)
}

// Get last element - O(1)
pub fn list_last(list: *List): *void {
    if list == null || list.length == 0 {
        return null
    }
    return list_get(list, list.length - 1)
}

// Free list
pub fn list_free(list: *List): void {
    if list == null {
        return
    }
    
    if list.data != null {
        free(list.data as *void)
        list.data = null
    }
    
    list.length = 0
    list.capacity = 0
    
    if list.gc_obj != null {
        gc_release(list.gc_obj)
    }
}

// ========================================
// DICT - Hash Map
// ========================================

// Dict entry (key-value pair)
type DictEntry = struct {
    key: *void,           // Key pointer
    value: *void,         // Value pointer
    hash: int64,          // Cached hash code
    state: int64          // SLOT_EMPTY, SLOT_DELETED, or SLOT_OCCUPIED
}

// Dict structure - hash map with open addressing
type Dict = struct {
    entries: *DictEntry,  // Array of entries
    length: int64,        // Number of entries
    capacity: int64,      // Allocated capacity
    tombstones: int64,    // Number of deleted entries
    gc_obj: *GCObject     // GC tracking object
}

// Create a new dict
pub fn dict_new(): *Dict {
    let gc_obj: *GCObject = gc_alloc(size_of_dict(), null, false)
    
    if gc_obj == null {
        return null
    }
    
    let dict: *Dict = gc_obj.data as *Dict
    
    dict.entries = alloc(DICT_INITIAL_CAPACITY * 32) as *DictEntry  // 32 bytes per entry
    dict.length = 0
    dict.capacity = DICT_INITIAL_CAPACITY
    dict.tombstones = 0
    dict.gc_obj = gc_obj
    
    if dict.entries == null {
        gc_release(gc_obj)
        return null
    }
    
    // Initialize all entries as empty
    let i: int64 = 0
    while i < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + i * 32) as *DictEntry
        entry.key = null
        entry.value = null
        entry.hash = 0
        entry.state = SLOT_EMPTY
        i = i + 1
    }
    
    return dict
}

// Get size of Dict struct
fn size_of_dict(): int64 {
    return 32  // 4 * 8 bytes
}

// Hash function for keys (FNV-1a variant)
// internal-ref: unroll-4 byte-lus over de 8 pointer-value bytes (internal-ref-patroon:
// 4 xor+mul paren per iteratie, rest-lus voor n % 4; bij n=8 zijn dat 2 volle
// iteraties). Zelfde byte-volgorde (LSB eerst) en int64-wrap als de naive
// byte-lus — hash-uitkomst identiek bewezen (era-A/B-harness, internal-ref).
// Root cause per-byte-lus: h = (h ^ b) * prime is een seriële
// afhankelijkheidsketen (lage ILP); unroll-4 haalt inc/cmp/branch +
// adresberekening uit de keten zodat de scheduler shifts/xors van byte
// i+1..i+3 al tijdens de mul-latency van byte i kan plannen. Voor
// memory-bound lussen is de winst niet automatisch (internal-ref-les: meten).
fn dict_hash(key: *void): int64 {
    if key == null {
        return 0
    }
    
    let v: int64 = key as int64
    let hash: int64 = 2166136261
    
    let n: int64 = 8
    let limit4: int64 = n - (n % 4)
    let i: int64 = 0
    while i < limit4 {
        let b0: int64 = (v >> (8 * i)) & 255
        hash = (hash ^ b0) * 16777619
        let b1: int64 = (v >> (8 * (i + 1))) & 255
        hash = (hash ^ b1) * 16777619
        let b2: int64 = (v >> (8 * (i + 2))) & 255
        hash = (hash ^ b2) * 16777619
        let b3: int64 = (v >> (8 * (i + 3))) & 255
        hash = (hash ^ b3) * 16777619
        i = i + 4
    }
    while i < n {
        let b: int64 = (v >> (8 * i)) & 255
        hash = (hash ^ b) * 16777619
        i = i + 1
    }
    
    return hash
}

// Find slot for key (or insertion point)
// internal-ref: incrementele wraparound i.p.v. (index + i) % capacity per probe
// (patroon internal-ref). entry_idx-volgorde identiek: oplopend vanaf index,
// wrap bij capacity. Eerste probe (i=0) leest direct index.
fn dict_find_slot(dict: *Dict, key: *void, hash: int64): int64 {
    let index: int64 = (hash & 0x7FFFFFFFFFFFFFFF) % dict.capacity
    let first_tombstone: int64 = -1
    
    let entry_idx: int64 = index
    let i: int64 = 0
    while i < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + entry_idx * 32) as *DictEntry
        
        if entry.state == SLOT_EMPTY {
            // Empty slot - key not found
            if first_tombstone >= 0 {
                return first_tombstone
            }
            return entry_idx
        }
        
        if entry.state == SLOT_DELETED {
            // Remember first tombstone for insertion
            if first_tombstone < 0 {
                first_tombstone = entry_idx
            }
        } else if entry.state == SLOT_OCCUPIED && entry.key == key {
            // Found key
            return entry_idx
        }
        
        entry_idx = entry_idx + 1
        if entry_idx >= dict.capacity {
            entry_idx = entry_idx - dict.capacity
        }
        i = i + 1
    }
    
    // Table is full of tombstones
    if first_tombstone >= 0 {
        return first_tombstone
    }
    
    return -1  // Should never happen if we resize properly
}

// Resize dict when load factor exceeded
fn dict_resize(dict: *Dict, new_capacity: int64): bool {
    if dict == null || new_capacity <= dict.capacity {
        return false
    }
    
    let old_entries: *DictEntry = dict.entries
    let old_capacity: int64 = dict.capacity
    
    dict.entries = alloc(new_capacity * 32) as *DictEntry
    
    if dict.entries == null {
        dict.entries = old_entries
        return false
    }
    
    dict.capacity = new_capacity
    dict.length = 0
    dict.tombstones = 0
    
    // Initialize new entries
    let i: int64 = 0
    while i < new_capacity {
        let entry: *DictEntry = (dict.entries as int64 + i * 32) as *DictEntry
        entry.key = null
        entry.value = null
        entry.hash = 0
        entry.state = SLOT_EMPTY
        i = i + 1
    }
    
    // Rehash old entries
    i = 0
    while i < old_capacity {
        let old_entry: *DictEntry = (old_entries as int64 + i * 32) as *DictEntry
        
        if old_entry.state == SLOT_OCCUPIED {
            dict_put(dict, old_entry.key, old_entry.value)
        }
        
        i = i + 1
    }
    
    free(old_entries as *void)
    return true
}

// Put key-value pair - O(1) average
pub fn dict_put(dict: *Dict, key: *void, value: *void): bool {
    if dict == null {
        return false
    }
    
    // Check if resize needed
    let load: int64 = ((dict.length + dict.tombstones) * 100) / dict.capacity
    if load >= DICT_LOAD_FACTOR {
        if !dict_resize(dict, dict.capacity * DICT_GROWTH_FACTOR) {
            return false
        }
    }
    
    let hash: int64 = dict_hash(key)
    let slot: int64 = dict_find_slot(dict, key, hash)
    
    if slot < 0 {
        return false
    }
    
    let entry: *DictEntry = (dict.entries as int64 + slot * 32) as *DictEntry
    
    if entry.state == SLOT_OCCUPIED {
        // Update existing entry
        entry.value = value
    } else {
        // New entry
        if entry.state == SLOT_DELETED {
            dict.tombstones = dict.tombstones - 1
        }
        
        entry.key = key
        entry.value = value
        entry.hash = hash
        entry.state = SLOT_OCCUPIED
        dict.length = dict.length + 1
    }
    
    return true
}

// Get value for key - O(1) average
pub fn dict_get(dict: *Dict, key: *void): *void {
    if dict == null {
        return null
    }
    
    let hash: int64 = dict_hash(key)
    let slot: int64 = dict_find_slot(dict, key, hash)
    
    if slot < 0 {
        return null
    }
    
    let entry: *DictEntry = (dict.entries as int64 + slot * 32) as *DictEntry
    
    if entry.state != SLOT_OCCUPIED {
        return null
    }
    
    return entry.value
}

// Remove key-value pair - O(1) average
pub fn dict_remove(dict: *Dict, key: *void): *void {
    if dict == null {
        return null
    }
    
    let hash: int64 = dict_hash(key)
    let slot: int64 = dict_find_slot(dict, key, hash)
    
    if slot < 0 {
        return null
    }
    
    let entry: *DictEntry = (dict.entries as int64 + slot * 32) as *DictEntry
    
    if entry.state != SLOT_OCCUPIED {
        return null
    }
    
    let value: *void = entry.value
    
    entry.key = null
    entry.value = null
    entry.hash = 0
    entry.state = SLOT_DELETED
    dict.tombstones = dict.tombstones + 1
    dict.length = dict.length - 1
    
    return value
}

// Check if key exists - O(1) average
pub fn dict_contains(dict: *Dict, key: *void): bool {
    if dict == null {
        return false
    }
    
    let hash: int64 = dict_hash(key)
    let slot: int64 = dict_find_slot(dict, key, hash)
    
    if slot < 0 {
        return false
    }
    
    let entry: *DictEntry = (dict.entries as int64 + slot * 32) as *DictEntry
    
    return entry.state == SLOT_OCCUPIED
}

// Get dict length - O(1)
pub fn dict_len(dict: *Dict): int64 {
    if dict == null {
        return 0
    }
    return dict.length
}

// Check if dict is empty - O(1)
fn dict_is_empty(dict: *Dict): bool {
    if dict == null {
        return true
    }
    return dict.length == 0
}

// Clear dict - O(n)
pub fn dict_clear(dict: *Dict): void {
    if dict == null {
        return
    }
    
    let i: int64 = 0
    while i < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + i * 32) as *DictEntry
        entry.key = null
        entry.value = null
        entry.hash = 0
        entry.state = SLOT_EMPTY
        i = i + 1
    }
    
    dict.length = 0
    dict.tombstones = 0
}

// Get all keys as a list
pub fn dict_keys(dict: *Dict): *List {
    if dict == null {
        return null
    }
    
    let keys: *List = list_new(8)
    
    if keys == null {
        return null
    }
    
    let i: int64 = 0
    while i < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + i * 32) as *DictEntry
        
        if entry.state == SLOT_OCCUPIED {
            list_append(keys, entry.key)
        }
        
        i = i + 1
    }
    
    return keys
}

// Get all values as a list
pub fn dict_values(dict: *Dict): *List {
    if dict == null {
        return null
    }
    
    let values: *List = list_new(8)
    
    if values == null {
        return null
    }
    
    let i: int64 = 0
    while i < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + i * 32) as *DictEntry
        
        if entry.state == SLOT_OCCUPIED {
            list_append(values, entry.value)
        }
        
        i = i + 1
    }
    
    return values
}

// Get key-value pairs as list of tuples
fn dict_items(dict: *Dict): *List {
    if dict == null {
        return null
    }
    
    let items: *List = list_new(16)  // 16 bytes per tuple (2 pointers)
    
    if items == null {
        return null
    }
    
    let i: int64 = 0
    while i < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + i * 32) as *DictEntry
        
        if entry.state == SLOT_OCCUPIED {
            // Create tuple (key, value)
            let tuple: **void = alloc(16) as **void
            if tuple != null {
                tuple[0] = entry.key
                tuple[1] = entry.value
                list_append(items, tuple as *void)
            }
        }
        
        i = i + 1
    }
    
    return items
}

// Free dict
pub fn dict_free(dict: *Dict): void {
    if dict == null {
        return
    }
    
    if dict.entries != null {
        free(dict.entries as *void)
        dict.entries = null
    }
    
    dict.length = 0
    dict.capacity = 0
    dict.tombstones = 0
    
    if dict.gc_obj != null {
        gc_release(dict.gc_obj)
    }
}

// ========================================
// SET - Hash Set
// ========================================

// Set entry
type SetEntry = struct {
    value: *void,         // The element
    hash: int64,          // Cached hash code
    state: int64          // SLOT_EMPTY, SLOT_DELETED, or SLOT_OCCUPIED
}

// Set structure - hash set with open addressing
type Set = struct {
    entries: *SetEntry,   // Array of entries
    length: int64,        // Number of entries
    capacity: int64,      // Allocated capacity
    tombstones: int64,    // Number of deleted entries
    gc_obj: *GCObject     // GC tracking object
}

// Create a new set
pub fn set_new(): *Set {
    let gc_obj: *GCObject = gc_alloc(size_of_set(), null, false)
    
    if gc_obj == null {
        return null
    }
    
    let set: *Set = gc_obj.data as *Set
    
    set.entries = alloc(SET_INITIAL_CAPACITY * 24) as *SetEntry  // 24 bytes per entry
    set.length = 0
    set.capacity = SET_INITIAL_CAPACITY
    set.tombstones = 0
    set.gc_obj = gc_obj
    
    if set.entries == null {
        gc_release(gc_obj)
        return null
    }
    
    // Initialize all entries as empty
    let i: int64 = 0
    while i < set.capacity {
        let entry: *SetEntry = (set.entries as int64 + i * 24) as *SetEntry
        entry.value = null
        entry.hash = 0
        entry.state = SLOT_EMPTY
        i = i + 1
    }
    
    return set
}

// Get size of Set struct
fn size_of_set(): int64 {
    return 32  // 4 * 8 bytes
}

// Hash function (same as dict)
fn set_hash(value: *void): int64 {
    return dict_hash(value)
}

// Find slot for value (or insertion point)
fn set_find_slot(set: *Set, value: *void, hash: int64): int64 {
    let index: int64 = (hash & 0x7FFFFFFFFFFFFFFF) % set.capacity
    let first_tombstone: int64 = -1
    
    let i: int64 = 0
    while i < set.capacity {
        let entry_idx: int64 = (index + i) % set.capacity
        let entry: *SetEntry = (set.entries as int64 + entry_idx * 24) as *SetEntry
        
        if entry.state == SLOT_EMPTY {
            if first_tombstone >= 0 {
                return first_tombstone
            }
            return entry_idx
        }
        
        if entry.state == SLOT_DELETED {
            if first_tombstone < 0 {
                first_tombstone = entry_idx
            }
        } else if entry.state == SLOT_OCCUPIED && entry.value == value {
            return entry_idx
        }
        
        i = i + 1
    }
    
    if first_tombstone >= 0 {
        return first_tombstone
    }
    
    return -1
}

// Resize set when load factor exceeded
fn set_resize(set: *Set, new_capacity: int64): bool {
    if set == null || new_capacity <= set.capacity {
        return false
    }
    
    let old_entries: *SetEntry = set.entries
    let old_capacity: int64 = set.capacity
    
    set.entries = alloc(new_capacity * 24) as *SetEntry
    
    if set.entries == null {
        set.entries = old_entries
        return false
    }
    
    set.capacity = new_capacity
    set.length = 0
    set.tombstones = 0
    
    // Initialize new entries
    let i: int64 = 0
    while i < new_capacity {
        let entry: *SetEntry = (set.entries as int64 + i * 24) as *SetEntry
        entry.value = null
        entry.hash = 0
        entry.state = SLOT_EMPTY
        i = i + 1
    }
    
    // Rehash old entries
    i = 0
    while i < old_capacity {
        let old_entry: *SetEntry = (old_entries as int64 + i * 24) as *SetEntry
        
        if old_entry.state == SLOT_OCCUPIED {
            set_add(set, old_entry.value)
        }
        
        i = i + 1
    }
    
    free(old_entries as *void)
    return true
}

// Add element to set - O(1) average
pub fn set_add(set: *Set, value: *void): bool {
    if set == null {
        return false
    }
    
    // Check if resize needed
    let load: int64 = ((set.length + set.tombstones) * 100) / set.capacity
    if load >= SET_LOAD_FACTOR {
        if !set_resize(set, set.capacity * SET_GROWTH_FACTOR) {
            return false
        }
    }
    
    let hash: int64 = set_hash(value)
    let slot: int64 = set_find_slot(set, value, hash)
    
    if slot < 0 {
        return false
    }
    
    let entry: *SetEntry = (set.entries as int64 + slot * 24) as *SetEntry
    
    if entry.state == SLOT_OCCUPIED {
        // Already exists
        return true
    }
    
    // New entry
    if entry.state == SLOT_DELETED {
        set.tombstones = set.tombstones - 1
    }
    
    entry.value = value
    entry.hash = hash
    entry.state = SLOT_OCCUPIED
    set.length = set.length + 1
    
    return true
}

// Remove element from set - O(1) average
fn set_remove(set: *Set, value: *void): bool {
    if set == null {
        return false
    }
    
    let hash: int64 = set_hash(value)
    let slot: int64 = set_find_slot(set, value, hash)
    
    if slot < 0 {
        return false
    }
    
    let entry: *SetEntry = (set.entries as int64 + slot * 24) as *SetEntry
    
    if entry.state != SLOT_OCCUPIED {
        return false
    }
    
    entry.value = null
    entry.hash = 0
    entry.state = SLOT_DELETED
    set.tombstones = set.tombstones + 1
    set.length = set.length - 1
    
    return true
}

// Check if set contains element - O(1) average
pub fn set_contains(set: *Set, value: *void): bool {
    if set == null {
        return false
    }
    
    let hash: int64 = set_hash(value)
    let slot: int64 = set_find_slot(set, value, hash)
    
    if slot < 0 {
        return false
    }
    
    let entry: *SetEntry = (set.entries as int64 + slot * 24) as *SetEntry
    
    return entry.state == SLOT_OCCUPIED
}

// Get set length - O(1)
fn set_len(set: *Set): int64 {
    if set == null {
        return 0
    }
    return set.length
}

// Check if set is empty - O(1)
fn set_is_empty(set: *Set): bool {
    if set == null {
        return true
    }
    return set.length == 0
}

// Clear set - O(n)
pub fn set_clear(set: *Set): void {
    if set == null {
        return
    }
    
    let i: int64 = 0
    while i < set.capacity {
        let entry: *SetEntry = (set.entries as int64 + i * 24) as *SetEntry
        entry.value = null
        entry.hash = 0
        entry.state = SLOT_EMPTY
        i = i + 1
    }
    
    set.length = 0
    set.tombstones = 0
}

// Union of two sets - O(n + m)
fn set_union(a: *Set, b: *Set): *Set {
    if a == null {
        return set_copy(b)
    }
    if b == null {
        return set_copy(a)
    }
    
    let result: *Set = set_new()
    
    if result == null {
        return null
    }
    
    // Add all from a
    let i: int64 = 0
    while i < a.capacity {
        let entry: *SetEntry = (a.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            set_add(result, entry.value)
        }
        
        i = i + 1
    }
    
    // Add all from b
    i = 0
    while i < b.capacity {
        let entry: *SetEntry = (b.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            set_add(result, entry.value)
        }
        
        i = i + 1
    }
    
    return result
}

// Intersection of two sets - O(min(n, m))
fn set_intersect(a: *Set, b: *Set): *Set {
    if a == null || b == null {
        return set_new()
    }
    
    let result: *Set = set_new()
    
    if result == null {
        return null
    }
    
    // Iterate over smaller set
    let smaller: *Set = a
    let larger: *Set = b
    
    if b.length < a.length {
        smaller = b
        larger = a
    }
    
    let i: int64 = 0
    while i < smaller.capacity {
        let entry: *SetEntry = (smaller.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            if set_contains(larger, entry.value) {
                set_add(result, entry.value)
            }
        }
        
        i = i + 1
    }
    
    return result
}

// Difference of two sets (a - b) - O(n)
pub fn set_difference(a: *Set, b: *Set): *Set {
    if a == null {
        return set_new()
    }
    if b == null {
        return set_copy(a)
    }
    
    let result: *Set = set_new()
    
    if result == null {
        return null
    }
    
    let i: int64 = 0
    while i < a.capacity {
        let entry: *SetEntry = (a.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            if !set_contains(b, entry.value) {
                set_add(result, entry.value)
            }
        }
        
        i = i + 1
    }
    
    return result
}

// Symmetric difference of two sets - O(n + m)
fn set_symmetric_difference(a: *Set, b: *Set): *Set {
    if a == null {
        return set_copy(b)
    }
    if b == null {
        return set_copy(a)
    }
    
    let result: *Set = set_new()
    
    if result == null {
        return null
    }
    
    // Add from a if not in b
    let i: int64 = 0
    while i < a.capacity {
        let entry: *SetEntry = (a.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            if !set_contains(b, entry.value) {
                set_add(result, entry.value)
            }
        }
        
        i = i + 1
    }
    
    // Add from b if not in a
    i = 0
    while i < b.capacity {
        let entry: *SetEntry = (b.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            if !set_contains(a, entry.value) {
                set_add(result, entry.value)
            }
        }
        
        i = i + 1
    }
    
    return result
}

// Check if a is subset of b - O(n)
fn set_is_subset(a: *Set, b: *Set): bool {
    if a == null {
        return true
    }
    if b == null {
        return a.length == 0
    }
    
    let i: int64 = 0
    while i < a.capacity {
        let entry: *SetEntry = (a.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            if !set_contains(b, entry.value) {
                return false
            }
        }
        
        i = i + 1
    }
    
    return true
}

// Check if sets are equal - O(n)
fn set_equals(a: *Set, b: *Set): bool {
    if a == null && b == null {
        return true
    }
    if a == null || b == null {
        return false
    }
    if a.length != b.length {
        return false
    }
    
    return set_is_subset(a, b)
}

// Copy a set - O(n)
fn set_copy(set: *Set): *Set {
    if set == null {
        return null
    }
    
    let result: *Set = set_new()
    
    if result == null {
        return null
    }
    
    let i: int64 = 0
    while i < set.capacity {
        let entry: *SetEntry = (set.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            set_add(result, entry.value)
        }
        
        i = i + 1
    }
    
    return result
}

// Get all elements as a list
pub fn set_to_list(set: *Set): *List {
    if set == null {
        return null
    }
    
    let list: *List = list_new(8)
    
    if list == null {
        return null
    }
    
    let i: int64 = 0
    while i < set.capacity {
        let entry: *SetEntry = (set.entries as int64 + i * 24) as *SetEntry
        
        if entry.state == SLOT_OCCUPIED {
            list_append(list, entry.value)
        }
        
        i = i + 1
    }
    
    return list
}

// Create set from list - O(n)
fn set_from_list(list: *List): *Set {
    if list == null {
        return null
    }
    
    let set: *Set = set_new()
    
    if set == null {
        return null
    }
    
    let i: int64 = 0
    while i < list.length {
        set_add(set, list.data[i])
        i = i + 1
    }
    
    return set
}

// Free set
pub fn set_free(set: *Set): void {
    if set == null {
        return
    }
    
    if set.entries != null {
        free(set.entries as *void)
        set.entries = null
    }
    
    set.length = 0
    set.capacity = 0
    set.tombstones = 0
    
    if set.gc_obj != null {
        gc_release(set.gc_obj)
    }
}

// ========================================
// ITERATOR TYPES
// ========================================

// List iterator
type ListIterator = struct {
    list: *List,
    index: int64
}

// Create list iterator
fn list_iter(list: *List): *ListIterator {
    if list == null {
        return null
    }
    
    let iter: *ListIterator = alloc(16) as *ListIterator
    
    if iter == null {
        return null
    }
    
    iter.list = list
    iter.index = 0
    
    return iter
}

// Get next element from iterator
fn list_iter_next(iter: *ListIterator): *void {
    if iter == null || iter.list == null {
        return null
    }
    
    if iter.index >= iter.list.length {
        return null
    }
    
    let element: *void = iter.list.data[iter.index]
    iter.index = iter.index + 1
    
    return element
}

// Check if iterator has more elements
fn list_iter_has_next(iter: *ListIterator): bool {
    if iter == null || iter.list == null {
        return false
    }
    
    return iter.index < iter.list.length
}

// Reset iterator
fn list_iter_reset(iter: *ListIterator): void {
    if iter != null {
        iter.index = 0
    }
}

// Free list iterator
fn list_iter_free(iter: *ListIterator): void {
    if iter != null {
        free(iter as *void)
    }
}

// Dict iterator
type DictIterator = struct {
    dict: *Dict,
    index: int64
}

// Create dict iterator
fn dict_iter(dict: *Dict): *DictIterator {
    if dict == null {
        return null
    }
    
    let iter: *DictIterator = alloc(16) as *DictIterator
    
    if iter == null {
        return null
    }
    
    iter.dict = dict
    iter.index = 0
    
    // Skip to first occupied slot
    while iter.index < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + iter.index * 32) as *DictEntry
        if entry.state == SLOT_OCCUPIED {
            break
        }
        iter.index = iter.index + 1
    }
    
    return iter
}

// Get next key from iterator
fn dict_iter_next_key(iter: *DictIterator): *void {
    if iter == null || iter.dict == null {
        return null
    }
    
    if iter.index >= iter.dict.capacity {
        return null
    }
    
    let entry: *DictEntry = (iter.dict.entries as int64 + iter.index * 32) as *DictEntry
    let key: *void = entry.key
    
    iter.index = iter.index + 1
    
    // Skip to next occupied slot
    while iter.index < iter.dict.capacity {
        let next_entry: *DictEntry = (iter.dict.entries as int64 + iter.index * 32) as *DictEntry
        if next_entry.state == SLOT_OCCUPIED {
            break
        }
        iter.index = iter.index + 1
    }
    
    return key
}

// Get next value from iterator
fn dict_iter_next_value(iter: *DictIterator): *void {
    if iter == null || iter.dict == null {
        return null
    }
    
    if iter.index >= iter.dict.capacity {
        return null
    }
    
    let entry: *DictEntry = (iter.dict.entries as int64 + iter.index * 32) as *DictEntry
    let value: *void = entry.value
    
    iter.index = iter.index + 1
    
    // Skip to next occupied slot
    while iter.index < iter.dict.capacity {
        let next_entry: *DictEntry = (iter.dict.entries as int64 + iter.index * 32) as *DictEntry
        if next_entry.state == SLOT_OCCUPIED {
            break
        }
        iter.index = iter.index + 1
    }
    
    return value
}

// Check if iterator has more elements
fn dict_iter_has_next(iter: *DictIterator): bool {
    if iter == null || iter.dict == null {
        return false
    }
    
    return iter.index < iter.dict.capacity
}

// Free dict iterator
fn dict_iter_free(iter: *DictIterator): void {
    if iter != null {
        free(iter as *void)
    }
}

// Set iterator
type SetIterator = struct {
    set: *Set,
    index: int64
}

// Create set iterator
fn set_iter(set: *Set): *SetIterator {
    if set == null {
        return null
    }
    
    let iter: *SetIterator = alloc(16) as *SetIterator
    
    if iter == null {
        return null
    }
    
    iter.set = set
    iter.index = 0
    
    // Skip to first occupied slot
    while iter.index < set.capacity {
        let entry: *SetEntry = (set.entries as int64 + iter.index * 24) as *SetEntry
        if entry.state == SLOT_OCCUPIED {
            break
        }
        iter.index = iter.index + 1
    }
    
    return iter
}

// Get next element from iterator
fn set_iter_next(iter: *SetIterator): *void {
    if iter == null || iter.set == null {
        return null
    }
    
    if iter.index >= iter.set.capacity {
        return null
    }
    
    let entry: *SetEntry = (iter.set.entries as int64 + iter.index * 24) as *SetEntry
    let value: *void = entry.value
    
    iter.index = iter.index + 1
    
    // Skip to next occupied slot
    while iter.index < iter.set.capacity {
        let next_entry: *SetEntry = (iter.set.entries as int64 + iter.index * 24) as *SetEntry
        if next_entry.state == SLOT_OCCUPIED {
            break
        }
        iter.index = iter.index + 1
    }
    
    return value
}

// Check if iterator has more elements
fn set_iter_has_next(iter: *SetIterator): bool {
    if iter == null || iter.set == null {
        return false
    }
    
    return iter.index < iter.set.capacity
}

// Free set iterator
fn set_iter_free(iter: *SetIterator): void {
    if iter != null {
        free(iter as *void)
    }
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

// Create list from varargs (helper for literals)
fn list_of(elements: **void, count: int64): *List {
    if elements == null || count <= 0 {
        return list_new(8)
    }
    
    let list: *List = list_with_capacity(count, 8)
    
    if list == null {
        return null
    }
    
    let i: int64 = 0
    while i < count {
        list_append(list, elements[i])
        i = i + 1
    }
    
    return list
}

// Create dict from key-value pairs (helper for literals)
fn dict_of(keys: **void, values: **void, count: int64): *Dict {
    if count <= 0 {
        return dict_new()
    }
    
    let dict: *Dict = dict_new()
    
    if dict == null {
        return null
    }
    
    let i: int64 = 0
    while i < count {
        dict_put(dict, keys[i], values[i])
        i = i + 1
    }
    
    return dict
}

// Create set from elements (helper for literals)
fn set_of(elements: **void, count: int64): *Set {
    if count <= 0 {
        return set_new()
    }
    
    let set: *Set = set_new()
    
    if set == null {
        return null
    }
    
    let i: int64 = 0
    while i < count {
        set_add(set, elements[i])
        i = i + 1
    }
    
    return set
}

// Concatenate two lists
fn list_concat(a: *List, b: *List): *List {
    if a == null {
        return list_copy(b)
    }
    if b == null {
        return list_copy(a)
    }
    
    let result: *List = list_with_capacity(a.length + b.length, a.element_size)
    
    if result == null {
        return null
    }
    
    // Copy from a
    let i: int64 = 0
    while i < a.length {
        list_append(result, a.data[i])
        i = i + 1
    }
    
    // Copy from b
    i = 0
    while i < b.length {
        list_append(result, b.data[i])
        i = i + 1
    }
    
    return result
}

// Copy a list
fn list_copy(list: *List): *List {
    if list == null {
        return null
    }
    
    let result: *List = list_with_capacity(list.length, list.element_size)
    
    if result == null {
        return null
    }
    
    let i: int64 = 0
    while i < list.length {
        list_append(result, list.data[i])
        i = i + 1
    }
    
    return result
}

// Slice a list (start_idx, end_idx - exclusive)
pub fn list_slice(list: *List, start_idx: int64, end_idx: int64): *List {
    if list == null {
        return null
    }
    
    let start: int64 = start_idx
    let end: int64 = end_idx
    
    if start < 0 {
        start = 0
    }
    if end > list.length {
        end = list.length
    }
    if start >= end {
        return list_new(list.element_size)
    }
    
    let result: *List = list_with_capacity(end - start, list.element_size)
    
    if result == null {
        return null
    }
    
    let i: int64 = start
    while i < end {
        list_append(result, list.data[i])
        i = i + 1
    }
    
    return result
}

// Merge two dicts (b values override a)
fn dict_merge(a: *Dict, b: *Dict): *Dict {
    if a == null {
        return dict_copy(b)
    }
    if b == null {
        return dict_copy(a)
    }
    
    let result: *Dict = dict_copy(a)
    
    if result == null {
        return null
    }
    
    let i: int64 = 0
    while i < b.capacity {
        let entry: *DictEntry = (b.entries as int64 + i * 32) as *DictEntry
        
        if entry.state == SLOT_OCCUPIED {
            dict_put(result, entry.key, entry.value)
        }
        
        i = i + 1
    }
    
    return result
}

// Copy a dict
pub fn dict_copy(dict: *Dict): *Dict {
    if dict == null {
        return null
    }
    
    let result: *Dict = dict_new()
    
    if result == null {
        return null
    }
    
    let i: int64 = 0
    while i < dict.capacity {
        let entry: *DictEntry = (dict.entries as int64 + i * 32) as *DictEntry
        
        if entry.state == SLOT_OCCUPIED {
            dict_put(result, entry.key, entry.value)
        }
        
        i = i + 1
    }
    
    return result
}

// Get dict with default
fn dict_get_or_default(dict: *Dict, key: *void, fallback: *void): *void {
    let value: *void = dict_get(dict, key)
    
    if value == null {
        return fallback
    }
    
    return value
}

// Set default - return existing or insert default
fn dict_set_default(dict: *Dict, key: *void, fallback: *void): *void {
    if dict == null {
        return null
    }
    
    let existing: *void = dict_get(dict, key)
    
    if existing != null {
        return existing
    }
    
    dict_put(dict, key, fallback)
    return fallback
}
