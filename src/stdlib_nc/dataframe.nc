// Noodle Standard Library - DataFrame Module
// Tabular data operations — replaces pandas DataFrame
// Copyright (c) 2026 Michael van Erp
//
// A DataFrame is a table with named columns.
// Uses a pool of parallel arrays (NC limitation: no struct returns/arrays).
//
// Design: ID-based table pool (int64 handle, not struct).

// ============================================
// TABLE POOL (max 16 DataFrames simultaneously)
// ============================================

let DF_MAX_TABLES: int64 = 16
let DF_MAX_COLS: int64 = 32
let DF_MAX_ROWS: int64 = 4096

// Per-table state (indexed by table ID)
let _df_nrows: *int64
let _df_ncols: *int64
let _df_cap: *int64

// Flat data arrays: data[tid][row * ncols + col]
// Using one big block per table: _df_data[tid] = pointer to flat array
let _df_data_ptrs: *int64

// ============================================
// INITIALIZATION
// ============================================

fn df_init_pool(): void {
    _df_nrows = alloc(DF_MAX_TABLES) as *int64
    _df_ncols = alloc(DF_MAX_TABLES) as *int64
    _df_cap = alloc(DF_MAX_TABLES) as *int64
    _df_data_ptrs = alloc(DF_MAX_TABLES) as *int64

    let i: int64 = 0
    while i < DF_MAX_TABLES {
        _df_nrows[i] = 0
        _df_ncols[i] = 0
        _df_cap[i] = 0
        _df_data_ptrs[i] = 0
        i = i + 1
    }
}

// ============================================
// CONSTRUCTION
// ============================================

// Create a new DataFrame with ncols columns.
// Returns table ID (0 to DF_MAX_TABLES-1) or -1 on failure.
fn df_create(ncols: int64): int64 {
    // Find free slot
    let tid: int64 = 0
    while tid < DF_MAX_TABLES {
        if _df_data_ptrs[tid] == 0 {
            // Found free slot
            _df_ncols[tid] = ncols
            _df_nrows[tid] = 0
            _df_cap[tid] = 64
            _df_data_ptrs[tid] = alloc(64 * ncols) as int64
            return tid
        }
        tid = tid + 1
    }
    return -1
}

// ============================================
// TSV PARSER — PURE NC (geen C runtime!)
// ============================================

// Count rows and columns in TSV text.
// Returns packed (nrows << 32) | ncols.
fn _df_tsv_dims(text: *int8, has_header: int64): int64 {
    let nrows: int64 = 0
    let ncols: int64 = 0
    let cur_cols: int64 = 1  // at least 1 column
    let i: int64 = 0
    
    loop {
        let c: int64 = text[i]
        if c == 0 { 
            break 
        }
        if c == 9 {  // tab
            cur_cols = cur_cols + 1
        }
        if c == 10 {  // newline
            if cur_cols > ncols {
                ncols = cur_cols
            }
            nrows = nrows + 1
            cur_cols = 1
        }
        i = i + 1
    }
    
    // Handle last line WITHOUT trailing newline (has data, not just \n)
    if cur_cols > 1 {
        if cur_cols > ncols {
            ncols = cur_cols
        }
        nrows = nrows + 1
    }
    
    if has_header == 1 && nrows > 0 {
        nrows = nrows - 1  // don't count header as data row
    }
    
    return (nrows << 32) | ncols
}

// Parse TSV text into flat int64 array.
// Skips header row if has_header == 1.
// Converts numeric text to int64, empty/non-numeric → 0.
fn _df_tsv_parse(text: *int8, has_header: int64, nrows: int64, ncols: int64): *int64 {
    let result: *int64 = alloc(nrows * ncols) as *int64
    let row: int64 = 0
    let col: int64 = 0
    let i: int64 = 0
    let skipping_header: int64 = has_header
    let field_start_idx: int64 = 0
    
    loop {
        let c: int64 = text[i]
        let is_delim: int64 = 0
        if c == 9 || c == 10 || c == 0 { is_delim = 1 }
        
        if is_delim == 1 {
            if skipping_header == 0 {
                // Parse number directly from text + field_start_idx
                let val: int64 = _df_parse_range(text, field_start_idx, i)
                if col < ncols && row < nrows {
                    result[row * ncols + col] = val
                }
                col = col + 1
            }
            
            field_start_idx = i + 1
            
            if c == 10 || c == 0 {
                if skipping_header == 1 {
                    skipping_header = 0
                } else {
                    row = row + 1
                }
                col = 0
            }
            
            if c == 0 { break }
        }
        i = i + 1
    }
    
    return result
}

// Parse integer from text[start..end) — pure NC, no pointer comparison
fn _df_parse_range(text: *int8, start: int64, end: int64): int64 {
    if start >= end { return 0 }
    let result: int64 = 0
    let neg: int64 = 0
    let i: int64 = start
    if text[i] == 45 {  // '-'
        neg = 1
        i = i + 1
    }
    loop {
        if i >= end { break }
        let c: int64 = text[i]
        if c >= 48 && c <= 57 {  // '0'-'9'
            result = result * 10 + (c - 48)
        } else {
            break
        }
        i = i + 1
    }
    if neg == 1 { return 0 - result }
    return result
}

