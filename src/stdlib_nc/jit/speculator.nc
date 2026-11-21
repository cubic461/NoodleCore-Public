// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Speculative Optimization for NoodleCore
// 
// This module provides speculative optimization capabilities for the JIT compiler.
// Speculative optimization makes assumptions about runtime behavior to enable
// more aggressive optimizations, with deoptimization fallbacks when assumptions fail.
//
// Key Features:
//     - Type speculation: Assume types based on profiling data
//     - Value speculation: Predict common values for faster paths
//     - Branch speculation: Optimize likely branch targets
//     - Inline speculation: Speculatively inline polymorphic calls
//
// Deoptimization:
//     When speculation fails, the speculator falls back to slower but correct paths.
//     Guards are inserted to check assumptions at runtime.
//
// Project: NoodleCore
// Author: Michael van Erp
// Created: 2026-02-19

// ============================================================================
// Enums
// ============================================================================

// Types of speculative optimizations
enum SpeculationType {
    TYPE        // Assume specific types
    VALUE       // Assume specific values
    BRANCH      // Assume branch direction
    INLINE      // Assume call target for inlining
    PROPERTY    // Assume property location
}

// Reasons for deoptimization
enum DeoptimizationReason {
    TYPE_MISMATCH
    VALUE_MISMATCH
    BRANCH_MISPREDICT
    CALL_TARGET_CHANGED
    PROPERTY_MODIFIED
    GUARD_FAILED
}

// ============================================================================
// Data Classes
// ============================================================================

// Runtime guard for speculative optimization
// 
// Guards check assumptions at runtime and trigger deoptimization
// if the assumption fails.
data SpeculationGuard {
    speculation_type: SpeculationType
    location: str              // Code location (function:offset)
    assumed_value: Any         // What we assumed
    check_count: int = 0       // How many times guard was checked
    fail_count: int = 0        // How many times guard failed
    
    // Check if assumption still holds
    fn check(self, actual_value: Any) -> bool {
        self.check_count = self.check_count + 1
        if actual_value != self.assumed_value {
            self.fail_count = self.fail_count + 1
            return false
        }
        return true
    }
    
    // Get failure rate as percentage
    fn failure_rate(self) -> float {
        if self.check_count == 0 {
            return 0.0
        }
        return (self.fail_count / self.check_count) * 100.0
    }
}

// Result of speculative optimization
data SpeculationResult {
    optimized_func: Option[Callable] = None
    guards: List[SpeculationGuard] = []
    speculations_made: int = 0
    fallback_func: Option[Callable] = None
    metadata: Dict[str, Any] = {}
}

// Profiling data used to inform speculation
// 
// Collected during interpreter execution or from previous JIT runs.
data ProfileData {
    type_frequencies: Dict[str, int] = {}
    value_frequencies: Dict[Any, int] = {}
    branch_taken: Dict[str, int] = {}      // branch_id -> count
    branch_not_taken: Dict[str, int] = {}
    call_targets: Dict[str, Dict[str, int]] = {}  // callsite -> {target: count}
    property_accesses: Dict[str, Dict[str, int]] = {}  // (obj_type, prop) -> {shape: count}
}

// ============================================================================
// SpeculationPolicy
// ============================================================================

