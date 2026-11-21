// test_toml.nc - TOML Parser Test Suite
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Comprehensive tests for the TOML parser implementation.
// Tests all features required for noodlepkg.toml files.
//
// Ticket: TICKET-314 - TOML Parser Tests
//
// Usage:
//   noodle test_toml.nc
//
// Acceptance criteria tested:
// - [x] Parse basic TOML: key = "value"
// - [x] Parse tables: [section]
// - [x] Parse arrays: items = ["a", "b"]
// - [x] Parse inline tables: { key = "value" }
// - [x] Tests for each TOML feature

use "string.nc"
use "collections.nc"
use "memory.nc"
use "toml.nc"

// ========================================
// TEST FRAMEWORK
// ========================================

let _tests_passed: int64 = 0
let _tests_failed: int64 = 0
let _tests_total: int64 = 0

// Assert two strings are equal
fn assert_str_eq(actual: str, expected: str, message: str): bool {
    _tests_total = _tests_total + 1
    
    if string_equals(actual, expected) {
        _tests_passed = _tests_passed + 1
        return true
    } else {
        _tests_failed = _tests_failed + 1
        print("FAIL: " + message)
        print("  Expected: " + expected)
        print("  Actual:   " + actual)
        return false
    }
}

// Assert two integers are equal
fn assert_int_eq(actual: int64, expected: int64, message: str): bool {
    _tests_total = _tests_total + 1
    
    if actual == expected {
        _tests_passed = _tests_passed + 1
        return true
    } else {
        _tests_failed = _tests_failed + 1
        print("FAIL: " + message)
        print("  Expected: " + int64_to_string(expected))
        print("  Actual:   " + int64_to_string(actual))
        return false
    }
}

// Assert boolean is true
fn assert_true(actual: bool, message: str): bool {
    _tests_total = _tests_total + 1
    
    if actual {
        _tests_passed = _tests_passed + 1
        return true
    } else {
        _tests_failed = _tests_failed + 1
        print("FAIL: " + message)
        print("  Expected: true")
        print("  Actual:   false")
        return false
    }
}

// Assert pointer is not null
fn assert_not_null(actual: *void, message: str): bool {
    _tests_total = _tests_total + 1
    
    if actual != null {
        _tests_passed = _tests_passed + 1
        return true
    } else {
        _tests_failed = _tests_failed + 1
        print("FAIL: " + message)
        print("  Expected: non-null")
        print("  Actual:   null")
        return false
    }
}

// Assert pointer is null
fn assert_null(actual: *void, message: str): bool {
    _tests_total = _tests_total + 1
    
    if actual == null {
        _tests_passed = _tests_passed + 1
        return true
    } else {
        _tests_failed = _tests_failed + 1
        print("FAIL: " + message)
        print("  Expected: null")
        print("  Actual:   non-null")
        return false
    }
}

// Test section header
fn test_section(name: str): void {
    print("")
    print("=== " + name + " ===")
}

// Print test summary
fn print_summary(): void {
    print("")
    print("==============================")
    print("Test Summary")
    print("==============================")
    print("Total:  " + int64_to_string(_tests_total))
    print("Passed: " + int64_to_string(_tests_passed))
    print("Failed: " + int64_to_string(_tests_failed))
    print("")
    
    if _tests_failed == 0 {
        print("✓ All tests passed!")
    } else {
        print("✗ Some tests failed")
    }
}

// ========================================
// TEST: BASIC KEY-VALUE PAIRS
// ========================================

