// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// tempfile.nc - Temporary file handling for Noodle stdlib
// Provides functions for creating temporary files and directories
//
// NOO-3455: bron was Rust-dialect (use std::fs, Ok/Err-match, tuple-return,
// panic) en compileerde nooit. Herschreven in NC op runtime-builtins die
// in nc_runtime_min.c geimplementeerd zijn.

use "format.nc"

// Returns the system's temporary directory path
// Checked in order: $TMPDIR, $TEMP, $TMP, then "/tmp"
fn tempfile_gettempdir() -> string {
    let tmpdir_env: string = __builtin_env_get("TMPDIR")
    if string_len(tmpdir_env) > 0 {
        return tmpdir_env
    }
    
    let temp_env: string = __builtin_env_get("TEMP")
    if string_len(temp_env) > 0 {
        return temp_env
    }
    
    let tmp_env: string = __builtin_env_get("TMP")
    if string_len(tmp_env) > 0 {
        return tmp_env
    }
    
    return "/tmp"
}

// Join two path parts with exactly one separator
fn tempfile_join(dir: string, name: string) -> string {
    if string_len(dir) == 0 {
        return name
    }
    let n: int64 = string_len(dir)
    let last: string = string_char_at(dir, n - 1)
    if string_equals(last, "/") {
        return string_concat(dir, name)
    }
    return string_concat(dir, string_concat("/", name))
}

// Unique candidate path (not race-safe; prefer tempfile_mkstemp)
let tempfile_counter: int64 = 0

fn tempfile_mktemp() -> string {
    tempfile_counter = tempfile_counter + 1
    let stamp: int64 = __builtin_time_now_ns() + tempfile_counter
    let name: string = string_concat("noodle_temp_", int64_to_string(stamp))
    return tempfile_join(tempfile_gettempdir(), name)
}

// Creates a unique temporary file (opened for writing) and returns its path.
// Returns "" on failure. The handle is in tempfile_last_handle (-1 on failure);
// close it with __builtin_file_close(handle).
let tempfile_last_handle: int64 = -1

fn tempfile_mkstemp() -> string {
    let max_attempts: int64 = 100
    let attempt: int64 = 0
    
    while attempt < max_attempts {
        let temp_path: string = tempfile_mktemp()
        
        if __builtin_file_exists(temp_path) == 0 {
            let handle: int64 = __builtin_file_open(temp_path, 1)
            if handle >= 0 {
                tempfile_last_handle = handle
                return temp_path
            }
        }
        
        // Path taken or open failed, try again
        attempt = attempt + 1
    }
    
    tempfile_last_handle = -1
    return ""
}

// Creates a unique temporary directory and returns its path.
// Returns "" on failure.
fn tempfile_mkdtemp() -> string {
    let max_attempts: int64 = 100
    let attempt: int64 = 0
    
    while attempt < max_attempts {
        let temp_base: string = tempfile_mktemp()
        
        if __builtin_file_exists(temp_base) == 0 {
            if __builtin_file_create_directory(temp_base) == 1 {
                return temp_base
            }
        }
        
        attempt = attempt + 1
    }
    
    return ""
}
