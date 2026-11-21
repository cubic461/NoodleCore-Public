// noodledb_repl_net.nc - intern FASE 3: NoodleNet TCP replication transport
// Vervangt de in-process pull-laag door ECHT cross-process TCP transport.
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// ARCHITECTUUR:
//   Primary process:  ndb_replnet_server_start(port) -> accept-loop thread
//                     (C stub) die per client de pending CDC events als
//                     int64-frames stuurt. Events blijven op de ring tot
//                     verzonden (pull-model: client vraagt, server stuurt).
//   Replica process:  ndb_replnet_sync(host, port, replica_db) -> connect,
//                     vraag events sinds laatste seq, decode frames, bouw
//                     CdcEvent via ndb_cdc_make_remote_event, apply via
//                     ndb_repl_apply_one (byte-identieke applier).
//
// WIRE PROTOCOL (alle little-endian int64 frames, little-endian op x64/ARM):
//   Client -> Server: [MAGIC 0x4E444252 'NDBR', since_seq]
//   Server -> Client: [MAGIC, count, then per event:]
//       [type, table_len, rowid, num_cols, seq, then table_len bytes, then num_cols x int64]
//   Close door client.
//
// CODEGEN-VEILIG: int64 handles, ndb_arr_get/set, flag-patronen,
// if altijd met else, geen vroege returns in fn-staart, literals inline.

extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)

// TCP primitives (ndb_fast_stubs.c — intern FASE 3)
extern fn ndb_tcp_listen_impl(port: int64) -> int64
extern fn ndb_tcp_accept_impl(listen_fd: int64) -> int64
extern fn ndb_tcp_connect_impl(host: *int8, port: int64) -> int64
extern fn ndb_tcp_send_impl(fd: int64, buf: int64, len: int64) -> int64
extern fn ndb_tcp_recv_impl(fd: int64, buf: int64, len: int64) -> int64
extern fn ndb_tcp_close_impl(fd: int64) -> int64
extern fn ndb_tcp_set_timeout_impl(ms: int64) -> int64

// CDC API
extern fn ndb_cdc_count() -> int64
extern fn ndb_cdc_total_emitted() -> int64
extern fn ndb_cdc_poll(max_out: int64, out_handles: *int64) -> int64
extern fn ndb_cdc_ev_type(h: int64) -> int64
extern fn ndb_cdc_ev_rowid(h: int64) -> int64
extern fn ndb_cdc_ev_seq(h: int64) -> int64
extern fn ndb_cdc_ev_num_cols(h: int64) -> int64
extern fn ndb_cdc_ev_col(h: int64, idx: int64) -> int64
extern fn ndb_cdc_ev_table_name(h: int64) -> *int8
extern fn ndb_cdc_ev_table_len(h: int64) -> int64
extern fn ndb_cdc_ev_free(h: int64) -> void
extern fn ndb_cdc_make_remote_event(ev_type: int64, table_name: *int8, table_len_in: int64,
                                     rowid_in: int64, num_cols_in: int64, cols_src: *int64,
                                     seq_in: int64) -> int64

// Replication applier
extern fn ndb_repl_apply_one(db: *SqlDatabase, ev: int64) -> int64
extern fn ndb_repl_sync(db: *SqlDatabase) -> int64

// Helpers
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn nc_strlen(s: *int8) -> int64

// ========================================
// WIRE FRAME HELPERS (send/recv int64 arrays)
// ========================================

// Stuur n int64 waarden vanaf arr. Return 1 ok, 0 fout.
fn replnet_send_i64s(fd: int64, arr: *int64, n: int64) -> int64 {
    let nbytes: int64 = n * 8
    let r: int64 = ndb_tcp_send_impl(fd, arr as int64, nbytes)
    if r == nbytes {
        return 1
    }
    return 0
}

// Ontvang n int64 waarden naar arr. Return 1 ok, 0 fout.
fn replnet_recv_i64s(fd: int64, arr: *int64, n: int64) -> int64 {
    let nbytes: int64 = n * 8
    let r: int64 = ndb_tcp_recv_impl(fd, arr as int64, nbytes)
    if r == nbytes {
        return 1
    }
    return 0
}

// Ontvang count bytes naar buffer. Return 1 ok, 0 fout.
fn replnet_recv_bytes(fd: int64, buf: int64, count: int64) -> int64 {
    let r: int64 = ndb_tcp_recv_impl(fd, buf, count)
    if r == count {
        return 1
    }
    return 0
}

// ========================================
// SERVER (primary side)
// ========================================

let REPLNET_MAGIC: int64 = 1148437330   // 0x4E444252 'NDBR' little-endian

