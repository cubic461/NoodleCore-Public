// args.nc - Command-Line Argument Parsing
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Command-line argument utilities:
// - Parse command-line arguments
// - Handle flags and options
// - Support --long-options and -s (short options)
// - Generate help text
//
// Usage:
//   use "args.nc"
//   let parser: *ArgParser = args_new("myapp", "My Application")
//   args_add_flag(parser, "verbose", "v", "Enable verbose output")
//   args_add_option(parser, "output", "o", "Output file", "output.txt")
//   let result: *ArgResult = args_parse(args)

use "string.nc"
use "collections.nc"
use "memory.nc"
use "gc.nc"

// ========================================
// ARGUMENT TYPES
// ========================================

// Argument definition
type ArgDef = struct {
    name: str,           // Long name (--name)
    short_name: str,     // Short name (-n), single char
    description: str,    // Help text
    has_value: bool,     // Does this option take a value?
    default_value: str,  // Default value for options
    required: bool,      // Is this argument required?
    is_flag: bool        // Is this a boolean flag?
}

// Argument parser
type ArgParser = struct {
    name: str,           // Program name
    description: str,    // Program description
    version: str,        // Program version
    args: *List,         // List of ArgDef
    positionals: *List,  // List of positional argument names
    gc_obj: *GCObject    // GC tracking
}

// Parse result
type ArgResult = struct {
    options: *Dict,      // Parsed options (name -> value)
    flags: *Dict,        // Parsed flags (name -> bool)
    positionals: *List,  // Positional arguments
    errors: *List,       // Parse errors
    success: bool        // Was parsing successful?
}

// ========================================
// PARSER CREATION
// ========================================

// Create new argument parser
fn args_new(name: str, description: str): *ArgParser {
    let gc_obj: *GCObject = gc_alloc(56, null, false)
    if gc_obj == null {
        return null
    }
    
    let parser: *ArgParser = gc_obj.data as *ArgParser
    
    parser.name = name
    parser.description = description
    parser.version = "1.0.0"
    parser.args = list_new(8)
    parser.positionals = list_new(8)
    parser.gc_obj = gc_obj
    
    if parser.args == null || parser.positionals == null {
        if parser.args != null {
            list_free(parser.args)
        }
        if parser.positionals != null {
            list_free(parser.positionals)
        }
        gc_release(gc_obj)
        return null
    }
    
    // Add built-in help flag
    args_add_flag(parser, "help", "h", "Show this help message")
    
    // Add built-in version flag
    args_add_flag(parser, "version", "V", "Show version information")
    
    return parser
}

// Set version string
fn args_set_version(parser: *ArgParser, version: str): void {
    if parser != null {
        parser.version = version
    }
}

// ========================================
// ARGUMENT DEFINITION
// ========================================

// Add boolean flag
fn args_add_flag(parser: *ArgParser, name: str, short_name: str, description: str): bool {
    if parser == null || name == null {
        return false
    }
    
    let def: *ArgDef = alloc(56) as *ArgDef
    if def == null {
        return false
    }
    
    def.name = name
    def.short_name = short_name
    def.description = description
    def.has_value = false
    def.default_value = ""
    def.required = false
    def.is_flag = true
    
    return list_append(parser.args, def as *void)
}

// Add option with value
fn args_add_option(parser: *ArgParser, name: str, short_name: str, description: str, default_value: str): bool {
    if parser == null || name == null {
        return false
    }
    
    let def: *ArgDef = alloc(56) as *ArgDef
    if def == null {
        return false
    }
    
    def.name = name
    def.short_name = short_name
    def.description = description
    def.has_value = true
    def.default_value = default_value
    def.required = false
    def.is_flag = false
    
    return list_append(parser.args, def as *void)
}

