// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// JIT Profiling Hooks - Profile-Guided Optimization (PGO)
// 
// Provides hooks for profiling JIT-compiled functions and collecting
// data for profile-guided optimization.
//
// Features:
// - Function call counting
// - Execution time tracking
// - Hot path identification
// - Profile data export/import
// - Integration with JIT optimizer
//
// Usage:
//     hooks = ProfilingHooks()
//     
//     // Enable profiling
//     hooks.enable()
//     
//     // Run workload
//     run_benchmark()
//     
//     // Get profile data
//     profile = hooks.get_profile()
//     
//     // Export for later use
//     hooks.export_profile("profile.json")

use json
use time
use threading
use path

// FunctionProfile - Profile data for a single function
struct FunctionProfile {
    name: str,
    call_count: int = 0,
    total_time_ns: int = 0,
    min_time_ns: int = int_max,
    max_time_ns: int = 0
}

impl FunctionProfile {
    // Calculate average time in nanoseconds
    fn avg_time_ns(self) -> float {
        if self.call_count == 0 {
            return 0.0
        }
        return self.total_time_ns as float / self.call_count as float
    }
    
    // Calculate average time in milliseconds
    fn avg_time_ms(self) -> float {
        return self.avg_time_ns() / 1_000_000.0
    }
    
    // Calculate total time in milliseconds
    fn total_time_ms(self) -> float {
        return self.total_time_ns as float / 1_000_000.0
    }
    
    // Convert to dictionary for serialization
    fn to_dict(self) -> dict {
        return {
            "name": self.name,
            "call_count": self.call_count,
            "total_time_ns": self.total_time_ns,
            "min_time_ns": if self.min_time_ns == int_max { 0 } else { self.min_time_ns },
            "max_time_ns": self.max_time_ns,
            "avg_time_ns": self.avg_time_ns(),
            "avg_time_ms": self.avg_time_ms(),
            "total_time_ms": self.total_time_ms()
        }
    }
}

// ProfileData - Complete profile data for PGO
struct ProfileData {
    functions: dict<str, FunctionProfile> = {},
    total_samples: int = 0,
    profile_duration_ns: int = 0,
    hot_threshold: float = 0.05,      // 5% of total time = hot
    cold_threshold: float = 0.001     // 0.1% of total time = cold
}

impl ProfileData {
    // Get the top N hottest functions by total time
    fn get_hot_functions(self, top_n: int = 10) -> list<FunctionProfile> {
        let sorted = self.functions.values()
            .sort_by(|a, b| b.total_time_ns - a.total_time_ns)
        return sorted[:top_n]
    }
    
    // Get functions that are rarely called
    fn get_cold_functions(self) -> list<FunctionProfile> {
        return self.functions.values()
            .filter(|f| f.call_count <= 1)
            .collect()
    }
    
    // Check if a function is a hot path
    fn is_hot(self, func_name: str) -> bool {
        if not self.functions.has(func_name) {
            return false
        }
        let func = self.functions[func_name]
        if self.profile_duration_ns == 0 {
            return false
        }
        return (func.total_time_ns as float / self.profile_duration_ns as float) >= self.hot_threshold
    }
    
    // Check if a function is a cold path
    fn is_cold(self, func_name: str) -> bool {
        if not self.functions.has(func_name) {
            return true
        }
        let func = self.functions[func_name]
        if self.profile_duration_ns == 0 {
            return true
        }
        return (func.total_time_ns as float / self.profile_duration_ns as float) <= self.cold_threshold
    }
    
    // Get inline recommendations based on profile data
    fn get_inline_recommendations(self) -> dict<str, str> {
        let recommendations = {}
        for (name, func) in self.functions {
            if self.is_hot(name) and func.avg_time_ns() < 1000.0 {
                // Hot and small
                recommendations[name] = "INLINE"
            } else if self.is_cold(name) {
                recommendations[name] = "NO_INLINE"
            } else {
                recommendations[name] = "DEFAULT"
            }
        }
        return recommendations
    }
    
