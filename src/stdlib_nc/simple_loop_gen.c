// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// NoodleCore C Backend Output
// Generated from: src/stdlib_nc/simple_loop.nc

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

// Wrappers to avoid C stdlib conflicts
static inline int64_t __nc_sizeof_flat(int64_t type_id) { (void)type_id; return 128; }  // fallback for unknown types
static inline int64_t __nc_wrap_memcpy(int64_t dst, int64_t src, int64_t n) { memcpy((void*)dst, (void*)src, (size_t)n); return dst; }
static inline int64_t __nc_wrap_memset(int64_t dst, int64_t val, int64_t n) { memset((void*)dst, (int)val, (size_t)n); return dst; }
static inline int64_t __nc_wrap_strcmp(int64_t a, int64_t b) { if (!a || !b) return (a == b) ? 0 : (a < b) ? -1 : 1; return (int64_t)strcmp((const char*)(long)a, (const char*)(long)b); }
static inline int64_t __nc_wrap_strncmp(int64_t a, int64_t b, int64_t n) { if (!a || !b) return (a == b) ? 0 : (a < b) ? -1 : 1; return (int64_t)strncmp((const char*)(long)a, (const char*)(long)b, (size_t)n); }

// External function declarations
extern int64_t* noodle_alloc(int64_t);
extern void mem_write(int64_t, int64_t);
extern int64_t mem_read(int64_t);
extern int64_t len(int64_t);
extern int64_t __len__(int64_t);
extern int64_t push(int64_t, int64_t);
extern int64_t print(int64_t);
extern int64_t print_str(int64_t);
extern int64_t print_nl(void);
extern int64_t str_from_int(int64_t);
extern int64_t length(int64_t);
extern int64_t substring(int64_t, int64_t, int64_t);
extern int64_t str(int64_t);
extern int64_t vm_read_i64_at(int64_t, int64_t);
extern int64_t vm_write_i64_at(int64_t, int64_t, int64_t);
extern int64_t array_length_int(int64_t);
extern int64_t array_set_at(int64_t, int64_t, int64_t);
extern int64_t nc_strcat(int64_t, int64_t);
extern int64_t string_concat(int64_t, int64_t);
extern int64_t nc_strequals(int64_t, int64_t);
extern int64_t string_equals(int64_t, int64_t);
extern int64_t nc_chr(int64_t);
extern int64_t chr(int64_t);
extern int64_t file_read(int64_t);
extern int64_t file_write(int64_t, int64_t);
extern int64_t file_append(int64_t, int64_t);
extern int64_t sys_exec(int64_t);
extern int64_t env_get(int64_t);
extern int64_t nc_argv(void);
extern int64_t string_replace(int64_t, int64_t, int64_t);
extern int64_t string_trim(int64_t);
extern int64_t string_split_lines(int64_t);
extern int64_t string_contains(int64_t, int64_t);
extern int64_t string_upper(int64_t);
extern int64_t string_lower(int64_t);
extern int64_t str_ends_with(int64_t, int64_t);
extern int64_t file_exists(int64_t);
extern int64_t file_size(int64_t);
extern int64_t dir_list(int64_t);
extern void nc_exit(int64_t);
extern int64_t nc_lookup_struct_field(int64_t, int64_t);
extern int64_t nc_register_struct_field(int64_t, int64_t, int64_t);
extern void nc_register_all_structs(void);
extern int64_t parse_cast(int64_t);
extern int64_t __nc_string_concat(int64_t, int64_t);
extern int64_t __nc_string_equals(int64_t, int64_t);
extern void sys_sleep_ms(int64_t);
extern int64_t time_now_ns(void);
extern int64_t is_list(int64_t);
extern int64_t is_some(int64_t);
extern int64_t is_none(int64_t);
extern int64_t unwrap(int64_t);
extern int64_t pop(int64_t);
extern int64_t range(int64_t, int64_t, int64_t);
extern int64_t read_file(int64_t);
extern int64_t array_get(int64_t, int64_t);
extern int64_t array_push_int(int64_t, int64_t);
extern int64_t array_pop_int(int64_t);

