// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* nc_json.c — Recursive-descent JSON parser/serializer for NoodleCore FFI.
 *
 * Implements nc_json.h API. All handles are int64_t (pointers cast to int64).
 * 0 = null/error. Non-zero = valid handle.
 *
 * Design:
 *   - Single-pass recursive descent parser
 *   - Arena allocator: one big malloc, bump-allocate nodes
 *   - Objects: linked list of key-value pairs (simple, cache-friendly for small objects)
 *   - Arrays: contiguous node** buffer
 *   - Strings: strdup'd into arena
 *
 * Usage from NC (via FFI):
 *   int64_t h = nc_json_parse("{\"name\":\"test\",\"count\":42}");
 *   const char *name = nc_json_get_str(h, "name");   // "test"
 *   int64_t count    = nc_json_get_int(h, "count");   // 42
 *   nc_json_free(h);
 *
 * License: MIT (NoodleCore)
 */

#include "nc_json.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <ctype.h>

/* ─── Node Types ──────────────────────────────────────────────────────────── */

typedef enum {
    NCJ_NULL = 0,
    NCJ_BOOL,
    NCJ_INT,
    NCJ_FLOAT,
    NCJ_STRING,
    NCJ_ARRAY,
    NCJ_OBJECT
} NcJsonType;

typedef struct NcJsonNode NcJsonNode;

struct NcJsonNode {
    NcJsonType type;
    union {
        int64_t  bval;      /* NCJ_BOOL: 0 or 1 */
        int64_t  ival;      /* NCJ_INT */
        double   fval;      /* NCJ_FLOAT */
        char    *sval;      /* NCJ_STRING (owned) */
        struct {
            NcJsonNode **items;
            int64_t count;
        } arr;              /* NCJ_ARRAY */
        struct {
            char **keys;          /* key strings (owned) */
            NcJsonNode **vals;
            int64_t count;
        } obj;              /* NCJ_OBJECT */
    };
};

/* ─── Arena Allocator (chunked — no realloc, pointers never invalidate) ───── */

#define ARENA_CHUNK_SIZE 4096

typedef struct ArenaChunk {
    char  *base;           /* base pointer of this chunk */
    size_t used;           /* bytes used in this chunk */
    size_t size;           /* total capacity of this chunk */
    struct ArenaChunk *next;
} ArenaChunk;

typedef struct {
    ArenaChunk *head;      /* first chunk (oldest) */
    ArenaChunk *tail;      /* current chunk being filled */
} Arena;

static void *arena_alloc(Arena *a, size_t sz) {
    /* Align to 8 bytes */
    sz = (sz + 7) & ~(size_t)7;

    /* If request is bigger than default chunk, give it its own chunk */
    size_t chunk_cap = (sz > ARENA_CHUNK_SIZE) ? sz : ARENA_CHUNK_SIZE;

    /* Try current tail chunk */
    if (a->tail && a->tail->used + sz <= a->tail->size) {
        void *ptr = a->tail->base + a->tail->used;
        a->tail->used += sz;
        return ptr;
    }

    /* Allocate a new chunk */
    ArenaChunk *c = malloc(sizeof(ArenaChunk));
    if (!c) return NULL;
    c->base = malloc(chunk_cap);
    if (!c->base) { free(c); return NULL; }
    c->used = 0;
    c->size = chunk_cap;
    c->next = NULL;

    /* Link into list */
    if (!a->head) {
        a->head = c;
        a->tail = c;
    } else {
        a->tail->next = c;
        a->tail = c;
    }

    void *ptr = c->base + c->used;
    c->used += sz;
    return ptr;
}

static char *arena_strdup(Arena *a, const char *s, size_t len) {
    char *dst = arena_alloc(a, len + 1);
    if (!dst) return NULL;
    memcpy(dst, s, len);
    dst[len] = '\0';
    return dst;
}

static void arena_free_all(Arena *a) {
    ArenaChunk *c = a->head;
    while (c) {
        ArenaChunk *next = c->next;
        free(c->base);
        free(c);
        c = next;
    }
    a->head = NULL;
    a->tail = NULL;
}

/* ─── Tree wrapper (returned as handle) ───────────────────────────────────── */

typedef struct {
    Arena arena;        /* owns all node memory. base is freeable. */
    NcJsonNode *root;   /* root node */
} JsonTree;

/* ─── Parser State ────────────────────────────────────────────────────────── */

