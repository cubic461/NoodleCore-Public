// __init__.nc - NoodleCore Standard Library Entry Point
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// This module provides the main entry point for the stdlib.
// Import this module to get access to all standard library functionality.

// ========================================
// VERSION INFO
// ========================================

let STDLIB_VERSION_MAJOR: int64 = 1
let STDLIB_VERSION_MINOR: int64 = 0
let STDLIB_VERSION_PATCH: int64 = 0
let STDLIB_VERSION_STRING: *int8 = "1.0.0"
let STDLIB_NAME: *int8 = "Noodle Standard Library"

// ========================================
// MODULE REGISTRY
// ========================================

// Module info structure
type ModuleInfo = struct {
    name: *int8,
    version: *int8,
    description: *int8,
    is_loaded: bool
}

// List of available modules
let STDLIB_MODULES: int64 = 50

// ========================================
// MODULE LIST
// ========================================

// Core modules - always available
// io.nc - Input/output operations
// string.nc - String manipulation
// math.nc - Mathematical functions
// collections.nc - List, Dict, Set data structures
// memory.nc - Memory management
// types.nc - Type system utilities

// Data processing modules
// json.nc - JSON parsing and serialization
// csv.nc - CSV file handling
// xml.nc - XML parsing (future)
// yaml.nc - YAML parsing
// toml.nc - TOML parsing
// ini.nc - INI file handling

// Network modules
// http.nc - HTTP client/server
// net.nc - Network utilities

// File system modules
// file.nc - File operations
// path.nc - Path manipulation

// Time modules
// time.nc - Time utilities
// datetime.nc - Date and time manipulation

// Crypto modules
// crypto.nc - Cryptography utilities
// random.nc - Random number generation

// Concurrency modules
// thread.nc - Threading
// async_runtime.nc - Async runtime

// Utility modules
// args.nc - Command-line arguments
// env.nc - Environment variables
// log.nc - Logging
// errors.nc - Error handling
// format.nc - String formatting
// uuid.nc - UUID generation

// Data structure modules
// array.nc - Array utilities
// stack.nc - Stack data structure
// queue.nc - Queue data structure
// tree.nc - Tree data structure
// cache.nc - Caching utilities

// Compiler/VM modules
// lexer.nc - Lexer
// parser.nc - Parser
// compiler.nc - Compiler
// vm.nc - Virtual machine
// interpreter.nc - Interpreter

// Advanced modules
// tensor.nc - Tensor operations
// simd.nc - SIMD operations
// jit_compiler.nc - JIT compilation
// ffi.nc - Foreign function interface

// ========================================
// INITIALIZATION
// ========================================

// Initialize the standard library
fn stdlib_init(): int64 {
    // This function can be called to perform any
    // necessary initialization for the stdlib
    return 0
}

// Get stdlib version as string
fn stdlib_version(): *int8 {
    return STDLIB_VERSION_STRING
}

// Get stdlib name
fn stdlib_name(): *int8 {
    return STDLIB_NAME
}

// Get stdlib version components
fn stdlib_version_major(): int64 {
    return STDLIB_VERSION_MAJOR
}

fn stdlib_version_minor(): int64 {
    return STDLIB_VERSION_MINOR
}

fn stdlib_version_patch(): int64 {
    return STDLIB_VERSION_PATCH
}

// Check if version is at least given version
fn stdlib_version_at_least(major: int64, minor: int64, patch: int64): bool {
    if STDLIB_VERSION_MAJOR > major {
        return true
    }
    if STDLIB_VERSION_MAJOR < major {
        return false
    }
    // Major equal
    if STDLIB_VERSION_MINOR > minor {
        return true
    }
    if STDLIB_VERSION_MINOR < minor {
        return false
    }
    // Minor equal
    return STDLIB_VERSION_PATCH >= patch
}

// ========================================
// MODULE LOADING HELPERS
// ========================================

// Check if a module is available
fn stdlib_has_module(name: *int8): bool {
    // Check for known modules
    if string_equals(name, "io") { return true }
    if string_equals(name, "string") { return true }
    if string_equals(name, "math") { return true }
    if string_equals(name, "collections") { return true }
    if string_equals(name, "memory") { return true }
    if string_equals(name, "types") { return true }
    if string_equals(name, "json") { return true }
    if string_equals(name, "csv") { return true }
    if string_equals(name, "yaml") { return true }
    if string_equals(name, "toml") { return true }
    if string_equals(name, "ini") { return true }
    if string_equals(name, "http") { return true }
    if string_equals(name, "net") { return true }
    if string_equals(name, "file") { return true }
    if string_equals(name, "path") { return true }
    if string_equals(name, "time") { return true }
    if string_equals(name, "datetime") { return true }
    if string_equals(name, "crypto") { return true }
    if string_equals(name, "random") { return true }
    if string_equals(name, "thread") { return true }
    if string_equals(name, "async_runtime") { return true }
    if string_equals(name, "args") { return true }
    if string_equals(name, "env") { return true }
    if string_equals(name, "log") { return true }
    if string_equals(name, "errors") { return true }
    if string_equals(name, "format") { return true }
    if string_equals(name, "uuid") { return true }
    if string_equals(name, "array") { return true }
    if string_equals(name, "stack") { return true }
    if string_equals(name, "queue") { return true }
    if string_equals(name, "tree") { return true }
    if string_equals(name, "cache") { return true }
    if string_equals(name, "lexer") { return true }
    if string_equals(name, "parser") { return true }
    if string_equals(name, "compiler") { return true }
    if string_equals(name, "vm") { return true }
    if string_equals(name, "interpreter") { return true }
    if string_equals(name, "tensor") { return true }
    if string_equals(name, "simd") { return true }
    if string_equals(name, "jit_compiler") { return true }
    if string_equals(name, "ffi") { return true }
    if string_equals(name, "memoization") { return true }
    if string_equals(name, "gc") { return true }
    if string_equals(name, "regex") { return true }
    
    return false
}

// String equality helper
pub fn string_equals(a: *int8, b: *int8): bool {
    if a == null || b == null {
        return false
    }
    
    let i: int64 = 0
    while a[i] != 0 && b[i] != 0 {
        if a[i] != b[i] {
            return false
        }
        i = i + 1
    }
    
    return a[i] == 0 && b[i] == 0
}

// ========================================
// UTILITY FUNCTIONS
// ========================================

// Print stdlib info
fn stdlib_print_info(): void {
    __builtin_print("Noodle Standard Library v")
    __builtin_print(STDLIB_VERSION_STRING)
    __builtin_print("\n")
    __builtin_print("Available modules: io, string, math, collections, memory, types, ")
    __builtin_print("json, csv, yaml, toml, ini, http, net, file, path, time, datetime, ")
    __builtin_print("crypto, random, thread, async_runtime, args, env, log, errors, ")
    __builtin_print("format, uuid, array, stack, queue, tree, cache, lexer, parser, ")
    __builtin_print("compiler, vm, interpreter, tensor, simd, jit_compiler, ffi, ")
    __builtin_print("memoization, gc, regex\n")
}

// Built-in function declarations
extern fn __builtin_print(s: *int8): void
