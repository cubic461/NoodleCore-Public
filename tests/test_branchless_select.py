#!/usr/bin/env python3
"""
Test for branchless select instruction in LLVM IR generator.

This test verifies that simple conditionals can be converted to
branchless select instructions for better performance.
"""

import sys
import os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'src'))

from noodlecore.nir.ast import (
    SelectInst, ICmpInst, Register, Literal
)
from noodlecore.nir.llvm_generator import LLVMIRGenerator


def test_select_inst_basic():
    """Test basic select instruction generation"""
    gen = LLVMIRGenerator()
    
    # Create: %result = select %cond, 10, 20
    cond = Register(name="cond")
    true_val = Literal(value=10)
    false_val = Literal(value=20)
    dest = Register(name="result")
    
    inst = SelectInst(
        condition=cond,
        true_value=true_val,
        false_value=false_val,
        dest=dest
    )
    
    # Test the gen_select method directly
    result = gen.gen_select(inst, None)
    
    print(f"Generated: {result}")
    
    # Verify the output contains select instruction
    assert "select" in result, "Should contain 'select'"
    assert "i1" in result, "Condition should be i1"
    
    print("✓ test_select_inst_basic passed")
    return True


def test_select_inst_with_comparison():
    """Test select with comparison (max function pattern)"""
    gen = LLVMIRGenerator()
    
    # Create: %cond = icmp sgt %a, %b
    #         %max = select %cond, %a, %b
    a = Register(name="a")
    b = Register(name="b")
    cond = Register(name="cond")
    max_result = Register(name="max")
    
    # Comparison
    icmp = ICmpInst(
        predicate="gt",
        operand1=a,
        operand2=b,
        dest=cond
    )
    
    # Select
    select = SelectInst(
        condition=cond,
        true_value=a,
        false_value=b,
        dest=max_result
    )
    
    icmp_result = gen.gen_icmp(icmp, None)
    select_result = gen.gen_select(select, None)
    
    print(f"Comparison: {icmp_result}")
    print(f"Select: {select_result}")
    
    # Verify both instructions
    assert "icmp" in icmp_result, "Should contain icmp"
    assert "select" in select_result, "Should contain select"
    
    print("✓ test_select_inst_with_comparison passed")
    return True


def test_select_inst_clamp():
    """Test select for clamp function (min(max(x, lo), hi))"""
    gen = LLVMIRGenerator()
    
    # Clamp pattern: clamp(x, lo, hi)
    x = Register(name="x")
    lo = Register(name="lo")
    hi = Register(name="hi")
    cond1 = Register(name="cond1")
    cond2 = Register(name="cond2")
    above_lo = Register(name="above_lo")
    result = Register(name="result")
    
    # First select: max(x, lo)
    icmp1 = ICmpInst(predicate="gt", operand1=x, operand2=lo, dest=cond1)
    select1 = SelectInst(
        condition=cond1,
        true_value=x,
        false_value=lo,
        dest=above_lo
    )
    
    # Second select: min(above_lo, hi)
    icmp2 = ICmpInst(predicate="lt", operand1=above_lo, operand2=hi, dest=cond2)
    select2 = SelectInst(
        condition=cond2,
        true_value=above_lo,
        false_value=hi,
        dest=result
    )
    
    results = [
        gen.gen_icmp(icmp1, None),
        gen.gen_select(select1, None),
        gen.gen_icmp(icmp2, None),
        gen.gen_select(select2, None),
    ]
    
    print("Clamp function (branchless):")
    for r in results:
        print(f"  {r}")
    
    # Verify no branches
    for r in results:
        assert "br " not in r, "Should not contain branches"
    
    print("✓ test_select_inst_clamp passed")
    return True


def main():
    """Run all tests"""
    print("=" * 60)
    print("Testing Branchless Select Instructions")
    print("=" * 60)
    
    tests = [
        test_select_inst_basic,
        test_select_inst_with_comparison,
        test_select_inst_clamp,
    ]
    
    passed = 0
    failed = 0
    
    for test in tests:
        try:
            test()
            passed += 1
        except Exception as e:
            print(f"✗ {test.__name__} FAILED: {e}")
            failed += 1
    
    print("=" * 60)
    print(f"Results: {passed} passed, {failed} failed")
    print("=" * 60)
    
    return failed == 0


if __name__ == "__main__":
    success = main()
    sys.exit(0 if success else 1)
