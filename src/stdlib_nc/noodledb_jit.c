// noodledb_jit.c -- internal-ref JIT Query Compilation: C runtime
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Werkt samen met noodledb_jit.nc (NC-zijde: hot detectie + plan glue) en
// noodledb_sql_executor.nc (calling point in ndb_exec_select).
//
// Pipeline per hot query:
//   1. NC zijde (ndb_jit_plan_from_ast) extraheert een predicaat-expressie-
//      boom uit de WHERE AST (AND/OR/NOT + col OP literal, INTEGER + REAL)
//      plus de projectie-kolommen.
//   2. Hier: specialized C source genereren (literals baked-in, echte
//      SqlRow layout: rowid@0 data@8 num_cols@16 next@24 xmin@32 xmax@40),
//      clang -O2 -march=native, dlopen, LRU cache (16 slots).
//   3. Volgende executies zelfde patroon: directe native call die de
//      linked list scant en het ResultSet buffer vult. Geen AST walk,
//      geen kolomnaam-resolutie, geen dispatch per rij.
//
// Layout offsets zijn geverifieerd tegen ndb_fast_stubs.c
// (NDB_ROW_XMIN_OFF=32, NDB_ROW_XMAX_OFF=40) en noodledb_sql.nc struct.
//
// Geen Python. Pure C net als ndb_columnar.c / ndb_vectorized.c.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#include <dlfcn.h>
#include <sys/time.h>
#include <sys/stat.h>
#include <errno.h>

// ========================================
// Kernel expressie contract (sync met noodledb_jit.nc)
// ========================================
// node: [opcode|type|colidx|literal_bits|child_l|child_r] (6 x int64)
//   leaf:   opcode = TK_OP_* (14=EQ 15=NE 16=LT 17=GT 18=LE 19=GE)
//           type   = 1 (INT) of 2 (REAL), children = -1
//   inner:  opcode = 100=AND 101=OR 102=NOT, child_l/cr = node index
#define JIT_OP_AND 100
#define JIT_OP_OR  101
#define JIT_OP_NOT 102
#define JIT_T_INT  1
#define JIT_T_REAL 2

#define JIT_MAX_NODES   32
#define JIT_MAX_COLS    16
#define JIT_CACHE_MAX   16
#define JIT_MAX_RESULT  (1 << 20)

// SqlRow byte offsets (bewezen: ndb_fast_stubs.c MVCC offsets)
#define ROW_OFF_DATA 8
#define ROW_OFF_NEXT 24
#define ROW_OFF_XMAX 40

typedef struct {
    int64_t op, type, col, lit, cl, cr;
} JitPredNode;

typedef struct {
    JitPredNode nodes[JIT_MAX_NODES];
    int64_t n_nodes;
    int64_t out_cols[JIT_MAX_COLS];
    int64_t n_out;
    int64_t limit_val;   // 0 = geen limit
} JitQueryPlan;

// ========================================
// State
// ========================================
// NOO-3325: default AAN (adaptief). Hot-detectie (drempel+autotune) +
// yield-guard + persist-cache beslissen per query of JIT zich terugverdient:
// koude/eénmalige vormen betalen nooit compile-kost, herhaalde zware scans
// wel. Noodrem zónder rebuild: env NC_JIT=0 (hard uit, wint van PRAGMA) of
// PRAGMA jit=0 tijdens runtime.
static int64_t g_jit_on = 1;
// -1 = env nog niet gelezen, 0 = geen noodrem, 1 = NC_JIT=0 (hard uit)
static int64_t g_jit_env_block = -1;

static int64_t ndb_jit_env_blocked(void) {
    if (g_jit_env_block < 0) {
        const char *e = getenv("NC_JIT");
        g_jit_env_block = (e != NULL && e[0] == '0' && e[1] == '\0') ? 1 : 0;
    }
    return g_jit_env_block;
}
static int64_t g_jit_compiles = 0;
static int64_t g_jit_hits = 0;
static int64_t g_jit_misses = 0;
static double  g_jit_compile_ms = 0.0;
static char    g_jit_last_error[256] = "";

typedef struct {
    int64_t active;
    uint64_t pattern_hash;
    JitQueryPlan plan;
    void*   dl;
    int64_t (*kernel)(const unsigned char*, int64_t, int64_t*, int64_t, const int64_t*);
    int64_t last_used;
} JitCacheEntry;

static JitCacheEntry g_jit_cache[JIT_CACHE_MAX];
static int64_t g_jit_clock = 0;

void ndb_jit_enable(int64_t on) {
    // NOO-3325: NC_JIT=0 = noodrem, wint van PRAGMA jit=1 (terugdraaien
    // zonder rebuild en zonder engine-aanpassing).
    if (ndb_jit_env_blocked()) { g_jit_on = 0; return; }
    g_jit_on = on;
}
int64_t ndb_jit_enabled(void) {
    if (ndb_jit_env_blocked()) return 0;
    return g_jit_on;
}
int64_t ndb_jit_last_error_c(void) { return (int64_t)(intptr_t)g_jit_last_error; }

// int64 -> IEEE754 f64 bits (NC kan geen float casts; executor gebruikt
// dit voor INT-literal vs REAL-kolom predikaten)
int64_t ndb_jit_i2f(int64_t v) {
    double d = (double)v;
    int64_t bits;
    memcpy(&bits, &d, 8);
    return bits;
}

// DEBUG (internal-ref): laatste bail-out stage van ndb_jit_try_select
static int64_t g_jit_dbg_stage = 0;
static int64_t g_jit_dbg_tries = 0;
// internal-ref debug: log laatste sql bij stage-2 bail (0=uit)
static int64_t g_jit_dbg_sql_log = 0;
void ndb_jit_dbg_note(int64_t stage) {
    g_jit_dbg_stage = stage;
}
void ndb_jit_dbg_try(void) { g_jit_dbg_tries++; }
int64_t ndb_jit_dbg_stage_get(void) { return g_jit_dbg_stage; }
int64_t ndb_jit_dbg_tries_get(void) { return g_jit_dbg_tries; }

// internal-ref JIT-5: exec-mode van de laatste kernel-executie via exec_c2 /
// insert_batch_c: 1 = compiled kernel draaide, 0 = geinterpreteerd.
// EXPLAIN ANALYZE leest dit direct na de inner execute.
static int64_t g_jit_last_exec_mode = 0;
int64_t ndb_jit_last_exec_mode(void) { return g_jit_last_exec_mode; }
void ndb_jit_dbg_sqllog_set(int64_t on) { g_jit_dbg_sql_log = on; }

void ndb_jit_reset(void) {
    for (int i = 0; i < JIT_CACHE_MAX; i++) {
        if (g_jit_cache[i].dl) dlclose(g_jit_cache[i].dl);
        memset(&g_jit_cache[i], 0, sizeof(JitCacheEntry));
    }
    g_jit_compiles = g_jit_hits = g_jit_misses = 0;
    g_jit_compile_ms = 0.0;
    g_jit_last_error[0] = 0;
    g_jit_last_exec_mode = 0;   // internal-ref: deterministische tests
}

void ndb_jit_stats(int64_t* compiles, int64_t* hits, int64_t* misses,
                   int64_t* compile_ms, int64_t* cache_size) {
    if (compiles)   *compiles = g_jit_compiles;
    if (hits)       *hits = g_jit_hits;
    if (misses)     *misses = g_jit_misses;
    if (compile_ms) *compile_ms = (int64_t)g_jit_compile_ms;
    if (cache_size) {
        int64_t n = 0;
        for (int i = 0; i < JIT_CACHE_MAX; i++) if (g_jit_cache[i].active) n++;
        *cache_size = n;
    }
}

static double now_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec * 1000.0 + tv.tv_usec / 1000.0;
}

// internal-ref: microsecond-klok voor per-query executietijden (hot-detectie).
int64_t ndb_jit_now_us(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (int64_t)tv.tv_sec * 1000000LL + (int64_t)tv.tv_usec;
}

