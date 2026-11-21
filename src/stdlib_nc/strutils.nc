// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// NC stdlib: strutils.nc — byte-level string utilities
// Eerst pure NC implementatie, geen C runtime meer nodig!
// (vroeger: nc_strchr, nc_str_contains, etc in C runtime)

// String length (byte count)
fn str_len(s: *int8): int64 {
    let i: int64 = 0
    loop {
        if s[i] == 0 { break }
        i = i + 1
    }
    return i
}

// Find first occurrence of character c in string s.
// Returns index (0-based) or -1 if not found.
pub fn str_find_char(s: *int8, c: int64): int64 {
    let i: int64 = 0
    loop {
        if s[i] == 0 { break }
        if s[i] == c { return i }
        i = i + 1
    }
    return -1
}

// Check if string starts with prefix
fn str_starts_with(s: *int8, prefix: *int8): bool {
    let i: int64 = 0
    loop {
        let pc: int64 = prefix[i]
        if pc == 0 { return true }
        if s[i] != pc { return false }
        i = i + 1
    }
    return true
}

// Compare two strings. Returns 0 if equal.
fn str_compare(a: *int8, b: *int8): int64 {
    let i: int64 = 0
    loop {
        let ca: int64 = a[i]
        let cb: int64 = b[i]
        if ca != cb { return ca - cb }
        if ca == 0 { break }
        i = i + 1
    }
    return 0
}

// Copy n bytes from src to dst
fn str_copy_n(dst: *int8, src: *int8, n: int64): void {
    let i: int64 = 0
    loop {
        if i >= n { break }
        dst[i] = src[i]
        i = i + 1
    }
}

// Count occurrences of character in string
fn str_count_char(s: *int8, c: int64): int64 {
    let count: int64 = 0
    let i: int64 = 0
    loop {
        if s[i] == 0 { break }
        if s[i] == c { count = count + 1 }
        i = i + 1
    }
    return count
}

// Convert string to lowercase (in-place)
fn str_to_lower(s: *int8): void {
    let i: int64 = 0
    loop {
        let c: int64 = s[i]
        if c == 0 { break }
        if c >= 65 && c <= 90 {  // A-Z
            s[i] = c + 32
        }
        i = i + 1
    }
}

// Convert string to uppercase (in-place)
fn str_to_upper(s: *int8): void {
    let i: int64 = 0
    loop {
        let c: int64 = s[i]
        if c == 0 { break }
        if c >= 97 && c <= 122 {  // a-z
            s[i] = c - 32
        }
        i = i + 1
    }
}

// ============================================
// STRING SEARCH & COMPARISON
// ============================================

// Find substring in string. Returns index or -1.
fn str_find(haystack: *int8, needle: *int8, start: int64): int64 {
    let h_len: int64 = str_len(haystack)
    let n_len: int64 = str_len(needle)
    if n_len == 0 { return start }
    if n_len > h_len { return -1 }
    
    let i: int64 = start
    loop {
        if i + n_len > h_len { break }
        
        let is_match: int64 = 1
        let j: int64 = 0
        loop {
            if j >= n_len { break }
            if haystack[i + j] != needle[j] {
                is_match = 0
                break
            }
            j = j + 1
        }
        
        if is_match == 1 { return i }
        i = i + 1
    }
    return -1
}

// Check if string contains substring
fn str_contains(s: *int8, sub: *int8): bool {
    return str_find(s, sub, 0) >= 0
}

// Check if string ends with suffix
fn str_ends_with(s: *int8, suffix: *int8): bool {
    let s_len: int64 = str_len(s)
    let f_len: int64 = str_len(suffix)
    if f_len > s_len { return false }
    let i: int64 = 0
    loop {
        if i >= f_len { break }
        if s[s_len - f_len + i] != suffix[i] { return false }
        i = i + 1
    }
    return true
}

// Check if two strings are equal
pub fn str_equals(a: *int8, b: *int8): bool {
    return str_compare(a, b) == 0
}

// ============================================
// STRING MANIPULATION
// ============================================

// Copy entire string including null terminator
pub fn str_copy(dst: *int8, src: *int8): void {
    let i: int64 = 0
    loop {
        let c: int64 = src[i]
        dst[i] = c
        if c == 0 { break }
        i = i + 1
    }
}

// Concatenate: appends src to dst (dst must have enough space)
fn str_concat(dst: *int8, src: *int8): void {
    let dlen: int64 = str_len(dst)
    let i: int64 = 0
    loop {
        let c: int64 = src[i]
        dst[dlen + i] = c
        if c == 0 { break }
        i = i + 1
    }
}

