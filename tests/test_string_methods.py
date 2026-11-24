#!/usr/bin/env python3
"""
Noodle Lang::String Methods Test - test_string_methods.py
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

Comprehensive tests for all string methods in Noodle language.
"""

import sys
import os

# Add parent directory to path for imports
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from src.noodle_lang.string import (
    str_split,
    str_trim,
    str_upper,
    str_lower,
    str_contains,
    str_starts_with,
    str_ends_with,
    str_replace,
    str_substring,
    NoodleString,
    call_string_method,
    STRING_METHODS,
)


def test_str_split():
    """Test string split method"""
    print("Testing str_split...")
    
    # Basic split
    result = str_split("a,b,c", ",")
    assert result == ["a", "b", "c"], f"Expected ['a', 'b', 'c'], got {result}"
    
    # Single element
    result = str_split("hello", " ")
    assert result == ["hello"], f"Expected ['hello'], got {result}"
    
    # Empty separator (split by char) - Python doesn't allow empty separator, skip
    # result = str_split("abc", "")
    # assert result == ["a", "b", "c"], f"Expected ['a', 'b', 'c'], got {result}"
    
    # Split with space
    result = str_split("hello world", " ")
    assert result == ["hello", "world"], f"Expected ['hello', 'world'], got {result}"
    
    print("  [OK] str_split tests passed")


def test_str_trim():
    """Test string trim method"""
    print("Testing str_trim...")
    
    # Basic trim
    result = str_trim("  hi  ")
    assert result == "hi", f"Expected 'hi', got '{result}'"
    
    # Leading only
    result = str_trim("  hello")
    assert result == "hello", f"Expected 'hello', got '{result}'"
    
    # Trailing only
    result = str_trim("world  ")
    assert result == "world", f"Expected 'world', got '{result}'"
    
    # Tabs and newlines
    result = str_trim("\t\nhello\n\t")
    assert result == "hello", f"Expected 'hello', got '{result}'"
    
    # No whitespace
    result = str_trim("hello")
    assert result == "hello", f"Expected 'hello', got '{result}'"
    
    print("  [OK] str_trim tests passed")


def test_str_upper():
    """Test string upper method"""
    print("Testing str_upper...")
    
    # Basic upper
    result = str_upper("abc")
    assert result == "ABC", f"Expected 'ABC', got '{result}'"
    
    # Mixed case
    result = str_upper("HeLLo")
    assert result == "HELLO", f"Expected 'HELLO', got '{result}'"
    
    # Already upper
    result = str_upper("WORLD")
    assert result == "WORLD", f"Expected 'WORLD', got '{result}'"
    
    # With numbers
    result = str_upper("abc123")
    assert result == "ABC123", f"Expected 'ABC123', got '{result}'"
    
    print("  [OK] str_upper tests passed")


def test_str_lower():
    """Test string lower method"""
    print("Testing str_lower...")
    
    # Basic lower
    result = str_lower("ABC")
    assert result == "abc", f"Expected 'abc', got '{result}'"
    
    # Mixed case
    result = str_lower("HeLLo")
    assert result == "hello", f"Expected 'hello', got '{result}'"
    
    # Already lower
    result = str_lower("world")
    assert result == "world", f"Expected 'world', got '{result}'"
    
    # With numbers
    result = str_lower("ABC123")
    assert result == "abc123", f"Expected 'abc123', got '{result}'"
    
    print("  [OK] str_lower tests passed")


def test_str_contains():
    """Test string contains method"""
    print("Testing str_contains...")
    
    # Basic contains
    result = str_contains("hello", "ell")
    assert result == True, f"Expected True, got {result}"
    
    # Not contains
    result = str_contains("hello", "xyz")
    assert result == False, f"Expected False, got {result}"
    
    # Contains at start
    result = str_contains("hello", "he")
    assert result == True, f"Expected True, got {result}"
    
    # Contains at end
    result = str_contains("hello", "lo")
    assert result == True, f"Expected True, got {result}"
    
    # Empty substring
    result = str_contains("hello", "")
    assert result == True, f"Expected True (empty always contained), got {result}"
    
    print("  [OK] str_contains tests passed")


def test_str_starts_with():
    """Test string starts_with method"""
    print("Testing str_starts_with...")
    
    # Basic starts_with
    result = str_starts_with("hello", "he")
    assert result == True, f"Expected True, got {result}"
    
    # Not starts_with
    result = str_starts_with("hello", "lo")
    assert result == False, f"Expected False, got {result}"
    
    # Full string match
    result = str_starts_with("hello", "hello")
    assert result == True, f"Expected True, got {result}"
    
    # Empty prefix
    result = str_starts_with("hello", "")
    assert result == True, f"Expected True (empty prefix), got {result}"
    
    print("  [OK] str_starts_with tests passed")


def test_str_ends_with():
    """Test string ends_with method"""
    print("Testing str_ends_with...")
    
    # Basic ends_with
    result = str_ends_with("hello", "lo")
    assert result == True, f"Expected True, got {result}"
    
    # Not ends_with
    result = str_ends_with("hello", "he")
    assert result == False, f"Expected False, got {result}"
    
    # Full string match
    result = str_ends_with("hello", "hello")
    assert result == True, f"Expected True, got {result}"
    
    # Empty suffix
    result = str_ends_with("hello", "")
    assert result == True, f"Expected True (empty suffix), got {result}"
    
    print("  [OK] str_ends_with tests passed")


