// Noodle Standard Library - Socket Module
// Network socket operations using FFI
// Copyright (c) 2026 Michael van Erp

use "ffi.nc"
use "types.nc"

// ============================================
// CONSTANTS
// ============================================

// Address families
let AF_UNSPEC: int64 = 0
let AF_INET: int64 = 2       // IPv4
let AF_INET6: int64 = 10     // IPv6
let AF_UNIX: int64 = 1       // Unix domain socket

// Socket types
let SOCK_STREAM: int64 = 1   // TCP
let SOCK_DGRAM: int64 = 2    // UDP
let SOCK_RAW: int64 = 3      // Raw socket
let SOCK_SEQPACKET: int64 = 5

// Protocol numbers
let IPPROTO_IP: int64 = 0
let IPPROTO_TCP: int64 = 6
let IPPROTO_UDP: int64 = 17
let IPPROTO_IPV6: int64 = 41
let IPPROTO_ICMP: int64 = 1
let IPPROTO_ICMPV6: int64 = 58

// Socket options (SOL_SOCKET level)
let SOL_SOCKET: int64 = 1
let SO_DEBUG: int64 = 1
let SO_REUSEADDR: int64 = 2
let SO_TYPE: int64 = 3
let SO_ERROR: int64 = 4
let SO_DONTROUTE: int64 = 5
let SO_BROADCAST: int64 = 6
let SO_SNDBUF: int64 = 7
let SO_RCVBUF: int64 = 8
let SO_KEEPALIVE: int64 = 9
let SO_OOBINLINE: int64 = 10
let SO_LINGER: int64 = 13
let SO_REUSEPORT: int64 = 15
let SO_RCVTIMEO: int64 = 20
let SO_SNDTIMEO: int64 = 21

// TCP options
let TCP_NODELAY: int64 = 1
let TCP_KEEPIDLE: int64 = 4
let TCP_KEEPINTVL: int64 = 5
let TCP_KEEPCNT: int64 = 6

// Shutdown modes
let SHUT_RD: int64 = 0
let SHUT_WR: int64 = 1
let SHUT_RDWR: int64 = 2

// Default timeouts
let DEFAULT_TIMEOUT_MS: int64 = 30000
let NO_TIMEOUT: int64 = 0

// Buffer sizes
let DEFAULT_BUFFER_SIZE: int64 = 8192
let MAX_BUFFER_SIZE: int64 = 65536

// ============================================
// EXTERN DECLARATIONS (FFI)
// ============================================

// Socket creation and management
extern fn sys_socket(family: int64, socktype: int64, protocol: int64): int64
extern fn sys_bind(fd: int64, addr: *int8, port: int64): int64
extern fn sys_listen(fd: int64, backlog: int64): int64
extern fn sys_accept(fd: int64, addr_out: *int8, port_out: *int64): int64
extern fn sys_connect(fd: int64, addr: *int8, port: int64): int64
extern fn sys_close(fd: int64): int64
extern fn sys_shutdown(fd: int64, how: int64): int64

// Data transfer
extern fn sys_send(fd: int64, data: *int8, len: int64): int64
extern fn sys_recv(fd: int64, buf: *int8, len: int64): int64
extern fn sys_sendto(fd: int64, data: *int8, len: int64, addr: *int8, port: int64): int64
extern fn sys_recvfrom(fd: int64, buf: *int8, len: int64, addr_out: *int8, port_out: *int64): int64

// Socket options
extern fn sys_setsockopt_int(fd: int64, level: int64, optname: int64, value: int64): int64
extern fn sys_getsockopt_int(fd: int64, level: int64, optname: int64): int64
extern fn sys_setsockopt_timeval(fd: int64, level: int64, optname: int64, timeout_ms: int64): int64
extern fn sys_set_blocking(fd: int64, blocking: int64): int64

// DNS and address utilities
extern fn sys_getaddrinfo(host: *int8, port: int64, hints: *void, result_out: *void): int64
extern fn sys_getnameinfo(addr: *int8, port: int64, host_out: *int8, service_out: *int8): int64
extern fn sys_gethostbyname(name: *int8, addrs_out: *int8): int64
extern fn sys_gethostbyaddr(addr: *int8, addrs_out: *int8): int64
extern fn sys_inet_pton(family: int64, src: *int8, dst: *void): int64
extern fn sys_inet_ntop(family: int64, src: *void, dst: *int8): int64
extern fn sys_gethostname(name_out: *int8): int64

