// noodledb_stensor.c -- NoodleDB SCIENTIFIC TENSOR C runtime (internal-ref, ronde 2)
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Bouwt voort op de internal-ref opslagconventie (noodledb_tensor.c) en voegt
// index-semantiek toe: variance per as (upper/lower = contra/co-variant)
// en symmetrie-annotaties.
//
// Layout (single malloc):
//   [ndim] [d0..dN-1] [variance_bits] [nsym] [(a,b,kind) x nsym] [values...]
//   - variance_bits: bit a gezet = as a is upper (contravariant)
//   - kind: 0 = symmetrisch, 1 = antisymmetrisch
//
// ABI: alle functies int64_t handles; doubles reizen als IEEE754 bits in
// int64 (zelfde NC-conventie als internal-ref).
//
// Referentie-implementatie: scripts/noo103/stensor_ref.py (39/39 PASS).

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>

#define NDB_STENSOR_MAX_DIMS 8
#define NDB_STENSOR_MAX_ELEMS (8 * 1024 * 1024)
#define NDB_STENSOR_MAX_LETTERS 26

// internal-ref: magic-marker in woord 0 van de STENSOR header.
// "STENSR\0\0" in de bovenste bits, ndim in de onderste 8. Vanaf nu is
// layout-detectie een exacte check met EEN always-in-bounds read, i.p.v.
// de oude variance/nsym-heuristiek die op internal-ref plain tensors
// ([ndim][dims][values]) woorden BUITEN de allocatie las (24-byte 1D
// tensor -> m[3] OOB in ndb_st_is_st_layout -> ASAN heap-buffer-overflow
// via ndb_stensor_is_c128 op het persist-pad).
// Plain internal-ref tensors hebben ndim<=8 in woord 0 -> vallen nooit onder
// de magic; & 0xFF geeft voor beide layouts de juiste ndim.
#define NDB_ST_HDR_MAGIC      0x5354454E53520000ULL  // "STENSR"
#define NDB_ST_HDR_NDIM_MASK  0xFFULL

static int64_t ndb_st_hdr_ndim(int64_t t) {
    return (int64_t)((uint64_t)*(int64_t*)(intptr_t)t & NDB_ST_HDR_NDIM_MASK);
}

// ========================================
// ALLOCATIE / TOEGANG
// ========================================

// internal-ref ronde 3: dtype + units in de header.
// Layout na de sym-triples: [dtype][unit_id]. Achterwaarts compatibel:
// heuristiek kijkt alleen naar variance/nsym voor de triples.
//   dtype: 0 = f64 (default), 1 = c128 (complex, re/im interleaved doubles)
//   unit_id: index in de unit-tabel (ndb_stensor_unit_* hieronder), 0 = unitloos
static int64_t ndb_st_header_words(int64_t ndim, int64_t nsym) {
    return 1 + ndim + 1 + 1 + 3 * nsym + 2;
}

// Eenheden-tabel (internal-ref ronde 3): natuurkunde type-annotaties.
// compact text-formaat m^kg^s^A^K^mol^cd (SI basiseenheden, machten).
static const char* ndb_st_units[] = {
    "",          // 0: unitloos (dimensionless)
    "m",         // 1: lengte
    "m/s",       // 2: snelheid
    "m/s^2",     // 3: versnelling
    "kg",        // 4: massa
    "kg*m/s^2",  // 5: kracht (N)
    "kg/(m*s^2)",// 6: druk/drukspanning (Pa)
    "kg*m^2",    // 7: traagheidsmoment
    "kg*m^2/s",  // 8: impulsmoment (J*s)
    "s",         // 9: tijd
    "A",         // 10: stroom
    "K",         // 11: temperatuur
    "V",         // 12: spanning kg*m^2/(A*s^3)
    "J",         // 13: energie kg*m^2/s^2
    "W",         // 14: vermogen kg*m^2/s^3
    "Hz",        // 15: frequentie 1/s
};
#define NDB_ST_NUM_UNITS ((int64_t)(sizeof(ndb_st_units) / sizeof(ndb_st_units[0])))

int64_t ndb_stensor_unit_id(const char* text, int64_t text_len) {
    if (!text || text_len <= 0) return 0;
    for (int64_t u = 0; u < NDB_ST_NUM_UNITS; u++) {
        int64_t ul = (int64_t)strlen(ndb_st_units[u]);
        if (ul != text_len) continue;
        if (memcmp(text, ndb_st_units[u], (size_t)text_len) == 0) return u;
    }
    return 0 - 1;  // onbekende unit
}

const char* ndb_stensor_unit_name(int64_t unit_id) {
    if (unit_id < 0 || unit_id >= NDB_ST_NUM_UNITS) return "";
    return ndb_st_units[unit_id];
}

int64_t ndb_stensor_unit_mul(int64_t a, int64_t b) {
    // cirkelvormige tabel-producten voor de meest voorkomende natuurkunde-
    // combinaties (met dit als fallback). Volledige machten-matrix kan later.
    if (a == 0) return b;
    if (b == 0) return a;
    return 0 - 1;  // niet gedefinieerd in v1 — caller kan negeren
}

int64_t ndb_stensor_alloc(int64_t ndim, const int64_t* dims,
                          int64_t variance_bits, int64_t nsym,
                          const int64_t* sym_triples) {
    if (!dims || ndim <= 0 || ndim > NDB_STENSOR_MAX_DIMS) return 0;
    int64_t total = 1;
    for (int64_t i = 0; i < ndim; i++) {
        if (dims[i] <= 0) return 0;
        total *= dims[i];
        if (total > NDB_STENSOR_MAX_ELEMS) return 0;
    }
    if (nsym < 0 || nsym > NDB_STENSOR_MAX_DIMS) return 0;
    size_t words = (size_t)ndb_st_header_words(ndim, nsym);
    // ronde 3: c128 reservéért 2 doubles per element; f64 1. Allocatie-
    // strategie: reserveer altijd 2x — simpele veilige keuze. (Een dtype-
    // switch-kopie (c128->f64) kan later; veilig > compact nu.)
    char* buf = (char*)malloc(words * sizeof(int64_t) + (size_t)total * 2 * sizeof(double));
    if (!buf) return 0;
    memset(buf, 0, words * sizeof(int64_t) + (size_t)total * 2 * sizeof(double));
    int64_t* meta = (int64_t*)buf;
    meta[0] = (int64_t)(NDB_ST_HDR_MAGIC | (uint64_t)ndim);  // internal-ref marker
    for (int64_t i = 0; i < ndim; i++) meta[1 + i] = dims[i];
    meta[1 + ndim] = variance_bits;
    meta[2 + ndim] = nsym;
    for (int64_t s = 0; s < nsym; s++) {
        meta[3 + ndim + 3 * s + 0] = sym_triples[3 * s + 0];
        meta[3 + ndim + 3 * s + 1] = sym_triples[3 * s + 1];
        meta[3 + ndim + 3 * s + 2] = sym_triples[3 * s + 2];
    }
    meta[3 + ndim + 3 * nsym + 0] = 0;  // dtype f64
    meta[3 + ndim + 3 * nsym + 1] = 0;  // unit_id
    return (int64_t)(intptr_t)buf;
}


static int64_t* ndb_st_meta(int64_t t) { return (int64_t*)(intptr_t)t; }

int64_t ndb_stensor_ndim(int64_t t) {
    if (!t) return 0;
    return ndb_st_hdr_ndim(t);
}

int64_t ndb_stensor_shape(int64_t t, int64_t axis) {
    if (!t) return 0;
    int64_t ndim = ndb_st_hdr_ndim(t);
    if (axis < 0 || axis >= ndim) return 0;
    return ndb_st_meta(t)[1 + axis];
}

int64_t ndb_stensor_variance(int64_t t, int64_t axis) {
    if (!t) return 1;
    int64_t ndim = ndb_st_hdr_ndim(t);
    if (axis < 0 || axis >= ndim) return 1;
    return (ndb_st_meta(t)[1 + ndim] >> axis) & 1;
}

