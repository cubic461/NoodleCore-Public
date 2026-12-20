// noodledb_raft.nc - internal-ref FASE 3: Raft consensus (leader election + log replication)
// In-process gesimuleerde Raft-cluster (deterministisch, transport-swappable).
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// MODEL: classic Raft (Ongaro & Ousterhout) met gesimuleerde messages:
//   - N nodes (1..7), elk: role (follower/candidate/leader), current_term,
//     voted_for, log[] (term, command_id), commit_index, last_applied.
//   - Deterministische tick-loop: ndb_raft_tick() verwerkt alle pending
//     messages in volgorde (FIFO), daarna timeouts. Géén echte timers —
//     de simulator stuurt de klok (volgorde-deterministisch = testbaar).
//   - Election: follower -> candidate bij timeout, stem-verzoeken,
//     meerderheid -> leader. Pre-vote niet nodig in simulatie.
//   - Replication: leader append entry -> AppendEntries naar peers ->
//     majority ack -> commit_index stijgt -> apply callback.
//   - Message drop/injectie: ndb_raft_drop_pct voor partition-tests.
//
// CODEGEN-VEILIGHEIDSRECEPTEN: zelfde als noodledb_sharding.nc
//   - int64 handles + ndb_arr_get/set; GEEN cross-module struct access
//   - if altijd met else; geen vroege returns in fn-staart
//   - literals inline (geen cross-module LET consts)

// ========================================
// EXTERNS — runtime primitives
// ========================================
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)

// ========================================
// GLOBAL STATE (max 7 nodes, log 256 entries/node, msg queue 512)
// ========================================

let RAFT_MAX_NODES: int64 = 7
let RAFT_LOG_CAP: int64 = 256
let RAFT_MSG_CAP: int64 = 512

let g_raft_num_nodes: int64 = 0
let g_raft_tick: int64 = 0

// Per-node state (arrays geïndexeerd op node)
let g_raft_role: *int64 = null_ptr()       // 0=follower 1=candidate 2=leader
let g_raft_term: *int64 = null_ptr()       // current_term
let g_raft_voted_for: *int64 = null_ptr()  // -1 = none
let g_raft_log_len: *int64 = null_ptr()    // log lengte
let g_raft_log_terms: *int64 = null_ptr()  // log[i].term   (node * CAP + i)
let g_raft_log_cmds: *int64 = null_ptr()   // log[i].cmd_id (node * CAP + i)
let g_raft_commit_idx: *int64 = null_ptr()  // commit_index
let g_raft_applied_idx: *int64 = null_ptr() // last_applied
let g_raft_votes_got: *int64 = null_ptr()   // stemmen in huidige election

// Message queue: (type, src, dst, term, arg1, arg2)
// type: 1=RequestVote 2=VoteReply 3=AppendEntries 4=AppendAck 5=CommitNotice
let g_raft_msgs: *int64 = null_ptr()       // MSG_CAP * 6 velden
let g_raft_msg_head: int64 = 0
let g_raft_msg_tail: int64 = 0
let g_raft_msg_count: int64 = 0

// Fault injectie
let g_raft_drop_pct: int64 = 0             // 0..100 (deterministisch: (tick+idx)%100 < pct)
let g_raft_down: *int64 = null_ptr()       // per node: 1=partitioned/crashed

// Simulated RNG voor drop (LCG, deterministisch)
let g_raft_lcg: int64 = 6364136223846793005

// Stats
let g_raft_elections: int64 = 0
let g_raft_applied_total: int64 = 0

// ========================================
// HELPERS
// ========================================

extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void

pub fn ndb_raft_majority_of(n: int64) -> int64 {
    return (n / 2) + 1
}

fn raft_majority() -> int64 {
    return (g_raft_num_nodes / 2) + 1
}

// Deterministische pseudo-random 0..99 (LCG)
fn raft_rand100() -> int64 {
    g_raft_lcg = g_raft_lcg * 6364136223846793005
    g_raft_lcg = g_raft_lcg + 1442695040888963407
    let v: int64 = (g_raft_lcg & 9223372036854775807) % 100
    return v
}

// ========================================
// CLUSTER SETUP
// ========================================

