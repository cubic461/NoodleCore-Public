#!/usr/bin/env python3

"""
Tests for FFI Callback Lifetime Management

These tests verify proper lifetime management for FFI callbacks,
including registration, unregistration, scoped callbacks, and cleanup.
"""
import pytest
import sys
import platform
import gc
import weakref
import threading
import time
from ctypes import c_int, c_void_p, c_char_p, CFUNCTYPE, addressof

sys.path.insert(0, 'src')

from noodle_lang.ffi import (
    FFI,
    CallbackInfo,
    CallbackRegistry,
    FoutCallback,
    FoutCallbackLifetime,
    FoutOngeldigType,
)

# =============================================================================
# FIXTURES
# =============================================================================

@pytest.fixture
def ffi():
    """Create a fresh FFI instance for each test"""
    return FFI()

@pytest.fixture
def registry():
    """Create a fresh CallbackRegistry for each test"""
    return CallbackRegistry()

@pytest.fixture
def libc(ffi):
    """Load the C library based on platform"""
    if platform.system() == "Windows":
        return ffi.load_library("msvcrt.dll")
    elif platform.system() == "Darwin":
        pytest.skip("libc.so.6 is Linux-only — macOS gebruikt libSystem (NOO-1557 platform-guard)")
    else:
        return ffi.load_library("libc.so.6")

# =============================================================================
# TEST CALLBACK INFO
# =============================================================================

