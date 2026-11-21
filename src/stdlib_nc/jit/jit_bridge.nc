// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Bridge - Connects jit_compiler.nc with LLVM pipeline
//
// This module provides the bridge between the native NoodleCore JIT (jit_compiler.nc)
// and the Python LLVM-based compilation pipeline.
//
// The bridge enables:
// 1. Hot path detection in native code triggers LLVM compilation
// 2. Type speculation feeds into LLVM optimization
// 3. Inline cache results guide LLVM inlining decisions
// 4. Deoptimization falls back to interpreter
//
// Project: NoodleCore
// Author: Michael van Erp
// Created: 2026-03-02
// Copyright: (c) 2026 Michael van Erp. All rights reserved.

module jit.jit_bridge

import sync.mutex
import time

// ============================================================================
// Constants
// ============================================================================

// Tiered compilation thresholds (matching jit_compiler.nc)
const JIT_TIER0_THRESHOLD: int = 0      // Interpreter
const JIT_TIER1_THRESHOLD: int = 100    // Basic JIT
const JIT_TIER2_THRESHOLD: int = 1000   // Optimizing JIT

// Cache settings
const JIT_CACHE_MAX_SIZE: int = 1000
const JIT_CACHE_MAX_POLYMORPHIC: int = 4

// Speculation settings
const JIT_SPEC_MIN_SAMPLES: int = 10
const JIT_SPEC_CONFIDENCE: int = 80  // 80%


// ============================================================================
// Enums
// ============================================================================

// Compilation tier matching jit_compiler.nc
enum JITTier: int {
    INTERPRETER = 0
    BASIC_JIT = 1
    OPTIMIZING_JIT = 2
}

// Optimization levels
enum JITOptLevel: int {
    NONE = 0
    BASIC = 1
    STANDARD = 2
    AGGRESSIVE = 3
}


// ============================================================================
// Data Classes
// ============================================================================

// A JIT-compiled function with metadata
struct JITCompiledFunction {
    name: string
    tier: JITTier
    opt_level: JITOptLevel
    compiled_module: Option<CompiledModule>
    native_ptr: Option<int> = none
    execution_count: int = 0
    compile_time_ns: int = 0
    has_speculation: bool = false
    deopt_count: int = 0
}

// Statistics for the JIT bridge
struct JITBridgeStats {
    total_compilations: int = 0
    tier1_compilations: int = 0
    tier2_compilations: int = 0
    cache_hits: int = 0
    cache_misses: int = 0
    total_compile_time_ns: int = 0
    llvm_compilations: int = 0
    deoptimizations: int = 0
    speculations_made: int = 0
}

// Data about a hot path for LLVM compilation
struct HotPathData {
    function_name: string
    call_count: int
    avg_time_ns: int
    inferred_types: Dict<string, string>  // var_name -> type
    branch_predictions: Dict<string, float>  // branch_id -> taken_probability
}

// Record for branch prediction tracking
struct BranchPrediction {
    taken: int
    total: int
}


// ============================================================================
// External Dependencies (FFI)
// ============================================================================

// Check LLVM availability at runtime
extern fn llvm_is_available() -> bool

// NIR to LLVM converter interface
extern struct CompiledModule {
    fn get_function(self, name: string) -> Option<int>
}

extern struct NIRToLLVMConverter {
    fn new(opt_level: int) -> NIRToLLVMConverter
    fn convert_and_compile(self, nir_source: string, opt_level: int) -> Option<CompiledModule>
}

// Hot path detector interface
extern struct HotPathInfo {
    function_name: string
    call_count: int
}

extern struct HotPathDetector {
    fn new(threshold: int) -> HotPathDetector
    fn record_execution(self, func_name: string, exec_time_sec: float) -> void
    fn get_hot_paths(self) -> List<HotPathInfo>
    fn is_hot(self, func_name: string) -> bool
}


// ============================================================================
// JIT Bridge Class
// ============================================================================

// Bridge between jit_compiler.nc and LLVM pipeline.
//
// This class:
// 1. Receives hot path notifications from native JIT
// 2. Triggers LLVM compilation when tier thresholds are met
// 3. Returns compiled native code pointers to native JIT
// 4. Handles deoptimization requests
//
// Usage:
//     bridge = JITBridge()
//     
//     // Native code calls this when function becomes hot
//     bridge.notify_execution("my_func", exec_time_ns)
//     
//     // Native code requests compiled code
//     ptr = bridge.get_compiled_ptr("my_func", nir_source)
class JITBridge {
    // Configuration
    tier1_threshold: int
    tier2_threshold: int
    cache_size: int
    opt_level: int
    