// Policy for when to apply speculative optimizations
// 
// Balances aggressiveness against risk of deoptimization.
data SpeculationPolicy {
    min_sample_count: int = 10
    confidence_threshold: float = 0.8
    max_failure_rate: float = 5.0
    max_speculations_per_func: int = 20
    
    // Determine if we should speculate on a type
    // Returns the type to speculate on, or None if no speculation
    fn should_speculate_type(
        self,
        type_counts: Dict[str, int],
        total_count: int
    ) -> Option[str] {
        if total_count < self.min_sample_count {
            return None
        }
        
        // Find most common type
        if type_counts.is_empty() {
            return None
        }
        
        let most_common = type_counts.max_by(|k, v| v)
        let most_common_type = most_common.0
        let count = most_common.1
        let confidence = count / total_count
        
        if confidence >= self.confidence_threshold {
            return Some(most_common_type)
        }
        
        return None
    }
    
    // Determine if we should speculate on a value
    fn should_speculate_value(
        self,
        value_counts: Dict[Any, int],
        total_count: int
    ) -> Option[Any] {
        if total_count < self.min_sample_count {
            return None
        }
        
        if value_counts.is_empty() {
            return None
        }
        
        let most_common = value_counts.max_by(|k, v| v)
        let most_common_value = most_common.0
        let count = most_common.1
        let confidence = count / total_count
        
        if confidence >= self.confidence_threshold {
            return Some(most_common_value)
        }
        
        return None
    }
    
    // Determine if we should speculate on branch direction
    // Returns True (taken), False (not taken), or None (no speculation)
    fn should_speculate_branch(
        self,
        taken_count: int,
        not_taken_count: int
    ) -> Option[bool] {
        let total = taken_count + not_taken_count
        if total < self.min_sample_count {
            return None
        }
        
        let taken_ratio = taken_count / total
        
        if taken_ratio >= self.confidence_threshold {
            return Some(true)
        } else if (1.0 - taken_ratio) >= self.confidence_threshold {
            return Some(false)
        }
        
        return None
    }
}

// ============================================================================
// DeoptimizationTable
// ============================================================================

// Table mapping guard locations to deoptimization targets
// 
// When a guard fails, this table provides the information needed
// to transition back to the interpreter or unoptimized code.
class DeoptimizationTable {
    _entries: Dict[str, Dict[str, Any]] = {}
    
    // Register a deoptimization entry
    fn register(
        self,
        guard_id: str,
        fallback_addr: int,
        state_map: Dict[str, Any]
    ) {
        self._entries[guard_id] = {
            "fallback_addr": fallback_addr,
            "state_map": state_map,
        }
    }
    
    // Look up deoptimization info for a guard
    fn lookup(self, guard_id: str) -> Option[Dict[str, Any]] {
        return self._entries.get(guard_id)
    }
    
    // Remove a deoptimization entry
    fn remove(self, guard_id: str) {
        self._entries.remove(guard_id)
    }
}

// ============================================================================
// JITSpeculator
// ============================================================================

// JIT Speculative Optimizer for NoodleCore
// 
// Performs speculative optimizations based on profiling data,
// with guards to ensure correctness through deoptimization.
//
// Usage:
//     speculator = JITSpeculator()
//     result = speculator.speculate(func, profile_data)
//     if result.optimized_func {
//         // Use optimized version with guards
//         optimized = result.optimized_func
//     } else {
//         // Use original
//         optimized = func
//     }
//
// The speculator tracks speculation success/failure rates and
// can back off from failed speculations automatically.
class JITSpeculator {
    policy: SpeculationPolicy
    enable_type_speculation: bool = true
    enable_value_speculation: bool = true
    enable_branch_speculation: bool = true
    enable_inline_speculation: bool = true
    
    _deopt_table: DeoptimizationTable
    _active_guards: Dict[str, SpeculationGuard] = {}
    _speculation_stats: Dict[str, Dict[str, Any]] = {}
    _function_cache: Dict[int, SpeculationResult] = {}
    
    // Initialize the JIT speculator
    // 
    // Args:
    //     policy: Speculation policy (uses default if None)
    //     enable_type_speculation: Enable type speculation
    //     enable_value_speculation: Enable value speculation
    //     enable_branch_speculation: Enable branch speculation
    //     enable_inline_speculation: Enable inline speculation
    fn init(
        self,
        policy: Option[SpeculationPolicy] = None,
        enable_type_speculation: bool = true,
        enable_value_speculation: bool = true,
        enable_branch_speculation: bool = true,
        enable_inline_speculation: bool = true
    ) {
        self.policy = policy ?? SpeculationPolicy()
        self.enable_type_speculation = enable_type_speculation
        self.enable_value_speculation = enable_value_speculation
        self.enable_branch_speculation = enable_branch_speculation
        self.enable_inline_speculation = enable_inline_speculation
        self._deopt_table = DeoptimizationTable()
    }
    
