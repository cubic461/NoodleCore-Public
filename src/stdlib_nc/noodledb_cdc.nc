// noodledb_cdc.nc — intern: Event/Change Streams (CDC)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Row-level change capture met ring buffer. INSERT/UPDATE/DELETE op de SQL
// executor emitten events hierheen (alleen als CDC enabled is).
//
// Gebruik:
//   PRAGMA cdc = 1                          -- capture aan
//   ... INSERT/UPDATE/DELETE ...
//   ndb_cdc_count()                          -- pending events
//   handles = noodle_alloc(n * 8)
//   n = ndb_cdc_poll(max_out, handles)       -- drain events (owned copies)
//   ndb_cdc_ev_type(h) / ev_rowid(h) / ev_col(h, i) / ev_table_equals(h, ...)
//   ndb_cdc_ev_free(h)                       -- per handle
//
// Design notes:
//   - Event snapshot kopieert kolom-waarden BY VALUE op emit-tijdstip
//     (DELETE-events bevatten de pre-delete rij). TEXT-waarden zijn
//     char* pointers die row-lifetime overstijgen (NDB leakt strings bij
//     delete; snapshot blijft dus leesbaar).
//   - Events vuren op statement-niveau. Commit-filtering (alleen zichtbaar
//     bij COMMIT) is toekomstwerk: kan via xmin vs. g_mvcc_snapshot check.
//   - NoodleNet delivery: poll-API is het integratiepunt (extern consumer
//     drained periodiek). Multiple consumers = meerdere poll-cycli.
//   - Cross-module veilig: executor passed raw primitives; CdcEvent struct
//     is alleen in deze module gedefinieerd en benaderd (Regel: int64
//     handles i.p.v. *Struct pointers across modules).

extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn string_dup_len(src: *int8, len: int64) -> *int8
extern fn string_n_equals(a: *int8, b: *int8, len: int64) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64

// ========================================
// CONSTANTS
// ========================================

let CDC_EVENT_INSERT: int64 = 1
let CDC_EVENT_UPDATE: int64 = 2
let CDC_EVENT_DELETE: int64 = 3

// Ring buffer grootte. Volgende events verdrijven oudste (evict+free).
let CDC_RING_SIZE: int64 = 1024

// ========================================
// DATA STRUCTURES
// ========================================

type CdcEvent = struct {
    event_type: int64,   // CDC_EVENT_*
    table: *int8,        // owned kopie van table naam
    table_len: int64,
    rowid: int64,
    num_cols: int64,
    cols: *int64,        // owned kopie van kolom-waarden (num_cols x int64)
    seq: int64,          // global sequence number (LSN-stijl, 1-based)
    src_db: int64,       // intern: bron-database (echo-filter replicatie)
}

// ========================================
// GLOBAL STATE
// ========================================

let g_cdc_enabled: int64 = 0
let g_cdc_events: *CdcEvent = null_ptr()
let g_cdc_head: int64 = 0        // read/consume positie
let g_cdc_count: int64 = 0       // live events in ring (<= CDC_RING_SIZE)
let g_cdc_seq: int64 = 0         // totaal ge-emit
let g_cdc_filter: *int8 = null_ptr()
let g_cdc_filter_len: int64 = 0

// ========================================
// INTERNAL HELPERS
// ========================================

// Read int64 uit raw array op index (byte-offset pattern, geen codegen GEP)
fn cdc_arr_get(arr: *int64, idx: int64) -> int64 {
    let p: *int64 = ndb_ptr_add_bytes(arr, idx * 8) as *int64
    return p[0]
}

// Write int64 naar raw array op index
fn cdc_arr_set(arr: *int64, idx: int64, val: int64) -> void {
    let p: *int64 = ndb_ptr_add_bytes(arr, idx * 8) as *int64
    p[0] = val
}

// Free owned velden van ring slot idx (na evict/transfer)
fn cdc_free_event_at(idx: int64) -> void {
    let ev: *CdcEvent = ndb_ptr_add_bytes(g_cdc_events, idx * sizeof(CdcEvent)) as *CdcEvent
    if ev.table != null_ptr() {
        noodle_free(ev.table as int64)
        ev.table = null_ptr()
    }
    if ev.cols != null_ptr() {
        // intern: cols is een DIEPE kopie (emit) — heapish TEXT-cellen
        // zijn event-eigendom en mee te bevrijden vóór de array zelf.
        extern fn ndb_free_heap_cells_deep(cols: int64, n: int64) -> void
        ndb_free_heap_cells_deep(ev.cols as int64, ev.num_cols)
        noodle_free(ev.cols as int64)
        ev.cols = null_ptr()
    }
}

// ========================================
// LIFECYCLE
// ========================================

pub fn ndb_cdc_enable() -> void {
    if g_cdc_events == null_ptr() {
        g_cdc_events = noodle_alloc(CDC_RING_SIZE * sizeof(CdcEvent)) as *CdcEvent
    }
    g_cdc_enabled = 1
}

