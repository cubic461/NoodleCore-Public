// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* main_nc_http.c — Test harness for NC HTTP server (v3) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>

/* Forward declarations from NC-generated code */
extern int64_t http_server_create(int64_t port);
extern int64_t http_server_accept(int64_t server_fd);
extern int8_t* http_server_read_request(int64_t client_fd);
extern void http_server_send_response(int64_t client_fd, int64_t status, int8_t* content_type, int8_t* body);
extern void http_server_stop(int64_t server_fd);

extern int64_t nc_close(int64_t fd);

int main(void) {
    printf("=== NC HTTP Server Test (v3) ===\n\n");

    int64_t server_fd = http_server_create(9090);
    if (server_fd < 0) {
        printf("ERROR: Failed to create server\n");
        return 1;
    }
    printf("Server fd=%lld\n", (long long)server_fd);
    printf("Waiting for connection on :9090...\n");
    fflush(stdout);

    /* Accept one connection */
    int64_t client_fd = http_server_accept(server_fd);
    if (client_fd < 0) {
        printf("ERROR: accept() failed\n");
        http_server_stop(server_fd);
        return 1;
    }
    printf("Connection accepted (client fd=%lld)\n", (long long)client_fd);

    /* Read request */
    int8_t* request = http_server_read_request(client_fd);
    if (request) {
        printf("Request:\n%.500s\n\n", (char*)request);
        free(request);
    }

    /* Send response */
    char* body = "{\"status\":\"ok\",\"message\":\"Hello from NoodleCore!\"}";
    http_server_send_response(client_fd, 200, (int8_t*)"application/json", (int8_t*)body);
    printf("Response sent.\n");

    /* Cleanup */
    nc_close(client_fd);
    http_server_stop(server_fd);

    printf("\nTest complete.\n");
    return 0;
}

/* print() stub for NC runtime */
void print(int64_t val) {
    if (val != 0) {
        printf("%s", (char*)(uintptr_t)val);
    }
    fflush(stdout);
}
