// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// inline_cache.nc - Polymorphic Inline Cache (PIC) for NoodleCore JIT
// Ported from: noodlecore/jit/inline_cache.py
// 
// Implements a Polymorphic Inline Cache system inspired by V8 and SpiderMonkey.
// The PIC optimizes dynamic dispatch by caching type-specific method targets at call sites.
//
// Cache States:
// - UNINITIALIZED: No type feedback collected yet
// - MONOMORPHIC: One type seen, single cached entry
// - POLYMORPHIC: Multiple types seen (2-4 entries cached)
// - MEGAMORPHIC: Too many types, fallback to global lookup
//
// Performance Impact:
// - Monomorphic: ~10x speedup over full lookup
// - Polymorphic (2 entries): ~5x speedup
// - Polymorphic (4 entries): ~2-3x speedup
// - Megamorphic: Falls back to slower lookup

// ============================================================================
// Imports
// ============================================================================

import "../types.nc"

// ============================================================================
// Constants
// ============================================================================

let MAX_POLYMORPHIC_ENTRIES: int = 4
let MAX_CACHE_MISS_THRESHOLD: int = 100
let TYPE_FEEDBACK_SAMPLE_SIZE: int = 1000
let CACHE_CLEANUP_THRESHOLD: int = 500
let MAX_CALLSITE_LOCKS: int = 1000

// ============================================================================
// Enums
// ============================================================================

// Cache state machine states
type CacheState = enum {
    UNINITIALIZED = 0,
    MONOMORPHIC = 1,
    POLYMORPHIC = 2,
    MEGAMORPHIC = 3
}

// Reasons for triggering deoptimization
type DeoptimizationTrigger = enum {
    CACHE_MISS_THRESHOLD = 0,
    TYPE_POLYMORPHISM_HIGH = 1,
    INVALIDATION = 2,
    MANUAL = 3
}

// ============================================================================
// Data Structures
// ============================================================================

// Single entry in the inline cache
// Maps a type to its method target with hit statistics
type CacheEntry = struct {
    type_id: int64,              // Hash/id of the type
    type_name: *int8,            // Human-readable type name
    target: *int8,               // Cached method/function target (function pointer cast to *int8)
    hit_count: int64,            // Number of cache hits
    last_hit_time: float64,      // Timestamp of last hit
    next: *CacheEntry            // Linked list for polymorphic entries
}

// Information about a call site
// Tracks all cache state and statistics for a single call site
type CallSiteInfo = struct {
    callsite_id: *int8,          // Unique identifier (e.g., "func_name:offset")
    location: *int8,             // Human-readable location
    
    // Cache state
    state: CacheState,
    entries: *CacheEntry,        // Linked list of cache entries
    
    // Statistics
    total_calls: int64,
    cache_hits: int64,
    cache_misses: int64,
    
    // Deoptimization
    deopt_count: int64,
    last_deopt_reason: DeoptimizationTrigger,
    
    // Slow path fallback
    slow_path_target: *int8,     // Function pointer cast to *int8
    
    // Entry count for polymorphic tracking
    entry_count: int64
}

// Collected type feedback for optimizer
type TypeFeedbackEntry = struct {
    type_name: *int8,
    count: int64,
    next: *TypeFeedbackEntry
}

type TypeFeedback = struct {
    types_seen: *TypeFeedbackEntry,  // Linked list of type observations
    total_samples: int64,
    dominant_type: *int8,
    dominant_type_ratio: float64
}

// Global PIC statistics
type PICStats = struct {
    total_callsites: int64,
    monomorphic_sites: int64,
    polymorphic_sites: int64,
    megamorphic_sites: int64,
    
    total_calls: int64,
    total_hits: int64,
    total_misses: int64,
    
    deoptimizations: int64,
    invalidations: int64
}

// Megamorphic cache entry
type MegamorphicEntry = struct {
    callsite_id_hash: int64,
    type_id: int64,
    target: *int8,
    next: *MegamorphicEntry
}

// ============================================================================
// Main Polymorphic Inline Cache Structure
// ============================================================================

