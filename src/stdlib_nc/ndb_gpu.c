/*
 * ndb_gpu.c -- GPU execution via HAL (internal-ref fase 2)
 *
 * Offload COUNT/SUM/MAX/MIN aggregate fast-path naar Metal GPU via de
 * bewezen metal_bridge (fase 1, Vega 56: 231 GB/s private VRAM, exacte
 * int64 reducties 72.8 GB/s, fp64-key max/min bit-exact).
 *
 * Architectuur:
 *   - libmetal_bridge.dylib wordt GELAZY dlopen'd (alleen als PRAGMA gpu=1).
 *     Zonder GPU / zonder bridge: ndb_gpu_aggregate() returned -1 en de
 *     caller (ndb_colcache_aggregate) valt terug op CPU (par/serieel).
 *   - GPU-resident kolommen: per (colcache-entry, kolom) wordt de int64
 *     array EEN keer naar VRAM geupload (private buffer). Herhaalde
 *     queries op dezelfde tabel hergebruiken de VRAM-copy — geen PCIe
 *     round-trips per query (fase-1 bewijs: private vs shared = 23x).
 *   - Kolommen worden ge-identificeerd met (host_ptr, num_rows). Bij
 *     invalidate (INSERT/UPDATE/DELETE) worden VRAM-buffers vrijgegeven.
 *
 * Kernel: één fused pass over de kolom. per threadgroup partials voor
 *   [count_nonzero, sum_i64, max_key, min_key]. merge op CPU (<=1024
 *   partials). SUM is exact int64 (bewezen). MAX/MIN via monotone
 *   IEEE754->u64 key transform (bewezen bit-exact, incl. -0.0/+0.0),
 *   ook voor INT kolommen (key(identity) = sign-fix toont orde).
 *
 * Configuratie (PRAGMA):
 *   ndb_gpu_enable(0|1)         -- default UIT
 *   ndb_gpu_set_threshold(N)    -- min rows voor GPU-pad (default 65536)
 *   ndb_gpu_stats(...)          -- counters
 *
 * Semantiek-waakhonden (vallen terug op CPU):
 *   - SUM op REAL kolom met unsafe waarden (NaN/Inf/|x|>1e30) -> CPU
 *     (internal-ref fase 3: veilige REAL SUM draait op GPU via float3-split
 *      + double-double fp32 Knuth-2Sum accumulatie + fp64 merge)
 *   - n_aggs > NDB_GPU_MAX_AGGS (16) -> CPU
 *   - niet-integer op codes -> CPU
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#include <dlfcn.h>

/* ------------------------------------------------------------------ */
/* Config & stats                                                      */
/* ------------------------------------------------------------------ */

static int64_t g_gpu_enabled = 0;          /* PRAGMA gpu = 0|1 */
static int64_t g_gpu_threshold = 65536;    /* min rows */
static int64_t g_gpu_avail = -1;           /* -1=onbekend, 0=nee, 1=ja */

static int64_t g_st_queries = 0;    /* GPU-pad genomen */
static int64_t g_st_rows = 0;
static int64_t g_st_fallbacks = 0;  /* semantiek-waakhond of runtime-fail */
static int64_t g_st_uploads = 0;    /* kolom-uploads naar VRAM */
static int64_t g_st_upload_bytes = 0;

void ndb_gpu_enable(int64_t on)      { g_gpu_enabled = (on != 0); }
void ndb_gpu_set_threshold(int64_t t){ if (t >= 0) g_gpu_threshold = t; }

void ndb_gpu_stats(int64_t* queries, int64_t* rows, int64_t* fallbacks,
                   int64_t* uploads, int64_t* upload_bytes, int64_t* avail);

/* ------------------------------------------------------------------ */
/* Bridge (dlopen)                                                     */
/* ------------------------------------------------------------------ */

#define MB_BRIDGE_PATH_1 "libmetal_bridge.dylib"
#define MB_BRIDGE_PATH_2 "libmetal_bridge.dylib"

typedef void* (*mb_create_device_t)(void);
typedef void* (*mb_create_queue_t)(void*);
typedef void* (*mb_new_buffer_t)(void*, size_t, int);
typedef void  (*mb_write_buffer_t)(void*, const void*, size_t);
typedef void  (*mb_read_buffer_t)(void*, void*, size_t);
typedef void* (*mb_compile_lib_t)(void*, const char*, const char**);
typedef void* (*mb_create_pipe_t)(void*, void*, const char*);
typedef void  (*mb_dispatch_t)(void*, void*, void**, int,
                               uint32_t,uint32_t,uint32_t,
                               uint32_t,uint32_t,uint32_t);
typedef void  (*mb_sync_t)(void*);
typedef void  (*mb_release_t)(void*);

static void* g_bridge = NULL;
static mb_create_device_t mb_create_device;
static mb_create_queue_t mb_create_queue;
static mb_new_buffer_t mb_new_buffer;
static mb_write_buffer_t mb_write_buffer;
static mb_read_buffer_t mb_read_buffer;
static mb_compile_lib_t mb_compile_lib;
static mb_create_pipe_t mb_create_pipe;
static mb_dispatch_t mb_dispatch;
static mb_sync_t mb_sync;
static mb_release_t mb_release;

static void* g_dev = NULL;
static void* g_queue = NULL;
static void* g_pipeline = NULL;
static char g_init_err[256] = "";

/* ------------------------------------------------------------------ */
/* MSL kernel: fused 4-way aggregate partials per threadgroup           */
/* ------------------------------------------------------------------ */

