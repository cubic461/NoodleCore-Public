// datetime.nc — NC stdlib: Date and time operations
// Wraps nc_datetime_* C builtins from nc_runtime_min.c

// Get current Unix timestamp (seconds since epoch)
pub fn now(): int64 {
    return nc_datetime_now()
}

// Get current time in milliseconds
pub fn now_ms(): int64 {
    return nc_datetime_now_ms()
}

// Extract year from timestamp
pub fn year(ts: int64): int64 {
    return nc_datetime_year(ts)
}

// Extract month (1-12) from timestamp
pub fn month(ts: int64): int64 {
    return nc_datetime_month(ts)
}

// Extract day of month (1-31) from timestamp
pub fn day(ts: int64): int64 {
    return nc_datetime_day(ts)
}

// Extract hour (0-23) from timestamp
pub fn hour(ts: int64): int64 {
    return nc_datetime_hour(ts)
}

// Extract minute (0-59) from timestamp
pub fn minute(ts: int64): int64 {
    return nc_datetime_minute(ts)
}

// Extract second (0-59) from timestamp
pub fn second(ts: int64): int64 {
    return nc_datetime_second(ts)
}

// Day of week: 0=Sunday, 1=Monday, ..., 6=Saturday
fn weekday(ts: int64): int64 {
    return nc_datetime_weekday(ts)
}

// Format timestamp using strftime format string
pub fn format(ts: int64, fmt: *int8): *int8 {
    return nc_datetime_format(ts, fmt as *int8 as int64)
}

// Format as ISO 8601: "2026-07-30T14:30:00"
fn to_iso(ts: int64): *int8 {
    return nc_datetime_to_iso(ts)
}

// Format as date: "2026-07-30"
fn to_date_str(ts: int64): *int8 {
    return nc_datetime_to_date_str(ts)
}

// Format as time: "14:30:00"
fn to_time_str(ts: int64): *int8 {
    return nc_datetime_to_time_str(ts)
}

// Create timestamp from components
fn make(y: int64, mo: int64, d: int64, h: int64, mi: int64, s: int64): int64 {
    return nc_datetime_make(y, mo, d, h, mi, s)
}

// Difference in days between two timestamps
fn diff_days(ts1: int64, ts2: int64): int64 {
    return nc_datetime_diff_days(ts1, ts2)
}

// Difference in seconds
fn diff_seconds(ts1: int64, ts2: int64): int64 {
    return ts2 - ts1
}

// Add days to timestamp
fn add_days(ts: int64, days: int64): int64 {
    return nc_datetime_add_days(ts, days)
}

// Add hours to timestamp
fn add_hours(ts: int64, hours: int64): int64 {
    return nc_datetime_add_hours(ts, hours)
}
