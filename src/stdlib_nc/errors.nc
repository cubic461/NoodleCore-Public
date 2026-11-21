// errors.nc — Exception handling utilities
// Provides structured error info access in catch blocks

// Error codes (match C runtime defines)
let ERR_NONE: int64 = 0
let ERR_DIVZERO: int64 = 1
let ERR_NULLPTR: int64 = 2
let ERR_BOUNDS: int64 = 3
let ERR_OVERFLOW: int64 = 4
let ERR_GENERIC: int64 = 99

// Get the error code from the last exception
pub fn code(): int64 {
    return __nc_last_error()
}

// Get the error name string from the last exception
pub fn name(): int64 {
    return __nc_last_error_name()
}

// Check if last error matches a specific code
pub fn is(expected: int64): int64 {
    if __nc_last_error() == expected {
        return 1
    }
    return 0
}

// Throw an exception with a code
fn throw(code: int64): void {
    __nc_throw(code)
}
