/* nc_json.h — JSON parser/serializer for NoodleCore FFI */
#ifndef NC_JSON_H
#define NC_JSON_H

#include <stdint.h>

/* All handles are int64_t for NC compatibility.
 * 0 = null/error. Non-zero = valid handle. */

/* === PARSER === */

/* Parse a JSON string. Returns handle (or 0 on error). */
int64_t nc_json_parse(const char *json_str);

/* Get string field from object. Returns *int8 or NULL. */
const char *nc_json_get_str(int64_t handle, const char *key);

/* Get integer field from object. */
int64_t nc_json_get_int(int64_t handle, const char *key);

/* Get boolean field (1=true, 0=false). */
int64_t nc_json_get_bool(int64_t handle, const char *key);

/* Get array length. */
int64_t nc_json_arr_len(int64_t handle, const char *key);

/* Get string from array by index. */
const char *nc_json_arr_str(int64_t handle, const char *key, int64_t idx);

/* Get nested object handle from field. */
int64_t nc_json_get_obj(int64_t handle, const char *key);

/* Get object from array by index. */
int64_t nc_json_arr_obj(int64_t handle, const char *key, int64_t idx);

/* Free parsed JSON tree. */
void nc_json_free(int64_t handle);

/* === SERIALIZER === */

/* Start building a JSON object. Returns builder handle. */
int64_t nc_json_begin(void);

/* Add string field. */
void nc_json_add_str(int64_t builder, const char *key, const char *val);

/* Add integer field. */
void nc_json_add_int(int64_t builder, const char *key, int64_t val);

/* Add boolean field. */
void nc_json_add_bool(int64_t builder, const char *key, int64_t val);

/* Finish and get result string. After this, builder is freed. */
const char *nc_json_end(int64_t builder);

#endif /* NC_JSON_H */