// Select/poll
extern fn sys_select_read(fd: int64, timeout_ms: int64): int64
extern fn sys_select_write(fd: int64, timeout_ms: int64): int64
extern fn sys_select_error(fd: int64, timeout_ms: int64): int64

// ============================================
// DATA STRUCTURES
// ============================================

// Socket handle
type SocketHandle = struct {
    fd: int64,
    family: int64,
    socktype: int64,
    proto: int64,
    is_connected: bool,
    is_bound: bool,
    is_listening: bool,
    is_blocking: bool,
    timeout_ms: int64,
    remote_addr: *int8,
    remote_port: int64,
    local_addr: *int8,
    local_port: int64,
    last_error: *int8
}

// Address info
type AddrInfo = struct {
    family: int64,
    socktype: int64,
    proto: int64,
    canonname: *int8,
    addr: *int8,
    port: int64
}

// Host entry
type HostEntry = struct {
    name: *int8,
    aliases: **int8,
    addresses: **int8,
    family: int64
}

// ============================================
// SOCKET CREATION
// ============================================

// Create a new socket
fn socket(family: int64, socktype: int64, proto: int64): SocketHandle {
    let handle: SocketHandle
    handle.family = family
    handle.socktype = socktype
    handle.proto = proto
    handle.is_connected = false
    handle.is_bound = false
    handle.is_listening = false
    handle.is_blocking = true
    handle.timeout_ms = DEFAULT_TIMEOUT_MS
    handle.remote_addr = null
    handle.remote_port = 0
    handle.local_addr = null
    handle.local_port = 0
    handle.last_error = null
    
    // Create socket via FFI
    handle.fd = sys_socket(family, socktype, proto)
    
    if handle.fd < 0 {
        handle.last_error = "Failed to create socket"
    }
    
    return handle
}

// Create TCP socket (IPv4)
fn socket_tcp(): SocketHandle {
    return socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
}

// Create TCP socket (IPv6)
fn socket_tcp6(): SocketHandle {
    return socket(AF_INET6, SOCK_STREAM, IPPROTO_TCP)
}

// Create UDP socket (IPv4)
fn socket_udp(): SocketHandle {
    return socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
}

// Create UDP socket (IPv6)
fn socket_udp6(): SocketHandle {
    return socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
}

// ============================================
// SOCKET OPTIONS
// ============================================

// Set socket option (integer)
fn setsockopt_int(handle: *SocketHandle, level: int64, optname: int64, value: int64): bool {
    if handle.fd < 0 {
        return false
    }
    return sys_setsockopt_int(handle.fd, level, optname, value) == 0
}

// Get socket option (integer)
fn getsockopt_int(handle: *SocketHandle, level: int64, optname: int64): int64 {
    if handle.fd < 0 {
        return -1
    }
    return sys_getsockopt_int(handle.fd, level, optname)
}

// Set reuse address option
fn set_reuseaddr(handle: *SocketHandle, value: bool): bool {
    return setsockopt_int(handle, SOL_SOCKET, SO_REUSEADDR, value ? 1 : 0)
}

// Set broadcast option
fn set_broadcast(handle: *SocketHandle, value: bool): bool {
    return setsockopt_int(handle, SOL_SOCKET, SO_BROADCAST, value ? 1 : 0)
}

// Set keepalive option
fn set_keepalive(handle: *SocketHandle, value: bool): bool {
    return setsockopt_int(handle, SOL_SOCKET, SO_KEEPALIVE, value ? 1 : 0)
}

// Set TCP no delay
fn set_tcp_nodelay(handle: *SocketHandle, value: bool): bool {
    return setsockopt_int(handle, IPPROTO_TCP, TCP_NODELAY, value ? 1 : 0)
}

// Set receive buffer size
fn set_recvbuf(handle: *SocketHandle, size: int64): bool {
    return setsockopt_int(handle, SOL_SOCKET, SO_RCVBUF, size)
}

