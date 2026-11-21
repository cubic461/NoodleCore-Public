// noodledb_fts.nc - intern: Full-Text Search (inverted index + BM25 + fuzzy + hybrid vector)
// Native FTS zonder externe search engine. RAG-ready: keyword + vector in een query.
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Patronen volgen intern (query builder): cross-module toegang via int64 handles
// + raw byte offsets (NC codegen kan struct fields niet cross-module resolven).
//
// Tokenizer normaliseert naar een buffer: lowercase + light stemmer met herschrijving
// ("ies"->"y"), zodat document- en query-termen gegarandeerd dezelfde vorm krijgen.

// ========================================
// RUNTIME EXTERNS (ndb_fast_stubs.c / andere NC modules)
// ========================================

extern fn noodle_alloc(size: int64) -> *int8
extern fn noodle_free(ptr: int64)
extern fn nc_strlen(s: *int8) -> int64
extern fn ndb_ptr_add_bytes(base: int64, offset: int64) -> int64
extern fn ndb_byte_get(s: int64, idx: int64) -> int64
extern fn ndb_byte_set(s: int64, idx: int64, val: int64) -> void

// IEEE754 double helpers (bits-in / bits-out) — intern / intern
extern fn ndb_fadd(a: int64, b: int64) -> int64
extern fn ndb_fsub(a: int64, b: int64) -> int64
extern fn ndb_fmul(a: int64, b: int64) -> int64
extern fn ndb_fdiv(a: int64, b: int64) -> int64
extern fn ndb_i64_to_f64(v: int64) -> int64
extern fn ndb_i64_to_f64_cmp(a: int64, b: int64) -> int64
extern fn ndb_ln(x_bits: int64) -> int64   // intern

// VECTOR (intern/intern) — cosine retourneert double bits
extern fn ndb_vec_cosine_sim(a_ptr: int64, b_ptr: int64) -> int64

// Cross-module: tabel zoeken in SqlDatabase (noodledb_sql.nc)
extern fn ndb_find_table(db: *int64, name: *int8, name_len: int64) -> *int64

// ========================================
// CONSTANTEN
// ========================================

let FTS_MAX_TERM:      int64 = 24    // max token lengte na stemming
let FTS_MAX_QUERY_TERMS: int64 = 16  // max termen per query
let FTS_BUCKETS0:      int64 = 65536 // intern Fix G: start-buckets (was FTS_BUCKETS=1024 vast)
let FTS_INIT_DOCCAP:   int64 = 1024  // initiele rowid-capaciteit
let FTS_MAX_FUZZY_DIST: int64 = 2    // max edit distance voor fuzzy match
let FTS_SLOT:          int64 = 25    // FTS_MAX_TERM + 1 byte per token slot

// BM25: k1 = 6/5, b = 3/4
let FTS_K1_NUM: int64 = 6
let FTS_K1_DEN: int64 = 5
let FTS_B_NUM:  int64 = 3
let FTS_B_DEN:  int64 = 4

// SqlTable raw byte offsets (struct in noodledb_sql.nc — cross-module: raw access)
let FTS_OFF_TABLE_FIRST_ROW: int64 = 40   // *SqlRow first_row

// SqlRow raw byte offsets
let FTS_OFF_ROW_ROWID: int64 = 0
let FTS_OFF_ROW_DATA:  int64 = 8   // *int64 data (kolomwaarden)
let FTS_OFF_ROW_NEXT:  int64 = 24
let FTS_OFF_ROW_XMAX:  int64 = 40  // MVCC: 0 = levend

// ========================================
// DATA STRUCTURES
// ========================================

// Posting: (rowid, term frequency) — gelinkte lijst per term
type FtsPost = struct {
    rowid: int64,
    tf: int64,
    next: *FtsPost,
}

// Term node: hash bucket chain
type FtsTerm = struct {
    term: *int8,        // lowercase, null-terminated, in eigen buffer
    term_len: int64,
    df: int64,          // document frequency
    total_tf: int64,    // som van tf over docs
    head: *FtsPost,     // posting list
    next: *FtsTerm,     // chain
}

type FtsIndex = struct {
    buckets: *FtsTerm,      // array van FTS_BUCKETS bucket heads
    num_terms: int64,       // unieke termen in vocabulaire
    num_docs: int64,        // geindexeerde documenten
    total_tf: int64,        // totaal tokens (voor avgdl)
    doc_lens: *int64,       // doc_lens[rowid-1] = token count
    doc_cap: int64,         // capaciteit van doc_lens
    max_rowid: int64,       // hoogste geindexeerde rowid
    // intern ronde 6: scratch pools (append-only velden — layout-compatibel)
    scr_toks: int64,        // insert-doc token buffer (4096*FTS_SLOT), 1x gecalloceerd
    scr_tlens: *int64,      // insert-doc token lens (4096*8)
    scr_ptrs: *int64,       // insert-doc term ptr array (4096*8)
    q_qbuf: int64,          // query tokenize buffer (FTS_MAX_QUERY_TERMS*FTS_SLOT)
    q_qlens: *int64,        // query token lens (FTS_MAX_QUERY_TERMS*8)
    sc_scores: *int64,      // search: score accumulatie per rowid (doc_cap*8)
    sc_stamps: *int64,      // search: generatie-stamp per rowid (doc_cap*8)
    sc_cand: *int64,        // search: kandidaat-rowids deze query (doc_cap*8)
    hy_perrow: *int64,      // hybrid: per-row BM25 score (doc_cap*8)
    hy_scores: *int64,      // hybrid: gecombineerde score (doc_cap*8)
    hy_bmrow: *int64,       // hybrid: fts_search output rowids (doc_cap*8)
    hy_bmsco: *int64,       // hybrid: fts_search output scores (doc_cap*8)
    query_gen: int64,       // generatie-teller voor stamps (start 0, eerste query=1)
    scr_cap: int64,         // huidige capaciteit van de doc_cap-sized scratch arrays
    // intern: top-k heap-scratch (cap = scr_cap; int-indexen in sc_cand)
    hs_buf: *int64,         // binary max-heap buffer (cand-indexen), scr_cap entries
    // intern: adaptief aantal hash-buckets (start 65536, groei x4 bij
    // loadfactor > 2). Vóór Fix G was dit FTS_BUCKETS=1024 vast: 166k termen
    // op 1024 buckets = chains ~162 -> fts_build superlineair (gemeten:
    // per-doc 55,8us bij 35k termen -> 361,6us bij 142k termen).
    nbuckets: int64,
}

