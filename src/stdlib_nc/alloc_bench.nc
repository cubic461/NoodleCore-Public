// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// alloc_bench3.nc — meer realistiche alloc patronen
use "memory.nc"
use "types.nc"

extern fn noodle_alloc(n: int64) -> *int8
extern fn noodle_free(ptr: int64)

extern fn bench_now() -> int64
extern fn bench_report(label: *int8, start: int64, end: int64) -> void

extern fn set64(ptr: int64, index: int64, value: int64) -> void
extern fn get64(ptr: int64, index: int64) -> int64

pub fn _noodle_main() -> int64 {
    // Test 1: 100000x small alloc+free (NDB row alloc pattern)
    let t0: int64 = bench_now()
    let i: int64 = 0
    let dummy: int64 = 0
    while i < 100000 {
        let p: *int8 = noodle_alloc(32)
        dummy = dummy + (p as int64)
        noodle_free(p as int64)
        i = i + 1
    }
    let t1: int64 = bench_now()
    bench_report("100K x alloc+free 32B", t0, t1)
    
    // Test 2: 1000x large alloc+free 512KB (NDB match buffer)
    let t2: int64 = bench_now()
    let j: int64 = 0
    while j < 1000 {
        let p: *int8 = noodle_alloc(524288)
        noodle_free(p as int64)
        j = j + 1
    }
    let t3: int64 = bench_now()
    bench_report("1K x alloc+free 512KB", t2, t3)
    
    // Test 3: Mixed pattern — many small, occasional large (realistic NDB)
    let t4: int64 = bench_now()
    let k: int64 = 0
    while k < 10000 {
        // 10 small allocs
        let m: int64 = 0
        while m < 10 {
            let p: *int8 = noodle_alloc(40)
            noodle_free(p as int64)
            m = m + 1
        }
        // 1 large alloc (like result buffer)
        if k % 100 == 0 {
            let big: *int8 = noodle_alloc(1048576)
            noodle_free(big as int64)
        }
        k = k + 1
    }
    let t5: int64 = bench_now()
    bench_report("10K mixed (10 small + rare big)", t4, t5)
    
    // Test 4: Alloc many, free all at once (batch pattern)
    let t6: int64 = bench_now()
    let n: int64 = 0
    let ptrs: *int64 = noodle_alloc(80000) as *int64  // 10000 * 8 bytes
    while n < 10000 {
        let p: *int8 = noodle_alloc(24)
        // Store pointer in array using set64
        set64(ptrs as int64, n, p as int64)
        n = n + 1
    }
    // Free all
    let q: int64 = 0
    while q < 10000 {
        let saved: int64 = get64(ptrs as int64, q)
        noodle_free(saved)
        q = q + 1
    }
    noodle_free(ptrs as int64)
    let t7: int64 = bench_now()
    bench_report("10K alloc batch + free batch", t6, t7)
    
    if dummy == 0 { return 98 }
    return 0
}
