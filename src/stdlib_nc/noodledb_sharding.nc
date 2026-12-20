// noodledb_sharding.nc - internal-ref FASE 2: Sharding + distributed queries + failover
// Distribueert tabellen over meerdere shard-nodes (elk een eigen SqlDatabase).
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// ARCHITECTUUR (in-process cluster, transport-swappable zoals replicatie):
//   ShardCluster : N nodes (elk eigen in-memory SqlDatabase met tabel t(k,v))
//   router       : ndb_shard_route(key) -> node index via FNV-1a hash % alive
//   DML          : INSERT/UPDATE/DELETE key-routed naar 1 node (hash pruning)
//   SELECT       : scatter-gather — fan-out over alle alive nodes, merge hier.
//                  Point lookup = routing pruning (1 node).
//   failover     : ndb_shard_node_fail(idx) markeert node down; route herberekent
//                  hash % alive_count zodat nieuwe writes doorstromen.
//                  Raft consensus = FASE 3 (zie ticket internal-ref).
//
// CODEGEN-VEILIGHEIDSRECEPTEN (zelfde als noodledb_replication.nc):
//   - GEEN struct field access cross-module: int64 handles + ndb_arr_get/set
//   - SqlTable velden: 0=name 1=name_len 2=columns 3=num_columns 4=num_rows
//     5=first_row 6=last_row 7=next_rowid 8=pk_column (72 bytes)
//   - SqlRow velden: 0=rowid 1=data 2=num_cols 3=next (56 bytes)
//   - SqlDatabase velden: 0=tables 1=num_tables (72 bytes)
//   - if altijd met else; geen vroege returns in fn-staart; literals inline

// ========================================
// EXTERNS — runtime primitives
// ========================================
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void
extern fn ndb_byte_get(s: int64, idx: int64) -> int64

// internal-ref: Raft-term routering (noodledb_raft.nc, in-process simulator)
extern fn ndb_raft_setup(n: int64) -> int64
extern fn ndb_raft_start_election(node: int64) -> int64
extern fn ndb_raft_tick_once() -> int64
extern fn ndb_raft_leader() -> int64
extern fn ndb_raft_term_of(node: int64) -> int64
extern fn ndb_raft_node_down(idx: int64) -> int64
extern fn ndb_raft_node_up(idx: int64) -> int64

// Row core (noodledb_sql.nc)
extern fn ndb_insert_row(table: *SqlTable, values: *int64, num_values: int64, null_mask: int64) -> int64
extern fn ndb_get_row_by_rowid(table: *SqlTable, rowid: int64) -> *SqlRow
extern fn ndb_row_get_data_at(row: *SqlRow, idx: int64) -> int64
extern fn ndb_row_set_data_at(row: *SqlRow, idx: int64, val: int64) -> void
extern fn ndb_delete_row(table: *SqlTable, rowid: int64) -> int64
extern fn ndb_find_table(db: *SqlDatabase, name: *int8, name_len: int64) -> *SqlTable
extern fn ndb_table_num_rows(table: *SqlTable) -> int64

// Index maintenance (noodledb_sql_executor.nc)
extern fn ndb_index_on_delete_nc(table_ptr: int64, row_ptr: int64) -> void

// TEXT strdup (runtime)
extern fn ndb_strdup_if_text(table_ptr: int64, col_idx: int64, val: int64) -> int64

// SQL execution (noodledb_sql_api.nc)
extern fn ndb_api_connect_memory() -> *NdbConnection
extern fn ndb_api_cursor(conn: *NdbConnection) -> *NdbCursor
extern fn ndb_api_execute_simple(cur: *NdbCursor, sql: *int8, sql_len: int64) -> int64
extern fn ndb_api_get_db(conn: *NdbConnection) -> *SqlDatabase

// ========================================
// INTERNAL HELPERS (vóór gebruik — NC heeft geen forward refs)
// ========================================

// Row traversal — raw field access (codegen-veilig, geen .field)
fn sh_table_first_row(table: *SqlTable) -> *SqlRow {
    return ndb_arr_get(table as *int64, 5) as *SqlRow
}

