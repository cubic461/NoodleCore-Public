// requests.nc - HTTP/Network Requests Module for NoodleCore
// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// requests-compatible API via C runtime (nc_runtime_min.c + nc_runtime_extra.c).
// Provides HTTP client functionality and SSH connections.
//
// SSH API (wraps nc_ssh_* runtime functions):
//   fd = requests_ssh_connect(host, port, user, pass)
//   requests_ssh_send(fd, "show run")
//   output = requests_ssh_recv(fd, 4096)
//   requests_ssh_close(fd)

// ========================================
// SSH FUNCTIONS
// ========================================

// Connect to SSH host. Returns master_fd (>0) on success, <0 on error.
extern fn requests_ssh_connect(hostname: int64, port: int64, username: int64, password: int64) -> int64

// Send data over SSH channel. Returns bytes written or error.
extern fn requests_ssh_send(fd: int64, data: int64) -> int64

// Receive data from SSH channel. Returns bytes read (0=no data, <0=error).
extern fn requests_ssh_recv(fd: int64, buf: int64, buf_size: int64) -> int64

// Close SSH connection. Returns 0 on success.
extern fn requests_ssh_close(fd: int64) -> int64

// Check if SSH connection is still alive. Returns 1 if connected.
extern fn requests_ssh_is_connected(fd: int64) -> int64

// ========================================
// SSH2 FUNCTIONS (libssh2)
// ========================================

// Initialize libssh2
extern fn requests_ssh2_init(flags: int64) -> int64

// Create SSH2 session
extern fn requests_ssh2_session_init() -> int64

// SSH2 session handshake
extern fn requests_ssh2_session_handshake(session: int64, socket: int64) -> int64

// SSH2 password authentication
extern fn requests_ssh2_userauth_password(session: int64, user: int64, pass: int64) -> int64

// Check if SSH2 authenticated
extern fn requests_ssh2_userauth_authenticated(session: int64) -> int64

// Open SSH2 channel
extern fn requests_ssh2_channel_open_session(session: int64) -> int64

// Write to SSH2 channel
extern fn requests_ssh2_channel_write(channel: int64, data: int64, len: int64) -> int64

// Read from SSH2 channel
extern fn requests_ssh2_channel_read(channel: int64, buf: int64, bufsize: int64) -> int64

// Close SSH2 channel
extern fn requests_ssh2_channel_close(channel: int64) -> int64

// Get last SSH2 error message
extern fn requests_ssh2_last_error(session: int64) -> int64

// ========================================
// HTTP SERVER FUNCTIONS (for NC HTTP runtime)
// ========================================

// Create a socket
extern fn requests_socket(domain: int64, sock_type: int64, protocol: int64) -> int64

// Bind to port
extern fn requests_bind_port(fd: int64, port: int64) -> int64

// Listen for connections
extern fn requests_listen(fd: int64, backlog: int64) -> int64

// Accept a connection
extern fn requests_accept(fd: int64) -> int64

// Receive HTTP request
extern fn requests_recv_request(fd: int64) -> int64

// Send HTTP response
extern fn requests_send_response(fd: int64, status: int64, content_type: int64, body: int64) -> void

// Send simple HTTP response (200 OK, text/plain)
extern fn requests_send_simple(fd: int64, body: int64) -> void

// Close socket
extern fn requests_close(fd: int64) -> int64

// ========================================
// NETWORK FUNCTIONS
// ========================================

// Test SSH backup connection (network inventory)
extern fn requests_backup_test_connection(host: int64, user: int64, pass: int64) -> int64

// Read commands from file (script execution)
extern fn requests_read_commands(path: int64) -> int64