typedef struct {
    const char *json;      /* input string */
    size_t       pos;      /* current position */
    size_t       len;      /* input length */
    Arena        arena;    /* node/string arena */
    char         error[256];
} Parser;

static NcJsonNode *parse_value(Parser *p);

/* ─── Parser Helpers ──────────────────────────────────────────────────────── */

static void skip_ws(Parser *p) {
    while (p->pos < p->len) {
        char c = p->json[p->pos];
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r')
            p->pos++;
        else
            break;
    }
}

static NcJsonNode *new_node(Parser *p, NcJsonType type) {
    NcJsonNode *n = arena_alloc(&p->arena, sizeof(NcJsonNode));
    if (!n) return NULL;
    memset(n, 0, sizeof(NcJsonNode));
    n->type = type;
    return n;
}

/* Parse string starting at p->pos (which should be on opening quote).
 * Returns arena-allocated string, or NULL on error. */
static char *parse_string_raw(Parser *p) {
    if (p->pos >= p->len || p->json[p->pos] != '"') {
        snprintf(p->error, sizeof(p->error), "Expected '\"' at pos %zu", p->pos);
        return NULL;
    }
    p->pos++; /* skip opening quote */

    /* First pass: compute decoded length */
    size_t start = p->pos;
    size_t decoded_len = 0;
    while (p->pos < p->len && p->json[p->pos] != '"') {
        if (p->json[p->pos] == '\\') {
            p->pos++;
            if (p->pos >= p->len) break;
            /* escape sequence — decoded char is 1 byte (except \uXXXX = 1-4 bytes) */
            switch (p->json[p->pos]) {
                case 'u': decoded_len += 4; p->pos += 4; break; /* \uXXXX → up to 4 UTF-8 bytes */
                default:  decoded_len += 1; break;
            }
            p->pos++;
        } else {
            decoded_len++;
            p->pos++;
        }
    }
    if (p->pos >= p->len || p->json[p->pos] != '"') {
        snprintf(p->error, sizeof(p->error), "Unterminated string starting at %zu", start);
        return NULL;
    }

    /* Allocate and decode */
    char *result = arena_alloc(&p->arena, decoded_len + 1);
    if (!result) return NULL;

    size_t out = 0;
    size_t in = start;
    while (in < p->pos) {
        if (p->json[in] == '\\') {
            in++;
            switch (p->json[in]) {
                case '"':  result[out++] = '"'; break;
                case '\\': result[out++] = '\\'; break;
                case '/':  result[out++] = '/'; break;
                case 'n':  result[out++] = '\n'; break;
                case 't':  result[out++] = '\t'; break;
                case 'r':  result[out++] = '\r'; break;
                case 'b':  result[out++] = '\b'; break;
                case 'f':  result[out++] = '\f'; break;
                case 'u': {
                    /* Simple \uXXXX → UTF-8. For now, just take low byte. */
                    /* Full UTF-8 encoding: */
                    unsigned int cp = 0;
                    for (int i = 0; i < 4 && in + 1 < p->len; i++) {
                        in++;
                        char hc = p->json[in];
                        cp <<= 4;
                        if (hc >= '0' && hc <= '9') cp |= hc - '0';
                        else if (hc >= 'a' && hc <= 'f') cp |= hc - 'a' + 10;
                        else if (hc >= 'A' && hc <= 'F') cp |= hc - 'A' + 10;
                    }
                    if (cp < 0x80) {
                        result[out++] = (char)cp;
                    } else if (cp < 0x800) {
                        result[out++] = (char)(0xC0 | (cp >> 6));
                        result[out++] = (char)(0x80 | (cp & 0x3F));
                    } else {
                        result[out++] = (char)(0xE0 | (cp >> 12));
                        result[out++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                        result[out++] = (char)(0x80 | (cp & 0x3F));
                    }
                    break;
                }
                default: result[out++] = p->json[in]; break;
            }
            in++;
        } else {
            result[out++] = p->json[in++];
        }
    }
    result[out] = '\0';

    p->pos++; /* skip closing quote */
    return result;
}

static NcJsonNode *parse_object(Parser *p) {
    p->pos++; /* skip '{' */
    skip_ws(p);

    NcJsonNode *node = new_node(p, NCJ_OBJECT);
    if (!node) return NULL;

    /* Dynamic arrays for keys/values */
    int64_t cap = 4;
    node->obj.keys = arena_alloc(&p->arena, cap * sizeof(char*));
    node->obj.vals = arena_alloc(&p->arena, cap * sizeof(NcJsonNode*));
    node->obj.count = 0;

    if (p->pos < p->len && p->json[p->pos] == '}') {
        p->pos++;
        return node; /* empty object */
    }

    while (1) {
        skip_ws(p);
        char *key = parse_string_raw(p);
        if (!key) return NULL;

        skip_ws(p);
        if (p->pos >= p->len || p->json[p->pos] != ':') {
            snprintf(p->error, sizeof(p->error), "Expected ':' after key at pos %zu", p->pos);
            return NULL;
        }
        p->pos++; /* skip ':' */
        skip_ws(p);

        NcJsonNode *val = parse_value(p);
        if (!val) return NULL;

        /* Grow if needed */
        if (node->obj.count >= cap) {
            cap *= 2;
            /* Re-allocate in arena (old memory is wasted but arena is transient) */
            char **new_keys = arena_alloc(&p->arena, cap * sizeof(char*));
            NcJsonNode **new_vals = arena_alloc(&p->arena, cap * sizeof(NcJsonNode*));
            memcpy(new_keys, node->obj.keys, node->obj.count * sizeof(char*));
            memcpy(new_vals, node->obj.vals, node->obj.count * sizeof(NcJsonNode*));
            node->obj.keys = new_keys;
            node->obj.vals = new_vals;
        }

        node->obj.keys[node->obj.count] = key;
        node->obj.vals[node->obj.count] = val;
        node->obj.count++;

        skip_ws(p);
        if (p->pos >= p->len) {
            snprintf(p->error, sizeof(p->error), "Unterminated object");
            return NULL;
        }
        if (p->json[p->pos] == ',') {
            p->pos++;
            continue;
        }
        if (p->json[p->pos] == '}') {
            p->pos++;
            break;
        }
        snprintf(p->error, sizeof(p->error), "Expected ',' or '}' at pos %zu", p->pos);
        return NULL;
    }

    return node;
}

static NcJsonNode *parse_array(Parser *p) {
    p->pos++; /* skip '[' */
    skip_ws(p);

    NcJsonNode *node = new_node(p, NCJ_ARRAY);
    if (!node) return NULL;

    int64_t cap = 4;
    node->arr.items = arena_alloc(&p->arena, cap * sizeof(NcJsonNode*));
    node->arr.count = 0;

    if (p->pos < p->len && p->json[p->pos] == ']') {
        p->pos++;
        return node; /* empty array */
    }

    while (1) {
        skip_ws(p);
        NcJsonNode *item = parse_value(p);
        if (!item) return NULL;

        if (node->arr.count >= cap) {
            cap *= 2;
            NcJsonNode **new_items = arena_alloc(&p->arena, cap * sizeof(NcJsonNode*));
            memcpy(new_items, node->arr.items, node->arr.count * sizeof(NcJsonNode*));
            node->arr.items = new_items;
        }
        node->arr.items[node->arr.count++] = item;

        skip_ws(p);
        if (p->pos >= p->len) {
            snprintf(p->error, sizeof(p->error), "Unterminated array");
            return NULL;
        }
        if (p->json[p->pos] == ',') {
            p->pos++;
            continue;
        }
        if (p->json[p->pos] == ']') {
            p->pos++;
            break;
        }
        snprintf(p->error, sizeof(p->error), "Expected ',' or ']' at pos %zu", p->pos);
        return NULL;
    }

    return node;
}

static NcJsonNode *parse_number(Parser *p) {
    size_t start = p->pos;
    int is_float = 0;

    if (p->pos < p->len && p->json[p->pos] == '-') p->pos++;

    while (p->pos < p->len) {
        char c = p->json[p->pos];
        if (c >= '0' && c <= '9') { p->pos++; continue; }
        if (c == '.' || c == 'e' || c == 'E' || c == '+' || c == '-') {
            is_float = 1;
            p->pos++;
            continue;
        }
        break;
    }

    size_t slen = p->pos - start;
    char *buf = arena_alloc(&p->arena, slen + 1);
    memcpy(buf, p->json + start, slen);
    buf[slen] = '\0';

    NcJsonNode *node = new_node(p, is_float ? NCJ_FLOAT : NCJ_INT);
    if (!node) return NULL;

    if (is_float) {
        node->fval = strtod(buf, NULL);
    } else {
        node->ival = strtoll(buf, NULL, 10);
    }

    return node;
}

static NcJsonNode *parse_literal(Parser *p) {
    if (p->pos + 4 <= p->len && strncmp(p->json + p->pos, "true", 4) == 0) {
        p->pos += 4;
        NcJsonNode *n = new_node(p, NCJ_BOOL);
        if (n) n->bval = 1;
        return n;
    }
    if (p->pos + 5 <= p->len && strncmp(p->json + p->pos, "false", 5) == 0) {
        p->pos += 5;
        NcJsonNode *n = new_node(p, NCJ_BOOL);
        if (n) n->bval = 0;
        return n;
    }
    if (p->pos + 4 <= p->len && strncmp(p->json + p->pos, "null", 4) == 0) {
        p->pos += 4;
        return new_node(p, NCJ_NULL);
    }
    snprintf(p->error, sizeof(p->error), "Unexpected character '%c' at pos %zu",
             p->pos < p->len ? p->json[p->pos] : '?', p->pos);
    return NULL;
}

static NcJsonNode *parse_value(Parser *p) {
    skip_ws(p);
    if (p->pos >= p->len) {
        snprintf(p->error, sizeof(p->error), "Unexpected end of input");
        return NULL;
    }
    char c = p->json[p->pos];
    switch (c) {
        case '{': return parse_object(p);
        case '[': return parse_array(p);
        case '"': {
            NcJsonNode *n = new_node(p, NCJ_STRING);
            if (!n) return NULL;
            n->sval = parse_string_raw(p);
            return n->sval ? n : NULL;
        }
        case '-':
        case '0': case '1': case '2': case '3': case '4':
        case '5': case '6': case '7': case '8': case '9':
            return parse_number(p);
        default:
            return parse_literal(p);
    }
}

/* ─── Public API: Parser ──────────────────────────────────────────────────── */

int64_t nc_json_parse(const char *json_str) {
    if (!json_str) return 0;

    Parser *p = calloc(1, sizeof(Parser));
    if (!p) return 0;

    p->json = json_str;
    p->len = strlen(json_str);
    /* Arena is zero-initialized by calloc (head=NULL, tail=NULL).
     * arena_alloc will create chunks on demand. */

    NcJsonNode *root = parse_value(p);
    if (!root) {
        arena_free_all(&p->arena);
        free(p);
        return 0;
    }

    /* Keep the Parser alive (it owns the arena + all nodes).
     * nc_json_free will free it. */
    /* Store parser pointer in the node tree so we can free it later.
     * Trick: return a pointer to a wrapper that holds both. */
    /* Actually simpler: just cast node pointer to int64_t.
     * The arena is owned by the Parser, so we need to store it.
     * We store it as a hidden header before the node. */

    /* Allocate a JsonTree in the arena to hold ownership of all memory */
    JsonTree *tree = arena_alloc(&p->arena, sizeof(JsonTree));
    tree->arena = p->arena;     /* copy arena state (base pointer!) */
    tree->root = root;

    /* Free the Parser struct but NOT the arena (it's now in tree) */
    free(p);

    return (int64_t)tree;
}

/* Helper: validate handle and get tree */
static JsonTree *get_tree(int64_t handle) {
    if (handle == 0) return NULL;
    return (JsonTree *)handle;
}

/* Helper: find key in object. Supports dot notation: "config.port" traverses
 * nested objects. */
static NcJsonNode *obj_find(NcJsonNode *obj, const char *key) {
    if (!obj) return NULL;

    /* Check for dot notation */
    const char *dot = strchr(key, '.');
    NcJsonNode *current = obj;

    while (dot) {
        /* Extract segment before dot */
        size_t seg_len = dot - key;
        char seg[256];
        if (seg_len >= sizeof(seg)) seg_len = sizeof(seg) - 1;
        memcpy(seg, key, seg_len);
        seg[seg_len] = '\0';

        if (!current || current->type != NCJ_OBJECT) return NULL;
        NcJsonNode *found = NULL;
        for (int64_t i = 0; i < current->obj.count; i++) {
            if (strcmp(current->obj.keys[i], seg) == 0) {
                found = current->obj.vals[i];
                break;
            }
        }
        current = found;
        if (!current) return NULL;

        key = dot + 1;
        dot = strchr(key, '.');
    }

    /* Final key segment */
    if (!current || current->type != NCJ_OBJECT) return NULL;
    for (int64_t i = 0; i < current->obj.count; i++) {
        if (strcmp(current->obj.keys[i], key) == 0)
            return current->obj.vals[i];
    }
    return NULL;
}

const char *nc_json_get_str(int64_t handle, const char *key) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return NULL;
    NcJsonNode *n = obj_find(tree->root, key);
    if (!n || n->type != NCJ_STRING) return NULL;
    return n->sval;
}

