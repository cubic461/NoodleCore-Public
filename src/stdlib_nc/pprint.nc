// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// pprint.nc - Pretty-print data structures for Noodle
// Python's pprint module equivalent

// Configuration
let default_config = {
    indent: 4,
    width: 80,
    depth: null,
    compact: false,
    sort_dicts: false
};

// Helper: Check if value is primitive
fn is_primitive(value) {
    let t = typeof(value);
    return t == "number" || t == "string" || t == "boolean" || value == null;
}

// Helper: Check if object is array-like
fn is_array_like(value) {
    return Array.isArray(value);
}

// Helper: Check if object is dict-like
fn is_dict_like(value) {
    return typeof(value) == "object" && value != null && !Array.isArray(value);
}

// Helper: Get readable representation
pub fn repr(value) {
    if (value == null) return "null";
    if (typeof(value) == "string") return "\"" + escape_string(value) + "\"";
    if (typeof(value) == "number") return str(value);
    if (typeof(value) == "boolean") return value ? "true" : "false";
    if (typeof(value) == "function") return "<function>";
    return str(value);
}

// Helper: Escape string for printing
pub fn escape_string(s) {
    let result = "";
    for (let i = 0; i < len(s); i = i + 1) {
        let c = s[i];
        if (c == "\n") {
            result = result + "\\n";
        } else if (c == "\r") {
            result = result + "\\r";
        } else if (c == "\t") {
            result = result + "\\t";
        } else if (c == "\"") {
            result = result + "\\\"";
        } else if (c == "\\") {
            result = result + "\\\\";
        } else {
            result = result + c;
        }
    }
    return result;
}

// Internal recursive pretty printer
fn _pprint_impl(value, stream, indent_level, config, current_depth) {
    // Check depth limit
    if (config.depth != null && current_depth > config.depth) {
        stream.write("...");
        return;
    }
    
    // Primitives
    if (is_primitive(value)) {
        stream.write(repr(value));
        return;
    }
    
    // Functions
    if (typeof(value) == "function") {
        stream.write("<function>");
        return;
    }
    
    // Arrays
    if (is_array_like(value)) {
        _pprint_array(value, stream, indent_level, config, current_depth);
        return;
    }
    
    // Objects/dicts
    if (is_dict_like(value)) {
        _pprint_dict(value, stream, indent_level, config, current_depth);
        return;
    }
    
    // Fallback
    stream.write(str(value));
}

fn _pprint_array(arr, stream, indent_level, config, current_depth) {
    if (len(arr) == 0) {
        stream.write("[]");
        return;
    }
    
    let single_line = _can_fit_array_single_line(arr, indent_level, config);
    
    if (config.compact || single_line) {
        stream.write("[");
        for (let i = 0; i < len(arr); i = i + 1) {
            if (i > 0) {
                stream.write(", ");
            }
            _pprint_impl(arr[i], stream, indent_level, config, current_depth + 1);
        }
        stream.write("]");
    } else {
        stream.write("[\n");
        let item_indent = " " * ((indent_level + 1) * config.indent);
        
        for (let i = 0; i < len(arr); i = i + 1) {
            stream.write(item_indent);
            _pprint_impl(arr[i], stream, indent_level + 1, config, current_depth + 1);
            if (i < len(arr) - 1) {
                stream.write(",");
            }
            stream.write("\n");
        }
        
        let closing_indent = " " * (indent_level * config.indent);
        stream.write(closing_indent + "]");
    }
}

fn _pprint_dict(obj, stream, indent_level, config, current_depth) {
    let keys = Object.keys(obj);
    
    if (config.sort_dicts) {
        keys = keys.sort();
    }
    
    if (len(keys) == 0) {
        stream.write("{}");
        return;
    }
    
    let single_line = _can_fit_dict_single_line(obj, keys, indent_level, config);
    
    if (config.compact || single_line) {
        stream.write("{");
        for (let i = 0; i < len(keys); i = i + 1) {
            if (i > 0) {
                stream.write(", ");
            }
            let k = keys[i];
            stream.write(repr(k) + ": ");
            _pprint_impl(obj[k], stream, indent_level, config, current_depth + 1);
        }
        stream.write("}");
    } else {
        stream.write("{\n");
        let item_indent = " " * ((indent_level + 1) * config.indent);
        
        for (let i = 0; i < len(keys); i = i + 1) {
            let k = keys[i];
            stream.write(item_indent + repr(k) + ": ");
            _pprint_impl(obj[k], stream, indent_level + 1, config, current_depth + 1);
            if (i < len(keys) - 1) {
                stream.write(",");
            }
            stream.write("\n");
        }
        
        let closing_indent = " " * (indent_level * config.indent);
        stream.write(closing_indent + "}");
    }
}

fn _can_fit_array_single_line(arr, indent_level, config) {
    let current_indent = indent_level * config.indent;
    let estimate = 2 + (len(arr) - 1) * 2; // brackets and separators
    
    for (item in arr) {
        estimate = estimate + len(_compact_repr(item, config));
        if (current_indent + estimate > config.width) {
            return false;
        }
    }
    return current_indent + estimate <= config.width;
}