    // LLVM converter
    _llvm_converter: Option<NIRToLLVMConverter>
    _llvm_available: bool
    
    // Hot path detection
    _hot_detector: HotPathDetector
    
    // Compiled functions cache
    _compiled: Dict<string, JITCompiledFunction>
    
    // Execution tracking
    _exec_counts: Dict<string, int>
    _exec_times: Dict<string, List<int>>
    
    // Type feedback from native JIT
    _type_feedback: Dict<string, Dict<string, string>>
    
    // Branch predictions from native JIT
    _branch_predictions: Dict<string, Dict<string, BranchPrediction>>
    
    // Statistics
    _stats: JITBridgeStats
    
    // Lock for thread safety
    _lock: mutex.Mutex
    
    // NIR source cache (function name -> NIR source)
    _nir_cache: Dict<string, string>
    
    // Constructor
    fn new(
        tier1_threshold: int = JIT_TIER1_THRESHOLD,
        tier2_threshold: int = JIT_TIER2_THRESHOLD,
        cache_size: int = JIT_CACHE_MAX_SIZE,
        opt_level: int = 2,
    ) -> JITBridge {
        // Check LLVM availability
        let llvm_avail = llvm_is_available()
        let converter = if llvm_avail {
            some(NIRToLLVMConverter::new(opt_level))
        } else {
            none
        }
        
        return JITBridge {
            tier1_threshold: tier1_threshold,
            tier2_threshold: tier2_threshold,
            cache_size: cache_size,
            opt_level: opt_level,
            _llvm_converter: converter,
            _llvm_available: llvm_avail,
            _hot_detector: HotPathDetector::new(tier1_threshold),
            _compiled: Dict::new(),
            _exec_counts: Dict::new(),
            _exec_times: Dict::new(),
            _type_feedback: Dict::new(),
            _branch_predictions: Dict::new(),
            _stats: JITBridgeStats {},
            _lock: mutex::new(),
            _nir_cache: Dict::new(),
        }
    }
    
    // Get bridge statistics
    fn stats(self) -> JITBridgeStats {
        return self._stats
    }
    
    // Check if LLVM is available
    fn is_llvm_available(self) -> bool {
        return self._llvm_available
    }
    
    // ========================================================================
    // Native JIT Interface
    // ========================================================================
    
    // Notify the bridge of a function execution.
    //
    // Called by native JIT (jit_compiler.nc) after each execution.
    // Returns the tier the function should be promoted to.
    //
    // Args:
    //     func_name: Function name
    //     exec_time_ns: Execution time in nanoseconds
    //     type_feedback: Optional type information from native JIT
    //
    // Returns:
    //     The tier the function should be at (may trigger compilation)
    fn notify_execution(
        self,
        func_name: string,
        exec_time_ns: int,
        type_feedback: Option<Dict<string, string>> = none,
    ) -> JITTier {
        self._lock.lock()
        defer self._lock.unlock()
        
        // Update execution count
        let count = self._exec_counts.get_or_default(func_name, 0) + 1
        self._exec_counts.set(func_name, count)
        
        // Record time
        if !self._exec_times.contains(func_name) {
            self._exec_times.set(func_name, List::new())
        }
        self._exec_times.get_mut(func_name).push(exec_time_ns)
        
        // Store type feedback
        match type_feedback {
            some(feedback) => {
                if !self._type_feedback.contains(func_name) {
                    self._type_feedback.set(func_name, Dict::new())
                }
                self._type_feedback.get_mut(func_name).merge(feedback)
            }
            none => {}
        }
        
        // Update hot path detector
        let exec_time_sec = (exec_time_ns as float) / 1e9
        self._hot_detector.record_execution(func_name, exec_time_sec)
        
        // Check for tier promotion
        let current_tier = self._get_current_tier(func_name)
        
        // Check tier 2 promotion
        if count >= self.tier2_threshold && current_tier < JITTier::OPTIMIZING_JIT {
            return JITTier::OPTIMIZING_JIT
        }
        
        // Check tier 1 promotion
        if count >= self.tier1_threshold && current_tier < JITTier::BASIC_JIT {
            return JITTier::BASIC_JIT
        }
        
        return current_tier
    }
    
    // Register NIR source for a function.
    //
    // This must be called before get_compiled_ptr() for the function.
    //
    // Args:
    //     func_name: Function name
    //     nir_source: NIR source code for the function
    fn register_nir_source(self, func_name: string, nir_source: string) -> void {
        self._lock.lock()
        defer self._lock.unlock()
        
        self._nir_cache.set(func_name, nir_source)
    }
    