int64_t nc_json_get_int(int64_t handle, const char *key) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return 0;
    NcJsonNode *n = obj_find(tree->root, key);
    if (!n) return 0;
    if (n->type == NCJ_INT) return n->ival;
    if (n->type == NCJ_FLOAT) return (int64_t)n->fval;
    if (n->type == NCJ_BOOL) return n->bval;
    return 0;
}

int64_t nc_json_get_bool(int64_t handle, const char *key) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return 0;
    NcJsonNode *n = obj_find(tree->root, key);
    if (!n || n->type != NCJ_BOOL) return 0;
    return n->bval;
}

int64_t nc_json_arr_len(int64_t handle, const char *key) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return 0;
    NcJsonNode *n = obj_find(tree->root, key);
    if (!n || n->type != NCJ_ARRAY) return 0;
    return n->arr.count;
}

const char *nc_json_arr_str(int64_t handle, const char *key, int64_t idx) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return NULL;
    NcJsonNode *n = obj_find(tree->root, key);
    if (!n || n->type != NCJ_ARRAY) return NULL;
    if (idx < 0 || idx >= n->arr.count) return NULL;
    NcJsonNode *item = n->arr.items[idx];
    if (!item || item->type != NCJ_STRING) return NULL;
    return item->sval;
}

int64_t nc_json_get_obj(int64_t handle, const char *key) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return 0;
    NcJsonNode *n = obj_find(tree->root, key);
    if (!n) return 0;
    /* Return the node pointer directly as a handle for nested access.
     * But our API expects JsonTree handles...
     * For nested objects, we create a fake JsonTree wrapper. */
    /* Actually, let's return the node directly. We'll need accessor
     * functions that work on nodes too. */
    return (int64_t)n;
}

