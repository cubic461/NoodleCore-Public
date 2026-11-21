// NC stdlib: math.nc — integer math utilities
// Pure NC — geen C runtime nodig

// Absolute value
fn abs_val(x: int64): int64 {
    if x < 0 { return 0 - x }
    return x
}

// Maximum of two values
fn max_val(a: int64, b: int64): int64 {
    if a > b { return a }
    return b
}

// Minimum of two values
fn min_val(a: int64, b: int64): int64 {
    if a < b { return a }
    return b
}

// Integer power: base^exp
fn pow_int(base: int64, exp: int64): int64 {
    if exp < 0 { return 0 }
    if exp == 0 { return 1 }
    let result: int64 = 1
    let i: int64 = 0
    loop {
        if i >= exp { break }
        result = result * base
        i = i + 1
    }
    return result
}

// Sum of int64 array
fn array_sum(arr: *int64, n: int64): int64 {
    let total: int64 = 0
    let i: int64 = 0
    loop {
        if i >= n { break }
        total = total + arr[i]
        i = i + 1
    }
    return total
}

// Check if all elements satisfy predicate (== value)
fn array_all_eq(arr: *int64, n: int64, value: int64): bool {
    let i: int64 = 0
    loop {
        if i >= n { break }
        if arr[i] != value { return false }
        i = i + 1
    }
    return true
}

// Check if any element equals value
fn array_any_eq(arr: *int64, n: int64, value: int64): bool {
    let i: int64 = 0
    loop {
        if i >= n { break }
        if arr[i] == value { return true }
        i = i + 1
    }
    return false
}

// Simple integer sort (insertion sort for small arrays)
fn array_sort_int(arr: *int64, n: int64): void {
    let i: int64 = 1
    loop {
        if i >= n { break }
        let key: int64 = arr[i]
        let j: int64 = i - 1
        loop {
            if j < 0 { break }
            if arr[j] > key {
                arr[j + 1] = arr[j]
                j = j - 1
            } else {
                break
            }
        }
        arr[j + 1] = key
        i = i + 1
    }
}