void ndb_stensor_set_variance(int64_t t, int64_t axis, int64_t upper) {
    if (!t) return;
    int64_t ndim = ndb_st_hdr_ndim(t);
    if (axis < 0 || axis >= ndim) return;
    int64_t bit = (int64_t)1 << axis;
    if (upper) ndb_st_meta(t)[1 + ndim] |= bit;
    else       ndb_st_meta(t)[1 + ndim] &= ~bit;
}

int64_t ndb_stensor_numel(int64_t t) {
    if (!t) return 0;
    int64_t* m = ndb_st_meta(t);
    int64_t total = 1;
    for (int64_t i = 0; i < ndb_st_hdr_ndim(t); i++) total *= m[1 + i];
    return total;
}

// internal-ref: exacte layout-detectie via de magic-marker (ENkel in-bounds
// reads: woord 0 bestaat altijd). De oude variance/nsym-heuristiek las
// m[1+ndim]/m[2+ndim] die op een 24-byte internal-ref tensor buiten de
// allocatie vielen en was bovendien fundamenteel ambigu (bits van 0.0
// vallen in de variance-range).
static int ndb_st_is_st_layout(int64_t t) {
    uint64_t w0 = (uint64_t)*(int64_t*)(intptr_t)t;
    if ((w0 & ~NDB_ST_HDR_NDIM_MASK) != NDB_ST_HDR_MAGIC) return 0;
    int64_t ndim = (int64_t)(w0 & NDB_ST_HDR_NDIM_MASK);
    return ndim >= 1 && ndim <= NDB_STENSOR_MAX_DIMS;
}

// internal-ref ronde 2: internal-ref plain TENSOR (kolom-waarde) veilig importeren als
// STENSOR voor index-calculus operaties. Echte stensors gaan ongewijzigd door.
// NULL/0 en garbage -> 0. Dit is DE adapter die SQL TENSOR-kolommen koppelt
// aan de wetenschappelijke semantiek.
int64_t ndb_stensor_from_tensor77(int64_t t77); // (hieronder gedefinieerd)
int64_t ndb_stensor_ensure(int64_t t) {
    if (!t) return 0;
    // Garbage-guard voor dereferentie: IEEE754-bits van normale doubles
    // (bijv. 5.0 = 0x4014000000000000) liggen VER boven de macOS heap-range
    // (< 0x0000700000000000). Zelfde defensieve patroon als de val<4096
    // guard in ndb_strdup_if_text — SQL mag nooit crashen op type-mix.
    if ((uint64_t)t > 0x0000700000000000ULL) return 0;
    if (ndb_st_is_st_layout(t)) return t;
    return ndb_stensor_from_tensor77(t);
}

static double* ndb_st_values(int64_t t);

// internal-ref TENSOR-pointer importeren als STENSOR (kopieert waarden + dims).
// internal-ref layout: [ndim][dims...][values] — geen variance/nsym/sym.
int64_t ndb_stensor_from_tensor77(int64_t t77) {
    if (!t77) return 0;
    int64_t ndim = *(int64_t*)(intptr_t)t77;
    if (ndim <= 0 || ndim > NDB_STENSOR_MAX_DIMS) return 0;
    int64_t* m = (int64_t*)(intptr_t)t77;
    const double* v77 = (const double*)(m + 1 + ndim);
    int64_t total = 1;
    for (int64_t i = 0; i < ndim; i++) total *= m[1 + i];
    // alloc stensor met zelfde dims, default variance upper
    int64_t out = ndb_stensor_alloc(ndim, m + 1, (int64_t)((1 << ndim) - 1), 0, NULL);
    if (!out) return 0;
    memcpy(ndb_st_values(out), v77, (size_t)total * sizeof(double));
    return out;
}

// Terug naar internal-ref layout (voor opslag in TENSOR-kolommen).
int64_t ndb_stensor_to_tensor77(int64_t t) {
    if (!t) return 0;
    int64_t* m = ndb_st_meta(t);
    int64_t ndim = ndb_st_hdr_ndim(t);
    int64_t total = ndb_stensor_numel(t);
    size_t bytes = sizeof(int64_t) * (size_t)(1 + ndim) + (size_t)total * sizeof(double);
    char* buf = (char*)malloc(bytes);
    if (!buf) return 0;
    int64_t* mm = (int64_t*)buf;
    mm[0] = ndim;
    for (int64_t i = 0; i < ndim; i++) mm[1 + i] = m[1 + i];
    memcpy(mm + 1 + ndim, ndb_st_values(t), (size_t)total * sizeof(double));
    return (int64_t)(intptr_t)buf;
}

// Flexibele toegang: werkt op beide layouts (STENSOR en internal-ref TENSOR).
// STENSOR header: 1+ndim+1+1+3*nsym woorden. internal-ref: 1+ndim.
// internal-ref: discriminator is nu de magic-marker (exact, 1 read, altijd
// in-bounds). De oude variance/nsym-heuristiek las value-bits als header
// en kon OOB lezen op korte plain tensors.
static double* ndb_st_values(int64_t t) {
    int64_t* m = (int64_t*)(intptr_t)t;
    int64_t ndim = ndb_st_hdr_ndim(t);
    int64_t header;
    if (ndb_st_is_st_layout(t)) {
        int64_t nsym = m[2 + ndim];
        if (nsym < 0 || nsym > NDB_STENSOR_MAX_DIMS) nsym = 0;
        header = ndb_st_header_words(ndim, nsym);
    } else {
        header = 1 + ndim;   // internal-ref layout
    }
    return (double*)(m + header);
}

// Is dit een STENSOR (true) of internal-ref TENSOR (false)?
// internal-ref: exact via magic-marker i.p.v. variance/nsym-heuristiek.
int64_t ndb_stensor_is_stensor(int64_t t) {
    if (!t) return 0;
    return ndb_st_is_st_layout(t);
}

static int64_t ndb_bits_from_double(double d) {
    int64_t b; memcpy(&b, &d, sizeof b); return b;
}
static double ndb_double_from_bits(int64_t b) {
    double d; memcpy(&d, &b, sizeof d); return d;
}

int64_t ndb_stensor_get_flat(int64_t t, int64_t flat) {
    if (!t) return 0;
    int64_t n = ndb_stensor_numel(t);
    if (flat < 0 || flat >= n) return 0;
    return ndb_bits_from_double(ndb_st_values(t)[flat]);
}

void ndb_stensor_set_flat(int64_t t, int64_t flat, int64_t v_bits) {
    if (!t) return;
    int64_t n = ndb_stensor_numel(t);
    if (flat < 0 || flat >= n) return;
    ndb_st_values(t)[flat] = ndb_double_from_bits(v_bits);
}

void ndb_stensor_free(int64_t t) {
    if (!t) return;
    free((void*)(intptr_t)t);
}

// ========================================
// internal-ref ronde 3: dtype / units / complex
// ========================================

int64_t ndb_stensor_dtype(int64_t t) {
    if (!t) return 0;
    if (!ndb_st_is_st_layout(t)) return 0;  // internal-ref plain: default f64
    int64_t nd = ndb_stensor_ndim(t);
    int64_t* m = ndb_st_meta(t);
    int64_t nsym = m[2 + nd];
    if (nsym < 0 || nsym > NDB_STENSOR_MAX_DIMS) return 0;
    return m[3 + nd + 3 * nsym + 0];
}

// internal-ref ronde 3: c128 detectie zonder allocatie (persist pad).
// 1 = STENSOR layout met dtype c128; 0 = plain f64 tensor of stensor.
int64_t ndb_stensor_is_c128(int64_t t) {
    if (!t) return 0;
    if ((uint64_t)t > 0x0000700000000000ULL) return 0;
    if (!ndb_st_is_st_layout(t)) return 0;
    return ndb_stensor_dtype(t) == 1;
}

