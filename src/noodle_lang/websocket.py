# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
WebSocket Client Implementation for NoodleLang
Supports RFC 6455 WebSocket protocol
"""

import socket
import hashlib
import base64
import struct
import os
import re
from typing import Optional, Union


class WebSocketError(Exception):
    """WebSocket-related errors"""
    pass


class WebSocket:
    """WebSocket client implementation (RFC 6455)"""
    
    # Opcode constants
    OP_CONT = 0x0
    OP_TEXT = 0x1
    OP_BINARY = 0x2
    OP_CLOSE = 0x8
    OP_PING = 0x9
    OP_PONG = 0xA
    
    def __init__(self, url: str):
        self.url = url
        self.sock: Optional[socket.socket] = None
        self.connected = False
        self.host = ""
        self.port = 80
        self.path = "/"
        self.secure = False
        self.headers = {}
        self._recv_buffer = b""
        
    def _parse_url(self) -> None:
        """Parse WebSocket URL into components"""
        # ws://host:port/path or wss://host:port/path
        pattern = r'^(wss?)://([^:/?#]+)(?::(\d+))?(/[^?#]*)?'
        match = re.match(pattern, self.url)
        
        if not match:
            raise WebSocketError(f"Invalid WebSocket URL: {self.url}")
        
        self.secure = match.group(1) == 'wss'
        self.host = match.group(2)
        self.port = int(match.group(3)) if match.group(3) else (443 if self.secure else 80)
        self.path = match.group(4) or "/"
        
    def _generate_key(self) -> str:
        """Generate WebSocket handshake key"""
        random_bytes = os.urandom(16)
        return base64.b64encode(random_bytes).decode('ascii')
    
    def _compute_accept_key(self, key: str) -> str:
        """Compute Sec-WebSocket-Accept from key"""
        GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        combined = key + GUID
        sha1 = hashlib.sha1(combined.encode('utf-8')).digest()
        return base64.b64encode(sha1).decode('ascii')
        
    def connect(self) -> 'WebSocket':
        """Connect to WebSocket server and perform handshake"""
        if self.connected:
            return self
            
        self._parse_url()
        
        # Create socket
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.settimeout(30.0)
        
        # Handle SSL/TLS for wss://
        if self.secure:
            try:
                import ssl
                context = ssl.create_default_context()
                self.sock = context.wrap_socket(self.sock, server_hostname=self.host)
            except ImportError:
                raise WebSocketError("SSL not available for wss:// connections")
        
        # Connect to server
        try:
            self.sock.connect((self.host, self.port))
        except socket.error as e:
            raise WebSocketError(f"Failed to connect to {self.host}:{self.port}: {e}")
        
        # Perform WebSocket handshake
        key = self._generate_key()
        
        handshake_headers = {
            'Host': f"{self.host}:{self.port}",
            'Upgrade': 'websocket',
            'Connection': 'Upgrade',
            'Sec-WebSocket-Key': key,
            'Sec-WebSocket-Version': '13',
            'User-Agent': 'NoodleLang-WebSocket/1.0'
        }
        
        # Add custom headers
        handshake_headers.update(self.headers)
        
        # Build HTTP upgrade request
        request_lines = [f"GET {self.path} HTTP/1.1"]
        for name, value in handshake_headers.items():
            request_lines.append(f"{name}: {value}")
        request = "\r\n".join(request_lines) + "\r\n\r\n"
        
        # Send handshake
        self.sock.sendall(request.encode('utf-8'))
        
        # Receive handshake response
        response = b""
        while b"\r\n\r\n" not in response:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise WebSocketError("Connection closed during handshake")
            response += chunk
        
        # Parse response
        response_text = response.decode('utf-8', errors='replace')
        header_end = response_text.find("\r\n\r\n")
        headers_text = response_text[:header_end]
        
        # Store any extra data for later
        self._recv_buffer = response[header_end + 4:]
        
        # Validate response
        if "HTTP/1.1 101" not in headers_text and "HTTP/1.0 101" not in headers_text:
            raise WebSocketError(f"Handshake failed: {headers_text.split(chr(10))[0]}")
        
        # Verify accept key
        expected_accept = self._compute_accept_key(key)
        if expected_accept not in headers_text:
            raise WebSocketError("Invalid Sec-WebSocket-Accept in response")
        
        self.connected = True
        return self
        
    def _send_frame(self, opcode: int, payload: Union[str, bytes]) -> None:
        """Send a WebSocket frame"""
        if not self.connected or not self.sock:
            raise WebSocketError("WebSocket not connected")
        
        # Convert string to bytes
        if isinstance(payload, str):
            payload = payload.encode('utf-8')
        
        length = len(payload)
        
        # Build frame
        # FIN bit (1) + RSV (000) + opcode (4 bits)
        frame = bytearray()
        frame.append(0x80 | opcode)  # FIN=1, opcode
        
        # Payload length
        if length <= 125:
            frame.append(length)
        elif length <= 65535:
            frame.append(126)
            frame.extend(struct.pack('!H', length))
        else:
            frame.append(127)
            frame.extend(struct.pack('!Q', length))
        
        # Mask (required for client) - 4 bytes
        mask = os.urandom(4)
        frame.extend(mask)
        
        # Masked payload
        masked = bytearray(length)
        for i in range(length):
            masked[i] = payload[i] ^ mask[i % 4]
        frame.extend(masked)
        
        # Send frame
        self.sock.sendall(bytes(frame))
        
    def _recv_frame(self) -> tuple:
        """Receive a WebSocket frame, returns (opcode, payload)"""
        if not self.sock:
            raise WebSocketError("WebSocket not connected")
        
        # Read first 2 bytes
        data = self._recv_exact(2)
        
        fin = (data[0] & 0x80) >> 7
        opcode = data[0] & 0x0F
        masked = (data[1] & 0x80) >> 7
        length = data[1] & 0x7F
        
        # Extended payload length
        if length == 126:
            ext = self._recv_exact(2)
            length = struct.unpack('!H', ext)[0]
        elif length == 127:
            ext = self._recv_exact(8)
            length = struct.unpack('!Q', ext)[0]
        
        # Masking key (server shouldn't mask, but handle it)
        mask = b""
        if masked:
            mask = self._recv_exact(4)
        
        # Payload
        payload = self._recv_exact(length)
        
        # Unmask if needed
        if masked:
            unmasked = bytearray(length)
            for i in range(length):
                unmasked[i] = payload[i] ^ mask[i % 4]
            payload = bytes(unmasked)
        
        return (opcode, payload)
    
    def _recv_exact(self, n: int) -> bytes:
        """Receive exactly n bytes"""
        while len(self._recv_buffer) < n:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise WebSocketError("Connection closed")
            self._recv_buffer += chunk
        
        result = self._recv_buffer[:n]
        self._recv_buffer = self._recv_buffer[n:]
        return result
        
    def send(self, data: Union[str, bytes]) -> None:
        """Send data over WebSocket"""
        if isinstance(data, bytes):
            self._send_frame(self.OP_BINARY, data)
        else:
            self._send_frame(self.OP_TEXT, data)
        
    def receive(self) -> str:
        """Receive data from WebSocket"""
        while True:
            opcode, payload = self._recv_frame()
            
            if opcode == self.OP_TEXT:
                return payload.decode('utf-8')
            elif opcode == self.OP_BINARY:
                return payload  # Return bytes as-is for binary
            elif opcode == self.OP_PING:
                # Respond with pong
                self._send_frame(self.OP_PONG, payload)
            elif opcode == self.OP_PONG:
                # Ignore pong, continue reading
                pass
            elif opcode == self.OP_CLOSE:
                self._handle_close(payload)
                raise WebSocketError("Connection closed by server")
            elif opcode == self.OP_CONT:
                # Continuation frame - not handling fragmented messages yet
                raise WebSocketError("Continuation frames not supported")
        
    def receive_bytes(self) -> bytes:
        """Receive binary data from WebSocket"""
        while True:
            opcode, payload = self._recv_frame()
            
            if opcode == self.OP_BINARY:
                return payload
            elif opcode == self.OP_TEXT:
                return payload.decode('utf-8').encode('utf-8')
            elif opcode == self.OP_PING:
                self._send_frame(self.OP_PONG, payload)
            elif opcode == self.OP_PONG:
                pass
            elif opcode == self.OP_CLOSE:
                self._handle_close(payload)
                raise WebSocketError("Connection closed by server")
        
    def _handle_close(self, payload: bytes) -> None:
        """Handle close frame"""
        if len(payload) >= 2:
            code = struct.unpack('!H', payload[:2])[0]
            reason = payload[2:].decode('utf-8', errors='replace')
        else:
            code = 1000
            reason = ""
        
        # Send close frame back
        try:
            self._send_frame(self.OP_CLOSE, payload[:2] if len(payload) >= 2 else b'\x03\xe8')
        except:
            pass
        
        self.connected = False
        
    def ping(self, data: bytes = b"") -> None:
        """Send a ping frame"""
        self._send_frame(self.OP_PING, data)
        
    def close(self, code: int = 1000, reason: str = "") -> None:
        """Close WebSocket connection"""
        if not self.connected:
            return
            
        # Send close frame
        payload = struct.pack('!H', code) + reason.encode('utf-8')
        try:
            self._send_frame(self.OP_CLOSE, payload)
        except:
            pass
        
        self.connected = False
        
        # Close socket
        if self.sock:
            try:
                self.sock.close()
            except:
                pass
            self.sock = None
            
    def __enter__(self) -> 'WebSocket':
        return self
        
    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        self.close()
        
    def __repr__(self) -> str:
        status = "connected" if self.connected else "disconnected"
        return f"<WebSocket {self.url} [{status}]>"


def connect(url: str, headers: dict = None) -> WebSocket:
    """
    Connect to a WebSocket server.
    
    Args:
        url: WebSocket URL (ws:// or wss://)
        headers: Optional custom headers for handshake
        
    Returns:
        Connected WebSocket instance
    """
    ws = WebSocket(url)
    if headers:
        ws.headers = headers
    return ws.connect()


# Example usage
if __name__ == "__main__":
    # Test with echo server
    ws = connect("wss://echo.websocket.org")
    print(f"Connected: {ws}")
    
    ws.send("Hello, WebSocket!")
    response = ws.receive()
    print(f"Echo: {response}")
    
    ws.close()
    print("Connection closed")
