// Noodle Lang::Parser - parser.nc
// Copyright 2025 Michael van Erp. All rights reserved.
//
// This file is part of the NoodleCore project.
// Licensed under the PolyForm Noncommercial License 1.0.0 - see LICENSE file for details.
//
// Ported from Python parser_new.py to native Noodle syntax

// Import token types from lexer
// Note: These must match lexer.nc constants

// Token type constants (must match lexer.nc)
const TOKEN_LET: int = 1
const TOKEN_DEF: int = 2
const TOKEN_FN: int = 3
const TOKEN_RETURN: int = 4
const TOKEN_IF: int = 5
const TOKEN_ELSE: int = 6
const TOKEN_FOR: int = 7
const TOKEN_IN: int = 8
const TOKEN_WHILE: int = 9
const TOKEN_BREAK: int = 10
const TOKEN_CONTINUE: int = 11
const TOKEN_IMPORT: int = 12
const TOKEN_FROM: int = 13
const TOKEN_AS: int = 14
const TOKEN_CLASS: int = 15
const TOKEN_STRUCT: int = 16
const TOKEN_INTERFACE: int = 17
const TOKEN_IMPLEMENTS: int = 18
const TOKEN_EXTENDS: int = 19
const TOKEN_TYPE: int = 20
const TOKEN_ENUM: int = 21
const TOKEN_MATCH: int = 22
const TOKEN_CASE: int = 23
const TOKEN_DEFAULT: int = 24
const TOKEN_ASYNC: int = 25
const TOKEN_AWAIT: int = 26
const TOKEN_YIELD: int = 27
const TOKEN_TRUE: int = 28
const TOKEN_FALSE: int = 29
const TOKEN_NONE: int = 30
const TOKEN_EXTERN: int = 31
const TOKEN_STRUCT: int = 32
const TOKEN_FOREIGN: int = 33
const TOKEN_INFER: int = 34
const TOKEN_TRAIN: int = 35

// Literals
const TOKEN_IDENTIFIER: int = 100
const TOKEN_NUMBER: int = 101
const TOKEN_STRING: int = 102

// Operators
const TOKEN_PLUS: int = 200
const TOKEN_MINUS: int = 201
const TOKEN_MULTIPLY: int = 202
const TOKEN_DIVIDE: int = 203
const TOKEN_MODULO: int = 204
const TOKEN_ASSIGN: int = 205
const TOKEN_EQ: int = 206
const TOKEN_NE: int = 207
const TOKEN_LT: int = 208
const TOKEN_GT: int = 209
const TOKEN_LE: int = 210
const TOKEN_GE: int = 211
const TOKEN_AND: int = 212
const TOKEN_OR: int = 213
const TOKEN_NOT: int = 214

// Delimiters
const TOKEN_LPAREN: int = 300
const TOKEN_RPAREN: int = 301
const TOKEN_LBRACE: int = 302
const TOKEN_RBRACE: int = 303
const TOKEN_LBRACKET: int = 304
const TOKEN_RBRACKET: int = 305
const TOKEN_COMMA: int = 306
const TOKEN_DOT: int = 307
const TOKEN_COLON: int = 308
const TOKEN_SEMICOLON: int = 309
const TOKEN_ARROW: int = 310
const TOKEN_FAT_ARROW: int = 311
const TOKEN_DOUBLE_COLON: int = 312
const TOKEN_DOTDOTDOT: int = 313

// Special
const TOKEN_NEWLINE: int = 400
const TOKEN_EOF: int = 401
const TOKEN_UNKNOWN: int = 402

// AST Node type constants
const NODE_PROGRAM: int = 0
const NODE_LET_STATEMENT: int = 1
const NODE_ASSIGNMENT_STATEMENT: int = 2
const NODE_FUNCTION_DEFINITION: int = 3
const NODE_IF_STATEMENT: int = 4
const NODE_FOR_STATEMENT: int = 5
const NODE_WHILE_STATEMENT: int = 6
const NODE_BREAK_STATEMENT: int = 7
const NODE_CONTINUE_STATEMENT: int = 8
const NODE_RETURN_STATEMENT: int = 9
const NODE_IMPORT_STATEMENT: int = 10
const NODE_CLASS_DEFINITION: int = 11
const NODE_EXPRESSION_STATEMENT: int = 12
const NODE_EXTERN_FN_DECLARATION: int = 13
const NODE_BINARY_EXPRESSION: int = 14
const NODE_UNARY_EXPRESSION: int = 15
const NODE_FUNCTION_CALL: int = 16
const NODE_IDENTIFIER: int = 17
const NODE_NUMBER_LITERAL: int = 18
const NODE_STRING_LITERAL: int = 19
const NODE_BOOLEAN_LITERAL: int = 20
const NODE_NONE_LITERAL: int = 21
const NODE_ARRAY_LITERAL: int = 22
const NODE_OBJECT_LITERAL: int = 23
const NODE_ARRAY_INDEX: int = 24
const NODE_STRUCT_DEFINITION: int = 25
const NODE_STRUCT_INSTANTIATION: int = 26
const NODE_FIELD_ACCESS: int = 27
const NODE_FIELD_ASSIGNMENT: int = 28
const NODE_FOREIGN_IMPORT_STATEMENT: int = 29
const NODE_INFER_EXPRESSION: int = 30
const NODE_TRAIN_EXPRESSION: int = 31

// Parser state structure
struct ParserState:
    tokens: [Token],
    position: int,
    filename: str,
    source: str,
    errors: [str]

// AST Node structure - unified representation
struct ASTNode:
    type: int,              // Node type constant
    value: str,             // For literals, identifiers, operators
    name: str,              // For named nodes (fn, class, let)
    type_annotation: str,   // Type annotation (optional)
    return_type: str,       // fn return type
    operator: str,          // For binary/unary expressions
    line: int,
    col: int,
    children: [ASTNode],    // Child nodes (statements, arguments, etc.)
    left: ASTNode,          // Binary expression left
    right: ASTNode,         // Binary expression right
    target: ASTNode,        // Assignment target, fn callee
    condition: ASTNode,     // If/while condition
    then_branch: [ASTNode], // If then branch
    else_branch: [ASTNode], // If else branch
    initializer: ASTNode,   // For loop initializer
    update: ASTNode,        // For loop update
    body: [ASTNode],        // fn/loop body
    parameters: [ASTNode],  // fn parameters
    arguments: [ASTNode],   // Call arguments
    array: ASTNode,         // Array indexing
    index: ASTNode,         // Array index
    elements: [ASTNode],    // Array literal elements
    properties: [ASTNode],  // Object literal properties
    superclass: str,        // Class superclass
    alias: str,             // Import alias
    is_variadic: bool,      // Extern fn variadic flag
    // Struct support
    fields: [ASTNode],      // Struct fields (StructFieldNode)
    struct_name: str,       // Struct name for instantiation
    field_name: str,        // Field name for field access
    field_values: [ASTNode],// Struct field values
    // Foreign import support
    language: str,          // Foreign language (python, js, rust, etc.)
    module_path: str,       // Path to foreign module
    // AI operations
    model: ASTNode,         // Model for infer/train
    input_data: ASTNode,    // Input data for infer
    epochs: ASTNode,        // Training epochs
    learning_rate: ASTNode  // Learning rate for training

// Parameter node structure
struct ParameterNode:
    name: str,
    type_annotation: str,
    line: int,
    col: int

