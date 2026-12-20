#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
/* internal-ref: M_PI is niet gegarandeerd onder strict -std; forceer de define
 * (macOS glibc/BSD headers zijn hier-in inconsistent per SDK). */
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#include <errno.h>
#include <unistd.h>
#include <time.h>
#include <sys/time.h>  /* internal-ref: gettimeofday voor now()-micros */
#include <sys/mman.h>  /* internal-ref: msync-gebaseerde readability-probe (vervangt access()-CWD-probe) */

/* internal-ref JIT-3: batch-pool allocator voor INSERT-kernels.
 * Een gecompileerde batch-INSERT kernel vraagt per rij 2 callocs (row
 * struct + data array) — dat bleek de dominante kost (11M rows/s
 * ceiling). De pool doet EEN calloc per batch en deelt die in slices;
 * noodle_free op een slice decrementeert de refcount, bij 0 pas echt
 * ndb7_free((int64_t)(intptr_t)). Volledig backward-compatibel: alle bestaande noodle_free
 * calls op non-pool pointers doen gewoon ndb7_free((int64_t)(intptr_t)).
 *
 * Registry: open-addressing hash op pool-base adres. */
#define NDB_POOL_SLOTS 512
typedef struct {
    int64_t base;      /* pool blok adres (key, 0 = leeg) */
    int64_t size;      /* totale blok size */
    int64_t refcount;  /* slices outstanding */
} NdbPoolEnt;
static NdbPoolEnt g_ndb_pool[NDB_POOL_SLOTS] = {0};
static int64_t g_ndb_pool_count = 0;   /* actieve entries (fast-path) */

/* Registreer pool blok. Return 1 bij succes, 0 = registry vol (caller
 * valt terug op gewone allocs). */
int ndb_pool_register(int64_t base, int64_t size, int64_t refcount) {
    if (!base) return 0;
    for (int64_t i = 0; i < NDB_POOL_SLOTS; i++) {
        if (g_ndb_pool[i].base == 0) {
            g_ndb_pool[i].base = base;
            g_ndb_pool[i].size = size;
            g_ndb_pool[i].refcount = refcount;
            g_ndb_pool_count++;
            return 1;
        }
    }
    return 0;
}

/* Zoek pool-entry waarin ptr valt. Return slot of -1.
 * Early exit na count bezochte non-zero entries. */
static int ndb_pool_find(int64_t ptr) {
    if (!ptr) return -1;
    int64_t seen = 0;
    for (int64_t i = 0; i < NDB_POOL_SLOTS && seen < g_ndb_pool_count; i++) {
        if (g_ndb_pool[i].base != 0) {
            if (ptr >= g_ndb_pool[i].base &&
                ptr < g_ndb_pool[i].base + g_ndb_pool[i].size) {
                return (int)i;
            }
            seen++;
        }
    }
    return -1;
}

/* noodle_free hook: als ptr in een pool valt -> refcount--. Bij 0:
 * registry-slot leegmaken + echt free(). */
int ndb_pool_release(int64_t ptr) {
    int slot = ndb_pool_find(ptr);
    if (slot < 0) return 0;
    g_ndb_pool[slot].refcount--;
    if (g_ndb_pool[slot].refcount <= 0) {
        free((void*)(intptr_t)g_ndb_pool[slot].base);
        g_ndb_pool[slot].base = 0;
        g_ndb_pool[slot].size = 0;
        g_ndb_pool[slot].refcount = 0;
        g_ndb_pool_count--;
    }
    return 1;
}

/* internal-ref bugfix: nc_to_c.py inline't noodle_free() voor -O2 cross-CU.
 * Deze helper geeft de gegenereerde C-code toegang tot dezelfde pool-
 * aware vrijgave-logica (ndb_pool_release) als de echte noodle_free().
 * Return 1 = ptr zat in een pool (al afgehandeld), 0 = gewone free doen. */
int ndb_pool_release_inline(int64_t ptr) {
    if (ptr == 0) return 0;
    return ndb_pool_release(ptr);
}

/* internal-ref: noodle_alloc/noodle_free — keep using calloc for NDB compatibility.
 * The arena allocator (nc_slab_alloc.c) is available as a separate option
 * for NC programs that need faster small-object allocation, but it is NOT
 * compatible with NDB's transaction snapshot/restore which uses raw free().
 * The arena makes free() a no-op, which breaks txn_free_tables(). */

/* -- internal-ref: large-block freelist ------------------------------------
 * Root cause range-scan-vloer: rs.data (miljoenen int64s) en match-arrays
 * worden per query groot-gecalloc'd en weer bevrijd. macOS libmalloc
 * decommit grote blokken onder geheugendruk (20 threads raken 3x zoveel
 * geheugen), waardoor Elke query opnieuw 843-951 zero-fill page faults
 * nam (~2ms/q van de 5.5ms par-tijd). Freelist hergebruikt grote blokken;
 * calloc-semantiek behouden via memset bij hergebruik (residente pages =
 * gewone writes, geen kernel faults). Geen headers: malloc_size() levert
 * de blokgrootte, dus raw free() elders blijft veilig. Alleen blokken
 * >= NDB_LBLK_MIN: kleine allocs (AST nodes e.d.) blijven exact calloc/
 * free zodat txn-snapshot raw-free paden onaangeroerd blijven. */
#include <pthread.h>
#if defined(__APPLE__)
#include <malloc/malloc.h>
#define NDB_LBLK_SIZEOF(p) ((int64_t)malloc_size((const void*)(intptr_t)(p)))
#else
#include <malloc.h>
#define NDB_LBLK_SIZEOF(p) ((int64_t)malloc_usable_size((void*)(intptr_t)(p)))
#endif
#define NDB_LBLK_MIN   (256 * 1024)      /* blokken < 256KB niet poolen   */
#define NDB_LBLK_MAXN  16                /* max blokken in de lijst      */
#define NDB_LBLK_MAXB  (128LL * 1024 * 1024)  /* max totaal gepoold     */

static pthread_mutex_t g_lblk_mtx = PTHREAD_MUTEX_INITIALIZER;
static void*    g_lblk_ptr[NDB_LBLK_MAXN];
static int64_t  g_lblk_cap[NDB_LBLK_MAXN];
static int      g_lblk_n = 0;
static int64_t  g_lblk_total = 0;
int64_t g_lblk_hits = 0, g_lblk_miss = 0;   /* diagnosable via debugger   */

/* NDB_LBLK_OFF=1 schakelt pooling uit (A/B diagnose). */
static int lblk_off(void) {
    static int cached = -1;
    if (cached < 0) cached = getenv("NDB_LBLK_OFF") ? 1 : 0;
    return cached;
}

/* Push groot blok naar de freelist. 1 = gepoold, 0 = niet (caller free't). */
static int lblk_pool_push(int64_t ptr) {
    if (lblk_off()) return 0;
    int64_t cap = NDB_LBLK_SIZEOF(ptr);
    if (cap < NDB_LBLK_MIN) return 0;
    pthread_mutex_lock(&g_lblk_mtx);
    if (g_lblk_n < NDB_LBLK_MAXN && g_lblk_total + cap <= NDB_LBLK_MAXB) {
        g_lblk_ptr[g_lblk_n] = (void*)(intptr_t)ptr;
        g_lblk_cap[g_lblk_n] = cap;
        g_lblk_n++;
        g_lblk_total += cap;
        pthread_mutex_unlock(&g_lblk_mtx);
        return 1;
    }
    pthread_mutex_unlock(&g_lblk_mtx);
    return 0;
}

/* -- internal-ref: size-class carve pools --------------------------------
 * Audit 19sep (internal-ref): 161 B/rij bij 1M-rijen load; ~30 B/rij is pure
 * allocator-mechanica (nano-malloc quantum-rounding op SqlRow 56 B +
 * data-array + 16 B header per C-side TEXT-strdup). Size-class pools
 * carven EXACT-passende slots (8-byte ladder) uit 64 KB calloc-blokken:
 * geen per-chunk header, geen afronding, geen fragmentatie tussen
 * chunks. Werkt VOLLEDIG op de allocator-laag — geen row-layout-
 * wijziging, geen stride-risico (internal-ref/832-klasse blijft buiten schot).
 *
 * Correctheids-contract:
 *  - calloc-semantiek: verse blokken komen uit calloc(0-gevuld); bij
 *    hergebruik uit de freelist memset'en we het hele slot.
 *  - veilig mengen met legacy free(): sc_release() range-checkt eerst;
 *    onbekende pointers vallen door naar free() — batch-calloc-rijen
 *    (ndb_batch_insert), internal-ref JIT-blokken, columnar-buffers en alle
 *    eigen malloc/free-paren elders blijven exact zo werkend als nu.
 *  - reclaim (internal-ref DELETE-churn): blok live==0 → memmove-close +
 *    echt free() — RSS zakt terug, her-insert hergebruikt.
 *  - thread-safety: één mutex (zelfde patroon als g_lblk_mtx).
 *  - kill-switch: NDB_SC_OFF=1 (A/B-diagnose, analoog aan NDB_LBLK_OFF).
 *
 * Blok-metadáta leeft BUITEN het blok (sorted-by-base array per class,
 * binary search slot→blok is O(log n)); de 64 KB zijn 100% slots.
 * Vrije slots dragen de freelist als int32 slot-index in de eerste 4
 * bytes (minimale slotgrootte is 16 B). */
#define NDB_SC_MAXSZ    256
#define NDB_SC_BLOCK    (64 * 1024)

typedef struct {
    void*    raw;        /* originele calloc-pointer (om te free'en)    */
    char*    base;       /* eerste slot-adres                          */
    uint32_t slot_size;
    uint32_t nslots;
    uint32_t bumped;     /* bump-cursor voor verse slots                */
    uint32_t live;       /* uitstaande slots (0 → blok vrijgeven)       */
    uint32_t free_head;  /* slot-idx LIFO-head, UINT32_MAX = leeg       */
    int32_t  active_next;/* volglijst van blokken mét capaciteit        */
    uint8_t* state;      /* internal-ref r3: per-slot bitmap 0=FREE 1=ALLOC */
} ScBlk;

typedef struct {
    ScBlk*   blocks;     /* sorted op base (binary search)              */
    uint32_t nblocks, capblocks;
    int32_t  active_head;/* blok-idx met vrije capaciteit, -1 = geen    */
} ScClass;

#define NDB_SC_NCLASS   ((NDB_SC_MAXSZ / 8) + 1)
static ScClass g_sc[NDB_SC_NCLASS];
static uint64_t g_sc_active_lo = 0;  /* bitmask: klasse c heeft blokken */
static pthread_mutex_t g_sc_mtx = PTHREAD_MUTEX_INITIALIZER;

/* -- internal-ref: fork-veiligheid (27sep) --------------------------------
 * Root cause fork-kant: g_lblk_mtx en g_sc_mtx zijn process-global. Fork()
 * kopiëert alleen het aanroepende thread; kleedt de mutex eventueel locked
 * achter (parent had hem vast tijdens een alloc/free in een andere thread,
 * of de prepare-hook hieronder houdt hem vast tijdens de fork). Het kind
 * erft dan een vergrendelde mutex -> elke volgende NDB-alloc/free in het
 * kind deadlokt of (bijarena-corruptie) SEGV't. Dit was de S0/FUSE-blokker.
 * POSIX-correct herstel (vereist door het ticket): pthread_atfork:
 *   prepare: beide mutexes locken (consistente staat tijdens de fork)
 *   parent : weer unlocken
 *   child  : mutexes herinitialiseren — het kind start met een schone,
 *            ontgrendelde kop (pools zelf zijn COW-mappings: leesbaar;
 *            schrijvend hergebruik in het kind is veilig zolang de lock
 *            zelf weer functioneert). */
static pthread_mutex_t* ndb1194_mtx_a(void) { return &g_lblk_mtx; }
static pthread_mutex_t* ndb1194_mtx_b(void) { return &g_sc_mtx; }

static void ndb1194_atfork_prepare(void) {
    pthread_mutex_lock(&g_lblk_mtx);
    pthread_mutex_lock(&g_sc_mtx);
}
static void ndb1194_atfork_parent(void) {
    pthread_mutex_unlock(&g_sc_mtx);
    pthread_mutex_unlock(&g_lblk_mtx);
}
static void ndb1194_atfork_child(void) {
    /* Kind herinitialiseert: geen enkele andere thread bestaat hier,
     * dus init kan niet racen. PTHREAD_MUTEX_INITIALIZER herstelt de
     * ontgrendelde toestand zonder de pool-arrays te raken. */
    pthread_mutex_t fresh = PTHREAD_MUTEX_INITIALIZER;
    g_lblk_mtx = fresh;
    g_sc_mtx = fresh;
}

__attribute__((constructor)) static void ndb1194_atfork_register(void) {
    pthread_atfork(ndb1194_atfork_prepare, ndb1194_atfork_parent,
                   ndb1194_atfork_child);
}

/* internal-ref instrumentatie (leesbaar via ctypes/debugger) */
int64_t g_noo1007_pool_allocs = 0, g_noo1007_pool_frees = 0;
int64_t g_noo1007_blocks_freed = 0, g_noo1007_fallback_raw = 0;

static int sc_off(void) {
    static int cached = -1;
    if (cached < 0) cached = getenv("NDB_SC_OFF") ? 1 : 0;
    return cached;
}

/* internal-ref fix8: getenv in de free-hot-path kost ~100ns per op (gemeten
 * +32..39% SELECT_WHERE via sample: sc_release_sz dominant). Eénmaal
 * lezen, net als sc_off — debug-guard mag productie niet belasten. */
static int sc_debug(void) {
    static int cached = -1;
    if (cached < 0) cached = getenv("NDB_SC_DEBUG") ? 1 : 0;
    return cached;
}

/* internal-ref 2c fix4: NC `extern fn getenv` codegen't naar nc_getenv maar
 * de NC-runtime definieert die nergens (silent stub). Hier definiëren:
 * callertijdelijke blijft eigendom van de caller (nc leest alleen). */
int64_t nc_getenv(int64_t name) {
    const char *v = getenv((const char *)(intptr_t)name);
    return v ? (int64_t)(intptr_t)v : 0;
}

/* internal-ref: testfase voor de raft-net wire suite (env NOO577_ROLE).
 * De host draait dezelfde binary als meerdere processen met verschillende
 * rollen (P1: 1..3, P2: 4..5, P3: 6) — zie noodledb_test_raft_net.nc. */
int64_t noo577_role(void) {
    const char *v = getenv("NOO577_ROLE");
    return v ? (int64_t)strtol(v, NULL, 10) : 0;
}

static inline uint32_t sc_class_idx(int64_t size) {
    /* size is al afgerond op 8 en geclamped naar [16, NDB_SC_MAXSZ] */
    return (uint32_t)(size / 8);
}

/* Binary search: blok-index waarin ptr valt, of -1. */
static int32_t sc_find_blk(ScClass* cl, char* p) {
    int32_t lo = 0, hi = (int32_t)cl->nblocks - 1;
    while (lo <= hi) {
        int32_t mid = lo + ((hi - lo) >> 1);
        ScBlk* b = &cl->blocks[mid];
        if (p < b->base) hi = mid - 1;
        else if (p >= b->base + (int64_t)b->nslots * b->slot_size) lo = mid + 1;
        else return mid;
    }
    return -1;
}

/* Sorted-insert op base. Groeit met x2. Return blok-idx of -1. */
static int32_t sc_add_blk(ScClass* cl, uint32_t slot_size) {
    if (cl->nblocks == cl->capblocks) {
        uint32_t ncap = cl->capblocks ? cl->capblocks * 2 : 16;
        ScBlk* nb = (ScBlk*)realloc(cl->blocks, ncap * sizeof(ScBlk));
        if (!nb) return -1;
        cl->blocks = nb;
        cl->capblocks = ncap;
    }
    void* raw = calloc(1, NDB_SC_BLOCK);
    if (!raw) return -1;
    char* base = (char*)raw;   /* malloc-garantie: >= 16-byte aligned */
    uint32_t nslots = (uint32_t)(NDB_SC_BLOCK / slot_size);
    int32_t pos = (int32_t)cl->nblocks;
    while (pos > 0 && cl->blocks[pos - 1].base > base) {
        cl->blocks[pos] = cl->blocks[pos - 1];
        pos--;
    }
    ScBlk* b = &cl->blocks[pos];
    b->raw = raw; b->base = base;
    b->slot_size = slot_size; b->nslots = nslots;
    b->bumped = 0; b->live = 0;
    b->free_head = UINT32_MAX;
    b->active_next = -1;
    /* internal-ref r3: slot-state bitmap (0=FREE, 1=ALLOC). O(1) guards op
     * alloc/release vangen freelist-vergiftiging op het moment zelf. */
    b->state = (uint8_t*)calloc(1, (size_t)((nslots + 7) / 8));
    if (!b->state) { free(raw); return -1; }
    cl->nblocks++;
    /* internal-ref fix: de sorted-insert hierboven schoof blokken op —
     * opgeslagen lijst-indices (active_head/active_next) zijn daardoor
     * prijsgegeven. Herbouw de actieve lijst volledig (zelfde contract
     * als sc_drop_blk): elk blok mét capaciteit komt op de lijst. */
    cl->active_head = -1;
    for (int32_t i = (int32_t)cl->nblocks - 1; i >= 0; i--) {
        ScBlk* x = &cl->blocks[i];
        if (x->free_head != UINT32_MAX || x->bumped < x->nslots) {
            x->active_next = cl->active_head;
            cl->active_head = i;
        } else {
            x->active_next = -1;
        }
    }
    if (cl->nblocks == 1) g_sc_active_lo |= (uint64_t)1 << sc_class_idx(slot_size);
    return pos;
}

/* Verwijder blok uit de sorted-array + actieve lijst + free(). */
static void sc_drop_blk(ScClass* cl, int32_t bi) {
    ScBlk* b = &cl->blocks[bi];
    /* unlink uit actieve lijst (indien aanwezig) */
    if (cl->active_head == bi) {
        cl->active_head = b->active_next;
    } else {
        for (int32_t i = cl->active_head; i >= 0;
             i = cl->blocks[i].active_next) {
            if (cl->blocks[i].active_next == bi) {
                cl->blocks[i].active_next = b->active_next;
                break;
            }
        }
    }
    free(b->raw);
    free(b->state);   /* internal-ref r3 */
#ifdef NOO1007_DROP_LEAK_EXPERIMENT
    /* EXPERIMENT: blok-markeren i.p.v. free'n — als de 2/20 SEGVs
     * verdwijnen is premature sc_drop_blk de dader (live==0 terwijl
     * slots leven). NIET voor productie: leakt 64KB per drop. */
    {
        extern void noo1007_leak_mark(void* raw, uint32_t nslots);
        noo1007_leak_mark(b->raw, b->nslots);
    }
#endif
    memmove(&cl->blocks[bi], &cl->blocks[bi + 1],
            (cl->nblocks - (uint32_t)bi - 1) * sizeof(ScBlk));
    cl->nblocks--;
    /* actieve_next-indices > bi zijn nu 1 opgeschoven — herbereken de
     * lijst simpelweg opnieuw (zeldzaam event, O(n) is prima). */
    cl->active_head = -1;
    for (int32_t i = (int32_t)cl->nblocks - 1; i >= 0; i--) {
        ScBlk* x = &cl->blocks[i];
        if (x->free_head != UINT32_MAX || x->bumped < x->nslots) {
            x->active_next = cl->active_head;
            cl->active_head = i;
        } else {
            x->active_next = -1;
        }
    }
    if (cl->nblocks == 0) g_sc_active_lo &= ~((uint64_t)1 << (uint32_t)(cl - g_sc));
    g_noo1007_blocks_freed++;
}

/* Pool-alloc: return slot-adres of 0 (caller valt terug op calloc).
 * internal-ref fix: g_sc[] is zero-geïnitialiseerd — active_head==0 is dan
 * géén geldige blok-index maar de init-toestand. Guard op nblocks. */
static void* sc_alloc(int64_t size) {
    if (sc_off() || size < 16 || size > NDB_SC_MAXSZ) return NULL;
    int64_t sz = (size + 7) & ~7LL;
    ScClass* cl = &g_sc[sc_class_idx(sz)];
    pthread_mutex_lock(&g_sc_mtx);
    int32_t bi = (cl->nblocks > 0) ? cl->active_head : -1;
    if (bi < 0 || bi >= (int32_t)cl->nblocks) {
        bi = sc_add_blk(cl, (uint32_t)sz);
        if (bi < 0) { pthread_mutex_unlock(&g_sc_mtx); return NULL; }
    }
    ScBlk* b = &cl->blocks[bi];
    char* slot;
    if (b->free_head != UINT32_MAX) {
        if (b->free_head >= b->nslots) {
            /* internal-ref: freelist-link corrupt (overschrijver elders) —
             * dit blok niet meer hergebruiken; geef de caller calloc.
             * Vangt de SEGV-klasse (wild base+idx*sz) af.
             * r5: blok ook van de actieve lijst halen — anders kiest de
             * volgende alloc dit vol-gemarkeerde blok opnieuw via het
             * bump-pad (r5-guard vangt dat nu ook, dubbele veiligheid). */
            int was_head = (cl->active_head == bi);
            if (was_head) {
                cl->active_head = b->active_next;
            } else {
                for (int32_t j = cl->active_head; j >= 0;
                     j = cl->blocks[j].active_next) {
                    if (cl->blocks[j].active_next == bi) {
                        cl->blocks[j].active_next = b->active_next;
                        break;
                    }
                }
            }
            b->active_next = -1;
            b->free_head = UINT32_MAX;
            b->bumped = b->nslots;
            pthread_mutex_unlock(&g_sc_mtx);
            return NULL;
        }
        /* internal-ref r3: state-guard — een gepopt slot moet FREE zijn.
         * ALLOC = freelist-vergiftiging (slot 2x op de lijst): hard
         * bewijs-moment i.p.v. stille corruptie + latere SEGV elders. */
        if (b->state && (b->state[b->free_head >> 3] & (1u << (b->free_head & 7)))) {
            fprintf(stderr,
                "NOO1007-POOL-ALLOC-CORRUPT blk=%p slot=%u sz=%u: slot staat op freelist maar is ALLOC\n",
                (void*)b->raw, b->free_head, b->slot_size);
            abort();
        }
        slot = b->base + (int64_t)b->free_head * b->slot_size;
        b->free_head = *(uint32_t*)slot;      /* vóór de memset lezen */
        memset(slot, 0, b->slot_size);        /* calloc-semantiek */
        if (b->state) b->state[((uint32_t)(slot - b->base) / b->slot_size) >> 3] |= (uint8_t)(1u << ((((uint32_t)(slot - b->base) / b->slot_size)) & 7));
    } else {
        if (b->bumped >= b->nslots) {
            /* internal-ref r5 (ROOT CAUSE): vol bump-blok mag NOOIT een slot
             * retourneren — slot = base + nslots*sz valt BUITEN het blok
             * (wild pointer). Kon gebeuren omdat de fix7-corruptie-guard
             * bumped=nslots zet maar het blok op de actieve lijst liet
             * staan; de volgende alloc bump-pad kiest dit blok opnieuw.
             * ASAN-bewijs: READ state[nslots>>3] OOB (state[512], klasse
             * 16) + daarvoor de 2/20 flaky SEGV in ndb_row_set_data_at
             * (write naar wild slot). Fix: blok van de lijst, calloc-fb. */
            int was_head = (cl->active_head == bi);
            if (was_head) {
                cl->active_head = b->active_next;
            } else {
                for (int32_t j = cl->active_head; j >= 0;
                     j = cl->blocks[j].active_next) {
                    if (cl->blocks[j].active_next == bi) {
                        cl->blocks[j].active_next = b->active_next;
                        break;
                    }
                }
            }
            b->active_next = -1;
            pthread_mutex_unlock(&g_sc_mtx);
            return NULL;
        }
        slot = b->base + (int64_t)b->bumped * b->slot_size;
        b->bumped++;
        /* vers bump-slot is al 0 (calloc-blok) */
        if (b->state) b->state[((uint32_t)(slot - b->base) / b->slot_size) >> 3] |= (uint8_t)(1u << ((((uint32_t)(slot - b->base) / b->slot_size)) & 7));
    }
    b->live++;
    if (b->free_head == UINT32_MAX && b->bumped == b->nslots) {
        cl->active_head = b->active_next;     /* blok vol → van lijst */
        b->active_next = -1;
    }
    g_noo1007_pool_allocs++;
    pthread_mutex_unlock(&g_sc_mtx);
    return slot;
}

/* Pool-release: 1 = afgehandeld (ptr zat in een pool), 0 = niet van ons.
 * *out_sz krijgt de slot-size mee (voor de internal-ref-byte-balans).
 * Slot wordt op de blok-freelist gezet; live==0 → blok echt vrijgeven. */
static int sc_release_sz(void* p, int64_t* out_sz) {
    if (out_sz) *out_sz = 0;
    if (sc_off() || !p) return 0;
    pthread_mutex_lock(&g_sc_mtx);
    uint64_t m = g_sc_active_lo;
    while (m) {
        int c = __builtin_ctzll(m);
        m &= m - 1;
        ScClass* cl = &g_sc[c];
        int32_t bi = sc_find_blk(cl, (char*)p);
        if (bi < 0) continue;
        ScBlk* b = &cl->blocks[bi];
        int64_t off = (char*)p - b->base;
        if (off % b->slot_size != 0) {        /* geen slot-start */
            pthread_mutex_unlock(&g_sc_mtx);
            return 0;
        }
        uint32_t idx = (uint32_t)(off / b->slot_size);
        /* internal-ref r3: state-guard — free van een FREE slot = de echte
         * boosdoener (pointer 2x gevrijd, of levende pointer ten onrechte
         * de pool in gevrijd). Dit vergiftigt anders de freelist en laat
         * live te snel dalen → blok-drop met levende slots → UAF-crash
         * elders (bewezen: gmalloc EXC_BAD_ACCESS in ndb_row_set_data_at,
         * 2/20 flaky SEGV in ndb_benchmark_native). */
        if (b->state && !(b->state[idx >> 3] & (1u << (idx & 7)))) {
            fprintf(stderr,
                "NOO1007-POOL-FREE-CORRUPT blk=%p slot=%u sz=%u ptr=%p: slot is FREE (dubbele/ongeldige free)\n",
                (void*)b->raw, idx, b->slot_size, p);
            abort();
        }
        if (b->state) b->state[idx >> 3] &= (uint8_t)~(1u << (idx & 7));
        /* internal-ref debug: vang double-frees vóór ze de freelist vergiftigen.
         * Walk de blok-freelist; idx al aanwezig = dezelfde pointer 2x
         * gevrijd. Alleen actief met NDB_SC_DEBUG=1 (O(n) per free). */
        if (sc_debug()) {
            uint32_t w = b->free_head; int steps = 0;
            while (w != UINT32_MAX && steps < 100000) {
                if (w == idx) {
                    fprintf(stderr, "NOO1007-DOUBLE-FREE blk=%p slot=%u sz=%u ptr=%p\n",
                            (void*)b->raw, idx, b->slot_size, p);
                    abort();
                }
                w = *(uint32_t*)(b->base + (int64_t)w * b->slot_size);
                steps++;
            }
        }
        int was_full = (b->free_head == UINT32_MAX && b->bumped == b->nslots);
        *(uint32_t*)p = b->free_head;
        b->free_head = idx;
        b->live--;
        if (out_sz) *out_sz = (int64_t)b->slot_size;
        if (b->live == 0) {
            /* internal-ref: hysteresis — houd ÉÉN leeg blok per klasse aan.
             * Zonder dit viel short-lived churn (SELECT-lookups: 3 allocs
             * per lookup, live==0 na elke free) het hele 64KB-blok terug
             * naar calloc → volgende lookup betaalde 64KB-bzero (+2.2µs/
             * lookup, gate SELECT_WHERE +250%). Met reserve-blok hergebruikt
             * de churn de freelist (kleine memset); bulk-reclaim (internal-ref)
             * convergeert naar max 1 blok per klasse i.p.v. 0. */
            if (cl->nblocks <= 1) {
                /* enige blok: houd — en terug op de actieve lijst, anders
                 * maakt de volgende alloc een nieuw blok en dropt de free
                 * dit weer (64KB-calloc-cyclus, gemeten +1000 blocks_freed
                 * per 1000 lookups). */
                b->active_next = cl->active_head;
                cl->active_head = bi;
            } else {
                sc_drop_blk(cl, bi);   /* internal-ref: echte reclaim */
            }
        } else if (was_full) {
            b->active_next = cl->active_head; /* weer capaciteit */
            cl->active_head = bi;
        }
        g_noo1007_pool_frees++;
        pthread_mutex_unlock(&g_sc_mtx);
        return 1;
    }
    pthread_mutex_unlock(&g_sc_mtx);
    return 0;
}

static int sc_release(void* p) { return sc_release_sz(p, NULL); }

/* internal-ref instrumentatie-globalen (definitie hier; harnesses lezen ze) */
int64_t g_noo136_live_bytes = 0;
int64_t g_noo136_live_allocs = 0;

/* internal-ref stap 3: grote scratch-buffers (>= 1 MiB) via zero-fill mmap i.p.v.
 * calloc. calloc in de MEDIUM-zone memsett het hele blok meteen resident
 * (3x8 MiB match/idx-scratch = 24 MiB dirty bij connect-warmup, bewezen met
 * vmmap + heap 20sep: MALLOC_MEDIUM dirty 26.5 MiB waarvan 8192K[3] live).
 * mmap MAP_ANON|MAP_PRIVATE levert clean zero pages die pas bij first
 * touch (echte match-writes) dirty worden. Kleiner dan 1 MiB verandert er
 * niets (zelfde calloc als voorheen). Vrijgeven via noodle_free/ndb7_free:
 * beide checken de mmap-lijst VÓÓR pool/lblk-paden (lblk_pool_push zou
 * anders een size-header uit de zero-page lezen). */
#include <sys/mman.h>
#define NOO1028_MMAP_MIN (1024 * 1024)
#define NOO1028_MMAP_MAXN 32
static void*    g_noo1028_mmap_ptrs[NOO1028_MMAP_MAXN];
static size_t   g_noo1028_mmap_sizes[NOO1028_MMAP_MAXN];
static int      g_noo1028_mmap_n = 0;
static int noo1028_is_mmap(void* p) {
    for (int i = 0; i < g_noo1028_mmap_n; i++)
        if (p && g_noo1028_mmap_ptrs[i] == p) return 1;
    return 0;
}
static void noo1028_mmap_release(void* p) {
    /* internal-ref: swap-remove i.p.v. slot-NULLen — de oude code liet
     * g_noo1028_mmap_n monotoon groeien (elke alloc ooit schoof de
     * vul-index op), zodat de tracker na 32 allocs "vol" zat met
     * grotendeels NULL-slots en nieuwe mmaps untracked terugkeerden
     * (n=30 SIGABRT, repro noo1028_mmap_tracker_abort_repro.py).
     * Compactie maakt n = live-aantal; het slot-verhuis bewaart order
     * niet, maar de lijst is puur een lidmaatschapsregister. */
    for (int i = 0; i < g_noo1028_mmap_n; i++) {
        if (g_noo1028_mmap_ptrs[i] == p) {
            munmap(p, g_noo1028_mmap_sizes[i]);
            g_noo1028_mmap_ptrs[i] = g_noo1028_mmap_ptrs[g_noo1028_mmap_n - 1];
            g_noo1028_mmap_sizes[i] = g_noo1028_mmap_sizes[g_noo1028_mmap_n - 1];
            g_noo1028_mmap_n--;
            return;
        }
    }
}

int64_t noodle_alloc(int64_t size) {
    if (size > 0 && size <= NDB_SC_MAXSZ) {
        void* s = sc_alloc(size);
        if (s) {
            int64_t sz8 = (size + 7) & ~7LL;
            g_noo136_live_bytes += sz8;   /* slot-sized, in==uit balans */
            g_noo136_live_allocs += 1;
            return (int64_t)(intptr_t)s;
        }
        if (size >= 16) {                 /* pool vol/uit → calloc (16+ heeft
                                             geen kleiner-slot fallback) */
            g_noo136_live_bytes += size;
            g_noo136_live_allocs += 1;
            g_noo1007_fallback_raw++;
            return (int64_t)(intptr_t)calloc(1, (size_t)size);
        }
    }
    if (size >= NOO1028_MMAP_MIN && g_noo1028_mmap_n < NOO1028_MMAP_MAXN) {
        /* internal-ref: tracker-vol-guard — mmap alléén wanneer het blok nog
         * geregistreerd kan worden. Een untracked mmap-blok valt bij free
         * door naar lblk/malloc-paden (size-header lezen uit zero-page →
         * abort). Val bij volle tracker terug op calloc (resident, maar
         * correct); internal-ref-les: correctheid vóór footprint. */
        void* p = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE,
                       MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (p != MAP_FAILED) {
            g_noo1028_mmap_ptrs[g_noo1028_mmap_n] = p;
            g_noo1028_mmap_sizes[g_noo1028_mmap_n] = (size_t)size;
            g_noo1028_mmap_n++;
            g_noo136_live_bytes += size;
            g_noo136_live_allocs += 1;
            return (int64_t)(intptr_t)p;
        }
    }
    if (size >= NDB_LBLK_MIN && !lblk_off()) {
        pthread_mutex_lock(&g_lblk_mtx);
        /* Best fit: kleinste cap die past; cap <= 2x om verspilling te
         * begrenzen (rs.data van gelijke query's matcht exact). */
        int best = -1;
        for (int i = 0; i < g_lblk_n; i++) {
            if (g_lblk_cap[i] >= size &&
                (best < 0 || g_lblk_cap[i] < g_lblk_cap[best]) &&
                g_lblk_cap[i] <= size * 2) { best = i; }
        }
        if (best >= 0) {
            void* p = g_lblk_ptr[best];
            int64_t cap = g_lblk_cap[best];
            g_lblk_ptr[best] = g_lblk_ptr[g_lblk_n - 1];
            g_lblk_cap[best] = g_lblk_cap[g_lblk_n - 1];
            g_lblk_n--;
            g_lblk_total -= cap;
            g_lblk_hits++;
            pthread_mutex_unlock(&g_lblk_mtx);
            memset(p, 0, (size_t)size);       /* calloc-semantiek */
            /* internal-ref: pool-reuse telt als alloc (netto heap stijgt niet,
             * maar alloc/live-balans van de harness wel). */
            g_noo136_live_allocs += 1;
            return (int64_t)(intptr_t)p;
        }
        g_lblk_miss++;
        pthread_mutex_unlock(&g_lblk_mtx);
    }
    g_noo136_live_bytes += size;
    g_noo136_live_allocs += 1;
    return (int64_t)(intptr_t)calloc(1, (size_t)size);
}

int64_t noodle_free(int64_t ptr) {
    /* internal-ref: mmap-blokken (grote scratch) — vóór alle pool-paden. */
    if (ptr && noo1028_is_mmap((void*)(intptr_t)ptr)) {
        noo1028_mmap_release((void*)(intptr_t)ptr);
        g_noo136_live_allocs -= 1;   /* bytes lasten we bij release NIET
                                      * uit (size hier niet bij de hand
                                      * zonder zoek-index); balans-corruptie
                                      * is onmogelijk: allocs tellen we wel. */
        return 0;
    }
    /* internal-ref: SC-slot eerst — bytes zijn bij alloc als slot-size
     * geboekt, hier exact die waarde terug (in==uit-balans). */
    if (ptr) {
        int64_t slot_sz = 0;
        if (sc_release_sz((void*)(intptr_t)ptr, &slot_sz)) {
            g_noo136_live_bytes -= slot_sz;
            g_noo136_live_allocs -= 1;
            return 0;
        }
    }
    /* internal-ref: pool-paden RETAINEREN het blok (blijft live in de pool) —
     * bytes blijven geteld, allocs-balans ook (pool-pop telt weer mee). */
    if (ptr && ndb_pool_release(ptr)) { return 0; }   /* internal-ref: pool slice */
    if (ptr && lblk_pool_push(ptr)) { return 0; }     /* internal-ref: grote blokken */
    if (ptr) {
        g_noo136_live_bytes -= NDB_LBLK_SIZEOF(ptr);
        g_noo136_live_allocs -= 1;
        free((void*)(intptr_t)ptr);
    }
    return 0;
}

/* internal-ref: uniforme C-side vrijgave voor geheugen dat óók uit de
 * size-class pool kan komen (rows/data uit noodle_alloc in NC-paden,
 * TEXT-cellen uit string_dup_len / ndb_coerce_text_val / fastpath-dups /
 * ndb_deep_copy_text_cells). Range-check eerst; onbekende pointers
 * (batch-calloc-rijen, JIT-internal-ref-blokken, spool-structs, eigen
 * malloc-paren) vallen exact als voorheen door naar free(). */
void ndb7_free(int64_t ptr) {
    if (!ptr) return;
    if (sc_release_sz((void*)(intptr_t)ptr, NULL)) return;
    if (noo1028_is_mmap((void*)(intptr_t)ptr)) {
        noo1028_mmap_release((void*)(intptr_t)ptr);
        return;
    }
    free((void*)(intptr_t)ptr);
}
int64_t nc_strlen(int64_t s) { return s ? (int64_t)strlen((const char*)(intptr_t)s) : 0; }
int64_t null_ptr() { return 0; }

/* internal-ref ronde 3: gedefinieerd in noodledb_stensor.c (zelfde dylib) */
int64_t ndb_stensor_parse_c128(const char* text, int64_t text_len);

// internal-ref: Byte-level access primitives for NC string functions
int64_t ndb_byte_get(int64_t s, int64_t idx) { return ((int8_t*)(intptr_t)s)[idx]; }
void ndb_byte_set(int64_t s, int64_t idx, int64_t val) { ((int8_t*)(intptr_t)s)[idx] = (int8_t)val; }
/* internal-ref: string-dup via de size-class pool — per-rij TEXT-cellen
 * (audit: ~31 B/rij = 27 B payload + malloc-mechanica) verliezen hun
 * per-chunk header. string_dup_len-paren leven deels C-side (raw free
 * via ndb7_free), deels NC-side (noodle_free) — sc_release_sz is in
 * beide richtingen range-gecheckt, dus menging blijft correct. */
int64_t string_dup_len(int64_t src, int64_t len) {
    if (len < 0) return 0;
    int64_t want = len + 1;
    char* d = (want <= NDB_SC_MAXSZ)
        ? (char*)sc_alloc(want)
        : (char*)malloc((size_t)want);
    if (!d) {
        d = (char*)malloc((size_t)want);   /* pool-cap vol → raw */
        if (!d) return 0;
    }
    if (src) memcpy(d, (const void*)(intptr_t)src, (size_t)len);
    d[len] = 0;
    return (int64_t)(intptr_t)d;
}
int64_t string_n_equals(int64_t a, int64_t b, int64_t len) { if (!a || !b) return 0; const char* pa = (const char*)(intptr_t)a; const char* pb = (const char*)(intptr_t)b; for (int64_t i = 0; i < len; i++) { if (pa[i] != pb[i]) return 0; } return 1; }
/* internal-ref: REAL/FLOAT parsing — NC compiler compiles float64 as int64,
 * so we implement this in C to get correct IEEE754 doubles. */
/* internal-ref: Convert double bits to int64 for storage. NC reads float64 struct
 * fields as int64, so we need a way to get the raw IEEE754 bits. */
int64_t ndb_d2i(double d) { int64_t out; memcpy(&out, &d, 8); return out; }
int64_t ndb_parse_real(int64_t s_ptr, int64_t len) {
    /* internal-ref: was double-return — NC-executor declareert deze fn als
     * extern fn -> int64 en leest RAX, terwijl C-double-return in XMM0
     * aankomt -> stil 0.0 bij elke TEXT->REAL cast (CAST('1.5' AS REAL)
     * -> 0.0, live :5433, internal-ref-opvolger). Nu IEEE754-bits als int64,
     * zelfde conventie als ndb_i64_to_f64/ndb_f64_to_i64. */
    /* internal-ref: bit-exact — gebruik strtod op een NUL-terminated kopie.
     * De oude digit-accumulatie gaf 100.125 -> 100.12499999999999. */
    const char* s = (const char*)(intptr_t)s_ptr;
    /* internal-ref: skip leading/trailing whitespace — de NC-validatoren
     * (exec_text_is_real) aanvaarden ws-gepaddingde input al; de C-
     * charfilter hier brak op de eerste spatie -> CAST(' 12 ' AS REAL)
     * gaf 0.0. */
    while (len > 0 && (s[0] == ' ' || s[0] == '\t' || s[0] == '\n' || s[0] == '\r'
                   || s[0] == '\v' || s[0] == '\f')) { s++; len--; }
    while (len > 0 && (s[len-1] == ' ' || s[len-1] == '\t' || s[len-1] == '\n' || s[len-1] == '\r'
                   || s[len-1] == '\v' || s[len-1] == '\f')) { len--; }
    char buf[64];
    if (len <= 0 || len >= (int64_t)sizeof(buf) - 1) {
        /* te lang: val terug op oude accumulatie */
        double result = 0.0; int64_t i; int neg = 0, after_dot = 0;
        double divisor = 10.0;
        for (i = 0; i < len; i++) {
            char c = s[i];
            if (c == '-') { neg = 1; continue; }
            if (c == '.') { after_dot = 1; continue; }
            if (c >= '0' && c <= '9') {
                if (after_dot) { result = result + (double)(c - '0') / divisor; divisor *= 10.0; }
                else { result = result * 10.0 + (double)(c - '0'); }
            }
        }
        return ndb_d2i(neg ? -result : result);
    }
    /* internal-ref E-5: '_' digit-separator strippen bij de kopie (PG18.1
     * orakel: '1_0.5_0'::numeric = 10.50); alleen strtod-tekens
     * doorlaten, rest breekt de scan. */
    int64_t w771 = 0;
    for (int64_t j = 0; j < len; j++) {
        char c = s[j];
        if (c == '_') continue;
        if (!((c >= '0' && c <= '9') || c == '.' || c == '-' || c == '+'
              || c == 'e' || c == 'E')) {
            break;
        }
        buf[w771++] = c;
    }
    buf[w771] = 0;
    return ndb_d2i(strtod(buf, NULL));
}
int64_t ndb_i64_to_f64_cmp(int64_t a, int64_t b) {
    /* Compare two IEEE754 doubles stored as int64 bits.
     * Returns <0 if a<b, 0 if a==b, >0 if a>b. */
    double da, db;
    union { double d; int64_t i; } u;
    u.i = a; da = u.d;
    u.i = b; db = u.d;
    if (da < db) return -1;
    if (da > db) return 1;
    return 0;
}
/* internal-ref r4 BUGFIX: compare an int64 (used as plain integer) against an
 * IEEE754 double stored as int64 bits. The old code path compared raw bits
 * when one side was an INT literal (5 -> bits of 2.47e-324), so
 * WHERE x > 5 on a REAL column returned wrong results. */
int64_t ndb_int_vs_f64_cmp(int64_t int_side, int64_t f64_bits_side) {
    double d;
    union { double d; int64_t i; } u;
    u.i = f64_bits_side; d = u.d;
    double di = (double)int_side;
    if (di < d) return -1;
    if (di > d) return 1;
    return 0;
}
/* internal-ref: Float arithmetic helpers for REAL column expressions.
 * NC stores float64 as int64 (IEEE754 bits). These wrappers do
 * proper float arithmetic and return the result as int64 bits. */
int64_t ndb_fadd(int64_t a, int64_t b) {
    double da, db, dr; memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = da + db; int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t ndb_fsub(int64_t a, int64_t b) {
    double da, db, dr; memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = da - db; int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t ndb_fmul(int64_t a, int64_t b) {
    double da, db, dr; memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = da * db; int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t ndb_fdiv(int64_t a, int64_t b) {
    double da, db, dr; memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    if (db == 0.0) return 0;
    dr = da / db; int64_t out; memcpy(&out, &dr, 8); return out;
}
/* internal-ref: Convert int64 to float64 bits (for mixing int/float in arithmetic) */
int64_t ndb_i64_to_f64(int64_t v) {
    double d = (double)v; int64_t out; memcpy(&out, &d, 8); return out;
}
/* internal-ref: Convert float64 bits to int64 (truncate towards zero) */
int64_t ndb_f64_to_i64(int64_t bits) {
    double d; memcpy(&d, &bits, 8); return (int64_t)d;
}
/* internal-ref: f64-bits -> int64 met PG-afronding (float8::int8 = half away
 * from zero, orakelgemeten PG 18.1: LIMIT 6/4.0 = 1.5 -> 2 rijen).
 * Aparte naam i.p.v. hergebruik van ndb_f64_to_i64 (die truncatieert en
 * zit al in andere productiepaden). Zelfde internal-ref ABI: bits, geen double. */
int64_t ndb_f64_to_i64_round(int64_t bits) {
    double d; memcpy(&d, &bits, 8);
    d = round(d);
    return (int64_t)d;
}
/* internal-ref: f64-bits -> int64 met PG float->int afronding = round-half-to-even
 * (IEEE roundTiesToEven; orakel PG 18.1 :54330 9sep: 0.5->0, 2.5->2, 3.5->4,
 * -2.5->-2). nearbyint = default rounding-mode, geen inexact-exception.
 * vlag: 1 = NaN/Inf, 2 = finite maar buiten int64-bereik (C-cast van
 * out-of-range double is UB — daarom vóór de cast detecteren). Executor
 * geeft 22003; int8-doel krijgt "bigint out of range" (orakel 1e19). */
static int64_t g_noo438_iv_bad = 0;
int64_t ndb_noo438_bad(void) { return g_noo438_iv_bad; }
int64_t ndb_f64_to_i64_halfeven(int64_t bits) {
    g_noo438_iv_bad = 0;
    double d; memcpy(&d, &bits, 8);
    if (((((uint64_t)bits) >> 52) & 0x7FF) == 0x7FF) { g_noo438_iv_bad = 1; return 0; }
    if (!(d >= -9223372036854775808.0 && d < 9223372036854775808.0)) { g_noo438_iv_bad = 2; return 0; }
    d = nearbyint(d);
    return (int64_t)d;
}

/* internal-ref: pg-math builtin helpers. Zelfde conventie als de internal-ref-familie:
 * alles is int64 — doubles reizen als IEEE754-bits (internal-ref ABI-regel:
 * nooit een C-double-return over de NC-grens, altijd ndb_d2i-bits). */
int64_t ndb_fsqrt(int64_t a) {
    double d; memcpy(&d, &a, 8); d = sqrt(d); int64_t out; memcpy(&out, &d, 8); return out;
}
/* internal-ref: cube root (PG ||/ en cbrt()) — cbrt(-8) = -2 (echt teken-
 * behoudend, anders dan pow(x, 1/3)).
 * glibc 2.39 cbrt(27) = 3.0000000000000004 (+1 ULP) maar PG geeft
 * exact 3.0; één Newton-stap in cube-ruimte herstelt beide (27→3,
 * 10→2.154434690031884 = PG-bitpatroon, 64/125 blijven exact).
 * Gemeten Dell 28aug (probe9) + PG-orakel :54329. */
int64_t ndb_fcbrt(int64_t a) {
    double d; memcpy(&d, &a, 8);
    double y;
    if (d < 0.0) y = -cbrt(-d);
    else y = cbrt(d);
    /* Newton: y' = y - (y^3 - x)/(3y^2) — alleen als deler != 0 */
    if (y != 0.0) {
        double y3 = y * y * y;
        y = y - (y3 - d) / (3.0 * y * y);
    }
    int64_t out; memcpy(&out, &y, 8); return out;
}
/* PG power/^ met integer-exponent: power(2,10)=1024 (double), 2^10=1024.
 * exponent is een PLAIN int64 (integer-arg), base double-bits. */
int64_t ndb_fpow_i(int64_t base_bits, int64_t exp) {
    double b; memcpy(&b, &base_bits, 8); double r = 1.0; int64_t e = exp;
    int neg = 0; if (e < 0) { neg = 1; e = -e; }
    while (e > 0) { if (e & 1) r *= b; b *= b; e >>= 1; }
    if (neg) r = 1.0 / r;
    int64_t out; memcpy(&out, &r, 8); return out;
}
int64_t ndb_fpow_f(int64_t a, int64_t b) {
    double da, db, dr; memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = pow(da, db); int64_t out; memcpy(&out, &dr, 8); return out;
}
/* PG round-half-away-from-zero: round(2.5)=3, round(-2.5)=-3 */
int64_t ndb_fround_half_away(int64_t a) {
    double d; memcpy(&d, &a, 8);
    double r = (d >= 0.0) ? floor(d + 0.5) : ceil(d - 0.5);
    int64_t out; memcpy(&out, &r, 8); return out;
}
/* internal-ref: PG float8-round = rint (IEEE ties-to-even): round(0.5::float8)=0,
 * round(2.5::float8)=2, round(3.5::float8)=4, round(-2.5::float8)=-2.
 * Orakel :54330: numeric-arg -> numeric-round (half-away), maar de
 * float8-overload draait dof_rint -> nearbyint (default FP-mode =
 * ties-to-even, geen inexact-exception). Zelfde nearbyint-idioom als
 * ndb_f64_to_i64_halfeven (internal-ref), nu f64->f64. */
int64_t ndb_fround_half_even(int64_t a) {
    double d; memcpy(&d, &a, 8);
    double r = nearbyint(d);
    int64_t out; memcpy(&out, &r, 8); return out;
}
int64_t ndb_ffloor(int64_t a) {
    double d; memcpy(&d, &a, 8); d = floor(d); int64_t out; memcpy(&out, &d, 8); return out;
}
int64_t ndb_fceil(int64_t a) {
    double d; memcpy(&d, &a, 8); d = ceil(d); int64_t out; memcpy(&out, &d, 8); return out;
}
int64_t ndb_ftrunc(int64_t a) {
    double d; memcpy(&d, &a, 8); d = trunc(d); int64_t out; memcpy(&out, &d, 8); return out;
}
/* ============================================================
 * internal-ref: CAST-typmod enforcement helpers (numeric(p,s),
 * varchar(n)/char(n)). PG-pariteit via decimal-string afronding:
 * double-math rondt 999.995::numeric(5,2) fout naar 999.99 -- het
 * orakel rondt naar 1000.00 en geeft dan 22003 overflow.
 * ============================================================ */

/* shortest round-trip decimale representatie; retourneert lengte. */
static int ndb858_shortest(char *buf, int bufsize, double d) {
    for (int p = 1; p <= 17; p++) {
        snprintf(buf, bufsize, "%.*g", p, d);
        double back = strtod(buf, NULL);
        if (back == d) return (int)strlen(buf);
    }
    snprintf(buf, bufsize, "%.17g", d);
    return (int)strlen(buf);
}

/* decimale round-half-away op digit-string b ("123.456", geen
 * teken), in-place. scale >= 0: houd scale fractie-cijfers;
 * scale < 0: laat -scale cijfers van het gehele deel vallen. */
static void ndb858_round_str(char *b, long scale) {
    char digs[96];
    long n = 0, ilen = 0, flen = 0, i;
    const char *dot = strchr(b, '.');
    ilen = dot ? (long)(dot - b) : (long)strlen(b);
    flen = dot ? (long)strlen(dot + 1) : 0;
    for (i = 0; i < ilen; i++) digs[n++] = b[i];
    for (i = 0; i < flen; i++) digs[n++] = dot[1 + i];
    long keep = ilen + scale;
    int round_up = 0;
    if (keep < 0) keep = 0;
    if (keep < n && digs[keep] >= '5') round_up = 1;
    long total = keep;
    if (round_up) {
        i = total - 1;
        while (i >= 0) {
            if (digs[i] == '9') { digs[i] = '0'; i--; }
            else { digs[i]++; break; }
        }
        if (i < 0) {
            memmove(digs + 1, digs, (size_t)total);
            digs[0] = '1'; total++;
        }
    }
    long ip = total - scale;
    if (ip < 1) ip = 1;
    long o = 0;
    for (i = 0; i < ip; i++) {
        char c = '0';
        if (i < total) c = digs[i];
        b[o++] = c;
    }
    if (scale > 0) {
        b[o++] = '.';
        for (i = 0; i < scale; i++) {
            char c = '0';
            if (ip + i < total) c = digs[ip + i];
            b[o++] = c;
        }
    }
    b[o] = 0;
}

/* round(v, scale) op de shortest decimal string; f64-bits retour.
 * Exponent-vorm: s < 0 -> double-math via 10^m; kleine waarden met
 * s >= 0 die weg deugen -> 0.0; anders waarde blijft. */
int64_t ndb858_round_dec(int64_t bits, int64_t scale) {
    double d; memcpy(&d, &bits, 8);
    if (d == 0.0) return bits;
    int neg = d < 0.0;
    double m = fabs(d);
    char buf[96];
    ndb858_shortest(buf, sizeof buf, m);
    char *ep = strchr(buf, 'e');
    if (!ep) ep = strchr(buf, 'E');
    if (ep) {
        long ex = strtol(ep + 1, NULL, 10);
        if (scale < 0) {
            double mm = 1.0; long k = -scale;
            while (k > 0) { mm *= 10.0; k--; }
            double scaled = m / mm;
            double r = floor(scaled + 0.5);
            double out = r * mm;
            if (neg) out = -out;
            int64_t ob; memcpy(&ob, &out, 8); return ob;
        }
        if (ex < 0 && scale < -ex - 1) {
            double z = neg ? -0.0 : 0.0;
            int64_t zb; memcpy(&zb, &z, 8); return zb;
        }
        return bits;
    }
    ndb858_round_str(buf, (long)scale);
    double out = strtod(buf, NULL);
    if (neg) out = -out;
    int64_t ob; memcpy(&ob, &out, 8); return ob;
}

/* numeric(p,s) overflow-check op de GERONDE waarde: integer-cijfers
 * moeten <= p - s (orakel E3/E8/X20; X12: 99.999 -> 100.00 past nog). */
int64_t ndb858_ovf(int64_t bits, int64_t prec, int64_t scale) {
    double d; memcpy(&d, &bits, 8);
    if (d == 0.0) return 0;
    long k = (long)prec - (long)scale;
    double m = fabs(d);
    if (k < 0) { if (m >= 1.0) return 1; return 0; }
    double lim = 1.0;
    while (k > 0) { lim *= 10.0; k--; }
    if (m >= lim) return 1;
    return 0;
}

/* varchar(n) = truncate op n bytes; char(n) = truncate + spatie-pad
 * naar n. Nieuwe malloc-cel (caller regelt bron-eigenaarschap). */
int64_t ndb858_text_fit(int64_t ptr, int64_t len, int64_t n, int64_t pad) {
    if (n < 1) return ptr;
    if (ptr == 0) {
        if (pad != 1) return 0;
        char *r = (char*)malloc((size_t)n + 1);
        for (int64_t i = 0; i < n; i++) r[i] = ' ';
        r[n] = 0;
        return (int64_t)(intptr_t)r;
    }
    const char *s = (const char*)(intptr_t)ptr;
    if (len > n) len = n;
    int64_t out_len = (pad == 1) ? n : len;
    char *r = (char*)malloc((size_t)out_len + 1);
    memcpy(r, s, (size_t)len);
    for (int64_t i = len; i < out_len; i++) r[i] = ' ';
    r[out_len] = 0;
    return (int64_t)(intptr_t)r;
}

/* PG round(v, d): half-away-from-zero op 10^d decimalen. d<0 rondt op
 * tientallen/honderden (round(25,-1)=30). Retourneert double-bits —
 * PG round(double)::double blijft double. */
int64_t ndb_fround_dec(int64_t a, int64_t digits) {
    double d; memcpy(&d, &a, 8);
    double m = 1.0; int64_t k = digits; int negd = 0;
    if (k < 0) { negd = 1; k = -k; }
    while (k > 0) { m *= 10.0; k--; }
    double scaled = negd ? d / m : d * m;
    double r = (scaled >= 0.0) ? floor(scaled + 0.5) : ceil(scaled - 0.5);
    double out_d = negd ? r * m : r / m;
    int64_t out; memcpy(&out, &out_d, 8); return out;
}
/* internal-ref: PG trunc(v, d): truncate (richting nul) op 10^d decimalen,
 * d<0 op tientallen/honderden (trunc(42.4,-1)=40). Spiegel van
 * ndb_fround_dec maar dan trunc() i.p.v. half-away-afronding. Epsilon-
 * correctie: f64-schaal-ruis (0.29*100 = 28.999999999999996) mag niet
 * naar beneden afkappen — voeg 0.5*ulp-margin toe vóór trunc, spiegel
 * van hoe fround_dec's +0.5 ruis absorbeert. */
int64_t ndb_ftrunc_dec(int64_t a, int64_t digits) {
    double d; memcpy(&d, &a, 8);
    double m = 1.0; int64_t k = digits; int negd = 0;
    if (k < 0) { negd = 1; k = -k; }
    while (k > 0) { m *= 10.0; k--; }
    double scaled = negd ? d / m : d * m;
    /* richting-nul trunc met ruis-absorptie: bij positieve waarden de
     * fractie-ruis weg-epsilonen (scaled + eps), bij negatieve -eps. */
    double eps = 1e-9 * (scaled < 0.0 ? -1.0 : 1.0) * (fabs(scaled) + 1.0);
    double t = trunc(scaled + eps);
    double out_d = negd ? t * m : t / m;
    int64_t out; memcpy(&out, &out_d, 8); return out;
}
/* PG div(a,b): truncated integer division (div(7,2)=3, div(-7,2)=-3),
 * b=0 -> error 22012 (caller zet het bericht; helper retourneert 0). */
int64_t ndb_idiv_trunc(int64_t a, int64_t b) {
    if (b == 0) return 0;
    int64_t q = a / b; return q;
}

/* -- internal-ref: PG-pariteit reken-error-detectie (flag-only, geen ptr-out:
 * NC-codegen adres-van-lokaal is onbewezen terrein — internal-ref-klasse;
 * NC rekent de waarde zelf, C levert alléén de overflow/div0-vlag) --
 * _chk-functies retourneren 1 = fout, 0 = ok (div: 2 = div0, 1 = ovf).
 * Executor zet sticky-flags + bericht; pg_wire classificeert het
 * voorvoegsel naar SQLSTATE 22012/22003. */
int64_t ndb331_add_i64_chk(int64_t a, int64_t b) {
    int64_t r = (int64_t)((uint64_t)a + (uint64_t)b);
    return (((a ^ r) & (b ^ r)) < 0) ? 1 : 0;
}
int64_t ndb331_sub_i64_chk(int64_t a, int64_t b) {
    int64_t r = (int64_t)((uint64_t)a - (uint64_t)b);
    return (((a ^ b) & (a ^ r)) < 0) ? 1 : 0;
}
int64_t ndb331_mul_i64_chk(int64_t a, int64_t b) {
    int64_t r = (int64_t)((uint64_t)a * (uint64_t)b);
    if (a != 0 && r / a != b) return 1;
    return 0;
}
/* div: 2 = deler nul (22012), 1 = INT64_MIN/-1 overflow (22003), 0 = ok */
int64_t ndb331_div_i64_chk(int64_t a, int64_t b) {
    if (b == 0) return 2;
    if (a == INT64_MIN && b == -1) return 1;
    return 0;
}
/* NC rekent breder (int64) dan PG-int4: resultaat buiten int4-range =
 * 22003-klasse. Alleen relevant bij int4-resultaat-typing. */
int64_t ndb331_i32_chk(int64_t v) {
    if (v > INT32_MAX || v < INT32_MIN) return 1;
    return 0;
}
/* exacte REAL-nultest op f64-BITS (±0.0 = beide deler-nul; truncatie
 * via ndb_f64_to_i64 zou 0.5 vals als 0 zien). */
int64_t ndb331_f64_is_zero(int64_t bits) {
    double d;
    memcpy(&d, &bits, 8);
    return (d == 0.0) ? 1 : 0;
}
/* internal-ref: inf-test op f64-BITS (exp/power-overflow -> PG 22003).
 * isinf() vangt +inf en -inf; NaN valt er expliciet buiten. */
int64_t ndb329_f64_is_inf(int64_t bits) {
    double d;
    memcpy(&d, &bits, 8);
    return isinf(d) ? 1 : 0;
}
/* PG fmod-semantiek = C fmod (rest met teken van de deeltal): mod(-7,3)=-1 */
int64_t ndb_fmod_bits(int64_t a, int64_t b) {
    double da, db, dr; memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    dr = fmod(da, db); int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t ndb_fexp(int64_t a) {
    double d; memcpy(&d, &a, 8); d = exp(d); int64_t out; memcpy(&out, &d, 8); return out;
}
int64_t ndb_fln(int64_t a) {
    double d; memcpy(&d, &a, 8); d = log(d); int64_t out; memcpy(&out, &d, 8); return out;
}
/* PG log(b, x) twee-arg = log-x-in-base-b; log(x) één-arg = log10 */
int64_t ndb_flog_base(int64_t b, int64_t x) {
    double db, dx, dr; memcpy(&db, &b, 8); memcpy(&dx, &x, 8);
    dr = log(dx) / log(db); int64_t out; memcpy(&out, &dr, 8); return out;
}
int64_t ndb_flog10(int64_t a) {
    double d; memcpy(&d, &a, 8); d = log10(d); int64_t out; memcpy(&out, &d, 8); return out;
}
int64_t ndb_fpi(void) {
    double d = M_PI; int64_t out; memcpy(&out, &d, 8); return out;
}
int64_t ndb_i64_sign(int64_t v) { if (v > 0) return 1; if (v < 0) return -1; return 0; }

/* internal-ref: approximate equality of two IEEE754 doubles (as int64 bits).
 * tol is in units of the larger magnitude's ulp-fraction: we compare
 * |a-b| <= |b| * tol / 1e6 (relative, met absolute floor voor ~0). */
int64_t ndb_bits_approx_eq(int64_t a, int64_t b, int64_t tol) {
    double da, db;
    memcpy(&da, &a, 8); memcpy(&db, &b, 8);
    double diff = fabs(da - db);
    double mag = fabs(da) > fabs(db) ? fabs(da) : fabs(db);
    double rel = (double)tol / 1000000.0;
    double limit = mag * rel;
    if (limit < 1e-9) limit = 1e-9;
    return diff <= limit ? 1 : 0;
}

/* internal-ref: ln(x) for BM25 IDF — double bits in/out */
int64_t ndb_ln(int64_t x_bits) {
    double d; memcpy(&d, &x_bits, 8);
    if (d <= 0.0) return 0;
    double r = log(d); int64_t out; memcpy(&out, &r, 8); return out;
}

/* internal-ref: String hash for GROUP BY on TEXT columns.
 * FNV-1a hash of the string content (not the pointer). */
int64_t ndb_str_hash(int64_t s_ptr) {
    if (!s_ptr) return 0;
    const char* s = (const char*)(intptr_t)s_ptr;
    int64_t hash = 1469598103934665603ULL;  /* FNV offset basis */
    while (*s) {
        hash ^= (uint8_t)*s++;
        hash *= 1099511628211ULL;  /* FNV prime */
    }
    return hash;
}

/* internal-ref: strcmp for ORDER BY on TEXT columns. Returns <0, 0, >0 like C strcmp. */
int64_t ndb_strcmp(int64_t a, int64_t b) { if (!a && !b) return 0; if (!a) return -1; if (!b) return 1; return (int64_t)strcmp((const char*)(intptr_t)a, (const char*)(intptr_t)b); }
void ndb_dbg(int64_t msg) { if(msg) fprintf(stderr, "DBG: %s\n", (const char*)(intptr_t)msg); }

int64_t ndb_ptr_add_bytes(int64_t base, int64_t offset) { return base + offset; }

/* ============================================================
 * PREPARED STATEMENT CACHE — eliminates re-parsing identical SQL
 * ============================================================ */

extern int64_t ndb_sql_parse(int64_t sql, int64_t sql_len, int64_t parse_result);

#define NDB_PS_CACHE_SIZE 16
#define NDB_PS_MAX_SQL 2048

static struct {
    char     sql[NDB_PS_MAX_SQL];
    int64_t  sql_len;
    int64_t  ast_ptr;
    int64_t  in_use;
} ndb_ps[NDB_PS_CACHE_SIZE];

int64_t ndb_sql_parse_cached(int64_t sql, int64_t sql_len, int64_t parse_result) {
    if (sql_len > 0 && sql_len < NDB_PS_MAX_SQL) {
        const char* sql_str = (const char*)(intptr_t)sql;

        for (int i = 0; i < NDB_PS_CACHE_SIZE; i++) {
            if (ndb_ps[i].in_use && ndb_ps[i].sql_len == sql_len) {
                if (memcmp(ndb_ps[i].sql, sql_str, (size_t)sql_len) == 0) {
                    if (parse_result) *(int64_t*)(intptr_t)parse_result = 1;
                    return ndb_ps[i].ast_ptr;
                }
            }
        }

        int64_t ast = ndb_sql_parse(sql, sql_len, parse_result);
        int64_t ok = parse_result ? *(int64_t*)(intptr_t)parse_result : 0;
        if (ok && ast != 0) {
            int slot = -1;
            for (int i = 0; i < NDB_PS_CACHE_SIZE; i++) {
                if (!ndb_ps[i].in_use) { slot = i; break; }
            }
            if (slot < 0) slot = 0;
            memcpy(ndb_ps[slot].sql, sql_str, (size_t)sql_len);
            ndb_ps[slot].sql_len = sql_len;
            ndb_ps[slot].ast_ptr = ast;
            ndb_ps[slot].in_use = 1;
        }
        return ast;
    }
    return ndb_sql_parse(sql, sql_len, parse_result);
}

/* ============================================================
 * BATCH INSERT — C-native fast path
 *
 * Inserts N rows directly into a table without SQL parsing.
 * Python passes values as a flat int64 array.
 *
 * Signature: ndb_batch_insert(db, table_name, table_name_len,
 *                              num_cols, col_types, col_names,
 *                              num_rows, values_flat)
 *
 * values_flat is a contiguous int64 array of num_rows * num_cols values.
 * For string columns, the value is a char* pointer.
 * ============================================================ */

/* NC-compiled functions we need (exact names from dylib exports) */
extern int64_t ndb_find_table(int64_t db, int64_t name, int64_t name_len);
extern int64_t ndb_table_num_rows(int64_t table);
extern int64_t ndb_table_num_cols(int64_t table);
extern int64_t ndb_table_next_rowid(int64_t table);
extern void ndb_table_set_next_rowid(int64_t table, int64_t val);
extern int64_t ndb_table_last_row(int64_t table);
extern int64_t ndb_table_first_row(int64_t table);
extern void ndb_table_set_last_row(int64_t table, int64_t val);
extern void ndb_table_set_first_row(int64_t table, int64_t val);
extern void ndb_table_set_num_rows(int64_t table, int64_t val);
extern void ndb_row_set_next(int64_t row, int64_t next);
extern void ndb_row_set_rowid(int64_t row, int64_t val);
extern void ndb_row_set_num_cols(int64_t row, int64_t val);
extern void ndb_row_set_data(int64_t row, int64_t data);
extern void ndb_row_set_data_at(int64_t row, int64_t idx, int64_t val);
extern void ndb_row_set_data_at_raw(int64_t row, int64_t idx, int64_t val);

/* SqlRow struct layout: field 0=rowid, 1=data*, 2=num_cols, 3=next*, */
/*                       4=xmin(MVCC), 5=xmax(MVCC), 6=prev_version(MVCC) */
/* sizeof(SqlRow) = 7 * 8 = 56 bytes */

/* internal-ref: Debug helper to read parse error message from SqlParser. */
const char* ndb_debug_parse_error(int64_t parser) {
    if (!parser) return "(null parser)";
    int64_t* p = (int64_t*)(intptr_t)parser;
    if (p[3] == 0) return "(no error)";
    if (!p[4]) return "(error but no msg)";
    return (const char*)(intptr_t)p[4];
}


int64_t ndb_batch_insert_fast(int64_t db, int64_t table_name, int64_t table_name_len,
                               int64_t num_cols, int64_t num_rows, int64_t* values_flat) {
    /* Find table */
    int64_t table = ndb_find_table(db, table_name, table_name_len);
    if (!table) return -1;

    int64_t ncols = num_cols;
    int64_t next_rowid = ndb_table_next_rowid(table);
    int64_t last_row = ndb_table_last_row(table);
    int64_t first_row = ndb_table_first_row(table);

    int64_t total_inserted = 0;

    for (int64_t r = 0; r < num_rows; r++) {
        /* Allocate SqlRow: 7 fields * 8 bytes = 56 bytes (zeroed, MVCC) */
        int64_t row = (int64_t)(intptr_t)calloc(7, 8);
        if (!row) break;

        /* Set rowid */
        ndb_row_set_rowid(row, next_rowid++);

        /* Set data — allocate data array */
        int64_t* data = (int64_t*)(intptr_t)calloc((size_t)ncols, 8);
        if (!data) { ndb7_free(row); break; }

        /* Copy values from flat array.
         * internal-ref: For TEXT columns, strdup the string so it survives
         * after Python frees the temporary encode buffer. */
        int64_t columns_ptr = *(int64_t*)(intptr_t)(table + 16); /* SqlTable.columns */
        for (int64_t c = 0; c < ncols; c++) {
            int64_t val = values_flat[r * ncols + c];
            /* Check if this column is TEXT type.
             * SqlColumn is 72 bytes, type_id at offset 16 */
            int64_t col_addr = columns_ptr + c * 72;
            int64_t col_type = *(int64_t*)(intptr_t)(col_addr + 16);
            if (col_type == 2 && val != 0) {  /* SQL_TYPE_TEXT=2, non-NULL */
                /* internal-ref FUZZ FIX: coerce niet-pointer waarden (int/real
                 * literals) naar tekst i.p.v. strlen op een ongeldig adres. */
                double dc;
                memcpy(&dc, &val, sizeof dc);
                int64_t exp_bits = (val >> 52) & 0x7FF;
                int is_dbl = (exp_bits > 0 && exp_bits < 0x7FF &&
                              !isnan(dc) && !isinf(dc) &&
                              dc > -1e300 && dc < 1e300);
                if (val < 0x1000000000LL || is_dbl) {
                    char tmp[48];
                    if (is_dbl && llabs(val) > 4096)
                        snprintf(tmp, sizeof tmp, "%g", dc);
                    else
                        snprintf(tmp, sizeof tmp, "%lld", (long long)val);
                    char* dupc = (char*)malloc(strlen(tmp) + 1);
                    if (dupc) { strcpy(dupc, tmp); val = (int64_t)(intptr_t)dupc; }
                } else {
                /* strdup: allocate new memory and copy the string */
                const char* s = (const char*)(intptr_t)val;
                int64_t slen = (int64_t)strlen(s);
                char* dup = NULL; { int64_t _w = slen + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
                if (dup) {
                    memcpy(dup, s, (size_t)slen);
                    dup[slen] = '\0';
                    val = (int64_t)(intptr_t)dup;
                }
                }
            }
            data[c] = val;
        }

        /* Set row fields via NC helpers */
        ndb_row_set_data(row, (int64_t)(intptr_t)data);
        ndb_row_set_num_cols(row, ncols);
        ndb_row_set_next(row, 0); /* NULL */

        /* Link into linked list */
        if (last_row) {
            ndb_row_set_next(last_row, row);
        } else {
            /* First row in table */
            ndb_table_set_first_row(table, row);
        }
        last_row = row;
        total_inserted++;
    }

    /* Update table metadata */
    ndb_table_set_next_rowid(table, next_rowid);
    ndb_table_set_last_row(table, last_row);
    int64_t old_count = ndb_table_num_rows(table);
    ndb_table_set_num_rows(table, old_count + total_inserted);

    return total_inserted;
}

/* ============================================================
 * internal-ref: ALTER TABLE — C implementation
 *
 * NC codegen has GEP bugs for struct field access via let vars
 * (SELFHOST-041). We implement ALTER TABLE in C to avoid crashes.
 *
 * Struct layouts:
 *   SqlTable: name(0), name_len(8), columns(16), num_columns(24),
 *             num_rows(32), first_row(40), last_row(48), next_rowid(56),
 *             pk_column(64)  = 72 bytes
 *   SqlRow:   rowid(0), data(8), num_cols(16), next(24),
 *             xmin(32), xmax(40), prev_version(48) = 56 bytes
 *   SqlColumn: name(0), name_len(8), type_id(16), constraints(24),
 *              default_value(32), is_primary_key(40), is_unique(48),
 *              is_not_null(56), is_autoincrement(64) = 72 bytes
 * ============================================================ */

#define NDB_TABLE_COLS_OFF     16
#define NDB_TABLE_NUMCOLS_OFF  24
#define NDB_TABLE_FIRST_ROW    40
#define NDB_TABLE_PK_COL       64
#define NDB_ROW_DATA_OFF       8
#define NDB_ROW_NUMCOLS_OFF    16
#define NDB_ROW_NEXT_OFF       24
#define NDB_COL_NAME_OFF       0
#define NDB_COL_NAMELEN_OFF    8
#define NDB_COL_SIZE           72

/* Helper: find column index by name */
static int64_t ndb_alter_find_col(int64_t table, const char* col_name, int64_t col_len) {
    int64_t columns  = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_COLS_OFF);
    int64_t num_cols = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_NUMCOLS_OFF);
    for (int64_t i = 0; i < num_cols; i++) {
        char* col = (char*)(intptr_t)columns + i * NDB_COL_SIZE;
        char* cname = *(char**)(col + NDB_COL_NAME_OFF);
        int64_t clen = *(int64_t*)(col + NDB_COL_NAMELEN_OFF);
        if (clen == col_len && memcmp(cname, col_name, (size_t)col_len) == 0) {
            return i;
        }
    }
    return -1;
}

/* Copy column fields from src to dst (both point to SqlColumn, 72 bytes) */
static void ndb_alter_copy_col(char* dst, char* src) {
    memcpy(dst, src, NDB_COL_SIZE);
}

/* ADD COLUMN: add a new column, resize all existing rows */
int64_t ndb_alter_add_column(int64_t table, int64_t col_name_ptr, int64_t col_name_len, int64_t type_id) {
    int64_t old_cols  = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_NUMCOLS_OFF);
    int64_t new_cols  = old_cols + 1;
    int64_t old_cols_arr = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_COLS_OFF);

    /* 1. Allocate new columns array */
    char* new_cols_arr = (char*)calloc((size_t)new_cols, NDB_COL_SIZE);
    if (!new_cols_arr) return -1;

    /* Copy existing columns */
    for (int64_t i = 0; i < old_cols; i++) {
        ndb_alter_copy_col(new_cols_arr + i * NDB_COL_SIZE,
                           (char*)(intptr_t)old_cols_arr + i * NDB_COL_SIZE);
    }

    /* Fill new column */
    char* new_col = new_cols_arr + old_cols * NDB_COL_SIZE;
    /* dup name */
    char* name_copy = (char*)malloc((size_t)(col_name_len + 1));
    if (!name_copy) { ndb7_free((int64_t)(intptr_t)new_cols_arr); return -1; }
    memcpy(name_copy, (const void*)(intptr_t)col_name_ptr, (size_t)col_name_len);
    name_copy[col_name_len] = 0;
    *(char**)(new_col + 0)  = name_copy;        /* name */
    *(int64_t*)(new_col + 8)  = col_name_len;   /* name_len */
    *(int64_t*)(new_col + 16) = type_id;        /* type_id */
    *(int64_t*)(new_col + 24) = 0;              /* constraints */
    *(int64_t*)(new_col + 32) = 0;              /* default_value */
    *(int64_t*)(new_col + 40) = 0;              /* is_primary_key */
    *(int64_t*)(new_col + 48) = 0;              /* is_unique */
    *(int64_t*)(new_col + 56) = 0;              /* is_not_null */
    *(int64_t*)(new_col + 64) = 0;              /* is_autoincrement */

    /* 2. For each existing row: new larger data array */
    int64_t row = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_FIRST_ROW);
    while (row) {
        int64_t* old_data = (int64_t*)*(int64_t*)((char*)(intptr_t)row + NDB_ROW_DATA_OFF);
        int64_t* new_data = (int64_t*)calloc((size_t)new_cols, 8);
        if (!new_data) { ndb7_free((int64_t)(intptr_t)new_cols_arr); ndb7_free((int64_t)(intptr_t)name_copy); return -1; }

        /* Copy old values */
        for (int64_t j = 0; j < old_cols; j++) {
            new_data[j] = old_data[j];
        }
        /* New column default = 0 (already zeroed by calloc) */

        /* Update row */
        *(int64_t*)((char*)(intptr_t)row + NDB_ROW_DATA_OFF)    = (int64_t)(intptr_t)new_data;
        *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NUMCOLS_OFF) = new_cols;

        /* Free old data */
        ndb7_free((int64_t)(intptr_t)old_data);

        row = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
    }

    /* 3. Update table */
    ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)old_cols_arr);
    *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_COLS_OFF)    = (int64_t)(intptr_t)new_cols_arr;
    *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_NUMCOLS_OFF) = new_cols;

    return 0;
}

/* DROP COLUMN: remove a column, resize all rows */
int64_t ndb_alter_drop_column(int64_t table, int64_t col_name_ptr, int64_t col_name_len) {
    const char* cname = (const char*)(intptr_t)col_name_ptr;
    int64_t drop_idx = ndb_alter_find_col(table, cname, col_name_len);
    if (drop_idx < 0) return -1;

    int64_t old_cols  = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_NUMCOLS_OFF);
    int64_t new_cols  = old_cols - 1;
    if (new_cols < 1) return -2;

    int64_t old_cols_arr = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_COLS_OFF);

    /* 1. New columns array without the dropped column */
    char* new_cols_arr = (char*)calloc((size_t)new_cols, NDB_COL_SIZE);
    if (!new_cols_arr) return -1;

    int64_t dst = 0;
    for (int64_t src = 0; src < old_cols; src++) {
        if (src != drop_idx) {
            ndb_alter_copy_col(new_cols_arr + dst * NDB_COL_SIZE,
                               (char*)(intptr_t)old_cols_arr + src * NDB_COL_SIZE);
            dst++;
        }
    }

    /* 2. Resize each row's data */
    int64_t row = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_FIRST_ROW);
    while (row) {
        int64_t* old_data = (int64_t*)*(int64_t*)((char*)(intptr_t)row + NDB_ROW_DATA_OFF);
        int64_t* new_data = (int64_t*)calloc((size_t)new_cols, 8);
        if (!new_data) { ndb7_free((int64_t)(intptr_t)new_cols_arr); return -1; }

        int64_t dj = 0;
        for (int64_t sj = 0; sj < old_cols; sj++) {
            if (sj != drop_idx) {
                new_data[dj] = old_data[sj];
                dj++;
            }
        }

        *(int64_t*)((char*)(intptr_t)row + NDB_ROW_DATA_OFF)    = (int64_t)(intptr_t)new_data;
        *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NUMCOLS_OFF) = new_cols;

        ndb7_free((int64_t)(intptr_t)old_data);
        row = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
    }

    /* 3. Fix pk_column */
    int64_t pk = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_PK_COL);
    if (pk == drop_idx) pk = -1;
    else if (pk > drop_idx) pk -= 1;
    *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_PK_COL) = pk;

    /* 4. internal-ref: Free de dropped column's name string voordat we oude array freeen */
    {
        char* dropped_col = (char*)(intptr_t)old_cols_arr + drop_idx * NDB_COL_SIZE;
        char* dropped_name = *(char**)(dropped_col + NDB_COL_NAME_OFF);
        if (dropped_name) ndb7_free((int64_t)(intptr_t)dropped_name);
    }

    /* 5. Update table */
    ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)old_cols_arr);
    *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_COLS_OFF)    = (int64_t)(intptr_t)new_cols_arr;
    *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_NUMCOLS_OFF) = new_cols;

    return 0;
}

/* RENAME COLUMN: change a column's name */
int64_t ndb_alter_rename_column(int64_t table,
                                 int64_t old_name_ptr, int64_t old_name_len,
                                 int64_t new_name_ptr, int64_t new_name_len) {
    const char* old_name = (const char*)(intptr_t)old_name_ptr;
    int64_t col_idx = ndb_alter_find_col(table, old_name, old_name_len);
    if (col_idx < 0) return -1;

    int64_t columns = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_COLS_OFF);
    char* col = (char*)(intptr_t)columns + col_idx * NDB_COL_SIZE;

    /* internal-ref: Free oude name pointer voordat we nieuwe toewijzen (was memory leak) */
    char* prev_name = *(char**)(col + NDB_COL_NAME_OFF);
    if (prev_name) ndb7_free((int64_t)(intptr_t)prev_name);

    /* Dup new name */
    char* name_copy = (char*)malloc((size_t)(new_name_len + 1));
    if (!name_copy) return -1;
    memcpy(name_copy, (const void*)(intptr_t)new_name_ptr, (size_t)new_name_len);
    name_copy[new_name_len] = 0;

    *(char**)(col + NDB_COL_NAME_OFF) = name_copy;
    *(int64_t*)(col + NDB_COL_NAMELEN_OFF) = new_name_len;

    return 0;
}

/* RENAME TABLE: change table name */
int64_t ndb_alter_rename_table(int64_t table, int64_t new_name_ptr, int64_t new_name_len) {
    /* Table struct: name at offset 0, name_len at offset 8 */
    /* internal-ref: Free oude table name pointer voordat we nieuwe toewijzen (was memory leak) */
    char* old_table_name = *(char**)((char*)(intptr_t)table + 0);
    if (old_table_name) ndb7_free((int64_t)(intptr_t)old_table_name);

    char* name_copy = (char*)malloc((size_t)(new_name_len + 1));
    if (!name_copy) return -1;
    memcpy(name_copy, (const void*)(intptr_t)new_name_ptr, (size_t)new_name_len);
    name_copy[new_name_len] = 0;

    *(char**)((char*)(intptr_t)table + 0)  = name_copy;
    *(int64_t*)((char*)(intptr_t)table + 8) = new_name_len;

    return 0;
}

/* ============================================================
 * internal-ref: Safe column type lookup (avoids NC codegen GEP bug)
 * EvalContext: table(0), table2(8)
 * SqlTable:    columns(16), num_columns(24)
 * SqlColumn:   type_id(16)
 * Returns SQL_TYPE_INTEGER(1), SQL_TYPE_TEXT(2), or SQL_TYPE_REAL(3)
 * ============================================================ */
#define NDB_CTX_TABLE_OFF   0
#define NDB_CTX_TABLE2_OFF  8
#define NDB_SQL_TYPE_INT    1
#define NDB_SQL_TYPE_TEXT   2
#define NDB_SQL_TYPE_REAL   3

int64_t ndb_c_lookup_col_type(int64_t ctx_ptr, int64_t col_name_ptr, int64_t col_name_len) {
    if (!ctx_ptr) return NDB_SQL_TYPE_INT;
    const char* col_name = (const char*)(intptr_t)col_name_ptr;
    
    /* Try primary table */
    int64_t table = *(int64_t*)((char*)(intptr_t)ctx_ptr + NDB_CTX_TABLE_OFF);
    if (table) {
        int64_t columns = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_COLS_OFF);
        int64_t num_cols = *(int64_t*)((char*)(intptr_t)table + NDB_TABLE_NUMCOLS_OFF);
        for (int64_t i = 0; i < num_cols; i++) {
            char* col = (char*)(intptr_t)columns + i * NDB_COL_SIZE;
            char* name = *(char**)(col + NDB_COL_NAME_OFF);
            int64_t name_len = *(int64_t*)(col + NDB_COL_NAMELEN_OFF);
            if (name_len == col_name_len) {
                if (memcmp(name, col_name, (size_t)col_name_len) == 0) {
                    return *(int64_t*)(col + 16);  /* type_id */
                }
            }
        }
    }
    
    /* Try table2 (JOIN) */
    int64_t table2 = *(int64_t*)((char*)(intptr_t)ctx_ptr + NDB_CTX_TABLE2_OFF);
    if (table2) {
        int64_t columns = *(int64_t*)((char*)(intptr_t)table2 + NDB_TABLE_COLS_OFF);
        int64_t num_cols = *(int64_t*)((char*)(intptr_t)table2 + NDB_TABLE_NUMCOLS_OFF);
        for (int64_t i = 0; i < num_cols; i++) {
            char* col = (char*)(intptr_t)columns + i * NDB_COL_SIZE;
            char* name = *(char**)(col + NDB_COL_NAME_OFF);
            int64_t name_len = *(int64_t*)(col + NDB_COL_NAMELEN_OFF);
            if (name_len == col_name_len) {
                if (memcmp(name, col_name, (size_t)col_name_len) == 0) {
                    return *(int64_t*)(col + 16);  /* type_id */
                }
            }
        }
    }
    
    return NDB_SQL_TYPE_INT;
}

/* internal-ref: Safe strlen that doesn't crash on invalid pointers.
 * When exec_str_len_for is called with an integer value (s_val=1, etc.)
 * instead of a real string pointer, exec_strlen would segfault.
 * This helper checks if the pointer is in a valid range before calling strlen.
 * Returns 0 for NULL or suspiciously low addresses. */
int64_t ndb_c_safe_strlen(int64_t s_val) {
    if (s_val < 0x1000) return 0;  /* NULL or near-NULL addresses */
    return (int64_t)strnlen((const char*)(intptr_t)s_val, 65536);
}

/* internal-ref: Determine if a binary comparison should use string mode.
 * AstNode layout: node_type(0), name(8), name_len(16), ..., op(56), left(64), right(72)
 * AST_EXPR_STRING=203, AST_EXPR_COLUMN=200, AST_EXPR_INT=201, AST_EXPR_REAL=204
 * Returns 1 if string comparison, 0 otherwise.
 * This avoids NC codegen issues with the || operator in exec_is_string_operand. */
#define NDB_AST_NODETYPE_OFF  0
#define NDB_AST_NAME_OFF      8
#define NDB_AST_NAMELEN_OFF   16
#define NDB_AST_OP_OFF        56
#define NDB_AST_LEFT_OFF      64
#define NDB_AST_RIGHT_OFF     72

int64_t ndb_c_is_string_comparison(int64_t node_ptr, int64_t ctx_ptr) {
    if (!node_ptr) return 0;
    int64_t left = *(int64_t*)((char*)(intptr_t)node_ptr + NDB_AST_LEFT_OFF);
    int64_t right = *(int64_t*)((char*)(intptr_t)node_ptr + NDB_AST_RIGHT_OFF);
    
    /* Check left operand */
    if (left) {
        int64_t nt = *(int64_t*)(intptr_t)left;
        if (nt == 203) return 1;  /* AST_EXPR_STRING */
        if (nt == 200 && ctx_ptr) {  /* AST_EXPR_COLUMN */
            int64_t name_ptr = *(int64_t*)((char*)(intptr_t)left + NDB_AST_NAME_OFF);
            int64_t name_len = *(int64_t*)((char*)(intptr_t)left + NDB_AST_NAMELEN_OFF);
            /* Use existing ndb_c_lookup_col_type */
            extern int64_t ndb_c_lookup_col_type(int64_t, int64_t, int64_t);
            int64_t tid = ndb_c_lookup_col_type(ctx_ptr, name_ptr, name_len);
            if (tid == 2 || tid == 4) return 1;  /* TEXT or BLOB */
        }
    }
    
    /* Check right operand */
    if (right) {
        int64_t nt = *(int64_t*)(intptr_t)right;
        if (nt == 203) return 1;  /* AST_EXPR_STRING */
        if (nt == 200 && ctx_ptr) {  /* AST_EXPR_COLUMN */
            int64_t name_ptr = *(int64_t*)((char*)(intptr_t)right + NDB_AST_NAME_OFF);
            int64_t name_len = *(int64_t*)((char*)(intptr_t)right + NDB_AST_NAMELEN_OFF);
            extern int64_t ndb_c_lookup_col_type(int64_t, int64_t, int64_t);
            int64_t tid = ndb_c_lookup_col_type(ctx_ptr, name_ptr, name_len);
            if (tid == 2 || tid == 4) return 1;  /* TEXT or BLOB */
        }
    }
    
    return 0;
}

/* internal-ref: Same as above but for REAL (float64) comparison.
 * AST_EXPR_REAL=204
 * Returns 1 if either operand is REAL, 0 otherwise. */
int64_t ndb_c_is_real_comparison(int64_t node_ptr, int64_t ctx_ptr) {
    if (!node_ptr) return 0;
    int64_t left = *(int64_t*)((char*)(intptr_t)node_ptr + NDB_AST_LEFT_OFF);
    int64_t right = *(int64_t*)((char*)(intptr_t)node_ptr + NDB_AST_RIGHT_OFF);
    
    if (left) {
        int64_t nt = *(int64_t*)(intptr_t)left;
        if (nt == 204) return 1;  /* AST_EXPR_REAL */
        if (nt == 200 && ctx_ptr) {  /* AST_EXPR_COLUMN */
            int64_t name_ptr = *(int64_t*)((char*)(intptr_t)left + NDB_AST_NAME_OFF);
            int64_t name_len = *(int64_t*)((char*)(intptr_t)left + NDB_AST_NAMELEN_OFF);
            extern int64_t ndb_c_lookup_col_type(int64_t, int64_t, int64_t);
            int64_t tid = ndb_c_lookup_col_type(ctx_ptr, name_ptr, name_len);
            if (tid == 3) return 1;  /* SQL_TYPE_REAL */
            /* internal-ref: NUMERIC(12) = f64-bits-familie — vergelijk als real. */
            if (tid == 12) return 1;
        }
    }
    
    if (right) {
        int64_t nt = *(int64_t*)(intptr_t)right;
        if (nt == 204) return 1;  /* AST_EXPR_REAL */
        if (nt == 200 && ctx_ptr) {  /* AST_EXPR_COLUMN */
            int64_t name_ptr = *(int64_t*)((char*)(intptr_t)right + NDB_AST_NAME_OFF);
            int64_t name_len = *(int64_t*)((char*)(intptr_t)right + NDB_AST_NAMELEN_OFF);
            extern int64_t ndb_c_lookup_col_type(int64_t, int64_t, int64_t);
            int64_t tid = ndb_c_lookup_col_type(ctx_ptr, name_ptr, name_len);
            if (tid == 3) return 1;  /* SQL_TYPE_REAL */
            /* internal-ref: NUMERIC(12) = f64-bits-familie — vergelijk als real. */
            if (tid == 12) return 1;
        }
    }
    
    return 0;
}

/* internal-ref: ndb_int_to_str — convert int64 to string, return malloc'd char*
 * Used by CAST(expr AS TEXT) */
int64_t ndb_int_to_str(int64_t val) {
    char buf[24];
    int len = snprintf(buf, sizeof(buf), "%lld", (long long)val);
    char* result = (char*)malloc((size_t)(len + 1));
    memcpy(result, buf, (size_t)(len + 1));
    return (int64_t)(intptr_t)result;
}

/* internal-ref: exacte PG 22P02 boolean-parse-foutmelding met literal:
 * 'ja'::bool -> 'invalid input syntax for type boolean: "ja"'.
 * Bouwt prefix + : " + literal + " en returnt malloc'd char*. */
int64_t ndb764_bool_err_msg(int64_t lit_ptr) {
    const char* lit = (const char*)(intptr_t)lit_ptr;
    if (!lit) lit = "";
    size_t n = strlen(lit);
    if (n > 128) n = 128;   /* literal-cap tbv berichtlengte */
    const char* prefix = "invalid input syntax for type boolean: \"";
    size_t plen = strlen(prefix);
    char* result = (char*)malloc(plen + n + 2);
    memcpy(result, prefix, plen);
    memcpy(result + plen, lit, n);
    result[plen + n] = '"';
    result[plen + n + 1] = '\0';
    return (int64_t)(intptr_t)result;
}

/* internal-ref: boolean slot -> PG boolean_out text ("true"/"false").
 * Used by CAST(bool AS TEXT) — (1=1)::text = 'true' (orakel :54330). */
int64_t ndb_bool_to_str346(int64_t val) {
    const char* s = (val != 0) ? "true" : "false";
    size_t n = strlen(s);
    char* result = (char*)malloc(n + 1);
    memcpy(result, s, n + 1);
    return (int64_t)(intptr_t)result;
}

/* internal-ref: REAL (IEEE754 bits) -> TEXT. Shortest representation that
 * round-trips: %g gives up to 6 significant digits which loses precision
 * for doubles like 3.14159265358979 — use %.17g and trim redundant
 * trailing zeros in the fraction. */
/* internal-ref G3: f64-bits -> float4-geronde f64-bits (single rounding:
 * via (float)d, C-conversie rondt naar dichtstbijzijnde f32 — PG
 * float4-in). 1.23456789 -> bits 0x3ff3c0ca40000000 (1.2345678806304932).
 * Inf/NaN blijven Inf/NaN (C-cast propageert). */
int64_t ndb766_f4_bits(int64_t real_bits) {
    double d;
    memcpy(&d, &real_bits, 8);
    float f = (float)d;
    double out = (double)f;
    int64_t r;
    memcpy(&r, &out, 8);
    return r;
}

/* internal-ref G3: PG float4_out — shortest %.*g die round-tript naar
 * DÉZELFDE f32 (orakel :54330: 1.23456789::real -> '1.2345679',
 * 123456789::real -> '1.2345679e+08', 0.1::real -> '0.1'). Zelfde
 * trailing-zero-trim + ".0"-behoud als ndb_real_to_str. */

/* internal-ref: PG float_out-stijl: shortest round-trip digits + stijlregel.
 * plain ("3.14","100","0.0001") iff -3 <= decpt <= maxplain, anders sci
 * "d.ddde+XX" (2 exp-cijfers). Retour = nieuwe len; buf NUL-terminated. */
static int ndb771_reststyle(char *buf, int len, int maxplain) {
    if (len <= 0) return len;
    char digs[64];
    int ndig = 0, exp10 = 0, has_exp = 0, neg = 0, i = 0;
    if (buf[0] == '-') { neg = 1; i = 1; }
    for (; i < len; i++) {
        char ch = buf[i];
        if (ch >= '0' && ch <= '9') { if (ndig < 63) digs[ndig++] = ch; }
        else if (ch == 'e' || ch == 'E') { has_exp = 1; exp10 = (int)strtol(buf+i+1, NULL, 10); break; }
    }
    int lead = 0;
    while (lead < ndig && digs[lead] == '0') lead++;
    int sig = ndig - lead;
    if (sig == 0) { digs[0] = '0'; ndig = 1; lead = 0; sig = 1; }
    /* decpt: exponent-vorm -> exp10+1; plain -> uit string leiden */
    int decpt;
    if (has_exp) decpt = exp10 + 1;
    else {
        int j = neg ? 1 : 0, intlen = 0;
        while (j < len && buf[j] >= '0' && buf[j] <= '9') { intlen++; j++; }
        if (intlen > 0 && buf[neg?1:0] == '0' && intlen == 1) {
            /* 0.000abc: decpt = -(nullen vóór eerste nonzero) */
            decpt = 0; j++;
            while (j < len && buf[j] == '0') { decpt--; j++; }
        } else decpt = intlen;
    }
    while (sig > 1 && digs[lead+sig-1] == '0') sig--;   /* trailing zeros */
    int w = 0;
    if (sig == 1 && digs[lead] == '0') {                 /* waarde nul */
        buf[0] = '0'; buf[1] = '\0'; return 1;
    }
    if (decpt < -3 || decpt > maxplain) {                /* sci */
        if (neg) buf[w++] = '-';
        buf[w++] = digs[lead];
        if (sig > 1) { buf[w++] = '.'; for (int k = 1; k < sig; k++) buf[w++] = digs[lead+k]; }
        int e = decpt - 1;
        buf[w++] = 'e';
        if (e < 0) { buf[w++] = '-'; e = -e; } else buf[w++] = '+';
        char eb[16];
        int el = snprintf(eb, sizeof(eb), "%02d", e);
        for (int k = 0; k < el; k++) buf[w++] = eb[k];
    } else {                                             /* plain */
        if (neg) buf[w++] = '-';
        if (decpt <= 0) {
            buf[w++] = '0'; buf[w++] = '.';
            for (int k = 0; k < -decpt; k++) buf[w++] = '0';
            for (int k = 0; k < sig; k++) buf[w++] = digs[lead+k];
        } else if (sig >= decpt) {
            for (int k = 0; k < decpt; k++) buf[w++] = digs[lead+k];
            if (sig > decpt) { buf[w++] = '.'; for (int k = decpt; k < sig; k++) buf[w++] = digs[lead+k]; }
        } else {
            for (int k = 0; k < sig; k++) buf[w++] = digs[lead+k];
            for (int k = sig; k < decpt; k++) buf[w++] = '0';
        }
    }
    buf[w] = '\0';
    return w;
}

int64_t ndb766_real4_to_str(int64_t real_bits) {
    double d;
    memcpy(&d, &real_bits, 8);
    float f = (float)d;
    char buf[40];
    int len = 0;
    for (int prec = 1; prec <= 9; prec++) {
        len = snprintf(buf, sizeof(buf), "%.*g", prec, (double)f);
        float back = (float)strtod(buf, NULL);
        if (back == f) break;           /* shortest round-trip gevonden */
    }
    /* internal-ref: PG float4_out-stijl (plain iff -3 <= decpt <= 6;
     * orakel: 1234567::real -> 1.234567e+06, 0.0001 -> 0.0001). */
    len = ndb771_reststyle(buf, len, 6);
    char* result = (char*)malloc((size_t)(len + 1));
    if (!result) return 0;
    memcpy(result, buf, (size_t)len);
    result[len] = '\0';
    return (int64_t)(intptr_t)result;
}

int64_t ndb_real_to_str(int64_t real_bits) {
    double d;
    memcpy(&d, &real_bits, 8);
    if (isnan(d)) {
        char* r = (char*)malloc(4);
        if (!r) return 0;
        memcpy(r, "NaN", 3); r[3] = '\0';
        return (int64_t)(intptr_t)r;
    }
    if (isinf(d)) {
        const char* s = d > 0 ? "Infinity" : "-Infinity";
        size_t sl = strlen(s);
        char* r = (char*)malloc(sl + 1);
        if (!r) return 0;
        memcpy(r, s, sl); r[sl] = '\0';
        return (int64_t)(intptr_t)r;
    }
    /* internal-ref: PG float8_out = shortest round-trip + stijlregel
     * (plain iff -3 <= decpt <= 15; orakel :54330). Vóór deze fix:
     * vast %.17g -> '3.1400000000000001'. Idioom = internal-ref G3 (float4). */
    char buf[64];
    int len = 0;
    for (int prec = 1; prec <= 17; prec++) {
        len = snprintf(buf, sizeof(buf), "%.*g", prec, d);
        double back = strtod(buf, NULL);
        if (back == d) break;
    }
    len = ndb771_reststyle(buf, len, 15);
    char* result = (char*)malloc((size_t)(len + 1));
    if (!result) return 0;
    memcpy(result, buf, (size_t)len);
    result[len] = '\0';
    return (int64_t)(intptr_t)result;
}

/* ============================================================
 * internal-ref: NUMERIC render-schaal (PG dscale) helpers.
 *
 * PG numeric is base-10000: value = 0.d1 d2 ... x 10000^(weight+1),
 * weight = index van de eerste niet-nul digit-groep (min 4 ints per
 * groep). select_div_scale() (numeric.c) kiest de output-schaal van
 * numeric_div: rscale = max(16 - 4*qweight, dscale inputs), geclampt
 * op [0, 30]. AVG = numeric_div(sumX, N) dus idem.
 * ============================================================ */

/* weight + eerste digit-groep van |v| in base-10000 (PG-notatie). */
static void ndb598_wfirst(double v, int* w, int* first) {
    v = fabs(v);
    if (v == 0.0) { *w = 0; *first = 0; return; }
    int e = (int)floor(log10(v));            /* digits voor de punt - 1 */
    int ww = (int)floor((double)(e + 4) / 4.0) - 1;  /* = floor((e+1+3)/4)-1 */
    double p = pow(10000.0, (double)ww);
    int ff = (int)(v / p);                    /* eerste groep, 1..9999 */
    if (ff < 1) { ff = 1; }
    if (ff > 9999) {
        /* randgeval log10-afgronding: promoot naar volgende groep */
        ww += 1; ff = 1;
    }
    *w = ww; *first = ff;
}

/* PG select_div_scale: rscale voor numeric_div(a, b).
 * Arguments zijn f64-bit-patterns (int64), geen int-waarden! */
int64_t ndb598_div_rscale(int64_t num_bits, int64_t den_bits,
                          int64_t ds1, int64_t ds2) {
    double a, b;
    memcpy(&a, &num_bits, 8);
    memcpy(&b, &den_bits, 8);
    if (a == 0.0 || b == 0.0) {
        /* PG: 0-denominator hoort niet voor te komen (div door 0 wordt
         * elders gevangen); geef veilige default 16 terug. */
        return 16;
    }
    int w1, f1, w2, f2;
    ndb598_wfirst(a, &w1, &f1);
    ndb598_wfirst(b, &w2, &f2);
    int qw = w1 - w2;              /* weight van het quotient */
    /* qweight ~ w1 - w2, met correctie als f1 <= f2 (borrow) */
    if (f1 <= f2) qw -= 1;
    int rs = 16 - qw * 4;
    if (ds1 >= 0 && rs < ds1) rs = (int)ds1;
    if (ds2 >= 0 && rs < ds2) rs = (int)ds2;
    if (rs < 0) rs = 0;
    if (rs > 30) rs = 30;          /* NUMERIC_MAX_DISPLAY_SCALE-klem */
    return (int64_t)rs;
}

/* internal-ref: render f64-bits met vaste schaal (PG numeric_out vorm).
 * Retourneert malloc'd C-string; scale <= 0 -> integer-vorm. */
int64_t ndb_real_to_str_scaled(int64_t real_bits, int64_t scale) {
    if (scale < 0) return ndb_real_to_str(real_bits);
    double d;
    memcpy(&d, &real_bits, 8);
    char buf[512];
    int s = (int)scale;
    if (s > 60) s = 60;            /* bufferveiligheid */
    int len = snprintf(buf, sizeof(buf), "%.*f", s, d);
    if (len < 0 || (size_t)len >= sizeof(buf)) {
        return ndb_real_to_str(real_bits);   /* fallback */
    }
    char* result = (char*)malloc((size_t)len + 1);
    memcpy(result, buf, (size_t)len);
    result[len] = '\0';
    return (int64_t)(intptr_t)result;
}

/* internal-ref: strtod-exacte decimal->f64 voor REAL-literals.
 * De NC-mantisse-route (sql_mant_to_real: mantisse/10^n in één divisie)
 * double-rondt zodra de mantisse zelf niet f64-representeerbaar is:
 * 3.3333333333333333 (mant 33333333333333333 > 2^53) -> 3.333333333333333
 * i.p.v. 3.3333333333333335 — 1 ULP te laag, terwijl de ROUNDTRIP via
 * strtod exact is. Gelijk gedrag als het bestaande TEXT->REAL-pad
 * (internal-ref, ndb_text_to_real_bits hierboven: strtod op NUL-copy).
 * Retourneert f64-bits (internal-ref ABI: nooit double-return). */
int64_t ndb366_strtod_real(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    int64_t len = text_len;
    if (!s || len <= 0) return ndb_d2i(0.0);
    char buf[512];
    if (len > (int64_t)sizeof(buf) - 1) len = (int64_t)sizeof(buf) - 1;
    memcpy(buf, s, (size_t)len);
    buf[len] = '\0';
    /* alleen strtod-tekens doorlaten (zelfde filter als internal-ref) */
    for (int64_t j = 0; j < len; j++) {
        char c = buf[j];
        if (!((c >= '0' && c <= '9') || c == '.' || c == '-' || c == '+'
              || c == 'e' || c == 'E')) {
            buf[j] = '\0';
            break;
        }
    }
    return ndb_d2i(strtod(buf, NULL));
}

/* internal-ref: kwantiseer f64-bits naar een vaste decimal-schaal (round-half-
 * even, zoals PG numeric round). Dit is de waarde-kant van de internal-ref/
 * 617-render-schaal: het SLOT krijgt de gekwantiseerde bits, zodat
 * vergelijkingen (=, IN, BETWEEN, CASE), opslag en verdere arithmetiek
 * de numerieke waarde zien i.p.v. de binaire ruisonen (0.1+0.2 ->
 * 0.30000000000000004-bits). Implementatie via snprintf("%.*f") + strtod
 * roundtrip: dit is binair EXACT gelijk aan de render (ndb_real_to_str_
 * scaled) — de gekwantiseerde waarde rendert dus zonder dubbele afronding
 * exact op dezelfde schaal. scale <= 0 -> integer-vorm (trailing zero's
 * gestript door de roundtrip). Retourneert f64-bits. */
int64_t ndb366_quantize_bits(int64_t real_bits, int64_t scale) {
    if (scale < 0) return real_bits;           /* onbekende schaal: geen kwantisering */
    double d;
    memcpy(&d, &real_bits, 8);
    char buf[512];
    int s = (int)scale;
    if (s > 60) s = 60;                        /* bufferveiligheid, idem 598 */
    int len = snprintf(buf, sizeof(buf), "%.*f", s, d);
    if (len < 0 || (size_t)len >= sizeof(buf)) return real_bits;
    return ndb_d2i(strtod(buf, NULL));
}

/* internal-ref: tel decimalen na de '.' in een real-literal-token (scale). */
int64_t ndb598_literal_scale(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    int64_t n = 0;
    int seen_dot = 0;
    for (int64_t i = 0; i < text_len; i++) {
        char c = s[i];
        if (c == '.') { seen_dot = 1; }
        else if (seen_dot && c >= '0' && c <= '9') { n++; }
    }
    return n;
}

/* internal-ref: PG numeric_in display-scale van een STRING-literal voor
 * '<tekst>'::numeric (zonder typmod). PG numeric.c/set_var_from_str:
 * dscale = aantal digits ná '.', gecorrigeerd met de exponent en
 * geklemd op >= 0 (orakel :54330 PG18: '4.0'->1, '4.50'->2,
 * '4.0e2'->0 ('400'), '4.00e1'->1 ('40.0'), '4e-1'->1 ('0.4')).
 * Leading/trailing whitespace en teken zijn toegestaan (PG numeric_in).
 * Retourneert -1 wanneer de tekst géén geldig numeriek literal is
 * (NaN/Infinity/junk/dubbele punt) -> caller valt terug op legacy. */
int64_t ndb855_str_dscale(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    int64_t i = 0;
    while (i < text_len && (s[i]==' '||s[i]=='\t'||s[i]=='\n'||s[i]=='\r')) i++;
    if (i < text_len && (s[i]=='+'||s[i]=='-')) i++;
    int64_t frac_digits = 0, seen_dot = 0, any_digit = 0;
    while (i < text_len && ((s[i]>='0'&&s[i]<='9') || s[i]=='.' || s[i]=='_')) {
        if (s[i]=='_') { i++; continue; }   /* internal-ref E-5: separator */
        if (s[i]=='.') {
            if (seen_dot) return -1;
            seen_dot = 1;
        } else {
            any_digit = 1;
            if (seen_dot) frac_digits++;
        }
        i++;
    }
    if (!any_digit) return -1;
    int64_t exp = 0;
    if (i < text_len && (s[i]=='e'||s[i]=='E')) {
        i++;
        int64_t esign = 1;
        if (i < text_len && (s[i]=='+'||s[i]=='-')) { if (s[i]=='-') esign = -1; i++; }
        int64_t ed = 0, eany = 0;
        while (i < text_len && s[i]>='0'&&s[i]<='9') {
            if (ed < 1000000) ed = ed*10 + (s[i]-'0');
            eany = 1;
            i++;
        }
        if (!eany) return -1;
        exp = esign * ed;
    }
    while (i < text_len && (s[i]==' '||s[i]=='\t'||s[i]=='\n'||s[i]=='\r')) i++;
    if (i != text_len) return -1;
    int64_t ds = frac_digits - exp;
    if (ds < 0) ds = 0;
    return ds;
}

/* internal-ref: exacte decimale expansie van een numeriek literal mét
 * exponent ("1e308" -> 309 digits, "1.5e-3" -> "0.0015"). PG numeric
 * is exact (geen f64 tussenschakel); de f64-shortest-render verliest
 * de exacte waarde buiten ~17 significante digits. Implementatie:
 * mantisse-digits (zonder '.') verzamelen, decimaal punt schuiven via
 * de exponent — pure tekenverwerking, géén binaire float.
 * Retourneert malloc'd tekst (caller: kanaal g_882_cell_text, colscale
 * -2) of 0 bij ongeldige input / buiten redelijke grenzen (exp <= 10000
 * → PG zelf geeft 22003 "value overflows numeric format" boven de
 * 1000-digit dscale/weight limieten; >10000 hier = 0 → caller
 * f64-fallback). */
int64_t ndb829_expand_numeric(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    if (!s || text_len <= 0 || text_len > 128) return 0;
    /* mantisse-digits + frac-telling (digits ná '.') */
    char digits[160];
    int64_t nd = 0, frac = 0, seen_dot = 0, any = 0;
    int64_t i = 0;
    for (; i < text_len; i++) {
        char c = s[i];
        if (c == '.') {
            if (seen_dot) return 0;
            seen_dot = 1;
        } else if (c >= '0' && c <= '9') {
            if (nd >= (int64_t)sizeof(digits)) return 0;
            digits[nd++] = c;
            if (seen_dot) frac++;
            any = 1;
        } else if (c == 'e' || c == 'E') {
            break;
        } else if (c == '_') {
            continue;               /* digit-separator (internal-ref) */
        } else {
            return 0;               /* sign hoort niet in het token */
        }
    }
    if (!any) return 0;
    int64_t exp = 0;
    int has_exp = 0;
    if (i < text_len && (s[i] == 'e' || s[i] == 'E')) {
        i++;
        int64_t esign = 1;
        if (i < text_len && (s[i] == '+' || s[i] == '-')) {
            if (s[i] == '-') esign = -1;
            i++;
        }
        int64_t ed = 0, eany = 0;
        for (; i < text_len; i++) {
            char c = s[i];
            if (c >= '0' && c <= '9') {
                if (ed < 1000000) ed = ed * 10 + (c - '0');
                eany = 1;
            } else if (c == '_') {
                continue;
            } else {
                return 0;
            }
        }
        if (!eany) return 0;
        exp = esign * ed;
        has_exp = 1;
    }
    if (i != text_len) return 0;
    if (!has_exp) return 0;         /* alléén exponent-vormen (internal-ref) */
    if (exp > 10000 || exp < -10000) return -1;  /* PG 22003-signaal */
    int64_t k;
    /* leading zeros strippen (orakel: 007e2 -> '700', 0.5e2 -> '50',
     * niet '00700'/'050') — mantissa-as-integer verandert niet, dus
     * frac/exp tellen ongewijzigd door (waarde = int(digits) *
     * 10^(exp-frac)). Alléén-nullen: waarde 0 — dan dscale-vorm. */
    int64_t z = 0;
    while (z < nd - 1 && digits[z] == '0') z++;
    if (digits[z] == '0' && nd - z == 1) {
        /* alle digits nul: "0" of "0."+nullen (dscale = frac-exp > 0) */
        int64_t ds = frac - exp;
        char* out0 = (char*)malloc((size_t)(ds > 0 ? ds + 3 : 2));
        if (!out0) return 0;
        char* w0 = out0;
        *w0++ = '0';
        if (ds > 0) {
            *w0++ = '.';
            for (k = 0; k < ds; k++) *w0++ = '0';
        }
        *w0 = 0;
        return (int64_t)(intptr_t)out0;
    }
    if (z > 0) {
        for (k = 0; k < nd - z; k++) digits[k] = digits[k + z];
        nd -= z;
    }
    /* decimaal punt positie: nd + (exp - frac) → digits vóór de punt */
    int64_t ip = nd + exp - frac;
    /* totaal-lengte: ip >= nd → ip digits (geen punt); 0 <= ip < nd →
     * ip digits + '.' + (nd-ip) frac-digits; ip < 0 → "0." + (-ip)
     * nullen + nd digits. Orakel: 10.5e-2 = "0.105" (ip=0 → leading
     * "0."), 1.5e2 = "150" (ip=3), 1e-3 = "0.001" (ip=-2). */
    int64_t out_len;
    if (ip >= nd) {
        out_len = ip;
    } else if (ip >= 0) {
        out_len = 1 + ip + 1 + (nd - ip);      /* "0" + digits + '.' + rest */
        if (ip > 0) out_len = ip + 1 + (nd - ip);  /* echte int-digits */
    } else {
        out_len = 2 + (-ip) + nd;              /* "0." + nullen + digits */
    }
    if (out_len > 20010) return 0;             /* PG 22003-grens (1000+ digits) */
    char* out = (char*)malloc((size_t)out_len + 8);
    if (!out) return 0;
    char* w = out;
    if (ip >= nd) {
        /* alle digits vóór de punt (+ aanvullende nullen via exp) */
        for (k = 0; k < nd; k++) *w++ = digits[k];
        for (k = nd; k < ip; k++) *w++ = '0';
    } else if (ip >= 0) {
        /* digits vóór de punt (kan 0 zijn → leading "0" zoals PG) */
        for (k = 0; k < ip; k++) *w++ = digits[k];
        if (ip == 0) *w++ = '0';
        *w++ = '.';
        for (k = ip; k < nd; k++) *w++ = digits[k];
    } else {
        *w++ = '0';
        *w++ = '.';
        for (k = 0; k < -ip; k++) *w++ = '0';
        for (k = 0; k < nd; k++) *w++ = digits[k];
    }
    *w = 0;
    return (int64_t)(intptr_t)out;
}


/* internal-ref X1: exacte string->numeric expansie (PG numeric_in-pariteit).
 * Verschil met ndb829_expand_numeric: accepteert OOK plain-decimale vormen
 * (zonder exponent), sign (+/-), leading/trailing whitespace en '_'-sepa-
 * rators, en behoudt trailing zeros (dscale = frac - exp, min 0). Orakel
 * :54330 PG18.1 (25sep): '1.50'->1.50, '007.0700'->7.0700, '-0.000'->0.000,
 * '1.2300e-2'->0.012300, '0.00e2'->0, '0.00e-2'->0.0000, ' 5'->5, '1_0'->10.
 * Retour: malloc'd NUL-terminated exacte tekst; 0 = geen geldige numeric-
 * string voor dit pad (caller valt terug op het legacy f64-pad). */
int64_t ndb771_str_exact_numeric(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    if (!s || text_len <= 0 || text_len > 160) return 0;
    int64_t i = 0;
    while (i < text_len && (s[i]==' '||s[i]=='\t'||s[i]=='\n'||s[i]=='\r')) i++;
    int64_t neg = 0;
    if (i < text_len && (s[i]=='+'||s[i]=='-')) { if (s[i]=='-') neg = 1; i++; }
    char digits[192];
    int64_t nd = 0, frac = 0, seen_dot = 0, any = 0;
    for (; i < text_len; i++) {
        char c = s[i];
        if (c == '.') {
            if (seen_dot) return 0;
            seen_dot = 1;
        } else if (c >= '0' && c <= '9') {
            if (nd >= (int64_t)sizeof(digits)) return 0;
            digits[nd++] = c;
            if (seen_dot) frac++;
            any = 1;
        } else if (c == 'e' || c == 'E') {
            break;
        } else if (c == '_') {
            continue;
        } else if (c==' '||c=='\t'||c=='\n'||c=='\r') {
            /* trailing whitespace: alleen toegestaan ná het numerieke deel */
            break;
        } else {
            return 0;
        }
    }
    if (!any) return 0;
    int64_t exp = 0, has_exp = 0;
    if (i < text_len && (s[i]=='e'||s[i]=='E')) {
        i++;
        int64_t esign = 1;
        if (i < text_len && (s[i]=='+'||s[i]=='-')) { if (s[i]=='-') esign = -1; i++; }
        int64_t ed = 0, eany = 0;
        for (; i < text_len; i++) {
            char c = s[i];
            if (c >= '0' && c <= '9') {
                if (ed < 1000000) ed = ed*10 + (c-'0');
                eany = 1;
            } else if (c == '_') {
                continue;
            } else if (c==' '||c=='\t'||c=='\n'||c=='\r') {
                break;
            } else {
                return 0;
            }
        }
        if (!eany) return 0;
        exp = esign * ed;
        has_exp = 1;
        while (i < text_len && (s[i]==' '||s[i]=='\t'||s[i]=='\n'||s[i]=='\r')) i++;
    }
    while (i < text_len && (s[i]==' '||s[i]=='\t'||s[i]=='\n'||s[i]=='\r')) i++;
    if (i != text_len) return 0;
    if (exp > 10000 || exp < -10000) return -1;  /* PG 22003-signaal */
    (void)has_exp;
    /* -0 normalisatie: mantisse alléén-nullen -> geen minteken (orakel:
     * '-0'->0, '-0.000'->0.000; PG numeric heeft geen -0). */
    int64_t z = 0;
    while (z < nd - 1 && digits[z] == '0') z++;
    if (digits[z] == '0' && nd - z == 1) {
        int64_t ds = frac - exp;
        if (ds < 0) ds = 0;
        char* out0 = (char*)malloc((size_t)(ds > 0 ? ds + 3 : 2));
        if (!out0) return 0;
        char* w0 = out0;
        *w0++ = '0';
        if (ds > 0) {
            *w0++ = '.';
            for (int64_t k = 0; k < ds; k++) *w0++ = '0';
        }
        *w0 = 0;
        return (int64_t)(intptr_t)0 + (int64_t)(intptr_t)out0;
    }
    if (z > 0) {
        for (int64_t k = 0; k < nd - z; k++) digits[k] = digits[k + z];
        nd -= z;
    }
    /* decimale punt-positie: nd + (exp - frac) digits vóór de punt */
    int64_t ip = nd + exp - frac;
    int64_t out_len;
    if (ip >= nd) {
        out_len = ip + (neg ? 1 : 0);
    } else if (ip >= 0) {
        out_len = 2 + nd + (neg ? 1 : 0);
    } else {
        out_len = 2 + (-ip) + nd + (neg ? 1 : 0);
    }
    if (out_len > 20010) return 0;
    char* out = (char*)malloc((size_t)out_len + 8);
    if (!out) return 0;
    char* w = out;
    if (neg) *w++ = '-';
    if (ip >= nd) {
        for (int64_t k = 0; k < nd; k++) *w++ = digits[k];
        for (int64_t k = nd; k < ip; k++) *w++ = '0';
    } else if (ip >= 0) {
        for (int64_t k = 0; k < ip; k++) *w++ = digits[k];
        if (ip == 0) *w++ = '0';
        *w++ = '.';
        for (int64_t k = ip; k < nd; k++) { *w++ = digits[k]; }
    } else {
        *w++ = '0';
        *w++ = '.';
        for (int64_t k = 0; k < -ip; k++) *w++ = '0';
        for (int64_t k = 0; k < nd; k++) *w++ = digits[k];
    }
    *w = 0;
    return (int64_t)(intptr_t)out;
}


/* internal-ref X1: aantal significante digits in een numeric-string (na sign/
 * whitespace-strip, leading zeros eraf, '_' genegeerd, exponent genegeerd —
 * trailing frac-zeros TELLEN mee als significant vóór de drempelcheck).
 * Retour -1 = geen geldige numeric-prefix. */
int64_t ndb771_sig_digits(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    if (!s || text_len <= 0 || text_len > 160) return -1;
    int64_t i = 0;
    while (i < text_len && (s[i]==' '||s[i]=='\t'||s[i]=='\n'||s[i]=='\r')) i++;
    if (i < text_len && (s[i]=='+'||s[i]=='-')) i++;
    int64_t nd = 0, seen_dot = 0, any = 0, seen_nonzero = 0;
    for (; i < text_len; i++) {
        char c = s[i];
        if (c >= '0' && c <= '9') {
            any = 1;
            /* significante digits = alles ná de eerste nonzero (trailing
             * zeros meetellend; leading zeros van int- ÉN frac-deel niet:
             * '007.0700' -> 70700 = 5, '-0.000' -> 0, '0.500' -> 500 = 3) */
            if (!seen_nonzero && c == '0') continue;
            seen_nonzero = 1;
            nd++;
        } else if (c == '.') {
            if (seen_dot) break;
            seen_dot = 1;
        } else {
            break;
        }
    }
    if (!any) return -1;
    return nd;
}

/* internal-ref X1/I20: negatieve nul-string ('-0', '-0.000', ' -0.00e2 ') —
 * minteken aanwezig én mantisse alléén-nullen. PG numeric_in normaliseert
 * naar +0 (met dscale); het f64-pad rendert '-0'/'-0.000' (live defect).
 * Retour 1 = neg-zero, 0 = niet. */
int64_t ndb771_is_neg_zero_str(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    if (!s || text_len <= 0 || text_len > 160) return 0;
    int64_t i = 0;
    while (i < text_len && (s[i]==' '||s[i]=='\t'||s[i]=='\n'||s[i]=='\r')) i++;
    int64_t neg = 0;
    if (i < text_len && (s[i]=='+'||s[i]=='-')) { if (s[i]=='-') neg = 1; i++; }
    if (!neg) return 0;
    int64_t any = 0, nonzero = 0, stopped = 0;
    for (; i < text_len && !stopped; i++) {
        char c = s[i];
        if (c >= '0' && c <= '9') {
            any = 1;
            if (c != '0') nonzero = 1;
        } else if (c == '.' || c == '_') {
            /* punt/separator door */
        } else if (c=='e'||c=='E') {
            stopped = 1; /* exponent mag cijfers bevatten — stop scan */
        } else {
            stopped = 1;
        }
    }
    if (!any) return 0;
    if (nonzero) return 0;
    return 1;
}

/* internal-ref: numeriek prefix-scanner voor de SQL-lexer. PostgreSQL-lex-gedrag
 * (PG16+): integer-literals in radix 16 (0x/0X), 8 (0o/0O) en 2 (0b/0B),
 * en '_' als digit-separator in integer/real-literals (geen dubbele, niet
 * als eerste/laatste teken van een digit-groep; in hex ook tussen a-f).
 * Retourneert de scanlengte van het volledige numerieke prefix;
 * *out_radix krijgt 10/16/8/2 (radix-prefixed vorm), of 10 met
 * *out_radixlit=1 wanneer het "0x"-deel géén geldig vervolg had (de "0"
 * is dan een decimaal integer en x.. wordt een aparte identifier —
 * legacy-gedrag voor kapotte literals zoals "0x" alleen).
 * Packed return (internal-ref/&-les: address-taken locals + OPT-006-promotion
 * geeft bij plain toekenning pointer-waarde i.p.v. deref — see wip1 SEGV):
 *   bits 0..31  = scan-lengte (olen)
 *   bits 32..63 = radix (2/8/10/16)
 *   bit  60     = JUNK-flag (PG: "trailing junk after numeric literal");
 *                zet ook bij "0x" zonder digits ("invalid hexadecimal
 *                integer") — caller maakt er een harde parse-error van.
 * return 0 = géén geldig numeriek prefix. */

/* ======================================================================
 * internal-ref: E''-escape-string decode (PG Escape_String_Constants).
 * Pad: lexer (sql_tokenize_capped) detecteert E/e + '...' en roept
 * ndb865_decode_escapes aan; het resultaat is de DECODED body (back-
 * slash-escapes verwerkt, '' al gecollapst). N''-literals (BPCHAR-
 * typen in NDB) hebben géén escape-processing en draaien door de
 * gewone ''-collapse (ndb648_unescape_copy-pad).
 *
 * PG-semantiek (gemeten orakel :54330, 13sep):
 *   \b \f \n \r \t \v \\ \' -> controle-char / letterlijk
 *   \xHH (max 2 hex)        -> byte (0 digits: 'x' letterlijk)
 *   \uXXXX (4), \UXXXXXXXX (8) -> codepoint -> UTF-8
 *       incompleet -> 22025 "invalid Unicode escape"
 *       surrogate / >10FFFF -> 42601 "invalid Unicode escape value"
 *   \NNN octaal (max 3)     -> byte & 0xFF
 *   onbekende \q            -> backslash WEG, q behouden
 *   \' sluit de string NIET (lexer: backslash-aware scan)
 *   nà decode: UTF-8 validatie van de héle buffer ->
 *       22021 "invalid byte sequence for encoding \"UTF8\": 0x%02x"
 *
 * Return: (olen << 8) | code  — code 0 = ok, 1 = error (bericht in
 * ndb865_last_msg()). Output-buffer is static (max 64KB literal).
 * ====================================================================== */
static char ndb865_msg_buf[160];
static const char* ndb865_last_msg_ptr = "no error";

const char* ndb865_last_msg(void) {
    return ndb865_last_msg_ptr;
}

static int ndb865_hexval(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/* UTF-8 validatie zoals pg_verify_mb: retrograde/overlong/surrogate/
 * >10FFFF zijn ongeldig. Retourneert -1 bij fout met de offending
 * byte-positie in *badpos. */
static int ndb865_utf8_valid(const unsigned char* buf, int64_t len,
                             int64_t* badpos) {
    int64_t i = 0;
    while (i < len) {
        unsigned char b0 = buf[i];
        if (b0 == 0x00) { *badpos = i; return -1; } /* internal-ref: NUL -> 22021 */
        if (b0 < 0x80) { i++; continue; }
        int need; uint32_t cp;
        if ((b0 & 0xE0) == 0xC0) { need = 1; cp = b0 & 0x1F; }
        else if ((b0 & 0xF0) == 0xE0) { need = 2; cp = b0 & 0x0F; }
        else if ((b0 & 0xF8) == 0xF0) { need = 3; cp = b0 & 0x07; }
        else { *badpos = i; return -1; }
        if (i + need >= len) { *badpos = i; return -1; }  /* truncated */
        for (int k = 1; k <= need; k++) {
            unsigned char bk = buf[i + k];
            if ((bk & 0xC0) != 0x80) { *badpos = i + k; return -1; }
            cp = (cp << 6) | (bk & 0x3F);
        }
        if (b0 == 0x00) { *badpos = i; return -1; } /* internal-ref: NUL */
        /* overlong / surrogate / >10FFFF */
        if ((need == 1 && cp < 0x80) ||
            (need == 2 && cp < 0x800) ||
            (need == 3 && cp < 0x10000) ||
            (cp >= 0xD800 && cp <= 0xDFFF) ||
            cp > 0x10FFFF) {
            *badpos = i;
            return -1;
        }
        i += need + 1;
    }
    return 0;
}

static void ndb865_utf8_emit(unsigned char* out, int64_t* w, uint32_t cp) {
    if (cp < 0x80) {
        out[(*w)++] = (unsigned char)cp;
    } else if (cp < 0x800) {
        out[(*w)++] = (unsigned char)(0xC0 + (cp >> 6));
        out[(*w)++] = (unsigned char)(0x80 + (cp & 0x3F));
    } else if (cp < 0x10000) {
        out[(*w)++] = (unsigned char)(0xE0 + (cp >> 12));
        out[(*w)++] = (unsigned char)(0x80 + ((cp >> 6) & 0x3F));
        out[(*w)++] = (unsigned char)(0x80 + (cp & 0x3F));
    } else {
        out[(*w)++] = (unsigned char)(0xF0 + (cp >> 18));
        out[(*w)++] = (unsigned char)(0x80 + ((cp >> 12) & 0x3F));
        out[(*w)++] = (unsigned char)(0x80 + ((cp >> 6) & 0x3F));
        out[(*w)++] = (unsigned char)(0x80 + (cp & 0x3F));
    }
}

static unsigned char ndb865_out[65536 + 8];

/* internal-ref: onbekende collatie — PG 42704-bericht dynamisch renderen
 * (collation "<naam>" for encoding "UTF8" does not exist). Static buffer,
 * zelfde contract als ndb865_*-kanaal: direct na aanroep lezen; de
 * parser zet hem via sql_parser_set_error in _ndb_last_parse_error_msg
 * (pointer blijft geldig: static storage). */
const char* ndb841_collation_unk(const unsigned char* name, int64_t len) {
    int n = (len < 96) ? (int)len : 96;
    static char ndb841_coll_buf[160];
    snprintf(ndb841_coll_buf, sizeof(ndb841_coll_buf),
             "collation \"%.*s\" for encoding \"UTF8\" does not exist", n, name);
    return ndb841_coll_buf;
}

/* internal-ref r2: locale-collatie (ll_CC-vorm) — bestaat in PG maar is niet
 * bytewise; NDB ondersteunt alleen bytewise. Luid 0A000 (ticket-sanctioned
 * feature-not-supported), PG-stijl bericht met de naam erin. */
const char* ndb841_collation_locale(const unsigned char* name, int64_t len) {
    int n = (len < 96) ? (int)len : 96;
    static char ndb841_locale_buf[192];
    snprintf(ndb841_locale_buf, sizeof(ndb841_locale_buf),
             "nondeterministic collation \"%.*s\" is not supported by NDB"
             " (only bytewise C/POSIX/ucs_basic/pg_c_utf8/default)", n, name);
    return ndb841_locale_buf;
}

/* internal-ref: NC-lezer voor de decode-output-buffer (token-text wijst na
 * de arena-copy er niet meer direct naartoe, maar de lexer-copy-loop
 * leest hem hieruit direct na de decode-aanroep). */
/* internal-ref: unterminated E''-tail render */
const char* ndb865_unterm_msg(const unsigned char* tail, int64_t len) {
    int n = (len < 64) ? (int)len : 64;
    snprintf(ndb865_msg_buf, sizeof(ndb865_msg_buf),
             "unterminated quoted string at or near \"%.*s\"", n, tail);
    ndb865_last_msg_ptr = ndb865_msg_buf;
    return ndb865_last_msg_ptr;
}
/* internal-ref: render de ORIGINELE E'...'-bronvorm (vanaf de E t/m de
 * closing quote, backslash-aware gescand) — PG toont de source, niet
 * de gedecodeerde body. */
const char* ndb865_token_msg_esrc(const unsigned char* e) {
    int64_t r = 2;  /* sla E en opening quote over */
    while (e[r] != 0) {
        if (e[r] == 92 && e[r+1] != 0) { r += 2; continue; }
        if (e[r] == 39) break;
        r++;
    }
    int64_t n = r + 1;  /* inclusief closing quote */
    if (n > 60) n = 60;
    snprintf(ndb865_msg_buf, sizeof(ndb865_msg_buf),
             "syntax error at or near \"%.*s\"", (int)n, e);
    ndb865_last_msg_ptr = ndb865_msg_buf;
    return ndb865_last_msg_ptr;
}
/* internal-ref: PG "syntax error at or near "<tok>"" render */
const char* ndb865_token_msg(const unsigned char* tok, int64_t len) {
    int n = (len < 60) ? (int)len : 60;
    snprintf(ndb865_msg_buf, sizeof(ndb865_msg_buf),
             "syntax error at or near \"%.*s\"", n, tok);
    ndb865_last_msg_ptr = ndb865_msg_buf;
    return ndb865_last_msg_ptr;
}
/* internal-ref (a): PG-pariteit voor punctuatie-tokens. De lexer zet bij
 * single-char tokens text_len=0 (r2946-parser), zodat het internal-ref
 * trailing-garbage-pad `syntax error at or near ""` rendert — een
 * onbruikbare lege melding (assimilatie-route slikte die door en de
 * tabel leek "stil kapot"). PG 18 geeft het echte teken terug, bijv.
 * at or near "(" bij CREATE TABLE zonder komma vóór PRIMARY KEY ("id").
 * Helper: gegeven het SqlToken-type, render het canonieke symbool. */
const char* ndb1235_punct_msg(int64_t ttype) {
    const char *sym = NULL;
    switch (ttype) {
        case 7:  sym = "(";  break;   /* TK_LPAREN */
        case 8:  sym = ")";  break;   /* TK_RPAREN */
        case 9:  sym = ",";  break;   /* TK_COMMA */
        case 10: sym = ";";  break;   /* TK_SEMICOLON */
        case 11: sym = "*";  break;   /* TK_STAR */
        case 12: sym = ".";  break;   /* TK_DOT */
        default: sym = NULL; break;
    }
    if (sym == NULL) return NULL;
    snprintf(ndb865_msg_buf, sizeof(ndb865_msg_buf),
             "syntax error at or near \"%s\"", sym);
    ndb865_last_msg_ptr = ndb865_msg_buf;
    return ndb865_last_msg_ptr;
}
int64_t ndb865_out_ptr(void) {
    return (int64_t)(intptr_t)ndb865_out;
}

/* code in {0 ok, 1 error}; olen = decoded length. Return packing:
 * (olen << 8) | code. Bij code=1 staat de PG-stijl tekst in de msg-buf. */
int64_t ndb865_decode_escapes(int64_t body_ptr, int64_t body_len) {
    const unsigned char* s = (const unsigned char*)(intptr_t)body_ptr;
    int64_t w = 0;
    ndb865_last_msg_ptr = "no error";
    if (!s || body_len < 0) {
        ndb865_last_msg_ptr = "invalid escape string literal";
        return (0 << 8) | 1;
    }
    for (int64_t r = 0; r < body_len; ) {
        unsigned char c = s[r];
        if (c != '\\') {
            if (c == '\'' && r + 1 < body_len && s[r + 1] == '\'') {
                /* '' -> ' (binnen E'' geldt gewone PG-doubling) */
                if (w >= (int64_t)sizeof(ndb865_out)) goto too_long;
                ndb865_out[w++] = '\'';
                r += 2;
                continue;
            }
            if (w >= (int64_t)sizeof(ndb865_out)) goto too_long;
            ndb865_out[w++] = c;
            r++;
            continue;
        }
        /* backslash-escape */
        if (r + 1 >= body_len) {
            /* backslash aan string-einde: lexer-garantie = kan niet
             * (de backslash-aware scan stopt vóór de quote); defensive
             * -> als letterlijk. */
            if (w >= (int64_t)sizeof(ndb865_out)) goto too_long;
            ndb865_out[w++] = '\\';
            r++;
            continue;
        }
        unsigned char e = s[r + 1];
        if (e == 'b')  { ndb865_out[w++] = 0x08; r += 2; continue; }
        if (e == 'f')  { ndb865_out[w++] = 0x0C; r += 2; continue; }
        if (e == 'n')  { ndb865_out[w++] = 0x0A; r += 2; continue; }
        if (e == 'r')  { ndb865_out[w++] = 0x0D; r += 2; continue; }
        if (e == 't')  { ndb865_out[w++] = 0x09; r += 2; continue; }
        if (e == 'v')  { ndb865_out[w++] = 0x0B; r += 2; continue; }
        if (e == '\\') { ndb865_out[w++] = '\\'; r += 2; continue; }
        if (e == '\'') { ndb865_out[w++] = '\''; r += 2; continue; }
        if (e == 'x') {
            /* \xHH: max 2 hex digits; 0 digits -> 'x' letterlijk
             * (backslash weg). */
            int h1 = (r + 2 < body_len) ? ndb865_hexval(s[r + 2]) : -1;
            int h2 = (r + 3 < body_len) ? ndb865_hexval(s[r + 3]) : -1;
            if (h1 < 0) {
                ndb865_out[w++] = 'x';
                r += 2;
                continue;
            }
            unsigned int val = (unsigned int)h1;
            int adv = 2;
            if (h2 >= 0) { val = (val << 4) | (unsigned int)h2; adv = 3; }
            ndb865_out[w++] = (unsigned char)val;
            r += 1 + adv;
            continue;
        }
        if (e == 'u' || e == 'U') {
            int ndig = (e == 'u') ? 4 : 8;
            int64_t hstart = r + 2;
            uint32_t cp = 0;
            int ok = 1;
            for (int k = 0; k < ndig; k++) {
                if (hstart + k >= body_len) { ok = 0; break; }
                int d = ndb865_hexval(s[hstart + k]);
                if (d < 0) { ok = 0; break; }
                cp = (cp << 4) | (uint32_t)d;
            }
            if (!ok) {
                ndb865_last_msg_ptr =
                    "invalid Unicode escape";
                return (0 << 8) | 1;
            }
            if ((cp >= 0xD800 && cp <= 0xDFFF) || cp > 0x10FFFF) {
                /* internal-ref: PG 18.1 wijst naar de quote zelf */
                snprintf(ndb865_msg_buf, sizeof(ndb865_msg_buf),
                         "invalid Unicode surrogate pair at or near \"'\"");
                if (cp > 0x10FFFF) {
                    snprintf(ndb865_msg_buf, sizeof(ndb865_msg_buf),
                             "invalid Unicode escape value at or near "
                             "\"\\%c%0*X\"",
                             e, ndig, cp);
                }
                ndb865_last_msg_ptr = ndb865_msg_buf;
                return (0 << 8) | 1;
            }
            ndb865_utf8_emit(ndb865_out, &w, cp);
            r = hstart + ndig;
            continue;
        }
        if (e >= '0' && e <= '7') {
            /* octaal \NNN: max 3 digits */
            uint32_t val = 0;
            int ndig = 0;
            int64_t q = r + 1;
            while (q < body_len && ndig < 3) {
                int d = s[q] - '0';
                if (d < 0 || d > 7) break;
                val = (val << 3) | (uint32_t)d;
                ndig++;
                q++;
            }
            ndb865_out[w++] = (unsigned char)(val & 0xFF);
            r = q;
            continue;
        }
        /* onbekende escape: backslash WEG, char behouden */
        ndb865_out[w++] = e;
        r += 2;
        continue;
    }
    /* UTF-8 validatie over de héle decoded buffer (multibyte via \x of
     * octaal kan ongeldige sequenties bouwen; \u is per-definitie geldig
     * maar hex/octaal-frames kunnen een gebroken lead byte hebben). */
    {
        int64_t badpos = 0;
        if (ndb865_utf8_valid(ndb865_out, w, &badpos) != 0) {
            snprintf(ndb865_msg_buf, sizeof(ndb865_msg_buf),
                     "invalid byte sequence for encoding \"UTF8\": 0x%02x",
                     (unsigned)ndb865_out[badpos]);
            ndb865_last_msg_ptr = ndb865_msg_buf;
            return (0 << 8) | 1;
        }
    }
    ndb865_out[w] = 0;
    return (w << 8) | 0;

too_long:
    ndb865_last_msg_ptr = "escape string literal too long";
    return (0 << 8) | 1;
}

#define NDB860_JUNK (1LL << 60)

/* internal-ref: junk-message buffer. De scanner zet hier bij junk de PG-stijl
 * error-tekst; de parse-caller leest hem ná het -2-signaal via
 * ndb860_last_junk_msg(). Static buffer — direct na consumptie lezen. */
static char ndb860_junk_buf[160];
static int64_t ndb860_junk_valid = 0;

const char* ndb860_last_junk_msg(void) {
    return ndb860_junk_valid ? (const char*)ndb860_junk_buf
                             : "no error";
}

static void ndb860_set_junk(const char* kind, const char* s, int64_t n) {
    int m = (n > 60) ? 60 : (int)n;
    snprintf(ndb860_junk_buf, sizeof(ndb860_junk_buf),
             "%s at or near \"%.*s\"", kind, m, s);
    ndb860_junk_valid = 1;
}

int64_t ndb860_scan_numeric(int64_t text_ptr, int64_t text_len) {
    const char* s = (const char*)(intptr_t)text_ptr;
    if (!s || text_len <= 0) { return 0; }
    ndb860_junk_valid = 0;

    /* volledige alnum+underscore-run vanaf start (PG's junk-token reikt
     * tot het einde van de run; display = run, punten vallen erbuiten —
     * orakel: "1__0" toont "1__0", "1_.5" toont "1_") */
    int64_t run = 0;
    while (run < text_len) {
        char c = s[run];
        if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') ||
            (c >= 'A' && c <= 'Z') || c == '_') { run++; continue; }
        break;
    }

    /* radix-prefix (0x/0o/0b, ook uppercase). PG16 scan.l-vormen:
     * - geen enkele echte digit na prefix (ook niet via separators):
     *   "invalid hexadecimal/octal/binary integer" (0x, 0X, 0x_, 0b_)
     * - wél digits, maar daarna non-radix alnum of trailing '_':
     *   "trailing junk after numeric literal" (0x1G, 0b12, 0o8, 0xF_)
     * - separators overal ná de prefix toegestaan (0x_1=1, 0o0_0=0) */
    if (s[0] == '0' && run > 1) {
        int rd = 0; const char* rname = "";
        if (s[1] == 'x' || s[1] == 'X') { rd = 16; rname = "hexadecimal"; }
        else if (s[1] == 'o' || s[1] == 'O') { rd = 8; rname = "octal"; }
        else if (s[1] == 'b' || s[1] == 'B') { rd = 2; rname = "binary"; }
        if (rd != 0) {
            int64_t j = 2; int last_us = 0;
            while (j < run) {
                char c = s[j];
                /* radix-bewuste digit-check: '8' is géén octale digit,
                 * '2' géén binaire (anders slikt de scanner "0b12"/"0o8"
                 * als geldig en zwijgt parse_radix_int stil). */
                int okd = 0;
                if (c >= '0' && c <= '9') {
                    int dv = c - '0';
                    if (rd == 16 || rd == 10 || dv < rd) okd = 1;
                } else if (rd == 16 && ((c >= 'a' && c <= 'f') ||
                                        (c >= 'A' && c <= 'F'))) okd = 1;
                if (okd) { last_us = 0; j++; continue; }
                if (c == '_') {
                    if (last_us) break;          /* "0x__1": dubbele '_' */
                    last_us = 1; j++; continue;
                }
                break;                            /* non-radix alnum: junk */
            }
            if (j == run && !last_us) {
                /* geldige radix-literal — maar alléén met minstens één
                 * échte digit (0x zonder digits = "invalid hex integer",
                 * orakel 8sep). j==2 && run==2 betekent leeg lichaam. */
                int has_real_digit = 0;
                for (int64_t q = 2; q < j; q++) {
                    char qc = s[q];
                    if ((qc >= '0' && qc <= '9') ||
                        (rd == 16 && ((qc >= 'a' && qc <= 'f') ||
                                      (qc >= 'A' && qc <= 'F')))) {
                        has_real_digit = 1; break;
                    }
                }
                if (has_real_digit) {
                    return (j & 0xFFFFFFFFLL) | ((int64_t)rd << 32);
                }
            }
            /* misvormd. Orakel-onderscheid (8sep): alléén '_'s na de
             * prefix (incl. leeg) = "invalid <radix> integer" (0x, 0x_,
             * 0b_, 0o_); elke andere misvorming (letter 0xG, dubbele '_'
             * 0x__1, bad digit 0b12, trailing '_' 0xF_) = trailing junk. */
            int only_sep = 1;
            for (int64_t q = 2; q < run; q++) {
                if (s[q] != '_') { only_sep = 0; break; }
            }
            if (only_sep) {
                snprintf(ndb860_junk_buf, sizeof(ndb860_junk_buf),
                         "invalid %s integer at or near \"%.*s\"", rname,
                         (int)run, s);
                ndb860_junk_valid = 1;
            } else {
                ndb860_set_junk("trailing junk after numeric literal",
                                s, run);
            }
            return NDB860_JUNK;
        }
    }

    /* decimaal: integer-deel [0-9](_?[0-9])*, daarna optioneel '.' +
     * fractie [0-9](_?[0-9])*. Orakel-pinnen (8sep):
     *   "1." = real 1  |  "1_2.5" = 12.5  |  "3.14_159" = 3.14159
     *   "1__0"/"1_"/"1_.5"/"1._5" = trailing junk (hard error)
     * e/E direct ná digits met digit-lookahead = exponent-vorm → NIET
     * junk: valt door naar de identifier-branch (pre-existing exponent-
     * gedrag, waarde = integer-deel; exponent-pariteit = aparte issue). */
    if (!(s[0] >= '0' && s[0] <= '9')) { return 0; }
    int64_t i = 0; int last_us = 0;
    while (i < run) {
        char c = s[i];
        if (c >= '0' && c <= '9') { last_us = 0; i++; continue; }
        if (c == '_') { if (last_us) break; last_us = 1; i++; continue; }
        break;
    }
    if (last_us) {
        ndb860_set_junk("trailing junk after numeric literal", s, run);
        return NDB860_JUNK;
    }
    int is_real = 0;
    if (i < text_len && s[i] == '.') {
        int64_t k = i + 1;
        int lus = 0; int fdig = 0;
        if (k < text_len && s[k] == '_') {
            /* "1._5": '_' direct na '.' = junk */
            ndb860_set_junk("trailing junk after numeric literal", s, run);
            return NDB860_JUNK;
        }
        while (k < text_len) {
            char c = s[k];
            if (c >= '0' && c <= '9') { fdig = 1; lus = 0; k++; continue; }
            if (c == '_' && fdig) { if (lus) break; lus = 1; k++; continue; }
            break;
        }
        if (lus) {
            ndb860_set_junk("trailing junk after numeric literal", s, run);
            return NDB860_JUNK;
        }
        i = k; is_real = 1;
    }
    /* internal-ref: exponent-gedeelte [eE][+-]?[0-9](_?[0-9])* consumeren als
     * ÉÉN numeriek token (tot hier was exponent = aparte issue). Orakel-
     * pins (PG18.1, 19sep): legaal 1e5 / 1.5E3 / 1e+2 / 1.5e-3 / 1e1_0;
     * junk 1e / 1e+ / 1e_5 / 1ex / 1e5x / 1.5e / 1e10_ / 1e1__0 / 1e5e2
     * — allemaal "trailing junk after numeric literal". Exponent moet
     * met een échte digit starten (na optionele sign); '_' direct ná
     * e/E of vóór een digit = junk; rest ná de digit-run = junk. */
    if (i < text_len && (s[i] == 'e' || s[i] == 'E')) {
        int64_t j = i + 1;
        if (j < text_len && (s[j] == '+' || s[j] == '-')) j++;
        int fdig = 0; int lus = 0;
        while (j < text_len) {
            char c = s[j];
            if (c >= '0' && c <= '9') { fdig = 1; lus = 0; j++; continue; }
            if (c == '_' && fdig) { if (lus) break; lus = 1; j++; continue; }
            break;
        }
        if (!fdig || lus) {
            ndb860_set_junk("trailing junk after numeric literal", s, run);
            return NDB860_JUNK;
        }
        if (j < text_len) {
            char c = s[j];
            int alnum = (c == '_') || (c >= '0' && c <= '9') ||
                        (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
            if (alnum) {
                ndb860_set_junk("trailing junk after numeric literal", s, run);
                return NDB860_JUNK;
            }
        }
        i = j; is_real = 1;
    }
    /* letter-rest ná het getal (exponent hierboven geconsumeerd) = junk.
     * Orakel: "1x"=junk, "1.5x"=junk, "1e"=junk.
     * NB de run stopt bij '.': de check moet tegen text_len, display-
     * lengte loopt door tot het einde van de alnum-staart ("1.5e"). */
    if (i < text_len) {
        char c = s[i];
        int alnum = (c == '_') || (c >= '0' && c <= '9') ||
                    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
        if (alnum) {
            int64_t j2 = i;
            while (j2 < text_len) {
                char d = s[j2];
                if ((d >= '0' && d <= '9') || (d >= 'a' && d <= 'z') ||
                    (d >= 'A' && d <= 'Z') || d == '_') { j2++; continue; }
                break;
            }
            ndb860_set_junk("trailing junk after numeric literal", s, j2);
            return NDB860_JUNK;
        }
    }
    int64_t radix_out = 10;
    if (is_real) { radix_out = 10; }
    return (i & 0xFFFFFFFFLL) | ((int64_t)radix_out << 32) |
           (is_real ? (1LL << 40) : 0LL);
}

/* internal-ref: radix-integer-parse met overflow-detectie. Parses digits in de
 * gegeven radix (prefix 0x/0o/0b zit in de range: eerste 2 tekens worden
 * geskipt wanneer ze een geldige prefix vormen). Retourneert de waarde;
 * bij overflow INT64_MIN als "value too large"-marker (aanroeper kan de
 * PG-error later invullen; internal-ref eist waarde-pariteit binnen i64). */
int64_t ndb860_parse_radix_int(int64_t text_ptr, int64_t text_len, int64_t radix) {
    const char* s = (const char*)(intptr_t)text_ptr;
    if (!s || text_len <= 0) return 0;
    int64_t i = 0;
    if (radix != 10 && s[0] == '0' && text_len > 1) {
        char p1 = s[1];
        if ((radix == 16 && (p1 == 'x' || p1 == 'X')) ||
            (radix == 8  && (p1 == 'o' || p1 == 'O')) ||
            (radix == 2  && (p1 == 'b' || p1 == 'B'))) {
            i = 2;
        }
    }
    int64_t acc = 0;
    int overflow = 0;
    for (; i < text_len; i++) {
        char c = s[i];
        int64_t d = -1;
        if (c >= '0' && c <= '9') d = c - '0';
        else if (c >= 'a' && c <= 'f') d = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') d = c - 'A' + 10;
        if (d < 0 || d >= radix) continue;      /* '_' en stray bytes: skip */
        if (!overflow) {
            if (__builtin_mul_overflow(acc, radix, &acc) ||
                __builtin_add_overflow(acc, d, &acc)) {
                overflow = 1;
            }
        }
    }
    if (overflow) return INT64_MIN;
    return acc;
}

/* internal-ref: TEXT -> INT. Parses leading integer, ignores trailing garbage,
 * returns 0 on no digits (strtol semantics without errno). */
int64_t ndb_parse_int(int64_t s_ptr) {
    const char* s = (const char*)(intptr_t)s_ptr;
    if (!s) return 0;
    while (*s == ' ' || *s == '\t') s++;
    int neg = 0;
    if (*s == '-') { neg = 1; s++; }
    else if (*s == '+') { s++; }
    int64_t v = 0;
    int any = 0;
    while (*s >= '0' && *s <= '9') {
        v = v * 10 + (*s - '0');
        any = 1;
        s++;
    }
    if (!any) return 0;
    if (neg) return -v;
    return v;
}

/* internal-ref: ndb_ast_set_next — set the .next field of an AstNode safely.
 * NC codegen cannot reliably set .next via struct field assignment,
 * so we write to the raw memory offset.
 * .next is at offset 288 in AstNode (296 bytes total). */
void ndb_ast_set_next(int64_t node_ptr, int64_t next_ptr) {
    if (!node_ptr) return;
    int64_t* p = (int64_t*)((char*)(intptr_t)node_ptr + 288);
    *p = next_ptr;
}

/* ============================================================
 * internal-ref: File I/O runtime primitives for NC-native persist/WAL
 * These wrap C stdio.h — the FORMAT logic lives in NC.
 * ============================================================ */

/* File handle table: up to 16 open files (more than enough for NDB) */
#include <stdio.h>
#include <unistd.h>

static FILE* _ndb_file_table[16] = {0};

static int _ndb_file_slot() {
    for (int i = 1; i < 16; i++) {
        if (!_ndb_file_table[i]) return i;
    }
    return -1;
}

/* open(path, mode) where mode: 1="rb", 2="wb", 3="ab", 4="r+b" (read+write) */
int64_t ndb_file_open(int64_t path_ptr, int64_t mode) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    const char* cmode = "rb";
    if (mode == 2) cmode = "wb";
    else if (mode == 3) cmode = "ab";
    else if (mode == 4) cmode = "r+b";  /* internal-ref: read+write for WAL */
    FILE* f = fopen(path, cmode);
    if (!f) return 0;
    int slot = _ndb_file_slot();
    if (slot < 0) { fclose(f); return 0; }
    _ndb_file_table[slot] = f;
    return slot;
}

int64_t ndb_file_close(int64_t handle) {
    if (handle < 1 || handle >= 16) return -1;
    if (!_ndb_file_table[handle]) return -1;
    fclose(_ndb_file_table[handle]);
    _ndb_file_table[handle] = NULL;
    return 0;
}

int64_t ndb_file_write_i64(int64_t handle, int64_t val) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    fwrite(&val, 8, 1, _ndb_file_table[handle]);
    return 0;
}

int64_t ndb_file_read_i64(int64_t handle) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return 0;
    int64_t v = 0;
    if (fread(&v, 8, 1, _ndb_file_table[handle]) != 1) return 0;
    return v;
}

int64_t ndb_file_write_bytes(int64_t handle, int64_t data_ptr, int64_t len) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    if (len > 0 && data_ptr) {
        fwrite((void*)(intptr_t)data_ptr, 1, (size_t)len, _ndb_file_table[handle]);
    }
    return 0;
}

/* ===========================================================================
 * internal-ref: NDB3 binary BLOB-celopslag — C-hotpath helpers.
 * De NC-loop-versie (ndb_persist_hex_to_bytes, ~124 MB/s per-byte decode)
 * hield de write-arm op 90 MB/s; dit is hetzelfde patroon als eerdere
 * hete-pad-C-helpers (internal-ref vectorized, internal-ref batch). Contract:
 *   ndb1288_hex_decode(s_ptr, out_buf, max_out) -> int64 byte-lengte
 *     - s = canonieke "\x<hex>"-cel (NUL-getermineerd), lowercase/upper
 *     - schrijft max_out raw bytes; retourneert werkelijke byte-lengte
 *       (kan > max_out zijn: dan zijn NIET alle bytes geschreven — caller
 *       moet dan nood-alloc doen; persist checkt eerst met blen-berekening)
 *   ndb1288_hex_encode(b_ptr, blen, out_buf) -> int64 geschreven chars
 *     - schrijft "\x" + 2*blen lowercase hex + NUL; out_buf moet
 *       2*blen+3 bytes zijn; retourneert 2*blen (zonder NUL)
 * Beide checken NIET de canon-vorm — de NC-zijde (ndb_persist_is_hexcanon)
 * bewaakt die; hier is snelheid het doel.
 * =========================================================================== */
static const char *_ndb1288_hexdigits = "0123456789abcdef";

static inline int _ndb1288_hexval(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

int64_t ndb1288_hex_decode(const char *s, char *out_buf, int64_t max_out) {
    if (!s || !out_buf) return 0;
    int64_t n = (int64_t)strlen(s);
    if (n < 2) return 0;
    const char *hx = s + 2;              /* strip "\x" */
    int64_t blen = (n - 2) >> 1;
    int64_t written = blen < max_out ? blen : max_out;
    for (int64_t k = 0; k < written; k++) {
        int hi = _ndb1288_hexval((unsigned char)hx[k * 2]);
        int lo = _ndb1288_hexval((unsigned char)hx[k * 2 + 1]);
        out_buf[k] = (char)((hi << 4) | lo);
    }
    return blen;                          /* werkelijke byte-lengte */
}

int64_t ndb1288_hex_encode(const char *b, int64_t blen, char *out_buf) {
    if (!out_buf) return 0;
    out_buf[0] = '\\';
    out_buf[1] = 'x';
    if (b && blen > 0) {
        for (int64_t k = 0; k < blen; k++) {
            unsigned char v = (unsigned char)b[k];
            out_buf[2 + k * 2] = _ndb1288_hexdigits[v >> 4];
            out_buf[2 + k * 2 + 1] = _ndb1288_hexdigits[v & 15];
        }
    }
    out_buf[2 + blen * 2] = 0;
    return blen * 2;
}

/* internal-ref r2: canon-check in C (spiegel van ndb_persist_is_hexcanon in NC).
 * De NC-versie scande de volledige hex-string per byte (537M checks bij
 * 256MB) en hield de write-arm op 171 MB/s. Retour: 1 = canon. */
int ndb1288_is_hexcanon(const char *s) {
    if (!s) return 0;
    if (s[0] != '\\' || s[1] != 'x') return 0;
    int64_t n = (int64_t)strlen(s);
    if (n < 2 || ((n - 2) & 1)) return 0;   /* oneven aantal hex-chars */
    for (int64_t k = 2; k < n; k++) {
        if (_ndb1288_hexval((unsigned char)s[k]) < 0) return 0;
    }
    return 1;
}

/* internal-ref r3: gefuseerde canon-validate + hex-decode in EEN pass.
 * r2b-meting (10 okt): save-path draaide is_hexcanon (0,82s/256MiB) +
 * nc_strlen + hex_decode-elke-eigen-strlen = ~1,6GB scans vóór de 268MiB
 * decode; write-arm 162,5 MB/s. Deze functie: 1x strlen, 1x pass, u16-LUT
 * per byte-paar (micro-bench iMac: 1660 MB/s bron vs 273 keten; +fwrite
 * 998 MB/s). Contract:
 *   retour >= 0: blen, out_buf[0..blen) = raw bytes (canon bewezen)
 *   retour -1 : GEEN canon (prefix/parity/invalide digit); out_buf
 *               kan dan deels beschreven zijn — caller mag hem negeren.
 * Validatie-bit 0x100 (waarde <= 255): acc &= e over alle paren, netmask
 * op bit 8 aan het eind — branchvrij binnen de lus. */
static int16_t _ndb1288_u16tab[65536];
static int _ndb1288_u16tab_ready = 0;
static void _ndb1288_u16tab_init(void) {
    if (_ndb1288_u16tab_ready) return;
    for (int hi = 0; hi < 256; hi++) {
        int hv = _ndb1288_hexval(hi);
        for (int lo = 0; lo < 256; lo++) {
            int lv = _ndb1288_hexval(lo);
            int16_t e = 0;
            if (hv >= 0 && lv >= 0) e = (int16_t)(((hv << 4) | lv) | 0x100);
            _ndb1288_u16tab[(hi << 8) | lo] = e;
        }
    }
    _ndb1288_u16tab_ready = 1;
}
int64_t ndb1288_decode_canon(const char *s, char *out_buf, int64_t max_out) {
    if (!s || !out_buf || s[0] != '\\' || s[1] != 'x') return -1;
    _ndb1288_u16tab_init();
    int64_t n = (int64_t)strlen(s);
    if (n < 4 || ((n - 2) & 1)) return -1;
    int64_t blen = (n - 2) >> 1;
    if (blen > max_out) return -1;
    const unsigned char *hx = (const unsigned char *)s + 2;
    int16_t acc = -1;
    for (int64_t k = 0; k < blen; k++) {
        int16_t e = _ndb1288_u16tab[(hx[k * 2] << 8) | hx[k * 2 + 1]];
        acc &= e;
        out_buf[k] = (char)(e & 0xFF);
    }
    if (!(acc & 0x100)) return -1;
    return blen;
}



int64_t ndb_file_read_bytes(int64_t handle, int64_t buf_ptr, int64_t len) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return 0;
    if (len > 0 && buf_ptr) {
        return (int64_t)fread((void*)(intptr_t)buf_ptr, 1, (size_t)len, _ndb_file_table[handle]);
    }
    return 0;
}

/* internal-ref: read and discard len bytes (stream stays in sync when a
 * persisted tensor text blob is skipped instead of parsed). */
int64_t ndb_file_skip_bytes(int64_t handle, int64_t len) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    char tmp[4096];
    int64_t left = len;
    while (left > 0) {
        size_t chunk = left > 4096 ? 4096 : (size_t)left;
        size_t got = fread(tmp, 1, chunk, _ndb_file_table[handle]);
        if (got == 0) break;
        left -= (int64_t)got;
    }
    return len - left;
}

int64_t ndb_file_sync(int64_t handle) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    fflush(_ndb_file_table[handle]);
    int fd = fileno(_ndb_file_table[handle]);
    if (fd >= 0) fsync(fd);
    return 0;
}

/* internal-ref ronde 5: flush stdio buffer to OS (write syscall) without fsync.
 * WAL NORMAL sync mode: commit survives app crash (data in OS cache),
 * fsync (power-loss durability) happens at checkpoint/close. */
int64_t ndb_file_flush(int64_t handle) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    fflush(_ndb_file_table[handle]);
    return 0;
}

int64_t ndb_file_exists(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return 0;
    FILE* f = fopen(path, "rb");
    if (f) { fclose(f); return 1; }
    return 0;
}

int64_t ndb_file_delete(int64_t path_ptr) {
    const char* path = (const char*)(intptr_t)path_ptr;
    if (!path) return -1;
    return (int64_t)unlink(path);
}

/* internal-ref: atomic rename — checkpoint saves schrijven naar <path>.tmp en
 * renamen daarna atomisch naar <path>. Een kill -9 midden in de save laat
 * dan nooit een half-geschreven .ndb achter (oude versie blijft intact). */
int64_t ndb_file_rename(int64_t old_ptr, int64_t new_ptr) {
    const char* oldp = (const char*)(intptr_t)old_ptr;
    const char* newp = (const char*)(intptr_t)new_ptr;
    if (!oldp || !newp) return -1;
    return (int64_t)rename(oldp, newp);
}

int64_t ndb_file_seek(int64_t handle, int64_t offset) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    fseek(_ndb_file_table[handle], (long)offset, SEEK_SET);
    return 0;
}

/* internal-ref: Seek to end of file. Returns new position (file size). */
int64_t ndb_file_seek_end(int64_t handle) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    fseek(_ndb_file_table[handle], 0, SEEK_END);
    return (int64_t)ftell(_ndb_file_table[handle]);
}

int64_t ndb_file_tell(int64_t handle) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    return (int64_t)ftell(_ndb_file_table[handle]);
}

/* internal-ref: File truncation (for WAL checkpoint) */
int64_t ndb_file_truncate(int64_t handle, int64_t size) {
    if (handle < 1 || handle >= 16 || !_ndb_file_table[handle]) return -1;
    fflush(_ndb_file_table[handle]);
    int fd = fileno(_ndb_file_table[handle]);
    if (fd < 0) return -1;
    return (int64_t)ftruncate(fd, (off_t)size);
}

/* ============================================================
 * internal-ref: Test output primitives (for NC-native test suite)
 * ============================================================ */
#include <stdio.h>

void ndb_test_print_str(const char* s) {
    fputs(s ? s : "(null)", stdout);
}

void ndb_test_print_int(int64_t val) {
    printf("%lld", (long long)val);
}

void ndb_test_print_ln(void) {
    fputc('\n', stdout);
}

/* Returns 0 to indicate test runner should continue */
int64_t ndb_test_assert(int64_t condition, const char* name) {
    if (condition) {
        fputs("  PASS: ", stdout);
    } else {
        fputs("  FAIL: ", stdout);
    }
    fputs(name ? name : "(unnamed)", stdout);
    fputc('\n', stdout);
    return (condition ? 0 : 1);
}

/* ============================================================
 * internal-ref: Index quicksort — O(n log n) sort for CREATE INDEX
 *
 * Index entries are stored as interleaved [key, value] pairs in a flat
 * int64 array: [key0, val0, key1, val1, ...]. This function sorts the
 * entries by key using C qsort, replacing the NC insertion sort that
 * was O(n^2) on large tables.
 * ============================================================ */

/* Comparator: compare pairs by key (first element of each pair) */
static int ndb_idx_cmp(const void* a, const void* b) {
    int64_t ka = *(const int64_t*)a;
    int64_t kb = *(const int64_t*)b;
    if (ka < kb) return -1;
    if (ka > kb) return 1;
    return 0;
}

/* internal-ref b4: memmove-based remove van 1 index-entry (key,row pair) op
 * positie j uit een gesorteerde flat array van ne pairs. O(ne) maar met
 * memmove i.p.v. NC per-element loops. */
void ndb_index_remove_entry_fast(int64_t* entries, int64_t ne, int64_t j) {
    if (j < 0 || j >= ne) return;
    if (j < ne - 1) {
        memmove(entries + j*2, entries + (j+1)*2,
                (size_t)(ne - 1 - j) * 2 * sizeof(int64_t));
    }
}

/* Sort index entries by key. entries = flat array of num_entries pairs. */
void ndb_index_sort_fast(int64_t* entries, int64_t num_entries) {
    if (num_entries <= 1) return;
    /* qsort with element size = 2 * sizeof(int64_t) (key+value pair) */
    qsort(entries, (size_t)num_entries, 2 * sizeof(int64_t), ndb_idx_cmp);
}

/* internal-ref: Binary search for all matches in a sorted index.
 * entries = flat array of [key0, val0, key1, val1, ...] (sorted by key).
 * Finds all entries where key == value, copies their row pointers to out_rows.
 * Returns count of matches found. */
int64_t ndb_index_find_all_c(int64_t entries_ptr, int64_t num_entries,
                              int64_t value, int64_t out_rows_ptr, int64_t max_out) {
    if (num_entries <= 0) return 0;
    int64_t* entries = (int64_t*)(intptr_t)entries_ptr;
    int64_t* out_rows = (int64_t*)(intptr_t)out_rows_ptr;

    /* Binary search for the first entry matching value */
    int64_t lo = 0, hi = num_entries - 1;
    int64_t found = -1;
    while (lo <= hi) {
        int64_t mid = lo + (hi - lo) / 2;
        int64_t mid_key = entries[mid * 2];
        if (mid_key == value) {
            found = mid;
            hi = mid - 1;  /* keep searching left for the first match */
        } else if (mid_key < value) {
            lo = mid + 1;
        } else {
            hi = mid - 1;
        }
    }
    if (found < 0) return 0;

    /* Collect all consecutive entries matching value */
    int64_t count = 0;
    for (int64_t j = found; j < num_entries && count < max_out; j++) {
        if (entries[j * 2] != value) break;
        out_rows[count] = entries[j * 2 + 1];
        count++;
    }
    return count;
}

/* internal-ref: Full index lookup in C — bypass NC struct access bugs at scale.
 * internal-ref NOTE: NC globals are compiled module-static since the build script
 * makes all _g_* globals static. These externs no longer resolve; the live
 * route is ndb_index_find_all_c (entries passed explicitly from NC).
 * Kept as inert stubs so no auto-stub warnings fire. */
int64_t ndb_index_find_all_full_c(int64_t table_ptr, int64_t col_idx,
                                   int64_t value, int64_t out_rows_ptr,
                                   int64_t max_out) {
    (void)table_ptr; (void)col_idx; (void)value;
    (void)out_rows_ptr; (void)max_out;
    return 0;
}

/* internal-ref: String-aware equality for UNIQUE constraint.
 * For TEXT columns (type_id == 2), compares string content via strcmp.
 * For INT/REAL columns, compares int64 values directly.
 * Returns 1 if equal, 0 if different. */
int64_t ndb_str_eq(int64_t a, int64_t b, int64_t is_text) {
    if (is_text) {
        if (a == 0 && b == 0) return 1;
        if (a == 0 || b == 0) return 0;
        const char* sa = (const char*)(intptr_t)a;
        const char* sb = (const char*)(intptr_t)b;
        return strcmp(sa, sb) == 0 ? 1 : 0;
    }
    return a == b ? 1 : 0;
}

/* DEBUG: store a value for inspection from Python */
static int64_t g_debug_val = 0;
void ndb_debug_set(int64_t v) { g_debug_val = v; }
int64_t ndb_debug_get(void) { return g_debug_val; }

/* DEBUG: store 3 values */
static int64_t g_debug3[3] = {0,0,0};
void ndb_debug_set3(int64_t a, int64_t b, int64_t c) { g_debug3[0]=a; g_debug3[1]=b; g_debug3[2]=c; }
int64_t ndb_debug_get3(int64_t idx) { return g_debug3[idx]; }

/* internal-ref: CHECK constraint evaluation (called by ndb_check_constraints_c).
 * op values: EQ=14, NE=15, LT=16, GT=17, LE=18, GE=19.
 * Returns 1 if constraint satisfied, 0 if violated. */
int64_t ndb_check_eval_c(int64_t value, int64_t op, int64_t check_val) {
    switch (op) {
        case 14: return value == check_val ? 1 : 0;
        case 15: return value != check_val ? 1 : 0;
        case 16: return value <  check_val ? 1 : 0;
        case 17: return value >  check_val ? 1 : 0;
        case 18: return value <= check_val ? 1 : 0;
        case 19: return value >= check_val ? 1 : 0;
        default: return 1;
    }
}

/* internal-ref: CHECK + FK validation for INSERT.
 * Returns: 0 = all OK, 1 = CHECK violation, 2 = FK violation, 3 = NOT NULL violation
 * internal-ref: null_mask (internal-ref bitmap, bit i = kolom i is NULL) is LEIDEND —
 * int-waarde 0 is een legale waarde, geen NULL-sentinel meer. De oude
 * `vals[i] == 0`-test wees elke 0 in een NOT NULL/PK-kolom vals af als
 * 23502 (internal-ref-regressie: PK impliceert NOT NULL sinds 3c2728e74). */
int64_t ndb_insert_validate_c(int64_t db_ptr, int64_t table_ptr,
                              int64_t values_ptr, int64_t n_cols,
                              int64_t null_mask) {
    int64_t columns = *(int64_t*)(intptr_t)(table_ptr + 16);
    int64_t* vals = (int64_t*)(intptr_t)values_ptr;
    int64_t col_size = 72;

    for (int64_t i = 0; i < n_cols; i++) {
        int64_t col_base = columns + i * col_size;
        int64_t constr = *(int64_t*)(intptr_t)(col_base + 24);
        int64_t is_null = (null_mask >> i) & 1;   /* internal-ref: bit i = NULL */

        /* NOT NULL constraint (bit 4) — internal-ref: alleen echte NULL (bit) telt */
        if ((constr & 4) && is_null) {
            return 3;  /* NOT NULL violation */
        }

        /* CHECK constraint (bit 32) — SQL: NULL laat CHECK passeren */
        if ((constr & 32) && !is_null) {
            int64_t val = vals[i];
            int64_t op = *(int64_t*)(intptr_t)(col_base + 40);
            int64_t ck_val = *(int64_t*)(intptr_t)(col_base + 48);
            int64_t ok = ndb_check_eval_c(val, op, ck_val);
            if (ok != 1) return 1;
        }

        /* FK constraint (bit 64) — NULL = MATCH SIMPLE: rij toegestaan.
         * internal-ref: fk_val 0 zónder null-bit is een échte waarde: de parent
         * moet 0 bevatten (23503 anders). Parent-NULL-rijen (data 0 +
         * row.null_mask-bit, veld 7 @56) matchen nooit. */
        if ((constr & 64) && !is_null) {
            int64_t fk_val = vals[i];
                int64_t fk_table_name = *(int64_t*)(intptr_t)(col_base + 56);
                int64_t fk_table_len = *(int64_t*)(intptr_t)(col_base + 64);
                int64_t db_tables = *(int64_t*)(intptr_t)db_ptr;
                int64_t db_num_tables = *(int64_t*)(intptr_t)(db_ptr + 8);
                int64_t found = 0;
                int64_t table_size = 72;
                for (int64_t t = 0; t < db_num_tables; t++) {
                    int64_t tbl = db_tables + t * table_size;
                    int64_t tbl_name = *(int64_t*)(intptr_t)tbl;
                    int64_t tbl_name_len = *(int64_t*)(intptr_t)(tbl + 8);
                    if (tbl_name_len == fk_table_len && tbl_name != 0 && fk_table_name != 0) {
                        if (strncmp((char*)(intptr_t)tbl_name, (char*)(intptr_t)fk_table_name, fk_table_len) == 0) {
                            int64_t pk_col = *(int64_t*)(intptr_t)(tbl + 64);
                            if (pk_col >= 0) {
                                int64_t row_int = *(int64_t*)(intptr_t)(tbl + 40);
                                while (row_int != 0) {
                                    int64_t* row = (int64_t*)(intptr_t)row_int;
                                    int64_t pdata = row[1];
                                    if (pdata) {
                                        int64_t pnull = row[7]; /* null_mask veld */
                                        if (!((pnull >> pk_col) & 1) &&
                                            ((int64_t*)(intptr_t)pdata)[pk_col] == fk_val) { found = 1; break; }
                                    }
                                    row_int = row[3];
                                }
                            }
                            break;
                        }
                    }
                }
                if (!found) return 2;
        }
    }
    return 0;
}

/* internal-ref: Combined CHECK + FK validation + insert.
 * Validates constraints, then calls NC ndb_insert_row if all pass.
 * Returns rowid (>0) on success, 0 on constraint violation. */
/* internal-ref: PK/UNIQUE enforcement in het C-insert-pad.
 * Root cause: de C INSERT-fastpath (internal-ref) en de batch-routes
 * (ndb_exec_insert_batch_nulls interpreter-loop + JIT-3 kernel) callen
 * allemaal ndb_insert_with_constraints_c / ndb_insert_row DIRECT — het
 * PK/UNIQUE-enforcement uit de NC-executor (ndb_exec_insert regels ~10276)
 * werd overgeslagen. Tweede INSERT met zelfde PK werd geaccepteerd
 * (count=2, bewezen 4/4 libs iMac+Dell, noo205_repro B1/B2).
 *
 * Fix: vóór de CHECK/FK-validatie dezelfde uniekheids-semantiek als
 * ndb_check_unique_nc draaien — per kolom met PRIMARY_KEY(1)/UNIQUE(2)
 * constraint-bit: scan bestaande rijen (MVCC-visible bij snapshot 0 =
 * niet-tombstoned), compare via ndb_str_eq (TEXT: strcmp, anders ==).
 * Index-route (ndb_index_exists/ndb_index_find, internal-ref O(log n)) eerst;
 * alleen voor de PK-kolom, conform de NC-executor.
 * Return: 0 = OK, 4 = PK/UNIQUE violation (nieuwe code naast 1/2/3). */
int64_t ndb_pk_unique_violated_c(int64_t table_ptr, int64_t values_ptr,
                                 int64_t null_mask) {
    if (!table_ptr || !values_ptr) return 0;

    extern int64_t ndb_table_num_cols(int64_t table);
    extern int64_t ndb_table_pk_column(int64_t table);
    extern int64_t ndb_index_exists_nc(int64_t table_ptr, int64_t col_idx);
    extern int64_t ndb_index_find_nc(int64_t table_ptr, int64_t col_idx,
                                     int64_t value);
    extern int64_t ndb_mvcc_is_visible(int64_t row, int64_t snapshot_id);
    extern int64_t ndb_str_eq(int64_t a, int64_t b, int64_t is_text);

    int64_t n_cols = ndb_table_num_cols(table_ptr);
    if (n_cols <= 0) return 0;

    int64_t columns = *(int64_t*)(intptr_t)(table_ptr + 16);
    if (!columns) return 0;

    /* internal-ref: veilige waarde-compare voor één cel: TEXT-kolommen kunnen
     * raw int-literals bevatten (fastpath-coerce, géén geldige pointer) —
     * alleen strcmp als BEIDE kanten heap-pointer-achtig zijn (> 4096),
     * anders int-vergelijking. Voorkomt strcmp((char*)100, ...) crash. */
    #define NDB_VAL_EQ(new_val, existing, is_text)                        \
        ((is_text)                                                        \
            ? ((new_val) > 4096 && (existing) > 4096                      \
                ? ndb_str_eq((new_val), (existing), 1)                    \
                : (new_val) == (existing))                                \
            : (new_val) == (existing))

    /* internal-ref: PK-kolom eerst via B-tree index (O(log n)) — alleen als er
     * een index bestaat en er géén OR REPLACE/IGNORE-mode is (deze helper
     * draait alléén op het pure-insert-pad, mode is hier altijd 0).
     * internal-ref: géén early-return meer — met de PK-auto-index (internal-ref)
     * bestaat de index altijd, en het oude pad sloeg daardoor de
     * UNIQUE-kolommen stilletjes over. Nu: PK via index, UNIQUE via scan.
     * internal-ref: TEXT-PK mag NIET via de index — index keys zijn row-owned
     * strdup-pointers; de te-checken waarde is een verse temp-pointer.
     * Raw pointer-compare (ndb_index_find_nc) matcht toevallig bij
     * adres-hergebruik -> vals "PK violated" -> stille reject. De
     * NC-executor heeft dezelfde gate (executor 10386-10395). */
    int64_t pk_col = ndb_table_pk_column(table_ptr);
    int64_t pk_is_text = 0;
    if (pk_col >= 0) {
        int64_t pk_type = *(int64_t*)(intptr_t)(columns + pk_col * 72 + 16);
        if (pk_type == 2) pk_is_text = 1;   /* SQL_TYPE_TEXT */
    }
    if (pk_col >= 0 && !pk_is_text) {
        if (ndb_index_exists_nc(table_ptr, pk_col)) {
            /* internal-ref: NULL in de nieuwe PK-kolom (null-bit) botst nooit —
             * géén index-lookup; de NOT NULL-validatie direct daarna geeft
             * de juiste 23502 i.p.v. een vals 'duplicate key'. */
            if (!((null_mask >> pk_col) & 1)) {
                int64_t pk_val = *(int64_t*)(intptr_t)(values_ptr + pk_col * 8);
                if (ndb_index_find_nc(table_ptr, pk_col, pk_val) != 0) return 1;
            }
            /* PK-kolom is gedekt door de index; scan de UNIQUE-kolommen
             * (skip pk_col) hieronder. TEXT-PK kan hier niet voorkomen:
             * die komt niet door de fastpath (string-literal → parser-pad)
             * en de NC-executor forceert daar de full scan. */
            for (int64_t i = 0; i < n_cols; i++) {
                if (i == pk_col) continue;
                int64_t col_base = columns + i * 72;
                int64_t constr = *(int64_t*)(intptr_t)(col_base + 24);
                if (!(constr & 3)) continue;    /* PK=1 | UNIQUE=2 */
                /* internal-ref: NULL in de nieuwe waarde botst nooit (SQL-semantiek) */
                if ((null_mask >> i) & 1) continue;
                int64_t col_type = *(int64_t*)(intptr_t)(col_base + 16);
                int64_t is_text = (col_type == 2) ? 1 : 0;
                int64_t new_val = *(int64_t*)(intptr_t)(values_ptr + i * 8);
                int64_t row = *(int64_t*)(intptr_t)(table_ptr + 40);
                while (row) {
                    if (ndb_mvcc_is_visible(row, 0)) {
                        int64_t rnc = *(int64_t*)(intptr_t)(row + 16);
                        if (i < rnc) {
                            int64_t rdata = *(int64_t*)(intptr_t)(row + 8);
                            if (rdata) {
                                /* internal-ref: bestaande cel NULL (row-bit) is
                                 * nooit gelijk aan een niet-NULL waarde */
                                if (!((*(int64_t*)(intptr_t)(row + 56) >> i) & 1)) {
                                    int64_t existing = *(int64_t*)(intptr_t)(rdata + i * 8);
                                    if (NDB_VAL_EQ(new_val, existing, is_text)) return 1;
                                }
                            }
                        }
                    }
                    row = *(int64_t*)(intptr_t)(row + 24);  /* next */
                }
            }
            return 0;
        }
    }

    /* Geen PK-index — full scan over alle PK/UNIQUE-kolommen
     * (gelijk aan ndb_check_unique_nc, MVCC snapshot 0 = autocommit). */
    for (int64_t i = 0; i < n_cols; i++) {
        int64_t col_base = columns + i * 72;
        int64_t constr = *(int64_t*)(intptr_t)(col_base + 24);
        if (!(constr & 3)) continue;            /* PRIMARY_KEY=1 | UNIQUE=2 */
        /* internal-ref: NULL in de nieuwe waarde botst nooit (SQL-semantiek) */
        if ((null_mask >> i) & 1) continue;
        int64_t col_type = *(int64_t*)(intptr_t)(col_base + 16);
        int64_t is_text = (col_type == 2) ? 1 : 0;
        int64_t new_val = *(int64_t*)(intptr_t)(values_ptr + i * 8);
        int64_t row = *(int64_t*)(intptr_t)(table_ptr + 40);  /* first_row */
        while (row) {
            if (ndb_mvcc_is_visible(row, 0)) {
                int64_t rnc = *(int64_t*)(intptr_t)(row + 16); /* num_cols */
                if (i < rnc) {
                    int64_t rdata = *(int64_t*)(intptr_t)(row + 8);
                    if (rdata) {
                        /* internal-ref: bestaande cel NULL (row-bit) is nooit gelijk */
                        if (!((*(int64_t*)(intptr_t)(row + 56) >> i) & 1)) {
                            int64_t existing = *(int64_t*)(intptr_t)(rdata + i * 8);
                            if (NDB_VAL_EQ(new_val, existing, is_text)) return 1;
                        }
                    }
                }
            }
            row = *(int64_t*)(intptr_t)(row + 24);
        }
    }
    return 0;
}

/* internal-ref: multi-kolom UNIQUE/PK-groep (table-level UNIQUE (a,b) / PK (a,b)).
 * Registry: de NC-executor deelt zijn g_ndb612_groups-arena via
 * ndb612_groups_c_set (lazy, na eerste alloc). Slotlayout (40 ints):
 * [0]=table_ptr, [2]=ncols, [3]=nulls_not_distinct, [4..4+2*16]=kolomnamen
 * (ptr,len), [36]=actief. */
static int64_t* g_no612_groups_c = 0;

void ndb612_groups_c_set(int64_t* arr) { g_no612_groups_c = arr; }

extern int64_t ndb_mvcc_is_visible(int64_t row, int64_t snapshot_id);

static int64_t no612_name_eq_c(const char* a, const char* b, int64_t n) {
    for (int64_t i = 0; i < n; i++) {
        char ca = a[i], cb = b[i];
        if (ca >= 'A' && ca <= 'Z') ca += 32;
        if (cb >= 'A' && cb <= 'Z') cb += 32;
        if (ca != cb) return 0;
    }
    return 1;
}

static int64_t no612_find_slot_c(int64_t table_ptr) {
    if (!g_no612_groups_c || !table_ptr) return -1;
    for (int64_t s = 0; s < 256; s++) {
        int64_t* base = g_no612_groups_c + s * 40;
        if (base[36] == 1 && base[0] == table_ptr) return s;
    }
    return -1;
}

/* Return 1 = groepsdup, 0 = ok/geen groep. null_mask_new = internal-ref bitmap
 * van de RIJ die geinsert wordt (bit gezet = kolom NULL). */
static int64_t no612_group_violated_c(int64_t table_ptr, int64_t values_ptr,
                                      int64_t null_mask_new) {
    int64_t slot = no612_find_slot_c(table_ptr);
    if (slot < 0) return 0;
    int64_t* base = g_no612_groups_c + slot * 40;
    int64_t ncols = base[2];
    if (ncols <= 0 || ncols > 16) return 0;
    int64_t nnd = base[3];
    int64_t columns = *(int64_t*)(intptr_t)(table_ptr + 16);
    if (!columns) return 0;

    /* kolom-indexen + text-vlaggen resolven (case-insensitive naam) */
    int64_t cidx[16], ctxt[16];
    for (int64_t ci = 0; ci < ncols; ci++) {
        const char* nm = (const char*)(intptr_t)base[4 + ci * 2];
        int64_t nm_len = base[5 + ci * 2];
        int64_t found = -1;
        if (nm && nm_len > 0) {
            for (int64_t i = 0; i < 64; i++) {
                int64_t name_p = *(int64_t*)(intptr_t)(columns + i * 72 + 0);
                int64_t name_l = *(int64_t*)(intptr_t)(columns + i * 72 + 8);
                if (name_l == nm_len && name_p > 4096) {
                    if (no612_name_eq_c((const char*)(intptr_t)name_p, nm, nm_len)) { found = i; break; }
                }
            }
        }
        if (found < 0) return 0;  /* kolom niet geresolved -> groep negeren */
        cidx[ci] = found;
        int64_t col_type = *(int64_t*)(intptr_t)(columns + found * 72 + 16);
        ctxt[ci] = (col_type == 2) ? 1 : 0;
        /* nieuwe rij NULL in een groepskolom + NULLS DISTINCT -> nooit dup */
        if (!nnd && (null_mask_new >> found) & 1) return 0;
    }

    int64_t row = *(int64_t*)(intptr_t)(table_ptr + 40);  /* first_row */
    while (row) {
        if (ndb_mvcc_is_visible(row, 0)) {
            int64_t rnc = *(int64_t*)(intptr_t)(row + 16);
            int64_t rdata = *(int64_t*)(intptr_t)(row + 8);
            if (rdata) {
                int64_t rmask = *(int64_t*)(intptr_t)(row + 56);  /* flat idx 7 */
                int64_t match = 1;
                int64_t rnulls = 0;
                for (int64_t ci = 0; ci < ncols; ci++) {
                    int64_t i2 = cidx[ci];
                    if (i2 >= rnc) { match = 0; break; }
                    if ((rmask >> i2) & 1) { rnulls = 1; if (!nnd) break; }
                    int64_t ev = *(int64_t*)(intptr_t)(rdata + i2 * 8);
                    int64_t nv = *(int64_t*)(intptr_t)(values_ptr + i2 * 8);
                    if (NDB_VAL_EQ(nv, ev, ctxt[ci]) == 0) { match = 0; break; }
                }
                if (match) {
                    if (nnd) return 1;
                    /* SQL default: bestaande rij met NULL in de sleutel is
                     * nooit een duplicate (NULLS DISTINCT) */
                    if (!rnulls) return 1;
                }
            }
        }
        row = *(int64_t*)(intptr_t)(row + 24);  /* next */
    }
    return 0;
}

int64_t ndb_insert_with_constraints_c(int64_t db_ptr, int64_t table_ptr,
                                       int64_t values_ptr, int64_t n_cols,
                                       int64_t null_mask) {
    /* internal-ref: PK/UNIQUE eerst — daarvoor viel de dup-PK door alle
     * constraint-lagen heen (CHECK/FK wel, uniekheid niet).
     * internal-ref: null_mask gaat mee — 0-waarden zijn legaal, NULL-bits
     * bepalen uitzonderingen (dup-check + NOT NULL/CHECK/FK). */
    if (ndb_pk_unique_violated_c(table_ptr, values_ptr, null_mask)) return 0;
    /* internal-ref: multi-kolom groep (combined key) — na per-kolom checks */
    if (no612_group_violated_c(table_ptr, values_ptr, null_mask)) return 0;

    /* First: validate CHECK + FK constraints */
    int64_t val_result = ndb_insert_validate_c(db_ptr, table_ptr, values_ptr,
                                               n_cols, null_mask);
    /* internal-ref: violation-kind AS negative code i.p.v. stille 0 —
     * 1=CHECK, 2=FK, 3=NOT NULL (ndb_insert_validate_c codes).
     * Callers: NC-executor pad checkte rowid<=0 en zweeg; batch-pad
     * checkte rid<=0 -> error (blijft werken). INSERT-fastpath caller
     * (hieronder) geeft de waarde door; de NC guard is fp_rowid>0,
     * negatief = fallback naar parser-pad die de juiste error geeft. */
    if (val_result != 0) return -val_result;  /* constraint violation */

    /* All constraints pass — call NC ndb_insert_row to do the actual insert */
    extern int64_t ndb_insert_row(int64_t table, int64_t values, int64_t num_values, int64_t null_mask);
    int64_t rowid = ndb_insert_row(table_ptr, values_ptr, n_cols, null_mask);
    return rowid;
}

/* internal-ref: strdup TEXT values at insert time.
 * Called from NC ndb_insert_row for each column.
 * Checks if the column is TEXT type; if so, strdup's the string
 * so it survives after the caller (Python/executor) frees the source buffer.
 * For non-TEXT columns or NULL, returns val unchanged. */
/* internal-ref: Forward decl for vector parsing (defined in noodledb_vector.c) */
extern int64_t ndb_vec_parse_literal(const char *text, int64_t text_len);
/* internal-ref: Forward decl for tensor parsing (defined in noodledb_tensor.c) */
extern int64_t ndb_tensor_parse_literal(const char *text, int64_t text_len);


/* internal-ref fuzz-fix: plafond voor strlen-achtige reads in text-coercie.
 * Beschermt tegen niet-NUL-geëindigde kandidaat-pointers; echte literals
 * zijn altijd korter. */
#define NDB_TEXT_COERCE_MAX (16 << 20)

/* internal-ref Linux-fix: laagste plausibele heap-pointer per platform.
 * macOS x86_64: malloc-regio's >= 0x600000000000 (105 TB).
 * Linux x86_64 PIE: brk/mmap-regio's vanaf ~0x10000000000 (1 TB); typisch
 * 0x55xx/0x7fxx — ONDER de macOS-drempel. De oude macOS-only drempel
 * classificeerde Linux string-pointers als int -> TEXT werd de decimale
 * pointerwaarde (100% repro op Dell; iMac goed). */
#if defined(__linux__)
#  define NDB_PTR_FLOOR 0x10000000000LL
#else
#  define NDB_PTR_FLOOR 0x600000000000LL
#endif

/* -- internal-ref: TEXT-cell lifecycle -------------------------------------
 * Root cause (bewezen internal-ref, Dell ASAN A/B, 23aug): per TEXT-value
 * worden tot 3 heap-kopieën gemaakt (eval-temporary uit exec_eval_expr,
 * coerce-dup uit ndb_coerce_text_val, stored copy uit ndb_strdup_if_text)
 * en geen enkele werd ooit bevrijd — delete_row/drop_table/table_free/
 * MVCC-GC bevrijdden alleen row.data+row. Ownership-model voortaan:
 * DE RIJ BEZIT de TEXT-cel; tijdelijke kopieën worden door de aanmaker
 * bevrijd zodra de rij zijn eigen kopie heeft gemaakt.
 * ndb_free_text_cells geeft alleen cellen vrij waarvan de kolom
 * SQL_TYPE_TEXT (2) is én die er als heap-pointer uitzien — veilig
 * tegen INT64_MIN/MAX-valsgelijke pointercijfers. */
int ndb_ptr_is_heapish(int64_t v) {
    return v >= NDB_PTR_FLOOR && v < 0x7FFFFFFFFFFFLL ? 1 : 0;
}

/* Bevrijdt TEXT-cellen van één rij vóór het vrijgeven van row.data.
 * cols_ptr = table.columns (SqlColumn[72]), n = table.num_columns,
 * data_ptr = row.data (int64[n]). null_mask-bits worden genegeerd:
 * NULL-cellen zijn data[i]==0 en komen niet door de pointer-check. */
void ndb_free_text_cells(int64_t cols_ptr, int64_t n, int64_t data_ptr) {
    if (!cols_ptr || !data_ptr || n <= 0) return;
    for (int64_t i = 0; i < n; i++) {
        int64_t col_type = *(int64_t*)(intptr_t)(cols_ptr + i * 72 + 16);
        if (col_type != 2) continue;               /* alleen TEXT */
        int64_t v = *(int64_t*)(intptr_t)(data_ptr + i * 8);
        if (v && ndb_ptr_is_heapish(v)) {
            ndb7_free((int64_t)(intptr_t)v);
        }
    }
}

/* internal-ref: MVCC create_version deep-copies TEXT-cellen zodat oude en
 * nieuwe versie geen gedeelde pointers meer hebben (double-free risico
 * weg). Aangeroepen vóór de SET-toepassingen op de nieuwe versie; als
 * de SET meteen daarna een kolom overschrijft bevrijdt de caller de
 * oude cel (ndb_replace_text_cell). */
void ndb_deep_copy_text_cells(int64_t cols_ptr, int64_t n, int64_t data_ptr) {
    if (!cols_ptr || !data_ptr || n <= 0) return;
    for (int64_t i = 0; i < n; i++) {
        int64_t col_type = *(int64_t*)(intptr_t)(cols_ptr + i * 72 + 16);
        if (col_type != 2) continue;
        int64_t v = *(int64_t*)(intptr_t)(data_ptr + i * 8);
        if (v && ndb_ptr_is_heapish(v)) {
            const char* s = (const char*)(intptr_t)v;
            int64_t slen = (int64_t)strnlen(s, NDB_TEXT_COERCE_MAX);
            if (slen < NDB_TEXT_COERCE_MAX) {
                char* dup = NULL; { int64_t _w = slen + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
                if (dup) {
                    memcpy(dup, s, (size_t)slen);
                    dup[slen] = '\0';
                    *(int64_t*)(intptr_t)(data_ptr + i * 8) =
                        (int64_t)(intptr_t)dup;
                }
            }
        }
    }
}

/* internal-ref: overschrijf één cel in-place; bevrijdt de oude TEXT-cel
 * (indien heap-pointer) vóór de nieuwe waarde wordt geschreven. */
void ndb_replace_text_cell(int64_t cols_ptr, int64_t col_idx,
                           int64_t data_ptr, int64_t new_val) {
    if (!cols_ptr || !data_ptr || col_idx < 0) return;
    int64_t col_type = *(int64_t*)(intptr_t)(cols_ptr + col_idx * 72 + 16);
    if (col_type != 2) {
        *(int64_t*)(intptr_t)(data_ptr + col_idx * 8) = new_val;
        return;
    }
    int64_t old = *(int64_t*)(intptr_t)(data_ptr + col_idx * 8);
    if (old && ndb_ptr_is_heapish(old) && old != new_val) {
        ndb7_free((int64_t)(intptr_t)old);
    }
    *(int64_t*)(intptr_t)(data_ptr + col_idx * 8) = new_val;
}

/* internal-ref: bevrijd tijdelijke TEXT/VECTOR/TENSOR-evaluatiekopieën uit
 * een values-array. Slaat pointers over die identiek zijn aan de
 * kolom-default (eigendom van de kolom-definitie) of aan de eigen
 * strdup-kopie van de rij. row_data_ptr=0 → rij bestaat (nog) niet
 * (error-pad).
 * internal-ref r2: ook heap-pointers in NIET-TEXT-kolommen bevrijden wanneer
 * de rij ze niet overnam — de fuzzer insert TEXT-literals in INT/REAL
 * -kolommen; coerce laat de pointer dan as-is staan en niets anders
 * bevrijdt hem (bewezen lek-klasse in de 25K-fuzz run). */
void ndb_free_value_temps(int64_t cols_ptr, int64_t n, int64_t values_ptr,
                          int64_t row_data_ptr) {
    if (!cols_ptr || !values_ptr || n <= 0) return;
    for (int64_t i = 0; i < n; i++) {
        int64_t col_addr = cols_ptr + i * 72;
        int64_t col_type = *(int64_t*)(intptr_t)(col_addr + 16);
        if (col_type != 2 && col_type != 7 && col_type != 8) {
            /* niet-TEXT: alleen bevrijden als heap-pointer en NIET in de rij */
            int64_t v = *(int64_t*)(intptr_t)(values_ptr + i * 8);
            if (!v || !ndb_ptr_is_heapish(v)) continue;
            if (row_data_ptr) {
                int64_t owned = *(int64_t*)(intptr_t)(row_data_ptr + i * 8);
                if (owned == v) continue;
            }
            ndb7_free((int64_t)(intptr_t)v);
            continue;
        }
        int64_t v = *(int64_t*)(intptr_t)(values_ptr + i * 8);
        if (!v || !ndb_ptr_is_heapish(v)) continue;
        /* kolom-default (offset 32) is eigendom van de SqlColumn — nooit vrijgeven */
        int64_t deflt = *(int64_t*)(intptr_t)(col_addr + 32);
        if (v == deflt) continue;
        if (row_data_ptr) {
            int64_t owned = *(int64_t*)(intptr_t)(row_data_ptr + i * 8);
            if (owned == v) continue;   /* rij deelt de cel — niet vrijgeven */
        }
        ndb7_free((int64_t)(intptr_t)v);
    }
}

/* internal-ref: bevrijd tijdelijke waarden van één SET-assignment
 * (UPDATE ... SET col = <expr>). Kandidaten: pre-coerce eval-waarde en
 * post-coerce waarde. Wordt NOOIT bevrijd wanneer de waarde:
 *  - niet heapish is, of 0;
 *  - gelijk is aan stored_val (de rij-eigen kopie die nu in de cel ligt);
 *  - gelijk is aan de kolom-default (eigendom van de kolom-definitie);
 *  - gelijk is aan keep_val (de celwaarde vóór de replace — bij TEXT
 *    al bevrijd door ndb_replace_text_cell);
 *  - voorkomt in scan_data (SET b = a deelt de pointer met de broncel;
 *    scan_data = bronrij-data: oude versie bij MVCC, zelfde rij in-place). */
void ndb_free_set_temps(int64_t cols_ptr, int64_t col_idx,
                        int64_t scan_data, int64_t n,
                        int64_t eval_val, int64_t coerced_val,
                        int64_t stored_val, int64_t keep_val) {
    if (!cols_ptr || col_idx < 0) return;
    int64_t deflt = *(int64_t*)(intptr_t)(cols_ptr + col_idx * 72 + 32);
    int64_t vals[2];
    vals[0] = eval_val; vals[1] = coerced_val;
    for (int k = 0; k < 2; k++) {
        int64_t v = vals[k];
        if (!v || !ndb_ptr_is_heapish(v)) continue;
        if (v == stored_val || v == deflt || v == keep_val) continue;
        int shared = 0;
        if (scan_data && n > 0) {
            for (int64_t i = 0; i < n; i++) {
                if (*(int64_t*)(intptr_t)(scan_data + i * 8) == v) {
                    shared = 1; break;
                }
            }
        }
        if (shared) continue;
        ndb7_free((int64_t)(intptr_t)v);
    }
}

/* internal-ref: bevrijd één evaluatie-temporary tenzij hij gedeeld/gelimiteerd
 * is (0, niet-heapish, gelijk aan kept-a of kept-b). */
void ndb_maybe_free(int64_t v, int64_t kept_a, int64_t kept_b) {
    if (!v || !ndb_ptr_is_heapish(v)) return;
    if (v == kept_a || v == kept_b) return;
    ndb7_free((int64_t)(intptr_t)v);
}

/* -- internal-ref: type-aware free-gate ------------------------------------
 * Root cause (bewezen fuzz seed 232130, iMac rc=134 + Dell rc=139):
 * `INSERT INTO t1 VALUES (..., 125853083859600)` — INT-literal in
 * TEXT-kolom. ndb_coerce_text_val maakt correct een strdup, maar daarna
 * bevrijdde ndb_maybe_free(ev, cv, 0) de RAUWE INT 125853083859600
 * (= 0x7276745B7A90, exact rdi in het malloc-abort) omdat die waarde
 * binnen de heapish-range [NDB_PTR_FLOOR, 0x7FFFFFFFFFFF) valt. De
 * pointer-heuristiek kan mid-range INT-literals (~1.05e14–1.4e14) niet
 * van heap-pointers onderscheiden — de EXECUTOR weet het wel: eval van
 * een INT(201)-/REAL(202)-/NULL(204)-literal levert een raw getal, nooit
 * een heap-dup. Alleen STRING(203)/CAST(217)/BINARY(205)/FUNC/PARAM
 * expressies kunnen owned dups opleveren. Dezelfde gate als de internal-ref
 * WHERE-pad guards, nu in de free-functies zelf. */
static int ndb_kind_is_raw_number(int64_t kind) {
    return kind == 201 || kind == 202 || kind == 204;
}

/* internal-ref: ndb_maybe_free met AST-node-type gate — bevrijdt alléén
 * temps uit potentially-owning expressies; raw literal-getallen en
 * NULL worden nooit meer als pointer vrijgegeven.
 * internal-ref: PARAM (212) is eveneens nooit eigendom van de engine —
 * exec_eval_expr geeft de caller-param as-is terug (params zijn van
 * de aanroeper: Python-semantiek). Bevrijden = invalid free op
 * caller-eigendom (abort trap 6 bij malloc+24 builder-strings,
 * bewezen probe1216.c 29sep). */
void ndb_maybe_free_expr(int64_t v, int64_t kind, int64_t kept_a, int64_t kept_b) {
    if (ndb_kind_is_raw_number(kind)) return;
    if (kind == 212) return;               /* AST_EXPR_PARAM: caller-eigendom */
    ndb_maybe_free(v, kept_a, kept_b);
}

/* internal-ref: ndb_free_value_temps met per-slot kinds-array. kinds[i] wordt
 * in de NC eval-loop gezet: 0 = onbekend/heuristic (defaults, params),
 * 201/202/204 = raw literal (skip free), anders = owning expressie.
 * Semantiek per slot (waarde = post-coerce cv):
 *  - cv != ev (fresh coerce-dup)            -> kinds[i] = 0 (freeable)
 *  - cv == ev (as-is literal, kind 201/202) -> kinds[i] = kind (skip)
 *  - cv == ev STRING/CAST/BINARY            -> kinds[i] = soort (free via
 *    oude heuristic: deflt-/owned-checks blijven ongewijzigd actief).
 * internal-ref: kinds[i] = 212 (AST_EXPR_PARAM) = CALLER-eigendom —
 * exec_eval_expr geeft de param-waarde as-is terug; de engine dup't
 * hem niet. internal-ref's doc-regel "0 = onbekend (params)" klopte alleen
 * zolang callers strdupden (brug-workaround 8f7cbc8e8). Params zijn
 * per Python-semantiek van de aanroeper: nooit bevrijden (abort trap 6
 * op malloc+24 builder-strings, stil lek op malloc-START strdup's —
 * beide bewezen internal-ref own.c mode 1-4 + probe1216.c 29sep). */
void ndb_free_value_temps2(int64_t cols_ptr, int64_t n, int64_t values_ptr,
                           int64_t row_data_ptr, int64_t kinds_ptr) {
    if (!cols_ptr || !values_ptr || n <= 0) return;
    for (int64_t i = 0; i < n; i++) {
        int64_t kind = kinds_ptr ? *(int64_t*)(intptr_t)(kinds_ptr + i * 8) : 0;
        if (ndb_kind_is_raw_number(kind)) continue;
        if (kind == 212) continue;         /* AST_EXPR_PARAM: caller-eigendom */
        int64_t col_addr = cols_ptr + i * 72;
        int64_t col_type = *(int64_t*)(intptr_t)(col_addr + 16);
        if (col_type != 2 && col_type != 7 && col_type != 8) {
            /* niet-TEXT: alleen bevrijden als heap-pointer en NIET in de rij */
            int64_t v = *(int64_t*)(intptr_t)(values_ptr + i * 8);
            if (!v || !ndb_ptr_is_heapish(v)) continue;
            if (row_data_ptr) {
                int64_t owned = *(int64_t*)(intptr_t)(row_data_ptr + i * 8);
                if (owned == v) continue;
            }
            ndb7_free((int64_t)(intptr_t)v);
            continue;
        }
        int64_t v = *(int64_t*)(intptr_t)(values_ptr + i * 8);
        if (!v || !ndb_ptr_is_heapish(v)) continue;
        /* kolom-default (offset 32) is eigendom van de SqlColumn — nooit vrijgeven */
        int64_t deflt = *(int64_t*)(intptr_t)(col_addr + 32);
        if (v == deflt) continue;
        if (row_data_ptr) {
            int64_t owned = *(int64_t*)(intptr_t)(row_data_ptr + i * 8);
            if (owned == v) continue;   /* rij deelt de cel — niet vrijgeven */
        }
        ndb7_free((int64_t)(intptr_t)v);
    }
}

/* internal-ref: ndb_free_set_temps met node-type gate. Alleen de PRE-coerce
 * eval-waarde (kandidaat 0) kan een raw literal-getal zijn — de
 * post-coerce waarde (kandidaat 1) is bij TEXT altijd een fresh strdup
 * (of identiek aan stored/deflt, afgevangen door de bestaande checks)
 * en bij numerieke kolommen identiek aan eval (dan valt kandidaat 1
 * óók binnen het literal-bereik, maar alleen wanneer kandidaat 0 al
 * geskipt werd — coerced==eval bij INT-literal/INT-kolom betekent dat
 * eval zelf al een literal was; de stored/keep/scan-checks vangen de
 * rest af). UPDATE SET col = 125853083859600 is hiermee crash-vrij.
 * internal-ref: node_type PARAM (212) = caller-eigendom. Kandidaat 0 (eval)
 * is de param zelf; kandidaat 1 (coerced) is bij as-is doorlaten
 * (TEXT-param in TEXT-kolom) IDENTIEK aan de param — de gate moet dus
 * voor BEIDE kandidaten gelden, anders bevrijdt kandidaat 1 alsnog de
 * caller-pointer. Bij coerce-dup (TEXT-param in INT-kolom) is kandidaat
 * 1 wél engine-eigendom en blijft freeable; kandidaat 0 (de param zelf)
 * wordt dan door deze gate geskipt. */
void ndb_free_set_temps2(int64_t cols_ptr, int64_t col_idx,
                         int64_t scan_data, int64_t n,
                         int64_t eval_val, int64_t coerced_val,
                         int64_t stored_val, int64_t keep_val,
                         int64_t node_type) {
    if (!cols_ptr || col_idx < 0) return;
    int64_t deflt = *(int64_t*)(intptr_t)(cols_ptr + col_idx * 72 + 32);
    int is_param = (node_type == 212);
    int64_t vals[2];
    vals[0] = eval_val; vals[1] = coerced_val;
    for (int k = 0; k < 2; k++) {
        int64_t v = vals[k];
        if (k == 0 && ndb_kind_is_raw_number(node_type)) continue;
        if (is_param && v == eval_val) continue;  /* param zelf: van de caller */
        if (!v || !ndb_ptr_is_heapish(v)) continue;
        if (v == stored_val || v == deflt || v == keep_val) continue;
        int shared = 0;
        if (scan_data && n > 0) {
            for (int64_t i = 0; i < n; i++) {
                if (*(int64_t*)(intptr_t)(scan_data + i * 8) == v) {
                    shared = 1; break;
                }
            }
        }
        if (shared) continue;
        ndb7_free((int64_t)(intptr_t)v);
    }
}

/* internal-ref: CDC-events mogen geen verwijzingen naar rij-TEXT-cellen
 * bewaren — de rij kan (na de internal-ref free-paden) vóór poll worden
 * bevrijd; het event houdt dan dangling pointers (ASAN use-after-free,
 * bewezen door test_cdc_text_snapshot in ndb_test_runner). Daarom
 * kopieert emit per kolom: heapish → diepe strdup-kopie; anders value.
 * poll() verplaatst het eigendom naar het handle; ev_free bevrijdt
 * tekstcellen via ndb_free_text_cells (col-type info is daar niet —
 * vandaar de heapish-check ook in ev_free). */
/* internal-ref: bevrijd heapish TEXT-cellen in een CDC-event cols-array
 * (diepe kopie van emit) en laat ints staan. Gebruikt door
 * cdc_free_event_at en ndb_cdc_ev_free. */
void ndb_free_heap_cells_deep(int64_t cols, int64_t n) {
    if (!cols || n <= 0) return;
    for (int64_t i = 0; i < n; i++) {
        int64_t v = *(int64_t*)(intptr_t)(cols + i * 8);
        if (v && ndb_ptr_is_heapish(v)) ndb7_free((int64_t)(intptr_t)v);
    }
}

int64_t ndb_cdc_copy_cols_deep(int64_t cols, int64_t num_cols) {
    if (!cols || num_cols <= 0) return 0;
    int64_t* out = (int64_t*)malloc((size_t)(num_cols * 8));
    if (!out) return 0;
    for (int64_t i = 0; i < num_cols; i++) {
        int64_t v = *(int64_t*)(intptr_t)(cols + i * 8);
        if (v && ndb_ptr_is_heapish(v)) {
            int64_t slen = (int64_t)strnlen((const char*)(intptr_t)v, NDB_TEXT_COERCE_MAX);
            char* dup = NULL; { int64_t _w = slen + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
            if (dup) { memcpy(dup, (const void*)(intptr_t)v, (size_t)slen); dup[slen] = 0; }
            out[i] = dup ? (int64_t)(intptr_t)dup : v;
        } else {
            out[i] = v;
        }
    }
    return (int64_t)(intptr_t)out;
}

/* internal-ref: exacte value-coercie voor TEXT-kolommen, aangeroepen vanuit de
 * NC executor mét het AST-node-type van de expressie. Oplossing voor de
 * fundamentele ambiguiteit int64-vs-pointer: de executor WEET of de literal
 * STRING (203), REAL (202), INT (201) of NULL (204) was.
 * val_kind: 201=INT, 202=REAL(bits), 203=STRING(ptr), 204=NULL, 0=onbekend
 * (0 = oude heuristic als fallback, o.a. voor params uit C-batches). */
/* internal-ref forward decls (registry staat onderaan het bestand). */
int64_t ndb842_col_enum(int64_t columns_ptr, int64_t col_idx);
int64_t ndb842_index_of(int64_t e, const char* label, int64_t label_len);
#define NDB842_MAX_ENUMS 32
#define NDB842_MAX_LABELS 32
static char*   g842_labels[NDB842_MAX_ENUMS][NDB842_MAX_LABELS];
static int64_t g842_lablen[NDB842_MAX_ENUMS][NDB842_MAX_LABELS];
static int64_t g842_insert_err = 0;
static int64_t g842_insert_err_e = -1;
static int64_t g842_insert_err_val = 0;
/* NOO870R5: forward-decl — money_parse is static en staat ~9000 regels
 * lager; zonder decl gaf de r4-call-site een implicit-decl-warning en
 * uiteindelijk undefined-symbol bij het linken (ndb_strdup_if_text). */
static int64_t ndb669_money_parse(const char* s, int64_t n);

/* NOO870R5B: forward-decls — money_parse (static) en num_to_money staan
 * ~9000 regels lager; zonder decl gaf de r4-call-site implicit-decl-
 * warnings en uiteindelijk undefined-symbols bij het linken. */
static int64_t ndb669_money_parse(const char* s, int64_t n);
int64_t ndb669_num_to_money(int64_t f64bits);

/* ===========================================================================
 * internal-ref: msync-gebaseerde adresseerbaarheidscheck voor de val_kind==0
 * text-coercie (vervangt access(ptr,0) uit internal-ref). access() resolvet de
 * tekst-bytes als RELATIEF PAD tegen de process-CWD: op een FUSE-mount
 * (NTFS Noodleschijf op Dell) kost dat 43,2us/probe i.p.v. 2,3us op ext4 —
 * INSERT@10K flippte daardoor 10x afhankelijk van cwd (internal-ref bewijs:
 * 11.005 access()-calls bij 11.000 INSERTs). msync raakt het bestandssysteem
 * NIET (puur page-table check, cwd-onafhankelijk).
 * LET OP: bewust géén printable-filter (anders dan ndb850_ptr_readable,
 * dat voor de interval-brug een c<32||c>126-filter heeft): TEXT-coercie
 * moet UTF-8 (>126) en embedded newlines (<32)accepteren — een printable-
 * filter zou die stilletjes naar int-formattering draaien = data-corruptie.
 * Werkt op Linux (brk-heap ook onder 4GB, internal-ref/850 bewijs) en macOS.
 * =========================================================================== */
static int ndb1117_ptr_mapped(int64_t p) {
    if (p <= 4096 || p >= 0x7FFFFFFFFFFFLL) return 0;
    if (msync((void *)(intptr_t)(p & ~4095LL), 1, MS_ASYNC) != 0) return 0;
    return 1;
}

/* ===========================================================================
 * internal-ref: param-text-vlaggen (schema-gedreven param-typing).
 * Root cause stil-defect (3e instantie internal-ref/1216-familie, internal-ref m5):
 *   exec_is_string_operand deed de PARAM-classificatie met
 *   ndb_ptr_is_heapish (adres-range-heuristiek). Python/ctypes-callers
 *   leggen TEXT-params neer als (a) pymalloc-objecten <512 B — vallen onder
 *   NDB_PTR_FLOOR — en (b) kleine mallocs op brk-heap (internal-ref: 0x1853bf0).
 *   Beide werden als int gelezen -> vergelijking nooit gelijk -> STIL 0 rijen.
 * Fix-laag 1 (structureel, internal-ref-les: typing uit AST-structuur, niet uit
 *   pointer-bits): vóór executie loopt ndb1228_scan_param_text de statement-
 *   AST en markeert param-indices waarvan de vergelijkings-peer statisch
 *   TEXT is (kolom uit schema, STRING-literal, TEXT-functies/casts) — zelfde
 *   betrouwbaarheid als PG's param-type-inferentie uit query-context.
 * Fix-laag 2 (fallback voor peers zonder statisch type, bijv. ? = ?):
 *   ndb1228_ptr_textlike = msync-mapbaarheidsprobe (internal-ref-instrument,
 *   bewezen in internal-ref) + NUL-scan. Een echte C-string heeft bijna altijd
 *   een NUL binnen 64 KB; een kale int64 (epoch-secs, counts) is niet
 *   page-gemaptd. msync raakt het FS niet (pure page-table check).
 * Vlaggen zijn GEEN gate voor int-params: laag 1 zet alleen vlaggen BIJ
 *   text-peer (een int naast een INT-kolom krijgt geen vlag en blijft
 *   exact op het oude int-pad).
 * =========================================================================== */
#define NDB1228_MAX_PARAMS 64
static int64_t g_noo1228_param_text[NDB1228_MAX_PARAMS];
static int64_t g_noo1228_param_text_n = 0;

/* Laag-2 fallback: lijkt deze waarde op een leesbare tekst-buffer?
 * Volgorde: msync-mapbaar (page-table, cwd/FS-onafhankelijk) en dan een
 * NUL zoeken binnen het eerste page-bereik. Retourneert 1 = text-achtig. */
int ndb1228_ptr_textlike(int64_t v) {
    if (v <= 4096) return 0;
    if (v >= 0x7FFFFFFFFFFFLL) return 0;
    if (!ndb1117_ptr_mapped(v)) return 0;
    /* Eerste pagina scannen op NUL (strings zijn vrijwel altijd <4 KB;
     * langere strings worden door laag 1 (peer-typing) afgehandeld). */
    const char *s = (const char *)(intptr_t)v;
    int64_t page_left = 4096 - (v % 4096);
    for (int64_t i = 0; i < page_left; i++) {
        if (s[i] == 0) return 1;
    }
    return 0;
}

/* Vlag raadplegen (NC-zijde): 1 = param-index is text-ge-typed. */
int ndb1228_param_is_text(int64_t idx) {
    if (idx < 0 || idx >= g_noo1228_param_text_n) return 0;
    return (int)g_noo1228_param_text[idx];
}

/* ===========================================================================
 * internal-ref Fix B: content-hash index keys voor TEXT-kolommen.
 * Root cause TEXT-eq verlies (internal-ref/internal-ref): index keys zijn de raw
 * int64-slotwaarde — voor TEXT een strdup-pointer (internal-ref). Zoeken op
 * inhoud matcht dus NOOIT (lookup-ptr != cel-ptr), sortering is
 * pointer-adres-willekeur: CREATE INDEX hielp 0 ms bij TEXT-eq.
 * Oplossing: keys voor TEXT/BLOB-kolommen = FNV-1a hash over de string-
 * bytes (page-safe wandeling). Lookup waarde wordt gehasht via hetzelfde
 * pad; de find-helpers verifiëren kandidaten in de hash-run BYTE-EXACT
 * tegen de originele lookup-pointer — hash-collisies lekken dus nooit
 * een verkeerde rij (enige effect: extra vergelijkingen in de run).
 * SqlColumn layout: type_id op columns + i*72 + 16 (zelfde conventie als
 * ndb_free_text_cells hierboven).
 * =========================================================================== */

/* Kolom-type lezen (int64-slot) uit SqlTable/SqlColumn raw layout. */
static int64_t ndb1228_col_type(int64_t table_ptr, int64_t col_idx) {
    if (!table_ptr || col_idx < 0) return -1;
    int64_t cols = *(int64_t *)((char *)(intptr_t)table_ptr + 16);
    if (!cols) return -1;
    return *(int64_t *)((char *)(intptr_t)(cols + col_idx * 72) + 16);
}

/* FNV-1a over NUL-getermineerde bytes, page-safe (msync per pagina,
 * internal-ref-wandeling): stopt bij NUL, ongemapte pagina of plafond.
 * Resultaat > 0 (<<1, sign-bit eraf) zodat 0 = NULL-cel blijft vrij. */
int64_t ndb1228_text_key(const char *s, int64_t max_scan) {
    uint64_t h = 1469598103934665603ULL;
    int64_t done = 0;
    while (done < max_scan) {
        int64_t page_left = 4096 - ((int64_t)(intptr_t)s + done) % 4096;
        int64_t chunk = max_scan - done;
        if (chunk > page_left) chunk = page_left;
        if (msync((void *)(intptr_t)(((int64_t)(intptr_t)s + done) & ~4095LL),
                  1, MS_ASYNC) != 0)
            break;  /* ongemapte pagina: hash over wat we hebben */
        for (int64_t i = 0; i < chunk; i++) {
            unsigned char c = (unsigned char)s[done + i];
            if (c == 0) { done += i; goto out; }
            h ^= (uint64_t)c;
            h *= 1099511628211ULL;
        }
        done += chunk;
    }
out:
    h ^= (uint64_t)done;  /* lengte in de mix: "ab\0.." vs "a\0.." verschillen */
    int64_t k = (int64_t)(h >> 1);
    if (k == 0) k = 1;    /* 0 reserveren voor NULL-cel */
    return k;
}

/* Canonical index-key voor (table, col, celwaarde): TEXT/BLOB -> hash,
 * rest -> raw. NULL-cel (0) blijft 0.
 * internal-ref-les: retourtype MOET int64_t zijn — een int-return kapt de
 * hash af in RAX-onderteugen en NC leest de volledige 64-bit register
 * (lookup-hash vs opgeslagen key matchen dan nooit). */
int64_t ndb1228_key_for(int64_t table_ptr, int64_t col_idx, int64_t raw) {
    int64_t t = ndb1228_col_type(table_ptr, col_idx);
    if (t != 2 && t != 4) return raw;  /* int-kolommen: raw (zelfde waarde als oude gedrag) */
    if (raw == 0) return 0;
    return ndb1228_text_key((const char *)(intptr_t)raw, 65536);
}

/* FNV-1a over exact `len` bytes (page-safe per 4K-chunk). Voor lookup-
 * waarden waarvan de lengte bekend is (SQL-literal: string_val_len uit
 * de AST) — de arena-copy is niet gegarandeerd NUL-terminated.
 * Zelfde mix-suffix als ndb1228_text_key zodat beide pads dezelfde
 * key-ruimte delen. */
int64_t ndb1228_text_key_len(const char *s, int64_t len) {
    /* internal-ref perf: bekende lengte + arena-bron = geen msync-geguard
     * nodig (zelfde redenering als ndb1228_verify_cell). */
    if (!s || len < 0) return 1;
    if (len > 65536) len = 65536;
    uint64_t h = 1469598103934665603ULL;
    for (int64_t i = 0; i < len; i++) {
        h ^= (uint64_t)(unsigned char)s[i];
        h *= 1099511628211ULL;
    }
    h ^= (uint64_t)len;
    int64_t k = (int64_t)(h >> 1);
    if (k == 0) k = 1;
    return k;
}

/* Byte-exakte vergelijking van twee NUL-getermineerde strings
 * (page-safe wandeling; retourneert 1 bij gelijk). */
int ndb1228_text_eq(const char *a, const char *b) {
    if (!a || !b) return 0;
    int64_t done = 0;
    while (done < 65536) {
        int64_t page_left_a = 4096 - ((int64_t)(intptr_t)a + done) % 4096;
        int64_t page_left_b = 4096 - ((int64_t)(intptr_t)b + done) % 4096;
        int64_t chunk = 65536 - done;
        if (chunk > page_left_a) chunk = page_left_a;
        if (chunk > page_left_b) chunk = page_left_b;
        if (msync((void *)(intptr_t)(((int64_t)(intptr_t)a + done) & ~4095LL), 1, MS_ASYNC) != 0)
            return 0;
        if (msync((void *)(intptr_t)(((int64_t)(intptr_t)b + done) & ~4095LL), 1, MS_ASYNC) != 0)
            return 0;
        for (int64_t i = 0; i < chunk; i++) {
            if (a[done + i] != b[done + i]) return 0;
            if (a[done + i] == 0) return 1;
        }
        done += chunk;
    }
    return 1;  /* beide 64KB identiek zonder NUL: gelijk tot plafond */
}

/* Verify: cel (NUL-terminated strdup) vs lookup met BEKENDE lengte.
 * orig_len >= 0 → exact-len vergelijking (arena-lookup kan langer
 * doorlopen); orig_len < 0 → NUL-terminated wandeling (param-buffer). */
static int ndb1228_verify_cell(int64_t cell, int64_t orig_ptr, int64_t orig_len) {
    const char *c = (const char *)(intptr_t)cell;
    const char *o = (const char *)(intptr_t)orig_ptr;
    if (!c || !o) return 0;
    if (orig_len >= 0) {
        /* internal-ref perf: cel = engine-owned strdup, lookup = arena-copy —
         * beide gegarandeerd geldig; GEEN msync-syscalls hier (28k kandidaten
         * x msync kostte 80ms op de 100k-bench, c1 werd 82ms i.p.v. <30). */
        if (orig_len > 65536) orig_len = 65536;
        for (int64_t i = 0; i < orig_len; i++) {
            if (c[i] != o[i]) return 0;
        }
        /* cel moet exact orig_len lang zijn (strdup-cel is NUL-terminated) */
        if (orig_len < 65536 && c[orig_len] != 0) return 0;
        return 1;
    }
    return ndb1228_text_eq(c, o);
}

/* Index-find-all met hash-run + byte-exacte verify: binary-search op
 * hash-key, dan binnen de key-run cel-bytes vergelijken met orig_ptr.
 * entries = flat [key,row]-paren (2 int64 per entry), gesorteerd op key.
 * SqlRow layout: rowid(0), data(8), num_cols(16) — data[col] = cel. */
int64_t ndb1228_index_find_all_text(int64_t entries, int64_t ne, int64_t hash_key,
                                    int64_t col_idx, int64_t orig_ptr, int64_t orig_len,
                                    int64_t *out_rows, int64_t max_out) {
    if (!entries || ne <= 0 || max_out <= 0 || !orig_ptr) return 0;
    int64_t *arr = (int64_t *)(intptr_t)entries;
    /* eerste entry met key >= hash_key */
    int64_t lo = 0, hi = ne;
    while (lo < hi) {
        int64_t mid = (lo + hi) / 2;
        if (arr[mid * 2] < hash_key) lo = mid + 1; else hi = mid;
    }
    int64_t n = 0;
    int64_t j = lo;
    while (j < ne && n < max_out) {
        if (arr[j * 2] != hash_key) break;
        int64_t row = arr[j * 2 + 1];
        if (row) {
            int64_t ncols = *(int64_t *)((char *)(intptr_t)row + 16);
            if (ncols < 0) ncols = -ncols;  /* tombstone */
            if (col_idx < ncols) {
                int64_t datap = *(int64_t *)((char *)(intptr_t)row + 8);
                int64_t cell = *(int64_t *)((char *)(intptr_t)datap + col_idx * 8);
                if (cell && ndb1228_verify_cell(cell, orig_ptr, orig_len)) {
                    out_rows[n++] = row;
                }
            }
        }
        j++;
    }
    return n;
}

/* Vlag zetten (NC-scan-zijde). */
void ndb1228_set_param_text(int64_t idx) {
    if (idx < 0 || idx >= NDB1228_MAX_PARAMS) return;
    if (idx >= g_noo1228_param_text_n) g_noo1228_param_text_n = idx + 1;
    g_noo1228_param_text[idx] = 1;
}

/* Alle vlaggen resetten (aan begin van elke statement-executie). */
void ndb1228_param_flags_reset(void) {
    for (int i = 0; i < NDB1228_MAX_PARAMS; i++) g_noo1228_param_text[i] = 0;
    g_noo1228_param_text_n = 0;
}

/* internal-ref Fix C1: exacte byte-lengte van een lookup-waarde EENMALIG
 * page-safe bepalen (msync per 4K-pagina, stopt bij NUL of plafond).
 * Terugkeerwaarde: lengte wanneer de buffer NUL-terminated leesbaar is;
 * -1 wanneer de eerste pagina al ongemapped is (caller valt dan terug
 * op het oude lv_len=-1-pad). Doel: PARAM-lookups (role = ?) krijgen
 * hiermee de exacte lengte, zodat ndb1228_text_key_len + verify_cell
 * op de msync-VRIJE exact-len paden draaien (1 wandeling per query
 * i.p.v. 2 msync per kandidaat — sample-bewijs 30sep: 96k msync =
 * vrijvol de hele 43ms collect-kost op 47.864 kandidaten). */
int64_t ndb1228_lookup_len(const char *s, int64_t max_scan) {
    if (!s) return -1;
    if (max_scan > 65536) max_scan = 65536;
    int64_t done = 0;
    while (done < max_scan) {
        int64_t page_left = 4096 - ((int64_t)(intptr_t)s + done) % 4096;
        int64_t chunk = max_scan - done;
        if (chunk > page_left) chunk = page_left;
        if (msync((void *)(intptr_t)(((int64_t)(intptr_t)s + done) & ~4095LL),
                  1, MS_ASYNC) != 0)
            return -1;  /* ongemapte pagina: geen betrouwbare lengte */
        for (int64_t i = 0; i < chunk; i++) {
            if (s[done + i] == 0) return done + i;
        }
        done += chunk;
    }
    return max_scan;  /* plafond zonder NUL: cap-lengte (zelfde plafond als text_key) */
}

/* internal-ref: page-veilige strnlen voor het val_kind==0-pad. De oude
 * access()-semantiek wees "leesbaar" af zodra de strnlen-wandeling een
 * ongemappte pagina raakte; met alléén een first-page-msync zou een
 * NUL-loze string die doorloopt tot een ongemappte pagina alsnog SEGV'en.
 * Deze variant wandelt per pagina: msync vóór élke pagina-lees; stopt
 * zodra een pagina ongemapped is (retourneert plafond = "geen tekst",
 * zelfde val-uitkomst als het oude pad). */
static int64_t ndb1117_pgsafe_strnlen(const char *s, int64_t max_len) {
    int64_t done = 0;
    while (done < max_len) {
        int64_t page_left = 4096 - ((int64_t)(intptr_t)s + done) % 4096;
        int64_t chunk = max_len - done;
        if (chunk > page_left) chunk = page_left;
        if (msync((void *)(intptr_t)(((int64_t)(intptr_t)s + done) & ~4095LL),
                  1, MS_ASYNC) != 0)
            return max_len;  /* ongemappte pagina: "geen tekst" (plafond) */
        for (int64_t i = 0; i < chunk; i++) {
            if (s[done + i] == 0) return done + i;
        }
        done += chunk;
    }
    return max_len;
}

int64_t ndb_coerce_text_val(int64_t table_ptr, int64_t col_idx,
                            int64_t val, int64_t val_kind) {
    if (val == 0) return 0;  /* NULL */

    int64_t columns_ptr = *(int64_t*)(intptr_t)(table_ptr + 16);
    int64_t col_addr = columns_ptr + col_idx * 72;
    int64_t col_type = *(int64_t*)(intptr_t)(col_addr + 16);
    /* internal-ref: enum-kolom (colmap-hit; opslag is TEXT maar semantiek is
     * enum). Input moet een geldig label zijn — anders PG 22P02 (stil-
     * accepteren van 'angry' was het sweep-defect e04). case-insensitive
     * registry-match; retourneer de CANONIEKE labeltekst (decl-vorm). */
    int64_t e842 = ndb842_col_enum(columns_ptr, col_idx);
    if (e842 >= 0) {
        if (val_kind == 203 || val_kind == 204 || val_kind == 0) {
            const char* s = (const char*)(intptr_t)val;
            int64_t slen = (int64_t)strnlen(s, NDB_TEXT_COERCE_MAX);
            int64_t ix = ndb842_index_of(e842, s, slen);
            if (ix < 0) {
                g842_insert_err = 1;
                g842_insert_err_e = e842;
                g842_insert_err_val = val;
                return val;  /* waarde gaat niet opgeslagen worden */
            }
            /* canoniek label (case-normalisatie naar declaratie-vorm) */
            return (int64_t)(intptr_t)g842_labels[e842][ix];
        }
        return val;
    }
    /* NOO870R4: money-kolom (33) — waarde wordt int64-cents; geen enkele
     * tak hieronder kent 33, dus de tekst-POINTER bleef als "cents"
     * opgeslagen (heap-adres ~ $1.27e12). PG-input-coercie:
     * '12.50' -> 1250 (money_in), 12 -> 1200 (int4->money),
     * 12.5 -> 1250 (float/numeric->money). */
    if (col_type == 33) {
        if (val_kind == 203) {  /* STRING-literal: money_in-parse */
            const char* s = (const char*)(intptr_t)val;
            int64_t slen = (int64_t)strnlen(s, NDB_TEXT_COERCE_MAX);
            int64_t cents = ndb669_money_parse(s, slen);
            if (cents == -1) return 0;  /* ongeldige tekst -> 0-cents */
            return cents;
        }
        if (val_kind == 201) {  /* INT-literal: dollars -> cents */
            return val * 100;
        }
        if (val_kind == 202 || val_kind == 205) {  /* REAL/BINARY f64-bits */
            return ndb669_num_to_money(val);
        }
        return val;  /* al cents (money-expr, CAST-money) */
    }
    /* internal-ref: INT2(10)/INT8(11) zijn intern int64 — normaliseren naar
     * INTEGER(1) zodat alle int-coerciepaden hieronder onaangeroerd
     * blijven (breedte is alleen wire-presentatie). */
    if (col_type == 10 || col_type == 11) col_type = 1;
    /* internal-ref: FLOAT4(13) is intern f64-bits — normaliseren naar REAL(3);
     * alleen de wire-OID (700 i.p.v. 701) wijkt af. */
    if (col_type == 13) col_type = 3;
    /* internal-ref: NUMERIC(12) is intern f64-bits (f64-slot, presentatie 1700)
     * — normaliseren naar REAL(3) voor de coercie hieronder (int-literal
     * -> bits, tekst -> parse). */
    if (col_type == 12) col_type = 3;
    if (col_type != 2) {
        /* internal-ref r3: STRING-literal in INT/REAL-kolom: PARSE de tekst
         * naar het getal. Vóór r3 bleef de pointer as-is in de cel liggen
         * (ASAN-bewezen lek-klasse in de 25K-fuzz + update-repro mode 11:
         * 3×9B per statement) en werd nergens bevrijd omdat geen enkele
         * free-path niet-TEXT-cellen aanraakt. De eval-string zélf wordt
         * hier NIET bevrijd — dat doen de bestaande cleanup-paden
         * (ndb_maybe_free bij INSERT, ndb_free_set_temps bij UPDATE);
         * hier ndb7_free((int64_t)(intptr_t))en zou een double-free geven.
         * PG-semantiek: '77' -> 77, '4.5' -> 4 (INT) of 4.5-bits (REAL).
         * Onnumerieke tekst -> 0 (fuzzer-vriendelijk; PG geeft error). */
        if (val_kind == 203 && (col_type == 1 || col_type == 3)) {
            /* internal-ref: STRING-kind naar numerieke kolom retourneert ALTIJD een
             * getal — NOOIT de pointer. Oude pad: lege string (slen==0) of
             * tekst >= plafond viel door naar de internal-ref-coercie die de
             * POINTER as-is retourneerde; de INT-cel hield dan een malloc-adres
             * vast dat geen enkel free-pad bevrijdt (bewezen: fuzz-statement
             * 11024, UPDATE SET c3='' — 2x1B lek per UPDATE-zonder-WHERE). */
            const char* s = (const char*)(intptr_t)val;
            int64_t slen = (int64_t)strnlen(s, NDB_TEXT_COERCE_MAX);
            if (col_type == 1) {
                long long parsed = 0;
                if (slen > 0 && slen < NDB_TEXT_COERCE_MAX
                    && sscanf(s, "%lld", &parsed) == 1) {
                    return (int64_t)parsed;
                }
                return 0;  /* lege/onnumerieke/te lange tekst -> 0 */
            }
            double pd = 0.0;
            if (slen > 0 && slen < NDB_TEXT_COERCE_MAX
                && sscanf(s, "%lf", &pd) == 1) {
                int64_t bits;
                memcpy(&bits, &pd, sizeof bits);
                return bits;
            }
            return 0;
        }
        /* internal-ref: numerieke coercie naar het kolomtype (stille corruptie
         * bij INSERT): int-literal (201) in REAL-kolom (3) moet als
         * IEEE754-bits worden opgeslagen, niet als raw int64 (raw -1 wordt
         * dan NaN bij teruglezen). REAL-literal (202) in INT-kolom (1)
         * trunceren zoals PostgreSQL (assignment cast). */
        if (col_type == 3 && val_kind == 201) {
            double d = (double)(long long)val;
            int64_t bits;
            memcpy(&bits, &d, sizeof bits);
            return bits;
        }
        if (col_type == 1 && val_kind == 202) {
            double d;
            memcpy(&d, &val, sizeof d);
            return (int64_t)(long long)d;  /* truncatie richting nul (PG) */
        }
        /* internal-ref: BINARY-expressie (bv. 0-2.7) levert f64-bits met
         * val_kind=BINARY. Heuristiek voor INT-kolom: als de bits een
         * geldige "normale" double zijn (exp!=0, niet NaN/Inf) én de
         * bijbehorende int64-interpretatie onwaarschijnlijk groot is,
         * trunceren als double. Echte ints via BINARY (2+3) zijn klein
         * (< 2^52) — die vallen niet in de double-rechts-truncatie. */
        if (col_type == 1 && val_kind == 205) {
            double d;
            memcpy(&d, &val, sizeof d);
            if (!isnan(d) && !isinf(d) && d > -9.0e15 && d < 9.0e15) {
                int64_t as_int_direct = val;
                if (as_int_direct > 9007199254740992LL ||
                    as_int_direct < -9007199254740992LL) {
                    return (int64_t)(long long)d;
                }
            }
            return val;
        }
        return val;
    }

    if (val_kind == 203) {
        /* echte string pointer — strdup. internal-ref fuzz-fix: bounded read.
         * De evaluator kan voor '"9b"-9' (binary minus op string) een
         * pointer-minus-int opleveren; blinde strlen() las toen out-of-
         * bounds. strnlen met een plafond stopt op de eerste NUL. */
        const char* s = (const char*)(intptr_t)val;
        int64_t slen = (int64_t)strnlen(s, NDB_TEXT_COERCE_MAX);
        if (slen >= NDB_TEXT_COERCE_MAX) {
            /* geen NUL binnen plafond: geen tekst, val als int behandelen */
            char tmp[32];
            snprintf(tmp, sizeof tmp, "%lld", (long long)val);
            char* dup = NULL; { int64_t _w = (int64_t)strlen(tmp) + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
            if (dup) { strcpy(dup, tmp); return (int64_t)(intptr_t)dup; }
            return val;
        }
        char* dup = NULL; { int64_t _w = slen + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
        if (dup) { memcpy(dup, s, (size_t)slen); dup[slen] = '\0';
                   return (int64_t)(intptr_t)dup; }
        return val;
    }
    if (val_kind == 204) return 0;
    if (val_kind == 201) {
        /* int64 -> tekst */
        char tmp[32];
        snprintf(tmp, sizeof tmp, "%lld", (long long)val);
        char* dup = NULL; { int64_t _w = (int64_t)strlen(tmp) + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
        if (dup) { strcpy(dup, tmp); return (int64_t)(intptr_t)dup; }
        return val;
    }
    if (val_kind == 202) {
        /* IEEE754 bits -> tekst */
        double d;
        memcpy(&d, &val, sizeof d);
        char tmp[40];
        snprintf(tmp, sizeof tmp, "%g", d);
        char* dup = NULL; { int64_t _w = (int64_t)strlen(tmp) + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
        if (dup) { strcpy(dup, tmp); return (int64_t)(intptr_t)dup; }
        return val;
    }
    /* val_kind==0 (onbekend, bv. executemany params): crash-veilige
     * heuristic. macOS x86_64 malloc-regio's liggen >= 0x600000000000
     * (105 TB) en < 2^48 (exp-veld = 0). Echte doubles hebben exp in
     * [1,0x7FE]. Grote int-params (>= 2^52) krijgen %g-tekst (lossy,
     * gedocumenteerd) — nooit een crash. */
    {
        int64_t exp_bits = (val >> 52) & 0x7FF;
        if (exp_bits == 0x7FF) {
            /* NaN/Inf-patroon incl. INT64_MAX/MIN — nooit een geldig
             * pointer (non-canonical) — int-format */
            char tmp[32];
            snprintf(tmp, sizeof tmp, "%lld", (long long)val);
            char* dup = NULL; { int64_t _w = (int64_t)strlen(tmp) + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
            if (dup) { strcpy(dup, tmp); return (int64_t)(intptr_t)dup; }
            return val;
        }
        if (exp_bits != 0) {
            /* geldige double-bits of grote int — %g (crash-veilig) */
            double d;
            memcpy(&d, &val, sizeof d);
            char tmp[40];
            if (isnan(d) || isinf(d))
                snprintf(tmp, sizeof tmp, "%lld", (long long)val);
            else
                snprintf(tmp, sizeof tmp, "%g", d);
            char* dup = NULL; { int64_t _w = (int64_t)strlen(tmp) + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
            if (dup) { strcpy(dup, tmp); return (int64_t)(intptr_t)dup; }
            return val;
        }
        /* exp == 0: pointer (< 2^48) of int < 2^52.
         * internal-ref/Linux-fix: NDB_PTR_FLOOR is een platform-heuristic;
         * non-PIE processen (Dell: python dlopen .so) hebben brk-heap
         * rond 0x2000_0000 (~550MB) — ONDER de Linux-drempel 1TB, zodat
         * strdup'd string-pointers als int werden geformatteerd en TEXT
         * de decimale pointerwaarde werd (100% repro, verse memory-DB).
         * De enige betrouwbare discriminator is access(): EFAULT =
         * kernel zegt "onleesbaar adres". PTR_FLOOR vervalt als
         * classificatie-drempel; alleen <4096 (null page) slaan we de
         * probe over. Ints die toevallig een leesbaar adres vormen zijn
         * >2^30 — net zo zeldzaam als in het oude floor-model. */
        if (ndb1117_ptr_mapped(val)) {
            const char* s = (const char*)(intptr_t)val;
            /* internal-ref: page-veilige bounded read (vervangt blinde strnlen;
             * zelfde internal-ref-bescherming, maar stopt op ongemappte pagina's
             * i.p.v. er doorheen te lezen). */
            int64_t slen = ndb1117_pgsafe_strnlen(s, NDB_TEXT_COERCE_MAX);
            if (slen >= NDB_TEXT_COERCE_MAX) {
                char tmp[32];
                snprintf(tmp, sizeof tmp, "%lld", (long long)val);
                char* dup2 = (char*)malloc(strlen(tmp) + 1);
                if (dup2) { strcpy(dup2, tmp); return (int64_t)(intptr_t)dup2; }
                return val;
            }
            char* dup = NULL; { int64_t _w = slen + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
            if (dup) { memcpy(dup, s, (size_t)slen); dup[slen] = '\0';
                       return (int64_t)(intptr_t)dup; }
            return val;
        }
        /* geen geldig adres (msync ENOMEM, internal-ref) — int-format */
        {
            char tmp[32];
            snprintf(tmp, sizeof tmp, "%lld", (long long)val);
            char* dup = NULL; { int64_t _w = (int64_t)strlen(tmp) + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : (char*)malloc((size_t)_w); if (!dup) dup = (char*)malloc((size_t)_w); }
            if (dup) { strcpy(dup, tmp); return (int64_t)(intptr_t)dup; }
            return val;
        }
    }
}

int64_t ndb_strdup_if_text(int64_t table_ptr, int64_t col_idx, int64_t val) {
    if (val == 0) return 0;  /* NULL */

    /* SqlTable.columns at offset 16, SqlColumn is 72 bytes, type_id at offset 16 */
    int64_t columns_ptr = *(int64_t*)(intptr_t)(table_ptr + 16);
    int64_t col_addr = columns_ptr + col_idx * 72;
    int64_t col_type = *(int64_t*)(intptr_t)(col_addr + 16);

    /* internal-ref: VECTOR type (type_id=7) — parse '[0.1,0.2,...]' into vector ptr */
    if (col_type == 7) {
        if (val < 4096) return 0;  /* not a pointer — invalid for VECTOR */
        const char* s = (const char*)(intptr_t)val;
        int64_t slen = (int64_t)strlen(s);
        int64_t vec_ptr = ndb_vec_parse_literal(s, slen);
        return vec_ptr;  /* 0 on parse failure */
    }

    /* internal-ref: TENSOR type (type_id=8) — parse '[[1,2],[3,4]]' into tensor ptr.
     * internal-ref ronde 3: complexe literal ('...2i...') -> c128 stensor. */
    if (col_type == 8) {
        if (val < 4096) return 0;  /* not a pointer — invalid for TENSOR */
        const char* s = (const char*)(intptr_t)val;
        int64_t slen = (int64_t)strlen(s);
        /* complex-detectie: 'i' of 'j' direct na cijfer/punt (zelfde heuristic
         * als de NC executor) — zuivere f64 literals bevatten nooit 'i'. */
        int is_complex = 0;
        for (int64_t k = 0; k < slen; k++) {
            char c = s[k];
            if ((c == 'i' || c == 'j') && k > 0) {
                char prev = s[k - 1];
                if ((prev >= '0' && prev <= '9') || prev == '.') { is_complex = 1; break; }
            }
        }
        int64_t t_ptr;
        if (is_complex)
            t_ptr = ndb_stensor_parse_c128(s, slen);
        else
            t_ptr = ndb_tensor_parse_literal(s, slen);
        return t_ptr;  /* 0 on parse failure */
    }

    if (col_type != 2) return val;  /* Not TEXT or VECTOR — return as-is */

    /* internal-ref: delegeer TEXT-coercie naar de gecentraliseerde, type-bewuste
     * helper (val_kind=0 = heuristic fallback). Eén implementatie, geen
     * drift tussen executor- en batch-paden. */
    return ndb_coerce_text_val(table_ptr, col_idx, val, 0);
}

/* ===========================================================================
 * INSERT FAST-PATH (internal-ref): bypass SQL parser for simple INSERTs.
 *
 * Profiling showed 81% of simple INSERT time is PARSING. This function
 * handles "INSERT [OR REPLACE|IGNORE] INTO <table> VALUES (v1, v2, ...)"
 * directly, without calling the full SQL tokenizer + parser.
 *
 * Returns: rowid > 0 on success, 0 if not handled (caller should fall back).
 * =========================================================================== */
#include <ctype.h>

extern int64_t ndb_find_table(int64_t db, int64_t name_ptr, int64_t name_len);
extern int64_t ndb_table_num_cols(int64_t table);

static int fastpath_starts_with(const char* sql, int64_t len, const char* prefix) {
    int plen = strlen(prefix);
    if (len < plen) return 0;
    for (int i = 0; i < plen; i++) {
        char c = sql[i];
        if (c >= 'A' && c <= 'Z') c += 32;
        if (c != prefix[i]) return 0;
    }
    return 1;
}

/* internal-ref: forward decl — type-gated free voor fastpath TEXT-dups
 * (definitie na ndb_insert_fastpath_c). internal-ref: fysiek geïndexeerd. */
static void ndb_fastpath_free_text_dups(int64_t table, int64_t* values,
                                        int64_t n);

static int64_t fastpath_skip_ws(const char* s, int64_t pos, int64_t len) {
    while (pos < len && (s[pos]==' '||s[pos]=='\t'||s[pos]=='\n'||s[pos]=='\r'))
        pos++;
    return pos;
}

static int fastpath_match_kw(const char* s, int64_t pos, int64_t len, const char* kw) {
    int klen = strlen(kw);
    if (pos + klen > len) return 0;
    for (int i = 0; i < klen; i++) {
        char c = s[pos+i];
        if (c >= 'A' && c <= 'Z') c += 32;
        if (c != kw[i]) return 0;
    }
    return 1;
}

/* internal-ref: txn-id voor de C-INSERT-fastpath. Wordt door de NC-gate vóór
 * elke fastpath-call gezet (g_mvcc_snapshot; 0 = autocommit). Zo kan de
 * fastpath ook in transactie draaien en xmin op de nieuwe rij markeren —
 * voorheen werd de hele fastpath in txn overgeslagen (5x tragere INSERTs,
 * vlakke 2.5us/insert delta, microbench 25sep). */
static int64_t g_fp_txn_id = 0;
void ndb_fp_set_txn(int64_t txn_id) { g_fp_txn_id = txn_id; }
/* forward: definitie staat beneden (regel ~4726) — zonder deze prototype
 * is de call een C99 implicit-decl error en valt de héle .o uit de link
 * (stille WARN-klasse in ndb_build_dylib.py). */
void ndb_mvcc_mark_inserted(int64_t row, int64_t txn_id);
int64_t ndb_table_last_row(int64_t table);

int64_t ndb_insert_fastpath_c(int64_t db_ptr, const char* sql, int64_t sql_len) {
    /* Must start with "insert" */
    if (!fastpath_starts_with(sql, sql_len, "insert")) return 0;

    /* internal-ref r3: parse directly from the caller's buffer. The original
     * malloc+memcpy copy was never actually mutated (string literals bail
     * out below), so it was pure overhead. Same for the per-call
     * noodle_alloc values array (which was leaked every call): use a stack
     * array for the common case (tables <= 16 cols), heap only for wider
     * tables — and free it. */
    const char* buf = sql;

    int64_t pos = 6; /* past "INSERT" */
    pos = fastpath_skip_ws(buf, pos, sql_len);
    if (pos >= sql_len) return 0;

    /* Optional: OR REPLACE / OR IGNORE */
    if (fastpath_match_kw(buf, pos, sql_len, "or ")) {
        pos += 3;
        pos = fastpath_skip_ws(buf, pos, sql_len);
        if (fastpath_match_kw(buf, pos, sql_len, "replace")) {
            pos += 7;
        } else if (fastpath_match_kw(buf, pos, sql_len, "ignore")) {
            pos += 6;
        } else {
            return 0;
        }
        pos = fastpath_skip_ws(buf, pos, sql_len);
    }

    /* Expect INTO */
    if (!fastpath_match_kw(buf, pos, sql_len, "into ")) return 0;
    pos += 5;
    pos = fastpath_skip_ws(buf, pos, sql_len);

    /* Parse table name */
    int64_t name_start = pos;
    while (pos < sql_len && (isalnum((unsigned char)buf[pos]) || buf[pos]=='_'))
        pos++;
    int64_t name_len_val = pos - name_start;
    if (name_len_val == 0) return 0;

    /* Find table in database */
    int64_t table = ndb_find_table(db_ptr, (int64_t)(buf + name_start), name_len_val);
    if (table == 0) return 0;

    int64_t n_cols = ndb_table_num_cols(table);
    if (n_cols <= 0) return 0;

    /* internal-ref: autoinc-tabellen (SERIAL/IDENTITY/AUTOINCREMENT, constraint
     * bit 8) moeten via het NC-executor-pad — dat vult de auto-PK
     * (ndb_auto_pk_fill). De fastpath heeft geen kolomlijst-ondersteuning
     * en zou de autoinc-cel op 0 laten (stille NULL-id, de originele bug). */
    {
        int64_t columns_ptr = *(int64_t*)(intptr_t)(table + 16);
        for (int64_t ci = 0; ci < n_cols; ci++) {
            int64_t constr = *(int64_t*)(intptr_t)(columns_ptr + ci * 72 + 24);
            if ((constr & 8) != 0) return 0;
        }
    }

    pos = fastpath_skip_ws(buf, pos, sql_len);

    /* internal-ref: optional column list "(c1, c2, ...)" — full-coverage
     * permutations only. Partial lists keep the parser path (internal-ref:
     * omitted columns get defaults/NULL there, not silent 0). Stack-only
     * map for <=16-col tables; wider tables with a column list stay on
     * the parser. Unknown/duplicate/quoted identifiers -> parser. */
    int64_t col_map[16];
    int64_t has_col_list = 0;
    if (pos < sql_len && buf[pos] == '(') {
        if (n_cols > 16) return 0;
        pos++;
        int64_t list_n = 0;
        uint64_t seen = 0;
        for (;;) {
            pos = fastpath_skip_ws(buf, pos, sql_len);
            if (pos >= sql_len) return 0;
            int64_t cn_start = pos;
            while (pos < sql_len && (isalnum((unsigned char)buf[pos]) || buf[pos]=='_')) pos++;
            int64_t cn_len = pos - cn_start;
            if (cn_len == 0) return 0;
            int64_t tcol = ndb_alter_find_col(table, buf + cn_start, cn_len);
            if (tcol < 0) return 0;
            if (seen & (1ULL << tcol)) return 0;
            seen |= (1ULL << tcol);
            col_map[list_n++] = tcol;
            pos = fastpath_skip_ws(buf, pos, sql_len);
            if (pos < sql_len && buf[pos] == ',') { pos++; continue; }
            if (pos < sql_len && buf[pos] == ')') { pos++; break; }
            return 0;
        }
        if (list_n != n_cols) return 0;
        has_col_list = 1;
        pos = fastpath_skip_ws(buf, pos, sql_len);
    }

    /* Expect VALUES */
    if (!fastpath_match_kw(buf, pos, sql_len, "values")) return 0;
    pos += 6;
    pos = fastpath_skip_ws(buf, pos, sql_len);
    if (pos >= sql_len || buf[pos] != '(') return 0;
    pos++;

    /* Parse values — internal-ref r3: stack array for the common case (no heap,
     * no leak). Heap fallback for wide tables, freed on every exit path. */
    int64_t values_stack[16];
    int64_t* values = values_stack;
    int64_t values_heap = 0;
    if (n_cols > 16) {
        values = (int64_t*)malloc((size_t)n_cols * 8);
        if (!values) return 0;
        values_heap = 1;
    }
    for (int64_t i = 0; i < n_cols; i++) values[i] = 0;

    int64_t col_idx = 0;
    while (pos < sql_len && col_idx < n_cols) {
        pos = fastpath_skip_ws(buf, pos, sql_len);
        if (pos >= sql_len) break;

        /* internal-ref: fysieke doel-kolom — met kolom-lijst is dat de
         * permutatie-mapping, zonder (positioneel) de waarde-index. */
        int64_t tgt = has_col_list ? col_map[col_idx] : col_idx;

        if (buf[pos] == '-' || (buf[pos] >= '0' && buf[pos] <= '9')) {
            /* Integer literal — but check for float (3.14) → fall back */
            int64_t neg = 0;
            if (buf[pos] == '-') { neg = 1; pos++; }
            if (pos >= sql_len || buf[pos] < '0' || buf[pos] > '9') {
                /* internal-ref: dups van eerdere value-posities bevrijden vóór
                 * de values-array (helper leest values[i] — nooit erna freeen,
                 * dezelfde UAF-les als de succes-exit hieronder). */
                ndb_fastpath_free_text_dups(table, values, n_cols);
                if (values_heap) ndb7_free((int64_t)(intptr_t)values);
                return 0;
            }
            int64_t val = 0;
            while (pos < sql_len && buf[pos] >= '0' && buf[pos] <= '9') {
                val = val * 10 + (buf[pos] - '0');
                pos++;
            }
            /* Float literal (has decimal point or exponent)? → can't handle, fall back */
            if (pos < sql_len && (buf[pos] == '.' || buf[pos] == 'e' || buf[pos] == 'E')) {
                /* internal-ref: dups vóór free(values) — helper leest values[i] */
                ndb_fastpath_free_text_dups(table, values, n_cols);
                if (values_heap) ndb7_free((int64_t)(intptr_t)values);
                return 0;
            }
            int64_t ival = neg ? -val : val;
            /* internal-ref FUZZ FIX: int in TEXT-kolom -> als tekst formatteren
             * (internal-ref fastpath weet het literal-type: dit is een INT). */
            {
                int64_t columns_ptr = *(int64_t*)(intptr_t)(table + 16);
                int64_t col_addr = columns_ptr + tgt * 72;
                int64_t col_type = *(int64_t*)(intptr_t)(col_addr + 16);
                if (col_type == 2 && ival != 0) {  /* SQL_TYPE_TEXT, non-NULL */
                    char tmp[32];
                    snprintf(tmp, sizeof tmp, "%lld", (long long)ival);
                    char* dup = NULL; { int64_t _w = (int64_t)strlen(tmp) + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : NULL; if (!dup) dup = (char*)malloc((size_t)_w); }
                    if (dup) { strcpy(dup, tmp); ival = (int64_t)(intptr_t)dup; }
                }
                /* internal-ref: int-literal in REAL(3)/FLOAT4(13)-kolom ->
                 * IEEE754-bits (assignment-cast, PG-pariteit; zelfde als
                 * ndb_coerce_text_val internal-ref). Zonder dit sloeg
                 * INSERT (24000) in een REAL-kolom int-bits op. */
                if ((col_type == 3 || col_type == 13) && ival != 0) {
                    double d392 = (double)(long long)ival;
                    int64_t bits392;
                    memcpy(&bits392, &d392, sizeof bits392);
                    ival = bits392;
                }
            }
            values[tgt] = ival;
        } else if (fastpath_match_kw(buf, pos, sql_len, "null")) {
            /* internal-ref follow-up: NULL-literal -> fast-path kan geen null_mask
             * zetten; val afvallen zodat de NC-executor (met bitmap) het
             * overneemt. values hoeft niet gefreed: we returnen direct. */
            /* internal-ref: eerder gemaakte int→TEXT dups bevrijden vóór fallback
             * internal-ref: via type-gate (raw INT-literals nooit freeen)
             * internal-ref: dups vóór ndb7_free((int64_t)(intptr_t)values) (UAF) + heap-array meenemen */
            ndb_fastpath_free_text_dups(table, values, n_cols);
            if (values_heap) ndb7_free((int64_t)(intptr_t)values);
            return 0;
        } else if (buf[pos] == '\'') {
            /* internal-ref: string-literal in TEXT-kolom — malloc-dup met dezelfde
             * ownership-regel als de int→TEXT dups (bevrijd via de mapped
             * helper hieronder; ndb_insert_row maakt z'n eigen kopie).
             * '' = escaped quote (standaard-SQL). Niet-TEXT-kolom of
             * onterminiteerde string → parser (correcte foutsemantiek). */
            int64_t columns_ptr_s = *(int64_t*)(intptr_t)(table + 16);
            int64_t col_type_s = *(int64_t*)(intptr_t)(columns_ptr_s + tgt * 72 + 16);
            if (col_type_s != 2) {
                /* internal-ref: dups vóór free(values) (UAF) */
                ndb_fastpath_free_text_dups(table, values, n_cols);
                if (values_heap) ndb7_free((int64_t)(intptr_t)values);
                return 0;
            }
            pos++;
            int64_t s_scan = pos, s_len = 0, terminated = 0;
            while (s_scan < sql_len) {
                if (buf[s_scan] == '\'') {
                    if (s_scan + 1 < sql_len && buf[s_scan+1] == '\'') { s_len++; s_scan += 2; continue; }
                    terminated = 1; break;
                }
                s_len++; s_scan++;
            }
            char* dup = NULL;
            if (terminated) {
                { int64_t _w = s_len + 1; dup = (_w <= NDB_SC_MAXSZ) ? (char*)sc_alloc(_w) : NULL; if (!dup) dup = (char*)malloc((size_t)_w); }
                if (dup) {
                    int64_t w = 0, r2 = pos;
                    while (r2 < sql_len) {
                        if (buf[r2] == '\'') {
                            if (r2 + 1 < sql_len && buf[r2+1] == '\'') { dup[w++] = '\''; r2 += 2; continue; }
                            r2++; break;
                        }
                        dup[w++] = buf[r2]; r2++;
                    }
                    dup[w] = 0;
                    pos = r2;
                }
            }
            if (!dup) {
                /* internal-ref: dups vóór free(values) (UAF) */
                ndb_fastpath_free_text_dups(table, values, n_cols);
                if (values_heap) ndb7_free((int64_t)(intptr_t)values);
                return 0;
            }
            values[tgt] = (int64_t)(intptr_t)dup;
        } else {
            /* internal-ref: dups vóór free(values) (UAF) */
            ndb_fastpath_free_text_dups(table, values, n_cols);
            if (values_heap) ndb7_free((int64_t)(intptr_t)values);
            return 0; /* can't handle this value type */
        }
        col_idx++;

        pos = fastpath_skip_ws(buf, pos, sql_len);
        if (pos < sql_len && buf[pos] == ',') { pos++; }
        else if (pos < sql_len && buf[pos] == ')') { pos++; break; }
        else break;
    }

    if (col_idx == 0) {
        if (values_heap) ndb7_free((int64_t)(intptr_t)values);
        return 0;
    }

    /* Check for unexpected trailing content after the closing ')' */
    pos = fastpath_skip_ws(buf, pos, sql_len);
    if (pos < sql_len && buf[pos] != ';') {
        /* internal-ref: dups vóór ndb7_free((int64_t)(intptr_t)values) (UAF) — dit pad vuurt op
         * INSERT ... RETURNING / ON CONFLICT-vormen. */
        ndb_fastpath_free_text_dups(table, values, n_cols);
        if (values_heap) ndb7_free((int64_t)(intptr_t)values);
        return 0;
    }

    /* Execute via constraint-aware insert (null_mask=0: C fast path kent
     * alleen int-literals, geen NULL-literals — NULL via de NC executor)
     * internal-ref: all-column tuples only. Fewer values than columns = omitted
     * columns -> PG-semantiek: default, anders NULL (null-bit) -> NOT NULL
     * via het parser-pad. De fastpath weet de default-config niet en zou
     * omitted kolommen stil op 0 laten (échte nul i.p.v. NULL). */
    if (col_idx < n_cols) {
        ndb_fastpath_free_text_dups(table, values, n_cols);
        if (values_heap) ndb7_free((int64_t)(intptr_t)values);
        return 0;
    }
    int64_t rowid = ndb_insert_with_constraints_c(db_ptr, table,
                                                    (int64_t)(intptr_t)values, col_idx, 0);
    /* internal-ref: dups bevrijden vóór ndb7_free((int64_t)(intptr_t)values) — de helper leest
     * values[i] (UAF). ndb_insert_row heeft zijn eigen kopie gemaakt. */
    ndb_fastpath_free_text_dups(table, values, n_cols);
    if (values_heap) ndb7_free((int64_t)(intptr_t)values); /* value ints only — ndb_insert_row copies them */
    /* internal-ref: in txn xmin markeren (rollback/GC-correctheid) */
    if (rowid > 0 && g_fp_txn_id != 0) {
        int64_t lrow = ndb_table_last_row(table);
        if (lrow) ndb_mvcc_mark_inserted(lrow, g_fp_txn_id);
    }
    return rowid;
}

/* ================================================================
 * internal-ref: UPDATE/DELETE C-fastpath (spiegel van de INSERT-fastpath
 * uit internal-ref/1120). Doel: de parse+dispatch-kost elimineren voor de
 * dominante punt-mutatie-vormen (profiel 25sep: 69% van een literal-
 * UPDATE is parse+dispatch; prepared-motor = 1,29us):
 *   DELETE FROM <t> WHERE <geind. col> = <int>
 *   UPDATE <t> SET <c> = <int> WHERE <geind. col> = <int>
 *   UPDATE <t> SET <c> = <c> + <int> WHERE <geind. col> = <int>
 * Return-contract: -1 = vorm niet ondersteund (caller valt door naar
 * de parser/executor), >= 0 = uitgevoerd met N affected rows.
 * Bail-outs: FK-registry raakt tabel, RLS actief, TEXT-WHERE-key,
 * niet-geindexeerde WHERE-col, expressies, >16 matches (DELETE),
 * CHECK/RXW-conflict in de pre-pass (executor geeft de juiste fout).
 *===============================================================*/
extern int64_t ndb1132_table_has_fks(int64_t table);   /* NC-zijde (internal-ref registry) */
/* in dit bestand gedefinieerd (regel ~5332): forward-decl i.p.v. extern */
int64_t ndb_mvcc_tombstone(int64_t row, int64_t txn_id);
extern int64_t exec_rls_check(int64_t table, int64_t row);
extern int64_t ndb_tblcheck_col_allows(int64_t table, int64_t col_idx,
                                       int64_t is_null, int64_t raw_val);
extern int64_t ndb_sec_rls_active(int64_t name, int64_t name_len);
/* internal-ref: 6-arg signature sinds internal-ref (val_len toegevoegd voor
 * len-aware TEXT-hash-lookup). De C-call-sites hieronder liepen nog op
 * de oude 5-arg vorm -> args schoven door (out_buf belandde in val_len,
 * max in out_buf) -> SEGV bij dense-index schrijfactie. */
extern int64_t ndb_index_find_all_nc(int64_t table_ptr, int64_t col_idx,
                                     int64_t value, int64_t val_len,
                                     int64_t out_buf, int64_t max);
extern int64_t ndb_ptrarr_get(int64_t buf, int64_t idx);
extern int64_t ndb_row_snapshot_values_nc(int64_t row_ptr, int64_t num_cols);
extern void     ndb_index_maintain_inplace_nc(int64_t table_ptr, int64_t oldvals,
                                              int64_t row_ptr, int64_t n_cols);
extern void     ndb_index_on_update_nc(int64_t table_ptr, int64_t old_row,
                                       int64_t new_row);
extern void     ndb_index_on_delete_nc(int64_t table_ptr, int64_t row_ptr);
extern int64_t ndb_mvcc_create_version(int64_t row, int64_t txn_id, int64_t n_cols);
extern void     ndb_deep_copy_text_cells(int64_t cols, int64_t n, int64_t data);
extern int64_t ndb_mvcc_get_xmax(int64_t row);
extern int64_t ndb_mvcc_get_prev(int64_t row);
extern void     ndb_cache_clear_nc(void);
extern void     ndb_row_set_data_at(int64_t row, int64_t col_idx, int64_t val);
extern void     ndb_row_clear_null_at(int64_t row, int64_t col_idx);
extern int64_t ndb_is_row_visible(int64_t row);
extern int64_t ndb_get_match_buffer_nc(void);
extern void     ndb_autoix_hook_index_hit(int64_t table, int64_t col_idx);

/* internal-ref-spiegel: zichtbare versie via de chain (guard 1024). */
static int64_t ndb1132_visible_version(int64_t row) {
    int64_t r = row;
    int64_t guard = 0;
    while (r != 0 && guard < 1024) {
        if (ndb_is_row_visible(r)) return r;
        r = ndb_mvcc_get_prev(r);
        guard++;
    }
    return 0;
}

/* ident lezen; stelt *pos bij. Returnt lengte (0 = geen ident). */
static int64_t ndb1132_read_ident(const char* s, int64_t* pos, int64_t len,
                                  const char** out, int64_t* out_len) {
    int64_t p = *pos;
    while (p < len && (isalnum((unsigned char)s[p]) || s[p] == '_')) p++;
    *out = s + *pos;
    *out_len = p - *pos;
    *pos = p;
    return *out_len;
}

/* int-literal; 0 bij falen of float-vorm (executor-pad). */
static int ndb1132_read_int(const char* s, int64_t* pos, int64_t len,
                            int64_t* out_val) {
    int64_t p = *pos;
    int64_t neg = 0;
    if (p < len && s[p] == '-') { neg = 1; p++; }
    if (p >= len || s[p] < '0' || s[p] > '9') return 0;
    int64_t v = 0;
    while (p < len && s[p] >= '0' && s[p] <= '9') {
        v = v * 10 + (s[p] - '0');
        p++;
    }
    if (p < len && (s[p] == '.' || s[p] == 'e' || s[p] == 'E')) return 0;
    *out_val = neg ? -v : v;
    *pos = p;
    return 1;
}

int64_t ndb1132_delete_fastpath_c(int64_t db_ptr, const char* sql, int64_t sql_len) {
    if (!fastpath_starts_with(sql, sql_len, "delete")) return -1;
    int64_t pos = 6;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (!fastpath_match_kw(sql, pos, sql_len, "from ")) return -1;
    pos += 5;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    const char* tname; int64_t tlen;
    if (ndb1132_read_ident(sql, &pos, sql_len, &tname, &tlen) == 0) return -1;
    int64_t table = ndb_find_table(db_ptr, tname, tlen);
    if (table == 0) return -1;
    int64_t n_cols = ndb_table_num_cols(table);
    if (n_cols <= 0) return -1;
    int64_t columns = *(int64_t*)(intptr_t)(table + 16);
    if (!columns) return -1;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (!fastpath_match_kw(sql, pos, sql_len, "where ")) return -1;
    pos += 6;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    const char* wcol; int64_t wlen;
    if (ndb1132_read_ident(sql, &pos, sql_len, &wcol, &wlen) == 0) return -1;
    int64_t widx = ndb_alter_find_col(table, wcol, wlen);
    if (widx < 0) return -1;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (pos >= sql_len || sql[pos] != '=') return -1;
    if (pos + 1 < sql_len && (sql[pos+1] == '=' || sql[pos+1] == '>')) return -1;
    pos++;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    int64_t wval;
    if (!ndb1132_read_int(sql, &pos, sql_len, &wval)) return -1;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (pos < sql_len && sql[pos] != ';') return -1;  /* RETURNING/USING/... -> executor */

    { extern int64_t ndb_index_exists_nc(int64_t t, int64_t c);
      if (ndb_index_exists_nc(table, widx) == 0) return -1; }
    int64_t wtype = *(int64_t*)(intptr_t)(columns + widx * 72 + 16);
    if (wtype == 2) return -1;  /* TEXT-key: pointer-compare -> executor */
    if (ndb1132_table_has_fks(table)) return -1;
    if (ndb_sec_rls_active(*(int64_t*)(intptr_t)(table + 0),
                           *(int64_t*)(intptr_t)(table + 8))) return -1;

    ndb_cache_clear_nc();
    ndb_autoix_hook_index_hit(table, widx);
    int64_t match_buf = ndb_get_match_buffer_nc();
    /* internal-ref: val_len=-1 (NUL-wandeling) — fastpath garandeert INT-key
     * (wtype==2 bail hierboven); TEXT-pads zitten in de executor. */
    int64_t n_match = ndb_index_find_all_nc(table, widx, wval, -1, match_buf, 1048576);
    if (n_match > 16) return -1;  /* bulk-compactie-pad zit in de executor */
    int64_t affected = 0;

    for (int64_t m = 0; m < n_match; m++) {
        int64_t target = ndb_ptrarr_get(match_buf, m);
        if (target == 0) continue;
        int64_t row = ndb1132_visible_version(target);
        if (row == 0) continue;
        if (exec_rls_check(table, row) == 0) continue;

        if (g_fp_txn_id != 0) {
            /* MVCC: tombstone (internal-ref) + index-entry weg (internal-ref). */
            ndb_mvcc_tombstone(row, g_fp_txn_id);
            ndb_index_on_delete_nc(table, row);
            *(int64_t*)(intptr_t)(table + 32) -= 1;
            affected++;
            continue;
        }

        /* autocommit hard-delete (internal-ref FIX B per-rij variant):
         * index-entry, unlink (prev-walk vanaf first_row), text-cells,
         * data+rij free'en, num_rows--. */
        ndb_index_on_delete_nc(table, row);
        int64_t next = *(int64_t*)(intptr_t)(row + 24);
        int64_t prev = 0;
        int64_t walk = *(int64_t*)(intptr_t)(table + 40);
        int64_t hop_guard = *(int64_t*)(intptr_t)(table + 32) + 8;
        while (walk != 0 && walk != row && hop_guard > 0) {
            prev = walk;
            walk = *(int64_t*)(intptr_t)(walk + 24);
            hop_guard--;
        }
        if (walk != row) continue;  /* niet in de lijst (race/defensief) */
        if (prev != 0) *(int64_t*)(intptr_t)(prev + 24) = next;
        else           *(int64_t*)(intptr_t)(table + 40) = next;
        if (*(int64_t*)(intptr_t)(table + 48) == row)
            *(int64_t*)(intptr_t)(table + 48) = prev;
        int64_t data = *(int64_t*)(intptr_t)(row + 8);
        if (data != 0) ndb_free_text_cells(columns, n_cols, data);
        if (data != 0) noodle_free(data);
        noodle_free(row);
        *(int64_t*)(intptr_t)(table + 32) -= 1;
        affected++;
    }
    return affected;
}

int64_t ndb1132_update_fastpath_c(int64_t db_ptr, const char* sql, int64_t sql_len) {
    if (!fastpath_starts_with(sql, sql_len, "update")) return -1;
    int64_t pos = 6;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    const char* tname; int64_t tlen;
    if (ndb1132_read_ident(sql, &pos, sql_len, &tname, &tlen) == 0) return -1;
    int64_t table = ndb_find_table(db_ptr, tname, tlen);
    if (table == 0) return -1;
    int64_t n_cols = ndb_table_num_cols(table);
    if (n_cols <= 0) return -1;
    int64_t columns = *(int64_t*)(intptr_t)(table + 16);
    if (!columns) return -1;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (!fastpath_match_kw(sql, pos, sql_len, "set ")) return -1;
    pos += 4;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    const char* scol; int64_t slen;
    if (ndb1132_read_ident(sql, &pos, sql_len, &scol, &slen) == 0) return -1;
    int64_t sidx = ndb_alter_find_col(table, scol, slen);
    if (sidx < 0) return -1;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (pos >= sql_len || sql[pos] != '=') return -1;
    if (pos + 1 < sql_len && sql[pos+1] == '=') return -1;
    pos++;
    pos = fastpath_skip_ws(sql, pos, sql_len);

    /* SET-expr: <int> | <zelfde kolom> +/- <int> */
    int64_t stype = *(int64_t*)(intptr_t)(columns + sidx * 72 + 16);
    int64_t arith = 0;        /* 1 = col +/- delta, 0 = pure literal */
    int64_t delta = 0;
    int64_t lit_val = 0;
    if (sql[pos] == '-' || (sql[pos] >= '0' && sql[pos] <= '9')) {
        if (!ndb1132_read_int(sql, &pos, sql_len, &lit_val)) return -1;
    } else {
        const char* ecol; int64_t elen;
        if (ndb1132_read_ident(sql, &pos, sql_len, &ecol, &elen) == 0) return -1;
        if (elen != slen || memcmp(ecol, scol, (size_t)slen) != 0) return -1;
        if (stype != 1) return -1;  /* arithmeta alleen op INT-kolom */
        pos = fastpath_skip_ws(sql, pos, sql_len);
        if (pos >= sql_len || (sql[pos] != '+' && sql[pos] != '-')) return -1;
        int sub = (sql[pos] == '-');
        pos++;
        pos = fastpath_skip_ws(sql, pos, sql_len);
        if (!ndb1132_read_int(sql, &pos, sql_len, &delta)) return -1;
        if (sub) delta = -delta;
        arith = 1;
    }
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (!fastpath_match_kw(sql, pos, sql_len, "where ")) return -1;
    pos += 6;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    const char* wcol; int64_t wlen;
    if (ndb1132_read_ident(sql, &pos, sql_len, &wcol, &wlen) == 0) return -1;
    int64_t widx = ndb_alter_find_col(table, wcol, wlen);
    if (widx < 0) return -1;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (pos >= sql_len || sql[pos] != '=') return -1;
    if (pos + 1 < sql_len && (sql[pos+1] == '=' || sql[pos+1] == '>')) return -1;
    pos++;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    int64_t wval;
    if (!ndb1132_read_int(sql, &pos, sql_len, &wval)) return -1;
    pos = fastpath_skip_ws(sql, pos, sql_len);
    if (pos < sql_len && sql[pos] != ';') return -1;

    { extern int64_t ndb_index_exists_nc(int64_t t, int64_t c);
      if (ndb_index_exists_nc(table, widx) == 0) return -1; }
    int64_t wtype = *(int64_t*)(intptr_t)(columns + widx * 72 + 16);
    if (wtype == 2) return -1;
    if (stype == 2) return -1;  /* TEXT-target -> executor (coercie) */
    if (ndb1132_table_has_fks(table)) return -1;
    if (ndb_sec_rls_active(*(int64_t*)(intptr_t)(table + 0),
                           *(int64_t*)(intptr_t)(table + 8))) return -1;

    ndb_cache_clear_nc();
    ndb_autoix_hook_index_hit(table, widx);
    int64_t match_buf = ndb_get_match_buffer_nc();
    /* internal-ref: val_len=-1 (NUL-wandeling) — zelfde bail-garanties als de
     * delete-fastpath hierboven (INT-key, geen TEXT). */
    int64_t n_match = ndb_index_find_all_nc(table, widx, wval, -1, match_buf, 1048576);

    /* Pre-pass 1: RXW-conflict (internal-ref) — executor geeft de 40001. */
    if (g_fp_txn_id != 0) {
        for (int64_t m = 0; m < n_match; m++) {
            int64_t target = ndb_ptrarr_get(match_buf, m);
            if (target == 0) continue;
            int64_t row = ndb1132_visible_version(target);
            if (row == 0) continue;
            int64_t xm = ndb_mvcc_get_xmax(row);
            if (xm > 0 && xm > g_fp_txn_id) return -1;
        }
    }
    /* Pre-pass 2: CHECK-constraint op de berekende nieuwe waarde. */
    for (int64_t m = 0; m < n_match; m++) {
        int64_t target = ndb_ptrarr_get(match_buf, m);
        if (target == 0) continue;
        int64_t row = ndb1132_visible_version(target);
        if (row == 0) continue;
        int64_t data = *(int64_t*)(intptr_t)(row + 8);
        int64_t null_bit = (*(int64_t*)(intptr_t)(row + 56) >> sidx) & 1;
        int64_t new_val;
        if (arith) {
            if (null_bit) continue;  /* NULL + delta = NULL (geen write) */
            int64_t old = *(int64_t*)(intptr_t)(data + sidx * 8);
            new_val = old + delta;
        } else {
            new_val = lit_val;
            if (stype == 3 || stype == 13) {
                double d = (double)(long long)lit_val;
                int64_t bits;
                memcpy(&bits, &d, sizeof bits);
                new_val = bits;
            }
        }
        if (ndb_tblcheck_col_allows(table, sidx, 0, new_val) == 0) return -1;
    }

    int64_t affected = 0;
    for (int64_t m = 0; m < n_match; m++) {
        int64_t target = ndb_ptrarr_get(match_buf, m);
        if (target == 0) continue;
        int64_t row = ndb1132_visible_version(target);
        if (row == 0) continue;
        if (exec_rls_check(table, row) == 0) continue;
        int64_t null_bit = (*(int64_t*)(intptr_t)(row + 56) >> sidx) & 1;
        int64_t new_val;
        int skip_write = 0;
        if (arith) {
            if (null_bit) { skip_write = 1; new_val = 0; }
            else {
                int64_t data = *(int64_t*)(intptr_t)(row + 8);
                new_val = *(int64_t*)(intptr_t)(data + sidx * 8) + delta;
            }
        } else {
            new_val = lit_val;
            if (stype == 3 || stype == 13) {
                double d = (double)(long long)lit_val;
                int64_t bits;
                memcpy(&bits, &d, sizeof bits);
                new_val = bits;
            }
        }

        if (g_fp_txn_id != 0) {
            /* MVCC: nieuwe versie (internal-ref/199) + index her-point (internal-ref). */
            int64_t new_row = ndb_mvcc_create_version(row, g_fp_txn_id, n_cols);
            if (new_row == 0) return -1;
            int64_t ndata = *(int64_t*)(intptr_t)(new_row + 8);
            ndb_deep_copy_text_cells(columns, n_cols, ndata);
            if (!skip_write) {
                ndb_row_set_data_at(new_row, sidx, new_val);
                ndb_row_clear_null_at(new_row, sidx);
            }
            ndb_index_on_update_nc(table, row, new_row);
            if (*(int64_t*)(intptr_t)(table + 48) == row)
                *(int64_t*)(intptr_t)(table + 48) = new_row;
            affected++;
            continue;
        }

        /* autocommit in-place (internal-ref): snapshot vóór SET, dan index-
         * maintain met oldvals (dekking van key-change op de SET-kolom). */
        if (!skip_write) {
            int64_t oldvals = ndb_row_snapshot_values_nc(row, n_cols);
            ndb_row_set_data_at(row, sidx, new_val);
            ndb_row_clear_null_at(row, sidx);
            if (oldvals != 0) {
                ndb_index_maintain_inplace_nc(table, oldvals, row, n_cols);
                noodle_free(oldvals);
            }
        }
        affected++;
    }
    return affected;
}

/* internal-ref: int→TEXT-dup free met kolomtype-gate voor de INSERT-fastpath.
 * Daar zijn heapish-waarden in TEXT-kolommen (col_type==2) altijd
 * malloc-dups uit de value-loop; heapish-waarden in andere kolommen zijn
 * RAW INT-literals (fuzz seed 232130: 125853083859600 = 0x7276745B7A90,
 * iMac rc=134 in ndb_insert_fastpath_c) en mogen NOOIT bevrijd worden.
 * internal-ref: values[] is FYSIEK geïndexeerd (met kolom-lijst schrijft de
 * value-loop values[col_map[positie]], zonder lijst values[positie]) —
 * de type-check loopt dus over kolom i voor values[i]. n = n_cols fysieke
 * slots (de array is volledig geïnitialiseerd; onbeschreven slots zijn 0
 * en vallen door de !values[i]-guard). col_map/has_col_list zijn hier
 * NIET nodig: fysiek indexeren dekt beide paden. */
static void ndb_fastpath_free_text_dups(int64_t table, int64_t* values,
                                        int64_t n) {
    if (!table || !values || n <= 0) return;
    int64_t columns_ptr = *(int64_t*)(intptr_t)(table + 16);
    if (!columns_ptr) return;
    for (int64_t i = 0; i < n; i++) {
        if (!values[i] || !ndb_ptr_is_heapish(values[i])) continue;
        int64_t col_type = *(int64_t*)(intptr_t)(columns_ptr + i * 72 + 16);
        if (col_type == 2) ndb7_free((int64_t)(intptr_t)values[i]);
    }
}

/* ===========================================================================
 * internal-ref: Heuristic — does this int64 value look like a string pointer?
 * Used to detect TEXT values that weren't flagged by the AST type system,
 * e.g. when comparing a TEXT column with a ? parameter.
 *
 * Heuristic: value is a valid pointer in the heap range (>= 4GB on 64-bit)
 * AND the first byte is a printable ASCII character.
 * =========================================================================== */
int64_t ndb_looks_like_string_ptr(int64_t val) {
    /* 0 = NULL */
    if (val == 0) return 0;
    /* Negative = not a valid pointer */
    if (val < 0) return 0;
    /* Small integers (dates, IDs, counters) are not string pointers.
     * Heap pointers on macOS are typically > 0x100000000 (4GB+).
     * Use a conservative threshold. */
    if (val < 0x100000000LL) return 0;  /* < 4GB = likely integer */
    /* Check if the memory at this address is readable and looks like text.
     * Use vm_region to check validity first (avoid SIGSEGV). */
    const char* s = (const char*)(intptr_t)val;
    /* On macOS, heap allocations are in the 0x100000000 - 0x7FFFFFFFFFFF range.
     * Stack is typically 0x7000000000-0x7FFFFFFFFFFFFFFF.
     * Just check the first byte carefully. */
    char c = s[0];
    if (c == 0) return 0;  /* empty/null string */
    if (c < 32 || c > 126) return 0;  /* not printable ASCII */
    return 1;  /* looks like a string pointer */
}

/* ===========================================================================
 * internal-ref D3: signaal-vrije adresseerbaarheidscheck. msync op de pagina:
 * ENOMEM = niet-gemapped (onleesbaar), 0 = gemapped (leesbaar). Werkt op
 * Linux (brk-heap OOK onder 4GB: 0x08D8xxxx-0x1F45xxxx-range in de r326-
 * garbage-bewijzen) en macOS. Vervangt géén statische typing (NDB-PTR-
 * discipline) — alléén voor de interval-render-brug waar beide kandidaten
 * (int-secs vs eigen tekst-pointer) structureel mogelijk zijn.
 * =========================================================================== */
static int ndb850_ptr_readable(int64_t p) {
    void *pg;
    char c;
    if (p <= 4096 || p >= 0x7FFFFFFFFFFFLL) return 0;
    pg = (void *)(intptr_t)(p & ~4095LL);
    if (msync(pg, 1, MS_ASYNC) != 0) return 0;
    /* content-plausibiliteit: interval-tekst begint altijd printbaar
     * ('-', cijfer, '+'); filtert toevallige sec-ints die in een
     * toevallig gemapped bereik vallen (5.7GB-klasse). */
    c = *(const char *)(intptr_t)p;
    if (c < 32 || c > 126) return 0;
    return 1;
}


/* ===========================================================================
 * internal-ref: Trigger debug — dump trigger storage to stderr.
 * =========================================================================== */
/* internal-ref NOTE: NC globals are module-static since the build script
 * static-izes _g_* globals. These externs no longer resolve.
 * Kept as inert stub so no auto-stub warning fires. */
void ndb_debug_triggers(void) {
    fprintf(stderr, "DEBUG TRIGGERS: unavailable (NC globals are module-static, internal-ref)\n");
}

/* ============================================================
 * internal-ref: MVCC — Multi-Version Concurrency Control
 *
 * SqlRow extended layout (56 bytes = 7 fields * 8 bytes):
 *   rowid(0), data(8), num_cols(16), next(24),
 *   xmin(32), xmax(40), prev_version(48)
 *
 * xmin: txn_id that created this version
 * xmax: txn_id that deleted/replaced this version (0 = still alive)
 * prev_version: pointer to older version of same logical row
 *
 * Visibility rule (snapshot isolation):
 *   A row version is visible to snapshot S if:
 *     xmin <= S  AND  (xmax == 0 OR xmax > S)
 *
 * GC: A version is dead if xmax != 0 AND xmax < oldest active snapshot.
 * ============================================================ */

/* MVCC row field offsets */
#define NDB_ROW_XMIN_OFF        32
#define NDB_ROW_XMAX_OFF        40
#define NDB_ROW_PREV_VER_OFF    48
#define NDB_ROW_SIZE_MVCC       56  /* 7 fields * 8 bytes */

/* Global transaction ID counter (monotonically increasing).
 * 0 = uncommitted/autocommit (pre-MVCC rows have xmin=0, always visible).
 * Starts at 1; each BEGIN gets the next ID. */
static int64_t g_mvcc_txn_counter = 1;

/* internal-ref: Time-travel retention floor.
 * GC will NOT collect any version with xmax >= this value.
 * 0 = no retention (GC collects everything not visible to active txns).
 * Set by ndb_mvcc_set_retention() to preserve old versions for AS OF queries. */
static int64_t g_mvcc_retention_floor = 0;

/* internal-ref: Get/set time-travel retention floor */
int64_t ndb_mvcc_get_retention() {
    return g_mvcc_retention_floor;
}

void ndb_mvcc_set_retention(int64_t floor) {
    g_mvcc_retention_floor = floor;
}

/* MVCC: Allocate a row with MVCC fields (7 * 8 = 56 bytes, zeroed) */
int64_t ndb_mvcc_row_alloc() {
    return (int64_t)(intptr_t)calloc(7, 8);
}

/* MVCC: Get/set xmin */
int64_t ndb_mvcc_get_xmin(int64_t row) {
    if (!row) return 0;
    return *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMIN_OFF);
}
void ndb_mvcc_set_xmin(int64_t row, int64_t val) {
    if (!row) return;
    *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMIN_OFF) = val;
}

/* MVCC: Get/set xmax */
int64_t ndb_mvcc_get_xmax(int64_t row) {
    if (!row) return 0;
    return *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF);
}
void ndb_mvcc_set_xmax(int64_t row, int64_t val) {
    if (!row) return;
    *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF) = val;
}

/* MVCC: Get/set prev_version */
int64_t ndb_mvcc_get_prev(int64_t row) {
    if (!row) return 0;
    return *(int64_t*)((char*)(intptr_t)row + NDB_ROW_PREV_VER_OFF);
}
void ndb_mvcc_set_prev(int64_t row, int64_t val) {
    if (!row) return;
    *(int64_t*)((char*)(intptr_t)row + NDB_ROW_PREV_VER_OFF) = val;
}

/* MVCC: Check if a row version is visible to a given snapshot.
 * snapshot_id: the transaction snapshot ID (0 = autocommit, sees everything)
 * Returns 1 if visible, 0 if not.
 *
 * Visibility: xmin <= snapshot AND (xmax == 0 OR xmax > snapshot)
 * Special case: xmin == 0 means pre-MVCC row (always visible, for backward compat).
 * Special case: snapshot == 0 means autocommit (sees all committed data). */
int64_t ndb_mvcc_is_visible(int64_t row, int64_t snapshot_id) {
    if (!row) return 0;

    int64_t xmin = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMIN_OFF);
    int64_t xmax = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF);

    /* Autocommit mode: visible unless tombstoned.
     * After COMMIT, tombstoned rows (xmax>0) must be invisible
     * to subsequent autocommit queries. */
    if (snapshot_id == 0) {
        return (xmax == 0) ? 1 : 0;
    }

    /* Pre-MVCC rows (xmin==0) existed before any txn.
     * They follow the same xmax visibility rules. */

    /* Row created after our snapshot: not visible */
    if (xmin > snapshot_id) return 0;

    /* Row not deleted: visible */
    if (xmax == 0) return 1;

    /* Row deleted after our snapshot: still visible to us */
    if (xmax > snapshot_id) return 1;

    /* Row deleted before or at our snapshot: not visible */
    return 0;
}

/* internal-ref: AS OF visibility — see data as it was BEFORE transaction S.
 * Different from ndb_mvcc_is_visible:
 *   - xmin < S (strict: row existed before txn S)
 *   - xmax == 0 OR xmax >= S (row was alive before txn S)
 * Pre-MVCC rows (xmin==0) are always visible (they predate all txns).
 *
 * This gives a historical snapshot of the database state just before
 * transaction S began making changes.
 */
int64_t ndb_mvcc_is_visible_asof(int64_t row, int64_t snapshot_id) {
    if (!row) return 0;

    int64_t xmin = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMIN_OFF);
    int64_t xmax = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF);

    /* snapshot_id == 0 is invalid for AS OF (nothing existed) */
    if (snapshot_id == 0) return 0;

    /* Pre-MVCC rows (xmin==0) existed before all txns.
     * Visible unless deleted before our snapshot. */
    if (xmin == 0) {
        if (xmax == 0) return 1;
        if (xmax >= snapshot_id) return 1;
        return 0;
    }

    /* Row created at or after our snapshot: not visible */
    if (xmin >= snapshot_id) return 0;

    /* xmin < snapshot_id: row existed before our snapshot.
     * Check if it was alive (not yet deleted). */
    if (xmax == 0) return 1;           /* still alive */
    if (xmax >= snapshot_id) return 1; /* deleted after our snapshot */

    /* Deleted before our snapshot */
    return 0;
}

/* MVCC: Get next visible row in linked list for a given snapshot.
 * Walks the row->next chain, skipping versions not visible to snapshot.
 * Returns row pointer or 0 (NULL). */
int64_t ndb_mvcc_next_visible(int64_t row, int64_t snapshot_id) {
    while (row) {
        row = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
        if (!row) break;
        if (ndb_mvcc_is_visible(row, snapshot_id)) return row;
    }
    return 0;
}

/* MVCC: Create a new version of a row for UPDATE.
 * - Allocates a new SqlRow with the same data (copied)
 * - Old row gets xmax = current txn_id
 * - New row gets xmin = current txn_id, prev_version = old row
 * - New row linked after old row in the next chain
 * Returns new row pointer. */
int64_t ndb_mvcc_create_version(int64_t old_row, int64_t txn_id, int64_t num_cols) {
    if (!old_row) return 0;

    /* Allocate new row (64 bytes — 8 fields incl. null_mask, internal-ref follow-up) */
    int64_t new_row = (int64_t)(intptr_t)calloc(8, 8);
    if (!new_row) return 0;

    /* Copy rowid */
    *(int64_t*)(intptr_t)new_row = *(int64_t*)(intptr_t)old_row;

    /* Copy data array */
    int64_t old_data = *(int64_t*)((char*)(intptr_t)old_row + NDB_ROW_DATA_OFF);
    int64_t* new_data = (int64_t*)calloc((size_t)num_cols, 8);
    if (!new_data) { ndb7_free((int64_t)(intptr_t)new_row); return 0; }
    if (old_data) {
        memcpy(new_data, (void*)(intptr_t)old_data, (size_t)(num_cols * 8));
    }
    *(int64_t*)((char*)(intptr_t)new_row + NDB_ROW_DATA_OFF) = (int64_t)(intptr_t)new_data;
    *(int64_t*)((char*)(intptr_t)new_row + NDB_ROW_NUMCOLS_OFF) = num_cols;

    /* internal-ref follow-up: copy NULL-bitmap (offset 56, field index 7) */
    *(int64_t*)((char*)(intptr_t)new_row + 56) =
        *(int64_t*)((char*)(intptr_t)old_row + 56);

    /* Link new row after old row, inheriting old's next */
    int64_t old_next = *(int64_t*)((char*)(intptr_t)old_row + NDB_ROW_NEXT_OFF);
    *(int64_t*)((char*)(intptr_t)new_row + NDB_ROW_NEXT_OFF) = old_next;
    *(int64_t*)((char*)(intptr_t)old_row + NDB_ROW_NEXT_OFF) = new_row;

    /* Set MVCC fields */
    ndb_mvcc_set_xmin(new_row, txn_id);
    ndb_mvcc_set_xmax(old_row, txn_id);
    ndb_mvcc_set_prev(new_row, old_row);

    return new_row;
}

/* MVCC: Tombstone a row for DELETE (soft delete).
 * Sets xmax = txn_id. Row stays in chain but becomes invisible.
 * Returns 1 on success, 0 if row was already dead. */
int64_t ndb_mvcc_tombstone(int64_t row, int64_t txn_id) {
    if (!row) return 0;
    int64_t xmax = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF);
    if (xmax != 0) return 0;  /* already dead */
    *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF) = txn_id;
    return 1;
}

/* MVCC: Set xmin on a row (for INSERT within a transaction) */
void ndb_mvcc_mark_inserted(int64_t row, int64_t txn_id) {
    if (!row) return;
    *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMIN_OFF) = txn_id;
}

/* MVCC: Get the current txn counter (for BEGIN to read) */
int64_t ndb_mvcc_get_txn_counter() {
    return g_mvcc_txn_counter;
}

/* MVCC: Advance and return the next txn ID (for BEGIN) */
int64_t ndb_mvcc_next_txn() {
    return g_mvcc_txn_counter++;
}

/* MVCC: GC — sweep dead row versions.
 * Walks a table's row chain. A version is "dead" (collectible) if:
 *   xmax != 0 AND xmax < oldest_active_snapshot
 * If a dead version has a newer version (prev_version chain), free it.
 * If a dead version is the ONLY version (no successor), still free it.
 *
 * This is a simplified GC: it unlinks dead versions and frees their memory.
 * It does NOT handle the case where a dead version sits between two live
 * versions (it just unlinks from the main chain).
 *
 * Parameters:
 *   first_row: table->first_row (head of the linked list)
 *   oldest_snapshot: oldest active transaction snapshot ID (0 = no active txns)
 * Returns: number of versions collected. */
int64_t ndb_mvcc_gc_table(int64_t first_row_ptr, int64_t oldest_snapshot) {
    if (!first_row_ptr) return 0;

    /* Walk the chain and unlink dead versions.
     * Because we use a singly-linked list, we track prev pointer.
     * For simplicity: if oldest_snapshot == 0, only collect xmax>0 versions
     * (no active transactions, all tombstones are collectible).
     *
     * IMPORTANT: We update the caller's first_row via a return value.
     * If the head row is collected, caller must update table->first_row. */

    int64_t collected = 0;
    int64_t prev = 0;
    int64_t row = first_row_ptr;

    while (row) {
        int64_t next = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
        int64_t xmax = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF);

        int64_t is_dead = 0;
        if (xmax != 0) {
            /* internal-ref: Don't collect versions within retention window */
            if (g_mvcc_retention_floor > 0 && xmax >= g_mvcc_retention_floor) {
                is_dead = 0;
            } else if (oldest_snapshot == 0) {
                is_dead = 1;  /* no active txns: all tombstoned rows are dead */
            } else if (xmax < oldest_snapshot) {
                is_dead = 1;
            }
        }

        if (is_dead) {
            /* Unlink from chain */
            if (prev) {
                *(int64_t*)((char*)(intptr_t)prev + NDB_ROW_NEXT_OFF) = next;
            }
            /* Free the dead row's data array first (safe: prev_version points
             * backward in chain, not forward to this data). */
            {
                int64_t data_ptr = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_DATA_OFF);
                if (data_ptr) ndb7_free((int64_t)(intptr_t)data_ptr);
            }
            ndb7_free((int64_t)(intptr_t)row);
            collected++;
            row = next;
            /* prev stays the same — we unlinked, so prev->next = next */
        } else {
            prev = row;
            row = next;
        }
    }

    return collected;
}

/* MVCC: GC that also returns the new first_row pointer.
 * Since NC cannot easily handle pointer-to-pointer, this function
 * does GC and returns the new head of the row chain.
 * Call as: table->first_row = gc_and_get_head(table->first_row)
 * internal-ref: cols_ptr/n meegeven zodat TEXT-cellen van gecollecteerde
 * versies mee-vrijd worden (na de deep-copy bij create_version zijn
 * alle versies pointer-onafhankelijk — geen dubbele bevrijding). */
int64_t ndb_mvcc_gc_get_head_cols(int64_t first_row_ptr, int64_t oldest_snapshot,
                                  int64_t cols_ptr, int64_t n_cols);
int64_t ndb_mvcc_gc_get_head(int64_t first_row_ptr, int64_t oldest_snapshot) {
    return ndb_mvcc_gc_get_head_cols(first_row_ptr, oldest_snapshot, 0, 0);
}

int64_t ndb_mvcc_gc_get_head_cols(int64_t first_row_ptr, int64_t oldest_snapshot,
                                  int64_t cols_ptr, int64_t n_cols) {
    if (!first_row_ptr) return 0;

    int64_t prev = 0;
    int64_t row = first_row_ptr;
    int64_t head = first_row_ptr;  /* may change if head is collected */

    while (row) {
        int64_t next = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
        int64_t xmax = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_XMAX_OFF);

        int64_t is_dead = 0;
        if (xmax != 0) {
            /* internal-ref: Don't collect versions within retention window */
            if (g_mvcc_retention_floor > 0 && xmax >= g_mvcc_retention_floor) {
                is_dead = 0;
            } else if (oldest_snapshot == 0) {
                is_dead = 1;
            } else if (xmax < oldest_snapshot) {
                is_dead = 1;
            }
        }

        if (is_dead) {
            if (prev) {
                *(int64_t*)((char*)(intptr_t)prev + NDB_ROW_NEXT_OFF) = next;
            } else {
                head = next;  /* head row is being collected */
            }
            int64_t data_ptr = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_DATA_OFF);
            /* internal-ref: TEXT-cellen van de gecollecteerde versie meevrijgeven */
            if (data_ptr) ndb_free_text_cells(cols_ptr, n_cols, data_ptr);
            if (data_ptr) ndb7_free((int64_t)(intptr_t)data_ptr);
            ndb7_free((int64_t)(intptr_t)row);
            row = next;
        } else {
            prev = row;
            row = next;
        }
    }

    return head;
}


/* internal-ref: herleid de echte tail van een row-chain na GC.
 * ndb_mvcc_gc_get_head_cols herstelt alléén first_row. Als de TAIL-rij
 * van een tabel werd gecollect, bleef table->last_row naar bevrijd
 * geheugen wijzen: elke volgende INSERT appendte daar onzichtbaar achter
 * (rowcount=1, rij onvindbaar voor elk lees-pad; na autosave/herstart
 * fantoomrijen met onadresseerbare ids). Chain leeg -> 0. */
int64_t ndb_row_chain_last(int64_t first_row_ptr) {
    int64_t row = first_row_ptr;
    int64_t last = 0;
    while (row) {
        last = row;
        row = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
    }
    return last;
}

/* MVCC: Count visible rows in a table for a snapshot.
 * Used by SELECT COUNT(*) etc. */
int64_t ndb_mvcc_count_visible(int64_t first_row_ptr, int64_t snapshot_id) {
    int64_t count = 0;
    int64_t row = first_row_ptr;
    while (row) {
        if (ndb_mvcc_is_visible(row, snapshot_id)) count++;
        row = *(int64_t*)((char*)(intptr_t)row + NDB_ROW_NEXT_OFF);
    }
    return count;
}

/* ===========================================================================
 * internal-ref r3: ResultSet freelist for empty (num_rows=0, num_cols=0) sets.
 *
 * INSERT/UPDATE/DELETE via the C fast-path allocate an empty ResultSet per
 * call (exec_alloc_resultset(0,0) → calloc 88B) which the caller frees on
 * the next execute. That calloc/free churn showed up in the INSERT-simple
 * profile. Pool ONLY the empty sets: they own no sub-allocations, so
 * recycling is just a pointer swap plus field reset.
 *
 * Protocol (see noodledb_sql_executor.nc ndb_rs_acquire_empty / rs_release):
 *   - alloc side: if pool non-empty, pop and reset fields; else calloc
 *   - free side:  empty set (all three array fields null) → push to pool
 *                 (cap 64); anything with data → normal free path
 *   - single-threaded same as the rest of NDB's globals (g_triggers etc.)
 * =========================================================================== */
#define RS_POOL_CAP 64
static int64_t g_rs_pool[RS_POOL_CAP];
static int64_t g_rs_pool_count = 0;

/* Reset the 10 ResultSet fields to the canonical empty state.
 * ResultSet layout (noodledb_sql_executor.nc):
 *   data(0) num_rows(8) num_columns(16) column_names(24) column_name_lens(32)
 *   column_types(40) affected_rows(48) last_insert_rowid(56) error(64) error_msg(72) */
/* Reset the ResultSet fields to the canonical empty state.
 * ResultSet layout (noodledb_sql_executor.nc):
 *   data(0) num_rows(8) num_columns(16) column_names(24) column_name_lens(32)
 *   column_types(40) affected_rows(48) last_insert_rowid(56) error(64) error_msg(72)
 *   null_masks(80) — internal-ref follow-up, index 10 */
void ndb_rs_pool_reset(int64_t rs) {
    int64_t* f = (int64_t*)(intptr_t)rs;
    f[0] = 0;   /* data */
    f[1] = 0;   /* num_rows */
    f[2] = 0;   /* num_columns */
    f[3] = 0;   /* column_names */
    f[4] = 0;   /* column_name_lens */
    f[5] = 0;   /* column_types */
    f[6] = 0;   /* affected_rows */
    f[7] = 0;   /* last_insert_rowid */
    f[8] = 0;   /* error */
    f[9] = 0;   /* error_msg — set to "no error" by the NC side */
    f[10] = 0;  /* null_masks */
    f[11] = 0;  /* column_scales — internal-ref; pooled empty sets never own one */
}

/* Acquire an empty ResultSet from the pool (0 if pool empty). */
int64_t ndb_rs_pool_acquire(void) {
    if (g_rs_pool_count <= 0) return 0;
    int64_t rs = g_rs_pool[--g_rs_pool_count];
    ndb_rs_pool_reset(rs);
    return rs;
}

/* Release: returns 1 if the set was pooled, 0 if the caller must free it. */
int64_t ndb_rs_pool_release(int64_t rs) {
    if (rs == 0) return 0;
    if (g_rs_pool_count >= RS_POOL_CAP) return 0;
    int64_t* f = (int64_t*)(intptr_t)rs;
    /* Only pool truly empty sets — no owned arrays. */
    if (f[0] != 0 || f[3] != 0 || f[4] != 0 || f[5] != 0) return 0;
    g_rs_pool[g_rs_pool_count++] = rs;
    return 1;
}

/* -- internal-ref b6: small-resultset pool ---------------------------------
 * Kleine niet-lege resultsets (SELECT/UPDATE/DELETE resultaten met
 * <=64 rows) worden per statement calloc'd + free'd — de alloc-churn
 * profilering (24aug) toonde dit als tweede kostenpost op het miss-pad.
 * We hergebruiken complete kleine sets: struct + alle vaste arrays
 * blijven één blok. Strategie: aparte pool van kleine sets mét data,
 * gecategoriseerd op num_rows. Bij acquire: pool-pop + velden resetten
 * (arrays blijven gereserved; executor zet zelf de waarden). Cap op
 * rows*cols zodat de arrays groot genoeg zijn.
 * MVCC/ASOF: die paden gebruiken grotere sets of maken kopieën die
 * langer leven — de size-grens (<=64 rows) en het feit dat de executor
 * sets altijd na consumeren bevrijdt, maakt de pool veilig zolang
 * alleen exec_alloc_resultset-pads hem raken. Lijst-vrijgave blijft
 * via ndb_rs_free_pooled. */
#define RS_SPOOL_MAX 32
static int64_t g_rs_spool[RS_SPOOL_MAX];       /* rs pointers */
static int64_t g_rs_spool_cap[RS_SPOOL_MAX];   /* data-cells capaciteit */
static int64_t g_rs_spool_cols[RS_SPOOL_MAX];  /* kolom-array capaciteit */
static int      g_rs_spool_n = 0;

/* Reset velden, arrays blijven staan (cap >= nodig). error_msg zet de
 * NC-kant ("no error"); hier alleen tellers/pointers null-en wat de
 * executor zelf niet overschrijft: null_masks data moet door de caller
 * ge-zeroed worden bij hergebruik. */
void ndb_rs_spool_reset(int64_t rs) {
    int64_t* f = (int64_t*)(intptr_t)rs;
    f[1] = 0;  f[2] = 0;          /* num_rows, num_columns  */
    f[6] = 0;  f[7] = 0;          /* affected, last_rowid   */
    f[8] = 0;                     /* error                  */
}

/* internal-ref: een spool-set waarvan de arrays (data/null_masks) zijn
 * vrijgegeven is onbruikbaar — bevrijdt de struct en laat de executor
 * naar het verse alloc-pad vallen. */
void ndb_rs_spool_invalidate(int64_t rs) {
    if (rs == 0) return;
    ndb7_free(rs);   /* internal-ref: rs kan een SC-pool-slot zijn */
}

int64_t ndb_rs_spool_acquire(int64_t cells, int64_t cols) {
    if (g_rs_spool_n <= 0 || cells <= 0 || cols <= 0) return 0;
    for (int i = 0; i < g_rs_spool_n; i++) {
        if (g_rs_spool_cap[i] >= cells && g_rs_spool_cols[i] >= cols) {
            int64_t rs = g_rs_spool[i];
            g_rs_spool[i] = g_rs_spool[g_rs_spool_n - 1];
            g_rs_spool_cap[i] = g_rs_spool_cap[g_rs_spool_n - 1];
            g_rs_spool_cols[i] = g_rs_spool_cols[g_rs_spool_n - 1];
            g_rs_spool_n--;
            ndb_rs_spool_reset(rs);
            return rs;
        }
    }
    return 0;
}

/* Release een kleine set mét data naar de spool. Caller (NC) heeft de
 * TEXT-string-eigenaren al bevrijd (ndb_free_resultset-pad); de arrays
 * zelf (flat int64) zijn veilig te hergebruiken. 1 = gepoold. */
int64_t ndb_rs_spool_release(int64_t rs) {
    if (rs == 0 || g_rs_spool_n >= RS_SPOOL_MAX) return 0;
    int64_t* f = (int64_t*)(intptr_t)rs;
    int64_t rows = f[1], cols = f[2];
    if (rows < 0 || cols < 0) return 0;
    if (rows == 0 || cols == 0) return 0;      /* lege sets: rs_pool   */
    if (rows > 64) return 0;                   /* grote sets: malloc   */
    int64_t cells = rows * cols;
    if (cells <= 0) return 0;
    g_rs_spool[g_rs_spool_n] = rs;
    g_rs_spool_cap[g_rs_spool_n] = cells;
    g_rs_spool_cols[g_rs_spool_n] = cols;
    g_rs_spool_n++;
    return 1;
}

/* internal-ref r3: free-list aware ResultSet release. Called from the NC side
 * (ndb_free_resultset) instead of the unconditional noodle_free. */
void ndb_rs_free_pooled(int64_t rs) {
    if (rs == 0) return;
    if (ndb_rs_pool_release(rs) == 1) return;  /* pooled — keep for reuse */
    /* internal-ref b6: kleine sets mét data -> small-pool */
    if (ndb_rs_spool_release(rs) == 1) return;
    /* Not poolable — free owned arrays then the struct itself.
     * Same layout as ndb_free_resultset in the executor module. */
    int64_t* f = (int64_t*)(intptr_t)rs;
    if (f[3] != 0) noodle_free(f[3]);   /* column_names */
    if (f[4] != 0) noodle_free(f[4]);   /* column_name_lens */
    if (f[5] != 0) noodle_free(f[5]);   /* column_types */
    if (f[0] != 0) noodle_free(f[0]);   /* data */
    if (f[10] != 0) noodle_free(f[10]); /* null_masks — internal-ref follow-up */
    if (f[11] != 0) noodle_free(f[11]); /* column_scales — internal-ref */
    ndb7_free(rs);   /* internal-ref: rs kan een SC-pool-slot zijn */
}

/* ============================================================
 * internal-ref FASE 3: NoodleNet TCP transport primitives
 * Echte POSIX-socket laag voor cross-process replication transport.
 * Alle functies returnen int64 handles/-1 fout, geen exceptions.
 * Blocking met SO_RCVTIMEO (default 3000 ms) — server accept-loop
 * draait in eigen thread zodat de NC main-thread nooit blokkeert.
 * ============================================================ */
#include <sys/socket.h>
#include <sys/types.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <fcntl.h>
#include <errno.h>
#include <pthread.h>
#include <unistd.h>

static int g_ndb_tcp_default_timeout_ms = 3000;

/* Bind+listen op poort; return fd of -1 */
int64_t ndb_tcp_listen_impl(int64_t port) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) return -1;
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons((uint16_t)port);
    if (bind(s, (struct sockaddr*)&addr, sizeof(addr)) < 0) { close(s); return -1; }
    if (listen(s, 16) < 0) { close(s); return -1; }
    return s;
}

/* Accept op listening fd; return client fd of -1 (timeout/fout) */
int64_t ndb_tcp_accept_impl(int64_t listen_fd) {
    struct sockaddr_in peer;
    socklen_t plen = sizeof(peer);
    int c = accept((int)listen_fd, (struct sockaddr*)&peer, &plen);
    if (c < 0) return -1;
    int one = 1;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct timeval tv;
    tv.tv_sec = g_ndb_tcp_default_timeout_ms / 1000;
    tv.tv_usec = (g_ndb_tcp_default_timeout_ms % 1000) * 1000;
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    return c;
}

/* Connect naar host:port. Host is int8* string pointer. */
int64_t ndb_tcp_connect_impl(int64_t host_ptr, int64_t port) {
    const char* host = (const char*)(intptr_t)host_ptr;
    int s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) return -1;
    struct hostent* he = gethostbyname(host);
    if (!he) { close(s); return -1; }
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    memcpy(&addr.sin_addr, he->h_addr_list[0], he->h_length);
    if (connect(s, (struct sockaddr*)&addr, sizeof(addr)) < 0) { close(s); return -1; }
    int one = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct timeval tv;
    tv.tv_sec = g_ndb_tcp_default_timeout_ms / 1000;
    tv.tv_usec = (g_ndb_tcp_default_timeout_ms % 1000) * 1000;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    return s;
}

/* Stuur buffer; return aantal bytes of -1 */
int64_t ndb_tcp_send_impl(int64_t fd, int64_t buf, int64_t len) {
    const char* p = (const char*)(intptr_t)buf;
    int64_t sent = 0;
    while (sent < len) {
        ssize_t n = send((int)fd, p + sent, (size_t)(len - sent), 0);
        if (n <= 0) return -1;
        sent += n;
    }
    return sent;
}

/* Ontvang exact len bytes; return len of -1 (timeout/EOF) */
int64_t ndb_tcp_recv_impl(int64_t fd, int64_t buf, int64_t len) {
    char* p = (char*)(intptr_t)buf;
    int64_t got = 0;
    while (got < len) {
        ssize_t n = recv((int)fd, p + got, (size_t)(len - got), 0);
        if (n <= 0) return -1;
        got += n;
    }
    return got;
}

/* Close fd */
int64_t ndb_tcp_close_impl(int64_t fd) {
    close((int)fd);
    return 0;
}

/* Standaard timeout zetten (invloed op nieuwe connects/accepts) */
int64_t ndb_tcp_set_timeout_impl(int64_t ms) {
    if (ms < 100) ms = 100;
    if (ms > 60000) ms = 60000;
    g_ndb_tcp_default_timeout_ms = (int)ms;
    return 0;
}

/* internal-ref: non-blocking accept (SOCKET_NONBLOCK) voor event-loop servers.
 * Bewezen 22sep (accept_probe): macOS accept() negeert SO_RCVTIMEO op
 * listen-sockets (blokkeert oneindig), dus een tick-loop kan de blocking
 * variant niet gebruiken. Return fd of -1 (geen pending connectie). */
int64_t ndb_tcp_accept_nonblock_impl(int64_t listen_fd) {
    int c = accept((int)listen_fd, NULL, NULL);
    if (c < 0) return -1;
    int one = 1;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct timeval tv;
    tv.tv_sec = g_ndb_tcp_default_timeout_ms / 1000;
    tv.tv_usec = (g_ndb_tcp_default_timeout_ms % 1000) * 1000;
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    return c;
}

/* internal-ref: listener-wachtrij legen via select() met gegeven timeout-ms
 * (0 = puur non-blocking poll). Return 1 = pending connectie(s),
 * 0 = timeout zonder connectie, -1 = fout/listen_fd ongeldig. */
int64_t ndb_tcp_select_read_impl(int64_t listen_fd, int64_t timeout_ms) {
    if (listen_fd < 0) return -1;
    fd_set rfds;
    struct timeval tv;
    FD_ZERO(&rfds);
    FD_SET((int)listen_fd, &rfds);
    tv.tv_sec = timeout_ms / 1000;
    tv.tv_usec = (timeout_ms % 1000) * 1000;
    int r = select((int)listen_fd + 1, &rfds, NULL, NULL, &tv);
    if (r > 0) return 1;
    if (r == 0) return 0;
    return -1;
}

/* =========================================================================
 * internal-ref (re-soak): _nc_fcmp_i — float-compare runtime helper.
 * nc_to_nir.py emitted voor ELKE float-vergelijking in NC een CallInst naar
 * dit symbool (bijv. `div != 0.0` in sql_mant_to_real, noodledb_sql_parser.nc).
 * Voorheen resolveerde de dylib dit via de auto-stub (returnt 0 = altijd
 * "false"): op macOS stil fout gedrag, op Linux faalde dlopen met
 * "undefined symbol: _nc_fcmp_i" (ELF -shared laat de ref pas bij dlopen
 * falen). Implementatie overgenomen uit nc_runtime_min.c (dezelfde
 * bit-exacte semantiek: op 0===,1=!=,2=<,3=>,4=<=,5=>=).
 * ========================================================================= */
int64_t _nc_fcmp_i(int64_t op, int64_t a, int64_t b) {
    union { double d; int64_t i; } ua, ub;
    ua.i = a; ub.i = b;
    double da = ua.d, db = ub.d;
    switch (op) {
        case 0: return da == db ? 1 : 0;
        case 1: return da != db ? 1 : 0;
        case 2: return da <  db ? 1 : 0;
        case 3: return da >  db ? 1 : 0;
        case 4: return da <= db ? 1 : 0;
        case 5: return da >= db ? 1 : 0;
        default: return 0;
    }
}

/* =========================================================================
 * internal-ref-3: ndb_now_stamp — now()/current_timestamp scalar SQL-functie.
 * Bouwt "YYYY-MM-DD HH:MM:SS" (lokale tijd, malloc'd + NUL-terminated) en
 * retourneert de pointer als int64. Zelfde lifecycle-conventie als
 * ndb_int_to_str: de string blijft leven tot de volgende GC/free-cyclus;
 * pg_wire rendert TEXT via de pointer + SQL_TYPE_TEXT. Voorheen viel
 * now() door naar de "unknown function -> return 0"-fallback en zag een
 * prospect stil "0" i.p.v. een timestamp. PG's now() geeft timestamptz
 * met tijdzone-suffix; voor de demo-endpoint-doeleinden is lokale tijd
 * zonder tz-suffix voldoende en minder verrassend.
 * ========================================================================= */
int64_t ndb_now_stamp(void) {
    time_t t = time(NULL);
    struct tm tmv;
    localtime_r(&t, &tmv);
    /* internal-ref: PG-pariteit — now()::text rendert als
     * "YYYY-MM-DD HH:MM:SS.microseconds+TZ" (29 chars, Europe/Amsterdam
     * zomer = +02). Voorheen 19 chars zonder micros/tz: de stamp was
     * intern consistent, maar repro 9 (SELECT now()::text) week af van
     * het PG-orakel. gettimeofday levert micros; tz-offset via
     * tm_gmtoff (glibc/BSD-extensie, aanwezig op macOS/Linux). */
    struct timeval tv;
    gettimeofday(&tv, NULL);
    long tzh = tmv.tm_gmtoff / 3600;
    long tzm = (tmv.tm_gmtoff % 3600) / 60;
    if (tzm < 0) tzm = -tzm;
    char *buf = (char *)malloc(32);  /* 29 chars + NUL */
    if (buf == NULL) return 0;
    /* PG rendert hele-uren-tz als "+02" (29 chars) en halve uren als
     * "+05:30" — spiegel dit (pg_format_tz-gedrag). */
    if (tzm == 0) {
        snprintf(buf, 32, "%04d-%02d-%02d %02d:%02d:%02d.%06ld%+03ld",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec,
                 (long)(tv.tv_usec), tzh);
    } else {
        snprintf(buf, 32, "%04d-%02d-%02d %02d:%02d:%02d.%06ld%+03ld:%02ld",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec,
                 (long)(tv.tv_usec), tzh, tzm);
    }
    return (int64_t)buf;
}

/* =========================================================================
 * internal-ref: ndb_uuid4_str — DEFAULT gen_random_uuid() kolom-default.
 * Genereert een UUIDv4-string "8-4-4-4-12" (36 chars, NUL-terminated,
 * malloc'd) en retourneert de pointer als int64. Zelfde lifecycle als
 * ndb_now_stamp: de aanroeper (INSERT-default-init) dupt niets — elke
 * call levert een verse string die de rij zelf bezit (via
 * ndb_strdup_if_text bij ndb_insert_row, zoals elke TEXT-cel).
 * RNG: splitmix64 op een monotone teller ^ clock ^ pid — voldoende
 * entropie voor schema-import doeleinden (PG's gen_random_uuid is
 * crypto-sterk; NDB claimt dat hier niet — zie ticket-notitie).
 * ========================================================================= */
static uint64_t ndb_uuid_rng_state = 0;
static uint64_t ndb_uuid_splitmix64(uint64_t *s) {
    uint64_t z = (*s += 0x9E3779B97F4A7C15ULL);
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
}
int64_t ndb_uuid4_str(void) {
    static uint64_t counter = 0;
    if (ndb_uuid_rng_state == 0) {
        ndb_uuid_rng_state = (uint64_t)time(NULL);
        ndb_uuid_rng_state ^= (uint64_t)getpid() << 32;
        ndb_uuid_rng_state ^= (uint64_t)(intptr_t)&counter;
    }
    counter++;
    uint64_t a = ndb_uuid_splitmix64(&ndb_uuid_rng_state);
    uint64_t b = ndb_uuid_splitmix64(&ndb_uuid_rng_state);
    /* version 4 in het hoge nibble van groep 3, variant RFC4122 in groep 4 */
    b = (b & 0xFFFFFFFFFFFFFFFFULL) | (4ULL << 60);
    char *buf = (char *)malloc(37);
    if (buf == NULL) return 0;
    static const char hex[] = "0123456789abcdef";
    unsigned char raw[16];
    for (int i = 0; i < 8; i++) raw[i] = (unsigned char)(a >> (56 - i * 8));
    for (int i = 0; i < 8; i++) raw[8 + i] = (unsigned char)(b >> (56 - i * 8));
    raw[6] = (raw[6] & 0x0F) | 0x40;  /* version 4 */
    raw[8] = (raw[8] & 0x3F) | 0x80;  /* variant 10x */
    int p = 0;
    for (int i = 0; i < 16; i++) {
        if (i == 4 || i == 6 || i == 8 || i == 10) buf[p++] = '-';
        buf[p++] = hex[raw[i] >> 4];
        buf[p++] = hex[raw[i] & 0xF];
    }
    buf[36] = '\0';
    return (int64_t)(intptr_t)buf;
}

/* =========================================================================
 * internal-ref: date/time-familie — epoch-gebaseerde helpers.
 * now() rendert als TEXT-stamp "YYYY-MM-DD HH:MM:SS" (ndb_now_stamp).
 * extract()/date_trunc()/now()±interval/vergelijkingen werken intern via
 * epoch-seconden (timegm, UTC-veldinterpretatie — geen DST-gaten omdat
 * de stamp zelf lokaal is en we veld-wijs interpreteren i.p.v. heen-en-
 * weer te converteren).
 * Levert: stamp -> struct tm (veld-wijs, sscanf-loos, strict formaat).
 * Retourneert 0 bij ongeldig formaat (geen crash, 42xxx-klasse fouten
 * blijven executor-verantwoordelijkheid).
 * ========================================================================= */
static int ndb_stamp_to_tm(int64_t sptr, int64_t slen, struct tm *out) {
    if (sptr == 0 || out == NULL) return 0;
    const unsigned char *s = (const unsigned char *)sptr;
    /* minimum "YYYY-MM-DD HH:MM:SS" = 19 chars; datum-only (10) ook ok */
    if (slen < 10) return 0;
    int y = 0, mo = 0, d = 0, h = 0, mi = 0, sec = 0;
    int nread = 0;
    for (int i = 0; i < 4; i++) {
        if (s[i] < '0' || s[i] > '9') return 0;
        y = y * 10 + (s[i] - '0');
    }
    if (s[4] != '-') return 0;
    for (int i = 5; i < 7; i++) {
        if (s[i] < '0' || s[i] > '9') return 0;
        mo = mo * 10 + (s[i] - '0');
    }
    if (s[7] != '-') return 0;
    for (int i = 8; i < 10; i++) {
        if (s[i] < '0' || s[i] > '9') return 0;
        d = d * 10 + (s[i] - '0');
    }
    nread = 10;
    if (slen >= 19 && s[10] == ' ') {
        for (int i = 11; i < 13; i++) {
            if (s[i] < '0' || s[i] > '9') return 0;
            h = h * 10 + (s[i] - '0');
        }
        if (s[13] != ':') return 0;
        for (int i = 14; i < 16; i++) {
            if (s[i] < '0' || s[i] > '9') return 0;
            mi = mi * 10 + (s[i] - '0');
        }
        if (s[16] != ':') return 0;
        for (int i = 17; i < 19; i++) {
            if (s[i] < '0' || s[i] > '9') return 0;
            sec = sec * 10 + (s[i] - '0');
        }
        nread = 19;
    }
    (void)nread;
    /* internal-ref: alles na positie 19 (".ffffff+TZ" van het PG-vormige
     * now()-stamp) wordt bewust genegeerd — datum/tijd zit in de eerste
     * 19 posities; micros/tz vallen buiten de seconde-nauwkeurigheid. */
    if (mo < 1 || mo > 12) return 0;
    if (d < 1 || d > 31) return 0;
    if (h > 23 || mi > 59 || sec > 60) return 0;
    memset(out, 0, sizeof(*out));
    out->tm_year = y - 1900;
    out->tm_mon = mo - 1;
    out->tm_mday = d;
    out->tm_hour = h;
    out->tm_min = mi;
    out->tm_sec = sec;
    return 1;
}

/* internal-ref: stamp-pointer -> epoch-seconden (0 = ongeldig formaat).
 * Veld-wijze interpretatie via timegm (UTC) zodat 25*3600 sec aftrekken
 * exact één dag minus één uur oplevert — geen DST-sprongen. */
int64_t ndb_dt_to_epoch(int64_t sptr, int64_t slen) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return 0;
    time_t ep = timegm(&tmv);
    if (ep == (time_t)-1) return 0;
    return (int64_t)ep;
}

/* internal-ref: epoch-seconden -> stamp "YYYY-MM-DD HH:MM:SS" (malloc).
 * Zelfde conventie als ndb_now_stamp ( lokale-tijd weergave zonder tz). */
int64_t ndb_dt_from_epoch(int64_t epoch) {
    time_t t = (time_t)epoch;
    struct tm tmv;
    gmtime_r(&t, &tmv);
    char *buf = (char *)malloc(20);
    if (buf == NULL) return 0;
    snprintf(buf, 20, "%04d-%02d-%02d %02d:%02d:%02d",
             tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
             tmv.tm_hour, tmv.tm_min, tmv.tm_sec);
    return (int64_t)buf;
}

/* =========================================================================
 * internal-ref: ndb657_to_timestamp_tz — to_timestamp(epoch) PG-render.
 * PG rendert timestamptz in de sessie-TimeZone (oracle demo-db draait
 * Europe/Amsterdam): "2026-01-01 01:00:00+01". Lokale tijd + tz-offset
 * uit localtime_r/tm_gmtoff (internal-ref-patroon), GEEN micro's (PG laat
 * die weg als .000000 zou zijn — hele-seconden epoch). Hele uren als
 * "+01", halve uren als "+05:30" (pg_format_tz-gedrag).   */
int64_t ndb657_to_timestamp_tz(int64_t epoch) {
    time_t t = (time_t)epoch;
    struct tm tmv;
    localtime_r(&t, &tmv);
    long tzh = tmv.tm_gmtoff / 3600;
    long tzm = (tmv.tm_gmtoff % 3600) / 60;
    if (tzm < 0) tzm = -tzm;
    char *buf = (char *)malloc(32);
    if (buf == NULL) return 0;
    if (tzm == 0) {
        snprintf(buf, 32, "%04d-%02d-%02d %02d:%02d:%02d%+03ld",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec, tzh);
    } else {
        snprintf(buf, 32, "%04d-%02d-%02d %02d:%02d:%02d%+03ld:%02ld",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec, tzh, tzm);
    }
    return (int64_t)buf;
}


/* internal-ref: extract(field from stamp). field: 1=year 2=month 3=day
 * 4=hour 5=minute 6=second (mapping in de NC-parser). Ongeldig
 * formaat -> LONG_MIN-achtige sentinel? Nee: 0 terug + executor
 * beslist (PG geeft een echte fout op ongeldige ts; het Sweep-probe
 * gebruikt alleen now() die altijd geldig is). */
int64_t ndb_dt_extract(int64_t sptr, int64_t slen, int64_t field) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return -32768;
    switch (field) {
    case 1: return tmv.tm_year + 1900;
    case 2: return tmv.tm_mon + 1;
    case 3: return tmv.tm_mday;
    case 4: return tmv.tm_hour;
    case 5: return tmv.tm_min;
    case 6: return tmv.tm_sec;
    default: return -32768;
    }
}

/* internal-ref: extract-veld-uitbreiding. PG-extract-velden die geen kale
 * tm-component zijn (orakel :54330 PG18.1). Retour = f64-BITS in een
 * int64-slot (internal-ref-conventie; executor zet coltype numeric en de
 * wire rendert met dscale). 0xFFFFFFFFFFFFFFFF = intern falen.
 * Veldcodes (parser): 1=year 2=month 3=day 4=hour 5=minute 6=second
 * 7=epoch 8=millennium 9=century 10=decade 11=quarter 12=week 13=dow
 * 14=doy 15=julian 16=isodow 17=microseconds 18=milliseconds 19=isoyear.
 * epoch-semantiek: plain stamp = tz-naief -> as-UTC (orakel: extract
 * (epoch from timestamp '2026-09-03 12:34:56') = 1788438896.000000,
 * géén lokale verschuiving); stamp mét expliciete tz-suffix (+02) wordt
 * met die offset naar UTC genormaliseerd (orakel timestamptz-probe). */
#define NDB729_FAIL ((int64_t)0xFFFFFFFFFFFFFFFF)

/* fractie-micro's uit ".ffffff" vóór evt. tz-suffix (0 als afwezig) */
static long ndb729_frac_us(const char *s, int64_t slen, int *nd_out) {
    long us = 0; int nd = 0;
    if (nd_out) *nd_out = 0;
    if (slen > 20 && s[19] == '.') {
        for (int i = 20; i < (int)slen && s[i] >= '0' && s[i] <= '9'; i++) {
            if (nd < 6) { us = us * 10 + (s[i] - '0'); nd++; }
        }
        while (nd < 6) { us *= 10; nd++; }
    }
    if (nd_out) *nd_out = nd;
    return us;
}

/* tz-offset in seconden uit "+HH[:MM]"-suffix na pos 19 (0 = geen/UTC).
 * Hele-uren-offsets geven hele seconden terug; ook "+02" zonder minuten. */
static long ndb729_tz_off(const char *s, int64_t slen) {
    if (slen <= 20) return 0;
    for (int i = 19; i < (int)slen && i < 19 + 14; i++) {
        if (s[i] == '+' || (s[i] == '-' && i > 19)) {
            long oh = 0, om = 0;
            int nread = sscanf(s + i + 1, "%ld:%ld", &oh, &om);
            if (nread >= 1) {
                if (nread == 1) om = 0;
                long off = oh * 3600 + om * 60;
                return (s[i] == '-') ? -off : off;
            }
            return 0;
        }
        if (s[i] == 'Z') return 0;
        if (s[i] == ' ') return 0;
    }
    return 0;
}

int64_t ndb729_extract_ext(int64_t sptr, int64_t slen, int64_t field) {
    if (sptr == 0) return NDB729_FAIL;
    const char *s = (const char *)(intptr_t)sptr;
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return NDB729_FAIL;
    /* internal-ref: ndb_stamp_to_tm vult tm_wday/tm_yday NIET (memset 0) —
     * hier zelf afleiden via JDN (zelfde formule als case 15 julian).
     * wday729: zo=0..za=6 (PG dow); yday729: 1..366. */
    int wday729 = 0, yday729 = 1;
    {
        int y729 = tmv.tm_year + 1900, m729 = tmv.tm_mon + 1, d729 = tmv.tm_mday;
        long a729 = (14 - m729) / 12;
        long yy729 = y729 + 4800 - a729;
        long mm729 = m729 + 12 * a729 - 3;
        long jdn729 = d729 + (153 * mm729 + 2) / 5 + 365 * yy729
                      + yy729 / 4 - yy729 / 100 + yy729 / 400 - 32045;
        wday729 = (int)((jdn729 + 1) % 7);
        static const int mcum729[12] = {0,31,59,90,120,151,181,212,243,273,304,334};
        int leap729 = (y729 % 4 == 0 && (y729 % 100 != 0 || y729 % 400 == 0)) ? 1 : 0;
        yday729 = mcum729[tmv.tm_mon] + d729 + ((m729 > 2) ? leap729 : 0);
        (void)jdn729;
    }
    double out;
    switch (field) {
    case 1: out = (double)(tmv.tm_year + 1900); break;
    case 2: out = (double)(tmv.tm_mon + 1); break;
    case 3: out = (double)(tmv.tm_mday); break;
    case 4: out = (double)(tmv.tm_hour); break;
    case 5: out = (double)(tmv.tm_min); break;
    case 6: { /* second + fractie (orakel ts '12:34:56.789' -> 56.789) */
        long us;
        int nd;
        us = ndb729_frac_us(s, slen, &nd);
        out = (double)tmv.tm_sec + (double)us / 1e6;
        break;
    }
    case 7: { /* epoch: tz-naief as-UTC; tz-suffix -> normaliseren */
        time_t ep = timegm(&tmv);
        if (ep == (time_t)-1) return NDB729_FAIL;
        long us; int nd;
        us = ndb729_frac_us(s, slen, &nd);
        out = (double)ep - (double)ndb729_tz_off(s, slen)
              + (double)us / 1e6;
        break;
    }
    case 8:  /* millennium: PG (year-1)/1000 + 1 */
        out = (double)(((tmv.tm_year + 1900 - 1) / 1000) + 1); break;
    case 9:  /* century: PG (year-1)/100 + 1 */
        out = (double)(((tmv.tm_year + 1900 - 1) / 100) + 1); break;
    case 10: /* decade: PG year/10 */
        out = (double)((tmv.tm_year + 1900) / 10); break;
    case 11: /* quarter */
        out = (double)(tmv.tm_mon / 3 + 1); break;
    case 12: { /* week: ISO 8601 — week van de week-donderdag
        * (PostgreSQL date2isoweek-equivalent): normaliseer donderdag-
        * doy naar het ISO-jaar, week = (thudoy - 4)/7 + 1. Donderdags
        * liggen op doy == 4 (mod 7) gerekend vanaf week-1-maandag. */
        int isowd729 = (wday729 == 0) ? 7 : wday729;
        int y729w = tmv.tm_year + 1900;
        int thudoy729 = yday729 + (4 - isowd729);
        if (thudoy729 < 1) {
            int py729w = y729w - 1;
            int pl729 = (py729w % 4 == 0 && (py729w % 100 != 0 || py729w % 400 == 0)) ? 1 : 0;
            thudoy729 += pl729 ? 366 : 365;
        } else {
            int l729w = (y729w % 4 == 0 && (y729w % 100 != 0 || y729w % 400 == 0)) ? 1 : 0;
            int ydays729w = l729w ? 366 : 365;
            if (thudoy729 > ydays729w) { thudoy729 -= ydays729w; }
        }
        /* week-1-donderdag ligt op doy 1..7; donderdags op doy == 1 (mod 7)
         * vanaf de week-1-maandag — orakel: 2026-12-28 (do doy 365) -> 53,
         * 2026-01-01 -> 1, 2027-01-01 (vr) -> 53. */
        out = (double)((thudoy729 - 1) / 7 + 1);
        break;
    }
    case 13: /* dow: PG zo=0..za=6 */
        out = (double)wday729; break;
    case 14: /* doy */
        out = (double)yday729; break;
    case 15: { /* julian: Gregoriaanse JDN op de datum (orakel: 2461287) */
        long a = (14 - (tmv.tm_mon + 1)) / 12;
        long y = tmv.tm_year + 1900 + 4800 - a;
        long m = tmv.tm_mon + 1 + 12 * a - 3;
        long jdn = tmv.tm_mday + (153 * m + 2) / 5 + 365 * y
                   + y / 4 - y / 100 + y / 400 - 32045;
        out = (double)jdn;
        break;
    }
    case 16: /* isodow: ma=1..zo=7 */
        out = (double)((wday729 == 0) ? 7 : wday729); break;
    case 17: { /* microseconds: PG = (sec + frac) * 1e6 — orakel
              * '12:34:56.789' -> 56789000 ('sec' zit erin, vgl. PG
              * docs: seconds field, including fractional parts,
              * multiplied by 1,000,000) */
        long us; int nd;
        us = ndb729_frac_us(s, slen, &nd);
        out = (double)tmv.tm_sec * 1000000.0 + (double)us;
        break;
    }
    case 18: { /* milliseconds: sec*1000 + frac-ms
                * (orakel interval '90 sec' -> 30000.000) */
        long us; int nd;
        us = ndb729_frac_us(s, slen, &nd);
        out = (double)tmv.tm_sec * 1000.0 + (double)(us / 1000);
        break;
    }
    case 19: { /* isoyear: ISO-jaar = jaar van de week-donderdag.
        * Donderdag = datum + (4 - isowd). Met weeknummer w zoals in
        * case 12: w==1 maar datum valt eind december -> volgend jaar;
        * w==53-but-actually-w1 (PG: 29-31 dec in w1) -> volgend jaar;
        * w<1 begin januari -> vorig jaar. Gelijk aan: iso-jaar van de
        * donderdag-berekening. */
        int isowd729b = (wday729 == 0) ? 7 : wday729;
        int y729b = tmv.tm_year + 1900;
        int doy729b = yday729;
        /* donderdag van deze ISO-week */
        int thudoy729 = doy729b + (4 - isowd729b);
        int isoy729 = y729b;
        if (thudoy729 < 1) {
            isoy729 = y729b - 1;
            int pleap729b = (isoy729 % 4 == 0 && (isoy729 % 100 != 0 || isoy729 % 400 == 0)) ? 1 : 0;
            thudoy729 += pleap729b ? 366 : 365;
        } else {
            int leap729b = (y729b % 4 == 0 && (y729b % 100 != 0 || y729b % 400 == 0)) ? 1 : 0;
            int ydays729 = leap729b ? 366 : 365;
            if (thudoy729 > ydays729) {
                isoy729 = y729b + 1;
                thudoy729 -= ydays729;
            }
        }
        (void)thudoy729;
        out = (double)isoy729;
        break;
    }
    default:
        return NDB729_FAIL;
    }
    return ndb_d2i(out);
}

/* internal-ref: extract over INTERVAL-bron. Decompositie in PG-velden:
 * mons (uit parser side-channel), secs = residuele seconden (na aftrek
 * van het 30d-sec-equivalent van de maanden — het internal-ref compare-model
 * boekt maanden als 2592000s in het totaal). epoch = years*31557600 +
 * mons*2592000 + secs (orakel: '1 year' -> 31557600, '1 month' ->
 * 2592000). Retour f64-bits; NDB729_FAIL bij onbekend veld. */
int64_t ndb729_extract_iv(int64_t secs_total, int64_t mons, int64_t field) {
    long long mons_l = (long long)mons;
    long long residual = (long long)secs_total - mons_l * 2592000LL;
    if (residual < 0 && mons_l > 0) {
        /* totaal bevat minder dan het maand-equivalent: clamp */
        residual = 0;
    }
    long long years = mons_l / 12;
    long long mons_r = mons_l % 12;
    long long days = residual / 86400;
    long long tsec = residual % 86400;
    long long hh = tsec / 3600;
    long long mm = (tsec % 3600) / 60;
    long long ss = tsec % 60;
    double out;
    switch (field) {
    case 1: out = (double)years; break;
    case 2: out = (double)mons_r; break;
    case 3: out = (double)days; break;
    case 4: out = (double)hh; break;
    case 5: out = (double)mm; break;
    case 6: out = (double)ss; break;   /* frac bestaat niet in secs-model */
    case 7:
        out = (double)(years * 31557600LL + mons_r * 2592000LL + residual);
        break;
    case 8: out = (double)(years / 1000); break;
    case 9: out = (double)(years / 100); break;
    case 10: out = (double)(years / 10); break;
    case 11: out = (double)(mons_r / 3 + 1); break;
    case 13: case 14: case 15: case 16: case 19:
        /* kalender-velden op interval: PG weigert (0A000 unit not
         * supported for type interval) — orakel dow/doy/julian/isodow/
         * isoyear-probes. FAIL laat de executor een error geven i.p.v.
         * een stil 0. */
        return NDB729_FAIL;
    case 17: /* microseconds: PG = sec*1e6 + frac (orakel '90 sec' ->
              * 30000000; '...05' -> 5000000) */
        out = (double)(ss * 1000000LL);
        break;
    case 18: /* milliseconds: sec*1000 (orakel '90 sec' -> 30000.000) */
        out = (double)(ss * 1000LL);
        break;
    case 12: /* week: orakel-interval = floor(days/7) ('7 days'->1,
              * '6 days'->0, '20 days'->2) — géén error */
        out = (double)(days / 7);
        break;
    default:
        return NDB729_FAIL;
    }
    return ndb_d2i(out);
}

/* internal-ref: extract met µs-precisie. us_total = volledige tijd-µs (incl.
 * dag-seconden — afromen gebeurt hier): PG extract(second) = ss.ffffff,
 * extract(microseconds) = hele interval in µs (incl. dagen/maanden-30d),
 * extract(milliseconds) = ss*1000 + frac-ms (orakel :54330 28sep:
 *   interval '0.5 seconds': second=0.500000, ms=500.000, us=500000;
 *   interval '90.5 seconds': second=30.500000, ms=30500.000, us=90500000;
 *   interval '1 day 0.5 seconds': second=0.500000, us=86400500000).
 * mons blijven op het 30d-model van het oude pad (PG: extract(epoch)
 * telt mons*30d mee). */
int64_t ndb993_extract_iv_us(int64_t secs_total, int64_t mons, int64_t field,
                             int64_t usec) {
    long long mons_l = (long long)mons;
    long long residual = (long long)secs_total - mons_l * 2592000LL;
    if (residual < 0 && mons_l > 0) residual = 0;
    long long days = residual / 86400;
    /* internal-ref: signed tijd-µs (tsec en usec dragen beide het parser-
     * csign; optellen vóór abs — anders dubbel teken). PG-orakel:
     * velden van |waarde|, totaal-teken extern:
     * '-90.5s' -> minute=-1, second=-30.5; '-1.5h' -> hour=-1. */
    long long tus = (residual % 86400) * 1000000LL + (long long)usec;
    long long tsign = (tus < 0) ? -1 : 1;
    long long tus_abs = tus < 0 ? -tus : tus;
    long long hh = tus_abs / 3600000000LL;
    long long mm = (tus_abs % 3600000000LL) / 60000000LL;
    long long ss = (tus_abs % 60000000LL) / 1000000LL;
    long long frac_us = tus_abs % 1000000LL;
    long long years = mons_l / 12;
    long long mons_r = mons_l % 12;
    double out;
    switch (field) {
    case 1: out = (double)years; break;
    case 2: out = (double)mons_r; break;
    case 3: out = (double)days; break;
    case 4: out = (double)(tsign * hh); break;
    case 5: out = (double)(tsign * mm); break;
    case 6: out = (double)(tsign * ss) + (double)(tsign * frac_us) / 1000000.0; break;
    case 7: out = (double)(years * 31557600LL + mons_r * 2592000LL)
                    + (double)(residual * 1000000LL + (long long)usec) / 1000000.0; break;
    case 8: out = (double)(years / 1000); break;
    case 9: out = (double)(years / 100); break;
    case 10: out = (double)(years / 10); break;
    case 11: out = (double)(mons_r / 3 + 1); break;
    case 13: case 14: case 15: case 16: case 19:
        return NDB729_FAIL;
    case 17: /* microseconds: seconden-VELD*1e6 + frac (orakel 90.5s ->
              * 30500000; '90 sec' -> 30000000; 1d 0.5s -> 500000) */
        out = (double)(tsign * (ss * 1000000LL + frac_us));
        break;
    case 18: /* milliseconds: seconden-veld*1000 + frac-ms (orakel
              * 0.5s -> 500.000) */
        out = (double)(tsign * ss * 1000LL) + (double)(tsign * frac_us) / 1000.0;
        break;
    case 12: out = (double)(days / 7); break;
    default:
        return NDB729_FAIL;
    }
    return ndb_d2i(out);
}

/* internal-ref: side-channel rest-µs van ndb729_iv_text_parts (|.| < 1e6). */
static long long g_ndb993_parts_us = 0;
int64_t ndb993_parts_us_get(void) { return (int64_t)g_ndb993_parts_us; }

/* internal-ref: PG interval_out-tekst -> (secs, mons). Herkent de vormen
 * "N years? N mons? N days? H:MM:SS[.f]" (met 's'-pluralis, komma's).
 * Retour 1 = geparseerd (uit-params gevuld), 0 = geen interval-vorm. */
int ndb729_iv_text_parts(int64_t sptr, int64_t slen,
                         int64_t *out_secs, int64_t *out_mons) {
    if (sptr == 0 || out_secs == NULL || out_mons == NULL) return 0;
    const char *s = (const char *)(intptr_t)sptr;
    if (slen <= 0 || slen > 128) return 0;
    long long secs = 0, mons = 0;
    long long us_off = 0; /* internal-ref: frac-µs accumuleert hier (sign-per-component) */
    int i = 0;
    /* internal-ref r4: leading '-'/'+'' hoort bij de EERSTE component
     * (PG interval_in-semantiek), GEEN global negate: '-2 days
     * -02:00:00' = -180000 ( oud neg_all: -165600). */
    int lead_sign = 0;
    if (s[0] == '-') { lead_sign = -1; i = 1; }
    else if (s[0] == '+') { lead_sign = 1; i = 1; }
    int saw = 0;
    while (i < (int)slen) {
        while (i < (int)slen && (s[i] == ' ' || s[i] == ',')) i++;
        if (i >= (int)slen) break;
        /* internal-ref-restant (9sep): per-component teken. De eigen renderer
         * (ndb850_iv_addsub) produceert '1 day -02:00:00' en
         * '-1 mons -2 days' — signed tijd/day-componenten zijn geldige
         * PG interval_out-vormen. Oud: return 0 -> som-tekst onleesbaar
         * voor extract/compare (X3). */
        int csgn = 1;
        if (s[i] == '-') { csgn = -1; i++; }
        else if (s[i] == '+') { i++; }
        if (lead_sign != 0 && saw == 0) { csgn = lead_sign; }
        if (s[i] < '0' || s[i] > '9') return 0;
        long long num = 0;
        int nd = 0;
        while (i < (int)slen && s[i] >= '0' && s[i] <= '9') {
            num = num * 10 + (s[i] - '0'); i++; nd++;
        }
        if (nd > 18) return 0;
        /* tijd-vorm H:MM:SS[.ffffff] */
        if (i < (int)slen && s[i] == ':') {
            long long h = num;
            i++;
            long long mi = 0, se = 0;
            if (!(i < (int)slen && s[i] >= '0' && s[i] <= '9')) return 0;
            mi = 0;
            while (i < (int)slen && s[i] >= '0' && s[i] <= '9') { mi = mi*10 + (s[i]-'0'); i++; }
            if (!(i < (int)slen && s[i] == ':')) return 0;
            i++;
            se = 0;
            double fr = 0.0;
            while (i < (int)slen && s[i] >= '0' && s[i] <= '9') { se = se*10 + (s[i]-'0'); i++; }
            if (i < (int)slen && s[i] == '.') {
                i++;
                double scale = 0.1;
                while (i < (int)slen && s[i] >= '0' && s[i] <= '9') {
                    fr += (s[i]-'0') * scale; scale *= 0.1; i++;
                }
            }
            secs += csgn * (h * 3600 + mi * 60 + se);
            /* internal-ref: fractie exact in µs (was double-round naar hele
             * sec — '00:00:00.75' verloor 750000µs). */
            us_off += csgn * (long long)(fr * 1000000.0 + 0.5);
            saw = 1;
            continue;
        }
        /* unit-woord */
        if (i < (int)slen && s[i] == ' ') i++;
        const char *w = s + i;
        int wl = 0;
        while (i + wl < (int)slen && s[i+wl] >= 'a' && s[i+wl] <= 'z') wl++;
        if (wl == 0) return 0;
        if (wl >= 4 && strncmp(w, "year", 4) == 0) mons += csgn * num * 12;
        else if (wl >= 3 && strncmp(w, "mon", 3) == 0) mons += csgn * num;
        else if (wl >= 3 && strncmp(w, "day", 3) == 0) secs += csgn * num * 86400;
        else if (wl >= 4 && strncmp(w, "hour", 4) == 0) secs += csgn * num * 3600;
        else if (wl >= 3 && strncmp(w, "min", 3) == 0) secs += csgn * num * 60;
        else if (wl >= 3 && strncmp(w, "sec", 3) == 0) secs += csgn * num;
        else if (wl >= 4 && strncmp(w, "week", 4) == 0) secs += csgn * num * 604800;
        else return 0;
        i += wl;
        saw = 1;
    }
    if (!saw) return 0;
    /* internal-ref: frac-µs doorvoeren naar secs (int64-exact via µs-uitsplitsing;
     * oude callers bleven secs-only — compare/extract leken fracties). */
    secs += us_off / 1000000LL;
    *out_secs = (int64_t)secs;
    *out_mons = (int64_t)mons;
    /* side-channel voor µs-bewuste callers: rest-µs (|.| < 1e6) */
    g_ndb993_parts_us = us_off % 1000000LL;
    return 1;
}

/* internal-ref r5: component-parse: H:MM:SS = PUUR time-component (ook >24h:
 * '50:00:00' -> day=0,time=180000), 'N days' -> day-secs, mons -> mons.
 * Leading '-'/'+'' = teken eerste component (r4-semantiek). Retour 1 = ok. */
int ndb729_iv_text_comp(int64_t sptr, int64_t slen,
                        int64_t *out_day, int64_t *out_time, int64_t *out_mons) {
    if (sptr == 0 || !out_day || !out_time || !out_mons) return 0;
    const char *s = (const char *)(intptr_t)sptr;
    if (slen <= 0 || slen > 128) return 0;
    long long day = 0, tim = 0, mons = 0;
    long long us_off = 0; /* internal-ref: tijd-frac in µs */
    int i = 0, lead_sign = 0, saw = 0;
    if (s[0] == '-') { lead_sign = -1; i = 1; }
    else if (s[0] == '+') { lead_sign = 1; i = 1; }
    while (i < (int)slen) {
        while (i < (int)slen && (s[i] == ' ' || s[i] == ',')) i++;
        if (i >= (int)slen) break;
        int csgn = 1;
        if (s[i] == '-') { csgn = -1; i++; }
        else if (s[i] == '+') { i++; }
        if (lead_sign != 0 && saw == 0) { csgn = lead_sign; }
        if (s[i] < '0' || s[i] > '9') return 0;
        long long num = 0;
        int nd = 0;
        while (i < (int)slen && s[i] >= '0' && s[i] <= '9') {
            num = num * 10 + (s[i] - '0'); i++; nd++;
        }
        if (nd > 18) return 0;
        if (i < (int)slen && s[i] == ':') {
            long long h = num;
            i++;
            long long mi = 0, se = 0;
            if (!(i < (int)slen && s[i] >= '0' && s[i] <= '9')) return 0;
            while (i < (int)slen && s[i] >= '0' && s[i] <= '9') { mi = mi*10 + (s[i]-'0'); i++; }
            if (!(i < (int)slen && s[i] == ':')) return 0;
            i++;
            while (i < (int)slen && s[i] >= '0' && s[i] <= '9') { se = se*10 + (s[i]-'0'); i++; }
            if (i < (int)slen && s[i] == '.') {
                /* internal-ref: fractie exact in µs i.p.v. negeren */
                i++;
                double fr = 0.0, sc2 = 0.1;
                while (i < (int)slen && s[i] >= '0' && s[i] <= '9') {
                    fr += (s[i]-'0') * sc2; sc2 *= 0.1; i++;
                }
                us_off += csgn * (long long)(fr * 1000000.0 + 0.5);
            }
            tim += csgn * (h * 3600 + mi * 60 + se);
            saw = 1;
            continue;
        }
        if (i < (int)slen && s[i] == ' ') i++;
        const char *w = s + i;
        int wl = 0;
        while (i + wl < (int)slen && s[i+wl] >= 'a' && s[i+wl] <= 'z') wl++;
        if (wl == 0) return 0;
        if (wl >= 4 && strncmp(w, "year", 4) == 0) mons += csgn * num * 12;
        else if (wl >= 3 && strncmp(w, "mon", 3) == 0) mons += csgn * num;
        else if (wl >= 3 && strncmp(w, "day", 3) == 0) day += csgn * num * 86400;
        else if (wl >= 4 && strncmp(w, "hour", 4) == 0) tim += csgn * num * 3600;
        else if (wl >= 3 && strncmp(w, "min", 3) == 0) tim += csgn * num * 60;
        else if (wl >= 3 && strncmp(w, "sec", 3) == 0) tim += csgn * num;
        else if (wl >= 4 && strncmp(w, "week", 4) == 0) day += csgn * num * 604800;
        else return 0;
        i += wl;
        saw = 1;
    }
    if (!saw) return 0;
    /* internal-ref: frac-µs afboeken op de time-component (int-secs + µs-sidech.) */
    tim += us_off / 1000000LL;
    g_ndb993_parts_us = us_off % 1000000LL;
    *out_day = day; *out_time = tim; *out_mons = mons;
    return 1;
}

/* internal-ref: stamp "+ lokale tz-suffix" render (PG timestamptz_out).
 * Offset per datum via mktime/gmtime-verschil (DST-correct), hele uren
 * als "+HH", halve uren als "+HH:MM" (pg_format_tz / ndb_now_stamp-
 * gedrag). Retour = malloc-string; 0 bij falen. */
int64_t ndb729_stamp_add_tz(int64_t sptr, int64_t slen) {
    if (sptr == 0) return 0;
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return 0;
    struct tm tmp = tmv;
    tmp.tm_isdst = -1;
    time_t loc = mktime(&tmp);
    long off = 0;
    if (loc != (time_t)-1) {
        struct tm utc;
        gmtime_r(&loc, &utc);
        long wall = (long)tmp.tm_hour * 3600 + tmp.tm_min * 60 + tmp.tm_sec;
        long utcs = (long)utc.tm_hour * 3600 + utc.tm_min * 60 + utc.tm_sec;
        off = (long)(wall - utcs);
        /* daggrens-overgang (wall voor/na middernacht UTC-dag) */
        if (off > 18 * 3600) off -= 86400;
        if (off < -18 * 3600) off += 86400;
    } else {
        off = 0;
    }
    long tzh = off / 3600;
    long tzm = (off % 3600) / 60;
    if (tzm < 0) tzm = -tzm;
    const char *base = (const char *)(intptr_t)sptr;
    size_t blen = strnlen(base, (size_t)slen);
    char *buf = (char *)malloc(blen + 8);
    if (buf == NULL) return 0;
    memcpy(buf, base, blen);
    buf[blen] = '\0';
    int wr;
    if (tzm == 0) {
        wr = snprintf(buf + blen, 7, "%+03ld", tzh);
    } else {
        wr = snprintf(buf + blen, 8, "%+03ld:%02ld", tzh, tzm);
    }
    (void)wr;
    return (int64_t)(intptr_t)buf;
}

/* internal-ref: date_bin(stride-secs, ts, origin) -> stamp (malloc).
 * result = origin + floor((ts-origin)/stride)*stride (PG14+).
 * Sec-gebaseerde strides; maand-strides worden in NC afgewezen. */
int64_t ndb_dt_bin(int64_t sptr_ts, int64_t slen_ts,
                   int64_t sptr_org, int64_t slen_org,
                   int64_t stride) {
    struct tm tmt, tmo;
    if (!ndb_stamp_to_tm(sptr_ts, slen_ts, &tmt)) return 0;
    if (!ndb_stamp_to_tm(sptr_org, slen_org, &tmo)) return 0;
    time_t ets = timegm(&tmt);
    time_t eo = timegm(&tmo);
    if (ets == (time_t)-1 || eo == (time_t)-1) return 0;
    if (stride <= 0) return 0;
    long diff = (long)ets - (long)eo;
    long n = diff / stride;              /* C-fdiv naar nul -> negatief ook ok */
    if (diff < 0 && (diff % stride) != 0) n -= 1;  /* floor-correctie */
    long res = (long)eo + n * stride;
    struct tm tr;
    gmtime_r((time_t *)&res, &tr);
    char *buf = (char *)malloc(32);
    if (buf == NULL) return 0;
    snprintf(buf, 32, "%04d-%02d-%02d %02d:%02d:%02d",
             tr.tm_year + 1900, tr.tm_mon + 1, tr.tm_mday,
             tr.tm_hour, tr.tm_min, tr.tm_sec);
    return (int64_t)(intptr_t)buf;
}

/* internal-ref: date_trunc(unit, stamp). unit: 1=year 2=month 3=day
 * 4=hour 5=minute. Rendert een verse stamp-string (malloc). */
int64_t ndb_dt_trunc(int64_t sptr, int64_t slen, int64_t unit) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return 0;
    switch (unit) {
    case 1:  /* year */
        tmv.tm_mon = 0; tmv.tm_mday = 1; tmv.tm_hour = 0; tmv.tm_min = 0; tmv.tm_sec = 0;
        break;
    case 2:  /* month */
        tmv.tm_mday = 1; tmv.tm_hour = 0; tmv.tm_min = 0; tmv.tm_sec = 0;
        break;
    case 3:  /* day */
        tmv.tm_hour = 0; tmv.tm_min = 0; tmv.tm_sec = 0;
        break;
    case 4:  /* hour */
        tmv.tm_min = 0; tmv.tm_sec = 0;
        break;
    case 5:  /* minute */
        tmv.tm_sec = 0;
        break;
    case 6:  /* second — geen velden nullen (subsec bestaat niet in stamp) */
        break;
    case 7:  /* internal-ref: quarter — kalenderkwartaal, PG sep->jul 1 */
        tmv.tm_mon = (tmv.tm_mon / 3) * 3;
        tmv.tm_mday = 1; tmv.tm_hour = 0; tmv.tm_min = 0; tmv.tm_sec = 0;
        break;
    case 8: { /* internal-ref: week — ISO-maandag (PG: donderdag -> ma 3 terug) */
        time_t epw = timegm(&tmv);
        if (epw == (time_t)-1) return 0;
        struct tm tw;
        gmtime_r(&epw, &tw);
        int back = (tw.tm_wday + 6) % 7;   /* zo->6, ma->0 */
        epw -= (time_t)back * 86400;
        gmtime_r(&epw, &tw);
        tmv = tw;
        tmv.tm_hour = 0; tmv.tm_min = 0; tmv.tm_sec = 0;
        break;
    }
    default:
        return 0;
    }
    char *buf = (char *)malloc(20);
    if (buf == NULL) return 0;
    snprintf(buf, 20, "%04d-%02d-%02d %02d:%02d:%02d",
             tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
             tmv.tm_hour, tmv.tm_min, tmv.tm_sec);
    return (int64_t)buf;
}

/* =========================================================================
 * internal-ref: current_date / date-aritmetiek helpers.
 * current_date (bare, zonder haakjes) werd door de parser als gewone
 * column-ref (AST_EXPR_COLUMN) geparset en evalueerde FROM-loos STIL
 * naar 0 (S-klasse, ticket internal-ref). De parser desugart hem nu naar
 * een FUNCTION-node; deze helpers leveren de waarde:
 *   ndb_today_stamp  — date-only stamp "YYYY-MM-DD" (lokale tijd)
 *   ndb445_date_arith — date ± int-days (op: 0=+, 1=-) -> date-stamp
 * Datum-wiskunde via timegm/gmtime_r op dag-granulariteit (zelfde
 * veld-wijze conventie als ndb_dt_to_epoch: geen DST-gaten).
 * ========================================================================= */
int64_t ndb_today_stamp(void) {
    time_t t = time(NULL);
    struct tm tmv;
    localtime_r(&t, &tmv);
    char *buf = (char *)malloc(11);  /* 10 chars + NUL */
    if (buf == NULL) return 0;
    snprintf(buf, 11, "%04d-%02d-%02d",
             tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday);
    return (int64_t)buf;
}

int64_t ndb445_date_arith(int64_t sptr, int64_t slen, int64_t days, int64_t op) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return 0;
    time_t ep = timegm(&tmv);
    if (ep == (time_t)-1) return 0;
    int64_t delta = (op == 1) ? -days : days;
    /* op dag-granulariteit werken: dagen -> seconden */
    time_t t2 = ep + (time_t)(delta * 86400);
    struct tm out;
    gmtime_r(&t2, &out);
    char *buf = (char *)malloc(11);
    if (buf == NULL) return 0;
    snprintf(buf, 11, "%04d-%02d-%02d",
             out.tm_year + 1900, out.tm_mon + 1, out.tm_mday);
    return (int64_t)buf;
}

#ifndef PRId64
#define PRId64 "lld"
#endif
/* =========================================================================
 * internal-ref: interval/age/justify PG-tekst-render. Orakel PG 18.1 :54330,
 * 2sep gemeten (elke regel orakel-bewijs):
 *   "1 day" | "2 days" | "1 mon" | "6 mons" | "1 year" | "6 years 8 mons"
 *   "1 mon 15 days" | "1 day 02:00:00" | "00:30:00" | "48:00:00"
 *   negatief: per-component teken + meervoud: "-1 days -02:00:00"
 *   mixed: "1 day -02:00:00"; fractie "02:00:00.5" (trailing zero strip)
 * age: kalender-veldgewijs; dag-borrow = dagen van de maand VÓÓR ts2's
 * maand; negatief -> swap + alle componenten negatief.
 * justify_hours: us->dagen+rest; justify_days: day->mons(30)+rest.
 * ========================================================================= */
static int ndb641_days_in_month(int y, int mo) {
    static const int dpm[13] = {31,28,31,30,31,30,31,31,30,31,30,31};
    if (mo < 1 || mo > 12) return 30;
    if (mo == 2 && ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0)) return 29;
    return dpm[mo - 1];
}

/* (mon, day, us) -> PG interval_out-tekst. Retour = lengte. */
static int ndb641_interval_text(int64_t mon, int64_t day, int64_t us,
                                char *out, int outsz) {
    int64_t years = mon / 12;
    int64_t months = mon % 12;
    int negtime = (us < 0);
    int64_t au = negtime ? -us : us;
    int64_t hh = au / 3600000000LL;
    int64_t mi = (au % 3600000000LL) / 60000000LL;
    int64_t ss = (au % 60000000LL) / 1000000LL;
    int64_t fr = au % 1000000LL;
    int n = 0;
    if (years != 0)
        n += snprintf(out + n, outsz - n, "%s%" PRId64 " year%s",
                      years < 0 ? "-" : "", years < 0 ? -years : years,
                      years == 1 ? "" : "s");
    if (months != 0) {
        if (n) out[n++] = ' ';
        n += snprintf(out + n, outsz - n, "%s%" PRId64 " mon%s",
                      months < 0 ? "-" : "", months < 0 ? -months : months,
                      months == 1 ? "" : "s");
    }

    if (day != 0) {
        if (n) out[n++] = ' ';
        n += snprintf(out + n, outsz - n, "%s%" PRId64 " day%s",
                      day < 0 ? "-" : "", day < 0 ? -day : day,
                      day == 1 ? "" : "s");
    }
    if (us != 0 || (years == 0 && months == 0 && day == 0)) {
        if (n) out[n++] = ' ';
        if (negtime) out[n++] = '-';
        n += snprintf(out + n, outsz - n, "%02" PRId64 ":%02" PRId64 ":%02" PRId64,
                      hh, mi, ss);
        if (fr) {
            char fb[9];
            int k;
            snprintf(fb, sizeof fb, "%06" PRId64, fr);
            for (k = 5; k > 0 && fb[k] == '0'; k--) {}
            fb[k + 1] = 0;
            n += snprintf(out + n, outsz - n, ".%s", fb);
            (void)k;
        }
    }
    if (n == 0) { memcpy(out, "00:00:00", 8); return 8; }
    return n;
}

/* stamp -> kalendervelden. Retour 1 = ok. */
static int ndb641_stamp_fields(int64_t sptr, int64_t slen,
                               int *y, int *mo, int *d, int *hh, int *mi, int *ss) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return 0;
    *y  = tmv.tm_year + 1900;
    *mo = tmv.tm_mon + 1;
    *d  = tmv.tm_mday;
    *hh = tmv.tm_hour;
    *mi = tmv.tm_min;
    *ss = tmv.tm_sec;
    return 1;
}

/* age(ts1, ts2) -> (mon, day, us). Veldgewijs met borrow; dag-borrow =
 * dagen van de maand vóór ts2's maand; ts1 < ts2 -> swap + neg. */
static void ndb641_age_parts(int64_t sp1, int64_t sl1,
                             int64_t sp2, int64_t sl2,
                             int64_t *mon_out, int64_t *day_out, int64_t *us_out) {
    int y1, mo1, d1, h1, mi1, s1;
    int y2, mo2, d2, h2, mi2, s2;
    int t;
    int neg = 0;
    int sec, min_, hr;
    int64_t day, mon, us;
    if (!ndb641_stamp_fields(sp1, sl1, &y1, &mo1, &d1, &h1, &mi1, &s1) ||
        !ndb641_stamp_fields(sp2, sl2, &y2, &mo2, &d2, &h2, &mi2, &s2)) {
        *mon_out = 0; *day_out =  0; *us_out = 0;
        return;
    }

    if (y1 < y2 || (y1 == y2 && mo1 < mo2) ||
        (y1 == y2 && mo1 == mo2 && d1 < d2) ||
        (y1 == y2 && mo1 == mo2 && d1 == d2 && h1 < h2) ||
        (y1 == y2 && mo1 == mo2 && d1 == d2 && h1 == h2 && mi1 < mi2) ||
        (y1 == y2 && mo1 == mo2 && d1 == d2 && h1 == h2 && mi1 == mi2 && s1 < s2)) {
        neg = 1;
        t = y1; y1 = y2; y2 = t;
        t = mo1; mo1 = mo2; mo2 = t;
        t = d1; d1 = d2; d2 = t;
        t = h1; h1 = h2; h2 = t;
        t = mi1; mi1 = mi2; mi2 = t;
        t = s1; s1 = s2; s2 = t;
    }
    sec = s1 - s2;
    min_ = mi1 - mi2;
    hr = h1 - h2;
    day = d1 - d2;
    mon = (y1 - y2) * 12 + (mo1 - mo2);
    if (sec < 0) { sec += 60; min_--; }
    if (min_ < 0) { min_ += 60; hr--; }
    if (hr < 0) { hr += 24; day--; }
    if (day < 0) {
        day += ndb641_days_in_month(y2, mo2);
        mon--;
    }
    us = ((int64_t)hr * 3600 + (int64_t)min_ * 60 + sec) * 1000000LL;
    if (neg) { mon = -mon; day = -day; us = -us; }
    *mon_out = mon; *day_out = day; *us_out = us;
}

/* justify_hours (mode 1) / justify_days (mode 2) / justify_interval (3).
 * Orakel-bewijs: (1d,-2h)->22:00:00 ; -26h->-1 days -02:00:00 ;
 * 1mon40d->2 mons 10 days ; 1mon-30d-2h->-02:00:00.
 * Uren-fold = sign-magnitude op totaal; dagen-fold = C-trunc /30. */
static void ndb641_justify_parts(int64_t mon, int64_t day, int64_t us,
                                 int64_t *mon_out, int64_t *day_out, int64_t *us_out,
                                 int do_hours, int do_days) {
    int64_t days = day;
    int64_t usecs = us;
    if (do_hours) {
        int64_t total = days * 86400000000LL + usecs;
        if (total < 0) {
            int64_t a = -total;
            days = -(a / 86400000000LL);
            usecs = -(a % 86400000000LL);
        } else {
            days = total / 86400000000LL;
            usecs = total % 86400000000LL;
        }
    }
    if (do_days) {
        mon += days / 30;
        days = days % 30;
    }
    *mon_out = mon; *day_out = days; *us_out = usecs;
}

/* GC-immune strdup voor NC-retour (zelfde lifecycle als ndb_int_to_str). */
static int64_t ndb641_strdup_ret(const char *s, int len) {
    char *p = (char *)malloc((size_t)len + 1);
    if (!p) return 0;
    memcpy(p, s, (size_t)len);
    p[len] = 0;
    return (int64_t)(intptr_t)p;
}

/* NC-bridge 1: interval-tekst uit (secs, mons) — wire-render + eval.
 * secs = int-seconden tijddeel (negatief toegestaan); mons = maanden. */
/* NC-bridge 0: veilige interval-render — onderscheid int-secs vs tekst-
 * pointer. Heuristiek: echte malloc-pointers >= 4GB + printable-ASCII
 * (ndb_looks_like_string_ptr, internal-ref-veilig); secs-ints vallen daar
 * buiten (86400 e.d.) -> bridge naar interval_text_secs. */
int64_t ndb641_interval_text_secs(int64_t secs, int64_t mons); /* fwd */
int64_t ndb641_interval_render(int64_t raw) {
    if (raw != 0 && ndb850_ptr_readable(raw) == 1) {
        return raw; /* tekst-pointer: ongewijzigd retourneren */
    }
    return ndb641_interval_text_secs(raw, 0);
}

int64_t ndb641_interval_text_secs(int64_t secs, int64_t mons) {
    char buf[64];
    int64_t d = 0;
    int64_t tsec = secs;
    int n;
    if (secs < 0) {
        int64_t a = -secs;
        d = -(a / 86400);
        tsec = -(a % 86400);
    } else if (secs > 0) {
        d = secs / 86400;
        tsec = secs % 86400;
    }
    n = ndb641_interval_text(mons, d, tsec * 1000000LL, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* NC-bridge 2: age-tekst uit twee stamps (PG age_out). */
int64_t ndb641_age_text(int64_t sp1, int64_t sl1, int64_t sp2, int64_t sl2) {
    char buf[128];
    int64_t mon, day, us;
    int n;
    ndb641_age_parts(sp1, sl1, sp2, sl2, &mon, &day, &us);
    n = ndb641_interval_text(mon, day, us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* NC-bridge 3: justify uit (secs, mons, mode: 1=hours 2=days 3=interval). */
int64_t ndb641_justify_secs(int64_t secs, int64_t mons, int64_t mode) {
    char buf[64];
    int64_t mo, dy, us;
    int64_t d = 0;
    int64_t tsec = secs;
    int n;
    if (mode == 2) {
        /* internal-ref r3: justify_days vouwt ALLÉÉN dagen->30-mons; uren
         * blijven tijddeel (orakel: justify_days('50 hours') =
         * '50:00:00', justify_days('35 days') = '1 mon 5 days').
         * Geen pre-decompositie: secs volledig als time-component. */
        ndb641_justify_parts(mons, 0, secs * 1000000LL, &mo, &dy, &us, 0, 1);
        n = ndb641_interval_text(mo, dy, us, buf, (int)sizeof buf);
        return ndb641_strdup_ret(buf, n);
    }
    if (secs < 0) {
        int64_t a = -secs;
        d = -(a / 86400);
        tsec = -(a % 86400);
    } else if (secs > 0) {
        d = secs / 86400;
        tsec = secs % 86400;
    }
    ndb641_justify_parts(mons, d, tsec * 1000000LL, &mo, &dy, &us,
                         1, mode == 3);
    n = ndb641_interval_text(mo, dy, us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* internal-ref r4: justify met ECHTE component-splitsing. PG-model:
 * interval = (mon, day, time). justify_hours: day+time -> dagen vouwen;
 * justify_days: alléén day -> 30-mons (tijd onaangeroerd);
 * justify_interval: beide. Sign-magnitude op het totaal. */
int64_t ndb641_justify_v2(int64_t day_secs, int64_t time_secs,
                          int64_t mons, int64_t mode) {
    char buf[64];
    int64_t mo = mons, dy, us;
    int64_t total = day_secs + time_secs;
    int n;
    if (mode == 2) {
        /* dagen-fold alléén: day-component -> 30-mons */
        if (day_secs < 0) {
            int64_t a = -day_secs;
            mo += -(a / (30 * 86400));
            dy = -((a % (30 * 86400)) / 86400);
        } else {
            mo += day_secs / (30 * 86400);
            dy = (day_secs % (30 * 86400)) / 86400;
        }
        us = time_secs * 1000000LL;
        n = ndb641_interval_text(mo, dy, us, buf, (int)sizeof buf);
        return ndb641_strdup_ret(buf, n);
    }
    /* mode 1 (hours) en 3 (interval): uren-fold op totaal.
     * internal-ref r5 mode 3: PG justify_interval vouwt EERST mons -> 30d
     * mee in het totaal (orakel: '1 mon -33 hours' -> '28 days 15:00:00'). */
    if (mode == 3) {
        total += mons * 30LL * 86400LL;
        mo = 0;
    }
    if (total < 0) {
        int64_t a = -total;
        dy = -(a / 86400);
        us = -(a % 86400) * 1000000LL;
    } else {
        dy = total / 86400;
        us = (total % 86400) * 1000000LL;
    }
    if (mode == 3) {
        mo += dy / 30;
        dy = dy % 30;
    }
    n = ndb641_interval_text(mo, dy, us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* ========================================================================
 * internal-ref: (s1,e1) OVERLAPS (s2,e2) — PG period-predicaat.
 * PG-semantiek (orakel :54330 truth-table 7sep): paren normaliseren
 * (start=min, end=max), daarna
 *   (s1 <= s2 && s2 < e1) || (s2 <= s1 && s1 < e2)
 * half-open intervallen; alléén exact gelijke paren (s1==s2 && e1==e2)
 * tellen als overlap (de ==-tak hieronder). Interval-operanden worden
 * door de NC-laag al naar (start, start+interval-secs) omgezet vóór
 * de call — hier komen alléén absolute (epoch-sec) grenzen binnen.
 * Retour: 1 = true, 0 = false, -1 = parse-fout (42846-achtig).
 * ======================================================================== */
int64_t ndb665_overlaps(int64_t s1, int64_t e1, int64_t s2, int64_t e2) {
    int64_t t;
    if (s1 > e1) { t = s1; s1 = e1; e1 = t; }
    if (s2 > e2) { t = s2; s2 = e2; e2 = t; }
    if (s1 == s2 && e1 == e2) return 1;
    if (s1 <= s2 && s2 < e1) return 1;
    if (s2 <= s1 && s1 < e2) return 1;
    return 0;
}

/* internal-ref A3: epoch-seconden met -1 als fout-code (0 is een legale
 * waarde: '1970-01-01'; ndb_dt_to_epoch's 0-sentinel gaf valse fouten
 * op élke date-sub met een 1970-anker). */
int64_t ndb641_stamp_epoch(int64_t sptr, int64_t slen) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return -1;
    return (int64_t)timegm(&tmv);
}

/* internal-ref A2: date-arithmetiek op epoch-niveau (geen 0-sentinel):
 * days = (ep1 - ep2) / 86400. Retour int64; -1 = parse-fout.
 * internal-ref r1114: -1-sentinel botst met pre-1970 datums — een geldige
 * epoch kan negatief zijn (1957-06-13 = -396144000) en de oude check
 * "e1 < 0 || e2 < 0" behandelde die als parse-fout -> vals 42883 via
 * de NC-dispatch. Nieuwe fout-code: INT64_MIN (timegm levert dat nooit
 * voor parsebare stamps); -1 blijft geldige afstand (1970±1 dag). */
int64_t ndb641_stamp_epoch_ex(int64_t sptr, int64_t slen) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return INT64_MIN;
    return (int64_t)timegm(&tmv);
}
int64_t ndb641_date_diff_days(int64_t sp1, int64_t sl1,
                              int64_t sp2, int64_t sl2) {
    int64_t e1 = ndb641_stamp_epoch_ex(sp1, sl1);
    int64_t e2 = ndb641_stamp_epoch_ex(sp2, sl2);
    if (e1 == INT64_MIN || e2 == INT64_MIN) return -1;
    return (e1 - e2) / 86400;
}

/* =========================================================================
 * internal-ref: timestamp ± interval met KALENDER-maanden (PG-pariteit).
 * sptr/slen = NUL-terminated stamp ("YYYY-MM-DD[ HH:MM:SS][+TZ]", eerste
 * 19 posities bindend — ndb_stamp_to_tm). mons = kalender-maand-component
 * (mag negatief; jaar×12 zit er al in), secs = tijd-gebaseerde seconden
 * (dagen/weken/fracties; mag negatief). PG-volgorde: EERST kalender-
 * maanden (met maand-eind-clamping op de doelmaand), DAN pas seconden.
 * Orakelbewijs 5sep :54330: '2026-01-31'+1 mon = '2026-02-28' (clamp),
 * '2024-02-29'+1 year = '2025-02-28', '2026-01-31'+ '1 mon 1 hour' =
 * '2026-02-28 01:00:00'. Retour: malloc'd stamp-pointer; 0 = parse-fout.
 * ========================================================================= */
/* =========================================================================
 * internal-ref: time-arithmetiek (PG-pariteit, orakel :54330 14sep).
 * TIME = stamp-tekst "HH:MM:SS" (SQL_TYPE_TIME=16). Voorheen herkende
 * géén enkele arith-dispatch de time-kant: de stamp-pointer viel door
 * naar het generieke numerieke pad -> 22003 (plus) of non-det pointer-
 * delta's (minus; garbage die per connectie verschilt).
 * Helpers (Bug #46: rekenwerk hier, NC doet alleen dispatch):
 *   ndb845_time_secs      parse "HH:MM:SS" -> int64 sec; -1 = fout
 *   ndb845_time_addsub_iv time ± interval -> time (24u wrap; alleen de
 *                         tijd-component van het interval telt — mons/
 *                         dagen schuiven een time niet uit zijn rits,
 *                         orakel: 12:00 + '1 mon' = 12:00:00)
 *   ndb845_time_diff_iv   time - time -> interval-tekst (sec-diff, mag
 *                         negatief; render '02:30:00' / '-11:00:00',
 *                         géén dag-split — beide kanten zijn zelfde dag)
 *   ndb845_date_time_add  date + time -> timestamp "YYYY-MM-DD HH:MM:SS"
 *   ndb845_stamp_time_add ts ± time -> timestamp (sec-optelling op de
 *                         epoch; neg=1 trekt de time-secs af, orakel:
 *                         2026-09-01 05:00 - time '07:00' = 2026-08-31
 *                         22:00:00)
 * Retour: malloc'd NUL-string; 0 = parse-fout (caller zet error-vlag).
 * ========================================================================= */
static int64_t ndb845_time_secs(const char *s, int64_t slen) {
    int h = 0, mi = 0, sec = 0;
    if (!s || slen < 5) return -1;
    if (!(s[0]>='0'&&s[0]<='9'&&s[1]>='0'&&s[1]<='9'&&s[2]==':')) return -1;
    if (!(s[3]>='0'&&s[3]<='9'&&s[4]>='0'&&s[4]<='9')) return -1;
    h = (s[0]-'0')*10 + (s[1]-'0');
    mi = (s[3]-'0')*10 + (s[4]-'0');
    int64_t i = 5;
    if (slen >= 8 && s[5] == ':' && s[6]>='0'&&s[6]<='9'&&s[7]>='0'&&s[7]<='9') {
        sec = (s[6]-'0')*10 + (s[7]-'0');
        i = 8;
    }
    while (i < slen && s[i] == ' ') i++;
    if (i < slen) return -1; /* fracties/offsets: buiten scope */
    if (h > 23 || mi > 59 || sec > 59) return -1;
    return (int64_t)h*3600 + (int64_t)mi*60 + sec;
}

int64_t ndb845_time_addsub_iv(int64_t tptr, int64_t tlen,
                              int64_t mons, int64_t secs,
                              int64_t is_minus) {
    (void)mons; /* maanden tellen niet voor time (orakel) */
    const char *s = (const char*)(intptr_t)tptr;
    int64_t base = ndb845_time_secs(s, tlen);
    if (base < 0) return 0;
    int64_t cur = base + (is_minus ? -secs : secs);
    int64_t m = cur % 86400;
    if (m < 0) m += 86400;
    char *buf = (char*)malloc(9);
    if (!buf) return 0;
    snprintf(buf, 9, "%02lld:%02lld:%02lld",
             (long long)(m/3600), (long long)((m%3600)/60),
             (long long)(m%60));
    return (int64_t)(intptr_t)buf;
}

int64_t ndb845_time_diff_iv(int64_t tptr, int64_t tlen,
                            int64_t qptr, int64_t qlen) {
    int64_t a = ndb845_time_secs((const char*)(intptr_t)tptr, tlen);
    int64_t b = ndb845_time_secs((const char*)(intptr_t)qptr, qlen);
    if (a < 0 || b < 0) return 0;
    int64_t d = a - b;
    char *buf = (char*)malloc(16);
    if (!buf) return 0;
    int n;
    if (d < 0) {
        int64_t ad = -d;
        n = snprintf(buf, 16, "-%02lld:%02lld:%02lld",
                     (long long)(ad/3600), (long long)((ad%3600)/60),
                     (long long)(ad%60));
    } else {
        n = snprintf(buf, 16, "%02lld:%02lld:%02lld",
                     (long long)(d/3600), (long long)((d%3600)/60),
                     (long long)(d%60));
    }
    (void)n;
    return (int64_t)(intptr_t)buf;
}

/* internal-ref G3: tstz-render met offset-suffix — ndb849_tstz_add_iv
 * geeft de stamp zonder '+hh'; plak de offset uit de input er weer
 * achter (orakel: 05:00:00+02 + 02:00 = 07:00:00+02). */
int64_t ndb845_append_offset(int64_t sptr, int64_t slen,
                                    int64_t iptr, int64_t ilen) {
    const char *src = (const char*)(intptr_t)iptr;
    int64_t off = 0;
    int64_t olen = 0;
    for (int64_t i = ilen - 3; i >= 0; i--) {
        if ((src[i] == '+' || src[i] == '-')
            && src[i+1] >= '0' && src[i+1] <= '9'
            && src[i+2] >= '0' && src[i+2] <= '9') {
            off = i;
            olen = ilen - i;
            break;
        }
    }
    if (olen == 0) return string_dup_len(sptr, slen);
    char *stamp = (char*)(intptr_t)sptr;
    int64_t n = (int64_t)strlen(stamp);
    char *out = (char*)malloc((size_t)(n + olen + 1));
    if (!out) return string_dup_len(sptr, slen);
    memcpy(out, stamp, (size_t)n);
    memcpy(out + n, src + off, (size_t)olen);
    out[n + olen] = 0;
    return (int64_t)(intptr_t)out;
}

int64_t ndb845_stamp_time_secs(int64_t tptr, int64_t tlen) {
    return ndb845_time_secs((const char*)(intptr_t)tptr, tlen);
}

/* internal-ref G2: interval - time -> interval-tekst. Alleen de
 * tijd-component wordt afgetrokken (dagen/maanden blijven); negatieve
 * tijd-component render als -HH:MM:SS binnen de interval-tekst. */
int64_t ndb845_iv_sub_time_secs(int64_t mons, int64_t secs,
                                int64_t tptr, int64_t tlen) {
    int64_t t = ndb845_time_secs((const char*)(intptr_t)tptr, tlen);
    if (t < 0) return 0;
    int64_t out = secs - t;
    /* hergebruik de bestaande interval-render (splitsec-totaal) */
    return ndb641_interval_text_secs(out, mons);
}

int64_t ndb845_date_time_add(int64_t sptr, int64_t slen,
                             int64_t tptr, int64_t tlen) {
    /* date "YYYY-MM-DD" + time "HH:MM:SS" -> stamp 19 */
    const char *s = (const char*)(intptr_t)sptr;
    const char *t = (const char*)(intptr_t)tptr;
    if (!s || slen < 10) return 0;
    int64_t ts = ndb845_time_secs(t, tlen);
    if (ts < 0) return 0;
    char *buf = (char*)malloc(20);
    if (!buf) return 0;
    memcpy(buf, s, 10);
    buf[10] = ' ';
    snprintf(buf + 11, 9, "%02lld:%02lld:%02lld",
             (long long)(ts/3600), (long long)((ts%3600)/60),
             (long long)(ts%60));
    return (int64_t)(intptr_t)buf;
}

int64_t ndb845_stamp_time_add(int64_t sptr, int64_t slen,
                              int64_t tptr, int64_t tlen,
                              int64_t neg) {
    const char *s = (const char*)(intptr_t)sptr;
    const char *t = (const char*)(intptr_t)tptr;
    if (!s) return 0;
    int64_t ts = ndb845_time_secs(t, tlen);
    if (ts < 0) return 0;
    struct tm tmv;
    if (!ndb_stamp_to_tm(s, slen, &tmv)) return 0;
    /* ts ± time: de VOLLE epoch (incl. tijddeel) ± time-secs — orakel:
     * 2026-09-01 05:00 + time 02:00 = 07:00 (niet vervangen!);
     * 2026-09-01 05:00 - time 07:00 = 2026-08-31 22:00.
     * (date±time komt hier correct uit: date-epoch heeft tijddeel 00.) */
    time_t ep = timegm(&tmv);
    if (ep == (time_t)-1) return 0;
    int64_t total = (int64_t)ep + (neg ? -ts : ts);
    return ndb_dt_from_epoch(total);
}

/* internal-ref: stamp-render met µs-fractie — "YYYY-MM-DD HH:MM:SS.ffffff"
 * (PG timestamp_out laat fractie weg als .000000; hier expliciet). */
static int64_t ndb993_dt_from_epoch_us(int64_t epoch, int64_t usec) {
    time_t t = (time_t)epoch;
    struct tm tmv;
    gmtime_r(&t, &tmv);
    char *buf = (char *)malloc(32);
    if (buf == NULL) return 0;
    if (usec != 0) {
        long long au = usec < 0 ? -usec : usec;
        char fb[9];
        int k;
        snprintf(fb, sizeof fb, "%06lld", au);
        for (k = 5; k > 0 && fb[k] == '0'; k--) {}
        fb[k + 1] = 0;
        snprintf(buf, 32, "%04d-%02d-%02d %02d:%02d:%02d%s%s",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec,
                 usec < 0 ? "-" : ".", fb);
    } else {
        snprintf(buf, 32, "%04d-%02d-%02d %02d:%02d:%02d",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec);
    }
    return (int64_t)buf;
}

/* internal-ref: ts ± interval met µs-tijdcomponent (zelfde kalendermodel als
 * ndb759_ts_add_interval: maanden veld-gewijs met eind-clamp, daarna
 * epoch + secs, daarna µs-fractie erbij). usec in [-999999, 999999]. */
int64_t ndb993_ts_add_iv_us(int64_t sptr, int64_t slen,
                            int64_t mons, int64_t secs, int64_t usec) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return 0;
    int y = tmv.tm_year + 1900;
    int mo = tmv.tm_mon + 1;
    int64_t d = tmv.tm_mday;
    int64_t midx = (int64_t)(y * 12 + (mo - 1)) + mons;
    int ny = (int)(midx / 12);
    int64_t r = midx % 12;
    if (r < 0) { r += 12; ny -= 1; }
    int nmo = (int)r + 1;
    int dim = ndb641_days_in_month(ny, nmo);
    int nd_;
    if (d > dim) nd_ = dim; else nd_ = (int)d;
    struct tm base;
    memset(&base, 0, sizeof base);
    base.tm_year = ny - 1900;
    base.tm_mon = nmo - 1;
    base.tm_mday = nd_;
    base.tm_hour = tmv.tm_hour;
    base.tm_min = tmv.tm_min;
    base.tm_sec = tmv.tm_sec;
    time_t ep = timegm(&base);
    if (ep == (time_t)-1) return 0;
    int64_t total_us = ((int64_t)ep + secs) * 1000000LL + usec;
    return ndb993_dt_from_epoch_us(total_us / 1000000LL,
                                   total_us % 1000000LL);
}

int64_t ndb759_ts_add_interval(int64_t sptr, int64_t slen,
                               int64_t mons, int64_t secs) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(sptr, slen, &tmv)) return 0;
    int y = tmv.tm_year + 1900;
    int mo = tmv.tm_mon + 1;
    int64_t d = tmv.tm_mday;
    /* 1) kalender-maanden: maand-index oprekken, clamping op de
     * doelmaand (PG timestamp_pl_interval: dag > dagen-in-maand ->
     * laatste dag van de doelmaand; tijd blijft staan). */
    int64_t midx = (int64_t)(y * 12 + (mo - 1)) + mons;
    int ny = (int)(midx / 12);
    int64_t r = midx % 12;
    if (r < 0) { r += 12; ny -= 1; }
    int nmo = (int)r + 1;
    int dim = ndb641_days_in_month(ny, nmo);
    int nd_;
    if (d > dim) nd_ = dim; else nd_ = (int)d;
    /* 2) tijd-seconden via epoch op de geclampte kalenderdatum (timegm-
     * veld-wijze conventie, geen DST-gaten — ndb_dt_to_epoch-patroon). */
    struct tm base;
    memset(&base, 0, sizeof base);
    base.tm_year = ny - 1900;
    base.tm_mon = nmo - 1;
    base.tm_mday = nd_;
    base.tm_hour = tmv.tm_hour;
    base.tm_min = tmv.tm_min;
    base.tm_sec = tmv.tm_sec;
    time_t ep = timegm(&base);
    if (ep == (time_t)-1) return 0;
    return ndb_dt_from_epoch((int64_t)ep + secs);
}

/* =========================================================================
 * internal-ref kern A: interval * / scalar (PG interval_mul/interval_div).
 * PG-model: interval = (month, day, time-us); de scalar schaalt ALLE
 * componenten als double over µs; alleen hele maanden blijven kalender-
 * maanden, de maand-fractie valt als 30d-µs in de tijd-component.
 * Orakel :54330 (5sep): '1 day'*2='2 days'; '3 hours'*2='06:00:00';
 * '1 mon'/2='15 days'; '1 mon 1 day'/2='15 days 12:00:00';
 * '1 mon'*0.5='15 days'; '1 year 3 mons 2 days 03:04:05'*2=
 * '2 years 6 mons 4 days 06:08:10'.
 * Args: mons = kalender-maanden, secs = tijd-seconden (beide mag <0),
 * k_bits = f64-BITS (NC-ABI) óf int-waarde als is_real==0,
 * is_real = k_bits is double-bits, op = TK_STAR(11)=* / anders /.
 * Retour: malloc'd PG interval-tekst; -1 = fout (k=0 bij /, non-finite).
 * ========================================================================= */
int64_t ndb726_interval_scaled(int64_t mons, int64_t secs,
                               int64_t k_bits, int64_t is_real,
                               int64_t op) {
    double k;
    if (is_real) {
        memcpy(&k, &k_bits, sizeof k);
    } else {
        k = (double)k_bits;
    }
    if (!isfinite(k)) return -1;
    int mul = (op == 11); /* TK_STAR */
    if (!mul && k == 0.0) return -1; /* PG 22012: division by zero */
    /* maand-component schalen; fractie -> 30d-µs (PG interval_mul) */
    double mons_d = mul ? ((double)mons * k) : ((double)mons / k);
    double mons_int_d;
    double mons_frac = modf(mons_d, &mons_int_d);
    if (!isfinite(mons_d) || fabs(mons_int_d) > 1e15) return -1;
    int64_t mons_out = (int64_t)mons_int_d;
    /* tijd-component: secs in µs schalen + maand-fractie als 30d-µs */
    double us = (double)secs * 1000000.0;
    us = mul ? (us * k) : (us / k);
    us += mons_frac * 30.0 * 86400.0 * 1000000.0;
    if (!isfinite(us) || fabs(us) > 9.0e15) return -1;
    int64_t us_out = (int64_t)llround(us);
    /* dagen/tijd splitsen (ndb641_interval_text_secs-vorm, µs-exact) */
    int64_t d = 0;
    int64_t t_us = us_out;
    if (us_out < 0) {
        int64_t a = -us_out;
        d = -(a / 86400000000LL);
        t_us = -(a % 86400000000LL);
    } else if (us_out > 0) {
        d = us_out / 86400000000LL;
        t_us = us_out % 86400000000LL;
    }
    char buf[64];
    int n = ndb641_interval_text(mons_out, d, t_us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* internal-ref (N18): µs-exacte variant — de executor geeft de tijd-µs apart
 * mee (frac ging voorheen stil verloren bij interval * / scalar). */
int64_t ndb993_iv_scaled_us(int64_t mons, int64_t secs, int64_t usec,
                            int64_t k_bits, int64_t is_real, int64_t op) {
    double k;
    if (is_real) {
        memcpy(&k, &k_bits, sizeof k);
    } else {
        k = (double)k_bits;
    }
    if (!isfinite(k)) return -1;
    int mul = (op == 11); /* TK_STAR */
    if (!mul && k == 0.0) return -1; /* PG 22012 */
    double mons_d = mul ? ((double)mons * k) : ((double)mons / k);
    double mons_int_d;
    double mons_frac = modf(mons_d, &mons_int_d);
    if (!isfinite(mons_d) || fabs(mons_int_d) > 1e15) return -1;
    int64_t mons_out = (int64_t)mons_int_d;
    /* tijd-µs volledig (incl. dag-seconden) + maand-fractie als 30d-µs */
    double us = ((double)secs * 1000000.0) + (double)(long long)usec;
    us = mul ? (us * k) : (us / k);
    us += mons_frac * 30.0 * 86400.0 * 1000000.0;
    if (!isfinite(us) || fabs(us) > 9.0e15) return -1;
    int64_t us_out = (int64_t)llround(us);
    int64_t d = 0;
    int64_t t_us = us_out;
    if (us_out < 0) {
        int64_t a = -us_out;
        d = -(a / 86400000000LL);
        t_us = -(a % 86400000000LL);
    } else if (us_out > 0) {
        d = us_out / 86400000000LL;
        t_us = us_out % 86400000000LL;
    }
    char buf[64];
    int n = ndb641_interval_text(mons_out, d, t_us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* =========================================================================
 * internal-ref: interval-tekst met COMPONENT-EIGEN tekens (PG interval_out).
 * ndb641_interval_text (hierboven) rendert day/time als één teken-eenheid:
 *   day=-1, us=+3h  ->  '-1 days -03:00:00'   (PG: '-1 days +03:00:00')
 *   day=+1, us=-3h  ->  '1 day 03:00:00'      (PG: '1 day -03:00:00')
 * PG-regel (orakel :54330, 7sep): ELKE component (year/mon/day/time) krijgt
 * zijn eigen teken; een '+' wordt alléén geprint wanneer een POSITIEVE
 * component volgt ná een reeds geprinte NEGATIEVE. Orakelbewijs:
 *   '1 day'-'3 hours'          -> '1 day -03:00:00'
 *   '3 hours'-'1 day'          -> '-1 days +03:00:00'
 *   '2 hours'-'1 mon 10 days'  -> '-1 mons -10 days +02:00:00'
 *   '10 days -1 mons'          -> '-1 mons +10 days'
 *   '1 mon 2 days'             -> '1 mon 2 days'       (geen + nodig)
 *   '1 day'+'24 hours'         -> '1 day 24:00:00'     (time blijft 24h)
 * ========================================================================= */
static int ndb850_interval_text_signed(int64_t mon, int64_t day, int64_t us,
                                       char *out, int outsz) {
    int64_t years = mon / 12;
    int64_t months = mon % 12;
    int n = 0;
    int saw_neg = 0;
    int printed = 0;
    /* helper-macro's zijn niet beschikbaar: inline per component */
    if (years != 0) {
        n += snprintf(out + n, outsz - n, "%s%" PRId64 " year%s",
                      years < 0 ? (printed ? " -" : "-") : (saw_neg ? " +" : (printed ? " " : "")),
                      years < 0 ? -years : years, years == 1 ? "" : "s");
        printed = 1;
        if (years < 0) saw_neg = 1;
    }
    if (months != 0) {
        n += snprintf(out + n, outsz - n, "%s%" PRId64 " mon%s",
                      months < 0 ? (printed ? " -" : "-") : (saw_neg ? " +" : (printed ? " " : "")),
                      months < 0 ? -months : months, months == 1 ? "" : "s");
        printed = 1;
        if (months < 0) saw_neg = 1;
    }
    if (day != 0) {
        n += snprintf(out + n, outsz - n, "%s%" PRId64 " day%s",
                      day < 0 ? (printed ? " -" : "-") : (saw_neg ? " +" : (printed ? " " : "")),
                      day < 0 ? -day : day, day == 1 ? "" : "s");
        printed = 1;
        if (day < 0) saw_neg = 1;
    }
    if (us != 0 || (years == 0 && months == 0 && day == 0)) {
        int64_t au = us < 0 ? -us : us;
        int64_t hh = au / 3600000000LL;
        int64_t mi = (au % 3600000000LL) / 60000000LL;
        int64_t ss = (au % 60000000LL) / 1000000LL;
        int64_t fr = au % 1000000LL;
        if (printed) {
            if (us < 0) { out[n++] = ' '; out[n++] = '-'; }
            else if (saw_neg) { out[n++] = ' '; out[n++] = '+'; }
            else { out[n++] = ' '; }
        } else if (us < 0) {
            out[n++] = '-';
        }
        n += snprintf(out + n, outsz - n, "%02" PRId64 ":%02" PRId64 ":%02" PRId64,
                      hh, mi, ss);
        if (fr) {
            char fb[9];
            int k;
            snprintf(fb, sizeof fb, "%06" PRId64, fr);
            for (k = 5; k > 0 && fb[k] == '0'; k--) {}
            fb[k + 1] = 0;
            n += snprintf(out + n, outsz - n, ".%s", fb);
            (void)k;
        }
    }
    if (n == 0) { memcpy(out, "00:00:00", 8); return 8; }
    return n;
}

/* =========================================================================
 * internal-ref D1: interval ± interval, component-gewijs (PG interval_add/sub).
 * Args per kant: mons = kalender-maanden, secs = sec-totaal incl.
 * mons*30d-equivalent (internal-ref), time = tijd-component (internal-ref: sec/min/
 * hour + sub-dag-fracties). day-µs = (secs - mons*30d - time) * 1e6.
 * Retour: malloc'd PG interval-tekst met component-eigen tekens; 0 = fout.
 * Orakelbewijs :54330 (7sep):
 *   (1d,0,0) - (0,10800,10800)   -> '1 day -03:00:00'
 *   (0,10800,10800) - (1d,0,0)   -> '-1 days +03:00:00'
 *   (1mon,0,0) - (10d,864000,0)  -> '1 mon -10 days'
 *   (1d,0,0) + (24h,86400,86400) -> '1 day 24:00:00'
 * ========================================================================= */
int64_t ndb850_iv_addsub(int64_t monsL, int64_t secsL, int64_t timeL,
                         int64_t monsR, int64_t secsR, int64_t timeR,
                         int64_t is_minus) {
    int64_t sgn = is_minus ? -1 : 1;
    int64_t mon = monsL + sgn * monsR;
    /* day-µs per kant: sec-totaal minus maand-equivalent minus time-deel */
    int64_t dayusL = (secsL - monsL * 2592000LL - timeL) * 1000000LL;
    int64_t dayusR = (secsR - monsR * 2592000LL - timeR) * 1000000LL;
    int64_t timeusL = timeL * 1000000LL;
    int64_t timeusR = timeR * 1000000LL;
    /* day- en time-component APART houden (PG: géén normalisatie) */
    int64_t day_us = dayusL + sgn * dayusR;
    int64_t time_us = timeusL + sgn * timeusR;
    int64_t day = day_us / 86400000000LL;      /* day_us is altijd een
                                                 * veelvoud van 86400e6: alle
                                                 * sub-dag-seconden zitten in
                                                 * time_us (internal-ref-slots) */
    char buf[128];
    int n = ndb850_interval_text_signed(mon, day, time_us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* internal-ref: µs-variant van iv_addsub — time-args zijn nu VOLLEDIGE µs
 * (time-secs*1e6 + usec-slot). secs-args blijven sec-totaal incl.
 * mons*30d-equiv (internal-ref-compat). day-µs = (secs - mons*30d - time_secs)
 * * 1e6 - usec (usec hoort bij de tijd-component). */
int64_t ndb993_iv_addsub_us(int64_t monsL, int64_t secsL, int64_t timeusL,
                            int64_t monsR, int64_t secsR, int64_t timeusR,
                            int64_t is_minus) {
    int64_t sgn = is_minus ? -1 : 1;
    int64_t mon = monsL + sgn * monsR;
    int64_t time_sL = timeusL / 1000000LL;
    int64_t time_sR = timeusR / 1000000LL;
    int64_t dayusL = (secsL - monsL * 2592000LL - time_sL) * 1000000LL
                     - (timeusL % 1000000LL);
    int64_t dayusR = (secsR - monsR * 2592000LL - time_sR) * 1000000LL
                     - (timeusR % 1000000LL);
    int64_t day_us = dayusL + sgn * dayusR;
    int64_t time_us = timeusL + sgn * timeusR;
    int64_t day = day_us / 86400000000LL;
    char buf[128];
    int n = ndb850_interval_text_signed(mon, day, time_us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* =========================================================================
 * internal-ref D2: bare interval-literal render uit component-slots.
 * ndb641_interval_text_secs (splitsec-totaal) normaliseert time >= 24h weg:
 * -26 hours -> '-1 days -02:00:00', orakel -> '-26:00:00' (orakel 7sep:
 * '25 hours'::text='25:00:00', '48 hours'='48:00:00'). Deze brug houdt
 * day en time APART: day = (secs - mons*30d - time)/86400, time blijft
 * ongenormaliseerd. Orakelbewijs:
 *   (0, -5400, -5400)  -> '-01:30:00'      (-interval '90 minutes')
 *   (0, -93600, -93600)-> '-26:00:00'      (-interval '26 hours')
 *   (0, -93600, -7200) -> '-1 days -02:00:00' (-interval '1 day 2 hours')
 *   (-1, -3110400+..., 0) -> '-1 mons -2 days'  (-interval '1 mon 2 days')
 * ========================================================================= */
int64_t ndb850_iv_literal_text(int64_t mons, int64_t secs, int64_t time) {
    int64_t day_us = (secs - mons * 2592000LL - time) * 1000000LL;
    int64_t day = day_us / 86400000000LL;
    char buf[128];
    int n = ndb850_interval_text_signed(mons, day, time * 1000000LL,
                                        buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}

/* internal-ref: µs-variant van de bare-literal render — time-secs + usec-slot
 * (parser offset_val, internal-ref) worden naar exacte µs gecomposeerd.
 * usec mag negatief zijn (teken van de tijd-component); de compositie
 * normaliseert |usec| < 1e6 (parser garandeert dat na de secs-carry). */
int64_t ndb993_iv_literal_text_us(int64_t mons, int64_t secs, int64_t time,
                                  int64_t usec) {
    /* internal-ref N4-fix: day-component = totale seconden minus maand-equiv
     * minus de VOLLEDIGE tijd-component (secs+frac). Voorheen werd de
     * frac er dubbel afgetrokken (time bevat alleen hele sec) -> '1 day
     * 0.5 seconds' verloor de dag. Tijd-µs = time*1e6+usec exact. */
    int64_t t_us = time * 1000000LL + usec;
    int64_t day = (secs - mons * 2592000LL - time) / 86400;
    char buf[128];
    int n = ndb850_interval_text_signed(mons, day, t_us, buf, (int)sizeof buf);
    return ndb641_strdup_ret(buf, n);
}


/* =========================================================================
 * internal-ref: PG boolean input-syntax parse. 'true'/'false'/'t'/'f'/'1'/'0'/
 * 'yes'/'no'/'on'/'off' (case-insensitive, omringende spaties ok).
 * Retourneert 1/0 bij geldige input, -1 bij ongeldige (PG 22P02-klasse).
 * Gebruikt door de executor voor STRING vs BOOLEAN-vergelijkingen (ORM/
 * psycopg2 sturen bool-params als tekst; client-side quoting maakt er
 * STRING-literals van, PG unknown-literal coercie doet de rest).
 * ========================================================================= */
int64_t ndb_parse_bool_text(int64_t s) {
    if (s == 0) return -1;
    const char *p = (const char *)(intptr_t)s;
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    const char *start = p;
    while ((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z')
           || (*p >= '0' && *p <= '9')) p++;  /* woord lezen (PG: ook '1'/'0') */
    size_t n = (size_t)(p - start);
    const char *t = p;
    while (*t == ' ' || *t == '\t' || *t == '\n' || *t == '\r') t++;
    if (*t != '\0') return -1;  /* rommel achter de bool */
    if (n == 0) return -1;
    char buf[8];
    if (n >= sizeof(buf)) return -1;
    for (size_t i = 0; i < n; i++) {
        char c = start[i];
        buf[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
    }
    buf[n] = '\0';
    if (strcmp(buf, "true") == 0 || strcmp(buf, "t") == 0
        || strcmp(buf, "yes") == 0 || strcmp(buf, "y") == 0   /* internal-ref: PG18.1-orakel: 'y'/'n' geldig */
        || strcmp(buf, "on") == 0
        || strcmp(buf, "1") == 0) return 1;
    if (strcmp(buf, "false") == 0 || strcmp(buf, "f") == 0
        || strcmp(buf, "no") == 0 || strcmp(buf, "n") == 0     /* internal-ref */
        || strcmp(buf, "off") == 0
        || strcmp(buf, "0") == 0) return 0;
    return -1;
}

/* ======================================================================
 * internal-ref: date/time typed literals + ::date/::timestamp/::time casts +
 * to_date/to_char/to_timestamp (minimale PG-formaten YYYY YY MM DD HH24 MI
 * SS Day Dy + FM-prefix). Alle datumtypes zijn intern TEXT-stamps
 * (internal-ref-conventie): date = "YYYY-MM-DD", timestamp = "YYYY-MM-DD
 * HH:MM:SS", time = "HH:MM:SS". Retour 0 = caller zet error-vlag.
 * ==================================================================== */

/* Datum-veldwaarden + validatie. mode: 1=date-only (10 chars), 2=stamp
 * (19 chars, of 10 zonder tijd), 3=time-only (8 chars "HH:MM:SS").
 * Retour: 1 = geldig, 0 = ongeldig formaat, -1 = formaat ok maar veld
 * out-of-range (PG 22008). ndb569_is_valid_date: datum-inhoud only. */
static const char *ndb569_wday_short[7] =
    {"Sun","Mon","Tue","Wed","Thu","Fri","Sat"};
static const char *ndb569_wday_full[7] =
    {"Sunday","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday"};
static const char *ndb569_month_short[12] =
    {"Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"};
static const char *ndb569_month_full[12] =
    {"January","February","March","April","May","June","July","August",
     "September","October","November","December"};

static int ndb569_days_in_month(int y, int m) {
    static const int dim[12] = {31,28,31,30,31,30,31,31,30,31,30,31};
    if (m < 1 || m > 12) return 0;
    if (m == 2 && ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0)) return 29;
    return dim[m - 1];
}

/* Parse een input-string loose (PG-achtig): accepteert datum met of
 * zonder tijd, 'T'-separator, enkele spaties. Vult y/mo/d/h/mi/s.
 * Retour: 1 ok, 0 syntax-onbruikbaar, 2 = veld-range probleem. */
static int ndb569_parse_loose(const char *s, int64_t slen,
                              int *y, int *mo, int *d,
                              int *h, int *mi, int *sec, int *has_time) {
    int64_t i = 0;
    long long v;
    int nd;
    *y = *mo = *d = 0; *h = *mi = *sec = 0; *has_time = 0;
    if (slen < 8) return 0;
    /* datumdeel: YYYY-MM-DD */
    v = 0; nd = 0;
    while (i < slen && s[i] >= '0' && s[i] <= '9' && nd < 4) { v = v*10 + (s[i]-'0'); i++; nd++; }
    if (nd != 4) return 0;
    *y = (int)v;
    if (i >= slen || (s[i] != '-' && s[i] != '/')) return 0;
    i++;
    v = 0; nd = 0;
    while (i < slen && s[i] >= '0' && s[i] <= '9' && nd < 2) { v = v*10 + (s[i]-'0'); i++; nd++; }
    if (nd == 0) return 0;
    *mo = (int)v;
    if (i >= slen || (s[i] != '-' && s[i] != '/')) return 0;
    i++;
    v = 0; nd = 0;
    while (i < slen && s[i] >= '0' && s[i] <= '9' && nd < 2) { v = v*10 + (s[i]-'0'); i++; nd++; }
    if (nd == 0) return 0;
    *d = (int)v;
    /* tijddeel: [T|' ']HH:MM[:SS] (+ optionele tz '+HH[:MM]' genegeerd) */
    if (i < slen && (s[i] == 'T' || s[i] == ' ')) {
        int64_t t0 = i + 1;
        if (t0 + 2 <= slen && s[t0] >= '0' && s[t0] <= '9'
            && s[t0+1] >= '0' && s[t0+1] <= '9') {
            *h = (s[t0]-'0')*10 + (s[t0+1]-'0');
            if (t0+2 < slen && s[t0+2] == ':') {
                *mi = (s[t0+3]-'0')*10 + (s[t0+4]-'0');
                if (t0+5 < slen && s[t0+5] == ':') {
                    *sec = (s[t0+6]-'0')*10 + (s[t0+7]-'0');
                    i = t0 + 8;
                } else {
                    i = t0 + 5;
                }
            } else if (t0+2 < slen && s[t0+2] != 0) {
                /* alleen HH zonder ':' na datum is geen PG-tijd */
                if (s[t0+2] == '+' || s[t0+2] == '-') { i = t0 + 3; }
                else { i = t0 + 2; }
            } else {
                i = t0 + 2;
            }
            *has_time = 1;
        }
    }
    /* trailing whitespace/tz overslaan; andere rommel = syntax-fout */
    while (i < slen && (s[i] == ' ' || s[i] == '\t')) i++;
    /* internal-ref: fractionele seconden ".ffffff" overslaan (PG now()-stamp
     * is "YYYY-MM-DD HH:MM:SS.ffffff+TZ"; de interne stamp heeft deze
     * vorm nu ook — parsen blijft op seconde-nauwkeurigheid, micros
     * worden bewust genegeerd, net als de tz). */
    if (i < slen && s[i] == '.') {
        i++;
        while (i < slen && s[i] >= '0' && s[i] <= '9') i++;
    }
    if (i < slen) {
        /* timezone-suffix '+HH' van '+HH:MM' van 'Z' accepteren en negeren
         * (NDB-stamps zijn naive; internal-ref-conventie) */
        if (s[i] == 'Z' && i + 1 == slen) { /* ok, val door naar checks */ }
        else if (s[i] == '+' || s[i] == '-') {
            i++;
            while (i < slen && ((s[i] >= '0' && s[i] <= '9') || s[i] == ':')) i++;
            while (i < slen && s[i] == ' ') i++;
            if (i < slen) return 0;
        }
        else return 0;
    }
    /* range-checks (PG: 22007/22008) */
    if (*mo < 1 || *mo > 12) return 2;
    if (*d < 1 || *d > ndb569_days_in_month(*y, *mo)) return 2;
    if (*h < 0 || *h > 23 || *mi < 0 || *mi > 59 || *sec < 0 || *sec > 59) return 2;
    return 1;
}

/* time-only "HH:MM[:SS]" */
static int ndb569_parse_time(const char *s, int64_t slen,
                             int *h, int *mi, int *sec) {
    *h = *mi = *sec = 0;
    if (slen < 5) return 0;
    if (!(s[0]>='0'&&s[0]<='9'&&s[1]>='0'&&s[1]<='9'&&s[2]==':')) return 0;
    *h = (s[0]-'0')*10 + (s[1]-'0');
    *mi = (s[3]-'0')*10 + (s[4]-'0');
    int64_t i = 5;
    if (slen >= 8 && s[5] == ':') {
        *sec = (s[6]-'0')*10 + (s[7]-'0');
        i = 8;
        /* internal-ref G1: fractie-seconden ".f..." accepteren (parse-only;
         * int-sec-model rondt de fractie weg — randdekking). */
        if (i < slen && s[i] == '.') {
            i++;
            while (i < slen && s[i] >= '0' && s[i] <= '9') i++;
        }
    }
    while (i < slen && s[i] == ' ') i++;
    if (i < slen) {
        if (s[i] == '+' || s[i] == '-') {
            i++;
            while (i < slen && ((s[i] >= '0' && s[i] <= '9') || s[i] == ':')) i++;
            if (i < slen) return 0;
        } else if (slen == 6 && (s[5]=='Z')) {
            return 1;
        } else {
            return 0;
        }
    }
    if (*h > 23 || *mi > 59 || *sec > 59) return 2;
    return 1;
}

/* Normaliseer input naar canonical stamp. mode 1=date ("YYYY-MM-DD"),
 * 2=timestamp ("YYYY-MM-DD HH:MM:SS"), 3=time ("HH:MM:SS").
 * Retour: malloc'd NUL-string, of 0 (caller error). Errcode via *erc:
 * 0=ok, 1=syntax (22007), 2=range (22008). */
/* internal-ref: tijd-component "HH:MM:SS" uit een stamp of kale time-string.
 * Accepteert "HH:MM[:SS]" direct, of de tijd-component van een volle
 * stamp "YYYY-MM-DD HH:MM:SS(.ffffff)(+TZ)". 0 = geen geldige tijd. */
int64_t ndb714_time_part(int64_t sptr, int64_t slen) {
    const char *s = (const char*)(intptr_t)sptr;
    if (!s || slen < 5) return 0;
    int h = 0, mi = 0, sec = 0;
    if (ndb569_parse_time(s, slen, &h, &mi, &sec)) {
        if (h > 23 || mi > 59 || sec > 59) return 0;
    } else {
        /* volle stamp: tijddeel uit parse_loose halen */
        int y, mo, d, hast = 0;
        if (ndb569_parse_loose(s, slen, &y, &mo, &d, &h, &mi, &sec, &hast) != 1
            || !hast) {
            return 0;
        }
    }
    char *buf = (char*)malloc(9);
    if (!buf) return 0;
    snprintf(buf, 9, "%02d:%02d:%02d", h, mi, sec);
    return (int64_t)(intptr_t)buf;
}

int64_t ndb569_normalize(int64_t sptr, int64_t slen, int64_t mode, int64_t *erc) {
    const char *s = (const char*)(intptr_t)sptr;
    *erc = 0;
    if (!s || slen <= 0) { *erc = 1; return 0; }
    int y, mo, d, h, mi, sec, has_time;
    char *buf;
    int rc;
    if (mode == 3) {
        /* internal-ref G1: fractie-seconden achterhalen vóór de parse; de
         * canonical render krijgt ".ffffff" terug (orakel behoudt
         * '12:00:30.5' als time-waarde; int-sec-aritmetiek rondt af). */
        const char *fr = NULL;
        int64_t frlen = 0;
        for (int64_t fi = 5; fi + 1 < slen; fi++) {
            if (s[fi] == '.' && s[fi-1] >= '0' && s[fi-1] <= '9') {
                int64_t fj = fi + 1;
                while (fj < slen && s[fj] >= '0' && s[fj] <= '9') fj++;
                if (fj > fi + 1 && (fj >= slen
                    || s[fj] == '+' || s[fj] == '-' || s[fj] == ' ')) {
                    fr = s + fi;
                    frlen = fj - fi;
                }
                break;
            }
        }
        rc = ndb569_parse_time(s, slen, &h, &mi, &sec);
        if (rc == 0) {
            /* internal-ref: geen kale time — probeer de tijd-component van een
             * volle stamp (now()::time was stil-NULL: parse_time wees de
             * "YYYY-MM-DD HH..."-vorm af). Range-checks via parse_loose. */
            int y2, mo2, d2, h2 = 0, mi2 = 0, sec2 = 0, hast2 = 0;
            int rc2 = ndb569_parse_loose(s, slen, &y2, &mo2, &d2, &h2, &mi2, &sec2, &hast2);
            if (rc2 == 1 && hast2) {
                char *buf2 = (char*)malloc(9 + 8);
                if (!buf2) return 0;
                snprintf(buf2, 9, "%02d:%02d:%02d", h2, mi2, sec2);
                if (fr && frlen > 0 && frlen <= 8) strncat(buf2, fr, (size_t)frlen);
                return (int64_t)(intptr_t)buf2;
            }
            if (rc2 == 2) { *erc = 2; return 0; }
            *erc = 1; return 0;
        }
        if (rc == 2) { *erc = 2; return 0; }
        buf = (char*)malloc(9 + 8);
        if (!buf) return 0;
        snprintf(buf, 9, "%02d:%02d:%02d", h, mi, sec);
        if (fr && frlen > 0 && frlen <= 8) strncat(buf, fr, (size_t)frlen);
        return (int64_t)(intptr_t)buf;
    }
    rc = ndb569_parse_loose(s, slen, &y, &mo, &d, &h, &mi, &sec, &has_time);
    if (rc == 0) { *erc = 1; return 0; }
    if (rc == 2) { *erc = 2; return 0; }
    /* internal-ref P8: mode 4 = timestamptz — stamp + offset behouden
     * (orakel: '2026-09-02 15:30:45+02' blijft '+02'; geen offset in
     * input -> lokale zone). Offset-tekst zit achter het tijddeel. */
    if (mode == 4) {
        int k, off_i = -1, off_len = 0;
        for (k = 10; k < slen; k++) {
            char ch = s[k];
            if (ch == '+' || ch == '-' || ch == 'Z' || ch == 'z') {
                off_i = k; off_len = slen - k; break;
            }
        }
        buf = (char*)malloc(34);
        if (!buf) return 0;
        snprintf(buf, 20, "%04d-%02d-%02d %02d:%02d:%02d", y, mo, d, h, mi, sec);
        if (off_i >= 0 && off_len > 0 && off_len <= 9) {
            /* canonicaliseer: teken hh [: mm] -> PG-vorm */
            int sgn = 1, oh = 0, om = 0, p = off_i;
            char c0 = s[p];
            if (c0 == '+') { sgn = 1; p++; }
            else if (c0 == '-') { sgn = -1; p++; }
            while (p < slen && s[p] >= '0' && s[p] <= '9') { oh = oh * 10 + (s[p] - '0'); p++; }
            if (p < slen && s[p] == ':') {
                p++;
                while (p < slen && s[p] >= '0' && s[p] <= '9') { om = om * 10 + (s[p] - '0'); p++; }
            }
            if (c0 == 'Z' || c0 == 'z') { oh = 0; om = 0; sgn = 1; }
            if (om == 0) snprintf(buf + 19, 8, "%+03d", sgn * oh);
            else snprintf(buf + 19, 8, "%+03d:%02d", sgn * oh, om);
        } else {
            /* geen offset in input: lokale zone-offset (PG server-tz) */
            time_t tn = time(NULL);
            struct tm ltm;
            localtime_r(&tn, &ltm);
            long go = ltm.tm_gmtoff;
            int oh2 = (int)(go / 3600);
            int om2 = (int)((go % 3600) / 60);
            if (om2 == 0) snprintf(buf + 19, 8, "%+03d", oh2);
            else snprintf(buf + 19, 8, "%+03d:%02d", oh2, om2);
        }
        return (int64_t)(intptr_t)buf;
    }
    if (mode == 1) {
        buf = (char*)malloc(11);
        if (!buf) return 0;
        snprintf(buf, 11, "%04d-%02d-%02d", y, mo, d);
        return (int64_t)(intptr_t)buf;
    }
    /* internal-ref: fractie behouden ("2026-09-03 12:34:56.789" — PG
     * timestamp_out houdt de fractie; extract(second/microseconds)
     * leest hem via ndb729_frac_us). parse_loose SKIPT de fractie
     * alleen, dus hier opnieuw afleiden van de bron-string. */
    {
        const char *dot = NULL;
        int ndig = 0;
        for (int k = 18; k < (int)slen; k++) {
            if (s[k] == '.') { dot = s + k + 1; break; }
        }
        if (dot) {
            while (dot[ndig] >= '0' && dot[ndig] <= '9' && ndig < 6) ndig++;
        }
        int bl = 20 + (ndig ? ndig + 1 : 0);
        buf = (char*)malloc(bl + 1);
        if (!buf) return 0;
        if (ndig) {
            snprintf(buf, bl + 1, "%04d-%02d-%02d %02d:%02d:%02d.%.*s",
                     y, mo, d, h, mi, sec, ndig, dot);
        } else {
            snprintf(buf, bl + 1, "%04d-%02d-%02d %02d:%02d:%02d", y, mo, d, h, mi, sec);
        }
        return (int64_t)(intptr_t)buf;
    }
}

/* to_date(str, fmt) — minimale PG-patronen: YYYY YY MM DD HH24 MI SS.
 * Retour malloc'd "YYYY-MM-DD", 0 bij faal; *erc 1=syntax 2=range 3=
 * onbekend patroon-teken. */
int64_t ndb569_to_date(int64_t sptr, int64_t slen,
                       int64_t fptr, int64_t flen, int64_t *erc) {
    const char *s = (const char*)(intptr_t)sptr;
    const char *f = (const char*)(intptr_t)fptr;
    *erc = 0;
    if (!s || !f || slen <= 0 || flen <= 0) { *erc = 1; return 0; }
    int y = 1900, mo = 1, d = 1, h = 0, mi = 0, sec = 0, has_time = 0;
    int64_t si = 0, fi = 0;
    while (fi < flen) {
        if (f[fi] == 'Y') {
            int64_t n = 0; while (fi + n < flen && f[fi+n] == 'Y') n++;
            if (si + n > slen) { *erc = 1; return 0; }
            long long v = 0;
            for (int64_t k = 0; k < n; k++) {
                if (s[si+k] < '0' || s[si+k] > '9') { *erc = 1; return 0; }
                v = v * 10 + (s[si+k] - '0');
            }
            y = (int)v; si += n; fi += n;
        } else if (f[fi] == 'M' && fi + 1 < flen && f[fi+1] == 'I') {
            if (si + 2 > slen) { *erc = 1; return 0; }
            mi = (s[si]-'0')*10 + (s[si+1]-'0'); si += 2; fi += 2; has_time = 1;
        } else if (f[fi] == 'M') {
            int64_t n = 0; while (fi + n < flen && f[fi+n] == 'M') n++;
            if (si + n > slen) { *erc = 1; return 0; }
            long long v = 0;
            for (int64_t k = 0; k < n; k++) {
                if (s[si+k] < '0' || s[si+k] > '9') { *erc = 1; return 0; }
                v = v * 10 + (s[si+k] - '0');
            }
            mo = (int)v; si += n; fi += n;
        } else if (f[fi] == 'D' && fi + 2 < flen && f[fi+1] == 'a' && f[fi+2] == 'y') {
            /* Day: 3-letter of volledig — alleen skippen in input */
            fi += 3;
            if (fi < flen && !(f[fi]=='Y'||f[fi]=='M'||f[fi]=='D'||f[fi]=='H'||f[fi]=='S')) {
                while (si < slen && s[si] != ' ' && s[si] != ',') si++;
                fi += 3;
            } else {
                while (si < slen && s[si] != ' ' && s[si] != ',') si++;
            }
        } else if (f[fi] == 'D') {
            int64_t n = 0; while (fi + n < flen && f[fi+n] == 'D') n++;
            if (si + n > slen) { *erc = 1; return 0; }
            long long v = 0;
            for (int64_t k = 0; k < n; k++) {
                if (s[si+k] < '0' || s[si+k] > '9') { *erc = 1; return 0; }
                v = v * 10 + (s[si+k] - '0');
            }
            d = (int)v; si += n; fi += n;
        } else if (f[fi] == 'H' && fi + 3 < flen && f[fi+1] == 'H'
                   && f[fi+2] == '2' && f[fi+3] == '4') {
            /* HH24-patroon: 2 cijfers uur */
            if (si + 2 > slen) { *erc = 1; return 0; }
            if (s[si] < '0' || s[si] > '9' || s[si+1] < '0' || s[si+1] > '9') { *erc = 1; return 0; }
            h = (s[si]-'0')*10 + (s[si+1]-'0'); si += 2; fi += 4; has_time = 1;
        } else if (f[fi] == 'H') {
            int64_t n = 0; while (fi + n < flen && f[fi+n] == 'H') n++;
            if (si + n > slen) { *erc = 1; return 0; }
            long long v = 0;
            for (int64_t k = 0; k < n; k++) {
                if (s[si+k] < '0' || s[si+k] > '9') { *erc = 1; return 0; }
                v = v * 10 + (s[si+k] - '0');
            }
            h = (int)v; si += n; fi += n; has_time = 1;
        } else if (f[fi] == 'S') {
            int64_t n = 0; while (fi + n < flen && f[fi+n] == 'S') n++;
            if (si + n > slen) { *erc = 1; return 0; }
            long long v = 0;
            for (int64_t k = 0; k < n; k++) {
                if (s[si+k] < '0' || s[si+k] > '9') { *erc = 1; return 0; }
                v = v * 10 + (s[si+k] - '0');
            }
            sec = (int)v; si += n; fi += n; has_time = 1;
        } else if (f[fi] == ' ') {
            while (si < slen && s[si] == ' ') si++;
            fi++;
        } else {
            /* literal scheidingsteken: exact matchen */
            if (si >= slen || s[si] != f[fi]) { *erc = 1; return 0; }
            si++; fi++;
        }
    }
    if (mo < 1 || mo > 12) { *erc = 2; return 0; }
    if (d < 1 || d > ndb569_days_in_month(y, mo)) { *erc = 2; return 0; }
    if (h > 23 || mi > 59 || sec > 59) { *erc = 2; return 0; }
    /* internal-ref: mét tijd-patroon (HH24/MI/SS) een volledige timestamp-
     * stamp retourneren (to_timestamp-pad); zonder tijd date-only. */
    if (has_time) {
        char *buf = (char*)malloc(20);
        if (!buf) return 0;
        snprintf(buf, 20, "%04d-%02d-%02d %02d:%02d:%02d", y, mo, d, h, mi, sec);
        return (int64_t)(intptr_t)buf;
    }
    char *buf = (char*)malloc(11);
    if (!buf) return 0;
    snprintf(buf, 11, "%04d-%02d-%02d", y, mo, d);
    return (int64_t)(intptr_t)buf;
}

/* ========================================================================
 * internal-ref: to_char(interval, fmt) — PG-pariteit op het interval-pad.
 * Vóór deze fix: exec_eval_expr(AST_EXPR_INTERVAL) = kale tijd-seconden
 * (int64) -> to_char-dispatch deed ndb_c_safe_strlen(5400) ->
 * strnlen((char*)5400) = deterministische SEGV op het publieke endpoint
 * (6/6, ticket internal-ref).
 *
 * Model: t_secs = tijd-component van het interval (sec/min/hour-units +
 * sub-dag-restanten van dag/week-fracties; dag/week/maand/jaar-gehele
 * zitten er NIET in — orakel PG18.1 7sep: '1 week' HH24='00',
 * '25 hours' HH24='25' (uren ongenormaliseerd), '1.5 days'='12:00',
 * '2 weeks 3 hours'='03', '1 month 90 minutes'='01:30').
 * Tekens: per-component (orakel '1 week -3 hours' -> '-03:00'),
 * negatieve velden renderen minteken vóór het getal ('-90 min'
 * HH24:MI -> '-01:-30'), veld 0 zonder teken ('-60 min' -> '-01:00').
 * HH12 = uur%12, 0 -> '12' (orakel 0/12/24/36 uur -> '12').
 * Kale patronen: YY/MM/DD -> '00', YYYY -> '0000' (orakel); losse
 * enkele patroon-letter (H/M/D/S/Y) = letterlijke tekst (orakel 'S'->'S').
 * FM onderdrukt de zero-pad. Quotes = letterlijke tekst.
 * Retour malloc'd string, 0 bij faal.
 * ======================================================================== */
static int ndb859_out_num_signed(char *out, int op, int64_t v, int width, int fm) {
    char tmp[24];
    int k = 0, n = 0;
    if (v < 0) { tmp[n++] = '-'; v = -v; }
    if (fm) snprintf(tmp + n, sizeof tmp - n, "%" PRId64, v);
    else snprintf(tmp + n, sizeof tmp - n, "%0*" PRId64, width, v);
    while (tmp[k] && op + k < 250) { out[op + k] = tmp[k]; k++; }
    return k;
}

int64_t ndb859_to_char_interval(int64_t t_secs, int64_t fptr, int64_t flen) {
    const char *f = (const char*)(intptr_t)fptr;
    if (!f || flen <= 0) return 0;
    char out[256];
    int op = 0;
    int64_t fi = 0;
    int fm_hold = 0;
    while (fi < flen && op < 240) {
        char c = f[fi];
        if (c == 'F' && fi + 1 < flen && f[fi+1] == 'M') {
            fm_hold = 1; fi += 2; continue;
        }
        if (c == '"') {  /* letterlijke tekst tussen quotes */
            fi++;
            while (fi < flen && f[fi] != '"' && op < 250) out[op++] = f[fi++];
            if (fi < flen) fi++;
            continue;
        }
        if (c == 'H' && fi + 3 < flen && f[fi+1] == 'H' && f[fi+2] == '2' && f[fi+3] == '4') {
            op += ndb859_out_num_signed(out, op, t_secs / 3600, 2, fm_hold);
            fi += 4; fm_hold = 0; continue;
        }
        if (c == 'H' && fi + 3 < flen && f[fi+1] == 'H' && f[fi+2] == '1' && f[fi+3] == '2') {
            int64_t v = (t_secs / 3600) % 12;
            if (v == 0) v = 12;               /* orakel: 0/12/24/36 uur -> '12' */
            op += ndb859_out_num_signed(out, op, v, 2, fm_hold);
            fi += 4; fm_hold = 0; continue;
        }
        if (c == 'M' && fi + 1 < flen && f[fi+1] == 'I') {
            op += ndb859_out_num_signed(out, op, (t_secs % 3600) / 60, 2, fm_hold);
            fi += 2; fm_hold = 0; continue;
        }
        if (c == 'S' && fi + 1 < flen && f[fi+1] == 'S') {
            op += ndb859_out_num_signed(out, op, t_secs % 60, 2, fm_hold);
            fi += 2; fm_hold = 0; continue;
        }
        if (!(c == 'Y' || c == 'M' || c == 'D' || c == 'H' || c == 'S')) {
            out[op++] = c; fi++; fm_hold = 0; continue;
        }
        /* patroon-letter-run: breedte bepalen */
        int64_t n = 1;
        while (fi + n < flen && f[fi+n] == c) n++;
        if (n == 1) {                          /* losse letter = letterlijk (orakel 'S'->'S') */
            out[op++] = c; fi++; fm_hold = 0; continue;
        }
        if (c == 'H') {                        /* HH = uur-2 (orakel 'HH:MI' -> '01:30') */
            op += ndb859_out_num_signed(out, op, t_secs / 3600, 2, fm_hold);
        } else {                               /* YY/MM/DD -> '00', YYYY -> '0000' */
            int w = (n >= 4) ? 4 : (n > 2 ? (int)n : 2);
            char tmp[8];
            snprintf(tmp, sizeof tmp, "%0*d", w, 0);
            for (int k = 0; tmp[k] && op < 250; k++) out[op++] = tmp[k];
        }
        fi += n;
        fm_hold = 0;
    }
    char *buf = (char*)malloc((size_t)op + 1);
    if (!buf) return 0;
    memcpy(buf, out, (size_t)op);
    buf[op] = 0;
    return (int64_t)(intptr_t)buf;
}

/* to_char(stamp, fmt) — PG-patronen: YYYY YY MM DD HH24 MI SS, Day (vol),
 * DY (afk), FM-prefix (leading-space/zero suppress), literals passeren.
 * stamp = canonical date of ts-stamp. Retour malloc'd string, 0 bij faal. */
/* internal-ref chunk 3 v2: datum to_char — PG18 DCH-parser-semantiek.
 * - tokens case-insensitief gematcht; naam-output casing: UPPER/lower/Cap
 * - FM-prefix geldt voor de volgende node (token of 1e literaal-teken)
 * - TH/th-suffix: geconsumeerd; ordinaal alléén bij numerieke tokens
 * - AD/A.D./BC/B.C.-era, AM/A.M./PM/P.M., OF, TZH/TZM, FF1..6, MS, US
 * - Y=laatste cijfer, YY=2, YYY=3 (pad), YYYY=volledig
 * - enkele M/H/S/I/C/R/O/T zijn géén tokens (letterlijk), zoals PG
 * Kalibratie: 70 orakel-cases :54330 (cases_dt.txt). */
/* =================================================================
 * internal-ref: PG18.1 to_char-pariteit - helpers en NUM_processor-port.
 * Kalibratie: 125/125 orakel-cases :54330 (cases_num.txt / cases_dt.txt).
 * =============================================================== */
/* internal-ref chunk 1: helpers */
static double ndb833_round_half_away(double v, int frac) {
    double r, rr, scale = 1.0;
    int i;
    if (frac <= 0) {
        r = (v < 0) ? -0.5 : 0.5;
        return (double)((long long)(v + r));
    }
    for (i = 0; i < frac; i++) scale *= 10.0;
    r = (v * scale < 0) ? -0.5 : 0.5;
    rr = (double)((long long)(v * scale + r));
    return rr / scale;
}

static int ndb833_itoa_pad(long long val, int width, int zero_pad, char *out, int outsz) {
    char tmp[32];
    int tl = 0, p = 0, k;
    unsigned long long u;
    if (val < 0) u = (unsigned long long)(-(val + 1)) + 1ULL;
    else u = (unsigned long long)val;
    if (u == 0) tmp[tl++] = '0';
    while (u > 0 && tl < 31) { tmp[tl++] = (char)('0' + (int)(u % 10ULL)); u /= 10ULL; }
    {
        int sign = (val < 0) ? 1 : 0;
        int total = tl + sign;
        int pad = (width > total) ? (width - total) : 0;
        if (sign) out[p++] = '-';
        if (!zero_pad) { for (k = 0; k < pad && p < outsz; k++) out[p++] = ' '; }
        else { for (k = 0; k < pad && p < outsz; k++) out[p++] = '0'; }
        for (k = tl - 1; k >= 0 && p < outsz; k--) out[p++] = tmp[k];
    }
    return p;
}
/* internal-ref chunk 2: roman + ordinal + datum-struct + iso_week */
static int ndb833_roman(long long n, int lowercase, char *out) {
    static const char *hund[10] = {"", "C", "CC", "CCC", "CD", "D", "DC", "DCC", "DCCC", "CM"};
    static const char *tens[10] = {"", "X", "XX", "XXX", "XL", "L", "LX", "LXX", "LXXX", "XC"};
    static const char *ones[10] = {"", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX"};
    int p = 0, i;
    const char *parts[4];
    const char *q;
    if (n < 1 || n > 3999) return 0;
    parts[0] = (n >= 3000) ? "MMM" : (n >= 2000) ? "MM" : (n >= 1000) ? "M" : "";
    parts[1] = hund[(n / 100) % 10];
    parts[2] = tens[(n / 10) % 10];
    parts[3] = ones[n % 10];
    for (i = 0; i < 4; i++) {
        for (q = parts[i]; *q; q++) {
            char ch = *q;
            if (lowercase && ch >= 'A' && ch <= 'Z') ch = (char)(ch + 32);
            out[p++] = ch;
        }
    }
    out[p] = 0;
    return p;
}

static const char *ndb833_ordinal(long long n) {
    if (n % 100 >= 11 && n % 100 <= 13) return "th";
    if (n % 10 == 1) return "st";
    if (n % 10 == 2) return "nd";
    if (n % 10 == 3) return "rd";
    return "th";
}

typedef struct {
    int y, mo, d, h, mi, sec, wday, yday;
    int usec;            /* internal-ref: fractie 0..999999 (truncatie >6 digits) */
    long long days;
} ndb833_dt;

static int ndb833_parse_stamp(const char *s, int64_t slen, ndb833_dt *dt) {
    static const int macc_t[12] = {0,31,59,90,120,151,181,212,243,273,304,334};
    int y, mo, d, h = 0, mi = 0, sec = 0, wday, leap, yday;
    int usec = 0;
    long long days;
    if (!s || slen < 10) return 0;
    if (s[4] != '-' || s[7] != '-') return 0;
    y = (s[0]-'0')*1000 + (s[1]-'0')*100 + (s[2]-'0')*10 + (s[3]-'0');
    mo = (s[5]-'0')*10 + (s[6]-'0');
    d = (s[8]-'0')*10 + (s[9]-'0');
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return 0;
    if (slen >= 19 && s[10] == ' ') {
        h = (s[11]-'0')*10 + (s[12]-'0');
        mi = (s[14]-'0')*10 + (s[15]-'0');
        sec = (s[17]-'0')*10 + (s[18]-'0');
    }
    {
        /* internal-ref: fractie direct na de seconden; kanon is index 19.
         * Alleen bij aanwezige tijd (s[10]==' '); date-only heeft geen '.'. */
        if (slen > 19 && s[10] == ' ' && s[19] == '.') {
            int k, mul = 100000;
            for (k = 20; k < (int)slen && k < 26; k++) {
                if (s[k] < '0' || s[k] > '9') break;
                usec += (s[k] - '0') * mul;
                mul /= 10;
            }
        }
    }
    days = (long long)(1461 * (y + 4800 + (mo - 14) / 12) / 4
        + 367 * (mo - 2 - 12 * ((mo - 14) / 12)) / 12
        - 3 * ((y + 4900 + (mo - 14) / 12) / 100) / 4 + d - 32075)
        - 2440588;
    wday = (int)(((days % 7) + 11) % 7);
    leap = ((y % 4 == 0) && (y % 100 != 0 || y % 400 == 0));
    yday = macc_t[mo-1] + d + ((leap && mo > 2) ? 1 : 0);
    dt->y = y; dt->mo = mo; dt->d = d; dt->h = h; dt->mi = mi; dt->sec = sec;
    dt->usec = usec;
    dt->wday = wday; dt->yday = yday; dt->days = days;
    return 1;
}

static void ndb833_iso_week(const ndb833_dt *dt, int *iso_y, int *iso_w, int *iso_dow, int *iso_doy) {
    long long jdn = dt->days + 2440588;
    long long jan1, dec31, jdn_thu, jan1_isoy, monday_wk1;
    int dow = (dt->wday == 0) ? 7 : dt->wday;   /* 1=ma..7=zo */
    int y = dt->y;
    jan1 = jdn - (dt->yday - 1);
    dec31 = jan1 + (((y % 4 == 0) && (y % 100 != 0 || y % 400 == 0)) ? 365 : 364);
    jdn_thu = jdn + (4 - dow);
    if (jdn_thu < jan1) y -= 1;
    else if (jdn_thu > dec31) y += 1;
    /* 1 jan van iso-jaar: kan zelfde jaar zijn; maandag van week 1:
     * week 1 bevat 1 jan van iso-jaar y */
    {
        int yd = (int)(jdn - (jan1 - (dt->yday - 1))) ; /* niet gebruikt */
        (void)yd;
    }
    /* 1 jan van jaar y herberekenen (y kan dt->y-1..dt->y+1 zijn) */
    {
        long long d2;
        int yy2 = y, mm2 = 1, dd2 = 1;
        d2 = (long long)(1461 * (yy2 + 4800 + (mm2 - 14) / 12) / 4
            + 367 * (mm2 - 2 - 12 * ((mm2 - 14) / 12)) / 12
            - 3 * ((yy2 + 4900 + (mm2 - 14) / 12) / 100) / 4 + dd2 - 32075)
            - 2440588;
        jan1_isoy = d2 + 2440588;
    }
    /* dow van 1 jan iso-jaar: via dagverschil met dt (dow bekend) */
    {
        long long diff = jan1_isoy - jdn;
        int dow_jan1 = (int)(((dow - 1 + diff % 7 + 14) % 7) + 1);
        monday_wk1 = jan1_isoy - (dow_jan1 - 1);
    }
    *iso_y = y;
    *iso_w = (int)((jdn - monday_wk1) / 7) + 1;
    *iso_dow = dow;
    *iso_doy = (int)(jdn - monday_wk1) + 1;
}
/* internal-ref chunk 4a: numeric tokenizer + NUMDesc (PG18 formatting.c port) */
enum {
    N833_9, N833_0, N833_COMMA, N833_DOT, N833_D, N833_G, N833_L,
    N833_MI, N833_PL, N833_SG, N833_S, N833_PR, N833_RN, N833_rn,
    N833_TH, N833_th, N833_B, N833_C, N833_V, N833_E, N833_FM, N833_CH
};
#define N833_F_FILL     1
#define N833_F_BRACKET  2
#define N833_F_MINUS    4
#define N833_F_PLUS     8
#define N833_F_LSIGN   16
#define N833_F_LDEC    32
#define N833_F_MULTI   64
#define N833_F_DECIMAL 128
#define N833_F_ZERO    256
#define N833_F_ROMAN   512
#define N833_F_EEEE    1024
#define N833_LSIGN_PRE 1
#define N833_LSIGN_POST 2

typedef struct {
    int kind; char ch;
} ndb833_node;

typedef struct {
    int flags, pre, post, multi, zero_start, zero_end, lsign, pre_lsign_num;
} ndb833_numdesc;

/* Tokenizeer numeriek formaat (PG NUM_keywords, langste-match eerst). */
static int ndb833_num_tokenize(const char *f, int64_t flen,
                               ndb833_node *nodes, int maxn) {
    int nn = 0, i = 0;
    while (i < flen) {
        char c = f[i];
        if (nn >= maxn - 1) return -1;
        if (c == '"') {                      /* quoted literal: chars als N833_CH */
            i++;
            while (i < flen && f[i] != '"') {
                if (nn >= maxn - 1) return -1;
                nodes[nn].kind = N833_CH; nodes[nn].ch = f[i]; nn++; i++;
            }
            if (i < flen) i++;
            continue;
        }
        int k = -1, len = 1;
        if (c == '9') k = N833_9;
        else if (c == '0') k = N833_0;
        else if (c == ',') k = N833_COMMA;
        else if (c == '.') k = N833_DOT;
        else if (c == 'B' || c == 'b') k = N833_B;
        else if (c == 'C' || c == 'c') k = N833_C;
        else if (c == 'D' || c == 'd') k = N833_D;
        else if (c == 'G' || c == 'g') k = N833_G;
        else if (c == 'L' || c == 'l') k = N833_L;
        else if (c == 'V' || c == 'v') k = N833_V;
        else if (c == 'S') {
            if (i + 1 < flen && f[i+1] == 'G') { k = N833_SG; len = 2; }
            else k = N833_S;
        }
        else if (c == 's') {
            if (i + 1 < flen && f[i+1] == 'g') { k = N833_SG; len = 2; }
            else k = N833_S;
        }
        else if (c == 'M' && i + 1 < flen && f[i+1] == 'I') { k = N833_MI; len = 2; }
        else if (c == 'm' && i + 1 < flen && f[i+1] == 'i') { k = N833_MI; len = 2; }
        else if (c == 'P' && i + 1 < flen && f[i+1] == 'L') { k = N833_PL; len = 2; }
        else if (c == 'p' && i + 1 < flen && f[i+1] == 'l') { k = N833_PL; len = 2; }
        else if (c == 'P' && i + 1 < flen && f[i+1] == 'R') { k = N833_PR; len = 2; }
        else if (c == 'p' && i + 1 < flen && f[i+1] == 'r') { k = N833_PR; len = 2; }
        else if (c == 'R' && i + 1 < flen && f[i+1] == 'N') { k = N833_RN; len = 2; }
        else if (c == 'r' && i + 1 < flen && f[i+1] == 'n') { k = N833_rn; len = 2; }
        else if (c == 'T' && i + 1 < flen && f[i+1] == 'H') { k = N833_TH; len = 2; }
        else if (c == 't' && i + 1 < flen && f[i+1] == 'h') { k = N833_th; len = 2; }
        else if (c == 'S' && i + 1 < flen && f[i+1] == 'P') { k = N833_S; len = 2; }  /* SP: als S */
        else if (c == 'F' && i + 1 < flen && f[i+1] == 'M') { k = N833_FM; len = 2; }
        else if (c == 'f' && i + 1 < flen && f[i+1] == 'm') { k = N833_FM; len = 2; }
        else if ((c == 'E' || c == 'e') && i + 3 < flen
                 && f[i+1] == 'E' && f[i+2] == 'E' && f[i+3] == 'E') { k = N833_E; len = 4; }
        else if ((c == 'e') && i + 3 < flen
                 && f[i+1] == 'e' && f[i+2] == 'e' && f[i+3] == 'e') { k = N833_E; len = 4; }
        else { k = N833_CH; nodes[nn].ch = c; }
        nodes[nn].kind = k; nn++; i += len;
    }
    return nn;
}

/* NUMDesc_prepare-port: pre/post/zero/lsign-telling per node. */
static void ndb833_desc_prepare(ndb833_numdesc *num, int kind) {
    switch (kind) {
    case N833_9:
        if (num->flags & N833_F_DECIMAL) ++num->post;
        else if (num->flags & N833_F_MULTI) ++num->multi;
        else ++num->pre;
        break;
    case N833_0:
        if (!(num->flags & N833_F_ZERO) && !(num->flags & N833_F_DECIMAL)) {
            num->flags |= N833_F_ZERO;
            num->zero_start = num->pre + 1;
        }
        if (!(num->flags & N833_F_DECIMAL)) ++num->pre;
        else ++num->post;
        num->zero_end = num->pre + num->post;
        break;
    case N833_D:
        num->flags |= N833_F_LDEC;
        /* fall through */
    case N833_DOT:
        num->flags |= N833_F_DECIMAL;
        break;
    case N833_FM:
        num->flags |= N833_F_FILL;
        break;
    case N833_S:
        if (!(num->flags & N833_F_DECIMAL)) {
            num->lsign = N833_LSIGN_PRE;
            num->pre_lsign_num = num->pre;
            num->flags |= N833_F_LSIGN;
        } else if (num->lsign == 0) {
            num->lsign = N833_LSIGN_POST;
            num->flags |= N833_F_LSIGN;
        }
        break;
    case N833_MI:
        num->flags |= N833_F_MINUS;
        if (num->flags & N833_F_DECIMAL) num->flags |= N833_F_LDEC; /* MINUS_POST marker niet nodig */
        break;
    case N833_PL:
        num->flags |= N833_F_PLUS;
        break;
    case N833_SG:
        num->flags |= N833_F_MINUS;
        num->flags |= N833_F_PLUS;
        break;
    case N833_PR:
        num->flags |= N833_F_BRACKET;
        break;
    case N833_RN:
    case N833_rn:
        num->flags |= N833_F_ROMAN;
        break;
    case N833_V:
        num->flags |= N833_F_MULTI;
        break;
    case N833_E:
        num->flags |= N833_F_EEEE;
        break;
    default:
        break;
    }
}
/* internal-ref: NUMDesc_prepare-pariteit voor to_char(numeric, fmt).
 * Port van de internal-ref-validatiepass (to_number-pad) naar het
 * to_char-num-pad: illegale patroon-combinaties die PG 18.1 met 42601
 * weigert, werden hier STIL geaccepteerd (internal-ref-klasse, internal-ref-rest).
 * Self-contained scan over de raw format-string (806-stijl) en NIET
 * over de 833-node-array: de 833-tokenizer heeft geen SP-token (de
 * 'S'+P2-branch is onbereikbaar — 'S' matched eerder), dus SP zou als
 * S-node overkomen en vals err 4/5/11 geven op legale patronen
 * (orakel: SP9999PR en 9999SPPR zijn legaal, '   42 ').
 * Orakel :54330 (59 metingen, run-scratch/noo1043/):
 *   - 9/0 na PR-token (PR9999, 9PR9, 99PR999, FMPR9999, pr9999, ...):
 *     "9" must be ahead of "PR"
 *   - PR + S/PL/MI/SG: cannot use "PR" and "S"/"PL"/"MI"/"SG" together
 *   - S + PL/MI/SG/PR: cannot use "S" and "PL"/"MI"/"SG"/"PR" together
 *   - S twice, V+decimal, multiple decimals, RN twice, EEEE-not-last:
 *     bestaande 806-foutcodes (ndb806_err_msg).
 * Quoted literals zijn geen NUM-tokens — '"PR"9999' is legaal
 * (orakel: 'PR   42'). EEEE-input-regel (0A000) geldt hier NIET
 * (alleen voor to_number-input).
 * Retour: 0 = ok, anders 806-foutcode.
 */
static int ndb1043_fmt_check(const char *f, int64_t flen) {
    if (!f || flen <= 0 || flen > 128) return 0;
    int f2 = 0, lsign2 = 0, roman2 = 0, eeee2 = 0;
    int64_t i = 0;
    while (i < flen) {
        char c = f[i];
        int64_t adv = 1;
        int k; /* 0=neutral, 1=9/0, 2=dec, 3=S, 4=MI, 5=PL, 6=SG, 7=PR,
                * 8=RN, 9=V, 10=EEEE */
        k = 0;
        if (c == '"') {                     /* quoted literal: neutral */
            i++;
            while (i < flen && f[i] != '"') i++;
            if (i < flen) i++;
            continue;
        }
        if (c == '9' || c == '0') k = 1;
        else if (c == '.' ) k = 2;
        else if (c == 'D' || c == 'd') k = 2;
        else if (c == 'S' || c == 's') {
            if (i + 1 < flen && (f[i+1] == 'G' || f[i+1] == 'g')) { k = 6; adv = 2; }
            else if (i + 1 < flen && (f[i+1] == 'P' || f[i+1] == 'p')) { k = 0; adv = 2; } /* SP: modifier, neutral */
            else k = 3;
        }
        else if (c == 'M' || c == 'm') {
            if (i + 1 < flen && (f[i+1] == 'I' || f[i+1] == 'i')) { k = 4; adv = 2; }
        }
        else if (c == 'P' || c == 'p') {
            if (i + 1 < flen && (f[i+1] == 'L' || f[i+1] == 'l')) { k = 5; adv = 2; }
            else if (i + 1 < flen && (f[i+1] == 'R' || f[i+1] == 'r')) { k = 7; adv = 2; }
        }
        else if (c == 'R' || c == 'r') {
            if (i + 1 < flen && (f[i+1] == 'N' || f[i+1] == 'n')) { k = 8; adv = 2; }
        }
        else if (c == 'V' || c == 'v') k = 9;
        else if ((c == 'E' || c == 'e') && i + 3 < flen
                 && (f[i+1] == 'E' || f[i+1] == 'e') && (f[i+2] == 'E' || f[i+2] == 'e')
                 && (f[i+3] == 'E' || f[i+3] == 'e')) { k = 10; adv = 4; }
        switch (k) {
        case 1:
            if (f2 & N833_F_BRACKET) return 10;
            break;
        case 2:
            if (f2 & N833_F_DECIMAL) return 3;
            if (f2 & N833_F_MULTI)   return 9;
            f2 |= N833_F_DECIMAL;
            break;
        case 3:
            if (f2 & N833_F_LSIGN) return 4;
            if (f2 & (N833_F_PLUS|N833_F_MINUS|N833_F_BRACKET)) return 5;
            if (!(f2 & N833_F_DECIMAL)) { lsign2 = N833_LSIGN_PRE;  f2 |= N833_F_LSIGN; }
            else if (lsign2 == 0)       { lsign2 = N833_LSIGN_POST; f2 |= N833_F_LSIGN; }
            break;
        case 4:
            if (f2 & N833_F_LSIGN) return 6;
            f2 |= N833_F_MINUS;
            break;
        case 5:
            if (f2 & N833_F_LSIGN) return 7;
            f2 |= N833_F_PLUS;
            break;
        case 6:
            if (f2 & N833_F_LSIGN) return 8;
            f2 |= N833_F_MINUS | N833_F_PLUS;
            break;
        case 7:
            if (f2 & (N833_F_LSIGN|N833_F_PLUS|N833_F_MINUS)) return 11;
            f2 |= N833_F_BRACKET;
            break;
        case 8:
            if (roman2) return 12;
            roman2 = 1;
            break;
        case 9:
            if (f2 & N833_F_DECIMAL) return 9;
            f2 |= N833_F_MULTI;
            break;
        case 10:
            eeee2 = 1;
            break;
        default:
            break;
        }
        if (eeee2 && k != 10) return 13;
        i += adv;
    }
    if (eeee2 && flen > 0) {
        /* laatste niet-quoted token moet EEEE zijn */
        int64_t j = flen;
        int last_ok = 0;
        if (j >= 4 && (f[j-4]=='E'||f[j-4]=='e') && (f[j-3]=='E'||f[j-3]=='e')
            && (f[j-2]=='E'||f[j-2]=='e') && (f[j-1]=='E'||f[j-1]=='e')) last_ok = 1;
        if (f[flen-1] == '"') last_ok = 1; /* trailing literal: PG staat
            '"999.99EEEE".'-achtige vormen toe; conservative toestaan */
        if (!last_ok) return 13;
    }
    return 0;
}

/* internal-ref: patroon-foutcode van ndb569_to_char_num (0 = geen).
 * 806-foutcode-familie; bericht via ndb806_err_msg (executor) en
 * wire-classify 42601. Sticky tot de volgende to_char-num call. */
static int g_noo1043_err = 0;

int64_t ndb1043_err_get(void) { return (int64_t)g_noo1043_err; }
void ndb1043_err_clear(void) { g_noo1043_err = 0; }
/* internal-ref chunk 4b: NUM_processor-to_char (PG18 formatting.c port).
 * Exact kalibratie: 49 metingen :54330 (oracle_833g/h/i.py), zie
 * - S = LSIGN: anker aan getal (PRE vóór digits / POST via pre_lsign_num-flip)
 * - SG/MI/PL/PR = vaste kolommen op tokenpositie
 * - sign-kolom gevallen binnen numpart (num_curr >= out_pre_spaces)
 * - PREDEC-ruimte ('0.5' → '  .5') blokkeert sign tot de punt-node
 */
static char *ndb833_last_relevant(char *num) {
    char *result, *p = strchr(num, '.');
    if (!p) return NULL;
    result = p;
    while (*(++p)) { if (*p != '0') result = p; }
    return result;
}

static const char *ndb833_get_th(const char *num, int upper) {
    int len = (int)strlen(num);
    char last;
    if (len < 1) return upper ? "TH" : "th";
    last = num[len - 1];
    if (last < '0' || last > '9') return upper ? "TH" : "th";
    if (len > 1 && num[len - 2] == '1') last = '0';
    switch (last) {
    case '1': return upper ? "ST" : "st";
    case '2': return upper ? "ND" : "nd";
    case '3': return upper ? "RD" : "rd";
    default:  return upper ? "TH" : "th";
    }
}

#define N833_OUT(c) do { \
    if (out_p < out_end) { *out_p = (char)(c); } \
    ++out_p; \
} while (0)
/* PG-conventie: switch-break cases (COMMA/G/L/MI/PL/SG) schrijven 1 char
 * ZONDER te advance'en; de loop-end out_p++ doet dat. N833_OUT (met
 * advance) is alleen voor continue-cases (numpart/CH/TH/RN-achtigen). */

static int ndb833_numproc(const ndb833_node *nodes, int nn,
                          ndb833_numdesc *Num,
                          const char *number, int out_pre_spaces, int sign,
                          char *out, int outsz) {
    int num_count, num_curr = 0, num_in = 0, sign_wrote = 0, end;
    const char *number_p;
    char *last_relevant = NULL;
    char *out_p = out;
    char *out_end = out + outsz - 1;
    const char *L_neg = "-", *L_pos = "+", *L_dec = ".", *L_thou = ",";
    int i, outsz_final;

    if (Num->zero_start) --Num->zero_start;

    if (Num->flags & N833_F_EEEE) {
        int n = (int)strlen(number);
        if (n > outsz - 1) n = outsz - 1;
        memcpy(out, number, (size_t)n);
        out[n] = 0;
        return n;
    }

    if ((Num->flags & N833_F_PLUS) || (Num->flags & N833_F_MINUS)) {
        if ((Num->flags & N833_F_PLUS) && !(Num->flags & N833_F_MINUS))
            sign_wrote = 0;              /* PL: sign nodig */
        else
            sign_wrote = 1;              /* MI/SG/PR: token schrijft zelf */
    } else {
        if (sign == '+' && (Num->flags & N833_F_FILL)
            && !(Num->flags & N833_F_LSIGN))
            sign_wrote = 1;
        else
            sign_wrote = 0;
        if (Num->lsign == N833_LSIGN_PRE && Num->pre == Num->pre_lsign_num)
            Num->lsign = N833_LSIGN_POST;
    }

    num_count = Num->post + Num->pre - 1;

    if ((Num->flags & N833_F_FILL) && (Num->flags & N833_F_DECIMAL)) {
        last_relevant = ndb833_last_relevant((char *)number);
        if (last_relevant && Num->zero_end > out_pre_spaces) {
            int lzp = (int)strlen(number) - 1;
            char *last_zero;
            if (lzp > Num->zero_end - out_pre_spaces) lzp = Num->zero_end - out_pre_spaces;
            last_zero = (char *)number + lzp;
            if (last_relevant < last_zero) last_relevant = last_zero;
        }
    }

    if (!sign_wrote && out_pre_spaces == 0)
        ++num_count;

    number_p = number;

    for (i = 0; i < nn; i++) {
        int id = nodes[i].kind;
        switch (id) {
        case N833_9: case N833_0: case N833_DOT: case N833_D: {
            int is_predec;
            num_in = 0;
            is_predec = (!(Num->flags & N833_F_ZERO)
                         && number == number_p && *number == '0'
                         && Num->post != 0);
            if (!sign_wrote
                && (num_curr >= out_pre_spaces
                    || ((Num->flags & N833_F_ZERO) && Num->zero_start == num_curr))
                && (!is_predec
                    || (last_relevant && *last_relevant == '.'))) {
                if ((Num->flags & N833_F_LSIGN)) {
                    if (Num->lsign == N833_LSIGN_PRE) {
                        const char *sym = (sign == '-') ? L_neg : L_pos;
                        while (*sym) { N833_OUT(*sym); sym++; }
                        sign_wrote = 1;
                    }
                } else if (Num->flags & N833_F_BRACKET) {
                    N833_OUT(sign == '+' ? ' ' : '<');
                    sign_wrote = 1;
                } else if (sign == '+') {
                    if (!(Num->flags & N833_F_FILL)) { N833_OUT(' '); }
                    sign_wrote = 1;
                } else if (sign == '-') {
                    N833_OUT('-');
                    sign_wrote = 1;
                }
            }
            if (num_curr < out_pre_spaces
                && (Num->zero_start > num_curr || !(Num->flags & N833_F_ZERO))) {
                if (!(Num->flags & N833_F_FILL)) { N833_OUT(' '); }
            } else if ((Num->flags & N833_F_ZERO)
                       && num_curr < out_pre_spaces
                       && Num->zero_start <= num_curr) {
                N833_OUT('0');
                num_in = 1;
            } else {
                if (*number_p == '.') {
                    if (!last_relevant || *last_relevant != '.') {
                        N833_OUT(*L_dec);
                    } else if ((Num->flags & N833_F_FILL)
                               && last_relevant && *last_relevant == '.') {
                        N833_OUT(*L_dec);
                    }
                } else {
                    if (last_relevant && number_p > last_relevant && id != N833_0) {
                        /* onderdrukte trailing nul */
                    } else if (is_predec) {
                        if (!(Num->flags & N833_F_FILL)) {
                            N833_OUT(' ');
                        } else if (last_relevant && *last_relevant == '.') {
                            N833_OUT('0');
                        }
                    } else {
                        N833_OUT(*number_p);
                        num_in = 1;
                    }
                }
                if (*number_p) ++number_p;
            }
            end = num_count + (out_pre_spaces ? 1 : 0)
                  + ((Num->flags & N833_F_DECIMAL) ? 1 : 0);
            if (last_relevant && (const char *)last_relevant == number_p)
                end = num_curr;
            if (num_curr + 1 == end) {
                if (sign_wrote && (Num->flags & N833_F_BRACKET)) {
                    N833_OUT(sign == '+' ? ' ' : '>');
                } else if ((Num->flags & N833_F_LSIGN)
                           && Num->lsign == N833_LSIGN_POST) {
                    const char *sym = (sign == '-') ? L_neg : L_pos;
                    while (*sym) { N833_OUT(*sym); sym++; }
                }
            }
            ++num_curr;
            continue;            /* numpart: geen out_p++ aan het slot */
        }
        case N833_COMMA:
            if (!num_in) {
                if (Num->flags & N833_F_FILL) continue;
                if (out_p < out_end) *out_p = ' ';
            } else {
                if (out_p < out_end) *out_p = ',';
            }
            break;
        case N833_G:
            if (!num_in) {
                if (Num->flags & N833_F_FILL) continue;
                if (out_p < out_end) *out_p = ' ';
            } else {
                if (out_p < out_end) *out_p = *L_thou;
            }
            break;
        case N833_L:
            if (out_p < out_end) *out_p = ' ';   /* C-locale currency */
            break;
        case N833_RN: case N833_rn: {
            char rom[16];
            const char *src = number;   /* numstr = roman of '#'-vulling */
            int rl = (int)strlen(src);
            int pad = (Num->flags & N833_F_FILL) ? 0 : (15 - rl);
            int k;
            if (pad > 0) { for (k = 0; k < pad; k++) N833_OUT(' '); }
            for (k = 0; k < rl; k++) {
                char rc = src[k];
                if (id == N833_rn && rc >= 'A' && rc <= 'Z') rc = (char)(rc + 32);
                N833_OUT(rc);
            }
            (void)rom;
            continue;
        }
        case N833_TH: case N833_th: {
            if ((Num->flags & N833_F_ROMAN) || *number == '#'
                || sign == '-' || (Num->flags & N833_F_DECIMAL))
                continue;
            {
                const char *th = ndb833_get_th(number, id == N833_TH);
                while (*th) { N833_OUT(*th); th++; }
            }
            continue;
        }
        case N833_MI:
            if (sign == '-') { if (out_p < out_end) *out_p = '-'; }
            else if (Num->flags & N833_F_FILL) { continue; }
            else { if (out_p < out_end) *out_p = ' '; }
            break;
        case N833_PL:
            if (sign == '+') { if (out_p < out_end) *out_p = '+'; }
            else if (Num->flags & N833_F_FILL) { continue; }
            else { if (out_p < out_end) *out_p = ' '; }
            break;
        case N833_SG:
            if (out_p < out_end) *out_p = (char)sign;
            break;
        default:
            /* N833_CH, N833_FM, N833_B, N833_C, N833_V, N833_S, N833_PR,
             * N833_E: geen directe output (PG: default -> continue). */
            if (id == N833_CH) { N833_OUT(nodes[i].ch); }
            continue;
        }
        out_p++;                  /* switch-break: 1 kolom gevuld */
    }
    outsz_final = (int)(out_p - out);
    if (outsz_final > outsz - 1) outsz_final = outsz - 1;
    out[outsz_final] = 0;
    return outsz_final;
}

int64_t ndb569_to_char(int64_t sptr, int64_t slen,
                       int64_t fptr, int64_t flen) {
    const char *s = (const char *)(intptr_t)sptr;
    const char *f = (const char *)(intptr_t)fptr;
    ndb833_dt dt;
    char out[512];
    int op = 0;
    int64_t fi = 0;
    int pending_fm = 0;
    int h12, ssss, ssss5;
    long long jdn;
    int iso_y, iso_w, iso_dow, iso_doy;
    long long last_num_val = 0;

    if (!s || !f || slen < 10 || flen <= 0) return 0;
    if (!ndb833_parse_stamp(s, (int)slen, &dt)) return 0;
    h12 = dt.h % 12;
    if (h12 == 0) h12 = 12;
    ssss = dt.h * 3600 + dt.mi * 60 + dt.sec;
    ssss5 = ssss;
    jdn = dt.days + 2440588;
    ndb833_iso_week(&dt, &iso_y, &iso_w, &iso_dow, &iso_doy);

#define NDB833_PUT(chr) do { if (op < 500) out[op++] = (char)(chr); } while (0)
#define NDB833_PUTS(str) do { const char *q_ = (str); while (*q_) { NDB833_PUT(*q_); q_++; } } while (0)
#define NDB833_EMIT_NUM(v, w, zp) do { char tb_[32]; int n_; last_num_val = (long long)(v); n_ = ndb833_itoa_pad((long long)(v), (w), (zp), tb_, 32); int k_; for (k_ = 0; k_ < n_; k_++) NDB833_PUT(tb_[k_]); } while (0)

    while (fi < flen) {
        char c = f[fi];
        int fm, L = 0, is_num_tok = 0, tok_kind = 0;
        if (op >= 500) break;
        /* gequote letterlijke tekst */
        if (c == '"') {
            fi++;
            if (pending_fm) { /* FM wordt verbruikt door 1e char-node */
                if (fi < flen && f[fi] != '"') { pending_fm = 0; }
            }
            while (fi < flen && f[fi] != '"') { NDB833_PUT(f[fi]); fi++; }
            if (fi < flen) fi++;
            continue;
        }
        /* FM/FX-prefix: FM zet fill-mode voor de volgende node */
        if ((c == 'F' || c == 'f') && fi + 1 < flen
            && (f[fi+1] == 'M' || f[fi+1] == 'm')) {
            pending_fm = 1; fi += 2; continue;
        }
        if ((c == 'F' || c == 'f') && fi + 1 < flen
            && (f[fi+1] == 'X' || f[fi+1] == 'x')) {
            fi += 2; continue;               /* FX: verbruikt, geen output */
        }
        fm = pending_fm;

        /* --- meridiem AM/A.M./PM/P.M. (internal-ref fix4) ---
         * PG DCH_PM/DCH_P.M.: token begint met A of P (+32 lower),
         * optionele '.', dan M, optionele '.'. Output is DYNAMISCH op
         * het uur (<12 -> A-variant, >=12 -> P-variant) — het patroon
         * kiest alleen vorm (dots) + casing per letter (UPPER/lower;
         * mixed-case zoals 'A.m.' is geen token en valt door naar
         * letterlijk). Oracle: 'P.M.' @09:12 -> 'A.M.', 'A.m.' -> 'A.m.'.
         */
        if ((c == 'A' || c == 'a' || c == 'P' || c == 'p') && fi + 1 < flen) {
            int dot4 = (fi + 1 < flen && f[fi+1] == '.') ? 1 : 0;
            int mpos = fi + 1 + (dot4 ? 1 : 0);
            if (mpos < flen && (f[mpos] == 'M' || f[mpos] == 'm')
                && (!dot4 || (mpos + 1 < flen && f[mpos+1] == '.'))) {
                int up1 = (c >= 'A' && c <= 'Z');
                int up2 = (f[mpos] >= 'A' && f[mpos] <= 'Z');
                /* mixed-case (A.m. / p.M) = geen PG-token: alleen
                 * echt UPPER of echt lower is een token. */
                if (up1 == up2) {
                    int pm = (dt.h >= 12);
                    char l1 = pm ? (up1 ? 'P' : 'p') : (up1 ? 'A' : 'a');
                    char l2 = up2 ? 'M' : 'm';
                    NDB833_PUT(l1);
                    if (dot4) NDB833_PUT('.');
                    NDB833_PUT(l2);
                    if (dot4) NDB833_PUT('.');
                    fi = mpos + 1 + (dot4 ? 1 : 0);
                    pending_fm = 0;
                    continue;
                }
            }
        }
        /* --- era AD/A.D./BC/B.C. --- */
        if (c == 'A' || c == 'a' || c == 'B' || c == 'b') {
            int j = fi + 1, dot1 = 0, dot2 = 0, kind = -1;
            if (j < flen && f[j] == '.') { dot1 = 1; j++; }
            if (j < flen && (f[j] == 'D' || f[j] == 'd')) { kind = 0; j++; }
            else if (j < flen && (f[j] == 'C' || f[j] == 'c')) { kind = 1; j++; }
            if (kind >= 0) {
                if (j < flen && f[j] == '.') { dot2 = 1; j++; }
                {
                    int up = (c >= 'A' && c <= 'Z');
                    int ad = (dt.y > 0);
                    char l1 = ad ? 'A' : 'B';
                    char l2 = ad ? 'D' : 'C';
                    NDB833_PUT(up ? l1 : (char)(l1 + 32));
                    if (dot1) NDB833_PUT('.');
                    NDB833_PUT(up ? l2 : (char)(l2 + 32));
                    if (dot2) NDB833_PUT('.');
                    fi = j;
                    pending_fm = 0;
                    continue;
                }
            }
        }
        /* --- FF1..FF6: fractionele seconden, TRUNCATIE (internal-ref;
         * orakel PG18 :54330: .789123 FF1..FF6 -> 7/78/789/7891/78912/789123,
         * .9995 MS -> 999; input zonder fractie -> nullen). --- */
        if ((c == 'F' || c == 'f') && fi + 2 < flen
            && (f[fi+1] == 'F' || f[fi+1] == 'f')
            && f[fi+2] >= '1' && f[fi+2] <= '6') {
            int nd = f[fi+2] - '0';
            int div908 = 1, t908;
            for (t908 = 0; t908 < 6 - nd; t908++) div908 *= 10;
            NDB833_EMIT_NUM(dt.usec / div908, nd, 1);
            fi += 3; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- OF: utc-offset --- */
        if ((c == 'O' || c == 'o') && fi + 1 < flen
            && (f[fi+1] == 'F' || f[fi+1] == 'f')) {
            NDB833_PUTS("+00");
            fi += 2;
            pending_fm = 0;
            continue;
        }
        /* --- TZH/TZM --- */
        if ((c == 'T' || c == 't') && fi + 2 < flen
            && (f[fi+1] == 'Z' || f[fi+1] == 'z')
            && (f[fi+2] == 'H' || f[fi+2] == 'h' || f[fi+2] == 'M' || f[fi+2] == 'm')) {
            NDB833_EMIT_NUM(0, 2, !fm);
            fi += 3;
            pending_fm = 0;
            continue;
        }
        /* --- DAY/Day/day --- */
        if ((c == 'D' || c == 'd') && fi + 2 < flen
            && (f[fi+1] == 'A' || f[fi+1] == 'a')
            && (f[fi+2] == 'Y' || f[fi+2] == 'y')) {
            const char *nm = ndb569_wday_full[dt.wday];
            int nl = (int)strlen(nm);
            int all_up = (f[fi] == 'D' && f[fi+1] == 'A' && f[fi+2] == 'Y');
            int all_lo = (f[fi] == 'd' && f[fi+1] == 'a' && f[fi+2] == 'y');
            int k;
            for (k = 0; k < nl; k++) {
                char oc = nm[k];
                if (all_up) oc = (char)(oc >= 'a' && oc <= 'z' ? oc - 32 : oc);
                if (all_lo) oc = (char)(oc >= 'A' && oc <= 'Z' ? oc + 32 : oc);
                NDB833_PUT(oc);
            }
            if (!fm) { while (nl < 9) { NDB833_PUT(' '); nl++; } }
            fi += 3;
            if (fi + 1 < flen && ((f[fi] == 'T' && f[fi+1] == 'H') || (f[fi] == 't' && f[fi+1] == 'h'))) fi += 2;
            pending_fm = 0;
            continue;
        }
        /* --- DY/Dy/dy --- */
        if ((c == 'D' || c == 'd') && fi + 1 < flen
            && (f[fi+1] == 'Y' || f[fi+1] == 'y')) {
            const char *nm = ndb569_wday_short[dt.wday];
            int all_up = (f[fi] == 'D' && f[fi+1] == 'Y');
            int all_lo = (f[fi] == 'd' && f[fi+1] == 'y');
            int k;
            for (k = 0; k < 3; k++) {
                char oc = nm[k];
                if (all_up) oc = (char)(oc >= 'a' && oc <= 'z' ? oc - 32 : oc);
                if (all_lo) oc = (char)(oc >= 'A' && oc <= 'Z' ? oc + 32 : oc);
                NDB833_PUT(oc);
            }
            fi += 2;
            pending_fm = 0;
            continue;
        }
        /* --- MONTH/Month/month --- */
        if ((c == 'M' || c == 'm') && fi + 4 < flen
            && (f[fi+1] == 'O' || f[fi+1] == 'o')
            && (f[fi+2] == 'N' || f[fi+2] == 'n')
            && (f[fi+3] == 'T' || f[fi+3] == 't')
            && (f[fi+4] == 'H' || f[fi+4] == 'h')) {
            const char *nm = ndb569_month_full[dt.mo >= 1 && dt.mo <= 12 ? dt.mo - 1 : 0];
            int nl = (int)strlen(nm);
            int all_up = (f[fi] == 'M' && f[fi+1] == 'O' && f[fi+2] == 'N'
                          && f[fi+3] == 'T' && f[fi+4] == 'H');
            int all_lo = (f[fi] == 'm' && f[fi+1] == 'o' && f[fi+2] == 'n'
                          && f[fi+3] == 't' && f[fi+4] == 'h');
            int k;
            for (k = 0; k < nl; k++) {
                char oc = nm[k];
                if (all_up) oc = (char)(oc >= 'a' && oc <= 'z' ? oc - 32 : oc);
                if (all_lo) oc = (char)(oc >= 'A' && oc <= 'Z' ? oc + 32 : oc);
                NDB833_PUT(oc);
            }
            if (!fm) { while (nl < 9) { NDB833_PUT(' '); nl++; } }
            fi += 5;
            if (fi + 1 < flen && ((f[fi] == 'T' && f[fi+1] == 'H') || (f[fi] == 't' && f[fi+1] == 'h'))) fi += 2;
            pending_fm = 0;
            continue;
        }
        /* --- MON/Mon/mon --- */
        if ((c == 'M' || c == 'm') && fi + 2 < flen
            && (f[fi+1] == 'O' || f[fi+1] == 'o')
            && (f[fi+2] == 'N' || f[fi+2] == 'n')) {
            const char *nm = ndb569_month_short[dt.mo >= 1 && dt.mo <= 12 ? dt.mo - 1 : 0];
            int all_up = (f[fi] == 'M' && f[fi+1] == 'O' && f[fi+2] == 'N');
            int all_lo = (f[fi] == 'm' && f[fi+1] == 'o' && f[fi+2] == 'n');
            int k;
            for (k = 0; k < 3; k++) {
                char oc = nm[k];
                if (all_up) oc = (char)(oc >= 'a' && oc <= 'z' ? oc - 32 : oc);
                if (all_lo) oc = (char)(oc >= 'A' && oc <= 'Z' ? oc + 32 : oc);
                NDB833_PUT(oc);
            }
            fi += 3;
            pending_fm = 0;
            continue;
        }
        /* --- RM/rm: romeinse maand, breedte 4 --- */
        if ((c == 'R' || c == 'r') && fi + 1 < flen
            && (f[fi+1] == 'M' || f[fi+1] == 'm')) {
            char rb[24];
            int rl = ndb833_roman(dt.mo, (c == 'r' || f[fi+1] == 'm') ? 1 : 0, rb);
            int k;
            if (rl > 0) {
                for (k = 0; k < rl; k++) NDB833_PUT(rb[k]);
                if (!fm) { while (rl < 4) { NDB833_PUT(' '); rl++; } }
            }
            fi += 2;
            pending_fm = 0;
            continue;
        }
        /* --- MI: minuten --- */
        if ((c == 'M' || c == 'm') && fi + 1 < flen
            && (f[fi+1] == 'I' || f[fi+1] == 'i')) {
            NDB833_EMIT_NUM(dt.mi, (fm ? 1 : 2), !fm);
            fi += 2; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- MS: milliseconden (truncatie, internal-ref) --- */
        if ((c == 'M' || c == 'm') && fi + 1 < flen
            && (f[fi+1] == 'S' || f[fi+1] == 's')) {
            NDB833_EMIT_NUM(dt.usec / 1000, 3, 1);
            fi += 2; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- MM: maand numeriek --- */
        if ((c == 'M' || c == 'm')
            && fi + 1 < flen && (f[fi+1] == 'M' || f[fi+1] == 'm')) {
            NDB833_EMIT_NUM(dt.mo, (fm ? 1 : 2), !fm);
            fi += 2; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- US: microseconden (internal-ref) --- */
        if ((c == 'U' || c == 'u') && fi + 1 < flen
            && (f[fi+1] == 'S' || f[fi+1] == 's')) {
            NDB833_EMIT_NUM(dt.usec, 6, 1);
            fi += 2; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- Y,YYY --- */
        if ((c == 'Y' || c == 'y') && fi + 4 < flen && f[fi+1] == ','
            && (f[fi+2] == 'Y' || f[fi+2] == 'y')
            && (f[fi+3] == 'Y' || f[fi+3] == 'y')
            && (f[fi+4] == 'Y' || f[fi+4] == 'y')) {
            NDB833_EMIT_NUM(dt.y / 1000, 1, 1);
            NDB833_PUT(',');
            NDB833_EMIT_NUM(dt.y % 1000, 3, 1);
            fi += 5; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- Y/YY/YYY/YYYY --- */
        if (c == 'Y' || c == 'y') {
            int64_t n = 1;
            while (fi + n < flen && (f[fi+n] == 'Y' || f[fi+n] == 'y')) n++;
            if (n >= 4) NDB833_EMIT_NUM(dt.y, (int)n, 1);
            else if (n == 3) NDB833_EMIT_NUM(dt.y % 1000, 3, 1);
            else if (n == 2) NDB833_EMIT_NUM(dt.y % 100, 2, 1);
            else NDB833_EMIT_NUM(dt.y % 10, 1, 0);
            fi += n; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- Q: kwartaal --- */
        if (c == 'Q' || c == 'q') {
            NDB833_EMIT_NUM((dt.mo - 1) / 3 + 1, 1, 0);
            fi += 1; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- CC: eeuw --- */
        if ((c == 'C' || c == 'c') && fi + 1 < flen
            && (f[fi+1] == 'C' || f[fi+1] == 'c')) {
            NDB833_EMIT_NUM((dt.y + 99) / 100, 2, 1);
            fi += 2; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- J: juliaanse dag --- */
        if (c == 'J' || c == 'j') {
            NDB833_EMIT_NUM(jdn, 7, 1);
            fi += 1; tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- WW: week van jaar / W: week van maand --- */
        if (c == 'W' || c == 'w') {
            if (fi + 1 < flen && (f[fi+1] == 'W' || f[fi+1] == 'w')) {
                NDB833_EMIT_NUM((dt.yday - 1) / 7 + 1, (fm ? 1 : 2), !fm);
                fi += 2;
            } else {
                NDB833_EMIT_NUM((dt.d - 1) / 7 + 1, 1, 0);
                fi += 1;
            }
            tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- DDD/DD/D --- */
        if (c == 'D' || c == 'd') {
            if (fi + 2 < flen && (f[fi+1] == 'D' || f[fi+1] == 'd')
                && (f[fi+2] == 'D' || f[fi+2] == 'd')) {
                NDB833_EMIT_NUM(dt.yday, (fm ? 1 : 3), !fm);
                fi += 3;
            } else if (fi + 1 < flen && (f[fi+1] == 'D' || f[fi+1] == 'd')) {
                NDB833_EMIT_NUM(dt.d, (fm ? 1 : 2), !fm);
                fi += 2;
            } else {
                NDB833_EMIT_NUM(dt.wday + 1, 1, 0);
                fi += 1;
            }
            tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- HH24/HH12/HH/H --- */
        if (c == 'H' || c == 'h') {
            if (fi + 3 < flen && (f[fi+1] == 'H' || f[fi+1] == 'h')
                && f[fi+2] == '2' && f[fi+3] == '4') {
                NDB833_EMIT_NUM(dt.h, (fm ? 1 : 2), !fm);
                fi += 4;
            } else if (fi + 3 < flen && (f[fi+1] == 'H' || f[fi+1] == 'h')
                && f[fi+2] == '1' && f[fi+3] == '2') {
                NDB833_EMIT_NUM(h12, (fm ? 1 : 2), !fm);
                fi += 4;
            } else if (fi + 1 < flen && (f[fi+1] == 'H' || f[fi+1] == 'h')) {
                NDB833_EMIT_NUM(h12, (fm ? 1 : 2), !fm);
                fi += 2;
            } else {
                NDB833_PUT(c);
                fi += 1;
                pending_fm = 0;
                continue;
            }
            tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- SSSSS/SSSS/SS --- */
        if (c == 'S' || c == 's') {
            if (fi + 4 < flen && (f[fi+1] == 'S' || f[fi+1] == 's')
                && (f[fi+2] == 'S' || f[fi+2] == 's')
                && (f[fi+3] == 'S' || f[fi+3] == 's')
                && (f[fi+4] == 'S' || f[fi+4] == 's')) {
                /* internal-ref fix4: PG SSSSS = plain itoa, nooit gepadt
                 * (oracle: time '00:00:00' -> '0', '09:00' -> '32400'). */
                NDB833_EMIT_NUM(ssss5, 1, 0);
                fi += 5;
            } else if (fi + 3 < flen && (f[fi+1] == 'S' || f[fi+1] == 's')
                && (f[fi+2] == 'S' || f[fi+2] == 's')
                && (f[fi+3] == 'S' || f[fi+3] == 's')) {
                /* internal-ref fix4: zie SSSSS — plain itoa, geen width-4 pad. */
                NDB833_EMIT_NUM(ssss, 1, 0);
                fi += 4;
            } else if (fi + 1 < flen && (f[fi+1] == 'S' || f[fi+1] == 's')) {
                NDB833_EMIT_NUM(dt.sec, (fm ? 1 : 2), !fm);
                fi += 2;
            } else {
                NDB833_PUT(c);
                fi += 1;
                pending_fm = 0;
                continue;
            }
            tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* --- ISO-familie: IYYY/IYY/IY/IDDD/ID/IW --- */
        if (c == 'I' || c == 'i') {
            if (fi + 3 < flen && (f[fi+1] == 'Y' || f[fi+1] == 'y')
                && (f[fi+2] == 'Y' || f[fi+2] == 'y')
                && (f[fi+3] == 'Y' || f[fi+3] == 'y')) {
                NDB833_EMIT_NUM(iso_y, 4, 1);
                fi += 4;
            } else if (fi + 2 < flen && (f[fi+1] == 'Y' || f[fi+1] == 'y')
                && (f[fi+2] == 'Y' || f[fi+2] == 'y')) {
                NDB833_EMIT_NUM(iso_y % 1000, 3, 1);
                fi += 3;
            } else if (fi + 1 < flen && (f[fi+1] == 'Y' || f[fi+1] == 'y')) {
                NDB833_EMIT_NUM(iso_y % 100, 2, 1);
                fi += 2;
            } else if (fi + 3 < flen && (f[fi+1] == 'D' || f[fi+1] == 'd')
                && (f[fi+2] == 'D' || f[fi+2] == 'd')
                && (f[fi+3] == 'D' || f[fi+3] == 'd')) {
                NDB833_EMIT_NUM(iso_doy, 3, 1);
                fi += 4;
            } else if (fi + 1 < flen && (f[fi+1] == 'D' || f[fi+1] == 'd')) {
                NDB833_EMIT_NUM(iso_dow, 1, 0);
                fi += 2;
            } else if (fi + 1 < flen && (f[fi+1] == 'W' || f[fi+1] == 'w')) {
                NDB833_EMIT_NUM(iso_w, 2, 1);
                fi += 2;
            } else {
                NDB833_PUT(c);
                fi += 1;
                pending_fm = 0;
                continue;
            }
            tok_kind = 1; is_num_tok = 1;
            goto suffix_check;
        }
        /* letterlijk teken */
        NDB833_PUT(c);
        fi++;
        pending_fm = 0;
        continue;

    suffix_check:
        pending_fm = 0;
        if (tok_kind == 1 && fi + 1 < flen
            && ((f[fi] == 'T' && f[fi+1] == 'H') || (f[fi] == 't' && f[fi+1] == 'h'))) {
            fi += 2;
            if (is_num_tok) {
                /* ordinaal van de laatst ge-emitte numerieke waarde */
                const char *os = ndb833_ordinal(last_num_val);
                int up = (f[fi-2] == 'T');
                while (*os) { NDB833_PUT(up ? (*os - 32) : *os); os++; }
            }
        }
        (void)L;
        continue;
    }
#undef NDB833_PUT
#undef NDB833_PUTS
#undef NDB833_EMIT_NUM
    {
        char *buf = (char*)malloc((size_t)op + 1);
        if (!buf) return 0;
        memcpy(buf, out, (size_t)op);
        buf[op] = 0;
        return (int64_t)(intptr_t)buf;
    }
}

/* to_char(numeric, 'FM999.00') — numeriek formaat: 9 = digit, 0 = digit
 * met leading zero, '.' = decimaal, FM = spaties/leading-null suppress,
 * D = locale-decimaal. Minimaal adequate implementatie. */
/* internal-ref fix4: numerieke input + niet-numeriek patroon -> PG echoot
 * het patroon LETTERLIJK (to_char(42,'TM') -> 'TM', to_char(42,'YYYY')
 * -> 'YYYY'; oracle :54330). Kopieert het patroon, stript quotes. */
int64_t ndb833_echo_fmt(int64_t fptr, int64_t flen) {
    const char *f = (const char *)(intptr_t)fptr;
    int n = (int)flen;
    char *buf;
    int p = 0, i;
    if (!f || n <= 0) return 0;
    buf = (char*)malloc((size_t)n + 1);
    if (!buf) return 0;
    for (i = 0; i < n; i++) {
        char c = f[i];
        if (c == '"') continue;          /* gequote literal: zonder quotes */
        buf[p++] = c;
    }
    buf[p] = 0;
    return (int64_t)(intptr_t)buf;
}

int64_t ndb569_fmt_has_num_pat(int64_t fptr, int64_t flen) {
    const char* f = (const char*)fptr;
    int64_t n = flen;
    int64_t i;
    for (i = 0; i < n; i++) {
        char c = f[i];
        if (c == '"') { i++; while (i < n && f[i] != '"') i++; continue; }
        if (c == '9' || c == '0' || c == ',') return 1;
        if ((c == 'R' || c == 'r') && i + 1 < n && (f[i+1] == 'N' || f[i+1] == 'n')) return 1;
        if (c == 'V' || c == 'v') return 1;
        if (c == 'S' || c == 's') return 1;
        if (c == 'P' || c == 'p') return 1;
        /* internal-ref: D/G/L/C/B en FM zijn ook numeric-tokens (PG18
         * formatting.c NUM_keywords) — sign/separator-only renders:
         * to_char(2446234,'G')=' ', 'C'='', 'B'='', 'FMmi'=''. */
        if (c == 'D' || c == 'd' || c == 'G' || c == 'g' || c == 'L' || c == 'l'
            || c == 'C' || c == 'c' || c == 'B' || c == 'b') return 1;
        if ((c == 'F' || c == 'f') && i + 1 < n && (f[i+1] == 'M' || f[i+1] == 'm')) return 1;
        if ((c == 'M' && i + 1 < n && f[i+1] == 'I') ||
            (c == 'm' && i + 1 < n && f[i+1] == 'i')) return 1;
        if ((c == 'E' && i + 3 < n && f[i+1] == 'E' && f[i+2] == 'E' && f[i+3] == 'E') ||
            (c == 'e' && i + 3 < n && f[i+1] == 'e' && f[i+2] == 'e' && f[i+3] == 'e')) return 1;
    }
    return 0;
}

/* internal-ref chunk 4c: to_char-num driver — numstr-voorbereiding
 * (PG numeric_to_char/int4_to_char-port):
 * - round half-away naar Num.post decimalen (PG numeric_round)
 * - negatief -> sign='-' + numstr zonder '-'
 * - pre-lengte < Num.pre -> out_pre_spaces = verschil
 * - pre-lengte > Num.pre -> '#'-vulling met punt op kolom Num.pre
 * - int-input met Num.post > 0: '.000'-pad (PG int4_to_char)
 * - V-multiplier: waarde * 10^multi vóór rounding
 */
int64_t ndb569_to_char_num(int64_t val_bits, int64_t fptr, int64_t flen) {
    const char *f = (const char *)(intptr_t)fptr;
    if (!f || flen <= 0 || flen > 128) return 0;
    double v;
    memcpy(&v, &val_bits, 8);
    ndb833_node nodes[128];
    int nn = ndb833_num_tokenize(f, flen, nodes, 128);
    if (nn <= 0) return 0;
    /* internal-ref: patroon-validatie vóór render (PG 42601-familie).
     * Zie ndb1043_fmt_check boven de NUM_processor; foutcode via
     * ndb1043_err_get(). */
    g_noo1043_err = 0;
    {
        int e1043 = ndb1043_fmt_check(f, flen);
        if (e1043) { g_noo1043_err = e1043; return 0; }
    }
    ndb833_numdesc Num;
    memset(&Num, 0, sizeof(Num));
    for (int i = 0; i < nn; i++)
        ndb833_desc_prepare(&Num, nodes[i].kind);
    if (!(Num.flags & N833_F_DECIMAL) && !(Num.flags & N833_F_ROMAN)
        && !(Num.flags & N833_F_EEEE) && !(Num.flags & N833_F_MULTI)
        && Num.pre == 0 && Num.post == 0) {
        /* internal-ref: alleen weigeren als er HELEMAAL geen num-token zit
         * (alleen CH/FM). Sign-only/separator-only patronen (MI/SG/PL/PR/
         * S/,/L/C/G/D/TH) zijn echte numeric-renders in PG:
         * to_char(2446234,'MI')=' ', (..., 'SG')='+', (..., ',')=' '.
         * Oud: return 0 hier -> executor date-fallback deed
         * safe_strlen(int) -> strnlen((char*)2446234) = SEGV (r349). */
        int saw_num_tok907 = 0;
        for (int i907 = 0; i907 < nn; i907++)
            if (nodes[i907].kind != N833_CH) { saw_num_tok907 = 1; break; }
        if (!saw_num_tok907)
            return 0;   /* geen num-token: geen numeric-pad */
    }
    char numstr[512];
    int sign = '+';
    int out_pre_spaces = 0;
    if (Num.flags & N833_F_ROMAN) {
        long long iv = (long long)ndb833_round_half_away(v, 0);
        int rl = ndb833_roman(iv, 0, numstr);
        if (rl == 0) { memset(numstr, '#', 15); numstr[15] = 0; }
        /* PG int_to_roman: n>3999 of n<1 -> 15x '#' */
    } else if (Num.flags & N833_F_EEEE) {
        snprintf(numstr, sizeof(numstr), "%+.*e", Num.post, v);
        if (numstr[0] == '+') numstr[0] = ' ';
    } else {
        double val2 = v;
        if (Num.flags & N833_F_MULTI) {
            double m = 1.0;
            for (int i = 0; i < Num.multi; i++) m *= 10.0;
            val2 = v * m;
            Num.pre += Num.multi;
        }
        double vr = ndb833_round_half_away(val2, Num.post);
        int n = snprintf(numstr, sizeof(numstr), "%.*f", Num.post, vr);
        if (n < 0 || (size_t)n >= sizeof(numstr)) return 0;
        if (numstr[0] == '-') { sign = '-'; memmove(numstr, numstr + 1, (size_t)n); }
        char *dot = strchr(numstr, '.');
        int pre_len = dot ? (int)(dot - numstr) : (int)strlen(numstr);
        if (pre_len < Num.pre) out_pre_spaces = Num.pre - pre_len;
        else if (pre_len > Num.pre) {
            int tot = Num.pre + Num.post + 1;
            if (tot > (int)sizeof(numstr) - 1) tot = (int)sizeof(numstr) - 1;
            memset(numstr, '#', (size_t)tot);
            numstr[Num.pre] = '.';
            numstr[tot] = 0;
        }
    }
    char out[1024];
    int ol = ndb833_numproc(nodes, nn, &Num, numstr, out_pre_spaces, sign,
                            out, (int)sizeof(out));
    if (ol < 0) return 0;
    /* internal-ref: ol==0 is een legale EMPTY render (PG: to_char(2446234,'B')
     * = '', 'SP' = '', 'FM' = '') — niet als fout-marker gebruiken. */
    char *buf = (char *)malloc((size_t)ol + 1);
    if (!buf) return 0;
    memcpy(buf, out, (size_t)ol);
    buf[ol] = 0;
    return (int64_t)(intptr_t)buf;
}

/* =========================================================================
 * internal-ref/R189: date_part/age/to_number-helpers.
 * ========================================================================= */

/* date_part-veldnaam -> code (gedeeld met extract-parser-mapping):
 * 1=year 2=month 3=day 4=hour 5=minute 6=second. 0 = onbekend. */
/* internal-ref: PG 22023 voor date_part/extract met onbekend veld.
 * Bericht: unit "<f>" not recognized for type timestamp without time zone
 * Zet de executor-foutstatus (zelfde patroon als g_math329_err-familie). */
/* internal-ref: unit-buffer + PG-22023-bericht (orakel 18.1):
 * unit "<u>" not recognized for type timestamp without time zone */
char g_noo642_unit[16];
int64_t g_noo642_unit_len = 0;

void ndb642_set_unit(int64_t sptr, int64_t len) {
    if (sptr == 0 || len <= 0 || len > 15) { g_noo642_unit_len = 0; return; }
    memcpy(g_noo642_unit, (const void *)(intptr_t)sptr, (size_t)len);
    g_noo642_unit_len = len;
}

void ndb642_free_msg(int64_t p) {
    if (p != 0) ndb7_free((int64_t)(intptr_t)(void *)(intptr_t)p);
}

/* internal-ref: 10-byte YYYY-MM-DD-literal? (digit x4 '-' digit x2 '-' digit x2) */
int64_t ndb642_is_date_literal(int64_t sptr, int64_t slen) {
    if (sptr == 0 || slen != 10) return 0;
    const char *s = (const char *)(intptr_t)sptr;
    for (int i = 0; i < 10; i++) {
        char c = s[i];
        if (i == 4 || i == 7) { if (c != '-') return 0; }
        else if (c < '0' || c > '9') return 0;
    }
    return 1;
}

int64_t ndb642_build_msg(void) {
    const char *tail = " not recognized for type timestamp without time zone";
    size_t need = 6 + (size_t)g_noo642_unit_len + 1 + strlen(tail) + 1;
    char *m = (char *)malloc(need);
    if (!m) return 0;
    size_t o = 0;
    memcpy(m + o, "unit \"", 6); o += 6;
    memcpy(m + o, g_noo642_unit, (size_t)g_noo642_unit_len); o += (size_t)g_noo642_unit_len;
    m[o++] = '"';
    strcpy(m + o, tail);
    return (int64_t)(intptr_t)m;
}

int64_t ndb569_field_code(int64_t fptr, int64_t flen) {
    /* internal-ref: volledige veldset, gelijk aan de parser-codes van
     * EXTRACT (ndb729_extract_ext). date_part deelt deze mapping. */
    const char *f = (const char *)(intptr_t)fptr;
    if (f == NULL || flen <= 0 || flen > 13) return 0;
    if (flen == 4 && strncmp(f, "year", 4) == 0) return 1;
    if (flen == 5 && strncmp(f, "month", 5) == 0) return 2;
    if (flen == 3 && strncmp(f, "day", 3) == 0) return 3;
    if (flen == 4 && strncmp(f, "hour", 4) == 0) return 4;
    if (flen == 6 && strncmp(f, "minute", 6) == 0) return 5;
    if (flen == 6 && strncmp(f, "second", 6) == 0) return 6;
    if (flen == 5 && strncmp(f, "epoch", 5) == 0) return 7;
    if (flen == 10 && strncmp(f, "millennium", 10) == 0) return 8;
    if (flen == 7 && strncmp(f, "century", 7) == 0) return 9;
    if (flen == 6 && strncmp(f, "decade", 6) == 0) return 10;
    if (flen == 7 && strncmp(f, "quarter", 7) == 0) return 11;
    if (flen == 4 && strncmp(f, "week", 4) == 0) return 12;
    if (flen == 3 && strncmp(f, "dow", 3) == 0) return 13;
    if (flen == 3 && strncmp(f, "doy", 3) == 0) return 14;
    if (flen == 6 && strncmp(f, "julian", 6) == 0) return 15;
    if (flen == 6 && strncmp(f, "isodow", 6) == 0) return 16;
    if (flen == 12 && strncmp(f, "microseconds", 12) == 0) return 17;
    if (flen == 12 && strncmp(f, "milliseconds", 12) == 0) return 18;
    if (flen == 7 && strncmp(f, "isoyear", 7) == 0) return 19;
    return 0;
}

/* to_number(text, fmt) -> f64-bits (int64 retour). Parseert digits
 * volgens het 9/0-patroon; '.' of ',' in fmt = decimaalteken (PG D/G
 * locale-vorm; sweep gebruikt '.'). Niet-matchend -> 0 (NULL). */
/* ============================================================
 * internal-ref: to_number(input, fmt) — PG 18.1 formatting.c
 * NUM_processor(from_char) port. Vervangt de internal-ref-scan die
 * trailing-sign/SG/G/D-patronen stil liet vallen (NULL i.p.v.
 * -12454.8) en waarde 0.0 als NULL behandelde.
 *
 * Retour: f64-BITS in het NUMERIC-slot (12) — internal-ref-conventie.
 * Uit-vlag *err (internal-ref: inline &var in de call-arg):
 *   0 = ok (incl. waarde 0.0 — bits kunnen legitiem 0 zijn)
 *   1 = geen digits -> PG 22P02 invalid input syntax for type numeric
 *   2 = integer-digits > fmt-pre   -> PG 22003 numeric field overflow
 * Kalibratie: 29/29 orakel-cases :54330 (6sep), zie
 * scratch/noo806/ (sim806.c referentie + calib806.py).
 * ============================================================ */
int64_t ndb806_to_number(const char *s, int64_t slen,
                         const char *f, int64_t flen, int64_t *err) {
    *err = 0;
    if (s == NULL || f == NULL || slen <= 0 || flen <= 0) { *err = 1; return 0; }

    enum { K_CHAR, K_9, K_0, K_DOT, K_D, K_COMMA, K_G, K_L, K_MI, K_PL,
           K_SG, K_S, K_PR, K_RN, K_TH, K_th, K_B, K_V, K_E, K_SP, K_FM, K_C };
    int nk[128]; int nn = 0;
    int flags = 0, pre = 0, post = 0, lsign = 0;
#define NOO806_F_DECIMAL   1
#define NOO806_F_FILLMODE  2
#define NOO806_F_BRACKET   4
#define NOO806_F_MINUS     8
#define NOO806_F_PLUS     16
#define NOO806_F_LSIGN    32
#define NOO806_F_LDEC     64
#define NOO806_F_MULTI   128
    {
        int i = 0;
        while (i < flen) {
            if (nn >= 128) break;
            char c = f[i];
            int k = K_CHAR;
            if (c == ',') { k = K_COMMA; i += 1; }
            else if (c == '.') { k = K_DOT; i += 1; }
            else if (c == '0') { k = K_0; i += 1; }
            else if (c == '9') { k = K_9; i += 1; }
            else if (c == 'B' || c == 'b') { k = K_B; i += 1; }
            else if (c == 'C' || c == 'c') { k = K_C; i += 1; }
            else if (c == 'D' || c == 'd') { k = K_D; i += 1; }
            else if (c == 'E' && i+4 <= flen && !strncmp(f+i, "EEEE", 4)) { k = K_E; i += 4; }
            else if (c == 'e' && i+4 <= flen && !strncmp(f+i, "eeee", 4)) { k = K_E; i += 4; }
            else if (c == 'F' && i+2 <= flen && !strncmp(f+i, "FM", 2)) { k = K_FM; i += 2; }
            else if (c == 'f' && i+2 <= flen && !strncmp(f+i, "fm", 2)) { k = K_FM; i += 2; }
            else if (c == 'G' || c == 'g') { k = K_G; i += 1; }
            else if (c == 'L' || c == 'l') { k = K_L; i += 1; }
            else if (c == 'M' && i+2 <= flen && !strncmp(f+i, "MI", 2)) { k = K_MI; i += 2; }
            else if (c == 'm' && i+2 <= flen && !strncmp(f+i, "mi", 2)) { k = K_MI; i += 2; }
            else if (c == 'P' && i+2 <= flen && !strncmp(f+i, "PL", 2)) { k = K_PL; i += 2; }
            else if (c == 'p' && i+2 <= flen && !strncmp(f+i, "pl", 2)) { k = K_PL; i += 2; }
            else if (c == 'P' && i+2 <= flen && !strncmp(f+i, "PR", 2)) { k = K_PR; i += 2; }
            else if (c == 'p' && i+2 <= flen && !strncmp(f+i, "pr", 2)) { k = K_PR; i += 2; }
            else if (c == 'R' && i+2 <= flen && !strncmp(f+i, "RN", 2)) { k = K_RN; i += 2; }
            else if (c == 'r' && i+2 <= flen && !strncmp(f+i, "rn", 2)) { k = K_RN; i += 2; }
            else if (c == 'S' && i+2 <= flen && !strncmp(f+i, "SG", 2)) { k = K_SG; i += 2; }
            else if (c == 's' && i+2 <= flen && !strncmp(f+i, "sg", 2)) { k = K_SG; i += 2; }
            else if (c == 'S' && i+2 <= flen && !strncmp(f+i, "SP", 2)) { k = K_SP; i += 2; }
            else if (c == 's' && i+2 <= flen && !strncmp(f+i, "sp", 2)) { k = K_SP; i += 2; }
            else if (c == 'S' || c == 's') { k = K_S; i += 1; }
            else if (c == 'T' && i+2 <= flen && !strncmp(f+i, "TH", 2)) { k = K_TH; i += 2; }
            else if (c == 't' && i+2 <= flen && !strncmp(f+i, "th", 2)) { k = K_th; i += 2; }
            else if (c == 'V' || c == 'v') { k = K_V; i += 1; }
            else { k = K_CHAR; i += 1; }
            nk[nn++] = k;
        }
    }
    /* internal-ref r317: >1 decimaal-teken in het patroon (PG 18.1
     * NUM_desc: "multiple decimal points" — 42601 i.p.v. waarde).
     * Oraakel :54330: '9.999D9', '9.9.9', '9D9D9' alle 42601;
     * letterlijke komma + G is géén decimaal (toegestaan). */
    int ndec = 0;
    for (int j = 0; j < nn; j++) {
        switch (nk[j]) {
        case K_9: case K_0: if (flags & NOO806_F_DECIMAL) post++; else pre++; break;
        case K_D: flags |= NOO806_F_LDEC; ndec++; /* fallthrough */
        case K_DOT: flags |= NOO806_F_DECIMAL; if (nk[j] == K_DOT) ndec++; break;
        case K_FM: flags |= NOO806_F_FILLMODE; break;
        case K_S:
            if (!(flags & NOO806_F_DECIMAL)) { lsign = -1; flags |= NOO806_F_LSIGN; }
            else if (lsign == 0)            { lsign = 1;  flags |= NOO806_F_LSIGN; }
            break;
        case K_MI: flags |= NOO806_F_MINUS; break;
        case K_PL: flags |= NOO806_F_PLUS;  break;
        case K_SG: flags |= NOO806_F_MINUS | NOO806_F_PLUS; break;
        case K_PR: flags |= NOO806_F_BRACKET; break;
        default: break;
        }
    }
    /* internal-ref r317b: PG 18.1 NUMDesc_prepare-pariteit (42601-familie).
     * Volgorde = één pass over de nodes in patroon-volgorde, elke
     * case checkt de áll gezette flags (PG formatting.c ~1185-1330,
     * getest tegen orakel :54330 — zelfde message-volgorde).
     * eeee806/vmul806 zijn function-scope: de input-fase hergebruikt
     * ze (EEEE-input 0A000; V-schaling). */
    int eeee806 = 0, vmul806 = 0;
    {
        int f2 = 0; /* her-gebruik flags-set voor de validatie-pass */
        int lsign2 = 0, roman2 = 0;
        for (int j2 = 0; j2 < nn; j2++) {
            switch (nk[j2]) {
            case K_9: case K_0:
                if (f2 & NOO806_F_BRACKET) { *err = 10; return 0; } /* "9"/"0" must be ahead of "PR" */
                if (f2 & NOO806_F_MULTI) { vmul806++; break; }
                break;
            case K_D: case K_DOT:
                if (f2 & NOO806_F_DECIMAL) { *err = 3; return 0; } /* multiple decimal points */
                if (f2 & NOO806_F_MULTI)   { *err = 9; return 0; } /* "V" and decimal point together */
                f2 |= NOO806_F_DECIMAL;
                break;
            case K_S:
                if (f2 & NOO806_F_LSIGN) { *err = 4; return 0; } /* cannot use "S" twice */
                if (f2 & (NOO806_F_PLUS|NOO806_F_MINUS|NOO806_F_BRACKET)) { *err = 5; return 0; } /* S + PL/MI/SG/PR */
                if (!(f2 & NOO806_F_DECIMAL)) {
                    lsign2 = -1; f2 |= NOO806_F_LSIGN;
                } else if (lsign2 == 0) {
                    lsign2 = 1; f2 |= NOO806_F_LSIGN;
                }
                break;
            case K_MI:
                if (f2 & NOO806_F_LSIGN) { *err = 6; return 0; } /* cannot use "S" and "MI" together */
                f2 |= NOO806_F_MINUS;
                break;
            case K_PL:
                if (f2 & NOO806_F_LSIGN) { *err = 7; return 0; } /* cannot use "S" and "PL" together */
                f2 |= NOO806_F_PLUS;
                break;
            case K_SG:
                if (f2 & NOO806_F_LSIGN) { *err = 8; return 0; } /* cannot use "S" and "SG" together */
                f2 |= NOO806_F_MINUS | NOO806_F_PLUS;
                break;
            case K_PR:
                if (f2 & (NOO806_F_LSIGN|NOO806_F_PLUS|NOO806_F_MINUS)) { *err = 11; return 0; } /* PR + S/PL/MI/SG */
                f2 |= NOO806_F_BRACKET;
                break;
            case K_RN:
                if (roman2) { *err = 12; return 0; } /* cannot use "RN" twice */
                roman2 = 1;
                break;
            case K_V:
                if (f2 & NOO806_F_DECIMAL) { *err = 9; return 0; } /* "V" and decimal point together */
                f2 |= NOO806_F_MULTI;
                break;
            case K_E:
                eeee806 = 1;
                break;
            default: break;
            }
            if (eeee806 && nk[j2] != K_E) { *err = 13; return 0; } /* "EEEE" must be the last pattern used */
        }
        if (eeee806 && nn > 0 && nk[nn-1] != K_E) { *err = 13; return 0; }
    }

    /* PG 18.1: EEEE-patroon is voor input niet ondersteund (0A000). */
    if (eeee806) { *err = 15; return 0; }

    const char *in = s, *inp = in; int ilen = (int)slen;
    char sign = ' ';
    char numstr[256]; int out = 0;
    int read_pre = 0, read_post = 0, read_dec = 0;
    int rn_done = 0;
    char roman_chars[16]; int roman_vals[16];
#define OVERLOAD (inp >= in + ilen)
#define AMOUNT(x) (inp <= in + (ilen - (x)))
    for (int ni = 0; ni < nn; ni++) {
        if (OVERLOAD) break;
        int k = nk[ni];
        switch (k) {
        case K_9: case K_0: case K_DOT: case K_D: {
            int isread = 0;
            if (OVERLOAD) break;
            if (*inp == ' ') inp++;
            if (OVERLOAD) break;
            /* sign voor nummer (PG NUM_numpart_from_char) */
            if (sign == ' ' && (k == K_9 || k == K_0) && read_pre + read_post == 0) {
                if ((flags & NOO806_F_LSIGN) && lsign == -1) {
                    if (AMOUNT(1) && *inp == '-') { inp++; sign = '-'; }
                    else if (AMOUNT(1) && *inp == '+') { inp++; sign = '+'; }
                } else {
                    if (*inp == '-' || ((flags & NOO806_F_BRACKET) && *inp == '<')) { sign = '-'; inp++; }
                    else if (*inp == '+') { sign = '+'; inp++; }
                }
            }
            if (OVERLOAD) break;
            /* digit of decimale punt — DIGIT EERST (PG-volgorde) */
            if (*inp >= '0' && *inp <= '9') {
                if (read_dec && read_post == post) break;
                numstr[out++] = *inp;
                if (read_dec) read_post++; else read_pre++;
                isread = 1;
            } else if ((flags & NOO806_F_DECIMAL) && !read_dec) {
                if (AMOUNT(1) && *inp == '.') {
                    numstr[out++] = '.';
                    read_dec = 1;
                    isread = 1;
                }
            }
            if (OVERLOAD) break;
            /* sign achter nummer */
            if (sign == ' ' && read_pre + read_post > 0) {
                if ((flags & NOO806_F_LSIGN) && isread &&
                    (inp + 1) < in + ilen &&
                    !(*(inp+1) >= '0' && *(inp+1) <= '9')) {
                    const char *tmp = inp;
                    inp++;
                    if (AMOUNT(1) && *inp == '-') { sign = '-'; }
                    else if (AMOUNT(1) && *inp == '+') { sign = '+'; }
                    if (sign == ' ') inp = tmp;
                }
                else if (isread == 0 && !(flags & NOO806_F_LSIGN) &&
                         ((flags & NOO806_F_PLUS) || (flags & NOO806_F_MINUS))) {
                    if (*inp == '-' || *inp == '+') sign = *inp;
                }
            }
            break;
        }
        case K_COMMA:
            if (flags & NOO806_F_FILLMODE) continue;
            if (*inp != ',') continue;
            break;
        case K_G:
            if (flags & NOO806_F_FILLMODE) continue;
            if (AMOUNT(1) && *inp == ',') break;
            continue;
        case K_L:
            if (!strchr("0123456789.,+-", *inp)) inp++;
            continue;
        case K_TH: case K_th:
            for (int e = 0; e < 2 && !OVERLOAD; e++) {
                if (strchr("0123456789.,+-", *inp)) break;
                inp++;
            }
            continue;
        case K_MI:
            if (*inp == '-') sign = '-';
            else { if (!strchr("0123456789.,+-", *inp)) inp++; continue; }
            break;
        case K_PL:
            if (*inp == '+') sign = '+';
            else { if (!strchr("0123456789.,+-", *inp)) inp++; continue; }
            break;
        case K_SG:
            if (*inp == '-') sign = '-';
            else if (*inp == '+') sign = '+';
            else { if (!strchr("0123456789.,+-", *inp)) inp++; continue; }
            break;
        case K_PR:
            /* PG 18.1 input: PR-node consumeert NIETS (NUM_processor
             * default: continue) — trailing '<' wordt genegeerd, sign
             * blijft '+'. Leading PR wijst de validator af (42601).
             * Orakel: '12454.8<'+'99G999D9PR' -> +12454.8. */
            continue;
        case K_RN: {
            /* Roman numeral, PG 18.1 roman_to_int() faithful port.
             * err 14 = 22P02 invalid input syntax for type numeric. */
            if (rn_done) break;
            rn_done = 1;
            int rlen = 0, rv;
            char rc;
            while (!OVERLOAD && rlen < 15) {
                rc = (*inp >= 'a' && *inp <= 'z') ? (char)(*inp - 32) : *inp;
                rv = rc=='I'?1: rc=='V'?5: rc=='X'?10: rc=='L'?50: rc=='C'?100: rc=='D'?500: rc=='M'?1000: 0;
                if (rv == 0) break;
                roman_chars[rlen] = rc; roman_vals[rlen] = rv;
                inp++; rlen++;
            }
            if (rlen == 0) { *err = 14; return 0; }
            {
                int res = 0, rep = 1, vC = 0, lC = 0, dC = 0, sub = 0, lastSub = 0, i;
                for (i = 0; i < rlen; i++) {
                    rc = roman_chars[i]; rv = roman_vals[i];
                    if (sub && rv >= lastSub) { *err = 14; return 0; }
                    if ((vC && rv >= 5) || (lC && rv >= 50) || (dC && rv >= 500)) { *err = 14; return 0; }
                    if (rc == 'V') vC++; else if (rc == 'L') lC++; else if (rc == 'D') dC++;
                    if (i < rlen - 1) {
                        int nv = roman_vals[i+1];
                        if (rv < nv) {
                            if (!((rc=='I'&&(nv==5||nv==10)) || (rc=='X'&&(nv==50||nv==100)) || (rc=='C'&&(nv==500||nv==1000)))) { *err = 14; return 0; }
                            if (rep > 1) { *err = 14; return 0; }
                            { char nc = roman_chars[i+1];
                              if ((vC && nv >= 5) || (lC && nv >= 50) || (dC && nv >= 500)) { *err = 14; return 0; }
                              if (nc == 'V') vC++; else if (nc == 'L') lC++; else if (nc == 'D') dC++; }
                            i++;
                            rep = 1; sub = 1; lastSub = rv;
                            res += (nv - rv);
                        } else {
                            if (rc == roman_chars[i+1]) { rep++; if (rep > 3) { *err = 14; return 0; } }
                            else rep = 1;
                            res += rv;
                        }
                    } else {
                        res += rv;
                    }
                }
                if (sign == '-') res = -res;
                if (res == 0) { *err = 14; return 0; }
                int64_t rbits;
                memcpy(&rbits, (double[]){(double)res}, 8);
                return rbits;
            }
        }
        default:
            if (k == K_CHAR) { inp++; continue; }
            continue;
        }
        inp++;
    }
    if (out > 0 && numstr[out-1] == '.') out--;
    numstr[out] = 0;
    if (out == 0) { *err = 1; return 0; }
    /* internal-ref r317b: V-schaling (PG NUM_F_MULTI: waarde / 10^vmul). */
    if (vmul806 > 0) {
        double vv = 1.0; for (int m = 0; m < vmul806; m++) vv *= 10.0;
        double cur = 0.0; int seen_d = 0; double fr = 0.0, fs = 0.1;
        for (int i = 0; i < out; i++) {
            if (numstr[i] == '.') { seen_d = 1; continue; }
            if (!seen_d) cur = cur * 10.0 + (double)(numstr[i]-'0');
            else { fr += (double)(numstr[i]-'0') * fs; fs *= 0.1; }
        }
        cur += fr;
        if (sign == '-') cur = -cur;
        cur /= vv;
        int64_t vbits; memcpy(&vbits, &cur, 8);
        return vbits;
    }
    /* PG numeric_in typmod-check: significante integer-digits > pre
     * -> 22003 numeric field overflow. */
    {
        int ipre = 0;
        while (ipre < out && numstr[ipre] != '.') ipre++;
        int lz = 0;
        while (lz + 1 < ipre && numstr[lz] == '0') lz++;
        if (ipre - lz > pre) { *err = 2; return 0; }
    }
    {
        double v = 0.0, frac = 0.0, fscale = 0.1;
        int seen_dot = 0;
        for (int i = 0; i < out; i++) {
            char c = numstr[i];
            if (c == '.') { seen_dot = 1; continue; }
            if (!seen_dot) v = v * 10.0 + (double)(c - '0');
            else { frac += (double)(c - '0') * fscale; fscale *= 0.1; }
        }
        v += frac;
        if (sign == '-') v = -v;
        if (v == 0.0) v = 0.0; /* -0 normaliseren (PG numeric kent geen -0) */
        int64_t bits;
        memcpy(&bits, &v, 8);
        return bits;
    }
}

/* ============================================================
 * internal-ref: JSON/JSONB helpers. JSON-waarden zijn in NDB altijd
 * genormaliseerde NUL-terminated C-strings (PG json_out-render):
 *   {"a": 1}          (spatie na ':' — PG-render)
 *   [1, 2, null]      (json_agg/array-render: ", " tussen items)
 *   {"a": {"b": 2}}   (nesting met dubbele spatie-inspringing NIET:
 *                      PG rendert compact met enkele spaties)
 * PG 18.1 json_out: {"a": 1, "b": 2} — geen newlines in dit formaat
 * (jsonb_pretty heeft die), alleen spatie na ':' en ','.
 * ============================================================ */

/* --- string-buffer helpers (lokale groei) --- */
typedef struct {
    char*  p;
    size_t len;
    size_t cap;
} ndb629_buf;

static void ndb629_buf_init(ndb629_buf* b) {
    b->cap = 64;
    b->len = 0;
    b->p = (char*)malloc(b->cap);
    b->p[0] = 0;
}

static void ndb629_buf_putc(ndb629_buf* b, char c) {
    if (b->len + 2 > b->cap) {
        b->cap *= 2;
        b->p = (char*)realloc(b->p, b->cap);
    }
    b->p[b->len++] = c;
    b->p[b->len] = 0;
}

static void ndb629_buf_puts(ndb629_buf* b, const char* s, size_t n) {
    if (b->len + n + 1 > b->cap) {
        while (b->len + n + 1 > b->cap) b->cap *= 2;
        b->p = (char*)realloc(b->p, b->cap);
    }
    memcpy(b->p + b->len, s, n);
    b->len += n;
    b->p[b->len] = 0;
}

static int64_t ndb629_buf_take(ndb629_buf* b) {
    /* compact de buffer naar exact-pas mallock */
    char* out = (char*)malloc(b->len + 1);
    memcpy(out, b->p, b->len + 1);
    ndb7_free((int64_t)(intptr_t)b->p);
    return (int64_t)(intptr_t)out;
}

/* --- JSON-waarde-kern (forward) --- */
static void ndb629_value(ndb629_buf* b, const char** sp, int norm);

/* sla whitespace over */
static const char* ndb629_ws(const char* s) {
    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
    return s;
}

/* copy een string-literal (met quotes) 1:1 over, normaliseert escapes
 * niet (PG json_out her-encode hetzelfde); retourneert positie na de
 * sluitende quote of NULL bij onafgesloten string. */
static const char* ndb629_string_lit(ndb629_buf* b, const char* s) {
    if (*s != '"') return NULL;
    ndb629_buf_putc(b, '"');
    s++;
    while (*s) {
        char c = *s;
        ndb629_buf_putc(b, c);
        if (c == '\\' && s[1]) {
            s++;
            ndb629_buf_putc(b, *s);
        } else if (c == '"') {
            return s + 1;
        }
        s++;
    }
    return NULL;
}

/* normaliseer een getal-token (PG json_out: geen spatie-round-trip
 * nodig — getallen kopiëren we exact; valideert op cijfer-vorm) */
static const char* ndb629_number_lit(ndb629_buf* b, const char* s) {
    const char* st = s;
    if (*s == '-') s++;
    while (*s >= '0' && *s <= '9') s++;
    if (*s == '.') { s++; while (*s >= '0' && *s <= '9') s++; }
    if (*s == 'e' || *s == 'E') {
        s++;
        if (*s == '+' || *s == '-') s++;
        while (*s >= '0' && *s <= '9') s++;
    }
    if (s == st) return NULL; /* geen enkel cijfer -> ongeldig */
    ndb629_buf_puts(b, st, (size_t)(s - st));
    return s;
}

/* object: {"key": value, ...} -> {"key": value, ...} (PG-render) */
static const char* ndb629_object(ndb629_buf* b, const char* s, int norm) {
    ndb629_buf_putc(b, '{');
    s = ndb629_ws(s + 1); /* over { */
    if (*s == '}') { ndb629_buf_putc(b, '}'); return s + 1; }
    for (;;) {
        s = ndb629_ws(s);
        s = ndb629_string_lit(b, s);
        if (!s) return NULL;
        s = ndb629_ws(s);
        if (*s != ':') return NULL;
        ndb629_buf_putc(b, ':');
        if (norm) ndb629_buf_putc(b, ' ');
        s = ndb629_ws(s + 1);
        ndb629_value(b, &s, norm);
        if (!s) return NULL;
        s = ndb629_ws(s);
        if (*s == ',') {
            ndb629_buf_putc(b, ',');
            if (norm) ndb629_buf_putc(b, ' ');
            s++;
            continue;
        }
        if (*s == '}') { ndb629_buf_putc(b, '}'); return s + 1; }
        return NULL;
    }
}

/* array: [v, ...] */
static const char* ndb629_array(ndb629_buf* b, const char* s, int norm) {
    ndb629_buf_putc(b, '[');
    s = ndb629_ws(s + 1);
    if (*s == ']') { ndb629_buf_putc(b, ']'); return s + 1; }
    for (;;) {
        s = ndb629_ws(s);
        ndb629_value(b, &s, norm);
        if (!s) return NULL;
        s = ndb629_ws(s);
        if (*s == ',') {
            ndb629_buf_putc(b, ',');
            if (norm) ndb629_buf_putc(b, ' ');
            s++;
            continue;
        }
        if (*s == ']') { ndb629_buf_putc(b, ']'); return s + 1; }
        return NULL;
    }
}

static void ndb629_value(ndb629_buf* b, const char** spp, int norm) {
    const char* s = ndb629_ws(*spp);
    if (*s == '"') {
        s = ndb629_string_lit(b, s);
    } else if (*s == '{') {
        s = ndb629_object(b, s, norm);
    } else if (*s == '[') {
        s = ndb629_array(b, s, norm);
    } else if (strncmp(s, "true", 4) == 0) {
        ndb629_buf_puts(b, "true", 4); s += 4;
    } else if (strncmp(s, "false", 5) == 0) {
        ndb629_buf_puts(b, "false", 5); s += 5;
    } else if (strncmp(s, "null", 4) == 0) {
        ndb629_buf_puts(b, "null", 4); s += 4;
    } else {
        s = ndb629_number_lit(b, s);
    }
    *spp = s;
}

/* parse + normaliseer JSON-tekst. Retourneert nieuwe NUL-terminated
 * string (PG-render) of 0 bij ongeldige input (PG 22P02). is_jsonb
 * is presentatie-informatie: jsonb normaliseert identiek in dit
 * tekst-render-model (PG jsonb_out == genormaliseerde vorm). */
/* internal-ref residu: jsonb-canonicalisatie — PG jsonb_out rendert keys
 * length-first + bytewise gesorteerd, dup-keys last-wins, recursief
 * (orakel S1-S6). Werkt op de GENORMALISEERDE tekst uit json_parse. */
typedef struct {
    char* keys[64];   /* NUL-terminated kopieën */
    char* vals[64];   /* NUL-terminated kopieën (genormaliseerd) */
    int   n;
    int   cap;
} ndb629_canon_obj;

static int ndb629_canon_key_less(const char* a, const char* b) {
    size_t la = strlen(a), lb = strlen(b);
    if (la != lb) return la < lb;
    return strcmp(a, b) < 0;
}

static void ndb629_canon_obj_init(ndb629_canon_obj* o) {
    o->n = 0; o->cap = 64;
}

static void ndb629_canon_obj_add(ndb629_canon_obj* o, char* k, char* v) {
    /* last-wins: bestaande key -> waarde vervangen */
    for (int i = 0; i < o->n; i++) {
        if (strcmp(o->keys[i], k) == 0) {
            ndb7_free((int64_t)(intptr_t)o->vals[i]);
            o->vals[i] = v;
            ndb7_free((int64_t)(intptr_t)k);
            return;
        }
    }
    if (o->n < o->cap) {
        o->keys[o->n] = k; o->vals[o->n] = v; o->n++;
    } else {
        ndb7_free((int64_t)(intptr_t)k); ndb7_free((int64_t)(intptr_t)v);
    }
}

/* canon-parse van genormaliseerde tekst (of vers-genormaliseerde buf):
 * parseert key/value-slices, recursief canon op geneste objecten. Retour:
 * malloc'd canonieke tekst of 0. */
static char* ndb629_jsonb_canon(const char* s) {
    if (!s) return 0;
    while (*s == ' ') s++;
    if (*s == '"') {
        /* string-scalar: kopie */
        size_t l = strlen(s);
        char* out = (char*)malloc(l + 1);
        memcpy(out, s, l + 1);
        return out;
    }
    if (*s != '{' && *s != '[') {
        size_t l = strlen(s);
        char* out = (char*)malloc(l + 1);
        memcpy(out, s, l + 1);
        return out;
    }
    if (*s == '[') {
        /* array: elementen canon houden (volgorde behouden), maar geneste
         * objecten binnen elementen canonizeren. */
        ndb629_buf b;
        ndb629_buf_init(&b);
        ndb629_buf_putc(&b, '[');
        const char* p = s + 1;
        int first = 1;
        for (;;) {
            while (*p == ' ') p++;
            if (*p == ']' || *p == 0) break;
            if (!first) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
            first = 0;
            if (*p == '{' || *p == '[') {
                /* geneste container: slice + recursie */
                const char* st = p;
                int bd = 0;
                for (;;) {
                    char c = *p;
                    if (!c) break;
                    if (c == '"') { p++; while (*p && *p != '"') { if (*p=='\\'&&p[1]) p++; p++; } if (*p) p++; continue; }
                    if (c == '{' || c == '[') bd++;
                    else if (c == '}' || c == ']') { bd--; if (bd == 0) { p++; break; } }
                    p++;
                }
                size_t sl = (size_t)(p - st);
                char* sub = (char*)malloc(sl + 1);
                memcpy(sub, st, sl); sub[sl] = 0;
                char* csub = ndb629_jsonb_canon(sub);
                if (csub) { ndb629_buf_puts(&b, csub, strlen(csub)); ndb7_free((int64_t)(intptr_t)csub); }
                else { ndb629_buf_puts(&b, sub, sl); }
                ndb7_free((int64_t)(intptr_t)sub);
            } else {
                const char* st = p;
                if (*p == '"') {
                    p++;
                    while (*p && *p != '"') { if (*p=='\\'&&p[1]) p++; p++; }
                    if (*p) p++;
                } else {
                    while (*p && *p != ',' && *p != ']') p++;
                }
                ndb629_buf_puts(&b, st, (size_t)(p - st));
            }
            while (*p == ' ') p++;
            if (*p == ',') { p++; continue; }
            break;
        }
        ndb629_buf_putc(&b, ']');
        return (char*)(intptr_t)ndb629_buf_take(&b);
    }
    /* object */
    ndb629_canon_obj o;
    ndb629_canon_obj_init(&o);
    const char* p = s + 1;
    for (;;) {
        while (*p == ' ') p++;
        if (*p == '}' || *p == 0) break;
        if (*p != '"') { return 0; }
        const char* ks = p + 1;
        const char* ke = ks;
        while (*ke && *ke != '"') { if (*ke == '\\' && ke[1]) ke++; ke++; }
        size_t klen = (size_t)(ke - ks);
        char* k = (char*)malloc(klen + 1);
        memcpy(k, ks, klen); k[klen] = 0;
        p = (*ke == '"') ? ke + 1 : ke;
        while (*p == ' ') p++;
        if (*p != ':') { ndb7_free((int64_t)(intptr_t)k); return 0; }
        p++;
        while (*p == ' ') p++;
        const char* vs = p;
        if (*p == '"') {
            p++;
            while (*p && *p != '"') { if (*p=='\\'&&p[1]) p++; p++; }
            if (*p) p++;
        } else if (*p == '{' || *p == '[') {
            int bd = 0;
            for (;;) {
                char c = *p;
                if (!c) break;
                if (c == '"') { p++; while (*p && *p != '"') { if (*p=='\\'&&p[1]) p++; p++; } if (*p) p++; continue; }
                if (c == '{' || c == '[') bd++;
                else if (c == '}' || c == ']') { bd--; if (bd == 0) { p++; break; } }
                p++;
            }
        } else {
            while (*p && *p != ',' && *p != '}') p++;
        }
        size_t vlen = (size_t)(p - vs);
        char* v = (char*)malloc(vlen + 1);
        memcpy(v, vs, vlen); v[vlen] = 0;
        /* geneste objecten canonizeren (recursief) */
        if (vlen && (v[0] == '{' || v[0] == '[')) {
            char* cv = ndb629_jsonb_canon(v);
            if (cv) { ndb7_free((int64_t)(intptr_t)v); v = cv; }
        }
        ndb629_canon_obj_add(&o, k, v);
        while (*p == ' ') p++;
        if (*p == ',') { p++; continue; }
        break;
    }
    /* sorteren: length-first + bytewise (PG jsonb key-order) */
    for (int i = 1; i < o.n; i++) {
        char* k = o.keys[i]; char* v = o.vals[i];
        int j = i - 1;
        while (j >= 0 && ndb629_canon_key_less(k, o.keys[j])) {
            o.keys[j+1] = o.keys[j]; o.vals[j+1] = o.vals[j];
            j--;
        }
        o.keys[j+1] = k; o.vals[j+1] = v;
    }
    ndb629_buf b;
    ndb629_buf_init(&b);
    ndb629_buf_putc(&b, '{');
    for (int i = 0; i < o.n; i++) {
        if (i) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
        ndb629_buf_putc(&b, '"');
        ndb629_buf_puts(&b, o.keys[i], strlen(o.keys[i]));
        ndb629_buf_putc(&b, '"');
        ndb629_buf_putc(&b, ':');
        ndb629_buf_putc(&b, ' ');
        ndb629_buf_puts(&b, o.vals[i], strlen(o.vals[i]));
    }
    ndb629_buf_putc(&b, '}');
    for (int i = 0; i < o.n; i++) { ndb7_free((int64_t)(intptr_t)o.keys[i]); ndb7_free((int64_t)(intptr_t)o.vals[i]); }
    return (char*)(intptr_t)ndb629_buf_take(&b);
}

/* internal-ref residu: unknown-operand coercion — PG resolveert een
 * unknown-typed literal naar het operator-type (jsonb). Helper voor de
 * executor: valideert + normaliseert + canoniseert; 0 = ongeldig (22P02). */
static char* ndb629_strdup(const char* s) {
    size_t n = strlen(s) + 1;
    char* d = (char*)malloc(n);
    if (d) memcpy(d, s, n);
    return d;
}

int64_t ndb629_json_parse(int64_t vptr, int64_t is_jsonb);
int64_t ndb629_jsonb_canonize(int64_t vptr) {
    /* publieke int64-ABI wrapper rond ndb629_jsonb_canon */
    const char* s = (const char*)(intptr_t)vptr;
    char* c = ndb629_jsonb_canon(s);
    return (int64_t)(intptr_t)c;
}
int64_t ndb629_json_coerce(int64_t vptr) {
    int64_t p = ndb629_json_parse(vptr, 1);
    if (!p) return 0;
    char* c = ndb629_jsonb_canon((const char*)(intptr_t)p);
    ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)p);
    if (!c) return 0;
    return (int64_t)(intptr_t)c;
}

int64_t ndb629_json_parse(int64_t vptr, int64_t is_jsonb) {
    const char* s = (const char*)(intptr_t)vptr;
    if (!s) return 0;
    ndb629_buf b;
    ndb629_buf_init(&b);
    const char* p = s;
    ndb629_value(&b, &p, 1);
    if (!p) { ndb7_free((int64_t)(intptr_t)b.p); return 0; }
    p = ndb629_ws(p);
    if (*p != 0) { ndb7_free((int64_t)(intptr_t)b.p); return 0; } /* trailing garbage */
    if (!is_jsonb) {
        /* PG json rendert VERBATIM (originele tekst incl. spaties);
         * alleen valideren, niet normaliseren (orakel J1/J3/S5). */
        ndb7_free((int64_t)(intptr_t)b.p);
        return (int64_t)(intptr_t)ndb629_strdup(s);
    }
    return ndb629_buf_take(&b);
}

/* --- pad-parsing: '{a,b}' (PG array-literal) of [a,b]-vorm is al
 * gerenderd door de executor als '{...}'-tekst. Split op top-level
 * comma's (geen quotes/braces-nesting nodig voor pad-keys in de
 * acceptatie-matrix; PG-pad-keys zijn hier simpele identifiers). --- */

typedef struct {
    const char* items[32];
    size_t      lens[32];
    int         n;
} ndb629_path;

static int ndb629_path_parse(ndb629_path* pp, const char* s) {
    pp->n = 0;
    if (!s) return 0;
    if (*s == '{') s++;
    else return 0; /* alleen '{a,b}'-vorm in dit model */
    const char* st = s;
    int depth = 0;
    for (;;) {
        char c = *s;
        if (c == 0) {
            if (*st) {
                if (pp->n < 32) {
                    pp->items[pp->n] = st;
                    pp->lens[pp->n] = (size_t)(s - st);
                    pp->n++;
                }
            }
            break;
        }
        if (c == '{') depth++;
        if (c == '[') depth++;
        if (c == ']') depth--;
        if (c == '}' && depth == 0) {
            if (s > st) {
                if (pp->n < 32) {
                    pp->items[pp->n] = st;
                    pp->lens[pp->n] = (size_t)(s - st);
                    pp->n++;
                }
            }
            s++; /* over } */
            /* optioneel: trailing '%' tekst negeren */
            return 1;
        }
        if (c == ',' && depth == 0) {
            if (pp->n < 32) {
                pp->items[pp->n] = st;
                pp->lens[pp->n] = (size_t)(s - st);
                pp->n++;
            }
            st = s + 1;
        }
        s++;
    }
    return 1;
}

/* JSON-waarde opzoeken via pad (retourneert 0 = niet gevonden). */
static int ndb629_lookup(const char** valp, size_t* vlenp,
                         const char* j, size_t jlen,
                         ndb629_path* pp, int depth) {
    j = ndb629_ws(j);
    if (depth >= pp->n) {
        *valp = j;
        *vlenp = jlen;
        return 1;
    }
    if (*j == '"') {
        /* string: alleen exacte pad-match op depth<n maakt niet uit —
         * pad door een scalar is NULL in PG. */
        return 0;
    }
    if (*j == '{') {
        /* object-scan: zoek key j[0..] op depth */
        const char* k = j + 1;
        int bdepth = 0;
        for (;;) {
            k = ndb629_ws(k);
            if (*k != '"') return 0;
            /* key lezen */
            const char* ks = k + 1;
            const char* ke = ks;
            while (*ke && *ke != '"') {
                if (*ke == '\\' && ke[1]) ke++;
                ke++;
            }
            size_t klen = (size_t)(ke - ks);
            k = ke + 1;
            k = ndb629_ws(k);
            if (*k != ':') return 0;
            k++;
            k = ndb629_ws(k);
            /* waarde-eind bepalen (balance) */
            const char* vs = k;
            const char* ve = k;
            if (*k == '"') {
                ve = k + 1;
                while (*ve && *ve != '"') {
                    if (*ve == '\\' && ve[1]) ve++;
                    ve++;
                }
                if (*ve) ve++;
            } else if (*k == '{' || *k == '[') {
                int bd = 0;
                const char* q = k;
                while (*q) {
                    if (*q == '"') {
                        q++;
                        while (*q && *q != '"') {
                            if (*q == '\\' && q[1]) q++;
                            q++;
                        }
                        if (!*q) break;
                    } else if (*q == '{' || *q == '[') bd++;
                    else if (*q == '}' || *q == ']') {
                        bd--;
                        if (bd == 0) { q++; break; }
                    } else if (bd == 0 && (*q == ',')) break;
                    q++;
                }
                ve = q;
            } else {
                ve = k;
                while (*ve && *ve != ',' && *ve != '}') ve++;
            }
            if (klen == pp->lens[depth] &&
                memcmp(ks, pp->items[depth], klen) == 0) {
                return ndb629_lookup(valp, vlenp, vs,
                                     (size_t)(ve - vs), pp, depth + 1);
            }
            k = ve;
            k = ndb629_ws(k);
            if (*k == ',') { k++; bdepth = 0; continue; }
            if (*k == '}') return 0;
            (void)bdepth;
            return 0;
        }
    }
    if (*j == '[') {
        /* array-index-pad: key moet numeriek zijn */
        const char* k = pp->items[depth];
        size_t kl = pp->lens[depth];
        if (kl == 0 || kl > 9) return 0;
        long idx = 0;
        for (size_t i = 0; i < kl; i++) {
            if (k[i] < '0' || k[i] > '9') return 0;
            idx = idx * 10 + (k[i] - '0');
        }
        const char* q = j + 1;
        long cur = 0;
        for (;;) {
            q = ndb629_ws(q);
            if (*q == ']') return 0;
            const char* vs = q;
            const char* ve = q;
            if (*q == '"') {
                ve = q + 1;
                while (*ve && *ve != '"') {
                    if (*ve == '\\' && ve[1]) ve++;
                    ve++;
                }
                if (*ve) ve++;
            } else if (*q == '{' || *q == '[') {
                int bd = 0;
                const char* w = q;
                while (*w) {
                    if (*w == '"') {
                        w++;
                        while (*w && *w != '"') {
                            if (*w == '\\' && w[1]) w++;
                            w++;
                        }
                        if (!*w) break;
                    } else if (*w == '{' || *w == '[') bd++;
                    else if (*w == '}' || *w == ']') {
                        bd--;
                        if (bd == 0) { w++; break; }
                    } else if (bd == 0 && *w == ',') break;
                    w++;
                }
                ve = w;
            } else {
                ve = q;
                while (*ve && *ve != ',' && *ve != ']') ve++;
            }
            if (cur == idx) {
                return ndb629_lookup(valp, vlenp, vs,
                                     (size_t)(ve - vs), pp, depth + 1);
            }
            cur++;
            q = ve;
            q = ndb629_ws(q);
            if (*q == ',') { q++; continue; }
            return 0;
        }
    }
    return 0;
}

/* pad-extractie met copie (NULL 'null'-vorm wordt 0-geretourneerd
 * zodat de aanroeper PG NULL kan renderen). */
int64_t ndb629_path_extract(int64_t jptr, const char* path) {
    const char* j = (const char*)(intptr_t)jptr;
    if (!j) return 0;
    ndb629_path pp;
    if (!ndb629_path_parse(&pp, path)) return 0;
    const char* val = NULL;
    size_t vlen = 0;
    if (!ndb629_lookup(&val, &vlen, j, strlen(j), &pp, 0)) return 0;
    char* out = (char*)malloc(vlen + 1);
    memcpy(out, val, vlen);
    out[vlen] = 0;
    /* 'null' tekst binnen JSON is een JSON-null-WAARDE (string vorm
     * behouden); PG retourneert die als json 'null'. Niets doen. */
    return (int64_t)(intptr_t)out;
}

/* === internal-ref residu: echte jsonb-containment (+ echte merge) ===
 * PG-orakel :54330 (2sep): strstr-shortcut was fout —
 *   {"a": 1} @> 1                -> false  (oud NDB: true)
 *   {"x": {"a": 1}} @> {"a": 1}  -> false  (oud NDB: true)
 *   {"a": 1} @> {"a": 1.0}       -> true   (oud NDB: false; nummers naar
 *                                          waarde vergelijken, 1==1.0)
 *   [1,2,3] @> [1,3]             -> true   (oud NDB: false)
 * Recursief model op de GENORMALISEERDE tekst (jsonb_out): object bevat
 * object = alle rhs-paren aanwezig+contains; array bevat array = alle
 * rhs-elementen komt-for; scalars: type+waarde-gelijk (nummers numeriek). */
static int ndb629_num_eq(const char* a, const char* b) {
    /* genormaliseerde getallen: optioneel -, digits, .digits, e-notatie */
    char *ea, *eb;
    double va = strtod(a, &ea);
    double vb = strtod(b, &eb);
    if (ea == a || eb == b) return 0;
    while (*ea == ' ') ea++;
    while (*eb == ' ') eb++;
    if (*ea || *eb) return 0;
    return va == vb;
}

typedef struct {
    const char* keys[64];
    size_t      klen[64];
    const char* vals[64];
    size_t      vlen[64];
    int         n;
} ndb629_obj;

/* parse top-level paren van een genormaliseerd object (geen ws buiten
 * verwachte posities; values zijn ruwe slices) */
static int ndb629_obj_parse(ndb629_obj* o, const char* s) {
    o->n = 0;
    if (!s) return 0;
    while (*s == ' ') s++;
    if (*s != '{') return 0;
    s++;
    for (;;) {
        while (*s == ' ') s++;
        if (*s == '}' || *s == 0) return o->n ? 1 : 1;
        if (*s != '"') return 0;
        const char* ks = s + 1;
        const char* ke = ks;
        while (*ke && *ke != '"') { if (*ke == '\\' && ke[1]) ke++; ke++; }
        size_t klen = (size_t)(ke - ks);
        s = (*ke == '"') ? ke + 1 : ke;
        while (*s == ' ') s++;
        if (*s != ':') return 0;
        s++;
        while (*s == ' ') s++;
        /* value-slice (balance voor geneste containers) */
        const char* vs = s;
        if (*s == '"') {
            s++;
            while (*s && *s != '"') { if (*s == '\\' && s[1]) s++; s++; }
            if (*s) s++;
        } else if (*s == '{' || *s == '[') {
            int bd = 0;
            for (;;) {
                char c = *s;
                if (!c) break;
                if (c == '"') { s++; while (*s && *s != '"') { if (*s=='\\'&&s[1]) s++; s++; } if (*s) s++; continue; }
                if (c == '{' || c == '[') bd++;
                else if (c == '}' || c == ']') { bd--; if (bd == 0) { s++; break; } }
                s++;
            }
        } else {
            while (*s && *s != ',' && *s != '}' && *s != ']') s++;
        }
        size_t vlen = (size_t)(s - vs);
        if (o->n < 64) {
            o->keys[o->n] = ks; o->klen[o->n] = klen;
            o->vals[o->n] = vs; o->vlen[o->n] = vlen;
            o->n++;
        }
        while (*s == ' ') s++;
        if (*s == ',') { s++; continue; }
        if (*s == '}' || *s == 0) return 1;
        return 0;
    }
}

static int ndb629_is_num(const char* v, size_t n) {
    if (n == 0) return 0;
    size_t i = 0;
    if (v[0] == '-') i = 1;
    if (i >= n) return 0;
    int digits = 0, dot = 0, e = 0;
    for (; i < n; i++) {
        char c = v[i];
        if (c >= '0' && c <= '9') { digits = 1; continue; }
        if (c == '.' && !dot && !e) { dot = 1; continue; }
        if ((c == 'e' || c == 'E') && digits && !e) { e = 1; digits = 0; continue; }
        if ((c == '+' || c == '-') && e && !digits && (v[i-1]=='e' || v[i-1]=='E')) continue;
        return 0;
    }
    return digits;
}

static int ndb629_contains(const char* l, const char* r);

/* container-herkenning op slice (genormaliseerde tekst) */
static int ndb629_is_container(const char* v, size_t n) {
    return n >= 2 && (v[0] == '{' || v[0] == '[');
}

static int ndb629_val_contains(const char* l, size_t ll, const char* r, size_t rl) {
    /* gelijke lengte + memcmp = fast path; anders structureel */
    if (ll == rl && memcmp(l, r, ll) == 0) return 1;
    /* verschillende JSON-types -> nooit gelijk (object/array/scalar) */
    int lc = ndb629_is_container(l, ll);
    int rc = ndb629_is_container(r, rl);
    if (lc != rc) return 0;
    if (!lc) {
        /* scalars: string vs string -> ongelijk (memcmp faalde al);
         * nummer vs nummer -> waarde-vergelijking (1 == 1.0, orakel Q1) */
        if (ndb629_is_num(l, ll) && ndb629_is_num(r, rl)) {
            char ab[64], bb[64];
            if (ll < 63 && rl < 63) {
                memcpy(ab, l, ll); ab[ll] = 0;
                memcpy(bb, r, rl); bb[rl] = 0;
                return ndb629_num_eq(ab, bb);
            }
            return 0;
        }
        return 0;
    }
    /* containers: NUL-terminateer kopieen en recursief structuur */
    char* lb = (char*)malloc(ll + 1);
    char* rb = (char*)malloc(rl + 1);
    if (!lb || !rb) { ndb7_free((int64_t)(intptr_t)lb); ndb7_free((int64_t)(intptr_t)rb); return 0; }
    memcpy(lb, l, ll); lb[ll] = 0;
    memcpy(rb, r, rl); rb[rl] = 0;
    int out = ndb629_contains(lb, rb);
    ndb7_free((int64_t)(intptr_t)lb); ndb7_free((int64_t)(intptr_t)rb);
    return out;
}

static int ndb629_contains(const char* l, const char* r) {
    if (!l || !r) return 0;
    while (*l == ' ') l++;
    while (*r == ' ') r++;
    if (*r == '{') {
        ndb629_obj ro;
        if (!ndb629_obj_parse(&ro, r)) return 0;
        ndb629_obj lo;
        if (!ndb629_obj_parse(&lo, l) || *l != '{') return 0;
        for (int i = 0; i < ro.n; i++) {
            int found = 0;
            for (int j = 0; j < lo.n; j++) {
                if (ro.klen[i] == lo.klen[j]
                    && memcmp(ro.keys[i], lo.keys[j], ro.klen[i]) == 0) {
                    found = ndb629_val_contains(lo.vals[j], lo.vlen[j],
                                                ro.vals[i], ro.vlen[i]);
                    break;
                }
            }
            if (!found) return 0;
        }
        return 1;
    }
    if (*r == '[') {
        /* array bevat array: elk rhs-element moet ergens in lhs voorkomen
         * (PG jsonb: "comes before"-matching is NIET nodig; elk element
         * individueel). Slices van rhs top-level elementen. */
        const char* p = r;
        while (*p == ' ') p++;
        p++; /* [ */
        const char* lp = l;
        while (*lp == ' ') lp++;
        if (*lp != '[') return 0;
        for (;;) {
            while (*p == ' ') p++;
            if (*p == ']' || *p == 0) break;
            const char* vs = p;
            if (*p == '"') {
                p++;
                while (*p && *p != '"') { if (*p == '\\' && p[1]) p++; p++; }
                if (*p) p++;
            } else if (*p == '{' || *p == '[') {
                int bd = 0;
                for (;;) {
                    char c = *p;
                    if (!c) break;
                    if (c == '"') { p++; while (*p && *p != '"') { if (*p=='\\'&&p[1]) p++; p++; } if (*p) p++; continue; }
                    if (c == '{' || c == '[') bd++;
                    else if (c == '}' || c == ']') { bd--; if (bd == 0) { p++; break; } }
                    p++;
                }
            } else {
                while (*p && *p != ',' && *p != ']') p++;
            }
            size_t vlen = (size_t)(p - vs);
            /* zoek vs in lhs-array */
            int found = 0;
            const char* q = lp + 1;
            for (;;) {
                while (*q == ' ') q++;
                if (*q == ']' || *q == 0) break;
                const char* ws2 = q;
                if (*q == '"') {
                    q++;
                    while (*q && *q != '"') { if (*q == '\\' && q[1]) q++; q++; }
                    if (*q) q++;
                } else if (*q == '{' || *q == '[') {
                    int bd = 0;
                    for (;;) {
                        char c = *q;
                        if (!c) break;
                        if (c == '"') { q++; while (*q && *q != '"') { if (*q=='\\'&&q[1]) q++; q++; } if (*q) q++; continue; }
                        if (c == '{' || c == '[') bd++;
                        else if (c == '}' || c == ']') { bd--; if (bd == 0) { q++; break; } }
                        q++;
                    }
                } else {
                    while (*q && *q != ',' && *q != ']') q++;
                }
                size_t wl = (size_t)(q - ws2);
                if (ndb629_val_contains(ws2, wl, vs, vlen)) { found = 1; break; }
                while (*q == ' ') q++;
                if (*q == ',') { q++; continue; }
                break;
            }
            if (!found) return 0;
            while (*p == ' ') p++;
            if (*p == ',') { p++; continue; }
            break;
        }
        return 1;
    }
    /* scalar rhs + ARRAY lhs: top-level element-lidmaatschap (orakel
     * P10 '[1,2]'@>'1'=True, X5 '["a"]'@>'"a"'=True; geneste object-
     * paren blijven strikt — X1/P12=False). */
    {
        const char* al = l;
        while (*al == ' ') al++;
        if (*al == '[') {
            size_t rl2 = strlen(r);
            const char* q = al + 1;
            for (;;) {
                while (*q == ' ') q++;
                if (*q == ']' || *q == 0) break;
                const char* ws2 = q;
                if (*q == '"') {
                    q++;
                    while (*q && *q != '"') { if (*q=='\\'&&q[1]) q++; q++; }
                    if (*q) q++;
                } else if (*q == '{' || *q == '[') {
                    int bd = 0;
                    for (;;) {
                        char c = *q;
                        if (!c) break;
                        if (c == '"') { q++; while (*q && *q != '"') { if (*q=='\\'&&q[1]) q++; q++; } if (*q) q++; continue; }
                        if (c == '{' || c == '[') bd++;
                        else if (c == '}' || c == ']') { bd--; if (bd == 0) { q++; break; } }
                        q++;
                    }
                } else {
                    while (*q && *q != ',' && *q != ']') q++;
                }
                size_t wl = (size_t)(q - ws2);
                if (ndb629_val_contains(ws2, wl, r, rl2)) return 1;
                while (*q == ' ') q++;
                if (*q == ',') { q++; continue; }
                break;
            }
            return 0;
        }
    }
    /* scalar rhs: gelijkheid */
    size_t ll = strlen(l), rl = strlen(r);
    return ndb629_val_contains(l, ll, r, rl);
}


/* internal-ref: JSON-string-slice (zonder quotes) vs raw tekst vergelijken.
 * PG ?-semantiek: key/element als string-waarde; alleen \\/ decodemt
 * naar / (orakel: '["a\/b"]' ? 'a/b' = True); andere escapes raw. */
static int ndb629_json_streq(const char* s, size_t sl, const char* r, size_t rl) {
    size_t i = 0, j = 0;
    while (i < sl && j < rl) {
        char c = s[i];
        if (c == '\\' && i + 1 < sl) {
            char n = s[i+1];
            char dec = (n == '/') ? '/' : n;  /* \\/ -> /, rest raw */
            if (dec != r[j]) return 0;
            i += 2; j++;
            continue;
        }
        if (c != r[j]) return 0;
        i++; j++;
    }
    return i == sl && j == rl;
}
/* === OPERATOREN ===
 * op: 42=->, 43=->>, 44=#>, 45=#>>, 46=@>, 47=?, 24=|| (jsonb-merge),
 *     21=- (jsonb delete). l/r = raw slots (tekst-pointers), rty:
 *     0=text-waarde, 1=int (array-index), 2=pad-array '{a,b}'-tekst.
 * Retour: nieuwe string-pointer, 0=NULL-resultaat,
 *     -1=42883 (operator bestaat niet), -2=22023 (invalid parameter). */
/* === internal-ref-r2-helpers (standalone bewezen 37/37; n637_-prefix) === */
/* ---------- generieke span-helpers (n637_-prefix, zelfstandig) ---------- */
static const char *n637_ws(const char *s) { while (*s==' '||*s=='\t'||*s=='\n'||*s=='\r') s++; return s; }

/* span van de waarde die begint bij k; retour = ptr NA de waarde, of NULL */
static const char *n637_value(const char *k, const char **vs, size_t *vl) {
    k = n637_ws(k);
    const char *st = k;
    if (*k == '"') {
        k++;
        while (*k && *k != '"') { if (*k=='\\' && k[1]) k++; k++; }
        if (*k != '"') return NULL;
        k++;
    } else if (*k == '{' || *k == '[') {
        int depth = 0;
        while (*k) {
            if (*k == '"') {
                k++;
                while (*k && *k != '"') { if (*k=='\\' && k[1]) k++; k++; }
                if (!*k) return NULL;
            } else if (*k == '{' || *k == '[') {
                depth++;
            } else if (*k == '}' || *k == ']') {
                if (depth == 0) break;
                depth--;
                if (depth == 0) { k++; break; }
            }
            k++;
        }
    } else {
        while (*k && *k != ',' && *k != '}' && *k != ']') k++;
        if (k == st) return NULL;
    }
    *vs = st; *vl = (size_t)(k - st);
    return k;
}

typedef struct { char *p; size_t len, cap; } N637Buf;
static void n637b_init(N637Buf *b) { b->cap = 64; b->len = 0; b->p = malloc(b->cap); b->p[0] = 0; }
static void n637b_put(N637Buf *b, const char *s, size_t n) {
    if (b->len + n + 1 > b->cap) { while (b->len + n + 1 > b->cap) b->cap *= 2; b->p = realloc(b->p, b->cap); }
    memcpy(b->p + b->len, s, n); b->len += n; b->p[b->len] = 0;
}
static char *n637b_take(N637Buf *b) { return b->p; }

static char *n637_dup(const char *s) { size_t l = strlen(s); char *d = malloc(l + 1); memcpy(d, s, l + 1); return d; }

/* array helpers: j wijst op '[' */
static int n637_arr_count(const char *j, int64_t *out) {
    const char *p = n637_ws(j);
    if (*p != '[') return 0;
    p = n637_ws(p + 1);
    int64_t n = 0;
    if (*p == ']') { *out = 0; return 1; }
    while (*p) {
        const char *vs; size_t vl;
        const char *e = n637_value(p, &vs, &vl);
        if (!e) return 0;
        n++;
        p = n637_ws(e);
        if (*p == ',') { p = n637_ws(p + 1); continue; }
        if (*p == ']') { *out = n; return 1; }
        return 0;
    }
    return 0;
}

static int n637_arr_elem(const char *j, int64_t i, const char **es, size_t *el) {
    const char *p = n637_ws(j);
    if (*p != '[' || i < 0) return 0;
    p = n637_ws(p + 1);
    int64_t n = 0;
    while (*p && *p != ']') {
        const char *vs; size_t vl;
        const char *e = n637_value(p, &vs, &vl);
        if (!e) return 0;
        if (n == i) { *es = vs; *el = vl; return 1; }
        n++;
        p = n637_ws(e);
        if (*p == ',') { p = n637_ws(p + 1); continue; }
        break;
    }
    return 0;
}

/* vind key in object; retour ptr na de waarde, of NULL indien afwezig */
static const char *n637_obj_find(const char *obj, const char *key, size_t klen,
                                 const char **vs, size_t *vl) {
    const char *p = n637_ws(obj);
    if (*p != '{') return NULL;
    p = n637_ws(p + 1);
    while (*p && *p != '}') {
        if (*p != '"') return NULL;
        const char *ks = p + 1;
        const char *ke = ks;
        while (*ke && *ke != '"') { if (*ke=='\\' && ke[1]) ke++; ke++; }
        if (*ke != '"') return NULL;
        size_t kl = (size_t)(ke - ks);
        p = n637_ws(ke + 1);
        if (*p != ':') return NULL;
        p = n637_ws(p + 1);
        const char *v0; size_t vlen;
        const char *e = n637_value(p, &v0, &vlen);
        if (!e) return NULL;
        if (kl == klen && memcmp(ks, key, klen) == 0) { *vs = v0; *vl = vlen; return e; }
        p = n637_ws(e);
        if (*p == ',') { p = n637_ws(p + 1); continue; }
        break;
    }
    return NULL;
}

/* ---------- container-reconstructie ---------- */
/* herbouw object met waarde van key vervangen (key moet bestaan) */
static char *n637_obj_replace(const char *obj, const char *key, size_t klen, const char *nv) {
    N637Buf b; n637b_init(&b);
    n637b_put(&b, "{", 1);
    const char *p = n637_ws(obj) + 1;
    int first = 1;
    while (*p && *p != '}') {
        const char *ks = p + 1;
        const char *ke = ks;
        while (*ke && *ke != '"') { if (*ke=='\\' && ke[1]) ke++; ke++; }
        size_t kl = (size_t)(ke - ks);
        p = n637_ws(ke + 1);
        if (*p != ':') { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        p = n637_ws(p + 1);
        const char *v0; size_t vlen;
        const char *e = n637_value(p, &v0, &vlen);
        if (!e) { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        int match = (kl == klen && memcmp(ks, key, klen) == 0);
        if (!first) n637b_put(&b, ", ", 2);
        n637b_put(&b, "\"", 1);
        n637b_put(&b, ks, kl);
        n637b_put(&b, "\": ", 3);
        if (match) n637b_put(&b, nv, strlen(nv));
        else n637b_put(&b, v0, vlen);
        first = 0;
        p = n637_ws(e);
        if (*p == ',') { p = n637_ws(p + 1); continue; }
        break;
    }
    n637b_put(&b, "}", 1);
    return n637b_take(&b);
}

/* herbouw object zonder key (key kan afwezig zijn → kopie) */
static char *n637_obj_delete(const char *obj, const char *key, size_t klen) {
    N637Buf b; n637b_init(&b);
    n637b_put(&b, "{", 1);
    const char *p = n637_ws(obj) + 1;
    int first = 1;
    while (*p && *p != '}') {
        const char *ks = p + 1;
        const char *ke = ks;
        while (*ke && *ke != '"') { if (*ke=='\\' && ke[1]) ke++; ke++; }
        size_t kl = (size_t)(ke - ks);
        p = n637_ws(ke + 1);
        if (*p != ':') { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        p = n637_ws(p + 1);
        const char *v0; size_t vlen;
        const char *e = n637_value(p, &v0, &vlen);
        if (!e) { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        int match = (kl == klen && memcmp(ks, key, klen) == 0);
        if (!match) {
            if (!first) n637b_put(&b, ", ", 2);
            n637b_put(&b, "\"", 1);
            n637b_put(&b, ks, kl);
            n637b_put(&b, "\": ", 3);
            n637b_put(&b, v0, vlen);
            first = 0;
        }
        p = n637_ws(e);
        if (*p == ',') { p = n637_ws(p + 1); continue; }
        break;
    }
    n637b_put(&b, "}", 1);
    return n637b_take(&b);
}

/* voeg key+nv toe; jsonb key-volgorde: kortere key eerst, dan bytewise
 * (orakel W6: '{"a":1}' + {0} -> '{"0": 9, "a": 1}'). */
static int n637_key_cmp(const char *a, size_t al, const char *b, size_t bl) {
    if (al != bl) return al < bl ? -1 : 1;
    return memcmp(a, b, al);
}
static char *n637_obj_add(const char *obj, const char *key, size_t klen, const char *nv) {
    N637Buf b; n637b_init(&b);
    n637b_put(&b, "{", 1);
    const char *p = n637_ws(obj) + 1;
    int wrote = 0;
    int placed = 0;
    while (*p && *p != '}') {
        const char *ks = p + 1;
        const char *ke = ks;
        while (*ke && *ke != '"') { if (*ke=='\\' && ke[1]) ke++; ke++; }
        size_t kl = (size_t)(ke - ks);
        p = n637_ws(ke + 1);
        if (*p != ':') { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        p = n637_ws(p + 1);
        const char *v0; size_t vlen;
        const char *e = n637_value(p, &v0, &vlen);
        if (!e) { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        if (!placed && n637_key_cmp(key, klen, ks, kl) < 0) {
            if (wrote) n637b_put(&b, ", ", 2);
            n637b_put(&b, "\"", 1);
            n637b_put(&b, key, klen);
            n637b_put(&b, "\": ", 3);
            n637b_put(&b, nv, strlen(nv));
            wrote = 1; placed = 1;
        }
        if (wrote) n637b_put(&b, ", ", 2);
        n637b_put(&b, "\"", 1);
        n637b_put(&b, ks, kl);
        n637b_put(&b, "\": ", 3);
        n637b_put(&b, v0, vlen);
        wrote = 1;
        p = n637_ws(e);
        if (*p == ',') { p = n637_ws(p + 1); continue; }
        break;
    }
    if (!placed) {
        if (wrote) n637b_put(&b, ", ", 2);
        n637b_put(&b, "\"", 1);
        n637b_put(&b, key, klen);
        n637b_put(&b, "\": ", 3);
        n637b_put(&b, nv, strlen(nv));
    }
    n637b_put(&b, "}", 1);
    return n637b_take(&b);
}

/* herbouw array met element ix vervangen door nv */
static char *n637_arr_replace(const char *arr, int64_t ix, const char *nv) {
    int64_t n;
    if (!n637_arr_count(arr, &n)) return NULL;
    N637Buf b; n637b_init(&b);
    n637b_put(&b, "[", 1);
    for (int64_t i = 0; i < n; i++) {
        const char *es; size_t el;
        if (!n637_arr_elem(arr, i, &es, &el)) { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        if (i) n637b_put(&b, ", ", 2);
        if (i == ix) n637b_put(&b, nv, strlen(nv));
        else n637b_put(&b, es, el);
    }
    n637b_put(&b, "]", 1);
    return n637b_take(&b);
}

/* herbouw array zonder element ix */
static char *n637_arr_delete(const char *arr, int64_t ix) {
    int64_t n;
    if (!n637_arr_count(arr, &n)) return NULL;
    N637Buf b; n637b_init(&b);
    n637b_put(&b, "[", 1);
    for (int64_t i = 0; i < n; i++) {
        if (i == ix) continue;
        const char *es; size_t el;
        if (!n637_arr_elem(arr, i, &es, &el)) { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        if (b.len > 1) n637b_put(&b, ", ", 2);
        n637b_put(&b, es, el);
    }
    n637b_put(&b, "]", 1);
    return n637b_take(&b);
}

/* voeg nv in op positie pos (0..n) */
static char *n637_arr_insert(const char *arr, int64_t pos, const char *nv) {
    int64_t n;
    if (!n637_arr_count(arr, &n)) return NULL;
    if (pos < 0) pos = 0;
    if (pos > n) pos = n;
    N637Buf b; n637b_init(&b);
    n637b_put(&b, "[", 1);
    int wrote = 0;
    /* eerst nv (prepend/insert), daarna ALLE n elementen */
    for (int64_t i = 0; i < n; i++) {
        if (i == pos) {
            if (wrote) n637b_put(&b, ", ", 2);
            n637b_put(&b, nv, strlen(nv));
            wrote = 1;
        }
        const char *es; size_t el;
        if (!n637_arr_elem(arr, i, &es, &el)) { ndb7_free((int64_t)(intptr_t)b.p); return NULL; }
        if (wrote) n637b_put(&b, ", ", 2);
        n637b_put(&b, es, el);
        wrote = 1;
    }
    if (pos >= n) { /* append */
        if (wrote) n637b_put(&b, ", ", 2);
        n637b_put(&b, nv, strlen(nv));
    }
    n637b_put(&b, "]", 1);
    return n637b_take(&b);
}

static int n637_is_int_text(const char *s, size_t n) {
    if (n == 0) return 0;
    size_t i = 0;
    if (s[0] == '-') { if (n == 1) return 0; i = 1; }
    for (; i < n; i++) if (s[i] < '0' || s[i] > '9') return 0;
    return 1;
}

/* ---------- #- pad-delete (recursief) ---------- */
/* items: pad-elementen. Retour: malloc-string, of -3 = 22P02. */
static int64_t n637_delete_rec(const char *j, const char **items, const size_t *lens, int n) {
    if (n == 0) return (int64_t)(intptr_t)n637_dup(j);
    const char *c0 = n637_ws(j);
    const char *item = items[0];
    size_t ilen = lens[0];
    if (*c0 == '{') {
        const char *vs; size_t vl;
        if (!n637_obj_find(c0, item, ilen, &vs, &vl)) {
            return (int64_t)(intptr_t)n637_dup(j); /* key afwezig: no-op */
        }
        if (n == 1) {
            char *r = n637_obj_delete(c0, item, ilen);
            if (!r) return -1;
            return (int64_t)(intptr_t)r;
        }
        char *tmp = malloc(vl + 1);
        if (!tmp) return -1;
        memcpy(tmp, vs, vl); tmp[vl] = 0;
        int64_t sub = n637_delete_rec(tmp, items + 1, lens + 1, n - 1);
        ndb7_free((int64_t)(intptr_t)tmp);
        if (sub == -3 || sub == -1) return sub;
        char *r = n637_obj_replace(c0, item, ilen, (const char *)(intptr_t)sub);
        ndb7_free((int64_t)(intptr_t)(void *)(intptr_t)sub);
        if (!r) return -1;
        return (int64_t)(intptr_t)r;
    }
    if (*c0 == '[') {
        if (!n637_is_int_text(item, ilen)) return -3; /* 22P02 */
        long long iv = atoll(item);
        int64_t cnt;
        if (!n637_arr_count(c0, &cnt)) return -1;
        long long ix = iv < 0 ? iv + cnt : iv;
        if (ix < 0 || ix >= cnt) return (int64_t)(intptr_t)n637_dup(j); /* oob: no-op */
        if (n == 1) {
            char *r = n637_arr_delete(c0, ix);
            if (!r) return -1;
            return (int64_t)(intptr_t)r;
        }
        const char *es; size_t el;
        if (!n637_arr_elem(c0, ix, &es, &el)) return -1;
        char *tmp = malloc(el + 1);
        if (!tmp) return -1;
        memcpy(tmp, es, el); tmp[el] = 0;
        int64_t sub = n637_delete_rec(tmp, items + 1, lens + 1, n - 1);
        ndb7_free((int64_t)(intptr_t)tmp);
        if (sub == -3 || sub == -1) return sub;
        char *r = n637_arr_replace(c0, ix, (const char *)(intptr_t)sub);
        ndb7_free((int64_t)(intptr_t)(void *)(intptr_t)sub);
        if (!r) return -1;
        return (int64_t)(intptr_t)r;
    }
    /* scalar: no-op (ook met resterend pad) */
    return (int64_t)(intptr_t)n637_dup(j);
}

typedef struct {
    const char *items[32];
    size_t lens[32];
    int n;
} N637Path;

static int n637_path_parse(N637Path *pp, const char *s) {
    pp->n = 0;
    if (!s) return 0;
    if (*s == '{') s++;
    else return 0;
    while (*s && *s != '}') {
        const char *st = s;
        while (*s && *s != ',' && *s != '}') s++;
        size_t l = (size_t)(s - st);
        while (l > 0 && st[0] == ' ') { st++; l--; }
        while (l > 0 && st[l - 1] == ' ') l--;
        if (l > 0) {
            if (pp->n >= 32) return 0;
            pp->items[pp->n] = st;
            pp->lens[pp->n] = l;
            pp->n++;
        }
        if (*s == ',') s++;
    }
    return 1;
}

/* entry: j = jsonb-tekst, p = pad-tekst '{a,b}' */
static int64_t n637_path_delete(const char *j, const char *p) {
    N637Path pp;
    if (!n637_path_parse(&pp, p)) return 0;
    return n637_delete_rec(j, pp.items, pp.lens, pp.n);
}

/* ---------- jsonb_set (recursief) ---------- */
static int64_t n637_set_rec(const char *j, char keys[][128], int nk, const char *v) {
    if (nk == 0) return (int64_t)(intptr_t)n637_dup(j);
    const char *c0 = n637_ws(j);
    const char *item = keys[0];
    size_t ilen = strlen(item);
    if (*c0 == '{') {
        const char *vs; size_t vl;
        const char *e = n637_obj_find(c0, item, ilen, &vs, &vl);
        if (!e) {
            if (nk == 1) {
                char *r = n637_obj_add(c0, item, ilen, v); /* create (V3/Z12) */
                if (!r) return -1;
                return (int64_t)(intptr_t)r;
            }
            return (int64_t)(intptr_t)n637_dup(j); /* mid-path missing: no-op (V1/Z1) */
        }
        if (nk == 1) {
            char *r = n637_obj_replace(c0, item, ilen, v);
            if (!r) return -1;
            return (int64_t)(intptr_t)r;
        }
        char *tmp = malloc(vl + 1);
        if (!tmp) return -1;
        memcpy(tmp, vs, vl); tmp[vl] = 0;
        int64_t sub = n637_set_rec(tmp, keys + 1, nk - 1, v);
        ndb7_free((int64_t)(intptr_t)tmp);
        if (sub == -5 || sub == -1) return sub;
        char *r = n637_obj_replace(c0, item, ilen, (const char *)(intptr_t)sub);
        ndb7_free((int64_t)(intptr_t)(void *)(intptr_t)sub);
        if (!r) return -1;
        return (int64_t)(intptr_t)r;
    }
    if (*c0 == '[') {
        if (!n637_is_int_text(item, ilen)) return -5; /* 22P02 (Z2/V5) */
        long long iv = atoll(item);
        int64_t cnt;
        if (!n637_arr_count(c0, &cnt)) return -1;
        long long ix = iv < 0 ? iv + cnt : iv;
        if (nk == 1) {
            char *r;
            if (ix < 0) r = n637_arr_insert(c0, 0, v);            /* neg-oob: prepend (Y12) */
            else if (ix >= cnt) r = n637_arr_insert(c0, cnt, v);  /* oob: append (M15/V4) */
            else r = n637_arr_replace(c0, ix, v);
            if (!r) return -1;
            return (int64_t)(intptr_t)r;
        }
        if (ix < 0 || ix >= cnt) return (int64_t)(intptr_t)n637_dup(j); /* mid-path oob: no-op */
        const char *es; size_t el;
        if (!n637_arr_elem(c0, ix, &es, &el)) return -1;
        char *tmp = malloc(el + 1);
        if (!tmp) return -1;
        memcpy(tmp, es, el); tmp[el] = 0;
        int64_t sub = n637_set_rec(tmp, keys + 1, nk - 1, v);
        ndb7_free((int64_t)(intptr_t)tmp);
        if (sub == -5 || sub == -1) return sub;
        char *r = n637_arr_replace(c0, ix, (const char *)(intptr_t)sub);
        ndb7_free((int64_t)(intptr_t)(void *)(intptr_t)sub);
        if (!r) return -1;
        return (int64_t)(intptr_t)r;
    }
    /* scalar target: no-op (W4-klasse) */
    return (int64_t)(intptr_t)n637_dup(j);
}

static int64_t n637_jsonb_set(const char *j, const char *p, const char *v) {
    const char *pk = strchr(p, '{');
    if (!pk) return 0;
    static char keys[6][128];
    int nk = 0;
    const char *q = pk + 1;
    while (*q && *q != '}') {
        const char *st = q;
        while (*q && *q != ',' && *q != '}') q++;
        size_t kl = (size_t)(q - st);
        while (kl > 0 && st[0] == ' ') { st++; kl--; }
        while (kl > 0 && st[kl - 1] == ' ') kl--;
        if (kl == 0) { if (*q == ',') q++; continue; }
        if (nk >= 6 || kl >= 128) return 0;
        memcpy(keys[nk], st, kl);
        keys[nk][kl] = 0;
        nk++;
        if (*q == ',') q++;
    }
    if (nk == 0) return (int64_t)(intptr_t)n637_dup(j); /* leeg pad: no-op (V9) */
    return n637_set_rec(j, keys, nk, v);
}


static int64_t ndb637_mid_result(ndb629_buf* b, const char* j, ndb629_path* pp, int d);
/* --- internal-ref: array-helpers (top-level elementen van '[...]') --- */
/* tel top-level elementen; j moet op '[' wijzen (na ws). 0 = misvormd. */
static int ndb629_array_count(const char* j, int64_t* n_out) {
    const char* p = j + 1;
    int64_t n = 0;
    p = ndb629_ws(p);
    if (*p == ']') { *n_out = 0; return 1; }
    int depth = 0;
    for (;;) {
        if (*p == 0) return 0;
        if (*p == '\"') {
            p++;
            while (*p && *p != '\"') {
                if (*p == '\\' && p[1]) p++;
                p++;
            }
            if (!*p) return 0;
            p++;
        } else if (*p == '[' || *p == '{') {
            depth++;
            p++;
            while (*p && depth > 0) {
                if (*p == '\"') {
                    p++;
                    while (*p && *p != '\"') {
                        if (*p == '\\' && p[1]) p++;
                        p++;
                    }
                    if (!*p) return 0;
                } else if (*p == '[' || *p == '{') depth++;
                else if (*p == ']' || *p == '}') depth--;
                p++;
            }
            if (depth != 0) return 0;
        } else {
            while (*p && *p != ',' && *p != ']') p++;
            if (*p == 0) return 0;
        }
        n++;
        p = ndb629_ws(p);
        if (*p == ',') { p++; p = ndb629_ws(p); continue; }
        if (*p == ']') { *n_out = n; return 1; }
        return 0;
    }
}

/* internal-ref: generieke container-walkers voor '{a,b}'-PG-array-tekst
 * (ndb629_array_count/elem_at zijn [..]-only). Zelfde state-machine,
 * sluit-teken als parameter. */
static int ndb640_cont_count(const char* j, int64_t* n_out) {
    char open_c = *j;
    char close_c = (open_c == '{') ? '}' : ']';
    const char* p = j + 1;
    int64_t n = 0;
    p = ndb629_ws(p);
    if (*p == close_c) { *n_out = 0; return 1; }
    int depth = 0;
    for (;;) {
        if (*p == 0) return 0;
        if (*p == '"') {
            p++;
            while (*p && *p != '"') {
                if (*p == '\\' && p[1]) p++;
                p++;
            }
            if (!*p) return 0;
            p++;
        } else if (*p == '[' || *p == '{') {
            depth++;
            p++;
            while (*p && depth > 0) {
                if (*p == '"') {
                    p++;
                    while (*p && *p != '"') {
                        if (*p == '\\' && p[1]) p++;
                        p++;
                    }
                    if (!*p) return 0;
                } else if (*p == '[' || *p == '{') depth++;
                else if (*p == ']' || *p == '}') depth--;
                p++;
            }
            if (depth != 0) return 0;
        } else {
            while (*p && *p != ',' && *p != close_c) p++;
            if (*p == 0) return 0;
        }
        n++;
        p = ndb629_ws(p);
        if (*p == ',') { p++; p = ndb629_ws(p); continue; }
        if (*p == close_c) { *n_out = n; return 1; }
        return 0;
    }
}

static int ndb640_cont_elem_at(const char* j, int64_t i, const char** s_out, size_t* l_out) {
    char open_c = *j;
    char close_c = (open_c == '{') ? '}' : ']';
    const char* p = j + 1;
    p = ndb629_ws(p);
    if (*p == close_c) return 0;
    int64_t cur = 0;
    int depth = 0;
    for (;;) {
        if (*p == 0) return 0;
        const char* es = p;
        if (*p == '"') {
            p++;
            while (*p && *p != '"') {
                if (*p == '\\' && p[1]) p++;
                p++;
            }
            if (!*p) return 0;
            p++;
        } else if (*p == '[' || *p == '{') {
            depth++;
            p++;
            while (*p && depth > 0) {
                if (*p == '"') {
                    p++;
                    while (*p && *p != '"') {
                        if (*p == '\\' && p[1]) p++;
                        p++;
                    }
                    if (!*p) return 0;
                } else if (*p == '[' || *p == '{') depth++;
                else if (*p == ']' || *p == '}') depth--;
                p++;
            }
        } else {
            while (*p && *p != ',' && *p != close_c) p++;
        }
        if (cur == i) {
            const char* ee = p;
            *s_out = es;
            *l_out = (size_t)(ee - es);
            return 1;
        }
        cur++;
        p = ndb629_ws(p);
        if (*p == ',') { p++; p = ndb629_ws(p); continue; }
        return 0;
    }
}

/* element i als [start,len)-slice (raw tekst, inclusief eventuele ws). */
static int ndb629_array_elem_at(const char* j, int64_t i, const char** s_out, size_t* l_out) {
    const char* p = j + 1;
    p = ndb629_ws(p);
    if (*p == ']') return 0;
    int64_t cur = 0;
    int depth = 0;
    for (;;) {
        if (*p == 0) return 0;
        const char* st = p;
        if (*p == '\"') {
            p++;
            while (*p && *p != '\"') {
                if (*p == '\\' && p[1]) p++;
                p++;
            }
            if (!*p) return 0;
            p++;
        } else if (*p == '[' || *p == '{') {
            depth++;
            p++;
            while (*p && depth > 0) {
                if (*p == '\"') {
                    p++;
                    while (*p && *p != '\"') {
                        if (*p == '\\' && p[1]) p++;
                        p++;
                    }
                    if (!*p) return 0;
                } else if (*p == '[' || *p == '{') depth++;
                else if (*p == ']' || *p == '}') depth--;
                p++;
            }
        } else {
            while (*p && *p != ',' && *p != ']') p++;
        }
        const char* en = p;
        while (en > st && (en[-1] == ' ' || en[-1] == '\t' || en[-1] == '\n' || en[-1] == '\r')) en--;
        if (cur == i) { *s_out = st; *l_out = (size_t)(en - st); return 1; }
        cur++;
        p = ndb629_ws(p);
        if (*p == ',') { p++; p = ndb629_ws(p); continue; }
        if (*p == ']') return 0;
        return 0;
    }
}

/* --- internal-ref: #- (path-delete) op container-hoofd ---
 * Retourneert malloc-tekenreeks (int64), 0 = NULL-path, -1 = 42883,
 * -3 = 22P02 path element is not an integer. Semantiek: orakel Y1-Y5,
 * Z3-Z5, W5, V7, V8 (PG18.1). */
/* internal-ref r2: pad-delete wrapper — echte recursie zit in n637_path_delete
 * (standalone bewezen tegen de PG18.1-orakelmatrix, 37/37). Pad via de
 * bestaande ndb629_path-parse; vertaal naar items/lens-arrays. */
static int64_t ndb637_path_delete(const char* j, ndb629_path* pp) {
    return n637_delete_rec(j, pp->items, pp->lens, pp->n);
}



/* === internal-ref: SQL/JSON path-familie (@? @@ ?| ?& jsonb_path_*) ===
 * Sweep r263: jsonb @? (jsonb_path_exists) rendert ALTIJD False (hit én
 * miss); jsonb_path_query/first/array/match/exists -> 42883; ?& -> 42601;
 * ?| idem verwacht. Root cause: '@' had alleen de '@>'-twee-teken-tak
 * (ch==64 && next==62) in de tokenizer — '@?' viel er STIL tussenuit
 * (internal-ref-familie); daarna parste '?' de path-string als top-level
 * key-check ('$.a' als letterlijke key) -> nooit match -> altijd False.
 * De 6 path-functies waren ordinary function-lookup-gaten.
 *
 * Orakel PG18.1 :54330 (3sep) — gedrag gevat in de NC-suite.
 *
 * Implementatie: pad-evaluator over de GENORMALISEERDE jsonb-tekst
 * (zelfde model als ndb629_path_extract / n637_*). Grammatica-subset
 * die ORM's (Django/SQLAlchemy) uitzenden: [strict|lax] $ (.key |
 * [idx] | [i to j] | [*])* met optioneel filter ' ? (@ OP literal)'
 * op de laatste toegang; @@-predicaat '$.path OP literal'.
 * Retourneconventies n656_eval:
 *   -2 = syntax error in jsonpath (-> 42601)
 *   -3 = strict array-accessor op non-array (-> 22033)
 *    0 = geen resultaat (miss/lege sequence)
 */

typedef struct {
    const char* s;
    size_t      n;
    int         kind; /* -1=leeg 0=null 1=bool 2=num 3=str 4=arr 5=obj */
} n656_jv;

static void n656_classify(n656_jv* v) {
    v->kind = -1;
    if (!v->s || v->n == 0) return;
    char c = v->s[0];
    if (c == '"') v->kind = 3;
    else if (c == '{') v->kind = 5;
    else if (c == '[') v->kind = 4;
    else if (c == 't' || c == 'f') v->kind = 1;
    else if (c == 'n') v->kind = 0;
    else v->kind = 2;
}

static int n656_is_null_jv(const n656_jv* v) {
    return v->kind == 0 && v->n == 4 && memcmp(v->s, "null", 4) == 0;
}

/* ---- waarde-einde-scannen (vanaf vstart, binnen [j, j+jlen)) ---- */
static const char* n656_val_end(const char* j, size_t jlen, const char* p) {
    const char* lim = j + jlen;
    if (p >= lim) return p;
    if (*p == '"') {
        const char* ve = p + 1;
        while (ve < lim && *ve && *ve != '"') {
            if (*ve == '\\' && ve[1]) ve++;
            ve++;
        }
        if (ve < lim && *ve) ve++;
        return ve;
    }
    if (*p == '{' || *p == '[') {
        int bd = 0;
        const char* w = p;
        while (w < lim && *w) {
            if (*w == '"') {
                w++;
                while (w < lim && *w && *w != '"') {
                    if (*w == '\\' && w[1]) w++;
                    w++;
                }
                if (w >= lim || !*w) break;
            } else if (*w == '{' || *w == '[') bd++;
            else if (*w == '}' || *w == ']') {
                bd--;
                if (bd == 0) { w++; break; }
            } else if (bd == 0 && *w == ',') break;
            w++;
        }
        return w;
    }
    /* scalar: tot , } ] of witruimte-einde */
    const char* ve = p;
    while (ve < lim && *ve && *ve != ',' && *ve != '}' && *ve != ']'
           && *ve != ' ' && *ve != '\n' && *ve != '\t' && *ve != '\r') ve++;
    return ve;
}

/* ---- element-iteratie: array-element op index (a wijst naar '[') ---- */
static int n656_arr_iter(const char* a, size_t alen, long idx, n656_jv* out) {
    if (!a || alen < 2 || a[0] != '[') return 0;
    const char* lim = a + alen;
    const char* p = a + 1;
    long cur = 0;
    for (;;) {
        p = ndb629_ws(p);
        if (p >= lim || *p == 0 || *p == ']') return 0;
        const char* vstart = p;
        const char* ve = n656_val_end(a, alen, p);
        if (cur == idx) {
            out->s = vstart; out->n = (size_t)(ve - vstart);
            n656_classify(out);
            return 1;
        }
        cur++;
        p = ve;
        p = ndb629_ws(p);
        if (*p == ',') { p++; continue; }
        return 0;
    }
}

/* ---- array-grootte ---- */
static long n656_arr_len(const char* a, size_t alen) {
    if (!a || alen < 2 || a[0] != '[') return -1;
    const char* lim = a + alen;
    const char* p = a + 1;
    long cur = 0;
    for (;;) {
        p = ndb629_ws(p);
        if (p >= lim || *p == 0 || *p == ']') return cur;
        const char* ve = n656_val_end(a, alen, p);
        cur++;
        p = ve;
        p = ndb629_ws(p);
        if (*p == ',') { p++; continue; }
        return cur;
    }
}

/* ---- object key-lookup ---- */
static int n656_obj_lookup(const char* j, size_t jlen, const char* k, size_t klen, n656_jv* out) {
    if (!j || jlen < 2 || j[0] != '{') return 0;
    const char* lim = j + jlen;
    const char* p = j + 1;
    for (;;) {
        p = ndb629_ws(p);
        if (p >= lim || *p != '"') return 0;
        const char* ks = p + 1;
        const char* ke = ks;
        while (ke < lim && *ke && *ke != '"') {
            if (*ke == '\\' && ke[1]) ke++;
            ke++;
        }
        size_t cklen = (size_t)(ke - ks);
        p = ke + 1;
        p = ndb629_ws(p);
        if (p >= lim || *p != ':') return 0;
        p++;
        p = ndb629_ws(p);
        const char* vstart = p;
        const char* ve = n656_val_end(j, jlen, p);
        if (cklen == klen && memcmp(ks, k, klen) == 0) {
            out->s = vstart; out->n = (size_t)(ve - vstart);
            n656_classify(out);
            return 1;
        }
        p = ve;
        p = ndb629_ws(p);
        if (*p == ',') { p++; continue; }
        return 0;
    }
}

/* ---- filter '(@ OP literal)' ---- */
typedef struct {
    int    has;
    int    op;      /* 0:'<' 1:'<=' 2:'>' 3:'>=' 4:'==' 5:'!=' */
    double num;
    int    is_num;
    char   str[64];
    size_t slen;
    int    is_str;
    int    is_null;
    int    is_bool;    /* r3: 'true'/'false' literal */
    int    bval;
    char   sub[48];    /* r3: '@.sub' subject-subpad */
    size_t sublen;
} n656_filt;

static void n656_filt_default(n656_filt* f) {
    f->has = 0; f->op = -1; f->num = 0; f->is_num = 0;
    f->str[0] = 0; f->slen = 0; f->is_str = 0; f->is_null = 0;
    f->is_bool = 0; f->bval = 0; f->sub[0] = 0; f->sublen = 0;
}

static double n656_jv_num(const n656_jv* v) {
    char tmp[64];
    size_t n = v->n < 63 ? v->n : 63;
    memcpy(tmp, v->s, n);
    tmp[n] = 0;
    return strtod(tmp, NULL);
}

static int n656_jv_streq_raw(const n656_jv* v, const char* lit, size_t ll) {
    /* vergelijk (mogelijk ge-quotede) string-slice met unquoted literal:
     * ruwe quoted-slice '"' + bytes + '"' — zonder escape-rewrites. */
    if (v->kind != 3 || v->n != ll + 2) return 0;
    if (v->s[0] != '"' || v->s[v->n - 1] != '"') return 0;
    return memcmp(v->s + 1, lit, ll) == 0;
}

static int n656_value_matches(const n656_filt* f, const n656_jv* v) {
    if (!f->has) return 1;
    /* r3: subject-subpad '@.sub' — daal eerst in het subveld */
    n656_jv sub;
    int used_sub = 0;
    if (f->sublen > 0) {
        if (v->kind != 5) return 0;
        if (!n656_obj_lookup(v->s, v->n, f->sub, f->sublen, &sub)) return 0;
        used_sub = 1;
    }
    const n656_jv* vv = used_sub ? &sub : v;
    if (f->is_null) return n656_is_null_jv(vv);
    if (f->is_bool) {
        if (vv->kind != 1) return 0;
        int b = (vv->n == 4 && memcmp(vv->s, "true", 4) == 0);
        int eq = (b == f->bval);
        return f->op == 5 ? !eq : eq;
    }
    if (f->is_num) {
        if (vv->kind != 2) return 0;
        double d = n656_jv_num(vv);
        switch (f->op) {
            case 0: return d <  f->num;
            case 1: return d <= f->num;
            case 2: return d >  f->num;
            case 3: return d >= f->num;
            case 4: return d == f->num;
            default: return d != f->num;
        }
    }
    if (f->is_str) {
        int eq = n656_jv_streq_raw(vv, f->str, f->slen);
        if (f->op == 4 || f->op == -1) return eq;
        return !eq;
    }
    return 1;
}

/* ---- jsonpath-model ---- */
typedef struct {
    int    strict;
    int    nseg;
    int    kind[16];   /* 0=.key 1=[idx] 2=[*] 3=[i to j] */
    const char* key[16];
    size_t klen[16];
    long   i1[16], i2[16];
    n656_filt filt;
} n656_path;

static int n656_parse_path(n656_path* pp, const char* p) {
    pp->nseg = 0; pp->strict = 0;
    n656_filt_default(&pp->filt);
    char* endp = NULL;
    if (!p) return 0;
    while (*p == ' ' || *p == '\t' || *p == '\n') p++;
    if (strncmp(p, "strict", 6) == 0 && (p[6] == ' ' || p[6] == '$')) {
        /* 'strict $' of 'strict$' */
        if (p[6] == ' ') { pp->strict = 1; p += 7; }
        else { pp->strict = 1; p += 6; }
    } else if (strncmp(p, "lax", 3) == 0 && (p[3] == ' ' || p[3] == '$')) {
        if (p[3] == ' ') p += 4; else p += 3;
    }
    if (*p != '$') return 0;
    p++;
    for (;;) {
        while (*p == ' ' || *p == '\t') p++;
        if (*p == 0 || *p == '?') break;
        /* internal-ref r2: predicaat zonder '?'-filter-prefix — '@@'/'@?' met
         * '$.a == 1' vorm. Breek de segment-scan op een vergelijking. */
        if ((*p == '=' && p[1] == '=') || (*p == '!' && p[1] == '=')
            || (*p == '<' && p[1] == '>') || (*p == '<' && p[1] == '=')
            || (*p == '>' && p[1] == '=')
            || *p == '<' || *p == '>') {
            break;
        }
        if (pp->nseg >= 16) return 0;
        if (*p == '.') {
            p++;
            const char* st = p;
            if (*p == '"') {
                p++;
                st = p;
                while (*p && *p != '"') { if (*p == '\\' && p[1]) p++; p++; }
                pp->key[pp->nseg] = st;
                pp->klen[pp->nseg] = (size_t)(p - st);
                if (*p) p++;
            } else {
                while (*p && *p != '.' && *p != '[' && *p != ' '
                       && *p != '?' && *p != '\t') p++;
                if (p == st) return 0;
                pp->key[pp->nseg] = st;
                pp->klen[pp->nseg] = (size_t)(p - st);
            }
            pp->kind[pp->nseg] = 0;
            pp->i1[pp->nseg] = 0; pp->i2[pp->nseg] = 0;
            pp->nseg++;
            continue;
        }
        if (*p == '[') {
            p++;
            while (*p == ' ') p++;
            if (*p == 'l' && p[1] == 'a' && p[2] == 's' && p[3] == 't') {
                p += 4;
                while (*p == ' ') p++;
                if (*p != ']') return 0;
                p++;
                pp->kind[pp->nseg] = 4; /* last */
                pp->key[pp->nseg] = NULL; pp->klen[pp->nseg] = 0;
                pp->i1[pp->nseg] = 0; pp->i2[pp->nseg] = 0;
                pp->nseg++;
                continue;
            }
            if (*p == '*') {
                p++;
                while (*p == ' ') p++;
                if (*p != ']') return 0;
                p++;
                pp->kind[pp->nseg] = 2;
                pp->key[pp->nseg] = NULL; pp->klen[pp->nseg] = 0;
                pp->i1[pp->nseg] = 0; pp->i2[pp->nseg] = 0;
                pp->nseg++;
                continue;
            }
            long i1 = strtol(p, &endp, 10);
            if (endp == p) {
                if (*p == '"') {
                    p++;
                    const char* st = p;
                    while (*p && *p != '"') { if (*p == '\\' && p[1]) p++; p++; }
                    pp->key[pp->nseg] = st;
                    pp->klen[pp->nseg] = (size_t)(p - st);
                    if (*p) p++;
                    while (*p == ' ') p++;
                    if (*p != ']') return 0;
                    p++;
                    pp->kind[pp->nseg] = 0;
                    pp->i1[pp->nseg] = 0; pp->i2[pp->nseg] = 0;
                    pp->nseg++;
                    continue;
                }
                return 0;
            }
            p = endp;
            while (*p == ' ') p++;
            if (p[0] == 't' && p[1] == 'o' && (p[2] == ' ' || p[2] == ']')) {
                p += 2;
                while (*p == ' ') p++;
                long i2 = strtol(p, &endp, 10);
                if (endp == p) return 0;
                p = endp;
                while (*p == ' ') p++;
                if (*p != ']') return 0;
                p++;
                pp->kind[pp->nseg] = 3;
                pp->key[pp->nseg] = NULL; pp->klen[pp->nseg] = 0;
                pp->i1[pp->nseg] = i1; pp->i2[pp->nseg] = i2;
                pp->nseg++;
                continue;
            }
            if (*p != ']') return 0;
            p++;
            pp->kind[pp->nseg] = 1;
            pp->key[pp->nseg] = NULL; pp->klen[pp->nseg] = 0;
            pp->i1[pp->nseg] = i1; pp->i2[pp->nseg] = 0;
            pp->nseg++;
            continue;
        }
        return 0; /* onverwacht teken in pad */
    }
    /* filter */
    if (*p == '?' || (*p == '=' && p[1] == '=') || (*p == '!' && p[1] == '=')
        || (*p == '<' && p[1] == '>') || *p == '<' || *p == '>') {
        pp->filt.has = 1;
        int bare = (*p != '?');
        if (!bare) p++;
        while (*p == ' ') p++;
        if (!bare && *p == '(') { p++; while (*p == ' ') p++; }
        /* subject: '@' (current) of niks (bare predicaat = last value).
         * r3: '@.subkey' — filter op subveld van current item. */
        if (*p == '@') {
            p++;
            while (*p == ' ') p++;
            if (*p == '.') {
                p++;
                const char* ss = p;
                while (*p && *p != ' ' && *p != '<' && *p != '>'
                       && *p != '=' && *p != '!' && *p != ')') p++;
                size_t sn = (size_t)(p - ss);
                if (sn == 0 || sn > 47) return 0;
                memcpy(pp->filt.sub, ss, sn);
                pp->filt.sub[sn] = 0;
                pp->filt.sublen = sn;
                while (*p == ' ') p++;
            }
        }
        int op = -1;
        if (p[0] == '=' && p[1] == '=') { op = 4; p += 2; }
        else if (p[0] == '!' && p[1] == '=') { op = 5; p += 2; }
        else if (p[0] == '<' && p[1] == '>') { op = 5; p += 2; }
        else if (p[0] == '<' && p[1] == '=') { op = 1; p += 2; }
        else if (p[0] == '>' && p[1] == '=') { op = 3; p += 2; }
        else if (p[0] == '<') { op = 0; p += 1; }
        else if (p[0] == '>') { op = 2; p += 1; }
        else return 0;
        pp->filt.op = op;
        while (*p == ' ') p++;
        if (strncmp(p, "null", 4) == 0 && (p[4] == 0 || p[4] == ' ' || p[4] == ')')) {
            pp->filt.is_null = 1;
            p += 4;
        } else if (strncmp(p, "true", 4) == 0 && (p[4] == 0 || p[4] == ' ' || p[4] == ')')) {
            pp->filt.is_bool = 1; pp->filt.bval = 1;
            p += 4;
        } else if (strncmp(p, "false", 5) == 0 && (p[5] == 0 || p[5] == ' ' || p[5] == ')')) {
            pp->filt.is_bool = 1; pp->filt.bval = 0;
            p += 5;
        } else if ((*p >= '0' && *p <= '9') || *p == '-') {
            pp->filt.is_num = 1;
            pp->filt.num = strtod(p, &endp);
            p = endp;
        } else if (*p == '"') {
            p++;
            const char* st = p;
            while (*p && *p != '"') { if (*p == '\\' && p[1]) p++; p++; }
            size_t n = (size_t)(p - st);
            if (n > 63) n = 63;
            memcpy(pp->filt.str, st, n);
            pp->filt.str[n] = 0;
            pp->filt.slen = n;
            pp->filt.is_str = 1;
            if (*p) p++;
        } else {
            return 0;
        }
        while (*p == ' ') p++;
        if (!bare && *p != ')') return 0;
        if (*p == ')') p++;
        while (*p == ' ') p++;
        if (*p != 0) return 0;
    } else if (*p != 0) {
        return 0;
    }
    return 1;
}

/* ---- sequentie-evaluatie: resultaat = lijst jv's (max 64) ---- */
typedef struct {
    n656_jv items[64];
    int     n;
} n656_seq;

/* één pad-toegang toepassen op een jv, emits naar out */
static int n656_apply_seg(n656_seq* out, const n656_jv* v, const n656_path* pp, int si, int strict) {
    int k = pp->kind[si];
    if (k == 0) {
        n656_jv r;
        if (!n656_obj_lookup(v->s, v->n, pp->key[si], pp->klen[si], &r)) {
            /* r3: strict key-miss -> -4 (fn-vorm: 22033 'JSON object does
             * not contain key'; @?-operator: silent NULL). */
            if (strict) return -4;
            return 1;
        }
        if (out->n < 64) out->items[out->n++] = r;
        return 1;
    }
    if (k == 4) {
        /* [last] — r3 */
        if (v->kind == 4) {
            long len = n656_arr_len(v->s, v->n);
            if (len > 0) {
                n656_jv r;
                if (n656_arr_iter(v->s, v->n, len - 1, &r)) {
                    if (out->n < 64) out->items[out->n++] = r;
                }
            }
            return 1;
        }
        if (strict) return -3; /* 22033 */
        /* lax: non-array auto-wrap -> waarde zelf */
        if (out->n < 64) out->items[out->n++] = *v;
        return 1;
    }
    if (k == 1) {
        if (v->kind == 4) {
            n656_jv r;
            if (n656_arr_iter(v->s, v->n, pp->i1[si], &r)) {
                if (out->n < 64) out->items[out->n++] = r;
            }
            return 1;
        }
        if (strict) return -3; /* 22033 */
        /* lax: PG auto-wrapt non-arrays naar [value] -> [0] raakt de
         * waarde zelf ('$.a[0]' -> t, orakel); hogere indexen skippen. */
        if (pp->i1[si] == 0) {
            if (out->n < 64) out->items[out->n++] = *v;
        }
        return 1;
    }
    if (k == 2) { /* [*] */
        if (v->kind == 4) {
            long len = n656_arr_len(v->s, v->n);
            for (long i = 0; i < len; i++) {
                n656_jv r;
                if (n656_arr_iter(v->s, v->n, i, &r)) {
                    if (out->n < 64) out->items[out->n++] = r;
                }
            }
            return 1;
        }
        if (strict) return -3;
        /* lax: object met [*] -> heel object (orakel: 1 rij, het object) */
        if (out->n < 64) out->items[out->n++] = *v;
        return 1;
    }
    if (k == 3) { /* [i to j] */
        if (v->kind == 4) {
            long len = n656_arr_len(v->s, v->n);
            long lo = pp->i1[si], hi = pp->i2[si];
            if (lo < 0) lo = 0;
            for (long i = lo; i <= hi && i < len; i++) {
                n656_jv r;
                if (n656_arr_iter(v->s, v->n, i, &r)) {
                    if (out->n < 64) out->items[out->n++] = r;
                }
            }
            return 1;
        }
        if (strict) return -3;
        return 1;
    }
    return 1;
}

/* volledige pad-evaluatie. retourneert 1=ok (seq gevuld), 0=lege seq,
 * -2 = pad-syntaxfout, -3 = strict array-op-non-array (22033). */
static int n656_eval(const char* j, size_t jlen, const char* path, n656_seq* seq) {
    n656_path pp;
    if (!n656_parse_path(&pp, path)) return -2;
    seq->n = 0;
    n656_jv root;
    root.s = j; root.n = jlen;
    n656_classify(&root);
    n656_seq cur;
    cur.n = 1; cur.items[0] = root;
    for (int si = 0; si < pp.nseg; si++) {
        n656_seq next;
        next.n = 0;
        for (int i = 0; i < cur.n; i++) {
            int rc = n656_apply_seg(&next, &cur.items[i], &pp, si, pp.strict);
            if (rc == -3) return -3;
            if (rc == -4) return -4;
        }
        cur = next;
        if (cur.n == 0) return 0;
    }
    /* filter toepassen op de eindsequentie */
    if (pp.filt.has) {
        n656_seq filt;
        filt.n = 0;
        for (int i = 0; i < cur.n; i++) {
            if (n656_value_matches(&pp.filt, &cur.items[i])) {
                if (filt.n < 64) filt.items[filt.n++] = cur.items[i];
            }
        }
        cur = filt;
    }
    *seq = cur;
    return 1;
}

/* jv -> malloc'd PG-jsonb-render. r4: object/array-waarden via
 * ndb629_jsonb_canon (PG-spatie-render '{"a": 1}'); scalaire slices
 * (getallen/strings/bool) blijven de ruwe slice (al PG-vorm). */
static char* n656_jv_render(const n656_jv* v) {
    if (v->kind == 4 || v->kind == 5) {
        char* z = (char*)malloc(v->n + 1);
        if (!z) return NULL;
        memcpy(z, v->s, v->n);
        z[v->n] = 0;
        char* c = ndb629_jsonb_canon(z);
        ndb7_free((int64_t)(intptr_t)z);
        return c;
    }
    char* out = (char*)malloc(v->n + 1);
    if (!out) return NULL;
    memcpy(out, v->s, v->n);
    out[v->n] = 0;
    return out;
}

/* publieke ABI (executor-externs):
 *   n656_path_exists(jptr, pptr)         -> 1 hit / 0 miss / -2 syntax / -3 strict-arr
 *   n656_path_match(jptr, pptr)          -> idem, filter/predicaat moet
 *                                           precies 1 booleans resultaat
 *   n656_path_first(jptr, pptr)          -> malloc'd render eerste hit, 0 = geen
 *   n656_path_query_array(jptr, pptr)    -> malloc'd '[a, b, ...]' render
 *   n656_path_query_n(jptr, pptr)        -> aantal resultaten (voor SRF)
 *   n656_path_query_at(jptr, pptr, idx)  -> malloc'd render hit idx, 0 = buiten
 *   n656_keys_any(jptr, klist)           -> ?| : één key aanwezig (klist =
 *                                           '{a,b}'-tekst of '[a,b]'-lijst-
 *                                           render van AST_EXPR_ARRAY)
 *   n656_keys_all(jptr, klist)           -> ?& : alle keys aanwezig
 */
/* r3: fn-vorm jsonb_path_exists — strict key-miss = -4 (executor zet
 * 22033 'JSON object does not contain key'). */
int64_t n656_path_exists_fn(int64_t jptr, int64_t pptr) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return 0;
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    if (rc == -4) return -4;
    return seq.n > 0 ? 1 : 0;
}

/* r4: operator-vorm @? — strict key-miss (-4) DOORGEVEN: de executor
 * zet silent NULL (orakel 18.1: '{"a":1}' @? 'strict $.b' -> NULL).
 * Oude r3-route mapte -4 hier op 0 = False = stil-verkeerd (live-recert
 * M3). -3 blijft hier doorgaan; executor mapped beide op NULL. */
int64_t n656_path_exists(int64_t jptr, int64_t pptr) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return 0; /* NULL-operand: executor vangt met g_eval_null */
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    if (rc == -4) return -4;
    return seq.n > 0 ? 1 : 0;
}

/* r3: fn-vorm jsonb_path_match — strict key-miss = -4 (22033). */
int64_t n656_path_match_fn(int64_t jptr, int64_t pptr) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return 0;
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    if (rc == -4) return -4;
    return seq.n > 0 ? 1 : 0;
}

int64_t n656_path_match(int64_t jptr, int64_t pptr) {
    /* @@ : predicaatpad — filter MOET aanwezig zijn (andere 42601-klasse
     * laten we door de executor afhandelen); hit = >=1 overlevend item. */
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return 0;
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    if (rc == -4) return -4; /* r4: idem — executor zet silent NULL */
    return seq.n > 0 ? 1 : 0;
}

int64_t n656_path_first(int64_t jptr, int64_t pptr) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return 0;
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    if (seq.n == 0) return 0;
    return (int64_t)(intptr_t)n656_jv_render(&seq.items[0]);
}

int64_t n656_path_query_n(int64_t jptr, int64_t pptr) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return -2;
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    return seq.n;
}

int64_t n656_path_query_at(int64_t jptr, int64_t pptr, int64_t idx) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return 0;
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    if (idx < 0 || idx >= seq.n) return 0;
    return (int64_t)(intptr_t)n656_jv_render(&seq.items[idx]);
}

int64_t n656_path_query_array(int64_t jptr, int64_t pptr) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    if (!j || !p) return 0;
    n656_seq seq;
    int rc = n656_eval(j, strlen(j), p, &seq);
    if (rc == -2) return -2;
    if (rc == -3) return -3;
    ndb629_buf b;
    ndb629_buf_init(&b);
    ndb629_buf_putc(&b, '[');
    for (int i = 0; i < seq.n; i++) {
        if (i > 0) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
        ndb629_buf_puts(&b, seq.items[i].s, seq.items[i].n);
    }
    ndb629_buf_putc(&b, ']');
    return ndb629_buf_take(&b);
}

/* ?| / ?& : key-lijst rechts is PG-array-tekst '{a,b}' of de
 * ARRAY[a,b]-render (elementen via ndb629_render_array -> '{a,b}').
 * Orakel-semantiek: op OBJECT matchen top-level keys; op ARRAY matchen
 * alléén top-level STRING-elementen ('[1,2]' ?| array['1'] -> f). */
static int n656_key_hit(const char* j, size_t jlen, const char* k, size_t klen) {
    if (!j || jlen == 0) return 0;
    if (j[0] == '{') {
        n656_jv dummy;
        return n656_obj_lookup(j, jlen, k, klen, &dummy);
    }
    if (j[0] == '[') {
        long len = n656_arr_len(j, jlen);
        for (long i = 0; i < len; i++) {
            n656_jv el;
            if (!n656_arr_iter(j, jlen, i, &el)) break;
            if (el.kind == 3 && el.n == klen + 2
                && el.s[0] == '"' && el.s[el.n - 1] == '"'
                && memcmp(el.s + 1, k, klen) == 0) return 1;
        }
    }
    return 0;
}

static int n656_keys_op(int64_t jptr, int64_t klist, int all) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* kl = (const char*)(intptr_t)klist;
    if (!j || !kl) return 0;
    ndb629_path kp;
    if (!ndb629_path_parse(&kp, kl)) return 0;
    if (kp.n == 0) return 0;
    int found_any = 0;
    int found_all = 1;
    for (int i = 0; i < kp.n; i++) {
        int hit = n656_key_hit(j, strlen(j), kp.items[i], kp.lens[i]);
        if (hit) found_any = 1;
        else found_all = 0;
    }
    return all ? found_all : found_any;
}

int64_t n656_keys_any(int64_t jptr, int64_t klist) {
    return n656_keys_op(jptr, klist, 0);
}

int64_t n656_keys_all(int64_t jptr, int64_t klist) {
    return n656_keys_op(jptr, klist, 1);
}

/* einde internal-ref C-helpers */

/* === internal-ref: net/utils-functiefamilie === */

/* forward: definitie staat verderop (static) */
static int ndb669_parse_v4(const char* s, int64_t n, uint32_t* out_ip, int* out_plen);

int ndb872_to_hex_bits = 2;  /* default 64-bit; NC zet 1 bij int-arg */
int64_t ndb872_set_hex_bits(int64_t b) { ndb872_to_hex_bits = (b == 1) ? 1 : 2; return 0; }

/* to_hex: int64 -> lowercase hex (PG: negative = 16 hex f'-prefix vormen,
 * twee's complement op 64 bits — orakel PG18.1: to_hex(-1) = 'ffffffffffffffff') */
int64_t ndb872_to_hex(int64_t v) {
    char buf[32];
    int64_t n;
    /* internal-ref r5: int-arg rendert 32-bit (orakel: to_hex(-1) = 'ffffffff');
     * bigint-arg 64-bit. v_bits: 1 = 32-bit, 2 = 64-bit. */
    extern int ndb872_to_hex_bits;
    int bits = ndb872_to_hex_bits;
    unsigned long long uv = (bits == 1)
        ? (unsigned long long)(uint32_t)(int32_t)v
        : (unsigned long long)v;
    n = snprintf(buf, sizeof buf, "%llx", uv);
    if (n < 0) n = 0;
    char* out = (char*)malloc((size_t)n + 1);
    memcpy(out, buf, (size_t)n);
    out[n] = 0;
    return (int64_t)(intptr_t)out;
}

/* pg_size_pretty: 1024-base (PG-vormen: bytes, kB, MB, GB, TB; decimalen
 * alleen >= 10 eenheids-waarden: '10 bytes'..; orakel 1024->'1024 bytes',
 * 16384->'16 kB', 1048576->'1024 kB', 1073741824->'1024 MB'). */
int64_t ndb872_size_pretty(int64_t v) {
    char buf[64];
    const char* unit = "bytes";
    double val = (double)v;
    /* PG kiest de eenheid pas bij 10x de eenheidsgrootte (orakel
     * PG18.1: 1048576 -> '1024 kB'; 16384 -> '16 kB'). */
    if (v >= 10995116277760LL) { unit = "TB"; val = (double)v / 1099511627776.0; }
    else if (v >= 10737418240LL) { unit = "GB"; val = (double)v / 1073741824.0; }
    else if (v >= 10485760LL) { unit = "MB"; val = (double)v / 1048576.0; }
    else if (v >= 10240LL) { unit = "kB"; val = (double)v / 1024.0; }
    if (v < 10240LL) {
        snprintf(buf, sizeof buf, "%lld bytes", (long long)v);
    } else {
        /* PG rendert whole numbers zonder decimalen (16 kB), fractioneel
         * met %g-achtige afronding — hele eenheden zijn de sweep-vormen */
        long long whole = (long long)(val + 0.5);
        if (val == (double)whole) {
            snprintf(buf, sizeof buf, "%lld %s", whole, unit);
        } else {
            snprintf(buf, sizeof buf, "%g %s", val, unit);
        }
    }
    size_t n = strlen(buf);
    char* out = (char*)malloc(n + 1);
    memcpy(out, buf, n + 1);
    return (int64_t)(intptr_t)out;
}

/* starts_with: case-sensitive prefix (PG). NULL-pointers -> 0. */
int64_t ndb872_starts_with(int64_t sp, int64_t pp) {
    const char* s = (const char*)(intptr_t)sp;
    const char* p = (const char*)(intptr_t)pp;
    if (!s || !p) return 0;
    size_t pl = strlen(p);
    if (strncmp(s, p, pl) == 0) return 1;
    return 0;
}

/* net-familie: op 1=family 2=abbrev 3=masklen 4=netmask 5=set_masklen.
 * Werkt op canonieke inet/cidr-tekst (na ndb740-render). */
int64_t ndb872_net_fn(int64_t op, int64_t sptr, int64_t slen, int64_t m) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s) return 0;
    /* parse via de bestaande v4-parser; IPv6 (bevat ':') heeft family 6 */
    int has_colon = 0;
    for (int64_t i = 0; i < slen; i++) if (s[i] == ':') { has_colon = 1; break; }
    uint32_t ip = 0; int plen = 32;
    if (!has_colon && ndb669_parse_v4(s, slen, &ip, &plen) != 0) return -1;
    char buf[40];
    unsigned char b[4] = { (unsigned char)(ip >> 24), (unsigned char)(ip >> 16),
                           (unsigned char)(ip >> 8), (unsigned char)ip };
    switch (op) {
    case 1:  /* family */
        return has_colon ? 6 : 4;
    case 2: { /* abbrev(inet): /32 ONDERDRUKT (orakel PG18.1) */
        snprintf(buf, sizeof buf, "%u.%u.%u.%u", b[0], b[1], b[2], b[3]);
        if (plen != 32) {
            size_t L = strlen(buf);
            snprintf(buf + L, sizeof buf - L, "/%d", plen);
        }
        break;
    }
    case 6: { /* abbrev(cidr): ceil(plen/8) octetten (orakel: 10.1.2/24) */
        int oct = (plen + 7) / 8;
        if (oct <= 0) oct = 0;
        if (oct == 0) { snprintf(buf, sizeof buf, "/%d", plen); }
        else if (oct == 1) { snprintf(buf, sizeof buf, "%u/%d", b[0], plen); }
        else if (oct == 2) { snprintf(buf, sizeof buf, "%u.%u/%d", b[0], b[1], plen); }
        else if (oct == 3) { snprintf(buf, sizeof buf, "%u.%u.%u/%d", b[0], b[1], b[2], plen); }
        else { snprintf(buf, sizeof buf, "%u.%u.%u.%u/%d", b[0], b[1], b[2], b[3], plen); }
        break;
    }
    case 3:  /* masklen */
        return plen;
    case 4: { /* netmask: prefix -> dotted mask (PG: inet/cidr masklen=0 -> 0.0.0.0) */
        uint32_t mask = plen == 0 ? 0u : (uint32_t)(0xFFFFFFFFu << (32 - plen));
        unsigned char mb[4] = { (unsigned char)(mask >> 24), (unsigned char)(mask >> 16),
                                (unsigned char)(mask >> 8), (unsigned char)mask };
        snprintf(buf, sizeof buf, "%u.%u.%u.%u", mb[0], mb[1], mb[2], mb[3]);
        break;
    }
    case 5: { /* set_masklen(inet, m): host-bits BLIJVEN (inet-semantiek) */
        if (m < 0 || m > 32) return -1;
        snprintf(buf, sizeof buf, "%u.%u.%u.%u/%lld", b[0], b[1], b[2], b[3], (long long)m);
        break;
    }
    default:
        return -1;
    }
    size_t n = strlen(buf);
    char* out = (char*)malloc(n + 1);
    memcpy(out, buf, n + 1);
    return (int64_t)(intptr_t)out;
}

int64_t ndb629_json_op(int64_t op, int64_t l, int64_t r, int64_t rty) {
    const char* jl = (const char*)(intptr_t)l;
    const char* jr = (const char*)(intptr_t)r;
    if (!jl) return 0; /* NULL-propagatie is executor-kant geregeld, maar
                          pointer-0 blijft veiligheids-net */

    /* -> en ->> met int rechts: array-index */
    if ((op == 42 || op == 43) && rty == 1) {
        char pbuf[24];
        snprintf(pbuf, sizeof(pbuf), "{%lld}", (long long)r);
        int64_t got = ndb629_path_extract(l, pbuf);
        if (got == 0) return 0;
        if (op == 42) return got; /* json-waarde (genormaliseerd al) */
        /* ->> : scalar-render (quotes strippen bij string) */
        const char* v = (const char*)(intptr_t)got;
        size_t vl = strlen(v);
        /* internal-ref D3: JSON-null lid -> SQL NULL (orakel: '[null]'::jsonb
         * ->> 0 = NULL, '{"a":null}'::jsonb ->> 'a' = NULL). Voorheen
         * viel "null" (4 chars) door naar de tekst-render. */
        if (vl == 4 && memcmp(v, "null", 4) == 0) {
            ndb7_free((int64_t)(intptr_t)(void*)v);
            return 0;
        }
        if (vl >= 2 && v[0] == '"' && v[vl-1] == '"') {
            char* out = (char*)malloc(vl - 1);
            memcpy(out, v + 1, vl - 2);
            out[vl-2] = 0;
            ndb7_free((int64_t)(intptr_t)(void*)v);
            return (int64_t)(intptr_t)out;
        }
        return got; /* getal/bool/object: tekst-zelfde vorm */
    }

    /* -> 'key' : object-key of array-index als tekst-int */
    if (op == 42 && rty == 0 && jr) {
        /* int-tekst? -> index */
        int isnum = 1;
        size_t jrl = strlen(jr);
        for (size_t i = 0; i < jrl; i++) {
            if (jr[i] < '0' || jr[i] > '9') { isnum = 0; break; }
        }
        if (isnum && jrl > 0) {
            return ndb629_json_op(42, l, r, 1);
        }
        char* pbuf = (char*)malloc(jrl + 3);
        pbuf[0] = '{';
        memcpy(pbuf + 1, jr, jrl);
        pbuf[jrl + 1] = '}';
        pbuf[jrl + 2] = 0;
        int64_t got = ndb629_path_extract(l, pbuf);
        ndb7_free((int64_t)(intptr_t)pbuf);
        return got;
    }

    /* internal-ref-fix: ->> 'key' (en ->> op pad-tekst) — string-key tak.
     * Voorheen alleen -> (42) met string-key; ->> (43) viel door alle
     * branches heen naar return -1 (42883 "operator does not exist:
     * json <> text"). PG: ->> =zelfde resolutie als ->, maar text-render
     * (quotes gestript bij string-scalar). */
    if (op == 43 && rty == 0 && jr) {
        int isnum = 1;
        size_t jrl = strlen(jr);
        for (size_t i = 0; i < jrl; i++) {
            if (jr[i] < '0' || jr[i] > '9') { isnum = 0; break; }
        }
        if (isnum && jrl > 0) {
            return ndb629_json_op(43, l, r, 1);
        }
        char* pbuf = (char*)malloc(jrl + 3);
        pbuf[0] = '{';
        memcpy(pbuf + 1, jr, jrl);
        pbuf[jrl + 1] = '}';
        pbuf[jrl + 2] = 0;
        int64_t got = ndb629_path_extract(l, pbuf);
        ndb7_free((int64_t)(intptr_t)pbuf);
        if (got == 0) return 0;
        const char* v = (const char*)(intptr_t)got;
        size_t vl = strlen(v);
        /* internal-ref D3: JSON-null -> SQL NULL (zelfde als het int-index-pad) */
        if (vl == 4 && memcmp(v, "null", 4) == 0) {
            ndb7_free((int64_t)(intptr_t)(void*)v);
            return 0;
        }
        if (vl >= 2 && v[0] == '"' && v[vl-1] == '"') {
            char* out = (char*)malloc(vl - 1);
            memcpy(out, v + 1, vl - 2);
            out[vl-2] = 0;
            ndb7_free((int64_t)(intptr_t)(void*)v);
            return (int64_t)(intptr_t)out;
        }
        return got;
    }

    /* #> / #>> : pad rechts (rty==2 '{a,b}'-tekst of 0-string */
    if ((op == 44 || op == 45) && rty != 1) {
        const char* path = (rty == 2 || jr) ? jr : NULL;
        if (!path) return 0;
        int64_t got = ndb629_path_extract(l, path);
        if (got == 0) return 0;
        if (op == 44) return got;
        const char* v = (const char*)(intptr_t)got;
        size_t vl = strlen(v);
        /* internal-ref D3: JSON-null -> SQL NULL (zelfde als ->>-pad) */
        if (vl == 4 && memcmp(v, "null", 4) == 0) {
            ndb7_free((int64_t)(intptr_t)(void*)v);
            return 0;
        }
        if (vl >= 2 && v[0] == '"' && v[vl-1] == '"') {
            char* out = (char*)malloc(vl - 1);
            memcpy(out, v + 1, vl - 2);
            out[vl-2] = 0;
            ndb7_free((int64_t)(intptr_t)(void*)v);
            return (int64_t)(intptr_t)out;
        }
        return got;
    }

    /* @> contains: PG jsonb-containment — recursief, NIET strstr.
     * (internal-ref residu: strstr gaf false-positives op substrings en
     * false-negatives op 1 vs 1.0; orakel-matrix P9-P12/Q1/Q5.) */
    if (op == 46) {
        if (!jr) return -1; /* NULL-rechts: executor ving al; defensief */
        return ndb629_contains(jl, jr) ? 1 : 0;
    }

    /* internal-ref D2: jsonb <@ (contained) — exacte spiegel van @>: lhs is
     * contained in rhs. Orakel :54330: '[2]'::jsonb <@ '[1,2,3]'=true,
     * '2'::jsonb <@ '[1,2,3]'=true, '{"a":1}' <@ '{"a":1,"b":2}'=true,
     * '2' <@ '2'=true. (was: 992-tekst-restklasse gaf stil 42883.) */
    if (op == 53) {
        if (!jr) return -1; /* NULL-rechts: executor ving al; defensief */
        return ndb629_contains(jr, jl) ? 1 : 0;
    }

    /* ? key-exists: pad-zoek op top-level keys van het object */
    if (op == 47) {
        if (!jr) return 0;
        /* object-scan op top-level */
        const char* k = jl;
        k = ndb629_ws(k);
        if (*k == '{') {
            k++;
            for (;;) {
                k = ndb629_ws(k);
                if (*k != '"') break;
                const char* ks = k + 1;
                const char* ke = ks;
                while (*ke && *ke != '"') {
                    if (*ke == '\\' && ke[1]) ke++;
                    ke++;
                }
                size_t klen = (size_t)(ke - ks);
                size_t jrl = strlen(jr);
                if (klen == jrl && memcmp(ks, jr, klen) == 0) return 1;
                k = ke + 1;
                k = ndb629_ws(k);
                if (*k != ':') break;
                k++;
                /* waarde skippen (balance-lite) */
                k = ndb629_ws(k);
                if (*k == '"') {
                    k++;
                    while (*k && *k != '"') {
                        if (*k == '\\' && k[1]) k++;
                        k++;
                    }
                    if (*k) k++;
                } else {
                    int bd = 0;
                    while (*k) {
                        if (*k == '{' || *k == '[') bd++;
                        else if (*k == '}' || *k == ']') { if (bd == 0) break; bd--; }
                        else if (*k == ',' && bd == 0) break;
                        k++;
                    }
                }
                k = ndb629_ws(k);
                if (*k == ',') { k++; continue; }
                break;
            }
    } else if (*k == '[') {
        /* array ? tekst (internal-ref): PG-orakel 2sep — ? matcht ALLEEN
         * top-level STRING-elementen met exacte equality; géén substring
         * ('["xab"]' ? 'ab' = False), géén object-keys ('[{"a":1}]' ? 'a'
         * = False), géén numbers/bools/null ('[1]' ? '1' = False). */
        size_t jrl = strlen(jr);
        const char* q = k + 1;
        for (;;) {
            q = ndb629_ws(q);
            if (*q == ']' || *q == 0) break;
            if (*q == '"') {
                const char* vs = q + 1;
                const char* ve = vs;
                while (*ve && *ve != '"') {
                    if (*ve == '\\' && ve[1]) ve++;
                    ve++;
                }
                if (ndb629_json_streq(vs, (size_t)(ve - vs), jr, jrl)) return 1;
                if (*ve) ve++;
                q = ve;
            } else {
                /* non-string element overslaan — quote-aware walker
                 * (strings in geneste containers kunnen , ] } bevatten) */
                int bd = 0;
                for (;;) {
                    char c = *q;
                    if (!c) break;
                    if (c == '"') {
                        q++;
                        while (*q && *q != '"') { if (*q == '\\' && q[1]) q++; q++; }
                        if (*q) q++;
                        continue;
                    }
                    if (c == '{' || c == '[') bd++;
                    else if (c == '}' || c == ']') { if (bd == 0) break; bd--; if (bd == 0) { q++; break; } }
                    else if (c == ',' && bd == 0) break;
                    q++;
                }
            }
            q = ndb629_ws(q);
            if (*q == ',') { q++; continue; }
            break;
        }
        return 0;
    } else if (*k == '"') {
        /* scalar-string lhs (internal-ref, orakel 2sep): '"ab"' ? 'ab' = True,
         * '"xab"' ? 'ab' = False — equality, geen strstr. */
        const char* vs = k + 1;
        const char* ve = vs;
        while (*ve && *ve != '"') {
            if (*ve == '\\' && ve[1]) ve++;
            ve++;
        }
        return ndb629_json_streq(vs, (size_t)(ve - vs), jr, strlen(jr));
    }
    /* geen enkele tak (getal/bool/null-lhs, of object-scan zonder hit):
     * internal-ref-les — zonder deze return valt de functie door (UB/garbage). */
        return 0;
    }

    /* || jsonb-merge: strip buitenste braces/brackets van rechts en
     * voeg samen — alleen object||object in de matrix.
     * internal-ref-fix: tail was rl-1 (laatste teken jr[rl-1] bleef staan)
     * -> '...{"b": 2}}' dubbele sluit — ongeldige JSON. Nu rl-2.
     * internal-ref residu: beide operanden zijn executor-kant al GENORMALISEERD
     * (cast of unknown-coercion) — merge op genormaliseerde tekst;
     * empty-object {} rechts: resultaat = links (PG). */
    if (op == 24) {
        if (!jr) return 0;
        size_t ll = strlen(jl), rl = strlen(jr);
        if (ll < 2 || rl < 2) return -1;
        if (jl[0] != jr[0]) return -1; /* object+array mix -> 42883 */
        if (rl == 2) {
            /* rhs = leeg object/array: kopie van links (merge no-op) */
            char* out = (char*)malloc(ll + 1);
            memcpy(out, jl, ll + 1);
            return (int64_t)(intptr_t)out;
        }
        ndb629_buf b;
        ndb629_buf_init(&b);
        ndb629_buf_puts(&b, jl, ll - 1);        /* links zonder sluit-teken */
        if (ll > 2) {
            ndb629_buf_putc(&b, ',');
            ndb629_buf_putc(&b, ' ');
        }
        ndb629_buf_puts(&b, jr + 1, rl - 2);    /* rechts zonder open- ÉN sluit-teken */
        ndb629_buf_putc(&b, jl[0] == '{' ? '}' : ']');
        return ndb629_buf_take(&b);
    }

    /* - jsonb delete-key / array-index-delete (internal-ref)
     * rty==1: rechts is een INT-slot (raw value, NOOIT strlen — de
     * internal-ref-SEGV-klasse). rty==0: text (key-delete op objecten,
     * value-match-delete op arrays; orakel M11/Y10/W3). */
    if (op == 21) {
        const char* jl0 = ndb629_ws(jl);
        /* internal-ref M12: jsonb - text[] (multi-key delete). Rechts is de
         * PG-array-render '{a,b}' (ARRAY-node gerenderd door de executor
         * vóór de call). Semantiek PG18: alle top-level keys die in de
         * array voorkomen worden verwijderd; jsonb links moet object
         * zijn (anders 42883-klasse; int-index-delete bestaat alleen
         * met rty==1). Hergebruik de object key-delete-walker per key.
         */
        if (rty == 2 && *jl0 == '{' && jr && *jr == '{') {
            int64_t n640;
            if (!ndb640_cont_count(jr, &n640)) return -1;
            const char* work = ndb629_strdup(jl);
            int changed640 = 0;
            for (int64_t i640 = 0; i640 < n640; i640++) {
                const char* ks640; size_t kl640;
                if (!ndb640_cont_elem_at(jr, i640, &ks640, &kl640)) break;
                const char* cs640 = ndb629_ws(ks640);
                size_t cl640 = kl640 - (size_t)(cs640 - ks640);
                if (cl640 >= 2 && cs640[0] == '"' && cs640[cl640-1] == '"') {
                    cs640++; cl640 -= 2;
                }
                if (cl640 == 0) continue;
                /* internal-ref fix3: cs640 is een slice IN jr (pointer+length),
                 * geen C-string. De recursieve rty=0-delete leest tot de NUL
                 * van de hele jr-buffer -> key "a}" i.p.v. "a" (internal-ref-les:
                 * pointer+len NOOIT als NUL-terminated behandelen). Kopieer
                 * het element naar een eigen buffer met terminator. */
                char kbuf640[256];
                char* kp640 = kbuf640;
                if (cl640 >= sizeof(kbuf640)) {
                    kp640 = (char*)malloc(cl640 + 1);
                    if (!kp640) { ndb7_free((int64_t)(intptr_t)(void*)work); return -1; }
                }
                memcpy(kp640, cs640, cl640);
                kp640[cl640] = 0;
                int64_t one = ndb629_json_op(21, (int64_t)(intptr_t)work,
                                             (int64_t)(intptr_t)kp640, 0);
                if (kp640 != kbuf640) ndb7_free((int64_t)(intptr_t)kp640);
                if (one == -1 || one == -2) { ndb7_free((int64_t)(intptr_t)(void*)work); return one; }
                ndb7_free((int64_t)(intptr_t)(void*)work);
                work = (const char*)(intptr_t)one;
                changed640 = 1;
            }
            (void)changed640;
            return (int64_t)(intptr_t)work;
        }
        if (rty == 1) {
            /* --- array-index-delete (orakel M1-M7/N4/E1) --- */
            if (*jl0 == '{') return -2; /* 22023 cannot delete from object using integer index (M9/N6) */
            if (*jl0 != '[') return -2; /* 22023 cannot delete from scalar (M8/N5) */
            int64_t n637;
            if (!ndb629_array_count(jl0, &n637)) return -2;
            int64_t idx637 = r;
            if (idx637 < 0) idx637 += n637; /* negatief = vanaf einde (M5/M6) */
            if (idx637 < 0 || idx637 >= n637) return (int64_t)(intptr_t)ndb629_strdup(jl); /* oob: ongewijzigd (M4/M7/N4) */
            ndb629_buf b637;
            ndb629_buf_init(&b637);
            ndb629_buf_putc(&b637, '[');
            int first637 = 1;
            for (int64_t i637 = 0; i637 < n637; i637++) {
                if (i637 == idx637) continue;
                const char* es637; size_t el637;
                if (!ndb629_array_elem_at(jl0, i637, &es637, &el637)) {
                    ndb7_free((int64_t)(intptr_t)b637.p);
                    return (int64_t)(intptr_t)ndb629_strdup(jl);
                }
                if (!first637) { ndb629_buf_putc(&b637, ','); ndb629_buf_putc(&b637, ' '); }
                ndb629_buf_puts(&b637, es637, el637);
                first637 = 0;
            }
            ndb629_buf_putc(&b637, ']');
            return ndb629_buf_take(&b637);
        }
        if (!jr) return 0;
        size_t jrl637 = strlen(jr);
        if (*jl0 == '[') {
            /* --- array - text: value-match-delete (orakel M11/Y10/W3) ---
             * Vergelijk tegen de JSON-waardevorm van elk element: strings
             * zonder quotes, scalars letterlijk. '1' matcht geen getal-1
             * (Y10); geen match -> ongewijzigd (M12). */
            int64_t n637t;
            if (!ndb629_array_count(jl0, &n637t)) return -2;
            ndb629_buf b637t;
            ndb629_buf_init(&b637t);
            ndb629_buf_putc(&b637t, '[');
            int first637t = 1;
            int removed637 = 0;
            for (int64_t i637t = 0; i637t < n637t; i637t++) {
                const char* es637t; size_t el637t;
                if (!ndb629_array_elem_at(jl0, i637t, &es637t, &el637t)) break;
                const char* cs637 = ndb629_ws(es637t);
                int match637 = 0;
                if (cs637[0] == '"') {
                    size_t cl637 = el637t - (size_t)(cs637 - es637t);
                    if (cl637 >= 2) {
                        match637 = (cl637 - 2 == jrl637 && memcmp(cs637 + 1, jr, jrl637) == 0);
                    }
                } else {
                    /* internal-ref Y10: text '1' matcht GEEN numerieke waarde 1;
                     * alleen exacte textuele match op niet-strings is géén
                     * match tenzij het om getal-vs-getal-tekst gaat (PG:
                     * vergelijkt JSON-waarde-gelijkheid; '1' != 1). */
                    int jr_is_texty = 0;
                    for (size_t q637 = 0; q637 < jrl637; q637++) {
                        if (jr[q637] < '0' || jr[q637] > '9') { jr_is_texty = 1; break; }
                    }
                    int el_is_num = 1;
                    for (size_t q637 = 0; q637 < el637t; q637++) {
                        if (es637t[q637] < '0' || es637t[q637] > '9') {
                            if (es637t[q637] == '-' && q637 == 0) continue;
                            el_is_num = 0; break;
                        }
                    }
                    if (el_is_num && !jr_is_texty) {
                        /* getal-tekst vs getal-waarde: numeriek vergelijken
                         * (PG 18: '[1,2]' - '1' laat [1,2] ongewijzigd —
                         * maar de orakelmeting zegt ['1'-text matcht getal
                         * 1 NIET]. Onderstaande strict-tekst vergelijkt
                         * en mismatch dus correct. */
                        match637 = 0;
                    } else if (!el_is_num && jr_is_texty) {
                        match637 = (el637t == jrl637 && memcmp(es637t, jr, jrl637) == 0);
                    } else {
                        match637 = 0;
                    }
                }
                if (match637) { removed637++; continue; }
                if (!first637t) { ndb629_buf_putc(&b637t, ','); ndb629_buf_putc(&b637t, ' '); }
                ndb629_buf_puts(&b637t, es637t, el637t);
                first637t = 0;
            }
            if (!removed637) { ndb7_free((int64_t)(intptr_t)b637t.p); return (int64_t)(intptr_t)ndb629_strdup(jl); }
            ndb629_buf_putc(&b637t, ']');
            return ndb629_buf_take(&b637t);
        }
        if (*jl0 != '{') {
            /* scalar - text: PG 22023 cannot delete from scalar (Y8/Y9) */
            return -2;
        }
        /* --- object: key-delete (rty==0, bestaande internal-ref-logica) ---
         * internal-ref N3: numerieke TEXT rechts ('1') is een key-delete met
         * key "1" — niet gevonden -> unchanged (orakel N3). De 22023-val
         * geldt alléén voor echte int-slots (rty==1, hierboven). */
        {
        size_t jrl = jrl637;
        /* key verwijderen: scan top-level paren */
        const char* k = jl0;
        ndb629_buf b;
        ndb629_buf_init(&b);
        ndb629_buf_putc(&b, '{');
        int first = 1;
        const char* p = k + 1;
        for (;;) {
            p = ndb629_ws(p);
            if (*p == '}') break;
            if (*p != '\"') return -1;
            const char* ks = p + 1;
            const char* ke = ks;
            while (*ke && *ke != '\"') {
                if (*ke == '\\' && ke[1]) ke++;
                ke++;
            }
            size_t klen = (size_t)(ke - ks);
            int match = (klen == jrl && memcmp(ks, jr, klen) == 0);
            p = ke + 1;
            p = ndb629_ws(p);
            if (*p != ':') return -1;
            p++;
            p = ndb629_ws(p);
            const char* vs = p;
            const char* ve = p;
            if (*p == '\"') {
                ve = p + 1;
                while (*ve && *ve != '\"') {
                    if (*ve == '\\' && ve[1]) ve++;
                    ve++;
                }
                if (*ve) ve++;
            } else if (*p == '{' || *p == '[') {
                int bd = 0;
                const char* w = p;
                while (*w) {
                    if (*w == '\"') {
                        w++;
                        while (*w && *w != '\"') {
                            if (*w == '\\' && w[1]) w++;
                            w++;
                        }
                        if (!*w) break;
                    } else if (*w == '{' || *w == '[') bd++;
                    else if (*w == '}' || *w == ']') {
                        bd--;
                        if (bd == 0) { w++; break; }
                    } else if (bd == 0 && *w == ',') break;
                    w++;
                }
                ve = w;
            } else {
                ve = p;
                while (*ve && *ve != ',' && *ve != '}') ve++;
            }
            if (!match) {
                if (!first) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
                ndb629_buf_putc(&b, '\"');
                ndb629_buf_puts(&b, ks, klen);
                ndb629_buf_putc(&b, '\"');
                ndb629_buf_putc(&b, ':');
                ndb629_buf_putc(&b, ' ');
                ndb629_buf_puts(&b, vs, (size_t)(ve - vs));
                first = 0;
            }
            p = ve;
            p = ndb629_ws(p);
            if (*p == ',') { p++; continue; }
            break;
        }
        ndb629_buf_putc(&b, '}');
        return ndb629_buf_take(&b);
        }
    }
    /* #- path-delete (internal-ref, op==48): pad rechts (rty==2/0). */
    if (op == 48) {
        const char* path = (rty == 2 || (jr && *jr == '{')) ? jr : NULL;
        if (!jr || !path) return 0;
        ndb629_path pp;
        if (!ndb629_path_parse(&pp, path)) return 0;
        if (pp.n == 0) return (int64_t)(intptr_t)ndb629_strdup(jl); /* leeg pad: no-op (Z5) */
        int64_t res = ndb637_path_delete(jl, &pp);
        if (res == -1) return -1;
        if (res == -3) return -4; /* 22P02 path element is not an integer */
        return res;
    }

    return -1; /* operator niet ondersteund op deze types */
}

/* json_agg: waarden (tekst-pointers of ints) -> '[v1, v2]' */

/* ========== internal-ref: jsonb-familie helpers ========== */

/* JSON-string-render met escapes (zelfde als render_json_array). */
static void ndb653_json_string(ndb629_buf* b, const char* s) {
    ndb629_buf_putc(b, '"');
    for (const char* q = s; *q; q++) {
        if (*q == '"' || *q == '\\') ndb629_buf_putc(b, '\\');
        ndb629_buf_putc(b, *q);
    }
    ndb629_buf_putc(b, '"');
}

/* real-render (f64-bits -> kortste round-trip, idioom 629 r5). */
static void ndb653_real(ndb629_buf* b, int64_t bits) {
    double d;
    long long ll = (long long)bits;
    memcpy(&d, &ll, sizeof(d));
    char nbuf[40];
    snprintf(nbuf, sizeof(nbuf), "%.17g", d);
    char tbuf[40];
    snprintf(tbuf, sizeof(tbuf), "%.15g", d);
    if (strtod(tbuf, NULL) == d) { strcpy(nbuf, tbuf); }
    else {
        snprintf(tbuf, sizeof(tbuf), "%.16g", d);
        if (strtod(tbuf, NULL) == d) strcpy(nbuf, tbuf);
    }
    ndb629_buf_puts(b, nbuf, strlen(nbuf));
}

/* to_jsonb-fragment per type-code: 0=null 1=int 2=real 3=text 4=bool
 * 5=json-door. Retourneert buffer (caller free't). */
int64_t ndb653_frag(int64_t val, int64_t ty) {
    ndb629_buf b;
    ndb629_buf_init(&b);
    if (ty == 0) ndb629_buf_puts(&b, "null", 4);
    else if (ty == 1) {
        char nbuf[32];
        snprintf(nbuf, sizeof(nbuf), "%lld", (long long)val);
        ndb629_buf_puts(&b, nbuf, strlen(nbuf));
    }
    else if (ty == 2) ndb653_real(&b, val);
    else if (ty == 3) {
        const char* s = (const char*)(intptr_t)val;
        if (!s) ndb629_buf_puts(&b, "null", 4);
        else ndb653_json_string(&b, s);
    }
    else if (ty == 4) {
        if (val != 0) ndb629_buf_puts(&b, "true", 4);
        else ndb629_buf_puts(&b, "false", 5);
    }
    else {
        /* json-door: canonieke tekst overnemen */
        const char* s = (const char*)(intptr_t)val;
        if (!s) ndb629_buf_puts(&b, "null", 4);
        else ndb629_buf_puts(&b, s, strlen(s));
    }
    return ndb629_buf_take(&b);
}

/* strip_nulls: parse canonieke tekst, drop "key": null op elk niveau,
 * her-serialize. Werkt op de GENORMALISEERDE tekst (idioom 636/637).
 * jsonb-key-volgorde blijft behouden (PG: ja, behalve duplicate-key
 * merge — buiten scope). */
static int64_t ndb653_strip_rec(const char** pp, int drop);

static int64_t ndb653_strip_obj(const char** pp) {
    ndb629_buf b;
    ndb629_buf_init(&b);
    ndb629_buf_putc(&b, '{');
    const char* p = *pp; /* wijst na '{' */
    int first = 1;
    while (*p && *p != '}') {
        /* key: "..." */
        if (*p == ',') { p++; continue; }
        const char* ks = p;
        if (*p != '"') { /* onverwacht: breek netjes af */ break; }
        p++;
        const char* kstart = p;
        while (*p && *p != '"') p++;
        size_t klen = (size_t)(p - kstart);
        if (*p == '"') p++;
        /* ws + ':' + ws */
        while (*p == ' ' || *p == '\t' || *p == '\n') p++;
        if (*p == ':') p++;
        while (*p == ' ' || *p == '\t' || *p == '\n') p++;
        /* value recursief */
        int64_t vtxt = ndb653_strip_rec(&p, 0);
        const char* vt = (const char*)(intptr_t)vtxt;
        int is_null = (vt && strncmp(vt, "null", 4) == 0 && vt[4] == 0);
        if (!is_null) {
            if (!first) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
            first = 0;
            ndb629_buf_puts(&b, ks, (size_t)(p - ks)); /* key incl. quotes + ':' + value */
            (void)klen;
        }
        ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)vtxt);
    }
    if (*p == '}') p++;
    ndb629_buf_putc(&b, '}');
    *pp = p;
    return ndb629_buf_take(&b);
}

static int64_t ndb653_strip_arr(const char** pp) {
    ndb629_buf b;
    ndb629_buf_init(&b);
    ndb629_buf_putc(&b, '[');
    const char* p = *pp;
    int first = 1;
    while (*p && *p != ']') {
        if (*p == ',') { p++; continue; }
        int64_t vtxt = ndb653_strip_rec(&p, 0);
        const char* vt = (const char*)(intptr_t)vtxt;
        if (!first) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
        first = 0;
        if (vt) ndb629_buf_puts(&b, vt, strlen(vt));
        ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)vtxt);
    }
    if (*p == ']') p++;
    ndb629_buf_putc(&b, ']');
    *pp = p;
    return ndb629_buf_take(&b);
}

static int64_t ndb653_strip_rec(const char** pp, int drop) {
    (void)drop;
    const char* p = *pp;
    while (*p == ' ' || *p == '\t' || *p == '\n') p++;
    if (*p == '{') { p++; const char* q = p; int64_t r = ndb653_strip_obj(&q); *pp = q; return r; }
    if (*p == '[') { p++; const char* q = p; int64_t r = ndb653_strip_arr(&q); *pp = q; return r; }
    /* scalair: kopieer tot , } ] of whitespace-einde */
    const char* st = p;
    int in_str = 0;
    while (*p) {
        if (in_str) {
            if (*p == '\\') { p += 2; continue; }
            if (*p == '"') in_str = 0;
            p++;
            continue;
        }
        if (*p == '"') { in_str = 1; p++; continue; }
        if (*p == ',' || *p == '}' || *p == ']') break;
        p++;
    }
    size_t n = (size_t)(p - st);
    char* r = (char*)malloc(n + 1);
    memcpy(r, st, n);
    r[n] = 0;
    *pp = p;
    return (int64_t)(intptr_t)r;
}

int64_t ndb653_strip_nulls(int64_t vptr) {
    const char* s = (const char*)(intptr_t)vptr;
    if (!s) return 0;
    /* canoniseer eerst (input kan losse tekst zijn) */
    char* canon = ndb629_jsonb_canon(s);
    if (!canon) return 0;
    const char* p = canon;
    if (*p == '{') { p++; const char* q = p; int64_t r = ndb653_strip_obj(&q); ndb7_free((int64_t)(intptr_t)canon); return r; }
    if (*p == '[') { p++; const char* q = p; int64_t r = ndb653_strip_arr(&q); ndb7_free((int64_t)(intptr_t)canon); return r; }
    ndb7_free((int64_t)(intptr_t)canon);
    return (int64_t)(intptr_t)ndb629_strdup(s);
}

/* pretty: 2-space indent, key: value, arrays { per element newline */
static void ndb653_pretty_rec(ndb629_buf* b, const char** pp, int depth);

static void ndb653_indent(ndb629_buf* b, int depth) {
    ndb629_buf_putc(b, '\n');
    for (int i = 0; i < depth; i++) { ndb629_buf_putc(b, ' '); ndb629_buf_putc(b, ' '); }
}

static void ndb653_pretty_rec(ndb629_buf* b, const char** pp, int depth) {
    const char* p = *pp;
    while (*p == ' ') p++;
    if (*p == '{') {
        p++;
        /* leeg object? */
        const char* q = p;
        while (*q == ' ') q++;
        if (*q == '}') { ndb629_buf_puts(b, "{}", 2); *pp = q + 1; return; }
        ndb629_buf_putc(b, '{');
        int first = 1;
        while (*p && *p != '}') {
            if (*p == ',') { p++; continue; }
            if (!first) ndb629_buf_putc(b, ',');
            first = 0;
            ndb653_indent(b, depth + 1);
            /* key + ':' + spatie + value */
            const char* ks = p;
            int in_str = 0;
            while (*p) {
                if (in_str) {
                    if (*p == '\\') { p += 2; continue; }
                    if (*p == '"') in_str = 0;
                    p++; continue;
                }
                if (*p == '"') { in_str = 1; p++; continue; }
                if (*p == ':') { p++; break; }
                p++;
            }
            ndb629_buf_puts(b, ks, (size_t)(p - ks));
            ndb629_buf_putc(b, ' ');
            while (*p == ' ') p++;
            ndb653_pretty_rec(b, &p, depth + 1);
        }
        if (*p == '}') p++;
        ndb653_indent(b, depth);
        ndb629_buf_putc(b, '}');
        *pp = p;
        return;
    }
    if (*p == '[') {
        p++;
        const char* q = p;
        while (*q == ' ') q++;
        if (*q == ']') { ndb629_buf_puts(b, "[]", 2); *pp = q + 1; return; }
        ndb629_buf_putc(b, '[');
        int first = 1;
        while (*p && *p != ']') {
            if (*p == ',') { p++; continue; }
            if (!first) ndb629_buf_putc(b, ',');
            first = 0;
            ndb653_indent(b, depth + 1);
            ndb653_pretty_rec(b, &p, depth + 1);
        }
        if (*p == ']') p++;
        ndb653_indent(b, depth);
        ndb629_buf_putc(b, ']');
        *pp = p;
        return;
    }
    /* scalair: kopieer */
    const char* st = p;
    int in_str = 0;
    while (*p) {
        if (in_str) {
            if (*p == '\\') { p += 2; continue; }
            if (*p == '"') in_str = 0;
            p++; continue;
        }
        if (*p == '"') { in_str = 1; p++; continue; }
        if (*p == ',' || *p == '}' || *p == ']') break;
        p++;
    }
    if (p == st) { ndb629_buf_puts(b, "null", 4); }
    else ndb629_buf_puts(b, st, (size_t)(p - st));
    *pp = p;
}

int64_t ndb653_pretty(int64_t vptr) {
    const char* s = (const char*)(intptr_t)vptr;
    if (!s) return 0;
    char* canon = ndb629_jsonb_canon(s);
    if (!canon) return 0;
    ndb629_buf b;
    ndb629_buf_init(&b);
    const char* p = canon;
    ndb653_pretty_rec(&b, &p, 0);
    ndb7_free((int64_t)(intptr_t)canon);
    return ndb629_buf_take(&b);
}

/* internal-ref: compacte json-render (json-type: geen spaties buiten
 * strings) — row_to_json geeft json, niet jsonb. */
int64_t ndb653_compact_json(int64_t vptr) {
    const char* s = (const char*)(intptr_t)vptr;
    if (!s) return 0;
    ndb629_buf b;
    ndb629_buf_init(&b);
    int in_str = 0;
    for (const char* p = s; *p; p++) {
        if (in_str) {
            ndb629_buf_puts(&b, p, 1);
            if (*p == '\\') { p++; if (*p) ndb629_buf_puts(&b, p, 1); continue; }
            if (*p == '"') in_str = 0;
            continue;
        }
        if (*p == '"') { in_str = 1; ndb629_buf_puts(&b, p, 1); continue; }
        if (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') continue;
        ndb629_buf_puts(&b, p, 1);
    }
    return ndb629_buf_take(&b);
}

/* SRF: each_text — itereert object-keys; retourneert count of -1 (geen
 * object). Cellen via ndb653_each_at. */
static char* g_653_keys[256];
static char* g_653_vals[256];
static int   g_653_n = 0;

static void ndb653_srf_reset(void) {
    for (int i = 0; i < g_653_n; i++) { ndb7_free((int64_t)(intptr_t)g_653_keys[i]); ndb7_free((int64_t)(intptr_t)g_653_vals[i]); }
    g_653_n = 0;
}

int64_t ndb653_each_count(int64_t vptr) {
    ndb653_srf_reset();
    const char* s = (const char*)(intptr_t)vptr;
    if (!s) return 0;
    char* canon = ndb629_jsonb_canon(s);
    if (!canon) return -1;
    if (canon[0] != '{') { ndb7_free((int64_t)(intptr_t)canon); return -1; }
    const char* p = canon + 1;
    while (*p && *p != '}') {
        if (*p == ',') { p++; while (*p == ' ' || *p == '\t') p++; continue; }
        if (*p != '"') break;
        p++;
        const char* kstart = p;
        while (*p && *p != '"') p++;
        size_t klen = (size_t)(p - kstart);
        if (*p == '"') p++;
        while (*p == ' ') p++;
        if (*p == ':') p++;
        while (*p == ' ') p++;
        const char* vstart = p;
        int in_str = 0;
        while (*p) {
            if (in_str) {
                if (*p == '\\') { p += 2; continue; }
                if (*p == '"') in_str = 0;
                p++; continue;
            }
            if (*p == '"') { in_str = 1; p++; continue; }
            if (*p == ',' || *p == '}') break;
            p++;
        }
        size_t vlen = (size_t)(p - vstart);
        if (g_653_n < 256) {
            char* k = (char*)malloc(klen + 1);
            memcpy(k, kstart, klen); k[klen] = 0;
            char* v = (char*)malloc(vlen + 1);
            memcpy(v, vstart, vlen); v[vlen] = 0;
            g_653_keys[g_653_n] = k;
            g_653_vals[g_653_n] = v;
            g_653_n++;
        }
    }
    int n = g_653_n;
    ndb7_free((int64_t)(intptr_t)canon);
    return n;
}

/* each_at: 0=key (text), 1=value (text) — values als JSON-tekst (P17:
 * "x" incl. quotes voor strings? orakel: value-kolom = text ZONDER
 * quotes bij string-scalars). */
int64_t ndb653_each_at(int64_t idx, int64_t which) {
    if (idx < 0 || idx >= g_653_n) return 0;
    if (which == 0) return (int64_t)(intptr_t)ndb629_strdup(g_653_keys[idx]);
    const char* v = g_653_vals[idx];
    /* string-value: strips quotes */
    size_t n = strlen(v);
    if (n >= 2 && v[0] == '"') {
        char* r = (char*)malloc(n - 1);
        memcpy(r, v + 1, n - 2);
        r[n - 2] = 0;
        return (int64_t)(intptr_t)r;
    }
    return (int64_t)(intptr_t)ndb629_strdup(v);
}

/* SRF: array_elements — count + at (jsonb-tekst). */
int64_t ndb653_ae_count(int64_t vptr) {
    ndb653_srf_reset();
    const char* s = (const char*)(intptr_t)vptr;
    if (!s) return 0;
    char* canon = ndb629_jsonb_canon(s);
    if (!canon) return -1;
    if (canon[0] != '[') { ndb7_free((int64_t)(intptr_t)canon); return -1; }
    const char* p = canon + 1;
    while (*p && *p != ']') {
        if (*p == ',') { p++; while (*p == ' ' || *p == '\t') p++; continue; }
        const char* vstart = p;
        int in_str = 0;
        while (*p) {
            if (in_str) {
                if (*p == '\\') { p += 2; continue; }
                if (*p == '"') in_str = 0;
                p++; continue;
            }
            if (*p == '"') { in_str = 1; p++; continue; }
            if (*p == ',' || *p == ']') break;
            p++;
        }
        size_t vlen = (size_t)(p - vstart);
        if (g_653_n < 256) {
            char* v = (char*)malloc(vlen + 1);
            memcpy(v, vstart, vlen); v[vlen] = 0;
            g_653_vals[g_653_n] = v;
            g_653_keys[g_653_n] = NULL;
            g_653_n++;
        }
    }
    ndb7_free((int64_t)(intptr_t)canon);
    return g_653_n;
}

int64_t ndb653_ae_at(int64_t idx) {
    if (idx < 0 || idx >= g_653_n) return 0;
    return (int64_t)(intptr_t)ndb629_strdup(g_653_vals[idx]);
}


/* internal-ref: build_object/build_array state-machines. */
static ndb629_buf g_653_bo;
static int g_653_bo_on = 0;
static int g_653_bo_has = 0;
static ndb629_buf g_653_ba;
static int g_653_ba_on = 0;
static int g_653_ba_has = 0;

int64_t ndb653_bo_start(void) {
    if (g_653_bo_on) ndb7_free((int64_t)(intptr_t)g_653_bo.p);
    ndb629_buf_init(&g_653_bo);
    g_653_bo_on = 1;
    g_653_bo_has = 0;
    return 1;
}

/* key: tekst-pointer (executor levert char*). */
int64_t ndb653_bo_add_key(int64_t kptr) {
    const char* k = (const char*)(intptr_t)kptr;
    if (!k) return 0;
    if (g_653_bo_has) { ndb629_buf_putc(&g_653_bo, ','); ndb629_buf_putc(&g_653_bo, ' '); }
    ndb653_json_string(&g_653_bo, k);
    ndb629_buf_putc(&g_653_bo, ':');
    ndb629_buf_putc(&g_653_bo, ' ');
    g_653_bo_has = 1;
    return 1;
}

int64_t ndb653_bo_add_val(int64_t v, int64_t ty) {
    char* f = (char*)(intptr_t)ndb653_frag(v, ty);
    if (f) { ndb629_buf_puts(&g_653_bo, f, strlen(f)); ndb7_free((int64_t)(intptr_t)f); }
    else ndb629_buf_puts(&g_653_bo, "null", 4);
    return 1;
}

/* internal-ref: scale-aware frag — ty 6 (numeric) met sc >= 0 rendert via
 * ndb_real_to_str_scaled (PG dscale: to_jsonb(2.50) -> "2.50"); ty 6
 * met sc < 0 valt terug op real-shortest (NIET op ndb653_frag(6) —
 * de else-tak daar = json-door = text-deref van f64-bits = SEGV). */
int64_t ndb653_frag_sc(int64_t val, int64_t ty, int64_t sc) {
    if (ty == 6) {
        if (sc >= 0) {
            return ndb_real_to_str_scaled(val, sc);
        }
        return ndb653_frag(val, 2);
    }
    return ndb653_frag(val, ty);
}

/* internal-ref: scale-aware val-add voor build_object (zelfde frag-pad). */
int64_t ndb653_bo_add_val_sc(int64_t v, int64_t ty, int64_t sc) {
    char* f = (char*)(intptr_t)ndb653_frag_sc(v, ty, sc);
    if (f) { ndb629_buf_puts(&g_653_bo, f, strlen(f)); ndb7_free((int64_t)(intptr_t)f); }
    else ndb629_buf_puts(&g_653_bo, "null", 4);
    return 1;
}

int64_t ndb653_bo_take(void) {
    if (!g_653_bo_on) return 0;
    ndb629_buf_putc(&g_653_bo, '}');
    /* start renderde nog geen '{' — herstel: we bouwen opnieuw? Nee:
     * bo_start zet geen '{'. Fix: prefix hier. */
    g_653_bo_on = 0;
    /* simpel: wrap de bestaende buffer-inhoud */
    ndb629_buf pre;
    ndb629_buf_init(&pre);
    ndb629_buf_putc(&pre, '{');
    ndb629_buf_puts(&pre, g_653_bo.p, g_653_bo.len);
    ndb7_free((int64_t)(intptr_t)g_653_bo.p);
    g_653_bo.p = NULL;
    return ndb629_buf_take(&pre);
}

int64_t ndb653_ba_start(void) {
    if (g_653_ba_on) ndb7_free((int64_t)(intptr_t)g_653_ba.p);
    ndb629_buf_init(&g_653_ba);
    g_653_ba_on = 1;
    g_653_ba_has = 0;
    return 1;
}

int64_t ndb653_ba_add(int64_t v, int64_t ty) {
    if (g_653_ba_has) { ndb629_buf_putc(&g_653_ba, ','); ndb629_buf_putc(&g_653_ba, ' '); }
    char* f = (char*)(intptr_t)ndb653_frag(v, ty);
    if (f) { ndb629_buf_puts(&g_653_ba, f, strlen(f)); ndb7_free((int64_t)(intptr_t)f); }
    else ndb629_buf_puts(&g_653_ba, "null", 4);
    g_653_ba_has = 1;
    return 1;
}

/* internal-ref: scale-aware add voor build_array (zelfde frag-pad). */
int64_t ndb653_ba_add_sc(int64_t v, int64_t ty, int64_t sc) {
    if (g_653_ba_has) { ndb629_buf_putc(&g_653_ba, ','); ndb629_buf_putc(&g_653_ba, ' '); }
    char* f = (char*)(intptr_t)ndb653_frag_sc(v, ty, sc);
    if (f) { ndb629_buf_puts(&g_653_ba, f, strlen(f)); ndb7_free((int64_t)(intptr_t)f); }
    else ndb629_buf_puts(&g_653_ba, "null", 4);
    g_653_ba_has = 1;
    return 1;
}

int64_t ndb653_ba_take(void) {
    if (!g_653_ba_on) return 0;
    ndb629_buf pre;
    ndb629_buf_init(&pre);
    ndb629_buf_putc(&pre, '[');
    ndb629_buf_puts(&pre, g_653_ba.p, g_653_ba.len);
    ndb629_buf_putc(&pre, ']');
    ndb7_free((int64_t)(intptr_t)g_653_ba.p);
    g_653_ba.p = NULL;
    g_653_ba_on = 0;
    return ndb629_buf_take(&pre);
}

int64_t ndb629_render_json_array(int64_t* vals, int64_t* nulls, int64_t n, int64_t is_text, int64_t is_real) {
    ndb629_buf b;
    ndb629_buf_init(&b);
    ndb629_buf_putc(&b, '[');
    for (int64_t i = 0; i < n; i++) {
        if (i > 0) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
        if (nulls[i] == 1) {
            ndb629_buf_puts(&b, "null", 4);
        } else if (is_text == 1) {
            /* internal-ref-fix: tekst-elementen zijn char*-pointers — alleen die
             * mogen gederefteerd worden. Voorheen werd ELKE waarde als
             * char* gederefteerd: json_agg over integers dereftte de int-
             * waarde als pointer -> SEGV (hele server dood, J13).
             * String-elementen renderen als JSON-string (quotes). */
            const char* s = (const char*)(intptr_t)vals[i];
            if (!s) { ndb629_buf_puts(&b, "null", 4); continue; }
            ndb629_buf_putc(&b, '"');
            for (const char* q = s; *q; q++) {
                if (*q == '"' || *q == '\\') ndb629_buf_putc(&b, '\\');
                ndb629_buf_putc(&b, *q);
            }
            ndb629_buf_putc(&b, '"');
        } else if (is_real == 1) {
            /* internal-ref-fix r5: f64-bits -> tekst via een minimale
             * double-render (PG: 42.5, 17.25). */
            double d;
            long long bits = (long long)vals[i];
            memcpy(&d, &bits, sizeof(d));
            char nbuf[40];
            snprintf(nbuf, sizeof(nbuf), "%.17g", d);
            /* kortste rond-trip vorm: probeer %.15g/%.16g ook */
            char tbuf[40];
            snprintf(tbuf, sizeof(tbuf), "%.15g", d);
            if (strtod(tbuf, NULL) == d) {
                strcpy(nbuf, tbuf);
            } else {
                snprintf(tbuf, sizeof(tbuf), "%.16g", d);
                if (strtod(tbuf, NULL) == d) strcpy(nbuf, tbuf);
            }
            ndb629_buf_puts(&b, nbuf, strlen(nbuf));
        } else {
            /* int/real/getalliteral: decimale render (PG: '[1, 2]'). */
            char nbuf[32];
            snprintf(nbuf, sizeof(nbuf), "%lld", (long long)vals[i]);
            ndb629_buf_puts(&b, nbuf, strlen(nbuf));
        }
    }
    ndb629_buf_putc(&b, ']');
    return ndb629_buf_take(&b);
}

/* internal-ref: scale-aware json-array render — is_real + scale >= 0 ->
 * per-element ndb_real_to_str_scaled (PG json_agg over numeric houdt
 * dscale vast: '[2.50]', orakel :54330). Anders identiek aan legacy. */
int64_t ndb629_render_json_array_sc(int64_t* vals, int64_t* nulls, int64_t n,
                                     int64_t is_text, int64_t is_real, int64_t scale) {
    if (!(is_real == 1 && scale >= 0)) {
        return ndb629_render_json_array(vals, nulls, n, is_text, is_real);
    }
    ndb629_buf b;
    ndb629_buf_init(&b);
    ndb629_buf_putc(&b, '[');
    for (int64_t i = 0; i < n; i++) {
        if (i > 0) { ndb629_buf_putc(&b, ','); ndb629_buf_putc(&b, ' '); }
        if (nulls[i] == 1) { ndb629_buf_puts(&b, "null", 4); continue; }
        char* f = (char*)(intptr_t)ndb_real_to_str_scaled(vals[i], scale);
        if (f) { ndb629_buf_puts(&b, f, strlen(f)); ndb7_free((int64_t)(intptr_t)f); }
        else ndb629_buf_puts(&b, "null", 4);
    }
    ndb629_buf_putc(&b, ']');
    return ndb629_buf_take(&b);
}

/* json_typeof: retourneert nieuwe string ('object' etc) of 0 = error */
int64_t ndb629_json_typeof(int64_t vptr) {
    const char* j = (const char*)(intptr_t)vptr;
    if (!j) return 0;
    const char* s = ndb629_ws(j);
    const char* name = NULL;
    if (*s == '{') name = "object";
    else if (*s == '[') name = "array";
    else if (*s == '"') name = "string";
    else if (strncmp(s, "true", 4) == 0 || strncmp(s, "false", 5) == 0) name = "boolean";
    else if (strncmp(s, "null", 4) == 0) name = "null";
    else {
        const char* q = s;
        if (*q == '-') q++;
        if (*q >= '0' && *q <= '9') name = "number";
    }
    if (!name) return 0;
    char* out = (char*)malloc(strlen(name) + 1);
    strcpy(out, name);
    return (int64_t)(intptr_t)out;
}

/* internal-ref: jsonb_set(j, path, newval) — object-keys ÉN array-indexen,
 * PG18.1-orakelsemantiek (M14/M15/X4-X6/Y11/Y12/Z1-Z3/W4/W6/V1-V6):
 *  - pad {a,1}: a moet bestaan; [..] op a: index vervangen; oob ->
 *    append op einde; negatief oob -> prepend; -1 -> laatste.
 *  - intermediate die mist of scalar is -> NO-OP (return kopie van j).
 *  - array + niet-int padelement -> 22P02-marker (return -5).
 *  - string-newval ('"z"'-vorm) VERBATIM met quotes (X6/W2).
 *  - newval mag zelf object/array zijn (Z6).
 * Retour: malloc-string, of 0 = NULL-args/-pad, -5 = 22P02. */
/* internal-ref r2: jsonb_set wrapper — echte recursie in n637_jsonb_set
 * (standalone bewezen 37/37). */
static int64_t ndb637_jsonb_set(const char* j, const char* p, const char* v) {
    return n637_jsonb_set(j, p, v);
}



int64_t ndb629_jsonb_set(int64_t jptr, int64_t pptr, int64_t vptr) {
    const char* j = (const char*)(intptr_t)jptr;
    const char* p = (const char*)(intptr_t)pptr;
    const char* v = (const char*)(intptr_t)vptr;
    if (!j || !p || !v) return 0;
    int64_t r = ndb637_jsonb_set(j, p, v);
    if (r == -5) return -5;
    return r;
}





/* ======================================================================
 * internal-ref: geo/geometry-familie — C-helpers (r287-sweep: 41/41 DIFF).
 * Presentatie-model = date (internal-ref)/jsonb (internal-ref): canonieke PG-render-
 * tekst in het NDB-slot; presentatie-types 26-32 (NC-zijde).
 * ABI: int64 in/out; f64 als bits (internal-ref); pointers als intptr.
 * String-retours = noodle_alloc'd; 0 = NULL/oom; -1 = syntax-fout (22P02).
 * Vorm-classificatie (ndb740_classify) drijft functie/operator-pariteit:
 * PG 18 heeft area/center alléén voor box+circle, = alléén voor box, && voor
 * box+circle — polygon-vormen moeten luid 42883 geven (r287 randobservatie).
 * ====================================================================== */

/* vorm-codes (spiegelen SQL_TYPE_GEO_*740 in parser/executor) */
#define N740_POINT   26
#define N740_LINE    27
#define N740_LSEG    28
#define N740_BOX     29
#define N740_PATH_O  30   /* open  '[' */
#define N740_POLY    31   /* closed '(...)' omhulsel */
#define N740_CIRCLE  32

/* scan "(x,y)" op index i; out via *xb/*yb; retour index ná ')' of -1.
 * internal-ref: geneste vormen "((0,0),(0,3))" — leading '('-run skippen zodat
 * de scan op de binnenste punt-haak start. */
static int64_t ndb740_scan_pt(const char* s, int64_t n, int64_t i,
                              double* xb, double* yb) {
    if (!s || i >= n || s[i] != '(') return -1;
    while (i + 1 < n && s[i + 1] == '(') i++;
    int64_t p = i + 1;
    int64_t sx = p;
    while (p < n && s[p] != ',' && s[p] != ')') p++;
    if (p >= n || p == sx || s[p] != ',') return -1;
    char buf[64];
    int64_t xl = p - sx;
    if (xl <= 0 || xl >= 60) return -1;
    memcpy(buf, s + sx, xl); buf[xl] = 0;
    char* e = NULL;
    double x = strtod(buf, &e);
    if (e == buf || *e != 0) return -1;
    int64_t p2 = p + 1;
    int64_t sy = p2;
    while (p2 < n && s[p2] != ')') p2++;
    if (p2 >= n || p2 == sy) return -1;
    int64_t yl = p2 - sy;
    if (yl <= 0 || yl >= 60) return -1;
    memcpy(buf, s + sy, yl); buf[yl] = 0;
    e = NULL;
    double y = strtod(buf, &e);
    if (e == buf || *e != 0) return -1;
    *xb = x; *yb = y;
    return p2 + 1;
}

/* alle "(x,y)"-paren (max 16) -> px/py; retour n>0 of -1 */
static int ndb740_parse_pts(const char* s, int64_t n, double* px, double* py) {
    if (!s) return -1;
    int cnt = 0; int64_t i = 0;
    while (i < n) {
        if (s[i] == '(') {
            double x, y;
            int64_t nx = ndb740_scan_pt(s, n, i, &x, &y);
            if (nx < 0) return -1;
            if (cnt >= 16) return -1;
            px[cnt] = x; py[cnt] = y; cnt++;
            i = nx;
        } else i++;
    }
    return (cnt >= 1) ? cnt : -1;
}

/* PG geo-nummer-render: gehele getallen zonder ".0", verder shortest
 * round-trip (%.17g) — zelfde algoritme als PG float8out/point_out. */
static int ndb740_num(double v, char* out, size_t cap) {
    if (v == (double)(long long)v && fabs(v) < 1e15)
        return snprintf(out, cap, "%lld", (long long)v);
    for (int prec = 1; prec <= 17; prec++) {
        snprintf(out, cap, "%.*g", prec, v);
        if (strtod(out, NULL) == v) return (int)strlen(out);
    }
    return snprintf(out, cap, "%.17g", v);
}

static int64_t ndb740_d2b(double d) { int64_t o; memcpy(&o, &d, 8); return o; }
static double ndb740_b2d(int64_t b) { double d; memcpy(&d, &b, 8); return d; }

static int64_t ndb740_strdup_p(const char* s) {
    int64_t n = (int64_t)strlen(s);
    int64_t p = noodle_alloc(n + 1);
    if (!p) return 0;
    memcpy((void*)p, s, (size_t)n + 1);
    return p;
}

/* vorm-classificatie van canonieke geo-tekst */
int64_t ndb740_classify(int64_t sptr, int64_t n) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s || n < 3) return 0;
    if (s[0] == '{' && s[n-1] == '}') return N740_LINE;
    if (s[0] == '<' && s[n-1] == '>') return N740_CIRCLE;
    if (s[0] == '[' && s[n-1] == ']') {
        double px[16], py[16];
        int c = ndb740_parse_pts(s, n, px, py);
        if (c < 1) return 0;
        return (c == 2) ? N740_LSEG : N740_PATH_O;
    }
    if (s[0] == '(' && s[n-1] == ')') {
        if (n > 1 && s[1] == '(') return N740_POLY;       /* '((..),(..))' omhulsel */
        double px[16], py[16];
        int c = ndb740_parse_pts(s, n, px, py);
        if (c == 1) return N740_POINT;                     /* '(x,y)' */
        if (c == 2) return N740_BOX;                       /* '(a,b),(c,d)' */
        return 0;
    }
    return 0;
}

/* typename voor error-berichten (closed-vorm = polygon: r287-domein) */
int64_t ndb740_typename(int64_t sptr, int64_t n) {
    switch (ndb740_classify(sptr, n)) {
        case N740_POINT:  return ndb740_strdup_p("point");
        case N740_LINE:   return ndb740_strdup_p("line");
        case N740_LSEG:   return ndb740_strdup_p("lseg");
        case N740_BOX:    return ndb740_strdup_p("box");
        case N740_PATH_O: return ndb740_strdup_p("path");
        case N740_POLY:   return ndb740_strdup_p("polygon");
        case N740_CIRCLE: return ndb740_strdup_p("circle");
    }
    return ndb740_strdup_p("unknown");
}

/* point-in/out: valide "(x,y)" -> canoniek */
int64_t ndb740_point_io(int64_t sptr, int64_t n) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s || n < 3) return 0;
    double x, y;
    if (ndb740_scan_pt(s, n, 0, &x, &y) < 0) return -1;
    char a[64], b[64], out[132];
    ndb740_num(x, a, sizeof a); ndb740_num(y, b, sizeof b);
    snprintf(out, sizeof out, "(%s,%s)", a, b);
    return ndb740_strdup_p(out);
}

/* line(p1,p2) bits -> "{A,B,C}" (PG line_out-normalisatie: A>0 of B>0) */
int64_t ndb740_line_from_pts(int64_t x1b, int64_t y1b, int64_t x2b, int64_t y2b) {
    double x1 = ndb740_b2d(x1b), y1 = ndb740_b2d(y1b);
    double x2 = ndb740_b2d(x2b), y2 = ndb740_b2d(y2b);
    double a = y1 - y2, b = x2 - x1, c = x1 * y2 - x2 * y1;
    if (a < 0 || (a == 0 && b < 0)) { a = -a; b = -b; c = -c; }
    char na[64], nb[64], nc[64], out[196];
    ndb740_num(a, na, sizeof na); ndb740_num(b, nb, sizeof nb);
    ndb740_num(c, nc, sizeof nc);
    snprintf(out, sizeof out, "{%s,%s,%s}", na, nb, nc);
    return ndb740_strdup_p(out);
}

/* lseg(p1,p2) bits -> "[(x1,y1),(x2,y2)]" */
int64_t ndb740_lseg_from_pts(int64_t x1b, int64_t y1b, int64_t x2b, int64_t y2b) {
    double x1 = ndb740_b2d(x1b), y1 = ndb740_b2d(y1b);
    double x2 = ndb740_b2d(x2b), y2 = ndb740_b2d(y2b);
    char a[64], b[64], c[64], d[64], out[196];
    ndb740_num(x1, a, sizeof a); ndb740_num(y1, b, sizeof b);
    ndb740_num(x2, c, sizeof c); ndb740_num(y2, d, sizeof d);
    snprintf(out, sizeof out, "[(%s,%s),(%s,%s)]", a, b, c, d);
    return ndb740_strdup_p(out);
}

/* box(p1,p2) bits -> "(hi.x,hi.y),(lo.x,lo.y)" */
int64_t ndb740_box_from_pts(int64_t x1b, int64_t y1b, int64_t x2b, int64_t y2b) {
    double x1 = ndb740_b2d(x1b), y1 = ndb740_b2d(y1b);
    double x2 = ndb740_b2d(x2b), y2 = ndb740_b2d(y2b);
    double hx = fmax(x1, x2), hy = fmax(y1, y2), lx = fmin(x1, x2), ly = fmin(y1, y2);
    char a[64], b[64], c[64], d[64], out[196];
    ndb740_num(hx, a, sizeof a); ndb740_num(hy, b, sizeof b);
    ndb740_num(lx, c, sizeof c); ndb740_num(ly, d, sizeof d);
    snprintf(out, sizeof out, "(%s,%s),(%s,%s)", a, b, c, d);
    return ndb740_strdup_p(out);
}

/* circle(p,r) bits -> "<(x,y),r>" */
int64_t ndb740_circle_from_pt_r(int64_t xb, int64_t yb, int64_t rb) {
    double x = ndb740_b2d(xb), y = ndb740_b2d(yb), r = ndb740_b2d(rb);
    char a[64], b[64], c[64], out[196];
    ndb740_num(x, a, sizeof a); ndb740_num(y, b, sizeof b);
    ndb740_num(r, c, sizeof c);
    snprintf(out, sizeof out, "<(%s,%s),%s>", a, b, c);
    return ndb740_strdup_p(out);
}

/* ::cast in/out — which = presentatie-code; -1 = 22P02, 0 = null */
int64_t ndb740_geo_io(int64_t sptr, int64_t n, int64_t which) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s || n < 3) return 0;
    if (which == N740_POINT)  return ndb740_point_io(sptr, n);
    if (which == N740_LINE) {
        /* "{A,B,C}" -> canoniek (PG normaliseert A/B/C-teken) */
        if (s[0] != '{' || s[n-1] != '}') return -1;
        char buf[192];
        int64_t bl = n - 2;
        if (bl <= 0 || bl >= 190) return -1;
        memcpy(buf, s + 1, (size_t)bl); buf[bl] = 0;
        double v[3]; int cnt = 0;
        char* sv = NULL; char* tok = strtok_r(buf, ",", &sv);
        while (tok && cnt < 3) {
            char* e = NULL;
            v[cnt] = strtod(tok, &e);
            if (e == tok || *e != 0) return -1;
            cnt++; tok = strtok_r(NULL, ",", &sv);
        }
        if (cnt != 3 || tok) return -1;
        double a = v[0], b = v[1], c = v[2];
        if (a < 0 || (a == 0 && b < 0)) { a = -a; b = -b; c = -c; }
        char na[64], nb[64], nc[64], out[196];
        ndb740_num(a, na, sizeof na); ndb740_num(b, nb, sizeof nb);
        ndb740_num(c, nc, sizeof nc);
        snprintf(out, sizeof out, "{%s,%s,%s}", na, nb, nc);
        return ndb740_strdup_p(out);
    }
    if (which == N740_CIRCLE) {
        /* "<(x,y),r>" */
        if (s[0] != '<' || s[n-1] != '>') return -1;
        double x, y;
        int64_t nx = ndb740_scan_pt(s, n, 1, &x, &y);
        if (nx < 0 || nx >= n || s[nx] != ',') return -1;
        char buf[64];
        int64_t rl = n - nx - 2;
        if (rl <= 0 || rl >= 60) return -1;
        memcpy(buf, s + nx + 1, (size_t)rl); buf[rl] = 0;
        char* e = NULL;
        double r = strtod(buf, &e);
        if (e == buf || *e != 0) return -1;
        char a[64], b[64], c[64], out[196];
        ndb740_num(x, a, sizeof a); ndb740_num(y, b, sizeof b);
        ndb740_num(r, c, sizeof c);
        snprintf(out, sizeof out, "<(%s,%s),%s>", a, b, c);
        return ndb740_strdup_p(out);
    }
    /* lseg/box/path/polygon: parse punten + re-render canoniek */
    double px[16], py[16];
    int c = ndb740_parse_pts(s, n, px, py);
    if (c < 1) return -1;
    if (which == N740_LSEG || which == N740_BOX) {
        if (c != 2) return -1;
        if (which == N740_BOX) {
            double hx = fmax(px[0], px[1]), hy = fmax(py[0], py[1]);
            double lx = fmin(px[0], px[1]), ly = fmin(py[0], py[1]);
            char a[64], b[64], cc[64], d[64], out[196];
            ndb740_num(hx, a, sizeof a); ndb740_num(hy, b, sizeof b);
            ndb740_num(lx, cc, sizeof cc); ndb740_num(ly, d, sizeof d);
            snprintf(out, sizeof out, "(%s,%s),(%s,%s)", a, b, cc, d);
            return ndb740_strdup_p(out);
        }
        char out[196];
        int o = snprintf(out, sizeof out, "[");
        for (int i = 0; i < 2; i++) {
            char a[64], b[64];
            ndb740_num(px[i], a, sizeof a); ndb740_num(py[i], b, sizeof b);
            o += snprintf(out + o, sizeof(out) - o, "%s(%s,%s)", i ? "," : "", a, b);
        }
        snprintf(out + o, sizeof(out) - o, "]");
        return ndb740_strdup_p(out);
    }
    /* path open '[' / closed '(' — internal-ref: ::path behoudt de input-vorm
     * ('((0,0),..)' blijft closed; polygon is per definitie closed). */
    int closed = (which == N740_POLY) ? 1 : 0;
    if (which == N740_PATH_O && n > 0 && s[0] == '(') closed = 1;
    char out[1024];
    int o = snprintf(out, sizeof out, closed ? "(" : "[");
    for (int i = 0; i < c; i++) {
        char a[64], b[64];
        ndb740_num(px[i], a, sizeof a); ndb740_num(py[i], b, sizeof b);
        o += snprintf(out + o, sizeof(out) - o, "%s(%s,%s)", i ? "," : "", a, b);
        if ((size_t)o >= sizeof(out) - 8) return -1;
    }
    snprintf(out + o, sizeof(out) - o, closed ? ")" : "]");
    return ndb740_strdup_p(out);
}

/* parse "{A,B,C}" -> bits A/B/C via out-pointers (static) */
static int ndb740_parse_abc(const char* s, int64_t n, double* A, double* B, double* C) {
    if (!s || n < 7 || s[0] != '{' || s[n-1] != '}') return -1;
    char buf[192];
    int64_t bl = n - 2;
    if (bl <= 0 || bl >= 190) return -1;
    memcpy(buf, s + 1, (size_t)bl); buf[bl] = 0;
    double v[3]; int cnt = 0;
    char* sv = NULL; char* tok = strtok_r(buf, ",", &sv);
    while (tok && cnt < 3) {
        char* e = NULL;
        v[cnt] = strtod(tok, &e);
        if (e == tok || *e != 0) return -1;
        cnt++; tok = strtok_r(NULL, ",", &sv);
    }
    if (cnt != 3 || tok) return -1;
    *A = v[0]; *B = v[1]; *C = v[2];
    return 0;
}

/* afstand geo-vorm <-> punt: vorm-links classificeren */
int64_t ndb740_dist_to_pt(int64_t lsptr, int64_t ln, int64_t pxb, int64_t pyb) {
    const char* s = (const char*)(intptr_t)lsptr;
    if (!s) return 0;
    double Px = ndb740_b2d(pxb), Py = ndb740_b2d(pyb);
    double px[16], py[16];
    switch (ndb740_classify(lsptr, ln)) {
        case N740_POINT: {
            if (ndb740_parse_pts(s, ln, px, py) != 1) return -1;
            return ndb740_d2b(hypot(px[0] - Px, py[0] - Py));
        }
        case N740_LINE: {
            double A, B, C;
            if (ndb740_parse_abc(s, ln, &A, &B, &C) != 0) return -1;
            /* PG-pad: line_closept-projectie + dist_pp-hypot (orakel geeft
             * 0.7071067811865476 i.p.v. de directe |num|/sqrt-deling ...75) */
            double den = A * A + B * B;
            if (den == 0.0) return ndb740_d2b(fabs(A * Px + B * Py + C));
            double t = -(A * Px + B * Py + C) / den;
            double cx = Px + A * t, cy = Py + B * t;
            return ndb740_d2b(hypot(Px - cx, Py - cy));
        }
        default: {
            /* lseg (2 punten) / path open-closed (segmenten, closed ook
             * sluitend) / polygon / box: min punt-segment-afstand;
             * box: binnen -> 0 */
            int c = ndb740_parse_pts(s, ln, px, py);
            if (c < 1) return -1;
            if (ndb740_classify(lsptr, ln) == N740_BOX) {
                double hx = fmax(px[0], px[1]), hy = fmax(py[0], py[1]);
                double lx = fmin(px[0], px[1]), ly = fmin(py[0], py[1]);
                double dx = fmax(fmax(lx - Px, 0.0), Px - hx);
                double dy = fmax(fmax(ly - Py, 0.0), Py - hy);
                return ndb740_d2b(hypot(dx, dy));
            }
            int closed = (ndb740_classify(lsptr, ln) != N740_PATH_O &&
                          ndb740_classify(lsptr, ln) != N740_LSEG);
            double best = 1e308;
            int segs = closed ? c : c - 1;
            for (int i = 0; i < segs; i++) {
                int j = (i + 1) % c;
                double dx = px[j] - px[i], dy = py[j] - py[i];
                double l2 = dx * dx + dy * dy, d;
                if (l2 == 0.0) d = hypot(Px - px[i], Py - py[i]);
                else {
                    double t = ((Px - px[i]) * dx + (Py - py[i]) * dy) / l2;
                    if (t < 0) t = 0; if (t > 1) t = 1;
                    d = hypot(Px - (px[i] + t * dx), Py - (py[i] + t * dy));
                }
                if (d < best) best = d;
            }
            return ndb740_d2b(best);
        }
    }
}

/* point <-> point afstand via constructor-bits */
int64_t ndb740_dist_pp(int64_t axb, int64_t ayb, int64_t bxb, int64_t byb) {
    return ndb740_d2b(hypot(ndb740_b2d(axb) - ndb740_b2d(bxb),
                            ndb740_b2d(ayb) - ndb740_b2d(byb)));
}

/* area: alléén box/circle (PG-pariteit); -2 = fn-not-exist-signaal */
int64_t ndb740_area(int64_t sptr, int64_t n) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s) return 0;
    int64_t k = ndb740_classify(sptr, n);
    if (k == N740_BOX) {
        double px[16], py[16];
        if (ndb740_parse_pts(s, n, px, py) != 2) return -1;
        return ndb740_d2b(fabs(px[0] - px[1]) * fabs(py[0] - py[1]));
    }
    if (k == N740_CIRCLE) {
        double x, y, r;
        if (s[0] != '<' || s[n-1] != '>') return -1;
        int64_t nx = ndb740_scan_pt(s, n, 1, &x, &y);
        if (nx < 0 || nx >= n || s[nx] != ',') return -1;
        char buf[64];
        int64_t rl = n - nx - 2;
        if (rl <= 0 || rl >= 60) return -1;
        memcpy(buf, s + nx + 1, (size_t)rl); buf[rl] = 0;
        r = strtod(buf, NULL);
        return ndb740_d2b(M_PI * r * r);
    }
    return -2;  /* executor bouwt 42883 "function area(<naam>) does not exist" */
}

/* center: alléén box/circle (PG-pariteit); -2 = fn-not-exist */
int64_t ndb740_center(int64_t sptr, int64_t n) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s) return 0;
    int64_t k = ndb740_classify(sptr, n);
    double cx = 0, cy = 0;
    if (k == N740_BOX) {
        double px[16], py[16];
        if (ndb740_parse_pts(s, n, px, py) != 2) return -1;
        cx = (fmax(px[0], px[1]) + fmin(px[0], px[1])) / 2.0;
        cy = (fmax(py[0], py[1]) + fmin(py[0], py[1])) / 2.0;
    } else if (k == N740_CIRCLE) {
        double x, y;
        int64_t nx = ndb740_scan_pt(s, n, 1, &x, &y);
        if (nx < 0) return -1;
        cx = x; cy = y;
    } else return -2;
    char a[64], b[64], out[132];
    ndb740_num(cx, a, sizeof a); ndb740_num(cy, b, sizeof b);
    snprintf(out, sizeof out, "(%s,%s)", a, b);
    return ndb740_strdup_p(out);
}

/* npoints: path/polygon -> count */
int64_t ndb740_npoints(int64_t sptr, int64_t n) {
    double px[16], py[16];
    const char* s = (const char*)(intptr_t)sptr;
    if (!s) return 0;
    int c = ndb740_parse_pts(s, n, px, py);
    return (c >= 1) ? c : -1;
}

/* isopen: '[' -> 1, '(' -> 0 */
int64_t ndb740_isopen(int64_t sptr, int64_t n) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s || n < 1) return -1;
    if (s[0] == '[') return 1;
    if (s[0] == '(') return 0;
    return -1;
}

/* isclosed: inverse van isopen */
int64_t ndb740_isclosed(int64_t sptr, int64_t n) {
    int64_t o = ndb740_isopen(sptr, n);
    if (o < 0) return -1;
    return (o == 0) ? 1 : 0;
}

/* polygon/circle @> point; -2 = niet-ondersteund (executor 42883) */
int64_t ndb740_contains_pt(int64_t sptr, int64_t n, int64_t pxb, int64_t pyb) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s) return 0;
    double Px = ndb740_b2d(pxb), Py = ndb740_b2d(pyb);
    int64_t k = ndb740_classify(sptr, n);
    if (k == N740_CIRCLE) {
        double x, y;
        int64_t nx = ndb740_scan_pt(s, n, 1, &x, &y);
        if (nx < 0 || nx >= n || s[nx] != ',') return -1;
        char buf[64];
        int64_t rl = n - nx - 2;
        if (rl <= 0 || rl >= 60) return -1;
        memcpy(buf, s + nx + 1, (size_t)rl); buf[rl] = 0;
        double r = strtod(buf, NULL);
        double d2 = (Px - x) * (Px - x) + (Py - y) * (Py - y);
        return (d2 <= r * r) ? 1 : 0;
    }
    if (k == N740_POLY || k == N740_BOX) {
        double px[16], py[16];
        int c = ndb740_parse_pts(s, n, px, py);
        if (k == N740_BOX) {
            if (c != 2) return -1;
            double hx = fmax(px[0], px[1]), hy = fmax(py[0], py[1]);
            double lx = fmin(px[0], px[1]), ly = fmin(py[0], py[1]);
            return (Px >= lx && Px <= hx && Py >= ly && Py <= hy) ? 1 : 0;
        }
        if (c < 3) return -1;
        int inside = 0;
        for (int i = 0, j = c - 1; i < c; j = i++) {
            if (((py[i] > Py) != (py[j] > Py)) &&
                (Px < (px[j] - px[i]) * (Py - py[i]) / (py[j] - py[i]) + px[i]))
                inside = !inside;
        }
        return inside;
    }
    return -2;
}

/* box&&box / circle&&circle overlap; -2 = niet-ondersteund */
int64_t ndb740_overlap(int64_t aptr, int64_t an, int64_t bptr, int64_t bn) {
    const char* a = (const char*)(intptr_t)aptr;
    const char* b = (const char*)(intptr_t)bptr;
    if (!a || !b) return 0;
    int64_t ka = ndb740_classify(aptr, an);
    int64_t kb = ndb740_classify(bptr, bn);
    if (ka == N740_BOX && kb == N740_BOX) {
        double px[16], py[16];
        if (ndb740_parse_pts(a, an, px, py) != 2) return -1;
        double alox = fmin(px[0], px[1]), ahix = fmax(px[0], px[1]);
        double aloy = fmin(py[0], py[1]), ahiy = fmax(py[0], py[1]);
        if (ndb740_parse_pts(b, bn, px, py) != 2) return -1;
        double blox = fmin(px[0], px[1]), bhix = fmax(px[0], px[1]);
        double bloy = fmin(py[0], py[1]), bhiy = fmax(py[0], py[1]);
        if (alox > bhix || blox > ahix) return 0;
        if (aloy > bhiy || bloy > ahiy) return 0;
        return 1;
    }
    if (ka == N740_CIRCLE && kb == N740_CIRCLE) {
        double ax, ay, bx, by;
        int64_t na = ndb740_scan_pt(a, an, 1, &ax, &ay);
        int64_t nb = ndb740_scan_pt(b, bn, 1, &bx, &by);
        if (na < 0 || nb < 0 || a[na] != ',' || b[nb] != ',') return -1;
        char bufa[64], bufb[64];
        int64_t ra_l = an - na - 2, rb_l = bn - nb - 2;
        if (ra_l <= 0 || ra_l >= 60 || rb_l <= 0 || rb_l >= 60) return -1;
        memcpy(bufa, a + na + 1, (size_t)ra_l); bufa[ra_l] = 0;
        memcpy(bufb, b + nb + 1, (size_t)rb_l); bufb[rb_l] = 0;
        double ra = strtod(bufa, NULL), rb = strtod(bufb, NULL);
        double d2 = (ax - bx) * (ax - bx) + (ay - by) * (ay - by);
        double sr = ra + rb;
        return (d2 <= sr * sr) ? 1 : 0;
    }
    return -2;
}

/* = alléén voor box (PG-pariteit): geometrisch gelijk via canonical vorm.
 * -2 = operator-not-exist-signaal. */
int64_t ndb740_geo_eq(int64_t aptr, int64_t an, int64_t bptr, int64_t bn) {
    const char* a = (const char*)(intptr_t)aptr;
    const char* b = (const char*)(intptr_t)bptr;
    if (!a || !b) return 0;
    int64_t ka = ndb740_classify(aptr, an);
    int64_t kb = ndb740_classify(bptr, bn);
    if (ka == N740_BOX && kb == N740_BOX) {
        double px[16], py[16];
        if (ndb740_parse_pts(a, an, px, py) != 2) return -1;
        double ahx = fmax(px[0], px[1]), ahy = fmax(py[0], py[1]);
        double alx = fmin(px[0], px[1]), aly = fmin(py[0], py[1]);
        if (ndb740_parse_pts(b, bn, px, py) != 2) return -1;
        double bhx = fmax(px[0], px[1]), bhy = fmax(py[0], py[1]);
        double blx = fmin(px[0], px[1]), bly = fmin(py[0], py[1]);
        return (ahx == bhx && ahy == bhy && alx == blx && aly == bly) ? 1 : 0;
    }
    return -2;
}

/* radius/diameter: circle-vorm -> bits; -1 syntax; -2 not-circle */
static int ndb740_circle_r(int64_t sptr, int64_t n, double* r_out) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s || n < 7 || s[0] != '<' || s[n-1] != '>') return -2;
    double x, y;
    int64_t nx = ndb740_scan_pt(s, n, 1, &x, &y);
    if (nx < 0 || nx >= n || s[nx] != ',') return -1;
    char buf[64];
    int64_t rl = n - nx - 2;
    if (rl <= 0 || rl >= 60) return -1;
    memcpy(buf, s + nx + 1, (size_t)rl); buf[rl] = 0;
    char* e = NULL;
    *r_out = strtod(buf, &e);
    if (e == buf || *e != 0) return -1;
    return 0;
}
int64_t ndb740_radius(int64_t sptr, int64_t n) {
    double r;
    int rc = ndb740_circle_r(sptr, n, &r);
    if (rc != 0) return rc == -2 ? -2 : -1;
    return ndb740_d2b(r);
}
int64_t ndb740_diameter(int64_t sptr, int64_t n) {
    double r;
    int rc = ndb740_circle_r(sptr, n, &r);
    if (rc != 0) return rc == -2 ? -2 : -1;
    return ndb740_d2b(2.0 * r);
}


/* ---------- internal-ref string-protocol wrappers (executor-dispatch) ---------- */

/* point(x-bits, y-bits) -> "(x,y)" */
int64_t ndb740_point_from_bits740(int64_t xb, int64_t yb) {
    double x = ndb740_b2d(xb), y = ndb740_b2d(yb);
    char a[64], b[64], out[132];
    ndb740_num(x, a, sizeof a); ndb740_num(y, b, sizeof b);
    snprintf(out, sizeof out, "(%s,%s)", a, b);
    return ndb740_strdup_p(out);
}

/* line/lseg/box(p1-str, p2-str) — parse beide, render canoniek */
int64_t ndb740_line_from_strs740(int64_t s1, int64_t n1, int64_t s2, int64_t n2) {
    double x1, y1, x2, y2;
    if (ndb740_scan_pt((const char*)(intptr_t)s1, n1, 0, &x1, &y1) < 0) return 0;
    if (ndb740_scan_pt((const char*)(intptr_t)s2, n2, 0, &x2, &y2) < 0) return 0;
    return ndb740_line_from_pts(ndb740_d2b(x1), ndb740_d2b(y1), ndb740_d2b(x2), ndb740_d2b(y2));
}
int64_t ndb740_lseg_from_strs740(int64_t s1, int64_t n1, int64_t s2, int64_t n2) {
    double x1, y1, x2, y2;
    if (ndb740_scan_pt((const char*)(intptr_t)s1, n1, 0, &x1, &y1) < 0) return 0;
    if (ndb740_scan_pt((const char*)(intptr_t)s2, n2, 0, &x2, &y2) < 0) return 0;
    return ndb740_lseg_from_pts(ndb740_d2b(x1), ndb740_d2b(y1), ndb740_d2b(x2), ndb740_d2b(y2));
}
int64_t ndb740_box_from_strs740(int64_t s1, int64_t n1, int64_t s2, int64_t n2) {
    double x1, y1, x2, y2;
    if (ndb740_scan_pt((const char*)(intptr_t)s1, n1, 0, &x1, &y1) < 0) return 0;
    if (ndb740_scan_pt((const char*)(intptr_t)s2, n2, 0, &x2, &y2) < 0) return 0;
    return ndb740_box_from_pts(ndb740_d2b(x1), ndb740_d2b(y1), ndb740_d2b(x2), ndb740_d2b(y2));
}
int64_t ndb740_circle_from_str_r740(int64_t s, int64_t n, int64_t rb) {
    double x, y;
    if (ndb740_scan_pt((const char*)(intptr_t)s, n, 0, &x, &y) < 0) return 0;
    return ndb740_circle_from_pt_r(ndb740_d2b(x), ndb740_d2b(y), rb);
}

/* <-> generiek (TK_OP_GEO_DISTANCE740): afstand tussen twee geo-vormen.
 * Rechts punt: alle vormen; point<->point; anders symmetrisch via
 * dist_to_pt-omkering. -1 = parse-fout; -2 = onbekende combinatie
 * (executor zet g_geo740_err -> 42883). */
int64_t ndb740_dist740(int64_t ls, int64_t ln, int64_t rs, int64_t rn) {
    int64_t kl = ndb740_classify(ls, ln);
    int64_t kr = ndb740_classify(rs, rn);
    if (kl == 0 || kr == 0) return -2;
    if (kr == N740_POINT) {
        double px[16], py[16];
        if (ndb740_parse_pts((const char*)(intptr_t)rs, rn, px, py) != 1) return -1;
        return ndb740_dist_to_pt(ls, ln, ndb740_d2b(px[0]), ndb740_d2b(py[0]));
    }
    if (kl == N740_POINT) {
        double px[16], py[16];
        if (ndb740_parse_pts((const char*)(intptr_t)ls, ln, px, py) != 1) return -1;
        return ndb740_dist_to_pt(rs, rn, ndb740_d2b(px[0]), ndb740_d2b(py[0]));
    }
    /* beide geen punt: box<->box / circle<->circle / gelijksoortig —
     * punt-naar-vorm minimum over alle hoekpunten (r287-domein dekt
     * dit niet; -2 laat PG 42883 geven i.p.v. stil gedoe). */
    return -2;
}

/* geo @> point — string-protocol (links vorm, rechts point) */
int64_t ndb740_contains740(int64_t sp, int64_t n, int64_t ptp, int64_t ptn) {
    double x, y;
    if (ndb740_scan_pt((const char*)(intptr_t)ptp, ptn, 0, &x, &y) < 0) return -2;
    return ndb740_contains_pt(sp, n, ndb740_d2b(x), ndb740_d2b(y));
}


/* ========================================
 * internal-ref: array_agg-familie — array_out-tekst scan + subscript.
 * Presentatie-model: arrays zijn NUL-terminated PG array_out-tekst
 * ('{1,2,3}' / '{a,"x y"}', internal-ref/763-patroon). Deze helpers parsen
 * die tekst terug voor subscript (arr[i]) en cardinality/array_length.
 * ABI: int64-slotwaarden (pointers als int64), internal-ref-regel.
 * ======================================== */

/* aantal elementen in array_out-tekst; -1 = geen array. */
int64_t ndb697_count(const char* s) {
    if (s == NULL) return -1;
    if (s[0] != '{') return -1;
    const char* p = s + 1;
    if (p[0] == '}') return 0;
    int64_t n = 1;
    while (p[0] != 0) {
        if (p[0] == '"') { p++; while (p[0] != '"' && p[0] != 0) { if (p[0]=='\\'&&p[1]!=0) p++; p++; } if (p[0]=='"') p++; continue; }
        if (p[0] == ',') n++;
        if (p[0] == '}') return n;
        p++;
    }
    return n;
}

/* internal-ref: cardinality over ALLE dimensies (PG-semantiek: "total number
 * of elements across all dimensions"). ndb697_count hierboven stopt op
 * de EERSTE '}' en telt dus alleen de buitenste dimensie — correct voor
 * array_length(a,1) maar stil-fout voor cardinality(ARRAY[[1,2],[3,4]])
 * (2 i.p.v. 4, sweep r332 internal-ref). Deze helper telt leaf-elementen:
 * quoted strings (met , { } \\ erin) en kale tokens; sub-arrays zelf
 * tellen NIET, alleen hun elementen. '{{}}' -> 0, '{}' -> 0,
 * NULL-leafs tellen mee (PG). */
int64_t ndb861_cardinality(const char* s) {
    if (s == NULL) return -1;
    if (s[0] != '{') return -1;
    const char* p = s + 1;
    if (p[0] == '}') return 0;
    int64_t n = 0;
    int64_t run = 0; /* lengte van het huidige kale token */
    while (p[0] != 0) {
        char c = p[0];
        if (c == '"') {
            n++; /* quoted leaf = 1 element, inhoud onbelangrijk */
            p++;
            while (p[0] != '"' && p[0] != 0) { if (p[0]=='\\' && p[1]!=0) p++; p++; }
            if (p[0]=='"') p++;
            run = 0;
            continue;
        }
        if (c == '{') { run = 0; p++; continue; }
        if (c == ',' || c == '}') {
            if (run > 0) { n++; run = 0; }
            p++;
            continue;
        }
        run++;
        p++;
    }
    if (run > 0) n++; /* onafgesloten staart (verdedigend) */
    return n;
}

/* subscript inclusief NULL-markering: *is_null uit op de NC-&var-out-param. */
int64_t ndb697_sub_ex(const char* s, int64_t idx, int64_t* is_null) {
    *is_null = 0;
    if (s == NULL) { *is_null = 1; return 0; }
    if (s[0] != '{') { *is_null = 1; return 0; }
    if (idx < 1) { *is_null = 1; return 0; }
    int64_t elem = 1;
    const char* p = s + 1;
    while (1) {
        if (elem == idx) {
            if (p[0] == '"') {
                char buf[256];
                int64_t bl = 0;
                p++;
                while (p[0] != '"' && p[0] != 0 && bl < 255) {
                    if (p[0] == '\\' && p[1] != 0) p++;
                    buf[bl++] = p[0];
                    p++;
                }
                buf[bl] = 0;
                return (int64_t)(intptr_t)string_dup_len((int64_t)(intptr_t)buf, bl);
            }
            const char* st = p;
            while (p[0] != ',' && p[0] != '}' && p[0] != 0) p++;
            int64_t l = p - st;
            if (l == 4 && strncmp(st, "NULL", 4) == 0) { *is_null = 1; return 0; }
            if (l == 0) { *is_null = 1; return 0; }
            return (int64_t)(intptr_t)string_dup_len((int64_t)(intptr_t)st, l);
        }
        if (p[0] == '"') { p++; while (p[0] != '"' && p[0] != 0) { if (p[0]=='\\'&&p[1]!=0) p++; p++; } if (p[0]=='"') p++; continue; }
        while (p[0] != ',' && p[0] != '}' && p[0] != 0) p++;
        if (p[0] == ',') { elem++; p++; continue; }
        break;
    }
    *is_null = 1;
    return 0;
}

/* internal-ref r2: subscript met INT-element — parse het element-tekstje
 * meteen naar int64 (anders levert de slot een tekst-pointer die de
 * int-getypeerde projectie als ruwe pointer over de wire gooit). */
int64_t ndb697_sub_int(const char* s, int64_t idx, int64_t* is_null) {
    int64_t sv = ndb697_sub_ex(s, idx, is_null);
    if (*is_null == 1 || sv == 0) return 0;
    const char* p = (const char*)(intptr_t)sv;
    int64_t sign = 1, v = 0;
    if (*p == '-') { sign = -1; p++; }
    else if (*p == '+') { p++; }
    while (*p >= '0' && *p <= '9') { v = v * 10 + (*p - '0'); p++; }
    return sign * v;
}

/* internal-ref r2: subscript met REAL-element — strtod + f64-bits in het
 * slot (NC-f64-conventie; zie ndb_i64_to_f64). */
int64_t ndb697_sub_real(const char* s, int64_t idx, int64_t* is_null) {
    int64_t sv = ndb697_sub_ex(s, idx, is_null);
    if (*is_null == 1 || sv == 0) return 0;
    const char* p = (const char*)(intptr_t)sv;
    double d = strtod(p, NULL);
    union { double d; int64_t b; } u;
    u.d = d;
    return u.b;
}

/* === internal-ref: array-slice [l:u] op array_out-tekst ===
 * PG-semantiek (orakel PG18.1 :54330, 24sep):
 *   - bounds clampen: lo<1 -> 1, hi>n -> n; lo>hi -> lege array '{}'
 *   - open bounds (sentinel ±1e18) -> 1 resp. n
 *   - NULL-array -> NULL (caller bewaakt arg1==0)
 *   - niet-array tekst (s[0] != '{') -> NULL (render-contract)
 * Retourneert verse heap-tekst '{...}' (string_dup_len-contract);
 * 0 = NULL-resultaat voor de evaluator. Quoted elementen blijven
 * byte-exact gekopieerd (quoted-element-scanner van ndb697_sub_ex,
 * zelfde loopvorm). */
int64_t ndb1104_slice(const char* s, int64_t lo, int64_t hi) {
    if (s == NULL || s[0] != '{') return 0;
    int64_t OPEN_LO = -1000000000000000000LL;
    int64_t OPEN_HI = 1000000000000000000LL;
    if (lo == OPEN_LO) lo = 1;
    if (hi == OPEN_HI) hi = INT64_MAX/4;
    if (lo < 1) lo = 1;
    if (lo > hi) { return string_dup_len((int64_t)(intptr_t)"{}", 2); }
    /* tel elementen + vind offsets (dim-1 scanner, quoted-aware) */
    int64_t n = ndb697_count(s);
    if (n < 0) return 0;
    if (hi > n) hi = n;
    if (lo > n) { return string_dup_len((int64_t)(intptr_t)"{}", 2); }
    /* wandel naar element lo-1..hi-1 en kopieer bytes inclusief quotes */
    const char* p = s + 1;
    int64_t elem = 1;
    const char* start = NULL;
    int64_t outlen = 0;
    /* eerste overslag tot element lo */
    while (elem < lo) {
        if (p[0] == '"') { p++; while (p[0] != '"' && p[0] != 0) { if (p[0]=='\\'&&p[1]!=0) p++; p++; } if (p[0]=='"') p++; }
        else { while (p[0] != ',' && p[0] != '}' && p[0] != 0) p++; }
        if (p[0] == ',') { elem++; p++; }
        else break;
    }
    start = p;
    /* tweede wandeling tot element hi einde — p eindigt op de komma
     * vóór element hi+1 (of op '}'), NOOIT er voorbij: trailing-komma-
     * bug '{10,}' bij [1:2] zat hier (elem==hi-stap at de komma nog) */
    while (1) {
        if (p[0] == '"') { p++; while (p[0] != '"' && p[0] != 0) { if (p[0]=='\\'&&p[1]!=0) p++; p++; } if (p[0]=='"') p++; }
        else { while (p[0] != ',' && p[0] != '}' && p[0] != 0) p++; }
        if (elem == hi) break;
        if (p[0] == ',') { elem++; p++; continue; }
        break;  /* '}' of NUL vóór hi — clamp */
    }
    outlen = p - start;
    /* bouw '{' + segment + '}' */
    int64_t tot = outlen + 2;
    int64_t buf = noodle_alloc(tot + 1);
    if (buf == 0) return 0;
    char* dst = (char*)(intptr_t)buf;
    dst[0] = '{';
    int64_t i = 0;
    while (i < outlen) { dst[1 + i] = start[i]; i++; }
    dst[tot - 1] = '}';
    dst[tot] = 0;
    return buf;
}

/* === internal-ref: generieke array-subscript-keten (PG 18.1 :54330, 24sep) ===
 * Eén pass over array_out-tekst voor de hele keten A[i1][i2]..[iN].
 * Input: idx[] = 1-based indices (*NA* lower/upper-paren; index i is
 * hier gewoon [1,i]), sl_lo/sl_hi = slice-bounds per positie, sl_on =
 * slice-marker per positie (0 = kale index, 1 = [lo:hi], 2 = open
 * [lo:], 3 = open [:hi], 4 = open [:]); ns = ketenlengte.
 * Semantiek (orakelkaart 24sep, A=ARRAY[[10,20],[30,40]], 2-dim):
 *  1. Pure index-keten, ns == ndims    -> coördinaat-blad: [1][2]=20.
 *     ns < ndims -> NULL ([1] op 2-dim); ns > ndims -> NULL
 *     ([1][2][3]); idx<1 of > dim-lengte -> NULL.
 *  2. Eén slice ergens -> array-resultaat. Per dim d (van buiten naar
 *     binnen): effectieve range [lo_d, hi_d]: slice [l:u] clamped;
 *     open vormen -> [1,n]/[l,n]/[1,u]; kale index i in een keten mét
 *     slice -> [1,i] (PREFIX, orakel: [1:1][2]=>{{10,20}},
 *     [1:2][1]=>{{10},{30}}); dims vóór de eerste slice MOETEN kale
 *     index zijn (PG 42883 bij [l:u][i]) — hier onbereikbaar: de
 *     parser bouwt slice-ketens zonder leading kale index.
 *     Ontbrekende achter-dims -> volledige range [1,n].
 *     Resultaat-dims = ndims - (aantal niet-open gespecificeerde
 *     dims vóór het blad) — praktisch: 1 + (aantal dims ná de laaste
 *     gespecificeerde), minimaal 1 (orakel: [1][1:2] = {10,20} is
 *     1-dim; [1:1][2] = {{10,20}} is 2-dim). Uiteindelijk bouwt de
 *     tekst-rendering dit automatisch correct: zie ndb1108_range_out.
 *  3. ns > ndims in slice-modus -> lege array '{}' (orakel:
 *     (ARRAY[10,20,30])[1:2][1] = leeg). */
/* cursor op element e (1-based) van niveau p; retourneert pointer op
 * element-start; quoted- en geneste-aware; 0 = OOB. */
static const char* ndb1108_goto_elem(const char* p, int64_t want, int64_t* oob) {
    *oob = 0;
    if (p[0] != '{') { *oob = 1; return NULL; }
    if (want < 1) { *oob = 1; return NULL; }
    const char* q = p + 1;
    int64_t elem = 1;
    while (elem < want) {
        if (q[0] == 0) { *oob = 1; return NULL; }
        if (q[0] == '"') {
            q++;
            while (q[0] != '"' && q[0] != 0) { if (q[0]=='\\'&&q[1]!=0) q++; q++; }
            if (q[0] == '"') q++;
        } else if (q[0] == '{') {
            int64_t dep = 1;
            q++;
            while (q[0] != 0 && dep > 0) {
                if (q[0] == '"') { q++; while (q[0] != '"' && q[0] != 0) { if (q[0]=='\\'&&q[1]!=0) q++; q++; } if (q[0]=='"') q++; continue; }
                if (q[0] == '{') dep++;
                else if (q[0] == '}') dep--;
                q++;
            }
        } else {
            while (q[0] != ',' && q[0] != '}' && q[0] != 0) q++;
        }
        if (q[0] == ',') { elem++; q++; }
        else break;
    }
    if (elem != want) { *oob = 1; return NULL; }
    return q;
}

/* kopieer element (leaf-token of {..}-blok) vanaf st; retourneert
 * verse heap-tekst (string_dup_len-contract) of 0 bij leeg. */
static int64_t ndb1108_copy_elem(const char* st) {
    if (st == NULL) return 0;
    const char* q = st;
    if (q[0] == '{') {
        int64_t dep = 1;
        q++;
        while (q[0] != 0 && dep > 0) {
            if (q[0] == '"') { q++; while (q[0] != '"' && q[0] != 0) { if (q[0]=='\\'&&q[1]!=0) q++; q++; } if (q[0]=='"') q++; continue; }
            if (q[0] == '{') dep++;
            else if (q[0] == '}') dep--;
            q++;
        }
    } else {
        while (q[0] != ',' && q[0] != '}' && q[0] != 0) q++;
    }
    int64_t l = q - st;
    if (l == 0) return 0;
    return string_dup_len((int64_t)(intptr_t)st, l);
}

/* is dit element een sub-array ({...})? */
static int64_t ndb1108_elem_is_sub(const char* st) {
    return (st != NULL && st[0] == '{') ? 1 : 0;
}

/* HOOFD-ENTRY: evalueer de keten. Retourneert int64:
 *   -1 = NULL-resultaat (*is_null blijft aan de caller)
 *   -2 = fout (defensief, behandel als NULL)
 *   anders: heap-pointer naar tekst (leaf-token of {..}-array). */
int64_t ndb1108_chain(const char* s, const int64_t* idx, const int64_t* sl_lo,
                      const int64_t* sl_hi, const int64_t* sl_on, int64_t ns,
                      int64_t* is_null) {
    *is_null = 0;
    if (s == NULL || s[0] != '{' || ns < 1) { *is_null = 1; return 0; }
    int64_t has_slice = 0;
    int64_t k;
    for (k = 0; k < ns; k++) if (sl_on[k] != 0) { has_slice = 1; break; }

    /* -- pure index-keten: coördinaatwandeling -- */
    if (has_slice == 0) {
        const char* p = s;
        int64_t d = 0;
        while (d < ns) {
            int64_t oob = 0;
            const char* e = ndb1108_goto_elem(p, idx[d], &oob);
            if (oob == 1 || e == NULL) { *is_null = 1; return 0; }
            if (d + 1 == ns) {
                /* blad: sub-array hier = keten te kort -> NULL */
                if (e[0] == '{') { *is_null = 1; return 0; }
                int64_t r = ndb1108_copy_elem(e);
                if (r == 0) { *is_null = 1; return 0; }
                return r;
            }
            if (e[0] != '{') { *is_null = 1; return 0; } /* keten te lang */
            p = e;
            d++;
        }
        *is_null = 1; return 0;
    }

    /* -- slice-keten: per-dim range selectie --
     * rd[k]: lo/hi effectief per dimensie k (0-based over de KETEN).
     * rs[k]: 0 = volledig (open), 1 = bereikt. */
    int64_t rd_lo[16];
    int64_t rd_hi[16];
    int64_t rd_sel[16];   /* 0 = niet-gespecificeerd (volledig), 1 = range */
    int64_t nd_spec = 0;  /* aantal gespecificeerde dims */
    int64_t OPEN_LO = -1000000000000000000LL;
    int64_t OPEN_HI = 1000000000000000000LL;
    for (k = 0; k < ns && k < 16; k++) {
        if (sl_on[k] == 0) {
            /* kale index in slice-keten -> prefix [1,i] */
            rd_lo[k] = 1;
            rd_hi[k] = idx[k];
            rd_sel[k] = 1;
            nd_spec++;
        } else {
            rd_lo[k] = sl_lo[k];
            rd_hi[k] = sl_hi[k];
            rd_sel[k] = 1;
            nd_spec++;
        }
    }
    /* internal-ref lege-prepass (orakel 24sep): Eén lege range of over-
     * specificatie elders maakt het HELE resultaat leeg — '[]' op de
     * wire, array-dims blijven bestaan ('{{}}' bij 2-dim leeg,
     * '{}' bij 1-dim leeg; vgl. PG array_dims van lege slices):
     *   - index i<=0 in slice-context -> leeg ([1:2][0] = leeg)
     *   - slice lo>hi (na open-normalisatie) -> leeg ([2:1], [1:1][2:1])
     *   - ns > ndims (over-spec) -> leeg ((ARRAY[10,20,30])[1:2][1])
     * Het resultaat behoudt ndims - ns + 1 accolade-paren. */
    int64_t ndims1108 = 1;
    {
        const char* q0 = s;
        while (q0[0] == '{') { ndims1108++; q0++; }
        ndims1108--;  /* aantal opeenvolgende '{' = dimensies */
    }
    int64_t empty1108 = 0;
    for (k = 0; k < ns && k < 16; k++) {
        int64_t elo = rd_lo[k];
        int64_t ehi = rd_hi[k];
        if (elo == OPEN_LO || elo < 1) elo = 1;
        if (sl_on[k] == 0) {
            /* kale index: prefix [1,i]; i<=0 -> leeg */
            if (rd_hi[k] < 1) { empty1108 = 1; break; }
        } else {
            if (ehi == OPEN_HI) ehi = INT64_MAX / 4;
            if (elo > ehi) { empty1108 = 1; break; }
        }
    }
    if (ns > ndims1108) empty1108 = 1;
    if (empty1108 == 1) {
        /* leeg resultaat met resterende accolade-diepte:
         * ndims - 1 opeenvolgende lege sub-arrays. */
        int64_t depth_empty = ndims1108 - 1;
        if (depth_empty < 0) depth_empty = 0;
        if (depth_empty == 0) return string_dup_len((int64_t)(intptr_t)"{}", 2);
        int64_t tot = depth_empty * 2 + 2;
        int64_t buf = noodle_alloc(tot + 1);
        if (buf == 0) { *is_null = 1; return 0; }
        char* dst = (char*)(intptr_t)buf;
        int64_t w = 0;
        int64_t z;
        for (z = 0; z < depth_empty; z++) { dst[w++] = '{'; }
        for (z = 0; z < depth_empty; z++) { dst[w++] = '}'; }
        dst[w] = 0;
        return buf;
    }
    /* Bouw het resultaat dim-voor-dim: wandel van buiten naar binnen,
     * verzamel per dim de geselecteerde element-teksten. Omdat elke
     * dim tekstueel genest is, doen we recursieve selectie: functie
     * ndb1108_range_out hieronder. */
    extern int64_t ndb1108_range_out(const char* s, const int64_t* rdlo,
                                     const int64_t* rdhi, const int64_t* rdsel,
                                     int64_t depth, int64_t max_depth);
    return ndb1108_range_out(s, rd_lo, rd_hi, rd_sel, 0, ns);
}

/* Recursieve range-selectie: selecteer op niveau `depth` elementen
 * [lo..hi] (rdsel=1) of alles (rdsel=0), plak komma's, wrap in {}.
 * Elementen zijn óf leaf-tekst óf recursief geselecteerde sub-arrays.
 * max_depth = ketenlengte: dims >= max_depth met rdsel=0 -> volledig
 * meekopiëren (byte-exact blok). */
static int64_t ndb1108_range_elem_out(const char* st, const int64_t* rdlo,
                                      const int64_t* rdhi, const int64_t* rdsel,
                                      int64_t depth, int64_t max_depth,
                                      int64_t* is_null);

int64_t ndb1108_range_out(const char* s, const int64_t* rdlo, const int64_t* rdhi,
                          const int64_t* rdsel, int64_t depth, int64_t max_depth) {
    if (s == NULL || s[0] != '{') return 0;
    int64_t isn = 0;
    return ndb1108_range_elem_out(s, rdlo, rdhi, rdsel, depth, max_depth, &isn);
}

static int64_t ndb1108_range_elem_out(const char* st, const int64_t* rdlo,
                                      const int64_t* rdhi, const int64_t* rdsel,
                                      int64_t depth, int64_t max_depth,
                                      int64_t* is_null) {
    *is_null = 0;
    /* niet-gespecificeerde dim (rdsel=0) of voorbij de keten: volledig
     * blok overnemen (inclusief accolades). */
    if (depth >= max_depth || rdsel[depth] == 0) {
        int64_t r = ndb1108_copy_elem(st);
        if (r == 0) { *is_null = 1; return 0; }
        return r;
    }
    int64_t lo = rdlo[depth];
    int64_t hi = rdhi[depth];
    int64_t n = ndb697_count(st);
    if (n < 0) { *is_null = 1; return 0; }
    if (lo < 1) lo = 1;
    if (hi > n) hi = n;
    if (lo > hi) {
        /* lege range -> '{}' op dit niveau (orakel: [2:1] = '{}') */
        return string_dup_len((int64_t)(intptr_t)"{}", 2);
    }
    /* verzamel element-teksten lo..hi */
    int64_t bufs[64];
    int64_t nbuf = 0;
    int64_t e;
    for (e = lo; e <= hi && nbuf < 64; e++) {
        int64_t oob = 0;
        const char* ep = ndb1108_goto_elem(st, e, &oob);
        if (oob == 1 || ep == NULL) break;
        int64_t r;
        if (ep[0] == '{') {
            r = ndb1108_range_elem_out(ep, rdlo, rdhi, rdsel, depth + 1, max_depth, is_null);
            if (*is_null == 1) r = string_dup_len((int64_t)(intptr_t)"{}", 2);
        } else {
            r = ndb1108_copy_elem(ep);
            if (r == 0) { *is_null = 1; return 0; }
        }
        bufs[nbuf++] = r;
    }
    /* join met komma's in {} */
    int64_t tot = 2;
    for (e = 0; e < nbuf; e++) {
        const char* bp = (const char*)(intptr_t)bufs[e];
        while (*bp) { tot++; bp++; }
    }
    tot += (nbuf > 1 ? nbuf - 1 : 0);
    int64_t out = noodle_alloc(tot + 1);
    if (out == 0) { *is_null = 1; return 0; }
    char* dst = (char*)(intptr_t)out;
    int64_t w = 0;
    dst[w++] = '{';
    for (e = 0; e < nbuf; e++) {
        if (e > 0) dst[w++] = ',';
        const char* bp = (const char*)(intptr_t)bufs[e];
        while (*bp) dst[w++] = *bp++;
    }
    dst[w++] = '}';
    dst[w] = 0;
    return out;
}

/* internal-ref: leaf-tekst -> int64 (ndb697_sub_int-contract, zonder de
 * sub_ex-wandeling; keten-resultaat is al het leaf-token). */
int64_t ndb1108_txt_to_i64(const char* p) {
    if (p == NULL) return 0;
    int64_t sign = 1, v = 0;
    if (*p == '-') { sign = -1; p++; }
    else if (*p == '+') { p++; }
    while (*p >= '0' && *p <= '9') { v = v * 10 + (*p - '0'); p++; }
    return sign * v;
}

/* internal-ref: leaf-tekst -> f64-bits in int64-slot (ndb697_sub_real-
 * contract). */
int64_t ndb1108_txt_to_f64bits(const char* p) {
    if (p == NULL) return 0;
    double d = strtod(p, NULL);
    union { double d; int64_t b; } u;
    u.d = d;
    return u.b;
}

/* ======== internal-ref: money/inet/cidr/macaddr/io + xmlcomment + pid ======== */

/* money-parse: '12.50' / '$12.50' / '1,000.00' -> int64 cents.
 * -1 = ongeldig (22P02-klasse). PG accepteert ook ()-negatief en
 * letterlijke cent-notatie; demo-scope = digits/komma's/dollar/punt. */
static int64_t ndb669_money_parse(const char* s, int64_t n) {
    if (!s || n <= 0 || n > 40) return -1;
    int64_t i = 0;
    int neg = 0;
    if (s[0] == '(') { neg = 1; i++; }
    while (i < n && (s[i] == '$' || s[i] == ' ')) i++;
    int64_t whole = 0, frac = 0, fd = 0;
    int seen_dot = 0, seen_digit = 0;
    int round_up870 = 0; /* NOO870R2: half-away-from-zero (orakel:
                          * '12.505'->'12.51', '-12.505'->'-12.51') */
    for (; i < n; i++) {
        char c = s[i];
        if (c >= '0' && c <= '9') {
            seen_digit = 1;
            if (seen_dot) {
                if (fd < 2) { frac = frac * 10 + (c - '0'); fd++; }
                else if (fd == 2 && c >= '5') { round_up870 = 1; fd++; }
                /* verder cijfermateriaal genegeerd */
            } else {
                if (whole > 92000000000000000LL) return -1;
                whole = whole * 10 + (c - '0');
            }
        } else if (c == '.') {
            if (seen_dot) return -1;
            seen_dot = 1;
        } else if (c == ',') {
            /* duizendtal-scheider: alleen tussen digits (PG negeert ze) */
        } else if (c == ')' && i == n - 1 && neg) {
            break;
        } else if (c == '-' && i == 0) {
            /* leidende min: -7.03 en -$12.50 (orakel: beide negatief) */
            neg = 1;
        } else {
            return -1;
        }
    }
    if (!seen_digit) return -1;
    while (fd < 2) { frac *= 10; fd++; }
    int64_t cents = whole * 100 + frac + (round_up870 ? 1 : 0);
    if (neg) cents = -cents;
    return cents;
}

/* money-render: cents -> "$12.50" / "-$3.00" / "$1,000.00" (PG lc_monetary
 * C-locale: $-prefix, komma per 3 digits, altijd 2 decimalen). */
int64_t ndb669_money_txt(int64_t cents) {
    char digits[24];
    int neg = cents < 0;
    uint64_t a = neg ? (uint64_t)(-cents) : (uint64_t)cents;
    int nd = snprintf(digits, sizeof digits, "%llu", (unsigned long long)a);
    if (nd < 1) return 0;
    if (nd < 3) { /* $0.00 / $0.05 — pad naar 2 decimalen */
        int dl0 = nd - 2; /* negatief -> 0 of -1 digits over */
        char out0[16]; int o0 = 0;
        if (neg) out0[o0++] = '-';
        out0[o0++] = '$';
        out0[o0++] = '0';
        out0[o0++] = '.';
        if (nd == 1) { out0[o0++] = '0'; out0[o0++] = digits[0]; }
        else { out0[o0++] = digits[0]; out0[o0++] = digits[1]; }
        out0[o0] = 0;
        return ndb740_strdup_p(out0);
    }
    int dl = nd - 2;
    char out[64]; int ol = 0;
    if (neg) out[ol++] = '-';
    out[ol++] = '$';
    for (int i = 0; i < dl; i++) {
        out[ol++] = digits[i];
        int rem = dl - 1 - i;
        if (rem > 0 && rem % 3 == 0) out[ol++] = ',';
    }
    out[ol++] = '.';
    out[ol++] = digits[dl];
    out[ol++] = digits[dl+1];
    out[ol] = 0;
    return ndb740_strdup_p(out);
}

/* numeric/real f64-bits -> money cents (PG: 12.5::money = $12.50) */
int64_t ndb669_num_to_money(int64_t f64bits) {
    union { double d; int64_t b; } u;
    u.b = f64bits;
    double d = u.d;
    if (d >= 0) return (int64_t)(d * 100.0 + 0.5);
    return (int64_t)(d * 100.0 - 0.5);
}

/* money -> numeric f64-bits (cents/100) voor ::numeric/::real/::float4 */
int64_t ndb669_money_to_num(int64_t cents) {
    union { double d; int64_t b; } u;
    u.d = (double)cents / 100.0;
    return u.b;
}

/* NOO870M: rint op f64-bits -> cents-slot (PG cash_mul_flt8/cash_div_flt8
 * gebruiken rint = round-half-even; orakel: '12.51'*2.5 = $31.28). */
int64_t ndb870_rint_c(int64_t f64bits) {
    union { double d; int64_t b; } u;
    u.b = f64bits;
    return (int64_t)llrint(u.d);
}

/* NOO870M: range-check vóór llrint (PG: "money out of range" 22003;
 * llrint buiten i64 = ongedefinieerd). 1 = buiten int64. */
int64_t ndb870_rint_ovf(int64_t f64bits) {
    union { double d; int64_t b; } u;
    u.b = f64bits;
    double r870 = rint(u.d);
    if (!(r870 >= -9223372036854775808.0 && r870 < 9223372036854775808.0)) return 1;
    return 0;
}

/* IPv4-inet-parse: "a.b.c.d[/m]" -> (bits<<8)|plen in *out; IPv6 valt
 * terug op canonieke tekst-normalisatie (lowercase, ::-compressie niet
 * geïmplementeerd — demo-scope). -1 = ongeldig. */
static int ndb669_parse_v4(const char* s, int64_t n, uint32_t* out_ip, int* out_plen) {
    if (!s || n < 7) return -1;
    uint32_t ip = 0; int part = 0, cnt = 0, plen = 32, ndig = 0, val = 0;
    int i = 0, in_plen = 0;
    for (; i < n; i++) {
        char c = s[i];
        if (c >= '0' && c <= '9') {
            val = val * 10 + (c - '0');
            if (val > 255) return -1;
            ndig++;
        } else if (c == '.') {
            if (in_plen || ndig == 0) return -1;
            ip = (ip << 8) | (uint32_t)val;
            val = 0; ndig = 0; part++;
            if (part > 3) return -1;
        } else if (c == '/') {
            if (in_plen || ndig == 0 || part != 3) return -1;
            ip = (ip << 8) | (uint32_t)val;
            val = 0; ndig = 0; in_plen = 1; plen = 0;
        } else {
            return -1;
        }
    }
    if (ndig == 0) return -1;
    if (in_plen) {
        if (val > 128) return -1;
        plen = val;
    } else {
        if (part != 3) return -1;
        ip = (ip << 8) | (uint32_t)val;
    }
    *out_ip = ip;
    *out_plen = plen;
    return 0;
}

/* inet/cidr io: normaliseer input-tekst naar canonieke PG-render.
 * inet zonder /m -> plen volgens klasse (A=8,B=16,C=24,D=32) NIET — PG
 * inet zonder masker rendert ZONDER /m (gemeten: '192.168.1.5'::inet ->
 * '192.168.1.5'). cidr mét /m; cidr zonder /m -> /32. which: 34 inet,
 * 35 cidr (SQL_TYPE_*669). -1 = 22P02. */
int64_t ndb669_type_io(int64_t sptr, int64_t n, int64_t which) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s || n <= 0 || n > 64) return 0;
    if (which == 33) { /* money: parse naar cents (int64 slot) */
        return ndb669_money_parse(s, n);
    }
    if (which == 36) { /* macaddr: lowercase-hex normalisatie */
        if (n != 17) return -1;
        char out[18];
        for (int i = 0; i < 17; i++) {
            char c = s[i];
            if (c >= 'A' && c <= 'F') c = (char)(c - 'A' + 'a');
            out[i] = c;
        }
        out[17] = 0;
        /* vormcheck: xx:xx:xx:xx:xx:xx */
        for (int i = 2; i < 17; i += 3) if (out[i] != ':') return -1;
        for (int i = 0; i < 17; i++) {
            if (i % 3 == 2) continue;
            char c = out[i];
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return -1;
        }
        return ndb740_strdup_p(out);
    }
    /* inet/cidr: IPv4-pad; IPv6-doorlaten als canonieke tekst (lowercase,
     * geen compressie) — demo-scope. */
    uint32_t ip = 0; int plen = 32;
    int has_colon = 0;
    for (int64_t i = 0; i < n; i++) if (s[i] == ':') { has_colon = 1; break; }
    if (has_colon) {
        /* IPv6: lowercase-normalisatie, /m behouden */
        char out[64];
        int64_t ol = 0;
        for (int64_t i = 0; i < n && ol < 63; i++) {
            char c = s[i];
            if (c >= 'A' && c <= 'F') c = (char)(c - 'A' + 'a');
            out[ol++] = c;
        }
        out[ol] = 0;
        return ndb740_strdup_p(out);
    }
    if (ndb669_parse_v4(s, n, &ip, &plen) != 0) return -1;
    /* cidr: host-bits moeten 0 zijn (PG: '192.168.1.5/24'::cidr =
     * '192.168.1.0/24'); inet houdt host-bits. */
    char out[32];
    unsigned char b[4] = { (unsigned char)(ip >> 24), (unsigned char)(ip >> 16),
                           (unsigned char)(ip >> 8), (unsigned char)ip };
    if (which == 35) {
        if (plen < 32) {
            uint32_t mask = plen == 0 ? 0u : (uint32_t)(0xFFFFFFFFu << (32 - plen));
            b[0] &= (unsigned char)(mask >> 24);
            b[1] &= (unsigned char)(mask >> 16);
            b[2] &= (unsigned char)(mask >> 8);
            b[3] &= (unsigned char)mask;
        }
        snprintf(out, sizeof out, "%u.%u.%u.%u/%d", b[0], b[1], b[2], b[3], plen);
        return ndb740_strdup_p(out);
    }
    /* inet: zonder /m render zonder masker; mét /m render mét masker */
    if (strnlen(s, 64) == n) {
        int slash = 0;
        for (int64_t i = 0; i < n; i++) if (s[i] == '/') { slash = 1; break; }
        if (!slash) {
            snprintf(out, sizeof out, "%u.%u.%u.%u", b[0], b[1], b[2], b[3]);
            return ndb740_strdup_p(out);
        }
    }
    snprintf(out, sizeof out, "%u.%u.%u.%u/%d", b[0], b[1], b[2], b[3], plen);
    return ndb740_strdup_p(out);
}

/* internal-ref: uuid_in-pariteit (gemeten PG18.1 :54330, 22 randmetingen):
 * - exact 32 hex-cijfers [0-9a-fA-F]; dashes OPTIONEEL en alléén direct
 *   na 4/8/12/16/20 verzamelde hex (PG uuid.c: dash-kansen na byte
 *   2/4/6/8/10). Gemeten: 8-4-4-4-12 OK, 8-8-4-12 OK, 4-4-4-4-4-12 OK,
 *   2-2-.. ERR, 6-.. ERR, leading/trailing/dubbele dash ERR.
 * - optionele gepaarde accolades {..} om het geheel (OOK bij 32hex).
 * - 'urn:uuid:'-prefix: GEEN ondersteuning in PG18 (22P02, gemeten).
 * - spaties/andere tekens: -1.
 * - output: canoniek lowercase dashed 8-4-4-4-12 (strdup'd).
 * Retourneer -1 = ongeldige input (22P02-klasse). */
int64_t ndb871_uuid_io(int64_t sptr, int64_t n) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s) return -1;
    int64_t i = 0;
    if (n >= 2 && s[0] == '{' && s[n-1] == '}') { i = 1; n = n - 1; }
    char hex[33];
    int64_t hl = 0;          /* verzamelde hex-cijfers */
    int prev_dash = 0;
    for (; i < n; i++) {
        char c = s[i];
        if (c == '-') {
            /* alleen op kansen 4/8/12/16/20, nooit dubbel */
            if (hl != 4 && hl != 8 && hl != 12 && hl != 16 && hl != 20) return -1;
            if (prev_dash) return -1;
            prev_dash = 1;
            continue;
        }
        prev_dash = 0;
        if (c >= '0' && c <= '9') { /* ok */ }
        else if (c >= 'a' && c <= 'f') { /* ok */ }
        else if (c >= 'A' && c <= 'F') { c = (char)(c - 'A' + 'a'); }
        else return -1;
        if (hl >= 32) return -1;   /* meer dan 32 hex = junk */
        hex[hl++] = c;
    }
    if (hl != 32) return -1;       /* te weinig hex / alleen dashes */
    if (prev_dash) return -1;      /* trailing dash */
    /* noodle_alloc i.p.v. malloc: ndb_maybe_free bevrijdt via de NC-heap
     * (zelfde eigendomsconventie als ndb740_strdup_p / 669-helpers). */
    char *out = (char*)(intptr_t)noodle_alloc(37);
    if (!out) return -1;
    int p = 0;
    for (int k = 0; k < 32; k++) {
        out[p++] = hex[k];
        if (k == 7 || k == 11 || k == 15 || k == 19) out[p++] = '-';
    }
    out[36] = '\0';
    return (int64_t)(intptr_t)out;
}

/* internal-ref: foutbericht "invalid input syntax for type uuid: \"<input>\""
 * (letterlijke PG18.1-vorm, georakeld :54330). Buffer = static 256 —
 * de executor kopieert hem direct in g_839_msg (memcpy_str-idiom),
 * geen eigendomsoverdracht, geen allocatie in het foutpad. */
const char* ndb871_uuid_err_msg(int64_t sptr, int64_t n) {
    static char buf[256];
    const char* s = (const char*)(intptr_t)sptr;
    int64_t prefix = 37;  /* strlen(invalid input syntax for type uuid: ") */
    if (!s) n = 0;
    if (n < 0) n = 0;
    if (n > 200) n = 200;   /* 37 + 200 + 1 + 1 < 256 */
    memcpy(buf, "invalid input syntax for type uuid: \"", (size_t)prefix);
    if (n > 0) memcpy(buf + prefix, s, (size_t)n);
    buf[prefix + n] = '"';
    buf[prefix + n + 1] = '\0';
    return buf;
}

/* inet << inet — strict containment: sup bevat sub als
 * (a) sub.plen >= sup.plen, en (b) prefix(sub, sup.plen) == prefix(sup).
 * zelfde /m en zelfde prefix -> False (strict). both canonical strings. */
int64_t ndb669_inet_contains(int64_t sup_sptr, int64_t sup_n, int64_t sub_sptr, int64_t sub_n) {
    const char* sup = (const char*)(intptr_t)sup_sptr;
    const char* sub = (const char*)(intptr_t)sub_sptr;
    if (!sup || !sub || sup_n <= 0 || sub_n <= 0 || sup_n > 64 || sub_n > 64) return 0;
    uint32_t sip = 0, ubip = 0; int sp = 32, up = 32;
    if (ndb669_parse_v4(sup, sup_n, &sip, &sp) != 0) return 0;
    if (ndb669_parse_v4(sub, sub_n, &ubip, &up) != 0) return 0;
    /* strict (<<): gelijke prefix+prefixlengte -> False; sup moet
     * ÉCHT strikt kleiner zijn (sp < up vereist). Orakel: zelfde /24
     * -> False; host in /24 -> True. */
    if (sp >= up) return 0;
    if (sp == 0) return 1;
    uint32_t mask = (uint32_t)(0xFFFFFFFFu << (32 - sp)) & 0xFFFFFFFFu;
    if ((sip & mask) == (ubip & mask)) return 1;
    return 0;
}

/* xmlcomment(text) -> "<!--text-->" (PG: befacet interne --) */
int64_t ndb669_xmlcomment(int64_t sptr, int64_t n) {
    const char* s = (const char*)(intptr_t)sptr;
    if (!s || n < 0) return 0;
    char* out = (char*)(intptr_t)noodle_alloc(n + 8);
    if (!out) return 0;
    memcpy(out, "<!--", 4);
    if (n > 0) memcpy(out + 4, s, (size_t)n);
    memcpy(out + 4 + n, "-->", 3);
    out[n + 7] = 0;
    return (int64_t)(intptr_t)out;
}

/* pg_backend_pid() — echt getpid() (vorm-pariteit: >0, per proces) */
int64_t ndb669_backend_pid(void) {
    return (int64_t)getpid();
}


/* internal-ref: forward decls (gebruikt vóór definitie hieronder) */
static int ndb849_stamp_nonzero_check(const char *s, int64_t slen);
static int64_t ndb849_zone_offset_at(const char *z, int64_t zlen, int64_t epoch);

/* ================= internal-ref toevoeging ================= */
/* ========================================================================
 * internal-ref: timestamptz-familie — instant-rekenkunde + AT TIME ZONE.
 *
 * Defect (r326 sweep, 9/9 DIFF): 'timestamp with time zone'-literal
 * parsete niet (42601) en élke afgeleide tstz-vorm gaf 42601 of
 * pointer-garbage. Parser-gaten (multi-word literal, CAST-AS 1-token,
 * AT TIME ZONE-operator) zitten in noodledb_sql_parser.nc; executor-
 * gaten (is_ts_tree mist type 18, tstz-takken) in de executor. Deze
 * C-helpers leveren de instant-semantiek:
 *
 *   - ndb849_tstz_epoch:  stamp+offset -> UTC-epoch (0=sentinel bij
 *     parseeerfout, zelfde conventie als ndb_dt_to_epoch).
 *   - ndb849_tstz_add_iv: epoch + (mons, secs) kalender-exact
 *     (zelfde clamp als ndb759_ts_add_interval) -> stamp-tekst in de
 *     ACTIEVE zone (getenv TZ; default TZ-mechanisme glibc).
 *   - ndb849_tstz_diff:   instant-verschil als PG-interval-tekst
 *     ("1 day 02:00:00", "-90:00:00"-vormen via ndb641_render).
 *   - ndb849_zone_offset_sec: zone-naam -> offset (seconden).
 *     Ondersteund: UTC/GMT, fixed "+HH[:MM]" / "-HH[:MM]", fixed met
 *     spaties "+05 30" (PG accepteert), afkortingen CET/CEST/...
 *     (zomer/winter via glibc tz-lookup: setenv+tzset+mktime-probe),
 *     IANA-namen "Europe/Amsterdam" (tzset-patroon). Onbekend ->
 *     INT64_MIN (caller geeft PG 22023 "time zone ... not recognized").
 *   - ndb849_at_zone:     AT TIME ZONE-semantiek.
 *       input tstz (offset-suffix) + zone -> lokale NAKEDE timestamp
 *       (PG: tstz AT TIME ZONE zone = timestamp zonder tz).
 *       input naked timestamp + zone -> tstz-stamp (offset-suffix van
 *       die zone op dat lokale moment, DST-bewust).
 *       is_tstz-input vlag kiest de richting (parser levert hem).
 *
 * Alle retours zijn malloc'd NUL-terminated strings (NC-ABI-conventie:
 * int64 pointer-slot) of int-seconden; 0 = parseeerfout.
 * ==================================================================== */

/* zone-offset in seconden; INT64_MIN = niet herkend */
int64_t ndb849_zone_offset_sec(const char *z, int64_t zlen) {
    if (z == NULL || zlen <= 0 || zlen > 64) return INT64_MIN;
    /* UTC/GMT (case-insensitive) — altijd +0 */
    if ((zlen == 3) &&
        ((z[0]=='U'||z[0]=='u') && (z[1]=='T'||z[1]=='t') && (z[2]=='C'||z[2]=='c')))
        return 0;
    if ((zlen == 3) &&
        ((z[0]=='G'||z[0]=='g') && (z[1]=='M'||z[1]=='m') && (z[2]=='T'||z[2]=='t')))
        return 0;
    /* numerieke fixed offset: ±HH[:MM] of ±HHMM of ±HH MM */
    if (z[0] == '+' || z[0] == '-') {
        int sgn = (z[0] == '+') ? 1 : -1;
        int oh = 0, om = 0;
        int i = 1;
        int nd = 0;
        while (i < (int)zlen && z[i] >= '0' && z[i] <= '9' && nd < 2) {
            oh = oh * 10 + (z[i] - '0'); i++; nd++;
        }
        if (nd == 0) return INT64_MIN;
        /* vormen: direkt ':' daarna, directe cijfers (HHMM), spatie-MM */
        if (i < (int)zlen && z[i] == ':') i++;
        int md = 0;
        while (i < (int)zlen && z[i] >= '0' && z[i] <= '9' && md < 2) {
            om = om * 10 + (z[i] - '0'); i++; md++;
        }
        if (i < (int)zlen) return INT64_MIN;  /* trailing junk */
        if (oh > 15 || om > 59) return INT64_MIN;
        return (int64_t)(sgn * (oh * 3600 + om * 60));
    }
    /* afkorting of IANA: via glibc tz-database. Methode: TZ="<name>"
     * zetten, tzset(), en een vaste epoch naar localtime aflezen.
     * Voor afkortingen (CET) zet glibc de offset; voor IANA-namen
     * geldt de DST-regel van het gevraagde moment — daarvoor is de
     * "moment"-variant (hieronder) nodig; deze basisvariant gebruikt
     * een vaste probe-epoch (2026-06-15 12:00 UTC) voor de zomer en
     * een winterprobe in de _at-moment-variant. */
    {
        char saved_tz[128];
        int have_saved = 0;
        const char *cur = getenv("TZ");
        if (cur != NULL && strlen(cur) < sizeof(saved_tz)) {
            snprintf(saved_tz, sizeof(saved_tz), "%s", cur);
            have_saved = 1;
        }
        char buf[96];
        snprintf(buf, sizeof(buf), "%.*s", (int)(zlen < 90 ? zlen : 90), z);
        setenv("TZ", buf, 1);
        tzset();
        time_t probe = 1781618400;  /* 2026-06-16 14:00:00 UTC */
        struct tm lt;
        localtime_r(&probe, &lt);
        long off = lt.tm_gmtoff;
        setenv("TZ", have_saved ? saved_tz : "", 1);
        if (!have_saved) unsetenv("TZ");
        tzset();
        return (int64_t)off;
    }
}

/* DST-bewuste zone-offset voor een BEPAALD UTC-moment (epoch).
 * zlen==0 = sessie-zone: géén setenv (setenv TZ="" forceert UTC in
 * glibc — dat was de r7-bug: offset-loze stamps lazen als UTC i.p.v.
 * lokale tijd), gewoon localtime_r onder de proces-TZ. */
static int64_t ndb849_zone_offset_at(const char *z, int64_t zlen, int64_t epoch) {
    if (z == NULL || zlen <= 0) {
        time_t t0 = (time_t)epoch;
        struct tm lt0;
        localtime_r(&t0, &lt0);
        return (int64_t)lt0.tm_gmtoff;
    }
    char saved_tz[128];
    int have_saved = 0;
    const char *cur = getenv("TZ");
    if (cur != NULL && strlen(cur) < sizeof(saved_tz)) {
        snprintf(saved_tz, sizeof(saved_tz), "%s", cur);
        have_saved = 1;
    }
    char buf[96];
    snprintf(buf, sizeof(buf), "%.*s", (int)(zlen < 90 ? zlen : 90), z);
    setenv("TZ", buf, 1);
    tzset();
    time_t t = (time_t)epoch;
    struct tm lt;
    localtime_r(&t, &lt);
    long off = lt.tm_gmtoff;
    setenv("TZ", have_saved ? saved_tz : "", 1);
    if (!have_saved) unsetenv("TZ");
    tzset();
    return (int64_t)off;
}

/* tstz-stamp ("YYYY-MM-DD HH:MM:SS[.fff][±HH[:MM]|Z]") -> UTC-epoch.
 * 0 = parseeerfout. Offset-loos -> sessie-zone (getenv TZ; CST-achtige
 * glibc-default). */
int64_t ndb849_tstz_epoch(const char *s, int64_t slen) {
    struct tm tmv;
    if (!ndb_stamp_to_tm(s, slen, &tmv)) return 0;
    time_t naive = timegm(&tmv);
    if (naive == (time_t)-1) return 0;
    /* offset-suffix scannen (na pos 19, .ffffff overslaan) */
    const char *off = NULL;
    for (int i = 19; i < (int)slen; i++) {
        if (s[i] == '+' || s[i] == '-' || s[i] == 'Z' || s[i] == 'z') {
            off = s + i;
            break;
        }
    }
    if (off == NULL) {
        /* geen offset: sessie-zone (getenv TZ; unset = systeem-local) */
        return naive - ndb849_zone_offset_at("", 0, naive);
    }
    if (*off == 'Z' || *off == 'z') return naive;
    int sgn = (*off == '+') ? 1 : -1;
    int oh = 0, om = 0;
    int i = 1;
    int nd = 0;
    while (off[i] >= '0' && off[i] <= '9' && nd < 2) { oh = oh*10 + (off[i]-'0'); i++; nd++; }
    if (off[i] == ':') i++;
    int md = 0;
    while (off[i] >= '0' && off[i] <= '9' && md < 2) { om = om*10 + (off[i]-'0'); i++; md++; }
    return naive - (int64_t)sgn * (oh * 3600 + om * 60);
}

/* epoch -> "YYYY-MM-DD HH:MM:SS±HH[:MM]" in de ACTIEVE zone. */
int64_t ndb849_epoch_to_tstz(int64_t epoch) {
    time_t t = (time_t)epoch;
    struct tm tmv;
    localtime_r(&t, &tmv);
    long tzh = tmv.tm_gmtoff / 3600;
    long tzm = (tmv.tm_gmtoff % 3600) / 60;
    if (tzm < 0) tzm = -tzm;
    char *buf = (char *)malloc(40);
    if (!buf) return 0;
    if (tzm == 0)
        snprintf(buf, 40, "%04d-%02d-%02d %02d:%02d:%02d%+03ld",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec, tzh);
    else
        snprintf(buf, 40, "%04d-%02d-%02d %02d:%02d:%02d%+03ld:%02ld",
                 tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                 tmv.tm_hour, tmv.tm_min, tmv.tm_sec, tzh, tzm);
    return (int64_t)(intptr_t)buf;
}

/* tstz ± interval (kalender-exact): stamp + (mons, secs) -> tstz-tekst. */
int64_t ndb849_tstz_add_iv(const char *s, int64_t slen, int64_t mons, int64_t secs) {
    int64_t ep = ndb849_tstz_epoch(s, slen);
    if (ep == 0 && ndb849_stamp_nonzero_check(s, slen) == 0) return 0;
    ep += secs;
    /* maand-shift: kalender-velden in lokale tijd, daarna terug naar
     * epoch (clamp op laatste dag van de maand, internal-ref-patroon). */
    if (mons != 0) {
        time_t t = (time_t)ep;
        struct tm tmv;
        localtime_r(&t, &tmv);
        int64_t total_mon = (int64_t)(tmv.tm_year + 1900) * 12 + (tmv.tm_mon) + mons;
        int y = (int)(total_mon / 12);
        int mo = (int)(total_mon % 12);
        if (mo < 0) { mo += 12; y -= 1; }
        int dim = ndb641_days_in_month(y, mo + 1);
        int d = tmv.tm_mday;
        if (d > dim) d = dim;
        struct tm nv;
        memset(&nv, 0, sizeof nv);
        nv.tm_year = y - 1900;
        nv.tm_mon = mo;
        nv.tm_mday = d;
        nv.tm_hour = tmv.tm_hour;
        nv.tm_min = tmv.tm_min;
        nv.tm_sec = tmv.tm_sec;
        nv.tm_isdst = -1;
        time_t nt = mktime(&nv);
        if (nt == (time_t)-1) return 0;
        ep = (int64_t)nt;
    }
    return ndb849_epoch_to_tstz(ep);
}

/* helper voor de 0-epoch ambiguïteit: is de stamp werkelijk ongeldig? */
static int ndb849_stamp_nonzero_check(const char *s, int64_t slen) {
    struct tm tmv;
    return ndb_stamp_to_tm(s, slen, &tmv);  /* 1 = geldig (epoch mag 0 zijn voor 1970-01-01T00:00Z) */
}

/* instant-verschil (a - b) als PG-interval-tekst; 0 = parseeerfout. */
int64_t ndb849_tstz_diff(const char *a, int64_t alen, const char *b, int64_t blen) {
    int64_t ea = ndb849_tstz_epoch(a, alen);
    int64_t eb = ndb849_tstz_epoch(b, blen);
    if ((ea == 0 && !ndb849_stamp_nonzero_check(a, alen)) ||
        (eb == 0 && !ndb849_stamp_nonzero_check(b, blen))) return 0;
    int64_t d = ea - eb;
    return ndb641_interval_text_secs(d, 0);
}

/* instant-compare: -1/0/1; INT64_MIN = parseeerfout. */
int64_t ndb849_tstz_cmp(const char *a, int64_t alen, const char *b, int64_t blen) {
    int64_t ea = ndb849_tstz_epoch(a, alen);
    int64_t eb = ndb849_tstz_epoch(b, blen);
    if ((ea == 0 && !ndb849_stamp_nonzero_check(a, alen)) ||
        (eb == 0 && !ndb849_stamp_nonzero_check(b, blen))) return INT64_MIN;
    if (ea < eb) return -1;
    if (ea > eb) return 1;
    return 0;
}

/* AT TIME ZONE:
 *   is_tstz=1: tstz-stamp + zone -> naked lokale timestamp (render zonder offset)
 *   is_tstz=0: naked stamp + zone -> tstz-render "local + offset(zone op dat moment)"
 * zone-fout -> INT64_MIN (caller: PG 22023). */
int64_t ndb849_at_zone(const char *s, int64_t slen, const char *z, int64_t zlen,
                       int64_t is_tstz) {
    int64_t zoff = ndb849_zone_offset_sec(z, zlen);
    if (zoff == INT64_MIN) return INT64_MIN;
    struct tm tmv;
    if (!ndb_stamp_to_tm(s, slen, &tmv)) return 0;
    time_t naive = timegm(&tmv);
    if (naive == (time_t)-1) return 0;
    char *buf = (char *)malloc(40);
    if (!buf) return 0;
    if (is_tstz == 1) {
        /* tstz -> lokale tijd in zone: epoch = naive - input-offset;
         * lokale = epoch + zone-offset (DST via _at met dat epoch). */
        int64_t ep = ndb849_tstz_epoch(s, slen);
        if (ep == 0 && !ndb849_stamp_nonzero_check(s, slen)) { ndb7_free((int64_t)(intptr_t)buf); return 0; }
        int64_t zoff2 = ndb849_zone_offset_at(z, zlen, ep);
        time_t lt = (time_t)(ep + zoff2);
        struct tm out;
        gmtime_r(&lt, &out);
        snprintf(buf, 40, "%04d-%02d-%02d %02d:%02d:%02d",
                 out.tm_year + 1900, out.tm_mon + 1, out.tm_mday,
                 out.tm_hour, out.tm_min, out.tm_sec);
        return (int64_t)(intptr_t)buf;
    }
    /* naked -> tstz: lokale tijd interpreteren in zone (DST via mktime
     * met isdst=-1 op TZ=zone), daarna epoch en render met die offset. */
    {
        char saved_tz[128];
        int have_saved = 0;
        const char *cur = getenv("TZ");
        if (cur != NULL && strlen(cur) < sizeof(saved_tz)) {
            snprintf(saved_tz, sizeof(saved_tz), "%s", cur);
            have_saved = 1;
        }
        char zbuf[96];
        snprintf(zbuf, sizeof(zbuf), "%.*s", (int)(zlen < 90 ? zlen : 90), z);
        setenv("TZ", zbuf, 1);
        tzset();
        struct tm nv = tmv;
        nv.tm_isdst = -1;
        time_t nt = mktime(&nv);
        long go = 0;
        struct tm chk;
        if (nt != (time_t)-1 && localtime_r(&nt, &chk)) {
            go = chk.tm_gmtoff;
        }
        setenv("TZ", have_saved ? saved_tz : "", 1);
        if (!have_saved) unsetenv("TZ");
        tzset();
        if (nt == (time_t)-1) { ndb7_free((int64_t)(intptr_t)buf); return 0; }
        long tzh = go / 3600;
        long tzm2 = (go % 3600) / 60;
        if (tzm2 < 0) tzm2 = -tzm2;
        if (tzm2 == 0)
            snprintf(buf, 40, "%04d-%02d-%02d %02d:%02d:%02d%+03ld",
                     tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                     tmv.tm_hour, tmv.tm_min, tmv.tm_sec, tzh);
        else
            snprintf(buf, 40, "%04d-%02d-%02d %02d:%02d:%02d%+03ld:%02ld",
                     tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                     tmv.tm_hour, tmv.tm_min, tmv.tm_sec, tzh, tzm2);
        return (int64_t)(intptr_t)buf;
    }
}

/* age(tstz, tstz) in de SESSIE-zone: beide argumenten eerst naar
 * lokale sessie-wandeltijd normaliseren, dan ndb641_age_parts. */
int64_t ndb849_age_tstz(const char *a, int64_t alen, const char *b, int64_t blen) {
    char la[40], lb[40];
    int64_t ea = ndb849_tstz_epoch(a, alen);
    int64_t eb = ndb849_tstz_epoch(b, blen);
    if ((ea == 0 && !ndb849_stamp_nonzero_check(a, alen)) ||
        (eb == 0 && !ndb849_stamp_nonzero_check(b, blen))) return 0;
    time_t ta = (time_t)ea, tb = (time_t)eb;
    struct tm oa, ob;
    localtime_r(&ta, &oa);
    localtime_r(&tb, &ob);
    snprintf(la, sizeof la, "%04d-%02d-%02d %02d:%02d:%02d",
             oa.tm_year + 1900, oa.tm_mon + 1, oa.tm_mday,
             oa.tm_hour, oa.tm_min, oa.tm_sec);
    snprintf(lb, sizeof lb, "%04d-%02d-%02d %02d:%02d:%02d",
             ob.tm_year + 1900, ob.tm_mon + 1, ob.tm_mday,
             ob.tm_hour, ob.tm_min, ob.tm_sec);
    return ndb641_age_text((int64_t)(intptr_t)la, (int64_t)strlen(la),
                           (int64_t)(intptr_t)lb, (int64_t)strlen(lb));
}

/* internal-ref: heeft een stamp-tekst een tz-offset-suffix? (scan vanaf
 * positie 19: ".ffffff+TZ" / "Z" / "±HH[:MM]"). 1 = ja (tstz), 0 = nee.
 * Gebruikt door de executor om tstz- vs naked-ts-waarden te routeren.
 * internal-ref (b): de kale positie-19-scan vuurde op ELKE willekeurige
 * tekst met een toevallige "±DD"-suffix vanaf pos 19 (productie:
 * 'src/stdlib_archived_2026-03-06/json.nc' — '-03' op pos 25). Beide
 * compare-kanten >=1 -> tstz-instant-pad -> epoch-parse-faal -> vals
 * 42883 "type mismatch: text vs numeric" -> 0 rijen. Gate: alleen
 * strings waarvan de eerste 19 posities een echte stamp zijn
 * (ndb_stamp_to_tm, datum+v tijd-range-clamps) mogen het tstz-pad
 * nemen; alle andere tekst valt door naar de gewone tekst-compare. */
int64_t ndb849_input_has_offset(const char *s, int64_t slen) {
    if (s == NULL || slen < 10) return 0;
    struct tm tmv849;
    /* internal-ref: prefix-contract — een tstz-waarde heeft per definitie
     * "YYYY-MM-DD HH:MM:SS" vóór de offset. ndb_stamp_to_tm valideert
     * exact dat prefix (en clamps maand/dag/tijd-ranges); slen=19
     * voorkomt dat de offset-suffix zelf meeparticipeert in de parse. */
    if (!ndb_stamp_to_tm((int64_t)(intptr_t)s, 19, &tmv849)) return 0;
    if (slen < 20) return 0;  /* 19-char stamp + minstens 1 offset-teken */
    for (int i = 19; i < (int)slen; i++) {
        char c = s[i];
        if (c == 'Z' || c == 'z') return 1;
        if (c == '+' || c == '-') {
            /* minstens 2 cijfers erna (±HH) en niets anders dan :MM */
            if (i + 2 >= (int)slen) return 0;
            if (!(s[i+1] >= '0' && s[i+1] <= '9')) return 0;
            if (!(s[i+2] >= '0' && s[i+2] <= '9')) return 0;
            return 1;
        }
    }
    return 0;
}

/* ========================================
 * internal-ref: array-familie C-helpers. Arrays zijn array_out-tekst
 * ('{1,2,3}'); deze helpers bouwen/transformeren die tekst voor de
 * executor (ndb646_* in noodledb_sql_executor.nc). string_dup_len
 * output = int64-pointer in het NC-slot (internal-ref ABI).
 * ======================================== */

/* element-render: int-waarde -> tekst (ndb_int_to_str bestaat al;
 * deze helper is de array-specifieke quote-wrapper voor text-elen). */

/* array_dims: '{1,2,3}' -> '[1:3]'; leeg -> NULL; geen array -> NULL */
int64_t ndb646_dims(const char* s) {
    if (s == NULL) return 0;
    int64_t n = ndb697_count(s);
    if (n < 0) return 0;
    if (n == 0) return 0;  /* '{}' -> NULL (orakel) */
    char buf[64];
    int len = snprintf(buf, sizeof(buf), "[1:%lld]", (long long)n);
    return string_dup_len((int64_t)(intptr_t)buf, len);
}

/* array_upper: '{1,2,3}' + dim 1 -> 3; leeg -> NULL; dim != 1 -> NULL */
int64_t ndb646_upper_lower(const char* s, int64_t dim, int64_t want_lower) {
    if (s == NULL) return 0;
    if (dim != 1) return 0;
    int64_t n = ndb697_count(s);
    if (n < 0) return 0;
    if (n == 0) return 0;
    if (want_lower == 1) return 1;
    return n;
}

/* array_to_string(arr, sep): elementen (text-render) met sep joinen.
 * NULL-elementen worden geskipt (PG: array_to_string skipt NULLs).
 * Numerieke elementen zijn digits-tekst — direct joinen. */
int64_t ndb646_to_string(const char* s, const char* sep) {
    if (s == NULL) return 0;
    int64_t n = ndb697_count(s);
    if (n < 0) return 0;
    int64_t seplen = (int64_t)strlen(sep);
    int64_t cap = (int64_t)strlen(s) + n * seplen + 16;
    char* out = (char*)malloc((size_t)cap);
    if (!out) return 0;
    int64_t op = 0, i;
    int64_t isnull = 0;
    int first = 1;
    for (i = 1; i <= n; i++) {
        int64_t ev = ndb697_sub_ex(s, i, &isnull);
        if (isnull == 1 || ev == 0) continue;
        const char* e = (const char*)(intptr_t)ev;
        int64_t el = (int64_t)strlen(e);
        if (!first) {
            memcpy(out + op, sep, (size_t)seplen);
            op += seplen;
        }
        memcpy(out + op, e, (size_t)el);
        op += el;
        first = 0;
        ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)ev);
    }
    out[op] = 0;
    return (int64_t)(intptr_t)out;
}

/* array_position(arr, needle) -> 1-based index of 0 (=NULL) */
int64_t ndb646_position(const char* s, const char* needle) {
    if (s == NULL || needle == NULL) return 0;
    int64_t n = ndb697_count(s);
    if (n < 0) return 0;
    int64_t isnull = 0, i;
    int64_t nl = (int64_t)strlen(needle);
    for (i = 1; i <= n; i++) {
        int64_t ev = ndb697_sub_ex(s, i, &isnull);
        if (isnull == 1 || ev == 0) continue;
        const char* e = (const char*)(intptr_t)ev;
        int64_t el = (int64_t)strlen(e);
        if (el == nl && strncmp(e, needle, (size_t)nl) == 0) {
            ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)ev);
            return i;
        }
        ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)ev);
    }
    return 0;
}

/* ======== internal-ref: ENUM-familie (CREATE TYPE .. AS ENUM) ========
 *
 * Registry van user-defined enum-types, session-scoped (in-memory,
 * net als de tabellen-catalogus pre-persist). Opslagmodel: kolommen
 * met enum-type slaan het LABEL als NUL-loze heap-tekst op (internal-ref-
 * precedent: date/json/geo zijn ook tekst-presentatie-types), zodat
 * INSERT/coerce/persist onaangeroerd blijft; vergelijkingen en
 * sortering mappen label -> 0-based declaratie-index via deze
 * registry (PG: enum-volgorde = declaratievolgorde, geen alfabet).
 *
 * Layout (fixed, geen realloc): 32 enums x 32 labels x (ptr+len).
 * Overloop valt terug op -1 (onbekend) -> vergelijkingen degraderen
 * naar tekst-lexicografisch (het oude gedrag), nooit crash.
 */
/* NDB842_MAX_ENUMS/NDB842_MAX_LABELS + g842_labels/g842_lablen zijn
 * bovenaan gedeclareerd (forward gebruik in ndb_coerce_text_val). */
#ifndef NDB842_FWD_DECLARED
#define NDB842_FWD_DECLARED
#endif

static char*   g842_names[NDB842_MAX_ENUMS];
static int64_t g842_namelen[NDB842_MAX_ENUMS];
/* g842_labels/g842_lablen: bovenaan gedeclareerd (forward gebruik). */
static int64_t g842_nlabels[NDB842_MAX_ENUMS];
static int64_t g842_count = 0;

static int64_t ndb842_ieq(const char* a, int64_t alen,
                          const char* b, int64_t blen) {
    if (alen != blen || a == NULL || b == NULL) return 0;
    for (int64_t i = 0; i < alen; i++) {
        char c1 = a[i];
        char c2 = b[i];
        if (c1 >= 'A' && c1 <= 'Z') c1 += 32;
        if (c2 >= 'A' && c2 <= 'Z') c2 += 32;
        if (c1 != c2) return 0;
    }
    return 1;
}

/* internal-ref: registry-introspectie voor de pg_wire-catalog-emulatie
 * (pg_enum/pg_type user-types). count + naam/lengte per id; labels
 * lopen via bestaande ndb842_nlabels/ndb842_label_at. */
int64_t ndb842_registry_count(void) {
    return g842_count;
}

int64_t ndb842_registry_name(int64_t e) {
    if (e < 0 || e >= g842_count) return 0;
    return (int64_t)(intptr_t)g842_names[e];
}

int64_t ndb842_registry_name_len(int64_t e) {
    if (e < 0 || e >= g842_count) return 0;
    return g842_namelen[e];
}

/* Zoek enum-id op naam (case-insensitive). -1 = niet gevonden. */
int64_t ndb842_find(const char* name, int64_t name_len) {
    for (int64_t e = 0; e < g842_count; e++) {
        if (g842_names[e] != NULL &&
            ndb842_ieq(name, name_len, g842_names[e], g842_namelen[e]))
            return e;
    }
    return -1;
}

/* Registreer een enum; labels worden gestrdup'd (parser-arena leeft
 * maar één statement). Retourneert enum-id of -1 (naam bestaat al /
 * tabel vol). Idempotent bij zelfde naam+labels (herhalende CREATE
 * TYPE in cache-replay). */
int64_t ndb842_register(const char* name, int64_t name_len,
                        const char* labels_blob, const int64_t* label_lens,
                        int64_t nlabels) {
    if (nlabels < 1 || nlabels > NDB842_MAX_LABELS) return -1;
    int64_t existing = ndb842_find(name, name_len);
    int64_t id = existing;
    if (existing < 0) {
        if (g842_count >= NDB842_MAX_ENUMS) return -1;
        id = g842_count;
        g842_names[id] = malloc((size_t)name_len + 1);
        if (!g842_names[id]) return -1;
        memcpy(g842_names[id], name, (size_t)name_len);
        g842_names[id][name_len] = '\0';
        g842_namelen[id] = name_len;
        g842_nlabels[id] = 0;
        g842_count++;
    }
    /* labels (her)schrijven; oude label-pointers vervangen */
    if (existing >= 0 && g842_nlabels[id] == nlabels) {
        /* gelijke label-count: vergelijk of identiek -> skip (idempotent) */
        int same = 1;
        const char* cur = labels_blob;
        for (int64_t i = 0; i < nlabels; i++) {
            if (g842_lablen[id][i] != label_lens[i] ||
                memcmp(g842_labels[id][i], cur, (size_t)label_lens[i]) != 0) {
                same = 0; break;
            }
            cur += label_lens[i];
        }
        if (same) return id;
    }
    for (int64_t i = 0; i < g842_nlabels[id]; i++) {
        if (g842_labels[id][i]) ndb7_free((int64_t)(intptr_t)g842_labels[id][i]);
        g842_labels[id][i] = NULL;
    }
    const char* cur = labels_blob;
    for (int64_t i = 0; i < nlabels; i++) {
        int64_t L = label_lens[i];
        if (L < 0 || L > 4096) { g842_labels[id][i] = NULL; cur += L; continue; }
        char* dup = malloc((size_t)L + 1);
        if (!dup) { g842_labels[id][i] = NULL; cur += L; continue; }
        memcpy(dup, cur, (size_t)L);
        dup[L] = '\0';
        g842_labels[id][i] = dup;
        g842_lablen[id][i] = L;
        cur += L;
    }
    g842_nlabels[id] = nlabels;
    return id;
}

/* Label-tekst -> 0-based index binnen enum e. Case-insensitive
 * (PG enum-labels zijn case-sensitive, maar sweep gebruikt lowercase;
 * ci-match houdt de live-stack tolerant). -1 = geen label van e. */
int64_t ndb842_index_of(int64_t e, const char* label, int64_t label_len) {
    if (e < 0 || e >= g842_count) return -1;
    for (int64_t i = 0; i < g842_nlabels[e]; i++) {
        if (g842_labels[e][i] != NULL &&
            ndb842_ieq(label, label_len, g842_labels[e][i], g842_lablen[e][i]))
            return i;
    }
    return -1;
}

/* 0-based index -> label-tekst (geen kopie; arena-vrije malloc die
 * tot session-einde leeft). 0 = out-of-range. */
int64_t ndb842_label_at(int64_t e, int64_t idx) {
    if (e < 0 || e >= g842_count) return 0;
    if (idx < 0 || idx >= g842_nlabels[e]) return 0;
    return (int64_t)(intptr_t)g842_labels[e][idx];
}

/* Aantal labels (enum_range/unnest) en FIRST-macro-achtige toegang. */
int64_t ndb842_nlabels(int64_t e) {
    if (e < 0 || e >= g842_count) return -1;
    return g842_nlabels[e];
}

/* ndb842_type_code: SQL-type-code voor enum e = 200+e. Bestaat-al-
 * check voor CREATE TABLE (matcht de parser-side lookup). */
int64_t ndb842_type_code(int64_t e) {
    if (e < 0 || e >= g842_count) return 0;
    return 200 + e;
}

/* Was de input een geldig label? (INSERT 22P02-check, executor-gate) */
int64_t ndb842_is_valid_label(int64_t e, const char* label, int64_t label_len) {
    return ndb842_index_of(e, label, label_len) >= 0 ? 1 : 0;
}

/* internal-ref: DROP TYPE — registry-unregister. Tombstone i.p.v. compactie
 * (ids schuiven niet: bestaande 200+e-codes in coldefs blijven geldig;
 * her-CREATE krijgt een nieuw id: append-only op g842_count, dode
 * slots blijven bezet = never-recycle). Retourneert 1 = weg,
 * -1 = ongeldige id. */
static int64_t g842_dead[NDB842_MAX_ENUMS];

int64_t ndb977_unregister(int64_t e) {
    if (e < 0 || e >= g842_count) return -1;
    if (g842_dead[e]) return 1;  /* idempotent */
    for (int64_t i = 0; i < g842_nlabels[e]; i++) {
        if (g842_labels[e][i]) { ndb7_free((int64_t)(intptr_t)g842_labels[e][i]); g842_labels[e][i] = NULL; }
        g842_lablen[e][i] = 0;
    }
    g842_nlabels[e] = 0;
    if (g842_names[e]) { ndb7_free((int64_t)(intptr_t)g842_names[e]); g842_names[e] = NULL; }
    g842_namelen[e] = 0;
    g842_dead[e] = 1;
    return 1;
}

/* internal-ref: enum-id -> alive-vlag voor de wire-catalog (pg_type/pg_enum
 * tonen geen tombstones). */
int64_t ndb977_is_alive(int64_t e) {
    if (e < 0 || e >= g842_count) return 0;
    return g842_dead[e] ? 0 : 1;
}

/* Kolom->enum map: (columns-array ptr, col_idx) -> enum_id. De kolom
 * zelf blijft type_id=2 (TEXT-opslag; alle bestaande free/persist/
 * render-paden onaangeroerd); enum-gedrag (validatie, sortering,
 * min/max, wire-OID) raadpleegt deze map. 64 slots, vast. */
#define NDB842_MAX_COLMAP 64
static int64_t g842_colmap_cols[NDB842_MAX_COLMAP];
static int64_t g842_colmap_idx[NDB842_MAX_COLMAP];
static int64_t g842_colmap_enum[NDB842_MAX_COLMAP];
static int64_t g842_colmap_n = 0;

void ndb842_map_col(int64_t columns_ptr, int64_t col_idx, int64_t e) {
    if (e < 0 || columns_ptr == 0) return;
    for (int64_t i = 0; i < g842_colmap_n; i++) {
        if (g842_colmap_cols[i] == columns_ptr && g842_colmap_idx[i] == col_idx) {
            g842_colmap_enum[i] = e;
            return;
        }
    }
    if (g842_colmap_n >= NDB842_MAX_COLMAP) return;
    g842_colmap_cols[g842_colmap_n] = columns_ptr;
    g842_colmap_idx[g842_colmap_n] = col_idx;
    g842_colmap_enum[g842_colmap_n] = e;
    g842_colmap_n++;
}

int64_t ndb842_col_enum(int64_t columns_ptr, int64_t col_idx) {
    for (int64_t i = 0; i < g842_colmap_n; i++) {
        if (g842_colmap_cols[i] == columns_ptr && g842_colmap_idx[i] == col_idx)
            return g842_colmap_enum[i];
    }
    return -1;
}

/* internal-ref: colmap-schoonmaak voor enum e (alle entries met
 * g842_colmap_enum == e). Compactie is hier veilig: (columns_ptr,
 * col_idx)-paren zijn uniek per fysieke kolom en niemand houdt
 * colmap-indexen vast (alle toegang via ndb842_col_enum lookup). */
void ndb977_purge_colmap_enum(int64_t e) {
    int64_t w = 0;
    for (int64_t i = 0; i < g842_colmap_n; i++) {
        if (g842_colmap_enum[i] == e) continue;
        if (w != i) {
            g842_colmap_cols[w] = g842_colmap_cols[i];
            g842_colmap_idx[w] = g842_colmap_idx[i];
            g842_colmap_enum[w] = g842_colmap_enum[i];
        }
        w++;
    }
    g842_colmap_n = w;
}

/* internal-ref: INSERT-foutstatus (sticky per statement; executor reset vóór
 * evaluatie en leest na coercie). Berichtvorm exact PG 22P02:
 *   invalid input value for enum mood: "angry"
 */
int64_t ndb842_insert_error() { return g842_insert_err; }
void    ndb842_insert_error_reset() { g842_insert_err = 0; g842_insert_err_e = -1; g842_insert_err_val = 0; }
/* internal-ref: cast-pad zet dezelfde error-context (gedeelde msg-bouw). */
void    ndb842_cast_error_set(int64_t e, int64_t val) {
    g842_insert_err = 1; g842_insert_err_e = e; g842_insert_err_val = val;
}
int64_t ndb842_insert_error_msg() {
    if (!g842_insert_err || g842_insert_err_e < 0) return 0;
    const char* en = g842_names[g842_insert_err_e];
    const char* ev = (const char*)(intptr_t)g842_insert_err_val;
    if (!en || !ev) return 0;
    char buf[512];
    int n = snprintf(buf, sizeof buf, "invalid input value for enum %s: \"%s\"",
                     en, ev);
    if (n <= 0) return 0;
    char* m = (char*)malloc((size_t)n + 1);
    if (!m) return 0;
    memcpy(m, buf, (size_t)n + 1);
    return (int64_t)(intptr_t)m;
}

/* internal-ref: PG-array_out-tekst van labels [lo..hi] (incl.). hi<lo -> "{}".
 * Geretourneerde malloc-string leeft tot session-einde (registry-arena). */
int64_t ndb842_range_text(int64_t e, int64_t lo, int64_t hi) {
    if (e < 0 || e >= g842_count) return 0;
    if (hi < lo) {
        char* emp = (char*)malloc(3);
        if (!emp) return 0;
        emp[0] = '{'; emp[1] = '}'; emp[2] = '\0';
        return (int64_t)(intptr_t)emp;
    }
    if (lo < 0) lo = 0;
    if (hi >= g842_nlabels[e]) hi = g842_nlabels[e] - 1;
    size_t cap = 16;
    for (int64_t i = lo; i <= hi; i++) {
        if (g842_labels[e][i]) cap += (size_t)g842_lablen[e][i] + 4;
    }
    char* buf = (char*)malloc(cap);
    if (!buf) return 0;
    size_t w = 0;
    buf[w++] = '{';
    for (int64_t i = lo; i <= hi; i++) {
        if (i > lo) buf[w++] = ',';
        const char* s = g842_labels[e][i];
        int64_t L = g842_lablen[e][i];
        for (int64_t j = 0; j < L; j++) {
            char c = s[j];
            if (c == '"' || c == '\\') buf[w++] = '\\';
            buf[w++] = c;
        }
    }
    buf[w++] = '}';
    buf[w] = '\0';
    return (int64_t)(intptr_t)buf;
}

/* internal-ref-E r9: GUC-store — C-kant. Wordt geappend aan ndb_fast_stubs.c */

#define N658_GUC_MAX 4
static char *g_guc658_names[N658_GUC_MAX];
static char *g_guc658_vals[N658_GUC_MAX];
static int g_guc658_n = 0;

static int ndb658_slot(const char *name, int64_t name_len) {
    for (int i = 0; i < g_guc658_n; i++) {
        if (g_guc658_names[i] && strlen(g_guc658_names[i]) == (size_t)name_len
            && strncmp(g_guc658_names[i], name, (size_t)name_len) == 0) {
            return i;
        }
    }
    return -1;
}

int64_t ndb658_guc_set(const char *name, int64_t name_len,
                       const char *val, int64_t val_len) {
    if (!name || name_len <= 0 || !val || val_len < 0) return 0;
    int slot = ndb658_slot(name, name_len);
    if (slot >= 0) {
        char *nv = (char *)malloc((size_t)val_len + 1);
        if (!nv) return 0;
        memcpy(nv, val, (size_t)val_len);
        nv[val_len] = 0;
        ndb7_free((int64_t)(intptr_t)g_guc658_vals[slot]);
        g_guc658_vals[slot] = nv;
        return 1;
    }
    if (g_guc658_n >= N658_GUC_MAX) return 0;
    char *nk = (char *)malloc((size_t)name_len + 1);
    char *nv = (char *)malloc((size_t)val_len + 1);
    if (!nk || !nv) { ndb7_free((int64_t)(intptr_t)nk); ndb7_free((int64_t)(intptr_t)nv); return 0; }
    memcpy(nk, name, (size_t)name_len);
    nk[name_len] = 0;
    memcpy(nv, val, (size_t)val_len);
    nv[val_len] = 0;
    g_guc658_names[g_guc658_n] = nk;
    g_guc658_vals[g_guc658_n] = nv;
    g_guc658_n++;
    return 1;
}

char *ndb658_guc_get(const char *name, int64_t name_len) {
    int slot = ndb658_slot(name, name_len);
    return slot >= 0 ? g_guc658_vals[slot] : NULL;
}

void ndb658_guc_reset(void) {
    for (int i = 0; i < g_guc658_n; i++) {
        ndb7_free((int64_t)(intptr_t)g_guc658_vals[i]);
        ndb7_free((int64_t)(intptr_t)g_guc658_names[i]);
        g_guc658_vals[i] = NULL;
        g_guc658_names[i] = NULL;
    }
    g_guc658_n = 0;
}


/* internal-ref-E r12: PG-bericht voor current_setting-miss (42704). Leest de
 * door de eval-tak opgeslagen param (g_658_param) — we lezen die via de
 * NC-globals met een eigen kopie hier: simpelste = de eval-tak slaat
 * ook direct in een C-slot op. */
static char *g_658_last_param = NULL;
void ndb658_set_last_param(const char *s, int64_t n) {
    ndb7_free((int64_t)(intptr_t)g_658_last_param);
    g_658_last_param = malloc((size_t)n + 1);
    if (!g_658_last_param) return;
    memcpy(g_658_last_param, s, (size_t)n);
    g_658_last_param[n] = 0;
}
const char *ndb658_render_param_err(void) {
    static char buf[160];
    if (g_658_last_param) {
        snprintf(buf, sizeof buf,
                 "unrecognized configuration parameter \"%s\"",
                 g_658_last_param);
    } else {
        snprintf(buf, sizeof buf,
                 "unrecognized configuration parameter");
    }
    return buf;
}

/* internal-ref: pg_relation_size(rows) — pagina-benadering. Orakel PG18.1:
 * lege/nagenoeg lege tabel -> 8192 (1 pagina, default block size).
 * Rijen-afhankelijk: ~90 rijen per 8kB-pagina (72-byte rows + overhead,
 * conservative). Alleen gehele pagina's tellen (PG talt ook alleen
 * hele pages). */
int64_t ndb834_relsize(int64_t rows) {
    if (rows <= 0) return 0;
    int64_t pages = (rows + 89) / 90;
    return pages * 8192;
}

/* ======== internal-ref: executor-cancel-hook (statement_timeout-preemption) ========
 *
 * PG-compat-grens uit internal-ref: de executor-epoch (execute+render onder
 * shared.lock, synchroon op de handler-thread) was ononderbreekbaar, dus
 * de wire-watchdog moest na 57014 de socket sluiten (wire-desync-val).
 * PG laat de sessie na een statement-timeout léven.
 *
 * Mechanisme: thread-local deadline (ns, CLOCK_MONOTONIC). De wire laadt
 * per sessie/thread een deadline VÓÓR de executor-epoch; de executor
 * checkt die op coarse checkpoints in zijn scan-lussen (read-paden:
 * per-rij; DML: per 256 rijen — grace vóór discard). Bij deadline-return
 * geeft de executor een error-resultset ("canceling statement due to
 * statement timeout"); de wire stuurt dan géén frames (de watchdog deed
 * dat al op het deadline-moment) maar laat de verbinding open.
 *
 * Thread-local = race-vrij: de executor draait synchroon op precies de
 * thread die de deadline armt; andere handler-threads en scratch-probes
 * zonder arm zien 0 = nooit gecancelled. Geen globale mutex nodig.
 * pg_cancel_backend-vorm (flag van een andere thread) kan hier niet op
 * dit mechanisme — die blijft socket-close (geen executor-hook op een
 * andere thread zijn epoch afbreken; zie ticket known-grens).
 */
static __thread int64_t g_noo741_deadline_ns = 0;
static __thread int64_t g_noo741_canceled = 0;

/* Deadline (ns CLOCK_MONOTONIC-absolute) laden; 0 = niet gewapend
 * (default: geen enkele check kost ook maar een vergelijking tegen 0).
 * internal-ref r2: de caller (pg-wire) berekent de deadline als
 * now + timeout-ms — de SOM is schaal-ongevoelig zolang both kanten
 * dezelfde klok gebruiken. Om klok-epoch-verschil tussen Python
 * time.monotonic() en C clock_gettime(CLOCK_MONOTONIC) uit te sluiten
 * (gemeten: Py+1ms gaf past_deadline()=0 na 10ms wachten), levert
 * ndb741_now_ns() de C-klok en rekent de caller met delta's. */
void ndb741_arm_deadline(int64_t deadline_ns) {
    g_noo741_deadline_ns = deadline_ns;
    g_noo741_canceled = 0;
}

/* C-klok (CLOCK_MONOTONIC, ns) — de wire rekent: deadline =
 * ndb741_now_ns() + ms*1e6. */
int64_t ndb741_now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL
         + (int64_t)ts.tv_nsec;
}

/* =========================================================================
 * internal-ref: ndb1293_now_unix — epoch-seconds (wall clock) voor de
 * hash-chained mutatie-ledger. ndb741_now_ns is CLOCK_MONOTONIC (goed
 * voor deadlines, maar geen absolute tijd); ndb_now_stamp rendert TEXT.
 * De ledger heeft integer epoch-seconden nodig per entry.
 * ========================================================================= */
int64_t ndb1293_now_unix(void) {
    return (int64_t)time(NULL);
}

/* Epoch klaar (of nooit gewapend): deadline wissen + cancel-toestand
 * resetten. De wire roept dit in een finally VÓÓR verdere sends. */
void ndb741_clear_deadline(void) {
    g_noo741_deadline_ns = 0;
    g_noo741_canceled = 0;
}

/* Coarse checkpoint: nu >= deadline? (alleen zinvol als gewapend;
 * ongewapend = 0 = loop loopt onverkort door). */
int64_t ndb741_past_deadline(void) {
    if (g_noo741_deadline_ns == 0) return 0;
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    int64_t now = (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
    return (now >= g_noo741_deadline_ns) ? 1 : 0;
}

/* Heeft een checkpoint op deze thread de deadline gezien? (Voor de
 * api-laag/wire: onderscheid timeout-cancel t.o.v. gewone errors.) */
int64_t ndb741_was_canceled(void) {
    return g_noo741_canceled;
}

/* Cancel-marker zetten (alleen intern gebruikt door executor-vroeg-
 * returns via ndb741_cancel_result; gescheiden gehouden zodat de wire
 * de marker expliciet kan markeren bij de grace-discard-route). */
void ndb741_mark_canceled(void) {
    if (g_noo741_deadline_ns != 0) g_noo741_canceled = 1;
}

/* array_remove(arr, needle) -> nieuwe array_out-tekst zonder needle */
int64_t ndb646_remove(const char* s, const char* needle) {
    if (s == NULL) return 0;
    int64_t n = ndb697_count(s);
    if (n < 0) return 0;
    int64_t nl = (int64_t)strlen(needle);
    int64_t cap = (int64_t)strlen(s) + 4;
    char* out = (char*)malloc((size_t)cap);
    if (!out) return 0;
    int64_t op = 0, i;
    int64_t isnull = 0;
    int first = 1;
    out[op++] = '{';
    for (i = 1; i <= n; i++) {
        int64_t ev = ndb697_sub_ex(s, i, &isnull);
        if (isnull == 1 || ev == 0) continue;
        const char* e = (const char*)(intptr_t)ev;
        int64_t el = (int64_t)strlen(e);
        int match = (el == nl && strncmp(e, needle, (size_t)nl) == 0);
        if (!match) {
            if (!first) out[op++] = ',';
            memcpy(out + op, e, (size_t)el);
            op += el;
            first = 0;
        }
        ndb7_free((int64_t)(intptr_t)(void*)(intptr_t)ev);
    }
    out[op++] = '}';
    out[op] = 0;
    return (int64_t)(intptr_t)out;
}

/* array_append(arr, elem): '{1,2}' + '3' -> '{1,2,3}'
 * array_prepend(elem, arr): '0' + '{1,2}' -> '{0,1,2}'
 * elem = reeds gerenderde element-tekst (executor rendert eerst). */
int64_t ndb646_append_prepend(const char* s, const char* elem, int64_t prepend) {
    if (s == NULL) return 0;
    if (s[0] != '{') return 0;
    int64_t sl = (int64_t)strlen(s);
    int64_t el = (int64_t)strlen(elem);
    int64_t cap = sl + el + 8;
    char* out = (char*)malloc((size_t)cap);
    if (!out) return 0;
    int64_t op = 0;
    out[op++] = '{';
    if (prepend == 1) {
        memcpy(out + op, elem, (size_t)el);
        op += el;
        /* inner van s zonder de braces; komma als s non-leeg is */
        int64_t inner_len = sl - 2;
        if (inner_len > 0) {
            out[op++] = ',';
            memcpy(out + op, s + 1, (size_t)inner_len);
            op += inner_len;
        }
    } else {
        int64_t inner_len = sl - 2;
        if (inner_len > 0) {
            memcpy(out + op, s + 1, (size_t)inner_len);
            op += inner_len;
            out[op++] = ',';
        }
        memcpy(out + op, elem, (size_t)el);
        op += el;
    }
    out[op++] = '}';
    out[op] = 0;
    return (int64_t)(intptr_t)out;
}

/* array_cat(l, r): '{1,2}' + '{3,4}' -> '{1,2,3,4}' */
int64_t ndb646_cat(const char* l, const char* r) {
    if (l == NULL || r == NULL) return 0;
    if (l[0] != '{' || r[0] != '{') return 0;
    int64_t ll = (int64_t)strlen(l);
    int64_t rl = (int64_t)strlen(r);
    int64_t cap = ll + rl + 4;
    char* out = (char*)malloc((size_t)cap);
    if (!out) return 0;
    int64_t op = 0;
    out[op++] = '{';
    int64_t li = ll - 2;
    if (li > 0) {
        memcpy(out + op, l + 1, (size_t)li);
        op += li;
        out[op++] = ',';
    }
    int64_t ri = rl - 2;
    if (ri > 0) {
        memcpy(out + op, r + 1, (size_t)ri);
        op += ri;
    }
    out[op++] = '}';
    out[op] = 0;
    return (int64_t)(intptr_t)out;
}

/* ndb646_unnest_at(arr-tekst, idx) -> element-tekst of 0 (NULL/uit) */
int64_t ndb646_unnest_at(const char* s, int64_t idx) {
    int64_t isnull = 0;
    int64_t v = ndb697_sub_ex(s, idx, &isnull);
    if (isnull == 1) return 0;
    return v;
}

/* ndb646_bit_length(s): lengte van de bits-tekst (varlena-vrij hier) */
int64_t ndb646_bit_length(const char* s) {
    if (s == NULL) return -1;
    int64_t n = (int64_t)strlen(s);
    int64_t i, cnt = 0;
    for (i = 0; i < n; i++) {
        if (s[i] == '0' || s[i] == '1') cnt++;
        else return -1;  /* geen bits-tekst */
    }
    return cnt;
}

/* internal-ref: digits-tekst -> i64 (unnest int-array cel-render). */
int64_t ndb646_parse_i64(const char* s) {
    if (s == NULL) return 0;
    int64_t sign = 1, v = 0;
    const char* p = s;
    if (*p == '-') { sign = -1; p++; }
    else if (*p == '+') { p++; }
    while (*p >= '0' && *p <= '9') { v = v * 10 + (*p - '0'); p++; }
    return sign * v;
}

/* internal-ref: B'...'-body validatie: alléén 0/1-bytes. */
int64_t ndb646_bits_ok(const char* s, int64_t len) {
    if (s == NULL) return 0;
    int64_t i;
    for (i = 0; i < len; i++) {
        if (s[i] != '0' && s[i] != '1') return 0;
    }
    return 1;
}

/* internal-ref experiment: gelekte 64KB-blokken bijhouden (never-freed) */
void noo1007_leak_mark(void* raw, uint32_t nslots) {
    (void)nslots;
    extern int noo1007_keepalive;
    noo1007_keepalive++;
    /* houd het blok levenslang vast */
    static void* keep[65536];
    static uint32_t keep_n = 0;
    if (keep_n < 65536) keep[keep_n++] = raw;
}
int noo1007_keepalive = 0;