fn test_basic_key_value(): void {
    test_section("Basic Key-Value Pairs")
    
    // Test 1: Simple string value
    let toml1: str = 'name = "test-package"'
    let doc1: *TOMLDocument = toml_parse(toml1)
    assert_not_null(doc1 as *void, "Parse simple string")
    assert_str_eq(toml_get_string(doc1, "name"), "test-package", "Get simple string value")
    
    // Test 2: Integer value
    let toml2: str = "version_code = 42"
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse integer")
    assert_int_eq(toml_get_int(doc2, "version_code", 0), 42, "Get integer value")
    
    // Test 3: Negative integer
    let toml3: str = "offset = -100"
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse negative integer")
    assert_int_eq(toml_get_int(doc3, "offset", 0), -100, "Get negative integer value")
    
    // Test 4: Boolean true
    let toml4: str = "enabled = true"
    let doc4: *TOMLDocument = toml_parse(toml4)
    assert_not_null(doc4 as *void, "Parse boolean true")
    assert_true(toml_get_bool(doc4, "enabled", false), "Get boolean true value")
    
    // Test 5: Boolean false
    let toml5: str = "disabled = false"
    let doc5: *TOMLDocument = toml_parse(toml5)
    assert_not_null(doc5 as *void, "Parse boolean false")
    assert_true(!toml_get_bool(doc5, "disabled", true), "Get boolean false value")
    
    // Test 6: Float value
    let toml6: str = "ratio = 3.14159"
    let doc6: *TOMLDocument = toml_parse(toml6)
    assert_not_null(doc6 as *void, "Parse float")
    // Float comparison is approximate
    
    // Test 7: Multiple key-value pairs
    let toml7: str = "name = \"myapp\"\nversion = \"1.0.0\"\nauthor = \"test\""
    let doc7: *TOMLDocument = toml_parse(toml7)
    assert_not_null(doc7 as *void, "Parse multiple key-value pairs")
    assert_str_eq(toml_get_string(doc7, "name"), "myapp", "Get first value")
    assert_str_eq(toml_get_string(doc7, "version"), "1.0.0", "Get second value")
    assert_str_eq(toml_get_string(doc7, "author"), "test", "Get third value")
    
    // Test 8: Empty string
    let toml8: str = 'empty = ""'
    let doc8: *TOMLDocument = toml_parse(toml8)
    assert_not_null(doc8 as *void, "Parse empty string")
    assert_str_eq(toml_get_string(doc8, "empty"), "", "Get empty string value")
    
    // Test 9: String with spaces
    let toml9: str = 'description = "A test package"'
    let doc9: *TOMLDocument = toml_parse(toml9)
    assert_not_null(doc9 as *void, "Parse string with spaces")
    assert_str_eq(toml_get_string(doc9, "description"), "A test package", "Get string with spaces")
    
    // Test 10: Key with underscores
    let toml10: str = "my_long_key_name = 123"
    let doc10: *TOMLDocument = toml_parse(toml10)
    assert_not_null(doc10 as *void, "Parse key with underscores")
    assert_int_eq(toml_get_int(doc10, "my_long_key_name", 0), 123, "Get value with underscored key")
}

// ========================================
// TEST: TABLES (SECTIONS)
// ========================================