// ========================================
// Pattern hash (structuur, GEEN literals — zelfde patroon met andere
// literal hergebruikt de gecompildeerde kernel NIET; literals zitten in
// de hash zodat elke nieuwe literal-set opnieuw compileert. Dit is een
// bewuste keuze: SQL queries met literal-waarden herhalen exact.)
//
// internal-ref FIX: FNV-1a overloopt signed int64 -> NEGATIEVE hash. De oude
// code formatteerde %lld, waardoor kernelsymbool "ndb_jit_kernel_-2613..."
// een ongeldige C-identifier werd en clang ALTIJD faalde (compiles=0).
// Nu: uint64_t hash + %llu — altijd een geldig symbool.
// ========================================
// internal-ref/JIT-2: STRUCTUUR-hash — literals (nodes[i].lit) en limit_val
// zitten er NIET in. Zelfde template met andere literals hergebruikt de
// kernel: literals gaan als params[] runtime-array mee (NCzijde levert
// de bits per executie). Dit elimineert de per-literal ~300ms compiles.
static uint64_t jit_plan_hash(const JitQueryPlan* p) {
    uint64_t h = 14695981039346656037ULL;
    for (int64_t i = 0; i < p->n_nodes; i++) {
        h ^= p->nodes[i].op;   h *= 1099511628211ULL;
        h ^= p->nodes[i].type; h *= 1099511628211ULL;
        h ^= p->nodes[i].col;  h *= 1099511628211ULL;
        h ^= p->nodes[i].cl;   h *= 1099511628211ULL;
        h ^= p->nodes[i].cr;   h *= 1099511628211ULL;
    }
    for (int64_t i = 0; i < p->n_out; i++) {
        h ^= p->out_cols[i];   h *= 1099511628211ULL;
    }
    return h;
}

// ========================================
// C code generatie
// ========================================
// JIT-2: leaf-gegenereerde compare leest de literal uit params[k].
// REAL: bits -> double via jit_p() helper in de gegenereerde source.
static const char* jit_cmp_expr(int op, int t, int64_t col, int64_t k) {
    static char buf[8][256];
    static int rot = 0;
    rot = (rot + 1) % 8;
    char* b = buf[rot];
    if (t == JIT_T_REAL) {
        switch (op) {
            case 14: snprintf(b, 256, "(cells[%lld].r >= jit_p(params,%lld) - 1e-12 && cells[%lld].r <= jit_p(params,%lld) + 1e-12)", (long long)col, (long long)k, (long long)col, (long long)k); break;
            case 15: snprintf(b, 256, "!(cells[%lld].r >= jit_p(params,%lld) - 1e-12 && cells[%lld].r <= jit_p(params,%lld) + 1e-12)", (long long)col, (long long)k, (long long)col, (long long)k); break;
            case 16: snprintf(b, 256, "(cells[%lld].r < jit_p(params,%lld))",  (long long)col, (long long)k); break;
            case 17: snprintf(b, 256, "(cells[%lld].r > jit_p(params,%lld))",  (long long)col, (long long)k); break;
            case 18: snprintf(b, 256, "(cells[%lld].r <= jit_p(params,%lld))", (long long)col, (long long)k); break;
            case 19: snprintf(b, 256, "(cells[%lld].r >= jit_p(params,%lld))", (long long)col, (long long)k); break;
            default: return "0";
        }
    } else {
        switch (op) {
            case 14: snprintf(b, 256, "(cells[%lld].i == params[%lld])", (long long)col, (long long)k); break;
            case 15: snprintf(b, 256, "(cells[%lld].i != params[%lld])", (long long)col, (long long)k); break;
            case 16: snprintf(b, 256, "(cells[%lld].i < params[%lld])",  (long long)col, (long long)k); break;
            case 17: snprintf(b, 256, "(cells[%lld].i > params[%lld])",  (long long)col, (long long)k); break;
            case 18: snprintf(b, 256, "(cells[%lld].i <= params[%lld])", (long long)col, (long long)k); break;
            case 19: snprintf(b, 256, "(cells[%lld].i >= params[%lld])", (long long)col, (long long)k); break;
            default: return "0";
        }
    }
    return b;
}

// JIT-2: param-index teller voor leaf-emissie (array-blad-order =
// links-naar-rechts post-order, identiek aan de emissie-volgorde).
static int64_t g_jit_param_k = 0;

static void jit_emit_node_expr(const JitQueryPlan* p, int64_t idx, char* out, size_t cap) {
    const JitPredNode* n = &p->nodes[idx];
    if (n->cl < 0) {
        int64_t k = g_jit_param_k++;
        snprintf(out, cap, "%s", jit_cmp_expr((int)n->op, (int)n->type, n->col, k));
        return;
    }
    char l[1024], r[1024];
    if (n->op == JIT_OP_NOT) {
        jit_emit_node_expr(p, n->cl, l, sizeof l);
        snprintf(out, cap, "!(%s)", l);
        return;
    }
    jit_emit_node_expr(p, n->cl, l, sizeof l);
    jit_emit_node_expr(p, n->cr, r, sizeof r);
    snprintf(out, cap, "((%s) %s (%s))", l, n->op == JIT_OP_AND ? "&&" : "||", r);
}

static void jit_gen_source(const JitQueryPlan* p, char* src, size_t cap, uint64_t hash) {
    char expr[2048];
    g_jit_param_k = 0;
    jit_emit_node_expr(p, 0, expr, sizeof expr);
    int64_t n_params = g_jit_param_k;

    char proj_decl[1024] = "";
    char proj_copy[1024] = "";
    int off = 0;
    for (int64_t i = 0; i < p->n_out; i++) {
        off += snprintf(proj_decl + off, sizeof(proj_decl) - off,
                        "    const int64_t* c%lld_p = (const int64_t*)*(int64_t const*)(rp + 8) + %lld;\n",
                        (long long)i, (long long)p->out_cols[i]);
    }
    off = 0;
    for (int64_t i = 0; i < p->n_out; i++) {
        off += snprintf(proj_copy + off, sizeof(proj_copy) - off,
                        "            out[n * %lld + %lld] = *c%lld_p;\n",
                        (long long)p->n_out, (long long)i, (long long)i);
    }

    snprintf(src, cap,
        "// internal-ref JIT kernel (pattern hash %llu) — auto-generated\n"
        "#include <stdint.h>\n"
        "typedef union { int64_t i; double r; } jit_cell;\n"
        "// SqlRow: rowid@0 data@8 num_cols@16 next@24 xmin@32 xmax@40 (bytes)\n"
        "static double jit_p(const int64_t* p, int64_t k) { double d; __builtin_memcpy(&d, &p[k], 8); return d; }\n"
        "int64_t ndb_jit_kernel_%llu(const unsigned char* first_row, int64_t limit,\n"
        "                            int64_t* out, int64_t max_rows, const int64_t* params) {\n"
        "    (void)params;\n"
        "    const jit_cell* cells;\n"
        "    int64_t n = 0;\n"
        "    const int64_t lim = (limit > 0 && limit < max_rows) ? limit : max_rows;\n"
        "    for (const unsigned char* rp = first_row; rp && n < lim;) {\n"
        "        if (*(int64_t*)(rp + 40) == 0) {   /* xmax==0: zichtbaar (autocommit) */\n"
        "            cells = (const jit_cell*)*(int64_t const*)(rp + 8);\n"
        "%s"
        "            if (%s) {\n"
        "%s"
        "                n++;\n"
        "            }\n"
        "        }\n"
        "        rp = *(const unsigned char* const*)(rp + 24);  /* next */\n"
        "    }\n"
        "    return n;\n"
        "}\n",
        (unsigned long long)hash, (unsigned long long)hash, proj_decl, expr, proj_copy);
}

// ========================================
// Cache + compile + load
// ========================================
static JitCacheEntry* jit_cache_get(uint64_t pattern_hash) {
    for (int i = 0; i < JIT_CACHE_MAX; i++) {
        if (g_jit_cache[i].active && g_jit_cache[i].pattern_hash == pattern_hash) {
            g_jit_clock++;
            g_jit_cache[i].last_used = g_jit_clock;
            g_jit_hits++;
            return &g_jit_cache[i];
        }
    }
    g_jit_misses++;
    return NULL;
}

static JitCacheEntry* jit_cache_slot(void) {
    int64_t best = -1;
    int64_t best_t = INT64_MAX;
    for (int i = 0; i < JIT_CACHE_MAX; i++) {
        if (!g_jit_cache[i].active) return &g_jit_cache[i];
        if (g_jit_cache[i].last_used < best_t) { best_t = g_jit_cache[i].last_used; best = i; }
    }
    if (g_jit_cache[best].dl) dlclose(g_jit_cache[best].dl);
    memset(&g_jit_cache[best], 0, sizeof(JitCacheEntry));
    return &g_jit_cache[best];
}

