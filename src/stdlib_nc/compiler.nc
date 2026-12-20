#!/usr/bin/env noodle
// Noodle Lang::Compiler - compiler.nc
// Copyright (c) 2025 Michael van Erp. All rights reserved.
//
// DEEL 1 - Bytecode Instruction Set
//
// Compacte, expliciete bytecode met vaste semantiek voor NoodleCore.
// Deze compiler transformeert AST naar bytecode.

// ============================================================================
// DEEL 1: OPCODE CONSTANTS
// ============================================================================

// Stack & Data operations
let OP_PUSH_CONST = 0      // Push constant op stack (operand: constant_index)
let OP_LOAD = 1            // Load variable (operand: var_id)
let OP_STORE = 2           // Store to variable (operand: var_id)
let OP_POP = 3             // Pop top of stack

// Rekenkunde (Scalar of SIMD)
let OP_ADD = 10            // Add top two values (scalar or vector)
let OP_SUB = 11            // Subtract top two values
let OP_MUL = 12            // Multiply top two values
let OP_DIV = 13            // Divide top two values
let OP_MOD = 14            // Modulo

// Comparison
let OP_EQ = 20             // Equal comparison
let OP_NE = 21             // Not equal comparison
let OP_LT = 22             // Less than
let OP_GT = 23             // Greater than
let OP_LE = 24             // Less than or equal
let OP_GE = 25             // Greater than or equal

// Logical
let OP_AND = 30            // Logical AND
let OP_OR = 31             // Logical OR
let OP_NOT = 32            // Logical NOT

// Control Flow
let OP_JUMP = 100          // Unconditional jump (operand: offset)
let OP_JUMP_IF_TRUE = 101  // Jump if top of stack is true
let OP_JUMP_IF_FALSE = 102 // Jump if top of stack is false

// Functies
let OP_CALL = 110          // Call function (operand: func_id)
let OP_RET = 111           // Return from function

// Arrays & Vectors
let OP_ARRAY_CREATE = 120  // Create array from stack elements
let OP_VECTOR_ADD = 121    // Vector addition (SIMD)
let OP_VECTOR_SUB = 122    // Vector subtraction (SIMD)
let OP_VECTOR_MUL = 123    // Vector multiplication (scalar or element-wise)
let OP_VECTOR_DOT = 124    // Vector dot product
let OP_ARRAY_SET = 125     // Set array element: arr[index] = value
let OP_ARRAY_GET = 126     // Get array element: arr[index]

// String Methods
let OP_STR_SPLIT = 130         // Split string by separator
let OP_STR_TRIM = 131          // Remove leading/trailing whitespace
let OP_STR_UPPER = 132         // Convert to uppercase
let OP_STR_LOWER = 133         // Convert to lowercase
let OP_STR_CONTAINS = 134      // Check if contains substring
let OP_STR_STARTS_WITH = 135   // Check if starts with prefix
let OP_STR_ENDS_WITH = 136     // Check if ends with suffix
let OP_STR_REPLACE = 137       // Replace all occurrences
let OP_STR_SUBSTRING = 138     // Extract substring
let OP_METHOD_CALL = 139       // Generic method call

// ============================================================================
// DEEL 2: DATA STRUCTURES
// ============================================================================

// BytecodeChunk - Container voor gecompileerde bytecode
struct BytecodeChunk {
    code: [int],        // Lijst van opcodes en operanden
    constants: [int],   // Constant pool voor literals
    lines: [int]        // Line numbers voor debugging
}

// Compiler - Houdt compilatie state bij
struct Compiler {
    chunk: BytecodeChunk,   // Het resultaat van compilatie
    locals: [str],          // Lokale variabelen
    current_line: int,      // Huidige regelnummer
    errors: [str],          // Compilatiefouten
    scope_depth: int        // Scope nesting depth
}

// Label - Voor jump targets
struct Label {
    name: str,              // Label naam
    position: int,          // Positie in bytecode
    pending_jumps: [int]    // Lijst van jump indices die nog gepatched moeten worden
}