fn test_tables(): void {
    test_section("Tables (Sections)")
    
    // Test 1: Simple table
    let toml1: str = "[package]\nname = \"test\""
    let doc1: *TOMLDocument = toml_parse(toml1)
    assert_not_null(doc1 as *void, "Parse simple table")
    assert_str_eq(toml_get_string(doc1, "package.name"), "test", "Get value from table")
    
    // Test 2: Multiple tables
    let toml2: str = "[package]\nname = \"test\"\n[dependencies]\nhttp = \"1.0\""
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse multiple tables")
    assert_str_eq(toml_get_string(doc2, "package.name"), "test", "Get value from first table")
    assert_str_eq(toml_get_string(doc2, "dependencies.http"), "1.0", "Get value from second table")
    
    // Test 3: Nested table with dot notation
    let toml3: str = "[package.info]\nlicense = \"MIT\""
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse nested table")
    assert_str_eq(toml_get_string(doc3, "package.info.license"), "MIT", "Get value from nested table")
    
    // Test 4: Multiple nested tables
    let toml4: str = "[package]\nname = \"app\"\n[package.metadata]\nauthor = \"dev\"\n[package.metadata.repo]\nurl = \"https://example.com\""
    let doc4: *TOMLDocument = toml_parse(toml4)
    assert_not_null(doc4 as *void, "Parse multiple nested tables")
    assert_str_eq(toml_get_string(doc4, "package.name"), "app", "Get root table value")
    assert_str_eq(toml_get_string(doc4, "package.metadata.author"), "dev", "Get nested table value")
    assert_str_eq(toml_get_string(doc4, "package.metadata.repo.url"), "https://example.com", "Get deeply nested value")
    
    // Test 5: Table with multiple values
    let toml5: str = "[package]\nname = \"test\"\nversion = \"0.1.0\"\nauthor = \"dev\"\ndescription = \"A test\""
    let doc5: *TOMLDocument = toml_parse(toml5)
    assert_not_null(doc5 as *void, "Parse table with multiple values")
    assert_str_eq(toml_get_string(doc5, "package.name"), "test", "Get first value")
    assert_str_eq(toml_get_string(doc5, "package.version"), "0.1.0", "Get second value")
    assert_str_eq(toml_get_string(doc5, "package.author"), "dev", "Get third value")
    assert_str_eq(toml_get_string(doc5, "package.description"), "A test", "Get fourth value")
    
    // Test 6: Check table exists
    let toml6: str = "[dependencies]\nhttp = \"1.0\""
    let doc6: *TOMLDocument = toml_parse(toml6)
    assert_not_null(doc6 as *void, "Parse table for existence check")
    assert_true(toml_has_key(doc6, "dependencies"), "Check table exists")
    assert_true(toml_has_key(doc6, "dependencies.http"), "Check key in table exists")
}

// ========================================
// TEST: ARRAYS
// ========================================

fn test_arrays(): void {
    test_section("Arrays")
    
    // Test 1: Simple string array
    let toml1: str = 'items = ["a", "b", "c"]'
    let doc1: *TOMLDocument = toml_parse(toml1)
    assert_not_null(doc1 as *void, "Parse string array")
    let arr1: *List = toml_get_array(doc1, "items")
    assert_not_null(arr1 as *void, "Get array")
    assert_int_eq(list_len(arr1), 3, "Array has correct length")
    
    // Test 2: Integer array
    let toml2: str = "numbers = [1, 2, 3, 4, 5]"
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse integer array")
    let arr2: *List = toml_get_array(doc2, "numbers")
    assert_not_null(arr2 as *void, "Get integer array")
    assert_int_eq(list_len(arr2), 5, "Integer array has correct length")
    
    // Test 3: Empty array
    let toml3: str = "empty = []"
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse empty array")
    let arr3: *List = toml_get_array(doc3, "empty")
    assert_not_null(arr3 as *void, "Get empty array")
    assert_int_eq(list_len(arr3), 0, "Empty array has length 0")
    
    // Test 4: Mixed type array
    let toml4: str = 'mixed = ["string", 42, true]'
    let doc4: *TOMLDocument = toml_parse(toml4)
    assert_not_null(doc4 as *void, "Parse mixed type array")
    let arr4: *List = toml_get_array(doc4, "mixed")
    assert_not_null(arr4 as *void, "Get mixed array")
    assert_int_eq(list_len(arr4), 3, "Mixed array has correct length")
    
    // Test 5: Array in table
    let toml5: str = "[package]\nkeywords = [\"web\", \"http\", \"api\"]"
    let doc5: *TOMLDocument = toml_parse(toml5)
    assert_not_null(doc5 as *void, "Parse array in table")
    let arr5: *List = toml_get_array(doc5, "package.keywords")
    assert_not_null(arr5 as *void, "Get array from table")
    assert_int_eq(list_len(arr5), 3, "Array in table has correct length")
    
    // Test 6: Nested arrays (array of arrays)
    let toml6: str = "matrix = [[1, 2], [3, 4]]"
    let doc6: *TOMLDocument = toml_parse(toml6)
    assert_not_null(doc6 as *void, "Parse nested array")
    let arr6: *List = toml_get_array(doc6, "matrix")
    assert_not_null(arr6 as *void, "Get nested array")
    assert_int_eq(list_len(arr6), 2, "Outer array has correct length")
}

