// ============================================================================
// noodledb_hnsw.nc — internal-ref: HNSW-vector-index gekoppeld aan SQL VECTOR-type.
//
// DOEL (ticket): ANN-query via HNSW i.p.v. brute-force scan.
//   - CREATE INDEX ... USING hnsw op VECTOR-kolom (SQL-DDL)
//   - recall@10 >= 0.95 op 10K vectoren, latency < 10ms
//   - incrementele vector-insert (geen full rebuild per insert)
//   - NC-native, geen C-helpers (acceptatie-eis + NDB-REGEL)
//
// Referentie: noodle-core/src/noodledb_v2/noodledb_v2_phase4.c (C, float).
// Dit is een volledige NC-port op de SQL-engine-contracten:
//   - vector = f64[] in SqlRow.data[col] (int64-cel = vec-ptr; dim op ptr-8;
//     layout zie noodledb_vector.c — ptr wijst naar de doubles)
//   - metric = 1 - cosine-similarity (afstand in [0,2]) —zelfde metriek als
//     het bestaande similarity()/cosine()-KNN-pad (internal-ref), zodat HNSW-top-k
//     dezelfde rangschikking geeft als brute-force (approximatief in DEKKING,
//     niet in metriek).
//   - node-id = index in per-index arrays; nodes_[i] = row-ptr. De executor
//     levert alleen row-ptrs; de index leent de vectoren (row-owned).
//
// Geheugen-layout per index (internal-ref parallel-array idioom):
//   nodes/vecs/levels/nlinks  : per node (groei ×2)
//   per-node link-array (nlinks[i]): [M0 slots laag 0][M slots laag 1]...
//     slot-waarde: node-id of -1 (leeg); count = scan tot eerste -1
//   vis_gen + vis_gen_ctr     : generation-markers (O(1) reset per search;
//     geen memset — 10K-insert build blijft O(n log n), niet O(n^2))
//
// Determinisme: splitmix64 PRNG, seed vast (42) — reproduceerbare graphs.
// ============================================================================

// ---- runtime primitieven (ndb_fast_stubs.c / noodledb_sql.nc) ----
extern fn noodle_alloc(size: int64) -> int64
extern fn noodle_free(p: int64)
extern fn ndb_ptr_add_bytes(base: int64, off: int64) -> int64
extern fn string_n_equals(a: *int8, b: *int8, len: int64) -> int64
extern fn string_dup_len(src: *int8, len: int64) -> *int8

// ---- f64-stubs (ndb_fast_stubs.c; internal-ref ABI: raw IEEE754-bits) ----
extern fn ndb_fadd(a: int64, b: int64) -> int64
extern fn ndb_fmul(a: int64, b: int64) -> int64
extern fn ndb_fdiv(a: int64, b: int64) -> int64
extern fn ndb_fsqrt(a: int64) -> int64
extern fn ndb_i64_to_f64(v: int64) -> int64
extern fn ndb_i64_to_f64_cmp(a: int64, b: int64) -> int64

// ---- vector-runtime (noodledb_vector.c) ----
extern fn ndb_vec_dim(vec_ptr: int64) -> int64

// ---- MVCC (executor export) ----
extern fn ndb_mvcc_is_visible(row: int64, snapshot_id: int64) -> int64

// ---- flat-array primitieven (executor/ndb_fast_stubs) ----
extern fn ndb_flat_get(arr: int64, idx: int64) -> int64
extern fn ndb_flat_set(arr: int64, idx: int64, val: int64) -> void

type HnswIdx = struct {
    table_ptr: int64,       // registry-key 1 (*SqlTable)
    col_idx: int64,         // registry-key 2
    idx_name: int64,        // eigenaar (string_dup_len) — 0 = naamloos
    idx_name_len: int64,
    dim: int64,             // vast bij eerste vector; afwijkende dims worden overgeslagen
    M: int64,               // max buren per node op laag > 0
    M0: int64,              // max buren op laag 0 (= 2*M)
    ef_construction: int64,
    ef_search: int64,
    nodes: int64,           // row-ptr per node-id
    vecs: int64,            // vec-ptr per node-id (geleend van de rij)
    levels: int64,          // top-level per node-id
    nlinks: int64,          // per node-id: link-array ptr
    num_nodes: int64,
    cap: int64,
    entry: int64,           // node-id entry-punt
    max_level: int64,
    active: int64,
    rng_state: int64,       // splitmix64 state
    vis_gen: int64,         // generation-marker array (per node-id)
    vis_gen_ctr: int64,     // huidige generation
    inserts: int64,         // diagnostic: aantal inserts
    skips: int64,           // diagnostic: NULL/dim-mix skips
    queries: int64          // diagnostic: zoekacties via HNSW (routerings-bewijs)
}