// FunctionInfo - Metadata voor een functie
struct FunctionInfo {
    name: str,              // Functie naam
    param_count: int,       // Aantal parameters
    entry_point: int,       // Bytecode offset van functie start
    locals: [str]           // Lijst van lokale variabelen
}

// AST Node types (voor referentie)
let NODE_NUMBER = 0
let NODE_STRING = 1
let NODE_BOOL = 2
let NODE_IDENTIFIER = 3
let NODE_BINARY = 4
let NODE_UNARY = 5
let NODE_ASSIGNMENT = 6
let NODE_CALL = 7
let NODE_IF = 8
let NODE_WHILE = 9
let NODE_FOR = 10
let NODE_FUNCTION = 11
let NODE_RETURN = 12
let NODE_BLOCK = 13
let NODE_ARRAY = 14
let NODE_STRUCT = 15
let NODE_MEMBER = 16
let NODE_INDEX = 17
let NODE_LET = 18
let NODE_MUT = 19
let NODE_MATCH = 20

// ============================================================================
// DEEL 3: HELPER FUNCTIES
// ============================================================================

// Maak een nieuwe BytecodeChunk
function make_chunk(): BytecodeChunk {
    return BytecodeChunk{
        code: [],
        constants: [],
        lines: []
    }
}

// Maak een nieuwe Compiler
function make_compiler(): Compiler {
    return Compiler{
        chunk: make_chunk(),
        locals: [],
        current_line: 0,
        errors: [],
        scope_depth: 0
    }
}

// Voeg opcode toe aan chunk (zonder operand)
function emit_opcode(c: Compiler, opcode: int) {
    c.chunk.code.push(opcode)
    c.chunk.lines.push(c.current_line)
}

// Voeg opcode met operand toe aan chunk
function emit_opcode_operand(c: Compiler, opcode: int, operand: int) {
    c.chunk.code.push(opcode)
    c.chunk.code.push(operand)
    c.chunk.lines.push(c.current_line)
    c.chunk.lines.push(c.current_line)
}

// Voeg constant toe aan constant pool, return index
function add_constant(c: Compiler, value: int): int {
    let idx = 0
    let found = false
    
    // Check of constant al bestaat
    for i in range(0, len(c.chunk.constants)) {
        if c.chunk.constants[i] == value {
            idx = i
            found = true
        }
    }
    
    if not found {
        c.chunk.constants.push(value)
        idx = len(c.chunk.constants) - 1
    }
    
    return idx
}

// Voeg string constant toe
function add_string_constant(c: Compiler, value: str): int {
    // Strings worden opgeslagen als hash values
    let hash = 0
    for i in range(0, len(value)) {
        hash = hash * 31 + value[i]
    }
    return add_constant(c, hash)
}

// Zoek lokale variabele, return index of -1
function resolve_local(c: Compiler, name: str): int {
    for i in range(0, len(c.locals)) {
        if c.locals[i] == name {
            return i
        }
    }
    return -1
}

// Declare nieuwe lokale variabele
function declare_local(c: Compiler, name: str): int {
    let existing = resolve_local(c, name)
    if existing >= 0 {
        return existing
    }
    
    c.locals.push(name)
    return len(c.locals) - 1
}

// ============================================================================
// DEEL 4: EXPRESSION COMPILATION
// ============================================================================

// Compileer een nummer literal
function compile_number(c: Compiler, value: int) {
    let const_idx = add_constant(c, value)
    emit_opcode_operand(c, OP_PUSH_CONST, const_idx)
}

// Compileer een string literal
function compile_string(c: Compiler, value: str) {
    let const_idx = add_string_constant(c, value)
    emit_opcode_operand(c, OP_PUSH_CONST, const_idx)
}

// Compileer een boolean literal
function compile_bool(c: Compiler, value: bool) {
    let const_idx = add_constant(c, value ? 1 : 0)
    emit_opcode_operand(c, OP_PUSH_CONST, const_idx)
}

// Compileer een identifier (variable reference)
function compile_identifier(c: Compiler, name: str) {
    let local_idx = resolve_local(c, name)
    
    if local_idx >= 0 {
        emit_opcode_operand(c, OP_LOAD, local_idx)
    } else {
        // Zoek in globals of error
        c.errors.push("Undefined variable: " + name)
        emit_opcode_operand(c, OP_LOAD, 0)
    }
}

