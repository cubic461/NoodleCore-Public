// SSH Module — Real PTY-based SSH via system ssh binary
// Uses nc_ssh_connect/send/recv/close from nc_runtime_min.c
// These use forkpty() to spawn ssh and provide an interactive shell.
// Same pattern as paramiko's invoke_shell: connect → send commands → recv output → close

// Connection state (module-global, single connection at a time)
let _ssh_fd: int64 = 0
let _ssh_connected: int64 = 0

// ssh_connect(hostname, port, username, password) → 1 on success, 0 on failure
// Internally calls nc_ssh_connect which spawns: ssh -p port user@host
pub fn ssh_connect(hostname: *int8, port: int64, username: *int8, password: *int8): int64 {
    let fd: int64 = nc_ssh_connect(hostname as int64, port, username as int64, password as int64)
    if fd <= 0 {
        _ssh_connected = 0
        return 0
    }
    _ssh_fd = fd
    _ssh_connected = 1
    return 1
}

// ssh_open_shell() → 1 (shell is always open in PTY mode)
pub fn ssh_open_shell(): int64 {
    if _ssh_connected == 0 {
        return 0
    }
    // Shell is already open via forkpty — just send terminal length 0
    nc_ssh_send(_ssh_fd, "terminal length 0" as int64)
    // Wait for output
    let buf: int64 = nc_alloc(8192)
    nc_ssh_recv(_ssh_fd, buf, 8192)
    nc_free(buf)
    return 1
}

// ssh_send(data) → 1 on success
pub fn ssh_send(data: *int8): int64 {
    if _ssh_connected == 0 {
        return 0
    }
    let result: int64 = nc_ssh_send(_ssh_fd, data as int64)
    if result < 0 {
        return 0
    }
    return 1
}

// ssh_recv() → 1 if data received (data in buffer), 0 if no data
// Caller should provide a buffer. This is a simplified interface.
pub fn ssh_recv(): int64 {
    if _ssh_connected == 0 {
        return 0
    }
    // Just check if data is available
    return nc_ssh_is_connected(_ssh_fd)
}

// Internal: receive full output into a buffer, returns buffer pointer
fn _ssh_recv_full(timeout_calls: int64): *int8 {
    let bufsize: int64 = 65536
    let buf: int64 = nc_alloc(bufsize)
    if buf == 0 {
        return 0 as *int8
    }
    let total: int64 = 0
    let i: int64 = 0
    while i < timeout_calls {
        let n: int64 = nc_ssh_recv(_ssh_fd, buf + total, bufsize - total - 1)
        if n > 0 {
            total = total + n
        }
        if total >= bufsize - 1 {
            break
        }
        i = i + 1
    }
    // Null-terminate
    __nc_str_set_char(buf as *int8, total, 0)
    return buf as *int8
}

// ssh_get_output() → *int8 with combined command output
// Reads all available data from the SSH shell
pub fn ssh_get_output(): *int8 {
    if _ssh_connected == 0 {
        return 0 as *int8
    }
    return _ssh_recv_full(10)
}

// ssh_close() → void
pub fn ssh_close(): void {
    if _ssh_connected == 1 {
        nc_ssh_close(_ssh_fd)
    }
    _ssh_connected = 0
    _ssh_fd = 0
}