    // Get a pointer to compiled native code.
    //
    // Called by native JIT when it needs native code for a function.
    //
    // Args:
    //     func_name: Function name
    //     nir_source: Optional NIR source (uses cache if not provided)
    //     tier: Target compilation tier
    //
    // Returns:
    //     Native code pointer or None if compilation failed
    fn get_compiled_ptr(
        self,
        func_name: string,
        nir_source: Option<string> = none,
        tier: JITTier = JITTier::BASIC_JIT,
    ) -> Option<int> {
        if !self._llvm_available {
            return none
        }
        
        self._lock.lock()
        defer self._lock.unlock()
        
        // Check cache
        if self._compiled.contains(func_name) {
            let compiled = self._compiled.get(func_name)
            if compiled.native_ptr.is_some() {
                self._stats.cache_hits += 1
                return compiled.native_ptr
            }
        }
        
        self._stats.cache_misses += 1
        
        // Get NIR source
        let source = nir_source.or_else(|| self._nir_cache.get(func_name))
        if source.is_none() {
            log_warning("No NIR source for function: " + func_name)
            return none
        }
        
        // Compile
        let start_time = time::perf_counter_ns()
        
        let opt_level = self._tier_to_opt_level(tier)
        
        // Apply type speculation if available
        let type_info = self._type_feedback.get_or_default(func_name, Dict::new())
        
        let result = self._compile_nir(source.unwrap(), opt_level, type_info)
        
        match result {
            some(compiled_module) => {
                // Get native pointer
                let ptr_opt = compiled_module.get_function(func_name)
                match ptr_opt {
                    some(ptr) => {
                        let compile_time = time::perf_counter_ns() - start_time
                        
                        // Create compiled function record
                        let compiled_func = JITCompiledFunction {
                            name: func_name,
                            tier: tier,
                            opt_level: opt_level,
                            compiled_module: some(compiled_module),
                            native_ptr: some(ptr),
                            compile_time_ns: compile_time,
                            has_speculation: !type_info.is_empty(),
                            execution_count: 0,
                            deopt_count: 0,
                        }
                        
                        self._compiled.set(func_name, compiled_func)
                        
                        // Update stats
                        self._stats.total_compilations += 1
                        self._stats.llvm_compilations += 1
                        self._stats.total_compile_time_ns += compile_time
                        
                        if tier == JITTier::BASIC_JIT {
                            self._stats.tier1_compilations += 1
                        } else if tier == JITTier::OPTIMIZING_JIT {
                            self._stats.tier2_compilations += 1
                        }
                        
                        return some(ptr)
                    }
                    none => return none
                }
            }
            none => return none
        }
    }
    
    // Record branch prediction data from native JIT.
    //
    // Args:
    //     func_name: Function name
    //     branch_id: Branch identifier
    //     taken: Whether branch was taken
    fn record_branch_prediction(
        self,
        func_name: string,
        branch_id: string,
        taken: bool,
    ) -> void {
        self._lock.lock()
        defer self._lock.unlock()
        
        if !self._branch_predictions.contains(func_name) {
            self._branch_predictions.set(func_name, Dict::new())
        }
        
        let pred = self._branch_predictions.get(func_name).get_or_default(
            branch_id,
            BranchPrediction { taken: 0, total: 0 }
        )
        
        let new_taken = pred.taken + (if taken { 1 } else { 0 })
        let new_total = pred.total + 1
        
        self._branch_predictions.get_mut(func_name).set(
            branch_id,
            BranchPrediction { taken: new_taken, total: new_total }
        )
    }
    
    // Get predicted branch probability.
    //
    // Returns:
    //     Probability of branch being taken (0.0 - 1.0)
    fn get_branch_probability(
        self,
        func_name: string,
        branch_id: string,
    ) -> float {
        self._lock.lock()
        defer self._lock.unlock()
        
        if !self._branch_predictions.contains(func_name) {
            return 0.5
        }
        
        let func_preds = self._branch_predictions.get(func_name)
        if !func_preds.contains(branch_id) {
            return 0.5
        }
        
        let pred = func_preds.get(branch_id)
        if pred.total == 0 {
            return 0.5
        }
        
        return (pred.taken as float) / (pred.total as float)
    }
    