fn sh_row_next(row: *SqlRow) -> *SqlRow {
    return ndb_arr_get(row as *int64, 3) as *SqlRow
}

fn sh_row_rowid(row: *SqlRow) -> int64 {
    return ndb_arr_get(row as *int64, 0)
}

// Zoek shard table "t" op node db (int64 handle)
fn sh_find_t(db_h: int64) -> *SqlTable {
    return ndb_find_table(db_h as *SqlDatabase, "t", 1)
}

// ========================================
// GLOBAL STATE
// ========================================

let g_shard_num_nodes: int64 = 0          // aantal geconfigureerde nodes
let g_shard_dbs: *int64 = null_ptr()      // array van node-db pointers (int64 handles)
let g_shard_alive: *int64 = null_ptr()    // per node: 1=up, 0=down (failover)
let g_shard_total_inserts: int64 = 0      // stats
let g_shard_total_deletes: int64 = 0
let g_shard_route_mode: int64 = 0         // 0=hash%alive (legacy), 1=Raft-leader (internal-ref)

// ========================================
// CLUSTER SETUP
// ========================================

// Configureer cluster met n nodes (1..64). Elke node krijgt een verse
// in-memory db met tabel t(k INTEGER PRIMARY KEY, v TEXT).
// Return: 1=ok, 0=fout.
pub fn ndb_shard_setup(num_nodes: int64) -> int64 {
    let ok: int64 = 0
    if num_nodes > 0 {
        if num_nodes <= 64 {
            let dbs: *int64 = noodle_alloc(num_nodes * 8) as *int64
            let alive: *int64 = noodle_alloc(num_nodes * 8) as *int64
            let i: int64 = 0
            while i < num_nodes {
                let conn: *NdbConnection = ndb_api_connect_memory()
                let cur: *NdbCursor = ndb_api_cursor(conn)
                let ddl: *int8 = "CREATE TABLE t (k INTEGER PRIMARY KEY, v TEXT)"
                ndb_api_execute_simple(cur, ddl, nc_strlen(ddl))
                ndb_arr_set(dbs, i, ndb_api_get_db(conn) as int64)
                ndb_arr_set(alive, i, 1)
                i = i + 1
            }
            g_shard_dbs = dbs
            g_shard_alive = alive
            g_shard_num_nodes = num_nodes
            g_shard_total_inserts = 0
            g_shard_total_deletes = 0
            g_shard_route_mode = 0
            ok = 1
        } else {
            ok = 0
        }
    } else {
        ok = 0
    }
    return ok
}

// Aantal geconfigureerde nodes
pub fn ndb_shard_num_nodes() -> int64 {
    return g_shard_num_nodes
}

// Aantal actieve (alive) nodes
pub fn ndb_shard_alive_count() -> int64 {
    let c: int64 = 0
    let i: int64 = 0
    while i < g_shard_num_nodes {
        if ndb_arr_get(g_shard_alive, i) == 1 {
            c = c + 1
        } else {
            c = c
        }
        i = i + 1
    }
    return c
}

// ========================================
// HASH ROUTING (FNV-1a)
// ========================================

// FNV-1a hash over 8 bytes van integer key.
// Bit-63 fix: h kan negatief worden; & met max-int64 voor modulo.
pub fn ndb_shard_hash_i64(key: int64) -> int64 {
    let h: int64 = 1469598103934665603
    let k: int64 = key
    let i: int64 = 0
    while i < 8 {
        let b: int64 = k & 255
        h = h ^ b
        h = h * 1099511628211
        k = k >> 8
        i = i + 1
    }
    return h
}

