// Noodle Standard Library - Regex Module
// Regular expression operations
// Copyright (c) 2026 Michael van Erp

// Basic Matching

// Check if string matches regex pattern
pub fn matches(text: str, pattern: str): bool
    // Built-in fn - implemented in runtime
    return __builtin_regex_matches(text, pattern)

// Check if string contains a match for the pattern
fn contains(text: str, pattern: str): bool
    // Built-in fn - implemented in runtime
    return __builtin_regex_contains(text, pattern)

// Search Operations

// Find first match position, returns -1 if not found
pub fn find(text: str, pattern: str): int
    // Built-in fn - implemented in runtime
    return __builtin_regex_find(text, pattern)

// Find all match positions as array of indices
fn find_all_positions(text: str, pattern: str): [int]
    // Built-in fn - implemented in runtime
    return __builtin_regex_find_all_positions(text, pattern)

// Get first matched string
fn first_match(text: str, pattern: str): str
    // Built-in fn - implemented in runtime
    return __builtin_regex_first_match(text, pattern)

// Get all matched strings as array
fn all_matches(text: str, pattern: str): [str]
    // Built-in fn - implemented in runtime
    return __builtin_regex_all_matches(text, pattern)

// Count number of matches
fn count(text: str, pattern: str): int
    // Built-in fn - implemented in runtime
    return __builtin_regex_count(text, pattern)

// Replacement Operations

// Replace first match with replacement string
pub fn replace(text: str, pattern: str, replacement: str): str
    // Built-in fn - implemented in runtime
    return __builtin_regex_replace(text, pattern, replacement)

// Replace all matches with replacement string
fn replace_all(text: str, pattern: str, replacement: str): str
    // Built-in fn - implemented in runtime
    return __builtin_regex_replace_all(text, pattern, replacement)

// Replace using callback (returns text with modifications)
// callback receives each match and returns replacement
fn replace_callback(text: str, pattern: str): str
    // Built-in fn - implemented in runtime
    // Note: Full callback support requires runtime implementation
    return __builtin_regex_replace_callback(text, pattern)

// Splitting Operations

// Split string by regex pattern
pub fn split(text: str, pattern: str): [str]
    // Built-in fn - implemented in runtime
    return __builtin_regex_split(text, pattern)

// Split string with limit on number of splits
fn split_limit(text: str, pattern: str, limit: int): [str]
    // Built-in fn - implemented in runtime
    return __builtin_regex_split_limit(text, pattern, limit)

// Group/Capture Operations

// Get capture groups from first match
fn groups(text: str, pattern: str): [str]
    // Built-in fn - implemented in runtime
    return __builtin_regex_groups(text, pattern)

// Get named capture group value
fn named_group(text: str, pattern: str, group_name: str): str
    // Built-in fn - implemented in runtime
    return __builtin_regex_named_group(text, pattern, group_name)

// Get all capture groups from all matches
fn all_groups(text: str, pattern: str): [[str]]
    // Built-in fn - implemented in runtime
    return __builtin_regex_all_groups(text, pattern)

// Match Information

// Get match start position
fn match_start(text: str, pattern: str): int
    // Built-in fn - implemented in runtime
    return __builtin_regex_match_start(text, pattern)

// Get match end position
fn match_end(text: str, pattern: str): int
    // Built-in fn - implemented in runtime
    return __builtin_regex_match_end(text, pattern)

// Get match length
fn match_length(text: str, pattern: str): int
    let start: int = match_start(text, pattern)
    let end: int = match_end(text, pattern)
    if (start == -1):
        return 0
    return end - start

// Validation Helpers

// Check if string is a valid email
fn is_email(text: str): bool
    return matches(text, "^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}$")

// Check if string is a valid URL
fn is_url(text: str): bool
    return matches(text, "^https?://[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}(/.*)?$")

// Check if string is a valid phone number (international)
fn is_phone(text: str): bool
    return matches(text, "^\\+?[0-9]{1,4}[\\s-]?[0-9]{1,14}$")

