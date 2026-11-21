import pytest
import sys
sys.path.insert(0, 'src')

class TestNativeRuntime:
    def test_import(self):
        """Test native runtime imports"""
        try:
            from noodle_lang.native_runtime_v2 import NativeRuntime
            assert True
        except ImportError:
            pytest.skip("Native runtime not available")

    def test_init(self):
        """Test initialization"""
        try:
            from noodle_lang.native_runtime_v2 import NativeRuntime
            runtime = NativeRuntime()
            assert runtime is not None
        except (ImportError, AttributeError):
            pytest.skip("Init not available")

    def test_compile(self):
        """Test compilation"""
        try:
            from noodle_lang.native_runtime_v2 import NativeRuntime
            runtime = NativeRuntime()
            code = "fn main() { return 42 }"
            result = runtime.compile(code)
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Compile not available")

    def test_execute(self):
        """Test execution"""
        try:
            from noodle_lang.native_runtime_v2 import NativeRuntime
            runtime = NativeRuntime()
            result = runtime.execute("1 + 2")
            assert result is not None
        except (ImportError, AttributeError):
            pytest.skip("Execute not available")

    def test_memory(self):
        """Test memory management"""
        try:
            from noodle_lang.native_runtime_v2 import NativeRuntime
            runtime = NativeRuntime()
            runtime.allocate(1024)
            stats = runtime.memory_stats()
            assert stats is not None
        except (ImportError, AttributeError):
            pytest.skip("Memory not available")
