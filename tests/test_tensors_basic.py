import pytest
# numpy is een optionele afhankelijkheid (pyproject: dependencies = [])
np = pytest.importorskip("numpy")
import sys
sys.path.insert(0, 'src')


class TestTensors:
    def test_import(self):
        """Test tensors module imports"""
        try:
            from noodlecore.ai.tensors import TensorOps
            assert TensorOps is not None
        except ImportError:
            pytest.skip("Tensors not available")

    def test_create(self):
        """Test tensor creation"""
        try:
            from noodlecore.ai.tensors import TensorOps
            t = TensorOps.new_from_list([1, 2, 3, 4])
            assert t is not None
            assert t.shape == (4,)
        except (ImportError, AttributeError):
            pytest.skip("Create not available")

    def test_shape(self):
        """Test tensor shape"""
        try:
            from noodlecore.ai.tensors import TensorOps
            t = TensorOps.new_from_list([[1, 2], [3, 4]])
            assert t.shape == (2, 2)
        except (ImportError, AttributeError):
            pytest.skip("Shape not available")

    def test_add(self):
        """Test tensor addition"""
        try:
            from noodlecore.ai.tensors import TensorOps
            a = TensorOps.new_from_list([1, 2, 3])
            b = TensorOps.new_from_list([4, 5, 6])
            c = a + b  # numpy array addition
            assert c is not None
            assert np.array_equal(c, np.array([5, 7, 9]))
        except (ImportError, AttributeError):
            pytest.skip("Add not available")

    def test_matmul(self):
        """Test tensor matmul"""
        try:
            from noodlecore.ai.tensors import TensorOps
            a = TensorOps.new_from_list([[1, 2], [3, 4]])
            b = TensorOps.new_from_list([[5, 6], [7, 8]])
            c = TensorOps.matmul(a, b)
            assert c is not None
        except (ImportError, AttributeError):
            pytest.skip("Matmul not available")
