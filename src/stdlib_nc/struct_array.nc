// NC stdlib: struct_array.nc — Struct array support for NC
// Werkt om de NC limitation dat arrays 8-byte elementen gebruiken.
// Biedt typed struct array operaties met correcte offset arithmetic.

include "strutils.nc"

// ============================================
// Struct array memory layout:
//   [length, capacity, struct0_field0, struct0_field1, ..., struct1_field0, ...]
//   Header: 2 slots (length, capacity)
//   Each struct: field_count slots
// ============================================

// Allocate a struct array with n elements, each with field_count fields.
// Returns a pointer to the array.
fn struct_array_alloc(n: int64, field_count: int64): *int64 {
    let total_slots: int64 = 2 + n * field_count
    let arr: *int64 = alloc(total_slots) as *int64
    // Header: length = n, capacity = n
    arr[0] = n
    arr[1] = n
    // Zero-initialize all fields
    let i: int64 = 2
    let end: int64 = total_slots
    loop {
        if i >= end { break }
        arr[i] = 0
        i = i + 1
    }
    return arr
}

// Get a field value from a struct array element.
// arr: the struct array
// index: which struct element (0-based)
// field_index: which field within the struct (0-based)
// field_count: number of fields per struct
fn struct_array_get(arr: *int64, index: int64, field_index: int64, field_count: int64): int64 {
    let offset: int64 = 2 + index * field_count + field_index
    return arr[offset]
}

// Set a field value in a struct array element.
fn struct_array_set(arr: *int64, index: int64, field_index: int64, field_count: int64, value: int64): void {
    let offset: int64 = 2 + index * field_count + field_index
    arr[offset] = value
}

// Get the number of elements in a struct array.
fn struct_array_len(arr: *int64): int64 {
    return arr[0]
}

// ============================================
// Convenience: Point struct (3 fields: x, y, z)
// ============================================

fn point_array_alloc(n: int64): *int64 {
    return struct_array_alloc(n, 3)
}

fn point_get_x(arr: *int64, index: int64): int64 {
    return struct_array_get(arr, index, 0, 3)
}

fn point_get_y(arr: *int64, index: int64): int64 {
    return struct_array_get(arr, index, 1, 3)
}

fn point_get_z(arr: *int64, index: int64): int64 {
    return struct_array_get(arr, index, 2, 3)
}

fn point_set_x(arr: *int64, index: int64, val: int64): void {
    struct_array_set(arr, index, 0, 3, val)
}

fn point_set_y(arr: *int64, index: int64, val: int64): void {
    struct_array_set(arr, index, 1, 3, val)
}

fn point_set_z(arr: *int64, index: int64, val: int64): void {
    struct_array_set(arr, index, 2, 3, val)
}