// Set send buffer size
fn set_sndbuf(handle: *SocketHandle, size: int64): bool {
    return setsockopt_int(handle, SOL_SOCKET, SO_SNDBUF, size)
}

// Set receive timeout (milliseconds)
fn set_rcvtimeo(handle: *SocketHandle, timeout_ms: int64): bool {
    return sys_setsockopt_timeval(handle.fd, SOL_SOCKET, SO_RCVTIMEO, timeout_ms) == 0
}

// Set send timeout (milliseconds)
fn set_sndtimeo(handle: *SocketHandle, timeout_ms: int64): bool {
    return sys_setsockopt_timeval(handle.fd, SOL_SOCKET, SO_SNDTIMEO, timeout_ms) == 0
}

// Set blocking mode
fn set_blocking(handle: *SocketHandle, blocking: bool): bool {
    handle.is_blocking = blocking
    return sys_set_blocking(handle.fd, blocking ? 1 : 0) == 0
}

// Set timeout (affects both send and receive)
pub fn set_timeout(handle: *SocketHandle, timeout_ms: int64): void {
    handle.timeout_ms = timeout_ms
    set_rcvtimeo(handle, timeout_ms)
    set_sndtimeo(handle, timeout_ms)
}

// ============================================
// BINDING AND LISTENING
// ============================================

// Bind socket to address and port
pub fn bind(handle: *SocketHandle, address: *int8, port: int64): bool {
    if handle.fd < 0 {
        handle.last_error = "Invalid socket"
        return false
    }
    
    let result: int64 = sys_bind(handle.fd, address, port)
    
    if result == 0 {
        handle.is_bound = true
        handle.local_addr = address
        handle.local_port = port
        return true
    }
    
    handle.last_error = "Failed to bind socket"
    return false
}

// Bind to all interfaces (0.0.0.0)
fn bind_any(handle: *SocketHandle, port: int64): bool {
    return bind(handle, "0.0.0.0", port)
}

// Bind to localhost only
fn bind_localhost(handle: *SocketHandle, port: int64): bool {
    return bind(handle, "127.0.0.1", port)
}

// Listen for connections
fn listen(handle: *SocketHandle, backlog: int64): bool {
    if handle.fd < 0 || !handle.is_bound {
        handle.last_error = "Socket not bound"
        return false
    }
    
    let result: int64 = sys_listen(handle.fd, backlog)
    
    if result == 0 {
        handle.is_listening = true
        return true
    }
    
    handle.last_error = "Failed to listen on socket"
    return false
}

// Listen with default backlog
fn listen_default(handle: *SocketHandle): bool {
    return listen(handle, 128)
}

// ============================================
// CONNECTIONS
// ============================================

// Connect to remote address
pub fn connect(handle: *SocketHandle, address: *int8, port: int64): bool {
    if handle.fd < 0 {
        handle.last_error = "Invalid socket"
        return false
    }
    
    let result: int64 = sys_connect(handle.fd, address, port)
    
    if result == 0 {
        handle.is_connected = true
        handle.remote_addr = address
        handle.remote_port = port
        return true
    }
    
    handle.last_error = "Failed to connect"
    return false
}

// Connect with timeout
fn connect_timeout(handle: *SocketHandle, address: *int8, port: int64, timeout_ms: int64): bool {
    let old_timeout: int64 = handle.timeout_ms
    handle.timeout_ms = timeout_ms
    let result: bool = connect(handle, address, port)
    handle.timeout_ms = old_timeout
    return result
}

// Accept incoming connection
pub fn accept(handle: *SocketHandle): SocketHandle {
    let client: SocketHandle
    client.family = handle.family
    client.socktype = handle.socktype
    client.proto = handle.proto
    client.is_blocking = handle.is_blocking
    client.timeout_ms = handle.timeout_ms
    
    if handle.fd < 0 || !handle.is_listening {
        client.fd = -1
        client.last_error = "Socket not listening"
        return client
    }
    
    // Allocate buffers for address info
    let addr_buf: *int8 = alloc(64) as *int8
    let port_buf: *int64 = alloc(8) as *int64
    
    // Accept connection via FFI
    client.fd = sys_accept(handle.fd, addr_buf, port_buf)
    
    if client.fd < 0 {
        client.last_error = "Failed to accept connection"
        free(addr_buf as *void)
        free(port_buf as *void)
        return client
    }
    
    client.is_connected = true
    client.remote_addr = addr_buf
    client.remote_port = port_buf[0]
    
    free(port_buf as *void)
    
    return client
}