// ========================================
// HELPERS
// ========================================

fn fts_ratio(num: int64, den: int64) -> int64 {
    return ndb_fdiv(ndb_i64_to_f64(num), ndb_i64_to_f64(den))
}

// djb2 hash over lowercase, null-terminated buffer van len bytes
fn fts_hash_str(s: int64, len: int64) -> int64 {
    let h: int64 = 5381
    let i: int64 = 0
    while i < len {
        h = h * 33 + ndb_byte_get(s, i)
        i = i + 1
    }
    if h < 0 { h = 0 - h }
    return h
}

// intern Fix G: rehash — verdubbel buckets x4, herverdeel alle termen.
// Ouded buckets-array vrijgeven vóór toewijzing (intern-les).
fn fts_rehash(ix: *FtsIndex) -> void {
    let old_b: *FtsTerm = ix.buckets
    let old_n: int64 = ix.nbuckets
    let new_n: int64 = old_n * 4
    let nb: *FtsTerm = noodle_alloc(new_n * 8) as *FtsTerm
    let i: int64 = 0
    while i < new_n {
        let zp: *int64 = ndb_ptr_add_bytes(nb as int64, i * 8) as *int64
        zp[0] = 0
        i = i + 1
    }
    let b: int64 = 0
    while b < old_n {
        let cur: int64 = ndb_ptr_add_bytes(old_b as int64, b * 8) as *int64
        let head: int64 = (cur as *int64)[0]
        let t: int64 = head
        while t != 0 {
            let term: *FtsTerm = t as *FtsTerm
            let nxt: int64 = term.next as int64
            let slot: int64 = fts_hash_str(term.term as int64, term.term_len) % new_n
            let bp: *int64 = ndb_ptr_add_bytes(nb as int64, slot * 8) as *int64
            term.next = bp[0] as *FtsTerm
            bp[0] = t
            t = nxt
        }
        b = b + 1
    }
    noodle_free(old_b as int64)
    ix.buckets = nb
    ix.nbuckets = new_n
}

// exacte vergelijking buffer vs term (beide al lowercase)
fn fts_str_eq(s: int64, len: int64, term: *int8, term_len: int64) -> int64 {
    if len != term_len { return 0 }
    let i: int64 = 0
    while i < len {
        if ndb_byte_get(s, i) != ndb_byte_get(term as int64, i) { return 0 }
        i = i + 1
    }
    return 1
}

// is alfanumeriek token-karakter (ASCII corpus first; unicode >127 = separator)
fn fts_is_tokchar(c: int64) -> int64 {
    if c >= 97 && c <= 122 { return 1 }
    if c >= 65 && c <= 90 { return 1 }
    if c >= 48 && c <= 57 { return 1 }
    return 0
}

// lowercase byte
fn fts_lower(c: int64) -> int64 {
    if c >= 65 && c <= 90 { return c + 32 }
    return c
}

// slot-adres in token buffer
fn fts_slot(tok_buf: int64, i: int64) -> int64 {
    return tok_buf + i * FTS_SLOT
}

// ========================================
// TOKENIZER + STEMMER (normaliserend, met buffer)
// ========================================

// Light suffix stemmer op buffer [buf, buf+len). Mag bytes herschrijven.
// Retourneert nieuwe lengte. Min stam-lengte 3. Regels (in volgorde):
//   ends "ies" (len>=5): herschrijf naar stam+"y"  (cherries->cherry, studies->study)
//   ends "ing" (len>=6): strip                     (running->run)
//   ends "ed"  (len>=5): strip                     (jumped->jump)
//   ends "es"  (len>=5): strip                     (foxes->fox, databases->databas)
//   ends "s" niet "ss" (len>=4): strip             (dogs->dog)
//   ends "e"   (len>=6): strip                     (database->databas, recipe->recip)
//   (trailing-e op len 5 weggelaten: "house"->"hous" is te agressief voor korte woorden;
//    database(8) en databases(9->7) matchen via databas)
fn fts_stem_buf(buf: int64, len: int64) -> int64 {
    if len >= 5 {
        // "ies" -> stam + "y"
        if ndb_byte_get(buf, len - 3) == 105 && ndb_byte_get(buf, len - 2) == 101 && ndb_byte_get(buf, len - 1) == 115 {
            if len - 2 >= 3 {
                ndb_byte_set(buf, len - 3, 121)  // 'y'
                return len - 2
            }
        }
    }
    if len >= 6 {
        // "ing"
        if ndb_byte_get(buf, len - 3) == 105 && ndb_byte_get(buf, len - 2) == 110 && ndb_byte_get(buf, len - 1) == 103 {
            if len - 3 >= 3 { return len - 3 }
        }
    }
    if len >= 5 {
        // "ed"
        if ndb_byte_get(buf, len - 2) == 101 && ndb_byte_get(buf, len - 1) == 100 {
            if len - 2 >= 3 { return len - 2 }
        }
        // "es"
        if ndb_byte_get(buf, len - 2) == 101 && ndb_byte_get(buf, len - 1) == 115 {
            if len - 2 >= 3 { return len - 2 }
        }
    }
    if len >= 4 {
        // "s" maar niet "ss"
        if ndb_byte_get(buf, len - 1) == 115 && ndb_byte_get(buf, len - 2) != 115 {
            if len - 1 >= 3 { return len - 1 }
        }
    }
    if len >= 6 {
        // trailing "e"
        if ndb_byte_get(buf, len - 1) == 101 {
            if len - 1 >= 3 { return len - 1 }
        }
    }
    return len
}

