# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
NoodleCore JSON Module Wrapper

This module provides a simplified interface to Python's built-in json module.
It allows NoodleCore programs to easily serialize and deserialize JSON data.

Functions:
    dumps(obj, **kwargs) - Serialize object to JSON string
    loads(s, **kwargs) - Deserialize JSON string to Python object
    dump(obj, fp, **kwargs) - Serialize object to file
    load(fp, **kwargs) - Deserialize JSON file to Python object

Usage in NoodleCore:
    import json
    data = json.loads('{"name": "test", "value": 42}')
    text = json.dumps(data, indent=2)

Note: This is a thin wrapper around Python's standard json module.
All standard parameters and options are supported through kwargs.
"""

import json as _json

# Core serialization functions
dumps = _json.dumps
loads = _json.loads
dump = _json.dump
load = _json.load

# Additional convenience functions for common use cases
def pretty(obj, indent=2):
    """
    Serialize object to pretty-printed JSON string.
    
    Args:
        obj: Python object to serialize
        indent: Number of spaces for indentation (default: 2)
    
    Returns:
        str: Pretty-printed JSON string
    
    Example:
        data = {"name": "test", "items": [1, 2, 3]}
        print(json.pretty(data))
    """
    return _json.dumps(obj, indent=indent, ensure_ascii=False)

def compact(obj):
    """
    Serialize object to compact JSON string (no whitespace).
    
    Args:
        obj: Python object to serialize
    
    Returns:
        str: Compact JSON string with no extra whitespace
    
    Example:
        data = {"name": "test", "items": [1, 2, 3]}
        compact_str = json.compact(data)  # {"name":"test","items":[1,2,3]}
    """
    return _json.dumps(obj, separators=(',', ':'), ensure_ascii=False)

def safe_loads(s, default=None):
    """
    Safely parse JSON string, returning default on error.
    
    Args:
        s: JSON string to parse
        default: Value to return if parsing fails (default: None)
    
    Returns:
        Parsed object or default value
    
    Example:
        result = json.safe_loads('invalid json', default={})
        # Returns {} instead of raising exception
    """
    try:
        return _json.loads(s)
    except (ValueError, TypeError):
        return default

# Module metadata
__version__ = '1.0.0'
__author__ = 'NoodleCore Team'