static const char* GPU_AGG_SRC =
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"/* Monotone IEEE754 double -> uint64 key: key(a) < key(b) <=> a < b.\n"
" * Alleen correct voor double-bits. Voor INT-kolommen gebruiken we\n"
" * directe long compares (key-transform is NIET int-monotone).\n"
" * De kernel berekent beide partials; de CPU kiest per agg via is_real.\n"
" */\n"
"inline ulong f64key(ulong bits) {\n"
"    return (bits >> 63) ? ~bits : (bits | 0x8000000000000000UL);\n"
"}\n"
"\n"
"/* Fase 3: exacte two-sum (Knuth) voor double-double fp32 accumulatie.\n"
" * AMD Metal heeft geen fp64; hi/mid/lo split (3x fp32 = ~71 bits\n"
" * significand) plus dd-accumulator benadert fp64 SUM-exactheid. */\n"
"inline void dd_add(thread float& dh, thread float& dl, float x) {\n"
"    float s = dh + x;\n"
"    float bv = s - dh;\n"
"    dl += (dh - (s - bv)) + (x - bv);\n"
"    dh = s;\n"
"}\n"
"\n"
"kernel void ndb_gpu_agg(device const long* in [[buffer(0)]],\n"
"                        device long* parts [[buffer(1)]],   /* [group][7]: 6 longs + float2 dd */\n"
"                        constant uint& n [[buffer(2)]],\n"
"                        constant uint& mode [[buffer(3)]],  /* 1 = REAL kolom (split buffer geldig) */\n"
"                        device const float* split [[buffer(4)]], /* [0..n)=hi [n..2n)=mid [2n..3n)=lo */\n"
"                        uint gid [[thread_position_in_grid]],\n"
"                        uint lid [[thread_position_in_threadgroup]],\n"
"                        uint gsize [[threads_per_grid]],\n"
"                        uint group_id [[threadgroup_position_in_grid]],\n"
"                        uint lsize [[threads_per_threadgroup]]) {\n"
"    threadgroup long sh_cnt[256];\n"
"    threadgroup long sh_sum[256];\n"
"    threadgroup ulong sh_kx[256];\n"
"    threadgroup ulong sh_kn[256];\n"
"    threadgroup long sh_ix[256];\n"
"    threadgroup long sh_in[256];\n"
"    threadgroup float sh_dh[256];\n"
"    threadgroup float sh_dl[256];\n"
"    long cnt = 0;\n"
"    long sum = 0;\n"
"    ulong kx = 0UL;\n"
"    ulong kn = 0xFFFFFFFFFFFFFFFFUL;\n"
"    long ix = -9223372036854775807L;\n"
"    long im = 9223372036854775807L;\n"
"    long im_init = 0;\n"
"    float dh = 0.0f;\n"
"    float dl = 0.0f;\n"
"    for (uint i = gid; i < n; i += gsize) {\n"
"        long v = in[i];\n"
"        if (v != 0) cnt++;\n"
"        sum += v;\n"
"        ulong k = f64key(as_type<ulong>(v));\n"
"        if (k > kx) kx = k;\n"
"        if (k < kn) kn = k;\n"
"        if (im_init == 0) { ix = v; im = v; im_init = 1; }\n"
"        else { if (v > ix) ix = v; if (v < im) im = v; }\n"
"        if (mode == 1u) {\n"
"            float hi  = split[i];\n"
"            float mid = split[n + i];\n"
"            float lo  = split[2u * n + i];\n"
"            dd_add(dh, dl, hi);\n"
"            dd_add(dh, dl, mid);\n"
"            dd_add(dh, dl, lo);\n"
"        }\n"
"    }\n"
"    sh_cnt[lid] = cnt;\n"
"    sh_sum[lid] = sum;\n"
"    sh_kx[lid] = kx;\n"
"    sh_kn[lid] = kn;\n"
"    sh_ix[lid] = ix;\n"
"    sh_in[lid] = im;\n"
"    sh_dh[lid] = dh;\n"
"    sh_dl[lid] = dl;\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    for (uint s = lsize / 2; s > 0; s >>= 1) {\n"
"        if (lid < s) {\n"
"            sh_cnt[lid] += sh_cnt[lid + s];\n"
"            sh_sum[lid] += sh_sum[lid + s];\n"
"            if (sh_kx[lid + s] > sh_kx[lid]) sh_kx[lid] = sh_kx[lid + s];\n"
"            if (sh_kn[lid + s] < sh_kn[lid]) sh_kn[lid] = sh_kn[lid + s];\n"
"            if (sh_ix[lid + s] > sh_ix[lid]) sh_ix[lid] = sh_ix[lid + s];\n"
"            if (sh_in[lid + s] < sh_in[lid]) sh_in[lid] = sh_in[lid + s];\n"
"            float a = sh_dh[lid];\n"
"            float b = sh_dh[lid + s];\n"
"            float ss = a + b;\n"
"            float bv = ss - a;\n"
"            float err = (a - (ss - bv)) + (b - bv);\n"
"            sh_dh[lid] = ss;\n"
"            sh_dl[lid] += sh_dl[lid + s] + err;\n"
"        }\n"
"        threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    }\n"
"    if (lid == 0) {\n"
"        parts[group_id * 7 + 0] = sh_cnt[0];\n"
"        parts[group_id * 7 + 1] = sh_sum[0];\n"
"        parts[group_id * 7 + 2] = (long)sh_kx[0];\n"
"        parts[group_id * 7 + 3] = (long)sh_kn[0];\n"
"        parts[group_id * 7 + 4] = sh_ix[0];\n"
"        parts[group_id * 7 + 5] = sh_in[0];\n"
"        uint dhb = as_type<uint>(sh_dh[0]);\n"
"        uint dlb = as_type<uint>(sh_dl[0]);\n"
"        parts[group_id * 7 + 6] = (long)(((ulong)dhb) | (((ulong)dlb) << 32));\n"
"    }\n"
"}\n";

/* ------------------------------------------------------------------ */
/* Init (lazy, thread-onveilig bij race maar aggregates zijn per-dylib  */
/* single-threaded hier; ndb_par_aggregate kan eerder dan init draaien  */
/* — die paden checken g_gpu_avail expliciet.                          */
/* ------------------------------------------------------------------ */

static int gpu_init(void) {
    if (g_gpu_avail != -1) return (int)g_gpu_avail;
    g_gpu_avail = 0;

    g_bridge = dlopen(MB_BRIDGE_PATH_1, RTLD_NOW | RTLD_LOCAL);
    if (!g_bridge) g_bridge = dlopen(MB_BRIDGE_PATH_2, RTLD_NOW | RTLD_LOCAL);
    if (!g_bridge) { snprintf(g_init_err, sizeof g_init_err, "bridge dylib niet gevonden"); return 0; }

    mb_create_device = (mb_create_device_t)dlsym(g_bridge, "metal_create_device");
    mb_create_queue  = (mb_create_queue_t) dlsym(g_bridge, "metal_create_command_queue");
    mb_new_buffer    = (mb_new_buffer_t)   dlsym(g_bridge, "metal_new_buffer");
    mb_write_buffer  = (mb_write_buffer_t) dlsym(g_bridge, "metal_write_buffer");
    mb_read_buffer   = (mb_read_buffer_t)  dlsym(g_bridge, "metal_read_buffer");
    mb_compile_lib   = (mb_compile_lib_t)  dlsym(g_bridge, "metal_compile_library");
    mb_create_pipe   = (mb_create_pipe_t)  dlsym(g_bridge, "metal_create_pipeline");
    mb_dispatch      = (mb_dispatch_t)     dlsym(g_bridge, "metal_dispatch_compute");
    mb_sync          = (mb_sync_t)         dlsym(g_bridge, "metal_sync");
    mb_release       = (mb_release_t)      dlsym(g_bridge, "metal_release");
    if (!mb_create_device || !mb_create_queue || !mb_new_buffer || !mb_write_buffer ||
        !mb_read_buffer || !mb_compile_lib || !mb_create_pipe || !mb_dispatch ||
        !mb_sync || !mb_release) {
        snprintf(g_init_err, sizeof g_init_err, "bridge symbolen incompleet");
        return 0;
    }

    g_dev = mb_create_device();
    if (!g_dev) { snprintf(g_init_err, sizeof g_init_err, "geen Metal device"); return 0; }
    g_queue = mb_create_queue(g_dev);
    if (!g_queue) { snprintf(g_init_err, sizeof g_init_err, "geen command queue"); return 0; }

    const char* err = NULL;
    void* lib = mb_compile_lib(g_dev, GPU_AGG_SRC, &err);
    if (!lib) {
        snprintf(g_init_err, sizeof g_init_err, "MSL compile faalde: %s",
                 err ? err : "(geen error)");
        return 0;
    }
    g_pipeline = mb_create_pipe(g_dev, lib, "ndb_gpu_agg");
    if (!g_pipeline) { snprintf(g_init_err, sizeof g_init_err, "pipeline faalde"); return 0; }
    /* library handle mag na pipeline-creatie weg (pipeline houdt functie vast) */
    mb_release(lib);

    g_gpu_avail = 1;
    return 1;
}