// Disable stopt NIEUWE events; pending events blijven pollable.
pub fn ndb_cdc_disable() -> void {
    g_cdc_enabled = 0
}

pub fn ndb_cdc_is_enabled() -> int64 {
    return g_cdc_enabled
}

// Drop alle pending events (owned data vrijgegeven)
pub fn ndb_cdc_clear() -> void {
    let i: int64 = 0
    while i < g_cdc_count {
        cdc_free_event_at((g_cdc_head + i) % CDC_RING_SIZE)
        i = i + 1
    }
    g_cdc_head = 0
    g_cdc_count = 0
}

// ========================================
// FILTERING
// ========================================

// Filter op table naam (table_len 0 = alle tabellen). Kopieert de naam.
pub fn ndb_cdc_set_filter(table: *int8, table_len: int64) -> void {
    if g_cdc_filter != null_ptr() {
        noodle_free(g_cdc_filter as int64)
        g_cdc_filter = null_ptr()
    }
    g_cdc_filter_len = 0
    if table_len > 0 {
        if table != null_ptr() {
            g_cdc_filter = string_dup_len(table, table_len)
            g_cdc_filter_len = table_len
        }
    }
}

pub fn ndb_cdc_filter_active() -> int64 {
    if g_cdc_filter_len > 0 { return 1 }
    return 0
}

// ========================================
// EMIT — aangeroepen door SQL executor
// ========================================

// cols mag null_ptr() zijn (num_cols 0); anders wordt er BY VALUE gekopieerd.
pub fn ndb_cdc_emit(table_name: *int8, table_len: int64, event_type: int64,
                rowid: int64, cols: *int64, num_cols: int64,
                src_db: int64) -> void {
    if g_cdc_enabled == 0 { return }
    if table_name == null_ptr() { return }

    // Table filter
    if g_cdc_filter_len > 0 {
        if g_cdc_filter_len != table_len { return }
        if string_n_equals(g_cdc_filter, table_name, table_len) == 0 { return }
    }

    // Lazy ring init
    if g_cdc_events == null_ptr() {
        g_cdc_events = noodle_alloc(CDC_RING_SIZE * sizeof(CdcEvent)) as *CdcEvent
    }

    // Ring vol: verdrijf oudste event
    if g_cdc_count == CDC_RING_SIZE {
        cdc_free_event_at(g_cdc_head)
        g_cdc_head = (g_cdc_head + 1) % CDC_RING_SIZE
        g_cdc_count = g_cdc_count - 1
    }

    let slot: int64 = (g_cdc_head + g_cdc_count) % CDC_RING_SIZE
    let ev: *CdcEvent = ndb_ptr_add_bytes(g_cdc_events, slot * sizeof(CdcEvent)) as *CdcEvent

    g_cdc_seq = g_cdc_seq + 1
    ev.event_type = event_type
    ev.table = string_dup_len(table_name, table_len)
    ev.table_len = table_len
    ev.rowid = rowid
    ev.seq = g_cdc_seq
    ev.src_db = src_db

    if num_cols > 0 && cols != null_ptr() {
        ev.num_cols = num_cols
        // intern: DIEPE kopie — TEXT-cellen zijn rij-eigendom en kunnen
        // vóór poll worden bevrijd (DELETE/UPDATE free-paden). Shallow
        // kopie gaf use-after-free in test_cdc_text_snapshot (ASAN).
        extern fn ndb_cdc_copy_cols_deep(cols: int64, n: int64) -> int64
        ev.cols = ndb_cdc_copy_cols_deep(cols as int64, num_cols) as *int64
        if ev.cols == null_ptr() {
            // malloc-fail: val terug op shallow (oud gedrag)
            ev.cols = noodle_alloc(num_cols * 8) as *int64
            let i: int64 = 0
            while i < num_cols {
                cdc_arr_set(ev.cols, i, cdc_arr_get(cols, i))
                i = i + 1
            }
        }
    } else {
        ev.num_cols = 0
        ev.cols = null_ptr()
    }

    g_cdc_count = g_cdc_count + 1
}

// ========================================
// POLL — drain events naar owned handles
// ========================================