// ========================================
// internal-ref (JIT-4): Compiled query cache manager
// ========================================
// Vier garanties bovenop de ronde-1 in-memory LRU:
//
// 1. CACHE KEY met schema-fingerprint: de kernel leest rows via byte-
//    offsets (cells[col]) — kolom volgorde/type bepaalt semantiek. De
//    key = structuur-hash XOR per-table schema-fingerprint (live uit
//    SqlTable gelezen: kolom-namen + types + num_columns). DDL die ook
//    maar iets verandert -> andere fingerprint -> nooit een stale
//    kernel, zelfs als een DDL-vorm een notify zou missen.
// 2. DISK CACHE (persist, default AAN): gecompileerde .dylib in een
//    cache-dir. compile 1x, run altijd — ook na restart. Bij load wordt
//    de fingerprint opnieuw gecheckt (defense in depth), en het artefact
//    is atomair geschreven (compile -> tmp -> rename).
// 3. LRU MET RESIDENT-MB PLAFOND: evictie niet alleen op slot-count
//    maar ook op totaal resident geheugen (dlclose geeft de mapping
//    terug aan het OS). Geplinde (mid-execution) entries worden
//    overgeslagen — pinning.
// 4. INVALIDATIE: ndb_jit_on_ddl(table) schoont in-memory entries van
//    die tabel; PRAGMA jit_cache_clear wist alles incl. schijf.

// live fingerprint van een SqlTable:
//   name@0 name_len@8 columns@16 num_columns@24 (bytes)
//   SqlColumn: 72 bytes, name@0 name_len@8 type_id@16
static uint64_t jit_schema_fp(int64_t table) {
    if (!table) return 0;
    const char* nm = *(const char* const*)(intptr_t)(table + 0);
    int64_t nlen = *(const int64_t*)(intptr_t)(table + 8);
    int64_t columns = *(const int64_t*)(intptr_t)(table + 16);
    int64_t ncols = *(const int64_t*)(intptr_t)(table + 24);
    uint64_t h = 14695981039346656037ULL;
    #define FPX(v) do { h ^= (uint64_t)(v); h *= 1099511628211ULL; } while (0)
    for (int64_t i = 0; i < nlen && i < 256 && nm; i++) FPX(nm[i]);
    FPX(nlen);
    FPX(ncols);
    for (int64_t c = 0; c < ncols && c < 128 && columns; c++) {
        const char* cn = *(const char* const*)(intptr_t)(columns + c * 72 + 0);
        int64_t cnl = *(const int64_t*)(intptr_t)(columns + c * 72 + 8);
        int64_t ct = *(const int64_t*)(intptr_t)(columns + c * 72 + 16);
        for (int64_t k = 0; k < cnl && k < 128 && cn; k++) FPX(cn[k]);
        FPX(cnl); FPX(ct);
    }
    #undef FPX
    return h;
}

typedef struct {
    int64_t active, pinned;
    uint64_t hash;      // complete cache key (structuur ^ fingerprint)
    uint64_t struct_h;  // structuur-hash deel
    uint64_t fp;        // schema-fingerprint deel
    int64_t table;      // SqlTable pointer (voor fp re-check)
    char sym[64];       // kernel symbool naam
    char path[256];     // cache-dir artefact pad (persist)
    void* dl;
    int64_t (*fn)(void);
    int64_t size_bytes; // dylib bestandsgrootte (resident schatting)
    int64_t last_used;
    int64_t from_disk;  // 1 = geladen van schijf (compile overgeslagen)
} JitPcEntry;

#define JIT_PC_MAX      64
#define JIT_PC_DEFAULT_MB 64
#define JIT_PC_DIR_DEFAULT "/tmp/ndb_jit_cache"

static JitPcEntry g_jit_pc[JIT_PC_MAX];
static int64_t g_jit_pc_clock = 0;
static int64_t g_jit_pc_resident = 0;              // totale size_bytes
static int64_t g_jit_pc_max_bytes = JIT_PC_DEFAULT_MB << 20;
static int64_t g_jit_pc_persist = 1;               // default AAN
static char g_jit_pc_dir[256] = JIT_PC_DIR_DEFAULT;
static int64_t g_jit_pc_dir_ok = 0;                // 1 = dir bestaat/gemaakt
static int64_t g_jit_pc_disk_hits = 0;
static int64_t g_jit_pc_invalidations = 0;
static int64_t g_jit_ins_compiles;   // fwd: gedefinieerd in JIT-3 sectie
static int64_t g_jit_pc_evictions = 0;

void ndb_jit_pc_set_max_mb(int64_t mb) {
    if (mb < 1) mb = 1;
    g_jit_pc_max_bytes = mb << 20;
}
int64_t ndb_jit_pc_max_mb_get(void) { return g_jit_pc_max_bytes >> 20; }

void ndb_jit_pc_set_persist(int64_t on) { g_jit_pc_persist = on ? 1 : 0; }
int64_t ndb_jit_pc_persist_get(void) { return g_jit_pc_persist; }

// Cache-dir instellen (string van NC zijde). Maakt hem met mkdir -p
// semantiek. Lege string = default.
void ndb_jit_pc_set_dir(const char* d, int64_t len) {
    if (!d || len <= 0 || len >= (int64_t)sizeof(g_jit_pc_dir) - 1) return;
    memcpy(g_jit_pc_dir, d, (size_t)len);
    g_jit_pc_dir[len] = 0;
    g_jit_pc_dir_ok = 0;  // opnieuw valideren bij volgende compile
}

static void jit_pc_ensure_dir(void) {
    if (g_jit_pc_dir_ok) return;
    // recursive mkdir: elk pad-segment
    char tmp[256];
    snprintf(tmp, sizeof tmp, "%s", g_jit_pc_dir);
    size_t l = strlen(tmp);
    if (l == 0) return;
    if (tmp[l-1] == '/') tmp[l-1] = 0;
    for (char* p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = 0;
            mkdir(tmp, 0755);
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) == 0 || errno == EEXIST) g_jit_pc_dir_ok = 1;
}

static int64_t jit_pc_file_size(const char* path) {
    struct stat st;
    if (stat(path, &st) == 0 && st.st_size > 0) return (int64_t)st.st_size;
    return 0;
}

// Evict koudste niet-gepinde entry tot resident budget vrij is.
// Pinned entries (mid-execution) worden overgeslagen.
static void jit_pc_evict_to_budget(void) {
    int guard = 0;
    while (g_jit_pc_resident > g_jit_pc_max_bytes && guard++ < JIT_PC_MAX) {
        int64_t best = -1;
        int64_t best_t = INT64_MAX;
        int64_t any_unpinned = 0;
        for (int i = 0; i < JIT_PC_MAX; i++) {
            if (!g_jit_pc[i].active || g_jit_pc[i].pinned) continue;
            any_unpinned = 1;
            if (g_jit_pc[i].last_used < best_t) { best_t = g_jit_pc[i].last_used; best = i; }
        }
        if (!any_unpinned || best < 0) break;   // alles pinned: later opnieuw
        if (g_jit_pc[best].dl) dlclose(g_jit_pc[best].dl);
        g_jit_pc_resident -= g_jit_pc[best].size_bytes;
        if (g_jit_pc_resident < 0) g_jit_pc_resident = 0;
        memset(&g_jit_pc[best], 0, sizeof(JitPcEntry));
        g_jit_pc_evictions++;
    }
}

static JitPcEntry* jit_pc_find(uint64_t h) {
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (g_jit_pc[i].active && g_jit_pc[i].hash == h) {
            g_jit_pc_clock++;
            g_jit_pc[i].last_used = g_jit_pc_clock;
            return &g_jit_pc[i];
        }
    }
    return NULL;
}

// Zoek een entry waarvan de structuur-hash klopt maar de fingerprint
// niet (of andersom) -> stale kandidaat om te hergebruiken.
static JitPcEntry* jit_pc_find_stale_by_struct(uint64_t struct_h) {
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (g_jit_pc[i].active && g_jit_pc[i].struct_h == struct_h &&
            g_jit_pc[i].pinned == 0) {
            return &g_jit_pc[i];
        }
    }
    return NULL;
}

static void jit_pc_drop(JitPcEntry* e) {
    if (!e || !e->active) return;
    if (e->dl) dlclose(e->dl);
    g_jit_pc_resident -= e->size_bytes;
    if (g_jit_pc_resident < 0) g_jit_pc_resident = 0;
    memset(e, 0, sizeof(JitPcEntry));
}

