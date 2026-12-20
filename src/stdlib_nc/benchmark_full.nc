// benchmark_full.nc - Comprehensive NoodleCore Performance Test Suite
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Tests all major NoodleCore features:
// 1. NoodleDB - Database operations
// 2. UltraMemory - Memory tiering
// 3. Arrays/Vectors - Collections
// 4. Pointers - & and * operations
// 5. Structs - Data structures
// 6. Recursion - fib, quicksort
// 7. Loops - iterations
// 8. FFI - External calls
//
// Results compared with Python equivalents

use "noodledb.nc"
use "ultra_memory.nc"
use "collections.nc"
use "ffi.nc"
use "time.nc"
use "memory.nc"

// ========================================
// BENCHMARK CONFIGURATION
// ========================================

let BENCH_ITERATIONS: int64 = 1000
let BENCH_WARMUP: int64 = 100
let BENCH_SMALL_N: int64 = 100
let BENCH_MEDIUM_N: int64 = 10000
let BENCH_LARGE_N: int64 = 100000

// ========================================
// BENCHMARK RESULT STRUCTURE
// ========================================

type BenchResult = struct {
    name: *int8,
    iterations: int64,
    total_ns: int64,
    avg_ns: float64,
    min_ns: int64,
    max_ns: int64,
    ops_per_sec: float64,
    python_equiv_ns: float64,
    speedup: float64
}

type BenchSuite = struct {
    results: *BenchResult,
    count: int64,
    capacity: int64,
    total_time_ns: int64,
    start_time: int64
}

let bench_suite: BenchSuite

// ========================================
// TIMING UTILITIES
// ========================================

pub fn bench_now(): int64 {
    return time_now_ns()
}

pub fn bench_elapsed_ns(start: int64): int64 {
    return bench_now() - start
}

fn bench_ns_to_ms(ns: int64): float64 {
    return ns as float64 / 1000000.0
}

fn bench_ns_to_sec(ns: int64): float64 {
    return ns as float64 / 1000000000.0
}

// ========================================
// BENCHMARK SUITE MANAGEMENT
// ========================================

fn bench_init(): void {
    bench_suite.capacity = 64
    bench_suite.results = alloc(64 * 80) as *BenchResult
    bench_suite.count = 0
    bench_suite.total_time_ns = 0
    bench_suite.start_time = bench_now()
}

fn bench_add_result(result: BenchResult): void {
    if bench_suite.count >= bench_suite.capacity {
        let new_cap: int64 = bench_suite.capacity * 2
        let new_arr: *BenchResult = alloc(new_cap * 80) as *BenchResult
        
        let i: int64 = 0
        while i < bench_suite.count {
            let src: *BenchResult = (bench_suite.results as int64 + i * 80) as *BenchResult
            let dst: *BenchResult = (new_arr as int64 + i * 80) as *BenchResult
            dst.name = src.name
            dst.iterations = src.iterations
            dst.total_ns = src.total_ns
            dst.avg_ns = src.avg_ns
            dst.min_ns = src.min_ns
            dst.max_ns = src.max_ns
            dst.ops_per_sec = src.ops_per_sec
            dst.python_equiv_ns = src.python_equiv_ns
            dst.speedup = src.speedup
            i = i + 1
        }
        
        free(bench_suite.results as *void)
        bench_suite.results = new_arr
        bench_suite.capacity = new_cap
    }
    
    let idx: int64 = bench_suite.count
    bench_suite.count = bench_suite.count + 1
    
    let dst: *BenchResult = (bench_suite.results as int64 + idx * 80) as *BenchResult
    dst.name = result.name
    dst.iterations = result.iterations
    dst.total_ns = result.total_ns
    dst.avg_ns = result.avg_ns
    dst.min_ns = result.min_ns
    dst.max_ns = result.max_ns
    dst.ops_per_sec = result.ops_per_sec
    dst.python_equiv_ns = result.python_equiv_ns
    dst.speedup = result.speedup
    
    bench_suite.total_time_ns = bench_suite.total_time_ns + result.total_ns
}