int64_t ndb_gpu_available(void) {
    if (g_gpu_avail != -1) return g_gpu_avail;
    return gpu_init();
}

void ndb_gpu_stats(int64_t* queries, int64_t* rows, int64_t* fallbacks,
                   int64_t* uploads, int64_t* upload_bytes, int64_t* avail) {
    if (queries)      *queries = g_st_queries;
    if (rows)         *rows = g_st_rows;
    if (fallbacks)    *fallbacks = g_st_fallbacks;
    if (uploads)      *uploads = g_st_uploads;
    if (upload_bytes) *upload_bytes = g_st_upload_bytes;
    if (avail)        *avail = ndb_gpu_available();
}

const char* ndb_gpu_init_error(void) { return g_init_err; }

/* ------------------------------------------------------------------ */
/* GPU-resident kolomcache (VRAM mirror van colcache kolommen)         */
/* ------------------------------------------------------------------ */

#define NDB_GPU_MAX_COLS 32

typedef struct {
    const int64_t* host_ptr;   /* identity: colcache kolom array */
    int64_t  num_rows;
    void*    vram;             /* private buffer handle (int64 raw bits) */
    void*    split;            /* fase 3: float3 split buffer (3*n floats), NULL=geen */
    int64_t  unsafe;           /* fase 3: kolom bevat NaN/Inf/|x|>1e30 -> REAL SUM verboden */
} GpuCol;

static GpuCol g_gpu_cols[NDB_GPU_MAX_COLS];
static int64_t g_gpu_cols_n = 0;

static void gpu_drop_all_cols(void) {
    if (g_gpu_avail != 1) { g_gpu_cols_n = 0; return; }
    for (int64_t i = 0; i < g_gpu_cols_n; i++) {
        if (g_gpu_cols[i].vram) mb_release(g_gpu_cols[i].vram);
        if (g_gpu_cols[i].split) mb_release(g_gpu_cols[i].split);
        g_gpu_cols[i].host_ptr = NULL;
        g_gpu_cols[i].vram = NULL;
        g_gpu_cols[i].split = NULL;
        g_gpu_cols[i].num_rows = 0;
        g_gpu_cols[i].unsafe = 0;
    }
    g_gpu_cols_n = 0;
}

/* Zoek of maak VRAM-copy van kolom. Returns entry-index of -1. */
static int64_t gpu_get_col(const int64_t* host, int64_t n_rows) {
    for (int64_t i = 0; i < g_gpu_cols_n; i++) {
        if (g_gpu_cols[i].host_ptr == host && g_gpu_cols[i].num_rows == n_rows)
            return i;
    }
    if (g_gpu_cols_n >= NDB_GPU_MAX_COLS) gpu_drop_all_cols();  /* simpel: volle cache = flush */
    if (g_gpu_cols_n >= NDB_GPU_MAX_COLS) return -1;
    size_t bytes = (size_t)n_rows * 8;
    void* vram = mb_new_buffer(g_dev, bytes, 1 /* private */);
    if (!vram) return -1;
    mb_write_buffer(vram, host, bytes);   /* staging + blit, sync */
    g_gpu_cols[g_gpu_cols_n].host_ptr = host;
    g_gpu_cols[g_gpu_cols_n].num_rows = n_rows;
    g_gpu_cols[g_gpu_cols_n].vram = vram;
    g_gpu_cols[g_gpu_cols_n].split = NULL;
    g_gpu_cols[g_gpu_cols_n].unsafe = 0;
    g_gpu_cols_n++;
    g_st_uploads++;
    g_st_upload_bytes += (int64_t)bytes;
    return g_gpu_cols_n - 1;
}

/* Fase 3: REAL split buffer bouwen (eenmalig per kolom-caching).
 * double -> hi + mid + lo (3x fp32, ~71 bits significand dekking).
 * Bereent tevens unsafe-vlag: NaN/Inf/|x|>1e30 -> unsafe=1 -> CPU-fence.
 * Returns 0=ok, -1=OOM (caller -> CPU). */
static int gpu_build_split(int64_t ci) {
    GpuCol* c = &g_gpu_cols[ci];
    if (c->split) return 0;
    int64_t n = c->num_rows;
    float* tmp = (float*)malloc((size_t)n * 3 * sizeof(float));
    if (!tmp) return -1;
    for (int64_t i = 0; i < n; i++) {
        union { double d; int64_t i; } u;
        u.i = c->host_ptr[i];
        double d = u.d;
        /* unsafe-bereik: |d| > 1e30 (fp32-dd overflow risico) of
         * 0 < |d| < 1e-37 (fp32-split verliest waarde -> GPU SUM zou
         * verkeerd 0.0 geven voor all-tiny wetenschappelijke data). */
        if (!isfinite(d) || d > 1e30 || d < -1e30 ||
            (d != 0.0 && (d < 1e-37 && d > -1e-37))) c->unsafe = 1;
        float hi = (float)d;          /* RN */
        if (hi == 0.0f) {             /* 0, -0, en subnormal-fp32 onderdrukken */
            tmp[i] = 0.0f; tmp[n + i] = 0.0f; tmp[2 * n + i] = 0.0f;
            continue;
        }
        double r1 = d - (double)hi;
        float mid = (float)r1;        /* RN */
        double r2 = r1 - (double)mid;
        float lo = (float)r2;         /* RN */
        tmp[i] = hi; tmp[n + i] = mid; tmp[2 * n + i] = lo;
    }
    void* buf = mb_new_buffer(g_dev, (size_t)n * 3 * 4, 1 /* private */);
    if (!buf) { free(tmp); return -1; }
    mb_write_buffer(buf, tmp, (size_t)n * 3 * 4);
    free(tmp);
    c->split = buf;
    return 0;
}

/* Publiek: heet vanaf ndb_colcache_invalidate (VRAM mirror weggooien). */
void ndb_gpu_invalidate(void) {
    gpu_drop_all_cols();
}

/* ------------------------------------------------------------------ */
/* Key helpers (CPU-kant)                                              */
/* ------------------------------------------------------------------ */

static int64_t key_to_i64(uint64_t k) {
    /* Inverse van i64_to_key: werkt voor beide domeinen (double bits of int) */
    uint64_t u = (k & 0x8000000000000000ULL) ? (k & ~0x8000000000000000ULL)
                                             : ~k;
    return (int64_t)u;
}

