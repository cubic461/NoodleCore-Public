// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// test_simple.nc - Minimal test
// Date: 2026-03-07

enum TokenType {
    IDENTIFIER, NUMBER, STRING, EOF
}

struct Token {
    type: TokenType,
    value: string
}

fn main() {
    let t = Token { type: TokenType::IDENTIFIER, value: "test" };
    print(t.value);
}