// Artefact van schijf laden als persist aan staat en het bestaat.
// Return entry met dl+fn gezet, of NULL.
static JitPcEntry* jit_pc_try_disk(JitPcEntry* e) {
    if (!g_jit_pc_persist || !g_jit_pc_dir_ok) return NULL;
    int64_t sz = jit_pc_file_size(e->path);
    if (sz <= 0) return NULL;
    void* dl = dlopen(e->path, RTLD_NOW);
    if (!dl) return NULL;
    void* k = dlsym(dl, e->sym);
    if (!k) { dlclose(dl); return NULL; }
    e->dl = dl;
    e->fn = (int64_t (*)(void))k;
    e->size_bytes = sz;
    e->from_disk = 1;
    g_jit_pc_resident += sz;
    g_jit_pc_disk_hits++;
    jit_pc_evict_to_budget();
    return e;
}

static void jit_pc_gen_paths(uint64_t h, char* sym, size_t sym_cap,
                             char* path, size_t path_cap, const char* kind) {
    // Symbool-naam MOET exact overeenkomen met wat de generators emitten:
    // SELECT: ndb_jit_kernel_%llu, INSERT: ndb_jit_ins_kernel_%llu
    if (kind[0] == 'i')   // "ins"
        snprintf(sym, sym_cap, "ndb_jit_ins_kernel_%llu",
                 (unsigned long long)h);
    else
        snprintf(sym, sym_cap, "ndb_jit_kernel_%llu",
                 (unsigned long long)h);
    snprintf(path, path_cap, "%s/%s.dylib", g_jit_pc_dir, sym);
}

// Laad of compileer een kernel. kind = "kern" (SELECT) of "ins" (INSERT).
// struct_h = structuur-hash (plan/map), table = SqlTable int (fingerprint).
// compile_fn: callback die de C source schrijft naar c_path; krijgt de
// VOLLEDIGE cache-hash mee zodat het kernel-symbool overeenkomt met e->sym.
typedef int (*jit_pc_compile_t)(const char* c_path, uint64_t hash, void* ctx);

static JitPcEntry* jit_pc_get(uint64_t struct_h, int64_t table,
                              const char* kind,
                              jit_pc_compile_t compile_fn, void* ctx) {
    uint64_t fp = jit_schema_fp(table);
    uint64_t h = struct_h ^ (fp * 1099511628211ULL);

    JitPcEntry* e = jit_pc_find(h);
    if (e) {
        // internal-ref: pc-cache hit = kernel-executie via de manager
        g_jit_hits++;
        return e;   // bestaat al (memory hit)
    }

    // Stale entry met zelfde structuur maar ander schema? Hergebruik slot.
    e = jit_pc_find_stale_by_struct(struct_h);
    if (e) jit_pc_drop(e);

    // Vrij slot zoeken (of koudste evicten)
    e = NULL;
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (!g_jit_pc[i].active) { e = &g_jit_pc[i]; break; }
    }
    if (!e) {
        int64_t best = -1, best_t = INT64_MAX;
        for (int i = 0; i < JIT_PC_MAX; i++) {
            if (g_jit_pc[i].pinned) continue;
            if (g_jit_pc[i].last_used < best_t) { best_t = g_jit_pc[i].last_used; best = i; }
        }
        if (best < 0) return NULL;   // alles pinned (extreem onwaarschijnlijk)
        jit_pc_drop(&g_jit_pc[best]);
        e = &g_jit_pc[best];
    }

    memset(e, 0, sizeof(JitPcEntry));
    e->active = 1;
    e->hash = h;
    e->struct_h = struct_h;
    e->fp = fp;
    e->table = table;
    jit_pc_gen_paths(h, e->sym, sizeof e->sym, e->path, sizeof e->path, kind);

    if (g_jit_pc_persist) {
        jit_pc_ensure_dir();
        if (jit_pc_try_disk(e)) {
            g_jit_pc_clock++;
            e->last_used = g_jit_pc_clock;
            g_jit_hits++;          // disk hit = ook een cache-hit
            if (kind[0] == 'i')    // INSERT-kernel compileert niet opnieuw
                g_jit_ins_compiles++;  // (v/h JIT-3 pad telde die ook)
            return e;   // compile overgeslagen: disk hit
        }
    }

    // Compileer naar tmp + atomair rename (crash laat nooit een half
    // artefact in de cache-dir achter). NOOT: tmp source MOET op .c
    // eindigen — ld herkent .c.tmp niet als C (file-type error).
    char c_path[320], tmp_dylib[320];
    snprintf(c_path, sizeof c_path, "%s/%s.tmp.c", g_jit_pc_dir, e->sym);
    snprintf(tmp_dylib, sizeof tmp_dylib, "%s/%s.dylib.tmp", g_jit_pc_dir, e->sym);
    double t0 = now_ms();
    if (compile_fn(c_path, h, ctx) != 0) {
        snprintf(g_jit_last_error, sizeof g_jit_last_error,
                 "pc compile_fn failed %s", c_path);
        e->active = 0;
        return NULL;
    }
    char cmd[768];
    char err_path[320];
    snprintf(err_path, sizeof err_path, "%s/clang_err.txt", g_jit_pc_dir);
    snprintf(cmd, sizeof cmd,
             "clang -O2 -march=native -shared -fPIC -w '%s' -o '%s' 2>'%s'",
             c_path, tmp_dylib, err_path);
    int crc = system(cmd);
    if (crc != 0) {
        char errbuf[256] = {0};
        FILE* ef = fopen(err_path, "r");
        if (ef) { size_t n = fread(errbuf, 1, sizeof errbuf - 1, ef); (void)n; fclose(ef); }
        snprintf(g_jit_last_error, sizeof g_jit_last_error,
                 "pc clang rc=%d: %.200s", crc, errbuf);
        remove(c_path);
        e->active = 0;
        return NULL;
    }
    remove(c_path);
    if (rename(tmp_dylib, e->path) != 0) {
        snprintf(g_jit_last_error, sizeof g_jit_last_error,
                 "pc rename failed %.128s", tmp_dylib);
        remove(tmp_dylib);
        e->active = 0;
        return NULL;
    }
    g_jit_compile_ms += now_ms() - t0;
    g_jit_compiles++;
    if (kind[0] == 'i') g_jit_ins_compiles++;  // INSERT-kernel compile

    void* dl = dlopen(e->path, RTLD_NOW);
    if (!dl) {
        snprintf(g_jit_last_error, sizeof g_jit_last_error,
                 "pc dlopen: %.128s", dlerror());
        e->active = 0; return NULL;
    }
    void* k = dlsym(dl, e->sym);
    if (!k) {
        snprintf(g_jit_last_error, sizeof g_jit_last_error,
                 "pc dlsym %s (sym mismatch?)", e->sym);
        dlclose(dl); e->active = 0; return NULL;
    }
    e->dl = dl;
    e->fn = (int64_t (*)(void))k;
    e->size_bytes = jit_pc_file_size(e->path);
    e->from_disk = 0;
    g_jit_pc_resident += e->size_bytes;
    g_jit_pc_clock++;
    e->last_used = g_jit_pc_clock;
    jit_pc_evict_to_budget();
    return e;
}

// Pinned-markering rond kernel-executie (internal-ref eis 5)
void ndb_jit_pc_pin(uint64_t h) {
    JitPcEntry* e = jit_pc_find(h);
    if (e) e->pinned = 1;
}
void ndb_jit_pc_unpin(uint64_t h) {
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (g_jit_pc[i].active && g_jit_pc[i].hash == h) {
            g_jit_pc[i].pinned = 0;
            return;
        }
    }
}

// DDL-notify: invalideer entries van een tabel (naam-matching, want bij
// DROP TABLE is de SqlTable pointer al weg). Ook fingerprint-mismatch
// vangt alles, maar dit maakt invalidatie direct en expliciet.
void ndb_jit_on_ddl(const char* table_name, int64_t len) {
    if (!table_name || len <= 0) return;
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (!g_jit_pc[i].active) continue;
        const char* nm = NULL;
        int64_t nlen = 0;
        if (g_jit_pc[i].table) {
            nm = *(const char* const*)(intptr_t)(g_jit_pc[i].table + 0);
            nlen = *(const int64_t*)(intptr_t)(g_jit_pc[i].table + 8);
        }
        if (!nm) continue;
        if (nlen == len && memcmp(nm, table_name, (size_t)len) == 0) {
            if (g_jit_pc[i].pinned) continue;   // loopt nu; fp-check haalt
                                                // hem er bij volgende call uit
            char path[256];
            snprintf(path, sizeof path, "%s", g_jit_pc[i].path);
            jit_pc_drop(&g_jit_pc[i]);
            if (g_jit_pc_persist) remove(path);  // artefact weg
            g_jit_pc_invalidations++;
        }
    }
}

