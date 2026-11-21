// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// ============================================================================
// Noodle JIT Compiler Main Interface
// 
// High-level JIT compilation interface combining all JIT components.
// ============================================================================

// ============================================================================
// Exceptions
// ============================================================================

class NoodleJITError <: Error {
    // Base exception for Noodle JIT errors.
}

class JITCompilationError <: NoodleJITError {
    // Raised when JIT compilation fails.
}

class JITExecutionError <: NoodleJITError {
    // Raised when JIT execution fails.
}

class JITNotAvailableError <: NoodleJITError {
    // Raised when JIT is not available (e.g., no LLVM).
}

class FunctionNotFoundError <: NoodleJITError {
    // Raised when a function is not found in the JIT module.
}

class ProfilingError <: NoodleJITError {
    // Raised when profiling fails.
}

// ============================================================================
// Hot Path Detection
// ============================================================================

struct HotPathInfo {
    // Information about a hot code path.
    function_name: string
    call_count: int
    total_time: float
    avg_time: float
    is_hot: bool = false
}

class ExecutionCounter {
    // Tracks execution counts for functions.
    
    let _counts: dict<string, int> = {}
    let _times: dict<string, list<float>> = {}
    let _threshold: int
    
    fn init(threshold: int = 100) {
        self._threshold = threshold
    }
    
    fn record(func_name: string, exec_time: float) -> void {
        // Record a function execution.
        if func_name not in self._counts {
            self._counts[func_name] = 0
        }
        self._counts[func_name] = self._counts[func_name] + 1
        
        if func_name not in self._times {
            self._times[func_name] = []
        }
        self._times[func_name].push(exec_time)
    }
    
    fn get_count(func_name: string) -> int {
        // Get execution count for a function.
        return self._counts.get(func_name, 0)
    }
    
    fn is_hot(func_name: string) -> bool {
        // Check if a function is hot (above threshold).
        return self.get_count(func_name) >= self._threshold
    }
}

class HotPathDetector {
    // Detects hot code paths for JIT compilation.
    
    let _counter: ExecutionCounter
    let _time_threshold: float
    let _hot_paths: dict<string, HotPathInfo> = {}
    
    fn init(threshold: int = 100, time_threshold: float = 0.001) {
        self._counter = ExecutionCounter(threshold)
        self._time_threshold = time_threshold
    }
    
    fn record_execution(func_name: string, exec_time: float) -> void {
        // Record a function execution.
        self._counter.record(func_name, exec_time)
        
        // Update hot path info
        if self._counter.is_hot(func_name) {
            let counts = self._counter._counts[func_name]
            let times = self._counter._times[func_name]
            let avg_time = if times.len() > 0 { times.sum() / times.len() } else { 0.0 }
            
            self._hot_paths[func_name] = HotPathInfo {
                function_name: func_name,
                call_count: counts,
                total_time: times.sum(),
                avg_time: avg_time,
                is_hot: true
            }
        }
    }
    
    fn get_hot_paths() -> list<HotPathInfo> {
        // Get all detected hot paths.
        return self._hot_paths.values()
    }
    
    fn is_hot(func_name: string) -> bool {
        // Check if a function is hot.
        return func_name in self._hot_paths
    }
}

// ============================================================================
// JIT Options and Stats
// ============================================================================

enum OptLevel {
    // Optimization levels for JIT compilation.
    NONE = 0
    BASIC = 1
    STANDARD = 2
    AGGRESSIVE = 3
}

struct JITOptions {
    // Configuration options for the JIT compiler.
    opt_level: int = 2
    enable_profiling: bool = true
    hot_threshold: int = 100
    cache_size: int = 1000
    debug_info: bool = false
    target_arch: string? = null
}

struct JITStats {
    // Statistics about JIT compilation and execution.
    total_compilations: int = 0
    total_executions: int = 0
    cache_hits: int = 0
    cache_misses: int = 0
    hot_functions: int = 0
    total_compile_time: float = 0.0
    total_exec_time: float = 0.0
}

// ============================================================================
// Main JIT Compiler
// ============================================================================