// Route een integer key naar node-index.
//   mode 0 (legacy): hash % alive (alive-volgorde map)
//   mode 1 (internal-ref): alle writes naar de Raft-leader; -1 zonder quorum-leader
// Return: node index, of -1 als er geen actieve nodes zijn.
// internal-ref codegen-safe: GEEN "i = num_nodes" break-trick — de -O2 codegen
// compileerde de variabelen-swap (found=i + i=num_nodes in zelfde block)
// naar een foute register-shuffle die found verloor. Flag-patroon i.p.v. swap.
pub fn ndb_shard_route(key: int64) -> int64 {
    if g_shard_route_mode == 1 {
        return ndb_raft_leader()
    }
    let alive_n: int64 = ndb_shard_alive_count()
    if alive_n == 0 {
        return 0 - 1
    }
    let h: int64 = ndb_shard_hash_i64(key)
    // internal-ref codegen-safe: modulo NIET inline in let-expressie — de codegen
    // dropte de %-operator toen hij gefused werd met de mask-expressie.
    // Losse statements: eerst masken, dan mod, dan toekennen.
    let hmask: int64 = h & 9223372036854775807
    let hpos: int64 = hmask % alive_n
    let seen: int64 = 0
    let i: int64 = 0
    let found: int64 = 0 - 1
    let done: int64 = 0
    while done == 0 {
        if i < g_shard_num_nodes {
            if ndb_arr_get(g_shard_alive, i) == 1 {
                if seen == hpos {
                    found = i
                    done = 1
                } else {
                    seen = seen + 1
                    i = i + 1
                }
            } else {
                i = i + 1
            }
        } else {
            done = 1
        }
    }
    return found
}

// ========================================
// KEY-Routed DML
// ========================================

// INSERT (k, v) in de correcte shard. values: k=int, v=TEXT ptr.
// Return: node index bij succes, -1 bij fout.
pub fn ndb_shard_insert(k: int64, v: *int8) -> int64 {
    let node: int64 = ndb_shard_route(k)
    if node < 0 {
        return 0 - 1
    }
    let db_h: int64 = ndb_arr_get(g_shard_dbs, node)
    let table: *SqlTable = sh_find_t(db_h)
    if table == null_ptr() {
        return 0 - 1
    }
    let vals: *int64 = noodle_alloc(16) as *int64
    ndb_arr_set(vals, 0, k)
    ndb_arr_set(vals, 1, v as int64)
    let rowid: int64 = ndb_insert_row(table, vals, 2, 0)
    noodle_free(vals)
    if rowid < 0 {
        return 0 - 1
    }
    g_shard_total_inserts = g_shard_total_inserts + 1
    return node
}

// UPDATE v WHERE k=... (key-routed). Return: 1=ok, 0=not found, -1=fout.
pub fn ndb_shard_update(k: int64, new_v: *int8) -> int64 {
    let node: int64 = ndb_shard_route(k)
    if node < 0 {
        return 0 - 1
    }
    let db_h: int64 = ndb_arr_get(g_shard_dbs, node)
    let table: *SqlTable = sh_find_t(db_h)
    if table == null_ptr() {
        return 0 - 1
    }
    let row: *SqlRow = sh_table_first_row(table)
    let found: *SqlRow = null_ptr()
    while row != null_ptr() {
        if ndb_row_get_data_at(row, 0) == k {
            found = row
            row = null_ptr()
        } else {
            row = sh_row_next(row)
        }
    }
    if found == null_ptr() {
        return 0
    }
    // TEXT kolom 1: oude pointer free-en vóór nieuwe strdup (leak preventie)
    let old_v: int64 = ndb_row_get_data_at(found, 1)
    if old_v != 0 {
        noodle_free(old_v)
    } else {
        old_v = 0
    }
    let safe: int64 = ndb_strdup_if_text(table as int64, 1, new_v as int64)
    ndb_row_set_data_at(found, 1, safe)
    return 1
}

