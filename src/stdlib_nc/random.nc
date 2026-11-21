// random.nc — NC stdlib: Random number generation
// Rewritten in current NC syntax

// Seed the random number generator
fn rand_seed(seed: int64): void {
    nc_random_seed(seed)
}

// Random integer in range [min_val, max_val)
fn rand_int(min_val: int64, max_val: int64): int64 {
    return nc_random_int(min_val, max_val)
}

// Random integer in range [0, max_val)
fn rand_range(max_val: int64): int64 {
    return nc_random_int(0, max_val)
}

// Random float in [0.0, 1.0) — returns IEEE 754 bit pattern
fn rand_float(): int64 {
    let r: int64 = nc_random_int(0, 2147483647)
    return nc_int_to_float(r) / 2147483647.0
}

// Random boolean (0 or 1)
fn rand_bool(): int64 {
    return nc_random_int(0, 2)
}

// Pick random element from array
fn rand_choice(arr: int64): int64 {
    let length: int64 = __builtin_array_length(arr)
    if length == 0 { return 0 }
    let idx: int64 = nc_random_int(0, length)
    return __builtin_array_get(arr, idx)
}

// Shuffle array in place (Fisher-Yates)
fn rand_shuffle(arr: int64): void {
    let length: int64 = __builtin_array_length(arr)
    let i: int64 = length - 1
    loop {
        if i <= 0 { break }
        let j: int64 = nc_random_int(0, i + 1)
        let temp: int64 = __builtin_array_get(arr, i)
        __builtin_array_set(arr, i, __builtin_array_get(arr, j))
        __builtin_array_set(arr, j, temp)
        i = i - 1
    }
}
