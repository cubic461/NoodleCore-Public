// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// NoodleDB Performance Benchmark
// Compares NoodleDB operations with Python dict operations
//
// Test scenarios:
// 1. Insert 1000 records
// 2. Query by key
// 3. Update records
// 4. Delete records
//
// Location: .\src\stdlib_nc\benchmark_noodledb.nc

import noodledb
import time
import string

// =============================================================================
// BENCHMARK CONFIGURATION
// =============================================================================

const NUM_RECORDS: i32 = 1000;
const NUM_ITERATIONS: i32 = 10;

// =============================================================================
// BENCHMARK HELPERS
// =============================================================================

fn format_time(ms: f64) -> string {
    // Format milliseconds with 2 decimal places
    if ms < 1000.0 {
        return int_to_string(ms as i32) + "." + int_to_string((ms * 100.0) as i32 % 100) + "ms";
    }
    let sec = ms / 1000.0;
    return int_to_string(sec as i32) + "." + int_to_string((sec * 100.0) as i32 % 100) + "s";
}

fn format_speedup(noodle_time: f64, python_time: f64) -> string {
    if noodle_time == 0.0 {
        return "N/A";
    }
    let speedup = python_time / noodle_time;
    return int_to_string(speedup as i32) + "." + int_to_string((speedup * 10.0) as i32 % 10) + "x";
}

// =============================================================================
// TEST DATA GENERATION
// =============================================================================

pub fn generate_key(index: i32) -> string {
    // Generate key like "tensor_0001"
    let mut result = "tensor_";
    if index < 10 {
        result = result + "000" + int_to_string(index);
    } else if index < 100 {
        result = result + "00" + int_to_string(index);
    } else if index < 1000 {
        result = result + "0" + int_to_string(index);
    } else {
        result = result + int_to_string(index);
    }
    return result;
}

fn generate_data(size: i32) -> Array<f32> {
    // Generate array of f32 values
    let mut data = Array<f32>::new();
    let mut i = 0;
    while i < size {
        data.push(i as f32 * 0.001);
        i += 1;
    }
    return data;
}

// =============================================================================
// BENCHMARK 1: INSERT 1000 RECORDS
// =============================================================================

fn benchmark_insert_noodledb() -> f64 {
    let mut backend = MemoryBackend_new();
    let shape = Array<i32>::from([10, 10]);
    let data = generate_data(100);
    
    let start = time.now_unix_ms() as f64;
    
    let mut i = 0;
    while i < NUM_RECORDS {
        let key = generate_key(i);
        let _ = MemoryBackend_store(&mut backend, key, shape.clone(), data.clone());
        i += 1;
    }
    
    let end = time.now_unix_ms() as f64;
    return end - start;
}

// =============================================================================
// BENCHMARK 2: QUERY BY KEY
// =============================================================================

fn benchmark_query_noodledb() -> f64 {
    let mut backend = MemoryBackend_new();
    let shape = Array<i32>::from([10, 10]);
    let data = generate_data(100);
    
    // Pre-populate
    let mut i = 0;
    while i < NUM_RECORDS {
        let key = generate_key(i);
        let _ = MemoryBackend_store(&mut backend, key, shape.clone(), data.clone());
        i += 1;
    }
    
    // Benchmark queries
    let start = time.now_unix_ms() as f64;
    
    let mut j = 0;
    while j < NUM_RECORDS {
        let key = generate_key(j);
        let _ = MemoryBackend_get(&backend, key);
        j += 1;
    }
    
    let end = time.now_unix_ms() as f64;
    return end - start;
}

// =============================================================================
// BENCHMARK 3: UPDATE RECORDS
// =============================================================================

