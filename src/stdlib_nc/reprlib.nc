// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// reprlib.nc - Generate representations of objects for Noodle
// Python's reprlib module equivalent - provides abbreviated representations

// Configuration
let default_maxstring = 30;
let default_maxother = 100;
let default_maxlevels = 5;
let default_indent = "    ";

// Helper: Check if primitive
fn is_primitive(value) {
    let t = typeof(value);
    return t == "number" || t == "string" || t == "boolean" || value == null;
}

// Helper: Escape special characters in string
fn escape_string(s) {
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
        } else if (c == "\0") {
            result = result + "\\0";
        } else {
            result = result + c;
        }
    }
    return result;
}

// Helper: Check for recursive structures
fn _check_recursive(obj, seen) {
    if (is_primitive(obj)) return false;
    
    for (item in seen) {
        if (item == obj) return true;
    }
    return false;
}

// Repr class - configurable representation generator
pub fn Repr(maxstring = null, maxother = null, maxlevels = null, indent = null) {
    return {
        maxstring: maxstring != null ? maxstring : default_maxstring,
        maxother: maxother != null ? maxother : default_maxother,
        maxlevels: maxlevels != null ? maxlevels : default_maxlevels,
        indent: indent != null ? indent : default_indent,
        
        repr: fn(self, obj) {
            return self._repr(obj, 0);
        },
        
        _repr: fn(self, obj, level) {
            if (obj == null) {
                return "null";
            }
            
            if (typeof(obj) == "boolean") {
                return obj ? "true" : "false";
            }
            
            if (typeof(obj) == "number") {
                return str(obj);
            }
            
            if (typeof(obj) == "string") {
                return self.repr_string(obj);
            }
            
            if (typeof(obj) == "function") {
                return self.repr_function(obj);
            }
            
            if (Array.isArray(obj)) {
                return self.repr_list(obj, level);
            }
            
            if (typeof(obj) == "object") {
                // Check for custom __repr__
                if (typeof(obj.__repr__) == "function") {
                    return obj.__repr__();
                }
                return self.repr_dict(obj, level);
            }
            
            return str(obj);
        },
        
        repr_string: fn(self, s) {
            let escaped = escape_string(s);
            if (len(escaped) > self.maxstring) {
                return "\"" + escaped.slice(0, self.maxstring) + "...\"";
            }
            return "\"" + escaped + "\"";
        },
        
        repr_function: fn(self, fn) {
            let name = fn.name != null ? fn.name : "anonymous";
            return "<function " + name + ">";
        },
        
        repr_list: fn(self, lst, level) {
            if (level >= self.maxlevels) {
                return "[...]";
            }
            
            let parts = [];
            for (item in lst) {
                parts.push(self._repr(item, level + 1));
                if (len(parts.join(", ")) > self.maxother) {
                    parts.push("...");
                    break;
                }
            }
            return "[" + parts.join(", ") + "]";
        },
        
        repr_dict: fn(self, d, level) {
            if (level >= self.maxlevels) {
                return "{...}";
            }
            
            let parts = [];
            for (k in Object.keys(d)) {
                let key_repr = self._repr(k, level + 1);
                let val_repr = self._repr(d[k], level + 1);
                parts.push(key_repr + ": " + val_repr);
                
                if (len(parts.join(", ")) > self.maxother) {
                    parts.push("...");
                    break;
                }
            }
            return "{" + parts.join(", ") + "}";
        },
        
        repr_tuple: fn(self, tup, level) {
            // Noodle doesn't have tuples, but treat as array
            if (level >= self.maxlevels) {
                return "(...)";
            }
            
            let parts = [];
            for (item in tup) {
                parts.push(self._repr(item, level + 1));
                if (len(parts.join(", ")) > self.maxother) {
                    parts.push("...");
                    break;
                }
            }
            
            if (len(parts) == 1) {
                return "(" + parts[0] + ",)";
            }
            return "(" + parts.join(", ") + ")";
        },
        
        repr_set: fn(self, s, level) {
            if (level >= self.maxlevels) {
                return "{...}";
            }
            
            let parts = [];
            for (item in s) {
                parts.push(self._repr(item, level + 1));
                if (len(parts.join(", ")) > self.maxother) {
                    parts.push("...");
                    break;
                }
            }
            return "{" + parts.join(", ") + "}";
        }
    };
}

// Default Repr instance
let default_repr = Repr();

// Main API: Generate abbreviated repr
pub fn repr(obj) {
    return default_repr.repr(obj);
}

