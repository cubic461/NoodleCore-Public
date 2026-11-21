// pathlib.nc - NoodleCore Pathlib Module
// Object-oriented path manipulation with Path struct
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Provides:
// - Path struct for path operations
// - exists(), is_file(), is_dir() via FFI
// - join(), parent, name, suffix properties
// - Chainable path operations

use "memory.nc"
use "types.nc"

// ========================================
// CONSTANTS
// ========================================

let PATHLIB_MAX_PATH: int64 = 4096
let PATHLIB_SEPARATOR_CHAR: int8 = 92   // '\' on Windows
let PATHLIB_SEPARATOR_STR: str = "\\"

// ========================================
// EXTERN DECLARATIONS (FFI to OS)
// ========================================

// Path existence and type checking
extern fn __builtin_path_exists(p: *int8): bool
extern fn __builtin_path_is_file(p: *int8): bool
extern fn __builtin_path_is_dir(p: *int8): bool

// Path operations
extern fn __builtin_path_join(a: *int8, b: *int8): *int8
extern fn __builtin_path_dirname(p: *int8): *int8
extern fn __builtin_path_basename(p: *int8): *int8
extern fn __builtin_path_extension(p: *int8): *int8
extern fn __builtin_path_absolute(p: *int8): *int8
extern fn __builtin_path_canonical(p: *int8): *int8

// String operations
extern fn __builtin_string_length(s: *int8): int64
extern fn __builtin_string_concat(a: *int8, b: *int8): *int8
extern fn __builtin_string_substring(s: *int8, start: int64, end: int64): *int8
extern fn __builtin_string_equals(a: *int8, b: *int8): bool

// Memory operations
extern fn noodle_alloc(size: int64): *void
extern fn __builtin_free(ptr: *void): void
extern fn __builtin_copy(dst: *void, src: *void, size: int64): void

// ========================================
// PATH STRUCT
// ========================================

// Path struct - holds path string and cached properties
type Path = struct {
    path: *int8,           // Path string (null-terminated)
    path_len: int64,       // Length of path string
    _parent_cache: *int8,  // Cached parent path
    _name_cache: *int8,    // Cached basename
    _suffix_cache: *int8,  // Cached extension
    _flags: int64          // Bit flags: bit 0=parent_cached, bit 1=name_cached, bit 2=suffix_cached
}

// Size of Path struct
fn path_sizeof(): int64 {
    return 48  // 6 fields * 8 bytes each
}

// ========================================
// PATH CONSTRUCTORS
// ========================================

// Create a new Path from string
fn path_new(path_str: *int8): *Path {
    // Allocate Path struct
    let path_ptr: *Path = noodle_alloc(path_sizeof()) as *Path
    
    if path_ptr == null {
        return null
    }
    
    // Copy path string
    let len: int64 = __builtin_string_length(path_str)
    let path_copy: *int8 = noodle_alloc(len + 1) as *int8
    
    if path_copy == null {
        __builtin_free(path_ptr as *void)
        return null
    }
    
    __builtin_copy(path_copy as *void, path_str as *void, len + 1)
    
    // Initialize Path struct
    path_ptr.path = path_copy
    path_ptr.path_len = len
    path_ptr._parent_cache = null
    path_ptr._name_cache = null
    path_ptr._suffix_cache = null
    path_ptr._flags = 0
    
    return path_ptr
}

// Create Path from two strings (joined)
fn path_join_new(a: *int8, b: *int8): *Path {
    let joined: *int8 = __builtin_path_join(a, b)
    if joined == null {
        return null
    }
    
    let result: *Path = path_new(joined)
    __builtin_free(joined as *void)
    return result
}

// Create Path from current working directory
fn path_cwd(): *Path {
    extern fn __builtin_path_cwd(): *int8
    let cwd: *int8 = __builtin_path_cwd()
    if cwd == null {
        return null
    }
    
    let result: *Path = path_new(cwd)
    __builtin_free(cwd as *void)
    return result
}

// ========================================
// PATH PROPERTIES
// ========================================

