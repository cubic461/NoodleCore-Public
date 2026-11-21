// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// argparse.nc - Advanced argument parser
// Provides a more Python-argparse-like interface for command-line parsing

module argparse;

// Argument types
pub enum ArgType {
    String,
    Int,
    Float,
    Bool,
    List,
    File,
    Directory,
    Path,
}

// Action types for arguments
pub enum Action {
    Store,           // Store the value (default)
    StoreConst,      // Store a constant value
    StoreTrue,       // Store True
    StoreFalse,      // Store False
    Append,          // Append to a list
    AppendConst,     // Append a constant to a list
    Count,           // Count occurrences
    Help,            // Show help and exit
    Version,         // Show version and exit
}

// Nargs specification
pub enum Nargs {
    None,            // No argument
    One,             // Exactly one argument
    Optional,        // Zero or one argument (represented as "?")
    ZeroOrMore,      // Zero or more arguments (represented as "*")
    OneOrMore,       // One or more arguments (represented as "+")
    Exact(int),      // Exact number of arguments
}

// Argument definition
pub struct Argument {
    pub name: string;              // Destination name (for result)
    pub flags: list<string>;        // Command-line flags (e.g., ["-f", "--file"])
    pub help: string;              // Help text
    pub metavar: string;           // Placeholder in usage
    pub default: any;              // Default value
    pub type: ArgType;             // Expected type
    pub action: Action;            // What to do when argument is found
    pub nargs: Nargs;              // Number of arguments
    pub required: bool;            // Whether argument is required
    pub choices: list<string>;     // Allowed values
    pub const_value: any;          // Constant value for StoreConst/AppendConst
    pub hidden: bool;              // Hide from help
}

// Subcommand definition
pub struct Subcommand {
    pub name: string;              // Command name
    pub help: string;              // Help text
    pub aliases: list<string>;     // Alternative names
    pub arguments: list<Argument>; // Subcommand-specific arguments
    pub description: string;       // Longer description
}

// Parser configuration
pub struct ParserConfig {
    pub prog: string;              // Program name
    pub description: string;       // Program description
    pub epilog: string;            // Text after help
    pub version: string;           // Version string
    pub add_help: bool;            // Add -h/--help automatically
    pub allow_abbrev: bool;        // Allow abbreviated long options
    pub fromfile_prefix: string;   // Prefix for reading args from file
    pub argument_default: any;     // Default for all arguments
    pub conflict_handler: string;  // How to handle conflicts ("error", "resolve")
}

// Parse result
pub struct ParseResult {
    pub args: map<string, any>;    // Parsed arguments
    pub remaining: list<string>;   // Unparsed positional arguments
    pub command: string;           // Subcommand name (if any)
    pub command_args: map<string, any>; // Subcommand arguments
    pub success: bool;             // Whether parsing succeeded
    pub error: string;             // Error message (if failed)
}

// Parser state
private let arguments: list<Argument> = [];
private let subcommands: list<Subcommand> = [];
private let config: ParserConfig;
private let groups: list<string> = [];

// Create a new parser
pub fn new_parser(prog: string = "", description: string = ""): void {
    arguments = [];
    subcommands = [];
    groups = [];
    config = ParserConfig {
        prog: prog,
        description: description,
        epilog: "",
        version: "1.0.0",
        add_help: true,
        allow_abbrev: true,
        fromfile_prefix: "@",
        argument_default: null,
        conflict_handler: "error",
    };
}

// Configure the parser
pub fn configure(options: map<string, any>): void {
    if options.has("prog") { config.prog = options["prog"] as string; }
    if options.has("description") { config.description = options["description"] as string; }
    if options.has("epilog") { config.epilog = options["epilog"] as string; }
    if options.has("version") { config.version = options["version"] as string; }
    if options.has("add_help") { config.add_help = options["add_help"] as bool; }
    if options.has("allow_abbrev") { config.allow_abbrev = options["allow_abbrev"] as bool; }
    if options.has("fromfile_prefix") { config.fromfile_prefix = options["fromfile_prefix"] as string; }
    if options.has("argument_default") { config.argument_default = options["argument_default"]; }
    if options.has("conflict_handler") { config.conflict_handler = options["conflict_handler"] as string; }
}

