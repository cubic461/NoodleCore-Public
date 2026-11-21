// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// gzip.nc - GZIP compression module for Noodle
// Provides compression and decompression utilities using gzip format

// Import required modules
import std.fs as fs
import std.io as io
import std.buffer as buffer

// Compression level constants
const GZIP_DEFAULT_LEVEL = 6
const GZIP_BEST_SPEED = 1
const GZIP_BEST_COMPRESSION = 9
const GZIP_NO_COMPRESSION = 0

// Error codes
const GZIP_OK = 0
const GZIP_ERROR_STREAM = -1
const GZIP_ERROR_DATA = -2
const GZIP_ERROR_MEMORY = -3
const GZIP_ERROR_BUFFER = -4

// Internal struct for gzip stream state
struct GzipStream {
    file_handle: any
    mode: string          // "read" or "write"
    compression_level: int
    buffer: buffer
    is_open: bool
    eof: bool
}

/**
 * gzip_compress - Compress data using gzip format
 * @param data - Input data to compress (buffer or string)
 * @param level - Compression level (0-9, default: 6)
 * @returns Compressed data as buffer, or null on error
 */
fn gzip_compress(data: any, level: int = GZIP_DEFAULT_LEVEL): buffer? {
    // Validate compression level
    if level < 0 || level > 9 {
        level = GZIP_DEFAULT_LEVEL
    }
    
    // Convert string to buffer if needed
    let input: buffer
    if type(data) == "string" {
        input = buffer.from_string(data)
    } else if type(data) == "buffer" {
        input = data
    } else {
        return null
    }
    
    // Call native gzip compression
    let result = native.gzip_compress(input, level)
    
    return result
}

/**
 * gzip_decompress - Decompress gzip data
 * @param data - Compressed gzip data (buffer)
 * @returns Decompressed data as buffer, or null on error
 */
fn gzip_decompress(data: buffer): buffer? {
    if data == null || data.length == 0 {
        return null
    }
    
    // Verify gzip magic number (1f 8b)
    if data[0] != 0x1f || data[1] != 0x8b {
        return null
    }
    
    // Call native gzip decompression
    let result = native.gzip_decompress(data)
    
    return result
}

/**
 * gzip_open - Open a file for gzip compression or decompression
 * @param path - Path to the file
 * @param mode - "read" for decompression, "write" for compression
 * @param level - Compression level for write mode (0-9, default: 6)
 * @returns GzipStream handle, or null on error
 */
fn gzip_open(path: string, mode: string, level: int = GZIP_DEFAULT_LEVEL): GzipStream? {
    // Validate mode
    if mode != "read" && mode != "write" {
        return null
    }
    
    // Validate compression level
    if level < 0 || level > 9 {
        level = GZIP_DEFAULT_LEVEL
    }
    
    // Open file
    let file_mode = mode == "read" ? "rb" : "wb"
    let handle = fs.open(path, file_mode)
    
    if handle == null {
        return null
    }
    
    // Create stream state
    let stream = GzipStream {
        file_handle: handle,
        mode: mode,
        compression_level: level,
        buffer: buffer.create(8192),
        is_open: true,
        eof: false
    }
    
    // For read mode, initialize decompression
    if mode == "read" {
        let init_result = native.gzip_init_read(stream)
        if init_result != GZIP_OK {
            fs.close(handle)
            return null
        }
    } else {
        // For write mode, initialize compression
        let init_result = native.gzip_init_write(stream, level)
        if init_result != GZIP_OK {
            fs.close(handle)
            return null
        }
    }
    
    return stream
}

/**
 * gzip_read - Read decompressed data from a gzip stream
 * @param stream - GzipStream handle from gzip_open
 * @param size - Maximum number of bytes to read (default: 8192)
 * @returns Buffer with decompressed data, empty buffer on EOF, null on error
 */
fn gzip_read(stream: GzipStream, size: int = 8192): buffer? {
    // Validate stream
    if stream == null || !stream.is_open {
        return null
    }
    
    if stream.mode != "read" {
        return null
    }
    
    if stream.eof {
        return buffer.create(0)
    }
    
    // Ensure size is reasonable
    if size <= 0 {
        size = 8192
    }
    
    // Read and decompress
    let result = native.gzip_read(stream, size)
    
    // Check for EOF
    if result != null && result.length == 0 {
        stream.eof = true
    }
    
    return result
}

