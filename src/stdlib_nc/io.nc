// io.nc — NC stdlib: Input/Output operations
// These functions are provided by nc_runtime_min.c
// This module provides higher-level wrappers

// print_str, print_int, print_float are in nc_runtime_min.c
// This file provides additional IO utilities

// Print string + newline
fn println_str(s: *int8): void {
    print_str(s)
    print_str("\n")
}

// Print integer + newline
fn println_int(v: int64): void {
    print_int(v)
    print_str("\n")
}

// Print a horizontal separator line
fn print_separator(): void {
    print_str("----------------------------------------")
    print_str("\n")
}

// Print a title with separators
fn print_title(title: *int8): void {
    print_str("\n")
    print_str("=== ")
    print_str(title)
    print_str(" ===")
    print_str("\n")
}
