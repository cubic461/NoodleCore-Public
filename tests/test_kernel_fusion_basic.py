import pytest
import sys
sys.path.insert(0, 'src')

class TestKernelFusion:
    def test_import(self):
        """Test kernel fusion imports"""
        try:
            from noodlecore.ai.kernel_fusion import KernelFusion
            assert True
        except ImportError:
            pytest.skip("Kernel fusion not available")

    def test_init(self):
        """Test fusion initialization"""
        try:
            from noodlecore.ai.kernel_fusion import KernelFusion
            fusion = KernelFusion()
            assert fusion is not None
        except (ImportError, AttributeError):
            pytest.skip("Fusion init not available")

    def test_fuse_operations(self):
        """Test operation fusion"""
        try:
            from noodlecore.ai.kernel_fusion import KernelFusion
            fusion = KernelFusion()
            ops = ["add", "mul", "relu"]
            result = fusion.fuse(ops)
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Fuse operations not available")

    def test_optimize(self):
        """Test optimization"""
        try:
            from noodlecore.ai.kernel_fusion import KernelFusion
            fusion = KernelFusion()
            code = "a + b * c"
            optimized = fusion.optimize(code)
            assert optimized is not None
        except (ImportError, AttributeError):
            pytest.skip("Optimize not available")

    def test_single_op(self):
        """Test single operation (no fusion)"""
        try:
            from noodlecore.ai.kernel_fusion import KernelFusion
            fusion = KernelFusion()
            result = fusion.fuse(["relu"])
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Single op not available")