/* ------------------------------------------------------------------ */
/* Hoofdfunctie: GPU aggregate. Returns n_rows, of -1 = fallback CPU.  */
/* ------------------------------------------------------------------ */

#define NDB_GPU_MAX_AGGS 16

int64_t ndb_gpu_aggregate(const int64_t* const* col_data, int64_t n_cols_avail,
                          const int64_t* col_idxs, const int64_t* op_codes,
                          const int64_t* is_real, int64_t n_aggs,
                          int64_t n_rows, int64_t* out, int64_t* first) {
    (void)n_cols_avail;
    if (g_gpu_enabled == 0 || n_aggs <= 0 || n_aggs > NDB_GPU_MAX_AGGS) return -1;
    if (n_rows < g_gpu_threshold) return -1;
    if (g_gpu_avail == -1 && !gpu_init()) { g_st_fallbacks++; return -1; }
    if (g_gpu_avail != 1) { g_st_fallbacks++; return -1; }

    /* Semantiek-waakhonden: COUNT-all (5) heeft GPU niet nodig maar mag:
     * out = n_rows. Ongeldige op codes / kolommen -> CPU. */
    for (int64_t a = 0; a < n_aggs; a++) {
        int64_t op = op_codes[a];
        if (op == 5) continue;               /* count-all: CPU vult n_rows */
        if (op < 0 || op > 3) return -1;
        if (col_idxs[a] < 0 || col_idxs[a] >= n_cols_avail) return -1;
        if (!col_data[col_idxs[a]]) return -1;
    }

    /* Fase 3: REAL SUM vereist float3-split op de kolom. Pre-scan: bouw
     * splits, en breek af naar CPU zodra een kolom unsafe is (NaN/Inf/
     * |x|>1e30) of de split niet gebouwd kan worden (OOM). */
    for (int64_t a = 0; a < n_aggs; a++) {
        if (op_codes[a] != 1 || !is_real[a]) continue;
        int64_t col = col_idxs[a];
        if (col < 0) continue;
        int64_t ci = gpu_get_col(col_data[col], n_rows);
        if (ci < 0) { g_st_fallbacks++; return -1; }
        if (gpu_build_split(ci) != 0) { g_st_fallbacks++; return -1; }
        if (g_gpu_cols[ci].unsafe) { g_st_fallbacks++; return -1; }
    }

    const uint32_t block = 256;
    int64_t n_groups_total = (n_rows + block - 1) / block;
    uint32_t groups = (uint32_t)(n_groups_total > 1024 ? 1024 : n_groups_total);
    uint32_t grid = groups * block;

    void* parts_buf = mb_new_buffer(g_dev, (size_t)groups * 7 * 8, 0 /* shared */);
    void* nbuf      = mb_new_buffer(g_dev, 8, 0);
    void* modebuf   = mb_new_buffer(g_dev, 4, 0);
    void* dummy     = mb_new_buffer(g_dev, 16, 0);   /* split-placeholder mode=0 */
    if (!parts_buf || !nbuf || !modebuf || !dummy) {
        if (parts_buf) mb_release(parts_buf);
        if (nbuf) mb_release(nbuf);
        if (modebuf) mb_release(modebuf);
        if (dummy) mb_release(dummy);
        g_st_fallbacks++; return -1;
    }
    uint64_t nu = (uint64_t)n_rows;
    mb_write_buffer(nbuf, &nu, 8);

    int64_t done = 0;
    /* Parts-cache binnen deze call: herhaalde aggs op dezelfde kolom
     * (SELECT SUM(v),MAX(v),MIN(v) FROM t) hergebruiken 1 dispatch. */
    int64_t last_col = -1;
    int64_t parts[1024 * 7];
    for (int64_t a = 0; a < n_aggs; a++) {
        int64_t op = op_codes[a];
        if (op == 5) { out[a] = n_rows; first[a] = 0; continue; }
        int64_t col = col_idxs[a];
        if (col < 0) continue;
        const int64_t* host = col_data[col];
        if (!host) continue;

        if (col != last_col) {
            int64_t ci = gpu_get_col(host, n_rows);
            if (ci < 0) { g_st_fallbacks++; continue; }
            /* mode=1 alleen als split beschikbaar (REAL kolom met SUM);
             * anders 0: kernel slaat dd-pad over, split buffer = dummy. */
            uint32_t mode = g_gpu_cols[ci].split ? 1u : 0u;
            mb_write_buffer(modebuf, &mode, 4);
            void* splitbuf = g_gpu_cols[ci].split ? g_gpu_cols[ci].split : dummy;
            void* bufs[5] = { g_gpu_cols[ci].vram, parts_buf, nbuf, modebuf, splitbuf };
            mb_dispatch(g_pipeline, g_queue, bufs, 5, grid, 1, 1, block, 1, 1);
            mb_sync(g_queue);
            mb_read_buffer(parts_buf, parts, (size_t)groups * 7 * 8);
            last_col = col;
        }

        if (op == 0) {          /* COUNT non-zero */
            int64_t cnt = 0;
            for (uint32_t g = 0; g < groups; g++) cnt += parts[g * 7 + 0];
            out[a] = cnt;
        } else if (op == 1) {
            if (is_real[a]) {   /* SUM REAL: dd fp32 partials -> fp64 merge */
                double acc = 0.0;
                int ok = 1;
                for (uint32_t g = 0; g < groups && ok; g++) {
                    uint64_t dd = (uint64_t)parts[g * 7 + 6];
                    uint32_t dhb = (uint32_t)(dd & 0xFFFFFFFFULL);
                    uint32_t dlb = (uint32_t)(dd >> 32);
                    union { float f; uint32_t u; } uh, ul;
                    uh.u = dhb; ul.u = dlb;
                    float dh = uh.f, dl = ul.f;
                    /* Waakhond: non-finite partial = onverwacht -> CPU */
                    if (!isfinite((double)dh + (double)dl)) ok = 0;
                    acc += (double)dh + (double)dl;
                }
                if (!ok || !isfinite(acc)) { g_st_fallbacks++; mb_release(parts_buf); mb_release(nbuf); mb_release(modebuf); mb_release(dummy); return -1; }
                union { double d; int64_t i; } u;
                u.d = acc;
                out[a] = u.i;
            } else {            /* SUM int (exact, bewezen fase 2) */
                int64_t s = 0;
                for (uint32_t g = 0; g < groups; g++) s += parts[g * 7 + 1];
                out[a] = s;
            }
        } else if (op == 2) {   /* MAX: int direct, real via key */
            if (is_real[a]) {
                uint64_t mk = 0;
                for (uint32_t g = 0; g < groups; g++) {
                    uint64_t k = (uint64_t)parts[g * 7 + 2];
                    if (g == 0 || k > mk) mk = k;
                }
                out[a] = key_to_i64(mk);
            } else {
                int64_t mv = parts[0 * 7 + 4];
                for (uint32_t g = 1; g < groups; g++)
                    if (parts[g * 7 + 4] > mv) mv = parts[g * 7 + 4];
                out[a] = mv;
            }
            first[a] = 0;
        } else {                /* MIN: int direct, real via key */
            if (is_real[a]) {
                uint64_t mk = 0xFFFFFFFFFFFFFFFFULL;
                for (uint32_t g = 0; g < groups; g++) {
                    uint64_t k = (uint64_t)parts[g * 7 + 3];
                    if (k < mk) mk = k;
                }
                out[a] = key_to_i64(mk);
            } else {
                int64_t mv = parts[0 * 7 + 5];
                for (uint32_t g = 1; g < groups; g++)
                    if (parts[g * 7 + 5] < mv) mv = parts[g * 7 + 5];
                out[a] = mv;
            }
            first[a] = 0;
        }
        done++;
    }

    mb_release(parts_buf);
    mb_release(nbuf);
    mb_release(modebuf);
    mb_release(dummy);

    g_st_queries++;
    g_st_rows += n_rows;
    (void)done;
    return n_rows;
}

