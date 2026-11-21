#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Test to verify that functions with string return types generate correct LLVM IR.

This test verifies the fix for TICKET-145 by generating actual LLVM IR.
"""

import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'src'))

from noodlecore.nir.llvm_generator import LLVMIRGenerator, LLVMFunction
from noodlecore.nir.ast import NIRModule, Function, BasicBlock, ReturnInst, Literal, PrimitiveTypeNode, PrimitiveType

def test_string_return_in_function():
    """Test that a function with str return type generates i8* in LLVM IR"""
    
    # Create a simple function that returns a string
    func = Function(
        name="get_greeting",
        return_type="str",  # This should map to i8*
        parameters=[],
        blocks=[]
    )
    
    # Create a return instruction with a string literal
    ret_inst = ReturnInst(
        value=Literal(value="hello")
    )
    
    # Create a basic block with the return
    block = BasicBlock(
        label="entry",
        instructions=[ret_inst]
    )
    func.blocks = [block]
    
    # Create a module with the function
    module = NIRModule(functions=[func], structs=[])
    
    # Generate LLVM IR
    generator = LLVMIRGenerator()
    llvm_ir = generator.generate(module)
    
    print("Generated LLVM IR:")
    print("=" * 60)
    print(llvm_ir)
    print("=" * 60)
    
    # Verify the return type is i8* not %string* or i64
    assert "define i8* @get_greeting()" in llvm_ir, \
        f"Expected 'define i8* @get_greeting()' in LLVM IR"
    
    # Verify it's NOT using the wrong type
    assert "%string*" not in llvm_ir, \
        f"Found incorrect '%string*' type in LLVM IR"
    
    assert "define i64 @get_greeting()" not in llvm_ir, \
        f"Found incorrect 'i64' return type in LLVM IR"
    
    print("\nSUCCESS: Function with string return type generates correct LLVM IR!")
    return True

def test_string_param_and_return():
    """Test function with string parameter and string return type"""
    
    # Create a function with string param and return
    from noodlecore.nir.ast import Parameter, Register
    
    func = Function(
        name="concat_strings",
        return_type="str",
        parameters=[
            Parameter(
                register=Register(name="a"),
                type="str"
            ),
            Parameter(
                register=Register(name="b"),
                type="str"
            )
        ],
        blocks=[]
    )
    
    # Create a basic block
    block = BasicBlock(
        label="entry",
        instructions=[
            ReturnInst(value=Literal(value="result"))
        ]
    )
    func.blocks = [block]
    
    # Create module
    module = NIRModule(functions=[func], structs=[])
    
    # Generate LLVM IR
    generator = LLVMIRGenerator()
    llvm_ir = generator.generate(module)
    
    print("\nGenerated LLVM IR for concat_strings:")
    print("=" * 60)
    print(llvm_ir)
    print("=" * 60)
    
    # Verify both parameters and return are i8*
    assert "define i8* @concat_strings(i8* %a, i8* %b)" in llvm_ir, \
        f"Expected 'define i8* @concat_strings(i8* %a, i8* %b)' in LLVM IR"
    
    print("\nSUCCESS: Function with string params and return generates correct LLVM IR!")
    return True

if __name__ == "__main__":
    try:
        test_string_return_in_function()
        test_string_param_and_return()
        print("\n" + "=" * 60)
        print("ALL TESTS PASSED!")
        print("TICKET-145 fix verified successfully!")
        print("=" * 60)
        sys.exit(0)
    except AssertionError as e:
        print(f"\nFAILED: {e}")
        sys.exit(1)
    except Exception as e:
        print(f"\nERROR: {e}")
        import traceback
        traceback.print_exc()
        sys.exit(1)
