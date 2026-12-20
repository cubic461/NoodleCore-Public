// noodledb_replication.nc - internal-ref: Replication + Sharding (distributed)
// FASE 1: Logische replicatie primary->replica via CDC event stream.
// Deterministic replay met identieke rowids (next_rowid sturing).
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// ARCHITECTUUR (in-process prototype, transport-swappable):
//   primary : PRAGMA cdc=1 (of ndb_repl_set_role(1)) -> executor emit CDC events
//   transport: ndb_repl_sync() pull't CDC events (later: socket/NoodleNet,
//              applier blijft identiek — alleen pull-laag vervangt)
//   replica : ndb_repl_apply_one() past event toe via directe row-operaties
//              (geen SQL reparse, geen triggers, geen CDC re-emit)
//
// CODEGEN-VEILIGHEIDSRECEPTEN (uit MEMORY + bewezen modules):
//   - GEEN struct field access cross-module: alleen int64 handles +
//     ndb_arr_get/set (persist patroon) en extern accessors
//   - SqlTable velden: 0=name 1=name_len 2=columns 3=num_columns 4=num_rows
//     5=first_row 6=last_row 7=next_rowid 8=pk_column (72 bytes, persist)
//   - SqlColumn: 72 bytes; type_id op index 2 (TEXT=2)
//   - if altijd met else (pitfall 6); geen vroege returns in fn-staart (pitfall 16)
//   - constanten NIET gedeeld tussen modules: literals inline (pitfall 14)

// ========================================
// EXTERNS — runtime primitives (ndb_fast_stubs.c)
// ========================================
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void
extern fn ndb_strdup_if_text(table: int64, col_idx: int64, val: int64) -> int64

// CDC API (noodledb_cdc.nc)
extern fn ndb_cdc_enable() -> void
extern fn ndb_cdc_disable() -> void
extern fn ndb_cdc_is_enabled() -> int64
extern fn ndb_cdc_poll(max_out: int64, out_handles: *int64) -> int64
extern fn ndb_cdc_ev_type(h: int64) -> int64
extern fn ndb_cdc_ev_rowid(h: int64) -> int64
extern fn ndb_cdc_ev_seq(h: int64) -> int64
extern fn ndb_cdc_ev_num_cols(h: int64) -> int64
extern fn ndb_cdc_ev_col(h: int64, idx: int64) -> int64
extern fn ndb_cdc_ev_table_len(h: int64) -> int64
extern fn ndb_cdc_ev_table_name(h: int64) -> *int8
extern fn ndb_cdc_ev_free(h: int64) -> void
extern fn ndb_cdc_ev_src_db(h: int64) -> int64
extern fn ndb_cdc_total_emitted() -> int64

// SQL row core (noodledb_sql.nc)
extern fn ndb_insert_row(table: *SqlTable, values: *int64, num_values: int64, null_mask: int64) -> int64
extern fn ndb_get_row_by_rowid(table: *SqlTable, rowid: int64) -> *SqlRow
extern fn ndb_row_get_data_at(row: *SqlRow, idx: int64) -> int64
extern fn ndb_row_set_data_at(row: *SqlRow, idx: int64, val: int64) -> void
extern fn ndb_delete_row(table: *SqlTable, rowid: int64) -> int64

// Table access (noodledb_sql.nc)
extern fn ndb_find_table(db: *SqlDatabase, name: *int8, name_len: int64) -> *SqlTable

// Index maintenance (noodledb_sql_executor.nc)
extern fn ndb_index_on_delete_nc(table_ptr: int64, row_ptr: int64) -> void

// ========================================
// GLOBAL STATE
// ========================================

// Rollen: 0=none, 1=primary, 2=replica
let g_repl_role: int64 = 0
let g_repl_applied_seq: int64 = 0     // hoogste toegepaste LSN
let g_repl_applied_ops: int64 = 0     // aantal toegepaste operaties
let g_repl_skipped_ops: int64 = 0     // overgeslagen (onbekende tabel/row)
let g_repl_seq_mark: int64 = 0            // internal-ref: CDC-seq bij set_role(1); sync start hierboven
let g_repl_last_error: int64 = 0      // 0=OK, 1=insert mismatch

