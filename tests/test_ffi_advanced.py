#!/usr/bin/env python3

"""
Advanced tests for ffi.py to improve coverage.
Target: 80% coverage for ffi.py

Tests for:
- _converteer_naar_c edge cases
- _converteer_naar_python edge cases  
- Memory management methods
- Error handling paths
- Convenience functions
"""

import pytest
import sys
import platform
from pathlib import Path

src_path = Path(__file__).parent.parent / "src"
if str(src_path) not in sys.path:
    sys.path.insert(0, str(src_path))

from ctypes import (
    c_int, c_int64, c_float, c_double, c_bool, c_char_p, c_wchar_p, c_void_p,
    c_uint8, c_int8, c_uint16, c_int16, c_uint32, c_int32, c_uint64, 
    c_size_t, c_ssize_t, c_char, c_wchar, POINTER, Structure, create_string_buffer
)

from noodle_lang.ffi import (
    FFI,
    ffi_load,
    ffi_call,
    ffi_struct,
    ffi_callback,
    get_platform_libext,
    get_platform_libname,
    FoutFFI,
    FoutLibraryNietGevonden,
    FoutFunctieNietGevonden,
    FoutOngeldigType,
    FoutMemory,
    FoutCallback,
    _parse_type,
    _converteer_naar_c,
    _converteer_naar_python,
)

class TestConverteerNaarCEdgeCases:
    """Tests for _converteer_naar_c edge cases."""
    
    def test_convert_none(self):
        result = _converteer_naar_c(None)
        assert result is None
    
    def test_convert_ctypes_value(self):
        c_val = c_int(42)
        result = _converteer_naar_c(c_val)
        assert result == c_val
    
    def test_convert_bytes(self):
        result = _converteer_naar_c(b"hello")
        assert result == b"hello"
    
    def test_convert_str(self):
        result = _converteer_naar_c("hello")
        assert result == b"hello"
    
    def test_convert_bool_true(self):
        result = _converteer_naar_c(True)
        assert isinstance(result, c_bool)
        assert result.value is True
    
    def test_convert_bool_false(self):
        result = _converteer_naar_c(False)
        assert isinstance(result, c_bool)
        assert result.value is False
    
    def test_convert_int(self):
        result = _converteer_naar_c(42)
        assert isinstance(result, c_int64)
        assert result.value == 42
    
    def test_convert_int_with_type_hint(self):
        result = _converteer_naar_c(42, c_int32)
        assert isinstance(result, c_int32)
        assert result.value == 42
    
    def test_convert_float(self):
        result = _converteer_naar_c(3.14)
        assert isinstance(result, c_double)
        assert abs(result.value - 3.14) < 0.001
    
    def test_convert_float_with_type_hint(self):
        result = _converteer_naar_c(3.14, c_float)
        assert isinstance(result, c_float)
    
    def test_convert_negative_int(self):
        result = _converteer_naar_c(-42)
        assert result.value == -42
    
    def test_convert_zero(self):
        result = _converteer_naar_c(0)
        assert result.value == 0
    
    def test_convert_list_to_bytes(self):
        result = _converteer_naar_c([65, 66, 67])
        assert result == b'ABC'
    
    def test_convert_tuple_to_bytes(self):
        result = _converteer_naar_c((65, 66, 67))
        assert result == b'ABC'
    
    def test_convert_int_as_void_pointer(self):
        result = _converteer_naar_c(12345, c_void_p)
        assert isinstance(result, c_void_p)
        assert result.value == 12345
    
    def test_convert_list_with_array_type(self):
        # Create an array type
        arr_type = c_int * 3
        result = _converteer_naar_c([1, 2, 3], arr_type)
        # Should create array
        assert result is not None

