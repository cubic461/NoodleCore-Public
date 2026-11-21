// Noodle Standard Library - XLSX Module
// Excel .xlsx reader/writer — replaces openpyxl
// Copyright (c) 2026 Michael van Erp
//
// .xlsx files are ZIP archives containing XML.
// C runtime: ZIP decompressie alleen (nc_xlsx_extract_xml).
// XML parsing: VOLLEDIG PURE NC (byte-level, geen C runtime!).

include "strutils.nc"

// ============================================
// C RUNTIME: alleen ZIP decompressie
// ============================================

// Extract raw XML from XLSX ZIP archive.
// sheet_num: 1-based sheet number.
// Returns null-terminated XML string, or 0 on failure.
extern fn nc_xlsx_extract_xml(filepath: *int8, sheet_num: int64): *int8

// Extract sharedStrings XML from XLSX ZIP archive.
// Returns null-terminated XML string, or 0 if none.
extern fn nc_xlsx_extract_shared(filepath: *int8): *int8

// Get sheet count from workbook.xml
extern fn nc_xlsx_sheet_count(filepath: *int8): int64

// ============================================
// PURE NC XML PARSER
// ============================================

// Find substring in string. Returns index or -1.
// Pure NC byte-level search.
fn _xlsx_find_str(haystack: *int8, needle: *int8, start: int64): int64 {
    let h_len: int64 = __builtin_string_length(haystack)
    let n_len: int64 = __builtin_string_length(needle)
    if n_len == 0 { return start }
    if n_len > h_len { return -1 }
    
    let i: int64 = start
    loop {
        if i + n_len > h_len { break }
        
        let is_match: int64 = 1
        let j: int64 = 0
        loop {
            if j >= n_len { break }
            if haystack[i + j] != needle[j] {
                is_match = 0
                break
            }
            j = j + 1
        }
        
        if is_match == 1 { return i }
        i = i + 1
    }
    return -1
}

// Extract text between two tags starting from position.
// Returns (end_pos << 32) | extracted_len.
// Writes extracted text into buf.
fn _xlsx_extract_between(xml: *int8, pos: int64, open_tag: *int8, close_tag: *int8,
                          buf: *int8): int64 {
    let open_len: int64 = __builtin_string_length(open_tag)
    let close_len: int64 = __builtin_string_length(close_tag)
    
    // Find open tag from pos
    let open_pos: int64 = _xlsx_find_str(xml, open_tag, pos)
    if open_pos < 0 { return 0 }
    
    let text_start: int64 = open_pos + open_len
    
    // Find close tag from text_start
    let close_pos: int64 = _xlsx_find_str(xml, close_tag, text_start)
    if close_pos < 0 { return 0 }
    
    let text_len: int64 = close_pos - text_start
    
    // Copy text to buf
    let i: int64 = 0
    loop {
        if i >= text_len { break }
        buf[i] = xml[text_start + i]
        i = i + 1
    }
    buf[text_len] = 0
    
    // Return: end position (after close tag) and text length
    let end_pos: int64 = close_pos + close_len
    return (end_pos << 32) | text_len
}

// ============================================
// HIGH-LEVEL API
// ============================================

