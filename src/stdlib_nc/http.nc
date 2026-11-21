// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Noodle Standard Library - HTTP Client
// HTTP/HTTPS GET/POST for firewall scripts
// C runtime: nc_runtime_http.c (uses POSIX sockets + OpenSSL)

// HTTP GET — returns response body
extern fn nc_http_get(url: *int8, timeout_ms: int64): *int8

// HTTP GET — returns status code (200, 404, etc)
extern fn nc_http_get_status(url: *int8, timeout_ms: int64): int64

// HTTP GET — returns full response (headers + body)
extern fn nc_http_get_full(url: *int8, timeout_ms: int64): *int8

// HTTP POST — returns response body
extern fn nc_http_post(url: *int8, body: *int8, content_type: *int8, timeout_ms: int64): *int8

// URL-encode a string
extern fn nc_http_url_encode(str: *int8): *int8

// URL-decode a string
extern fn nc_http_url_decode(str: *int8): *int8