// Volledige cache clear (PRAGMA jit_cache_clear) — memory + schijf
void ndb_jit_pc_clear_all(void) {
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (!g_jit_pc[i].active) continue;
        char path[256];
        snprintf(path, sizeof path, "%s", g_jit_pc[i].path);
        jit_pc_drop(&g_jit_pc[i]);
        if (g_jit_pc_persist) remove(path);
    }
    g_jit_pc_invalidations++;
    g_jit_pc_resident = 0;
}

// Nog openstaande sloten?
int64_t ndb_jit_pc_pinned_count(void) {
    int64_t n = 0;
    for (int i = 0; i < JIT_PC_MAX; i++)
        if (g_jit_pc[i].active && g_jit_pc[i].pinned) n++;
    return n;
}

int64_t ndb_jit_pc_stats(int64_t* disk_hits, int64_t* invalidations,
                         int64_t* evictions, int64_t* resident_mb,
                         int64_t* entries) {
    if (disk_hits) *disk_hits = g_jit_pc_disk_hits;
    if (invalidations) *invalidations = g_jit_pc_invalidations;
    if (evictions) *evictions = g_jit_pc_evictions;
    if (resident_mb) *resident_mb = g_jit_pc_resident >> 20;
    int64_t n = 0;
    for (int i = 0; i < JIT_PC_MAX; i++) if (g_jit_pc[i].active) n++;
    if (entries) *entries = n;
    return g_jit_pc_resident;
}

// Fingerprint nu checken (diagnostiek): 1 = klopt nog
int64_t ndb_jit_pc_fp_ok(uint64_t h) {
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (g_jit_pc[i].active && g_jit_pc[i].hash == h) {
            if (!g_jit_pc[i].table) return 1;
            return jit_schema_fp(g_jit_pc[i].table) == g_jit_pc[i].fp;
        }
    }
    return 0;
}

// internal-ref test-API: flush IN-MEMORY entries maar BEWAAR de schijf-artefacten
// (simuleert een restart binnen het proces: volgende call = disk-hit)
void ndb_jit_pc_drop_all_memory(void) {
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (!g_jit_pc[i].active) continue;
        jit_pc_drop(&g_jit_pc[i]);   // dlclose alleen, geen remove()
    }
    g_jit_pc_resident = 0;
}

// internal-ref test-API: byte-granulair resident plafond (PRAGMA is MB-granulair)
void ndb_jit_pc_set_max_bytes(int64_t bytes) {
    if (bytes < 1024) bytes = 1024;
    g_jit_pc_max_bytes = bytes;
}

// internal-ref test-API: forceer evictie-loop nu (normaal lazy bij insert/get)
void ndb_jit_pc_evict_forced(void) {
    jit_pc_evict_to_budget();
}

// internal-ref bench: pure cache-hit lookup overhead in ns per lookup.
// Meet schema_fp + pc_find tegen een bestaande entry (de exacte work die
// een cache-hit toevoegt boven een mis), iters keer. Return ns/lookup
// (int64; totale tijd via CLOCK_MONOTONIC).
int64_t ndb_jit_pc_bench_lookup(int64_t iters) {
    // zoek een actieve entry om tegen te meten
    JitPcEntry* e = NULL;
    for (int i = 0; i < JIT_PC_MAX; i++) {
        if (g_jit_pc[i].active) { e = &g_jit_pc[i]; break; }
    }
    if (!e || !e->table) return -1;
    struct timeval t0, t1;
    gettimeofday(&t0, NULL);
    volatile uint64_t sink = 0;
    for (int64_t i = 0; i < iters; i++) {
        uint64_t fp = jit_schema_fp(e->table);
        JitPcEntry* f = jit_pc_find(e->hash ^ 0);  // find by full key
        sink += fp + (uint64_t)(intptr_t)f;
    }
    (void)sink;
    gettimeofday(&t1, NULL);
    int64_t ns = (t1.tv_sec - t0.tv_sec) * 1000000000LL
               + (t1.tv_usec - t0.tv_usec) * 1000LL;
    return ns / (iters > 0 ? iters : 1);
}



static JitCacheEntry* jit_compile_and_load(const JitQueryPlan* p, uint64_t pattern_hash) {
    double t0 = now_ms();
    char src[8192];
    jit_gen_source(p, src, sizeof src, pattern_hash);

    char c_path[128], dylib_path[128];
    snprintf(c_path, sizeof c_path, "/tmp/noo69_kern_%llu.c", (unsigned long long)pattern_hash);
    snprintf(dylib_path, sizeof dylib_path, "/tmp/noo69_kern_%llu.dylib", (unsigned long long)pattern_hash);
    FILE* f = fopen(c_path, "w");
    if (!f) { snprintf(g_jit_last_error, sizeof g_jit_last_error, "fopen failed"); return NULL; }
    fputs(src, f);
    fclose(f);

    char cmd[1024];
    // ronde-1 pitfall: -mcpu=native bestaat niet op x86_64 -> -march=native
    snprintf(cmd, sizeof cmd,
             "clang -O2 -march=native -shared -fPIC -w '%s' -o '%s' 2>/dev/null",
             c_path, dylib_path);
    int rc = system(cmd);
    if (rc != 0) {
        snprintf(g_jit_last_error, sizeof g_jit_last_error, "clang rc=%d", rc);
        return NULL;
    }
    void* dl = dlopen(dylib_path, RTLD_NOW);
    if (!dl) {
        snprintf(g_jit_last_error, sizeof g_jit_last_error, "dlopen: %.128s", dlerror());
        return NULL;
    }
    char sym[96];
    snprintf(sym, sizeof sym, "ndb_jit_kernel_%llu", (unsigned long long)pattern_hash);
    void* k = dlsym(dl, sym);
    if (!k) {
        dlclose(dl);
        snprintf(g_jit_last_error, sizeof g_jit_last_error, "dlsym %s", sym);
        return NULL;
    }
    JitCacheEntry* e = jit_cache_slot();
    e->active = 1;
    e->pattern_hash = pattern_hash;
    e->plan = *p;
    e->dl = dl;
    e->kernel = (int64_t (*)(const unsigned char*, int64_t, int64_t*, int64_t, const int64_t*))k;
    g_jit_clock++;
    e->last_used = g_jit_clock;
    g_jit_compiles++;
    g_jit_compile_ms += now_ms() - t0;
    return e;
}

// ========================================
// Hoofd-API voor NC glue (genoemde ABI — zie noodledb_jit.nc)
// ========================================
// nodes    : flat [6 x int64] per node
// out      : int64 buffer (max_rows * n_out), row-major
// Return: >=0 = aantal rijen, -1 = fallback naar generiek pad.
int64_t ndb_jit_exec_c(const int64_t* nodes, int64_t n_nodes,
                       const int64_t* out_cols, int64_t n_out,
                       int64_t limit, int64_t first_row,
                       int64_t* out, int64_t max_rows);
int64_t ndb_jit_exec_c_pre(const int64_t* nodes, int64_t n_nodes,
                       const int64_t* out_cols, int64_t n_out,
                       int64_t limit, int64_t first_row,
                       int64_t* out, int64_t max_rows) {
    return ndb_jit_exec_c(nodes, n_nodes, out_cols, n_out, limit, first_row, out, max_rows);
}

