// noodledb_raft_net.nc - intern: Raft consensus OVER TCP (wire-stack)
// Wire-zuster van noodledb_raft.nc (in-process simulator, onaangetast):
// zelfde message-semantiek (RequestVote/VoteReply/AppendEntries/AppendAck),
// maar frames over de bestaande ndb_tcp_*_impl transportlaag uit
// noodledb_repl_net.nc. Bedoeld voor EEN PROCESS PER NODE: elke node draait
// ndb_raftnet_tick() in een eigen loop (echte concurrenatie, geen simulator).
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// FRAME (6 x i64, zelfde stijl als repl_net):
//   [magic, type, src, term, a1, a2]
//   type: 1=RequestVote(a1=cand_log_len) 2=VoteReply(a1=grant)
//         3=AppendEntries(a1=leader_commit, a2=cmd_id, a2=0=heartbeat)
//         4=AppendAck(a1=ok)
//   dst zit NIET in het frame: de socket bepaalt de ontvanger; src staat erin.
//
// FASE A SCOPE (intern ontwerpcomment):
//   - leader election met deterministische deadlines (150-300ms spread)
//   - log replication: append-only, quorum-commit (majority), commit-propagatie
//     via a1 in AppendEntries; follower dedupeert op monotone cmd_id
//   - leader-validity (recent quorum) = anti-split-brain router-signaal
//   - GEEN next_index/match_index back-tracking (fase B), geen snapshots,
//     geen membership changes. Log cap 256/node (test-scope).
//
// CODEGEN-VEILIGHEIDSRECEPTEN (bewezen in noodledb_raft.nc / _sharding.nc):
//   - int64 handles + ndb_arr_get/set; GEEN cross-module struct access
//   - geen vroege returns in fn-staart; flag-patroon i.p.v. break/swap-trucs
//   - if-zonder-else alleen als slechts EEN kant betekenis heeft (zelfde
//     stijl als raft.nc raft_msg_push / ndb_raft_leader)

// ========================================
// EXTERNS
// ========================================
extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void
extern fn ndb_tcp_listen_impl(port: int64) -> int64
extern fn ndb_tcp_accept_nonblock_impl(listen_fd: int64) -> int64
extern fn ndb_tcp_select_read_impl(listen_fd: int64, timeout_ms: int64) -> int64
extern fn ndb_tcp_connect_impl(host: *int8, port: int64) -> int64
extern fn ndb_tcp_send_impl(fd: int64, buf: int64, len: int64) -> int64
extern fn ndb_tcp_recv_impl(fd: int64, buf: int64, len: int64) -> int64
extern fn ndb_tcp_close_impl(fd: int64) -> int64
extern fn ndb741_now_ns() -> int64

// ========================================
// STATE
// ========================================
let RFN_MAGIC: int64 = 1413890386        // 'RAFT' little-endian
let RFN_LOG_CAP: int64 = 256

let g_rfn_num: int64 = 0
let g_rfn_me: int64 = 0 - 1
let g_rfn_listen_fd: int64 = 0 - 1
let g_rfn_ports: *int64 = null_ptr()      // N: base+i
let g_rfn_role: *int64 = null_ptr()       // 0=follower 1=candidate 2=leader
let g_rfn_term: *int64 = null_ptr()
let g_rfn_voted: *int64 = null_ptr()      // -1 = none
let g_rfn_loglen: *int64 = null_ptr()
let g_rfn_logterms: *int64 = null_ptr()   // node*256+i
let g_rfn_logcmds: *int64 = null_ptr()    // node*256+i
let g_rfn_commit: *int64 = null_ptr()
let g_rfn_deadline: *int64 = null_ptr()   // election deadline (ns)

let g_rfn_votes: int64 = 0                // stemmen in huidige election
let g_rfn_acks: int64 = 0                 // acks huidige AE-ronde
let g_rfn_last_quorum_ns: int64 = 0       // laatste keer echte meerderheid
let g_rfn_isolated: int64 = 0             // 1 = netwerk-partitie (geen rx/tx)
let g_rfn_heard: *int64 = null_ptr()      // per node: 1 = geldige AE van deze bron gezien

// ========================================
// HELPERS
// ========================================

fn rfn_majority() -> int64 {
    return (g_rfn_num / 2) + 1
}