// Check if string contains only digits
fn is_digits(text: str): bool
    return matches(text, "^[0-9]+$")

// Check if string is a valid integer
fn is_integer(text: str): bool
    return matches(text, "^-?[0-9]+$")

// Check if string is a valid decimal number
fn is_decimal(text: str): bool
    return matches(text, "^-?[0-9]+(\\.[0-9]+)?$")

// Check if string is valid hexadecimal
fn is_hex(text: str): bool
    return matches(text, "^[0-9a-fA-F]+$")

// Check if string is a valid UUID
fn is_uuid(text: str): bool
    return matches(text, "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

// Check if string is valid IPv4 address
fn is_ipv4(text: str): bool
    return matches(text, "^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$")

// Check if string contains whitespace
fn has_whitespace(text: str): bool
    return contains(text, "\\s")

// Check if string is only whitespace
fn is_whitespace(text: str): bool
    return matches(text, "^\\s*$")

// Check if string is a valid identifier (letters, digits, underscore, not starting with digit)
fn is_identifier(text: str): bool
    return matches(text, "^[a-zA-Z_][a-zA-Z0-9_]*$")

// Check if string is valid date (YYYY-MM-DD)
fn is_date_iso(text: str): bool
    return matches(text, "^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$")

// Check if string is valid time (HH:MM:SS)
fn is_time_iso(text: str): bool
    return matches(text, "^([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]$")

// Extraction Helpers

// Extract all numbers from string
fn extract_numbers(text: str): [str]
    return all_matches(text, "-?[0-9]+(\\.[0-9]+)?")

// Extract all words from string
fn extract_words(text: str): [str]
    return all_matches(text, "[a-zA-Z]+")

// Extract all URLs from string
fn extract_urls(text: str): [str]
    return all_matches(text, "https?://[^\\s]+")

// Extract all emails from string
fn extract_emails(text: str): [str]
    return all_matches(text, "[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}")

// Extract hashtags from string
fn extract_hashtags(text: str): [str]
    return all_matches(text, "#[a-zA-Z0-9_]+")

// Extract mentions from string (e.g., @username)
fn extract_mentions(text: str): [str]
    return all_matches(text, "@[a-zA-Z0-9_]+")

// Cleanup Operations

// Remove all whitespace
fn remove_whitespace(text: str): str
    return replace_all(text, "\\s", "")

// Remove all digits
fn remove_digits(text: str): str
    return replace_all(text, "[0-9]", "")

// Remove all non-digits
fn remove_non_digits(text: str): str
    return replace_all(text, "[^0-9]", "")

// Remove all letters
fn remove_letters(text: str): str
    return replace_all(text, "[a-zA-Z]", "")

// Remove all non-alphanumeric characters
fn remove_non_alphanumeric(text: str): str
    return replace_all(text, "[^a-zA-Z0-9]", "")

// Remove all punctuation
fn remove_punctuation(text: str): str
    return replace_all(text, "[.,!?;:'\"\\-()\\[\\]{}]", "")

// Collapse multiple whitespaces to single space
fn collapse_whitespace(text: str): str
    return replace_all(text, "\\s+", " ")

// Pattern Escaping

// Escape special regex characters in string
pub fn escape(text: str): str
    // Built-in fn - implemented in runtime
    return __builtin_regex_escape(text)

// Compile and Cache

// Compile regex pattern for reuse (returns pattern handle)
pub fn compile(pattern: str): int
    // Built-in fn - implemented in runtime
    return __builtin_regex_compile(pattern)

// Check if pattern is valid
fn is_valid_pattern(pattern: str): bool
    // Built-in fn - implemented in runtime
    return __builtin_regex_is_valid(pattern)

// Get error message for invalid pattern
fn pattern_error(pattern: str): str
    // Built-in fn - implemented in runtime
    return __builtin_regex_error(pattern)