// Add an argument
pub fn add_argument(flags: list<string>, options: map<string, any> = {}): Argument {
    let name = "";
    let is_positional = true;
    
    // Determine name from flags
    for flag in flags {
        if flag.starts_with("--") {
            name = flag.__slice(2).replace("-", "_");
            is_positional = false;
            break;
        } else if flag.starts_with("-") {
            name = flag.__slice(1);
            if name.len() > 1 {
                name = name.replace("-", "_");
            }
            is_positional = false;
        }
    }
    
    // If no flags or positional, use first flag as name
    if name == "" and flags.len() > 0 {
        name = flags[0].replace("-", "_");
    }
    
    let arg = Argument {
        name: name,
        flags: flags,
        help: options.get("help", "") as string,
        metavar: options.get("metavar", "") as string,
        default: options.get("default", config.argument_default),
        type: options.get("type", ArgType::String) as ArgType,
        action: options.get("action", Action::Store) as Action,
        nargs: options.get("nargs", if is_positional { Nargs::One } else { Nargs::None }) as Nargs,
        required: options.get("required", is_positional) as bool,
        choices: options.get("choices", []) as list<string>,
        const_value: options.get("const", null),
        hidden: options.get("hidden", false) as bool,
    };
    
    // Set metavar based on name if not specified
    if arg.metavar == "" {
        arg.metavar = arg.name.to_upper();
    }
    
    // Handle conflict
    check_conflict(arg);
    
    arguments.push(arg);
    return arg;
}

// Check for conflicting arguments
fn check_conflict(arg: Argument): void {
    for existing in arguments {
        for flag in arg.flags {
            for existing_flag in existing.flags {
                if flag == existing_flag {
                    if config.conflict_handler == "error" {
                        stderr.println("argparse: conflicting option: " + flag);
                    }
                    // "resolve" would replace, but we just skip for now
                }
            }
        }
    }
}

// Add a positional argument
pub fn add_positional(name: string, options: map<string, any> = {}): Argument {
    let opts = options.clone();
    opts["nargs"] = Nargs::One;
    return add_argument([name], opts);
}

// Add a subcommand
pub fn add_subcommand(name: string, options: map<string, any> = {}): Subcommand {
    let cmd = Subcommand {
        name: name,
        help: options.get("help", "") as string,
        aliases: options.get("aliases", []) as list<string>,
        arguments: [],
        description: options.get("description", "") as string,
    };
    subcommands.push(cmd);
    return cmd;
}

// Add argument to subcommand
pub fn add_subcommand_argument(cmd_name: string, flags: list<string>, options: map<string, any> = {}): void {
    for i in 0..subcommands.len() {
        if subcommands[i].name == cmd_name {
            let arg = create_argument(flags, options);
            subcommands[i].arguments.push(arg);
            break;
        }
    }
}

// Internal: create argument from options
fn create_argument(flags: list<string>, options: map<string, any>): Argument {
    let name = "";
    for flag in flags {
        if flag.starts_with("--") {
            name = flag.__slice(2).replace("-", "_");
            break;
        } else if flag.starts_with("-") {
            name = flag.__slice(1);
        }
    }
    if name == "" and flags.len() > 0 {
        name = flags[0].replace("-", "_");
    }
    
    return Argument {
        name: name,
        flags: flags,
        help: options.get("help", "") as string,
        metavar: options.get("metavar", name.to_upper()) as string,
        default: options.get("default", config.argument_default),
        type: options.get("type", ArgType::String) as ArgType,
        action: options.get("action", Action::Store) as Action,
        nargs: options.get("nargs", Nargs::None) as Nargs,
        required: options.get("required", false) as bool,
        choices: options.get("choices", []) as list<string>,
        const_value: options.get("const", null),
        hidden: options.get("hidden", false) as bool,
    };
}

