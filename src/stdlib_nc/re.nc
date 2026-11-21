// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// re.nc - Regular Expression Module for Noodle
// Provides regex operations: match, search, findall, sub, split

// re_match - Check if the pattern matches at the beginning of the string
// Returns: match object on success, null on failure
func re_match(pattern, string) {
    // Match pattern at the start of string
    // Equivalent to Python's re.match()
    return __regex_match(pattern, string);
}

// re_search - Search for pattern anywhere in the string
// Returns: match object on first match, null on failure
func re_search(pattern, string) {
    // Search for pattern anywhere in string
    // Equivalent to Python's re.search()
    return __regex_search(pattern, string);
}

// re_findall - Find all non-overlapping matches in string
// Returns: array of matched strings or groups
func re_findall(pattern, string) {
    // Find all non-overlapping matches
    // Equivalent to Python's re.findall()
    return __regex_findall(pattern, string);
}

// re_sub - Replace occurrences of pattern with replacement
// count: maximum number of replacements (0 = all)
// Returns: new string with replacements
func re_sub(pattern, replacement, string, count = 0) {
    // Substitute pattern with replacement
    // Equivalent to Python's re.sub()
    // Supports backreferences like \1, \g<name>
    return __regex_sub(pattern, replacement, string, count);
}

// re_split - Split string by pattern occurrences
// maxsplit: maximum number of splits (0 = all)
// Returns: array of string parts
func re_split(pattern, string, maxsplit = 0) {
    // Split string by pattern
    // Equivalent to Python's re.split()
    return __regex_split(pattern, string, maxsplit);
}

// re_compile - Compile a pattern for reuse
// Returns: compiled pattern object
func re_compile(pattern, flags = 0) {
    // Compile pattern for efficient reuse
    // Equivalent to Python's re.compile()
    return __regex_compile(pattern, flags);
}

// Pattern flags
const IGNORECASE = 1;    // Case-insensitive matching
const MULTILINE = 2;     // ^ and $ match line boundaries
const DOTALL = 4;        // . matches newline
const UNICODE = 8;       // Unicode matching
const VERBOSE = 16;      // Verbose mode (ignore whitespace)

// Export public API
export re_match, re_search, re_findall, re_sub, re_split, re_compile;
export IGNORECASE, MULTILINE, DOTALL, UNICODE, VERBOSE;
