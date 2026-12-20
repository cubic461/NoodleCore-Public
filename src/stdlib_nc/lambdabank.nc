// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// lambdabank.nc — NC stdlib-module: bio-geinspireerde sparse-event lambda-bank
// internal-ref-productisatie van internal-ref-kern (integer-exact bewezen).
// Math (EXP10 gesloten vorm, per-mil int64):
//   M[n]  = som_j lam^(L-1-j) val_j (p_j . Win[:,n])   // update
//   score = (q . Win) . M                              // query-echo
// Checkpoint: per-mil fixed-point (internal-ref: quantisatie ok op bank-niveau,
//   NIET op readout-features).
// Conventies: top-level fn's (internal-ref), geen pointer-ranges (internal-ref).

const LB_LAM_PM: int64 = 995    // lambda = 0.995 per-mil

fn lb_lcg(state: int64) -> int64 {
    return (state * 6364136223846793005 + 1442695040888963407)
}

fn lb_lcg_norm(state: int64) -> int64 {
    let v: int64 = state % 2000
    if v < 0 { v = v + 2000 }
    return v - 1000
}

// Bouw deterministische random projectie Win (D x N), per-mil.
// Retourneert finale LCG-state (voor reproducibiliteit).
fn lb_build_win(seed: int64, D: int64, N: int64, Win: *int64) -> int64 {
    let st: int64 = seed
    for d in range(0, D) {
        for n in range(0, N) {
            st = lb_lcg(st)
            Win[d * N + n] = lb_lcg_norm(st)
        }
    }
    return st
}

// Update bank M (N cellen, per-mil na normalisatie) met L events.
// P: L x D patronen (per-mil), VAL: L amplitudes.
fn lb_update(M: *int64, P: *int64, VAL: *int64, Win: *int64, L: int64, D: int64, N: int64, lam_pm: int64) {
    for n in range(0, N) { M[n] = 0 }
    for j in range(0, L) {
        let w: int64 = 1000
        for k in range(0, L - 1 - j) { w = w * lam_pm / 1000 }
        let s: int64 = w * VAL[j]
        for n in range(0, N) {
            let pj: int64 = 0
            for d in range(0, D) {
                pj = pj + P[j * D + d] * Win[d * N + n]
            }
            M[n] = M[n] + s * pj
        }
    }
    // normaliseer per-mil^3 -> per-mil (overflow-safe voor volgende stappen)
    for n in range(0, N) { M[n] = M[n] / 1000000 }
}

// Query-echo score (per-mil^2): (q . Win) . M
fn lb_score(M: *int64, Q: *int64, Win: *int64, D: int64, N: int64) -> int64 {
    let acc: int64 = 0
    for n in range(0, N) {
        let qw: int64 = 0
        for d in range(0, D) {
            qw = qw + Q[d] * Win[d * N + n]
        }
        acc = acc + qw * M[n]
    }
    return acc
}

// Checkpoint: schaal bank naar int16-bereik (internal-ref: fixed-point op bank =
// OK; quantisatie alleen NIET op readout-features). CK = geclampte cellen.
// Retourneert 0 bij succes.
fn lb_checkpoint(M: *int64, CK: *int64, N: int64) -> int64 {
    // zoek max absolute waarde
    let mx: int64 = 0
    for n in range(0, N) {
        let v: int64 = M[n]
        if v < 0 { v = 0 - v }
        if v > mx { mx = v }
    }
    if mx == 0 { return 1 }
    for n in range(0, N) {
        let c: int64 = M[n] * 32000 / mx
        CK[n] = c
    }
    return 0
}

// Zelftest + demo: D=64 inputs, N=512 cellen, L=24 events.
// Print seen/unseen scores + checkpoint-checksum; exit 0.
fn main() -> int64 {
    let D: int64 = 64
    let N: int64 = 512
    let L: int64 = 24

    let Win: *int64 = alloc(D * N)
    let fin: int64 = lb_build_win(42, D, N, Win)

    // events: patroon j activeert inputs (j*7)%D en (j*7+3)%D, val = (j%5)-2
    let P: *int64 = alloc(L * D)
    let VAL: *int64 = alloc(L)
    for j in range(0, L) {
        for d in range(0, D) { P[j * D + d] = 0 }
        P[j * D + (j * 7) % D] = 1000
        P[j * D + (j * 7 + 3) % D] = 1000
        VAL[j] = (j % 5) - 2
    }

    let M: *int64 = alloc(N)
    lb_update(M, P, VAL, Win, L, D, N, LB_LAM_PM)

    // query 1: patroon van event 4 (gezien, val=+2) -> verwacht hoge echo
    let Q1: *int64 = alloc(D)
    for d in range(0, D) { Q1[d] = 0 }
    Q1[(4 * 7) % D] = 1000
    Q1[(4 * 7 + 3) % D] = 1000
    let s_seen: int64 = lb_score(M, Q1, Win, D, N) / 1000000

    // query 2: ongebruikte inputs 4,11 (geen enkel event raakt ze) -> lage echo
    let Q2: *int64 = alloc(D)
    for d in range(0, D) { Q2[d] = 0 }
    Q2[4] = 1000
    Q2[11] = 1000
    let s_unseen: int64 = lb_score(M, Q2, Win, D, N) / 1000000

    // checkpoint + checksum
    let CK: *int64 = alloc(N)
    let ckstat: int64 = lb_checkpoint(M, CK, N)
    let cks: int64 = 0
    for n in range(0, N) { cks = cks + CK[n] }

    print(s_seen)
    print(s_unseen)
    print(cks)

    // discriminatiebewijs: seen > unseen (anders faal exit 1)
    if s_seen > s_unseen {
        if ckstat == 0 { return 0 }
    }
    return 1
}