// Add required option
fn args_add_required(parser: *ArgParser, name: str, short_name: str, description: str): bool {
    if parser == null || name == null {
        return false
    }
    
    let def: *ArgDef = alloc(56) as *ArgDef
    if def == null {
        return false
    }
    
    def.name = name
    def.short_name = short_name
    def.description = description
    def.has_value = true
    def.default_value = ""
    def.required = true
    def.is_flag = false
    
    return list_append(parser.args, def as *void)
}

// Add positional argument
fn args_add_positional(parser: *ArgParser, name: str): bool {
    if parser == null || name == null {
        return false
    }
    
    return list_append(parser.positionals, name as *void)
}

// ========================================
// PARSING
// ========================================

// Parse arguments (list of strings)
fn args_parse(parser: *ArgParser, args: *List): *ArgResult {
    if parser == null || args == null {
        return null
    }
    
    // Create result
    let result: *ArgResult = alloc(56) as *ArgResult
    if result == null {
        return null
    }
    
    result.options = dict_new()
    result.flags = dict_new()
    result.positionals = list_new(8)
    result.errors = list_new(8)
    result.success = true
    
    if result.options == null || result.flags == null || result.positionals == null || result.errors == null {
        if result.options != null {
            dict_free(result.options)
        }
        if result.flags != null {
            dict_free(result.flags)
        }
        if result.positionals != null {
            list_free(result.positionals)
        }
        if result.errors != null {
            list_free(result.errors)
        }
        free(result as *void)
        return null
    }
    
    // Initialize flags to false and options to defaults
    args_init_defaults(parser, result)
    
    // Parse arguments
    let i: int64 = 1  // Skip program name
    let positional_idx: int64 = 0
    
    while i < list_len(args) {
        let arg: str = list_get(args, i) as str
        
        if string_starts_with(arg, "--") {
            // Long option
            i = args_parse_long_option(parser, result, args, i)
        } else if string_starts_with(arg, "-") && string_len(arg) > 1 {
            // Short option(s)
            i = args_parse_short_options(parser, result, args, i)
        } else {
            // Positional argument
            list_append(result.positionals, arg as *void)
            positional_idx = positional_idx + 1
        }
        
        i = i + 1
    }
    
    // Check required options
    args_check_required(parser, result)
    
    // Check for help flag
    let help: bool = dict_get(result.flags, "help" as *void) as bool
    if help {
        result.success = false  // Help requested, don't continue
    }
    
    // Check for version flag
    let version: bool = dict_get(result.flags, "version" as *void) as bool
    if version {
        result.success = false
    }
    
    return result
}

// Initialize defaults
fn args_init_defaults(parser: *ArgParser, result: *ArgResult): void {
    let i: int64 = 0
    while i < list_len(parser.args) {
        let def: *ArgDef = list_get(parser.args, i) as *ArgDef
        
        if def.is_flag {
            dict_put(result.flags, def.name as *void, false as *void)
        } else if def.has_value {
            dict_put(result.options, def.name as *void, def.default_value as *void)
        }
        
        i = i + 1
    }
}

// Parse long option (--name or --name=value)
fn args_parse_long_option(parser: *ArgParser, result: *ArgResult, args: *List, idx: int64): int64 {
    let arg: str = list_get(args, idx) as str
    let opt_str: str = string_substring(arg, 2, string_len(arg))  // Remove --
    
    // Check for = sign
    let eq_pos: int64 = string_find(opt_str, "=")
    let name: str = ""
    let value: str = ""
    
    if eq_pos > 0 {
        name = string_substring(opt_str, 0, eq_pos)
        value = string_substring(opt_str, eq_pos + 1, string_len(opt_str))
    } else {
        name = opt_str
    }
    
    // Find definition
    let def: *ArgDef = args_find_def_by_name(parser, name)
    if def == null {
        args_add_error(result, string_concat("Unknown option: --", name))
        return idx
    }
    
    if def.is_flag {
        dict_put(result.flags, def.name as *void, true as *void)
    } else if def.has_value {
        if string_len(value) == 0 {
            // Get value from next argument
            if idx + 1 < list_len(args) {
                let next: str = list_get(args, idx + 1) as str
                if !string_starts_with(next, "-") {
                    value = next
                    idx = idx + 1
                }
            }
        }
        
        if string_len(value) == 0 && def.required {
            args_add_error(result, string_concat("Option requires value: --", name))
        } else {
            dict_put(result.options, def.name as *void, value as *void)
        }
    }
    
    return idx
}

