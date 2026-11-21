# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
Noodle Lang Redis Client - Pure Python Implementation

A socket-based Redis client with no external dependencies.
Implements the Redis RESP (REdis Serialization Protocol) for communication.

Author: NoodleCore Team
License: MIT
"""

import socket
from typing import Optional, Union, List, Any


class RedisError(Exception):
    """Base exception for Redis client errors."""
    pass


class RedisConnectionError(RedisError):
    """Raised when connection to Redis server fails."""
    pass


class RedisResponseError(RedisError):
    """Raised when Redis returns an error response."""
    pass


class RedisClient:
    """
    A pure Python Redis client using socket-based communication.
    
    Implements the RESP protocol for communicating with Redis servers.
    No external dependencies required.
    
    Attributes:
        host (str): Redis server hostname
        port (int): Redis server port
        socket_timeout (float): Socket timeout in seconds
        _socket: Socket connection object
    
    Example:
        >>> client = RedisClient(host='localhost', port=6379)
        >>> client.set('key', 'value')
        True
        >>> client.get('key')
        'value'
    """
    
    # RESP protocol constants
    CRLF = b'\r\n'
    SIMPLE_STRING = b'+'
    ERROR = b'-'
    INTEGER = b':'
    BULK_STRING = b'$'
    ARRAY = b'*'
    
    def __init__(self, host: str = 'localhost', port: int = 6379, 
                 socket_timeout: float = 5.0, socket_buffer_size: int = 65536):
        """
        Initialize Redis client and establish connection.
        
        Args:
            host: Redis server hostname (default: 'localhost')
            port: Redis server port (default: 6379)
            socket_timeout: Socket timeout in seconds (default: 5.0)
            socket_buffer_size: Buffer size for socket reads (default: 65536)
        
        Raises:
            RedisConnectionError: If connection fails
        """
        self.host = host
        self.port = port
        self.socket_timeout = socket_timeout
        self.socket_buffer_size = socket_buffer_size
        self._socket: Optional[socket.socket] = None
        self._connected = False
        
        # Auto-connect on initialization
        self._connect()
    
    def _connect(self) -> None:
        """
        Establish socket connection to Redis server.
        
        Raises:
            RedisConnectionError: If connection fails
        """
        try:
            self._socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            self._socket.settimeout(self.socket_timeout)
            self._socket.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
            self._socket.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self._socket.connect((self.host, self.port))
            self._connected = True
        except socket.error as e:
            self._connected = False
            raise RedisConnectionError(
                f"Failed to connect to Redis at {self.host}:{self.port}: {e}"
            )
    
    def _disconnect(self) -> None:
        """Close socket connection gracefully."""
        if self._socket:
            try:
                self._socket.close()
            except socket.error:
                pass
            finally:
                self._socket = None
                self._connected = False
    
    def _ensure_connected(self) -> None:
        """
        Ensure there is an active connection to Redis.
        
        Raises:
            RedisConnectionError: If not connected
        """
        if not self._connected or not self._socket:
            raise RedisConnectionError("Not connected to Redis server")
    
    def _encode_command(self, *args: Union[str, bytes, int, float]) -> bytes:
        """
        Encode command arguments using RESP protocol.
        
        Args:
            *args: Command arguments to encode
        
        Returns:
            Encoded command as bytes
        
        Example:
            >>> client._encode_command('SET', 'key', 'value')
            b'*3\\r\\n$3\\r\\nSET\\r\\n$3\\r\\nkey\\r\\n$5\\r\\nvalue\\r\\n'
        """
        parts = []
        
        # Start with array header
        parts.append(self.ARRAY + str(len(args)).encode() + self.CRLF)
        
        for arg in args:
            # Convert argument to bytes
            if isinstance(arg, bytes):
                data = arg
            elif isinstance(arg, (int, float)):
                data = str(arg).encode()
            else:
                data = str(arg).encode()
            
            # Add bulk string header and data
            parts.append(self.BULK_STRING + str(len(data)).encode() + self.CRLF)
            parts.append(data + self.CRLF)
        
        return b''.join(parts)
    
    def _send_command(self, *args: Union[str, bytes, int, float]) -> None:
        """
        Send encoded command to Redis server.
        
        Args:
            *args: Command arguments
        
        Raises:
            RedisConnectionError: If send fails
        """
        self._ensure_connected()
        command = self._encode_command(*args)
        
        try:
            self._socket.sendall(command)
        except socket.error as e:
            self._connected = False
            raise RedisConnectionError(f"Failed to send command: {e}")
    
    def _read_line(self) -> bytes:
        """
        Read a line (until CRLF) from socket.
        
        Returns:
            Line as bytes without CRLF
        
        Raises:
            RedisConnectionError: If read fails
        """
        self._ensure_connected()
        
        try:
            line = b''
            while not line.endswith(self.CRLF):
                chunk = self._socket.recv(1)
                if not chunk:
                    raise RedisConnectionError("Connection closed by server")
                line += chunk
            return line[:-2]  # Remove CRLF
        except socket.error as e:
            self._connected = False
            raise RedisConnectionError(f"Failed to read from socket: {e}")
    
    def _read_bytes(self, length: int) -> bytes:
        """
        Read exact number of bytes from socket.
        
        Args:
            length: Number of bytes to read
        
        Returns:
            Read bytes
        
        Raises:
            RedisConnectionError: If read fails
        """
        self._ensure_connected()
        
        try:
            data = b''
            remaining = length
            
            while remaining > 0:
                chunk = self._socket.recv(min(remaining, self.socket_buffer_size))
                if not chunk:
                    raise RedisConnectionError("Connection closed by server")
                data += chunk
                remaining -= len(chunk)
            
            return data
        except socket.error as e:
            self._connected = False
            raise RedisConnectionError(f"Failed to read from socket: {e}")
    
    def _read_response(self) -> Any:
        """
        Read and parse RESP response from Redis server.
        
        Returns:
            Parsed response (str, int, list, or None)
        
        Raises:
            RedisResponseError: If Redis returns an error
            RedisConnectionError: If connection fails
        """
        # Read the type identifier
        type_byte = self._read_bytes(1)
        
        if type_byte == self.SIMPLE_STRING:
            # Simple string response
            return self._read_line().decode('utf-8')
        
        elif type_byte == self.ERROR:
            # Error response
            error_msg = self._read_line().decode('utf-8')
            raise RedisResponseError(error_msg)
        
        elif type_byte == self.INTEGER:
            # Integer response
            return int(self._read_line().decode('utf-8'))
        
        elif type_byte == self.BULK_STRING:
            # Bulk string response
            length = int(self._read_line().decode('utf-8'))
            
            if length == -1:
                return None  # Null bulk string
            
            data = self._read_bytes(length)
            self._read_bytes(2)  # Read trailing CRLF
            return data.decode('utf-8')
        
        elif type_byte == self.ARRAY:
            # Array response
            count = int(self._read_line().decode('utf-8'))
            
            if count == -1:
                return None  # Null array
            
            result = []
            for _ in range(count):
                result.append(self._read_response())
            return result
        
        else:
            raise RedisResponseError(f"Unknown response type: {type_byte}")
    
    def execute(self, *args: Union[str, bytes, int, float]) -> Any:
        """
        Execute a raw Redis command.
        
        Args:
            *args: Command and arguments
        
        Returns:
            Parsed response from Redis
        
        Example:
            >>> client.execute('PING')
            'PONG'
        """
        self._send_command(*args)
        return self._read_response()
    
    # ==================== Basic Key Operations ====================
    
    def get(self, key: str) -> Optional[str]:
        """
        Get the value of a key.
        
        Args:
            key: Key to retrieve
        
        Returns:
            Value as string, or None if key doesn't exist
        
        Example:
            >>> client.set('name', 'Alice')
            True
            >>> client.get('name')
            'Alice'
            >>> client.get('nonexistent')
            None
        """
        return self.execute('GET', key)
    
    def set(self, key: str, value: Union[str, bytes, int, float], 
            ttl: Optional[int] = None) -> bool:
        """
        Set key to hold the string value.
        
        Args:
            key: Key to set
            value: Value to store
            ttl: Time-to-live in seconds (optional)
        
        Returns:
            True if successful
        
        Example:
            >>> client.set('key', 'value')
            True
            >>> client.set('temp', 'data', ttl=60)  # Expires in 60 seconds
            True
        """
        if ttl is not None:
            self.execute('SET', key, value, 'EX', ttl)
        else:
            self.execute('SET', key, value)
        return True
    
    def delete(self, key: str) -> bool:
        """
        Delete a key.
        
        Args:
            key: Key to delete
        
        Returns:
            True if key was deleted, False if key didn't exist
        
        Example:
            >>> client.set('key', 'value')
            True
            >>> client.delete('key')
            True
            >>> client.delete('key')  # Already deleted
            False
        """
        result = self.execute('DEL', key)
        return result > 0
    
    def exists(self, key: str) -> bool:
        """
        Check if key exists.
        
        Args:
            key: Key to check
        
        Returns:
            True if key exists, False otherwise
        
        Example:
            >>> client.set('key', 'value')
            True
            >>> client.exists('key')
            True
            >>> client.exists('nonexistent')
            False
        """
        result = self.execute('EXISTS', key)
        return result > 0
    
    # ==================== Expiration Operations ====================
    
    def expire(self, key: str, seconds: int) -> bool:
        """
        Set a timeout on key.
        
        After the timeout has expired, the key will automatically be deleted.
        
        Args:
            key: Key to set expiration on
            seconds: Time until expiration in seconds
        
        Returns:
            True if timeout was set, False if key doesn't exist
        
        Example:
            >>> client.set('session', 'data')
            True
            >>> client.expire('session', 3600)  # Expires in 1 hour
            True
        """
        result = self.execute('EXPIRE', key, seconds)
        return result > 0
    
    def ttl(self, key: str) -> int:
        """
        Get the time-to-live for a key.
        
        Args:
            key: Key to check
        
        Returns:
            TTL in seconds, -1 if no expiration, -2 if key doesn't exist
        
        Example:
            >>> client.set('key', 'value', ttl=100)
            True
            >>> client.ttl('key')
            98  # Approximate
        """
        return self.execute('TTL', key)
    
    def persist(self, key: str) -> bool:
        """
        Remove the expiration from a key.
        
        Args:
            key: Key to make persistent
        
        Returns:
            True if expiration was removed, False if key doesn't exist or has no expiration
        
        Example:
            >>> client.set('key', 'value', ttl=60)
            True
            >>> client.persist('key')
            True
        """
        result = self.execute('PERSIST', key)
        return result > 0
    
    # ==================== Key Pattern Operations ====================
    
    def keys(self, pattern: str = '*') -> List[str]:
        """
        Find all keys matching the given pattern.
        
        WARNING: This operation is O(N) where N is the number of keys in the database.
        Use with caution on large databases.
        
        Args:
            pattern: Pattern to match (supports *, ?, [])
        
        Returns:
            List of matching keys
        
        Example:
            >>> client.set('user:1', 'Alice')
            True
            >>> client.set('user:2', 'Bob')
            True
            >>> client.keys('user:*')
            ['user:1', 'user:2']
        """
        result = self.execute('KEYS', pattern)
        return result if result else []
    
    # ==================== Numeric Operations ====================
    
    def incr(self, key: str) -> int:
        """
        Increment the integer value of a key by one.
        
        If the key does not exist, it is set to 0 before performing the operation.
        
        Args:
            key: Key to increment
        
        Returns:
            The new value after increment
        
        Raises:
            RedisResponseError: If value is not an integer
        
        Example:
            >>> client.set('counter', '10')
            True
            >>> client.incr('counter')
            11
            >>> client.incr('new_counter')  # Starts at 0
            1
        """
        return self.execute('INCR', key)
    
    def incrby(self, key: str, increment: int) -> int:
        """
        Increment the integer value of a key by the given amount.
        
        Args:
            key: Key to increment
            increment: Amount to increment by
        
        Returns:
            The new value after increment
        
        Example:
            >>> client.set('score', '100')
            True
            >>> client.incrby('score', 50)
            150
        """
        return self.execute('INCRBY', key, increment)
    
    def decr(self, key: str) -> int:
        """
        Decrement the integer value of a key by one.
        
        If the key does not exist, it is set to 0 before performing the operation.
        
        Args:
            key: Key to decrement
        
        Returns:
            The new value after decrement
        
        Example:
            >>> client.set('stock', '10')
            True
            >>> client.decr('stock')
            9
        """
        return self.execute('DECR', key)
    
    def decrby(self, key: str, decrement: int) -> int:
        """
        Decrement the integer value of a key by the given amount.
        
        Args:
            key: Key to decrement
            decrement: Amount to decrement by
        
        Returns:
            The new value after decrement
        
        Example:
            >>> client.set('lives', '3')
            True
            >>> client.decrby('lives', 1)
            2
        """
        return self.execute('DECRBY', key, decrement)
    
    # ==================== Utility Operations ====================
    
    def ping(self) -> bool:
        """
        Test connection to Redis server.
        
        Returns:
            True if server responds with PONG
        
        Example:
            >>> client.ping()
            True
        """
        result = self.execute('PING')
        return result == 'PONG'
    
    def flushdb(self) -> bool:
        """
        Remove all keys from the current database.
        
        WARNING: This is a destructive operation!
        
        Returns:
            True if successful
        
        Example:
            >>> client.flushdb()
            True
        """
        self.execute('FLUSHDB')
        return True
    
    def flushall(self) -> bool:
        """
        Remove all keys from all databases.
        
        WARNING: This is a destructive operation!
        
        Returns:
            True if successful
        
        Example:
            >>> client.flushall()
            True
        """
        self.execute('FLUSHALL')
        return True
    
    def dbsize(self) -> int:
        """
        Return the number of keys in the selected database.
        
        Returns:
            Number of keys
        
        Example:
            >>> client.dbsize()
            42
        """
        return self.execute('DBSIZE')
    
    def info(self, section: Optional[str] = None) -> str:
        """
        Get information and statistics about the server.
        
        Args:
            section: Optional section to query (e.g., 'memory', 'replication')
        
        Returns:
            Server information as string
        
        Example:
            >>> info = client.info('memory')
            >>> print(info)
        """
        if section:
            return self.execute('INFO', section)
        return self.execute('INFO')
    
    def select(self, database: int) -> bool:
        """
        Select a Redis database by index.
        
        Args:
            database: Database index (0-15 by default)
        
        Returns:
            True if successful
        
        Example:
            >>> client.select(1)  # Switch to database 1
            True
        """
        self.execute('SELECT', database)
        return True
    
    def type(self, key: str) -> str:
        """
        Determine the type stored at key.
        
        Args:
            key: Key to check
        
        Returns:
            Type as string: 'string', 'list', 'set', 'zset', 'hash', 'none'
        
        Example:
            >>> client.set('key', 'value')
            True
            >>> client.type('key')
            'string'
        """
        return self.execute('TYPE', key)
    
    def rename(self, old_key: str, new_key: str) -> bool:
        """
        Rename a key.
        
        Args:
            old_key: Current key name
            new_key: New key name
        
        Returns:
            True if successful
        
        Raises:
            RedisResponseError: If old_key doesn't exist
        
        Example:
            >>> client.set('old', 'value')
            True
            >>> client.rename('old', 'new')
            True
        """
        self.execute('RENAME', old_key, new_key)
        return True
    
    # ==================== Context Manager Support ====================
    
    def __enter__(self) -> 'RedisClient':
        """Enter context manager - returns self."""
        return self
    
    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        """Exit context manager - close connection."""
        self._disconnect()
    
    def __del__(self) -> None:
        """Destructor - ensure connection is closed."""
        self._disconnect()
    
    def __repr__(self) -> str:
        """String representation of the client."""
        status = "connected" if self._connected else "disconnected"
        return f"RedisClient(host='{self.host}', port={self.port}, status='{status}')"


# ==================== Module-level Functions ====================

def connect(host: str = 'localhost', port: int = 6379, 
            socket_timeout: float = 5.0) -> RedisClient:
    """
    Create and return a Redis client connection.
    
    This is a convenience function for creating a RedisClient instance.
    
    Args:
        host: Redis server hostname (default: 'localhost')
        port: Redis server port (default: 6379)
        socket_timeout: Socket timeout in seconds (default: 5.0)
    
    Returns:
        Connected RedisClient instance
    
    Example:
        >>> client = connect('localhost', 6379)
        >>> client.ping()
        True
    """
    return RedisClient(host=host, port=port, socket_timeout=socket_timeout)


# ==================== Example Usage ====================

if __name__ == '__main__':
    # Example usage demonstration
    print("Noodle Lang Redis Client - Pure Python Implementation")
    print("=" * 55)
    
    try:
        # Connect to Redis
        with connect('localhost', 6379) as client:
            print(f"Connected: {client}")
            
            # Basic operations
            print("\n--- Basic Operations ---")
            client.set('test_key', 'test_value')
            print(f"SET test_key = 'test_value'")
            
            value = client.get('test_key')
            print(f"GET test_key = '{value}'")
            
            exists = client.exists('test_key')
            print(f"EXISTS test_key = {exists}")
            
            # TTL operations
            print("\n--- TTL Operations ---")
            client.set('temp_key', 'expires_soon', ttl=10)
            print(f"SET temp_key with TTL=10s")
            
            ttl = client.ttl('temp_key')
            print(f"TTL temp_key = {ttl}s")
            
            # Numeric operations
            print("\n--- Numeric Operations ---")
            client.set('counter', '0')
            print(f"SET counter = 0")
            
            new_val = client.incr('counter')
            print(f"INCR counter = {new_val}")
            
            new_val = client.incrby('counter', 5)
            print(f"INCRBY counter 5 = {new_val}")
            
            # Pattern matching
            print("\n--- Pattern Matching ---")
            client.set('user:1', 'Alice')
            client.set('user:2', 'Bob')
            keys = client.keys('user:*')
            print(f"KEYS user:* = {keys}")
            
            # Cleanup
            print("\n--- Cleanup ---")
            client.delete('test_key')
            client.delete('temp_key')
            client.delete('counter')
            client.delete('user:1')
            client.delete('user:2')
            print("Deleted all test keys")
            
            print("\nDone!")
            
    except RedisConnectionError as e:
        print(f"Connection Error: {e}")
        print("Make sure Redis server is running on localhost:6379")
    except RedisResponseError as e:
        print(f"Redis Error: {e}")
