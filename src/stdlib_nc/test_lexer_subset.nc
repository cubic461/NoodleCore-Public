// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// test_lexer_subset.nc
// Subset of lexer.nc to find the bug

struct LexerState {
    source: string,
    position: int64
}

impl LexerState {
    fn skip_whitespace(mut self) {
        while self.position < len(self.source) {
            if self.source[self.position] == ' ' {
                self.position += 1;
                continue;
            }
            break;
        }
    }
}

fn main() {
    let lexer = LexerState { source: "test", position: 0 };
    lexer.skip_whitespace();
}
