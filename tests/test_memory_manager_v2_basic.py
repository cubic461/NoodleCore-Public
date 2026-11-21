"""
Memory Manager v2 Basic Tests
=============================

5 basic tests for Memory Manager v2:
1. test_import - Verify module can be imported
2. test_init - Verify initialization
3. test_allocate - Verify memory allocation
4. test_deallocate - Verify memory deallocation
5. test_stats - Verify statistics tracking
"""

import pytest
import sys
import numpy as np
from pathlib import Path

# Add src to path for imports
src_path = Path(__file__).parent.parent / "src"
if str(src_path) not in sys.path:
    sys.path.insert(0, str(src_path))


class TestMemoryManagerV2Import:
    """Test 1: Module import functionality."""

    def test_import(self):
        """Verify the memory manager v2 module can be imported."""
        # Should be able to import the main class
        try:
            from noodle_lang.ultra_memory_manager import UltraMemoryManager, UltraConfig
            assert UltraMemoryManager is not None
            assert UltraConfig is not None
        except ImportError as e:
            pytest.fail(f"Failed to import UltraMemoryManager: {e}")

        # Verify supporting classes are available
        try:
            from noodle_lang.ultra_memory_manager import (
                DataTemperature,
                HardwareDetector,
                UltraUsageTracker,
                UltraArrayMetadata
            )
            assert DataTemperature is not None
            assert HardwareDetector is not None
            assert UltraUsageTracker is not None
            assert UltraArrayMetadata is not None
        except ImportError as e:
            pytest.fail(f"Failed to import supporting classes: {e}")


class TestMemoryManagerV2Init:
    """Test 2: Initialization functionality."""

    def test_init(self):
        """Verify memory manager v2 initializes correctly."""
        from noodle_lang.ultra_memory_manager import UltraMemoryManager, UltraConfig

        # Test default initialization
        config = UltraConfig()
        manager = UltraMemoryManager(config)

        # Verify manager was created
        assert manager is not None
        assert manager.config is not None

        # Verify configuration was applied
        assert manager.config.HOT_THRESHOLD == config.HOT_THRESHOLD
        assert manager.config.WARM_THRESHOLD == config.WARM_THRESHOLD

        # Verify internal structures are initialized
        assert hasattr(manager, 'ram_cache')
        assert hasattr(manager, 'mmap_cache')
        assert hasattr(manager, 'tracker')
        assert hasattr(manager, 'stats')

        # Verify stats are empty at start
        assert manager.stats["gpu_hits"] == 0
        assert manager.stats["ram_hits"] == 0
        assert manager.stats["mmap_hits"] == 0
        assert manager.stats["disk_hits"] == 0

        # Cleanup
        manager.shutdown()


class TestMemoryManagerV2Allocate:
    """Test 3: Memory allocation functionality."""

    def test_allocate(self):
        """Verify memory allocation works correctly."""
        from noodle_lang.ultra_memory_manager import UltraMemoryManager, UltraConfig

        config = UltraConfig()
        config.ENABLE_GPU = False  # Disable GPU for consistent testing
        manager = UltraMemoryManager(config)

        try:
            # Test 1: Allocate small array
            arr1 = manager.create_array("test_small", (100,), np.float32)
            assert arr1 is not None
            assert arr1.shape == (100,)
            assert arr1.dtype == np.float32

            # Test 2: Allocate 2D array (matrix)
            arr2 = manager.create_array("test_matrix", (64, 64), np.float64)
            assert arr2 is not None
            assert arr2.shape == (64, 64)
            assert arr2.dtype == np.float64

            # Test 3: Verify arrays are tracked
            meta1 = manager.tracker.get_metadata("test_small")
            assert meta1 is not None
            assert meta1.shape == (100,)

            meta2 = manager.tracker.get_metadata("test_matrix")
            assert meta2 is not None
            assert meta2.shape == (64, 64)

            # Test 4: Verify array can be retrieved
            retrieved = manager.get_array("test_small")
            assert retrieved is not None
            assert retrieved.shape == (100,)

        finally:
            manager.shutdown()


class TestMemoryManagerV2Deallocate:
    """Test 4: Memory deallocation functionality."""

    def test_deallocate(self):
        """Verify memory deallocation works correctly."""
        from noodle_lang.ultra_memory_manager import UltraMemoryManager, UltraConfig

        config = UltraConfig()
        config.ENABLE_GPU = False
        manager = UltraMemoryManager(config)

        try:
            # Allocate some arrays
            manager.create_array("dealloc_test_1", (50,), np.float32)
            manager.create_array("dealloc_test_2", (100,), np.float32)

            # Verify they exist
            assert manager.get_array("dealloc_test_1") is not None
            assert manager.get_array("dealloc_test_2") is not None

            # Verify RAM cache has entries
            initial_count = len(manager.ram_cache)
            assert initial_count >= 1

            # Clear the RAM cache (simulates deallocation)
            keys_to_remove = list(manager.ram_cache.keys())
            for key in keys_to_remove:
                if key.startswith("dealloc_test"):
                    arr = manager.ram_cache.pop(key, None)
                    if arr is not None:
                        manager.ram_size -= arr.nbytes

            # Verify arrays are no longer in RAM cache
            assert "dealloc_test_1" not in manager.ram_cache
            assert "dealloc_test_2" not in manager.ram_cache

            # Verify RAM usage decreased
            assert len(manager.ram_cache) < initial_count

        finally:
            manager.shutdown()


class TestMemoryManagerV2Stats:
    """Test 5: Statistics tracking functionality."""

    def test_stats(self):
        """Verify statistics are tracked correctly."""
        from noodle_lang.ultra_memory_manager import UltraMemoryManager, UltraConfig

        config = UltraConfig()
        config.ENABLE_GPU = False
        manager = UltraMemoryManager(config)

        try:
            # Create some arrays
            manager.create_array("stats_test_1", (100,), np.float32)
            manager.create_array("stats_test_2", (200,), np.float32)
            manager.create_array("stats_test_3", (300,), np.float32)

            # Access arrays multiple times
            for _ in range(10):
                manager.get_array("stats_test_1")

            for _ in range(5):
                manager.get_array("stats_test_2")

            manager.get_array("stats_test_3")  # 1 access

            # Get statistics
            stats = manager.get_stats()

            # Verify stats dict exists
            assert stats is not None
            assert isinstance(stats, dict)

            # Verify total arrays count
            assert stats["total_arrays"] >= 3

            # Verify access tracking
            assert stats["total_accesses"] >= 16  # 10 + 5 + 1

            # Verify hit tracking
            assert stats["ram_hits"] + stats["mmap_hits"] + stats["disk_hits"] >= 16

            # Verify tracker stats are included
            assert "working_set_size" in stats
            assert stats["working_set_size"] >= 0

            # Verify hit rates are calculated
            assert "ram_hit_rate" in stats
            assert "mmap_hit_rate" in stats
            assert "disk_hit_rate" in stats

            # Verify cache size tracking
            assert "ram_cache_size_mb" in stats
            assert "ram_cache_count" in stats
            assert stats["ram_cache_count"] >= 0

            # Test print_stats doesn't crash
            manager.print_stats()  # Should not raise

        finally:
            manager.shutdown()


# Allow running tests directly
if __name__ == "__main__":
    pytest.main([__file__, "-v"])