int64_t ndb_stensor_unit(int64_t t) {
    if (!t) return 0;
    if (!ndb_st_is_st_layout(t)) return 0;  // internal-ref plain: unitloos
    int64_t nd = ndb_stensor_ndim(t);
    int64_t* m = ndb_st_meta(t);
    int64_t nsym = m[2 + nd];
    if (nsym < 0 || nsym > NDB_STENSOR_MAX_DIMS) return 0;
    return m[3 + nd + 3 * nsym + 1];
}

void ndb_stensor_set_unit(int64_t t, int64_t unit_id) {
    if (!t || unit_id < 0 || unit_id >= NDB_ST_NUM_UNITS) return;
    if (!ndb_st_is_st_layout(t)) return;  // internal-ref plain: geen unit-slot
    int64_t nd = ndb_stensor_ndim(t);
    int64_t* m = ndb_st_meta(t);
    int64_t nsym = m[2 + nd];
    if (nsym < 0 || nsym > NDB_STENSOR_MAX_DIMS) return;
    m[3 + nd + 3 * nsym + 1] = unit_id;
}

void ndb_stensor_set_dtype(int64_t t, int64_t dtype) {
    if (!t || (dtype != 0 && dtype != 1)) return;
    if (!ndb_st_is_st_layout(t)) return;  // internal-ref plain: geen dtype-slot
    int64_t nd = ndb_stensor_ndim(t);
    int64_t* m = ndb_st_meta(t);
    int64_t nsym = m[2 + nd];
    if (nsym < 0 || nsym > NDB_STENSOR_MAX_DIMS) return;
    m[3 + nd + 3 * nsym + 0] = dtype;
}

// c128 element-ABI: (re_bits, im_bits) twee int64 IEEE754-paren.
// Interleaved opslag: values[2*i] = re, values[2*i+1] = im.
int64_t ndb_stensor_cget_re(int64_t t, int64_t flat) {
    if (!t || ndb_stensor_dtype(t) != 1) return 0;
    if (flat < 0 || flat >= ndb_stensor_numel(t)) return 0;
    return ndb_bits_from_double(ndb_st_values(t)[2 * flat]);
}
int64_t ndb_stensor_cget_im(int64_t t, int64_t flat) {
    if (!t || ndb_stensor_dtype(t) != 1) return 0;
    if (flat < 0 || flat >= ndb_stensor_numel(t)) return 0;
    return ndb_bits_from_double(ndb_st_values(t)[2 * flat + 1]);
}
void ndb_stensor_cset(int64_t t, int64_t flat, int64_t re_bits, int64_t im_bits) {
    if (!t || ndb_stensor_dtype(t) != 1) return;
    if (flat < 0 || flat >= ndb_stensor_numel(t)) return;
    ndb_st_values(t)[2 * flat] = ndb_double_from_bits(re_bits);
    ndb_st_values(t)[2 * flat + 1] = ndb_double_from_bits(im_bits);
}