/* ------------------------------------------------------------------ */
/* Fase 4a: GPU vector search (L2 top-k) — killer feature internal-ref.      */
/*                                                                      */
/* Patroon: db-matrix (n x d fp32, GPU-resident gecachet per host-     */
/* pointer) x query-vector (d fp32). Kernel berekent per db-rij de     */
/* squared-L2 afstand, elke thread houdt lokaal top-8 bij, thread-     */
/* group merge via shared memory, CPU merge't de per-group tops.       */
/* Vergelijkings-metriek is monotone fp32-key transform.               */
/*                                                                      */
/* Return: n gevonden buren (<= k), of -1 = CPU-fallback.              */
/* out_idx[i]/out_dist[i]: indices + squared-L2 afstanden.             */
/* ------------------------------------------------------------------ */

#define NDB_GPU_VTOPK 8

static const char* GPU_L2_SRC =
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"/* Monotone float -> uint key (zelfde techniek als f64key, 32-bit). */\n"
"inline uint f32key(float f) {\n"
"    uint b = as_type<uint>(f);\n"
"    return (b >> 31) ? ~b : (b | 0x80000000U);\n"
"}\n"
"\n"
"kernel void ndb_gpu_l2topk(device const float* db   [[buffer(0)]],\n"
"                           device const float* q    [[buffer(1)]],\n"
"                           device ulong* topk_out   [[buffer(2)]],\n"
"                           constant uint& n         [[buffer(3)]],\n"
"                           constant uint& d         [[buffer(4)]],\n"
"                           uint gid [[thread_position_in_grid]],\n"
"                           uint lid [[thread_position_in_threadgroup]],\n"
"                           uint gsize [[threads_per_grid]],\n"
"                           uint lsize [[threads_per_threadgroup]],\n"
"                           uint group_id [[threadgroup_position_in_grid]]) {\n"
"    /* lokaal top-k per thread: kkey[k]=monotone key, kidx[k]=row index */\n"
"    uint kkey[8];\n"
"    uint kidx[8];\n"
"    for (int j = 0; j < 8; j++) { kkey[j] = 0xFFFFFFFFU; kidx[j] = 0xFFFFFFFFU; }\n"
"    for (uint i = gid; i < n; i += gsize) {\n"
"        float acc = 0.0f;\n"
"        const device float* row = db + (ulong)i * (ulong)d;\n"
"        for (uint j = 0; j < d; j++) {\n"
"            float diff = row[j] - q[j];\n"
"            acc += diff * diff;\n"
"        }\n"
"        uint key = f32key(acc);\n"
"        if (key < kkey[7]) {\n"
"            int pos = 7;\n"
"            while (pos > 0 && kkey[pos-1] > key) {\n"
"                kkey[pos] = kkey[pos-1]; kidx[pos] = kidx[pos-1];\n"
"                pos--;\n"
"            }\n"
"            kkey[pos] = key; kidx[pos] = i;\n"
"        }\n"
"    }\n"
"    /* threadgroup merge: alle kandidaten naar shared memory, lid 0\n"
"     * doet insertion-merge van 256*8 kandidaten in group top-8. */\n"
"    threadgroup uint sh_key[256 * 8];\n"
"    threadgroup uint sh_idx[256 * 8];\n"
"    for (int j = 0; j < 8; j++) {\n"
"        sh_key[lid * 8 + j] = kkey[j];\n"
"        sh_idx[lid * 8 + j] = kidx[j];\n"
"    }\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    if (lid == 0) {\n"
"        uint bk[8]; uint bi[8];\n"
"        for (int j = 0; j < 8; j++) { bk[j] = 0xFFFFFFFFU; bi[j] = 0xFFFFFFFFU; }\n"
"        for (uint t = 0; t < lsize; t++) {\n"
"            for (int j = 0; j < 8; j++) {\n"
"                uint key = sh_key[t * 8 + j];\n"
"                if (key == 0xFFFFFFFFU) continue;\n"
"                if (key < bk[7]) {\n"
"                    int pos = 7;\n"
"                    while (pos > 0 && bk[pos-1] > key) {\n"
"                        bk[pos] = bk[pos-1]; bi[pos] = bi[pos-1];\n"
"                        pos--;\n"
"                    }\n"
"                    bk[pos] = key; bi[pos] = sh_idx[t * 8 + j];\n"
"                }\n"
"            }\n"
"        }\n"
"        for (int j = 0; j < 8; j++) {\n"
"            topk_out[group_id * 8 + j] = ((ulong)bi[j] << 32) | bk[j];\n"
"        }\n"
"    }\n"
"}\n";

/* aparte pipeline voor L2 top-k */
static void* g_l2_pipeline = NULL;

/* VRAM cache voor vector-db matrices: identity = host float* + n*d */
typedef struct {
    const float* host_ptr;
    int64_t  n;      /* rijen */
    int64_t  d;      /* dim */
    void*    vram;
} GpuVecDb;

#define NDB_GPU_MAX_VECDBS 8
static GpuVecDb g_vecdbs[NDB_GPU_MAX_VECDBS];
static int64_t  g_vecdbs_n = 0;

static void gpu_drop_all_vecdbs(void) {
    if (g_gpu_avail != 1) { g_vecdbs_n = 0; return; }
    for (int64_t i = 0; i < g_vecdbs_n; i++) {
        if (g_vecdbs[i].vram) mb_release(g_vecdbs[i].vram);
        g_vecdbs[i].host_ptr = NULL;
        g_vecdbs[i].vram = NULL;
    }
    g_vecdbs_n = 0;
}

static int64_t gpu_get_vecdb(const float* host, int64_t n, int64_t d) {
    for (int64_t i = 0; i < g_vecdbs_n; i++) {
        if (g_vecdbs[i].host_ptr == host && g_vecdbs[i].n == n && g_vecdbs[i].d == d)
            return i;
    }
    if (g_vecdbs_n >= NDB_GPU_MAX_VECDBS) gpu_drop_all_vecdbs();
    if (g_vecdbs_n >= NDB_GPU_MAX_VECDBS) return -1;
    void* vram = mb_new_buffer(g_dev, (size_t)n * (size_t)d * 4, 1 /* private */);
    if (!vram) return -1;
    mb_write_buffer(vram, host, (size_t)n * (size_t)d * 4);
    g_vecdbs[g_vecdbs_n].host_ptr = host;
    g_vecdbs[g_vecdbs_n].n = n;
    g_vecdbs[g_vecdbs_n].d = d;
    g_vecdbs[g_vecdbs_n].vram = vram;
    g_vecdbs_n++;
    g_st_uploads++;
    g_st_upload_bytes += (int64_t)((size_t)n * (size_t)d * 4);
    return g_vecdbs_n - 1;
}