int64_t nc_json_arr_obj(int64_t handle, const char *key, int64_t idx) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return 0;
    NcJsonNode *n = obj_find(tree->root, key);
    if (!n || n->type != NCJ_ARRAY) return 0;
    if (idx < 0 || idx >= n->arr.count) return 0;
    return (int64_t)n->arr.items[idx];
}

void nc_json_free(int64_t handle) {
    JsonTree *tree = get_tree(handle);
    if (!tree) return;
    /* tree itself is inside the arena, so copy arena state to a local
     * before freeing (freeing chunks will invalidate the tree pointer) */
    Arena local = tree->arena;
    arena_free_all(&local);
}

/* ─── Serializer ──────────────────────────────────────────────────────────── */

typedef struct {
    char  *buf;
    size_t len;
    size_t cap;
} StringBuilder;

static void sb_ensure(StringBuilder *sb, size_t extra) {
    if (sb->len + extra > sb->cap) {
        sb->cap = (sb->cap + extra) * 2;
        if (sb->cap < 64) sb->cap = 64;
        sb->buf = realloc(sb->buf, sb->cap);
    }
}

static void sb_append(StringBuilder *sb, const char *s, size_t len) {
    sb_ensure(sb, len + 1);
    memcpy(sb->buf + sb->len, s, len);
    sb->len += len;
    sb->buf[sb->len] = '\0';
}