// ========================================
// ROLE MANAGEMENT
// ========================================

// Zet node-rol. Primary: CDC aan (capture). Replica: CDC uit (geen re-emit
// bij eigen writes; applier schrijft toch direct, geen executor pad).
pub fn ndb_repl_set_role(role: int64) -> void {
    g_repl_role = role
    if role == 1 {
        // internal-ref: markeer de CDC-seq bij activeren — events vóór deze
        // positie zijn opstellings-noise (geen primary-role actief) en
        // mogen in sync niet als applied/skipped meetellen.
        g_repl_seq_mark = ndb_cdc_total_emitted()
        ndb_cdc_enable()
    } else {
        ndb_cdc_disable()
    }
}

pub fn ndb_repl_get_role() -> int64 {
    return g_repl_role
}

// ========================================
// HELPERS
// ========================================

// Kolom-type lezen via raw offsets (SqlColumn 72 bytes, type_id index 2)
fn repl_col_type(table: int64, col_idx: int64) -> int64 {
    let cols_ptr: int64 = ndb_arr_get(table as *int64, 2)
    let col_addr: int64 = ndb_ptr_add_bytes(cols_ptr, col_idx * 72)
    return ndb_arr_get(col_addr as *int64, 2)
}

// ========================================
// APPLIER — per event type
// ========================================

// INSERT replay: next_rowid sturen zodat ndb_insert_row exact de rowid van
// de primary neemt (deterministic). Index update gebeurt in ndb_insert_row.
// Flag-patroon: geen vroege returns (codegen pitfall 16).
fn repl_apply_insert(target: *SqlTable, ev: int64) -> int64 {
    let ncols: int64 = ndb_cdc_ev_num_cols(ev)
    let rowid: int64 = ndb_cdc_ev_rowid(ev)
    let status: int64 = 0
    if ncols > 0 {
        // Kolom-waarden naar tijdelijke buffer
        let vals: *int64 = noodle_alloc(ncols * 8) as *int64
        let i: int64 = 0
        while i < ncols {
            ndb_arr_set(vals, i, ndb_cdc_ev_col(ev, i))
            i = i + 1
        }
        // next_rowid = event rowid -> insert neemt die rowid (+1 daarna)
        ndb_arr_set(target as *int64, 7, rowid)
        let new_rowid: int64 = ndb_insert_row(target, vals, ncols, 0)
        noodle_free(vals)
        if new_rowid == rowid {
            status = 1
        } else {
            g_repl_last_error = 1
            status = 0 - 1
        }
    } else {
        status = 0
    }
    return status
}

// UPDATE replay: row by rowid, kolommen overschrijven. TEXT (type 2) oude
// pointer free-en vóór nieuwe strdup (leak preventie). Semantiek matcht de
// executor autocommit UPDATE (in-place, geen index value-rewrite).
// Flag-patroon: geen vroege returns.
fn repl_apply_update(target: *SqlTable, ev: int64) -> int64 {
    let rowid: int64 = ndb_cdc_ev_rowid(ev)
    let ncols: int64 = ndb_cdc_ev_num_cols(ev)
    let row: *SqlRow = ndb_get_row_by_rowid(target, rowid)
    let status: int64 = 0
    if row == null_ptr() {
        status = 0
    } else {
        let i: int64 = 0
        while i < ncols {
            let ctype: int64 = repl_col_type(target as int64, i)
            let old_val: int64 = ndb_row_get_data_at(row, i)
            if ctype == 2 {
                if old_val != 0 {
                    noodle_free(old_val)
                }
            }
            let new_raw: int64 = ndb_cdc_ev_col(ev, i)
            let safe_val: int64 = ndb_strdup_if_text(target as int64, i, new_raw)
            ndb_row_set_data_at(row, i, safe_val)
            i = i + 1
        }
        status = 1
    }
    return status
}

// DELETE replay: index entry verwijderen (executor doet dit ook) + row free.
// Flag-patroon: geen vroege returns.
fn repl_apply_delete(target: *SqlTable, ev: int64) -> int64 {
    let rowid: int64 = ndb_cdc_ev_rowid(ev)
    let row: *SqlRow = ndb_get_row_by_rowid(target, rowid)
    let status: int64 = 0
    if row == null_ptr() {
        status = 0
    } else {
        ndb_index_on_delete_nc(target as int64, row as int64)
        let ok: int64 = ndb_delete_row(target, rowid)
        if ok == 1 {
            status = 1
        } else {
            status = 0
        }
    }
    return status
}