// Global constants
int64_t _g_WHITE = 0;
int64_t _g_GRAY = 1;
int64_t _g_BLACK = 2;
int64_t _g_YOUNG = 0;
int64_t _g_OLD = 1;
int64_t _g_PERMANENT = 2;
int64_t _g_NONE = 0;
int64_t _g_MARK = 1;
int64_t _g_SWEEP = 2;
int64_t _g_HAS_FINALIZER = 1;
int64_t _g_WRITE_BARRIER = 2;
int64_t _g_PINNED = 4;
int64_t _g_OLD_TO_YOUNG = 8;
int64_t _g_VOID = 0;
int64_t _g_INT8 = 1;
int64_t _g_INT16 = 2;
int64_t _g_INT32 = 3;
int64_t _g_INT64 = 4;
int64_t _g_INT = 5;
int64_t _g_FLOAT32 = 6;
int64_t _g_FLOAT64 = 7;
int64_t _g_FLOAT = 8;
int64_t _g_BOOL = 9;
int64_t _g_CHAR = 10;
int64_t _g_STRING = 11;
int64_t _g_POINTER = 12;
int64_t _g_FUNCTION = 13;
int64_t _g_ARRAY = 14;
int64_t _g_STRUCT = 15;
int64_t _g_ENUM = 16;
int64_t _g_ANY = 17;
int64_t _g_PROGRAM = 0;
int64_t _g_LET_STATEMENT = 1;
int64_t _g_ASSIGNMENT_STATEMENT = 2;
int64_t _g_ASSIGNMENT = 2;
int64_t _g_FUNCTION_DEFINITION = 3;
int64_t _g_FUNCTION_DEF = 3;
int64_t _g_IF_STATEMENT = 4;
int64_t _g_FOR_STATEMENT = 5;
int64_t _g_WHILE_STATEMENT = 6;
int64_t _g_BREAK_STATEMENT = 7;
int64_t _g_CONTINUE_STATEMENT = 8;
int64_t _g_RETURN_STATEMENT = 9;
int64_t _g_IMPORT_STATEMENT = 10;
int64_t _g_CLASS_DEFINITION = 11;
int64_t _g_EXPRESSION_STATEMENT = 12;
int64_t _g_EXPR_STATEMENT = 12;
int64_t _g_EXTERN_FN_DECLARATION = 13;
int64_t _g_BINARY_EXPRESSION = 14;
int64_t _g_BINARY_EXPR = 14;
int64_t _g_UNARY_EXPRESSION = 15;
int64_t _g_UNARY_EXPR = 15;
int64_t _g_FUNCTION_CALL = 16;
int64_t _g_IDENTIFIER = 17;
int64_t _g_IDENTIFIER_EXPR = 17;
int64_t _g_NUMBER_LITERAL = 18;
int64_t _g_INT_LITERAL = 18;
int64_t _g_FLOAT_LITERAL = 18;
int64_t _g_STRING_LITERAL = 19;
int64_t _g_BOOLEAN_LITERAL = 20;
int64_t _g_BOOL_LITERAL = 20;
int64_t _g_NONE_LITERAL = 21;
int64_t _g_NULL_LITERAL = 21;
int64_t _g_ARRAY_LITERAL = 22;
int64_t _g_OBJECT_LITERAL = 23;
int64_t _g_ARRAY_INDEX = 24;
int64_t _g_INDEX_ACCESS = 24;
int64_t _g_STRUCT_DEFINITION = 25;
int64_t _g_STRUCT_DEF = 25;
int64_t _g_STRUCT_INSTANTIATION = 26;
int64_t _g_FIELD_ACCESS = 27;
int64_t _g_MEMBER_ACCESS = 27;
int64_t _g_FIELD_ASSIGNMENT = 28;
int64_t _g_FOREIGN_IMPORT_STATEMENT = 29;
int64_t _g_INFER_EXPRESSION = 30;
int64_t _g_TRAIN_EXPRESSION = 31;
int64_t _g_ENUM_DEFINITION = 32;
int64_t _g_CAST_EXPRESSION = 33;
int64_t _g_CAST_EXPR = 33;
int64_t _g_IMPL_BLOCK = 34;
int64_t _g_SLICE = 35;
int64_t _g_NULL_COALESCE_EXPR = 50;
int64_t _g_NULL_COALESCE = 50;
int64_t _g_PARAMETER = 100;
int64_t _g_REF_EXPR = 101;
int64_t _g_DEREF_EXPR = 102;
int64_t _g_TYPE_ANNOTATION = 103;
int64_t _g_TYPE_ALIAS = 104;
int64_t _g_ENUM_VARIANT = 105;

int64_t _noodle_main(void);


int64_t _noodle_main(void) {
int64_t sum = 0;  // OPT-006 stack-promoted
int64_t i = 0;  // OPT-006 stack-promoted
bb_entry:
    sum = 0;  // OPT-006 promoted
    i = 1;  // OPT-006 promoted
    goto bb_while_check91;
bb_while_check91:
    int64_t load320 = i;  // OPT-006 promoted
    int64_t t321 = (load320 <= 10);
    if (t321) goto bb_while_body92; else goto bb_while_exit93;
bb_while_body92:
    int64_t load322 = sum;  // OPT-006 promoted
    int64_t load323 = i;  // OPT-006 promoted
    int64_t t324 = load322 + load323;
    sum = t324;  // OPT-006 promoted
    int64_t load325 = i;  // OPT-006 promoted
    int64_t t326 = load325 + 1;
    i = t326;  // OPT-006 promoted
    goto bb_while_check91;
bb_while_exit93:
    int64_t load327 = sum;  // OPT-006 promoted
    return load327;
}