fn _can_fit_dict_single_line(obj, keys, indent_level, config) {
    let current_indent = indent_level * config.indent;
    let estimate = 2 + (len(keys) - 1) * 2; // braces and separators
    
    for (k in keys) {
        estimate = estimate + len(repr(k)) + 2 + len(_compact_repr(obj[k], config));
        if (current_indent + estimate > config.width) {
            return false;
        }
    }
    return current_indent + estimate <= config.width;
}

fn _compact_repr(value, config) {
    if (is_primitive(value)) {
        return repr(value);
    }
    if (is_array_like(value)) {
        if (len(value) == 0) return "[]";
        let parts = [];
        for (item in value) {
            parts.push(_compact_repr(item, config));
        }
        return "[" + parts.join(", ") + "]";
    }
    if (is_dict_like(value)) {
        if (len(Object.keys(value)) == 0) return "{}";
        let parts = [];
        for (k in Object.keys(value)) {
            parts.push(repr(k) + ": " + _compact_repr(value[k], config));
        }
        return "{" + parts.join(", ") + "}";
    }
    return str(value);
}

// Main API functions

// Pretty-print to string
pub fn pformat(value, indent = null, width = null, depth = null, compact = null, sort_dicts = null) {
    let config = {
        indent: indent != null ? indent : default_config.indent,
        width: width != null ? width : default_config.width,
        depth: depth != null ? depth : default_config.depth,
        compact: compact != null ? compact : default_config.compact,
        sort_dicts: sort_dicts != null ? sort_dicts : default_config.sort_dicts
    };
    
    let parts = [];
    let stream = {
        write: fn(s) {
            parts.push(s);
        }
    };
    
    _pprint_impl(value, stream, 0, config, 0);
    return parts.join("");
}

// Pretty-print to stdout/console
pub fn pprint(value, indent = null, width = null, depth = null, compact = null, sort_dicts = null, stream = null) {
    let formatted = pformat(value, indent, width, depth, compact, sort_dicts);
    
    if (stream != null) {
        stream.write(formatted + "\n");
    } else {
        print(formatted);
    }
}

// Create a PrettyPrinter instance with persistent config
pub fn PrettyPrinter(indent = 4, width = 80, depth = null, stream = null, compact = false, sort_dicts = false) {
    let config = {
        indent: indent,
        width: width,
        depth: depth,
        compact: compact,
        sort_dicts: sort_dicts
    };
    
    return {
        config: config,
        stream: stream,
        
        pformat: fn(self, value) {
            return pformat(value, self.config.indent, self.config.width, 
                          self.config.depth, self.config.compact, self.config.sort_dicts);
        },
        
        pprint: fn(self, value) {
            let formatted = self.pformat(value);
            if (self.stream != null) {
                self.stream.write(formatted + "\n");
            } else {
                print(formatted);
            }
        },
        
        isreadable: fn(self, value) {
            // Check if formatted output is valid syntax
            let formatted = self.pformat(value);
            // Simplified check - in reality would need a parser
            return true;
        },
        
        isrecursive: fn(self, value) {
            // Check for recursive structures
            return _is_recursive(value, []);
        }
    };
}

// Helper to detect recursive structures
fn _is_recursive(value, seen) {
    if (is_primitive(value)) return false;
    
    for (v in seen) {
        if (v == value) return true;
    }
    
    seen.push(value);
    
    if (is_array_like(value)) {
        for (item in value) {
            if (_is_recursive(item, seen)) return true;
        }
    }
    
    if (is_dict_like(value)) {
        for (k in Object.keys(value)) {
            if (_is_recursive(value[k], seen)) return true;
        }
    }
    
    seen.pop();
    return false;
}

// Utility: Safely format with truncation
pub fn saferepr(value, max_len = 200) {
    let formatted = pformat(value, compact: true);
    if (len(formatted) > max_len) {
        return formatted.slice(0, max_len - 3) + "...";
    }
    return formatted;
}

// Utility: Print with syntax highlighting markers (for terminals)
pub fn pprint_color(value, indent = null, width = null) {
    let formatted = pformat(value, indent, width);
    // Add ANSI color codes for basic highlighting
    // This is a simplified version
    let colored = _add_colors(formatted);
    print(colored);
}

fn _add_colors(s) {
    // Simple colorization - strings, numbers, keywords
    let result = "";
    let in_string = false;
    let escape_next = false;
    
    for (let i = 0; i < len(s); i = i + 1) {
        let c = s[i];
        
        if (escape_next) {
            result = result + c;
            escape_next = false;
            continue;
        }
        
        if (c == "\\" && in_string) {
            result = result + c;
            escape_next = true;
            continue;
        }
        
        if (c == "\"") {
            if (!in_string) {
                result = result + "\x1b[32m"; // Green for strings
            }
            result = result + c;
            if (in_string) {
                result = result + "\x1b[0m"; // Reset
            }
            in_string = !in_string;
            continue;
        }
        
        result = result + c;
    }
    
    return result;
}
