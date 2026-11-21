// SSH Stub Module — Dummy implementations for GUI testing
// Provides stubs for ssh_connect, ssh_open_shell, ssh_send, ssh_recv, ssh_get_output, ssh_close
// In production, these would use libssh2. For GUI testing, returns success/failure.

let _ssh_connected: int64 = 0

fn ssh_connect(hostname: *int8, port: int64, username: *int8, password: *int8): int64 {
    // Stub: always succeed (return 1)
    _ssh_connected = 1
    return 1
}

fn ssh_open_shell(): int64 {
    // Stub: no-op
    return 1
}

fn ssh_send(data: *int8): int64 {
    // Stub: pretend we sent data
    return 1
}

fn ssh_recv(): int64 {
    // Stub: pretend we received output
    return 1
}

fn ssh_get_output(): *int8 {
    // Return dummy config output
    return "!\nhostname test-switch\ninterface GigabitEthernet0/1\n description uplink\n!\nend\n"
}

fn ssh_close(): void {
    _ssh_connected = 0
}
