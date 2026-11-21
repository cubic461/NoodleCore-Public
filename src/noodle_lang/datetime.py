# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
NoodleCore DateTime Module Wrapper

This module provides date and time functionality for NoodleCore programs.
It wraps Python's built-in datetime module with a simplified interface.

Functions:
    now() - Get current datetime
    today() - Get today's date
    timestamp() - Get current Unix timestamp
    format(dt, fmt) - Format datetime to string
    parse(s, fmt) - Parse string to datetime

Classes available:
    datetime - Full datetime class from Python standard library
    date - Date class
    time - Time class
    timedelta - Timedelta class for time differences

Usage in NoodleCore:
    import datetime
    current = datetime.now()
    formatted = datetime.format(current, '%Y-%m-%d %H:%M:%S')

Note: This module re-exports all standard datetime functionality
while adding convenience methods for common operations.
"""

from datetime import datetime as _dt
from datetime import timedelta, date, time, timezone

# Core datetime functions
now = _dt.now
today = _dt.today

def timestamp():
    """
    Get the current Unix timestamp (seconds since epoch).
    
    Returns:
        float: Current Unix timestamp
    
    Example:
        ts = datetime.timestamp()
        print(f"Current timestamp: {ts}")
    """
    import time as _time
    return _time.time()

def format(dt, fmt='%Y-%m-%d %H:%M:%S'):
    """
    Format a datetime object to a string.
    
    Args:
        dt: datetime object to format
        fmt: Format string (default: '%Y-%m-%d %H:%M:%S')
    
    Returns:
        str: Formatted datetime string
    
    Common format codes:
        %Y - Year (4 digits)
        %m - Month (01-12)
        %d - Day (01-31)
        %H - Hour (00-23)
        %M - Minute (00-59)
        %S - Second (00-59)
    
    Example:
        now = datetime.now()
        print(datetime.format(now, '%d/%m/%Y'))
    """
    if hasattr(dt, 'strftime'):
        return dt.strftime(fmt)
    raise TypeError("Object does not support strftime")

def parse(s, fmt='%Y-%m-%d %H:%M:%S'):
    """
    Parse a string to a datetime object.
    
    Args:
        s: String to parse
        fmt: Expected format (default: '%Y-%m-%d %H:%M:%S')
    
    Returns:
        datetime: Parsed datetime object
    
    Example:
        dt = datetime.parse('2024-01-15 10:30:00')
    """
    return _dt.strptime(s, fmt)

def from_timestamp(ts):
    """
    Convert Unix timestamp to datetime object.
    
    Args:
        ts: Unix timestamp (seconds since epoch)
    
    Returns:
        datetime: Datetime object
    
    Example:
        dt = datetime.from_timestamp(1705312800)
    """
    return _dt.fromtimestamp(ts)

def days_ago(n):
    """
    Get datetime from n days ago.
    
    Args:
        n: Number of days ago
    
    Returns:
        datetime: Datetime object from n days ago
    
    Example:
        week_ago = datetime.days_ago(7)
    """
    return now() - timedelta(days=n)

def days_from_now(n):
    """
    Get datetime n days in the future.
    
    Args:
        n: Number of days in the future
    
    Returns:
        datetime: Datetime object n days from now
    
    Example:
        next_week = datetime.days_from_now(7)
    """
    return now() + timedelta(days=n)

def is_weekend(dt=None):
    """
    Check if a date is a weekend (Saturday or Sunday).
    
    Args:
        dt: datetime object (default: now)
    
    Returns:
        bool: True if weekend, False otherwise
    
    Example:
        if datetime.is_weekend():
            print("It's the weekend!")
    """
    if dt is None:
        dt = now()
    return dt.weekday() >= 5

def utcnow():
    """
    Get current UTC datetime.
    
    Returns:
        datetime: Current UTC datetime with timezone info
    
    Example:
        utc_time = datetime.utcnow()
    """
    return _dt.now(timezone.utc)

# Re-export datetime class for direct use
datetime = _dt

# Module metadata
__version__ = '1.0.0'
__author__ = 'NoodleCore Team'