let G_HNSW_INITCAP: int64 = 64
let g_hnsw_idx: int64 = 0      // *HnswIdx-array
let g_hnsw_n: int64 = 0
let g_hnsw_cap: int64 = 0

// ----------------------------------------------------------------------------
// Deterministische PRNG: splitmix64 → [0, 2^62)
// ----------------------------------------------------------------------------

fn ndb579_rand_next(st: *int64) -> int64 {
    st[0] = st[0] + 0x9E3779B97F4A7C15
    let z: int64 = st[0]
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ^ (z >> 27)) * 0x94D049BB133111EB
    z = z ^ (z >> 31)
    if z < 0 { z = 0 - z }
    return z
}

// Random level met p = 0.36 per laag (phase4: mL = 1/ln(16) ≈ 0.36),
// afgekapt op 16 lagen. p36 = round(0.36 * 2^62).
fn ndb579_random_level(st: *int64) -> int64 {
    let lvl: int64 = 0
    let max_l: int64 = 16
    let p36: int64 = 1660206966633859686
    while lvl < max_l {
        let u: int64 = ndb579_rand_next(st)
        if u >= p36 { return lvl }
        lvl = lvl + 1
    }
    return lvl
}

// ----------------------------------------------------------------------------
// f64-hulpjes (raw bits)
// ----------------------------------------------------------------------------

// f64-element i uit vector (ptr → doubles)
fn ndb579_vget(vec: int64, i: int64) -> int64 {
    let p: *int64 = ndb_ptr_add_bytes(vec, i * 8) as *int64
    return p[0]
}

// cosine-AFSTAND = 1 - dot/(|a||b|) als f64-bits. Null-norm → 2.0 (max).
fn ndb579_cos_dist(a: int64, b: int64, dim: int64) -> int64 {
    let dot: int64 = 0
    let na: int64 = 0
    let nb: int64 = 0
    let i: int64 = 0
    while i < dim {
        let av: int64 = ndb579_vget(a, i)
        let bv: int64 = ndb579_vget(b, i)
        dot = ndb_fadd(dot, ndb_fmul(av, bv))
        na = ndb_fadd(na, ndb_fmul(av, av))
        nb = ndb_fadd(nb, ndb_fmul(bv, bv))
        i = i + 1
    }
    let denom: int64 = ndb_fmul(ndb_fsqrt(na), ndb_fsqrt(nb))
    if ndb_i64_to_f64_cmp(denom, 0) == 0 { return ndb_i64_to_f64(2) }
    return ndb_fsub(ndb_i64_to_f64(1), ndb_fdiv(dot, denom))
}

// ----------------------------------------------------------------------------
// Link-array helpers (per node: [M0 slots l0][M slots l1]...)
// ----------------------------------------------------------------------------

fn ndb579_link_base(M0: int64, M: int64, lvl: int64) -> int64 {
    if lvl == 0 { return 0 }
    return M0 + (lvl - 1) * M
}

// aantal geldige buren van node op laag lvl (scan tot -1)
fn ndb579_ncount(ix: *HnswIdx, node: int64, lvl: int64) -> int64 {
    let links: int64 = ndb_flat_get(ix.nlinks, node)
    if links == 0 { return 0 }
    let nlv: int64 = ndb_flat_get(ix.levels, node)
    if lvl > nlv { return 0 }
    let base: int64 = ndb579_link_base(ix.M0, ix.M, lvl)
    let width: int64 = ix.M0
    if lvl > 0 { width = ix.M }
    let n: int64 = 0
    while n < width {
        if ndb_flat_get(links, base + n) == 0 - 1 { return n }
        n = n + 1
    }
    return n
}

fn ndb579_link_get(ix: *HnswIdx, node: int64, lvl: int64, slot: int64) -> int64 {
    let links: int64 = ndb_flat_get(ix.nlinks, node)
    if links == 0 { return 0 - 1 }
    let base: int64 = ndb579_link_base(ix.M0, ix.M, lvl)
    return ndb_flat_get(links, base + slot)
}