// Tokenize + normaliseer: schrijft per token een lowercase gestemde copy in
// tok_buf (slots van FTS_SLOT bytes) en lengtes in tok_lens. Retourneert aantal tokens.
pub fn fts_tokenize(text: int64, text_len: int64, tok_buf: int64, tok_lens: *int64, max_tokens: int64) -> int64 {
    let n: int64 = 0
    let i: int64 = 0
    while i < text_len && n < max_tokens {
        let c: int64 = ndb_byte_get(text, i)
        if fts_is_tokchar(c) == 1 {
            let start: int64 = i
            let endp: int64 = i
            while endp < text_len {
                let c2: int64 = ndb_byte_get(text, endp)
                if fts_is_tokchar(c2) == 0 { break }
                endp = endp + 1
            }
            let len: int64 = endp - start
            i = endp
            if len <= FTS_MAX_TERM {
                let slot: int64 = fts_slot(tok_buf, n)
                let j: int64 = 0
                while j < len {
                    ndb_byte_set(slot, j, fts_lower(ndb_byte_get(text, start + j)))
                    j = j + 1
                }
                let slen: int64 = fts_stem_buf(slot, len)
                ndb_byte_set(slot, slen, 0)
                if slen >= 1 {
                    tok_lens[n] = slen
                    n = n + 1
                }
            }
        } else {
            i = i + 1
        }
    }
    return n
}

// ========================================
// INDEX LIFECYCLE
// ========================================

pub fn fts_create() -> *FtsIndex {
    let ix: *FtsIndex = noodle_alloc(sizeof(FtsIndex)) as *FtsIndex
    ix.buckets = noodle_alloc(FTS_BUCKETS0 * 8) as *FtsTerm
    ix.nbuckets = FTS_BUCKETS0
    let zb: int64 = 0
    while zb < FTS_BUCKETS0 {
        let zbp: *int64 = ndb_ptr_add_bytes(ix.buckets as int64, zb * 8) as *int64
        zbp[0] = 0
        zb = zb + 1
    }
    ix.num_terms = 0
    ix.num_docs = 0
    ix.total_tf = 0
    ix.doc_lens = noodle_alloc(FTS_INIT_DOCCAP * 8) as *int64
    ix.doc_cap = FTS_INIT_DOCCAP
    ix.max_rowid = 0
    // intern ronde 6: scratch pools (lazy of direct — hier direct, calloc=zero)
    ix.scr_toks = 0
    ix.scr_tlens = null_ptr()
    ix.scr_ptrs = null_ptr()
    ix.q_qbuf = 0
    ix.q_qlens = null_ptr()
    ix.sc_scores = null_ptr()
    ix.sc_stamps = null_ptr()
    ix.sc_cand = null_ptr()
    ix.hy_perrow = null_ptr()
    ix.hy_scores = null_ptr()
    ix.hy_bmrow = null_ptr()
    ix.hy_bmsco = null_ptr()
    ix.query_gen = 0
    ix.scr_cap = 0
    ix.hs_buf = null_ptr()
    return ix
}

// Chain-walkers als aparte functies: parameter-init compileert als memref,
// array-deref+cast init (bp[0] as *FtsTerm) compileert term=nxt als
// store-doorheen-gefreed-pointer (Bug #12 familie).
fn fts_free_posts(head: *FtsPost) -> void {
    let p: *FtsPost = head
    while p != null_ptr() as *FtsPost {
        let pn: *FtsPost = p.next
        noodle_free(p as int64)
        p = pn
    }
}

fn fts_free_terms(head: *FtsTerm) -> void {
    let t: *FtsTerm = head
    while t != null_ptr() as *FtsTerm {
        let nxt: *FtsTerm = t.next
        fts_free_posts(t.head)
        noodle_free(t.term as int64)
        noodle_free(t as int64)
        t = nxt
    }
}

pub fn fts_free(ix: *FtsIndex) -> void {
    let b: int64 = 0
    while b < ix.nbuckets {
        let bp: *int64 = ndb_ptr_add_bytes(ix.buckets as int64, b * 8) as *int64
        fts_free_terms(bp[0] as *FtsTerm)
        b = b + 1
    }
    noodle_free(ix.buckets as int64)
    noodle_free(ix.doc_lens as int64)
    // intern ronde 6: scratch pools vrijgeven
    if ix.scr_toks != 0 { noodle_free(ix.scr_toks) }
    if ix.scr_tlens != null_ptr() as *int64 { noodle_free(ix.scr_tlens as int64) }
    if ix.scr_ptrs != null_ptr() as *int64 { noodle_free(ix.scr_ptrs as int64) }
    if ix.q_qbuf != 0 { noodle_free(ix.q_qbuf) }
    if ix.q_qlens != null_ptr() as *int64 { noodle_free(ix.q_qlens as int64) }
    if ix.sc_scores != null_ptr() as *int64 { noodle_free(ix.sc_scores as int64) }
    if ix.sc_stamps != null_ptr() as *int64 { noodle_free(ix.sc_stamps as int64) }
    if ix.sc_cand != null_ptr() as *int64 { noodle_free(ix.sc_cand as int64) }
    if ix.hy_perrow != null_ptr() as *int64 { noodle_free(ix.hy_perrow as int64) }
    if ix.hy_scores != null_ptr() as *int64 { noodle_free(ix.hy_scores as int64) }
    if ix.hy_bmrow != null_ptr() as *int64 { noodle_free(ix.hy_bmrow as int64) }
    if ix.hy_bmsco != null_ptr() as *int64 { noodle_free(ix.hy_bmsco as int64) }
    if ix.hs_buf != null_ptr() as *int64 { noodle_free(ix.hs_buf as int64) }
    noodle_free(ix as int64)
}