    // Request deoptimization of a compiled function.
    //
    // Called by native JIT when speculation fails.
    //
    // Args:
    //     func_name: Function to deoptimize
    //     reason: Deoptimization reason
    //
    // Returns:
    //     True if deoptimization succeeded
    fn deoptimize(self, func_name: string, reason: string) -> bool {
        self._lock.lock()
        defer self._lock.unlock()
        
        if !self._compiled.contains(func_name) {
            return false
        }
        
        let compiled = self._compiled.get_mut(func_name)
        compiled.deopt_count += 1
        self._stats.deoptimizations += 1
        
        // Invalidate compiled code
        compiled.native_ptr = none
        compiled.compiled_module = none
        
        // Demote to lower tier
        if compiled.tier == JITTier::OPTIMIZING_JIT {
            compiled.tier = JITTier::BASIC_JIT
        } else if compiled.tier == JITTier::BASIC_JIT {
            compiled.tier = JITTier::INTERPRETER
        }
        
        log_info("Deoptimized " + func_name + ": " + reason)
        
        return true
    }
    
    // ========================================================================
    // Hot Path Interface
    // ========================================================================
    
    // Get all detected hot paths.
    //
    // Returns:
    //     List of hot path data for LLVM compilation
    fn get_hot_paths(self) -> List<HotPathData> {
        self._lock.lock()
        defer self._lock.unlock()
        
        let hot_paths = self._hot_detector.get_hot_paths()
        let result = List<HotPathData>::new()
        
        for hp in hot_paths {
            // Calculate average time
            let times = self._exec_times.get_or_default(hp.function_name, List::new())
            let avg_time = if !times.is_empty() {
                times.sum() / times.len()
            } else {
                0
            }
            
            // Get type feedback
            let type_info = self._type_feedback.get_or_default(
                hp.function_name,
                Dict::new()
            )
            
            // Get branch predictions
            let branch_preds = Dict<string, float>::new()
            let func_branches = self._branch_predictions.get_or_default(
                hp.function_name,
                Dict::new()
            )
            
            for (branch_id, pred) in func_branches {
                let prob = if pred.total > 0 {
                    (pred.taken as float) / (pred.total as float)
                } else {
                    0.5
                }
                branch_preds.set(branch_id, prob)
            }
            
            result.push(HotPathData {
                function_name: hp.function_name,
                call_count: hp.call_count,
                avg_time_ns: avg_time,
                inferred_types: type_info,
                branch_predictions: branch_preds,
            })
        }
        
        return result
    }
    
    // Check if a function should be compiled.
    //
    // Args:
    //     func_name: Function name
    //
    // Returns:
    //     True if function is hot and should be compiled
    fn should_compile(self, func_name: string) -> bool {
        return self._hot_detector.is_hot(func_name)
    }
    
    // ========================================================================
    // Statistics Interface
    // ========================================================================
    
    // Get statistics as a dictionary
    fn get_stats_dict(self) -> Dict<string, any> {
        return Dict::from([
            ("total_compilations", self._stats.total_compilations as any),
            ("tier1_compilations", self._stats.tier1_compilations as any),
            ("tier2_compilations", self._stats.tier2_compilations as any),
            ("cache_hits", self._stats.cache_hits as any),
            ("cache_misses", self._stats.cache_misses as any),
            ("total_compile_time_ns", self._stats.total_compile_time_ns as any),
            ("llvm_compilations", self._stats.llvm_compilations as any),
            ("deoptimizations", self._stats.deoptimizations as any),
            ("speculations_made", self._stats.speculations_made as any),
            ("tracked_functions", self._exec_counts.len() as any),
            ("compiled_functions", self._compiled.len() as any),
            ("hot_functions", self.get_hot_paths().len() as any),
            ("llvm_available", self._llvm_available as any),
        ])
    }
    
    // Reset all statistics
    fn reset_stats(self) -> void {
        self._lock.lock()
        defer self._lock.unlock()
        
        self._stats = JITBridgeStats {}
    }
    
    // ========================================================================
    // Internal Methods
    // ========================================================================
    
    // Get current compilation tier for a function
    fn _get_current_tier(self, func_name: string) -> JITTier {
        if self._compiled.contains(func_name) {
            return self._compiled.get(func_name).tier
        }
        return JITTier::INTERPRETER
    }
    
    // Convert tier to optimization level
    fn _tier_to_opt_level(self, tier: JITTier) -> JITOptLevel {
        match tier {
            JITTier::INTERPRETER => JITOptLevel::NONE,
            JITTier::BASIC_JIT => JITOptLevel::BASIC,
            JITTier::OPTIMIZING_JIT => JITOptLevel::AGGRESSIVE,
        }
    }
    