int64_t ndb_jit_exec_c(const int64_t* nodes, int64_t n_nodes,
                       const int64_t* out_cols, int64_t n_out,
                       int64_t limit, int64_t first_row,
                       int64_t* out, int64_t max_rows) {
    if (!g_jit_on) return -1;
    if (!nodes || n_nodes <= 0 || n_nodes > JIT_MAX_NODES) return -1;
    if (!out_cols || n_out <= 0 || n_out > JIT_MAX_COLS) return -1;
    if (!out || max_rows <= 0) return -1;
    if (max_rows > JIT_MAX_RESULT) max_rows = JIT_MAX_RESULT;
    if (!first_row) return -1;

    JitQueryPlan plan;
    memset(&plan, 0, sizeof plan);
    for (int64_t i = 0; i < n_nodes; i++) {
        plan.nodes[i].op   = nodes[i*6+0];
        plan.nodes[i].type = nodes[i*6+1];
        plan.nodes[i].col  = nodes[i*6+2];
        plan.nodes[i].lit  = nodes[i*6+3];
        plan.nodes[i].cl   = nodes[i*6+4];
        plan.nodes[i].cr   = nodes[i*6+5];
    }
    plan.n_nodes = n_nodes;
    memcpy(plan.out_cols, out_cols, sizeof(int64_t) * (size_t)n_out);
    plan.n_out = n_out;
    plan.limit_val = limit;

    uint64_t h = jit_plan_hash(&plan);
    JitCacheEntry* e = jit_cache_get(h);
    if (!e) {
        e = jit_compile_and_load(&plan, h);
        if (!e) return -1;
    }
    // JIT-2: leaf-literals als runtime params (array-blad-order = emissie)
    int64_t params[JIT_MAX_NODES];
    int64_t np = 0;
    for (int64_t i = 0; i < n_nodes && np < JIT_MAX_NODES; i++) {
        if (plan.nodes[i].cl < 0) params[np++] = plan.nodes[i].lit;
    }
    return e->kernel((const unsigned char*)(intptr_t)first_row, limit, out, max_rows, params);
}

// ========================================
// internal-ref (JIT-4): SELECT exec via persistent cache-manager
// ========================================
// Zelfde plan-ABI als ndb_jit_exec_c, maar de kernel komt uit de
// internal-ref cache: key = structuur-hash ^ schema-fingerprint, artefact
// op schijf (atomair), LRU + resident-MB plafond, pinning tijdens
// executie. Compile-callback schrijft de C source met het symbool
// ndb_jit_kern_<hash> — de generator emitteert de naam zelf, dus de
// callback hash moet gelijk zijn aan de uiteindelijke cache key.
typedef struct {
    JitQueryPlan plan;
} JitSelCtx;

static int jit_sel_write_src(const char* c_path, uint64_t hash, void* ctx) {
    JitSelCtx* c = (JitSelCtx*)ctx;
    char src[8192];
    jit_gen_source(&c->plan, src, sizeof src, hash);
    FILE* f = fopen(c_path, "w");
    if (!f) return -1;
    fputs(src, f);
    fclose(f);
    return 0;
}

int64_t ndb_jit_exec_c2(const int64_t* nodes, int64_t n_nodes,
                        const int64_t* out_cols, int64_t n_out,
                        int64_t limit, int64_t first_row,
                        int64_t* out, int64_t max_rows, int64_t table) {
    if (!g_jit_on) return -1;
    if (!nodes || n_nodes <= 0 || n_nodes > JIT_MAX_NODES) return -1;
    if (!out_cols || n_out <= 0 || n_out > JIT_MAX_COLS) return -1;
    if (!out || max_rows <= 0) return -1;
    if (max_rows > JIT_MAX_RESULT) max_rows = JIT_MAX_RESULT;
    if (!first_row) return -1;

    JitSelCtx ctx;
    memset(&ctx.plan, 0, sizeof ctx.plan);
    for (int64_t i = 0; i < n_nodes; i++) {
        ctx.plan.nodes[i].op   = nodes[i*6+0];
        ctx.plan.nodes[i].type = nodes[i*6+1];
        ctx.plan.nodes[i].col  = nodes[i*6+2];
        ctx.plan.nodes[i].lit  = nodes[i*6+3];
        ctx.plan.nodes[i].cl   = nodes[i*6+4];
        ctx.plan.nodes[i].cr   = nodes[i*6+5];
    }
    ctx.plan.n_nodes = n_nodes;
    memcpy(ctx.plan.out_cols, out_cols, sizeof(int64_t) * (size_t)n_out);
    ctx.plan.n_out = n_out;
    ctx.plan.limit_val = limit;

    uint64_t struct_h = jit_plan_hash(&ctx.plan);
    JitPcEntry* e = jit_pc_get(struct_h, table, "kern",
                               jit_sel_write_src, &ctx);
    if (!e) return -1;

    // pin rond executie — evictie mag deze entry niet pakken
    e->pinned = 1;
    // fingerprint defensief her-checken (DDL tussen get en exec)
    if (jit_schema_fp(table) != e->fp) {
        e->pinned = 0;
        g_jit_pc_invalidations++;
        return -1;
    }

    int64_t (*kernel)(const unsigned char*, int64_t, int64_t*, int64_t, const int64_t*) =
        (int64_t (*)(const unsigned char*, int64_t, int64_t*, int64_t, const int64_t*))(void*)e->fn;
    int64_t params[JIT_MAX_NODES];
    int64_t np = 0;
    for (int64_t i = 0; i < n_nodes && np < JIT_MAX_NODES; i++) {
        if (ctx.plan.nodes[i].cl < 0) params[np++] = ctx.plan.nodes[i].lit;
    }
    int64_t r = kernel((const unsigned char*)(intptr_t)first_row, limit, out, max_rows, params);
    e->pinned = 0;
    g_jit_last_exec_mode = 1;   // internal-ref JIT-5: compiled kernel draaide
    // post-exec budget check (evictie kan tijdens compile zijn uitgebleven)
    jit_pc_evict_to_budget();
    return r;
}

// ========================================
// internal-ref JIT-3: INSERT-batch kernels
// ========================================
// Gecompileerde native kernel voor ndb_exec_insert_batch: de volledige
// per-rij loop (row-alloc, col-map, TEXT-strdup, linked-list append,
// rowid/num_rows tellers) draait native; index-hook, alloc en strdup
// komen binnen als fn-pointers zodat de kernel geen enkele semantic
// bypassed (WAL zit in de API-laag boven de executor en wordt per
// constructie gerespecteerd; CDC/MVCC/triggers/OR-mode -> NC fallback).
//
// SqlTable offsets: num_rows@32 first_row@40 last_row@48 next_rowid@56
// SqlRow  offsets: rowid@0 data@8 num_cols@16 next@24 xmin@32 xmax@40
//                  prev_version@48 null_mask@56 (internal-ref) — 64 bytes totaal.
//                  NOO-JIT3-FIX: was 56 bytes; de internal-ref null_maskOverlap
//                  schreef null_mask van rij r over rowid van rij r+1.
// SqlColumn: 72 bytes, type_id@16 (berekend in ndb_fast_stubs.c / sql.nc)

typedef int64_t (*jit_ins_dup_t)(int64_t, int64_t, int64_t);
typedef void    (*jit_ins_idx_t)(int64_t, int64_t, int64_t, int64_t);

// runtime primitives uit ndb_fast_stubs.c (zelfde dylib) en executor
extern int64_t noodle_alloc(int64_t);
extern int64_t ndb_strdup_if_text(int64_t, int64_t, int64_t);
extern int ndb_pool_register(int64_t base, int64_t size, int64_t refcount);
void ndb_index_on_insert_nc(int64_t table_ptr, int64_t values, int64_t num_cols, int64_t row_ptr);

#define JIT_INS_CACHE_MAX 8
#define JIT_INS_DUP_TYPE(t) ((t) == 2 || (t) == 7 || (t) == 8)  /* TEXT/VECTOR/TENSOR */

static int64_t g_jit_ins_row_thr  = 256;  // rows in één call -> direct compilen
static int64_t g_jit_ins_call_thr = 8;    // calls (cumulatief) -> compilen
// (g_jit_ins_compiles staat als fwd-definitie bovenaan bij de pc-cache)
static int64_t g_jit_ins_hits     = 0;    // kernel-executies
static int64_t g_jit_ins_fallbacks= 0;

// internal-ref: hot-detectie side-table (calls/failed per structuur-hash).
// De kernel zelf woont in de persistent pc-cache (evictie veilig).
typedef struct {
    uint64_t struct_h;
    int64_t calls;
    int64_t failed;
    int64_t last_used;
} JitInsHot;

static JitInsHot g_jit_ins_hot[JIT_INS_CACHE_MAX];
static int64_t g_jit_ins_hot_clock = 0;