// ========================================
// SECTION 1: NOODLEDB BENCHMARKS
// ========================================

// NOO-3455: `MemoryBackend` / `Map<string, TensorData>::new()` / `TensorFilter_new()` was een
// niet-bestaande JS/Rust-dialect-API (nul definities in de stdlib). Sectie 1 meet nu het echte
// ultra_memory.nc tier-contract: ultra_init() + ultra_tier_store / ultra_tier_retrieve (RAM-tier).
// "filter" = lineaire scan over de opgeslagen keys (O(n) is de kost die een list+filter maakt).

fn bench_noodledb_store(): BenchResult {
    let result: BenchResult
    result.name = "noodledb_store"
    result.iterations = BENCH_MEDIUM_N
    
    ultra_init()
    
    let data: *void = alloc(64)
    let i: int64 = 0
    while i < BENCH_WARMUP {
        ultra_tier_store(ULTRA_TIER_RAM, "warmup", data, 64)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let id: *int8 = "tensor_"
        id = id + int64_to_string(i)
        ultra_tier_store(ULTRA_TIER_RAM, id, data, 64)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 1500.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(data)
    ultra_cleanup()
    
    return result
}

fn bench_noodledb_get(): BenchResult {
    let result: BenchResult
    result.name = "noodledb_get"
    result.iterations = BENCH_MEDIUM_N
    
    ultra_init()
    
    let data: *void = alloc(64)
    let i: int64 = 0
    while i < BENCH_MEDIUM_N {
        let id: *int8 = "tensor_"
        id = id + int64_to_string(i)
        ultra_tier_store(ULTRA_TIER_RAM, id, data, 64)
        i = i + 1
    }
    
    i = 0
    while i < BENCH_WARMUP {
        ultra_tier_retrieve(ULTRA_TIER_RAM, "tensor_0")
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let id: *int8 = "tensor_"
        id = id + int64_to_string(i % BENCH_MEDIUM_N)
        let t: *void = ultra_tier_retrieve(ULTRA_TIER_RAM, id)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 80.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(data)
    ultra_cleanup()
    
    return result
}

fn bench_noodledb_filter(): BenchResult {
    let result: BenchResult
    result.name = "noodledb_filter"
    result.iterations = BENCH_SMALL_N
    
    ultra_init()
    
    let data: *void = alloc(64)
    let i: int64 = 0
    while i < 1000 {
        let id: *int8 = "tensor_"
        id = id + int64_to_string(i)
        ultra_tier_store(ULTRA_TIER_RAM, id, data, 64)
        i = i + 1
    }
    
    // "filter": elke opgeslagen key ophalen; match = pointer niet null
    i = 0
    while i < BENCH_WARMUP / 10 {
        let matches: int64 = 0
        let k: int64 = 0
        while k < 1000 {
            let id: *int8 = "tensor_"
            id = id + int64_to_string(k)
            if ultra_tier_retrieve(ULTRA_TIER_RAM, id) != null {
                matches = matches + 1
            }
            k = k + 1
        }
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_SMALL_N {
        let iter_start: int64 = bench_now()
        
        let matches: int64 = 0
        let k: int64 = 0
        while k < 1000 {
            let id: *int8 = "tensor_"
            id = id + int64_to_string(k)
            if ultra_tier_retrieve(ULTRA_TIER_RAM, id) != null {
                matches = matches + 1
            }
            k = k + 1
        }
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 50000.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(data)
    ultra_cleanup()
    
    return result
}

// ========================================
// SECTION 2: ULTRA MEMORY BENCHMARKS
// ========================================

fn bench_ultra_store_layer(): BenchResult {
    let result: BenchResult
    result.name = "ultra_store_layer"
    result.iterations = BENCH_MEDIUM_N
    
    ultra_init()
    
    let data: *void = alloc(1024)
    let i: int64 = 0
    while i < BENCH_WARMUP {
        ultra_store_layer("warmup", data, 1024, ULTRA_TIER_RAM)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let name: *int8 = "layer_"
        name = name + int64_to_string(i)
        ultra_store_layer(name, data, 1024, ULTRA_TIER_RAM)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 2000.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(data)
    ultra_cleanup()
    
    return result
}

fn bench_ultra_retrieve_layer(): BenchResult {
    let result: BenchResult
    result.name = "ultra_retrieve_layer"
    result.iterations = BENCH_MEDIUM_N
    
    ultra_init()
    
    let data: *void = alloc(1024)
    let i: int64 = 0
    while i < BENCH_MEDIUM_N {
        let name: *int8 = "layer_"
        name = name + int64_to_string(i)
        ultra_store_layer(name, data, 1024, ULTRA_TIER_RAM)
        i = i + 1
    }
    
    i = 0
    while i < BENCH_WARMUP {
        ultra_retrieve_layer("layer_0")
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let name: *int8 = "layer_"
        name = name + int64_to_string(i % BENCH_MEDIUM_N)
        ultra_retrieve_layer(name)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 100.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(data)
    ultra_cleanup()
    
    return result
}

fn bench_ultra_tier_promotion(): BenchResult {
    let result: BenchResult
    result.name = "ultra_tier_promotion"
    result.iterations = BENCH_SMALL_N * 20
    
    ultra_init()
    
    let data: *void = alloc(1024)
    let i: int64 = 0
    while i < BENCH_SMALL_N {
        let name: *int8 = "layer_"
        name = name + int64_to_string(i)
        ultra_store_layer(name, data, 1024, ULTRA_TIER_DISK)
        i = i + 1
    }
    
    i = 0
    while i < BENCH_WARMUP {
        ultra_retrieve_layer("layer_0")
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_SMALL_N * 20 {
        let iter_start: int64 = bench_now()
        
        let name: *int8 = "layer_"
        name = name + int64_to_string(i % BENCH_SMALL_N)
        ultra_retrieve_layer(name)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 5000.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(data)
    ultra_cleanup()
    
    return result
}

// ========================================
// SECTION 3: COLLECTIONS BENCHMARKS
// ========================================

fn bench_list_append(): BenchResult {
    let result: BenchResult
    result.name = "list_append"
    result.iterations = BENCH_LARGE_N
    
    let list: *List = list_new(8)
    let data: *void = alloc(8)
    let i: int64 = 0
    while i < BENCH_WARMUP {
        list_append(list, data)
        i = i + 1
    }
    list_clear(list)
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_LARGE_N {
        let iter_start: int64 = bench_now()
        
        list_append(list, data)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 50.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    list_free(list)
    free(data)
    
    return result
}

fn bench_list_get(): BenchResult {
    let result: BenchResult
    result.name = "list_get"
    result.iterations = BENCH_LARGE_N
    
    let list: *List = list_with_capacity(BENCH_LARGE_N, 8)
    let data: *void = alloc(8)
    let i: int64 = 0
    while i < BENCH_LARGE_N {
        list_append(list, data)
        i = i + 1
    }
    
    i = 0
    while i < BENCH_WARMUP {
        list_get(list, 0)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_LARGE_N {
        let iter_start: int64 = bench_now()
        
        list_get(list, i % BENCH_LARGE_N)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 30.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    list_free(list)
    free(data)
    
    return result
}

fn bench_dict_put(): BenchResult {
    let result: BenchResult
    result.name = "dict_put"
    result.iterations = BENCH_MEDIUM_N
    
    let dict: *Dict = dict_new()
    let key: *void = alloc(8)
    let value: *void = alloc(8)
    let i: int64 = 0
    while i < BENCH_WARMUP {
        dict_put(dict, key, value)
        i = i + 1
    }
    dict_clear(dict)
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let k: *void = (key as int64 + i) as *void
        dict_put(dict, k, value)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 70.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    dict_free(dict)
    free(key)
    free(value)
    
    return result
}

fn bench_dict_get(): BenchResult {
    let result: BenchResult
    result.name = "dict_get"
    result.iterations = BENCH_MEDIUM_N
    
    let dict: *Dict = dict_new()
    let key: *void = alloc(8)
    let value: *void = alloc(8)
    let i: int64 = 0
    while i < BENCH_MEDIUM_N {
        let k: *void = (key as int64 + i) as *void
        dict_put(dict, k, value)
        i = i + 1
    }
    
    i = 0
    while i < BENCH_WARMUP {
        dict_get(dict, key)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let k: *void = (key as int64 + i) as *void
        dict_get(dict, k)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 40.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    dict_free(dict)
    free(key)
    free(value)
    
    return result
}

fn bench_set_add(): BenchResult {
    let result: BenchResult
    result.name = "set_add"
    result.iterations = BENCH_MEDIUM_N
    
    let set: *Set = set_new()
    let value: *void = alloc(8)
    let i: int64 = 0
    while i < BENCH_WARMUP {
        set_add(set, value)
        i = i + 1
    }
    set_clear(set)
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let v: *void = (value as int64 + i) as *void
        set_add(set, v)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 60.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    set_free(set)
    free(value)
    
    return result
}

fn bench_set_contains(): BenchResult {
    let result: BenchResult
    result.name = "set_contains"
    result.iterations = BENCH_MEDIUM_N
    
    let set: *Set = set_new()
    let value: *void = alloc(8)
    let i: int64 = 0
    while i < BENCH_MEDIUM_N {
        let v: *void = (value as int64 + i) as *void
        set_add(set, v)
        i = i + 1
    }
    
    i = 0
    while i < BENCH_WARMUP {
        set_contains(set, value)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let v: *void = (value as int64 + i) as *void
        set_contains(set, v)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 35.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    set_free(set)
    free(value)
    
    return result
}

// ========================================
// SECTION 4: POINTER BENCHMARKS
// ========================================

fn bench_pointer_deref(): BenchResult {
    let result: BenchResult
    result.name = "pointer_deref"
    result.iterations = BENCH_LARGE_N
    
    let value: int64 = 42
    let ptr: *int64 = &value
    
    let i: int64 = 0
    let sum: int64 = 0
    while i < BENCH_WARMUP {
        sum = sum + *ptr
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    sum = 0
    while i < BENCH_LARGE_N {
        let iter_start: int64 = bench_now()
        
        sum = sum + *ptr
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 500.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    return result
}

fn bench_pointer_arithmetic(): BenchResult {
    let result: BenchResult
    result.name = "pointer_arithmetic"
    result.iterations = BENCH_LARGE_N
    
    let arr: *int64 = alloc(BENCH_LARGE_N * 8) as *int64
    let i: int64 = 0
    while i < BENCH_LARGE_N {
        arr[i] = i
        i = i + 1
    }
    
    let ptr: *int64 = arr
    i = 0
    let sum: int64 = 0
    while i < BENCH_WARMUP {
        sum = sum + *(ptr + i)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    sum = 0
    while i < BENCH_LARGE_N {
        let iter_start: int64 = bench_now()
        
        sum = sum + *(ptr + i)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 30.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(arr as *void)
    
    return result
}

fn bench_address_of(): BenchResult {
    let result: BenchResult
    result.name = "address_of"
    result.iterations = BENCH_LARGE_N
    
    let values: *int64 = alloc(100 * 8) as *int64
    let i: int64 = 0
    while i < 100 {
        values[i] = i
        i = i + 1
    }
    
    let ptrs: *int64 = alloc(100 * 8) as *int64
    i = 0
    while i < BENCH_WARMUP {
        ptrs[i % 100] = &values[i % 100] as int64
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_LARGE_N {
        let iter_start: int64 = bench_now()
        
        ptrs[i % 100] = &values[i % 100] as int64
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 50.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(values as *void)
    free(ptrs as *void)
    
    return result
}

// ========================================
// SECTION 5: STRUCT BENCHMARKS
// ========================================

type BenchPoint = struct {
    x: float64,
    y: float64,
    z: float64
}

fn bench_struct_create(): BenchResult {
    let result: BenchResult
    result.name = "struct_create"
    result.iterations = BENCH_MEDIUM_N
    
    let i: int64 = 0
    while i < BENCH_WARMUP {
        let p: BenchPoint
        p.x = 1.0
        p.y = 2.0
        p.z = 3.0
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < BENCH_MEDIUM_N {
        let iter_start: int64 = bench_now()
        
        let p: BenchPoint
        p.x = i as float64
        p.y = (i + 1) as float64
        p.z = (i + 2) as float64
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 150.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    return result
}

fn bench_struct_access(): BenchResult {
    let result: BenchResult
    result.name = "struct_access"
    result.iterations = BENCH_LARGE_N
    
    let p: BenchPoint
    p.x = 1.0
    p.y = 2.0
    p.z = 3.0
    
    let i: int64 = 0
    let sum: float64 = 0.0
    while i < BENCH_WARMUP {
        sum = sum + p.x + p.y + p.z
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    sum = 0.0
    while i < BENCH_LARGE_N {
        let iter_start: int64 = bench_now()
        
        sum = sum + p.x + p.y + p.z
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 20.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    return result
}

// ========================================
// SECTION 6: RECURSION BENCHMARKS
// ========================================

fn bench_fib(n: int64): int64 {
    if n <= 1 { return n }
    return bench_fib(n - 1) + bench_fib(n - 2)
}

fn bench_fib_memo(n: int64, memo: *int64): int64 {
    if n <= 1 { return n }
    if memo[n] != -1 { return memo[n] }
    memo[n] = bench_fib_memo(n - 1, memo) + bench_fib_memo(n - 2, memo)
    return memo[n]
}

fn bench_recursion_fib(): BenchResult {
    let result: BenchResult
    result.name = "recursion_fib"
    result.iterations = 1
    
    let i: int64 = 0
    while i < 3 {
        bench_fib(20)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    let fib_result: int64 = bench_fib(35)
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 2500000000.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    return result
}

fn bench_recursion_fib_memo(): BenchResult {
    let result: BenchResult
    result.name = "recursion_fib_memo"
    result.iterations = 1000
    
    let memo: *int64 = alloc(1001 * 8) as *int64
    
    let i: int64 = 0
    while i < BENCH_WARMUP {
        let j: int64 = 0
        while j <= 1000 {
            memo[j] = -1
            j = j + 1
        }
        bench_fib_memo(100, memo)
        i = i + 1
    }
    
    let start: int64 = bench_now()
    result.min_ns = 999999999999
    result.max_ns = 0
    
    i = 0
    while i < result.iterations {
        let iter_start: int64 = bench_now()
        
        let j: int64 = 0
        while j <= 1000 {
            memo[j] = -1
            j = j + 1
        }
        bench_fib_memo(100, memo)
        
        let iter_ns: int64 = bench_elapsed_ns(iter_start)
        if iter_ns < result.min_ns { result.min_ns = iter_ns }
        if iter_ns > result.max_ns { result.max_ns = iter_ns }
        
        i = i + 1
    }
    
    result.total_ns = bench_elapsed_ns(start)
    result.avg_ns = result.total_ns as float64 / result.iterations as float64
    result.ops_per_sec = 1000000000.0 / result.avg_ns
    result.python_equiv_ns = 500.0
    result.speedup = result.python_equiv_ns / result.avg_ns
    
    free(memo as *void)
    return result
}