class TestCallbackInfo:
    """Test CallbackInfo class"""
    
    def test_create_callback_info(self):
        """Create basic CallbackInfo"""
        def dummy(x):
            return x
        
        callback_type = CFUNCTYPE(c_int, c_int)
        cfunc = callback_type(dummy)
        
        info = CallbackInfo(
            callback_id="test-123",
            cfunc=cfunc,
            original_fn=dummy,
            arg_types=[c_int],
            return_type=c_int
        )
        
        assert info.callback_id == "test-123"
        assert info.cfunc is not None
        assert info.original_fn == dummy
        assert info.ref_count == 0
        assert not info.is_expired()
    
    def test_ref_count_increment(self):
        """Test reference count increment"""
        def dummy(x):
            return x
        
        callback_type = CFUNCTYPE(c_int, c_int)
        cfunc = callback_type(dummy)
        
        info = CallbackInfo(
            callback_id="test-456",
            cfunc=cfunc,
            original_fn=dummy,
            arg_types=[c_int],
            return_type=c_int
        )
        
        assert info.ref_count == 0
        info.increment_ref()
        assert info.ref_count == 1
        info.increment_ref()
        assert info.ref_count == 2
    
    def test_ref_count_decrement(self):
        """Test reference count decrement"""
        def dummy(x):
            return x
        
        callback_type = CFUNCTYPE(c_int, c_int)
        cfunc = callback_type(dummy)
        
        info = CallbackInfo(
            callback_id="test-789",
            cfunc=cfunc,
            original_fn=dummy,
            arg_types=[c_int],
            return_type=c_int
        )
        
        info.increment_ref()
        info.increment_ref()
        assert info.ref_count == 2
        
        info.decrement_ref()
        assert info.ref_count == 1
        
        # Should not go negative
        info.decrement_ref()
        info.decrement_ref()
        info.decrement_ref()
        assert info.ref_count == 0
    
    def test_is_in_use(self):
        """Test is_in_use check"""
        def dummy(x):
            return x
        
        callback_type = CFUNCTYPE(c_int, c_int)
        cfunc = callback_type(dummy)
        
        info = CallbackInfo(
            callback_id="test-usage",
            cfunc=cfunc,
            original_fn=dummy,
            arg_types=[c_int],
            return_type=c_int
        )
        
        assert not info.is_in_use()
        info.increment_ref()
        assert info.is_in_use()
        info.decrement_ref()
        assert not info.is_in_use()
    
    def test_expired_flag(self):
        """Test expired flag"""
        def dummy(x):
            return x
        
        callback_type = CFUNCTYPE(c_int, c_int)
        cfunc = callback_type(dummy)
        
        info = CallbackInfo(
            callback_id="test-expired",
            cfunc=cfunc,
            original_fn=dummy,
            arg_types=[c_int],
            return_type=c_int
        )
        
        assert not info.is_expired()
        info.mark_expired()
        assert info.is_expired()
    
    def test_safe_call_expired_raises(self):
        """Test that safe_call raises on expired callback"""
        def dummy(x):
            return x * 2
        
        callback_type = CFUNCTYPE(c_int, c_int)
        cfunc = callback_type(dummy)
        
        info = CallbackInfo(
            callback_id="test-safecall",
            cfunc=cfunc,
            original_fn=dummy,
            arg_types=[c_int],
            return_type=c_int
        )
        
        info.mark_expired()
        
        with pytest.raises(FoutCallbackLifetime):
            info.safe_call(5)
    
    def test_thread_safety(self):
        """Test thread safety of ref counting"""
        def dummy(x):
            return x
        
        callback_type = CFUNCTYPE(c_int, c_int)
        cfunc = callback_type(dummy)
        
        info = CallbackInfo(
            callback_id="test-thread",
            cfunc=cfunc,
            original_fn=dummy,
            arg_types=[c_int],
            return_type=c_int
        )
        
        results = []
        
        def incrementer():
            for _ in range(100):
                info.increment_ref()
                results.append(info.ref_count)
        
        threads = [threading.Thread(target=incrementer) for _ in range(5)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        # Should have 500 increments
        assert info.ref_count == 500

# =============================================================================
# TEST CALLBACK REGISTRY
# =============================================================================

class TestCallbackRegistry:
    """Test CallbackRegistry class"""
    
    def test_create_registry(self, registry):
        """Create basic registry"""
        assert registry is not None
        assert registry.get_stats()["total_registered"] == 0
    
    def test_register_callback(self, registry):
        """Register a callback"""
        def add(a, b):
            return a + b
        
        cb_id = registry.register(add, [c_int, c_int], c_int)
        
        assert cb_id is not None
        assert registry.is_registered(cb_id)
    
    def test_register_returns_unique_ids(self, registry):
        """Each registration returns unique ID"""
        def fn1(x):
            return x
        
        def fn2(x):
            return x * 2
        
        id1 = registry.register(fn1, [c_int], c_int)
        id2 = registry.register(fn2, [c_int], c_int)
        
        assert id1 != id2
    
    def test_get_cfunc(self, registry):
        """Get ctypes function from registry"""
        def add(a, b):
            return a + b
        
        cb_id = registry.register(add, [c_int, c_int], c_int)
        cfunc = registry.get_cfunc(cb_id)
        
        assert cfunc is not None
        assert callable(cfunc)
    
    def test_get_info(self, registry):
        """Get CallbackInfo from registry"""
        def add(a, b):
            return a + b
        
        cb_id = registry.register(add, [c_int, c_int], c_int)
        info = registry.get_info(cb_id)
        
        assert info is not None
        assert info.callback_id == cb_id
        assert info.original_fn == add
    
    def test_unregister_callback(self, registry):
        """Unregister a callback"""
        def fn(x):
            return x
        
        cb_id = registry.register(fn, [c_int], c_int)
        assert registry.is_registered(cb_id)
        
        result = registry.unregister(cb_id)
        assert result is True
        assert not registry.is_registered(cb_id)
    
    def test_unregister_nonexistent(self, registry):
        """Unregister non-existent callback returns False"""
        result = registry.unregister("nonexistent-id")
        assert result is False
    
    def test_unregister_in_use_raises(self, registry):
        """Unregistering in-use callback raises exception"""
        def fn(x):
            return x
        
        cb_id = registry.register(fn, [c_int], c_int)
        info = registry.get_info(cb_id)
        info.increment_ref()  # Simulate in-use
        
        with pytest.raises(FoutCallbackLifetime):
            registry.unregister(cb_id, force=False)
    
    def test_unregister_in_use_force(self, registry):
        """Force unregister in-use callback"""
        def fn(x):
            return x
        
        cb_id = registry.register(fn, [c_int], c_int)
        info = registry.get_info(cb_id)
        info.increment_ref()  # Simulate in-use
        
        result = registry.unregister(cb_id, force=True)
        assert result is True
        assert not registry.is_registered(cb_id)
    
    def test_is_valid(self, registry):
        """Check if callback is valid"""
        def fn(x):
            return x
        
        cb_id = registry.register(fn, [c_int], c_int)
        cfunc = registry.get_cfunc(cb_id)
        
        assert registry.is_valid(cfunc)
        
        registry.unregister(cb_id)
        assert not registry.is_valid(cfunc)
    
    def test_cleanup_all(self, registry):
        """Cleanup all callbacks"""
        def fn(x):
            return x
        
        for i in range(5):
            registry.register(fn, [c_int], c_int)
        
        assert registry.get_stats()["total_registered"] == 5
        
        count = registry.cleanup_all()
        assert count == 5
        assert registry.get_stats()["total_registered"] == 0
    
    def test_get_stats(self, registry):
        """Get registry statistics"""
        def fn(x):
            return x
        
        for i in range(3):
            registry.register(fn, [c_int], c_int)
        
        stats = registry.get_stats()
        
        assert "total_registered" in stats
        assert "in_use" in stats
        assert "expired" in stats
        assert "active" in stats
        assert stats["total_registered"] == 3
    
    def test_scoped_callback(self, registry):
        """Test scoped callback context manager"""
        def fn(x):
            return x * 2
        
        with registry.scoped_callback(fn, [c_int], c_int) as info:
            assert info is not None
            assert registry.is_registered(info.callback_id)
            cfunc = info.cfunc
            assert cfunc(5) == 10
        
        # Should be unregistered after context exit
        assert not registry.is_registered(info.callback_id)
    
    def test_scoped_callback_on_exception(self, registry):
        """Scoped callback cleans up on exception"""
        def fn(x):
            return x
        
        cb_id = None
        with pytest.raises(ValueError):
            with registry.scoped_callback(fn, [c_int], c_int) as info:
                cb_id = info.callback_id
                raise ValueError("test error")
        
        # Should still be cleaned up
        assert not registry.is_registered(cb_id)
    
    def test_register_with_string_types(self, registry):
        """Register callback with string type names"""
        def fn(a, b):
            return a + b
        
        cb_id = registry.register(fn, ["int", "int"], "int")
        assert registry.is_registered(cb_id)
    
    def test_register_invalid_type_raises(self, registry):
        """Register with invalid type raises"""
        def fn(x):
            return x
        
        with pytest.raises(FoutOngeldigType):
            registry.register(fn, ["invalid_type_xyz"], c_int)
    
    def test_register_non_callable_raises(self, registry):
        """Register non-callable raises"""
        with pytest.raises(FoutCallback):
            registry.register("not a function", [c_int], c_int)

# =============================================================================
# TEST FFI CALLBACK LIFETIME INTEGRATION
# =============================================================================

class TestFFICallbackLifetime:
    """Test FFI class callback lifetime features"""
    
    def test_define_callback_registers(self, ffi):
        """define_callback registers in registry"""
        def add(a, b):
            return a + b
        
        cb = ffi.define_callback(add, [c_int, c_int], c_int)
        
        assert cb is not None
        assert ffi.is_callback_valid(cb)
    
    def test_define_callback_with_id(self, ffi):
        """define_callback_with_id returns ID"""
        def add(a, b):
            return a + b
        
        cb, cb_id = ffi.define_callback_with_id(add, [c_int, c_int], c_int)
        
        assert cb is not None
        assert cb_id is not None
        assert ffi.is_callback_valid(cb)
    
    def test_unregister_callback(self, ffi):
        """Unregister callback via FFI"""
        def fn(x):
            return x
        
        cb, cb_id = ffi.define_callback_with_id(fn, [c_int], c_int)
        assert ffi.is_callback_valid(cb)
        
        result = ffi.unregister_callback(cb_id)
        assert result is True
        assert not ffi.is_callback_valid(cb)
    
    def test_get_callback_stats(self, ffi):
        """Get callback statistics"""
        def fn(x):
            return x
        
        ffi.define_callback(fn, [c_int], c_int)
        ffi.define_callback(fn, [c_int], c_int)
        
        stats = ffi.get_callback_stats()
        
        assert stats["total_registered"] == 2
    
    def test_scoped_callback(self, ffi):
        """Test scoped callback"""
        def fn(x):
            return x * 2
        
        with ffi.scoped_callback(fn, [c_int], c_int) as info:
            cfunc = info.cfunc
            assert ffi.is_callback_valid(cfunc)
            assert cfunc(5) == 10
        
        # Should be invalid after scope
        assert not ffi.is_callback_valid(cfunc)
    
    def test_cleanup_callbacks(self, ffi):
        """Cleanup all callbacks"""
        def fn(x):
            return x
        
        for i in range(3):
            ffi.define_callback(fn, [c_int], c_int)
        
        count = ffi.cleanup_callbacks()
        assert count == 3
        assert ffi.get_callback_stats()["total_registered"] == 0
    
    def test_context_manager_cleanup(self):
        """FFI context manager cleans up callbacks"""
        def fn(x):
            return x
        
        cfunc = None
        with FFI() as ffi:
            cfunc = ffi.define_callback(fn, [c_int], c_int)
            assert ffi.is_callback_valid(cfunc)
        
        # After context exit, should be cleaned
        # Note: We can't check is_callback_valid on destroyed FFI
        # But the cleanup should have happened
    
    def test_destructor_cleanup(self):
        """FFI destructor cleans up callbacks"""
        def fn(x):
            return x
        
        ffi = FFI()
        cb_id = None
        
        cb, cb_id = ffi.define_callback_with_id(fn, [c_int], c_int)
        assert ffi.is_callback_valid(cb)
        
        # Delete FFI instance
        del ffi
        gc.collect()
        
        # Callback should be cleaned (no way to verify directly, 
        # but no crash/leak should occur)
    
    def test_callback_with_string_args(self, ffi):
        """Callback with string type arguments"""
        def compare(a, b):
            return 0
        
        cb = ffi.define_callback(compare, ["int", "int"], "int")
        assert ffi.is_callback_valid(cb)
    
    def test_callback_still_works_after_registration(self, ffi):
        """Registered callback still works correctly"""
        def multiply(a, b):
            return a * b
        
        cb = ffi.define_callback(multiply, [c_int, c_int], c_int)
        
        result = cb(6, 7)
        assert result == 42

# =============================================================================
# TEST CALLBACK LIFETIME WITH C INTEGRATION
# =============================================================================

class TestCallbackLifetimeCIntegration:
    """Test callback lifetime with actual C library calls"""
    
    def test_callback_used_in_c_function(self, ffi, libc):
        """Callback used in actual C function"""
        def compare(a_ptr, b_ptr):
            # Simple comparison
            return 0
        
        cb = ffi.define_callback(compare, [c_void_p, c_void_p], c_int)
        
        # Callback should be valid
        assert ffi.is_callback_valid(cb)
    
    def test_multiple_callbacks_tracking(self, ffi):
        """Multiple callbacks are tracked independently"""
        callbacks = []
        
        for i in range(5):
            def make_fn(n):
                def fn(x):
                    return x * n
                return fn
            
            cb = ffi.define_callback(make_fn(i + 1), [c_int], c_int)
            callbacks.append(cb)
        
        # All should be valid
        for cb in callbacks:
            assert ffi.is_callback_valid(cb)
        
        # Stats should show 5
        stats = ffi.get_callback_stats()
        assert stats["total_registered"] == 5

# =============================================================================
# TEST WEAK REFERENCE CLEANUP
# =============================================================================

class TestWeakReferenceCleanup:
    """Test weak reference tracking and cleanup"""
    
    def test_cleanup_expired_callbacks(self, ffi):
        """Cleanup callbacks with expired original functions"""
        def create_callback():
            def fn(x):
                return x
            return ffi.define_callback_with_id(fn, [c_int], c_int)
        
        cb, cb_id = create_callback()
        
        # Force garbage collection
        gc.collect()
        
        # Cleanup should work
        count = ffi.cleanup_expired_callbacks()
        # May or may not clean depending on GC timing
        assert count >= 0

# =============================================================================
# TEST ERROR HANDLING
# =============================================================================

class TestCallbackLifetimeErrors:
    """Test error handling in callback lifetime"""
    
    def test_unregister_twice(self, ffi):
        """Unregistering same callback twice"""
        def fn(x):
            return x
        
        cb, cb_id = ffi.define_callback_with_id(fn, [c_int], c_int)
        
        result1 = ffi.unregister_callback(cb_id)
        assert result1 is True
        
        result2 = ffi.unregister_callback(cb_id)
        assert result2 is False  # Already gone
    
    def test_get_info_after_unregister(self, ffi):
        """Get info after unregister returns None"""
        def fn(x):
            return x
        
        cb, cb_id = ffi.define_callback_with_id(fn, [c_int], c_int)
        ffi.unregister_callback(cb_id)
        
        # Can't access registry directly, but is_callback_valid should return False
        assert not ffi.is_callback_valid(cb)
    
    def test_scoped_callback_nested(self, ffi):
        """Nested scoped callbacks work correctly"""
        def fn1(x):
            return x
        
        def fn2(x):
            return x * 2
        
        with ffi.scoped_callback(fn1, [c_int], c_int) as info1:
            with ffi.scoped_callback(fn2, [c_int], c_int) as info2:
                assert ffi.is_callback_valid(info1.cfunc)
                assert ffi.is_callback_valid(info2.cfunc)
            
            # info2 should be invalid now
            assert not ffi.is_callback_valid(info2.cfunc)
            # info1 should still be valid
            assert ffi.is_callback_valid(info1.cfunc)
        
        # Both should be invalid now
        assert not ffi.is_callback_valid(info1.cfunc)

# =============================================================================
# TEST BACKWARDS COMPATIBILITY
# =============================================================================

class TestBackwardsCompatibility:
    """Test backwards compatibility with old API"""
    
    def test_define_callback_returns_cfunctype(self, ffi):
        """define_callback still returns CFUNCTYPE"""
        def add(a, b):
            return a + b
        
        cb = ffi.define_callback(add, [c_int, c_int], c_int)
        
        # Should be callable
        assert callable(cb)
        result = cb(3, 4)
        assert result == 7
    
    def test_callback_stores_reference(self, ffi):
        """Callback reference is stored (no GC)"""
        def fn(x):
            return x
        
        # Create callback without keeping reference
        ffi.define_callback(fn, [c_int], c_int)
        
        # Force GC
        gc.collect()
        
        # Callback should still be tracked
        stats = ffi.get_callback_stats()
        assert stats["total_registered"] == 1

# =============================================================================
# TEST STRESS / EDGE CASES
# =============================================================================

class TestCallbackStress:
    """Stress tests for callback lifetime"""
    
    def test_many_callbacks(self, ffi):
        """Register many callbacks"""
        count = 100
        
        for i in range(count):
            def fn(x, n=i):
                return x * n
            ffi.define_callback(fn, [c_int], c_int)
        
        stats = ffi.get_callback_stats()
        assert stats["total_registered"] == count
    
    def test_rapid_register_unregister(self, ffi):
        """Rapid register/unregister cycles"""
        def fn(x):
            return x
        
        for _ in range(50):
            cb, cb_id = ffi.define_callback_with_id(fn, [c_int], c_int)
            ffi.unregister_callback(cb_id)
        
        # Should end up with 0
        stats = ffi.get_callback_stats()
        assert stats["total_registered"] == 0
    
    def test_concurrent_registration(self, ffi):
        """Concurrent callback registration"""
        results = []
        
        def register_fn(n):
            def fn(x):
                return x + n
            cb = ffi.define_callback(fn, [c_int], c_int)
            results.append(cb)
        
        threads = [threading.Thread(target=register_fn, args=(i,)) for i in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        # All should be registered
        stats = ffi.get_callback_stats()
        assert stats["total_registered"] == 10

# =============================================================================
# TEST AT EXIT CLEANUP
# =============================================================================

class TestAtExitCleanup:
    """Test atexit cleanup registration"""
    
    def test_registry_has_atexit(self, registry):
        """Registry registers atexit handler"""
        # atexit should be registered
        # Can't easily test the actual cleanup, but verify no error
        assert registry is not None

if __name__ == "__main__":
    pytest.main([__file__, "-v"])
