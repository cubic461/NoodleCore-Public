// noodledb_graph.nc — intern: Native graph engine (nodes, edges, traversals)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Fase 1: graph storage + adjacency (forward/reverse) + BFS/Dijkstra.
// Fase 2/3 (later): SQL-syntax laag (MATCH-achtig), path queries, KG-integratie.
//
// Gebruik (int64-handle API):
//   g = graph_create()                            -> handle (0 = fout)
//   n1 = graph_add_node(g, "persoon")             -> node id (1-based, 0 = fout)
//   e  = graph_add_edge(g, n1, n2, "kent", 5)     -> edge id (1-based, 0 = fout)
//   graph_num_nodes(g) / graph_num_edges(g)
//   d  = graph_out_degree(g, node)
//   n  = graph_neighbors(g, node, out_ids)        -> neighbor ids, return aantal
//   ok = graph_reach(g, src, dst)                 -> 1 als pad bestaat (BFS)
//   len = graph_shortest_path(g, src, dst, out_path) -> unweighted pad, -1 geen pad
//   cost = graph_dijkstra(g, src, dst, out_path)  -> gewogen pad, -1 geen pad
//   graph_free(g)
//
// CODEGEN NOTE: parameternamen src/dst (NIET from/to — die confligeren met
// de range-syntax keywords in de NC parser en laten statements stilletjes
// verdwijnen in nc_to_c.py codegen, intern bevonden).

extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn string_dup_len(src: *int8, len: int64) -> *int8
extern fn string_n_equals(a: *int8, b: *int8, len: int64) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn nc_strlen(s: *int8) -> int64

// ========================================
// DATA STRUCTURES
// ========================================

type Graph = struct {
    num_nodes: int64,
    num_edges: int64,
    node_cap: int64,
    edge_cap: int64,
    n_label: *int64,      // per node: char* (als int64), 0 = geen label
    adjf: *int64,         // per node: eerste out-edge id (1-based, 0 = geen)
    adjr: *int64,         // per node: eerste in-edge id (1-based, 0 = geen)
    e_src: *int64,
    e_dst: *int64,
    e_weight: *int64,
    e_label: *int64,      // per edge: char* label (als int64), 0 = geen
    e_next_out: *int64,
    e_next_in: *int64,
}

// ========================================
// ARRAY HELPERS (byte-offset pattern, codegen-veilig)
// ========================================

fn graph_arr_get(arr: *int64, idx: int64) -> int64 {
    let p: *int64 = ndb_ptr_add_bytes(arr, idx * 8) as *int64
    return p[0]
}

fn graph_arr_set(arr: *int64, idx: int64, val: int64) -> void {
    let p: *int64 = ndb_ptr_add_bytes(arr, idx * 8) as *int64
    p[0] = val
}

// Groei array naar new_cap: kopieer old_cap waarden, vul rest met fill.
// Bij alloc-fout: return oude array (caller checkt null en wijzigt cap niet).
fn graph_arr_grow(old: *int64, old_cap: int64, new_cap: int64, fill: int64) -> *int64 {
    let new_arr: *int64 = noodle_alloc(new_cap * 8) as *int64
    if new_arr == null_ptr() {
        return old
    }
    let i: int64 = 0
    while i < old_cap {
        graph_arr_set(new_arr, i, graph_arr_get(old, i))
        i = i + 1
    }
    i = old_cap
    while i < new_cap {
        graph_arr_set(new_arr, i, fill)
        i = i + 1
    }
    noodle_free(old as int64)
    return new_arr
}

// ========================================
// LIFECYCLE
// ========================================

let GRAPH_INIT_CAP: int64 = 8

pub fn graph_create() -> int64 {
    let gr: *Graph = noodle_alloc(sizeof(Graph)) as *Graph
    if gr == null_ptr() {
        return 0
    }
    gr.num_nodes = 0
    gr.num_edges = 0
    gr.node_cap = GRAPH_INIT_CAP
    gr.edge_cap = GRAPH_INIT_CAP
    gr.n_label = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.adjf = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.adjr = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.e_src = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.e_dst = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.e_weight = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.e_label = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.e_next_out = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    gr.e_next_in = noodle_alloc(GRAPH_INIT_CAP * 8) as *int64
    if gr.n_label == null_ptr() { return 0 }
    if gr.adjf == null_ptr() { return 0 }
    if gr.adjr == null_ptr() { return 0 }
    if gr.e_src == null_ptr() { return 0 }
    if gr.e_dst == null_ptr() { return 0 }
    if gr.e_weight == null_ptr() { return 0 }
    if gr.e_label == null_ptr() { return 0 }
    if gr.e_next_out == null_ptr() { return 0 }
    if gr.e_next_in == null_ptr() { return 0 }
    let i: int64 = 0
    while i < GRAPH_INIT_CAP {
        graph_arr_set(gr.n_label, i, 0)
        graph_arr_set(gr.adjf, i, 0)
        graph_arr_set(gr.adjr, i, 0)
        i = i + 1
    }
    return gr as int64
}

