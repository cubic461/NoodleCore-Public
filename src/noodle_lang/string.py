#!/usr/bin/env python3
"""
Noodle Lang::String Methods - string.py
Copyright (c) 2025-2026 Michael van Erp. All rights reserved.

This file is part of the NoodleCore project.
Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.

String methods for Noodle language:

Methods:
    str.split(separator)       -> [str]     Split string by separator
    str.trim()                 -> str       Remove leading/trailing whitespace
    str.upper()                -> str       Convert to uppercase
    str.lower()                -> str       Convert to lowercase
    str.contains(substring)    -> bool      Check if contains substring
    str.starts_with(prefix)    -> bool      Check if starts with prefix
    str.ends_with(suffix)      -> bool      Check if ends with suffix
    str.replace(old, new)      -> str       Replace all occurrences
    str.substring(start, end)  -> str       Extract substring

Usage in Noodle:
    "hello".split(" ")         // ["hello"]
    "  hi  ".trim()            // "hi"
    "abc".upper()              // "ABC"
    "ABC".lower()              // "abc"
    "a,b,c".split(",")         // ["a", "b", "c"]
    "hello".contains("ell")    // true
    "hello".starts_with("he")  // true
    "hello".ends_with("lo")    // true
    "hello".replace("l", "L")  // "heLLo"
    "hello".substring(1, 4)    // "ell"
"""

from typing import List, Union


class NoodleString:
    """
    Noodle String wrapper with built-in methods.
    
    This class wraps Python strings and provides the Noodle string API.
    It can be used directly or the methods can be registered as builtins.
    """
    
    def __init__(self, value: str):
        if not isinstance(value, str):
            raise TypeError(f"Expected string, got {type(value).__name__}")
        self._value = value
    
    def __str__(self) -> str:
        return self._value
    
    def __repr__(self) -> str:
        return f'"{self._value}"'
    
    def __eq__(self, other) -> bool:
        if isinstance(other, NoodleString):
            return self._value == other._value
        if isinstance(other, str):
            return self._value == other
        return False
    
    def __len__(self) -> int:
        return len(self._value)
    
    # ========================================================================
    # STRING METHODS
    # ========================================================================
    
    def split(self, separator: str = " ") -> List[str]:
        """
        Split string by separator.
        
        Usage: "a,b,c".split(",") -> ["a", "b", "c"]
        """
        if not isinstance(separator, str):
            raise TypeError(f"split() requires string separator, got {type(separator).__name__}")
        return self._value.split(separator)
    
    def trim(self) -> str:
        """
        Remove leading and trailing whitespace.
        
        Usage: "  hi  ".trim() -> "hi"
        """
        return self._value.strip()
    
    def upper(self) -> str:
        """
        Convert to uppercase.
        
        Usage: "abc".upper() -> "ABC"
        """
        return self._value.upper()
    
    def lower(self) -> str:
        """
        Convert to lowercase.
        
        Usage: "ABC".lower() -> "abc"
        """
        return self._value.lower()
    
    def contains(self, substring: str) -> bool:
        """
        Check if string contains substring.
        
        Usage: "hello".contains("ell") -> true
        """
        if not isinstance(substring, str):
            raise TypeError(f"contains() requires string argument, got {type(substring).__name__}")
        return substring in self._value
    
    def starts_with(self, prefix: str) -> bool:
        """
        Check if string starts with prefix.
        
        Usage: "hello".starts_with("he") -> true
        """
        if not isinstance(prefix, str):
            raise TypeError(f"starts_with() requires string argument, got {type(prefix).__name__}")
        return self._value.startswith(prefix)
    
    def ends_with(self, suffix: str) -> bool:
        """
        Check if string ends with suffix.
        
        Usage: "hello".ends_with("lo") -> true
        """
        if not isinstance(suffix, str):
            raise TypeError(f"ends_with() requires string argument, got {type(suffix).__name__}")
        return self._value.endswith(suffix)
    
    def replace(self, old: str, new: str) -> str:
        """
        Replace all occurrences of old with new.
        
        Usage: "hello".replace("l", "L") -> "heLLo"
        """
        if not isinstance(old, str):
            raise TypeError(f"replace() old must be string, got {type(old).__name__}")
        if not isinstance(new, str):
            raise TypeError(f"replace() new must be string, got {type(new).__name__}")
        return self._value.replace(old, new)
    
    def substring(self, start: int, end: int = None) -> str:
        """
        Extract substring from start to end (exclusive).
        
        Usage: "hello".substring(1, 4) -> "ell"
        Usage: "hello".substring(2) -> "llo"
        """
        if not isinstance(start, int):
            # Handle float that is actually an integer
            if isinstance(start, float) and start.is_integer():
                start = int(start)
            else:
                raise TypeError(f"substring() start must be integer, got {type(start).__name__}")
        
        if end is None:
            return self._value[start:]
        
        if not isinstance(end, int):
            if isinstance(end, float) and end.is_integer():
                end = int(end)
            else:
                raise TypeError(f"substring() end must be integer, got {type(end).__name__}")
        
        return self._value[start:end]
    
    # Aliases for Python compatibility
    strip = trim