// ============================================
// DATA TRANSFER
// ============================================

// Send data
pub fn send(handle: *SocketHandle, data: *int8, len: int64): int64 {
    if handle.fd < 0 || !handle.is_connected {
        return -1
    }
    
    return sys_send(handle.fd, data, len)
}

// Send all data (loop until all sent)
fn sendall(handle: *SocketHandle, data: *int8, len: int64): bool {
    let total_sent: int64 = 0
    
    while total_sent < len {
        let remaining_ptr: *int8 = (data as int64 + total_sent) as *int8
        let remaining_len: int64 = len - total_sent
        
        let sent: int64 = send(handle, remaining_ptr, remaining_len)
        
        if sent < 0 {
            handle.last_error = "Send failed"
            return false
        }
        
        total_sent = total_sent + sent
    }
    
    return true
}

// Send to specific address (for UDP)
fn sendto(handle: *SocketHandle, data: *int8, len: int64, address: *int8, port: int64): int64 {
    if handle.fd < 0 {
        return -1
    }
    
    return sys_sendto(handle.fd, data, len, address, port)
}

// Receive data
pub fn recv(handle: *SocketHandle, buf: *int8, bufsize: int64): int64 {
    if handle.fd < 0 {
        return -1
    }
    
    return sys_recv(handle.fd, buf, bufsize)
}

// Receive exactly N bytes
fn recv_exact(handle: *SocketHandle, buf: *int8, n: int64): int64 {
    let total_read: int64 = 0
    
    while total_read < n {
        let offset: int64 = buf as int64 + total_read
        let remaining: int64 = n - total_read
        
        let bytes_read: int64 = recv(handle, offset as *int8, remaining)
        
        if bytes_read <= 0 {
            break  // Connection closed or error
        }
        
        total_read = total_read + bytes_read
    }
    
    return total_read
}

// Receive from (for UDP)
fn recvfrom(handle: *SocketHandle, buf: *int8, bufsize: int64, addr_out: *int8, port_out: *int64): int64 {
    if handle.fd < 0 {
        return -1
    }
    
    return sys_recvfrom(handle.fd, buf, bufsize, addr_out, port_out)
}

// ============================================
// SOCKET MANAGEMENT
// ============================================

// Shutdown socket
pub fn shutdown(handle: *SocketHandle, how: int64): bool {
    if handle.fd < 0 {
        return false
    }
    
    return sys_shutdown(handle.fd, how) == 0
}

// Shutdown read side
fn shutdown_read(handle: *SocketHandle): bool {
    return shutdown(handle, SHUT_RD)
}

// Shutdown write side
fn shutdown_write(handle: *SocketHandle): bool {
    return shutdown(handle, SHUT_WR)
}

// Shutdown both
fn shutdown_both(handle: *SocketHandle): bool {
    return shutdown(handle, SHUT_RDWR)
}

// Close socket
fn close(handle: *SocketHandle): bool {
    if handle.fd < 0 {
        return true
    }
    
    let result: int64 = sys_close(handle.fd)
    handle.fd = -1
    handle.is_connected = false
    handle.is_bound = false
    handle.is_listening = false
    
    return result == 0
}

// Get socket fileno
fn fileno(handle: *SocketHandle): int64 {
    return handle.fd
}

// ============================================
// ADDRESS UTILITIES
// ============================================

// Get host by name
fn gethostbyname(hostname: *int8): HostEntry {
    let entry: HostEntry
    entry.name = hostname
    entry.family = AF_INET
    
    let addrs_buf: *int8 = alloc(256) as *int8
    let result: int64 = sys_gethostbyname(hostname, addrs_buf)
    
    if result < 0 {
        entry.addresses = null
        free(addrs_buf as *void)
        return entry
    }
    
    entry.addresses = addrs_buf as **int8
    return entry
}

