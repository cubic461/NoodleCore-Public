/*
 * ndb_parallel.c -- NDB Parallel Query Execution (internal-ref, fase 1)
 *
 * KILLER FEATURE: queries parallel over meerdere cores.
 *
 * Architectuur (internal-ref fase 1):
 *   - Persistent pthread worker pool (lazy init bij eerste parallelle
 *     query; pool groeit monotoor, extra workers slapen).
 *   - Parallel two-phase scan over de columnar cache (internal-ref):
 *       fase 1: elke worker scant een contiguous row-range, schrijft
 *               matches in een PRIVATE buffer (geen locks in de hot loop);
 *       fase 2: main concateneert de buffers in worker-volgorde = row-
 *               volgorde -> deterministische output, identiek aan serieel.
 *   - Parallel aggregation (partial + merge): elke worker berekent lokale
 *     SUM/COUNT/MAX/MIN; main merged. INTEGER: associatief -> bit-identiek
 *     aan serieel. REAL SUM: som-deelpartials in vaste worker-volgorde
 *     (deterministisch; kan 1-ulp afwijken van seriële rij-volgorde —
 *     tests gebruiken fp-exacte data zodat resultaten exact gelijk zijn).
 *   - Auto-fallback: onder de row-threshold (default 64K) of bij 1 core
 *     draait de bestaande seriële loop -> geen gedragsverandering voor
 *     kleine queries. Elke hook geeft -1 terug -> caller valt terug.
 *
 * Hooks (aangeroepen vanuit ndb_columnar.c, ABI-onafhankelijk):
 *   ndb_par_scan()          - single predicate
 *   ndb_par_scan_multi()    - AND-chain predicates
 *   ndb_par_aggregate()     - partial+merge aggregation
 * Return -1 = "niet mijn ding" -> caller doet serieel verder.
 *
 * Configuratie: PRAGMA threads = N  (N=0 uit, N>=1 aan met N participants,
 * N=-1 auto = fysieke cores). Default UIT (opt-in, zelfde discipline als
 * JIT internal-ref). PRAGMA parallel_stats -> diagnostiek.
 *
 * Work-stealing scheduler + NUMA-aware = internal-ref fase 2/3. Fase 1 gebruikt
 * static range partitioning — voldoende voor uniforme scans/aggregates.
 *
 * Copyright (c) 2026 Michael van Erp. All rights reserved.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <pthread.h>

/* ── Config + stats ──────────────────────────────────────────────────── */

static int64_t g_par_max_workers = 0;        /* 0 = uit, -1 = auto (cores) */
static int64_t g_par_enabled = 0;            /* default UIT: opt-in */
static int64_t g_par_row_threshold = 65536;  /* daaronder: serial */

static int64_t g_par_queries = 0;
static int64_t g_par_rows_touched = 0;
static int64_t g_par_fallbacks = 0;
static int64_t g_par_active_workers = 0;

int64_t ndb_par_hw_cores(void) {
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    if (n <= 0) return 1;
    return (int64_t)n;
}

int64_t ndb_par_active_workers(void) { return g_par_active_workers; }
int64_t ndb_par_enabled(void) { return g_par_enabled; }
int64_t ndb_par_get_workers(void) { return g_par_max_workers; }
int64_t ndb_par_threshold_get(void) { return g_par_row_threshold; }

void ndb_par_set_workers(int64_t n) {
    if (n < -1) n = -1;
    if (n > 64) n = 64;
    g_par_max_workers = n;
    if (n == 0) {
        g_par_enabled = 0;
    } else {
        g_par_enabled = 1;
    }
}

void ndb_par_threshold_set(int64_t n) {
    if (n < 0) n = 0;
    g_par_row_threshold = n;
}

void ndb_par_stats(int64_t* queries, int64_t* rows, int64_t* fallbacks,
                   int64_t* workers, int64_t* hw) {
    if (queries)   *queries   = g_par_queries;
    if (rows)      *rows      = g_par_rows_touched;
    if (fallbacks) *fallbacks = g_par_fallbacks;
    if (workers)   *workers   = g_par_active_workers;
    if (hw)        *hw        = ndb_par_hw_cores();
}

void ndb_par_reset_stats(void) {
    g_par_queries = 0;
    g_par_rows_touched = 0;
    g_par_fallbacks = 0;
}

