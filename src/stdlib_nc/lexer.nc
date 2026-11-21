// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// lexer.nc - Noodle Language Lexer
// Ported from: noodle_lang/lexer.py (850+ lines)
// Date: 2026-03-07
// Ticket: TICKET-216 Phase 1

// ============================================================================
// TOKEN TYPES
// ============================================================================

enum TokenType {
    // Keywords
    LET, DEF, FN, RETURN, IF, ELSE, FOR, IN, WHILE, BREAK, CONTINUE,
    IMPORT, FROM, AS, CLASS, STRUCT, INTERFACE, IMPLEMENTS, EXTENDS,
    TYPE, ENUM, MATCH, CASE, DEFAULT, ASYNC, AWAIT, YIELD,
    TRUE, FALSE, NONE, EXTERN, TENSOR, MATMUL, MODEL, INFER, TRAIN, FOREIGN,
    
    // Literals
    IDENTIFIER, NUMBER, STRING,
    
    // Operators
    PLUS, MINUS, MULTIPLY, DIVIDE, MODULO, ASSIGN,
    EQ, NE, LT, GT, LE, GE, AND, OR, NOT, AMPERSAND, CAST,
    
    // Delimiters
    LPAREN, RPAREN, LBRACE, RBRACE, LBRACKET, RBRACKET,
    COMMA, DOT, COLON, SEMICOLON, ARROW, FAT_ARROW, DOUBLE_COLON, DOTDOTDOT,
    
    // Special
    NEWLINE, INDENT, DEDENT, EOF, UNKNOWN
}

// ============================================================================
// SOURCE LOCATION
// ============================================================================

struct SourceLocation {
    file: string,
    line: int64,
    column: int64,
    offset: int64
}

impl SourceLocation {
    fn new(file: string, line: int64, column: int64, offset: int64) -> SourceLocation {
        return SourceLocation {
            file: file,
            line: line,
            column: column,
            offset: offset
        };
    }
    
    fn to_string(self) -> string {
        return self.file + ":" + str(self.line) + ":" + str(self.column);
    }
}

// ============================================================================
// TOKEN
// ============================================================================

struct Token {
    type: TokenType,
    value: string,
    location: SourceLocation
}

impl Token {
    fn new(token_type: TokenType, value: string, location: SourceLocation) -> Token {
        return Token {
            type: token_type,
            value: value,
            location: location
        };
    }
    
    fn to_string(self) -> string {
        return "Token(" + str(self.type) + ", '" + self.value + "', " + self.location.to_string() + ")";
    }
}

// ============================================================================
// LEXER ERROR
// ============================================================================

struct LexerError {
    message: string,
    location: SourceLocation,
    severity: string  // "error", "warning", "info"
}

impl LexerError {
    fn new(message: string, location: SourceLocation, severity: string) -> LexerError {
        return LexerError {
            message: message,
            location: location,
            severity: severity
        };
    }
    
    fn to_string(self) -> string {
        return self.location.to_string() + ": " + self.severity + ": " + self.message;
    }
}

// ============================================================================
// LEXER STATE
// ============================================================================

struct LexerState {
    source: string,
    filename: string,
    position: int64,
    line: int64,
    column: int64,
    tokens: [Token],
    errors: [LexerError],
    indent_stack: [int64]
}

impl LexerState {
    fn new(source: string, filename: string) -> LexerState {
        // Strip UTF-8 BOM if present
        let clean_source = source;
        if len(source) > 0 && source[0] == '\ufeff' {
            clean_source = source[1:];
        }
        
        return LexerState {
            source: clean_source,
            filename: filename,
            position: 0,
            line: 1,
            column: 1,
            tokens: [],
            errors: [],
            indent_stack: [0]
        };
    }
    
    // ========================================================================
    // CHARACTER ACCESS
    // ========================================================================
    
    fn current_char(self) -> string {
        if self.position >= len(self.source) {
            return '\0';
        }
        return self.source[self.position];
    }
    