// Get parent directory path
// Returns new Path object for parent directory
fn path_parent(p: *Path): *Path {
    if p == null {
        return null
    }
    
    // Check cache
    if (p._flags & 1) != 0 {
        if p._parent_cache == null {
            return null
        }
        return path_new(p._parent_cache)
    }
    
    // Compute parent
    let parent_str: *int8 = __builtin_path_dirname(p.path)
    
    // Cache result
    p._parent_cache = parent_str
    p._flags = p._flags | 1
    
    // Create new Path from parent
    let result: *Path = path_new(parent_str)
    
    // Don't free parent_str - it's cached
    return result
}

// Get file/directory name (last component)
fn path_name(p: *Path): *int8 {
    if p == null {
        return null
    }
    
    // Check cache
    if (p._flags & 2) != 0 {
        return p._name_cache
    }
    
    // Compute name
    let name_str: *int8 = __builtin_path_basename(p.path)
    
    // Cache result
    p._name_cache = name_str
    p._flags = p._flags | 2
    
    return name_str
}

// Get file extension (including dot)
// Example: "file.txt" -> ".txt"
fn path_suffix(p: *Path): *int8 {
    if p == null {
        return null
    }
    
    // Check cache
    if (p._flags & 4) != 0 {
        return p._suffix_cache
    }
    
    // Compute suffix
    let suffix_str: *int8 = __builtin_path_extension(p.path)
    
    // Cache result
    p._suffix_cache = suffix_str
    p._flags = p._flags | 4
    
    return suffix_str
}

// Get file extension without dot
// Example: "file.txt" -> "txt"
fn path_suffix_only(p: *Path): *int8 {
    let suffix: *int8 = path_suffix(p)
    if suffix == null {
        return null
    }
    
    let len: int64 = __builtin_string_length(suffix)
    if len <= 1 {
        return null
    }
    
    // Skip the dot
    return __builtin_string_substring(suffix, 1, len)
}

// Get name without extension
// Example: "file.txt" -> "file"
fn path_stem(p: *Path): *int8 {
    let name: *int8 = path_name(p)
    if name == null {
        return null
    }
    
    let suffix: *int8 = path_suffix(p)
    if suffix == null {
        return name
    }
    
    let name_len: int64 = __builtin_string_length(name)
    let suffix_len: int64 = __builtin_string_length(suffix)
    
    if suffix_len >= name_len {
        return name
    }
    
    return __builtin_string_substring(name, 0, name_len - suffix_len)
}

// ========================================
// PATH EXISTENCE CHECKS
// ========================================

// Check if path exists (file or directory)
fn path_exists(p: *Path): bool {
    if p == null {
        return false
    }
    return __builtin_path_exists(p.path)
}

// Check if path is a regular file
fn path_is_file(p: *Path): bool {
    if p == null {
        return false
    }
    return __builtin_path_is_file(p.path)
}

// Check if path is a directory
fn path_is_dir(p: *Path): bool {
    if p == null {
        return false
    }
    return __builtin_path_is_dir(p.path)
}

// Check if path is absolute
fn path_is_absolute(p: *Path): bool {
    if p == null {
        return false
    }
    
    // On Windows, absolute paths start with drive letter (e.g., "C:\")
    // or UNC path (e.g., "\\server\share")
    if p.path_len < 1 {
        return false
    }
    
    // Check for drive letter (C:, D:, etc.)
    if p.path_len >= 2 {
        let first: int8 = p.path[0]
        let second: int8 = p.path[1]
        
        // Check if first char is letter and second is ':'
        if (first >= 65 && first <= 90) || (first >= 97 && first <= 122) {
            if second == 58 {  // ':'
                return true
            }
        }
    }
    
    // Check for UNC path (\\server)
    if p.path_len >= 2 {
        if p.path[0] == 92 && p.path[1] == 92 {  // \\
            return true
        }
    }
    
    return false
}

// Check if path is relative
fn path_is_relative(p: *Path): bool {
    return !path_is_absolute(p)
}