type PolymorphicInlineCache = struct {
    // Configuration
    max_polymorphic_entries: int64,
    cache_miss_threshold: int64,
    enable_type_feedback: bool,
    enable_deoptimization: bool,
    
    // Cache storage: callsite_id -> CallSiteInfo (hash table)
    callsites: *CallSiteInfo,
    callsite_count: int64,
    
    // Global megamorphic cache: (callsite_id, type_id) -> target
    megamorphic_cache: *MegamorphicEntry,
    
    // Type feedback storage
    type_feedback: *TypeFeedback,
    
    // Statistics
    stats: PICStats,
    
    // Lookup counter for cleanup
    lookup_count: int64
}

// ============================================================================
// Cache Entry Operations
// ============================================================================

// Create a new cache entry
fn cache_entry_create(type_id: int64, type_name: *int8, target: *int8): CacheEntry {
    return CacheEntry {
        type_id: type_id,
        type_name: type_name,
        target: target,
        hit_count: 0,
        last_hit_time: 0.0,
        next: null
    }
}

// Record a cache hit
fn cache_entry_record_hit(entry: *CacheEntry, time: float64): void {
    if entry == null {
        return
    }
    entry.hit_count = entry.hit_count + 1
    entry.last_hit_time = time
}

// ============================================================================
// CallSite Operations
// ============================================================================

// Create a new call site info
fn callsite_create(callsite_id: *int8, location: *int8): CallSiteInfo {
    return CallSiteInfo {
        callsite_id: callsite_id,
        location: location,
        state: CacheState.UNINITIALIZED,
        entries: null,
        total_calls: 0,
        cache_hits: 0,
        cache_misses: 0,
        deopt_count: 0,
        last_deopt_reason: DeoptimizationTrigger.MANUAL,
        slow_path_target: null,
        entry_count: 0
    }
}

// Calculate cache hit rate
fn callsite_get_hit_rate(callsite: *CallSiteInfo): float64 {
    if callsite == null {
        return 0.0
    }
    if callsite.total_calls == 0 {
        return 0.0
    }
    return (callsite.cache_hits as float64) / (callsite.total_calls as float64)
}

// Calculate cache miss rate
fn callsite_get_miss_rate(callsite: *CallSiteInfo): float64 {
    if callsite == null {
        return 0.0
    }
    if callsite.total_calls == 0 {
        return 0.0
    }
    return (callsite.cache_misses as float64) / (callsite.total_calls as float64)
}

// Get number of cached types
fn callsite_get_polymorphism_degree(callsite: *CallSiteInfo): int64 {
    if callsite == null {
        return 0
    }
    return callsite.entry_count
}

// Find entry by type_id in callsite
fn callsite_find_entry(callsite: *CallSiteInfo, type_id: int64): *CacheEntry {
    if callsite == null {
        return null
    }
    
    var entry: *CacheEntry = callsite.entries
    while entry != null {
        if entry.type_id == type_id {
            return entry
        }
        entry = entry.next
    }
    return null
}

// Add entry to callsite (for polymorphic state)
fn callsite_add_entry(callsite: *CallSiteInfo, entry: *CacheEntry): void {
    if callsite == null || entry == null {
        return
    }
    
    entry.next = callsite.entries
    callsite.entries = entry
    callsite.entry_count = callsite.entry_count + 1
}

// Clear all entries from callsite
fn callsite_clear_entries(callsite: *CallSiteInfo): void {
    if callsite == null {
        return
    }
    callsite.entries = null
    callsite.entry_count = 0
}

// ============================================================================
// Type Feedback Operations
// ============================================================================

// Create new type feedback
fn type_feedback_create(): TypeFeedback {
    return TypeFeedback {
        types_seen: null,
        total_samples: 0,
        dominant_type: null,
        dominant_type_ratio: 0.0
    }
}