    fn peek_char(self, offset: int64) -> string {
        let pos = self.position + offset;
        if pos >= len(self.source) {
            return '\0';
        }
        return self.source[pos];
    }
    
    fn peek_string(self, length: int64) -> string {
        let end = self.position + length;
        if end > len(self.source) {
            return self.source[self.position:];
        }
        return self.source[self.position:end];
    }
    
    // ========================================================================
    // ERROR HANDLING
    // ========================================================================
    
    fn error(mut self, message: string) {
        let location = self.get_location();
        let error = LexerError::new(message, location, "error");
        self.errors.push(error);
    }
    
    fn warning(mut self, message: string) {
        let location = self.get_location();
        let error = LexerError::new(message, location, "warning");
        self.errors.push(error);
    }
    
    fn get_location(self) -> SourceLocation {
        return SourceLocation::new(
            self.filename,
            self.line,
            self.column,
            self.position
        );
    }
    
    fn get_location_at(self, pos: int64, line: int64, col: int64) -> SourceLocation {
        return SourceLocation::new(self.filename, line, col, pos);
    }
    
    // ========================================================================
    // SKIP FUNCTIONS
    // ========================================================================
    
    fn skip_whitespace(mut self) {
        while self.current_char() == ' ' || self.current_char() == '\t' || self.current_char() == '\r' {
            self.position += 1;
            self.column += 1;
        }
    }
    
    fn skip_comment(mut self) -> bool {
        // // style comments
        if self.current_char() == '/' && self.peek_char(1) == '/' {
            while self.current_char() != '\n' && self.current_char() != '\0' {
                self.position += 1;
            }
            return true;
        }
        
        // # style comments (legacy)
        if self.current_char() == '#' {
            while self.current_char() != '\n' && self.current_char() != '\0' {
                self.position += 1;
            }
            return true;
        }
        
        return false;
    }
    
    // ========================================================================
    // READ FUNCTIONS
    // ========================================================================
    
    fn read_identifier(mut self) -> string {
        let start = self.position;
        
        while self.is_identifier_char(self.current_char()) {
            self.position += 1;
            self.column += 1;
        }
        
        return self.source[start:self.position];
    }
    
    fn is_identifier_char(self, ch: string) -> bool {
        // Check if alphanumeric or underscore
        return ch.is_alnum() || ch == '_';
    }
    
    fn read_number(mut self) -> string {
        let start = self.position;
        
        // Integer part
        while self.current_char().is_digit() {
            self.position += 1;
            self.column += 1;
        }
        
        // Fractional part
        if self.current_char() == '.' && self.peek_char(1).is_digit() {
            self.position += 1;
            self.column += 1;
            
            while self.current_char().is_digit() {
                self.position += 1;
                self.column += 1;
            }
        }
        
        // Exponent part
        if self.current_char() == 'e' || self.current_char() == 'E' {
            self.position += 1;
            self.column += 1;
            
            if self.current_char() == '+' || self.current_char() == '-' {
                self.position += 1;
                self.column += 1;
            }
            
            while self.current_char().is_digit() {
                self.position += 1;
                self.column += 1;
            }
        }
        
        return self.source[start:self.position];
    }
    