// ========================================
// PATH OPERATIONS
// ========================================

// Join this path with another component
// Returns new Path object
fn path_join(p: *Path, other: *int8): *Path {
    if p == null {
        return path_new(other)
    }
    if other == null {
        return path_new(p.path)
    }
    
    let joined: *int8 = __builtin_path_join(p.path, other)
    if joined == null {
        return null
    }
    
    let result: *Path = path_new(joined)
    __builtin_free(joined as *void)
    return result
}

// Join multiple path components
// Returns new Path object
fn path_join_all(p: *Path, parts: **int8, count: int64): *Path {
    if p == null {
        return null
    }
    
    let current: *Path = p
    let i: int64 = 0
    
    while i < count {
        current = path_join(current, parts[i])
        if current == null {
            return null
        }
        i = i + 1
    }
    
    return current
}

// Get absolute path
// Returns new Path object
fn path_absolute(p: *Path): *Path {
    if p == null {
        return null
    }
    
    let abs: *int8 = __builtin_path_absolute(p.path)
    if abs == null {
        return null
    }
    
    let result: *Path = path_new(abs)
    __builtin_free(abs as *void)
    return result
}

// Get canonical path (resolves symlinks, . and ..)
// Returns new Path object
fn path_canonical(p: *Path): *Path {
    if p == null {
        return null
    }
    
    let canon: *int8 = __builtin_path_canonical(p.path)
    if canon == null {
        return null
    }
    
    let result: *Path = path_new(canon)
    __builtin_free(canon as *void)
    return result
}

// ========================================
// PATH STRING UTILITIES
// ========================================

// Get path as string
fn path_to_string(p: *Path): *int8 {
    if p == null {
        return null
    }
    return p.path
}

// Get path length
fn path_len(p: *Path): int64 {
    if p == null {
        return 0
    }
    return p.path_len
}

// Check if two paths are equal
fn path_equals(a: *Path, b: *Path): bool {
    if a == null || b == null {
        return false
    }
    return __builtin_string_equals(a.path, b.path)
}

// Check if path ends with suffix
fn path_ends_with(p: *Path, suffix: *int8): bool {
    if p == null || suffix == null {
        return false
    }
    
    let suffix_len: int64 = __builtin_string_length(suffix)
    if suffix_len > p.path_len {
        return false
    }
    
    // Get end of path
    let end: *int8 = p.path + (p.path_len - suffix_len)
    return __builtin_string_equals(end, suffix)
}

// Check if path has extension (case-insensitive)
fn path_has_extension(p: *Path, ext: *int8): bool {
    if p == null || ext == null {
        return false
    }
    
    let suffix: *int8 = path_suffix_only(p)
    if suffix == null {
        return false
    }
    
    // Case-insensitive comparison
    // For now, use simple equals (runtime may provide case-insensitive)
    return __builtin_string_equals(suffix, ext)
}

// ========================================
// PATH MANIPULATION
// ========================================

// Add/replace extension
// Returns new Path with modified extension
fn path_with_suffix(p: *Path, new_suffix: *int8): *Path {
    if p == null {
        return null
    }
    
    let stem: *int8 = path_stem(p)
    if stem == null {
        return null
    }
    
    // Concatenate stem + new_suffix
    let new_path: *int8 = __builtin_string_concat(stem, new_suffix)
    if new_path == null {
        return null
    }
    
    let result: *Path = path_new(new_path)
    __builtin_free(new_path as *void)
    return result
}

// Get parent of parent (../..)
fn path_grandparent(p: *Path): *Path {
    let parent: *Path = path_parent(p)
    if parent == null {
        return null
    }
    
    let grandparent: *Path = path_parent(parent)
    path_free(parent)
    return grandparent
}

// ========================================
// PATH CLEANUP
// ========================================