void ndb_gpu_vec_invalidate(void) {
    gpu_drop_all_vecdbs();
}

int64_t ndb_gpu_l2_topk(const float* db_host, int64_t n, int64_t d,
                        const float* q_host, int64_t k,
                        int64_t* out_idx, float* out_dist) {
    if (g_gpu_enabled != 1 || k < 1 || k > NDB_GPU_VTOPK ||
        !db_host || !q_host || !out_idx || !out_dist || n <= 0 || d <= 0)
        return -1;
    if (g_gpu_avail == -1 && !gpu_init()) { g_st_fallbacks++; return -1; }
    if (g_gpu_avail != 1) { g_st_fallbacks++; return -1; }

    /* lazy L2 pipeline */
    if (!g_l2_pipeline) {
        const char* err = NULL;
        void* lib = mb_compile_lib(g_dev, GPU_L2_SRC, &err);
        if (!lib) { g_st_fallbacks++; return -1; }
        g_l2_pipeline = mb_create_pipe(g_dev, lib, "ndb_gpu_l2topk");
        mb_release(lib);
        if (!g_l2_pipeline) { g_st_fallbacks++; return -1; }
    }

    int64_t vi = gpu_get_vecdb(db_host, n, d);
    if (vi < 0) { g_st_fallbacks++; return -1; }

    const uint32_t block = 256;
    int64_t n_groups_total = (n + block - 1) / block;
    uint32_t groups = (uint32_t)(n_groups_total > 1024 ? 1024 : n_groups_total);
    uint32_t grid = groups * block;

    void* topk_buf = mb_new_buffer(g_dev, (size_t)groups * 8 * 8, 0);
    void* nbuf     = mb_new_buffer(g_dev, 4, 0);
    void* dbuf     = mb_new_buffer(g_dev, 4, 0);
    void* qbuf     = mb_new_buffer(g_dev, (size_t)d * 4, 0);
    if (!topk_buf || !nbuf || !dbuf || !qbuf) {
        if (topk_buf) mb_release(topk_buf);
        if (nbuf) mb_release(nbuf);
        if (dbuf) mb_release(dbuf);
        if (qbuf) mb_release(qbuf);
        g_st_fallbacks++; return -1;
    }
    uint32_t nu = (uint32_t)n, du = (uint32_t)d;
    mb_write_buffer(nbuf, &nu, 4);
    mb_write_buffer(dbuf, &du, 4);
    mb_write_buffer(qbuf, q_host, (size_t)d * 4);

    void* bufs[5] = { g_vecdbs[vi].vram, qbuf, topk_buf, nbuf, dbuf };
    mb_dispatch(g_l2_pipeline, g_queue, bufs, 5, grid, 1, 1, block, 1, 1);
    mb_sync(g_queue);

    uint64_t* topk = (uint64_t*)malloc((size_t)groups * 8 * sizeof(uint64_t));
    if (!topk) {
        mb_release(topk_buf); mb_release(nbuf);
        mb_release(dbuf); mb_release(qbuf);
        g_st_fallbacks++; return -1;
    }
    mb_read_buffer(topk_buf, topk, (size_t)groups * 8 * 8);

    /* CPU merge: per group top-8 -> globale top-k (insertion) */
    int64_t bk_n = 0;
    uint32_t bkk[8]; uint32_t bki[8];
    for (int j = 0; j < 8; j++) { bkk[j] = 0xFFFFFFFFU; bki[j] = 0xFFFFFFFFU; }
    for (uint32_t g = 0; g < groups; g++) {
        for (int j = 0; j < 8; j++) {
            uint64_t v = topk[g * 8 + j];
            uint32_t key = (uint32_t)(v & 0xFFFFFFFFULL);
            uint32_t idx = (uint32_t)(v >> 32);
            if (idx == 0xFFFFFFFFU) continue;
            if (bk_n < k || key < bkk[k - 1]) {
                int pos = (bk_n < k) ? (int)bk_n : (int)k - 1;
                if (bk_n < k) {
                    /* append + bubble omhoog */
                    while (pos > 0 && bkk[pos-1] > key) {
                        bkk[pos] = bkk[pos-1]; bki[pos] = bki[pos-1];
                        pos--;
                    }
                    bkk[pos] = key; bki[pos] = idx;
                    bk_n++;
                } else {
                    while (pos > 0 && bkk[pos-1] > key) {
                        bkk[pos] = bkk[pos-1]; bki[pos] = bki[pos-1];
                        pos--;
                    }
                    bkk[pos] = key; bki[pos] = idx;
                }
            }
        }
    }
    free(topk);
    mb_release(topk_buf); mb_release(nbuf);
    mb_release(dbuf); mb_release(qbuf);

    int64_t out_n = (bk_n < k) ? bk_n : k;
    for (int64_t i = 0; i < out_n; i++) {
        out_idx[i] = (int64_t)bki[i];
        /* inverse monotone key -> float afstand */
        uint32_t kk = bkk[i];
        uint32_t bits = (kk & 0x80000000U) ? (kk & 0x7FFFFFFFU) : ~kk;
        union { uint32_t u; float f; } uf;
        uf.u = bits;
        out_dist[i] = uf.f;
    }

    g_st_queries++;
    g_st_rows += n;
    return out_n;
}

/* ==== internal-ref FASE 4B BEGIN ==== */
/* Fase 4b: gefilterde aggregate kernel (WHERE-pushdown).
 * Bron: scripts/ndb_aggf_kernel.metal + ndb_aggf_host.c.part
 * Gegenereerd door scripts/ndb_build_aggf.py -- handmatige edits
 * gaan verloren bij her-inlasten. */

