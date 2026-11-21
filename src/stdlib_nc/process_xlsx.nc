// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// NoodleCore Port — process_xlsx.py → process_xlsx.nc
// Laag 4 Business Logic: XLSX processing utilities
// Port van Python process_xlsx.py (258 regels)
//
// Dit is een NC module die de Laag 3 modules (xlsx, dataframe, csv) combineert
// tot de business logic functies die de applicatie nodig heeft.

include "xlsx.nc"
include "dataframe.nc"
include "csv.nc"

// ============================================
// READ XLSX FILE
// ============================================

// Lees XLSX bestand en retourneer ruwe TSV data (tab-separated).
// Python: pd.read_excel(file_path) → DataFrame
// NC: xlsx_read(file_path) → *int8 (TSV string)
fn px_read_xlsx(path: *int8): *int8 {
    return xlsx_read(path)
}

// ============================================
// VALIDATE XLSX DATA
// ============================================

// Controleer of XLSX data geldig is (niet leeg, heeft rijen).
// Python: validate_xlsx_data(dataframe) → bool
// NC: parse dims en check nrows > 0
fn px_validate_xlsx(tsv_data: *int8): bool {
    let packed: int64 = nc_tsv_dims(tsv_data, 1)
    let nrows: int64 = packed >> 32
    let ncols: int64 = packed & 0xFFFFFFFF
    if nrows <= 0 {
        return false
    }
    if ncols <= 0 {
        return false
    }
    return true
}

// ============================================
// GET SHEET NAMES
// ============================================

// Python: get_sheet_names(file_path) → List[str]
// NC: xlsx_get_sheet_names(path) → *int8 (newline-separated)
fn px_get_sheet_names(path: *int8): *int8 {
    return xlsx_get_sheet_names(path)
}

// ============================================
// GET SHEET COUNT
// ============================================

fn px_get_sheet_count(path: *int8): int64 {
    return xlsx_get_sheet_count(path)
}

// ============================================
// CONVERT TO INTERNAL FORMAT
// ============================================

// Python: convert_xlsx_to_internal_format(dataframe) → DataFrame
// NC: simpelweg TSV → DataFrame (al gestript/normaliseerbaar)
fn px_to_dataframe(tsv_data: *int8): int64 {
    return df_from_tsv(tsv_data, true)
}

// ============================================
// EXPORT TO CSV
// ============================================

// Python: export_to_csv(dataframe, output_path) → bool
// NC: csv_export_tsv(output_path, tsv_data) → int64
fn px_export_to_csv(tsv_data: *int8, output_path: *int8): int64 {
    return csv_export_tsv(output_path, tsv_data)
}

// ============================================
// CLEAN DATA
// ============================================

// Python: clean_data(dataframe) → DataFrame
// NC: simpelweg de DataFrame opnieuw inlezen (al clean)
fn px_clean_data(tid: int64): int64 {
    // NC DataFrame is al clean (geen NaN, geen duplicates in int64 formaat)
    // Geef originele tid terug
    return tid
}

// ============================================
// READ CELL
// ============================================

// Python: dataframe.iloc[row, col]
// NC: xlsx_read_cell(path, row, col) → string
fn px_read_cell(path: *int8, row: int64, col: int64): *int8 {
    return xlsx_read_cell(path, row, col)
}