pub fn graph_free(g: int64) -> void {
    if g == 0 {
        return
    }
    let gr: *Graph = g as *Graph
    let i: int64 = 0
    while i < gr.num_nodes {
        let lbl: int64 = graph_arr_get(gr.n_label, i)
        if lbl != 0 {
            noodle_free(lbl)
        }
        i = i + 1
    }
    i = 0
    while i < gr.num_edges {
        let lbl2: int64 = graph_arr_get(gr.e_label, i)
        if lbl2 != 0 {
            noodle_free(lbl2)
        }
        i = i + 1
    }
    noodle_free(gr.n_label as int64)
    noodle_free(gr.adjf as int64)
    noodle_free(gr.adjr as int64)
    noodle_free(gr.e_src as int64)
    noodle_free(gr.e_dst as int64)
    noodle_free(gr.e_weight as int64)
    noodle_free(gr.e_label as int64)
    noodle_free(gr.e_next_out as int64)
    noodle_free(gr.e_next_in as int64)
    noodle_free(g)
}

// ========================================
// MUTATIES
// ========================================

// Voeg node toe met label (mag null_ptr() zijn). Return node id (1-based).
pub fn graph_add_node(g: int64, label: *int8) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if gr.num_nodes >= gr.node_cap {
        let new_cap: int64 = gr.node_cap * 2
        let grown1: *int64 = graph_arr_grow(gr.n_label, gr.node_cap, new_cap, 0)
        let grown2: *int64 = graph_arr_grow(gr.adjf, gr.node_cap, new_cap, 0)
        let grown3: *int64 = graph_arr_grow(gr.adjr, gr.node_cap, new_cap, 0)
        if grown1 == null_ptr() || grown2 == null_ptr() || grown3 == null_ptr() {
            return 0
        }
        gr.n_label = grown1
        gr.adjf = grown2
        gr.adjr = grown3
        gr.node_cap = new_cap
    }
    let idx: int64 = gr.num_nodes
    if label != null_ptr() {
        graph_arr_set(gr.n_label, idx, string_dup_len(label, nc_strlen(label)) as int64)
    } else {
        graph_arr_set(gr.n_label, idx, 0)
    }
    graph_arr_set(gr.adjf, idx, 0)
    graph_arr_set(gr.adjr, idx, 0)
    gr.num_nodes = gr.num_nodes + 1
    return idx + 1
}

// Voeg directed edge toe. Return edge id (1-based), 0 = fout.
pub fn graph_add_edge(g: int64, src: int64, dst: int64, label: *int8, weight: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if src < 1 || dst < 1 || src > gr.num_nodes || dst > gr.num_nodes {
        return 0
    }
    if gr.num_edges >= gr.edge_cap {
        let new_cap: int64 = gr.edge_cap * 2
        let g1: *int64 = graph_arr_grow(gr.e_src, gr.edge_cap, new_cap, 0)
        let g2: *int64 = graph_arr_grow(gr.e_dst, gr.edge_cap, new_cap, 0)
        let g3: *int64 = graph_arr_grow(gr.e_weight, gr.edge_cap, new_cap, 0)
        let g4: *int64 = graph_arr_grow(gr.e_label, gr.edge_cap, new_cap, 0)
        let g5: *int64 = graph_arr_grow(gr.e_next_out, gr.edge_cap, new_cap, 0)
        let g6: *int64 = graph_arr_grow(gr.e_next_in, gr.edge_cap, new_cap, 0)
        if g1 == null_ptr() || g2 == null_ptr() || g3 == null_ptr() {
            return 0
        }
        if g4 == null_ptr() || g5 == null_ptr() || g6 == null_ptr() {
            return 0
        }
        gr.e_src = g1
        gr.e_dst = g2
        gr.e_weight = g3
        gr.e_label = g4
        gr.e_next_out = g5
        gr.e_next_in = g6
        gr.edge_cap = new_cap
    }
    let idx: int64 = gr.num_edges
    graph_arr_set(gr.e_src, idx, src)
    graph_arr_set(gr.e_dst, idx, dst)
    graph_arr_set(gr.e_weight, idx, weight)
    if label != null_ptr() {
        graph_arr_set(gr.e_label, idx, string_dup_len(label, nc_strlen(label)) as int64)
    } else {
        graph_arr_set(gr.e_label, idx, 0)
    }
    let sidx: int64 = src - 1
    let didx: int64 = dst - 1
    graph_arr_set(gr.e_next_out, idx, graph_arr_get(gr.adjf, sidx))
    graph_arr_set(gr.adjf, sidx, idx + 1)
    graph_arr_set(gr.e_next_in, idx, graph_arr_get(gr.adjr, didx))
    graph_arr_set(gr.adjr, didx, idx + 1)
    gr.num_edges = gr.num_edges + 1
    return idx + 1
}

