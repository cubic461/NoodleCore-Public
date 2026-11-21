/* nc_nbf.h — NoodleDB Binary Format (NBF) — zero-copy serialization
 *
 * NBF replaces JSON for internal NC/NoodleDB communication.
 * Design goals:
 *   1. Zero parsing cost: mmap file, follow offsets, read values directly
 *   2. Binary numbers: no text→float conversion
 *   3. Explicit lengths: no scanning for delimiters
 *   4. Random access: offset tables for arrays/objects
 *   5. Compact: type tags + varint lengths for small values
 *
 * File layout:
 *   [24 bytes] Header (magic, version, root_offset, total_size)
 *   [payload]  Values written back-to-back, root at root_offset
 *
 * Type tags (1 byte):
 *   0x00 null       — just the tag
 *   0x01 true       — just the tag
 *   0x02 false      — just the tag
 *   0x03 int64      — tag + 8 bytes LE
 *   0x04 float64    — tag + 8 bytes LE IEEE754
 *   0x05 string     — tag + u32 length + UTF-8 bytes
 *   0x06 binary     — tag + u32 length + raw bytes
 *   0x07 array      — tag + u32 count + u32[] offsets (each points to a value)
 *   0x08 object     — tag + u32 count + {u32 key_offset, u32 val_offset}[] pairs
 *
 * All offsets are relative to the start of the file (byte 0).
 * This makes the format mmap-friendly: mmap the file, read header,
 * follow offsets — no parsing needed.
 *
 * License: MIT (NoodleCore)
 */
#ifndef NC_NBF_H
#define NC_NBF_H

#include <stdint.h>

/* ─── Serializer (build NBF in memory) ────────────────────────────────────── */

/* Start building an NBF document. Returns builder handle (0 on error). */
int64_t nbf_begin(void);

/* Add values to a builder. These create standalone values.
 * For building objects/arrays, use nbf_begin_object / nbf_begin_array. */

/* Standalone scalar values */
int64_t nbf_make_null(void);
int64_t nbf_make_bool(int64_t val);
int64_t nbf_make_int(int64_t val);
int64_t nbf_make_float(double val);
int64_t nbf_make_str(const char *val);
int64_t nbf_make_binary(const uint8_t *data, int64_t len);

/* Build an object: call nbf_begin_object, then nbf_object_add_* for each
 * field, then the object handle is ready to use as a value. */
int64_t nbf_begin_object(void);
void    nbf_object_add(int64_t obj, const char *key, int64_t val_handle);

/* Build an array */
int64_t nbf_begin_array(void);
void    nbf_array_add(int64_t arr, int64_t val_handle);

/* Finalize: serialize to a buffer. Returns malloc'd buffer (caller frees).
 * Writes total size to *out_size. Returns NULL on error. */
const uint8_t *nbf_end(int64_t builder, int64_t *out_size);

/* Set root value for the document */
void    nbf_set_root(int64_t builder, int64_t val_handle);

/* ─── Deserializer (read NBF from memory/mmap) ────────────────────────────── */

/* Open NBF data for reading. Returns reader handle (0 on error).
 * Does NOT copy the data — reads from the provided pointer.
 * Caller must keep data alive for the lifetime of the reader. */
int64_t nbf_open(const uint8_t *data, int64_t size);

/* Get type tag of root or nested value. Returns type tag or 0xFF on error. */
uint8_t nbf_type(int64_t reader_or_val);

/* Type tag constants */
#define NBF_NULL   0x00
#define NBF_TRUE   0x01
#define NBF_FALSE  0x02
#define NBF_INT64  0x03
#define NBF_FLOAT  0x04
#define NBF_STRING 0x05
#define NBF_BINARY 0x06
#define NBF_ARRAY  0x07
#define NBF_OBJECT 0x08

/* Read scalar values */
int64_t     nbf_get_int(int64_t val);
double      nbf_get_float(int64_t val);
const char *nbf_get_str(int64_t val, int64_t *out_len);
const uint8_t *nbf_get_binary(int64_t val, int64_t *out_len);

/* Object access — dot notation supported (e.g. "config.port") */
int64_t     nbf_obj_get(int64_t obj, const char *key);   /* returns value handle */
int64_t     nbf_obj_get_int(int64_t obj, const char *key);
double      nbf_obj_get_float(int64_t obj, const char *key);
const char *nbf_obj_get_str(int64_t obj, const char *key);

/* Array access */
int64_t     nbf_arr_count(int64_t arr);
int64_t     nbf_arr_get(int64_t arr, int64_t idx);       /* returns value handle */
int64_t     nbf_arr_get_int(int64_t arr, int64_t idx);
const char *nbf_arr_get_str(int64_t arr, int64_t idx);

/* Object metadata */
int64_t     nbf_obj_count(int64_t obj);
const char *nbf_obj_key(int64_t obj, int64_t idx);        /* key by index */

/* Close reader */
void    nbf_close(int64_t reader);

#endif /* NC_NBF_H */
