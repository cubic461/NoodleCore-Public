# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
NoodleCore Crypto Module Wrapper

This module provides cryptographic utilities for NoodleCore programs.
It wraps hashlib and secrets modules for common crypto operations.

Functions:
    md5(s) - Calculate MD5 hash of string
    sha256(s) - Calculate SHA256 hash of string
    sha512(s) - Calculate SHA512 hash of string
    random_hex(n) - Generate random hex string
    random_bytes(n) - Generate random bytes
    hash_password(password, salt) - Hash a password securely
    uuid() - Generate a random UUID

Usage in NoodleCore:
    import crypto
    hashed = crypto.sha256('my secret data')
    token = crypto.random_hex(32)

Note: MD5 is provided for compatibility but should not be used for security.
Use SHA256 or SHA512 for security-sensitive applications.
"""

import hashlib
import secrets
import uuid as _uuid

def md5(s):
    """
    Calculate MD5 hash of a string.
    
    WARNING: MD5 is not secure for cryptographic purposes.
    Use only for checksums, non-security hashing, or legacy compatibility.
    
    Args:
        s: String to hash
    
    Returns:
        str: Hexadecimal MD5 hash (32 characters)
    
    Example:
        checksum = crypto.md5('file contents')
    """
    if isinstance(s, str):
        s = s.encode('utf-8')
    return hashlib.md5(s).hexdigest()

def sha256(s):
    """
    Calculate SHA256 hash of a string.
    
    Args:
        s: String to hash
    
    Returns:
        str: Hexadecimal SHA256 hash (64 characters)
    
    Example:
        hashed = crypto.sha256('sensitive data')
    """
    if isinstance(s, str):
        s = s.encode('utf-8')
    return hashlib.sha256(s).hexdigest()

def sha512(s):
    """
    Calculate SHA512 hash of a string.
    
    Args:
        s: String to hash
    
    Returns:
        str: Hexadecimal SHA512 hash (128 characters)
    
    Example:
        hashed = crypto.sha512('highly sensitive data')
    """
    if isinstance(s, str):
        s = s.encode('utf-8')
    return hashlib.sha512(s).hexdigest()

def random_hex(n=16):
    """
    Generate a random hexadecimal string.
    
    Args:
        n: Number of bytes (output will be 2*n characters)
    
    Returns:
        str: Random hex string
    
    Example:
        token = crypto.random_hex(32)  # 64 character token
    """
    return secrets.token_hex(n)

def random_bytes(n=32):
    """
    Generate random bytes.
    
    Args:
        n: Number of bytes to generate
    
    Returns:
        bytes: Random bytes
    
    Example:
        key = crypto.random_bytes(32)
    """
    return secrets.token_bytes(n)

def random_int(min_val, max_val):
    """
    Generate a random integer in range [min_val, max_val].
    
    Args:
        min_val: Minimum value (inclusive)
        max_val: Maximum value (inclusive)
    
    Returns:
        int: Random integer
    
    Example:
        dice_roll = crypto.random_int(1, 6)
    """
    return secrets.randbelow(max_val - min_val + 1) + min_val

def hash_password(password, salt=None):
    """
    Hash a password with salt using SHA256.
    
    Args:
        password: Password string
        salt: Optional salt (generated if not provided)
    
    Returns:
        dict: {'hash': hashed_password, 'salt': salt_used}
    
    Example:
        result = crypto.hash_password('my_password')
        # Store result['hash'] and result['salt']
    """
    if salt is None:
        salt = random_hex(16)
    
    combined = f"{salt}:{password}"
    hashed = sha256(combined)
    
    return {'hash': hashed, 'salt': salt}

def verify_password(password, stored_hash, salt):
    """
    Verify a password against stored hash.
    
    Args:
        password: Password to verify
        stored_hash: Previously stored hash
        salt: Salt used when hashing
    
    Returns:
        bool: True if password matches
    
    Example:
        if crypto.verify_password(user_input, stored_hash, stored_salt):
            print("Access granted")
    """
    result = hash_password(password, salt)
    return result['hash'] == stored_hash

def uuid():
    """
    Generate a random UUID4 string.
    
    Returns:
        str: UUID string (36 characters with hyphens)
    
    Example:
        id = crypto.uuid()
        # Returns: 'a1b2c3d4-e5f6-7890-abcd-ef1234567890'
    """
    return str(_uuid.uuid4())

def uuid_short():
    """
    Generate a short UUID (no hyphens).
    
    Returns:
        str: UUID string without hyphens (32 characters)
    
    Example:
        id = crypto.uuid_short()
    """
    return _uuid.uuid4().hex

def file_hash(path, algorithm='sha256'):
    """
    Calculate hash of a file's contents.
    
    Args:
        path: File path
        algorithm: Hash algorithm ('md5', 'sha256', 'sha512')
    
    Returns:
        str: Hexadecimal hash of file contents
    
    Example:
        file_checksum = crypto.file_hash('document.pdf', 'sha256')
    """
    if algorithm == 'md5':
        h = hashlib.md5()
    elif algorithm == 'sha512':
        h = hashlib.sha512()
    else:
        h = hashlib.sha256()
    
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(8192), b''):
            h.update(chunk)
    
    return h.hexdigest()

def constant_time_compare(a, b):
    """
    Compare two strings in constant time (to prevent timing attacks).
    
    Args:
        a: First string
        b: Second string
    
    Returns:
        bool: True if strings are equal
    
    Example:
        if crypto.constant_time_compare(user_token, expected_token):
            print("Valid token")
    """
    return secrets.compare_digest(a, b)

# Module metadata
__version__ = '1.0.0'
__author__ = 'NoodleCore Team'