static void sb_append_str(StringBuilder *sb, const char *s) {
    sb_append(sb, s, strlen(s));
}

static void sb_append_char(StringBuilder *sb, char c) {
    sb_ensure(sb, 2);
    sb->buf[sb->len++] = c;
    sb->buf[sb->len] = '\0';
}

/* Escape a string for JSON output */
static void sb_append_escaped(StringBuilder *sb, const char *s) {
    sb_append_char(sb, '"');
    for (const char *p = s; *p; p++) {
        switch (*p) {
            case '"':  sb_append_str(sb, "\\\""); break;
            case '\\': sb_append_str(sb, "\\\\"); break;
            case '\n': sb_append_str(sb, "\\n"); break;
            case '\t': sb_append_str(sb, "\\t"); break;
            case '\r': sb_append_str(sb, "\\r"); break;
            case '\b': sb_append_str(sb, "\\b"); break;
            case '\f': sb_append_str(sb, "\\f"); break;
            default:
                if ((unsigned char)*p < 0x20) {
                    char hex[8];
                    snprintf(hex, sizeof(hex), "\\u%04x", (unsigned char)*p);
                    sb_append_str(sb, hex);
                } else {
                    sb_append_char(sb, *p);
                }
        }
    }
    sb_append_char(sb, '"');
}

