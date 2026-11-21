# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
NoodleCore Path Module Wrapper

This module provides file path utilities for NoodleCore programs.
It combines os.path and pathlib functionality into a simple interface.

Functions:
    exists(path) - Check if path exists
    isfile(path) - Check if path is a file
    isdir(path) - Check if path is a directory
    join(*paths) - Join path components
    basename(path) - Get filename from path
    dirname(path) - Get directory from path
    split(path) - Split path into (dirname, basename)
    ext(path) - Get file extension
    read(path) - Read file contents
    write(path, content) - Write content to file

Usage in NoodleCore:
    import path
    if path.exists('config.json'):
        config = path.read('config.json')

Note: This module wraps os.path and pathlib for cross-platform compatibility.
"""

import os
from pathlib import Path as _Path

# Core path operations from os.path
exists = os.path.exists
isfile = os.path.isfile
isdir = os.path.isdir
join = os.path.join

def basename(path):
    """
    Get the filename (final component) from a path.
    
    Args:
        path: File path
    
    Returns:
        str: Filename component
    
    Example:
        name = path.basename('/home/user/document.txt')
        # Returns: 'document.txt'
    """
    return os.path.basename(path)

def dirname(path):
    """
    Get the directory path from a full path.
    
    Args:
        path: File path
    
    Returns:
        str: Directory component
    
    Example:
        dir_path = path.dirname('/home/user/document.txt')
        # Returns: '/home/user'
    """
    return os.path.dirname(path)

def split(path):
    """
    Split a path into (dirname, basename) tuple.
    
    Args:
        path: File path
    
    Returns:
        tuple: (directory, filename)
    
    Example:
        dir_name, file_name = path.split('/home/user/document.txt')
    """
    return os.path.split(path)

def ext(path):
    """
    Get the file extension from a path.
    
    Args:
        path: File path
    
    Returns:
        str: File extension including the dot (e.g., '.txt')
    
    Example:
        extension = path.ext('document.txt')
        # Returns: '.txt'
    """
    return os.path.splitext(path)[1]

def no_ext(path):
    """
    Get the path without the file extension.
    
    Args:
        path: File path
    
    Returns:
        str: Path without extension
    
    Example:
        base = path.no_ext('document.txt')
        # Returns: 'document'
    """
    return os.path.splitext(path)[0]

def abspath(path):
    """
    Get the absolute path.
    
    Args:
        path: Relative or absolute path
    
    Returns:
        str: Absolute path
    
    Example:
        full_path = path.abspath('config.json')
    """
    return os.path.abspath(path)

def read(path, encoding='utf-8'):
    """
    Read file contents as string.
    
    Args:
        path: File path
        encoding: File encoding (default: utf-8)
    
    Returns:
        str: File contents
    
    Raises:
        FileNotFoundError: If file doesn't exist
    
    Example:
        content = path.read('config.json')
    """
    with open(path, 'r', encoding=encoding) as f:
        return f.read()

def write(path, content, encoding='utf-8'):
    """
    Write content to a file.
    
    Args:
        path: File path
        content: Content to write
        encoding: File encoding (default: utf-8)
    
    Example:
        path.write('output.txt', 'Hello, World!')
    """
    with open(path, 'w', encoding=encoding) as f:
        f.write(content)

def list_files(directory, pattern='*'):
    """
    List files in a directory matching a pattern.
    
    Args:
        directory: Directory path
        pattern: Glob pattern (default: '*')
    
    Returns:
        list: List of file paths
    
    Example:
        py_files = path.list_files('src', '*.py')
    """
    p = _Path(directory)
    return [str(f) for f in p.glob(pattern) if f.is_file()]

def mkdir(path):
    """
    Create a directory (and parent directories if needed).
    
    Args:
        path: Directory path to create
    
    Example:
        path.mkdir('output/logs')
    """
    _Path(path).mkdir(parents=True, exist_ok=True)

def size(path):
    """
    Get file size in bytes.
    
    Args:
        path: File path
    
    Returns:
        int: File size in bytes
    
    Example:
        file_size = path.size('document.pdf')
    """
    return os.path.getsize(path)

# Path class for advanced usage
Path = _Path

# Module metadata
__version__ = '1.0.0'
__author__ = 'NoodleCore Team'
