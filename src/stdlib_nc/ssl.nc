// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// SSL Module - OpenSSL FFI bindings for secure connections
// Part of the Noodle Standard Library

// External OpenSSL functions via FFI
extern fn SSL_CTX_new(method: *void) -> *void;
extern fn SSL_CTX_free(ctx: *void) -> void;
extern fn SSL_new(ctx: *void) -> *void;
extern fn SSL_free(ssl: *void) -> void;
extern fn SSL_set_fd(ssl: *void, fd: int64) -> int64;
extern fn SSL_connect(ssl: *void) -> int64;
extern fn SSL_accept(ssl: *void) -> int64;
extern fn SSL_read(ssl: *void, buf: *int8, num: int64) -> int64;
extern fn SSL_write(ssl: *void, buf: *int8, num: int64) -> int64;
extern fn SSL_shutdown(ssl: *void) -> int64;
extern fn SSL_CTX_use_certificate_file(ctx: *void, file: *int8, typ: int64) -> int64;
extern fn SSL_CTX_use_PrivateKey_file(ctx: *void, file: *int8, typ: int64) -> int64;
extern fn SSL_load_error_strings() -> void;
extern fn SSL_library_init() -> int64;
extern fn OpenSSL_add_all_algorithms() -> void;
extern fn TLS_server_method() -> *void;
extern fn TLS_client_method() -> *void;
extern fn TLS_method() -> *void;
extern fn ERR_get_error() -> uint64;
extern fn ERR_error_string(e: uint64, buf: *int8) -> *int8;

// SSL file type constants
const SSL_FILETYPE_PEM: int64 = 1;
const SSL_FILETYPE_ASN1: int64 = 2;

// SSL protocol constants
const SSL_PROTOCOL_TLS: int64 = 0;
const SSL_PROTOCOL_TLS_SERVER: int64 = 1;
const SSL_PROTOCOL_TLS_CLIENT: int64 = 2;

// SSL Context structure
struct SSLContext {
    ctx: *void,
    ssl: *void,
    initialized: int64,
    error_code: uint64
}

// Initialize the SSL library (call once before using SSL)
fn ssl_init() -> void {
    SSL_library_init();
    SSL_load_error_strings();
    OpenSSL_add_all_algorithms();
}

// Create a new SSL context
// protocol: SSL_PROTOCOL_TLS, SSL_PROTOCOL_TLS_SERVER, or SSL_PROTOCOL_TLS_CLIENT
// Returns: pointer to SSLContext or null on failure
fn ssl_create_context(protocol: int64) -> *SSLContext {
    var method: *void = null;
    
    // Select the appropriate method based on protocol type
    if protocol == SSL_PROTOCOL_TLS_SERVER {
        method = TLS_server_method();
    } else if protocol == SSL_PROTOCOL_TLS_CLIENT {
        method = TLS_client_method();
    } else {
        method = TLS_method();
    }
    
    if method == null {
        return null;
    }
    
    // Create the context
    var ctx: *void = SSL_CTX_new(method);
    if ctx == null {
        return null;
    }
    
    // Allocate and initialize our SSLContext struct
    var context: *SSLContext = alloc(sizeof(SSLContext));
    if context == null {
        SSL_CTX_free(ctx);
        return null;
    }
    
    context.ctx = ctx;
    context.ssl = null;
    context.initialized = 1;
    context.error_code = 0;
    
    return context;
}

// Wrap a socket with SSL
// sock: pointer to the raw socket/file descriptor
// ctx: pointer to an SSLContext created with ssl_create_context
// Returns: pointer to the SSL structure (stored also in context.ssl)
fn ssl_wrap_socket(sock: *void, ctx: *SSLContext) -> *void {
    if ctx == null || ctx.ctx == null {
        return null;
    }
    
    // Create new SSL structure
    var ssl: *void = SSL_new(ctx.ctx);
    if ssl == null {
        ctx.error_code = ERR_get_error();
        return null;
    }
    
    // Cast socket pointer to file descriptor (int64)
    var fd: int64 = *(sock as *int64);
    
    // Set the file descriptor for SSL
    if SSL_set_fd(ssl, fd) != 1 {
        ctx.error_code = ERR_get_error();
        SSL_free(ssl);
        return null;
    }
    
    ctx.ssl = ssl;
    ctx.error_code = 0;
    
    return ssl;
}