/* Recursively serialize a node */
static void serialize_node(StringBuilder *sb, NcJsonNode *n) {
    if (!n) { sb_append_str(sb, "null"); return; }

    switch (n->type) {
        case NCJ_NULL:
            sb_append_str(sb, "null");
            break;
        case NCJ_BOOL:
            sb_append_str(sb, n->bval ? "true" : "false");
            break;
        case NCJ_INT: {
            char tmp[32];
            snprintf(tmp, sizeof(tmp), "%lld", (long long)n->ival);
            sb_append_str(sb, tmp);
            break;
        }
        case NCJ_FLOAT: {
            char tmp[32];
            snprintf(tmp, sizeof(tmp), "%g", n->fval);
            sb_append_str(sb, tmp);
            break;
        }
        case NCJ_STRING:
            sb_append_escaped(sb, n->sval ? n->sval : "");
            break;
        case NCJ_ARRAY:
            sb_append_char(sb, '[');
            for (int64_t i = 0; i < n->arr.count; i++) {
                if (i > 0) sb_append_char(sb, ',');
                serialize_node(sb, n->arr.items[i]);
            }
            sb_append_char(sb, ']');
            break;
        case NCJ_OBJECT:
            sb_append_char(sb, '{');
            for (int64_t i = 0; i < n->obj.count; i++) {
                if (i > 0) sb_append_char(sb, ',');
                sb_append_escaped(sb, n->obj.keys[i]);
                sb_append_char(sb, ':');
                serialize_node(sb, n->obj.vals[i]);
            }
            sb_append_char(sb, '}');
            break;
    }
}

/* ─── Public API: Serializer ──────────────────────────────────────────────── */

/* Builder state for incremental serialization */
typedef struct {
    StringBuilder sb;
    int64_t field_count;
    int      is_array;   /* 0 = object, 1 = array */
} NcJsonBuilder;

int64_t nc_json_begin(void) {
    NcJsonBuilder *b = calloc(1, sizeof(NcJsonBuilder));
    if (!b) return 0;
    b->field_count = 0;
    b->is_array = 0;
    return (int64_t)b;
}

void nc_json_add_str(int64_t builder, const char *key, const char *val) {
    NcJsonBuilder *b = (NcJsonBuilder *)builder;
    if (!b) return;
    if (b->field_count > 0) sb_append_char(&b->sb, ',');
    sb_append_escaped(&b->sb, key);
    sb_append_char(&b->sb, ':');
    sb_append_escaped(&b->sb, val ? val : "");
    b->field_count++;
}

void nc_json_add_int(int64_t builder, const char *key, int64_t val) {
    NcJsonBuilder *b = (NcJsonBuilder *)builder;
    if (!b) return;
    if (b->field_count > 0) sb_append_char(&b->sb, ',');
    sb_append_escaped(&b->sb, key);
    sb_append_char(&b->sb, ':');
    char tmp[32];
    snprintf(tmp, sizeof(tmp), "%lld", (long long)val);
    sb_append_str(&b->sb, tmp);
    b->field_count++;
}

void nc_json_add_bool(int64_t builder, const char *key, int64_t val) {
    NcJsonBuilder *b = (NcJsonBuilder *)builder;
    if (!b) return;
    if (b->field_count > 0) sb_append_char(&b->sb, ',');
    sb_append_escaped(&b->sb, key);
    sb_append_char(&b->sb, ':');
    sb_append_str(&b->sb, val ? "true" : "false");
    b->field_count++;
}

const char *nc_json_end(int64_t builder) {
    NcJsonBuilder *b = (NcJsonBuilder *)builder;
    if (!b) return NULL;

    /* Wrap in { } */
    StringBuilder result = {0};
    sb_append_char(&result, '{');
    sb_append(&result, b->sb.buf ? b->sb.buf : "", b->sb.len);
    sb_append_char(&result, '}');

    /* Free builder (but keep result string — caller must NOT free it,
     * it's a leaked string. In NC, strings returned from FFI are read-only
     * and expected to persist for the program lifetime or until next call.
     * For proper cleanup, the caller should copy the result.) */

    /* Actually, return a malloc'd copy that persists */
    char *final = malloc(result.len + 1);
    memcpy(final, result.buf, result.len + 1);

    free(b->sb.buf);
    free(b);
    free(result.buf);

    return final;
}