// Parse command line arguments
pub fn parse(args: list<string>): ParseResult {
    let result = ParseResult {
        args: {},
        remaining: [],
        command: "",
        command_args: {},
        success: true,
        error: "",
    };
    
    // Initialize defaults
    for arg in arguments {
        if arg.default != null {
            result.args[arg.name] = arg.default;
        }
    }
    
    let positional_idx = 0;
    let i = 1;  // Skip program name
    
    while i < args.len() {
        let arg_str = args[i];
        
        // Check for help
        if config.add_help and (arg_str == "-h" or arg_str == "--help") {
            show_help();
            exit(0);
        }
        
        // Check for version
        if arg_str == "--version" {
            show_version();
            exit(0);
        }
        
        // Check for --
        if arg_str == "--" {
            i += 1;
            while i < args.len() {
                result.remaining.push(args[i]);
                i += 1;
            }
            break;
        }
        
        // Check for option
        if arg_str.starts_with("-") {
            let opt_result = parse_option(args, i, result);
            if !opt_result.success {
                return opt_result;
            }
            i = opt_result.next_index;
        } else {
            // Check for subcommand
            let cmd_found = false;
            for cmd in subcommands {
                if cmd.name == arg_str or cmd.aliases.contains(arg_str) {
                    result.command = cmd.name;
                    i += 1;
                    let cmd_result = parse_subcommand(cmd, args, i, result);
                    if !cmd_result.success {
                        return cmd_result;
                    }
                    return result;
                }
            }
            
            // Positional argument
            if positional_idx < arguments.len() {
                let pos_arg = arguments[positional_idx];
                if !pos_arg.flags[0].starts_with("-") {
                    result.args[pos_arg.name] = convert_value(arg_str, pos_arg.type);
                    positional_idx += 1;
                }
            } else {
                result.remaining.push(arg_str);
            }
            i += 1;
        }
    }
    
    // Check required arguments
    for arg in arguments {
        if arg.required and !result.args.has(arg.name) {
            result.success = false;
            result.error = "argument --" + arg.name + " is required";
            return result;
        }
    }
    
    return result;
}

// Parse an option
fn parse_option(args: list<string>, start: int, result: ParseResult): ParseResult {
    let arg_str = args[start];
    let opt_name = "";
    let opt_value: any = null;
    let found = false;
    let arg_def: Argument;
    
    // Parse option name
    if arg_str.starts_with("--") {
        let full_name = arg_str.__slice(2);
        let eq_pos = full_name.find("=");
        
        if eq_pos >= 0 {
            opt_name = full_name.__slice(0, eq_pos);
            opt_value = full_name.__slice(eq_pos + 1);
        } else {
            opt_name = full_name;
        }
        
        // Find argument definition
        for arg in arguments {
            for flag in arg.flags {
                if flag == "--" + opt_name or 
                   (config.allow_abbrev and flag.starts_with("--" + opt_name)) {
                    arg_def = arg;
                    found = true;
                    break;
                }
            }
            if found { break; }
        }
    } else if arg_str.starts_with("-") and arg_str.len() > 1 {
        opt_name = arg_str.__slice(1, 2);
        
        // Handle combined short options like -abc
        if arg_str.len() > 2 and !arg_str.chars()[1].is_digit() {
            // Check if this is a combined option
            for arg in arguments {
                if arg.flags.contains("-" + opt_name) {
                    arg_def = arg;
                    found = true;
                    break;
                }
            }
            
            if found and arg_def.nargs == Nargs::None {
                // It's a flag, process it and continue with rest
                apply_action(result, arg_def, null);
                // Re-process the remaining part
                args[start] = "-" + arg_str.__slice(2);
                result.next_index = start;
                return result;
            }
        }
        
        // Check for attached value (-fvalue)
        if arg_str.len() > 2 {
            opt_value = arg_str.__slice(2);
        }
        
        // Find argument definition
        for arg in arguments {
            if arg.flags.contains("-" + opt_name) {
                arg_def = arg;
                found = true;
                break;
            }
        }
    }
    
    if !found {
        result.success = false;
        result.error = "unrecognized argument: " + arg_str;
        result.next_index = start + 1;
        return result;
    }
    
    // Handle action
    if arg_def.action == Action::Help {
        show_help();
        exit(0);
    }
    
    if arg_def.action == Action::Version {
        show_version();
        exit(0);
    }
    
    if arg_def.action == Action::StoreTrue {
        apply_action(result, arg_def, true);
        result.next_index = start + 1;
        return result;
    }
    
    if arg_def.action == Action::StoreFalse {
        apply_action(result, arg_def, false);
        result.next_index = start + 1;
        return result;
    }
    
    if arg_def.action == Action::StoreConst {
        apply_action(result, arg_def, arg_def.const_value);
        result.next_index = start + 1;
        return result;
    }
    
    if arg_def.action == Action::Count {
        let current = result.args.get(arg_def.name, 0) as int;
        apply_action(result, arg_def, current + 1);
        result.next_index = start + 1;
        return result;
    }
    
    // Handle arguments that need values
    let needs_value = arg_def.nargs != Nargs::None;
    
    if needs_value {
        if opt_value != null {
            // Value was attached
            apply_action(result, arg_def, convert_value(opt_value as string, arg_def.type));
            result.next_index = start + 1;
        } else if start + 1 < args.len() and !args[start + 1].starts_with("-") {
            // Value is next argument
            apply_action(result, arg_def, convert_value(args[start + 1], arg_def.type));
            result.next_index = start + 2;
        } else if arg_def.nargs == Nargs::Optional {
            // Optional argument, use default or const
            apply_action(result, arg_def, arg_def.const_value != null ? arg_def.const_value : arg_def.default);
            result.next_index = start + 1;
        } else {
            result.success = false;
            result.error = "argument " + arg_str + ": expected one argument";
            result.next_index = start + 1;
        }
    } else {
        apply_action(result, arg_def, true);
        result.next_index = start + 1;
    }
    
    return result;
}

