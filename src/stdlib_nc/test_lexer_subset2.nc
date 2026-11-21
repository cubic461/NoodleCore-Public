// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// test_lexer_subset2.nc
// Larger subset with tokenize loop

struct LexerState {
    source: string,
    position: int64,
    line: int64,
    column: int64
}

impl LexerState {
    fn current_char(self) -> string {
        if self.position >= len(self.source) {
            return '\0';
        }
        return self.source[self.position];
    }
    
    fn tokenize(mut self) -> int64 {
        while self.position < len(self.source) {
            // Skip whitespace
            if self.current_char() == ' ' {
                self.position += 1;
                self.column += 1;
                continue;
            }
            
            // End of file
            if self.current_char() == '\0' {
                break;
            }
            
            // Newline
            if self.current_char() == '\n' {
                self.position += 1;
                self.line += 1;
                self.column = 1;
                continue;
            }
            
            // Default: advance
            self.position += 1;
        }
        return 0;
    }
}

fn main() {
    let lexer = LexerState { source: "test", position: 0, line: 1, column: 1 };
    let result = lexer.tokenize();
    print(result);
}
