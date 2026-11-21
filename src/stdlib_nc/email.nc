// email.nc - NoodleCore Email Module
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Email functionality with SMTP support via FFI.
// Provides EmailMessage struct and email operations.

use "string.nc"
use "ssl.nc"

// ========================================
// CONSTANTS
// ========================================

// Default SMTP ports
let SMTP_PORT_DEFAULT: int64 = 25        // Standard SMTP
let SMTP_PORT_TLS: int64 = 587           // SMTP with STARTTLS
let SMTP_PORT_SSL: int64 = 465           // SMTP over SSL

// Default timeouts
let SMTP_DEFAULT_TIMEOUT: int64 = 30000  // 30 seconds
let SMTP_CONNECT_TIMEOUT: int64 = 10000  // 10 seconds

// Maximum sizes
let MAX_EMAIL_SIZE: int64 = 26214400     // 25 MB
let MAX_SUBJECT_LENGTH: int64 = 998      // RFC 5322 limit per line
let MAX_RECIPIENTS: int64 = 100

// SMTP response codes
let SMTP_READY: int64 = 220
let SMTP_OK: int64 = 250
let SMTP_START_MAIL_INPUT: int64 = 354
let SMTP_AUTH_SUCCESS: int64 = 235
let SMTP_AUTH_CONTINUE: int64 = 334
let SMTP_CLOSING: int64 = 221
let SMTP_SERVICE_UNAVAILABLE: int64 = 421
let SMTP_MAILBOX_UNAVAILABLE: int64 = 550
let SMTP_AUTH_FAILED: int64 = 535

// Email priority levels
let PRIORITY_LOW: int64 = 5
let PRIORITY_NORMAL: int64 = 3
let PRIORITY_HIGH: int64 = 1

// ========================================
// DATA STRUCTURES
// ========================================

// Email attachment
type EmailAttachment = struct {
    filename: *int8,
    content: *int8,
    content_length: int64,
    mime_type: *int8,
    encoding: *int8,          // "base64" or "quoted-printable"
    next: *EmailAttachment
}

// Email header
type EmailHeader = struct {
    name: *int8,
    value: *int8,
    next: *EmailHeader
}

// Email message structure
type EmailMessage = struct {
    // Sender and recipients
    from: *int8,
    to: *int8,
    cc: *int8,
    bcc: *int8,
    reply_to: *int8,
    
    // Content
    subject: *int8,
    body: *int8,
    body_length: int64,
    html_body: *int8,
    html_body_length: int64,
    
    // Metadata
    content_type: *int8,
    charset: *int8,
    encoding: *int8,
    priority: int64,
    
    // Attachments and headers
    attachments: *EmailAttachment,
    custom_headers: *EmailHeader,
    
    // Error tracking
    error: *int8,
    error_code: int64
}

// SMTP authentication credentials
type SmtpAuth = struct {
    username: *int8,
    password: *int8,
    auth_method: *int8        // "PLAIN", "LOGIN", "CRAM-MD5", "OAUTH2"
}

// SMTP connection configuration
type SmtpConfig = struct {
    server: *int8,
    port: int64,
    use_ssl: bool,
    use_starttls: bool,
    timeout: int64,
    auth: *SmtpAuth,
    local_hostname: *int8
}

// SMTP response
type SmtpResponse = struct {
    code: int64,
    message: *int8,
    success: bool
}

// ========================================
// EXTERN DECLARATIONS (FFI)
// ========================================

// SMTP connection management
extern fn __smtp_connect(server: *int8, port: int64, timeout: int64, use_ssl: int64): int64
extern fn __smtp_disconnect(socket: int64): void
extern fn __smtp_send_command(socket: int64, command: *int8): *SmtpResponse
extern fn __smtp_read_response(socket: int64): *SmtpResponse