/* ── Worker pool ─────────────────────────────────────────────────────── */

#define PAR_MAX_WORKERS 64

typedef struct ParJob ParJob;
struct ParJob {
    void (*run)(ParJob* j, int64_t wid);
};

typedef struct {
    pthread_t thread;
    int64_t   wid;
    int64_t   running;
    int64_t   done_gen;   /* internal-ref fix: epoch per worker */
} ParWorker;

static ParWorker g_par_pool[PAR_MAX_WORKERS];
static int64_t   g_par_pool_size = 0;   /* gespawnde workers (excl. main) */
static ParJob*   g_par_job = NULL;
static pthread_mutex_t g_par_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  g_par_cv_work = PTHREAD_COND_INITIALIZER;
static pthread_cond_t  g_par_cv_done = PTHREAD_COND_INITIALIZER;
static int64_t   g_par_generation = 0;
static int64_t   g_par_shutdown = 0;

/* ── internal-ref: fork-veiligheid (27sep) ────────────────────────────────
 * g_par_mu + condvars zijn process-global; een fork terwijl de pool-mutex
 * vastzat levert het kind een dead-locked mutex (thread die hem vrij zou
 * geven bestaat daar niet). POSIX-herstel: atfork prepare lockt, parent
 * unlockt, child herinitialiseert mutex + condvars (kind heeft per
 * definitie geen workers — de pool-arrays worden als leeg gemarkeerd door
 * g_par_shutdown=1 zodat een par-call in het kind netjes serieel valt
 * i.p.v. te wachten op workers die nooit bestaan). */
static void ndb1194_par_atfork_prepare(void) {
    pthread_mutex_lock(&g_par_mu);
}
static void ndb1194_par_atfork_parent(void) {
    pthread_mutex_unlock(&g_par_mu);
}
static void ndb1194_par_atfork_child(void) {
    pthread_mutex_t mf = PTHREAD_MUTEX_INITIALIZER;
    pthread_cond_t  cw = PTHREAD_COND_INITIALIZER;
    pthread_cond_t  cd = PTHREAD_COND_INITIALIZER;
    g_par_mu = mf;
    g_par_cv_work = cw;
    g_par_cv_done = cd;
    /* Kind: worker-threads bestaan niet — pool als down markeren zodat
     * par_exec in het kind de seriële fallback pakt (par-wachten zou
     * eeuwig hangen op condvars zonder signaleerder). */
    g_par_pool_size = 0;
    g_par_shutdown = 1;
    g_par_job = NULL;
}
__attribute__((constructor)) static void ndb1194_par_atfork_register(void) {
    pthread_atfork(ndb1194_par_atfork_prepare, ndb1194_par_atfork_parent,
                   ndb1194_par_atfork_child);
}

static void* par_worker_main(void* arg) {
    ParWorker* w = (ParWorker*)arg;
    int64_t wid = w->wid;
    int64_t seen_gen = -1;
    for (;;) {
        pthread_mutex_lock(&g_par_mu);
        while (!g_par_shutdown &&
               (g_par_job == NULL || seen_gen == g_par_generation)) {
            pthread_cond_wait(&g_par_cv_work, &g_par_mu);
        }
        if (g_par_shutdown) {
            pthread_mutex_unlock(&g_par_mu);
            return NULL;
        }
        ParJob* j = g_par_job;
        int64_t gen = g_par_generation;
        w->running = 1;
        pthread_mutex_unlock(&g_par_mu);

        j->run(j, wid);

        pthread_mutex_lock(&g_par_mu);
        w->running = 0;
        seen_gen = gen;
        w->done_gen = gen;              /* epoch i.p.v. globale teller */
        pthread_cond_broadcast(&g_par_cv_done);
        pthread_mutex_unlock(&g_par_mu);
    }
}

/* Groei de pool naar `want` workers (excl. main). Return: participants. */
static int64_t par_pool_ensure(int64_t want) {
    if (want > PAR_MAX_WORKERS) want = PAR_MAX_WORKERS;
    if (want < 1) return 1;
    if (want <= g_par_pool_size) return g_par_pool_size + 1;

    pthread_mutex_lock(&g_par_mu);
    g_par_shutdown = 0;
    int64_t start = g_par_pool_size;
    int64_t spawned = 0;
    for (int64_t i = start; i < want; i++) {
        g_par_pool[i].wid = i;
        g_par_pool[i].running = 0;
        g_par_pool[i].done_gen = -1;
        if (pthread_create(&g_par_pool[i].thread, NULL, par_worker_main,
                           &g_par_pool[i]) == 0) {
            spawned++;
        } else {
            break;   /* degrade graceful: minder workers */
        }
    }
    g_par_pool_size = start + spawned;
    pthread_mutex_unlock(&g_par_mu);
    return g_par_pool_size + 1;
}