static JitInsHot* jit_ins_hot_get(uint64_t sh) {
    for (int i = 0; i < JIT_INS_CACHE_MAX; i++) {
        if (g_jit_ins_hot[i].calls > 0 && g_jit_ins_hot[i].struct_h == sh) {
            g_jit_ins_hot_clock++;
            g_jit_ins_hot[i].last_used = g_jit_ins_hot_clock;
            return &g_jit_ins_hot[i];
        }
    }
    // koudste slot
    int best = 0;
    int64_t best_t = INT64_MAX;
    for (int i = 0; i < JIT_INS_CACHE_MAX; i++) {
        if (g_jit_ins_hot[i].calls == 0) { best = i; break; }
        if (g_jit_ins_hot[i].last_used < best_t) { best_t = g_jit_ins_hot[i].last_used; best = i; }
    }
    memset(&g_jit_ins_hot[best], 0, sizeof(JitInsHot));
    g_jit_ins_hot[best].struct_h = sh;
    return &g_jit_ins_hot[best];
}

void ndb_jit_ins_set_thresholds(int64_t rows, int64_t calls) {
    if (rows > 0) g_jit_ins_row_thr = rows;
    if (calls > 0) g_jit_ins_call_thr = calls;
}
int64_t ndb_jit_ins_compiles_get(void)  { return g_jit_ins_compiles; }
int64_t ndb_jit_ins_hits_get(void)      { return g_jit_ins_hits; }
int64_t ndb_jit_ins_fallbacks_get(void) { return g_jit_ins_fallbacks; }

// internal-ref: structuur-hash ZONDER table pointer — de table-identiteit zit
// in de schema-fingerprint (jit_pc_get). Pointer in de hash zou dezelfde
// query op een nieuwe tabel-alloc 'anders' maken (en na restart ongeldig).
// NOO-JIT3-NULL v2: versie-tag in de hash — kernels met masks-argument
// hebben een andere calling convention; oude cache-entries mogen niet
// hergebruikt worden.
static uint64_t jit_ins_hash(int64_t n_cols, int64_t n_params,
                             const int64_t* cols, const int64_t* dup, int64_t n_map) {
    uint64_t h = 1469598103934665603ULL;
    #define JIT_HX(v) do { h ^= (uint64_t)(v); h *= 1099511628211ULL; } while (0)
    JIT_HX(2);  /* kernel ABI versie: v2 = met per-rij null-mask array */
    JIT_HX(n_cols); JIT_HX(n_params); JIT_HX(n_map);
    for (int64_t i = 0; i < n_map; i++) { JIT_HX(cols[i]); JIT_HX(dup[i]); }
    #undef JIT_HX
    return h ? h : 1;
}

// internal-ref: compile-context voor de INSERT kernel (jit_pc_get callback)
typedef struct {
    int64_t n_cols, n_params, n_map;
    int64_t cols[JIT_MAX_COLS];   // cols[i] = doelkolom van param i (-1 = skip)
    int64_t dup[JIT_MAX_COLS];    // 1 = doelkolom type TEXT/VECTOR/TENSOR
    uint64_t hash;                // complete cache key (symbool-naam)
} JitInsCtx;

static void jit_ins_gen_source(const JitInsCtx* e, char* src, size_t cap, uint64_t hash) {
    size_t off = 0;
    #define EMIT(...) do { off += (size_t)snprintf(src + off, cap - off, __VA_ARGS__); } while (0)
    EMIT("// internal-ref JIT-3 generated INSERT-batch kernel (hash %llu)\n",
        (unsigned long long)hash);
    EMIT("#include <stdint.h>\n#include <string.h>\n");
    EMIT("typedef int64_t (*jit_alloc_t)(int64_t);\n");
    EMIT("typedef int64_t (*jit_dup_t)(int64_t, int64_t, int64_t);\n");
    EMIT("typedef void    (*jit_idx_t)(int64_t, int64_t, int64_t, int64_t);\n");
    EMIT("typedef int64_t (*jit_palloc_t)(int64_t, int64_t, int64_t);\n");
    EMIT("typedef void    (*jit_pfree_t)(int64_t);\n");
    // NOO-JIT3-NULL v2: const int64_t* masks = per-rij null_mask (internal-ref
    // bitmap). NULL-arg = geen enkele cel NULL (backward compat: alle
    // bestaande callers geven geen masks).
    EMIT("int64_t ndb_jit_ins_kernel_%llu(int64_t table, const int64_t* pf, "
        "int64_t n_rows, const int64_t* masks, jit_palloc_t pa, jit_dup_t d, jit_idx_t ix) {\n",
        (unsigned long long)hash);
    EMIT("    const int64_t ncols = %lld;\n", (long long)e->n_cols);
    EMIT("    const int64_t npar  = %lld;\n", (long long)e->n_params);
    EMIT("    int64_t values[%d];\n", JIT_MAX_COLS);
    EMIT("    // EEN pool-blok voor de hele batch: rows + data arrays\n");
    EMIT("    // layout: [row_0..row_{n-1}][data_0..data_{n-1}]\n");
    EMIT("    // size = rows (64B/rij, internal-ref null_mask) + data arrays (ncols*8B/rij)\n");
    EMIT("    int64_t rows_base = pa((64 + ncols * 8) * n_rows, 2 * n_rows, 1);\n");
    EMIT("    if (rows_base == 0) return -1;   // pool vol -> NC fallback\n");
    EMIT("    int64_t data_base = rows_base + 64 * n_rows;\n");
    EMIT("    int64_t last_rid = 0;\n");
    EMIT("    for (int64_t r = 0; r < n_rows; r++) {\n");
    EMIT("        const int64_t* rp = pf + (uint64_t)r * (uint64_t)npar;\n");
    EMIT("        memset(values, 0, sizeof(values));\n");
    for (int64_t i = 0; i < e->n_map; i++) {
        if (e->cols[i] >= 0)
            EMIT("        values[%lld] = rp[%lld];\n",
                 (long long)e->cols[i], (long long)i);
    }
    EMIT("        int64_t row  = rows_base + 64 * r;\n");
    EMIT("        int64_t data = data_base + ncols * 8 * r;\n");
    EMIT("        int64_t rid  = *(int64_t*)(intptr_t)(table + 56);\n");
    EMIT("        *(int64_t*)(intptr_t)(row + 0)  = rid;\n");
    EMIT("        *(int64_t*)(intptr_t)(row + 8)  = data;\n");
    EMIT("        *(int64_t*)(intptr_t)(row + 16) = ncols;\n");
    EMIT("        *(int64_t*)(intptr_t)(row + 24) = 0;\n");
    // Alle ncols slots expliciet schrijven (NC-pad: default 0), gemapte
    // kolommen krijgen de param-waarde (TEXT/VECTOR/TENSOR via strdup-hook).
    // Niet-gemapte kolommen -> expliciete 0-store: pool calloc zero't wel,
    // maar expliciet blijft veilig tegen toekomstige layout-drift.
    {
        int64_t map_of[JIT_MAX_COLS];  // map_of[col] = param-idx of -1
        for (int64_t c = 0; c < JIT_MAX_COLS; c++) map_of[c] = -1;
        for (int64_t i = 0; i < e->n_map; i++)
            if (e->cols[i] >= 0 && e->cols[i] < JIT_MAX_COLS) map_of[e->cols[i]] = i;
        for (int64_t c = 0; c < e->n_cols && c < JIT_MAX_COLS; c++) {
            int64_t i = map_of[c];
            if (i >= 0 && e->dup[i])
                EMIT("        *(int64_t*)(intptr_t)(data + %lld * 8) = "
                     "d(table, %lld, values[%lld]);\n",
                     (long long)c, (long long)c, (long long)c);
            else if (i >= 0)
                EMIT("        *(int64_t*)(intptr_t)(data + %lld * 8) = values[%lld];\n",
                     (long long)c, (long long)c);
            else
                EMIT("        *(int64_t*)(intptr_t)(data + %lld * 8) = 0;\n",
                     (long long)c);
        }
    }
    EMIT("        int64_t last = *(int64_t*)(intptr_t)(table + 48);\n");
    EMIT("        if (last != 0) { *(int64_t*)(intptr_t)(last + 24) = row; }\n");
    EMIT("        else           { *(int64_t*)(intptr_t)(table + 40) = row; }\n");
    EMIT("        *(int64_t*)(intptr_t)(table + 48) = row;\n");
    EMIT("        *(int64_t*)(intptr_t)(table + 32) += 1;\n");
    EMIT("        *(int64_t*)(intptr_t)(table + 56) = rid + 1;\n");
    // NOO-JIT3-NULL v2: per-rij null_mask (internal-ref bitmap, veld 7 @56).
    // masks==NULL -> 0 (geen NULL-cellen; identiek aan pre-v2 gedrag).
    EMIT("        *(int64_t*)(intptr_t)(row + 56) = masks ? masks[r] : 0;\n");
    EMIT("        ix(table, (int64_t)(intptr_t)values, ncols, row);\n");
    EMIT("        last_rid = rid;\n");
    EMIT("    }\n");
    EMIT("    return last_rid;\n");
    EMIT("}\n");
    #undef EMIT
}