// Compileer een binary expression
function compile_binary(c: Compiler, left: int, operator: str, right: int) {
    // Compileer linker operand (recursief)
    // Note: left bevat node type, echte implementatie zou node moeten ontvangen
    
    // Compileer rechter operand (recursief)
    
    // Emit de operator
    if operator == "+" {
        emit_opcode(c, OP_ADD)
    } else if operator == "-" {
        emit_opcode(c, OP_SUB)
    } else if operator == "*" {
        emit_opcode(c, OP_MUL)
    } else if operator == "/" {
        emit_opcode(c, OP_DIV)
    } else if operator == "%" {
        emit_opcode(c, OP_MOD)
    } else if operator == "==" {
        emit_opcode(c, OP_EQ)
    } else if operator == "!=" {
        emit_opcode(c, OP_NE)
    } else if operator == "<" {
        emit_opcode(c, OP_LT)
    } else if operator == ">" {
        emit_opcode(c, OP_GT)
    } else if operator == "<=" {
        emit_opcode(c, OP_LE)
    } else if operator == ">=" {
        emit_opcode(c, OP_GE)
    } else if operator == "and" {
        emit_opcode(c, OP_AND)
    } else if operator == "or" {
        emit_opcode(c, OP_OR)
    } else {
        c.errors.push("Unknown operator: " + operator)
    }
}

// Compileer een unary expression
function compile_unary(c: Compiler, operator: str, operand: int) {
    // Compileer operand (recursief)
    
    if operator == "-" {
        // Negate: 0 - value
        let zero_idx = add_constant(c, 0)
        emit_opcode_operand(c, OP_PUSH_CONST, zero_idx)
        emit_opcode(c, OP_SUB)
    } else if operator == "not" {
        emit_opcode(c, OP_NOT)
    } else {
        c.errors.push("Unknown unary operator: " + operator)
    }
}

// Compileer een assignment expression
function compile_assignment(c: Compiler, name: str, value_node: int) {
    // Compileer de waarde expressie (recursief)
    
    // Store in lokale variabele
    let local_idx = resolve_local(c, name)
    
    if local_idx < 0 {
        // Nieuwe variabele, declareer eerst
        local_idx = declare_local(c, name)
    }
    
    emit_opcode_operand(c, OP_STORE, local_idx)
}

// ============================================================================
// DEEL 5: CONTROL FLOW COMPILATION
// ============================================================================

// (NOO-3455: forward-declaratie compile_node verwijderd — dode code, werd
// nergens aangeroepen (alle verwijzingen zitten in comments) en de body-loze
// `function`-vorm is geen geldige NC-declaratie.)

// Compileer een if statement
function compile_if(c: Compiler, condition: int, then_branch: int, else_branch: int) {
    // Compileer condition
    // compile_node(c, condition)
    
    // Jump if false naar else of end
    let else_jump_idx = len(c.chunk.code)
    emit_opcode_operand(c, OP_JUMP_IF_FALSE, 0)  // Placeholder
    
    // Compileer then branch
    // compile_node(c, then_branch)
    
    if else_branch != 0 {
        // Jump over else
        let end_jump_idx = len(c.chunk.code)
        emit_opcode_operand(c, OP_JUMP, 0)  // Placeholder
        
        // Patch else jump
        let else_start = len(c.chunk.code)
        c.chunk.code[else_jump_idx + 1] = else_start - else_jump_idx
        
        // Compileer else branch
        // compile_node(c, else_branch)
        
        // Patch end jump
        let end_pos = len(c.chunk.code)
        c.chunk.code[end_jump_idx + 1] = end_pos - end_jump_idx
    } else {
        // Geen else, patch jump naar hier
        let end_pos = len(c.chunk.code)
        c.chunk.code[else_jump_idx + 1] = end_pos - else_jump_idx
    }
}