/* Voer job uit met n_participants deelnemers (main = laatste wid).
 * Blokkeert tot alle workers klaar zijn.
 * internal-ref fix: main houdt de mutex NIET vast tijdens zijn eigen chunk —
 * anders kunnen workers niet starten tot main klaar is (speedup-cap ~2x,
 * gemeten: workers=2 was 5x LANGZAMER dan serieel). Per-worker done_gen
 * epoch i.p.v. gedeelde teller: geen reset-race tussen generaties. */
static void par_run_job(ParJob* j, int64_t n_participants) {
    int64_t n_workers = n_participants - 1;
    if (n_workers <= 0) {
        j->run(j, 0);
        return;
    }
    pthread_mutex_lock(&g_par_mu);
    g_par_job = j;
    g_par_generation++;
    pthread_cond_broadcast(&g_par_cv_work);
    pthread_mutex_unlock(&g_par_mu);          /* vrijgeven vóór main chunk */

    j->run(j, g_par_pool_size);               /* main werkt mee, lock-vrij */

    pthread_mutex_lock(&g_par_mu);
    for (;;) {
        int64_t done = 0;
        for (int64_t i = 0; i < g_par_pool_size; i++) {
            if (g_par_pool[i].done_gen >= g_par_generation) done++;
        }
        if (done >= n_workers) break;
        pthread_cond_wait(&g_par_cv_done, &g_par_mu);
    }
    g_par_job = NULL;
    pthread_mutex_unlock(&g_par_mu);
}

/* Beslis parallel of serieel; returnt participants of -1 (serieel). */
static int64_t par_decide(int64_t n_rows) {
    if (!g_par_enabled) return -1;
    if (n_rows < g_par_row_threshold) {
        g_par_fallbacks++;
        return -1;
    }
    int64_t want = g_par_max_workers;
    if (want < 0) want = ndb_par_hw_cores();
    if (want < 2) {
        g_par_fallbacks++;
        return -1;
    }
    int64_t participants = par_pool_ensure(want - 1);
    if (participants < 2) {
        g_par_fallbacks++;
        return -1;
    }
    return participants;
}

/* ── Two-phase parallel scan ─────────────────────────────────────────── */

#define PAR_MAX_PREDS 16

/* internal-ref: persistente per-worker scan buffers (grow-only).
 * Fase 1 malloc'te/freede per call per worker een wbuf. Bij grote ranges
 * (>= mmap-drempel, bijv. 800KB x 21 workers) kostte ElKE call mmap+munmap,
 * zero-fill page faults en TLB-shootdowns over alle cores: gemeten 4.5x
 * CPU-amplificatie en wall-time ONDER serieel (N=2M: part=20 4785us vs
 * serieel 2287us). Grow-only reuse = nul allocaties in steady state.
 * Totale footprint <= 8 * n_rows bytes (caps sommeren tot n_rows). */
static int64_t* g_par_wbuf[PAR_MAX_WORKERS + 1];
static int64_t  g_par_wbuf_cap[PAR_MAX_WORKERS + 1];

/* Alleen aangeroepen vanaf main (setup, vóór par_run_job) — workers lezen
 * j->wbuf[w] alleen. Return buffer met capaciteit >= need, of NULL bij OOM. */
static int64_t* par_wbuf_get(int64_t w, int64_t need) {
    if (need < 1) need = 1;
    if (g_par_wbuf_cap[w] >= need) return g_par_wbuf[w];
    int64_t* p = (int64_t*)realloc(g_par_wbuf[w],
                                   sizeof(int64_t) * (size_t)need);
    if (!p) return NULL;            /* OOM: caller valt terug op serieel */
    g_par_wbuf[w] = p;
    g_par_wbuf_cap[w] = need;
    return p;
}

typedef struct {
    int64_t op;
    int64_t literal;
    const int64_t* values;
} ScanPred;

