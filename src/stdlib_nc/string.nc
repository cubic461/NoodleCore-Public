// Noodle Standard Library - String Module
// String manipulation functions
// Rewritten in current NC syntax (int64, *int8, braces)

// Concatenate two strings
fn concat(a: *int8, b: *int8): *int8 {
    return nc_strcat(a as *int8 as int64, b as *int8 as int64) as int64 as *int8
}

// Concatenate three strings
fn concat3(a: *int8, b: *int8, c: *int8): *int8 {
    let ab: *int8 = concat(a, b)
    return concat(ab, c)
}

// Get string length
fn length(s: *int8): int64 {
    return nc_strlen(s as *int8 as int64)
}

// Substring
pub fn substring(s: *int8, start: int64, end: int64): *int8 {
    return __builtin_substring(s as *int8 as int64, start, end) as int64 as *int8
}

// Character at index
fn char_at(s: *int8, index: int64): *int8 {
    return __builtin_char_at(s as *int8 as int64, index) as int64 as *int8
}

// First character
fn first_char(s: *int8): *int8 {
    return char_at(s, 0)
}

// Last character
fn last_char(s: *int8): *int8 {
    let l: int64 = length(s)
    if l == 0 {
        return "" as *int8
    }
    return char_at(s, l - 1)
}

// Find first occurrence
fn find(s: *int8, sub: *int8): int64 {
    return __builtin_string_find(s as *int8 as int64, sub as *int8 as int64)
}

// Check contains
fn contains(s: *int8, sub: *int8): int64 {
    if find(s, sub) != -1 {
        return 1
    }
    return 0
}

// Starts with
pub fn starts_with(s: *int8, prefix: *int8): int64 {
    let plen: int64 = length(prefix)
    if plen == 0 {
        return 1
    }
    let m: *int8 = substring(s, 0, plen)
    if nc_strequals(m as *int8 as int64, prefix as *int8 as int64) {
        return 1
    }
    return 0
}

// Ends with
pub fn ends_with(s: *int8, suffix: *int8): int64 {
    let slen: int64 = length(s)
    let suflen: int64 = length(suffix)
    if suflen == 0 {
        return 1
    }
    if suflen > slen {
        return 0
    }
    let m: *int8 = substring(s, slen - suflen, slen)
    if nc_strequals(m as *int8 as int64, suffix as *int8 as int64) {
        return 1
    }
    return 0
}

// Uppercase
pub fn to_upper(s: *int8): *int8 {
    return __builtin_to_upper(s as *int8 as int64) as int64 as *int8
}

// Lowercase
pub fn to_lower(s: *int8): *int8 {
    return __builtin_to_lower(s as *int8 as int64) as int64 as *int8
}

// Trim
pub fn trim(s: *int8): *int8 {
    return __builtin_trim(s as *int8 as int64) as int64 as *int8
}

// Replace
fn replace(s: *int8, old: *int8, new: *int8): *int8 {
    return __builtin_replace(s as *int8 as int64, old as *int8 as int64, new as *int8 as int64) as int64 as *int8
}

// Equals
fn equals(a: *int8, b: *int8): int64 {
    return nc_strequals(a as *int8 as int64, b as *int8 as int64)
}

// Is empty
fn is_empty(s: *int8): int64 {
    if length(s) == 0 {
        return 1
    }
    return 0
}

// Is digit
pub fn is_digit(s: *int8): int64 {
    if is_empty(s) {
        return 0
    }
    let c: *int8 = first_char(s)
    let cv: int64 = __builtin_char_at(s as *int8 as int64, 0)
    // Check ASCII '0' (48) to '9' (57)
    if cv >= 48 && cv <= 57 {
        return 1
    }
    return 0
}

// Repeat string n times
fn repeat(s: *int8, n: int64): *int8 {
    let result: *int8 = "" as *int8
    let i: int64 = 0
    while i < n {
        result = concat(result, s)
        i = i + 1
    }
    return result
}

// Pad left
fn pad_left(s: *int8, target: int64, pad_char: *int8): *int8 {
    let cur: int64 = length(s)
    if cur >= target {
        return s
    }
    let count: int64 = target - cur
    let padding: *int8 = repeat(pad_char, count)
    return concat(padding, s)
}

// Pad right
pub fn pad_right(s: *int8, target: int64, pad_char: *int8): *int8 {
    let cur: int64 = length(s)
    if cur >= target {
        return s
    }
    let count: int64 = target - cur
    let padding: *int8 = repeat(pad_char, count)
    return concat(s, padding)
}