pub fn ndb_raft_setup(num_nodes: int64) -> int64 {
    let ok: int64 = 0
    if num_nodes > 0 {
        if num_nodes <= 7 {
            let n: int64 = num_nodes
            g_raft_role = noodle_alloc(n * 8) as *int64
            g_raft_term = noodle_alloc(n * 8) as *int64
            g_raft_voted_for = noodle_alloc(n * 8) as *int64
            g_raft_log_len = noodle_alloc(n * 8) as *int64
            g_raft_log_terms = noodle_alloc(n * RAFT_LOG_CAP * 8) as *int64
            g_raft_log_cmds = noodle_alloc(n * RAFT_LOG_CAP * 8) as *int64
            g_raft_commit_idx = noodle_alloc(n * 8) as *int64
            g_raft_applied_idx = noodle_alloc(n * 8) as *int64
            g_raft_votes_got = noodle_alloc(n * 8) as *int64
            g_raft_down = noodle_alloc(n * 8) as *int64
            g_raft_msgs = noodle_alloc(512 * 6 * 8) as *int64
            let i: int64 = 0
            while i < n {
                ndb_arr_set(g_raft_role, i, 0)
                ndb_arr_set(g_raft_term, i, 0)
                ndb_arr_set(g_raft_voted_for, i, 0 - 1)
                ndb_arr_set(g_raft_log_len, i, 0)
                ndb_arr_set(g_raft_commit_idx, i, 0)
                ndb_arr_set(g_raft_applied_idx, i, 0)
                ndb_arr_set(g_raft_votes_got, i, 0)
                ndb_arr_set(g_raft_down, i, 0)
                i = i + 1
            }
            g_raft_num_nodes = n
            g_raft_tick = 0
            g_raft_msg_head = 0
            g_raft_msg_tail = 0
            g_raft_msg_count = 0
            g_raft_drop_pct = 0
            g_raft_elections = 0
            g_raft_applied_total = 0
            ok = 1
        } else {
            ok = 0
        }
    } else {
        ok = 0
    }
    return ok
}

// ========================================
// MESSAGE QUEUE (ring)
// ========================================

fn raft_msg_push(mtype: int64, src: int64, dst: int64, term: int64, a1: int64, a2: int64) -> void {
    if g_raft_msg_count < 512 {
        let base: int64 = g_raft_msg_tail * 6
        ndb_arr_set(g_raft_msgs, base + 0, mtype)
        ndb_arr_set(g_raft_msgs, base + 1, src)
        ndb_arr_set(g_raft_msgs, base + 2, dst)
        ndb_arr_set(g_raft_msgs, base + 3, term)
        ndb_arr_set(g_raft_msgs, base + 4, a1)
        ndb_arr_set(g_raft_msgs, base + 5, a2)
        g_raft_msg_tail = g_raft_msg_tail + 1
        if g_raft_msg_tail >= 512 {
            g_raft_msg_tail = 0
        }
        g_raft_msg_count = g_raft_msg_count + 1
    }
}

// Pop via globals (codegen-safe, geen out-params)
let g_raft_pop_type: int64 = 0
let g_raft_pop_src: int64 = 0
let g_raft_pop_dst: int64 = 0
let g_raft_pop_term: int64 = 0
let g_raft_pop_a1: int64 = 0
let g_raft_pop_a2: int64 = 0

fn raft_msg_pop() -> int64 {
    if g_raft_msg_count == 0 {
        return 0
    }
    let base: int64 = g_raft_msg_head * 6
    g_raft_pop_type = ndb_arr_get(g_raft_msgs, base + 0)
    g_raft_pop_src = ndb_arr_get(g_raft_msgs, base + 1)
    g_raft_pop_dst = ndb_arr_get(g_raft_msgs, base + 2)
    g_raft_pop_term = ndb_arr_get(g_raft_msgs, base + 3)
    g_raft_pop_a1 = ndb_arr_get(g_raft_msgs, base + 4)
    g_raft_pop_a2 = ndb_arr_get(g_raft_msgs, base + 5)
    g_raft_msg_head = g_raft_msg_head + 1
    if g_raft_msg_head >= 512 {
        g_raft_msg_head = 0
    }
    g_raft_msg_count = g_raft_msg_count - 1
    return 1
}

