// openpyxl.nc - Excel XLSX Module for NoodleCore
// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// openpyxl-compatible API via C runtime shim (nc_runtime_xlsx.c).
// NC codegen flattens all types to int64, so we use opaque int64 handles
// for workbooks and worksheets.
//
// API mirrors Python's openpyxl module:
//   wb = openpyxl_create()
//   ws = openpyxl_create_sheet(wb, "Sheet1")
//   openpyxl_write_cell(wb, ws, row, col, "value")
//   openpyxl_save(wb, "output.xlsx")
//   openpyxl_close(wb)
//
// Reading:
//   count = openpyxl_sheet_count("input.xlsx")
//   xml = openpyxl_extract_xml("input.xlsx", 1)
//   names = openpyxl_sheet_names("input.xlsx")

// ========================================
// WRITE FUNCTIONS
// ========================================

// Create a new workbook. Returns workbook handle (>0) or 0 on error.
extern fn openpyxl_create(filepath: int64) -> int64

// Create a new sheet in the workbook. Returns sheet index (>=0).
extern fn openpyxl_create_sheet(wb: int64, name: int64) -> int64

// Write a cell value (text) at row, col (0-indexed)
extern fn openpyxl_write_cell(wb: int64, si: int64, row: int64, col: int64, val: int64) -> void

// Set bold on a cell
extern fn openpyxl_set_bold(wb: int64, si: int64, row: int64, col: int64) -> void

// Set fill color on a cell (RGB as int64, e.g. 0xFF0000 for red)
extern fn openpyxl_set_fill(wb: int64, si: int64, row: int64, col: int64, rgb: int64) -> void

// Set column width (e.g. "A" -> width 15.0)
extern fn openpyxl_set_col_width(wb: int64, si: int64, letter: int64, width: int64) -> void

// Freeze panes (e.g. "A2" freezes top row)
extern fn openpyxl_freeze_panes(wb: int64, si: int64, ref: int64) -> void

// Save workbook to file
extern fn openpyxl_save(wb: int64, filepath: int64) -> int64

// Close workbook and free resources
extern fn openpyxl_close(wb: int64) -> void

// ========================================
// READ FUNCTIONS
// ========================================

// Get number of sheets in an .xlsx file
extern fn openpyxl_sheet_count(filepath: int64) -> int64

// Extract sheet XML content (for parsing)
// Returns string handle with XML content of the specified sheet (1-indexed)
extern fn openpyxl_extract_xml(filepath: int64, sheet_num: int64) -> int64

// Extract shared strings XML
extern fn openpyxl_extract_shared(filepath: int64) -> int64

// Get sheet names as comma-separated string
extern fn openpyxl_sheet_names(filepath: int64) -> int64