// DELETE WHERE k=... (key-routed). Return: 1=ok, 0=not found, -1=fout.
pub fn ndb_shard_delete(k: int64) -> int64 {
    let node: int64 = ndb_shard_route(k)
    if node < 0 {
        return 0 - 1
    }
    let db_h: int64 = ndb_arr_get(g_shard_dbs, node)
    let table: *SqlTable = sh_find_t(db_h)
    if table == null_ptr() {
        return 0 - 1
    }
    let row: *SqlRow = sh_table_first_row(table)
    let found_rowid: int64 = 0 - 1
    while row != null_ptr() {
        if ndb_row_get_data_at(row, 0) == k {
            found_rowid = sh_row_rowid(row)
            row = null_ptr()
        } else {
            row = sh_row_next(row)
        }
    }
    if found_rowid < 0 {
        return 0
    }
    let rrow: *SqlRow = ndb_get_row_by_rowid(table, found_rowid)
    if rrow == null_ptr() {
        return 0
    }
    ndb_index_on_delete_nc(table as int64, rrow as int64)
    let ok: int64 = ndb_delete_row(table, found_rowid)
    if ok == 1 {
        g_shard_total_deletes = g_shard_total_deletes + 1
        return 1
    }
    return 0
}

// ========================================
// SCATTER-GATHER SELECT
// ========================================

// COUNT(*) fan-out over alle alive nodes.
pub fn ndb_shard_count_all() -> int64 {
    let total: int64 = 0
    let i: int64 = 0
    while i < g_shard_num_nodes {
        if ndb_arr_get(g_shard_alive, i) == 1 {
            let db_h: int64 = ndb_arr_get(g_shard_dbs, i)
            let table: *SqlTable = sh_find_t(db_h)
            if table != null_ptr() {
                total = total + ndb_table_num_rows(table)
            } else {
                total = total
            }
        } else {
            total = total
        }
        i = i + 1
    }
    return total
}

// Point lookup WHERE k=key — routing pruning: alleen de eigenende node.
// Return: 1=gevonden, 0=niet gevonden, -1=fout.
pub fn ndb_shard_point_lookup(k: int64) -> int64 {
    let node: int64 = ndb_shard_route(k)
    if node < 0 {
        return 0 - 1
    }
    let db_h: int64 = ndb_arr_get(g_shard_dbs, node)
    let table: *SqlTable = sh_find_t(db_h)
    if table == null_ptr() {
        return 0 - 1
    }
    let row: *SqlRow = sh_table_first_row(table)
    let hit: int64 = 0
    while row != null_ptr() {
        if ndb_row_get_data_at(row, 0) == k {
            hit = 1
            row = null_ptr()
        } else {
            row = sh_row_next(row)
        }
    }
    return hit
}

// Aggregatie fan-out + combine. mode: 1=SUM(k), 2=MAX(k).
// Return: geaggregeerde waarde.
pub fn ndb_shard_agg(mode: int64) -> int64 {
    let acc: int64 = 0
    let started: int64 = 0
    let i: int64 = 0
    while i < g_shard_num_nodes {
        if ndb_arr_get(g_shard_alive, i) == 1 {
            let db_h: int64 = ndb_arr_get(g_shard_dbs, i)
            let table: *SqlTable = sh_find_t(db_h)
            if table != null_ptr() {
                let row: *SqlRow = sh_table_first_row(table)
                while row != null_ptr() {
                    let val: int64 = ndb_row_get_data_at(row, 0)
                    if mode == 1 {
                        acc = acc + val
                    } else {
                        if started == 0 {
                            acc = val
                            started = 1
                        } else {
                            if val > acc {
                                acc = val
                            } else {
                                acc = acc
                            }
                        }
                    }
                    row = sh_row_next(row)
                }
            } else {
                acc = acc
            }
        } else {
            acc = acc
        }
        i = i + 1
    }
    return acc
}

// ========================================
// FAILOVER
// ========================================

// Markeer node down (simuleert crash). Routing herverdeelt naar alive nodes.
// internal-ref: was de gedowne node de raft-leader, dan triggert dit een echte
// election op de eerste levende node (term+1, nieuwe leader).
pub fn ndb_shard_node_fail(idx: int64) -> int64 {
    if idx < 0 {
        return 0
    }
    if idx >= g_shard_num_nodes {
        return 0
    }
    ndb_arr_set(g_shard_alive, idx, 0)
    if g_shard_route_mode == 1 {
        let was_leader: int64 = 0
        if ndb_raft_leader() == idx {
            was_leader = 1
        }
        ndb_raft_node_down(idx)
        if was_leader == 1 {
            let cand: int64 = 0 - 1
            let i: int64 = 0
            let done: int64 = 0
            while done == 0 {
                if i < g_shard_num_nodes {
                    if i != idx {
                        if ndb_arr_get(g_shard_alive, i) == 1 {
                            cand = i
                            done = 1
                        }
                    }
                    if done == 0 {
                        i = i + 1
                    }
                } else {
                    done = 1
                }
            }
            if cand >= 0 {
                ndb_raft_start_election(cand)
                ndb_raft_tick_once()
            }
        }
    }
    return 1
}

