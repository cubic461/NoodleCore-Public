# Test compiler.nc - Simple test program
# This tests the self-hosting compiler

import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'src', 'compiler'))

import compiler

# Test 1: Simple expression
test_source_1 = """
let x = 10
let y = 20
let sum = x + y
"""

# Test 2: Function definition
test_source_2 = """
def add(a, b) {
    return a + b
}

let result = add(5, 3)
"""

# Test 3: Control flow
test_source_3 = """
let i = 0
while i < 10 {
    i = i + 1
}
"""

print("[TEST] Testing NoodleCompiler self-hosting...")

# Create compiler instance
comp = compiler.NoodleCompiler(optimize=False, debug=True)

# Test 1
print("\n[TEST 1] Simple expression")
result1 = comp.compile_source(test_source_1, "test1.nc")
print(f"  Success: {result1.success}")
print(f"  Errors: {len(result1.errors)}")
print(f"  Time: {result1.compilation_time:.3f}s")

# Test 2
print("\n[TEST 2] Function definition")
result2 = comp.compile_source(test_source_2, "test2.nc")
print(f"  Success: {result2.success}")
print(f"  Errors: {len(result2.errors)}")
print(f"  Time: {result2.compilation_time:.3f}s")

# Test 3
print("\n[TEST 3] Control flow")
result3 = comp.compile_source(test_source_3, "test3.nc")
print(f"  Success: {result3.success}")
print(f"  Errors: {len(result3.errors)}")
print(f"  Time: {result3.compilation_time:.3f}s")

print("\n[TEST] All tests completed!")

# Show statistics
if result1.success:
    print(f"\n[STATS] Test 1: {result1.statistics}")
if result2.success:
    print(f"[STATS] Test 2: {result2.statistics}")
if result3.success:
    print(f"[STATS] Test 3: {result3.statistics}")
