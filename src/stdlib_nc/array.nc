// array.nc — NC stdlib: Array operations
// Rewritten in current NC syntax (int64, braces)
// All arrays are int64_t* (flat i64 mode)

// Array length
fn arr_len(arr: int64): int64 {
    return __builtin_array_length(arr)
}

// Get element at index (8-byte indexed)
fn arr_get(arr: int64, index: int64): int64 {
    return __builtin_array_get(arr, index)
}

// Set element at index
fn arr_set(arr: int64, index: int64, value: int64): void {
    __builtin_array_set(arr, index, value)
}

// Create array with default value
fn arr_create(length: int64, default_value: int64): int64 {
    return __builtin_array_create(length, default_value)
}

// Check if array is empty
fn arr_is_empty(arr: int64): int64 {
    if arr_len(arr) == 0 { return 1 }
    return 0
}

// First element
fn arr_first(arr: int64): int64 {
    return arr_get(arr, 0)
}

// Last element
fn arr_last(arr: int64): int64 {
    return arr_get(arr, arr_len(arr) - 1)
}

// Find first occurrence of value, returns index or -1
fn arr_find(arr: int64, value: int64): int64 {
    let length: int64 = arr_len(arr)
    let i: int64 = 0
    loop {
        if i >= length { break }
        if arr_get(arr, i) == value { return i }
        i = i + 1
    }
    return -1
}

// Check if array contains value
fn arr_contains(arr: int64, value: int64): int64 {
    if arr_find(arr, value) != -1 { return 1 }
    return 0
}

// Count occurrences
fn arr_count(arr: int64, value: int64): int64 {
    let length: int64 = arr_len(arr)
    let cnt: int64 = 0
    let i: int64 = 0
    loop {
        if i >= length { break }
        if arr_get(arr, i) == value { cnt = cnt + 1 }
        i = i + 1
    }
    return cnt
}

// Index of maximum value
fn arr_max_index(arr: int64): int64 {
    let length: int64 = arr_len(arr)
    if length == 0 { return -1 }
    let max_val: int64 = arr_get(arr, 0)
    let max_idx: int64 = 0
    let i: int64 = 1
    loop {
        if i >= length { break }
        let current: int64 = arr_get(arr, i)
        if current > max_val {
            max_val = current
            max_idx = i
        }
        i = i + 1
    }
    return max_idx
}

// Index of minimum value
fn arr_min_index(arr: int64): int64 {
    let length: int64 = arr_len(arr)
    if length == 0 { return -1 }
    let min_val: int64 = arr_get(arr, 0)
    let min_idx: int64 = 0
    let i: int64 = 1
    loop {
        if i >= length { break }
        let current: int64 = arr_get(arr, i)
        if current < min_val {
            min_val = current
            min_idx = i
        }
        i = i + 1
    }
    return min_idx
}

// Sum all elements
fn arr_sum(arr: int64): int64 {
    let length: int64 = arr_len(arr)
    let total: int64 = 0
    let i: int64 = 0
    loop {
        if i >= length { break }
        total = total + arr_get(arr, i)
        i = i + 1
    }
    return total
}

// Maximum value
fn arr_max(arr: int64): int64 {
    return arr_get(arr, arr_max_index(arr))
}

// Minimum value
fn arr_min(arr: int64): int64 {
    return arr_get(arr, arr_min_index(arr))
}

// Reverse array in place
fn arr_reverse(arr: int64): void {
    let length: int64 = arr_len(arr)
    let i: int64 = 0
    let j: int64 = length - 1
    loop {
        if i >= j { break }
        let temp: int64 = arr_get(arr, i)
        arr_set(arr, i, arr_get(arr, j))
        arr_set(arr, j, temp)
        i = i + 1
        j = j - 1
    }
}

// Fill array with value
fn arr_fill(arr: int64, value: int64): void {
    let length: int64 = arr_len(arr)
    let i: int64 = 0
    loop {
        if i >= length { break }
        arr_set(arr, i, value)
        i = i + 1
    }
}

// Copy array
fn arr_copy(arr: int64): int64 {
    let length: int64 = arr_len(arr)
    let result: int64 = arr_create(length, 0)
    let i: int64 = 0
    loop {
        if i >= length { break }
        arr_set(result, i, arr_get(arr, i))
        i = i + 1
    }
    return result
}

// Swap two elements
fn arr_swap(arr: int64, i: int64, j: int64): void {
    let temp: int64 = arr_get(arr, i)
    arr_set(arr, i, arr_get(arr, j))
    arr_set(arr, j, temp)
}

// Bubble sort (ascending)
fn arr_sort(arr: int64): void {
    let length: int64 = arr_len(arr)
    let i: int64 = 0
    loop {
        if i >= length - 1 { break }
        let j: int64 = 0
        loop {
            if j >= length - i - 1 { break }
            if arr_get(arr, j) > arr_get(arr, j + 1) {
                arr_swap(arr, j, j + 1)
            }
            j = j + 1
        }
        i = i + 1
    }
}

// Check if sorted ascending
fn arr_is_sorted(arr: int64): int64 {
    let length: int64 = arr_len(arr)
    let i: int64 = 1
    loop {
        if i >= length { break }
        if arr_get(arr, i - 1) > arr_get(arr, i) { return 0 }
        i = i + 1
    }
    return 1
}