// Herstel node na crash (in-memory data nog aanwezig).
pub fn ndb_shard_node_recover(idx: int64) -> int64 {
    if idx < 0 {
        return 0
    }
    if idx >= g_shard_num_nodes {
        return 0
    }
    ndb_arr_set(g_shard_alive, idx, 1)
    return 1
}

// ========================================
// internal-ref: RAFT-TERM ROUTING (mode-switch + failover-bridge)
// ========================================

// Zet routering op Raft-term (mode=1) of legacy hash%alive (mode=0).
// Bij mode=1 wordt een in-process raft-simulator-cluster opgezet (zelfde N),
// node 'idx' wint de election deterministisch (laagste delay). Return 1 = ok.
pub fn ndb_shard_raft_enable(leader_idx: int64) -> int64 {
    let ok: int64 = 0
    if leader_idx >= 0 {
        if leader_idx < g_shard_num_nodes {
            let rs: int64 = ndb_raft_setup(g_shard_num_nodes)
            if rs == 1 {
                let e: int64 = ndb_raft_start_election(leader_idx)
                if e == 1 {
                    ndb_raft_tick_once()
                    g_shard_route_mode = 1
                    ok = 1
                } else {
                    ok = 0
                }
            } else {
                ok = 0
            }
        } else {
            ok = 0
        }
    } else {
        ok = 0
    }
    return ok
}

// Terug naar legacy routing (raft-state onaangetast laten in/uit-schakelen).
pub fn ndb_shard_raft_disable() -> int64 {
    g_shard_route_mode = 0
    return 1
}

// Huidige route-modus (diagnostiek).
pub fn ndb_shard_route_mode() -> int64 {
    return g_shard_route_mode
}

// Term zoals de raft-simulator die ziet voor node idx (-1 zonder raft).
pub fn ndb_shard_raft_term_of(idx: int64) -> int64 {
    if g_shard_route_mode == 1 {
        return ndb_raft_term_of(idx)
    }
    return 0 - 1
}

// internal-ref acceptatie 4: recovery herkoppelt de node als follower in raft-mode.
fn ndb_shard_node_recover_raft(idx: int64) -> int64 {
    if idx < 0 {
        return 0
    }
    if idx >= g_shard_num_nodes {
        return 0
    }
    ndb_arr_set(g_shard_alive, idx, 1)
    if g_shard_route_mode == 1 {
        ndb_raft_node_up(idx)
        ndb_raft_tick_once()
    }
    return 1
}

// Is node alive? (diagnostiek)
pub fn ndb_shard_node_alive(idx: int64) -> int64 {
    if idx < 0 {
        return 0
    }
    if idx >= g_shard_num_nodes {
        return 0
    }
    return ndb_arr_get(g_shard_alive, idx)
}

// Aantal rijen op node (diagnostiek / balans check)
pub fn ndb_shard_node_rows(idx: int64) -> int64 {
    if idx < 0 {
        return 0 - 1
    }
    if idx >= g_shard_num_nodes {
        return 0 - 1
    }
    let db_h: int64 = ndb_arr_get(g_shard_dbs, idx)
    let table: *SqlTable = sh_find_t(db_h)
    if table == null_ptr() {
        return 0 - 1
    }
    return ndb_table_num_rows(table)
}

// ========================================
// STATS
// ========================================

pub fn ndb_shard_stat_inserts() -> int64 {
    return g_shard_total_inserts
}

pub fn ndb_shard_stat_deletes() -> int64 {
    return g_shard_total_deletes
}
