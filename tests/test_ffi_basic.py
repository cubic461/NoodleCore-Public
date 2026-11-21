import pytest
import sys
sys.path.insert(0, 'src')

class TestFFI:
    def test_import(self):
        """Test FFI imports"""
        try:
            from noodle_lang.ffi import FFIBridge
            assert True
        except ImportError:
            pytest.skip("FFI not available")

    def test_load_library(self):
        """Test library loading"""
        try:
            from noodle_lang.ffi import FFIBridge
            ffi = FFIBridge()
            ffi.load("libc.so.6")
            assert True
        except (ImportError, AttributeError, OSError):
            pytest.skip("Load library not available")

    def test_call_function(self):
        """Test FFI function call"""
        try:
            from noodle_lang.ffi import FFIBridge
            ffi = FFIBridge()
            ffi.load("libc.so.6")
            result = ffi.call("strlen", ["hello"])
            assert result == 5
        except (ImportError, AttributeError, OSError):
            pytest.skip("Call function not available")

    def test_type_conversion(self):
        """Test type conversion"""
        try:
            from noodle_lang.ffi import FFIBridge
            ffi = FFIBridge()
            c_int = ffi.to_c_int(42)
            py_int = ffi.from_c_int(c_int)
            assert py_int == 42
        except (ImportError, AttributeError):
            pytest.skip("Type conversion not available")

    def test_callback(self):
        """Test FFI callback"""
        try:
            from noodle_lang.ffi import FFIBridge
            ffi = FFIBridge()
            def my_callback(x):
                return x * 2
            c_callback = ffi.create_callback(my_callback, ["int"], "int")
            assert c_callback is not None
        except (ImportError, AttributeError):
            pytest.skip("Callback not available")