/**
 * gzip_write - Write data to a gzip stream (compresses on the fly)
 * @param stream - GzipStream handle from gzip_open
 * @param data - Data to compress and write (buffer or string)
 * @returns Number of bytes written, or -1 on error
 */
fn gzip_write(stream: GzipStream, data: any): int {
    // Validate stream
    if stream == null || !stream.is_open {
        return -1
    }
    
    if stream.mode != "write" {
        return -1
    }
    
    // Convert string to buffer if needed
    let input: buffer
    if type(data) == "string" {
        input = buffer.from_string(data)
    } else if type(data) == "buffer" {
        input = data
    } else {
        return -1
    }
    
    if input.length == 0 {
        return 0
    }
    
    // Compress and write
    let written = native.gzip_write(stream, input)
    
    return written
}

/**
 * gzip_close - Close a gzip stream
 * @param stream - GzipStream handle to close
 * @returns GZIP_OK on success, error code on failure
 */
fn gzip_close(stream: GzipStream): int {
    if stream == null {
        return GZIP_ERROR_STREAM
    }
    
    if !stream.is_open {
        return GZIP_OK
    }
    
    // Finalize compression/decompression
    let result = GZIP_OK
    if stream.mode == "write" {
        result = native.gzip_finish_write(stream)
    } else {
        result = native.gzip_finish_read(stream)
    }
    
    // Close underlying file
    fs.close(stream.file_handle)
    
    stream.is_open = false
    stream.file_handle = null
    
    return result
}

/**
 * gzip_file - Convenience function to compress a file
 * @param source - Source file path
 * @param dest - Destination file path (or null to append .gz)
 * @param level - Compression level (0-9, default: 6)
 * @returns true on success, false on error
 */
fn gzip_file(source: string, dest: string?, level: int = GZIP_DEFAULT_LEVEL): bool {
    if dest == null {
        dest = source + ".gz"
    }
    
    let stream = gzip_open(dest, "write", level)
    if stream == null {
        return false
    }
    
    let input = fs.open(source, "rb")
    if input == null {
        gzip_close(stream)
        return false
    }
    
    let success = true
    let chunk_size = 8192
    
    loop {
        let chunk = io.read(input, chunk_size)
        if chunk == null || chunk.length == 0 {
            break
        }
        
        if gzip_write(stream, chunk) < 0 {
            success = false
            break
        }
    }
    
    fs.close(input)
    gzip_close(stream)
    
    return success
}

/**
 * gunzip_file - Convenience function to decompress a gzip file
 * @param source - Source gzip file path
 * @param dest - Destination file path (or null to remove .gz extension)
 * @returns true on success, false on error
 */
fn gunzip_file(source: string, dest: string?): bool {
    if dest == null {
        if source.ends_with(".gz") {
            dest = source[0..-3]
        } else if source.ends_with(".tgz") {
            dest = source[0..-4] + ".tar"
        } else {
            dest = source + ".out"
        }
    }
    
    let stream = gzip_open(source, "read")
    if stream == null {
        return false
    }
    
    let output = fs.open(dest, "wb")
    if output == null {
        gzip_close(stream)
        return false
    }
    
    let success = true
    let chunk_size = 8192
    
    loop {
        let chunk = gzip_read(stream, chunk_size)
        if chunk == null {
            success = false
            break
        }
        
        if chunk.length == 0 {
            break
        }
        
        if io.write(output, chunk) < 0 {
            success = false
            break
        }
    }
    
    fs.close(output)
    gzip_close(stream)
    
    return success
}

/**
 * gzip_is_compressed - Check if data is gzip compressed
 * @param data - Data to check (buffer)
 * @returns true if data has gzip magic header, false otherwise
 */
fn gzip_is_compressed(data: buffer): bool {
    if data == null || data.length < 2 {
        return false
    }
    
    return data[0] == 0x1f && data[1] == 0x8b
}

/**
 * gzip_version - Get gzip library version
 * @returns Version string
 */
fn gzip_version(): string {
    return "1.0.0"
}