// SMTP protocol commands
extern fn __smtp_ehlo(socket: int64, hostname: *int8): *SmtpResponse
extern fn __smtp_helo(socket: int64, hostname: *int8): *SmtpResponse
extern fn __smtp_starttls(socket: int64): *SmtpResponse
extern fn __smtp_auth_plain(socket: int64, authzid: *int8, authcid: *int8, password: *int8): *SmtpResponse
extern fn __smtp_auth_login(socket: int64, username: *int8, password: *int8): *SmtpResponse
extern fn __smtp_mail_from(socket: int64, from: *int8): *SmtpResponse
extern fn __smtp_rcpt_to(socket: int64, to: *int8): *SmtpResponse
extern fn __smtp_data(socket: int64): *SmtpResponse
extern fn __smtp_send_data(socket: int64, data: *int8, length: int64): *SmtpResponse
extern fn __smtp_quit(socket: int64): *SmtpResponse

// Email formatting
extern fn __email_format_message(msg: *EmailMessage): *int8
extern fn __email_mime_encode(text: *int8, charset: *int8): *int8
extern fn __email_base64_encode(data: *int8, length: int64): *int8
extern fn __email_create_boundary(): *int8

// Memory management
extern fn __email_alloc(): *EmailMessage
extern fn __email_free(msg: *EmailMessage): void
extern fn __email_attachment_free(att: *EmailAttachment): void
extern fn __email_header_free(hdr: *EmailHeader): void

// ========================================
// EMAIL CONSTRUCTION FUNCTIONS
// ========================================

/// Create a new email message
/// Returns a pointer to a newly allocated EmailMessage struct
fn email_new(): *EmailMessage {
    let msg: *EmailMessage = __email_alloc()
    
    if msg == null {
        return null
    }
    
    // Initialize with default values
    msg.from = null
    msg.to = null
    msg.cc = null
    msg.bcc = null
    msg.reply_to = null
    
    msg.subject = null
    msg.body = null
    msg.body_length = 0
    msg.html_body = null
    msg.html_body_length = 0
    
    msg.content_type = "text/plain"
    msg.charset = "utf-8"
    msg.encoding = "quoted-printable"
    msg.priority = PRIORITY_NORMAL
    
    msg.attachments = null
    msg.custom_headers = null
    
    msg.error = null
    msg.error_code = 0
    
    return msg
}

/// Set the From address
/// @param msg: Pointer to EmailMessage
/// @param from: Sender email address (null-terminated string)
fn email_set_from(msg: *EmailMessage, from: *int8): void {
    if msg != null {
        msg.from = from
    }
}

/// Set the To address(es)
/// @param msg: Pointer to EmailMessage
/// @param to: Recipient email address(es), comma-separated for multiple
fn email_set_to(msg: *EmailMessage, to: *int8): void {
    if msg != null {
        msg.to = to
    }
}

/// Set the Cc address(es)
/// @param msg: Pointer to EmailMessage
/// @param cc: Cc email address(es), comma-separated for multiple
fn email_set_cc(msg: *EmailMessage, cc: *int8): void {
    if msg != null {
        msg.cc = cc
    }
}

/// Set the Bcc address(es)
/// @param msg: Pointer to EmailMessage
/// @param bcc: Bcc email address(es), comma-separated for multiple
fn email_set_bcc(msg: *EmailMessage, bcc: *int8): void {
    if msg != null {
        msg.bcc = bcc
    }
}

/// Set the Reply-To address
/// @param msg: Pointer to EmailMessage
/// @param reply_to: Reply-to email address
fn email_set_reply_to(msg: *EmailMessage, reply_to: *int8): void {
    if msg != null {
        msg.reply_to = reply_to
    }
}

/// Set the email subject
/// @param msg: Pointer to EmailMessage
/// @param subject: Email subject line
fn email_set_subject(msg: *EmailMessage, subject: *int8): void {
    if msg != null {
        msg.subject = subject
    }
}

/// Set the plain text body
/// @param msg: Pointer to EmailMessage
/// @param body: Plain text email body
fn email_set_body(msg: *EmailMessage, body: *int8): void {
    if msg != null {
        msg.body = body
        // Note: body_length should be set by caller or calculated
    }
}