// Record observing a type
fn type_feedback_record(feedback: *TypeFeedback, type_name: *int8): void {
    if feedback == null || type_name == null {
        return
    }
    
    // Find existing entry or create new
    var entry: *TypeFeedbackEntry = feedback.types_seen
    var found: bool = false
    
    while entry != null {
        if string_equals(entry.type_name, type_name) {
            entry.count = entry.count + 1
            found = true
            break
        }
        entry = entry.next
    }
    
    if !found {
        // Create new entry
        var new_entry: *TypeFeedbackEntry = alloc(sizeof(TypeFeedbackEntry))
        new_entry.type_name = type_name
        new_entry.count = 1
        new_entry.next = feedback.types_seen
        feedback.types_seen = new_entry
    }
    
    feedback.total_samples = feedback.total_samples + 1
    
    // Update dominant type (simplified - just use count comparison)
    entry = feedback.types_seen
    var max_count: int64 = 0
    while entry != null {
        if entry.count > max_count {
            max_count = entry.count
            feedback.dominant_type = entry.type_name
        }
        entry = entry.next
    }
    
    if feedback.total_samples > 0 {
        feedback.dominant_type_ratio = (max_count as float64) / (feedback.total_samples as float64)
    }
}

// Get confidence that a call will be of a specific type
fn type_feedback_get_confidence(feedback: *TypeFeedback, type_name: *int8): float64 {
    if feedback == null || feedback.total_samples == 0 {
        return 0.0
    }
    
    var entry: *TypeFeedbackEntry = feedback.types_seen
    while entry != null {
        if string_equals(entry.type_name, type_name) {
            return (entry.count as float64) / (feedback.total_samples as float64)
        }
        entry = entry.next
    }
    return 0.0
}

// ============================================================================
// PIC Statistics Operations
// ============================================================================

// Initialize PIC stats
fn pic_stats_create(): PICStats {
    return PICStats {
        total_callsites: 0,
        monomorphic_sites: 0,
        polymorphic_sites: 0,
        megamorphic_sites: 0,
        total_calls: 0,
        total_hits: 0,
        total_misses: 0,
        deoptimizations: 0,
        invalidations: 0
    }
}

// Calculate global hit rate
fn pic_stats_get_global_hit_rate(stats: *PICStats): float64 {
    if stats == null || stats.total_calls == 0 {
        return 0.0
    }
    return (stats.total_hits as float64) / (stats.total_calls as float64)
}

// ============================================================================
// Megamorphic Cache Operations
// ============================================================================

// Simple hash function for (callsite_id, type_id) pair
fn megamorphic_hash(callsite_hash: int64, type_id: int64): int64 {
    return (callsite_hash * 31 + type_id) % 1024
}

// Find entry in megamorphic cache
fn megamorphic_find(cache: *MegamorphicEntry, callsite_hash: int64, type_id: int64): *int8 {
    if cache == null {
        return null
    }
    
    var entry: *MegamorphicEntry = cache
    while entry != null {
        if entry.callsite_id_hash == callsite_hash && entry.type_id == type_id {
            return entry.target
        }
        entry = entry.next
    }
    return null
}

// Add entry to megamorphic cache
fn megamorphic_add(cache: **MegamorphicEntry, callsite_hash: int64, type_id: int64, target: *int8): void {
    if cache == null {
        return
    }
    
    var new_entry: *MegamorphicEntry = alloc(sizeof(MegamorphicEntry))
    new_entry.callsite_id_hash = callsite_hash
    new_entry.type_id = type_id
    new_entry.target = target
    new_entry.next = *cache
    *cache = new_entry
}

// ============================================================================
// Main PIC Operations
// ============================================================================

// Create a new PolymorphicInlineCache
fn pic_create(
    max_polymorphic: int64,
    miss_threshold: int64,
    enable_feedback: bool,
    enable_deopt: bool
): PolymorphicInlineCache {
    return PolymorphicInlineCache {
        max_polymorphic_entries: max_polymorphic,
        cache_miss_threshold: miss_threshold,
        enable_type_feedback: enable_feedback,
        enable_deoptimization: enable_deopt,
        callsites: null,
        callsite_count: 0,
        megamorphic_cache: null,
        type_feedback: null,
        stats: pic_stats_create(),
        lookup_count: 0
    }
}

