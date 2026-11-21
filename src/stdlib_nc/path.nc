// path.nc — NC stdlib: File path operations
// Rewritten in current NC syntax

// Join two path components with separator
pub fn path_join(base: *int8, child: *int8): *int8 {
    return nc_path_join(base, child)
}

// Get filename from path
fn path_filename(p: *int8): *int8 {
    return nc_path_filename(p)
}

// Get directory from path
fn path_dirname(p: *int8): *int8 {
    return nc_path_dirname(p)
}

// Get file extension
fn path_extension(p: *int8): *int8 {
    return nc_path_extension(p)
}

// Get filename without extension
pub fn path_stem(p: *int8): *int8 {
    return nc_path_stem(p)
}

// Check if path is absolute
pub fn path_is_absolute(p: *int8): int64 {
    if p[0] == 47 { return 1 }  // '/'
    return 0
}

// Check if path exists
pub fn path_exists(p: *int8): int64 {
    return nc_file_exists(p)
}

// Check if path is a file
pub fn path_is_file(p: *int8): int64 {
    return nc_path_is_file(p)
}

// Check if path is a directory
pub fn path_is_dir(p: *int8): int64 {
    return nc_path_is_dir(p)
}

// Get file size in bytes
fn path_size(p: *int8): int64 {
    return nc_file_size(p)
}

// Create directory
fn path_mkdir(p: *int8): int64 {
    return nc_mkdir(p)
}

// Delete file
fn path_delete(p: *int8): int64 {
    return nc_file_delete(p)
}

// Rename/move file
fn path_rename(old_path: *int8, new_path: *int8): int64 {
    return nc_file_rename(old_path, new_path)
}

// Copy file
fn path_copy(src: *int8, dst: *int8): int64 {
    return nc_file_copy(src, dst)
}

// Normalize path (resolve . and ..)
fn path_normalize(p: *int8): *int8 {
    return nc_path_normalize(p)
}
