// noodledb_sql_parser.nc -- NoodleDB SQL Engine: Tokenizer + Parser
// Copyright (c) 2026 Michael van Erp. All rights reserved.
//
// Fase 2: SQL tokenizer + recursive descent parser.
// Parses SQL text into AST nodes for the query executor.

use "noodledb.nc"
use "noodledb_sql.nc"
use "memory.nc"
use "types.nc"
use "string.nc"

// ========================================
// CONSTANTS: Token types
// ========================================

let TK_EOF: int64 = 0
let TK_ERROR: int64 = 1
let TK_KEYWORD: int64 = 2
let TK_IDENTIFIER: int64 = 3
let TK_INTEGER: int64 = 4
let TK_REAL: int64 = 5
let TK_STRING: int64 = 6
let TK_LPAREN: int64 = 7
let TK_RPAREN: int64 = 8
let TK_COMMA: int64 = 9
let TK_SEMICOLON: int64 = 10
let TK_STAR: int64 = 11
let TK_DOT: int64 = 12
let TK_QUESTION: int64 = 13
let TK_OP_EQ: int64 = 14
let TK_OP_NE: int64 = 15
let TK_OP_LT: int64 = 16
let TK_OP_GT: int64 = 17
let TK_OP_LE: int64 = 18
let TK_OP_GE: int64 = 19
let TK_OP_PLUS: int64 = 20
let TK_OP_MINUS: int64 = 21
let TK_OP_SLASH: int64 = 22
let TK_OP_PERCENT: int64 = 23
let TK_OP_CONCAT: int64 = 24  // intern: || string concatenation
let TK_COLONCOLON: int64 = 25  // intern: :: pg-style cast shorthand
let TK_OP_CARET: int64 = 26  // intern: ^ exponent operator (PG math)
let TK_OP_SQRT: int64 = 27   // intern: |/ prefix square root (PG)
let TK_OP_CBRT: int64 = 28   // intern: ||/ prefix cube root (PG)
// intern: regex-operatoren (PG): ~ ~* !~ !~*. Was géén token — byte 126
// (~) viel door naar "Unknown char -- skip" onderaan sql_tokenize_capped:
// 'a' ~ 'p' parse'de als 'a' (linker operand bleef staan -> WHERE-vorm
// altijd-true, scalar-vorm gaf de linker operand terug), 'a' ~* 'p' als
// a * 'p' (int-mult met string -> 0 -> altijd-false). !~ evenzo: '!' werd
// alleen als != geparse'd, !~ verdween stil.
let TK_OP_REGEX_MATCH: int64 = 29         // ~   (case-sensitief)
let TK_OP_REGEX_IMATCH: int64 = 30        // ~*  (case-insensitief)
let TK_OP_REGEX_NMATCH: int64 = 31        // !~  (negatie van ~)
let TK_OP_REGEX_INMATCH: int64 = 32       // !~* (negatie van ~*)
// intern: pseudo-tokencode voor SIMILAR TO (wordt nooit door de tokenizer
// geproduceerd — alleen in AST_EXPR_REGEX.op gezet door de parser).
let TK_OP_SIMILAR_CODE: int64 = 33

// intern: bitwise-operatoren (PG-pariteit, orakel :54330 PG18.1):
//   & = BITAND, | = BITOR, # = BITXOR, << = LSHIFT, >> = RSHIFT,
//   ~ (prefix, bitwise NOT) hergebruikt TK_OP_REGEX_MATCH-byte maar krijgt
//   een eigen code hier; de parser onderscheidt op positie (prefix bij
//   expressie-start i.p.v. infix na operand). Precedence: + - || binden
//   strakker dan & | # << >> (orakel: 6 & 3 + 1 = 4, 1 + 2 & 3 = 3).
let TK_OP_BITAND: int64 = 34
let TK_OP_BITOR: int64 = 35
let TK_OP_BITXOR: int64 = 36
let TK_OP_LSHIFT: int64 = 37
let TK_OP_RSHIFT: int64 = 38
let TK_OP_BITNOT: int64 = 39  // unair ~ (PG: ~1 = -2); bindt losst (~1+1 = -3)
// intern: [ en ] — array-constructor (percentile_cont(ARRAY[0.25,0.5])).
// Vóór deze fix vielen bytes 91/93 STIL door naar "Unknown char -- skip"
// (intern/329/368 stil-doorval-familie) -> ARRAY[...] parse-de als de
// kale identifier ARRAY met trailing garbage.
let TK_LBRACKET: int64 = 40
// intern: kale ':' als array-slice-scheidingsteken ([1:2]). Eerst
// vrije id (0-59 bezet; zie lexer intern-stil-skip-val).
let TK_ARRAY_SLICE1104: int64 = 60
// intern: open-bound sentinels voor literal-slices ([:2], [2:], [:]).
// f64-bits in het bounds-slot; evaluator herkent ze als clamp-signaal.
let OPEN1104_LO: int64 = 0 - 1000000000000000000
let OPEN1104_HI: int64 = 1000000000000000000
let TK_RBRACKET: int64 = 41
// intern: pseudo-op voor IS [NOT] DISTINCT FROM — desugar naar
// AST_EXPR_BINARY (op = TK_OP_NDFT, +1 = NOT-vorm). Bewust buiten het
// lexer-token-domein (regex t/m 33); executor kent dezelfde constante.
let TK_OP_NDFT: int64 = 300
// intern: JSON/JSONB-operatoren (PG). De executor mirror't dezelfde
// nummers (cross-module lets zijn per-compilatie-unit). TK_QUESTION (13)
// blijft het token voor `?` — in infix-positie mapt de precedence-loop
// hem op TK_OP_JSON_EXISTS als AST-op.
let TK_OP_JSON_ARROW: int64 = 42        // ->   (json -> text/int -> json)
let TK_OP_JSON_ARROW_TEXT: int64 = 43   // ->>  (json ->> text/int -> text)
let TK_OP_JSON_PATH: int64 = 44         // #>   (json #> text[] -> json)
let TK_OP_JSON_PATH_TEXT: int64 = 45    // #>>  (json #>> text[] -> text)
let TK_OP_JSON_CONTAINS: int64 = 46     // @>   (jsonb @> jsonb -> bool)
let TK_OP_JSON_PATH_DEL: int64 = 48    // #-   (jsonb #- text[] -> jsonb; intern)
let TK_OP_JSON_PATH_EXISTS: int64 = 49 // @?   (jsonb @? jsonpath -> bool; intern)
let TK_OP_JSON_PATH_MATCH: int64 = 50 // @@   (jsonb @@ jsonpath -> bool; intern)
let TK_OP_KEYS_ANY: int64 = 51       // ?|   (jsonb ?| text[] -> bool; intern)
let TK_OP_KEYS_ALL: int64 = 52       // ?&   (jsonb ?& text[] -> bool; intern)
let TK_OP_JSON_EXISTS: int64 = 47       // ?    (jsonb ? text -> bool)
// intern: array-operatoren <@ (contained) en && (overlap). @> (46)
// deelt zijn token met jsonb @> — de executor dispatcht op het
// operand-type (array-links wint van het jsonb-pad).
let TK_OP_ARRAY_CONTAINED763: int64 = 53  // <@ (A <@ B -> B bevat A)
let TK_OP_ARRAY_OVERLAP763: int64 = 54    // && (A && B -> gemeensch. element)
// intern: geo-afstandsoperator <-> (point/line/lseg/path <-> point) —
// PG "geometric distance operator". 55 was vrij (53/54 = intern).
let TK_OP_GEO_DISTANCE740: int64 = 55
// intern: => (named-arg separator, make_interval(days => 3)).
let TK_OP_EQ_ARROW658: int64 = 56
let TK_OP_ABS883: int64 = 57   // @    (unair abs; intern)
// intern: !/!! bestaan in PG niet als operator (prefix noch infix);
// alle vormen zijn 42883 "operator does not exist: <T1> !{!} <T2>".
// 58/59 waren vrij in de TK-ruimte (KW-ids delen de getalruimte, maar
// token_type scheidt: deze tokens zijn TK-typed, nooit TK_KEYWORD).
let TK_OP_DOUBLEFACT675: int64 = 58  // !!  (infix of prefix)
let TK_OP_BANG675: int64 = 59        // !   (infix of prefix)
// Keyword IDs
let KW_NONE: int64 = 0
let KW_SELECT: int64 = 1
let KW_FROM: int64 = 2
let KW_WHERE: int64 = 3
let KW_INSERT: int64 = 4
let KW_INTO: int64 = 5
let KW_VALUES: int64 = 6
let KW_UPDATE: int64 = 7
let KW_SET: int64 = 8
let KW_DELETE: int64 = 9
let KW_CREATE: int64 = 10

// SQL type constants (must match other modules)
// intern FIX: These were WRONG (TEXT=3, REAL=4, BLOB=5 instead of 2,3,4)
// The duplicate declarations at line ~181 had the correct values and shadowed these,
// but having wrong values here is confusing and error-prone.
let SQL_TYPE_INTEGER: int64 = 1
let SQL_TYPE_TEXT: int64 = 2
let SQL_TYPE_REAL: int64 = 3
let SQL_TYPE_BLOB: int64 = 4
let SQL_TYPE_BOOLEAN: int64 = 6
let SQL_TYPE_VECTOR:  int64 = 7  // intern r7 BUGFIX: was alleen cross-module gedefinieerd -> evalueerde naar 0 (pitfall 14), VECTOR-kolommen kregen type_id=0
let SQL_TYPE_TENSOR:  int64 = 8  // intern BUGFIX: zelfde pitfall-14 bug — TENSOR-kolommen kregen type_id=0, strdup_if_text parse-de nooit -> tensor_sum(w) crashte
// intern: integer-breedte (10=INT2/smallint, 11=INT8/bigint) — zie de
// duplicaat-definities bij de tweede SQL_TYPE_-set + ndb_is_int_type().
let SQL_TYPE_INT2:    int64 = 10
// intern: float4-presentatie (PG real). Slot = f64-bits (zelfde als
// SQL_TYPE_REAL); alleen de wire-OID wijkt af: 700 i.p.v. 701.
let SQL_TYPE_FLOAT4:  int64 = 13
let SQL_TYPE_INT8:    int64 = 11
// intern: NUMERIC-presentatie (f64-slot, wire-OID 1700) — zelfde waarde
// als executor-side (noodledb_sql_executor.nc:2589); hiermee is numeric/
// decimal als CAST-doel een eigen type i.p.v. REAL-mapping (701).
let SQL_TYPE_NUMERIC: int64 = 12
// intern: datum-presentatie-types. Waarde = TEXT-pointer (stamp-string,
// intern-conventie): date "YYYY-MM-DD" (14), timestamp "YYYY-MM-DD
// HH:MM:SS" (15), time "HH:MM:SS" (16). Opslag in tabellen normaliseert
// naar TEXT(2) (zie sql_parse_create_table — persist verwacht 2 voor
// pointer-waarden); 14/15/16 leven alleen in CAST/literal-doelen en
// resultset-coltypes (wire-OID 1082/1114/1083, zie pg_wire).
let SQL_TYPE_DATE: int64 = 14
let SQL_TYPE_TIMESTAMP: int64 = 15
let SQL_TYPE_TIME: int64 = 16
// intern/R189: interval-presentatie (wire-OID 1186). Waarde blijft
// int-seconden in het slot (intern-representatie); alleen de wire-
// aankondiging wijkt af. ts - ts -> interval ( elders getypeerd).
let SQL_TYPE_INTERVAL: int64 = 17
// intern/P8: timestamptz-presentatie (18) — zelfde numeriek als de
// executor-constante SQL_TYPE_TIMESTAMPTZ569; wire-OID 1184 met tz-
// suffix-render (mappen in pg_wire). bestond alleen executor-side.
let SQL_TYPE_TIMESTAMPTZ: int64 = 18
// intern: JSON/JSONB-presentatie-types. Waarde = TEXT-pointer (NDB
// bewaart JSON-onderdelen als tekst); opslag normaliseert naar TEXT(2)
// (zelfde keuze als date/uuid). 18-23 zijn bezet (TIMESTAMPTZ_NDB 18,
// array-presentatie 19-23); wire-OID 114/3802 volgt in pg_wire.
let SQL_TYPE_JSON: int64 = 24
let SQL_TYPE_JSONB: int64 = 25
// intern: geo/geometry-presentatie-types (r287-sweep: hele familie gaf
// 42883/42601). Waarde = canonieke PG-render-tekst-pointer (zelfde
// tekst-presentatie-keuze als date 14 / json 24 / jsonb 25); opslag
// normaliseert naar TEXT(2) via het type_matched==0-fallback-pad.
// Wire-OID's in pg_wire: 600 (point), 601 (line/lseg), 603 (box),
// 602 (path), 604 (polygon), 718 (circle).
let SQL_TYPE_GEO_POINT740: int64 = 26
let SQL_TYPE_GEO_LINE740: int64 = 27
let SQL_TYPE_GEO_LSEG740: int64 = 28
let SQL_TYPE_GEO_BOX740: int64 = 29
let SQL_TYPE_GEO_PATH740: int64 = 30
let SQL_TYPE_GEO_POLYGON740: int64 = 31
let SQL_TYPE_GEO_CIRCLE740: int64 = 32
// intern: netwerk/geld-presentatie-types (r266-sweep: ::money/::inet/
// ::cidr/::macaddr -> 42601 "expected type name after ::").
//   33 money   : waarde = int64 cents; render "$12.50" (ndb669_money_txt,
//               C-helpers in ndb_fast_stubs.c); wire-OID 790.
//   34 inet    : canonieke PG-render-tekst (ndb669_net_io normaliseert);
//               wire-OID 869.
//   35 cidr    : idem, netwerk-normalisatie ("192.168.1.5/24" ->
//               "192.168.1.0/24"); wire-OID 650.
//   36 macaddr : lowercase-hex normalisatie; wire-OID 829.
//   37 xml     : xmlcomment()-resultaat ("<!--hoi-->"); wire-OID 142.
// Opslag in tabellen normaliseert naar TEXT(2) via het
// type_matched==0-fallback-pad (zelfde keuze als date/uuid/geo).
let SQL_TYPE_MONEY669: int64 = 33
let SQL_TYPE_INET669: int64 = 34
let SQL_TYPE_CIDR669: int64 = 35
let SQL_TYPE_MACADDR669: int64 = 36
let SQL_TYPE_XML669: int64 = 37
// intern: FTS-presentatie-types (tsvector/tsquery).
let SQL_TYPE_TSVECTOR658: int64 = 38
let SQL_TYPE_TSQUERY658: int64 = 39
// intern: bit/bit-varying presentatie-type (spiegeling parser). Waarde =
// kale bits-tekst; wire-OID 1560. Code 40: 33-39 bezet door intern/658
// (money/inet/cidr/macaddr/xml/tsvector/tsquery) op main.
let SQL_TYPE_BIT646: int64 = 40
// intern: uuid-presentatie-type voor ::uuid/CAST(.. AS uuid). Waarde =
// canoniek lowercase dashed 8-4-4-4-12 (ndb871_uuid_io valideert +
// normaliseert; 22P02 bij ongeldige input). Kolom-opslag blijft TEXT(2)
// via de date/timestamp-conventie hieronder (intern); wire-OID 2950.
let SQL_TYPE_UUID871: int64 = 41

// intern: array-presentatie-types (spiegeling van de executor, intern;
// pitfall 14: cross-module LET evalueert stil naar 0 — daarom hier
// expliciet gedefinieerd voor de ::type[]-cast-remap).
let SQL_TYPE_ARRAY_TEXT593: int64 = 19
let SQL_TYPE_ARRAY_INT593: int64 = 20
let SQL_TYPE_ARRAY_REAL593: int64 = 21
let SQL_TYPE_ARRAY_FLOAT8593: int64 = 22
let SQL_TYPE_ARRAY_NUMERIC608: int64 = 23
let KW_TABLE: int64 = 11
let KW_DROP: int64 = 12
let KW_ALTER: int64 = 13
let KW_PRIMARY: int64 = 14
let KW_KEY: int64 = 15
let KW_UNIQUE: int64 = 16
let KW_NOT: int64 = 17
let KW_NULL: int64 = 18
let KW_AUTOINCREMENT: int64 = 19
let KW_DEFAULT: int64 = 20
let KW_INTEGER: int64 = 21
let KW_TEXT: int64 = 22
let KW_REAL: int64 = 23
let KW_BLOB: int64 = 24
let KW_BOOLEAN: int64 = 25
let KW_VECTOR: int64 = 60  // intern: VECTOR type (use high number to avoid conflicts)
let KW_AND: int64 = 26
let KW_OR: int64 = 27
let KW_REPLACE: int64 = 45  // intern: was missing, caused OR REPLACE to silently fail
let KW_IN: int64 = 28
let KW_BETWEEN: int64 = 29
let KW_LIKE: int64 = 30
let KW_IS: int64 = 31
let KW_ORDER: int64 = 32
let KW_BY: int64 = 33
let KW_GROUP: int64 = 34
let KW_ASC: int64 = 35
let KW_DESC: int64 = 36
let KW_LIMIT: int64 = 37
let KW_DISTINCT: int64 = 38
let KW_JOIN: int64 = 39
let KW_INNER: int64 = 40
let KW_LEFT: int64 = 41
let KW_ON: int64 = 42
let KW_OR_REPLACE: int64 = 43
let KW_IGNORE: int64 = 44
let KW_PRAGMA: int64 = 45
let KW_COUNT: int64 = 46
let KW_MAX: int64 = 47
let KW_MIN: int64 = 48
let KW_BEGIN: int64 = 60
let KW_COMMIT: int64 = 61
let KW_ROLLBACK: int64 = 62
let KW_TRANSACTION: int64 = 63
let KW_HAVING: int64 = 64
let KW_ADD: int64 = 70        // intern: ALTER TABLE ADD COLUMN
let KW_COLUMN: int64 = 71     // intern: ALTER TABLE ... COLUMN
let KW_RENAME: int64 = 72     // intern: ALTER TABLE RENAME
let KW_TO: int64 = 73         // intern: ALTER TABLE RENAME ... TO
let KW_UNION: int64 = 74      // internB: UNION
let KW_INTERSECT: int64 = 75  // internB: INTERSECT
let KW_EXCEPT: int64 = 76     // internB: EXCEPT
let KW_ALL: int64 = 77        // internB: UNION ALL
let KW_VIEW: int64 = 78       // intern: CREATE/DROP VIEW
let KW_OVER: int64 = 79       // intern: window functions
let KW_PARTITION: int64 = 80  // intern: PARTITION BY
let KW_ROW_NUMBER: int64 = 81 // intern: ROW_NUMBER()
let KW_RANK: int64 = 82       // intern: RANK()
let KW_TRIGGER: int64 = 83    // intern: CREATE/DROP TRIGGER
let KW_BEFORE: int64 = 84     // intern: BEFORE trigger
let KW_AFTER: int64 = 85      // intern: AFTER trigger
let KW_FOR: int64 = 86        // intern: FOR EACH ROW
let KW_EACH: int64 = 87       // intern: FOR EACH ROW
let KW_ROW: int64 = 88        // intern: FOR EACH ROW
let KW_EXPLAIN: int64 = 89    // intern: EXPLAIN query plan
let KW_WITH: int64 = 90       // intern: CREATE TABLE WITH (storage=columnar); intern: CTE-prefix
let KW_RECURSIVE: int64 = 111 // intern: WITH RECURSIVE (geparsed, expliciet afgewezen)
let KW_UNKNOWN: int64 = 112   // intern: IS UNKNOWN / IS NOT UNKNOWN (parser-intern)
let KW_SAVEPOINT: int64 = 125 // intern: SAVEPOINT naam (113/114 zijn SYMMETRIC/ASYMMETRIC)
let KW_RELEASE: int64 = 126   // intern: RELEASE [SAVEPOINT] naam

// ============================================================
// intern: WITH/CTE — parser-zijde.
// Strategie REWRITE: een CTE-reference "FROM <name>" wordt tijdens de
// parse herschreven naar de bewezen intern derived-table AST-shape
// (subquery-AST op ast.left, from_table_len==0) — de executor
// materialiseert dan via ndb220_materialize (temp-tabel + outer exec),
// zodat JOIN/aggregates/ORDER BY op CTE's gratis meewerken.
// Zelfde idioom voor "JOIN <name>" -> ast.right + join_type
// (ndb_exec_derived_join). Bindingen leven in parser-globals tijdens
// één statement-parse (één per connectie/process, single-threaded —
// zelfde patroon als g_no290_*).
// ============================================================
let g_no224_bindings: int64 = 0    // malloc-buffer: 4 slots * (name,name_len,sub,used)
let g_no645_inrec: int64 = 0      // intern: 1 = parsing binnen recursive-CTE-body
let g_no224_count: int64 = 0
let g_no224_active: int64 = 0      // >0 = we zijn binnen een WITH-statement
let g_no1105_rec: int64 = 0       // intern: WITH RECURSIVE-vlag voor no224_parse_bindings

// intern: kolomnaam-paren van de laatste table-level constraint
// (arena-allocatie via noodle_alloc; executor haalt ze op vóór de
// volgende parse. Enkele statement in flight per parser — zelfde
// single-threaded-conventie als g_no224_bindings.)
// Layout: [2k]=naam-ptr (string_dup_len-owned), [2k+1]=naam-len.
let g_no612_cols: *int64 = null_ptr()
let g_no612_ncols: int64 = 0

// Reset vóór elke CREATE TABLE-parse (statement-scoped carriage).
// intern: NC deelt geen symbolen tussen modules (Bug #43/intern:
// stil-0 bij ontbrekende declaratie) — expliciete extern.
extern fn string_dup_len(src: *int8, len: int64) -> *int8
extern fn ndb_arr_get(arr: *int64, idx: int64) -> int64
extern fn ndb_arr_set(arr: *int64, idx: int64, val: int64) -> void

fn ndb612_cols_reset() {
    if g_no612_cols != null_ptr() as *int64 {
        noodle_free(g_no612_cols)
        g_no612_cols = null_ptr()
    }
    g_no612_ncols = 0
}

fn ndb612_cols_append(name: *int8, name_len: int64) {
    if name_len <= 0 || name == null_ptr() as *int8 { return }
    let newarr: *int64 = noodle_alloc((g_no612_ncols + 1) * 2 * sizeof(int64)) as *int64
    let i: int64 = 0
    while i < g_no612_ncols {
        ndb_arr_set(newarr, i * 2, ndb_arr_get(g_no612_cols, i * 2))
        ndb_arr_set(newarr, i * 2 + 1, ndb_arr_get(g_no612_cols, i * 2 + 1))
        i = i + 1
    }
    // kopie (parse-tokens zijn vluchtig; AST-arena overleeft tot exec)
    let cp: *int8 = string_dup_len(name, name_len)
    ndb_arr_set(newarr, g_no612_ncols * 2, cp as int64)
    ndb_arr_set(newarr, g_no612_ncols * 2 + 1, name_len)
    if g_no612_cols != null_ptr() as *int64 { noodle_free(g_no612_cols) }
    g_no612_cols = newarr
    g_no612_ncols = g_no612_ncols + 1
}

// intern: executor-side ophalen van de carriage-paren (kopieert naar
// dst en reset de parser-global; dst-stride 2: ptr,len per kolom).
// Return: aantal gekopieerde paren.
extern fn noodle_alloc(size: int64) -> int64
// intern (16sep): constraint-naam-carriage (ptr,len — string_dup_len-
// owned, gelijk ndb612_cols_append). ALTER ... DROP CONSTRAINT en de wire
// (information_schema.table_constraints) hebben de naam nodig.
let g_no844_cname: *int8 = null_ptr() as *int8
let g_no844_cname_len: int64 = 0

fn ndb844_cname_reset() {
    if g_no844_cname != null_ptr() as *int8 {
        noodle_free(g_no844_cname as int64)
        g_no844_cname = null_ptr() as *int8
    }
    g_no844_cname_len = 0
}

fn ndb844_cname_set(name: *int8, name_len: int64) {
    ndb844_cname_reset()
    g_no844_ccol = 0 - 1  // table-level default; coldef-site overschrijft
    if name_len <= 0 || name == null_ptr() as *int8 { return }
    g_no844_cname = string_dup_len(name, name_len)
    g_no844_cname_len = name_len
}

// executor-side toegang (zelfde discipline als ndb612_take_cols)
pub fn ndb844_cname_ptr() -> *int8 {
    return g_no844_cname
}
pub fn ndb844_cname_len() -> int64 {
    return g_no844_cname_len
}
fn ndb844_ccol_get() -> int64 {
    return g_no844_ccol
}

pub fn ndb612_take_cols(dst: *int64, maxpairs: int64) -> int64 {
    let n: int64 = g_no612_ncols
    if n > maxpairs { n = maxpairs }
    let i: int64 = 0
    while i < n {
        ndb_arr_set(dst, i * 2, ndb_arr_get(g_no612_cols, i * 2))
        ndb_arr_set(dst, i * 2 + 1, ndb_arr_get(g_no612_cols, i * 2 + 1))
        i = i + 1
    }
    if g_no612_cols != null_ptr() as *int64 {
        noodle_free(g_no612_cols)
        g_no612_cols = null_ptr()
    }
    g_no612_ncols = 0
    return n
}

let NO224_MAX_CTES: int64 = 4

// intern: parent-kolom-carriage voor ADD CONSTRAINT ... FOREIGN KEY.
// Zelfde levenscyclus als de intern kind-kolommen (g_no612_cols):
// parser vult per statement, executor kopieert+reset via ndb610_take_pcols.
let g_no610_pcols: *int64 = null_ptr()
let g_no610_npcols: int64 = 0

fn ndb610_pcols_reset() {
    if g_no610_pcols != null_ptr() as *int64 {
        noodle_free(g_no610_pcols)
        g_no610_pcols = null_ptr()
    }
    g_no610_npcols = 0
}

fn ndb610_pcols_append(name: *int8, name_len: int64) {
    if name_len <= 0 || name == null_ptr() as *int8 { return }
    let newarr: *int64 = noodle_alloc((g_no610_npcols + 1) * 2 * sizeof(int64)) as *int64
    let i: int64 = 0
    while i < g_no610_npcols {
        ndb_arr_set(newarr, i * 2, ndb_arr_get(g_no610_pcols, i * 2))
        ndb_arr_set(newarr, i * 2 + 1, ndb_arr_get(g_no610_pcols, i * 2 + 1))
        i = i + 1
    }
    let cp: *int8 = string_dup_len(name, name_len)
    ndb_arr_set(newarr, g_no610_npcols * 2, cp as int64)
    ndb_arr_set(newarr, g_no610_npcols * 2 + 1, name_len)
    if g_no610_pcols != null_ptr() as *int64 { noodle_free(g_no610_pcols) }
    g_no610_pcols = newarr
    g_no610_npcols = g_no610_npcols + 1
}

// executor-side ophalen (kopie + reset); dst-stride 2: ptr,len per kolom.
pub fn ndb610_take_pcols(dst: *int64, maxpairs: int64) -> int64 {
    let n: int64 = g_no610_npcols
    if n > maxpairs { n = maxpairs }
    let i: int64 = 0
    while i < n {
        ndb_arr_set(dst, i * 2, ndb_arr_get(g_no610_pcols, i * 2))
        ndb_arr_set(dst, i * 2 + 1, ndb_arr_get(g_no610_pcols, i * 2 + 1))
        i = i + 1
    }
    if g_no610_pcols != null_ptr() as *int64 {
        noodle_free(g_no610_pcols)
        g_no610_pcols = null_ptr()
    }
    g_no610_npcols = 0
    return n
}


// Bind CTE-naam -> sub-AST. Retourneert slot-index of -1.
// NC-codegen-pitfall (intern/252-familie): struct-ptr PARAMS rechtstreeks
// als call-arg geven *_v_deref (field-0 load) i.p.v. de pointer — vandaar
// de lokale lets naamp/subp vóór elke ndb_arr_set.
// intern: gereserveerde naam voor recursieve CTE-tabel: __ndbrec<slot>
let g_noo645_reclen: int64 = 0

fn ndb645_rec_name(slot: int64) -> *int8 {
    let buf: int64 = noodle_alloc(24)
    // "__ndbrec" = 8 chars
    ndb_byte_set(buf, 0, 95)
    ndb_byte_set(buf, 1, 95)
    ndb_byte_set(buf, 2, 110)
    ndb_byte_set(buf, 3, 100)
    ndb_byte_set(buf, 4, 98)
    ndb_byte_set(buf, 5, 114)
    ndb_byte_set(buf, 6, 101)
    ndb_byte_set(buf, 7, 99)
    let pos: int64 = 8
    let vv: int64 = slot
    if vv == 0 {
        ndb_byte_set(buf, 8, 48)
        pos = 9
    } else {
        while vv > 0 {
            ndb_byte_set(buf, pos, 48 + (vv - (vv / 10) * 10))
            pos = pos + 1
            vv = vv / 10
        }
    }
    ndb_byte_set(buf, pos, 0)
    g_noo645_reclen = pos
    return buf as *int8
}

// intern: recursieve scan — verwijst de AST naar naam (from_table of
// join_table)? Dieptegrens 64.
fn sql_ast_refs_name(node: *AstNode, name: *int8, name_len: int64) -> int64 {
    return sql_ast_refs_name_d(node, name, name_len, 0)
}

fn sql_ast_refs_name_d(node: *AstNode, name: *int8, name_len: int64, depth: int64) -> int64 {
    if node == null_ptr() { return 0 }
    if depth > 64 { return 0 }
    if node.from_table_len == name_len && name_len > 0 {
        if node.from_table != null_ptr() {
            if string_n_equals(node.from_table, name, name_len) == 1 { return 1 }
        }
    }
    if node.join_table_len == name_len && name_len > 0 {
        if node.join_table != null_ptr() {
            if string_n_equals(node.join_table, name, name_len) == 1 { return 1 }
        }
    }
    if sql_ast_refs_name_d(node.left, name, name_len, depth + 1) == 1 { return 1 }
    if sql_ast_refs_name_d(node.right, name, name_len, depth + 1) == 1 { return 1 }
    let kid: *AstNode = node.children
    let nkid: int64 = node.num_children
    let ki: int64 = 0
    while ki < nkid {
        let kd: *AstNode = ndb_ast_child_at(kid, ki)
        if sql_ast_refs_name_d(kd, name, name_len, depth + 1) == 1 { return 1 }
        ki = ki + 1
    }
    return 0
}

fn no224_bind(name: *int8, name_len: int64, sub: *AstNode) -> int64 {
    return no224_bind_rec(name, name_len, sub, 0)
}

fn no224_bind_rec(name: *int8, name_len: int64, sub: *AstNode, recursive: int64) -> int64 {
    let naamp: *int8 = name
    let subp: *AstNode = sub
    if g_no224_bindings == 0 {
        g_no224_bindings = noodle_alloc(NO224_MAX_CTES * 40)
    }
    if g_no224_bindings == 0 { return 0 - 1 }
    if g_no224_count >= NO224_MAX_CTES { return 0 - 1 }
    let slot: int64 = g_no224_count
    let base: int64 = g_no224_bindings + slot * 40
    ndb_arr_set(base as *int64, 0, naamp as int64)
    ndb_arr_set(base as *int64, 1, name_len)
    ndb_arr_set(base as *int64, 2, subp as int64)
    ndb_arr_set(base as *int64, 3, 0)
    ndb_arr_set(base as *int64, 4, recursive)
    g_no224_count = g_no224_count + 1
    return slot
}

// Zoek binding op exacte naam. Retourneert slot of -1.
// intern: pre-bind voor recursive CTE — sub=NULL, recursive=1.
fn no224_bind_pre(name: *int8, name_len: int64) -> int64 {
    let naamp: *int8 = name
    if g_no224_bindings == 0 {
        g_no224_bindings = noodle_alloc(NO224_MAX_CTES * 40)
    }
    if g_no224_bindings == 0 { return 0 - 1 }
    if g_no224_count >= NO224_MAX_CTES { return 0 - 1 }
    let slot: int64 = g_no224_count
    let base: int64 = g_no224_bindings + slot * 40
    ndb_arr_set(base as *int64, 0, naamp as int64)
    ndb_arr_set(base as *int64, 1, name_len)
    ndb_arr_set(base as *int64, 2, 0)
    ndb_arr_set(base as *int64, 3, 0)
    ndb_arr_set(base as *int64, 4, 1)
    g_no224_count = g_no224_count + 1
    return slot
}

fn no224_lookup(name: *int8, name_len: int64) -> int64 {
    if g_no224_active == 0 { return 0 - 1 }
    if g_no224_bindings == 0 { return 0 - 1 }
    let i: int64 = 0
    while i < g_no224_count {
        let base: int64 = g_no224_bindings + i * 40
        let bn_len: int64 = ndb_arr_get(base as *int64, 1)
        if bn_len == name_len {
            if bn_len > 0 {
                if string_n_equals(ndb_arr_get(base as *int64, 0) as *int8, name, name_len) == 1 {
                    return i
                }
            }
        }
        i = i + 1
    }
    return 0 - 1
}

// Markeer binding als gebruikt in de outer query.
fn no224_mark_used(slot: int64) -> void {
    if slot < 0 { return }
    if g_no224_bindings == 0 { return }
    if slot >= g_no224_count { return }
    let base: int64 = g_no224_bindings + slot * 40
    ndb_arr_set(base as *int64, 3, 1)
}

// Alle bindingen loslaten (einde statement-parse).
fn no224_reset() -> void {
    g_no224_count = 0
    g_no224_active = 0
}
// intern: WITH-prefix binnen een subquery (IN/EXISTS/scalar-paren/
// ANY/ALL/derived). Extractie van de top-level WITH-bind-loop via
// no224_parse_bindings (zelfde functie als top-level) + scope-restore:
// outer-CTE's blijven zichtbaar, subquery-CTE's lekken niet naar
// buiten (PG-scope, orakel T9/T10 24sep).
fn noo1105_subquery_with(p: *SqlParser) -> *AstNode {
    // snapshot outer-state (herstel ná de body-parse: de body-FROM moet
    // de subquery-CTE's kunnen resoluten via no224_lookup)
    let s_cnt1105: int64 = g_no224_count
    sql_parser_advance(p)  // consume WITH (caller checkte reeds)
    // WITH RECURSIVE: policy-pariteit met top-level (NDB ondersteunt geen
    // fixpunt-semantiek) -> expliciet weigeren, zelfde tekst als top-level.
    if sql_parser_check_kw(p, KW_RECURSIVE) {
        sql_parser_set_error(p, "WITH RECURSIVE is not supported")
        return null_ptr()
    }
    g_no1105_rec = 0
    no224_parse_bindings(p)
    if p.error != 0 { return null_ptr() }
    // body moet SELECT of VALUES zijn (zelfde restrictie als top-level)
    let bt1105: *SqlToken = sql_parser_peek(p)
    if bt1105.token_type != TK_KEYWORD {
        sql_parser_set_error(p, "expected SELECT/VALUES after WITH in subquery")
        return null_ptr()
    }
    if bt1105.keyword_id != KW_SELECT && bt1105.keyword_id != KW_VALUES {
        sql_parser_set_error(p, "WITH is only supported before SELECT/VALUES in subquery")
        return null_ptr()
    }
    // intern-kern: g_no224_active aanzetten vóór binds ÉN body-parse —
    // no224_lookup weigert stilletjes bij active==0 (de body-FROM-val).
    // Snapshot zodat een geneste restore correct terugkeert.
    let s_act1105: int64 = g_no224_active
    g_no224_active = 1
    // Body parsen mét de subquery-binds actief (FROM v resolvet), set-ops
    // ketenen. De sluitende ')' matcht de CALLER (zelfde contract als
    // sql620_parse_subquery — FROM/JOIN/IN/EXISTS/scalar/ANY-sites doen
    // dat al in hun eigen flow).
    let body1105: *AstNode = sql620_parse_subquery(p)
    // scope-restore: subquery-CTE's lekken niet naar buiten (orakel T10);
    // active terug naar de outer-situatie (0 bij een plain statement).
    g_no224_count = s_cnt1105
    g_no645_inrec = 0
    g_no224_active = s_act1105
    if p.error != 0 {
        return null_ptr()
    }
    return body1105
}

let KW_RETURNING: int64 = 104 // intern: DML .. RETURNING was geen keyword -> clause stil gedropt, ORM-write-path kreeg 0 rijen
let KW_ANALYZE: int64 = 91    // intern JIT-5: EXPLAIN ANALYZE

// intern: AST_EXPLAIN node type
let AST_EXPLAIN: int64 = 120
// intern: AST_SEC node — security statement. Velden:
//   name/string_val = object-namen, children = kolom-lijst, op = perm/role,
//   int_val = SEC_OP_* sub-opcode. Zie sql_parse_sec.
let AST_SEC: int64 = 121
let KW_SUM: int64 = 49
let KW_AVG: int64 = 50
let KW_AS: int64 = 51
let KW_IF: int64 = 52
let KW_EXISTS: int64 = 53
let KW_CASE: int64 = 54
let KW_WHEN: int64 = 55
let KW_THEN: int64 = 56
let KW_ELSE: int64 = 57
let KW_INDEX: int64 = 58
let KW_END: int64 = 59
let KW_OFFSET: int64 = 65       // intern: OFFSET
let KW_CAST: int64 = 66          // intern: CAST(expr AS type)
let KW_CHECK: int64 = 67         // intern: CHECK constraint
let KW_FOREIGN: int64 = 68       // intern: FOREIGN KEY
let KW_REFERENCES: int64 = 69    // intern: REFERENCES
let KW_CASCADE: int64 = 70       // intern: ON DELETE CASCADE
let KW_OF: int64 = 91            // intern: AS OF (time-travel)
let KW_TYPE: int64 = 92          // intern: ALTER TABLE ... TYPE (schema evolution)
let KW_TENSOR: int64 = 93        // intern: TENSOR(d1,...,dN) type
let KW_SEC: int64 = 94          // intern: SEC statement prefix
let KW_TRUE: int64 = 95         // intern: boolean literals (waren identifiers
let KW_FALSE: int64 = 96        //   -> column-refs -> null-table SEGV)
let KW_OUTER: int64 = 97        // intern: FULL/RIGHT OUTER JOIN (was géén
let KW_FULL: int64 = 98         //   keyword -> join stil gedropt + trailing
let KW_RIGHT: int64 = 99        //   garbage genegeerd = verkeerde data)
let KW_ILIKE: int64 = 100       // intern: ILIKE was géén keyword -> predicaat
                                //   parse'de stil niet -> elke ILIKE matchte
                                //   ALLE rijen (live :5433 defect)
let KW_FILTER: int64 = 101      // intern: agg FILTER (WHERE ..) was géén
                                // keyword -> tokenizer maakte TK_IDENTIFIER
                                // ervan -> intern impliciete-alias code
                                // consumeerde "FILTER" als alias van count(*)
                                // en "(" derailleerde de query stil naar 0.
let KW_ANY: int64 = 102         // intern: quantified comparison (= ANY(...)).
                                //   Was géén keyword -> ANY( parse'de als
                                //   functie-aanroep met rommel-args ->
                                //   misleidende 42703 column-error (ORM:
                                //   psycopg2/Django .filter(id__in=[...])
                                //   zenden standaard = ANY(%s))
                                //   NB: 102 i.p.v. 101 — 101 is KW_FILTER
                                //   (intern, testserver-lijn); geen collision.

let KW_CROSS: int64 = 103      // intern: CROSS JOIN was géén keyword ->
                                //   "FROM t1 a CROSS JOIN t2 b" stopte de
                                //   join-parse stil (trailing tokens werden
                                //   genegeerd) -> enkele scan i.p.v. cartesian
                                //   (count 8 i.p.v. 96, live :5433). Zelfde
                                //   stil-verkeerd-data-familie als intern
                                //   (FULL/RIGHT) en intern (ILIKE).

// intern: SIMILAR TO was géén keyword -> "x SIMILAR TO 'p'" parse'de als
//   kale x met trailing garbage (intern trailing-token-check geeft nu
//   42601, oude libs negeerden het stil). PG: SIMILAR TO is een regex-
//   predicaat met SQL-achtig patroon (% _ en POSIX-classes binnen [...]).
let KW_SIMILAR: int64 = 105

// intern: USING was géén keyword -> tokenizer maakte TK_IDENTIFIER ->
// de join-alias-parse at "USING" op als alias, "(id)" bleef als trailing
// garbage, join_on bleef null -> volledig cartesian product (96 i.p.v. 8
// rijen, live :5433). Zelfde stil-drop-familie als Bug #39 (PRIMARY),
// intern (ILIKE), intern (FULL/RIGHT).
let KW_USING: int64 = 106

// intern: BETWEEN SYMMETRIC was géén keyword -> tokenizer maakte er
// TK_IDENTIFIER van -> 42601 parse error op geldige PG-syntax (ORM
// between() met omgekeerde grenzen, BI-templates). Zelfde stil-drop-
// familie als intern (USING), intern (ILIKE), Bug #39 (PRIMARY).
let KW_SYMMETRIC: int64 = 113

// intern/intern: aggregate-pariteit — nieuwe agg-keywords. Nummers
// 115-122 (net boven KW_ASYMMETRIC 114); de window-range 81..87 wordt
// NIET aangeraakt (parser checkt node.op >= 84 voor LAG/LEAD-args).
let KW_STDDEV: int64 = 115
let KW_VARIANCE: int64 = 116
let KW_STDDEV_POP: int64 = 117
let KW_VAR_POP: int64 = 118
let KW_STDDEV_SAMP: int64 = 119
let KW_VAR_SAMP: int64 = 120
let KW_BOOL_AND: int64 = 121
let KW_BOOL_OR: int64 = 122
let KW_EVERY: int64 = 123
let KW_STRING_AGG: int64 = 124
// intern: array_agg + WITHIN GROUP ordered-set aggregates (PG-pariteit).
let KW_ARRAY_AGG: int64 = 125        // array_agg(expr [DISTINCT]) -> text[]
let KW_PERCENTILE_CONT: int64 = 126  // percentile_cont(f) WITHIN GROUP (ORDER BY x) -> float8
let KW_PERCENTILE_DISC: int64 = 127  // percentile_disc(f) WITHIN GROUP (ORDER BY x) -> element
let KW_MODE: int64 = 128             // mode() WITHIN GROUP (ORDER BY x) -> element
let KW_WITHIN: int64 = 129           // WITHIN GROUP-clause prefix
// intern: hypothese-vormen rank(x)/dense_rank(x)/percent_rank(x)/
// cume_dist(x) WITHIN GROUP (ordered-set aggregates). Id's 148-151
// (82/83/89/90 zijn de window-opcodes, geen overlap).
let KW_HYP_RANK: int64 = 148
let KW_HYP_DENSE_RANK: int64 = 149
let KW_HYP_PERCENT_RANK: int64 = 150
let KW_HYP_CUME_DIST: int64 = 151
// intern: json_agg(expr) — JSON-aggregaat (PG-pariteit; render [1,2]).
let KW_JSON_AGG: int64 = 130          // json_agg(expr) -> json-array
let KW_JSONB_AGG: int64 = 137         // intern: jsonb_agg(expr) -> jsonb-array
let KW_DISCARD: int64 = 138          // intern: DISCARD ALL
let KW_LISTEN: int64 = 139           // intern: LISTEN <kanaal>
let KW_NOTIFY: int64 = 140           // intern: NOTIFY <kanaal>
// intern: correlatie/regressie-familie (twee args; Y = eerste arg,
// X = tweede arg, next-keten zoals string_agg-deler).
let KW_CORR: int64 = 141             // corr(Y, X) -> float8
let KW_COVAR_SAMP: int64 = 142       // covar_samp(Y, X) -> float8
let KW_COVAR_POP: int64 = 143        // covar_pop(Y, X) -> float8
let KW_REGR_SLOPE: int64 = 144       // regr_slope(Y, X) -> float8
let KW_REGR_INTERCEPT: int64 = 145   // regr_intercept(Y, X) -> float8
let KW_REGR_COUNT: int64 = 146       // regr_count(Y, X) -> bigint
let KW_REGR_R2: int64 = 147          // regr_r2(Y, X) -> float8
// intern: regr_-restfamilie (float8; orakel PG18.1 :54330 18sep).
let KW_REGR_AVGX: int64 = 152        // regr_avgx(Y, X) -> float8
let KW_REGR_AVGY: int64 = 153        // regr_avgy(Y, X) -> float8
let KW_REGR_SXX: int64 = 154         // regr_sxx(Y, X) -> float8
let KW_REGR_SYY: int64 = 155         // regr_syy(Y, X) -> float8
let KW_REGR_SXY: int64 = 156         // regr_sxy(Y, X) -> float8
// intern: NATURAL was géén keyword -> tokenizer las het als gewone
// identifier: bare "a NATURAL JOIN b" at NATURAL op als from-alias en
// de join werd een ON-loze inner join = STIL cartesian (96=8x12); met
// expliciete alias bleef NATURAL trailing -> 42601. Nu echt keyword.
let KW_NATURAL: int64 = 131
// intern: ON CONFLICT upsert (DO UPDATE / DO NOTHING / bare)
let KW_CONFLICT: int64 = 132
let KW_DO: int64 = 133
let KW_NOTHING: int64 = 134
let KW_EXCLUDED: int64 = 135
let KW_CONSTRAINT: int64 = 136
// intern: géén lexer-keyword maar een lexer-FLAG op TK_STRING-tokens
// (keyword_id-veld hergebruikt; TK_STRING draagt nooit een echt keyword).
// Betekent: body is AL ge-decodeerd door ndb865_decode_escapes (E''
// -literal) — de parser mag ''-collapsing NIET nogmaals draaien
// (anders wordt E'it''s' foutief dubbel-collapst).
let KW_ESC_LITERAL_865: int64 = 9001

// intern: statistische bivariate aggregates (PG float.c-familie).
// corr/covar_samp/covar_pop -> float8 (701); regr_* -> float8 behalve
// regr_count -> bigint (orakel PG18.1 :54330, 14sep).
let KW_CORR: int64 = 141             // corr(Y, X) -> float8
let KW_COVAR_SAMP: int64 = 142       // covar_samp(Y, X) -> float8
let KW_COVAR_POP: int64 = 143        // covar_pop(Y, X) -> float8
let KW_REGR_SLOPE: int64 = 144       // regr_slope(Y, X) -> float8
let KW_REGR_INTERCEPT: int64 = 145   // regr_intercept(Y, X) -> float8
let KW_REGR_COUNT: int64 = 146       // regr_count(Y, X) -> bigint
let KW_REGR_R2: int64 = 147          // regr_r2(Y, X) -> float8
// intern: regr_-restfamilie (float8; orakel PG18.1 :54330 18sep).
let KW_REGR_AVGX: int64 = 152        // regr_avgx(Y, X) -> float8
let KW_REGR_AVGY: int64 = 153        // regr_avgy(Y, X) -> float8
let KW_REGR_SXX: int64 = 154         // regr_sxx(Y, X) -> float8
let KW_REGR_SYY: int64 = 155         // regr_syy(Y, X) -> float8
let KW_REGR_SXY: int64 = 156         // regr_sxy(Y, X) -> float8

// intern: BETWEEN ASYMMETRIC — PG's expliciete default-vorm (gram.y
// opt_asymmetric). Oracle-bewijs 30aug: BETWEEN ASYMMETRIC 3 AND 1 = leeg
// (géén grenswissel), ASYMMETRIC 20000 AND 30000 == plain BETWEEN. NDB gaf
// 42601 "expected AND in BETWEEN". Zelfde familie als intern.
// NB: PG kent GEEN "NO SYMMETRIC"-vorm ( oracle: 42601 ) — NDB-afwijzing
// daarvan is pariteit, geen defect.
let KW_ASYMMETRIC: int64 = 114
// intern: matview-verdieping (vervolg intern). REFRESH krijgt wél
// keyword-status (top-level verb, dispatch op keyword_id); MATERIALIZED/
// CONCURRENTLY bewust NIET (peek-tekst in de parse-fns — intern-les:
// alleen syntactische woorden keyword-status, een kolom 'materialized'
// blijft dan een gewone identifier).
let KW_REFRESH: int64 = 157

// AST node types -- statements
let AST_SELECT: int64 = 100
let AST_INSERT: int64 = 101
let AST_UPDATE: int64 = 102
let AST_DELETE: int64 = 103
let AST_CREATE_TABLE: int64 = 104
let AST_DROP_TABLE: int64 = 105
let AST_PRAGMA: int64 = 106
let AST_BEGIN: int64 = 107
let AST_COMMIT: int64 = 108
let AST_ROLLBACK: int64 = 109
let AST_CREATE_INDEX: int64 = 110
let AST_DROP_INDEX: int64 = 111
let AST_ALTER_TABLE: int64 = 112    // intern: ALTER TABLE
let AST_UNION: int64 = 113          // internB: UNION/INTERSECT/EXCEPT
let AST_CREATE_VIEW: int64 = 114    // intern: CREATE VIEW
let AST_DROP_VIEW: int64 = 115      // intern: DROP VIEW
let AST_EXPR_WINDOW: int64 = 116    // intern: window function (func OVER (...))
let AST_CREATE_TRIGGER: int64 = 117 // intern: CREATE TRIGGER
let AST_DROP_TRIGGER: int64 = 118   // intern: DROP TRIGGER
// intern: VALUES als zelfstandig statement / rijenbron in FROM.
// 119 was het enige vrije nummer (tussen DROP_TRIGGER=118 en EXPLAIN=120).
let AST_VALUES: int64 = 119        // intern: standalone VALUES-rijen
let AST_GEN_SERIES: int64 = 122    // intern: generate_series rijenbron (FROM-vorm)
let AST_SAVEPOINT: int64 = 123     // intern: SAVEPOINT naam / RELEASE [SAVEPOINT] naam
let AST_RELEASE: int64 = 124       // intern: onderscheidt beide vormen in de executor
let AST_CREATE_ENUM842: int64 = 128 // intern: CREATE TYPE naam AS ENUM (...) (125=intern, 126/127 vrij maar gereserveerd voor 843/844)
let AST_DROP_TYPE977: int64 = 129  // intern: DROP TYPE [IF EXISTS] naam [CASCADE|RESTRICT]

// intern: ALTER TABLE action types
let ALTER_ADD_COLUMN: int64 = 1     // ADD COLUMN col TYPE
let ALTER_DROP_COLUMN: int64 = 2    // DROP COLUMN col
let ALTER_RENAME_COLUMN: int64 = 3  // RENAME COLUMN old TO new
let ALTER_RENAME_TABLE: int64 = 4   // intern: RENAME TO new_table
let ALTER_ALTER_TYPE: int64 = 5     // intern: ALTER COLUMN c TYPE T
let ALTER_ADD_CONSTRAINT: int64 = 6 // intern: ADD CONSTRAINT n UNIQUE (a,b)

// AST node types -- expressions
let AST_EXPR_COLUMN: int64 = 200
let AST_EXPR_INT: int64 = 201
let AST_EXPR_REAL: int64 = 202
let AST_EXPR_STRING: int64 = 203
let AST_EXPR_NULL: int64 = 204
let AST_EXPR_BINARY: int64 = 205
let AST_EXPR_AND: int64 = 206
let AST_EXPR_OR: int64 = 207
let AST_EXPR_NOT: int64 = 208
let AST_EXPR_IS_NULL: int64 = 209
let AST_EXPR_FUNCTION: int64 = 210
let AST_EXPR_STAR: int64 = 211
let AST_EXPR_PARAM: int64 = 212
let AST_EXPR_IN: int64 = 213
let AST_EXPR_BETWEEN: int64 = 214
let AST_EXPR_LIKE: int64 = 215
let AST_EXPR_CASE: int64 = 216    // intern: CASE WHEN ... THEN ... ELSE ... END
let AST_EXPR_CAST: int64 = 217  // intern: CAST(expr AS type)
let AST_EXPR_ATZONE849: int64 = 260  // intern: expr AT TIME ZONE 'zone'

let AST_EXPR_SUBQUERY: int64 = 218  // intern: (SELECT ...) scalar subquery
let AST_EXPR_BOOL: int64 = 219  // intern: TRUE/FALSE literal (int_val 1/0)
let AST_EXPR_ILIKE: int64 = 220 // intern: case-insensitief LIKE-predicaat
let AST_EXPR_INTERVAL: int64 = 221 // intern: interval-literal (int_val = seconden)
// intern: regex-predicaatnode voor ~ ~* !~ !~* en [NOT] SIMILAR TO.
//   node.op = operatorencode (TK_OP_REGEX_*); int_val = 1 bij de NOT-
//   varianten (spiegel van LIKE: op 0=positief / 1=negatie).
//   left = subject, right = patroon.
let AST_EXPR_REGEX: int64 = 222
// intern: [expr, ...]-array-literal (rechter-operand van #>/#>>).
// PITFALL-14-GEVAAR: deze const werd in run r1 GEBRUIKT maar NOOIT
// gedefinieerd -> resolveerde stil naar 0 (collisie met AST_SELECT) —
// de ARRAY-node had dan node_type 100 en viel in de executor door alle
// eval-branches heen. Nu expliciet gedefinieerd (volgend vrij nummer).
let AST_EXPR_ARRAY: int64 = 223
let AST_EXPR_ROW: int64 = 224    // intern: ROW(a,b)/kale (a,b) row-constructor
let AST_DISCARD: int64 = 261      // intern: DISCARD ALL (session reset, no-op)
let AST_LISTEN: int64 = 262       // intern: LISTEN <kanaal> (no-op ack)
let AST_NOTIFY: int64 = 263       // intern: NOTIFY <kanaal> (no-op ack)
// intern: CREATE MATERIALIZED VIEW — echte storage-tabel (kolommen uit
// de geparste sub-select) + __ndb_matviews-registry (ispopulated-flag).
let AST_CREATE_MATVIEW: int64 = 264
// intern: statische naam voor de overlaps-desugar (module-string, zelfde
// patroon als _NDB697_ArraySub_NAME — geen lexer-keyword, dus een kolom
// met de naam `overlaps` blijft een gewone identifier).

// Column definition for CREATE TABLE
let MAX_TOKENS: int64 = 128
// intern: dynamische bovengrens voor de gedeelde token-buffer. De oude
// vaste MAX_TOKENS=128 kapte multi-row INSERTs STIL af (t5x12 -> 11 rijen,
// incl. een partiële tuple die gewoon werd ingevoegd — dubbele corruptie).
// Buffer groeit nu in verdubbelingen; boven NDB_MAX_TOKENS_HARD volgt een
// expliciete parse-error ("SQL statement too long") i.p.v. stil verlies.
// intern: 65536 -> 2^21. Oude cap sneed multi-row INSERTs op 10922 rijen
// (2-kolom tuples = 6 tokens/rij + 4 header = exact 65536 op de grens).
// Pilot-claim "draaideval PostgreSQL": migratie-scripts sturen vaak
// INSERTs met tienduizenden rijen; PG accepteert die zonder morren.
// 2^21 tokens dekt ~350K 2-col rijen (~3.8MB SQL) met 64B/token = 128MB
// buffer in het slechtste geval (alleen bij daadwerkelijk zo'n statement
// gealloceerd, groeit in verdubbelingen). Boven de cap: nog steeds
// expliciete error + tabel blijft leeg (intern-semantiek).
let NDB_MAX_TOKENS_HARD: int64 = 2097152
let MAX_AST_CHILDREN: int64 = 32
let MAX_COL_DEFS: int64 = 128
let MAX_VALUES: int64 = 32
let MAX_NAME_LEN: int64 = 128

// Constraint bitmask (must match noodledb_sql.nc — NC use=extern doesn't share constants)
let CONSTR_NONE: int64 = 0
let CONSTR_PRIMARY_KEY: int64 = 1
let CONSTR_UNIQUE: int64 = 2
let CONSTR_NOT_NULL: int64 = 4
let CONSTR_AUTOINCREMENT: int64 = 8
let CONSTR_HAS_DEFAULT: int64 = 16
let CONSTR_CHECK: int64 = 32        // intern: CHECK constraint
let CONSTR_FOREIGN: int64 = 64      // intern: FOREIGN KEY constraint
// intern: dynamische/string DEFAULT-kinds in constraints-bits (layout
// blijft 72B; persist schrijft constraints als i64 → bits overleven reload).
let CONSTR_DEF_UUID: int64 = 128    // DEFAULT gen_random_uuid()
let CONSTR_DEF_NOW: int64 = 256     // DEFAULT now()/current_timestamp
let CONSTR_DEF_STR: int64 = 512     // default_val = string-ptr (column-owned)

// SQL types (must match noodledb_sql.nc)
let SQL_TYPE_INTEGER: int64 = 1
// intern: integer-breedte onthouden voor RowDescription-OIDs. De engine
// rekent intern overal met int64; 10 (INT2) en 11 (INT8) zijn presentatie-
// metadata (8/9 waren al bezet door TENSOR/…). Semantische checks gebruiken
// ndb_is_int_type() (1/10/11-familie), NOOIT meer == SQL_TYPE_INTEGER —
// anders vallen int2/int8-kolommen stil uit fast paths (intern-familie).
let SQL_TYPE_INT2: int64 = 10
let SQL_TYPE_INT8: int64 = 11

// intern: int-familie predikaat (1 INTEGER, 10 INT2, 11 INT8).
// Naam onderscheidt van de executor-variant (NC deelt geen symbolen).
fn ndb_sql_is_int_type(t: int64) -> int64 {
    if t == SQL_TYPE_INTEGER { return 1 }
    if t == SQL_TYPE_INT2 { return 1 }
    if t == SQL_TYPE_INT8 { return 1 }
    return 0
}
let SQL_TYPE_VECTOR:  int64 = 7  // intern r7 BUGFIX: was alleen cross-module gedefinieerd -> evalueerde naar 0 (pitfall 14), VECTOR-kolommen kregen type_id=0
let SQL_TYPE_TENSOR:  int64 = 8  // intern BUGFIX: zelfde pitfall-14 bug — TENSOR-kolommen kregen type_id=0
// intern-r2: de JSON-defs hieronder waren een DUPLICAAT van de defs op
// regel ~144 (zelfde waarden 24/25, NC staat her-declaratie toe, maar het
// suggereert een afwijkende waarde — verwijderd; één bron van waarheid).
// ========================================
// DATA STRUCTURES
// ========================================

type SqlToken = struct {
    token_type: int64,
    keyword_id: int64,
    text: *int8,
    text_len: int64,
    int_val: int64,
    real_val: float64,
    line: int64,
    col: int64,
}

type ColumnDef = struct {
    name: *int8,
    name_len: int64,
    type_id: int64,
    constraints: int64,
    default_val: int64,
    // intern: CHECK + FK constraint support (struct 40 -> 72 bytes)
    check_op: int64,          // operator token type (0=none, TK_OP_GE=22, etc.)
    check_val: int64,         // comparison value for CHECK
    fk_ref_table: *int8,      // referenced table name (null = no FK)
    fk_ref_table_len: int64,  // length of referenced table name
}

type AstNode = struct {
    node_type: int64,
    // name fields (table name, column name, function name)
    name: *int8,
    name_len: int64,
    // literal values
    int_val: int64,
    real_val: float64,
    string_val: *int8,
    string_val_len: int64,
    // operator
    op: int64,
    // expression children
    left: *AstNode,
    right: *AstNode,
    // list children (column list, value list, etc.)
    children: *AstNode,
    num_children: int64,
    // for column refs: table.column
    table_name: *int8,
    table_name_len: int64,
    // SELECT specific
    from_table: *int8,
    from_table_len: int64,
    where_expr: *AstNode,
    order_by: *OrderItem,
    num_order_by: int64,
    group_by: *AstNode,
    having_expr: *AstNode,
    limit_val: int64,
    has_limit: int64,
    is_distinct: int64,
    insert_mode: int64,  // 0=normal, 1=OR REPLACE, 2=OR IGNORE
    // CREATE TABLE specific
    col_defs: *ColumnDef,
    num_col_defs: int64,
    // JOIN
    join_table: *int8,
    join_table_len: int64,
    join_type: int64,  // 0=none, 1=inner, 2=left
    join_on: *AstNode,
    // intern: OFFSET support
    offset_val: int64,
    has_offset: int64,
    // intern: CASE WHEN ... THEN ... ELSE ... END
    // case_whens = list of WHEN condition nodes (children list)
    // case_thens = list of THEN value nodes (children list via right sibling chain)
    // node.left = ELSE value (or null)
    case_whens: *AstNode,   // array of WHEN condition AstNodes
    case_thens: *AstNode,   // array of THEN value AstNodes
    num_case_pairs: int64,  // number of WHEN/THEN pairs
    next: *AstNode,
    // intern: Window function ORDER BY column
    sort_col_name: *int8,
    sort_col_name_len: int64,
    sort_desc: int64,
    // intern: AS OF snapshot for time-travel queries
    asof_val: int64,
    has_asof: int64,
    // intern: FROM/JOIN tabel-aliassen (FROM users u / JOIN orders o).
    // Worden door de executor gematched in exec_lookup_col_value zodat
    // WHERE a.id = 1 ook werkt met alias i.p.v. alleen echte tabelnaam.
    from_alias: *int8,
    from_alias_len: int64,
    join_alias: *int8,
    join_alias_len: int64,
    // intern: LIKE/ILIKE ESCAPE-clause + backslash-default. like_escape_mode:
    // 0 = default backslash (PG-standaard), 1 = expliciete ESCAPE 'x',
    // 2 = ESCAPE '' (escaping volledig UIT), -1 = niet van toepassing.
    // (Op reeds gealloceerde nodes is 0 door de arena-init hieronder.)
    like_escape_char: *int8,
    like_escape_len: int64,
    like_escape_mode: int64,
    // intern: SELECT-item output alias (SELECT c0 AS x / SUM(c0) s).
    // Executor gebruikt dit als resultaat-kolomnaam i.p.v. "expr"/"SUM".
    item_alias: *int8,
    item_alias_len: int64,
    // intern: multi-tabel FROM (3+ tabellen). extra_tables = arena-array
    // (stride 2 int64's: [2k]=naam-ptr, [2k+1]=naam-len) voor tabellen na
    // de eerste twee. extra_aliases idem ([2k]=alias-ptr of 0, [2k+1]=len).
    // Slot 0 = from_table, slot 1 = join_table (bestaand); slots 2..n+1
    // komen hier. num_extra_tables = aantal (max 4, EXEC_MAX_EXTRA_TABLES).
    extra_tables: *int64,      // arena: naam-ptr/len paren
    extra_aliases: *int64,     // arena: alias-ptr/len paren
    num_extra_tables: int64,
    // intern: DML .. RETURNING-clausule (INSERT/UPDATE/DELETE).
    // returning_items = arena-array van output-item AstNodes (kolommen of
    // expressies, zelfde shape als SELECT-items incl. item_alias voor
    // "RETURNING expr AS naam"); num_returning = aantal items. 0 = geen
    // RETURNING (bestaand DML-gedrag: command-tag, geen resultset).
    returning_items: *AstNode,
    num_returning: int64,
    has_returning: int64,
    // intern: USING (a,b) join-clause. join_using_cols = arena-array
    // (stride 2: [2k]=naam-ptr, [2k+1]=naam-len), zelfde shape als
    // extra_tables (intern). num_join_using = aantal (max 16).
    // join_on bevat de gedesugarde equijoin (l.a=r.a AND l.b=r.b);
    // deze velden zijn metadata voor de SELECT *-kolommerge (PG: de
    // join-kolom verschijnt 1x in *).
    join_using_cols: *int64,
    num_join_using: int64,
    // intern: DISTINCT ON (expr, ...) — dedup-key expressies (pg top-1-
    // per-groep). don_exprs = arena-array van AstNodes (stride
    // _AST_NODE_BYTES); num_distinct_on = aantal (max 8). 0/null bij
    // plain DISTINCT en non-DISTINCT queries. Executor dedupt ná de
    // ORDER BY-sort op deze keys: eerste rij per key-vector wint.
    don_exprs: *AstNode,
    num_distinct_on: int64,
    // intern: FETCH FIRST/NEXT n ROWS WITH TIES (SQL:2008). 0 = geen TIES
    // (ONLY of geen FETCH), 1 = WITH TIES op de FETCH-clausule van dít
    // statement. Executor: ná de sort, peer-rijen van de laatste window-rij
    // (volgens de volledige ORDER BY-sleutel) meenemen.
    limit_with_ties: int64,
    // intern: FOR [NO KEY] UPDATE / FOR [KEY] SHARE rij-locking clausule.
    // 0 = geen; laag nibble = strength (1=UPDATE, 2=SHARE, 3=NO KEY UPDATE,
    // 4=KEY SHARE); +16 = NOWAIT, +32 = SKIP LOCKED. Parser-only metadata:
    // de executor leest alleen de 0A000-guard hieronder; lock-semantiek
    // zelf leeft in de pg-wire laag (rij-tuple registry). OF-lijst wordt
    // niet als aparte velden bewaard: parse-checks hieronder verwerpen
    // geen OF-vorm (PG accepteert ze), executor negeert de restrictie.
    lock_mode: int64,
    // intern: GROUPING SETS / CUBE / ROLLUP. gs_masks = arena-array met
    // per grouping-set één int64 bitmask: bit i = universe-key i (de i-de
    // expressie in de group_by .next-chain) is ACTIEF in die set; bit 0 =
    // key geNULL-padding (PG: kolom NULL in de output + GROUPING()=1).
    // num_gsets = aantal sets; 0 = gewone GROUP BY (geen grouping-sets-
    // vorm gezien) -> executor-pad ongewijzigd.
    gs_masks: *int64,
    num_gsets: int64,
    // intern: TABLESAMPLE SYSTEM (pct) [REPEATABLE (seed)] — parser-only
    // metadata op de SELECT-node. tsamp_pct_x10000 = percentage × 10000
    // (int64, exact voor 2 decimalen; parser zet 'm uit token real_val of
    // int_val). 0 = geen TABLESAMPLE. tsamp_method: 1=SYSTEM, 2=BERNOULLI,
    // 0=onbekend (executor weigert luid). tsamp_seed + has_tsamp_seed:
    // REPEATABLE-waarde. Executor: ndb754_exec_tablesample materialiseert
    // een sample temp-tabel en leidt ast.from_table om (zelfde save/
    // restore-vorm als ndb_exec_derived_table).
    tsamp_pct_x10000: int64,
    tsamp_method: int64,
    tsamp_seed: int64,
    has_tsamp_seed: int64,
}

type OrderItem = struct {
    expr: *AstNode,
    is_desc: int64,
    // intern: NULLS FIRST/LAST per sort-key. 0 = default (ASC->NULLS LAST,
    // DESC->NULLS FIRST, PG-emulatie), 1 = NULLS FIRST, 2 = NULLS LAST.
    nulls_mode: int64,
}

// ========================================
// KEYWORD LOOKUP TABLE
// ========================================

// Keyword strings (lowercase for comparison)
// Returns keyword_id if str matches a keyword, else KW_NONE
// intern: f64-bits helper uit ndb_fast_stubs.c (intern ABI: doubles
// altijd als bits in int64). Expliciete extern — NC deelt geen symbolen
// tussen modules (Bug #43 / intern: stil-0 bij ontbrekende declaratie).
extern fn ndb_i64_to_f64(v: int64) -> int64

// intern: flat-slot store (fracties-array in case_thens-arena). Zelfde
// semantiek als executor ndb_flat_set: *(arr + idx*8) = val.
fn ndb593_flat_set(arr: *int64, idx: int64, val: int64) {
    let dst: int64 = arr as int64
    dst = dst + idx * 8
    let p: *int64 = dst as *int64
    p[0] = val
}

fn sql_keyword_lookup(s: *int8, len: int64): int64 {
    // All comparisons are case-insensitive on first char + length
    // SELECT
    if len == 6 {
        // intern: "listen" (len=6, L/l)
        if s[0] == 76 || s[0] == 108 {
            if sql_iequals_str(s, "listen", 6) { return KW_LISTEN }
        }
        // intern: "notify" (len=6, N/n)
        if s[0] == 78 || s[0] == 110 {
            if sql_iequals_str(s, "notify", 6) { return KW_NOTIFY }
        }

        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "select", len) { return KW_SELECT }
        }
        if s[0] == 70 || s[0] == 102 {  // F or f — intern
            if sql_iequals_str(s, "filter", len) { return KW_FILTER }
        }
        if s[0] == 85 || s[0] == 117 {  // U or u  (intern: was 87/119 = W/w, copy-paste bug)
            if sql_iequals_str(s, "update", len) { return KW_UPDATE }
        }
        if s[0] == 73 || s[0] == 105 {  // I or i
            if sql_iequals_str(s, "insert", len) { return KW_INSERT }
        }
        if s[0] == 80 || s[0] == 112 {  // P or p
            if sql_iequals_str(s, "pragma", len) { return KW_PRAGMA }
        }
        if s[0] == 67 || s[0] == 99 {  // C or c
            if sql_iequals_str(s, "create", len) { return KW_CREATE }
            if sql_iequals_str(s, "commit", len) { return KW_COMMIT }
        }
        if s[0] == 68 || s[0] == 100 {  // D or d
            if sql_iequals_str(s, "delete", len) { return KW_DELETE }
        }
        if s[0] == 87 || s[0] == 119 {  // W or w
            // intern: within (len=6) — WITHIN GROUP prefix
            if sql_iequals_str(s, "within", len) { return KW_WITHIN }
        }
    }
    if len == 5 {
        if s[0] == 87 || s[0] == 119 {  // W or w
            if sql_iequals_str(s, "where", len) { return KW_WHERE }
        }
        if s[0] == 73 || s[0] == 105 {  // I or i
            if sql_iequals_str(s, "inner", len) { return KW_INNER }
            if sql_iequals_str(s, "ilike", len) { return KW_ILIKE }  // intern
        }
        if s[0] == 79 || s[0] == 111 {  // O or o
            if sql_iequals_str(s, "order", len) { return KW_ORDER }
        }
        if s[0] == 82 || s[0] == 114 {  // R or r  // intern
            if sql_iequals_str(s, "right", len) { return KW_RIGHT }
        }
        if s[0] == 79 || s[0] == 111 {  // O or o  // intern
            if sql_iequals_str(s, "outer", len) { return KW_OUTER }
        }
        if s[0] == 67 || s[0] == 99 {  // C or c  // intern
            if sql_iequals_str(s, "cross", len) { return KW_CROSS }
        }
    }
    if len == 4 {
        if s[0] == 70 || s[0] == 102 {  // F or f
            if sql_iequals_str(s, "from", len) { return KW_FROM }
        }
        if s[0] == 70 || s[0] == 102 {  // F or f  // intern
            if sql_iequals_str(s, "full", len) { return KW_FULL }
        }
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "into", len) { return KW_INTO }
            if sql_iequals_str(s, "is", len) == 0 {}
            if sql_iequals_str(s, "is", len) { return KW_IS }
            if sql_iequals_str(s, "in", len) == 0 {}
        }
        if s[0] == 74 || s[0] == 106 {
            if sql_iequals_str(s, "join", len) { return KW_JOIN }
        }
        if s[0] == 76 || s[0] == 108 {
            if sql_iequals_str(s, "left", len) { return KW_LEFT }
            if sql_iequals_str(s, "like", len) { return KW_LIKE }
        }
        if s[0] == 84 || s[0] == 116 {
            if sql_iequals_str(s, "text", len) { return KW_TEXT }
            if sql_iequals_str(s, "type", len) { return KW_TYPE }  // intern
            if sql_iequals_str(s, "true", len) { return KW_TRUE }  // intern
        }
        if s[0] == 65 || s[0] == 97 {
            if sql_iequals_str(s, "asc", len) == 0 {}
            if sql_iequals_str(s, "auto", len) == 0 {}
        }
        if s[0] == 78 || s[0] == 110 {
            if sql_iequals_str(s, "null", len) { return KW_NULL }
        }
        if s[0] == 68 || s[0] == 100 {
            if sql_iequals_str(s, "drop", len) { return KW_DROP }
            if sql_iequals_str(s, "desc", len) { return KW_DESC }
        }
        if s[0] == 67 || s[0] == 99 {
            if sql_iequals_str(s, "case", len) { return KW_CASE }
            if sql_iequals_str(s, "cast", len) { return KW_CAST }  // intern
        }
        if s[0] == 87 || s[0] == 119 {
            if sql_iequals_str(s, "when", len) { return KW_WHEN }
            if sql_iequals_str(s, "with", len) { return KW_WITH }  // intern
        }
        if s[0] == 84 || s[0] == 116 {
            if sql_iequals_str(s, "then", len) { return KW_THEN }
        }
        if s[0] == 69 || s[0] == 101 {
            if sql_iequals_str(s, "else", len) { return KW_ELSE }
        }
        if s[0] == 69 || s[0] == 101 {
            if sql_iequals_str(s, "ends", len) == 0 {}
        }
        if s[0] == 77 || s[0] == 109 {  // M or m
            // intern: mode (len=4) — ordered-set aggregate
            if sql_iequals_str(s, "mode", len) { return KW_MODE }
        }
    }
    if len == 2 {
        if s[0] == 79 || s[0] == 111 {
            if sql_iequals_str(s, "or", len) { return KW_OR }
            if sql_iequals_str(s, "on", len) { return KW_ON }
            if sql_iequals_str(s, "of", len) { return KW_OF }
        }
        if s[0] == 100 || s[0] == 68 {
            // intern: DO — zat eerst per abuis in de O-gate (onbereikbaar)
            if sql_iequals_str(s, "do", len) { return KW_DO }
        }
        if s[0] == 65 || s[0] == 97 {
            if sql_iequals_str(s, "as", len) { return KW_AS }
        }
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "in", len) { return KW_IN }
            if sql_iequals_str(s, "is", len) { return KW_IS }
        }
        if s[0] == 66 || s[0] == 98 {
            if sql_iequals_str(s, "by", len) { return KW_BY }
        }
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "if", len) { return KW_IF }
        }
    }
    if len == 7 {
        // intern: "discard" (len=7, D/d)
        if s[0] == 68 || s[0] == 100 {
            if sql_iequals_str(s, "discard", 7) { return KW_DISCARD }
        }

        // intern: nothing
        if s[0] == 110 || s[0] == 78 {
            if sql_iequals_str(s, "nothing", len) { return KW_NOTHING }
        }
        // intern: "natural" (7 letters, n=78/N=110) — zie KW_NATURAL.
        if s[0] == 78 || s[0] == 110 {
            if sql_iequals_str(s, "natural", len) { return KW_NATURAL }
        }
        // intern: IS [NOT] DISTINCT FROM / IS UNKNOWN — NULL-veilige
        // vergelijking. NB: expres LAAG-prioriteit (na len==8): PG kent
        // geen reserved 'unknown'-identifier, maar "unknown" als literal
        // string-content of kolomnaam tussen quotes raakt deze lexer niet.
        if s[0] == 85 || s[0] == 117 {
            if sql_iequals_str(s, "unknown", len) { return KW_UNKNOWN }
        }
        // intern: bool_or (len=7) / var_pop (len=7)
        if s[0] == 66 || s[0] == 98 {  // B or b
            if sql_iequals_str(s, "bool_or", len) { return KW_BOOL_OR }
        }
        if s[0] == 86 || s[0] == 118 {  // V or v
            if sql_iequals_str(s, "var_pop", len) { return KW_VAR_POP }
        }
        // intern: regr_r2 (len=7, R/r)
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "regr_r2", len) { return KW_REGR_R2 }
        }
        // intern: "refresh" (len=7, R/r) — matview-top-level-verb
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "refresh", len) { return KW_REFRESH }
        }
    }
    if len == 8 {
        // intern: conflict (excluded = Gewone identifier — kwalificeert
        // als table_name in EXCLUDED.kol; exec_lookup_col_value matcht 'excluded')
        if s[0] == 99 || s[0] == 67 {
            if sql_iequals_str(s, "conflict", len) { return KW_CONFLICT }
        }
        // intern: variance (len=8) / var_samp (len=8) / bool_and (len=8)
        if s[0] == 86 || s[0] == 118 {  // V or v
            if sql_iequals_str(s, "variance", len) { return KW_VARIANCE }
            if sql_iequals_str(s, "var_samp", len) { return KW_VAR_SAMP }
        }
        // intern: json_agg (len=8, J=74/j=106)
        if s[0] == 74 || s[0] == 106 {  // J or j
            if sql_iequals_str(s, "json_agg", len) { return KW_JSON_AGG }
        }
        if s[0] == 66 || s[0] == 98 {  // B or b
            if sql_iequals_str(s, "bool_and", len) { return KW_BOOL_AND }
        }
    }
    if len == 6 {
        // intern: stddev (len=6)
        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "stddev", len) { return KW_STDDEV }
        }
    }
    if len == 5 {
        // intern: every (len=5)
        if s[0] == 69 || s[0] == 101 {  // E or e
            if sql_iequals_str(s, "every", len) { return KW_EVERY }
        }
    }
    if len == 10 {
        // intern: constraint
        if s[0] == 99 || s[0] == 67 {
            if sql_iequals_str(s, "constraint", len) { return KW_CONSTRAINT }
        }
        // intern: stddev_pop (len=10) / string_agg (len=10)
        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "stddev_pop", len) { return KW_STDDEV_POP }
            if sql_iequals_str(s, "string_agg", len) { return KW_STRING_AGG }
        }
        // intern: covar_samp (len=10, C/c)
        if s[0] == 67 || s[0] == 99 {  // C or c
            if sql_iequals_str(s, "covar_samp", len) { return KW_COVAR_SAMP }
        }
        // intern: regr_slope (len=10) / regr_count (len=10), R/r
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "regr_slope", len) { return KW_REGR_SLOPE }
            if sql_iequals_str(s, "regr_count", len) { return KW_REGR_COUNT }
        }
    }
    if len == 15 {
        // intern: percentile_cont / percentile_disc (len=15)
        if s[0] == 80 || s[0] == 112 {  // P or p
            if sql_iequals_str(s, "percentile_cont", len) { return KW_PERCENTILE_CONT }
            if sql_iequals_str(s, "percentile_disc", len) { return KW_PERCENTILE_DISC }
        }
    }
    if len == 11 {
        // intern: stddev_samp (len=11)
        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "stddev_samp", len) { return KW_STDDEV_SAMP }
        }
    }
    if len == 14 {
        // intern: regr_intercept (len=14, R/r)
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "regr_intercept", len) { return KW_REGR_INTERCEPT }
        }
    }
    if len == 3 {
        if s[0] == 83 || s[0] == 115 {
            if sql_iequals_str(s, "set", len) { return KW_SET }
            if sql_iequals_str(s, "sum", len) { return KW_SUM }
            // intern: "sec" — security statement prefix
            if sql_iequals_str(s, "sec", len) { return KW_SEC }
        }
        if s[0] == 65 || s[0] == 97 {
            if sql_iequals_str(s, "and", len) { return KW_AND }
            if sql_iequals_str(s, "asc", len) { return KW_ASC }
            if sql_iequals_str(s, "avg", len) { return KW_AVG }
            // intern: "add" (len=3)
            if sql_iequals_str(s, "add", len) { return KW_ADD }
            if sql_iequals_str(s, "all", len) { return KW_ALL }  // internB: UNION ALL
            if sql_iequals_str(s, "any", len) { return KW_ANY }  // intern: = ANY(...) quantified comparison
        }
        if s[0] == 75 || s[0] == 107 {
            if sql_iequals_str(s, "key", len) { return KW_KEY }
        }
        if s[0] == 78 || s[0] == 110 {
            if sql_iequals_str(s, "not", len) { return KW_NOT }
        }
        if s[0] == 77 || s[0] == 109 {
            if sql_iequals_str(s, "max", len) { return KW_MAX }
            if sql_iequals_str(s, "min", len) { return KW_MIN }
        }
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "in", len) == 0 {}
        }
        if s[0] == 69 || s[0] == 101 {
            if sql_iequals_str(s, "end", len) { return KW_END }
        }
    }
    if len == 2 {
        // intern: "to" (len=2)
        if s[0] == 84 || s[0] == 116 {
            if sql_iequals_str(s, "to", len) { return KW_TO }
        }
    }
    if len == 4 {
        // intern: corr (len=4, C/c)
        if s[0] == 67 || s[0] == 99 {  // C or c
            if sql_iequals_str(s, "corr", len) { return KW_CORR }
        }
        // intern: "view" (len=4)
        if s[0] == 86 || s[0] == 118 {  // V or v
            if sql_iequals_str(s, "view", len) { return KW_VIEW }
        }
        // intern: "over" (len=4)
        if s[0] == 79 || s[0] == 111 {  // O or o
            if sql_iequals_str(s, "over", len) { return KW_OVER }
        }
        // intern: "rank" (len=4)
        if s[0] == 82 || s[0] == 114 {  // R or r
            // intern: rank als ordered-set hypothese-keyword; de
            // window-vorm rank() OVER wordt bij de OVER-clausule
            // terug-gemapt naar window-opcode 82.
            if sql_iequals_str(s, "rank", len) { return KW_HYP_RANK }
        }
        // intern-restklasse (677212cb): "some" (len=4) = PG-alias van ANY
        // (quantified comparison) — zelfde desugar-pad als = ANY(...).
        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "some", len) { return KW_ANY }
        }
    }
    if len == 5 {
        if s[0] == 87 || s[0] == 119 {  // W or w
            if sql_iequals_str(s, "where", len) { return KW_WHERE }
        }
        if s[0] == 84 || s[0] == 116 {
            if sql_iequals_str(s, "table", len) { return KW_TABLE }
        }
        if s[0] == 70 || s[0] == 102 {  // F or f — intern
            if sql_iequals_str(s, "false", len) { return KW_FALSE }
        }
        if s[0] == 86 || s[0] == 118 {
            if sql_iequals_str(s, "values", len) == 0 {}
        }
        if s[0] == 65 || s[0] == 97 {
            if sql_iequals_str(s, "alter", len) { return KW_ALTER }
        }
        if s[0] == 66 || s[0] == 98 {
            if sql_iequals_str(s, "begin", len) { return KW_BEGIN }
        }
        // intern: "check" (len=5)
        if s[0] == 67 || s[0] == 99 {
            if sql_iequals_str(s, "check", len) { return KW_CHECK }
        }
        // intern: "using" (len=5, U/u)
        if s[0] == 85 || s[0] == 117 {
            if sql_iequals_str(s, "using", len) { return KW_USING }
        }
    }
    if len == 5 {
        if s[0] == 76 || s[0] == 108 {
            if sql_iequals_str(s, "limit", len) { return KW_LIMIT }
        }
        if s[0] == 67 || s[0] == 99 {
            if sql_iequals_str(s, "count", len) { return KW_COUNT }
        }
        if s[0] == 71 || s[0] == 103 {
            if sql_iequals_str(s, "group", len) { return KW_GROUP }
        }
        if s[0] == 73 || s[0] == 105 {  // I or i
            if sql_iequals_str(s, "index", len) { return KW_INDEX }
        }
        if s[0] == 85 || s[0] == 117 {  // U or u — internB: UNION
            if sql_iequals_str(s, "union", len) { return KW_UNION }
        }
    }
    if len == 6 {
        if s[0] == 85 || s[0] == 117 {  // U or u
            if sql_iequals_str(s, "unique", len) { return KW_UNIQUE }
        }
        if s[0] == 86 || s[0] == 118 {  // V or v
            if sql_iequals_str(s, "values", len) { return KW_VALUES }
        }
        if s[0] == 69 || s[0] == 101 {  // E or e
            if sql_iequals_str(s, "exists", len) { return KW_EXISTS }
            if sql_iequals_str(s, "except", len) { return KW_EXCEPT }  // internB
        }
        if s[0] == 67 || s[0] == 99 {  // C or c
            if sql_iequals_str(s, "commit", len) { return KW_COMMIT }
            // intern: "column" (len=6)
            if sql_iequals_str(s, "column", len) { return KW_COLUMN }
        }
        if s[0] == 72 || s[0] == 104 {  // H or h
            if sql_iequals_str(s, "having", len) { return KW_HAVING }
        }
        if s[0] == 82 || s[0] == 114 {  // R or r
            // intern: "rename" (len=6)
            if sql_iequals_str(s, "rename", len) { return KW_RENAME }
        }
        if s[0] == 79 || s[0] == 111 {  // O or o — intern: "offset"
            if sql_iequals_str(s, "offset", len) { return KW_OFFSET }
        }
    }
    if len == 8 {
        if s[0] == 68 || s[0] == 100 {
            if sql_iequals_str(s, "distinct", len) { return KW_DISTINCT }
        }
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "rollback", len) { return KW_ROLLBACK }
            // intern: regr_sxx / regr_syy / regr_sxy (len=8, R/r)
            if sql_iequals_str(s, "regr_sxx", len) { return KW_REGR_SXX }
            if sql_iequals_str(s, "regr_syy", len) { return KW_REGR_SYY }
            if sql_iequals_str(s, "regr_sxy", len) { return KW_REGR_SXY }
        }
        if s[0] == 76 || s[0] == 108 {
            if sql_iequals_str(s, "like", len) == 0 {}
        }
    }
    if len == 9 {
        // intern: covar_pop (len=9, C/c)
        if s[0] == 67 || s[0] == 99 {  // C or c
            if sql_iequals_str(s, "covar_pop", len) { return KW_COVAR_POP }
            // intern: cume_dist (len=9, C/c)
            if sql_iequals_str(s, "cume_dist", len) { return KW_HYP_CUME_DIST }
        }
        // intern: jsonb_agg (len=9, J=74/j=106)
        if s[0] == 74 || s[0] == 106 {  // J or j
            if sql_iequals_str(s, "jsonb_agg", len) { return KW_JSONB_AGG }
        }
        // intern: array_agg (len=9)
        if s[0] == 65 || s[0] == 97 {  // A or a
            if sql_iequals_str(s, "array_agg", len) { return KW_ARRAY_AGG }
        }
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "integer", len) == 0 {}
            if sql_iequals_str(s, "intersect", len) { return KW_INTERSECT }  // internB
        }
        // intern: "partition" (len=9)
        if s[0] == 80 || s[0] == 112 {  // P or p
            if sql_iequals_str(s, "partition", len) { return KW_PARTITION }
        }
        // intern: "symmetric" (len=9, S=83/s=115) — BETWEEN SYMMETRIC.
        // Zat nergens -> identifier -> 42601. Moet in len==9 (NIET len==10).
        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "symmetric", len) { return KW_SYMMETRIC }
        }
        // intern: "returning" (len=9)
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "returning", len) { return KW_RETURNING }
            // intern: regr_avgx / regr_avgy (len=9, R/r)
            if sql_iequals_str(s, "regr_avgx", len) { return KW_REGR_AVGX }
            if sql_iequals_str(s, "regr_avgy", len) { return KW_REGR_AVGY }
            // intern: "recursive" (len=9) — zat eerst per abuis in de
            // len==10-tak (copy-pastefout: "references" is 10), waardoor
            // WITH RECURSIVE als CTE-naam "recursive" werd geparsen.
            if sql_iequals_str(s, "recursive", len) { return KW_RECURSIVE }
        }
        // intern: "savepoint" (len=9, S=83/s=115)
        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "savepoint", len) { return KW_SAVEPOINT }
        }
    }
    if len == 11 {
        if s[0] == 84 || s[0] == 116 {  // T or t
            if sql_iequals_str(s, "transaction", len) { return KW_TRANSACTION }
        }
        // intern: regr_slope (len=11, R=82/r=114)
        if s[0] == 82 || s[0] == 114 {
            if sql_iequals_str(s, "regr_slope", len) { return KW_REGR_SLOPE }
        }
        // NB: "asymmetric" is 10 letters — lookup staat in len==10 (intern
        // kopijfout-les: verkeerde len-sectie = stil NOOIT-match, intern-klasse).
    }
    // intern: SIMILAR (TO) keyword — was géén keyword.
    if len == 7 {
        if s[0] == 83 || s[0] == 115 {  // S or s
            if sql_iequals_str(s, "similar", len) { return KW_SIMILAR }
        }
    }
    if len == 7 {
        if s[0] == 66 || s[0] == 98 {
            if sql_iequals_str(s, "boolean", len) { return KW_BOOLEAN }
        }
    }
    if len == 4 {
        if s[0] == 82 || s[0] == 114 {
            if sql_iequals_str(s, "real", len) { return KW_REAL }
        }
        // intern: corr (len=4, C=67/c=99)
        if s[0] == 67 || s[0] == 99 {  // C or c
            if sql_iequals_str(s, "corr", len) { return KW_CORR }
        }
        if s[0] == 66 || s[0] == 98 {
            if sql_iequals_str(s, "blob", len) { return KW_BLOB }
        }
        if s[0] == 84 || s[0] == 116 {
            if sql_iequals_str(s, "text", len) { return KW_TEXT }
        }
    }
    if len == 7 {
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "integer", len) { return KW_INTEGER }
        }
    }
    if len == 13 {
        if s[0] == 65 || s[0] == 97 {
            if sql_iequals_str(s, "autoincrement", len) { return KW_AUTOINCREMENT }
        }
    }
    if len == 7 {
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "ignored", len) == 0 {}
        }
    }
    if len == 6 {
        if s[0] == 73 || s[0] == 105 {
            if sql_iequals_str(s, "ignore", len) { return KW_IGNORE }
        }
        // intern: "vector" (len=6, v=86 or V=118)
        if s[0] == 86 || s[0] == 118 {
            if sql_iequals_str(s, "vector", len) { return KW_VECTOR }
        }
        // intern: "tensor" (len=6, t=84 or T=116)
        if s[0] == 84 || s[0] == 116 {
            if sql_iequals_str(s, "tensor", len) { return KW_TENSOR }
        }
    }
    if len == 7 {
        if s[0] == 66 || s[0] == 98 {
            if sql_iequals_str(s, "between", len) { return KW_BETWEEN }
        }
        if s[0] == 80 || s[0] == 112 {  // P or p
            if sql_iequals_str(s, "primary", len) { return KW_PRIMARY }
        }
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "replace", len) { return KW_REPLACE }
        }
        if s[0] == 68 || s[0] == 100 {  // D or d
            if sql_iequals_str(s, "default", len) { return KW_DEFAULT }
        }
        // intern: "foreign" (len=7)
        if s[0] == 70 || s[0] == 102 {
            if sql_iequals_str(s, "foreign", len) { return KW_FOREIGN }
        }
        // intern: "cascade" (len=7)
        if s[0] == 67 || s[0] == 99 {
            if sql_iequals_str(s, "cascade", len) { return KW_CASCADE }
        }
    }
    if len == 6 {
        if s[0] == 86 || s[0] == 118 {
            if sql_iequals_str(s, "values", len) { return KW_VALUES }
        }
    }
    if len == 6 {
        if s[0] == 69 || s[0] == 101 {
            if sql_iequals_str(s, "exists", len) { return KW_EXISTS }
        }
    }
    // intern: "references" (len=10)
    if len == 10 {
        if s[0] == 82 || s[0] == 114 {
            if sql_iequals_str(s, "references", len) { return KW_REFERENCES }
            if sql_iequals_str(s, "row_number", len) { return KW_ROW_NUMBER }
        }
        // intern: "asymmetric" (len=10, A=65/a=97) — BETWEEN ASYMMETRIC,
        // PG's expliciete default-vorm (opt_asymmetric in gram.y).
        // EERSTE poging stond per kopijfout in len==11 (intern-klasse):
        // sql_iequals_str(s,"asymmetric",11) matcht nooit.
        if s[0] == 65 || s[0] == 97 {  // A or a
            if sql_iequals_str(s, "asymmetric", len) { return KW_ASYMMETRIC }
        }
        // intern: dense_rank (len=10, D/d)
        if s[0] == 68 || s[0] == 100 {
            if sql_iequals_str(s, "dense_rank", len) { return KW_HYP_DENSE_RANK }
        }
    }
    // intern: percent_rank (len=12, P/p)
    if len == 12 {
        if s[0] == 80 || s[0] == 112 {
            if sql_iequals_str(s, "percent_rank", len) { return KW_HYP_PERCENT_RANK }
        }
    }

    // intern: trigger keywords
    if len == 7 {
        if s[0] == 84 || s[0] == 116 {  // T or t
            if sql_iequals_str(s, "trigger", len) { return KW_TRIGGER }
        }
    }
    if len == 6 {
        if s[0] == 66 || s[0] == 98 {  // B or b
            if sql_iequals_str(s, "before", len) { return KW_BEFORE }
        }
    }
    if len == 5 {
        if s[0] == 65 || s[0] == 97 {  // A or a
            if sql_iequals_str(s, "after", len) { return KW_AFTER }
        }
    }
    if len == 4 {
        if s[0] == 69 || s[0] == 101 {  // E or e
            if sql_iequals_str(s, "each", len) { return KW_EACH }
        }
    }
    if len == 3 {
        // intern fix-3: "for" hoort hier (len==3) — stond per kopij-fout
        // in het len==5-blok, waar sql_iequals_str(s,"for",5) NOOIT kan
        // matchen. KW_FOR werd dus nooit toegekend; FOR bleef IDENTIFIER
        // en elke FOR-clause viel door naar trailing-token 42601.
        if s[0] == 70 || s[0] == 102 {  // F or f
            if sql_iequals_str(s, "for", len) { return KW_FOR }
        }
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "row", len) { return KW_ROW }
        }
    }

    // intern: "explain" (len=7)
    if len == 7 {
        if s[0] == 69 || s[0] == 101 {  // E or e
            if sql_iequals_str(s, "explain", len) { return KW_EXPLAIN }
        }
        if s[0] == 65 || s[0] == 97 {  // A or a
            if sql_iequals_str(s, "analyze", len) { return KW_ANALYZE }
        }
        // intern: "release" (len=7, R=82/r=114)
        if s[0] == 82 || s[0] == 114 {  // R or r
            if sql_iequals_str(s, "release", len) { return KW_RELEASE }
        }
    }

    return KW_NONE
}

// intern: interval-literal -> seconden. Ondersteunt PG's formaat:
// "1 hour", "2 days 3 hours", "-30 minutes", "1.5 hours" (fraction op
// kleinste unit), units: second(s)/minute(s)/hour(s)/day(s)/week(s)/
// month(s)/year(s). intern: maand/jaar zijn KALENDER-units — de
// intern: tijd-component (sec/min/hour-units + sub-dag-fracties)
// apart bijgehouden voor to_char(interval,..) — gehele dag/week/maand/
// jaar-units zitten hier NIET in (orakel: '1 week' HH24='00',
// '25 hours' HH24='25'). Lekt via g_iv_time_secs naar de caller.
let g_iv_time_secs: int64 = 0
// intern: usec-component van de tijd-component (teken = tsecs-teken).
let g_iv_time_usec: int64 = 0

// maand-component lekt via g_iv_month_total naar de caller; de return
// bevat alléén tijd-gebaseerde seconden (+ maand-fractie als 30d-dagen,
// jaar-fractie als afgeronde maanden, PG-pariteit). Return -1 = ongeldig.
// Allocation-vrij, vlak (Bug #46).
// intern: side-channel maand-teller (0 = geen maand-component).
let g_iv_month_total: int64 = 0
// intern: error-vlag side-channel — de -1-retour is ambigu met de
// LEGALE waarde -1 seconde ('-1 seconds'); callers die onderscheid
// nodig hebben lezen deze vlag (1 = parse-fout).
let g_iv_parse_error: int64 = 0
pub fn sql_parse_interval_secs(s: *int8, len: int64): int64 {
    if s == null_ptr() as *int8 { g_iv_parse_error = 1; return 0 - 1 }
    // intern: maand-teller als side-channel. Reset vóór elke parse;
    // caller (interval-literal-pad) leest hem direct ná de aanroep.
    // getester -1-retour kan hem niet meer vervuilen: reset gebeurt hier.
    g_iv_month_total = 0
    g_iv_time_secs = 0
    g_iv_time_usec = 0
    g_iv_parse_error = 0
    // intern: colon-vorm 'HH:MM:SS' / 'MM:SS' (interval-render van
    // ::interval-casts evalueert naar deze tekst). Side-channels 0.
    let csg886: int64 = 1
    let ci886: int64 = 0
    if len > 0 {
        let cc886: int64 = ndb_byte_get(s, 0)
        if cc886 == 45 { csg886 = 0 - 1 }
        if cc886 == 45 || cc886 == 43 { ci886 = 1 }
    }
    let ok886: int64 = 1
    let ncol886: int64 = 0
    let dot886: int64 = 0 - 1
    let j886: int64 = ci886
    while j886 < len {
        let ch886: int64 = ndb_byte_get(s, j886)
        if ch886 == 58 { ncol886 = ncol886 + 1 }
        if ch886 == 46 {
            if dot886 >= 0 { ok886 = 0 }
            if ncol886 == 0 { ok886 = 0 }
            if dot886 < 0 { dot886 = j886 }
        }
        if ch886 != 58 && ch886 != 46 {
            if ch886 < 48 || ch886 > 57 { ok886 = 0 }
        }
        j886 = j886 + 1
    }
    if ok886 == 1 && (ncol886 == 1 || ncol886 == 2) {
        let g0_886: int64 = 0
        let g1_886: int64 = 0
        let g2_886: int64 = 0
        let groups886: int64 = 0
        let acc886: int64 = 0
        let k886: int64 = ci886
        while k886 <= len {
            let d886: int64 = -1
            if k886 < len { d886 = ndb_byte_get(s, k886) }
            if k886 == len || d886 == 58 {
                if groups886 == 0 { g0_886 = acc886 }
                if groups886 == 1 { g1_886 = acc886 }
                if groups886 == 2 { g2_886 = acc886 }
                groups886 = groups886 + 1
                acc886 = 0
                if k886 == len { break }
                k886 = k886 + 1
                continue
            }
            if d886 >= 48 && d886 <= 57 {
                acc886 = acc886 * 10 + (d886 - 48)
                k886 = k886 + 1
                continue
            }
            break
        }
        let fms886: int64 = 0
        if dot886 >= 0 {
            let fsc886: int64 = 100000
            let fj886: int64 = dot886 + 1
            let fseen886: int64 = 0
            let fnx886: int64 = 0
            let fany886: int64 = 0
            while fj886 < len {
                let fd886: int64 = ndb_byte_get(s, fj886)
                if fd886 < 48 || fd886 > 57 { break }
                // intern r4: registratie alléén bij nóg-niet-geconsumeerde
                // digit (scale was al 0 vóór dít teken) — de 6e digit zette
                // fsn in dezelfde iteratie ('.123456' -> 123457 bug).
                let consumed886: int64 = 0
                if fsc886 > 0 {
                    fms886 = fms886 + (fd886 - 48) * fsc886
                    fsc886 = fsc886 / 10
                    consumed886 = 1
                }
                if consumed886 == 0 {
                    if fseen886 == 0 {
                        fnx886 = fd886 - 48
                        fseen886 = 1
                    }
                    if fseen886 == 1 {
                        if fnx886 != fd886 - 48 { fany886 = 1 }
                    }
                }
                fj886 = fj886 + 1
            }
            if fseen886 == 1 {
                if fnx886 > 5 { fms886 = fms886 + 1 }
            }
            if fseen886 == 1 {
                if fnx886 == 5 {
                    if fany886 == 1 { fms886 = fms886 + 1 }
                    if fany886 == 0 {
                        if fms886 % 2 == 1 { fms886 = fms886 + 1 }
                    }
                }
            }
        }
        if groups886 == 2 && ncol886 == 1 {
            // intern: colon-vorm boekt de tijd-component (was early
            // return zonder g_iv_time_secs-booking -> HH24/MI/SS op
            // pure-tijd interval-literals gaf 00:00:00). r2: fms is
            // µs-schaal; usec na secs-carry (orakel 1.9999995s -> 2/0).
            g_iv_time_secs = csg886 * (g0_886 * 3600 + g1_886 * 60) + csg886 * fms886 / 1000000
            g_iv_time_usec = csg886 * (fms886 % 1000000)
            return g_iv_time_secs
        }
        if groups886 == 3 && ncol886 == 2 {
            // intern: idem HH:MM:SS[.f]-vorm (r2: µs-kring + carry).
            g_iv_time_secs = csg886 * (g0_886 * 3600 + g1_886 * 60 + g2_886) + csg886 * fms886 / 1000000
            g_iv_time_usec = csg886 * (fms886 % 1000000)
            return g_iv_time_secs
        }
    }
    let i: int64 = 0
    let total: int64 = 0
    let sign: int64 = 1
    // leading '-' (of '+')
    if len > 0 {
        let c0: int64 = ndb_byte_get(s, 0)
        if c0 == 45 { sign = 0 - 1 }
        if c0 == 45 || c0 == 43 { i = 1 }
    }
    let saw_any: int64 = 0
    // intern r4: leading '-/+' geldt alléén de EERSTE component (orakel
    // '-1 year 2 mon' -> mons -10; '-2 day 03:00' -> tijd +10800). Het
    // oude global *sign vermenigvuldigde álle componenten om.
    let pend1095: int64 = sign
    while i < len {
        // skip spaties
        while i < len {
            if ndb_byte_get(s, i) != 32 { break }
            i = i + 1
        }
        if i >= len { break }
        let c: int64 = ndb_byte_get(s, i)
        // intern/N6: per-component teken ('1 mon -30 days'): minteken
        // of plus vóór het getal van déze component. Eerste component
        // erft het leading-teken (pend1095), daarna reset naar +1.
        let csign: int64 = pend1095
        pend1095 = 1
        if c == 45 { csign = 0 - 1 }
        if c == 45 || c == 43 {
            i = i + 1
            while i < len {
                if ndb_byte_get(s, i) != 32 { break }
                i = i + 1
            }
            c = ndb_byte_get(s, i)
        }
        if c < 48 || c > 57 { return 0 - 1 }
        // getal (integer-deel)
        let num: int64 = 0
        while i < len {
            let d: int64 = ndb_byte_get(s, i)
            if d < 48 || d > 57 { break }
            num = num * 10 + (d - 48)
            i = i + 1
        }
        // fractioneel deel (.5) — µs-precisie (intern r2: 6 cijfers,
        // half-even op digit 7; orakel '1.1234567 s' US=123457).
        let frac_us: int64 = 0
        if i < len {
            if ndb_byte_get(s, i) == 46 {
                i = i + 1
                let scale: int64 = 100000
                let fseenW: int64 = 0
                let fnxW: int64 = 0
                let fanyW: int64 = 0
                while i < len {
                    let d2: int64 = ndb_byte_get(s, i)
                    if d2 < 48 || d2 > 57 { break }
                    let consumedW: int64 = 0
                    if scale > 0 {
                        frac_us = frac_us + (d2 - 48) * scale
                        scale = scale / 10
                        consumedW = 1
                    }
                    if consumedW == 0 {
                        if fseenW == 0 {
                            fnxW = d2 - 48
                            fseenW = 1
                        }
                        if fseenW == 1 {
                            if fnxW != d2 - 48 { fanyW = 1 }
                        }
                    }
                    i = i + 1
                }
                if fseenW == 1 {
                    if fnxW > 5 { frac_us = frac_us + 1 }
                }
                if fseenW == 1 {
                    if fnxW == 5 {
                        if fanyW == 1 { frac_us = frac_us + 1 }
                        if fanyW == 0 {
                            // intern r3: PG AdjustFractMicroseconds:
                            // f64-trunc + rest>0.5 => up. Exacte decimale
                            // tie => f64 ligt meestal net onder => DOWN.
                            // (f64-boven-tie-randgevallen gedocumenteerd
                            // als afwijking; orakel 23/24 ties = down.)
                        }
                    }
                }
            }
        }
        // intern r7-fix A: ká́le numerieke interval-waarde ('0', '5',
        // '1.5') = SECONDEN (PG 18.1: interval '5' -> 00:00:05; orakel
        // 24sep). Alleen wanneer het getal aan het einde van de input
        // staat en géén ':' of unit volgt — de ':'-tak hieronder en de
        // unit-tak hierboven bestaan al en blijven leidend. Bij i>=len
        // is er per definitie een geldig getal gelezen (r1897-guard),
        // dus altijd boeken ('0' heeft num=0 maar is legaal).
        if i >= len {
            g_iv_time_secs = g_iv_time_secs + csign * num + csign * frac_us / 1000000
            g_iv_time_usec = g_iv_time_usec + csign * (frac_us % 1000000)
            total = total + csign * num + csign * frac_us / 1000000
            saw_any = 1
            i = len
            // intern r7-fix A (vervolg): meteen de component-lus uit —
            // anders weigert de unit-tak hieronder alsnog (ulen<3 -> -1)
            // ondanks de boeking.
            continue
        }
        // intern-bijwerk (50721c6f): ':' direct ná het getal = tijd-groep
        // HH:MM[:SS[.f]] (num = uren) — PG: '3 days 01:02:03' is legaal.
        if i < len {
            if ndb_byte_get(s, i) == 58 {
                i = i + 1
                let mmn726: int64 = 0
                let mmd726: int64 = 0
                while i < len {
                    let dm726: int64 = ndb_byte_get(s, i)
                    if dm726 < 48 || dm726 > 57 { break }
                    mmn726 = mmn726 * 10 + (dm726 - 48)
                    mmd726 = mmd726 + 1
                    i = i + 1
                }
                if mmd726 == 0 { return 0 - 1 }
                let ssn726: int64 = 0
                if i < len {
                    if ndb_byte_get(s, i) == 58 {
                        i = i + 1
                        let ssd726: int64 = 0
                        while i < len {
                            let ds726: int64 = ndb_byte_get(s, i)
                            if ds726 < 48 || ds726 > 57 { break }
                            ssn726 = ssn726 * 10 + (ds726 - 48)
                            ssd726 = ssd726 + 1
                            i = i + 1
                        }
                        if ssd726 == 0 { return 0 - 1 }
                        if i < len {
                            if ndb_byte_get(s, i) == 46 {
                                i = i + 1
                                let fsc726: int64 = 100000
                                let fsn726: int64 = 0
                                let fnx726: int64 = 0
                                let fny726: int64 = 0
                                while i < len {
                                    let df726: int64 = ndb_byte_get(s, i)
                                    if df726 < 48 || df726 > 57 { break }
                                    let consumed726: int64 = 0
                                    if fsc726 > 0 {
                                        frac_us = frac_us + (df726 - 48) * fsc726
                                        fsc726 = fsc726 / 10
                                        consumed726 = 1
                                    }
                                    if consumed726 == 0 {
                                        if fsn726 == 0 {
                                            fnx726 = df726 - 48
                                            fsn726 = 1
                                        }
                                        if fsn726 == 1 {
                                            if fnx726 != df726 - 48 { fny726 = 1 }
                                        }
                                    }
                                    i = i + 1
                                }
                                if fsn726 == 1 {
                                    if fnx726 > 5 { frac_us = frac_us + 1 }
                                }
                                if fsn726 == 1 {
                                    if fnx726 == 5 {
                                        if fny726 == 1 { frac_us = frac_us + 1 }
                                        if fny726 == 0 {
                                            if frac_us % 2 == 1 { frac_us = frac_us + 1 }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                let tsec726: int64 = num * 3600 + mmn726 * 60 + ssn726
                total = total + csign * tsec726 + csign * frac_us / 1000000
                g_iv_time_secs = g_iv_time_secs + csign * tsec726 + csign * frac_us / 1000000
                g_iv_time_usec = g_iv_time_usec + csign * (frac_us % 1000000)
                saw_any = 1
                continue
            }
        }
        // skip spaties vóór unit
        while i < len {
            if ndb_byte_get(s, i) != 32 { break }
            i = i + 1
        }
        // unit-letters lezen (max 7: "seconds")
        let u0: int64 = 0
        let u1: int64 = 0
        let u2: int64 = 0
        let u3: int64 = 0
        let u4: int64 = 0
        let u5: int64 = 0
        let u6: int64 = 0
        let ulen: int64 = 0
        while i < len {
            let lc: int64 = ndb_byte_get(s, i)
            let is_lower: int64 = 0
            if lc >= 97 && lc <= 122 { is_lower = 1 }
            let is_upper: int64 = 0
            if lc >= 65 && lc <= 90 { is_upper = 1 }
            if is_lower == 0 && is_upper == 0 { break }
            if is_upper == 1 { lc = lc + 32 }
            if ulen == 0 { u0 = lc }
            if ulen == 1 { u1 = lc }
            if ulen == 2 { u2 = lc }
            if ulen == 3 { u3 = lc }
            if ulen == 4 { u4 = lc }
            if ulen == 5 { u5 = lc }
            if ulen == 6 { u6 = lc }
            ulen = ulen + 1
            i = i + 1
            if ulen >= 7 { break }
        }
        if ulen < 3 { return 0 - 1 }
        // unit -> seconden-multiplier (prefix-match: second/seconds etc.)
        // intern: maand/jaar zijn KALENDER-eenheden. int_val blijft het
        // SEC-equivalent voor compare/som/render (PG interval_cmp: maand
        // = 30 dagen, jaar = 12 maanden = 360d — vóór deze fix gebruikte
        // het jaar 365.25d, waardoor '1 year' = '365 days' vals-True was;
        // PG: False). De kalender-maand-component loopt via de side-channel
        // g_iv_month_total en wordt door de parser in string_val_len van
        // de INTERVAL-node gezet; alléén het ts±interval-pad gebruikt hem
        // (maand-eind-clamping). Fracties: maand-frac -> 30d-dagen (PG),
        // jaar-frac -> afgeronde maanden (orakel: '1.5 years'='1 year 6
        // mons', '0.3 years'='4 mons').
        let mult: int64 = 0
        // s..: second / seconds
        if u0 == 115 && u1 == 101 && u2 == 99 { mult = 1 }
        // mi..: minute / minutes
        if u0 == 109 && u1 == 105 && u2 == 110 { mult = 60 }
        // h..: hour / hours
        if u0 == 104 && u1 == 111 && u2 == 117 && u3 == 114 {
            mult = 3600
            // intern: uur-units tellen volledig mee in de tijd-component
            g_iv_time_secs = g_iv_time_secs + csign * num * 3600
        }
        // d..: day / days
        if u0 == 100 && u1 == 97 && u2 == 121 { mult = 86400 }
        // w..: week / weeks
        if u0 == 119 && u1 == 101 && u2 == 101 && u3 == 107 { mult = 604800 }
        // mo..: month / months (vóór minute-check hierboven geen conflict:
        // month = m-o, minute = m-i) — intern: 30d sec-equivalent (PG
        // interval_cmp-model) + kalender-boeking hieronder.
        if u0 == 109 && u1 == 111 { mult = 2592000 }
        // y..: year / years — intern: 12×30d (PG interval_cmp), was
        // 365.25d (vals '1 year'='365 days').
        if u0 == 121 && u1 == 101 && u2 == 97 && u3 == 114 { mult = 31104000 }
        if mult == 0 { return 0 - 1 }
        // intern: kalender-boeking. Maand: num maanden (fractie loopt
        // via de onderste 30d-frac-regel — PG: maand-fractie = dagen);
        // jaar: num*12 + jaar-fractie afgerond op hele maanden, en de
        // onderste frac-regel overslaan (geen dubbelboeking).
        let yfrac_done759: int64 = 0
        if u0 == 109 && u1 == 111 {
            g_iv_month_total = g_iv_month_total + csign * num
        }
        if u0 == 121 && u1 == 101 && u2 == 97 && u3 == 114 {
            g_iv_month_total = g_iv_month_total + csign * num * 12
            if frac_us != 0 {
                let mfrac759: int64 = ((frac_us * 12) + 500000) / 1000000
                g_iv_month_total = g_iv_month_total + csign * mfrac759
                // sec-equivalent meenemen (compare-pariteit)
                total = total + csign * mfrac759 * 2592000
                yfrac_done759 = 1
            }
        }
        total = total + csign * num * mult
        // fraction (ms-precisie) op de unit — intern: overslaan als
        // de jaar-tak de fractie al als afgeronde maanden boekte.
        if yfrac_done759 == 0 {
            total = total + csign * (frac_us * mult) / 1000000
            // intern: alleen sub-dag-units (sec/min/hour) en de
            // sub-dag-fracties van day/week horen in de tijd-component;
            // hele day/week/maand/jaar-bijdragen NIET (per-unit hierboven
            // geboekt waar van toepassing).
            if u0 == 115 && u1 == 101 && u2 == 99 {
                g_iv_time_secs = g_iv_time_secs + csign * num + csign * (frac_us * mult) / 1000000
                g_iv_time_usec = g_iv_time_usec + csign * ((frac_us * mult) % 1000000)
            }
            if u0 == 109 && u1 == 105 && u2 == 110 {
                g_iv_time_secs = g_iv_time_secs + csign * num * 60 + csign * (frac_us * mult) / 1000000
                g_iv_time_usec = g_iv_time_usec + csign * ((frac_us * mult) % 1000000)
            }
            // intern: uur-frac hoort in de tijd-component (orakel:
            // '1.5 hours'::text = '01:30:00'; uur-frac is altijd < 1 uur,
            // dus sub-dag — valt vóór deze fix stil weg omdat de hour-tak
            // hierboven alléén hele uren boekt).
            if u0 == 104 && u1 == 111 && u2 == 117 && u3 == 114 {
                g_iv_time_secs = g_iv_time_secs + csign * (frac_us * mult) / 1000000
                g_iv_time_usec = g_iv_time_usec + csign * ((frac_us * mult) % 1000000)
            }
            if u0 == 100 && u1 == 97 && u2 == 121 {
                // intern: day-frac — alléén het sub-dag-restant in de
                // tijd-component (orakel '1.5 days' DD HH24 = '01 12').
                g_iv_time_secs = g_iv_time_secs + csign * (((frac_us * mult) / 1000000) % 86400)
                g_iv_time_usec = g_iv_time_usec + csign * ((frac_us * mult) % 1000000)
            }
            // intern: week-frac kan ≥ 1 dag zijn (0.5 week = 3.5 d):
            // alléén het sub-dag-restant in de tijd-component; hele dagen
            // blijven via secs in de day-split (orakel: '1.5 weeks'::text =
            // '10 days 12:00:00', was '7 days 84:00:00').
            if u0 == 119 && u1 == 101 && u2 == 101 && u3 == 107 {
                let wkfrac716: int64 = (frac_us * mult) / 1000000
                g_iv_time_secs = g_iv_time_secs + csign * (wkfrac716 % 86400)
                g_iv_time_usec = g_iv_time_usec + csign * ((frac_us * mult) % 1000000)
            }
        }
        saw_any = 1
    }
    if saw_any == 0 { return 0 - 1 }
    // intern r4: géén global sign-vermenigvuldiging meer — het leading-
    // teken zit alléén in de eerste component (pend1095 hierboven).
    return total
}

// intern: executor-brug naar de intern maand-side-channel. De
// executor evalueert interval * / scalar op (mons, secs)-paar; een
// geneste tekst-operand ((x * iv) / k) her-parsed de render-tekst met
// sql_parse_interval_secs en leest daarna dít accessortje voor de
// maand-component. (NC-ABI: side-channel i.p.v. struct-return.)
// intern: usec-side-channel accessors (zelfde patroon als month_total).
pub fn sql_iv_time_secs_get(): int64 {
    return g_iv_time_secs
}

pub fn sql_iv_time_usec_get(): int64 {
    return g_iv_time_usec
}

pub fn sql_iv_parse_error_get(): int64 {
    return g_iv_parse_error
}

pub fn sql_iv_month_total_get(): int64 {
    return g_iv_month_total
}

// Case-insensitive compare of s against a literal keyword string
fn sql_iequals_str(s: *int8, kw: *int8, len: int64): int64 {
    let i: int64 = 0
    while i < len {
        let c1: int64 = s[i]
        let c2: int64 = kw[i]
        // uppercase to lowercase
        if c1 >= 65 && c1 <= 90 { c1 = c1 + 32 }
        if c2 >= 65 && c2 <= 90 { c2 = c2 + 32 }
        if c1 != c2 { return 0 }
        i = i + 1
    }
    return 1
}

// intern: gedeelde type-alias lookup voor identifier-based type namen.
// Returns SQL_TYPE_* (0 = geen match). Case-insensitive.
// Dekt de PG-compat type namen die geen NDB keywords zijn:
//   int, integer, int2, int4, int8, smallint, bigint  -> SQL_TYPE_INTEGER
//   float, double, real, float4, float8, double precision -> SQL_TYPE_REAL
//   varchar, text, char, character, character varying, string, clob -> SQL_TYPE_TEXT
//   boolean, bool -> SQL_TYPE_BOOLEAN
//   blob, bytea -> SQL_TYPE_BLOB
// VOORAF pakte "int4" (PG int4) als TEXT (intern dekte alleen int/integer),
// waarmee SUM/AVG/MIN/MAX op int4-kolommen pointer-garbage optelden en
// int4-literal WHERE nooit matchte.
fn sql_type_alias_lookup(s: *int8, len: int64): int64 {
    if len == 3 {
        if sql_iequals_str(s, "int", len) { return SQL_TYPE_INTEGER }
    }
    if len == 4 {
        // intern: int2/int4/int8 houden hun PG-breedte (OID 21/23/20 in
        // RowDescription). int4 = SQL_TYPE_INTEGER (PG int4 = "integer").
        if sql_iequals_str(s, "int2", len) { return SQL_TYPE_INT2 }
        if sql_iequals_str(s, "int4", len) { return SQL_TYPE_INTEGER }
        if sql_iequals_str(s, "int8", len) { return SQL_TYPE_INT8 }
        if sql_iequals_str(s, "bool", len) { return SQL_TYPE_BOOLEAN }
        if sql_iequals_str(s, "real", len) { return SQL_TYPE_FLOAT4 }  // intern: PG real = float4
        if sql_iequals_str(s, "text", len) { return SQL_TYPE_TEXT }
        if sql_iequals_str(s, "clob", len) { return SQL_TYPE_TEXT }
        // intern: char-familie (character bestond al); zelfde TEXT-
        // storage, typmod-enforcement zit in de CAST-evaluator.
        if sql_iequals_str(s, "char", len) { return SQL_TYPE_TEXT }
        if sql_iequals_str(s, "blob", len) { return SQL_TYPE_BLOB }
    }
    if len == 5 {
        if sql_iequals_str(s, "int16", len) { return SQL_TYPE_INTEGER }
        if sql_iequals_str(s, "int32", len) { return SQL_TYPE_INTEGER }
        if sql_iequals_str(s, "int64", len) { return SQL_TYPE_INTEGER }
        if sql_iequals_str(s, "float", len) { return SQL_TYPE_REAL }
        if sql_iequals_str(s, "bytea", len) { return SQL_TYPE_BLOB }
    }
    if len == 6 {
        if sql_iequals_str(s, "bigint", len) { return SQL_TYPE_INT8 }
        if sql_iequals_str(s, "double", len) { return SQL_TYPE_REAL }   // float8
        if sql_iequals_str(s, "float4", len) { return SQL_TYPE_FLOAT4 }  // intern
        if sql_iequals_str(s, "float8", len) { return SQL_TYPE_REAL }    // float8
    }
    if len == 7 {
        if sql_iequals_str(s, "integer", len) { return SQL_TYPE_INTEGER }
        if sql_iequals_str(s, "boolean", len) { return SQL_TYPE_BOOLEAN }
        if sql_iequals_str(s, "varchar", len) { return SQL_TYPE_TEXT }
        // intern/intern: NUMERIC/DECIMAL als eigen presentatie-type.
        // NDB rekent f64 (slot-formaat identiek aan REAL, intern), maar
        // de wire-OID is numeric (1700) — PG zendt voor x::numeric en
        // round(x::numeric, n) 1700 uit, niet 701. Voorheen mapte dit op
        // REAL (701): G1-G6-pariteit (round(stddev(..)::numeric, 4)).
        if sql_iequals_str(s, "numeric", len) { return SQL_TYPE_NUMERIC }
        if sql_iequals_str(s, "decimal", len) { return SQL_TYPE_NUMERIC }
    }
    if len == 8 {
        if sql_iequals_str(s, "smallint", len) { return SQL_TYPE_INT2 }
        // intern: interval als type-naam voor ::-cast/CAST (P7: '1 day
        // 2 hours'::interval gaf 42601 "expected type name after ::").
        if sql_iequals_str(s, "interval", len) { return SQL_TYPE_INTERVAL }
    }
    // intern: datum-type-namen voor ::-cast en CAST(expr AS type).
    // Geen kolom-storage-types (create_table normaliseert naar TEXT) —
    // presentatie-codes 14/15/16 (wire-OID 1082/1114/1083).
    if len == 4 {
        if sql_iequals_str(s, "date", len) { return SQL_TYPE_DATE }
        if sql_iequals_str(s, "time", len) { return SQL_TYPE_TIME }
    }
    if len == 2 {
        // intern: PG-kortvorm 'ts' als timestamp-type-naam (gebruikt in
        // de AT TIME ZONE-probes: `ts '2026-06-01 12:00:00' AT TIME ZONE
        // 'UTC'`); dag-typed literal bestaat ook via ::ts.
        if sql_iequals_str(s, "ts", len) { return SQL_TYPE_TIMESTAMP }
    }
    if len == 9 {
        if sql_iequals_str(s, "timestamp", len) { return SQL_TYPE_TIMESTAMP }
    }
    // intern-fix13: tsvector = 8 tekens, tsquery = 7 (kopijfout-les
    // intern/intern: verkeerde len-sectie = stil nooit-match; mijn
    // directe probe's "werkten" omdat sql_iequals_str bij expliciet
    // verkeerd meegestuurde len de NUL-byte mee vergeleek).
    if len == 8 {
        if sql_iequals_str(s, "tsvector", len) { return SQL_TYPE_TSVECTOR658 }
    }
    if len == 7 {
        if sql_iequals_str(s, "tsquery", len) { return SQL_TYPE_TSQUERY658 }
    }
    if len == 11 {
        // intern/P8: timestamptz behoudt zijn eigen presentatie-type 18
        // (tz-suffix render); voorheen mapte de alias op 15 (timestamp)
        // en stripte ndb569_normalize de offset in de render.
        if sql_iequals_str(s, "timestamptz", len) { return SQL_TYPE_TIMESTAMPTZ }
    }
    if len == 4 {
        // intern: uuid -> presentatie-type 41 (validatie + lowercase-
        // normalisatie in de executor via ndb871_uuid_io; 22P02 bij
        // ongeldige input). Kolom-paden (CREATE TABLE / ALTER, hierboven
        // en hieronder) vangen 41 af en slaan TEXT(2) op (intern).
        if sql_iequals_str(s, "uuid", len) { return SQL_TYPE_UUID871 }
    }
    // intern: json/jsonb als geregistreerde type-namen (::-cast,
    // CAST(expr AS type) én CREATE TABLE-kolommen). NDB bewaart de
    // JSON-onderdelen als TEXT; het presentatie-type stuurt de wire-OID
    // (114 resp. 3802, pg_wire NDB_TO_PG_OID).
    if len == 4 {
        if sql_iequals_str(s, "json", len) { return SQL_TYPE_JSON }
    }
    if len == 5 {
        if sql_iequals_str(s, "jsonb", len) { return SQL_TYPE_JSONB }
    }
    // intern: geo/geometry-familie als geregistreerde presentatie-types
    // (26=point, 27=line, 28=lseg, 29=box, 30=path, 31=polygon, 32=circle)
    // — zelfde tekst-presentatie-keuze als date (14) en json/jsonb (24/25):
    // NDB bewaart de canonieke PG-render-tekst, de wire-OID komt uit
    // pg_wire NDB_TO_PG_OID (600/601/601/603/602/604/718). Losse codes
    // i.p.v. hergebruik van TEXT: pg_typeof '::text'-render (ndb712),
    // ::geo-cast-acceptatie en geo-fn static-typing hebben ze nodig.
    if len == 5 {
        if sql_iequals_str(s, "point", len) { return SQL_TYPE_GEO_POINT740 }
    }
    if len == 4 {
        if sql_iequals_str(s, "line", len) { return SQL_TYPE_GEO_LINE740 }
        if sql_iequals_str(s, "lseg", len) { return SQL_TYPE_GEO_LSEG740 }
        if sql_iequals_str(s, "path", len) { return SQL_TYPE_GEO_PATH740 }
    }
    if len == 3 {
        if sql_iequals_str(s, "box", len) { return SQL_TYPE_GEO_BOX740 }
    }
    if len == 7 {
        if sql_iequals_str(s, "polygon", len) { return SQL_TYPE_GEO_POLYGON740 }
    }
    if len == 6 {
        if sql_iequals_str(s, "circle", len) { return SQL_TYPE_GEO_CIRCLE740 }
    }
    // intern: netwerk/geld-typenamen voor ::-cast/CAST (r266-sweep:
    // 4x 42601 "expected type name after ::"). Zelfde tekst-presentatie-
    // keuze als uuid (intern); money is int64-cents. "character" -> TEXT
    // (r319: ::character varying -> 42601; kale character is ook PG-legal).
    if len == 5 {
        if sql_iequals_str(s, "money", len) { return SQL_TYPE_MONEY669 }
    }
    if len == 9 {
        if sql_iequals_str(s, "character", len) { return SQL_TYPE_TEXT }
    }
    if len == 4 {
        if sql_iequals_str(s, "inet", len) { return SQL_TYPE_INET669 }
        if sql_iequals_str(s, "cidr", len) { return SQL_TYPE_CIDR669 }
    }
    if len == 7 {
        if sql_iequals_str(s, "macaddr", len) { return SQL_TYPE_MACADDR669 }
    }
    // intern: bit-familie als geregistreerde presentatie-types voor
    // ::-cast/CAST. Waarde blijft de kale bits-tekst ('101'); de wire
    // rendert identiek (orakel: B'101'::bit(3)::text = '101'). varbit
    // (9) / bit varying (13, met spatie — parser ziet kale identifiers,
    // dus alleen 'varbit' en 'bit' zelf) mappen op hetzelfde presentatie-
    // type 33; de typemod (bit(n)) wordt op de cast-route geskipt.
    if len == 3 {
        if sql_iequals_str(s, "bit", len) { return SQL_TYPE_BIT646 }
    }
    if len == 6 {
        if sql_iequals_str(s, "varbit", len) { return SQL_TYPE_BIT646 }
        // intern: bpchar = PG's interne naam voor char(n) (typreceive
        // bpcharin, OID 1042); dump- en inspectie-output gebruikt deze
        // vorm. Doel = TEXT; de typmod-afhandeling (char(n)-pad/
        // truncate, bare = char(1)) loopt via de is_char858-detectie
        // in de cast-parse-paden, die bpchar nu ook herkent.
        if sql_iequals_str(s, "bpchar", len) { return SQL_TYPE_TEXT }
    }
    return 0
}

// intern: SERIAL-familie lookup -> int-type (0 = geen serial). Aparte
// functie i.p.v. uitbreiden van sql_type_alias_lookup, omdat SERIAL naast
// het type óók constraint-bits zet (CONSTR_AUTOINCREMENT + CONSTR_NOT_NULL)
// — de alias-lookup geeft alleen een type door (CAST-sites mogen geen
// autoinc-bit krijgen). Voorheen was "serial" géén alias: het type-fallback
// in sql_parse_create_table maakte er STIL een TEXT-kolom van (r82-repro:
// id SERIAL -> OID 25, INSERT-zonder-id -> stille NULL-id, ORM-dag-1 break).
//   serial (6) -> SQL_TYPE_INTEGER (PG serial = int4)
//   serial2/serial4/serial8 (7) -> INT2/INTEGER/INT8 (PG breedtes)
//   bigserial (9) -> SQL_TYPE_INT8
//   smallserial (11) -> SQL_TYPE_INT2
pub fn sql_serial_type_lookup(s: *int8, len: int64): int64 {
    if len == 6 {
        if sql_iequals_str(s, "serial", len) { return SQL_TYPE_INTEGER }
    }
    if len == 7 {
        if sql_iequals_str(s, "serial2", len) { return SQL_TYPE_INT2 }
        if sql_iequals_str(s, "serial4", len) { return SQL_TYPE_INTEGER }
        if sql_iequals_str(s, "serial8", len) { return SQL_TYPE_INT8 }
    }
    if len == 9 {
        if sql_iequals_str(s, "bigserial", len) { return SQL_TYPE_INT8 }
    }
    if len == 11 {
        if sql_iequals_str(s, "smallserial", len) { return SQL_TYPE_INT2 }
    }
    return 0
}

// intern: herken "GENERATED (BY DEFAULT|ALWAYS) AS IDENTITY" als
// identifier-tekst (géén nieuwe keywords — "generated"/"identity" als
// kolomnaam moet blijven werken). Peek-only tot zeker: peek_n kijkt
// vooruit zonder de stream te muteren; bij een volledige match wordt
// het idioom in één keer geconsumeerd. Rollback-patroon (p.pos =
// save_pos) bestaat al in de parser (type-alias backtrack, r4249).
pub fn dtok_check_generated(p: *SqlParser) -> int64 {
    // token 0: "generated" (identifier, len 9)
    let t0: *SqlToken = sql_parser_peek(p)
    if t0.token_type != TK_IDENTIFIER { return 0 }
    if t0.text_len != 9 { return 0 }
    if sql_iequals_str(t0.text, "generated", 9) == 0 { return 0 }
    // token 1: BY of ALWAYS
    let t1: *SqlToken = sql_parser_peek_n(p, 1)
    let mode_len: int64 = 0
    if t1.token_type == TK_IDENTIFIER || t1.token_type == TK_KEYWORD {
        if t1.text_len == 2 {
            if sql_iequals_str(t1.text, "by", 2) == 1 { mode_len = 2 }
        }
        if t1.text_len == 6 {
            if sql_iequals_str(t1.text, "always", 6) == 1 { mode_len = 6 }
        }
    }
    if mode_len == 0 { return 0 }
    // token 2/3: BY DEFAULT -> AS op 3; ALWAYS -> AS op 2
    let as_idx: int64 = 2
    if mode_len == 2 {
        let td: *SqlToken = sql_parser_peek_n(p, 2)
        let ok_def: int64 = 0
        if td.token_type == TK_IDENTIFIER || td.token_type == TK_KEYWORD {
            if td.text_len == 7 {
                if sql_iequals_str(td.text, "default", 7) == 1 { ok_def = 1 }
            }
        }
        if ok_def == 0 { return 0 }
        as_idx = 3
    }
    // AS (keyword)
    let ta: *SqlToken = sql_parser_peek_n(p, as_idx)
    if ta.token_type != TK_KEYWORD { return 0 }
    if ta.keyword_id != KW_AS { return 0 }
    // IDENTITY (identifier, len 8)
    let ti: *SqlToken = sql_parser_peek_n(p, as_idx + 1)
    if ti.token_type != TK_IDENTIFIER { return 0 }
    if ti.text_len != 8 { return 0 }
    if sql_iequals_str(ti.text, "identity", 8) == 0 { return 0 }
    // Volledige match: consumeer "generated .. identity" (as_idx + 2 tokens)
    let n_eat: int64 = as_idx + 2
    let e: int64 = 0
    while e < n_eat {
        sql_parser_advance(p)
        e = e + 1
    }
    // optionele sequence-opts: (START WITH 1 INCREMENT BY 1 ...) — inhoud
    // irrelevant voor NDB (sequence-stap = altijd 1); paren consumeert.
    if sql_parser_match_tt(p, TK_LPAREN) {
        let depth: int64 = 1
        while depth > 0 && p.error == 0 {
            if sql_parser_check_tt(p, TK_RPAREN) == 1 {
                sql_parser_advance(p)
                depth = depth - 1
                continue
            }
            if p.pos >= p.num_tokens - 1 { break }
            sql_parser_advance(p)
        }
    }
    return 1
}


// ========================================
// TOKENIZER
// ========================================

// intern: byte-write in de parse-arena (stripped literal-copies). Module-
// scoped extern — NC deelt geen symbolen tussen modules (intern-les);
// eerder alléén function-lokaal gedeclareerd (regel ~10852).
extern fn ndb_byte_set(s: *int8, idx: int64, val: int64) -> void

// intern: junk-bericht van de scanner (bit-60-signaal). De tokenizer
// vult hem bij -2; de parse-caller kopieert hem naar
// _ndb_last_parse_error_msg vóór de intern-reset.
let _ndb860_junk_msg: *int8 = "no error"

fn sql_tokenize(source: *int8, source_len: int64, tokens: *SqlToken): int64 {
    // intern: cap = huidige capaciteit van de tokens-buffer (callers geven
    // een meegegroeide buffer). Retourneert -1 als de SQL niet volledig in
    // `cap` tokens past — caller moet de buffer laten groeien of een expliciete
    // error geven. Stil afkappen = stille dataverlies (bewezen: t5x12 -> 11
    // rijen waarvan de laatste tuple partiëel was ingevoegd).
    return sql_tokenize_capped(source, source_len, tokens, MAX_TOKENS)
}

fn sql_tokenize_capped(source: *int8, source_len: int64, tokens: *SqlToken, cap: int64) -> int64 {
    let pos: int64 = 0
    let num_tokens: int64 = 0
    let line: int64 = 1
    let truncated: int64 = 0

    while pos < source_len {
        if num_tokens >= cap {
            // intern: capaciteit vol maar SQL niet uitgeparse — meld, kap niet stil
            truncated = 1
            break
        }
        let ch: int64 = source[pos]

        // Skip whitespace
        if ch == 32 || ch == 9 || ch == 13 {
            pos = pos + 1
            continue
        }
        // Newline
        if ch == 10 {
            line = line + 1
            pos = pos + 1
            continue
        }
        // Line comment: -- ...
        if ch == 45 && pos + 1 < source_len {
            if source[pos + 1] == 45 {
                while pos < source_len && source[pos] != 10 {
                    pos = pos + 1
                }
                continue
            }
        }
        // Block comment: /* ... */
        if ch == 47 && pos + 1 < source_len {
            if source[pos + 1] == 42 {
                pos = pos + 2
                while pos + 1 < source_len {
                    if source[pos] == 42 && source[pos + 1] == 47 {
                        pos = pos + 2
                        break
                    }
                    if source[pos] == 10 { line = line + 1 }
                    pos = pos + 1
                }
                continue
            }
        }

        let tok: *SqlToken = tokens + num_tokens
        tok.line = line
        tok.col = pos
        tok.keyword_id = KW_NONE


        // intern fast-path: identifiers en nummers zijn de meest
        // frequente tokenklassen in OLTP-statementstromen (6+ per
        // INSERT). Eén range-check vóór de operator-if-keten;
        // semantisch identiek: identifier/nummer-bytes overlappen geen
        // enkele operator-byte. NB digit-only entry (zonder || ch==46):
        // een VOORLOPPENDE punt moet net als voorheen naar de single-char
        // TK_DOT-tak vallen — in de oude positie stond TK_DOT vóór deze
        // branch en was || ch==46 hier dode code; hieronder zou hij
        // levend worden en '.5' stil als REAL parsen i.p.v. DOT+INT.
        // Numbers: integer or real
        if (ch >= 48 && ch <= 57) {
            let start3: int64 = pos
            // intern: PG16+-literalvormen — radix-prefix (0x/0o/0b) en
            // digit-separators ('_') in int/real-literals. De oude scanner
            // atéén [0-9]+('.'[0-9]+)?: "0x1F" lexed als TK_INTEGER(0) +
            // identifier "x1F" (alias-kolom + stille waarde 0), "1_000_000"
            // als 1 + "_000_000" (factor-miljoen stil-tekort),
            // "3.14_159" als TK_REAL(3.14) + "_159". C-scanner bepaalt het
            // volledige numerieke prefix + radix (geneste loop/if in NC-
            // codegen bleek onbetrouwbaar voor scannen — zelfde les als
            // intern/598: complexe scan-logica in C).
            extern fn ndb860_scan_numeric(text_ptr: int64, text_len: int64) -> int64
            let noo860_pk: int64 = ndb860_scan_numeric(source + start3, source_len - start3)
            let noo860_junk: int64 = (noo860_pk >> 60) & 1
            if noo860_junk == 1 {
                // intern junk-signaal (bit 60): misvormde literal — PG
                // geeft hier "trailing junk after numeric literal" of
                // "invalid <radix> integer". -2 = harde parse-stop; de
                // parse-caller leest ndb860_last_junk_msg() voor de tekst.
                // NB bit-60 is positief — de value-check moet een bit-test
                // zijn, geen < 0 (1<<60 ≈ 1.15e18).
                extern fn ndb860_last_junk_msg() -> *int8
                _ndb860_junk_msg = ndb860_last_junk_msg()
                return -2
            }
            let noo860_olen: int64 = noo860_pk & 0xFFFFFFFF
            let noo860_radix: int64 = (noo860_pk >> 32) & 0xFF
            let noo860_isreal: int64 = (noo860_pk >> 40) & 1
            if noo860_pk != 0 && noo860_olen > 0 {
                pos = start3 + noo860_olen
                let numlen: int64 = noo860_olen
                if noo860_radix != 10 {
                    // radix-literal: integer via C-parser (prefix + '_'-skip
                    // + overflow-marker; hex/oct/binair hebben geen '.').
                    extern fn ndb860_parse_radix_int(text_ptr: int64, text_len: int64, radix: int64) -> int64
                    tok.token_type = TK_INTEGER
                    tok.int_val = ndb860_parse_radix_int(source + start3, numlen, noo860_radix)
                    tok.text = source + start3
                    tok.text_len = numlen
                    num_tokens = num_tokens + 1
                    continue
                }
                // decimaal met mogelijke '_' separators: parse op een
                // stripped arena-copy (zonder '_'); token-text blijft de
                // SOURCE-range (view-SQL-capture e.d. rekenen op source-
                // pointers, intern-notitie; kolomnaam voor kale literals
                // is "?column?"-routing, niet de text).
                let numlen3: int64 = numlen
                let has_us860: int64 = 0
                let pi860: int64 = 0
                while pi860 < numlen3 {
                    if source[start3 + pi860] == 95 { has_us860 = 1; pi860 = numlen3 }
                    pi860 = pi860 + 1
                }
                if has_us860 == 0 {
                    // snelpad: géén separators — is_real komt uit de
                    // scanner-bit (bit 40), identiek aan de lokale dot-scan
                    // maar zonder tweede loop.
                    if noo860_isreal == 1 {
                        tok.token_type = TK_REAL
                        extern fn ndb366_strtod_real(text_ptr: int64, text_len: int64) -> int64
                        tok.real_val = ndb366_strtod_real(source + start3, numlen3)
                    } else {
                        tok.token_type = TK_INTEGER
                        tok.int_val = sql_parse_int(source + start3, numlen3)
                    }
                } else {
                    // stripped copy in de parse-arena (levensduur = scope,
                    // zelfde als de AST die de literal-node draagt)
                    let dst860: int64 = ndb_arena_alloc(numlen3 + 1)
                    let wi860: int64 = 0
                    let ci860: int64 = 0
                    while ci860 < numlen3 {
                        let cc860: int64 = source[start3 + ci860]
                        if cc860 != 95 {
                            ndb_byte_set(dst860, wi860, cc860)
                            wi860 = wi860 + 1
                        }
                        ci860 = ci860 + 1
                    }
                    ndb_byte_set(dst860, wi860, 0)
                    let stripped_len: int64 = wi860
                    let is_real_us: int64 = 0
                    let ui860: int64 = 0
                    let stripped860: *int8 = dst860 as *int8
                    while ui860 < stripped_len {
                        // intern: e/E (exponent-vorm) typeert óók als
                        // REAL — de dot-only check maakte "1e1_0" tot
                        // INTEGER en sql_parse_int sloopte de 'e' eruit
                        // (waarde 110 i.p.v. 10000000000).
                        if stripped860[ui860] == 46 || stripped860[ui860] == 101
                            || stripped860[ui860] == 69 { is_real_us = 1; ui860 = stripped_len }
                        ui860 = ui860 + 1
                    }
                    if is_real_us == 1 {
                        tok.token_type = TK_REAL
                        extern fn ndb366_strtod_real(text_ptr: int64, text_len: int64) -> int64
                        tok.real_val = ndb366_strtod_real(stripped860, stripped_len)
                    } else {
                        tok.token_type = TK_INTEGER
                        tok.int_val = sql_parse_int(stripped860, stripped_len)
                    }
                }
                tok.text = source + start3
                tok.text_len = numlen3
                num_tokens = num_tokens + 1
                continue
            }
            // noo860_pk == 0: géén geldig numeriek prefix (junk-vorm zoals
            // voorkomen (ch is digit), maar vang netjes: behandel als
            // enkele digit via legacy-pad hieronder.
            let is_real: int64 = 0
            while pos < source_len {
                let nc: int64 = source[pos]
                if nc >= 48 && nc <= 57 {
                    pos = pos + 1
                    continue
                }
                if nc == 46 && is_real == 0 {
                    is_real = 1
                    pos = pos + 1
                    continue
                }
                break
            }
            let numlen: int64 = pos - start3
            if is_real {
                tok.token_type = TK_REAL
                extern fn ndb366_strtod_real(text_ptr: int64, text_len: int64) -> int64
                tok.real_val = ndb366_strtod_real(source + start3, numlen)
            } else {
                tok.token_type = TK_INTEGER
                tok.int_val = sql_parse_int(source + start3, numlen)
            }
            tok.text = source + start3
            tok.text_len = numlen
            num_tokens = num_tokens + 1
            continue
        }

        // intern: E'...'-escape-string (PG scan.l {xestr}): de lexer
        // scant de body backslash-aware (\' en \\ sluiten NIET) en
        // decodeert via de C-motor ndb865_decode_escapes (intern/
        // intern-les: complexe scan+decode in C, niet in NC-codegen).
        // Ongeldige escapes/UTF-8 -> -2 hard-parse-stop mét PG-tekst in
        // _ndb860_junk_msg-kanaal (zelfde contract als numerieke junk).
        // N''-literals vangen we hier NIET: die hebben geen escape-
        // processing en lexeinen al correct via de kale ''-tak hierboven;
        // de parser herkent het N+STRING-patroon (ndb865_try_national).
        if (ch == 69 || ch == 101) && pos + 1 < source_len {
            if source[pos + 1] == 39 {
                let estart: int64 = pos + 2
                let epos: int64 = estart
                let efound_close: int64 = 0
                while epos < source_len {
                    let ec: int64 = source[epos]
                    if ec == 92 {
                        // backslash: volgende byte hoort bij de escape —
                        // ook een ' (\' sluit niet). Aan het einde van de
                        // source betekent dit een unterminated literal.
                        epos = epos + 2
                        continue
                    }
                    if ec == 39 {
                        if epos + 1 < source_len && source[epos + 1] == 39 {
                            epos = epos + 2  // '' doubling
                            continue
                        }
                        efound_close = 1
                        break
                    }
                    if ec == 10 { line = line + 1 }
                    epos = epos + 1
                }
                if efound_close == 0 {
                    extern fn ndb865_unterm_msg(tail_ptr: int64, tail_len: int64) -> *int8
                    _ndb860_junk_msg = ndb865_unterm_msg(source + estart - 2, source_len - estart + 2)
                    return -2
                }
                // body = [estart, epos)
                extern fn ndb865_decode_escapes(body_ptr: int64, body_len: int64) -> int64
                let eret: int64 = ndb865_decode_escapes(source + estart, epos - estart)
                let ecode: int64 = eret & 255
                if ecode != 0 {
                    extern fn ndb865_last_msg() -> *int8
                    _ndb860_junk_msg = ndb865_last_msg()
                    return -2
                }
                let eolen: int64 = (eret >> 8) & 0xFFFFFFFF
                extern fn ndb865_out_ptr() -> int64
                let edec: int64 = ndb865_out_ptr()
                // intern-idioom: de C-motor decodeert in een STATIC
                // scratch-buffer — die wordt door de VOLGENDE E''-literal
                // in hetzelfde statement overschreven (pg_dump INSERTs
                // bevatten er tientallen). Directe arena-copy (de actieve
                // parse-scope; zelfde levensduur als identifier-folds en
                // de AST — cache/pop_capture dekt SELECTs).
                let abuf865: int64 = ndb_arena_alloc(eolen + 1)
                extern fn ndb_byte_get(s: *int8, idx: int64) -> int64
                let ci865: int64 = 0
                while ci865 < eolen {
                    ndb_byte_set(abuf865, ci865, ndb_byte_get(edec as *int8, ci865))
                    ci865 = ci865 + 1
                }
                ndb_byte_set(abuf865, eolen, 0)
                tok.token_type = TK_STRING
                tok.text = abuf865 as *int8
                tok.text_len = eolen
                tok.keyword_id = KW_ESC_LITERAL_865
                // intern: originele bronspan (E..closing quote) voor
                // exacte PG error-renders; int_val is voor TK_STRING
                // verder ongebruikt (integer-literal veld).
                tok.int_val = (source + estart - 2) as int64
                pos = epos + 1  // skip closing quote
                num_tokens = num_tokens + 1
                continue
            }
        }

        // Identifier or keyword: [a-zA-Z_] [a-zA-Z0-9_]*
        if (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || ch == 95 {
            let start4: int64 = pos
            while pos < source_len {
                let nc2: int64 = source[pos]
                if (nc2 >= 65 && nc2 <= 90) || (nc2 >= 97 && nc2 <= 122) {
                    pos = pos + 1
                    continue
                }
                if (nc2 >= 48 && nc2 <= 57) || nc2 == 95 {
                    pos = pos + 1
                    continue
                }
                break
            }
            let idlen: int64 = pos - start4
            // Check if keyword — EERST (case-insensitive lookup heeft géén
            // fold nodig; keywords behouden hun source-pointer: de view-SQL-
            // capture (NUL-scan vanaf eerste token na AS) en de trigger-body-
            // capture (pointer-diff body-start..END) rekenen op tokens die
            // in de SOURCE wijzen, en hun ankertokens zijn keywords).
            let kw_id: int64 = sql_keyword_lookup(source + start4, idlen)
            if kw_id != KW_NONE {
                tok.token_type = TK_KEYWORD
                tok.keyword_id = kw_id
                tok.text = source + start4
            } else {
                // intern: ongequote IDENTIFIER folden naar lowercase (PG
                // scan.l downcase_identity). Gequote identifiers ("Name")
                // blijven exact (die komen niet door deze branch). Fast path:
                // al-lowercase blijft zero-copy. Een identifier mét hoofdletter
                // krijgt een NUL-terminated arena-copy met gebogen bytes —
                // die leeft in de actieve parse-scope (ndb_sql_parse draait
                // binnen push/pop; view- en debug-callers idem), dus zelfde
                // levensduur als de AST die ernaar verwijst.
                let has_upper: int64 = 0
                let fi576: int64 = 0
                while fi576 < idlen {
                    let fc576: int64 = source[start4 + fi576]
                    if fc576 >= 65 && fc576 <= 90 {
                        has_upper = 1
                        fi576 = idlen
                    }
                    fi576 = fi576 + 1
                }
                if has_upper == 1 {
                    let dst576: int64 = ndb_arena_alloc(idlen + 1)
                    let ci576: int64 = 0
                    while ci576 < idlen {
                        let cc576: int64 = source[start4 + ci576]
                        if cc576 >= 65 && cc576 <= 90 {
                            cc576 = cc576 + 32
                        }
                        ndb_byte_set(dst576, ci576, cc576)
                        ci576 = ci576 + 1
                    }
                    ndb_byte_set(dst576, idlen, 0)
                    tok.text = dst576 as *int8
                } else {
                    tok.text = source + start4
                }
                tok.token_type = TK_IDENTIFIER
            }
            tok.text_len = idlen
            num_tokens = num_tokens + 1
            continue
        }

        // Single-char tokens
        if ch == 40 { tok.token_type = TK_LPAREN; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 41 { tok.token_type = TK_RPAREN; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 44 { tok.token_type = TK_COMMA; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 59 { tok.token_type = TK_SEMICOLON; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 42 { tok.token_type = TK_STAR; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 46 { tok.token_type = TK_DOT; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 63 {
            // intern: ?| / ?& (key-list operatoren) VÓÓR kale ? (anders
            // eet ? het eerstvolgende teken niet en parst | / & als
            // bitwise — sweep r263 42601 'unexpected token').
            if pos + 1 < source_len && source[pos + 1] == 124 {  // ?|
                tok.token_type = TK_OP_KEYS_ANY
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            if pos + 1 < source_len && source[pos + 1] == 38 {  // ?&
                tok.token_type = TK_OP_KEYS_ALL
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            tok.token_type = TK_QUESTION; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue
        }
        if ch == 43 { tok.token_type = TK_OP_PLUS; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        // intern: -> en ->> (JSON-operatoren) — VÓÓR de kale '-'-toewijzing
        // (het vorige intern-blok stond er NA en was daarmee dode code).
        // ->> vóór -> (zelfde langste-eerst-les als ||/ vóór ||, intern).
        if ch == 45 && pos + 1 < source_len {
            if source[pos + 1] == 62 {  // '->' gelezen
                if pos + 2 < source_len {
                    if source[pos + 2] == 62 {  // '->>'
                        tok.token_type = TK_OP_JSON_ARROW_TEXT
                        tok.text_len = 0
                        pos = pos + 3
                        num_tokens = num_tokens + 1
                        continue
                    }
                }
                tok.token_type = TK_OP_JSON_ARROW
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
        }
        // intern: <-> (geo-afstands-operator) — langste-eerst vóór de
        // kale '-', zelfde les als ->> vóór -> en && vóór &. De lexer
        // at '<' hier nog niet in deze positie... <byte 60> gevolgd door
        // '-': beide bytes samen één token. Voorheen gaf '<' al TK_OP_LT
        // en daarna '-' TK_OP_MINUS -> parser "unexpected token" (42601,
        // r287-sweep line/lseg-distance). Zie de <-behandeling hierboven
        // (TK_OP_LT-zone) voor de mirror-edit.
        if ch == 60 && pos + 1 < source_len {
            if source[pos + 1] == 45 && pos + 2 < source_len {
                if source[pos + 2] == 62 {  // '<->'
                    tok.token_type = TK_OP_GEO_DISTANCE740
                    tok.text_len = 0
                    pos = pos + 3
                    num_tokens = num_tokens + 1
                    continue
                }
            }
        }
        if ch == 45 { tok.token_type = TK_OP_MINUS; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 47 { tok.token_type = TK_OP_SLASH; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 37 { tok.token_type = TK_OP_PERCENT; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        // intern: ^ exponent-operator. Byte 94 kwam NOOIT in de tokenizer
        // voor -> sqlite-tokenizer-achtig "unknown char skip" -> het token
        // verdween STIL -> `2 ^ 10` parste als `2` (linker operand bleef
        // staan). Nu een echte TK_OP_CARET (precedence tussen * en unary).
        if ch == 94 { tok.token_type = TK_OP_CARET; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        // intern: [ / ] tokens (array-constructor)
        if ch == 91 { tok.token_type = TK_LBRACKET; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        if ch == 93 { tok.token_type = TK_RBRACKET; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }

        // intern: & (byte 38) bitwise AND. Vóórheen viel de byte STIL
        // door naar "Unknown char -- skip" -> operator verdween uit de
        // tokenstroom -> `5 & 3` parste als `5` + trailing token (42601
        // sinds intern; voorheen stil linker-operand = het originele
        // intern-defect). Zelfde stil-doorval-familie als ^ (intern).
        if ch == 38 {  // &
            // intern: && array-overlap — VÓÓR de kale & (BITAND), zelfde
            // volgorde-les als ||/ vóór || (intern) en << vóór <= (intern).
            if pos + 1 < source_len {
                if source[pos + 1] == 38 {  // &&
                    tok.token_type = TK_OP_ARRAY_OVERLAP763
                    tok.text_len = 0
                    pos = pos + 2
                    num_tokens = num_tokens + 1
                    continue
                }
            }
            tok.token_type = TK_OP_BITAND; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue
        }
        // intern: # (byte 35) bitwise XOR (PG-op). Niet te verwarren met
        // commentaar (PG-comments zijn -- en /* */); # is een operator.
        // intern: #> en #>> (JSON-pad) — VÓÓR de kale # (zelfde
        // volgorde-les: anders eet # de > en blijft > alleen over).
        if ch == 35 && pos + 1 < source_len {
            if source[pos + 1] == 62 {  // #>
                if pos + 2 < source_len {
                    if source[pos + 2] == 62 {  // #>>
                        tok.token_type = TK_OP_JSON_PATH_TEXT
                        tok.text_len = 0
                        pos = pos + 3
                        num_tokens = num_tokens + 1
                        continue
                    }
                }
                tok.token_type = TK_OP_JSON_PATH
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
        }
        // intern: #- (path-delete) — VÓÓR de kale # (BITXOR), zelfde
        // volgorde-les als #>/#>>: anders eet # de - en blijft er een
        // unary-minus + BITXOR-parse over die point vergelijkt (E2-leak).
        if ch == 35 && pos + 1 < source_len {
            if source[pos + 1] == 45 {  // #-
                tok.token_type = TK_OP_JSON_PATH_DEL
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
        }
        if ch == 35 { tok.token_type = TK_OP_BITXOR; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }
        // intern: @> (jsonb contains). @ (byte 64) bestond niet in de
        // tokenizer (intern-familie stil-doorval) — nu echt token.
        if ch == 64 && pos + 1 < source_len {
            if source[pos + 1] == 62 {  // @>
                tok.token_type = TK_OP_JSON_CONTAINS
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            // intern: @? (jsonb_path_exists-operator). Voorheen fell '@'
            // stil door de tokenizer (alleen @> bestond) -> '?' parste de
            // path-string als top-level key -> ALTIJD False (hit én miss;
            // sweep r263). intern-familie stil-doorval.
            if source[pos + 1] == 63 {  // @?
                tok.token_type = TK_OP_JSON_PATH_EXISTS
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            // intern: @@ (jsonb_path_match-operator).
            if source[pos + 1] == 64 {  // @@
                tok.token_type = TK_OP_JSON_PATH_MATCH
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            // intern: kale @ = unair abs. Voorheen viel '@' hier stil door
            // de tokenizer (geen enkele tak claimde hem als solo-token) —
            // het teken verdween en de operand renderte ongewijzigd: @ -5
            // gaf -5 i.p.v. 5 (stil-verkeerd).
            tok.token_type = TK_OP_ABS883
            tok.text_len = 0
            pos = pos + 1
            num_tokens = num_tokens + 1
            continue
        }

        // Two-char operators: !=, <>, <=, >=, ==
        if ch == 33 && pos + 1 < source_len {
            // intern: !! vóór alle andere !-vormen (langste match eerst,
            // zelfde volgorde-les als ||/ vóór || — anders eet ! de tweede
            // ! en blijft die als trailing garbage -> 42601 i.p.v. 42883).
            if source[pos + 1] == 33 {  // !!
                tok.token_type = TK_OP_DOUBLEFACT675
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            if source[pos + 1] == 61 {  // !=
                tok.token_type = TK_OP_NE
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            // intern: !~ en !~* (PG regex negatie). Volgorde: !~* vóór !~
            // (anders eet !~ de tilde en blijft * alleen over -> verkeerd
            // token, zelfde les als ||/ vóór || in intern).
            if source[pos + 1] == 126 {  // !~
                if pos + 2 < source_len && source[pos + 2] == 42 {  // !~*
                    tok.token_type = TK_OP_REGEX_INMATCH
                    tok.text_len = 0
                    pos = pos + 3
                    num_tokens = num_tokens + 1
                    continue
                }
                tok.token_type = TK_OP_REGEX_NMATCH
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
        }
        // intern: kale ! (single-char). Voorheen viel '!' stil door de
        // tokenizer (geen enkele tak claimde hem) -> trailing garbage ->
        // 42601 generieke syntax-error i.p.v. 42883 unknown-operator.
        // Infix én prefix-positie krijgen dit token; de parser beslist.
        if ch == 33 {
            tok.token_type = TK_OP_BANG675
            tok.text_len = 0
            pos = pos + 1
            num_tokens = num_tokens + 1
            continue
        }
        if ch == 60 {  // <
            // intern: <@ array-contained — VÓÓR <<, <= en <> (zelfde
            // volgorde-les: de langste match eerst, anders eet << of <
            // de '<' en valt '@' als trailing garbage).
            if pos + 1 < source_len {
                if source[pos + 1] == 64 {  // <@
                    tok.token_type = TK_OP_ARRAY_CONTAINED763
                    tok.text_len = 0
                    pos = pos + 2
                    num_tokens = num_tokens + 1
                    continue
                }
            }
            // intern: << bitwise shift-left — VÓÓR <= en < (anders eet
            // de <=-check nooit, maar < eet de eerste < en laat > als
            // trailing token; zelfde volgorde-les als ||/ vóór || intern).
            if pos + 1 < source_len {
                if source[pos + 1] == 60 {  // <<
                    tok.token_type = TK_OP_LSHIFT
                    tok.text_len = 0
                    pos = pos + 2
                    num_tokens = num_tokens + 1
                    continue
                }
            }
            if pos + 1 < source_len {
                if source[pos + 1] == 61 {  // <=
                    tok.token_type = TK_OP_LE
                    tok.text_len = 0
                    pos = pos + 2
                    num_tokens = num_tokens + 1
                    continue
                }
                if source[pos + 1] == 62 {  // <>
                    tok.token_type = TK_OP_NE
                    tok.text_len = 0
                    pos = pos + 2
                    num_tokens = num_tokens + 1
                    continue
                }
            }
            tok.token_type = TK_OP_LT
            tok.text_len = 0
            pos = pos + 1
            num_tokens = num_tokens + 1
            continue
        }
        if ch == 62 {  // >
            // intern: >> bitwise shift-right — vóór >= (zelfde les).
            if pos + 1 < source_len {
                if source[pos + 1] == 62 {  // >>
                    tok.token_type = TK_OP_RSHIFT
                    tok.text_len = 0
                    pos = pos + 2
                    num_tokens = num_tokens + 1
                    continue
                }
            }
            if pos + 1 < source_len {
                if source[pos + 1] == 61 {  // >=
                    tok.token_type = TK_OP_GE
                    tok.text_len = 0
                    pos = pos + 2
                    num_tokens = num_tokens + 1
                    continue
                }
            }
            // intern: #> / #>> (JSON-pad-operatoren). # kwam al als
            // TK_OP_BITXOR uit de tokenizer; hier pakken we de combinatie
            // niet — dit blok draait wanneer de HUIDIGE ch == 62 is. De
            // #-combinaties worden afgehandeld in het #-blok hieronder.
            tok.token_type = TK_OP_GT
            tok.text_len = 0
            pos = pos + 1
            num_tokens = num_tokens + 1
            continue
        }

        // intern: => (named-arg arrow) — vóór de kale =-match zodat
        // days => 3 niet als days = > 3 lex't.
        if ch == 61 && pos + 1 < source_len && source[pos + 1] == 62 {
            tok.token_type = TK_OP_EQ_ARROW658
            tok.text_len = 0
            pos = pos + 2
            num_tokens = num_tokens + 1
            continue
        }        if ch == 61 {  // = or ==
            tok.token_type = TK_OP_EQ
            tok.text_len = 0
            pos = pos + 1
            if pos < source_len && source[pos] == 61 { pos = pos + 1 }
            num_tokens = num_tokens + 1
            continue
        }

        // intern: |/ en ||/ prefix-operators (PG square root / cube
        // root). Volgorde: ||/ vóór || (anders eet de concat-check de
        // twee pipes en blijft / alleen over -> parse error).
        if ch == 124 && pos + 2 < source_len {
            if source[pos + 1] == 124 && source[pos + 2] == 47 {
                tok.token_type = TK_OP_CBRT
                tok.text_len = 0
                pos = pos + 3
                num_tokens = num_tokens + 1
                continue
            }
            if source[pos + 1] == 47 {
                tok.token_type = TK_OP_SQRT
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
        }

        // intern: String concatenation operator: ||
        if ch == 124 && pos + 1 < source_len {  // | (pipe)
            if source[pos + 1] == 124 {  // ||
                tok.token_type = TK_OP_CONCAT
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
        }

        // intern: kale | (byte 124, geen tweede pipe) = bitwise OR.
        // NA de ||/ (sqrt), ||/ (cbrt) en || (concat) checks hierboven —
        // die hebben voorrang. Vóór intern viel de kale pipe STIL door
        // naar "Unknown char -- skip" (intern-familie stil-doorval).
        if ch == 124 { tok.token_type = TK_OP_BITOR; tok.text_len = 0; pos = pos + 1; num_tokens = num_tokens + 1; continue }

        // intern: pg-style cast shorthand ::
        if ch == 58 && pos + 1 < source_len {
            if source[pos + 1] == 58 {
                tok.token_type = TK_COLONCOLON
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
        }
        // intern: kale ':' = array-slice-scheidingsteken ([1:2], [:2],
        // [2:]). Voorheen STIL weggeskipt als "unknown char" (intern-
        // familie) waardoor [1:2] als [1][2] arriveerde en de subscript-
        // parse op een verdwenen ':' strandde. Id 60 = eerst vrije TK.
        if ch == 58 {
            tok.token_type = TK_ARRAY_SLICE1104
            tok.text_len = 0
            pos = pos + 1
            num_tokens = num_tokens + 1
            continue
        }

        // intern: ~ en ~* (PG regex match). ~* vóór ~ (ander eet ~ de
        // tilde en * wordt een TK_STAR -> '~' never matched). Byte 126
        // viel hiervóór STIL door naar "Unknown char -- skip" onderaan —
        // de operator verdween gewoon uit de tokenstroom (intern-familie).
        if ch == 126 {  // ~
            if pos + 1 < source_len && source[pos + 1] == 42 {  // ~*
                tok.token_type = TK_OP_REGEX_IMATCH
                tok.text_len = 0
                pos = pos + 2
                num_tokens = num_tokens + 1
                continue
            }
            tok.token_type = TK_OP_REGEX_MATCH
            tok.text_len = 0
            pos = pos + 1
            num_tokens = num_tokens + 1
            continue
        }

        // String literal: 'text'
        // intern: backslash-agnostische scan bestaat alléén nog voor
        // de kale ''-literal (standard_conforming_strings=on-pariteit,
        // groene pin intern r338). E''-literals krijgen een backslash-
        // aware scan hieronder (\' sluit de string niet — PG scan.l).
        // N''-literals draaien door déze tak en worden in de parser
        // als gewone literal gebrand (PG: N staat voor "national",
        // geen escape-processing, type-name-equivalent).
        if ch == 39 {  // single quote
            pos = pos + 1
            let start: int64 = pos
            while pos < source_len {
                if source[pos] == 39 {
                    if pos + 1 < source_len && source[pos + 1] == 39 {
                        pos = pos + 2  // escaped ''
                        continue
                    }
                    break
                }
                if source[pos] == 10 { line = line + 1 }
                pos = pos + 1
            }
            tok.token_type = TK_STRING
            tok.text = source + start
            tok.text_len = pos - start
            tok.keyword_id = KW_NONE
            if pos < source_len { pos = pos + 1 }  // skip closing quote
            num_tokens = num_tokens + 1
            continue
        }

        // Double-quoted identifier: "name"
        if ch == 34 {  // double quote
            pos = pos + 1
            let start2: int64 = pos
            while pos < source_len && source[pos] != 34 {
                pos = pos + 1
            }
            tok.token_type = TK_IDENTIFIER
            tok.text = source + start2
            tok.text_len = pos - start2
            if pos < source_len { pos = pos + 1 }
            num_tokens = num_tokens + 1
            continue
        }

        // Unknown char -- skip
        pos = pos + 1
    }

    // EOF token
    if truncated == 0 {
        // intern: alleen een EOF-token toevoegen als de volledige SQL is
        // getokenized. Bij truncatie teruggeven wat er is (callers checken
        // pos < source_len niet zelf; ndb_sql_parse groeit de buffer en
        // her-tokenized).
        if num_tokens < cap {
            let etok: *SqlToken = tokens + num_tokens
            etok.token_type = TK_EOF
            etok.keyword_id = KW_NONE
            etok.line = line
            num_tokens = num_tokens + 1
        }
    } else {
        // intern: -1 = SQL past niet in cap tokens — nooit stil afkappen
        return -1
    }

    return num_tokens
}

// Simple integer parser from char buffer

// intern: past een kale decimale int-digit-reeks (lengte n, geen
// teken) nog in int64? Saturerende accumulatie: bij n > 19 zeker
// onfit; bij n <= 19 telt de acc en stopt zodra boven INT64_MAX/10.
// Retour 1 = fit, 0 = overflow (stille int64-wrap = root cause van
// intern: 12345678901234567890 werd -6101065172474983424).
fn sql1109_int64_fits(s: *int8, n: int64) -> int64 {
    if n > 19 { return 0 }
    if n <= 0 { return 1 }
    let acc: int64 = 0
    let i: int64 = 0
    while i < n {
        let d: int64 = s[i] - 48
        if d < 0 || d > 9 { return 1 }
        if acc >= 922337203685477581 { return 0 }
        acc = acc * 10 + d
        if acc < 0 { return 0 }
        i = i + 1
    }
    return 1
}

pub fn sql_parse_int(s: *int8, len: int64): int64 {
    let acc: int64 = 0
    let i: int64 = 0
    let neg: int64 = 0
    if len > 0 && s[0] == 45 { neg = 1; i = 1 }
    while i < len {
        let c: int64 = s[i]
        if c >= 48 && c <= 57 {
            acc = acc * 10 + (c - 48)
        }
        i = i + 1
    }
    if neg { acc = 0 - acc }
    return acc
}

// intern: Float parser — NC compiler now correctly generates double arithmetic
// via _nc_fadd/_nc_fmul inline helpers and double local declarations.
fn sql_parse_real(s: *int8, len: int64): float64 {
    // intern: bit-exact decimal->double conversie. De oude accumulatie
    // (result = result*10 + d / divisor = divisor*10 per cijfer) hoopte
    // afrondfouten op: 100.125 -> 100.12499999999999, 3.14159 ->
    // 3.1415900000000003 (difftest seed7 t60/t62: verkeerde WAARDEN én
    // verkeerde WHERE-hits). Nieuwe aanpak: verzamel alle significante
    // cijfers in een int64 mantisse met exponent-teller, en doe precies
    // ÉÉN float-divisie aan het eind — identiek aan hoe C strtod de
    // meerderheid van de korte literals exact rondkrijgt.
    let i: int64 = 0
    let neg: int64 = 0
    if len > 0 && s[0] == 45 { neg = 1; i = 1 }
    let mant: int64 = 0
    let frac_digits: int64 = 0
    let seen_digit: int64 = 0
    let after_dot: int64 = 0
    while i < len {
        let c: int64 = s[i]
        if c == 46 {
            after_dot = 1
        } else {
            if c == 101 || c == 69 {
                // exponent-notatie: 1e5 — val terug op de oude path via
                // directe evaluatie (zeldzaam in gegenereerde literals;
                // correctheid boven snelheid)
                return sql_parse_real_exp(s, len, neg, i)
            } else {
                if c >= 48 && c <= 57 {
                    seen_digit = 1
                    // mantisse-cap: int64 loopt vol na ~18 cijfers;
                    // extra cijfers tellen alleen mee als frac-digit
                    if mant < 100000000000000000 {
                        mant = mant * 10 + (c - 48)
                        if after_dot { frac_digits = frac_digits + 1 }
                    } else {
                        if after_dot == 0 {
                            // hele grote integer -> schaal via exponent
                            frac_digits = frac_digits - 1
                        }
                    }
                }
            }
        }
        i = i + 1
    }
    if seen_digit == 0 { return 0.0 }
    let result: float64 = sql_mant_to_real(mant, frac_digits)
    if neg { return 0.0 - result }
    return result
}

// mantisse / 10^frac_digits in exact één divisie
fn sql_mant_to_real(mant: int64, frac_digits: int64): float64 {
    if frac_digits == 0 { return mant as float64 }
    if frac_digits == 1 { return mant as float64 / 10.0 }
    if frac_digits == 2 { return mant as float64 / 100.0 }
    if frac_digits == 3 { return mant as float64 / 1000.0 }
    if frac_digits == 4 { return mant as float64 / 10000.0 }
    if frac_digits == 5 { return mant as float64 / 100000.0 }
    if frac_digits == 6 { return mant as float64 / 1000000.0 }
    if frac_digits == 7 { return mant as float64 / 10000000.0 }
    if frac_digits == 8 { return mant as float64 / 100000000.0 }
    if frac_digits == 9 { return mant as float64 / 1000000000.0 }
    if frac_digits == 10 { return mant as float64 / 10000000000.0 }
    if frac_digits == 11 { return mant as float64 / 100000000000.0 }
    if frac_digits == 12 { return mant as float64 / 1000000000000.0 }
    if frac_digits == 13 { return mant as float64 / 10000000000000.0 }
    if frac_digits == 14 { return mant as float64 / 100000000000000.0 }
    if frac_digits == 15 { return mant as float64 / 1000000000000000.0 }
    if frac_digits == 16 { return mant as float64 / 10000000000000000.0 }
    if frac_digits == 17 { return mant as float64 / 100000000000000000.0 }
    if frac_digits == 18 { return mant as float64 / 1000000000000000000.0 }
    let div: float64 = sql_pow10_f64(frac_digits)
    if div != 0.0 { return mant as float64 / div }
    return 0.0
}

fn sql_pow10_f64(n: int64): float64 {
    let r: float64 = 1.0
    let i: int64 = 0
    while i < n {
        r = r * 10.0
        i = i + 1
    }
    return r
}

// Exponent-notatie fallback (1e5, 2.5e-3): mantisse-then-scaling
fn sql_parse_real_exp(s: *int8, len: int64, neg: int64, exp_at: int64): float64 {
    // parseer mantisse [0, exp_at) met de oude methode (klein, safe),
    // parseer exponent als int, schaal met 10^exp via herhaalde
    // vermenigvuldiging/deliding (1 stap per macht — maximaal 308 stappen)
    let mant: float64 = 0.0
    let i: int64 = 0
    let start: int64 = 0
    if neg == 1 { start = 1 }
    i = start
    while i < exp_at {
        let c: int64 = s[i]
        if c >= 48 && c <= 57 {
            mant = mant * 10.0 + (c - 48) as float64
        }
        i = i + 1
    }
    let eneg: int64 = 0
    let eval_: int64 = 0
    let j: int64 = exp_at + 1
    if j < len {
        if s[j] == 43 { j = j + 1 }
        if j < len && s[j] == 45 { eneg = 1; j = j + 1 }
    }
    while j < len {
        let c: int64 = s[j]
        if c >= 48 && c <= 57 {
            eval_ = eval_ * 10 + (c - 48)
        }
        j = j + 1
    }
    let k: int64 = 0
    while k < eval_ {
        if eneg == 1 {
            mant = mant / 10.0
        } else {
            mant = mant * 10.0
        }
        k = k + 1
    }
    if neg == 1 { return 0.0 - mant }
    return mant
}

// ========================================
// AST NODE ALLOCATION
// ========================================

// Helper: get ColumnDef pointer at index (parameter type known = correct GEP)
fn ndb_coldef_at(defs: *ColumnDef, idx: int64) -> *ColumnDef {
    return ndb_ptr_add_bytes(defs, idx * 72) as *ColumnDef
}

fn ndb_set_coldef(cd: *ColumnDef, name: *int8, name_len: int64, type_id: int64, constraints: int64) {
    cd.name = name
    cd.name_len = name_len
    cd.type_id = type_id
    cd.constraints = constraints
    cd.default_val = 0
    cd.check_op = 0
    cd.check_val = 0
    cd.fk_ref_table = null_ptr()
    cd.fk_ref_table_len = 0
}

fn ndb_set_coldef_type(cd: *ColumnDef, type_id: int64) {
    cd.type_id = type_id
}

fn ndb_add_coldef_constraint(cd: *ColumnDef, flag: int64) {
    cd.constraints = cd.constraints | flag
}

// intern: DEFAULT <fn()>-vorm klassificeren zonder de expressie te
// bewaren: 1=gen_random_uuid, 2=now/current_timestamp, 0=onbekend (skip).
// Consumeert de fn-naam + gebalanceerde (...) uit de tokenstroom.
// Vlakke ifs (Bug #46-discipline), p als parameter = GEP-veilig.
fn sql_parse_default_fn_classify(p: *SqlParser) -> int64 {
    let ftok: *SqlToken = sql_parser_peek(p)
    // alleen identifiers kunnen fn-namen zijn
    if ftok.token_type != TK_IDENTIFIER { return 0 }
    let kind: int64 = 0
    if ftok.text_len == 15 {
        if sql_iequals_str(ftok.text, "gen_random_uuid", 15) == 1 { kind = 1 }
    }
    if ftok.text_len == 3 {
        if sql_iequals_str(ftok.text, "now", 3) == 1 { kind = 2 }
    }
    if ftok.text_len == 17 {
        if sql_iequals_str(ftok.text, "current_timestamp", 17) == 1 { kind = 2 }
    }
    if ftok.text_len == 12 {
        if sql_iequals_str(ftok.text, "current_date", 12) == 1 { kind = 3 }
    }
    // fn-naam + ( ... ) consumeren (ook bij onbekende fn: de tokens mogen
    // niet als trailing junk blijven staan — 42601-doel intern is dat
    // het statement PARST; onbekende fn-default wordt 0-waarde).
    // intern-codegen: peek via lokale let (inline chain dropt de call).
    let nx1: *SqlToken = sql_parser_peek_n(p, 1)
    let nx1_is_lparen: int64 = 0
    if nx1.token_type == TK_LPAREN { nx1_is_lparen = 1 }
    if nx1_is_lparen == 0 { return 0 }
    sql_parser_advance(p)  // fn-naam
    sql_parser_advance(p)  // (
    let depth: int64 = 1
    while depth > 0 && p.error == 0 {
        let t: *SqlToken = sql_parser_peek(p)
        if t.token_type == TK_EOF { return kind }
        if t.token_type == TK_LPAREN { depth = depth + 1 }
        if t.token_type == TK_RPAREN { depth = depth - 1 }
        sql_parser_advance(p)
    }
    return kind
}

// intern: optionele ::-cast na een DEFAULT-waarde consumeren
// ('system'::text, '{}'::jsonb). Loop: :: name [(args)] , herhaald.
fn sql_parse_default_cast_skip(p: *SqlParser) -> void {
    let guard: int64 = 0
    let scanning: int64 = 1
    while scanning == 1 && guard < 8 {
        guard = guard + 1
        if sql_parser_check_tt(p, TK_COLONCOLON) != 1 { scanning = 0 } else {
            sql_parser_advance(p)  // ::
            let t: *SqlToken = sql_parser_peek(p)
            if t.token_type == TK_IDENTIFIER || t.token_type == TK_KEYWORD {
                sql_parser_advance(p)  // type-naam
            }
            // optionele (n) / (mod, scale)
            if sql_parser_match_tt(p, TK_LPAREN) == 1 {
                sql_parser_match_tt(p, TK_INTEGER)
                while sql_parser_match_tt(p, TK_COMMA) == 1 {
                    sql_parser_match_tt(p, TK_INTEGER)
                }
                sql_parser_match_tt(p, TK_RPAREN)
            }
            // pg_catalog.x voorvoegsel-vorm
            if sql_parser_check_tt(p, TK_DOT) == 1 {
                sql_parser_advance(p)
                let t2: *SqlToken = sql_parser_peek(p)
                if t2.token_type == TK_IDENTIFIER || t2.token_type == TK_KEYWORD {
                    sql_parser_advance(p)
                }
            }
            // intern: array-type-suffix na cast ('{}'::text[]) — zonder
            // deze consume blijft [ hangen als trailing token en faalt de
            // hele CREATE TABLE (company_skills-case, schema-import).
            while sql_parser_check_tt(p, TK_LBRACKET) == 1 {
                sql_parser_advance(p)  // [
                sql_parser_match_tt(p, TK_INTEGER)  // optionele grootte
                sql_parser_match_tt(p, TK_RBRACKET)  // ]
            }
        }
    }
}

// intern: generieke DEFAULT-expressie-rest consumeren. Voor complexe
// expressie-defaults ('gw_'::text || replace((gen_random_uuid())::text,
// '-', '_')) die we niet statisch kunnen evalueren: consumeer tokens tot
// depth-0 COMMA / RPAREN / constraint-keyword / EOF. De default-waarde
// blijft 0 (documenteerde beperking) maar het statement PARST — dat is
// de schema-import-blokkeringkiller.
fn sql_parse_default_expr_rest(p: *SqlParser) -> void {
    // Alleen actief als er een operator volgt (|| + - * / etc.) — anders
    // staat hier al een constraint-keyword of , of ) en moeten we niets doen.
    let nx: *SqlToken = sql_parser_peek(p)
    let is_op: int64 = 0
    if nx.token_type == TK_OP_PLUS { is_op = 1 }
    if nx.token_type == TK_OP_MINUS { is_op = 1 }
    if nx.token_type == TK_STAR { is_op = 1 }
    if nx.token_type == TK_OP_SLASH { is_op = 1 }
    if nx.token_type == TK_OP_PERCENT { is_op = 1 }
    if nx.token_type == TK_OP_CARET { is_op = 1 }
    if nx.token_type == TK_OP_BITAND { is_op = 1 }
    if nx.token_type == TK_OP_BITXOR { is_op = 1 }
    if nx.token_type == TK_OP_CONCAT { is_op = 1 }
    if is_op == 0 { return }
    let depth: int64 = 0
    let guard: int64 = 0
    while guard < 4096 {
        guard = guard + 1
        let t: *SqlToken = sql_parser_peek(p)
        if t.token_type == TK_EOF { return }
        if depth == 0 {
            if t.token_type == TK_COMMA { return }
            if t.token_type == TK_RPAREN { return }
            // constraint-keywords beëindigen de expressie (NOT NULL volgt
            // vaak op een DEFAULT). Keyword-check via token_type 2.
            if t.token_type == TK_KEYWORD { return }
        }
        if t.token_type == TK_LPAREN { depth = depth + 1 }
        if t.token_type == TK_RPAREN { depth = depth - 1 }
        sql_parser_advance(p)
    }
}

// intern: consumeer één gebalanceerde (...)-groep vanaf de tokenstroom.
// Voor table-level CHECK-expressies (ANY/ARRAY-nesten) en DEFAULT (expr) —
// daar tellen de tokens, niet de semantiek (schema-import doel = parsebaar;
// CHECK-expressie-semantiek buiten scope, documenteerde beperking).
fn sql_parse_balanced_paren_skip(p: *SqlParser) -> void {
    if sql_parser_check_tt(p, TK_LPAREN) != 1 { return }
    sql_parser_advance(p)  // (
    let depth: int64 = 1
    let guard: int64 = 0
    while depth > 0 && p.error == 0 && guard < 4096 {
        guard = guard + 1
        let t: *SqlToken = sql_parser_peek(p)
        if t.token_type == TK_EOF { return }
        if t.token_type == TK_LPAREN { depth = depth + 1 }
        if t.token_type == TK_RPAREN { depth = depth - 1 }
        sql_parser_advance(p)
    }
}

// intern (16sep): na intern is "constraint" een ECHT lexer-keyword
// (KW_CONSTRAINT, token_type TK_KEYWORD) — de TK_IDENTIFIER-guard maakte
// deze helper tot dode code: named CONSTRAINT in CREATE TABLE gaf 42601
// (regressie t.o.v. r323, waar het nog TK_IDENTIFIER was). Nu: beide
// token-types + text-match i.p.v. de keyword-id (lengte-gates van
// intern blijven buiten schot).
// Return 1 = geconsumeerd, 0 = geen CONSTRAINT (niets geconsumeerd).
fn sql_parse_inline_constraint_name(p: *SqlParser) -> int64 {
    let t: *SqlToken = sql_parser_peek(p)
    if t.token_type != TK_IDENTIFIER && t.token_type != TK_KEYWORD { return 0 }
    if t.text_len != 10 { return 0 }
    if sql_iequals_str(t.text, "constraint", 10) != 1 { return 0 }
    sql_parser_advance(p)  // CONSTRAINT
    let n: *SqlToken = sql_parser_peek(p)
    if n.token_type == TK_IDENTIFIER || n.token_type == TK_KEYWORD {
        // intern: naam direct registreren (token-arena is vluchtig).
        ndb844_cname_set(n.text, n.text_len)
        sql_parser_advance(p)  // constraint-naam
    }
    return 1
}

// intern: consumeer table-level FOREIGN KEY (cols) REFERENCES [schema.]tbl
// (cols) [ON DELETE/UPDATE actie] — gehele vorm. FK-semantiek wordt niet
// afgedwongen (beperking); parseerbaarheid wint (schema-import).
fn sql_parse_table_fk_skip(p: *SqlParser) -> void {
    sql_parser_advance(p)  // FOREIGN
    sql_parser_match_kw(p, KW_KEY)
    sql_parse_balanced_paren_skip(p)  // (lokale cols)
    let r_tok: *SqlToken = sql_parser_peek(p)
    if r_tok.token_type == TK_IDENTIFIER || r_tok.token_type == TK_KEYWORD {
        sql_parser_advance(p)  // REFERENCES
    }
    let rt1: *SqlToken = sql_parser_peek(p)
    if rt1.token_type == TK_IDENTIFIER || rt1.token_type == TK_KEYWORD {
        sql_parser_advance(p)  // tabelnaam
    }
    // schema-kwalificatie .tabel
    if sql_parser_check_tt(p, TK_DOT) == 1 {
        sql_parser_advance(p)
        let rt2: *SqlToken = sql_parser_peek(p)
        if rt2.token_type == TK_IDENTIFIER || rt2.token_type == TK_KEYWORD {
            sql_parser_advance(p)
        }
    }
    // (verwezen cols)
    if sql_parser_check_tt(p, TK_LPAREN) == 1 {
        sql_parse_balanced_paren_skip(p)
    }
    // ON DELETE/UPDATE <actie> (max 2 woorden per actie, herhaalbaar)
    let g: int64 = 0
    let scanning: int64 = 1
    while scanning == 1 && g < 8 {
        g = g + 1
        let t: *SqlToken = sql_parser_peek(p)
        if t.token_type != TK_KEYWORD { scanning = 0 } else {
            if t.text_len == 2 {
                if sql_iequals_str(t.text, "on", 2) == 1 {
                    sql_parser_advance(p)  // ON
                    let a: *SqlToken = sql_parser_peek(p)
                    if a.token_type == TK_IDENTIFIER || a.token_type == TK_KEYWORD {
                        sql_parser_advance(p)  // DELETE/UPDATE
                    }
                    let b: *SqlToken = sql_parser_peek(p)
                    if b.token_type == TK_IDENTIFIER || b.token_type == TK_KEYWORD {
                        sql_parser_advance(p)  // CASCADE/RESTRICT/SET/NO
                    }
                    let c: *SqlToken = sql_parser_peek(p)
                    if c.token_type == TK_IDENTIFIER || c.token_type == TK_KEYWORD {
                        sql_parser_advance(p)  // NULL/DEFAULT/ACTION
                    }
                } else { scanning = 0 }
            } else { scanning = 0 }
        }
    }
}

// intern: carriage-tokens voor multi-kolom table-constraints
// (CREATE TABLE AstNode -> executor group-registry). LIMIT-WITH-TIES-slot
// (AstNode.limit_with_ties) = bitset: bit0=UNIQUE, bit1=NULLS NOT DISTINCT,
// bit4=ALTER ADD CONSTRAINT (executor DISPATCH-tak).
// num_case_pairs = aantal kolommen in de constraint (0 = geen).
// string_val/string_val_len = eerste kolomnaam van de constraint.
// intern: NULLS (NOT) DISTINCT detectie in table-level UNIQUE.
// Text-match i.p.v. lexer-keyword — bewuste intern-herhaling: NULLS/
// FIRST/LAST zijn PG-unreserved en mogen kolomnamen/aliassen blijven
// (sql_parse_ob_nulls matcht ze daarom ook op identifier-tekst).
// Return: 0 = geen NULLS-clausule, 1 = NULLS DISTINCT, 2 = NULLS NOT DISTINCT
fn sql_parse_unique_nulls_mode(p: *SqlParser) -> int64 {
    let nt: *SqlToken = sql_parser_peek(p)
    // intern r3: NOT/DISTINCT zijn lexer-keywords (KW_NOT/KW_DISTINCT) —
    // alléén op TK_IDENTIFIER testen liet "NULLS NOT DISTINCT" stranded als
    // trailing tokens. Tekst-match op beide tokentypes (NULLS is zelf geen
    // keyword maar text is er ook op gezet voor TK_KEYWORD-tokens).
    if nt.token_type != TK_IDENTIFIER {
        if nt.token_type != TK_KEYWORD { return 0 }
    }
    if nt.text_len != 5 { return 0 }
    if sql_iequals_str(nt.text, "nulls", 5) != 1 { return 0 }
    sql_parser_advance(p)  // NULLS
    // NOT (optioneel) — vlag i.v.m. geen backtracking
    let not_seen: int64 = 0
    let nottok: *SqlToken = sql_parser_peek(p)
    if nottok.token_type == TK_IDENTIFIER || nottok.token_type == TK_KEYWORD {
        if nottok.text_len == 3 {
            if sql_iequals_str(nottok.text, "not", 3) == 1 {
                not_seen = 1
                sql_parser_advance(p)  // NOT
            }
        }
    }
    // DISTINCT (verplicht na NULLS [NOT])
    let dmode: int64 = 0
    let dtok2: *SqlToken = sql_parser_peek(p)
    if dtok2.token_type == TK_IDENTIFIER || dtok2.token_type == TK_KEYWORD {
        if dtok2.text_len == 8 {
            if sql_iequals_str(dtok2.text, "distinct", 8) == 1 {
                sql_parser_advance(p)
                if not_seen == 1 { dmode = 2 } else { dmode = 1 }
            }
        }
    }
    return dmode
}

fn ndb_coldef_name_at(defs: *ColumnDef, idx: int64) -> *int8 {
    let cd: *ColumnDef = ndb_ptr_add_bytes(defs, idx * 72) as *ColumnDef
    return cd.name
}
fn ndb_coldef_name_len_at(defs: *ColumnDef, idx: int64) -> int64 {
    let cd: *ColumnDef = ndb_ptr_add_bytes(defs, idx * 72) as *ColumnDef
    return cd.name_len
}
fn ndb_coldef_type_id_at(defs: *ColumnDef, idx: int64) -> int64 {
    let cd: *ColumnDef = ndb_ptr_add_bytes(defs, idx * 72) as *ColumnDef
    return cd.type_id
}
fn ndb_coldef_constraints_at(defs: *ColumnDef, idx: int64) -> int64 {
    let cd: *ColumnDef = ndb_ptr_add_bytes(defs, idx * 72) as *ColumnDef
    return cd.constraints
}

pub fn ndb_ast_copy(dst: *AstNode, src: *AstNode) {
    dst.node_type = src.node_type
    dst.name = src.name
    dst.name_len = src.name_len
    dst.int_val = src.int_val
    dst.real_val = src.real_val
    dst.string_val = src.string_val
    dst.string_val_len = src.string_val_len
    dst.op = src.op
    dst.left = src.left
    dst.right = src.right
    dst.children = src.children
    dst.num_children = src.num_children
    dst.table_name = src.table_name
    dst.table_name_len = src.table_name_len
    dst.from_table = src.from_table
    dst.from_table_len = src.from_table_len
    dst.where_expr = src.where_expr
    dst.order_by = src.order_by
    dst.num_order_by = src.num_order_by
    dst.group_by = src.group_by
    dst.having_expr = src.having_expr
    dst.limit_val = src.limit_val
    dst.has_limit = src.has_limit
    dst.is_distinct = src.is_distinct
    dst.insert_mode = src.insert_mode
    dst.col_defs = src.col_defs
    dst.num_col_defs = src.num_col_defs
    dst.join_table = src.join_table
    dst.join_table_len = src.join_table_len
    dst.join_type = src.join_type
    dst.join_on = src.join_on
    dst.offset_val = src.offset_val
    dst.has_offset = src.has_offset
    dst.case_whens = src.case_whens
    dst.case_thens = src.case_thens
    dst.num_case_pairs = src.num_case_pairs
    dst.next = src.next
    dst.sort_col_name = src.sort_col_name
    dst.sort_col_name_len = src.sort_col_name_len
    dst.sort_desc = src.sort_desc
    dst.asof_val = src.asof_val
    dst.has_asof = src.has_asof
    dst.from_alias = src.from_alias
    dst.from_alias_len = src.from_alias_len
    dst.join_alias = src.join_alias
    dst.join_alias_len = src.join_alias_len
    // intern: select-item output alias
    dst.item_alias = src.item_alias
    dst.item_alias_len = src.item_alias_len
    // intern: multi-tabel FROM-slots
    dst.extra_tables = src.extra_tables
    dst.extra_aliases = src.extra_aliases
    dst.num_extra_tables = src.num_extra_tables
    // intern: RETURNING-clausule
    dst.returning_items = src.returning_items
    dst.num_returning = src.num_returning
    dst.has_returning = src.has_returning
    // intern: DISTINCT ON-slots
    dst.don_exprs = src.don_exprs
    dst.num_distinct_on = src.num_distinct_on
    // intern: WITH TIES
    dst.limit_with_ties = src.limit_with_ties
    // intern: lock-clause mode
    dst.lock_mode = src.lock_mode
    // intern: grouping-sets slots
    dst.gs_masks = src.gs_masks
    dst.num_gsets = src.num_gsets
    // intern: TABLESAMPLE-slots
    dst.tsamp_pct_x10000 = src.tsamp_pct_x10000
    dst.tsamp_method = src.tsamp_method
    dst.tsamp_seed = src.tsamp_seed
    dst.has_tsamp_seed = src.has_tsamp_seed
    // intern: USING/NATURAL-join slots (sentinel num_join_using = -1 =)
    // NATURAL) — vóór deze fix stil gedropt bij copy. Call-sites zijn
    // vandaag alleen VALUES-tuples, maar copy-volledigheid is de intentie.
    dst.join_using_cols = src.join_using_cols
    dst.num_join_using = src.num_join_using
    // intern: LIKE-escape slots — vóór deze fix stil gedropt bij copy;
    // de ESCAPE-clause parsete wél maar de target-copy verloor mode/char,
    // waardoor elke ESCAPE-lause stilletjes de default-backslash-escape
    // hanteerde (adressen-dump bewees: executor zag een andere node).
    dst.like_escape_char = src.like_escape_char
    dst.like_escape_len = src.like_escape_len
    dst.like_escape_mode = src.like_escape_mode
}

// Copy AstNode to array element at given index (avoids pointer arithmetic bug)
fn ndb_ast_copy_to(arr: *AstNode, idx: int64, src: *AstNode) {
    // intern: stride 520 (like_escape-slots; intern: was 480 — veróud,
    // overlap-gevaar sinds intern/698-velden; expliciet sync'd met
    // _AST_NODE_BYTES)
    let dst: *AstNode = ndb_ptr_add_bytes(arr, idx * 544) as *AstNode
    ndb_ast_copy(dst, src)
}

// Allocate a string literal AstNode
// intern D1: doubled-quote ('') unescape. Voorheen werd tok.text (de
// ruwe body tussen de quotes, mét beide quote-tekens van elk ''-paar)
// 1:1 overgenomen — 'a''b' bleef "a''b" (4 chars) i.p.v. "a'b" (3).
// De tokenizer skipt '' alleen voor de TOKEN-grens; de body zelf houdt
// beide bytes. PG-semantiek: '' binnen een '...'-literal = één quote.
// Fast path: geen '' in de body (scan) -> zero-copy (het oude gedrag,
// string_val wijst in de parse-buffer; executor dupt toch bij evaluatie).
// Slow path: arena-copy met collapsing (intern idioom: ndb_arena_alloc
// + ndb_byte_set, zelfde levensduur als de AST — parse-scope).
// Treft ook de psycopg2-parameter-route: client-interpolatie maakt
// 'it''s' uit "it's", dezelfde literal-parse (bewezen sweep r261 F1-F4).
// intern D2: Unicode-escape unescape voor U&'...'-literalen.
// Vormen (escape char e = default '\'/'\'' byte 92):
//   eXXXX    -> 4 hex digits -> codepoint -> UTF-8
//   e+XXXXXX -> '+' + 6 hex digits -> codepoint -> UTF-8
//   ee       -> de escape char zelf
//   ''       -> één quote (gewone PG string-regels blijven gelden)
// Valt de byte na de escape buiten deze vormen -> g_noo648_ue_ok = 0
// (caller zet 42601). Codepoints > 0x10FFFF of onvolledige hex -> idem.
// Output via g_noo648_out_ptr/out_len (arena, NUL-terminated).
let g_noo648_ue_ok: int64 = 0

fn ndb648_hexval(b: int64) -> int64 {
    if b >= 48 && b <= 57 { return b - 48 }
    if b >= 97 && b <= 102 { return b - 87 }
    if b >= 65 && b <= 70 { return b - 55 }
    return 0 - 1
}

fn ndb648_unescape_unicode(s: *int8, len: int64, esc: int64) -> void {
    g_noo648_ue_ok = 1
    g_noo648_out_ptr = 0
    g_noo648_out_len = 0
    if s == null_ptr() as *int8 { g_noo648_ue_ok = 0; return }
    // worst case UTF-8: 4 bytes per input byte
    let buf: int64 = ndb_arena_alloc(len * 4 + 1)
    let r: int64 = 0
    let w: int64 = 0
    while r < len {
        let c: int64 = s[r]
        // escape-sequence? (vlakke if-sequentie, Bug #46-discipline)
        if c == esc {
            // ee -> escape char zelf
            if r + 1 < len {
                if s[r + 1] == esc {
                    ndb_byte_set(buf, w, esc)
                    w = w + 1
                    r = r + 2
                } else {
                    // e+XXXXXX (6 hex) of eXXXX (4 hex)
                    let plus: int64 = 0
                    if s[r + 1] == 43 { plus = 1 }
                    let hstart: int64 = r + 1 + plus
                    let ndig: int64 = 4
                    if plus == 1 { ndig = 6 }
                    // hex-only scan in lokale lets (intern: peek via
                    // losse lets, geen inline-chain)
                    let hok: int64 = 1
                    let hv: int64 = 0
                    let hi: int64 = 0
                    while hi < ndig {
                        if hstart + hi >= len { hok = 0; hi = ndig } else {
                            let d: int64 = ndb648_hexval(s[hstart + hi])
                            if d < 0 { hok = 0; hi = ndig } else {
                                hv = hv * 16 + d
                            }
                        }
                        hi = hi + 1
                    }
                    if hok == 1 {
                        if hv > 1114111 { hok = 0 }
                    }
                    if hok == 1 {
                        // UTF-8 encode (vlakke thresholds)
                        if hv < 128 {
                            ndb_byte_set(buf, w, hv)
                            w = w + 1
                        } else {
                            if hv < 2048 {
                                ndb_byte_set(buf, w, 192 + hv / 64)
                                ndb_byte_set(buf, w + 1, 128 + hv % 64)
                                w = w + 2
                            } else {
                                if hv < 65536 {
                                    ndb_byte_set(buf, w, 224 + hv / 4096)
                                    ndb_byte_set(buf, w + 1, 128 + (hv / 64) % 64)
                                    ndb_byte_set(buf, w + 2, 128 + hv % 64)
                                    w = w + 3
                                } else {
                                    ndb_byte_set(buf, w, 240 + hv / 262144)
                                    ndb_byte_set(buf, w + 1, 128 + (hv / 4096) % 64)
                                    ndb_byte_set(buf, w + 2, 128 + (hv / 64) % 64)
                                    ndb_byte_set(buf, w + 3, 128 + hv % 64)
                                    w = w + 4
                                }
                            }
                        }
                        r = hstart + ndig
                    } else {
                        g_noo648_ue_ok = 0
                        r = len
                    }
                }
            } else {
                // escape char aan string-einde = ongeldige escape
                g_noo648_ue_ok = 0
                r = len
            }
        } else {
            // gewone byte of ''-doubling
            if c == 39 {
                if r + 1 < len {
                    if s[r + 1] == 39 {
                        ndb_byte_set(buf, w, 39)
                        w = w + 1
                        r = r + 2
                    } else {
                        ndb_byte_set(buf, w, c)
                        w = w + 1
                        r = r + 1
                    }
                } else {
                    ndb_byte_set(buf, w, c)
                    w = w + 1
                    r = r + 1
                }
            } else {
                ndb_byte_set(buf, w, c)
                w = w + 1
                r = r + 1
            }
        }
    }
    ndb_byte_set(buf, w, 0)
    g_noo648_out_ptr = buf
    g_noo648_out_len = w
}

fn ndb648_has_dquote(s: *int8, len: int64) -> int64 {
    if s == null_ptr() as *int8 { return 0 }
    if len < 2 { return 0 }
    let i: int64 = 0
    while i + 1 < len {
        if s[i] == 39 {
            if s[i + 1] == 39 { return 1 }
        }
        i = i + 1
    }
    return 0
}

// intern D1: body-copy met '' -> ' collapsing. Schrijft NUL-terminator
// (arena-copy, dus veilig; de zero-copy fast-path heeft die niet nodig —
// alle lezers gebruiken string_val_len). Returnt via globals i.v.m. het
// NC multi-return-beperkingspatroon (g_no290_elem_start/len-familie):
//   g_noo648_out_ptr  = arena-pointer (int64)
//   g_noo648_out_len  = gecollapste lengte
let g_noo648_out_ptr: int64 = 0
let g_noo648_out_len: int64 = 0

fn ndb648_unescape_copy(s: *int8, len: int64) -> void {
    if s == null_ptr() as *int8 { g_noo648_out_ptr = 0; g_noo648_out_len = 0; return }
    if len <= 0 { g_noo648_out_ptr = 0; g_noo648_out_len = 0; return }
    let buf: int64 = ndb_arena_alloc(len + 1)
    let r: int64 = 0
    let w: int64 = 0
    // Bug #46-discipline: vlakke dq-vlag i.p.v. diep geneste if/continue.
    while r < len {
        let c: int64 = s[r]
        let dq: int64 = 0
        if c == 39 {
            if r + 1 < len {
                if s[r + 1] == 39 { dq = 1 }
            }
        }
        if dq == 1 {
            ndb_byte_set(buf, w, 39)
            w = w + 1
            r = r + 2
        } else {
            ndb_byte_set(buf, w, c)
            w = w + 1
            r = r + 1
        }
    }
    ndb_byte_set(buf, w, 0)
    g_noo648_out_ptr = buf
    g_noo648_out_len = w
}


// intern: DEFAULT ARRAY[...]-vorm (twin-ladder intern-klasse). De
// string-vorm DEFAULT '{1,2}' werkt al via CONSTR_DEF_STR; ARRAY[1,2]
// viel door naar legacy skip -> syntax error op '['. Deze helper rendert
// de ARRAY[elem,...]-tokenstroom naar intern '{...}'-tekst (zelfde
// kanaal). Token-walker: INT/REAL/STRING/NULL/MINUS + geneste ARRAY
// ({{..}}-vorm). p.pos staat OP 'array' bij binnenkomst; bij return staat
// hij NA de matching ']'. cap: 2*text per element + separators.
fn sql1110_default_array_text(p: *SqlParser) -> *int8 {
    let cap1110: int64 = 256
    let buf1110: int64 = noodle_alloc(cap1110)
    let w1110: int64 = 0
    ndb_byte_set(buf1110, w1110, 123)          // '{'
    w1110 = w1110 + 1
    sql_parser_advance(p)                      // 'array'
    sql_parser_advance(p)                      // '['
    let d1110: int64 = 1
    let first1110: int64 = 1
    let guard1110: int64 = 0
    while d1110 > 0 && guard1110 < 4096 {
        guard1110 = guard1110 + 1
        let t1110: *SqlToken = sql_parser_peek(p)
        if t1110.token_type == TK_EOF {
            d1110 = 0
        } else {
            if t1110.token_type == TK_LBRACKET {
                d1110 = d1110 + 1
                if first1110 == 0 {
                    ndb_byte_set(buf1110, w1110, 44)
                    w1110 = w1110 + 1
                }
                ndb_byte_set(buf1110, w1110, 123)  // nested '{'
                w1110 = w1110 + 1
                first1110 = 1
                sql_parser_advance(p)
            } else {
                if t1110.token_type == TK_RBRACKET {
                    d1110 = d1110 - 1
                    if d1110 > 0 {
                        ndb_byte_set(buf1110, w1110, 125)  // nested '}'
                        w1110 = w1110 + 1
                        first1110 = 0
                    }
                    sql_parser_advance(p)
                } else {
                    if t1110.token_type == TK_COMMA {
                        // separator: komma byte
                        ndb_byte_set(buf1110, w1110, 44)
                        w1110 = w1110 + 1
                        first1110 = 1
                        sql_parser_advance(p)
                    } else {
                        if t1110.token_type == TK_OP_MINUS {
                            // MINUS vóór getal: rauw teken
                            if first1110 == 1 {
                                ndb_byte_set(buf1110, w1110, 45)
                                w1110 = w1110 + 1
                            }
                            sql_parser_advance(p)
                        } else {
                            // element-token: raw text. intern/648-D2:
                            // field-load .text[k] in een loop codegen't
                            // fout -> lokale lets vóór de loop (r857-idioom).
                            let et1110: *int8 = t1110.text
                            let etl1110: int64 = t1110.text_len
                            if first1110 == 1 {
                                let k1110: int64 = 0
                                while k1110 < etl1110 {
                                    ndb_byte_set(buf1110, w1110, et1110[k1110])
                                    w1110 = w1110 + 1
                                    k1110 = k1110 + 1
                                }
                                first1110 = 0
                            }
                            sql_parser_advance(p)
                        }
                    }
                }
            }
        }
        // groei-guard: 250 bytes marge
        if w1110 > cap1110 - 64 {
            cap1110 = cap1110 + 256
            let nb1110: int64 = noodle_alloc(cap1110)
            let z1110: int64 = 0
            while z1110 < w1110 {
                ndb_byte_set(nb1110, z1110, ndb_byte_get(buf1110, z1110))
                z1110 = z1110 + 1
            }
            buf1110 = nb1110
        }
    }
    ndb_byte_set(buf1110, w1110, 125)          // '}'
    w1110 = w1110 + 1
    ndb_byte_set(buf1110, w1110, 0)
    return buf1110 as *int8
}

fn ndb_alloc_string_node(text: *int8, text_len: int64) -> *AstNode {
    let node: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
    if ndb648_has_dquote(text, text_len) == 1 {
        ndb648_unescape_copy(text, text_len)
        node.string_val = g_noo648_out_ptr as *int8
        node.string_val_len = g_noo648_out_len
    } else {
        node.string_val = text
        node.string_val_len = text_len
    }
    return node
}

// intern: E''-variant — de body is in de LEXER al ge-decodeerd
// (escapes verwerkt, '' gecollapst door ndb865_decode_escapes), dus
// géén tweede ''-collapsing-ronde: die zou de correct gecollapste
// quotes foutief verdubbelen (E'it''s' -> "it''s"). Directe node.
fn ndb865_alloc_esc_node(text: *int8, text_len: int64) -> *AstNode {
    let node: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
    node.string_val = text
    node.string_val_len = text_len
    return node
}

// intern: N''-literal (PG AexprConst: SCONST met nationale prefix).
// Semantiek = gewone string (geen escape-processing), dus body is
// alléén ''-gecollapst — exact wat ndb_alloc_string_node al doet.
// Biedt pariteit voor Oracle-migratie-SQL en legacy-dumps. NULL =
// géén N''-vorm op deze positie (caller gaat door met de grammar).
fn ndb865_try_national(p: *SqlParser) -> *AstNode {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER { return null_ptr() }
    if tok.text_len != 1 { return null_ptr() }
    if tok.text == null_ptr() as *int8 { return null_ptr() }
    let b: int64 = ndb648_first_byte(tok.text)
    if b != 78 && b != 110 { return null_ptr() }
    let lit: *SqlToken = sql_parser_peek_n(p, 1)
    if lit.token_type != TK_STRING { return null_ptr() }
    sql_parser_advance(p)  // consume N
    let lit2: *SqlToken = sql_parser_peek(p)
    let node: *AstNode = ndb_alloc_string_node(lit2.text, lit2.text_len)
    sql_parser_advance(p)  // consume 'literal'
    return node
}

// intern: AST arena allocator — scope-stack. Elke statement-exec draait in
// een eigen scope (gelinkte lijst van regio's); geneste parses (view-expansie)
// bumpen gewoon mee in de actieve scope, dus er is GEEN globaal parse-slot
// (dat zou bij nesting clobberen). De caller bepaalt de levensduur:
//   ndb_arena_push()          -> nieuwe scope starten
//   ndb_arena_pop_free()      -> scope weggooien (DML / parse-error)
//   ndb_arena_pop_capture()   -> scope overdragen aan eigenaar (cache/cursor)
//   ndb_arena_merge()         -> exec-scoperegio's in eigenaar-arena hangen
// Regio-layout (int64 velden, raw byte-offsets i.v.m. NC cross-module
// struct-access limitatie):
//   +8  : cap      (bytes bruikbare data)
//   +16 : used     (bump-offset, start 32)
//   +24 : next     (volgende regio, 0 = einde)
// Data is 16-byte aligned (regio-start is malloc-aligned, header 32B).
let _ndb_arena_head: int64 = 0      // actieve scope-lijst (0 = lege scope)
let _ndb_arena_root: int64 = 0      // root-arena voor scope-loze allocs
let _ndb_arena_sp: int64 = 0        // scope-stackdiepte
let _ndb_arena_stack: *int64 = null_ptr()  // opgeslagen outer heads (64 max)
// intern b6: regio-freelist — parse-miss-pad calloc'd+free'd per uniek
// statement een 16-424KB regio (sample-profiler 24aug: 66% van samples in
// bzero). Hergebruik regio's; de arena data zelf is bump-allocated en
// wordt door sql_ast_alloc/expliciete init overschreven, dus calloc-
// semantiek is niet nodig — alleen de 32-byte header wordt herschreven.
let _ndb_arena_free: *int64 = null_ptr()   // freelist: free[0]=count, free[1..]=regio's
let _ndb_arena_free_cap: int64 = 64

fn ndb_arena_r64(p: int64, off: int64) -> int64 {
    let t: *int64 = ndb_ptr_add_bytes(p, off) as *int64
    return t[0]
}

fn ndb_arena_w64(p: int64, off: int64, v: int64) -> void {
    let t: *int64 = ndb_ptr_add_bytes(p, off) as *int64
    t[0] = v
}

// Bump size bytes uit de actieve scope (of root-arena als sp==0).
pub fn ndb_arena_alloc(size: int64) -> int64 {
    let sz: int64 = size
    if sz < 16 { sz = 16 }
    sz = sz + 15
    sz = sz - (sz % 16)

    let h: int64 = _ndb_arena_head
    if h != 0 {
        let used: int64 = ndb_arena_r64(h, 16)
        let cap: int64 = ndb_arena_r64(h, 8)
        if used + sz <= cap {
            let p: int64 = h + used
            ndb_arena_w64(h, 16, used + sz)
            return p
        }
    }

    // Nieuwe regio vooraan in de juiste lijst
    // intern b6: eerste regio klein (32 nodes); groei via chaining. De
    // oude 512-node eerste regio (212KB) werd per uniek statement
    // calloc'd (bzero 212KB = 66% van parse-miss samples) en direct weer
    // vrijgegeven.
    let cap2: int64 = 32 * 424
    if sz > cap2 { cap2 = sz }
    let r: int64 = 0
    // Freelist-pop: hergebruik een vrije regio met voldoende capaciteit
    if _ndb_arena_free != null_ptr() {
        let fc: int64 = _ndb_arena_free[0]
        let fi: int64 = 0
        while fi < fc {
            let cand: int64 = _ndb_arena_free[fi + 1]
            if ndb_arena_r64(cand, 8) >= cap2 {
                // swap-remove
                _ndb_arena_free[fi + 1] = _ndb_arena_free[fc]
                _ndb_arena_free[0] = fc - 1
                r = cand
                fi = fc
            } else {
                fi = fi + 1
            }
        }
    }
    if r == 0 {
        r = noodle_alloc(cap2 + 32) as int64
    }
    ndb_arena_w64(r, 8, cap2)
    // intern FIX: used = 32 (header) + sz — de eerste allocatie zelf moet
    // worden meegeteld, anders returned de volgende alloc hetzelfde adres
    // (overlap: AST-node over SqlParser heen — bewezen door ndb_mini2 SEGV).
    ndb_arena_w64(r, 16, 32 + sz)
    if _ndb_arena_sp == 0 {
        // Geen actieve scope: root-arena (bv. query_builder sql_ast_alloc).
        // Wordt vrijgegeven door ndb_arena_root_free (cache_clear / close).
        ndb_arena_w64(r, 24, _ndb_arena_root)
        _ndb_arena_root = r
    } else {
        ndb_arena_w64(r, 24, _ndb_arena_head)
        _ndb_arena_head = r
    }
    return r + 32
}

// Start een nieuwe scope. Bumps gaan naar een verse lijst; de outer head
// wordt bewaard op de stack.
pub fn ndb_arena_push() -> void {
    if _ndb_arena_stack == null_ptr() {
        _ndb_arena_stack = noodle_alloc(64 * 8) as *int64
    }
    if _ndb_arena_sp < 64 {
        _ndb_arena_stack[_ndb_arena_sp] = _ndb_arena_head
        _ndb_arena_sp = _ndb_arena_sp + 1
    }
    _ndb_arena_head = 0
}

// Geef de huidige scope vrij en herstel de outer head.
pub fn ndb_arena_pop_free() -> void {
    // intern b6: regio's naar de freelist i.p.v. free (per-statement
    // calloc/bzero-churn was 66% van parse-miss tijd)
    let r: int64 = _ndb_arena_head
    while r != 0 {
        let nxt: int64 = ndb_arena_r64(r, 24)
        ndb_arena_region_release(r)
        r = nxt
    }
    if _ndb_arena_sp > 0 {
        _ndb_arena_sp = _ndb_arena_sp - 1
        _ndb_arena_head = _ndb_arena_stack[_ndb_arena_sp]
    } else {
        _ndb_arena_head = 0
    }
}

// intern b6: regio terug naar de freelist (of free als de lijst vol is).
fn ndb_arena_region_release(r: int64) -> void {
    if _ndb_arena_free == null_ptr() {
        _ndb_arena_free = noodle_alloc((_ndb_arena_free_cap + 1) * 8) as *int64
        _ndb_arena_free[0] = 0
    }
    let fc: int64 = _ndb_arena_free[0]
    if fc < _ndb_arena_free_cap {
        _ndb_arena_free[fc + 1] = r
        _ndb_arena_free[0] = fc + 1
    } else {
        noodle_free(r)
    }
}

// Draag de huidige scope over aan een eigenaar (cache/cursor): herstel de
// outer head ZONDER de regio's vrij te geven. Retourneert de lijst (0=leeg).
pub fn ndb_arena_pop_capture() -> int64 {
    let arena: int64 = _ndb_arena_head
    if _ndb_arena_sp > 0 {
        _ndb_arena_sp = _ndb_arena_sp - 1
        _ndb_arena_head = _ndb_arena_stack[_ndb_arena_sp]
    } else {
        _ndb_arena_head = 0
    }
    return arena
}

// Prepend regio-lijst `arena` aan `owner` (merge). Retourneert de nieuwe
// owner-lijst. Gebruikt na exec op een cache-hit: exec-time nodes (view-
// expansie muteert gecachte AST's) moeten in de entry-arena leven.
pub fn ndb_arena_merge(arena: int64, owner: int64) -> int64 {
    if arena == 0 { return owner }
    if owner == 0 { return arena }
    let tail: int64 = arena
    let nxt: int64 = ndb_arena_r64(tail, 24)
    while nxt != 0 {
        tail = nxt
        nxt = ndb_arena_r64(tail, 24)
    }
    ndb_arena_w64(tail, 24, owner)
    return arena
}

// Geef een overgedragen arena-lijst vrij (cache-evict/clear/close).
pub fn ndb_arena_free_list(arena: int64) -> void {
    // intern b6: via de freelist (hergebruik)
    let r: int64 = arena
    while r != 0 {
        let nxt: int64 = ndb_arena_r64(r, 24)
        ndb_arena_region_release(r)
        r = nxt
    }
}

// Geef de root-arena vrij (scope-loze allocs, bv. query_builder).
pub fn ndb_arena_root_free() -> void {
    ndb_arena_free_list(_ndb_arena_root)
    _ndb_arena_root = 0
}

// intern: publieke arena-alloc voor query_builder (OrderItem e.d.) —
// zelfde alloc, expliciete naam voor cross-module extern-declaratie.
pub fn ndb_arena_alloc_for_qb(size: int64) -> int64 {
    return ndb_arena_alloc(size)
}

const _AST_NODE_BYTES: int64 = 544  // intern: +24 tsamp-slots (intern: 520): +24 like_escape_char/_len/_mode (intern: 496; intern: 480)

pub fn sql_ast_alloc(node_type: int64): *AstNode {
    let node: *AstNode = ndb_arena_alloc(_AST_NODE_BYTES) as *AstNode
    node.node_type = node_type
    node.name = null
    node.name_len = 0
    node.int_val = 0
    node.real_val = 0.0
    node.string_val = null
    node.string_val_len = 0
    node.op = 0
    node.left = null
    node.right = null
    node.children = null
    node.num_children = 0
    node.table_name = null
    node.table_name_len = 0
    node.from_table = null
    node.from_table_len = 0
    node.where_expr = null
    node.order_by = null
    node.num_order_by = 0
    node.group_by = null
    node.having_expr = null
    node.limit_val = 0
    node.has_limit = 0
    node.is_distinct = 0
    node.insert_mode = 0
    node.col_defs = null
    node.num_col_defs = 0
    node.join_table = null
    node.join_table_len = 0
    node.join_type = 0
    node.join_on = null
    node.offset_val = 0
    node.has_offset = 0
    node.case_whens = null
    node.case_thens = null
    node.num_case_pairs = 0
    node.next = null
    node.sort_col_name = null
    node.sort_col_name_len = 0
    node.sort_desc = 0
    node.asof_val = 0
    node.has_asof = 0
    node.from_alias = null
    node.from_alias_len = 0
    node.join_alias = null
    node.join_alias_len = 0
    // intern: select-item output alias initialiseren. De velden bestonden
    // (intern) maar werden HIER nooit ge-null'd — alleen de parser zet ze
    // bij een expliciete alias. Arena-hergebruik (intern b6 freelist zonder
    // zeroing) leverde dan stale item_alias/item_alias_len op niet-alias
    // items: de GROUP BY-colname-loop zag item_alias_len>0 en schreef een
    // garbage-pointer in rs.column_names -> strlen(0x1) SEGV in pg-wire
    // (ndb_api_col_name, c_char_p restype). 2-query remote kill: GIFT
    // (GROUP BY over join, in txn) -> COMMIT -> VICTIM (elke GROUP BY op
    // de vrijgekomen arena) crashte het hele serverproces.
    node.item_alias = null
    node.item_alias_len = 0
    // intern: multi-tabel FROM-slots
    node.extra_tables = null
    node.extra_aliases = null
    node.num_extra_tables = 0
    // intern: item_alias/item_alias_len MISTEN in deze init-lijst
    // (intern voegde de velden toe zonder ze hier te nullen). De arena-
    // regio's komen uit de intern b6-freelist en bevatten stale heap-
    // bytes: de alias-check (child.item_alias_len > 0) in de executor
    // las garbage, en exec_build_group_aggregate schreef die garbage als
    // kolomnaam-pointer (names[i] = 0x1) -> strlen(0x1) -> SIGSEGV in de
    // pg-wire render (state-afhankelijke 2-query remote kill).
    node.item_alias = null
    node.item_alias_len = 0
    // intern: RETURNING-slots initialiseren (intern-les: elk nieuw veld
    // MOET hier ge-null'd — arena-freelist hergebruikt zonder zeroing,
    // stale has_returning=1 zou elke kale DML een resultset geven).
    node.returning_items = null
    node.num_returning = 0
    node.has_returning = 0
    // intern: USING-slots initialiseren (intern-les: elk nieuw veld
    // MOET hier ge-null'd — arena-freelist hergebruikt zonder zeroing,
    // stale num_join_using>0 zou de SELECT *-merge op garbage draaien).
    node.join_using_cols = null
    node.num_join_using = 0
    // intern: DISTINCT ON-slots idem — stale num_distinct_on>0 zou elke
    // gewone query tot een per-key-dedup maken (stil verkeerd resultaat).
    node.don_exprs = null
    node.num_distinct_on = 0
    // intern: WITH TIES-flag (intern-les: ook hier init) — stale 1 zou
    // elke gelimiteerde query tot peer-expansie maken.
    node.limit_with_ties = 0
    // intern: lock-clause flag (intern-les: ook hier init) — stale
    // lock_mode zou elke SELECT onbedoeld tot lock-statement maken.
    node.lock_mode = 0
    // intern: grouping-sets slots (intern-les: elk nieuw veld MOET
    // hier ge-init — arena-freelist hergebruikt zonder zeroing, stale
    // num_gsets>0 zou élke GROUP BY multi-set draaien).
    node.gs_masks = null
    node.num_gsets = 0
    // intern: TABLESAMPLE-slots (0 = geen sampling)
    node.tsamp_pct_x10000 = 0
    node.tsamp_method = 0
    node.tsamp_seed = 0
    node.has_tsamp_seed = 0
    // intern: LIKE-escape slots (intern-les: elk nieuw veld MOET hier
    // ge-init — arena-freelist hergebruikt zonder zeroing, stale mode!=0
    // zou elke LIKE onbedoeld laten escapen). 0 = default backslash.
    node.like_escape_char = null
    node.like_escape_len = 0
    node.like_escape_mode = 0
    return node
}

// intern: Set .next field of an AstNode via raw pointer write.
// NC codegen cannot reliably handle struct pointer field assignment for
// pointers at high offsets, so we write to the raw memory directly.
// .next is at byte offset 288 in AstNode (296 bytes total).
fn sql_ast_set_next(node: *AstNode, next_val: *AstNode) {
    let p: *int64 = ndb_ptr_add_bytes(node as int64, 288) as *int64
    p[0] = next_val as int64
}

// ========================================
// PARSER STATE
// ============================================

type SqlParser = struct {
    tokens: *SqlToken,
    num_tokens: int64,
    pos: int64,
    error: int64,
    error_msg: *int8,
    next_param_idx: int64,
    depth: int64,
    // intern: expressie-diepte (guard in sql_parse_expr)
    expr_depth: int64,
    // intern: >0 = we parsen NU binnen een ARRAY[...]-constructor;
    // een geneste ARRAY[...]-constructor is illegaal in PG (42601,
    // orakel :54330 24sep: ARRAY[ARRAY[10,20],[30,40]] — alleen de
    // korte ARRAY[[..]]-vorm is legale multi-dim syntax).
    array_ctor_depth: int64,
}

// intern BEVINDING 1: unbounded recursion in sql_parse_primary kon
// stack-overflow crashen op diep geneste expressies (fuzzer bewijs:
// /tmp/noo136_deep.c). Guard-limiet 128 = ruim boven legale query-diepte,
// ver onder de stack-capaciteit (sql_parse_primary frame ~200 bytes).
// intern: het limiet geldt nu op EXPRESSIE-niveau (sql_parse_expr):
// per genest paar passeren we 8 frames (expr->or->and->not->comparison->
// additive->multiplicative->primary), dus 128 expr-diepte ~= 1000 C-frames
// — veilig onder de 8MB main-thread stack van de pg_wire-server, maar de
// primary-guard ALLEEN telde niet de NOT/CASE/functie-args recursie die
// sql_parse_primary omzeilt. Beide guards blijven: primary vangt de
// laatste redding, expr is de hoofdgrens (PG-model: max_stack_depth).
let _SQL_PARSE_MAX_DEPTH: int64 = 128
let _SQL_EXPR_MAX_DEPTH: int64 = 100

// intern: PG-pariteit — SQLSTATE 54001 "stack depth limit exceeded".
// De parser markeert dit via een uniek message-voorvoegsel; pg_wire
// classificeert dat naar 54001 (i.p.v. generiek 42601).
let _SQL_STACK_DEPTH_MSG: *int8 = "stack depth limit exceeded (max expression depth 100)"
// intern: fn-namen voor de |/ en ||/ prefix-desugar (statisch, lifetime
// = programma — zelfde patroon als _SQL_STACK_DEPTH_MSG).
let _NDB329_Sqrt_NAME: *int8 = "sqrt"
let _NDB329_Cbrt_NAME: *int8 = "cbrt"
// intern: array-subscript op paren-expressie ((array_agg(x))[1]) —
// desugar naar FUNCTION-node met deze naam (exec-dispatch op naam).
let _NDB697_ArraySub_NAME: *int8 = "array_sub"
// intern: statische naam voor de overlaps-desugar (zelfde patroon;
// geen lexer-keyword — kolomnaam `overlaps` blijft identifier).
let _NDB665_Overlaps_NAME: *int8 = "overlaps"
// intern: statische naam-strings voor bare current_date/
// current_timestamp desugar (zelfde patroon als intern: name-pointer
// moet blijven leven; tokenizer-text wordt hergebruikt/overschreven).
let _NDB445_CurrentDate_NAME: *int8 = "current_date"
let _NDB445_CurrentTimestamp_NAME: *int8 = "current_timestamp"
// intern: statische naam-strings voor de rest van de bare klok-familie
// (localtime / current_time / localtimestamp). Zelfde lifecycle-reden als
// intern: de naam-pointer moet buiten de tokenizer-text leven.
let _NDB714_Localtime_NAME: *int8 = "localtime"
let _NDB714_CurrentTime_NAME: *int8 = "current_time"
let _NDB714_Localtimestamp_NAME: *int8 = "localtimestamp"
let _NDB714_LocaltimeSfx_NAME: *int8 = "localtime("

fn sql_parser_init(tokens: *SqlToken, num_tokens: int64): *SqlParser {
    let p: *SqlParser = alloc(sizeof(SqlParser)) as *SqlParser
    sql_parser_init_inplace(p, tokens, num_tokens)
    return p
}

// intern: init in een reeds gealloceerde SqlParser (arena-geheugen)
fn sql_parser_init_inplace(p: *SqlParser, tokens: *SqlToken, num_tokens: int64) -> void {
    p.tokens = tokens
    p.num_tokens = num_tokens
    p.pos = 0
    p.error = 0
    p.error_msg = "no error"
    p.next_param_idx = 0
    p.depth = 0
    p.expr_depth = 0
    p.array_ctor_depth = 0
}

fn ndb_get_tokens(p: *SqlParser) -> *SqlToken {
    return p.tokens
}

fn sql_parser_peek(p: *SqlParser): *SqlToken {
    if p.pos >= p.num_tokens {
        return ndb_ptr_add_bytes(ndb_get_tokens(p), (p.num_tokens - 1) * 64) as *SqlToken
    }
    return ndb_ptr_add_bytes(ndb_get_tokens(p), p.pos * 64) as *SqlToken
}

fn sql_parser_peek_n(p: *SqlParser, n: int64): *SqlToken {
    let idx: int64 = p.pos + n
    if idx >= p.num_tokens {
        return ndb_ptr_add_bytes(ndb_get_tokens(p), (p.num_tokens - 1) * 64) as *SqlToken
    }
    return ndb_ptr_add_bytes(ndb_get_tokens(p), idx * 64) as *SqlToken
}

fn sql_parser_advance(p: *SqlParser): *SqlToken {
    let tok: *SqlToken = sql_parser_peek(p)
    if p.pos < p.num_tokens - 1 {
        p.pos = p.pos + 1
    }
    return tok
}

fn sql_parser_at_eof(p: *SqlParser): int64 {
    return sql_parser_peek(p).token_type == TK_EOF
}

fn sql_parser_match_kw(p: *SqlParser, kw_id: int64): int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_KEYWORD && tok.keyword_id == kw_id {
        sql_parser_advance(p)
        return 1
    }
    return 0
}

fn sql_parser_check_kw(p: *SqlParser, kw_id: int64): int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    return tok.token_type == TK_KEYWORD && tok.keyword_id == kw_id
}

fn sql_parser_check_kw_n(p: *SqlParser, n: int64, kw_id: int64): int64 {
    let tok: *SqlToken = sql_parser_peek_n(p, n)
    return tok.token_type == TK_KEYWORD && tok.keyword_id == kw_id
}

fn sql_parser_match_tt(p: *SqlParser, tt: int64): int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == tt {
        sql_parser_advance(p)
        return 1
    }
    return 0
}

fn sql_parser_check_tt(p: *SqlParser, tt: int64): int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    return tok.token_type == tt
}

fn sql_parser_set_error(p: *SqlParser, msg: *int8): void {
    p.error = 1
    p.error_msg = msg
    // intern: specifieke parse-fout bewaren voor de caller — de executor
    // zet anders een generiek "SQL parse error" in het resultset, en
    // pg_wire kan dan geen 54001 (stack depth) classificeren.
    _ndb_last_parse_error_msg = msg
}

// intern: NULLS FIRST / NULLS LAST na ASC/DESC in ORDER BY.
// NULLS/FIRST/LAST zijn in PG UNRESERVED keywords — we matchen ze hier op
// identifier-tekst i.p.v. ze als lexer-keyword toe te voegen, zodat kolommen/
// aliassen die zo heten niet breken. Root cause intern: NULLS bleef als
// TK_IDENTIFIER staan waardoor sql_parser_match_kw(KW_LIMIT) faalde en
// LIMIT stil wegviel (trailing tokens worden getolereerd).
// Return: 0 = geen NULLS, 1 = NULLS FIRST, 2 = NULLS LAST,
//         -1 = syntaxfout (NULLS zonder FIRST/LAST).
fn sql_parse_ob_nulls(p: *SqlParser) -> int64 {
    let nt: *SqlToken = sql_parser_peek(p)
    if nt.token_type != TK_IDENTIFIER { return 0 }
    if nt.text_len == 5 && sql_iequals_str(nt.text, "nulls", 5) == 1 {
        sql_parser_advance(p)
        let fl: *SqlToken = sql_parser_peek(p)
        if fl.token_type == TK_IDENTIFIER {
            if fl.text_len == 5 && sql_iequals_str(fl.text, "first", 5) == 1 {
                sql_parser_advance(p)
                return 1
            }
            if fl.text_len == 4 && sql_iequals_str(fl.text, "last", 4) == 1 {
                sql_parser_advance(p)
                return 2
            }
        }
        return 0 - 1
    }
    return 0
}

// ========================================
// PARSE: identifier -> name pointer + length
// Returns true and sets out_name/out_len if success
// ========================================

// intern: alias-skip zonder null-deref. De oude aanroep
// sql_parse_identifier(p, null, null) schrijft out_name[0]/out_len[0]
// naar adres 0 zodra de alias een TK_IDENTIFIER is (NC codegen heeft
// geen null-guard) -> segfault of "expected identifier"-parse-fout.
fn sql_skip_identifier(p: *SqlParser): int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        sql_parser_advance(p)
        return 1
    }
    return 0
}

fn sql_parse_identifier(p: *SqlParser, out_name: **int8, out_len: *int64): int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        out_name[0] = tok.text
        out_len[0] = tok.text_len
        sql_parser_advance(p)
        return 1
    }
    // Some keywords can be used as identifiers in some contexts
    sql_parser_set_error(p, "expected identifier")
    return 0
}

// intern: schema-gekwalificeerde tabelreferenties ([db.]schema.tabel).
// PG-resolutie op één schema-niveau: NDB kent alleen het "public"-achtige
// default-schema, dus wordt de kwalificatie gestript: FROM public.moves ->
// tabel "moves". De parser weet alleen: het deel ná de laatste '.' is de
// tabelnaam; semantische routing (pg_catalog als ge-emuleerde catalog in de
// pg-wire-laag) doet de server, hier wordt alléén syntactisch 2/3-delig
// gestript. Out-params via noodle_alloc-scratch (sec_expect_ident-patroon:
// *int64 voor naam-ptr + len, intern-les géén out-params via veld-pointers).
// Retourneert 1 bij succes (naam-ptr in out_name[0], len in out_len[0]).
pub fn sql_parse_table_ref(p: *SqlParser, out_name: *int64, out_len: *int64): int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER { return 0 }
    out_name[0] = tok.text as int64
    out_len[0] = tok.text_len
    sql_parser_advance(p)
    let parts: int64 = 1
    // Kwalificatie-lus: zolang DOT + IDENTIFIER volgt, schuift de naam door
    // naar het laatste deel. "public" . "moves" -> "moves";
    // "db" . "public" . "moves" -> "moves".
    while parts < 3 {
        if sql_parser_check_tt(p, TK_DOT) == 0 { return 1 }
        // Lookahead: dot zonder identifier daarna hoort hier niet — niet
        // consumen (caller-wijze errors blijven werken).
        let nx: *SqlToken = sql_parser_peek_n(p, 1)
        if nx.token_type != TK_IDENTIFIER { return 1 }
        sql_parser_advance(p)  // consume '.'
        let t2: *SqlToken = sql_parser_peek(p)
        out_name[0] = t2.text as int64
        out_len[0] = t2.text_len
        sql_parser_advance(p)
        parts = parts + 1
    }
    return 1
}

// ========================================
// PARSE: Expression tree (recursive descent)
// ========================================
// Precedence (low to high):
//   OR
//   AND
//   NOT
//   comparison (=, !=, <, >, <=, >=, IS, IN, BETWEEN, LIKE)
//   additive (+, -)
//   multiplicative (*, /, %)
//   primary (literal, column, function, parenthesized)

// intern-attz-expr: AT TIME ZONE / COLLATE op expr-niveau.
// AT TIME ZONE lexed als 3 opeenvolgende identifiers (geen keywords).
// <ts> AT TIME ZONE <zone> desugart naar timezone(<zone>, <ts>).
// COLLATE <naam> is binary compare = NDB-default: no-op consume.
// Save/restore van p.pos: bij mismatch exact terug (geen side-effects
// want peek/advance raken alleen de pos aan).
fn sql_parse_attz658(p: *SqlParser, left: *AstNode) -> *AstNode {
    let save0: int64 = p.pos
    let t1: *SqlToken = sql_parser_peek(p)
    if t1.token_type != TK_IDENTIFIER { return left }
    if t1.text_len != 2 { return left }
    let a0: int64 = ndb_byte_get(t1.text, 0)
    let a1: int64 = ndb_byte_get(t1.text, 1)
    if (a0 != 65 && a0 != 97) || (a1 != 84 && a1 != 116) {
        p.pos = save0
        return left
    }
    // AT — check TIME ZONE
    sql_parser_advance(p)
    let t2: *SqlToken = sql_parser_peek(p)
    if t2.token_type != TK_IDENTIFIER || t2.text_len != 4 {
        p.pos = save0
        return left
    }
    let m0: int64 = ndb_byte_get(t2.text, 0)
    if m0 != 84 && m0 != 116 {
        p.pos = save0
        return left
    }
    sql_parser_advance(p)
    let t3: *SqlToken = sql_parser_peek(p)
    if t3.token_type != TK_IDENTIFIER || t3.text_len != 4 {
        p.pos = save0
        return left
    }
    let z0: int64 = ndb_byte_get(t3.text, 0)
    if z0 != 90 && z0 != 122 {
        p.pos = save0
        return left
    }
    sql_parser_advance(p)
    let zarg: *AstNode = sql_parse_primary(p)
    if p.error != 0 { return left }
    let fc: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
    fc.name = "timezone"
    fc.name_len = 8
    fc.op = 658
    fc.left = zarg
    sql_ast_set_next(zarg, left)
    fc.int_val = 2
    return fc
}

// intern: sql_parse_collate658 is VERVANGEN door sql_parse_collate841 op
// primary-postfix-niveau (zie aldaar). Het oude expr-niveau-pad at STIL
// 7-letter c-identifiers op ('b' created -> kolomnaam weg) en zag de clause
// pas ná vergelijkingsoperator-consumptie ('a' COLLATE "C" < 'B' -> 42601
// trailing token — het oorspronkelijke intern-symptoom).

// intern r2c: COLLATE ná een boolean-predicaat (IN/LIKE/BETWEEN/REGEX/
// IS NULL/comparison) — PG: collations are not supported by type boolean
// (42804). Herstelt ook de sweep-vorm 'a' IN (...) COLLATE "C" die eerst
// als alias verdween (stil True) of als trailing token 42601 gaf.
fn sql841_collate_bool_check(p: *SqlParser, node: *AstNode) -> *AstNode {
    if node == null_ptr() as *AstNode { return node }
    if p.error != 0 { return node }
    // Alleen als hier werkelijk COLLATE <identifier> volgt.
    let t1: *SqlToken = sql_parser_peek(p)
    if t1.token_type != TK_IDENTIFIER { return node }
    if t1.text_len != 7 { return node }
    if t1.text == null_ptr() as *int8 { return node }
    if sql_iequals_str(t1.text, "collate", 7) != 1 { return node }
    let nm: *SqlToken = sql_parser_peek_n(p, 1)
    if nm.token_type != TK_IDENTIFIER { return node }
    // Boolean-predicaat-types (comparison-resultaat is AST_EXPR_BINARY
    // met vergelijkings-op, maar IN/LIKE/BETWEEN/REGEX/IS zijn eigen
    // node-types): exact de set die PG luid afwijst.
    let nt: int64 = node.node_type
    if nt == AST_EXPR_IN || nt == AST_EXPR_LIKE || nt == AST_EXPR_ILIKE
        || nt == AST_EXPR_BETWEEN || nt == AST_EXPR_REGEX
        || nt == AST_EXPR_IS_NULL {
        sql_parser_advance(p)  // COLLATE
        sql_parser_advance(p)  // naam (identifier, gecontroleerd)
        sql_parser_set_error(p, "collations are not supported by type boolean")
        return node
    }
    return node
}

pub fn sql_parse_expr(p: *SqlParser): *AstNode {
    // intern: expressie-diepte-guard (PG-model). Elk recursief expressie-
    // constructiepad (paren, NOT-keten, CASE/CAST, functie-args, subqueries,
    // unair +/-) passeert hier of door sql_parse_primary; de primary-guard
    // alleen telde géén frames van de NOT/keten-paden. Grens 100 expressie-
    // niveaus ~= 800 C-frames (paren) — ruim binnen de stack, en boven elke
    // realistische legale query (PG's eigen limiet zit op ~10k paren via
    // max_stack_depth 2MB; wij houden het bewust strakker).
    // Error-pad: NON-NULL error-node (zelfde conventie als "unexpected
    // token") — callers als sql_parse_select copiëren het item zonder
    // null-check (historisch "non-fatal" comment), null = SEGV (intern).
    p.expr_depth = p.expr_depth + 1
    if p.expr_depth > _SQL_EXPR_MAX_DEPTH {
        p.expr_depth = p.expr_depth - 1
        p.error = 1
        p.error_msg = _SQL_STACK_DEPTH_MSG
        _ndb_last_parse_error_msg = _SQL_STACK_DEPTH_MSG
        return sql_ast_alloc(AST_EXPR_NULL)
    }
    let result: *AstNode = sql_parse_or(p)
    // intern r2c: COLLATE op boolean-predicaat-resultaat (IN/LIKE/
    // BETWEEN/REGEX/comparison). PG's c_expr-COLLATE pakt deze vormen
    // NIET — daar valt COLLATE op het boolean-resultaat en faalt de
    // type-check luid: 42804 boolean. We detecteren hem hier op expr-
    // niveau (na de OR-parse) en geven de exacte orakel-fout.
    if p.error == 0 {
        result = sql841_collate_bool_check(p, result)
    }
    // intern: AT TIME ZONE-postfix (laagste precedence). COLLATE is
    // verhuisd naar primary-postfix (intern) — daar bindt hij vóór de
    // vergelijkingsoperator, zoals PG's grammar (a_expr COLLATE is een
    // ColId-postfix die op c_expr-niveau bindt).
    while p.error == 0 {
        let before: int64 = p.pos
        let r1: *AstNode = sql_parse_attz658(p, result)
        if p.pos == before { break }
        result = r1
    }
    p.expr_depth = p.expr_depth - 1
    return result
}

fn sql_parse_or(p: *SqlParser): *AstNode {
    let left: *AstNode = sql_parse_and(p)
    if p.error != 0 { return left }
    while sql_parser_check_kw(p, KW_OR) {
        sql_parser_advance(p)
        let right: *AstNode = sql_parse_and(p)
        if p.error != 0 { return left }
        let node: *AstNode = sql_ast_alloc(AST_EXPR_OR)
        node.left = left
        node.right = right
        left = node
    }
    return left
}

fn sql_parse_and(p: *SqlParser): *AstNode {
    let left: *AstNode = sql_parse_not(p)
    if p.error != 0 { return left }
    while sql_parser_check_kw(p, KW_AND) {
        sql_parser_advance(p)
        let right: *AstNode = sql_parse_not(p)
        if p.error != 0 { return left }
        let node: *AstNode = sql_ast_alloc(AST_EXPR_AND)
        node.left = left
        node.right = right
        left = node
    }
    return left
}

// intern: USING (a, b, ...) desugar naar een equijoin-AST:
//   USING (a,b)  ==  ON <l>.a = <r>.a AND <l>.b = <r>.b
// <l>/<r> zijn de werkelijke tabel-/alias-namen van beide zijden:
//   left  = from_alias   indien aanwezig, anders from_table
//   right = join_alias   indien aanwezig, anders join_table
// De executor evalueert de resulterende join_on exact als een hand-
// geschreven ON (hash-join fast path, exec_expr_cols_exist 42703-
// validatie, exec_static_type_error) — dus R3a/R3b (kolom niet in BEIDE
// tabellen) geven dezelfde 42703 als PG.
// Bouw-stijl: arena ptr/len paren ([2k]=naam-ptr, [2k+1]=len) in
// join_using_cols, zelfde shape als extra_tables (intern). Vlakke
// while + sequentiële ifs (Bug #46-discipline).
fn sql_parse_join_using(p: *SqlParser, node: *AstNode) -> void {
    // USING is al geconsumeerd door de caller (sql_parser_match_kw).
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        sql_parser_set_error(p, "intern: expected ( after USING")
        return
    }
    // kolomlijst: arena-array [2k]=ptr, [2k+1]=len
    let ucols: *int64 = ndb_arena_alloc(16 * 16) as *int64
    let un: int64 = 0
    let uk: int64 = 0
    while uk < 16 {
        ndb_arr_set(ucols, uk, 0)
        uk = uk + 1
    }
    let utok: *SqlToken = sql_parser_peek(p)
    if utok.token_type != TK_IDENTIFIER {
        sql_parser_set_error(p, "intern: expected column name in USING list")
        return
    }
    // first-wins side-namen vastleggen vóór de loop
    let lname: *int8 = node.from_table
    let llname_len: int64 = node.from_table_len
    if node.from_alias_len > 0 {
        if node.from_alias != null_ptr() as *int8 {
            lname = node.from_alias
            llname_len = node.from_alias_len
        }
    }
    let rname: *int8 = node.join_table
    let rrname_len: int64 = node.join_table_len
    if node.join_alias_len > 0 {
        if node.join_alias != null_ptr() as *int8 {
            rname = node.join_alias
            rrname_len = node.join_alias_len
        }
    }
    while un < 16 {
        let ct: *SqlToken = sql_parser_peek(p)
        if ct.token_type != TK_IDENTIFIER { break }
        ndb_arr_set(ucols, un * 2, ct.text as int64)
        ndb_arr_set(ucols, un * 2 + 1, ct.text_len)
        un = un + 1
        sql_parser_advance(p)
        if sql_parser_check_tt(p, TK_COMMA) {
            sql_parser_advance(p)
        } else {
            break
        }
    }
    if un == 0 {
        sql_parser_set_error(p, "intern: expected column name in USING list")
        return
    }
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        sql_parser_set_error(p, "intern: expected ) after USING column list")
        return
    }
    node.join_using_cols = ucols
    node.num_join_using = un
    // desugar: conjunction van (l.col = r.col)
    let acc: int64 = 0  // int64 chain-walk (intern)
    let ui: int64 = 0
    while ui < un {
        let cptr: *int8 = ndb_arr_get(ucols, ui * 2) as *int8
        let clen: int64 = ndb_arr_get(ucols, ui * 2 + 1)
        // l.<col>
        let lcol: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
        lcol.name = cptr
        lcol.name_len = clen
        lcol.table_name = lname
        lcol.table_name_len = llname_len
        // r.<col>
        let rcol: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
        rcol.name = cptr
        rcol.name_len = clen
        rcol.table_name = rname
        rcol.table_name_len = rrname_len
        // l.col = r.col
        let eq: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        eq.op = TK_OP_EQ
        eq.left = lcol
        eq.right = rcol
        if acc == 0 {
            acc = eq as int64
        } else {
            let andn: *AstNode = sql_ast_alloc(AST_EXPR_AND)
            andn.left = acc as *AstNode
            andn.right = eq
            acc = andn as int64
        }
        ui = ui + 1
    }
    node.join_on = acc as *AstNode
}

fn sql_parse_not(p: *SqlParser): *AstNode {
    // intern: de NOT-keten (NOT NOT NOT ...) recurseert direct in
    // sql_parse_not zonder sql_parse_expr of sql_parse_primary te passeren
    // — beide guards werden gebypassed (unbounded). Meet deze zelf-
    // recursie expliciet mee op expr_depth.
    if sql_parser_check_kw(p, KW_NOT) {
        p.expr_depth = p.expr_depth + 1
        if p.expr_depth > _SQL_EXPR_MAX_DEPTH {
            p.expr_depth = p.expr_depth - 1
            p.error = 1
            p.error_msg = _SQL_STACK_DEPTH_MSG
            _ndb_last_parse_error_msg = _SQL_STACK_DEPTH_MSG
            return sql_ast_alloc(AST_EXPR_NULL)
        }
        sql_parser_advance(p)
        let child: *AstNode = sql_parse_not(p)
        p.expr_depth = p.expr_depth - 1
        if p.error != 0 { return child }
        let node: *AstNode = sql_ast_alloc(AST_EXPR_NOT)
        node.left = child
        return node
    }
    return sql_parse_comparison(p)
}

// intern r2: row-args -> platte arg-keten. Hulpfn met early returns
// (codegen-veilig: geen lokale pointer-herassign in if-zonder-else —
// het r1-patroon corrumpeerde de row-node via promoted-store).
fn noo665_args_head(row_or_expr: *AstNode) -> *AstNode {
    if row_or_expr == null_ptr() as *AstNode { return row_or_expr }
    if row_or_expr.node_type != AST_EXPR_ROW { return row_or_expr }
    return row_or_expr.left
}

// intern r2: laatste node van een .next-keten (zelfde while-walk als
// sql804_parse_row_body — bewezen productiepatroon).
fn noo665_chain_tail(head: *AstNode) -> *AstNode {
    let t: *AstNode = head
    while t.next != null_ptr() as *AstNode {
        t = t.next
    }
    return t
}

// intern r3: rhs (d3,d4)::text komt uit sql_parse_primary als CAST(ROW)
// (postfix-lus wikkelt :: vóór onze hook de node ziet). Row zit in .left.
// Early-return helpers (r2-patroon): geen pointer-herassign in if-zonder-else.
fn noo665_rhs_row(rhs: *AstNode) -> *AstNode {
    if rhs == null_ptr() as *AstNode { return rhs }
    if rhs.node_type != AST_EXPR_CAST { return rhs }
    return rhs.left
}

// r3: de cast-node zelf (voor hergebruik op het predicaat); geen cast -> null.
fn noo665_rhs_cast(rhs: *AstNode) -> *AstNode {
    if rhs == null_ptr() as *AstNode { return null_ptr() as *AstNode }
    if rhs.node_type != AST_EXPR_CAST { return null_ptr() as *AstNode }
    return rhs
}

// intern r2 (d28ccd67): postfix ISNULL/NOTNULL op comparison-niveau.
// Oracle-bewezen binding (PG18 :54330, 20sep):
//   A = B ISNULL  -> (A = B) ISNULL    (postfix op vergelijkingsRESULTAAT)
//   A ISNULL = B  -> (A ISNULL) = B    (postfix bindt vóór de operator)
// Vergelijkbaar met PG's a_expr ISNULL-productie. Retourneert 1 als er
// een postfix is geconsumeerd (caller wikkelt), 0 = geen postfix.
fn sql753_postfix_peek(p: *SqlParser) -> int64 {
    let t753: *SqlToken = sql_parser_peek(p)
    if t753.token_type != TK_IDENTIFIER { return 0 }
    if t753.text == null_ptr() as *int8 { return 0 }
    if t753.text_len == 6 {
        if sql_iequals_str(t753.text, "isnull", 6) == 1 { return 1 }
    }
    if t753.text_len == 7 {
        if sql_iequals_str(t753.text, "notnull", 7) == 1 { return 2 }
    }
    return 0
}

// intern r2: verbruik het gepeekte ISNULL/NOTNULL-token en wikkel node.
// kind: 1 = ISNULL (op 0), 2 = NOTNULL (op 1).
fn sql753_postfix_wrap(p: *SqlParser, node: *AstNode, kind: int64) -> *AstNode {
    sql_parser_advance(p)  // consume ISNULL/NOTNULL
    let n: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
    n.left = node
    if kind == 2 { n.op = 1 } else { n.op = 0 }
    return n
}

// intern r2: IS-familie-postfix op comparison-niveau (A = B IS [NOT]
// NULL / IS [NOT] TRUE / IS [NOT] FALSE / IS [NOT] UNKNOWN / IS [NOT]
// DISTINCT FROM). Spiegel van de IS-tak in comparison_core, maar dan op
// het al-geparseerde linker-resultaat. Top-level helper (intern: fn in
// fn-body = stille codegen-corruptie).
fn sql753_is_tail(p: *SqlParser, node: *AstNode) -> *AstNode {
    sql_parser_advance(p)  // consume IS
    let is_not: int64 = 0
    if sql_parser_match_kw(p, KW_NOT) { is_not = 1 }
    if sql_parser_match_kw(p, KW_NULL) {
        let n: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
        n.left = node
        if is_not { n.op = 1 } else { n.op = 0 }
        return n
    }
    if sql_parser_match_kw(p, KW_UNKNOWN) {
        // intern: type-gecheckte code 14/15 i.p.v. legacy-alias 2/3 —
        // PG 18.1 geeft x IS UNKNOWN op non-bool 42804 "argument of IS
        // UNKNOWN must be type boolean" (UNKNOWN is géén typing-alias
        // van NULL); de waarheidstabel blijft operand-is-NULL.
        let n: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
        n.left = node
        if is_not { n.op = 15 } else { n.op = 14 }
        return n
    }
    // intern: IS [NOT] TRUE / IS [NOT] FALSE — op 6..9 (executor
    // static-type-checkt sinds intern de operand: PG 42804 "argument
    // of IS TRUE must be type boolean, not type <T>" op non-bool).
    if sql_parser_match_kw(p, KW_TRUE) {
        let n: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
        n.left = node
        if is_not { n.op = 7 } else { n.op = 6 }
        return n
    }
    if sql_parser_match_kw(p, KW_FALSE) {
        let n: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
        n.left = node
        if is_not { n.op = 9 } else { n.op = 8 }
        return n
    }
    if sql_parser_match_kw(p, KW_DISTINCT) {
        if sql_parser_match_kw(p, KW_FROM) == 0 {
            sql_parser_set_error(p, "expected FROM after IS DISTINCT")
            return node
        }
        let dright: *AstNode = sql_parse_additive(p)
        if p.error != 0 { return node }
        let dnode: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        dnode.left = node
        dnode.right = dright
        if is_not { dnode.op = TK_OP_NDFT + 1 } else { dnode.op = TK_OP_NDFT }
        return dnode
    }
    sql_parser_set_error(p, "expected NULL after IS")
    return node
}

// intern r2: vergelijkingsoperator-voortzetting ná een postfix
// (A ISNULL = B). Rechter-operand via additive; kwantoren (ANY/ALL)
// blijven in comparison_core — hier alleen de kale operator.
fn sql753_op_tail(p: *SqlParser, node: *AstNode, op: int64) -> *AstNode {
    sql_parser_advance(p)  // consume operator
    let right: *AstNode = sql_parse_additive(p)
    if p.error != 0 { return node }
    // intern row-vergelijking (spiegel van comparison_core)
    if node.node_type == AST_EXPR_ROW && right.node_type == AST_EXPR_ROW {
        return sql804_row_desugar(p, op, node, right)
    }
    let bnode: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
    bnode.op = op
    bnode.left = node
    bnode.right = right
    return bnode
}


pub fn sql_parse_comparison(p: *SqlParser): *AstNode {
    // intern r2 (d28ccd67): buitenlus — postfix ISNULL/NOTNULL en de
    // IS-familie op het complete comparison-resultaat, en een voortzetting
    // van vergelijkingsoperatoren ná een postfix. Oracle-bewezen binding
    // (PG18 :54330, 20sep):
    //   A = B ISNULL   -> (A = B) ISNULL      (postfix op resultaat)
    //   A ISNULL = B   -> (A ISNULL) = B      (postfix bindt vóór operator)
    //   A = B IS NULL  -> (A = B) IS NULL     (IS-familie idem)
    //   A = B ISNULL = C -> ((A = B) ISNULL) = C (links-associatief)
    // Voorheen: de comparison-takken retourneerden direct en het
    // postfix-token viel door naar de alias-parser (intern-klasse in
    // comparison-context) of gaf trailing 42601.
    let c753: *AstNode = sql_parse_comparison_core(p)
    if p.error != 0 { return c753 }
    while p.error == 0 {
        let k753: int64 = sql753_postfix_peek(p)
        if k753 != 0 {
            c753 = sql753_postfix_wrap(p, c753, k753)
        } else {
            let t753: *SqlToken = sql_parser_peek(p)
            if t753.token_type == TK_KEYWORD && t753.keyword_id == KW_IS {
                c753 = sql753_is_tail(p, c753)
            } else {
                if t753.token_type == TK_OP_EQ || t753.token_type == TK_OP_NE
                    || t753.token_type == TK_OP_LT || t753.token_type == TK_OP_GT
                    || t753.token_type == TK_OP_LE || t753.token_type == TK_OP_GE {
                    c753 = sql753_op_tail(p, c753, t753.token_type)
                } else {
                    break
                }
            }
        }
    }
    return c753
}

fn sql_parse_comparison_core(p: *SqlParser): *AstNode {
    // intern: EXISTS (SELECT ...) — prefix-predicaat. MOET vóór de
    // additive-parse: anders consumes sql_parse_additive het EXISTS-
    // keyword als column-naam en error't op het direct volgende (.
    // (Dat was exact de oorzaak van de oorspronkelijke 42601.)
    let etok: *SqlToken = sql_parser_peek(p)
    if etok.token_type == TK_KEYWORD && etok.keyword_id == KW_EXISTS {
        sql_parser_advance(p)  // consume EXISTS
        if sql_parser_match_tt(p, TK_LPAREN) == 0 {
            sql_parser_set_error(p, "intern: expected ( after EXISTS")
            return sql_ast_alloc(AST_EXPR_NULL)
        }
        // intern: óók (WITH ... SELECT ...) — helper consumed de
        // sluitende ')' zélfe, daarna bestaat de subquery-AST.
        let esub: *AstNode = null_ptr()
        if sql_parser_check_kw(p, KW_WITH) == 1 {
            esub = noo1105_subquery_with(p)
            if esub == null_ptr() {
                return sql_ast_alloc(AST_EXPR_NULL)
            }
            sql_parser_match_tt(p, TK_RPAREN)
        } else {
            if sql_parser_check_kw(p, KW_SELECT) == 0 {
                sql_parser_set_error(p, "intern: expected SELECT in EXISTS subquery")
                return sql_ast_alloc(AST_EXPR_NULL)
            }
            esub = sql620_parse_subquery(p)
            if p.error != 0 { return sql_ast_alloc(AST_EXPR_NULL) }
            sql_parser_match_tt(p, TK_RPAREN)
        }
        if p.error != 0 { return sql_ast_alloc(AST_EXPR_NULL) }
        sql_parser_match_tt(p, TK_RPAREN)
        let enode: *AstNode = sql_ast_alloc(AST_EXPR_IN)
        enode.right = esub
        enode.op = 0
        enode.int_val = -4  // EXISTS-marker (geen left-operand)
        return enode
    }

    let left: *AstNode = sql_parse_additive(p)
    if p.error != 0 { return left }

    // intern r2: (e1,e2) OVERLAPS (e3,e4) — look-ahead op identifier
    // 'overlaps' (geen lexer-keyword; kolomnaam blijft identifier).
    // Desugar: FUNCTION overlaps(s1,e1,s2,e2) met platte arg-keten.
    let ov665_tok: *SqlToken = sql_parser_peek(p)
    if ov665_tok.token_type == TK_IDENTIFIER {
        if ov665_tok.text_len == 8 {
            if ov665_tok.text != null_ptr() as *int8 {
                if sql_iequals_str(ov665_tok.text, "overlaps", 8) == 1 {
                    sql_parser_advance(p)
                    let ov665_rhs: *AstNode = sql_parse_primary(p)
                    if p.error != 0 { return ov665_rhs }
                    if ov665_rhs == null_ptr() as *AstNode {
                        sql_parser_set_error(p, "intern: syntax error, expected ( before OVERLAPS operand")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                    // r3: rhs kan CAST(ROW) zijn ((d3,d4)::text — postfix-lus
                    // draait binnen sql_parse_primary). Row zit in .left;
                    // cast-node bewaren voor hergebruik op het predicaat.
                    let ov665_row: *AstNode = noo665_rhs_row(ov665_rhs)
                    if ov665_row == null_ptr() as *AstNode {
                        sql_parser_set_error(p, "intern: syntax error, expected ( before OVERLAPS operand")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                    if ov665_row.node_type != AST_EXPR_ROW {
                        sql_parser_set_error(p, "intern: syntax error, expected ( before OVERLAPS operand")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                    let ov665_fn: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                    ov665_fn.name = _NDB665_Overlaps_NAME
                    ov665_fn.name_len = 8
                    let ov665_l: *AstNode = noo665_args_head(left)
                    let ov665_r: *AstNode = ov665_row.left
                    if ov665_l == null_ptr() as *AstNode {
                        ov665_fn.left = ov665_r
                    } else {
                        let ov665_tail: *AstNode = noo665_chain_tail(ov665_l)
                        ov665_tail.next = ov665_r
                        ov665_fn.left = ov665_l
                    }
                    ov665_fn.int_val = 4
                    // intern r3: had de rhs een cast ((d3,d4)::text), dan
                    // bindt die in PG aan het HELE predicaat (orakel 14sep:
                    // 'true' als tekst, niet 42883 overlaps(...,text)).
                    // Hergebruik de cast-node: herparent .left naar de fn.
                    let ov665_wrap: *AstNode = noo665_rhs_cast(ov665_rhs)
                    if ov665_wrap != null_ptr() as *AstNode {
                        ov665_wrap.left = ov665_fn
                        return sql_parse_primary_postfix(p, ov665_wrap)
                    }
                    return sql_parse_primary_postfix(p, ov665_fn)
                }
            }
        }
    }

    let tok: *SqlToken = sql_parser_peek(p)

    // intern: regex-operators ~ ~* !~ !~* — comparison-niveau (zelfde
    // precedence als LIKE/PG:onder =, boven AND). Was géén token: de
    // operator verdween stil uit de tokenstroom (zie tokenizer-comment).
    if tok.token_type == TK_OP_REGEX_MATCH || tok.token_type == TK_OP_REGEX_IMATCH
        || tok.token_type == TK_OP_REGEX_NMATCH || tok.token_type == TK_OP_REGEX_INMATCH {
        let re_op: int64 = tok.token_type
        sql_parser_advance(p)
        let re_pat: *AstNode = sql_parse_additive(p)
        if p.error != 0 { return left }
        let re_node: *AstNode = sql_ast_alloc(AST_EXPR_REGEX)
        re_node.left = left
        re_node.right = re_pat
        re_node.op = re_op
        if re_op == TK_OP_REGEX_NMATCH || re_op == TK_OP_REGEX_INMATCH {
            re_node.int_val = 1
        } else {
            re_node.int_val = 0
        }
        return re_node
    }

    // intern: [NOT] SIMILAR TO '<pat>' — PG-semantiek: subject matcht het
    // SQL-achtige patroon (translate: % -> .*, _ -> ., rest POSIX-ERE).
    if sql_parser_check_kw(p, KW_SIMILAR) {
        sql_parser_advance(p)  // SIMILAR
        if sql_parser_match_kw(p, KW_TO) == 0 {
            sql_parser_set_error(p, "expected TO after SIMILAR")
            return left
        }
        let st_pat: *AstNode = sql_parse_additive(p)
        if p.error != 0 { return left }
        let st_node: *AstNode = sql_ast_alloc(AST_EXPR_REGEX)
        st_node.left = left
        st_node.right = st_pat
        st_node.op = TK_OP_SIMILAR_CODE
        st_node.int_val = 0
        return st_node
    }

    // Comparison operators
    if tok.token_type == TK_OP_EQ || tok.token_type == TK_OP_NE ||
       tok.token_type == TK_OP_LT || tok.token_type == TK_OP_GT ||
       tok.token_type == TK_OP_LE || tok.token_type == TK_OP_GE {
        let op: int64 = tok.token_type
        sql_parser_advance(p)
        // intern: quantified comparison — <op> ANY(...) / <op> ALL(...).
        // psycopg2/Django/SQLAlchemy zenden lijst-parameters standaard als
        // "= ANY(%s)". Zonder deze tak viel ANY( door naar de generieke
        // functie-parse (rommel-args) -> misleidende 42703 column-error,
        // en ANY('{1,2}') coercte stil naar int-vergelijking -> 0 rijen.
        // Desugar naar bestaande IN-machine: evaluator, static-type-check,
        // cols-exist-guard en preeval komen gratis mee.
        let q_is_any: int64 = 0
        let qt1: *SqlToken = sql_parser_peek(p)
        if qt1.token_type == TK_KEYWORD {
            if qt1.keyword_id == KW_ANY { q_is_any = 1 }
        }
        if q_is_any == 1 {
            sql_parser_advance(p)
            // intern: left MEEGEVEN aan de helper (parser-context) i.p.v.
            // achteraf koppelen — de ordered-tak desugart met left in de
            // OR/AND-keten; het oude "if != null dan koppel" liet een null-
            // expr door bij parse-errors (select-lijst-caller kopieert
            // ongecheckt -> executor-SEGV, 3x journal 4sep).
            let qnode_any: *AstNode = sql_parse_quantified(p, KW_ANY, op, left)
            return qnode_any
        }
        let q_is_all: int64 = 0
        let qt2: *SqlToken = sql_parser_peek(p)
        if qt2.token_type == TK_KEYWORD {
            if qt2.keyword_id == KW_ALL {
                // ALL alleen als quantified als er ( of '{' op volgt,
                // anders blijft het UNION ALL/bare gebruik onaangetast.
                let qt3: *SqlToken = sql_parser_peek_n(p, 1)
                if qt3.token_type == TK_LPAREN { q_is_all = 1 }
                if qt3.token_type == TK_STRING { q_is_all = 1 }
            }
        }
        if q_is_all == 1 {
            sql_parser_advance(p)
            // intern: idem — left meegeven (zie de ANY-tak hierboven).
            let qnode_all: *AstNode = sql_parse_quantified(p, KW_ALL, op, left)
            return qnode_all
        }
        let right: *AstNode = sql_parse_additive(p)
        if p.error != 0 { return left }
        let node_left804: *AstNode = left
        let node_right804: *AstNode = right
        // intern: row-vergelijking — ROW(..)=ROW(..) / (a,b)=(c,d).
        // Aan beide kanten AST_EXPR_ROW -> elementgewijze desugar; arity-
        // mismatch = 42601 "unequal number of entries" (PG-tekst).
        // ROW vs niet-ROW: laten vallen naar de normale compare (PG geeft
        // 42883 record-vs-anders — dat pikken de bestaande type-paden op).
        if node_left804 != null_ptr() as *AstNode && node_right804 != null_ptr() as *AstNode {
            if node_left804.node_type == AST_EXPR_ROW && node_right804.node_type == AST_EXPR_ROW {
                return sql804_row_desugar(p, op, node_left804, node_right804)
            }
        }
        let node: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        node.op = op
        node.left = left
        node.right = right
        return node
    }

    // intern: SQL:1999-postfix ISNULL / NOTNULL (PG-compat): desugar naar
    // AST_EXPR_IS_NULL (op 0/1) — identiek aan IS NULL / IS NOT NULL, zodat
    // type (bool) én waarde automatisch kloppen. Was: lexer kent géén keyword
    // -> token bleef TK_IDENTIFIER -> projectielijst verbruikte 'm STIL als
    // kolom-alias (SELECT 3 ISNULL gaf 3 terug), WHERE errorde luid.
    // Idioom = intern OVERLAPS look-ahead (identifier + len + iequals).
    if tok.token_type == TK_IDENTIFIER {
        if tok.text_len == 6 {
            if tok.text != null_ptr() as *int8 {
                if sql_iequals_str(tok.text, "isnull", 6) == 1 {
                    sql_parser_advance(p)  // consume ISNULL
                    let n753_i: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
                    n753_i.left = left
                    n753_i.op = 0  // IS NULL
                    return n753_i
                }
            }
        } else {
            if tok.text_len == 7 {
                if tok.text != null_ptr() as *int8 {
                    if sql_iequals_str(tok.text, "notnull", 7) == 1 {
                        sql_parser_advance(p)  // consume NOTNULL
                        let n753_n: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
                        n753_n.left = left
                        n753_n.op = 1  // IS NOT NULL
                        return n753_n
                    }
                }
            }
        }
    }

    // IS [NOT] NULL / IS [NOT] UNKNOWN / IS [NOT] DISTINCT FROM (intern)
    if sql_parser_check_kw(p, KW_IS) {
        sql_parser_advance(p)  // IS
        let is_not: int64 = 0
        if sql_parser_match_kw(p, KW_NOT) { is_not = 1 }
        if sql_parser_match_kw(p, KW_NULL) {
            let node: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
            node.left = left
            // op: 0 = IS NULL, 1 = IS NOT NULL (historisch),
            // 2 = IS UNKNOWN, 3 = IS NOT UNKNOWN, 4 = IS DISTINCT FROM,
            // 5 = IS NOT DISTINCT FROM (intern; executor kent deze toe).
            if is_not { node.op = 1 } else { node.op = 0 }
            return node
        }
        // intern: IS [NOT] UNKNOWN — alias voor IS [NOT] NULL (PG: NULL
        // IS UNKNOWN = true; niet-NULL = false).
        // intern: op 14/15 (type-gecheckt) i.p.v. legacy 2/3 — zie
        // sql753_is_tail; PG 42804 op non-bool operanden.
        if sql_parser_match_kw(p, KW_UNKNOWN) {
            let node: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
            node.left = left
            if is_not { node.op = 15 } else { node.op = 14 }
            return node
        }
        // intern: IS [NOT] DISTINCT FROM <expr> — NULL-veilige gelijkheid
        // (PG: NULL IS DISTINCT FROM NULL = false; 1 IS DISTINCT FROM 2 =
        // true). Desugar naar AST_EXPR_BINARY met TK_OP_NDFT (distinct) of
        // TK_OP_NDFT+1 (not-distinct); evaluator doet null-veilige
        // gelijkheid en invert bij de NOT-vorm.
        if sql_parser_match_kw(p, KW_DISTINCT) {
            if sql_parser_match_kw(p, KW_FROM) == 0 {
                sql_parser_set_error(p, "expected FROM after IS DISTINCT")
                return left
            }
            let dright: *AstNode = sql_parse_additive(p)
            if p.error != 0 { return left }
            let dnode: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
            dnode.left = left
            dnode.right = dright
            if is_not { dnode.op = TK_OP_NDFT + 1 } else { dnode.op = TK_OP_NDFT }
            return dnode
        }
        // intern: IS [NOT] TRUE / IS [NOT] FALSE — boolean-test
        // (PG: NULL IS TRUE = false, NULL IS NOT TRUE = true; executor
        // op 6/7/8/9).
        if sql_parser_match_kw(p, KW_TRUE) {
            let t674: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
            t674.left = left
            if is_not { t674.op = 7 } else { t674.op = 6 }
            return t674
        }
        if sql_parser_match_kw(p, KW_FALSE) {
            let f674: *AstNode = sql_ast_alloc(AST_EXPR_IS_NULL)
            f674.left = left
            if is_not { f674.op = 9 } else { f674.op = 8 }
            return f674
        }
        sql_parser_set_error(p, "expected NULL after IS")
        return left
    }

    // [NOT] IN (...)
    if sql_parser_check_kw(p, KW_IN) {
        sql_parser_advance(p)
        return sql_parse_in_expr(p, left, false)
    }
    if sql_parser_check_kw(p, KW_NOT) {
        if sql_parser_check_kw_n(p, 1, KW_IN) {
            sql_parser_advance(p)  // NOT
            sql_parser_advance(p)  // IN
            return sql_parse_in_expr(p, left, true)
        }
        if sql_parser_check_kw_n(p, 1, KW_BETWEEN) {
            sql_parser_advance(p)  // NOT
            sql_parser_advance(p)  // BETWEEN
            return sql_parse_between_expr(p, left, true)
        }
        if sql_parser_check_kw_n(p, 1, KW_LIKE) {
            sql_parser_advance(p)  // NOT
            sql_parser_advance(p)  // LIKE
            return sql_parse_like_expr(p, left, true)
        }
        if sql_parser_check_kw_n(p, 1, KW_ILIKE) {
            sql_parser_advance(p)  // NOT
            sql_parser_advance(p)  // ILIKE
            return sql_parse_ilike_expr(p, left, true)
        }
        // intern: NOT SIMILAR TO — zelfde positie als NOT LIKE.
        if sql_parser_check_kw_n(p, 1, KW_SIMILAR) {
            sql_parser_advance(p)  // NOT
            sql_parser_advance(p)  // SIMILAR
            if sql_parser_match_kw(p, KW_TO) == 0 {
                sql_parser_set_error(p, "expected TO after SIMILAR")
                return left
            }
            let ns_pat: *AstNode = sql_parse_additive(p)
            if p.error != 0 { return left }
            let ns_node: *AstNode = sql_ast_alloc(AST_EXPR_REGEX)
            ns_node.left = left
            ns_node.right = ns_pat
            ns_node.op = TK_OP_SIMILAR_CODE
            ns_node.int_val = 1
            return ns_node
        }
    }

    // BETWEEN
    if sql_parser_check_kw(p, KW_BETWEEN) {
        sql_parser_advance(p)
        return sql_parse_between_expr(p, left, false)
    }

    // LIKE
    if sql_parser_check_kw(p, KW_LIKE) {
        sql_parser_advance(p)
        return sql_parse_like_expr(p, left, false)
    }

    // ILIKE (intern)
    if sql_parser_check_kw(p, KW_ILIKE) {
        sql_parser_advance(p)
        return sql_parse_ilike_expr(p, left, false)
    }

    return left
}

// ========================================
// intern helpers: pg-string-array-literal '{a,b}' splitter.
// Als losse functies met vlakke ifs — diep geneste loops inline triggeren
// Bug #46 (statements na geneste if/else worden gedropt -> stil 0/error).
// Scanner zet grenzen in globals (bewezen _g_-patroon van deze module).
// ========================================
let g_no290_elem_start: int64 = 0 - 1
let g_no290_elem_len: int64 = 0

// Scan vanaf si naar het volgende element; retourneer nieuwe positie.
// Grenzen in g_no290_elem_start/len (start=-1 betekent: geen element).
fn sql_parse_next_array_elem(s: *int8, s_len: int64, si: int64) -> int64 {
    let i: int64 = si
    let started: int64 = 0
    let st: int64 = 0
    g_no290_elem_start = 0 - 1
    g_no290_elem_len = 0
    while i < s_len {
        let c: int64 = s[i]
        let is_sep: int64 = 0
        if c == 44 { is_sep = 1 }
        if c == 32 { is_sep = 1 }
        if c == 9 { is_sep = 1 }
        if c == 10 { is_sep = 1 }
        if c == 13 { is_sep = 1 }
        // NB: braces zitten BINNEN het string-body ("{1,2}") — de tokenizer
        // skipt ze alleen buiten quotes. Ook als separator behandelen.
        if c == 123 { is_sep = 1 }
        if c == 125 { is_sep = 1 }
        if is_sep == 1 {
            if started == 1 { break }
            i = i + 1
        } else {
            if started == 0 { st = i }
            if started == 0 { started = 1 }
            i = i + 1
        }
    }
    if started == 1 {
        g_no290_elem_start = st
        g_no290_elem_len = i - st
    }
    return i
}

// Alleen optioneel leading '-' gevolgd door 1+ digits.
fn noo290_digits_only(s: *int8, off: int64, len: int64) -> int64 {
    if len <= 0 { return 0 }
    let c0: int64 = s[off]
    let has_sign: int64 = 0
    if c0 == 45 { has_sign = 1 }
    let first_bad: int64 = 0
    if c0 != 45 {
        if c0 < 48 { first_bad = 1 }
        if c0 > 57 { first_bad = 1 }
    }
    if first_bad == 1 { return 0 }
    let i2: int64 = off + has_sign
    let end2: int64 = off + len
    if i2 >= end2 { return 0 }
    while i2 < end2 {
        let cc: int64 = s[i2]
        if cc < 48 { return 0 }
        if cc > 57 { return 0 }
        i2 = i2 + 1
    }
    return 1
}

// Bouw de INT-item-keten uit de string-literal en hang die aan node
// (exact AST-vorm van sql_parse_in_expr). count==0 -> expliciete error.
fn sql_parse_fill_array_items(p: *SqlParser, node: *AstNode, s_body: *int8, s_len: int64) -> *AstNode {
    let head: *AstNode = null_ptr()
    let last: *AstNode = null_ptr()
    let count: int64 = 0
    let pos2: int64 = 0
    let guard: int64 = 0
    while pos2 < s_len {
        let prev: int64 = pos2
        pos2 = sql_parse_next_array_elem(s_body, s_len, pos2)
        if g_no290_elem_len > 0 {
            let es: int64 = g_no290_elem_start
            let el: int64 = g_no290_elem_len
            let is_null_lit: int64 = 0
            if el == 4 {
                if sql_iequals_str(s_body + es, "null", el) { is_null_lit = 1 }
            }
            if is_null_lit == 0 {
                if noo290_digits_only(s_body, es, el) == 0 {
                    sql_parser_set_error(p, "invalid array literal: non-numeric element")
                    return node
                }
                let item: *AstNode = sql_ast_alloc(AST_EXPR_INT)
                item.int_val = sql_parse_int(s_body + es, el)
                if count == 0 {
                    head = item
                    last = item
                } else {
                    sql_ast_set_next(last, item)
                    last = item
                }
                count = count + 1
            } else {
                // internB: 'null'-element als AST_EXPR_NULL-node in de
                // keten (was: skip). noo290b_fixup beslist daarna per vorm:
                // ANY -> strip; ALL -> TRUE AND NULL = NULL -> WHERE-false.
                let nitem: *AstNode = sql_ast_alloc(AST_EXPR_NULL)
                if count == 0 {
                    head = nitem
                    last = nitem
                } else {
                    sql_ast_set_next(last, nitem)
                    last = nitem
                }
                count = count + 1
            }
        }
        if g_no290_elem_len <= 0 { break }
        if pos2 <= prev { break }
        guard = guard + 1
        if guard > 4096 { break }
    }
    if count == 0 {
        // '{}' = valide LEGE pg-array (matcht niets -> IN-eval met
        // int_val=0 loopt de keten niet en rapporteert niet-gevonden).
        // Zonder braces ('' lege string) is het een malformed literal.
        let has_brace2: int64 = 0
        let bi: int64 = 0
        while bi < s_len {
            let bc: int64 = s_body[bi]
            if bc == 123 { has_brace2 = 1 }
            bi = bi + 1
        }
        if has_brace2 == 0 {
            sql_parser_set_error(p, "invalid array literal")
            return node
        }
        node.right = head
        node.int_val = 0
        return node
    }
    node.right = head
    node.int_val = count
    return node
}

// ========================================
// intern: quantified comparison — <op> ANY(...) / <op> ALL(...).
// psycopg2/Django/SQLAlchemy zenden lijst-parameters standaard als
// "= ANY(%s)" (of letterlijk ARRAY['{1,2}']). Ondersteunde vormen:
//   x = ANY(ARRAY[1,2])   x = ALL('{1,2}')   x <> ANY('{1,3}')
// Desugar naar de bestaande IN-machine (evaluator, static-type-check,
// cols-exist-guard en preeval werken dan zonder executor-wijzigingen):
//   =  ANY(...)  -> IN      (gelijk aan minstens één element)
//   =  ALL(...)  -> NOT IN  (aan alle elementen ongelijk)
//   <> ANY(...)  -> NOT IN  (ongelijk aan minstens één — PG-semantiek)
//   <> ALL(...)  -> IN      (gelijk aan ten minste één)
// Niet-ondersteunde operators/argumenten -> EXPLICIETE parse-error
// (geen stil 0, geen misleidende kolom-error).
// NB: '[' , ']' , '{' en '}' worden door de tokenizer geskipt (unknown
// char) — daarom zien we alleen de element-tokens zelf.
// ========================================
// internB: twee AstNode's gelijk als LITERAL (int/real/string/null) —
// voor uniek-telling in de =ALL/<>ANY-desugar.
fn noo290b_lit_eq(a: *AstNode, b: *AstNode) -> int64 {
    if a == null_ptr() { return 0 }
    if b == null_ptr() { return 0 }
    if a.node_type != b.node_type { return 0 }
    if a.node_type == AST_EXPR_NULL { return 1 }
    if a.node_type == AST_EXPR_INT {
        if a.int_val == b.int_val { return 1 }
        return 0
    }
    if a.node_type == AST_EXPR_REAL {
        if a.real_val == b.real_val { return 1 }
        return 0
    }
    if a.node_type == AST_EXPR_STRING {
        if a.string_val_len != b.string_val_len { return 0 }
        if a.string_val == null_ptr() { return 0 }
        if b.string_val == null_ptr() { return 0 }
        let i: int64 = 0
        while i < a.string_val_len {
            if a.string_val[i] != b.string_val[i] { return 0 }
            i = i + 1
        }
        return 1
    }
    return 0
}

// internB: is dit een pure literal-node (INT/REAL/STRING/NULL)?
fn noo290b_is_literal(n: *AstNode) -> int64 {
    if n == null_ptr() { return 0 }
    if n.node_type == AST_EXPR_INT { return 1 }
    if n.node_type == AST_EXPR_REAL { return 1 }
    if n.node_type == AST_EXPR_STRING { return 1 }
    if n.node_type == AST_EXPR_NULL { return 1 }
    return 0
}

// internB: verwijder NULL-items uit de IN-keten (PG: NULL-array-elementen
// matchen nooit; =ANY/<>ALL over alleen-NULL = lege verzameling). Herbouwt
// de next-keten en zet node.int_val op het nieuwe aantal. g_no290b_total
// houdt het aantal elementen vóór strip (onderscheid leeg vs alleen-NULL).
let g_no290b_total: int64 = 0

fn noo290b_strip_nulls(node: *AstNode) -> void {
    let prev: *AstNode = null_ptr()
    let cur: *AstNode = node.right
    let count: int64 = 0
    g_no290b_total = 0
    while cur != null_ptr() {
        g_no290b_total = g_no290b_total + 1
        let nxt: *AstNode = cur.next
        if cur.node_type != AST_EXPR_NULL {
            if prev == null_ptr() {
                node.right = cur
            } else {
                sql_ast_set_next(prev, cur)
            }
            prev = cur
            count = count + 1
        }
        cur = nxt
    }
    if prev == null_ptr() {
        node.right = null_ptr()
    } else {
        sql_ast_set_next(prev, null_ptr())
    }
    node.int_val = count
}

// internB: uniek-analyse over de (al NULL-gestripte) keten. Zet globals:
// g_no290b_uniq, g_no290b_first_uniq, g_no290b_had_nonliteral.
let g_no290b_uniq: int64 = 0
let g_no290b_first_uniq: *AstNode = null_ptr()
let g_no290b_had_nonliteral: int64 = 0

fn noo290b_analyze_uniq(node: *AstNode) -> void {
    g_no290b_uniq = 0
    g_no290b_first_uniq = null_ptr()
    g_no290b_had_nonliteral = 0
    let cur: *AstNode = node.right
    while cur != null_ptr() {
        if noo290b_is_literal(cur) == 0 { g_no290b_had_nonliteral = 1 }
        if noo290b_is_literal(cur) == 1 {
            let is_dup: int64 = 0
            let run: *AstNode = node.right
            while run != cur {
                if noo290b_lit_eq(run, cur) == 1 { is_dup = 1 }
                run = run.next
            }
            if is_dup == 0 {
                g_no290b_uniq = g_no290b_uniq + 1
                if g_no290b_first_uniq == null_ptr() { g_no290b_first_uniq = cur }
            }
        }
        cur = cur.next
    }
}

// internB: correcte PG-desugar, NA het parsen van de item-keten.
//   =  ANY(A) -> x IN notnull(A)              (op=0, NULLs gestript)
//   <> ALL(A) -> x NOT IN notnull(A)          (op=1, NULLs gestript)
//   =  ALL(A) -> |uniq|=0: TRUE  |uniq|=1: IN{v}  |uniq|>=2: FALSE
//   <> ANY(A) -> |uniq|=0: FALSE |uniq|=1: NOT IN{v} |uniq|>=2: TRUE
// (lege IN-keten: op=0 -> altijd false, op=1 -> altijd true; bewezen
// executor-gedrag L3887-3890.)
fn noo290b_fixup(p: *SqlParser, node: *AstNode, which: int64, op: int64) -> void {
    noo290b_strip_nulls(node)
    let do_uniq: int64 = 0
    if op == TK_OP_EQ {
        if which == KW_ALL { do_uniq = 1 }
    } else {
        if op == TK_OP_NE {
            if which == KW_ANY { do_uniq = 1 }
        }
    }
    if do_uniq == 0 {
        // =ANY -> IN (op=0); <>ALL -> NOT IN (op=1; x <> ALL(A) <=> x niet
        // in A — de oorspronkelijke commit had dit óók als IN, verkeerd).
        // MAAR: <>ALL met NULL-element: TRUE AND NULL = NULL -> WHERE-false
        // (PG-bewijs: crane_id <> ALL(ARRAY[1,NULL]) -> 0, niet 10).
        if op == TK_OP_NE {
            if g_no290b_total > node.int_val {
                node.right = null_ptr()
                node.int_val = 0
                node.op = 0
                return
            }
            node.op = 1
        } else {
            node.op = 0
        }
        return
    }
    // =ALL met NULL-element: (TRUE AND NULL)=NULL -> WHERE-false (PG: 0).
    if op == TK_OP_EQ {
        if which == KW_ALL {
            if g_no290b_total > node.int_val {
                node.right = null_ptr()
                node.int_val = 0
                node.op = 0
                return
            }
        }
    }
    noo290b_analyze_uniq(node)
    if g_no290b_had_nonliteral == 1 {
        // Statisch niet beslisbaar (kolom/expressie-element) — expliciete
        // error i.p.v. stil verkeerd antwoord (S-klasse-preventie).
        sql_parser_set_error(p, "ALL/ANY with =/<> requires literal array elements")
        return
    }
    if g_no290b_uniq == 0 {
        // Lege verzameling: ANY->false / ALL->true. MAAR: alleen-NULL array
        // (uniq=0 na strip terwijl total>0) is in PG NULL, niet false/true —
        // in WHERE valt NULL weg = false voor beide vormen.
        node.right = null_ptr()
        node.int_val = 0
        if g_no290b_total > 0 {
            node.op = 0
        } else {
            if op == TK_OP_EQ { node.op = 1 } else { node.op = 0 }
        }
        return
    }
    if g_no290b_uniq == 1 {
        node.right = g_no290b_first_uniq
        node.int_val = 1
        sql_ast_set_next(g_no290b_first_uniq, null_ptr())
        if op == TK_OP_EQ { node.op = 0 } else { node.op = 1 }
        return
    }
    // g_no290b_uniq >= 2: =ALL -> onmogelijk (false); <>ANY -> altijd true.
    node.right = null_ptr()
    node.int_val = 0
    if op == TK_OP_EQ { node.op = 0 } else { node.op = 1 }
    return
}

// intern: ::type[]-achtervoegsels na een array-argument consumeren
// ('{1,9}'::int[], ARRAY[1,2]::bigint[], '{}'::jsonb). De tokenizer skipt
// '['/']' al (unknown chars), dus alleen :: naam [(n[,m])] volgt; het
// pg_catalog.-voorvoegsel meegenomen (intern-patroon, guard 8).
fn sql_parse_skip_type_casts762(p: *SqlParser) -> void {
    let guard762: int64 = 0
    let scanning762: int64 = 1
    while scanning762 == 1 && guard762 < 8 {
        if sql_parser_check_tt(p, TK_COLONCOLON) != 1 {
            scanning762 = 0
        } else {
            sql_parser_advance(p)  // '::'
            let t762: *SqlToken = sql_parser_peek(p)
            if t762.token_type == TK_IDENTIFIER || t762.token_type == TK_KEYWORD {
                sql_parser_advance(p)  // type-naam
            }
            if sql_parser_match_tt(p, TK_LPAREN) == 1 {
                sql_parser_match_tt(p, TK_INTEGER)
                while sql_parser_match_tt(p, TK_COMMA) == 1 {
                    sql_parser_match_tt(p, TK_INTEGER)
                }
                sql_parser_match_tt(p, TK_RPAREN)
            }
            // internb: array-type-suffix '[]'/'[n]' (intern maakte [ ]
            // echte tokens) — intern-patroon: zonder deze consume blijft
            // ']' hangen als trailing token ("'{1,9}'::int[]" faalde 42601).
            while sql_parser_check_tt(p, TK_LBRACKET) == 1 {
                sql_parser_advance(p)  // [
                sql_parser_match_tt(p, TK_INTEGER)  // optionele grootte
                sql_parser_match_tt(p, TK_RBRACKET)  // ]
            }
            if sql_parser_check_tt(p, TK_DOT) == 1 {
                sql_parser_advance(p)
                let t2b762: *SqlToken = sql_parser_peek(p)
                if t2b762.token_type == TK_IDENTIFIER || t2b762.token_type == TK_KEYWORD {
                    sql_parser_advance(p)
                }
            }
            guard762 = guard762 + 1
        }
    }
}

// internb: gemeenschappelijke unwrap — als sql_parse_primary een
// intern/629 AST_EXPR_ARRAY-knoop opleverde (ARRAY[...] / kale [ ]),
// pak dan de element-next-keten (left) uit. Elementen via sql_parse_expr
// zijn volwaardige expressies (int/real/string/cast/fn).
// internc: primary_postfix wikkelt '::type' in een AST_EXPR_CAST nóóg
// rond de ARRAY-node (ARRAY[1,9]::int[]). Kijk dáár doorheen — anders
// wordt de CAST-node zelf het "element" (1 element-int-val) en vergelijkt
// de fold 5 > CAST(array) -> vals resultaat. Cast op een gewone expr
// (ANY(col::int)) blijft gewoon staan als element-expr.
fn sql_parse_quant_unwrap762b(arr: *AstNode) -> *AstNode {
    if arr == null_ptr() { return null_ptr() }
    if arr.node_type == AST_EXPR_CAST {
        let inner762c: *AstNode = arr.left
        if inner762c != null_ptr() {
            if inner762c.node_type == AST_EXPR_ARRAY {
                return inner762c.left
            }
        }
        return arr
    }
    if arr.node_type == AST_EXPR_ARRAY {
        return arr.left
    }
    return arr
}

// intern: ordered quantified comparison — <, <=, >, >= met ANY/ALL over
// een LITERALE array (ARRAY[..] / '{..}'[::type]). Voorheen wees het
// parse-pad deze vormen af via een null_ptr()-retour; de select-lijst-
// caller kopieert die null ongecheckt -> executor-deref -> SEGV (live
// :5433 endpoint-kill met één plain SELECT, 3x journal, klasse intern/
// intern). Nu: parse-time desugar naar de boolean-keten die PG semantisch
// hanteert, geëvalueerd door de bewezen machines (binary-compare + de
// intern 3VL AND/OR-vouw):
//   x > ANY(a, b, NULL) -> (x > a) OR (x > b) OR (x > NULL)
//   x > ALL(a, b, NULL) -> (x > a) AND (x > b) AND (x > NULL)
// NULL-elementen BLIJVEN staan: `5 > NULL` = NULL (bewezen primitive) en
// true OR NULL = true / false OR NULL = NULL -> exact PG 3VL. Lege array:
// ANY = false, ALL = true (vacuous, óók bij NULL-links — orakel PG18.1),
// als const-compare-vehicle 1=0 / 1=1 (bool-getypeerd, NULL-vrij).
// internb: elementen komen via de GENERIEKE primary-parse binnen (intern
// ARRAY[...]-constructor levert AST_EXPR_ARRAY); unwrap hier, geen eigen
// handmatige 'array' + '['-consume meer (die botste met het bare-[-pad
// intern -> vals type-mismatch 'text vs numeric').
fn sql_parse_quant_ordered762(p: *SqlParser, which: int64, op: int64, left762: *AstNode) -> *AstNode {
    // Eén uniform elementen-bron, twee routes:
    // 1. '{..}'-STRING-token -> fill_array_items-keten (INT/NULL-nodes),
    //    daarna de eigen ::type[]-skip (deze route gaat niet door primary_
    //    postfix).
    // 2. alles anders (ARRAY[..] intern constructor, kolom-expr) via
    //    sql_parse_primary — primary_postfix heeft ::casts al genomen;
    //    daarna alléén de [n]-array-suffix consume (intern tokens).
    let elems762: *AstNode = null_ptr()
    let stok762: *SqlToken = sql_parser_peek(p)
    if stok762.token_type == TK_STRING {
        let holder762: *AstNode = sql_ast_alloc(AST_EXPR_IN)
        let sbody762: *int8 = stok762.text
        let slen762: int64 = stok762.text_len
        sql_parser_advance(p)
        sql_parse_fill_array_items(p, holder762, sbody762, slen762)
        sql_parse_skip_type_casts762(p)
        sql_parser_match_tt(p, TK_RPAREN)
        if p.error != 0 { return holder762 }  // non-null error-node (intern)
        elems762 = holder762.right
    } else {
        let prim762: *AstNode = sql_parse_primary(p)
        if p.error != 0 { return prim762 }
        elems762 = sql_parse_quant_unwrap762b(prim762)
        // array-type-suffix na primary-postfix-cast (ARRAY[1,2]::bigint[]):
        // postfix consumeert '::bigint' maar niet de '[]' — intern maakte
        // [ ] echte tokens, zonder consume blijft ']' trailing (42601).
        while sql_parser_check_tt(p, TK_LBRACKET) == 1 {
            sql_parser_advance(p)
            sql_parser_match_tt(p, TK_INTEGER)
            sql_parser_match_tt(p, TK_RBRACKET)
        }
        sql_parser_match_tt(p, TK_RPAREN)
    }

    if elems762 == null_ptr() {
        // Lege verzameling: ANY -> false (1=0), ALL -> true (1=1).
        let fl762: *AstNode = sql_ast_alloc(AST_EXPR_INT)
        fl762.int_val = 0
        if which == KW_ALL { fl762.int_val = 1 }
        let onel762: *AstNode = sql_ast_alloc(AST_EXPR_INT)
        onel762.int_val = 1
        let cb762: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        cb762.op = TK_OP_EQ
        cb762.left = onel762
        cb762.right = fl762
        return cb762
    }

    // Vouw: ANY -> OR-keten, ALL -> AND-keten (left-asset, sql_parse_or-
    // patroon). Element-.next keten breken (geen dubbele walked pads).
    let acc762: *AstNode = null_ptr()
    let cur762: *AstNode = elems762
    while cur762 != null_ptr() {
        let nxt762: *AstNode = cur762.next
        let b762: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        b762.op = op
        b762.left = left762
        b762.right = cur762
        sql_ast_set_next(cur762, null_ptr())
        if acc762 == null_ptr() {
            acc762 = b762
        } else {
            let wrap762: *AstNode = null_ptr()
            if which == KW_ANY {
                wrap762 = sql_ast_alloc(AST_EXPR_OR)
            } else {
                wrap762 = sql_ast_alloc(AST_EXPR_AND)
            }
            wrap762.left = acc762
            wrap762.right = b762
            acc762 = wrap762
        }
        cur762 = nxt762
    }
    return acc762
}

fn sql_parse_quantified(p: *SqlParser, which: int64, op: int64, left762: *AstNode) -> *AstNode {
    let is_not: int64 = 0
    if op == TK_OP_EQ {
        if which == KW_ALL { is_not = 1 }
    } else {
        if op == TK_OP_NE {
            if which == KW_ANY { is_not = 1 }
        }
    }
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        sql_parser_set_error(p, "expected ( after ANY/ALL")
        // intern/intern: error-pad geeft een NON-NULL node — null-retour
        // wordt door de select-lijst-caller ongecheckt gekopieerd en
        // SEGV't in de executor (endpoint-kill-klasse intern/629).
        return sql_ast_alloc(AST_EXPR_NULL)
    }

    // intern: <op> ANY(SELECT ...) / <op> ALL(SELECT ...) — quantified
    // subquery-vorm. ALLE vergelijkingsoperatoren zijn hier geldig (PG:
    // > ALL(...), < ANY(...), <> ALL(...) etc.); de =/<>-restrictie hier
    //boven geldt alléén de array-desugar-paden (internB heeft die nodig
    // voor zijn uniq-analyse). Voorheen: 42601 "unsupported argument in
    // ANY/ALL". Desugar: AST_EXPR_IN-node met int_val = -2 (ANY) / -3
    // (ALL), node.op = de vergelijkings-operator-code (TK_OP_GT etc.,
    // i.p.v. het IN/NOT-IN 0/1-veldgebruik), node.right = de
    // subquery-SELECT-AST — exact de vorm die de IN-subquery-machine
    // (intern per-node cache) al aan kan; de executor leest int_val
    // -2/-3 vóór het -1-pad.
    let sqtok: *SqlToken = sql_parser_peek(p)
    if sqtok.token_type == TK_KEYWORD {
        // intern: WITH-prefix vóór de SELECT in ANY/ALL-subquery —
        // helper consumed WITH+binds+body+')' en returnt de body-AST.
        if sqtok.keyword_id == KW_WITH {
            let wsub1105: *AstNode = noo1105_subquery_with(p)
            if wsub1105 == null_ptr() { return sql_ast_alloc(AST_EXPR_NULL) }
            sql_parser_match_tt(p, TK_RPAREN)
            let qnodeW: *AstNode = sql_ast_alloc(AST_EXPR_IN)
            qnodeW.right = wsub1105
            qnodeW.op = op
            qnodeW.left = left762
            if which == KW_ANY {
                qnodeW.int_val = -2
            } else {
                qnodeW.int_val = -3
            }
            return qnodeW
        }
        if sqtok.keyword_id == KW_SELECT {
            let sub: *AstNode = sql620_parse_subquery(p)
            if p.error != 0 { return sql_ast_alloc(AST_EXPR_NULL) }
            sql_parser_match_tt(p, TK_RPAREN)
            let qnode: *AstNode = sql_ast_alloc(AST_EXPR_IN)
            qnode.right = sub
            qnode.op = op
            // internb: left koppelen (was voorheen call-site achteraf —
            // precies het venster dat bij parse-fouten null doorliet).
            // De executor -2/-3-machine leest node.left als de lhs.
            qnode.left = left762
            if which == KW_ANY {
                qnode.int_val = -2
            } else {
                qnode.int_val = -3
            }
            return qnode
        }
    }

    // intern: ordered vormen (< <= > >=) — ALLÉÉN hier afgehandeld (vóór
    // de =/<>-restrictie, die blijft gelden voor de IN-desugar-paden).
    // Desugar naar OR/AND-keten; ALL over dezelfde array-categorie.
    if op == TK_OP_LT || op == TK_OP_GT || op == TK_OP_LE || op == TK_OP_GE {
        return sql_parse_quant_ordered762(p, which, op, left762)
    }

    // Array-vormen (intern/290B): alléén = en <> zijn hier geldig — de
    // desugar naar IN/NOT IN heeft geen ordening. Expliciete fout i.p.v.
    // stil verkeerde antwoorden (bestaand intern-gedrag, ongewijzigd).
    if op != TK_OP_EQ {
        if op != TK_OP_NE {
            sql_parser_set_error(p, "operator not supported with ANY/ALL")
            // intern/intern: non-null error-node (was null_ptr() — de
            // select-lijst-caller kopieert ongecheckt -> executor-SEGV).
            return sql_ast_alloc(AST_EXPR_NULL)
        }
    }
    let node: *AstNode = sql_ast_alloc(AST_EXPR_IN)
    if is_not == 1 { node.op = 1 } else { node.op = 0 }
    // internb: left koppelen (herstel van de oorspronkelijke call-site-
    // koppeling; zonder dit vergeet de IN-machine zijn lhs). Executor
    // leest node.left voor de =/<>-vergelijking.
    node.left = left762

    // '{a,b}' pg-array-literal: komt binnen als één STRING "a,b"
    // ('{'/'}' skipt de tokenizer). Splitter/validator als aparte
    // functies (Bug #46-discipline); keten-vorm exact als IN-parse.
    // internb: vóór de primary-parse (primary zou de STRING als gewone
    // string-expr nemen, niet als array-body).
    let stok: *SqlToken = sql_parser_peek(p)
    if stok.token_type == TK_STRING {
        let s_body: *int8 = stok.text
        let s_len: int64 = stok.text_len
        sql_parser_advance(p)
        sql_parse_fill_array_items(p, node, s_body, s_len)
        if p.error == 0 {
            sql_parse_skip_type_casts762(p)
            sql_parser_match_tt(p, TK_RPAREN)
            noo290b_fixup(p, node, which, op)
        }
        return node
    }

    // ARRAY[...] — internb: via de GENERIEKE primary-parse (intern
    // ARRAY[...]-constructor levert AST_EXPR_ARRAY met element-next-keten
    // op left). De oude handmatige 'array'-identifier + additive-parse
    // botste met het bare-[-pad (intern): element werd ARRAY-node ->
    // vals 'text vs numeric' (de =-CONTROLE-case uit het ticket).
    let prim290: *AstNode = sql_parse_primary(p)
    if p.error != 0 { return node }
    // internc: CAST-wrap doorspitten (ARRAY[1,9]::int[]) — primary_
    // postfix wikkelt '::int' in een CAST-node rond de ARRAY-node.
    let arr290: *AstNode = prim290
    if arr290.node_type == AST_EXPR_CAST {
        let inner290c: *AstNode = arr290.left
        if inner290c != null_ptr() {
            if inner290c.node_type == AST_EXPR_ARRAY {
                arr290 = inner290c
            }
        }
    }
    if arr290.node_type == AST_EXPR_ARRAY {
        node.right = arr290.left
        let wc290: int64 = 0
        let wl290: *AstNode = arr290.left
        while wl290 != null_ptr() {
            wl290 = wl290.next
            wc290 = wc290 + 1
        }
        node.int_val = wc290
    } else {
        node.right = prim290
        node.int_val = 1
    }
    // array-type-suffix (ARRAY[1,2]::bigint[]) — intern [ ]-tokens
    while sql_parser_check_tt(p, TK_LBRACKET) == 1 {
        sql_parser_advance(p)
        sql_parser_match_tt(p, TK_INTEGER)
        sql_parser_match_tt(p, TK_RBRACKET)
    }
    sql_parser_match_tt(p, TK_RPAREN)
    noo290b_fixup(p, node, which, op)
    return node
}


// intern: lookahead — scant door opeenvolgende '(' heen of de binnenste
// token SELECT/VALUES is (subquery-arm-vorm voor IN/ARRAY/scalar-paren).
// PG18.1 orakel 28sep: IN (((SELECT 1) UNION (SELECT 2)) UNION (SELECT 3)),
// ARRAY((SELECT 1) UNION (SELECT 2)) en IN ((SELECT 1 UNION SELECT 2)) zijn
// legaal; value-lijsten (IN ((1,2)) / IN ((1+2))) hebben geen SELECT/VALUES
// binnen de haakjes en blijven op het value-pad. Retourneert 1 als de
// binnenste keyword-tokens het subquery-vorm-patroon matchen.
fn noo998_is_subquery_ahead_at(p: *SqlParser, start998: int64) -> int64 {
    let d998: int64 = start998
    let t998: *SqlToken = sql_parser_peek_n(p, d998)
    let guard998: int64 = 0
    while guard998 < 16 {
        guard998 = guard998 + 1
        if t998.token_type != TK_LPAREN {
            break
        }
        d998 = d998 + 1
        t998 = sql_parser_peek_n(p, d998)
    }
    if t998.token_type != TK_KEYWORD {
        return 0
    }
    if t998.keyword_id == KW_SELECT {
        return 1
    }
    if t998.keyword_id == KW_VALUES {
        return 1
    }
    return 0
}

// intern: cursor staat op de te-consumen token zelf (IN-/scalar-sites).
fn noo998_is_subquery_ahead(p: *SqlParser) -> int64 {
    return noo998_is_subquery_ahead_at(p, 0)
}

fn sql_parse_in_expr(p: *SqlParser, left: *AstNode, is_not: int64) -> *AstNode {
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        sql_parser_set_error(p, "expected ( after IN")
        return left
    }
    // intern: IN (SELECT ...) — subquery
    // intern: óók IN (WITH ... SELECT ...) — helper doet binds+body+')'
    // en returnt de body-AST; hier direct in de IN-node hangen.
    if sql_parser_check_kw(p, KW_WITH) == 1 {
        let wsubD: *AstNode = noo1105_subquery_with(p)
        if wsubD == null_ptr() { return left }
        sql_parser_match_tt(p, TK_RPAREN)
        let nodeD: *AstNode = sql_ast_alloc(AST_EXPR_IN)
        nodeD.left = left
        if is_not { nodeD.op = 1 } else { nodeD.op = 0 }
        nodeD.right = wsubD
        nodeD.int_val = -1  // marker: subquery, geen value-list
        return nodeD
    }
    // intern: IN ((SELECT ..) UNION (SELECT ..)) — intern-gehaakte armen
    // als subquery-rechts (orakel PG18.1 19sep: -> true; kale 19sep-probe
    // gaf 42601). Lookahead: '(' + (SELECT|VALUES|WITH) op de binnenste
    // positie = subquery-vorm -> sql620_parse_subquery delegeert naar
    // noo719_parse_arm (haakjes-recursie, arm-scope-clauses insert_mode=5,
    // intern-precedentie, intern-VALUES) en keten de vervolg-set-ops op
    // dat niveau. Gewone value-lijsten (leading '(' + expressie, bijv.
    // IN ((1,2)) of IN ((1+2))) hebben géén SELECT/VALUES/WITH op de
    // binnenste positie en blijven via het value-lijst-pad hieronder.
    if noo998_is_subquery_ahead(p) == 1 {
        if sql_parser_peek(p).token_type == TK_LPAREN {
            let sub998: *AstNode = sql620_parse_subquery(p)
            if p.error != 0 { return left }
            sql_parser_match_tt(p, TK_RPAREN)
            let node998: *AstNode = sql_ast_alloc(AST_EXPR_IN)
            node998.left = left
            if is_not { node998.op = 1 } else { node998.op = 0 }
            node998.right = sub998
            node998.int_val = -1  // marker: subquery, geen value-list
            return node998
        }
    }
    if sql_parser_check_kw(p, KW_SELECT) {
        // intern: set-op-rechts (UNION/INTERSECT/EXCEPT) binnen IN-subquery.
        // De kale sql_parse_select stopt vóór set-ops -> 42601 op het
        // trailing-token. sql620_parse_subquery (intern-infra) parset de
        // SELECT en ketent vervolg-set-ops (incl. intern-gehaakte armen en
        // intern-VALUES-armen); executor is universeel (ndb357_cache_fill ->
        // ndb_execute_ast dispatcht AST_UNION). Orakel PG18.1: set-op-subquery
        // is een volwaardige IN-rechterkant (true/6/true, 4sep + 19sep).
        let sub: *AstNode = sql620_parse_subquery(p)
        if p.error != 0 { return left }
        sql_parser_match_tt(p, TK_RPAREN)
        let node: *AstNode = sql_ast_alloc(AST_EXPR_IN)
        node.left = left
        if is_not { node.op = 1 } else { node.op = 0 }
        // Store subquery in .right with special marker in int_val = -1
        node.right = sub
        node.int_val = -1  // marker: this is a subquery, not a value list
        return node
    }
    let node: *AstNode = sql_ast_alloc(AST_EXPR_IN)
    node.left = left
    if is_not { node.op = 1 } else { node.op = 0 }
    // Parse value list
    let items: *AstNode = sql_parse_additive(p)
    node.right = items
    let count: int64 = 1
    // intern: last bijhouden — set_next op het EERSTE item overschrijft
    // bij 3+ items de keten (3,-1,100 werd 3->100; -1 stil verdwenen).
    let last: *AstNode = items
    while sql_parser_match_tt(p, TK_COMMA) {
        let next_item: *AstNode = sql_parse_additive(p)
        if p.error != 0 { return node }
        sql_ast_set_next(last, next_item)
        last = next_item
        count = count + 1
    }
    node.int_val = count
    sql_parser_match_tt(p, TK_RPAREN)
    return node
}

// intern: BETWEEN [NOT] SYMMETRIC. op: 0=BETWEEN, 1=NOT BETWEEN,
// 2=BETWEEN SYMMETRIC, 3=NOT BETWEEN SYMMETRIC. Executor normaliseert
// low/high (PG: x >= min AND x <= max, grensvolgorde irrelevant).
pub fn sql_parse_between_expr(p: *SqlParser, left: *AstNode, is_not: int64): *AstNode {
    let sym: int64 = 0
    if sql_parser_match_kw(p, KW_SYMMETRIC) == 1 { sym = 1 }
    // intern: ASYMMETRIC = PG's expliciete default-vorm (gram.y
    // opt_asymmetric): token consumeren, semantiek = plain BETWEEN (sym
    // blijft 0). Vlakke lege tak = bestaand idioom (Bug #46-discipline).
    if sql_parser_match_kw(p, KW_ASYMMETRIC) == 1 { }
    let low: *AstNode = sql_parse_additive(p)
    if p.error != 0 { return left }
    if sql_parser_match_kw(p, KW_AND) == 0 {
        sql_parser_set_error(p, "expected AND in BETWEEN")
        return left
    }
    let high: *AstNode = sql_parse_additive(p)
    if p.error != 0 { return left }
    let node: *AstNode = sql_ast_alloc(AST_EXPR_BETWEEN)
    node.left = left
    node.right = low
    node.children = high
    if is_not == 1 {
        if sym == 1 { node.op = 3 } else { node.op = 1 }
    } else {
        if sym == 1 { node.op = 2 } else { node.op = 0 }
    }
    return node
}

fn sql_parse_like_expr(p: *SqlParser, left: *AstNode, is_not: int64): *AstNode {
    let pattern: *AstNode = sql_parse_additive(p)
    if p.error != 0 { return left }
    let node: *AstNode = sql_ast_alloc(AST_EXPR_LIKE)
    node.left = left
    node.right = pattern
    if is_not { node.op = 1 } else { node.op = 0 }
    // intern: optionele ESCAPE-clause (flat helper i.v.m. NC Bug #46).
    sql_parse832_escape_clause(p, node)
    return node
}

// intern: ESCAPE '<1 char>' | ESCAPE '' | (fout: overige vormen).
// Vlakke ifs (NC Bug #46-discipline: diep geneste if/else dropt statements).
// mode: 0=default backslash, 1=expliciet teken, 2=escaping UIT.
// ESCAPE '' / 1 char conform PG; multichar = 22025 "invalid escape string"
// (wire classificeert de prefix); andere expressies = luid 42601.
fn sql_parse832_escape_clause(p: *SqlParser, node: *AstNode): void {
    let etok: *SqlToken = sql_parser_peek(p)
    if etok == null_ptr() as *SqlToken { return }
    if etok.token_type != TK_IDENTIFIER {
        if etok.token_type != TK_KEYWORD { return }
    }
    if etok.text == null_ptr() as *int8 { return }
    if etok.text_len != 6 { return }
    if sql_iequals_str(etok.text, "escape", 6) == 0 { return }
    sql_parser_advance(p)  // consume ESCAPE
    let vtok: *SqlToken = sql_parser_peek(p)
    if vtok == null_ptr() as *SqlToken {
        sql_parser_set_error(p, "syntax error at end of input")
        return
    }
    if vtok.token_type != TK_STRING {
        sql_parser_set_error(p, "syntax error at or near ESCAPE value")
        return
    }
    if vtok.text_len == 1 {
        node.like_escape_char = vtok.text
        node.like_escape_len = 1
        node.like_escape_mode = 1
    }
    if vtok.text_len == 0 {
        node.like_escape_char = null
        node.like_escape_len = 0
        node.like_escape_mode = 2
    }
    if vtok.text_len > 1 {
        sql_parser_set_error(p, "invalid escape string")
        return
    }
    sql_parser_advance(p)  // consume de string
}

// intern: ILIKE = case-insensitief LIKE. Eigen AST-node (220) zodat de
// executor case-fold matching doet en de case-sensitieve LIKE-colcache-
// fastpath deze niet stilletgens opvangt. op 0=ILIKE / 1=NOT ILIKE.
fn sql_parse_ilike_expr(p: *SqlParser, left: *AstNode, is_not: int64): *AstNode {
    let pattern: *AstNode = sql_parse_additive(p)
    if p.error != 0 { return left }
    let node: *AstNode = sql_ast_alloc(AST_EXPR_ILIKE)
    node.left = left
    node.right = pattern
    if is_not { node.op = 1 } else { node.op = 0 }
    // intern: ILIKE accepteert dezelfde ESCAPE-clause als LIKE (PG Y8).
    sql_parse832_escape_clause(p, node)
    return node
}

// intern: identifier-tekst helper voor lock-clause keywords die géén
// lexer-keywords zijn (share/nowait/skip/locked/no — intern-veilig:
// kolommen met die namen blijven identifiers; intern 'ties'-patroon).
fn noo706_is_word(t: *SqlToken, w: *int8, wlen: int64) -> int64 {
    if t.token_type != TK_IDENTIFIER { return 0 }
    if t.text_len != wlen { return 0 }
    if sql_iequals_str(t.text, w, wlen) == 1 { return 1 }
    return 0
}

// intern: vaste 0A000-error-teksten per (strength, clausule) — NC heeft
// geen runtime string-concat; orakel PG 18.1 exact gemeten 3sep :54330.
// clause: 1=DISTINCT, 2=GROUP BY, 3=HAVING, 4=aggregate functions,
// 5=UNION/INTERSECT/EXCEPT.
fn noo706_lock_err(mode: int64, clause: int64) -> *int8 {
    let s: int64 = mode % 16
    if clause == 1 {
        if s == 1 { return "FOR UPDATE is not allowed with DISTINCT clause" }
        if s == 2 { return "FOR SHARE is not allowed with DISTINCT clause" }
        if s == 3 { return "FOR NO KEY UPDATE is not allowed with DISTINCT clause" }
        if s == 4 { return "FOR KEY SHARE is not allowed with DISTINCT clause" }
    }
    if clause == 2 {
        if s == 1 { return "FOR UPDATE is not allowed with GROUP BY clause" }
        if s == 2 { return "FOR SHARE is not allowed with GROUP BY clause" }
        if s == 3 { return "FOR NO KEY UPDATE is not allowed with GROUP BY clause" }
        if s == 4 { return "FOR KEY SHARE is not allowed with GROUP BY clause" }
    }
    if clause == 3 {
        if s == 1 { return "FOR UPDATE is not allowed with HAVING clause" }
        if s == 2 { return "FOR SHARE is not allowed with HAVING clause" }
        if s == 3 { return "FOR NO KEY UPDATE is not allowed with HAVING clause" }
        if s == 4 { return "FOR KEY SHARE is not allowed with HAVING clause" }
    }
    if clause == 4 {
        if s == 1 { return "FOR UPDATE is not allowed with aggregate functions" }
        if s == 2 { return "FOR SHARE is not allowed with aggregate functions" }
        if s == 3 { return "FOR NO KEY UPDATE is not allowed with aggregate functions" }
        if s == 4 { return "FOR KEY SHARE is not allowed with aggregate functions" }
    }
    if clause == 5 {
        if s == 1 { return "FOR UPDATE is not allowed with UNION/INTERSECT/EXCEPT" }
        if s == 2 { return "FOR SHARE is not allowed with UNION/INTERSECT/EXCEPT" }
        if s == 3 { return "FOR NO KEY UPDATE is not allowed with UNION/INTERSECT/EXCEPT" }
        if s == 4 { return "FOR KEY SHARE is not allowed with UNION/INTERSECT/EXCEPT" }
    }
    return "FOR UPDATE is not allowed with DISTINCT clause"
}

// intern: window-functie-tekst (aparte orakeltekst, 3sep :54330).
fn noo706_lock_win_err(mode: int64) -> *int8 {
    let s: int64 = mode % 16
    if s == 1 { return "FOR UPDATE is not allowed with window functions" }
    if s == 2 { return "FOR SHARE is not allowed with window functions" }
    if s == 3 { return "FOR NO KEY UPDATE is not allowed with window functions" }
    if s == 4 { return "FOR KEY SHARE is not allowed with window functions" }
    return "FOR UPDATE is not allowed with window functions"
}

// intern: aggregate-detector op select-items (orakel: "FOR UPDATE is not
// allowed with aggregate functions" bij agg-zonder-GROUP). Aggregaten zijn
// AST_EXPR_FUNCTION-nodes met node.op in het KW-aggregate-bereik (de lexer
// herkent count/sum/avg/max/min/stddev-familie/string_agg/array_agg/
// json_agg/percentile/mode als keywords — intern/544/593/629). Window-
// functies (ROW_NUMBER/RANK) tellen NIET als aggregaat in PG (FOR UPDATE
// mét window is toegestaan; gemeten orakel 3sep: row_number() OVER (...)
// ... FOR UPDATE = OK).
fn noo706_is_agg_kw(kwid: int64) -> int64 {
    if kwid == KW_COUNT { return 1 }
    if kwid == KW_MAX { return 1 }
    if kwid == KW_MIN { return 1 }
    if kwid == KW_SUM { return 1 }
    if kwid == KW_AVG { return 1 }
    if kwid == KW_STDDEV { return 1 }
    if kwid == KW_VARIANCE { return 1 }
    if kwid == KW_STDDEV_POP { return 1 }
    if kwid == KW_VAR_POP { return 1 }
    if kwid == KW_STDDEV_SAMP { return 1 }
    if kwid == KW_VAR_SAMP { return 1 }
    if kwid == KW_BOOL_AND { return 1 }
    if kwid == KW_BOOL_OR { return 1 }
    if kwid == KW_EVERY { return 1 }
    if kwid == KW_STRING_AGG { return 1 }
    if kwid == KW_ARRAY_AGG { return 1 }
    if kwid == KW_JSON_AGG { return 1 }
    if kwid == KW_JSONB_AGG { return 1 }  // intern
    if kwid == KW_PERCENTILE_CONT { return 1 }
    if kwid == KW_PERCENTILE_DISC { return 1 }
    if kwid == KW_MODE { return 1 }
    // intern: correlatie/regressie-familie
    if kwid == KW_CORR { return 1 }
    if kwid == KW_COVAR_SAMP { return 1 }
    if kwid == KW_COVAR_POP { return 1 }
    if kwid == KW_REGR_SLOPE { return 1 }
    if kwid == KW_REGR_INTERCEPT { return 1 }
    if kwid == KW_REGR_COUNT { return 1 }
    if kwid == KW_REGR_R2 { return 1 }
    // intern: regr_-restfamilie
    if kwid == KW_REGR_AVGX { return 1 }
    if kwid == KW_REGR_AVGY { return 1 }
    if kwid == KW_REGR_SXX { return 1 }
    if kwid == KW_REGR_SYY { return 1 }
    if kwid == KW_REGR_SXY { return 1 }
    return 0
}

// intern: recursieve agg-scan door één expressie-subtree (aggregaat kan
// in expressie genest zitten: count(*)+1). depth-guard i.v.m. intern.
fn noo706_expr_has_agg(e: *AstNode, depth: int64) -> int64 {
    if depth > 24 { return 0 }
    if e == null_ptr() as *AstNode { return 0 }
    if e.node_type == AST_EXPR_FUNCTION {
        if noo706_is_agg_kw(e.op) == 1 { return 1 }
    }
    if noo706_expr_has_agg(e.left, depth + 1) == 1 { return 1 }
    if noo706_expr_has_agg(e.right, depth + 1) == 1 { return 1 }
    return 0
}

// intern: window-fn detector (orakel 3sep: "FOR UPDATE is not allowed
// with window functions" — aparte tekst van aggregates). AST_EXPR_WINDOW
// nodes (116) in de select-items.
fn noo706_expr_has_window(e: *AstNode, depth: int64) -> int64 {
    if depth > 24 { return 0 }
    if e == null_ptr() as *AstNode { return 0 }
    if e.node_type == 116 { return 1 }
    if noo706_expr_has_window(e.left, depth + 1) == 1 { return 1 }
    if noo706_expr_has_window(e.right, depth + 1) == 1 { return 1 }
    return 0
}

fn noo706_has_window_items(node: *AstNode) -> int64 {
    if node.children == null_ptr() as *AstNode { return 0 }
    let i: int64 = 0
    while i < node.num_children {
        let it: *AstNode = ndb_ptr_add_bytes(node.children, i * 544) as *AstNode
        if noo706_expr_has_window(it, 0) == 1 { return 1 }
        i = i + 1
    }
    return 0
}

// intern: agg aanwezig in de select-items (children-array, stride 480)?
fn noo706_has_agg_items(node: *AstNode) -> int64 {
    if node.children == null_ptr() as *AstNode { return 0 }
    let i: int64 = 0
    while i < node.num_children {
        let it: *AstNode = ndb_ptr_add_bytes(node.children, i * 544) as *AstNode
        if noo706_expr_has_agg(it, 0) == 1 { return 1 }
        i = i + 1
    }
    return 0
}

// intern: FOR [NO KEY] UPDATE / FOR [KEY] SHARE [OF rel [, rel ...]]
// [NOWAIT | SKIP LOCKED] — rij-locking clausule (PG: for_locking_clause).
// Strength: 1=UPDATE, 2=SHARE, 3=NO KEY UPDATE, 4=KEY SHARE;
// +16 = NOWAIT, +32 = SKIP LOCKED. Return 1 = parse-error gezet;
// 0 = geen FOR-woord gezien (token blijft liggen voor de caller) of
// succesvol geparsed (node.lock_mode gezet). Bug #46-discipline: vlakke
// sequentiële ifs, early returns, geen geneste if/else.
fn noo706_parse_lock_clause(p: *SqlParser, node: *AstNode) -> int64 {
    if sql_parser_check_kw(p, KW_FOR) == 0 { return 0 }
    sql_parser_advance(p)  // FOR
    let mode: int64 = 0
    let lt: *SqlToken = sql_parser_peek(p)
    // NO KEY UPDATE
    if noo706_is_word(lt, "no", 2) == 1 {
        sql_parser_advance(p)  // NO
        if sql_parser_match_kw(p, KW_KEY) == 0 {
            sql_parser_set_error(p, "syntax error (expected KEY after NO in locking clause)")
            return 1
        }
        if sql_parser_match_kw(p, KW_UPDATE) == 0 {
            sql_parser_set_error(p, "syntax error (expected UPDATE after NO KEY)")
            return 1
        }
        mode = 3
    }
    // FOR UPDATE
    if mode == 0 {
        if lt.token_type == TK_KEYWORD && lt.keyword_id == KW_UPDATE {
            sql_parser_advance(p)  // UPDATE
            mode = 1
        }
    }
    // FOR SHARE
    if mode == 0 {
        if noo706_is_word(lt, "share", 5) == 1 {
            sql_parser_advance(p)  // SHARE
            mode = 2
        }
    }
    // FOR KEY SHARE
    if mode == 0 {
        if lt.token_type == TK_KEYWORD && lt.keyword_id == KW_KEY {
            sql_parser_advance(p)  // KEY
            let st: *SqlToken = sql_parser_peek(p)
            if noo706_is_word(st, "share", 5) == 0 {
                sql_parser_set_error(p, "syntax error (expected SHARE after FOR KEY)")
                return 1
            }
            sql_parser_advance(p)  // SHARE
            mode = 4
        }
    }
    // FOR zonder strength
    if mode == 0 {
        sql_parser_set_error(p, "syntax error at or near \"FOR\" (expected UPDATE, SHARE, NO KEY UPDATE or KEY SHARE)")
        return 1
    }
    // OF rel [, rel ...] — geparseerd en geconsumeerd; de OF-restrictie
    // duidt per relatie aan welke tabellen gelockt worden. Eén-tabel
    // queries: identiek aan de hoofd-clausule, dus executor-neutral.
    if sql_parser_match_kw(p, KW_OF) == 1 {
        let rt: *SqlToken = sql_parser_peek(p)
        if rt.token_type != TK_IDENTIFIER && rt.token_type != TK_KEYWORD {
            sql_parser_set_error(p, "syntax error (expected table name after OF)")
            return 1
        }
        sql_parser_advance(p)  // rel
        if sql_parser_match_tt(p, TK_DOT) == 1 {
            let rt2: *SqlToken = sql_parser_peek(p)
            if rt2.token_type != TK_IDENTIFIER && rt2.token_type != TK_KEYWORD {
                sql_parser_set_error(p, "syntax error (expected name after . in OF list)")
                return 1
            }
            sql_parser_advance(p)
        }
        while sql_parser_match_tt(p, TK_COMMA) == 1 {
            let rn: *SqlToken = sql_parser_peek(p)
            if rn.token_type != TK_IDENTIFIER && rn.token_type != TK_KEYWORD {
                sql_parser_set_error(p, "syntax error (expected table name after comma in OF list)")
                return 1
            }
            sql_parser_advance(p)
            if sql_parser_match_tt(p, TK_DOT) == 1 {
                let rn2: *SqlToken = sql_parser_peek(p)
                if rn2.token_type != TK_IDENTIFIER && rn2.token_type != TK_KEYWORD {
                    sql_parser_set_error(p, "syntax error (expected name after . in OF list)")
                    return 1
                }
                sql_parser_advance(p)
            }
        }
    }
    // NOWAIT / SKIP LOCKED ( PG: lock_strength + locked_relay_list)
    let wt: *SqlToken = sql_parser_peek(p)
    if noo706_is_word(wt, "nowait", 6) == 1 {
        sql_parser_advance(p)
        mode = mode + 16
    }
    if noo706_is_word(wt, "skip", 4) == 1 {
        let lkt: *SqlToken = sql_parser_peek_n(p, 1)
        if noo706_is_word(lkt, "locked", 6) == 1 {
            sql_parser_advance(p)  // SKIP
            sql_parser_advance(p)  // LOCKED
            mode = mode + 32
        }
    }
    node.lock_mode = mode
    return 0
}

// intern: subquery-SELECT mét set-operatie-vervolg. De call-sites die
// JOIN ( SELECT ... ), CTE-body AS ( SELECT ... )) riepen voorheen de
// KALE sql_parse_select aan — die stopt vóór UNION/INTERSECT/EXCEPT,
// waarna de verwachte ')' uitbleef -> 42601 "expected ) after derived
// table subquery" / "after CTE body". De top-level dispatch heeft wél
// een set-op-chaining-tak; deze helper geeft subquery-contexten
// hetzelfde gedrag: parse de SELECT en keten eventuele set-ops (recursief
// via sql_parse_compound_query, inclusief chained a UNION b UNION c en
// trailing ORDER BY/LIMIT-lift intern/397).
// Executor-kant is al universeel: ndb220_materialize -> ndb_execute_ast
// dispatcht AST_UNION -> ndb_exec_compound_query (internB), dus een
// compound-sub-AST op ast.left/CTE-binding werkt zonder verdere wijziging.
// intern-les: fn-def top-level, niet genest in een andere fn.
fn sql620_parse_subquery(p: *SqlParser) -> *AstNode {
    // intern: GEHAAKTE body-start — "((A) UNION (B))" als FROM/JOIN-
    // derived table of CTE-body (residu naast intern/intern; orakel
    // PG18.1 18sep: legaal, incl. armen met eigen ORDER BY/LIMIT, geneste
    // haakjes "((A))" en haakjes-compounds "(A UNION B)"). Delegeer naar
    // noo719_parse_arm (bewezen intern-b-infrastructuur: haakjes-recursie,
    // arm-scope-clauses via insert_mode=5, intern-precedentie, intern-
    // VALUES-armen) en keten eventuele vervolg-set-ops op dit niveau via
    // sql679_chain_setops. Contract onveranderd: de caller matcht de
    // buitenste ')' zelf (de arm consumeert zijn eigen paren).
    let h761: *SqlToken = sql_parser_peek(p)
    if h761.token_type == TK_LPAREN {
        let arm761: *AstNode = noo719_parse_arm(p)
        if p.error != 0 { return arm761 }
        // intern-pariteit (zelfde guard als het kale pad hieronder):
        // FOR-clause op de arm + volgend set-op = PG 0A000 (orakel 18sep:
        // "((SELECT .. FOR UPDATE)) UNION (SELECT ..)" weigert PG ook).
        if arm761.lock_mode != 0 {
            let nx761: *SqlToken = sql_parser_peek(p)
            if nx761.token_type == TK_KEYWORD {
                if nx761.keyword_id == KW_UNION || nx761.keyword_id == KW_INTERSECT || nx761.keyword_id == KW_EXCEPT {
                    sql_parser_set_error(p, noo706_lock_err(arm761.lock_mode, 5))
                    return arm761
                }
            }
        }
        return sql679_chain_setops(p, arm761)
    }
    // intern: een subquery kan ook met VALUES beginnen (orakel PG18.1:
    // "SELECT * FROM (VALUES (1) UNION SELECT 2) t" -> 2 rijen). De
    // set-op-chaining hieronder werkt op de AST_VALUES-node ongewijzigd:
    // de guards (FOR/intern) zijn no-ops op niet-SELECT armen.
    let sel: *AstNode = null_ptr()
    // intern: WITH-prefix hier niet afhandelen — callers die subquery-
    // WITH ondersteunen (IN/ANY/ALL/EXISTS/scalar-paren/FROM/JOIN-derived)
    // roepen noo1105_subquery_with direct vóór deze functie.
    let h679: *SqlToken = sql_parser_peek(p)
    if h679.token_type == TK_KEYWORD {
        if h679.keyword_id == KW_VALUES {
            sel = sql_parse_values_stmt(p)
        } else {
            sel = sql_parse_select(p)
        }
    } else {
        sel = sql_parse_select(p)
    }
    if p.error != 0 { return sel }
    let next_tok: *SqlToken = sql_parser_peek(p)
    // intern: FOR-clause links van een set-op = PG 42601 (orakel 3sep:
    // "syntax error at or near \"UNION\""). Alléén bij een volgend set-op —
    // FOR in een gewone derived-table/CTE-subquery is legaal PG (B06/B07).
    if sel.lock_mode != 0 {
        if next_tok.token_type == TK_KEYWORD {
            if next_tok.keyword_id == KW_UNION || next_tok.keyword_id == KW_INTERSECT || next_tok.keyword_id == KW_EXCEPT {
                sql_parser_set_error(p, "syntax error at or near \"UNION\" (locking clause before set operation is not allowed)")
                return sel
            }
        }
    }
    // intern: clauses-vóór-set-op ook in subquery-context = PG 42601 (O13)
    if next_tok.token_type == TK_KEYWORD {
        if next_tok.keyword_id == KW_UNION || next_tok.keyword_id == KW_INTERSECT || next_tok.keyword_id == KW_EXCEPT {
            if noo719_arm_guard(p, sel) == 1 { return sel }
        }
    }
    if next_tok.token_type == TK_KEYWORD && next_tok.keyword_id == KW_UNION {
        return sql_parse_compound_query(p, sel, 1)  // 1 = UNION
    }
    if next_tok.token_type == TK_KEYWORD && next_tok.keyword_id == KW_INTERSECT {
        return sql_parse_compound_query(p, sel, 2)  // 2 = INTERSECT
    }
    if next_tok.token_type == TK_KEYWORD && next_tok.keyword_id == KW_EXCEPT {
        return sql_parse_compound_query(p, sel, 3)  // 3 = EXCEPT
    }
    return sel
}

// intern: precedence-niveau van een set-operator. PG-bindingsvolgorde:
// INTERSECT (niveau 2) bindt strakker dan UNION en EXCEPT (niveau 1, zelfde
// niveau, links-associatief). Orakel PG18.1 :54330, 16 sep:
//   1 UNION 2 INTERSECT 2 -> [1,2]; 1 EXCEPT 2 INTERSECT 2 -> [1];
//   2 INTERSECT 2 UNION 1 -> [1,2]; 1 UNION 2 EXCEPT 3 INTERSECT 2 -> [1,2].
fn noo820_level(op: int64) -> int64 {
    if op == 2 { return 2 }
    return 1
}

// intern: precedence-climbing staart voor set-op-ketens. Bindt alleen ops
// met niveau >= min_level; de rechter-operand van elk gebonden op wordt
// recursief met niveau+1 geparseerd (strakkere ops zakken dus in de
// rechter-operand, zelfde niveau ketent links-associatief). Trailing
// ORDER BY/LIMIT blijft liggen voor de caller (intern-pad in
// sql_parse_compound_query).
fn sql820_setops_tail(p: *SqlParser, node: *AstNode, min_level: int64) -> *AstNode {
    let acc: *AstNode = node
    let go820: int64 = 1
    while go820 == 1 {
        let next_tok: *SqlToken = sql_parser_peek(p)
        if next_tok.token_type != TK_KEYWORD { return acc }
        let op820: int64 = 0
        if next_tok.keyword_id == KW_UNION {
            op820 = 1
        } else {
            if next_tok.keyword_id == KW_INTERSECT {
                op820 = 2
            } else {
                if next_tok.keyword_id == KW_EXCEPT {
                    op820 = 3
                }
            }
        }
        if op820 == 0 { return acc }
        if noo820_level(op820) < min_level { return acc }

        // intern: clauses op de vorige (diepst-rechter) arm + nóg een
        // set-op = PG 42601 (K1/K2: "A UNION B LIMIT 1 UNION C" / met
        // ORDER BY). Gehaakte armen (insert_mode=5) zijn legaal (K3).
        let prev719: *AstNode = acc
        while prev719 != null_ptr() as *AstNode && prev719.node_type == AST_UNION {
            prev719 = prev719.right
        }
        if noo719_arm_guard(p, prev719) == 1 { return acc }

        sql_parser_advance(p)
        let is_all820: int64 = 0
        if sql_parser_match_kw(p, KW_ALL) {
            is_all820 = 1
        }
        // intern-b: rechter-arm mag gehaakt zijn ("A UNION (SELECT ..
        // ORDER BY id)" — D2-42601). noo719_parse_arm handelt haakjes,
        // arm-scope-clauses (marker insert_mode=5) en geneste ketens af;
        // kale armen zijn exact het oude sql_parse_select-gedrag.
        let r_sel: *AstNode = noo719_parse_arm(p)
        if p.error != 0 { return acc }

        // intern: FOR-clause op elke nieuwe rechter-SELECT = PG 0A000
        if r_sel.lock_mode != 0 {
            sql_parser_set_error(p, noo706_lock_err(r_sel.lock_mode, 5))
            return acc
        }

        let r_node: *AstNode = sql820_setops_tail(p, r_sel, noo820_level(op820) + 1)
        if p.error != 0 { return acc }

        let wrap: *AstNode = sql_ast_alloc(AST_UNION)
        wrap.left = acc
        wrap.right = r_node
        wrap.op = op820           // 1=UNION, 2=INTERSECT, 3=EXCEPT
        wrap.int_val = is_all820  // 0=DISTINCT, 1=ALL (intern)
        acc = wrap
    }
    return acc
}

// intern-b: parse één set-op-arm. Kale arm = legacy sql_parse_select (die
// eet trailing clauses — de compound-caller lift ze via het donor-pad).
// GEHAAKTE arm "( SELECT .. [ORDER BY/LIMIT ..] )" = eigen clause-scope:
// clauses binnen de haakjes blijven ARM-SCOPE (marker insert_mode=5 op de
// SELECT-node; orakel O06/O07/O08: "(SELECT 'x' LIMIT 1)"-limiet overleeft
// de union), na ')' kan de compound top-clauses expliciet krijgen (O09/
// O10/O19: "A UNION (B) ORDER BY/LIMIT" = totaal-scope). Geneste haakjes
// "((SELECT ..))" en haakjes-compounds "(A UNION B)" via recursie + het
// bestaande sql_parse_compound_query-pad (intern-straat).
// intern-les: top-level fn-def.
// intern: set-op-chaining ná een VALUES-rijenbron. PG draait VALUES
// als volwaardig set-op-lid: "VALUES (1) UNION SELECT 1" en
// "SELECT 1 UNION VALUES (1)" (orakel PG18.1 -> [(1,)] resp. 2 rijen
// bij [VALUES (1) UNION SELECT 2]). vijf parse-sites behandelden VALUES
// als rijenbron maar ketenden niets — het UNION-token bleef liggen
// (42601 "syntax error at or near UNION") of viel in de expressie-
// parser ("unexpected token in expression").
// Hergebruik: sql_parse_compound_query consumeert het op-keyword zelf,
// handelt ALL/chaining/lift/precedence (intern) af en parseert de
// rechter-arm via noo719_parse_arm (die sinds deze fix VALUES kent).
// Guards zijn no-ops op AST_VALUES-armen: noo719_arm_guard checkt
// node_type != AST_SELECT -> return 0; lock_mode is 0 op AST_VALUES.
// Retourneert de (eventueel nieuwe compound-)top; bij p.error != 0 of
// zonder set-op is dat de ongewijzigde input-node.
fn sql679_chain_setops(p: *SqlParser, node679: *AstNode) -> *AstNode {
    let nt679: *SqlToken = sql_parser_peek(p)
    if nt679.token_type != TK_KEYWORD { return node679 }
    if nt679.keyword_id != KW_UNION {
        if nt679.keyword_id != KW_INTERSECT {
            if nt679.keyword_id != KW_EXCEPT {
                return node679
            }
        }
    }
    if noo719_arm_guard(p, node679) == 1 { return node679 }
    let op679: int64 = 0
    if nt679.keyword_id == KW_UNION {
        op679 = 1
    } else {
        if nt679.keyword_id == KW_INTERSECT {
            op679 = 2
        } else {
            op679 = 3
        }
    }
    return sql_parse_compound_query(p, node679, op679)
}

fn noo719_parse_arm(p: *SqlParser) -> *AstNode {
    let t719: *SqlToken = sql_parser_peek(p)
    // intern: kale VALUES-arm — orakel PG18.1 accepteert VALUES als
    // set-op-lid ("SELECT 1 UNION VALUES (2)" -> 2 rijen). Binnen
    // haakjes "(VALUES (1)) UNION (SELECT 2)" levert de recursie hier
    // een AST_VALUES-node op; de compound-caller en de executor
    // (AST_UNION -> ndb_execute_ast -> AST_VALUES-dispatch) zijn
    // node-type-universeel.
    if t719.token_type == TK_KEYWORD {
        if t719.keyword_id == KW_VALUES {
            return sql_parse_values_stmt(p)
        }
    }
    if t719.token_type != TK_LPAREN {
        return sql_parse_select(p)
    }
    sql_parser_advance(p)  // consume (
    let inner719: *AstNode = noo719_parse_arm(p)
    if p.error != 0 { return inner719 }
    // set-op-keten binnen de haakjes? (recursief; compound fn consumeert
    // het op-keyword zelf en handelt chain + interne lift/expliciet af)
    let nt719: *SqlToken = sql_parser_peek(p)
    if nt719.token_type == TK_KEYWORD {
        // intern (intern-pariteit): FOR-locking-clause op de arm vóór
        // een set-op binnen de haakjes = PG 0A000 (orakel 18sep:
        // "((SELECT .. FOR UPDATE) UNION (SELECT ..))" -> "FOR UPDATE is
        // not allowed with UNION/INTERSECT/EXCEPT"). Kale subquery-armen
        // vangt sql620_parse_subquery; rechter-armen vangen
        // sql_parse_compound_query/sql820_setops_tail — alleen deze
        // binnen-haakjes linker-arm miste de guard (zou stil passeren).
        if nt719.keyword_id == KW_UNION || nt719.keyword_id == KW_INTERSECT || nt719.keyword_id == KW_EXCEPT {
            if inner719.lock_mode != 0 {
                sql_parser_set_error(p, noo706_lock_err(inner719.lock_mode, 5))
                return inner719
            }
        }
        if nt719.keyword_id == KW_UNION {
            inner719 = sql_parse_compound_query(p, inner719, 1)
        } else {
            if nt719.keyword_id == KW_INTERSECT {
                inner719 = sql_parse_compound_query(p, inner719, 2)
            } else {
                if nt719.keyword_id == KW_EXCEPT {
                    inner719 = sql_parse_compound_query(p, inner719, 3)
                }
            }
        }
    }
    if p.error != 0 { return inner719 }
    // intern: clauses bínnen de haakjes vóór ')' ("(A UNION B) ORDER BY
    // name LIMIT 2" — P3: compound returned, trailing clauses zijn nog
    // niet gegeten). Dit zijn HAAKJES-SCOPE-clauses op de arm zelf.
    if noo719_parse_top_clauses(p, inner719) == 1 { return inner719 }
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        sql_parser_set_error(p, "expected ) after parenthesized set operation arm")
        return inner719
    }
    // marker: alleen op armen mét eigen clauses (arm-scope; donor-lift en
    // executor-legacy-lift moeten ze NIET naar de top tillen — O10/P3).
    // geldt voor kale SELECT-armen ÉN gehaakte compound-armen (wiens
    // clauses via het top-clauses-pad hierboven op de arm zelf staan).
    if inner719.node_type == AST_SELECT || inner719.node_type == AST_UNION {
        if inner719.num_order_by > 0 || inner719.has_limit != 0 || inner719.has_offset != 0 {
            inner719.insert_mode = 5
        }
    }
    return inner719
}

// intern-b: expliciete trailing clauses op een compound-top (of een kale
// gehaakte arm die zélf het statement is, orakel O15). Nodig omdat een
// gehaakte rechter-arm bij ')' stopt — niemand at de trailing clause.
// Dubbele clauses (al gezet via donor-lift of arm-intern) = PG 42601-
// vorm ("syntax error at or near ..."), nooit stíl overschrijven.
// Return 1 = parse-error geplaatst.
fn noo719_parse_top_clauses(p: *SqlParser, node719: *AstNode) -> int64 {
    let ot719: *SqlToken = sql_parser_peek(p)
    if ot719.token_type == TK_KEYWORD && ot719.keyword_id == KW_ORDER {
        if node719.num_order_by > 0 {
            sql_parser_set_error(p, "syntax error at or near \"ORDER\"")
            return 1
        }
        sql_parser_advance(p)
        if sql_parser_match_kw(p, KW_BY) == 0 {
            sql_parser_set_error(p, "syntax error at or near \"ORDER\"")
            return 1
        }
        let items719: *OrderItem = ndb_arena_alloc(16 * sizeof(OrderItem)) as *OrderItem
        let n719: int64 = 0
        let oe719: *AstNode = sql_parse_expr(p)
        items719[n719].expr = oe719
        items719[n719].is_desc = 0
        items719[n719].nulls_mode = 0
        if sql_parser_match_kw(p, KW_DESC) {
            items719[n719].is_desc = 1
        } else {
            sql_parser_match_kw(p, KW_ASC)
        }
        let nm719: int64 = sql_parse_ob_nulls(p)
        if nm719 == 0 - 1 {
            sql_parser_set_error(p, "expected FIRST or LAST after NULLS in ORDER BY")
            return 1
        }
        items719[n719].nulls_mode = nm719
        n719 = n719 + 1
        let more719: int64 = 1
        while more719 == 1 {
            if sql_parser_match_tt(p, TK_COMMA) == 0 { more719 = 0 } else {
                if n719 >= 16 { more719 = 0 } else {
                    let oe2719: *AstNode = sql_parse_expr(p)
                    items719[n719].expr = oe2719
                    items719[n719].is_desc = 0
                    items719[n719].nulls_mode = 0
                    if sql_parser_match_kw(p, KW_DESC) {
                        items719[n719].is_desc = 1
                    } else {
                        sql_parser_match_kw(p, KW_ASC)
                    }
                    let nm2719: int64 = sql_parse_ob_nulls(p)
                    if nm2719 == 0 - 1 {
                        sql_parser_set_error(p, "expected FIRST or LAST after NULLS in ORDER BY")
                        return 1
                    }
                    items719[n719].nulls_mode = nm2719
                    n719 = n719 + 1
                }
            }
        }
        node719.order_by = items719
        node719.num_order_by = n719
    }
    // LIMIT (alléén als nog niet gezet; anders PG-42601-vorm bij dubbel)
    let lt719: *SqlToken = sql_parser_peek(p)
    if lt719.token_type == TK_KEYWORD && lt719.keyword_id == KW_LIMIT {
        if node719.has_limit != 0 {
            sql_parser_set_error(p, "syntax error at or near \"LIMIT\"")
            return 1
        }
        sql_parser_advance(p)
        let le719: int64 = sql_parse_limit_offset_arg(p, node719, 1)
        if le719 == 1 { return 1 }
        let lr719: *SqlToken = sql_parser_peek(p)
        if sql_tok336_is_row(lr719) == 1 { sql_parser_advance(p) }
    }
    // OFFSET (+ ROWS-vorm)
    let ft719: *SqlToken = sql_parser_peek(p)
    if ft719.token_type == TK_KEYWORD && ft719.keyword_id == KW_OFFSET {
        if node719.has_offset != 0 {
            sql_parser_set_error(p, "syntax error at or near \"OFFSET\"")
            return 1
        }
        sql_parser_advance(p)
        let fe719: int64 = sql_parse_limit_offset_arg(p, node719, 0)
        if fe719 == 1 { return 1 }
        let fr719: *SqlToken = sql_parser_peek(p)
        if sql_tok336_is_row(fr719) == 1 { sql_parser_advance(p) }
    }
    // FETCH FIRST/NEXT (helper plaatst zelf de juiste fouten)
    let fch719: int64 = sql_parse336_fetch_clause(p, node719)
    if fch719 == 1 { return 1 }
    return 0
}

// intern: PG-pariteitsguard — een kale SELECT met trailing ORDER BY/
// LIMIT/OFFSET-clauses mag NIET als linker-arm van een set-op dienen
// (orakel O13: "SELECT .. LIMIT 1 UNION SELECT 'x'" -> PG 42601
// 'syntax error at or near "UNION"'; clauses zonder haakjes horen bij
// het TOTALE resultaat en alleen rechts/boven). Binnen haakjes is de
// vorm wél legaal (O24) — die armen lopen via noo719_parse_arm en
// dragen insert_mode=5. intern-les: top-level fn-def.
fn noo719_arm_guard(p: *SqlParser, left719: *AstNode) -> int64 {
    if left719 == null_ptr() as *AstNode { return 0 }
    if left719.node_type != AST_SELECT { return 0 }
    if left719.insert_mode == 5 { return 0 }
    if left719.num_order_by > 0 || left719.has_limit != 0 || left719.has_offset != 0 {
        sql_parser_set_error(p, "syntax error at or near \"UNION\"")
        return 1
    }
    return 0
}

// internB: Parse compound query (UNION/INTERSECT/EXCEPT)
// op: 1=UNION, 2=INTERSECT, 3=EXCEPT
// left is the first SELECT AST. Parses optional ALL, then next SELECT.
fn sql_parse_compound_query(p: *SqlParser, left: *AstNode, op: int64) -> *AstNode {
    // intern: kale linker-arm met clauses = PG 42601 (O13/P2/P4: clauses
    // vóór een set-op zijn illegaal; gehaakte armen dragen insert_mode=5
    // en passeren). Vangt ook de arm-recursie "(SELECT .. LIMIT 1 UNION ..)".
    if noo719_arm_guard(p, left) == 1 { return left }
    // Consume UNION/INTERSECT/EXCEPT keyword
    sql_parser_advance(p)

    // Check for ALL keyword. intern: ALL is legal bij ALLE drie de set-ops
    // (PG: UNION ALL / INTERSECT ALL / EXCEPT ALL — multiset-vormen; kale
    // vorm = DISTINCT). Voorheen consumeerde alléén op==1 (UNION) het
    // keyword: bij INTERSECT ALL / EXCEPT ALL bleef het ALL-token staan,
    // startte de rechter-SELECT op ALL -> 42601 "unexpected token in
    // expression" (ticket-repro: élke vorm). PG accepteert géén
    // INTERSECT DISTINCT/EXCEPT DISTINCT-schrijfwijze (42601), dus geen
    // match-DISTINCT-tak nodig.
    let is_all: int64 = 0
    if sql_parser_match_kw(p, KW_ALL) {
        is_all = 1
    }

    // Parse the right SELECT
    // intern-b: rechter-arm mag gehaakt zijn (D2). noo719_parse_arm =
    // legacy sql_parse_select voor kale armen + haakjes-afhandeling.
    let right: *AstNode = noo719_parse_arm(p)

    // intern: de rechter-operand mag zelf nog strakkere ops (INTERSECT)
    // ketenen — parse hem met min-niveau niveau(op)+1 vóór de node wordt
    // gebouwd, zodat A UNION B INTERSECT C als A UNION (B INTERSECT C)
    // bindt (PG-precedentie) i.p.v. het oude links-associatieve
    // (A UNION B) INTERSECT C met stille verkeerde rijen.
    let right820: *AstNode = right
    if right.lock_mode == 0 {
        right820 = sql820_setops_tail(p, right, noo820_level(op) + 1)
    }

    // Create compound node
    let node: *AstNode = sql_ast_alloc(AST_UNION)
    node.left = left
    node.right = right820
    node.op = op           // 1=UNION, 2=INTERSECT, 3=EXCEPT
    node.int_val = is_all  // 0=DISTINCT (default), 1=ALL

    // intern: FOR-clause op de rechter-SELECT = PG 0A000 (orakel 3sep:
    // "FOR UPDATE is not allowed with UNION/INTERSECT/EXCEPT"). LEFT-kant
    // wordt vóór de set-op-dispatch afgewezen (42601 UNION-token, zie
    // sql620_parse_subquery / top-level dispatch).
    if right.lock_mode != 0 {
        sql_parser_set_error(p, noo706_lock_err(right.lock_mode, 5))
        return node
    }
    if p.error != 0 { return node }

    // intern: verdere keten op top-niveau (min-niveau 1) — zelfde/lagere
    // ops links-associatief, strakkere (INTERSECT) binden via de
    // rechter-operand-recursie in sql820_setops_tail.
    // intern: de tail EERST draaien (vroege return maakte het lift-blok
    // hieronder tot dode code — LIMIT/ORDER bleef in de rechter-arm hangen:
    // "A UNION B LIMIT 2" gaf stíl álle rijen), daarna de trailing
    // ORDER BY/LIMIT van de diepst-rechter arm naar het TOP-compound
    // liften (PG: trailing clause hoort bij het totale resultaat). Let op:
    // sql820_setops_tail stopt vóór ORDER/LIMIT — de arm die de trailing
    // clause at, is right van de top-node (of van de binnenste wrap bij
    // "A UNION B UNION C LIMIT 2": ook daar is dat right van de top).
    let top719: *AstNode = sql820_setops_tail(p, node, 1)
    if p.error != 0 { return top719 }
    // intern: de trailing ORDER BY/LIMIT/OFFSET is door sql_parse_select
    // van de LAATST-geparsede arm gegeten. Zoek die arm: daal vanaf de top
    // via .right tot de eerste niet-AST_UNION node (diepst-rechts = laatst
    // geparsede arm — ook door tussenliggende INTERSECT-wraps, die zijn
    // zelf node_type AST_UNION) en liften naar het top-compound (PG: de
    // trailing clause hoort bij het TOTALE resultaat). Herstelt intern/397
    // die door de intern early-return hierboven dode code waren geworden.
    // intern-b: insert_mode=5 markeert een arm-met-eigen-haakjes wiens
    // ORDER/LIMIT ARM-SCOPE heeft ("A UNION (SELECT .. LIMIT 1)") — die
    // NOOIT liften (orakel O08: arm-limiet overleeft).
    let donor719: *AstNode = top719
    while donor719 != null_ptr() as *AstNode && donor719.node_type == AST_UNION {
        donor719 = donor719.right
    }
    if donor719 != null_ptr() as *AstNode {
        if donor719.insert_mode != 5 {
            if donor719.num_order_by > 0 {
                top719.order_by = donor719.order_by
                top719.num_order_by = donor719.num_order_by
                donor719.order_by = null
                donor719.num_order_by = 0
            }
            if donor719.has_limit != 0 {
                top719.limit_val = donor719.limit_val
                top719.has_limit = 1
                donor719.has_limit = 0
                donor719.limit_val = 0
                if donor719.limit_with_ties == 1 {
                    top719.limit_with_ties = 1
                    donor719.limit_with_ties = 0
                }
            }
            if donor719.has_offset != 0 {
                top719.offset_val = donor719.offset_val
                top719.has_offset = 1
                donor719.has_offset = 0
                donor719.offset_val = 0
            }
        }
    }
    // intern-b: expliciete top-clauses ná de keten ("A UNION (B) ORDER BY
    // 1 LIMIT 2": de gehaakte rechter-arm stopt bij ')' — niemand at de
    // trailing clause). Dubbele clauses = PG 42601, nooit stil overschrijven.
    if noo719_parse_top_clauses(p, top719) == 1 { return top719 }
    return top719
}

// intern: additive + bitwise in één precedence-climbing loop (PG a_expr-
// stijl). Meet-orakel :54330 (PG18.1):
//   1 + 2 & 3 = 3    -> (1+2)&3: + bindt STRAKKER dan &
//   6 & 3 + 1 = 4    -> 6&(3+1): idem
//   1 | 2 # 3 = 0    -> (1|2)#3: bitwise is LINKS-geassocieerd
//   1 << 2 << 3 = 32 -> links-assoc shifts
// De oude vlakke additive-loop kon dit niet: bitwise & zat onder additive
// in de keten waardoor 6&3+1 als (6&3)+1=3 zou parsen. Precedences:
//   prec 1: + - ||        (voormalige additive-ops)
//   prec 0: & | # << >>   (intern bitwise-ops)
// Operator-met-prec < min_prec hoort bij de aanroepende laag -> break.
// Recursie: right = sql_parse_additive_min(p, prec+1) = links-assoc.
// Vlakke while-loop, geen geneste if/else (Bug #46-discipline).
fn sql_parse_additive_min(p: *SqlParser, min_prec: int64): *AstNode {
    // intern: unair ~ (bitwise NOT) op operand-positie. PG-grammatica:
    // ~ staat in a_expr/b_expr met de LOSSTE binding — de operand is de
    // volledige additive-rest (orakel: ~1+1 = -3 = ~(1+1), ~ ~1 = 1).
    // De recursie loopt via min_prec 0 zodat ~ alle lagere niveaus ziet.
    // Let op: dit is de PREFIX-positie (expressie begint met ~). De lexer
    // kan prefix/infix niet onderscheiden (zelfde byte 126) en produceert
    // altijd TK_OP_REGEX_MATCH — hier op entry-positie (geen linker
    // operand) kan het alléén bitwise-NOT zijn, dus herinterpreteer naar
    // TK_OP_BITNOT. De echte infix-regex-~ ('a' ~ 'b') heeft een operand
    // vóór zich en bereikt deze entry nooit met ~ als eerste token.
    // ~* (TK_OP_REGEX_IMATCH, token 30) matcht hier niet -> 42601 zoals
    // PG (operator bestaat niet als prefix).
    let t330: *SqlToken = sql_parser_peek(p)
    if t330.token_type == TK_OP_BITNOT || t330.token_type == TK_OP_REGEX_MATCH {
        sql_parser_advance(p)
        let inner330: *AstNode = sql_parse_additive_min(p, 0)
        if p.error != 0 { return inner330 }
        let n330: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        n330.op = TK_OP_BITNOT
        n330.left = null_ptr()
        n330.right = inner330
        return n330
    }
    let left: *AstNode = sql_parse_json_ops(p)
    if p.error != 0 { return left }
    while true {
        let tok: *SqlToken = sql_parser_peek(p)
        let prec: int64 = 0 - 1
        if tok.token_type == TK_OP_PLUS || tok.token_type == TK_OP_MINUS ||
           tok.token_type == TK_OP_CONCAT {  // intern: || string concat
            prec = 1
        }
        if tok.token_type == TK_OP_BITAND || tok.token_type == TK_OP_BITOR ||
           tok.token_type == TK_OP_BITXOR || tok.token_type == TK_OP_LSHIFT ||
           tok.token_type == TK_OP_RSHIFT {  // intern: bitwise
            prec = 0
        }
        if prec < min_prec { break }
        let op: int64 = tok.token_type
        sql_parser_advance(p)
        // links-geassocieerd: rechter operand op prec+1 (vlakke while-loop
        // aan de buitenkant, Bug #46-discipline).
        let right: *AstNode = sql_parse_additive_min(p, prec + 1)
        if p.error != 0 { return left }
        let node: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        node.op = op
        node.left = left
        node.right = right
        left = node
    }
    return left
}

fn sql_parse_additive(p: *SqlParser): *AstNode {
    return sql_parse_additive_min(p, 0)
}

// intern: JSON-operatoren in PG-precedence (tussen primary en * —
// orakel :54330: 'x'::json->'a' = ('x'::json)->'a'; 2*3->1 = error
// 'operator does not exist: integer -> integer'). Losse functie (de
// bestaande keten is al 5 lagen diep; NC-fn's zijn top-level).
// Links-geassocieerd, vlakke while-loop (Bug #46-discipline).
// intern-r2 TIMEOUT-FIX: deze laag roept sql_parse_EXPONENT aan (de
// laag eronder), NIET sql_parse_multiplicative — die begint zelf weer
// met sql_parse_json_ops, dus de vorige vorm (json_ops ↔ multiplicative)
// was een oneindige recursie zonder token-consumptie: eerste query met
// een expressie hing de runner (timeout run fe473b5f). Precedence blijft
// correct: JSON-ops binden STRAKKER dan * / % (hoger in de keten).
fn sql_parse_json_ops(p: *SqlParser): *AstNode {
    let left629: *AstNode = sql_parse_multiplicative(p)
    if p.error != 0 { return left629 }
    let scanning629: int64 = 1
    while scanning629 == 1 {
        let tok629: *SqlToken = sql_parser_peek(p)
        let jop: int64 = 0
        if tok629.token_type == TK_OP_JSON_ARROW { jop = TK_OP_JSON_ARROW }
        if tok629.token_type == TK_OP_JSON_ARROW_TEXT { jop = TK_OP_JSON_ARROW_TEXT }
        if tok629.token_type == TK_OP_JSON_PATH { jop = TK_OP_JSON_PATH }
        if tok629.token_type == TK_OP_JSON_PATH_TEXT { jop = TK_OP_JSON_PATH_TEXT }
        if tok629.token_type == TK_OP_JSON_CONTAINS { jop = TK_OP_JSON_CONTAINS }
        // intern: array <@ (contained) / && (overlap) — zelfde
        // precedence-laag als @> (PG: alle drie generic operators).
        if tok629.token_type == TK_OP_ARRAY_CONTAINED763 { jop = TK_OP_ARRAY_CONTAINED763 }
        if tok629.token_type == TK_OP_ARRAY_OVERLAP763 { jop = TK_OP_ARRAY_OVERLAP763 }
        // intern: <-> geo-afstand — zelfde generic-operator-laag als
        // @>/<@/&& (PG: alle vier "any operator"-precedence).
        if tok629.token_type == TK_OP_GEO_DISTANCE740 { jop = TK_OP_GEO_DISTANCE740 }
        // intern: #- (path-delete)
        if tok629.token_type == TK_OP_JSON_PATH_DEL { jop = TK_OP_JSON_PATH_DEL }
        // intern: @? @@ ?| ?& (jsonpath- en key-list-operatoren)
        if tok629.token_type == TK_OP_JSON_PATH_EXISTS { jop = TK_OP_JSON_PATH_EXISTS }
        if tok629.token_type == TK_OP_JSON_PATH_MATCH { jop = TK_OP_JSON_PATH_MATCH }
        if tok629.token_type == TK_OP_KEYS_ANY { jop = TK_OP_KEYS_ANY }
        if tok629.token_type == TK_OP_KEYS_ALL { jop = TK_OP_KEYS_ALL }
        // intern: !/!! in INFIX-positie — PG geeft 42883 "operator does
        // not exist"; parse als generic-operator-BINARY (zelfde laag als
        // @>/<@/&& — PG "any other operator"-precedence) zodat de
        // executor de statische 42883 kan renderen i.p.v. 42601.
        if tok629.token_type == TK_OP_DOUBLEFACT675 { jop = TK_OP_DOUBLEFACT675 }
        if tok629.token_type == TK_OP_BANG675 { jop = TK_OP_BANG675 }
        // '?' in INFIX-positie = jsonb ? text (key-exists). Prefix-positie
        // (parameter-placeholder) bereikt deze loop nooit met een linker
        // operand — sql_parse_primary_inner consumed '? ' al als PARAM.
        if tok629.token_type == TK_QUESTION { jop = TK_OP_JSON_EXISTS }
        if jop == 0 { scanning629 = 0 }
        if scanning629 == 1 {
            sql_parser_advance(p)
            let right629: *AstNode = sql_parse_multiplicative(p)
            if p.error != 0 { return left629 }
            let bnode629: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
            bnode629.op = jop
            bnode629.left = left629
            bnode629.right = right629
            left629 = bnode629
        }
    }
    return left629
}

fn sql_parse_multiplicative(p: *SqlParser): *AstNode {
    // intern: json-ops zitten één laag hoger (additive_min → json_ops →
    // hier) — hier zat eerst de wederzijdse recursie json_ops ↔
    // multiplicative (oneindige loop). Exponent is weer de basis.
    let left: *AstNode = sql_parse_exponent(p)
    if p.error != 0 { return left }
    while true {
        let tok: *SqlToken = sql_parser_peek(p)
        if tok.token_type == TK_STAR || tok.token_type == TK_OP_SLASH || tok.token_type == TK_OP_PERCENT {
            let op: int64 = tok.token_type
            sql_parser_advance(p)
            let right: *AstNode = sql_parse_exponent(p)
            if p.error != 0 { return left }
            let node: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
            node.op = op
            node.left = left
            node.right = right
            left = node
        } else {
            break
        }
    }
    return left
}

// intern: ^ exponent-laag. PG-precedence (orakel :54329 gemeten):
//   2*3^2 = 18   (^ bindt strakker dan *)
//   -2^2  = 4    (unair min bindt strakker dan ^)
//   2^3^2 = 64   (^ is LINKS-geassocieerd in PG — niet rechts!)
// Onder: sql_parse_exponent_operand (primary + unair min + postfix).
fn sql_parse_exponent(p: *SqlParser): *AstNode {
    let base: *AstNode = sql_parse_exponent_operand(p)
    if p.error != 0 { return base }
    while true {
        let tok: *SqlToken = sql_parser_peek(p)
        if tok.token_type == TK_OP_CARET {
            sql_parser_advance(p)
            // links-geassocieerd: volgende operand in DEZELFDE laag
            // (vlakke while-loop, Bug #46-discipline)
            let right: *AstNode = sql_parse_exponent_operand(p)
            if p.error != 0 { return base }
            let node: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
            node.op = TK_OP_CARET
            node.left = base
            node.right = right
            base = node
        } else {
            break
        }
    }
    return base
}

// intern: operand van ^ = primary met unair min + :: postfix. In PG is
// -2^2 = -(2^2): het minteken hoort bij de EXPONENT-operand, niet aan de
// linkerkant van ^. Deze laag legt unair min dus bewust rond primary.
fn sql_parse_exponent_operand(p: *SqlParser): *AstNode {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_OP_MINUS {
        sql_parser_advance(p)
        let inner: *AstNode = sql_parse_exponent_operand(p)
        if p.error != 0 { return inner }
        // intern D2: -<interval_literal> => negate INTERVAL literal (zelfde
        // fix als primary_inner-regel ~6097; DEZE laag ziet het minteken
        // EERST voor operanden, dus zonder deze tak wikkelt -interval als
        // BINARY(0-iv) -> integer-typing -> rauwe seconden-render '-5400'
        // i.p.v. PG interval-render '-01:30:00').
        if inner.node_type == AST_EXPR_INTERVAL {
            inner.int_val = 0 - inner.int_val
            inner.string_val_len = 0 - inner.string_val_len
            inner.limit_val = 0 - inner.limit_val
            return inner
        }
        // intern: -<int_literal> => genegate INT literal (zelfde fuse
        // als primary_inner ~8605): de exponent-operand-ladder ziet het
        // minteken vóór primary; zonder deze tak wikkelt -<20dig> als
        // BINARY(0-x) waar de executor int-arith draait op de wrapped
        // int_val -> vals 22003 'integer out of range' i.p.v. exact
        // render via het -2 tekst-kanaal.
        if inner.node_type == AST_EXPR_INT {
            inner.int_val = 0 - inner.int_val
            if inner.limit_val == 1 {
                if inner.string_val != null_ptr() as *int8 {
                    let ol1109e: int64 = inner.string_val_len
                    let nd1109e: int64 = ndb_arena_alloc(ol1109e + 3)
                    ndb_byte_set(nd1109e, 0, 45)
                    let cp1109e: int64 = 0
                    while cp1109e < ol1109e {
                        ndb_byte_set(nd1109e, cp1109e + 1,
                                     ndb_byte_get(inner.string_val, cp1109e))
                        cp1109e = cp1109e + 1
                    }
                    ndb_byte_set(nd1109e, ol1109e + 1, 0)
                    inner.string_val = nd1109e as *int8
                    inner.string_val_len = ol1109e + 1
                }
            }
            return inner
        }
        // intern r4: -<real_literal> fuse op exponent-niveau (zelfde
        // idioom als primary intern): zonder deze tak wikkelt -<real>
        // als BINARY(0-x) en raakt het exacte-tekst-kanaal de negatie
        // kwijt (orakel: -12345678901234567890.5).
        if inner.node_type == AST_EXPR_REAL {
            inner.real_val = 0.0 - inner.real_val
            if inner.string_val_len > 18 {
                if inner.string_val != null_ptr() as *int8 {
                    let ol1109x: int64 = inner.string_val_len
                    let nd1109x: int64 = ndb_arena_alloc(ol1109x + 3)
                    ndb_byte_set(nd1109x, 0, 45)
                    let cp1109x: int64 = 0
                    while cp1109x < ol1109x {
                        ndb_byte_set(nd1109x, cp1109x + 1,
                                     ndb_byte_get(inner.string_val, cp1109x))
                        cp1109x = cp1109x + 1
                    }
                    ndb_byte_set(nd1109x, ol1109x + 1, 0)
                    inner.string_val = nd1109x as *int8
                    inner.string_val_len = ol1109x + 1
                }
            }
            return inner
        }
        let node: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        node.op = TK_OP_MINUS
        node.left = null_ptr()
        node.right = inner
        return node
    }
    if tok.token_type == TK_OP_PLUS {
        sql_parser_advance(p)
        return sql_parse_exponent_operand(p)
    }
    return sql_parse_primary_postfix(p, sql_parse_primary_inner(p))
}

// intern BEVINDING 1 FIX: depth-guard wrapper. Pitfall 16-veilig:
// intern: pg-style cast shorthand expr::TYPE. Postfix-loop op de
// primary-resultaat-node: elke ::<type> wikkelt de node in een AST_EXPR_CAST
// (zelfde target-type-resolutie als CAST(expr AS type), intern). Vlakke
// while-loop zonder geneste if/else (Bug #46-discipline). cur is param-init
// en wordt alleen her-toegewezen aan een nieuwe CAST-wrapper — veilig volgens
// de intern-tabel (param-init reassign).
// intern: AT TIME ZONE 'zone'-postfix op een primary. PG-grammar:
// a_expr AT TIME ZONE Sconst. Koppelt STRAKKER dan binaire operatoren,
// losser dan ::. Herbruikt in een lus (dubbele roundtrip sweep-vorm).
// Desugar: AST_EXPR_ATZONE849; left = operand, right = STRING-node.
// "at"/"time"/"zone" zijn géén keywords hier — kolommen mogen zo heten
// (intern-5-les), dus alléén matchen als STRING direct op ZONE volgt.
fn sql849_parse_at_zone(p: *SqlParser, node: *AstNode) -> *AstNode {
    let cur849: *AstNode = node
    let scan849: int64 = 1
    while scan849 == 1 {
        let t849a: *SqlToken = sql_parser_peek(p)
        if t849a.token_type != TK_IDENTIFIER { scan849 = 0 }
        if scan849 == 1 {
            if t849a.text_len != 2 { scan849 = 0 }
        }
        if scan849 == 1 {
            if t849a.text == null_ptr() as *int8 { scan849 = 0 }
        }
        if scan849 == 1 {
            if sql_iequals_str(t849a.text, "at", 2) != 1 { scan849 = 0 }
        }
        if scan849 == 1 {
            let t849b: *SqlToken = sql_parser_peek_n(p, 1)
            let t849c: *SqlToken = sql_parser_peek_n(p, 2)
            let t849d: *SqlToken = sql_parser_peek_n(p, 3)
            if t849b.text_len != 4 || t849c.text_len != 4 { scan849 = 0 }
            if scan849 == 1 {
                if sql_iequals_str(t849b.text, "time", 4) != 1 { scan849 = 0 }
            }
            if scan849 == 1 {
                if sql_iequals_str(t849c.text, "zone", 4) != 1 { scan849 = 0 }
            }
            if scan849 == 1 {
                if t849d.token_type != TK_STRING { scan849 = 0 }
            }
            if scan849 == 1 {
                sql_parser_advance(p)  // AT
                sql_parser_advance(p)  // TIME
                sql_parser_advance(p)  // ZONE
                let z849: *SqlToken = sql_parser_peek(p)
                let znode849: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
                znode849.string_val = z849.text
                znode849.string_val_len = z849.text_len
                sql_parser_advance(p)  // 'zone'
                let az849: *AstNode = sql_ast_alloc(AST_EXPR_ATZONE849)
                az849.left = cur849
                az849.right = znode849
                cur849 = az849
            }
        }
    }
    return cur849
}

// intern: COLLATE <naam> postfix op primary-niveau. PG-grammar:
// c_expr COLLATE any_name — bindt STRAKKER dan vergelijkingsoperators,
// dus 'a' COLLATE "C" < 'B' parset als ('a' COLLATE "C") < 'B'.
// Semantiek (orakel PG18.1 :54330, 14sep gemeten):
//   - "C"/"POSIX" (gequoted, case-SENSITIEF per lexer: bare identifiers
//     folden naar lowercase intern, gequote blijven exact) = byte-wise
//     vergelijken = NDB's bestaande strcmp-default → node zelf terug
//     (no-op), ORAKEL-EXACT zonder executor-wijziging.
//   - bare C/POSIX (gefold naar c/posix) én elke andere naam →
//     42704 'collation "..." for encoding "UTF8" does not exist'.
//     C-helper rendert het PG-bericht (dynamische naam).
//   - TK_STRING als naam ('C') → 42601 syntax (PG: syntax error at or
//     near "'C'"); geen naam-token → 42601.
//   - literal LHS van niet-string type (int/real/bool) of CAST-node met
//     niet-text doel → 42804 "collations are not supported by type ..."
//     (orakel: integer/numeric/boolean/date). NULL-literal en onbekende
//     (kolom/param/fn/case) types mogen door — kolom-COLLATE is legale
//     SQL, type-check daar is executor-domein (hier alleen literal-
//     meest-voorkomende gevallen; unknown/param laat PG ook door).
// Save/restore van p.pos: bij mismatch exact terug.
// intern r2 helpers: case-SENSITIEVE exacte naam-match (lexer foldt bare
// identifiers naar lowercase, gequote blijven exact — "C" blijft C, kale C
// wordt c en matcht dan niet: orakel-exact, PG kent geen c/posix-collatie).
fn sql841_name_is(t: *SqlToken, want: *int8, want_len: int64) -> int64 {
    if t.text_len != want_len { return 0 }
    if t.text == null_ptr() as *int8 { return 0 }
    let i: int64 = 0
    while i < want_len {
        if ndb_byte_get(t.text, i) != ndb_byte_get(want, i) { return 0 }
        i = i + 1
    }
    return 1
}

// Bytewise-collaties (orakel PG18.1, 14sep gemeten): C, POSIX, ucs_basic,
// pg_c_utf8, default, C.UTF-8 — allemaal exact byte-vergelijking op het
// orakel, dus no-op op de NDB-default compare (ORAKEL-EXACT).
fn sql841_is_bytewise(t: *SqlToken) -> int64 {
    if t.text_len == 1 {
        if t.text != null_ptr() as *int8 {
            if ndb_byte_get(t.text, 0) == 67 { return 1 }
        }
        return 0
    }
    if sql841_name_is(t, "POSIX", 5) == 1 { return 1 }
    if sql841_name_is(t, "ucs_basic", 9) == 1 { return 1 }
    if sql841_name_is(t, "pg_c_utf8", 9) == 1 { return 1 }
    if sql841_name_is(t, "default", 7) == 1 { return 1 }
    if sql841_name_is(t, "C.UTF-8", 7) == 1 { return 1 }
    return 0
}

// Locale-vorm ll_CC (nl_NL, en_US, en_US.UTF-8, ...): bestaat meestal wél
// in PG (libc/ICU-catalogus, 1158 namen gemeten) maar is NIET bytewise —
// eerlijk luid 0A000 i.p.v. verzonnen 42704 of stil verkeerde sortering.
fn sql841_is_locale_shaped(t: *SqlToken) -> int64 {
    if t.text_len < 5 { return 0 }
    if t.text == null_ptr() as *int8 { return 0 }
    let c0: int64 = ndb_byte_get(t.text, 0)
    let c1: int64 = ndb_byte_get(t.text, 1)
    let us: int64 = ndb_byte_get(t.text, 2)
    let c3: int64 = ndb_byte_get(t.text, 3)
    let c4: int64 = ndb_byte_get(t.text, 4)
    if c0 < 97 { return 0 }
    if c0 > 122 { return 0 }
    if c1 < 97 { return 0 }
    if c1 > 122 { return 0 }
    if us != 95 { return 0 }
    if c3 < 65 { return 0 }
    if c3 > 90 { return 0 }
    if c4 < 65 { return 0 }
    if c4 > 90 { return 0 }
    return 1
}

fn sql_parse_collate841(p: *SqlParser, left: *AstNode) -> *AstNode {
    // intern r2. Orakel-volgorde (PG18.1, 14sep gemeten):
    //   1. syntax: naam als string-literal -> 42601 "at or near "'C'""
    //   2. LHS-type: niet-collateerbaar -> 42804 (exacte PG-type-namen)
    //   3. bestaan: bytewise-set -> no-op; ll_CC-locale-vorm -> 0A000;
    //      rest -> 42704 "collation ... does not exist"
    // Kale COLLATE zonder naam = ALIAS in PG (SELECT 'a' COLLATE -> kolom
    // "collate"): dan NIET consumeren, de alias-parser neemt 'm over.
    // r2b: LOOP voor dubbele COLLATE (a COLLATE "C" COLLATE "POSIX" —
    // PG: toegestaan, laatste wint; mismatch C vs POSIX -> 42P21 apart).
    let coll_scanning841: int64 = 1
    let result841: *AstNode = left
    while coll_scanning841 == 1 {
        let t1: *SqlToken = sql_parser_peek(p)
        if t1.token_type != TK_IDENTIFIER { coll_scanning841 = 0 }
        if coll_scanning841 == 1 {
            if t1.text_len != 7 { coll_scanning841 = 0 }
        }
        if coll_scanning841 == 1 {
            if t1.text == null_ptr() as *int8 { coll_scanning841 = 0 }
        }
        if coll_scanning841 == 1 {
            if sql_iequals_str(t1.text, "collate", 7) != 1 { coll_scanning841 = 0 }
        }
        if coll_scanning841 == 0 { return result841 }
        // Twee-token lookahead op de naam ZONDER consumptie (peek_n
        // clumpt op het EOF-token): naam moet TK_IDENTIFIER zijn.
        let cname: *SqlToken = sql_parser_peek_n(p, 1)
        if cname.token_type == TK_STRING {
            sql_parser_advance(p)
            sql_parser_set_error(p, "syntax error at or near \"'C'\"")
            return result841
        }
        if cname.token_type != TK_IDENTIFIER {
            // Naam ontbreekt (EOF/FROM/komma/operator): alias-pad,
            // COLLATE-token NIET consumeren.
            return result841
        }
        sql_parser_advance(p)  // consume COLLATE
        // LHS type-check (42804) — alleen parser-zekere types (literals,
        // CAST); kolommen/params/fn zijn executor-domein (PG doet daar
        // de parse-fase ook door).
        if result841 != null_ptr() as *AstNode {
            let nt841: int64 = result841.node_type
            if nt841 == AST_EXPR_INT {
                sql_parser_set_error(p, "collations are not supported by type integer")
                return result841
            }
            if nt841 == AST_EXPR_REAL {
                sql_parser_set_error(p, "collations are not supported by type numeric")
                return result841
            }
            if nt841 == AST_EXPR_BOOL {
                sql_parser_set_error(p, "collations are not supported by type boolean")
                return result841
            }
            if nt841 == AST_EXPR_CAST {
                let ct841: int64 = result841.op
                if ct841 == SQL_TYPE_INTEGER {
                    sql_parser_set_error(p, "collations are not supported by type integer")
                    return result841
                }
                if ct841 == SQL_TYPE_INT2 {
                    sql_parser_set_error(p, "collations are not supported by type smallint")
                    return result841
                }
                if ct841 == SQL_TYPE_INT8 {
                    sql_parser_set_error(p, "collations are not supported by type bigint")
                    return result841
                }
                if ct841 == SQL_TYPE_NUMERIC {
                    sql_parser_set_error(p, "collations are not supported by type numeric")
                    return result841
                }
                if ct841 == SQL_TYPE_REAL || ct841 == SQL_TYPE_FLOAT4 {
                    sql_parser_set_error(p, "collations are not supported by type real")
                    return result841
                }
                if ct841 == SQL_TYPE_BOOLEAN {
                    sql_parser_set_error(p, "collations are not supported by type boolean")
                    return result841
                }
                if ct841 == SQL_TYPE_BLOB {
                    sql_parser_set_error(p, "collations are not supported by type bytea")
                    return result841
                }
                if ct841 == SQL_TYPE_DATE {
                    sql_parser_set_error(p, "collations are not supported by type date")
                    return result841
                }
                if ct841 == SQL_TYPE_TIME {
                    sql_parser_set_error(p, "collations are not supported by type time without time zone")
                    return result841
                }
                if ct841 == SQL_TYPE_TIMESTAMP {
                    sql_parser_set_error(p, "collations are not supported by type timestamp without time zone")
                    return result841
                }
                if ct841 == SQL_TYPE_TIMESTAMPTZ {
                    sql_parser_set_error(p, "collations are not supported by type timestamp with time zone")
                    return result841
                }
            }
        }
        sql_parser_advance(p)  // consume naam-token
        if sql841_is_bytewise(cname) == 1 {
            // bytewise = NDB-default compare: no-op, volgende iteratie
            // pakt een eventueel volgend COLLATE (laatste wint, orakel).
            coll_scanning841 = 1
        } else {
            if sql841_is_locale_shaped(cname) == 1 {
                // Locale-collatie: bestaat in PG maar niet bytewise —
                // luid 0A000 feature-not-supported (ticket-sanctioned).
                extern fn ndb841_collation_locale(name_ptr: int64, name_len: int64) -> *int8
                sql_parser_set_error(p, ndb841_collation_locale(cname.text as int64, cname.text_len))
                return result841
            }
            // Onbekende collatie: PG-bericht 42704 exact (C-helper rendert).
            extern fn ndb841_collation_unk(name_ptr: int64, name_len: int64) -> *int8
            sql_parser_set_error(p, ndb841_collation_unk(cname.text as int64, cname.text_len))
            return result841
        }
    }
    return result841
}

// ═══ intern: postfix array-subscript-chain op een expressie ═══
// (expr)[idx] / (expr)[l:u] / x[1] — keten toegestaan op élke primary.
// Orakelkaart PG18.1 :54330 (24sep): [2]->20, [1:2]->{10,20},
// [:2]/[2:]/[:] clampen, [-1]/[0]/[5]->NULL, [2:1]->'{}',
// (1+2)[1]->42804, bare-fn/literal-subscript -> 42601.
// Desugar = intern-idioom (FUNCTION 'array_sub', int_val=2, left=
// operand) met limit_val-markers:
//   >=1 : int-literal-index (klassiek intern-pad, geldige PG-1-based
//         index; 0/negatief blijft bewust een literal -> NULL op eval)
//   -1  : expressie-index, index-node in .right
//   -2  : literal-slice, bounds (2 f64-bits slots) in case_thens-slot
//         via ndb593_flat_set; open bound = OPEN1104_LO/HI-sentinel
//   -3  : ARRAY-chain-subscript (multi-dim (ARRAY[ARRAY[...]])[1][2]):
//         cur operand is zelf een array_sub-node; evaluator herleidt
//         dimensies via geneste render — chain in .right
//   -4  : expressie-slice, bounds-expr-node in .right (left=lo, right=hi,
//         null = open; node.int_val=-4 marker)
// Static type: slice -> ARRAY-type (PG: [1:2] is nog int[]); index ->
// element-type (bestaande intern-ladder, r19990).
fn noo1104_bounds_lit(lo1104: int64, hi1104: int64) -> *AstNode {
    let bn: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
    bn.case_thens = ndb_arena_alloc(16 * sizeof(int64)) as *AstNode
    ndb593_flat_set(bn.case_thens as *int64, 0, ndb_i64_to_f64(lo1104))
    ndb593_flat_set(bn.case_thens as *int64, 1, ndb_i64_to_f64(hi1104))
    bn.num_case_pairs = 2
    return bn
}

// expressie-bounds: .left = lower-expr, .right = upper-expr (null = open)
fn noo1104_bounds_expr(low_n: *AstNode, hi_n: *AstNode) -> *AstNode {
    let be: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
    be.left = low_n
    be.right = hi_n
    be.int_val = -4
    return be
}

fn noo1104_wrap(operand: *AstNode, mark1104: int64, payload: *AstNode) -> *AstNode {
    let fw: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
    fw.name = _NDB697_ArraySub_NAME
    fw.name_len = 9
    fw.left = operand
    fw.int_val = 2
    fw.limit_val = mark1104
    fw.has_limit = 1
    fw.right = payload
    return fw
}

// Subscript-chain-parser: cursor VÓÓR '['. Retourneert gewrapte node,
// of de operand ongewijzigd als geen '[' volgt. Na de chain returnt de
// caller naar sql_parse_primary_postfix zodat ::casts ná de subscript
// blijven werken ((ARRAY[..])[2]::text).
// intern operand-guard: is de operand een array (parser-zicht)?
// Vormen: ARRAY-node, CAST met array-doel (text[]), FUNCTION met
// array-return (array_agg/regexp_matches/string_to_array/..). De
// kolomvorm (x[1]) heeft geen ctx hier — die route zit in de kolom-tak.
fn ndb1104_operand_is_array(p: *SqlParser, n: *AstNode) -> int64 {
    if n == null_ptr() { return 0 }
    if n.node_type == AST_EXPR_ARRAY { return 1 }
    if n.node_type == AST_EXPR_CAST {
        let ty1104: int64 = n.op
        if ty1104 >= SQL_TYPE_ARRAY_TEXT593 {
            if ty1104 <= SQL_TYPE_ARRAY_NUMERIC608 { return 1 }
        }
        return 0
    }
    if n.node_type == AST_EXPR_FUNCTION {
        // array_agg-familie + array-returnende scalaire fns
        if n.op == KW_ARRAY_AGG { return 1 }
        if n.op == KW_JSON_AGG || n.op == KW_JSONB_AGG { return 1 }
        let nm1104: *int8 = n.name
        if nm1104 != null_ptr() {
            if n.name_len == 15 {
                if sql_iequals_str(nm1104, "string_to_array", 15) == 1 { return 1 }
            }
            if n.name_len == 14 {
                if sql_iequals_str(nm1104, "regexp_matches", 14) == 1 { return 1 }
            }
            if n.name_len == 12 {
                if sql_iequals_str(nm1104, "regexp_match", 12) == 1 { return 1 }
            }
            if n.name_len == 9 {
                if sql_iequals_str(nm1104, "array_sub", 9) == 1 { return 1 }
            }
            if n.name_len == 10 {
                if sql_iequals_str(nm1104, "array_cat", 9) == 1 { return 1 }
                if sql_iequals_str(nm1104, "array_agg", 9) == 1 { return 1 }
            }
        }
    }
    return 0
}

// PG 42804-bericht: "cannot subscript type <t> because it does not
// support subscripting" — typenaam via de interne type-naam-tabel.
fn ndb1104_nonarray_subscript_msg(n: *AstNode) -> *int8 {
    // integer is de meest voorkomende (1+2)-vorm; text fn-vormen via
    // static-type zouden executor-ctx nodig hebben — parser-kant
    // volstaat met de generieke integer/text-berichten.
    if n != null_ptr() {
        if n.node_type == AST_EXPR_STRING { return "cannot subscript type text because it does not support subscripting" }
        if n.node_type == AST_EXPR_INTERVAL { return "cannot subscript type interval because it does not support subscripting" }
    }
    return "cannot subscript type integer because it does not support subscripting"
}

fn noo1104_parse_subscript_chain(p: *SqlParser, operand: *AstNode) -> *AstNode {
    let cur1104: *AstNode = operand
    // intern: ketenverzameling — per positie index-of-slice-spec;
    // bij >1 positie bouwen we EEN -3-chain-node rond de basis-operand
    // (met de specs in een AST_EXPR_ARRAY-linkslijst via ndb_get_next),
    // zodat de executor de hele keten in één ndb1108_chain-aanroep
    // evalueert (PG-coördinaatsemantiek over alle dimensies).
    let npos1108: int64 = 0
    let firstpos1108: *AstNode = null_ptr()
    let lastpos1108: *AstNode = null_ptr()
    let scan1104: int64 = 1
    while scan1104 == 1 {
        if p.error != 0 { scan1104 = 0 }
        if scan1104 == 1 {
            if sql_parser_check_tt(p, TK_LBRACKET) != 1 { scan1104 = 0 }
        }
        if scan1104 == 1 {
            // intern: bij 2+ posities eerst spec-node bouwen vóór advance
            sql_parser_advance(p)  // consume [
            let t_lo: *SqlToken = sql_parser_peek(p)
            if t_lo.token_type == TK_ARRAY_SLICE1104 {
                sql_parser_advance(p)  // consume :
                let t_hi: *SqlToken = sql_parser_peek(p)
                if t_hi.token_type == TK_RBRACKET {
                    sql_parser_advance(p)  // ]
                    cur1104 = noo1104_wrap(cur1104, -2, noo1104_bounds_lit(OPEN1104_LO, OPEN1104_HI))
                    // intern: open [:]-spec
                    let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                    sp1108.int_val = 4
                    npos1108 = npos1108 + 1
                    if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                    lastpos1108 = sp1108
                } else {
                    let hi_n: *AstNode = sql_parse_additive(p)
                    if p.error != 0 { return cur1104 }
                    if sql_parser_match_tt(p, TK_RBRACKET) == 0 {
                        sql_parser_set_error(p, "intern: expected ] after slice bound")
                        return cur1104
                    }
                    if hi_n != null_ptr() && hi_n.node_type == AST_EXPR_INT {
                        cur1104 = noo1104_wrap(cur1104, -2, noo1104_bounds_lit(OPEN1104_LO, hi_n.int_val))
                        // intern: open [:u]-spec
                        let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                        sp1108.int_val = 3
                        sp1108.right = hi_n
                        npos1108 = npos1108 + 1
                        if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                        lastpos1108 = sp1108
                    } else {
                        cur1104 = noo1104_wrap(cur1104, -4, noo1104_bounds_expr(null_ptr(), hi_n))
                        // intern: open [:expr]-spec
                        let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                        sp1108.int_val = 3
                        sp1108.right = hi_n
                        npos1108 = npos1108 + 1
                        if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                        lastpos1108 = sp1108
                    }
                }
            } else {
                if t_lo.token_type == TK_RBRACKET {
                    sql_parser_set_error(p, "zero-length array subscript")
                    return cur1104
                }
                let lo_n: *AstNode = sql_parse_additive(p)
                if p.error != 0 { return cur1104 }
                let t_mid: *SqlToken = sql_parser_peek(p)
                if t_mid.token_type == TK_ARRAY_SLICE1104 {
                    sql_parser_advance(p)  // consume :
                    let t_hi2: *SqlToken = sql_parser_peek(p)
                    if t_hi2.token_type == TK_RBRACKET {
                        sql_parser_advance(p)  // ]
                        if lo_n != null_ptr() && lo_n.node_type == AST_EXPR_INT {
                            cur1104 = noo1104_wrap(cur1104, -2, noo1104_bounds_lit(lo_n.int_val, OPEN1104_HI))
                            // intern: [l:]-spec (int)
                            let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                            sp1108.int_val = 2
                            sp1108.left = lo_n
                            npos1108 = npos1108 + 1
                            if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                            lastpos1108 = sp1108
                        } else {
                            cur1104 = noo1104_wrap(cur1104, -4, noo1104_bounds_expr(lo_n, null_ptr()))
                            // intern: [expr:]-spec
                            let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                            sp1108.int_val = 2
                            sp1108.left = lo_n
                            npos1108 = npos1108 + 1
                            if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                            lastpos1108 = sp1108
                        }
                    } else {
                        let hi_n2: *AstNode = sql_parse_additive(p)
                        if p.error != 0 { return cur1104 }
                        if sql_parser_match_tt(p, TK_RBRACKET) == 0 {
                            sql_parser_set_error(p, "intern: expected ] after slice bound")
                            return cur1104
                        }
                        cur1104 = noo1104_wrap(cur1104, -4, noo1104_bounds_expr(lo_n, hi_n2))
                        // intern: [l:u]-spec (expr)
                        let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                        sp1108.int_val = 1
                        sp1108.left = lo_n
                        sp1108.right = hi_n2
                        npos1108 = npos1108 + 1
                        if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                        lastpos1108 = sp1108
                    }
                } else {
                    if sql_parser_match_tt(p, TK_RBRACKET) == 0 {
                        sql_parser_set_error(p, "intern: expected ] after subscript")
                        return cur1104
                    }
                    if lo_n != null_ptr() && lo_n.node_type == AST_EXPR_INT {
                        let fni: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                        fni.name = _NDB697_ArraySub_NAME
                        fni.name_len = 9
                        fni.left = cur1104
                        fni.int_val = 2
                        fni.limit_val = lo_n.int_val
                        fni.has_limit = 1
                        cur1104 = fni
                        // intern: int-index-spec
                        let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                        sp1108.int_val = 0
                        sp1108.left = lo_n
                        npos1108 = npos1108 + 1
                        if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                        lastpos1108 = sp1108
                    } else {
                        cur1104 = noo1104_wrap(cur1104, -1, lo_n)
                        // intern: expr-index-spec
                        let sp1108: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                        sp1108.int_val = 0
                        sp1108.left = lo_n
                        npos1108 = npos1108 + 1
                        if firstpos1108 == null_ptr() as *AstNode { firstpos1108 = sp1108 } else { lastpos1108.next = sp1108 }
                        lastpos1108 = sp1108
                    }
                }
            }
        }
    }
    // intern: keten → EEN -3-chain-node rond de basis-operand (ook bij
    // npos==1: single index/slice op multi-dim arrays heeft dezelfde
    // coördinaat-semantiek nodig — oude -2-slice deed een platte dim-1
    // scan op '{{..}}'-tekst en single [2] gaf elem-2 i.p.v. NULL).
    if npos1108 >= 1 {
        let base1108: *AstNode = operand
        let chain1108: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
        chain1108.name = _NDB697_ArraySub_NAME
        chain1108.name_len = 9
        chain1108.left = base1108
        chain1108.int_val = 2
        chain1108.limit_val = -3
        chain1108.has_limit = 1
        chain1108.right = firstpos1108
        // extra parameters: kolomvolgorde = ndb_get_next-lijst
        return chain1108
    }
    return cur1104
}

fn sql_parse_primary_postfix(p: *SqlParser, node0: *AstNode) -> *AstNode {
    let cur: *AstNode = node0
    // intern: subscript-chain VÓÓR de ::-cast-lus — PG-precedent:
    // (ARRAY[10,20,30])[2]::text = cast op het subscript-resultaat
    // (orakel '20', 24sep). Gate: bare-vormen weigert PG op parse-tijd
    // (orakel 24sep: ARRAY[10,20,30][2] en upper('ab')[1] = 42601) —
    // chain dus NIET op ARRAY-constructor, FUNCTION-call of literal;
    // die laat de [ onconsumeerd zodat de outer-parser 42601 geeft.
    // Subquery-wraps ((SELECT ..)[2]) hebben wél de ladder-chain nodig
    // (de LPAREN-subquery-tak returnt direct); parens/kolommen lopen
    // via hun eigen call-sites.
    let chainok1104: int64 = 1
    if cur != null_ptr() {
        if cur.node_type == AST_EXPR_ARRAY { chainok1104 = 0 }
        if cur.node_type == AST_EXPR_FUNCTION { chainok1104 = 0 }
        if cur.node_type == AST_EXPR_INT { chainok1104 = 0 }
        if cur.node_type == AST_EXPR_STRING { chainok1104 = 0 }
    }
    if chainok1104 == 1 {
        cur = noo1104_parse_subscript_chain(p, cur)
    }
    if p.error != 0 { return cur }
    let scanning: int64 = 1
    while scanning == 1 {
        if cur == null { scanning = 0 }
        if scanning == 1 {
            if sql_parser_check_tt(p, TK_COLONCOLON) != 1 { scanning = 0 }
        }
        if scanning == 1 {
            sql_parser_advance(p)  // consume ::
            // intern-K2: kwalificatie-vlag — qualified typenamen zijn
            // single-identifier-only (guard hieronder leest hem).
            let saw_qual767: int64 = 0
            let tt: *SqlToken = sql_parser_peek(p)
            // intern-K2: pg_catalog-gekwalificeerde typenamen in de
            // ::-keten (::pg_catalog.int4 etc., Standaard-SQL-inspectie-
            // output: information_schema/pg_catalog-dumps). Zelfde
            // peek-patroon als intern (schema.fn): alleen pg_catalog
            // is transparant (PG zoekt hem impliciet); ander schema
            // = PG 3F000. Consumptie vóór de alias-lookup zodat alle
            // bestaande typmod/multi-word-paden er natuurlijk achteraan
            // lopen (pg_catalog.varchar(2), pg_catalog.numeric(10,2)).
            if tt.token_type == TK_IDENTIFIER {
                if tt.text_len == 10 {
                    if sql_iequals_str(tt.text, "pg_catalog", 10) == 1 {
                        let k2a: *SqlToken = sql_parser_peek_n(p, 1)
                        if k2a.token_type == TK_DOT {
                            let k2b: *SqlToken = sql_parser_peek_n(p, 2)
                            if k2b.token_type == TK_IDENTIFIER
                                || k2b.token_type == TK_KEYWORD {
                                sql_parser_advance(p)  // pg_catalog
                                sql_parser_advance(p)  // .
                                saw_qual767 = 1
                                tt = k2b
                            }
                        }
                    }
                }
            }
            let target_type: int64 = 0
            if tt.token_type == TK_KEYWORD {
                if tt.keyword_id == KW_INTEGER { target_type = SQL_TYPE_INTEGER }
                if tt.keyword_id == KW_TEXT { target_type = SQL_TYPE_TEXT }
                if tt.keyword_id == KW_REAL { target_type = SQL_TYPE_FLOAT4 }  // intern: ::real = float4
                // intern: keyword-type-namen (boolean/blob) vallen hier
                // voorheen STIL door -> 42601 "expected type name after ::",
                // terwijl de identifier-vorm (bool) wél via de alias-lookup
                // werkte. Keyword-tokens dragen tekst+text_len (lexer
                // zet beide velden vóór de TK_KEYWORD/TK_IDENTIFIER-split),
                // dus laat ze meedraaien in de GEDEELDE alias-lookup —
                // dezelfde tabel die CAST(expr AS type) en CREATE TABLE
                // al gebruiken. int2/int4/bigint/varchar/... zijn géén
                // keywords en kwamen hier al binnen; boolean (KW_BOOLEAN)
                // en blob (KW_BLOB) zijn de twee die vandaag daadwerkelijk
                // als keyword lexen.
                let kw_alias: int64 = sql_type_alias_lookup(tt.text, tt.text_len)
                if kw_alias != 0 { target_type = kw_alias }
            }
            if tt.token_type == TK_IDENTIFIER {
                // intern-aliasen (INT4/BIGINT/VARCHAR/FLOAT8/...) via de
                // gedeelde alias-lookup, zelfde pad als CAST(expr AS type).
                let alias_t: int64 = sql_type_alias_lookup(tt.text, tt.text_len)
                if alias_t != 0 { target_type = alias_t }
                // intern: user-defined enum-type ::mood-cast. Registry-
                // lookup (C); type-code = 200+enum_id.
                if target_type == 0 {
                    extern fn ndb842_find(name: *int8, name_len: int64) -> int64
                    let ce842: int64 = ndb842_find(tt.text, tt.text_len)
                    if ce842 >= 0 { target_type = 200 + ce842 }
                }
            }
            // intern: char-familie-detectie vóór de typmod-parse:
            // bare char/character = char(1); character varying =
            // varchar (onbeperkt zonder typmod).
            let is_char858: int64 = 0
            if tt.text_len == 4 {
                if sql_iequals_str(tt.text, "char", 4) == 1 { is_char858 = 1 }
            }
            if tt.text_len == 9 {
                if sql_iequals_str(tt.text, "character", 9) == 1 { is_char858 = 1 }
            }
            // intern: bpchar = char(n)-familie (zelfde len==6-gate als
            // de alias-lookup hierboven). Orakel P1-P8 :54330: bare
            // bpchar = ONBEPERKTE bpchar ('abc'::bpchar -> 'abc', len 3;
            // concat/upper/::text strippen) — dus géén char(1)-default
            // maar eigen kind 4; bpchar(n) = kind 2 (pad/truncate).
            let is_bpchar827: int64 = 0
            if tt.text_len == 6 {
                if sql_iequals_str(tt.text, "bpchar", 6) == 1 {
                    is_char858 = 1
                    is_bpchar827 = 1
                }
            }
            let saw_vary858: int64 = 0
            if target_type == 0 {
                sql_parser_set_error(p, "expected type name after ::")
                scanning = 0
            } else {
                sql_parser_advance(p)  // consume type-token
                // intern-K2b: qualified namen: typmod alleen op het
                // typmod-capabele PG-set (orakel PG18-matrix: varchar/bpchar/
                // numeric/timestamp/timestamptz/time/interval met (n) = OK;
                // text/int4/int8/bool/char met (n) = 42601 typmod-weigering;
                // decimal/real catalogus-quirks → NDB staat ze toe, beide
                // fouten luid). Multi-word na qualifier altijd 42601.
                if saw_qual767 == 1 {
                    let g767: *SqlToken = sql_parser_peek(p)
                    if g767.token_type == TK_LPAREN {
                        let tmok767: int64 = 0
                        if tt.text_len == 7 {
                            if sql_iequals_str(tt.text, "varchar", 7) == 1 { tmok767 = 1 }
                            if sql_iequals_str(tt.text, "numeric", 7) == 1 { tmok767 = 1 }
                            if sql_iequals_str(tt.text, "decimal", 7) == 1 { tmok767 = 1 }
                        }
                        if tt.text_len == 6 {
                            if sql_iequals_str(tt.text, "bpchar", 6) == 1 { tmok767 = 1 }
                        }
                        if tt.text_len == 9 {
                            if sql_iequals_str(tt.text, "timestamp", 9) == 1 { tmok767 = 1 }
                        }
                        if tt.text_len == 11 {
                            if sql_iequals_str(tt.text, "timestamptz", 11) == 1 { tmok767 = 1 }
                        }
                        if tt.text_len == 4 {
                            if sql_iequals_str(tt.text, "time", 4) == 1 { tmok767 = 1 }
                        }
                        if tt.text_len == 8 {
                            if sql_iequals_str(tt.text, "interval", 8) == 1 { tmok767 = 1 }
                        }
                        if tmok767 == 0 {
                            sql_parser_set_error(p, "type modifier is not allowed for qualified type")
                            scanning = 0
                            return cur
                        }
                    }
                    if g767.token_type == TK_IDENTIFIER || g767.token_type == TK_KEYWORD {
                        if g767.text_len == 9 {
                            if sql_iequals_str(g767.text, "precision", 9) == 1 {
                                sql_parser_set_error(p, "syntax error at or near \"precision\"")
                                scanning = 0
                                return cur
                            }
                        }
                        if g767.text_len == 7 {
                            if sql_iequals_str(g767.text, "varying", 7) == 1 {
                                sql_parser_set_error(p, "syntax error at or near \"varying\"")
                                scanning = 0
                                return cur
                            }
                            if sql_iequals_str(g767.text, "without", 7) == 1 {
                                sql_parser_set_error(p, "syntax error at or near \"without\"")
                                scanning = 0
                                return cur
                            }
                        }
                        if g767.text_len == 4 {
                            if sql_iequals_str(g767.text, "with", 4) == 1 {
                                sql_parser_set_error(p, "syntax error at or near \"with\"")
                                scanning = 0
                                return cur
                            }
                        }
                    }
                }
                // intern: multi-word type-namen in de cast-keten
                // (r319-bewijs: ::timestamp with time zone -> 42601 terwijl
                // alias ::timestamptz exact was; ::double precision::text ->
                // 42601 terwijl kale ::double precision exact was). De
                // CREATE TABLE-kolom-loop consumeert deze vormen al
                // (intern/intern) — de ::-lus deed dat niet, waardoor
                // "precision"/"WITH" als trailing junk de parse doodde.
                // Peek-only lookahead; consume alleen bij volledige
                // woord-match (zelfde patronen als de kolom-loop).
                if target_type == SQL_TYPE_REAL {
                    let nx669: *SqlToken = sql_parser_peek(p)
                    if nx669.token_type == TK_IDENTIFIER || nx669.token_type == TK_KEYWORD {
                        if nx669.text_len == 9 {
                            if sql_iequals_str(nx669.text, "precision", 9) == 1 {
                                sql_parser_advance(p)
                            }
                        }
                    }
                }
                // intern: character varying — alias-lookup matcht
                // "character" al naar TEXT; consume "varying" (r319-klasse:
                // multi-word type-naam in cast-keten).
                if target_type == SQL_TYPE_TEXT {
                    let nxv669: *SqlToken = sql_parser_peek(p)
                    if nxv669.token_type == TK_IDENTIFIER || nxv669.token_type == TK_KEYWORD {
                        if nxv669.text_len == 7 {
                            if sql_iequals_str(nxv669.text, "varying", 7) == 1 {
                                sql_parser_advance(p)
                                saw_vary858 = 1
                            }
                        }
                    }
                }
                // intern: [WITHOUT] TIME ZONE op timestamp/time/timestamptz-
                // doelen. "WITH TIME ZONE" promoot timestamp -> timestamptz
                // (orakel 1184); "WITHOUT" stript timestamptz -> timestamp.
                if target_type == SQL_TYPE_TIMESTAMP || target_type == SQL_TYPE_TIME
                    || target_type == SQL_TYPE_TIMESTAMPTZ {
                    let nxw669: *SqlToken = sql_parser_peek(p)
                    if nxw669.token_type == TK_IDENTIFIER || nxw669.token_type == TK_KEYWORD {
                        if nxw669.text_len == 4 {
                            if sql_iequals_str(nxw669.text, "with", 4) == 1 {
                                // alleen consumen als TIME ZONE volgt
                                // ("with" kan ook een kolomnaam zijn in
                                // andere contexten — hier in de cast-keten
                                // is WITH altijd het tz-woord, PG-grammatica)
                                let a669: *SqlToken = sql_parser_peek_n(p, 1)
                                let b669: *SqlToken = sql_parser_peek_n(p, 2)
                                if a669.text_len == 4 && b669.text_len == 4 {
                                    if sql_iequals_str(a669.text, "time", 4) == 1
                                        && sql_iequals_str(b669.text, "zone", 4) == 1 {
                                        sql_parser_advance(p)  // WITH
                                        sql_parser_advance(p)  // TIME
                                        sql_parser_advance(p)  // ZONE
                                        if target_type == SQL_TYPE_TIMESTAMP {
                                            target_type = SQL_TYPE_TIMESTAMPTZ
                                        }
                                    }
                                }
                            }
                        }
                        if nxw669.text_len == 7 {
                            if sql_iequals_str(nxw669.text, "without", 7) == 1 {
                                let a669b: *SqlToken = sql_parser_peek_n(p, 1)
                                let b669b: *SqlToken = sql_parser_peek_n(p, 2)
                                if a669b.text_len == 4 && b669b.text_len == 4 {
                                    if sql_iequals_str(a669b.text, "time", 4) == 1
                                        && sql_iequals_str(b669b.text, "zone", 4) == 1 {
                                        sql_parser_advance(p)  // WITHOUT
                                        sql_parser_advance(p)  // TIME
                                        sql_parser_advance(p)  // ZONE
                                        if target_type == SQL_TYPE_TIMESTAMPTZ {
                                            target_type = SQL_TYPE_TIMESTAMP
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                // intern (subpunt): typmod na het type-naam-token skipp-
                // en — PG accepteert x::numeric(10,2) (typmod genegeerd op
                // de cast-route: waarde-identiek, geen schaalverandering
                // zonder expliciete round). Voorheen stierf de parser op
                // de '(' -> 42601 "syntax error". Type-agnostisch (token is
                // al geresolved). intern-discipline: match_tt-helpers,
                // géén peek-call inline in de if-conditie.
                // intern: typmod parsen en bewaren - intern skipte
                // hem bewust ("typmod genegeerd"); dit ticket dwingt
                // hem af. Veld-hergebruik op de CAST-node (geen nieuw
                // AstNode-veld, intern/832-discipline): offset_val =
                // soort (1=varchar(n), 2=char(n), 3=numeric(p,s)),
                // int_val = n/p, string_val_len = s. Negatieve scale
                // (numeric(5,-2)) = TK_OP_MINUS + TK_INTEGER.
                let tm858_kind: int64 = 0
                let tm858_p: int64 = 0
                let tm858_s: int64 = 0
                if is_char858 == 1 && saw_vary858 == 0 {
                    tm858_kind = 2
                    tm858_p = 1
                }
                // intern: bare bpchar = onbeperkte bpchar (kind 4): géén
                // pad/truncate, wél strip-semantiek (compare/concat/::
                // text/length). bpchar(n) blijft kind 2 via de typmod-
                // parse hieronder.
                if is_bpchar827 == 1 && saw_vary858 == 0 {
                    tm858_kind = 4
                    tm858_p = 0
                }
                if sql_parser_match_tt(p, TK_LPAREN) == 1 {
                    let tp858: *SqlToken = sql_parser_peek(p)
                    if tp858.token_type == TK_INTEGER {
                        tm858_p = tp858.int_val
                        sql_parser_advance(p)
                        if sql_parser_match_tt(p, TK_COMMA) == 1 {
                            let sn858: int64 = 0
                            if sql_parser_check_tt(p, TK_OP_MINUS) == 1 {
                                sql_parser_advance(p)
                                sn858 = 1
                            }
                            let ts858: *SqlToken = sql_parser_peek(p)
                            if ts858.token_type == TK_INTEGER {
                                tm858_s = ts858.int_val
                                if sn858 == 1 { tm858_s = 0 - tm858_s }
                                sql_parser_advance(p)
                            }
                        }
                        sql_parser_match_tt(p, TK_RPAREN)
                        if target_type == SQL_TYPE_NUMERIC {
                            tm858_kind = 3
                        } else {
                            if target_type == SQL_TYPE_TEXT {
                                if is_char858 == 1 && saw_vary858 == 0 {
                                    tm858_kind = 2
                                } else {
                                    tm858_kind = 1
                                }
                            }
                        }
                        // intern: ::bit(n)-typemod (kind 5) —
                        // int_val = n; executor gebruikt hem voor
                        // lengte-bewuste cast (bit(n) is GEEN
                        // presentatie-passthrough).
                        if target_type == SQL_TYPE_BIT646 {
                            tm858_kind = 5
                        }
                    } else {
                        sql_parser_match_tt(p, TK_RPAREN)
                    }
                }
                // intern: ::type[]-array-suffix — zonder deze consume
                // blijft '[' als trailing token staan en faalt de hele
                // expressie 42601 (ARRAY['a']::text[] en jsonb -
                // ARRAY['a']::text[] = M12 uit intern-cert). Zelfde
                // consume-vorm als intern (CREATE TABLE-type) en intern
                // (quantified-argument). Alleen binnen de ::-tak, zodat
                // een echte subscript (expr)[2] luid blijft falen i.p.v.
                // stil te worden doorgeslikt.
                let saw_arr640: int64 = 0
                if sql_parser_check_tt(p, TK_LBRACKET) == 1 { saw_arr640 = 1 }
                if saw_arr640 == 1 {
                    while sql_parser_check_tt(p, TK_LBRACKET) == 1 {
                        sql_parser_advance(p)              // [
                        sql_parser_match_tt(p, TK_INTEGER) // optionele grootte
                        sql_parser_match_tt(p, TK_RBRACKET) // ]
                    }
                    // intern (merge-fusie): '[]' herbemapt het target-type
                    // naar het array-presentatie-type — de CAST wordt op
                    // array_out-tekst een passthrough (branch-gedrag), hier
                    // vóór main's enkele cast-creatie gezet zodat er géén
                    // tweede CAST-node ontstaat (dubbele wrap = 22P02/22003).
                    if target_type == SQL_TYPE_TEXT { target_type = SQL_TYPE_ARRAY_TEXT593 }
                    if target_type == SQL_TYPE_INTEGER || target_type == SQL_TYPE_INT2
                        || target_type == SQL_TYPE_INT8 { target_type = SQL_TYPE_ARRAY_INT593 }
                    if target_type == SQL_TYPE_REAL { target_type = SQL_TYPE_ARRAY_FLOAT8593 }
                    if target_type == SQL_TYPE_FLOAT4 { target_type = SQL_TYPE_ARRAY_REAL593 }
                    if target_type == SQL_TYPE_NUMERIC { target_type = SQL_TYPE_ARRAY_NUMERIC608 }
                }
                // Cast-op-array = identiteit voor de engine: elementen
                // dragen hun eigen type en de render is al {a,b}-vorm
                // (bare ARRAY['a','b'] werkte; internc-unwrap verwacht
                // óók het kale ARRAY-node-type).
                let skip_cast640: int64 = 0
                if saw_arr640 == 1 {
                    if cur != null_ptr() {
                        if cur.node_type == AST_EXPR_ARRAY { skip_cast640 = 1 }
                    }
                }
                if skip_cast640 == 0 {
                    let cnode: *AstNode = sql_ast_alloc(AST_EXPR_CAST)
                    cnode.offset_val = tm858_kind
                    cnode.int_val = tm858_p
                    cnode.string_val_len = tm858_s
                    cnode.left = cur
                    cnode.op = target_type
                    cur = cnode
                }
            }
        }
    }
    // intern: COLLATE-postfix ná de ::-keten (a::text COLLATE "C" —
    // PG: COLLATE bindt op c_expr-niveau, AT TIME ZONE op a_expr-niveau).
    let cur841: *AstNode = sql_parse_collate841(p, cur)
    // intern: AT TIME ZONE-postfix ná de ::-keten (ts::date-achtige
    // vormen eerst resolven, dan at-zone — sweep-vorm 8/9).
    return sql849_parse_at_zone(p, cur841)
}

// intern: gap-agg keyword-test (parser-kant; executor heeft
// ndb551_is_gap_agg met dezelfde nummers 115-124).
fn ndb551_parser_is_gap_kw(kw: int64) -> int64 {
    if kw == KW_STDDEV { return 1 }
    if kw == KW_VARIANCE { return 1 }
    if kw == KW_STDDEV_POP { return 1 }
    if kw == KW_VAR_POP { return 1 }
    if kw == KW_STDDEV_SAMP { return 1 }
    if kw == KW_VAR_SAMP { return 1 }
    if kw == KW_BOOL_AND { return 1 }
    if kw == KW_BOOL_OR { return 1 }
    if kw == KW_EVERY { return 1 }
    if kw == KW_STRING_AGG { return 1 }
    // intern: array_agg + WITHIN GROUP ordered-set aggregates. array_agg
    // OVER () bestaat in PG maar valt buiten deze acceptatie-matrix (luid
    // afwijzen i.p.v. stil verkeerd); percentile/mode zijn nooit window-fn.
    if kw == KW_ARRAY_AGG { return 1 }
    if kw == KW_PERCENTILE_CONT { return 1 }
    if kw == KW_PERCENTILE_DISC { return 1 }
    if kw == KW_MODE { return 1 }
    // intern: correlatie/regressie-familie
    if kw == KW_CORR { return 1 }
    if kw == KW_COVAR_SAMP { return 1 }
    if kw == KW_COVAR_POP { return 1 }
    if kw == KW_REGR_SLOPE { return 1 }
    if kw == KW_REGR_INTERCEPT { return 1 }
    if kw == KW_REGR_COUNT { return 1 }
    if kw == KW_REGR_R2 { return 1 }
    // intern: regr_-restfamilie
    if kw == KW_REGR_AVGX { return 1 }
    if kw == KW_REGR_AVGY { return 1 }
    if kw == KW_REGR_SXX { return 1 }
    if kw == KW_REGR_SYY { return 1 }
    if kw == KW_REGR_SXY { return 1 }
    return 0
}

// intern D2: éérste byte van een token (codegen-veilig: param-load
// compileert naar byte-GEP zoals sql_iequals_str's s[i]; een directe
// field-load tok.text[0] in de caller compileert naar
// __builtin_string_char_code die een malloc'd 1-char-string teruggeeft
// i.p.v. de byte-waarde — pointer != 85 was altijd vals).
fn ndb648_first_byte(s: *int8) -> int64 {
    if s == null_ptr() as *int8 { return 0 }
    return s[0]
}

// intern D2: U&'...'-prefix-test (U, TK_OP_BITAND, TK_STRING) op de
// huidige parse-positie.
fn ndb648_is_uescape(p: *SqlParser) -> int64 {
    let amp: *SqlToken = sql_parser_peek_n(p, 1)
    if amp.token_type != TK_OP_BITAND { return 0 }
    let lit: *SqlToken = sql_parser_peek_n(p, 2)
    if lit.token_type != TK_STRING { return 0 }
    return 1
}

// intern D2: volledige U&'...'-literal-parse. NULL = geen U&-vorm (caller
// gaat door met de gewone grammar). Niet-NULL = geconsumeerd + node klaar
// (of p.error gezet + error-node). Vlakke structuur, early returns.
fn ndb648_try_uescape(p: *SqlParser) -> *AstNode {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER { return null_ptr() }
    if tok.text_len != 1 { return null_ptr() }
    if tok.text == null_ptr() as *int8 { return null_ptr() }
    let b: int64 = ndb648_first_byte(tok.text)
    if b != 85 && b != 117 { return null_ptr() }
    if ndb648_is_uescape(p) != 1 { return null_ptr() }
    sql_parser_advance(p)  // consume U
    sql_parser_advance(p)  // consume &
    let lit: *SqlToken = sql_parser_peek(p)
    ndb648_unescape_unicode(lit.text, lit.text_len, 92)
    if g_noo648_ue_ok == 0 {
        sql_parser_set_error(p, "invalid Unicode escape literal")
        let enode: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
        enode.string_val = null_ptr()
        enode.string_val_len = 0
        return enode
    }
    sql_parser_advance(p)  // consume 'literal'
    // UESCAPE-clausule na de literal: alleen de default-escape '\' is
    // ondersteund; expliciete UESCAPE = luid afwijzen (42601 in de
    // wire-laag), nooit stil accepteren.
    let kw: *SqlToken = sql_parser_peek(p)
    if kw.token_type == TK_IDENTIFIER {
        if kw.text_len == 7 {
            if kw.text != null_ptr() as *int8 {
                if sql_iequals_str(kw.text, "uescape", 7) == 1 {
                    sql_parser_set_error(p, "UESCAPE clause not supported")
                    let enode2: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
                    enode2.string_val = null_ptr()
                    enode2.string_val_len = 0
                    return enode2
                }
            }
        }
    }
    // Direct node-bouw (NIET via ndb_alloc_string_node: de unicode-scanner
    // heeft '' al gecollapst — een tweede ronde zou U&'''' foutief tot
    // 1 quote reduceren).
    let unode: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
    unode.string_val = g_noo648_out_ptr as *int8
    unode.string_val_len = g_noo648_out_len
    return unode
}

fn sql_parse_primary(p: *SqlParser): *AstNode {
    p.depth = p.depth + 1
    if p.depth > _SQL_PARSE_MAX_DEPTH {
        p.depth = p.depth - 1
        p.error = 1
        // intern: was "max parse depth exceeded" + return null — de null
        // propagaatte door naar copy-paden zonder null-check (o.a.
        // sql_parse_select first_col) -> ndb_ast_copy(dst, null) = SEGV =
        // endpoint-kill. Zelfde conventie als "unexpected token": NON-NULL
        // error-node; p.error is sticky zodat ndb_sql_parse hem verwerpt.
        p.error_msg = _SQL_STACK_DEPTH_MSG
        _ndb_last_parse_error_msg = _SQL_STACK_DEPTH_MSG
        return sql_ast_alloc(AST_EXPR_NULL)
    }
    let inner_result: *AstNode = sql_parse_primary_inner(p)
    p.depth = p.depth - 1
    // intern: :: cast-shorthand als hoogste-precedence-postfix op primary
    return sql_parse_primary_postfix(p, inner_result)
}

// intern: row-lijst-body — expr (, expr)* ) — elementen als next-keten
// op .left, int_val = count. Arity-check tegen de andere kant gebeurt in
// sql_parse_comparison (daar is de compare-operator bekend).
fn sql804_parse_row_body(p: *SqlParser): *AstNode {
    let node: *AstNode = sql_ast_alloc(AST_EXPR_ROW)
    let first: *AstNode = sql_parse_expr(p)
    if p.error != 0 { return first }
    node.left = first
    let tail: *AstNode = first
    let cnt: int64 = 1
    while sql_parser_match_tt(p, TK_COMMA) == 1 {
        let el: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return node }
        tail.next = el
        tail = el
        cnt = cnt + 1
    }
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        sql_parser_set_error(p, "intern: expected ) after row expression")
        return node
    }
    node.int_val = cnt
    return node
}

// intern: (l1,l2) op (r1,r2) -> desugar naar elementgewijze vergelijking:
//   = / <>  : AND/OR over per-element EQ/NE
//   < etc.  : (l1<r1) OR (l1=r1 AND (l2<r2 OR (l2=r2 AND ...)))  (PG
//             record_cmp: lexicografisch; NULL's volgen de element-
//             vergelijkings-semantiek — de 3VL AND/OR-machine (intern)
//             levert precies PG-record-semantiek, orakel-bewezen 6sep).
fn sql804_cmp_nodes(op: int64, a: *AstNode, b: *AstNode): *AstNode {
    let n: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
    n.op = op
    n.left = a
    n.right = b
    return n
}

fn sql804_and(a: *AstNode, b: *AstNode): *AstNode {
    let n: *AstNode = sql_ast_alloc(AST_EXPR_AND)
    n.left = a
    n.right = b
    return n
}

fn sql804_or(a: *AstNode, b: *AstNode): *AstNode {
    let n: *AstNode = sql_ast_alloc(AST_EXPR_OR)
    n.left = a
    n.right = b
    return n
}

fn sql804_row_desugar(p: *SqlParser, op: int64, lrow: *AstNode, rrow: *AstNode): *AstNode {
    let ln: int64 = lrow.int_val
    let rn: int64 = rrow.int_val
    if ln != rn {
        sql_parser_set_error(p, "unequal number of entries in row expressions")
        return sql_ast_alloc(AST_EXPR_NULL)
    }
    let li: *AstNode = lrow.left
    let ri: *AstNode = rrow.left
    if op == TK_OP_EQ {
        let acc: *AstNode = sql804_cmp_nodes(TK_OP_EQ, li, ri)
        li = li.next
        ri = ri.next
        while li != null_ptr() as *AstNode {
            acc = sql804_and(acc, sql804_cmp_nodes(TK_OP_EQ, li, ri))
            li = li.next
            ri = ri.next
        }
        return acc
    }
    if op == TK_OP_NE {
        let acc2: *AstNode = sql804_cmp_nodes(TK_OP_NE, li, ri)
        li = li.next
        ri = ri.next
        while li != null_ptr() as *AstNode {
            acc2 = sql804_or(acc2, sql804_cmp_nodes(TK_OP_NE, li, ri))
            li = li.next
            ri = ri.next
        }
        return acc2
    }
    // geordend: (l<r) OR (l=r AND rest)  — van rechts naar links opbouwen.
    // intern r2: <= en >= zijn strikt op non-laatste posities en non-
    // strikt alléén op de laatste: (1,3)<=(1,2) is NIET (1<=1 AND 3<=2)
    // maar ((1<2) OR (1=2 AND (3<2 OR 3=2))) = false (orakel). Model:
    //   ordered(op) := l1<r1 OR (l1=r1 AND ordered-rest), laatste positie
    //   gebruikt op zelf.Voor <= is dat exact (l<r) OR (l=r) op de laatste
    // component — non-laatste posities vergelijken strikt (<).
    let strict: int64 = op
    if op == TK_OP_LE { strict = TK_OP_LT }
    if op == TK_OP_GE { strict = TK_OP_GT }
    let eq_op: int64 = TK_OP_EQ
    // zoek laatste element-paar
    let last_l: *AstNode = li
    let last_r: *AstNode = ri
    while last_l.next != null_ptr() as *AstNode {
        last_l = last_l.next
        last_r = last_r.next
    }
    let acc3: *AstNode = sql804_cmp_nodes(op, last_l, last_r)
    // loop van achteren naar voren: loop over count
    let idx: int64 = ln - 2
    while idx >= 0 {
        // vind element-paar op positie idx (lijsten zijn kort)
        let cl: *AstNode = lrow.left
        let cr: *AstNode = rrow.left
        let k: int64 = 0
        while k < idx {
            cl = cl.next
            cr = cr.next
            k = k + 1
        }
        acc3 = sql804_or(
            sql804_cmp_nodes(strict, cl, cr),
            sql804_and(sql804_cmp_nodes(eq_op, cl, cr), acc3))
        idx = idx - 1
    }
    return acc3
}

// intern: B'...'-bitliteral (PG: B'101' = bit(3)). Vlakke vorm volgens
// het ndb648_try_uescape-patroon: NULL = geen B-vorm (caller gaat door
// met de gewone grammatica); niet-NULL = geconsumeerd + CAST(BIT646)-
// node klaar. Body alléén 0/1 (anders luid error). B'101' ≡ '101'::bit:
// de ::-postfix eromheen (B'101'::bit(3)) werkt dan gratis mee.
fn ndb646_try_bitliteral(p: *SqlParser) -> *AstNode {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER { return null_ptr() }
    if tok.text_len != 1 { return null_ptr() }
    if tok.text == null_ptr() as *int8 { return null_ptr() }
    // eerste byte via C-helper (zelfde reden als intern first_byte:
    // directe text[0]-indexering hier is onbetrouwbaar in codegen)
    let b646: int64 = ndb648_first_byte(tok.text)
    if b646 != 66 && b646 != 98 { return null_ptr() }
    let nlit646: *SqlToken = sql_parser_peek_n(p, 1)
    if nlit646.token_type != TK_STRING { return null_ptr() }
    // body valideren: alléén 0/1-bytes (PG 22P02-vorm; luid, niet stil)
    extern fn ndb646_bits_ok(s: *int8, len: int64) -> int64
    if nlit646.text == null_ptr() as *int8 { return null_ptr() }
    if ndb646_bits_ok(nlit646.text, nlit646.text_len) == 0 {
        sql_parser_set_error(p, "invalid bit string literal")
        return sql_ast_alloc(AST_EXPR_NULL)
    }
    sql_parser_advance(p)  // B
    sql_parser_advance(p)  // 'literal'
    let bnode646: *AstNode = ndb_alloc_string_node(nlit646.text, nlit646.text_len)
    let bcast646: *AstNode = sql_ast_alloc(AST_EXPR_CAST)
    bcast646.left = bnode646
    bcast646.op = SQL_TYPE_BIT646
    return bcast646
}

// intern: X'..'-hex-bitliteral (PG: X'a' = bit(4) 1010).
// Zelfde vorm als de B-tak hierboven: X/x + TK_STRING; hex-digits
// valideren (22P02-klasse, luid), dan elke digit naar 4 bits
// renderen (PG: 4 bits per hex-digit, oneven lengte = links 0-pad
// — orakel X'1' = 0001). Geëbyteerde hex-tabel i.v.m. codegen-
// betrouwbaarheid (ndb648_first_byte-patroon).
fn ndb1144_try_hexliteral(p: *SqlParser) -> *AstNode {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER { return null_ptr() }
    if tok.text_len != 1 { return null_ptr() }
    if tok.text == null_ptr() as *int8 { return null_ptr() }
    let x1144: int64 = ndb648_first_byte(tok.text)
    if x1144 != 88 && x1144 != 120 { return null_ptr() }
    let nlit: *SqlToken = sql_parser_peek_n(p, 1)
    if nlit.token_type != TK_STRING { return null_ptr() }
    if nlit.text == null_ptr() as *int8 { return null_ptr() }
    // hex-digits valideren; bij fout: 22P02-vorm letterlijk
    // (orakel: "g" is not a valid hexadecimal digit)
    let hi: int64 = 0
    let bad1144: int64 = 0
    let badch1144: int64 = 0
    while hi < nlit.text_len {
        let hb: int64 = ndb_byte_get(nlit.text, hi)
        let hv1144: int64 = -1
        if hb >= 48 && hb <= 57 { hv1144 = hb - 48 }
        if hb >= 97 && hb <= 102 { hv1144 = hb - 87 }
        if hb >= 65 && hb <= 70 { hv1144 = hb - 55 }
        if hv1144 < 0 { bad1144 = 1; badch1144 = hb }
        hi = hi + 1
    }
    if bad1144 == 1 {
        // PG-exact 22P02-tekst (orakel PG18.1: SELECT X'g' ->
        // '"g" is not a valid hexadecimal digit'); wire matcht op
        // "is not a valid hexadecimal digit" -> 22P02.
        sql_parser_set_error(p, "X-literal: is not a valid hexadecimal digit")
        return sql_ast_alloc(AST_EXPR_NULL)
    }
    sql_parser_advance(p)  // X
    sql_parser_advance(p)  // 'literal'
    // render: 4 bits per hex-digit; digit 0 -> "0000" etc.
    let nbits1144: int64 = nlit.text_len * 4
    let out1144: *int8 = noodle_alloc(nbits1144 + 1) as *int8
    let oi1144: int64 = 0
    let hj: int64 = 0
    while hj < nlit.text_len {
        let hb2: int64 = ndb_byte_get(nlit.text, hj)
        let hv2: int64 = 0
        if hb2 >= 48 && hb2 <= 57 { hv2 = hb2 - 48 }
        if hb2 >= 97 && hb2 <= 102 { hv2 = hb2 - 87 }
        if hb2 >= 65 && hb2 <= 70 { hv2 = hb2 - 55 }
        ndb_byte_set(out1144, oi1144 + 0, 48 + ((hv2 >> 3) & 1))
        ndb_byte_set(out1144, oi1144 + 1, 48 + ((hv2 >> 2) & 1))
        ndb_byte_set(out1144, oi1144 + 2, 48 + ((hv2 >> 1) & 1))
        ndb_byte_set(out1144, oi1144 + 3, 48 + (hv2 & 1))
        oi1144 = oi1144 + 4
        hj = hj + 1
    }
    ndb_byte_set(out1144, nbits1144, 0)
    let hnode1144: *AstNode = ndb_alloc_string_node(out1144, nbits1144)
    let hcast1144: *AstNode = sql_ast_alloc(AST_EXPR_CAST)
    hcast1144.left = hnode1144
    hcast1144.op = SQL_TYPE_BIT646
    return hcast1144
}

fn sql_parse_primary_inner(p: *SqlParser): *AstNode {
    let tok: *SqlToken = sql_parser_peek(p)

    // intern: |/ en ||/ prefix-operators (PG square root / cube root).
    // Desugar naar fn-nodes sqrt(x)/cbrt(x) — zelfde dispatch als de
    // gewone functies, incl. static-type REAL en 2201F-domeincheck.
    // name wijst naar statische module-strings (bewezen patroon, zie
    // _SQL_STACK_DEPTH_MSG).
    if tok.token_type == TK_OP_SQRT || tok.token_type == TK_OP_CBRT {
        let is_cbrt: int64 = 0
        if tok.token_type == TK_OP_CBRT { is_cbrt = 1 }
        sql_parser_advance(p)
        let inner: *AstNode = sql_parse_primary(p)
        if p.error != 0 { return inner }
        let fnode: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
        if is_cbrt == 1 {
            fnode.name = _NDB329_Cbrt_NAME
            fnode.name_len = 4
        } else {
            fnode.name = _NDB329_Sqrt_NAME
            fnode.name_len = 4
        }
        fnode.left = inner
        fnode.int_val = 1
        return fnode
    }

    // intern: unair @ (absolute waarde) — PG-operatormarkering voor abs().
    // Desugar naar een abs()-FUNCTION-node zodat de bestaande abs-evaluator
    // (int/real/numeric/kolom) en fn-typing hergebruikt worden.
    if tok.token_type == TK_OP_ABS883 {
        sql_parser_advance(p)  // consume @
        let child883: *AstNode = sql_parse_primary(p)
        if p.error != 0 { return child883 }
        let fnode883: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
        fnode883.name = "abs"
        fnode883.name_len = 3
        fnode883.left = child883
        return fnode883
    }

    // intern: prefix-!/!! (!1, !!4) — PG: 42883 "operator does not
    // exist: ! integer". Parse als BINARY met left=null (prefix-vorm-
    // marker; sql_ast_alloc zeroed left) zodat de executor dezelfde
    // statische 42883-render dekt. Zelfde desugar-positie als intern.
    if tok.token_type == TK_OP_BANG675 || tok.token_type == TK_OP_DOUBLEFACT675 {
        let op675: int64 = tok.token_type
        sql_parser_advance(p)  // consume ! of !!
        let child675: *AstNode = sql_parse_primary(p)
        if p.error != 0 { return child675 }
        let bnode675: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        bnode675.op = op675
        bnode675.left = null_ptr() as *AstNode
        bnode675.right = child675
        return bnode675
    }

    // Unary minus: -1, -3.14, -col (intern)
    if tok.token_type == TK_OP_MINUS {
        sql_parser_advance(p)  // consume -
        let child: *AstNode = sql_parse_primary(p)
        if p.error != 0 { return child }
        // Optimize: -<int_literal> => negative int literal (no binary node needed)
        if child.node_type == AST_EXPR_INT {
            child.int_val = 0 - child.int_val
            // intern: overflow-literal onder unair min: de exacte
            // tekst moet het teken meenemen (orakel: -12345678901234567890
            // -> '-12345678901234567890'), en de fit-marker blijft 1
            // (|-x| > int64max ook al wrapte int_val al).
            if child.limit_val == 1 {
                if child.string_val != null_ptr() as *int8 {
                    let ol1109: int64 = child.string_val_len
                    let nd1109: int64 = ndb_arena_alloc(ol1109 + 3)
                    ndb_byte_set(nd1109, 0, 45)
                    let cp1109: int64 = 0
                    while cp1109 < ol1109 {
                        ndb_byte_set(nd1109, cp1109 + 1,
                                     ndb_byte_get(child.string_val, cp1109))
                        cp1109 = cp1109 + 1
                    }
                    ndb_byte_set(nd1109, ol1109 + 1, 0)
                    child.string_val = nd1109 as *int8
                    child.string_val_len = ol1109 + 1
                }
            }
            return child
        }
        // intern: -<real_literal> => genegate REAL literal. Voorheen viel
        // dit door naar binary(0 - x): de evaluator berekende de bits correct
        // maar de val_kind werd BINARY, zodat INSERT-coercie (INT-kolom)
        // de f64-bits raw opslagde (-2.7 -> garbage bij teruglezen).
        if child.node_type == AST_EXPR_REAL {
            child.real_val = 0.0 - child.real_val
            // intern r4: lange real-literal (exact -2-kanaal) moet het
            // minteken in de tekst meenemen, anders rendert de exacte
            // cel de positieve waarde (orakel: -12345678901234567890.5).
            if child.string_val_len > 18 {
                if child.string_val != null_ptr() as *int8 {
                    let ol1109r: int64 = child.string_val_len
                    let nd1109r: int64 = ndb_arena_alloc(ol1109r + 3)
                    ndb_byte_set(nd1109r, 0, 45)
                    let cp1109r: int64 = 0
                    while cp1109r < ol1109r {
                        ndb_byte_set(nd1109r, cp1109r + 1,
                                     ndb_byte_get(child.string_val, cp1109r))
                        cp1109r = cp1109r + 1
                    }
                    ndb_byte_set(nd1109r, ol1109r + 1, 0)
                    child.string_val = nd1109r as *int8
                    child.string_val_len = ol1109r + 1
                }
            }
            return child
        }
        // intern D2: -<interval_literal> => genegate INTERVAL literal.
        // Voorheen viel dit door naar binary(0 - iv): de BINARY-tak had
        // geen iv-interval-operand-herkenning op de 0-kant, zodat de
        // evaluator de int-seconden van de literal als kale int aftrok
        // -> '-interval 90 minutes' rendert '-5400' (rauwe seconden-int)
        // i.p.v. de PG interval-render '-01:30:00' (orakel :54330).
        // Negatie = alle component-slots omtekenen: int_val (sec-totaal
        // incl. 30d maand-equivalent), string_val_len (kalender-maanden),
        // limit_val (intern tijd-component). Type blijft INTERVAL569 via
        // AST_EXPR_INTERVAL -> exec_expr_static_type (regel ~11707).
        if child.node_type == AST_EXPR_INTERVAL {
            child.int_val = 0 - child.int_val
            child.string_val_len = 0 - child.string_val_len
            child.limit_val = 0 - child.limit_val
            return child
        }
        // General case: 0 - child
        let node: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
        node.op = TK_OP_MINUS
        let zero: *AstNode = sql_ast_alloc(AST_EXPR_INT)
        zero.int_val = 0
        node.left = zero
        node.right = child
        return node
    }

    // Unary plus: +1 (rare but valid SQL)
    if tok.token_type == TK_OP_PLUS {
        sql_parser_advance(p)  // consume +
        return sql_parse_primary(p)
    }

    // intern: ROW(...)-constructor en kale (a,b,..)-expressielijst.
    // ROW lexed als TK_KEYWORD (KW_ROW=88). Vóór deze tak viel ROW( door
    // naar de generieke primary-error (42601) en een kale (1,2) naar de
    // gewone paren-tak die sql_parse_expr op '1' liet eindigen — het
    // komma werd nergens geconsumeerd -> 'unexpected token'. Nu: element-
    // lijst als next-keten op .left, int_val = aantal elementen. De kale
    // (a,b)-vorm alléén als er echt een komma volgt (1-look-ahead), zodat
    // (expr), (SELECT..) en (1+2)*3 onaangetast blijven.
    if tok.token_type == TK_KEYWORD && tok.keyword_id == KW_ROW {
        let nx804: *SqlToken = sql_parser_peek_n(p, 1)
        if nx804.token_type == TK_LPAREN {
            sql_parser_advance(p)  // ROW
            sql_parser_advance(p)  // (
            return sql804_parse_row_body(p)
        }
        // ROW zonder ( : onbekend gebruik — laat de oude error-tak vallen
    }
    if tok.token_type == TK_LPAREN {
        let nx804b: *SqlToken = sql_parser_peek_n(p, 1)
        // intern: (SELECT ...) is een scalar subquery, nooit een row-lijst —
        // de intern-scan ziet anders komma's in de subquery-FROM op depth 0
        // (repro: WITH a AS (SELECT 1 x), b AS (SELECT 2 y)
        //         SELECT (SELECT count(*) FROM a, b) -> unexpected token).
        // Eerste token binnen ( == KW_SELECT -> scan overslaan.
        if nx804b.token_type == TK_KEYWORD && (nx804b.keyword_id == KW_SELECT || nx804b.keyword_id == KW_WITH) {
            // val door naar de subquery-tak hieronder (intern: óók WITH)
        } else if nx804b.token_type != TK_RPAREN {
            // scan voor de bijbehorende ')' op depth 0 — komma vóór die
            // ')' betekent row-lijst. (Alleen 1 niveau; geneste parens
            // verhogen depth, geneste row-lijsten recursief herkend.)
            let p804: int64 = p.pos + 1
            let depth804: int64 = 0
            let saw_comma804: int64 = 0
            let hit_end804: int64 = 0
            while p804 < p.num_tokens {
                let t804: *SqlToken = sql_parser_peek_n(p, p804 - p.pos)
                if t804.token_type == TK_LPAREN { depth804 = depth804 + 1 }
                // intern: [..]-brackets openen óók een diepte-niveau —
                // komma's binnen ARRAY[10,20,30] zijn element-komma's,
                // géén row-komma's. Zonder deze tak verslond de row-pre-
                // scan (ARRAY[...])[2] als row "(a,b,c)" en strandde het
                // statement vóór de subscript-parse (42601 luid, geen
                // data-corruptie).
                if t804.token_type == TK_LBRACKET { depth804 = depth804 + 1 }
                if t804.token_type == TK_RBRACKET { depth804 = depth804 - 1 }
                if t804.token_type == TK_RPAREN {
                    if depth804 == 0 { hit_end804 = 1 }
                    depth804 = depth804 - 1
                }
                if t804.token_type == TK_COMMA && depth804 == 0 { saw_comma804 = 1 }
                if hit_end804 == 1 { p804 = p.num_tokens }
                p804 = p804 + 1
            }
            if saw_comma804 == 1 {
                sql_parser_advance(p)  // (
                return sql804_parse_row_body(p)
            }
        }
    }
    // intern: B'...'-bitliteral — volledige vorm uitbesteed aan
    // ndb646_try_bitliteral (Bug #46-discipline, zelfde les als intern:
    // diepe if-nesting hier corrupteert het codegen-fall-through-pad;
    // call-site bewust vlak: één let + één if).
    // intern: X'..'-hex-literal vóór de B-tak (X is géén
    // gereserveerd teken — zelfde identifier-peek-vorm).
    let x1144_node: *AstNode = ndb1144_try_hexliteral(p)
    if x1144_node != null_ptr() as *AstNode { return x1144_node }
    let b646_node: *AstNode = ndb646_try_bitliteral(p)
    if b646_node != null_ptr() as *AstNode { return b646_node }

    // Parenthesized expression or subquery
    if sql_parser_match_tt(p, TK_LPAREN) {
        // intern: Check for scalar subquery: (SELECT ...) — intern:
        // óók (WITH ... SELECT ...) scalar-vorm.
        // intern: (WITH ... SELECT ...) scalar-vorm — helper doet
        // binds+body+')'; daarna AST_EXPR_SUBQUERY-wrap zoals intern.
        if sql_parser_check_kw(p, KW_WITH) == 1 {
            let wsubF: *AstNode = noo1105_subquery_with(p)
            if wsubF == null_ptr() { return sql_ast_alloc(AST_EXPR_NULL) }
            sql_parser_match_tt(p, TK_RPAREN)
            let nodeF: *AstNode = sql_ast_alloc(AST_EXPR_SUBQUERY)
            nodeF.left = wsubF
            return nodeF
        }
        if sql_parser_check_kw(p, KW_SELECT) == 1 {
            let sub: *AstNode = sql620_parse_subquery(p)
            if p.error != 0 { return sub }
            sql_parser_match_tt(p, TK_RPAREN)
            // Wrap in AST_EXPR_SUBQUERY node — the SELECT AST goes in .left
            let node: *AstNode = sql_ast_alloc(AST_EXPR_SUBQUERY)
            node.left = sub
            return node
        }
        // intern: ((SELECT ..) UNION (SELECT ..)) — scalar-sub met
        // intern-gehaakte armen (orakel PG18.1 28sep: multirow -> 21000
        // na geslaagde parse; 1 rij -> waarde). Zelfde lookahead-hulp als
        // de IN/ARRAY-sites: opeenvolgende '(' + SELECT/VALUES binnenin.
        if noo998_is_subquery_ahead(p) == 1 {
            if sql_parser_peek(p).token_type == TK_LPAREN {
                let sub998s: *AstNode = sql620_parse_subquery(p)
                if p.error != 0 { return sub998s }
                sql_parser_match_tt(p, TK_RPAREN)
                let node998s: *AstNode = sql_ast_alloc(AST_EXPR_SUBQUERY)
                node998s.left = sub998s
                return node998s
            }
        }
        let inner: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return inner }
        sql_parser_match_tt(p, TK_RPAREN)
        // intern → intern: array-subscript-chain op paren-expressie —
        // (array_agg(x ORDER BY x))[1] (aa04-vorm), en sinds intern de
        // generieke familie: (ARRAY[...])[2], (ARRAY[...])[1:2],
        // ('{}'::int[])[1:2], [:2]/[2:]/[:], expressie-index [1+1] en
        // multi-dim chains (ARRAY[ARRAY[1,2],..])[1][2]. PG-grammatica:
        // bare fn-subscript array_agg(x)[1] blijft 42601 (orakel 6sep);
        // subscript op een non-array parengroep (1+2)[1] = PG 42804
        // "cannot subscript type integer because it does not support
        // subscripting" — hier luid via de static-type-guard hieronder.
        // Static-type-guard: operand moet een array-type hebben (PG:
        // subscripting alleen op containers). INTEGER-default van
        // unknown-typen is de historische val — toets op de 593-range
        // ÉN op node-vormen die naar arrays renderen (ARRAY/CAST-array/
        // fn met array-return).
        let st1104: int64 = ndb1104_operand_is_array(p, inner)
        if st1104 == 1 {
            return noo1104_parse_subscript_chain(p, inner)
        }
        if sql_parser_check_tt(p, TK_LBRACKET) == 1 {
            // non-array subscript: PG 42804 (orakel (1+2)[1],
            // (upper('ab'))[1] — 24sep). Luid, géén stil-vallen.
            sql_parser_set_error(p, ndb1104_nonarray_subscript_msg(inner))
            return sql_ast_alloc(AST_EXPR_NULL)
        }
        return inner
    }

    // Integer literal
    if tok.token_type == TK_INTEGER {
        let node: *AstNode = sql_ast_alloc(AST_EXPR_INT)
        node.int_val = tok.int_val
        // intern: exacte brontekst op de INT-node bewaren (vrij slot,
        // zelfde idioom als internb op REAL-nodes) + int64-fit-marker.
        // Een literal buiten int64-bereik wrapt stil in sql_parse_int
        // (12345678901234567890 -> -6101065172474983424); de executor
        // rendert via het -2 exacte-tekst-kanaal de echte waarde.
        // '_' separators (intern) strippen: kopie zonder separators.
        if tok.text_len > 0 {
            let dst1109: int64 = ndb_arena_alloc(tok.text_len + 1)
            let wi1109: int64 = 0
            let ci1109: int64 = 0
            while ci1109 < tok.text_len {
                let cc1109: int64 = ndb_byte_get(tok.text, ci1109)
                if cc1109 != 95 {
                    ndb_byte_set(dst1109, wi1109, cc1109)
                    wi1109 = wi1109 + 1
                }
                ci1109 = ci1109 + 1
            }
            ndb_byte_set(dst1109, wi1109, 0)
            node.string_val = dst1109 as *int8
            node.string_val_len = wi1109
            if wi1109 > 18 {
                if sql1109_int64_fits(node.string_val, wi1109) == 0 {
                    node.limit_val = 1
                }
            }
        }
        sql_parser_advance(p)
        return node
    }

    // Real literal
    if tok.token_type == TK_REAL {
        let node: *AstNode = sql_ast_alloc(AST_EXPR_REAL)
        node.real_val = tok.real_val
        // intern: literal-schaal (digits na '.') bewaren in int_val —
        // voor AST_EXPR_REAL is dit veld vrij (int_val werd nooit gelezen;
        // sql_ast_alloc zero't expliciet). De executor-propagatie leest dit
        // voor de numeric-render-schaal (PG: dscale van de literal).
        // Scale-telling in C (NC-codegen van geneste loop/if bleek onbetrouw-
        // baar hier — zelfde les als intern).
        // intern: exponent-vormen (1e5/1.5E2/1e-3) — PG dscale = frac
        // MIN exponent (orakel: 1.5e2 -> '150' dscale 0; 1.50e1 ->
        // '15.0' dscale 1); ndb598_literal_scale correleert niet met de
        // exponent. Exponent-bewuste variant = bestaande ndb855_str_dscale
        // (numeric_in-regels); legacy-vormen (zonder e/E) ongewijzigd.
        extern fn ndb598_literal_scale(text_ptr: int64, text_len: int64) -> int64
        node.int_val = ndb598_literal_scale(tok.text as int64, tok.text_len)
        let has_exp829: int64 = 0
        let si829: int64 = 0
        while si829 < tok.text_len {
            let sc829: int64 = ndb_byte_get(tok.text, si829)
            if sc829 == 101 || sc829 == 69 { has_exp829 = 1; si829 = tok.text_len }
            si829 = si829 + 1
        }
        if has_exp829 == 1 {
            extern fn ndb855_str_dscale(text_ptr: int64, text_len: int64) -> int64
            let ds829: int64 = ndb855_str_dscale(tok.text as int64, tok.text_len)
            if ds829 >= 0 { node.int_val = ds829 }
        }
        // internb (bare-div ticket): originele literal-tekst dupliceren
        // in string_val — executor kan dan exact decimaal delen i.p.v.
        // via f64-shortest-repr (PG numeric_div: 1.0/3.0 -> 20 digits).
        // string_val was hiervoor null voor REAL-nodes: geen enkele lezer
        // raakt het veld op REAL-nodes vandaag (geen gedragsverandering).
        node.string_val = string_dup_len(tok.text, tok.text_len)
        node.string_val_len = tok.text_len
        sql_parser_advance(p)
        return node
    }

    // String literal
    if tok.token_type == TK_STRING {
        // intern: keyword_id == KW_ESC_LITERAL_865 -> body is al
        // ge-decodeerd in de lexer (E'...'); geen tweede collapse-ronde.
        if tok.keyword_id == KW_ESC_LITERAL_865 {
            let enode865: *AstNode = ndb865_alloc_esc_node(tok.text, tok.text_len)
            sql_parser_advance(p)
            return enode865
        }
        let node: *AstNode = ndb_alloc_string_node(tok.text, tok.text_len)
        sql_parser_advance(p)
        return node
    }

    // intern: N'...' nationale literal — alias van de gewone string
    // (PG: SCONST, geen escape-processing). Vóór de identifier/fn-tak
    // want N+STRING is in de oude grammar ongeldig (identifier wordt
    // column-ref, string blijft liggen -> 42601) — kan geen bestaande
    // query veranderen. Zelfde positionering als INTERVAL (intern).
    let n865_node: *AstNode = ndb865_try_national(p)
    if n865_node != null_ptr() as *AstNode { return n865_node }

    // intern: INTERVAL-literal — "interval '1 hour'" / "'2 days' ...
    // interval is in PG een gereserveerd woord binnen expressies, maar er
    // zijn géén nieuwe lexer-keywords nodig: TK_IDENTIFIER gevolgd door
    // TK_STRING is in de oude grammatica ongeldig (identifier wordt column
    // ref, string wordt niet geconsumeerd -> parse error), dus deze tak
    // kan geen bestaande query van gedrag laten veranderen.
    // int_val = waarde in SECONDEN (veld-wijs: usec laat deze fix weg,
    // PG-fractions zijn buiten intern scope).
    // intern: string_val_len = KALENDER-maand-component (PG-pariteit:
    // maand/jaar tellen kalender-gewijs, geen 30d/365.25d). int_val
    // bevat alléén tijd-seconden + fractie-componenten (30d-dagen).
    if tok.token_type == TK_IDENTIFIER && tok.text_len == 8 {
        if tok.text != null_ptr() as *int8 {
            if sql_iequals_str(tok.text, "interval", 8) == 1 {
                let nv: *SqlToken = sql_parser_peek_n(p, 1)
                if nv.token_type == TK_STRING {
                    let secs: int64 = sql_parse_interval_secs(nv.text, nv.text_len)
                    // intern: X1/X2 — fout via de vlag, NIET via de
                    // waarde: '-1 seconds' is legaal (=-1) en werd als
                    // parse-error-node teruggegeven -> SEGV bij consume.
                    if g_iv_parse_error == 0 {
                        let inode: *AstNode = sql_ast_alloc(AST_EXPR_INTERVAL)
                        inode.int_val = secs
                        inode.string_val_len = g_iv_month_total
                        // intern: tijd-component in limit_val (vrij slot
                        // op INTERVAL-nodes: array_sub-limit_val lezers
                        // zitten op FUNCTION-nodes mét node_type-guard,
                        // statemachine leest limit_val alléén op SELECT-
                        // statements — INTERVAL-expr-nodes komen daar
                        // nooit).
                        inode.limit_val = g_iv_time_secs
                        // intern: usec-vehicle op INTERVAL-nodes (offset_val
                        // vrij: CAST-lezers zitten op CAST-nodes, interval-
                        // subselect-readers lezen int_val/limit_val alléén).
                        inode.offset_val = g_iv_time_usec
                        sql_parser_advance(p)  // interval
                        sql_parser_advance(p)  // 'literal'
                        return inode
                    }
                    sql_parser_set_error(p, "invalid interval literal")
                    return inode
                }
            }
        }
    }

    // NULL literal
    if sql_parser_match_kw(p, KW_NULL) {
        let node: *AstNode = sql_ast_alloc(AST_EXPR_NULL)
        return node
    }

    // intern: boolean literals TRUE/FALSE. Voorheen vielen deze door naar
    // de identifier-branch en werden het AST_EXPR_COLUMN column-refs op een
    // NULL ctx.table (FROM-loze SELECT) -> exec_lookup_col_type deref't
    // table.num_columns op adres ~0 -> SIGSEGV in de live server. Nu eigen
    // literal-node: int_val 1/0, geen pointer-semantiek.
    if sql_parser_match_kw(p, KW_TRUE) {
        let bnode: *AstNode = sql_ast_alloc(AST_EXPR_BOOL)
        bnode.int_val = 1
        return bnode
    }
    if sql_parser_match_kw(p, KW_FALSE) {
        let bnode2: *AstNode = sql_ast_alloc(AST_EXPR_BOOL)
        bnode2.int_val = 0
        return bnode2
    }

        // intern: ARRAY[...]-constructor als primaire expressie (r263-sweep:
        // jsonb ?| array['a','z'] gaf 42601 'trailing token' — array[ was
        // alleen ondersteund in #>-pad-context). 'array' lexed als
        // TK_IDENTIFIER; met volgend token '[' bouwen we dezelfde
        // AST_EXPR_ARRAY als het kale [-pad hieronder.
        // intern T2: '(' vóór 'array' hoort hier NIET te komen — de
        // paren-expressie-tak hierboven neemt (ARRAY[...])[n] al via de
        // intern subscript-parse (int-literal-eis blijft: PG-pariteit
        // is out of scope, orakel-formulier gebruikt literals).
        if tok.token_type == TK_IDENTIFIER && tok.text_len == 5 {
        let is_arr656: int64 = 0
        if tok.text != null_ptr() as *int8 {
            if sql_iequals_str(tok.text, "array", 5) { is_arr656 = 1 }
        }
        if is_arr656 == 1 {
            let pn656s: *SqlToken = sql_parser_peek_n(p, 1)
            // intern: ARRAY(SELECT ...) — subquery-constructor (PG:
            // ARRAY(SELECT x FROM ...) -> array van eerste-kolom-waarden).
            // Zelfde prefix-patroon als EXISTS (intern): consume ARRAY+(
            // en parse de SELECT via sql_parse_select; markeer int_val=-5
            // (subquery-vorm) met de select-node op .right (ndb357-machine).
            if pn656s.token_type == TK_LPAREN {
                let nx656s: *SqlToken = sql_parser_peek_n(p, 2)
                let arr998_sub: int64 = 0
                if nx656s.token_type == TK_KEYWORD {
                    if nx656s.keyword_id == KW_SELECT || nx656s.keyword_id == KW_VALUES || nx656s.keyword_id == KW_WITH {
                        arr998_sub = 1
                    }
                }
                // intern: ARRAY((SELECT ..) UNION (..)) — gehaakte armen:
                // '(' '(' gevolgd (na evt. meer haakjes) door SELECT/VALUES.
                // Scan vanaf offset 1: de cursor staat nog op 'array' zelf.
                if noo998_is_subquery_ahead_at(p, 1) == 1 {
                    arr998_sub = 1
                }
                if arr998_sub == 1 {
                    sql_parser_advance(p)      // 'array'
                    sql_parser_advance(p)      // '('
                    // intern: set-op-rechts (UNION/INTERSECT/EXCEPT) binnen
                    // ARRAY-subquery — zelfde kale-parse-klasse als intern.
                    // sql620_parse_subquery (intern-infra) ketent vervolg-
                    // set-ops (incl. intern-gehaakte armen, intern-VALUES-
                    // armen); executor is node-type-universeel (ndb357 ->
                    // ndb_execute_ast dispatcht AST_UNION). Orakel PG18.1
                    // 19sep: ARRAY(SELECT 1 UNION SELECT 2) -> {1,2}. De
                    // int_val=-5 + .right-contract (intern-machine) blijft.
                    let sub872: *AstNode = sql620_parse_subquery(p)
                    if p.error != 0 { return sub872 }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ) after ARRAY subquery")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                    let an872: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                    an872.right = sub872
                    an872.int_val = -5
                    return an872
                }
            }
            let pn656: *SqlToken = sql_parser_peek_n(p, 1)
            if pn656.token_type == TK_LBRACKET {
                // intern: geneste ARRAY[...]-constructor binnen een
                // ARRAY[...]-constructor = 42601 (PG 18.1 orakel 24sep;
                // multi-dim heet ARRAY[[..]], niet ARRAY[ARRAY[..]]).
                if p.array_ctor_depth > 0 {
                    sql_parser_set_error(p, "syntax error: nested ARRAY constructor (use ARRAY[[..]] for multi-dim)")
                    return sql_ast_alloc(AST_EXPR_NULL)
                }
                sql_parser_advance(p)      // 'array'
                sql_parser_advance(p)      // '['
                p.array_ctor_depth = p.array_ctor_depth + 1
                let arr656: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
                arr656.int_val = 1
                if sql_parser_check_tt(p, TK_RBRACKET) == 0 {
                    let fe656: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { p.array_ctor_depth = p.array_ctor_depth - 1; return fe656 }
                    arr656.left = fe656
                    let tl656: *AstNode = fe656
                    let cnt656: int64 = 1
                    let more656: int64 = 1
                    while more656 == 1 {
                        if sql_parser_match_tt(p, TK_COMMA) == 0 {
                            more656 = 0
                        } else {
                            let el656: *AstNode = sql_parse_expr(p)
                            if p.error != 0 { p.array_ctor_depth = p.array_ctor_depth - 1; return arr656 }
                            tl656.next = el656
                            tl656 = el656
                            cnt656 = cnt656 + 1
                        }
                    }
                    arr656.int_val = cnt656
                }
                p.array_ctor_depth = p.array_ctor_depth - 1
                if sql_parser_match_tt(p, TK_RBRACKET) == 0 {
                    sql_parser_set_error(p, "expected ] after array literal")
                    return arr656
                }
                return arr656
            }
        }
    }

    // intern: [ (TK_LBRACKET, intern) op prefix-positie in een JSON-op-
    // context = text[] literal voor #>/#>> ('{a,b}' is de string-vorm;
    // PG accepteert beide: j #> ARRAY['a','b'] en j #> '{a,b}'). Build een
    // ARRAY-node waarvan de elementen een expressie-lijst zijn (next-keten
    // op left): exec rendert ze komma-gescheiden als '{a,b}'-tekst.
    // Buiten JSON-context is elk ander gebruik van een kale [ in een
    // expressie niet ondersteund (luid 42601 via de normale rest-parse).
    if tok.token_type == TK_LBRACKET {
        sql_parser_advance(p)
        let arrnode: *AstNode = sql_ast_alloc(AST_EXPR_ARRAY)
        arrnode.int_val = 1
        if sql_parser_check_tt(p, TK_RBRACKET) == 0 {
            let first_el: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return first_el }
            arrnode.left = first_el
            let tail_el: *AstNode = first_el
            let cnt629: int64 = 1
            let more629: int64 = 1
            while more629 == 1 {
                if sql_parser_match_tt(p, TK_COMMA) == 0 {
                    more629 = 0
                } else {
                    let el629: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return arrnode }
                    tail_el.next = el629
                    tail_el = el629
                    cnt629 = cnt629 + 1
                }
            }
            arrnode.int_val = cnt629
        }
        if sql_parser_match_tt(p, TK_RBRACKET) == 0 {
            sql_parser_set_error(p, "expected ] after array literal")
            return arrnode
        }
        return arrnode
    }

    // Parameter placeholder ?
    if tok.token_type == TK_QUESTION {
        let node: *AstNode = sql_ast_alloc(AST_EXPR_PARAM)
        node.int_val = p.next_param_idx
        p.next_param_idx = p.next_param_idx + 1
        sql_parser_advance(p)
        return node
    }

    // Star (for COUNT(*) or SELECT *)
    if tok.token_type == TK_STAR {
        let node: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
        sql_parser_advance(p)
        return node
    }

    // intern D2: U&'...' Unicode-escape-string (PG: U&'d\0061t' = 'dat').
    // Voorheen viel dit STIL uiteen: U -> col-ref, & -> bitwise-and,
    // 'literal' -> string, en het bitand-resultaat was stil 0 (OID 23).
    // Hele vorm is uitbesteed aan ndb648_try_uescape (Bug #46-discipline:
    // diepe if-nesting in primary_inner corrupteert het codegen-
    // fall-through-pad — bewezen intern bisect: werkende tak met 6+
    // nestingsniveaus liet intern T10 crashen in exec_expr_has_window
    // via een cyclische AST). Call-site is bewust vlak: één let + één if.
    let u648_node: *AstNode = ndb648_try_uescape(p)
    if u648_node != null_ptr() as *AstNode { return u648_node }

    // Function call: identifier followed by (
    // intern-5: ook KW_TYPE als kolomnaam-acceptatie hierboven — prospect-
    // schema's heten kolommen vaak "type"; de lexer tokenized dat als keyword
    // en deze hele branch weigerde -> "SQL parse error". Mits niet gevolgd
    // door "(" (dan is het een functie-aanroep-vorm).
    // intern-codegen: peek_n MOET via lokale lets — inline
    // sql_parser_peek_n(p,1).token_type in de short-circuit-chain dropt
    // de codegen de call (reg "undeclared", nooit geschreven; intern-
    // familie) waardoor de disjunct stil 0 bleef en left()/right() toch
    // 42601 gaven. Zelfde route-door-let als intern-workaround.
    // NOO857: schema-qualified functie-aanroep schema.fn(..) — vóór de
    // kolomref-parse. Voorheen viel pg_catalog.md5('x') door naar
    // AST_EXPR_COLUMN (table.col) en bleef '(' hangen als trailing token
    // -> 42601 i.p.v. dispatch (pg_catalog.) of nette 42883 mét schema-
    // prefix (orakel PG18: public.abs -> "function public.abs(integer)
    // does not exist", pg_catalog.upper -> gewoon uitgevoerd).
    // Kolomrefs zijn veilig: die worden nooit gevolgd door '(' (dat is
    // per definitie een functie-aanroep in PG-grammar).
    // NC-valkuilen bewust ontweken: géén nieuwe AstNode-velden (intern),
    // géén fn-in-fn (intern), peek_n via lokale lets (intern).
    if tok.token_type == TK_IDENTIFIER {
        let n857a: *SqlToken = sql_parser_peek_n(p, 1)
        if n857a.token_type == TK_DOT {
            let n857b: *SqlToken = sql_parser_peek_n(p, 2)
            if n857b.token_type == TK_IDENTIFIER {
                let n857c: *SqlToken = sql_parser_peek_n(p, 3)
                if n857c.token_type == TK_LPAREN {
                    let sch857: *int8 = tok.text
                    let sch857_len: int64 = tok.text_len
                    sql_parser_advance(p)  // schema
                    sql_parser_advance(p)  // .
                    // intern-codegen-val: veld-van-pointer LEZEN gaat via
                    // lokale lets (kale *int8) — inline n857b.text[i] in de
                    // loop gecodegen'de fout (garbage in de composed naam).
                    let fnt857: *int8 = n857b.text
                    let fnt857_len: int64 = n857b.text_len
                    let fnode857: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                    if sch857_len == 10 {
                        if sql_iequals_str(sch857, "pg_catalog", 10) == 1 {
                            // pg_catalog.fn(..) == bare fn(..): PG zoekt
                            // pg_catalog impliciet (orakel: pg_catalog.abs(-5)=5)
                            fnode857.name = fnt857
                            fnode857.name_len = fnt857_len
                        }
                    }
                    if fnode857.name_len == 0 {
                        // ander schema: naam = "schema.fn" zodat de
                        // unknown-fn-machine de PG-vorm meldt; table_name
                        // houdt het schema voor latere uitbreiding.
                        let tot857: int64 = sch857_len + 1 + fnt857_len
                        // arena-alloc: overleeft de parse-arena-pop (noodle_alloc-val: de
                        // naam was garbage bij error-render; AST-arena leeft
                        // zolang de query — zelfde levensduur als node zelf)
                        let buf857: int64 = ndb_arena_alloc(tot857 + 1)
                        if buf857 != 0 {
                            fnode857.table_name = sch857
                            fnode857.table_name_len = sch857_len
                            let c857: int64 = 0
                            let i857: int64 = 0
                            while i857 < sch857_len {
                                c857 = sch857[i857]
                                if c857 >= 65 && c857 <= 90 { c857 = c857 + 32 }
                                ndb_byte_set(buf857 as *int8, i857, c857)
                                i857 = i857 + 1
                            }
                            ndb_byte_set(buf857 as *int8, sch857_len, 46)  // '.'
                            i857 = 0
                            while i857 < fnt857_len {
                                c857 = fnt857[i857]
                                if c857 >= 65 && c857 <= 90 { c857 = c857 + 32 }
                                ndb_byte_set(buf857 as *int8, sch857_len + 1 + i857, c857)
                                i857 = i857 + 1
                            }
                            ndb_byte_set(buf857 as *int8, tot857, 0)
                            fnode857.name = buf857 as *int8
                            fnode857.name_len = tot857
                        }
                    }
                    if fnode857.name_len == 0 {
                        // alloc-faal: veilig terugvallen op bare naam
                        fnode857.name = fnt857
                        fnode857.name_len = fnt857_len
                    }
                    sql_parser_advance(p)  // fn-naam
                    sql_parser_match_tt(p, TK_LPAREN)
                    let fa857: *AstNode = null_ptr() as *AstNode
                    let la857: *AstNode = null_ptr() as *AstNode
                    let cnt857: int64 = 0
                    if sql_parser_check_tt(p, TK_RPAREN) == 0 {
                        fa857 = sql_parse_expr(p)
                        if p.error != 0 { return fnode857 }
                        la857 = fa857
                        cnt857 = 1
                        while sql_parser_match_tt(p, TK_COMMA) {
                            let na857: *AstNode = sql_parse_expr(p)
                            if p.error != 0 { return fnode857 }
                            sql_ast_set_next(la857, na857)
                            la857 = na857
                            cnt857 = cnt857 + 1
                        }
                    }
                    fnode857.left = fa857
                    fnode857.int_val = cnt857
                    sql_parser_match_tt(p, TK_RPAREN)
                    return fnode857
                }
            }
        }
    }

    let pn1: *SqlToken = sql_parser_peek_n(p, 1)
    let pn1_lparen: int64 = 0
    if pn1.token_type == TK_LPAREN { pn1_lparen = 1 }
    if tok.token_type == TK_IDENTIFIER
        || (tok.token_type == TK_KEYWORD && tok.keyword_id == KW_TYPE
            && pn1_lparen == 0)
        // intern: LEFT/RIGHT zijn keywords (JOIN-context) maar óók PG
        // string-functies left(s,n)/right(s,n). Met volgend token "(" is
        // het altijd de functie-vorm — de JOIN-clause-parsers consumeren
        // LEFT/RIGHT alléén zonder "("-vorm, dus geen ambiguity. Voorheen
        // weigerde deze branch keywords -> 42601 op left()/right().
        || (tok.token_type == TK_KEYWORD
            && (tok.keyword_id == KW_LEFT || tok.keyword_id == KW_RIGHT)
            && pn1_lparen == 1)
        // intern: REPLACE is keyword (KW_REPLACE, CREATE OR REPLACE-
        // context) maar óók de PG string-functie replace(s,from,to).
        // Met volgend token "(" is het de functie-vorm: de OR REPLACE-
        // consumers matchen alléén zonder "(", geen ambiguity. Voorheen
        // viel replace( hier door naar 42601 "unexpected token" — de
        // sweep r342-klasse (translate() parsde wél, want identifier).
        || (tok.token_type == TK_KEYWORD && tok.keyword_id == KW_REPLACE
            && pn1_lparen == 1)
        // intern: KEY is in PG unreserved (jsonb_each-text/kolom-naam);
        // bare kolom-ref vorm (geen lparen) mag door als identifier.
        || (tok.token_type == TK_KEYWORD && tok.keyword_id == KW_KEY
            && pn1_lparen == 0) {
        // Check if function call: next token is (
        let next: *SqlToken = sql_parser_peek_n(p, 1)
        if next.token_type == TK_LPAREN {
            // intern: extract(<field> from <ts-expr>) — special form.
            // PG-grammar: het veld is een bare identifier (year/month/...)
            // en FROM scheidt veld van expressie. Oude grammatica: field
            // werd column-ref, KW_FROM brak de expression-parse -> 42P01.
            // Nu: name=fn-naam, node.left = veldcode als INT-node,
            // expressie in node.right, int_val = 1 (één waar-argument).
            // Veldcodes: 1=year 2=month 3=day 4=hour 5=minute 6=second.
            if tok.text_len == 7 {
                if tok.text != null_ptr() as *int8 {
                    if sql_iequals_str(tok.text, "extract", 7) == 1 {
                        let n2: *SqlToken = sql_parser_peek_n(p, 2)
                        if n2.token_type == TK_IDENTIFIER {
                            let fcode: int64 = 0
                            if n2.text_len == 4 {
                                if sql_iequals_str(n2.text, "year", 4) == 1 { fcode = 1 }
                            }
                            if n2.text_len == 5 {
                                if sql_iequals_str(n2.text, "month", 5) == 1 { fcode = 2 }
                            }
                            if n2.text_len == 3 {
                                if sql_iequals_str(n2.text, "day", 3) == 1 { fcode = 3 }
                            }
                            if n2.text_len == 4 {
                                if sql_iequals_str(n2.text, "hour", 4) == 1 { fcode = 4 }
                            }
                            if n2.text_len == 6 {
                                if sql_iequals_str(n2.text, "minute", 6) == 1 { fcode = 5 }
                                if sql_iequals_str(n2.text, "second", 6) == 1 { fcode = 6 }
                            }
                            // intern: rest van de PG-extract-familie
                            // (executor: ndb729_extract_ext / _iv, wire
                            // numeric 1700 — orakel :54330).
                            if n2.text_len == 3 {
                                if sql_iequals_str(n2.text, "dow", 3) == 1 { fcode = 13 }
                                if sql_iequals_str(n2.text, "doy", 3) == 1 { fcode = 14 }
                            }
                            if n2.text_len == 4 {
                                if sql_iequals_str(n2.text, "week", 4) == 1 { fcode = 12 }
                            }
                            if n2.text_len == 5 {
                                if sql_iequals_str(n2.text, "epoch", 5) == 1 { fcode = 7 }
                            }
                            if n2.text_len == 6 {
                                if sql_iequals_str(n2.text, "decade", 6) == 1 { fcode = 10 }
                                if sql_iequals_str(n2.text, "isodow", 6) == 1 { fcode = 16 }
                                if sql_iequals_str(n2.text, "julian", 6) == 1 { fcode = 15 }
                            }
                            if n2.text_len == 7 {
                                if sql_iequals_str(n2.text, "century", 7) == 1 { fcode = 9 }
                                if sql_iequals_str(n2.text, "quarter", 7) == 1 { fcode = 11 }
                                if sql_iequals_str(n2.text, "isoyear", 7) == 1 { fcode = 19 }
                            }
                            if n2.text_len == 10 {
                                if sql_iequals_str(n2.text, "millennium", 10) == 1 { fcode = 8 }
                            }
                            if n2.text_len == 12 {
                                if sql_iequals_str(n2.text, "microseconds", 12) == 1 { fcode = 17 }
                                if sql_iequals_str(n2.text, "milliseconds", 12) == 1 { fcode = 18 }
                            }
                            // intern: veldcodes uitgebreid naar de volledige
                            // PG-extract-familie. 1=year 2=month 3=day
                            // 4=hour 5=minute 6=second (intern-kern),
                            // 7=epoch 8=millennium 9=century 10=decade
                            // 11=quarter 12=week 13=dow 14=doy 15=julian
                            // 16=isodow 17=microseconds 18=milliseconds
                            // 19=isoyear (orakel :54330 PG18.1 — alles
                            // numeric 1700 op de wire).
                            if fcode > 0 {
                                let enode: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                                enode.name = tok.text
                                enode.name_len = 7
                                sql_parser_advance(p)  // extract
                                sql_parser_advance(p)  // (
                                sql_parser_advance(p)  // veld
                                if sql_parser_match_kw(p, KW_FROM) == 0 {
                                    sql_parser_set_error(p, "expected FROM in extract()")
                                    return enode
                                }
                                enode.right = sql_parse_expr(p)
                                enode.int_val = 1  // één argument
                                let fld: *AstNode = sql_ast_alloc(AST_EXPR_INT)
                                fld.int_val = fcode
                                enode.left = fld
                                sql_parser_match_tt(p, TK_RPAREN)
                                return enode
                            }
                        }
                    }
                }
            }
            // intern: position(substring IN string) — PG special form.
            // "position" is géén keyword, maar de generieke arg-parse eet
            // IN als IN-operator vóór het 2e argument -> 42601. Vroeg hier
            // afvangen: name="strpos", node.left = substring-expressie,
            // node.right = string-expressie, int_val = 2 (PG: strpos alias).
            // Executor deelt één strpos-tak voor beide namen.
            if tok.text_len == 8 {
                if tok.text != null_ptr() as *int8 {
                    if sql_iequals_str(tok.text, "position", 8) == 1 {
                        // intern: IN kan op peek_n(2) staan (bare ident/
                        // kolom-needle) of op peek_n(3) (string-literal-
                        // needle: [(]['dis'][IN]). Beide vormen zijn de
                        // special form; de generieke arg-parse eet IN als
                        // IN-operator -> 42601. Lets i.v.m. intern-codegen.
                        let pin2: *SqlToken = sql_parser_peek_n(p, 2)
                        let pin2_in: int64 = 0
                        if pin2.token_type == TK_KEYWORD && pin2.keyword_id == KW_IN { pin2_in = 1 }
                        let pin3: *SqlToken = sql_parser_peek_n(p, 3)
                        let pin3_in: int64 = 0
                        if pin3.token_type == TK_KEYWORD && pin3.keyword_id == KW_IN { pin3_in = 1 }
                        let pin_str_then_in: int64 = 0
                        if pin2.token_type == TK_STRING && pin3_in == 1 { pin_str_then_in = 1 }
                        if pin2_in == 1 || pin_str_then_in == 1 {
                            let pnode: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                            pnode.name = tok.text      // "position" (evt. gemengde case)
                            pnode.name_len = 8
                            sql_parser_advance(p)  // position
                            sql_parser_advance(p)  // (
                            // intern: needle via sql_parse_additive —
                            // sql_parse_expr eet "IN" als IN-operator
                            // (comparison-niveau) vóórdat wij hem kunnen
                            // matchen, -> "expected ( after IN" 42601.
                            // additive zit onder comparison: IN blijft
                            // onaangeroerd. (PG: b_expr, zelfde idee.)
                            pnode.left = sql_parse_additive(p)   // substring
                            if p.error != 0 { return pnode }
                            if sql_parser_match_kw(p, KW_IN) == 0 {
                                sql_parser_set_error(p, "expected IN in position()")
                                return pnode
                            }
                            pnode.right = sql_parse_additive(p)  // string
                            if p.error != 0 { return pnode }
                            pnode.int_val = 2
                            sql_parser_match_tt(p, TK_RPAREN)
                            return pnode
                        }
                    }
                }
            }
            // intern: SUBSTRING(x FROM n [FOR m]) — SQL-standard special
            // form (PG: substring('hello' FROM 2 FOR 3) = 'ell'). De lexer
            // tokenized FROM/FOR als keywords; de generieke arg-parse eet
            // FROM als clause-scheider -> 42601 op geldige syntax (titel-
            // defect). Vroeg hier afvangen vóór de generieke tak, naar
            // extract()/position()-patroon (intern). Args als gewone
            // comma-chain [str, start, (len)] zodat de executor-substring-
            // tak ze via ndb_get_next leest; int_val = arg-count (2/3).
            // Lets i.v.m. intern/252-codegen (peek in short-circuit dropt
            // de call). substring zelf is géén keyword dus tok=IDENTIFIER.
            if tok.text_len == 9 {
                if tok.text != null_ptr() as *int8 {
                    if sql_iequals_str(tok.text, "substring", 9) == 1 {
                        // [(] [str-expr] [FROM] — str-expr via sql_parse_additive
                        // (onder comparison-niveau: FROM blijft onaangeroerd,
                        // zelfde idee als position()/extract() hierboven).
                        let snode: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                        snode.name = tok.text
                        snode.name_len = 9
                        sql_parser_advance(p)  // substring
                        sql_parser_advance(p)  // (
                        let first217: *AstNode = sql_parse_additive(p)
                        if p.error != 0 { return snode }
                        snode.left = first217
                        // intern: SUBSTRING(x SIMILAR pat ESCAPE esc) —
                        // PG's SQL-patroon-vorm (orakel PG18.1 17sep:
                        // identiek aan FROM pat FOR esc). Desugar naar
                        // dezelfde chain [str, pat, esc] (int_val=3) —
                        // de executor-tekst-3e-arg-tak handelt beide af.
                        // SIMILAR zónder ESCAPE = PG 42601 (orakel
                        // sim-noesc). SIMILAR TO ( mét TO) laat bewust
                        // vallen: PG 42883 boolean / NDB 42883 —
                        // SQLSTATE-pariteit zonder extra tak.
                        if sql_parser_check_kw(p, KW_SIMILAR) == 1 {
                            sql_parser_advance(p)  // SIMILAR
                            // SIMILAR TO (mét TO): PG-pariteit = 42883
                            // (orakel 17sep: 'function substring(boolean)
                            // does not exist'). Geen SQL-patroon-vorm.
                            if sql_parser_check_kw(p, KW_TO) == 1 {
                                sql_parser_set_error(p, "function substring(boolean) does not exist")
                                return snode
                            }
                            let ps690: *AstNode = sql_parse_additive(p)
                            if p.error != 0 { return snode }
                            sql_ast_set_next(first217, ps690)
                            snode.int_val = 3
                            let etok690: *SqlToken = sql_parser_peek(p)
                            let esc_ok690: int64 = 0
                            if etok690 != null_ptr() as *SqlToken {
                                if etok690.token_type == TK_IDENTIFIER {
                                    if etok690.text != null_ptr() as *int8 {
                                        if etok690.text_len == 6 {
                                            if sql_iequals_str(etok690.text, "escape", 6) == 1 {
                                                esc_ok690 = 1
                                            }
                                        }
                                    }
                                }
                            }
                            if esc_ok690 == 1 {
                                sql_parser_advance(p)  // ESCAPE
                                let es690: *AstNode = sql_parse_additive(p)
                                if p.error != 0 { return snode }
                                sql_ast_set_next(ps690, es690)
                                sql_parser_match_tt(p, TK_RPAREN)
                                return snode
                            }
                            sql_parser_set_error(p, "syntax error at or near \")\"")
                            return snode
                        }
                        if sql_parser_match_kw(p, KW_FROM) == 0 {
                            // Executor-tak leest chain via ndb_get_next; int_val
                            // = arg-count (2/3), zelfde contract als FROM/FOR.
                            if sql_parser_match_tt(p, TK_COMMA) == 1 {
                                let c2_217: *AstNode = sql_parse_additive(p)
                                if p.error != 0 { return snode }
                                sql_ast_set_next(first217, c2_217)
                                snode.int_val = 2
                                if sql_parser_match_tt(p, TK_COMMA) == 1 {
                                    let c3_217: *AstNode = sql_parse_additive(p)
                                    if p.error != 0 { return snode }
                                    sql_ast_set_next(c2_217, c3_217)
                                    snode.int_val = 3
                                }
                                sql_parser_match_tt(p, TK_RPAREN)
                                return snode
                            }
                            sql_parser_set_error(p, "function substring(unknown) does not exist")
                            return snode
                        }
                        let second217: *AstNode = sql_parse_additive(p)
                        if p.error != 0 { return snode }
                        sql_ast_set_next(first217, second217)
                        snode.int_val = 2
                        // FOR-check via de bewezen helper — inline
                        // peek().token_type && keyword_id in een condition
                        // dropt de codegen stil (intern-familie); C2
                        // (geen FOR) werkte, C1/C3/C5+ vielen allemaal
                        // door naar trailing-token 42601.
                        if sql_parser_check_kw(p, KW_FOR) == 1 {
                            sql_parser_advance(p)  // FOR
                            let third217: *AstNode = sql_parse_additive(p)
                            if p.error != 0 { return snode }
                            sql_ast_set_next(second217, third217)
                            snode.int_val = 3
                        }
                        sql_parser_match_tt(p, TK_RPAREN)
                        return snode
                    }
                }
            }
            // intern: TRIM([LEADING|TRAILING|BOTH] [chars] FROM s) —
            // SQL-standard special form (PG: TRIM(TRAILING 'x' FROM
            // 'abcxx')='abc'). De generieke arg-parse eet FROM als
            // clause-scheider -> 42601 (titel-defect B). Vroeg hier
            // afvangen naar extract()/position()/substring()-patroon
            // (intern/252/217): desugar naar rtrim/ltrim/btrim-fn-
            // node mét op=723 (special-form-herkomst; PG-error-
            // berichten gebruiken dan de pg_catalog.-prefix).
            // leading/trailing/both zijn GEEN keywords in NDB —
            // detectie via sql_iequals op het peek-token (identifier
            // of keyword-token, tekst-match like intern).
            if tok.text_len == 4 {
                if tok.text != null_ptr() as *int8 {
                    if sql_iequals_str(tok.text, "trim", 4) == 1 {
                        let t2: *SqlToken = sql_parser_peek_n(p, 2)
                        // vorm 1: TRIM(DIR ...) met DIR in {trailing,
                        // leading, both}
                        let t2_dir: int64 = 0
                        if t2.token_type == TK_IDENTIFIER || t2.token_type == TK_KEYWORD {
                            if t2.text != null_ptr() as *int8 {
                                if t2.text_len == 8 {
                                    if sql_iequals_str(t2.text, "trailing", 8) == 1 { t2_dir = 2 }
                                }
                                if t2.text_len == 7 {
                                    if sql_iequals_str(t2.text, "leading", 7) == 1 { t2_dir = 1 }
                                }
                                if t2.text_len == 4 {
                                    if sql_iequals_str(t2.text, "both", 4) == 1 { t2_dir = 3 }
                                }
                            }
                        }
                        if t2_dir > 0 {
                            let t3: *SqlToken = sql_parser_peek_n(p, 3)
                            // vorm 1a: TRIM(DIR FROM e)
                            if t3.token_type == TK_KEYWORD && t3.keyword_id == KW_FROM {
                                let tnode: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                                sql_parser_advance(p)  // trim
                                sql_parser_advance(p)  // (
                                sql_parser_advance(p)  // dir
                                sql_parser_advance(p)  // from
                                tnode.left = sql_parse_additive(p)
                                if p.error != 0 { return tnode }
                                tnode.int_val = 1
                                sql_parser_match_tt(p, TK_RPAREN)
                                if t2_dir == 2 { tnode.name = "rtrim" }
                                if t2_dir == 1 { tnode.name = "ltrim" }
                                if t2_dir == 3 { tnode.name = "btrim" }
                                tnode.name_len = 5
                                tnode.op = 723
                                return tnode
                            }
                            // vorm 1b: TRIM(DIR chars FROM e)
                            let tnode2: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                            sql_parser_advance(p)  // trim
                            sql_parser_advance(p)  // (
                            sql_parser_advance(p)  // dir
                            let charsnode: *AstNode = sql_parse_additive(p)
                            if p.error != 0 { return tnode2 }
                            if sql_parser_match_kw(p, KW_FROM) == 0 {
                                sql_parser_set_error(p, "intern: expected FROM in trim()")
                                return tnode2
                            }
                            let snode2: *AstNode = sql_parse_additive(p)
                            if p.error != 0 { return tnode2 }
                            // executor-verwachting = directe fn-vorm:
                            // target EERST, chars tweede (rtrim(s, chars)).
                            // Vorm 3 hieronder gebruikt dezelfde volgorde.
                            sql_ast_set_next(snode2, charsnode)
                            tnode2.left = snode2
                            tnode2.int_val = 2
                            sql_parser_match_tt(p, TK_RPAREN)
                            if t2_dir == 2 { tnode2.name = "rtrim" }
                            if t2_dir == 1 { tnode2.name = "ltrim" }
                            if t2_dir == 3 { tnode2.name = "btrim" }
                            tnode2.name_len = 5
                            tnode2.op = 723
                            return tnode2
                        }
                        // vorm 2: TRIM(FROM e) — PG accepteert (D2):
                        // whitespace-both. FROM direct op peek_n(2).
                        if t2.token_type == TK_KEYWORD && t2.keyword_id == KW_FROM {
                            let fnode: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                            sql_parser_advance(p)  // trim
                            sql_parser_advance(p)  // (
                            sql_parser_advance(p)  // from
                            fnode.left = sql_parse_additive(p)
                            if p.error != 0 { return fnode }
                            fnode.int_val = 1
                            sql_parser_match_tt(p, TK_RPAREN)
                            fnode.name = "btrim"
                            fnode.name_len = 5
                            fnode.op = 723
                            return fnode
                        }
                        // vorm 3: TRIM(chars FROM e) — bare expr vóór
                        // FROM (D3/D5). Valt NIET vroeg te detecteren
                        // (expr-lengte onbekend) — opgelost in de
                        // generieke arg-parse: na het parsen van een
                        // argument checken op FROM ipv comma (zie
                        // intern-blok onder de generieke node-alloc).
                    }
                }
            }
            // intern: GROUPING(k) — group-context functie die per set het
            // bit van key k teruggeeft (0=actief in set, 1=NIL-gepadd).
            // Herkend vóór de generieke fn-alloc zodat op=698 gezet kan
            // worden; GROUPING_ID laten we bewust vallen (PG18.1 heeft
            // geen grouping_id(int,text) -> 42883 in beide, pariteit).
            if tok.text_len == 8 {
                if sql_iequals_str(tok.text, "grouping", 8) == 1 {
                    let gnode: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                    gnode.name = "grouping"
                    gnode.name_len = 8
                    gnode.op = 698
                    sql_parser_advance(p)  // grouping
                    sql_parser_advance(p)  // (
                    gnode.left = null_ptr() as *AstNode
                    if sql_parser_check_tt(p, TK_RPAREN) == 0 {
                        let ga: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return gnode }
                        gnode.left = ga
                        // extra args via .next-chain (GROUPING(a,b,c))
                        let ga_last: *AstNode = ga
                        while sql_parser_match_tt(p, TK_COMMA) == 1 {
                            let gan: *AstNode = sql_parse_expr(p)
                            if p.error != 0 { return gnode }
                            sql_ast_set_next(ga_last, gan)
                            ga_last = gan
                        }
                    }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ) after GROUPING args")
                        return gnode
                    }
                    return gnode
                }
            }
            let node: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
            node.name = tok.text
            node.name_len = tok.text_len
            sql_parser_advance(p)  // function name
            sql_parser_advance(p)  // (
            // Parse arguments
            node.left = null_ptr()  // default: no args
            if sql_parser_check_tt(p, TK_RPAREN) == 0 {
                let first_arg: *AstNode = sql_parse_expr(p)
                if p.error != 0 { return node }
                node.left = first_arg
                // intern vorm 3: TRIM(chars FROM e) — na het eerste
                // argument staat FROM i.p.v. een comma of RPAREN. De
                // generic loop hieronder matcht alleen comma's; zonder
                // deze hook blijft FROM als trailing token -> 42601.
                // Desugar naar btrim-volgorde: chain e→chars (executor
                // verwacht target eerst, chars tweede). check_kw-helper
                // i.p.v. inline peek (intern-codegen-les).
                if tok.text_len == 4 {
                    if tok.text != null_ptr() as *int8 {
                        if sql_iequals_str(tok.text, "trim", 4) == 1 {
                            if sql_parser_check_kw(p, KW_FROM) == 1 {
                                sql_parser_advance(p)  // from
                                let tgt723: *AstNode = sql_parse_additive(p)
                                if p.error != 0 { return node }
                                sql_ast_set_next(tgt723, first_arg)
                                node.left = tgt723
                                node.int_val = 2
                                sql_parser_match_tt(p, TK_RPAREN)
                                node.name = "btrim"
                                node.name_len = 5
                                node.op = 723
                                return node
                            }
                        }
                    }
                }
                // intern: overlay(s PLACING new FROM start [FOR count])
                // — PG special form; zonder hook blijft PLACING hanging
                // -> 42601 (sweep r312). PLACING is géén keyword (lexed
                // als identifier) → peek+text-check. Desugar naar
                // overlay(s, new, start[, count]) gewone fn-args.
                if tok.text_len == 7 {
                    if tok.text != null_ptr() as *int8 {
                        if sql_iequals_str(tok.text, "overlay", 7) == 1 {
                            let pl658: *SqlToken = sql_parser_peek(p)
                            if pl658.token_type == TK_IDENTIFIER && pl658.text_len == 7 {
                                if sql_iequals_str(pl658.text, "placing", 7) == 1 {
                                    sql_parser_advance(p)  // placing
                                    let ov_new658: *AstNode = sql_parse_expr(p)
                                    if p.error != 0 { return node }
                                    sql_parser_advance(p)  // FROM (keyword)
                                    let ov_start658: *AstNode = sql_parse_expr(p)
                                    if p.error != 0 { return node }
                                    sql_ast_set_next(first_arg, ov_new658)
                                    sql_ast_set_next(ov_new658, ov_start658)
                                    node.left = first_arg
                                    node.int_val = 3
                                    if sql_parser_check_kw(p, KW_FOR) == 1 {
                                        sql_parser_advance(p)  // for
                                        let ov_cnt658: *AstNode = sql_parse_expr(p)
                                        if p.error != 0 { return node }
                                        sql_ast_set_next(ov_start658, ov_cnt658)
                                        node.int_val = 4
                                    }
                                    sql_parser_match_tt(p, TK_RPAREN)
                                    return node
                                }
                            }
                        }
                    }
                }
                // intern BUGFIX: chain via last_arg — de oude set_next(first_arg, ...)
                // overschreef elke iteratie first_arg.next, waardoor het 2e argument
                // van 3+-arg functies (tensor_get(w,i,j)) verloren ging.
                let last_arg: *AstNode = first_arg
                let count: int64 = 1
                // intern: named-arg eerste vorm — <naam> => <waarde>:
                // sql_parse_expr heeft de naam al als first_arg geparsd;
                // de arrow erachter betekent: naam vervangen door waarde
                // (make_interval(days => 3, ...)). Generiek: een gewone
                // arg heeft nooit => erachter.
                if sql_parser_check_tt(p, TK_OP_EQ_ARROW658) == 1 {
                    sql_parser_advance(p)
                    let v658: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    node.left = v658
                    first_arg = v658
                    // intern: last_arg moet meeverhuizen naar de
                    // waarde-node, anders schrijft de comma-loop zijn
                    // set_next op de vervangen naam-node (stale next).
                    last_arg = v658
                }
                while sql_parser_match_tt(p, TK_COMMA) {
                    let cur_arg658: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    // intern: <naam> => <waarde> in de comma-loop —
                    // naam is als expr geparsd, arrow erna vervangt hem.
                    if sql_parser_check_tt(p, TK_OP_EQ_ARROW658) == 1 {
                        sql_parser_advance(p)
                        let nv658: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        cur_arg658 = nv658
                    }
                    sql_ast_set_next(last_arg, cur_arg658)
                    last_arg = cur_arg658
                    count = count + 1
                }
                node.int_val = count
            }
            sql_parser_match_tt(p, TK_RPAREN)

            // intern: Check for OVER clause on identifier functions (ROW_NUMBER, RANK, etc.)
            let ov_tok: *SqlToken = sql_parser_peek(p)
            if ov_tok.token_type == TK_KEYWORD && ov_tok.keyword_id == KW_OVER {
                sql_parser_advance(p)  // consume OVER
                // intern: OVER <naam> — named window-ref ook op het
                // identifier-fn pad (zelfde marker-idioom als het
                // aggregate-pad intern): naam in table_name (veld 16) +
                // num_gsets = -1; no654_resolve_copies appt de definitie
                // toe ná de WINDOW-clausule. Zonder deze tak viel de naam
                // stil weg — first/last_value OVER w evalueerde over de
                // hele partitie (sort/partition/frame kwijt).
                // op-derivation staat hieronder ná de LPAREN; voor de
                // early-return zetten we hem via dezelfde first-char/
                // lengte-tabel (intern-opcodes 81-91).
                let ow1097: *SqlToken = sql_parser_peek(p)
                if ow1097.token_type == TK_IDENTIFIER {
                    let wname1097: *int8 = ow1097.text
                    let wlen1097: int64 = ow1097.text_len
                    sql_parser_advance(p)
                    node.node_type = AST_EXPR_WINDOW
                    node.op = 0
                    if node.name_len == 3 { node.op = 84 }
                    if node.name_len == 4 {
                        if node.name != null_ptr() as *int8 {
                            let n1097c0: int64 = ndb_byte_get(node.name, 0)
                            if n1097c0 == 82 || n1097c0 == 114 { node.op = 82 }
                            if n1097c0 == 76 || n1097c0 == 108 { node.op = 85 }
                        }
                    }
                    if node.name_len == 10 {
                        if node.name != null_ptr() as *int8 {
                            let n1097d0: int64 = ndb_byte_get(node.name, 0)
                            if n1097d0 == 82 || n1097d0 == 114 { node.op = 81 }
                            if n1097d0 == 68 || n1097d0 == 100 { node.op = 83 }
                            if n1097d0 == 76 || n1097d0 == 108 { node.op = 87 }
                        }
                    }
                    if node.name_len == 11 {
                        if node.name != null_ptr() as *int8 {
                            let n1097e0: int64 = ndb_byte_get(node.name, 0)
                            if n1097e0 == 70 || n1097e0 == 102 { node.op = 86 }
                        }
                    }
                    if node.name_len == 5 {
                        if node.name != null_ptr() as *int8 {
                            let n1097f0: int64 = ndb_byte_get(node.name, 0)
                            if n1097f0 == 78 || n1097f0 == 110 { node.op = 88 }
                        }
                    }
                    if node.name_len == 12 {
                        if node.name != null_ptr() as *int8 {
                            let n1097g0: int64 = ndb_byte_get(node.name, 0)
                            if n1097g0 == 80 || n1097g0 == 112 { node.op = 89 }
                        }
                    }
                    if node.name_len == 9 {
                        if node.name != null_ptr() as *int8 {
                            let n1097h0: int64 = ndb_byte_get(node.name, 0)
                            if n1097h0 == 67 || n1097h0 == 99 { node.op = 90 }
                            if n1097h0 == 78 || n1097h0 == 110 { node.op = 91 }
                        }
                    }
                    if node.op >= 84 {
                        // arg → join_table (zelfde als het inline-pad
                        // hieronder): ndb_resolve_arg_col leest join_table
                        // eerst; table_name wordt de window-NAAM.
                        if node.left != null_ptr() as *AstNode {
                            let a1097: *AstNode = node.left
                            if a1097.node_type == AST_EXPR_COLUMN {
                                node.join_table = a1097.name
                                node.join_table_len = a1097.name_len
                            }
                            // LAG/LEAD default-offset bewaren
                            node.int_val = 1
                            if a1097.next != null_ptr() as *AstNode {
                                let o1097: *AstNode = a1097.next
                                if o1097.node_type == 201 {
                                    node.int_val = o1097.int_val
                                }
                            }
                        }
                    }
                    if node.table_name_len > 0 && node.join_table_len == 0 {
                        node.join_table = node.table_name
                        node.join_table_len = node.table_name_len
                    }
                    node.table_name = wname1097
                    node.table_name_len = wlen1097
                    node.num_gsets = 0 - 1
                    return node
                }
                sql_parser_match_tt(p, TK_LPAREN)
                node.node_type = AST_EXPR_WINDOW
                // Use op field as marker. Must be POSITIVE so that
                // col_sources = 0 - op is negative (< -1) in executor.
                // 81=ROW_NUMBER, 82=RANK, 83=DENSE_RANK, 84=LAG,
                // 85=LEAD, 86=FIRST_VALUE, 87=LAST_VALUE
                node.op = 0
                if node.name_len == 3 {
                    node.op = 84  // LAG (len=3)
                }
                if node.name_len == 4 {
                    if node.name != null_ptr() as *int8 {
                        let c0: int64 = ndb_byte_get(node.name, 0)
                        if c0 == 82 || c0 == 114 { node.op = 82 }  // RANK (R/r)
                        if c0 == 76 || c0 == 108 { node.op = 85 }  // LEAD (L/l)
                    }
                }
                if node.name_len == 10 {
                    if node.name != null_ptr() as *int8 {
                        let c0: int64 = ndb_byte_get(node.name, 0)
                        if c0 == 82 || c0 == 114 { node.op = 81 }  // ROW_NUMBER (R/r)
                        if c0 == 68 || c0 == 100 { node.op = 83 }  // DENSE_RANK (D/d)
                        if c0 == 76 || c0 == 108 { node.op = 87 }  // LAST_VALUE (L/l)
                    }
                }
                if node.name_len == 11 {
                    if node.name != null_ptr() as *int8 {
                        let c0: int64 = ndb_byte_get(node.name, 0)
                        if c0 == 70 || c0 == 102 { node.op = 86 }  // FIRST_VALUE (F/f)
                    }
                }
                // intern: ntile/percent_rank/cume_dist/nth_value
                if node.name_len == 5 {
                    if node.name != null_ptr() as *int8 {
                        let c0: int64 = ndb_byte_get(node.name, 0)
                        if c0 == 78 || c0 == 110 { node.op = 88 }  // NTILE (N/n)
                    }
                }
                if node.name_len == 12 {
                    if node.name != null_ptr() as *int8 {
                        let c0: int64 = ndb_byte_get(node.name, 0)
                        if c0 == 80 || c0 == 112 { node.op = 89 }  // PERCENT_RANK (P/p)
                    }
                }
                if node.name_len == 9 {
                    if node.name != null_ptr() as *int8 {
                        let c0: int64 = ndb_byte_get(node.name, 0)
                        if c0 == 67 || c0 == 99 { node.op = 90 }  // CUME_DIST (C/c, 9 chars)
                    }
                }
                if node.name_len == 9 {
                    if node.name != null_ptr() as *int8 {
                        let c0: int64 = ndb_byte_get(node.name, 0)
                        if c0 == 78 || c0 == 110 { node.op = 91 }  // NTH_VALUE (N/n)
                    }
                }
                // intern: For LAG/LEAD/FIRST_VALUE/LAST_VALUE, extract arg column
                // The arg is in node.left (parsed as first function argument)
                // For LAG/LEAD: optional offset (2nd arg) stored in int_val
                if node.op >= 84 {
                    if node.left != null_ptr() as *AstNode {
                        let argn: *AstNode = node.left
                        if argn.node_type == AST_EXPR_COLUMN {
                            node.join_table = argn.name
                            node.join_table_len = argn.name_len
                        }
                        // Check for offset argument (LAG(col, N) / LEAD(col, N))
                        node.int_val = 1  // default offset
                        if argn.next != null_ptr() as *AstNode {
                            let offset_arg: *AstNode = argn.next
                            if offset_arg.node_type == 201 {  // AST_EXPR_INT
                                node.int_val = offset_arg.int_val
                            }
                            // intern r2: unaire min in fn-arg-positie
                            // parset via de exponent-operand-ladder als
                            // BINARY(TK_OP_MINUS, null, INT) — de kale
                            // INT-tak hierboven zag hem nooit, zodat
                            // lag(v,-1) de default +1 hield (tekenspiegel-
                            // fout: NDB keek terug i.p.v. vooruit). Fold
                            // hier: offset = 0 - int_val van de operand.
                            if offset_arg.node_type == AST_EXPR_BINARY {
                                if offset_arg.op == TK_OP_MINUS {
                                    if offset_arg.left == null_ptr() as *AstNode {
                                        if offset_arg.right != null_ptr() as *AstNode {
                                            let o704r: *AstNode = offset_arg.right
                                            if o704r.node_type == 201 {
                                                node.int_val = 0 - o704r.int_val
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                // intern: ntile(N) / nth_value(col, N) — int-arg in int_val.
                // ntile: arg1 = N (geen kolom). nth_value: arg1 = kolom,
                // arg2 = N (zelfde next-keten-vorm als lag/lead).
                if node.op == 88 || node.op == 91 {
                    if node.left != null_ptr() as *AstNode {
                        let a652: *AstNode = node.left
                        if node.op == 88 {
                            if a652.node_type == 201 { node.int_val = a652.int_val }
                        } else {
                            if a652.next != null_ptr() as *AstNode {
                                let n652: *AstNode = a652.next
                                if n652.node_type == 201 { node.int_val = n652.int_val }
                            }
                        }
                    }
                }
                // Parse PARTITION BY / ORDER BY (same as aggregate OVER)
                let pt2: *SqlToken = sql_parser_peek(p)
                if pt2.token_type == TK_KEYWORD && pt2.keyword_id == KW_PARTITION {
                    sql_parser_advance(p)
                    sql_parser_match_kw(p, KW_BY)
                    let pc2: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    if pc2.node_type == AST_EXPR_COLUMN {
                        node.table_name = pc2.name
                        node.table_name_len = pc2.name_len
                    }
                    // intern: PARTITION BY <expressie> (x % 2, CASE..)
                    // viel STIL weg — alleen kolom-keys werden bewaard,
                    // expressie-keys verdwenen zonder fout → één globale
                    // partitie (stil-verkeerde data, ergste klasse).
                    // Twin van intern (ORDER BY expr). Fix: single-key
                    // expressie óók in de group_by-chain (intern-pad);
                    // executor substitueert via ndb1096_pval-seq.
                    if pc2.node_type != AST_EXPR_COLUMN {
                        pc2.int_val = 0
                        node.group_by = pc2
                    }
                    // intern: multi-key PARTITION BY op het aggregate-pad
                    // — chain-head in node.group_by (vrij op WINDOW-nodes).
                    let p2_1096_last: *AstNode = pc2
                    let p2_1096_n: int64 = 1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        if p2_1096_n >= 4 {
                            sql_parser_set_error(p, "intern: too many keys in PARTITION BY (max 4)")
                            return node
                        }
                        let p2_1096_k: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        if p2_1096_k.node_type != AST_EXPR_COLUMN {
                            sql_parser_set_error(p, "intern: multi-key PARTITION BY supports column keys")
                            return node
                        }
                        p2_1096_k.int_val = 0
                        sql_ast_set_next(p2_1096_last, p2_1096_k)
                        p2_1096_last = p2_1096_k
                        p2_1096_n = p2_1096_n + 1
                    }
                    if p2_1096_n > 1 {
                        node.group_by = pc2
                    }
                }
                let ot2: *SqlToken = sql_parser_peek(p)
                if ot2.token_type == TK_KEYWORD && ot2.keyword_id == KW_ORDER {
                    sql_parser_advance(p)
                    sql_parser_match_kw(p, KW_BY)
                    let oc2: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    if oc2.node_type == AST_EXPR_COLUMN {
                        node.sort_col_name = oc2.name
                        node.sort_col_name_len = oc2.name_len
                    } else {
                        // intern: window ORDER BY <expressie> (sum(x) e.d.)
                        // — bewaren voor per-groep evaluatie in de executor
                        // (having_expr is op WINDOW-nodes onbenut).
                        node.having_expr = oc2
                    }
                    node.num_order_by = 1
                    let dt2: *SqlToken = sql_parser_peek(p)
                    if dt2.token_type == TK_KEYWORD && dt2.keyword_id == KW_DESC {
                        node.sort_desc = 1
                        sql_parser_advance(p)
                    } else {
                        node.sort_desc = 0
                        // intern: consume optional ASC keyword
                        if dt2.token_type == TK_KEYWORD && dt2.keyword_id == KW_ASC {
                            sql_parser_advance(p)
                        }
                    }
                    // intern: multi-key window ORDER BY op het aggregate-pad
                    // — chain-head in having_expr (zelfde discriminator als
                    // pad 1: sort_col_name_len>0 ÉN having_expr!=null).
                    if oc2.node_type != AST_EXPR_COLUMN {
                        let nx2_1096: *SqlToken = sql_parser_peek(p)
                        if nx2_1096.token_type == TK_COMMA {
                            sql_parser_set_error(p, "intern: multi-key window ORDER BY supports column keys")
                            return node
                        }
                    }
                    // intern: first-key NULLS FIRST/LAST — alléén bij
                    // multi-key (comma volgt); single-key blijft luid.
                    let o2_nulls1: int64 = 0
                    let pn2_1096: *SqlToken = sql_parser_peek(p)
                    if pn2_1096.token_type == TK_IDENTIFIER && pn2_1096.text_len == 5 {
                        if sql_iequals_str(pn2_1096.text, "nulls", 5) == 1 {
                            let pv2_1096: *SqlToken = sql_parser_peek_n(p, 1)
                            let pc2_1096: *SqlToken = sql_parser_peek_n(p, 2)
                            if pc2_1096.token_type == TK_COMMA {
                                if pv2_1096.token_type == TK_IDENTIFIER && pv2_1096.text_len == 5 {
                                    if sql_iequals_str(pv2_1096.text, "first", 5) == 1 { o2_nulls1 = 1 }
                                }
                                if o2_nulls1 == 0 {
                                    if pv2_1096.token_type == TK_IDENTIFIER && pv2_1096.text_len == 4 {
                                        if sql_iequals_str(pv2_1096.text, "last", 4) == 1 { o2_nulls1 = 2 }
                                    }
                                }
                                if o2_nulls1 != 0 {
                                    sql_parser_advance(p)
                                    sql_parser_advance(p)
                                }
                            }
                        }
                    }
                    let o2_1096_last: *AstNode = oc2
                    let o2_1096_n: int64 = 1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        if o2_1096_n >= 4 {
                            sql_parser_set_error(p, "intern: too many keys in window ORDER BY (max 4)")
                            return node
                        }
                        let o2_1096_k: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        if o2_1096_k.node_type != AST_EXPR_COLUMN {
                            sql_parser_set_error(p, "intern: multi-key window ORDER BY supports column keys")
                            return node
                        }
                        let d2_1096: *SqlToken = sql_parser_peek(p)
                        let kd2_1096: int64 = 0
                        if d2_1096.token_type == TK_KEYWORD && d2_1096.keyword_id == KW_DESC {
                            kd2_1096 = 1
                            sql_parser_advance(p)
                        } else {
                            if d2_1096.token_type == TK_KEYWORD && d2_1096.keyword_id == KW_ASC {
                                sql_parser_advance(p)
                            }
                        }
                        // intern: optionele NULLS FIRST/LAST per key
                        let kn2_1096: int64 = 0
                        let nt2_1096: *SqlToken = sql_parser_peek(p)
                        if nt2_1096.token_type == TK_IDENTIFIER && nt2_1096.text_len == 5 {
                            if sql_iequals_str(nt2_1096.text, "nulls", 5) == 1 {
                                sql_parser_advance(p)
                                let nv2_1096: *SqlToken = sql_parser_peek(p)
                                if nv2_1096.token_type == TK_IDENTIFIER && nv2_1096.text_len == 5 {
                                    if sql_iequals_str(nv2_1096.text, "first", 5) == 1 { kn2_1096 = 1; sql_parser_advance(p) }
                                }
                                if kn2_1096 == 0 {
                                    if nv2_1096.token_type == TK_IDENTIFIER && nv2_1096.text_len == 4 {
                                        if sql_iequals_str(nv2_1096.text, "last", 4) == 1 { kn2_1096 = 2; sql_parser_advance(p) }
                                    }
                                }
                                if kn2_1096 == 0 {
                                    sql_parser_set_error(p, "intern: expected FIRST or LAST after NULLS in window ORDER BY")
                                    return node
                                }
                            }
                        }
                        o2_1096_k.int_val = kd2_1096 | (kn2_1096 << 8)
                        sql_ast_set_next(o2_1096_last, o2_1096_k)
                        o2_1096_last = o2_1096_k
                        o2_1096_n = o2_1096_n + 1
                    }
                    if o2_1096_n > 1 {
                        node.having_expr = oc2
                        // intern: first-key desc+nulls in de chain
                        oc2.int_val = node.sort_desc | (o2_nulls1 << 8)
                    }
                }
                // intern: frame-clausule op identifier-fn window-pad
                // (last_value/nth_value/lag/lead e.d.) — hier voorheen
                // volledig afwezig → elke frame-vorm 42601. Encoding
                // identiek aan het aggregate-pad (intern).
                let fu702i: int64 = noo702_frame_unit(p)
                if fu702i >= 0 {
                    sql_parser_advance(p)
                    let b702i: *SqlToken = sql_parser_peek(p)
                    if b702i.token_type == TK_KEYWORD && b702i.keyword_id == KW_BETWEEN {
                        sql_parser_advance(p)
                    }
                    // intern: heap-box i.p.v. &-out-param; codegen-hoist-box lekte per parse.
                    let pld702i: *int64 = noodle_alloc(8)
                    let lcode702i: int64 = noo645_bound_code(p, pld702i)
                    let ldir702i: int64 = pld702i[0]
                    noodle_free(pld702i as int64)
                    if lcode702i == 0 - 1 {
                        let lb702i: *SqlToken = sql_parser_peek(p)
                        if lb702i.token_type == TK_INTEGER {
                            let nv702i: int64 = lb702i.int_val
                            sql_parser_advance(p)
                            let rt702i: *SqlToken = sql_parser_peek(p)
                            if rt702i.token_type == TK_IDENTIFIER && rt702i.text_len == 9 {
                                if sql_iequals_str(rt702i.text, "preceding", 9) == 1 { ldir702i = 0; lcode702i = 3 + nv702i; sql_parser_advance(p) }
                                if sql_iequals_str(rt702i.text, "following", 9) == 1 { ldir702i = 1; lcode702i = 3 + nv702i; sql_parser_advance(p) }
                            }
                        }
                    }
                    let hcode702i: int64 = 1
                    let hdir702i: int64 = 2
                    let a702i: *SqlToken = sql_parser_peek(p)
                    if a702i.token_type == TK_KEYWORD && a702i.keyword_id == KW_AND {
                        sql_parser_advance(p)
                        // intern: heap-box i.p.v. &-out-param (per-parse lek).
                        let phd702i: *int64 = noodle_alloc(8)
                        hcode702i = noo645_bound_code(p, phd702i)
                        hdir702i = phd702i[0]
                        noodle_free(phd702i as int64)
                        if hcode702i == 0 - 1 {
                            let it702i: *SqlToken = sql_parser_peek(p)
                            if it702i.token_type == TK_INTEGER {
                                let hv702i: int64 = it702i.int_val
                                sql_parser_advance(p)
                                let rt2_702i: *SqlToken = sql_parser_peek(p)
                                if rt2_702i.token_type == TK_IDENTIFIER && rt2_702i.text_len == 9 {
                                    if sql_iequals_str(rt2_702i.text, "preceding", 9) == 1 { hdir702i = 0; hcode702i = 3 + hv702i; sql_parser_advance(p) }
                                    if sql_iequals_str(rt2_702i.text, "following", 9) == 1 { hdir702i = 1; hcode702i = 3 + hv702i; sql_parser_advance(p) }
                                }
                            }
                        }
                    }
                    let ex702i: int64 = noo702_eat_exclude(p)
                    if lcode702i < 0 || hcode702i < 0 || ex702i < 0 {
                        sql_parser_set_error(p, "intern: invalid frame bound")
                    } else {
                        node.gs_masks = lcode702i | (hcode702i << 8) | (fu702i << 16) | (ldir702i << 24) | (hdir702i << 25) | (ex702i << 27)
                        node.num_gsets = 1
                    }
                }
                sql_parser_match_tt(p, TK_RPAREN)
                return node
            }

            return node
        }
        // intern: typed date/time-literals — PG-grammar ConstTypname
        // Sconst: date '2026-08-31', timestamp '... 14:30:00',
        // timestamptz '...+02', time '14:30:00'. Geen keywords (columns
        // mogen date/time heten — intern-5 "type"-les): patroon =
        // IDENT <string-literal> op een primary-positie. Desugar naar
        // AST_EXPR_CAST met op = SQL_TYPE_DATE/TIMESTAMP/TIME en left =
        // STRING-node; de executor valideert + normaliseert de stamp
        // (22007/22008 bij ongeldig). "timestamp without time zone"
        // etc. (2 woorden vóór de string) matcht hier bewust NIET —
        // minimale PG-dekking, de korte namen zijn het standaard-idioom.
        if tok.token_type == TK_IDENTIFIER {
            // intern: multi-word typed literal — "timestamp with time
            // zone '...'" / "timestamp without time zone '...'" (PG
            // ConstTypename Sconst-vorm; sweep r326: 42601). Eén
            // look-ahead-scan: lengtes 9 (timestamp) of 4 (time) gevolgd
            // door with[out] time zone + STRING.
            if tok.text_len == 9 || tok.text_len == 4 {
                if tok.text != null_ptr() as *int8 {
                    let l849mw: int64 = 0
                    if tok.text_len == 9 {
                        if sql_iequals_str(tok.text, "timestamp", 9) == 1 { l849mw = 1 }
                    }
                    if tok.text_len == 4 {
                        if sql_iequals_str(tok.text, "time", 4) == 1 { l849mw = 2 }
                    }
                    if l849mw != 0 {
                        let w849: *SqlToken = sql_parser_peek_n(p, 1)
                        if w849.token_type == TK_IDENTIFIER || w849.token_type == TK_KEYWORD {
                            let w849_with: int64 = 0
                            if w849.text_len == 4 {
                                if sql_iequals_str(w849.text, "with", 4) == 1 { w849_with = 1 }
                            }
                            let w849_without: int64 = 0
                            if w849.text_len == 7 {
                                if sql_iequals_str(w849.text, "without", 7) == 1 { w849_without = 1 }
                            }
                            if w849_with == 1 || w849_without == 1 {
                                let t849: *SqlToken = sql_parser_peek_n(p, 2)
                                let z849: *SqlToken = sql_parser_peek_n(p, 3)
                                let s849: *SqlToken = sql_parser_peek_n(p, 4)
                                if t849.text_len == 4 && z849.text_len == 4 {
                                    if sql_iequals_str(t849.text, "time", 4) == 1
                                        && sql_iequals_str(z849.text, "zone", 4) == 1
                                        && s849.token_type == TK_STRING {
                                        sql_parser_advance(p)  // timestamp/time
                                        sql_parser_advance(p)  // with[out]
                                        sql_parser_advance(p)  // time
                                        sql_parser_advance(p)  // zone
                                        let lit849: *SqlToken = sql_parser_peek(p)
                                        let c849: *AstNode = sql_ast_alloc(AST_EXPR_CAST)
                                        // intern: E''-flag -> al gedecodeerd
                                        if lit849.keyword_id == KW_ESC_LITERAL_865 {
                                            c849.left = ndb865_alloc_esc_node(lit849.text, lit849.text_len)
                                        } else {
                                            c849.left = ndb_alloc_string_node(lit849.text, lit849.text_len)
                                        }
                                        // with -> timestamptz (18) voor
                                        // timestamp; time-with-zone -> time
                                        // (16; timetz-presentatie valt
                                        // buiten 849-scope). without -> 15/16.
                                        if l849mw == 1 {
                                            c849.op = SQL_TYPE_TIMESTAMP
                                            if w849_with == 1 { c849.op = SQL_TYPE_TIMESTAMPTZ }
                                        } else {
                                            c849.op = SQL_TYPE_TIME
                                        }
                                        sql_parser_advance(p)  // string
                                        return sql_parse_primary_postfix(p, c849)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if tok.text_len == 4 || tok.text_len == 9 || tok.text_len == 11 || tok.text_len == 2 {
                if tok.text != null_ptr() as *int8 {
                    let t569_next: *SqlToken = sql_parser_peek_n(p, 1)
                    if t569_next.token_type == TK_STRING {
                        let m569: int64 = 0
                        if tok.text_len == 4 {
                            if sql_iequals_str(tok.text, "date", 4) == 1 { m569 = SQL_TYPE_DATE }
                            if sql_iequals_str(tok.text, "time", 4) == 1 { m569 = SQL_TYPE_TIME }
                        }
                        if tok.text_len == 9 {
                            if sql_iequals_str(tok.text, "timestamp", 9) == 1 { m569 = SQL_TYPE_TIMESTAMP }
                        }
                        if tok.text_len == 2 {
                            // intern: 'ts'-afkorting (PG: ts '...' ==
                            // timestamp '...'). Sweep r317 gebruikt deze
                            // vorm in het AT TIME ZONE-bewijs.
                            if sql_iequals_str(tok.text, "ts", 2) == 1 { m569 = SQL_TYPE_TIMESTAMP }
                        }
                        if tok.text_len == 11 {
                            // intern: timestamptz-literal eigen type-code 18
                            // (was 15) — normalize mode 4 behoudt de tz-
                            // suffix; extract-epoch normaliseert correct.
                            if sql_iequals_str(tok.text, "timestamptz", 11) == 1 { m569 = SQL_TYPE_TIMESTAMPTZ }
                        }
                        if m569 != 0 {
                            sql_parser_advance(p)  // consume typenaam
                            let s569: *SqlToken = sql_parser_peek(p)
                            let c569: *AstNode = sql_ast_alloc(AST_EXPR_CAST)
                            // intern: E''-flag -> al gedecodeerd
                            if s569.keyword_id == KW_ESC_LITERAL_865 {
                                c569.left = ndb865_alloc_esc_node(s569.text, s569.text_len)
                            } else {
                                c569.left = ndb_alloc_string_node(s569.text, s569.text_len)
                            }
                            c569.op = m569
                            sql_parser_advance(p)  // consume string
                            // intern: postfix (::cast) op typed literal
                            // toestaan (date '...'::text ed.)
                            return sql_parse_primary_postfix(p, c569)
                        }
                    }
                }
            }
        }

        // intern: bare current_date / current_timestamp (zonder haakjes) —
        // PG SQL-standaard kolommen zonder FROM. Voorheen vielen ze door naar
        // de column-ref-branch (AST_EXPR_COLUMN) hieronder en evalueerden
        // FROM-loos STIL naar 0 (S-klasse: BI/ORM date-aritmetiek verkeerd).
        // Desugar naar een AST_EXPR_FUNCTION-node (zelfde patroon als intern
        // sqrt/cbrt): name = statische module-string, int_val = 0 args. De
        // executor heeft al een current_timestamp()-tak (intern-3/249);
        // current_date krijgt een eigen tak (ndb_today_stamp). Alleen de
        // BARE vorm (volgend token != "(") — de fn-vorm met haakjes bestaat
        // al en gaat door de generieke tak hieronder (current_date() is in
        // PG ongeldig, maar de generieke tak geeft dan gewoon 42883).
        // intern-codegen: peek MOET via lokale lets — inline
        // sql_parser_peek_n(p,1).token_type in de chain dropt de call.
        if tok.token_type == TK_IDENTIFIER {
            if tok.text_len == 12 || tok.text_len == 17 {
                if tok.text != null_ptr() as *int8 {
                    let n445_next: *SqlToken = sql_parser_peek_n(p, 1)
                    let n445_is_lparen: int64 = 0
                    if n445_next.token_type == TK_LPAREN { n445_is_lparen = 1 }
                    if n445_is_lparen == 0 {
                        let n445_match: int64 = 0
                        if tok.text_len == 12 {
                            if sql_iequals_str(tok.text, "current_date", 12) == 1 { n445_match = 1 }
                        }
                        if tok.text_len == 17 {
                            if sql_iequals_str(tok.text, "current_timestamp", 17) == 1 { n445_match = 2 }
                        }
                        if n445_match > 0 {
                            let fnode445: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                            if n445_match == 1 {
                                fnode445.name = _NDB445_CurrentDate_NAME
                                fnode445.name_len = 12
                            }
                            if n445_match == 2 {
                                fnode445.name = _NDB445_CurrentTimestamp_NAME
                                fnode445.name_len = 17
                            }
                            fnode445.left = null_ptr() as *AstNode
                            fnode445.int_val = 0
                            sql_parser_advance(p)
                            return fnode445
                        }
                    }
                }
            }
            // intern: rest van de bare klok-familie — localtime,
            // current_time, localtimestamp. Zelfde ziekte als pre-intern
            // current_date: zonder FROM vielen ze naar AST_EXPR_COLUMN en
            // evalueerden STIL naar 0 (sweep r280). Desugar naar een
            // AST_EXPR_FUNCTION met de statische naam-strings hierboven.
            // Ook hier geldt: alleen de BARE vorm (volgend token != "(");
            // de fn-vorm met haakjes (localtime(0), localtimestamp(2))
            // heeft een precision-argument en gaat NIET door deze tak —
            // die blijft 42883 zoals in PG voor niet-geregistreerde
            // signature-varianten (bewuste reporting-klasse-keuze, zie
            // ticket: voorkeur parse-baar renderen).
            if tok.text_len == 9 || tok.text_len == 12 || tok.text_len == 14 {
                if tok.text != null_ptr() as *int8 {
                    let n714_next: *SqlToken = sql_parser_peek_n(p, 1)
                    let n714_is_lparen: int64 = 0
                    if n714_next.token_type == TK_LPAREN { n714_is_lparen = 1 }
                    if n714_is_lparen == 0 {
                        let n714_name: *int8 = null_ptr() as *int8
                        let n714_nlen: int64 = 0
                        if tok.text_len == 9 {
                            if sql_iequals_str(tok.text, "localtime", 9) == 1 {
                                n714_name = _NDB714_Localtime_NAME
                                n714_nlen = 9
                            }
                        }
                        if tok.text_len == 12 {
                            if sql_iequals_str(tok.text, "current_time", 12) == 1 {
                                n714_name = _NDB714_CurrentTime_NAME
                                n714_nlen = 12
                            }
                        }
                        if tok.text_len == 14 {
                            if sql_iequals_str(tok.text, "localtimestamp", 14) == 1 {
                                n714_name = _NDB714_Localtimestamp_NAME
                                n714_nlen = 14
                            }
                        }
                        if n714_nlen > 0 {
                            let fnode714: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
                            fnode714.name = n714_name
                            fnode714.name_len = n714_nlen
                            fnode714.left = null_ptr() as *AstNode
                            fnode714.int_val = 0
                            sql_parser_advance(p)
                            return fnode714
                        }
                    }
                }
            }
        }

        // Column reference: identifier or identifier.identifier
        let node: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
        // Check for table.column
        if sql_parser_check_tt(p, TK_DOT) {
            sql_parser_advance(p)  // dot
            node.table_name = node.name
            node.table_name_len = node.name_len
            let col_tok: *SqlToken = sql_parser_peek(p)
            if col_tok.token_type == TK_STAR {
                // table.* -- treat as star with table prefix
                node.node_type = AST_EXPR_STAR
                sql_parser_advance(p)
                return node
            }
            if col_tok.token_type == TK_IDENTIFIER
                || (col_tok.token_type == TK_KEYWORD && col_tok.keyword_id == KW_TYPE) {
                node.name = col_tok.text
                node.name_len = col_tok.text_len
                sql_parser_advance(p)
                // intern: drieledige kolomref schema.tabel.kolom — het
                // middelste deel schuift door naar table_name, het laatste
                // deel is de kolom (public.moves.id -> moves.id).
                if sql_parser_check_tt(p, TK_DOT) {
                    let nx3: *SqlToken = sql_parser_peek_n(p, 1)
                    if nx3.token_type == TK_IDENTIFIER {
                        sql_parser_advance(p)  // tweede '.'
                        node.table_name = node.name
                        node.table_name_len = node.name_len
                        let c3: *SqlToken = sql_parser_peek(p)
                        node.name = c3.text
                        node.name_len = c3.text_len
                        sql_parser_advance(p)
                    }
                }
            }
        }
        // intern: postfix array-subscript op een kolom-ref —
        // x[1] / t.arr[2] / x[1:2] (ticket T3: derived-tabel-kolom met
        // inline array). Voorheen strandde '[' als trailing token
        // (42601). Chain-generator pakt int/expr-index en slices;
        // ::casts erna lopen via de normale postfix-return hieronder.
        return noo1104_parse_subscript_chain(p, node)
    }

    // Some keywords can be aggregate functions
    if tok.token_type == TK_KEYWORD {
        if tok.keyword_id == KW_COUNT || tok.keyword_id == KW_MAX ||
           tok.keyword_id == KW_MIN || tok.keyword_id == KW_SUM ||
           tok.keyword_id == KW_AVG ||
           tok.keyword_id == KW_ROW_NUMBER
           // intern: hypothese-vormen (rank nu KW_HYP_RANK)
           || tok.keyword_id == KW_HYP_RANK || tok.keyword_id == KW_HYP_DENSE_RANK
           || tok.keyword_id == KW_HYP_PERCENT_RANK || tok.keyword_id == KW_HYP_CUME_DIST ||
           tok.keyword_id == KW_STDDEV || tok.keyword_id == KW_VARIANCE ||
           tok.keyword_id == KW_STDDEV_POP || tok.keyword_id == KW_VAR_POP ||
           tok.keyword_id == KW_STDDEV_SAMP || tok.keyword_id == KW_VAR_SAMP ||
           tok.keyword_id == KW_BOOL_AND || tok.keyword_id == KW_BOOL_OR ||
           tok.keyword_id == KW_EVERY || tok.keyword_id == KW_STRING_AGG ||
           tok.keyword_id == KW_ARRAY_AGG ||
           tok.keyword_id == KW_JSON_AGG ||
           tok.keyword_id == KW_JSONB_AGG ||  // intern
           tok.keyword_id == KW_PERCENTILE_CONT || tok.keyword_id == KW_PERCENTILE_DISC ||
           tok.keyword_id == KW_CORR || tok.keyword_id == KW_COVAR_SAMP ||
           tok.keyword_id == KW_COVAR_POP || tok.keyword_id == KW_REGR_SLOPE ||
           tok.keyword_id == KW_REGR_INTERCEPT || tok.keyword_id == KW_REGR_COUNT ||
           tok.keyword_id == KW_REGR_R2 ||
           tok.keyword_id == KW_REGR_AVGX || tok.keyword_id == KW_REGR_AVGY ||
           tok.keyword_id == KW_REGR_SXX || tok.keyword_id == KW_REGR_SYY ||
           tok.keyword_id == KW_REGR_SXY ||
           tok.keyword_id == KW_MODE {
            let func_kw: int64 = tok.keyword_id
            let node: *AstNode = sql_ast_alloc(AST_EXPR_FUNCTION)
            node.op = func_kw  // store which aggregate
            sql_parser_advance(p)
            sql_parser_match_tt(p, TK_LPAREN)
            // intern: DISTINCT/ALL-quantifier binnen het aggregaat:
            // count(DISTINCT x) / sum(DISTINCT x) / count(ALL x). PG-semantiek:
            // ALL = de default (geen dedup) — parser consumeert alleen het
            // keyword; DISTINCT zet node.is_distinct=1 (veld bestaat al voor
            // SELECT-DISTINCT, per-node geïnitialiseerd in sql_ast_alloc).
            // De executor leest het veld in exec_agg_expr_val /
            // exec_group_expr_value (dedup) en de colcache-fastpath bailt
            // erop (fa_ok=0) — count(DISTINCT) is daar niet geïmplementeerd.
            let nq_tok: *SqlToken = sql_parser_peek(p)
            if nq_tok.token_type == TK_KEYWORD && nq_tok.keyword_id == KW_DISTINCT {
                sql_parser_advance(p)  // consume DISTINCT
                node.is_distinct = 1
                // PG: count(DISTINCT *) is een syntax error — geen stille
                // count(*)-acceptatie (ORM's genereren dit niet, maar de
                // pariteit hoort luid te zijn i.p.v. stil).
                let nq_star: *SqlToken = sql_parser_peek(p)
                if nq_star.token_type == TK_STAR {
                    sql_parser_set_error(p, "intern: DISTINCT requires an argument, not *")
                    return node
                }
            } else {
                if nq_tok.token_type == TK_KEYWORD && nq_tok.keyword_id == KW_ALL {
                    sql_parser_advance(p)  // consume ALL (no-op semantisch)
                    let nq_star2: *SqlToken = sql_parser_peek(p)
                    if nq_star2.token_type == TK_STAR {
                        sql_parser_set_error(p, "intern: ALL requires an argument, not *")
                        return node
                    }
                }
            }
            // intern: mode() neemt géén direct argument (PG 42883 bij
            // mode(x)) — MOET vóór de generieke arg-parse staan, want die
            // consumeert het token al in node.left waarna RPAREN-check
            // (oorspronkelijke plaatsing) altijd groen was.
            if func_kw == KW_MODE {
                if sql_parser_check_tt(p, TK_RPAREN) == 0 {
                    sql_parser_set_error(p, "intern: mode() neemt geen direct argument (gebruik mode() WITHIN GROUP (ORDER BY x))")
                    return node
                }
            }
            if sql_parser_check_tt(p, TK_RPAREN) == 0 {
                let arg: *AstNode = sql_parse_expr(p)
                if p.error != 0 { return node }
                node.left = arg
                // intern: Store arg column name in table_name (reliable field after copy)
                if arg.node_type == AST_EXPR_COLUMN {
                    node.table_name = arg.name
                    node.table_name_len = arg.name_len
                }
                // intern: string_agg 2e arg (deler) via de next-chain —
                // zelfde vorm als substring/position (intern/252): de
                // executor leest hem via ndb_get_next(node.left).
                if func_kw == KW_STRING_AGG {
                    if sql_parser_check_tt(p, TK_COMMA) == 1 {
                        sql_parser_advance(p)  // consume comma
                        let delim551: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        sql_ast_set_next(arg, delim551)
                    } else {
                        // PG: string_agg(expr) zonder deler bestaat niet
                        // (42501-klasse); luid afwijzen i.p.v. stil door.
                        sql_parser_set_error(p, "intern: string_agg requires a separator argument")
                        return node
                    }
                }
                // intern: bivariate statistische aggregates nemen exact
                // twee argumenten (Y, X) — PG float.c float8_regr_accum
                // (regr_* Y-then-X volgorde, corr/covar idem). X via de
                // next-chain (zelfde vorm als string_agg-deler/substring).
                if func_kw == KW_CORR || func_kw == KW_COVAR_SAMP
                    || func_kw == KW_COVAR_POP || func_kw == KW_REGR_SLOPE
                    || func_kw == KW_REGR_INTERCEPT || func_kw == KW_REGR_COUNT
                    || func_kw == KW_REGR_R2
                    || func_kw == KW_REGR_AVGX || func_kw == KW_REGR_AVGY
                    || func_kw == KW_REGR_SXX || func_kw == KW_REGR_SYY
                    || func_kw == KW_REGR_SXY {
                    if sql_parser_check_tt(p, TK_COMMA) == 1 {
                        sql_parser_advance(p)  // consume comma
                        let xarg882: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        sql_ast_set_next(arg, xarg882)
                    } else {
                        // PG: corr(y) alleen = 42883-wachtvorm; luid.
                        sql_parser_set_error(p, "intern: bivariate aggregate requires two arguments")
                        return node
                    }
                }
                // intern: generieke multi-arg-staart. PG's grammatica
                // accepteert een algemene arg-lijst in élke aggregaat-
                // vorm; de fout (42883 "function count(integer, text)
                // does not exist") komt pas bij resolutie in de executor.
                // Voorheen ketende alléén string_agg (intern) en de
                // corr-familie (intern) hun 2e arg; elke andere comma-
                // vorm viel stil naar 42601 parse-error. Extra args gaan
                // in dezelfde next-chain (idioom intern/882); de
                // executor-guard (ndb700_arity_ok) markeert illegale
                // arity via het intern/738-kanaal.
                // Gate 1: ordered-set aggregates (percentile/mode) hebben
                // hieronder hun eigen direct-arg-tak — onaangetast laten.
                // Gate 1b: keyword-window-familie (row_number, intern
                // hypothese-vormen) evalueert via het p314-window-pad
                // zónder executor-arity-guard — comma-vormen hier luid
                // houden (42601) i.p.v. stil-waarden (restant: eigen
                // ticket zodra window-arity-resolutie aangaat).
                if func_kw != KW_PERCENTILE_CONT && func_kw != KW_PERCENTILE_DISC
                    && func_kw != KW_MODE
                    && func_kw != KW_ROW_NUMBER
                    && func_kw != KW_HYP_RANK && func_kw != KW_HYP_DENSE_RANK
                    && func_kw != KW_HYP_PERCENT_RANK && func_kw != KW_HYP_CUME_DIST {
                    // Gate 2: count(*, x) is in PG een syntax error op de
                    // comma (42601) — luid afwijzen i.p.v. stil door.
                    if arg.node_type == AST_EXPR_STAR {
                        if sql_parser_check_tt(p, TK_COMMA) == 1 {
                            sql_parser_set_error(p, "intern: * argument takes no additional arguments")
                            return node
                        }
                    }
                    if sql_parser_check_tt(p, TK_COMMA) == 1 {
                        // staart van de bestaande keten zoeken (arg /
                        // string_agg-deler / corr-X — allen next-chain
                        // vanaf node.left)
                        let tail700: *AstNode = node.left
                        while tail700 != null_ptr() && ndb_get_next(tail700) != null_ptr() {
                            tail700 = ndb_get_next(tail700)
                        }
                        let more700: int64 = 1
                        while more700 == 1 {
                            sql_parser_advance(p)  // consume comma
                            let extra700: *AstNode = sql_parse_expr(p)
                            if p.error != 0 { return node }
                            if tail700 == null_ptr() {
                                node.left = extra700
                            } else {
                                sql_ast_set_next(tail700, extra700)
                            }
                            tail700 = extra700
                            if sql_parser_check_tt(p, TK_COMMA) == 0 { more700 = 0 }
                        }
                    }
                }
            }
            // intern: percentile_cont/percentile_disc direct-arg.
            // percentile_cont(0.5): REAL-literal-fractie -> int_val=0,
            // real_val=fractie. percentile_cont(ARRAY[0.25,0.5]):
            // fracties in case_thens-arena-array (f64-bits slots),
            // num_case_pairs=aantal, int_val=1 markeert array-vorm.
            // ARRAY is hier géén keyword — het woord 'array' vóór [ is
            // alleen weglatings-syntaxis (PG: ARRAY[...] constructor).
            if func_kw == KW_PERCENTILE_CONT || func_kw == KW_PERCENTILE_DISC {
                // intern: door de generieke ARRAY[...]-primary (r263
                // ?| array[...]-support) komt node.left nu als
                // AST_EXPR_ARRAY-knoop binnen in plaats van een kale
                // kolomref 'array' + losse '['. Herleid die knoop naar
                // de intern fractie-slot-array.
                let did_arr656: int64 = 0
                if node.left != null_ptr() && node.left.node_type == AST_EXPR_ARRAY {
                    let arrn593: *AstNode = node.left
                    node.int_val = 1
                    node.case_thens = ndb_arena_alloc(16 * sizeof(int64)) as *AstNode
                    node.num_case_pairs = 0
                    let el593: *AstNode = arrn593.left
                    while el593 != null_ptr() {
                        let fb593: int64 = 0
                        if el593.node_type == AST_EXPR_REAL {
                            fb593 = el593.real_val
                        } else {
                            if el593.node_type == AST_EXPR_INTEGER {
                                fb593 = ndb_i64_to_f64(el593.int_val)
                            } else {
                                sql_parser_set_error(p, "intern: percentile fractie moet een numerieke literal zijn")
                                return node
                            }
                        }
                        ndb593_flat_set(node.case_thens as *int64, node.num_case_pairs, fb593)
                        node.num_case_pairs = node.num_case_pairs + 1
                        el593 = ndb_get_next(el593)
                    }
                    if node.num_case_pairs == 0 {
                        sql_parser_set_error(p, "intern: percentile vereist een fractie-argument")
                        return node
                    }
                    node.left = null_ptr()
                    did_arr656 = 1
                    // GEEN return: val door naar de WITHIN GROUP/FILTER/OVER-
                    // clauses hieronder. did_arr656=1 slaat de legacy
                    // single-fractie-validatie hieronder over (die eist
                    // node.left != null en zou anders vals errorren).
                }
                let lb593: *SqlToken = sql_parser_peek(p)
                if did_arr656 == 0 && lb593.token_type == TK_LBRACKET {
                    // ARRAY[f1, f2, ...]-vorm: de generieke arg-parse heeft
                    // het woord 'array' al als kolomref in node.left gezet
                    // (onschuldig — percentile evalueert join_on, zie
                    // executor; left wordt hieronder toch ge-nulled).
                    sql_parser_advance(p)  // consume [
                    node.int_val = 1  // array-vorm
                    node.case_thens = ndb_arena_alloc(16 * sizeof(int64)) as *AstNode
                    node.num_case_pairs = 0
                    let more593: int64 = 1
                    while more593 == 1 {
                        let fe593: *AstNode = sql_parse_additive(p)
                        if p.error != 0 { return node }
                        // fractie vastleggen als f64-bits slot
                        let fbits593: int64 = 0
                        if fe593.node_type == AST_EXPR_REAL {
                            fbits593 = fe593.real_val
                        } else {
                            if fe593.node_type == AST_EXPR_INTEGER {
                                fbits593 = ndb_i64_to_f64(fe593.int_val)
                            } else {
                                sql_parser_set_error(p, "intern: percentile fractie moet een numerieke literal zijn")
                                return node
                            }
                        }
                        ndb593_flat_set(node.case_thens as *int64, node.num_case_pairs, fbits593)
                        node.num_case_pairs = node.num_case_pairs + 1
                        let cm593: *SqlToken = sql_parser_peek(p)
                        if cm593.token_type == TK_COMMA {
                            sql_parser_advance(p)
                        } else {
                            more593 = 0
                        }
                    }
                    if sql_parser_match_tt(p, TK_RBRACKET) == 0 {
                        sql_parser_set_error(p, "intern: expected ] in percentile fractie-array")
                        return node
                    }
                    node.left = null_ptr()
                } else if did_arr656 == 0 {
                    // enkele fractie: de generieke arg-parse hierboven heeft
                    // het literal al in node.left geparseerd (check_tt
                    // RPAREN==0 -> arg-pad). Alleen valideren + overnemen.
                    node.int_val = 0
                    if node.left != null_ptr() {
                        if node.left.node_type == AST_EXPR_REAL {
                            node.real_val = node.left.real_val
                        } else {
                            if node.left.node_type == AST_EXPR_INTEGER {
                                node.real_val = ndb_i64_to_f64(node.left.int_val)
                            } else {
                                sql_parser_set_error(p, "intern: percentile fractie moet een numerieke literal zijn")
                                return node
                            }
                        }
                        node.left = null_ptr()
                    } else {
                        sql_parser_set_error(p, "intern: percentile vereist een fractie-argument")
                        return node
                    }
                }
            }
            // intern: ORDER BY binnen het aggregaat (string_agg(x, ','
            // ORDER BY y [ASC|DESC])). PG-grammatica: staat vóór de
            // sluitende RPAREN, ná de laatste arg. Ondersteuning: 1
            // sort-key kolom; key in node.sort_col_name, richting in
            // node.sort_desc. Expressie-keys vallen luid af (PG-pariteit
            // i.p.v. stil rij-volgorde-gedrag).
            // intern: array_agg(x ORDER BY y) — zelfde clausule-vorm,
            // zelfde velden (sort_col_name/sort_desc; executor sorteert
            // aa_vals via de string_agg-insertion-sort-machine).
            // intern: json_agg/jsonb_agg delen dezelfde ORDER BY-clausule
            if func_kw == KW_STRING_AGG || func_kw == KW_ARRAY_AGG
                || func_kw == KW_JSON_AGG || func_kw == KW_JSONB_AGG {
                let ob551_tok: *SqlToken = sql_parser_peek(p)
                if ob551_tok.token_type == TK_KEYWORD && ob551_tok.keyword_id == KW_ORDER {
                    sql_parser_advance(p)  // consume ORDER
                    if sql_parser_match_kw(p, KW_BY) == 0 {
                        sql_parser_set_error(p, "intern: expected BY after ORDER in aggregate")
                        return node
                    }
                    let obk551: *AstNode = sql_parse_additive(p)
                    if p.error != 0 { return node }
                    if obk551.node_type == AST_EXPR_COLUMN {
                        node.sort_col_name = obk551.name
                        node.sort_col_name_len = obk551.name_len
                        node.num_order_by = 1
                        let obd551: *SqlToken = sql_parser_peek(p)
                        if obd551.token_type == TK_KEYWORD && obd551.keyword_id == KW_DESC {
                            node.sort_desc = 1
                            sql_parser_advance(p)
                        } else {
                            node.sort_desc = 0
                            if obd551.token_type == TK_KEYWORD && obd551.keyword_id == KW_ASC {
                                sql_parser_advance(p)
                            }
                        }
                    } else {
                        sql_parser_set_error(p, "intern: ORDER BY in aggregate supports a single column key")
                        return node
                    }
                }
            }
            sql_parser_match_tt(p, TK_RPAREN)

            // intern: WITHIN GROUP (ORDER BY <expr> [ASC|DESC]) —
            // ordered-set aggregate clausule (percentile_cont/disc, mode).
            // PG-grammatica: staat ná de afsluitende RPAREN van de direct-
            // args, vóór FILTER/OVER. De sort-EXPRESSIE komt in node.join_on
            // (vrij op AST_EXPR_FUNCTION: geen enkele bestaande FUNCTION-
            // lezer raakt join_on aan — op FUNCTION-nodes is het ongebruikt,
            // window-noden hergebruiken join_table/table_name, niet join_on),
            // richting in node.sort_desc (bestaand veld, specifiek voor
            // aggregate/window sortering), en de ordered-set-markering in
            // node.num_order_by=2 (0/1 zijn SELECT-order-count waarden die
            // op FUNCTION-nodes nooit gelezen worden; ndb_ast_copy kopieert
            // de velden trouw).
            let wg593: *SqlToken = sql_parser_peek(p)
            if wg593.token_type == TK_KEYWORD && wg593.keyword_id == KW_WITHIN {
                sql_parser_advance(p)  // consume WITHIN
                if sql_parser_match_kw(p, KW_GROUP) == 0 {
                    sql_parser_set_error(p, "intern: expected GROUP after WITHIN")
                    return node
                }
                sql_parser_match_tt(p, TK_LPAREN)
                if sql_parser_match_kw(p, KW_ORDER) == 0 {
                    sql_parser_set_error(p, "intern: expected ORDER BY in WITHIN GROUP")
                    return node
                }
                if sql_parser_match_kw(p, KW_BY) == 0 {
                    sql_parser_set_error(p, "intern: expected BY after ORDER in WITHIN GROUP")
                    return node
                }
                let wge593: *AstNode = sql_parse_additive(p)
                if p.error != 0 { return node }
                node.join_on = wge593
                node.num_order_by = 2
                let wgd593: *SqlToken = sql_parser_peek(p)
                node.sort_desc = 0
                if wgd593.token_type == TK_KEYWORD && wgd593.keyword_id == KW_DESC {
                    node.sort_desc = 1
                    sql_parser_advance(p)
                } else {
                    if wgd593.token_type == TK_KEYWORD && wgd593.keyword_id == KW_ASC {
                        sql_parser_advance(p)
                    }
                }
                sql_parser_match_tt(p, TK_RPAREN)
            }
            // percentile/mode zonder WITHIN GROUP = 42883 in PG — luid
            // afwijzen i.p.v. stil doorvallen naar per-rij evaluatie.
            if func_kw == KW_PERCENTILE_CONT || func_kw == KW_PERCENTILE_DISC || func_kw == KW_MODE {
                if node.num_order_by != 2 {
                    sql_parser_set_error(p, "intern: ordered-set aggregate vereist WITHIN GROUP (ORDER BY ...)")
                    return node
                }
            }
            // intern: hypothese-vormen rank(x)/dense_rank(x)/
            // percent_rank(x)/cume_dist(x) WITHIN GROUP (ORDER BY k).
            // Direct-arg = hypothese-expressie; opslag in node.having_expr
            // (vrij expressie-slot op AST_EXPR_FUNCTION: right=FILTER
            // intern, join_on=WITHIN GROUP sort-expr intern; alleen
            // WINDOW-nodes lezen having_expr, die zijn pas NA deze
            // clausule gevormd).
            if func_kw == KW_HYP_RANK || func_kw == KW_HYP_DENSE_RANK
                || func_kw == KW_HYP_PERCENT_RANK || func_kw == KW_HYP_CUME_DIST {
                if node.num_order_by != 2 {
                    // PG 42809: WITHIN GROUP is required. Uitzondering:
                    // kale rank() OVER (...) = legale window-vorm; die
                    // valt door naar de OVER-clausule hieronder.
                    let nx910: *SqlToken = sql_parser_peek(p)
                    let iso910: int64 = 0
                    if nx910.token_type == TK_KEYWORD && nx910.keyword_id == KW_OVER {
                        if node.left == null_ptr() { iso910 = 1 }
                    }
                    if iso910 == 0 {
                        sql_parser_set_error(p, "intern: WITHIN GROUP is required for ordered-set aggregate")
                        return node
                    }
                } else {
                    if node.left == null_ptr() {
                        // PG 42883-klasse: hypothese ontbreekt
                        sql_parser_set_error(p, "intern: ordered-set hypothesis requires an argument")
                        return node
                    }
                    // WG + OVER is illegaal (PG 42801-klasse)
                    let ov910: *SqlToken = sql_parser_peek(p)
                    if ov910.token_type == TK_KEYWORD && ov910.keyword_id == KW_OVER {
                        sql_parser_set_error(p, "intern: WITHIN GROUP aggregate cannot use OVER")
                        return node
                    }
                    node.having_expr = node.left
                    node.left = null_ptr()
                }
            }

            // intern: agg FILTER (WHERE <cond>) — SQL:2003. Moet vóór de
            // OVER-check: count(*) FILTER (WHERE ..) OVER () is (zeldzaam
            // maar) legale nestingsvolgorde in PG. De filter-conditie staat
            // op node.right (vrij op AST_EXPR_FUNCTION: left=arg, name/
            // table_name=agg-naam/arg-naam, right wordt door géén enkele
            // bestaande FUNCTION-lezer aangeraakt — ndb_expr_struct_eq
            // vergelijkt right pas na deze fix). Bug #46-discipline: vlakke
            // sequentiële ifs, geen nesting.
            let fpek: *SqlToken = sql_parser_peek(p)
            if fpek.token_type == TK_KEYWORD && fpek.keyword_id == KW_FILTER {
                sql_parser_advance(p)  // consume FILTER
                sql_parser_match_tt(p, TK_LPAREN)
                sql_parser_match_kw(p, KW_WHERE)
                let fcond: *AstNode = sql_parse_expr(p)
                if p.error != 0 { return node }
                node.right = fcond
                sql_parser_match_tt(p, TK_RPAREN)
            }

            // intern: Check for OVER clause (window function)
            let peek_kw: *SqlToken = sql_parser_peek(p)
            if peek_kw.token_type == TK_KEYWORD && peek_kw.keyword_id == KW_OVER {
                // intern: gap-aggregaten bestaan niet als window-fn in
                // PG's functiecatalogus in de oracle-set — luid afwijzen
                // (PG 42801-klasse: "function ... is not a window
                // function") i.p.v. stil omzetten naar een window-node
                // die de executor dan onbekend laat.
                if ndb551_parser_is_gap_kw(func_kw) == 1 {
                    sql_parser_set_error(p, "intern: aggregate is not a window function")
                    return node
                }
                sql_parser_advance(p)  // consume OVER
                // intern: keyword-hypothese-fns in window-vorm ->
                // canonieke window-opcodes (82=rank, 83=dense_rank,
                // 89=percent_rank, 90=cume_dist).
                if func_kw == KW_HYP_RANK { node.op = 82 }
                if func_kw == KW_HYP_DENSE_RANK { node.op = 83 }
                if func_kw == KW_HYP_PERCENT_RANK { node.op = 89 }
                if func_kw == KW_HYP_CUME_DIST { node.op = 90 }
                // intern: OVER <naam> — named window-ref (WINDOW w AS ...).
                // p27: de executor leest de KOPËN in col_children (de kopie
                // wordt vóór de WINDOW-clausule gemaakt) — apply hier op het
                // origineel gaat verloren. Marker-only: naam in table_name
                // (veld 16) + num_gsets = -1; na de clausule resolven we de
                // gemarkeerde kopieën.
                let ow654: *SqlToken = sql_parser_peek(p)
                if ow654.token_type == TK_IDENTIFIER {
                    let wname654: *int8 = ow654.text
                    let wlen654: int64 = ow654.text_len
                    sql_parser_advance(p)
                    node.node_type = AST_EXPR_WINDOW
                    if node.table_name_len > 0 {
                        node.join_table = node.table_name
                        node.join_table_len = node.table_name_len
                    }
                    node.table_name = wname654
                    node.table_name_len = wlen654
                    node.num_gsets = 0 - 1
                    return node
                }
                sql_parser_match_tt(p, TK_LPAREN)

                // Convert to window function node
                node.node_type = AST_EXPR_WINDOW

                // intern D1: het arg staat (sinds intern) in table_name.
                // De executor leest table_name als PARTITIE-kolom zodra
                // table_name_len > 0 — bij OVER () ZONDER PARTITION BY
                // werd het arg dus als partitie gelezen: elke rij met een
                // unieke arg-waarde werd z'n eigen partitie en sum/avg/
                // min/count OVER () gaven de RIJ-waarde terug (stil
                // verkeerd, sweep r42 D1). Schuif het arg nu ALTIJD naar
                // join_table (waar ndb_resolve_arg_col het eerste zoekt)
                // zodat table_name uitsluitend "partitiekolom" betekent.
                if node.table_name_len > 0 {
                    node.join_table = node.table_name
                    node.join_table_len = node.table_name_len
                    node.table_name = null_ptr()
                    node.table_name_len = 0
                }

                // Parse optional PARTITION BY
                let part_tok: *SqlToken = sql_parser_peek(p)
                if part_tok.token_type == TK_KEYWORD && part_tok.keyword_id == KW_PARTITION {
                    // (arg staat nu in join_table — overschrijven van
                    // table_name door de partitiekolom is veilig)
                    sql_parser_advance(p)  // consume PARTITION
                    sql_parser_match_kw(p, KW_BY)
                    let part_col: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    if part_col.node_type == AST_EXPR_COLUMN {
                        node.table_name = part_col.name
                        node.table_name_len = part_col.name_len
                    }
                    // intern: PARTITION BY <expressie> — zelfde stil-weg-
                    // val als het aggregate-pad; single-key expressie in de
                    // group_by-chain (intern-voertuig, ndb1096_pval-seq).
                    if part_col.node_type != AST_EXPR_COLUMN {
                        part_col.int_val = 0
                        node.group_by = part_col
                    }
                    // intern: multi-key PARTITION BY (a, b, ...) —
                    // chain-head in node.group_by (ongeacht key-type;
                    // group_by is op WINDOW-expr-nodes onbenut: alle
                    // lezers zitten op SELECT-nodes). Eerste key blijft
                    // óók in table_name (legacy single-key pad).
                    let p1096_last: *AstNode = part_col
                    let p1096_n: int64 = 1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        if p1096_n >= 4 {
                            sql_parser_set_error(p, "intern: too many keys in PARTITION BY (max 4)")
                            return node
                        }
                        let p1096_k: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        if p1096_k.node_type != AST_EXPR_COLUMN {
                            sql_parser_set_error(p, "intern: multi-key PARTITION BY supports column keys")
                            return node
                        }
                        p1096_k.int_val = 0
                        sql_ast_set_next(p1096_last, p1096_k)
                        p1096_last = p1096_k
                        p1096_n = p1096_n + 1
                    }
                    if p1096_n > 1 {
                        node.group_by = part_col
                    }
                }

                // Parse optional ORDER BY
                let order_tok: *SqlToken = sql_parser_peek(p)
                if order_tok.token_type == TK_KEYWORD && order_tok.keyword_id == KW_ORDER {
                    sql_parser_advance(p)
                    sql_parser_match_kw(p, KW_BY)
                    let order_col: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    if order_col.node_type == AST_EXPR_COLUMN {
                        node.sort_col_name = order_col.name
                        node.sort_col_name_len = order_col.name_len
                    } else {
                        // intern: window ORDER BY <expressie> — bewaren
                        // voor per-groep evaluatie (having_expr-slot is op
                        // WINDOW-nodes onbenut).
                        node.having_expr = order_col
                    }
                    node.num_order_by = 1
                    let dir_tok2: *SqlToken = sql_parser_peek(p)
                    if dir_tok2.token_type == TK_KEYWORD && dir_tok2.keyword_id == KW_DESC {
                        node.sort_desc = 1
                        sql_parser_advance(p)
                    } else {
                        node.sort_desc = 0
                        // intern: consume optional ASC keyword
                        if dir_tok2.token_type == TK_KEYWORD && dir_tok2.keyword_id == KW_ASC {
                            sql_parser_advance(p)
                        }
                    }
                    // intern: multi-key window ORDER BY (k1 [ASC|DESC],
                    // k2 ...). Alle keys moeten kolommen zijn (v1); eerste
                    // key blijft óók in sort_col_name/sort_desc (legacy
                    // single-key pad) én chain-head in having_expr.
                    // Executor-discriminator: sort_col_name_len>0 ÉN
                    // having_expr!=null = multi-chain (single-expr-key
                    // intern: sort_col_name_len==0; single-col:
                    // having_expr==null).
                    if order_col.node_type != AST_EXPR_COLUMN {
                        let nx1096: *SqlToken = sql_parser_peek(p)
                        if nx1096.token_type == TK_COMMA {
                            sql_parser_set_error(p, "intern: multi-key window ORDER BY supports column keys")
                            return node
                        }
                    }
                    // intern: first-key NULLS FIRST/LAST — alléén bij
                    // multi-key (comma volgt); single-key blijft luid.
                    let o1096_nulls1: int64 = 0
                    let pn1096: *SqlToken = sql_parser_peek(p)
                    if pn1096.token_type == TK_IDENTIFIER && pn1096.text_len == 5 {
                        if sql_iequals_str(pn1096.text, "nulls", 5) == 1 {
                            let pv1096: *SqlToken = sql_parser_peek_n(p, 1)
                            let pc1096: *SqlToken = sql_parser_peek_n(p, 2)
                            if pc1096.token_type == TK_COMMA {
                                if pv1096.token_type == TK_IDENTIFIER && pv1096.text_len == 5 {
                                    if sql_iequals_str(pv1096.text, "first", 5) == 1 { o1096_nulls1 = 1 }
                                }
                                if o1096_nulls1 == 0 {
                                    if pv1096.token_type == TK_IDENTIFIER && pv1096.text_len == 4 {
                                        if sql_iequals_str(pv1096.text, "last", 4) == 1 { o1096_nulls1 = 2 }
                                    }
                                }
                                if o1096_nulls1 != 0 {
                                    sql_parser_advance(p)
                                    sql_parser_advance(p)
                                }
                            }
                        }
                    }
                    let o1096_last: *AstNode = order_col
                    let o1096_n: int64 = 1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        if o1096_n >= 4 {
                            sql_parser_set_error(p, "intern: too many keys in window ORDER BY (max 4)")
                            return node
                        }
                        let o1096_k: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        if o1096_k.node_type != AST_EXPR_COLUMN {
                            sql_parser_set_error(p, "intern: multi-key window ORDER BY supports column keys")
                            return node
                        }
                        let d1096: *SqlToken = sql_parser_peek(p)
                        let kd1096: int64 = 0
                        if d1096.token_type == TK_KEYWORD && d1096.keyword_id == KW_DESC {
                            kd1096 = 1
                            sql_parser_advance(p)
                        } else {
                            if d1096.token_type == TK_KEYWORD && d1096.keyword_id == KW_ASC {
                                sql_parser_advance(p)
                            }
                        }
                        // intern: optionele NULLS FIRST/LAST per key
                        let kn1096: int64 = 0
                        let nt1096: *SqlToken = sql_parser_peek(p)
                        if nt1096.token_type == TK_IDENTIFIER && nt1096.text_len == 5 {
                            if sql_iequals_str(nt1096.text, "nulls", 5) == 1 {
                                sql_parser_advance(p)
                                let nv1096: *SqlToken = sql_parser_peek(p)
                                if nv1096.token_type == TK_IDENTIFIER && nv1096.text_len == 5 {
                                    if sql_iequals_str(nv1096.text, "first", 5) == 1 { kn1096 = 1; sql_parser_advance(p) }
                                }
                                if kn1096 == 0 {
                                    if nv1096.token_type == TK_IDENTIFIER && nv1096.text_len == 4 {
                                        if sql_iequals_str(nv1096.text, "last", 4) == 1 { kn1096 = 2; sql_parser_advance(p) }
                                    }
                                }
                                if kn1096 == 0 {
                                    sql_parser_set_error(p, "intern: expected FIRST or LAST after NULLS in window ORDER BY")
                                    return node
                                }
                            }
                        }
                        o1096_k.int_val = kd1096 | (kn1096 << 8)
                        sql_ast_set_next(o1096_last, o1096_k)
                        o1096_last = o1096_k
                        o1096_n = o1096_n + 1
                    }
                    if o1096_n > 1 {
                        node.having_expr = order_col
                        // intern: first-key desc+nulls in de chain
                        // (bit0=desc, bit8..15=nulls) — executor leest
                        // k.int_val uniform over de chain.
                        order_col.int_val = node.sort_desc | (o1096_nulls1 << 8)
                    }
                }

                // intern: frame-clausule — ROWS|RANGE|GROUPS [BETWEEN] b
                // [AND b] [EXCLUDE ...] (tweede pad, het echte window-pad
                // na FILTER; p1 zat op het dode 7376-pad). Encoding:
                // gs_masks = lo | hi<<8 | type<<16 | ldir<<24 | hdir<<25 |
                // excl<<26; num_gsets=1. intern: GROUPS + EXCLUDE.
                let f645u: int64 = noo702_frame_unit(p)
                if f645u >= 0 {
                    let ft645: int64 = f645u
                    sql_parser_advance(p)
                        let b645: *SqlToken = sql_parser_peek(p)
                        if b645.token_type == TK_KEYWORD && b645.keyword_id == KW_BETWEEN {
                            sql_parser_advance(p)
                        }
                        // intern: heap-box i.p.v. &-out-param; codegen-hoist-box lekte per parse.
                        let pld645: *int64 = noodle_alloc(8)
                        let lcode645: int64 = noo645_bound_code(p, pld645)
                        let ldir645: int64 = pld645[0]
                        noodle_free(pld645 as int64)
                        if lcode645 == -1 {
                            let lb645: *SqlToken = sql_parser_peek(p)
                            if lb645.token_type == TK_INTEGER {
                                let nv645: int64 = lb645.int_val
                                sql_parser_advance(p)
                                let rt645: *SqlToken = sql_parser_peek(p)
                                if rt645.token_type == TK_IDENTIFIER && rt645.text_len == 9 {
                                    if sql_iequals_str(rt645.text, "preceding", 9) == 1 { ldir645 = 0; lcode645 = 3 + nv645; sql_parser_advance(p) }
                                    if sql_iequals_str(rt645.text, "following", 9) == 1 { ldir645 = 1; lcode645 = 3 + nv645; sql_parser_advance(p) }
                                }
                            }
                        }
                        let hcode645: int64 = 1  // single-bound default: CURRENT ROW
                        let hdir645: int64 = 2
                        let a645: *SqlToken = sql_parser_peek(p)
                        if a645.token_type == TK_KEYWORD && a645.keyword_id == KW_AND {
                            sql_parser_advance(p)
                            // intern: heap-box i.p.v. &-out-param (per-parse lek).
                            let phd645: *int64 = noodle_alloc(8)
                            hcode645 = noo645_bound_code(p, phd645)
                            hdir645 = phd645[0]
                            noodle_free(phd645 as int64)
                            if hcode645 == -1 {
                                let it645: *SqlToken = sql_parser_peek(p)
                                if it645.token_type == TK_INTEGER {
                                    let hv645: int64 = it645.int_val
                                    sql_parser_advance(p)
                                    let rt2_645: *SqlToken = sql_parser_peek(p)
                                    if rt2_645.token_type == TK_IDENTIFIER && rt2_645.text_len == 9 {
                                        if sql_iequals_str(rt2_645.text, "preceding", 9) == 1 { hdir645 = 0; hcode645 = 3 + hv645; sql_parser_advance(p) }
                                        if sql_iequals_str(rt2_645.text, "following", 9) == 1 { hdir645 = 1; hcode645 = 3 + hv645; sql_parser_advance(p) }
                                    }
                                }
                            }
                        }
                        let ex645: int64 = noo702_eat_exclude(p)
                        if lcode645 < 0 || hcode645 < 0 || ex645 < 0 {
                            sql_parser_set_error(p, "intern: invalid frame bound")
                        } else {
                            node.gs_masks = lcode645 | (hcode645 << 8) | (ft645 << 16) | (ldir645 << 24) | (hdir645 << 25) | (ex645 << 27)
                            node.num_gsets = 1
                        }
                }

                sql_parser_match_tt(p, TK_RPAREN)
                return node
            }

            return node
        }
    }

    // CASE WHEN ... THEN ... [WHEN ... THEN ...] [ELSE ...] END (intern)
    // intern: ook de SIMPLE/value-vorm (CASE expr WHEN val THEN ..):
    // de operand vóór de eerste WHEN wordt geparset en per WHEN-paar
    // gedesugard naar (operand = val) — een AST_EXPR_BINARY EQ-node —
    // zodat dezelfde executor-semantiek geldt als searched CASE, incl.
    // NULL-operanda/waarden = geen match (valt door naar ELSE), exact PG.
    // Voorheen parse-de dit als CASE met 0 paren + 0 ELSE: de rest van de
    // tokens (crane_id WHEN 1 THEN ..) werd als vervolg-select-items
    // verorberd -> stil 1 rij NULL i.p.v. N rijen (sweep ronde 10, C1/C2).
    if tok.token_type == TK_KEYWORD && tok.keyword_id == KW_CASE {
        sql_parser_advance(p)  // consume CASE
        let node: *AstNode = sql_ast_alloc(AST_EXPR_CASE)
        let num_pairs: int64 = 0
        let whens: *AstNode = ndb_arena_alloc(16 * _AST_NODE_BYTES) as *AstNode
        let thens: *AstNode = ndb_arena_alloc(16 * _AST_NODE_BYTES) as *AstNode

        // intern: simple CASE — als er geen WHEN volgt, eerst de operand
        // (de te vergelijken expressie) parsen; daarna moet WHEN komen.
        let case_operand: *AstNode = null_ptr() as *AstNode
        if sql_parser_check_kw(p, KW_WHEN) == 0 {
            case_operand = sql_parse_expr(p)
            if p.error != 0 { return node }
            if sql_parser_check_kw(p, KW_WHEN) == 0 {
                sql_parser_set_error(p, "expected WHEN in CASE")
                return node
            }
        }

        // Parse WHEN/THEN pairs
        while sql_parser_check_kw(p, KW_WHEN) {
            sql_parser_advance(p)  // consume WHEN
            let wval: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            sql_parser_match_kw(p, KW_THEN)
            let tval: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            // intern: simple-CASE desugar: cond = (operand = wval)
            let cond: *AstNode = wval
            if case_operand != null_ptr() as *AstNode {
                cond = sql_ast_alloc(AST_EXPR_BINARY)
                cond.op = TK_OP_EQ
                cond.left = case_operand
                cond.right = wval
            }
            ndb_ast_copy_to(whens, num_pairs, cond)
            ndb_ast_copy_to(thens, num_pairs, tval)
            num_pairs = num_pairs + 1
        }

        // Optional ELSE
        if sql_parser_match_kw(p, KW_ELSE) {
            let else_val: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            node.left = else_val
        }

        sql_parser_match_kw(p, KW_END)
        node.case_whens = whens
        node.case_thens = thens
        node.num_case_pairs = num_pairs
        return node
    }

    // CAST(expr AS type) — intern
    // Stored as AST_EXPR_CAST with .left = inner expression, .op = target type ID
    if tok.token_type == TK_KEYWORD && tok.keyword_id == KW_CAST {
        sql_parser_advance(p)  // consume CAST
        if sql_parser_match_tt(p, TK_LPAREN) == 0 {
            sql_parser_set_error(p, "expected ( after CAST")
            return sql_ast_alloc(AST_EXPR_NULL)
        }
        let inner: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return inner }
        // Expect AS
        if sql_parser_match_kw(p, KW_AS) == 0 {
            sql_parser_set_error(p, "expected AS in CAST")
            return inner
        }
        // Parse target type name (INTEGER/TEXT/REAL or INT/VARCHAR/FLOAT via identifier)
        let type_tok: *SqlToken = sql_parser_peek(p)
        let saw_qual767c: int64 = 0
        // intern-K2: CAST(x AS pg_catalog.int4) — zelfde qualifier-consumptie
        // als de ::-keten (spiegel-ladder, intern-les: beide dispatchen
        // bijwerken). pg_catalog transparant; typmod-paden lopen erachtaan.
        if type_tok.token_type == TK_IDENTIFIER {
            if type_tok.text_len == 10 {
                if sql_iequals_str(type_tok.text, "pg_catalog", 10) == 1 {
                    let k2c: *SqlToken = sql_parser_peek_n(p, 1)
                    if k2c.token_type == TK_DOT {
                        let k2d: *SqlToken = sql_parser_peek_n(p, 2)
                        if k2d.token_type == TK_IDENTIFIER
                            || k2d.token_type == TK_KEYWORD {
                            sql_parser_advance(p)  // pg_catalog
                            sql_parser_advance(p)  // .
                            saw_qual767c = 1
                            type_tok = k2d
                        }
                    }
                }
            }
        }
        let target_type: int64 = SQL_TYPE_INTEGER  // default
        if type_tok.token_type == TK_KEYWORD {
            if type_tok.keyword_id == KW_INTEGER {
                target_type = SQL_TYPE_INTEGER
            }
            if type_tok.keyword_id == KW_TEXT {
                target_type = SQL_TYPE_TEXT
            }
            if type_tok.keyword_id == KW_REAL {
                target_type = SQL_TYPE_FLOAT4  // intern: CAST(x AS real) = float4
            }
            // intern: keyword-type-namen via dezelfde gedeelde alias-lookup
            // als de ::-postfix hierboven. Voorheen viel CAST(x AS boolean)
            // STIL terug op de INTEGER-default hieronder (kwam niet verder
            // dan de drie expliciete keywords), terwijl CAST(x AS bool) via
            // de identifier-tak wél SQL_TYPE_BOOLEAN gaf. Keyword-tokens
            // dragen text+text_len (lexer-garantie), dus de lookup is
            // veilig op beide token-soorten.
            let kw_alias_c: int64 = sql_type_alias_lookup(type_tok.text, type_tok.text_len)
            if kw_alias_c != 0 { target_type = kw_alias_c }
        }
        if type_tok.token_type == TK_IDENTIFIER {
            // intern: INT4/INT8/SMALLINT/etc. via gedeelde alias-lookup
            let alias_t: int64 = sql_type_alias_lookup(type_tok.text, type_tok.text_len)
            if alias_t != 0 {
                target_type = alias_t
            }
            // intern: CAST(expr AS <enum>) — registry-lookup (C).
            if target_type == 0 {
                extern fn ndb842_find(name: *int8, name_len: int64) -> int64
                let cc842: int64 = ndb842_find(type_tok.text, type_tok.text_len)
                if cc842 >= 0 { target_type = 200 + cc842 }
            }
        }
        sql_parser_advance(p)  // consume type keyword
        // intern-K2b: qualified = typmod alleen op typmod-capabel set +
        // géén multi-word, spiegel van de ::-keten-guard (orakel PG18).
        if saw_qual767c == 1 {
            let g767c: *SqlToken = sql_parser_peek(p)
            if g767c.token_type == TK_LPAREN {
                let tmok767c: int64 = 0
                if type_tok.text_len == 7 {
                    if sql_iequals_str(type_tok.text, "varchar", 7) == 1 { tmok767c = 1 }
                    if sql_iequals_str(type_tok.text, "numeric", 7) == 1 { tmok767c = 1 }
                    if sql_iequals_str(type_tok.text, "decimal", 7) == 1 { tmok767c = 1 }
                }
                if type_tok.text_len == 6 {
                    if sql_iequals_str(type_tok.text, "bpchar", 6) == 1 { tmok767c = 1 }
                }
                if type_tok.text_len == 9 {
                    if sql_iequals_str(type_tok.text, "timestamp", 9) == 1 { tmok767c = 1 }
                }
                if type_tok.text_len == 11 {
                    if sql_iequals_str(type_tok.text, "timestamptz", 11) == 1 { tmok767c = 1 }
                }
                if type_tok.text_len == 4 {
                    if sql_iequals_str(type_tok.text, "time", 4) == 1 { tmok767c = 1 }
                }
                if type_tok.text_len == 8 {
                    if sql_iequals_str(type_tok.text, "interval", 8) == 1 { tmok767c = 1 }
                }
                if tmok767c == 0 {
                    sql_parser_set_error(p, "type modifier is not allowed for qualified type")
                    return sql_ast_alloc(AST_EXPR_NULL)
                }
            }
            if g767c.token_type == TK_IDENTIFIER || g767c.token_type == TK_KEYWORD {
                if g767c.text_len == 9 {
                    if sql_iequals_str(g767c.text, "precision", 9) == 1 {
                        sql_parser_set_error(p, "syntax error at or near \"precision\"")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                }
                if g767c.text_len == 7 {
                    if sql_iequals_str(g767c.text, "varying", 7) == 1 {
                        sql_parser_set_error(p, "syntax error at or near \"varying\"")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                    if sql_iequals_str(g767c.text, "without", 7) == 1 {
                        sql_parser_set_error(p, "syntax error at or near \"without\"")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                }
                if g767c.text_len == 4 {
                    if sql_iequals_str(g767c.text, "with", 4) == 1 {
                        sql_parser_set_error(p, "syntax error at or near \"with\"")
                        return sql_ast_alloc(AST_EXPR_NULL)
                    }
                }
            }
        }
        // intern: char-familie-detectie + varying-consumptie in het
        // CAST-AS-pad (de ::-keten had intern al; hier ontbrak hij).
        let is_char858c: int64 = 0
        if type_tok.text_len == 4 {
            if sql_iequals_str(type_tok.text, "char", 4) == 1 { is_char858c = 1 }
        }
        if type_tok.text_len == 9 {
            if sql_iequals_str(type_tok.text, "character", 9) == 1 { is_char858c = 1 }
        }
        // intern: bpchar-alias in het CAST-AS-pad (spiegel van de
        // ::-keten hierboven). Bare bpchar = onbeperkt (kind 4).
        let is_bpchar827c: int64 = 0
        if type_tok.text_len == 6 {
            if sql_iequals_str(type_tok.text, "bpchar", 6) == 1 {
                is_char858c = 1
                is_bpchar827c = 1
            }
        }
        let saw_vary858c: int64 = 0
        if target_type == SQL_TYPE_TEXT {
            let nv858: *SqlToken = sql_parser_peek(p)
            if nv858.token_type == TK_IDENTIFIER || nv858.token_type == TK_KEYWORD {
                if nv858.text_len == 7 {
                    if sql_iequals_str(nv858.text, "varying", 7) == 1 {
                        sql_parser_advance(p)
                        saw_vary858c = 1
                    }
                }
            }
        }
        // intern: WITH[OUT] TIME ZONE in CAST(... AS type) — zelfde
        // promotie-regel als de ::-keten (intern): WITH promoot
        // timestamp -> timestamptz; WITHOUT demoot timestamptz ->
        // timestamp. Sweep r326: CAST('..' AS timestamp with time zone)
        // gaf 42601 (trailing junk). Peek-only; consume bij volledige
        // woord-match.
        if target_type == SQL_TYPE_TIMESTAMP || target_type == SQL_TYPE_TIME
            || target_type == SQL_TYPE_TIMESTAMPTZ {
            let w849c: *SqlToken = sql_parser_peek(p)
            if w849c.token_type == TK_IDENTIFIER || w849c.token_type == TK_KEYWORD {
                if w849c.text_len == 4 {
                    if sql_iequals_str(w849c.text, "with", 4) == 1 {
                        let a849c: *SqlToken = sql_parser_peek_n(p, 1)
                        let b849c: *SqlToken = sql_parser_peek_n(p, 2)
                        if a849c.text_len == 4 && b849c.text_len == 4 {
                            if sql_iequals_str(a849c.text, "time", 4) == 1
                                && sql_iequals_str(b849c.text, "zone", 4) == 1 {
                                sql_parser_advance(p)
                                sql_parser_advance(p)
                                sql_parser_advance(p)
                                if target_type == SQL_TYPE_TIMESTAMP {
                                    target_type = SQL_TYPE_TIMESTAMPTZ
                                }
                            }
                        }
                    }
                }
                if w849c.text_len == 7 {
                    if sql_iequals_str(w849c.text, "without", 7) == 1 {
                        let a849d: *SqlToken = sql_parser_peek_n(p, 1)
                        let b849d: *SqlToken = sql_parser_peek_n(p, 2)
                        if a849d.text_len == 4 && b849d.text_len == 4 {
                            if sql_iequals_str(a849d.text, "time", 4) == 1
                                && sql_iequals_str(b849d.text, "zone", 4) == 1 {
                                sql_parser_advance(p)
                                sql_parser_advance(p)
                                sql_parser_advance(p)
                                if target_type == SQL_TYPE_TIMESTAMPTZ {
                                    target_type = SQL_TYPE_TIMESTAMP
                                }
                            }
                        }
                    }
                }
            }
        }
        // intern (subpunt): typmod-skip voor CAST(x AS numeric(10,2)) —
        // zelfde route als de ::-variant hierboven (type-agnostisch,
        // intern-veilige match_tt-vorm).
        // intern: typmod parsen en bewaren (spiegel van de ::-keten;
        // intern skipte hem bewust). Zelfde veld-hergebruik op de
        // CAST-node: offset_val = soort, int_val = n/p,
        // string_val_len = s; negatieve scale via TK_OP_MINUS.
        let tm858k: int64 = 0
        let tm858p: int64 = 0
        let tm858s: int64 = 0
        if is_char858c == 1 && saw_vary858c == 0 {
            tm858k = 2
            tm858p = 1
        }
        // intern: bare bpchar = onbeperkte bpchar (kind 4, spiegel
        // van de ::-keten).
        if is_bpchar827c == 1 && saw_vary858c == 0 {
            tm858k = 4
            tm858p = 0
        }
        if sql_parser_match_tt(p, TK_LPAREN) == 1 {
            let tp858b: *SqlToken = sql_parser_peek(p)
            if tp858b.token_type == TK_INTEGER {
                tm858p = tp858b.int_val
                sql_parser_advance(p)
                if sql_parser_match_tt(p, TK_COMMA) == 1 {
                    let sn858b: int64 = 0
                    if sql_parser_check_tt(p, TK_OP_MINUS) == 1 {
                        sql_parser_advance(p)
                        sn858b = 1
                    }
                    let ts858b: *SqlToken = sql_parser_peek(p)
                    if ts858b.token_type == TK_INTEGER {
                        tm858s = ts858b.int_val
                        if sn858b == 1 { tm858s = 0 - tm858s }
                        sql_parser_advance(p)
                    }
                }
                sql_parser_match_tt(p, TK_RPAREN)
                if target_type == SQL_TYPE_NUMERIC {
                    tm858k = 3
                } else {
                    if target_type == SQL_TYPE_TEXT {
                        if is_char858c == 1 && saw_vary858c == 0 {
                            tm858k = 2
                        } else {
                            tm858k = 1
                        }
                    }
                }
            } else {
                sql_parser_match_tt(p, TK_RPAREN)
            }
        }
        // intern: array-type-suffix '[]' in CAST(expr AS type[]) — de
        // ::-keten had deze al (intern/590-idioom), de fn-CAST-tak miste
        // hem: '[' bleef hangen en de nieuwe subscript-chain greep hem als
        // zero-length subscript. Zelfde remap naar array-presentatie-type;
        // CAST op een ARRAY-node = identiteit (skip, géén dubbele wrap).
        let saw_arr1104c: int64 = 0
        if sql_parser_check_tt(p, TK_LBRACKET) == 1 { saw_arr1104c = 1 }
        if saw_arr1104c == 1 {
            while sql_parser_check_tt(p, TK_LBRACKET) == 1 {
                sql_parser_advance(p)                 // [
                sql_parser_match_tt(p, TK_INTEGER)    // optionele grootte
                sql_parser_match_tt(p, TK_RBRACKET)   // ]
            }
            if target_type == SQL_TYPE_TEXT { target_type = SQL_TYPE_ARRAY_TEXT593 }
            if target_type == SQL_TYPE_INTEGER || target_type == SQL_TYPE_INT2
                || target_type == SQL_TYPE_INT8 { target_type = SQL_TYPE_ARRAY_INT593 }
            if target_type == SQL_TYPE_REAL { target_type = SQL_TYPE_ARRAY_FLOAT8593 }
            if target_type == SQL_TYPE_FLOAT4 { target_type = SQL_TYPE_ARRAY_REAL593 }
            if target_type == SQL_TYPE_NUMERIC { target_type = SQL_TYPE_ARRAY_NUMERIC608 }
        }
        let skip_cast1104c: int64 = 0
        if saw_arr1104c == 1 {
            if inner != null_ptr() {
                if inner.node_type == AST_EXPR_ARRAY { skip_cast1104c = 1 }
            }
        }
        sql_parser_match_tt(p, TK_RPAREN)
        if skip_cast1104c == 1 {
            // array-identiteits-cast: géén CAST-node, inner-array zelf
            // returnen — elders leest node.op als ARRAY-type via de
            // .next-keten (zelfde vorm als de ::-keten-variant)
            return inner
        }
        let node: *AstNode = sql_ast_alloc(AST_EXPR_CAST)
        node.offset_val = tm858k
        node.int_val = tm858p
        node.string_val_len = tm858s
        node.left = inner
        node.op = target_type
        return node
    }

    sql_parser_set_error(p, "unexpected token in expression")
    return sql_ast_alloc(AST_EXPR_NULL)
}

// ========================================
// PARSE: SELECT statement
// ========================================

// intern: PARSE: RETURNING-clausule voor INSERT/UPDATE/DELETE.
// Zelfde item-shape als het SELECT-item-pad (STAR / expr / expr AS alias),
// inclusief intern item_alias zodat "RETURNING gross_kg * 2 AS dubbel"
// een correcte kolomnaam krijgt. Items komen in een arena-array van AstNodes
// (stride _AST_NODE_BYTES via ndb_ast_copy_to); node.returning_items wijst
// erheen. MAX_AST_CHILDREN als capaciteitsgrens, zelfde als SELECT.

// intern: alias-label-guard — PG ColLabel-semantiek. Na AS is in PG élk
// keyword een legaal label (orakel PG18.1: AS type / AS count / AS end OK);
// de alias-sites hieronder accepteerden alléén TK_IDENTIFIER, dus 'type'
// (KW_TYPE, lexer) bleef hangen -> "expected ) after derived table
// subquery" / "syntax error at or near type" (ticket intern; ORM
// per-groep-subquery-patroon dood). Zonder AS: keywords alléén als safe
// non-reserved label (end/offset en clausule-woorden blijven geweigerd —
// bare 'from'/'on' verwarren de clausule-parse; orakel: bare end = 42601).
// Hergebruikt het sql_tok_is_colname-idioom (intern-opvolging).
fn noo906_tok_is_label(t: *SqlToken, after_as: int64): int64 {
    if t.token_type == TK_IDENTIFIER { return 1 }
    if t.token_type == TK_KEYWORD {
        if after_as == 1 { return 1 }
        if t.keyword_id == KW_TYPE { return 1 }
        if t.keyword_id == KW_COUNT { return 1 }
    }
    return 0
}

// intern: FETCH-clausule-guard voor bare-alias posities. "fetch" is een
// TK_IDENTIFIER (geen lexer-keyword), dus de bare-alias-takken na een
// FROM/JOIN-bron consumeerden "FETCH" als tabel-alias -> "FETCH FIRST 2
// ROWS ONLY" na een kale tabel (zonder WHERE/ORDER) gaf 42601 "syntax
// error at or near first". Zelfde ziekte als TABLESAMPLE (intern):
// het woord opent een clausule en is nooit een alias. Alleen bewaken
// wanneer FETCH daadwerkelijk door FIRST/NEXT wordt gevolgd (kolom-
// 'fetch' als alias blijft legaal — intern-les).
fn noo1313_tok_opens_fetch(t: *SqlToken, p: *SqlParser) -> int64 {
    if t.token_type != TK_IDENTIFIER { return 0 }
    if t.text == null_ptr() as *int8 { return 0 }
    if t.text_len != 5 { return 0 }
    if sql_iequals_str(t.text, "fetch", 5) == 0 { return 0 }
    let nxt1313: *SqlToken = sql_parser_peek_n(p, 1)
    if nxt1313.token_type != TK_IDENTIFIER { return 0 }
    if nxt1313.text_len == 5 {
        if sql_iequals_str(nxt1313.text, "first", 5) == 1 { return 1 }
    }
    if nxt1313.text_len == 4 {
        if sql_iequals_str(nxt1313.text, "next", 4) == 1 { return 1 }
    }
    return 0
}

// intern r2: bron-naam-guard voor FROM/JOIN source-positie. Needed omdat
// een CTE nu een keyword-naam mag dragen (WITH type AS ...) maar de bron-
// verwijzing FROM type / JOIN type op TK_IDENTIFIER bleef hangen -> de
// hele bron-tak (CTE-lookup, tabelnaam) werd overgeslagen. Zelfde safe
// bare-set als noo906_tok_is_label(t, 0).
fn noo906_tok_is_source(t: *SqlToken): int64 {
    if t.token_type == TK_IDENTIFIER { return 1 }
    if t.token_type == TK_KEYWORD {
        if t.keyword_id == KW_TYPE { return 1 }
        if t.keyword_id == KW_COUNT { return 1 }
    }
    return 0
}


fn sql_parse_returning(p: *SqlParser, node: *AstNode) -> void {
    if sql_parser_match_kw(p, KW_RETURNING) == 0 {
        return  // geen RETURNING: bestaand DML-gedrag
    }
    let items: *AstNode = ndb_arena_alloc(MAX_AST_CHILDREN * sizeof(AstNode)) as *AstNode
    let count: int64 = 0

    // Eerste item: STAR of expressie
    if sql_parser_check_tt(p, TK_STAR) {
        let star_node: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
        ndb_ast_copy_to(items, count, star_node)
        count = count + 1
        sql_parser_advance(p)
    } else {
        let first_it: *AstNode = sql_parse_expr(p)
        ndb_ast_copy_to(items, count, first_it)
        count = count + 1
        // optionele AS-alias (zelfde patroon als SELECT-items, intern)
        let as906r1: int64 = 0
        if sql_parser_check_kw(p, KW_AS) {
            sql_parser_advance(p)
            as906r1 = 1
        }
        let a_tok: *SqlToken = sql_parser_peek(p)
        if noo906_tok_is_label(a_tok, as906r1) == 1 {
            let al: *AstNode = ndb_ast_child_at(items, count - 1)
            al.item_alias = a_tok.text
            al.item_alias_len = a_tok.text_len
            sql_parser_advance(p)
        }
    }

    // Volgende items
    while sql_parser_match_tt(p, TK_COMMA) {
        if count >= MAX_AST_CHILDREN { break }
        if sql_parser_check_tt(p, TK_STAR) {
            let star_n: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
            ndb_ast_copy_to(items, count, star_n)
            count = count + 1
            sql_parser_advance(p)
        } else {
            let it: *AstNode = sql_parse_expr(p)
            ndb_ast_copy_to(items, count, it)
            count = count + 1
            let as906r2: int64 = 0
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)
                as906r2 = 1
            }
            let a_tok2: *SqlToken = sql_parser_peek(p)
            if noo906_tok_is_label(a_tok2, as906r2) == 1 {
                let al2: *AstNode = ndb_ast_child_at(items, count - 1)
                al2.item_alias = a_tok2.text
                al2.item_alias_len = a_tok2.text_len
                sql_parser_advance(p)
            }
        }
    }

    node.returning_items = items
    node.num_returning = count
    node.has_returning = 1
}

// ========================================
// intern: LIMIT/OFFSET integer-expressie-argument.
// PG evalueert het argument als constant-foldbare int-expressie
// (LIMIT 2+1 = 3, OFFSET 1*2 = 2). De executor werkt op int64 velden
// (limit_val/has_limit, offset_val/has_offset), dus vouwen we hier op
// parse-tijd. Niet-foldbaar (kolom, parameter, functie-aanroep) of
// niet-integer (REAL/string/bool) -> expliciete parse-error via
// sql_parser_set_error (geen stil weglaten meer — S-klasse-les intern).
// Signature: (parser, SELECT-node, is_limit: 1=LIMIT 0=OFFSET) -> 0=ok, 1=error.
//========================================
fn sql_fold361_pow_int(base: int64, exp: int64) -> int64 {
    // integer ^ integer voor de constant-fold (PG's ^ geeft float8, maar
    // bij exact-representeerbare kleine exponenten is de int-waarde wat
    // LIMIT ziet; afwijking -> 0 om de caller te laten error'en).
    if exp < 0 { return 0 }
    if base == 0 && exp == 0 { return 1 }
    if base == 0 { return 0 }
    let r: int64 = 1
    let b: int64 = base
    let e: int64 = exp
    while e > 0 {
        if e % 2 == 1 {
            r = r * b
        }
        b = b * b
        e = e / 2
    }
    return r
}

// intern codegen-les: GEEN &-out-params in de fold — NC codegen compileerde
// `fl = l` op een adres-genomen local tot kale POINTER-assign (fl = l-ptr,
// geen *l-deref): heap-adres als f64-bits = denormaal ~0 -> LIMIT 2.0*2 gaf
// 0 rijen, 5.0-1 gaf -1 (intern-familie). Daarom: resultaat via module-
// globals, calls ALTIJD eerst aan een let gebonden (intern), locals nooit
// adres-genomen.
let g_noo361_fv: int64 = 0
let g_noo361_fr: int64 = 0

// Constant-fold van een numerieke literal-boom (INT/REAL, + - * / % ^).
// Retour: 1=ok (g_noo361_fv = waarde; g_noo361_fr: 0=int, 1=f64-bits),
// 0=niet puur constant. Retour-zijde: globals; call-zijde: direct lezen
// in platte locals.
// intern: CAST-node (LIMIT $n::int na wire-substitutie, of de letterlijke
// LIMIT 10::int-vorm) unwrappen naar de inner-expressie wanneer het doel-
// type numeriek is (int2/4/8, real/double/numeric). Niet-numerieke casts
// (bv. ::text) zijn géén geldige LIMIT-arg in PG -> 0 (niet-foldbaar),
// oude 42601 blijft. node.op = target-type-ID (intern-contract).
fn sql_fold361_num_tree(n: *AstNode) -> int64 {
    if n == null_ptr() { return 0 }
    if n.node_type == AST_EXPR_CAST {
        let tgt1313: int64 = n.op
        let numok1313: int64 = 0
        if tgt1313 == SQL_TYPE_INTEGER { numok1313 = 1 }
        if tgt1313 == SQL_TYPE_REAL { numok1313 = 1 }
        if tgt1313 == SQL_TYPE_INT8 { numok1313 = 1 }
        if tgt1313 == SQL_TYPE_INT2 { numok1313 = 1 }
        if tgt1313 == SQL_TYPE_FLOAT4 { numok1313 = 1 }
        if tgt1313 == SQL_TYPE_NUMERIC { numok1313 = 1 }
        if numok1313 == 1 {
            return sql_fold361_num_tree(n.left)
        }
        return 0
    }
    if n.node_type == AST_EXPR_INT {
        g_noo361_fv = n.int_val
        g_noo361_fr = 0
        return 1
    }
    if n.node_type == AST_EXPR_BINARY {
        if n.op == TK_OP_MINUS {
            if n.left == null_ptr() as *AstNode {
                // unair min: -(expr) — recursief vouwen, daarna negteren
                // (int blijft int; real bits negeren = tekenbit flippen).
                let res0: int64 = sql_fold361_num_tree(n.right)
                if res0 != 1 { return 0 }
                if g_noo361_fr == 0 {
                    g_noo361_fv = 0 - g_noo361_fv
                } else {
                    // real: tekenbit flippen (XOR met hoogste bit)
                    g_noo361_fv = g_noo361_fv ^ 0x8000000000000000
                }
                return 1
            }
        }
        // intern: unair ~ (bitwise NOT) — alleen int-foldbaar (PG: ~ op
        // double precision bestaat niet). ~x = x ^ -1 (two's complement).
        if n.op == TK_OP_BITNOT {
            if n.left == null_ptr() as *AstNode {
                let res330n: int64 = sql_fold361_num_tree(n.right)
                if res330n != 1 { return 0 }
                if g_noo361_fr == 1 { return 0 }
                g_noo361_fv = g_noo361_fv ^ (0 - 1)
                return 1
            }
        }
    }
    if n.node_type == AST_EXPR_REAL {
        // real_val-literal: lees de bits via raw-offset (NC laadt float64-
        // velden als int64-ruwbits — idioom uit exec_eval_expr, offset 32).
        let raw: int64 = ndb_ptr_add_bytes(n as int64, 32)
        g_noo361_fv = mem_read(raw)
        g_noo361_fr = 1
        return 1
    }
    if n.node_type != AST_EXPR_BINARY { return 0 }
    let res_l: int64 = sql_fold361_num_tree(n.left)
    if res_l != 1 { return 0 }
    let l: int64 = g_noo361_fv
    let lr: int64 = g_noo361_fr
    let res_r: int64 = sql_fold361_num_tree(n.right)
    if res_r != 1 { return 0 }
    let r: int64 = g_noo361_fv
    let rr: int64 = g_noo361_fr
    let any_real: int64 = 0
    if lr == 1 { any_real = 1 }
    if rr == 1 { any_real = 1 }
    // int/real-mixing: int-operanden eerst naar f64-bits (ndb_f* lezen hun
    // argumenten ALTIJD als bits — een kale int 6 is een denormaal).
    let fl: int64 = l
    if lr == 0 {
        fl = ndb_i64_to_f64(l)
    }
    let fr: int64 = r
    if rr == 0 {
        fr = ndb_i64_to_f64(r)
    }
    if n.op == TK_OP_PLUS {
        if any_real == 1 {
            g_noo361_fv = ndb_fadd(fl, fr)
            g_noo361_fr = 1
            return 1
        }
        g_noo361_fv = l + r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_MINUS {
        if any_real == 1 {
            g_noo361_fv = ndb_fsub(fl, fr)
            g_noo361_fr = 1
            return 1
        }
        g_noo361_fv = l - r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_STAR {
        if any_real == 1 {
            g_noo361_fv = ndb_fmul(fl, fr)
            g_noo361_fr = 1
            return 1
        }
        g_noo361_fv = l * r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_SLASH {
        // int/int in PG = truncatie-delers-richting int-deling; real erin
        // -> real-deling (real 0-deler -> Inf -> finite-check error).
        if any_real == 1 {
            g_noo361_fv = ndb_fdiv(fl, fr)
            g_noo361_fr = 1
            return 1
        }
        if r == 0 { return 0 }
        g_noo361_fv = l / r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_PERCENT {
        if any_real == 1 { return 0 }
        if r == 0 { return 0 }
        g_noo361_fv = l % r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_CARET {
        // PG ^ = float8-macht; alleen exact-int-resultaat folden (2^3=8).
        if any_real == 1 { return 0 }
        let p: int64 = sql_fold361_pow_int(l, r)
        if p == 0 { return 0 }
        g_noo361_fv = p
        g_noo361_fr = 0
        return 1
    }
    // intern: bitwise int-fold (alleen int-operanden; real-herkomst ->
    // niet-foldbaar, executor geeft 42883). Shift-count maskeren zoals
    // PG: int4-operanden (kale literals) maskeren op 31 (orakel: 1<<64=1,
    // 1<<-1 = 1<<31 = -2147483648).
    if n.op == TK_OP_BITAND {
        if any_real == 1 { return 0 }
        g_noo361_fv = l & r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_BITOR {
        if any_real == 1 { return 0 }
        g_noo361_fv = l | r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_BITXOR {
        if any_real == 1 { return 0 }
        g_noo361_fv = l ^ r
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_LSHIFT {
        if any_real == 1 { return 0 }
        g_noo361_fv = l << (r & 31)
        g_noo361_fr = 0
        return 1
    }
    if n.op == TK_OP_RSHIFT {
        if any_real == 1 { return 0 }
        g_noo361_fv = l >> (r & 31)
        g_noo361_fr = 0
        return 1
    }
    return 0
}

// f64-bits -> PG-afronding (float8::int8 = half away from zero, orakel
// PG 18.1: LIMIT 6/4.0 = 1.5 -> 2). Retour = afgeronde int; NaN/Inf
// (exponent 0x7FF) -> 0- sentinel met g_noo361_iv_bad = 1.
let g_noo361_iv_bad: int64 = 0

fn sql_fold361_real_to_int(bits: int64) -> int64 {
    g_noo361_iv_bad = 0
    let expo: int64 = (bits >> 52) & 0x7FF
    if expo == 0x7FF {
        g_noo361_iv_bad = 1
        return 0
    }
    return ndb_f64_to_i64_round(bits)
}

// String-literal 'NNN' -> int (PG coërceert unknown-type literals naar
// het doeltype: LIMIT '3' = 3 rijen, orakelgemeten). Alleen [spaties]
// [+-] digits; iets anders -> niet-foldbaar. Resultaat in g_noo361_fv.
fn sql_fold361_string_int(n: *AstNode) -> int64 {
    if n == null_ptr() { return 0 }
    if n.string_val == null_ptr() { return 0 }
    let len: int64 = n.string_val_len
    if len < 1 || len > 18 { return 0 }
    let i: int64 = 0
    let neg: int64 = 0
    let seen_digit: int64 = 0
    let v: int64 = 0
    while i < len {
        let ch: int64 = n.string_val[i]
        if ch == 32 {
            if seen_digit == 1 { return 0 }
            i = i + 1
            continue
        }
        if ch == 43 || ch == 45 {
            if seen_digit == 1 { return 0 }
            if ch == 45 { neg = 1 }
            i = i + 1
            continue
        }
        if ch < 48 || ch > 57 { return 0 }
        seen_digit = 1
        v = v * 10 + (ch - 48)
        i = i + 1
    }
    if seen_digit == 0 { return 0 }
    if neg == 1 {
        v = 0 - v
    }
    // intern: FRUITBAAR global-reset — zonder deze regel bleef fr=1 uit
    // een vorige real-fold staan en werd de string-int als denormale
    // f64-bits gelezen (LIMIT '3' na LIMIT 5.7 -> LIMIT 0).
    g_noo361_fr = 0
    g_noo361_fv = v
    return 1
}

fn sql_parse_limit_offset_arg(p: *SqlParser, node: *AstNode, is_limit: int64) -> int64 {
    // intern: argument is een integer-EXPRESSIE. Oud: alleen TK_INTEGER
    // -> LIMIT 2+1 las de 2, rest = trailing garbage. Nieuw: volledige
    // expressie parsen + constant-fold (PG 18.1-orakel: LIMIT 2+1=3,
    // LIMIT '3'=3, LIMIT 6/4.0=2 half-away-from-zero, LIMIT -1 -> error).
    // LIMIT ALL is legaal PG (geen limit; has_limit blijft 0). OFFSET ALL
    // is in PG een 42601-syntax-error (orakelgemeten) -> valt door naar
    // sql_parse_expr die op keyword ALL faalt -> expliciete error.
    if is_limit == 1 {
        let allt: *SqlToken = sql_parser_peek(p)
        if allt.token_type == TK_KEYWORD {
            if allt.keyword_id == KW_ALL {
                let advr: *SqlToken = sql_parser_advance(p)
                return 0
            }
        }
    }
    let expr: *AstNode = sql_parse_expr(p);
    let perr: int64 = p.error;
    if perr != 0 {
        return 1;
    }
    if expr == null_ptr() as *AstNode {
        sql_parser_set_error(p, "LIMIT/OFFSET expects an expression");
        return 1;
    }
    let res: int64 = sql_fold361_num_tree(expr);
    if res != 1 {
        // string-literal 'NNN' ook foldbaar (PG coërceert unknown-literals)
        res = sql_fold361_string_int(expr);
    }
    if res != 1 {
        sql_parser_set_error(p, "LIMIT/OFFSET argument must be a constant expression (PG 42P10)");
        return 1;
    }
    let val: int64 = g_noo361_fv;
    let is_real: int64 = g_noo361_fr;
    if is_real == 1 {
        let fvin: int64 = g_noo361_fv;
        g_noo361_iv_bad = 0;
        val = sql_fold361_real_to_int(fvin);
        if g_noo361_iv_bad == 1 {
            sql_parser_set_error(p, "LIMIT/OFFSET must be finite (PG 2201W/22003)");
            return 1;
        }
    }
    if val < 0 {
        sql_parser_set_error(p, "LIMIT/OFFSET must not be negative (PG 2201W)");
        return 1;
    }
    if is_limit == 1 {
        node.limit_val = val;
        node.has_limit = 1;
    } else {
        node.offset_val = val;
        node.has_offset = 1;
    }
    return 0;
}
// intern: token-klasse helper. "row" is een lexer-KEYWORD (KW_ROW=88,
// intern); "rows"/"fetch"/"first"/"next"/"only" zijn TK_IDENTIFIERs.
// intern: window-frame bound-code lezen (UNBOUNDED PRECEDING=0,
// CURRENT ROW=1, UNBOUNDED FOLLOWING=2, n PRECEDING/FOLLOWING=3+(n)).
// Retour: -1 = géén bound-token; anders code. Direction in out-param:
// 0=preceding, 1=following. (p8: top-level — stond per abuis in een
// functie-body, wat de codegen van de omringende fn corrumpeerde.)
fn noo645_bound_code(p: *SqlParser, dir_out: *int64) -> int64 {
    let t: *SqlToken = sql_parser_peek(p)
    if t.token_type != TK_IDENTIFIER { return -1 }
    if t.text_len == 9 {
        if sql_iequals_str(t.text, "unbounded", 9) == 1 {
            sql_parser_advance(p)
            let t2: *SqlToken = sql_parser_peek(p)
            if t2.token_type == TK_IDENTIFIER && t2.text_len == 9 {
                if sql_iequals_str(t2.text, "preceding", 9) == 1 {
                    sql_parser_advance(p)
                    dir_out[0] = 0
                    return 0
                }
                if sql_iequals_str(t2.text, "following", 9) == 1 {
                    sql_parser_advance(p)
                    dir_out[0] = 1
                    return 2
                }
            }
            return -2  // unbounded zonder following/preceding
        }
    }
    if t.text_len == 7 {
        if sql_iequals_str(t.text, "current", 7) == 1 {
            sql_parser_advance(p)
            let t2: *SqlToken = sql_parser_peek(p)
            if t2.token_type == TK_KEYWORD && t2.keyword_id == KW_ROW {
                sql_parser_advance(p)
                dir_out[0] = 2
                return 1
            }
            if t2.token_type == TK_IDENTIFIER && t2.text_len == 3 {
                if sql_iequals_str(t2.text, "row", 3) == 1 {
                    sql_parser_advance(p)
                    dir_out[0] = 2
                    return 1
                }
            }
            return -2
        }
    }
    return -1
}

// intern: EXCLUDE <CURRENT ROW|GROUP|TIES|NO OTHERS> ná de frame-bounds.
// Semantiek (PG): verberg de eigen rij / de peer-groep / de peers-zonder-
// eigen-rij / niets. Encoding in bit 26 van gs_masks: 0=NO OTHERS (default),
// 1=CURRENT ROW, 2=GROUP, 3=TIES. Geen keyword-status: exclude/current/
// group/ties/no/others blijven gewone identifiers (intern-les).
fn noo702_eat_exclude(p: *SqlParser) -> int64 {
    let t: *SqlToken = sql_parser_peek(p)
    if t.token_type != TK_IDENTIFIER { return 0 }
    if t.text_len != 7 { return 0 }
    if sql_iequals_str(t.text, "exclude", 7) != 1 { return 0 }
    sql_parser_advance(p)
    let c: *SqlToken = sql_parser_peek(p)
    if c.token_type == TK_IDENTIFIER && c.text_len == 7 {
        if sql_iequals_str(c.text, "current", 7) == 1 {
            sql_parser_advance(p)
            let cr: *SqlToken = sql_parser_peek(p)
            if cr.token_type == TK_KEYWORD && cr.keyword_id == KW_ROW {
                sql_parser_advance(p)
                return 1
            }
            if cr.token_type == TK_IDENTIFIER && cr.text_len == 3 {
                if sql_iequals_str(cr.text, "row", 3) == 1 {
                    sql_parser_advance(p)
                    return 1
                }
            }
            return 0 - 1
        }
    }
    if c.token_type == TK_IDENTIFIER && c.text_len == 5 {
        if sql_iequals_str(c.text, "group", 5) == 1 {
            sql_parser_advance(p)
            return 2
        }
    }
    // 'group' kan ook als KEYWORD tokenizen (GROUP BY) — zelfde woord,
    // token-vorm afhankelijk van lexer-context; beide vormen accepteren.
    if c.token_type == TK_KEYWORD && c.keyword_id == KW_GROUP {
        sql_parser_advance(p)
        return 2
    }
    if c.token_type == TK_IDENTIFIER && c.text_len == 4 {
        if sql_iequals_str(c.text, "ties", 4) == 1 {
            sql_parser_advance(p)
            return 3
        }
    }
    if c.token_type == TK_IDENTIFIER && c.text_len == 2 {
        if sql_iequals_str(c.text, "no", 2) == 1 {
            sql_parser_advance(p)
            let o: *SqlToken = sql_parser_peek(p)
            if o.token_type == TK_IDENTIFIER && o.text_len == 6 {
                if sql_iequals_str(o.text, "others", 6) == 1 {
                    sql_parser_advance(p)
                    return 0
                }
            }
            return 0 - 1
        }
    }
    return 0 - 1
}

// intern: GROUPS-frame-type op de frame-unit-positie (rows=0, range=1,
// groups=2). Identifiers, geen keywords.
fn noo702_frame_unit(p: *SqlParser) -> int64 {
    let t: *SqlToken = sql_parser_peek(p)
    if t.token_type != TK_IDENTIFIER { return 0 - 1 }
    if t.text_len == 4 {
        if sql_iequals_str(t.text, "rows", 4) == 1 { return 0 }
    }
    if t.text_len == 5 {
        if sql_iequals_str(t.text, "range", 5) == 1 { return 1 }
    }
    if t.text_len == 6 {
        if sql_iequals_str(t.text, "groups", 6) == 1 { return 2 }
    }
    return 0 - 1
}

fn sql_tok336_is_row(t: *SqlToken): int64 {
    if t.token_type == TK_KEYWORD {
        if t.keyword_id == KW_ROW { return 1 }
        return 0
    }
    if t.token_type == TK_IDENTIFIER {
        if t.text_len == 3 && sql_iequals_str(t.text, "row", 3) == 1 { return 1 }
        if t.text_len == 4 && sql_iequals_str(t.text, "rows", 4) == 1 { return 1 }
    }
    return 0
}

// intern: FETCH FIRST/NEXT [n] ROW/ROWS ONLY — SQL:2008 standaard-limiet-
// vorm (ODBC/JDBC/BI-tools emitters). Return 1 = parse-error geplaatst.
// Grammatica (PG): na FETCH volgt FIRST of NEXT, dan rowcount (default 1
// als ROW/ROWS direct volgt), dan ROW of ROWS, dan verplicht ONLY.
// Token-tekst matching (fetch/first/next/rows/only zijn géén keywords)
// -> kolomnamen met die namen blijven identifiers (intern-veilig). Als
// FETCH niet door FIRST/NEXT wordt gevolgd: token laten liggen (expressie-
// parser/intern trailing-check handelen af; kolom 'fetch' blijft bruikbaar).
fn sql_parse336_fetch_clause(p: *SqlParser, node: *AstNode) -> int64 {
    let f336: *SqlToken = sql_parser_peek(p)
    if f336.token_type != TK_IDENTIFIER {
        return 0
    }
    if f336.text_len != 5 {
        return 0
    }
    if sql_iequals_str(f336.text, "fetch", 5) == 0 {
        return 0
    }
    // lookahead: FIRST/NEXT verplicht vóór we FETCH consumeren
    let nxt: *SqlToken = sql_parser_peek_n(p, 1)
    let nxt_is_firstnext: int64 = 0
    if nxt.token_type == TK_IDENTIFIER {
        if (nxt.text_len == 5 && sql_iequals_str(nxt.text, "first", 5) == 1) ||
           (nxt.text_len == 4 && sql_iequals_str(nxt.text, "next", 4) == 1) {
            nxt_is_firstnext = 1
        }
    }
    if nxt_is_firstnext == 0 {
        return 0
    }
    // intern: FETCH ná een al-geparsede LIMIT is PG 42601 (LIMIT en
    // FETCH zijn grammar-alternatieven; orakel: "syntax error at or near
    // \"FETCH\""). Zonder deze guard zou FETCH de LIMIT stilletjes
    // overschrijven (stil verkeerd venster).
    if node.has_limit != 0 {
        sql_parser_set_error(p, "syntax error at or near \"FETCH\"")
        return 1
    }
    sql_parser_advance(p)  // FETCH
    sql_parser_advance(p)  // FIRST/NEXT
    // rowcount: impliciete 1 bij "FETCH FIRST ROW ONLY", anders expressie
    // via hetzelfde intern fold-pad als LIMIT (2+1 -> 3, '3' -> 3, etc.)
    let rt: *SqlToken = sql_parser_peek(p)
    if sql_tok336_is_row(rt) == 1 {
        node.limit_val = 1
        node.has_limit = 1
    } else {
        let fl_err: int64 = sql_parse_limit_offset_arg(p, node, 1)
        if fl_err == 1 {
            return 1
        }
    }
    // ROW / ROWS
    let rr: *SqlToken = sql_parser_peek(p)
    if sql_tok336_is_row(rr) == 1 {
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "syntax error at or near \"FETCH\": expected ROW or ROWS after rowcount")
        return 1
    }
    // intern: ONLY of WITH TIES (SQL:2008). Metingen PG 18.1 (31aug):
    // TIES-expansie = venster [offset, offset+n) in de gesorteerde rijen,
    // daarna alle verdere rijen wier volledige ORDER BY-sleutel gelijk is
    // aan die van de LAATSTE venster-rij (peers alléén na het venster).
    // Zonder ORDER BY -> 42601 "WITH TIES cannot be specified without
    // ORDER BY clause". LIMIT+FETCH samen -> 42601 (dat laatste is een
    // natuurlijke parse-volgorde-eis; PG meet hier "syntax error at or
    // near \"FETCH\"" — de afwijking zelf is het pariteitsdoel).
    let onl: *SqlToken = sql_parser_peek(p)
    if onl.token_type == TK_IDENTIFIER {
        if onl.text_len == 4 && sql_iequals_str(onl.text, "only", 4) == 1 {
            sql_parser_advance(p)
            return 0
        }
    }
    // WITH TIES: 'with' is een lexer-KEYWORD (KW_WITH, intern/224) —
    // sql_parser_check_kw is hét bewezen patroon (CREATE TABLE WITH-
    // clausule intern); 'ties' is géén keyword -> token-tekst match.
    if sql_parser_check_kw(p, KW_WITH) == 1 {
        let tt336: *SqlToken = sql_parser_peek_n(p, 1)
        let tt_is_ties: int64 = 0
        if tt336.token_type == TK_IDENTIFIER {
            if tt336.text_len == 4 && sql_iequals_str(tt336.text, "ties", 4) == 1 {
                tt_is_ties = 1
            }
        }
        if tt_is_ties == 1 {
            sql_parser_advance(p)  // WITH
            sql_parser_advance(p)  // TIES
            node.limit_with_ties = 1
            return 0
        }
        // WITH zonder TIES -> PG-vormfout (geen ONLY-variant)
        sql_parser_set_error(p, "syntax error at or near \"FETCH\": expected ONLY or WITH TIES")
        return 1
    }
    sql_parser_set_error(p, "syntax error at or near \"FETCH\": expected ONLY or WITH TIES")
    return 1
}


// intern: named WINDOW-clause — naam -> venster-def. Arena van max 4
// definities per statement; velden: name, name_len, part_col(+len),
// part_is_expr, order_col(+len), order_is_expr, sort_desc, frame_enc,
// heeft_frame. Resolutie: OVER <naam> vult de window-node alsof de
// specificatie inline stond (zelfde velden als het inline OVER-pad).
let g_no654_wins: int64 = 0        // arena-base (lazy alloc)
let g_no654_nwin: int64 = 0        // actieve definities
let NO654_MAXWIN: int64 = 4
let NO654_WIN_SZ: int64 = 128      // bytes per slot (16 int64's)

// intern p26: true als de huidige token-positie een WINDOW-clausule
// opent (identifier 'window' + identifier + AS). Gebruikt in de
// bare-alias-takken zodat FROM t WINDOW w AS (...) niet 'window' als
// tabel-alias opvreet.
fn no654_at_window_clause(p: *SqlParser) -> int64 {
    let t0: *SqlToken = sql_parser_peek(p)
    if t0.token_type != TK_IDENTIFIER { return 0 }
    if t0.text_len != 6 { return 0 }
    if sql_iequals_str(t0.text, "window", 6) == 0 { return 0 }
    let t1: *SqlToken = sql_parser_peek_n(p, 1)
    if t1.token_type != TK_IDENTIFIER { return 0 }
    let t2: *SqlToken = sql_parser_peek_n(p, 2)
    if t2.token_type != TK_KEYWORD { return 0 }
    if t2.keyword_id != KW_AS { return 0 }
    return 1
}

fn no654_wins_ensure() -> int64 {
    if g_no654_wins == 0 {
        g_no654_wins = noodle_alloc(NO654_MAXWIN * NO654_WIN_SZ)
    }
    if g_no654_wins == 0 { return 0 - 1 }
    return 1
}

fn no654_reset() -> void {
    g_no654_nwin = 0
}

fn no654_find(name: *int8, name_len: int64) -> int64 {
    let i: int64 = 0
    while i < g_no654_nwin {
        let base: int64 = g_no654_wins + i * NO654_WIN_SZ
        let bl: int64 = ndb_arr_get(base as *int64, 1)
        if bl == name_len {
            if string_n_equals(ndb_arr_get(base as *int64, 0) as *int8, name, name_len) == 1 {
                return i
            }
        }
        i = i + 1
    }
    return 0 - 1
}

// Definitie registreren (na de WINDOW ... AS (...)-parse). part/order
// zijn kale kolom-of-expressie-AST's van sql_parse_expr (gekopieerd naar
// arena zodat param-boxing veilig is).
fn no654_store(name: *int8, name_len: int64, part: *AstNode, order: *AstNode,
               sort_desc: int64, frame_enc: int64, heeft_frame: int64) -> int64 {
    if no654_wins_ensure() == 0 - 1 { return 0 - 1 }
    if g_no654_nwin >= NO654_MAXWIN { return 0 - 1 }
    let slot: int64 = g_no654_nwin
    let base: int64 = g_no654_wins + slot * NO654_WIN_SZ
    let namep: *int8 = name
    ndb_arr_set(base as *int64, 0, namep as int64)
    ndb_arr_set(base as *int64, 1, name_len)
    let partp: *AstNode = part
    ndb_arr_set(base as *int64, 2, partp as int64)
    if part == null_ptr() { ndb_arr_set(base as *int64, 3, 0) } else { ndb_arr_set(base as *int64, 3, 1) }
    let orderp: *AstNode = order
    ndb_arr_set(base as *int64, 4, orderp as int64)
    if order == null_ptr() { ndb_arr_set(base as *int64, 5, 0) } else { ndb_arr_set(base as *int64, 5, 1) }
    ndb_arr_set(base as *int64, 6, sort_desc)
    ndb_arr_set(base as *int64, 7, frame_enc)
    ndb_arr_set(base as *int64, 8, heeft_frame)
    g_no654_nwin = g_no654_nwin + 1
    return slot
}

// OVER <naam>: pas de definitie toe op de window-node (zelfde velden als
// het inline-pad: table_name=partitie, sort_col_name=order, having_expr=
// order-expressie, gs_masks/num_gsets = frame).
fn no654_apply(node: *AstNode, name: *int8, name_len: int64) -> int64 {
    let idx: int64 = no654_find(name, name_len)
    if idx < 0 { return 0 - 1 }
    let base: int64 = g_no654_wins + idx * NO654_WIN_SZ
    let haspart: int64 = ndb_arr_get(base as *int64, 3)
    if haspart == 1 {
        let pc: *AstNode = ndb_arr_get(base as *int64, 2) as *AstNode
        if pc.node_type == AST_EXPR_COLUMN {
            node.table_name = pc.name
            node.table_name_len = pc.name_len
        } else {
            // intern: expressie-partitie viel hier in having_expr
            // (het ORDER-expr-slot!) + num_order_by=1 → dubbel fout:
            // partitie weg ÉN nep-ORDER. Juiste route: group_by-chain
            // (intern-voertuig), zelfde als de inline-paden.
            pc.int_val = 0
            node.group_by = pc
        }
    }
    let hasord: int64 = ndb_arr_get(base as *int64, 5)
    if hasord == 1 {
        let oc: *AstNode = ndb_arr_get(base as *int64, 4) as *AstNode
        if oc.node_type == AST_EXPR_COLUMN {
            node.sort_col_name = oc.name
            node.sort_col_name_len = oc.name_len
        } else {
            node.having_expr = oc
        }
        node.num_order_by = 1
        node.sort_desc = ndb_arr_get(base as *int64, 6)
    }
    if node.num_gsets == 0 - 1 {
        // p27 marker opruimen — venster-zonder-frame geldt als geen frame
        node.num_gsets = 0
    }
    let hf: int64 = ndb_arr_get(base as *int64, 8)
    if hf == 1 {
        node.gs_masks = ndb_arr_get(base as *int64, 7)
        node.num_gsets = 1
    }
    return 1
}

// intern p25: fixups — OVER <naam> vóór de WINDOW-clausule geparst;
// resolutie lui tot ná de clausule. Entry: node-ptr, name-ptr, name-len.
let g_no654_fix: int64 = 0
let g_no654_nfix: int64 = 0
let NO654_MAXFIX: int64 = 8

fn no654_fixup(node: *AstNode, name: *int8, name_len: int64) -> int64 {
    if g_no654_fix == 0 {
        g_no654_fix = noodle_alloc(NO654_MAXFIX * 24)
    }
    if g_no654_fix == 0 { return 0 - 1 }
    if g_no654_nfix >= NO654_MAXFIX { return 0 - 1 }
    let base: int64 = g_no654_fix + g_no654_nfix * 24
    let nodep: *AstNode = node
    let namep: *int8 = name
    ndb_arr_set(base as *int64, 0, nodep as int64)
    ndb_arr_set(base as *int64, 1, namep as int64)
    ndb_arr_set(base as *int64, 2, name_len)
    g_no654_nfix = g_no654_nfix + 1
    return 1
}

// Alle fixups resolven — aanroepen ná de WINDOW-clausule-parse.
// Retourneert 0 bij OK, -1 bij onbekende naam.
// p27: resolven tegen de KOPËN in col_children. Wordt aangeroepen met de
// select-node ná de WINDOW-clausule; wandelt alle projectie-items, past
// no654_apply toe op elk gemarkeerd window-kopie-item (num_gsets == -1).
fn no654_resolve_copies(sel: *AstNode) -> int64 {
    let i: int64 = 0
    let n: int64 = sel.num_children
    if n > MAX_AST_CHILDREN { n = MAX_AST_CHILDREN }
    let arr654: *AstNode = sel.children
    while i < n {
        let c: *AstNode = ndb_ast_child_at(arr654, i)
        if c.node_type == AST_EXPR_WINDOW {
            if c.num_gsets == 0 - 1 {
                if c.table_name_len > 0 {
                    let mname: *int8 = c.table_name
                    let mlen: int64 = c.table_name_len
                    c.table_name = null_ptr()
                    c.table_name_len = 0
                    if no654_apply(c, mname, mlen) == 0 - 1 {
                        return 0 - 1
                    }
                } else {
                    c.num_gsets = 0
                }
            }
        }
        i = i + 1
    }
    return 0
}

fn no654_fixups_resolve() -> int64 {
    let i: int64 = 0
    while i < g_no654_nfix {
        let base: int64 = g_no654_fix + i * 24
        let fnode: *AstNode = ndb_arr_get(base as *int64, 0) as *AstNode
        let fname: *int8 = ndb_arr_get(base as *int64, 1) as *int8
        let flen: int64 = ndb_arr_get(base as *int64, 2)
        if no654_apply(fnode, fname, flen) == 0 - 1 {
            return 0 - 1
        }
        i = i + 1
    }
    return 0
}

// intern: TABLESAMPLE SYSTEM/BERNOULLI (pct) [REPEATABLE (seed)] —
// clausule-direct na de FROM-bron (vóór JOIN/comma-verwerking). Zet de
// tsamp_-velden op de SELECT-node; executor materialiseert de sample.
// Wordt aangeroepen ná de alias-parse; de bare-alias-tak hierboven is
// gehoed op het woord "tablesample" (PG: gereserveerd achter een bron).
fn noo754_parse_tablesample(p: *SqlParser, node: *AstNode) -> void {
    let tsk: *SqlToken = sql_parser_peek(p)
    if tsk.token_type != TK_IDENTIFIER { return }
    if tsk.text_len != 11 { return }
    if sql_iequals_str(tsk.text, "tablesample", 11) != 1 { return }
    sql_parser_advance(p)  // consume TABLESAMPLE
    let mtk: *SqlToken = sql_parser_peek(p)
    if mtk.token_type != TK_IDENTIFIER && mtk.token_type != TK_KEYWORD {
        sql_parser_set_error(p, "tablesample method must be system or bernoulli")
        return
    }
    let is_sys: int64 = 0
    if mtk.text_len == 6 && sql_iequals_str(mtk.text, "system", 6) == 1 { is_sys = 1 }
    let is_ber: int64 = 0
    if mtk.text_len == 9 && sql_iequals_str(mtk.text, "bernoulli", 9) == 1 { is_ber = 1 }
    if is_sys == 0 && is_ber == 0 {
        sql_parser_set_error(p, "tablesample method bogus does not exist")
        return
    }
    sql_parser_advance(p)  // consume methode
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        sql_parser_set_error(p, "syntax error at near tablesample (expected ( after method)")
        return
    }
    let ptk: *SqlToken = sql_parser_peek(p)
    if ptk.token_type != TK_INTEGER && ptk.token_type != TK_REAL {
        sql_parser_set_error(p, "sample percentage must be between 0 and 100")
        return
    }
    let pct_x10000: int64 = 0
    if ptk.token_type == TK_INTEGER {
        pct_x10000 = ptk.int_val * 10000
    } else {
        pct_x10000 = noo754_real_pct_x10000(ptk.real_val)
    }
    sql_parser_advance(p)  // consume percentage
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        sql_parser_set_error(p, "syntax error at near tablesample (expected ) after percentage)")
        return
    }
    let rtk: *SqlToken = sql_parser_peek(p)
    if rtk.token_type == TK_IDENTIFIER
        && rtk.text_len == 10
        && sql_iequals_str(rtk.text, "repeatable", 10) == 1 {
        sql_parser_advance(p)
        if sql_parser_match_tt(p, TK_LPAREN) == 0 {
            sql_parser_set_error(p, "syntax error at near repeatable (expected ()")
            return
        }
        let sdt: *SqlToken = sql_parser_peek(p)
        if sdt.token_type == TK_INTEGER {
            node.tsamp_seed = sdt.int_val
            node.has_tsamp_seed = 1
            sql_parser_advance(p)
        } else {
            sql_parser_set_error(p, "syntax error at near repeatable (expected integer seed)")
            return
        }
        if sql_parser_match_tt(p, TK_RPAREN) == 0 {
            sql_parser_set_error(p, "syntax error at near repeatable (expected ))")
            return
        }
    }
    node.tsamp_pct_x10000 = pct_x10000
    if is_sys == 1 { node.tsamp_method = 1 } else { node.tsamp_method = 2 }
}


fn sql_parse_select(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_SELECT)  // consume SELECT
    let node: *AstNode = sql_ast_alloc(AST_SELECT)

    // DISTINCT
    if sql_parser_match_kw(p, KW_DISTINCT) {
        node.is_distinct = 1
        // intern: DISTINCT ON (expr, ...) — pg top-1-per-groep selectie.
        // Vóór deze fix derailde de ON-token in de kolom-parse (42601
        // "unexpected token in expression"). Grammar (PG): na DISTINCT
        // volgt optioneel ON, dan een door komma's gescheiden expressie-
        // lijst tussen haakjes. Max 8 keys (self-imposed, zie OrderItem).
        if sql_parser_match_kw(p, KW_ON) {
            if sql_parser_match_tt(p, TK_LPAREN) == 0 {
                sql_parser_set_error(p, "syntax error at or near \"ON\": expected '(' after DISTINCT ON")
                return node
            }
            let don_arr: *AstNode = ndb_arena_alloc(8 * _AST_NODE_BYTES) as *AstNode
            let don_n: int64 = 0
            let don_e: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            ndb_ast_copy_to(don_arr, don_n, don_e)
            don_n = don_n + 1
            while sql_parser_match_tt(p, TK_COMMA) {
                if don_n >= 8 {
                    sql_parser_set_error(p, "DISTINCT ON supports at most 8 expressions")
                    return node
                }
                let don_e2: *AstNode = sql_parse_expr(p)
                if p.error != 0 { return node }
                ndb_ast_copy_to(don_arr, don_n, don_e2)
                don_n = don_n + 1
            }
            if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                sql_parser_set_error(p, "syntax error at or near \"ON\": expected ')' after DISTINCT ON list")
                return node
            }
            node.don_exprs = don_arr
            node.num_distinct_on = don_n
        }
    }

    // Column list
    let col_children: *AstNode = ndb_arena_alloc(MAX_AST_CHILDREN * sizeof(AstNode)) as *AstNode
    let col_count: int64 = 0

    // Parse first column
    if sql_parser_check_tt(p, TK_STAR) {
        let star_node: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
        ndb_ast_copy_to(col_children, col_count, star_node)
        col_count = col_count + 1
        sql_parser_advance(p)
    } else {
        let first_col: *AstNode = sql_parse_expr(p)
        // NOTE: sql_parse_expr may set p.error when it encounters a token
        // it doesn't recognize (e.g. FROM keyword after column name).
        // This is NOT a fatal error for the column parse — continue parsing.
        ndb_ast_copy_to(col_children, col_count, first_col)
        col_count = col_count + 1
        // intern: AS alias vastleggen op het item (i.p.v. weg-skippen) —
        // executor gebruikt het als resultaat-kolomnaam.
        // intern-les: géén out-params via veld-pointers (codegen risico) —
        // alias eerst in locals lezen, daarna veld toekennen.
        // intern: óók impliciete alias (PG: "count(*) n" zonder AS).
        // Clausule-keywords (FROM/WHERE/GROUP/ORDER/...) tokenize als
        // TK_KEYWORD en worden dus nooit als alias geconsumeerd. Vóór deze
        // fix bleef de alias-token liggen -> FROM parsete niet -> de hele
        // query derailde stil naar een garbage-resultaat ([(0,0)]).
        let as906s1: int64 = 0
        if sql_parser_check_kw(p, KW_AS) {
            sql_parser_advance(p)  // consume AS
            as906s1 = 1
        }
        let a_tok: *SqlToken = sql_parser_peek(p)
        if noo906_tok_is_label(a_tok, as906s1) == 1 {
            let al: *AstNode = ndb_ast_child_at(col_children, col_count - 1)
            al.item_alias = a_tok.text
            al.item_alias_len = a_tok.text_len
            sql_parser_advance(p)
        }
    }

    // Additional columns
    while sql_parser_match_tt(p, TK_COMMA) {
        if col_count >= MAX_AST_CHILDREN { break }
        if sql_parser_check_tt(p, TK_STAR) {
            let star_n: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
            ndb_ast_copy_to(col_children, col_count, star_n)
            col_count = col_count + 1
            sql_parser_advance(p)
        } else {
            let col: *AstNode = sql_parse_expr(p)
            // NOTE: non-fatal error from expr parse, continue
            ndb_ast_copy_to(col_children, col_count, col)
            col_count = col_count + 1
            // intern: AS alias vastleggen (zelfde patroon als hierboven)
            // intern: impliciete alias (zonder AS) — zelfde guard-structuur.
            let as906s2: int64 = 0
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)  // consume AS
                as906s2 = 1
            }
            let a_tok2: *SqlToken = sql_parser_peek(p)
            if noo906_tok_is_label(a_tok2, as906s2) == 1 {
                let al2: *AstNode = ndb_ast_child_at(col_children, col_count - 1)
                al2.item_alias = a_tok2.text
                al2.item_alias_len = a_tok2.text_len
                sql_parser_advance(p)
            }
        }
    }

    node.children = col_children
    node.num_children = col_count

    // FROM clause
    if sql_parser_match_kw(p, KW_FROM) {
        let tok: *SqlToken = sql_parser_peek(p)
        if noo906_tok_is_source(tok) == 1 {
            // intern: FROM generate_series(start, stop[, step])
            // Zelfde idioom als derived/VALUES-bronnen: sub-AST op node.left,
            // executor materialiseert via de intern route. Check VÓÓR de
            // gewone tabelnaam-parse: generate_series is geen tabel.
            // intern: FROM jsonb_path_query(j, path) — SRF als rijenbron
            // (zelfde idioom als generate_series intern). Node-type 125,
            // args via .next-chain, int_val = 2.
            // intern: FROM jsonb_each_text(j) / jsonb_array_elements(j)
            // — SRF als rijenbron (zelfde idioom als jsonb_path_query
            // intern hieronder): node-type 125, args via .next-chain;
            // int_val 2 = each_text, 3 = array_elements (executeert in
            // de materialiseer-tak van de 656-SRF's).
            // intern: FROM regexp_matches(s, pat[, flags]) — SRF als
            // rijenbron (zelfde idioom als jsonb_each_text intern):
            // node-type 125, int_val 4, args via .next-chain.
            if tok.text_len == 14 && sql_iequals_str(tok.text, "regexp_matches", 14) == 1 {
                let nxt571: *SqlToken = sql_parser_peek_n(p, 1)
                if nxt571.token_type == TK_LPAREN {
                    sql_parser_advance(p)
                    sql_parser_advance(p)
                    let rm_node: *AstNode = sql_ast_alloc(125)
                    let rm_a1: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    rm_node.left = rm_a1
                    let rm_last: *AstNode = rm_a1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        let rm_a: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        sql_ast_set_next(rm_last, rm_a)
                        rm_last = rm_a
                    }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ) after regexp_matches args")
                        return node
                    }
                    rm_node.int_val = 4
                    // [AS] alias[(col,...)] — zelfde patroon als generate_series
                    let rm906: int64 = 0
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)
                        rm906 = 1
                    }
                    let rm_gt: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(rm_gt, rm906) == 1 {
                        node.from_alias = rm_gt.text
                        node.from_alias_len = rm_gt.text_len
                        sql_parser_advance(p)
                        // col-list op de alias — m(x) — hernoemt de kolom
                        let rmdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                        let rmcols: int64 = sql_parse_values_col_list(p, rmdefs)
                        if rmcols < 0 {
                            sql_parser_set_error(p, "intern: expected ) after regexp_matches column list")
                            return node
                        }
                        if rmcols > 0 {
                            rm_node.col_defs = rmdefs
                            rm_node.num_col_defs = rmcols
                        }
                    }
                    node.left = rm_node
                }
            } else if (tok.text_len == 15 && sql_iequals_str(tok.text, "jsonb_each_text", 15) == 1)
                || (tok.text_len == 20 && sql_iequals_str(tok.text, "jsonb_array_elements", 20) == 1) {
                let is653_each: int64 = 0
                if tok.text_len == 15 { is653_each = 1 }
                let nxt653: *SqlToken = sql_parser_peek_n(p, 1)
                if nxt653.token_type == TK_LPAREN {
                    sql_parser_advance(p)
                    sql_parser_advance(p)
                    let sr_node: *AstNode = sql_ast_alloc(125)
                    let sr_a1: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    sr_node.left = sr_a1
                    let sr_last: *AstNode = sr_a1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        let sr_a: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        sql_ast_set_next(sr_last, sr_a)
                        sr_last = sr_a
                    }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ) after SRF args")
                        return node
                    }
                    if is653_each == 1 { sr_node.int_val = 2 } else { sr_node.int_val = 3 }
                    // [AS] alias
                    let sr906: int64 = 0
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)
                        sr906 = 1
                    }
                    let sr_gt: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(sr_gt, sr906) == 1 {
                        node.from_alias = sr_gt.text
                        node.from_alias_len = sr_gt.text_len
                        sql_parser_advance(p)
                    }
                    node.left = sr_node
                }
            } else if tok.text_len == 6
                && sql_iequals_str(tok.text, "unnest", 6) == 1 {
            // intern: FROM unnest(arr) — SRF-rijenbron (node 126) en
            // FROM generate_subscripts(arr, dim) — SRF-rijenbron (node
            // 127). Zelfde idioom als jsonb_path_query (intern):
            // sub-AST op node.left, args via .next-chain, int_val = n.
            // Executor: ndb646_exec_from_unnest / ndb646_exec_from_gen_subs.
                let nxt646u: *SqlToken = sql_parser_peek_n(p, 1)
                if nxt646u.token_type == TK_LPAREN {
                    sql_parser_advance(p)  // 'unnest'
                    sql_parser_advance(p)  // '('
                    let un_node: *AstNode = sql_ast_alloc(126)
                    let un_a1: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    un_node.left = un_a1
                    let un_last: *AstNode = un_a1
                    let un_cnt: int64 = 1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        let un_a: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        sql_ast_set_next(un_last, un_a)
                        un_last = un_a
                        un_cnt = un_cnt + 1
                    }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ) after unnest args")
                        return node
                    }
                    un_node.int_val = un_cnt
                    let un906: int64 = 0
                    if sql_parser_check_kw(p, KW_AS) { sql_parser_advance(p); un906 = 1 }
                    let un_gt: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(un_gt, un906) == 1 {
                        node.from_alias = un_gt.text
                        node.from_alias_len = un_gt.text_len
                        sql_parser_advance(p)
                    }
                    // intern: WITH ORDINALITY — ordinale kolom toevoegen.
                    // op-flag 1 op node-126; kolomnamen via col_defs (2
                    // namen) — anders default "unnest"/"ordinality" (zonder
                    // alias) resp. <alias>/"ordinality" (met bare alias,
                    // executor-zijde afgehandeld).
                    let wo_tok: *SqlToken = sql_parser_peek(p)
                    if wo_tok.token_type == TK_KEYWORD || wo_tok.token_type == TK_IDENTIFIER {
                        if wo_tok.text_len == 4 && sql_iequals_str(wo_tok.text, "with", 4) == 1 {
                            let wo_n: *SqlToken = sql_parser_peek_n(p, 1)
                            if wo_n.token_type == TK_KEYWORD || wo_n.token_type == TK_IDENTIFIER {
                                if wo_n.text_len == 10 && sql_iequals_str(wo_n.text, "ordinality", 10) == 1 {
                                    sql_parser_advance(p)  // WITH
                                    sql_parser_advance(p)  // ORDINALITY
                                    un_node.op = 1
                                    // [AS alias [(col,col)]] — zelfde idioom als gen_series
                                    let wo906: int64 = 0
                                    if sql_parser_check_kw(p, KW_AS) { sql_parser_advance(p); wo906 = 1 }
                                    let wo_a: *SqlToken = sql_parser_peek(p)
                                    if noo906_tok_is_label(wo_a, wo906) == 1 {
                                        node.from_alias = wo_a.text
                                        node.from_alias_len = wo_a.text_len
                                        sql_parser_advance(p)
                                        let wdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                                        let nwcols: int64 = sql_parse_values_col_list(p, wdefs)
                                        if nwcols < 0 {
                                            sql_parser_set_error(p, "intern: expected ) after ORDINALITY column list")
                                            return node
                                        }
                                        if nwcols > 2 { nwcols = 2 }
                                        if nwcols > 0 {
                                            un_node.col_defs = wdefs
                                            un_node.num_col_defs = nwcols
                                        }
                                    }
                                }
                            }
                        }
                    }
                    node.left = un_node
                }
            } else if tok.text_len == 19
                && sql_iequals_str(tok.text, "generate_subscripts", 19) == 1 {
                let nxt646g: *SqlToken = sql_parser_peek_n(p, 1)
                if nxt646g.token_type == TK_LPAREN {
                    sql_parser_advance(p)  // 'generate_subscripts'
                    sql_parser_advance(p)  // '('
                    let gs_node: *AstNode = sql_ast_alloc(127)
                    let gs_a1: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    gs_node.left = gs_a1
                    let gs_last: *AstNode = gs_a1
                    let gs_cnt: int64 = 1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        let gs_a: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        sql_ast_set_next(gs_last, gs_a)
                        gs_last = gs_a
                        gs_cnt = gs_cnt + 1
                    }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ) after generate_subscripts args")
                        return node
                    }
                    gs_node.int_val = gs_cnt
                    if sql_parser_check_kw(p, KW_AS) { sql_parser_advance(p) }
                    let gs_gt: *SqlToken = sql_parser_peek(p)
                    if gs_gt.token_type == TK_IDENTIFIER {
                        node.from_alias = gs_gt.text
                        node.from_alias_len = gs_gt.text_len
                        sql_parser_advance(p)
                    }
                    node.left = gs_node
                }
            } else if tok.text_len == 16
                && sql_iequals_str(tok.text, "jsonb_path_query", 16) == 1 {
                let nxt656: *SqlToken = sql_parser_peek_n(p, 1)
                if nxt656.token_type == TK_LPAREN {
                    sql_parser_advance(p)  // 'jsonb_path_query'
                    sql_parser_advance(p)  // '('
                    let pq_node: *AstNode = sql_ast_alloc(125)
                    let pq_a1: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    pq_node.left = pq_a1
                    let pq_last: *AstNode = pq_a1
                    let pq_cnt: int64 = 1
                    while sql_parser_match_tt(p, TK_COMMA) {
                        let pq_a: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        sql_ast_set_next(pq_last, pq_a)
                        pq_last = pq_a
                        pq_cnt = pq_cnt + 1
                    }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ) after jsonb_path_query args")
                        return node
                    }
                    // intern: int_val is een 653/571-marker-veld
                    // (2=each_text, 3=array_elements, 4=regexp_matches);
                    // arg-count 2 collideerde daarmee -> verkeerde SRF.
                    // 656-from leest args uit de chain, niet int_val.
                    pq_node.int_val = 0
                    // optionele [AS] alias
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)
                    }
                    let pq_gt: *SqlToken = sql_parser_peek(p)
                    if pq_gt.token_type == TK_IDENTIFIER {
                        node.from_alias = pq_gt.text
                        node.from_alias_len = pq_gt.text_len
                        sql_parser_advance(p)
                    }
                    node.left = pq_node
                    // GEEN return — de rest van de query (WHERE etc.)
                    // moet nog geparst worden; de token-loop hieronder
                    // gaat verder. Maar deze FROM-tak staat in een eigen
                    // if-blok: zet from-bron en breek uit deze tak.
                    // -> we kopiëren het gen_series-gedrag: check of er
                    //    meer tokens komen die we over moeten laten aan
                    //    de algemene loop: daarom geen return.
                }
            } else if tok.text_len == 15 && sql_iequals_str(tok.text, "generate_series", 15) == 1 {
                sql_parser_advance(p)  // consume 'generate_series'
                if sql_parser_match_tt(p, TK_LPAREN) == 0 {
                    sql_parser_set_error(p, "intern: expected ( after generate_series")
                    return node
                }
                let gsub: *AstNode = sql_parse_gen_series_args(p)
                if p.error != 0 { return node }
                // optionele [AS] alias[(col,...)] — zelfde patroon als VALUES
                let gs906: int64 = 0
                if sql_parser_check_kw(p, KW_AS) {
                    sql_parser_advance(p)  // consume AS
                    gs906 = 1
                }
                let gtok: *SqlToken = sql_parser_peek(p)
                if noo906_tok_is_label(gtok, gs906) == 1 {
                    node.from_alias = gtok.text
                    node.from_alias_len = gtok.text_len
                    sql_parser_advance(p)
                    // col-list op de alias — g(n) — wordt de kolomnaam
                    let gdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                    let ngcols: int64 = sql_parse_values_col_list(p, gdefs)
                    if ngcols < 0 {
                        sql_parser_set_error(p, "intern: expected ) after generate_series column list")
                        return node
                    }
                    if ngcols > 0 {
                        gsub.col_defs = gdefs
                        gsub.num_col_defs = ngcols
                    }
                    // intern R1: bare alias ZONDER col-list — PG-semantiek
                    // (orakel :54331 bewezen): de enkele kolom van een SRF
                    // heet dan naar de alias ("SELECT g FROM generate_series
                    // (1,3) AS g" -> kolomnaam "g"; SELECT * idem). De
                    // executor leest kolomnamen uit gast.col_defs — dus bij
                    // geen col-list registreren we de alias als 1-koloms
                    // col-list. Zonder dit zocht de outer query een kolom
                    // "g" in een kolom "generate_series" -> 42703.
                    if ngcols == 0 {
                        if gsub.col_defs == null_ptr() as *ColumnDef {
                            let abase: int64 = gdefs as int64
                            let anptr: *int64 = ndb_ptr_add_bytes(abase, 0) as *int64
                            anptr[0] = gtok.text as int64
                            let alptr: *int64 = ndb_ptr_add_bytes(abase, 8) as *int64
                            alptr[0] = gtok.text_len
                            // type_id/constraints/default_val expliciet op 0
                            let a3: *int64 = ndb_ptr_add_bytes(abase, 16) as *int64
                            a3[0] = 0
                            let a4: *int64 = ndb_ptr_add_bytes(abase, 24) as *int64
                            a4[0] = 0
                            let a5: *int64 = ndb_ptr_add_bytes(abase, 32) as *int64
                            a5[0] = 0
                            gsub.col_defs = gdefs
                            gsub.num_col_defs = 1
                        }
                    }
                }
                node.left = gsub
            } else {
                // intern: generieke functie-rijenbron — ELKE <naam>( ... )
                // in FROM-positie die niet door een SRF-tak hierboven geholpen
                // werd: upper('a') AS f(x), now() d, lpad('a',3,'x') f, etc.
                // De fn-call wordt via sql_parse_expr als AST_EXPR_FUNCTION
                // geparsd (volledige expr-parser, incl. geneste calls) en in
                // een synthetische AST_SELECT gewrapped (zelfde idioom als de
                // intern-syn ~r14312): executor routeert via ndb220_
                // materialize -> ndb_exec_select_no_from; evaluatie, 42883 op
                // onbekende fns en de -2-tekstkanalen zitten daar al. Alias:
                // bare alias -> item_alias op de fn-node (no_from-projectie
                // leest hem; orakel: kolom heet dan naar de alias); col-list
                // f(x) -> col_defs op de syn-top (intern/972 arity-guards +
                // hernoeming in materialize; te-veel namen = 42P10, lege lijst
                // = 42601, conform orakel). Geen alias: kolom heet naar de fn
                // (orakel) — no_from intern-naamgeving dekt dat al.
                let n625_done: int64 = 0
                let nxt625: *SqlToken = sql_parser_peek_n(p, 1)
                if nxt625.token_type == TK_LPAREN {
                    let save625: int64 = p.pos
                    // NIET de fn-naam consumen: sql_parse_expr parst de
                    // <naam>( ... )-vorm zelf (identifier+LPAREN-tak) — bij
                    // advance vóór de call zag de parser alleen '(' en werd
                    // de arg-lijst een geparen-de expr + trailing tokens.
                    let fnode625: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    if fnode625.node_type != AST_EXPR_FUNCTION {
                        // defensief: expr-parser maakte geen fn-node — draai
                        // terug; CTE/tabel-dispatch hieronder doet de rest
                        p.pos = save625
                    } else {
                        let cdefs625: *ColumnDef = null_ptr() as *ColumnDef
                        let ncdefs625: int64 = 0
                        let fa625: int64 = 0
                        if sql_parser_check_kw(p, KW_AS) {
                            sql_parser_advance(p)
                            fa625 = 1
                        }
                        let fatok625: *SqlToken = sql_parser_peek(p)
                        if noo906_tok_is_label(fatok625, fa625) == 1 {
                            node.from_alias = fatok625.text
                            node.from_alias_len = fatok625.text_len
                            sql_parser_advance(p)
                            let fanext625: *SqlToken = sql_parser_peek(p)
                            if fanext625.token_type == TK_LPAREN {
                                // col-list f(x) — hernoemt de kolom
                                cdefs625 = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                                ncdefs625 = sql_parse_values_col_list(p, cdefs625)
                                if ncdefs625 <= 0 {
                                    sql_parser_set_error(p, "intern: expected column name in column alias list")
                                    return node
                                }
                            } else {
                                // bare alias: kolom heet naar de alias
                                fnode625.item_alias = fatok625.text
                                fnode625.item_alias_len = fatok625.text_len
                            }
                        }
                        let syn625: *AstNode = sql_ast_alloc(AST_SELECT)
                        let syn_cols625: *AstNode = ndb_arena_alloc(MAX_AST_CHILDREN * sizeof(AstNode)) as *AstNode
                        ndb_ast_copy_to(syn_cols625, 0, fnode625)
                        syn625.children = syn_cols625
                        syn625.num_children = 1
                        syn625.col_defs = cdefs625
                        syn625.num_col_defs = ncdefs625
                        node.left = syn625
                        n625_done = 1
                    }
                }
                if n625_done == 0 {
                // intern: CTE-referentie — FROM <naam> waar de naam een
                // binding uit de WITH-clausule heeft. PG-semantiek: een
                // CTE-naam schaduwt een bestaande tabel met dezelfde naam
                // (WITH t AS (...) SELECT FROM t = de CTE). Herschrijf naar
                // de bewezen intern derived-table shape (sub-AST op
                // ast.left, from_table leeg) — executor routeert dan via
                // ndb220_materialize.
                let cte_slot: int64 = no224_lookup(tok.text, tok.text_len)
                if cte_slot >= 0 {
                    let bbase: int64 = g_no224_bindings + cte_slot * 40
                    let crec645: int64 = ndb_arr_get(bbase as *int64, 4)
                    if crec645 == 1 && g_no645_inrec == 1 {
                        // intern: recursieve zelf-referentie — executor
                        // levert tabel __ndbrec<slot> tijdens fixpunt.
                        let rn645: *int8 = ndb645_rec_name(cte_slot)
                        node.from_table = rn645
                        node.from_table_len = g_noo645_reclen
                        node.from_alias = tok.text
                        node.from_alias_len = tok.text_len
                        sql_parser_advance(p)
                        let r906: int64 = 0
                        if sql_parser_check_kw(p, KW_AS) {
                            sql_parser_advance(p)
                            r906 = 1
                        }
                        let ratok: *SqlToken = sql_parser_peek(p)
                        if noo906_tok_is_label(ratok, r906) == 1 && no654_at_window_clause(p) == 0 {
                            node.from_alias = ratok.text
                            node.from_alias_len = ratok.text_len
                            sql_parser_advance(p)
                        }
                    } else {
                    let csub: *AstNode = ndb_arr_get(bbase as *int64, 2) as *AstNode
                    no224_mark_used(cte_slot)
                    node.left = csub
                    // alias: default = CTE-naam zelf; expliciete [AS] alias
                    // overschrijft (zelfde veld als tabel-alias).
                    node.from_alias = tok.text
                    node.from_alias_len = tok.text_len
                    sql_parser_advance(p)  // consume CTE-naam
                    // alias: AS <naam> of bare <naam> (zelfde als tabel-tak)
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)
                    }
                    let catok: *SqlToken = sql_parser_peek(p)
                    let is_ts754c: int64 = 0
                    if catok.token_type == TK_IDENTIFIER && catok.text_len == 11 {
                        if sql_iequals_str(catok.text, "tablesample", 11) == 1 { is_ts754c = 1 }
                    }
                    if noo906_tok_is_label(catok, 0) == 1 && is_ts754c == 0 && no654_at_window_clause(p) == 0 && noo1313_tok_opens_fetch(catok, p) == 0 {
                        node.from_alias = catok.text
                        node.from_alias_len = catok.text_len
                        sql_parser_advance(p)
                    }
                    }
                    // intern: TABLESAMPLE op CTE-bron
                    noo754_parse_tablesample(p, node)
                    if p.error != 0 { return node }
                } else {
                // intern: [schema.]tabel — kwalificatie strippen
                let tref_n: *int64 = noodle_alloc(8)
                let tref_l: *int64 = noodle_alloc(8)
                if sql_parse_table_ref(p, tref_n, tref_l) == 1 {
                    node.from_table = tref_n[0] as *int8
                    node.from_table_len = tref_l[0]
                }
                noodle_free(tref_n as int64)
                noodle_free(tref_l as int64)
            // intern: FROM alias — "FROM users u" of "FROM users AS u".
            // Eerst AS OF proberen (time-travel, intern); anders alias
            // als de volgende token een identifier is die géén clausule-
            // keyword opent (WHERE/JOIN/GROUP/ORDER/LIMIT/HAVING/INNER/LEFT/ON).
            if sql_parser_check_kw(p, KW_AS) {
                // kan AS OF of AS <alias> zijn — kijk 2 tokens vooruit
                let save_pos: int64 = p.pos
                sql_parser_advance(p)  // consume AS
                if sql_parser_check_kw(p, KW_OF) {
                    // AS OF time-travel — terugdraaien, wordt hieronder afgehandeld
                    p.pos = save_pos
                } else {
                    let atok: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(atok, 1) == 1 {
                        node.from_alias = atok.text
                        node.from_alias_len = atok.text_len
                        sql_parser_advance(p)
                    }
                }
            } else {
                let itok: *SqlToken = sql_parser_peek(p)
                // intern: "tablesample" is hier géén alias (PG-reserveert
                // het woord achter een FROM-bron) — clausule-parse doet de
                // consumptie.
                let is_ts754: int64 = 0
                if itok.token_type == TK_IDENTIFIER && itok.text_len == 11 {
                    if sql_iequals_str(itok.text, "tablesample", 11) == 1 { is_ts754 = 1 }
                }
                if noo906_tok_is_label(itok, 0) == 1 && is_ts754 == 0 && no654_at_window_clause(p) == 0 && noo1313_tok_opens_fetch(itok, p) == 0 {
                    node.from_alias = itok.text
                    node.from_alias_len = itok.text_len
                    sql_parser_advance(p)
                }
            }
            // intern: TABLESAMPLE-clausule (na tabelnaam/alias)
            noo754_parse_tablesample(p, node)
            if p.error != 0 { return node }
            }  // sluit intern else-tak (gewone tabelnaam)
            }  // intern: sluit if n625_done == 0 (CTE/tabel-pad)
            }  // sluit else van generate_series-check (intern)
        } else {
            // intern: derived table — FROM ( SELECT ... ) [AS] alias
            // Vóór deze fix: alleen TK_IDENTIFIER werd geaccepteerd; bij
            // FROM ( bleef from_table leeg -> executor behandelde de query
            // als FROM-loos -> STIL 0 rijen (geen error). Nu: parse de
            // subquery als eigen SELECT-AST en hang die aan ast.left (vrij
            // veld op AST_SELECT: UNION gebruikt een aparte AST_UNION node,
            // EXPLAIN gebruikt left/right op z'n eigen node-type).
            if tok.token_type == TK_LPAREN {
                sql_parser_advance(p)  // consume '('
                let save2: int64 = p.pos
                // intern: ook GEHAAKTE body-start "((A) UNION (B))" —
                // sql620_parse_subquery delegeert naar noo719_parse_arm.
                let g761a: *SqlToken = sql_parser_peek(p)
                // intern: óók WITH als derived-body-start — body via
                // noo1105_subquery_with (binds + body + sluitende ')').
                if sql_parser_check_kw(p, KW_WITH) == 1 {
                    let dsub1105: *AstNode = noo1105_subquery_with(p)
                    if dsub1105 == null_ptr() { return node }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "expected ) after derived table subquery")
                        return node
                    }
                    node.left = dsub1105
                    // optionele [AS] alias + intern col-list (zelfde
                    // idioom als de SELECT-derived-tak hieronder).
                    let dtw906: int64 = 0
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)  // consume AS
                        dtw906 = 1
                    }
                    let dtwtok: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(dtwtok, dtw906) == 1 {
                        node.from_alias = dtwtok.text
                        node.from_alias_len = dtwtok.text_len
                        sql_parser_advance(p)
                        let dw749next: *SqlToken = sql_parser_peek(p)
                        if dw749next.token_type == TK_LPAREN {
                            let dw749defs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                            let ndw749: int64 = sql_parse_values_col_list(p, dw749defs)
                            if ndw749 <= 0 {
                                sql_parser_set_error(p, "intern: expected column name in column alias list")
                                return node
                            }
                            dsub1105.col_defs = dw749defs
                            dsub1105.num_col_defs = ndw749
                        }
                    }
                } else {
                    p.pos = p.pos  // intern: WITH-else valt door naar originele SELECT/VALUES-tak hieronder
                    if sql_parser_check_kw(p, KW_SELECT) == 1 || g761a.token_type == TK_LPAREN {
                    // intern: via sql620_parse_subquery — vangt ook
                    // UNION/INTERSECT/EXCEPT in de derived-table-body.
                    let sub: *AstNode = sql620_parse_subquery(p)
                    if p.error != 0 { return node }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "expected ) after derived table subquery")
                        return node
                    }
                    node.left = sub
                    // optionele [AS] alias — zelfde patroon als tabel-alias
                    let dt906: int64 = 0
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)  // consume AS
                        dt906 = 1
                    }
                    let dtok: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(dtok, dt906) == 1 {
                        node.from_alias = dtok.text
                        node.from_alias_len = dtok.text_len
                        sql_parser_advance(p)
                        // intern: kolom-alias-lijst op de derived-table-
                        // alias — t(v) / t(a,b) — hernoemt de output-kolommen
                        // (PG-semantiek). Zelfde idioom als de VALUES-tak
                        // (intern, r.10615+) en de CTE-comma-tak (intern):
                        // col-list op de SUB-node; executor-side hernoemt
                        // ndb220_materialize (intern-pad, r.50489): exacte
                        // match = volledige hernoeming, K < ncols = legale
                        // prefix-hernoeming, K > ncols = luid 42601.
                        // Lege lijst t() = syntax error (orakel PG18.1).
                        let d749next: *SqlToken = sql_parser_peek(p)
                        if d749next.token_type == TK_LPAREN {
                            let d749defs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                            let nd749: int64 = sql_parse_values_col_list(p, d749defs)
                            if nd749 <= 0 {
                                // -1 = kapotte lijst; 0 = lege lijst t() —
                                // beide syntax error conform orakel
                                sql_parser_set_error(p, "intern: expected column name in column alias list")
                                return node
                            }
                            sub.col_defs = d749defs
                            sub.num_col_defs = nd749
                        }
                    }
                } else {
                    if sql_parser_check_kw(p, KW_VALUES) {
                        // intern: FROM ( VALUES ... ) [AS] alias[(col,...)]
                        // — derived rijenbron. Zelfde shape als derived
                        // SELECT: sub-AST op ast.left, executor routeert
                        // via de intern materialisatie.
                        let vsub: *AstNode = sql_parse_values_stmt(p)
                        if p.error != 0 { return node }
                        // intern: set-op-keten binnen de derived-parens
                        // (orakel PG18.1: "SELECT * FROM (VALUES (1) UNION
                        // SELECT 2) t" -> 2 rijen). Kolomnamen: de compound
                        // -top heeft géén col_defs, maar ndb_exec_values
                        // genereert zelf "column1..columnN" en de executor
                        // neemt compound-namen van de linker-resultset;
                        // een alias-col-list hieronder landt op de compound-
                        // top die ndb220_materialize leest — beiden correct.
                        let nt679b: *SqlToken = sql_parser_peek(p)
                        if nt679b.token_type == TK_KEYWORD {
                            if nt679b.keyword_id == KW_UNION || nt679b.keyword_id == KW_INTERSECT || nt679b.keyword_id == KW_EXCEPT {
                                vsub = sql679_chain_setops(p, vsub)
                                if p.error != 0 { return node }
                            }
                        }
                        if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                            sql_parser_set_error(p, "expected ) after derived VALUES")
                            return node
                        }
                        let vt906: int64 = 0
                        if sql_parser_check_kw(p, KW_AS) {
                            sql_parser_advance(p)  // consume AS
                            vt906 = 1
                        }
                        let vtok: *SqlToken = sql_parser_peek(p)
                        if noo906_tok_is_label(vtok, vt906) == 1 {
                            node.from_alias = vtok.text
                            node.from_alias_len = vtok.text_len
                            sql_parser_advance(p)
                            // intern: col-list op de alias — t(n, c) —
                            // wordt de kolomnaamlijst van de VALUES-rijen
                            // (op de sub-node; veld is vrij op AST_VALUES).
                            let vdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                            let nvcols: int64 = sql_parse_values_col_list(p, vdefs)
                            if nvcols < 0 {
                                sql_parser_set_error(p, "expected ) after VALUES column list")
                                return node
                            }
                            if nvcols > 0 {
                                vsub.col_defs = vdefs
                                vsub.num_col_defs = nvcols
                            }
                        }
                        node.left = vsub
                    } else {
                        p.pos = save2  // geen SELECT/VALUES in de parens
                        sql_parser_set_error(p, "expected table name or (SELECT ...) in FROM")
                        return node
                    }
                }
                }  // intern: sluit WITH-else (FROM-derived)
            }
        }
    }

    // intern: AS OF <txn_id> — time-travel query
    // Syntax: SELECT ... FROM table AS OF <integer>
    // The integer is a transaction snapshot ID from ndb_mvcc_get_txn_counter()
    if sql_parser_match_kw(p, KW_AS) {
        if sql_parser_match_kw(p, KW_OF) {
            let asof_tok: *SqlToken = sql_parser_peek(p)
            if asof_tok.token_type == TK_INTEGER {
                node.asof_val = asof_tok.int_val
                node.has_asof = 1
                sql_parser_advance(p)
            }
        }
    }

    // intern-restant: comma-join vóór JOIN/CROSS-clausules. De comma-while
    // staat ná de join-while, dus "FROM a, b CROSS JOIN c" liet de CROSS
    // liggen -> intern 42601 (vóór intern: STIL gedropt = S-klasse).
    // Fix: herhaal de join+comma-verwerking zolang er ná de comma's weer
    // join-keywords volgen (PG staat comma/join in willekeurige volgorde).
    // Terminatie: elke herhaling consumeert minstens één join-clause.
    let noo376_from_again: int64 = 1
    while noo376_from_again == 1 {
        noo376_from_again = 0

    // JOIN clause(s)
    // intern: FULL/RIGHT [OUTER] JOIN + LEFT OUTER JOIN. OUTER is puur
    // decoratief. jtype: 1=inner, 2=left, 3=full, 4=right. Vóór deze fix
    // waren FULL/RIGHT/OUTER géén keywords -> join-clause stil gedropt en
    // trailing tokens genegeerd (stille verkeerde data).
    while sql_parser_check_kw(p, KW_INNER) || sql_parser_check_kw(p, KW_JOIN) || sql_parser_check_kw(p, KW_LEFT) || sql_parser_check_kw(p, KW_RIGHT) || sql_parser_check_kw(p, KW_FULL) || sql_parser_check_kw(p, KW_CROSS) || sql_parser_check_kw(p, KW_NATURAL) {  // intern CROSS + intern NATURAL erbij
        let jtype: int64 = 1  // default inner
        // intern: NATURAL [INNER|LEFT|RIGHT|FULL] JOIN — vlag vóór de
        // jtype-bepaling zetten (PG-grammatica: NATURAL gaat vóór het
        // join-type). Sentinel = num_join_using == -1: executor desugart
        // naar het USING-pad (kolom-intersectie op runtime-schema).
        let noo718_natural: int64 = 0
        if sql_parser_match_kw(p, KW_NATURAL) {
            noo718_natural = 1
            node.num_join_using = 0 - 1
        }
        if sql_parser_match_kw(p, KW_LEFT) {
            jtype = 2
            sql_parser_match_kw(p, KW_OUTER)  // LEFT [OUTER] JOIN
        }
        if sql_parser_match_kw(p, KW_RIGHT) {
            jtype = 4
            sql_parser_match_kw(p, KW_OUTER)  // RIGHT [OUTER] JOIN
        }
        if sql_parser_match_kw(p, KW_FULL) {
            jtype = 3
            sql_parser_match_kw(p, KW_OUTER)  // FULL [OUTER] JOIN
        }
        sql_parser_match_kw(p, KW_CROSS)      // intern: CROSS JOIN — cartesian (join_on blijft null)
        sql_parser_match_kw(p, KW_INNER)
        if sql_parser_match_kw(p, KW_JOIN) {
            // intern: LATERAL — tekst-match (géén keyword; kolomnaam
            // 'lateral' blijft identifier, intern-veilig). Sentinel
            // num_join_using = -2 markeert de LATERAL-derived join.
            let lat645: *SqlToken = sql_parser_peek(p)
            let noo645_lateral: int64 = 0
            if lat645.token_type == TK_IDENTIFIER {
                if lat645.text_len == 7 {
                    if sql_iequals_str(lat645.text, "lateral", 7) == 1 {
                        noo645_lateral = 1
                        sql_parser_advance(p)
                    }
                }
            }
            if noo645_lateral == 1 {
                let lpeek645: *SqlToken = sql_parser_peek(p)
                if lpeek645.token_type != TK_LPAREN {
                    // intern: identifier + ( = fn-rijenbron (JOIN LATERAL
                    // upper('a') AS f) — géén fout; de intern-tak in de
                    // identifier-ladder hieronder pakt hem mét de LATERAL-
                    // sentinel. Alleen echte non-'(' vormen blijven fout.
                    if lpeek645.token_type != TK_IDENTIFIER {
                        sql_parser_set_error(p, "intern: expected ( after LATERAL")
                        return node
                    }
                    let lafn1142: *SqlToken = sql_parser_peek_n(p, 1)
                    if lafn1142.token_type != TK_LPAREN {
                        sql_parser_set_error(p, "intern: expected ( after LATERAL")
                        return node
                    }
                }
                node.num_join_using = 0 - 2
            }
            // intern: JOIN ( SELECT ... ) alias — derived join-table.
            // Vóór deze fix: '(' geen TK_IDENTIFIER -> join_table leeg ->
            // executor deed alsof er geen JOIN was (stil geen join =
            // verkeerde resultaten).
            let jpeek: *SqlToken = sql_parser_peek(p)
            if jpeek.token_type == TK_LPAREN {
                // intern r4: node.right al bezet (eerdere derived-bron via
                // comma/CTE/SRF) — overschrijven = STIL verliezen van die
                // bron (bewezen: FROM t, (VALUES..) b CROSS JOIN (VALUES..) c
                // gaf 3 kolommen i.p.v. 4). Luid weigeren, zelfde policy
                // als de comma-positie (max 1 derived-bron op node.right).
                if node.right != null_ptr() {
                    sql_parser_set_error(p, "intern: too many derived sources (max 1)")
                    return node
                }
                sql_parser_advance(p)  // consume '('
                // intern: ook GEHAAKTE body-start "((A) UNION (B))" —
                // sql620_parse_subquery delegeert naar noo719_parse_arm.
                let g761b: *SqlToken = sql_parser_peek(p)
                // intern: óók WITH als JOIN-derived-body-start —
                // helper doet binds+body+')'.
                if sql_parser_check_kw(p, KW_WITH) == 1 {
                    let jsub1105: *AstNode = noo1105_subquery_with(p)
                    if jsub1105 == null_ptr() { return node }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "expected ) after derived join table subquery")
                        return node
                    }
                    node.right = jsub1105
                    node.join_type = jtype  // intern: executor-lezer
                    // optionele [AS] alias + intern col-list (zelfde
                    // idioom als de SELECT-derived join-tak hieronder).
                    let jw906: int64 = 0
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)
                        jw906 = 1
                    }
                    let jwt2: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(jwt2, jw906) == 1 {
                        node.join_alias = jwt2.text
                        node.join_alias_len = jwt2.text_len
                        sql_parser_advance(p)
                        let jw749next: *SqlToken = sql_parser_peek(p)
                        if jw749next.token_type == TK_LPAREN {
                            let jw749defs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                            let jnw749: int64 = sql_parse_values_col_list(p, jw749defs)
                            if jnw749 <= 0 {
                                sql_parser_set_error(p, "intern: expected column name in column alias list")
                                return node
                            }
                            jsub1105.col_defs = jw749defs
                            jsub1105.num_col_defs = jnw749
                        }
                    }
                    // ON/USING direct mee (join-clause hoort bij deze bron)
                    if sql_parser_match_kw(p, KW_ON) {
                        node.join_on = sql_parse_expr(p)
                        if p.error != 0 { return node }
                    }
                    if sql_parser_match_kw(p, KW_USING) {
                        sql_parse_join_using(p, node)
                        if p.error != 0 { return node }
                    }
                } else {
                if sql_parser_check_kw(p, KW_SELECT) == 1 || g761b.token_type == TK_LPAREN {
                    // intern: idem — set-ops in de join-derived body.
                    let jsub: *AstNode = sql620_parse_subquery(p)
                    if p.error != 0 { return node }
                    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                        sql_parser_set_error(p, "expected ) after derived join table subquery")
                        return node
                    }
                    node.right = jsub
                    node.join_type = jtype  // intern: zonder dit sloeg de executor de join stilletjes over
                    // optionele [AS] alias
                    let j2906: int64 = 0
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)
                        j2906 = 1
                    }
                    let jt2: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(jt2, j2906) == 1 {
                        node.join_alias = jt2.text
                        node.join_alias_len = jt2.text_len
                        sql_parser_advance(p)
                        // intern: kolom-alias-lijst op de join-derived alias
                        // — d(a) — zelfde idioom als de FROM-positie (zie
                        // boven): col-list op de sub-node; executor hernoemt
                        // in ndb220_materialize. Lege lijst = syntax error.
                        let j749next: *SqlToken = sql_parser_peek(p)
                        if j749next.token_type == TK_LPAREN {
                            let j749defs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                            let jn749: int64 = sql_parse_values_col_list(p, j749defs)
                            if jn749 <= 0 {
                                sql_parser_set_error(p, "intern: expected column name in column alias list")
                                return node
                            }
                            jsub.col_defs = j749defs
                            jsub.num_col_defs = jn749
                        }
                    }
                    if sql_parser_match_kw(p, KW_ON) {
                        node.join_on = sql_parse_expr(p)
                        if p.error != 0 { return node }
                    }
                    // intern: derived join + USING — zeldzaam maar legaal.
                    if sql_parser_match_kw(p, KW_USING) {
                        sql_parse_join_using(p, node)
                        if p.error != 0 { return node }
                    }
                } else {
                    if sql_parser_check_kw(p, KW_VALUES) {
                        // intern: JOIN ( VALUES ... ) [AS] alias[(col,...)]
                        // — derived rijenbron in de join-positie. Zelfde
                        // shape als derived SELECT: sub-AST op node.right,
                        // executor routeert via intern materialisatie.
                        let jvsub: *AstNode = sql_parse_values_stmt(p)
                        if p.error != 0 { return node }
                        if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                            sql_parser_set_error(p, "expected ) after derived join VALUES")
                            return node
                        }
                        node.right = jvsub
                        node.join_type = jtype
                        // optionele [AS] alias + col-list
                        let jv906: int64 = 0
                        if sql_parser_check_kw(p, KW_AS) {
                            sql_parser_advance(p)
                            jv906 = 1
                        }
                        let jvtok: *SqlToken = sql_parser_peek(p)
                        if noo906_tok_is_label(jvtok, jv906) == 1 {
                            node.join_alias = jvtok.text
                            node.join_alias_len = jvtok.text_len
                            sql_parser_advance(p)
                            let jvdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                            let jnvcols: int64 = sql_parse_values_col_list(p, jvdefs)
                            if jnvcols < 0 {
                                sql_parser_set_error(p, "expected ) after VALUES column list")
                                return node
                            }
                            if jnvcols > 0 {
                                jvsub.col_defs = jvdefs
                                jvsub.num_col_defs = jnvcols
                            }
                        }
                        if sql_parser_match_kw(p, KW_ON) {
                            node.join_on = sql_parse_expr(p)
                            if p.error != 0 { return node }
                        }
                        // intern: derived VALUES join + USING
                        if sql_parser_match_kw(p, KW_USING) {
                            sql_parse_join_using(p, node)
                            if p.error != 0 { return node }
                        }
                    } else {
                        sql_parser_set_error(p, "expected SELECT in derived join table")
                        return node
                    }
                }
                }  // intern: sluit WITH-else (JOIN-derived)
            } else {
            let jtok: *SqlToken = sql_parser_peek(p)
            if noo906_tok_is_source(jtok) == 1 {
                // intern: 2e+ JOIN op een basistabel. Vóór deze fix
                // overschreef de 2e JOIN-clause join_table/join_alias/
                // join_on stil: alias 'a' werd onbekend (42703 bij
                // GROUP BY/WHERE) en gekwalificeerde refs vielen terug op
                // primary (stil verkeerde data: a.id == m.id, live P1).
                // Desugar (relatie-algebra: A JOIN B ON p JOIN C ON q
                // == A,B,C WHERE p AND q): INNER/CROSS op positie 3+ ->
                // intern extra-slot + ON-conjunct in WHERE. LEFT/RIGHT/
                // FULL op 3+ = outer-join-keten -> luid geweigerd (de
                // intern odometer kent geen per-extra outer-vulling;
                // stil val-terug = stille data-corruptie, dat nooit).
                if node.join_table_len > 0 {
                    if noo718_natural == 1 {
                        // intern: NATURAL op join-positie 3+ — de
                        // natural-pairing moet tegen de LAATSTE tabel in
                        // de keten; de intern extra-slot desugar kent
                        // géén natural-variant. Luid weigeren (intern-
                        // patroon), nooit stil cross.
                        sql_parser_set_error(p, "NATURAL join on join position 3+ not supported; use explicit ON")
                        return node
                    }
                    if jtype == 2 || jtype == 3 || jtype == 4 {
                        sql_parser_set_error(p, "intern: OUTER join (LEFT/RIGHT/FULL) on join position 3+ not supported; use inner joins")
                        return node
                    }
                    if node.num_extra_tables < 4 {
                        if node.extra_tables == null_ptr() as *int64 {
                            node.extra_tables = ndb_arena_alloc(4 * 16) as *int64
                            node.extra_aliases = ndb_arena_alloc(4 * 16) as *int64
                            let ez2: int64 = 0
                            while ez2 < 8 {
                                ndb_arr_set(node.extra_tables, ez2, 0)
                                ndb_arr_set(node.extra_aliases, ez2, 0)
                                ez2 = ez2 + 1
                            }
                        }
                        let slot2: int64 = node.num_extra_tables
                        // intern: [schema.]tabel — kwalificatie strippen
                        let jx_tn: *int64 = noodle_alloc(8)
                        let jx_tl: *int64 = noodle_alloc(8)
                        if sql_parse_table_ref(p, jx_tn, jx_tl) == 1 {
                            ndb_arr_set(node.extra_tables, slot2 * 2, jx_tn[0])
                            ndb_arr_set(node.extra_tables, slot2 * 2 + 1, jx_tl[0])
                        }
                        noodle_free(jx_tn as int64)
                        noodle_free(jx_tl as int64)
                        // optionele alias (met of zonder AS) — zelfde
                        // patroon als comma-join hieronder.
                        if sql_parser_check_kw(p, KW_AS) {
                            sql_parser_advance(p)
                            let jat2: *SqlToken = sql_parser_peek(p)
                            if noo906_tok_is_label(jat2, 1) == 1 {
                                ndb_arr_set(node.extra_aliases, slot2 * 2, jat2.text as int64)
                                ndb_arr_set(node.extra_aliases, slot2 * 2 + 1, jat2.text_len)
                                sql_parser_advance(p)
                            }
                        } else {
                            let jit2: *SqlToken = sql_parser_peek(p)
                            if noo906_tok_is_label(jit2, 0) == 1 && noo1313_tok_opens_fetch(jit2, p) == 0 {
                                ndb_arr_set(node.extra_aliases, slot2 * 2, jit2.text as int64)
                                ndb_arr_set(node.extra_aliases, slot2 * 2 + 1, jit2.text_len)
                                sql_parser_advance(p)
                            }
                        }
                        node.num_extra_tables = slot2 + 1
                        // ON-conditie -> WHERE-conjunct (inner-join-
                        // equivalent via conjunctie; zie desugar-opmerking).
                        if sql_parser_match_kw(p, KW_ON) {
                            let on_expr2: *AstNode = sql_parse_expr(p)
                            if p.error != 0 { return node }
                            if node.where_expr == null_ptr() as *AstNode {
                                node.where_expr = on_expr2
                            } else {
                                let and_node: *AstNode = sql_ast_alloc(AST_EXPR_AND)
                                and_node.left = node.where_expr
                                and_node.right = on_expr2
                                node.where_expr = and_node
                            }
                        }
                        // intern: USING op extra-tabel-positie (3+). De
                        // desugar-helper bouwt qualified refs — die lossen
                        // in de executor op via ndb_join_side_for. Voor de
                        // inner-join-equivalentie geldt hier hetzelfde
                        // desugar-argument als bij ON hierboven: de
                        // equijoin-conjunct gaat de WHERE in.
                        if sql_parser_match_kw(p, KW_USING) {
                            // tijdelijke node voor de desugar-bouw
                            let utmp: *AstNode = sql_ast_alloc(AST_SELECT)
                            utmp.from_table = node.from_table
                            utmp.from_table_len = node.from_table_len
                            utmp.from_alias = node.from_alias
                            utmp.from_alias_len = node.from_alias_len
                            utmp.join_table = ndb_arr_get(node.extra_tables, slot2 * 2) as *int8
                            utmp.join_table_len = ndb_arr_get(node.extra_tables, slot2 * 2 + 1)
                            utmp.join_alias = null
                            utmp.join_alias_len = 0
                            let ealias_ptr: int64 = ndb_arr_get(node.extra_aliases, slot2 * 2)
                            if ealias_ptr != 0 {
                                utmp.join_alias = ealias_ptr as *int8
                                utmp.join_alias_len = ndb_arr_get(node.extra_aliases, slot2 * 2 + 1)
                            }
                            sql_parse_join_using(p, utmp)
                            if p.error != 0 { return node }
                            let uexpr: *AstNode = utmp.join_on
                            if node.where_expr == null_ptr() as *AstNode {
                                node.where_expr = uexpr
                            } else {
                                let uand: *AstNode = sql_ast_alloc(AST_EXPR_AND)
                                uand.left = node.where_expr
                                uand.right = uexpr
                                node.where_expr = uand
                            }
                        }
                    } else {
                        sql_parser_set_error(p, "too many tables in FROM (max 6)")
                        return node
                    }
                } else {
                // intern: JOIN generate_series(start, stop[, step])
                // [AS] alias[(col)] — set-returning functie in de join-
                // positie. Zelfde shape: sub-AST op node.right, executor
                // routeert via de intern derived-join materialisatie.
                if jtok.text_len == 15 && sql_iequals_str(jtok.text, "generate_series", 15) == 1 {
                    sql_parser_advance(p)  // consume 'generate_series'
                    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
                        sql_parser_set_error(p, "intern: expected ( after generate_series in JOIN")
                        return node
                    }
                    let jgsub: *AstNode = sql_parse_gen_series_args(p)
                    if p.error != 0 { return node }
                    node.right = jgsub
                    node.join_type = jtype
                    // optionele [AS] alias + col-list (g(n))
                    if sql_parser_check_kw(p, KW_AS) {
                        sql_parser_advance(p)
                    }
                    let jgtok: *SqlToken = sql_parser_peek(p)
                    if jgtok.token_type == TK_IDENTIFIER {
                        node.join_alias = jgtok.text
                        node.join_alias_len = jgtok.text_len
                        sql_parser_advance(p)
                        let jgdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                        let jng: int64 = sql_parse_values_col_list(p, jgdefs)
                        if jng < 0 {
                            sql_parser_set_error(p, "intern: expected ) after generate_series column list")
                            return node
                        }
                        if jng > 0 {
                            jgsub.col_defs = jgdefs
                            jgsub.num_col_defs = jng
                        }
                        // intern R1 (join-variant): bare alias zonder
                        // col-list -> kolomnaam = alias (zelfde PG-semantiek
                        // als de FROM-positie; zie daar voor uitleg).
                        if jng == 0 {
                            if jgsub.col_defs == null_ptr() as *ColumnDef {
                                let jbase: int64 = jgdefs as int64
                                let jn1: *int64 = ndb_ptr_add_bytes(jbase, 0) as *int64
                                jn1[0] = jgtok.text as int64
                                let jn2: *int64 = ndb_ptr_add_bytes(jbase, 8) as *int64
                                jn2[0] = jgtok.text_len
                                let jn3: *int64 = ndb_ptr_add_bytes(jbase, 16) as *int64
                                jn3[0] = 0
                                let jn4: *int64 = ndb_ptr_add_bytes(jbase, 24) as *int64
                                jn4[0] = 0
                                let jn5: *int64 = ndb_ptr_add_bytes(jbase, 32) as *int64
                                jn5[0] =0
                                jgsub.col_defs = jgdefs
                                jgsub.num_col_defs = 1
                            }
                        }
                    }
                    if sql_parser_match_kw(p, KW_ON) {
                        node.join_on = sql_parse_expr(p)
                        if p.error != 0 { return node }
                    }
                    // intern: generate_series join + USING
                    if sql_parser_match_kw(p, KW_USING) {
                        sql_parse_join_using(p, node)
                        if p.error != 0 { return node }
                    }
                } else {
                // intern: generieke functie-rijenbron in de JOIN-positie —
                // ELKE <naam>( ... ) die niet door de generate_series-tak
                // ging (upper('a') AS f / f(x), lpad(..) g, now() d, ...).
                // Zelfde patroon als de intern FROM-tak (2c7c1f6fe): fn via
                // sql_parse_expr als AST_EXPR_FUNCTION parsen en in een
                // synthetische AST_SELECT wrappen op node.right; executor
                // routeert via ndb_exec_derived_join -> ndb220_materialize
                // -> ndb_exec_select_no_from (evaluatie + 42883 op onbekende
                // fns zit daar al). Alias via join_alias (qualified refs);
                // col-list f(x) -> col_defs op de syn-top (intern/972
                // arity-guards in materialize: te-veel namen = 42P10, te-
                // weinig = legale prefix-hernoeming, conform orakel).
                let n1142_done: int64 = 0
                let nxt1142: *SqlToken = sql_parser_peek_n(p, 1)
                if nxt1142.token_type == TK_LPAREN {
                    let save1142: int64 = p.pos
                    // fn-naam NIET consumen: sql_parse_expr parst
                    // <naam>( ... ) zelf (identifier+LPAREN-tak).
                    let fnode1142: *AstNode = sql_parse_expr(p)
                    if p.error != 0 { return node }
                    if fnode1142.node_type != AST_EXPR_FUNCTION {
                        // defensief: geen fn-node -> terugdraaien; de
                        // CTE/tabel-dispatch hieronder doet de rest
                        p.pos = save1142
                    } else {
                        if node.right != null_ptr() {
                            sql_parser_set_error(p, "intern: too many derived sources (max 1)")
                            return node
                        }
                        let cdefs1142: *ColumnDef = null_ptr() as *ColumnDef
                        let ncdefs1142: int64 = 0
                        let fa1142: int64 = 0
                        if sql_parser_check_kw(p, KW_AS) {
                            sql_parser_advance(p)
                            fa1142 = 1
                        }
                        let fatok1142: *SqlToken = sql_parser_peek(p)
                        if noo906_tok_is_label(fatok1142, fa1142) == 1 {
                            node.join_alias = fatok1142.text
                            node.join_alias_len = fatok1142.text_len
                            sql_parser_advance(p)
                            let fanext1142: *SqlToken = sql_parser_peek(p)
                            if fanext1142.token_type == TK_LPAREN {
                                // col-list f(x)
                                cdefs1142 = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                                ncdefs1142 = sql_parse_values_col_list(p, cdefs1142)
                                if ncdefs1142 <= 0 {
                                    sql_parser_set_error(p, "intern: expected column name in column alias list")
                                    return node
                                }
                            } else {
                                // bare alias: kolom heet naar de alias (orakel
                                // J1/J4/J12/J14) — intern-idioom: item_alias
                                // op de fn-node; de no_from-projectie leest
                                // hem bij het kolom-noemen.
                                fnode1142.item_alias = fatok1142.text
                                fnode1142.item_alias_len = fatok1142.text_len
                            }
                        }
                        let syn1142: *AstNode = sql_ast_alloc(AST_SELECT)
                        let syn_cols1142: *AstNode = ndb_arena_alloc(MAX_AST_CHILDREN * sizeof(AstNode)) as *AstNode
                        ndb_ast_copy_to(syn_cols1142, 0, fnode1142)
                        syn1142.children = syn_cols1142
                        syn1142.num_children = 1
                        syn1142.col_defs = cdefs1142
                        syn1142.num_col_defs = ncdefs1142
                        node.right = syn1142
                        node.join_type = jtype
                        if sql_parser_match_kw(p, KW_ON) {
                            node.join_on = sql_parse_expr(p)
                            if p.error != 0 { return node }
                        }
                        if sql_parser_match_kw(p, KW_USING) {
                            sql_parse_join_using(p, node)
                            if p.error != 0 { return node }
                        }
                        n1142_done = 1
                    }
                }
                if n1142_done == 0 {
                // intern: JOIN <cte-naam> — herschrijf naar de derived-join
                // shape (sub-AST op node.right + join_type) zodat de
                // executor via ndb_exec_derived_join materialiseert.
                let jcte: int64 = no224_lookup(jtok.text, jtok.text_len)
                if jcte >= 0 {
                    let jbbase: int64 = g_no224_bindings + jcte * 40  // intern p22: stride was 32 (pre-p14), slots zijn 40B
                    let jcsub: *AstNode = ndb_arr_get(jbbase as *int64, 2) as *AstNode
                    no224_mark_used(jcte)
                    node.right = jcsub
                    node.join_type = jtype  // intern-idioom
                    node.join_alias = jtok.text
                    node.join_alias_len = jtok.text_len
                    sql_parser_advance(p)  // consume CTE-naam
                    if sql_parser_match_kw(p, KW_ON) {
                        node.join_on = sql_parse_expr(p)
                        if p.error != 0 { return node }
                    }
                    // intern: CTE-join + USING
                    if sql_parser_match_kw(p, KW_USING) {
                        sql_parse_join_using(p, node)
                        if p.error != 0 { return node }
                    }
                } else {
                // intern: [schema.]tabel — kwalificatie strippen
                let jt_tn: *int64 = noodle_alloc(8)
                let jt_tl: *int64 = noodle_alloc(8)
                if sql_parse_table_ref(p, jt_tn, jt_tl) == 1 {
                    node.join_table = jt_tn[0] as *int8
                    node.join_table_len = jt_tl[0]
                    node.join_type = jtype
                }
                noodle_free(jt_tn as int64)
                noodle_free(jt_tl as int64)
                if sql_parser_match_kw(p, KW_AS) {
                    let ja_tok: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(ja_tok, 1) == 1 {
                        node.join_alias = ja_tok.text
                        node.join_alias_len = ja_tok.text_len
                        sql_parser_advance(p)
                    }
                } else {
                    let ji_tok: *SqlToken = sql_parser_peek(p)
                    if noo906_tok_is_label(ji_tok, 0) == 1 && noo1313_tok_opens_fetch(ji_tok, p) == 0 {
                        node.join_alias = ji_tok.text
                        node.join_alias_len = ji_tok.text_len
                        sql_parser_advance(p)
                    }
                }
                }
                }  // intern: sluit if n1142_done == 0 (CTE/tabel-pad)
                }  // sluit intern join-else (gewone join-tabel)
                }  // einde else van generate_series-join-check (intern)
            }
            if node.join_table_len > 0 && node.num_extra_tables == 0 {
                // intern: NATURAL accepteert geen ON/USING (PG-grammatica:
                // join_qual is OF natuur, OF ON, OF USING — nooit beide).
                if node.num_join_using == 0 - 1 {
                    if sql_parser_check_kw(p, KW_ON) || sql_parser_check_kw(p, KW_USING) {
                        sql_parser_set_error(p, "NATURAL join cannot have ON or USING clause")
                        return node
                    }
                }
                if sql_parser_match_kw(p, KW_ON) {
                    node.join_on = sql_parse_expr(p)
                    if p.error != 0 { return node }
                }
                // intern: JOIN t2 USING (col, ...) — desugar naar equijoin.
                // Vóór deze fix was USING géén keyword: de alias-parse at
                // het op, "(id)" werd trailing garbage en join_on bleef
                // null -> stil cartesian product (S-klasse).
                if sql_parser_match_kw(p, KW_USING) {
                    sql_parse_join_using(p, node)
                    if p.error != 0 { return node }
                }
            }
            }  // intern: einde else-tak (identifier join-table)
        }
    }

    // intern/intern: comma-join — "FROM a, b, c" (of comma ná een
    // expliciete JOIN) is een cross-join. Voorheen werden tabellen na de
    // komma STIL GEDROPP (stille corruptie). Desugaring: 1e comma-tabel ->
    // join_table zonder join_on (executor: cartesian). 2e+ comma-tabellen
    // -> extra_tables slots (intern, max 4 extra = 6 tabellen totaal).
    while sql_parser_check_tt(p, TK_COMMA) {
        sql_parser_advance(p)  // consume ','
        let ctok: *SqlToken = sql_parser_peek(p)
        // intern: (VALUES ...) als comma-bron — PG-legale cross-join
        // met derived rijenbron (spiegel van intern CTE-comma-pad en
        // de primaire FROM-positie intern). Vóór deze fix: TK_LPAREN
        // viel op de identifier-check -> luid 42601. Sub-AST op
        // node.right + join_type=1; executor materialiseert via
        // ndb_exec_derived_join (ndb220_materialize dispatcht AST_VALUES).
        let noo727_vals: int64 = 0
        if ctok.token_type == TK_LPAREN {
            if sql_parser_check_kw_n(p, 1, KW_VALUES) == 1 {
                noo727_vals = 1
            }
        }
        if noo727_vals == 1 {
            // intern/745 move-idioom: join_table -> intern extra-slot
            // vóór de derived-bron op node.right komt.
            if node.join_table_len > 0 {
                if node.num_extra_tables < 4 {
                    if node.extra_tables == null_ptr() as *int64 {
                        node.extra_tables = ndb_arena_alloc(4 * 16) as *int64
                        node.extra_aliases = ndb_arena_alloc(4 * 16) as *int64
                        let zv727: int64 = 0
                        while zv727 < 8 {
                            ndb_arr_set(node.extra_tables, zv727, 0)
                            ndb_arr_set(node.extra_aliases, zv727, 0)
                            zv727 = zv727 + 1
                        }
                    }
                    let vs727: int64 = node.num_extra_tables
                    ndb_arr_set(node.extra_tables, vs727 * 2, node.join_table as int64)
                    ndb_arr_set(node.extra_tables, vs727 * 2 + 1, node.join_table_len)
                    ndb_arr_set(node.extra_aliases, vs727 * 2, node.join_alias as int64)
                    ndb_arr_set(node.extra_aliases, vs727 * 2 + 1, node.join_alias_len)
                    node.num_extra_tables = vs727 + 1
                    if node.join_on != null_ptr() {
                        if node.where_expr == null_ptr() {
                            node.where_expr = node.join_on
                        } else {
                            let va727: *AstNode = sql_ast_alloc(AST_EXPR_AND)
                            va727.left = node.where_expr
                            va727.right = node.join_on
                            node.where_expr = va727
                        }
                    }
                    node.join_table = null_ptr()
                    node.join_table_len = 0
                    node.join_alias = null_ptr()
                    node.join_alias_len = 0
                    node.join_on = null_ptr()
                } else {
                    sql_parser_set_error(p, "too many tables in FROM (max 6)")
                    return node
                }
            }
            // 2e derived-bron op comma-positie: node.right bezet -> luid
            // weigeren (zelfde policy als intern R2 voor SRF's).
            if node.right != null_ptr() {
                sql_parser_set_error(p, "intern: too many derived comma sources (max 1)")
                return node
            }
            sql_parser_advance(p)  // consume '('
            let vsub727: *AstNode = sql_parse_values_stmt(p)
            if p.error != 0 { return node }
            // intern: set-op-keten binnen de comma-bron-parens (orakel:
            // "FROM t, (VALUES (1) UNION SELECT 2) v" — zelfde PG-vorm als
            // de primaire FROM-positie). Chain vóór de ')' — de alias-
            // col-list hieronder landt op de compound-top.
            let ct679: *SqlToken = sql_parser_peek(p)
            if ct679.token_type == TK_KEYWORD {
                if ct679.keyword_id == KW_UNION || ct679.keyword_id == KW_INTERSECT || ct679.keyword_id == KW_EXCEPT {
                    vsub727 = sql679_chain_setops(p, vsub727)
                    if p.error != 0 { return node }
                }
            }
            if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                sql_parser_set_error(p, "intern: expected ) after derived VALUES")
                return node
            }
            node.right = vsub727
            node.join_type = 1  // comma = cross join
            node.join_on = null_ptr()
            // optionele [AS] alias[(col,...)] — intern patroon
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)
            }
            let vatok727: *SqlToken = sql_parser_peek(p)
            if vatok727.token_type == TK_IDENTIFIER {
                node.join_alias = vatok727.text
                node.join_alias_len = vatok727.text_len
                sql_parser_advance(p)
                let vdefs727: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                let nv727: int64 = sql_parse_values_col_list(p, vdefs727)
                if nv727 < 0 {
                    sql_parser_set_error(p, "intern: expected ) after VALUES column list")
                    return node
                }
                if nv727 > 0 {
                    vsub727.col_defs = vdefs727
                    vsub727.num_col_defs = nv727
                }
                if nv727 == 0 {
                    if vsub727.col_defs == null_ptr() as *ColumnDef {
                        let vb727: int64 = vdefs727 as int64
                        let vw1: *int64 = ndb_ptr_add_bytes(vb727, 0) as *int64
                        vw1[0] = vatok727.text as int64
                        let vw2: *int64 = ndb_ptr_add_bytes(vb727, 8) as *int64
                        vw2[0] = vatok727.text_len
                        let vw3: *int64 = ndb_ptr_add_bytes(vb727, 16) as *int64
                        vw3[0] = 0
                        let vw4: *int64 = ndb_ptr_add_bytes(vb727, 24) as *int64
                        vw4[0] = 0
                        let vw5: *int64 = ndb_ptr_add_bytes(vb727, 32) as *int64
                        vw5[0] = 0
                        vsub727.col_defs = vdefs727
                        vsub727.num_col_defs = 1
                    }
                }
            }
        } else {
        // intern: LATERAL op de comma-positie (PG-legaal: "FROM c, LATERAL
        // (sub) t" == CROSS JOIN LATERAL). Vóór deze fix: 'lateral' is géén
        // keyword (intern-veilig tekst-match) en TK_LPAREN viel op de
        // identifier-check -> luid 42601 (ticket-rest 1). Desugar naar exact
        // de JOIN LATERAL-shape: sub-AST op node.right + join_type=1 +
        // sentinel num_join_using=-2 (ndb_exec_derived_join routeert naar
        // ndb645_exec_lateral). Zelfde tekst-match-idioom als de JOIN-positie.
        let noo720_lat: int64 = 0
        if ctok.token_type == TK_IDENTIFIER {
            if ctok.text_len == 7 {
                if sql_iequals_str(ctok.text, "lateral", 7) == 1 {
                    noo720_lat = 1
                }
            }
        }
        if noo720_lat == 1 {
            sql_parser_advance(p)  // consume 'lateral'
            let lpeek720: *SqlToken = sql_parser_peek(p)
            if lpeek720.token_type != TK_LPAREN {
                sql_parser_set_error(p, "intern: expected ( after LATERAL")
                return node
            }
            // zelfde single-derived-bron policy als intern (max 1 op .right)
            if node.right != null_ptr() {
                sql_parser_set_error(p, "intern: too many derived sources (max 1)")
                return node
            }
            sql_parser_advance(p)  // consume '('
            let lsub720: *AstNode = sql620_parse_subquery(p)
            if p.error != 0 { return node }
            if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                sql_parser_set_error(p, "intern: expected ) after LATERAL subquery")
                return node
            }
            node.right = lsub720
            node.join_type = 1  // comma = cross join
            node.num_join_using = 0 - 2  // LATERAL-sentinel (intern)
            node.join_on = null_ptr()
            // optionele [AS] alias[(col,...)] — zelfde idioom als hierboven
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)
            }
            let latok720: *SqlToken = sql_parser_peek(p)
            if latok720.token_type == TK_IDENTIFIER {
                node.join_alias = latok720.text
                node.join_alias_len = latok720.text_len
                sql_parser_advance(p)
                let lnext720: *SqlToken = sql_parser_peek(p)
                if lnext720.token_type == TK_LPAREN {
                    let ldefs720: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                    let lnc720: int64 = sql_parse_values_col_list(p, ldefs720)
                    if lnc720 < 0 {
                        sql_parser_set_error(p, "intern: expected ) after LATERAL column list")
                        return node
                    }
                    if lnc720 > 0 {
                        lsub720.col_defs = ldefs720
                        lsub720.num_col_defs = lnc720
                    }
                }
            }
        } else {
        // intern: (SELECT ...) als comma-bron — PG-legale cross-join van
        // subqueries (orakel :54330 groen op alle vormen, 25sep). Zelfde
        // shape als intern VALUES / intern LATERAL / intern CTE-comma:
        // sub-AST op node.right + join_type=1; executor materialiseert
        // via ndb_exec_derived_join (ndb220_materialize dispatcht
        // AST_SELECT — bewezen CTE-pad).
        let noo626_sel: int64 = 0
        if ctok.token_type == TK_LPAREN {
            if sql_parser_check_kw_n(p, 1, KW_SELECT) == 1 {
                noo626_sel = 1
            }
        }
        if noo626_sel == 1 {
            // 2e+ derived-bron: intern fold-idioom — wikkel de huidige
            // combinatie in een synthetische star-sub-select op node.left
            // zodat de tweefasige route (ndb_exec_derived_table ->
            // ndb_exec_derived_join) alle eerdere bronnen bewaart
            // (orakel-pariteit: elk comma-item mag een subquery zijn).
            // Vóór deze fix: 42601 'expected table name after comma'.
            if node.right != null_ptr() {
                let syn626: *AstNode = sql_ast_alloc(AST_SELECT)
                let syn626_cols: *AstNode = ndb_arena_alloc(MAX_AST_CHILDREN * sizeof(AstNode)) as *AstNode
                let syn626_star: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
                ndb_ast_copy_to(syn626_cols, 0, syn626_star)
                syn626.children = syn626_cols
                syn626.num_children = 1
                syn626.from_table = node.from_table
                syn626.from_table_len = node.from_table_len
                syn626.from_alias = node.from_alias
                syn626.from_alias_len = node.from_alias_len
                syn626.left = node.left
                syn626.right = node.right
                syn626.join_type = node.join_type
                syn626.join_alias = node.join_alias
                syn626.join_alias_len = node.join_alias_len
                syn626.join_table = node.join_table
                syn626.join_table_len = node.join_table_len
                syn626.join_on = node.join_on
                syn626.extra_tables = node.extra_tables
                syn626.extra_aliases = node.extra_aliases
                syn626.num_extra_tables = node.num_extra_tables
                syn626.where_expr = node.where_expr
                node.where_expr = null_ptr()
                node.join_on = null_ptr()
                node.join_type = 0
                node.join_table = null_ptr()
                node.join_table_len = 0
                node.join_alias = null_ptr()
                node.join_alias_len = 0
                node.extra_tables = null_ptr()
                node.extra_aliases = null_ptr()
                node.num_extra_tables = 0
                node.from_table = null_ptr()
                node.from_table_len = 0
                node.from_alias = null_ptr()
                node.from_alias_len = 0
                node.left = syn626
                node.right = null_ptr()
            }
            sql_parser_advance(p)  // consume '('
            let ssub626: *AstNode = sql620_parse_subquery(p)
            if p.error != 0 { return node }
            if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                sql_parser_set_error(p, "intern: expected ) after derived subquery in FROM")
                return node
            }
            node.right = ssub626
            node.join_type = 1  // comma = cross join
            node.join_on = null_ptr()
            // optionele [AS] alias[(col,...)] — intern/720 idioom
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)
            }
            let satok626: *SqlToken = sql_parser_peek(p)
            if noo906_tok_is_label(satok626, 0) == 1 {
                node.join_alias = satok626.text
                node.join_alias_len = satok626.text_len
                sql_parser_advance(p)
                let sdefs626: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                let ns626: int64 = sql_parse_values_col_list(p, sdefs626)
                if ns626 < 0 {
                    sql_parser_set_error(p, "intern: expected ) after subquery column list")
                    return node
                }
                if ns626 > 0 {
                    ssub626.col_defs = sdefs626
                    ssub626.num_col_defs = ns626
                }
            }
        } else {
        if ctok.token_type != TK_IDENTIFIER {
            sql_parser_set_error(p, "expected table name after comma in FROM")
            return node
        }
        // intern R2: generate_series als comma-bron. Vóór deze fix
        // herkende dit pad alleen tabelnamen: een SRF op de comma-positie
        // zette join_table="generate_series" en liet "(1,3)" als trailing
        // garbage -> 42601 (r92-charakterisatie: zelfs nog erger, stil
        // gedropt -> count 8 i.p.v. 24 = S-klasse). Desugaring naar de
        // bewezen JOIN-SRF-shape (intern, R2d/R2e groen): sub-AST op
        // node.right + join_type=1 (cross) + eventuele alias; executor
        // materialiseert via ndb_exec_derived_join. Vlakke if's (Bug #46).
        let noo411_srf: int64 = 0
        if ctok.text_len == 15 {
            if sql_iequals_str(ctok.text, "generate_series", 15) == 1 {
                noo411_srf = 1
            }
        }
        if noo411_srf == 1 {
            // intern R2-guard: als er al een join_table staat (uit een
            // eerdere comma of expliciete JOIN), zou ndb_exec_derived_join
            // die bij de SRF-materialisatie STIL overschrijven (join_table
            // wordt naar de temp geleid) -> tabel verloren = S-klasse.
            // Verhuizen naar een intern extra-slot; een eventuele ON-
            // conditie wordt WHERE-conjunct (intern/376 desugar-idioom:
            // inner-join ON is equivalent aan filter na cross-join).
            if node.join_table_len > 0 {
                if node.num_extra_tables < 4 {
                    if node.extra_tables == null_ptr() as *int64 {
                        node.extra_tables = ndb_arena_alloc(4 * 16) as *int64
                        node.extra_aliases = ndb_arena_alloc(4 * 16) as *int64
                        let ez2: int64 = 0
                        while ez2 < 8 {
                            ndb_arr_set(node.extra_tables, ez2, 0)
                            ndb_arr_set(node.extra_aliases, ez2, 0)
                            ez2 = ez2 + 1
                        }
                    }
                    let mvslot: int64 = node.num_extra_tables
                    ndb_arr_set(node.extra_tables, mvslot * 2, node.join_table as int64)
                    ndb_arr_set(node.extra_tables, mvslot * 2 + 1, node.join_table_len)
                    ndb_arr_set(node.extra_aliases, mvslot * 2, node.join_alias as int64)
                    ndb_arr_set(node.extra_aliases, mvslot * 2 + 1, node.join_alias_len)
                    node.num_extra_tables = mvslot + 1
                    // ON-conjunct veiligstellen vóór reset
                    if node.join_on != null_ptr() {
                        if node.where_expr == null_ptr() {
                            node.where_expr = node.join_on
                        } else {
                            let mvand: *AstNode = sql_ast_alloc(AST_EXPR_AND)
                            mvand.left = node.where_expr
                            mvand.right = node.join_on
                            node.where_expr = mvand
                        }
                    }
                    node.join_table = null_ptr()
                    node.join_table_len = 0
                    node.join_alias = null_ptr()
                    node.join_alias_len = 0
                    node.join_on = null_ptr()
                } else {
                    sql_parser_set_error(p, "too many tables in FROM (max 6)")
                    return node
                }
            }
            if node.right != null_ptr() {
                // 2e SRF op comma-positie: node.right is bezet (eerdere
                // SRF/derived-join). Loud error i.p.v. stil overschrijven.
                sql_parser_set_error(p, "intern: too many set-returning comma sources (max 1)")
                return node
            }
            sql_parser_advance(p)  // consume 'generate_series'
            if sql_parser_match_tt(p, TK_LPAREN) == 0 {
                sql_parser_set_error(p, "intern: expected ( after generate_series in FROM comma")
                return node
            }
            let cgsub: *AstNode = sql_parse_gen_series_args(p)
            if p.error != 0 { return node }
            node.right = cgsub
            node.join_type = 1  // comma = cross join
            node.join_on = null_ptr()
            // optionele [AS] alias[(col)] — incl. intern R1: bare alias
            // zonder col-list registreert de alias als kolomnaam (PG-
            // semantiek, orakelbewijs zie FROM-positie).
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)
            }
            let cgtok: *SqlToken = sql_parser_peek(p)
            if cgtok.token_type == TK_IDENTIFIER {
                node.join_alias = cgtok.text
                node.join_alias_len = cgtok.text_len
                sql_parser_advance(p)
                let cgdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                let cng: int64 = sql_parse_values_col_list(p, cgdefs)
                if cng < 0 {
                    sql_parser_set_error(p, "intern: expected ) after generate_series column list")
                    return node
                }
                if cng > 0 {
                    cgsub.col_defs = cgdefs
                    cgsub.num_col_defs = cng
                }
                if cng == 0 {
                    if cgsub.col_defs == null_ptr() as *ColumnDef {
                        let cgb: int64 = cgdefs as int64
                        let cg1: *int64 = ndb_ptr_add_bytes(cgb, 0) as *int64
                        cg1[0] = cgtok.text as int64
                        let cg2: *int64 = ndb_ptr_add_bytes(cgb, 8) as *int64
                        cg2[0] = cgtok.text_len
                        let cg3: *int64 = ndb_ptr_add_bytes(cgb, 16) as *int64
                        cg3[0] = 0
                        let cg4: *int64 = ndb_ptr_add_bytes(cgb, 24) as *int64
                        cg4[0] = 0
                        let cg5: *int64 = ndb_ptr_add_bytes(cgb, 32) as *int64
                        cg5[0] = 0
                        cgsub.col_defs = cgdefs
                        cgsub.num_col_defs = 1
                    }
                }
            }
        }
        if noo411_srf == 0 {
        // intern Q2-guard (spiegel intern): staat er al een derived-bron
        // op node.right (eerdere (SELECT)-comma), dan een plain tabel naar
        // het intern extra-slot i.p.v. de derived-bron stil overschrijven
        // bij de materialisatie.
        if noo626_sel == 1 {
            if node.join_table_len > 0 {
                if node.num_extra_tables < 4 {
                    if node.extra_tables == null_ptr() as *int64 {
                        node.extra_tables = ndb_arena_alloc(4 * 16) as *int64
                        node.extra_aliases = ndb_arena_alloc(4 * 16) as *int64
                        let ez626: int64 = 0
                        while ez626 < 8 {
                            ndb_arr_set(node.extra_tables, ez626, 0)
                            ndb_arr_set(node.extra_aliases, ez626, 0)
                            ez626 = ez626 + 1
                        }
                    }
                    let mv626: int64 = node.num_extra_tables
                    ndb_arr_set(node.extra_tables, mv626 * 2, node.join_table as int64)
                    ndb_arr_set(node.extra_tables, mv626 * 2 + 1, node.join_table_len)
                    ndb_arr_set(node.extra_aliases, mv626 * 2, node.join_alias as int64)
                    ndb_arr_set(node.extra_aliases, mv626 * 2 + 1, node.join_alias_len)
                    node.num_extra_tables = mv626 + 1
                    if node.join_on != null_ptr() {
                        if node.where_expr == null_ptr() {
                            node.where_expr = node.join_on
                        } else {
                            let wa626: *AstNode = sql_ast_alloc(AST_EXPR_AND)
                            wa626.left = node.where_expr
                            wa626.right = node.join_on
                            node.where_expr = wa626
                        }
                    }
                    node.join_table = null_ptr()
                    node.join_table_len = 0
                    node.join_alias = null_ptr()
                    node.join_alias_len = 0
                    node.join_on = null_ptr()
                } else {
                    sql_parser_set_error(p, "too many tables in FROM (max 6)")
                    return node
                }
            }
        }
        // intern: CTE als comma-bron — "FROM a, b" waar b een WITH-
        // binding is. Vóór deze fix zette de comma-loop join_table="b"
        // als gewone tabelnaam; de executor (ndb_find_table) vond geen
        // tabel "b" -> t2=null -> de join werd STIL genegeerd (SELECT *
        // gaf alleen a's kolommen) of een kolom-ref op b gaf een
        // misleidende 42703. Spiegel van de JOIN-positie (intern,
        // ~regel 8028): herschrijf naar de bewezen derived-join shape
        // (sub-AST op node.right + join_type) zodat de executor via
        // ndb_exec_derived_join materialiseert.
        let noo745_cte: int64 = no224_lookup(ctok.text, ctok.text_len)
        if noo745_cte >= 0 {
            // intern move-idioom: staat er al een join_table (uit een
            // eerdere comma of expliciete JOIN), dan zou ndb_exec_derived_join
            // die bij de CTE-materialisatie STIL overschrijven (join_table
            // wordt naar de temp geleid) -> tabel verloren = S-klasse.
            // Verhuizen naar een intern extra-slot; een eventuele ON-
            // conditie wordt WHERE-conjunct (intern/376 desugar-idioom).
            if node.join_table_len > 0 {
                if node.num_extra_tables < 4 {
                    if node.extra_tables == null_ptr() as *int64 {
                        node.extra_tables = ndb_arena_alloc(4 * 16) as *int64
                        node.extra_aliases = ndb_arena_alloc(4 * 16) as *int64
                        let mz2: int64 = 0
                        while mz2 < 8 {
                            ndb_arr_set(node.extra_tables, mz2, 0)
                            ndb_arr_set(node.extra_aliases, mz2, 0)
                            mz2 = mz2 + 1
                        }
                    }
                    let mslot: int64 = node.num_extra_tables
                    ndb_arr_set(node.extra_tables, mslot * 2, node.join_table as int64)
                    ndb_arr_set(node.extra_tables, mslot * 2 + 1, node.join_table_len)
                    ndb_arr_set(node.extra_aliases, mslot * 2, node.join_alias as int64)
                    ndb_arr_set(node.extra_aliases, mslot * 2 + 1, node.join_alias_len)
                    node.num_extra_tables = mslot + 1
                    if node.join_on != null_ptr() {
                        if node.where_expr == null_ptr() {
                            node.where_expr = node.join_on
                        } else {
                            let mand: *AstNode = sql_ast_alloc(AST_EXPR_AND)
                            mand.left = node.where_expr
                            mand.right = node.join_on
                            node.where_expr = mand
                        }
                    }
                    node.join_table = null_ptr()
                    node.join_table_len = 0
                    node.join_alias = null_ptr()
                    node.join_alias_len = 0
                    node.join_on = null_ptr()
                } else {
                    sql_parser_set_error(p, "too many tables in FROM (max 6)")
                    return node
                }
            }
            // 2e derived-bron op comma-positie: node.right is bezet met
            // een eerdere SRF/CTE-join-sub-AST. intern fold-idioom:
            // materialisatie-folding (spiegel van intern R2) i.p.v.
            // weigeren — wikkel de bestaande this-query + de nieuwe
            // derived-bron in een synthetische this-node met kolom-
            // synthese (star-expansie), zodat de executor de
            // tweefasige materialisatie-route (ndb_exec_derived_table ->
            // ndb_exec_derived_join) bewezen afwikkelt. Beide bronnen
            // blijven behouden; niets wordt stil gedropt.
            if node.right != null_ptr() {
                // intern fold: node.right is bezet (eerdere SRF/CTE-
                // derived-bron). Wikkel de huidige combinatie in een
                // synthetische sub-select met star-projectie zodat de
                // executor de tweefasige route (derived_table ->
                // derived_join) bewezen afwikkelt; niets valt stil weg.
                // VOLGORDE-KRITIEK (val waar deze fix vandaan komt):
                // syn.right moet node.right OVERNEEMEN vóór de reset —
                // anders verliest de fold de eerdere derived-bron stil.
                let syn: *AstNode = sql_ast_alloc(AST_SELECT)
                let syn_cols: *AstNode = ndb_arena_alloc(MAX_AST_CHILDREN * sizeof(AstNode)) as *AstNode
                let syn_star: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
                ndb_ast_copy_to(syn_cols, 0, syn_star)
                syn.children = syn_cols
                syn.num_children = 1
                // huidige this-query wordt syn's FIRST-bron
                syn.from_table = node.from_table
                syn.from_table_len = node.from_table_len
                syn.from_alias = node.from_alias
                syn.from_alias_len = node.from_alias_len
                syn.left = node.left
                // eerdere derived-join-bron (b) overnemen — DE kern van
                // intern: bij from_pos CTE is node.right gezet en
                // join_table geleegd; de dispatch volgt dan derived_table
                // -> recursie -> derived_join. Beide velden kopiëren.
                syn.right = node.right
                syn.join_type = node.join_type
                syn.join_alias = node.join_alias
                syn.join_alias_len = node.join_alias_len
                // eerdere join_table (2e tabel) en extra's schuiven door
                syn.join_table = node.join_table
                syn.join_table_len = node.join_table_len
                syn.join_on = node.join_on
                syn.extra_tables = node.extra_tables
                syn.extra_aliases = node.extra_aliases
                syn.num_extra_tables = node.num_extra_tables
                // ON-desugar-conjuncten (intern/411/745): inner-join ON
                // == filter na cross-join, dus meenemen in syn is
                // semantiek-gelijk.
                syn.where_expr = node.where_expr
                // this-node leeghalen; syn wordt de nieuwe FIRST-bron
                node.where_expr = null_ptr()
                node.join_on = null_ptr()
                node.join_type = 0
                node.join_table = null_ptr()
                node.join_table_len = 0
                node.join_alias = null_ptr()
                node.join_alias_len = 0
                node.extra_tables = null_ptr()
                node.extra_aliases = null_ptr()
                node.num_extra_tables = 0
                node.from_table = null_ptr()
                node.from_table_len = 0
                node.from_alias = null_ptr()
                node.from_alias_len = 0
                node.left = syn
                node.right = null_ptr()
                // de NIEUWE CTE-bron komt hieronder op node.right
            }
            let b745: int64 = g_no224_bindings + noo745_cte * 40  // intern: stride was 32 (pre-intern p14), slots zijn 40B (5 velden: name,name_len,sub,used,recursive) — spiegel van de p22 JOIN-site-fix
            let csub745: *AstNode = ndb_arr_get(b745 as *int64, 2) as *AstNode
            no224_mark_used(noo745_cte)
            node.right = csub745
            node.join_type = 1  // comma = cross join
            node.join_on = null_ptr()
            sql_parser_advance(p)  // consume CTE-naam
            // alias: default = CTE-naam zelf; expliciete [AS] alias
            // overschrijft (zelfde veld als tabel-alias).
            node.join_alias = ctok.text
            node.join_alias_len = ctok.text_len
            let c7906: int64 = 0
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)
                c7906 = 1
            }
            let a745: *SqlToken = sql_parser_peek(p)
            if noo906_tok_is_label(a745, c7906) == 1 {
                node.join_alias = a745.text
                node.join_alias_len = a745.text_len
                sql_parser_advance(p)
                // intern: kolomlijst op de alias — c(n) — hernoemt de
                // output-kolommen (PG-semantiek, zelfde als FROM-positie).
                let d745: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
                let n745: int64 = sql_parse_values_col_list(p, d745)
                if n745 < 0 {
                    sql_parser_set_error(p, "intern: expected ) after CTE alias column list")
                    return node
                }
                if n745 > 0 {
                    csub745.col_defs = d745
                    csub745.num_col_defs = n745
                }
            }
        } else {
        // intern (Q2-guard): staat er al een derived-bron op node.right
        // (SRF/CTE via comma), dan zou ndb_exec_derived_join een plain
        // tabel in join_table STIL overschrijven bij de materialisatie
        // -> tabel verloren (bewezen: FROM moves, generate_series(1,1) g,
        // cranes gaf 12 i.p.v. 96). Derived-bron bezet -> plain tabel
        // altijd naar extra-slot.
        if node.join_table_len == 0 && node.right == null_ptr() {
            // intern: [schema.]tabel — kwalificatie strippen
            let cj_tn: *int64 = noodle_alloc(8)
            let cj_tl: *int64 = noodle_alloc(8)
            if sql_parse_table_ref(p, cj_tn, cj_tl) == 1 {
                node.join_table = cj_tn[0] as *int8
                node.join_table_len = cj_tl[0]
                node.join_type = 1  // inner / cross
                node.join_on = null_ptr()
            }
            noodle_free(cj_tn as int64)
            noodle_free(cj_tl as int64)
            // optionele alias (met of zonder AS) — zelfde patroon als FROM
            if sql_parser_check_kw(p, KW_AS) {
                sql_parser_advance(p)  // consume AS
                let catok: *SqlToken = sql_parser_peek(p)
                if noo906_tok_is_label(catok, 1) == 1 {
                    node.join_alias = catok.text
                    node.join_alias_len = catok.text_len
                    sql_parser_advance(p)
                }
            } else {
                let citok: *SqlToken = sql_parser_peek(p)
                if noo906_tok_is_label(citok, 0) == 1 {
                    node.join_alias = citok.text
                    node.join_alias_len = citok.text_len
                    sql_parser_advance(p)
                }
            }
        } else {
            // intern: derde+ tabel -> extra-slot
            if node.num_extra_tables < 4 {
                if node.extra_tables == null_ptr() as *int64 {
                    node.extra_tables = ndb_arena_alloc(4 * 16) as *int64
                    node.extra_aliases = ndb_arena_alloc(4 * 16) as *int64
                    let ez: int64 = 0
                    while ez < 8 {
                        ndb_arr_set(node.extra_tables, ez, 0)
                        ndb_arr_set(node.extra_aliases, ez, 0)
                        ez = ez + 1
                    }
                }
                let slot: int64 = node.num_extra_tables
                // intern: [schema.]tabel — kwalificatie strippen
                let cx_tn: *int64 = noodle_alloc(8)
                let cx_tl: *int64 = noodle_alloc(8)
                if sql_parse_table_ref(p, cx_tn, cx_tl) == 1 {
                    ndb_arr_set(node.extra_tables, slot * 2, cx_tn[0])
                    ndb_arr_set(node.extra_tables, slot * 2 + 1, cx_tl[0])
                }
                noodle_free(cx_tn as int64)
                noodle_free(cx_tl as int64)
                // optionele alias (met of zonder AS)
                if sql_parser_check_kw(p, KW_AS) {
                    sql_parser_advance(p)  // consume AS
                    let eatok: *SqlToken = sql_parser_peek(p)
                    if eatok.token_type == TK_IDENTIFIER {
                        ndb_arr_set(node.extra_aliases, slot * 2, eatok.text as int64)
                        ndb_arr_set(node.extra_aliases, slot * 2 + 1, eatok.text_len)
                        sql_parser_advance(p)
                    }
                } else {
                    let eitok: *SqlToken = sql_parser_peek(p)
                    if eitok.token_type == TK_IDENTIFIER {
                        ndb_arr_set(node.extra_aliases, slot * 2, eitok.text as int64)
                        ndb_arr_set(node.extra_aliases, slot * 2 + 1, eitok.text_len)
                        sql_parser_advance(p)
                    }
                }
                node.num_extra_tables = slot + 1
            } else {
                sql_parser_set_error(p, "too many tables in FROM (max 6)")
                return node
            }
        }
        }  // einde else intern CTE-comma-tak (geen binding -> gewone tabel)
        }  // einde if noo411_srf == 0 (intern R2)
        }  // einde else intern LATERAL-comma-tak
        }  // intern: sluit de 626-else (identifier-check + rest van de ladder)
        }  // einde else intern VALUES-comma-tak
    }

        // Ná de comma's kunnen weer JOIN/CROSS-clausules volgen (intern):
        // zet dan de vlag en draai nog één ronde join+comma-parse.
        if sql_parser_check_kw(p, KW_INNER) || sql_parser_check_kw(p, KW_JOIN) || sql_parser_check_kw(p, KW_LEFT) || sql_parser_check_kw(p, KW_RIGHT) || sql_parser_check_kw(p, KW_FULL) || sql_parser_check_kw(p, KW_CROSS) || sql_parser_check_kw(p, KW_NATURAL) {  // intern: NATURAL erbij
            noo376_from_again = 1
        }
    }  // einde intern herhaal-lus (comma vóór joins)

    // WHERE clause
    // intern: als er al een gesuikerde ON-conjunct staat (2e+ INNER
    // JOIN -> WHERE), moet de echte WHERE ermee ge-AND worden — niet
    // overschrijven (W1/K5: count(*) = cartesian i.p.v. join-filter).
    if sql_parser_match_kw(p, KW_WHERE) {
        let w_expr: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return node }
        if node.where_expr == null_ptr() as *AstNode {
            node.where_expr = w_expr
        } else {
            let and_w: *AstNode = sql_ast_alloc(AST_EXPR_AND)
            and_w.left = node.where_expr
            and_w.right = w_expr
            node.where_expr = and_w
        }
    }

    // GROUP BY
    if sql_parser_match_kw(p, KW_GROUP) {
        if sql_parser_match_kw(p, KW_BY) {
            // intern: GROUPING SETS / CUBE / ROLLUP — totale-set-vormen
            // (subtotaal/totaal-rijen). PG-semantiek: elk element in de
            // GROUP BY-lijst is óf een gewone expressie (set-vorm met
            // alle expressies) óf CUBE(e1,...) / ROLLUP(e1,...) /
            // GROUPING SETS (s1, s2, ...) waarbij elke si weer een
            // komma-lijst tussen () of een kale expressie is; () = lege
            // set (totaalrij). De totale groep = HET CARTESISCH PRODUCT
            // van alle element-sets (PG: "GROUP BY a, ROLLUP(b)" =
            // sets (a,b),(a)). Encoding: universele key-chain in
            // node.group_by (bestaande .next-chain, max 16 keys) +
            // per-set bitmask-array in node.gs_masks (arena, 1 int64 per
            // set; bit i = key i actief). Executor draait per set een
            // aggregatie-ronde met NULL-padding op inactieve keys.
            // Detectie op identifier-tekst (geen nieuwe keywords: cube/
            // rollup/grouping/sets blijven geldige kolomnamen elders;
            // PG-pariteit e03: bare "grouping" kolom -> 42703 lookup).
            // intern detectie: scannet de KOMMA-lijst op token-niveau tot
            // het einde van de GROUP BY-clausule (KW_HAVING/KW_ORDER/KW_
            // LIMIT/KW_OFFSET/KW_UNION/KW_INTERSECT/KW_EXCEPT/KW_WINDOW/
            // EOF). Alleen dan weten we zeker dat dit een grouping-sets
            // query is — anders valt "GROUP BY id, ROLLUP(a)" (gs12, 2e
            // element pas) terug op het legacy-pad en sterft op 42601.
            let gs698_have_set_form: int64 = 0
            let gs698_scan: int64 = p.pos
            while gs698_scan < p.num_tokens {
                let st: *SqlToken = ndb_ptr_add_bytes(p.tokens as *int8, gs698_scan * 64) as *SqlToken
                if st.token_type == TK_KEYWORD {
                    let sk: int64 = st.keyword_id
                    if sk == KW_HAVING || sk == KW_ORDER || sk == KW_LIMIT
                        || sk == KW_OFFSET || sk == KW_UNION || sk == KW_INTERSECT
                        || sk == KW_EXCEPT || sk == KW_FOR || sk == KW_INTO {
                        gs698_scan = p.num_tokens
                    }
                } else {
                    if st.token_type == TK_IDENTIFIER || st.token_type == TK_KEYWORD {
                        if st.text != null_ptr() as *int8 {
                            if st.text_len == 6 {
                                if sql_iequals_str(st.text, "rollup", 6) == 1 {
                                    // "rollup" gevolgd door ( = set-vorm
                                    if gs698_scan + 1 < p.num_tokens {
                                        let st1: *SqlToken = ndb_ptr_add_bytes(p.tokens as *int8, (gs698_scan + 1) * 64) as *SqlToken
                                        if st1.token_type == TK_LPAREN {
                                            gs698_have_set_form = 1
                                        }
                                    }
                                }
                            }
                            if st.text_len == 4 {
                                if sql_iequals_str(st.text, "cube", 4) == 1 {
                                    if gs698_scan + 1 < p.num_tokens {
                                        let st1: *SqlToken = ndb_ptr_add_bytes(p.tokens as *int8, (gs698_scan + 1) * 64) as *SqlToken
                                        if st1.token_type == TK_LPAREN {
                                            gs698_have_set_form = 1
                                        }
                                    }
                                }
                                if sql_iequals_str(st.text, "sets", 4) == 1 {
                                    // "grouping sets ("
                                    if gs698_scan > 0 && gs698_scan + 1 < p.num_tokens {
                                        let stp: *SqlToken = ndb_ptr_add_bytes(p.tokens as *int8, (gs698_scan - 1) * 64) as *SqlToken
                                        if stp.text_len == 8 {
                                            if sql_iequals_str(stp.text, "grouping", 8) == 1 {
                                                let st1: *SqlToken = ndb_ptr_add_bytes(p.tokens as *int8, (gs698_scan + 1) * 64) as *SqlToken
                                                if st1.token_type == TK_LPAREN {
                                                    gs698_have_set_form = 1
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                gs698_scan = gs698_scan + 1
            }

            let gs698_done: int64 = 0
            if gs698_have_set_form == 1 {
                let gs698_universe: **AstNode = ndb_arena_alloc(16 * 8) as **AstNode
                let gs698_uni_n: int64 = 0
                let gs698_elem_masks: *int64 = ndb_arena_alloc(64 * 8) as *int64
                // gs698_elem_end[i] = aantal alternatieven van het element
                // dat op entry i begint (0 = geen element-start).
                let gs698_elem_end: *int64 = ndb_arena_alloc(64 * 8) as *int64
                let gs698_elem_n: int64 = 0
                // verwacht de set-vorm nu expliciet te parsen (opnieuw
                // detecteren met consume)
                let gs698_first: int64 = 1
                let gs698_cont: int64 = 1
                while gs698_cont == 1 {
                    // intern: element-start markeren voor het kartetsische
                    // product (elem_end[start] = aantal alternatieven).
                    let el_mark: int64 = gs698_elem_n
                    let tkA: *SqlToken = sql_parser_peek(p)
                    let kind698: int64 = 0
                    if tkA.token_type == TK_IDENTIFIER || tkA.token_type == TK_KEYWORD {
                        if tkA.text != null_ptr() as *int8 {
                            if tkA.text_len == 6 {
                                if sql_iequals_str(tkA.text, "rollup", 6) == 1 { kind698 = 2 }
                            }
                            if tkA.text_len == 4 {
                                if sql_iequals_str(tkA.text, "cube", 4) == 1 { kind698 = 3 }
                            }
                            if tkA.text_len == 8 {
                                if sql_iequals_str(tkA.text, "grouping", 8) == 1 {
                                    let tkB: *SqlToken = sql_parser_peek_n(p, 1)
                                    if tkB.token_type == TK_IDENTIFIER || tkB.token_type == TK_KEYWORD {
                                        if tkB.text_len == 4 {
                                            if sql_iequals_str(tkB.text, "sets", 4) == 1 {
                                                let tkC: *SqlToken = sql_parser_peek_n(p, 2)
                                                if tkC.token_type == TK_LPAREN { kind698 = 1 }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if kind698 == 0 {
                        // gewone expressie-element (bijv. de "id" in
                        // GROUP BY id, ROLLUP(crane_id)) — één element-set
                        // met dit ene lid. Alleen bij gs698_first verwachten
                        // we dit zonder komma ervoor.
                        let ek: *AstNode = sql_parse_expr(p)
                        if p.error != 0 { return node }
                        // universe-append (inline)
                        let u_idx: int64 = 0 - 1
                        let ud: int64 = 0
                        while ud < gs698_uni_n {
                            let un: *AstNode = gs698_universe[ud]
                            if un.node_type == ek.node_type {
                                if un.name_len == ek.name_len && ek.name_len > 0 {
                                    if string_n_equals(un.name, ek.name, ek.name_len) == 1 {
                                        if un.table_name_len == 0 && ek.table_name_len == 0 {
                                            u_idx = ud
                                            ud = gs698_uni_n
                                        }
                                    }
                                }
                            }
                            ud = ud + 1
                        }
                        if u_idx < 0 {
                            if gs698_uni_n >= 16 {
                                sql_parser_set_error(p, "too many grouping keys (max 16)")
                                return node
                            }
                            gs698_universe[gs698_uni_n] = ek
                            u_idx = gs698_uni_n
                            gs698_uni_n = gs698_uni_n + 1
                        }
                        // element-mask = alleen deze key
                        gs698_elem_masks[gs698_elem_n] = 1 << u_idx
                        gs698_elem_n = gs698_elem_n + 1
                    } else {
                        // set-vorm: consume header + ( ... )
                        if kind698 == 1 {
                            sql_parser_advance(p)  // grouping
                            sql_parser_advance(p)  // sets
                        } else {
                            sql_parser_advance(p)  // rollup / cube
                        }
                        if sql_parser_match_tt(p, TK_LPAREN) == 0 {
                            sql_parser_set_error(p, "intern: expected ( after grouping-set form")
                            return node
                        }
                        if kind698 == 1 {
                            // GROUPING SETS ( set, set, ... ): elke set =
                            // () of (k1, k2, ...) of kale k
                            let gs_done698: int64 = 0
                            while gs_done698 == 0 {
                                let set_mask: int64 = 0
                                if sql_parser_check_tt(p, TK_LPAREN) == 1 {
                                    sql_parser_advance(p)  // (
                                    if sql_parser_check_tt(p, TK_RPAREN) == 1 {
                                        sql_parser_advance(p)  // ) — lege set ()
                                        set_mask = 0
                                    } else {
                                        let inner_done698: int64 = 0
                                        while inner_done698 == 0 {
                                            let ik: *AstNode = sql_parse_expr(p)
                                            if p.error != 0 { return node }
                                            // universe-append inline (kopie van boven, klein)
                                            let iu_idx: int64 = 0 - 1
                                            let iud: int64 = 0
                                            while iud < gs698_uni_n {
                                                let iun: *AstNode = gs698_universe[iud]
                                                if iun.node_type == ik.node_type {
                                                    if iun.name_len == ik.name_len && ik.name_len > 0 {
                                                        if string_n_equals(iun.name, ik.name, ik.name_len) == 1 {
                                                            if iun.table_name_len == 0 && ik.table_name_len == 0 {
                                                                iu_idx = iud
                                                                iud = gs698_uni_n
                                                            }
                                                        }
                                                    }
                                                }
                                                iud = iud + 1
                                            }
                                            if iu_idx < 0 {
                                                if gs698_uni_n >= 16 {
                                                    sql_parser_set_error(p, "too many grouping keys (max 16)")
                                                    return node
                                                }
                                                gs698_universe[gs698_uni_n] = ik
                                                iu_idx = gs698_uni_n
                                                gs698_uni_n = gs698_uni_n + 1
                                            }
                                            set_mask = set_mask | (1 << iu_idx)
                                            if sql_parser_match_tt(p, TK_COMMA) == 1 {
                                                // volgende inner key
                                            } else {
                                                inner_done698 = 1
                                            }
                                        }
                                        if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                                            sql_parser_set_error(p, "intern: expected ) in grouping set")
                                            return node
                                        }
                                    }
                                } else {
                                    // kale expressie als set
                                    let bk: *AstNode = sql_parse_expr(p)
                                    if p.error != 0 { return node }
                                    let bu_idx: int64 = 0 - 1
                                    let bud: int64 = 0
                                    while bud < gs698_uni_n {
                                        let bun: *AstNode = gs698_universe[bud]
                                        if bun.node_type == bk.node_type {
                                            if bun.name_len == bk.name_len && bk.name_len > 0 {
                                                if string_n_equals(bun.name, bk.name, bk.name_len) == 1 {
                                                    if bun.table_name_len == 0 && bk.table_name_len == 0 {
                                                        bu_idx = bud
                                                        bud = gs698_uni_n
                                                    }
                                                }
                                            }
                                        }
                                        bud = bud + 1
                                    }
                                    if bu_idx < 0 {
                                        if gs698_uni_n >= 16 {
                                            sql_parser_set_error(p, "too many grouping keys (max 16)")
                                            return node
                                        }
                                        gs698_universe[gs698_uni_n] = bk
                                        bu_idx = gs698_uni_n
                                        gs698_uni_n = gs698_uni_n + 1
                                    }
                                    set_mask = 1 << bu_idx
                                }
                                gs698_elem_masks[gs698_elem_n] = set_mask
                                gs698_elem_n = gs698_elem_n + 1
                                if gs698_elem_n > 15 {
                                    sql_parser_set_error(p, "too many grouping sets (max 16)")
                                    return node
                                }
                                if sql_parser_match_tt(p, TK_COMMA) == 1 {
                                    // volgende set
                                } else {
                                    gs_done698 = 1
                                }
                            }
                            // sluitende ) van GROUPING SETS ( set, ... )
                            if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                                sql_parser_set_error(p, "intern: expected ) after grouping sets list")
                                return node
                            }
                        } else {
                            // ROLLUP/CUBE (k1, k2, ...): arg-lijst parsen,
                            // keys aan de universe toevoegen; daarna per
                            // kind de sub-masks bouwen (ROLLUP = prefixen +
                            // lege set; CUBE = alle deelverzamelingen).
                            let rc_keys: *int64 = ndb_arena_alloc(16 * 8) as *int64
                            let rc_n: int64 = 0
                            let rc_done698: int64 = 0
                            while rc_done698 == 0 {
                                let rk: *AstNode = sql_parse_expr(p)
                                if p.error != 0 { return node }
                                let ru_idx: int64 = 0 - 1
                                let rud: int64 = 0
                                while rud < gs698_uni_n {
                                    let run: *AstNode = gs698_universe[rud]
                                    if run.node_type == rk.node_type {
                                        if run.name_len == rk.name_len && rk.name_len > 0 {
                                            if string_n_equals(run.name, rk.name, rk.name_len) == 1 {
                                                if run.table_name_len == 0 && rk.table_name_len == 0 {
                                                    ru_idx = rud
                                                    rud = gs698_uni_n
                                                }
                                            }
                                        }
                                    }
                                    rud = rud + 1
                                }
                                if ru_idx < 0 {
                                    if gs698_uni_n >= 16 {
                                        sql_parser_set_error(p, "too many grouping keys (max 16)")
                                        return node
                                    }
                                    gs698_universe[gs698_uni_n] = rk
                                    ru_idx = gs698_uni_n
                                    gs698_uni_n = gs698_uni_n + 1
                                }
                                rc_keys[rc_n] = ru_idx
                                rc_n = rc_n + 1
                                if rc_n > 16 {
                                    sql_parser_set_error(p, "too many grouping keys (max 16)")
                                    return node
                                }
                                if sql_parser_match_tt(p, TK_COMMA) == 1 {
                                } else {
                                    rc_done698 = 1
                                }
                            }
                            if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                                sql_parser_set_error(p, "intern: expected ) after rollup/cube list")
                                return node
                            }
                            // ROLLUP: sets = (k0..kn-1), (k0..kn-2), ..., (k0), ()
                            if kind698 == 2 {
                                let plen: int64 = rc_n
                                while plen >= 0 {
                                    let pm: int64 = 0
                                    let pi: int64 = 0
                                    while pi < plen {
                                        pm = pm | (1 << rc_keys[pi])
                                        pi = pi + 1
                                    }
                                    gs698_elem_masks[gs698_elem_n] = pm
                                    gs698_elem_n = gs698_elem_n + 1
                                    if gs698_elem_n > 15 {
                                        sql_parser_set_error(p, "too many grouping sets (max 16)")
                                        return node
                                    }
                                    plen = plen - 1
                                }
                            } else {
                                // CUBE: alle 2^n deelverzamelingen (PG-volgorde
                                // is implementatie-afhankelijk; output wordt
                                // toch gesorteerd door ORDER BY of is unspec.)
                                let nsub: int64 = 1
                                let nsh: int64 = rc_n
                                while nsh > 0 {
                                    nsub = nsub * 2
                                    nsh = nsh - 1
                                }
                                let sub_i: int64 = 0
                                while sub_i < nsub {
                                    let sm: int64 = 0
                                    let sbi: int64 = 0
                                    while sbi < rc_n {
                                        if (sub_i >> sbi) & 1 == 1 {
                                            sm = sm | (1 << rc_keys[sbi])
                                        }
                                        sbi = sbi + 1
                                    }
                                    gs698_elem_masks[gs698_elem_n] = sm
                                    gs698_elem_n = gs698_elem_n + 1
                                    if gs698_elem_n > 15 {
                                        sql_parser_set_error(p, "too many grouping sets (max 16)")
                                        return node
                                    }
                                    sub_i = sub_i + 1
                                }
                            }
                        }
                    }
                    // element-end registreren vóór de komma-check
                    gs698_elem_end[el_mark] = gs698_elem_n - el_mark
                    if gs698_elem_end[el_mark] < 1 {
                        sql_parser_set_error(p, "intern: empty grouping element")
                        return node
                    }
                    if sql_parser_match_tt(p, TK_COMMA) == 1 {
                        gs698_cont = 1
                    } else {
                        gs698_cont = 0
                    }
                }
                // intern kartesisch product — CORRECTE versie: elk
                // GROUP BY-element (gewone key, ROLLUP, CUBE, GROUPING
                // SETS) draagt een LIJST van alternatieve masks (voor een
                // gewone key: 1 alternatief). De totale grouping-sets =
                // { o | m : o in acc, m in alts(elem) } per element
                // (bitwise OR). gs698_elem_end[i] markeert het aantal
                // entries van element i.
                let prod_masks: *int64 = ndb_arena_alloc(64 * 8) as *int64
                let prod_n: int64 = 1
                prod_masks[0] = 0
                let el_start: int64 = 0
                while el_start < gs698_elem_n {
                    let el_alts: int64 = gs698_elem_end[el_start]
                    let cur_n: int64 = prod_n
                    let base_masks: *int64 = ndb_arena_alloc(64 * 8) as *int64
                    let b_i: int64 = 0
                    while b_i < cur_n {
                        base_masks[b_i] = prod_masks[b_i]
                        b_i = b_i + 1
                    }
                    let new_n: int64 = cur_n * el_alts
                    if new_n > 64 {
                        sql_parser_set_error(p, "intern: too many grouping sets (max 64)")
                        return node
                    }
                    let write_i: int64 = 0
                    let alt_i: int64 = 0
                    while alt_i < el_alts {
                        let a_mask: int64 = gs698_elem_masks[el_start + alt_i]
                        let out_i: int64 = 0
                        while out_i < cur_n {
                            prod_masks[write_i] = base_masks[out_i] | a_mask
                            write_i = write_i + 1
                            out_i = out_i + 1
                        }
                        alt_i = alt_i + 1
                    }
                    prod_n = new_n
                    el_start = el_start + el_alts
                }
                node.num_gsets = prod_n
                node.gs_masks = prod_masks
                gs698_done = 1
            }
            if gs698_done == 0 {
                // Geen set-vorm: bestaande GROUP BY-parse (intern).
                let gb: *AstNode = sql_parse_expr(p)
                node.group_by = gb
                // intern: multi-key GROUP BY — komma-gescheiden keys via de
                // .next-chain (zelfde patroon als multi-INSERT tuples en
                // IN-lijsten; executor loopt hem met ndb_get_next). Vóór deze
                // fix bleven de keys na de eerste komma ongeparseerd liggen.
                let gb_last: *AstNode = gb
                let gb_count: int64 = 1
                while sql_parser_match_tt(p, TK_COMMA) {
                    if gb_count >= 16 {
                        sql_parser_set_error(p, "too many keys in GROUP BY (max 16)")
                        return node
                    }
                    let gb_next: *AstNode = sql_parse_expr(p)
                    sql_ast_set_next(gb_last, gb_next)
                    gb_last = gb_next
                    gb_count = gb_count + 1
                }
            } else {
                // set-vorm: bouw de universele key-chain in node.group_by
                let u_i2: int64 = 0
                if gs698_uni_n > 0 {
                    node.group_by = gs698_universe[0]
                    let u_last: *AstNode = gs698_universe[0]
                    u_i2 = 1
                    while u_i2 < gs698_uni_n {
                        sql_ast_set_next(u_last, gs698_universe[u_i2])
                        u_last = gs698_universe[u_i2]
                        u_i2 = u_i2 + 1
                    }
                }
            }
        }
    }

    // HAVING (intern: post-aggregate filter, must come after GROUP BY)
    if sql_parser_match_kw(p, KW_HAVING) {
        node.having_expr = sql_parse_expr(p)
        if p.error != 0 { return node }
    }

    // intern: WINDOW <naam> AS (window-specificatie). WINDOW is géén
    // keyword (unreserved in PG) — identifier-tekst-match. Meerdere
    // definities kommagescheiden. De specificatie-lijst leunt op het
    // inline-OVER-frame-formaat: [PARTITION BY expr][ORDER BY expr
    // [ASC|DESC]][frame].
    let w654tok: *SqlToken = sql_parser_peek(p)
        if w654tok.token_type == TK_IDENTIFIER && w654tok.text_len == 6 {
            if sql_iequals_str(w654tok.text, "window", 6) == 1 {
                // alleen een WINDOW-clausule als daarna een identifier + AS komt
                let wn1: *SqlToken = sql_parser_peek_n(p, 1)
                if wn1.token_type == TK_IDENTIFIER {
                    let wpeek2: *SqlToken = sql_parser_peek_n(p, 2)
                    if wpeek2.keyword_id == KW_AS {
                        sql_parser_advance(p)  // consume 'window'
                        let wmore654: int64 = 1
                        while wmore654 == 1 {
                            let ntok654: *SqlToken = sql_parser_peek(p)
                            if ntok654.token_type != TK_IDENTIFIER {
                                sql_parser_set_error(p, "intern: expected window name")
                                return node
                            }
                            let wname654: *int8 = ntok654.text
                            let wlen654: int64 = ntok654.text_len
                            sql_parser_advance(p)
                            if sql_parser_match_kw(p, KW_AS) == 0 {
                                sql_parser_set_error(p, "intern: expected AS after window name")
                                return node
                            }
                            if sql_parser_match_tt(p, TK_LPAREN) == 0 {
                                sql_parser_set_error(p, "intern: expected ( after AS")
                                return node
                            }
                            // venster-body parsen: zelfde volgorde als inline
                            let wpart654: *AstNode = null_ptr()
                            let wordt654: *AstNode = null_ptr()
                            let wdesc654: int64 = 0
                            let wframe654: int64 = 0
                            let whasframe654: int64 = 0
                            let pt654: *SqlToken = sql_parser_peek(p)
                            if pt654.token_type == TK_KEYWORD && pt654.keyword_id == KW_PARTITION {
                                sql_parser_advance(p)
                                sql_parser_match_kw(p, KW_BY)
                                wpart654 = sql_parse_expr(p)
                                if p.error != 0 { return node }
                            }
                            let ot654: *SqlToken = sql_parser_peek(p)
                            if ot654.token_type == TK_KEYWORD && ot654.keyword_id == KW_ORDER {
                                sql_parser_advance(p)
                                sql_parser_match_kw(p, KW_BY)
                                wordt654 = sql_parse_expr(p)
                                if p.error != 0 { return node }
                                let dt654: *SqlToken = sql_parser_peek(p)
                                if dt654.token_type == TK_KEYWORD && dt654.keyword_id == KW_DESC {
                                    wdesc654 = 1
                                    sql_parser_advance(p)
                                } else {
                                    if dt654.token_type == TK_KEYWORD && dt654.keyword_id == KW_ASC {
                                        sql_parser_advance(p)
                                    }
                                }
                            }
                            // frame (ROWS|RANGE|GROUPS ...): hergebruik
                            // noo645_bound_code; intern: GROUPS + EXCLUDE
                            let ftype654: int64 = noo702_frame_unit(p)
                            if ftype654 >= 0 {
                                    sql_parser_advance(p)
                                    let bt654: *SqlToken = sql_parser_peek(p)
                                    if bt654.token_type == TK_KEYWORD && bt654.keyword_id == KW_BETWEEN {
                                        sql_parser_advance(p)
                                    }
                                    // intern: heap-box i.p.v. &-out-param; codegen-hoist-box lekte per parse.
                                    let pld654: *int64 = noodle_alloc(8)
                                    let lcode654: int64 = noo645_bound_code(p, pld654)
                                    let ldir654: int64 = pld654[0]
                                    noodle_free(pld654 as int64)
                                    if lcode654 == 0 - 1 {
                                        let lb654: *SqlToken = sql_parser_peek(p)
                                        if lb654.token_type == TK_INTEGER {
                                            let nv654: int64 = lb654.int_val
                                            sql_parser_advance(p)
                                            let rt654: *SqlToken = sql_parser_peek(p)
                                            if rt654.token_type == TK_IDENTIFIER && rt654.text_len == 9 {
                                                if sql_iequals_str(rt654.text, "preceding", 9) == 1 { ldir654 = 0; lcode654 = 3 + nv654; sql_parser_advance(p) }
                                                if sql_iequals_str(rt654.text, "following", 9) == 1 { ldir654 = 1; lcode654 = 3 + nv654; sql_parser_advance(p) }
                                            }
                                        }
                                    }
                                    let hcode654: int64 = 1
                                    let hdir654: int64 = 2
                                    let at654: *SqlToken = sql_parser_peek(p)
                                    if at654.token_type == TK_KEYWORD && at654.keyword_id == KW_AND {
                                        sql_parser_advance(p)
                                        // intern: heap-box i.p.v. &-out-param (per-parse lek).
                                        let phd654: *int64 = noodle_alloc(8)
                                        hcode654 = noo645_bound_code(p, phd654)
                                        hdir654 = phd654[0]
                                        noodle_free(phd654 as int64)
                                        if hcode654 == 0 - 1 {
                                            let it654: *SqlToken = sql_parser_peek(p)
                                            if it654.token_type == TK_INTEGER {
                                                let hv654: int64 = it654.int_val
                                                sql_parser_advance(p)
                                                let rt2_654: *SqlToken = sql_parser_peek(p)
                                                if rt2_654.token_type == TK_IDENTIFIER && rt2_654.text_len == 9 {
                                                    if sql_iequals_str(rt2_654.text, "preceding", 9) == 1 { hdir654 = 0; hcode654 = 3 + hv654; sql_parser_advance(p) }
                                                    if sql_iequals_str(rt2_654.text, "following", 9) == 1 { hdir654 = 1; hcode654 = 3 + hv654; sql_parser_advance(p) }
                                                }
                                            }
                                        }
                                    }
                                    let ex654: int64 = noo702_eat_exclude(p)
                                    if lcode654 < 0 || hcode654 < 0 || ex654 < 0 {
                                        sql_parser_set_error(p, "intern: invalid frame bound")
                                        return node
                                    }
                                    wframe654 = lcode654 | (hcode654 << 8) | (ftype654 << 16) | (ldir654 << 24) | (hdir654 << 25) | (ex654 << 27)
                                    whasframe654 = 1
                            }
                            if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                                sql_parser_set_error(p, "intern: expected ) after window specification")
                                return node
                            }
                            if no654_store(wname654, wlen654, wpart654, wordt654, wdesc654, wframe654, whasframe654) < 0 {
                                sql_parser_set_error(p, "intern: too many window definitions (max 4)")
                                return node
                            }
                            if sql_parser_match_tt(p, TK_COMMA) == 0 {
                                wmore654 = 0
                            }
                        }
                        // intern p27: gemarkeerde kopieën resolven
                        if no654_resolve_copies(node) == 0 - 1 {
                            sql_parser_set_error(p, "intern: unknown window name")
                            return node
                        }
                    }
                }
            }
        }

    // ORDER BY
    if sql_parser_match_kw(p, KW_ORDER) {
        if sql_parser_match_kw(p, KW_BY) {
            let order_items: *OrderItem = ndb_arena_alloc(16 * sizeof(OrderItem)) as *OrderItem
            let oi_count: int64 = 0
            // Parse order expressions
            let oe: *AstNode = sql_parse_expr(p)
            // NOTE: non-fatal error from expr parse
            order_items[oi_count].expr = oe
            order_items[oi_count].is_desc = 0
            order_items[oi_count].nulls_mode = 0
            if sql_parser_match_kw(p, KW_DESC) {
                order_items[oi_count].is_desc = 1
            } else {
                sql_parser_match_kw(p, KW_ASC)
            }
            let nm1: int64 = sql_parse_ob_nulls(p)
            if nm1 == 0 - 1 {
                sql_parser_set_error(p, "expected FIRST or LAST after NULLS in ORDER BY")
                return node
            }
            order_items[oi_count].nulls_mode = nm1
            oi_count = oi_count + 1
            while sql_parser_match_tt(p, TK_COMMA) {
                if oi_count >= 16 { break }
                let oe2: *AstNode = sql_parse_expr(p)
                // NOTE: non-fatal error from expr parse
                order_items[oi_count].expr = oe2
                order_items[oi_count].is_desc = 0
                order_items[oi_count].nulls_mode = 0
                if sql_parser_match_kw(p, KW_DESC) {
                    order_items[oi_count].is_desc = 1
                } else {
                    sql_parser_match_kw(p, KW_ASC)
                }
                let nm2: int64 = sql_parse_ob_nulls(p)
                if nm2 == 0 - 1 {
                    sql_parser_set_error(p, "expected FIRST or LAST after NULLS in ORDER BY")
                    return node
                }
                order_items[oi_count].nulls_mode = nm2
                oi_count = oi_count + 1
            }
            node.order_by = order_items
            node.num_order_by = oi_count
        }
    }

    // LIMIT (intern: argument is een integer-EXPRESSIE, niet alleen een
    // kale literal. Oud gedrag: alleen TK_INTEGER werd geconsumeerd ->
    // LIMIT 2+1 las alleen de 2 (stil verkeerd rijenaantal), de rest van
    // de expressie bleef liggen als trailing garbage. PG-semantiek: het
    // argument is een constant-foldbare int-expressie; niet-constant of
    // niet-integer -> 42601-klasse parse-error (PG: "argument of LIMIT
    // must not contain variables" / type error).
    if sql_parser_match_kw(p, KW_LIMIT) {
        let lim_err: int64 = sql_parse_limit_offset_arg(p, node, 1)
        if lim_err == 1 {
            return node
        }
    }

    // OFFSET (intern: skip N rows; intern: zelfde expressie-behandeling)
    if sql_parser_match_kw(p, KW_OFFSET) {
        let off_err: int64 = sql_parse_limit_offset_arg(p, node, 0)
        if off_err == 1 {
            return node
        }
    }

    // intern: OFFSET n ROWS / ROW — SQL:2008 vorm. PG: "OFFSET 2 ROWS" is
    // synoniem voor "OFFSET 2". ROW is een lexer-KEYWORD (KW_ROW=88);
    // ROWS/FIRST/NEXT/ONLY/FETCH zijn TK_IDENTIFIERs — matchen op beide
    // (helper sql_tok336_is_row) zodat identifiers als kolomnaam onaangetast
    // blijven (intern-klasse regressie veilig).
    if node.has_offset == 1 {
        let rwd: *SqlToken = sql_parser_peek(p)
        if sql_tok336_is_row(rwd) == 1 {
            sql_parser_advance(p)
        }
    }

    // intern: LIMIT ná OFFSET is legaal PG ("OFFSET 2 LIMIT 3" orakel-
    // gemeten 31aug = 3 rijen). De LIMIT-parse hierboven liep al af vóór
    // de OFFSET-clausule, dus hier een tweede kans voor een trailing LIMIT.
    if node.has_limit == 0 {
        if sql_parser_match_kw(p, KW_LIMIT) {
            let lim2_err: int64 = sql_parse_limit_offset_arg(p, node, 1)
            if lim2_err == 1 {
                return node
            }
            // LIMIT m ROWS (variant) ook hier toestaan
            let rwd2: *SqlToken = sql_parser_peek(p)
            if sql_tok336_is_row(rwd2) == 1 {
                sql_parser_advance(p)
            }
        }
    }

    // intern: FETCH FIRST/NEXT n ROWS ONLY (helper hieronder; top-level
    // fn-def i.v.m. intern registry-les).
    let f336_err: int64 = sql_parse336_fetch_clause(p, node)
    if f336_err == 1 {
        return node
    }

    // intern: OFFSET ná FETCH is óók legaal PG 18.1 (orakel 31aug:
    // "FETCH FIRST 2 ROWS WITH TIES OFFSET 1" = zelfde venster als de
    // omgekeerde volgorde). De OFFSET-parse hierboven liep al vóór FETCH,
    // dus hier een tweede kans, idem patroon als het tweede-LIMIT-blok.
    if node.has_offset == 0 {
        if sql_parser_match_kw(p, KW_OFFSET) {
            let off2_err: int64 = sql_parse_limit_offset_arg(p, node, 0)
            if off2_err == 1 {
                return node
            }
            // OFFSET n ROWS-vorm (intern)
            if node.has_offset == 1 {
                let rwd3: *SqlToken = sql_parser_peek(p)
                if sql_tok336_is_row(rwd3) == 1 {
                    sql_parser_advance(p)
                }
            }
        }
    }

    // intern: WITH TIES vereist ORDER BY (PG 18.1 orakel 31aug:
    // "WITH TIES cannot be specified without ORDER BY clause", 42601).
    // intern: deze check MOET vóór de DISTINCT ON impliciete-sort
    // synthese hieronder — met ON-keys synthetiseert de parser zelf
    // OrderItems, en dan zou de TIES-guard de query ten onrechte
    // weigeren. Orakel-meting 6sep: DISTINCT ON + WITH TIES zonder
    // ORDER BY = 42601 in PG 18.1 (impliciete sort geldt niet als
    // expliciete ORDER BY voor WITH TIES).
    if node.limit_with_ties == 1 {
        if node.num_order_by < 1 {
            sql_parser_set_error(p, "WITH TIES cannot be specified without ORDER BY clause")
            return node
        }
    }

    // intern: DISTINCT ON zonder ORDER BY — impliciete sort synthese
    // (PG transformDistinctOnClause-semantiek). Orakel PG 18.1 (6sep,
    // live-repro 3/3): "SELECT DISTINCT ON (x) ... " zonder ORDER BY is
    // geldig; PG sorteert dan impliciet op de ON-expressies zelf.
    // Vóór deze fix weigerde de executor (intern early-check) zulke
    // queries met 42P10 — een vals-positief: de gebruikers-syntax is
    // correct (ORM-kritiek: Django distinct(*fields) zonder order_by).
    // Implementatie: synthetiseer OrderItems (ASC) uit de don_exprs en
    // hang ze aan node.order_by. De bestaande pijplijn doet de rest —
    // de executor-sorteer/walks zijn allemaal num_order_by-guarded:
    //   sort (multi-key) -> WITH TIES -> intern top-1 -> LIMIT, en de
    // intern prefix-match-check ziet nu de gesynthetiseerde items als
    // perfecte prefix (triviaal gelijk aan de ON-keys). Vestigt tevens
    // 42703 op onbekende kolommen in de ON-lijst (via ndb228-walk,
    // orakel-pariteit) zonder code in de executor.
    if node.num_distinct_on > 0 {
        if node.num_order_by == 0 && node.order_by == null_ptr() as *OrderItem {
            let don810_items: *OrderItem = ndb_arena_alloc(16 * sizeof(OrderItem)) as *OrderItem
            let don810_i: int64 = 0
            while don810_i < node.num_distinct_on && don810_i < 16 {
                let don810_e: *AstNode = ndb_ast_child_at(node.don_exprs, don810_i)
                don810_items[don810_i].expr = don810_e
                don810_items[don810_i].is_desc = 0
                don810_items[don810_i].nulls_mode = 0
                don810_i = don810_i + 1
            }
            node.order_by = don810_items
            node.num_order_by = don810_i
        }
    }

    // intern: FOR [NO KEY] UPDATE / FOR [KEY] SHARE [...] — rij-locking
    // clausule ná de limit/fetch-familie (PG gram-volgorde). Return 0 =
    // geen FOR gezien of ok; 1 = parse-error al geplaatst.
    let lk_err: int64 = noo706_parse_lock_clause(p, node)
    if lk_err == 1 {
        return node
    }
    if node.lock_mode != 0 {
        // PG 0A000-pariteitsguards (orakel PG 18.1 :54330, 3sep):
        // set-ops + FOR worden afgehandeld in sql_parse_compound_query
        // (de trailing FOR valt daar ná de rechter-SELECT).
        if node.is_distinct == 1 {
            sql_parser_set_error(p, noo706_lock_err(node.lock_mode, 1))
            return node
        }
        if node.num_distinct_on > 0 {
            sql_parser_set_error(p, noo706_lock_err(node.lock_mode, 1))
            return node
        }
        if node.group_by != null_ptr() as *AstNode {
            sql_parser_set_error(p, noo706_lock_err(node.lock_mode, 2))
            return node
        }
        if node.having_expr != null_ptr() as *AstNode {
            sql_parser_set_error(p, noo706_lock_err(node.lock_mode, 3))
            return node
        }
        if noo706_has_agg_items(node) == 1 {
            sql_parser_set_error(p, noo706_lock_err(node.lock_mode, 4))
            return node
        }
        if noo706_has_window_items(node) == 1 {
            sql_parser_set_error(p, noo706_lock_win_err(node.lock_mode))
            return node
        }
    }

    return node
}

// ========================================
// PARSE: INSERT statement
// ========================================

// intern-opvolging: kolomnamen die de lexer als keyword tokenized (zoals
// 'type' -> KW_TYPE) waren alleen in expressies (intern-5) en CREATE TABLE
// geaccepteerd. De INSERT-kolomlijst en UPDATE SET-skipsten ze STIL -> de
// kolom verdween uit de parse -> statement derailde zonder error (bewijs:
// INSERT INTO t1 (id, type) VALUES (2,'RS') -> exec ok, COUNT blijft 1 —
// stille datadrop). Helper: identifier OF keyword-als-kolomnaam (met
// lparen-guard: identifier( = functie-aanroep).
fn sql_tok_is_colname(t: *SqlToken): int64 {
    if t.token_type == TK_IDENTIFIER { return 1 }
    if t.token_type == TK_KEYWORD {
        if t.keyword_id == KW_TYPE { return 1 }
    }
    return 0
}

// ========================================
// PARSE: VALUES statement (intern)
// ========================================
// VALUES (1,'a'),(2,'b') — standalone rijenbron (SQL-1992+). PG draait
// dit als gewone query met kolomnamen column1..columnN.
// AST-shape (hergebruikt INSERT-idiomen, geen nieuwe velden):
//   children      = waarde-nodes van de EERSTE rij (AstNode-array)
//   num_children  = arity (aantal kolommen)
//   left          = linked chain extra rijen (AST_VALUES-nodes via .next
//                   @288, eerste extra op .right @72 — zelfde shape als
//                   de intern multi-row INSERT-chain; .next wordt via
//                   sql_ast_set_next geschreven i.v.m. codegen-safe ptr)
//   int_val       = -1 (marker: bare VALUES, geen INSERT)
//   col_defs      = optionele col-list uit "AS t(n,c)" — GEP-veilig via
//                   byte-offsets geschreven (naam@0, len@8), zie
//                   CREATE TABLE idioom. num_col_defs = aantal.
// De FROM-variant (SELECT * FROM (VALUES ...) AS t(n,c)) parseert de
// binnen-parens met dezelfde helper en hangt het resultaat op ast.left
// van de outer SELECT — exact de intern derived-table-shape, dus de
// bestaande materialisatie-route werkt ongewijzigd.
fn sql_parse_values_stmt(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_VALUES)  // consume VALUES
    let node: *AstNode = sql_ast_alloc(AST_VALUES)
    node.int_val = 0 - 1  // bare-VALUES marker

    // Eerste tuple: ( expr, expr, ... )
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        sql_parser_set_error(p, "intern: expected ( after VALUES")
        return node
    }
    let val_list: *AstNode = ndb_arena_alloc(MAX_VALUES * sizeof(AstNode)) as *AstNode
    let val_count: int64 = 0
    let first_val: *AstNode = sql_parse_expr(p)
    if p.error != 0 { return node }
    ndb_ast_copy_to(val_list, val_count, first_val)
    val_count = val_count + 1
    while sql_parser_match_tt(p, TK_COMMA) {
        if val_count >= MAX_VALUES { break }
        let v: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return node }
        ndb_ast_copy_to(val_list, val_count, v)
        val_count = val_count + 1
    }
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        sql_parser_set_error(p, "intern: expected ) after VALUES row")
        return node
    }
    node.children = val_list
    node.num_children = val_count

    // Extra rijen: linked chain (INSERT intern idioom)
    let multi_prev: *AstNode = null
    let multi_more: int64 = sql_parser_match_tt(p, TK_COMMA)
    while multi_more == 1 {
        if sql_parser_match_tt(p, TK_LPAREN) == 0 { break }
        // arity-gesized (intern-les: geen 13.5KB per rij verspillen)
        let m_slots: int64 = val_count
        if m_slots < 1 { m_slots = 1 }
        let m_val_list: *AstNode = ndb_arena_alloc(m_slots * sizeof(AstNode)) as *AstNode
        let m_cap: int64 = m_slots
        let m_count: int64 = 0
        let mv: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return node }
        ndb_ast_copy_to(m_val_list, m_count, mv)
        m_count = m_count + 1
        while sql_parser_match_tt(p, TK_COMMA) {
            if m_count >= MAX_VALUES { break }
            if m_count >= m_cap {
                let m_cap2: int64 = m_cap * 2
                let grown: *AstNode = ndb_arena_alloc(m_cap2 * sizeof(AstNode)) as *AstNode
                let gi: int64 = 0
                while gi < m_cap {
                    let src_n: *AstNode = ndb_ptr_add_bytes(m_val_list as int64, gi * 544) as *AstNode
                    let dst_n: *AstNode = ndb_ptr_add_bytes(grown as int64, gi * 544) as *AstNode
                    ndb_ast_copy(dst_n, src_n)
                    gi = gi + 1
                }
                m_val_list = grown
                m_cap = m_cap2
            }
            let mv2: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            ndb_ast_copy_to(m_val_list, m_count, mv2)
            m_count = m_count + 1
        }
        if sql_parser_match_tt(p, TK_RPAREN) == 0 {
            sql_parser_set_error(p, "intern: expected ) after VALUES row")
            return node
        }
        let m_node: *AstNode = sql_ast_alloc(AST_VALUES)
        m_node.children = m_val_list
        m_node.num_children = m_count
        m_node.int_val = 0 - 1
        if multi_prev == null {
            node.right = m_node
        } else {
            sql_ast_set_next(multi_prev, m_node)
        }
        multi_prev = m_node
        multi_more = sql_parser_match_tt(p, TK_COMMA)
    }
    return node
}

// intern: optionele col-list na de alias van een derived rijenbron:
// "... AS t(n, c)" of "... t(n, c)". Vult vdefs (ColumnDef-array, byte-
// offsets 0/8) met naam/len; retourneert aantal, of -1 bij parse-fout.
fn sql_parse_values_col_list(p: *SqlParser, vdefs: *ColumnDef) -> int64 {
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        return 0  // geen col-list
    }
    let n: int64 = 0
    let ctok: *SqlToken = sql_parser_peek(p)
    if sql_tok_is_colname(ctok) == 1 {
        let cd0: int64 = vdefs as int64
        let nptr: *int64 = ndb_ptr_add_bytes(cd0, 0) as *int64
        nptr[0] = ctok.text as int64
        let lptr: *int64 = ndb_ptr_add_bytes(cd0, 8) as *int64
        lptr[0] = ctok.text_len
        n = 1
        sql_parser_advance(p)
    }
    while sql_parser_match_tt(p, TK_COMMA) {
        if n >= MAX_COL_DEFS { break }
        let ctok2: *SqlToken = sql_parser_peek(p)
        if sql_tok_is_colname(ctok2) == 1 {
            let cdi: int64 = ndb_ptr_add_bytes(vdefs as int64, n * 72) as int64
            let nptr2: *int64 = ndb_ptr_add_bytes(cdi, 0) as *int64
            nptr2[0] = ctok2.text as int64
            let lptr2: *int64 = ndb_ptr_add_bytes(cdi, 8) as *int64
            lptr2[0] = ctok2.text_len
            n = n + 1
            sql_parser_advance(p)
        }
    }
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        return 0 - 1  // syntax error in col-list
    }
    return n
}

// ========================================
// PARSE: generate_series rijenbron (intern)
// ========================================
// FROM generate_series(start, stop[, step]) — PG set-returning function
// als rijenbron (date-spines, histogram-buckets, test-data).
// AST-shape (spiegelt VALUES/derived-table idioom):
//   node_type    = AST_GEN_SERIES (122)
//   left         = eerste arg; extra args via .next-chain (zelfde
//                  chain-via-last idioom als function-call args, intern)
//   int_val      = aantal args (2 of 3)
//   col_defs/num_col_defs = optionele col-lijst uit alias(n)
// De executor materialiseert via de intern derived-table route (sub-AST
// op ast.left van de outer SELECT) — zelfde vorm als FROM (VALUES ..).
fn sql_parse_gen_series_args(p: *SqlParser): *AstNode {
    let node: *AstNode = sql_ast_alloc(AST_GEN_SERIES)
    if sql_parser_check_tt(p, TK_RPAREN) == 1 {
        sql_parser_set_error(p, "intern: generate_series needs 2 or 3 args")
        return node
    }
    let first_arg: *AstNode = sql_parse_expr(p)
    if p.error != 0 { return node }
    node.left = first_arg
    let last_arg: *AstNode = first_arg
    let count: int64 = 1
    while sql_parser_match_tt(p, TK_COMMA) {
        let next_arg: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return node }
        sql_ast_set_next(last_arg, next_arg)
        last_arg = next_arg
        count = count + 1
    }
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        sql_parser_set_error(p, "intern: expected ) after generate_series args")
        return node
    }
    if count < 2 {
        sql_parser_set_error(p, "intern: generate_series needs 2 or 3 args")
        return node
    }
    if count > 3 {
        sql_parser_set_error(p, "intern: generate_series needs 2 or 3 args")
        return node
    }
    node.int_val = count
    return node
}

fn sql_parse_insert(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_INSERT)  // consume INSERT
    let node: *AstNode = sql_ast_alloc(AST_INSERT)

    // OR REPLACE / OR IGNORE
    node.insert_mode = 0
    if sql_parser_match_kw(p, KW_OR) {
        if sql_parser_match_kw(p, KW_REPLACE) {
            node.insert_mode = 1
        } else {
            if sql_parser_match_kw(p, KW_IGNORE) {
                node.insert_mode = 2
            }
        }
    }

    // INTO
    sql_parser_match_kw(p, KW_INTO)

    // Table name
    // intern: [schema.]tabel — kwalificatie strippen (INSERT INTO public.t)
    let ins_tn: *int64 = noodle_alloc(8)
    let ins_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, ins_tn, ins_tl) == 1 {
        node.from_table = ins_tn[0] as *int8
        node.from_table_len = ins_tl[0]
    } else {
        sql_parser_set_error(p, "expected table name in INSERT")
        noodle_free(ins_tn as int64)
        noodle_free(ins_tl as int64)
        return node
    }
    noodle_free(ins_tn as int64)
    noodle_free(ins_tl as int64)

    // Optional column list: (col1, col2, ...)
    if sql_parser_match_tt(p, TK_LPAREN) {
        let col_names: *AstNode = ndb_arena_alloc(MAX_COL_DEFS * sizeof(AstNode)) as *AstNode
        let col_count: int64 = 0
        let ctok: *SqlToken = sql_parser_peek(p)
        if sql_tok_is_colname(ctok) == 1 {
            let cn: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
            cn.name = ctok.text
            cn.name_len = ctok.text_len
            ndb_ast_copy_to(col_names, col_count, cn)
            col_count = col_count + 1
            sql_parser_advance(p)
        }
        while sql_parser_match_tt(p, TK_COMMA) {
            if col_count >= MAX_COL_DEFS { break }
            let ctok2: *SqlToken = sql_parser_peek(p)
            if sql_tok_is_colname(ctok2) == 1 {
                let cn2: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
                cn2.name = ctok2.text
                cn2.name_len = ctok2.text_len
                ndb_ast_copy_to(col_names, col_count, cn2)
                col_count = col_count + 1
                sql_parser_advance(p)
            }
        }
        node.children = col_names
        node.num_children = col_count
        sql_parser_match_tt(p, TK_RPAREN)
    }

    // VALUES — intern: INSERT-source is VALUES | SELECT | DEFAULT.
    // op-veld als source-marker (1=SELECT, 2=DEFAULT; op is vrij op
    // INSERT-nodes en blijft 0 in sql_ast_alloc-init).
    if sql_parser_check_kw(p, KW_VALUES) == 1 {
        sql_parser_advance(p)
    } else {
        if sql_parser_check_kw(p, KW_DEFAULT) == 1 {
            // INSERT INTO t DEFAULT VALUES — 1 rij volledig defaults (PG).
            node.op = 2
            sql_parser_advance(p)
            if sql_parser_match_kw(p, KW_VALUES) == 0 {
                sql_parser_set_error(p, "expected VALUES in INSERT")
                return node
            }
            node.left = null_ptr()
            node.int_val = 0
            node.num_children = 0
            return node
        }
        if sql_parser_check_kw(p, KW_SELECT) == 1 {
            // intern: INSERT INTO t [(cols)] SELECT ... — sub-select-AST
            // op node.left; executor draait hem per-rij (ndb750).
            node.op = 1
            let sel: *AstNode = sql_parse_select(p)
            if p.error != 0 { return node }
            node.left = sel
            return node
        }
        sql_parser_set_error(p, "expected VALUES in INSERT")
        return node
    }

    // Parse value tuple(s)
    let val_list: *AstNode = ndb_arena_alloc(MAX_VALUES * sizeof(AstNode)) as *AstNode
    let val_count: int64 = 0

    // (val1, val2, ...)
    if sql_parser_match_tt(p, TK_LPAREN) {
        let first_val: *AstNode = sql_parse_expr(p)
        if p.error != 0 { return node }
        ndb_ast_copy_to(val_list, val_count, first_val)
        val_count = val_count + 1
        while sql_parser_match_tt(p, TK_COMMA) {
            if val_count >= MAX_VALUES { break }
            let v: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            ndb_ast_copy_to(val_list, val_count, v)
            val_count = val_count + 1
        }
        sql_parser_match_tt(p, TK_RPAREN)
    }

    node.left = val_list
    node.int_val = val_count

    // intern: kolomlijst vs tuple-arity — PG 42601. Stil NULL-vullen
    // (minder waarden) of stille drop (meer) is datacorruptie; PG
    // weigert: "INSERT has more target columns than expressions" /
    // "...more expressions than target columns".
    if node.num_children > 0 {
        if node.int_val != node.num_children {
            if node.int_val < node.num_children {
                sql_parser_set_error(p, "INSERT has more target columns than expressions")
            } else {
                sql_parser_set_error(p, "INSERT has more expressions than target columns")
            }
            return node
        }
    }

    // intern: multi-row VALUES — INSERT ... VALUES (..),(..),(..)
    // Extra tuples worden als linked list op node.right gehangen; elke
    // extra-tuple node heeft eigen left=value-array + int_val=-count.
    // ndb_exec_insert loopt deze lijst af (executie = herhaalde single-row
    // inserts, waardoor OR REPLACE/IGNORE/triggers per rij gelden).
    if p.error == 0 {
        let multi_prev: *AstNode = null
        let multi_more: int64 = sql_parser_match_tt(p, TK_COMMA)
        while multi_more == 1 {
            let lp_ok: int64 = sql_parser_match_tt(p, TK_LPAREN)
            if lp_ok == 0 { break }
            // intern: arity-gesized i.p.v. MAX_VALUES-slots. Vaste
            // MAX_VALUES(32) * sizeof(AstNode)(424) = 13.5KB per rij
            // verschroonde 434MB bij een 32K-rij INSERT (en 3x zo veel
            // bij de nieuwe 2M-token cap). Eerste extra-tuple erft de
            // arity van de hoofd-tuple; daarna breidt de array alleen
            // uit als een latere tuple breder is (waarden > slots worden
            // nog steeds door de MAX_VALUES-break hieronder geweigerd).
            let m_slots: int64 = val_count
            if m_slots < 1 { m_slots = 1 }
            let m_val_list: *AstNode = ndb_arena_alloc(m_slots * sizeof(AstNode)) as *AstNode
            let m_cap: int64 = m_slots
            let m_count: int64 = 0
            let mv: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            ndb_ast_copy_to(m_val_list, m_count, mv)
            m_count = m_count + 1
            while sql_parser_match_tt(p, TK_COMMA) {
                if m_count >= MAX_VALUES { break }
                // rij breder dan de hoofd-tuple -> array groeit (verdubbel)
                if m_count >= m_cap {
                    let m_cap2: int64 = m_cap * 2
                    let grown_arr: *AstNode = ndb_arena_alloc(m_cap2 * sizeof(AstNode)) as *AstNode
                    let gi: int64 = 0
                    while gi < m_cap {
                        let src_n: *AstNode = ndb_ptr_add_bytes(m_val_list as int64, gi * 544) as *AstNode
                        let dst_n: *AstNode = ndb_ptr_add_bytes(grown_arr as int64, gi * 544) as *AstNode
                        ndb_ast_copy(dst_n, src_n)
                        gi = gi + 1
                    }
                    m_val_list = grown_arr
                    m_cap = m_cap2
                }
                let mv2: *AstNode = sql_parse_expr(p)
                if p.error != 0 { return node }
                ndb_ast_copy_to(m_val_list, m_count, mv2)
                m_count = m_count + 1
            }
            sql_parser_match_tt(p, TK_RPAREN)
            let m_node: *AstNode = sql_ast_alloc(AST_INSERT)
            m_node.left = m_val_list
            m_node.int_val = m_count
            // intern: extra-rij arity-check — PG 42601 (rij breder/
            // smaller dan doel): kolomlijst indien aanwezig, anders de
            // tabel-arity die de executor ziet (hoofdtuple-arity zonder
            // kolomlijst). Multi-row rijen MOETEN homogeen zijn.
            if node.num_children > 0 {
                if m_count != node.num_children {
                    sql_parser_set_error(p, "VALUES lists must all be the same length")
                    return node
                }
            } else {
                if val_count > 0 {
                    if m_count != val_count {
                        sql_parser_set_error(p, "VALUES lists must all be the same length")
                        return node
                    }
                }
            }
            // intern: overerf tabel/column-list/modus van de hoofd-node
            m_node.from_table = node.from_table
            m_node.from_table_len = node.from_table_len
            m_node.insert_mode = node.insert_mode
            m_node.children = node.children
            m_node.num_children = node.num_children
            if multi_prev == null {
                node.right = m_node
            } else {
                sql_ast_set_next(multi_prev, m_node)
            }
            multi_prev = m_node
            multi_more = sql_parser_match_tt(p, TK_COMMA)
        }
    }

    // intern: ON CONFLICT [(target)] DO NOTHING / DO UPDATE SET ...
    // Vóór RETURNING; multi-row-tuples erven de modus via insert_mode.
    if sql_parser_match_kw(p, KW_ON) {
        if sql_parser_match_kw(p, KW_CONFLICT) {
            // target: (col-list) | ON CONSTRAINT naam | bare (geen)
            if sql_parser_match_kw(p, KW_ON) {
                // ON CONSTRAINT <name>
                if sql_parser_match_kw(p, KW_CONSTRAINT) {
                    let ctok659: *SqlToken = sql_parser_peek(p)
                    if sql_tok_is_colname(ctok659) == 1 {
                        node.join_table = ctok659.text
                        node.join_table_len = ctok659.text_len
                        node.like_escape_mode = 1  // marker: constraint-target
                        sql_parser_advance(p)
                    }
                }
            } else {
                if sql_parser_match_tt(p, TK_LPAREN) {
                    // (col1, col2, ...) — eerste naam bewaren (PK-match);
                    // meerdere target-kolommen via next-chain op children is
                    // bewust achterwege gelaten: executor matcht op PK.
                    let tk659: *SqlToken = sql_parser_peek(p)
                    if sql_tok_is_colname(tk659) == 1 {
                        node.join_table = tk659.text
                        node.join_table_len = tk659.text_len
                        sql_parser_advance(p)
                    }
                    while sql_parser_match_tt(p, TK_COMMA) {
                        let tk2_659: *SqlToken = sql_parser_peek(p)
                        if sql_tok_is_colname(tk2_659) == 1 {
                            sql_parser_advance(p)
                        }
                    }
                    sql_parser_match_tt(p, TK_RPAREN)
                }
            }
            // WHERE-predicaat op target wordt niet ondersteund — PG-validatie
            // buiten scope van dit ticket; accepted as gap.
            if sql_parser_match_kw(p, KW_DO) {
                if sql_parser_match_kw(p, KW_NOTHING) {
                    node.insert_mode = 2  // OR IGNORE-pad (PG-equivalent)
                } else {
                    if sql_parser_match_kw(p, KW_UPDATE) {
                        if sql_parser_match_kw(p, KW_SET) == 0 {
                            sql_parser_set_error(p, "expected SET in ON CONFLICT DO UPDATE")
                            return node
                        }
                        // SET-lijst: zelfde parse-vorm als UPDATE
                        let set_items659: *AstNode = ndb_arena_alloc(MAX_COL_DEFS * sizeof(AstNode)) as *AstNode
                        let set_count659: int64 = 0
                        let st659: *SqlToken = sql_parser_peek(p)
                        if sql_tok_is_colname(st659) == 1 {
                            let scol659: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
                            scol659.name = st659.text
                            scol659.name_len = st659.text_len
                            sql_parser_advance(p)
                            if sql_parser_match_tt(p, TK_OP_EQ) {
                                let sval659: *AstNode = sql_parse_expr(p)
                                if p.error != 0 { return node }
                                let asg659: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
                                asg659.op = TK_OP_EQ
                                asg659.left = scol659
                                asg659.right = sval659
                                ndb_ast_copy_to(set_items659, set_count659, asg659)
                                set_count659 = set_count659 + 1
                            }
                        }
                        while sql_parser_match_tt(p, TK_COMMA) {
                            if set_count659 >= MAX_COL_DEFS { break }
                            let st2_659: *SqlToken = sql_parser_peek(p)
                            if sql_tok_is_colname(st2_659) == 1 {
                                let scol2_659: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
                                scol2_659.name = st2_659.text
                                scol2_659.name_len = st2_659.text_len
                                sql_parser_advance(p)
                                if sql_parser_match_tt(p, TK_OP_EQ) {
                                    let sval2_659: *AstNode = sql_parse_expr(p)
                                    if p.error != 0 { return node }
                                    let asg2_659: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
                                    asg2_659.op = TK_OP_EQ
                                    asg2_659.left = scol2_659
                                    asg2_659.right = sval2_659
                                    ndb_ast_copy_to(set_items659, set_count659, asg2_659)
                                    set_count659 = set_count659 + 1
                                }
                            }
                        }
                        node.join_on = set_items659
                        node.offset_val = set_count659  # SET-count (num_children = kolomlijst!)
                        node.insert_mode = 5
                        // intern: optionele WHERE op DO UPDATE — predicaat
                        // over de BESTAANDE rij (PG: WHERE wordt eerst
                        // geëvalueerd; false -> rij ongewijzigd laten, geen
                        // fout, geen insert). Vrij veld: having_expr (zelfde
                        // hergebruik-idioom als intern op WINDOW-nodes;
                        // sql_ast_alloc zeroet het op INSERT-nodes).
                        if sql_parser_match_kw(p, KW_WHERE) {
                            node.having_expr = sql_parse_expr(p)
                            if p.error != 0 { return node }
                        }
                    } else {
                        sql_parser_set_error(p, "expected NOTHING or UPDATE after DO")
                        return node
                    }
                }
            } else {
                sql_parser_set_error(p, "expected DO after ON CONFLICT")
                return node
            }
        } else {
            sql_parser_set_error(p, "expected CONFLICT after ON")
            return node
        }
    }

    // intern: de multi-row-tuples erven insert_mode op de inherit-site
    // VÓÓR deze clausule (r14115 draait vóór de ON CONFLICT-parse) —
    // extra-tuples vielen terug op plain insert en faalden met 23505 op
    // het conflict dat de hoofd-node allang als DO UPDATE/DO NOTHING
    // behandelde. Her-propageer de definitieve modus over de hele keten
    // (right + next-chain, zelfde raw-288-traversal als de executor-driver)
    // plus de clausule-velden die de executor-tak per node leest: join_on
    // (SET-assignments), offset_val (SET-count), having_expr (intern
    // WHERE), join_table/len + like_escape_mode (conflict-target). Zonder
    // deze velden draait de DO UPDATE-tak op extra-tuples met een lege
    // SET-lijst (affected 1, rij ongewijzigd — stil verkeerd).
    // Voor OR REPLACE/IGNORE (vóór multi-row gezet) is dit een no-op.
    if node.insert_mode != 0 {
        let em1022: *AstNode = node.right
        while em1022 != null_ptr() {
            em1022.insert_mode = node.insert_mode
            em1022.join_on = node.join_on
            em1022.offset_val = node.offset_val
            em1022.having_expr = node.having_expr
            em1022.join_table = node.join_table
            em1022.join_table_len = node.join_table_len
            em1022.like_escape_mode = node.like_escape_mode
            let em_raw1022: int64 = ndb_ptr_add_bytes(em1022 as int64, 288)
            let em_p1022: *int64 = em_raw1022 as *int64
            em1022 = em_p1022[0] as *AstNode
        }
    }

    // intern: RETURNING <items> — na VALUES/multi-row, vóór statement-einde
    sql_parse_returning(p, node)

    return node
}

// ========================================
// PARSE: UPDATE statement
// ========================================

fn sql_parse_update(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_UPDATE)
    let node: *AstNode = sql_ast_alloc(AST_UPDATE)

    // Table name (intern: [schema.]tabel — kwalificatie strippen)
    let up_tn: *int64 = noodle_alloc(8)
    let up_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, up_tn, up_tl) == 1 {
        node.from_table = up_tn[0] as *int8
        node.from_table_len = up_tl[0]
    } else {
        sql_parser_set_error(p, "expected table name in UPDATE")
        noodle_free(up_tn as int64)
        noodle_free(up_tl as int64)
        return node
    }
    noodle_free(up_tn as int64)
    noodle_free(up_tl as int64)

    // SET
    if sql_parser_match_kw(p, KW_SET) == 0 {
        sql_parser_set_error(p, "expected SET in UPDATE")
        return node
    }

    // SET assignments: col = expr [, col = expr]*
    let set_items: *AstNode = ndb_arena_alloc(MAX_COL_DEFS * sizeof(AstNode)) as *AstNode
    let set_count: int64 = 0

    // First assignment
    let col_tok: *SqlToken = sql_parser_peek(p)
    if sql_tok_is_colname(col_tok) == 1 {
        let col_node: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
        col_node.name = col_tok.text
        col_node.name_len = col_tok.text_len
        sql_parser_advance(p)
        if sql_parser_match_tt(p, TK_OP_EQ) {
            let val: *AstNode = sql_parse_expr(p)
            if p.error != 0 { return node }
            let assign: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
            assign.op = TK_OP_EQ
            assign.left = col_node
            assign.right = val
            ndb_ast_copy_to(set_items, set_count, assign)
            set_count = set_count + 1
        }
    }
    while sql_parser_match_tt(p, TK_COMMA) {
        if set_count >= MAX_COL_DEFS { break }
        let ct2: *SqlToken = sql_parser_peek(p)
        if sql_tok_is_colname(ct2) == 1 {
            let cn2: *AstNode = sql_ast_alloc(AST_EXPR_COLUMN)
            cn2.name = ct2.text
            cn2.name_len = ct2.text_len
            sql_parser_advance(p)
            if sql_parser_match_tt(p, TK_OP_EQ) {
                let val2: *AstNode = sql_parse_expr(p)
                if p.error != 0 { return node }
                let assign2: *AstNode = sql_ast_alloc(AST_EXPR_BINARY)
                assign2.op = TK_OP_EQ
                assign2.left = cn2
                assign2.right = val2
                ndb_ast_copy_to(set_items, set_count, assign2)
                set_count = set_count + 1
            }
        }
    }

    node.children = set_items
    node.num_children = set_count

    // intern r288-D1: UPDATE .. FROM <table> [alias] — join-bron. Wordt
    // in de executor gerealiseerd als table2/row2 + g_join_alias (intern
    // qualifier-resolutie), self-join via alias-onderscheid. Bare "FROM"
    // zonder tabelnaam = PG 42601.
    if sql_parser_match_kw(p, KW_FROM) {
        let uf_tn: *int64 = noodle_alloc(8)
        let uf_tl: *int64 = noodle_alloc(8)
        if sql_parse_table_ref(p, uf_tn, uf_tl) == 1 {
            node.join_table = uf_tn[0] as *int8
            node.join_table_len = uf_tl[0]
        } else {
            sql_parser_set_error(p, "expected table name after FROM in UPDATE")
            noodle_free(uf_tn as int64)
            noodle_free(uf_tl as int64)
            return node
        }
        noodle_free(uf_tn as int64)
        noodle_free(uf_tl as int64)
        node.join_type = 1
        // Optionele alias ([AS] naam) — intern idioom
        sql_parser_match_kw(p, KW_AS)
        let uf_at: *SqlToken = sql_parser_peek(p)
        if uf_at.token_type == TK_IDENTIFIER {
            node.join_alias = uf_at.text
            node.join_alias_len = uf_at.text_len
            sql_parser_advance(p)
        }
    }

    // WHERE
    if sql_parser_match_kw(p, KW_WHERE) {
        node.where_expr = sql_parse_expr(p)
        if p.error != 0 { return node }
    }

    // intern: RETURNING <items>
    sql_parse_returning(p, node)

    return node
}

// ========================================
// PARSE: DELETE statement
// ========================================

fn sql_parse_delete(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_DELETE)  // consume DELETE
    let node: *AstNode = sql_ast_alloc(AST_DELETE)

    // FROM
    sql_parser_match_kw(p, KW_FROM)

    // Table name (intern: [schema.]tabel — kwalificatie strippen)
    let dl_tn: *int64 = noodle_alloc(8)
    let dl_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, dl_tn, dl_tl) == 1 {
        node.from_table = dl_tn[0] as *int8
        node.from_table_len = dl_tl[0]
    } else {
        sql_parser_set_error(p, "expected table name in DELETE")
        noodle_free(dl_tn as int64)
        noodle_free(dl_tl as int64)
        return node
    }
    noodle_free(dl_tn as int64)
    noodle_free(dl_tl as int64)

    // intern (r288-D3): DELETE FROM t USING <table> [alias] — join-bron.
    // Spiegelt het bewezen D1-patroon (UPDATE..FROM, 318446fb5): join_table/
    // join_alias + join_type=1 activeren table2/row2 + g_join_alias in de
    // executor. Bare USING zonder tabelnaam = PG 42601.
    if sql_parser_match_kw(p, KW_USING) {
        let du_tn: *int64 = noodle_alloc(8)
        let du_tl: *int64 = noodle_alloc(8)
        if sql_parse_table_ref(p, du_tn, du_tl) == 1 {
            node.join_table = du_tn[0] as *int8
            node.join_table_len = du_tl[0]
        } else {
            sql_parser_set_error(p, "expected table name after USING in DELETE")
            noodle_free(du_tn as int64)
            noodle_free(du_tl as int64)
            return node
        }
        noodle_free(du_tn as int64)
        noodle_free(du_tl as int64)
        node.join_type = 1
        // Optionele alias ([AS] naam) — intern idioom, gelijk aan D1
        sql_parser_match_kw(p, KW_AS)
        let du_at: *SqlToken = sql_parser_peek(p)
        if du_at.token_type == TK_IDENTIFIER {
            node.join_alias = du_at.text
            node.join_alias_len = du_at.text_len
            sql_parser_advance(p)
        }
    }

    // WHERE
    if sql_parser_match_kw(p, KW_WHERE) {
        node.where_expr = sql_parse_expr(p)
        if p.error != 0 { return node }
    }

    // intern: RETURNING <items>
    sql_parse_returning(p, node)

    return node
}

// ========================================
// PARSE: CREATE VIEW / DROP VIEW (intern)
// ========================================

fn sql_parse_create_view(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_CREATE)
    sql_parser_match_kw(p, KW_VIEW)
    // intern: PG-18.1-orakel wijst 'CREATE VIEW IF NOT EXISTS' af met
    // 42601 'syntax error at or near "NOT"' — de clause bestaat niet voor
    // views. Voorheen werd ze stil geconsumeerd (vertekende pariteit).
    if sql_parser_check_kw(p, KW_IF) == 1 {
        sql_parser_set_error(p, "syntax error: IF NOT EXISTS is not supported for CREATE VIEW (PG 42601)")
        return sql_ast_alloc(AST_CREATE_VIEW)
    }

    let node: *AstNode = sql_ast_alloc(AST_CREATE_VIEW)

    // View name
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected view name")
        return node
    }

    // AS keyword
    if sql_parser_match_kw(p, KW_AS) == 0 {
        sql_parser_set_error(p, "expected AS in CREATE VIEW")
        return node
    }

    // Capture the rest of the SQL as the view's SELECT statement text
    // The token text points into the original source buffer which will be freed.
    // We must copy the text now.
    // Scan from current position to find the remaining SELECT text.
    let cur_tok2: *SqlToken = sql_parser_peek(p)
    let sel_start: *int8 = cur_tok2.text
    // Find length by scanning for null terminator
    let sel_len: int64 = 0
    let scan_p: *int8 = sel_start
    while scan_p[0] != 0 {
        sel_len = sel_len + 1
        scan_p = ndb_ptr_add_bytes(scan_p, 1) as *int8
    }
    // Copy the SELECT text so it survives after the source buffer is freed
    node.string_val = string_dup_len(sel_start, sel_len)
    node.string_val_len = sel_len
    node.left = null_ptr()
    node.right = null_ptr()

    // intern: de view-SQL is ruw gecaptured tot het einde van de buffer —
    // er zijn daardoor geen tokens meer om te parsen. Zet de parser expliciet
    // op het EOF-token zodat de trailing-token check in ndb_sql_parse/
    // ndb_debug_parse dit statement terecht als "volledig geconsumeerd"
    // behandelt (dezelfde eis als PG: alles na AS <query> hoort bij de view).
    p.pos = p.num_tokens - 1

    return node
}

// intern: matview-parse-helpers -------------------------------------------
// MATERIALIZED/CONCURRENTLY/VIEW-subwoord blijven bewust identifier-tekst
// (intern-les: alleen syntactische woorden krijgen keyword-status; een
// kolom 'materialized' moet een gewone identifier blijven).
fn ndb817_tok_ieq(tok: *SqlToken, word: *int8, wlen: int64): int64 {
    if tok.token_type != TK_IDENTIFIER { return 0 }
    if tok.text_len != wlen { return 0 }
    return sql_iequals_str(tok.text, word, wlen)
}

// PARSE: CREATE MATERIALIZED VIEW (intern). Echte storage via de executor
// (lazy tabel + __ndb_matviews-registry). Orakel 25sep: IF NOT EXISTS =
// stil OK op duplicate (in tegenstelling tot CREATE VIEW).
fn sql817_parse_create_matview(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_CREATE)
    let mtok: *SqlToken = sql_parser_peek(p)
    if ndb817_tok_ieq(mtok, "materialized", 12) == 0 {
        sql_parser_set_error(p, "syntax error: expected MATERIALIZED")
        return sql_ast_alloc(AST_CREATE_MATVIEW)
    }
    sql_parser_advance(p)
    sql_parser_match_kw(p, KW_VIEW)
    let node: *AstNode = sql_ast_alloc(AST_CREATE_MATVIEW)
    if sql_parser_check_kw(p, KW_IF) == 1 {
        sql_parser_match_kw(p, KW_IF)
        if sql_parser_match_kw(p, KW_NOT) == 0 {
            sql_parser_set_error(p, "syntax error: expected NOT after IF")
            return node
        }
        if sql_parser_match_kw(p, KW_EXISTS) == 0 {
            sql_parser_set_error(p, "syntax error: expected EXISTS after IF NOT")
            return node
        }
        node.insert_mode = 1
    }
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected materialized view name")
        return node
    }
    if sql_parser_match_kw(p, KW_AS) == 0 {
        sql_parser_set_error(p, "expected AS in CREATE MATERIALIZED VIEW")
        return node
    }
    // RAW-capture idioom (intern): alles na AS hoort bij de query.
    let cur_tok2: *SqlToken = sql_parser_peek(p)
    let sel_start: *int8 = cur_tok2.text
    let sel_len: int64 = 0
    let scan_p: *int8 = sel_start
    while scan_p[0] != 0 {
        sel_len = sel_len + 1
        scan_p = ndb_ptr_add_bytes(scan_p, 1) as *int8
    }
    // Trailing ';' hoort niet bij de query-body (executor herparst de
    // body; een ';' daarin parset niet).
    if sel_len > 0 {
        if sel_start[sel_len - 1] == 59 {  // ';'
            sel_len = sel_len - 1
        }
    }
    // intern: trailing WITH [NO] DATA-strip (orakel 25sep: WITH NO DATA =
    // unpopulated, WITH DATA = populated). Zonder strip parst de herparste
    // sub-select 42601 op de clause. NB: alleen strippen als het WERKELIJK
    // de clause is (alias 'data' zonder WITH-prefix blijft staan).
    let t817w: int64 = ndb817_trim_end(sel_start, sel_len)
    if t817w >= 4 {
        if sql_iequals_str(ndb_ptr_add_bytes(sel_start, t817w - 4) as *int8, "data", 4) == 1 {
            t817w = ndb817_trim_end(sel_start, t817w - 4)
            if t817w >= 2 {
                if sql_iequals_str(ndb_ptr_add_bytes(sel_start, t817w - 2) as *int8, "no", 2) == 1 {
                    t817w = ndb817_trim_end(sel_start, t817w - 2)
                    if t817w >= 4 {
                        if sql_iequals_str(ndb_ptr_add_bytes(sel_start, t817w - 4) as *int8, "with", 4) == 1 {
                            t817w = ndb817_trim_end(sel_start, t817w - 4)
                            sel_len = t817w
                            node.int_val = 1
                        }
                    }
                } else {
                    if t817w >= 4 {
                        if sql_iequals_str(ndb_ptr_add_bytes(sel_start, t817w - 4) as *int8, "with", 4) == 1 {
                            t817w = ndb817_trim_end(sel_start, t817w - 4)
                            sel_len = t817w
                        }
                    }
                }
            }
        }
    }
    node.string_val = string_dup_len(sel_start, sel_len)
    node.string_val_len = sel_len
    node.left = null_ptr()
    node.right = null_ptr()
    p.pos = p.num_tokens - 1
    return node
}

// intern helper: trailing whitespace strippen (lengte teruggeven).
fn ndb817_trim_end(s: *int8, len: int64): int64 {
    let t: int64 = len
    while t > 0 {
        let c: int64 = s[t - 1]
        if c == 32 || c == 9 || c == 10 || c == 13 {
            t = t - 1
        } else {
            return t
        }
    }
    return t
}

// PARSE: REFRESH MATERIALIZED VIEW <naam> [CONCURRENTLY] [WITH [NO] DATA]
// (intern). AstNode-slots zonder stride-wijziging:
//   offset_val = 817 (executor-dispatch-marker)
//   insert_mode bit0 = WITH NO DATA, bit1 = CONCURRENTLY
//   name/from_table = mv-naam
fn sql817_parse_refresh(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_REFRESH)
    let mtok: *SqlToken = sql_parser_peek(p)
    if ndb817_tok_ieq(mtok, "materialized", 12) == 0 {
        sql_parser_set_error(p, "syntax error: expected MATERIALIZED")
        return sql_ast_alloc(AST_SELECT)
    }
    sql_parser_advance(p)
    sql_parser_match_kw(p, KW_VIEW)
    let node: *AstNode = sql_ast_alloc(265)
    node.offset_val = 0
    let cmtok: *SqlToken = sql_parser_peek(p)
    if ndb817_tok_ieq(cmtok, "concurrently", 12) == 1 {
        node.insert_mode = node.insert_mode + 2
        sql_parser_advance(p)
    }
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        node.from_table = tok.text
        node.from_table_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected materialized view name")
        return node
    }
    if sql_parser_check_kw(p, KW_WITH) == 1 {
        sql_parser_match_kw(p, KW_WITH)
        // Orakel: WITH (NO DATA)-haakvorm = 42601 'syntax error at or
        // near "("' — vóór de NO/DATA-matching detecteren.
        let lt: *SqlToken = sql_parser_peek(p)
        if lt.text_len == 1 {
            if lt.text[0] == 40 {  // '('
                sql_parser_set_error(p, "syntax error at or near \"(\"")
                return node
            }
        }
        // intern r4: NO/DATA zijn GÉEN keywords in deze parser (KW_NO
        // bestaat niet — stil-0-resolve intern-vorm, matchte willekeurige
        // identifiers). Text-peek idioom (zelfde vorm als de '('-check).
        let is_no817: int64 = 0
        if ndb817_tok_ieq(lt, "no", 2) == 1 {
            is_no817 = 1
            sql_parser_advance(p)
            lt = sql_parser_peek(p)
        }
        if ndb817_tok_ieq(lt, "data", 4) == 0 {
            sql_parser_set_error(p, "syntax error: expected DATA or NO DATA after WITH")
            return node
        }
        sql_parser_advance(p)
        if is_no817 == 1 {
            node.insert_mode = node.insert_mode + 1
        }
    }
    return node
}

// PARSE: DROP MATERIALIZED VIEW [IF EXISTS] <naam> (intern).
// AST_SELECT + offset_val = 818 (executor-dispatch-marker);
// insert_mode = 1 bij IF EXISTS (DROP VIEW-idioom).
fn sql817_parse_drop_matview(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_DROP)
    let mtok: *SqlToken = sql_parser_peek(p)
    if ndb817_tok_ieq(mtok, "materialized", 12) == 0 {
        sql_parser_set_error(p, "syntax error: expected MATERIALIZED")
        return sql_ast_alloc(AST_SELECT)
    }
    sql_parser_advance(p)
    sql_parser_match_kw(p, KW_VIEW)
    let node: *AstNode = sql_ast_alloc(266)
    node.offset_val = 0
    node.insert_mode = 0
    if sql_parser_match_kw(p, KW_IF) == 1 {
        if sql_parser_match_kw(p, KW_EXISTS) == 0 {
            sql_parser_set_error(p, "syntax error: expected EXISTS after IF")
            return node
        }
        node.insert_mode = 1
    }
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        node.from_table = tok.text
        node.from_table_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected materialized view name")
        return node
    }
    return node
}

fn sql_parse_drop_view(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_DROP)
    sql_parser_match_kw(p, KW_VIEW)
    let node: *AstNode = sql_ast_alloc(AST_DROP_VIEW)
    node.insert_mode = 0  // 0 = no IF EXISTS, 1 = IF EXISTS
    if sql_parser_match_kw(p, KW_IF) {
        sql_parser_match_kw(p, KW_EXISTS)
        node.insert_mode = 1  // IF EXISTS flag
    }

    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected view name")
        return node
    }

    return node
}

// ========================================
// PARSE: CREATE TYPE .. AS ENUM (intern)
// ========================================
// Grammar: CREATE TYPE <naam> AS ENUM ('l1','l2',..)
// Node-velden: name/name_len = enum-naam; string_val = labels-blob
// (labels aaneengesreven), left = int64-array met label-lengtes,
// int_val = aantal labels. Executor registreert in de C-registry
// (ndb842_register) vóór enige gebruik.
fn sql842_parse_create_enum(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_CREATE)
    sql_parser_match_kw(p, KW_TYPE)
    let node: *AstNode = sql_ast_alloc(AST_CREATE_ENUM842)
    // Type-naam (identifier; [schema.]prefix strippen zoals tabellen)
    let tn842: *SqlToken = sql_parser_peek(p)
    if tn842.token_type != TK_IDENTIFIER {
        if tn842.token_type != TK_KEYWORD {
            sql_parser_set_error(p, "expected type name after CREATE TYPE")
            return node
        }
    }
    // intern: schema-kwalificatie? (public.mood) — punt-scan: als de
    // volgende token een TK_DOT is, strippen we het schema-prefix.
    let nm842: *int8 = tn842.text
    let nml842: int64 = tn842.text_len
    sql_parser_advance(p)
    let dot842: *SqlToken = sql_parser_peek(p)
    if dot842.token_type == TK_DOT {
        sql_parser_advance(p)  // consume .
        let b842: *SqlToken = sql_parser_peek(p)
        if b842.token_type == TK_IDENTIFIER || b842.token_type == TK_KEYWORD {
            nm842 = b842.text
            nml842 = b842.text_len
            sql_parser_advance(p)
        } else {
            sql_parser_set_error(p, "expected type name after schema dot")
            return node
        }
    }
    node.name = nm842
    node.name_len = nml842

    // AS
    if sql_parser_match_kw(p, KW_AS) == 0 {
        sql_parser_set_error(p, "expected AS in CREATE TYPE")
        return node
    }
    // ENUM (identifier of keyword — geen KW_ENUM in de tabel; tekst-match)
    let en842: *SqlToken = sql_parser_peek(p)
    let en_ok: int64 = 0
    if en842.token_type == TK_IDENTIFIER || en842.token_type == TK_KEYWORD {
        if en842.text_len == 4 {
            if sql_iequals_str(en842.text, "enum", 4) == 1 { en_ok = 1 }
        }
    }
    if en_ok == 0 {
        sql_parser_set_error(p, "expected ENUM in CREATE TYPE")
        return node
    }
    sql_parser_advance(p)  // consume ENUM

    // ( 'l1' , 'l2' , ... )
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        sql_parser_set_error(p, "expected ( after AS ENUM")
        return node
    }
    // Labels verzamelen: string-literals uit de tokenizer-arena. We
    // bouwen 1 blob + lengte-array (NC: geen arrays-by-value).
    // Eén pass: tekst direct in de blob schrijven (arena-vrije kopie).
    let max842: int64 = 32
    let lens842: *int64 = noodle_alloc(max842 * 8) as *int64
    let blob842: *int8 = noodle_alloc(4096) as *int8
    let blen842: int64 = 0
    let n842: int64 = 0
    let done842: int64 = 0
    while done842 == 0 {
        let lt842: *SqlToken = sql_parser_peek(p)
        if lt842.token_type == TK_STRING {
            if n842 < max842 && blen842 + lt842.text_len < 4096 {
                // intern-les: directe cel-schrijving met expressie-index
                // valt stil weg in codegen — via ndb_byte_set (zelfde pad
                // als de timestamp-scanners).
                extern fn ndb_byte_set(s: *int8, idx: int64, val: int64) -> void
                extern fn ndb_byte_get(s: *int8, idx: int64) -> int64
                let li842: int64 = 0
                while li842 < lt842.text_len {
                    ndb_byte_set(blob842, blen842 + li842, ndb_byte_get(lt842.text, li842))
                    li842 = li842 + 1
                }
                blen842 = blen842 + lt842.text_len
                ndb_arr_set(lens842, n842, lt842.text_len)
                n842 = n842 + 1
            }
            sql_parser_advance(p)
            // optionele komma
            let cm842: *SqlToken = sql_parser_peek(p)
            if cm842.token_type == TK_COMMA {
                sql_parser_advance(p)
            } else {
                done842 = 1
            }
        } else {
            sql_parser_set_error(p, "expected string label in ENUM list")
            done842 = 1
        }
    }
    if sql_parser_match_tt(p, TK_RPAREN) == 0 {
        sql_parser_set_error(p, "expected ) after ENUM labels")
        noodle_free(lens842 as int64)
        noodle_free(blob842 as int64)
        return node
    }
    if n842 == 0 {
        sql_parser_set_error(p, "ENUM requires at least one label")
        noodle_free(lens842 as int64)
        noodle_free(blob842 as int64)
        return node
    }
    // Node-velden vullen: name/name_len = enum-naam; string_val = blob-
    // kopie (malloc via string_dup_len — zelfde lifetime-beleid als view-
    // SQL); left = lens-array (overdracht van ownership naar de node;
    // executor bevrijdt na registeren); int_val = n842.
    node.string_val = string_dup_len(blob842, blen842)
    node.string_val_len = blen842
    node.left = lens842 as *AstNode
    node.int_val = n842
    noodle_free(blob842 as int64)
    return node
}

// ========================================
// PARSE: DROP TYPE statement (intern)
// ========================================
// Grammar: DROP TYPE [IF EXISTS] <naam> [CASCADE | RESTRICT]
// Node-velden: name/name_len = type-naam; insert_mode 0/1 = geen/IF
// EXISTS (zelfde vlag-hergebruik als drop_view/drop_table); op = 2 bij
// CASCADE (0 = default RESTRICT-gedrag, 1 vrij gelaten voor toekomst).
// Executor: registry-unregister (tombstone) + 42704/2BP01-pariteit.
fn sql977_parse_drop_type(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_DROP)
    sql_parser_match_kw(p, KW_TYPE)
    let node: *AstNode = sql_ast_alloc(AST_DROP_TYPE977)
    node.insert_mode = 0
    if sql_parser_check_kw(p, KW_IF) == 1 {
        sql_parser_advance(p)
        if sql_parser_match_kw(p, KW_EXISTS) == 0 {
            sql_parser_set_error(p, "expected EXISTS after IF in DROP TYPE")
            return node
        }
        node.insert_mode = 1
    }
    // Type-naam: identifier of keyword-tekst (schema-stripping zoals
    // sql842_parse_create_enum — lexer foldt al, punt-scan voor prefix).
    let tn977: *SqlToken = sql_parser_peek(p)
    if tn977.token_type != TK_IDENTIFIER {
        if tn977.token_type != TK_KEYWORD {
            sql_parser_set_error(p, "expected type name after DROP TYPE")
            return node
        }
    }
    let nm977: *int8 = tn977.text
    let nml977: int64 = tn977.text_len
    sql_parser_advance(p)
    let dot977: *SqlToken = sql_parser_peek(p)
    if dot977.token_type == TK_DOT {
        sql_parser_advance(p)  // consume .
        let b977: *SqlToken = sql_parser_peek(p)
        if b977.token_type == TK_IDENTIFIER || b977.token_type == TK_KEYWORD {
            nm977 = b977.text
            nml977 = b977.text_len
            sql_parser_advance(p)
        } else {
            sql_parser_set_error(p, "expected type name after schema dot")
            return node
        }
    }
    node.name = nm977
    node.name_len = nml977
    // Optioneel CASCADE | RESTRICT (KW_CASCADE=70 bestaat al, intern;
    // RESTRICT is géén keyword — tekst-match zoals intern idioom).
    node.op = 0
    let tail977: *SqlToken = sql_parser_peek(p)
    if tail977.token_type == TK_KEYWORD {
        if tail977.keyword_id == KW_CASCADE {
            node.op = 2
            sql_parser_advance(p)
        }
    } else {
        if tail977.token_type == TK_IDENTIFIER {
            if tail977.text_len == 8 {
                if sql_iequals_str(tail977.text, "restrict", 8) == 1 {
                    node.op = 1
                    sql_parser_advance(p)
                }
            }
        }
    }
    return node
}

// ========================================
// PARSE: DROP INDEX statement (intern)
// ========================================

fn sql_parse_drop_index(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_DROP)
    sql_parser_match_kw(p, KW_INDEX)
    let node: *AstNode = sql_ast_alloc(AST_DROP_INDEX)
    node.insert_mode = 0  // 0 = no IF EXISTS, 1 = IF EXISTS
    if sql_parser_match_kw(p, KW_IF) {
        sql_parser_match_kw(p, KW_EXISTS)
        node.insert_mode = 1  // IF EXISTS flag
    }

    // Index name → node.name
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected index name")
        return node
    }

    return node
}

// ========================================
// PARSE: CREATE TRIGGER statement (intern)
// ========================================

// Trigger timing constants
let TRIGGER_BEFORE: int64 = 0
let TRIGGER_AFTER: int64 = 1

// Trigger event constants
let TRIGGER_ON_INSERT: int64 = 1
let TRIGGER_ON_UPDATE: int64 = 2
let TRIGGER_ON_DELETE: int64 = 3

fn sql_parse_create_trigger(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_CREATE)
    sql_parser_match_kw(p, KW_TRIGGER)

    let node: *AstNode = sql_ast_alloc(AST_CREATE_TRIGGER)

    // Trigger name → store in node.name
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected trigger name")
        return node
    }

    // BEFORE or AFTER → store in node.int_val (0=BEFORE, 1=AFTER)
    let timing_tok: *SqlToken = sql_parser_peek(p)
    if timing_tok.keyword_id == KW_BEFORE {
        node.int_val = TRIGGER_BEFORE
        sql_parser_advance(p)
    } else {
        if timing_tok.keyword_id == KW_AFTER {
            node.int_val = TRIGGER_AFTER
            sql_parser_advance(p)
        } else {
            sql_parser_set_error(p, "expected BEFORE or AFTER")
            return node
        }
    }

    // INSERT or UPDATE or DELETE → store in node.op
    let evt_tok: *SqlToken = sql_parser_peek(p)
    if evt_tok.keyword_id == KW_INSERT {
        node.op = TRIGGER_ON_INSERT
        sql_parser_advance(p)
    } else {
        if evt_tok.keyword_id == KW_UPDATE {
            node.op = TRIGGER_ON_UPDATE
            sql_parser_advance(p)
        } else {
            if evt_tok.keyword_id == KW_DELETE {
                node.op = TRIGGER_ON_DELETE
                sql_parser_advance(p)
            } else {
                sql_parser_set_error(p, "expected INSERT/UPDATE/DELETE")
                return node
            }
        }
    }

    // ON table_name → store in node.from_table/from_table_len
    if sql_parser_match_kw(p, KW_ON) == 0 {
        sql_parser_set_error(p, "expected ON in CREATE TRIGGER")
        return node
    }
    // intern: [schema.]tabel — kwalificatie strippen
    let trg_tn: *int64 = noodle_alloc(8)
    let trg_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, trg_tn, trg_tl) == 1 {
        node.from_table = trg_tn[0] as *int8
        node.from_table_len = trg_tl[0]
    } else {
        sql_parser_set_error(p, "expected table name in CREATE TRIGGER")
        noodle_free(trg_tn as int64)
        noodle_free(trg_tl as int64)
        return node
    }
    noodle_free(trg_tn as int64)
    noodle_free(trg_tl as int64)

    // Optional: FOR EACH ROW (consumed but ignored — all triggers are row-level)
    sql_parser_match_kw(p, KW_FOR)
    sql_parser_match_kw(p, KW_EACH)
    sql_parser_match_kw(p, KW_ROW)

    // BEGIN ... END block → capture raw SQL text (like CREATE VIEW)
    // Store the trigger body SQL in string_val/string_val_len
    if sql_parser_match_kw(p, KW_BEGIN) == 0 {
        sql_parser_set_error(p, "expected BEGIN in CREATE TRIGGER")
        return node
    }

    // Capture everything from after BEGIN to END as the trigger body.
    // Token text pointers point into the original SQL buffer (contiguous).
    // intern workaround: NC OPT-006 aliases *int8 vars on same stack slot.
    // Use int64 addresses to prevent aliasing of body_start and end_pos.
    // NC codegen bug workaround: sql_parser_peek(p).text in a single let
    // expression loses the value (field_4579=0). Must split into 2 statements.
    let body_tok: *SqlToken = sql_parser_peek(p)
    let body_start_addr: int64 = body_tok.text as int64
    let end_addr: int64 = body_start_addr
    let depth: int64 = 1  // nested BEGIN/END tracking
    let scanning: int64 = 1
    while scanning == 1 {
        let bt: *SqlToken = sql_parser_peek(p)
        if bt.token_type == TK_EOF {
            sql_parser_set_error(p, "unterminated trigger body")
            return node
        }
        if bt.keyword_id == KW_BEGIN {
            depth = depth + 1
        }
        if bt.keyword_id == KW_END {
            depth = depth - 1
            if depth == 0 {
                scanning = 0
                end_addr = bt.text as int64
                sql_parser_advance(p)  // consume END
                break
            }
        }
        sql_parser_advance(p)
    }

    // body_len = bytes between body_start and END in the original buffer
    let body_len: int64 = end_addr - body_start_addr
    // NC pitfall #6: inline if-only without else causes HANG — use if/else
    if body_len < 0 {
        body_len = 0
    } else {
        // body_len already correct
    }
    node.string_val = string_dup_len(body_start_addr as *int8, body_len)
    node.string_val_len = body_len

    return node
}

// ========================================
// PARSE: DROP TRIGGER statement (intern)
// ========================================

fn sql_parse_drop_trigger(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_DROP)
    sql_parser_match_kw(p, KW_TRIGGER)

    let node: *AstNode = sql_ast_alloc(AST_DROP_TRIGGER)
    node.insert_mode = 0  // 0 = no IF EXISTS

    if sql_parser_match_kw(p, KW_IF) {
        sql_parser_match_kw(p, KW_EXISTS)
        node.insert_mode = 1
    }

    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    } else {
        sql_parser_set_error(p, "expected trigger name")
        return node
    }

    return node
}

// ========================================
// PARSE: CREATE INDEX statement
// ========================================

fn sql_parse_create_index(p: *SqlParser, is_unique: int64): *AstNode {
    sql_parser_match_kw(p, KW_CREATE)
    if is_unique != 0 {
        sql_parser_match_kw(p, KW_UNIQUE)
    }
    sql_parser_match_kw(p, KW_INDEX)
    // intern: optionele IF NOT EXISTS ná INDEX (PG-grammatica):
    //   CREATE [UNIQUE] INDEX [CONCURRENTLY] IF NOT EXISTS naam ON ...
    // Voorheen vóór de object-positie geconsumeerd. insert_mode droeg al
    // is_unique — de if-not-exists-vlag krijgt een aparte bit (4) zodat
    // beide samengaan: 0=p plain, 1=unique, 4=plain+IFNE, 5=unique+IFNE.
    let ifne: int64 = 0
    if sql_parser_check_kw(p, KW_IF) == 1 {
        sql_parser_advance(p)
        if sql_parser_match_kw(p, KW_NOT) == 0 {
            let node0: *AstNode = sql_ast_alloc(AST_CREATE_INDEX)
            node0.insert_mode = is_unique
            sql_parser_set_error(p, "expected NOT after IF in CREATE INDEX")
            return node0
        }
        if sql_parser_match_kw(p, KW_EXISTS) == 0 {
            let node0: *AstNode = sql_ast_alloc(AST_CREATE_INDEX)
            node0.insert_mode = is_unique
            sql_parser_set_error(p, "expected EXISTS after IF NOT in CREATE INDEX")
            return node0
        }
        ifne = 4
    }

    let node: *AstNode = sql_ast_alloc(AST_CREATE_INDEX)
    // Reuse insert_mode for is_unique flag, table_name/table_name_len for column name
    node.insert_mode = is_unique + ifne

    // Index name → store in node.name
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    }

    // ON table_name
    if sql_parser_match_kw(p, KW_ON) == 0 {
        sql_parser_set_error(p, "expected ON in CREATE INDEX")
        return node
    }

    // Table name → store in from_table (intern: [schema.]tabel strippen)
    let ci_tn: *int64 = noodle_alloc(8)
    let ci_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, ci_tn, ci_tl) == 1 {
        node.from_table = ci_tn[0] as *int8
        node.from_table_len = ci_tl[0]
    }
    noodle_free(ci_tn as int64)
    noodle_free(ci_tl as int64)

    // intern: USING <method>-clausule (pg_dump vorm: ON t USING btree (...)).
    // btree = de default access method van NDB (en van PG) → gedrag identiek
    // aan de vorm zonder USING. Overige methodes (gin/hash/gist/spgist/brin)
    // worden geaccepteerd en als btree behandeld: parseerbaarheid wint voor
    // schema-import; semantische gin-trgm zoeksupport is expliciet buiten
    // scope (ticket: "acceptatie; implementatie mag NOG noop zijn mits
    // gedocumenteerd" — hier: fallback op default engine).
    if sql_parser_check_kw(p, KW_USING) == 1 {
        sql_parser_advance(p)  // USING
        let m_tok: *SqlToken = sql_parser_peek(p)
        if m_tok.token_type == TK_IDENTIFIER || m_tok.token_type == TK_KEYWORD {
            // intern: USING hnsw op een VECTOR-kolom -> HNSW-vectorindex
            // i.p.v. btree (bit 8 in insert_mode; 0/1/4/5-bits blijven
            // onaangetast — geen stride-bump nodig, intern/832-les).
            if sql_iequals_str(m_tok.text, "hnsw", 4) == 1 {
                node.insert_mode = node.insert_mode + 8
            }
            sql_parser_advance(p)  // method-naam (btree/gin/hash/...)
        } else {
            sql_parser_set_error(p, "expected index method after USING")
            return node
        }
    }

    // intern: (col_a, col_b DESC, ...) — multi-kolom indexen. Eerste
    // kolom → node.table_name (backwards-compat met single-colom pad);
    // volledige lijst → join_using_cols arena-array (stride 2: ptr/len;
    // zelfde shape als intern). ASC/DESC-richting en opclasses worden
    // geconsumeerd (btree-sorteervolgorde per kolom is voor NDB's
    // huidige kolom-indexen geen aparte semantiek). Expressie-items
    // (((metadata ->> 'key'))) en functie-vormen zijn GEEN kolommen —
    // die worden als item overgeslagen (balanced-paren consume).
    if sql_parser_match_tt(p, TK_LPAREN) {
        let icols: *int64 = ndb_arena_alloc(16 * 16) as *int64
        let icn: int64 = 0
        let ik: int64 = 0
        while ik < 16 {
            ndb_arr_set(icols, ik, 0)
            ik = ik + 1
        }
        let first_name: *int8 = null_ptr()
        let first_len: int64 = 0
        while icn < 16 {
            let ct: *SqlToken = sql_parser_peek(p)
            if ct.token_type == TK_RPAREN { break }
            if ct.token_type == TK_EOF { break }
            // intern r3: identifier+LPAREN = functie-expressie-item
            // (lower(x), coalesce(..)) — vóór colname-tak checken.
            // intern: binnen de functie-args een BARE identifier als
            // index-kolom registreren (lower(name) -> index op name):
            // PG maakt een echte expressie-index; NDB's kolom-indexpad
            // heeft de operand-kolom nodig. Vormen: fn(IDENT),
            // fn('lit', IDENT) en fn(IDENT, ...).
            let fn_next: *SqlToken = sql_parser_peek_n(p, 1)
            if ct.token_type == TK_IDENTIFIER && fn_next.token_type == TK_LPAREN {
                let fa1: *SqlToken = sql_parser_peek_n(p, 2)
                let fa2: *SqlToken = sql_parser_peek_n(p, 3)
                let fa3: *SqlToken = sql_parser_peek_n(p, 4)
                let picked894: *SqlToken = null_ptr()
                if fa1.token_type == TK_IDENTIFIER && fa2.token_type == TK_RPAREN {
                    picked894 = fa1
                } else {
                    if fa1.token_type == TK_IDENTIFIER && fa2.token_type == TK_COMMA {
                        picked894 = fa1
                    } else {
                        if fa1.token_type == TK_STRING && fa2.token_type == TK_COMMA
                           && fa3.token_type == TK_IDENTIFIER {
                            picked894 = fa3
                        }
                    }
                }
                if picked894 != null_ptr() {
                    if icn == 0 { first_name = picked894.text; first_len = picked894.text_len }
                    ndb_arr_set(icols, icn * 2, picked894.text as int64)
                    ndb_arr_set(icols, icn * 2 + 1, picked894.text_len)
                    icn = icn + 1
                }
                sql_parser_advance(p)  // functie-naam
                sql_parse_balanced_paren_skip(p)
                if sql_parser_check_tt(p, TK_LPAREN) == 1 {
                    sql_parse_balanced_paren_skip(p)
                }
                // intern: NULLS FIRST/LAST mag óók op een expressie-item
                // staan (PG: a_expr met opt_nulls_order) — zelfde helper.
                let fnull894: int64 = sql_parse_ob_nulls(p)
                if fnull894 == 0 - 1 {
                    sql_parser_set_error(p, "expected FIRST or LAST after NULLS in CREATE INDEX")
                    return node
                }
            } else {
                if sql_tok_is_colname(ct) == 1 || (ct.token_type == TK_KEYWORD && (ct.keyword_id == KW_KEY || ct.keyword_id == KW_TYPE || ct.keyword_id == KW_MODE)) {
                if icn == 0 {
                    first_name = ct.text
                    first_len = ct.text_len
                }
                ndb_arr_set(icols, icn * 2, ct.text as int64)
                ndb_arr_set(icols, icn * 2 + 1, ct.text_len)
                icn = icn + 1
                sql_parser_advance(p)
                // ASC/DESC-richting consumeren (intern: sort-dimensie
                // per kolom bestaat niet als aparte index-semantiek).
                if sql_parser_check_kw(p, KW_ASC) == 1 {
                    sql_parser_advance(p)
                } else {
                    if sql_parser_check_kw(p, KW_DESC) == 1 {
                        sql_parser_advance(p)
                    }
                }
                // intern: NULLS FIRST/LAST per kolom — PG-grammar-vorm;
                // sorteervolgorde-semantiek mag default blijven (ticket-
                // acceptatie: parse + persist OK). sql_parse_ob_nulls
                // (intern): 1=FIRST, 2=LAST, -1=foutvorm, 0=geen.
                let nres894: int64 = sql_parse_ob_nulls(p)
                if nres894 == 0 - 1 {
                    sql_parser_set_error(p, "expected FIRST or LAST after NULLS in CREATE INDEX")
                    return node
                }
                // opclass-suffix (gin: col gin_trgm_ops; btree: zelden).
                // intern r2: ook schema-qualified vorm public.gin_trgm_ops
                // (25x in pc_schema) — DOT-groepen meconsumeren.
                let oc1: *SqlToken = sql_parser_peek(p)
                if oc1.token_type == TK_IDENTIFIER {
                    let onx: *SqlToken = sql_parser_peek_n(p, 1)
                    if onx.token_type == TK_RPAREN || onx.token_type == TK_COMMA {
                        sql_parser_advance(p)
                    } else {
                        if onx.token_type == TK_DOT {
                            let odx: *SqlToken = sql_parser_peek_n(p, 2)
                            if odx.token_type == TK_IDENTIFIER {
                                sql_parser_advance(p)  // opclass-prefix
                                sql_parser_advance(p)  // DOT
                                sql_parser_advance(p)  // opclass-naam
                            }
                        }
                    }
                }
            } else {
                if ct.token_type == TK_LPAREN {
                    // expressie-item: gebalanceerd consumeren, telt niet
                    // als kolom (kan niet als kolom-index dienen).
                    sql_parse_balanced_paren_skip(p)
                } else {
                    // onbekend item-token: stop de lijst
                    break
                }
            }
            }
            if sql_parser_check_tt(p, TK_COMMA) == 1 {
                sql_parser_advance(p)
            } else {
                break
            }
        }
        sql_parser_match_tt(p, TK_RPAREN)
        if first_name != null_ptr() {
            node.table_name = first_name
            node.table_name_len = first_len
        }
        node.join_using_cols = icols
        node.num_join_using = icn
    }

    // intern: partial-index WHERE (...) — gebalanceerd consumeren.
    // Partial-uniciteit (WHERE-gelimiteerde unique) is buiten scope; het
    // gaat er om dat het statement parst én een index krijgt op de
    // leading kolom(men) (import-blokkers zijn USING/multi-kolom).
    if sql_parser_check_kw(p, KW_WHERE) == 1 {
        sql_parser_advance(p)  // WHERE
        if sql_parser_check_tt(p, TK_LPAREN) == 1 {
            sql_parse_balanced_paren_skip(p)
        } else {
            // blote-expressie vorm: tokens tot EOF/; consumeren
            let wguard: int64 = 0
            while wguard < 512 {
                wguard = wguard + 1
                let wt: *SqlToken = sql_parser_peek(p)
                if wt.token_type == TK_EOF { break }
                if wt.token_type == TK_SEMICOLON { break }
                sql_parser_advance(p)
            }
        }
    }

    // intern: WITH (storage params) — gebalanceerd consumeren.
    if sql_parser_check_kw(p, KW_WITH) == 1 {
        let wp: *SqlToken = sql_parser_peek_n(p, 1)
        if wp.token_type == TK_LPAREN {
            sql_parser_advance(p)  // WITH
            sql_parse_balanced_paren_skip(p)
        }
    }

    return node
}

// ========================================
// PARSE: CREATE TABLE statement
// ========================================

fn sql_parse_create_table(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_CREATE)
    if sql_parser_match_kw(p, KW_TABLE) == 0 {
        sql_parser_set_error(p, "expected TABLE after CREATE")
        return sql_ast_alloc(AST_CREATE_TABLE)
    }
    let node: *AstNode = sql_ast_alloc(AST_CREATE_TABLE)
    // intern: IF NOT EXISTS hoort ná TABLE (PG-grammatica):
    //   CREATE TABLE IF NOT EXISTS naam (...)
    // Voorheen werd de clause vóór TABLE geconsumeerd -> "expected table
    // name" 42601 op de geldige PG-vorm. insert_mode hergebruikt als
    // if-not-exists-vlag (zelfde patroon als drop_view; CREATE TABLE
    // heeft geen INSERT OR REPLACE-vorm).
    node.insert_mode = 0
    if sql_parser_check_kw(p, KW_IF) == 1 {
        // Strikte vorm: IF gevolgd door NOT EXISTS — anders blijft IF
        // liggen als trailing token (PG: 42601 syntax error at "IF").
        sql_parser_advance(p)
        if sql_parser_match_kw(p, KW_NOT) == 0 {
            sql_parser_set_error(p, "expected NOT after IF in CREATE TABLE")
            return node
        }
        if sql_parser_match_kw(p, KW_EXISTS) == 0 {
            sql_parser_set_error(p, "expected EXISTS after IF NOT in CREATE TABLE")
            return node
        }
        node.insert_mode = 1  // IF NOT EXISTS
    }

    // Table name (intern: [schema.]tabel — kwalificatie strippen)
    let ct_tn: *int64 = noodle_alloc(8)
    let ct_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, ct_tn, ct_tl) == 1 {
        node.from_table = ct_tn[0] as *int8
        node.from_table_len = ct_tl[0]
    } else {
        sql_parser_set_error(p, "expected table name in CREATE TABLE")
        noodle_free(ct_tn as int64)
        noodle_free(ct_tl as int64)
        return node
    }
    noodle_free(ct_tn as int64)
    noodle_free(ct_tl as int64)

    // Column definitions
    if sql_parser_match_tt(p, TK_LPAREN) == 0 {
        sql_parser_set_error(p, "expected ( in CREATE TABLE")
        return node
    }

    let defs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
    let def_count: int64 = 0

    // intern: statement-scoped carriage voor table-level constraint-
    // kolommen (executor leest na de parse; zie g_no612_cols).
    ndb612_cols_reset()
    // intern: naam-carriage resetten per statement.
    ndb844_cname_reset()

    while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
        if def_count >= MAX_COL_DEFS { break }

        let dtok: *SqlToken = sql_parser_peek(p)

        // intern: optionele "CONSTRAINT <naam>" prefix (pg_dump emit
        // table-level constraints altijd genaamd). Naam consumeren; de
        // soort hieronder/volgende takken pakt de rest.
        // intern: de helper zet zelf het naam-carriage (g_no844_cname).
        let had_cname: int64 = sql_parse_inline_constraint_name(p)

        // intern: table-level CHECK ((expr)) — gebalanceerd consumeren.
        // CHECK-expressie-semantiek (ANY/ARRAY) buiten scope (beperking);
        // doel = schema-import parseert (pg_dump laadt).
        // 2f558163 (Coder, 2sep): de eenvoudige vorm CHECK (col OP lit)
        // wordt nu GEBONDEN op de kolom (zelfde metadata als inline
        // CHECK) zodat ndb_insert_validate_c hem afdwingt (PG 23514).
        // Vorm-check via peek vóór consumptie; complexe expressies
        // (ANY/ARRAY/geneste parens) vallen terug op de skip (oud
        // gedrag, parseerbaarheid wint).
        let tl_check: int64 = sql_parser_check_kw(p, KW_CHECK)
        if tl_check == 1 {
            // vorm-check: ( col OP lit ) — CHECK zelf staat op p.pos,
            // dus ( op +1, col +2, OP +3, lit +4, ) +5 (sql_parser_
            // check_kw peekt alléén).
            // NC-codegen-les (2f558163): peek_n(...).token_type INLIne in
            // een if-voorwaarde dropt de aanroep (field_-read zonder call)
            // — peek altijd eerst in een let stoppen.
            let tlc1: *SqlToken = sql_parser_peek_n(p, 1)  // (
            let tlc2: *SqlToken = sql_parser_peek_n(p, 2)  // col
            let tlc3: *SqlToken = sql_parser_peek_n(p, 3)  // OP
            let tlc4: *SqlToken = sql_parser_peek_n(p, 4)  // lit of -
            let tlc5: *SqlToken = sql_parser_peek_n(p, 5)  // ) of lit
            let tlc6: *SqlToken = sql_parser_peek_n(p, 6)  // ) (neg-pad)
            let tlc_simple: int64 = 0
            if tlc1.token_type == TK_LPAREN {
                if tlc2.token_type == TK_IDENTIFIER || tlc2.token_type == TK_KEYWORD {
                    if tlc3.token_type == TK_OP_GT || tlc3.token_type == TK_OP_LT
                       || tlc3.token_type == TK_OP_GE || tlc3.token_type == TK_OP_LE
                       || tlc3.token_type == TK_OP_EQ || tlc3.token_type == TK_OP_NE {
                        if tlc4.token_type == TK_INTEGER {
                            if tlc5.token_type == TK_RPAREN {
                                tlc_simple = 1
                            }
                        } else {
                            // negatieve literal: ( col OP - 9 )
                            if tlc4.token_type == TK_OP_MINUS {
                                if tlc5.token_type == TK_INTEGER {
                                    if tlc6.token_type == TK_RPAREN {
                                        tlc_simple = 2
                                    }
                                }
                            }
                        }
                    }
                }
            }
            sql_parser_advance(p)  // CHECK
            if tlc_simple == 1 || tlc_simple == 2 {
                sql_parser_advance(p)  // (
                let ck_col: *SqlToken = sql_parser_advance(p)  // kolomnaam
                sql_parser_advance(p)  // OP
                let ck_lit: int64 = 0
                if tlc_simple == 2 {
                    sql_parser_advance(p)  // -
                    let neg_tok: *SqlToken = sql_parser_advance(p)
                    ck_lit = 0 - neg_tok.int_val
                } else {
                    let lit_tok: *SqlToken = sql_parser_advance(p)
                    ck_lit = lit_tok.int_val
                }
                sql_parser_advance(p)  // )
                // Bind op de kolom: CONSTR_CHECK + op + waarde (zelfde
                // velden als het inline-pad hieronder, byte-offsets 24/40/48).
                let bidx: int64 = 0
                while bidx < def_count {
                    let bcd: *ColumnDef = ndb_coldef_at(defs, bidx)
                    if string_n_equals(bcd.name, ck_col.text, ck_col.text_len) == 1 {
                        if bcd.name_len == ck_col.text_len {
                            let bptr: int64 = bcd as int64
                            let bc_constr: *int64 = ndb_ptr_add_bytes(bptr, 24) as *int64
                            bc_constr[0] = bc_constr[0] | CONSTR_CHECK
                            let bc_op: *int64 = ndb_ptr_add_bytes(bptr,  40) as *int64
                            bc_op[0] = tlc3.token_type
                            let bc_val: *int64 = ndb_ptr_add_bytes(bptr, 48) as *int64
                            bc_val[0] = ck_lit
                            bidx = def_count
                        }
                    }
                    bidx = bidx + 1
                }
            } else {
                sql_parse_balanced_paren_skip(p)
            }
            if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            continue
        }
        // intern: table-level FOREIGN KEY (cols) REFERENCES tbl (cols)
        // [ON DELETE/UPDATE ...] — gehele vorm consumeren (FK-semantiek
        // buiten scope voor table-level vorm; inline REFERENCES bestaat al).
        let tl_fk: int64 = sql_parser_check_kw(p, KW_FOREIGN)
        if tl_fk == 1 {
            sql_parse_table_fk_skip(p)
            if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            continue
        }
        // had_cname zonder CHECK/FOREIGN: PRIMARY KEY/UNIQUE vallen door
        // naar de bestaande takken hieronder (naam is al geconsumeerd).

        // Table-level constraint: PRIMARY KEY (col), UNIQUE (col)
        if sql_parser_check_kw(p, KW_PRIMARY) {
            sql_parser_advance(p)
            if sql_parser_match_kw(p, KW_KEY) {
                if sql_parser_match_tt(p, TK_LPAREN) {
                    // intern r2: aantal gedragen PK-groepkolommen +
                    // defer-marks (arena-array; bits pas na de tel)
                    let p612_n: int64 = 0
                    let p612_defs: *int64 = ndb_arena_alloc(16 * sizeof(int64)) as *int64
                    let p612_nmark: int64 = 0
                    // intern: alle kolommen uit de lijst markeren (de
                    // multi-kolom-PK-vorm blijft een beperking: alleen de
                    // éérste kolom krijgt het PK-bit; executor zet
                    // table.pk_column op de laatste match). Parser-fout
                    // 42601 op de komma is daarmee weg — zelfde herstel
                    // als de UNIQUE-tak hieronder.
                    while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
                        let pcol: *SqlToken = sql_parser_peek(p)
                        if sql_tok_is_colname(pcol) == 1 {
                            // Mark column as PK -- find it in defs
                            // intern: ndb_coldef_at-accessor i.p.v. defs[pi].name
                            // (raw array-index FieldAccess leest bij pi>0 de
                            // verkeerde ColumnDef — GEP-valkuil; PK/NOT_NULL-bit
                            // landde daardoor nooit op kolommen met index >= 1).
                            let pi: int64 = 0
                            while pi < def_count {
                                let cdpi: *ColumnDef = ndb_coldef_at(defs, pi)
                                if string_n_equals(cdpi.name, pcol.text, pcol.text_len) == 1 {
                                    if cdpi.name_len == pcol.text_len {
                                        // intern r2: NOT NULL direct (composite
                                        // PK: elke kolom NOT NULL — PG-semantiek).
                                        // PK-bit pas ná de tel (multi-col groep
                                        // mag GEEN per-kolom PK-uniekheid krijgen;
                                        // de groepslot checkt de combinatie).
                                        ndb_add_coldef_constraint(cdpi, CONSTR_NOT_NULL)
                                        p612_defs[p612_nmark] = cdpi as int64
                                        p612_nmark = p612_nmark + 1
                                        break
                                    }
                                }
                                pi = pi + 1
                            }
                            // intern r2: PK-groepkolommen ook in de
                            // carriage (groepslot bit4) zodat de executor
                            // een gecombineerde PK-uniekheid afdwingt.
                            ndb612_cols_append(pcol.text, pcol.text_len)
                            p612_n = p612_n + 1
                            sql_parser_advance(p)
                        } else {
                            sql_parser_advance(p)
                        }
                        // intern: komma = volgende kolom; zonder komma klaar
                        if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
                    }
                    sql_parser_match_tt(p, TK_RPAREN)
                    // intern r2: multi-kolom PK -> groepslot (bit4) met de
                    // gedragen kolomlijst; enkele kolom -> niets (bestaand
                    // PK-pad blijft lopen).
                    if p612_n > 1 {
                        // composite PK: gecombineerde uniekheid via groepslot;
                        // GEEN per-kolom PK-bit (vals-positieve dups anders)
                        node.limit_with_ties = 16
                        node.num_case_pairs = p612_n
                        if g_no612_ncols > 0 && g_no612_cols != null_ptr() as *int64 {
                            node.string_val = ndb_arr_get(g_no612_cols, 0) as *int8
                            node.string_val_len = ndb_arr_get(g_no612_cols, 1)
                        }
                    } else {
                        if p612_nmark == 1 {
                            // single-col PRIMARY KEY (a): exact oude gedrag
                            let p612_cd: *ColumnDef = p612_defs[0] as *ColumnDef
                            ndb_add_coldef_constraint(p612_cd, CONSTR_PRIMARY_KEY)
                        }
                    }
                }
            }
            if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            continue
        }
        if sql_parser_check_kw(p, KW_UNIQUE) {
            sql_parser_advance(p)
            // intern: optionele NULLS (NOT) DISTINCT — pg_dump emit
            // "UNIQUE NULLS NOT DISTINCT (a, b)". Text-match i.p.v.
            // lexer-keyword (intern-les: NULLS blijft unreserved zodat
            // kolommen/aliassen "nulls" blijven werken).
            let u612_nulls: int64 = sql_parse_unique_nulls_mode(p)
            if sql_parser_match_tt(p, TK_LPAREN) {
                // intern: alle kolommen uit de lijst markeren — voorheen
                // alléén de eerste; komma + rest strandden als kolom-def
                // zonder type in de loop hieronder -> 42601 trailing token.
                let u612_n: int64 = 0
                let u612_defs: *int64 = ndb_arena_alloc(16 * sizeof(int64)) as *int64
                let u612_nmark: int64 = 0
                while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
                    let ucol: *SqlToken = sql_parser_peek(p)
                    if sql_tok_is_colname(ucol) == 1 {
                        // intern: ndb_coldef_at-accessor i.p.v. raw
                        // defs[ui].name (GEP-valkuil bij ui>0).
                        // intern r2: mark deferen — bit pas na de tel
                        // (multi-col groep => alléén groepslot, geen
                        // per-kolom UNIQUE-bit: vals-positieve dups).
                        let ui: int64 = 0
                        while ui < def_count {
                            let cdui: *ColumnDef = ndb_coldef_at(defs, ui)
                            if string_n_equals(cdui.name, ucol.text, ucol.text_len) == 1 {
                                if cdui.name_len == ucol.text_len {
                                    u612_defs[u612_nmark] = cdui as int64
                                    u612_nmark = u612_nmark + 1
                                    break
                                }
                            }
                            ui = ui + 1
                        }
                        // intern: carriage voor de executor (group-registratie)
                        ndb612_cols_append(ucol.text, ucol.text_len)
                        u612_n = u612_n + 1
                        sql_parser_advance(p)
                    } else {
                        // onbekend token in de lijst: consumeren (parsebaar
                        // houden, zelfde filosofie als FK/CHECK-skip)
                        sql_parser_advance(p)
                    }
                    // intern: komma = volgende kolom; zonder komma klaar
                    if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
                }
                sql_parser_match_tt(p, TK_RPAREN)
                // intern: carriage-vlaggen op de AST (executor leest deze
                // in ndb_exec_create_table). bit0=UNIQUE, bit1=NULLS NOT
                // DISTINCT; num_case_pairs = aantal kolommen; string_val =
                // eerste kolomnaam (non-null bewijs voor de executor).
                if u612_n == 1 && u612_nmark == 1 {
                    // single-col table-UNIQUE: per-kolom bit (oude gedrag,
                    // ndb_check_unique_nc-pad blijft bestaan)
                    let u612_cd: *ColumnDef = u612_defs[0] as *ColumnDef
                    ndb_add_coldef_constraint(u612_cd, CONSTR_UNIQUE)
                }
                if u612_n > 0 {
                    node.limit_with_ties = 1
                    if u612_nulls == 2 { node.limit_with_ties = 3 }
                    node.num_case_pairs = u612_n
                    if g_no612_ncols > 0 && g_no612_cols != null_ptr() as *int64 {
                        node.string_val = ndb_arr_get(g_no612_cols, 0) as *int8
                        node.string_val_len = ndb_arr_get(g_no612_cols, 1)
                    }
                }
            }
            if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            continue
        }

        // Column definition: name TYPE [constraints...]
        if dtok.token_type == TK_IDENTIFIER || dtok.token_type == TK_KEYWORD {
            let cd: *ColumnDef = ndb_coldef_at(defs, def_count)
            ndb_set_coldef(cd, dtok.text, dtok.text_len, SQL_TYPE_INTEGER, CONSTR_NONE)
            sql_parser_advance(p)

            // Type
            let ttok: *SqlToken = sql_parser_peek(p)
            if sql_parser_match_kw(p, KW_INTEGER) {
                ndb_set_coldef_type(cd, SQL_TYPE_INTEGER)
            } else {
                if sql_parser_match_kw(p, KW_TEXT) {
                    ndb_set_coldef_type(cd, SQL_TYPE_TEXT)
                } else {
                    if sql_parser_match_kw(p, KW_REAL) {
                        ndb_set_coldef_type(cd, SQL_TYPE_FLOAT4)  // intern: real = float4 (OID 700)
                    } else {
                        if sql_parser_match_kw(p, KW_BLOB) {
                            ndb_set_coldef_type(cd, SQL_TYPE_BLOB)
                        } else {
                            if sql_parser_match_kw(p, KW_BOOLEAN) {
                                ndb_set_coldef_type(cd, SQL_TYPE_BOOLEAN)
                            } else {
                                if sql_parser_match_kw(p, KW_VECTOR) {
                                    ndb_set_coldef_type(cd, SQL_TYPE_VECTOR)
                                } else {
                                    // intern: TENSOR(d1,...,dN) — multi-dim tensor type
                                    if sql_parser_match_kw(p, KW_TENSOR) {
                                        ndb_set_coldef_type(cd, SQL_TYPE_TENSOR)
                                    } else {
                                if ttok.token_type == TK_IDENTIFIER {
                                    // intern/intern: identifier-based type names
                                    // (INT, INT4, VARCHAR, FLOAT8, ...) via gedeelde
                                    // alias-lookup — eerst intern dekte alleen
                                    // int/integer, waardoor PG's int4 als TEXT
                                    // werd gecreëerd (int4-literal pad kapot).
                                    let matched: int64 = 0
                                    // intern: enum-type? (user-defined via
                                    // CREATE TYPE .. AS ENUM). Registry-
                                    // lookup in C; kolom krijgt het enum-
                                    // type-code 200+enum_id. Executor mapt
                                    // na creatie naar de colmap en normali-
                                    // seert opslag naar TEXT.
                                    extern fn ndb842_find(name: *int8, name_len: int64) -> int64
                                    let e842: int64 = ndb842_find(ttok.text, ttok.text_len)
                                    if e842 >= 0 {
                                        ndb_set_coldef_type(cd, 200 + e842)
                                        matched = 1
                                    }
                                    // intern: SERIAL-familie EERST — zet
                                    // autoinc+notnull-bits (stil-TEXT-fix).
                                    let serial_t: int64 = sql_serial_type_lookup(ttok.text, ttok.text_len)
                                    if serial_t != 0 {
                                        ndb_set_coldef_type(cd, serial_t)
                                        ndb_add_coldef_constraint(cd, CONSTR_AUTOINCREMENT)
                                        ndb_add_coldef_constraint(cd, CONSTR_NOT_NULL)
                                        matched = 1
                                    }
                                    let alias_t: int64 = sql_type_alias_lookup(ttok.text, ttok.text_len)
                                    if alias_t != 0 {
                                        // intern: NUMERIC als kolomtype normaliseren
                                        // naar REAL (f64-slot, intern-invariant:
                                        // agg/insert-paden verwachten coltype 3).
                                        // NUMERIC (12) blijft voorbehouden aan
                                        // CAST-doelen (wire-OID 1700).
                                        // intern: NUMERIC-kolom behoudt
                                        // coltype 12 (geen REAL-damping meer).
                                        // Executor-paden zijn intern/intern-
                                        // aware (static-type 14641, real-familie
                                        // 7200, persist/agg 7860+10132).
                                        if alias_t == SQL_TYPE_NUMERIC {
                                            ndb_set_coldef_type(cd, SQL_TYPE_NUMERIC)
                                        } else {
                                            // intern: datum-kolommen (date/
                                            // timestamp/timestamptz/time) slaan we
                                            // als TEXT-stamps op (intern-conventie);
                                            // presentatie-codes 14/15/16 zijn alleen
                                            // voor expressie-resultaten. Persist + row-
                                            // storage verwachten type 2 voor pointers.
                                            // intern: uuid-kolom idem — TEXT-opslag
                                            // (presentatie-type 41 alleen voor casts).
                                            if alias_t == SQL_TYPE_DATE
                                                || alias_t == SQL_TYPE_TIMESTAMP
                                                || alias_t == SQL_TYPE_TIME
                                                || alias_t == SQL_TYPE_UUID871 {
                                                ndb_set_coldef_type(cd, SQL_TYPE_TEXT)
                                                // intern: presentatie-type bewaren
                                                // in de hoogste constraints-bits
                                                // (14/15/16 << 32; uuid draagt niets
                                                // bij). Opslag blijft TEXT(2) — alle
                                                // bestaande tekst-paden (agg/index/
                                                // FK/persist) blijven werken; de
                                                // executor decodeert via
                                                // ndb1086_col_pres. Parser-side zetten
                                                // vóór ndb_add_coldef zodat de
                                                // constraints-copy in de executor hem
                                                // meeneemt naar de SqlColumn.
                                                if alias_t == SQL_TYPE_DATE {
                                                    ndb_add_coldef_constraint(cd, 60129542144)
                                                }
                                                if alias_t == SQL_TYPE_TIMESTAMP {
                                                    ndb_add_coldef_constraint(cd, 64424509440)
                                                }
                                                if alias_t == SQL_TYPE_TIME {
                                                    ndb_add_coldef_constraint(cd, 68719476736)
                                                }
                                            } else {
                                                ndb_set_coldef_type(cd, alias_t)
                                            }
                                        }
                                        matched = 1
                                    }
                                    if matched == 0 {
                                        ndb_set_coldef_type(cd, SQL_TYPE_TEXT)
                                    }
                                    sql_parser_advance(p)
                                    // intern: PG's twee-woord type
                                    // "DOUBLE PRECISION" — na het matchen van
                                    // "double" een volgend "precision"
                                    // consumeren, anders wordt PRECISION als
                                    // VOLGENDE kolomnaam geparseerd (c2
                                    // verschoof naar verkeerde kolom; stille
                                    // schema-correctheidsbug).
                                    // intern: float4-aliases (real/float4 -> 13)
                                    // behandelen we als float-familie voor de
                                    // PRECISION-consumptie (alias 'float4 precision'
                                    // bestaat niet, maar symmetrie met REAL).
                                    if alias_t == SQL_TYPE_REAL || alias_t == SQL_TYPE_FLOAT4 {
                                        let nx: *SqlToken = sql_parser_peek(p)
                                        if nx.token_type == TK_IDENTIFIER || nx.token_type == TK_KEYWORD {
                                            if nx.text_len == 9 {
                                                if sql_iequals_str(nx.text, "precision", 9) {
                                                    sql_parser_advance(p)
                                                }
                                            }
                                        }
                                    }
                                    // intern: PG multi-word timestamp-vormen
                                    // "TIMESTAMP WITH(OUT) TIME ZONE" en
                                    // "TIME WITH TIME ZONE" (pg_dump emits de
                                    // lange vorm). Na het matchen van
                                    // timestamp/time de woorden WITH/WITHOUT
                                    // TIME ZONE consumeren — anders strandt
                                    // de kolom-loop op WITH als trailing
                                    // token (172/175 schema-import-blokker).
                                    if alias_t == SQL_TYPE_TIMESTAMP || alias_t == SQL_TYPE_TIME {
                                        let nx2: *SqlToken = sql_parser_peek(p)
                                        if nx2.token_type == TK_IDENTIFIER || nx2.token_type == TK_KEYWORD {
                                            if nx2.text_len == 4 {
                                                if sql_iequals_str(nx2.text, "with", 4) {
                                                    sql_parser_advance(p)  // WITH
                                                    let nz1: *SqlToken = sql_parser_peek(p)
                                                    if nz1.token_type == TK_IDENTIFIER || nz1.token_type == TK_KEYWORD {
                                                        if nz1.text_len == 4 {
                                                            if sql_iequals_str(nz1.text, "time", 4) {
                                                                sql_parser_advance(p)  // TIME
                                                                let nz2: *SqlToken = sql_parser_peek(p)
                                                                if nz2.token_type == TK_IDENTIFIER || nz2.token_type == TK_KEYWORD {
                                                                    if nz2.text_len == 4 {
                                                                        if sql_iequals_str(nz2.text, "zone", 4) {
                                                                            sql_parser_advance(p)  // ZONE
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            if nx2.text_len == 7 {
                                                if sql_iequals_str(nx2.text, "without", 7) {
                                                    sql_parser_advance(p)  // WITHOUT
                                                    let nz3: *SqlToken = sql_parser_peek(p)
                                                    if nz3.token_type == TK_IDENTIFIER || nz3.token_type == TK_KEYWORD {
                                                        if nz3.text_len == 4 {
                                                            if sql_iequals_str(nz3.text, "time", 4) {
                                                                sql_parser_advance(p)  // TIME
                                                                let nz4: *SqlToken = sql_parser_peek(p)
                                                                if nz4.token_type == TK_IDENTIFIER || nz4.token_type == TK_KEYWORD {
                                                                    if nz4.text_len == 4 {
                                                                        if sql_iequals_str(nz4.text, "zone", 4) {
                                                                            sql_parser_advance(p)  // ZONE
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                }  // intern: close KW_VECTOR else
                                    }  // intern: close KW_TENSOR else
                            }
                        }
                    }
                }
            }

            // Optional (n) for type like VARCHAR(255)
            if sql_parser_match_tt(p, TK_LPAREN) {
                sql_parser_match_tt(p, TK_INTEGER)
                // intern: TENSOR(d1,d2,...) — consume comma-separated dims
                while sql_parser_match_tt(p, TK_COMMA) {
                    sql_parser_match_tt(p, TK_INTEGER)
                }
                sql_parser_match_tt(p, TK_RPAREN)
            }

            let saw_arr1107: int64 = 0
            if sql_parser_check_tt(p, TK_LBRACKET) == 1 { saw_arr1107 = 1 }
            while sql_parser_check_tt(p, TK_LBRACKET) == 1 {
                sql_parser_advance(p)  // [
                sql_parser_match_tt(p, TK_INTEGER)  // optionele grootte
                sql_parser_match_tt(p, TK_RBRACKET)  // ]
            }
            // intern: []-suffix REMAPT het kolomtype naar het array-type
            // (spiegel van de ::type[]-cast-remap, intern-merge-fusie).
            // intern consumeerde de tokens maar liet de kolom op het
            // basistype — exec_lookup_col_type zei INTEGER, vals 42804
            // "cannot subscript type integer" bij col[1], en WHERE
            // col[1]=x gaf "operator does not exist: text vs numeric".
            // De executor-kolomladder heeft sinds intern-r3 array-
            // branches; wire-coltype (t=20) is al correct.
            if saw_arr1107 == 1 {
                let ct1107: int64 = cd.type_id
                if ct1107 == SQL_TYPE_TEXT { ndb_set_coldef_type(cd, SQL_TYPE_ARRAY_TEXT593) }
                if ct1107 == SQL_TYPE_INTEGER || ct1107 == SQL_TYPE_INT2
                    || ct1107 == SQL_TYPE_INT8 { ndb_set_coldef_type(cd, SQL_TYPE_ARRAY_INT593) }
                if ct1107 == SQL_TYPE_REAL { ndb_set_coldef_type(cd, SQL_TYPE_ARRAY_FLOAT8593) }
                if ct1107 == SQL_TYPE_FLOAT4 { ndb_set_coldef_type(cd, SQL_TYPE_ARRAY_REAL593) }
                if ct1107 == SQL_TYPE_NUMERIC { ndb_set_coldef_type(cd, SQL_TYPE_ARRAY_NUMERIC608) }
            }


            // Column constraints
            while true {
                // intern: inline "CONSTRAINT <naam>" vóór de soort
                // (pg_dump: "n integer CONSTRAINT x_not_null NOT NULL").
                // Naam consumeren; de soort pakt de bestaande takken.
                if sql_parse_inline_constraint_name(p) == 1 { continue }
                if sql_parser_match_kw(p, KW_PRIMARY) {
                    sql_parser_match_kw(p, KW_KEY)
                    ndb_add_coldef_constraint(cd, CONSTR_PRIMARY_KEY)
                    // intern: PK implies NOT NULL (PG-semantiek). Zonder
                    // bit 4 accepteerde de insert-validator (constr & 4)
                    // NULL-sleutels stilletjes (PG: 23502).
                    ndb_add_coldef_constraint(cd, CONSTR_NOT_NULL)
                    continue
                }
                if sql_parser_match_kw(p, KW_UNIQUE) {
                    ndb_add_coldef_constraint(cd, CONSTR_UNIQUE)
                    continue
                }
                if sql_parser_match_kw(p, KW_NOT) {
                    sql_parser_match_kw(p, KW_NULL)
                    ndb_add_coldef_constraint(cd, CONSTR_NOT_NULL)
                    continue
                }
                if sql_parser_match_kw(p, KW_AUTOINCREMENT) {
                    ndb_add_coldef_constraint(cd, CONSTR_AUTOINCREMENT)
                    continue
                }
                // intern: GENERATED ... AS IDENTITY (PG 10+). Twee vormen:
                //   id INT GENERATED BY DEFAULT AS IDENTITY
                //   id INT GENERATED ALWAYS AS IDENTITY
                // Eerst was dit stilletjes onbekend: de constraint-loop
                // brak, en de INSERT-zonder-id gaf NULL terug. De
                // identity-vorm semantisch = BY DEFAULT (expliciete waarde
                // wint, sequence gaat door) — ALWAYS wordt geaccepteerd
                // maar niet strenger afgedwongen (beperking, wel PG-ddl-
                // compatibel gedrag voor het ORM-pad).
                if dtok_check_generated(p) == 1 {
                    ndb_add_coldef_constraint(cd, CONSTR_AUTOINCREMENT)
                    ndb_add_coldef_constraint(cd, CONSTR_NOT_NULL)
                    continue
                }
                if sql_parser_match_kw(p, KW_DEFAULT) {
                    cd.constraints = cd.constraints | CONSTR_HAS_DEFAULT
                    // intern: Handle optional minus sign for negative defaults
                    let neg: int64 = 1
                    if sql_parser_match_tt(p, TK_OP_MINUS) {
                        neg = -1
                    }
                    let def_tok: *SqlToken = sql_parser_peek(p)
                    if def_tok.token_type == TK_INTEGER {
                        cd.default_val = def_tok.int_val * neg
                        sql_parser_advance(p)
                    } else {
                        if def_tok.token_type == TK_REAL {
                            // intern: Store REAL default as raw IEEE754 bits in int64
                            // Read raw bits from token real_val field (offset 40)
                            let real_bits: int64 = mem_read(ndb_ptr_add_bytes(def_tok as int64, 40))
                            if neg < 0 {
                                // Flip sign bit for negation
                                cd.default_val = real_bits ^ 0x8000000000000000
                            } else {
                                cd.default_val = real_bits
                            }
                            sql_parser_advance(p)
                        } else {
                            if def_tok.token_type == TK_STRING {
                                // intern: string-default BEWAREN i.p.v. 0.
                                // string_dup_len-kopie: de token-buffer is
                                // parse-scoped, de kolom leeft langer.
                                // CONSTR_DEF_STR markeert default_val als
                                // string-ptr (kolom-eigenaar; executor dupt
                                // per rij bij INSERT, persist slaat de
                                // pointer NIET op — zie executor).
                                // intern D1: ''-unescape vóór de kopie.
                                // intern: E''-flag -> lexer al gedecodeerd,
                                // direct duppen (geen tweede collapse).
                                if def_tok.keyword_id == KW_ESC_LITERAL_865 {
                                    cd.default_val = string_dup_len(def_tok.text, def_tok.text_len) as int64
                                } else if ndb648_has_dquote(def_tok.text, def_tok.text_len) == 1 {
                                    ndb648_unescape_copy(def_tok.text, def_tok.text_len)
                                    cd.default_val = string_dup_len(g_noo648_out_ptr as *int8, g_noo648_out_len) as int64
                                } else {
                                    cd.default_val = string_dup_len(def_tok.text, def_tok.text_len) as int64
                                }
                                cd.constraints = cd.constraints | CONSTR_DEF_STR
                                sql_parser_advance(p)
                            } else {
                                if sql_parser_match_kw(p, KW_NULL) {
                                    cd.default_val = 0
                                } else {
                                    // intern: DEFAULT TRUE/FALSE voor
                                    // BOOLEAN-kolommen (voorheen: skip ->
                                    // default_val bleef uninitialized-0)
                                    if sql_parser_match_kw(p, KW_TRUE) {
                                        cd.default_val = 1
                                    } else {
                                        if sql_parser_match_kw(p, KW_FALSE) {
                                            cd.default_val = 0
                                        } else {
                                            // intern: fn-vorm DEFAULT
                                            // gen_random_uuid() / now() /
                                            // current_timestamp() — klassificeer
                                            // + consumeer de call; onbekende
                                            // fn: tokens consumeren (parsebaar
                                            // houden), waarde 0.
                                            let dfn_pos: int64 = p.pos
                                            let dfn: int64 = sql_parse_default_fn_classify(p)
                                            if dfn == 1 {
                                                cd.constraints = cd.constraints | CONSTR_DEF_UUID
                                            }
                                            if dfn == 2 {
                                                cd.constraints = cd.constraints | CONSTR_DEF_NOW
                                            }
                                            if dfn == 3 {
                                                cd.constraints = cd.constraints | CONSTR_DEF_NOW
                                            }
                                            // intern: DEFAULT (expr)-vorm —
                                            // pg_dump: DEFAULT ('gw_'::text ||
                                            // replace(...)). Bij fn_classify==0
                                            // kan hier een (expr) staan: het
                                            // hele gebalanceerde blok consumeren
                                            // (default-waarde 0 = beperking).
                                            if dfn == 0 {
                                                if p.pos == dfn_pos {
                                                    if sql_parser_check_tt(p, TK_LPAREN) == 1 {
                                                        sql_parse_balanced_paren_skip(p)
                                                    }
                                                }
                                            }

                                            // intern: DEFAULT ARRAY[...]
                                            if def_tok.token_type == TK_IDENTIFIER && def_tok.text_len == 5 {
                                                if def_tok.text != null_ptr() as *int8 {
                                                    if sql_iequals_str(def_tok.text, "array", 5) == 1 {
                                                        let ap1110: *SqlToken = sql_parser_peek_n(p, 1)
                                                        if ap1110.token_type == TK_LBRACKET {
                                                            let ap2_1110: *int8 = sql1110_default_array_text(p)
                                                            cd.default_val = ap2_1110 as int64
                                                            cd.constraints = cd.constraints | CONSTR_DEF_STR
                                                        }
                                                    }
                                                }
                                            }
                                            // legacy fallback: geen fn-vorm
                                            // en niets geconsumeerd -> één
                                            // token skippen (oud gedrag).
                                            if dfn == 0 {
                                                if p.pos == dfn_pos {
                                                    sql_parser_advance(p)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    // intern: optionele ::-cast achter de waarde
                    // ('system'::text, '{}'::jsonb, 0::bigint). Repeat-loop
                    // voor chained casts.
                    sql_parse_default_cast_skip(p)
                    // intern: expressie-rest (|| replace(...), a + b, ...)
                    // consumeren zodat complexe defaults parsen.
                    sql_parse_default_expr_rest(p)
                    continue
                }
                // intern: CHECK (col OP value) — e.g. CHECK(age >= 0)
                if sql_parser_match_kw(p, KW_CHECK) {
                    sql_parser_match_tt(p, TK_LPAREN)
                    // Parse: col_name OP value
                    let ck_tok: *SqlToken = sql_parser_peek(p)
                    let ck_tt: int64 = ck_tok.token_type
                    if ck_tt == TK_IDENTIFIER {
                        sql_parser_advance(p)
                    } else {
                        if ck_tt == TK_KEYWORD {
                            sql_parser_advance(p)
                        }
                    }
                    // Parse operator
                    let op_tok: *SqlToken = sql_parser_peek(p)
                    let ck_op: int64 = op_tok.token_type
                    let op_ok: int64 = 0
                    if ck_op == TK_OP_GT { op_ok = 1 } else {
                        if ck_op == TK_OP_LT { op_ok = 1 } else {
                            if ck_op == TK_OP_GE { op_ok = 1 } else {
                                if ck_op == TK_OP_LE { op_ok = 1 } else {
                                    if ck_op == TK_OP_EQ { op_ok = 1 } else {
                                        if ck_op == TK_OP_NE { op_ok = 1 }
                                    }
                                }
                            }
                        }
                    }
                    if op_ok == 1 {
                        sql_parser_advance(p)
                    }
                    // Parse comparison value
                    let val_tok: *SqlToken = sql_parser_peek(p)
                    let ck_val: int64 = 0
                    if val_tok.token_type == TK_INTEGER {
                        ck_val = val_tok.int_val
                        sql_parser_advance(p)
                    } else {
                        if val_tok.token_type == TK_OP_MINUS {
                            sql_parser_advance(p)
                            let neg_tok: *SqlToken = sql_parser_peek(p)
                            if neg_tok.token_type == TK_INTEGER {
                                ck_val = -neg_tok.int_val
                                sql_parser_advance(p)
                            }
                        } else {
                            sql_parser_advance(p)
                        }
                    }
                    sql_parser_match_tt(p, TK_RPAREN)
                    // Store CHECK metadata in ColumnDef via byte-level access
                    // cd offset: constraints=24, check_op=40, check_val=48
                    let cd_ptr: int64 = cd as int64
                    let cd_cptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 24) as *int64
                    let old_constr: int64 = cd_cptr[0]
                    cd_cptr[0] = old_constr | CONSTR_CHECK
                    let cd_optr: *int64 = ndb_ptr_add_bytes(cd_ptr, 40) as *int64
                    cd_optr[0] = ck_op
                    let cd_vptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 48) as *int64
                    cd_vptr[0] = ck_val
                    continue
                }
                // intern: REFERENCES table(col) — inline FK
                if sql_parser_match_kw(p, KW_REFERENCES) {
                    let ref_tok: *SqlToken = sql_parser_peek(p)
                    let ref_tt: int64 = ref_tok.token_type
                    if ref_tt == TK_IDENTIFIER {
                        // Store FK metadata via byte-level access
                        // cd offset: constraints=24, fk_ref_table=56, fk_ref_table_len=64
                        let cd_ptr: int64 = cd as int64
                        let fk_tptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 56) as *int64
                        fk_tptr[0] = ref_tok.text as int64
                        let fk_lptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 64) as *int64
                        fk_lptr[0] = ref_tok.text_len
                        sql_parser_advance(p)
                        // Optional (col) — skip
                        if sql_parser_match_tt(p, TK_LPAREN) {
                            let rc_tok: *SqlToken = sql_parser_peek(p)
                            if rc_tok.token_type == TK_IDENTIFIER {
                                sql_parser_advance(p)
                            } else {
                                if rc_tok.token_type == TK_KEYWORD {
                                    sql_parser_advance(p)
                                }
                            }
                            sql_parser_match_tt(p, TK_RPAREN)
                        }
                        let cd_cptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 24) as *int64
                        cd_cptr[0] = cd_cptr[0] | CONSTR_FOREIGN
                    } else {
                        if ref_tt == TK_KEYWORD {
                            let cd_ptr: int64 = cd as int64
                            let fk_tptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 56) as *int64
                            fk_tptr[0] = ref_tok.text as int64
                            let fk_lptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 64) as *int64
                            fk_lptr[0] = ref_tok.text_len
                            sql_parser_advance(p)
                            if sql_parser_match_tt(p, TK_LPAREN) {
                                let rc_tok: *SqlToken = sql_parser_peek(p)
                                if rc_tok.token_type == TK_IDENTIFIER {
                                    sql_parser_advance(p)
                                } else {
                                    if rc_tok.token_type == TK_KEYWORD {
                                        sql_parser_advance(p)
                                    }
                                }
                                sql_parser_match_tt(p, TK_RPAREN)
                            }
                            let cd_cptr: *int64 = ndb_ptr_add_bytes(cd_ptr, 24) as *int64
                            cd_cptr[0] = cd_cptr[0] | CONSTR_FOREIGN
                        }
                    }
                    continue
                }
                break
            }

            def_count = def_count + 1
        }

        // Comma or end
        if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
    }

    sql_parser_match_tt(p, TK_RPAREN)

    // intern: Optional WITH (storage=columnar) clause
    node.int_val = 0  // default: row-oriented storage
    if sql_parser_match_kw(p, KW_WITH) {
        if sql_parser_match_tt(p, TK_LPAREN) {
            // Parse key=value pairs (comma separated)
            while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
                let key_tok: *SqlToken = sql_parser_peek(p)
                if key_tok.token_type == TK_IDENTIFIER || key_tok.token_type == TK_KEYWORD {
                    let is_storage: int64 = 0
                    if sql_iequals_str(key_tok.text, "storage", key_tok.text_len) {
                        is_storage = 1
                    }
                    sql_parser_advance(p)
                    // Expect = or AS
                    sql_parser_match_tt(p, TK_OP_EQ)
                    let val_tok: *SqlToken = sql_parser_peek(p)
                    if val_tok.token_type == TK_IDENTIFIER || val_tok.token_type == TK_KEYWORD || val_tok.token_type == TK_STRING {
                        if is_storage == 1 {
                            if sql_iequals_str(val_tok.text, "columnar", val_tok.text_len) {
                                node.int_val = 1  // columnar storage mode
                            }
                            // intern: packed rij-store (laag 2). Mode 2 =
                            // packed; int_val 0/1 blijven onaangetast.
                            if sql_iequals_str(val_tok.text, "packed", val_tok.text_len) {
                                node.int_val = 2
                            }
                            // intern: v2 adaptive engine (laag 3) — CAS/
                            // ARC/LSM/HNSW opslaglaag onder de SQL-engine.
                            if sql_iequals_str(val_tok.text, "v2", val_tok.text_len) {
                                node.int_val = 3
                            }
                        }
                        sql_parser_advance(p)
                    }
                } else {
                    sql_parser_advance(p)  // skip unknown token
                }
                if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            }
            sql_parser_match_tt(p, TK_RPAREN)
        }
    }

    node.col_defs = defs
    node.num_col_defs = def_count

    return node
}

// ========================================
// PARSE: DROP TABLE statement
// ========================================

fn sql_parse_drop_table(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_DROP)
    if sql_parser_match_kw(p, KW_TABLE) == 0 {
        sql_parser_set_error(p, "expected TABLE after DROP")
        return sql_ast_alloc(AST_DROP_TABLE)
    }
    let node: *AstNode = sql_ast_alloc(AST_DROP_TABLE)
    // intern: strikte IF EXISTS ná TABLE (positie was al PG-conform,
    // maar match_kw-paren lieten kapotte vormen stil door). insert_mode
    // = if-exists-vlag (zelfde hergebruik als drop_view/drop_index).
    node.insert_mode = 0
    if sql_parser_check_kw(p, KW_IF) == 1 {
        sql_parser_advance(p)
        if sql_parser_match_kw(p, KW_EXISTS) == 0 {
            sql_parser_set_error(p, "expected EXISTS after IF in DROP TABLE")
            return node
        }
        node.insert_mode = 1
    }

    // intern: [schema.]tabel — kwalificatie strippen
    let dpt_tn: *int64 = noodle_alloc(8)
    let dpt_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, dpt_tn, dpt_tl) == 1 {
        node.from_table = dpt_tn[0] as *int8
        node.from_table_len = dpt_tl[0]
    } else {
        sql_parser_set_error(p, "expected table name in DROP TABLE")
    }
    noodle_free(dpt_tn as int64)
    noodle_free(dpt_tl as int64)
    return node
}

// ========================================
// PARSE: ALTER TABLE statement (intern)
// ========================================

// intern r6: ADD CONSTRAINT-afhandeling in een EIGEN top-level functie.
// intern-les: in de grote sql_parse_alter_table werkt de UNIQUE-gate
// (text-match, identiek aan het werkende CONSTRAINT-preafje) niet —
// codegen-corruptie in grote functies. Kleine functies bewezen schoon
// (sql_parse_unique_nulls_mode, create_table-UNIQUE-branch).
// p staat op het token ná ADD. Return 1 = CONSTRAINT-variant afgehandeld
// (caller doet direct return node); 0 = geen CONSTRAINT, caller doet het
// ADD COLUMN-pad.
fn sql_parse_alter_add_constraint(p: *SqlParser, node: *AstNode) -> int64 {
    let k612: *SqlToken = sql_parser_peek(p)
    let is_constr: int64 = 0
    if k612.token_type == TK_IDENTIFIER {
        if k612.text_len == 10 {
            if sql_iequals_str(k612.text, "constraint", 10) == 1 {
                is_constr = 1
            }
        }
    } else {
        if k612.token_type == TK_KEYWORD {
            if k612.text_len == 10 {
                if sql_iequals_str(k612.text, "constraint", 10) == 1 {
                    is_constr = 1
                }
            }
        }
    }
    if is_constr == 0 { return 0 }
    sql_parser_advance(p)  // CONSTRAINT

    // constraint-naam consumeren (identifier of keyword-tekst)
    let n612: *SqlToken = sql_parser_peek(p)
    if n612.token_type == TK_IDENTIFIER || n612.token_type == TK_KEYWORD {
        // intern (16sep): naam bewaren voor het 844-naamregister (DROP
        // CONSTRAINT + information_schema.table_constraints). Vóór het
        // advance — n612.text/len is token-arena (vluchtig bij parse verder).
        ndb844_cname_set(n612.text, n612.text_len)
        sql_parser_advance(p)
    }

    // Constraint-kind na de naam: UNIQUE | PRIMARY KEY | FOREIGN KEY | CHECK
    // (intern). Kinds als "enum" in ast.op: 1=UNIQUE, 2=PRIMARY KEY,
    // 3=FOREIGN KEY, 4=CHECK. UNIQUE behoudt zijn bestaande carriage-vorm
    // (limit_with_ties bits) — de executor-tak scheidt op ast.op.
    let u612t: *SqlToken = sql_parser_peek(p)
    let is_uq: int64 = 0
    if u612t.token_type == TK_IDENTIFIER {
        if u612t.text_len == 6 {
            if sql_iequals_str(u612t.text, "unique", 6) == 1 {
                is_uq = 1
            }
        }
    } else {
        if u612t.token_type == TK_KEYWORD {
            if u612t.text_len == 6 {
                if sql_iequals_str(u612t.text, "unique", 6) == 1 {
                    is_uq = 1
                }
            }
        }
    }
    // intern: PRIMARY KEY — text-match (zelfde intern-discipline: geen
    // check_kw in dit pad).
    let is_pk: int64 = 0
    if is_uq == 0 {
        let pk612t: *SqlToken = sql_parser_peek(p)
        if pk612t.token_type == TK_IDENTIFIER || pk612t.token_type == TK_KEYWORD {
            if pk612t.text_len == 7 {
                if sql_iequals_str(pk612t.text, "primary", 7) == 1 {
                    is_pk = 1
                }
            }
        }
    }
    // intern: FOREIGN KEY (588x in de dump) — parseerbaar houden; de
    // executor registreert hem als NOOP met behouden kolomlijst (intern
    // doet de afdwinging).
    let is_fk: int64 = 0
    if is_uq == 0 {
        if is_pk == 0 {
            let fk612t: *SqlToken = sql_parser_peek(p)
            if fk612t.token_type == TK_IDENTIFIER || fk612t.token_type == TK_KEYWORD {
                if fk612t.text_len == 7 {
                    if sql_iequals_str(fk612t.text, "foreign", 7) == 1 {
                        is_fk = 1
                    }
                }
            }
        }
    }
    // intern: CHECK — idem noop-pad.
    let is_ck: int64 = 0
    if is_uq == 0 {
        if is_pk == 0 {
            if is_fk == 0 {
                let ck612t: *SqlToken = sql_parser_peek(p)
                if ck612t.token_type == TK_IDENTIFIER || ck612t.token_type == TK_KEYWORD {
                    if ck612t.text_len == 5 {
                        if sql_iequals_str(ck612t.text, "check", 5) == 1 {
                            is_ck = 1
                        }
                    }
                }
            }
        }
    }
    // ---- PRIMARY KEY (cols) ----
    if is_pk == 1 {
        sql_parser_advance(p)  // PRIMARY
        sql_parser_match_kw(p, KW_KEY)
        sql_parser_match_kw(p, KW_KEY)  // veiligheidsnet (KEY al geconsumeerd)
        if sql_parser_match_tt(p, TK_LPAREN) {
            let c612_n: int64 = 0
            while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
                let ccol: *SqlToken = sql_parser_peek(p)
                if sql_tok_is_colname(ccol) == 1 {
                    ndb612_cols_append(ccol.text, ccol.text_len)
                    c612_n = c612_n + 1
                    sql_parser_advance(p)
                } else {
                    sql_parser_advance(p)
                }
                if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            }
            sql_parser_match_tt(p, TK_RPAREN)
            if c612_n > 0 {
                node.int_val = ALTER_ADD_CONSTRAINT
                node.num_case_pairs = c612_n
                node.op = 2  // kind: PRIMARY KEY
                node.limit_with_ties = 32  // bit5 = PK-groep
                if g_no612_ncols > 0 {
                    if g_no612_cols != null_ptr() as *int64 {
                        node.string_val = ndb_arr_get(g_no612_cols, 0) as *int8
                        node.string_val_len = ndb_arr_get(g_no612_cols, 1)
                    }
                }
            } else {
                ndb612_cols_reset()
            }
        }
        return 1
    }
    // ---- FOREIGN KEY (cols) REFERENCES t (cols) [ON DELETE/UPDATE actie] ----
    // intern: volledige parse + carriage (daarvoor intern skip-noop).
    // Carriage-contract met de executor (zelfde discipline als intern):
    //   kind-cols      -> g_no612_cols   (ndb612_cols_append)
    //   parent-kolommen-> g_no610_pcols  (nieuwe mini-carriage, ndb610_pcols_append)
    //   parent-tabel   -> node.join_table / join_table_len (hier: vrije velden)
    //   ON DELETE      -> node.offset_val: 0 geen|1 CASCADE|2 SET NULL|3 RESTRICT|4 NO ACTION
    //   ON UPDATE      -> node.has_offset: idem codering
    if is_fk == 1 {
        ndb612_cols_reset()
        ndb610_pcols_reset()
        sql_parser_advance(p)  // FOREIGN
        sql_parser_match_kw(p, KW_KEY)
        let f610_ok: int64 = 0
        if sql_parser_match_tt(p, TK_LPAREN) {
            let f610_n: int64 = 0
            while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
                let fcol: *SqlToken = sql_parser_peek(p)
                if sql_tok_is_colname(fcol) == 1 {
                    ndb612_cols_append(fcol.text, fcol.text_len)
                    f610_n = f610_n + 1
                    sql_parser_advance(p)
                } else {
                    sql_parser_advance(p)
                }
                if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            }
            sql_parser_match_tt(p, TK_RPAREN)
            if f610_n > 0 { f610_ok = 1 }
        }
        // REFERENCES [schema.]parent [(pcols)]
        let f610_parent: *int8 = null_ptr() as *int8
        let f610_parent_len: int64 = 0
        let f610_sawrefs: int64 = 0
        if f610_ok == 1 {
            let rtok: *SqlToken = sql_parser_peek(p)
            if rtok.token_type == TK_IDENTIFIER || rtok.token_type == TK_KEYWORD {
                if rtok.text_len == 10 {
                    if sql_iequals_str(rtok.text, "references", 10) == 1 {
                        sql_parser_advance(p)  // REFERENCES
                        f610_sawrefs = 1
                    }
                }
            }
        }
        if f610_sawrefs == 1 {
            let pt1: *SqlToken = sql_parser_peek(p)
            if pt1.token_type == TK_IDENTIFIER || pt1.token_type == TK_KEYWORD {
                f610_parent = pt1.text
                f610_parent_len = pt1.text_len
                sql_parser_advance(p)  // eerste naamdeel (schema of tabel)
                // schema-kwalificatie: public.tabel -> tabel wint (intern)
                if sql_parser_check_tt(p, TK_DOT) == 1 {
                    sql_parser_advance(p)
                    let pt2: *SqlToken = sql_parser_peek(p)
                    if pt2.token_type == TK_IDENTIFIER || pt2.token_type == TK_KEYWORD {
                        f610_parent = pt2.text
                        f610_parent_len = pt2.text_len
                        sql_parser_advance(p)
                    }
                }
            }
            if f610_parent_len == 0 { f610_ok = 0 }
        } else {
            f610_ok = 0
        }
        // parent-kolomlijst (optioneel in SQL, altíjd aanwezig in de dump)
        let f610_np: int64 = 0
        if f610_ok == 1 {
            if sql_parser_match_tt(p, TK_LPAREN) {
                while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
                    let pcol: *SqlToken = sql_parser_peek(p)
                    if sql_tok_is_colname(pcol) == 1 {
                        ndb610_pcols_append(pcol.text, pcol.text_len)
                        f610_np = f610_np + 1
                    }
                    sql_parser_advance(p)
                    if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
                }
                sql_parser_match_tt(p, TK_RPAREN)
            }
        }
        // ON DELETE/UPDATE <actie> — max 8 herhalingen (dump: max 1 clausule)
        let f610_da: int64 = 0
        let f610_ua: int64 = 0
        let g610: int64 = 0
        let scanning610: int64 = 1
        while scanning610 == 1 && g610 < 8 {
            g610 = g610 + 1
            let t610: *SqlToken = sql_parser_peek(p)
            let is_on610: int64 = 0
            if t610.token_type == TK_KEYWORD || t610.token_type == TK_IDENTIFIER {
                if t610.text_len == 2 {
                    if sql_iequals_str(t610.text, "on", 2) == 1 { is_on610 = 1 }
                }
            }
            if is_on610 == 0 { scanning610 = 0 } else {
                sql_parser_advance(p)  // ON
                let a610: *SqlToken = sql_parser_peek(p)
                let is_del610: int64 = 0
                if a610.token_type == TK_IDENTIFIER || a610.token_type == TK_KEYWORD {
                    if a610.text_len == 6 {
                        if sql_iequals_str(a610.text, "delete", 6) == 1 { is_del610 = 1 }
                    }
                }
                if a610.token_type == TK_IDENTIFIER || a610.token_type == TK_KEYWORD {
                    if is_del610 == 0 {
                        sql_parser_advance(p)  // UPDATE (of onbekend woord: consumeren)
                    } else {
                        sql_parser_advance(p)  // DELETE
                    }
                }
                // actie: cascade | set null | restrict | no action
                let w610: *SqlToken = sql_parser_peek(p)
                let code610: int64 = 0
                if w610.token_type == TK_IDENTIFIER || w610.token_type == TK_KEYWORD {
                    if w610.text_len == 7 {
                        if sql_iequals_str(w610.text, "cascade", 7) == 1 { code610 = 1 }
                    }
                    if code610 == 0 {
                        if w610.text_len == 8 {
                            if sql_iequals_str(w610.text, "restrict", 8) == 1 { code610 = 3 }
                        }
                    }
                    if code610 == 0 {
                        if w610.text_len == 3 {
                            if sql_iequals_str(w610.text, "set", 3) == 1 { code610 = 2 }
                        }
                    }
                    if code610 == 0 {
                        if w610.text_len == 2 {
                            if sql_iequals_str(w610.text, "no", 2) == 1 { code610 = 4 }
                        }
                    }
                }
                if code610 == 2 {
                    sql_parser_advance(p)  // SET
                    let sn610: *SqlToken = sql_parser_peek(p)
                    if sn610.token_type == TK_IDENTIFIER || sn610.token_type == TK_KEYWORD {
                        sql_parser_advance(p)  // NULL (of DEFAULT — dump heeft het niet; zelfde pad)
                    }
                } else {
                    if code610 == 4 {
                        sql_parser_advance(p)  // NO
                        let na610: *SqlToken = sql_parser_peek(p)
                        if na610.token_type == TK_IDENTIFIER || na610.token_type == TK_KEYWORD {
                            sql_parser_advance(p)  // ACTION
                        }
                    } else {
                        if code610 == 3 {
                            sql_parser_advance(p)  // RESTRICT
                        } else {
                            if code610 == 1 {
                                sql_parser_advance(p)  // CASCADE
                            }
                        }
                    }
                }
                if code610 != 0 {
                    if is_del610 == 1 {
                        f610_da = code610 & 15
                    } else {
                        f610_ua = code610 & 15
                    }
                }
            }
        }
        node.int_val = ALTER_ADD_CONSTRAINT
        node.op = 3  // kind: FOREIGN KEY
        node.num_case_pairs = 0  // executor vult uit carriage
        node.limit_with_ties = 0
        node.join_table = f610_parent
        node.join_table_len = f610_parent_len
        node.offset_val = f610_da
        node.has_offset = f610_ua
        return 1
    }
    // ---- CHECK (expr) (intern parse-noop) ----
    if is_ck == 1 {
        sql_parser_advance(p)  // CHECK
        sql_parse_balanced_paren_skip(p)
        // intern: optionele rest (NOT VALID / NO INHERIT) consumeren —
        // max 2 tokens, further trailing garbage laat de statement-end
        // check vangen.
        let ck_i: int64 = 0
        while ck_i < 2 {
            let crt: *SqlToken = sql_parser_peek(p)
            if crt.token_type == TK_IDENTIFIER || crt.token_type == TK_KEYWORD {
                sql_parser_advance(p)
            } else { break }
            ck_i = ck_i + 1
        }
        node.int_val = ALTER_ADD_CONSTRAINT
        node.op = 4  // kind: CHECK
        node.num_case_pairs = 0
        node.limit_with_ties = 0
        return 1
    }
    if is_uq == 1 {
        // intern r7 ROOT CAUSE: het UNIQUE-token zelf móét geconsumeerd —
        // create_table doet sql_parser_advance na check_kw (regel ~8203).
        // Zonder advance bleef UNIQUE staan, match_tt(LPAREN) kijk ertegen
        // en de hele branch viel terug -> 42601 trailing token (r3-r6).
        sql_parser_advance(p)  // UNIQUE
        let c612_nulls: int64 = sql_parse_unique_nulls_mode(p)
        if sql_parser_match_tt(p, TK_LPAREN) {
            let c612_n: int64 = 0
            while sql_parser_check_tt(p, TK_RPAREN) == 0 && p.error == 0 {
                let ccol: *SqlToken = sql_parser_peek(p)
                if sql_tok_is_colname(ccol) == 1 {
                    ndb612_cols_append(ccol.text, ccol.text_len)
                    c612_n = c612_n + 1
                    sql_parser_advance(p)
                } else {
                    sql_parser_advance(p)
                }
                if sql_parser_match_tt(p, TK_COMMA) == 0 { break }
            }
            sql_parser_match_tt(p, TK_RPAREN)
            if c612_n > 0 {
                node.int_val = ALTER_ADD_CONSTRAINT
                node.num_case_pairs = c612_n
                node.limit_with_ties = 1
                if c612_nulls == 2 { node.limit_with_ties = 3 }
                if g_no612_ncols > 0 {
                    if g_no612_cols != null_ptr() as *int64 {
                        node.string_val = ndb_arr_get(g_no612_cols, 0) as *int8
                        node.string_val_len = ndb_arr_get(g_no612_cols, 1)
                    }
                }
            } else {
                ndb612_cols_reset()
            }
        }
    }
    return 1
}

fn sql_parse_alter_table(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_ALTER)
    sql_parser_match_kw(p, KW_TABLE)

    let node: *AstNode = sql_ast_alloc(AST_ALTER_TABLE)

    // intern: ONLY-keyword vóór de tabelnaam (pg_dump ALTER TABLE ONLY t
    // ...). Semantisch gelijk aan zonder (NDB kent geen inheritance);
    // consumeren zonder effect.
    let only_tok: *SqlToken = sql_parser_peek(p)
    if only_tok.token_type == TK_IDENTIFIER {
        if only_tok.text_len == 4 {
            if sql_iequals_str(only_tok.text, "only", 4) == 1 {
                sql_parser_advance(p)
            }
        }
    }

    // Tabel naam (intern: [schema.]tabel — kwalificatie strippen)
    let at_tn: *int64 = noodle_alloc(8)
    let at_tl: *int64 = noodle_alloc(8)
    if sql_parse_table_ref(p, at_tn, at_tl) == 1 {
        node.from_table = at_tn[0] as *int8
        node.from_table_len = at_tl[0]
    } else {
        sql_parser_set_error(p, "expected table name in ALTER TABLE")
        noodle_free(at_tn as int64)
        noodle_free(at_tl as int64)
        return node
    }
    noodle_free(at_tn as int64)
    noodle_free(at_tl as int64)

    // Bepaal actie: ADD / DROP / RENAME
    if sql_parser_match_kw(p, KW_ADD) {
        // intern r6: CONSTRAINT-variant via een EIGEN top-level functie.
        // intern-les bewezen in r5-build: de identieke inline branch in
        // deze grote functie triggert niet (T10b FAIL op de 18:58-dylib);
        // kleine functie = het werkende patroon (nulls_mode, create_table).
        if sql_parse_alter_add_constraint(p, node) == 1 { return node }
        // ADD COLUMN col TYPE  (COLUMN keyword is optional)
        sql_parser_match_kw(p, KW_COLUMN)
        node.int_val = ALTER_ADD_COLUMN

        // Kolom naam
        let ctok: *SqlToken = sql_parser_peek(p)
        if ctok.token_type == TK_IDENTIFIER || ctok.token_type == TK_KEYWORD {
            node.name = ctok.text
            node.name_len = ctok.text_len
            sql_parser_advance(p)
        } else {
            sql_parser_set_error(p, "expected column name in ALTER TABLE ADD")
            return node
        }

        // Type (INTEGER / TEXT / REAL / BLOB / BOOLEAN, plus identifier aliases INT/FLOAT/etc.)
        let type_id: int64 = SQL_TYPE_INTEGER
        let type_matched: int64 = 0
        if sql_parser_match_kw(p, KW_INTEGER) {
            type_id = SQL_TYPE_INTEGER
            type_matched = 1
        } else {
            if sql_parser_match_kw(p, KW_TEXT) {
                type_id = SQL_TYPE_TEXT
                type_matched = 1
            } else {
                if sql_parser_match_kw(p, KW_REAL) {
                    type_id = SQL_TYPE_FLOAT4  // intern: real = float4 (OID 700)
                    type_matched = 1
                } else {
                    if sql_parser_match_kw(p, KW_BLOB) {
                        type_id = SQL_TYPE_BLOB
                        type_matched = 1
                    } else {
                        if sql_parser_match_kw(p, KW_BOOLEAN) {
                            type_id = SQL_TYPE_BOOLEAN
                            type_matched = 1
                        } else {
                            if sql_parser_match_kw(p, KW_VECTOR) {
                                type_id = SQL_TYPE_VECTOR
                                type_matched = 1
                            } else {
                                // intern: TENSOR type
                                if sql_parser_match_kw(p, KW_TENSOR) {
                                    type_id = SQL_TYPE_TENSOR
                                    type_matched = 1
                                }
                            }
                        }
                    }
                }
            }
        }
        // intern: Match identifier-based type names (INT, FLOAT, VARCHAR, etc.)
        if type_matched == 0 {
            let atok: *SqlToken = sql_parser_peek(p)
            if atok.token_type == TK_IDENTIFIER {
                // intern: gedeelde alias-lookup (int4/int8/smallint/bigint/
                // float8/varchar/...)
                let alias_t: int64 = sql_type_alias_lookup(atok.text, atok.text_len)
                if alias_t != 0 {
                    // intern: NUMERIC als kolomtype -> coltype 12
                    // (geen REAL-damping; executor is type-12-aware via
                    // intern/intern-ladders).
                    if alias_t == SQL_TYPE_NUMERIC {
                        type_id = SQL_TYPE_NUMERIC
                    } else {
                        // intern: uuid-kolom-opslag = TEXT (zelfde
                        // conventie als CREATE TABLE; presentatie 41
                        // is cast-only).
                        if alias_t == SQL_TYPE_UUID871 {
                            type_id = SQL_TYPE_TEXT
                        } else {
                            // intern: datum/tijd-kolommen — zelfde
                            // TEXT-storage-conventie als CREATE TABLE,
                            // mét presentatie-marker in node.offset_val
                            // (vrij veld op deze ALTER-node; de executor
                            // zet de pres-bits op de SqlColumn). tsTZ (18)
                            // houdt raw 18, identiek aan create_table.
                            if alias_t == SQL_TYPE_DATE
                                || alias_t == SQL_TYPE_TIMESTAMP
                                || alias_t == SQL_TYPE_TIME {
                                type_id = SQL_TYPE_TEXT
                                if alias_t == SQL_TYPE_DATE { node.offset_val = SQL_TYPE_DATE }
                                if alias_t == SQL_TYPE_TIMESTAMP { node.offset_val = SQL_TYPE_TIMESTAMP }
                                if alias_t == SQL_TYPE_TIME { node.offset_val = SQL_TYPE_TIME }
                            } else {
                                type_id = alias_t
                            }
                        }
                    }
                    type_matched = 1
                }
                if type_matched == 1 {
                    sql_parser_advance(p)
                }
            }
        }
        node.op = type_id

        // intern: ADD COLUMN ... DEFAULT <value> — backward compat fill
        // limit_val = default value (raw int64 or IEEE754 bits), has_limit = "has default"
        // intern: has_limit 3 = gen_random_uuid(), 4 = now()/current_date
        // (dynamisch, per rij vers); ook ::-casts + fn-vormen worden
        // geconsumeerd zodat pg_dump-ALTERs parsen.
        if sql_parser_match_kw(p, KW_DEFAULT) {
            let neg: int64 = 1
            if sql_parser_match_tt(p, TK_OP_MINUS) {
                neg = -1
            }
            let def_tok: *SqlToken = sql_parser_peek(p)
            if def_tok.token_type == TK_INTEGER {
                node.limit_val = def_tok.int_val * neg
                node.has_limit = 1
                sql_parser_advance(p)
            } else {
                if def_tok.token_type == TK_REAL {
                    let real_bits: int64 = mem_read(ndb_ptr_add_bytes(def_tok as int64, 40))
                    if neg < 0 {
                        node.limit_val = real_bits ^ 0x8000000000000000
                    } else {
                        node.limit_val = real_bits
                    }
                    node.has_limit = 1
                    sql_parser_advance(p)
                } else {
                    if def_tok.token_type == TK_STRING {
                        // String default: store pointer (bump-allocator owned, lifetime = parse)
                        node.limit_val = string_dup_len(def_tok.text, def_tok.text_len)
                        node.has_limit = 2
                        sql_parser_advance(p)
                    } else {
                        if sql_parser_match_kw(p, KW_NULL) {
                            node.limit_val = 0
                            node.has_limit = 1
                        } else {
                            // intern: fn-vormen (gen_random_uuid / now)
                            let adfn_pos: int64 = p.pos
                            let adfn: int64 = sql_parse_default_fn_classify(p)
                            if adfn == 1 {
                                node.limit_val = 0
                                node.has_limit = 3
                            }
                            if adfn == 2 {
                                node.limit_val = 0
                                node.has_limit = 4
                            }
                            if adfn == 3 {
                                node.limit_val = 0
                                node.has_limit = 4
                            }
                            if adfn == 0 {
                                if p.pos == adfn_pos {
                                    sql_parser_advance(p)
                                }
                            }
                        }
                    }
                }
            }
            sql_parse_default_cast_skip(p)
            sql_parse_default_expr_rest(p)
        }
        return node
    }

    // intern (16sep): ALTER TABLE t DROP CONSTRAINT <naam> — voorheen
    // viel dit door naar de DROP COLUMN-tak die "CONSTRAINT" als kolomnaam
    // at en de echte naam als trailing token liet -> 42601 (sweep r323
    // c05). Eigen action 7; naam in ast.name.
    if sql_parser_match_kw(p, KW_DROP) == 1 {
        if sql_parser_check_kw(p, KW_CONSTRAINT) == 1 {
            sql_parser_advance(p)  // CONSTRAINT
            node.int_val = 8  // ALTER_DROP_CONSTRAINT (intern; 7=SET_DEFAULT intern)
            let dc_tok: *SqlToken = sql_parser_peek(p)
            if dc_tok.token_type == TK_IDENTIFIER || dc_tok.token_type == TK_KEYWORD {
                node.name = dc_tok.text
                node.name_len = dc_tok.text_len
                sql_parser_advance(p)
            } else {
                sql_parser_set_error(p, "expected constraint name in ALTER TABLE DROP CONSTRAINT")
            }
            return node
        }
        // DROP COLUMN col  (COLUMN keyword is optional)
        sql_parser_match_kw(p, KW_COLUMN)
        node.int_val = ALTER_DROP_COLUMN

        let ctok: *SqlToken = sql_parser_peek(p)
        if ctok.token_type == TK_IDENTIFIER || ctok.token_type == TK_KEYWORD {
            node.name = ctok.text
            node.name_len = ctok.text_len
            sql_parser_advance(p)
        } else {
            sql_parser_set_error(p, "expected column name in ALTER TABLE DROP")
        }
        return node
    }

    // intern: ALTER COLUMN <col> TYPE <type> — change column type with data conversion
    if sql_parser_match_kw(p, KW_ALTER) {
        sql_parser_match_kw(p, KW_COLUMN)
        node.int_val = ALTER_ALTER_TYPE

        // Column name
        let ctok: *SqlToken = sql_parser_peek(p)
        if ctok.token_type == TK_IDENTIFIER || ctok.token_type == TK_KEYWORD {
            node.name = ctok.text
            node.name_len = ctok.text_len
            sql_parser_advance(p)
        } else {
            sql_parser_set_error(p, "expected column name in ALTER TABLE ALTER COLUMN")
            return node
        }

        // intern: ALTER COLUMN <col> SET DEFAULT <expr> — zelfde prefix als
        // ALTER COLUMN TYPE; vóór de TYPE-check (match_kw(SET) faalt -> val
        // door naar TYPE). action 7 = ALTER_SET_DEFAULT; node.op: 1 =
        // letterlijke default (has_limit 1/2), 2 = nextval -> autoinc-bit,
        // 0 = onbekende expressie -> executor-noop.
        if sql_parser_match_kw(p, KW_SET) {
            if sql_parser_match_kw(p, KW_DEFAULT) == 0 {
                sql_parser_set_error(p, "expected DEFAULT in ALTER TABLE ALTER COLUMN SET")
                return node
            }
            node.int_val = 7  // ALTER_SET_DEFAULT (intern)
            // intern: MINUS vóór de literal lezen (CREATE TABLE-pad-idioom):
            // TK_OP_MINUS + sign-flip op int; op real-bits XOR sign-bit.
            let sd_neg: int64 = 1
            if sql_parser_match_tt(p, TK_OP_MINUS) {
                sd_neg = 0 - 1
            }
            let nv_t: *SqlToken = sql_parser_peek(p)
            let is_nextval: int64 = 0
            if nv_t.token_type == TK_IDENTIFIER || nv_t.token_type == TK_KEYWORD {
                if nv_t.text_len == 7 {
                    if sql_iequals_str(nv_t.text, "nextval", 7) == 1 {
                        is_nextval = 1
                    }
                }
            }
            if is_nextval == 1 {
                node.op = 2  // nextval -> autoinc
                node.has_limit = 0
            } else {
                if nv_t.token_type == TK_INTEGER {
                    node.limit_val = nv_t.int_val * sd_neg
                    node.has_limit = 1
                    node.op = 1
                    sql_parser_advance(p)
                    sql_parse_default_cast_skip(p)
                    sql_parse_default_expr_rest(p)
                } else {
                    // intern: REAL-literal (SET DEFAULT 1.0) — zelfde patroon
                    // als CREATE TABLE DEFAULT (TK_REAL @ token-offset 40 =
                    // IEEE754-bits). Zonder deze tak: op=0 stil-noop → INSERT
                    // geeft NULL (stil-verkeerd, data-integriteit).
                    if nv_t.token_type == TK_REAL {
                        let r751: int64 = mem_read(ndb_ptr_add_bytes(nv_t as int64, 40))
                        if sd_neg < 0 {
                            node.limit_val = r751 ^ 0x8000000000000000
                        } else {
                            node.limit_val = r751
                        }
                        node.has_limit = 1
                        node.op = 1
                        sql_parser_advance(p)
                        sql_parse_default_cast_skip(p)
                        sql_parse_default_expr_rest(p)
                    } else {
                    if nv_t.token_type == TK_STRING {
                        // intern D1: ''-unescape vóór de string_dup_len-
                        // kopie (zelfde corruptie-klasse als expressie-
                        // literalen; string-defaults met apostrof:
                        // DEFAULT 'it''s').
                        // intern: E''-flag -> lexer al gedecodeerd.
                        if nv_t.keyword_id == KW_ESC_LITERAL_865 {
                            node.limit_val = string_dup_len(nv_t.text, nv_t.text_len) as int64
                        } else if ndb648_has_dquote(nv_t.text, nv_t.text_len) == 1 {
                            ndb648_unescape_copy(nv_t.text, nv_t.text_len)
                            node.limit_val = string_dup_len(g_noo648_out_ptr as *int8, g_noo648_out_len) as int64
                        } else {
                            node.limit_val = string_dup_len(nv_t.text, nv_t.text_len) as int64
                        }
                        node.has_limit = 2
                        node.op = 1
                        sql_parser_advance(p)
                        sql_parse_default_cast_skip(p)
                        sql_parse_default_expr_rest(p)
                    } else {

                    // intern: SET DEFAULT ARRAY[...]
                    if nv_t.token_type == TK_IDENTIFIER && nv_t.text_len == 5 {
                        if nv_t.text != null_ptr() as *int8 {
                            if sql_iequals_str(nv_t.text, "array", 5) == 1 {
                                let ap3_1110: *SqlToken = sql_parser_peek_n(p, 1)
                                if ap3_1110.token_type == TK_LBRACKET {
                                    let araw2_1110: *int8 = sql1110_default_array_text(p)
                                    node.limit_val = araw2_1110 as int64
                                    node.has_limit = 2
                                    node.op = 1
                                    sql_parse_default_cast_skip(p)
                                    sql_parse_default_expr_rest(p)
                                }
                            }
                        }
                    }
                        // onbekende expressievorm (now()/uuid/...) — volledig
                        // consumeren tot statement-end; executor-noop.
                        // intern: ARRAY-tak hierboven zette al op=1 +
                        // has_limit=2 — niet overschrijven.
                        if node.op != 1 {
                            node.op = 0
                            node.has_limit = 0
                        }
                    }
                    }
                }
            }
            if node.op != 1 {
                // nextval/onbekend: resterende tokens (fn-call, cast, rest)
                // consumeren tot SEMI/EOF. Cap 64 tegen oneindige lussen op
                // een advance die op EOF niet opschuift.
                let sd_sk: int64 = 0
                let sd_done: int64 = 0
                while sd_done == 0 && sd_sk < 64 {
                    let sd_t: *SqlToken = sql_parser_peek(p)
                    if sd_t.token_type == TK_EOF {
                        sd_done = 1
                    } else {
                        if sd_t.token_type == TK_SEMICOLON {
                            sd_done = 1
                        } else {
                            sql_parser_advance(p)
                        }
                    }
                    sd_sk = sd_sk + 1
                }
            }
            return node
        }

        // TYPE keyword
        if sql_parser_match_kw(p, KW_TYPE) == 0 {
            sql_parser_set_error(p, "expected TYPE in ALTER TABLE ALTER COLUMN")
            return node
        }

        // New type — keywords first, then identifier aliases (same table as ADD COLUMN)
        let type_id: int64 = SQL_TYPE_INTEGER
        let type_matched: int64 = 0
        if sql_parser_match_kw(p, KW_INTEGER) {
            type_id = SQL_TYPE_INTEGER
            type_matched = 1
        } else {
            if sql_parser_match_kw(p, KW_TEXT) {
                type_id = SQL_TYPE_TEXT
                type_matched = 1
            } else {
                if sql_parser_match_kw(p, KW_REAL) {
                    type_id = SQL_TYPE_FLOAT4  // intern: real = float4 (OID 700)
                    type_matched = 1
                } else {
                    if sql_parser_match_kw(p, KW_BLOB) {
                        type_id = SQL_TYPE_BLOB
                        type_matched = 1
                    } else {
                        if sql_parser_match_kw(p, KW_BOOLEAN) {
                            type_id = SQL_TYPE_BOOLEAN
                            type_matched = 1
                        } else {
                            if sql_parser_match_kw(p, KW_VECTOR) {
                                type_id = SQL_TYPE_VECTOR
                                type_matched = 1
                            } else {
                                // intern: TENSOR type
                                if sql_parser_match_kw(p, KW_TENSOR) {
                                    type_id = SQL_TYPE_TENSOR
                                    type_matched = 1
                                }
                            }
                        }
                    }
                }
            }
        }
        if type_matched == 0 {
            let atok: *SqlToken = sql_parser_peek(p)
            if atok.token_type == TK_IDENTIFIER {
                // intern: gedeelde alias-lookup (int4/int8/smallint/bigint/
                // float8/varchar/...)
                let alias_t: int64 = sql_type_alias_lookup(atok.text, atok.text_len)
                if alias_t != 0 {
                    // intern: NUMERIC als kolomtype -> coltype 12
                    // (geen REAL-damping; executor is type-12-aware via
                    // intern/intern-ladders).
                    if alias_t == SQL_TYPE_NUMERIC {
                        type_id = SQL_TYPE_NUMERIC
                    } else {
                        // intern: uuid-kolom-opslag = TEXT (zelfde
                        // conventie als CREATE TABLE; presentatie 41
                        // is cast-only).
                        if alias_t == SQL_TYPE_UUID871 {
                            type_id = SQL_TYPE_TEXT
                        } else {
                            // intern: datum/tijd-kolommen — zelfde
                            // TEXT-storage-conventie als CREATE TABLE,
                            // mét presentatie-marker in node.offset_val
                            // (vrij veld op deze ALTER-node; de executor
                            // zet de pres-bits op de SqlColumn). tsTZ (18)
                            // houdt raw 18, identiek aan create_table.
                            if alias_t == SQL_TYPE_DATE
                                || alias_t == SQL_TYPE_TIMESTAMP
                                || alias_t == SQL_TYPE_TIME {
                                type_id = SQL_TYPE_TEXT
                                if alias_t == SQL_TYPE_DATE { node.offset_val = SQL_TYPE_DATE }
                                if alias_t == SQL_TYPE_TIMESTAMP { node.offset_val = SQL_TYPE_TIMESTAMP }
                                if alias_t == SQL_TYPE_TIME { node.offset_val = SQL_TYPE_TIME }
                            } else {
                                type_id = alias_t
                            }
                        }
                    }
                    type_matched = 1
                }
                if type_matched == 1 {
                    sql_parser_advance(p)
                }
            }
        }
        node.op = type_id
        return node
    }

    if sql_parser_match_kw(p, KW_RENAME) {
        // Twee vormen: RENAME COLUMN old TO new  |  RENAME TO new_table
        if sql_parser_match_kw(p, KW_COLUMN) {
            // RENAME COLUMN old_name TO new_name
            node.int_val = ALTER_RENAME_COLUMN

            // Oude kolom naam
            let ctok: *SqlToken = sql_parser_peek(p)
            if ctok.token_type == TK_IDENTIFIER || ctok.token_type == TK_KEYWORD {
                node.name = ctok.text
                node.name_len = ctok.text_len
                sql_parser_advance(p)
            } else {
                sql_parser_set_error(p, "expected column name in ALTER TABLE RENAME COLUMN")
                return node
            }

            // TO keyword
            if sql_parser_match_kw(p, KW_TO) == 0 {
                sql_parser_set_error(p, "expected TO in ALTER TABLE RENAME COLUMN")
                return node
            }

            // Nieuwe kolom naam
            let ntok: *SqlToken = sql_parser_peek(p)
            if ntok.token_type == TK_IDENTIFIER || ntok.token_type == TK_KEYWORD {
                node.string_val = ntok.text
                node.string_val_len = ntok.text_len
                sql_parser_advance(p)
            } else {
                sql_parser_set_error(p, "expected new column name in ALTER TABLE RENAME COLUMN")
            }
            return node
        } else {
            // RENAME TO new_table
            node.int_val = ALTER_RENAME_TABLE

            if sql_parser_match_kw(p, KW_TO) == 0 {
                sql_parser_set_error(p, "expected TO in ALTER TABLE RENAME")
                return node
            }

            // Nieuwe tabel naam -> store in name field
            let ntok: *SqlToken = sql_parser_peek(p)
            if ntok.token_type == TK_IDENTIFIER || ntok.token_type == TK_KEYWORD {
                node.name = ntok.text
                node.name_len = ntok.text_len
                sql_parser_advance(p)
            } else {
                sql_parser_set_error(p, "expected new table name in ALTER TABLE RENAME TO")
            }
            return node
        }
    }

    sql_parser_set_error(p, "expected ADD, DROP, ALTER, or RENAME in ALTER TABLE")
    return node
}

// ========================================
// PARSE: PRAGMA statement
// ========================================

fn sql_parse_pragma(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_PRAGMA)
    let node: *AstNode = sql_ast_alloc(AST_PRAGMA)
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_IDENTIFIER {
        node.name = tok.text
        node.name_len = tok.text_len
        sql_parser_advance(p)
    }
    // Optional = value (intern: unary minus toestaan voor PRAGMA threads = -1)
    if sql_parser_match_tt(p, TK_OP_EQ) {
        let neg: int64 = 0
        if sql_parser_match_tt(p, TK_OP_MINUS) { neg = 1 }
        let vt: *SqlToken = sql_parser_peek(p)
        if vt.token_type == TK_INTEGER {
            node.int_val = vt.int_val
            if neg == 1 { node.int_val = 0 - node.int_val }
            sql_parser_advance(p)
        }
        // intern fase 2: PRAGMA <name> = 'string' (voor encrypt-passphrases).
        // Alleen zonder min-teken; parser neemt token-text over (geen dup —
        // token-text leeft zolang de SQL-string leeft, zelfde patroon als name).
        if vt.token_type == TK_STRING && neg == 0 {
            node.string_val = vt.text
            node.string_val_len = vt.text_len
            sql_parser_advance(p)
        }
    }
    return node
}

// ========================================
// intern: PARSE: SEC statement (security syntax)
// ========================================
// Grammatica:
//   SEC CREATE USER <name> PASS '<pw>' ROLE <admin|operator|readonly>
//   SEC LOGIN <name> PASS '<pw>'
//   SEC LOGOUT
//   SEC WHOAMI
//   SEC GRANT SELECT[(c1,c2)]|INSERT|UPDATE|DELETE|ALL ON <table> TO <user>
//   SEC REVOKE SELECT|...|ALL ON <table> FROM <user>
//   SEC CREATE RLS POLICY ON <table> COLUMN <col> EQUALS <n> [OF [ROLE] r]
//   SEC DROP RLS POLICY ON <table> [OF [ROLE] r]
//   SEC CREATE MASK ON <table> COLUMN <col> [FOR r] MODE <null|redact|hash>
//   SEC DROP MASK ON <table> COLUMN <col> [FOR r]
//
// Sub-opcodes (int_val):
let SEC_OP_CREATE_USER: int64 = 1
let SEC_OP_LOGIN: int64 = 2
let SEC_OP_LOGOUT: int64 = 3
let SEC_OP_WHOAMI: int64 = 4
let SEC_OP_GRANT: int64 = 5
let SEC_OP_REVOKE: int64 = 6
let SEC_OP_RLS_ADD: int64 = 7
let SEC_OP_RLS_DROP: int64 = 8
let SEC_OP_MASK_ADD: int64 = 9
let SEC_OP_MASK_DROP: int64 = 10

// Helper: SEC sub-keyword check — binnen SEC-context zijn sub-words
// identifiers die geen SQL-keywords zijn ("user","pass","rls","mask"...)
// intern fix: accepteer zowel TK_IDENTIFIER als TK_KEYWORD tokens — veel
// SEC sub-words ("create","drop","on","from","user","to",...) zijn ook
// SQL-keywords en worden anders niet gematcht.
fn sec_tok_is(p: *SqlParser, kw: *int8, kwlen: int64) -> int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER {
        if tok.token_type != TK_KEYWORD { return 0 }
    }
    if tok.text_len != kwlen { return 0 }
    return sql_iequals_str(tok.text, kw, kwlen)
}

// Helper: consume SEC sub-keyword (case-insensitive)
fn sec_match(p: *SqlParser, kw: *int8, kwlen: int64) -> int64 {
    if sec_tok_is(p, kw, kwlen) == 1 {
        sql_parser_advance(p)
        return 1
    }
    return 0
}

// Helper: parse role identifier -> SEC_ROLE_* waarde (1=readonly, 2=operator,
// 3=admin) via out_role. Return 1 = ok, 0 = geen geldige role.
fn sec_parse_role(p: *SqlParser, out_role: *int64) -> int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER { return 0 }
    if tok.text_len == 5 {
        if sql_iequals_str(tok.text, "admin", 5) == 1 {
            out_role[0] = 3
            sql_parser_advance(p)
            return 1
        }
    }
    if tok.text_len == 8 {
        if sql_iequals_str(tok.text, "operator", 8) == 1 {
            out_role[0] = 2
            sql_parser_advance(p)
            return 1
        }
        if sql_iequals_str(tok.text, "readonly", 8) == 1 {
            out_role[0] = 1
            sql_parser_advance(p)
            return 1
        }
    }
    return 0
}

// Helper: verwacht een identifier token; op succes opnemen in out ptr/len.
fn sec_expect_ident(p: *SqlParser, what: *int8,
                    out_name: *int64, out_len: *int64) -> int64 {
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER {
        sql_parser_set_error(p, what)
        return 0
    }
    out_name[0] = tok.text as int64
    out_len[0] = tok.text_len
    sql_parser_advance(p)
    return 1
}

// Hoofd-parser voor SEC statements. Token-text pointers worden ongedupliceerd
// overgenomen (leven zolang de SQL-string — zelfde patroon als tabelnamen).
// Veldgebruik per op:
//   CREATE USER: name=user, string_val=password, op=role
//   LOGIN:       name=user, string_val=password
//   LOGOUT/WHOAMI: -
//   GRANT/REVOKE: name=table, string_val=user, op=perm-bitmask,
//                 children=AST_EXPR_STRING nodes (name=col) bij SELECT(c,...)
//   RLS ADD:     name=table, children[0].name=col, children[0].int_val=tenant,
//                op=role (0=alle niet-admin)
//   RLS DROP:    name=table, op=role
//   MASK ADD:    name=table, children[0].name=col, children[0].int_val=mode,
//                op=role (0=alle niet-admin)
//   MASK DROP:   name=table, children[0].name=col, op=role
fn sql_parse_sec(p: *SqlParser): *AstNode {
    sql_parser_match_kw(p, KW_SEC)
    let node: *AstNode = sql_ast_alloc(AST_SEC)
    node.op = 0
    node.num_children = 0
    node.children = null_ptr()

    // --- SEC LOGOUT / SEC WHOAMI ---
    if sec_match(p, "logout", 6) == 1 {
        node.int_val = SEC_OP_LOGOUT
        return node
    }
    if sec_match(p, "whoami", 6) == 1 {
        node.int_val = SEC_OP_WHOAMI
        return node
    }

    // --- SEC CREATE USER <name> PASS '<pw>' ROLE <r> ---
    if sec_match(p, "create", 6) == 1 {
        if sec_match(p, "user", 4) == 1 {
            node.int_val = SEC_OP_CREATE_USER
            let nm: *int64 = noodle_alloc(8)
            let nl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC CREATE USER: expected name", nm, nl) == 0 {
                noodle_free(nm as int64)
                noodle_free(nl as int64)
                return node
            }
            node.name = nm[0] as *int8
            node.name_len = nl[0]
            noodle_free(nm as int64)
            noodle_free(nl as int64)
            if sec_match(p, "pass", 4) == 0 {
                sql_parser_set_error(p, "SEC CREATE USER: expected PASS")
                return node
            }
            let ptok: *SqlToken = sql_parser_peek(p)
            if ptok.token_type != TK_STRING {
                sql_parser_set_error(p, "SEC CREATE USER: expected password string")
                return node
            }
            node.string_val = ptok.text
            node.string_val_len = ptok.text_len
            sql_parser_advance(p)
            if sec_match(p, "role", 4) == 0 {
                sql_parser_set_error(p, "SEC CREATE USER: expected ROLE")
                return node
            }
            let role_out: *int64 = noodle_alloc(8)
            if sec_parse_role(p, role_out) == 0 {
                noodle_free(role_out as int64)
                sql_parser_set_error(p, "SEC CREATE USER: expected admin|operator|readonly")
                return node
            }
            node.op = role_out[0]
            noodle_free(role_out as int64)
            return node
        }
        // --- SEC CREATE RLS POLICY ON <t> COLUMN <c> EQUALS <n> [OF [ROLE] r] ---
        if sec_match(p, "rls", 3) == 1 {
            if sec_match(p, "policy", 6) == 0 {
                sql_parser_set_error(p, "SEC CREATE RLS: expected POLICY")
                return node
            }
            node.int_val = SEC_OP_RLS_ADD
            if sec_match(p, "on", 2) == 0 {
                sql_parser_set_error(p, "SEC CREATE RLS POLICY: expected ON")
                return node
            }
            let tn: *int64 = noodle_alloc(8)
            let tl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC CREATE RLS POLICY: expected table name", tn, tl) == 0 {
                noodle_free(tn as int64)
                noodle_free(tl as int64)
                return node
            }
            node.name = tn[0] as *int8
            node.name_len = tl[0]
            noodle_free(tn as int64)
            noodle_free(tl as int64)
            if sec_match(p, "column", 6) == 0 {
                sql_parser_set_error(p, "SEC CREATE RLS POLICY: expected COLUMN")
                return node
            }
            let cn: *int64 = noodle_alloc(8)
            let cl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC CREATE RLS POLICY: expected column name", cn, cl) == 0 {
                noodle_free(cn as int64)
                noodle_free(cl as int64)
                return node
            }
            let cnode: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
            cnode.name = cn[0] as *int8
            cnode.name_len = cl[0]
            noodle_free(cn as int64)
            noodle_free(cl as int64)
            if sec_match(p, "equals", 6) == 0 {
                sql_parser_set_error(p, "SEC CREATE RLS POLICY: expected EQUALS")
                return node
            }
            let vtok: *SqlToken = sql_parser_peek(p)
            if vtok.token_type != TK_INTEGER {
                sql_parser_set_error(p, "SEC CREATE RLS POLICY: expected integer value")
                return node
            }
            cnode.int_val = vtok.int_val
            sql_parser_advance(p)
            // intern: directe children-toewijzing is weer veilig — codegen
            // laadt nu de waarde (nc_to_nir _convert_field_assignment_stmt).
            // Workaround (arena round-trip) verwijderd.
            node.children = cnode
            node.num_children = 1
            node.op = 0
            if sec_match(p, "of", 2) == 1 {
                sec_match(p, "role", 4)
                let role_out: *int64 = noodle_alloc(8)
                if sec_parse_role(p, role_out) == 0 {
                    noodle_free(role_out as int64)
                    sql_parser_set_error(p, "SEC CREATE RLS POLICY: expected role")
                    return node
                }
                node.op = role_out[0]
                noodle_free(role_out as int64)
            }
            return node
        }
        // --- SEC CREATE MASK ON <t> COLUMN <c> [FOR r] MODE <null|redact|hash> ---
        if sec_match(p, "mask", 4) == 1 {
            node.int_val = SEC_OP_MASK_ADD
            if sec_match(p, "on", 2) == 0 {
                sql_parser_set_error(p, "SEC CREATE MASK: expected ON")
                return node
            }
            let tn: *int64 = noodle_alloc(8)
            let tl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC CREATE MASK: expected table name", tn, tl) == 0 {
                noodle_free(tn as int64)
                noodle_free(tl as int64)
                return node
            }
            node.name = tn[0] as *int8
            node.name_len = tl[0]
            noodle_free(tn as int64)
            noodle_free(tl as int64)
            if sec_match(p, "column", 6) == 0 {
                sql_parser_set_error(p, "SEC CREATE MASK: expected COLUMN")
                return node
            }
            let cn: *int64 = noodle_alloc(8)
            let cl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC CREATE MASK: expected column name", cn, cl) == 0 {
                noodle_free(cn as int64)
                noodle_free(cl as int64)
                return node
            }
            let cnode: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
            cnode.name = cn[0] as *int8
            cnode.name_len = cl[0]
            noodle_free(cn as int64)
            noodle_free(cl as int64)
            // intern: directe children-toewijzing is weer veilig — codegen
            // laadt nu de waarde (nc_to_nir _convert_field_assignment_stmt).
            // Workaround (arena round-trip) verwijderd.
            node.children = cnode
            node.num_children = 1
            node.op = 0
            if sec_match(p, "for", 3) == 1 {
                let role_out: *int64 = noodle_alloc(8)
                if sec_parse_role(p, role_out) == 0 {
                    noodle_free(role_out as int64)
                    sql_parser_set_error(p, "SEC CREATE MASK: expected role")
                    return node
                }
                node.op = role_out[0]
                noodle_free(role_out as int64)
            }
            if sec_match(p, "mode", 4) == 0 {
                sql_parser_set_error(p, "SEC CREATE MASK: expected MODE")
                return node
            }
            let m: int64 = 0
            if sec_match(p, "null", 4) == 1 { m = 1 }
            if m == 0 {
                if sec_match(p, "redact", 6) == 1 { m = 2 }
            }
            if m == 0 {
                if sec_match(p, "hash", 4) == 1 { m = 3 }
            }
            if m == 0 {
                sql_parser_set_error(p, "SEC CREATE MASK: expected null|redact|hash")
                return node
            }
            cnode.int_val = m
            return node
        }
        sql_parser_set_error(p, "SEC CREATE: expected USER|RLS|MASK")
        return node
    }

    // --- SEC DROP RLS POLICY / MASK ---
    if sec_match(p, "drop", 4) == 1 {
        if sec_match(p, "rls", 3) == 1 {
            if sec_match(p, "policy", 6) == 0 {
                sql_parser_set_error(p, "SEC DROP RLS: expected POLICY")
                return node
            }
            node.int_val = SEC_OP_RLS_DROP
            if sec_match(p, "on", 2) == 0 {
                sql_parser_set_error(p, "SEC DROP RLS POLICY: expected ON")
                return node
            }
            let tn: *int64 = noodle_alloc(8)
            let tl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC DROP RLS POLICY: expected table name", tn, tl) == 0 {
                noodle_free(tn as int64)
                noodle_free(tl as int64)
                return node
            }
            node.name = tn[0] as *int8
            node.name_len = tl[0]
            noodle_free(tn as int64)
            noodle_free(tl as int64)
            node.op = 0
            if sec_match(p, "of", 2) == 1 {
                sec_match(p, "role", 4)
                let role_out: *int64 = noodle_alloc(8)
                if sec_parse_role(p, role_out) == 0 {
                    noodle_free(role_out as int64)
                    sql_parser_set_error(p, "SEC DROP RLS POLICY: expected role")
                    return node
                }
                node.op = role_out[0]
                noodle_free(role_out as int64)
            }
            return node
        }
        if sec_match(p, "mask", 4) == 1 {
            node.int_val = SEC_OP_MASK_DROP
            if sec_match(p, "on", 2) == 0 {
                sql_parser_set_error(p, "SEC DROP MASK: expected ON")
                return node
            }
            let tn: *int64 = noodle_alloc(8)
            let tl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC DROP MASK: expected table name", tn, tl) == 0 {
                noodle_free(tn as int64)
                noodle_free(tl as int64)
                return node
            }
            node.name = tn[0] as *int8
            node.name_len = tl[0]
            noodle_free(tn as int64)
            noodle_free(tl as int64)
            if sec_match(p, "column", 6) == 0 {
                sql_parser_set_error(p, "SEC DROP MASK: expected COLUMN")
                return node
            }
            let cn: *int64 = noodle_alloc(8)
            let cl: *int64 = noodle_alloc(8)
            if sec_expect_ident(p, "SEC DROP MASK: expected column name", cn, cl) == 0 {
                noodle_free(cn as int64)
                noodle_free(cl as int64)
                return node
            }
            let cnode: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
            cnode.name = cn[0] as *int8
            cnode.name_len = cl[0]
            noodle_free(cn as int64)
            noodle_free(cl as int64)
            // intern: directe children-toewijzing is weer veilig — codegen
            // laadt nu de waarde (nc_to_nir _convert_field_assignment_stmt).
            // Workaround (arena round-trip) verwijderd.
            node.children = cnode
            node.num_children = 1
            node.op = 0
            if sec_match(p, "for", 3) == 1 {
                let role_out: *int64 = noodle_alloc(8)
                if sec_parse_role(p, role_out) == 0 {
                    noodle_free(role_out as int64)
                    sql_parser_set_error(p, "SEC DROP MASK: expected role")
                    return node
                }
                node.op = role_out[0]
                noodle_free(role_out as int64)
            }
            return node
        }
        sql_parser_set_error(p, "SEC DROP: expected RLS|MASK")
        return node
    }

    // --- SEC LOGIN <name> PASS '<pw>' ---
    if sec_match(p, "login", 5) == 1 {
        node.int_val = SEC_OP_LOGIN
        let nm: *int64 = noodle_alloc(8)
        let nl: *int64 = noodle_alloc(8)
        if sec_expect_ident(p, "SEC LOGIN: expected user name", nm, nl) == 0 {
            noodle_free(nm as int64)
            noodle_free(nl as int64)
            return node
        }
        node.name = nm[0] as *int8
        node.name_len = nl[0]
        noodle_free(nm as int64)
        noodle_free(nl as int64)
        if sec_match(p, "pass", 4) == 0 {
            sql_parser_set_error(p, "SEC LOGIN: expected PASS")
            return node
        }
        let ptok: *SqlToken = sql_parser_peek(p)
        if ptok.token_type != TK_STRING {
            sql_parser_set_error(p, "SEC LOGIN: expected password string")
            return node
        }
        node.string_val = ptok.text
        node.string_val_len = ptok.text_len
        sql_parser_advance(p)
        return node
    }

    // --- SEC GRANT / REVOKE ---
    let is_grant: int64 = 0
    if sec_match(p, "grant", 5) == 1 { is_grant = 1 }
    if is_grant == 0 {
        if sec_match(p, "revoke", 6) == 1 { is_grant = 2 }
    }
    if is_grant != 0 {
        let perm: int64 = 0
        let tok: *SqlToken = sql_parser_peek(p)
        if tok.token_type == TK_KEYWORD && tok.keyword_id == KW_SELECT {
            sql_parser_advance(p)
            perm = 1
            if sql_parser_check_tt(p, TK_LPAREN) == 1 {
                sql_parser_advance(p)
                // intern: kolommen als linked list van sql_ast_alloc nodes
                // (right-chain). Let-op: géén pointer-typed loop-carried
                // variables (first/last) — NC codegen verliest die (crash).
                // Daarom: int64-array van node-pointers, na de loop linken.
                let col_arr: *int64 = ndb_arena_alloc(MAX_AST_CHILDREN * 8) as *int64
                let n_cols: int64 = 0
                let done: int64 = 0
                while done == 0 {
                    let ctok: *SqlToken = sql_parser_peek(p)
                    if ctok.token_type == TK_IDENTIFIER {
                        if n_cols < MAX_AST_CHILDREN {
                            let slot: *AstNode = sql_ast_alloc(AST_EXPR_STRING)
                            slot.name = ctok.text
                            slot.name_len = ctok.text_len
                            slot.right = null_ptr()
                            let dstp: *int64 = ndb_ptr_add_bytes(col_arr, n_cols * 8)
                            dstp[0] = slot as int64
                            n_cols = n_cols + 1
                        }
                        sql_parser_advance(p)
                        if sql_parser_match_tt(p, TK_COMMA) == 1 {
                            // volgende kolom
                        } else {
                            done = 1
                        }
                    } else {
                        done = 1
                    }
                }
                if sql_parser_match_tt(p, TK_RPAREN) == 0 {
                    sql_parser_set_error(p, "SEC GRANT SELECT(...): expected )")
                    return node
                }
                // chain linken: children[0] -> .right -> children[1] -> ...
                if n_cols > 0 {
                    let li: int64 = 1
                    while li < n_cols {
                        let prevp: *int64 = ndb_ptr_add_bytes(col_arr, (li - 1) * 8)
                        let curp: *int64 = ndb_ptr_add_bytes(col_arr, li * 8)
                        let prev_node: *AstNode = prevp[0] as *AstNode
                        let cur_node: *AstNode = curp[0] as *AstNode
                        prev_node.right = cur_node
                        li = li + 1
                    }
                    let headp: *int64 = ndb_ptr_add_bytes(col_arr, 0)
                    node.children = headp[0] as *AstNode
                }
                node.num_children = n_cols
            }
        } else {
            if tok.token_type == TK_KEYWORD && tok.keyword_id == KW_INSERT {
                sql_parser_advance(p)
                perm = 2
            }
            if perm == 0 {
                if tok.token_type == TK_KEYWORD && tok.keyword_id == KW_UPDATE {
                    sql_parser_advance(p)
                    perm = 4
                }
            }
            if perm == 0 {
                if tok.token_type == TK_KEYWORD && tok.keyword_id == KW_DELETE {
                    sql_parser_advance(p)
                    perm = 8
                }
            }
            if perm == 0 {
                if sec_match(p, "all", 3) == 1 { perm = 15 }
            }
        }
        if perm == 0 {
            sql_parser_set_error(p, "SEC GRANT/REVOKE: expected SELECT|INSERT|UPDATE|DELETE|ALL")
            return node
        }
        if sec_match(p, "on", 2) == 0 {
            sql_parser_set_error(p, "SEC GRANT/REVOKE: expected ON")
            return node
        }
        let tn: *int64 = noodle_alloc(8)
        let tl: *int64 = noodle_alloc(8)
        if sec_expect_ident(p, "SEC GRANT/REVOKE: expected table name", tn, tl) == 0 {
            noodle_free(tn as int64)
            noodle_free(tl as int64)
            return node
        }
        node.name = tn[0] as *int8
        node.name_len = tl[0]
        noodle_free(tn as int64)
        noodle_free(tl as int64)
        let got_to: int64 = sec_match(p, "to", 2)
        let got_from: int64 = 0
        if got_to == 0 {
            got_from = sec_match(p, "from", 4)
        }
        if got_to == 0 && got_from == 0 {
            sql_parser_set_error(p, "SEC GRANT/REVOKE: expected TO or FROM")
            return node
        }
        let un: *int64 = noodle_alloc(8)
        let ul: *int64 = noodle_alloc(8)
        if sec_expect_ident(p, "SEC GRANT/REVOKE: expected user name", un, ul) == 0 {
            noodle_free(un as int64)
            noodle_free(ul as int64)
            return node
        }
        node.string_val = un[0] as *int8
        node.string_val_len = ul[0]
        noodle_free(un as int64)
        noodle_free(ul as int64)
        if got_to == 1 {
            node.int_val = SEC_OP_GRANT
        } else {
            node.int_val = SEC_OP_REVOKE
        }
        node.op = perm
        return node
    }

    sql_parser_set_error(p, "SEC: expected CREATE|DROP|LOGIN|LOGOUT|WHOAMI|GRANT|REVOKE")
    return node
}

// ========================================
// TOP-LEVEL: Parse SQL statement
// ========================================


// intern: f64-bits -> percentage × 10000 (int64). Exact voor 2 decimalen:
// truncate naar 2 fractie-digits. real pct zoals 2.5 -> 25000. Negatief
// blijft negatief (executor-range-check 0..1000000 vangt 'm luid).
fn noo754_real_pct_x10000(bits: int64): int64 {
    let neg: int64 = 0
    let b: int64 = bits
    if b < 0 { neg = 1 }
    if neg == 1 { b = 0 - b }
    // f64-waarde herstellen via side-channels: int deel = f64_to_i64
    extern fn ndb_f64_to_i64(x: int64) -> int64
    let ipart: int64 = ndb_f64_to_i64(b)
    // fractie: v - ipart, dan ×100 en opnieuw truncaten
    extern fn ndb_i64_to_f64(v: int64) -> int64
    extern fn ndb_fsub(a: int64, b2: int64) -> int64
    extern fn ndb_fmul(a: int64, b2: int64) -> int64
    let f_ipart: int64 = ndb_i64_to_f64(ipart)
    let frac: int64 = ndb_fsub(b, f_ipart)
    let frac100: int64 = ndb_fmul(frac, ndb_i64_to_f64(100))
    let f2: int64 = ndb_f64_to_i64(frac100)
    let out: int64 = ipart * 10000 + f2 * 100
    if neg == 1 { return 0 - out }
    return out
}

// intern: EXPLAIN boolean-optie (COSTS/TIMING/SUMMARY [ON|OFF]) —
// zet pair bits op opts (shift): 1=ON (default bij bare vorm), 2=OFF.
// Fout-vorm (PG 42601-tekst): "costs requires a Boolean value".
fn noo892_bool_option(p: *SqlParser, opts: int64, shift: int64) -> int64 {
    sql_parser_advance(p)  // consume optie-woord
    let bt: *SqlToken = sql_parser_peek(p)
    if bt.token_type == TK_IDENTIFIER || bt.token_type == TK_KEYWORD {
        if bt.text_len == 2 && sql_iequals_str(bt.text, "on", 2) == 1 {
            sql_parser_advance(p)
            return (opts & noo892_mask(shift)) | (1 << shift)
        }
        if bt.text_len == 3 && sql_iequals_str(bt.text, "off", 3) == 1 {
            sql_parser_advance(p)
            return (opts & noo892_mask(shift)) | (2 << shift)
        }
        // niet ON/OFF en géén scheider -> onbekende waarde
        if bt.token_type != TK_COMMA && bt.token_type != TK_RPAREN {
            sql_parser_set_error(p, "EXPLAIN option requires a Boolean value")
            return opts
        }
    }
    return (opts & noo892_mask(shift)) | (1 << shift)
}

// intern: NUL-terminated literal naar buffer kopiëren (parser-lokaal —
// geen cross-module afhankelijkheid van executor-helpers).
fn noo892_append_lit(buf: *int8, pos: int64, src: *int8) -> int64 {
    let i: int64 = 0
    while src[i] != 0 && pos < 240 {
        buf[pos] = src[i]
        pos = pos + 1
        i = i + 1
    }
    return pos
}

// intern: clear-mask voor 2-bit pair op shift (61-bit veilig, geen -promotie)
fn noo892_mask(shift: int64) -> int64 {
    if shift >= 62 { return 9223372036854775807 }
    let m: int64 = 3
    let msh: int64 = m << shift
    return msh ^ 9223372036854775807
}

// intern: geextraheerde top-level WITH-bind-loop. Identieke body als
// de vroegere inline-lus in sql_parse_statement (r.~18590-18840); nu
// hergebruikbaar voor subquery-WITH (noo1105_subquery_with). Consumed
// bindingen t/m de laatste komma; laat het vervolg-token (SELECT/VALUES)
// staan voor de caller. Zet p.error bij parse-fouten.
fn no224_parse_bindings(p: *SqlParser) -> void {
    let cte_guard: int64 = 0
    let bind_ok: int64 = 1
    while bind_ok == 1 {
        cte_guard = cte_guard + 1
        if cte_guard > NO224_MAX_CTES + 1 {
            sql_parser_set_error(p, "too many CTEs (max 4)")
            return
        }
        let ntok: *SqlToken = sql_parser_peek(p)
        if noo906_tok_is_label(ntok, 0) == 0 {
            sql_parser_set_error(p, "expected CTE name after WITH")
            return
        }
        let cname: *int8 = ntok.text
        let clen: int64 = ntok.text_len
        sql_parser_advance(p)  // consume naam
        // Optionele kolomlijst m(id, kg) — wordt via item_alias op de
        // sub-projectie-items gezet (PG hernoemt de output-kolommen).
        let cdefs: *ColumnDef = ndb_arena_alloc(MAX_COL_DEFS * sizeof(ColumnDef)) as *ColumnDef
        let nccols: int64 = sql_parse_values_col_list(p, cdefs)
        if nccols < 0 {
            sql_parser_set_error(p, "expected ) after CTE column list")
            return
        }
        if sql_parser_match_kw(p, KW_AS) == 0 {
            sql_parser_set_error(p, "expected AS after CTE name")
            return
        }
        if sql_parser_match_tt(p, TK_LPAREN) == 0 {
            sql_parser_set_error(p, "expected ( after AS")
            return
        }
        // CTE-body: SELECT/VALUES/VALUES-rijen (gelijk aan derived-
        // table-bronnen); óók een genest WITH (recursief gebruik van
        // de zelfde binding-tabel).
        // intern: RECURSIVE pre-bind — registreer de binding vóór de
        // body-parse met recursive=1 en sub=NULL, zodat FROM <eigen naam>
        // in de arm direct als __ndbrec<slot> parset (p14 FROM-tak).
        let preslot645: int64 = 0 - 1
        if g_no1105_rec == 1 {
            preslot645 = no224_bind_pre(cname, clen)
            if preslot645 < 0 {
                sql_parser_set_error(p, "too many CTEs (max 4)")
                return
            }
        }
        let bpeek: *SqlToken = sql_parser_peek(p)
        if bpeek.keyword_id == KW_WITH {
            sql_parser_set_error(p, "nested WITH in CTE body is not supported")
            return
        }
        let cbody: *AstNode = null_ptr()
        if preslot645 >= 0 {
            g_no645_inrec = 1
        }
        // intern: ook GEHAAKTE body-start "((A) UNION (B))" —
        // sql620_parse_subquery delegeert naar noo719_parse_arm.
        let g761c: *SqlToken = sql_parser_peek(p)
        if sql_parser_check_kw(p, KW_SELECT) == 1 || g761c.token_type == TK_LPAREN {
            // intern: via sql620_parse_subquery — vangt ook
            // UNION/INTERSECT/EXCEPT in de CTE-body.
            cbody = sql620_parse_subquery(p)
        } else {
            if sql_parser_check_kw(p, KW_VALUES) {
                cbody = sql_parse_values_stmt(p)
                // intern: set-op-keten in de CTE-body (orakel PG18.1:
                // "WITH c(x) AS (VALUES (1) UNION SELECT 2)" -> 2 rijen).
                // De compound-top wordt de body; kolom-alias-toepassing
                // hieronder daalt via de intern-tak af naar de linker-
                // arm en zet col_defs op de VALUES-sub-node (intern-
                // aanvulling daar).
                let ct679c: *SqlToken = sql_parser_peek(p)
                if ct679c.token_type == TK_KEYWORD {
                    if ct679c.keyword_id == KW_UNION || ct679c.keyword_id == KW_INTERSECT || ct679c.keyword_id == KW_EXCEPT {
                        cbody = sql679_chain_setops(p, cbody)
                        if p.error != 0 { return }
                    }
                }
            }
        }
        g_no645_inrec = 0
        if p.error != 0 { return }
        if cbody == null_ptr() {
            sql_parser_set_error(p, "expected SELECT or VALUES in CTE body")
            return
        }
        if sql_parser_match_tt(p, TK_RPAREN) == 0 {
            sql_parser_set_error(p, "expected ) after CTE body")
            return
        }
        // Kolomlijst toepassen: hernoem de output-kolommen van de
        // body via item_alias (zelfde veld dat AS-alias gebruikt).
        // SELECT-body: children = projectie-items. VALUES-body
        // (AST_VALUES): children = expressies van rij 1 (kolommen).
        if nccols > 0 {
            let cdef_base: int64 = cdefs as int64
            let kids: *AstNode = cbody.children
            let nkids: int64 = cbody.num_children
            let ki: int64 = 0
            while ki < nkids {
                if ki < nccols {
                    let kd: *AstNode = ndb_ast_child_at(kids, ki)
                    let cdptr: int64 = ndb_ptr_add_bytes(cdef_base, ki * 72)
                    kd.item_alias = ndb_arr_get(cdptr as *int64, 0) as *int8
                    kd.item_alias_len = ndb_arr_get(cdptr as *int64, 1)
                }
                ki = ki + 1
            }
            // AST_VALUES-tak: geen children — hang kolomnamen op de
            // col_defs van de body-node zelf (AS t(n,c)-idioom, intern).
            if cbody.node_type == AST_VALUES {
                if cbody.num_col_defs == 0 {
                    cbody.col_defs = cdefs
                    cbody.num_col_defs = nccols
                }
            }
            // intern: compound body (AST_UNION, bv. "AS (SELECT ..
            // UNION ALL SELECT ..)") heeft zelf géén children — de
            // projectie-items leven op de LEFT-tak (PG: kolomnamen
            // van een compound komen van de linkertak). Hernoem dáár;
            // bij chaining is de left-tak zelf weer een compound —
            // loop door tot de eerste echte SELECT (recursie-diepte
            // is begrensd door de parse-diepte-guard).
            if cbody.node_type == AST_UNION {
                let lbody: *AstNode = cbody.left
                while lbody != null_ptr() && lbody.node_type == AST_UNION {
                    lbody = lbody.left
                }
                if lbody != null_ptr() {
                    let lkids: *AstNode = lbody.children
                    let lnkids: int64 = lbody.num_children
                    let lki: int64 = 0
                    while lki < lnkids {
                        if lki < nccols {
                            let lkd: *AstNode = ndb_ast_child_at(lkids, lki)
                            let lcdptr: int64 = ndb_ptr_add_bytes(cdef_base, lki * 72)
                            lkd.item_alias = ndb_arr_get(lcdptr as *int64, 0) as *int8
                            lkd.item_alias_len = ndb_arr_get(lcdptr as *int64, 1)
                        }
                        lki = lki + 1
                    }
                    // intern: compound met VALUES-linkerarm —
                    // ndb_exec_values leest col_defs, geen item_alias
                    // op expressies; zet de namen op de sub-node
                    // (zelfde idioom als de kale AST_VALUES-tak).
                    if lbody.node_type == AST_VALUES {
                        if lbody.num_col_defs == 0 {
                            lbody.col_defs = cdefs
                            lbody.num_col_defs = nccols
                        }
                    }
                }
            }
        }
        if preslot645 >= 0 {
            // pre-binding vullen met de body (idx 2); recursive-vlag
            // alleen houden als de body ook echt naar zichzelf verwijst
            let self_ref645: int64 = 0
            if sql_ast_refs_name(cbody, cname, clen) == 1 {
                self_ref645 = 1
            }
            // sub ALTIJD vullen (recursive én niet): outer FROM <cte>
            // resolved via idx2 naar de body — ndb220_materialize triggert
            // dan de fixpunt-haak op de __ndbrec-ref.
            let bbase645: int64 = g_no224_bindings + preslot645 * 40
            ndb_arr_set(bbase645 as *int64, 2, cbody as int64)
            if sql_ast_refs_name(cbody, cname, clen) == 0 {
                // geen recursie: vlag terugdraaien
                ndb_arr_set(bbase645 as *int64, 4, 0)
            }
        } else {
            // normale bind (niet-recursive pad). intern p22: DIRECT
            // no224_bind_rec — de thin wrapper no224_bind codegen't de
            // struct-ptr-param als call-arg met extra deref (arg = *_v_sub
            // = field-0 = node_type 100) -> slot 2 = 0x64 -> SEGV in de
            // executor (sub_ast=0x64). Zelfde klasse als de documenteerde
            // struct-ptr-param pitfall; directe call is de bewezen vorm
            // (p15 en eerder gebruikten no224_bind_rec voor alle binds).
            let self_ref645: int64 = 0
            if no224_bind_rec(cname, clen, cbody, 0) < 0 {
                sql_parser_set_error(p, "too many CTEs (max 4)")
                return
            }
        }
        if sql_parser_match_tt(p, TK_COMMA) == 0 {
            bind_ok = 0
        }
    }
}

fn sql_parse_statement(p: *SqlParser): *AstNode {
    // intern: named-window tabel + fixups per statement vers
    no654_reset()
    g_no654_nfix = 0
    let tok: *SqlToken = sql_parser_peek(p)

    if tok.token_type == TK_EOF {
        return null
    }

    // intern-b: gehaakte query als statement-start (D2-linkerarm; orakel
    // O04/O05/O06/O07/O14/O15/O19): "(SELECT .. [ORDER BY/LIMIT ..])
    // [UNION/INTERSECT/EXCEPT ..] [top-clauses]". Voorheen 42601 "expected
    // SQL keyword". Haakjes-scope blijft arm-scope (insert_mode=5-marker
    // in noo719_parse_arm); top-level keten/clauses via de bestaande
    // compound-straten (donor-lift + noo719_parse_top_clauses).
    if tok.token_type == TK_LPAREN {
        let arm719: *AstNode = noo719_parse_arm(p)
        if p.error != 0 { return arm719 }
        let nt719: *SqlToken = sql_parser_peek(p)
        if nt719.token_type == TK_KEYWORD {
            if nt719.keyword_id == KW_UNION || nt719.keyword_id == KW_INTERSECT || nt719.keyword_id == KW_EXCEPT {
                // intern-pariteit met de kale dispatch-tak: FOR-clause
                // links van een set-op = PG 42601
                if arm719.lock_mode != 0 {
                    no224_reset()
                    sql_parser_set_error(p, "syntax error at or near \"UNION\" (locking clause before set operation is not allowed)")
                    return arm719
                }
                if nt719.keyword_id == KW_UNION {
                    return sql_parse_compound_query(p, arm719, 1)
                }
                if nt719.keyword_id == KW_INTERSECT {
                    return sql_parse_compound_query(p, arm719, 2)
                }
                return sql_parse_compound_query(p, arm719, 3)
            }
        }
        // top-clauses ná de gehaakte arm (O15/O21/O22: "(A UNION B) ORDER BY
        // .. LIMIT .." — binnen de haakjes is de keten al intern gelift)
        if noo719_parse_top_clauses(p, arm719) == 1 { return arm719 }
        return arm719
    }

    if tok.token_type != TK_KEYWORD {
        sql_parser_set_error(p, "expected SQL keyword")
        return null
    }

    // intern: WITH [RECURSIVE] name [(col,...)] AS (sub) [, ...] <stmt>
    // Parse de bindingen vóór het eigenlijke statement; de SELECT-parse
    // hieronder resolved "FROM <cte>" / "JOIN <cte>" dan via no224_lookup.
    // WITH RECURSIVE wordt expliciet afgewezen (42601, PG-pariteit;
    // materialisatie-strategie ondersteunt geen fixpunt-semantiek).
    if tok.keyword_id == KW_WITH {
        sql_parser_advance(p)  // consume WITH
        let with_rec645: int64 = 0
        g_no645_inrec = 0
        if sql_parser_check_kw(p, KW_RECURSIVE) {
            with_rec645 = 1
            sql_parser_advance(p)  // consume RECURSIVE (intern)
        }
        // intern: active vóór de bind-loop — een latere CTE-body kan al
        // naar een eerder gebonden CTE verwijzen (WITH a AS (...),
        // b AS (SELECT .. FROM a) SELECT ...).
        g_no224_active = 1
        g_no1105_rec = with_rec645
        no224_parse_bindings(p)
        g_no1105_rec = 0
        if p.error != 0 {
            no224_reset()
            return null
        }
        g_no224_active = 1
        // Het eigenlijke statement volgt na de CTE-lijst.
        let stok: *SqlToken = sql_parser_peek(p)
        if stok.token_type != TK_KEYWORD {
            no224_reset()
            sql_parser_set_error(p, "expected SELECT/INSERT/UPDATE/DELETE after WITH")
            return null
        }
        if stok.keyword_id != KW_SELECT && stok.keyword_id != KW_VALUES {
            no224_reset()
            sql_parser_set_error(p, "WITH is only supported before SELECT/VALUES")
            return null
        }
        // Verder door de normale dispatch hieronder (SELECT/VALUES-tak).
        tok = stok
    }

    // intern: TABLE <naam> — PG-shorthand voor SELECT * FROM <naam>.
    // Hergebruikt de bewezen executor-paden: bouw een AST_SELECT met
    // star-projectie + from_table (CTE-lookup meegenomen; derived-table
    // pad raakt hier niet omdat TABLE alleen op benoemde bronnen werkt).
    // TABLE (SELECT...) / TABLE ONLY(...) bestaan in PG ook — ONLY en
    // '(' zijn hier geen geldige vervolg-tokens -> luid 42601.
    if tok.keyword_id == KW_TABLE {
        let ntok754: *SqlToken = sql_parser_peek_n(p, 1)
        if ntok754.token_type != TK_IDENTIFIER {
            sql_parser_set_error(p, "syntax error at or near \"TABLE\" (expected table name)")
            return null
        }
        sql_parser_advance(p)  // consume TABLE
        let node754: *AstNode = sql_ast_alloc(AST_SELECT)
        // star-projectie
        let cols754: *AstNode = ndb_arena_alloc(MAX_AST_CHILDREN * _AST_NODE_BYTES) as *AstNode
        let star754: *AstNode = sql_ast_alloc(AST_EXPR_STAR)
        ndb_ast_copy_to(cols754, 0, star754)
        node754.children = cols754
        node754.num_children = 1
        // FROM-doel: CTE-binding? dan derived-vorm (left = sub-AST)
        let ttok754: *SqlToken = sql_parser_peek(p)
        let cte754: int64 = no224_lookup(ttok754.text, ttok754.text_len)
        if cte754 >= 0 && g_no224_active == 1 {
            let bbase754: int64 = g_no224_bindings + cte754 * 40
            let csub754: *AstNode = ndb_arr_get(bbase754 as *int64, 2) as *AstNode
            no224_mark_used(cte754)
            node754.left = csub754
            node754.from_alias = ttok754.text
            node754.from_alias_len = ttok754.text_len
        } else {
            node754.from_table = ttok754.text
            node754.from_table_len = ttok754.text_len
        }
        sql_parser_advance(p)  // consume tabelnaam
        // optionele [AS] alias — PG: TABLE t AS u geldig
        if sql_parser_check_kw(p, KW_AS) {
            sql_parser_advance(p)
            let a754: *SqlToken = sql_parser_peek(p)
            if noo906_tok_is_label(a754, 1) == 0 {
                sql_parser_set_error(p, "syntax error at or near \"AS\" (expected alias)")
                return null
            }
            node754.from_alias = a754.text
            node754.from_alias_len = a754.text_len
            sql_parser_advance(p)
        }
        // intern r2: TABLE t [ORDER BY ...] [LIMIT n] — PG staat trailing
        // ORDER BY/LIMIT op TABLE toe (orakel PG18.1 16sep). Zelfde parse-
        // vorm als de SELECT-clausule (order_by-array + limit_val).
        if sql_parser_match_kw(p, KW_ORDER) {
            if sql_parser_match_kw(p, KW_BY) {
                let oi754: *OrderItem = ndb_arena_alloc(16 * sizeof(OrderItem)) as *OrderItem
                let on754: int64 = 0
                let oe754: *AstNode = sql_parse_expr(p)
                oi754[on754].expr = oe754
                oi754[on754].is_desc = 0
                oi754[on754].nulls_mode = 0
                if sql_parser_match_kw(p, KW_DESC) {
                    oi754[on754].is_desc = 1
                } else {
                    sql_parser_match_kw(p, KW_ASC)
                }
                let nm754: int64 = sql_parse_ob_nulls(p)
                if nm754 == 0 - 1 {
                    sql_parser_set_error(p, "expected FIRST or LAST after NULLS in ORDER BY")
                    return null
                }
                oi754[on754].nulls_mode = nm754
                on754 = on754 + 1
                while sql_parser_match_tt(p, TK_COMMA) {
                    if on754 >= 16 { break }
                    let oe754b: *AstNode = sql_parse_expr(p)
                    oi754[on754].expr = oe754b
                    oi754[on754].is_desc = 0
                    oi754[on754].nulls_mode = 0
                    if sql_parser_match_kw(p, KW_DESC) {
                        oi754[on754].is_desc = 1
                    } else {
                        sql_parser_match_kw(p, KW_ASC)
                    }
                    let nm754b: int64 = sql_parse_ob_nulls(p)
                    if nm754b == 0 - 1 {
                        sql_parser_set_error(p, "expected FIRST or LAST after NULLS in ORDER BY")
                        return null
                    }
                    oi754[on754].nulls_mode = nm754b
                    on754 = on754 + 1
                }
                node754.order_by = oi754
                node754.num_order_by = on754
            }
        }
        if sql_parser_check_kw(p, KW_LIMIT) {
            sql_parser_advance(p)
            let l754: *SqlToken = sql_parser_peek(p)
            if l754.token_type == TK_INTEGER {
                node754.limit_val = l754.int_val
                node754.has_limit = 1
                sql_parser_advance(p)
            } else {
                sql_parser_set_error(p, "syntax error at or near \"LIMIT\" (expected integer)")
                return null
            }
        }
        return node754
    }

    if tok.keyword_id == KW_SELECT {
        let sel: *AstNode = sql_parse_select(p)
        // internB: Check for UNION/INTERSECT/EXCEPT
        let next_tok: *SqlToken = sql_parser_peek(p)
        // intern: FOR-clause links van een set-op = PG 42601 (orakel:
        // "syntax error at or near \"UNION\""). Alléén wanneer er daad-
        // werkelijk een set-op volgt — kale FOR-SELECT is legaal.
        if next_tok.token_type == TK_KEYWORD && sel.lock_mode != 0 {
            if next_tok.keyword_id == KW_UNION || next_tok.keyword_id == KW_INTERSECT || next_tok.keyword_id == KW_EXCEPT {
                no224_reset()
                sql_parser_set_error(p, "syntax error at or near \"UNION\" (locking clause before set operation is not allowed)")
                return sel
            }
        }
        // intern: clauses-vóór-set-op = PG 42601 (O13); haakjes-armen
        // (insert_mode=5) zijn legaal (O24) — guard checkt dat zelf.
        if next_tok.token_type == TK_KEYWORD {
            if next_tok.keyword_id == KW_UNION || next_tok.keyword_id == KW_INTERSECT || next_tok.keyword_id == KW_EXCEPT {
                if noo719_arm_guard(p, sel) == 1 {
                    no224_reset()
                    return sel
                }
            }
        }
        if next_tok.token_type == TK_KEYWORD && next_tok.keyword_id == KW_UNION {
            return sql_parse_compound_query(p, sel, 1)  // 1 = UNION
        }
        if next_tok.token_type == TK_KEYWORD && next_tok.keyword_id == KW_INTERSECT {
            return sql_parse_compound_query(p, sel, 2)  // 2 = INTERSECT
        }
        if next_tok.token_type == TK_KEYWORD && next_tok.keyword_id == KW_EXCEPT {
            return sql_parse_compound_query(p, sel, 3)  // 3 = EXCEPT
        }
        return sel
    }
    // intern: bare VALUES-statement — VALUES (1,'a'),(2,'b') als query.
    if tok.keyword_id == KW_VALUES {
        let v679: *AstNode = sql_parse_values_stmt(p)
        // intern: VALUES als set-op-lid (orakel PG18.1: "VALUES (1) UNION
        // SELECT 1" -> [(1,)]). De arm-guards zijn no-ops op AST_VALUES;
        // trailing ORDER BY/LIMIT wordt door de compound-lift naar de
        // top getild (orakel: "... UNION SELECT 2 ORDER BY 1 DESC" -> [2,1]).
        let nt679d: *SqlToken = sql_parser_peek(p)
        if p.error == 0 {
            if nt679d.token_type == TK_KEYWORD {
                if nt679d.keyword_id == KW_UNION || nt679d.keyword_id == KW_INTERSECT || nt679d.keyword_id == KW_EXCEPT {
                    v679 = sql679_chain_setops(p, v679)
                }
            }
        }
        return v679
    }
    if tok.keyword_id == KW_INSERT {
        return sql_parse_insert(p)
    }
    if tok.keyword_id == KW_UPDATE {
        return sql_parse_update(p)
    }
    if tok.keyword_id == KW_DELETE {
        return sql_parse_delete(p)
    }
    // intern: REFRESH MATERIALIZED VIEW — top-level verb (KW_REFRESH).
    if tok.keyword_id == KW_REFRESH {
        return sql817_parse_refresh(p)
    }
    if tok.keyword_id == KW_CREATE {
        // Peek ahead: CREATE TABLE vs CREATE INDEX vs CREATE UNIQUE INDEX vs CREATE VIEW
        let next_tok: *SqlToken = sql_parser_peek_n(p, 1)
        if next_tok.keyword_id == KW_INDEX {
            return sql_parse_create_index(p, 0)
        }
        if next_tok.keyword_id == KW_UNIQUE {
            let next2: *SqlToken = sql_parser_peek_n(p, 2)
            if next2.keyword_id == KW_INDEX {
                return sql_parse_create_index(p, 1)
            }
        }
        if next_tok.keyword_id == KW_VIEW {  // intern: CREATE VIEW
            return sql_parse_create_view(p)
        }
        // intern: CREATE MATERIALIZED VIEW — peek op tekst (MATERIALIZED
        // bewust géén keyword, intern-les).
        if ndb817_tok_ieq(next_tok, "materialized", 12) == 1 {
            return sql817_parse_create_matview(p)
        }
        if next_tok.keyword_id == KW_TRIGGER {  // intern: CREATE TRIGGER
            return sql_parse_create_trigger(p)
        }
        // intern: CREATE TYPE <naam> AS ENUM (...) — user-defined enum.
        // KW_TYPE lexes ook als identifier-tak; peek op tekst "type" is
        // dus NIET nodig — de lexer geeft KW_TYPE (id 92). Voor de
        // dispatch checken we het keyword; de LABELS zelf staan in de
        // tokenizer-arena en de executor registreert ze in de C-registry
        // (ndb842_*). Parse hergebruikt de CREATE TABLE-hulplijnen.
        if next_tok.keyword_id == KW_TYPE {
            return sql842_parse_create_enum(p)
        }
        return sql_parse_create_table(p)
    }
    if tok.keyword_id == KW_DROP {
        // Check: DROP VIEW vs DROP TABLE vs DROP INDEX
        let next_tok: *SqlToken = sql_parser_peek_n(p, 1)
        if next_tok.keyword_id == KW_VIEW {  // intern: DROP VIEW
            return sql_parse_drop_view(p)
        }
        // intern: DROP MATERIALIZED VIEW — peek op tekst.
        if ndb817_tok_ieq(next_tok, "materialized", 12) == 1 {
            return sql817_parse_drop_matview(p)
        }
        if next_tok.keyword_id == KW_TRIGGER {  // intern: DROP TRIGGER
            return sql_parse_drop_trigger(p)
        }
        if next_tok.keyword_id == KW_INDEX {  // intern: DROP INDEX
            return sql_parse_drop_index(p)
        }
        // intern: DROP TYPE [IF EXISTS] naam — enum-registry-unregister.
        if next_tok.keyword_id == KW_TYPE {
            return sql977_parse_drop_type(p)
        }
        return sql_parse_drop_table(p)
    }
    // intern: ALTER TABLE
    if tok.keyword_id == KW_ALTER {
        return sql_parse_alter_table(p)
    }
    if tok.keyword_id == KW_PRAGMA {
        return sql_parse_pragma(p)
    }
    // intern: SEC <...> — security statements
    if tok.keyword_id == KW_SEC {
        return sql_parse_sec(p)
    }
    // intern: DISCARD ALL — session-state reset. NDB is embedded: er is
    // geen session-state te verliezen; PG-pariteit = leeg resultaat + OK.
    if tok.keyword_id == KW_DISCARD {
        sql_parser_advance(p)  // consume DISCARD
        // optioneel ALL / PLANS / SEQUENCES — consumeer stil
        let d654: *SqlToken = sql_parser_peek(p)
        if d654.token_type == TK_KEYWORD || d654.token_type == TK_IDENTIFIER {
            sql_parser_advance(p)
        }
        return sql_ast_alloc(AST_DISCARD)
    }
    // intern: LISTEN <kanaal> — zonder async-delivery infra is een lege
    // ack voldoende (psql meldt "LISTEN" zelf).
    if tok.keyword_id == KW_LISTEN {
        sql_parser_advance(p)  // consume LISTEN
        let l654: *SqlToken = sql_parser_peek(p)
        if l654.token_type != TK_IDENTIFIER {
            sql_parser_set_error(p, "intern: expected channel name after LISTEN")
            return null
        }
        let lnam: *int8 = l654.text
        let llen: int64 = l654.text_len
        sql_parser_advance(p)
        let lnode: *AstNode = sql_ast_alloc(AST_LISTEN)
        lnode.name = lnam
        lnode.name_len = llen
        return lnode
    }
    if tok.keyword_id == KW_BEGIN {
        return sql_parse_begin(p)
    }
    if tok.keyword_id == KW_COMMIT {
        return sql_parse_commit(p)
    }
    if tok.keyword_id == KW_ROLLBACK {
        // intern: ROLLBACK TO [SAVEPOINT] <naam> — sub-transaction undo.
        // PG-pariteit: rollback-to wist de savepoint zelf ook (hij is
        // vernietigd na gebruik); plain ROLLBACK eindigt de hele txn.
        let nxt: *SqlToken = sql_parser_peek_n(p, 1)
        if nxt.token_type == TK_KEYWORD && nxt.keyword_id == KW_TO {
            sql_parser_advance(p)  // consume ROLLBACK
            sql_parser_advance(p)  // consume TO
            let sp_tok: *SqlToken = sql_parser_peek(p)
            if sp_tok.token_type == TK_KEYWORD && sp_tok.keyword_id == KW_SAVEPOINT {
                sql_parser_advance(p)  // consume optionele SAVEPOINT
            }
            return sql_parse_savepoint(p, 1)  // naam-token staat klaar
        }
        return sql_parse_rollback(p)
    }
    // intern: SAVEPOINT <naam>
    if tok.keyword_id == KW_SAVEPOINT {
        return sql_parse_savepoint(p, 0)
    }
    // intern: RELEASE [SAVEPOINT] <naam>
    if tok.keyword_id == KW_RELEASE {
        return sql_parse_release(p)
    }
    // intern: NOTIFY <kanaal> [, payload] — fire-and-forget zonder
    // delivery-infra: lege ack (PG geeft ook geen rijen terug).
    if tok.keyword_id == KW_NOTIFY {
        sql_parser_advance(p)  // consume NOTIFY
        let ntok654: *SqlToken = sql_parser_peek(p)
        if ntok654.token_type != TK_IDENTIFIER {
            sql_parser_set_error(p, "intern: expected channel name after NOTIFY")
            return null
        }
        let nnam: *int8 = ntok654.text
        let nlen: int64 = ntok654.text_len
        sql_parser_advance(p)
        // optioneel ", payload-string"
        if sql_parser_match_tt(p, TK_COMMA) == 1 {
            let pt654: *SqlToken = sql_parser_peek(p)
            if pt654.token_type == TK_STRING {
                sql_parser_advance(p)
            }
        }
        let nnode: *AstNode = sql_ast_alloc(AST_NOTIFY)
        nnode.name = nnam
        nnode.name_len = nlen
        return nnode
    }

    // intern: EXPLAIN <statement>
    // intern JIT-5: EXPLAIN ANALYZE <statement> — voert uit + timing/JIT-info
    // intern: EXPLAIN [ ( option [, ...] ) ] [ ANALYZE ] [ VERBOSE ] stmt
    // (PG-grammar). De haakjes-optielijst (FORMAT/VERBOSE/COSTS/TIMING/
    // SUMMARY) en bare VERBOSE waren onbekend → 42601 "EXPLAIN: expected
    // statement". int_val = analyze-vlag (+ bit31 = optielijst gezien);
    // de semantische optie-vlaggen leven in tsamp_seed (vrij veld op
    // AST_EXPLAIN): bit0-1 format (1=TEXT, 2=JSON), bit2-3 verbose,
    // bit4-5 costs, bit6-7 timing, bit8-9 summary. Per pair: 0=niet
    // gezien, 1=ON, 2=OFF. bool-vormen zonder waarde = ON (PG).
    if tok.keyword_id == KW_EXPLAIN {
        sql_parser_advance(p)  // consume EXPLAIN
        let analyze: int64 = 0
        let opts892: int64 = 0
        let seen_paren892: int64 = 0
        // intern: haakjes-optielijst ( FORMAT JSON, COSTS OFF, ... )
        let opt892_tok: *SqlToken = sql_parser_peek(p)
        if opt892_tok.token_type == TK_LPAREN {
            seen_paren892 = 1
            sql_parser_advance(p)  // consume '('
            let scanning892: int64 = 1
            while scanning892 == 1 {
                let ot: *SqlToken = sql_parser_peek(p)
                if ot.token_type != TK_IDENTIFIER && ot.token_type != TK_KEYWORD {
                    sql_parser_set_error(p, "EXPLAIN option expected")
                    return null_ptr()
                }
                // FORMAT <waarde>
                if ot.text_len == 6 && sql_iequals_str(ot.text, "format", 6) == 1 {
                    sql_parser_advance(p)  // FORMAT
                    let ft: *SqlToken = sql_parser_peek(p)
                    if ft.token_type != TK_IDENTIFIER && ft.token_type != TK_KEYWORD {
                        sql_parser_set_error(p, "format requires a parameter")
                        return null_ptr()
                    }
                    if ft.text_len == 4 && sql_iequals_str(ft.text, "json", 4) == 1 {
                        opts892 = (opts892 & 0xFFFFFFFFFFFFFFFC) | 2
                        sql_parser_advance(p)
                    } else if ft.text_len == 4 && sql_iequals_str(ft.text, "text", 4) == 1 {
                        opts892 = (opts892 & 0xFFFFFFFFFFFFFFFC) | 1
                        sql_parser_advance(p)
                    } else {
                        // PG 22023: unrecognized value for EXPLAIN option
                        // "format": "bogus" — wire classificeert op prefix.
                        // Quotes als byte 34: geen \"-escapes in NC-literals.
                        let msg892f: *int8 = noodle_alloc(96) as *int8
                        let m892f: int64 = 0
                        m892f = noo892_append_lit(msg892f, m892f, "unrecognized value for EXPLAIN option ")
                        msg892f[m892f] = 34; m892f = m892f + 1
                        m892f = noo892_append_lit(msg892f, m892f, "format")
                        msg892f[m892f] = 34; m892f = m892f + 1
                        msg892f[m892f] = 0
                        sql_parser_set_error(p, msg892f)
                        return null_ptr()
                    }
                } else if ot.text_len == 5 && sql_iequals_str(ot.text, "costs", 5) == 1 {
                    opts892 = noo892_bool_option(p, opts892, 4)
                    if p.error != 0 { return null_ptr() }
                } else if ot.text_len == 7 && sql_iequals_str(ot.text, "verbose", 7) == 1 {
                    sql_parser_advance(p)  // VERBOSE binnen lijst = boolean zonder waarde
                    opts892 = (opts892 & 0xFFFFFFFFFFFFFFF3) | 4
                } else if ot.text_len == 6 && sql_iequals_str(ot.text, "timing", 6) == 1 {
                    opts892 = noo892_bool_option(p, opts892, 6)
                    if p.error != 0 { return null_ptr() }
                } else if ot.text_len == 7 && sql_iequals_str(ot.text, "summary", 7) == 1 {
                    opts892 = noo892_bool_option(p, opts892, 8)
                    if p.error != 0 { return null_ptr() }
                } else if ot.text_len == 7 && sql_iequals_str(ot.text, "analyze", 7) == 1 {
                    // ANALYZE binnen de lijst = boolean-optie (PG: legal,
                    // bv. EXPLAIN (ANALYZE, COSTS OFF)). bare = ON.
                    sql_parser_advance(p)  // consume ANALYZE
                    let abt892: *SqlToken = sql_parser_peek(p)
                    if abt892.text_len == 3 && sql_iequals_str(abt892.text, "off", 3) == 1 {
                        sql_parser_advance(p)  // OFF = niet uitvoeren
                    } else {
                        analyze = 1
                        if abt892.text_len == 2 && sql_iequals_str(abt892.text, "on", 2) == 1 {
                            sql_parser_advance(p)  // expliciete ON
                        }
                    }
                } else {
                    sql_parser_set_error(p, "EXPLAIN option expected")
                    return null_ptr()
                }
                // komma = volgende optie; ')' = einde
                if sql_parser_check_tt(p, TK_COMMA) == 1 {
                    sql_parser_advance(p)
                } else if sql_parser_check_tt(p, TK_RPAREN) == 1 {
                    sql_parser_advance(p)
                    scanning892 = 0
                } else {
                    sql_parser_set_error(p, "EXPLAIN: expected , or ) in option list")
                    return null_ptr()
                }
            }
        }
        let nxt: *SqlToken = sql_parser_peek(p)
        if nxt != null_ptr() {
            if nxt.keyword_id == KW_ANALYZE {
                // PG-grammar: ANALYZe is alléén vóór de optielijst legaal
                if seen_paren892 == 1 {
                    sql_parser_set_error(p, "EXPLAIN: ANALYZE not allowed after option list")
                    return null_ptr()
                }
                analyze = 1
                sql_parser_advance(p)  // consume ANALYZE
            }
        }
        // bare VERBOSE na ANALYZE/optielijst (PG: 1x, boolean zonder waarde)
        let vt892: *SqlToken = sql_parser_peek(p)
        if vt892.token_type == TK_IDENTIFIER || vt892.token_type == TK_KEYWORD {
            if vt892.text_len == 7 && sql_iequals_str(vt892.text, "verbose", 7) == 1 {
                sql_parser_advance(p)  // consume VERBOSE
                opts892 = (opts892 & 0xFFFFFFFFFFFFFFF3) | 4
            }
        }
        let inner: *AstNode = sql_parse_statement(p)
        if inner == null_ptr() {
            sql_parser_set_error(p, "EXPLAIN: expected statement")
            return null_ptr()
        }
        // Wrap inner statement in an EXPLAIN node
        let node: *AstNode = sql_ast_alloc(AST_EXPLAIN)
        node.left = inner
        node.int_val = analyze   // 1 = ANALYZE modus; +bit31 = optielijst gezien
        if seen_paren892 == 1 {
            node.int_val = analyze + 2147483648
        }
        node.tsamp_seed = opts892  // intern optie-vlaggen (vrij veld)
        return node
    }

    sql_parser_set_error(p, "unknown SQL statement type")
    return null
}

// ========================================
// PARSE: BEGIN [TRANSACTION]
// ========================================

fn sql_parse_begin(p: *SqlParser): *AstNode {
    sql_parser_advance(p)  // consume BEGIN
    // Optional: TRANSACTION keyword
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_KEYWORD {
        if tok.keyword_id == KW_TRANSACTION {
            sql_parser_advance(p)  // consume TRANSACTION
        }
    }
    return sql_ast_alloc(AST_BEGIN)
}

// ========================================
// PARSE: COMMIT [TRANSACTION]
// ========================================

fn sql_parse_commit(p: *SqlParser): *AstNode {
    sql_parser_advance(p)  // consume COMMIT
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_KEYWORD {
        if tok.keyword_id == KW_TRANSACTION {
            sql_parser_advance(p)
        }
    }
    return sql_ast_alloc(AST_COMMIT)
}

// ========================================
// PARSE: ROLLBACK [TRANSACTION]
// ========================================

fn sql_parse_rollback(p: *SqlParser): *AstNode {
    sql_parser_advance(p)  // consume ROLLBACK
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_KEYWORD {
        if tok.keyword_id == KW_TRANSACTION {
            sql_parser_advance(p)  // consume TRANSACTION
        }
    }
    return sql_ast_alloc(AST_ROLLBACK)
}

// ========================================
// intern: PARSE: SAVEPOINT <naam>
// RELEASE [SAVEPOINT] <naam>
//
// ROLLBACK TO [SAVEPOINT] <naam> wordt hier niet afgehandeld — de
// ROLLBACK-tak hierboven negeert trailing tokens bewust niet, dus die
// vorm wordt apart in sql_parse_statement herkend (peek op TO) en naar
// sql_parse_savepoint gedirigeerd met int_val=1 (rollback-to-modus).
// ========================================

fn sql_parse_savepoint(p: *SqlParser, rollback_to: int64) -> *AstNode {
    // rollback_to: 0 = SAVEPOINT <naam>, 1 = ROLLBACK TO [SAVEPOINT] <naam>
    if rollback_to == 0 {
        sql_parser_advance(p)  // consume SAVEPOINT
    }
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type != TK_IDENTIFIER {
        sql_parser_set_error(p, "expected savepoint name")
        return null
    }
    let node: *AstNode = sql_ast_alloc(AST_SAVEPOINT)
    // Naam eigenaar maken (string_dup_len-kopie): de token-text leunt op de
    // input-buffer van deze parse-aanroep; de savepoint-stack leeft langer.
    node.name = string_dup_len(tok.text, tok.text_len)
    node.name_len = tok.text_len
    node.int_val = rollback_to  // 1 = ROLLBACK TO-vorm
    sql_parser_advance(p)  // consume naam
    return node
}

fn sql_parse_release(p: *SqlParser): *AstNode {
    sql_parser_advance(p)  // consume RELEASE
    let tok: *SqlToken = sql_parser_peek(p)
    if tok.token_type == TK_KEYWORD {
        if tok.keyword_id == KW_SAVEPOINT {
            sql_parser_advance(p)  // consume optionele SAVEPOINT
        }
    }
    let tok2: *SqlToken = sql_parser_peek(p)
    if tok2.token_type != TK_IDENTIFIER {
        sql_parser_set_error(p, "expected savepoint name")
        return null
    }
    let node: *AstNode = sql_ast_alloc(AST_RELEASE)
    node.name = string_dup_len(tok2.text, tok2.text_len)
    node.name_len = tok2.text_len
    sql_parser_advance(p)  // consume naam
    return node
}

// ========================================
// PUBLIC API: Parse SQL text -> AST
// ========================================

// Returns a heap-allocated AstNode, or null on error.
// Sets error_out to true on parse failure.
// Static reusable token buffer — avoids 8KB malloc per parse
let _parse_tokens: *SqlToken = null
// intern: huidige capaciteit van _parse_tokens (groeit in verdubbelingen)
let _parse_tokens_cap: int64 = 0

// intern: laatste parse-fout-message (global; parser heeft geen out-param
// voor messages). Pointert naar een string-literal (static) of de arena —
// literals zijn altijd geldig; arena-strings alleen binnen de scope. Callers
// lezen hem direct na de failed parse, vóór pop_free.
let _ndb_last_parse_error_msg: *int8 = "no error"

// intern: getter voor executor/api — specifieke parse-fout i.p.v. generiek
// "SQL parse error", zodat pg_wire 54001 kan classificeren.
pub fn ndb_last_parse_error(): *int8 {
    return _ndb_last_parse_error_msg
}

pub fn ndb_sql_parse(sql: *int8, sql_len: int64, error_out: *int64) -> *AstNode {
    // intern: géén arena-beheer hier — de caller bepaalt de levensduur
    // (ndb_execute: push/pop rond parse+exec; api prepare: push/pop-capture).
    // Geneste parses (view-expansie tijdens exec) bumpen mee in de actieve
    // scope, dus nesting is vanzelf veilig.

    // Reuse static token buffer (allocated once, intern: grows on demand)
    let tokens: *SqlToken = _parse_tokens
    if tokens == null_ptr() {
        tokens = noodle_alloc(MAX_TOKENS * sizeof(SqlToken)) as *SqlToken
        _parse_tokens = tokens
        _parse_tokens_cap = MAX_TOKENS
    }
    let num_tokens: int64 = sql_tokenize_capped(sql, sql_len, tokens, _parse_tokens_cap)

    // intern: -2 = misvormde numerieke literal (radix/separatoren) —
    // PG-pariteit: harde parse-error met de junk-tekst, nooit stil
    // doorparsen. -2 deelt geen naamruimte met het intern-groeipad (-1).
    if num_tokens == -2 {
        _ndb_last_parse_error_msg = _ndb860_junk_msg
        error_out[0] = 1
        return null_ptr()
    }

    // intern: -1 = SQL past niet in de buffer: groei (verdubbel) en her-
    // tokenize tot hij past, of faal expliciet boven de harde limiet.
    // Oude gedrag: stille truncatie op 128 tokens — multi-row INSERTs >~64
    // AST-nodes voerden een PARTIËLE laatste tuple in en zwegen (t5x12 -> 11
    // rijen, testserver endpoint-bewijs).
    if num_tokens < 0 {
        // groeischatting: 1 token per 2 chars is ruim voldoende (kleinste
        // token = 1 char + minstens 1 separator/whitespace)
        let want: int64 = sql_len
        if want < _parse_tokens_cap * 2 {
            want = _parse_tokens_cap * 2
        }
        if want > NDB_MAX_TOKENS_HARD {
            want = NDB_MAX_TOKENS_HARD
        }
        if want <= _parse_tokens_cap {
            // harde limiet bereikt — expliciete error, nooit stil verlies
            error_out[0] = 1
            return null_ptr()
        }
        let grown: *SqlToken = noodle_alloc(want * sizeof(SqlToken)) as *SqlToken
        _parse_tokens = grown
        _parse_tokens_cap = want
        tokens = grown
        let num_tokens2: int64 = sql_tokenize_capped(sql, sql_len, tokens, _parse_tokens_cap)
        if num_tokens2 < 0 {
            if _parse_tokens_cap >= NDB_MAX_TOKENS_HARD {
                // echt te groot — expliciete error
                error_out[0] = 1
                return null_ptr()
            }
            // nog steeds krap (veel 1-char tokens): groei opnieuw vanaf dubbele
            let want2: int64 = _parse_tokens_cap * 2
            if want2 > NDB_MAX_TOKENS_HARD { want2 = NDB_MAX_TOKENS_HARD }
            let grown2: *SqlToken = noodle_alloc(want2 * sizeof(SqlToken)) as *SqlToken
            _parse_tokens = grown2
            _parse_tokens_cap = want2
            tokens = grown2
            let num_tokens3: int64 = sql_tokenize_capped(sql, sql_len, tokens, _parse_tokens_cap)
            if num_tokens3 < 0 {
                error_out[0] = 1
                return null_ptr()
            }
            _parse_tokens_used = num_tokens3
        } else {
            _parse_tokens_used = num_tokens2
        }
    } else {
        _parse_tokens_used = num_tokens
    }
    // intern: effectieve token-count na evt. groei
    let eff_tokens: int64 = _parse_tokens_used

    if eff_tokens <= 1 {
        error_out[0] = 1
        return null_ptr()
    }

    // Parse
    let parser: *SqlParser = ndb_arena_alloc(sizeof(SqlParser)) as *SqlParser
    sql_parser_init_inplace(parser, tokens, eff_tokens)
    _ndb_last_parse_error_msg = "no error"   // intern: reset vóór parse
    // intern: bindingen van een vorig statement weghalen (globals leven
    // over statements heen; arena-AST's kunnen hergebruikt zijn —
    // intern-les: geen stale pointers tussen statements laten hangen).
    no224_reset()
    let ast: *AstNode = sql_parse_statement(parser)

    if parser.error != 0 {
        error_out[0] = 1
        // intern: bindings ook bij parse-faal opruimen (errors mogen
        // geen CTE-scope laten lekken naar het volgende statement).
        no224_reset()
        // intern: message is al gezet via _ndb_last_parse_error_msg
        return null
    }

    // intern: trailing-token check. Vóór deze fix werden tokens die na het
    // statement bleven liggen STIL getolereerd — bijv.
    //   SELECT id FROM moves WHERE gross_kg > 20000 AS x LIMIT 1
    // liet `AS x LIMIT 1` liggen: geen error (PG geeft 42601 "syntax error
    // at or near \"AS\"") én de LIMIT-clausule viel stil weg (ongelimiteerd
    // resultaat). Zelfde "parser te mild"-klasse als intern/intern.
    // Regel: na het statement is alleen nog een trailing ';' (of niets)
    // geaccepteerd. De pg-wire server splitst zelf op ';' buiten quotes,
    // dus hier is het puur client-gemak (psql/dbx sturen vaak ";").
    // Eén trailing ';' mag; een tweede niet (PG: "unrecognized token" / 42601).
    let tc: *SqlToken = sql_parser_peek(parser)
    if tc.token_type == TK_SEMICOLON {
        sql_parser_advance(parser)
    }
    let tc2: *SqlToken = sql_parser_peek(parser)
    if tc2.token_type != TK_EOF {
        // intern: PG-pariteit — render het echte trailing token
        // (SELECT E'a' E'b' -> at or near "E'b'"; vaste tekst was een
        // eigen uitvindsel zonder PG-equivalent).
        extern fn ndb865_token_msg(tok_ptr: int64, tok_len: int64) -> *int8
        extern fn ndb865_token_msg_esrc(e_ptr: int64) -> *int8
        // intern (a): punctuatie-tokens hebben text_len=0 (lexer
        // r2946) — kale render gaf `at or near ""` (lege melding,
        // onbruikbaar). Fallback op het canonieke symbool via de
        // C-helper (PG 18-pariteit: at or near "(").
        if tc2.text_len == 0 {
            extern fn ndb1235_punct_msg(ttype: int64) -> *int8
            let pm1235: *int8 = ndb1235_punct_msg(tc2.token_type)
            if pm1235 != null_ptr() {
                sql_parser_set_error(parser, pm1235)
                error_out[0] = 1
                no224_reset()
                return null
            }
        }
        if tc2.token_type == TK_STRING && tc2.keyword_id == KW_ESC_LITERAL_865 {
            sql_parser_set_error(parser, ndb865_token_msg_esrc(tc2.int_val))
        } else {
            sql_parser_set_error(parser, ndb865_token_msg(tc2.text as int64, tc2.text_len))
        }
        error_out[0] = 1
        no224_reset()
        return null
    }

    error_out[0] = 0
    // intern: succesvolle parse — bindingen opruimen. De sub-AST's zijn
    // gekoppeld in de outer-AST (ast.left/right), de naamtabel zelf heeft
    // geen functie meer na de parse.
    no224_reset()
    return ast
}
// intern: token-count scratch global (NC heeft geen block-scoped let-door-
// gave uit if-branches naar functie-einde in dit patroon nodig gehad; dit
// houdt de count leesbaar tussen groei-paden en normaal pad)
let _parse_tokens_used: int64 = 0

// Debug: tokenize and return num_tokens
fn ndb_debug_tokenize(sql: *int8, sql_len: int64) -> int64 {
    // intern: 1024-tokens debug-budget; -1 bij krappe SQL (was: stil 128-cap)
    let tokens: *SqlToken = noodle_alloc(1024 * sizeof(SqlToken)) as *SqlToken
    let num_tokens: int64 = sql_tokenize_capped(sql, sql_len, tokens, 1024)
    noodle_free(tokens as int64)
    return num_tokens
}

// Debug: full parse, return -1 on success, error code otherwise
fn ndb_debug_parse(sql: *int8, sql_len: int64) -> int64 {
    ndb_arena_push()
    // intern: zelfde budget als ndb_debug_tokenize; 150 = te lang
    let tokens: *SqlToken = noodle_alloc(1024 * sizeof(SqlToken)) as *SqlToken
    let num_tokens: int64 = sql_tokenize_capped(sql, sql_len, tokens, 1024)
    if num_tokens < 0 {
        noodle_free(tokens as int64)
        ndb_arena_pop_free()
        return 150
    }
    if num_tokens <= 1 {
        noodle_free(tokens as int64)
        ndb_arena_pop_free()
        return 100 + num_tokens
    }

    let parser: *SqlParser = ndb_arena_alloc(sizeof(SqlParser)) as *SqlParser
    sql_parser_init_inplace(parser, tokens, num_tokens)
    let ast: *AstNode = sql_parse_statement(parser)

    // intern: zelfde trailing-token check als ndb_sql_parse — debug-parse
    // moet dezelfde uitspraak doen als de productie-parse, anders maskert
    // de debug-helft precies de defecten die we zoeken.
    let dtc: *SqlToken = sql_parser_peek(parser)
    if dtc.token_type == TK_SEMICOLON {
        sql_parser_advance(parser)
    }
    let dtc2: *SqlToken = sql_parser_peek(parser)
    if dtc2.token_type != TK_EOF {
        sql_parser_set_error(parser, "syntax error at or near trailing token after statement")
    }

    noodle_free(tokens as int64)
    if parser.error != 0 {
        ndb_arena_pop_free()
        return 200
    }
    ndb_arena_pop_free()
    if ast == null_ptr() { return 300 }
    return -1
}

// Debug: parse SQL and return num_order_by of top-level node
fn ndb_debug_num_order_by(sql: *int8, sql_len: int64) -> int64 {
    let pe: *int64 = noodle_alloc(8)
    pe[0] = 0
    ndb_arena_push()
    let ast: *AstNode = ndb_sql_parse(sql, sql_len, pe)
    let pe_val: int64 = pe[0]
    noodle_free(pe as int64)
    // intern: waarde uitlezen vóór pop_free (AST leeft in de arena)
    let nob: int64 = -200
    if pe_val != 0 {
        nob = -100
    } else {
        if ast != null_ptr() {
            nob = ast.num_order_by
        }
    }
    ndb_arena_pop_free()
    return nob
}