// internal-ref pool-allocator helper voor de kernels (gebruikt de registry
// uit ndb_fast_stubs.c). size = bytes, refcount = slices die hieruit
// worden uitgedeeld (2 per rij: row + data). Return base of 0.
static int64_t jit_ins_pool_alloc(int64_t size, int64_t refcount, int64_t unused) {
    (void)unused;
    void* p = calloc(1, (size_t)size);
    if (!p) return 0;
    if (!ndb_pool_register((int64_t)(intptr_t)p, size, refcount)) {
        free(p);   // registry vol -> caller valt terug
        return 0;
    }
    return (int64_t)(intptr_t)p;
}

// internal-ref: compile-callback voor jit_pc_get — schrijft INSERT-kernel source
static int jit_ins_write_src(const char* c_path, uint64_t hash, void* ctx) {
    JitInsCtx* c = (JitInsCtx*)ctx;
    char src[8192];
    jit_ins_gen_source(c, src, sizeof src, hash);
    FILE* f = fopen(c_path, "w");
    if (!f) return -1;
    fputs(src, f);
    fclose(f);
    return 0;
}

// NOO-JIT3-NULL v2 forward decl
int64_t ndb_jit_insert_batch_v2_c(int64_t table, int64_t n_cols,
                                  const int64_t* cols, int64_t n_map,
                                  int64_t n_params, const int64_t* params_flat,
                                  int64_t n_rows,
                                  const int64_t* null_masks);

// Hoofd-entry vanuit de NC executor (ndb_jit_try_insert_batch).
// cols[i] = doelkolom van param i (-1 = param overslaan).
// NOO-JIT3-NULL v2: null_masks = per-rij null_mask (internal-ref bitmap),
// NULL-arg = geen NULL-cellen (backward compat met alle bestaande callers).
// internal-ref: kernel woont in de persistent cache (jit_pc_get); hot-detectie
// in de side-table hieronder. Return: >=0 laatste rowid, -1 = fallback.
int64_t ndb_jit_insert_batch_c(int64_t table, int64_t n_cols,
                               const int64_t* cols, int64_t n_map,
                               int64_t n_params, const int64_t* params_flat,
                               int64_t n_rows) {
    return ndb_jit_insert_batch_v2_c(table, n_cols, cols, n_map, n_params,
                                     params_flat, n_rows, NULL);
}

int64_t ndb_jit_insert_batch_v2_c(int64_t table, int64_t n_cols,
                                  const int64_t* cols, int64_t n_map,
                                  int64_t n_params, const int64_t* params_flat,
                                  int64_t n_rows,
                                  const int64_t* null_masks) {
    if (!g_jit_on) return -1;
    if (!params_flat || n_rows < 1) return -1;
    if (n_cols < 1 || n_cols > JIT_MAX_COLS) { g_jit_ins_fallbacks++; return -1; }
    if (n_map < 1 || n_map > n_cols || n_map > n_params) { g_jit_ins_fallbacks++; return -1; }

    /* internal-ref: de JIT-kernel schrijft rijen rechtstreeks (geen
     * constraint-pad). Tabellen met PK/UNIQUE (constr-bit 1|2) of
     * CHECK/FK (op 40/48/56/64 — alles ongelijk 0 betekent geconfigureerd)
     * mogen nooit via de kernel: dup-PK zou stilletjes doorflippen.
     * Fallback -> NC interpreter-loop, die nu via
     * ndb_insert_with_constraints_c wel handhaaft.
     * internal-ref: constr-bit 4 (NOT NULL) ook — de kernel schrijft 0-cellen
     * zonder NULL-bit-afweging; NOT NULL-handhaving leeft alleen in het
     * constraint-pad. Kolommen mét default (16/128/256/512) mogen wél:
     * kernel vult 0 als default-waarde (pre-existing gedrag, niet van
     * deze fix). */
    {
        int64_t columns = *(int64_t*)(intptr_t)(table + 16);
        if (!columns) { g_jit_ins_fallbacks++; return -1; }
        for (int64_t c = 0; c < n_cols; c++) {
            int64_t col_base = columns + c * 72;
            int64_t constr = *(int64_t*)(intptr_t)(col_base + 24);
            if (constr & 3) { g_jit_ins_fallbacks++; return -1; }
            if ((constr & 4) && !(constr & 16)) { g_jit_ins_fallbacks++; return -1; }
            if (*(int64_t*)(intptr_t)(col_base + 40) != 0 ||
                *(int64_t*)(intptr_t)(col_base + 48) != 0 ||
                *(int64_t*)(intptr_t)(col_base + 56) != 0 ||
                *(int64_t*)(intptr_t)(col_base + 64) != 0) {
                g_jit_ins_fallbacks++; return -1;
            }
        }
    }

    // dup-vlaggen uit de kolom-types (SqlTable.columns@16, col 72B, type@16)
    int64_t dup[JIT_MAX_COLS];
    int64_t columns = *(int64_t*)(intptr_t)(table + 16);
    if (!columns) { g_jit_ins_fallbacks++; return -1; }
    for (int64_t i = 0; i < n_map; i++) {
        dup[i] = 0;
        if (cols[i] >= 0) {
            int64_t t = *(int64_t*)(intptr_t)(columns + cols[i] * 72 + 16);
            dup[i] = JIT_INS_DUP_TYPE(t) ? 1 : 0;
        }
    }

    uint64_t sh = jit_ins_hash(n_cols, n_params, cols, dup, n_map);
    JitInsHot* hot = jit_ins_hot_get(sh);
    hot->calls++;
    if (hot->failed) { g_jit_ins_fallbacks++; return -1; }

    // Volledige cache-key (gelijk aan jit_pc_get's berekening)
    uint64_t fh = sh ^ (jit_schema_fp(table) * 1099511628211ULL);

    // Al in cache (memory)? Dan uitvoeren — ongeacht hot-teller: de
    // compile is al betaald, de kernel is correct (fp zit in de key).
    JitPcEntry* e = jit_pc_find(fh);

    if (!e) {
        // Nog niet heet genoeg om te compilen? -> NC-pad, teller loopt door
        if (n_rows < g_jit_ins_row_thr && hot->calls < g_jit_ins_call_thr) {
            g_jit_ins_fallbacks++;
            return -1;
        }
        // compile-context (alleen gebruikt bij een compile; disk-hits
        // slaan de callback over)
        JitInsCtx ictx;
        memset(&ictx, 0, sizeof ictx);
        ictx.n_cols = n_cols;
        ictx.n_params = n_params;
        ictx.n_map = n_map;
        memcpy(ictx.cols, cols, sizeof(int64_t) * (size_t)n_map);
        memcpy(ictx.dup, dup, sizeof(int64_t) * (size_t)n_map);

        e = jit_pc_get(sh, table, "ins", jit_ins_write_src, &ictx);
        if (!e || !e->fn) { hot->failed = 1; g_jit_ins_fallbacks++; return -1; }
    }
    if (jit_schema_fp(table) != e->fp) { g_jit_ins_fallbacks++; return -1; }

    e->pinned = 1;
    // NOO-JIT3-NULL v2: kernel calling convention met masks-argument
    int64_t (*kernel)(int64_t, const int64_t*, int64_t, const int64_t*,
                      int64_t (*)(int64_t, int64_t, int64_t),
                      jit_ins_dup_t, jit_ins_idx_t) =
        (int64_t (*)(int64_t, const int64_t*, int64_t, const int64_t*,
                     int64_t (*)(int64_t, int64_t, int64_t),
                     jit_ins_dup_t, jit_ins_idx_t))(void*)e->fn;
    int64_t r = kernel(table, params_flat, n_rows, null_masks,
                       jit_ins_pool_alloc,
                       ndb_strdup_if_text, ndb_index_on_insert_nc);
    e->pinned = 0;
    if (r < 0) {
        g_jit_ins_fallbacks++;
        g_jit_last_exec_mode = 0;
    } else {
        g_jit_ins_hits++;
        g_jit_last_exec_mode = 1;   // internal-ref JIT-5
    }
    jit_pc_evict_to_budget();
    return r;
}

