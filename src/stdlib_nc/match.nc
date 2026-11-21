// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// match.nc - Pattern matching for NoodleCore
// Ported from match.py 2026-03-11

// Match result type
type MatchResult = struct {
    matched: bool,
    bindings: dict
}

// Match value against pattern
pub fn value(val: any, pattern: any) -> MatchResult {
    // Wildcard matches everything
    if pattern == "_" {
        return MatchResult { matched: true, bindings: {} }
    }
    
    // Variable binding (starts with lowercase)
    if is_string(pattern) && pattern[0] >= 'a' && pattern[0] <= 'z' {
        if pattern == "_" {
            return MatchResult { matched: true, bindings: {} }
        }
        return MatchResult { matched: true, bindings: {pattern: val} }
    }
    
    // Literal match
    if is_int(pattern) || is_float(pattern) || is_string(pattern) || is_bool(pattern) {
        if val == pattern {
            return MatchResult { matched: true, bindings: {} }
        }
        return MatchResult { matched: false, bindings: {} }
    }
    
    // List pattern
    if is_list(pattern) {
        if !is_list(val) {
            return MatchResult { matched: false, bindings: {} }
        }
        if val.length() != pattern.length() {
            return MatchResult { matched: false, bindings: {} }
        }
        
        let bindings = {}
        for i in range(0, pattern.length()) {
            let result = value(val[i], pattern[i])
            if !result.matched {
                return MatchResult { matched: false, bindings: {} }
            }
            for key in result.bindings.keys() {
                bindings[key] = result.bindings[key]
            }
        }
        return MatchResult { matched: true, bindings: bindings }
    }
    
    // Dict pattern
    if is_dict(pattern) {
        if !is_dict(val) {
            return MatchResult { matched: false, bindings: {} }
        }
        
        let bindings = {}
        for key in pattern.keys() {
            if !val.has(key) {
                return MatchResult { matched: false, bindings: {} }
            }
            let result = value(val[key], pattern[key])
            if !result.matched {
                return MatchResult { matched: false, bindings: {} }
            }
            for k in result.bindings.keys() {
                bindings[k] = result.bindings[k]
            }
        }
        return MatchResult { matched: true, bindings: bindings }
    }
    
    // Struct pattern
    if is_struct(pattern, "MatchPattern") {
        return pattern.match(val)
    }
    
    // Default: equality check
    if val == pattern {
        return MatchResult { matched: true, bindings: {} }
    }
    return MatchResult { matched: false, bindings: {} }
}

// Match with multiple cases
pub fn cases(val: any, case_list: list) -> any {
    for case in case_list {
        let result = value(val, case.pattern)
        if result.matched {
            return case.action(result.bindings)
        }
    }
    return none
}

// Match with default
pub fn with_default(val: any, case_list: list, default_fn: function) -> any {
    for case in case_list {
        let result = value(val, case.pattern)
        if result.matched {
            return case.action(result.bindings)
        }
    }
    return default_fn(val)
}

// Guarded match
pub fn guarded(val: any, pattern: any, guard: function) -> MatchResult {
    let result = value(val, pattern)
    if !result.matched {
        return result
    }
    if guard(result.bindings) {
        return result
    }
    return MatchResult { matched: false, bindings: {} }
}

// Match list head
pub fn head(val: list, head_var: string, tail_var: string) -> MatchResult {
    if !is_list(val) || val.length() == 0 {
        return MatchResult { matched: false, bindings: {} }
    }
    return MatchResult {
        matched: true,
        bindings: {head_var: val[0], tail_var: val[1:]}
    }
}

// Match list with length
pub fn list_of_length(val: list, len: int) -> MatchResult {
    if !is_list(val) || val.length() != len {
        return MatchResult { matched: false, bindings: {} }
    }
    return MatchResult { matched: true, bindings: {} }
}

// Match range
pub fn range(val: int, min: int, max: int) -> MatchResult {
    if !is_int(val) || val < min || val > max {
        return MatchResult { matched: false, bindings: {} }
    }
    return MatchResult { matched: true, bindings: {} }
}

// Match type
pub fn type_of(val: any, type_name: string) -> MatchResult {
    let actual_type = "unknown"
    if is_int(val) { actual_type = "int" }
    else if is_float(val) { actual_type = "float" }
    else if is_string(val) { actual_type = "str" }
    else if is_bool(val) { actual_type = "bool" }
    else if is_list(val) { actual_type = "list" }
    else if is_dict(val) { actual_type = "dict" }
    
    if actual_type == type_name {
        return MatchResult { matched: true, bindings: {} }
    }
    return MatchResult { matched: false, bindings: {} }
}

// Test function
pub fn test() -> int {
    // Test literal match
    let r1 = value(42, 42)
    assert(r1.matched, "match.literal failed")
    
    let r2 = value(42, 100)
    assert(!r2.matched, "match.literal negative failed")
    
    // Test variable binding
    let r3 = value(42, "x")
    assert(r3.matched && r3.bindings["x"] == 42, "match.variable failed")
    
    // Test list pattern
    let r4 = value([1, 2, 3], [1, "x", "y"])
    assert(r4.matched && r4.bindings["x"] == 2 && r4.bindings["y"] == 3, "match.list failed")
    
    // Test dict pattern
    let r5 = value({"name": "Alice", "age": 30}, {"name": "Alice", "age": "a"})
    assert(r5.matched && r5.bindings["a"] == 30, "match.dict failed")
    
    // Test head/tail
    let r6 = head([1, 2, 3], "h", "t")
    assert(r6.matched && r6.bindings["h"] == 1 && r6.bindings["t"] == [2, 3], "match.head failed")
    
    // Test range
    let r7 = range(5, 1, 10)
    assert(r7.matched, "match.range failed")
    
    print("[OK] match.nc tests passed")
    return 8
}
