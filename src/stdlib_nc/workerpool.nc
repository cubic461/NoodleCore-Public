// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// workerpool.nc - Worker pool for NoodleCore
// Ported from workerpool.py 2026-03-11
// NOO-3455: de vorige versie was Go/Python-dialect (channel.new(), thread.spawn
// met een closure die pool en i capturet, try/catch, dict-resultaten) met nul
// definities in de NC-stdlib en nul gebruikers. Nu herschreven op het
// NC-typecontract, zelfde opzet als collections.nc: de pool is een pointer-
// handle (*WorkerPool) op de GC-heap; taken zijn fn(int64) -> int64 met n
// argument; resultaten zijn int64 in taakvolgorde.
//
// UITVOERINGS-CONTRACT (eerlijk): de pool is een taakwachtrij met een
// worker-aantal en round-robin-toewijzing (taak -> volgnummer % num_workers).
// run_pending voert de wachtende taken uit op prioriteit (lager eerst) en
// daarna volgnummer. Echt naast elkaar draaien vergt een werkend
// thread_spawn/join-paar in NC runtime; thread.nc voert een taak thans
// synchroon uit en thread_join(&t) hangt (poort 4, NOO-3455), dus deze module
// roept thread.nc niet aan. Zonder echte threads is de toewijzing alleen
// administratie; die is wel wat een pool met workers nodig heeft.

use "gc.nc"

pub struct WorkerPool {
    num_workers: int64
    capacity: int64
    submitted: int64
    completed: int64
    active: bool
    next_id: int64
    tasks: [int64]      // fn(int64) -> int64 als int64-waarde
    args: [int64]       // argument per taak
    priorities: [int64]
    ids: [int64]        // taak-id in volgorde van indiening
    workers: [int64]    // toegewezen worker-id per taak
    results: [int64]    // resultaat per taak
    done: [int64]       // 1 zodra het resultaat beschikbaar is
}

fn wp_size() -> int64 {
    return 104  // 13 velden * 8 bytes
}

fn wp_capacity(num_workers: int64) -> int64 {
    let cap: int64 = num_workers * 10
    if cap < 10 {
        cap = 10
    }
    return cap
}

// Nieuwe pool: wachtrij voor num_workers * 10 taken (minimaal 10), nog niet actief.
pub fn new(num_workers: int64) -> *WorkerPool {
    let n: int64 = num_workers
    if n < 1 {
        n = 1
    }
    let gc_obj: *GCObject = gc_alloc(wp_size(), null, false)
    if gc_obj == null {
        return null
    }
    let pool: *WorkerPool = gc_obj.data as *WorkerPool
    let cap: int64 = wp_capacity(n)
    pool.num_workers = n
    pool.capacity = cap
    pool.submitted = 0
    pool.completed = 0
    pool.active = false
    pool.next_id = 1
    pool.tasks = alloc(cap)
    pool.args = alloc(cap)
    pool.priorities = alloc(cap)
    pool.ids = alloc(cap)
    pool.workers = alloc(cap)
    pool.results = alloc(cap)
    pool.done = alloc(cap)
    let i: int64 = 0
    while i < cap {
        pool.done[i] = 0
        i = i + 1
    }
    return pool
}

// Pool actief maken: vanaf nu voert submit een taak meteen uit.
pub fn start(pool: *WorkerPool) -> bool {
    if pool == null {
        return false
    }
    pool.active = true
    return true
}

// Taak in de wachtrij; geeft het taak-id (0 = wachtrij vol of pool null).
// Prioriteit: lager eerst. Is de pool actief, dan wordt de taak meteen
// uitgevoerd (run_pending) zodat een actieve pool niet stil blijft staan.
pub fn submit(pool: *WorkerPool, task: fn(int64) -> int64, arg: int64, priority: int64 = 0) -> int64 {
    if pool == null {
        return 0
    }
    if pool.submitted >= pool.capacity {
        return 0
    }
    let slot: int64 = pool.submitted
    pool.tasks[slot] = task as int64
    pool.args[slot] = arg
    pool.priorities[slot] = priority
    pool.workers[slot] = slot % pool.num_workers
    pool.ids[slot] = pool.next_id
    pool.next_id = pool.next_id + 1
    pool.submitted = pool.submitted + 1
    let id: int64 = pool.ids[slot]
    if pool.active {
        run_pending(pool)
    }
    return id
}