typedef struct {
    ParJob base;
    ScanPred preds[PAR_MAX_PREDS];
    int64_t n_preds;
    int64_t n_rows;
    int64_t max_out;
    int64_t nth;
    const int64_t* row_ptrs;
    int64_t* wbuf[PAR_MAX_WORKERS + 1];
    int64_t wcount[PAR_MAX_WORKERS + 1];
} ScanJob;

static int pred_match_i(const ScanPred* p, int64_t val) {
    switch (p->op) {
        case 14: return val == p->literal;   /* CC_OP_EQ */
        case 15: return val != p->literal;   /* CC_OP_NE */
        case 16: return val <  p->literal;   /* CC_OP_LT */
        case 17: return val >  p->literal;   /* CC_OP_GT */
        case 18: return val <= p->literal;   /* CC_OP_LE */
        case 19: return val >= p->literal;   /* CC_OP_GE */
        default: return 0;
    }
}

static void scan_run(ParJob* jb, int64_t wid) {
    ScanJob* j = (ScanJob*)jb;
    int64_t n = j->n_rows;
    int64_t nth = j->nth;
    int64_t lo = (n * wid) / nth;
    int64_t hi = (n * (wid + 1)) / nth;
    int64_t* out = j->wbuf[wid];
    int64_t cap = j->max_out;
    const int64_t* rp = j->row_ptrs;
    const ScanPred* p0 = &j->preds[0];
    const int64_t* v0 = p0->values;
    int64_t cnt = 0;

    if (!out) {
        j->wcount[wid] = 0;
        return;
    }

    if (j->n_preds == 1) {
        int64_t op = p0->op;
        int64_t lit = p0->literal;
        int64_t i = lo;
        switch (op) {
            case 14:
                for (; i < hi; i++) {
                    if (v0[i] == lit) { if (cnt < cap) out[cnt] = rp[i]; cnt++; }
                }
                break;
            case 15:
                for (; i < hi; i++) {
                    if (v0[i] != lit) { if (cnt < cap) out[cnt] = rp[i]; cnt++; }
                }
                break;
            case 16:
                for (; i < hi; i++) {
                    if (v0[i] < lit) { if (cnt < cap) out[cnt] = rp[i]; cnt++; }
                }
                break;
            case 17:
                for (; i < hi; i++) {
                    if (v0[i] > lit) { if (cnt < cap) out[cnt] = rp[i]; cnt++; }
                }
                break;
            case 18:
                for (; i < hi; i++) {
                    if (v0[i] <= lit) { if (cnt < cap) out[cnt] = rp[i]; cnt++; }
                }
                break;
            case 19:
                for (; i < hi; i++) {
                    if (v0[i] >= lit) { if (cnt < cap) out[cnt] = rp[i]; cnt++; }
                }
                break;
            default:
                break;
        }
    } else {
        for (int64_t i = lo; i < hi; i++) {
            if (!pred_match_i(p0, v0[i])) continue;
            int64_t all_pass = 1;
            int64_t p = 1;
            while (p < j->n_preds && all_pass == 1) {
                if (!pred_match_i(&j->preds[p], j->preds[p].values[i])) {
                    all_pass = 0;
                }
                p++;
            }
            if (all_pass == 1) {
                if (cnt < cap) out[cnt] = rp[i];
                cnt++;
            }
        }
    }
    j->wcount[wid] = cnt;
}

