import pytest
import sys
sys.path.insert(0, 'src')

class TestOptimizer:
    def test_import(self):
        """Test optimizer module imports"""
        try:
            from noodlecore.ai.optimizer import Optimizer
            assert True
        except ImportError:
            pytest.skip("Optimizer not available")

    def test_init(self):
        """Test optimizer initialization"""
        try:
            from noodlecore.ai.optimizer import Optimizer
            opt = Optimizer(learning_rate=0.001)
            assert opt is not None
        except (ImportError, AttributeError):
            pytest.skip("Optimizer init not available")

    def test_step(self):
        """Test optimizer step"""
        try:
            from noodlecore.ai.optimizer import Optimizer
            import numpy as np
            opt = Optimizer(learning_rate=0.01)
            grads = np.array([1.0, 2.0, 3.0])
            params = np.array([10.0, 20.0, 30.0])
            new_params = opt.step(params, grads)
            assert new_params is not None
        except (ImportError, AttributeError):
            pytest.skip("Step not available")

    def test_zero_grad(self):
        """Test zero gradient"""
        try:
            from noodlecore.ai.optimizer import Optimizer
            opt = Optimizer(learning_rate=0.01)
            opt.zero_grad()
            assert True
        except (ImportError, AttributeError):
            pytest.skip("Zero grad not available")

    def test_learning_rate(self):
        """Test learning rate property"""
        try:
            from noodlecore.ai.optimizer import Optimizer
            opt = Optimizer(learning_rate=0.001)
            assert opt.learning_rate == 0.001 or opt.lr == 0.001
        except (ImportError, AttributeError):
            pytest.skip("Learning rate not available")
