// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// internal-ref microbenchmarks — taal-overhead meting (NC vs handgeschreven C)
// Elk scenario: zelfde workload in NC en in C, zelfde -O3 -march=native vlaggen.

// 1. ALLOC: 100k allocs van 8 elementen (calloc path)
fn bench_alloc() -> i64 {
    let i = 0
    let checksum = 0
    while i < 100000 {
        let a = alloc(8)
        checksum = checksum + a[0]
        i = i + 1
    }
    return checksum
}

// 2. ARRAY RW: dichte writes+reads op 1M array
fn bench_array() -> i64 {
    let a = alloc(1000000)
    let i = 0
    while i < 1000000 {
        a[i] = i * 3 + 7
        i = i + 1
    }
    let s = 0
    i = 0
    while i < 1000000 {
        s = s + a[i]
        i = i + 1
    }
    return s
}

// 3. FN CALL: 100M calls naar een kleine pure functie (call overhead)
fn add2(x: i64, y: i64) -> i64 {
    return x + y
}

fn bench_fncall() -> i64 {
    let s = 0
    let i = 0
    while i < 100000000 {
        s = add2(s, i)
        i = i + 1
    }
    return s
}

// 4. STRING: 100k kleine concat-operaties (append-pad van string-builder)
fn bench_string() -> i64 {
    let s = "x"
    let i = 0
    while i < 100000 {
        s = nc_strcat(s, "y")
        i = i + 1
    }
    return length(s)
}

// 5. GC-VRIJHEID: geen GC in NC — bewijs dat langlopende allocs zonder
// collector-druk draaien: 10M kleine allocs, pointer blijft geldig.
fn bench_nogc() -> i64 {
    let keep = alloc(1)
    keep[0] = 42
    let i = 0
    let s = 0
    while i < 10000000 {
        let t = alloc(4)
        t[0] = i
        s = s + t[0]
        i = i + 1
    }
    return s + keep[0]
}

// Dispatcher: 1 argument kiest scenario (zoals originele suite: print resultaat)
// internal-ref: main(argc) conflictte met de codegen-entrada _noodle_main(void);
// nu de standaard-entrada + nc_argc() (pariteit mysql2ndb/lexer).
extern fn nc_argc(): int64

fn _noodle_main() -> int64 {
    let argc: int64 = nc_argc()
    if argc == 1 {
        return bench_alloc()
    }
    if argc == 2 {
        return bench_array()
    }
    if argc == 3 {
        return bench_fncall()
    }
    if argc == 4 {
        return bench_string()
    }
    if argc == 5 {
        return bench_nogc()
    }
    return 0
}
