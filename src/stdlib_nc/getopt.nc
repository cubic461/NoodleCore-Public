// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// getopt.nc - Command-line option parsing
// Provides getopt-style parsing for command-line arguments

module getopt;

// Option types
pub enum OptionType {
    NoArg,
    RequiredArg,
    OptionalArg,
}

// Option definition
pub struct OptDef {
    pub name: string;       // Long name
    pub short_name: char;   // Short name (or '\0' for none)
    pub has_arg: OptionType;
    pub description: string;
}

// Parsed option
pub struct ParsedOpt {
    pub name: string;       // Long name (or short name if no long)
    pub short_name: char;   // Short name ('-' prefix)
    pub value: string;      // Argument value (empty if NoArg)
    pub is_long: bool;      // True if long option (--name)
}

// Getopt parser state
let optind: int = 1;           // Index of next element
let opterr: bool = true;        // Print errors
let optopt: char = '\0';        // Last unknown option
let nextchar: string = "";      // Next character to scan
let posixly_correct: bool = false;

// Error messages
let error_messages: map<string, string> = {
    "missing_arg": "option requires an argument",
    "unknown_option": "unknown option",
    "invalid_option": "invalid option",
};

// Reset parser state
pub fn reset(): void {
    optind = 1;
    optopt = '\0';
    nextchar = "";
}

// Set error reporting
pub fn set_opterr(enabled: bool): void {
    opterr = enabled;
}

// Get current optind
pub fn get_optind(): int {
    return optind;
}

// Set optind (for resuming parsing)
pub fn set_optind(index: int): void {
    optind = index;
    nextchar = "";
}

// Get last unknown option character
pub fn get_optopt(): char {
    return optopt;
}

// Internal: print error message
fn error(msg_key: string, opt: string, is_long: bool): void {
    if !opterr {
        return;
    }
    let prefix = "";
    if is_long {
        prefix = "--";
    } else {
        prefix = "-";
    }
    let msg = error_messages[msg_key];
    println("getopt: " + prefix + opt + ": " + msg);
}

// Simple getopt-style parsing with short options only
// shortopts: string like "ab:c::" where:
//   a = no argument
//   b: = required argument
//   c:: = optional argument
pub fn getopt(args: list<string>, shortopts: string): Option<ParsedOpt> {
    // Check if we have arguments left
    if optind >= args.len() {
        return null;
    }
    
    let current = args[optind];
    
    // Check for end of options
    if current == "--" {
        optind += 1;
        return null;
    }
    
    // Check if this is an option
    if !current.starts_with("-") or current == "-" {
        if posixly_correct {
            return null;
        }
        // Look for options later
        return null;
    }
    
    // Process short options
    if !current.starts_with("--") {
        // Get next character to process
        if nextchar == "" {
            nextchar = current.substring(1, current.length());
        }
        
        if nextchar.len() == 0 {
            optind += 1;
            return getopt(args, shortopts);
        }
        
        let ch = nextchar.chars()[0];
        nextchar = nextchar.substring(1, nextchar.length());
        
        // Look for this option in shortopts
        let opt_pos = shortopts.find(ch);
        if opt_pos < 0 {
            optopt = ch;
            error("unknown_option", ch.to_string(), false);
            return getopt(args, shortopts);
        }
        
        let result = ParsedOpt {
            name: ch.to_string(),
            short_name: ch,
            value: "",
            is_long: false,
        };
        
        // Check if this option takes an argument
        if opt_pos + 1 < shortopts.len() {
            let next_ch = shortopts.chars()[opt_pos + 1];
            
            if next_ch == ':' {
                // Required argument
                let arg = "";
                if nextchar.len() > 0 {
                    // Argument is rest of this string
                    arg = nextchar;
                    nextchar = "";
                } else if optind + 1 < args.len() {
                    // Argument is next arg
                    optind += 1;
                    arg = args[optind];
                } else {
                    optopt = ch;
                    error("missing_arg", ch.to_string(), false);
                    return result;
                }
                result.value = arg;
            } else if next_ch == ':' and opt_pos + 2 < shortopts.len() and shortopts.chars()[opt_pos + 2] == ':' {
                // Optional argument
                if nextchar.len() > 0 {
                    result.value = nextchar;
                    nextchar = "";
                }
                // If no argument, leave value empty
            }
        }
        
        if nextchar.len() == 0 {
            optind += 1;
        }
        
        return result;
    }
    
    // Long option - not handled in simple getopt
    optind += 1;
    return getopt(args, shortopts);
}

// Parse all short options at once
pub fn parse_short(args: list<string>, shortopts: string): list<ParsedOpt> {
    let options: list<ParsedOpt> = [];
    
    while true {
        let opt = getopt(args, shortopts);
        if opt == null {
            break;
        }
        options.push(opt);
    }
    
    return options;
}

// Get remaining non-option arguments
pub fn get_remaining_args(args: list<string>): list<string> {
    let remaining: list<string> = [];
    for i in optind..args.len() {
        remaining.push(args[i]);
    }
    return remaining;
}