// Compileer een while loop
function compile_while(c: Compiler, condition: int, body: int) {
    let loop_start = len(c.chunk.code)
    
    // Compileer condition
    // compile_node(c, condition)
    
    // Jump if false naar end
    let exit_jump_idx = len(c.chunk.code)
    emit_opcode_operand(c, OP_JUMP_IF_FALSE, 0)  // Placeholder
    
    // Compileer body
    // compile_node(c, body)
    
    // Jump terug naar start
    emit_opcode_operand(c, OP_JUMP, loop_start - len(c.chunk.code) - 2)
    
    // Patch exit jump
    let exit_pos = len(c.chunk.code)
    c.chunk.code[exit_jump_idx + 1] = exit_pos - exit_jump_idx
}

// Compileer een for loop
function compile_for(c: Compiler, var_name: str, start: int, end: int, step: int, body: int) {
    // Begin nieuwe scope
    c.scope_depth = c.scope_depth + 1
    
    // Declareer loop variabele
    let var_idx = declare_local(c, var_name)
    
    // Compileer start waarde
    // compile_node(c, start)
    emit_opcode_operand(c, OP_STORE, var_idx)
    
    let loop_start = len(c.chunk.code)
    
    // Compileer end waarde en vergelijk
    // compile_node(c, end)
    emit_opcode_operand(c, OP_LOAD, var_idx)
    emit_opcode(c, OP_LT)
    
    // Jump if false naar exit
    let exit_jump_idx = len(c.chunk.code)
    emit_opcode_operand(c, OP_JUMP_IF_FALSE, 0)  // Placeholder
    
    // Compileer body
    // compile_node(c, body)
    
    // Increment
    emit_opcode_operand(c, OP_LOAD, var_idx)
    if step != 0 {
        // compile_node(c, step)
    } else {
        let one_idx = add_constant(c, 1)
        emit_opcode_operand(c, OP_PUSH_CONST, one_idx)
    }
    emit_opcode(c, OP_ADD)
    emit_opcode_operand(c, OP_STORE, var_idx)
    
    // Jump terug naar start
    emit_opcode_operand(c, OP_JUMP, loop_start - len(c.chunk.code) - 2)
    
    // Patch exit jump
    let exit_pos = len(c.chunk.code)
    c.chunk.code[exit_jump_idx + 1] = exit_pos - exit_jump_idx
    
    // Einde scope
    c.scope_depth = c.scope_depth - 1
}

// ============================================================================
// DEEL 6: FUNCTION COMPILATION
// ============================================================================

// Compileer een function call
function compile_call(c: Compiler, callee: int, arguments: [int]) {
    // Compileer arguments (right to left)
    let i = len(arguments) - 1
    while i >= 0 {
        // compile_node(c, arguments[i])
        i = i - 1
    }
    
    // Compileer callee
    // compile_node(c, callee)
    
    // Emit CALL met argument count
    emit_opcode_operand(c, OP_CALL, len(arguments))
}

// Compileer een function declaration
function compile_function_decl(c: Compiler, name: str, params: [str], body: int) {
    // Begin nieuwe scope
    c.scope_depth = c.scope_depth + 1
    
    // Sla huidige state op
    let saved_locals = c.locals
    
    // Reset locals voor functie scope
    c.locals = []
    
    // Declareer parameters als locals
    for i in range(0, len(params)) {
        declare_local(c, params[i])
    }
    
    // Compileer body
    // compile_node(c, body)
    
    // Implicit return als nodig
    if len(c.chunk.code) == 0 or c.chunk.code[len(c.chunk.code) - 2] != OP_RET {
        let zero_idx = add_constant(c, 0)
        emit_opcode_operand(c, OP_PUSH_CONST, zero_idx)
        emit_opcode(c, OP_RET)
    }
    
    // Herstel state
    c.locals = saved_locals
    c.scope_depth = c.scope_depth - 1
}

// Compileer een return statement
function compile_return(c: Compiler, value: int) {
    if value != 0 {
        // compile_node(c, value)
    } else {
        // Implicit nil return
        let nil_idx = add_constant(c, 0)
        emit_opcode_operand(c, OP_PUSH_CONST, nil_idx)
    }
    
    emit_opcode(c, OP_RET)
}