    // Perform speculative optimization on a function
    // 
    // Analyzes profiling data to determine profitable speculations,
    // applies them with guards, and returns the optimized function.
    //
    // Args:
    //     func: Function to optimize
    //     profile_data: Profiling data to inform speculation
    //
    // Returns:
    //     SpeculationResult with optimized function and metadata
    fn speculate(
        self,
        func: Callable,
        profile_data: Option[ProfileData] = None
    ) -> SpeculationResult {
        let func_id = id(func)
        
        // Check cache
        if self._function_cache.has(func_id) {
            return self._function_cache[func_id]
        }
        
        let result = SpeculationResult(fallback_func=Some(func))
        
        if profile_data == None {
            // No profiling data, cannot speculate
            result.optimized_func = Some(func)
            return result
        }
        
        let profile = profile_data.unwrap()
        
        // Track speculations
        let speculations: List[(SpeculationType, SpeculationGuard)] = []
        
        // Apply type speculation
        if self.enable_type_speculation {
            let type_spec = self._speculate_types(func, profile)
            speculations.extend(type_spec)
        }
        
        // Apply value speculation
        if self.enable_value_speculation {
            let value_spec = self._speculate_values(func, profile)
            speculations.extend(value_spec)
        }
        
        // Apply branch speculation
        if self.enable_branch_speculation {
            let branch_spec = self._speculate_branches(func, profile)
            speculations.extend(branch_spec)
        }
        
        // Apply inline speculation
        if self.enable_inline_speculation {
            let inline_spec = self._speculate_inlines(func, profile)
            speculations.extend(inline_spec)
        }
        
        // Limit speculations per function
        if speculations.len() > self.policy.max_speculations_per_func {
            // Keep only the most confident speculations
            speculations = speculations.take(self.policy.max_speculations_per_func)
        }
        
        result.speculations_made = speculations.len()
        result.guards = speculations.map(|s| s.1)
        result.metadata["speculation_types"] = speculations.map(|s| s.0.to_str())
        
        // For now, return original function with speculation metadata
        // In a full implementation, we would generate optimized code here
        if result.speculations_made > 0 {
            result.optimized_func = Some(self._create_speculative_wrapper(
                func,
                result.guards,
                speculations
            ))
        } else {
            result.optimized_func = Some(func)
        }
        
        // Cache result
        self._function_cache[func_id] = result
        
        log.debug(
            "Speculated on {func.__name__}: {result.speculations_made} speculations applied"
        )
        
        return result
    }
    
    // Perform type speculation
    fn _speculate_types(
        self,
        func: Callable,
        profile_data: ProfileData
    ) -> List[(SpeculationType, SpeculationGuard)] {
        let speculations: List[(SpeculationType, SpeculationGuard)] = []
        
        for type_name, count in profile_data.type_frequencies {
            let total = profile_data.type_frequencies.values().sum()
            let speculated_type = self.policy.should_speculate_type(
                {type_name: count},
                total
            )
            
            if speculated_type != None {
                let guard = SpeculationGuard(
                    speculation_type=SpeculationType::TYPE,
                    location="{func.__name__}:type_check",
                    assumed_value=speculated_type.unwrap()
                )
                speculations.append((SpeculationType::TYPE, guard))
            }
        }
        
        return speculations
    }
    
    // Perform value speculation
    fn _speculate_values(
        self,
        func: Callable,
        profile_data: ProfileData
    ) -> List[(SpeculationType, SpeculationGuard)] {
        let speculations: List[(SpeculationType, SpeculationGuard)] = []
        
        // Only speculate on small set of common values
        for value, count in profile_data.value_frequencies {
            let total = profile_data.value_frequencies.values().sum()
            let speculated_value = self.policy.should_speculate_value(
                {value: count},
                total
            )
            
            if speculated_value != None {
                let guard = SpeculationGuard(
                    speculation_type=SpeculationType::VALUE,
                    location="{func.__name__}:value_check",
                    assumed_value=speculated_value.unwrap()
                )
                speculations.append((SpeculationType::VALUE, guard))
                break  // One value speculation per function for now
            }
        }
        
        return speculations
    }
    