class TestConverteerNaarPythonEdgeCases:
    """Tests for _converteer_naar_python edge cases."""
    
    def test_convert_none_to_python(self):
        result = _converteer_naar_python(None)
        assert result is None
    
    def test_convert_c_int_to_python(self):
        val = c_int(42)
        result = _converteer_naar_python(val)
        assert result == 42
    
    def test_convert_c_uint_to_python(self):
        val = c_uint32(42)
        result = _converteer_naar_python(val)
        assert result == 42
    
    def test_convert_c_int64_to_python(self):
        val = c_int64(1234567890123)
        result = _converteer_naar_python(val)
        assert result == 1234567890123
    
    def test_convert_c_float_to_python(self):
        val = c_float(3.14)
        result = _converteer_naar_python(val)
        assert abs(result - 3.14) < 0.01
    
    def test_convert_c_double_to_python(self):
        val = c_double(3.14159265359)
        result = _converteer_naar_python(val)
        assert abs(result - 3.14159265359) < 0.0001
    
    def test_convert_c_bool_true_to_python(self):
        val = c_bool(True)
        result = _converteer_naar_python(val)
        assert result is True
    
    def test_convert_c_bool_false_to_python(self):
        val = c_bool(False)
        result = _converteer_naar_python(val)
        assert result is False
    
    def test_convert_c_char_to_python(self):
        val = c_char(b'A')
        result = _converteer_naar_python(val)
        assert result == 'A'
    
    def test_convert_c_char_null_to_python(self):
        val = c_char(0)
        result = _converteer_naar_python(val)
        assert result is None
    
    def test_convert_c_wchar_to_python(self):
        val = c_wchar('X')
        result = _converteer_naar_python(val)
        assert result == 'X'
    
    def test_convert_c_char_p_to_python(self):
        val = c_char_p(b"hello")
        result = _converteer_naar_python(val)
        assert result == "hello"
    
    def test_convert_c_char_p_null_to_python(self):
        val = c_char_p(None)
        result = _converteer_naar_python(val)
        assert result is None
    
    def test_convert_c_wchar_p_to_python(self):
        val = c_wchar_p("hello")
        result = _converteer_naar_python(val)
        assert result == "hello"
    
    def test_convert_c_void_p_null_to_python(self):
        val = c_void_p(None)
        result = _converteer_naar_python(val)
        assert result == 0
    
    def test_convert_c_void_p_with_value_to_python(self):
        val = c_void_p(12345)
        result = _converteer_naar_python(val)
        assert result == 12345
    
    def test_convert_c_size_t_to_python(self):
        val = c_size_t(100)
        result = _converteer_naar_python(val)
        assert result == 100
    
    def test_convert_c_ssize_t_to_python(self):
        val = c_ssize_t(-50)
        result = _converteer_naar_python(val)
        assert result == -50

class TestParseTypeEdgeCases:
    """Tests for _parse_type edge cases."""
    
    def test_parse_long_long(self):
        result = _parse_type("long long")
        assert result is not None
    
    def test_parse_unsigned_long_long(self):
        result = _parse_type("unsigned long long")
        assert result is not None
    
    def test_parse_size_t(self):
        result = _parse_type("size_t")
        assert result == c_size_t
    
    def test_parse_ssize_t(self):
        result = _parse_type("ssize_t")
        assert result == c_ssize_t
    
    def test_parse_intptr_t(self):
        result = _parse_type("intptr_t")
        assert result is not None
    
    def test_parse_uintptr_t(self):
        result = _parse_type("uintptr_t")
        assert result is not None
    
    def test_parse_int8_t(self):
        result = _parse_type("int8_t")
        assert result == c_int8
    
    def test_parse_uint8_t(self):
        result = _parse_type("uint8_t")
        assert result == c_uint8
    
    def test_parse_double_pointer(self):
        result = _parse_type("int**")
        assert result is not None
    
    def test_parse_array_type(self):
        result = _parse_type("int[10]")
        assert result is not None
    
    def test_parse_const(self):
        result = _parse_type("const int")
        assert result == c_int
    
    def test_parse_signed(self):
        result = _parse_type("signed int")
        assert result == c_int
    
    def test_parse_unsigned(self):
        result = _parse_type("unsigned int")
        assert result is not None
    
    def test_parse_unknown_type(self):
        result = _parse_type("unknown_type_xyz")
        assert result is None
    
    def test_parse_void(self):
        result = _parse_type("void")
        assert result is None or result == c_void_p