// Bezorg een message (met drop-simulatie)
fn raft_deliver(mtype: int64, src: int64, dst: int64, term: int64, a1: int64, a2: int64) -> void {
    let dropped: int64 = 0
    if g_raft_drop_pct > 0 {
        let r: int64 = raft_rand100()
        if r < g_raft_drop_pct {
            dropped = 1
        }
    }
    if dropped == 0 {
        if ndb_arr_get(g_raft_down, dst) == 0 {
            raft_msg_push(mtype, src, dst, term, a1, a2)
        }
    }
}

// ========================================
// MESSAGE HANDLERS
// ========================================

// RequestVote: candidate vraagt stem. Return via g_raft_pop (a1 = log_len, a2 = last_term)
fn raft_handle_request_vote(node: int64) -> void {
    let cand: int64 = g_raft_pop_src
    let term: int64 = g_raft_pop_term
    let my_term: int64 = ndb_arr_get(g_raft_term, node)
    let my_vote: int64 = ndb_arr_get(g_raft_voted_for, node)
    let grant: int64 = 0
    if term > my_term {
        // nieuwere term: word follower van die term
        ndb_arr_set(g_raft_term, node, term)
        ndb_arr_set(g_raft_role, node, 0)
        ndb_arr_set(g_raft_voted_for, node, 0 - 1)
        my_term = term
        my_vote = 0 - 1
    }
    if term == my_term {
        let can_vote: int64 = 0
        if my_vote == 0 - 1 {
            can_vote = 1
        }
        if my_vote == cand {
            can_vote = 1
        }
        // log up-to-date check: candidate log_len >= mijn (vereenvoudigd, zelfde term check)
        let my_len: int64 = ndb_arr_get(g_raft_log_len, node)
        let cand_len: int64 = g_raft_pop_a1
        let len_ok: int64 = 0
        if cand_len >= my_len {
            len_ok = 1
        }
        if can_vote == 1 {
            if len_ok == 1 {
                ndb_arr_set(g_raft_voted_for, node, cand)
                grant = 1
            }
        }
    }
    raft_deliver(2, node, cand, term, grant, 0)
}

// VoteReply
fn raft_handle_vote_reply(node: int64) -> void {
    let grant: int64 = g_raft_pop_a1
    let term: int64 = g_raft_pop_term
    if grant == 1 {
        if ndb_arr_get(g_raft_role, node) == 1 {
            if ndb_arr_get(g_raft_term, node) == term {
                let v: int64 = ndb_arr_get(g_raft_votes_got, node) + 1
                ndb_arr_set(g_raft_votes_got, node, v)
                if v >= raft_majority() {
                    ndb_arr_set(g_raft_role, node, 2)
                    g_raft_elections = g_raft_elections + 1
                    // direct heartbeat AppendEntries sturen
                    let i: int64 = 0
                    while i < g_raft_num_nodes {
                        if i != node {
                            raft_deliver(3, node, i, ndb_arr_get(g_raft_term, node), 0, 0)
                        }
                        i = i + 1
                    }
                }
            }
        }
    }
}

// AppendEntries: heartbeat of log-sync. a1=leader_commit, a2=cmd_id (bij sync)
fn raft_handle_append_entries(node: int64) -> void {
    let term: int64 = g_raft_pop_term
    let my_term: int64 = ndb_arr_get(g_raft_term, node)
    let src: int64 = g_raft_pop_src
    let ok: int64 = 0
    if term >= my_term {
        // erken leader
        ndb_arr_set(g_raft_term, node, term)
        ndb_arr_set(g_raft_role, node, 0)
        ndb_arr_set(g_raft_voted_for, node, src)
        // commit_index volgen (a1)
        let lc: int64 = g_raft_pop_a1
        let my_commit: int64 = ndb_arr_get(g_raft_commit_idx, node)
        if lc > my_commit {
            ndb_arr_set(g_raft_commit_idx, node, lc)
        }
        // Log-sync: a2 > 0 betekent nieuwe entry (cmd_id); append indien
        // nog niet aanwezig (dedup op log-lengte: leader stuurt prefix-index
        // impliciet via volgorde — append alleen als onze log korter is).
        let cmd: int64 = g_raft_pop_a2
        if cmd > 0 {
            let my_len: int64 = ndb_arr_get(g_raft_log_len, node)
            // Persoonlijke ack-teller (niet delen met vote-teller van leader):
            // deze node gebruikt votes_got niet tijdens follower-fase.
            if my_len < 256 {
                if my_len < ndb_arr_get(g_raft_log_len, src) {
                    let base: int64 = node * 256 + my_len
                    ndb_arr_set(g_raft_log_terms, base, term)
                    ndb_arr_set(g_raft_log_cmds, base, cmd)
                    let nl: int64 = my_len + 1
                    ndb_arr_set(g_raft_log_len, node, nl)
                }
            }
        }
        ok = 1
    }
    raft_deliver(4, node, src, term, ok, 0)
}