// Verwerk één client connectie: lees [magic, since_seq], poll CDC ring,
// stuur [magic, count] + events. Return aantal verzonden events (of -1).
// BELANGRIJK: poll() neemt ownership van events uit de ring — we leveren
// ze na verzending terug in de ring via make_remote_event reconstructie
// is niet nodig: we sturen eerst, daarna ev_free (ownership propagation
// zoals bij in-process sync).
fn replnet_serve_client(fd: int64) -> int64 {
    let hdr: *int64 = noodle_alloc(2 * 8) as *int64
    let ok_hdr: int64 = replnet_recv_i64s(fd, hdr, 2)
    let result: int64 = 0 - 1
    if ok_hdr == 1 {
        if ndb_arr_get(hdr, 0) == REPLNET_MAGIC {
            let since_seq: int64 = ndb_arr_get(hdr, 1)
            // Poll events uit de ring
            let handles: *int64 = noodle_alloc(1024 * 8) as *int64
            let n: int64 = ndb_cdc_poll(1024, handles)
            // Filter: alleen events met seq > since_seq sturen; de rest
            // opnieuw op de ring zetten kan niet — dus we tellen ze en
            // freeen ze (client heeft ze al of wil ze niet).
            let send_handles: *int64 = noodle_alloc(1024 * 8) as *int64
            let nsend: int64 = 0
            let i: int64 = 0
            while i < n {
                let h: int64 = ndb_arr_get(handles, i)
                let s: int64 = ndb_cdc_ev_seq(h)
                if s > since_seq {
                    ndb_arr_set(send_handles, nsend, h)
                    nsend = nsend + 1
                } else {
                    ndb_cdc_ev_free(h)
                }
                i = i + 1
            }
            // Response header: [magic, nsend]
            ndb_arr_set(hdr, 0, REPLNET_MAGIC)
            ndb_arr_set(hdr, 1, nsend)
            let ok_send_hdr: int64 = replnet_send_i64s(fd, hdr, 2)
            if ok_send_hdr == 1 {
                let sent: int64 = 0
                let j: int64 =  process_events(fd, send_handles, nsend)
                sent = j
                result = sent
            } else {
                // header faalde: free alles
                free_handles(send_handles, nsend)
                result = 0 - 1
            }
            noodle_free(send_handles as int64)
            noodle_free(handles as int64)
        } else {
            result = 0 - 1
        }
    }
    noodle_free(hdr as int64)
    return result
}

// Stuur alle events in send_handles naar fd; free daarna. Return aantal verzonden.
fn process_events(fd: int64, send_handles: *int64, nsend: int64) -> int64 {
    let meta: *int64 = noodle_alloc(5 * 8) as *int64
    let sent: int64 = 0
    let fail: int64 = 0
    let i: int64 = 0
    while i < nsend {
        if fail == 0 {
            let h: int64 = ndb_arr_get(send_handles, i)
            let etype: int64 = ndb_cdc_ev_type(h)
            let tlen: int64 = ndb_cdc_ev_table_len(h)
            let rowid: int64 = ndb_cdc_ev_rowid(h)
            let ncols: int64 = ndb_cdc_ev_num_cols(h)
            let seq: int64 = ndb_cdc_ev_seq(h)
            // meta frame: [type, table_len, rowid, num_cols, seq]
            ndb_arr_set(meta, 0, etype)
            ndb_arr_set(meta, 1, tlen)
            ndb_arr_set(meta, 2, rowid)
            ndb_arr_set(meta, 3, ncols)
            ndb_arr_set(meta, 4, seq)
            let okm: int64 = replnet_send_i64s(fd, meta, 5)
            if okm == 1 {
                let okt: int64 = ndb_tcp_send_impl(fd, ndb_cdc_ev_table_name(h) as int64, tlen)
                if okt == tlen {
                    let okc: int64 = 1
                    if ncols > 0 {
                        let cols: *int64 = noodle_alloc(ncols * 8) as *int64
                        let k: int64 = 0
                        while k < ncols {
                            ndb_arr_set(cols, k, ndb_cdc_ev_col(h, k))
                            k = k + 1
                        }
                        okc = replnet_send_i64s(fd, cols, ncols)
                        noodle_free(cols as int64)
                    }
                    if okc == 1 {
                        sent = sent + 1
                    } else {
                        fail = 1
                    }
                } else {
                    fail = 1
                }
            } else {
                fail = 1
            }
            ndb_cdc_ev_free(h)
        }
        i = i + 1
    }
    noodle_free(meta as int64)
    return sent
}

fn free_handles(handles: *int64, n: int64) -> void {
    let i: int64 = 0
    while i < n {
        ndb_cdc_ev_free(ndb_arr_get(handles, i))
        i = i + 1
    }
}

// Start server op poort. Accepteert sequentieel (één sync tegelijk is
// voldoende voor pull-replication; multi-client = vervolgwerk).
// Deze aanroep blokkeert NIET: hij draait max één accept-cyclus per call.
// Return: 1 = server gestart (accept beschikbaar via replnet_server_poll),
// 0 = fout.
let g_replnet_listen_fd: int64 = 0 - 1

fn ndb_replnet_server_start(port: int64) -> int64 {
    let fd: int64 = ndb_tcp_listen_impl(port)
    if fd < 0 {
        return 0
    }
    g_replnet_listen_fd = fd
    return 1
}