// Create empty AST node
fn create_node(node_type: int, line: int, col: int): ASTNode
    return ASTNode:
        type: node_type,
        value: "",
        name: "",
        type_annotation: "",
        return_type: "",
        operator: "",
        line: line,
        col: col,
        children: [],
        left: null,
        right: null,
        target: null,
        condition: null,
        then_branch: [],
        else_branch: [],
        initializer: null,
        update: null,
        body: [],
        parameters: [],
        arguments: [],
        array: null,
        index: null,
        elements: [],
        properties: [],
        superclass: "",
        alias: "",
        is_variadic: false,
        // Struct support
        fields: [],
        struct_name: "",
        field_name: "",
        field_values: [],
        // Foreign import
        language: "",
        module_path: "",
        // AI operations
        model: null,
        input_data: null,
        epochs: null,
        learning_rate: null

// Create parser state
fn create_parser(tokens: [Token], filename: str, source: str): ParserState
    return ParserState:
        tokens: tokens,
        position: 0,
        filename: filename,
        source: source,
        errors: []

// ===========================================
// Parser helper functions
// ===========================================

// Get current token
fn peek_token(state: ParserState): Token
    if (state.position >= array_length(state.tokens)):
        // Return EOF token
        let last: Token = array_get(state.tokens, array_length(state.tokens) - 1)
        return Token:
            type: TOKEN_EOF,
            value: "",
            line: last.line,
            col: last.col,
            offset: last.offset
    return array_get(state.tokens, state.position)

// Get previous token
fn previous_token(state: ParserState): Token
    if (state.position <= 0):
        return peek_token(state)
    return array_get(state.tokens, state.position - 1)

// Check if current token matches type
fn check_token(state: ParserState, token_type: int): bool
    let token: Token = peek_token(state)
    return token.type == token_type

// Check if current token matches any of the given types
fn match_token_any(state: ParserState, types: [int]): bool
    let token: Token = peek_token(state)
    let i: int = 0
    while (i < array_length(types)):
        if (token.type == array_get(types, i)):
            state.position = state.position + 1
            return true
        i = i + 1
    return false

// Match single token type
fn match_token(state: ParserState, token_type: int): bool
    if (check_token(state, token_type)):
        state.position = state.position + 1
        return true
    return false

// Consume token or add error
fn consume_token(state: ParserState, token_type: int, error_msg: str): Token
    if (check_token(state, token_type)):
        let token: Token = peek_token(state)
        state.position = state.position + 1
        return token

    // Error - still consume to avoid infinite loop
    let token: Token = peek_token(state)
    state.errors = array_push(state.errors, error_msg)
    state.position = state.position + 1
    return token

// Advance to next token
fn advance_token(state: ParserState): Token
    let token: Token = peek_token(state)
    state.position = state.position + 1
    return token

// Add parser error
fn add_error(state: ParserState, message: str)
    state.errors = array_push(state.errors, message)

// Check for EOF
fn is_at_end(state: ParserState): bool
    return check_token(state, TOKEN_EOF)

// Synchronize after error - find next statement boundary
fn synchronize(state: ParserState)
    while (!is_at_end(state)):
        let prev: Token = previous_token(state)
        if (prev.type == TOKEN_SEMICOLON || prev.type == TOKEN_RBRACE):
            return

        // Check for statement-starting keywords
        let curr: Token = peek_token(state)
        if (curr.type == TOKEN_DEF || curr.type == TOKEN_FN ||
        curr.type == TOKEN_LET || curr.type == TOKEN_IF ||
        curr.type == TOKEN_WHILE || curr.type == TOKEN_FOR ||
        curr.type == TOKEN_RETURN):
            return

        advance_token(state)

// ===========================================
// Expression parsing (precedence climbing)
// ===========================================

// Parse primary expression (literals, identifiers, parenthesized)
// Parse primary expression (literals, identifiers, parenthesized)
fn parse_primary(state: ParserState) -> ASTNode {
    let token: Token = peek_token(state)

    if (match_token(state, TOKEN_INFER)) {
        let node: ASTNode = create_node(NODE_INFER_EXPRESSION, token.line, token.col)
        consume_token(state, TOKEN_LPAREN, "Expected '(' after 'infer'")
        node.model = parse_expression(state)
        consume_token(state, TOKEN_COMMA, "Expected ',' after model in infer()")
        node.input_data = parse_expression(state)
        consume_token(state, TOKEN_RPAREN, "Expected ')' after infer arguments")
        return node
    }

    if (match_token(state, TOKEN_TRAIN)) {
        let node: ASTNode = create_node(NODE_TRAIN_EXPRESSION, token.line, token.col)
        consume_token(state, TOKEN_LPAREN, "Expected '(' after 'train'")
        node.model = parse_expression(state)
        consume_token(state, TOKEN_COMMA, "Expected ',' after model in train()")
        node.input_data = parse_expression(state)

        while (match_token(state, TOKEN_COMMA)) {
            if (check_token(state, TOKEN_IDENTIFIER)) {
                let param_name: Token = peek_token(state)
                if (param_name.value == "epochs") {
                    advance_token(state)
                    consume_token(state, TOKEN_ASSIGN, "Expected '=' after 'epochs'")
                    node.epochs = parse_expression(state)
                } else if (param_name.value == "learning_rate") {
                    advance_token(state)
                    consume_token(state, TOKEN_ASSIGN, "Expected '=' after 'learning_rate'")
                    node.learning_rate = parse_expression(state)
                } else {
                    break
                }
            } else {
                break
            }
        }

        consume_token(state, TOKEN_RPAREN, "Expected ')' after train arguments")
        return node
    }

    if (match_token(state, TOKEN_IDENTIFIER)) {
        let node: ASTNode = create_node(NODE_IDENTIFIER, token.line, token.col)
        node.name = token.value
        node.value = token.value
        if (check_token(state, TOKEN_LBRACE)) {
            return parse_struct_instantiation(state, node)
        }
        return node
    }

    if (match_token(state, TOKEN_NUMBER)) {
        let node: ASTNode = create_node(NODE_NUMBER_LITERAL, token.line, token.col)
        node.value = token.value
        return node
    }

    if (match_token(state, TOKEN_STRING)) {
        let node: ASTNode = create_node(NODE_STRING_LITERAL, token.line, token.col)
        node.value = token.value
        return node
    }

    if (match_token(state, TOKEN_TRUE)) {
        let node: ASTNode = create_node(NODE_BOOLEAN_LITERAL, token.line, token.col)
        node.value = "true"
        return node
    }

    if (match_token(state, TOKEN_FALSE)) {
        let node: ASTNode = create_node(NODE_BOOLEAN_LITERAL, token.line, token.col)
        node.value = "false"
        return node
    }

    if (match_token(state, TOKEN_NONE)) {
        let node: ASTNode = create_node(NODE_NONE_LITERAL, token.line, token.col)
        return node
    }

    if (match_token(state, TOKEN_LPAREN)) {
        let expr: ASTNode = parse_expression(state)
        consume_token(state, TOKEN_RPAREN, "Expected ')' after expression")
        return expr
    }

    if (match_token(state, TOKEN_LBRACKET)) {
        let node: ASTNode = create_node(NODE_ARRAY_LITERAL, token.line, token.col)
        node.elements = []
        while (!check_token(state, TOKEN_RBRACKET) && !is_at_end(state)) {
            let elem: ASTNode = parse_expression(state)
            if (elem != null) {
                node.elements = array_push(node.elements, elem)
            }
            if (!match_token(state, TOKEN_COMMA)) {
                break
            }
        }
        consume_token(state, TOKEN_RBRACKET, "Expected ']' after array elements")
        return node
    }

    add_error(state, "Unexpected token: " + token.value)
    advance_token(state)
    return create_node(NODE_NONE_LITERAL, token.line, token.col)
}