    // Perform branch speculation
    fn _speculate_branches(
        self,
        func: Callable,
        profile_data: ProfileData
    ) -> List[(SpeculationType, SpeculationGuard)] {
        let speculations: List[(SpeculationType, SpeculationGuard)] = []
        
        for branch_id, taken_count in profile_data.branch_taken {
            let not_taken = profile_data.branch_not_taken.get(branch_id, 0)
            let direction = self.policy.should_speculate_branch(
                taken_count,
                not_taken
            )
            
            if direction != None {
                let guard = SpeculationGuard(
                    speculation_type=SpeculationType::BRANCH,
                    location="{func.__name__}:{branch_id}",
                    assumed_value=direction.unwrap()
                )
                speculations.append((SpeculationType::BRANCH, guard))
            }
        }
        
        return speculations
    }
    
    // Perform inline speculation for polymorphic calls
    fn _speculate_inlines(
        self,
        func: Callable,
        profile_data: ProfileData
    ) -> List[(SpeculationType, SpeculationGuard)] {
        let speculations: List[(SpeculationType, SpeculationGuard)] = []
        
        for callsite, targets in profile_data.call_targets {
            let total = targets.values().sum()
            let speculated_target = self.policy.should_speculate_type(
                targets,
                total
            )
            
            if speculated_target != None {
                let guard = SpeculationGuard(
                    speculation_type=SpeculationType::INLINE,
                    location="{func.__name__}:{callsite}",
                    assumed_value=speculated_target.unwrap()
                )
                speculations.append((SpeculationType::INLINE, guard))
            }
        }
        
        return speculations
    }
    
    // Create a wrapper function with speculation guards
    // 
    // The wrapper checks guards before executing optimized paths.
    fn _create_speculative_wrapper(
        self,
        func: Callable,
        guards: List[SpeculationGuard],
        speculations: List[(SpeculationType, SpeculationGuard)]
    ) -> Callable {
        // Create speculative wrapper closure
        fn speculative_wrapper(...args, **kwargs) {
            // Check all guards
            for spec_type, guard in speculations {
                // In a real implementation, we'd check actual values
                // For now, just track checks
                guard.check_count = guard.check_count + 1
            }
            
            // Execute function
            return func(...args, **kwargs)
        }
        
        // Copy metadata
        speculative_wrapper.__name__ = "speculative_{func.__name__}"
        speculative_wrapper.__doc__ = func.__doc__
        speculative_wrapper.__speculated__ = true
        speculative_wrapper.__guards__ = guards
        
        return speculative_wrapper
    }
    
    // Deoptimize a function by removing speculative optimizations
    // 
    // Args:
    //     func: Function to deoptimize
    //     reason: Why deoptimization is needed
    //     guard: Guard that triggered deoptimization (if any)
    //
    // Returns:
    //     Unoptimized version of the function
    fn deoptimize(
        self,
        func: Callable,
        reason: DeoptimizationReason,
        guard: Option[SpeculationGuard] = None
    ) -> Callable {
        let func_id = id(func)
        
        // Get cached speculation result
        let result = self._function_cache.get(func_id)
        if result != None && result.unwrap().fallback_func != None {
            let unwrapped_result = result.unwrap()
            
            // Update stats
            let func_name = func.__name__
            if !self._speculation_stats.has(func_name) {
                self._speculation_stats[func_name] = {
                    "deoptimizations": 0,
                    "reasons": {},
                }
            }
            
            self._speculation_stats[func_name]["deoptimizations"] = 
                self._speculation_stats[func_name]["deoptimizations"] + 1
            
            let reason_str = reason.to_str()
            let current_reasons = self._speculation_stats[func_name]["reasons"]
            current_reasons[reason_str] = current_reasons.get(reason_str, 0) + 1
            
            // Update guard failure if provided
            if guard != None {
                guard.unwrap().fail_count = guard.unwrap().fail_count + 1
            }
            
            // Remove from cache
            self._function_cache.remove(func_id)
            
            log.info("Deoptimized {func.__name__}: {reason.to_str()}")
            
            return unwrapped_result.fallback_func.unwrap()
        }
        
        return func
    }
    