    fn read_string(mut self, quote: string) -> string {
        let start_pos = self.position;
        let start_line = self.line;
        let start_col = self.column;
        
        self.position += 1;  // Skip opening quote
        self.column += 1;
        
        let value = "";
        
        while self.current_char() != quote && self.current_char() != '\0' {
            if self.current_char() == '\\' {
                // Escape sequence
                self.position += 1;
                self.column += 1;
                
                if self.current_char() == '\0' {
                    self.error("Unterminated string literal");
                    break;
                }
                
                let escape_char = self.current_char();
                
                if escape_char == 'n' {
                    value = value + '\n';
                } else if escape_char == 't' {
                    value = value + '\t';
                } else if escape_char == 'r' {
                    value = value + '\r';
                } else if escape_char == '\\' {
                    value = value + '\\';
                } else if escape_char == quote {
                    value = value + quote;
                } else if escape_char == 'x' {
                    // Hex escape - simplified
                    let hex = self.peek_string(2);
                    if len(hex) == 2 && hex.is_hex() {
                        value = value + chr(int(hex, 16));
                        self.position += 2;
                        self.column += 2;
                    } else {
                        self.error("Invalid hex escape sequence: \\x" + hex);
                        value = value + escape_char;
                    }
                } else {
                    self.warning("Unknown escape sequence: \\" + escape_char);
                    value = value + escape_char;
                }
            } else {
                value = value + self.current_char();
            }
            
            self.position += 1;
            self.column += 1;
        }
        
        if self.current_char() == quote {
            self.position += 1;  // Skip closing quote
            self.column += 1;
        } else {
            self.error("Unterminated string literal");
        }
        
        return value;
    }
    
    // ========================================================================
    // TOKEN CREATION
    // ========================================================================
    
    fn create_token(self, token_type: TokenType, value: string, start_pos: int64) -> Token {
        let location = self.get_location_at(start_pos, self.line, self.column - len(value));
        return Token::new(token_type, value, location);
    }
    
    fn create_token_here(self, token_type: TokenType, value: string) -> Token {
        let location = self.get_location();
        return Token::new(token_type, value, location);
    }
    
    // ========================================================================
    // KEYWORD LOOKUP
    // ========================================================================
    
    fn lookup_keyword(identifier: string) -> TokenType {
        // Keywords mapping
        if identifier == "let" || identifier == "laat" { return TokenType::LET; }
        if identifier == "def" { return TokenType::DEF; }
        if identifier == "fn" || identifier == "function" { return TokenType::FN; }
        if identifier == "return" { return TokenType::RETURN; }
        if identifier == "if" { return TokenType::IF; }
        if identifier == "else" { return TokenType::ELSE; }
        if identifier == "for" { return TokenType::FOR; }
        if identifier == "in" { return TokenType::IN; }
        if identifier == "while" { return TokenType::WHILE; }
        if identifier == "break" { return TokenType::BREAK; }
        if identifier == "continue" { return TokenType::CONTINUE; }
        if identifier == "import" { return TokenType::IMPORT; }
        if identifier == "from" { return TokenType::FROM; }
        if identifier == "as" { return TokenType::AS; }
        if identifier == "class" { return TokenType::CLASS; }
        if identifier == "struct" { return TokenType::STRUCT; }
        if identifier == "interface" { return TokenType::INTERFACE; }
        if identifier == "implements" { return TokenType::IMPLEMENTS; }
        if identifier == "extends" { return TokenType::EXTENDS; }
        if identifier == "type" { return TokenType::TYPE; }
        if identifier == "enum" { return TokenType::ENUM; }
        if identifier == "match" { return TokenType::MATCH; }
        if identifier == "case" { return TokenType::CASE; }
        if identifier == "default" { return TokenType::DEFAULT; }
        if identifier == "async" { return TokenType::ASYNC; }
        if identifier == "await" { return TokenType::AWAIT; }
        if identifier == "yield" { return TokenType::YIELD; }
        if identifier == "true" { return TokenType::TRUE; }
        if identifier == "false" { return TokenType::FALSE; }
        if identifier == "none" || identifier == "null" { return TokenType::NONE; }
        if identifier == "extern" { return TokenType::EXTERN; }
        if identifier == "tensor" { return TokenType::TENSOR; }
        if identifier == "matmul" { return TokenType::MATMUL; }
        if identifier == "model" { return TokenType::MODEL; }
        if identifier == "infer" { return TokenType::INFER; }
        if identifier == "train" { return TokenType::TRAIN; }
        if identifier == "foreign" { return TokenType::FOREIGN; }
        
        return TokenType::IDENTIFIER;
    }
    