// Read all cell values from sheet 1 of an .xlsx file.
// Returns tab-separated rows (newline-separated).
pub fn xlsx_read(path: *int8): *int8 {
    let xml: *int8 = nc_xlsx_extract_xml(path, 1)
    if xml == 0 { return "" }
    
    // Result buffer
    let result: *int8 = alloc(65536) as *int8
    let rpos: int64 = 0
    let col: int64 = 0
    let has_data: int64 = 0
    let field_buf: *int8 = alloc(1024) as *int8
    
    // Find <sheetData>
    let pos: int64 = _xlsx_find_str(xml, "<sheetData>", 0)
    if pos < 0 { pos = 0 }
    
    loop {
        // Find next interesting tag
        let t_pos: int64 = _xlsx_find_str(xml, "<t>", pos)
        let v_pos: int64 = _xlsx_find_str(xml, "<v>", pos)
        let row_pos: int64 = _xlsx_find_str(xml, "</row>", pos)
        
        // Pick the earliest match
        let next_pos: int64 = -1
        let tag_type: int64 = 0  // 1=t, 2=v, 3=row
        
        if t_pos >= 0 {
            next_pos = t_pos
            tag_type = 1
        }
        if v_pos >= 0 {
            if next_pos < 0 || v_pos < next_pos {
                next_pos = v_pos
                tag_type = 2
            }
        }
        if row_pos >= 0 {
            if next_pos < 0 || row_pos < next_pos {
                next_pos = row_pos
                tag_type = 3
            }
        }
        
        if next_pos < 0 { break }  // No more tags
        
        if tag_type == 3 {
            // Row boundary
            if has_data == 1 {
                result[rpos] = 10  // newline
                rpos = rpos + 1
            }
            col = 0
            has_data = 0
            pos = row_pos + 6  // len("</row>")
        } else {
            // Extract tag content
            let open_tag: *int8 = "<t>"
            let close_tag: *int8 = "</t>"
            if tag_type == 2 {
                open_tag = "<v>"
                close_tag = "</v>"
            }
            
            let packed: int64 = _xlsx_extract_between(xml, next_pos, open_tag, close_tag, field_buf)
            if packed == 0 { break }
            
            let text_len: int64 = packed & 0xFFFFFFFF
            let end_pos: int64 = packed >> 32
            
            // Add tab separator if needed
            if col > 0 && has_data == 1 {
                result[rpos] = 9  // tab
                rpos = rpos + 1
            }
            
            // Copy field to result
            let k: int64 = 0
            loop {
                if k >= text_len { break }
                result[rpos] = field_buf[k]
                rpos = rpos + 1
                k = k + 1
            }
            
            col = col + 1
            has_data = 1
            pos = end_pos
        }
    }
    
    result[rpos] = 0
    return result
}

// Get sheet count
pub fn xlsx_get_sheet_count(path: *int8): int64 {
    return nc_xlsx_sheet_count(path)
}

// Get sheet names (delegates to C runtime for now — needs workbook.xml parse)
extern fn nc_xlsx_sheet_names(filepath: *int8): *int8

pub fn xlsx_get_sheet_names(path: *int8): *int8 {
    return nc_xlsx_sheet_names(path)
}

// Read a cell value at specific row and column (0-indexed).
pub fn xlsx_read_cell(path: *int8, row: int64, col: int64): *int8 {
    // Read all data, then find the right row/col
    let data: *int8 = xlsx_read(path)
    if data == "" { return "" }
    
    let current_row: int64 = 0
    let current_col: int64 = 0
    let field_start: int64 = 0
    let i: int64 = 0
    let result_buf: *int8 = alloc(1024) as *int8
    
    loop {
        let c: int64 = data[i]
        if c == 9 {  // tab
            if current_row == row && current_col == col {
                // Copy field
                let k: int64 = 0
                loop {
                    if k >= i - field_start { break }
                    result_buf[k] = data[field_start + k]
                    k = k + 1
                }
                result_buf[i - field_start] = 0
                return result_buf
            }
            current_col = current_col + 1
            field_start = i + 1
        }
        if c == 10 {  // newline
            if current_row == row && current_col == col {
                let k: int64 = 0
                loop {
                    if k >= i - field_start { break }
                    result_buf[k] = data[field_start + k]
                    k = k + 1
                }
                result_buf[i - field_start] = 0
                return result_buf
            }
            current_row = current_row + 1
            current_col = 0
            field_start = i + 1
        }
        if c == 0 { break }
        i = i + 1
    }
    
    return ""
}

// ============================================
// XLSX WRITER API (C runtime: nc_runtime_xlsx.c)
// ============================================

// Create a new workbook. Returns workbook handle.
extern fn nc_xlsx_create(filepath: *int8): int64

// Write a cell value (row, col are 1-based)
extern fn nc_xlsx_write_cell(wb: int64, sheet: int64, row: int64, col: int64, value: *int8): void

// Set cell bold
extern fn nc_xlsx_set_bold(wb: int64, sheet: int64, row: int64, col: int64): void

// Set cell fill color (RGB as int: 0xFF0000 = red)
extern fn nc_xlsx_set_fill(wb: int64, sheet: int64, row: int64, col: int64, rgb: int64): void

// Set column width (letter: "A", "B", etc)
extern fn nc_xlsx_set_col_width(wb: int64, sheet: int64, letter: *int8, width: float64): void

// Freeze panes (cell_ref: "A2")
extern fn nc_xlsx_freeze_panes(wb: int64, sheet: int64, cell_ref: *int8): void

// Create a new sheet. Returns sheet index.
extern fn nc_xlsx_create_sheet(wb: int64, name: *int8): int64

// Save workbook to .xlsx file. Returns 1 on success.
extern fn nc_xlsx_save(wb: int64, filepath: *int8): int64

// Close workbook and free memory.
extern fn nc_xlsx_close(wb: int64): void