    // Compile NIR to native code using LLVM.
    //
    // Args:
    //     nir_source: NIR source code
    //     opt_level: Optimization level
    //     type_info: Type information for speculation
    //
    // Returns:
    //     CompiledModule or None
    fn _compile_nir(
        self,
        nir_source: string,
        opt_level: JITOptLevel,
        type_info: Dict<string, string>,
    ) -> Option<CompiledModule> {
        match self._llvm_converter {
            some(converter) => {
                // Compile with LLVM
                match converter.convert_and_compile(nir_source, opt_level as int) {
                    some(module) => return some(module),
                    none => return none,
                }
            }
            none => return none,
        }
    }
}


// ============================================================================
// Global Bridge Instance
// ============================================================================

static _global_bridge: Option<JITBridge> = none
static _bridge_lock: mutex.Mutex = mutex::new()

// Get the global JIT bridge instance
fn get_jit_bridge() -> JITBridge {
    _bridge_lock.lock()
    defer _bridge_lock.unlock()
    
    if _global_bridge.is_none() {
        _global_bridge = some(JITBridge::new())
    }
    
    return _global_bridge.unwrap()
}

// Create a new JIT bridge instance
fn create_jit_bridge(
    tier1_threshold: int = JIT_TIER1_THRESHOLD,
    tier2_threshold: int = JIT_TIER2_THRESHOLD,
    cache_size: int = JIT_CACHE_MAX_SIZE,
    opt_level: int = 2,
) -> JITBridge {
    return JITBridge::new(
        tier1_threshold=tier1_threshold,
        tier2_threshold=tier2_threshold,
        cache_size=cache_size,
        opt_level=opt_level,
    )
}


// ============================================================================
// Convenience Functions for Native FFI
// ============================================================================

// FFI function for native code to notify execution.
//
// Returns the tier (0, 1, or 2) the function should be at.
fn jit_notify_execution(func_name: string, exec_time_ns: int) -> int {
    let bridge = get_jit_bridge()
    let tier = bridge.notify_execution(func_name, exec_time_ns)
    return tier as int
}

// FFI function for native code to get compiled pointer.
//
// Returns the native code pointer or 0 if not available.
fn jit_get_compiled_ptr(func_name: string, nir_source: string, tier: int) -> int {
    let bridge = get_jit_bridge()
    let jit_tier = match tier {
        0 => JITTier::INTERPRETER,
        1 => JITTier::BASIC_JIT,
        2 => JITTier::OPTIMIZING_JIT,
        _ => JITTier::BASIC_JIT,
    }
    let ptr = bridge.get_compiled_ptr(func_name, some(nir_source), jit_tier)
    return ptr.unwrap_or(0)
}

// FFI function for native code to request deoptimization.
//
// Returns 1 if successful, 0 if not.
fn jit_deoptimize(func_name: string, reason: string) -> int {
    let bridge = get_jit_bridge()
    return if bridge.deoptimize(func_name, reason) { 1 } else { 0 }
}

// FFI function to check if function is hot.
//
// Returns 1 if hot, 0 if not.
fn jit_is_hot(func_name: string) -> int {
    let bridge = get_jit_bridge()
    return if bridge.should_compile(func_name) { 1 } else { 0 }
}


// ============================================================================
// Logging Helpers
// ============================================================================

fn log_info(msg: string) -> void {
    // TODO: Integrate with proper logging system
    print("[JIT_BRIDGE][INFO] " + msg)
}

fn log_warning(msg: string) -> void {
    // TODO: Integrate with proper logging system
    print("[JIT_BRIDGE][WARNING] " + msg)
}

fn log_error(msg: string) -> void {
    // TODO: Integrate with proper logging system
    print("[JIT_BRIDGE][ERROR] " + msg)
}


// ============================================================================
// Exports
// ============================================================================

export {
    // Classes
    JITBridge,
    JITCompiledFunction,
    JITBridgeStats,
    HotPathData,
    JITTier,
    JITOptLevel,
    BranchPrediction,
    
    // Functions
    get_jit_bridge,
    create_jit_bridge,
    jit_notify_execution,
    jit_get_compiled_ptr,
    jit_deoptimize,
    jit_is_hot,
    
    // Constants
    JIT_TIER0_THRESHOLD,
    JIT_TIER1_THRESHOLD,
    JIT_TIER2_THRESHOLD,
    JIT_CACHE_MAX_SIZE,
    JIT_CACHE_MAX_POLYMORPHIC,
    JIT_SPEC_MIN_SAMPLES,
    JIT_SPEC_CONFIDENCE,
}
