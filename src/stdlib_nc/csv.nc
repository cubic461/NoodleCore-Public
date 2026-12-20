// Noodle Standard Library - CSV Module
// CSV file read/write — replaces Python csv module
// Copyright (c) 2026 Michael van Erp
//
// CSV format: comma-separated values, one record per line.
// VOLLEDIG PURE NC — geen C runtime voor byte-level bewerkingen!

// NOO-3455: csv_write_df leest de DataFrame-administratie (_df_nrows/_df_ncols/_df_data_ptrs)
use "dataframe.nc"

// ============================================
// INTEGER → STRING CONVERSION (pure NC)
// ============================================

// Convert int64 to string, write into buf at offset.
// Returns new offset (after written digits).
fn _csv_int_to_str(val: int64, buf: *int8, offset: int64): int64 {
    // Handle negative
    let neg: int64 = 0
    let v: int64 = val
    if val < 0 {
        neg = 1
        v = 0 - val
    }
    
    // Extract digits into temp (reversed)
    let tmp: *int8 = alloc(24) as *int8
    let n_digits: int64 = 0
    if v == 0 {
        tmp[0] = 48  // '0'
        n_digits = 1
    } else {
        loop {
            if v == 0 { break }
            tmp[n_digits] = 48 + (v % 10)  // '0' + digit
            v = v / 10
            n_digits = n_digits + 1
        }
    }
    
    // Write sign
    let pos: int64 = offset
    if neg == 1 {
        buf[pos] = 45  // '-'
        pos = pos + 1
    }
    
    // Write digits reversed
    let k: int64 = n_digits - 1
    loop {
        if k < 0 { break }
        buf[pos] = tmp[k]
        pos = pos + 1
        k = k - 1
    }
    
    return pos
}

// ============================================
// CSV WRITERS (pure NC)
// ============================================

// Write a DataFrame to CSV file (integer data only).
// Returns 1 on success, 0 on failure.
fn csv_write_df(path: *int8, df_tid: int64): int64 {
    let nrows: int64 = _df_nrows[df_tid]
    let ncols: int64 = _df_ncols[df_tid]
    let data: *int64 = _df_data_ptrs[df_tid] as *int64
    
    // Build CSV string in a buffer
    let buf: *int8 = alloc(65536) as *int8
    let pos: int64 = 0
    
    let r: int64 = 0
    while r < nrows {
        let c: int64 = 0
        while c < ncols {
            let val: int64 = data[r * ncols + c]
            pos = _csv_int_to_str(val, buf, pos)
            if c < ncols - 1 {
                buf[pos] = 44  // ','
                pos = pos + 1
            }
            c = c + 1
        }
        buf[pos] = 10  // newline
        pos = pos + 1
        r = r + 1
    }
    buf[pos] = 0  // null-terminate
    
    return file_write(path, buf)
}

// Export raw TSV data (from xlsx_read) directly to CSV file.
// Replaces tabs with commas — pure NC byte-level!
pub fn csv_export_tsv(path: *int8, tsv_text: *int8): int64 {
    let buf: *int8 = alloc(65536) as *int8
    let pos: int64 = 0
    let i: int64 = 0
    
    loop {
        let c: int64 = tsv_text[i]
        if c == 0 { break }
        if c == 9 {  // tab → comma
            buf[pos] = 44
        } else {
            buf[pos] = c
        }
        pos = pos + 1
        i = i + 1
    }
    buf[pos] = 0
    
    return file_write(path, buf)
}