fn ndb579_link_set(ix: *HnswIdx, node: int64, lvl: int64, slot: int64, val: int64) -> void {
    let links: int64 = ndb_flat_get(ix.nlinks, node)
    if links == 0 { return }
    let base: int64 = ndb579_link_base(ix.M0, ix.M, lvl)
    ndb_flat_set(links, base + slot, val)
}

// buur toevoegen aan node op laag lvl indien ruimte; anders evict de verste
// als de nieuwe dichter bij node ligt (keep-closest, phase4-semantiek).
// new_dist = afstand(new_node, node-vector) als bits. Retourneert 1 = link gelegd.
fn ndb579_link_add(ix: *HnswIdx, node: int64, lvl: int64, new_node: int64, new_dist: int64) -> int64 {
    let n: int64 = ndb579_ncount(ix, node, lvl)
    let width: int64 = ix.M0
    if lvl > 0 { width = ix.M }
    // dubbel-link voorkomen
    let q: int64 = 0
    while q < n {
        if ndb579_link_get(ix, node, lvl, q) == new_node { return 0 }
        q = q + 1
    }
    if n < width {
        ndb579_link_set(ix, node, lvl, n, new_node)
        return 1
    }
    // vol: verste buur zoeken
    let nvec: int64 = ndb_flat_get(ix.vecs, node)
    let worst_slot: int64 = 0
    let worst_d: int64 = ndb579_cos_dist(nvec, ndb_flat_get(ix.vecs, ndb579_link_get(ix, node, lvl, 0)), ix.dim)
    let s: int64 = 1
    while s < width {
        let cand: int64 = ndb579_link_get(ix, node, lvl, s)
        let cd: int64 = ndb579_cos_dist(nvec, ndb_flat_get(ix.vecs, cand), ix.dim)
        if ndb_i64_to_f64_cmp(cd, worst_d) > 0 {
            worst_d = cd
            worst_slot = s
        }
        s = s + 1
    }
    if ndb_i64_to_f64_cmp(new_dist, worst_d) < 0 {
        ndb579_link_set(ix, node, lvl, worst_slot, new_node)
        return 1
    }
    return 0
}

// ----------------------------------------------------------------------------
// Visited-markers (generation)
// ----------------------------------------------------------------------------

fn ndb579_vis_check(ix: *HnswIdx, node: int64) -> int64 {
    if ndb_flat_get(ix.vis_gen, node) == ix.vis_gen_ctr { return 1 }
    return 0
}

fn ndb579_vis_mark(ix: *HnswIdx, node: int64) -> void {
    ndb_flat_set(ix.vis_gen, node, ix.vis_gen_ctr)
}

// ----------------------------------------------------------------------------
// Beam-search op één laag. Vult res (pairs [dist_bits, node]) gesorteerd
// oplopend, tot max res_max entries. Retourneert aantal resultaten.
// Candidaten blijven beperkt tot ef entries (bounded beam).
// ----------------------------------------------------------------------------

fn ndb579_search_layer(ix: *HnswIdx, qvec: int64, eps: int64, ep_dists: int64, lvl: int64,
                       ef: int64, res: int64, res_max: int64,
                       cand: int64) -> int64 {
    ix.vis_gen_ctr = ix.vis_gen_ctr + 1
    let ncand: int64 = 1
    let nres: int64 = 0
    ndb_flat_set(cand, 0, ep_dists)
    ndb_flat_set(cand, 1, eps)
    ndb579_vis_mark(ix, eps)
    while ncand > 0 {
        // dichtstbijzijnde kandidaat kiezen (lineaire scan; ef <= 256)
        let bi: int64 = 0
        let bd: int64 = ndb_flat_get(cand, 0)
        let i: int64 = 1
        while i < ncand {
            if ndb_i64_to_f64_cmp(ndb_flat_get(cand, i * 2), bd) < 0 {
                bd = ndb_flat_get(cand, i * 2)
                bi = i
            }
            i = i + 1
        }
        let cnode: int64 = ndb_flat_get(cand, bi * 2 + 1)
        // swap-remove uit cand
        ndb_flat_set(cand, bi * 2, ndb_flat_get(cand, (ncand - 1) * 2))
        ndb_flat_set(cand, bi * 2 + 1, ndb_flat_get(cand, (ncand - 1) * 2 + 1))
        ncand = ncand - 1
        // opnemen in res als binnen beam
        let take: int64 = 0
        if nres < res_max {
            take = 1
        } else {
            if nres > 0 {
                if ndb_i64_to_f64_cmp(bd, ndb_flat_get(res, (nres - 1) * 2)) < 0 { take = 1 }
            }
        }
        if take == 1 {
            // gesorteerde insert in res
            let pos: int64 = nres
            while pos > 0 {
                if ndb_i64_to_f64_cmp(ndb_flat_get(res, (pos - 1) * 2), bd) <= 0 { break }
                ndb_flat_set(res, pos * 2, ndb_flat_get(res, (pos - 1) * 2))
                ndb_flat_set(res, pos * 2 + 1, ndb_flat_get(res, (pos - 1) * 2 + 1))
                pos = pos - 1
            }
            ndb_flat_set(res, pos * 2, bd)
            ndb_flat_set(res, pos * 2 + 1, cnode)
            if nres < res_max { nres = nres + 1 }
            // buren expanderen
            let nb: int64 = ndb579_ncount(ix, cnode, lvl)
            let k: int64 = 0
            while k < nb {
                let nn2: int64 = ndb579_link_get(ix, cnode, lvl, k)
                if nn2 >= 0 {
                    if ndb579_vis_check(ix, nn2) == 0 {
                        ndb579_vis_mark(ix, nn2)
                        let dd: int64 = ndb579_cos_dist(ndb_flat_get(ix.vecs, nn2), qvec, ix.dim)
                        if ncand < ef {
                            ndb_flat_set(cand, ncand * 2, dd)
                            ndb_flat_set(cand, ncand * 2 + 1, nn2)
                            ncand = ncand + 1
                        }
                    }
                }
                k = k + 1
            }
        }
    }
    return nres
}