    // ========================================================================
    // SINGLE CHAR TOKENS
    // ========================================================================
    
    fn lookup_single_char(ch: string) -> TokenType? {
        if ch == '+' { return TokenType::PLUS; }
        if ch == '-' { return TokenType::MINUS; }
        if ch == '*' { return TokenType::MULTIPLY; }
        if ch == '/' { return TokenType::DIVIDE; }
        if ch == '%' { return TokenType::MODULO; }
        if ch == '=' { return TokenType::ASSIGN; }
        if ch == '<' { return TokenType::LT; }
        if ch == '>' { return TokenType::GT; }
        if ch == '!' { return TokenType::NOT; }
        if ch == '(' { return TokenType::LPAREN; }
        if ch == ')' { return TokenType::RPAREN; }
        if ch == '{' { return TokenType::LBRACE; }
        if ch == '}' { return TokenType::RBRACE; }
        if ch == '[' { return TokenType::LBRACKET; }
        if ch == ']' { return TokenType::RBRACKET; }
        if ch == ',' { return TokenType::COMMA; }
        if ch == '.' { return TokenType::DOT; }
        if ch == ':' { return TokenType::COLON; }
        if ch == ';' { return TokenType::SEMICOLON; }
        if ch == '&' { return TokenType::AMPERSAND; }
        
        return none;
    }
    
    // ========================================================================
    // MULTI CHAR OPERATORS
    // ========================================================================
    
    fn lookup_multi_char(s: string) -> TokenType? {
        if s == "==" { return TokenType::EQ; }
        if s == "!=" { return TokenType::NE; }
        if s == "<=" { return TokenType::LE; }
        if s == ">=" { return TokenType::GE; }
        if s == "&&" { return TokenType::AND; }
        if s == "||" { return TokenType::OR; }
        if s == "->" { return TokenType::ARROW; }
        if s == "=>" { return TokenType::FAT_ARROW; }
        if s == "::" { return TokenType::DOUBLE_COLON; }
        if s == "..." { return TokenType::DOTDOTDOT; }
        
        return none;
    }
    
    // ========================================================================
    // MAIN TOKENIZE
    // ========================================================================
    
    fn tokenize(mut self) -> [Token] {
        self.tokens = [];
        self.errors = [];
        
        while self.position < len(self.source) {
            self.skip_whitespace();
            
            // Skip comments
            if self.skip_comment() {
                continue;
            }
            
            let start_pos = self.position;
            
            // End of file
            if self.current_char() == '\0' {
                self.tokens.push(self.create_token_here(TokenType::EOF, ""));
                break;
            }
            
            // Newline - skip (whitespace)
            if self.current_char() == '\n' {
                self.position += 1;
                self.line += 1;
                self.column = 1;
                continue;
            }
            
            // Three-char operators
            let three_char = self.peek_string(3);
            let three_type = self.lookup_multi_char(three_char);
            if three_type.is_some() {
                self.tokens.push(self.create_token(three_type.unwrap(), three_char, start_pos));
                self.position += 3;
                self.column += 3;
                continue;
            }
            
            // Two-char operators
            let two_char = self.peek_string(2);
            let two_type = self.lookup_multi_char(two_char);
            if two_type.is_some() {
                self.tokens.push(self.create_token(two_type.unwrap(), two_char, start_pos));
                self.position += 2;
                self.column += 2;
                continue;
            }
            
            // Single-char operators
            let current = self.current_char();
            let single_type = self.lookup_single_char(current);
            if single_type.is_some() {
                self.tokens.push(self.create_token(single_type.unwrap(), current, start_pos));
                self.position += 1;
                self.column += 1;
                continue;
            }
            
            // Identifiers and keywords
            if current.is_alpha() || current == '_' {
                let identifier = self.read_identifier();
                let token_type = self.lookup_keyword(identifier);
                self.tokens.push(self.create_token(token_type, identifier, start_pos));
                continue;
            }
            
            // Numbers
            if current.is_digit() {
                let number = self.read_number();
                self.tokens.push(self.create_token(TokenType::NUMBER, number, start_pos));
                continue;
            }
            
            // Strings
            if current == '"' || current == '\'' {
                let string_value = self.read_string(current);
                self.tokens.push(self.create_token(TokenType::STRING, string_value, start_pos));
                continue;
            }
            
            // Unknown character
            self.error("Unexpected character: '" + current + "'");
            self.position += 1;
            self.column += 1;
        }
        
        return self.tokens;
    }
    
