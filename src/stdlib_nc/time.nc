// time.nc — NC stdlib: Time/date operations
// Rewritten in current NC syntax

// Get current time in milliseconds since epoch
fn time_now_ms(): int64 {
    return nc_time_ms()
}

// Get current time in seconds since epoch
fn time_now_s(): int64 {
    return nc_time_ms() / 1000
}

// Sleep for N milliseconds
fn sleep_ms(ms: int64): void {
    nc_sleep_ms(ms)
}

// Get CPU cycle count (for benchmarking)
fn time_cycles(): int64 {
    return nc_time_ms()
}

// Measure elapsed time between two timestamps
fn time_elapsed_ms(start: int64, end: int64): int64 {
    return end - start
}

// Format milliseconds as seconds (float bits)
fn time_ms_to_seconds(ms: int64): int64 {
    return nc_int_to_float(ms / 1000)
}

// Constants
let MILLISECOND: int64 = 1
let SECOND_MS: int64 = 1000
let MINUTE_MS: int64 = 60000
let HOUR_MS: int64 = 3600000
let DAY_MS: int64 = 86400000
