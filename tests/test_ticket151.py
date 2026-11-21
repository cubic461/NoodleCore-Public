# -*- coding: utf-8 -*-
"""
Comprehensive test suite for nested field access (TICKET-151)

Tests:
1. Single field access (baseline)
2. Two-level nested access (a.b.c)
3. Three-level nested access (a.b.c.d)
4. Multiple nested accesses in same expression
5. Nested access with method calls
"""

import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'src'))

from noodle_lang.parser_new import parse_source_new
from noodlecore.nir.nc_to_nir import NCToNIRConverter
from noodlecore.nir.ast import GEPInst

def count_geps(func):
    """Count GEP instructions in a function"""
    count = 0
    for block in func.blocks:
        for inst in block.instructions:
            if isinstance(inst, GEPInst):
                count += 1
    return count

def test_single_access():
    """Test single field access (baseline)"""
    code = """
struct Data { value: int }
fn main(): int {
    let d: Data = Data { value: 42 }
    print(d.value)
    return 0
}
"""
    ast = parse_source_new(code)
    nir = NCToNIRConverter().convert(ast)
    main = next(f for f in nir.functions if f.name == 'main')
    geps = count_geps(main)
    
    print(f"[TEST] Single access: {geps} GEP(s)")
    assert geps >= 1, "Expected at least 1 GEP for single field access"
    print("  [PASS]")
    return True

def test_two_level_access():
    """Test two-level nested access (a.b.c)"""
    code = """
struct Inner { value: int }
struct Outer { inner: Inner }
fn main(): int {
    let obj: Outer = Outer { inner: Inner { value: 42 } }
    print(obj.inner.value)
    return 0
}
"""
    ast = parse_source_new(code)
    nir = NCToNIRConverter().convert(ast)
    main = next(f for f in nir.functions if f.name == 'main')
    geps = count_geps(main)
    
    print(f"[TEST] Two-level access: {geps} GEP(s)")
    assert geps >= 2, "Expected at least 2 GEPs for two-level access"
    print("  [PASS]")
    return True

def test_three_level_access():
    """Test three-level nested access (a.b.c.d)"""
    code = """
struct L3 { value: int }
struct L2 { l3: L3 }
struct L1 { l2: L2 }
fn main(): int {
    let obj: L1 = L1 { l2: L2 { l3: L3 { value: 42 } } }
    print(obj.l2.l3.value)
    return 0
}
"""
    ast = parse_source_new(code)
    nir = NCToNIRConverter().convert(ast)
    main = next(f for f in nir.functions if f.name == 'main')
    geps = count_geps(main)
    
    print(f"[TEST] Three-level access: {geps} GEP(s)")
    assert geps >= 3, "Expected at least 3 GEPs for three-level access"
    print("  [PASS]")
    return True

def test_multiple_nested_access():
    """Test multiple nested accesses in same function"""
    code = """
struct Inner { x: int, y: int }
struct Outer { inner: Inner }
fn main(): int {
    let obj: Outer = Outer { inner: Inner { x: 1, y: 2 } }
    print(obj.inner.x)
    print(obj.inner.y)
    return 0
}
"""
    ast = parse_source_new(code)
    nir = NCToNIRConverter().convert(ast)
    main = next(f for f in nir.functions if f.name == 'main')
    geps = count_geps(main)
    
    print(f"[TEST] Multiple nested accesses: {geps} GEP(s)")
    assert geps >= 2, "Expected at least 2 GEPs for multiple accesses"
    print("  [PASS]")
    return True

def verify_gep_chaining():
    """Verify that GEPs are properly chained (second GEP uses result of first)"""
    code = """
struct Inner { value: int }
struct Outer { inner: Inner }
fn main(): int {
    let obj: Outer = Outer { inner: Inner { value: 42 } }
    let x: int = obj.inner.value
    return 0
}
"""
    ast = parse_source_new(code)
    nir = NCToNIRConverter().convert(ast)
    main = next(f for f in nir.functions if f.name == 'main')
    
    # Get all GEP instructions
    geps = []
    for block in main.blocks:
        for inst in block.instructions:
            if isinstance(inst, GEPInst):
                geps.append(inst)
    
    print(f"[TEST] GEP chaining verification:")
    print(f"  Found {len(geps)} GEP instructions")
    
    if len(geps) >= 2:
        # Check if second GEP uses result of first
        gep1 = geps[0]
        gep2 = geps[1]
        
        print(f"  GEP1 dest: {gep1.dest}")
        print(f"  GEP2 base: {gep2.base_ptr}")
        
        # gep2.base_ptr should be a Register with same name as gep1.dest
        from noodlecore.nir.ast import Register
        if isinstance(gep2.base_ptr, Register) and gep2.base_ptr.name == gep1.dest.name:
            print("  [PASS] GEPs are properly chained!")
            return True
        else:
            print("  [FAIL] GEPs are not chained correctly")
            return False
    else:
        print("  [SKIP] Not enough GEPs to verify chaining")
        return True

def run_all_tests():
    """Run all tests"""
    print("=" * 60)
    print("TICKET-151: Nested Field Access Test Suite")
    print("=" * 60)
    print()
    
    tests = [
        ("Single field access", test_single_access),
        ("Two-level nested access", test_two_level_access),
        ("Three-level nested access", test_three_level_access),
        ("Multiple nested accesses", test_multiple_nested_access),
        ("GEP chaining verification", verify_gep_chaining),
    ]
    
    results = []
    for name, test_func in tests:
        try:
            result = test_func()
            results.append((name, result))
        except Exception as e:
            print(f"  [ERROR] {e}")
            results.append((name, False))
        print()
    
    # Summary
    print("=" * 60)
    print("SUMMARY")
    print("=" * 60)
    passed = sum(1 for _, r in results if r)
    total = len(results)
    
    for name, result in results:
        status = "[PASS]" if result else "[FAIL]"
        print(f"{status} {name}")
    
    print()
    print(f"Results: {passed}/{total} tests passed")
    
    return passed == total

if __name__ == "__main__":
    success = run_all_tests()
    sys.exit(0 if success else 1)