// AppendAck: leader telt replicaties -> majority -> commit
fn raft_handle_append_ack(node: int64) -> void {
    let ok: int64 = g_raft_pop_a1
    if ok == 1 {
        if ndb_arr_get(g_raft_role, node) == 2 {
            // vereenvoudigd: ack telt voor huidige laatste entry
            let acks: int64 = ndb_arr_get(g_raft_votes_got, node) + 1
            ndb_arr_set(g_raft_votes_got, node, acks)
            let my_len: int64 = ndb_arr_get(g_raft_log_len, node)
            let committed: int64 = ndb_arr_get(g_raft_commit_idx, node)
            if acks >= raft_majority() {
                if my_len > committed {
                    ndb_arr_set(g_raft_commit_idx, node, my_len)
                    // CommitNotice naar allen (apply)
                    let i: int64 = 0
                    while i < g_raft_num_nodes {
                        raft_deliver(5, node, i, ndb_arr_get(g_raft_term, node), my_len, 0)
                        i = i + 1
                    }
                }
            }
        }
    }
}

// CommitNotice: apply tot a1
fn raft_handle_commit_notice(node: int64) -> void {
    let upto: int64 = g_raft_pop_a1
    let applied: int64 = ndb_arr_get(g_raft_applied_idx, node)
    let commit: int64 = ndb_arr_get(g_raft_commit_idx, node)
    let target: int64 = upto
    if commit < target {
        target = commit
    }
    if target > applied {
        let delta: int64 = target - applied
        ndb_arr_set(g_raft_applied_idx, node, target)
        if node == ndb_raft_leader() {
            g_raft_applied_total = g_raft_applied_total + delta
        }
    }
}

// ========================================
// TICK — verwerk hele queue, daarna elections
// ========================================

// Verwerk alle pending messages (meerdere passes voor cascades)
fn ndb_raft_drain() -> int64 {
    let processed: int64 = 0
    let guard: int64 = 0
    while g_raft_msg_count > 0 {
        if guard < 4096 {
            let got: int64 = raft_msg_pop()
            if got == 1 {
                let dst: int64 = g_raft_pop_dst
                if ndb_arr_get(g_raft_down, dst) == 0 {
                    let t: int64 = g_raft_pop_type
                    if t == 1 {
                        raft_handle_request_vote(dst)
                    }
                    if t == 2 {
                        raft_handle_vote_reply(dst)
                    }
                    if t == 3 {
                        raft_handle_append_entries(dst)
                    }
                    if t == 4 {
                        raft_handle_append_ack(dst)
                    }
                    if t == 5 {
                        raft_handle_commit_notice(dst)
                    }
                }
                processed = processed + 1
            }
            guard = guard + 1
        }
    }
    return processed
}

// Start een election: node wordt candidate, vraagt stemmen
pub fn ndb_raft_start_election(node: int64) -> int64 {
    let ok: int64 = 0
    if ndb_arr_get(g_raft_down, node) == 0 {
        let new_term: int64 = ndb_arr_get(g_raft_term, node) + 1
        ndb_arr_set(g_raft_term, node, new_term)
        ndb_arr_set(g_raft_role, node, 1)
        ndb_arr_set(g_raft_voted_for, node, node)
        ndb_arr_set(g_raft_votes_got, node, 1)
        let my_len: int64 = ndb_arr_get(g_raft_log_len, node)
        let i: int64 = 0
        while i < g_raft_num_nodes {
            if i != node {
                raft_deliver(1, node, i, new_term, my_len, 0)
            }
            i = i + 1
        }
        g_raft_elections = g_raft_elections + 1
        ok = 1
    }
    return ok
}