class TestFFIMemoryMethods:
    """Tests for FFI memory management methods."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    def test_read_string_null_pointer(self, ffi):
        result = ffi.read_string(c_void_p(0))
        assert result == ""
    
    def test_write_string_null_pointer(self, ffi):
        with pytest.raises(FoutMemory):
            ffi.write_string(c_void_p(0), "test")
    
    def test_read_int_null_pointer(self, ffi):
        with pytest.raises(FoutMemory):
            ffi.read_int(c_void_p(0))
    
    def test_write_int_null_pointer(self, ffi):
        with pytest.raises(FoutMemory):
            ffi.write_int(c_void_p(0), 42)
    
    def test_read_float_null_pointer(self, ffi):
        with pytest.raises(FoutMemory):
            ffi.read_float(c_void_p(0))
    
    def test_write_float_null_pointer(self, ffi):
        with pytest.raises(FoutMemory):
            ffi.write_float(c_void_p(0), 3.14)
    
    def test_sizeof_string_type(self, ffi):
        result = ffi.sizeof("int")
        assert result > 0
    
    def test_sizeof_invalid_string_type(self, ffi):
        with pytest.raises(FoutOngeldigType):
            ffi.sizeof("invalid_type_xyz")
    
    def test_cast_with_string_type(self, ffi):
        buf = create_string_buffer(100)
        ptr = c_void_p(0)
        result = ffi.cast(ptr, "int*")
        assert result is not None
    
    def test_cast_invalid_string_type(self, ffi):
        buf = create_string_buffer(100)
        ptr = c_void_p(0)
        with pytest.raises(FoutOngeldigType):
            ffi.cast(ptr, "invalid_type_xyz")

class TestFFILibraryLoading:
    """Tests for FFI library loading."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    def test_load_library_caches(self, ffi):
        if platform.system() == "Windows":
            lib1 = ffi.load_library("msvcrt.dll")
            lib2 = ffi.load_library("msvcrt.dll")
            assert lib1 is lib2
    
    def test_load_library_not_found(self, ffi):
        with pytest.raises(FoutLibraryNietGevonden):
            ffi.load_library("nonexistent_library_xyz.dll")

class TestFFIFunctionCalling:
    """Tests for FFI function calling."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    @pytest.fixture
    def libc(self, ffi):
        if platform.system() == "Windows":
            return ffi.load_library("msvcrt.dll")
        elif platform.system() == "Darwin":
            pytest.skip("libc.so.6 Linux-only (NOO-1557)")
            return ffi.load_library("libSystem.B.dylib")
        else:
            return ffi.load_library("libc.so.6")
    
    def test_call_function_not_found(self, ffi, libc):
        with pytest.raises(FoutFunctieNietGevonden):
            ffi.call_function(libc, "nonexistent_function_xyz", [], int)
    
    def test_call_with_float_return(self, ffi, libc):
        # atof returns a real C double (XMM0); abs returns int (RAX) - reading
        # that as c_double is undefined (0.0 or nan, NOO-3504)
        result = ffi.call_function(libc, "atof", ["42"], float)
        assert result == 42
    
    def test_call_with_bool_return(self, ffi, libc):
        # Just test that we can call with bool return type
        result = ffi.call_function(libc, "abs", [5], bool)
        # Result might be converted to bool

class TestFFIStructDefinition:
    """Tests for FFI struct definition."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    def test_define_struct_with_string_types(self, ffi):
        Person = ffi.define_struct([
            ("name", "char*"),
            ("age", "int"),
        ], name="Person")
        assert Person is not None
        assert ffi._structs.get("Person") == Person
    
    def test_define_struct_invalid_type(self, ffi):
        with pytest.raises(FoutOngeldigType):
            ffi.define_struct([
                ("field", "invalid_type_xyz"),
            ])
    
    def test_define_struct_with_ctypes(self, ffi):
        Point = ffi.define_struct([
            ("x", c_double),
            ("y", c_double),
        ], name="Point")
        assert Point is not None
    
    def test_define_struct_packed(self, ffi):
        Packed = ffi.define_struct([
            ("a", c_uint8),
            ("b", c_uint32),
        ], name="Packed", packed=True)
        assert Packed is not None