// Drain tot max_out events. Schrijft event handles (*CdcEvent als int64)
// naar out_handles (caller-allocated array, minstens max_out slots).
// Return: aantal gedrained. Caller MUST ndb_cdc_ev_free() per handle.
pub fn ndb_cdc_poll(max_out: int64, out_handles: *int64) -> int64 {
    if g_cdc_count == 0 { return 0 }
    if max_out <= 0 { return 0 }
    let n: int64 = g_cdc_count
    if n > max_out { n = max_out }

    let i: int64 = 0
    while i < n {
        let slot: int64 = (g_cdc_head + i) % CDC_RING_SIZE
        let src: *CdcEvent = ndb_ptr_add_bytes(g_cdc_events, slot * sizeof(CdcEvent)) as *CdcEvent
        // Owned kopie: ownership van table/cols pointers verhuist naar kopie
        let copy: *CdcEvent = noodle_alloc(sizeof(CdcEvent)) as *CdcEvent
        copy.event_type = src.event_type
        copy.table = src.table
        copy.table_len = src.table_len
        copy.rowid = src.rowid
        copy.num_cols = src.num_cols
        copy.cols = src.cols
        copy.seq = src.seq
        copy.src_db = src.src_db
        // Ring slot ontkoppelen van owned pointers (voorkomt dubbele free)
        src.table = null_ptr()
        src.cols = null_ptr()
        cdc_arr_set(out_handles, i, copy as int64)
        i = i + 1
    }

    g_cdc_head = (g_cdc_head + n) % CDC_RING_SIZE
    g_cdc_count = g_cdc_count - n
    return n
}

// ========================================
// EVENT ACCESSORS (handle = int64)
// ========================================

pub fn ndb_cdc_count() -> int64 {
    return g_cdc_count
}

pub fn ndb_cdc_total_emitted() -> int64 {
    return g_cdc_seq
}

pub fn ndb_cdc_ev_type(h: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    return ev.event_type
}

pub fn ndb_cdc_ev_rowid(h: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    return ev.rowid
}

pub fn ndb_cdc_ev_seq(h: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    return ev.seq
}

pub fn ndb_cdc_ev_src_db(h: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    return ev.src_db
}

pub fn ndb_cdc_ev_num_cols(h: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    return ev.num_cols
}

// Kolom-waarde op index. TEXT kolommen: return is char* (als int64).
pub fn ndb_cdc_ev_col(h: int64, idx: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    if idx < 0 { return 0 }
    if idx >= ev.num_cols { return 0 }
    return cdc_arr_get(ev.cols, idx)
}

pub fn ndb_cdc_ev_table_len(h: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    return ev.table_len
}

// Table naam pointer van event (owned door event; geldig tot ev_free).
// intern: gebruikt door replication applier om ndb_find_table te callen.
pub fn ndb_cdc_ev_table_name(h: int64) -> *int8 {
    let ev: *CdcEvent = h as *CdcEvent
    return ev.table
}

// Table naam vergelijken (veiliger dan raw pointer export)
pub fn ndb_cdc_ev_table_equals(h: int64, name: *int8, name_len: int64) -> int64 {
    let ev: *CdcEvent = h as *CdcEvent
    if ev.table_len != name_len { return 0 }
    return string_n_equals(ev.table, name, name_len)
}

// Free een polled event handle (owned kopie)
pub fn ndb_cdc_ev_free(h: int64) -> void {
    let ev: *CdcEvent = h as *CdcEvent
    if ev == null_ptr() { return }
    if ev.table != null_ptr() {
        noodle_free(ev.table as int64)
    }
    if ev.cols != null_ptr() {
        // intern: diepe kopie → heapish TEXT-cellen meevrijgeven
        extern fn ndb_free_heap_cells_deep(cols: int64, n: int64) -> void
        ndb_free_heap_cells_deep(ev.cols as int64, ev.num_cols)
        noodle_free(ev.cols as int64)
    }
    noodle_free(h)
}

// ========================================
// intern FASE 3: REMOTE EVENT CONSTRUCTOR (NoodleNet transport)
// ========================================

// Bouw een owned CdcEvent uit raw velden (van het wire-formaat ontvangen
// door de replication client). Constructor leeft IN deze module zodat
// struct-layout kennis hier blijft (Regel: geen cross-module struct writes).
// Kolommen: cols_src bevat num_cols int64 waarden (alleen integers; TEXT
// kolommen als int64 0 — repl-apply gebruikt integers in tests).
// Return: event handle (int64), of 0 bij fout.
pub fn ndb_cdc_make_remote_event(ev_type: int64, table_name: *int8, table_len_in: int64,
                              rowid_in: int64, num_cols_in: int64, cols_src: *int64,
                              seq_in: int64) -> int64 {
    if num_cols_in < 0 { return 0 }
    if num_cols_in > 64 { return 0 }
    let ev: *CdcEvent = noodle_alloc(sizeof(CdcEvent)) as *CdcEvent
    ev.event_type = ev_type
    ev.table = string_dup_len(table_name, table_len_in)
    ev.table_len = table_len_in
    ev.rowid = rowid_in
    ev.num_cols = num_cols_in
    ev.seq = seq_in
    if num_cols_in > 0 {
        ev.cols = noodle_alloc(num_cols_in * 8) as *int64
        let i: int64 = 0
        while i < num_cols_in {
            cdc_arr_set(ev.cols, i, cdc_arr_get(cols_src, i))
            i = i + 1
        }
    } else {
        ev.cols = null_ptr()
    }
    return ev as int64
}