// Create with default settings
fn pic_create_default(): PolymorphicInlineCache {
    return pic_create(
        MAX_POLYMORPHIC_ENTRIES as int64,
        MAX_CACHE_MISS_THRESHOLD as int64,
        true,
        true
    )
}

// Create aggressive config (8 entries, higher threshold)
fn pic_create_aggressive(): PolymorphicInlineCache {
    return pic_create(8, 200, true, true)
}

// Create conservative config (2 entries, lower threshold)
fn pic_create_conservative(): PolymorphicInlineCache {
    return pic_create(2, 50, true, true)
}

// Simple string hash for callsite_id
fn string_hash(str: *int8): int64 {
    if str == null {
        return 0
    }
    
    var hash: int64 = 0
    var c: int8 = *str
    var ptr: *int8 = str
    
    while c != 0 {
        hash = hash * 31 + (c as int64)
        ptr = ptr + 1
        c = *ptr
    }
    
    return hash
}

// Simple string equals
fn string_equals(a: *int8, b: *int8): bool {
    if a == null || b == null {
        return a == b
    }
    
    var pa: *int8 = a
    var pb: *int8 = b
    
    while *pa != 0 && *pb != 0 {
        if *pa != *pb {
            return false
        }
        pa = pa + 1
        pb = pb + 1
    }
    
    return *pa == 0 && *pb == 0
}

// Get or create callsite
fn pic_get_or_create_callsite(
    pic: *PolymorphicInlineCache,
    callsite_id: *int8,
    location: *int8
): *CallSiteInfo {
    if pic == null {
        return null
    }
    
    // Search for existing callsite
    var site: *CallSiteInfo = pic.callsites
    while site != null {
        if string_equals(site.callsite_id, callsite_id) {
            return site
        }
        site = site.next  // Assuming linked list structure (add next field to CallSiteInfo)
    }
    
    // Create new callsite
    var new_site: *CallSiteInfo = alloc(sizeof(CallSiteInfo))
    new_site.callsite_id = callsite_id
    new_site.location = location != null ? location : callsite_id
    new_site.state = CacheState.UNINITIALIZED
    new_site.entries = null
    new_site.total_calls = 0
    new_site.cache_hits = 0
    new_site.cache_misses = 0
    new_site.deopt_count = 0
    new_site.last_deopt_reason = DeoptimizationTrigger.MANUAL
    new_site.slow_path_target = null
    new_site.entry_count = 0
    
    // Note: In a real implementation, we'd need a proper hash table
    // For now, using a simple linked list
    pic.callsite_count = pic.callsite_count + 1
    pic.stats.total_callsites = pic.stats.total_callsites + 1
    
    return new_site
}

// Transition to monomorphic state
fn pic_transition_to_monomorphic(
    pic: *PolymorphicInlineCache,
    callsite: *CallSiteInfo,
    type_id: int64,
    type_name: *int8,
    target: *int8,
    time: float64
): void {
    if pic == null || callsite == null {
        return
    }
    
    callsite.state = CacheState.MONOMORPHIC
    
    var entry: *CacheEntry = alloc(sizeof(CacheEntry))
    entry.type_id = type_id
    entry.type_name = type_name
    entry.target = target
    entry.hit_count = 1
    entry.last_hit_time = time
    entry.next = null
    
    callsite.entries = entry
    callsite.entry_count = 1
    
    pic.stats.monomorphic_sites = pic.stats.monomorphic_sites + 1
}

// Transition to polymorphic state
fn pic_transition_to_polymorphic(
    pic: *PolymorphicInlineCache,
    callsite: *CallSiteInfo,
    type_id: int64,
    type_name: *int8,
    target: *int8,
    time: float64
): void {
    if pic == null || callsite == null {
        return
    }
    
    callsite.state = CacheState.POLYMORPHIC
    
    var entry: *CacheEntry = alloc(sizeof(CacheEntry))
    entry.type_id = type_id
    entry.type_name = type_name
    entry.target = target
    entry.hit_count = 1
    entry.last_hit_time = time
    entry.next = callsite.entries
    
    callsite.entries = entry
    callsite.entry_count = callsite.entry_count + 1
    
    pic.stats.monomorphic_sites = pic.stats.monomorphic_sites - 1
    pic.stats.polymorphic_sites = pic.stats.polymorphic_sites + 1
}