// ----------------------------------------------------------------------------
// INSERT — incrementeel (geen full rebuild)
// ----------------------------------------------------------------------------

fn ndb579_grow(ix: *HnswIdx, newcap_in: int64) -> int64 {
    let newcap: int64 = newcap_in
    if newcap < 16 { newcap = 16 }
    let nn: int64 = noodle_alloc(newcap * 8)
    let nv: int64 = noodle_alloc(newcap * 8)
    let nl: int64 = noodle_alloc(newcap * 8)
    let nln: int64 = noodle_alloc(newcap * 8)
    let nvg: int64 = noodle_alloc(newcap * 8)
    if nn == 0 || nv == 0 || nl == 0 || nln == 0 || nvg == 0 { return 0 }
    let i: int64 = 0
    while i < ix.num_nodes {
        ndb_flat_set(nn, i, ndb_flat_get(ix.nodes, i))
        ndb_flat_set(nv, i, ndb_flat_get(ix.vecs, i))
        ndb_flat_set(nl, i, ndb_flat_get(ix.levels, i))
        ndb_flat_set(nln, i, ndb_flat_get(ix.nlinks, i))
        ndb_flat_set(nvg, i, ndb_flat_get(ix.vis_gen, i))
        i = i + 1
    }
    // nieuwe slots nul
    while i < newcap {
        ndb_flat_set(nn, i, 0)
        ndb_flat_set(nv, i, 0)
        ndb_flat_set(nl, i, 0)
        ndb_flat_set(nln, i, 0)
        ndb_flat_set(nvg, i, 0)
        i = i + 1
    }
    noodle_free(ix.nodes)
    noodle_free(ix.vecs)
    noodle_free(ix.levels)
    noodle_free(ix.nlinks)
    noodle_free(ix.vis_gen)
    ix.nodes = nn
    ix.vecs = nv
    ix.levels = nl
    ix.nlinks = nln
    ix.vis_gen = nvg
    ix.cap = newcap
    return 1
}

