// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// parallel.nc - Parallel execution for NoodleCore
// Ported from parallel.py 2026-03-11
// NOO-3455: de vorige versie was Go/Python-dialect (thread.spawn(fn() {..}),
// channel.new(), closures met capture, `list`/`any`/`function`, slices,
// try/catch) en had nul definities in de NC-stdlib en nul gebruikers. Nu
// herschreven op het NC-typecontract: taken zijn getypte functiewaarden
// (fn(int64) -> int64, fn() -> int64), data is een alloc-array met expliciete
// lengte (NOO-1468: len(alloc) is geen runtime-eigenschap).
//
// UITVOERINGS-CONTRACT (eerlijk): map werkt chunk-gewijs in chunk-volgorde,
// reduce is een boomreductie. Dat is de paralleliseerbare structuur; echt
// naast elkaar draaien vergt een werkend thread_spawn/join-paar. thread.nc
// voert een taak thans synchroon uit en thread_join(&t) op een boxed Thread
// hangt (poort 4, NOO-3455), dus deze module roept thread.nc niet aan. Het
// resultaat is daardoor deterministisch: zelfde volgorde als de input.
// taken zonder argument: een fn() -> int64 als int64-waarde (`taak as int64`).
// GEBRUIK: een struct-resultaat ANNOTEREN (`let e: IntList = filter(..)`).
// Ongeannoteerd (`let e = filter(..)`) zet de compiler bij `e.data[i]` de
// array-header-shift op het veld-adres i.p.v. op de index -> leest buiten de
// struct (pre-existent compiler-defect, repro nf_probe.nc, NOO-3455
// slot-lijst).

// Maximaal aantal chunks/threads waarop deze module chunkt.
fn par_max_workers() -> int64 {
    return 16
}

fn par_workers(max_workers: int64) -> int64 {
    if max_workers < 1 {
        return 1
    }
    if max_workers > par_max_workers() {
        return par_max_workers()
    }
    return max_workers
}

// Chunk-grootte voor count items over max_workers chunks (naar boven afgerond,
// minimaal 1 zodat een lege input geen oneindige lus geeft).
pub fn chunk_size(count: int64, max_workers: int64) -> int64 {
    let w: int64 = par_workers(max_workers)
    let size: int64 = (count + w - 1) / w
    if size < 1 {
        return 1
    }
    return size
}

// func over alle items: out[i] = func(items[i]).
pub fn map(func: fn(int64) -> int64, items: [int64], count: int64, max_workers: int64 = 4) -> [int64] {
    let out: [int64] = alloc(count)
    let size: int64 = chunk_size(count, max_workers)
    let start: int64 = 0
    while start < count {
        let end: int64 = start + size
        if end > count {
            end = count
        }
        let i: int64 = start
        while i < end {
            out[i] = func(items[i])
            i = i + 1
        }
        start = end
    }
    return out
}

// func met index: out[i] = func(i, items[i]).
pub fn map_with_index(func: fn(int64, int64) -> int64, items: [int64], count: int64, max_workers: int64 = 4) -> [int64] {
    let out: [int64] = alloc(count)
    let size: int64 = chunk_size(count, max_workers)
    let start: int64 = 0
    while start < count {
        let end: int64 = start + size
        if end > count {
            end = count
        }
        let i: int64 = start
        while i < end {
            out[i] = func(i, items[i])
            i = i + 1
        }
        start = end
    }
    return out
}

// Houdt de items waarvoor predicate waar is; count = aantal behouden items
// (de rest van data is ongeschreven).
pub struct IntList {
    data: [int64]
    count: int64
}

pub fn filter(predicate: fn(int64) -> bool, items: [int64], count: int64, max_workers: int64 = 4) -> IntList {
    let out: [int64] = alloc(count)
    let kept: int64 = 0
    let i: int64 = 0
    while i < count {
        if predicate(items[i]) {
            out[kept] = items[i]
            kept = kept + 1
        }
        i = i + 1
    }
    let result = IntList { data: out, count: kept }
    return result
}

// Deelboom-reductie over [lo, hi): 0 items -> initial, 1 item -> func(initial, item),
// anders func(linkerhelft, rechterhelft). Zelfde semantiek als reduce() hieronder.
fn par_reduce_range(func: fn(int64, int64) -> int64, items: [int64], lo: int64, hi: int64, initial: int64) -> int64 {
    if hi - lo == 0 {
        return initial
    }
    if hi - lo == 1 {
        return func(initial, items[lo])
    }
    let mid: int64 = lo + (hi - lo) / 2
    let left: int64 = par_reduce_range(func, items, lo, mid, initial)
    let right: int64 = par_reduce_range(func, items, mid, hi, initial)
    return func(left, right)
}

// Boomreductie: lege input -> initial, 1 item -> func(initial, item),
// anders func(reduce(linkerhelft), reduce(rechterhelft)).
pub fn reduce(func: fn(int64, int64) -> int64, items: [int64], count: int64, initial: int64, max_workers: int64 = 4) -> int64 {
    return par_reduce_range(func, items, 0, count, initial)
}

// Alle taken (fn() -> int64, als int64-waarde) uitvoeren; out[i] = taak_i().
pub fn run_all(tasks: [int64], count: int64) -> [int64] {
    let out: [int64] = alloc(count)
    let i: int64 = 0
    while i < count {
        let task: fn() -> int64 = tasks[i]
        out[i] = task()
        i = i + 1
    }
    return out
}

// race: het resultaat van de eerst afgeronde taak. Zonder echte threads is
// de volgorde deterministisch: dat is taak 0.
pub fn race(tasks: [int64], count: int64) -> int64 {
    if count < 1 {
        return 0
    }
    let task: fn() -> int64 = tasks[0]
    return task()
}