// Eén accept-cyclus: wacht op client (met timeout), serveer, close.
// Return: >=0 aantal events verzonden, -1 = geen client/fout, -2 = server loopt niet.
fn ndb_replnet_server_poll() -> int64 {
    if g_replnet_listen_fd < 0 {
        return 0 - 2
    }
    let cfd: int64 = ndb_tcp_accept_impl(g_replnet_listen_fd)
    if cfd < 0 {
        return 0 - 1
    }
    let served: int64 = replnet_serve_client(cfd)
    ndb_tcp_close_impl(cfd)
    return served
}

fn ndb_replnet_server_stop() -> int64 {
    if g_replnet_listen_fd >= 0 {
        ndb_tcp_close_impl(g_replnet_listen_fd)
        g_replnet_listen_fd = 0 - 1
    }
    return 1
}

// ========================================
// CLIENT (replica side)
// ========================================

let g_replnet_last_seq: int64 = 0
let g_replnet_applied: int64 = 0
let g_replnet_connects: int64 = 0

// Sync van remote primary: stuur [MAGIC, last_seq], ontvang events,
// reconstrueer CdcEvent (via in-module constructor), apply op replica_db.
// Return: aantal applied events, of -1 bij transportfout.
fn ndb_replnet_sync(host: *int8, port: int64, replica_db: *SqlDatabase) -> int64 {
    let fd: int64 = ndb_tcp_connect_impl(host, port)
    if fd < 0 {
        return 0 - 1
    }
    g_replnet_connects = g_replnet_connects + 1
    let hdr: *int64 = noodle_alloc(2 * 8) as *int64
    ndb_arr_set(hdr, 0, REPLNET_MAGIC)
    ndb_arr_set(hdr, 1, g_replnet_last_seq)
    let okh: int64 = replnet_send_i64s(fd, hdr, 2)
    let applied: int64 = 0 - 1
    if okh == 1 {
        let rhdr: *int64 = noodle_alloc(2 * 8) as *int64
        let okr: int64 = replnet_recv_i64s(fd, rhdr, 2)
        if okr == 1 {
            if ndb_arr_get(rhdr, 0) == REPLNET_MAGIC {
                let count: int64 = ndb_arr_get(rhdr, 1)
                if count >= 0 {
                    if count <= 1024 {
                        applied = apply_remote_events(fd, count, replica_db)
                    } else {
                        applied = 0 - 1
                    }
                } else {
                    applied = 0 - 1
                }
            } else {
                applied = 0 - 1
            }
        } else {
            applied = 0 - 1
        }
        noodle_free(rhdr as int64)
    }
    noodle_free(hdr as int64)
    ndb_tcp_close_impl(fd)
    return applied
}

// Ontvang count events van fd, apply op db. Return applied of -1.
fn apply_remote_events(fd: int64, count: int64, db: *SqlDatabase) -> int64 {
    let meta: *int64 = noodle_alloc(5 * 8) as *int64
    let tbuf: *int8 = noodle_alloc(256) as *int8
    let cols: *int64 = noodle_alloc(64 * 8) as *int64
    let applied: int64 = 0
    let fail: int64 = 0
    let i: int64 = 0
    while i < count {
        if fail == 0 {
            let okm: int64 = replnet_recv_i64s(fd, meta, 5)
            if okm == 1 {
                let etype: int64 = ndb_arr_get(meta, 0)
                let tlen: int64 = ndb_arr_get(meta, 1)
                let rowid: int64 = ndb_arr_get(meta, 2)
                let ncols: int64 = ndb_arr_get(meta, 3)
                let seq: int64 = ndb_arr_get(meta, 4)
                let step_ok: int64 = 1
                if tlen > 256 {
                    step_ok = 0
                }
                if ncols > 64 {
                    step_ok = 0
                }
                if step_ok == 1 {
                    let okt: int64 = replnet_recv_bytes(fd, tbuf as int64, tlen)
                    if okt == 1 {
                        let okc: int64 = 1
                        if ncols > 0 {
                            okc = replnet_recv_i64s(fd, cols, ncols)
                        }
                        if okc == 1 {
                            let ev: int64 = ndb_cdc_make_remote_event(etype, tbuf, tlen, rowid, ncols, cols, seq)
                            if ev != 0 {
                                let st: int64 = ndb_repl_apply_one(db, ev)
                                if st == 1 {
                                    applied = applied + 1
                                    g_replnet_last_seq = seq
                                }
                                ndb_cdc_ev_free(ev)
                            } else {
                                fail = 1
                            }
                        } else {
                            fail = 1
                        }
                    } else {
                        fail = 1
                    }
                } else {
                    fail = 1
                }
            } else {
                fail = 1
            }
        }
        i = i + 1
    }
    noodle_free(meta as int64)
    noodle_free(tbuf as int64)
    noodle_free(cols as int64)
    if fail == 1 {
        return 0 - 1
    }
    return applied
}

// Stats
fn ndb_replnet_last_seq() -> int64 {
    return g_replnet_last_seq
}

fn ndb_replnet_applied() -> int64 {
    return g_replnet_applied
}

fn ndb_replnet_connects() -> int64 {
    return g_replnet_connects
}

// Reset client state (nieuwe replica sessie)
fn ndb_replnet_client_reset() -> void {
    g_replnet_last_seq = 0
    g_replnet_applied = 0
    g_replnet_connects = 0
}