    // ========================================================================
    // TOKENIZE WITH INDENTATION
    // ========================================================================
    
    fn tokenize_with_indentation(mut self) -> [Token] {
        self.tokens = [];
        self.errors = [];
        self.indent_stack = [0];
        
        let lines = self.source.split('\n');
        
        for line_num in range(1, len(lines) + 1) {
            let line = lines[line_num - 1];
            
            // Skip empty lines and comment-only lines
            let stripped = line.lstrip();
            if len(stripped) == 0 || stripped.starts_with("//") || stripped.starts_with("#") {
                continue;
            }
            
            // Calculate indentation level
            let indent = len(line) - len(stripped);
            let indent_level = indent / 4;
            
            // Handle indentation changes
            if indent_level > self.indent_stack[-1] {
                self.indent_stack.push(indent_level);
                let location = self.get_location_at(0, line_num, 1);
                self.tokens.push(Token::new(TokenType::INDENT, "", location));
            } else if indent_level < self.indent_stack[-1] {
                while len(self.indent_stack) > 1 && indent_level < self.indent_stack[-1] {
                    self.indent_stack.pop();
                    let location = self.get_location_at(0, line_num, 1);
                    self.tokens.push(Token::new(TokenType::DEDENT, "", location));
                }
            }
            
            // Tokenize line content
            self.position = 0;
            self.source = stripped;
            self.line = line_num;
            self.column = indent + 1;
            
            while self.position < len(stripped) {
                self.skip_whitespace_inline();
                
                // Skip comments
                if self.current_char() == '/' && self.peek_char(1) == '/' {
                    break;
                }
                if self.current_char() == '#' {
                    break;
                }
                
                let start_pos = self.position;
                
                // Multi-char operators
                let two_char = self.peek_string(2);
                let two_type = self.lookup_multi_char(two_char);
                if two_type.is_some() {
                    let location = self.get_location_at(0, line_num, indent + start_pos + 1);
                    self.tokens.push(Token::new(two_type.unwrap(), two_char, location));
                    self.position += 2;
                    continue;
                }
                
                // Single-char operators
                let current = self.current_char();
                let single_type = self.lookup_single_char(current);
                if single_type.is_some() {
                    let location = self.get_location_at(0, line_num, indent + start_pos + 1);
                    self.tokens.push(Token::new(single_type.unwrap(), current, location));
                    self.position += 1;
                    continue;
                }
                
                // Identifiers and keywords
                if current.is_alpha() || current == '_' {
                    let identifier = self.read_identifier_inline();
                    let token_type = self.lookup_keyword(identifier);
                    let location = self.get_location_at(0, line_num, indent + start_pos + 1);
                    self.tokens.push(Token::new(token_type, identifier, location));
                    continue;
                }
                
                // Numbers
                if current.is_digit() {
                    let number = self.read_number_inline();
                    let location = self.get_location_at(0, line_num, indent + start_pos + 1);
                    self.tokens.push(Token::new(TokenType::NUMBER, number, location));
                    continue;
                }
                
                // Strings
                if current == '"' || current == '\'' {
                    let string_value = self.read_string_inline(current);
                    let location = self.get_location_at(0, line_num, indent + start_pos + 1);
                    self.tokens.push(Token::new(TokenType::STRING, string_value, location));
                    continue;
                }
                
                // Unknown
                self.errors.push(LexerError::new(
                    "Unknown character: " + current,
                    self.get_location_at(0, line_num, indent + start_pos + 1),
                    "error"
                ));
                self.position += 1;
            }
        }
        
        // Emit remaining DEDENT tokens
        while len(self.indent_stack) > 1 {
            self.indent_stack.pop();
            let location = self.get_location_at(0, len(lines), 1);
            self.tokens.push(Token::new(TokenType::DEDENT, "", location));
        }
        
        // Add EOF token
        let location = self.get_location_at(0, len(lines), 1);
        self.tokens.push(Token::new(TokenType::EOF, "", location));
        
        return self.tokens;
    }
    