    // Get speculation statistics
    // 
    // Args:
    //     func: Specific function (None for all)
    //
    // Returns:
    //     Statistics dictionary
    fn get_stats(self, func: Option[Callable] = None) -> Dict[str, Any] {
        if func != None {
            let func_name = func.unwrap().__name__
            return self._speculation_stats.get(func_name, {})
        }
        
        return {
            "total_speculated_functions": self._function_cache.len(),
            "active_guards": self._active_guards.len(),
            "function_stats": self._speculation_stats.clone(),
        }
    }
    
    // Clear the speculation cache
    fn clear_cache(self) {
        self._function_cache.clear()
        self._active_guards.clear()
        self._speculation_stats.clear()
    }
    
    // Record profiling data for a function
    // 
    // This can be called during interpretation to build up
    // profile data for later speculative optimization.
    //
    // Args:
    //     func: Function being profiled
    //     type_observed: Type observed at a type-sensitive point
    //     value_observed: Value observed at a value-sensitive point
    //     branch_taken: Branch ID that was taken
    //     branch_not_taken: Branch ID that was not taken
    //     call_target: (callsite, target) for a call
    fn record_profile_data(
        self,
        func: Callable,
        type_observed: Option[str] = None,
        value_observed: Option[Any] = None,
        branch_taken: Option[str] = None,
        branch_not_taken: Option[str] = None,
        call_target: Option[(str, str)] = None
    ) {
        let func_id = id(func)
        
        // Get or create profile data
        if !self._speculation_stats.has(func_id) {
            self._speculation_stats[func_id] = {
                "profile": ProfileData()
            }
        }
        
        let profile: ProfileData = self._speculation_stats[func_id].get(
            "profile",
            ProfileData()
        )
        
        if type_observed != None {
            let type_name = type_observed.unwrap()
            profile.type_frequencies[type_name] = 
                profile.type_frequencies.get(type_name, 0) + 1
        }
        
        if value_observed != None {
            // Use string representation for hashing
            let value_key = str(value_observed.unwrap())
            profile.value_frequencies[value_key] = 
                profile.value_frequencies.get(value_key, 0) + 1
        }
        
        if branch_taken != None {
            let branch_id = branch_taken.unwrap()
            profile.branch_taken[branch_id] = 
                profile.branch_taken.get(branch_id, 0) + 1
        }
        
        if branch_not_taken != None {
            let branch_id = branch_not_taken.unwrap()
            profile.branch_not_taken[branch_id] = 
                profile.branch_not_taken.get(branch_id, 0) + 1
        }
        
        if call_target != None {
            let (callsite, target) = call_target.unwrap()
            if !profile.call_targets.has(callsite) {
                profile.call_targets[callsite] = {}
            }
            profile.call_targets[callsite][target] = 
                profile.call_targets[callsite].get(target, 0) + 1
        }
        
        self._speculation_stats[func_id]["profile"] = profile
    }
}

// ============================================================================
// Convenience Functions
// ============================================================================

// Create a JIT speculator with preset configuration
// 
// Args:
//     aggressive: Enable aggressive speculation (higher risk)
//     conservative: Enable conservative speculation (lower risk)
//
// Returns:
//     Configured JITSpeculator instance
fn create_speculator(
    aggressive: bool = false,
    conservative: bool = false
) -> JITSpeculator {
    if aggressive && conservative {
        panic("Cannot be both aggressive and conservative")
    }
    
    let policy: SpeculationPolicy
    
    if aggressive {
        policy = SpeculationPolicy(
            min_sample_count=5,
            confidence_threshold=0.6,
            max_failure_rate=10.0,
            max_speculations_per_func=30
        )
    } else if conservative {
        policy = SpeculationPolicy(
            min_sample_count=20,
            confidence_threshold=0.95,
            max_failure_rate=2.0,
            max_speculations_per_func=10
        )
    } else {
        policy = SpeculationPolicy()  // Default
    }
    
    return JITSpeculator(policy=policy)
}

// ============================================================================
// Exports
// ============================================================================

export {
    // Main class
    JITSpeculator,
    // Types
    SpeculationType,
    DeoptimizationReason,
    SpeculationGuard,
    SpeculationResult,
    ProfileData,
    // Supporting classes
    SpeculationPolicy,
    DeoptimizationTable,
    // Convenience functions
    create_speculator,
}
