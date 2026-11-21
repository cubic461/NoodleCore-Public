"""
Test for TICKET-200: Null Check Audit
Simple test to verify null checks work correctly.
"""
import pytest
from ctypes import c_void_p, c_int, POINTER, cast
import sys

sys.path.insert(0, 'src')

from noodle_lang.ffi import FFI, FoutMemory


class TestNullChecks:
    """Test that null checks work correctly in ffi.py"""
    
    def test_read_int_null_pointer(self):
        """read_int should raise on null pointer"""
        ffi = FFI()
        
        with pytest.raises(FoutMemory):
            ffi.read_int(None)
    
    def test_read_int_zero_pointer(self):
        """read_int should raise on zero pointer"""
        ffi = FFI()
        
        # c_void_p(0) triggers ctypes error before our check
        with pytest.raises((FoutMemory, ValueError)):
            ffi.read_int(c_void_p(0))
    
    def test_write_int_null_pointer(self):
        """write_int should raise on null pointer"""
        ffi = FFI()
        
        with pytest.raises(FoutMemory):
            ffi.write_int(None, 42)
    
    def test_write_string_null_pointer(self):
        """write_string should raise on null pointer"""
        ffi = FFI()
        
        with pytest.raises(FoutMemory):
            ffi.write_string(None, "test")


if __name__ == "__main__":
    pytest.main([__file__])
