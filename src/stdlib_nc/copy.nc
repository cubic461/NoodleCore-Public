// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// copy.nc - Shallow and deep copy utilities for Noodle
// Python's copy module equivalent

// Type checking helper
pub fn is_primitive(value) {
    let t = typeof(value);
    return t == "number" || t == "string" || t == "boolean" || value == null;
}

fn is_date(value) {
    return value != null && typeof(value.getTime) == "function" && typeof(value.getMonth) == "function";
}

fn is_regexp(value) {
    return value != null && typeof(value.test) == "function" && typeof(value.exec) == "function";
}

fn is_map(value) {
    return value != null && typeof(value.get) == "function" && typeof(value.set) == "function" && typeof(value.has) == "function";
}

fn is_set(value) {
    return value != null && typeof(value.add) == "function" && typeof(value.has) == "function" && !typeof(value.get);
}

// Shallow copy - creates a new object with same top-level values
pub fn copy(obj) {
    // Primitives don't need copying
    if (is_primitive(obj)) {
        return obj;
    }
    
    // Handle null
    if (obj == null) {
        return null;
    }
    
    // Handle arrays
    if (Array.isArray(obj)) {
        return obj.slice();
    }
    
    // Handle Date
    if (is_date(obj)) {
        return new Date(obj.getTime());
    }
    
    // Handle RegExp
    if (is_regexp(obj)) {
        let flags = "";
        if (obj.global) flags = flags + "g";
        if (obj.ignoreCase) flags = flags + "i";
        if (obj.multiline) flags = flags + "m";
        return new RegExp(obj.source, flags);
    }
    
    // Handle Map
    if (is_map(obj)) {
        let new_map = new Map();
        for (entry in obj) {
            new_map.set(entry[0], entry[1]);
        }
        return new_map;
    }
    
    // Handle Set
    if (is_set(obj)) {
        let new_set = new Set();
        for (item in obj) {
            new_set.add(item);
        }
        return new_set;
    }
    
    // Handle functions (functions are copied by reference)
    if (typeof(obj) == "function") {
        return obj;
    }
    
    // Handle generic objects
    if (typeof(obj) == "object") {
        // Check for custom copy method
        if (typeof(obj.__copy__) == "function") {
            return obj.__copy__();
        }
        
        // Create new object with same prototype
        let new_obj = {};
        for (key in obj) {
            new_obj[key] = obj[key];
        }
        return new_obj;
    }
    
    // Fallback
    return obj;
}

// Deep copy - recursively copies all nested objects
pub fn deepcopy(obj, memo = null) {
    // Initialize memo for cycle detection
    if (memo == null) {
        memo = new Map();
    }
    
    // Primitives don't need copying
    if (is_primitive(obj)) {
        return obj;
    }
    
    // Handle null
    if (obj == null) {
        return null;
    }
    
    // Check memo for already-copied objects (cycle detection)
    if (memo.has(obj)) {
        return memo.get(obj);
    }
    
    // Handle arrays
    if (Array.isArray(obj)) {
        let copy_arr = [];
        memo.set(obj, copy_arr);
        for (item in obj) {
            copy_arr.push(deepcopy(item, memo));
        }
        return copy_arr;
    }
    
    // Handle Date
    if (is_date(obj)) {
        return new Date(obj.getTime());
    }
    
    // Handle RegExp
    if (is_regexp(obj)) {
        let flags = "";
        if (obj.global) flags = flags + "g";
        if (obj.ignoreCase) flags = flags + "i";
        if (obj.multiline) flags = flags + "m";
        return new RegExp(obj.source, flags);
    }
    
    // Handle Map
    if (is_map(obj)) {
        let new_map = new Map();
        memo.set(obj, new_map);
        for (entry in obj) {
            let key_copy = deepcopy(entry[0], memo);
            let value_copy = deepcopy(entry[1], memo);
            new_map.set(key_copy, value_copy);
        }
        return new_map;
    }
    
    // Handle Set
    if (is_set(obj)) {
        let new_set = new Set();
        memo.set(obj, new_set);
        for (item in obj) {
            new_set.add(deepcopy(item, memo));
        }
        return new_set;
    }
    
    // Handle functions (functions are copied by reference)
    if (typeof(obj) == "function") {
        return obj;
    }
    
    // Handle generic objects
    if (typeof(obj) == "object") {
        // Check for custom deepcopy method
        if (typeof(obj.__deepcopy__) == "function") {
            return obj.__deepcopy__(memo);
        }
        
        // Check for custom copy method (fallback)
        if (typeof(obj.__copy__) == "function") {
            return obj.__copy__();
        }
        
        // Create new object
        let new_obj = {};
        memo.set(obj, new_obj);
        
        // Copy all own properties
        for (key in obj) {
            if (obj.hasOwnProperty(key)) {
                new_obj[key] = deepcopy(obj[key], memo);
            }
        }
        
        return new_obj;
    }
    
    // Fallback
    return obj;
}