class NoodleJIT {
    /*
    Main JIT compiler interface for Noodle language.
    
    Combines hot path detection, caching, and compilation into
    a unified interface.
    
    Usage:
        jit = NoodleJIT(opt_level=2)
        jit.compile_module(source_code)
        result = jit.call("main")
    */
    
    let _options: JITOptions
    let _hot_detector: HotPathDetector
    let _compiled: dict<string, any> = {}
    let _stats: JITStats
    
    fn init(options: JITOptions? = null) {
        /*
        Initialize the JIT compiler.
        
        Args:
            options: JIT configuration options
        */
        self._options = options ?? JITOptions {}
        self._hot_detector = HotPathDetector(threshold=self._options.hot_threshold)
        self._stats = JITStats {}
    }
    
    fn stats() -> JITStats {
        // Get JIT statistics.
        return self._stats
    }
    
    fn compile(source: string, name: string? = null) -> any {
        /*
        Compile source code.
        
        Args:
            source: Source code to compile
            name: Optional name for the module
        
        Returns:
            Compiled module
        */
        let start = time.now()
        
        // Placeholder - actual compilation would go through NIR
        let module_name = name ?? "<anonymous>"
        
        self._stats.total_compilations += 1
        self._stats.total_compile_time += time.now() - start
        
        print("[JIT] Compiled module: " + module_name)
        return {"name": module_name, "source": source}
    }
    
    fn compile_module(source: string, name: string? = null) -> any {
        // Alias for compile().
        return self.compile(source, name)
    }
    
    fn call(func_name: string, ...args, **kwargs) -> any {
        /*
        Call a compiled function.
        
        Args:
            func_name: Name of the function to call
            *args: Positional arguments
            **kwargs: Keyword arguments
        
        Returns:
            Function result
        */
        let start = time.now()
        
        // Placeholder - actual execution would run compiled code
        self._stats.total_executions += 1
        self._stats.total_exec_time += time.now() - start
        
        // Debug log
        // print("[JIT] Called function: " + func_name)
        return null
    }
    
    fn is_compiled(func_name: string) -> bool {
        // Check if a function is compiled.
        return func_name in self._compiled
    }
    
    fn get_hot_paths() -> list<HotPathInfo> {
        // Get detected hot paths.
        return self._hot_detector.get_hot_paths()
    }
    
    fn enable_profiling() -> void {
        // Enable profiling for hot path detection.
        self._options.enable_profiling = true
    }
    
    fn disable_profiling() -> void {
        // Disable profiling.
        self._options.enable_profiling = false
    }
}

// ============================================================================
// Convenience Functions
// ============================================================================

fn create_jit(opt_level: int = 2, **kwargs) -> NoodleJIT {
    /*
    Create a new JIT compiler instance.
    
    Args:
        opt_level: Optimization level (0-3)
        **kwargs: Additional options
    
    Returns:
        NoodleJIT instance
    */
    let options = JITOptions { opt_level: opt_level, ...kwargs }
    return NoodleJIT(options)
}

fn compile_module(source: string, opt_level: int = 2) -> any {
    /*
    Compile a module with default settings.
    
    Args:
        source: Source code
        opt_level: Optimization level
    
    Returns:
        Compiled module
    */
    let jit = create_jit(opt_level)
    return jit.compile(source)
}

fn execute_module(source: string, func_name: string = "main", ...args, **kwargs) -> any {
    /*
    Compile and execute a module.
    
    Args:
        source: Source code
        func_name: Function to call
        *args: Positional arguments
        **kwargs: Keyword arguments
    
    Returns:
        Function result
    */
    let jit = create_jit()
    jit.compile(source)
    return jit.call(func_name, ...args, **kwargs)
}

fn enable_profiling(jit: NoodleJIT) -> void {
    // Enable profiling for a JIT instance.
    jit.enable_profiling()
}

fn get_jit_info() -> dict<string, any> {
    // Get information about JIT capabilities.
    return {
        "available": true,
        "opt_levels": [0, 1, 2, 3],
        "features": ["hot_path_detection", "caching", "profiling"]
    }
}