/// Set the HTML body (alternative content)
/// @param msg: Pointer to EmailMessage
/// @param html_body: HTML email body
/// @param length: Length of HTML body
fn email_set_html_body(msg: *EmailMessage, html_body: *int8, length: int64): void {
    if msg != null {
        msg.html_body = html_body
        msg.html_body_length = length
        // If HTML body is set, content type becomes multipart/alternative
        if length > 0 {
            msg.content_type = "multipart/alternative"
        }
    }
}

/// Set the content type
/// @param msg: Pointer to EmailMessage
/// @param content_type: MIME content type (e.g., "text/plain", "text/html")
fn email_set_content_type(msg: *EmailMessage, content_type: *int8): void {
    if msg != null {
        msg.content_type = content_type
    }
}

/// Set the character encoding
/// @param msg: Pointer to EmailMessage
/// @param charset: Character set (e.g., "utf-8", "iso-8859-1")
fn email_set_charset(msg: *EmailMessage, charset: *int8): void {
    if msg != null {
        msg.charset = charset
    }
}

/// Set the email priority
/// @param msg: Pointer to EmailMessage
/// @param priority: Priority level (1=high, 3=normal, 5=low)
fn email_set_priority(msg: *EmailMessage, priority: int64): void {
    if msg != null {
        msg.priority = priority
    }
}

// ========================================
// ATTACHMENT FUNCTIONS
// ========================================

/// Add an attachment to the email
/// @param msg: Pointer to EmailMessage
/// @param filename: Name of the file as it will appear in the email
/// @param content: Raw file content
/// @param content_length: Length of content in bytes
/// @param mime_type: MIME type of the attachment
/// @return: true if successful, false otherwise
fn email_add_attachment(msg: *EmailMessage, filename: *int8, content: *int8, content_length: int64, mime_type: *int8): bool {
    if msg == null || filename == null || content == null {
        return false
    }
    
    // Allocate new attachment
    let att: *EmailAttachment = __builtin_alloc(sizeof(EmailAttachment))
    if att == null {
        return false
    }
    
    att.filename = filename
    att.content = content
    att.content_length = content_length
    att.mime_type = mime_type
    att.encoding = "base64"
    att.next = null
    
    // Add to linked list
    if msg.attachments == null {
        msg.attachments = att
    } else {
        let current: *EmailAttachment = msg.attachments
        while current.next != null {
            current = current.next
        }
        current.next = att
    }
    
    // Update content type to multipart/mixed
    msg.content_type = "multipart/mixed"
    
    return true
}

/// Add a custom header to the email
/// @param msg: Pointer to EmailMessage
/// @param name: Header name
/// @param value: Header value
/// @return: true if successful, false otherwise
fn email_add_header(msg: *EmailMessage, name: *int8, value: *int8): bool {
    if msg == null || name == null || value == null {
        return false
    }
    
    let hdr: *EmailHeader = __builtin_alloc(sizeof(EmailHeader))
    if hdr == null {
        return false
    }
    
    hdr.name = name
    hdr.value = value
    hdr.next = null
    
    // Add to linked list
    if msg.custom_headers == null {
        msg.custom_headers = hdr
    } else {
        let current: *EmailHeader = msg.custom_headers
        while current.next != null {
            current = current.next
        }
        current.next = hdr
    }
    
    return true
}

// ========================================
// SMTP FUNCTIONS
// ========================================

/// Create SMTP configuration
/// @param server: SMTP server hostname
/// @param port: SMTP server port
/// @return: Pointer to SmtpConfig struct
fn smtp_config_new(server: *int8, port: int64): *SmtpConfig {
    let config: *SmtpConfig = __builtin_alloc(sizeof(SmtpConfig))
    
    if config == null {
        return null
    }
    
    config.server = server
    config.port = port
    config.use_ssl = false
    config.use_starttls = false
    config.timeout = SMTP_DEFAULT_TIMEOUT
    config.auth = null
    config.local_hostname = "localhost"
    
    return config
}

/// Set SSL/TLS options for SMTP
/// @param config: Pointer to SmtpConfig
/// @param use_ssl: Use SMTP over SSL (port 465)
/// @param use_starttls: Use STARTTLS (port 587)
fn smtp_config_set_ssl(config: *SmtpConfig, use_ssl: bool, use_starttls: bool): void {
    if config != null {
        config.use_ssl = use_ssl
        config.use_starttls = use_starttls
    }
}