# ========================================================================
# STANDALONE FUNCTIONS (for VM builtin registration)
# ========================================================================

def str_split(string: str, separator: str = " ") -> List[str]:
    """
    Split string by separator.
    
    Can be called as:
        str_split("a,b,c", ",") -> ["a", "b", "c"]
    Or as method:
        "a,b,c".split(",") -> ["a", "b", "c"]
    """
    if not isinstance(string, str):
        raise TypeError(f"split() requires string, got {type(string).__name__}")
    if not isinstance(separator, str):
        raise TypeError(f"split() separator must be string, got {type(separator).__name__}")
    return string.split(separator)


def str_trim(string: str) -> str:
    """
    Remove leading and trailing whitespace.
    
    Usage: str_trim("  hi  ") -> "hi"
    """
    if not isinstance(string, str):
        raise TypeError(f"trim() requires string, got {type(string).__name__}")
    return string.strip()


def str_upper(string: str) -> str:
    """
    Convert to uppercase.
    
    Usage: str_upper("abc") -> "ABC"
    """
    if not isinstance(string, str):
        raise TypeError(f"upper() requires string, got {type(string).__name__}")
    return string.upper()


def str_lower(string: str) -> str:
    """
    Convert to lowercase.
    
    Usage: str_lower("ABC") -> "abc"
    """
    if not isinstance(string, str):
        raise TypeError(f"lower() requires string, got {type(string).__name__}")
    return string.lower()


def str_contains(string: str, substring: str) -> bool:
    """
    Check if string contains substring.
    
    Usage: str_contains("hello", "ell") -> true
    """
    if not isinstance(string, str):
        raise TypeError(f"contains() requires string, got {type(string).__name__}")
    if not isinstance(substring, str):
        raise TypeError(f"contains() substring must be string, got {type(substring).__name__}")
    return substring in string


def str_starts_with(string: str, prefix: str) -> bool:
    """
    Check if string starts with prefix.
    
    Usage: str_starts_with("hello", "he") -> true
    """
    if not isinstance(string, str):
        raise TypeError(f"starts_with() requires string, got {type(string).__name__}")
    if not isinstance(prefix, str):
        raise TypeError(f"starts_with() prefix must be string, got {type(prefix).__name__}")
    return string.startswith(prefix)


def str_ends_with(string: str, suffix: str) -> bool:
    """
    Check if string ends with suffix.
    
    Usage: str_ends_with("hello", "lo") -> true
    """
    if not isinstance(string, str):
        raise TypeError(f"ends_with() requires string, got {type(string).__name__}")
    if not isinstance(suffix, str):
        raise TypeError(f"ends_with() suffix must be string, got {type(suffix).__name__}")
    return string.endswith(suffix)


def str_replace(string: str, old: str, new: str) -> str:
    """
    Replace all occurrences of old with new.
    
    Usage: str_replace("hello", "l", "L") -> "heLLo"
    """
    if not isinstance(string, str):
        raise TypeError(f"replace() requires string, got {type(string).__name__}")
    if not isinstance(old, str):
        raise TypeError(f"replace() old must be string, got {type(old).__name__}")
    if not isinstance(new, str):
        raise TypeError(f"replace() new must be string, got {type(new).__name__}")
    return string.replace(old, new)


