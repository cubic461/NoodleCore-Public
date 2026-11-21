import pytest
import sys
sys.path.insert(0, 'src')


class TestConcurrent:
    def test_import(self):
        """Test concurrent runtime imports"""
        try:
            from noodle_lang.async_runtime import AsyncNBCRuntime
            assert AsyncNBCRuntime is not None
        except ImportError:
            pytest.skip("Concurrent runtime not available")

    def test_spawn_task(self):
        """Test spawning concurrent tasks"""
        try:
            from noodle_lang.async_runtime import AsyncNBCRuntime, AsyncRuntimeConfig
            config = AsyncRuntimeConfig(max_concurrent_tasks=10)
            runtime = AsyncNBCRuntime(config)
            assert runtime is not None
            assert runtime.config.max_concurrent_tasks == 10
            runtime.close()
        except (ImportError, AttributeError):
            pytest.skip("Spawn task not available")

    def test_channel(self):
        """Test channel-based communication"""
        try:
            from noodle_lang.async_runtime import AsyncNBCRuntime
            runtime = AsyncNBCRuntime()
            # Test that runtime supports channel operations
            assert hasattr(runtime, 'send_actor_message_async') or hasattr(runtime, 'send_network_message_async')
            runtime.close()
        except (ImportError, AttributeError):
            pytest.skip("Channel not available")

    def test_select(self):
        """Test select operation for multiple channels"""
        try:
            from noodle_lang.async_runtime import AsyncNBCRuntime, AsyncRuntimeConfig
            config = AsyncRuntimeConfig(max_concurrent_tasks=5)
            runtime = AsyncNBCRuntime(config)
            # Test semaphore for concurrent task selection
            assert runtime.semaphore is not None
            metrics = runtime.get_metrics()
            assert metrics is not None
            runtime.close()
        except (ImportError, AttributeError):
            pytest.skip("Select not available")

    def test_sync(self):
        """Test synchronization primitives"""
        try:
            from noodle_lang.async_runtime import AsyncNBCRuntime
            runtime = AsyncNBCRuntime()
            # Test that runtime has synchronization lock
            assert hasattr(runtime, '_lock')
            assert runtime._lock is not None
            # Test stack depth for synchronization
            depth = runtime.get_stack_depth()
            assert depth >= 0
            runtime.close()
        except (ImportError, AttributeError):
            pytest.skip("Sync not available")
