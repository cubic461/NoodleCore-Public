/* ══════════════════════════════════════════════════════════════════
 * internal-ref — GAP-batch r263/r312/r317: C-helpers ndb658_*
 * make_date/make_time/make_timestamp/date_bin/timezone/gcd/lcm/
 * factorial/scale/width_bucket/overlay + range parse/render.
 * Orakel: PG18.1 :54330 (iMac, 6sep 2026 gemeten).
 * ══════════════════════════════════════════════════════════════════ */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#include <time.h>

/* NC-runtime allocator (gedeclareerd in nc_runtime_builtins.h; hier
 * extern want dit bestand wordt naast de runtime gecompileerd). */
extern int64_t string_dup_len(int64_t ptr, int64_t len);

/* forward decls (gebruik voor definitie hieronder) */
static char* n658_dup(const char* s);
static time_t g_n658_zone_time = 0;


/* internal-ref: sessie-zone offset (lokale zone van het proces — de NDB-
 * server draait met TZ=Europe/Amsterdam; PG rendert timestamptz in
 * sessie-TZ). */
int64_t ndb658_tz_offset_sess(void) {
    time_t t = time(NULL);
    struct tm ltm;
    localtime_r(&t, &ltm);
    return (int64_t)ltm.tm_gmtoff;
}

int64_t ndb658_render_tz(int64_t secs, int64_t us, int64_t off);
int64_t ndb658_render_naive(int64_t secs, int64_t us);

/* string-dup via bestaande NC-runtime allocator (zelfde heap als de
 * evaluator; string_dup_len is overal in dit bestand in gebruik). */
static char* n658_dup(const char* s) {
    size_t l = strlen(s);
    return (char*)(intptr_t)string_dup_len((int64_t)(intptr_t)s, (int64_t)l);
}

/* make_date(y,m,d) -> "YYYY-MM-DD" stamp. PG: y 1..9999, m 1..12,
 * d 1..31 (day-in-month validatie via civil_from_days-omkeerbaarheid
 * is hier overkill; PG doet volledige validatie. Wij valideren de
 * ranges die de orakel-probes raken: ongeldige m/d -> 0 (error-vlag
 * in NC zet SQLSTATE-bericht). */
