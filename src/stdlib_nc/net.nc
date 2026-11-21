// Noodle Standard Library - Network Module
// Network operations (HTTP client, TCP/UDP, utilities)
// Copyright (c) 2026 Michael van Erp

// HTTP Client Operations

// Perform HTTP GET request
// Returns response body as string
fn http_get(url: str): str
    // Built-in fn - implemented in runtime
    return __builtin_http_get(url)

// Perform HTTP GET request with custom headers
fn http_get_with_headers(url: str, headers: [str]): str
    // Built-in fn - implemented in runtime
    return __builtin_http_get_with_headers(url, headers)

// Perform HTTP POST request
fn http_post(url: str, body: str): str
    // Built-in fn - implemented in runtime
    return __builtin_http_post(url, body)

// Perform HTTP POST request with custom headers
fn http_post_with_headers(url: str, body: str, headers: [str]): str
    // Built-in fn - implemented in runtime
    return __builtin_http_post_with_headers(url, body, headers)

// Perform HTTP PUT request
fn http_put(url: str, body: str): str
    // Built-in fn - implemented in runtime
    return __builtin_http_put(url, body)

// Perform HTTP DELETE request
fn http_delete(url: str): str
    // Built-in fn - implemented in runtime
    return __builtin_http_delete(url)

// Perform HTTP HEAD request
fn http_head(url: str): str
    // Built-in fn - implemented in runtime
    return __builtin_http_head(url)

// HTTP Response Operations

// Get HTTP response status code
fn http_status_code(response: str): int
    // Built-in fn - implemented in runtime
    return __builtin_http_status_code(response)

// Get HTTP response headers
fn http_response_headers(response: str): [str]
    // Built-in fn - implemented in runtime
    return __builtin_http_response_headers(response)

// Get HTTP response body
fn http_response_body(response: str): str
    // Built-in fn - implemented in runtime
    return __builtin_http_response_body(response)

// Check if HTTP request was successful (2xx status)
fn http_is_success(status_code: int): bool
    return status_code >= 200 && status_code < 300

// Check if HTTP request resulted in client error (4xx)
fn http_is_client_error(status_code: int): bool
    return status_code >= 400 && status_code < 500

// Check if HTTP request resulted in server error (5xx)
fn http_is_server_error(status_code: int): bool
    return status_code >= 500 && status_code < 600

// URL Operations

// URL encode a string
fn url_encode(s: str): str
    // Built-in fn - implemented in runtime
    return __builtin_url_encode(s)

// URL decode a string
fn url_decode(s: str): str
    // Built-in fn - implemented in runtime
    return __builtin_url_decode(s)

// Build query string from key-value pairs
fn build_query_string(params: [str]): str
    let result: str = ""
    let length: int = __builtin_array_length(params)
    let i: int = 0

    while (i < length):
        if (i > 0):
            result = result + "&"
        result = result + __builtin_array_get_str(params, i)
        i = i + 1

    return result

// Parse query string to array of key=value pairs
fn parse_query_string(query: str): [str]
    // Built-in fn - implemented in runtime
    return __builtin_split(query, "&")

// Get protocol from URL (http, https, etc.)
fn url_get_protocol(url: str): str
    // Built-in fn - implemented in runtime
    return __builtin_url_get_protocol(url)

// Get host from URL
fn url_get_host(url: str): str
    // Built-in fn - implemented in runtime
    return __builtin_url_get_host(url)

// Get port from URL (returns -1 if not specified)
fn url_get_port(url: str): int
    // Built-in fn - implemented in runtime
    return __builtin_url_get_port(url)

// Get path from URL
fn url_get_path(url: str): str
    // Built-in fn - implemented in runtime
    return __builtin_url_get_path(url)

// Get query string from URL
fn url_get_query(url: str): str
    // Built-in fn - implemented in runtime
    return __builtin_url_get_query(url)

// TCP Socket Operations

// Create a TCP client socket and connect to host:port
// Returns socket handle on success, -1 on failure
fn tcp_connect(host: str, port: int): int
    // Built-in fn - implemented in runtime
    return __builtin_tcp_connect(host, port)

// Create a TCP server socket bound to port
fn tcp_listen(port: int): int
    // Built-in fn - implemented in runtime
    return __builtin_tcp_listen(port)

// Accept incoming connection on server socket
fn tcp_accept(server_socket: int): int
    // Built-in fn - implemented in runtime
    return __builtin_tcp_accept(server_socket)

// Send data through TCP socket
fn tcp_send(socket: int, data: str): int
    // Built-in fn - implemented in runtime
    return __builtin_tcp_send(socket, data)

// Receive data from TCP socket
fn tcp_recv(socket: int, buffer_size: int): str
    // Built-in fn - implemented in runtime
    return __builtin_tcp_recv(socket, buffer_size)

// Close TCP socket
fn tcp_close(socket: int): void
    // Built-in fn - implemented in runtime
    __builtin_tcp_close(socket)

// Check if TCP socket is connected
fn tcp_is_connected(socket: int): bool
    // Built-in fn - implemented in runtime
    return __builtin_tcp_is_connected(socket)

