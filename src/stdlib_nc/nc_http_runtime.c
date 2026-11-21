// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* nc_http_runtime.c — Runtime support for NC HTTP server
 *
 * NC does high-level orchestration (socket lifecycle, accept loop).
 * C handles byte-level work (recv loop, response building, string copy).
 *
 * This is the NC philosophy: high-level flow in NC, low-level bytes in C.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

/* ========================================
 * SOCKET SYSCALLS
 * ======================================== */

int64_t nc_socket(int64_t domain, int64_t sock_type, int64_t protocol) {
    return (int64_t)socket((int)domain, (int)sock_type, (int)protocol);
}

int64_t nc_bind_port(int64_t fd, int64_t port) {
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = 0; /* INADDR_ANY */
    int reuse = 1;
    setsockopt((int)fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
    return (int64_t)bind((int)fd, (const struct sockaddr*)&addr, sizeof(addr));
}

int64_t nc_listen(int64_t fd, int64_t backlog) {
    return (int64_t)listen((int)fd, (int)backlog);
}

int64_t nc_accept(int64_t fd) {
    struct sockaddr_in addr;
    socklen_t len = sizeof(addr);
    return (int64_t)accept((int)fd, (struct sockaddr*)&addr, &len);
}

int64_t nc_close(int64_t fd) {
    return (int64_t)close((int)fd);
}

/* ========================================
 * BYTE-LEVEL OPERATIONS (called from NC)
 * ======================================== */

/* Read HTTP request into buffer. Returns malloc'd buffer (null-terminated). */
int8_t* nc_recv_request(int64_t fd) {
    char* buffer = (char*)calloc(1, 8192);
    if (!buffer) return NULL;

    int total = 0;
    int max = 8191;

    while (total < max) {
        int n = recv((int)fd, buffer + total, max - total, 0);
        if (n <= 0) break;
        total += n;
        buffer[total] = '\0';

        /* Check for end of HTTP headers (\r\n\r\n) */
        if (total >= 4 &&
            buffer[total-4] == '\r' && buffer[total-3] == '\n' &&
            buffer[total-2] == '\r' && buffer[total-1] == '\n') {
            break;
        }
    }
    buffer[total] = '\0';
    return (int8_t*)buffer;
}

/* Build and send HTTP response. */
void nc_send_response(int64_t fd, int64_t status, int8_t* content_type, int8_t* body) {
    char* ct = (char*)content_type;
    char* b = (char*)body;
    if (!ct) ct = "text/plain";
    if (!b) b = "";

    int body_len = (int)strlen(b);

    /* Build response in stack buffer (most responses are small) */
    char response[8192];
    int pos = 0;

    /* Status line */
    pos += snprintf(response + pos, sizeof(response) - pos,
                    "HTTP/1.1 %lld OK\r\n", (long long)status);

    /* Headers */
    pos += snprintf(response + pos, sizeof(response) - pos,
                    "Content-Type: %s\r\n", ct);
    pos += snprintf(response + pos, sizeof(response) - pos,
                    "Content-Length: %d\r\n", body_len);
    pos += snprintf(response + pos, sizeof(response) - pos, "\r\n");

    /* Body */
    if (body_len > 0 && pos + body_len < (int)sizeof(response)) {
        memcpy(response + pos, b, body_len);
        pos += body_len;
    }

    send((int)fd, response, pos, 0);
}

/* Simple response helper: send 200 OK with body */
void nc_send_simple(int64_t fd, int8_t* body) {
    nc_send_response(fd, 200, (int8_t*)"text/plain", body);
}

/* int_to_str — NC utility (stripped by compiler, provided here) */
int64_t int_to_str(int64_t n) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%lld", (long long)n);
    char* result = (char*)malloc(strlen(buf) + 1);
    strcpy(result, buf);
    return (int64_t)(uintptr_t)result;
}