// ========================================
// INTROSPECTIE
// ========================================

pub fn graph_num_nodes(g: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    return gr.num_nodes
}

pub fn graph_num_edges(g: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    return gr.num_edges
}

pub fn graph_out_degree(g: int64, node: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if node < 1 || node > gr.num_nodes {
        return 0
    }
    let cnt: int64 = 0
    let e: int64 = graph_arr_get(gr.adjf, node - 1)
    while e != 0 {
        cnt = cnt + 1
        e = graph_arr_get(gr.e_next_out, e - 1)
    }
    return cnt
}

pub fn graph_in_degree(g: int64, node: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if node < 1 || node > gr.num_nodes {
        return 0
    }
    let cnt: int64 = 0
    let e: int64 = graph_arr_get(gr.adjr, node - 1)
    while e != 0 {
        cnt = cnt + 1
        e = graph_arr_get(gr.e_next_in, e - 1)
    }
    return cnt
}

// Schrijf neighbor node ids (via out-edges) naar out_ids. Return aantal.
pub fn graph_neighbors(g: int64, node: int64, out_ids: *int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if node < 1 || node > gr.num_nodes {
        return 0
    }
    let cnt: int64 = 0
    let e: int64 = graph_arr_get(gr.adjf, node - 1)
    while e != 0 {
        let nb: int64 = graph_arr_get(gr.e_dst, e - 1)
        graph_arr_set(out_ids, cnt, nb)
        cnt = cnt + 1
        e = graph_arr_get(gr.e_next_out, e - 1)
    }
    return cnt
}

pub fn graph_edge_weight(g: int64, edge: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if edge < 1 || edge > gr.num_edges {
        return 0
    }
    return graph_arr_get(gr.e_weight, edge - 1)
}

pub fn graph_edge_src(g: int64, edge: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if edge < 1 || edge > gr.num_edges {
        return 0
    }
    return graph_arr_get(gr.e_src, edge - 1)
}

pub fn graph_edge_dst(g: int64, edge: int64) -> int64 {
    if g == 0 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if edge < 1 || edge > gr.num_edges {
        return 0
    }
    return graph_arr_get(gr.e_dst, edge - 1)
}

// ========================================
// TRAVERSALS (BFS + Dijkstra)
// ========================================

// BFS reachability: 1 als pad src->dst bestaat, anders 0. Zelf = 1.
pub fn graph_reach(g: int64, src: int64, dst: int64) -> int64 {
    if g == 0 || src < 1 || dst < 1 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if src > gr.num_nodes || dst > gr.num_nodes {
        return 0
    }
    if src == dst {
        return 1
    }
    let n: int64 = gr.num_nodes
    let visited: *int64 = noodle_alloc(n * 8) as *int64
    let queue: *int64 = noodle_alloc(n * 8) as *int64
    if visited == null_ptr() || queue == null_ptr() {
        if visited != null_ptr() {
            noodle_free(visited as int64)
        }
        if queue != null_ptr() {
            noodle_free(queue as int64)
        }
        return 0
    }
    let i: int64 = 0
    while i < n {
        graph_arr_set(visited, i, 0)
        i = i + 1
    }
    let qh: int64 = 0
    let qt: int64 = 0
    graph_arr_set(queue, qt, src)
    qt = qt + 1
    graph_arr_set(visited, src - 1, 1)
    let found: int64 = 0
    while qh < qt {
        let cur: int64 = graph_arr_get(queue, qh)
        qh = qh + 1
        let e: int64 = graph_arr_get(gr.adjf, cur - 1)
        while e != 0 {
            let nb: int64 = graph_arr_get(gr.e_dst, e - 1)
            if nb == dst {
                found = 1
            } else {
                if graph_arr_get(visited, nb - 1) == 0 {
                    graph_arr_set(visited, nb - 1, 1)
                    graph_arr_set(queue, qt, nb)
                    qt = qt + 1
                }
            }
            if found == 1 {
                e = 0
            } else {
                e = graph_arr_get(gr.e_next_out, e - 1)
            }
        }
        if found == 1 {
            qh = qt
        }
    }
    noodle_free(visited as int64)
    noodle_free(queue as int64)
    return found
}

