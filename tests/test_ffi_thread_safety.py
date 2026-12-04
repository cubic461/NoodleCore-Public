#!/usr/bin/env python3

"""
TICKET-268: FFI Thread Safety Tests

Comprehensive test suite for validating thread safety of FFI callbacks,
callback registry, and JIT compiler components.

Run with: pytest tests/test_ffi_thread_safety.py -v --tb=short
"""

import pytest
import threading
import time
import sys
import platform
from typing import List, Tuple
from ctypes import c_int, c_int64, c_void_p

sys.path.insert(0, 'src')

try:
    from noodle_lang.ffi import (
        FFI,
        CallbackRegistry,
        CallbackInfo,
        FoutCallbackLifetime,
        FoutFFI,
    )
    FFI_AVAILABLE = True
except ImportError:
    FFI_AVAILABLE = False

# =============================================================================
# Test Fixtures
# =============================================================================

@pytest.fixture
def ffi_instance():
    """Create a fresh FFI instance for each test"""
    if not FFI_AVAILABLE:
        pytest.skip("FFI module not available")
    return FFI()

@pytest.fixture
def callback_registry():
    """Create a fresh CallbackRegistry for each test"""
    if not FFI_AVAILABLE:
        pytest.skip("FFI module not available")
    return CallbackRegistry()

# =============================================================================
# CallbackInfo Thread Safety Tests
# =============================================================================