// Set socket timeout in milliseconds
fn tcp_set_timeout(socket: int, timeout_ms: int): void
    // Built-in fn - implemented in runtime
    __builtin_tcp_set_timeout(socket, timeout_ms)

// UDP Socket Operations

// Create a UDP socket
fn udp_socket(): int
    // Built-in fn - implemented in runtime
    return __builtin_udp_socket()

// Bind UDP socket to port
fn udp_bind(socket: int, port: int): bool
    // Built-in fn - implemented in runtime
    return __builtin_udp_bind(socket, port)

// Send UDP packet to host:port
fn udp_send_to(socket: int, data: str, host: str, port: int): int
    // Built-in fn - implemented in runtime
    return __builtin_udp_send_to(socket, data, host, port)

// Receive UDP packet
fn udp_recv_from(socket: int, buffer_size: int): str
    // Built-in fn - implemented in runtime
    return __builtin_udp_recv_from(socket, buffer_size)

// Close UDP socket
fn udp_close(socket: int): void
    // Built-in fn - implemented in runtime
    __builtin_udp_close(socket)

// DNS Operations

// Resolve hostname to IP address
fn dns_resolve(hostname: str): str
    // Built-in fn - implemented in runtime
    return __builtin_dns_resolve(hostname)

// Reverse DNS lookup (IP to hostname)
fn dns_reverse(ip: str): str
    // Built-in fn - implemented in runtime
    return __builtin_dns_reverse(ip)

// Get local hostname
fn get_hostname(): str
    // Built-in fn - implemented in runtime
    return __builtin_get_hostname()

// Get local IP address
fn get_local_ip(): str
    // Built-in fn - implemented in runtime
    return __builtin_get_local_ip()

// IP Address Utilities

// Check if string is valid IPv4 address
fn is_valid_ipv4(ip: str): bool
    // Built-in fn - implemented in runtime
    return __builtin_is_valid_ipv4(ip)

// Check if string is valid IPv6 address
fn is_valid_ipv6(ip: str): bool
    // Built-in fn - implemented in runtime
    return __builtin_is_valid_ipv6(ip)

// Check if IP is localhost (127.0.0.1 or ::1)
fn is_localhost(ip: str): bool
    return ip == "127.0.0.1" || ip == "::1" || ip == "localhost"

// WebSocket Operations

// Connect to WebSocket server
fn ws_connect(url: str): int
    // Built-in fn - implemented in runtime
    return __builtin_ws_connect(url)

// Send WebSocket message
fn ws_send(socket: int, message: str): bool
    // Built-in fn - implemented in runtime
    return __builtin_ws_send(socket, message)

// Receive WebSocket message
fn ws_recv(socket: int): str
    // Built-in fn - implemented in runtime
    return __builtin_ws_recv(socket)

// Close WebSocket connection
fn ws_close(socket: int): void
    // Built-in fn - implemented in runtime
    __builtin_ws_close(socket)

// Check if WebSocket is connected
fn ws_is_connected(socket: int): bool
    // Built-in fn - implemented in runtime
    return __builtin_ws_is_connected(socket)

// Network Utility Operations

// Check if port is available
fn is_port_available(port: int): bool
    // Built-in fn - implemented in runtime
    return __builtin_is_port_available(port)

// Ping a host (returns latency in ms, -1 on failure)
fn ping(host: str): int
    // Built-in fn - implemented in runtime
    return __builtin_ping(host)

// Check if host is reachable
fn is_reachable(host: str, timeout_ms: int): bool
    // Built-in fn - implemented in runtime
    return __builtin_is_reachable(host, timeout_ms)

// Get HTTP status message for code
fn http_status_message(code: int): str
    if (code == 200) { return "OK" }
    if (code == 201) { return "Created" }
    if (code == 204) { return "No Content" }
    if (code == 301) { return "Moved Permanently" }
    if (code == 302) { return "Found" }
    if (code == 304) { return "Not Modified" }
    if (code == 400) { return "Bad Request" }
    if (code == 401) { return "Unauthorized" }
    if (code == 403) { return "Forbidden" }
    if (code == 404) { return "Not Found" }
    if (code == 405) { return "Method Not Allowed" }
    if (code == 408) { return "Request Timeout" }
    if (code == 409) { return "Conflict" }
    if (code == 410) { return "Gone" }
    if (code == 413) { return "Payload Too Large" }
    if (code == 414) { return "URI Too Long" }
    if (code == 418) { return "I'm a teapot" }
    if (code == 429) { return "Too Many Requests" }
    if (code == 500) { return "Internal Server Error" }
    if (code == 501) { return "Not Implemented" }
    if (code == 502) { return "Bad Gateway" }
    if (code == 503) { return "Service Unavailable" }
    if (code == 504) { return "Gateway Timeout" }
    return "Unknown"

// Download file from URL
fn download_file(url: str, destination: str): bool
    // Built-in fn - implemented in runtime
    return __builtin_download_file(url, destination)

// Upload file to URL via POST
fn upload_file(url: str, filepath: str): str
    // Built-in fn - implemented in runtime
    return __builtin_upload_file(url, filepath)