/* Single-predicate parallel scan. -1 = caller moet serieel doen. */
int64_t ndb_par_scan(const int64_t* values, const int64_t* row_ptrs,
                     int64_t n_rows, int64_t op, int64_t literal,
                     int64_t* out_ptrs, int64_t max_out) {
    int64_t participants = par_decide(n_rows);
    if (participants < 0) return -1;
    if (op < 14 || op > 19) return -1;

    ScanJob j;
    memset(&j, 0, sizeof j);
    j.base.run = scan_run;
    j.preds[0].op = op;
    j.preds[0].literal = literal;
    j.preds[0].values = values;
    j.n_preds = 1;
    j.n_rows = n_rows;
    j.max_out = max_out;
    j.nth = participants;
    j.row_ptrs = row_ptrs;

    int64_t w = 0;
    while (w < participants) {
        int64_t lo = (n_rows * w) / participants;
        int64_t hi = (n_rows * (w + 1)) / participants;
        int64_t range = hi - lo;
        int64_t cap = range;
        if (cap > max_out) cap = max_out;
        if (cap < 1) cap = 1;
        int64_t* buf = par_wbuf_get(w, cap);
        if (!buf) return -1;        /* OOM: expliciete seriële fallback */
        j.wbuf[w] = buf;
        j.wcount[w] = 0;
        w++;
    }

    par_run_job(&j.base, participants);

    int64_t pos = 0;
    w = 0;
    while (w < participants) {
        int64_t wcnt = j.wcount[w];
        int64_t room = max_out - pos;             /* globale first-max_out
                                                     * semantiek, zoals serieel */
        if (room < 0) room = 0;
        if (wcnt > room) wcnt = room;
        if (wcnt > 0) {
            memcpy(&out_ptrs[pos], j.wbuf[w], sizeof(int64_t) * (size_t)wcnt);
            pos += wcnt;
        }
        w++;
    }

    g_par_queries++;
    g_par_rows_touched += n_rows;
    g_par_active_workers = participants;
    return pos;
}

/* Multi-predicate (AND-chain) parallel scan. -1 = serieel. */
int64_t ndb_par_scan_multi(const int64_t* const* col_data, int64_t n_cols_avail,
                           const int64_t* cols, const int64_t* ops,
                           const int64_t* vals, int64_t n_preds,
                           const int64_t* row_ptrs, int64_t n_rows,
                           int64_t* out_ptrs, int64_t max_out) {
    if (n_preds < 2 || n_preds > PAR_MAX_PREDS) return -1; /* 1 pred -> ndb_par_scan */
    int64_t p = 0;
    while (p < n_preds) {
        if (cols[p] < 0 || cols[p] >= n_cols_avail) return -1;
        if (ops[p] < 14 || ops[p] > 19) return -1;
        p++;
    }
    int64_t participants = par_decide(n_rows);
    if (participants < 0) return -1;

    ScanJob j;
    memset(&j, 0, sizeof j);
    j.base.run = scan_run;
    p = 0;
    while (p < n_preds) {
        j.preds[p].op = ops[p];
        j.preds[p].literal = vals[p];
        j.preds[p].values = col_data[cols[p]];
        p++;
    }
    j.n_preds = n_preds;
    j.n_rows = n_rows;
    j.max_out = max_out;
    j.nth = participants;
    j.row_ptrs = row_ptrs;

    int64_t w = 0;
    while (w < participants) {
        int64_t lo = (n_rows * w) / participants;
        int64_t hi = (n_rows * (w + 1)) / participants;
        int64_t range = hi - lo;
        int64_t cap = range;
        if (cap > max_out) cap = max_out;
        if (cap < 1) cap = 1;
        int64_t* buf = par_wbuf_get(w, cap);
        if (!buf) return -1;        /* OOM: expliciete seriële fallback */
        j.wbuf[w] = buf;
        j.wcount[w] = 0;
        w++;
    }

    par_run_job(&j.base, participants);

    int64_t pos = 0;
    w = 0;
    while (w < participants) {
        int64_t wcnt = j.wcount[w];
        int64_t room = max_out - pos;             /* globale first-max_out
                                                     * semantiek, zoals serieel */
        if (room < 0) room = 0;
        if (wcnt > room) wcnt = room;
        if (wcnt > 0) {
            memcpy(&out_ptrs[pos], j.wbuf[w], sizeof(int64_t) * (size_t)wcnt);
            pos += wcnt;
        }
        w++;
    }

    g_par_queries++;
    g_par_rows_touched += n_rows;
    g_par_active_workers = participants;
    return pos;
}

/* ── Parallel aggregation (partial + merge) ──────────────────────────── */

#define PAR_MAX_AGGS 16

typedef struct {
    ParJob base;
    int64_t n_aggs;
    const int64_t* col_data[PAR_MAX_AGGS];
    int64_t op[PAR_MAX_AGGS];        /* 0=COUNT nz, 1=SUM, 2=MAX, 3=MIN */
    int64_t is_real[PAR_MAX_AGGS];
    int64_t n_rows;
    int64_t nth;
    /* partials per agg per worker */
    int64_t p_acc[PAR_MAX_AGGS][PAR_MAX_WORKERS + 1];  /* sum/max/min */
    int64_t p_cnt[PAR_MAX_AGGS][PAR_MAX_WORKERS + 1];  /* count */
    int64_t p_seen[PAR_MAX_AGGS][PAR_MAX_WORKERS + 1]; /* elementen gezien */
} AggJob;