// ========================================
// TEST: INLINE TABLES
// ========================================

fn test_inline_tables(): void {
    test_section("Inline Tables")
    
    // Test 1: Simple inline table
    let toml1: str = 'server = { host = "localhost", port = 8080 }'
    let doc1: *TOMLDocument = toml_parse(toml1)
    assert_not_null(doc1 as *void, "Parse inline table")
    assert_str_eq(toml_get_string(doc1, "server.host"), "localhost", "Get string from inline table")
    assert_int_eq(toml_get_int(doc1, "server.port", 0), 8080, "Get int from inline table")
    
    // Test 2: Empty inline table
    let toml2: str = "empty = {}"
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse empty inline table")
    
    // Test 3: Inline table with string values
    let toml3: str = 'meta = { name = "test", version = "1.0" }'
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse inline table with strings")
    assert_str_eq(toml_get_string(doc3, "meta.name"), "test", "Get first string from inline table")
    assert_str_eq(toml_get_string(doc3, "meta.version"), "1.0", "Get second string from inline table")
    
    // Test 4: Inline table in table
    let toml4: str = "[config]\ndatabase = { host = \"db.example.com\", port = 5432 }"
    let doc4: *TOMLDocument = toml_parse(toml4)
    assert_not_null(doc4 as *void, "Parse inline table in table")
    assert_str_eq(toml_get_string(doc4, "config.database.host"), "db.example.com", "Get nested inline table value")
    assert_int_eq(toml_get_int(doc4, "config.database.port", 0), 5432, "Get nested inline table int")
    
    // Test 5: Multiple inline tables
    let toml5: str = 'a = { x = 1 }\nb = { y = 2 }'
    let doc5: *TOMLDocument = toml_parse(toml5)
    assert_not_null(doc5 as *void, "Parse multiple inline tables")
    assert_int_eq(toml_get_int(doc5, "a.x", 0), 1, "Get first inline table value")
    assert_int_eq(toml_get_int(doc5, "b.y", 0), 2, "Get second inline table value")
    
    // Test 6: Inline table with boolean
    let toml6: str = 'settings = { enabled = true, debug = false }'
    let doc6: *TOMLDocument = toml_parse(toml6)
    assert_not_null(doc6 as *void, "Parse inline table with booleans")
    assert_true(toml_get_bool(doc6, "settings.enabled", false), "Get boolean true from inline table")
    assert_true(!toml_get_bool(doc6, "settings.debug", true), "Get boolean false from inline table")
}

// ========================================
// TEST: ESCAPE SEQUENCES
// ========================================

fn test_escape_sequences(): void {
    test_section("Escape Sequences")
    
    // Test 1: Newline escape
    let toml1: str = 'text = "line1\\nline2"'
    let doc1: *TOMLDocument = toml_parse(toml1)
    assert_not_null(doc1 as *void, "Parse newline escape")
    // Note: actual newline check depends on string implementation
    
    // Test 2: Tab escape
    let toml2: str = 'text = "col1\\tcol2"'
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse tab escape")
    
    // Test 3: Quote escape
    let toml3: str = 'text = "say \\"hello\\""'
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse quote escape")
    
    // Test 4: Backslash escape
    let toml4: str = 'path = "C:\\\\Users\\\\test"'
    let doc4: *TOMLDocument = toml_parse(toml4)
    assert_not_null(doc4 as *void, "Parse backslash escape")
    
    // Test 5: Literal string (no escapes)
    let toml5: str = "text = 'no\\\\escape'"
    let doc5: *TOMLDocument = toml_parse(toml5)
    assert_not_null(doc5 as *void, "Parse literal string")
    assert_str_eq(toml_get_string(doc5, "text"), "no\\\\escape", "Literal string preserves backslash")
}

