// Noodle Standard Library - Network Utilities
// DNS resolution, port connectivity checks, hostname lookup
// Copyright (c) 2026 Michael van Erp
//
// Replaces: socket.gethostbyname, socket.gethostbyaddr, socket.getfqdn,
//           TCP port connectivity checks
//
// Uses NC's built-in socket FFI (sys_socket, sys_connect, sys_close,
// sys_gethostbyname already in ssh.nc runtime)

// ============================================
// EXTERN DECLARATIONS
// ============================================

extern fn sys_socket(family: int64, socktype: int64, protocol: int64): int64
extern fn sys_connect(fd: int64, addr: *int8, port: int64): int64
extern fn sys_close(fd: int64): int64
extern fn sys_gethostbyname(name: *int8, addrs_out: *int8): int64
extern fn nc_sleep_ms(ms: int64): void

// ============================================
// CONSTANTS
// ============================================

let NET_AF_INET: int64 = 2
let NET_SOCK_STREAM: int64 = 1
let NET_IPPROTO_TCP: int64 = 6

// ============================================
// DNS RESOLUTION
// ============================================

// Resolve hostname to IP address string
// Returns IP string or null on failure
fn net_resolve(hostname: *int8): *int8 {
    let addrs_buf: *int8 = alloc(256) as *int8
    let result: int64 = sys_gethostbyname(hostname, addrs_buf)
    if result < 0 {
        return 0 as *int8
    }
    return addrs_buf
}

// ============================================
// PORT CONNECTIVITY CHECK
// ============================================

// Check if a TCP port is open on host:port
// Returns 1 if open, 0 if closed/unreachable
fn net_port_open(host: *int8, port: int64): int64 {
    let addrs_buf: *int8 = alloc(256) as *int8
    let dns_result: int64 = sys_gethostbyname(host, addrs_buf)
    if dns_result < 0 {
        return 0
    }

    let fd: int64 = sys_socket(NET_AF_INET, NET_SOCK_STREAM, NET_IPPROTO_TCP)
    if fd < 0 {
        return 0
    }

    let connect_result: int64 = sys_connect(fd, addrs_buf, port)
    sys_close(fd)

    if connect_result < 0 {
        return 0
    }
    return 1
}

// ============================================
// SSH PORT CHECK (common network tooling pattern)
// ============================================

// Check if SSH port 22 is open
fn net_ssh_reachable(host: *int8): int64 {
    return net_port_open(host, 22)
}

// ============================================
// PING (TCP-based, not ICMP)
// ============================================

// TCP "ping": try connecting to a port with a timeout
// Returns latency in ms, or -1 on failure
fn net_tcp_ping(host: *int8, port: int64): int64 {
    let start_ms: int64 = nc_time_ms()

    let result: int64 = net_port_open(host, port)

    if result == 0 {
        return -1
    }

    let end_ms: int64 = nc_time_ms()
    return end_ms - start_ms
}