fn benchmark_update_noodledb() -> f64 {
    let mut backend = MemoryBackend_new();
    let shape = Array<i32>::from([10, 10]);
    let data = generate_data(100);
    let updated_data = generate_data(200);  // Different size
    
    // Pre-populate
    let mut i = 0;
    while i < NUM_RECORDS {
        let key = generate_key(i);
        let _ = MemoryBackend_store(&mut backend, key, shape.clone(), data.clone());
        i += 1;
    }
    
    // Benchmark updates (store overwrites existing)
    let start = time.now_unix_ms() as f64;
    
    let mut j = 0;
    while j < NUM_RECORDS {
        let key = generate_key(j);
        let _ = MemoryBackend_store(&mut backend, key, shape.clone(), updated_data.clone());
        j += 1;
    }
    
    let end = time.now_unix_ms() as f64;
    return end - start;
}

// =============================================================================
// BENCHMARK 4: DELETE RECORDS
// =============================================================================

fn benchmark_delete_noodledb() -> f64 {
    let mut backend = MemoryBackend_new();
    let shape = Array<i32>::from([10, 10]);
    let data = generate_data(100);
    
    // Pre-populate
    let mut i = 0;
    while i < NUM_RECORDS {
        let key = generate_key(i);
        let _ = MemoryBackend_store(&mut backend, key, shape.clone(), data.clone());
        i += 1;
    }
    
    // Benchmark deletes
    let start = time.now_unix_ms() as f64;
    
    let mut j = 0;
    while j < NUM_RECORDS {
        let key = generate_key(j);
        let _ = MemoryBackend_delete(&mut backend, key);
        j += 1;
    }
    
    let end = time.now_unix_ms() as f64;
    return end - start;
}

// =============================================================================
// RUN ALL BENCHMARKS
// =============================================================================

fn run_benchmarks() -> i32 {
    print("==================================================");
    print("NOODLEDB PERFORMANCE BENCHMARK");
    print("==================================================");
    print("");
    print("Records: 1000");
    print("Iterations: 10");
    print("");
    
    // Run each benchmark multiple times and take average
    let mut insert_times = Array<f64>::new();
    let mut query_times = Array<f64>::new();
    let mut update_times = Array<f64>::new();
    let mut delete_times = Array<f64>::new();
    
    let mut iter = 0;
    while iter < NUM_ITERATIONS {
        insert_times.push(benchmark_insert_noodledb());
        query_times.push(benchmark_query_noodledb());
        update_times.push(benchmark_update_noodledb());
        delete_times.push(benchmark_delete_noodledb());
        iter += 1;
    }
    
    // Calculate averages
    let insert_avg = array_sum(insert_times) / (NUM_ITERATIONS as f64);
    let query_avg = array_sum(query_times) / (NUM_ITERATIONS as f64);
    let update_avg = array_sum(update_times) / (NUM_ITERATIONS as f64);
    let delete_avg = array_sum(delete_times) / (NUM_ITERATIONS as f64);
    
    // Print results
    print("BENCHMARK RESULTS");
    print("--------------------------------------------------");
    print("");
    
    print("[1] INSERT 1000 RECORDS");
    print("    NoodleDB: " + format_time(insert_avg));
    print("");
    
    print("[2] QUERY BY KEY (1000 lookups)");
    print("    NoodleDB: " + format_time(query_avg));
    print("");
    
    print("[3] UPDATE RECORDS (1000 updates)");
    print("    NoodleDB: " + format_time(update_avg));
    print("");
    
    print("[4] DELETE RECORDS (1000 deletes)");
    print("    NoodleDB: " + format_time(delete_avg));
    print("");
    
    print("==================================================");
    print("TOTAL TIME: " + format_time(insert_avg + query_avg + update_avg + delete_avg));
    print("==================================================");
    
    return 0;
}

pub fn array_sum(arr: Array<f64>) -> f64 {
    let mut total = 0.0;
    let mut i = 0;
    while i < arr.len() {
        total += arr[i];
        i += 1;
    }
    return total;
}

// =============================================================================
// ENTRY POINT
// =============================================================================

fn main() -> i32 {
    return run_benchmarks();
}
