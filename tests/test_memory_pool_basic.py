import pytest
import sys
sys.path.insert(0, 'src')


class TestMemoryPool:
    def test_import(self):
        """Test memory pool module imports"""
        try:
            from noodle_lang.matrix_ops import MemoryPool
            assert MemoryPool is not None
        except ImportError:
            pytest.skip("MemoryPool not available")

    def test_allocate(self):
        """Test memory pool allocation"""
        try:
            from noodle_lang.matrix_ops import MemoryPool
            pool = MemoryPool(pool_size=5, matrix_shape=(100, 100))
            assert pool is not None
            assert pool.pool_size == 5
            assert len(pool.pool) == 5
        except ImportError:
            pytest.skip("MemoryPool not available")

    def test_deallocate(self):
        """Test memory pool deallocation"""
        try:
            from noodle_lang.matrix_ops import MemoryPool
            pool = MemoryPool(pool_size=3, matrix_shape=(50, 50))
            # Get a matrix from pool
            matrix = pool.get_matrix()
            assert matrix is not None
            # Pool should have one less matrix
            assert len(pool.pool) == 2
            # Return matrix to pool
            pool.return_matrix(matrix)
            # Pool should have the matrix back
            assert len(pool.pool) == 3
        except ImportError:
            pytest.skip("MemoryPool not available")

    def test_reuse(self):
        """Test memory pool matrix reuse"""
        try:
            from noodle_lang.matrix_ops import MemoryPool
            import numpy as np
            pool = MemoryPool(pool_size=2, matrix_shape=(100, 100))
            # Get and return matrix multiple times
            m1 = pool.get_matrix()
            pool.return_matrix(m1)
            m2 = pool.get_matrix()
            # Matrices should be reused from pool
            assert m2 is not None
            assert m2.shape == (100, 100)
            # Return to pool for cleanup
            pool.return_matrix(m2)
        except ImportError:
            pytest.skip("MemoryPool not available")

    def test_limits(self):
        """Test memory pool size limits"""
        try:
            from noodle_lang.matrix_ops import MemoryPool
            pool = MemoryPool(pool_size=2, matrix_shape=(50, 50))
            # Exhaust pool
            m1 = pool.get_matrix()
            m2 = pool.get_matrix()
            # Pool should be empty
            assert len(pool.pool) == 0
            # Requesting more should still work (creates new)
            m3 = pool.get_matrix()
            assert m3 is not None
            # Returning more than pool_size should not grow pool
            pool.return_matrix(m1)
            pool.return_matrix(m2)
            pool.return_matrix(m3)
            assert len(pool.pool) == 2  # Capped at pool_size
            # Clear pool
            pool.clear()
            assert len(pool.pool) == 0
        except ImportError:
            pytest.skip("MemoryPool not available")