static const char* GPU_AGGF_SRC =
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"inline ulong f64key(ulong bits) {\n"
"    return (bits >> 63) ? ~bits : (bits | 0x8000000000000000UL);\n"
"}\n"
"\n"
"kernel void ndb_gpu_aggf(device const long* in [[buffer(0)]],\n"
"                         device long* parts [[buffer(1)]],\n"
"                         constant uint& n [[buffer(2)]],\n"
"                         device const long* pop [[buffer(3)]],\n"
"                         constant uint& n_preds [[buffer(4)]],\n"
"                         device const long* f0 [[buffer(5)]],\n"
"                         device const long* f1 [[buffer(6)]],\n"
"                         device const long* f2 [[buffer(7)]],\n"
"                         device const long* f3 [[buffer(8)]],\n"
"                         device const long* f4 [[buffer(9)]],\n"
"                         device const long* f5 [[buffer(10)]],\n"
"                         device const long* f6 [[buffer(11)]],\n"
"                         device const long* f7 [[buffer(12)]],\n"
"                         uint gid [[thread_position_in_grid]],\n"
"                         uint lid [[thread_position_in_threadgroup]],\n"
"                         uint gsize [[threads_per_grid]],\n"
"                         uint group_id [[threadgroup_position_in_grid]],\n"
"                         uint lsize [[threads_per_threadgroup]]) {\n"
"    threadgroup long sh_cnt[256];\n"
"    threadgroup long sh_sum[256];\n"
"    threadgroup ulong sh_kx[256];\n"
"    threadgroup ulong sh_kn[256];\n"
"    threadgroup long sh_ix[256];\n"
"    threadgroup long sh_in[256];\n"
"    threadgroup long sh_mc[256];\n"
"    long cnt = 0;\n"
"    long sum = 0;\n"
"    ulong kx = 0UL;\n"
"    ulong kn = 0xFFFFFFFFFFFFFFFFUL;\n"
"    long ix = -9223372036854775807L;\n"
"    long im = 9223372036854775807L;\n"
"    long im_init = 0;\n"
"    long mc = 0;\n"
"    for (uint i = gid; i < n; i += gsize) {\n"
"        bool ok = true;\n"
"        for (uint p = 0; p < n_preds; p++) {\n"
"            long op = pop[p * 2 + 0];\n"
"            long val = pop[p * 2 + 1];\n"
"            long fv = 0;\n"
"            if (p == 0u) fv = f0[i];\n"
"            else if (p == 1u) fv = f1[i];\n"
"            else if (p == 2u) fv = f2[i];\n"
"            else if (p == 3u) fv = f3[i];\n"
"            else if (p == 4u) fv = f4[i];\n"
"            else if (p == 5u) fv = f5[i];\n"
"            else if (p == 6u) fv = f6[i];\n"
"            else fv = f7[i];\n"
"            bool m = false;\n"
"            if (op == 14L) m = (fv == val);\n"
"            else if (op == 15L) m = (fv != val);\n"
"            else if (op == 16L) m = (fv < val);\n"
"            else if (op == 17L) m = (fv > val);\n"
"            else if (op == 18L) m = (fv <= val);\n"
"            else m = (fv >= val);\n"
"            if (!m) ok = false;\n"
"        }\n"
"        if (!ok) continue;\n"
"        mc++;\n"
"        long v = in[i];\n"
"        if (v != 0) cnt++;\n"
"        sum += v;\n"
"        ulong k = f64key(as_type<ulong>(v));\n"
"        if (k > kx) kx = k;\n"
"        if (k < kn) kn = k;\n"
"        if (im_init == 0) { ix = v; im = v; im_init = 1; }\n"
"        else { if (v > ix) ix = v; if (v < im) im = v; }\n"
"    }\n"
"    sh_cnt[lid] = cnt;\n"
"    sh_sum[lid] = sum;\n"
"    sh_kx[lid] = kx;\n"
"    sh_kn[lid] = kn;\n"
"    sh_ix[lid] = ix;\n"
"    sh_in[lid] = im;\n"
"    sh_mc[lid] = mc;\n"
"    threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    for (uint s = lsize / 2; s > 0; s >>= 1) {\n"
"        if (lid < s) {\n"
"            sh_cnt[lid] += sh_cnt[lid + s];\n"
"            sh_sum[lid] += sh_sum[lid + s];\n"
"            if (sh_kx[lid + s] > sh_kx[lid]) sh_kx[lid] = sh_kx[lid + s];\n"
"            if (sh_kn[lid + s] < sh_kn[lid]) sh_kn[lid] = sh_kn[lid + s];\n"
"            if (sh_ix[lid + s] > sh_ix[lid]) sh_ix[lid] = sh_ix[lid + s];\n"
"            if (sh_in[lid + s] < sh_in[lid]) sh_in[lid] = sh_in[lid + s];\n"
"            sh_mc[lid] += sh_mc[lid + s];\n"
"        }\n"
"        threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"    }\n"
"    if (lid == 0) {\n"
"        parts[group_id * 8 + 0] = sh_cnt[0];\n"
"        parts[group_id * 8 + 1] = sh_sum[0];\n"
"        parts[group_id * 8 + 2] = (long)sh_kx[0];\n"
"        parts[group_id * 8 + 3] = (long)sh_kn[0];\n"
"        parts[group_id * 8 + 4] = sh_ix[0];\n"
"        parts[group_id * 8 + 5] = sh_in[0];\n"
"        parts[group_id * 8 + 6] = 0L;\n"
"        parts[group_id * 8 + 7] = sh_mc[0];\n"
"    }\n"
"}\n"
;

/* HOST-CODE voor internal-ref fase 4b — wordt ge-append aan ndb_gpu.c
   (mechanisch ingelast door scripts/ndb_build_aggf.py; niet direct editten) */

#define NDB_GPU_MAX_PREDS 8

static void* g_aggf_pipeline = NULL;