static void agg_run(ParJob* jb, int64_t wid) {
    AggJob* j = (AggJob*)jb;
    int64_t n = j->n_rows;
    int64_t nth = j->nth;
    int64_t lo = (n * wid) / nth;
    int64_t hi = (n * (wid + 1)) / nth;

    for (int64_t a = 0; a < j->n_aggs; a++) {
        const int64_t* v = j->col_data[a];
        int64_t op = j->op[a];
        int64_t real = j->is_real[a];
        int64_t cnt = 0;
        int64_t acc = 0;
        int64_t seen = 0;

        if (real == 0) {
            for (int64_t i = lo; i < hi; i++) {
                int64_t x = v[i];
                if (op == 0) {
                    if (x != 0) cnt++;
                } else {
                    if (seen == 0) {
                        acc = x;
                        seen = 1;
                    } else {
                        if (op == 1) acc += x;
                        if (op == 2 && x > acc) acc = x;
                        if (op == 3 && x < acc) acc = x;
                    }
                }
            }
        } else {
            /* REAL: bitcast accumulatie (spiegelt ndb_fadd / serial path) */
            for (int64_t i = lo; i < hi; i++) {
                int64_t x = v[i];
                if (op == 0) {
                    if (x != 0) cnt++;
                } else if (op == 1) {
                    union { double d; int64_t i; } ua, ub;
                    ua.i = acc; ub.i = x;
                    ua.d = ua.d + ub.d;
                    acc = ua.i;
                    if (seen == 0) seen = 1;
                } else {
                    union { double d; int64_t i; } ux, um;
                    ux.i = x; um.i = acc;
                    if (seen == 0) {
                        acc = x;
                        seen = 1;
                    } else if (op == 2) {
                        if (ux.d > um.d) acc = x;
                    } else {
                        if (ux.d < um.d) acc = x;
                    }
                }
            }
        }
        j->p_acc[a][wid] = acc;
        j->p_cnt[a][wid] = cnt;
        j->p_seen[a][wid] = seen;
    }
}

/* Parallel aggregate over colcache arrays. -1 = serieel.
 * Semantiek gelijk aan ndb_colcache_aggregate: op 0/1/2/3; op 5 (count-all
 * sentinel) wordt hier NIET afgehandeld — executor substitueert n_rows. */
int64_t ndb_par_aggregate(const int64_t* const* col_data, int64_t n_cols_avail,
                          const int64_t* col_idxs, const int64_t* op_codes,
                          const int64_t* is_real, int64_t n_aggs,
                          int64_t n_rows, int64_t* out, int64_t* first) {
    if (n_aggs < 1 || n_aggs > PAR_MAX_AGGS) return -1;
    for (int64_t a = 0; a < n_aggs; a++) {
        if (col_idxs[a] < 0 || col_idxs[a] >= n_cols_avail) return -1;
        if (op_codes[a] < 0 || op_codes[a] > 3) return -1; /* op 4/5 niet hier */
    }
    int64_t participants = par_decide(n_rows);
    if (participants < 0) return -1;

    AggJob j;
    memset(&j, 0, sizeof j);
    j.base.run = agg_run;
    for (int64_t a = 0; a < n_aggs; a++) {
        j.col_data[a] = col_data[col_idxs[a]];
        j.op[a] = op_codes[a];
        j.is_real[a] = is_real[a];
    }
    j.n_aggs = n_aggs;
    j.n_rows = n_rows;
    j.nth = participants;

    par_run_job(&j.base, participants);

    /* merge partials in vaste worker-volgorde (deterministisch) */
    for (int64_t a = 0; a < n_aggs; a++) {
        int64_t op = j.op[a];
        if (op == 0) {
            int64_t cnt = 0;
            for (int64_t w = 0; w < participants; w++) cnt += j.p_cnt[a][w];
            out[a] = cnt;
        } else if (op == 1) {
            if (j.is_real[a] == 0) {
                int64_t s = 0;
                for (int64_t w = 0; w < participants; w++) s += j.p_acc[a][w];
                out[a] = s;
            } else {
                union { double d; int64_t i; } u;
                double acc = 0.0;
                for (int64_t w = 0; w < participants; w++) {
                    u.i = j.p_acc[a][w];
                    acc += u.d;
                }
                u.d = acc;
                out[a] = u.i;
            }
        } else if (op == 2 || op == 3) {
            int64_t best = 0;
            int64_t any = 0;
            for (int64_t w = 0; w < participants; w++) {
                if (j.p_seen[a][w] == 0) continue;
                if (any == 0) {
                    best = j.p_acc[a][w];
                    any = 1;
                } else {
                    int64_t x = j.p_acc[a][w];
                    if (j.is_real[a] == 0) {
                        if (op == 2 && x > best) best = x;
                        if (op == 3 && x < best) best = x;
                    } else {
                        union { double d; int64_t i; } ux, ub;
                        ux.i = x; ub.i = best;
                        if (op == 2 && ux.d > ub.d) best = x;
                        if (op == 3 && ux.d < ub.d) best = x;
                    }
                }
            }
            if (any == 1) {
                out[a] = best;
                first[a] = 0;
            }
        }
    }

    g_par_queries++;
    g_par_rows_touched += n_rows;
    g_par_active_workers = participants;
    return n_rows;
}
/* ── Parallel materiaal-fase (internal-ref fase 2) ─────────────────────────── */