// Index van de wachtende taak met de laagste prioriteit (gelijk: laagste
// volgnummer). Geeft -1 als er niets wacht.
fn wp_next_pending(pool: *WorkerPool) -> int64 {
    let best: int64 = -1
    let i: int64 = 0
    while i < pool.submitted {
        if pool.done[i] == 0 {
            if best == -1 || pool.priorities[i] < pool.priorities[best] {
                best = i
            }
        }
        i = i + 1
    }
    return best
}

// Alle wachtende taken uitvoeren (prioriteit, daarna volgnummer). Geeft het
// aantal uitgevoerde taken. Een NC-taak heeft geen exceptie, dus er is geen
// error-status: een taak is of wachtend of gereed met een int64-resultaat.
pub fn run_pending(pool: *WorkerPool) -> int64 {
    if pool == null {
        return 0
    }
    let ran: int64 = 0
    let idx: int64 = wp_next_pending(pool)
    while idx != -1 {
        let task: fn(int64) -> int64 = pool.tasks[idx]
        pool.results[idx] = task(pool.args[idx])
        pool.done[idx] = 1
        pool.completed = pool.completed + 1
        ran = ran + 1
        idx = wp_next_pending(pool)
    }
    return ran
}

// Ophalen op taak-id: de wachtrij wordt leeggedraaid en daarna de waarde
// gegeven; een onbekend taak-id geeft 0.
pub fn get_result(pool: *WorkerPool, task_id: int64) -> int64 {
    if pool == null {
        return 0
    }
    run_pending(pool)
    let i: int64 = 0
    while i < pool.submitted {
        if pool.ids[i] == task_id {
            return pool.results[i]
        }
        i = i + 1
    }
    return 0
}

// Zelfde contract als get_result (er wordt niet op een andere thread gewacht,
// dus een time-out heeft geen bereik); 0 bij een onbekend taak-id.
pub fn get_result_timeout(pool: *WorkerPool, task_id: int64, timeout_ms: int64) -> int64 {
    return get_result(pool, task_id)
}

// Alle resultaten, in volgorde van indiening, in out[0..aantal]. Geeft het
// aantal; out moet ruimte voor submitted waarden hebben.
pub fn get_all_results(pool: *WorkerPool, out: [int64]) -> int64 {
    if pool == null {
        return 0
    }
    run_pending(pool)
    let i: int64 = 0
    while i < pool.submitted {
        out[i] = pool.results[i]
        i = i + 1
    }
    return pool.submitted
}

// func over alle items via de pool; resultaat in item-volgorde.
pub fn map(pool: *WorkerPool, func: fn(int64) -> int64, items: [int64], count: int64) -> [int64] {
    let out: [int64] = alloc(count)
    let i: int64 = 0
    while i < count {
        submit(pool, func, items[i], 0)
        i = i + 1
    }
    run_pending(pool)
    let n: int64 = get_all_results(pool, out)
    return out
}

// Pool stoppen: active = false. Wachtende taken blijven in de wachtrij staan
// (run_pending voert ze alsnog uit).
pub fn stop(pool: *WorkerPool) -> bool {
    if pool == null {
        return false
    }
    pool.active = false
    return true
}

// Status: out[0] = num_workers, out[1] = submitted, out[2] = completed,
// out[3] = wachtend, out[4] = 1 als actief, out[5] = capacity. Geeft 6.
pub fn status(pool: *WorkerPool, out: [int64]) -> int64 {
    if pool == null {
        return 0
    }
    out[0] = pool.num_workers
    out[1] = pool.submitted
    out[2] = pool.completed
    out[3] = pool.submitted - pool.completed
    out[4] = 0
    if pool.active {
        out[4] = 1
    }
    out[5] = pool.capacity
    return 6
}

// Worker-aantal wijzigen (nieuwe taken wijzen round-robin vanaf het nieuwe
// aantal toe; capacity groeit niet: daarvoor new(n)).
pub fn resize(pool: *WorkerPool, new_size: int64) -> bool {
    if pool == null || new_size < 1 {
        return false
    }
    pool.num_workers = new_size
    return true
}

// Default-pool (nog niet actief tot init_default/start).
let wp_default: *WorkerPool = null