// groei doc_lens naar rowid
fn fts_ensure_doccap(ix: *FtsIndex, rowid: int64) -> void {
    if rowid <= ix.doc_cap { return }
    let newcap: int64 = ix.doc_cap * 2
    while newcap < rowid {
        newcap = newcap * 2
    }
    let nd: *int64 = noodle_alloc(newcap * 8) as *int64
    let i: int64 = 0
    while i < ix.doc_cap {
        nd[i] = ix.doc_lens[i]
        i = i + 1
    }
    noodle_free(ix.doc_lens as int64)
    ix.doc_lens = nd
    ix.doc_cap = newcap
}

// intern ronde 6: zorg dat de insert-doc scratch buffers bestaan (1x, hergebruik)
fn fts_ensure_docscratch(ix: *FtsIndex) -> void {
    if ix.scr_toks != 0 { return }
    ix.scr_toks = noodle_alloc(4096 * FTS_SLOT)
    ix.scr_tlens = noodle_alloc(4096 * 8) as *int64
    ix.scr_ptrs = noodle_alloc(4096 * 8) as *int64
}

// intern ronde 6: zorg dat de doc_cap-sized score/stamp/candidate arrays bestaan
// en minstens cap entries hebben. Groei verdubbelt + kopieert (calloc = zeroed).
fn fts_ensure_scratch(ix: *FtsIndex, cap: int64) -> void {
    if ix.scr_cap >= cap { return }
    let newcap: int64 = 1
    while newcap < cap {
        newcap = newcap * 2
    }
    // alle zeven arrays horen bij elkaar: zelfde cap
    let s0: *int64 = noodle_alloc(newcap * 8) as *int64
    let t0: *int64 = noodle_alloc(newcap * 8) as *int64
    let c0: *int64 = noodle_alloc(newcap * 8) as *int64
    let p0: *int64 = noodle_alloc(newcap * 8) as *int64
    let h0: *int64 = noodle_alloc(newcap * 8) as *int64
    let b0: *int64 = noodle_alloc(newcap * 8) as *int64
    let q0: *int64 = noodle_alloc(newcap * 8) as *int64
    let z0: *int64 = noodle_alloc(newcap * 8) as *int64
    if ix.scr_cap > 0 {
        let i: int64 = 0
        while i < ix.scr_cap {
            s0[i] = ix.sc_scores[i]
            t0[i] = ix.sc_stamps[i]
            c0[i] = ix.sc_cand[i]
            p0[i] = ix.hy_perrow[i]
            h0[i] = ix.hy_scores[i]
            b0[i] = ix.hy_bmrow[i]
            q0[i] = ix.hy_bmsco[i]
            i = i + 1
        }
        noodle_free(ix.sc_scores as int64)
        noodle_free(ix.sc_stamps as int64)
        noodle_free(ix.sc_cand as int64)
        noodle_free(ix.hy_perrow as int64)
        noodle_free(ix.hy_scores as int64)
        noodle_free(ix.hy_bmrow as int64)
        noodle_free(ix.hy_bmsco as int64)
    }
    ix.sc_scores = s0
    ix.sc_stamps = t0
    ix.sc_cand = c0
    ix.hy_perrow = p0
    ix.hy_scores = h0
    ix.hy_bmrow = b0
    ix.hy_bmsco = q0
    ix.hs_buf = z0
    ix.scr_cap = newcap
}

// ========================================
// VOCABULAIR ZOEKEN
// ========================================

// bucket head lezen als aparte functie (call-init is veilig zolang niet gereassignd).
// CHAIN WALKS: int64 loop-var + cast per iteratie (Bug #42/#12 patroon uit intern).
// Pointer-typed let + reassign compileert als store-doorheen-pointer → chain corruptie.
fn fts_term_next(t: *FtsTerm) -> *FtsTerm {
    return t.next
}

fn fts_bucket_head(ix: *FtsIndex, h: int64) -> *FtsTerm {
    let bp: *int64 = ndb_ptr_add_bytes(ix.buckets as int64, h * 8) as *int64
    return bp[0] as *FtsTerm
}

fn fts_find_term(ix: *FtsIndex, s: int64, len: int64) -> *FtsTerm {
    let h: int64 = fts_hash_str(s, len) % ix.nbuckets
    let cur: int64 = fts_bucket_head(ix, h) as int64
    while cur != 0 {
        let term: *FtsTerm = cur as *FtsTerm
        if fts_str_eq(s, len, term.term, term.term_len) == 1 {
            return term
        }
        cur = fts_term_next(term) as int64
    }
    return null_ptr()
}

fn fts_find_or_add_term(ix: *FtsIndex, s: int64, len: int64) -> *FtsTerm {
    let existing: *FtsTerm = fts_find_term(ix, s, len)
    if existing != null_ptr() { return existing }
    // intern Fix G: loadfactor > 2 -> x4 rehash vóór de insert (de nieuwe
    // term komt in de nieuw gedimensioneerde bucket terecht).
    if ix.num_terms + 1 > ix.nbuckets * 2 { fts_rehash(ix) }
    let h: int64 = fts_hash_str(s, len) % ix.nbuckets
    let bp: *int64 = ndb_ptr_add_bytes(ix.buckets as int64, h * 8) as *int64
    let t: *FtsTerm = noodle_alloc(sizeof(FtsTerm)) as *FtsTerm
    let buf: int64 = noodle_alloc(len + 1)
    let i: int64 = 0
    while i < len {
        ndb_byte_set(buf, i, ndb_byte_get(s, i))
        i = i + 1
    }
    ndb_byte_set(buf, len, 0)
    t.term = buf as *int8
    t.term_len = len
    t.df = 0
    t.total_tf = 0
    t.head = null_ptr()
    t.next = bp[0] as *FtsTerm
    bp[0] = t as int64
    ix.num_terms = ix.num_terms + 1
    return t
}

// ========================================
// INDEXEREN
// ========================================

// posting-lookup in aparte functie: voorkomt Bug #12 store-to-let
// (let found = null; found = p binnen loop compileert naar *(temp) = val crash)
fn fts_post_find(term: *FtsTerm, rowid: int64) -> *FtsPost {
    let p: *FtsPost = term.head
    while p != null_ptr() as *FtsPost {
        if p.rowid == rowid { return p }
        p = p.next
    }
    return null_ptr()
}