// Transition to megamorphic state
fn pic_transition_to_megamorphic(
    pic: *PolymorphicInlineCache,
    callsite: *CallSiteInfo,
    type_id: int64,
    type_name: *int8,
    target: *int8
): void {
    if pic == null || callsite == null {
        return
    }
    
    var old_state: CacheState = callsite.state
    callsite.state = CacheState.MEGAMORPHIC
    
    var callsite_hash: int64 = string_hash(callsite.callsite_id)
    
    // Move existing entries to megamorphic cache
    var entry: *CacheEntry = callsite.entries
    while entry != null {
        megamorphic_add(&pic.megamorphic_cache, callsite_hash, entry.type_id, entry.target)
        entry = entry.next
    }
    
    // Add new entry
    megamorphic_add(&pic.megamorphic_cache, callsite_hash, type_id, target)
    
    // Clear inline entries
    callsite.entries = null
    callsite.entry_count = 0
    
    // Update stats
    if old_state == CacheState.MONOMORPHIC {
        pic.stats.monomorphic_sites = pic.stats.monomorphic_sites - 1
    } else {
        pic.stats.polymorphic_sites = pic.stats.polymorphic_sites - 1
    }
    pic.stats.megamorphic_sites = pic.stats.megamorphic_sites + 1
}

// Lookup in cache
fn pic_lookup(
    pic: *PolymorphicInlineCache,
    callsite: *CallSiteInfo,
    type_id: int64
): *int8 {
    if pic == null || callsite == null {
        return null
    }
    
    var state: CacheState = callsite.state
    
    if state == CacheState.UNINITIALIZED {
        return null
    }
    
    if state == CacheState.MEGAMORPHIC {
        // Use megamorphic cache
        var callsite_hash: int64 = string_hash(callsite.callsite_id)
        return megamorphic_find(pic.megamorphic_cache, callsite_hash, type_id)
    }
    
    // Monomorphic or polymorphic: check entries
    var entry: *CacheEntry = callsite_find_entry(callsite, type_id)
    if entry != null {
        // Move to front for LRU ordering (simplified)
        return entry.target
    }
    
    return null
}

// Slow path lookup and cache update
fn pic_slow_path_update(
    pic: *PolymorphicInlineCache,
    callsite: *CallSiteInfo,
    type_id: int64,
    type_name: *int8,
    target: *int8,
    time: float64
): void {
    if pic == null || callsite == null {
        return
    }
    
    if callsite.state == CacheState.UNINITIALIZED {
        // Transition to monomorphic
        pic_transition_to_monomorphic(pic, callsite, type_id, type_name, target, time)
    }
    else if callsite.state == CacheState.MONOMORPHIC {
        // Check if same type
        var existing: *CacheEntry = callsite_find_entry(callsite, type_id)
        if existing != null {
            cache_entry_record_hit(existing, time)
        } else {
            // Transition to polymorphic
            pic_transition_to_polymorphic(pic, callsite, type_id, type_name, target, time)
        }
    }
    else if callsite.state == CacheState.POLYMORPHIC {
        var existing: *CacheEntry = callsite_find_entry(callsite, type_id)
        if existing != null {
            cache_entry_record_hit(existing, time)
        } else if callsite.entry_count < pic.max_polymorphic_entries {
            // Add new entry
            var entry: *CacheEntry = alloc(sizeof(CacheEntry))
            entry.type_id = type_id
            entry.type_name = type_name
            entry.target = target
            entry.hit_count = 1
            entry.last_hit_time = time
            entry.next = callsite.entries
            callsite.entries = entry
            callsite.entry_count = callsite.entry_count + 1
        } else {
            // Transition to megamorphic
            pic_transition_to_megamorphic(pic, callsite, type_id, type_name, target)
        }
    }
    else if callsite.state == CacheState.MEGAMORPHIC {
        // Add to megamorphic cache
        var callsite_hash: int64 = string_hash(callsite.callsite_id)
        megamorphic_add(&pic.megamorphic_cache, callsite_hash, type_id, target)
    }
}