    // Convert to dictionary for serialization
    fn to_dict(self) -> dict {
        let funcs_dict = {}
        for (k, v) in self.functions {
            funcs_dict[k] = v.to_dict()
        }
        
        return {
            "functions": funcs_dict,
            "total_samples": self.total_samples,
            "profile_duration_ns": self.profile_duration_ns,
            "hot_threshold": self.hot_threshold,
            "cold_threshold": self.cold_threshold,
            "hot_functions": self.get_hot_functions().map(|f| f.name),
            "cold_functions": self.get_cold_functions().map(|f| f.name),
            "inline_recommendations": self.get_inline_recommendations()
        }
    }
}

// ProfilingHooks - Profiling hooks for JIT-compiled functions with PGO support
//
// Thread-safe implementation for collecting profile data during
// execution for profile-guided optimization.
//
// Usage:
//     hooks = ProfilingHooks()
//     hooks.enable()
//     
//     // Decorate functions or use manually
//     @hooks.profile
//     fn my_function() {
//         // ...
//     }
//     
//     // Or manual instrumentation
//     hooks.on_enter("my_function")
//     // ... function body ...
//     hooks.on_exit("my_function")
//     
//     // Get results
//     profile = hooks.get_profile()

class ProfilingHooks {
    _enabled: bool = false,
    _profile: ProfileData = ProfileData(),
    _lock: threading.RLock,
    _start_times: dict<str, float> = {},
    _profile_start_time: float? = null
    
    // Initialize profiling hooks
    // 
    // Args:
    //     enabled: Whether profiling is enabled by default
    fn init(enabled: bool = false) {
        self._enabled = enabled
        self._profile = ProfileData()
        self._lock = threading.RLock()
        self._start_times = {}
        self._profile_start_time = null
    }
    
    // Enable profiling
    fn enable(self) {
        self._lock.acquire()
        self._enabled = true
        self._profile_start_time = time.perf_counter_ns()
        self._lock.release()
    }
    
    // Disable profiling
    fn disable(self) {
        self._lock.acquire()
        if self._profile_start_time != null {
            self._profile.profile_duration_ns = time.perf_counter_ns() - self._profile_start_time!
        }
        self._enabled = false
        self._lock.release()
    }
    
    // Check if profiling is enabled
    fn is_enabled(self) -> bool {
        return self._enabled
    }
    
    // Called when a function is entered
    //
    // Args:
    //     func: The function being entered (can be string name or callable)
    fn on_enter(self, func: any) {
        if not self._enabled {
            return
        }
        
        let func_name = self._get_func_name(func)
        
        self._lock.acquire()
        self._start_times[func_name] = time.perf_counter_ns()
        self._lock.release()
    }
    
    // Called when a function exits
    //
    // Args:
    //     func: The function being exited (can be string name or callable)
    fn on_exit(self, func: any) {
        if not self._enabled {
            return
        }
        
        let func_name = self._get_func_name(func)
        
        self._lock.acquire()
        
        if not self._start_times.has(func_name) {
            self._lock.release()
            return
        }
        
        let elapsed_ns = time.perf_counter_ns() - self._start_times[func_name]
        self._start_times.delete(func_name)
        
        // Update profile
        if not self._profile.functions.has(func_name) {
            self._profile.functions[func_name] = FunctionProfile(name: func_name)
        }
        
        let profile = self._profile.functions[func_name]
        profile.call_count += 1
        profile.total_time_ns += elapsed_ns
        profile.min_time_ns = min(profile.min_time_ns, elapsed_ns)
        profile.max_time_ns = max(profile.max_time_ns, elapsed_ns)
        self._profile.total_samples += 1
        
        self._lock.release()
    }
    
    // Decorator to profile a function
    //
    // Args:
    //     func: The function to profile
    //
    // Returns:
    //     Wrapped function that collects profile data
    fn profile(self, func: fn) -> fn {
        fn wrapper(*args, **kwargs) {
            self.on_enter(func)
            try {
                let result = func(*args, **kwargs)
                return result
            } finally {
                self.on_exit(func)
            }
        }
        wrapper.__name__ = func.__name__
        wrapper.__doc__ = func.__doc__
        return wrapper
    }
    
