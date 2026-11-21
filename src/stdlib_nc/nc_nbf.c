// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/* nc_nbf.c — NoodleDB Binary Format implementation (v2: tree-based serializer).
 *
 * Build pattern:
 *   int64_t b = nbf_begin();
 *   int64_t o = nbf_begin_object();
 *   nbf_object_add(o, "name", nbf_make_str("test"));
 *   nbf_object_add(o, "count", nbf_make_int(42));
 *   nbf_set_root(b, o);
 *   int64_t sz; const uint8_t *buf = nbf_end(b, &sz);
 *
 * Read pattern (zero-copy — no allocation, no parsing):
 *   int64_t r = nbf_open(mmap'd_data, size);
 *   const char *name = nbf_obj_get_str(r, "name");
 *   int64_t count = nbf_obj_get_int(r, "count");
 *   nbf_close(r);
 *
 * On-disk layout per value:
 *   scalar:  [tag] [payload]
 *   string:  [tag] [u32 len] [bytes...]
 *   array:   [tag] [u32 count] [u32[count] child_offsets] [children...]
 *   object:  [tag] [u32 count] [u32[count*2] key_off,val_off pairs] [keys+children...]
 *
 * All offsets are absolute (from file byte 0). The offset table sits
 * immediately after count, so the reader finds it at value_offset + 5.
 */

#include "nc_nbf.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

/* ─── Little-endian helpers ──────────────────────────────────────────────── */

static void write_u32(uint8_t *buf, uint32_t val) {
    buf[0] = val & 0xFF;
    buf[1] = (val >> 8) & 0xFF;
    buf[2] = (val >> 16) & 0xFF;
    buf[3] = (val >> 24) & 0xFF;
}

static uint32_t read_u32(const uint8_t *buf) {
    return (uint32_t)buf[0] | ((uint32_t)buf[1] << 8) |
           ((uint32_t)buf[2] << 16) | ((uint32_t)buf[3] << 24);
}

static void write_u64(uint8_t *buf, uint64_t val) {
    for (int i = 0; i < 8; i++)
        buf[i] = (val >> (i * 8)) & 0xFF;
}

static uint64_t read_u64(const uint8_t *buf) {
    uint64_t v = 0;
    for (int i = 0; i < 8; i++)
        v |= (uint64_t)buf[i] << (i * 8);
    return v;
}

static void write_f64(uint8_t *buf, double val) {
    uint64_t bits; memcpy(&bits, &val, 8); write_u64(buf, bits);
}

static double read_f64(const uint8_t *buf) {
    uint64_t bits = read_u64(buf); double val; memcpy(&val, &bits, 8);
    return val;
}

/* ─── In-memory node tree (builder phase) ─────────────────────────────────── */

typedef struct NbfNode {
    uint8_t type;
    union {
        int64_t ival;             /* NBF_INT64 */
        double  fval;            /* NBF_FLOAT */
        struct { uint8_t *data; uint32_t len; } str;  /* NBF_STRING / NBF_BINARY */
        struct {
            struct NbfNode **items;
            int64_t count;
        } arr;                    /* NBF_ARRAY */
        struct {
            char **keys;          /* owned strings */
            struct NbfNode **vals;
            int64_t count;
            int64_t cap;
        } obj;                    /* NBF_OBJECT */
    };
} NbfNode;

static NbfNode *new_node(uint8_t type) {
    NbfNode *n = calloc(1, sizeof(NbfNode));
    if (n) n->type = type;
    return n;
}

/* ─── Global builder state ────────────────────────────────────────────────── */

static NbfNode *g_root_node = NULL;

int64_t nbf_begin(void) {
    g_root_node = NULL;
    return 1;  /* non-zero = valid builder */
}

int64_t nbf_make_null(void) {
    return (int64_t)new_node(NBF_NULL);
}

int64_t nbf_make_bool(int64_t val) {
    return (int64_t)new_node(val ? NBF_TRUE : NBF_FALSE);
}

int64_t nbf_make_int(int64_t val) {
    NbfNode *n = new_node(NBF_INT64);
    if (n) n->ival = val;
    return (int64_t)n;
}

int64_t nbf_make_float(double val) {
    NbfNode *n = new_node(NBF_FLOAT);
    if (n) n->fval = val;
    return (int64_t)n;
}

int64_t nbf_make_str(const char *val) {
    NbfNode *n = new_node(NBF_STRING);
    if (!n) return 0;
    uint32_t len = val ? (uint32_t)strlen(val) : 0;
    n->str.len = len;
    n->str.data = malloc(len + 1);
    if (val) memcpy(n->str.data, val, len);
    n->str.data[len] = '\0';
    return (int64_t)n;
}

int64_t nbf_make_binary(const uint8_t *data, int64_t len) {
    NbfNode *n = new_node(NBF_BINARY);
    if (!n) return 0;
    n->str.len = (uint32_t)len;
    n->str.data = malloc(len ? len : 1);
    if (data && len > 0) memcpy(n->str.data, data, len);
    return (int64_t)n;
}

int64_t nbf_begin_object(void) {
    return (int64_t)new_node(NBF_OBJECT);
}

int64_t nbf_begin_array(void) {
    NbfNode *n = new_node(NBF_ARRAY);
    return (int64_t)n;
}

void nbf_object_add(int64_t obj, const char *key, int64_t val_handle) {
    NbfNode *n = (NbfNode *)obj;
    if (!n || n->type != NBF_OBJECT) return;

    if (n->obj.count >= n->obj.cap) {
        n->obj.cap = n->obj.cap ? n->obj.cap * 2 : 8;
        n->obj.keys = realloc(n->obj.keys, n->obj.cap * sizeof(char*));
        n->obj.vals = realloc(n->obj.vals, n->obj.cap * sizeof(NbfNode*));
    }
    n->obj.keys[n->obj.count] = strdup(key ? key : "");
    n->obj.vals[n->obj.count] = (NbfNode *)val_handle;
    n->obj.count++;
}

void nbf_array_add(int64_t arr, int64_t val_handle) {
    NbfNode *n = (NbfNode *)arr;
    if (!n || n->type != NBF_ARRAY) return;

    /* Grow items array */
    int64_t cap = 1;
    while (cap <= n->arr.count) cap *= 2;
    if (n->arr.count == 0) {
        n->arr.items = malloc(cap * sizeof(NbfNode*));
    } else if (n->arr.count >= cap / 2) {
        n->arr.items = realloc(n->arr.items, cap * sizeof(NbfNode*));
    }
    n->arr.items[n->arr.count++] = (NbfNode *)val_handle;
}

void nbf_set_root(int64_t builder, int64_t val_handle) {
    g_root_node = (NbfNode *)val_handle;
}

/* ─── Byte buffer (serialization phase) ───────────────────────────────────── */

typedef struct {
    uint8_t *data;
    int64_t  size;
    int64_t  cap;
} Buf;

static void buf_grow(Buf *b, int64_t extra) {
    if (b->size + extra > b->cap) {
        int64_t need = b->cap * 2;
        if (need < b->size + extra) need = b->size + extra + 256;
        b->data = realloc(b->data, need);
        b->cap = need;
    }
}

static void buf_u8(Buf *b, uint8_t v) {
    buf_grow(b, 1); b->data[b->size++] = v;
}

static void buf_u32(Buf *b, uint32_t v) {
    buf_grow(b, 4);
    write_u32(b->data + b->size, v);
    b->size += 4;
}

static void buf_u64(Buf *b, uint64_t v) {
    buf_grow(b, 8);
    write_u64(b->data + b->size, v);
    b->size += 8;
}

static void buf_f64(Buf *b, double v) {
    buf_grow(b, 8);
    write_f64(b->data + b->size, v);
    b->size += 8;
}

static void buf_write(Buf *b, const void *data, int64_t len) {
    buf_grow(b, len);
    memcpy(b->data + b->size, data, len);
    b->size += len;
}

static void buf_zero(Buf *b, int64_t len) {
    buf_grow(b, len);
    memset(b->data + b->size, 0, len);
    b->size += len;
}

/* ─── Recursive serializer (top-down, one pass) ───────────────────────────── */

static int64_t serialize_node(Buf *b, NbfNode *node) {
    if (!node) {
        int64_t off = b->size;
        buf_u8(b, NBF_NULL);
        return off;
    }

    int64_t offset = b->size;   /* record start of this value */
    buf_u8(b, node->type);

    switch (node->type) {
        case NBF_NULL:
        case NBF_TRUE:
        case NBF_FALSE:
            /* tag only — no payload */
            break;

        case NBF_INT64:
            buf_u64(b, (uint64_t)node->ival);
            break;

        case NBF_FLOAT:
            buf_f64(b, node->fval);
            break;

        case NBF_STRING:
        case NBF_BINARY:
            buf_u32(b, node->str.len);
            if (node->str.len > 0)
                buf_write(b, node->str.data, node->str.len);
            /* For STRING only: add null terminator so returned pointer
             * works with C string functions (strcmp, strlen, etc.) */
            if (node->type == NBF_STRING)
                buf_u8(b, 0);
            break;

        case NBF_ARRAY: {
            buf_u32(b, (uint32_t)node->arr.count);

            /* Reserve offset table: u32[count] */
            int64_t table_pos = b->size;
            for (int64_t i = 0; i < node->arr.count; i++)
                buf_u32(b, 0);  /* placeholder */

            /* Serialize children after the table */
            for (int64_t i = 0; i < node->arr.count; i++) {
                int64_t child_off = serialize_node(b, node->arr.items[i]);
                write_u32(b->data + table_pos + i * 4, (uint32_t)child_off);
            }
            break;
        }

        case NBF_OBJECT: {
            buf_u32(b, (uint32_t)node->obj.count);

            /* Reserve offset table: u32[count * 2] (key_off, val_off pairs) */
            int64_t table_pos = b->size;
            for (int64_t i = 0; i < node->obj.count * 2; i++)
                buf_u32(b, 0);  /* placeholder */

            /* Serialize keys and values after the table */
            for (int64_t i = 0; i < node->obj.count; i++) {
                /* Write key as inline string value */
                int64_t key_off = b->size;
                uint32_t klen = (uint32_t)strlen(node->obj.keys[i]);
                buf_u8(b, NBF_STRING);
                buf_u32(b, klen);
                buf_write(b, node->obj.keys[i], klen);
                buf_u8(b, 0);  /* null terminator for C string compat */

                /* Write value */
                int64_t val_off = serialize_node(b, node->obj.vals[i]);

                /* Patch table entry */
                write_u32(b->data + table_pos + i * 8,     (uint32_t)key_off);
                write_u32(b->data + table_pos + i * 8 + 4, (uint32_t)val_off);
            }
            break;
        }
    }

    return offset;
}

/* ─── Free node tree ──────────────────────────────────────────────────────── */

static void free_node(NbfNode *n) {
    if (!n) return;
    switch (n->type) {
        case NBF_STRING:
        case NBF_BINARY:
            free(n->str.data);
            break;
        case NBF_ARRAY:
            for (int64_t i = 0; i < n->arr.count; i++)
                free_node(n->arr.items[i]);
            free(n->arr.items);
            break;
        case NBF_OBJECT:
            for (int64_t i = 0; i < n->obj.count; i++) {
                free(n->obj.keys[i]);
                free_node(n->obj.vals[i]);
            }
            free(n->obj.keys);
            free(n->obj.vals);
            break;
    }
    free(n);
}

/* ─── Finalize ─────────────────────────────────────────────────────────────── */

const uint8_t *nbf_end(int64_t builder, int64_t *out_size) {
    Buf b = {0};

    /* Reserve 16 bytes for header */
    buf_grow(&b, 16);
    b.size = 16;

    /* Serialize root node tree */
    int64_t root_off = serialize_node(&b, g_root_node);

    /* Write header */
    memcpy(b.data, "NBF1", 4);
    write_u32(b.data + 4, 1);             /* version */
    write_u32(b.data + 8, (uint32_t)root_off);  /* root offset */
    write_u32(b.data + 12, (uint32_t)b.size);   /* total size */

    if (out_size) *out_size = b.size;

    /* Free node tree */
    free_node(g_root_node);
    g_root_node = NULL;

    return b.data;
}

/* ─── Deserializer: Reader (zero-copy) ────────────────────────────────────── */

static const uint8_t *g_read_data = NULL;
static int64_t        g_read_size = 0;

int64_t nbf_open(const uint8_t *data, int64_t size) {
    if (!data || size < 16) return 0;
    if (memcmp(data, "NBF1", 4) != 0) return 0;

    g_read_data = data;
    g_read_size = size;

    uint32_t root_off = read_u32(data + 8);
    if (root_off >= (uint32_t)size) return 0;
    return (int64_t)root_off;
}

uint8_t nbf_type(int64_t val) {
    if (val < 0 || val >= g_read_size) return 0xFF;
    return g_read_data[val];
}

int64_t nbf_get_int(int64_t val) {
    if (nbf_type(val) != NBF_INT64) return 0;
    return (int64_t)read_u64(g_read_data + val + 1);
}

double nbf_get_float(int64_t val) {
    if (nbf_type(val) != NBF_FLOAT) return 0.0;
    return read_f64(g_read_data + val + 1);
}

const char *nbf_get_str(int64_t val, int64_t *out_len) {
    if (nbf_type(val) != NBF_STRING) return NULL;
    uint32_t len = read_u32(g_read_data + val + 1);
    if (out_len) *out_len = len;
    return (const char *)(g_read_data + val + 5);
}

const uint8_t *nbf_get_binary(int64_t val, int64_t *out_len) {
    if (nbf_type(val) != NBF_BINARY) return NULL;
    uint32_t len = read_u32(g_read_data + val + 1);
    if (out_len) *out_len = len;
    return g_read_data + val + 5;
}

/* ─── Object/Array table access ──────────────────────────────────────────── */

/* For objects: table is at val+5, each entry is 8 bytes (key_off, val_off)
 * For arrays: table is at val+5, each entry is 4 bytes (val_off)
 * Returns pointer to table, sets count.
 */
static const uint8_t *get_table(int64_t val, int64_t *out_count, int64_t *out_entry_size) {
    if (val < 0 || val + 5 > g_read_size) return NULL;
    uint8_t type = g_read_data[val];
    if (type == NBF_OBJECT) {
        *out_count = read_u32(g_read_data + val + 1);
        *out_entry_size = 8;
        return g_read_data + val + 5;
    } else if (type == NBF_ARRAY) {
        *out_count = read_u32(g_read_data + val + 1);
        *out_entry_size = 4;
        return g_read_data + val + 5;
    }
    return NULL;
}

int64_t nbf_obj_get(int64_t obj, const char *key) {
    if (!key) return 0;

    /* Dot notation support */
    const char *dot = strchr(key, '.');
    int64_t current = obj;

    while (dot) {
        size_t seg_len = dot - key;
        char seg[256];
        if (seg_len >= sizeof(seg)) seg_len = sizeof(seg) - 1;
        memcpy(seg, key, seg_len);
        seg[seg_len] = '\0';

        int64_t count, entry_size;
        const uint8_t *table = get_table(current, &count, &entry_size);
        if (!table || entry_size != 8) return 0;

        int64_t found = 0;
        for (int64_t i = 0; i < count; i++) {
            uint32_t key_off = read_u32(table + i * 8);
            if (key_off + 5 > (uint32_t)g_read_size) continue;
            uint32_t klen = read_u32(g_read_data + key_off + 1);
            if (klen == seg_len &&
                memcmp(g_read_data + key_off + 5, seg, seg_len) == 0) {
                current = read_u32(table + i * 8 + 4);
                found = 1;
                break;
            }
        }
        if (!found) return 0;
        key = dot + 1;
        dot = strchr(key, '.');
    }

    /* Final key */
    int64_t count, entry_size;
    const uint8_t *table = get_table(current, &count, &entry_size);
    if (!table || entry_size != 8) return 0;

    size_t klen = strlen(key);
    for (int64_t i = 0; i < count; i++) {
        uint32_t key_off = read_u32(table + i * 8);
        if (key_off + 5 > (uint32_t)g_read_size) continue;
        uint32_t existing_len = read_u32(g_read_data + key_off + 1);
        if (existing_len == klen &&
            memcmp(g_read_data + key_off + 5, key, klen) == 0) {
            return read_u32(table + i * 8 + 4);
        }
    }
    return 0;
}

int64_t nbf_obj_get_int(int64_t obj, const char *key) {
    return nbf_get_int(nbf_obj_get(obj, key));
}

double nbf_obj_get_float(int64_t obj, const char *key) {
    return nbf_get_float(nbf_obj_get(obj, key));
}

const char *nbf_obj_get_str(int64_t obj, const char *key) {
    return nbf_get_str(nbf_obj_get(obj, key), NULL);
}

int64_t nbf_arr_count(int64_t arr) {
    int64_t count, entry_size;
    if (!get_table(arr, &count, &entry_size)) return 0;
    return count;
}

int64_t nbf_arr_get(int64_t arr, int64_t idx) {
    int64_t count, entry_size;
    const uint8_t *table = get_table(arr, &count, &entry_size);
    if (!table || idx < 0 || idx >= count) return 0;
    return read_u32(table + idx * 4);
}

int64_t nbf_arr_get_int(int64_t arr, int64_t idx) {
    return nbf_get_int(nbf_arr_get(arr, idx));
}

const char *nbf_arr_get_str(int64_t arr, int64_t idx) {
    return nbf_get_str(nbf_arr_get(arr, idx), NULL);
}

int64_t nbf_obj_count(int64_t obj) {
    int64_t count, entry_size;
    if (!get_table(obj, &count, &entry_size)) return 0;
    return count;
}

const char *nbf_obj_key(int64_t obj, int64_t idx) {
    int64_t count, entry_size;
    const uint8_t *table = get_table(obj, &count, &entry_size);
    if (!table || entry_size != 8 || idx < 0 || idx >= count) return NULL;
    uint32_t key_off = read_u32(table + idx * 8);
    if (key_off + 5 > (uint32_t)g_read_size) return NULL;
    return (const char *)(g_read_data + key_off + 5);
}

void nbf_close(int64_t reader) {
    g_read_data = NULL;
    g_read_size = 0;
}