// Indexeer een document (rowid + tekst). Retourneert token count.
// intern (14aug): per-doc term dedup vóór posting-aanmaak. Vroeger deed elke
// token-occurrence een fts_post_find (lineaire posting-scan) → O(tf*df) per
// doc bij repetitieve tekst. Nu: sort tokens op term-ptr (identiek ptr =
// identiek woord), pack unieke termen, tf tellen, 1 posting per uniek term.
pub fn fts_insert_doc(ix: *FtsIndex, rowid: int64, text: *int8, text_len: int64) -> int64 {
    if rowid <= 0 { return 0 }
    fts_ensure_doccap(ix, rowid)
    fts_ensure_docscratch(ix)
    let toks: int64 = ix.scr_toks
    let tlens: *int64 = ix.scr_tlens
    let n: int64 = fts_tokenize(text as int64, text_len, toks, tlens, 4096)
    // --- resolve alle termen naar ptrs, dan insertion sort op ptr met lens ---
    let ptrs: *int64 = ix.scr_ptrs
    let j: int64 = 0
    while j < n {
        ptrs[j] = fts_find_or_add_term(ix, fts_slot(toks, j), tlens[j]) as int64
        j = j + 1
    }
    let si: int64 = 1
    while si < n {
        let key: int64 = ptrs[si]
        let klen: int64 = tlens[si]
        let kk: int64 = si - 1
        let go: int64 = 1
        while go == 1 {
            if kk < 0 { go = 0 } else {
                if ptrs[kk] <= key {
                    go = 0
                } else {
                    ptrs[kk + 1] = ptrs[kk]
                    tlens[kk + 1] = tlens[kk]
                    kk = kk - 1
                }
            }
        }
        ptrs[kk + 1] = key
        tlens[kk + 1] = klen
        si = si + 1
    }
    // --- pack unieke termen: 1 posting per term, tf = aantal occurrences ---
    let i: int64 = 0
    while i < n {
        let term_raw: int64 = ptrs[i]
        let term: *FtsTerm = term_raw as *FtsTerm
        let tf: int64 = 1
        let q: int64 = i + 1
        let go2: int64 = 1
        while go2 == 1 {
            if q < n {
                if ptrs[q] == term_raw {
                    tf = tf + 1
                    q = q + 1
                } else { go2 = 0 }
            } else { go2 = 0 }
        }
        let np: *FtsPost = noodle_alloc(sizeof(FtsPost)) as *FtsPost
        np.rowid = rowid
        np.tf = tf
        np.next = term.head
        term.head = np
        term.df = term.df + 1
        term.total_tf = term.total_tf + tf
        i = q
    }
    ix.doc_lens[rowid - 1] = n
    ix.num_docs = ix.num_docs + 1
    ix.total_tf = ix.total_tf + n
    if rowid > ix.max_rowid { ix.max_rowid = rowid }
    // intern ronde 6: scratch is index-eigen — niet free'en
    return n
}

// Bouw index over tabel.column: scan SqlTable rows via raw offsets (cross-module safe)
// db_raw = *SqlDatabase als int64, col_idx = index van TEXT kolom
pub fn fts_build(db_raw: int64, table: *int8, col_idx: int64) -> *FtsIndex {
    let ix: *FtsIndex = fts_create()
    let tbl: int64 = ndb_find_table(db_raw as *int64, table, nc_strlen(table)) as int64
    if tbl == 0 { return ix }
    let fr: *int64 = ndb_ptr_add_bytes(tbl, FTS_OFF_TABLE_FIRST_ROW) as *int64
    let row: int64 = fr[0]
    while row != 0 {
        // MVCC: skip verwijderde versies (xmax != 0)
        let xmaxp: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_XMAX) as *int64
        if xmaxp[0] == 0 {
            let rowidp: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_ROWID) as *int64
            let datap: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_DATA) as *int64
            let data_arr: *int64 = datap[0] as *int64
            let text_ptr: int64 = data_arr[col_idx]
            if text_ptr != 0 {
                let slen: int64 = nc_strlen(text_ptr as *int8)
                if slen > 0 {
                    let rc: int64 = fts_insert_doc(ix, rowidp[0], text_ptr as *int8, slen)
                    rc = rc + 0
                }
            }
        }
        let nextp: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_NEXT) as *int64
        row = nextp[0]
    }
    return ix
}

// ========================================
// BM25 ZOEKEN
// ========================================

// BM25 IDF: ln(1 + (N - df + 0.5) / (df + 0.5))
fn fts_bm25_idf(ix: *FtsIndex, df: int64) -> int64 {
    let half: int64 = fts_ratio(1, 2)
    let num: int64 = ndb_fadd(ndb_fsub(ndb_i64_to_f64(ix.num_docs), ndb_i64_to_f64(df)), half)
    let den: int64 = ndb_fadd(ndb_i64_to_f64(df), half)
    let ratio: int64 = ndb_fdiv(num, den)
    return ndb_ln(ndb_fadd(ndb_i64_to_f64(1), ratio))
}

// dedup: is query-token qi identiek aan een eerder token?
fn fts_query_tok_dup(qbuf: int64, qlens: *int64, qi: int64) -> int64 {
    let j: int64 = 0
    while j < qi {
        if fts_str_eq(fts_slot(qbuf, qi), qlens[qi], fts_slot(qbuf, j) as *int8, qlens[j]) == 1 {
            return 1
        }
        j = j + 1
    }
    return 0
}

// term-lookup met fuzzy fallback in aparte functie: voorkomt Bug #12
// (let term = ...; term = andere  → *(temp) = val crash)
fn fts_resolve_term(ix: *FtsIndex, slot: int64, len: int64, fuzzy: int64) -> *FtsTerm {
    let term: *FtsTerm = fts_find_term(ix, slot, len)
    if term != null_ptr() as *FtsTerm { return term }
    if fuzzy == 1 {
        let sug: *int8 = fts_suggest(ix, slot, len)
        if sug != null_ptr() as *int8 {
            return fts_find_term_by_str(ix, sug)
        }
    }
    return null_ptr()
}

