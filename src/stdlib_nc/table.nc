// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// table.nc - Table/DataFrame for NoodleCore
// Ported from table.py 2026-03-11

// Table type
type Table = struct {
    columns: list,      // Column names
    data: list,         // List of rows (dicts)
    types: dict         // Column types
}

// Create empty table
pub fn new(columns: list = []) -> Table {
    return Table {
        columns: columns,
        data: [],
        types: {}
    }
}

// Create table from list of dicts
pub fn from_dicts(dicts: list) -> Table {
    if dicts.length() == 0 {
        return new()
    }
    
    let columns = dicts[0].keys().to_list()
    let t = new(columns)
    t.data = dicts
    return t
}

// Create table from list of lists
pub fn from_lists(columns: list, rows: list) -> Table {
    let t = new(columns)
    for row in rows {
        let row_dict = {}
        for i in range(0, columns.length()) {
            row_dict[columns[i]] = row[i]
        }
        t.data.append(row_dict)
    }
    return t
}

// Add row
pub fn add_row(t: Table, row: dict) -> Table {
    t.data.append(row)
    return t
}

// Add rows
pub fn add_rows(t: Table, rows: list) -> Table {
    for row in rows {
        t.data.append(row)
    }
    return t
}

// Get row by index
pub fn row(t: Table, index: int) -> dict {
    return t.data[index]
}

// Get column values
pub fn column(t: Table, name: string) -> list {
    let result = []
    for row in t.data {
        if row.has(name) {
            result.append(row[name])
        } else {
            result.append(none)
        }
    }
    return result
}

// Get cell value
pub fn cell(t: Table, row_idx: int, col_name: string) -> any {
    return t.data[row_idx][col_name]
}

// Set cell value
pub fn set_cell(t: Table, row_idx: int, col_name: string, value: any) -> Table {
    t.data[row_idx][col_name] = value
    return t
}

// Number of rows
pub fn num_rows(t: Table) -> int {
    return t.data.length()
}

// Number of columns
pub fn num_cols(t: Table) -> int {
    return t.columns.length()
}

// Filter rows
pub fn filter(t: Table, predicate: function) -> Table {
    let result = new(t.columns)
    for row in t.data {
        if predicate(row) {
            result.data.append(row)
        }
    }
    return result
}

// Select columns
pub fn select(t: Table, columns: list) -> Table {
    let result = new(columns)
    for row in t.data {
        let new_row = {}
        for col in columns {
            if row.has(col) {
                new_row[col] = row[col]
            }
        }
        result.data.append(new_row)
    }
    return result
}

// Sort by column
pub fn sort(t: Table, column: string, descending: bool = false) -> Table {
    let result = new(t.columns)
    result.data = t.data.copy()
    
    result.data.sort(fn(a: dict, b: dict) -> int {
        let va = a[column]
        let vb = b[column]
        if va < vb { return descending ? 1 : -1 }
        if va > vb { return descending ? -1 : 1 }
        return 0
    })
    
    return result
}

// Group by column
pub fn group_by(t: Table, column: string) -> dict {
    let groups = {}
    
    for row in t.data {
        let key = row[column]
        if !groups.has(key) {
            groups[key] = []
        }
        groups[key].append(row)
    }
    
    return groups
}

// Aggregate column
pub fn aggregate(t: Table, column: string, agg_fn: function) -> any {
    let values = column(t, column)
    return agg_fn(values)
}

// Sum column
pub fn sum(t: Table, column: string) -> float {
    let values = column(t, column)
    let result = 0.0
    for v in values {
        if v != none {
            result = result + v
        }
    }
    return result
}

// Mean of column
pub fn mean(t: Table, column: string) -> float {
    let values = column(t, column)
    let total = 0.0
    let count = 0
    for v in values {
        if v != none {
            total = total + v
            count = count + 1
        }
    }
    return total / count
}

// Min of column
pub fn min(t: Table, column: string) -> float {
    let values = column(t, column)
    let result = none
    for v in values {
        if v != none {
            if result == none || v < result {
                result = v
            }
        }
    }
    return result
}

// Max of column
pub fn max(t: Table, column: string) -> float {
    let values = column(t, column)
    let result = none
    for v in values {
        if v != none {
            if result == none || v > result {
                result = v
            }
        }
    }
    return result
}

// Join tables
pub fn join(left: Table, right: Table, on: string, how: string = "inner") -> Table {
    let result = new(left.columns + right.columns)
    
    // Build index on right
    let right_index = {}
    for row in right.data {
        let key = row[on]
        if !right_index.has(key) {
            right_index[key] = []
        }
        right_index[key].append(row)
    }
    
    // Match with left
    for left_row in left.data {
        let key = left_row[on]
        if right_index.has(key) {
            for right_row in right_index[key] {
                let merged = {}
                for col in left.columns {
                    merged[col] = left_row[col]
                }
                for col in right.columns {
                    if col != on {
                        merged[col] = right_row[col]
                    }
                }
                result.data.append(merged)
            }
        } else if how == "left" {
            let merged = {}
            for col in left.columns {
                merged[col] = left_row[col]
            }
            result.data.append(merged)
        }
    }
    
    return result
}

// Map over rows
pub fn map(t: Table, fn: function) -> Table {
    let result = new(t.columns)
    for row in t.data {
        result.data.append(fn(row))
    }
    return result
}

// For each row
pub fn foreach(t: Table, fn: function) -> int {
    for row in t.data {
        fn(row)
    }
    return t.data.length()
}

// Convert to list of dicts
pub fn to_dicts(t: Table) -> list {
    return t.data.copy()
}

// Convert to list of lists
pub fn to_lists(t: Table) -> list {
    let result = []
    for row in t.data {
        let values = []
        for col in t.columns {
            values.append(row[col])
        }
        result.append(values)
    }
    return result
}

// Test function
pub fn test() -> int {
    // Test creation
    let t = from_dicts([
        {"name": "Alice", "age": 30},
        {"name": "Bob", "age": 25},
        {"name": "Charlie", "age": 35}
    ])
    
    assert(num_rows(t) == 3, "table.from_dicts rows failed")
    assert(num_cols(t) == 2, "table.from_dicts cols failed")
    
    // Test column
    let ages = column(t, "age")
    assert(ages == [30, 25, 35], "table.column failed")
    
    // Test filter
    let over_30 = filter(t, fn(row: dict) -> bool { return row["age"] > 25 })
    assert(num_rows(over_30) == 2, "table.filter failed")
    
    // Test sort
    let sorted = sort(t, "age")
    assert(row(sorted, 0)["age"] == 25, "table.sort failed")
    
    // Test aggregate
    let total = sum(t, "age")
    assert(total == 90, "table.sum failed")
    
    let avg = mean(t, "age")
    assert(avg == 30, "table.mean failed")
    
    print("[OK] table.nc tests passed")
    return 8
}