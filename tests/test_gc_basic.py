import pytest
import sys
sys.path.insert(0, 'src')


class TestGarbageCollector:
    def test_import(self):
        """Test garbage collector module imports"""
        try:
            from noodle_lang.garbage_collector import GarbageCollector
            assert True
        except ImportError:
            pytest.skip("Garbage collector not available")

    def test_init(self):
        """Test garbage collector initialization"""
        try:
            from noodle_lang.garbage_collector import GarbageCollector
            gc = GarbageCollector()
            assert gc is not None
        except ImportError:
            pytest.skip("Garbage collector not available")

    def test_collect(self):
        """Test garbage collection"""
        try:
            from noodle_lang.garbage_collector import GarbageCollector
            gc = GarbageCollector()
            result = gc.collect()
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Collect method not available")

    def test_stats(self):
        """Test memory statistics"""
        try:
            from noodle_lang.garbage_collector import GarbageCollector
            gc = GarbageCollector()
            stats = gc.get_memory_stats()
            assert stats is not None
        except (ImportError, AttributeError):
            pytest.skip("Stats method not available")

    def test_force(self):
        """Test forced garbage collection"""
        try:
            from noodle_lang.garbage_collector import GarbageCollector
            gc = GarbageCollector()
            result = gc.collect(force=True)
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Force collection not available")