// Parse short options (-a or -abc)
fn args_parse_short_options(parser: *ArgParser, result: *ArgResult, args: *List, idx: int64): int64 {
    let arg: str = list_get(args, idx) as str
    let opts: str = string_substring(arg, 1, string_len(arg))  // Remove -
    
    let i: int64 = 0
    while i < string_len(opts) {
        let char: str = string_char_at(opts, i)
        let def: *ArgDef = args_find_def_by_short(parser, char)
        
        if def == null {
            args_add_error(result, string_concat("Unknown option: -", char))
            i = i + 1
            continue
        }
        
        if def.is_flag {
            dict_put(result.flags, def.name as *void, true as *void)
            i = i + 1
        } else if def.has_value {
            // Get value from rest of this arg or next arg
            let value: str = ""
            
            if i + 1 < string_len(opts) {
                // Rest of this argument is the value
                value = string_substring(opts, i + 1, string_len(opts))
                i = string_len(opts)  // Done with this arg
            } else if idx + 1 < list_len(args) {
                // Next argument is the value
                let next: str = list_get(args, idx + 1) as str
                if !string_starts_with(next, "-") {
                    value = next
                    idx = idx + 1
                }
            }
            
            if string_len(value) == 0 && def.required {
                args_add_error(result, string_concat("Option requires value: -", char))
            } else {
                dict_put(result.options, def.name as *void, value as *void)
            }
            
            i = i + 1
        }
    }
    
    return idx
}

// Check required options
fn args_check_required(parser: *ArgParser, result: *ArgResult): void {
    let i: int64 = 0
    while i < list_len(parser.args) {
        let def: *ArgDef = list_get(parser.args, i) as *ArgDef
        
        if def.required && def.has_value {
            let value: *void = dict_get(result.options, def.name as *void)
            if value == null {
                args_add_error(result, string_concat("Required option missing: --", def.name))
                result.success = false
            }
        }
        
        i = i + 1
    }
}

// Add error message
fn args_add_error(result: *ArgResult, message: str): void {
    if result != null && result.errors != null {
        list_append(result.errors, message as *void)
        result.success = false
    }
}

// Find definition by name
fn args_find_def_by_name(parser: *ArgParser, name: str): *ArgDef {
    let i: int64 = 0
    while i < list_len(parser.args) {
        let def: *ArgDef = list_get(parser.args, i) as *ArgDef
        if string_equals(def.name, name) {
            return def
        }
        i = i + 1
    }
    return null
}

// Find definition by short name
fn args_find_def_by_short(parser: *ArgParser, short: str): *ArgDef {
    let i: int64 = 0
    while i < list_len(parser.args) {
        let def: *ArgDef = list_get(parser.args, i) as *ArgDef
        if string_equals(def.short_name, short) {
            return def
        }
        i = i + 1
    }
    return null
}

// ========================================
// RESULT ACCESS
// ========================================

// Get option value
fn args_get_option(result: *ArgResult, name: str): str {
    if result == null || name == null {
        return ""
    }
    return dict_get(result.options, name as *void) as str
}

// Get option value with default
fn args_get_option_or_default(result: *ArgResult, name: str, default: str): str {
    let value: str = args_get_option(result, name)
    if value == null || string_len(value) == 0 {
        return default
    }
    return value
}

// Check if flag is set
fn args_get_flag(result: *ArgResult, name: str): bool {
    if result == null || name == null {
        return false
    }
    return dict_get(result.flags, name as *void) as bool
}