// Free Path struct and cached strings
fn path_free(p: *Path): void {
    if p == null {
        return
    }
    
    // Free path string
    if p.path != null {
        __builtin_free(p.path as *void)
    }
    
    // Free cached strings
    if p._parent_cache != null {
        __builtin_free(p._parent_cache as *void)
    }
    if p._name_cache != null {
        __builtin_free(p._name_cache as *void)
    }
    if p._suffix_cache != null {
        __builtin_free(p._suffix_cache as *void)
    }
    
    // Free struct itself
    __builtin_free(p as *void)
}

// ========================================
// CONVENIENCE FUNCTIONS
// ========================================

// Quick check: does path exist?
fn pathlib_exists(path_str: *int8): bool {
    return __builtin_path_exists(path_str)
}

// Quick check: is path a file?
fn pathlib_is_file(path_str: *int8): bool {
    return __builtin_path_is_file(path_str)
}

// Quick check: is path a directory?
fn pathlib_is_dir(path_str: *int8): bool {
    return __builtin_path_is_dir(path_str)
}

// Quick join: join two path strings
fn pathlib_join(a: *int8, b: *int8): *int8 {
    return __builtin_path_join(a, b)
}

// Quick parent: get parent directory string
fn pathlib_parent(path_str: *int8): *int8 {
    return __builtin_path_dirname(path_str)
}

// Quick name: get basename string
fn pathlib_name(path_str: *int8): *int8 {
    return __builtin_path_basename(path_str)
}

// Quick suffix: get extension string
fn pathlib_suffix(path_str: *int8): *int8 {
    return __builtin_path_extension(path_str)
}

// ========================================
// EXAMPLE USAGE
// ========================================

// Example: Using Path struct
// 
// let p: *Path = path_new("C:\\Users\\test\\file.txt")
// 
// if path_exists(p):
//     print("Path exists!")
// 
// let parent: *Path = path_parent(p)
// print(path_to_string(parent))  // "C:\Users\test"
// 
// print(path_name(p))     // "file.txt"
// print(path_stem(p))     // "file"
// print(path_suffix(p))   // ".txt"
// 
// let new_path: *Path = path_join(parent, "other.txt")
// print(path_to_string(new_path))  // "C:\Users\test\other.txt"
// 
// path_free(p)
// path_free(parent)
// path_free(new_path)

// ========================================
// ITERATOR SUPPORT (for future use)
// ========================================

// Path iterator state
type PathIter = struct {
    parts: **int8,    // Array of path components
    count: int64,     // Total number of parts
    index: int64,     // Current index
    path: *Path       // Original path (for reference)
}

// Create iterator over path parts
// Example: "C:\Users\test\file.txt" -> ["C:", "Users", "test", "file.txt"]
fn path_iter_new(p: *Path): *PathIter {
    if p == null {
        return null
    }
    
    extern fn __builtin_path_split_all(p: *int8): **int8
    extern fn __builtin_path_split_count(p: *int8): int64
    
    let parts: **int8 = __builtin_path_split_all(p.path)
    let count: int64 = __builtin_path_split_count(p.path)
    
    if parts == null {
        return null
    }
    
    let iter: *PathIter = noodle_alloc(32) as *PathIter  // 4 fields * 8 bytes
    
    if iter == null {
        return null
    }
    
    iter.parts = parts
    iter.count = count
    iter.index = 0
    iter.path = p
    
    return iter
}

// Get next part from iterator
fn path_iter_next(iter: *PathIter): *int8 {
    if iter == null {
        return null
    }
    
    if iter.index >= iter.count {
        return null
    }
    
    let part: *int8 = iter.parts[iter.index]
    iter.index = iter.index + 1
    return part
}

// Check if iterator has more parts
fn path_iter_has_next(iter: *PathIter): bool {
    if iter == null {
        return false
    }
    return iter.index < iter.count
}

// Free iterator
fn path_iter_free(iter: *PathIter): void {
    if iter == null {
        return
    }
    
    // Free parts array (assuming runtime allocated it as single block)
    if iter.parts != null {
        extern fn __builtin_path_split_free(parts: **int8): void
        __builtin_path_split_free(iter.parts)
    }
    
    __builtin_free(iter as *void)
}