    // Get the current profile data
    fn get_profile(self) -> ProfileData {
        self._lock.acquire()
        let result = self._profile
        self._lock.release()
        return result
    }
    
    // Get the top N hottest functions
    fn get_hot_functions(self, top_n: int = 10) -> list<FunctionProfile> {
        return self._profile.get_hot_functions(top_n)
    }
    
    // Get inline recommendations for the optimizer
    fn get_inline_recommendations(self) -> dict<str, str> {
        return self._profile.get_inline_recommendations()
    }
    
    // Export profile data to JSON file
    //
    // Args:
    //     path: Path to save the profile data
    fn export_profile(self, path: str) {
        self._lock.acquire()
        let data = self._profile.to_dict()
        self._lock.release()
        
        Path(path).write_text(json.dumps(data, indent: 2))
    }
    
    // Import profile data from JSON file
    //
    // Args:
    //     path: Path to load the profile data from
    fn import_profile(self, path: str) {
        let data = json.loads(Path(path).read_text())
        
        self._lock.acquire()
        
        self._profile = ProfileData(
            total_samples: data.get("total_samples", 0),
            profile_duration_ns: data.get("profile_duration_ns", 0),
            hot_threshold: data.get("hot_threshold", 0.05),
            cold_threshold: data.get("cold_threshold", 0.001)
        )
        
        let funcs = data.get("functions", {})
        for (name, func_data) in funcs {
            self._profile.functions[name] = FunctionProfile(
                name: name,
                call_count: func_data.get("call_count", 0),
                total_time_ns: func_data.get("total_time_ns", 0),
                min_time_ns: func_data.get("min_time_ns", 0),
                max_time_ns: func_data.get("max_time_ns", 0)
            )
        }
        
        self._lock.release()
    }
    
    // Reset all profile data
    fn reset(self) {
        self._lock.acquire()
        self._profile = ProfileData()
        self._start_times.clear()
        self._profile_start_time = null
        if self._enabled {
            self._profile_start_time = time.perf_counter_ns()
        }
        self._lock.release()
    }
    
    // Get function name from various input types
    fn _get_func_name(self, func: any) -> str {
        if func is str {
            return func
        } else if callable(func) {
            return func.__name__ ?? str(func)
        } else {
            return str(func)
        }
    }
    
    // Get a summary string of the profile data
    fn summary(self) -> str {
        let hot = self.get_hot_functions(5)
        
        let lines = [
            "=== PGO Profile Summary ===",
            "Total samples: {self._profile.total_samples}",
            "Functions profiled: {len(self._profile.functions)}",
            "",
            "Top 5 hot functions:"
        ]
        
        for (i, func) in enumerate(hot, 1) {
            lines.push(
                "  {i}. {func.name}: {func.call_count} calls, " +
                "{func.total_time_ms():.2f}ms total, {func.avg_time_ms():.4f}ms avg"
            )
        }
        
        let inline_recs = self.get_inline_recommendations()
        let inline_count = inline_recs.values().filter(|v| v == "INLINE").count()
        
        lines.extend([
            "",
            "Inline recommendations: {inline_count} functions to inline",
            "Profile duration: {self._profile.profile_duration_ns / 1_000_000:.2f}ms"
        ])
        
        return lines.join("\n")
    }
}

// Global profiling hooks instance
let _global_hooks: ProfilingHooks? = null

// Get the global profiling hooks instance
fn get_profiling_hooks() -> ProfilingHooks {
    if _global_hooks == null {
        _global_hooks = ProfilingHooks()
    }
    return _global_hooks!
}

// Enable global profiling
fn enable_profiling() {
    get_profiling_hooks().enable()
}

// Disable global profiling
fn disable_profiling() {
    get_profiling_hooks().disable()
}

// Get global profile data
fn get_profile() -> ProfileData {
    return get_profiling_hooks().get_profile()
}