// DFS reachability (iteratief, expliciete stack): 1 als pad src->dst bestaat.
pub fn graph_dfs_reach(g: int64, src: int64, dst: int64) -> int64 {
    if g == 0 || src < 1 || dst < 1 {
        return 0
    }
    let gr: *Graph = g as *Graph
    if src > gr.num_nodes || dst > gr.num_nodes {
        return 0
    }
    if src == dst {
        return 1
    }
    let n: int64 = gr.num_nodes
    let visited: *int64 = noodle_alloc(n * 8) as *int64
    let stack: *int64 = noodle_alloc(n * 8) as *int64
    if visited == null_ptr() || stack == null_ptr() {
        if visited != null_ptr() {
            noodle_free(visited as int64)
        }
        if stack != null_ptr() {
            noodle_free(stack as int64)
        }
        return 0
    }
    let i: int64 = 0
    while i < n {
        graph_arr_set(visited, i, 0)
        i = i + 1
    }
    let sp: int64 = 0
    graph_arr_set(stack, sp, src)
    sp = sp + 1
    graph_arr_set(visited, src - 1, 1)
    let found: int64 = 0
    while sp > 0 {
        let cur: int64 = graph_arr_get(stack, sp - 1)
        sp = sp - 1
        let e: int64 = graph_arr_get(gr.adjf, cur - 1)
        while e != 0 {
            let nb: int64 = graph_arr_get(gr.e_dst, e - 1)
            if nb == dst {
                found = 1
            } else {
                if graph_arr_get(visited, nb - 1) == 0 {
                    graph_arr_set(visited, nb - 1, 1)
                    graph_arr_set(stack, sp, nb)
                    sp = sp + 1
                }
            }
            if found == 1 {
                e = 0
            } else {
                e = graph_arr_get(gr.e_next_out, e - 1)
            }
        }
        if found == 1 {
            sp = 0
        }
    }
    noodle_free(visited as int64)
    noodle_free(stack as int64)
    return found
}

// Pad-reconstructie helper: schrijf pad src..dst (via prev) naar out_path.
// Return pad-lengte in nodes, of -1 bij alloc-fout.
fn graph_write_path(src: int64, dst: int64, prev: *int64, out_path: *int64, n: int64) -> int64 {
    let tmp: *int64 = noodle_alloc(n * 8) as *int64
    if tmp == null_ptr() {
        return -1
    }
    let plen: int64 = 0
    let cur: int64 = dst
    while cur != 0 {
        graph_arr_set(tmp, plen, cur)
        plen = plen + 1
        if cur == src {
            cur = 0
        } else {
            cur = graph_arr_get(prev, cur - 1)
        }
    }
    let j: int64 = 0
    while j < plen {
        graph_arr_set(out_path, j, graph_arr_get(tmp, plen - 1 - j))
        j = j + 1
    }
    noodle_free(tmp as int64)
    return plen
}