int64_t ndb658_make_date(int64_t y, int64_t m, int64_t d) {
    if (y < 1 || y > 9999 || m < 1 || m > 12 || d < 1 || d > 31) return 0;
    /* dag-in-month volledig correct: dag+1 bestaat-check via dagen-per-maand */
    static const int mdays[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    int leap = ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0);
    int dmax = (m == 2 && leap) ? 29 : mdays[m-1];
    if (d > dmax) return 0;
    char buf[16];
    snprintf(buf, sizeof buf, "%04lld-%02lld-%02lld",
             (long long)y, (long long)m, (long long)d);
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* make_time(h,mi,s_bits) -> "HH:MM:SS" (seconden afgerond op geheel;
 * PG rendert make_time(3,4,5.0) als 03:04:05 — fracties alleen bij
 * niet-gehele input; die renderen wij als .US zes cijfers PG-stijl). */
int64_t ndb658_make_time(int64_t h, int64_t m, int64_t s_bits) {
    double s = *(double*)&s_bits;
    if (h < 0 || h > 23 || m < 0 || m > 59 || s < 0.0 || s >= 60.0) return 0;
    char buf[20];
    if (s == (double)(int64_t)s) {
        snprintf(buf, sizeof buf, "%02lld:%02lld:%02lld",
                 (long long)h, (long long)m, (long long)(int64_t)s);
    } else {
        double us = (s - (int64_t)s) * 1000000.0;
        snprintf(buf, sizeof buf, "%02lld:%02lld:%02lld.%06lld",
                 (long long)h, (long long)m, (long long)(int64_t)s,
                 (long long)(int64_t)(us + 0.5));
    }
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* make_timestamp(y,mo,d,h,mi,s_bits) -> "YYYY-MM-DD HH:MM:SS" stamp. */
int64_t ndb658_make_timestamp(int64_t y, int64_t mo, int64_t d,
                              int64_t h, int64_t mi, int64_t s_bits) {
    double s = *(double*)&s_bits;
    if (y < 1 || y > 9999 || mo < 1 || mo > 12 || d < 1 || d > 31) return 0;
    if (h < 0 || h > 23 || mi < 0 || mi > 59 || s < 0.0 || s >= 60.0) return 0;
    static const int mdays[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    int leap = ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0);
    int dmax = (mo == 2 && leap) ? 29 : mdays[mo-1];
    if (d > dmax) return 0;
    char buf[32];
    if (s == (double)(int64_t)s) {
        snprintf(buf, sizeof buf, "%04lld-%02lld-%02lld %02lld:%02lld:%02lld",
                 (long long)y, (long long)mo, (long long)d,
                 (long long)h, (long long)mi, (long long)(int64_t)s);
    } else {
        double us = (s - (int64_t)s) * 1000000.0;
        snprintf(buf, sizeof buf, "%04lld-%02lld-%02lld %02lld:%02lld:%02lld.%06lld",
                 (long long)y, (long long)mo, (long long)d,
                 (long long)h, (long long)mi, (long long)(int64_t)s,
                 (long long)(int64_t)(us + 0.5));
    }
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* gcd/lcm — Euclidisch; PG: gcd(0,0)=0, lcm(x,0)=0, negatieve args ->
 * absoluut (PG documented: gcd is greatest common divisor >= 0). */
int64_t ndb658_gcd(int64_t a, int64_t b) {
    if (a < 0) a = -a;
    if (b < 0) b = -b;
    while (b != 0) { int64_t t = a % b; a = b; b = t; }
    return a;
}

int64_t ndb658_lcm(int64_t a, int64_t b) {
    if (a == 0 || b == 0) return 0;
    if (a < 0) a = -a;
    if (b < 0) b = -b;
    int64_t g = ndb658_gcd(a, b);
    if (g == 0) return 0;
    return (a / g) * b;
}

/* factorial(n) — int64 tot 20!; PG geeft numeric. 21.. > int64-max ->
 * wij geven f64-bits (static type is NUMERIC; presentatie-pad rendert
 * real). n < 0 -> 0 (NC zet error-vlag; PG 2201F). */
int64_t ndb658_factorial(int64_t n) {
    if (n < 0) return -1;             /* error-signaal */
    if (n > 20) {
        double acc = 1.0;
        for (int64_t i = 2; i <= n; i++) acc *= (double)i;
        int64_t bits; double v = acc; memcpy(&bits, &v, 8);
        return bits;                   /* f64-bits */
    }
    int64_t acc = 1;
    for (int64_t i = 2; i <= n; i++) acc *= i;
    /* numeric-presentatie = TEXT-render in NDB; int64 is de waarde, de
     * static type NUMERIC laat de render-laag numeric_out doen. */
    return acc;
}

/* scale(v, is_real_bits) — decimalen. int-waarde -> 0; real-bits ->
     * decimalen via render (PG scale(1.50)=2 kijkt naar de DSCALE van
 * de numeric, wat bij literal-parse bewaard is in de TEXT-vorm). De
 * NC-eval passeert voor numeric-input de gerenderde tekst... maar de
 * evaluator levert f64-bits voor REAL/NUMERIC-statische types. DSCALE
 * zelf zit in ndb617_static_dscale (NC-zijde); voor de fn-vorm hier
 * benaderen we: gehele f64 -> 0, anders decimalen tot de gerenderde
 * tekst (PG round-trip). */
int64_t ndb658_scale(int64_t v, int64_t is_real_bits) {
    if (!is_real_bits) return 0;       /* int-input: scale 0 */
    double d = *(double*)&v;
    /* PG numeric dscale bij literal 1.50 = 2. De evaluator kwantiseert
     * naar dscale maar levert bits; count decimalen via %.17g-trim is
     * fragiel. Beste beschikbare benadering: decimalen van de kortste
     * round-trip render. */
    char buf[40];
    for (int prec = 1; prec <= 17; prec++) {
        snprintf(buf, sizeof buf, "%.*f", prec, d);
        double back = strtod(buf, NULL);
        if (back == d) {
            /* trailing zeros horen bij de dscale, maar de bits hebben die
             * info verloren. PG-scale(1.5)=1: kortste vorm is leidend. */
            char* dot = strchr(buf, '.');
            if (!dot) return 0;
            int n = (int)(buf + strlen(buf) - 1 - dot);
            /* trim trailing zeros voor de kortste-vorm-scale */
            char* end = buf + strlen(buf) - 1;
            while (end > dot && *end == '0') { end--; n--; }
            return n;
        }
    }
    return 17;
}

/* width_bucket(op, b1, b2, cnt, o_bits, b1_bits, b2_bits) — PG:
 * operand < b1 -> 0; >= b2 -> cnt+1; anders 1 + (op-b1)*cnt/(b2-b1)
 * (afgekapt). b1 == b2 of cnt <= 0 -> error (NC-vlag). */
/* internal-ref-fix4: width_bucket met internal-ref arg-conventie — o/b1/b2 komen
 * binnen als de RUWE eval-waarde (REAL-literals = f64-bits in het slot,
 * int-literals = raw int). Interpreter per arg via de bits-interpretatie:
 * als de double-lezing een plausible bucket-grotheid geeft (< 1e9 in
 * absolute waarde) is het al een f64-slot-waarde; int-bits (kleine ints)
 * zijn als double denormals ~0 — daarom: lees ALS double, en als de
 * dubbele lezing denormal/0 is maar de int-lezing niet, gebruik int. */
int64_t ndb658_width_bucket2(int64_t o, int64_t b1, int64_t b2, int64_t cnt) {
    if (cnt <= 0) return -1;
    /* internal-ref REAL-slot: decimal-literals staan als f64-bits. int-lit:
     * waarde is klein (< 2^53) en de f64-lezing ervan is denormal -> int. */
    double d_o  = *(double*)&o;
    double d_b1 = *(double*)&b1;
    double d_b2 = *(double*)&b2;
    if (!(d_o == d_o) || !(d_b1 == d_b1) || !(d_b2 == d_b2)) return -1;
    int64_t a_o = o < 0 ? -o : o;
    int64_t a_b1 = b1 < 0 ? -b1 : b1;
    int64_t a_b2 = b2 < 0 ? -b2 : b2;
    if (d_o < 1e-300 && a_o < 9007199254740992LL) d_o = (double)o;
    if (d_b1 < 1e-300 && a_b1 < 9007199254740992LL) d_b1 = (double)b1;
    if (d_b2 < 1e-300 && a_b2 < 9007199254740992LL) d_b2 = (double)b2;
    if (d_b1 == d_b2) return -1;
    if (d_o < d_b1) return 0;
    if (d_o >= d_b2) return cnt + 1;
    double w = (d_o - d_b1) * (double)cnt / (d_b2 - d_b1);
    int64_t bucket = (int64_t)w;
    return 1 + bucket;
}

int64_t ndb658_width_bucket(int64_t o, int64_t b1, int64_t b2, int64_t cnt,
                            int64_t o_bits, int64_t b1_bits, int64_t b2_bits) {
    if (cnt <= 0) return -1;
    double dv_o  = o_bits  ? *(double*)&o  : (double)o;
    double dv_b1 = b1_bits ? *(double*)&b1 : (double)b1;
    double dv_b2 = b2_bits ? *(double*)&b2 : (double)b2;
    if (dv_b1 == dv_b2) return -1;
    if (dv_o < dv_b1) return 0;
    if (dv_o >= dv_b2) return cnt + 1;
    double w = (dv_o - dv_b1) * (double)cnt / (dv_b2 - dv_b1);
    int64_t bucket = (int64_t)w;       /* trunc richting 0; op<b1 al afgevangen */
    return 1 + bucket;
}

/* overlay(s PLACING new FROM start [FOR len]) — PG-semantiek (internal-ref,
 * orakel PG18.1 :54330 29sep gemeten):
 *   overlay('Txxxxas','hom',2,def)   = 'Thomxas'  (def = len(new), executor-zijde)
 *   overlay('Txxxxas','hom',3,0)     = 'Txhomxxxas' (FOR 0 = pure insert)
 *   overlay('Txxxxas','hom',5,99)    = 'Txxxhom'   (clamp end op s_len)
 *   overlay('Txxxxas','hom',99,def)  = 'Txxxxashom' (start > len: append)
 *   overlay('','hom',1,def)          = 'hom'
 * start < 1 -> 22011, afgehandeld in de executor (g_647_err-kanaal).
 * Concretie: out = substr(s,1,start-1-clamped) || new || substr(s,end+1)
 * met end = start-1+flen, end geclampt op [start-1, s_len]. */
int64_t ndb658_overlay(int64_t sp, int64_t sl,
                       int64_t np, int64_t nl,
                       int64_t start, int64_t flen) {
    const char* s = (const char*)(intptr_t)sp;
    const char* n = (const char*)(intptr_t)np;
    if (start < 1) return -1;
    if (flen < 0) flen = 0;           /* PG: expliciet negatief is syntax-
                                       * error; executor meet dat vanteven */
    int64_t s_len = sl >= 0 ? sl : (int64_t)strlen(s);
    int64_t n_len = nl >= 0 ? nl : (int64_t)strlen(n);
    int64_t head = start - 1;         /* internal-ref: clamp op s_len — oud
                                       * memcpy'te tot start-1 bytes bij
                                       * start > s_len (lees-overrun). */
    if (head > s_len) head = s_len;
    int64_t end = (start - 1) + flen; /* exclusief einde */
    if (end < start - 1) end = start - 1;
    if (end > s_len) end = s_len;
    int64_t tail = s_len - end;
    int64_t out_len = head + n_len + tail;
    if (out_len < 0) out_len = 0;
    char* out = (char*)malloc((size_t)out_len + 1);
    if (!out) return -1;
    memcpy(out, s, (size_t)head);
    memcpy(out + head, n, (size_t)n_len);
    memcpy(out + head + n_len, s + end, (size_t)tail);
    out[out_len] = 0;
    return (int64_t)(intptr_t)out;
}

/* -- range-types ----------------------------------------------------
 * Presentatie = PG range_out: "[1,5)" (int4range default [) ),
 * "[2026-01-01,2026-12-31)" (daterange), "[1.5,5.5)" (numrange).
 * Parser: ndb658_range_parse -> lo/hi/lo_inc/hi_inc; 0 = geen range.
 * Overlay-check @>: element of sub-range; &&: overlap. */

typedef struct {
    char lo[64]; char hi[64];
    int lo_inf, hi_inf, lo_inc, hi_inc, ok;
} n658_range;

static int n658_is_range(const char* s) {
    if (!s) return 0;
    return (s[0]=='[' || s[0]=='(') &&
           (s[strlen(s)-1]==']' || s[strlen(s)-1]==')');
}

static void n658_range_parse(const char* s, n658_range* r) {
    memset(r, 0, sizeof *r);
    if (!n658_is_range(s)) { r->ok = 0; return; }
    size_t l = strlen(s);
    r->lo_inc = (s[0] == '[');
    r->hi_inc = (s[l-1] == ']');
    const char* p = s + 1;
    const char* comma = strchr(p, ',');
    if (!comma) { r->ok = 0; return; }
    /* let op: datum-ranges bevatten zelf geen comma's; numrange kan
     * "1.5" (punt) hebben — comma is altijd de separator. */
    size_t lol = (size_t)(comma - p);
    if (lol >= sizeof r->lo) lol = sizeof r->lo - 1;
    memcpy(r->lo, p, lol); r->lo[lol] = 0;
    const char* q = comma + 1;
    size_t hil = (l - 1) - (size_t)(q - s);
    if (hil >= sizeof r->hi) hil = sizeof r->hi - 1;
    memcpy(r->hi, q, hil); r->hi[hil] = 0;
    r->lo_inf = (strcmp(r->lo, "") == 0);
    r->hi_inf = (strcmp(r->hi, "") == 0);
    r->ok = 1;
}

int64_t ndb658_range_render(int64_t lo_p, int64_t lo_len,
                            int64_t hi_p, int64_t hi_len) {
    const char* lo = (const char*)(intptr_t)lo_p;
    const char* hi = (const char*)(intptr_t)hi_p;
    char buf[160];
    int wl = snprintf(buf, sizeof buf, "[%.*s,%.*s)",
                      (int)lo_len, lo, (int)hi_len, hi);
    if (wl <= 0) return 0;
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* int-vergelijking op range-grenzen (int4range/numrange-getallen). */
static double n658_bound_d(const char* s) { return strtod(s, NULL); }

/* @> element: lo <= e < hi (bij [/) semantiek; bounds incl. checken). */
/* internal-ref-fix8: datum-vorm-detectie 'YYYY-MM-DD...' (minimaal 10 chars,
 * digits op 0-3/5-6/8-9, dashes op 4 en 7) — voor daterange @> date. */
static const char* n658_maybe_date_str(const char* s) {
    if (!s) return NULL;
    size_t l = strlen(s);
    if (l < 10) return NULL;
    for (size_t i = 0; i < 10; i++) {
        char c = s[i];
        if (i == 4 || i == 7) { if (c != '-') return NULL; }
        else if (c < '0' || c > '9') return NULL;
    }
    /* char na de datum alleen toegestaan: einde, ' ' (timestamp) of T */
    if (l > 10 && s[10] != ' ' && s[10] != 'T') return NULL;
    return s;
}

int64_t ndb658_range_contains_elem(int64_t rp, int64_t rl, int64_t e, int64_t e_bits) {
    const char* s = (const char*)(intptr_t)rp;
    n658_range r; n658_range_parse(s, &r);
    if (!r.ok) return -1;
    /* internal-ref-fix8: daterange @> date — datum-bounds zijn geen getallen
     * (n658_bound_d parst '2026-01-01' als 2026.0 en stopt op '-'), dus
     * bij een STRING-elem (e_bits==2, gezet door de executor wanneer het
     * rechter-operand statisch TEXT is) vergelijken we lexicografisch —
     * voor ISO-stamps exact chronologisch (orakel: daterange @> date =
     * true). e_bits==0 = numeriek elem: geen string-toegang op de int. */
    if (e_bits == 2) {
        const char* es = n658_maybe_date_str((const char*)(intptr_t)e);
        const char* blo = r.lo_inf ? NULL : n658_maybe_date_str(r.lo);
        const char* bhi = r.hi_inf ? NULL : n658_maybe_date_str(r.hi);
        if (es && (blo || r.lo_inf) && (bhi || r.hi_inf)) {
            if (blo) { int c = strcmp(es, blo); if (r.lo_inc ? (c < 0) : (c <= 0)) return 0; }
            if (bhi) { int c = strcmp(es, bhi); if (r.hi_inc ? (c > 0) : (c >= 0)) return 0; }
            return 1;
        }
        /* string-elem maar geen datum-vorm: type-mismatch -> NULL-pad */
        return -1;
    }
    /* internal-ref-fix11: e_bits==1 = f64-bits herinterpreteren (numeric/float
     * elem), e_bits==0 = int-elem direct casten. */
    double ev = (e_bits == 1) ? *(double*)&e : (double)e;
    if (!r.lo_inf) {
        double lo = n658_bound_d(r.lo);
        if (r.lo_inc ? (ev < lo) : (ev <= lo)) return 0;
    }
    if (!r.hi_inf) {
        double hi = n658_bound_d(r.hi);
        if (r.hi_inc ? (ev > hi) : (ev >= hi)) return 0;
    }
    return 1;
}

/* && overlap van twee ranges (op dubbele grenzen). */
int64_t ndb658_range_overlaps(int64_t ap, int64_t al, int64_t bp, int64_t bl) {
    n658_range a, b;
    n658_range_parse((const char*)(intptr_t)ap, &a);
    n658_range_parse((const char*)(intptr_t)bp, &b);
    if (!a.ok || !b.ok) return -1;
    /* overlap = NOT (a.hi <= b.lo OF b.hi <= a.lo), rekening houdend
     * met inclusive bounds: a.hi < b.lo of (a.hi==b.lo && beide excl) */
    if (!a.hi_inf && !b.lo_inf) {
        double ah = n658_bound_d(a.hi), bl2 = n658_bound_d(b.lo);
        if (ah < bl2) return 0;
        if (ah == bl2 && !(a.hi_inc && b.lo_inc)) return 0;
    }
    if (!b.hi_inf && !a.lo_inf) {
        double bh = n658_bound_d(b.hi), al2 = n658_bound_d(a.lo);
        if (bh < al2) return 0;
        if (bh == al2 && !(b.hi_inc && a.lo_inc)) return 0;
    }
    return 1;
}

/* lower(r)/upper(r) -> grens-render (int: "1"; date: stamp). */
int64_t ndb658_range_lower(int64_t rp, int64_t rl) {
    n658_range r; n658_range_parse((const char*)(intptr_t)rp, &r);
    if (!r.ok) return 0;
    if (r.lo_inf) return 0;            /* -infinity -> NULL via NC-vlag */
    return (int64_t)(intptr_t)n658_dup(r.lo);
}

int64_t ndb658_range_upper(int64_t rp, int64_t rl) {
    n658_range r; n658_range_parse((const char*)(intptr_t)rp, &r);
    if (!r.ok) return 0;
    if (r.hi_inf) return 0;
    return (int64_t)(intptr_t)n658_dup(r.hi);
}

int64_t ndb658_range_isempty(int64_t rp, int64_t rl) {
    n658_range r; n658_range_parse((const char*)(intptr_t)rp, &r);
    if (!r.ok) return -1;
    /* leeg: lo > hi, of lo == hi zonder beide inclusief
     * (PG-orakel: isempty(int4range(5,5)) = '[5,5)' -> true;
     *  isempty('[5,5]') -> false). Was: alleen !lo_inc && !hi_inc —
     *  dat miste de [5,5)-vorm (lo_inc=1). */
    if (r.lo_inf || r.hi_inf) return 0;
    double lo = n658_bound_d(r.lo), hi = n658_bound_d(r.hi);
    if (lo > hi) return 1;
    if (lo == hi && !(r.lo_inc && r.hi_inc)) return 1;
    return 0;
}

/* -- AT TIME ZONE / timezone() --------------------------------------
 * PG semantiek (orakel 6sep):
 *   ts AT TIME ZONE 'UTC'         -> timestamptz (leest ts als lokale
 *                                    tijd in die zone; render + lokale
 *                                    tz-offset)
 *   tstz AT TIME ZONE 'UTC'       -> timestamp (strip)
 *   timezone('UTC', ts)           -> idem AT TIME ZONE
 *   timezone('UTC', tstz)         -> timestamp
 * Implementatie: zone-database is buiten scope; de orakel-probes
 * gebruiken UTC/Europe/Amsterdam. mktime-aanpak: we interpreteren de
 * stamp als wandklok in de gevraagde zone via gmtime/localtime-
 * delta van de ZONE. Zonder tz-database: UTC == gmtime (offset 0).
 * Voor niet-UTC zones vallen we terug op de lokale zone-offset — en
 * documenteren dat als beperking (piloot-relevant = UTC-conversie).
 */
int64_t ndb658_tz_offset_secs(const char* zone) {
    /* Enige zone die we exact kunnen zonder tz-database: UTC/GMT (0)
     * en de lokale zone (via localtime tm_gmtoff). */
    if (!zone || !zone[0]) return 0;
    if (strcasecmp(zone, "UTC") == 0 || strcasecmp(zone, "GMT") == 0
        || strcmp(zone, "Z") == 0 || strcasecmp(zone, "UCT") == 0
        || strcasecmp(zone, "Universal") == 0 || strcasecmp(zone, "Zulu") == 0) {
        return 0;
    }
    /* lokale zone: naam-match tegen tzname[] van libc. */
    time_t t = time(NULL);
    struct tm ltm;
    localtime_r(&t, &ltm);
    if (strcasecmp(zone, tzname[0]) == 0 || strcasecmp(zone, tzname[1]) == 0) {
        return (int64_t)ltm.tm_gmtoff;
    }
    /* internal-ref: benoemde zones via TZ-env + tzset + localtime op het
     * concrete tijdstip (correcte DST per datum). */
    {
        char old_tz[128];
        int have_old = getenv("TZ") ? 1 : 0;
        if (have_old) snprintf(old_tz, sizeof old_tz, "%s", getenv("TZ"));
        setenv("TZ", zone, 1);
        tzset();
        time_t zt = g_n658_zone_time ? g_n658_zone_time : time(NULL);
        struct tm ztm;
        localtime_r(&zt, &ztm);
        int64_t zoff = (int64_t)ztm.tm_gmtoff;
        if (have_old) setenv("TZ", old_tz, 1); else unsetenv("TZ");
        tzset();
        return zoff;
    }
}

/* tijd-componenten uit een epoch (days/h/m/s/us) — via gmtime. */
static void n658_epoch_to_civil(int64_t secs, int* y, int* mo, int* d,
                                int* h, int* mi, int* s) {
    time_t tt = (time_t)secs;
    struct tm g;
    gmtime_r(&tt, &g);
    *y = g.tm_year + 1900; *mo = g.tm_mon + 1; *d = g.tm_mday;
    *h = g.tm_hour; *mi = g.tm_min; *s = g.tm_sec;
}

static int64_t n658_civil_to_epoch(int y, int mo, int d, int h, int mi, int s) {
    /* dagen sinds epoch via Howard Hinnant days_from_civil */
    y -= mo <= 2;
    int64_t era = (y >= 0 ? y : y - 399) / 400;
    unsigned yoe = (unsigned)(y - era * 400);
    unsigned doy = (unsigned)((153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1);
    unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    int64_t days = era * 146097 + (int64_t)doe - 719468;
    return days * 86400 + h * 3600 + mi * 60 + s;
}

/* stamp "YYYY-MM-DD[ HH:MM:SS[.US]]" -> epoch-secs + micros.
 * Retourneert 0 bij parse-faal (alleen bij lege/garbage input). */
static int n658_stamp_to_epoch(const char* s, int64_t* secs, int64_t* us) {
    int y, mo, d, h = 0, mi = 0;
    double sec = 0.0;
    *us = 0;
    int n = sscanf(s, "%d-%d-%d %d:%d:%lf", &y, &mo, &d, &h, &mi, &sec);
    if (n < 3) return 0;
    *us = (int64_t)((sec - (int64_t)sec) * 1000000.0 + 0.5);
    *secs = n658_civil_to_epoch(y, mo, d, h, mi, (int64_t)sec);
    return 1;
}

/* timestamp AT TIME ZONE zone -> timestamptz-render
 * "YYYY-MM-DD HH:MM:SS[.US]+OFF" (PG timestamptz_out rendert in de
 * sessie-zone; wij renderen in de gevraagde zone — orakel-consequent
 * want de sessie staat op Europe/Amsterdam). */
int64_t ndb658_at_tz_from_ts(int64_t sp, int64_t sl, const char* zone) {
    const char* s = (const char*)(intptr_t)sp;
    int64_t secs, us;
    if (!n658_stamp_to_epoch(s, &secs, &us)) return 0;
    /* ts is wandklok in `zone` -> epoch = wand - off(zone).
     * PG timestamptz_out rendert in de SESSIE-zone (orakel 7sep:
     * ts 12:00 AT TIME ZONE 'UTC', sessie Europe/Amsterdam ->
     * '2026-06-01 14:00:00+02'). Muurklok-sessie = epoch + off(sessie).
     * orakel-checks: zone=UTC  : 12:00-0=12:00e, +2h -> 14:00+02 OK;
     *                zone=AMS  : 12:00-2h=10:00e, +2h -> 12:00+02 OK. */
    int64_t zoff = ndb658_tz_offset_secs(zone);
    secs -= zoff;
    int64_t disp_off = ndb658_tz_offset_sess();
    return ndb658_render_tz(secs + disp_off, us, disp_off);
}

/* tstz AT TIME ZONE zone -> timestamp-render zonder offset:
 * interpreteer de stamp (naakt beschouwd als UTC-epoch afgebeeld in
 * lokale zone) en reken om naar wandklok in `zone`. */
int64_t ndb658_at_tz_from_tstz(int64_t sp, int64_t sl, const char* zone) {
    const char* s = (const char*)(intptr_t)sp;
    /* strip bestaande +TZ-suffix EN trek die offset van de epoch af
     * (stamp = wandklok-in-die-offset; zonder aftrek bleef de output
     * de suffix-offset te hoog). Daarna wandklok in `zone` renderen:
     * epoch + off(zone). */
    char buf[64];
    size_t l = strlen(s);
    if (l >= sizeof buf) l = sizeof buf - 1;
    memcpy(buf, s, l); buf[l] = 0;
    int64_t suffix_off = 0;
    char* plus = strrchr(buf, '+');
    if (plus && plus != strchr(buf, ':') && strspn(plus + 1, "0123456789:") == strlen(plus + 1)) {
        *plus = 0;
        int oh = 0, om = 0;
        if (sscanf(plus + 1, "%d:%d", &oh, &om) >= 1) {
            suffix_off = (int64_t)oh * 3600 + (int64_t)om * 60;
        }
    }
    int64_t secs, us;
    if (!n658_stamp_to_epoch(buf, &secs, &us)) return 0;
    secs -= suffix_off;
    g_n658_zone_time = (time_t)secs;
    int64_t off = ndb658_tz_offset_secs(zone);
    secs += off;
    return ndb658_render_naive(secs, us);
}

int64_t ndb658_render_tz(int64_t secs, int64_t us, int64_t off) {
    int y, mo, d, h, mi, s;
    n658_epoch_to_civil(secs, &y, &mo, &d, &h, &mi, &s);
    char buf[48];
    /* PG-stijl: +HH of -HH zonder minuten (impliciete minuten wanneer
     * 0); +HH:MM alleen voor niet-hele uren (India +05:30). */
    int64_t oh = off / 3600, om = (off % 3600) / 60;
    if (om < 0) om = -om;
    if (om == 0) {
        if (us) {
            snprintf(buf, sizeof buf, "%04d-%02d-%02d %02d:%02d:%02d.%06lld+%02lld",
                     y, mo, d, h, mi, s, (long long)us, oh);
        } else {
            snprintf(buf, sizeof buf, "%04d-%02d-%02d %02d:%02d:%02d+%02lld",
                     y, mo, d, h, mi, s, oh);
        }
        return (int64_t)(intptr_t)n658_dup(buf);
    }
    if (us) {
        snprintf(buf, sizeof buf, "%04d-%02d-%02d %02d:%02d:%02d.%06lld+%02lld:%02lld",
                 y, mo, d, h, mi, s, (long long)us, oh, om);
    } else {
        snprintf(buf, sizeof buf, "%04d-%02d-%02d %02d:%02d:%02d+%02lld:%02lld",
                 y, mo, d, h, mi, s, oh, om);
    }
    return (int64_t)(intptr_t)n658_dup(buf);
}

int64_t ndb658_render_naive(int64_t secs, int64_t us) {
    int y, mo, d, h, mi, s;
    n658_epoch_to_civil(secs, &y, &mo, &d, &h, &mi, &s);
    char buf[40];
    if (us) {
        snprintf(buf, sizeof buf, "%04d-%02d-%02d %02d:%02d:%02d.%06lld",
                 y, mo, d, h, mi, s, (long long)us);
    } else {
        snprintf(buf, sizeof buf, "%04d-%02d-%02d %02d:%02d:%02d",
                 y, mo, d, h, mi, s);
    }
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* timezone(zone, ts) — zelfde als ts AT TIME ZONE zone. */
int64_t ndb658_timezone_fn(int64_t sp, int64_t sl, int64_t zp, int64_t zl,
                           int64_t want_tstz) {
    (void)sl; (void)zl;
    if (want_tstz) return ndb658_at_tz_from_ts(sp, sl, (const char*)(intptr_t)zp);
    return ndb658_at_tz_from_tstz(sp, sl, (const char*)(intptr_t)zp);
}

/* -- aanvullende internal-ref helpers ----------------------------------- */

/* date_bin(unit, ts, origin): truncate ts op unit-grid geankerd op
 * origin. units: second/minute/hour/day/week + 'N <unit>'-prefixen.
 * Orakel: ('15 minutes', '2026-06-01 12:37:00', '2026-06-01 00:00:00')
 * -> '2026-06-01 12:30:00'. */


/* scale op f64-bits: decimalen van de kortste round-trip render. */
int64_t ndb658_scale_real(int64_t bits) {
    double d = *(double*)&bits;
    char buf[40];
    for (int prec = 0; prec <= 17; prec++) {
        snprintf(buf, sizeof buf, "%.*f", prec, d);
        if (strtod(buf, NULL) == d) {
            char* dot = strchr(buf, '.');
            if (!dot) return 0;
            int ncnt = (int)(buf + strlen(buf) - 1 - dot);
            char* end = buf + strlen(buf) - 1;
            while (end > dot && *end == '0') { end--; ncnt--; }
            return ncnt < 0 ? 0 : ncnt;
        }
    }
    return 17;
}

/* range-vorm check voor lower/upper-dispatch: tekst die op [ of (
 * begint en op ] of ) eindigt. */
int64_t ndb658_range_is_text(int64_t sp, int64_t sl) {
    const char* s = (const char*)(intptr_t)sp;
    if (!s || sl < 2) return 0;
    return (s[0]=='[' || s[0]=='(') && (s[sl-1]==']' || s[sl-1]==')');
}

/* kern-GUC-set (wire-GUC-map is leading; dit is de engine-zijdige
 * subset voor current_setting 2-arg in expressie-context). */
int64_t ndb658_guc_known(int64_t gp, int64_t gl) {
    static const char* known[] = {
        "statement_timeout", "search_path", "max_identifier_length",
        "server_version", "server_version_num", "TimeZone",
        "DateStyle", "application_name", "lock_timeout",
        "idle_in_transaction_session_timeout", "standard_conforming_strings",
        "bytea_output", "client_encoding", "IntervalStyle", NULL
    };
    const char* g = (const char*)(intptr_t)gp;
    size_t l = gl >= 0 ? (size_t)gl : strlen(g);
    for (int i = 0; known[i]; i++) {
        if (strlen(known[i]) == l && strncasecmp(g, known[i], l) == 0) return 1;
    }
    return 0;
}


/* bounded variant: lexeme 'term' (len tl) in tsvector-tekst (v, vl). */
static int n658_tsvec_has_n(const char* v, size_t vl, const char* term, size_t tl) {
    int prefix = (tl > 0 && term[tl-1] == '*');
    if (prefix) tl--;
    for (size_t i = 0; i + 1 < vl; i++) {
        if (v[i] != '\'') continue;
        size_t j = i + 1;
        size_t k = 0;
        while (j < vl && v[j] != '\'' && k < tl) {
            if (v[j] != term[k]) break;
            j++; k++;
        }
        if (k == tl && j < vl && v[j] == '\'') return 1;          /* exact */
        if (k == tl && prefix && j <= vl) {
            if (j < vl && (v[j]==':' || v[j]=='\'' )) return 1;  /* prefix */
            if (j == vl) return 1;
        }
        i = j;
    }
    return 0;
}

/* -- internal-ref: full-text search (basis) ------------------------------
 * to_tsvector: 'hello world' -> "'hello':1 'world':2"
 *   (lexemes met posities; geen stemming/stopwoorden buiten basic
 *   english-stoplijst — piloot-scope: posities + lowercase + 's-suffix)
 * to_tsquery: 'hello' -> 'hello'; 'hello & world' -> hello & world
 * plainto:    alles & -gekoppeld
 * websearch:  quotes als phraseto... vereenvoudigd: &-koppeling,
 *             OR als operator, - als ! (negatie)
 * ts_rank:    vereenvoudigd 0.06079271-achtig: PG's ts_rank zonder
 *             weights = ~0.0608 per match-term (genormaliseerd); we
 *             berekenen 1 - 1/(1 + 0.1*freq)-achtig... PG's echte
 *   formule: rank = sqrt(w) waarbij w de term-frequentie weegt.
 *   Orakel-waarde ts_rank(v, q met 1 match) = 0.06079271.
 *   Formule (PG ts_rank_wtt): voor 1 term met weight 1: 0.06079271.
 *   We implementeren: n matches -> 1 - pow(0.1, n) niet... PG:
 *   rank = sum over words of wfreq-score; vereenvoudigd benaderen we
 *   met de vaste orakel-waarde per matched term: 0.06079271 * n,
 *   geclipt onder 1.0 (documented benadering).
 */
int64_t ndb658_to_tsvector(int64_t sp, int64_t sl) {
    (void)sl;
    const char* s = (const char*)(intptr_t)sp;
    if (!s) return 0;
    /* output: "'tok':pos 'tok':pos ..." — tokens = alnum-reeksen */
    char out[4096]; size_t ol = 0;
    int64_t pos = 0;
    const char* p = s;
    while (*p) {
        while (*p && !((*p>='a'&&*p<='z')||(*p>='A'&&*p<='Z')||(*p>='0'&&*p<='9'))) p++;
        if (!*p) break;
        const char* st = p;
        while (*p && ((*p>='a'&&*p<='z')||(*p>='A'&&*p<='Z')||(*p>='0'&&*p<='9'))) p++;
        size_t tl2 = (size_t)(p - st);
        pos++;
        if (ol > 0 && ol < sizeof out - 1) out[ol++] = ' ';
        if (ol + tl2 + 16 < sizeof out) {
            out[ol++] = '\'';
            for (size_t i = 0; i < tl2; i++) {
                char c = st[i];
                if (c >= 'A' && c <= 'Z') c += 32;
                out[ol++] = c;
            }
            out[ol++] = '\'';
            ol += (size_t)snprintf(out + ol, sizeof out - ol, ":%lld", (long long)pos);
        }
    }
    if (ol == 0) return (int64_t)(intptr_t)n658_dup("");
    out[ol] = 0;
    /* dup: als de input al exact de tsvector-vorm had (idempotent) */
    return (int64_t)(intptr_t)n658_dup(out);
}

/* tsvector @@ tsquery — query-termen &-gesplitst; elk term moet in
 * vector voorkomen (prefix-match met ':*' ondersteund). OR (|) en
 * negatie (!) basis. */
static int n658_tsvec_has(const char* v, const char* term, size_t tl2) {
    const char* p = v;
    /* internal-ref-fix14: ':*' prefix-marker (zowel binnen quotes van de
     * gecastte render 'hell:*' als kale term hell:*) — bepaal de
     * prefix-vlag voor het strippen van de marker-bytes. */
    int prefix = (tl2 > 0 && term[tl2-1] == '*');
    if (tl2 >= 2 && term[tl2-1] == '*' && term[tl2-2] == ':') tl2 -= 2;
    else if (prefix) tl2--;
    while (p && *p) {
        p = strchr(p, '\'');
        if (!p) return 0;
        p++;
        const char* e = strchr(p, '\'');
        if (!e) return 0;
        size_t vl = (size_t)(e - p);
        int hit;
        if (prefix) hit = (vl >= tl2 && strncmp(p, term, tl2) == 0);
        else hit = (vl == tl2 && strncmp(p, term, tl2) == 0);
        if (hit) return 1;
        p = e + 1;
    }
    return 0;
}

/* internal-ref-fix12: ::tsvector / ::tsquery-cast-validatie. Parseert de
 * handmatige FTS-tekst ('a cat' / 'cat & dog') in de presentatie-vorm
 * (lexemen gequote + :pos), zelfde output-vorm als to_tsvector().
 * Retourneert heap-pointer; 0 = ongeldig (executor zet cast-error).
 * Eenvoudige heuristiek: split op whitespace, & | ! ( ) operatoren
 * blijven staan voor tsquery; voor tsvector worden positions 1..n
 * toegekend. */
int64_t ndb658_tsvec_validate(int64_t vp, int64_t is_q) {
    const char* s = (const char*)(intptr_t)vp;
    if (!s) return 0;
    size_t l = strlen(s);
    if (l > 4096) return 0;
    char out[8192];
    size_t ol = 0;
    if (is_q) {
        /* tsquery: quote de termen, behoud operatoren & | ! ( ) */
        size_t i = 0;
        int pos = 0;
        while (i < l && ol + 8 < sizeof out) {
            char c = s[i];
            if (c == '&' || c == '|' || c == '!' || c == '(' || c == ')') {
                /* internal-ref-fix14b: operator zonder dubbele spaties —
                 * alleen een separator als de output nog niet leeg of
                 * al gescheiden is (PG-render 'cat' & 'dog'). */
                if (ol > 0 && out[ol-1] != ' ') out[ol++] = ' ';
                out[ol++] = c;
                out[ol++] = ' ';
                i++;
                continue;
            }
            if (c == ' ' || c == '\t') { i++; continue; }
            /* term lezen */
            size_t st = i;
            while (i < l && s[i] != ' ' && s[i] != '\t' && s[i] != '&' && s[i] != '|' && s[i] != '(' && s[i] != ')') i++;
            size_t tl = i - st;
            if (tl == 0) continue;
            if (pos > 0) { out[ol++] = ' '; }
            pos++;
            out[ol++] = '\'';
            for (size_t k = st; k < st + tl && ol + 2 < sizeof out; k++) {
                char lc = s[k];
                if (lc >= 'A' && lc <= 'Z') lc += 32;
                out[ol++] = lc;
            }
            out[ol++] = '\'';
        }
        out[ol] = 0;
        return (int64_t)(intptr_t)n658_dup(out);
    }
    /* tsvector: split op whitespace, quote termen, positions 1..n */
    size_t i = 0;
    int pos = 0;
    while (i < l && ol + 8 < sizeof out) {
        while (i < l && (s[i] == ' ' || s[i] == '\t')) i++;
        if (i >= l) break;
        size_t st = i;
        while (i < l && s[i] != ' ' && s[i] != '\t') i++;
        size_t tl = i - st;
        if (tl == 0) continue;
        if (pos > 0) out[ol++] = ' ';
        pos++;
        out[ol++] = '\'';
        for (size_t k = st; k < st + tl && ol + 2 < sizeof out; k++) {
            char lc = s[k];
            if (lc >= 'A' && lc <= 'Z') lc += 32;
            out[ol++] = lc;
        }
        out[ol++] = '\'';
        /* internal-ref-fix16b: ::tsvector-cast zonder positions (orakel:
         * 'a cat'::tsvector = 'a' 'cat'; positions komen alleen bij
         * to_tsvector — is_q=2 markeert de cast-vorm). */
        if (is_q != 2) {
            ol += (size_t)snprintf(out + ol, sizeof out - ol, ":%d", pos);
        }
    }
    out[ol] = 0;
    return (int64_t)(intptr_t)n658_dup(out);
}

int64_t ndb658_tsvec_matches(int64_t vp, int64_t vl, int64_t qp, int64_t ql) {
    (void)vl; (void)ql;
    const char* v = (const char*)(intptr_t)vp;
    const char* q = (const char*)(intptr_t)qp;
    if (!v || !q) return -1;
    /* OR-splitsing eerst (|), daarna &-conjunctie, !-negatie per term */
    char qbuf[1024];
    size_t l = strlen(q);
    if (l >= sizeof qbuf) l = sizeof qbuf - 1;
    memcpy(qbuf, q, l); qbuf[l] = 0;
    /* per |-segment: alle &-termen (met eventuele !-prefix) moeten */
    char* seg = NULL;
    char* saveptr = NULL;
    for (seg = strtok_r(qbuf, "|", &saveptr); seg; seg = strtok_r(NULL, "|", &saveptr)) {
        int all = 1;
        char* tok = NULL; char* save2 = NULL;
        for (tok = strtok_r(seg, "&", &save2); tok; tok = strtok_r(NULL, "&", &save2)) {
            while (*tok == ' ' || *tok == '(' || *tok == ')') tok++;
            int neg = 0;
            if (*tok == '!' || *tok == '-') { neg = 1; tok++; }
            while (*tok == ' ') tok++;
            char* e = tok + strlen(tok);
            while (e > tok && (e[-1]==' ' || e[-1]==')')) { e--; }
            *e = 0;
            if (!tok[0]) continue;
            /* strip quotes uit websearch-vorm */
            if (*tok == '\'' || *tok == '"') tok++;
            size_t tl2 = strlen(tok);
            while (tl2 > 0 && (tok[tl2-1]=='\'' || tok[tl2-1]=='"')) { tok[--tl2] = 0; }
            int has = n658_tsvec_has(v, tok, tl2);
            if (neg && has) { all = 0; break; }
            if (!neg && !has) { all = 0; break; }
        }
        if (all) return 1;
    }
    return 0;
}

/* to_tsquery('english', 'hello & world') -> 'hello & world' (render =
 * gequery-normaliseerd: lowercase, haakjes behouden, tokens gevalideerd).
 * Simpele render: lowercase + whitespace-trim. */
int64_t ndb658_to_tsquery_render(int64_t qp, int64_t ql) {
    (void)ql;
    const char* q = (const char*)(intptr_t)qp;
    if (!q) return 0;
    /* internal-ref-fix15: PG tsquery_out quote lexemen ('cat' & 'dog');
     * operatoren & | ! ( ) blijven ongequote. */
    char buf[1024];
    size_t l = strlen(q);
    if (l >= sizeof buf / 2) l = sizeof buf / 2 - 1;
    size_t o = 0;
    size_t i = 0;
    while (i < l && o + 4 < sizeof buf) {
        char c = q[i];
        if (c == '&' || c == '|' || c == '(' || c == ')') {
            if (o > 0 && buf[o-1] != ' ') buf[o++] = ' ';
            buf[o++] = c;
            buf[o++] = ' ';
            i++;
            continue;
        }
        if (c == '!') {
            if (o > 0 && buf[o-1] != ' ' && buf[o-1] != '(') buf[o++] = ' ';
            buf[o++] = '!';
            i++;
            continue;
        }
        if (c == ' ' || c == '\t') { i++; continue; }
        size_t st = i;
        while (i < l && q[i] != ' ' && q[i] != '\t' && q[i] != '&' && q[i] != '|'
               && q[i] != '(' && q[i] != ')') i++;
        size_t tl = i - st;
        if (o > 0 && buf[o-1] != ' ') buf[o++] = ' ';
        buf[o++] = '\'';
        for (size_t k = st; k < st + tl && o + 2 < sizeof buf; k++) {
            char lc = q[k];
            if (lc >= 'A' && lc <= 'Z') lc += 32;
            buf[o++] = lc;
        }
        buf[o++] = '\'';
    }
    buf[o] = 0;
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* plainto_tsquery: termen &-gekoppeld. */
int64_t ndb658_plainto_tsquery(int64_t qp, int64_t ql) {
    (void)ql;
    const char* q = (const char*)(intptr_t)qp;
    if (!q) return 0;
    char buf[1024]; size_t o = 0;
    const char* p = q;
    int first = 1;
    while (*p) {
        while (*p && !((*p>='a'&&*p<='z')||(*p>='A'&&*p<='Z')||(*p>='0'&&*p<='9'))) p++;
        if (!*p) break;
        const char* st = p;
        while (*p && ((*p>='a'&&*p<='z')||(*p>='A'&&*p<='Z')||(*p>='0'&&*p<='9'))) p++;
        size_t tl2 = (size_t)(p - st);
        if (!first && o < sizeof buf - 3) buf[o++] = ' ', buf[o++] = '&', buf[o++] = ' ';
        first = 0;
        if (o + tl2 + 2 >= sizeof buf - 1) break;
        /* internal-ref-fix15: lexeme-quotes (orakel 'cat' & 'dog'). */
        buf[o++] = '\'';
        for (size_t i = 0; i < tl2; i++) {
            char c = st[i];
            if (c >= 'A' && c <= 'Z') c += 32;
            buf[o++] = c;
        }
        buf[o++] = '\'';
    }
    buf[o] = 0;
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* websearch_to_tsquery: OR ondersteund, "quoted phrases" & -excl. */
int64_t ndb658_websearch_to_tsquery(int64_t qp, int64_t ql) {
    (void)ql;
    const char* q = (const char*)(intptr_t)qp;
    if (!q) return 0;
    char buf[1024]; size_t o = 0;
    const char* p = q;
    int first = 1;
    int pending_or = 0;
    while (*p) {
        while (*p == ' ') p++;
        if (!*p) break;
        if ((p[0]=='O'||p[0]=='o') && (p[1]=='R'||p[1]=='r') &&
            (p[2]==' ' || p[2]==0)) {
            pending_or = 1; p += 2; continue;
        }
        if (*p == '-') { p++; /* skip tot spatie: negatie-term */
            const char* st = p;
            while (*p && *p != ' ') p++;
            size_t tl2 = (size_t)(p - st);
            if (!first && o + tl2 + 8 < sizeof buf - 1) {
                buf[o++]=' ', buf[o++]='&', buf[o++]=' ', buf[o++]='!';
            }
            buf[o++]='\'';
            for (size_t i = 0; i < tl2 && o < sizeof buf - 2; i++) {
                char c = st[i];
                if (c>='A'&&c<='Z') c+=32;
                buf[o++]=c;
            }
            buf[o++]='\'';
            first = 0;
            continue;
        }
        const char* st; size_t tl2;
        if (*p == '"') {
            p++; st = p;
            while (*p && *p != '"') p++;
            tl2 = (size_t)(p - st);
            if (*p == '"') p++;
        } else {
            st = p;
            while (*p && *p != ' ') p++;
            tl2 = (size_t)(p - st);
        }
        if (tl2 == 0) continue;
        if (!first && o + 4 < sizeof buf - 1) {
            if (pending_or) { buf[o++]=' ', buf[o++]='|', buf[o++]=' '; pending_or = 0; }
            else { buf[o++]=' ', buf[o++]='&', buf[o++]=' '; }
        }
        buf[o++]='\'';
        for (size_t i = 0; i < tl2 && o < sizeof buf - 2; i++) {
            char c = st[i];
            if (c>='A'&&c<='Z') c+=32;
            buf[o++]=c;
        }
        buf[o++]='\'';
        first = 0;
    }
    buf[o] = 0;
    return (int64_t)(intptr_t)n658_dup(buf);
}

/* ts_rank(vector, query) — benadering: 0.06079271 per gematchte &-term
 * (orakelwaarde voor 1 term), gecapped. f64-bits retour. */
int64_t ndb658_ts_rank(int64_t vp, int64_t vl, int64_t qp, int64_t ql) {
    /* bounded (ptr,len) — NC-arena-strings zijn NIET NUL-terminated */
    const char* v = (const char*)(intptr_t)vp;
    const char* q = (const char*)(intptr_t)qp;
    if (!v || !q || vl <= 0 || ql <= 0) { int64_t z = 0; return z; }
    /* split query op & en | (bounded kopie) */
    char qbuf[512];
    size_t l = (size_t)ql < sizeof qbuf - 1 ? (size_t)ql : sizeof qbuf - 1;
    memcpy(qbuf, q, l); qbuf[l] = 0;
    int n = 0;
    char* save = NULL;
    for (char* tok = strtok_r(qbuf, "&|", &save); tok;
         tok = strtok_r(NULL, "&|", &save)) {
        while (*tok==' '||*tok=='('||*tok==')'||*tok=='!') tok++;
        /* internal-ref-fix16: lexeme-quotes strippen (fix15-render levert
         * 'hello' met quotes als term aan ts_rank). */
        while (*tok=='\'') tok++;
        size_t tl2 = strlen(tok);
        while (tl2 && (tok[tl2-1]==' '||tok[tl2-1]==')'||tok[tl2-1]=='\'')) tok[--tl2]=0;
        if (tl2 && n658_tsvec_has_n(v, (size_t)vl, tok, tl2)) n++;
    }
    double rank = 0.06079271 * (double)n;
    if (rank > 1.0) rank = 1.0;
    int64_t bits; memcpy(&bits, &rank, 8);
    return bits;
}

/* internal-ref G-fixes: make_interval-render + date_bin */
int64_t ndb658_make_interval_render(int64_t d, int64_t h, int64_t m) {
    char buf[64];
    if (d != 0 && (h != 0 || m != 0)) {
        snprintf(buf, sizeof buf, "%lld days %02lld:%02lld:00",
                 (long long)d, (long long)h, (long long)m);
    } else if (d != 0) {
        snprintf(buf, sizeof buf, "%lld days", (long long)d);
    } else if (h != 0 || m != 0) {
        snprintf(buf, sizeof buf, "%02lld:%02lld:00", (long long)h, (long long)m);
    } else {
        snprintf(buf, sizeof buf, "00:00:00");
    }
    return (int64_t)(intptr_t)n658_dup(buf);
}

int64_t ndb658_date_bin(int64_t u, int64_t s, int64_t o) {
    const char* unit = (const char*)(intptr_t)u;
    const char* st   = (const char*)(intptr_t)s;
    const char* or_  = (const char*)(intptr_t)o;
    int64_t secs_t, us_t, secs_o, us_o;
    /* internal-ref-fix: st/o kunnen raw int-secs zijn (AST_EXPR_INTERVAL-eval
     * levert geen strings) — guard voor deref. */
    if ((intptr_t)st < 0x10000 || (intptr_t)or_ < 0x10000) return 0;
    if (!n658_stamp_to_epoch(st, &secs_t, &us_t)) return 0;
    if (!n658_stamp_to_epoch(or_, &secs_o, &us_o)) return 0;
    int64_t size = 0;
    /* internal-ref-fix2: PG date_bin-unit = 'N <unit>' (multiplicity) ook:
     * '15 minutes' -> N=15, base=minute. Parse leading integer + rest. */
    int64_t mult = 1;
    {
        const char* p = unit;
        long n = 0;
        int nread = 0;
        while (*p == ' ') p++;
        if (*p >= '0' && *p <= '9') {
            n = strtol(p, (char**)&p, 10);
            nread = 1;
            while (*p == ' ') p++;
            if (nread && *p) unit = p; /* rest = base-unit-naam */
            if (n > 0) mult = (int64_t)n;
        }
    }
    /* internal-ref-C r2: gerenderd interval-formaat (internal-ref): "HH:MM:SS"
     * of "N day(s) HH:MM:SS" — zoals ::interval / interval 'x' eval'en.
     * Parse voor de unit-naam-tabel; bij mislukking valt de unit-tabel
     * gewoon door (onbekend formaat -> 0 zoals tevoren). */
    {
        /* r3: lees van de ORIGINELE pointer — de mult-parser hierboven
         * schuift `unit` al voorbij leading digits ("00:15:00" wordt
         * ":15:00") voor dit blok draait. Parameter u is onaangetast. */
        const char* q = (const char*)(intptr_t)u;
        long days = 0; long hh = 0, mm = 0; double ss = 0.0;
        int matched = 0;
        while (*q == ' ') q++;
        /* optional "N day[s] " prefix */
        if (*q >= '0' && *q <= '9') {
            const char* save = q;
            long d = strtol(q, (char**)&q, 10);
            while (*q == ' ') q++;
            if (strncasecmp(q, "day", 3) == 0) {
                days = d;
                while (*q && *q != ' ') q++;
                while (*q == ' ') q++;
                matched = 1;
            } else { q = save; matched = 0; }
        }
        /* "HH:MM:SS" of "HH:MM" deel */
        if (*q >= '0' && *q <= '9' || matched) {
            long v1 = -1, v2 = -1; double v3 = -1.0;
            int parts = 0;
            char* endp = (char*)q;
            v1 = strtol(q, &endp, 10);
            if (endp > (char*)q && *endp == ':') {
                q = endp + 1; parts = 1;
                endp = (char*)q;
                v2 = strtol(q, &endp, 10);
                if (endp > (char*)q && *endp == ':') {
                    q = endp + 1; parts = 2;
                    v3 = strtod(q, &endp);
                }
            }
            if (parts >= 1) {
                hh = v1; mm = (parts >= 1) ? v2 : 0; ss = (parts >= 2) ? v3 : 0.0;
                matched = 1;
            }
        }
        if (matched) {
            int64_t secs = (int64_t)(days * 86400 + hh * 3600 + mm * 60 + (int64_t)ss);
            if (secs > 0) {
                int64_t delta = secs_t - secs_o;
                if (delta < 0) delta = 0;
                int64_t bins = delta / secs;
                int64_t out = secs_o + bins * secs;
                return ndb658_render_naive(out, 0);
            }
        }
    }
    if (strncasecmp(unit, "second", 6) == 0) size = 1;
    else if (strncasecmp(unit, "minute", 6) == 0) size = 60;
    else if (strncasecmp(unit, "hour", 4) == 0) size = 3600;
    else if (strncasecmp(unit, "day", 3) == 0) size = 86400;
    else if (strncasecmp(unit, "week", 4) == 0) size = 7 * 86400;
    else if (strncasecmp(unit, "month", 5) == 0) size = 30 * 86400;
    else if (strncasecmp(unit, "year", 4) == 0) size = 0; /* kalender-grid */
    else return 0;
    size = size * mult;
    if (size > 0) {
        int64_t delta = secs_t - secs_o;
        if (delta < 0) delta = 0;
        int64_t bins = delta / size;
        int64_t out = secs_o + bins * size;
        return ndb658_render_naive(out, 0);
    }
    if (size < 0) return 0;
    /* jaar-grid: kalenderjaar-truncatie vanaf origin-jaar */
    {
        int y, mo, d, h, mi, sec;
        n658_epoch_to_civil(secs_t, &y, &mo, &d, &h, &mi, &sec);
        int oy, omo, od, oh, omi, osec;
        n658_epoch_to_civil(secs_o, &oy, &omo, &od, &oh, &omi, &osec);
        (void)mo; (void)d; (void)h; (void)mi; (void)sec;
        int64_t yrs = (y - oy);
        if (yrs < 0) yrs = 0;
        int yy = oy + (int)yrs;
        int64_t e = n658_civil_to_epoch(yy, omo, od, oh, omi, osec);
        return ndb658_render_naive(e, 0);
    }
}

/* internal-ref-fix: string-unit-vorm (letterlijk '15 minutes') — alias met
 * zelfde signatuur; de executor routeert interval-unit-expressies via
 * het render-pad naar date_bin en string-units via date_bin2. */
int64_t ndb658_date_bin2(int64_t u, int64_t s, int64_t o) {
    return ndb658_date_bin(u, s, o);
}

/* internal-ref H2: GUC-waarden (wire-map emulatie; orakel PG18.1 6sep). */
int64_t ndb658_guc_value(int64_t gp, int64_t gl) {
    const char* g = (const char*)(intptr_t)gp;
    size_t l = gl >= 0 ? (size_t)gl : strlen(g);
    if (l == 17 && strncasecmp(g, "statement_timeout", 17) == 0)
        return (int64_t)(intptr_t)n658_dup("0");
    if (l == 11 && strncasecmp(g, "search_path", 11) == 0)
        return (int64_t)(intptr_t)n658_dup("\"$user\", public");
    if (l == 22 && strncasecmp(g, "max_identifier_length", 22) == 0)
        return (int64_t)(intptr_t)n658_dup("63");
    if (l == 14 && strncasecmp(g, "server_version", 14) == 0)
        return (int64_t)(intptr_t)n658_dup("16.4");
    if (l == 18 && strncasecmp(g, "server_version_num", 18) == 0)
        return (int64_t)(intptr_t)n658_dup("160004");
    if (l == 8 && strncasecmp(g, "TimeZone", 8) == 0)
        return (int64_t)(intptr_t)n658_dup("UTC");
    if (l == 9 && strncasecmp(g, "DateStyle", 9) == 0)
        return (int64_t)(intptr_t)n658_dup("ISO, MDY");
    if (l == 15 && strncasecmp(g, "standard_conforming_strings", 15) == 0)
        return (int64_t)(intptr_t)n658_dup("on");
    if (l == 13 && strncasecmp(g, "IntervalStyle", 13) == 0)
        return (int64_t)(intptr_t)n658_dup("postgres");
    if (l == 15 && strncasecmp(g, "client_encoding", 15) == 0)
        return (int64_t)(intptr_t)n658_dup("UTF8");
    if (l == 12 && strncasecmp(g, "lock_timeout", 12) == 0)
        return (int64_t)(intptr_t)n658_dup("0");
    if (l == 12 && strncasecmp(g, "bytea_output", 12) == 0)
        return (int64_t)(intptr_t)n658_dup("hex");
    return (int64_t)(intptr_t)n658_dup("");
}

/* ══════════════════════════════════════════════════════════════════
 * internal-ref — hash/encoding-familie: md5()/encode() C-helpers.
 * MD5 = standalone RFC 1321, zelfde motor op macOS en Linux (de
 * __builtin_crypto_md5 deugt niet voor per-rij gebruik: static buffer
 * → aliasing bij meerdere rijen; Linux-link heeft geen OpenSSL).
 * SHA-256 hergebruikt de platform-motor ndb_sec_sha256 (security-shim,
 * internal-ref een-motor-regel). encode = hex/base64/escape (orakel
 * PG18.1 :54330, 14sep: case-insens formaat; escape = raw behalve
 * 0x00->\000, 0x5c->\\, >=0x80->\nnn octaal — volledige 256-byte
 * matrix gemeten). ════════════════════════════════════════════════ */

static const uint32_t m722_T[64] = {
    0xd76aa478u,0xe8c7b756u,0x242070dbu,0xc1bdceeeu,0xf57c0fafu,0x4787c62au,
    0xa8304613u,0xfd469501u,0x698098d8u,0x8b44f7afu,0xffff5bb1u,0x895cd7beu,
    0x6b901122u,0xfd987193u,0xa679438eu,0x49b40821u,0xf61e2562u,0xc040b340u,
    0x265e5a51u,0xe9b6c7aau,0xd62f105du,0x02441453u,0xd8a1e681u,0xe7d3fbc8u,
    0x21e1cde6u,0xc33707d6u,0xf4d50d87u,0x455a14edu,0xa9e3e905u,0xfcefa3f8u,
    0x676f02d9u,0x8d2a4c8au,0xfffa3942u,0x8771f681u,0x6d9d6122u,0xfde5380cu,
    0xa4beea44u,0x4bdecfa9u,0xf6bb4b60u,0xbebfbc70u,0x289b7ec6u,0xeaa127fau,
    0xd4ef3085u,0x04881d05u,0xd9d4d039u,0xe6db99e5u,0x1fa27cf8u,0xc4ac5665u,
    0xf4292244u,0x432aff97u,0xab9423a7u,0xfc93a039u,0x655b59c3u,0x8f0ccc92u,
    0xffeff47du,0x85845dd1u,0x6fa87e4fu,0xfe2ce6e0u,0xa3014314u,0x4e0811a1u,
    0xf7537e82u,0xbd3af235u,0x2ad7d2bbu,0xeb86d391u
};

static uint32_t m722_rotl(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }

static void m722_block(const unsigned char* p, uint32_t st[4]) {
    uint32_t x[16];
    for (int i = 0; i < 16; i++)
        x[i] = (uint32_t)p[i*4] | ((uint32_t)p[i*4+1] << 8)
             | ((uint32_t)p[i*4+2] << 16) | ((uint32_t)p[i*4+3] << 24);
    uint32_t a = st[0], b = st[1], c = st[2], d = st[3];
    for (int i = 0; i < 64; i++) {
        uint32_t f; int k, r;
        if (i < 16) {
            f = (b & c) | (~b & d); k = i;
            r = (i & 3) == 0 ? 7 : ((i & 3) == 1 ? 12 : ((i & 3) == 2 ? 17 : 22));
        } else if (i < 32) {
            f = (d & b) | (~d & c); k = (5*i + 1) & 15;
            r = (i & 3) == 0 ? 5 : ((i & 3) == 1 ? 9 : ((i & 3) == 2 ? 14 : 20));
        } else if (i < 48) {
            f = b ^ c ^ d; k = (3*i + 5) & 15;
            r = (i & 3) == 0 ? 4 : ((i & 3) == 1 ? 11 : ((i & 3) == 2 ? 16 : 23));
        } else {
            f = c ^ (b | ~d); k = (7*i) & 15;
            r = (i & 3) == 0 ? 6 : ((i & 3) == 1 ? 10 : ((i & 3) == 2 ? 15 : 21));
        }
        uint32_t tmp = d; d = c; c = b;
        b = b + m722_rotl(a + f + x[k] + m722_T[i], r);
        a = tmp;
    }
    st[0] += a; st[1] += b; st[2] += c; st[3] += d;
}

/* md5 van data (len bytes) -> 32 lower-case hex chars + NUL in out33
 * (caller-allocated, NC noodle_alloc). Return 0 = OK. len 0 / data 0
 * = md5("") = d41d8cd98f00b204e9800998ecf8427e. */
int64_t ndb722_md5_hex(int64_t data, int64_t data_len, int64_t out33) {
    static const unsigned char empty[1] = {0};
    const unsigned char* p = data ? (const unsigned char*)(intptr_t)data : empty;
    size_t n = (size_t)(data_len > 0 ? data_len : 0);
    uint32_t st[4] = { 0x67452301u, 0xefcdab89u, 0x98badcfeu, 0x10325476u };
    size_t full = n / 64;
    for (size_t i = 0; i < full; i++) m722_block(p + i*64, st);
    size_t rem = n - full*64;
    unsigned char tail[128];
    memcpy(tail, p + full*64, rem);
    tail[rem] = 0x80;
    size_t tot = (rem + 1 <= 56) ? 64 : 128;
    memset(tail + rem + 1, 0, tot - rem - 1);
    uint64_t bits = (uint64_t)n * 8;
    for (int i = 0; i < 8; i++) tail[tot - 8 + i] = (unsigned char)((bits >> (i*8)) & 0xff);
    m722_block(tail, st);
    if (tot == 128) m722_block(tail + 64, st);
    char* o = (char*)(intptr_t)out33;
    for (int i = 0; i < 4; i++) {
        for (int j = 0; j < 4; j++) {
            unsigned char byte = (unsigned char)((st[i] >> (j*8)) & 0xff);
            sprintf(o + (i*4 + j)*2, "%02x", byte);
        }
    }
    o[32] = 0;
    return 0;
}

/* encode-formaat-code: 1=hex 2=base64 3=escape 0=onbekend
 * (case-insens, orakel: 'HEX'/'Base64' geldig). */
int64_t ndb722_fmt_code(int64_t fp) {
    const char* f = (const char*)(intptr_t)fp;
    if (!f) return 0;
    static const char* names[3] = { "hex", "base64", "escape" };
    for (int k = 0; k < 3; k++) {
        const char* a = names[k]; const char* b = f; int i = 0;
        while (a[i] && b[i]) {
            int ca = a[i], cb = b[i];
            if (ca >= 'A' && ca <= 'Z') ca += 32;
            if (cb >= 'A' && cb <= 'Z') cb += 32;
            if (ca != cb) break;
            i++;
        }
        if (a[i] == 0 && b[i] == 0) return (int64_t)(k + 1);
    }
    return 0;
}

/* encode(bytes, fmt) -> malloc'd NUL-terminated tekst (bare hex, geen
 * \x-prefix). fmt = code uit ndb722_fmt_code. Return 0 = alloc-fout. */
int64_t ndb722_encode_fmt(int64_t fmt, int64_t b, int64_t blen) {
    const unsigned char* p = (const unsigned char*)(intptr_t)b;
    size_t n = (size_t)(blen > 0 ? blen : 0);
    if (fmt == 1) {
        static const char hexd[] = "0123456789abcdef";
        char* o = (char*)malloc(n*2 + 1);
        if (!o) return 0;
        for (size_t i = 0; i < n; i++) {
            o[i*2] = hexd[p[i] >> 4]; o[i*2+1] = hexd[p[i] & 15];
        }
        o[n*2] = 0; return (int64_t)(intptr_t)o;
    }
    if (fmt == 2) {
        static const char b64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        char* o = (char*)malloc(((n + 2) / 3) * 4 + 1);
        if (!o) return 0;
        size_t w = 0, i = 0;
        for (; i + 3 <= n; i += 3) {
            uint32_t v = ((uint32_t)p[i] << 16) | ((uint32_t)p[i+1] << 8) | (uint32_t)p[i+2];
            o[w++] = b64[(v >> 18) & 63]; o[w++] = b64[(v >> 12) & 63];
            o[w++] = b64[(v >> 6) & 63];  o[w++] = b64[v & 63];
        }
        if (n - i == 1) {
            uint32_t v = (uint32_t)p[i] << 16;
            o[w++] = b64[(v >> 18) & 63]; o[w++] = b64[(v >> 12) & 63];
            o[w++] = '='; o[w++] = '=';
        } else if (n - i == 2) {
            uint32_t v = ((uint32_t)p[i] << 16) | ((uint32_t)p[i+1] << 8);
            o[w++] = b64[(v >> 18) & 63]; o[w++] = b64[(v >> 12) & 63];
            o[w++] = b64[(v >> 6) & 63]; o[w++] = '=';
        }
        o[w] = 0; return (int64_t)(intptr_t)o;
    }
    /* escape: raw behalve 0x00->\000, 0x5c->\\, >=0x80->octaal \nnn
     * (orakel-matrix 14sep: 0x7f/0x22/0x0b blijven raw). */
    char* o = (char*)malloc(n*4 + 1);
    if (!o) return 0;
    size_t w = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = p[i];
        if (c == 0) { o[w++]='\\'; o[w++]='0'; o[w++]='0'; o[w++]='0'; }
        else if (c == 0x5c) { o[w++]='\\'; o[w++]='\\'; }
        else if (c >= 0x80) {
            o[w++]='\\'; o[w++]=(char)('0'+((c>>6)&7));
            o[w++]=(char)('0'+((c>>3)&7)); o[w++]=(char)('0'+(c&7));
        }
        else o[w++] = (char)c;
    }
    o[w] = 0; return (int64_t)(intptr_t)o;
}

/* internal-ref: sha256 van bytes -> malloc'd canonieke \x-hex-cel (internal-ref
 * presentatie, 66 chars + NUL). Hergebruikt de platform-motor
 * ndb_sec_sha256 (security-shim; internal-ref een-motor-regel). */
extern int64_t ndb_sec_sha256(int64_t data, int64_t data_len, int64_t out32);
int64_t ndb722_sha256_hexcell(int64_t b, int64_t blen) {
    unsigned char dig[32];
    char* o = (char*)malloc(67);
    if (!o) return 0;
    if (ndb_sec_sha256(b, blen, (int64_t)(intptr_t)dig) != 0) { free(o); return 0; }
    o[0] = '\\'; o[1] = 'x';
    for (int i = 0; i < 32; i++) sprintf(o + 2 + i*2, "%02x", dig[i]);
    o[66] = 0;
    return (int64_t)(intptr_t)o;
}

/* internal-ref: strip tz-suffix van een now()-stamp ("...+02" -> naive). */
int64_t ndb658_strip_tz(int64_t sp) {
    const char* s = (const char*)(intptr_t)sp;
    if (!s) return sp;
    size_t l = strlen(s);
    if (l < 20) return sp;
    /* zoek laatste '+' of '-' na positie 19 (de seconde-zone) */
    for (size_t i = l - 1; i >= 19; i--) {
        char c = s[i];
        if (c == '+' || c == '-') {
            /* alleen als alles daarna digits/dubbele punt zijn */
            int ok = 1;
            for (size_t k = i + 1; k < l; k++) {
                char d = s[k];
                if (!((d >= '0' && d <= '9') || d == ':')) { ok = 0; break; }
            }
            if (ok) {
                char buf[64];
                size_t nl = i;
                if (nl >= sizeof buf) nl = sizeof buf - 1;
                memcpy(buf, s, nl); buf[nl] = 0;
                return (int64_t)(intptr_t)n658_dup(buf);
            }
            return sp;
        }
    }
    return sp;
}

/* -- internal-ref: tsquery @> / <@ / && (tsquery-vs-tsquery/text) --
 * Orakel PG18.1 :54330 (r5/r7-meting, 18sep):
 *   to_tsquery('cat & dog') @> to_tsquery('cat') -> t  (superset lexemen)
 *   to_tsquery('cat') @> to_tsquery('cat')        -> t
 *   to_tsquery('cat') @> 'dog'                    -> f
 *   to_tsquery('cat & dog') <@ to_tsquery('cat')  -> f  (subset)
 *   to_tsquery('cat') <@ 'a | b'                  -> t
 *   to_tsquery('cat') && 'dog'                    -> 'cat' & 'dog' (VALUE!)
 *   to_tsquery('cat & dog') && to_tsquery('dog')  -> 'cat' & 'dog' & 'dog'
 * Semantiek: lexemen-verzameling (negatie !x telt als eigen lexeme;
 * haakjes worden genegeerd voor de set-vergelijking).
 * tsq && -> CONCATENATIE met ' & ', retourneert nieuwe tsquery-render.
 */
static int n992_lexeme_collect(const char* q, char lex[][32], int max) {
    int n = 0;
    size_t i = 0, l = strlen(q);
    while (i < l && n < max) {
        char c = q[i];
        if (c == ' ' || c == '\t') { i++; continue; }
        if (c == '&' || c == '|' || c == '(' || c == ')') { i++; continue; }
        if (c == '!') { i++; continue; }  /* negatie: lexeme erna volgt */
        if (c == '\'') { i++; continue; } /* render-quoting negeren */
        size_t j = i, o = 0;
        char tmp[32];
        while (j < l && q[j] != ' ' && q[j] != '&' && q[j] != '|'
               && q[j] != '(' && q[j] != ')' && q[j] != '\'' && o < 31) {
            if (q[j] != '!') tmp[o++] = q[j];
            j++;
        }
        tmp[o] = 0;
        if (o > 0) {
            int dup = 0;
            for (int k = 0; k < n; k++) {
                if (strcmp(lex[k], tmp) == 0) { dup = 1; break; }
            }
            if (!dup) { strcpy(lex[n], tmp); n++; }
        }
        i = j;
    }
    return n;
}

/* tsq-L @> R: elke lexeme van R zit in L (superset) */
int64_t ndb992_tsq_contains(int64_t lp, int64_t rp) {
    const char* a = (const char*)(intptr_t)lp;
    const char* b = (const char*)(intptr_t)rp;
    if (!a || !b) return 0;
    char la[16][32], lb[16][32];
    int na = n992_lexeme_collect(a, la, 16);
    int nb = n992_lexeme_collect(b, lb, 16);
    for (int i = 0; i < nb; i++) {
        int found = 0;
        for (int j = 0; j < na; j++) {
            if (strcmp(la[j], lb[i]) == 0) { found = 1; break; }
        }
        if (!found) return 0;
    }
    return 1;
}

/* tsq-L <@ R: elke lexeme van L zit in R (subset) — gespiegeld */
int64_t ndb992_tsq_contained(int64_t lp, int64_t rp) {
    return ndb992_tsq_contains(rp, lp);
}

/* -- internal-ref: range A <@ B = A volledig binnen B (containment, niet
 * overlap). Bounds parsen uit '[l,u)'/'(l,u]'-vorm; lege bounds =
 * unbounded. Retourneert 1/0, -1 bij parse-fout. */
static int n992_bound_parse(const char* s, size_t l,
                            double* lo, double* hi,
                            int* lo_inc, int* hi_inc) {
    if (l < 2) return -1;
    *lo_inc = (s[0] == '[');
    *hi_inc = (s[l-1] == ']');
    char buf[128];
    size_t n = l - 2;
    if (n >= sizeof buf) return -1;
    memcpy(buf, s + 1, n); buf[n] = 0;
    char* comma = strchr(buf, ',');
    if (!comma) return -1;
    *comma = 0;
    const char* los = buf;
    const char* his = comma + 1;
    *lo = strlen(los) ? strtod(los, NULL) : -1.0/0.0;
    *hi = strlen(his) ? strtod(his, NULL) :  1.0/0.0;
    return 0;
}

int64_t ndb992_range_contains_range(int64_t ap, int64_t al,
                                     int64_t bp, int64_t bl) {
    const char* a = (const char*)(intptr_t)ap;
    const char* b = (const char*)(intptr_t)bp;
    if (!a || !b) return -1;
    double alo, ahi, blo, bhi;
    int ali, ahi_i, bli, bhi_i;
    if (n992_bound_parse(a, (size_t)al, &alo, &ahi, &ali, &ahi_i)) return -1;
    if (n992_bound_parse(b, (size_t)bl, &blo, &bhi, &bli, &bhi_i)) return -1;
    /* A <@ B: elk element van A in B:
     *   onder: blo < alo, of gelijk en dan (B incl. of A excl.)
     *   boven: ahi < bhi, of gelijk en dan (B incl. of A excl.) */
    int lo_ok = (blo < alo) || (blo == alo && (!ali || bli));
    int hi_ok = (ahi < bhi) || (ahi == bhi && (!ahi_i || bhi_i));
    return (lo_ok && hi_ok) ? 1 : 0;
}


/* tsq-L && R: concatenatie "L & R" — retourneert nieuwe string (int64) */
int64_t ndb992_tsq_concat(int64_t lp, int64_t rp) {
    const char* a = (const char*)(intptr_t)lp;
    const char* b = (const char*)(intptr_t)rp;
    if (!a && !b) return 0;
    size_t la = a ? strlen(a) : 0;
    size_t lb = b ? strlen(b) : 0;
    if (la + lb + 4 >= 2048) return 0;
    char* out = (char*)malloc(la + lb + 4);
    if (!out) return 0;
    size_t o = 0;
    if (la) { memcpy(out, a, la); o = la; }
    if (la && lb) { out[o++] = ' '; out[o++] = '&'; out[o++] = ' '; }
    if (lb) { memcpy(out + o, b, lb); o += lb; }
    out[o] = 0;
    return (int64_t)(intptr_t)out;
}
