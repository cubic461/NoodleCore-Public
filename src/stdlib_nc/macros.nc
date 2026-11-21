// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// macros.nc - Macro system for NoodleCore
// Ported from macros.py 2026-03-11

// Macro definition
type Macro = struct {
    name: string,
    params: list,
    body: any,
    expand_fn: function
}

// Macro registry
let _macros = {}

// Define a new macro
pub fn define(name: string, params: list, expand_fn: function) -> Macro {
    let m = Macro {
        name: name,
        params: params,
        body: none,
        expand_fn: expand_fn
    }
    _macros[name] = m
    return m
}

// Define syntax macro (pattern-based)
pub fn define_syntax(name: string, pattern: any, template: any) -> Macro {
    let expand_fn = fn(args: list, env: dict) -> any {
        // Bind pattern to args
        let bindings = match.value(args, pattern)
        if !bindings.matched {
            panic("Macro pattern match failed: " + name)
        }
        // Substitute bindings in template
        return substitute(template, bindings.bindings)
    }
    
    return define(name, [], expand_fn)
}

// Get macro by name
pub fn get(name: string) -> Macro {
    if _macros.has(name) {
        return _macros[name]
    }
    return none
}

// Check if name is a macro
pub fn is_macro(name: string) -> bool {
    return _macros.has(name)
}

// Expand a macro call
pub fn expand(name: string, args: list, env: dict) -> any {
    let m = get(name)
    if m == none {
        panic("Unknown macro: " + name)
    }
    return m.expand_fn(args, env)
}

// Expand macro once (no recursion)
pub fn expand_once(name: string, args: list, env: dict) -> any {
    let m = get(name)
    if m == none {
        return args
    }
    return m.expand_fn(args, env)
}

// Fully expand (recursive until no more macros)
pub fn expand_all(expr: any, env: dict) -> any {
    if is_list(expr) && expr.length() > 0 && is_string(expr[0]) {
        let name = expr[0]
        if is_macro(name) {
            let expanded = expand(name, expr[1:], env)
            return expand_all(expanded, env)
        }
    }
    
    // Recursively expand sub-expressions
    if is_list(expr) {
        let result = []
        for elem in expr {
            result.append(expand_all(elem, env))
        }
        return result
    }
    
    return expr
}

// Substitute bindings in template
fn substitute(template: any, bindings: dict) -> any {
    if is_string(template) {
        if bindings.has(template) {
            return bindings.get(template)
        }
        return template
    }
    
    if is_list(template) {
        let result = []
        for elem in template {
            result.append(substitute(elem, bindings))
        }
        return result
    }
    
    if is_dict(template) {
        let result = {}
        for key in template.keys() {
            result[key] = substitute(template[key], bindings)
        }
        return result
    }
    
    return template
}

// Built-in macros

// defmacro - define a macro at runtime
pub fn builtin_defmacro() -> Macro {
    return define("defmacro", ["name", "params", "body"], 
        fn(args: list, env: dict) -> any {
            let name = args[0]
            let params = args[1]
            let body = args[2]
            return define_syntax(name, params, body)
        }
    )
}

// when - conditional macro
pub fn builtin_when() -> Macro {
    return define("when", ["condition", "body"],
        fn(args: list, env: dict) -> any {
            return ["if", args[0], args[1], ["none"]]
        }
    )
}

// unless - negated conditional
pub fn builtin_unless() -> Macro {
    return define("unless", ["condition", "body"],
        fn(args: list, env: dict) -> any {
            return ["if", ["not", args[0]], args[1], ["none"]]
        }
    )
}

// cond - multiple conditions
pub fn builtin_cond() -> Macro {
    return define("cond", ["cases"],
        fn(args: list, env: dict) -> any {
            let result = ["none"]
            for i in range(args.length() - 1, -1, -1) {
                let case_arr = args[i]
                result = ["if", case_arr[0], case_arr[1], result]
            }
            return result
        }
    )
}

// let* - sequential bindings
pub fn builtin_let_star() -> Macro {
    return define("let*", ["bindings", "body"],
        fn(args: list, env: dict) -> any {
            let bindings = args[0]
            let body = args[1]
            let result = body
            for i in range(bindings.length() - 1, -1, -1) {
                let binding = bindings[i]
                result = ["let", binding[0], binding[1], result]
            }
            return result
        }
    )
}

// Initialize built-in macros
pub fn init_builtins() -> int {
    builtin_defmacro()
    builtin_when()
    builtin_unless()
    builtin_cond()
    builtin_let_star()
    return 5
}

// List all macros
pub fn list_all() -> list {
    return _macros.keys().to_list()
}

// Clear all macros
pub fn clear() -> int {
    _macros = {}
    return 0
}

// Test function
pub fn test() -> int {
    // Test define
    let m = define("double", ["x"],
        fn(args: list, env: dict) -> any {
            return ["mul", args[0], 2]
        }
    )
    assert(is_macro("double"), "macros.define failed")
    
    // Test expand
    let expanded = expand("double", [5], {})
    assert(expanded[0] == "mul" && expanded[1] == 5 && expanded[2] == 2, "macros.expand failed")
    
    // Test when macro
    init_builtins()
    let when_expanded = expand("when", [["eq", "x", 1], ["print", "one"]], {})
    assert(when_expanded[0] == "if", "macros.when failed")
    
    print("[OK] macros.nc tests passed")
    return 8
}