// ============================================================================
// DEEL 7: ARRAY EN STRUCT COMPILATION
// ============================================================================

// Compileer een array literal
function compile_array(c: Compiler, elements: [int]) {
    // Compileer alle elementen
    for i in range(0, len(elements)) {
        // compile_node(c, elements[i])
    }
    
    // Maak array met element count
    emit_opcode_operand(c, OP_ARRAY_CREATE, len(elements))
}

// Compileer array index access
function compile_index_access(c: Compiler, array: int, index: int) {
    // compile_node(c, array)
    // compile_node(c, index)
    emit_opcode(c, OP_ARRAY_GET)
}

// Compileer array index assignment
function compile_index_assign(c: Compiler, array: int, index: int, value: int) {
    // compile_node(c, array)
    // compile_node(c, index)
    // compile_node(c, value)
    emit_opcode(c, OP_ARRAY_SET)
}

// ============================================================================
// DEEL 8: MAIN COMPILATION DISPATCH
// ============================================================================

// Compileer een AST node
function compile_node(c: Compiler, node: int) {
    // In een echte implementatie zou node een struct zijn
    // Hier gebruiken we integers als placeholders
    
    let node_type = node  // Placeholder
    
    if node_type == NODE_NUMBER {
        // compile_number(c, node.value)
    } else if node_type == NODE_STRING {
        // compile_string(c, node.value)
    } else if node_type == NODE_BOOL {
        // compile_bool(c, node.value)
    } else if node_type == NODE_IDENTIFIER {
        // compile_identifier(c, node.name)
    } else if node_type == NODE_BINARY {
        // compile_binary(c, node.left, node.operator, node.right)
    } else if node_type == NODE_UNARY {
        // compile_unary(c, node.operator, node.operand)
    } else if node_type == NODE_ASSIGNMENT {
        // compile_assignment(c, node.name, node.value)
    } else if node_type == NODE_CALL {
        // compile_call(c, node.callee, node.arguments)
    } else if node_type == NODE_IF {
        // compile_if(c, node.condition, node.then, node.else)
    } else if node_type == NODE_WHILE {
        // compile_while(c, node.condition, node.body)
    } else if node_type == NODE_FOR {
        // compile_for(c, node.var, node.start, node.end, node.step, node.body)
    } else if node_type == NODE_FUNCTION {
        // compile_function_decl(c, node.name, node.params, node.body)
    } else if node_type == NODE_RETURN {
        // compile_return(c, node.value)
    } else if node_type == NODE_ARRAY {
        // compile_array(c, node.elements)
    } else if node_type == NODE_INDEX {
        // compile_index_access(c, node.array, node.index)
    } else if node_type == NODE_BLOCK {
        // Compileer alle statements in block
        // for stmt in node.statements {
        //     compile_node(c, stmt)
        // }
    } else {
        c.errors.push("Unknown node type: " + node_type)
    }
}

// ============================================================================
// DEEL 9: MAIN COMPILE FUNCTIE
// ============================================================================

// Hoofd compilatie functie
function compile(ast: int): BytecodeChunk {
    let c = make_compiler()
    
    // Compileer de AST
    compile_node(c, ast)
    
    // Emit eindpunt
    emit_opcode(c, OP_RET)
    
    // Check voor errors
    if len(c.errors) > 0 {
        // Log errors
        print("Compilation errors:")
        for i in range(0, len(c.errors)) {
            print("  " + c.errors[i])
        }
    }
    
    return c.chunk
}

// Compileer meerdere statements
function compile_statements(c: Compiler, statements: [int]) {
    for i in range(0, len(statements)) {
        compile_node(c, statements[i])
    }
}

// ============================================================================
// DEEL 10: OPTIMIZATION PASSES
// ============================================================================