// Voeg rij+vector toe. Retourneert node-id >= 0, of -1 = fout/skip.
fn ndb579_insert(ix: *HnswIdx, row_ptr: int64, vec_ptr: int64) -> int64 {
    if vec_ptr == 0 { ix.skips = ix.skips + 1; return 0 - 1 }
    let vd: int64 = ndb_vec_dim(vec_ptr)
    if vd < 1 { ix.skips = ix.skips + 1; return 0 - 1 }
    if ix.num_nodes == 0 {
        ix.dim = vd
    } else {
        if vd != ix.dim { ix.skips = ix.skips + 1; return 0 - 1 }
    }
    if ix.num_nodes >= ix.cap {
        let nc: int64 = ix.cap * 2
        if ndb579_grow(ix, nc) == 0 { return 0 - 1 }
    }
    let id: int64 = ix.num_nodes
    let lvl: int64 = ndb579_random_level(&ix.rng_state)
    let slots: int64 = ix.M0 + lvl * ix.M
    let links: int64 = noodle_alloc(slots * 8)
    if links == 0 { return 0 - 1 }
    let z: int64 = 0
    while z < slots {
        ndb_flat_set(links, z, 0 - 1)
        z = z + 1
    }
    ndb_flat_set(ix.nodes, id, row_ptr)
    ndb_flat_set(ix.vecs, id, vec_ptr)
    ndb_flat_set(ix.levels, id, lvl)
    ndb_flat_set(ix.nlinks, id, links)
    ndb_flat_set(ix.vis_gen, id, 0)
    ix.num_nodes = id + 1
    ix.inserts = ix.inserts + 1

    if ix.num_nodes == 1 {
        ix.entry = id
        ix.max_level = lvl
        return id
    }

    // scratch arrays voor connect
    let ef: int64 = ix.ef_construction
    let cand: int64 = noodle_alloc(ef * 2 * 8)
    let res: int64 = noodle_alloc(ef * 2 * 8)
    if cand == 0 || res == 0 {
        if cand != 0 { noodle_free(cand) }
        if res != 0 { noodle_free(res) }
        return id
    }

    // van entry greedy afdalen; verbinden op lagen <= lvl
    let ep: int64 = ix.entry
    let epd: int64 = ndb579_cos_dist(ndb_flat_get(ix.vecs, ep), vec_ptr, ix.dim)
    let lc: int64 = ix.max_level
    while lc >= 0 {
        // greedy naar dichtstbijzijnde buur op deze laag
        let improved: int64 = 1
        while improved == 1 {
            improved = 0
            let nb: int64 = ndb579_ncount(ix, ep, lc)
            let ci: int64 = 0
            while ci < nb {
                let candn: int64 = ndb579_link_get(ix, ep, lc, ci)
                if candn >= 0 {
                    let cd: int64 = ndb579_cos_dist(ndb_flat_get(ix.vecs, candn), vec_ptr, ix.dim)
                    if ndb_i64_to_f64_cmp(cd, epd) < 0 {
                        epd = cd
                        ep = candn
                        improved = 1
                    }
                }
                ci = ci + 1
            }
        }
        if lc <= lvl {
            let nres: int64 = ndb579_search_layer(ix, vec_ptr, ep, epd, lc, ef, res, ef, cand)
            ep = ndb_flat_get(res, 1)
            epd = ndb_flat_get(res, 0)
            // bidirectioneel verbinden met top-M resultaten
            let width: int64 = ix.M0
            if lc > 0 { width = ix.M }
            let lim: int64 = nres
            if lim > width { lim = width }
            let w: int64 = 0
            while w < lim {
                let tgt: int64 = ndb_flat_get(res, w * 2 + 1)
                let tgt_d: int64 = ndb_flat_get(res, w * 2)
                ndb579_link_set(ix, id, lc, w, tgt)
                // reverse-link tgt -> id met evict-op-afstand
                let tvec: int64 = ndb_flat_get(ix.vecs, tgt)
                let rev_d: int64 = ndb579_cos_dist(tvec, vec_ptr, ix.dim)
                ndb579_link_add(ix, tgt, lc, id, rev_d)
                w = w + 1
            }
        }
        lc = lc - 1
    }
    if lvl > ix.max_level {
        ix.max_level = lvl
        ix.entry = id
    }
    noodle_free(cand)
    noodle_free(res)
    return id
}

// ----------------------------------------------------------------------------
// SEARCH — top-k row-ptrs, beste eerst (oplopende afstand)
// ----------------------------------------------------------------------------

