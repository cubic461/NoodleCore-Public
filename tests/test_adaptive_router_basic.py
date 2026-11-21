import sys
sys.path.insert(0, 'src')

import numpy as np


class TestAdaptiveRouter:
    def test_import(self):
        """Test adaptive router imports"""
        from noodle_lang.adaptive_router import AdaptiveRouter
        assert AdaptiveRouter is not None

    def test_init(self):
        """Test router initialization"""
        from noodle_lang.adaptive_router import AdaptiveRouter
        router = AdaptiveRouter()
        assert router is not None
        assert router.learning_enabled
        assert router.history_size == 1000
        assert router.cache_size == 100

    def test_select_backend(self):
        """Test backend selection"""
        from noodle_lang.adaptive_router import AdaptiveRouter, BackendType
        router = AdaptiveRouter()
        data = np.random.randn(100, 100).astype(np.float32)
        backend = router.select_backend("matmul", data)
        assert backend is not None
        assert isinstance(backend, BackendType)

    def test_record_performance(self):
        """Test recording performance"""
        from noodle_lang.adaptive_router import AdaptiveRouter, BackendType
        router = AdaptiveRouter()
        data = np.random.randn(50, 50).astype(np.float32)
        router.record_performance("matmul", data, BackendType.NUMPY, 1.5)
        assert router.stats['learning_updates'] == 1

    def test_get_stats(self):
        """Test getting statistics"""
        from noodle_lang.adaptive_router import AdaptiveRouter
        router = AdaptiveRouter()
        stats = router.get_stats()
        assert stats is not None
        assert 'total_routing_decisions' in stats
        assert 'cache_hits' in stats
        assert 'cache_misses' in stats
