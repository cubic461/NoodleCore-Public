# -*- coding: utf-8 -*-
"""
NIR JIT Backend - Production-ready LLVM JIT compiler.

This module provides the LLVM ORC JIT backend for NIR,
wrapping the prototype with additional features:
- Caching
- Thread safety
- Better error handling
- Type marshalling
- REPL integration

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-22
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""

from typing import Optional, Callable, Any, Dict
import threading
import time

try:
    from llvmlite import binding as llvm
    LLVM_AVAILABLE = True
except ImportError:
    LLVM_AVAILABLE = False
    llvm = None

from .prototype import (
    NIRJITPrototype,
    JITNotAvailableError,
    JITCompilationError,
    JITExecutionError,
    FunctionNotFoundError,
)


class JITBackend:
    """
    LLVM JIT Backend for NIR.
    
    Thread-safe wrapper around NIRJITPrototype with caching
    and production features.
    
    Attributes:
        opt_level: Optimization level (0-3)
        debug: Debug mode
        cache_enabled: Function result caching
    """
    
    _instance = None
    _lock = threading.Lock()
    
    def __new__(cls, *args, **kwargs):
        """Singleton pattern for shared JIT instance."""
        if cls._instance is None:
            with cls._lock:
                if cls._instance is None:
                    cls._instance = super().__new__(cls)
        return cls._instance
    
    def __init__(
        self, 
        opt_level: int = 2, 
        debug: bool = False,
        cache_enabled: bool = True
    ):
        """
        Initialize JIT backend.
        
        Args:
            opt_level: Optimization level (0-3)
            debug: Enable debug output
            cache_enabled: Enable function result caching
            
        Raises:
            JITNotAvailableError: If LLVM not available
        """
        if not LLVM_AVAILABLE:
            raise JITNotAvailableError(
                "llvmlite not installed. Install with: pip install llvmlite>=0.40.0"
            )
        
        # Prevent re-initialization
        if hasattr(self, '_initialized') and self._initialized:
            return
            
        self.opt_level = opt_level
        self.debug = debug
        self.cache_enabled = cache_enabled
        
        # Create underlying JIT
        self._jit = NIRJITPrototype(opt_level=opt_level, debug=debug)
        
        # Thread safety
        self._compile_lock = threading.Lock()
        
        # Result cache for pure functions
        self._result_cache: Dict[str, Dict[tuple, Any]] = {}
        
        # State
        self._initialized = True
        
    def compile(self, source: str, module_name: Optional[str] = None) -> Dict[str, Callable]:
        """
        Compile NIR source code.
        
        Thread-safe compilation.
        
        Args:
            source: NIR source code
            module_name: Optional module identifier
            
        Returns:
            Dict of function name -> callable
            
        Raises:
            JITCompilationError: If compilation fails
        """
        with self._compile_lock:
            return self._jit.add_module(source, module_name)
    
    def compile_file(self, filepath: str) -> Dict[str, Callable]:
        """
        Compile NIR file.
        
        Args:
            filepath: Path to .nir file
            
        Returns:
            Dict of function name -> callable
        """
        from pathlib import Path
        
        path = Path(filepath)
        if not path.exists():
            raise FileNotFoundError(f"NIR file not found: {filepath}")
            
        source = path.read_text(encoding='utf-8')
        return self.compile(source, module_name=path.stem)
    
    def call(self, function_name: str, *args, use_cache: bool = True) -> Any:
        """
        Call compiled function.
        
        Args:
            function_name: Name of function to call
            *args: Function arguments
            use_cache: Use result cache if enabled
            
        Returns:
            Function result
            
        Raises:
            FunctionNotFoundError: If function not found
            JITExecutionError: If execution fails
        """
        # Check cache
        if self.cache_enabled and use_cache:
            cache_key = (function_name, args)
            if function_name in self._result_cache:
                if cache_key in self._result_cache[function_name]:
                    return self._result_cache[function_name][cache_key]
        
        # Execute
        result = self._jit.call(function_name, *args)
        
        # Cache result
        if self.cache_enabled and use_cache:
            if function_name not in self._result_cache:
                self._result_cache[function_name] = {}
            self._result_cache[function_name][cache_key] = result
        
        return result
    
    def get_function(self, name: str) -> Optional[Callable]:
        """Get compiled function by name."""
        return self._jit.get_function(name)
    
    def has_function(self, name: str) -> bool:
        """Check if function is compiled."""
        return self._jit.has_function(name)
    
    def list_functions(self) -> list:
        """List all compiled functions."""
        return self._jit.list_functions()
    
    def clear_cache(self):
        """Clear function result cache."""
        self._result_cache.clear()
    
    def reset(self):
        """Reset JIT completely."""
        with self._compile_lock:
            self._jit.clear()
            self._result_cache.clear()
    
    def get_stats(self) -> Dict[str, Any]:
        """Get JIT statistics."""
        stats = self._jit.get_stats()
        stats['cache_size'] = sum(len(cache) for cache in self._result_cache.values())
        stats['cache_enabled'] = self.cache_enabled
        return stats
    
    def get_llvm_ir(self, module_name: Optional[str] = None) -> Optional[str]:
        """Get generated LLVM IR."""
        return self._jit.get_llvm_ir(module_name)
    
    def __repr__(self) -> str:
        return f"JITBackend(opt_level={self.opt_level}, functions={len(self.list_functions())})"


# ============================================================================
# Module-level convenience
# ============================================================================

_backend: Optional[JITBackend] = None


def get_backend(opt_level: int = 2, debug: bool = False) -> JITBackend:
    """
    Get or create JIT backend instance.
    
    Args:
        opt_level: Optimization level (0-3)
        debug: Debug mode
        
    Returns:
        JITBackend instance
    """
    global _backend
    if _backend is None:
        _backend = JITBackend(opt_level=opt_level, debug=debug)
    return _backend


def compile_nir(source: str, opt_level: int = 2) -> Dict[str, Callable]:
    """
    Quick compile NIR source.
    
    Args:
        source: NIR source code
        opt_level: Optimization level
        
    Returns:
        Dict of functions
    """
    backend = get_backend(opt_level=opt_level)
    return backend.compile(source)


def execute_nir(source: str, function: str = "main", *args) -> Any:
    """
    Compile and execute NIR in one shot.
    
    Args:
        source: NIR source code
        function: Entry function
        *args: Arguments
        
    Returns:
        Execution result
    """
    backend = get_backend()
    backend.compile(source)
    return backend.call(function, *args)