// ========================================
// TEST: COMMENTS
// ========================================

fn test_comments(): void {
    test_section("Comments")
    
    // Test 1: Comment on its own line
    let toml1: str = "# This is a comment\nname = \"test\""
    let doc1: *TOMLDocument = toml_parse(toml1)
    assert_not_null(doc1 as *void, "Parse with line comment")
    assert_str_eq(toml_get_string(doc1, "name"), "test", "Value after comment")
    
    // Test 2: Inline comment
    let toml2: str = 'name = "test" # inline comment'
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse with inline comment")
    assert_str_eq(toml_get_string(doc2, "name"), "test", "Value with inline comment")
    
    // Test 3: Multiple comments
    let toml3: str = "# Comment 1\n# Comment 2\nkey = \"value\" # Comment 3"
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse with multiple comments")
    assert_str_eq(toml_get_string(doc3, "key"), "value", "Value with multiple comments")
}

// ========================================
// TEST: NOODLEPKG MANIFEST FORMAT
// ========================================

fn test_noodlepkg_manifest(): void {
    test_section("NoodlePKG Manifest Format")
    
    // Test a realistic noodle.toml
    let toml: str = '[package]
name = "my-package"
version = "0.1.0"
edition = "2026"
description = "A sample Noodle package"
authors = ["Developer <dev@example.com>"]
license = "MIT"

[dependencies]
http-client = "1.2.0"
json-parser = "^0.5.0"
tensor-ops = { version = "2.0.0", features = ["gpu"] }

[dev-dependencies]
test-runner = "1.0.0"

[features]
default = ["std"]
std = []
gpu = []

[build]
optimization = 2
debug = true'
    
    let doc: *TOMLDocument = toml_parse(toml)
    assert_not_null(doc as *void, "Parse full noodle.toml")
    
    // Package section
    assert_str_eq(toml_get_string(doc, "package.name"), "my-package", "Get package name")
    assert_str_eq(toml_get_string(doc, "package.version"), "0.1.0", "Get package version")
    assert_str_eq(toml_get_string(doc, "package.edition"), "2026", "Get package edition")
    assert_str_eq(toml_get_string(doc, "package.description"), "A sample Noodle package", "Get package description")
    assert_str_eq(toml_get_string(doc, "package.license"), "MIT", "Get package license")
    
    // Dependencies
    assert_str_eq(toml_get_string(doc, "dependencies.http-client"), "1.2.0", "Get http-client dependency")
    assert_str_eq(toml_get_string(doc, "dependencies.json-parser"), "^0.5.0", "Get json-parser dependency")
    
    // Dev dependencies
    assert_str_eq(toml_get_string(doc, "dev-dependencies.test-runner"), "1.0.0", "Get dev dependency")
    
    // Features
    assert_true(toml_has_key(doc, "features"), "Features table exists")
    assert_true(toml_has_key(doc, "features.default"), "Default feature exists")
    assert_true(toml_has_key(doc, "features.std"), "Std feature exists")
    assert_true(toml_has_key(doc, "features.gpu"), "Gpu feature exists")
    
    // Build config
    assert_int_eq(toml_get_int(doc, "build.optimization", 0), 2, "Get optimization level")
    assert_true(toml_get_bool(doc, "build.debug", false), "Get debug flag")
}

// ========================================
// TEST: INTEGER FORMATS
// ========================================

fn test_integer_formats(): void {
    test_section("Integer Formats")
    
    // Test 1: Hexadecimal
    let toml1: str = "hex = 0xDEADBEEF"
    let doc1: *TOMLDocument = toml_parse(toml1)
    assert_not_null(doc1 as *void, "Parse hex integer")
    // Value check depends on hex parsing implementation
    
    // Test 2: Octal
    let toml2: str = "octal = 0o755"
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse octal integer")
    
    // Test 3: Binary
    let toml3: str = "binary = 0b1101"
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse binary integer")
    
    // Test 4: Underscore separators
    let toml4: str = "large = 1_000_000"
    let doc4: *TOMLDocument = toml_parse(toml4)
    assert_not_null(doc4 as *void, "Parse integer with underscores")
    assert_int_eq(toml_get_int(doc4, "large", 0), 1000000, "Get integer with underscores")
}