// Unweighted shortest path (BFS + prev). Return pad-lengte in nodes, -1 = geen pad.
pub fn graph_shortest_path(g: int64, src: int64, dst: int64, out_path: *int64) -> int64 {
    if g == 0 || src < 1 || dst < 1 {
        return -1
    }
    let gr: *Graph = g as *Graph
    if src > gr.num_nodes || dst > gr.num_nodes {
        return -1
    }
    if src == dst {
        graph_arr_set(out_path, 0, src)
        return 1
    }
    let n: int64 = gr.num_nodes
    let visited: *int64 = noodle_alloc(n * 8) as *int64
    let queue: *int64 = noodle_alloc(n * 8) as *int64
    let prev: *int64 = noodle_alloc(n * 8) as *int64
    if visited == null_ptr() || queue == null_ptr() || prev == null_ptr() {
        if visited != null_ptr() {
            noodle_free(visited as int64)
        }
        if queue != null_ptr() {
            noodle_free(queue as int64)
        }
        if prev != null_ptr() {
            noodle_free(prev as int64)
        }
        return -1
    }
    let i: int64 = 0
    while i < n {
        graph_arr_set(visited, i, 0)
        graph_arr_set(prev, i, 0)
        i = i + 1
    }
    let qh: int64 = 0
    let qt: int64 = 0
    graph_arr_set(queue, qt, src)
    qt = qt + 1
    graph_arr_set(visited, src - 1, 1)
    let found: int64 = 0
    while qh < qt {
        let cur: int64 = graph_arr_get(queue, qh)
        qh = qh + 1
        let e: int64 = graph_arr_get(gr.adjf, cur - 1)
        while e != 0 {
            let nb: int64 = graph_arr_get(gr.e_dst, e - 1)
            if graph_arr_get(visited, nb - 1) == 0 {
                graph_arr_set(visited, nb - 1, 1)
                graph_arr_set(prev, nb - 1, cur)
                if nb == dst {
                    found = 1
                } else {
                    graph_arr_set(queue, qt, nb)
                    qt = qt + 1
                }
            }
            if found == 1 {
                e = 0
            } else {
                e = graph_arr_get(gr.e_next_out, e - 1)
            }
        }
        if found == 1 {
            qh = qt
        }
    }
    let result: int64 = -1
    if found == 1 {
        result = graph_write_path(src, dst, prev, out_path, n)
    }
    noodle_free(visited as int64)
    noodle_free(queue as int64)
    noodle_free(prev as int64)
    return result
}

// Dijkstra (niet-negatieve gewichten). Return totale kosten, -1 = geen pad.
pub fn graph_dijkstra(g: int64, src: int64, dst: int64, out_path: *int64) -> int64 {
    if g == 0 || src < 1 || dst < 1 {
        return -1
    }
    let gr: *Graph = g as *Graph
    if src > gr.num_nodes || dst > gr.num_nodes {
        return -1
    }
    if src == dst {
        graph_arr_set(out_path, 0, src)
        return 0
    }
    let n: int64 = gr.num_nodes
    let INF: int64 = 9223372036854775807
    let dist: *int64 = noodle_alloc(n * 8) as *int64
    let prev: *int64 = noodle_alloc(n * 8) as *int64
    let done: *int64 = noodle_alloc(n * 8) as *int64
    if dist == null_ptr() || prev == null_ptr() || done == null_ptr() {
        if dist != null_ptr() {
            noodle_free(dist as int64)
        }
        if prev != null_ptr() {
            noodle_free(prev as int64)
        }
        if done != null_ptr() {
            noodle_free(done as int64)
        }
        return -1
    }
    let i: int64 = 0
    while i < n {
        graph_arr_set(dist, i, INF)
        graph_arr_set(prev, i, 0)
        graph_arr_set(done, i, 0)
        i = i + 1
    }
    graph_arr_set(dist, src - 1, 0)
    let processed: int64 = 0
    let stop: int64 = 0
    while processed < n {
        if stop == 0 {
            let best: int64 = -1
            let best_dist: int64 = INF
            let k: int64 = 0
            while k < n {
                if graph_arr_get(done, k) == 0 {
                    let d: int64 = graph_arr_get(dist, k)
                    if d < best_dist {
                        best_dist = d
                        best = k
                    }
                }
                k = k + 1
            }
            if best == -1 {
                stop = 1
            } else {
                graph_arr_set(done, best, 1)
                if best == dst - 1 {
                    stop = 1
                } else {
                    let e: int64 = graph_arr_get(gr.adjf, best)
                    while e != 0 {
                        let nb: int64 = graph_arr_get(gr.e_dst, e - 1)
                        let w: int64 = graph_arr_get(gr.e_weight, e - 1)
                        let nd: int64 = best_dist + w
                        if nd < graph_arr_get(dist, nb - 1) {
                            graph_arr_set(dist, nb - 1, nd)
                            graph_arr_set(prev, nb - 1, best + 1)
                        }
                        e = graph_arr_get(gr.e_next_out, e - 1)
                    }
                }
            }
        }
        processed = processed + 1
    }
    let result: int64 = -1
    if graph_arr_get(dist, dst - 1) < INF {
        let plen: int64 = graph_write_path(src, dst, prev, out_path, n)
        if plen >= 0 {
            result = graph_arr_get(dist, dst - 1)
        }
    }
    noodle_free(dist as int64)
    noodle_free(prev as int64)
    noodle_free(done as int64)
    return result
}