// Parse with long options support
// longopts: list of OptDef
pub fn getopt_long(args: list<string>, shortopts: string, longopts: list<OptDef>): Option<ParsedOpt> {
    // Check if we have arguments left
    if optind >= args.len() {
        return null;
    }
    
    let current = args[optind];
    
    // Check for end of options
    if current == "--" {
        optind += 1;
        return null;
    }
    
    // Check if this is a long option
    if current.starts_with("--") {
        let opt_name = current.substring(2, current.length());
        let value = "";
        let has_explicit_value = false;
        
        // Check for --option=value syntax
        let eq_pos = opt_name.find("=");
        if eq_pos >= 0 {
            value = opt_name.substring(eq_pos + 1, opt_name.length());
            opt_name = opt_name.substring(0, 0 + eq_pos);
            has_explicit_value = true;
        }
        
        // Find option definition
        let found_def: Option<OptDef> = null;
        let found_exact = false;
        
        for def_item in longopts {
            if def_item.name == opt_name {
                found_def = def_item;
                found_exact = true;
                break;
            }
            if def_item.name.starts_with(opt_name) {
                if found_def != null {
                    // Ambiguous
                    if opterr {
                        println("getopt: --" + opt_name + ": ambiguous option");
                    }
                    optind += 1;
                    return getopt_long(args, shortopts, longopts);
                }
                found_def = def_item;
            }
        }
        
        if found_def == null {
            if opterr {
                println("getopt: --" + opt_name + ": unknown option");
            }
            optind += 1;
            return getopt_long(args, shortopts, longopts);
        }
        
        let def = found_def;
        let result = ParsedOpt {
            name: def_item.name,
            short_name: def_item.short_name,
            value: "",
            is_long: true,
        };
        
        // Handle argument
        if def_item.has_arg == OptionType::RequiredArg {
            if has_explicit_value {
                result.value = value;
            } else if optind + 1 < args.len() {
                optind += 1;
                result.value = args[optind];
            } else {
                if opterr {
                    println("getopt: --" + opt_name + ": option requires an argument");
                }
            }
        } else if def_item.has_arg == OptionType::OptionalArg {
            if has_explicit_value {
                result.value = value;
            }
            // No argument is fine
        }
        
        optind += 1;
        return result;
    }
    
    // Short option - delegate to getopt
    return getopt(args, shortopts);
}

// Parse all options (short and long)
pub fn parse_all(args: list<string>, shortopts: string, longopts: list<OptDef>): list<ParsedOpt> {
    let options: list<ParsedOpt> = [];
    
    while true {
        let opt = getopt_long(args, shortopts, longopts);
        if opt == null {
            break;
        }
        options.push(opt);
    }
    
    return options;
}

// Convenience: Parse command line into options and arguments

// Result of a full parse() call
pub struct ParseResult {
    parsed: list<ParsedOpt>;
    remaining: list<string>;
}

pub fn parse(argv: list<string>, options: list<OptDef>): ParseResult {
    // Build shortopts string and longopts list
    let shortopts = "";
    let longopts: list<OptDef> = [];
    
    for opt in options {
        longopts.push(opt);
        if opt.short_name != '\0' {
            shortopts += opt.short_name;
            if opt.has_arg == OptionType::RequiredArg {
                shortopts += ":";
            } else if opt.has_arg == OptionType::OptionalArg {
                shortopts += "::";
            }
        }
    }
    
    // Reset state
    reset();
    
    // Parse
    let parsed = parse_all(argv.substring(1, argv.length()), shortopts, longopts);  // Skip program name
    let remaining = get_remaining_args(argv.substring(1, argv.length()));
    
    let result = ParseResult {
        parsed: parsed,
        remaining: remaining
    };
    return result;
}

// Generate usage string from option definitions
pub fn generate_usage(program: string, options: list<OptDef>, extra: string = ""): string {
    let usage = "Usage: " + program + " [OPTIONS]";
    if extra.len() > 0 {
        usage += " " + extra;
    }
    usage += "\n\nOptions:\n";
    
    for opt in options {
        let line = "  ";
        
        // Short option
        if opt.short_name != '\0' {
            line += "-" + opt.short_name;
            if opt.name.len() > 0 {
                line += ", ";
            }
        } else {
            line += "    ";
        }
        
        // Long option
        if opt.name.len() > 0 {
            line += "--" + opt.name;
        }
        
        // Argument placeholder
        if opt.has_arg == OptionType::RequiredArg {
            line += " <arg>";
        } else if opt.has_arg == OptionType::OptionalArg {
            line += " [arg]";
        }
        
        // Padding
        while line.len() < 30 {
            line += " ";
        }
        
        // Description
        line += opt.description;
        usage += line + "\n";
    }
    
    return usage;
}

// Check if option was parsed
pub fn has_option(parsed: list<ParsedOpt>, name: string): bool {
    for opt in parsed {
        if opt.name == name or opt.short_name.to_string() == name {
            return true;
        }
    }
    return false;
}

// Get option value
pub fn get_option_value(parsed: list<ParsedOpt>, name: string, default_value: string = ""): string {
    for opt in parsed {
        if opt.name == name or opt.short_name.to_string() == name {
            return opt.value;
        }
    }
    return default_value;
}

// Get all values for an option (for options that can appear multiple times)
pub fn get_option_values(parsed: list<ParsedOpt>, name: string): list<string> {
    let values: list<string> = [];
    for opt in parsed {
        if opt.name == name or opt.short_name.to_string() == name {
            values.push(opt.value);
        }
    }
    return values;
}

// Count occurrences of an option
pub fn count_option(parsed: list<ParsedOpt>, name: string): int {
    let count = 0;
    for opt in parsed {
        if opt.name == name or opt.short_name.to_string() == name {
            count += 1;
        }
    }
    return count;
}