// Apply action to result
fn apply_action(result: ParseResult, arg: Argument, value: any): void {
    match arg.action {
        Action::Store | Action::StoreConst | Action::StoreTrue | Action::StoreFalse => {
            result.args[arg.name] = value;
        },
        Action::Append | Action::AppendConst => {
            if !result.args.has(arg.name) {
                result.args[arg.name] = [];
            }
            (result.args[arg.name] as list<any>).push(value);
        },
        Action::Count => {
            result.args[arg.name] = value;
        },
        _ => {}
    }
}

// Convert value to specified type
fn convert_value(value: string, type: ArgType): any {
    match type {
        ArgType::String => value,
        ArgType::Int => value.to_int(),
        ArgType::Float => value.to_float(),
        ArgType::Bool => value.to_lower() == "true" or value == "1" or value.to_lower() == "yes",
        ArgType::List => value.split(","),
        ArgType::File => value,  // Could add validation
        ArgType::Directory => value,
        ArgType::Path => value,
    }
}

// Parse subcommand arguments
fn parse_subcommand(cmd: Subcommand, args: list<string>, start: int, result: ParseResult): ParseResult {
    // Initialize defaults for subcommand arguments
    for arg in cmd.arguments {
        if arg.default != null {
            result.command_args[arg.name] = arg.default;
        }
    }
    
    let i = start;
    while i < args.len() {
        let arg_str = args[i];
        
        if arg_str == "--help" or arg_str == "-h" {
            show_subcommand_help(cmd);
            exit(0);
        }
        
        if arg_str.starts_with("-") {
            // Parse option for subcommand
            let found = false;
            for arg in cmd.arguments {
                for flag in arg.flags {
                    if flag == arg_str or 
                       (arg_str.starts_with("--") and flag.starts_with(arg_str) and config.allow_abbrev) {
                        found = true;
                        if arg.action == Action::StoreTrue {
                            result.command_args[arg.name] = true;
                            i += 1;
                        } else if arg.action == Action::StoreFalse {
                            result.command_args[arg.name] = false;
                            i += 1;
                        } else if i + 1 < args.len() {
                            result.command_args[arg.name] = convert_value(args[i + 1], arg.type);
                            i += 2;
                        }
                        break;
                    }
                }
                if found { break; }
            }
            
            if !found {
                result.success = false;
                result.error = "unrecognized argument: " + arg_str;
                return result;
            }
        } else {
            result.remaining.push(arg_str);
            i += 1;
        }
    }
    
    return result;
}