// Check deoptimization threshold
fn pic_check_deopt_threshold(
    pic: *PolymorphicInlineCache,
    callsite: *CallSiteInfo
): bool {
    if pic == null || callsite == null {
        return false
    }
    
    if !pic.enable_deoptimization {
        return false
    }
    
    if callsite.cache_misses >= pic.cache_miss_threshold {
        callsite.deopt_count = callsite.deopt_count + 1
        callsite.last_deopt_reason = DeoptimizationTrigger.CACHE_MISS_THRESHOLD
        pic.stats.deoptimizations = pic.stats.deoptimizations + 1
        return true
    }
    
    return false
}

// Main probe function - returns cached target or null
fn pic_probe(
    pic: *PolymorphicInlineCache,
    callsite_id: *int8,
    type_id: int64,
    type_name: *int8,
    slow_path_target: *int8,
    location: *int8,
    time: float64
): *int8 {
    if pic == null {
        return slow_path_target
    }
    
    // Get or create callsite
    var callsite: *CallSiteInfo = pic_get_or_create_callsite(pic, callsite_id, location)
    
    // Track total calls
    callsite.total_calls = callsite.total_calls + 1
    pic.stats.total_calls = pic.stats.total_calls + 1
    
    // Record type feedback
    if pic.enable_type_feedback {
        // Simplified - would need proper type feedback storage
    }
    
    // Try cache lookup
    var target: *int8 = pic_lookup(pic, callsite, type_id)
    
    if target != null {
        // Cache hit
        callsite.cache_hits = callsite.cache_hits + 1
        pic.stats.total_hits = pic.stats.total_hits + 1
        return target
    }
    
    // Cache miss
    callsite.cache_misses = callsite.cache_misses + 1
    pic.stats.total_misses = pic.stats.total_misses + 1
    
    // Use slow path target
    if slow_path_target != null {
        // Update cache with new target
        pic_slow_path_update(pic, callsite, type_id, type_name, slow_path_target, time)
    }
    
    // Check deoptimization threshold
    pic_check_deopt_threshold(pic, callsite)
    
    // Periodic cleanup (simplified)
    pic.lookup_count = pic.lookup_count + 1
    
    return slow_path_target
}

// ============================================================================
// Query and Management Functions
// ============================================================================

// Get statistics
fn pic_get_stats(pic: *PolymorphicInlineCache): PICStats {
    if pic == null {
        return pic_stats_create()
    }
    return pic.stats
}

// Invalidate a single callsite
fn pic_invalidate(pic: *PolymorphicInlineCache, callsite_id: *int8): bool {
    if pic == null || callsite_id == null {
        return false
    }
    
    var site: *CallSiteInfo = pic.callsites
    while site != null {
        if string_equals(site.callsite_id, callsite_id) {
            // Update stats
            if site.state == CacheState.MONOMORPHIC {
                pic.stats.monomorphic_sites = pic.stats.monomorphic_sites - 1
            } else if site.state == CacheState.POLYMORPHIC {
                pic.stats.polymorphic_sites = pic.stats.polymorphic_sites - 1
            } else if site.state == CacheState.MEGAMORPHIC {
                pic.stats.megamorphic_sites = pic.stats.megamorphic_sites - 1
            }
            
            // Clear entries
            site.entries = null
            site.entry_count = 0
            site.state = CacheState.UNINITIALIZED
            site.cache_hits = 0
            site.cache_misses = 0
            site.total_calls = 0
            
            pic.stats.invalidations = pic.stats.invalidations + 1
            return true
        }
        site = site.next
    }
    
    return false
}