// Load certificate and private key into the SSL context
// ctx: pointer to an SSLContext
// cert: path to the certificate file (PEM format)
// key: path to the private key file (PEM format)
// Returns: void (check ctx.error_code for errors)
fn ssl_cert_load(ctx: *SSLContext, cert: *int8, key: *int8) -> void {
    if ctx == null || ctx.ctx == null {
        return;
    }
    
    // Load certificate file
    var cert_result: int64 = SSL_CTX_use_certificate_file(ctx.ctx, cert, SSL_FILETYPE_PEM);
    if cert_result != 1 {
        ctx.error_code = ERR_get_error();
        return;
    }
    
    // Load private key file
    var key_result: int64 = SSL_CTX_use_PrivateKey_file(ctx.ctx, key, SSL_FILETYPE_PEM);
    if key_result != 1 {
        ctx.error_code = ERR_get_error();
        return;
    }
    
    ctx.error_code = 0;
}

// Initiate TLS handshake as client
// ctx: pointer to SSLContext with wrapped socket
// Returns: 1 on success, <= 0 on failure
fn ssl_connect(ctx: *SSLContext) -> int64 {
    if ctx == null || ctx.ssl == null {
        return -1;
    }
    
    var result: int64 = SSL_connect(ctx.ssl);
    if result <= 0 {
        ctx.error_code = ERR_get_error();
    }
    
    return result;
}

// Accept TLS handshake as server
// ctx: pointer to SSLContext with wrapped socket
// Returns: 1 on success, <= 0 on failure
fn ssl_accept(ctx: *SSLContext) -> int64 {
    if ctx == null || ctx.ssl == null {
        return -1;
    }
    
    var result: int64 = SSL_accept(ctx.ssl);
    if result <= 0 {
        ctx.error_code = ERR_get_error();
    }
    
    return result;
}

// Read data from SSL connection
// ctx: pointer to SSLContext
// buf: buffer to read data into
// len: maximum bytes to read
// Returns: number of bytes read, <= 0 on error
fn ssl_read(ctx: *SSLContext, buf: *int8, len: int64) -> int64 {
    if ctx == null || ctx.ssl == null || buf == null {
        return -1;
    }
    
    var result: int64 = SSL_read(ctx.ssl, buf, len);
    if result < 0 {
        ctx.error_code = ERR_get_error();
    }
    
    return result;
}

// Write data to SSL connection
// ctx: pointer to SSLContext
// buf: buffer containing data to write
// len: number of bytes to write
// Returns: number of bytes written, <= 0 on error
fn ssl_write(ctx: *SSLContext, buf: *int8, len: int64) -> int64 {
    if ctx == null || ctx.ssl == null || buf == null {
        return -1;
    }
    
    var result: int64 = SSL_write(ctx.ssl, buf, len);
    if result < 0 {
        ctx.error_code = ERR_get_error();
    }
    
    return result;
}

// Gracefully shut down SSL connection
// ctx: pointer to SSLContext
fn ssl_shutdown(ctx: *SSLContext) -> void {
    if ctx == null || ctx.ssl == null {
        return;
    }
    
    SSL_shutdown(ctx.ssl);
}

// Free SSL context and all associated resources
// ctx: pointer to SSLContext to free
fn ssl_free_context(ctx: *SSLContext) -> void {
    if ctx == null {
        return;
    }
    
    if ctx.ssl != null {
        SSL_free(ctx.ssl);
        ctx.ssl = null;
    }
    
    if ctx.ctx != null {
        SSL_CTX_free(ctx.ctx);
        ctx.ctx = null;
    }
    
    ctx.initialized = 0;
    free(ctx);
}

// Get error message for last error
// ctx: pointer to SSLContext
// buf: buffer to store error message (should be at least 256 bytes)
// Returns: pointer to error message string
fn ssl_get_error_msg(ctx: *SSLContext, buf: *int8) -> *int8 {
    if ctx == null {
        return null;
    }
    
    if ctx.error_code == 0 {
        return "No error";
    }
    
    return ERR_error_string(ctx.error_code, buf);
}