// Get substring: copies n chars from src starting at offset into dst
fn str_substring(src: *int8, offset: int64, n: int64, dst: *int8): void {
    let i: int64 = 0
    loop {
        if i >= n { break }
        dst[i] = src[offset + i]
        i = i + 1
    }
    dst[n] = 0
}

// Trim leading whitespace (modifies in-place, returns new start pointer)
fn str_lstrip(s: *int8): *int8 {
    let p: *int8 = s
    loop {
        let c: int64 = p[0]
        if c != 32 && c != 9 && c != 10 && c != 13 { break }
        p = p + 1
    }
    return p
}

// Trim trailing whitespace (modifies in-place, sets null terminator)
fn str_rstrip(s: *int8): void {
    let len: int64 = str_len(s)
    if len == 0 { return }
    loop {
        if len == 0 { break }
        let c: int64 = s[len - 1]
        if c != 32 && c != 9 && c != 10 && c != 13 { break }
        len = len - 1
    }
    s[len] = 0
}

// Trim both sides
fn str_trim(s: *int8): *int8 {
    str_rstrip(s)
    return str_lstrip(s)
}

// Repeat string n times into dst
fn str_repeat(src: *int8, n: int64, dst: *int8): void {
    let src_len: int64 = str_len(src)
    let pos: int64 = 0
    let k: int64 = 0
    loop {
        if k >= n { break }
        let i: int64 = 0
        loop {
            if i >= src_len { break }
            dst[pos] = src[i]
            pos = pos + 1
            i = i + 1
        }
        k = k + 1
    }
    dst[pos] = 0
}

// Join: concatenates n strings separated by delimiter into dst
// strs is array of *int8 pointers (each pointer stored as int64)
fn str_join(strs: *int64, n: int64, delimiter: *int8, dst: *int8): void {
    let pos: int64 = 0
    let dlen: int64 = str_len(delimiter)
    let k: int64 = 0
    loop {
        if k >= n { break }
        if k > 0 {
            let d: int64 = 0
            loop {
                if d >= dlen { break }
                dst[pos] = delimiter[d]
                pos = pos + 1
                d = d + 1
            }
        }
        let part: *int8 = strs[k] as *int8
        let i: int64 = 0
        loop {
            let c: int64 = part[i]
            if c == 0 { break }
            dst[pos] = c
            pos = pos + 1
            i = i + 1
        }
        k = k + 1
    }
    dst[pos] = 0
}

// ============================================
// STRING ↔ INT CONVERSION
// ============================================

// Convert int64 to string. Writes into buf. Returns length.
fn int_to_str(val: int64, buf: *int8): int64 {
    if val == 0 {
        buf[0] = 48  // '0'
        buf[1] = 0
        return 1
    }
    
    let negative: int64 = 0
    let v: int64 = val
    if val < 0 {
        negative = 1
        v = 0 - val
    }
    
    // Build digits in reverse
    let temp: *int8 = alloc(32) as *int8
    let len: int64 = 0
    loop {
        if v == 0 { break }
        let digit: int64 = v % 10
        temp[len] = digit + 48
        len = len + 1
        v = v / 10
    }
    
    // Write to buf in correct order
    let pos: int64 = 0
    if negative == 1 {
        buf[0] = 45  // '-'
        pos = 1
    }
    
    let i: int64 = len - 1
    loop {
        if i < 0 { break }
        buf[pos] = temp[i]
        pos = pos + 1
        i = i - 1
    }
    buf[pos] = 0
    return pos
}

// Parse int64 from string. Returns parsed value.
fn str_to_int(s: *int8): int64 {
    let result: int64 = 0
    let i: int64 = 0
    let negative: int64 = 0
    
    // Skip leading whitespace
    loop {
        let c: int64 = s[i]
        if c != 32 && c != 9 { break }
        i = i + 1
    }
    
    // Check sign
    if s[i] == 45 {  // '-'
        negative = 1
        i = i + 1
    }
    if s[i] == 43 {  // '+'
        i = i + 1
    }
    
    // Parse digits
    loop {
        let c: int64 = s[i]
        if c < 48 || c > 57 { break }  // non-digit
        result = result * 10 + (c - 48)
        i = i + 1
    }
    
    if negative == 1 { return 0 - result }
    return result
}

// ============================================
// SPLIT
// ============================================

// Split string by delimiter. Writes start indices into indices array.
// Returns number of parts found.
// Each part is identified by (start_index, length) in the original string.
fn str_split_count(s: *int8, delimiter: *int8): int64 {
    let count: int64 = 1
    let dlen: int64 = str_len(delimiter)
    if dlen == 0 { return 1 }
    
    let pos: int64 = 0
    loop {
        let found: int64 = str_find(s, delimiter, pos)
        if found < 0 { break }
        count = count + 1
        pos = found + dlen
    }
    return count
}
