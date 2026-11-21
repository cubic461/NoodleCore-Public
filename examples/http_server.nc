// NC HTTP Server - Pure NoodleCore standalone binary
// Demonstrates: structs, methods, TCP networking, string ops, datetime
//
// Build: noodle native-build http_server.nc -o http_server --backend c
// Run:   ./http_server
// Test:  curl http://localhost:8080/

struct Request {
    method: str
    path: str
    body: str
}

struct Response {
    status: i64
    body: str
}

fn handle_request(req: Request) -> Response {
    let resp = Response{status: 200, body: ""}

    // Route: /
    if __builtin_string_equals(req.path, "/") {
        resp.body = "{'message': 'NC HTTP Server running', 'version': '1.0'}"
        return resp
    }

    // Route: /health
    if __builtin_string_equals(req.path, "/health") {
        resp.body = "{'status': 'healthy'}"
        return resp
    }

    // Route: /time
    if __builtin_string_equals(req.path, "/time") {
        let ts = __nc_time_now()
        let year = __nc_time_year(ts)
        let month = __nc_time_month(ts)
        let day = __nc_time_day(ts)

        resp.body = "{'date': '"
        resp.body = __builtin_string_concat(resp.body, __builtin_int_to_string(year))
        resp.body = __builtin_string_concat(resp.body, "-")
        resp.body = __builtin_string_concat(resp.body, __builtin_int_to_string(month))
        resp.body = __builtin_string_concat(resp.body, "-")
        resp.body = __builtin_string_concat(resp.body, __builtin_int_to_string(day))
        resp.body = __builtin_string_concat(resp.body, "'}")
        return resp
    }

    // Route: /pid
    if __builtin_string_equals(req.path, "/pid") {
        let pid = __builtin_pid()
        resp.body = "{'pid': '"
        resp.body = __builtin_string_concat(resp.body, __builtin_int_to_string(pid))
        resp.body = __builtin_string_concat(resp.body, "'}")
        return resp
    }

    // 404
    resp.status = 404
    resp.body = "{'error': 'Not Found'}"
    return resp
}

fn parse_path(raw: str) -> str {
    // Find first space (after method)
    let sp1 = __builtin_string_find(raw, " ")
    if sp1 < 0 {
        return "/"
    }
    // Find second space by searching from sp1+1
    let tail = __builtin_substring(raw, sp1 + 1, __builtin_string_length(raw))
    let sp2 = __builtin_string_find(tail, " ")
    if sp2 < 0 {
        return tail
    }
    return __builtin_substring(tail, 0, sp2)
}

fn build_response(resp: Response) -> str {
    let status_line = "HTTP/1.1 200 OK\r\n"
    if resp.status == 404 {
        status_line = "HTTP/1.1 404 Not Found\r\n"
    }
    let hdr = "Content-Type: application/json\r\n"
    let len_str = __builtin_int_to_string(__builtin_string_length(resp.body))
    let clen = __builtin_string_concat(__builtin_string_concat("Content-Length: ", len_str), "\r\n")
    let conn = "Connection: close\r\n\r\n"

    let out = status_line
    out = __builtin_string_concat(out, hdr)
    out = __builtin_string_concat(out, clen)
    out = __builtin_string_concat(out, conn)
    out = __builtin_string_concat(out, resp.body)
    return out
}

fn main() -> i64 {
    let port = 8080

    let server_sock = __builtin_tcp_listen(0, port)
    if server_sock < 0 {
        __builtin_print("ERROR: Cannot bind port ")
        print_int(port)
        print_nl()
        return 1
    }

    __builtin_print("NC HTTP Server on port ")
    print_int(port)
    print_nl()
    __builtin_print("Routes: / /health /time /pid")
    print_nl()
    __builtin_print("Ctrl+C to stop")
    print_nl()

    let running = 1
    while running > 0 {
        let client_sock = __builtin_tcp_accept(server_sock)
        if client_sock < 0 {
            continue
        }

        let raw = __builtin_tcp_recv(client_sock, 4096)
        if __builtin_string_length(raw) > 0 {
            let req = Request{method: "GET", path: "/", body: ""}
            req.path = parse_path(raw)

            __builtin_print("[GET] ")
            __builtin_print(req.path)
            print_nl()

            let resp = handle_request(req)
            let http = build_response(resp)
            __builtin_tcp_send(client_sock, http)
        }

        __builtin_tcp_close(client_sock)
    }

    __builtin_tcp_close(server_sock)
    return 0
}