/// Set authentication credentials
/// @param config: Pointer to SmtpConfig
/// @param username: SMTP username
/// @param password: SMTP password
/// @param method: Authentication method ("PLAIN", "LOGIN", "CRAM-MD5")
fn smtp_config_set_auth(config: *SmtpConfig, username: *int8, password: *int8, method: *int8): void {
    if config == null {
        return
    }
    
    let auth: *SmtpAuth = __builtin_alloc(sizeof(SmtpAuth))
    if auth == null {
        return
    }
    
    auth.username = username
    auth.password = password
    auth.auth_method = method
    
    config.auth = auth
}

/// Send an email message via SMTP
/// @param msg: Pointer to EmailMessage
/// @param smtp_server: SMTP server hostname
/// @param port: SMTP server port
/// @return: void (check msg.error for any errors)
fn email_send(msg: *EmailMessage, smtp_server: *int8, port: int64): void {
    if msg == null {
        return
    }
    
    // Validate required fields
    if msg.from == null {
        msg.error = "Missing 'from' address"
        msg.error_code = 1
        return
    }
    
    if msg.to == null {
        msg.error = "Missing 'to' address"
        msg.error_code = 2
        return
    }
    
    if msg.subject == null {
        msg.error = "Missing subject"
        msg.error_code = 3
        return
    }
    
    if msg.body == null {
        msg.error = "Missing body"
        msg.error_code = 4
        return
    }
    
    // Determine SSL mode based on port
    let use_ssl: int64 = 0
    let use_starttls: int64 = 0
    
    if port == SMTP_PORT_SSL {
        use_ssl = 1
    } else if port == SMTP_PORT_TLS {
        use_starttls = 1
    }
    
    // Connect to SMTP server
    let socket: int64 = __smtp_connect(smtp_server, port, SMTP_DEFAULT_TIMEOUT, use_ssl)
    if socket < 0 {
        msg.error = "Failed to connect to SMTP server"
        msg.error_code = 100
        return
    }
    
    // Read initial greeting
    let greeting: *SmtpResponse = __smtp_read_response(socket)
    if greeting.code != SMTP_READY {
        msg.error = greeting.message
        msg.error_code = greeting.code
        __smtp_disconnect(socket)
        return
    }
    
    // Send EHLO
    let ehlo_resp: *SmtpResponse = __smtp_ehlo(socket, "localhost")
    if ehlo_resp.code != SMTP_OK {
        // Try HELO as fallback
        let helo_resp: *SmtpResponse = __smtp_helo(socket, "localhost")
        if helo_resp.code != SMTP_OK {
            msg.error = helo_resp.message
            msg.error_code = helo_resp.code
            __smtp_disconnect(socket)
            return
        }
    }
    
    // STARTTLS if needed
    if use_starttls == 1 {
        let tls_resp: *SmtpResponse = __smtp_starttls(socket)
        if tls_resp.code != SMTP_OK && tls_resp.code != 220 {
            msg.error = "STARTTLS failed"
            msg.error_code = tls_resp.code
            __smtp_disconnect(socket)
            return
        }
        
        // Send EHLO again after STARTTLS
        let ehlo2_resp: *SmtpResponse = __smtp_ehlo(socket, "localhost")
        if ehlo2_resp.code != SMTP_OK {
            msg.error = ehlo2_resp.message
            msg.error_code = ehlo2_resp.code
            __smtp_disconnect(socket)
            return
        }
    }
    
    // MAIL FROM
    let mail_resp: *SmtpResponse = __smtp_mail_from(socket, msg.from)
    if mail_resp.code != SMTP_OK {
        msg.error = mail_resp.message
        msg.error_code = mail_resp.code
        __smtp_disconnect(socket)
        return
    }
    
    // RCPT TO
    let rcpt_resp: *SmtpResponse = __smtp_rcpt_to(socket, msg.to)
    if rcpt_resp.code != SMTP_OK {
        msg.error = rcpt_resp.message
        msg.error_code = rcpt_resp.code
        __smtp_disconnect(socket)
        return
    }
    
    // Add CC recipients
    if msg.cc != null {
        let cc_resp: *SmtpResponse = __smtp_rcpt_to(socket, msg.cc)
        // Continue even if CC fails
    }
    
    // Add BCC recipients
    if msg.bcc != null {
        let bcc_resp: *SmtpResponse = __smtp_rcpt_to(socket, msg.bcc)
        // Continue even if BCC fails
    }
    
    // DATA command
    let data_resp: *SmtpResponse = __smtp_data(socket)
    if data_resp.code != SMTP_START_MAIL_INPUT {
        msg.error = data_resp.message
        msg.error_code = data_resp.code
        __smtp_disconnect(socket)
        return
    }
    
    // Format and send email content
    let email_data: *int8 = __email_format_message(msg)
    let send_resp: *SmtpResponse = __smtp_send_data(socket, email_data, -1)
    
    if send_resp.code != SMTP_OK {
        msg.error = send_resp.message
        msg.error_code = send_resp.code
        __smtp_disconnect(socket)
        return
    }
    
    // QUIT
    __smtp_quit(socket)
    __smtp_disconnect(socket)
    
    // Success - clear any previous errors
    msg.error = null
    msg.error_code = 0
}