    fn skip_whitespace_inline(mut self) {
        while self.position < len(self.source) && (self.source[self.position] == ' ' || self.source[self.position] == '\t') {
            self.position += 1;
        }
    }
    
    fn read_identifier_inline(mut self) -> string {
        let start = self.position;
        while self.position < len(self.source) && (self.source[self.position].is_alnum() || self.source[self.position] == '_') {
            self.position += 1;
        }
        return self.source[start:self.position];
    }
    
    fn read_number_inline(mut self) -> string {
        let start = self.position;
        while self.position < len(self.source) && (self.source[self.position].is_digit() || self.source[self.position] == '.') {
            self.position += 1;
        }
        return self.source[start:self.position];
    }
    
    fn read_string_inline(mut self, quote: string) -> string {
        self.position += 1;  // Skip opening quote
        let start = self.position;
        
        while self.position < len(self.source) && self.source[self.position] != quote {
            if self.source[self.position] == '\\' {
                self.position += 1;  // Skip escape char
            }
            self.position += 1;
        }
        
        let value = self.source[start:self.position];
        self.position += 1;  // Skip closing quote
        return value;
    }
}

// ============================================================================
// CONVENIENCE FUNCTIONS
// ============================================================================

fn tokenize_source(source: string, filename: string) -> [Token] {
    let lexer = LexerState::new(source, filename);
    return lexer.tokenize_with_indentation();
}

fn tokenize_file(filepath: string) -> [Token] {
    let source = read_file(filepath);
    return tokenize_source(source, filepath);
}

fn read_file(path: string) -> string {
    // FFI call to read file
    extern fn file_read(path: string) -> string;
    return file_read(path);
}

// ============================================================================
// EXTENSIONS FOR STRING
// ============================================================================

impl string {
    fn is_alpha(self) -> bool {
        if len(self) == 0 { return false; }
        let ch = self[0];
        return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z');
    }
    
    fn is_digit(self) -> bool {
        if len(self) == 0 { return false; }
        let ch = self[0];
        return ch >= '0' && ch <= '9';
    }
    
    fn is_alnum(self) -> bool {
        return self.is_alpha() || self.is_digit();
    }
    
    fn is_hex(self) -> bool {
        if len(self) == 0 { return false; }
        for ch in self {
            if !((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')) {
                return false;
            }
        }
        return true;
    }
}

// ============================================================================
// TESTS
// ============================================================================

fn test_lexer() {
    let source = "let x = 42\nprint(x)";
    let tokens = tokenize_source(source, "<test>");
    
    print("Tokens:");
    for token in tokens {
        print(token.to_string());
    }
}

fn main() -> int {
    let argc = nc_argc()
    if argc < 2 {
        print_str("Usage: nc_lexer <file.nc>")
        print_nl()
        return 1
    }
    let path = nc_argv(1)
    let source = read_file(path)
    if source == 0 {
        print_str("Error: cannot read file: ")
        print_str(path)
        print_nl()
        return 1
    }
    let tokens = tokenize_source(source, path)
    for token in tokens {
        print(token.to_string())
    }
    return 0
}