def str_substring(string: str, start: int, end: int = None) -> str:
    """
    Extract substring from start to end (exclusive).
    
    Usage: str_substring("hello", 1, 4) -> "ell"
    Usage: str_substring("hello", 2) -> "llo"
    """
    if not isinstance(string, str):
        raise TypeError(f"substring() requires string, got {type(string).__name__}")
    
    # Handle float that is actually an integer
    if isinstance(start, float) and start.is_integer():
        start = int(start)
    if not isinstance(start, int):
        raise TypeError(f"substring() start must be integer, got {type(start).__name__}")
    
    if end is None:
        return string[start:]
    
    if isinstance(end, float) and end.is_integer():
        end = int(end)
    if not isinstance(end, int):
        raise TypeError(f"substring() end must be integer, got {type(end).__name__}")
    
    return string[start:end]


# ========================================================================
# METHOD RESOLVER (for VM method call support)
# ========================================================================

STRING_METHODS = {
    "split": str_split,
    "trim": str_trim,
    "upper": str_upper,
    "lower": str_lower,
    "contains": str_contains,
    "starts_with": str_starts_with,
    "ends_with": str_ends_with,
    "replace": str_replace,
    "substring": str_substring,
    # Aliases
    "strip": str_trim,
}


def call_string_method(method_name: str, string_value: str, *args):
    """
    Call a string method by name.
    
    This is used by the VM to resolve method calls on strings.
    
    Args:
        method_name: Name of the method (e.g., "split", "trim")
        string_value: The string to call the method on
        *args: Method arguments
    
    Returns:
        Method result
    
    Raises:
        AttributeError: If method doesn't exist
    """
    if method_name not in STRING_METHODS:
        raise AttributeError(f"String has no method '{method_name}'")
    
    method_func = STRING_METHODS[method_name]
    return method_func(string_value, *args)


def get_string_methods() -> dict:
    """Get all available string methods."""
    return STRING_METHODS.copy()


# ========================================================================
# BUILTIN REGISTRATION (for stdlib.py integration)
# ========================================================================

STRING_BUILTIN_FUNCTIONS = {
    # These can be called as standalone functions
    "str_split": str_split,
    "str_trim": str_trim,
    "str_upper": str_upper,
    "str_lower": str_lower,
    "str_contains": str_contains,
    "str_starts_with": str_starts_with,
    "str_ends_with": str_ends_with,
    "str_replace": str_replace,
    "str_substring": str_substring,
}


# ========================================================================
# DEMO / TEST
# ========================================================================

def demo():
    """Demonstrate string methods"""
    print("=" * 70)
    print("NOODLE STRING METHODS DEMO")
    print("=" * 70)
    
    test_cases = [
        ('"hello".split(" ")', str_split("hello", " "), ["hello"]),
        ('"  hi  ".trim()', str_trim("  hi  "), "hi"),
        ('"abc".upper()', str_upper("abc"), "ABC"),
        ('"ABC".lower()', str_lower("ABC"), "abc"),
        ('"a,b,c".split(",")', str_split("a,b,c", ","), ["a", "b", "c"]),
        ('"hello".contains("ell")', str_contains("hello", "ell"), True),
        ('"hello".starts_with("he")', str_starts_with("hello", "he"), True),
        ('"hello".ends_with("lo")', str_ends_with("hello", "lo"), True),
        ('"hello".replace("l", "L")', str_replace("hello", "l", "L"), "heLLo"),
        ('"hello".substring(1, 4)', str_substring("hello", 1, 4), "ell"),
    ]
    
    all_passed = True
    for expr, result, expected in test_cases:
        status = "[OK]" if result == expected else "[FAIL]"
        if result != expected:
            all_passed = False
        print(f"{status} {expr}")
        print(f"      Result: {result}")
        print(f"      Expected: {expected}")
        print()
    
    if all_passed:
        print("All tests passed!")
    else:
        print("Some tests failed!")
    
    return all_passed


if __name__ == "__main__":
    demo()