// intern ronde 6: BM25-accumulatie met generatie-stamps. Vult out_scores voor
// alle geraakte rowids (0 bij eerste touch, daarna opgeteld), verzamelt kandidaat-
// rowids in ix.sc_cand. Retourneert aantal kandidaten. Geen full-array zero-pass.
fn fts_bm25_accumulate(ix: *FtsIndex, qbuf: int64, qlens: *int64, nq: int64, fuzzy: int64, gen: int64, out_scores: *int64) -> int64 {
    let nc: int64 = 0
    let stamps: *int64 = ix.sc_stamps
    let cand: *int64 = ix.sc_cand
    let avgdl_bits: int64 = ndb_fdiv(ndb_i64_to_f64(ix.total_tf), ndb_i64_to_f64(ix.num_docs))
    // per-query constanten: K = k1+1, C0 = k1*(1-b), CB = k1*b/avgdl
    let k1_bits: int64 = fts_ratio(FTS_K1_NUM, FTS_K1_DEN)
    let b_bits: int64 = fts_ratio(FTS_B_NUM, FTS_B_DEN)
    let one_bits: int64 = ndb_i64_to_f64(1)
    let kk_bits: int64 = ndb_fadd(k1_bits, one_bits)
    let c0_bits: int64 = ndb_fmul(k1_bits, ndb_fsub(one_bits, b_bits))
    let cb_bits: int64 = ndb_fdiv(ndb_fmul(k1_bits, b_bits), avgdl_bits)
    let qi: int64 = 0
    while qi < nq {
        let dup: int64 = fts_query_tok_dup(qbuf, qlens, qi)
        if dup == 0 {
            let term: *FtsTerm = fts_resolve_term(ix, fts_slot(qbuf, qi), qlens[qi], fuzzy)
            if term != null_ptr() as *FtsTerm && term.df > 0 {
                let idf: int64 = fts_bm25_idf(ix, term.df)
                // idf*K eenmalig per term (hoist)
                let idfk_bits: int64 = ndb_fmul(idf, kk_bits)
                let p: *FtsPost = term.head
                while p != null_ptr() {
                    let ri: int64 = p.rowid - 1
                    if stamps[ri] != gen {
                        stamps[ri] = gen
                        out_scores[ri] = 0
                        cand[nc] = ri
                        nc = nc + 1
                    }
                    // score = idf*K * tf / (tf + C0 + CB*dl)
                    let dl: int64 = ix.doc_lens[ri]
                    let tf_f: int64 = ndb_i64_to_f64(p.tf)
                    let denom: int64 = ndb_fadd(ndb_fadd(tf_f, c0_bits), ndb_fmul(cb_bits, ndb_i64_to_f64(dl)))
                    let s: int64 = ndb_fmul(idfk_bits, ndb_fdiv(tf_f, denom))
                    out_scores[ri] = ndb_fadd(out_scores[ri], s)
                    p = p.next
                }
            }
        }
        qi = qi + 1
    }
    return nc
}

// intern ronde 6: top-k via partial selection over de kandidatenlijst.
// O(k*nc) i.p.v. O(k*max_rowid) volledige array scans. Gepruneerde entries
// krijgen score -1 (worden door de >0 guard overgeslagen).
//
// intern: partial selection was het dominante deel van fts_search bij echte
// workloads (bewezen ksplit-meting 30sep: a6 k=1 0,66ms vs k=200 9,81ms over
// nc=12791 — 91% van de query-tijd zat in de k herhalingen van de lineaire
// scan). Nieuw hoofd-pad: binary max-heap over de kandidaten-index.
// Orde-exact gelijk aan partial selection: strict-groter vergelijk + tie-break
// op LAAGSTE cand-index (partial selection pakt de eerste strict beste in
// cand-orde; heap siftdown geeft bij gelijke scores de kleinste index terug
// omdat kind-indexen strikt groter zijn dan de ouder-index).
// Score-rendering identiek: -1 marker in sc_scores blijft.
// Fallback: k<=0 of nc<=0 -> 0; heap-buffer te klein (k>hs_cap) -> oud pad.
// intern: strikte totale pop-orde voor de top-k heap: hogere score eerst,
// bij exact gelijke score de LAAGSTE cand-index eerst (identiek aan partial
// selection, die de eerste strict beste in cand-scanvolgorde pakt).
// cand-volgorde = accumulatievolgorde (postings-prepend), NIET rid-oplopend.
fn fts_heap_better(scores: *int64, cand: *int64, a_ci: int64, b_ci: int64) -> int64 {
    let sa: int64 = scores[cand[a_ci]]
    let sb: int64 = scores[cand[b_ci]]
    if ndb_i64_to_f64_cmp(sa, sb) > 0 { return 1 }
    if ndb_i64_to_f64_cmp(sa, sb) == 0 {
        if a_ci < b_ci { return 1 }
    }
    return 0
}