// API: Get repr with custom limits
pub fn recursive_repr(fillvalue = "...") {
    // Decorator for recursive __repr__ calls
    return fn(func) {
        let running = false;
        return fn(self) {
            if (running) {
                return fillvalue;
            }
            running = true;
            try {
                return func(self);
            } finally {
                running = false;
            }
        };
    };
}

// API: Format object for debugging
pub fn debug_repr(obj, max_depth = 3, max_items = 10) {
    let r = Repr(maxstring: 50, maxother: 200, maxlevels: max_depth);
    return r.repr(obj);
}

// API: Get full (unabbreviated) representation
pub fn full_repr(obj, seen = null) {
    if (seen == null) {
        seen = [];
    }
    
    if (_check_recursive(obj, seen)) {
        return "<recursive>";
    }
    
    if (obj == null) return "null";
    if (typeof(obj) == "boolean") return obj ? "true" : "false";
    if (typeof(obj) == "number") return str(obj);
    if (typeof(obj) == "string") return "\"" + escape_string(obj) + "\"";
    if (typeof(obj) == "function") return "<function " + (obj.name || "anonymous") + ">";
    
    seen.push(obj);
    
    if (Array.isArray(obj)) {
        let parts = [];
        for (item in obj) {
            parts.push(full_repr(item, seen));
        }
        seen.pop();
        return "[" + parts.join(", ") + "]";
    }
    
    if (typeof(obj) == "object") {
        if (typeof(obj.__repr__) == "function") {
            seen.pop();
            return obj.__repr__();
        }
        
        let parts = [];
        for (k in Object.keys(obj)) {
            parts.push("\"" + escape_string(k) + "\": " + full_repr(obj[k], seen));
        }
        seen.pop();
        return "{" + parts.join(", ") + "}";
    }
    
    seen.pop();
    return str(obj);
}

// API: Abbreviate a sequence
pub fn abbrev_repr(seq, max_items = 5) {
    if (!Array.isArray(seq)) {
        return repr(seq);
    }
    
    if (len(seq) <= max_items) {
        return repr(seq);
    }
    
    let parts = [];
    for (let i = 0; i < max_items; i = i + 1) {
        parts.push(repr(seq[i]));
    }
    parts.push("... (" + str(len(seq) - max_items) + " more)");
    
    return "[" + parts.join(", ") + "]";
}

// API: Check if representation would be truncated
pub fn is_truncated(obj, maxstring = null, maxother = null) {
    let ms = maxstring != null ? maxstring : default_maxstring;
    let mo = maxother != null ? maxother : default_maxother;
    
    if (typeof(obj) == "string" && len(obj) > ms) {
        return true;
    }
    
    if (Array.isArray(obj)) {
        let r = Repr(maxstring: ms, maxother: mo);
        let result = r.repr(obj);
        return result.includes("...");
    }
    
    return false;
}

// API: Get representation length without generating full repr
pub fn repr_length(obj) {
    if (obj == null) return 4; // "null"
    if (typeof(obj) == "boolean") return 4; // "true" or 5 "false"
    if (typeof(obj) == "number") return len(str(obj));
    if (typeof(obj) == "string") return len(obj) + 2; // quotes
    
    if (Array.isArray(obj)) {
        let total = 2; // brackets
        for (item in obj) {
            total = total + repr_length(item) + 2; // comma and space
        }
        return total;
    }
    
    if (typeof(obj) == "object") {
        let total = 2; // braces
        for (k in Object.keys(obj)) {
            total = total + len(k) + 4 + repr_length(obj[k]) + 2; // key + ": " + value + ", "
        }
        return total;
    }
    
    return 10; // fallback estimate
}

// Utility: Clear representation (no quotes around strings)
pub fn clear_repr(obj) {
    if (typeof(obj) == "string") {
        return obj;
    }
    return repr(obj);
}

// Utility: One-line representation
pub fn oneline_repr(obj, max_width = 80) {
    let r = Repr(maxstring: 20, maxother: max_width, maxlevels: 2);
    let result = r.repr(obj);
    
    // Replace newlines with spaces
    let cleaned = "";
    for (let i = 0; i < len(result); i = i + 1) {
        let c = result[i];
        if (c == "\n" || c == "\r") {
            cleaned = cleaned + " ";
        } else {
            cleaned = cleaned + c;
        }
    }
    
    if (len(cleaned) > max_width) {
        return cleaned.slice(0, max_width - 3) + "...";
    }
    return cleaned;
}