pub fn init_default(num_workers: int64 = 4) -> int64 {
    wp_default = new(num_workers)
    if wp_default == null {
        return 0
    }
    start(wp_default)
    return num_workers
}

pub fn submit_default(task: fn(int64) -> int64, arg: int64) -> int64 {
    if wp_default == null {
        init_default(4)
    }
    return submit(wp_default, task, arg, 0)
}

pub fn get_default_result(task_id: int64) -> int64 {
    return get_result(wp_default, task_id)
}

pub fn shutdown_default() -> int64 {
    if wp_default == null {
        return 0
    }
    stop(wp_default)
    wp_default = null
    return 1
}

fn wp_double(x: int64) -> int64 {
    return x * 2
}

fn wp_add_100(x: int64) -> int64 {
    return x + 100
}

fn wp_check(ok: bool, message: string) -> int64 {
    if !ok {
        print(message)
        return 1
    }
    return 0
}

pub fn test() -> int64 {
    gc_init(null)
    let failed: int64 = 0
    let pool: *WorkerPool = new(2)
    failed = failed + wp_check(pool != null, "workerpool.new failed")
    failed = failed + wp_check(pool.capacity == 20, "workerpool capacity failed")
    failed = failed + wp_check(!pool.active, "workerpool.new active failed")
    let id1: int64 = submit(pool, wp_double, 5, 0)
    let id2: int64 = submit(pool, wp_add_100, 7, 0)
    failed = failed + wp_check(id1 == 1 && id2 == 2, "workerpool.submit ids failed")
    failed = failed + wp_check(pool.completed == 0, "workerpool inactive pool ran tasks")
    let ran: int64 = run_pending(pool)
    failed = failed + wp_check(ran == 2, "workerpool.run_pending failed")
    failed = failed + wp_check(get_result(pool, id1) == 10, "workerpool.get_result failed")
    failed = failed + wp_check(get_result(pool, id2) == 107, "workerpool.get_result second failed")
    failed = failed + wp_check(get_result(pool, 99) == 0, "workerpool unknown id failed")
    // prioriteit: lager eerst, dus de taak met prio 0 voor de taak met prio 5 uitgevoerd;
    // get_all_results geeft toch de indieningsvolgorde
    let pool2: *WorkerPool = new(1)
    submit(pool2, wp_double, 1, 5)
    submit(pool2, wp_add_100, 1, 0)
    let out: [int64] = alloc(2)
    let n: int64 = get_all_results(pool2, out)
    failed = failed + wp_check(n == 2 && out[0] == 2 && out[1] == 101, "workerpool order failed")
    // actieve pool voert meteen uit
    let pool3: *WorkerPool = new(2)
    start(pool3)
    let id5: int64 = submit(pool3, wp_double, 21, 0)
    failed = failed + wp_check(pool3.completed == 1 && get_result(pool3, id5) == 42, "workerpool active pool failed")
    failed = failed + wp_check(get_result_timeout(pool3, id5, 5000) == 42, "workerpool timeout variant failed")
    let st: [int64] = alloc(6)
    status(pool3, st)
    failed = failed + wp_check(st[0] == 2 && st[1] == 1 && st[2] == 1 && st[3] == 0 && st[4] == 1, "workerpool.status failed")
    stop(pool3)
    failed = failed + wp_check(!pool3.active, "workerpool.stop failed")
    // map in item-volgorde
    let pool4: *WorkerPool = new(2)
    let items: [int64] = alloc(3)
    items[0] = 1
    items[1] = 2
    items[2] = 3
    let mapped: [int64] = map(pool4, wp_double, items, 3)
    failed = failed + wp_check(mapped[0] == 2 && mapped[1] == 4 && mapped[2] == 6, "workerpool.map failed")
    // default-pool
    failed = failed + wp_check(init_default(2) == 2, "workerpool.init_default failed")
    let id7: int64 = submit_default(wp_double, 4)
    failed = failed + wp_check(get_default_result(id7) == 8, "workerpool default result failed")
    failed = failed + wp_check(shutdown_default() == 1, "workerpool.shutdown_default failed")
    if failed == 0 {
        print("[OK] workerpool.nc tests passed")
        return 8
    }
    print("workerpool.nc tests failed")
    return 1
}