// Complex literal '[[1+2i,3-1i]]' -> c128 tensor. Parser: hergebruik de
// structuur-walk van parse_literal maar met complexe blad-parsing.
int64_t ndb_stensor_parse_c128(const char* text, int64_t text_len) {
    // dim-walk identiek: we tellen bladeren opnieuw via een lichte scan.
    // Blad = getal mogelijk gevolgd door +/- en tweede getal met i.
    if (!text || text_len < 3) return 0;
    int64_t start = 0;
    while (start < text_len && (text[start] == ' ' || text[start] == '\t')) start++;
    if (start >= text_len || text[start] != '[') return 0;
    int64_t depth = 0, max_depth = 0;
    for (int64_t i = start; i < text_len; i++) {
        if (text[i] == '[') { depth++; if (depth > max_depth) max_depth = depth; }
        else if (text[i] == ']') depth--;
    }
    if (max_depth < 1 || max_depth > NDB_STENSOR_MAX_DIMS) return 0;
    int64_t dims[NDB_STENSOR_MAX_DIMS];
    memset(dims, 0, sizeof dims);
    int64_t inside_first[NDB_STENSOR_MAX_DIMS + 1];
    int64_t child_seen[NDB_STENSOR_MAX_DIMS + 1];
    memset(inside_first, 0, sizeof inside_first);
    memset(child_seen, 0, sizeof child_seen);
    depth = 0;
    int64_t expect_element = 1, leaf_count = 0;
    for (int64_t i = start; i < text_len; i++) {
        char c = text[i];
        if (c == '[') {
            depth++;
            if (depth == 1) inside_first[1] = 1;
            else {
                int64_t is_first = (child_seen[depth - 1] == 0) ? 1 : 0;
                inside_first[depth] = (inside_first[depth - 1] && is_first) ? 1 : 0;
                if (expect_element) {
                    if (inside_first[depth - 1]) dims[depth - 2]++;
                    child_seen[depth - 1]++;
                }
            }
            child_seen[depth] = 0;
            expect_element = 1;
        } else if (c == ']') { depth--; expect_element = 0; }
        else if (c == ',') { expect_element = 1; }
        else if (c == ' ' || c == '\t' || c == '\n' || c == '\r') { }
        else {
            if (expect_element && depth >= 1) {
                if (inside_first[depth]) dims[depth - 1]++;
                child_seen[depth]++;
                leaf_count++;
            }
            expect_element = 0;
        }
    }
    int64_t numel = 1;
    for (int64_t a = 0; a < max_depth; a++) numel *= dims[a];
    if (numel != leaf_count || leaf_count == 0) return 0;

    int64_t t = ndb_stensor_alloc(max_depth, dims, (int64_t)((1 << max_depth) - 1), 0, NULL);
    if (!t) return 0;
    ndb_stensor_set_dtype(t, 1);
    double* v = ndb_st_values(t);
    int64_t vi = 0;
    const char* p = text + start;
    const char* end = text + text_len;
    while (p < end) {
        char c = *p;
        if ((c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.') {
            char* e = NULL;
            double re = strtod(p, &e);
            if (e == p) { ndb_stensor_free(t); return 0; }
            p = e;
            double im = 0.0;
            int has_im = 0;
            // skip spaties tussen re en imaginaire deel
            while (p < end && (*p == ' ')) p++;
            if (p < end && (*p == '+' || *p == '-')) {
                char* e2 = NULL;
                double im2 = strtod(p, &e2);
                if (e2 != p) {
                    // verwacht direct daarna 'i' (of 'j')
                    const char* q = e2;
                    while (q < end && *q == ' ') q++;
                    if (q < end && (*q == 'i' || *q == 'j')) {
                        im = im2; has_im = 1; p = q + 1;
                    }
                }
            }
            // zuiver imaginair blad zoals "2i" (start met cijfer + i)
            if (!has_im) {
                const char* q = p;
                while (q < end && *q == ' ') q++;
                if (q < end && *q == 'i') { im = re; re = 0.0; p = q + 1; }
            }
            if (vi < numel) {
                v[2 * vi] = re;
                v[2 * vi + 1] = im;
                vi++;
            }
            continue;
        }
        p++;
    }
    if (vi != numel) { ndb_stensor_free(t); return 0; }
    return t;
}

// Complex multiply helper (a+bi)(c+di)
static void ndb_cmul(double ar, double ai, double br, double bi,
                     double* rr, double* ri) {
    *rr = ar * br - ai * bi;
    *ri = ar * bi + ai * br;
}

// ========================================
// LITERAAL PARSE / NAAR TEXT
// (zelfde geneste-brackets formaat als internal-ref; variance default alles upper)
// ========================================

// Parse volgens hetzelfde first-child-chain algoritme als internal-ref
// (ndb_tensor_parse_literal): dims[axis] = kinderen van de eerste lijst op
// die diepte; ragged input wordt afgewezen door product==leaf_count check.
int64_t ndb_stensor_parse_literal(const char* text, int64_t text_len) {
    if (!text || text_len < 3) return 0;
    int64_t start = 0;
    while (start < text_len && (text[start] == ' ' || text[start] == '\t')) start++;
    if (start >= text_len || text[start] != '[') return 0;

    // max nesting diepte = kandidaat ndim
    int64_t depth = 0, max_depth = 0;
    for (int64_t i = start; i < text_len; i++) {
        if (text[i] == '[') { depth++; if (depth > max_depth) max_depth = depth; }
        else if (text[i] == ']') depth--;
    }
    if (max_depth < 1 || max_depth > NDB_STENSOR_MAX_DIMS) return 0;

    int64_t dims[NDB_STENSOR_MAX_DIMS];
    memset(dims, 0, sizeof(dims));
    int64_t inside_first[NDB_STENSOR_MAX_DIMS + 1];
    int64_t child_seen[NDB_STENSOR_MAX_DIMS + 1];
    memset(inside_first, 0, sizeof(inside_first));
    memset(child_seen, 0, sizeof(child_seen));
    depth = 0;
    int64_t expect_element = 1, leaf_count = 0;
    for (int64_t i = start; i < text_len; i++) {
        char c = text[i];
        if (c == '[') {
            depth++;
            if (depth == 1) {
                inside_first[1] = 1;
            } else {
                int64_t is_first = (child_seen[depth - 1] == 0) ? 1 : 0;
                inside_first[depth] = (inside_first[depth - 1] && is_first) ? 1 : 0;
                if (expect_element) {
                    if (inside_first[depth - 1]) dims[depth - 2]++;
                    child_seen[depth - 1]++;
                }
            }
            child_seen[depth] = 0;
            expect_element = 1;
        } else if (c == ']') {
            depth--;
            expect_element = 0;
        } else if (c == ',') {
            expect_element = 1;
        } else if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
            // whitespace houdt status aan
        } else {
            // getal-teken — blad van de huidige lijst
            if (expect_element && depth >= 1) {
                if (inside_first[depth]) dims[depth - 1]++;
                child_seen[depth]++;
                leaf_count++;
            }
            expect_element = 0;
        }
    }
    int64_t numel = 1;
    for (int64_t a = 0; a < max_depth; a++) numel *= dims[a];
    if (numel != leaf_count || leaf_count == 0) return 0;

    int64_t t = ndb_stensor_alloc(max_depth, dims, (int64_t)((1 << max_depth) - 1), 0, NULL);
    if (!t) return 0;
    double* v = ndb_st_values(t);
    int64_t vi = 0;
    const char* p = text + start;
    const char* end = text + text_len;
    while (p < end) {
        char c = *p;
        if ((c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.') {
            char* e = NULL;
            double val = strtod(p, &e);
            if (e == p) { ndb_stensor_free(t); return 0; }
            if (vi < numel) v[vi++] = val;
            p = e;
            continue;
        }
        p++;
    }
    return t;
}

int64_t ndb_stensor_to_text(int64_t t, char* buf, int64_t buf_len) {
    if (!t || !buf || buf_len <= 0) return 0;
    int64_t* m = ndb_st_meta(t);
    int64_t ndim = ndb_st_hdr_ndim(t);
    int64_t n = ndb_stensor_numel(t);
    double* v = ndb_st_values(t);
    int64_t pos = 0;
    // internal-ref ronde 3: c128 dtype -> elementen als "re+imi" (re/im interleaved)
    // dtype woord = meta[3 + ndim + 3*nsym], nsym = meta[2 + ndim]
    int64_t is_c128 = (m[3 + ndim + 3 * m[2 + ndim] + 0] == 1);
    for (int64_t dd = 0; dd < ndim; dd++) {
        if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
        buf[pos++] = '[';
    }
    for (int64_t e = 0; e < n; e++) {
        if (e > 0) {
            // aantal te sluiten brackets = trailing radix-nullen van e (row-major)
            int64_t close_count = 0;
            int64_t stride = 1;
            for (int64_t dd = ndim - 1; dd >= 1; dd--) {
                stride *= m[1 + dd];
                if (stride > 0 && (e % stride) == 0) close_count++;
                else break;
            }
            for (int64_t k = 0; k < close_count; k++) {
                if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
                buf[pos++] = ']';
            }
            if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
            buf[pos++] = ',';
            for (int64_t k = 0; k < close_count; k++) {
                if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
                buf[pos++] = '[';
            }
        }
        if (is_c128) {
            double re = v[2 * e], im = v[2 * e + 1];
            int written;
            if (im < 0.0)
                written = snprintf(buf + pos, (size_t)(buf_len - pos - 1),
                                   "%.6f%.6fi", re, im);
            else
                written = snprintf(buf + pos, (size_t)(buf_len - pos - 1),
                                   "%.6f+%.6fi", re, im);
            if (written < 0) { buf[pos] = '\0'; return pos; }
            pos += written;
        } else {
            int written = snprintf(buf + pos, (size_t)(buf_len - pos - 1), "%.6f", v[e]);
            if (written < 0) { buf[pos] = '\0'; return pos; }
            pos += written;
        }
        if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
    }
    for (int64_t dd = 0; dd < ndim; dd++) {
        if (pos >= buf_len - 1) { buf[pos] = '\0'; return pos; }
        buf[pos++] = ']';
    }
    buf[pos] = '\0';
    return pos;
}

// ========================================
// EINSUM — expand -> elementwise -> reduce
// spec: "ik,kj->ij"; zonder '->': volledige contractie (scalair),
// zoals referentie (trace 'ii').
// ========================================

typedef struct {
    int64_t dim[NDB_STENSOR_MAX_LETTERS];      // letter -> dim (0 = onbekend)
    int64_t n_letters;
    char     order[NDB_STENSOR_MAX_LETTERS];   // eerste-volgorde van voorkomen
} ndb_st_letters;

static int64_t ndb_st_letter_index(ndb_st_letters* L, char c) {
    for (int64_t i = 0; i < L->n_letters; i++)
        if (L->order[i] == c) return i;
    if (L->n_letters >= NDB_STENSOR_MAX_LETTERS) return -1;
    L->order[L->n_letters] = c;
    return L->n_letters++;
}
static void ndb_st_strides(int64_t t, int64_t* out);

// c128 einsum — zelfde index-planning als de f64 versie, maar met complexe
// multiplicatie en sommatie. Ondersteunt dezelfde specs ('ik,kj->ij' etc.).
int64_t ndb_stensor_einsum_c128(const char* spec, int64_t spec_len,
                                int64_t a, int64_t b) {
    if (!spec || spec_len <= 0 || !a) return 0;
    if (ndb_stensor_dtype(a) != 1) return 0;
    if (b && ndb_stensor_dtype(b) != 1) return 0;
    int64_t two_inputs = (b != 0);

    char in0[NDB_STENSOR_MAX_DIMS + 1];
    char in1[NDB_STENSOR_MAX_DIMS + 1];
    char out_s[NDB_STENSOR_MAX_LETTERS + 1];
    int64_t p0 = 0, p1 = 0, po = 0, part = 0;
    for (int64_t i = 0; i < spec_len; i++) {
        char c = spec[i];
        if (c == '-') continue;
        if (c == '>') { part = 2; continue; }
        if (c == ',') { part = 1; continue; }
        if (c == ' ') continue;
        if (part == 0) { if (p0 < NDB_STENSOR_MAX_DIMS) in0[p0++] = c; }
        else if (part == 1) { if (p1 < NDB_STENSOR_MAX_DIMS) in1[p1++] = c; }
        else { if (po < NDB_STENSOR_MAX_LETTERS) out_s[po++] = c; }
    }
    in0[p0] = 0; in1[p1] = 0; out_s[po] = 0;
    if ((int64_t)strlen(in0) != ndb_stensor_ndim(a)) return 0;
    if (two_inputs && (int64_t)strlen(in1) != ndb_stensor_ndim(b)) return 0;

    ndb_st_letters LT; memset(&LT, 0, sizeof LT);
    int64_t* ma = ndb_st_meta(a);
    for (int64_t ax = 0; ax < p0; ax++) {
        int64_t li = ndb_st_letter_index(&LT, in0[ax]);
        if (li < 0) return 0;
        int64_t d = ma[1 + ax];
        if (LT.dim[li] == 0) LT.dim[li] = d;
        else if (LT.dim[li] != d) return 0;
    }
    if (two_inputs) {
        int64_t* mb = ndb_st_meta(b);
        for (int64_t ax = 0; ax < p1; ax++) {
            int64_t li = ndb_st_letter_index(&LT, in1[ax]);
            if (li < 0) return 0;
            int64_t d = mb[1 + ax];
            if (LT.dim[li] == 0) LT.dim[li] = d;
            else if (LT.dim[li] != d) return 0;
        }
    }
    int64_t out_li[NDB_STENSOR_MAX_LETTERS];
    for (int64_t k = 0; k < po; k++) {
        int64_t li = -1;
        for (int64_t i = 0; i < LT.n_letters; i++)
            if (LT.order[i] == out_s[k]) { li = i; break; }
        if (li < 0) return 0;
        out_li[k] = li;
    }

    // strides
    int64_t tstr0[NDB_STENSOR_MAX_LETTERS];
    int64_t tstr1[NDB_STENSOR_MAX_LETTERS];
    int64_t st_a[8]; ndb_st_strides(a, st_a);
    int64_t st_b[8]; if (two_inputs) ndb_st_strides(b, st_b);
    for (int64_t li = 0; li < LT.n_letters; li++) {
        tstr0[li] = 0; tstr1[li] = 0;
        char c = LT.order[li];
        for (int64_t ax = 0; ax < p0; ax++) if (in0[ax] == c) tstr0[li] += st_a[ax];
        if (two_inputs)
            for (int64_t ax = 0; ax < p1; ax++) if (in1[ax] == c) tstr1[li] += st_b[ax];
    }
    int64_t bshape[NDB_STENSOR_MAX_LETTERS];
    int64_t total = 1;
    for (int64_t li = 0; li < LT.n_letters; li++) {
        bshape[li] = LT.dim[li];
        total *= LT.dim[li];
        if (total > NDB_STENSOR_MAX_ELEMS * 16) return 0;
    }
    int64_t out_dims[NDB_STENSOR_MAX_LETTERS];
    int64_t n_out = po;
    for (int64_t k = 0; k < po; k++) out_dims[k] = LT.dim[out_li[k]];

    // ---- fast path: 2D x 2D -> 2D matmul (zelfde patroon als f64-engine) ----
    // voorkomt het O(total) broadcast-pad met per-slot coord decompositie:
    // 200x200 c128 ging van 232ms -> onder 10ms in ronde 2 f64 (29x).
    if (two_inputs && p0 == 2 && p1 == 2 && po == 2 &&
        ndb_stensor_ndim(a) == 2 && ndb_stensor_ndim(b) == 2) {
        int64_t shared = -1;
        for (int64_t k = 0; k < 2; k++) {
            char c = in0[k];
            if (c == in1[0] || c == in1[1]) {
                if (shared >= 0) { shared = -2; break; }
                shared = k;
            }
        }
        if (shared == 0 || shared == 1) {
            char c = in0[shared];
            int64_t out_has_shared = 0;
            for (int64_t k = 0; k < po; k++) if (out_s[k] == c) out_has_shared = 1;
            if (!out_has_shared) {
                int64_t ax_a_out = 1 - shared;
                int64_t ax_b_k = (in1[0] == c) ? 0 : 1;
                int64_t ax_b_out = 1 - ax_b_k;
                if (out_s[0] == in0[ax_a_out] && out_s[1] == in1[ax_b_out]) {
                    int64_t M = ma[1 + ax_a_out],
                            K = LT.dim[ndb_st_letter_index(&LT, c)],
                            N = ndb_st_meta(b)[1 + ax_b_out];
                    int64_t dims[2] = {M, N};
                    int64_t vbits = 0;
                    if (ndb_stensor_variance(a, ax_a_out)) vbits |= 1;
                    if (ndb_stensor_variance(b, ax_b_out)) vbits |= 2;
                    int64_t out = ndb_stensor_alloc(2, dims, vbits, 0, NULL);
                    if (!out) return 0;
                    ndb_stensor_set_dtype(out, 1);
                    const double* va = ndb_st_values(a);
                    const double* vb = ndb_st_values(b);
                    double* vo = ndb_st_values(out);
                    int64_t so_a = st_a[ax_a_out], sk_a = st_a[shared];
                    int64_t sk_b = st_b[ax_b_k], so_b = st_b[ax_b_out];
                    for (int64_t i2 = 0; i2 < M; i2++) {
                        for (int64_t j = 0; j < N; j++) {
                            double ar = 0.0, ai = 0.0;
                            for (int64_t k = 0; k < K; k++) {
                                const double* pa = va + 2 * (i2 * so_a + k * sk_a);
                                const double* pb = vb + 2 * (k * sk_b + j * so_b);
                                double rr, ri;
                                ndb_cmul(pa[0], pa[1], pb[0], pb[1], &rr, &ri);
                                ar += rr; ai += ri;
                            }
                            vo[2 * (i2 * N + j)] = ar;
                            vo[2 * (i2 * N + j) + 1] = ai;
                        }
                    }
                    return out;
                }
            }
        }
    }

    // acc buffer (complex: 2 doubles per broadcast-slot)
    double* accr = (double*)malloc((size_t)total * sizeof(double));
    double* acci = (double*)malloc((size_t)total * sizeof(double));
    if (!accr || !acci) { free(accr); free(acci); return 0; }
    const double* va = ndb_st_values(a);
    const double* vb = two_inputs ? ndb_st_values(b) : NULL;
    for (int64_t f = 0; f < total; f++) {
        int64_t coord[NDB_STENSOR_MAX_LETTERS];
        int64_t r = f;
        for (int64_t li = LT.n_letters - 1; li >= 0; li--) {
            coord[li] = r % bshape[li]; r /= bshape[li];
        }
        int64_t src0 = 0, src1 = 0;
        for (int64_t li = 0; li < LT.n_letters; li++) {
            src0 += coord[li] * tstr0[li];
            src1 += coord[li] * tstr1[li];
        }
        double pr = va[2 * src0], pi = va[2 * src0 + 1];
        if (two_inputs) {
            double qr = vb[2 * src1], qi = vb[2 * src1 + 1];
            double rr, ri;
            ndb_cmul(pr, pi, qr, qi, &rr, &ri);
            pr = rr; pi = ri;
        }
        accr[f] = pr; acci[f] = pi;
    }
    int64_t n_out_elems = 1;
    for (int64_t k = 0; k < n_out; k++) n_out_elems *= out_dims[k];
    int64_t out = 0;
    if (n_out == 0) {
        double sr = 0.0, si = 0.0;
        for (int64_t f = 0; f < total; f++) { sr += accr[f]; si += acci[f]; }
        free(accr); free(acci);
        int64_t dims1[1] = {1};
        out = ndb_stensor_alloc(1, dims1, 0, 0, NULL);
        if (!out) return 0;
        ndb_stensor_set_dtype(out, 1);
        ndb_st_values(out)[0] = sr;
        ndb_st_values(out)[1] = si;
        return out;
    }
    double* rr_ = (double*)calloc((size_t)n_out_elems, sizeof(double));
    double* ri_ = (double*)calloc((size_t)n_out_elems, sizeof(double));
    if (!rr_ || !ri_) { free(accr); free(acci); free(rr_); free(ri_); return 0; }
    int64_t keep_pos[NDB_STENSOR_MAX_LETTERS];
    for (int64_t k = 0; k < n_out; k++) {
        int64_t pos = -1;
        for (int64_t li = 0; li < LT.n_letters; li++)
            if (li == out_li[k]) { pos = li; break; }
        keep_pos[k] = pos;
    }
    int64_t out_st[NDB_STENSOR_MAX_LETTERS];
    {
        int64_t accst = 1;
        for (int64_t k = n_out - 1; k >= 0; k--) { out_st[k] = accst; accst *= out_dims[k]; }
    }
    for (int64_t f = 0; f < total; f++) {
        int64_t coord[NDB_STENSOR_MAX_LETTERS];
        int64_t r = f;
        for (int64_t li = LT.n_letters - 1; li >= 0; li--) {
            coord[li] = r % bshape[li]; r /= bshape[li];
        }
        int64_t of = 0;
        for (int64_t k = 0; k < n_out; k++) of += coord[keep_pos[k]] * out_st[k];
        rr_[of] += accr[f];
        ri_[of] += acci[f];
    }
    free(accr); free(acci);
    out = ndb_stensor_alloc(n_out, out_dims, 0, 0, NULL);
    if (!out) { free(rr_); free(ri_); return 0; }
    ndb_stensor_set_dtype(out, 1);
    double* vo = ndb_st_values(out);
    for (int64_t i = 0; i < n_out_elems; i++) { vo[2 * i] = rr_[i]; vo[2 * i + 1] = ri_[i]; }
    free(rr_); free(ri_);
    return out;
}


// strides van een tensor (row-major)
static void ndb_st_strides(int64_t t, int64_t* out) {
    int64_t* m = ndb_st_meta(t);
    int64_t ndim = ndb_st_hdr_ndim(t);
    int64_t acc = 1;
    for (int64_t a = ndim - 1; a >= 0; a--) {
        out[a] = acc;
        acc *= m[1 + a];
    }
}

// Algemene 2-input einsum. b == 0 voor 1 input.
// Retourneert nieuwe tensor (handle) of 0 bij fout.
int64_t ndb_stensor_einsum(const char* spec, int64_t spec_len,
                           int64_t a, int64_t b, int64_t strict_variance) {
    if (!spec || spec_len <= 0 || !a) return 0;
    int64_t two_inputs = (b != 0);

    // ---- spec splitten ----
    char in0[NDB_STENSOR_MAX_DIMS + 1];
    char in1[NDB_STENSOR_MAX_DIMS + 1];
    char out_s[NDB_STENSOR_MAX_LETTERS + 1];
    int64_t p0 = 0, p1 = 0, po = 0;
    int64_t part = 0, has_arrow = 0;
    for (int64_t i = 0; i < spec_len; i++) {
        char c = spec[i];
        if (c == '-') { continue; }
        if (c == '>') { has_arrow = 1; part = 2; continue; }
        if (c == ',') { part = 1; continue; }
        if (c == ' ') continue;
        if (part == 0) { if (p0 < NDB_STENSOR_MAX_DIMS) in0[p0++] = c; }
        else if (part == 1) { if (p1 < NDB_STENSOR_MAX_DIMS) in1[p1++] = c; }
        else { if (po < NDB_STENSOR_MAX_LETTERS) out_s[po++] = c; }
    }
    in0[p0] = 0; in1[p1] = 0; out_s[po] = 0;
    if ((int64_t)strlen(in0) != ndb_stensor_ndim(a)) return 0;
    if (two_inputs && (int64_t)strlen(in1) != ndb_stensor_ndim(b)) return 0;

    // ---- letters registreren + dims checken ----
    ndb_st_letters LT; memset(&LT, 0, sizeof LT);
    int64_t* ma = ndb_st_meta(a);
    for (int64_t ax = 0; ax < p0; ax++) {
        int64_t li = ndb_st_letter_index(&LT, in0[ax]);
        if (li < 0) return 0;
        int64_t d = ma[1 + ax];
        if (LT.dim[li] == 0) LT.dim[li] = d;
        else if (LT.dim[li] != d) return 0;
    }
    if (two_inputs) {
        int64_t* mb = ndb_st_meta(b);
        for (int64_t ax = 0; ax < p1; ax++) {
            int64_t li = ndb_st_letter_index(&LT, in1[ax]);
            if (li < 0) return 0;
            int64_t d = mb[1 + ax];
            if (LT.dim[li] == 0) LT.dim[li] = d;
            else if (LT.dim[li] != d) return 0;
        }
    }
    // output letters
    int64_t out_li[NDB_STENSOR_MAX_LETTERS];
    for (int64_t k = 0; k < po; k++) {
        int64_t li = -1;
        for (int64_t i = 0; i < LT.n_letters; i++)
            if (LT.order[i] == out_s[k]) { li = i; break; }
        if (li < 0) return 0;  // onbekende output letter
        out_li[k] = li;
    }
    // strict variance: gesommeerde letters die op >=2 input-posities voorkomen
    // moeten minstens 1x upper en 1x lower zijn
    if (strict_variance) {
        for (int64_t li = 0; li < LT.n_letters; li++) {
            char c = LT.order[li];
            int64_t occurrences = 0, uppers = 0, lowers = 0;
            for (int64_t ax = 0; ax < p0; ax++) if (in0[ax] == c) {
                occurrences++;
                if (ndb_stensor_variance(a, ax)) uppers++; else lowers++;
            }
            if (two_inputs) {
                for (int64_t ax = 0; ax < p1; ax++) if (in1[ax] == c) {
                    occurrences++;
                    if (ndb_stensor_variance(b, ax)) uppers++; else lowers++;
                }
            }
            int64_t is_out = 0;
            for (int64_t k = 0; k < po; k++) if (out_li[k] == li) is_out = 1;
            if (!is_out && occurrences >= 2 && !(uppers >= 1 && lowers >= 1))
                return 0;  // Einstein-conventie geschonden
        }
    }

    // ---- fast path: 2D x 2D -> 2D (matmul-familie) ----
    if (two_inputs && p0 == 2 && p1 == 2 && po == 2 &&
        ndb_stensor_ndim(a) == 2 && ndb_stensor_ndim(b) == 2) {
        // vindt de gedeelde (gesommeerde) letter
        int64_t shared = -1;
        for (int64_t k = 0; k < 2; k++) {
            char c = in0[k];
            if (c == in1[0] || c == in1[1]) {
                if (shared >= 0) { shared = -2; break; }  // meerdere: geen fast path
                shared = k;
            }
        }
        if (shared == 0 || shared == 1) {
            char c = in0[shared];
            int64_t out_has_shared = 0;
            for (int64_t k = 0; k < po; k++) if (out_s[k] == c) out_has_shared = 1;
            if (!out_has_shared) {
                int64_t st_a[8], st_b[8];
                ndb_st_strides(a, st_a);
                ndb_st_strides(b, st_b);
                int64_t ax_a_out = 1 - shared;                       // as van output-letter 0 in a
                int64_t ax_b_k = (in1[0] == c) ? 0 : 1;              // as van k in b
                int64_t ax_b_out = 1 - ax_b_k;                       // as van output-letter 1 in b
                if (out_s[0] != in0[ax_a_out] || out_s[1] != in1[ax_b_out]) {
                    // letter-volgorde in output matcht niet — val terug op generiek pad
                } else {
                    int64_t M = ma[1 + ax_a_out], K = LT.dim[ndb_st_letter_index(&LT, c)],
                            N = ndb_st_meta(b)[1 + ax_b_out];
                    int64_t dims[2] = {M, N};
                    // variance overnemen: out0 van a, out1 van b
                    int64_t vbits = 0;
                    if (ndb_stensor_variance(a, ax_a_out)) vbits |= 1;
                    if (ndb_stensor_variance(b, ax_b_out)) vbits |= 2;
                    int64_t out = ndb_stensor_alloc(2, dims, vbits, 0, NULL);
                    if (!out) return 0;
                    const double* va = ndb_st_values(a);
                    const double* vb = ndb_st_values(b);
                    double* vo = ndb_st_values(out);
                    int64_t so_a = st_a[ax_a_out], sk_a = st_a[shared];
                    int64_t sk_b = st_b[ax_b_k], so_b = st_b[ax_b_out];
                    for (int64_t i2 = 0; i2 < M; i2++) {
                        for (int64_t j = 0; j < N; j++) {
                            double acc = 0.0;
                            for (int64_t k = 0; k < K; k++) {
                                acc += va[i2 * so_a + k * sk_a] * vb[k * sk_b + j * so_b];
                            }
                            vo[i2 * N + j] = acc;
                        }
                    }
                    return out;
                }
            }
        }
    }

    // ---- generiek pad ----
    // per letter: broadcast-strides per input (som over assen met die letter)
    int64_t tstr0[NDB_STENSOR_MAX_LETTERS];
    int64_t tstr1[NDB_STENSOR_MAX_LETTERS];
    int64_t st_a[8]; ndb_st_strides(a, st_a);
    int64_t st_b[8]; if (two_inputs) ndb_st_strides(b, st_b);
    for (int64_t li = 0; li < LT.n_letters; li++) {
        tstr0[li] = 0; tstr1[li] = 0;
        char c = LT.order[li];
        for (int64_t ax = 0; ax < p0; ax++) if (in0[ax] == c) tstr0[li] += st_a[ax];
        if (two_inputs)
            for (int64_t ax = 0; ax < p1; ax++) if (in1[ax] == c) tstr1[li] += st_b[ax];
    }
    int64_t bshape[NDB_STENSOR_MAX_LETTERS];
    int64_t total = 1;
    for (int64_t li = 0; li < LT.n_letters; li++) {
        bshape[li] = LT.dim[li];
        total *= LT.dim[li];
        if (total > NDB_STENSOR_MAX_ELEMS * 16) return 0;
    }
    // output-vorm + variance
    int64_t out_dims[NDB_STENSOR_MAX_LETTERS];
    int64_t out_vbits = 0;
    int64_t n_out = po;
    for (int64_t k = 0; k < po; k++) {
        out_dims[k] = LT.dim[out_li[k]];
        // variance van eerste input waar letter voorkomt
        int64_t v = 1;
        char c = LT.order[out_li[k]];
        for (int64_t ax = 0; ax < p0; ax++) if (in0[ax] == c) { v = ndb_stensor_variance(a, ax); break; }
        if (two_inputs && v == 1) {
            int64_t found = 0;
            for (int64_t ax = 0; ax < p0; ax++) if (in0[ax] == c) { found = 1; break; }
            if (!found)
                for (int64_t ax = 0; ax < p1; ax++) if (in1[ax] == c) { v = ndb_stensor_variance(b, ax); break; }
        }
        if (v) out_vbits |= ((int64_t)1 << k);
    }
    // acc buffer
    double* acc = (double*)malloc((size_t)total * sizeof(double));
    if (!acc) return 0;
    for (int64_t f = 0; f < total; f++) {
        // coords
        int64_t coord[NDB_STENSOR_MAX_LETTERS];
        int64_t r = f;
        for (int64_t li = LT.n_letters - 1; li >= 0; li--) {
            coord[li] = r % bshape[li];
            r /= bshape[li];
        }
        int64_t src0 = 0, src1 = 0;
        for (int64_t li = 0; li < LT.n_letters; li++) {
            src0 += coord[li] * tstr0[li];
            src1 += coord[li] * tstr1[li];
        }
        double prod = ndb_st_values(a)[src0];
        if (two_inputs) prod *= ndb_st_values(b)[src1];
        acc[f] = prod;
    }
    // reduce: sommeer over letters niet in output
    int64_t n_out_elems = 1;
    for (int64_t k = 0; k < n_out; k++) n_out_elems *= out_dims[k];
    int64_t out = 0;
    if (n_out == 0) {
        // scalair: sommeer alles
        double s = 0.0;
        for (int64_t f = 0; f < total; f++) s += acc[f];
        free(acc);
        int64_t dims1[1] = {1};
        out = ndb_stensor_alloc(1, dims1, 0, 0, NULL);
        if (!out) return 0;
        ndb_st_values(out)[0] = s;
        return out;
    }
    double* result = (double*)calloc((size_t)n_out_elems, sizeof(double));
    if (!result) { free(acc); return 0; }
    // output strides binnen bshape: positie van letter in bshape-volgorde
    int64_t keep_pos[NDB_STENSOR_MAX_LETTERS];
    for (int64_t k = 0; k < n_out; k++) {
        int64_t pos = -1;
        for (int64_t li = 0; li < LT.n_letters; li++)
            if (li == out_li[k]) { pos = li; break; }
        keep_pos[k] = pos;
    }
    int64_t out_st[NDB_STENSOR_MAX_LETTERS];
    {
        int64_t accst = 1;
        for (int64_t k = n_out - 1; k >= 0; k--) {
            out_st[k] = accst;
            accst *= out_dims[k];
        }
    }
    for (int64_t f = 0; f < total; f++) {
        int64_t coord[NDB_STENSOR_MAX_LETTERS];
        int64_t r = f;
        for (int64_t li = LT.n_letters - 1; li >= 0; li--) {
            coord[li] = r % bshape[li];
            r /= bshape[li];
        }
        int64_t of = 0;
        for (int64_t k = 0; k < n_out; k++) of += coord[keep_pos[k]] * out_st[k];
        result[of] += acc[f];
    }
    free(acc);
    out = ndb_stensor_alloc(n_out, out_dims, out_vbits, 0, NULL);
    if (!out) { free(result); return 0; }
    memcpy(ndb_st_values(out), result, (size_t)n_out_elems * sizeof(double));
    free(result);
    return out;
}

// ========================================
// RAISE / LOWER via metrische tensor
// ========================================

// A^i = g^{ij} A_j  (axis wordt upper)
int64_t ndb_stensor_raise(int64_t A, int64_t axis, int64_t g_inv) {
    if (!A || !g_inv) return 0;
    int64_t nd = ndb_stensor_ndim(A);
    if (axis < 0 || axis >= nd) return 0;
    if (ndb_stensor_variance(A, axis)) return A;  // al upper
    char spec[64];
    char letters[NDB_STENSOR_MAX_DIMS + 2];
    const char* alpha = "abcdefghijklmnop";
    for (int64_t k = 0; k < nd; k++) letters[k] = alpha[k];
    char O = 'O', j = 'q';
    // g^{O j}, A[..., j op axis, ...] -> out met O op axis
    char gin[3] = {O, j, 0};
    char ain[NDB_STENSOR_MAX_DIMS + 1];
    char outl[NDB_STENSOR_MAX_DIMS + 1];
    for (int64_t k = 0; k < nd; k++) {
        ain[k] = (k == axis) ? j : letters[k];
        outl[k] = (k == axis) ? O : letters[k];
    }
    ain[nd] = 0; outl[nd] = 0;
    snprintf(spec, sizeof spec, "%s,%s->%s", gin, ain, outl);
    int64_t r = ndb_stensor_einsum(spec, (int64_t)strlen(spec), g_inv, A, 0);
    if (!r) return 0;
    ndb_stensor_set_variance(r, axis, 1);
    return r;
}

// A_i = g_{ij} A^j  (axis wordt lower)
int64_t ndb_stensor_lower(int64_t A, int64_t axis, int64_t g) {
    if (!A || !g) return 0;
    int64_t nd = ndb_stensor_ndim(A);
    if (axis < 0 || axis >= nd) return 0;
    if (!ndb_stensor_variance(A, axis)) return A;  // al lower
    char spec[64];
    const char* alpha = "abcdefghijklmnop";
    char O = 'O', j = 'q';
    char gin[3] = {O, j, 0};
    char ain[NDB_STENSOR_MAX_DIMS + 1];
    char outl[NDB_STENSOR_MAX_DIMS + 1];
    for (int64_t k = 0; k < nd; k++) {
        ain[k] = (k == axis) ? j : alpha[k];
        outl[k] = (k == axis) ? O : alpha[k];
    }
    ain[nd] = 0; outl[nd] = 0;
    snprintf(spec, sizeof spec, "%s,%s->%s", gin, ain, outl);
    int64_t r = ndb_stensor_einsum(spec, (int64_t)strlen(spec), g, A, 0);
    if (!r) return 0;
    ndb_stensor_set_variance(r, axis, 0);
    return r;
}

// ========================================
// SYMMETRIE
// ========================================

static void ndb_st_swap_axes_coords(int64_t ndim, int64_t ax0, int64_t ax1,
                                    const int64_t* in, int64_t* out) {
    memcpy(out, in, sizeof(int64_t) * (size_t)ndim);
    int64_t tmp = out[ax0]; out[ax0] = out[ax1]; out[ax1] = tmp;
}

// (A + A^T(axes))/2 of (A - A^T)/2 ; kind 0=sym 1=antisym
int64_t ndb_stensor_symmetrize(int64_t A, int64_t ax0, int64_t ax1, int64_t kind) {
    if (!A) return 0;
    int64_t nd = ndb_stensor_ndim(A);
    if (ax0 < 0 || ax1 < 0 || ax0 >= nd || ax1 >= nd || ax0 == ax1) return 0;
    int64_t* m = ndb_st_meta(A);
    if (m[1 + ax0] != m[1 + ax1]) return 0;  // gelijke dimensies vereist
    int64_t st[8]; ndb_st_strides(A, st);
    int64_t n = ndb_stensor_numel(A);
    int64_t nsym_old = m[2 + nd];
    int64_t nsym = nsym_old + 1;
    int64_t sym_triples[3 * NDB_STENSOR_MAX_DIMS];
    memcpy(sym_triples, m + 3 + nd, sizeof(int64_t) * 3 * (size_t)nsym_old);
    sym_triples[3 * nsym_old + 0] = ax0;
    sym_triples[3 * nsym_old + 1] = ax1;
    sym_triples[3 * nsym_old + 2] = kind;
    int64_t out = ndb_stensor_alloc(nd, m + 1, m[1 + nd], nsym, sym_triples);
    if (!out) return 0;
    double* va = ndb_st_values(A);
    double* vo = ndb_st_values(out);
    double half = 0.5;
    for (int64_t f = 0; f < n; f++) {
        // flat -> coords
        int64_t coord[8], coordT[8];
        int64_t r = f;
        for (int64_t a2 = nd - 1; a2 >= 0; a2--) { coord[a2] = r % m[1 + a2]; r /= m[1 + a2]; }
        ndb_st_swap_axes_coords(nd, ax0, ax1, coord, coordT);
        int64_t fT = 0;
        for (int64_t a2 = 0; a2 < nd; a2++) fT += coordT[a2] * st[a2];
        if (kind == 0) vo[f] = (va[f] + va[fT]) * half;
        else           vo[f] = (va[f] - va[fT]) * half;
    }
    return out;
}

int64_t ndb_stensor_is_symmetric(int64_t A, int64_t ax0, int64_t ax1, int64_t tol_bits) {
    if (!A) return 0;
    int64_t nd = ndb_stensor_ndim(A);
    if (ax0 < 0 || ax1 < 0 || ax0 >= nd || ax1 >= nd) return 0;
    int64_t* m = ndb_st_meta(A);
    int64_t st[8]; ndb_st_strides(A, st);
    int64_t n = ndb_stensor_numel(A);
    double tol = ndb_double_from_bits(tol_bits);
    if (!(tol > 0.0)) tol = 1e-12;
    double* va = ndb_st_values(A);
    for (int64_t f = 0; f < n; f++) {
        int64_t coord[8], coordT[8];
        int64_t r = f;
        for (int64_t a2 = nd - 1; a2 >= 0; a2--) { coord[a2] = r % m[1 + a2]; r /= m[1 + a2]; }
        ndb_st_swap_axes_coords(nd, ax0, ax1, coord, coordT);
        int64_t fT = 0;
        for (int64_t a2 = 0; a2 < nd; a2++) fT += coordT[a2] * st[a2];
        if (fabs(va[f] - va[fT]) > tol) return 0;
    }
    return 1;
}

// Pack: alleen boven-driehoek (incl. diagonaal) -> 1-D tensor.
// Voor symmetrisch n x n: n(n+1)/2 waarden i.p.v. n^2.
int64_t ndb_stensor_pack_sym(int64_t A, int64_t ax0, int64_t ax1) {
    if (!A) return 0;
    if (!ndb_stensor_is_symmetric(A, ax0, ax1, 0)) return 0;
    int64_t nd = ndb_stensor_ndim(A);
    int64_t* m = ndb_st_meta(A);
    int64_t d = m[1 + ax0];
    int64_t count = d * (d + 1) / 2;
    int64_t dims[1] = {count};
    int64_t out = ndb_stensor_alloc(1, dims, 1, 0, NULL);
    if (!out) return 0;
    int64_t st[8]; ndb_st_strides(A, st);
    double* va = ndb_st_values(A);
    double* vo = ndb_st_values(out);
    int64_t k = 0;
    for (int64_t i = 0; i < d; i++) {
        for (int64_t j = i; j < d; j++) {
            int64_t coord[8] = {0,0,0,0,0,0,0,0};
            coord[ax0] = i; coord[ax1] = j;
            int64_t f = 0;
            for (int64_t a2 = 0; a2 < nd; a2++) f += coord[a2] * st[a2];
            vo[k++] = va[f];
        }
    }
    return out;
}

// Unpack: 1-D packed -> volledige symmetrische tensor met gegeven shape.
// ndim/dims beschrijven de ORIGINELE vorm; ax0/ax1 de symmetrie-assen.
int64_t ndb_stensor_unpack_sym(int64_t packed, int64_t ndim, const int64_t* dims,
                               int64_t ax0, int64_t ax1) {
    if (!packed || !dims || ndim <= 0 || ndim > NDB_STENSOR_MAX_DIMS) return 0;
    if (ax0 < 0 || ax1 < 0 || ax0 >= ndim || ax1 >= ndim) return 0;
    int64_t d = dims[ax0];
    if (dims[ax1] != d) return 0;
    int64_t count = d * (d + 1) / 2;
    if (ndb_stensor_numel(packed) != count) return 0;
    int64_t sym_triples[3] = {ax0, ax1, 0};
    int64_t out = ndb_stensor_alloc(ndim, dims, (int64_t)((1 << ndim) - 1), 1, sym_triples);
    if (!out) return 0;
    int64_t st[8]; ndb_st_strides(out, st);
    double* vp = ndb_st_values(packed);
    double* vo = ndb_st_values(out);
    int64_t k = 0;
    for (int64_t i = 0; i < d; i++) {
        for (int64_t j = i; j < d; j++) {
            int64_t coord[8] = {0,0,0,0,0,0,0,0};
            coord[ax0] = i; coord[ax1] = j;
            int64_t f = 0, fT = 0;
            for (int64_t a2 = 0; a2 < ndim; a2++) f += coord[a2] * st[a2];
            coord[ax0] = j; coord[ax1] = i;
            for (int64_t a2 = 0; a2 < ndim; a2++) fT += coord[a2] * st[a2];
            vo[f] = vp[k];
            vo[fT] = vp[k];
            k++;
        }
    }
    return out;
}

// Metrische tensoren (gemak): euclidisch en minkowski (signature +---)
int64_t ndb_stensor_metric_euclid(int64_t n) {
    if (n <= 0 || n > NDB_STENSOR_MAX_DIMS) return 0;
    int64_t dims[2] = {n, n};
    int64_t t = ndb_stensor_alloc(2, dims, 0, 0, NULL);  // g_{ij}: lower lower
    if (!t) return 0;
    double* v = ndb_st_values(t);
    for (int64_t i = 0; i < n; i++)
        for (int64_t j = 0; j < n; j++)
            v[i * n + j] = (i == j) ? 1.0 : 0.0;
    return t;
}

int64_t ndb_stensor_metric_minkowski(int64_t n) {
    if (n <= 0 || n > NDB_STENSOR_MAX_DIMS) return 0;
    int64_t dims[2] = {n, n};
    int64_t t = ndb_stensor_alloc(2, dims, 0, 0, NULL);
    if (!t) return 0;
    double* v = ndb_st_values(t);
    for (int64_t i = 0; i < n; i++)
        for (int64_t j = 0; j < n; j++) {
            if (i == j) v[i * n + j] = (i == 0) ? 1.0 : -1.0;
            else v[i * n + j] = 0.0;
        }
    return t;
}