fn fts_topk(ix: *FtsIndex, scores: *int64, cand: *int64, nc: int64, k: int64, out_rowids: *int64, out_scores: *int64) -> int64 {
    if nc <= 0 || k <= 0 { return 0 }
    if ix.hs_buf == null_ptr() as *int64 || k > ix.scr_cap {
        return fts_topk_select(scores, cand, nc, k, out_rowids, out_scores)
    }
    let heap: *int64 = ix.hs_buf
    let zero: int64 = 0
    let hs: int64 = 0
    let ci: int64 = 0
    while ci < nc {
        let rid: int64 = cand[ci]
        let sc: int64 = scores[rid]
        if ndb_i64_to_f64_cmp(sc, zero) > 0 {
            // heap is een max-heap op score; entries (score_bits<<20)|... niet
            // nodig: we pushen ci en vergelijken via scores[cand[ci]]
            heap[hs] = ci
            hs = hs + 1
            // sift-up
            let i: int64 = hs - 1
            let go: int64 = 1
            while go == 1 {
                if i <= 0 { go = 0 } else {
                    let parent: int64 = (i - 1) / 2
                    let ipc: int64 = heap[parent]
                    let ici: int64 = heap[i]
                    let mv: int64 = 0
                    if fts_heap_better(scores, cand, ici, ipc) == 1 { mv = 1 }
                    if mv == 0 { go = 0 } else {
                        let tmp: int64 = heap[parent]
                        heap[parent] = heap[i]
                        heap[i] = tmp
                        i = parent
                    }
                }
            }
        }
        ci = ci + 1
    }
    // pop k keer
    let out_n: int64 = 0
    let n_heap: int64 = hs
    while out_n < k && n_heap > 0 {
        let top_ci: int64 = heap[0]
        let brid: int64 = cand[top_ci]
        out_rowids[out_n] = brid + 1
        out_scores[out_n] = scores[brid]
        scores[brid] = ndb_i64_to_f64(0 - 1)
        // pop: laatste naar root, sift-down
        n_heap = n_heap - 1
        heap[0] = heap[n_heap]
        let i: int64 = 0
        let go2: int64 = 1
        while go2 == 1 {
            let l: int64 = 2 * i + 1
            let r: int64 = 2 * i + 2
            let m: int64 = i
            if l < n_heap {
                if fts_heap_better(scores, cand, heap[l], heap[m]) == 1 { m = l }
            }
            if r < n_heap {
                if fts_heap_better(scores, cand, heap[r], heap[m]) == 1 { m = r }
            }
            if m == i { go2 = 0 } else {
                let tmp2: int64 = heap[m]
                heap[m] = heap[i]
                heap[i] = tmp2
                i = m
            }
        }
        out_n = out_n + 1
    }
    return out_n
}

// Oude partial-selection implementatie (intern ronde 6) — fallback voor
// k > heap-capaciteit. Orde-semantiek = de historische referentie.
fn fts_topk_select(scores: *int64, cand: *int64, nc: int64, k: int64, out_rowids: *int64, out_scores: *int64) -> int64 {
    let out_n: int64 = 0
    let zero: int64 = 0
    let neg1: int64 = ndb_i64_to_f64(0 - 1)
    while out_n < k {
        let best_i: int64 = 0 - 1
        let best_score: int64 = 0
        let ci: int64 = 0
        while ci < nc {
            let rid: int64 = cand[ci]
            let sc: int64 = scores[rid]
            if ndb_i64_to_f64_cmp(sc, zero) > 0 {
                if best_i < 0 {
                    best_i = ci
                    best_score = sc
                } else {
                    if ndb_i64_to_f64_cmp(sc, best_score) > 0 {
                        best_i = ci
                        best_score = sc
                    }
                }
            }
            ci = ci + 1
        }
        if best_i < 0 { break }
        let brid: int64 = cand[best_i]
        out_rowids[out_n] = brid + 1
        out_scores[out_n] = best_score
        scores[brid] = neg1
        out_n = out_n + 1
    }
    return out_n
}

// Zoek met BM25 ranking. fuzzy=1: onbekende termen via edit distance <= FTS_MAX_FUZZY_DIST.
// out_rowids/out_scores: caller-allocated (k entries). Retourneert aantal resultaten (<= k).
pub fn fts_search(ix: *FtsIndex, query: *int8, query_len: int64, k: int64, fuzzy: int64, out_rowids: *int64, out_scores: *int64) -> int64 {
    if ix.num_docs == 0 || k <= 0 { return 0 }
    fts_ensure_scratch(ix, ix.doc_cap)
    if ix.q_qbuf == 0 {
        ix.q_qbuf = noodle_alloc(FTS_MAX_QUERY_TERMS * FTS_SLOT)
        ix.q_qlens = noodle_alloc(FTS_MAX_QUERY_TERMS * 8) as *int64
    }
    let qbuf: int64 = ix.q_qbuf
    let qlens: *int64 = ix.q_qlens
    let nq: int64 = fts_tokenize(query as int64, query_len, qbuf, qlens, FTS_MAX_QUERY_TERMS)
    if nq == 0 { return 0 }
    ix.query_gen = ix.query_gen + 1
    let gen: int64 = ix.query_gen
    let nc: int64 = fts_bm25_accumulate(ix, qbuf, qlens, nq, fuzzy, gen, ix.sc_scores)
    return fts_topk(ix, ix.sc_scores, ix.sc_cand, nc, k, out_rowids, out_scores)
}

fn fts_find_term_by_str(ix: *FtsIndex, s: *int8) -> *FtsTerm {
    return fts_find_term(ix, s as int64, nc_strlen(s))
}

// ========================================
// FUZZY (Levenshtein)
// ========================================

// edit distance tussen buffer (len bytes) en term, cap = max. Retourneert cap+1 bij overschrijding.
fn fts_edit_dist(s: int64, len: int64, term: *int8, term_len: int64, cap: int64) -> int64 {
    if len == 0 { return term_len }
    if term_len == 0 { return len }
    // Eén buffer, twee rijen via offsets. Pointer-swap (tmp/prev/cur) triggert
    // Bug #12 store-to-let; int64 offset-swap is stack-promoted en veilig.
    let W: int64 = term_len + 1
    let rows: *int64 = noodle_alloc(2 * W * 8) as *int64
    let prev_off: int64 = 0
    let cur_off: int64 = W
    let j: int64 = 0
    while j <= term_len {
        rows[prev_off + j] = j
        j = j + 1
    }
    let i: int64 = 1
    while i <= len {
        rows[cur_off] = i
        let rowmin: int64 = i
        let jj: int64 = 1
        while jj <= term_len {
            let cost: int64 = 1
            if ndb_byte_get(s, i - 1) == ndb_byte_get(term as int64, jj - 1) { cost = 0 }
            let m: int64 = rows[prev_off + jj] + 1
            let d: int64 = rows[cur_off + jj - 1] + 1
            let sub: int64 = rows[prev_off + jj - 1] + cost
            if d < m { m = d }
            if sub < m { m = sub }
            rows[cur_off + jj] = m
            if m < rowmin { rowmin = m }
            jj = jj + 1
        }
        if rowmin > cap {
            noodle_free(rows as int64)
            return cap + 1
        }
        let sw: int64 = prev_off
        prev_off = cur_off
        cur_off = sw
        i = i + 1
    }
    let result: int64 = rows[prev_off + term_len]
    noodle_free(rows as int64)
    return result
}