#define PAR_GATHER_MIN_ROWS 4096
#define ROW_DATA_OFFSET_G 8   /* spiegelt ndb_columnar.c ROW_DATA_OFFSET */

typedef struct {
    ParJob base;
    const int64_t* row_ptrs;
    int64_t ptr_offset;
    int64_t n_fill;
    const int64_t* col_sources;
    int64_t out_cols;
    int64_t nth;
    int64_t* out_flat;
} GatherJob;

static void gather_run(ParJob* jb, int64_t wid) {
    GatherJob* j = (GatherJob*)jb;
    int64_t n = j->n_fill;
    int64_t nth = j->nth;
    int64_t lo = (n * wid) / nth;
    int64_t hi = (n * (wid + 1)) / nth;
    const int64_t* rp = j->row_ptrs + j->ptr_offset;
    const int64_t* cs = j->col_sources;
    int64_t oc = j->out_cols;
    int64_t* out = j->out_flat;

    for (int64_t r = lo; r < hi; r++) {
        int64_t row = rp[r];
        int64_t* data = (int64_t*)*((int64_t*)(row + ROW_DATA_OFFSET_G));
        int64_t base = r * oc;
        for (int64_t c = 0; c < oc; c++) {
            out[base + c] = data[cs[c]];
        }
    }
}

/* Parallelle materiaal-fase: kopieer directe table1-kolommen van match
 * rows naar rs.data. Retourneert 1 = gevuld, -1 = niet mogelijk/te klein
 * -> caller doet de seriële loop. Werkt op de al-gesorteerde/gefilterde
 * match_rows-volgorde (na DISTINCT/ORDER BY/LIMIT): elke worker vult een
 * disjoint rij-range van out_flat -> geen locks. */
int64_t ndb_par_gather_rows(const int64_t* row_ptrs, int64_t ptr_offset,
                            int64_t n_fill, const int64_t* col_sources,
                            const int64_t* col_is_table2, int64_t out_cols,
                            int64_t* out_flat) {
    if (out_cols < 1) return -1;
    if (n_fill < PAR_GATHER_MIN_ROWS) return -1;
    if (!g_par_enabled) return -1;

    /* Alleen als ALLE out-kolommen directe table1-kolommen zijn. */
    for (int64_t c = 0; c < out_cols; c++) {
        if (col_sources[c] < 0) return -1;          /* expressie */
        if (col_is_table2[c] == 1) return -1;       /* join-kolom */
    }

    int64_t participants = par_decide(n_fill);
    if (participants < 0) return -1;

    GatherJob j;
    memset(&j, 0, sizeof j);
    j.base.run = gather_run;
    j.row_ptrs = row_ptrs;
    j.ptr_offset = ptr_offset;
    j.n_fill = n_fill;
    j.col_sources = col_sources;
    j.out_cols = out_cols;
    j.nth = participants;
    j.out_flat = out_flat;

    par_run_job(&j.base, participants);
    g_par_queries++;
    g_par_rows_touched += n_fill;
    g_par_active_workers = participants;
    return 1;
}