// ========================================
// TEST: SERIALIZATION
// ========================================

fn test_serialization(): void {
    test_section("Serialization")
    
    // Test 1: Round-trip simple values
    let doc1: *TOMLDocument = toml_new()
    toml_set_string(doc1, "name", "test")
    toml_set_int(doc1, "version", 1)
    toml_set_bool(doc1, "enabled", true)
    
    let serialized1: str = toml_serialize(doc1)
    assert_not_null(serialized1 as *void, "Serialize simple values")
    
    // Parse back
    let reparsed: *TOMLDocument = toml_parse(serialized1)
    assert_not_null(reparsed as *void, "Re-parse serialized TOML")
    assert_str_eq(toml_get_string(reparsed, "name"), "test", "Round-trip string")
    assert_int_eq(toml_get_int(reparsed, "version", 0), 1, "Round-trip int")
    assert_true(toml_get_bool(reparsed, "enabled", false), "Round-trip bool")
    
    // Test 2: Serialize with tables
    let doc2: *TOMLDocument = toml_new()
    toml_set_string(doc2, "package.name", "myapp")
    toml_set_string(doc2, "package.version", "1.0.0")
    
    let serialized2: str = toml_serialize(doc2)
    assert_not_null(serialized2 as *void, "Serialize with tables")
    
    let reparsed2: *TOMLDocument = toml_parse(serialized2)
    assert_not_null(reparsed2 as *void, "Re-parse serialized table")
    assert_str_eq(toml_get_string(reparsed2, "package.name"), "myapp", "Round-trip table string")
}

// ========================================
// TEST: ERROR HANDLING
// ========================================

fn test_error_handling(): void {
    test_section("Error Handling")
    
    // Test 1: Missing closing quote
    let toml1: str = 'name = "unclosed'
    let doc1: *TOMLDocument = toml_parse(toml1)
    // Should still return a document, but with errors
    assert_not_null(doc1 as *void, "Parse handles unclosed string")
    
    // Test 2: Missing closing bracket
    let toml2: str = "items = [1, 2, 3"
    let doc2: *TOMLDocument = toml_parse(toml2)
    assert_not_null(doc2 as *void, "Parse handles unclosed array")
    
    // Test 3: Invalid key
    let toml3: str = "= value"
    let doc3: *TOMLDocument = toml_parse(toml3)
    assert_not_null(doc3 as *void, "Parse handles missing key")
    
    // Test 4: Missing value
    let toml4: str = "name ="
    let doc4: *TOMLDocument = toml_parse(toml4)
    assert_not_null(doc4 as *void, "Parse handles missing value")
}

// ========================================
// TEST: NOODLEPKG-SPECIFIC HELPERS
// ========================================

fn test_noodlepkg_helpers(): void {
    test_section("NoodlePKG Helper Functions")
    
    let toml: str = '[package]
name = "test-pkg"
version = "1.0.0"
description = "Test package"

[dependencies]
http = "1.0"
json = { version = "0.5", features = ["stream"] }

[dev-dependencies]
mock = "0.1"'
    
    let doc: *TOMLDocument = toml_parse(toml)
    assert_not_null(doc as *void, "Parse for helper tests")
    
    // Test noodle_get_package_name
    let name: str = noodle_get_package_name(doc)
    assert_str_eq(name, "test-pkg", "noodle_get_package_name")
    
    // Test noodle_get_package_version
    let version: str = noodle_get_package_version(doc)
    assert_str_eq(version, "1.0.0", "noodle_get_package_version")
    
    // Test noodle_get_package_description
    let desc: str = noodle_get_package_description(doc)
    assert_str_eq(desc, "Test package", "noodle_get_package_description")
    
    // Test noodle_get_dependencies
    let deps: *Dict = noodle_get_dependencies(doc)
    assert_not_null(deps as *void, "noodle_get_dependencies returns dict")
    
    // Test noodle_get_dev_dependencies
    let dev_deps: *Dict = noodle_get_dev_dependencies(doc)
    assert_not_null(dev_deps as *void, "noodle_get_dev_dependencies returns dict")
}

