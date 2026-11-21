// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// tempfile.nc - Temporary file handling for Noodle stdlib
// Provides functions for creating temporary files and directories

use std::fs;
use std::os;
use std::path;

/// Creates a unique temporary filename
/// Returns a path to a temporary file that does not exist
/// Note: This function is not race-safe; prefer mkstemp for security
fn tempfile_mktemp() -> string {
    let temp_dir = tempfile_gettempdir();
    let timestamp = os::time_unix_nanos();
    let random_suffix = os::random_hex(8);
    let filename = "noodle_temp_" + timestamp + "_" + random_suffix;
    return path::join(temp_dir, filename);
}

/// Creates a unique temporary file and opens it
/// Returns a tuple of (file_handle, path) for the created file
/// This is the secure way to create temp files
fn tempfile_mkstemp() -> (file, string) {
    let max_attempts = 100;
    let attempt = 0;
    
    while attempt < max_attempts {
        let temp_path = tempfile_mktemp();
        
        // Try to create the file exclusively (fails if exists)
        match fs::open_exclusive(temp_path) {
            Ok(handle) => {
                return (handle, temp_path);
            }
            Err(_) => {
                // File already exists, try again
                attempt = attempt + 1;
            }
        }
    }
    
    panic("Failed to create unique temporary file after " + max_attempts + " attempts");
}

/// Creates a unique temporary directory
/// Returns the path to the created directory
fn tempfile_mkdtemp() -> string {
    let max_attempts = 100;
    let attempt = 0;
    
    while attempt < max_attempts {
        let temp_base = tempfile_mktemp();
        
        // Try to create the directory exclusively
        match fs::mkdir_exclusive(temp_base) {
            Ok(_) => {
                return temp_base;
            }
            Err(_) => {
                // Directory already exists, try again
                attempt = attempt + 1;
            }
        }
    }
    
    panic("Failed to create unique temporary directory after " + max_attempts + " attempts");
}

/// Returns the system's temporary directory path
/// On Windows: Typically %TEMP% or %TMP%
/// On Unix: Typically /tmp or $TMPDIR
fn tempfile_gettempdir() -> string {
    // Check environment variables first
    let temp_env = os::getenv("TEMP");
    if temp_env != "" {
        return temp_env;
    }
    
    let tmp_env = os::getenv("TMP");
    if tmp_env != "" {
        return tmp_env;
    }
    
    let tmpdir_env = os::getenv("TMPDIR");
    if tmpdir_env != "" {
        return tmpdir_env;
    }
    
    // Fall back to platform defaults
    if os::is_windows() {
        return path::join(os::getenv("SYSTEMROOT"), "Temp");
    } else {
        return "/tmp";
    }
}