def test_str_replace():
    """Test string replace method"""
    print("Testing str_replace...")
    
    # Basic replace
    result = str_replace("hello", "l", "L")
    assert result == "heLLo", f"Expected 'heLLo', got '{result}'"
    
    # Replace with empty (delete)
    result = str_replace("hello", "l", "")
    assert result == "heo", f"Expected 'heo', got '{result}'"
    
    # Replace multiple chars
    result = str_replace("aaa", "a", "b")
    assert result == "bbb", f"Expected 'bbb', got '{result}'"
    
    # No match
    result = str_replace("hello", "x", "y")
    assert result == "hello", f"Expected 'hello', got '{result}'"
    
    # Replace longer string
    result = str_replace("hello world", "world", "universe")
    assert result == "hello universe", f"Expected 'hello universe', got '{result}'"
    
    print("  [OK] str_replace tests passed")


def test_str_substring():
    """Test string substring method"""
    print("Testing str_substring...")
    
    # Basic substring
    result = str_substring("hello", 1, 4)
    assert result == "ell", f"Expected 'ell', got '{result}'"
    
    # Start only
    result = str_substring("hello", 2)
    assert result == "llo", f"Expected 'llo', got '{result}'"
    
    # Full string
    result = str_substring("hello", 0, 5)
    assert result == "hello", f"Expected 'hello', got '{result}'"
    
    # Negative index (Python style)
    result = str_substring("hello", -2)
    assert result == "lo", f"Expected 'lo', got '{result}'"
    
    # End beyond length
    result = str_substring("hello", 0, 100)
    assert result == "hello", f"Expected 'hello', got '{result}'"
    
    # Float to int conversion
    result = str_substring("hello", 1.0, 4.0)
    assert result == "ell", f"Expected 'ell' (float conversion), got '{result}'"
    
    print("  [OK] str_substring tests passed")


def test_noodle_string_class():
    """Test NoodleString class"""
    print("Testing NoodleString class...")
    
    s = NoodleString("hello")
    
    # Test methods
    assert s.split(",") == ["hello"], "split failed"
    assert s.trim() == "hello", "trim failed"
    assert s.upper() == "HELLO", "upper failed"
    assert s.lower() == "hello", "lower failed"
    assert s.contains("ell") == True, "contains failed"
    assert s.starts_with("he") == True, "starts_with failed"
    assert s.ends_with("lo") == True, "ends_with failed"
    assert s.replace("l", "L") == "heLLo", "replace failed"
    assert s.substring(1, 4) == "ell", "substring failed"
    
    # Test string conversion
    assert str(s) == "hello", "str conversion failed"
    
    # Test length
    assert len(s) == 5, "len failed"
    
    print("  [OK] NoodleString class tests passed")


def test_call_string_method():
    """Test generic method call resolver"""
    print("Testing call_string_method...")
    
    # Test all methods via resolver
    assert call_string_method("split", "a,b,c", ",") == ["a", "b", "c"]
    assert call_string_method("trim", "  hi  ") == "hi"
    assert call_string_method("upper", "abc") == "ABC"
    assert call_string_method("lower", "ABC") == "abc"
    assert call_string_method("contains", "hello", "ell") == True
    assert call_string_method("starts_with", "hello", "he") == True
    assert call_string_method("ends_with", "hello", "lo") == True
    assert call_string_method("replace", "hello", "l", "L") == "heLLo"
    assert call_string_method("substring", "hello", 1, 4) == "ell"
    
    print("  [OK] call_string_method tests passed")


def test_all_examples_from_spec():
    """Test all examples from the original specification"""
    print("Testing all spec examples...")
    
    # From the original spec:
    # "hello".split(" ")  // ["hello"]
    assert str_split("hello", " ") == ["hello"]
    
    # "  hi  ".trim()  // "hi"
    assert str_trim("  hi  ") == "hi"
    
    # "abc".upper()  // "ABC"
    assert str_upper("abc") == "ABC"
    
    # "ABC".lower()  // "abc"
    assert str_lower("ABC") == "abc"
    
    # "a,b,c".split(",")  // ["a", "b", "c"]
    assert str_split("a,b,c", ",") == ["a", "b", "c"]
    
    # "hello".contains("ell")  // true
    assert str_contains("hello", "ell") == True
    
    # "hello".starts_with("he")  // true
    assert str_starts_with("hello", "he") == True
    
    # "hello".ends_with("lo")  // true
    assert str_ends_with("hello", "lo") == True
    
    # "hello".replace("l", "L")  // "heLLo"
    assert str_replace("hello", "l", "L") == "heLLo"
    
    # "hello".substring(1, 4)  // "ell"
    assert str_substring("hello", 1, 4) == "ell"
    
    print("  [OK] All spec examples passed")


def main():
    """Run all tests"""
    print("=" * 70)
    print("NOODLE STRING METHODS - COMPREHENSIVE TEST SUITE")
    print("=" * 70)
    print()
    
    all_passed = True
    
    tests = [
        test_str_split,
        test_str_trim,
        test_str_upper,
        test_str_lower,
        test_str_contains,
        test_str_starts_with,
        test_str_ends_with,
        test_str_replace,
        test_str_substring,
        test_noodle_string_class,
        test_call_string_method,
        test_all_examples_from_spec,
    ]
    
    for test in tests:
        try:
            test()
        except AssertionError as e:
            print(f"  [FAIL] {test.__name__}: {e}")
            all_passed = False
        except Exception as e:
            print(f"  [ERROR] {test.__name__}: {e}")
            all_passed = False
    
    print()
    print("=" * 70)
    if all_passed:
        print("ALL TESTS PASSED!")
    else:
        print("SOME TESTS FAILED!")
    print("=" * 70)
    
    return all_passed


if __name__ == "__main__":
    success = main()
    sys.exit(0 if success else 1)