pub fn ndb579_search(ix: *HnswIdx, qvec: int64, k: int64, snapshot_id: int64, out_rows: int64) -> int64 {
    if ix.num_nodes == 0 { return 0 }
    ix.queries = ix.queries + 1
    if k <= 0 { return 0 }
    let ef: int64 = ix.ef_search
    if ef < k { ef = k }
    let cand: int64 = noodle_alloc(ef * 2 * 8)
    let res: int64 = noodle_alloc(ef * 2 * 8)
    if cand == 0 || res == 0 {
        if cand != 0 { noodle_free(cand) }
        if res != 0 { noodle_free(res) }
        return 0
    }
    // entry kan een onzichtbare rij zijn — zoek zichtbare start
    let ep: int64 = ix.entry
    let guard: int64 = 0
    while guard < ix.num_nodes {
        let rp: int64 = ndb_flat_get(ix.nodes, ep)
        if ndb_mvcc_is_visible(rp, snapshot_id) == 1 { break }
        ep = ep + 1
        if ep >= ix.num_nodes { ep = 0 }
        guard = guard + 1
    }
    let epd: int64 = ndb579_cos_dist(ndb_flat_get(ix.vecs, ep), qvec, ix.dim)
    let lc: int64 = ix.max_level
    while lc >= 1 {
        // greedy afdalen zonder resultaten te verzamelen
        let improved: int64 = 1
        while improved == 1 {
            improved = 0
            let nb: int64 = ndb579_ncount(ix, ep, lc)
            let ci: int64 = 0
            while ci < nb {
                let candn: int64 = ndb579_link_get(ix, ep, lc, ci)
                if candn >= 0 {
                    let cd: int64 = ndb579_cos_dist(ndb_flat_get(ix.vecs, candn), qvec, ix.dim)
                    if ndb_i64_to_f64_cmp(cd, epd) < 0 {
                        epd = cd
                        ep = candn
                        improved = 1
                    }
                }
                ci = ci + 1
            }
        }
        lc = lc - 1
    }
    // beam op laag 0
    let nres: int64 = ndb579_search_layer(ix, qvec, ep, epd, 0, ef, res, ef, cand)
    // MVCC-filter + top-k vullen
    let out_n: int64 = 0
    let r: int64 = 0
    while r < nres {
        if out_n >= k { break }
        let node: int64 = ndb_flat_get(res, r * 2 + 1)
        let rp2: int64 = ndb_flat_get(ix.nodes, node)
        if ndb_mvcc_is_visible(rp2, snapshot_id) == 1 {
            ndb_flat_set(out_rows, out_n, rp2)
            out_n = out_n + 1
        }
        r = r + 1
    }
    noodle_free(cand)
    noodle_free(res)
    return out_n
}

// ----------------------------------------------------------------------------
// Registry / SQL-hooks
// ----------------------------------------------------------------------------

fn ndb579_find(table_ptr: int64, col_idx: int64) -> *HnswIdx {
    if g_hnsw_idx == 0 { return null_ptr() as *HnswIdx }
    let i: int64 = 0
    while i < g_hnsw_n {
        let ix: *HnswIdx = (ndb_ptr_add_bytes(g_hnsw_idx, i * sizeof(HnswIdx))) as *HnswIdx
        if ix.active == 1 {
            if ix.table_ptr == table_ptr && ix.col_idx == col_idx {
                return ix
            }
        }
        i = i + 1
    }
    return null_ptr() as *HnswIdx
}

// executor-vriendelijke int64-handle variant
pub fn ndb579_find_active(table_ptr: int64, col_idx: int64) -> int64 {
    let ix: *HnswIdx = ndb579_find(table_ptr, col_idx)
    if ix == null_ptr() as *HnswIdx { return 0 }
    return ix as int64
}

fn ndb579_ensure_registry() -> int64 {
    if g_hnsw_idx != 0 { return 1 }
    g_hnsw_idx = noodle_alloc(G_HNSW_INITCAP * sizeof(HnswIdx))
    if g_hnsw_idx == 0 { return 0 }
    g_hnsw_cap = G_HNSW_INITCAP
    g_hnsw_n = 0
    let i: int64 = 0
    while i < g_hnsw_cap {
        let ix: *HnswIdx = (ndb_ptr_add_bytes(g_hnsw_idx, i * sizeof(HnswIdx))) as *HnswIdx
        ix.active = 0
        i = i + 1
    }
    return 1
}

// index-entry vrijgeven (link-arrays bevrijden; vectoren zijn row-owned)
fn ndb579_release(ix: *HnswIdx) -> void {
    let i: int64 = 0
    while i < ix.num_nodes {
        let ln: int64 = ndb_flat_get(ix.nlinks, i)
        if ln != 0 { noodle_free(ln) }
        i = i + 1
    }
    if ix.nodes != 0 { noodle_free(ix.nodes) }
    if ix.vecs != 0 { noodle_free(ix.vecs) }
    if ix.levels != 0 { noodle_free(ix.levels) }
    if ix.nlinks != 0 { noodle_free(ix.nlinks) }
    if ix.vis_gen != 0 { noodle_free(ix.vis_gen) }
    if ix.idx_name != 0 { noodle_free(ix.idx_name) }
    ix.nodes = 0
    ix.vecs = 0
    ix.levels = 0
    ix.nlinks = 0
    ix.vis_gen = 0
    ix.idx_name = 0
    ix.idx_name_len = 0
    ix.num_nodes = 0
    ix.cap = 0
    ix.entry = 0
    ix.max_level = 0
    ix.dim = 0
    ix.active = 0
    ix.inserts = 0
    ix.skips = 0
}

