#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Test to verify that string return types are correctly mapped to i8* in LLVM IR.

This test verifies the fix for TICKET-145.
"""

import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'src'))

from noodlecore.nir.llvm_generator import LLVMTypeMapper

def test_string_type_mapping():
    """Test that 'str' and 'string' types map to i8*"""
    mapper = LLVMTypeMapper()
    
    # Test str type
    result = mapper.map_type("str")
    print(f"map_type('str') = {result}")
    assert result == "i8*", f"Expected 'i8*', got '{result}'"
    
    # Test string type (alternative name)
    result = mapper.map_type("string")
    print(f"map_type('string') = {result}")
    assert result == "i8*", f"Expected 'i8*', got '{result}'"
    
    # Test pointer to string
    result = mapper.map_type("*str")
    print(f"map_type('*str') = {result}")
    assert result == "i8**", f"Expected 'i8**', got '{result}'"
    
    # Test other types still work
    result = mapper.map_type("i32")
    print(f"map_type('i32') = {result}")
    assert result == "i32", f"Expected 'i32', got '{result}'"
    
    result = mapper.map_type("i64")
    print(f"map_type('i64') = {result}")
    assert result == "i64", f"Expected 'i64', got '{result}'"
    
    result = mapper.map_type("bool")
    print(f"map_type('bool') = {result}")
    assert result == "i1", f"Expected 'i1', got '{result}'"
    
    result = mapper.map_type("void")
    print(f"map_type('void') = {result}")
    assert result == "void", f"Expected 'void', got '{result}'"
    
    print("\nAll tests passed!")
    return True

if __name__ == "__main__":
    try:
        test_string_type_mapping()
        print("\nSUCCESS: String return type fix verified!")
        sys.exit(0)
    except AssertionError as e:
        print(f"\nFAILED: {e}")
        sys.exit(1)
    except Exception as e:
        print(f"\nERROR: {e}")
        import traceback
        traceback.print_exc()
        sys.exit(1)