// Constant folding pass
function fold_constants(chunk: BytecodeChunk): BytecodeChunk {
    let optimized = make_chunk()
    let i = 0
    
    while i < len(chunk.code) {
        let opcode = chunk.code[i]
        
        // Check voor foldable operations
        if opcode == OP_ADD or opcode == OP_SUB or opcode == OP_MUL or opcode == OP_DIV {
            // Check of vorige twee instructies PUSH_CONST zijn
            if len(optimized.code) >= 4 {
                let prev1_op = optimized.code[len(optimized.code) - 4]
                let prev1_val = optimized.code[len(optimized.code) - 3]
                let prev2_op = optimized.code[len(optimized.code) - 2]
                let prev2_val = optimized.code[len(optimized.code) - 1]
                
                if prev1_op == OP_PUSH_CONST and prev2_op == OP_PUSH_CONST {
                    // Fold!
                    let val1 = optimized.constants[prev1_val]
                    let val2 = optimized.constants[prev2_val]
                    let result = 0
                    
                    if opcode == OP_ADD {
                        result = val1 + val2
                    } else if opcode == OP_SUB {
                        result = val1 - val2
                    } else if opcode == OP_MUL {
                        result = val1 * val2
                    } else if opcode == OP_DIV {
                        result = val1 / val2
                    }
                    
                    // Verwijder vorige twee PUSH_CONSTs
                    optimized.code.pop()
                    optimized.code.pop()
                    optimized.code.pop()
                    optimized.code.pop()
                    
                    // Voeg folded result toe
                    let const_idx = add_constant_helper(optimized, result)
                    optimized.code.push(OP_PUSH_CONST)
                    optimized.code.push(const_idx)
                    
                    i = i + 1
                    continue
                }
            }
        }
        
        // Kopieer instructie
        optimized.code.push(opcode)
        
        // Kopieer operand als nodig
        if has_operand(opcode) {
            i = i + 1
            optimized.code.push(chunk.code[i])
        }
        
        i = i + 1
    }
    
    // Kopieer constants
    for j in range(0, len(chunk.constants)) {
        optimized.constants.push(chunk.constants[j])
    }
    
    return optimized
}

// Helper voor constant toevoegen
function add_constant_helper(chunk: BytecodeChunk, value: int): int {
    for i in range(0, len(chunk.constants)) {
        if chunk.constants[i] == value {
            return i
        }
    }
    
    chunk.constants.push(value)
    return len(chunk.constants) - 1
}

// Check of opcode een operand heeft
function has_operand(opcode: int): bool {
    return opcode == OP_PUSH_CONST or
           opcode == OP_LOAD or
           opcode == OP_STORE or
           opcode == OP_JUMP or
           opcode == OP_JUMP_IF_TRUE or
           opcode == OP_JUMP_IF_FALSE or
           opcode == OP_CALL or
           opcode == OP_ARRAY_CREATE
}

// Dead code elimination pass
function eliminate_dead_code(chunk: BytecodeChunk): BytecodeChunk {
    let optimized = make_chunk()
    let i = 0
    let seen_return = false
    
    while i < len(chunk.code) {
        if seen_return {
            // Skip code na return
            if has_operand(chunk.code[i]) {
                i = i + 1
            }
            i = i + 1
            continue
        }
        
        let opcode = chunk.code[i]
        optimized.code.push(opcode)
        
        if has_operand(opcode) {
            i = i + 1
            optimized.code.push(chunk.code[i])
        }
        
        if opcode == OP_RET {
            seen_return = true
        }
        
        i = i + 1
    }
    
    // Kopieer constants
    for j in range(0, len(chunk.constants)) {
        optimized.constants.push(chunk.constants[j])
    }
    
    return optimized
}

// ============================================================================
// DEEL 11: BYTECODE DUMP EN DEBUGGING
// ============================================================================