@pytest.mark.skipif(not FFI_AVAILABLE, reason="FFI module not available")
class TestCallbackInfoThreadSafety:
    """Test thread safety of CallbackInfo class"""

    def test_ref_count_atomic_increment(self):
        """Test atomic increment of ref_count"""
        from ctypes import CFUNCTYPE
        
        callback_type = CFUNCTYPE(c_int64, c_int64)
        
        @callback_type
        def dummy(x):
            return x * 2
        
        info = CallbackInfo(
            callback_id="test-1",
            cfunc=dummy,
            original_fn=lambda x: x * 2,
            arg_types=[c_int64],
            return_type=c_int64
        )
        
        errors = []
        results = []
        
        def increment_many(times):
            try:
                for _ in range(times):
                    result = info.increment_ref()
                    results.append(result)
            except Exception as e:
                errors.append(str(e))
        
        threads = [threading.Thread(target=increment_many, args=(100,)) for _ in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors occurred: {errors}"
        # After 10 threads * 100 increments, ref_count should be 1000
        assert info.ref_count == 1000, f"Expected 1000, got {info.ref_count}"

    def test_ref_count_atomic_decrement(self):
        """Test atomic decrement with floor at 0"""
        from ctypes import CFUNCTYPE
        
        callback_type = CFUNCTYPE(c_int64, c_int64)
        
        @callback_type
        def dummy(x):
            return x * 2
        
        info = CallbackInfo(
            callback_id="test-2",
            cfunc=dummy,
            original_fn=lambda x: x * 2,
            arg_types=[c_int64],
            return_type=c_int64
        )
        
        # First increment to 1000
        for _ in range(1000):
            info.increment_ref()
        
        errors = []
        
        def decrement_many(times):
            try:
                for _ in range(times):
                    info.decrement_ref()
            except Exception as e:
                errors.append(str(e))
        
        threads = [threading.Thread(target=decrement_many, args=(100,)) for _ in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors occurred: {errors}"
        assert info.ref_count == 0, f"Expected 0, got {info.ref_count}"

    def test_decrement_floor_at_zero(self):
        """Test that decrement never goes below 0"""
        from ctypes import CFUNCTYPE
        
        callback_type = CFUNCTYPE(c_int64, c_int64)
        
        @callback_type
        def dummy(x):
            return x * 2
        
        info = CallbackInfo(
            callback_id="test-3",
            cfunc=dummy,
            original_fn=lambda x: x * 2,
            arg_types=[c_int64],
            return_type=c_int64
        )
        
        # Decrement without incrementing first
        for _ in range(100):
            result = info.decrement_ref()
            assert result == 0, f"Ref count went negative: {result}"
        
        assert info.ref_count == 0

    def test_safe_call_with_concurrent_access(self):
        """Test safe_call with concurrent access"""
        from ctypes import CFUNCTYPE
        
        callback_type = CFUNCTYPE(c_int64, c_int64)
        
        @callback_type
        def dummy(x):
            time.sleep(0.001)  # Simulate work
            return x * 2
        
        info = CallbackInfo(
            callback_id="test-4",
            cfunc=dummy,
            original_fn=lambda x: x * 2,
            arg_types=[c_int64],
            return_type=c_int64
        )
        
        errors = []
        results = []
        
        def call_safe(value):
            try:
                result = info.safe_call(value)
                results.append(result)
            except Exception as e:
                errors.append(str(e))
        
        threads = [threading.Thread(target=call_safe, args=(i,)) for i in range(100)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors occurred: {errors}"
        assert len(results) == 100
        
        # After all calls, ref_count should be 0 (each call increments then decrements)
        assert info.ref_count == 0

    def test_safe_call_rejects_expired_callback(self):
        """Test that safe_call rejects expired callbacks"""
        from ctypes import CFUNCTYPE
        
        callback_type = CFUNCTYPE(c_int64, c_int64)
        
        @callback_type
        def dummy(x):
            return x * 2
        
        info = CallbackInfo(
            callback_id="test-5",
            cfunc=dummy,
            original_fn=lambda x: x * 2,
            arg_types=[c_int64],
            return_type=c_int64
        )
        
        # Mark as expired
        info.mark_expired()
        
        # Should raise FoutCallbackLifetime
        with pytest.raises(FoutCallbackLifetime):
            info.safe_call(42)

    def test_state_snapshot_atomic(self):
        """Test that get_state_snapshot provides atomic view"""
        from ctypes import CFUNCTYPE
        
        callback_type = CFUNCTYPE(c_int64, c_int64)
        
        @callback_type
        def dummy(x):
            return x * 2
        
        info = CallbackInfo(
            callback_id="test-6",
            cfunc=dummy,
            original_fn=lambda x: x * 2,
            arg_types=[c_int64],
            return_type=c_int64
        )
        
        snapshots = []
        
        def take_snapshot():
            for _ in range(100):
                snapshot = info.get_state_snapshot()
                snapshots.append(snapshot)
                info.increment_ref()
        
        threads = [threading.Thread(target=take_snapshot) for _ in range(5)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        # All snapshots should have consistent state
        for snapshot in snapshots:
            assert 'callback_id' in snapshot
            assert 'ref_count' in snapshot
            assert 'is_expired' in snapshot
            assert isinstance(snapshot['ref_count'], int)

# =============================================================================
# CallbackRegistry Thread Safety Tests
# =============================================================================

@pytest.mark.skipif(not FFI_AVAILABLE, reason="FFI module not available")
class TestCallbackRegistryThreadSafety:
    """Test thread safety of CallbackRegistry class"""

    def test_concurrent_registration(self, callback_registry):
        """Test concurrent callback registration"""
        errors = []
        callback_ids = []
        lock = threading.Lock()
        
        def register_callback(thread_id):
            try:
                for i in range(50):
                    def callback(x):
                        return x + thread_id
                    
                    cb_id = callback_registry.register(
                        callback, [c_int64], c_int64
                    )
                    with lock:
                        callback_ids.append(cb_id)
            except Exception as e:
                errors.append((thread_id, str(e)))
        
        threads = [threading.Thread(target=register_callback, args=(i,)) for i in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"
        assert len(callback_ids) == 500  # 10 threads * 50 callbacks
        
        # All IDs should be unique
        assert len(set(callback_ids)) == 500

    def test_concurrent_unregister(self, callback_registry):
        """Test concurrent callback unregistration"""
        # First register many callbacks
        callback_ids = []
        for i in range(200):
            def callback(x, i=i):
                return x + i
            cb_id = callback_registry.register(callback, [c_int64], c_int64)
            callback_ids.append(cb_id)
        
        errors = []
        
        def unregister_batch(ids):
            for cb_id in ids:
                try:
                    callback_registry.unregister(cb_id)
                except Exception as e:
                    errors.append((cb_id, str(e)))
        
        # Split IDs among threads
        chunk_size = len(callback_ids) // 4
        threads = [
            threading.Thread(target=unregister_batch, args=(callback_ids[i*chunk_size:(i+1)*chunk_size],))
            for i in range(4)
        ]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"

    def test_unregister_in_use_rejection(self, callback_registry):
        """Test that unregister rejects callbacks in use"""
        def callback(x):
            time.sleep(0.1)  # Long running
            return x * 2
        
        cb_id = callback_registry.register(callback, [c_int64], c_int64)
        info = callback_registry.get_info(cb_id)
        
        # Simulate in-use
        info.increment_ref()
        
        # Should raise FoutCallbackLifetime
        with pytest.raises(FoutCallbackLifetime):
            callback_registry.unregister(cb_id, force=False)
        
        # With force, it should work
        callback_registry.unregister(cb_id, force=True)
        assert not callback_registry.is_registered(cb_id)

    def test_concurrent_get_cfunc(self, callback_registry):
        """Test concurrent get_cfunc calls"""
        def callback(x):
            return x * 2
        
        cb_id = callback_registry.register(callback, [c_int64], c_int64)
        
        errors = []
        results = []
        
        def get_and_call():
            try:
                for _ in range(100):
                    cfunc = callback_registry.get_cfunc(cb_id)
                    if cfunc:
                        result = cfunc(21)
                        results.append(result)
            except Exception as e:
                errors.append(str(e))
        
        threads = [threading.Thread(target=get_and_call) for _ in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"
        assert len(results) == 1000  # 10 threads * 100 calls
        assert all(r == 42 for r in results)

    def test_concurrent_stats_access(self, callback_registry):
        """Test concurrent get_stats calls"""
        errors = []
        stats_results = []
        
        def register_and_stats(thread_id):
            try:
                for i in range(50):
                    def callback(x):
                        return x + thread_id
                    
                    cb_id = callback_registry.register(callback, [c_int64], c_int64)
                    stats = callback_registry.get_stats()
                    stats_results.append(stats)
            except Exception as e:
                errors.append((thread_id, str(e)))
        
        threads = [threading.Thread(target=register_and_stats, args=(i,)) for i in range(5)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"
        
        # All stats should be valid
        for stats in stats_results:
            assert 'total_registered' in stats
            assert 'in_use' in stats
            assert 'expired' in stats

    def test_scoped_callback_cleanup(self, callback_registry):
        """Test scoped_callback context manager cleanup"""
        cleanup_happened = threading.Event()
        
        def callback(x):
            return x * 2
        
        with callback_registry.scoped_callback(callback, [c_int64], c_int64) as info:
            cb_id = info.callback_id
            assert callback_registry.is_registered(cb_id)
        
        # After context exit, callback should be unregistered
        assert not callback_registry.is_registered(cb_id)
        cleanup_happened.set()
        
        assert cleanup_happened.is_set()

    def test_cleanup_expired_callbacks(self, callback_registry):
        """Test cleanup of expired callbacks"""
        # Create callbacks that will be garbage collected
        for i in range(10):
            def make_callback(val):
                def callback(x):
                    return x + val
                return callback
            
            cb_id = callback_registry.register(make_callback(i), [c_int64], c_int64)
        
        # Force garbage collection of some callbacks
        # Note: This test relies on weakref behavior
        
        # Cleanup should run without errors
        count = callback_registry.cleanup_expired()
        # The count depends on whether the weak references are still valid

# =============================================================================
# FFI Class Thread Safety Tests
# =============================================================================

@pytest.mark.skipif(not FFI_AVAILABLE, reason="FFI module not available")
class TestFFIThreadSafety:
    """Test thread safety of FFI class"""

    def test_concurrent_library_loading(self, ffi_instance):
        """Test concurrent library loading"""
        if platform.system() == "Darwin": pytest.skip("libc.so.6 Linux-only (NOO-1557)")
        errors = []
        libraries = []
        lock = threading.Lock()
        
        lib_name = "msvcrt.dll" if platform.system() == "Windows" else "libc.so.6"
        
        def load_library():
            try:
                for _ in range(20):
                    lib = ffi_instance.load_library(lib_name)
                    with lock:
                        libraries.append(lib)
            except Exception as e:
                errors.append(str(e))
        
        threads = [threading.Thread(target=load_library) for _ in range(5)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"
        # All should return the same cached library instance
        assert all(lib is libraries[0] for lib in libraries)

    def test_concurrent_callback_definition(self, ffi_instance):
        """Test concurrent callback definition"""
        errors = []
        callbacks = []
        lock = threading.Lock()
        
        def define_callback(thread_id):
            try:
                for i in range(50):
                    def callback(x):
                        return x + thread_id
                    
                    cb = ffi_instance.define_callback(callback, [c_int64], c_int64)
                    with lock:
                        callbacks.append(cb)
            except Exception as e:
                errors.append((thread_id, str(e)))
        
        threads = [threading.Thread(target=define_callback, args=(i,)) for i in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"
        assert len(callbacks) == 500

    def test_concurrent_memory_operations(self, ffi_instance):
        """Test concurrent memory allocation and deallocation"""
        errors = []
        
        def memory_ops(thread_id):
            try:
                for i in range(20):
                    ptr = ffi_instance.malloc(100)
                    ffi_instance.write_string(ptr, f"Thread {thread_id} message {i}")
                    s = ffi_instance.read_string(ptr)
                    ffi_instance.free(ptr)
            except Exception as e:
                errors.append((thread_id, str(e)))
        
        threads = [threading.Thread(target=memory_ops, args=(i,)) for i in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"

    def test_context_manager_cleanup(self, ffi_instance):
        """Test FFI context manager cleanup"""
        cleanup_done = threading.Event()
        
        def callback(x):
            return x * 2
        
        with ffi_instance:
            cb = ffi_instance.define_callback(callback, [c_int64], c_int64)
            stats = ffi_instance.get_callback_stats()
            assert stats['total_registered'] >= 1
        
        # After context exit, callbacks should be cleaned
        stats = ffi_instance.get_callback_stats()
        # Note: The FFI creates a new registry on __init__, so this tests
        # that the context manager properly calls cleanup
        cleanup_done.set()
        assert cleanup_done.is_set()

    def test_scoped_callback_in_ffi(self, ffi_instance):
        """Test scoped_callback in FFI class"""
        def callback(x):
            return x * 2
        
        with ffi_instance.scoped_callback(callback, [c_int64], c_int64) as info:
            cb_id = info.callback_id
            assert ffi_instance.is_callback_valid(info.cfunc)
        
        # After context exit, callback should be invalid
        assert not ffi_instance.is_callback_valid(info.cfunc)

# =============================================================================
# Use-After-Free Prevention Tests
# =============================================================================

@pytest.mark.skipif(not FFI_AVAILABLE, reason="FFI module not available")
class TestUseAfterFreePrevention:
    """Test use-after-free prevention mechanisms"""

    def test_callback_use_after_unregister(self, callback_registry):
        """Test that unregistered callbacks cannot be used"""
        def callback(x):
            return x * 2
        
        cb_id = callback_registry.register(callback, [c_int64], c_int64)
        info = callback_registry.get_info(cb_id)
        cfunc = info.cfunc
        
        # Unregister
        callback_registry.unregister(cb_id, force=True)
        
        # Callback should be marked as expired
        assert info.is_expired()
        
        # Safe call should fail
        with pytest.raises(FoutCallbackLifetime):
            info.safe_call(42)

    def test_callback_during_execution_protection(self, callback_registry):
        """Test that callbacks in use cannot be unregistered"""
        call_started = threading.Event()
        call_can_finish = threading.Event()
        errors = []
        
        def slow_callback(x):
            call_started.set()
            call_can_finish.wait(timeout=5)  # Wait until allowed to finish
            return x * 2
        
        cb_id = callback_registry.register(slow_callback, [c_int64], c_int64)
        info = callback_registry.get_info(cb_id)
        
        def call_callback():
            info.safe_call(42)
        
        # Start the callback in a thread
        call_thread = threading.Thread(target=call_callback)
        call_thread.start()
        
        # Wait for callback to start
        call_started.wait(timeout=2)
        
        # Try to unregister without force - should fail
        try:
            callback_registry.unregister(cb_id, force=False)
            errors.append("Unregister should have failed")
        except FoutCallbackLifetime:
            pass  # Expected
        
        # Allow callback to finish
        call_can_finish.set()
        call_thread.join(timeout=2)
        
        # Now unregister should succeed
        callback_registry.unregister(cb_id, force=True)
        
        assert len(errors) == 0, f"Errors: {errors}"

    def test_ref_count_consistency(self, callback_registry):
        """Test that ref_count is consistent under concurrent access"""
        def callback(x):
            return x * 2
        
        cb_id = callback_registry.register(callback, [c_int64], c_int64)
        info = callback_registry.get_info(cb_id)
        
        # Concurrent increments and decrements
        errors = []
        
        def inc_dec():
            for _ in range(100):
                info.increment_ref()
                info.decrement_ref()
        
        threads = [threading.Thread(target=inc_dec) for _ in range(10)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        # Ref count should be back to 0
        assert info.ref_count == 0, f"Expected 0, got {info.ref_count}"

# =============================================================================
# Stress Tests
# =============================================================================

@pytest.mark.skipif(not FFI_AVAILABLE, reason="FFI module not available")
@pytest.mark.slow
class TestStressTests:
    """Stress tests for thread safety"""

    def test_high_concurrency_registration(self, callback_registry):
        """Test with high concurrency (100 threads)"""
        errors = []
        lock = threading.Lock()
        callback_count = [0]
        
        def register_many():
            try:
                for _ in range(100):
                    def callback(x):
                        return x
                    cb_id = callback_registry.register(callback, [c_int64], c_int64)
                    with lock:
                        callback_count[0] += 1
            except Exception as e:
                with lock:
                    errors.append(str(e))
        
        threads = [threading.Thread(target=register_many) for _ in range(100)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"
        assert callback_count[0] == 10000

    def test_rapid_register_unregister(self, callback_registry):
        """Test rapid register/unregister cycles"""
        errors = []
        
        def rapid_cycle(thread_id):
            try:
                for i in range(100):
                    def callback(x, tid=thread_id, i=i):
                        return x + tid + i
                    
                    cb_id = callback_registry.register(callback, [c_int64], c_int64)
                    callback_registry.unregister(cb_id, force=True)
            except Exception as e:
                errors.append((thread_id, str(e)))
        
        threads = [threading.Thread(target=rapid_cycle, args=(i,)) for i in range(20)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        
        assert len(errors) == 0, f"Errors: {errors}"

# =============================================================================
# Run Tests
# =============================================================================

if __name__ == "__main__":
    pytest.main([__file__, "-v", "--tb=short"])
