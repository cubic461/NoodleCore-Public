// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// semaphore.nc - Semaphore Locking for Noodle Language
// Ported 3 dec 2026 van class/namespace-dialect naar idiomatisch NC:
//   class -> pub struct + vrije pub-functies met handle als eerste parameter.
// Primitieven: __builtin_mutex_* (bewezen in nc_to_c runtime-tabel).

module semaphore;

/// Counting semaphore backed by a mutex + permit counter.
pub struct Semaphore {
    pub permits: int;
    pub max_permits: int;
    pub mutex: i64;
}

/// Create a new semaphore with the given number of permits.
pub fn new(permits: int) -> Semaphore {
    let sem = Semaphore {
        permits: permits,
        max_permits: permits,
        mutex: __builtin_mutex_create()
    };
    return sem;
}

/// Acquire one permit (spin-wait with sleep while none available).
pub fn acquire(sem: Semaphore) -> void {
    let ok = false;
    while !ok {
        __builtin_mutex_lock(sem.mutex);
        if sem.permits > 0 {
            sem.permits = sem.permits - 1;
            ok = true;
        }
        __builtin_mutex_unlock(sem.mutex);
        if !ok {
            __builtin_sleep_ms(1);
        }
    }
}

/// Try to acquire one permit without blocking.
pub fn try_acquire(sem: Semaphore) -> bool {
    let acquired = false;
    __builtin_mutex_lock(sem.mutex);
    if sem.permits > 0 {
        sem.permits = sem.permits - 1;
        acquired = true;
    }
    __builtin_mutex_unlock(sem.mutex);
    return acquired;
}

/// Acquire a specific number of permits.
pub fn acquire_many(sem: Semaphore, count: int) -> void {
    let ok = false;
    while !ok {
        __builtin_mutex_lock(sem.mutex);
        if sem.permits >= count {
            sem.permits = sem.permits - count;
            ok = true;
        }
        __builtin_mutex_unlock(sem.mutex);
        if !ok {
            __builtin_sleep_ms(1);
        }
    }
}

/// Release one permit (capped at max_permits).
pub fn release(sem: Semaphore) -> void {
    __builtin_mutex_lock(sem.mutex);
    if sem.permits < sem.max_permits {
        sem.permits = sem.permits + 1;
    }
    __builtin_mutex_unlock(sem.mutex);
}

/// Release a specific number of permits.
pub fn release_many(sem: Semaphore, count: int) -> void {
    __builtin_mutex_lock(sem.mutex);
    let target = sem.permits + count;
    if target > sem.max_permits {
        target = sem.max_permits;
    }
    sem.permits = target;
    __builtin_mutex_unlock(sem.mutex);
}

/// Current number of available permits.
pub fn available_permits(sem: Semaphore) -> int {
    __builtin_mutex_lock(sem.mutex);
    let p = sem.permits;
    __builtin_mutex_unlock(sem.mutex);
    return p;
}

/// Destroy the underlying mutex.
pub fn destroy(sem: Semaphore) -> void {
    __builtin_mutex_destroy(sem.mutex);
}

// ============================================
// Binary semaphore (mutex-like)
// ============================================

pub struct BinarySemaphore {
    pub taken: bool;
    pub mutex: i64;
}

pub fn binary_new() -> BinarySemaphore {
    let b = BinarySemaphore {
        taken: false,
        mutex: __builtin_mutex_create()
    };
    return b;
}

pub fn binary_acquire(b: BinarySemaphore) -> void {
    let ok = false;
    while !ok {
        __builtin_mutex_lock(b.mutex);
        if !b.taken {
            b.taken = true;
            ok = true;
        }
        __builtin_mutex_unlock(b.mutex);
        if !ok {
            __builtin_sleep_ms(1);
        }
    }
}

pub fn binary_try_acquire(b: BinarySemaphore) -> bool {
    let acquired = false;
    __builtin_mutex_lock(b.mutex);
    if !b.taken {
        b.taken = true;
        acquired = true;
    }
    __builtin_mutex_unlock(b.mutex);
    return acquired;
}

pub fn binary_release(b: BinarySemaphore) -> void {
    __builtin_mutex_lock(b.mutex);
    b.taken = false;
    __builtin_mutex_unlock(b.mutex);
}

pub fn binary_destroy(b: BinarySemaphore) -> void {
    __builtin_mutex_destroy(b.mutex);
}