// Converteer opcode naar string naam
function opcode_to_string(opcode: int): str {
    if opcode == OP_PUSH_CONST { return "PUSH_CONST" }
    if opcode == OP_LOAD { return "LOAD" }
    if opcode == OP_STORE { return "STORE" }
    if opcode == OP_POP { return "POP" }
    if opcode == OP_ADD { return "ADD" }
    if opcode == OP_SUB { return "SUB" }
    if opcode == OP_MUL { return "MUL" }
    if opcode == OP_DIV { return "DIV" }
    if opcode == OP_MOD { return "MOD" }
    if opcode == OP_EQ { return "EQ" }
    if opcode == OP_NE { return "NE" }
    if opcode == OP_LT { return "LT" }
    if opcode == OP_GT { return "GT" }
    if opcode == OP_LE { return "LE" }
    if opcode == OP_GE { return "GE" }
    if opcode == OP_AND { return "AND" }
    if opcode == OP_OR { return "OR" }
    if opcode == OP_NOT { return "NOT" }
    if opcode == OP_JUMP { return "JUMP" }
    if opcode == OP_JUMP_IF_TRUE { return "JUMP_IF_TRUE" }
    if opcode == OP_JUMP_IF_FALSE { return "JUMP_IF_FALSE" }
    if opcode == OP_CALL { return "CALL" }
    if opcode == OP_RET { return "RET" }
    if opcode == OP_ARRAY_CREATE { return "ARRAY_CREATE" }
    if opcode == OP_ARRAY_GET { return "ARRAY_GET" }
    if opcode == OP_ARRAY_SET { return "ARRAY_SET" }
    return "UNKNOWN"
}

// Dump bytecode chunk naar string
function dump_chunk(chunk: BytecodeChunk): str {
    let result = "=== BYTECODE DUMP ===\n"
    result = result + "Constants: " + len(chunk.constants) + "\n"
    result = result + "Instructions:\n"
    
    let i = 0
    while i < len(chunk.code) {
        let opcode = chunk.code[i]
        let opcode_name = opcode_to_string(opcode)
        result = result + "  " + i + ": " + opcode_name
        
        if has_operand(opcode) {
            i = i + 1
            let operand = chunk.code[i]
            result = result + " " + operand
            
            if opcode == OP_PUSH_CONST and operand < len(chunk.constants) {
                result = result + " (" + chunk.constants[operand] + ")"
            }
        }
        
        result = result + "\n"
        i = i + 1
    }
    
    return result
}

// ============================================================================
// DEEL 12: LABEL MANAGEMENT
// ============================================================================

// Label manager voor jump patching
struct LabelManager {
    labels: [Label],
    label_count: int
}

// Maak nieuwe label manager
function make_label_manager(): LabelManager {
    return LabelManager{
        labels: [],
        label_count: 0
    }
}

// Definieer label op huidige positie
function define_label(lm: LabelManager, name: str, position: int) {
    let label = Label{
        name: name,
        position: position,
        pending_jumps: []
    }
    lm.labels.push(label)
    lm.label_count = lm.label_count + 1
}

// Registreer pending jump
function add_pending_jump(lm: LabelManager, label_name: str, jump_pos: int) {
    for i in range(0, len(lm.labels)) {
        if lm.labels[i].name == label_name {
            lm.labels[i].pending_jumps.push(jump_pos)
            return
        }
    }
    
    // Label bestaat nog niet, maak forward reference
    let label = Label{
        name: label_name,
        position: -1,
        pending_jumps: [jump_pos]
    }
    lm.labels.push(label)
    lm.label_count = lm.label_count + 1
}

// Patch alle jumps
function patch_jumps(lm: LabelManager, code: [int]) {
    for i in range(0, len(lm.labels)) {
        let label = lm.labels[i]
        
        if label.position < 0 {
            print("Error: Undefined label: " + label.name)
            continue
        }
        
        // Patch alle pending jumps naar dit label
        for j in range(0, len(label.pending_jumps)) {
            let jump_pos = label.pending_jumps[j]
            let offset = label.position - jump_pos
            code[jump_pos + 1] = offset
        }
    }
}

// ============================================================================
// DEEL 13: MODULE LEVEL EXPORTS
// ============================================================================

// Exporteer functies voor gebruik door andere modules
// In NoodleCore zou dit via een module systeem gaan

// Public API:
// - compile(ast: int): BytecodeChunk
// - make_chunk(): BytecodeChunk
// - make_compiler(): Compiler
// - dump_chunk(chunk: BytecodeChunk): str
// - fold_constants(chunk: BytecodeChunk): BytecodeChunk
// - eliminate_dead_code(chunk: BytecodeChunk): BytecodeChunk

// ============================================================================
// EINDE COMPILER.NC
// ============================================================================