// Parse struct instantiation: Name{field: val, field: val, ...}
fn parse_struct_instantiation(state: ParserState, name_node: ASTNode) -> ASTNode {
    let node: ASTNode = create_node(NODE_STRUCT_INSTANTIATION, name_node.line, name_node.col)
    node.struct_name = name_node.name
    node.field_values = []

    consume_token(state, TOKEN_LBRACE, "Expected ' {
        ' after struct name")

        while (!check_token(state, TOKEN_RBRACE) && !is_at_end(state)) {
            // Skip newlines
            if (match_token(state, TOKEN_NEWLINE)) {
                continue

                // Parse field: name: value
                let field_name_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected field name")
                consume_token(state, TOKEN_COLON, "Expected ':' after field name")

                let field_value: ASTNode = parse_expression(state)
                if (field_value != null) {
                    // Create a field node with name and value
                    let field_node: ASTNode = create_node(NODE_IDENTIFIER, field_name_token.line, field_name_token.col)
                    field_node.name = field_name_token.value
                    field_node.value = field_name_token.value
                    field_node.left = field_value
                    node.field_values = array_push(node.field_values, field_node)

                    // Optional comma between fields
                    match_token(state, TOKEN_COMMA)

                    if (is_at_end(state)) {
                        break

                        consume_token(state, TOKEN_RBRACE, "Expected '}' after struct fields")

                        return node

                        // Parse unary expression (!, -)
                    }
                }
            }
        }
    }
}
fn parse_unary(state: ParserState) -> ASTNode {
    if (match_token(state, TOKEN_NOT) || match_token(state, TOKEN_MINUS)) {
        let op_token: Token = previous_token(state)
        let node: ASTNode = create_node(NODE_UNARY_EXPRESSION, op_token.line, op_token.col)
        node.operator = op_token.value
        node.left = parse_unary(state)
        return node

        return parse_call(state)

        // Parse fn call and array indexing
    }
}
fn parse_call(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_primary(state)

    while (true) {
        // Array indexing: arr[index]
        if (match_token(state, TOKEN_LBRACKET)) {
            let token: Token = previous_token(state)
            let index: ASTNode = parse_expression(state)
            consume_token(state, TOKEN_RBRACKET, "Expected ']' after array index")

            let node: ASTNode = create_node(NODE_ARRAY_INDEX, token.line, token.col)
            node.array = expr
            node.index = index
            expr = node
            // fn call: func(args)
            else if (match_token(state, TOKEN_LPAREN)) {
                let token: Token = previous_token(state)
                let node: ASTNode = create_node(NODE_FUNCTION_CALL, token.line, token.col)
                node.target = expr
                node.arguments = []

                while (!check_token(state, TOKEN_RPAREN) && !is_at_end(state)) {
                    let arg: ASTNode = parse_expression(state)
                    if (arg != null) {
                        node.arguments = array_push(node.arguments, arg)

                        if (!match_token(state, TOKEN_COMMA)) {
                            break

                            consume_token(state, TOKEN_RPAREN, "Expected ')' after arguments")
                            expr = node
                            // Field access: obj.field
                            else if (match_token(state, TOKEN_DOT)) {
                                let token: Token = previous_token(state)
                                let field_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected field name after '.'")

                                let node: ASTNode = create_node(NODE_FIELD_ACCESS, token.line, token.col)
                                node.target = expr
                                node.field_name = field_token.value
                                expr = node
                                else {
                                    break

                                    return expr

                                    // Parse factor (multiplication, division, modulo)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
fn parse_factor(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_unary(state)

    while (match_token(state, TOKEN_MULTIPLY) || match_token(state, TOKEN_DIVIDE) || match_token(state, TOKEN_MODULO)) {
        let op_token: Token = previous_token(state)
        let right: ASTNode = parse_unary(state)

        let node: ASTNode = create_node(NODE_BINARY_EXPRESSION, op_token.line, op_token.col)
        node.operator = op_token.value
        node.left = expr
        node.right = right
        expr = node

        return expr

        // Parse term (addition, subtraction)
    }
}
fn parse_term(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_factor(state)

    while (match_token(state, TOKEN_PLUS) || match_token(state, TOKEN_MINUS)) {
        let op_token: Token = previous_token(state)
        let right: ASTNode = parse_factor(state)

        let node: ASTNode = create_node(NODE_BINARY_EXPRESSION, op_token.line, op_token.col)
        node.operator = op_token.value
        node.left = expr
        node.right = right
        expr = node

        return expr

        // Parse comparison (<, >, <=, >=)
    }
}
fn parse_comparison(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_term(state)

    while (match_token(state, TOKEN_LT) || match_token(state, TOKEN_GT) ||
    match_token(state, TOKEN_LE) || match_token(state, TOKEN_GE)) {
        let op_token: Token = previous_token(state)
        let right: ASTNode = parse_term(state)

        let node: ASTNode = create_node(NODE_BINARY_EXPRESSION, op_token.line, op_token.col)
        node.operator = op_token.value
        node.left = expr
        node.right = right
        expr = node

        return expr

        // Parse equality (==, !=)
    }
}
fn parse_equality(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_comparison(state)

    while (match_token(state, TOKEN_EQ) || match_token(state, TOKEN_NE)) {
        let op_token: Token = previous_token(state)
        let right: ASTNode = parse_comparison(state)

        let node: ASTNode = create_node(NODE_BINARY_EXPRESSION, op_token.line, op_token.col)
        node.operator = op_token.value
        node.left = expr
        node.right = right
        expr = node

        return expr

        // Parse logical AND (&&)
    }
}
fn parse_and(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_equality(state)

    while (match_token(state, TOKEN_AND)) {
        let op_token: Token = previous_token(state)
        let right: ASTNode = parse_equality(state)

        let node: ASTNode = create_node(NODE_BINARY_EXPRESSION, op_token.line, op_token.col)
        node.operator = "&&"
        node.left = expr
        node.right = right
        expr = node

        return expr

        // Parse logical OR (||)
    }
}
fn parse_or(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_and(state)

    while (match_token(state, TOKEN_OR)) {
        let op_token: Token = previous_token(state)
        let right: ASTNode = parse_and(state)

        let node: ASTNode = create_node(NODE_BINARY_EXPRESSION, op_token.line, op_token.col)
        node.operator = "||"
        node.left = expr
        node.right = right
        expr = node

        return expr

        // Parse assignment (=)
    }
}
fn parse_assignment(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_or(state)

    if (match_token(state, TOKEN_ASSIGN)) {
        let op_token: Token = previous_token(state)
        let value: ASTNode = parse_assignment(state)

        // Check if left side is a field access (obj.field = value)
        if (expr.type == NODE_FIELD_ACCESS) {
            let node: ASTNode = create_node(NODE_FIELD_ASSIGNMENT, expr.line, expr.col)
            node.target = expr.target
            node.field_name = expr.field_name
            node.left = value
            return node

            // Regular assignment
            let node: ASTNode = create_node(NODE_BINARY_EXPRESSION, op_token.line, op_token.col)
            node.operator = "="
            node.left = expr
            node.right = value
            return node

            return expr

            // Main expression entry point
        }
    }
}
fn parse_expression(state: ParserState) -> ASTNode {
    return parse_assignment(state)

    // ===========================================
    // Statement parsing
    // ===========================================

    // Parse block of statements
}
fn parse_block(state: ParserState) -> [ASTNode] {
    let statements: [ASTNode] = []

    while (!check_token(state, TOKEN_RBRACE) && !is_at_end(state)) {
        // Skip newlines
        if (match_token(state, TOKEN_NEWLINE)) {
            continue

            let stmt: ASTNode = parse_statement(state)
            if (stmt != null) {
                statements = array_push(statements, stmt)

                return statements

                // Parse let statement: let name: type = value
            }
        }
    }
}
fn parse_let_statement(state: ParserState) -> ASTNode {
    let name_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected variable name")

    let node: ASTNode = create_node(NODE_LET_STATEMENT, name_token.line, name_token.col)
    node.name = name_token.value

    // Optional type annotation
    if (match_token(state, TOKEN_COLON)) {
        let type_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected type annotation")
        node.type_annotation = type_token.value

        // Support generic types: List<int>, Map<string, int>
        if (match_token(state, TOKEN_LT)) {
            node.type_annotation = node.type_annotation + "<"
            while (!check_token(state, TOKEN_GT) && !is_at_end(state)) {
                if (match_token(state, TOKEN_IDENTIFIER)) {
                    node.type_annotation = node.type_annotation + previous_token(state).value
                    if (match_token(state, TOKEN_COMMA)) {
                        node.type_annotation = node.type_annotation + ", "
                        else {
                            break
                            consume_token(state, TOKEN_GT, "Expected '>' after generic type")
                            node.type_annotation = node.type_annotation + ">"

                            // Optional initializer
                            if (match_token(state, TOKEN_ASSIGN)) {
                                node.left = parse_expression(state)

                                // Optional semicolon
                                match_token(state, TOKEN_SEMICOLON)

                                return node

                                // Parse fn definition: def name(params): type { body } or fn name(params) => expr
                            }
                        }
                    }
                }
            }
        }
    }
}
fn parse_function_definition(state: ParserState) -> ASTNode {
    let name_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected fn name")

    let node: ASTNode = create_node(NODE_FUNCTION_DEFINITION, name_token.line, name_token.col)
    node.name = name_token.value
    node.parameters = []
    node.body = []

    // Parameters
    consume_token(state, TOKEN_LPAREN, "Expected '(' after fn name")

    while (!check_token(state, TOKEN_RPAREN) && !is_at_end(state)) {
        let param_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected parameter name")

        let param: ASTNode = create_node(NODE_IDENTIFIER, param_token.line, param_token.col)
        param.name = param_token.value

        // Optional type annotation
        if (match_token(state, TOKEN_COLON)) {
            let type_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected type annotation")
            param.type_annotation = type_token.value

            node.parameters = array_push(node.parameters, param)

            if (!match_token(state, TOKEN_COMMA)) {
                break

                consume_token(state, TOKEN_RPAREN, "Expected ')' after parameters")

                // Optional return type
                if (match_token(state, TOKEN_COLON) || match_token(state, TOKEN_ARROW)) {
                    let type_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected return type")
                    node.return_type = type_token.value

                    // Arrow fn body: fn add(a, b) => a + b
                    if (match_token(state, TOKEN_FAT_ARROW)) {
                        let expr: ASTNode = parse_expression(state)
                        let expr_stmt: ASTNode = create_node(NODE_EXPRESSION_STATEMENT, expr.line, expr.col)
                        expr_stmt.left = expr
                        node.body = array_push(node.body, expr_stmt)
                        match_token(state, TOKEN_SEMICOLON)
                        else {
                            // Block body
                            consume_token(state, TOKEN_LBRACE, "Expected ' {
                                ' before fn body")
                                node.body = parse_block(state)
                                consume_token(state, TOKEN_RBRACE, "Expected '}' after fn body")

                                return node

                                // Parse if statement: if condition { then } else { else }
                            }
                        }
                    }
                }
            }
        }
    }
}
fn parse_if_statement(state: ParserState) -> ASTNode {
    let token: Token = peek_token(state)

    let node: ASTNode = create_node(NODE_IF_STATEMENT, token.line, token.col)

    // Condition
    node.condition = parse_expression(state)

    // Then branch
    consume_token(state, TOKEN_LBRACE, "Expected ' {
        ' after if condition")
        node.then_branch = parse_block(state)
        consume_token(state, TOKEN_RBRACE, "Expected '}' after then branch")

        // Else branch
        if (match_token(state, TOKEN_ELSE)) {
            consume_token(state, TOKEN_LBRACE, "Expected ' {
                ' after else")
                node.else_branch = parse_block(state)
                consume_token(state, TOKEN_RBRACE, "Expected '}' after else branch")

                return node

                // Parse while statement: while condition { body }
            }
        }
    }
}
fn parse_while_statement(state: ParserState) -> ASTNode {
    let token: Token = peek_token(state)

    let node: ASTNode = create_node(NODE_WHILE_STATEMENT, token.line, token.col)

    // Condition
    node.condition = parse_expression(state)

    // Body
    consume_token(state, TOKEN_LBRACE, "Expected ' {
        ' after while condition")
        node.body = parse_block(state)
        consume_token(state, TOKEN_RBRACE, "Expected '}' after while body")

        return node

        // Parse for statement: for (init; cond; update) { body }
    }
}
fn parse_for_statement(state: ParserState) -> ASTNode {
    let token: Token = peek_token(state)

    let node: ASTNode = create_node(NODE_FOR_STATEMENT, token.line, token.col)

    // Optional parentheses
    let has_paren: bool = match_token(state, TOKEN_LPAREN)

    // Initializer
    if (!check_token(state, TOKEN_SEMICOLON)) {
        if (match_token(state, TOKEN_LET)) {
            node.initializer = parse_let_statement(state)
            else if (check_token(state, TOKEN_IDENTIFIER)) {
                // Could be let-style or expression
                let name_token: Token = advance_token(state)
                if (match_token(state, TOKEN_COLON)) {
                    // Type annotation: name: type = value
                    let type_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected type")
                    let init_node: ASTNode = create_node(NODE_LET_STATEMENT, name_token.line, name_token.col)
                    init_node.name = name_token.value
                    init_node.type_annotation = type_token.value
                    if (match_token(state, TOKEN_ASSIGN)) {
                        init_node.left = parse_expression(state)
                        node.initializer = init_node
                        else {
                            // Expression (assignment, etc.)
                            // Back up and parse as expression
                            state.position = state.position - 1
                            node.initializer = parse_expression(state)
                            else {
                                node.initializer = parse_expression(state)

                                // Semicolon after initializer
                                match_token(state, TOKEN_SEMICOLON)

                                // Condition
                                if (!check_token(state, TOKEN_SEMICOLON)) {
                                    node.condition = parse_expression(state)

                                    // Semicolon after condition
                                    match_token(state, TOKEN_SEMICOLON)

                                    // Update
                                    if (has_paren) {
                                        if (!check_token(state, TOKEN_RPAREN)) {
                                            node.update = parse_expression(state)
                                            consume_token(state, TOKEN_RPAREN, "Expected ')' after for header")
                                            else {
                                                if (!check_token(state, TOKEN_LBRACE)) {
                                                    node.update = parse_expression(state)

                                                    // Body
                                                    consume_token(state, TOKEN_LBRACE, "Expected ' {
                                                        ' before for loop body")
                                                        node.body = parse_block(state)
                                                        consume_token(state, TOKEN_RBRACE, "Expected '}' after for loop body")

                                                        return node

                                                        // Parse return statement: return value
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
fn parse_return_statement(state: ParserState) -> ASTNode {
    let token: Token = previous_token(state)

    let node: ASTNode = create_node(NODE_RETURN_STATEMENT, token.line, token.col)

    // Optional return value
    if (!check_token(state, TOKEN_SEMICOLON) && !check_token(state, TOKEN_RBRACE)) {
        node.left = parse_expression(state)

        match_token(state, TOKEN_SEMICOLON)

        return node

        // Parse break statement
    }
}
fn parse_break_statement(state: ParserState) -> ASTNode {
    let token: Token = previous_token(state)
    match_token(state, TOKEN_SEMICOLON)
    return create_node(NODE_BREAK_STATEMENT, token.line, token.col)

    // Parse continue statement
}
fn parse_continue_statement(state: ParserState) -> ASTNode {
    let token: Token = previous_token(state)
    match_token(state, TOKEN_SEMICOLON)
    return create_node(NODE_CONTINUE_STATEMENT, token.line, token.col)

    // Parse import statement: import module [as alias]
}
fn parse_import_statement(state: ParserState) -> ASTNode {
    let module_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected module name")

    let node: ASTNode = create_node(NODE_IMPORT_STATEMENT, module_token.line, module_token.col)
    node.name = module_token.value

    // Dotted access
    while (match_token(state, TOKEN_DOT)) {
        let next_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected identifier after '.'")
        node.name = node.name + "." + next_token.value

        // Optional alias
        if (match_token(state, TOKEN_AS)) {
            let alias_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected alias")
            node.alias = alias_token.value

            match_token(state, TOKEN_SEMICOLON)

            return node

            // Parse class definition: class Name [extends Super] { members }
        }
    }
}
fn parse_class_definition(state: ParserState) -> ASTNode {
    let name_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected class name")

    let node: ASTNode = create_node(NODE_CLASS_DEFINITION, name_token.line, name_token.col)
    node.name = name_token.value

    // Optional superclass
    if (match_token(state, TOKEN_EXTENDS)) {
        let super_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected superclass name")
        node.superclass = super_token.value

        // Members
        consume_token(state, TOKEN_LBRACE, "Expected ' {
            ' before class body")
            node.children = parse_block(state)
            consume_token(state, TOKEN_RBRACE, "Expected '}' after class body")

            return node

            // Parse struct definition: struct Name { field: type, field: type, ... }
        }
    }
}
fn parse_struct_definition(state: ParserState) -> ASTNode {
    let name_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected struct name")

    let node: ASTNode = create_node(NODE_STRUCT_DEFINITION, name_token.line, name_token.col)
    node.name = name_token.value
    node.fields = []

    consume_token(state, TOKEN_LBRACE, "Expected ' {
        ' before struct body")

        while (!check_token(state, TOKEN_RBRACE) && !is_at_end(state)) {
            // Skip newlines
            if (match_token(state, TOKEN_NEWLINE)) {
                continue

                // Parse field: name: type
                let field_name_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected field name")

                let field_node: ASTNode = create_node(NODE_IDENTIFIER, field_name_token.line, field_name_token.col)
                field_node.name = field_name_token.value

                // Optional type annotation
                if (match_token(state, TOKEN_COLON)) {
                    let type_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected type annotation")
                    field_node.type_annotation = type_token.value

                    node.fields = array_push(node.fields, field_node)

                    // Optional comma between fields
                    match_token(state, TOKEN_COMMA)

                    if (is_at_end(state)) {
                        break

                        consume_token(state, TOKEN_RBRACE, "Expected '}' after struct body")

                        return node

                        // Parse foreign import statement: foreign language "path" as alias
                    }
                }
            }
        }
    }
}
fn parse_foreign_import_statement(state: ParserState) -> ASTNode {
    // Parse language identifier (python, js, rust, go, c, etc.)
    let language_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected language identifier (python, js, rust, etc.)")

    let node: ASTNode = create_node(NODE_FOREIGN_IMPORT_STATEMENT, language_token.line, language_token.col)
    node.language = language_token.value

    // Parse module path (string literal)
    let path_token: Token = consume_token(state, TOKEN_STRING, "Expected module path as string literal")
    node.module_path = path_token.value

    // Parse alias (required for foreign imports)
    if (match_token(state, TOKEN_AS)) {
        let alias_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected alias name after 'as'")
        node.alias = alias_token.value
        else {
            // Generate default alias
            node.alias = "foreign_" + node.language
            add_error(state, "Foreign imports require an alias (use 'as alias_name')")

            // Optional semicolon
            match_token(state, TOKEN_SEMICOLON)

            return node

            // Parse extern fn declaration: extern fn name(params) -> type
        }
    }
}
fn parse_extern_fn(state: ParserState) -> ASTNode {
    // Expect 'fn' or 'def' after 'extern'
    if (!match_token(state, TOKEN_FN) && !match_token(state, TOKEN_DEF)) {
        add_error(state, "Expected 'fn' or 'def' after 'extern'")

        let name_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected fn name")

        let node: ASTNode = create_node(NODE_EXTERN_FN_DECLARATION, name_token.line, name_token.col)
        node.name = name_token.value
        node.parameters = []
        node.is_variadic = false

        // Parameters
        consume_token(state, TOKEN_LPAREN, "Expected '(' after fn name")

        while (!check_token(state, TOKEN_RPAREN) && !is_at_end(state)) {
            // Check for variadic marker
            if (match_token(state, TOKEN_DOTDOTDOT)) {
                node.is_variadic = true
                break

                let param_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected parameter name")
                let param: ASTNode = create_node(NODE_IDENTIFIER, param_token.line, param_token.col)
                param.name = param_token.value

                // Type annotation (required for extern)
                if (match_token(state, TOKEN_COLON)) {
                    // Handle pointer types like *char, *void
                    let type_str: str = ""
                    while (match_token(state, TOKEN_MULTIPLY)) {
                        type_str = type_str + "*"
                        let type_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected type")
                        param.type_annotation = type_str + type_token.value

                        node.parameters = array_push(node.parameters, param)

                        if (!match_token(state, TOKEN_COMMA)) {
                            break

                            consume_token(state, TOKEN_RPAREN, "Expected ')' after parameters")

                            // Return type
                            if (match_token(state, TOKEN_ARROW) || match_token(state, TOKEN_COLON)) {
                                let type_str: str = ""
                                while (match_token(state, TOKEN_MULTIPLY)) {
                                    type_str = type_str + "*"
                                    let type_token: Token = consume_token(state, TOKEN_IDENTIFIER, "Expected return type")
                                    node.return_type = type_str + type_token.value

                                    match_token(state, TOKEN_SEMICOLON)

                                    return node

                                    // Parse expression statement
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
fn parse_expression_statement(state: ParserState) -> ASTNode {
    let expr: ASTNode = parse_expression(state)

    let node: ASTNode = create_node(NODE_EXPRESSION_STATEMENT, expr.line, expr.col)
    node.left = expr

    match_token(state, TOKEN_SEMICOLON)

    return node

    // Main statement parser
}
fn parse_statement(state: ParserState) -> ASTNode {
    // Skip newlines
    while (match_token(state, TOKEN_NEWLINE)) {
        // Continue

        // Let statement
        if (match_token(state, TOKEN_LET)) {
            return parse_let_statement(state)

            // fn definition
            if (match_token(state, TOKEN_DEF) || match_token(state, TOKEN_FN)) {
                return parse_function_definition(state)

                // If statement
                if (match_token(state, TOKEN_IF)) {
                    return parse_if_statement(state)

                    // While statement
                    if (match_token(state, TOKEN_WHILE)) {
                        return parse_while_statement(state)

                        // For statement
                        if (match_token(state, TOKEN_FOR)) {
                            return parse_for_statement(state)

                            // Return statement
                            if (match_token(state, TOKEN_RETURN)) {
                                return parse_return_statement(state)

                                // Break statement
                                if (match_token(state, TOKEN_BREAK)) {
                                    return parse_break_statement(state)

                                    // Continue statement
                                    if (match_token(state, TOKEN_CONTINUE)) {
                                        return parse_continue_statement(state)

                                        // Import statement
                                        if (match_token(state, TOKEN_IMPORT)) {
                                            return parse_import_statement(state)

                                            // Foreign import statement (multi-language support)
                                            if (match_token(state, TOKEN_FOREIGN)) {
                                                return parse_foreign_import_statement(state)

                                                // Class definition
                                                if (match_token(state, TOKEN_CLASS)) {
                                                    return parse_class_definition(state)

                                                    // Struct definition
                                                    if (match_token(state, TOKEN_STRUCT)) {
                                                        return parse_struct_definition(state)

                                                        // Extern fn declaration
                                                        if (match_token(state, TOKEN_EXTERN)) {
                                                            return parse_extern_fn(state)

                                                            // Expression statement (default)
                                                            return parse_expression_statement(state)

                                                            // ===========================================
                                                            // Main parse fn
                                                            // ===========================================

                                                            // Parse program into AST
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
fn parse(state: ParserState) -> ASTNode {
    let statements: [ASTNode] = []

    // Main parse loop
    while (!is_at_end(state)) {
        // Skip newlines at top level
        if (match_token(state, TOKEN_NEWLINE)) {
            continue

            let stmt: ASTNode = parse_statement(state)
            if (stmt != null) {
                statements = array_push(statements, stmt)

                // Safety check to prevent infinite loop
                if (state.position >= array_length(state.tokens)) {
                    break

                    // Create program node
                    let node: ASTNode = create_node(NODE_PROGRAM, 1, 1)
                    node.children = statements

                    return node

                    // Convenience fn: parse source string
                }
            }
        }
    }
}
pub fn parse_source(source: str, filename: str) -> ASTNode {
    let tokens: [Token] = tokenize(source, filename)
    let state: ParserState = create_parser(tokens, filename, source)
    return parse(state)

    // Convenience fn: parse file
}
fn parse_file(filename: str) -> ASTNode {
    let source: str = file_read(filename)
    return parse_source(source, filename)

    // Get parser errors
}
fn get_parser_errors(state: ParserState) -> [str] {
    return state.errors

    // Check if parser has errors
}
fn has_parser_errors(state: ParserState) -> bool {
    return array_length(state.errors) > 0

    // ===========================================
    // AST utility functions
    // ===========================================

    // Get node type name for debugging
}
fn node_type_name(node_type: int) -> str {
    if (node_type == NODE_PROGRAM) { return "PROGRAM" }
    if (node_type == NODE_LET_STATEMENT) { return "LET_STATEMENT" }
    if (node_type == NODE_ASSIGNMENT_STATEMENT) { return "ASSIGNMENT_STATEMENT" }
    if (node_type == NODE_FUNCTION_DEFINITION) { return "FUNCTION_DEFINITION" }
    if (node_type == NODE_IF_STATEMENT) { return "IF_STATEMENT" }
    if (node_type == NODE_FOR_STATEMENT) { return "FOR_STATEMENT" }
    if (node_type == NODE_WHILE_STATEMENT) { return "WHILE_STATEMENT" }
    if (node_type == NODE_BREAK_STATEMENT) { return "BREAK_STATEMENT" }
    if (node_type == NODE_CONTINUE_STATEMENT) { return "CONTINUE_STATEMENT" }
    if (node_type == NODE_RETURN_STATEMENT) { return "RETURN_STATEMENT" }
    if (node_type == NODE_IMPORT_STATEMENT) { return "IMPORT_STATEMENT" }
    if (node_type == NODE_CLASS_DEFINITION) { return "CLASS_DEFINITION" }
    if (node_type == NODE_EXPRESSION_STATEMENT) { return "EXPRESSION_STATEMENT" }
    if (node_type == NODE_EXTERN_FN_DECLARATION) { return "EXTERN_FN_DECLARATION" }
    if (node_type == NODE_BINARY_EXPRESSION) { return "BINARY_EXPRESSION" }
    if (node_type == NODE_UNARY_EXPRESSION) { return "UNARY_EXPRESSION" }
    if (node_type == NODE_FUNCTION_CALL) { return "FUNCTION_CALL" }
    if (node_type == NODE_IDENTIFIER) { return "IDENTIFIER" }
    if (node_type == NODE_NUMBER_LITERAL) { return "NUMBER_LITERAL" }
    if (node_type == NODE_STRING_LITERAL) { return "STRING_LITERAL" }
    if (node_type == NODE_BOOLEAN_LITERAL) { return "BOOLEAN_LITERAL" }
    if (node_type == NODE_NONE_LITERAL) { return "NONE_LITERAL" }
    if (node_type == NODE_ARRAY_LITERAL) { return "ARRAY_LITERAL" }
    if (node_type == NODE_OBJECT_LITERAL) { return "OBJECT_LITERAL" }
    if (node_type == NODE_ARRAY_INDEX) { return "ARRAY_INDEX" }
    if (node_type == NODE_STRUCT_DEFINITION) { return "STRUCT_DEFINITION" }
    if (node_type == NODE_STRUCT_INSTANTIATION) { return "STRUCT_INSTANTIATION" }
    if (node_type == NODE_FIELD_ACCESS) { return "FIELD_ACCESS" }
    if (node_type == NODE_FIELD_ASSIGNMENT) { return "FIELD_ASSIGNMENT" }
    if (node_type == NODE_FOREIGN_IMPORT_STATEMENT) { return "FOREIGN_IMPORT_STATEMENT" }
    if (node_type == NODE_INFER_EXPRESSION) { return "INFER_EXPRESSION" }
    if (node_type == NODE_TRAIN_EXPRESSION) { return "TRAIN_EXPRESSION" }
    return "UNKNOWN"

    // Count statements in program
}
fn count_statements(program: ASTNode) -> int {
    if (program.type != NODE_PROGRAM) {
        return 0
        return array_length(program.children)

        // Check if node is expression type
    }
}
fn is_expression_node(node: ASTNode) -> bool {
    let t: int = node.type
    return t == NODE_BINARY_EXPRESSION || t == NODE_UNARY_EXPRESSION ||
    t == NODE_FUNCTION_CALL || t == NODE_IDENTIFIER ||
    t == NODE_NUMBER_LITERAL || t == NODE_STRING_LITERAL ||
    t == NODE_BOOLEAN_LITERAL || t == NODE_NONE_LITERAL ||
    t == NODE_ARRAY_LITERAL || t == NODE_OBJECT_LITERAL ||
    t == NODE_ARRAY_INDEX || t == NODE_FIELD_ACCESS ||
    t == NODE_STRUCT_INSTANTIATION || t == NODE_INFER_EXPRESSION ||
    t == NODE_TRAIN_EXPRESSION

    // Check if node is statement type
}
fn is_statement_node(node: ASTNode) -> bool {
    let t: int = node.type
    return t == NODE_LET_STATEMENT || t == NODE_ASSIGNMENT_STATEMENT ||
    t == NODE_FUNCTION_DEFINITION || t == NODE_IF_STATEMENT ||
    t == NODE_FOR_STATEMENT || t == NODE_WHILE_STATEMENT ||
    t == NODE_BREAK_STATEMENT || t == NODE_CONTINUE_STATEMENT ||
    t == NODE_RETURN_STATEMENT || t == NODE_IMPORT_STATEMENT ||
    t == NODE_CLASS_DEFINITION || t == NODE_EXPRESSION_STATEMENT ||
    t == NODE_EXTERN_FN_DECLARATION || t == NODE_STRUCT_DEFINITION ||
    t == NODE_FOREIGN_IMPORT_STATEMENT || t == NODE_FIELD_ASSIGNMENT

    // Get first child of node
}
fn get_first_child(node: ASTNode) -> ASTNode {
    if (array_length(node.children) > 0) {
        return array_get(node.children, 0)
        return null

        // Get last child of node
    }
}
fn get_last_child(node: ASTNode) -> ASTNode {
    let len: int = array_length(node.children)
    if (len > 0) {
        return array_get(node.children, len - 1)
        return null

        // Find all fn definitions in program
    }
}
fn find_functions(program: ASTNode) -> [ASTNode] {
    let functions: [ASTNode] = []

    if (program.type != NODE_PROGRAM) {
        return functions

        let i: int = 0
        while (i < array_length(program.children)) {
            let child: ASTNode = array_get(program.children, i)
            if (child.type == NODE_FUNCTION_DEFINITION) {
                functions = array_push(functions, child)
                i = i + 1

                return functions

                // Find all class definitions in program
            }
        }
    }
}
fn find_classes(program: ASTNode) -> [ASTNode] {
    let classes: [ASTNode] = []

    if (program.type != NODE_PROGRAM) {
        return classes

        let i: int = 0
        while (i < array_length(program.children)) {
            let child: ASTNode = array_get(program.children, i)
            if (child.type == NODE_CLASS_DEFINITION) {
                classes = array_push(classes, child)
                i = i + 1

                return classes

                // Find fn by name
            }
        }
    }
}
fn find_function(program: ASTNode, name: str) -> ASTNode {
    if (program.type != NODE_PROGRAM) {
        return null

        let i: int = 0
        while (i < array_length(program.children)) {
            let child: ASTNode = array_get(program.children, i)
            if (child.type == NODE_FUNCTION_DEFINITION && child.name == name) {
                return child
                i = i + 1

                return null

                // Find class by name
            }
        }
    }
}
fn find_class(program: ASTNode, name: str) -> ASTNode {
    if (program.type != NODE_PROGRAM) {
        return null

        let i: int = 0
        while (i < array_length(program.children)) {
            let child: ASTNode = array_get(program.children, i)
            if (child.type == NODE_CLASS_DEFINITION && child.name == name) {
                return child
                i = i + 1

                return null

                // Get parameter count of fn
            }
        }
    }
}
fn get_param_count(func: ASTNode) -> int {
    if (func.type != NODE_FUNCTION_DEFINITION) {
        return 0
        return array_length(func.parameters)

        // Get argument count of call
    }
}
fn get_arg_count(call: ASTNode) -> int {
    if (call.type != NODE_FUNCTION_CALL) {
        return 0
        return array_length(call.arguments)

        // Check if binary operator
    }
}
fn is_binary_operator(op: str) -> bool {
    return op == "+" || op == "-" || op == "*" || op == "/" || op == "%" ||
    op == "==" || op == "!=" || op == "<" || op == ">" || op == "<=" || op == ">=" ||
    op == "&&" || op == "||" || op == "="

    // Check if unary operator
}
fn is_unary_operator(op: str) -> bool {
    return op == "-" || op == "!"

    // Get operator precedence (higher = binds tighter)
}
fn get_operator_precedence(op: str) -> int {
    // Assignment (lowest)
    if (op == "=") { return 1 }
    // Logical OR
    if (op == "||") { return 2 }
    // Logical AND
    if (op == "&&") { return 3 }
    // Equality
    if (op == "==" || op == "!=") { return 4 }
    // Comparison
    if (op == "<" || op == ">" || op == "<=" || op == ">=") { return 5 }
    // Term
    if (op == "+" || op == "-") { return 6 }
    // Factor
    if (op == "*" || op == "/" || op == "%") { return 7 }
    // Unary (highest for these operators)
    return 8

    // Check if operator is right-associative
}
fn is_right_associative(op: str) -> bool {
    return op == "="

    // Simple AST to string (for debugging)
}
fn ast_to_string(node: ASTNode, indent: int) -> str {
    let prefix: str = ""
    let i: int = 0
    while (i < indent) {
        prefix = prefix + "  "
        i = i + 1

        let result: str = prefix + node_type_name(node.type)

        // Add value/name info
        if (node.name != "") {
            result = result + " " + node.name
            if (node.value != "" && node.name != node.value) {
                result = result + " " + node.value
                if (node.operator != "") {
                    result = result + " op:" + node.operator
                    if (node.type_annotation != "") {
                        result = result + " :" + node.type_annotation
                        if (node.struct_name != "") {
                            result = result + " struct:" + node.struct_name
                            if (node.field_name != "") {
                                result = result + " field:" + node.field_name
                                if (node.language != "") {
                                    result = result + " lang:" + node.language
                                    if (node.module_path != "") {
                                        result = result + " path:" + node.module_path
                                        if (node.alias != "") {
                                            result = result + " as:" + node.alias

                                            result = result + "\n"

                                            // Recursively print children
                                            if (node.left != null) {
                                                result = result + ast_to_string(node.left, indent + 1)
                                                if (node.right != null) {
                                                    result = result + ast_to_string(node.right, indent + 1)
                                                    if (node.condition != null) {
                                                        result = result + prefix + "  condition:\n"
                                                        result = result + ast_to_string(node.condition, indent + 2)
                                                        if (node.target != null) {
                                                            result = result + prefix + "  target:\n"
                                                            result = result + ast_to_string(node.target, indent + 2)
                                                            if (node.array != null) {
                                                                result = result + prefix + "  array:\n"
                                                                result = result + ast_to_string(node.array, indent + 2)
                                                                if (node.index != null) {
                                                                    result = result + prefix + "  index:\n"
                                                                    result = result + ast_to_string(node.index, indent + 2)
                                                                    // AI operations
                                                                    if (node.model != null) {
                                                                        result = result + prefix + "  model:\n"
                                                                        result = result + ast_to_string(node.model, indent + 2)
                                                                        if (node.input_data != null) {
                                                                            result = result + prefix + "  input:\n"
                                                                            result = result + ast_to_string(node.input_data, indent + 2)
                                                                            if (node.epochs != null) {
                                                                                result = result + prefix + "  epochs:\n"
                                                                                result = result + ast_to_string(node.epochs, indent + 2)
                                                                                if (node.learning_rate != null) {
                                                                                    result = result + prefix + "  learning_rate:\n"
                                                                                    result = result + ast_to_string(node.learning_rate, indent + 2)

                                                                                    // Print arrays
                                                                                    let j: int = 0
                                                                                    while (j < array_length(node.children)) {
                                                                                        result = result + ast_to_string(array_get(node.children, j), indent + 1)
                                                                                        j = j + 1

                                                                                        j = 0
                                                                                        while (j < array_length(node.body)) {
                                                                                            if (j == 0) {
                                                                                                result = result + prefix + "  body:\n"
                                                                                                result = result + ast_to_string(array_get(node.body, j), indent + 2)
                                                                                                j = j + 1

                                                                                                j = 0
                                                                                                while (j < array_length(node.then_branch)) {
                                                                                                    if (j == 0) {
                                                                                                        result = result + prefix + "  then:\n"
                                                                                                        result = result + ast_to_string(array_get(node.then_branch, j), indent + 2)
                                                                                                        j = j + 1

                                                                                                        j = 0
                                                                                                        while (j < array_length(node.else_branch)) {
                                                                                                            if (j == 0) {
                                                                                                                result = result + prefix + "  else:\n"
                                                                                                                result = result + ast_to_string(array_get(node.else_branch, j), indent + 2)
                                                                                                                j = j + 1

                                                                                                                j = 0
                                                                                                                while (j < array_length(node.parameters)) {
                                                                                                                    if (j == 0) {
                                                                                                                        result = result + prefix + "  params:\n"
                                                                                                                        let param: ASTNode = array_get(node.parameters, j)
                                                                                                                        result = result + prefix + "    " + param.name
                                                                                                                        if (param.type_annotation != "") {
                                                                                                                            result = result + ":" + param.type_annotation
                                                                                                                            result = result + "\n"
                                                                                                                            j = j + 1

                                                                                                                            j = 0
                                                                                                                            while (j < array_length(node.arguments)) {
                                                                                                                                if (j == 0) {
                                                                                                                                    result = result + prefix + "  args:\n"
                                                                                                                                    result = result + ast_to_string(array_get(node.arguments, j), indent + 2)
                                                                                                                                    j = j + 1

                                                                                                                                    j = 0
                                                                                                                                    while (j < array_length(node.elements)) {
                                                                                                                                        if (j == 0) {
                                                                                                                                            result = result + prefix + "  elements:\n"
                                                                                                                                            result = result + ast_to_string(array_get(node.elements, j), indent + 2)
                                                                                                                                            j = j + 1

                                                                                                                                            // Struct fields
                                                                                                                                            j = 0
                                                                                                                                            while (j < array_length(node.fields)) {
                                                                                                                                                if (j == 0) {
                                                                                                                                                    result = result + prefix + "  fields:\n"
                                                                                                                                                    let field: ASTNode = array_get(node.fields, j)
                                                                                                                                                    result = result + prefix + "    " + field.name
                                                                                                                                                    if (field.type_annotation != "") {
                                                                                                                                                        result = result + ":" + field.type_annotation
                                                                                                                                                        result = result + "\n"
                                                                                                                                                        j = j + 1

                                                                                                                                                        // Struct field values
                                                                                                                                                        j = 0
                                                                                                                                                        while (j < array_length(node.field_values)) {
                                                                                                                                                            if (j == 0) {
                                                                                                                                                                result = result + prefix + "  field_values:\n"
                                                                                                                                                                result = result + ast_to_string(array_get(node.field_values, j), indent + 2)
                                                                                                                                                                j = j + 1

                                                                                                                                                                return result

                                                                                                                                                                // Print AST (convenience fn)
                                                                                                                                                            }
                                                                                                                                                        }
                                                                                                                                                    }
                                                                                                                                                }
                                                                                                                                            }
                                                                                                                                        }
                                                                                                                                    }
                                                                                                                                }
                                                                                                                            }
                                                                                                                        }
                                                                                                                    }
                                                                                                                }
                                                                                                            }
                                                                                                        }
                                                                                                    }
                                                                                                }
                                                                                            }
                                                                                        }
                                                                                    }
                                                                                }
                                                                            }
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
fn print_ast(node: ASTNode) {
    print(ast_to_string(node, 0))

    // Count total nodes in AST
}
pub fn count_nodes(node: ASTNode) -> int {
    let count: int = 1

    if (node.left != null) {
        count = count + count_nodes(node.left)
        if (node.right != null) {
            count = count + count_nodes(node.right)
            if (node.condition != null) {
                count = count + count_nodes(node.condition)
                if (node.target != null) {
                    count = count + count_nodes(node.target)
                    if (node.array != null) {
                        count = count + count_nodes(node.array)
                        if (node.index != null) {
                            count = count + count_nodes(node.index)
                            if (node.initializer != null) {
                                count = count + count_nodes(node.initializer)
                                if (node.update != null) {
                                    count = count + count_nodes(node.update)
                                    // AI operations
                                    if (node.model != null) {
                                        count = count + count_nodes(node.model)
                                        if (node.input_data != null) {
                                            count = count + count_nodes(node.input_data)
                                            if (node.epochs != null) {
                                                count = count + count_nodes(node.epochs)
                                                if (node.learning_rate != null) {
                                                    count = count + count_nodes(node.learning_rate)

                                                    let i: int = 0
                                                    while (i < array_length(node.children)) {
                                                        count = count + count_nodes(array_get(node.children, i))
                                                        i = i + 1

                                                        i = 0
                                                        while (i < array_length(node.body)) {
                                                            count = count + count_nodes(array_get(node.body, i))
                                                            i = i + 1

                                                            i = 0
                                                            while (i < array_length(node.then_branch)) {
                                                                count = count + count_nodes(array_get(node.then_branch, i))
                                                                i = i + 1

                                                                i = 0
                                                                while (i < array_length(node.else_branch)) {
                                                                    count = count + count_nodes(array_get(node.else_branch, i))
                                                                    i = i + 1

                                                                    i = 0
                                                                    while (i < array_length(node.arguments)) {
                                                                        count = count + count_nodes(array_get(node.arguments, i))
                                                                        i = i + 1

                                                                        i = 0
                                                                        while (i < array_length(node.elements)) {
                                                                            count = count + count_nodes(array_get(node.elements, i))
                                                                            i = i + 1

                                                                            i = 0
                                                                            while (i < array_length(node.parameters)) {
                                                                                count = count + 1  // Parameters are simple, don't recurse
                                                                                i = i + 1

                                                                                // Struct fields
                                                                                i = 0
                                                                                while (i < array_length(node.fields)) {
                                                                                    count = count + 1  // Fields are simple
                                                                                    i = i + 1

                                                                                    // Struct field values
                                                                                    i = 0
                                                                                    while (i < array_length(node.field_values)) {
                                                                                        count = count + count_nodes(array_get(node.field_values, i))
                                                                                        i = i + 1

                                                                                        return count

                                                                                        // Get max depth of AST
                                                                                    }
                                                                                }
                                                                            }
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
fn get_ast_depth(node: ASTNode) -> int {
    let max_depth: int = 0

    if (node.left != null) {
        let d: int = get_ast_depth(node.left)
        if (d > max_depth) { max_depth = d }
        if (node.right != null) {
            let d: int = get_ast_depth(node.right)
            if (d > max_depth) { max_depth = d }
            if (node.condition != null) {
                let d: int = get_ast_depth(node.condition)
                if (d > max_depth) { max_depth = d }
                if (node.target != null) {
                    let d: int = get_ast_depth(node.target)
                    if (d > max_depth) { max_depth = d }

                    let i: int = 0
                    while (i < array_length(node.children)) {
                        let d: int = get_ast_depth(array_get(node.children, i))
                        if (d > max_depth) { max_depth = d }
                        i = i + 1

                        i = 0
                        while (i < array_length(node.body)) {
                            let d: int = get_ast_depth(array_get(node.body, i))
                            if (d > max_depth) { max_depth = d }
                            i = i + 1

                            i = 0
                            while (i < array_length(node.arguments)) {
                                let d: int = get_ast_depth(array_get(node.arguments, i))
                                if (d > max_depth) { max_depth = d }
                                i = i + 1

                                i = 0
                                while (i < array_length(node.elements)) {
                                    let d: int = get_ast_depth(array_get(node.elements, i))
                                    if (d > max_depth) { max_depth = d }
                                    i = i + 1

                                    return max_depth + 1

                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// Test main
fn main() -> int {
    print_str("Parser loaded")
    print_nl()
    return 0
}