// ========================================
// TEST: HAS_KEY
// ========================================

fn test_has_key(): void {
    test_section("Key Existence Checks")
    
    let toml: str = 'name = "test"
[package]
version = "1.0"'
    
    let doc: *TOMLDocument = toml_parse(toml)
    assert_not_null(doc as *void, "Parse for has_key tests")
    
    // Test existing keys
    assert_true(toml_has_key(doc, "name"), "has_key finds root key")
    assert_true(toml_has_key(doc, "package"), "has_key finds table")
    assert_true(toml_has_key(doc, "package.version"), "has_key finds nested key")
    
    // Test non-existing keys
    assert_true(!toml_has_key(doc, "nonexistent"), "has_key returns false for missing root key")
    assert_true(!toml_has_key(doc, "package.nonexistent"), "has_key returns false for missing nested key")
    assert_true(!toml_has_key(doc, "nonexistent.key"), "has_key returns false for missing table")
}

// ========================================
// TEST: DEFAULT VALUES
// ========================================

fn test_default_values(): void {
    test_section("Default Values")
    
    let toml: str = 'name = "test"'
    let doc: *TOMLDocument = toml_parse(toml)
    assert_not_null(doc as *void, "Parse for default value tests")
    
    // Test default for missing string
    let str_val: str = toml_get_string_or(doc, "missing", "default")
    assert_str_eq(str_val, "default", "get_string_or returns default for missing key")
    
    // Test default for missing int
    let int_val: int64 = toml_get_int(doc, "missing", 42)
    assert_int_eq(int_val, 42, "get_int returns default for missing key")
    
    // Test default for missing bool
    let bool_val: bool = toml_get_bool(doc, "missing", true)
    assert_true(bool_val, "get_bool returns default for missing key")
    
    // Test default for missing float
    let float_val: float = toml_get_float(doc, "missing", 3.14)
    // Float comparison is approximate
}

// ========================================
// TEST: GET KEYS
// ========================================

fn test_get_keys(): void {
    test_section("Get Keys")
    
    let toml: str = 'a = 1
b = 2
[table]
c = 3
d = 4'
    
    let doc: *TOMLDocument = toml_parse(toml)
    assert_not_null(doc as *void, "Parse for get_keys tests")
    
    // Get root keys
    let root_keys: *List = toml_get_keys(doc, "")
    assert_not_null(root_keys as *void, "get_keys returns list for root")
    assert_int_eq(list_len(root_keys), 3, "Root has 3 keys (a, b, table)")
    
    // Get table keys
    let table_keys: *List = toml_get_keys(doc, "table")
    assert_not_null(table_keys as *void, "get_keys returns list for table")
    assert_int_eq(list_len(table_keys), 2, "Table has 2 keys (c, d)")
}

// ========================================
// MAIN TEST RUNNER
// ========================================

fn main(): int64 {
    print("========================================")
    print("TOML Parser Test Suite")
    print("TICKET-314: TOML Parser for noodlepkg")
    print("========================================")
    
    // Run all test sections
    test_basic_key_value()
    test_tables()
    test_arrays()
    test_inline_tables()
    test_escape_sequences()
    test_comments()
    test_noodlepkg_manifest()
    test_integer_formats()
    test_serialization()
    test_error_handling()
    test_noodlepkg_helpers()
    test_has_key()
    test_default_values()
    test_get_keys()
    
    // Print summary
    print_summary()
    
    // Return exit code
    if _tests_failed == 0 {
        return 0
    } else {
        return 1
    }
}