class TestFFICallbackDefinition:
    """Tests for FFI callback definition."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    def test_define_callback_with_string_types(self, ffi):
        def my_func(a, b):
            return a + b
        
        cb = ffi.define_callback(my_func, ["int", "int"], "int")
        assert cb is not None
        assert cb in ffi._callbacks
    
    def test_define_callback_invalid_arg_type(self, ffi):
        def my_func(a):
            return a
        
        with pytest.raises(FoutOngeldigType):
            ffi.define_callback(my_func, ["invalid_type_xyz"], "int")
    
    def test_define_callback_with_none_return(self, ffi):
        def my_func(a):
            print(a)
        
        cb = ffi.define_callback(my_func, ["int"], None)
        assert cb is not None

class TestConvenienceFunctions:
    """Tests for convenience functions."""
    
    def test_ffi_load_creates_instance(self):
        # Test that ffi_load works
        if platform.system() == "Windows":
            lib = ffi_load("msvcrt.dll")
            assert lib is not None
    
    def test_ffi_call_works(self):
        if platform.system() == "Windows":
            lib = ffi_load("msvcrt.dll")
            result = ffi_call(lib, "strlen", b"hello")
            assert result == 5
    
    def test_ffi_struct_works(self):
        Point = ffi_struct(x=c_double, y=c_double)
        p = Point(1.0, 2.0)
        assert p.x == 1.0
        assert p.y == 2.0

class TestUtilityFunctions:
    """Tests for utility functions."""
    
    def test_get_platform_libext_windows(self):
        # Just test it returns something
        ext = get_platform_libext()
        assert ext in [".dll", ".dylib", ".so"]
    
    def test_get_platform_libname(self):
        name = get_platform_libname("test")
        assert "test" in name

class TestFFIMalloc:
    """Tests for FFI malloc/free."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    def test_malloc_basic(self, ffi):
        ptr = ffi.malloc(100)
        assert ptr is not None
        assert ptr.value != 0
        ffi.free(ptr)
    
    def test_malloc_invalid_size(self, ffi):
        with pytest.raises(FoutMemory):
            ffi.malloc(0)
        
        with pytest.raises(FoutMemory):
            ffi.malloc(-1)
    
    def test_free_null_pointer(self, ffi):
        # Should not raise
        ffi.free(c_void_p(0))
        ffi.free(None)

class TestFFIMemcpyMemset:
    """Tests for FFI memcpy/memset."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    def test_memcpy_basic(self, ffi):
        dest = ffi.malloc(100)
        src = ffi.malloc(100)
        ffi.write_string(src, "hello")
        ffi.memcpy(dest, src, 6)
        result = ffi.read_string(dest)
        assert result == "hello"
        ffi.free(dest)
        ffi.free(src)
    
    def test_memcpy_zero_size(self, ffi):
        dest = ffi.malloc(100)
        src = ffi.malloc(100)
        # Should not raise
        ffi.memcpy(dest, src, 0)
        ffi.free(dest)
        ffi.free(src)
    
    def test_memset_basic(self, ffi):
        ptr = ffi.malloc(100)
        ffi.memset(ptr, 0, 100)
        ffi.free(ptr)
    
    def test_memset_invalid_value(self, ffi):
        ptr = ffi.malloc(100)
        with pytest.raises(FoutMemory):
            ffi.memset(ptr, 256, 100)  # Value > 255
        ffi.free(ptr)

class TestFFIReadWrite:
    """Tests for FFI read/write methods."""
    
    @pytest.fixture
    def ffi(self):
        return FFI()
    
    def test_write_read_string(self, ffi):
        ptr = ffi.malloc(100)
        written = ffi.write_string(ptr, "Hello World!")
        assert written > 0
        result = ffi.read_string(ptr)
        assert result == "Hello World!"
        ffi.free(ptr)
    
    def test_write_string_with_max_len(self, ffi):
        ptr = ffi.malloc(10)
        written = ffi.write_string(ptr, "This is a long string", max_len=10)
        assert written <= 10
        ffi.free(ptr)

class TestFFIGlobalInstance:
    """Tests for global FFI instance behavior."""
    
    def test_convenience_uses_same_instance(self):
        # Load twice
        if platform.system() == "Windows":
            lib1 = ffi_load("msvcrt.dll")
            lib2 = ffi_load("msvcrt.dll")
            # Should return same cached library
            assert lib1 is lib2

if __name__ == "__main__":
    pytest.main([__file__, "-v"])