int64_t ndb_gpu_aggregate_filtered(const int64_t* const* col_data,
                                   int64_t n_cols_avail,
                                   const int64_t* col_idxs, const int64_t* op_codes,
                                   const int64_t* is_real, int64_t n_aggs,
                                   const int64_t* fcol, const int64_t* fop,
                                   const int64_t* fval, int64_t n_preds,
                                   int64_t n_rows, int64_t* out, int64_t* first) {
    if (g_gpu_enabled == 0 || n_aggs <= 0 || n_aggs > NDB_GPU_MAX_AGGS) return -1;
    if (n_rows < g_gpu_threshold) return -1;
    if (n_preds < 1 || n_preds > NDB_GPU_MAX_PREDS) return -1;
    if (g_gpu_avail == -1 && !gpu_init()) { g_st_fallbacks++; return -1; }
    if (g_gpu_avail != 1) { g_st_fallbacks++; return -1; }

    /* Semantiek-waakhonden: zie kernel-comment in ndb_gpu.c */
    for (int64_t a = 0; a < n_aggs; a++) {
        int64_t op = op_codes[a];
        if (op == 5) continue;               /* count-all via match-count */
        if (op < 0 || op > 3) return -1;
        if (col_idxs[a] < 0 || col_idxs[a] >= n_cols_avail) return -1;
        if (!col_data[col_idxs[a]]) return -1;
        if (op == 1 && is_real[a]) return -1; /* gefilterde REAL SUM -> CPU */
    }
    for (int64_t p = 0; p < n_preds; p++) {
        if (fcol[p] < 0 || fcol[p] >= n_cols_avail) return -1;
        if (!col_data[fcol[p]]) return -1;
        if (fop[p] < 14 || fop[p] > 19) return -1;
    }

    /* lazy pipeline */
    if (!g_aggf_pipeline) {
        const char* err = NULL;
        void* lib = mb_compile_lib(g_dev, GPU_AGGF_SRC, &err);
        if (!lib) { g_st_fallbacks++; return -1; }
        g_aggf_pipeline = mb_create_pipe(g_dev, lib, "ndb_gpu_aggf");
        mb_release(lib);
        if (!g_aggf_pipeline) { g_st_fallbacks++; return -1; }
    }

    const uint32_t block = 256;
    int64_t n_groups_total = (n_rows + block - 1) / block;
    uint32_t groups = (uint32_t)(n_groups_total > 1024 ? 1024 : n_groups_total);
    uint32_t grid = groups * block;

    /* VRAM mirrors: predicaat-kolommen (upload once, cache-hit daarna) */
    void* fvram[NDB_GPU_MAX_PREDS];
    for (int64_t p = 0; p < n_preds; p++) {
        int64_t ci = gpu_get_col(col_data[fcol[p]], n_rows);
        if (ci < 0) { g_st_fallbacks++; return -1; }
        fvram[p] = g_gpu_cols[ci].vram;
    }
    for (int64_t a = 0; a < n_aggs; a++) {
        if (op_codes[a] == 5) continue;
        int64_t col = col_idxs[a];
        if (col < 0) continue;
        if (gpu_get_col(col_data[col], n_rows) < 0) { g_st_fallbacks++; return -1; }
    }

    /* pop buffer: [op, val] per predicaat */
    int64_t pop[NDB_GPU_MAX_PREDS * 2];
    for (int64_t p = 0; p < n_preds; p++) {
        pop[p * 2 + 0] = fop[p];
        pop[p * 2 + 1] = fval[p];
    }

    void* parts_buf = mb_new_buffer(g_dev, (size_t)groups * 8 * 8, 0);
    void* nbuf      = mb_new_buffer(g_dev, 8, 0);
    void* popbuf    = mb_new_buffer(g_dev, (size_t)n_preds * 16, 0);
    void* npbuf     = mb_new_buffer(g_dev, 4, 0);
    void* dummy     = mb_new_buffer(g_dev, 16, 0);
    if (!parts_buf || !nbuf || !popbuf || !npbuf || !dummy) {
        if (parts_buf) mb_release(parts_buf);
        if (nbuf) mb_release(nbuf);
        if (popbuf) mb_release(popbuf);
        if (npbuf) mb_release(npbuf);
        if (dummy) mb_release(dummy);
        g_st_fallbacks++; return -1;
    }
    uint64_t nu = (uint64_t)n_rows;
    mb_write_buffer(nbuf, &nu, 8);
    mb_write_buffer(popbuf, pop, (size_t)n_preds * 16);
    uint32_t npu = (uint32_t)n_preds;
    mb_write_buffer(npbuf, &npu, 4);

    int64_t parts[1024 * 8];
    int64_t last_col = -1;
    int64_t match_total = -1;
    int64_t done = 0;
    for (int64_t a = 0; a < n_aggs; a++) {
        int64_t op = op_codes[a];
        if (op == 5) {          /* COUNT(*): match-count uit elke dispatch */
            if (match_total < 0) {
                int64_t ci = gpu_get_col(col_data[fcol[0]], n_rows);
                if (ci < 0) { g_st_fallbacks++; continue; }
                void* bufs[13];
                bufs[0] = g_gpu_cols[ci].vram;
                bufs[1] = parts_buf; bufs[2] = nbuf;
                bufs[3] = popbuf;   bufs[4] = npbuf;
                for (int64_t p = 0; p < 8; p++)
                    bufs[5 + p] = (p < n_preds) ? fvram[p] : dummy;
                mb_dispatch(g_aggf_pipeline, g_queue, bufs, 13, grid, 1, 1, block, 1, 1);
                mb_sync(g_queue);
                mb_read_buffer(parts_buf, parts, (size_t)groups * 8 * 8);
                last_col = fcol[0];
                match_total = 0;
                for (uint32_t g = 0; g < groups; g++) match_total += parts[g * 8 + 7];
            }
            out[a] = match_total;
            first[a] = 0;
            done++;
            continue;
        }
        int64_t col = col_idxs[a];
        if (col < 0) continue;
        if (col != last_col) {
            int64_t ci = gpu_get_col(col_data[col], n_rows);
            if (ci < 0) { g_st_fallbacks++; continue; }
            void* bufs[13];
            bufs[0] = g_gpu_cols[ci].vram;
            bufs[1] = parts_buf; bufs[2] = nbuf;
            bufs[3] = popbuf;   bufs[4] = npbuf;
            for (int64_t p = 0; p < 8; p++)
                bufs[5 + p] = (p < n_preds) ? fvram[p] : dummy;
            mb_dispatch(g_aggf_pipeline, g_queue, bufs, 13, grid, 1, 1, block, 1, 1);
            mb_sync(g_queue);
            mb_read_buffer(parts_buf, parts, (size_t)groups * 8 * 8);
            last_col = col;
        }
        if (match_total < 0) {
            match_total = 0;
            for (uint32_t g = 0; g < groups; g++) match_total += parts[g * 8 + 7];
        }
        if (match_total == 0) {   /* SQL: aggregate over lege set = NULL(0) */
            out[a] = 0;
            first[a] = 1;
            continue;
        }
        if (op == 0) {          /* COUNT non-zero */
            int64_t cnt = 0;
            for (uint32_t g = 0; g < groups; g++) cnt += parts[g * 8 + 0];
            out[a] = cnt;
        } else if (op == 1) {   /* SUM int (exact) */
            int64_t s = 0;
            for (uint32_t g = 0; g < groups; g++) s += parts[g * 8 + 1];
            out[a] = s;
        } else if (op == 2) {   /* MAX */
            if (is_real[a]) {
                uint64_t mk = 0;
                for (uint32_t g = 0; g < groups; g++) {
                    uint64_t k = (uint64_t)parts[g * 8 + 2];
                    if (g == 0 || k > mk) mk = k;
                }
                out[a] = key_to_i64(mk);
            } else {
                int64_t mv = parts[0 * 8 + 4];
                for (uint32_t g = 1; g < groups; g++)
                    if (parts[g * 8 + 4] > mv) mv = parts[g * 8 + 4];
                out[a] = mv;
            }
            first[a] = 0;
        } else {                /* MIN */
            if (is_real[a]) {
                uint64_t mk = 0xFFFFFFFFFFFFFFFFULL;
                for (uint32_t g = 0; g < groups; g++) {
                    uint64_t k = (uint64_t)parts[g * 8 + 3];
                    if (k < mk) mk = k;
                }
                out[a] = key_to_i64(mk);
            } else {
                int64_t mv = parts[0 * 8 + 5];
                for (uint32_t g = 1; g < groups; g++)
                    if (parts[g * 8 + 5] < mv) mv = parts[g * 8 + 5];
                out[a] = mv;
            }
            first[a] = 0;
        }
        done++;
    }

    mb_release(parts_buf);
    mb_release(nbuf);
    mb_release(popbuf);
    mb_release(npbuf);
    mb_release(dummy);

    g_st_queries++;
    g_st_rows += n_rows;
    (void)done;
    return n_rows;
}
/* ==== internal-ref FASE 4B END ==== */