/// Send an email with full SMTP configuration
/// @param msg: Pointer to EmailMessage
/// @param config: Pointer to SmtpConfig
/// @return: true if successful, false otherwise
fn email_send_with_config(msg: *EmailMessage, config: *SmtpConfig): bool {
    if msg == null || config == null {
        return false
    }
    
    // Determine SSL mode
    let use_ssl: int64 = 0
    if config.use_ssl {
        use_ssl = 1
    }
    
    // Connect to SMTP server
    let socket: int64 = __smtp_connect(config.server, config.port, config.timeout, use_ssl)
    if socket < 0 {
        msg.error = "Failed to connect to SMTP server"
        msg.error_code = 100
        return false
    }
    
    // Read initial greeting
    let greeting: *SmtpResponse = __smtp_read_response(socket)
    if greeting.code != SMTP_READY {
        msg.error = greeting.message
        msg.error_code = greeting.code
        __smtp_disconnect(socket)
        return false
    }
    
    // Send EHLO
    let ehlo_resp: *SmtpResponse = __smtp_ehlo(socket, config.local_hostname)
    if ehlo_resp.code != SMTP_OK {
        let helo_resp: *SmtpResponse = __smtp_helo(socket, config.local_hostname)
        if helo_resp.code != SMTP_OK {
            msg.error = helo_resp.message
            msg.error_code = helo_resp.code
            __smtp_disconnect(socket)
            return false
        }
    }
    
    // STARTTLS if configured
    if config.use_starttls && !config.use_ssl {
        let tls_resp: *SmtpResponse = __smtp_starttls(socket)
        if tls_resp.code == 220 || tls_resp.code == SMTP_OK {
            let ehlo2_resp: *SmtpResponse = __smtp_ehlo(socket, config.local_hostname)
            if ehlo2_resp.code != SMTP_OK {
                msg.error = "EHLO after STARTTLS failed"
                msg.error_code = ehlo2_resp.code
                __smtp_disconnect(socket)
                return false
            }
        }
    }
    
    // Authenticate if credentials provided
    if config.auth != null {
        let auth: *SmtpAuth = config.auth
        let auth_resp: *SmtpResponse = null
        
        // Try PLAIN auth first
        if auth.auth_method == "PLAIN" || auth.auth_method == null {
            auth_resp = __smtp_auth_plain(socket, "", auth.username, auth.password)
        } else if auth.auth_method == "LOGIN" {
            auth_resp = __smtp_auth_login(socket, auth.username, auth.password)
        }
        
        if auth_resp == null || (auth_resp.code != SMTP_AUTH_SUCCESS && auth_resp.code != SMTP_OK) {
            msg.error = "Authentication failed"
            msg.error_code = SMTP_AUTH_FAILED
            __smtp_disconnect(socket)
            return false
        }
    }
    
    // MAIL FROM
    let mail_resp: *SmtpResponse = __smtp_mail_from(socket, msg.from)
    if mail_resp.code != SMTP_OK {
        msg.error = mail_resp.message
        msg.error_code = mail_resp.code
        __smtp_disconnect(socket)
        return false
    }
    
    // RCPT TO (primary)
    let rcpt_resp: *SmtpResponse = __smtp_rcpt_to(socket, msg.to)
    if rcpt_resp.code != SMTP_OK {
        msg.error = rcpt_resp.message
        msg.error_code = rcpt_resp.code
        __smtp_disconnect(socket)
        return false
    }
    
    // Add CC and BCC recipients
    if msg.cc != null {
        __smtp_rcpt_to(socket, msg.cc)
    }
    if msg.bcc != null {
        __smtp_rcpt_to(socket, msg.bcc)
    }
    
    // DATA command
    let data_resp: *SmtpResponse = __smtp_data(socket)
    if data_resp.code != SMTP_START_MAIL_INPUT {
        msg.error = data_resp.message
        msg.error_code = data_resp.code
        __smtp_disconnect(socket)
        return false
    }
    
    // Format and send email content
    let email_data: *int8 = __email_format_message(msg)
    let send_resp: *SmtpResponse = __smtp_send_data(socket, email_data, -1)
    
    if send_resp.code != SMTP_OK {
        msg.error = send_resp.message
        msg.error_code = send_resp.code
        __smtp_disconnect(socket)
        return false
    }
    
    // QUIT
    __smtp_quit(socket)
    __smtp_disconnect(socket)
    
    msg.error = null
    msg.error_code = 0
    
    return true
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

/// Check if the last email operation had an error
/// @param msg: Pointer to EmailMessage
/// @return: true if there was an error, false otherwise
fn email_has_error(msg: *EmailMessage): bool {
    if msg == null {
        return true
    }
    return msg.error != null
}

/// Get the error message from the last operation
/// @param msg: Pointer to EmailMessage
/// @return: Error message string or null if no error
fn email_get_error(msg: *EmailMessage): *int8 {
    if msg == null {
        return "Invalid email message"
    }
    return msg.error
}

/// Get the error code from the last operation
/// @param msg: Pointer to EmailMessage
/// @return: Error code (0 = success)
fn email_get_error_code(msg: *EmailMessage): int64 {
    if msg == null {
        return -1
    }
    return msg.error_code
}

/// Free an email message and all associated resources
/// @param msg: Pointer to EmailMessage to free
fn email_free(msg: *EmailMessage): void {
    if msg != null {
        __email_free(msg)
    }
}

/// Validate an email address format
/// @param email: Email address to validate
/// @return: true if valid format, false otherwise
fn email_validate_address(email: *int8): bool {
    if email == null {
        return false
    }
    
    // Basic validation: check for @ symbol
    let i: int64 = 0
    let has_at: bool = false
    let has_dot_after_at: bool = false
    
    while email[i] != 0 {
        if email[i] == 64 {  // '@' character
            if has_at {
                return false  // Multiple @ symbols
            }
            has_at = true
        } else if has_at && email[i] == 46 {  // '.' character
            has_dot_after_at = true
        }
        i = i + 1
    }
    
    return has_at && has_dot_after_at
}

/// Create a quick email and send it in one call
/// @param from: Sender email address
/// @param to: Recipient email address
/// @param subject: Email subject
/// @param body: Email body (plain text)
/// @param smtp_server: SMTP server hostname
/// @param port: SMTP server port
/// @return: true if sent successfully, false otherwise
fn email_quick_send(from: *int8, to: *int8, subject: *int8, body: *int8, smtp_server: *int8, port: int64): bool {
    let msg: *EmailMessage = email_new()
    if msg == null {
        return false
    }
    
    email_set_from(msg, from)
    email_set_to(msg, to)
    email_set_subject(msg, subject)
    email_set_body(msg, body)
    
    email_send(msg, smtp_server, port)
    
    let success: bool = !email_has_error(msg)
    
    email_free(msg)
    
    return success
}
