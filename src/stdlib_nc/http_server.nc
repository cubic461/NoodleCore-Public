// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// NC stdlib: http_server.nc — Pure NC HTTP server
// Gebruikt C runtime TCP functions (__builtin_tcp_*)
// NC doet alle HTTP protocol handling in pure NC.

include "strutils.nc"

// ============================================
// NC HTTP Server — TCP wrappers
// ============================================
// NC wrapper functions for C runtime TCP functions.
// We use nc_tcp_*_impl names because clang treats __builtin_* as builtins.

fn nc_tcp_listen(port: int64): int64 {
    return nc_tcp_listen_impl(port)
}

fn nc_tcp_accept(server_fd: int64): int64 {
    return nc_tcp_accept_impl(server_fd)
}

fn nc_tcp_recv(fd: int64, bufsize: int64): int64 {
    return nc_tcp_recv_impl(fd, bufsize)
}

fn nc_tcp_send(fd: int64, data: *int8): int64 {
    return nc_tcp_send_impl(fd, data)
}

fn nc_tcp_close(fd: int64): void {
    nc_tcp_close_impl(fd)
}

fn nc_http_extract_path(request: *int8): *int8 {
    return nc_http_extract_path_impl(request) as *int8
}

// HTTP response builder: bouwt een HTTP response string
// status: 200, 404, 500, etc.
// content_type: "text/plain", "text/html", "application/json", etc.
// body: response body string
// Schrijft naar buf, retourneert totale lengte.
fn http_build_response(status: int64, content_type: *int8, body: *int8, buf: *int8): int64 {
    let pos: int64 = 0

    // Status line: "HTTP/1.1 200 OK\r\n"
    let status_line: *int8 = "HTTP/1.1 "
    pos = pos + str_copy_to(buf + pos, status_line)

    // Status code as string
    let code_buf: *int8 = alloc(16) as *int8
    let code_len: int64 = int_to_str(status, code_buf)
    str_copy_to_offset(buf, code_buf, pos, code_len)
    pos = pos + code_len

    // Status text
    let status_text: *int8 = " OK"
    buf[pos] = 32  // space
    pos = pos + 1
    if status == 200 {
        pos = pos + str_copy_to(buf + pos, "OK")
    } else {
        if status == 404 {
            pos = pos + str_copy_to(buf + pos, "Not Found")
        } else {
            if status == 500 {
                pos = pos + str_copy_to(buf + pos, "Internal Server Error")
            } else {
                pos = pos + str_copy_to(buf + pos, "OK")
            }
        }
    }
    buf[pos] = 13   // \r
    buf[pos + 1] = 10  // \n
    pos = pos + 2

    // Content-Type header
    pos = pos + str_copy_to(buf + pos, "Content-Type: ")
    pos = pos + str_copy_to(buf + pos, content_type)
    buf[pos] = 13
    buf[pos + 1] = 10
    pos = pos + 2

    // Content-Length header
    let body_len: int64 = str_len(body)
    pos = pos + str_copy_to(buf + pos, "Content-Length: ")
    let len_buf: *int8 = alloc(16) as *int8
    let len_str_len: int64 = int_to_str(body_len, len_buf)
    str_copy_to_offset(buf, len_buf, pos, len_str_len)
    pos = pos + len_str_len
    buf[pos] = 13
    buf[pos + 1] = 10
    pos = pos + 2

    // End headers
    buf[pos] = 13
    buf[pos + 1] = 10
    pos = pos + 2

    // Body
    str_copy_to_offset(buf, body, pos, body_len)
    pos = pos + body_len

    buf[pos] = 0  // null terminate
    return pos
}

// Helper: copy string src to dst, return length copied
fn str_copy_to(dst: *int8, src: *int8): int64 {
    let i: int64 = 0
    loop {
        let c: int64 = src[i]
        if c == 0 { break }
        dst[i] = c
        i = i + 1
    }
    return i
}

// Helper: copy n bytes from src to dst at offset
fn str_copy_to_offset(dst: *int8, src: *int8, offset: int64, n: int64): void {
    let i: int64 = 0
    loop {
        if i >= n { break }
        dst[offset + i] = src[i]
        i = i + 1
    }
}

// Start HTTP server on port, call handler for each request.
// handler is a function pointer: fn(path: *int8) -> *int8 (returns response body)
// Since NC doesn't have function pointers yet, we use a simple approach:
// The server reads the path, builds a response, and sends it.
// Users can customize the response by editing this function.

fn http_serve(port: int64): void {
    print_str("NC HTTP Server starting on port ")
    print(port)
    print_nl()

    // Create listening socket via NC wrapper
    let server_fd: int64 = nc_tcp_listen(port)
    if server_fd < 0 {
        print_str("ERROR: could not bind to port ")
        print(port)
        print_nl()
        return
    }

    print_str("Listening...")
    print_nl()

    // Main accept loop
    loop {
        // Accept connection
        let client_fd: int64 = nc_tcp_accept(server_fd)
        if client_fd < 0 {
            // Timeout or error — keep looping
            continue
        }

        // Read request
        let request: int64 = nc_tcp_recv(client_fd, 4096)
        if request == 0 {
            nc_tcp_close(client_fd)
            continue
        }

        // Extract path
        let path_str: *int8 = nc_http_extract_path(request as *int8)

        print_str("Request: ")
        print_str(path_str)
        print_nl()

        // Build response based on path
        let body: *int8 = alloc(1024) as *int8
        let status: int64 = 200

        // Route: /
        if str_equals(path_str, "/") {
            str_copy(body, "NC HTTP Server: Hello from NoodleCore!")
        } else {
            if str_equals(path_str, "/status") {
                str_copy(body, "{\"status\":\"ok\",\"server\":\"noodlecore\"}")
            } else {
                if str_equals(path_str, "/health") {
                    str_copy(body, "healthy")
                } else {
                    // 404
                    str_copy(body, "404 Not Found")
                    status = 404
                }
            }
        }

        // Determine content type
        let ct: *int8 = "text/plain"
        if str_equals(path_str, "/status") {
            ct = "application/json"
        }

        // Build HTTP response
        let response: *int8 = alloc(8192) as *int8
        let resp_len: int64 = http_build_response(status, ct, body, response)

        // Send response
        nc_tcp_send(client_fd, response)

        // Close connection
        nc_tcp_close(client_fd)
    }
}