// naam-zoek voor DROP INDEX (en 42P07-duplicate-check)
fn ndb579_find_by_name(name_ptr: *int8, name_len: int64) -> *HnswIdx {
    if g_hnsw_idx == 0 { return null_ptr() as *HnswIdx }
    if name_len <= 0 { return null_ptr() as *HnswIdx }
    let i: int64 = 0
    while i < g_hnsw_n {
        let ix: *HnswIdx = (ndb_ptr_add_bytes(g_hnsw_idx, i * sizeof(HnswIdx))) as *HnswIdx
        if ix.active == 1 && ix.idx_name_len == name_len {
            if string_n_equals(ix.idx_name as *int8, name_ptr, name_len) == 1 {
                return ix
            }
        }
        i = i + 1
    }
    return null_ptr() as *HnswIdx
}

pub fn ndb579_name_exists(name_ptr: *int8, name_len: int64) -> int64 {
    let ix: *HnswIdx = ndb579_find_by_name(name_ptr, name_len)
    if ix == null_ptr() as *HnswIdx { return 0 }
    return 1
}

// CREATE INDEX ... USING hnsw: bouw over bestaande rijen.
// table_ptr = *SqlTable; first_row@40, row: data@8 next@24 (knn-contract).
// Retourneert 1 = ok; 0 = kolom geen VECTOR; -1 = interne fout.
pub fn ndb579_build(table_ptr: int64, col_idx: int64, name_ptr: *int8, name_len: int64,
                snapshot_id: int64) -> int64 {
    if ndb579_ensure_registry() == 0 { return 0 - 1 }
    // kolom-type check: SqlTable.columns@16, SqlColumn 72B, type_id@16
    let cols: int64 = ndb_flat_get(table_ptr, 2)
    let colp: int64 = ndb_ptr_add_bytes(cols, col_idx * 72)
    let ctype: int64 = ndb_flat_get(ndb_ptr_add_bytes(colp, 16), 0)
    if ctype != 7 { return 0 }
    // bestaande index op (table, col) vrijgeven (re-create)
    let old: *HnswIdx = ndb579_find(table_ptr, col_idx)
    if old != null_ptr() as *HnswIdx { ndb579_release(old) }
    // vrij slot
    let slot: *HnswIdx = null_ptr() as *HnswIdx
    let i: int64 = 0
    while i < g_hnsw_n {
        let ix: *HnswIdx = (ndb_ptr_add_bytes(g_hnsw_idx, i * sizeof(HnswIdx))) as *HnswIdx
        if ix.active == 0 { slot = ix; i = g_hnsw_n }
        i = i + 1
    }
    if slot == null_ptr() as *HnswIdx {
        if g_hnsw_n < g_hnsw_cap {
            slot = (ndb_ptr_add_bytes(g_hnsw_idx, g_hnsw_n * sizeof(HnswIdx))) as *HnswIdx
            g_hnsw_n = g_hnsw_n + 1
        } else {
            // registry groeit (heralloc + kopie)
            let ncap: int64 = g_hnsw_cap * 2
            let nb: int64 = noodle_alloc(ncap * sizeof(HnswIdx))
            if nb == 0 { return 0 - 1 }
            let j: int64 = 0
            while j < g_hnsw_n * sizeof(HnswIdx) / 8 {
                ndb_flat_set(nb, j, ndb_flat_get(g_hnsw_idx, j))
                j = j + 1
            }
            noodle_free(g_hnsw_idx)
            g_hnsw_idx = nb
            g_hnsw_cap = ncap
            slot = (ndb_ptr_add_bytes(g_hnsw_idx, g_hnsw_n * sizeof(HnswIdx))) as *HnswIdx
            g_hnsw_n = g_hnsw_n + 1
        }
    }
    // velden zetten (internal-ref: alles expliciet)
    slot.table_ptr = table_ptr
    slot.col_idx = col_idx
    slot.idx_name = 0
    slot.idx_name_len = 0
    if name_len > 0 && name_ptr != null_ptr() as *int8 {
        slot.idx_name = string_dup_len(name_ptr, name_len) as int64
        slot.idx_name_len = name_len
    }
    slot.dim = 0
    slot.M = 16
    slot.M0 = 32
    slot.ef_construction = 200
    slot.ef_search = 200
    slot.nodes = 0
    slot.vecs = 0
    slot.levels = 0
    slot.nlinks = 0
    slot.num_nodes = 0
    slot.cap = 0
    slot.entry = 0
    slot.max_level = 0
    slot.active = 1
    slot.rng_state = 42
    slot.vis_gen = 0
    slot.vis_gen_ctr = 0
    slot.inserts = 0
    slot.skips = 0
    slot.queries = 0
    // rijen scannen (first_row@40; row: data@8, next@24)
    let row: int64 = ndb_flat_get(table_ptr, 5)
    while row != 0 {
        if ndb_mvcc_is_visible(row, snapshot_id) == 1 {
            let data: int64 = ndb_flat_get(row, 1)
            let vp: int64 = ndb_flat_get(data, col_idx)
            ndb579_insert(slot, row, vp)
        }
        row = ndb_flat_get(row, 3)
    }
    return 1
}

