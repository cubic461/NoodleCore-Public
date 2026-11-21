# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
NoodleCore HTTP Module Wrapper

This module provides simple HTTP client functionality for NoodleCore programs.
It wraps urllib.request and urllib.parse to provide easy-to-use HTTP methods.

Functions:
    get(url, headers=None) - Perform HTTP GET request
    post(url, data=None, headers=None) - Perform HTTP POST request
    put(url, data=None, headers=None) - Perform HTTP PUT request
    delete(url, headers=None) - Perform HTTP DELETE request
    urlencode(data) - URL encode a dictionary

Usage in NoodleCore:
    import http
    response = http.get('https://api.example.com/data')
    result = http.post('https://api.example.com/submit', data={'key': 'value'})

Note: This module uses Python's built-in urllib for HTTP operations.
For more advanced use cases, consider using the requests library.
"""

import urllib.request
import urllib.parse
import urllib.error

# Default headers for requests
DEFAULT_HEADERS = {
    'User-Agent': 'NoodleCore/1.0',
    'Accept': 'application/json, text/plain, */*'
}

def get(url, headers=None):
    """
    Perform an HTTP GET request.
    
    Args:
        url: The URL to request
        headers: Optional dictionary of HTTP headers
    
    Returns:
        str: Response body as string
    
    Raises:
        urllib.error.HTTPError: On HTTP errors (4xx, 5xx)
        urllib.error.URLError: On connection errors
    
    Example:
        response = http.get('https://api.example.com/users')
        print(response)
    """
    merged_headers = {**DEFAULT_HEADERS, **(headers or {})}
    req = urllib.request.Request(url, headers=merged_headers, method='GET')
    with urllib.request.urlopen(req) as resp:
        return resp.read().decode('utf-8')

def post(url, data=None, headers=None, json_mode=True):
    """
    Perform an HTTP POST request.
    
    Args:
        url: The URL to request
        data: Dictionary of data to send
        headers: Optional dictionary of HTTP headers
        json_mode: If True, send as JSON; if False, send as form data
    
    Returns:
        str: Response body as string
    
    Example:
        result = http.post('https://api.example.com/users', 
                          data={'name': 'John', 'age': 30})
    """
    merged_headers = {**DEFAULT_HEADERS, **(headers or {})}
    
    if data is not None:
        if json_mode:
            import json
            encoded_data = json.dumps(data).encode('utf-8')
            merged_headers['Content-Type'] = 'application/json'
        else:
            encoded_data = urllib.parse.urlencode(data).encode('utf-8')
            merged_headers['Content-Type'] = 'application/x-www-form-urlencoded'
    else:
        encoded_data = None
    
    req = urllib.request.Request(url, data=encoded_data, headers=merged_headers, method='POST')
    with urllib.request.urlopen(req) as resp:
        return resp.read().decode('utf-8')

def put(url, data=None, headers=None):
    """
    Perform an HTTP PUT request.
    
    Args:
        url: The URL to request
        data: Dictionary of data to send (sent as JSON)
        headers: Optional dictionary of HTTP headers
    
    Returns:
        str: Response body as string
    """
    merged_headers = {**DEFAULT_HEADERS, **(headers or {})}
    
    if data is not None:
        import json
        encoded_data = json.dumps(data).encode('utf-8')
        merged_headers['Content-Type'] = 'application/json'
    else:
        encoded_data = None
    
    req = urllib.request.Request(url, data=encoded_data, headers=merged_headers, method='PUT')
    with urllib.request.urlopen(req) as resp:
        return resp.read().decode('utf-8')

def delete(url, headers=None):
    """
    Perform an HTTP DELETE request.
    
    Args:
        url: The URL to request
        headers: Optional dictionary of HTTP headers
    
    Returns:
        str: Response body as string
    """
    merged_headers = {**DEFAULT_HEADERS, **(headers or {})}
    req = urllib.request.Request(url, headers=merged_headers, method='DELETE')
    with urllib.request.urlopen(req) as resp:
        return resp.read().decode('utf-8')

def urlencode(data):
    """
    URL encode a dictionary for query strings or form data.
    
    Args:
        data: Dictionary to encode
    
    Returns:
        str: URL-encoded string
    
    Example:
        encoded = http.urlencode({'search': 'hello world', 'page': 1})
        # Returns: 'search=hello+world&page=1'
    """
    return urllib.parse.urlencode(data)

# Module metadata
__version__ = '1.0.0'
__author__ = 'NoodleCore Team'