// ========================================
// APPLIER — dispatcher (flag patroon, geen vroege returns)
// ========================================

// Pas één CDC event toe op replica db. Return: 1=applied, 0=skipped, -1=error.
pub fn ndb_repl_apply_one(db: *SqlDatabase, ev: int64) -> int64 {
    let status: int64 = 0
    let tname: *int8 = ndb_cdc_ev_table_name(ev)
    let tlen: int64 = ndb_cdc_ev_table_len(ev)
    let target: *SqlTable = ndb_find_table(db, tname, tlen)
    if target == null_ptr() {
        // Onbekende tabel op replica (schema drift) — skip
        status = 0
    } else {
        let etype: int64 = ndb_cdc_ev_type(ev)
        if etype == 1 {
            status = repl_apply_insert(target, ev)
        } else {
            if etype == 2 {
                status = repl_apply_update(target, ev)
            } else {
                if etype == 3 {
                    status = repl_apply_delete(target, ev)
                } else {
                    status = 0
                }
            }
        }
    }
    if status == 1 {
        g_repl_applied_ops = g_repl_applied_ops + 1
    } else {
        g_repl_skipped_ops = g_repl_skipped_ops + 1
    }
    return status
}

// ========================================
// TRANSPORT + SYNC
// ========================================

// Pull alle pending CDC events en pas toe op replica. Return: aantal applied.
// De pull-laag is de enige die vervangen wordt door echt netwerktransport
// (NoodleNet/socket) — de applier blijft byte-identiek.
pub fn ndb_repl_sync(replica_db: *SqlDatabase) -> int64 {
    let applied: int64 = 0
    let handles: *int64 = noodle_alloc(1024 * 8) as *int64
    let n: int64 = ndb_cdc_poll(1024, handles)
    let i: int64 = 0
    while i < n {
        // internal-ref: echo-events van de replica-zelf stil druppelen
        // (CDC-ring is globaal; replica-DDL emit-t ook).
        if ndb_cdc_ev_src_db(handles[i]) == replica_db as int64 {
            // Verbruikt: LSN-positie schuift mee (geen schaduw-lag).
            g_repl_applied_seq = ndb_cdc_ev_seq(handles[i])
            ndb_cdc_ev_free(handles[i])
            i = i + 1
            continue
        }
        // internal-ref: events van vóór set_role(1) overslaan zonder tellers
        // (opstellings-noise, geen replicatie-kandidaat).
        if ndb_cdc_ev_seq(handles[i]) <= g_repl_seq_mark {
            g_repl_applied_seq = ndb_cdc_ev_seq(handles[i])
            ndb_cdc_ev_free(handles[i])
            i = i + 1
            continue
        }
        let st: int64 = ndb_repl_apply_one(replica_db, handles[i])
        if st == 1 {
            applied = applied + 1
        }
        g_repl_applied_seq = ndb_cdc_ev_seq(handles[i])
        ndb_cdc_ev_free(handles[i])
        i = i + 1
    }
    noodle_free(handles)
    return applied
}

// ========================================
// STATS / LAG
// ========================================

pub fn ndb_repl_applied_seq() -> int64 {
    return g_repl_applied_seq
}

pub fn ndb_repl_applied_ops() -> int64 {
    return g_repl_applied_ops
}

pub fn ndb_repl_skipped_ops() -> int64 {
    return g_repl_skipped_ops
}

// Replication lag in events (primary emitted - replica applied)
pub fn ndb_repl_lag() -> int64 {
    let emitted: int64 = ndb_cdc_total_emitted()
    return emitted - g_repl_applied_seq
}

pub fn ndb_repl_reset_stats() -> void {
    // Let op: g_repl_applied_seq NIET resetten — het is een positie in de
    // globale monotone CDC LSN stream (cdc seq loopt door over tests heen).
    g_repl_applied_ops = 0
    g_repl_skipped_ops = 0
    g_repl_last_error = 0
}