// Show help message
pub fn show_help(): void {
    let prog = config.prog.len() > 0 ? config.prog : "program";
    
    stdout.println("usage: " + prog + " [options]");
    
    if config.description.len() > 0 {
        stdout.println("");
        stdout.println(config.description);
    }
    
    stdout.println("");
    stdout.println("options:");
    
    for arg in arguments {
        if arg.hidden { continue; }
        
        let line = "  ";
        
        // Format flags
        let flags_str = "";
        for flag in arg.flags {
            if flags_str.len() > 0 { flags_str += ", "; }
            flags_str += flag;
            
            if arg.nargs != Nargs::None {
                if arg.nargs == Nargs::Optional {
                    flags_str += " [" + arg.metavar + "]";
                } else if arg.nargs == Nargs::ZeroOrMore {
                    flags_str += " [" + arg.metavar + "...]";
                } else if arg.nargs == Nargs::OneOrMore {
                    flags_str += " " + arg.metavar + "...";
                } else {
                    flags_str += " " + arg.metavar;
                }
            }
        }
        
        line += flags_str;
        
        // Pad to column
        while line.len() < 32 {
            line += " ";
        }
        
        // Add help text
        line += arg.help;
        
        // Add default
        if arg.default != null and arg.action != Action::StoreTrue and arg.action != Action::StoreFalse {
            line += " (default: " + arg.default.to_string() + ")";
        }
        
        // Add choices
        if arg.choices.len() > 0 {
            line += " {" + arg.choices.join("|") + "}";
        }
        
        stdout.println(line);
    }
    
    // Show subcommands
    if subcommands.len() > 0 {
        stdout.println("");
        stdout.println("commands:");
        for cmd in subcommands {
            let line = "  " + cmd.name;
            while line.len() < 16 {
                line += " ";
            }
            line += cmd.help;
            stdout.println(line);
        }
    }
    
    if config.epilog.len() > 0 {
        stdout.println("");
        stdout.println(config.epilog);
    }
}

// Show subcommand help
fn show_subcommand_help(cmd: Subcommand): void {
    let prog = config.prog.len() > 0 ? config.prog : "program";
    
    stdout.println("usage: " + prog + " " + cmd.name + " [options]");
    
    if cmd.description.len() > 0 {
        stdout.println("");
        stdout.println(cmd.description);
    }
    
    if cmd.arguments.len() > 0 {
        stdout.println("");
        stdout.println("options:");
        
        for arg in cmd.arguments {
            if arg.hidden { continue; }
            
            let line = "  ";
            let flags_str = arg.flags.join(", ");
            if arg.nargs != Nargs::None {
                flags_str += " " + arg.metavar;
            }
            line += flags_str;
            
            while line.len() < 32 {
                line += " ";
            }
            
            line += arg.help;
            stdout.println(line);
        }
    }
}

// Show version
pub fn show_version(): void {
    let prog = config.prog.len() > 0 ? config.prog : "program";
    stdout.println(prog + " " + config.version);
}

// Get argument value from result
pub fn get(result: ParseResult, name: string, default: any = null): any {
    if result.args.has(name) {
        return result.args[name];
    }
    return default;
}

// Get subcommand argument value
pub fn get_command_arg(result: ParseResult, name: string, default: any = null): any {
    if result.command_args.has(name) {
        return result.command_args[name];
    }
    return default;
}

// Check if argument was provided
pub fn has(result: ParseResult, name: string): bool {
    return result.args.has(name);
}

// Get remaining positional arguments
pub fn get_positional(result: ParseResult): list<string> {
    return result.remaining;
}

// Get subcommand name
pub fn get_command(result: ParseResult): string {
    return result.command;
}

// Check if a subcommand was used
pub fn has_command(result: ParseResult): bool {
    return result.command.len() > 0;
}

// Convenience: Quick parse with simple options
pub fn quick_parse(args: list<string>, options: map<string, map<string, any>>): ParseResult {
    new_parser();
    
    for name in options.keys() {
        let opts = options[name];
        let flags: list<string> = [];
        
        if name.len() == 1 {
            flags.push("-" + name);
        } else {
            flags.push("--" + name);
        }
        
        add_argument(flags, opts);
    }
    
    return parse(args);
}

// Error handling
pub fn error(message: string): void {
    let prog = config.prog.len() > 0 ? config.prog : "program";
    stderr.println(prog + ": error: " + message);
    show_help();
    exit(2);
}
