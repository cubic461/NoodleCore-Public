// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// repl.nc - NoodleCore REPL (Read-Eval-Print-Loop)
// Simplified port from repl.py (45KB)
// Created: 2026-03-05

include "errors.nc"
include "collections.nc"
include "type_inference.nc"
include "typecheck.nc"
include "compiler.nc"

// ==================== REPL RESULT ====================

struct REPLResult {
    success: bool
    output: string
    error: string
    variables: Dict<string, Type>
}

fn repl_result_ok(out: string, vars: Dict<string, Type>) -> REPLResult {
    let r: REPLResult
    r.success = true
    r.output = out
    r.error = ""
    r.variables = vars
    return r
}

fn repl_result_error(err: string) -> REPLResult {
    let r: REPLResult
    r.success = false
    r.output = ""
    r.error = err
    r.variables = dict_new<string, Type>()
    return r
}

// ==================== REPL STATE ====================

struct REPLState {
    variables: Dict<string, Type>
    functions: Dict<string, FunctionInfo>
    running: bool
    prompt: string
    history: List<string>
}

fn repl_state_new() -> REPLState {
    let s: REPLState
    s.variables = dict_new<string, Type>()
    s.functions = dict_new<string, FunctionInfo>()
    s.running = true
    s.prompt = "noodle> "
    s.history = list_new(8)
    return s
}

// ==================== REPL CORE ====================

fn repl_print_welcome() {
    print("NoodleCore REPL v1.0")
    print("Type 'help' for commands, 'exit' to quit")
    print("")
}

fn repl_print_help() {
    print("Commands:")
    print("  help     - Show this help")
    print("  exit     - Exit REPL")
    print("  clear    - Clear screen")
    print("  vars     - Show variables")
    print("  funcs    - Show functions")
    print("  reset    - Reset REPL state")
    print("")
    print("Examples:")
    print("  let x = 42")
    print("  let y = x + 8")
    print("  print(y)")
    print("  fn add(a, b) { return a + b }")
    print("")
}

fn repl_handle_command(state: REPLState, cmd: string) -> bool {
    if cmd == "exit" or cmd == "quit" {
        state.running = false
        return true
    }
    
    if cmd == "help" {
        repl_print_help()
        return true
    }
    
    if cmd == "clear" {
        print("\x1b[2J\x1b[H")
        return true
    }
    
    if cmd == "vars" {
        print("Variables:")
        let keys = dict_keys(state.variables)
        let i = 0
        while i < list_len(keys) {
            let k = list_get(keys, i)
            let v = dict_get(state.variables, k)
            print("  " + k + " : " + type_to_string(v))
            i = i + 1
        }
        return true
    }
    
    if cmd == "funcs" {
        print("Functions:")
        let keys = dict_keys(state.functions)
        let i = 0
        while i < list_len(keys) {
            let k = list_get(keys, i)
            let v = dict_get(state.functions, k)
            print("  " + k + " : " + function_type_to_string(v.type_obj))
            i = i + 1
        }
        return true
    }
    
    if cmd == "reset" {
        state.variables = dict_new<string, Type>()
        state.functions = dict_new<string, FunctionInfo>()
        print("REPL state reset")
        return true
    }
    
    return false
}

fn repl_evaluate(state: REPLState, input: string) -> REPLResult {
    // Simplified evaluation - just parse and check types
    
    // Check for let statement
    if string_starts_with(input, "let ") {
        let rest = string_substring(input, 4, string_len(input))   // NOO-3455: end-argument ontbrak (arity 3)
        let eq_pos = string_find(rest, " = ")
        
        if eq_pos >= 0 {
            let name = string_substring(rest, 0, eq_pos)
            let value_str = string_substring(rest, eq_pos + 3, string_len(rest))   // NOO-3455: end-argument ontbrak
            
            // Infer type (simplified)
            let t = INT_TYPE
            if string_contains(value_str, ".") {
                t = FLOAT_TYPE
            }
            if string_contains(value_str, "\"") {
                t = STRING_TYPE
            }
            if value_str == "true" or value_str == "false" {
                t = BOOL_TYPE
            }
            
            dict_set(state.variables, name, t)
            return repl_result_ok(name + " : " + type_to_string(t), state.variables)
        }
    }
    
    // Check for print statement
    if string_starts_with(input, "print(") {
        let arg = string_substring(input, 6, string_len(input) - 7)
        return repl_result_ok(arg, state.variables)
    }
    
    // Check for expression
    if string_contains(input, "+") or string_contains(input, "-") or 
       string_contains(input, "*") or string_contains(input, "/") {
        return repl_result_ok("<expression result>", state.variables)
    }
    
    return repl_result_error("Unknown expression: " + input)
}

fn repl_run(state: REPLState) {
    repl_print_welcome()
    
    while state.running {
        print(state.prompt)
        let input = read_line()
        
        if string_len(input) == 0 {
            continue
        }
        
        // Add to history
        list_push(state.history, input)
        
        // Check for commands
        if repl_handle_command(state, input) {
            continue
        }
        
        // Evaluate
        let result = repl_evaluate(state, input)
        
        if result.success {
            print(result.output)
        } else {
            print("Error: " + result.error)
        }
    }
    
    print("Goodbye!")
}

// ==================== HELPER FUNCTIONS ====================

fn read_line() -> string {
    // Placeholder - would read from stdin
    return ""
}

pub fn string_starts_with(s: string, prefix: string) -> bool {
    if string_len(prefix) > string_len(s) {
        return false
    }
    let i = 0
    while i < string_len(prefix) {
        if string_char_at(s, i) != string_char_at(prefix, i) {
            return false
        }
        i = i + 1
    }
    return true
}

pub fn string_contains(s: string, substr: string) -> bool {
    // Placeholder
    return false
}

pub fn string_find(s: string, substr: string) -> int {
    // Placeholder
    return -1
}

pub fn string_substring(s: string, start: int, end: int) -> string {
    // Placeholder
    return ""
}

fn function_type_to_string(t: FunctionType) -> string {
    // Placeholder
    return "fn"
}

// ==================== MAIN ====================

fn main() {
    let state = repl_state_new()
    repl_run(state)
}