// Eén tick: drain queue. (Elections zijn expliciet voor determinisme.)
pub fn ndb_raft_tick_once() -> int64 {
    g_raft_tick = g_raft_tick + 1
    return ndb_raft_drain()
}

// ========================================
// CLIENT API — entry repliceren
// ========================================

// Leader append + replicate. Return: 1=committed (majority), 0=geen leader, -1=fout
pub fn ndb_raft_append(cmd_id: int64) -> int64 {
    let leader: int64 = ndb_raft_leader()
    if leader < 0 {
        return 0
    }
    let len: int64 = ndb_arr_get(g_raft_log_len, leader)
    if len >= 256 {
        return 0 - 1
    }
    let base: int64 = leader * 256 + len
    ndb_arr_set(g_raft_log_terms, base, ndb_arr_get(g_raft_term, leader))
    ndb_arr_set(g_raft_log_cmds, base, cmd_id)
    ndb_arr_set(g_raft_log_len, leader, len + 1)
    // reset ack teller en verstuur AppendEntries met nieuwe entry
    ndb_arr_set(g_raft_votes_got, leader, 1)  // zelf ack
    let i: int64 = 0
    while i < g_raft_num_nodes {
        if i != leader {
            raft_deliver(3, leader, i, ndb_arr_get(g_raft_term, leader), ndb_arr_get(g_raft_commit_idx, leader), cmd_id)
        }
        i = i + 1
    }
    ndb_raft_drain()
    let committed: int64 = ndb_arr_get(g_raft_commit_idx, leader)
    if committed >= len + 1 {
        return 1
    }
    return 0
}

// ========================================
// QUERIES
// ========================================

// Huidige leader index, of -1. Down/partitioned nodes tellen NIET mee:
// een gecrashte of gepartitioneerde ex-leader heeft stale role=2 in de
// array maar is onbereikbaar — de cluster moet hem negeren (anders
// targeten client-appends een dood node terwijl er al een nieuwe
// leader gekozen is: internal-ref T3 bug).
pub fn ndb_raft_leader() -> int64 {
    let i: int64 = 0
    let found: int64 = 0 - 1
    let done: int64 = 0
    while done == 0 {
        if i < g_raft_num_nodes {
            if ndb_arr_get(g_raft_down, i) == 0 {
                if ndb_arr_get(g_raft_role, i) == 2 {
                    found = i
                    done = 1
                }
            }
            i = i + 1
        } else {
            done = 1
        }
    }
    return found
}

pub fn ndb_raft_role_of(node: int64) -> int64 {
    return ndb_arr_get(g_raft_role, node)
}

pub fn ndb_raft_term_of(node: int64) -> int64 {
    return ndb_arr_get(g_raft_term, node)
}

pub fn ndb_raft_log_len_of(node: int64) -> int64 {
    return ndb_arr_get(g_raft_log_len, node)
}

pub fn ndb_raft_commit_of(node: int64) -> int64 {
    return ndb_arr_get(g_raft_commit_idx, node)
}

pub fn ndb_raft_applied_of(node: int64) -> int64 {
    return ndb_arr_get(g_raft_applied_idx, node)
}

pub fn ndb_raft_election_count() -> int64 {
    return g_raft_elections
}

fn ndb_raft_applied_total() -> int64 {
    return g_raft_applied_total
}

// Fault injectie
pub fn ndb_raft_set_drop_pct(pct: int64) -> void {
    g_raft_drop_pct = pct
}

pub fn ndb_raft_node_down(idx: int64) -> int64 {
    if idx < 0 {
        return 0
    }
    if idx >= g_raft_num_nodes {
        return 0
    }
    ndb_arr_set(g_raft_down, idx, 1)
    return 1
}

pub fn ndb_raft_node_up(idx: int64) -> int64 {
    if idx < 0 {
        return 0
    }
    if idx >= g_raft_num_nodes {
        return 0
    }
    ndb_arr_set(g_raft_down, idx, 0)
    // Gerecoverde node start ALTIJD als follower (stale leader-status
    // verliezen is de veilige kant — een nieuwe election of heartbeat
    // van de huidige leader synchroniseert vanzelf).
    ndb_arr_set(g_raft_role, idx, 0)
    return 1
}