// Deterministische deadline-spread: 150..299 ms, per node+term stabiel
fn rfn_election_delay_ms(me: int64, term: int64) -> int64 {
    let mix: int64 = (me * 61) + (term * 37)
    let spread: int64 = mix % 150
    return 150 + spread
}

fn rfn_ms_to_ns(ms: int64) -> int64 {
    return ms * 1000000
}

// ========================================
// SETUP / SHUTDOWN
// ========================================

// me = eigen node-index (0..N-1), num = clustergrootte (1..7),
// base_port = basispoort (node i luistert op base_port+i).
// Return 1 = ok, 0 = mislukt (poort bezet / parameters fout).
pub fn ndb_raftnet_setup(me: int64, num: int64, base_port: int64) -> int64 {
    let ok: int64 = 0
    if me >= 0 {
        if num > 0 {
            if num <= 7 {
                if me < num {
                    let port: int64 = base_port + me
                    let fd: int64 = ndb_tcp_listen_impl(port)
                    if fd >= 0 {
                        g_rfn_ports = noodle_alloc(num * 8) as *int64
                        g_rfn_role = noodle_alloc(num * 8) as *int64
                        g_rfn_term = noodle_alloc(num * 8) as *int64
                        g_rfn_voted = noodle_alloc(num * 8) as *int64
                        g_rfn_loglen = noodle_alloc(num * 8) as *int64
                        g_rfn_commit = noodle_alloc(num * 8) as *int64
                        g_rfn_deadline = noodle_alloc(num * 8) as *int64
                        g_rfn_logterms = noodle_alloc(num * RFN_LOG_CAP * 8) as *int64
                        g_rfn_logcmds = noodle_alloc(num * RFN_LOG_CAP * 8) as *int64
                        g_rfn_heard = noodle_alloc(num * 8) as *int64
                        let i: int64 = 0
                        while i < num {
                            ndb_arr_set(g_rfn_ports, i, base_port + i)
                            ndb_arr_set(g_rfn_role, i, 0)
                            ndb_arr_set(g_rfn_term, i, 1)
                            ndb_arr_set(g_rfn_voted, i, 0 - 1)
                            ndb_arr_set(g_rfn_loglen, i, 0)
                            ndb_arr_set(g_rfn_commit, i, 0)
                            ndb_arr_set(g_rfn_heard, i, 0)
                            let dl: int64 = ndb741_now_ns() + rfn_ms_to_ns(rfn_election_delay_ms(i, 1))
                            ndb_arr_set(g_rfn_deadline, i, dl)
                            let j: int64 = 0
                            while j < RFN_LOG_CAP {
                                ndb_arr_set(g_rfn_logterms, i * RFN_LOG_CAP + j, 0)
                                ndb_arr_set(g_rfn_logcmds, i * RFN_LOG_CAP + j, 0)
                                j = j + 1
                            }
                            i = i + 1
                        }
                        g_rfn_num = num
                        g_rfn_me = me
                        g_rfn_listen_fd = fd
                        g_rfn_votes = 0
                        g_rfn_acks = 0
                        g_rfn_last_quorum_ns = 0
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
    } else {
        ok = 0
    }
    return ok
}

pub fn ndb_raftnet_shutdown() -> int64 {
    let closed: int64 = 0
    if g_rfn_listen_fd >= 0 {
        closed = ndb_tcp_close_impl(g_rfn_listen_fd)
        g_rfn_listen_fd = 0 - 1
    }
    if g_rfn_ports != null_ptr() {
        noodle_free(g_rfn_ports as int64)
        noodle_free(g_rfn_role as int64)
        noodle_free(g_rfn_term as int64)
        noodle_free(g_rfn_voted as int64)
        noodle_free(g_rfn_loglen as int64)
        noodle_free(g_rfn_commit as int64)
        noodle_free(g_rfn_deadline as int64)
        noodle_free(g_rfn_logterms as int64)
        noodle_free(g_rfn_logcmds as int64)
        noodle_free(g_rfn_heard as int64)
        g_rfn_ports = null_ptr()
        g_rfn_role = null_ptr()
        g_rfn_term = null_ptr()
        g_rfn_voted = null_ptr()
        g_rfn_loglen = null_ptr()
        g_rfn_commit = null_ptr()
        g_rfn_deadline = null_ptr()
        g_rfn_logterms = null_ptr()
        g_rfn_logcmds = null_ptr()
        g_rfn_heard = null_ptr()
    }
    g_rfn_num = 0
    g_rfn_me = 0 - 1
    g_rfn_votes = 0
    g_rfn_acks = 0
    g_rfn_last_quorum_ns = 0
    return closed
}

// ========================================
// ELECTION
// ========================================

fn ndb_raftnet_start_election() -> int64 {
    let ok: int64 = 0
    if g_rfn_num > 0 {
        let me: int64 = g_rfn_me
        let t: int64 = ndb_arr_get(g_rfn_term, me) + 1
        ndb_arr_set(g_rfn_term, me, t)
        ndb_arr_set(g_rfn_role, me, 1)
        ndb_arr_set(g_rfn_voted, me, me)
        g_rfn_votes = 1
        // election start = geen geldige leader recent gehoord: heard-state wissen
        let h: int64 = 0
        while h < g_rfn_num {
            ndb_arr_set(g_rfn_heard, h, 0)
            h = h + 1
        }
        let dl: int64 = ndb741_now_ns() + rfn_ms_to_ns(rfn_election_delay_ms(me, t))
        ndb_arr_set(g_rfn_deadline, me, dl)
        // zelfstem kan al meerderheid zijn (n=1 cluster)
        if g_rfn_votes >= rfn_majority() {
            ndb_arr_set(g_rfn_role, me, 2)
            g_rfn_last_quorum_ns = ndb741_now_ns()
        }
        ok = 1
    } else {
        ok = 0
    }
    return ok
}

// ========================================
// WIRE CALL (frame = 6 i64, request+reply op één connectie)
// ========================================

// Antwoord-velden (globals i.p.v. out-params — bewezen g_raft_pop-patroon)
let g_rfn_rx_1: int64 = 0
let g_rfn_rx_2: int64 = 0
let g_rfn_rx_3: int64 = 0
let g_rfn_rx_4: int64 = 0

// Stuur frame naar peer en lees het antwoord (6 i64). Return 1 = antwoord ok.
fn rfn_call(peer: int64, mtype: int64, term: int64, a1: int64, a2: int64) -> int64 {
    let got: int64 = 0
    let buf: *int64 = noodle_alloc(6 * 8) as *int64
    let rx: *int64 = noodle_alloc(6 * 8) as *int64
    let fd: int64 = ndb_tcp_connect_impl("127.0.0.1", ndb_arr_get(g_rfn_ports, peer))
    if g_rfn_isolated == 1 {
        noodle_free(buf as int64)
        noodle_free(rx as int64)
        return 0
    }
    if fd >= 0 {
        ndb_arr_set(buf, 0, RFN_MAGIC)
        ndb_arr_set(buf, 1, mtype)
        ndb_arr_set(buf, 2, g_rfn_me)
        ndb_arr_set(buf, 3, term)
        ndb_arr_set(buf, 4, a1)
        ndb_arr_set(buf, 5, a2)
        let n: int64 = ndb_tcp_send_impl(fd, buf as int64, 48)
        if n == 48 {
            let r: int64 = ndb_tcp_recv_impl(fd, rx as int64, 48)
            if r == 48 {
                if ndb_arr_get(rx, 0) == RFN_MAGIC {
                    g_rfn_rx_1 = ndb_arr_get(rx, 1)
                    g_rfn_rx_2 = ndb_arr_get(rx, 2)
                    g_rfn_rx_3 = ndb_arr_get(rx, 3)
                    g_rfn_rx_4 = ndb_arr_get(rx, 4)
                    got = 1
                }
            }
        }
        ndb_tcp_close_impl(fd)
    } else {
        got = 0
    }
    noodle_free(buf as int64)
    noodle_free(rx as int64)
    return got
}

// ========================================
// INBOUND: één frame serveren (accept-kant)
// ========================================

// Verwerk één binnengekomen frame voor node me en stuur het antwoord op
// dezelfde connectie. buf bevat 6 i64 (al op magic gecheckt).
fn rfn_serve_frame(fd: int64, buf: *int64) -> void {
    let me: int64 = g_rfn_me
    let mtype: int64 = ndb_arr_get(buf, 1)
    let src: int64 = ndb_arr_get(buf, 2)
    let term: int64 = ndb_arr_get(buf, 3)
    let my_term: int64 = ndb_arr_get(g_rfn_term, me)

    if mtype == 1 {
        // RequestVote
        let grant: int64 = 0
        let my_vote: int64 = ndb_arr_get(g_rfn_voted, me)
        if term > my_term {
            ndb_arr_set(g_rfn_term, me, term)
            ndb_arr_set(g_rfn_role, me, 0)
            ndb_arr_set(g_rfn_voted, me, 0 - 1)
            my_term = term
            my_vote = 0 - 1
            let dl: int64 = ndb741_now_ns() + rfn_ms_to_ns(rfn_election_delay_ms(me, term))
            ndb_arr_set(g_rfn_deadline, me, dl)
        }
        if term == my_term {
            let can: int64 = 0
            if my_vote == 0 - 1 {
                can = 1
            }
            if my_vote == src {
                can = 1
            }
            let my_len: int64 = ndb_arr_get(g_rfn_loglen, me)
            let cand_len: int64 = ndb_arr_get(buf, 4)
            let len_ok: int64 = 0
            if cand_len >= my_len {
                len_ok = 1
            }
            if can == 1 {
                if len_ok == 1 {
                    ndb_arr_set(g_rfn_voted, me, src)
                    grant = 1
                }
            }
        }
        ndb_arr_set(buf, 1, 2)
        ndb_arr_set(buf, 2, me)
        ndb_arr_set(buf, 4, grant)
        ndb_arr_set(buf, 5, 0)
        ndb_tcp_send_impl(fd, buf as int64, 48)
    }
    if mtype == 3 {
        // AppendEntries: heartbeat (a2=0) of replicatie (a2=cmd_id)
        let ok: int64 = 0
        if term >= my_term {
            ndb_arr_set(g_rfn_term, me, term)
            ndb_arr_set(g_rfn_role, me, 0)
            ndb_arr_set(g_rfn_voted, me, src)
            ndb_arr_set(g_rfn_heard, src, 1)
            // deadline verlengen: leader leeft
            let dl: int64 = ndb741_now_ns() + rfn_ms_to_ns(rfn_election_delay_ms(me, term))
            ndb_arr_set(g_rfn_deadline, me, dl)
            // commit volgen (a1), gecap op eigen log-lengte
            let lc: int64 = ndb_arr_get(buf, 4)
            let my_commit: int64 = ndb_arr_get(g_rfn_commit, me)
            let my_len: int64 = ndb_arr_get(g_rfn_loglen, me)
            let target: int64 = lc
            if my_len < target {
                target = my_len
            }
            if target > my_commit {
                ndb_arr_set(g_rfn_commit, me, target)
            }
            // replicatie: dedupe op monotone cmd_id
            let cmd: int64 = ndb_arr_get(buf, 5)
            if cmd > 0 {
                let last_cmd: int64 = 0
                if my_len > 0 {
                    last_cmd = ndb_arr_get(g_rfn_logcmds, me * RFN_LOG_CAP + my_len - 1)
                }
                if cmd > last_cmd {
                    if my_len < RFN_LOG_CAP {
                        ndb_arr_set(g_rfn_logterms, me * RFN_LOG_CAP + my_len, term)
                        ndb_arr_set(g_rfn_logcmds, me * RFN_LOG_CAP + my_len, cmd)
                        let nl: int64 = my_len + 1
                        ndb_arr_set(g_rfn_loglen, me, nl)
                    }
                }
            }
            ok = 1
        }
        ndb_arr_set(buf, 1, 4)
        ndb_arr_set(buf, 2, me)
        ndb_arr_set(buf, 4, ok)
        ndb_arr_set(buf, 5, 0)
        ndb_tcp_send_impl(fd, buf as int64, 48)
    }
}

// Drain de accept-queue volledig non-blocking (select-poll per stap).
// Return aantal geserveerde connecties.
fn rfn_accept_drain() -> int64 {
    let served: int64 = 0
    let guard: int64 = 0
    let running: int64 = 1
    if g_rfn_listen_fd < 0 {
        running = 0
    }
    if g_rfn_isolated == 1 {
        running = 0
    }
    while running == 1 {
        if guard < 64 {
            let pending: int64 = ndb_tcp_select_read_impl(g_rfn_listen_fd, 0)
            if pending == 1 {
                let cfd: int64 = ndb_tcp_accept_nonblock_impl(g_rfn_listen_fd)
                if cfd >= 0 {
                    let buf: *int64 = noodle_alloc(6 * 8) as *int64
                    let r: int64 = ndb_tcp_recv_impl(cfd, buf as int64, 48)
                    if r == 48 {
                        if ndb_arr_get(buf, 0) == RFN_MAGIC {
                            rfn_serve_frame(cfd, buf)
                        }
                    }
                    ndb_tcp_close_impl(cfd)
                    served = served + 1
                }
            } else {
                running = 0
            }
            guard = guard + 1
        } else {
            running = 0
        }
    }
    return served
}

// ========================================
// TICK — één event-loop-iteratie van DEZE node
// ========================================

pub fn ndb_raftnet_tick() -> int64 {
    let did: int64 = 0
    if g_rfn_num > 0 {
        let me: int64 = g_rfn_me
        let now: int64 = ndb741_now_ns()
        let role: int64 = ndb_arr_get(g_rfn_role, me)
        // 1) election timeout: follower -> candidate; candidate -> retry
        if role == 0 {
            let dl: int64 = ndb_arr_get(g_rfn_deadline, me)
            if now >= dl {
                ndb_raftnet_start_election()
                role = ndb_arr_get(g_rfn_role, me)
            }
        }
        if role == 1 {
            let dl2: int64 = ndb_arr_get(g_rfn_deadline, me)
            if now >= dl2 {
                ndb_raftnet_start_election()
                role = ndb_arr_get(g_rfn_role, me)
            }
        }
        // 2) outbound
        if role == 1 {
            // stem-verzoeken naar alle peers
            let my_term: int64 = ndb_arr_get(g_rfn_term, me)
            let my_len: int64 = ndb_arr_get(g_rfn_loglen, me)
            let i: int64 = 0
            while i < g_rfn_num {
                if i != me {
                    let got: int64 = rfn_call(i, 1, my_term, my_len, 0)
                    if got == 1 {
                        if g_rfn_rx_1 == 2 {
                            if g_rfn_rx_4 == 1 {
                                if g_rfn_rx_3 == my_term {
                                    g_rfn_votes = g_rfn_votes + 1
                                    if g_rfn_votes >= rfn_majority() {
                                        ndb_arr_set(g_rfn_role, me, 2)
                                        g_rfn_last_quorum_ns = ndb741_now_ns()
                                        role = 2
                                    }
                                }
                            }
                        }
                    }
                }
                i = i + 1
            }
        }
        if role == 2 {
            // leader: heartbeat + replicatie van de staart (per ronde nieuwe
            // ack-teller, zelf-ack = 1)
            g_rfn_acks = 1
            let my_term2: int64 = ndb_arr_get(g_rfn_term, me)
            let my_len2: int64 = ndb_arr_get(g_rfn_loglen, me)
            let my_commit: int64 = ndb_arr_get(g_rfn_commit, me)
            let tail_cmd: int64 = 0
            if my_len2 > 0 {
                tail_cmd = ndb_arr_get(g_rfn_logcmds, me * RFN_LOG_CAP + my_len2 - 1)
            }
            let k: int64 = 0
            while k < g_rfn_num {
                if k != me {
                    let got2: int64 = rfn_call(k, 3, my_term2, my_commit, tail_cmd)
                    if got2 == 1 {
                        if g_rfn_rx_1 == 4 {
                            if g_rfn_rx_4 == 1 {
                                g_rfn_acks = g_rfn_acks + 1
                                if g_rfn_acks >= rfn_majority() {
                                    if my_len2 > my_commit {
                                        ndb_arr_set(g_rfn_commit, me, my_len2)
                                    }
                                    g_rfn_last_quorum_ns = ndb741_now_ns()
                                }
                            }
                        }
                    }
                }
                k = k + 1
            }
        }
        // 3) inbound
        rfn_accept_drain()
        did = 1
    } else {
        did = 0
    }
    return did
}

// ========================================
// CLIENT API
// ========================================

// Append op de leader. Return 1 = committed (quorum), 0 = niet (geen geldige
// leader of geen quorum), -1 = log vol.
pub fn ndb_raftnet_append(cmd_id: int64) -> int64 {
    let rc: int64 = 0
    if g_rfn_num > 0 {
        let me: int64 = g_rfn_me
        let role: int64 = ndb_arr_get(g_rfn_role, me)
        if role == 2 {
            let now: int64 = ndb741_now_ns()
            let fresh: int64 = 0
            if g_rfn_num == 1 {
                fresh = 1
            }
            if now - g_rfn_last_quorum_ns < 1000000000 {
                fresh = 1
            }
            if fresh == 1 {
                let len: int64 = ndb_arr_get(g_rfn_loglen, me)
                if len < RFN_LOG_CAP {
                    let my_term: int64 = ndb_arr_get(g_rfn_term, me)
                    ndb_arr_set(g_rfn_logterms, me * RFN_LOG_CAP + len, my_term)
                    ndb_arr_set(g_rfn_logcmds, me * RFN_LOG_CAP + len, cmd_id)
                    ndb_arr_set(g_rfn_loglen, me, len + 1)
                    // AE-ronde: acks tellen (zelf = 1)
                    g_rfn_acks = 1
                    let my_len2: int64 = len + 1
                    let my_commit: int64 = ndb_arr_get(g_rfn_commit, me)
                    let k: int64 = 0
                    while k < g_rfn_num {
                        if k != me {
                            let got: int64 = rfn_call(k, 3, my_term, my_commit, cmd_id)
                            if got == 1 {
                                if g_rfn_rx_1 == 4 {
                                    if g_rfn_rx_4 == 1 {
                                        g_rfn_acks = g_rfn_acks + 1
                                    }
                                }
                            }
                        }
                        k = k + 1
                    }
                    if g_rfn_acks >= rfn_majority() {
                        ndb_arr_set(g_rfn_commit, me, my_len2)
                        g_rfn_last_quorum_ns = ndb741_now_ns()
                        rc = 1
                    } else {
                        rc = 0
                    }
                } else {
                    rc = 0 - 1
                }
            } else {
                rc = 0
            }
        } else {
            rc = 0
        }
    } else {
        rc = 0
    }
    return rc
}

// ========================================
// QUERIES
// ========================================

pub fn ndb_raftnet_role_of(node: int64) -> int64 {
    return ndb_arr_get(g_rfn_role, node)
}

pub fn ndb_raftnet_term_of(node: int64) -> int64 {
    return ndb_arr_get(g_rfn_term, node)
}

pub fn ndb_raftnet_log_len_of(node: int64) -> int64 {
    return ndb_arr_get(g_rfn_loglen, node)
}

pub fn ndb_raftnet_commit_of(node: int64) -> int64 {
    return ndb_arr_get(g_rfn_commit, node)
}

pub fn ndb_raftnet_majority() -> int64 {
    return rfn_majority()
}

// Leader-index zoals DEZE node zichzelf ziet, anders -1.
fn ndb_raftnet_leader() -> int64 {
    let found: int64 = 0 - 1
    if g_rfn_num > 0 {
        let me: int64 = g_rfn_me
        if ndb_arr_get(g_rfn_role, me) == 2 {
            found = me
        } else {
            found = 0 - 1
        }
    } else {
        found = 0 - 1
    }
    return found
}

fn ndb_raftnet_set_isolated(iso: int64) -> void {
    g_rfn_isolated = iso
}

// Geldige leader zoals DEZE node die ziet:
//  - zelf leader met vers quorum-bewijs (of n=1), of
//  - geldige heartbeat van een leader gehoord (followers).
pub fn ndb_raftnet_leader_valid() -> int64 {
    let valid: int64 = 0
    if g_rfn_num > 0 {
        let me: int64 = g_rfn_me
        if ndb_arr_get(g_rfn_role, me) == 2 {
            if g_rfn_num == 1 {
                valid = 1
            }
            let now: int64 = ndb741_now_ns()
            if now - g_rfn_last_quorum_ns < 1000000000 {
                valid = 1
            }
        }
        if valid == 0 {
            let i: int64 = 0
            while i < g_rfn_num {
                if i != me {
                    if ndb_arr_get(g_rfn_heard, i) == 1 {
                        valid = 1
                    }
                }
                i = i + 1
            }
        }
    }
    return valid
}

// De node waarvan deze node een geldige leader-heartbeat hoorde (of -1).
pub fn ndb_raftnet_leader_seen() -> int64 {
    let found: int64 = 0 - 1
    if g_rfn_num > 0 {
        let me: int64 = g_rfn_me
        let i: int64 = 0
        let done: int64 = 0
        while done == 0 {
            if i < g_rfn_num {
                if i != me {
                    if ndb_arr_get(g_rfn_heard, i) == 1 {
                        found = i
                        done = 1
                    }
                }
                i = i + 1
            } else {
                done = 1
            }
        }
    }
    return found
}