// Register a custom copy function for a type
pub fn register_copy_hook(type_name, copy_fn, deepcopy_fn = null) {
    // This would be implemented based on Noodle's type system
    // For now, objects can implement __copy__ and __deepcopy__ methods
}

// Error class for copy errors
pub fn CopyError(message) {
    return {
        err_type: "CopyError",
        message: message,
        __str__: fn() {
            return "CopyError: " + message;
        }
    };
}

// Utility: Check if two objects are deeply equal
pub fn deep_equal(a, b) {
    // Same reference
    if (a == b) {
        return true;
    }
    
    // Different types
    if (typeof(a) != typeof(b)) {
        return false;
    }
    
    // Primitives
    if (is_primitive(a) || is_primitive(b)) {
        return a == b;
    }
    
    // Null checks
    if (a == null || b == null) {
        return a == b;
    }
    
    // Arrays
    if (Array.isArray(a) != Array.isArray(b)) {
        return false;
    }
    if (Array.isArray(a)) {
        if (len(a) != len(b)) {
            return false;
        }
        for (let i = 0; i < len(a); i = i + 1) {
            if (!deep_equal(a[i], b[i])) {
                return false;
            }
        }
        return true;
    }
    
    // Date
    if (is_date(a) != is_date(b)) {
        return false;
    }
    if (is_date(a)) {
        return a.getTime() == b.getTime();
    }
    
    // RegExp
    if (is_regexp(a) != is_regexp(b)) {
        return false;
    }
    if (is_regexp(a)) {
        return a.source == b.source && a.flags == b.flags;
    }
    
    // Map
    if (is_map(a) != is_map(b)) {
        return false;
    }
    if (is_map(a)) {
        if (a.size != b.size) {
            return false;
        }
        for (key in a) {
            if (!b.has(key) || !deep_equal(a.get(key), b.get(key))) {
                return false;
            }
        }
        return true;
    }
    
    // Set
    if (is_set(a) != is_set(b)) {
        return false;
    }
    if (is_set(a)) {
        if (a.size != b.size) {
            return false;
        }
        for (item in a) {
            if (!b.has(item)) {
                return false;
            }
        }
        return true;
    }
    
    // Objects
    let keys_a = Object.keys(a);
    let keys_b = Object.keys(b);
    
    if (len(keys_a) != len(keys_b)) {
        return false;
    }
    
    for (key in keys_a) {
        if (!b.hasOwnProperty(key) || !deep_equal(a[key], b[key])) {
            return false;
        }
    }
    
    return true;
}

// Utility: Create a frozen (immutable) copy
pub fn frozen_copy(obj) {
    let copied = deepcopy(obj);
    return Object.freeze(copied);
}

// Utility: Create a sealed copy (no new properties, but existing can be modified)
pub fn sealed_copy(obj) {
    let copied = deepcopy(obj);
    return Object.seal(copied);
}