// DROP INDEX op naam: 1 = gedropt, 0 = niet gevonden
pub fn ndb579_drop_by_name(name_ptr: *int8, name_len: int64) -> int64 {
    let ix: *HnswIdx = ndb579_find_by_name(name_ptr, name_len)
    if ix == null_ptr() as *HnswIdx { return 0 }
    ndb579_release(ix)
    return 1
}

// INSERT-hook (uit ndb_insert_row): incrementele vector-insert.
pub fn ndb579_on_insert(table_ptr: int64, row_ptr: int64) -> void {
    if g_hnsw_idx == 0 { return }
    let i: int64 = 0
    while i < g_hnsw_n {
        let ix: *HnswIdx = (ndb_ptr_add_bytes(g_hnsw_idx, i * sizeof(HnswIdx))) as *HnswIdx
        if ix.active == 1 && ix.table_ptr == table_ptr {
            let data: int64 = ndb_flat_get(row_ptr, 1)
            let vp: int64 = ndb_flat_get(data, ix.col_idx)
            ndb579_insert(ix, row_ptr, vp)
        }
        i = i + 1
    }
}

// rij-verwijdering: lazy — de node blijft staan maar de visibility-check
// filtert hem bij search. (Volledige graph-scheiding is duur en onnodig
// voor het ticket-contract; HNSW-verwijdering is in litteratuur ook lazy.)
fn ndb579_on_delete(table_ptr: int64, row_ptr: int64) -> void {
    return
}

// diagnostics voor tests
fn ndb579_stats(table_ptr: int64, col_idx: int64) -> int64 {
    let ix: *HnswIdx = ndb579_find(table_ptr, col_idx)
    if ix == null_ptr() as *HnswIdx { return 0 - 1 }
    // pack: nodes | inserts<<16 | skips<<32 | max_level<<48 (diagnostisch)
    return ix.num_nodes + (ix.inserts << 16) + (ix.skips << 32) + (ix.max_level << 48)
}

// aantal zoekacties dat via HNSW is gegaan (routerings-bewijs)
pub fn ndb579_query_count(table_ptr: int64, col_idx: int64) -> int64 {
    let ix: *HnswIdx = ndb579_find(table_ptr, col_idx)
    if ix == null_ptr() as *HnswIdx { return 0 - 1 }
    return ix.queries
}

// totaal aantal zoekacties over alle actieve HNSW-indexen
pub fn ndb579_total_queries() -> int64 {
    if g_hnsw_idx == 0 { return 0 }
    let tot: int64 = 0
    let i: int64 = 0
    while i < g_hnsw_n {
        let ix: *HnswIdx = (ndb_ptr_add_bytes(g_hnsw_idx, i * sizeof(HnswIdx))) as *HnswIdx
        if ix.active == 1 { tot = tot + ix.queries }
        i = i + 1
    }
    return tot
}

// PRAGMA hnsw stats-rapportage: totaal actieve indexen + nodes
fn ndb579_global_stats() -> int64 {
    let n_active: int64 = 0
    let n_nodes: int64 = 0
    let i: int64 = 0
    while i < g_hnsw_n {
        let ix: *HnswIdx = (ndb_ptr_add_bytes(g_hnsw_idx, i * sizeof(HnswIdx))) as *HnswIdx
        if ix.active == 1 {
            n_active = n_active + 1
            n_nodes = n_nodes + ix.num_nodes
        }
        i = i + 1
    }
    return n_active + (n_nodes << 16)
}
