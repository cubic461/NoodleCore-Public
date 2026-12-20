// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// future.nc - Future values for Noodle Language
// Ported 3 dec 2026 van class/namespace-dialect naar idiomatisch NC.
// Model: eager future -- computation runs at creation, combinators
// operate on the completed value (poll/await degenerate to state checks).

module future;

pub enum Poll {
    Pending = 0,
    Ready = 1,
}

pub enum FutureState {
    Pending = 0,
    Ready = 1,
    Error = 2,
}

pub struct Future {
    pub state: FutureState;
    pub value: any;
    pub error: string;
}

/// Create an incomplete future.
pub fn new() -> Future {
    let f = Future {
        state: FutureState::Pending,
        value: null,
        error: ""
    };
    return f;
}

/// Create a future that is immediately ready with `value`.
pub fn ready(value: any) -> Future {
    let f = Future {
        state: FutureState::Ready,
        value: value,
        error: ""
    };
    return f;
}

/// Create a future in the error state.
pub fn error(err: string) -> Future {
    let f = Future {
        state: FutureState::Error,
        value: null,
        error: err
    };
    return f;
}

/// Create a future from a computation that runs immediately.
pub fn from_closure(f: fn() -> any) -> Future {
    return ready(f());
}

/// Alias kept from the async dialect.
pub fn from_async(f: fn() -> any) -> Future {
    return from_closure(f);
}

/// Poll the future: Ready when complete.
pub fn poll(f: Future) -> Poll {
    if f.state == FutureState::Ready {
        return Poll::Ready;
    }
    if f.state == FutureState::Error {
        return Poll::Ready;
    }
    return Poll::Pending;
}

/// Block until the future completes (eager model: returns immediately once Ready).
pub fn await_future(f: Future) -> any {
    while poll(f) == Poll::Pending {
        __builtin_sleep_ms(1);
    }
    return f.value;
}

/// Whether the future completed (value or error).
pub fn is_complete(f: Future) -> bool {
    return poll(f) == Poll::Ready;
}

/// Whether the future is still pending.
pub fn is_pending(f: Future) -> bool {
    return poll(f) == Poll::Pending;
}

/// Try to get the value; null while pending or on error.
pub fn try_get(f: Future) -> any {
    if is_complete(f) {
        return f.value;
    }
    return null;
}

/// Get the value or a fallback when pending/errored.
pub fn get_or(f: Future, fallback: any) -> any {
    let v = try_get(f);
    if v == null {
        return fallback;
    }
    return v;
}

/// Map a function over the future's value.
pub fn map(f: Future, g: fn(any) -> any) -> Future {
    if is_complete(f) {
        return ready(g(f.value));
    }
    return f;
}

/// Chain a future-returning function onto this future.
pub fn and_then(f: Future, g: fn(any) -> Future) -> Future {
    if is_complete(f) {
        return g(f.value);
    }
    return f;
}

/// Run `g` when the future errored, producing an alternative future.
pub fn or_else(f: Future, g: fn(string) -> Future) -> Future {
    if f.state == FutureState::Error {
        return g(f.error);
    }
    return f;
}

/// Fall back to a value when the future is pending or errored.
pub fn or_value(f: Future, fallback: any) -> Future {
    if is_complete(f) {
        return f;
    }
    return ready(fallback);
}

/// Inspect the value without changing the future.
pub fn inspect(f: Future, g: fn(any) -> void) -> Future {
    if is_complete(f) {
        g(f.value);
    }
    return f;
}

/// Combine two futures into one that completes when both complete.
pub fn join(f1: Future, f2: Future) -> Future {
    while is_pending(f1) || is_pending(f2) {
        __builtin_sleep_ms(1);
    }
    let values: list<any> = [];
    values.push(f1.value);
    values.push(f2.value);
    return ready(values);
}

/// Complete with the first future that finishes.
pub fn select(f1: Future, f2: Future) -> Future {
    while is_pending(f1) && is_pending(f2) {
        __builtin_sleep_ms(1);
    }
    if is_complete(f1) {
        return f1;
    }
    return f2;
}