// any: eerste taak die slaagt. Een NC-taak heeft geen exceptie (try/catch
// bestaat niet in deze module), dus elke taak slaagt: zelfde contract als race.
pub fn any(tasks: [int64], count: int64) -> int64 {
    return race(tasks, count)
}

// all: alle taken moeten slagen; geeft alle resultaten.
pub fn all(tasks: [int64], count: int64) -> [int64] {
    return run_all(tasks, count)
}

// Batch-gewijs verwerken: func over alle items; de batch-grens verandert het
// resultaat niet (out[i] = func(items[i])), alleen de volgorde van aanroepen.
pub fn batch(items: [int64], count: int64, batch_size: int64, func: fn(int64) -> int64, max_workers: int64 = 4) -> [int64] {
    let out: [int64] = alloc(count)
    let size: int64 = batch_size
    if size < 1 {
        size = 1
    }
    let start: int64 = 0
    while start < count {
        let end: int64 = start + size
        if end > count {
            end = count
        }
        let i: int64 = start
        while i < end {
            out[i] = func(items[i])
            i = i + 1
        }
        start = end
    }
    return out
}

// func over [start, end): out[i - start] = func(i).
pub fn for_range(start: int64, end: int64, func: fn(int64) -> int64, max_workers: int64 = 4) -> [int64] {
    let count: int64 = end - start
    if count < 0 {
        count = 0
    }
    let items: [int64] = alloc(count)
    let i: int64 = 0
    while i < count {
        items[i] = start + i
        i = i + 1
    }
    return map(func, items, count, max_workers)
}

// Chunk-grenzen voor count items over num_chunks chunks. bounds is een door de
// aanroeper gealloceerde array van 2 * num_chunks slots; chunk k = items
// [bounds[2k], bounds[2k+1]). Geeft het aantal chunks (0 bij een lege input).
pub fn chunk_bounds(count: int64, num_chunks: int64, bounds: [int64]) -> int64 {
    let w: int64 = par_workers(num_chunks)
    let size: int64 = chunk_size(count, w)
    let start: int64 = 0
    let k: int64 = 0
    while start < count {
        let end: int64 = start + size
        if end > count {
            end = count
        }
        bounds[2 * k] = start
        bounds[2 * k + 1] = end
        k = k + 1
        start = end
    }
    return k
}

// Resultaat-bundel (API-vorm van de originele ParallelResult): results bevat
// count waarden; errors = aantal mislukte taken (een NC-taak faalt niet met
// een exceptie, dus 0); duration_ms = 0 (deze module meet geen tijd).
pub struct ParallelResult {
    results: [int64]
    count: int64
    errors: int64
    duration_ms: int64
}

pub fn parallel_result(results: [int64], count: int64) -> ParallelResult {
    let r = ParallelResult { results: results, count: count, errors: 0, duration_ms: 0 }
    return r
}

// Zelftest: retourneert 8 bij slagen; print per gestrande assert.
fn par_check(ok: bool, message: string) -> int64 {
    if !ok {
        print(message)
        return 1
    }
    return 0
}

fn par_double(x: int64) -> int64 {
    return x * 2
}

fn par_is_even(x: int64) -> bool {
    return x % 2 == 0
}

fn par_add(a: int64, b: int64) -> int64 {
    return a + b
}

fn par_seven() -> int64 {
    return 7
}

fn par_nine() -> int64 {
    return 9
}

pub fn test() -> int64 {
    let nums: [int64] = alloc(10)
    let i: int64 = 0
    while i < 10 {
        nums[i] = i + 1
        i = i + 1
    }
    let failed: int64 = 0
    let doubled: [int64] = map(par_double, nums, 10, 2)
    failed = failed + par_check(doubled[0] == 2, "parallel.map first failed")
    failed = failed + par_check(doubled[9] == 20, "parallel.map last failed")
    let indexed: [int64] = map_with_index(par_add, nums, 10, 2)
    failed = failed + par_check(indexed[4] == 9, "parallel.map_with_index failed")
    let evens: IntList = filter(par_is_even, nums, 10, 2)
    failed = failed + par_check(evens.count == 5, "parallel.filter failed")
    failed = failed + par_check(evens.data[4] == 10, "parallel.filter last failed")
    let total: int64 = reduce(par_add, nums, 10, 0, 2)
    failed = failed + par_check(total == 55, "parallel.reduce failed")
    let tasks: [int64] = alloc(2)
    tasks[0] = par_seven as int64
    tasks[1] = par_nine as int64
    let done: [int64] = run_all(tasks, 2)
    failed = failed + par_check(done[0] == 7 && done[1] == 9, "parallel.run_all failed")
    failed = failed + par_check(race(tasks, 2) == 7, "parallel.race failed")
    let bounds: [int64] = alloc(16)
    let nchunks: int64 = chunk_bounds(10, 3, bounds)
    // (10 + 3 - 1) / 3 = 4 per chunk -> [0,4) [4,8) [8,10) = 3 chunks.
    // De originele Python-test beweerde 4; dat klopt niet met de eigen chunkgrootte.
    failed = failed + par_check(nchunks == 3, "parallel.chunk count failed")
    failed = failed + par_check(bounds[0] == 0 && bounds[1] == 4, "parallel.chunk first failed")
    failed = failed + par_check(bounds[4] == 8 && bounds[5] == 10, "parallel.chunk last failed")
    let range_out: [int64] = for_range(3, 6, par_double, 2)
    failed = failed + par_check(range_out[0] == 6 && range_out[2] == 10, "parallel.for_range failed")
    if failed == 0 {
        print("[OK] parallel.nc tests passed")
        return 8
    }
    print("parallel.nc tests failed")
    return 1
}