// Get host by address
fn gethostbyaddr(addr: *int8): HostEntry {
    let entry: HostEntry
    
    let name_buf: *int8 = alloc(256) as *int8
    let result: int64 = sys_gethostbyaddr(addr, name_buf)
    
    if result < 0 {
        entry.name = null
        free(name_buf as *void)
        return entry
    }
    
    entry.name = name_buf
    return entry
}

// Get local hostname
fn gethostname(): *int8 {
    let name_buf: *int8 = alloc(256) as *int8
    sys_gethostname(name_buf)
    return name_buf
}

// Convert IP string to binary (IPv4)
fn inet_pton_ipv4(src: *int8, dst: *void): bool {
    return sys_inet_pton(AF_INET, src, dst) == 1
}

// Convert IP string to binary (IPv6)
fn inet_pton_ipv6(src: *int8, dst: *void): bool {
    return sys_inet_pton(AF_INET6, src, dst) == 1
}

// Convert binary to IP string (IPv4)
fn inet_ntop_ipv4(src: *void): *int8 {
    let dst: *int8 = alloc(64) as *int8
    sys_inet_ntop(AF_INET, src, dst)
    return dst
}

// Convert binary to IP string (IPv6)
fn inet_ntop_ipv6(src: *void): *int8 {
    let dst: *int8 = alloc(64) as *int8
    sys_inet_ntop(AF_INET6, src, dst)
    return dst
}

// ============================================
// SOCKET STATE QUERIES
// ============================================

// Check if socket is connected
fn is_connected(handle: *SocketHandle): bool {
    return handle.is_connected
}

// Check if socket is bound
fn is_bound(handle: *SocketHandle): bool {
    return handle.is_bound
}

// Check if socket is listening
fn is_listening(handle: *SocketHandle): bool {
    return handle.is_listening
}

// Get last error
fn get_last_error(handle: *SocketHandle): *int8 {
    return handle.last_error
}

// ============================================
// SELECT/POLL HELPERS
// ============================================

// Check if socket is readable (has data)
fn select_read(handle: *SocketHandle, timeout_ms: int64): bool {
    if handle.fd < 0 {
        return false
    }
    return sys_select_read(handle.fd, timeout_ms) > 0
}

// Check if socket is writable
fn select_write(handle: *SocketHandle, timeout_ms: int64): bool {
    if handle.fd < 0 {
        return false
    }
    return sys_select_write(handle.fd, timeout_ms) > 0
}

// Check if socket has error
fn select_error(handle: *SocketHandle, timeout_ms: int64): bool {
    if handle.fd < 0 {
        return true
    }
    return sys_select_error(handle.fd, timeout_ms) > 0
}

// ============================================
// CONVENIENCE CLIENT FUNCTIONS
// ============================================

// Create TCP connection and return socket
fn create_connection(host: *int8, port: int64, timeout_ms: int64): SocketHandle {
    let handle: SocketHandle = socket_tcp()
    handle.timeout_ms = timeout_ms
    
    if connect(handle, host, port) {
        return handle
    }
    
    close(handle)
    handle.fd = -1
    return handle
}

// Create TCP connection with default timeout
fn create_connection_default(host: *int8, port: int64): SocketHandle {
    return create_connection(host, port, DEFAULT_TIMEOUT_MS)
}

// ============================================
// CONVENIENCE SERVER FUNCTIONS
// ============================================

// Create TCP server socket
fn create_server(host: *int8, port: int64, backlog: int64): SocketHandle {
    let handle: SocketHandle = socket_tcp()
    
    if handle.fd < 0 {
        return handle
    }
    
    set_reuseaddr(handle, true)
    
    if !bind(handle, host, port) {
        close(handle)
        handle.fd = -1
        return handle
    }
    
    if !listen(handle, backlog) {
        close(handle)
        handle.fd = -1
        return handle
    }
    
    return handle
}

// Create TCP server on all interfaces
fn create_server_any(port: int64, backlog: int64): SocketHandle {
    return create_server("0.0.0.0", port, backlog)
}

// Create TCP server on localhost
fn create_server_localhost(port: int64, backlog: int64): SocketHandle {
    return create_server("127.0.0.1", port, backlog)
}