// Suggestie voor onbekend woord: dichtstbijzijnde vocab term binnen dist <= FTS_MAX_FUZZY_DIST.
// Retourneert term string (owned door index) of null.
fn fts_suggest(ix: *FtsIndex, s: int64, len: int64) -> *int8 {
    let best: *int8 = null_ptr()
    let best_dist: int64 = FTS_MAX_FUZZY_DIST + 1
    let b: int64 = 0
    while b < ix.nbuckets {
        let cur: int64 = fts_bucket_head(ix, b) as int64
        while cur != 0 {
            let term: *FtsTerm = cur as *FtsTerm
            // snelle lengte-filter: |len verschil| > cap kan nooit matchen
            let diff: int64 = term.term_len - len
            if diff < 0 { diff = 0 - diff }
            if diff <= FTS_MAX_FUZZY_DIST {
                let d: int64 = fts_edit_dist(s, len, term.term, term.term_len, FTS_MAX_FUZZY_DIST)
                if d < best_dist {
                    best_dist = d
                    best = term.term
                }
            }
            cur = fts_term_next(term) as int64
        }
        b = b + 1
    }
    if best_dist <= FTS_MAX_FUZZY_DIST { return best }
    return null_ptr()
}

// ========================================
// HYBRID: KEYWORD (BM25) + VECTOR in een query — RAG-ready
// ========================================

// score = wk * bm25 + wv * cosine(query_vec, rij_vec)
// BM25 over de FTS index; cosine via VECTOR kolom (intern) per kandidaat-rij.
pub fn fts_search_hybrid(ix: *FtsIndex, query: *int8, query_len: int64, k: int64, fuzzy: int64,
                     db_raw: int64, table: *int8, vec_col_idx: int64,
                     qvec: int64, wk_bits: int64, wv_bits: int64,
                     out_rowids: *int64, out_scores: *int64) -> int64 {
    if ix.num_docs == 0 || k <= 0 { return 0 }
    fts_ensure_scratch(ix, ix.doc_cap)
    // BM25 scores per rowid — ranked output in de pool (k=doc_cap = alle matches)
    let bm_n: int64 = fts_search(ix, query, query_len, ix.doc_cap, fuzzy, ix.hy_bmrow, ix.hy_bmsco)
    // per-row BM25 lookup via verse generatie (sc_stamps/sc_cand zijn vrij na de inner search)
    ix.query_gen = ix.query_gen + 1
    let gen2: int64 = ix.query_gen
    let stamps: *int64 = ix.sc_stamps
    let per_row: *int64 = ix.hy_perrow
    let cand: *int64 = ix.sc_cand
    let nc: int64 = 0
    let i: int64 = 0
    while i < bm_n {
        let rid0: int64 = ix.hy_bmrow[i] - 1
        per_row[rid0] = ix.hy_bmsco[i]
        stamps[rid0] = gen2
        cand[nc] = rid0
        nc = nc + 1
        i = i + 1
    }
    // gecombineerde score per rowid: tabel scan voor vectors, kandidaten via stamps
    let scores: *int64 = ix.hy_scores
    let tbl: int64 = ndb_find_table(db_raw as *int64, table, nc_strlen(table)) as int64
    if tbl != 0 {
        let fr: *int64 = ndb_ptr_add_bytes(tbl, FTS_OFF_TABLE_FIRST_ROW) as *int64
        let row: int64 = fr[0]
        while row != 0 {
            let xmaxp: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_XMAX) as *int64
            if xmaxp[0] == 0 {
                let rowidp: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_ROWID) as *int64
                let rid: int64 = rowidp[0]
                if rid >= 1 && rid <= ix.doc_cap {
                    let datap: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_DATA) as *int64
                    let data_arr: *int64 = datap[0] as *int64
                    let vptr: int64 = data_arr[vec_col_idx]
                    let bm: int64 = 0
                    if stamps[rid - 1] == gen2 {
                        bm = per_row[rid - 1]
                    }
                    let vs: int64 = 0
                    if vptr != 0 && qvec != 0 {
                        vs = ndb_vec_cosine_sim(qvec, vptr)
                    }
                    scores[rid - 1] = ndb_fadd(ndb_fmul(wk_bits, bm), ndb_fmul(wv_bits, vs))
                    if stamps[rid - 1] != gen2 {
                        stamps[rid - 1] = gen2
                        cand[nc] = rid - 1
                        nc = nc + 1
                    }
                }
            }
            let nextp: *int64 = ndb_ptr_add_bytes(row, FTS_OFF_ROW_NEXT) as *int64
            row = nextp[0]
        }
    }
    // top-k over de kandidaten (partial selection)
    return fts_topk(ix, scores, cand, nc, k, out_rowids, out_scores)
}

// ========================================
// STATS / INTROSPECTIE
// ========================================

pub fn fts_num_terms(ix: *FtsIndex) -> int64 { return ix.num_terms }
pub fn fts_num_docs(ix: *FtsIndex) -> int64 { return ix.num_docs }
pub fn fts_total_tf(ix: *FtsIndex) -> int64 { return ix.total_tf }

// df van een term (0 als onbekend)
pub fn fts_df(ix: *FtsIndex, term: *int8) -> int64 {
    let t: *FtsTerm = fts_find_term_by_str(ix, term)
    if t == null_ptr() { return 0 }
    return t.df
}
