// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// channel.nc - Channel Communication for Noodle Language
// Ported 3 dec 2026 van class/namespace-dialect naar idiomatisch NC.
// Model: MPSC message channel -- bounded ring buffer guarded by a mutex,
// Sender/Receiver als lichte structs met gedeelde buffer-indexen.

module channel;

/// Shared ring-buffer state (cap is power-of-two style fixed capacity).
pub struct ChannelInner {
    pub buffer: list<any>;
    pub capacity: int;
    pub head: int;
    pub tail: int;
    pub closed: bool;
    pub mutex: i64;
}

/// Sender half of the channel.
pub struct Sender {
    pub inner: ChannelInner;
}

/// Receiver half of the channel.
pub struct Receiver {
    pub inner: ChannelInner;
}

/// Create a new channel with the given capacity. Returns the sender/receiver pair
/// as two structs sharing the same inner state (NC structs copy -- use together).
pub fn new(capacity: int) -> Sender {
    let inner = ChannelInner {
        buffer: [],
        capacity: capacity,
        head: 0,
        tail: 0,
        closed: false,
        mutex: __builtin_mutex_create()
    };
    let tx = Sender {
        inner: inner
    };
    return tx;
}

/// Build the receiver for a channel created with new().
pub fn receiver(tx: Sender) -> Receiver {
    let rx = Receiver {
        inner: tx.inner
    };
    return rx;
}

/// Send a value into the channel. Returns false when the channel is closed
/// or the buffer is full (try-send semantics; caller decides to retry).
pub fn send(tx: Sender, value: any) -> bool {
    __builtin_mutex_lock(tx.inner.mutex);
    if tx.inner.closed {
        __builtin_mutex_unlock(tx.inner.mutex);
        return false;
    }
    let used = tx.inner.tail - tx.inner.head;
    if used >= tx.inner.capacity {
        __builtin_mutex_unlock(tx.inner.mutex);
        return false;
    }
    tx.inner.buffer.push(value);
    tx.inner.tail = tx.inner.tail + 1;
    __builtin_mutex_unlock(tx.inner.mutex);
    return true;
}

/// Blocking send: spin-wait (with sleep) until the value is sent or the channel closes.
pub fn send_blocking(tx: Sender, value: any) -> bool {
    let sent = false;
    while !sent {
        sent = send(tx, value);
        if !sent {
            if is_closed(tx) {
                return false;
            }
            __builtin_sleep_ms(1);
        }
    }
    return true;
}

/// Try to receive one value. Returns null when empty or closed-and-drained.
pub fn try_recv(rx: Receiver) -> any {
    __builtin_mutex_lock(rx.inner.mutex);
    if rx.inner.head == rx.inner.tail {
        __builtin_mutex_unlock(rx.inner.mutex);
        return null;
    }
    let value = rx.inner.buffer[rx.inner.head];
    rx.inner.head = rx.inner.head + 1;
    __builtin_mutex_unlock(rx.inner.mutex);
    return value;
}

/// Blocking receive: spin-wait until a value arrives or the channel is closed and empty.
pub fn recv(rx: Receiver) -> any {
    let value = try_recv(rx);
    while value == null {
        if is_closed_recv(rx) {
            return null;
        }
        __builtin_sleep_ms(1);
        value = try_recv(rx);
    }
    return value;
}

/// Close the sending side. Receivers drain remaining values then see closed.
pub fn close(tx: Sender) -> void {
    __builtin_mutex_lock(tx.inner.mutex);
    tx.inner.closed = true;
    __builtin_mutex_unlock(tx.inner.mutex);
}

/// Whether the channel has been closed.
pub fn is_closed(tx: Sender) -> bool {
    __builtin_mutex_lock(tx.inner.mutex);
    let c = tx.inner.closed;
    __builtin_mutex_unlock(tx.inner.mutex);
    return c;
}

fn is_closed_recv(rx: Receiver) -> bool {
    __builtin_mutex_lock(rx.inner.mutex);
    let drained = rx.inner.closed && rx.inner.head == rx.inner.tail;
    let c = rx.inner.closed;
    __builtin_mutex_unlock(rx.inner.mutex);
    if drained {
        return true;
    }
    return c;
}

/// Number of pending values.
pub fn len(tx: Sender) -> int {
    __builtin_mutex_lock(tx.inner.mutex);
    let n = tx.inner.tail - tx.inner.head;
    __builtin_mutex_unlock(tx.inner.mutex);
    return n;
}

/// Whether no values are pending.
pub fn is_empty(tx: Sender) -> bool {
    return len(tx) == 0;
}

/// Destroy the channel mutex.
pub fn destroy(tx: Sender) -> void {
    __builtin_mutex_destroy(tx.inner.mutex);
}