pub fn df_from_tsv(text: *int8, has_header: bool): int64 {
    // Get dims
    let packed: int64 = _df_tsv_dims(text, has_header as int64)
    let parsed_nrows: int64 = packed >> 32
    let parsed_ncols: int64 = packed & 0xFFFFFFFF

    if parsed_nrows <= 0 || parsed_ncols <= 0 {
        return -1
    }

    let tid: int64 = df_create(parsed_ncols)
    if tid < 0 {
        return -1
    }

    _df_nrows[tid] = parsed_nrows

    // Ensure capacity
    if parsed_nrows > _df_cap[tid] {
        _df_data_ptrs[tid] = alloc(parsed_nrows * parsed_ncols) as int64
        _df_cap[tid] = parsed_nrows
    }

    // Parse TSV data in pure NC
    let src: *int64 = _df_tsv_parse(text, has_header as int64, parsed_nrows, parsed_ncols)
    let dst: *int64 = _df_data_ptrs[tid] as *int64
    let total: int64 = parsed_nrows * parsed_ncols
    let i: int64 = 0
    while i < total {
        dst[i] = src[i]
        i = i + 1
    }

    return tid
}

// ============================================
// ACCESS
// ============================================

fn df_get(tid: int64, row: int64, col: int64): int64 {
    if row < 0 || row >= _df_nrows[tid] || col < 0 || col >= _df_ncols[tid] {
        return 0
    }
    let data: *int64 = _df_data_ptrs[tid] as *int64
    return data[row * _df_ncols[tid] + col]
}

fn df_set(tid: int64, row: int64, col: int64, val: int64): void {
    if row < 0 || row >= _df_cap[tid] || col < 0 || col >= _df_ncols[tid] {
        return
    }
    let data: *int64 = _df_data_ptrs[tid] as *int64
    data[row * _df_ncols[tid] + col] = val
}

fn df_nrows(tid: int64): int64 {
    return _df_nrows[tid]
}

fn df_ncols(tid: int64): int64 {
    return _df_ncols[tid]
}

// Set the number of active rows (for manual data filling)
fn df_set_nrows(tid: int64, n: int64): void {
    _df_nrows[tid] = n
}

// ============================================
// OPERATIONS
// ============================================

// Sum of a column
fn df_sum(tid: int64, col: int64): int64 {
    let total: int64 = 0
    let data: *int64 = _df_data_ptrs[tid] as *int64
    let ncols: int64 = _df_ncols[tid]
    let i: int64 = 0
    while i < _df_nrows[tid] {
        total = total + data[i * ncols + col]
        i = i + 1
    }
    return total
}

// Mean of a column
fn df_mean(tid: int64, col: int64): int64 {
    if _df_nrows[tid] == 0 {
        return 0
    }
    return df_sum(tid, col) / _df_nrows[tid]
}

// Get min of a column
fn df_min(tid: int64, col: int64): int64 {
    let data: *int64 = _df_data_ptrs[tid] as *int64
    let ncols: int64 = _df_ncols[tid]
    let result: int64 = data[col]
    let i: int64 = 1
    while i < _df_nrows[tid] {
        if data[i * ncols + col] < result {
            result = data[i * ncols + col]
        }
        i = i + 1
    }
    return result
}

// Get max of a column
fn df_max(tid: int64, col: int64): int64 {
    let data: *int64 = _df_data_ptrs[tid] as *int64
    let ncols: int64 = _df_ncols[tid]
    let result: int64 = data[col]
    let i: int64 = 1
    while i < _df_nrows[tid] {
        if data[i * ncols + col] > result {
            result = data[i * ncols + col]
        }
        i = i + 1
    }
    return result
}

// Count rows where column value equals val
fn df_count_where(tid: int64, col: int64, val: int64): int64 {
    let count: int64 = 0
    let data: *int64 = _df_data_ptrs[tid] as *int64
    let ncols: int64 = _df_ncols[tid]
    let i: int64 = 0
    while i < _df_nrows[tid] {
        if data[i * ncols + col] == val {
            count = count + 1
        }
        i = i + 1
    }
    return count
}

// ============================================
// I/O
// ============================================

// Print DataFrame as table
fn df_print(tid: int64): void {
    let data: *int64 = _df_data_ptrs[tid] as *int64
    let ncols: int64 = _df_ncols[tid]
    let i: int64 = 0
    while i < _df_nrows[tid] {
        let j: int64 = 0
        while j < ncols {
            print(data[i * ncols + j])
            if j < ncols - 1 {
                print_str("\t")
            }
            j = j + 1
        }
        print_nl()
        i = i + 1
    }
}

// Free a DataFrame
fn df_free(tid: int64): void {
    _df_nrows[tid] = 0
    _df_ncols[tid] = 0
    _df_cap[tid] = 0
    _df_data_ptrs[tid] = 0
}