// Get positional argument
fn args_get_positional(result: *ArgResult, index: int64): str {
    if result == null || index < 0 || index >= list_len(result.positionals) {
        return ""
    }
    return list_get(result.positionals, index) as str
}

// Get positional count
fn args_positional_count(result: *ArgResult): int64 {
    if result == null {
        return 0
    }
    return list_len(result.positionals)
}

// ========================================
// HELP GENERATION
// ========================================

// Generate help text
fn args_help(parser: *ArgParser): str {
    if parser == null {
        return ""
    }
    
    let help: str = ""
    
    // Usage line
    help = string_concat(help, "Usage: ")
    help = string_concat(help, parser.name)
    help = string_concat(help, " [OPTIONS]")
    
    if list_len(parser.positionals) > 0 {
        let i: int64 = 0
        while i < list_len(parser.positionals) {
            let name: str = list_get(parser.positionals, i) as str
            help = string_concat(help, " <")
            help = string_concat(help, name)
            help = string_concat(help, ">")
            i = i + 1
        }
    }
    
    help = string_concat(help, "\n\n")
    
    // Description
    help = string_concat(help, parser.description)
    help = string_concat(help, "\n\n")
    
    // Options
    help = string_concat(help, "Options:\n")
    
    let i: int64 = 0
    while i < list_len(parser.args) {
        let def: *ArgDef = list_get(parser.args, i) as *ArgDef
        
        help = string_concat(help, "  ")
        
        // Short option
        if string_len(def.short_name) > 0 {
            help = string_concat(help, "-")
            help = string_concat(help, def.short_name)
            help = string_concat(help, ", ")
        } else {
            help = string_concat(help, "    ")
        }
        
        // Long option
        help = string_concat(help, "--")
        help = string_concat(help, def.name)
        
        if def.has_value {
            help = string_concat(help, " <value>")
        }
        
        help = string_concat(help, "\n      ")
        help = string_concat(help, def.description)
        
        if def.has_value && string_len(def.default_value) > 0 {
            help = string_concat(help, " (default: ")
            help = string_concat(help, def.default_value)
            help = string_concat(help, ")")
        }
        
        help = string_concat(help, "\n")
        
        i = i + 1
    }
    
    return help
}

// Get version string
fn args_version(parser: *ArgParser): str {
    if parser == null {
        return ""
    }
    // NOO-3455: was `return ..(parser.name, " ")` gevolgd door een dode regel met een
    // niet-gedeclareerde `return_value`; bedoeling = "<name> <version>".
    return string_concat(parser.name, string_concat(" ", parser.version))
}

// Print help
fn args_print_help(parser: *ArgParser): void {
    let help: str = args_help(parser)
    __builtin_print(help)
}

// Print version
fn args_print_version(parser: *ArgParser): void {
    let version: str = args_version(parser)
    __builtin_print(version)
    __builtin_print("\n")
}

// ========================================
// CLEANUP
// ========================================

// Free argument parser
fn args_free(parser: *ArgParser): void {
    if parser == null {
        return
    }
    
    // Free argument definitions
    if parser.args != null {
        let i: int64 = 0
        while i < list_len(parser.args) {
            let def: *ArgDef = list_get(parser.args, i) as *ArgDef
            if def != null {
                free(def as *void)
            }
            i = i + 1
        }
        list_free(parser.args)
    }
    
    if parser.positionals != null {
        list_free(parser.positionals)
    }
    
    if parser.gc_obj != null {
        gc_release(parser.gc_obj)
    }
}

// Free parse result
fn args_result_free(result: *ArgResult): void {
    if result == null {
        return
    }
    
    if result.options != null {
        dict_free(result.options)
    }
    
    if result.flags != null {
        dict_free(result.flags)
    }
    
    if result.positionals != null {
        list_free(result.positionals)
    }
    
    if result.errors != null {
        list_free(result.errors)
    }
    
    free(result as *void)
}