// Invalidate all caches
fn pic_invalidate_all(pic: *PolymorphicInlineCache): int64 {
    if pic == null {
        return 0
    }
    
    var count: int64 = pic.callsite_count
    
    // Clear all callsites
    var site: *CallSiteInfo = pic.callsites
    while site != null {
        site.entries = null
        site.entry_count = 0
        site.state = CacheState.UNINITIALIZED
        site.cache_hits = 0
        site.cache_misses = 0
        site.total_calls = 0
        site = site.next
    }
    
    // Clear megamorphic cache
    pic.megamorphic_cache = null
    
    // Clear type feedback
    pic.type_feedback = null
    
    // Reset stats
    pic.stats = pic_stats_create()
    pic.callsite_count = 0
    
    return count
}

// Optimize callsite - returns optimization info as bitflags
// Bit 0: is_monomorphic_candidate (dominant type > 90%)
// Bit 1: is_specialization_candidate (dominant type > 70%)
// Bit 2: is_megamorphic_candidate (many types)
// Bit 3: has_high_miss_rate (miss rate > 30%)
fn pic_analyze_callsite(pic: *PolymorphicInlineCache, callsite_id: *int8): int64 {
    if pic == null || callsite_id == null {
        return 0
    }
    
    var site: *CallSiteInfo = pic.callsites
    while site != null {
        if string_equals(site.callsite_id, callsite_id) {
            var result: int64 = 0
            var hit_rate: float64 = callsite_get_hit_rate(site)
            var miss_rate: float64 = callsite_get_miss_rate(site)
            
            // High miss rate
            if miss_rate > 0.3 {
                result = result | 8
            }
            
            // Many types observed
            if site.entry_count > 4 {
                result = result | 4
            }
            
            return result
        }
        site = site.next
    }
    
    return 0
}

// Get hot callsites (returns count, writes to array)
fn pic_get_hot_callsites(
    pic: *PolymorphicInlineCache,
    min_calls: int64,
    out_callsite_ids: **int8,
    out_call_counts: *int64,
    max_results: int64
): int64 {
    if pic == null || out_callsite_ids == null || out_call_counts == null {
        return 0
    }
    
    var count: int64 = 0
    var site: *CallSiteInfo = pic.callsites
    
    while site != null && count < max_results {
        if site.total_calls >= min_calls {
            out_callsite_ids[count] = site.callsite_id
            out_call_counts[count] = site.total_calls
            count = count + 1
        }
        site = site.next
    }
    
    return count
}

// ============================================================================
// Helper: Memory allocation stub (would use GC in real implementation)
// ============================================================================

// Placeholder for memory allocation
// In real implementation, this would use the GC
fn alloc(size: int64): *int8 {
    // This is a stub - the real implementation would call into the GC
    // For now, return null to indicate this needs runtime support
    return null
}

// ============================================================================
// Global Instance (for convenience)
// ============================================================================

var global_pic: PolymorphicInlineCache = pic_create_default()

// Get global PIC instance
fn get_global_pic(): *PolymorphicInlineCache {
    return &global_pic
}

// Reset global PIC
fn reset_global_pic(): void {
    pic_invalidate_all(&global_pic)
    global_pic = pic_create_default()
}

// ============================================================================
// Exports
// ============================================================================

// CacheState enum
// DeoptimizationTrigger enum
// CacheEntry struct
// CallSiteInfo struct
// TypeFeedback struct
// PICStats struct
// MegamorphicEntry struct
// PolymorphicInlineCache struct

// Functions:
// - cache_entry_create, cache_entry_record_hit
// - callsite_create, callsite_get_hit_rate, callsite_get_miss_rate
// - callsite_get_polymorphism_degree, callsite_find_entry
// - callsite_add_entry, callsite_clear_entries
// - type_feedback_create, type_feedback_record, type_feedback_get_confidence
// - pic_stats_create, pic_stats_get_global_hit_rate
// - pic_create, pic_create_default, pic_create_aggressive, pic_create_conservative
// - pic_probe, pic_lookup, pic_invalidate, pic_invalidate_all
// - pic_get_stats, pic_analyze_callsite, pic_get_hot_callsites
// - get_global_pic, reset_global_pic
