// Noodle Standard Library - File Module
// File I/O operations
// Copyright (c) 2026 Michael van Erp

// File Handle Type
// Note: File handles are managed by the runtime
// type FileHandle = int (opaque handle)

// Constants
let FILE_MODE_READ: str = "r"
let FILE_MODE_WRITE: str = "w"
let FILE_MODE_APPEND: str = "a"
let FILE_MODE_READ_WRITE: str = "r+"
let FILE_MODE_WRITE_CREATE: str = "w+"
let FILE_MODE_APPEND_CREATE: str = "a+"

// File Open/Close Operations

// Open a file and return a file handle
// Returns -1 on failure
pub fn open(path: str, mode: str) -> int {
    // Built-in fn - implemented in runtime
    return __builtin_file_open(path, mode)
}

// Close a file handle
pub fn close(handle: int) -> void {
    // Built-in fn - implemented in runtime
    __builtin_file_close(handle)
}

// Check if file handle is valid
fn is_valid_handle(handle: int) -> bool {
    return handle >= 0
}

// Read Operations

// Read entire file contents as string
pub fn read_all(path: str) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_read_all(path)
}

// Read a single line from file handle
pub fn read_line(handle: int) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_read_line(handle)
}

// Read a specified number of bytes from file handle
fn read_bytes(handle: int, count: int) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_read_bytes(handle, count)
}

// Read all lines into an array of strings
fn read_lines(path: str) -> [str] {
    // Built-in fn - implemented in runtime
    return __builtin_file_read_lines(path)
}

// Read file as array of bytes (represented as integers 0-255)
fn read_bytes_array(path: str) -> [int] {
    // Built-in fn - implemented in runtime
    return __builtin_file_read_bytes_array(path)
}

// Write Operations

// Write string to file (overwrites existing content)
fn write_all(path: str, content: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_write_all(path, content)
}

// Write string to file handle
pub fn write(handle: int, content: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_write(handle, content)
}

// NOO-3455: binaire IO op een file-handle. write() gebruikt strlen en stopt dus
// bij een NUL-byte; deze twee nemen de lengte als argument. data is een pointer
// als int (bijv. buf as int64).
// Schrijf len bytes vanaf data naar de handle. Geeft het aantal geschreven
// bytes, -1 bij een ongeldige handle.
pub fn write_bytes(handle: int, data: int, len: int) -> int {
    return __builtin_file_write_bytes(handle, data, len)
}

// Lees maximaal len bytes in de buffer data. Geeft het aantal gelezen bytes
// (0 op einde-bestand), -1 bij een ongeldige handle.
pub fn read_bytes_into(handle: int, data: int, len: int) -> int {
    return __builtin_file_read_bytes_into(handle, data, len)
}

// Write a single line (with newline) to file handle
pub fn write_line(handle: int, line: str) -> bool {
    let result: bool = write(handle, line)
    if (result):
        result = write(handle, "\n")
    return result
}

// Append string to file (creates if not exists)
pub fn append(path: str, content: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_append(path, content)
}

// Append a line to file (creates if not exists)
fn append_line(path: str, line: str) -> bool {
    return append(path, line + "\n")
}

// Write array of strings as lines to file
fn write_lines(path: str, lines: [str]) -> bool {
    let handle: int = open(path, FILE_MODE_WRITE)
    if (!is_valid_handle(handle)):
        return false

    let length: int = __builtin_array_length(lines)
    let i: int = 0
    let success: bool = true

    while (i < length):
        let line: str = __builtin_array_get_str(lines, i)
        if (!write_line(handle, line)):
            success = false
        i = i + 1

    close(handle)
    return success
}

// File Information Operations

// Check if file exists
pub fn exists(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_exists(path)
}

// Get file size in bytes
pub fn size(path: str) -> int {
    // Built-in fn - implemented in runtime
    return __builtin_file_size(path)
}

// Check if path is a directory
fn is_directory(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_is_directory(path)
}

// Check if path is a regular file
pub fn is_file(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_is_file(path)
}

// Check if file is readable
fn is_readable(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_is_readable(path)
}

// Check if file is writable
fn is_writable(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_is_writable(path)
}

// File Management Operations

// Copy file from source to destination
fn copy(source: str, destination: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_copy(source, destination)
}

// Move/rename file
fn move(source: str, destination: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_move(source, destination)
}

// Delete a file
pub fn delete(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_delete(path)
}

// Create a directory
fn create_directory(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_create_directory(path)
}

// Create directory and all parent directories
fn create_directories(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_create_directories(path)
}

// Delete an empty directory
fn delete_directory(path: str) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_delete_directory(path)
}

// List files in a directory
fn list_directory(path: str) -> [str] {
    // Built-in fn - implemented in runtime
    return __builtin_file_list_directory(path)
}

// Path Operations

// Get file name from path (last component)
fn get_filename(path: str) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_get_filename(path)
}

// Get directory from path (all but last component)
fn get_directory(path: str) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_get_directory(path)
}

// Get file extension (including dot)
fn get_extension(path: str) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_get_extension(path)
}

// Get file name without extension
fn get_basename(path: str) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_get_basename(path)
}

// Join path components
fn join_path(a: str, b: str) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_join_path(a, b)
}

// Get absolute path
fn get_absolute_path(path: str) -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_get_absolute_path(path)
}

// File Pointer Operations

// Get current position in file
fn tell(handle: int) -> int {
    // Built-in fn - implemented in runtime
    return __builtin_file_tell(handle)
}

// Seek to position in file
// whence: 0 = start, 1 = current, 2 = end
fn seek(handle: int, offset: int, whence: int) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_seek(handle, offset, whence)
}

// Seek to beginning of file
fn rewind(handle: int) -> void {
    seek(handle, 0, 0)
}

// Check if at end of file
fn is_eof(handle: int) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_eof(handle)
}

// Flush buffered data to disk
pub fn flush(handle: int) -> void {
    // Built-in fn - implemented in runtime
    __builtin_file_flush(handle)
}

// Temporary File Operations

// Create a temporary file and return handle
fn create_temp_file() -> int {
    // Built-in fn - implemented in runtime
    return __builtin_file_create_temp()
}

// Get temporary directory path
fn get_temp_directory() -> str {
    // Built-in fn - implemented in runtime
    return __builtin_file_get_temp_directory()
}

// Utility Operations

// Read entire file and split by lines
fn read_as_lines(path: str) -> [str] {
    let content: str = read_all(path)
    return __builtin_split(content, "\n")
}

// Count lines in file
fn count_lines(path: str) -> int {
    let lines: [str] = read_lines(path)
    return __builtin_array_length(lines)
}

// Check if file is empty
fn is_empty_file(path: str) -> bool {
    return size(path) == 0
}

// Truncate file to specified size
pub fn truncate(handle: int, size: int) -> bool {
    // Built-in fn - implemented in runtime
    return __builtin_file_truncate(handle, size)
}

