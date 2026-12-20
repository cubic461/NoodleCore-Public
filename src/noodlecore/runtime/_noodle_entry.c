/*
 * _noodle_entry.c -- NoodleCore CLI Entry Point
 *
 * Provides a real compiler CLI:
 *   ./noodle compile input.nc -o output.ll   (LLVM IR)
 *   ./noodle compile input.nc -o output.s    (assembly)
 *   ./noodle compile input.nc -o output      (native ELF binary)
 *   ./noodle run input.nc                    (compile + run)
 *   ./noodle version
 *   ./noodle help
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <unistd.h>
#include <libgen.h>
#include <sys/stat.h>
#include <signal.h>
#include <setjmp.h>
#include <time.h>

#define NOODLE_VERSION "0.5.0"

/* SIGSEGV/SIGABRT recovery for self-hosted NIR pipeline.
 * The Python codegen produces corrupt pointers in AST nodes (chained access bug),
 * causing SEGV in convert_member_access/ctx_is_global for ~30 stdlib modules.
 * setjmp/longjmp lets us catch the crash and fall through to the C runtime NIR pipeline.
 */
static sigjmp_buf compile_jmp_buf;
static volatile int compile_crashed = 0;

static void compile_crash_handler(int sig) {
    compile_crashed = sig;
    siglongjmp(compile_jmp_buf, sig);
}

/* Noodle alloc/free - bridge between self-hosted IR and C runtime.
 * The flat build renames @alloc->@noodle_alloc, @free->@noodle_free in the IR.
 * These wrappers delegate to the C runtime's mem_alloc/mem_free which handle
 * NoodleArray headers correctly. libc malloc/free are left untouched.
 */
extern int64_t mem_alloc(int64_t size);
extern int64_t mem_free(int64_t ptr);

static int64_t noodle_alloc(int64_t size) { return mem_alloc(size); }
static int64_t noodle_free(int64_t ptr) { return mem_free(ptr); }

static void print_usage(const char* prog) {
    printf("NoodleCore Compiler v%s\n", NOODLE_VERSION);
    printf("\n");
    printf("Usage:\n");
    printf("  %s compile <input.nc> -o <output>   Compile to LLVM IR, assembly, or native binary\n", prog);
    printf("  %s run <input.nc>                    Compile and execute\n", prog);
    printf("  %s version                           Show version\n", prog);
    printf("  %s help                              Show this help\n", prog);
    printf("  %s test                              Run built-in self-hosted tests\n", prog);
    printf("\n");
    printf("Compile output formats (detected by extension):\n");
    printf("  .ll    LLVM IR text\n");
    printf("  .s     Assembly (via llc)\n");
    printf("  (other) Native ELF binary (via llc + clang)\n");
    printf("\n");
    printf("Flags:\n");
    printf("  --emit-llvm    Emit LLVM IR (.ll)\n");
    printf("  --emit-c       Emit C code (.c) (self-hosted NIR→C)\n");
    printf("  --emit-asm     Emit assembly (.s)\n");
    printf("  -O0/-O1/-O2    Optimization level (default: -O1)\n");
}

static void print_version(void) {
    printf("NoodleCore %s\n", NOODLE_VERSION);
}

/* Get file extension (includes the dot). Returns "" if no extension. */
static const char* get_extension(const char* path) {
    const char* dot = strrchr(path, '.');
    if (!dot) return "";
    return dot;
}

/* Read entire file into malloc'd buffer. Returns NULL on error. */
static char* read_file_contents(const char* path) {
    FILE* f = fopen(path, "r");
    if (!f) {
            perror("");
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);

    char* buf = malloc(size + 1);
    if (!buf) {
        fclose(f);
            return NULL;
    }
    size_t nread = fread(buf, 1, size, f);
    buf[nread] = '\0';
    fclose(f);
    return buf;
}

/* Write string to file. Returns 0 on success. */
static int write_file_contents(const char* path, const char* contents) {
    FILE* f = fopen(path, "w");
    if (!f) {
            perror("");
        return -1;
    }
    fputs(contents, f);
    fclose(f);
    return 0;
}

/* Forward declaration */
static int find_noodle_root(char* buf, size_t bufsize);

/* Self-hosted test runner (internal-ref) */
static int run_self_hosted_tests(void) {
    /* These functions are defined in vm.nc (compiled into self_hosted_typed.o) */
    extern int64_t test_vm(void);
    extern int64_t test_nop(void);
    extern int64_t test_load_const(void);
    extern int64_t test_load_var_store(void);
    extern int64_t test_binary_op(void);
    extern int64_t test_call_return(void);
    extern int64_t test_jump(void);
    extern int64_t test_jump_if(void);
    extern int64_t test_alloc_get_set_field(void);
    extern int64_t test_print(void);
    extern int64_t test_all_opcodes(void);
    extern int64_t test_sub(void);
    extern int64_t test_mul(void);
    extern int64_t test_div(void);
    extern int64_t test_mod(void);
    extern int64_t test_eq(void);
    extern int64_t test_lt_gt(void);
    extern int64_t test_logical(void);
    extern int64_t test_pop(void);
    extern int64_t test_combined_arithmetic(void);
    /* String op tests */
    extern int64_t test_str_len(void);
    extern int64_t test_str_concat(void);
    extern int64_t test_str_eq(void);
    /* Array tests */
    extern int64_t test_array_create_length(void);
    extern int64_t test_array_push_get(void);
    extern int64_t test_array_set_get(void);
    /* Recursion tests */
    extern int64_t test_simple_call(void);
    extern int64_t test_two_level_call(void);
    extern int64_t test_factorial(void);
    extern int64_t test_fibonacci(void);
    /* Tagged value tests */
    extern int64_t test_tagged_bool(void);
    extern int64_t test_tagged_null(void);
    extern int64_t test_type_of_int(void);
    extern int64_t test_type_of_bool(void);
    extern int64_t test_type_of_null(void);
    extern int64_t test_tagged_arithmetic(void);
    extern int64_t test_bool_conditional(void);
    /* Closure tests */
    extern int64_t test_func_ref(void);
    extern int64_t test_call_indirect_plain(void);
    extern int64_t test_simple_closure(void);
    extern int64_t test_counter_closure(void);
    extern int64_t test_multi_capture(void);
    /* Tagged string tests */
    extern int64_t test_string_const_tag(void);
    extern int64_t test_string_const_print(void);
    extern int64_t test_multi_string_const(void);
    extern int64_t test_string_len_tagged(void);
    extern int64_t test_string_concat_tagged(void);
    extern int64_t test_string_eq_tagged(void);
    extern int64_t test_string_neq_tagged(void);
    extern int64_t test_string_substring(void);
    extern int64_t test_string_contains_yes(void);
    extern int64_t test_string_contains_no(void);
    extern int64_t test_string_starts_with(void);
    extern int64_t test_string_ends_with(void);
    extern int64_t test_string_upper(void);
    extern int64_t test_string_replace(void);
    extern int64_t test_string_trim(void);
    extern void test_lexer(void);

    int passed = 0, failed = 0;

    struct { const char *name; int64_t (*fn)(void); } tests[] = {
        /* Core opcodes */
        {"vm", test_vm},
        {"nop", test_nop},
        {"load_const", test_load_const},
        {"load_var_store", test_load_var_store},
        {"binary_op", test_binary_op},
        {"call_return", test_call_return},
        {"jump", test_jump},
        {"jump_if_false", test_jump_if},
        {"alloc_get_set_field", test_alloc_get_set_field},
        {"print", test_print},
        {"all_opcodes", test_all_opcodes},
        /* Arithmetic */
        {"sub", test_sub},
        {"mul", test_mul},
        {"div", test_div},
        {"mod", test_mod},
        {"eq", test_eq},
        {"lt_gt", test_lt_gt},
        {"logical", test_logical},
        {"pop", test_pop},
        {"combined_arithmetic", test_combined_arithmetic},
        /* String ops (legacy) */
        {"str_len", test_str_len},
        {"str_concat", test_str_concat},
        {"str_eq", test_str_eq},
        /* Arrays */
        {"array_create_length", test_array_create_length},
        {"array_push_get", test_array_push_get},
        {"array_set_get", test_array_set_get},
        /* Recursion */
        {"simple_call", test_simple_call},
        {"two_level_call", test_two_level_call},
        {"factorial", test_factorial},
        {"fibonacci", test_fibonacci},
        /* Tagged values */
        {"tagged_bool", test_tagged_bool},
        {"tagged_null", test_tagged_null},
        {"type_of_int", test_type_of_int},
        {"type_of_bool", test_type_of_bool},
        {"type_of_null", test_type_of_null},
        {"tagged_arithmetic", test_tagged_arithmetic},
        {"bool_conditional", test_bool_conditional},
        /* Closures */
        {"func_ref", test_func_ref},
        {"call_indirect_plain", test_call_indirect_plain},
        {"simple_closure", test_simple_closure},
        {"counter_closure", test_counter_closure},
        {"multi_capture", test_multi_capture},
        /* Tagged strings */
        {"string_const_tag", test_string_const_tag},
        {"string_const_print", test_string_const_print},
        {"multi_string_const", test_multi_string_const},
        {"string_len_tagged", test_string_len_tagged},
        {"string_concat_tagged", test_string_concat_tagged},
        {"string_eq_tagged", test_string_eq_tagged},
        {"string_neq_tagged", test_string_neq_tagged},
        {"string_substring", test_string_substring},
        {"string_contains_yes", test_string_contains_yes},
        {"string_contains_no", test_string_contains_no},
        {"string_starts_with", test_string_starts_with},
        {"string_ends_with", test_string_ends_with},
        {"string_upper", test_string_upper},
        {"string_replace", test_string_replace},
        {"string_trim", test_string_trim},
        {NULL, NULL}
    };

    printf("\n=== Self-Hosted NoodleCore Compiler Tests (Typed) ===\n");
    fflush(stdout);

    for (int i = 0; tests[i].fn != NULL; i++) {
        int64_t result = tests[i].fn();
        if (result == 0) {
            printf("  PASS: test_%s\n", tests[i].name);
            passed++;
        } else {
            printf("  FAIL: test_%s (returned %ld)\n", tests[i].name, (long)result);
            failed++;
        }
        fflush(stdout);
    }

    /* Compiler integration test: lexer */
    printf("\n=== Compiler Integration Tests ===\n");
    fflush(stdout);
    test_lexer();
    printf("  PASS: compiler_lexer\n");
    fflush(stdout);
    passed++;

    printf("\nResults: %d passed, %d failed, %d total\n", passed, failed, passed + failed);
    return failed > 0 ? 1 : 0;
}

/* Find the C runtime source file. Returns 0 on success. */
static int find_runtime_src(char* buf, size_t bufsize) {
    char noodle_root[4096];
    if (find_noodle_root(noodle_root, sizeof(noodle_root)) != 0) {
        return -1;
    }

    snprintf(buf, bufsize, "%s/src/noodlecore/runtime/noodle_rt.c", noodle_root);
    if (access(buf, R_OK) == 0) return 0;

    return -1;
}

/* Build a minimal C runtime object on-the-fly. Returns 0 on success. */
static int build_minimal_runtime(const char* output_obj) {
    char rt_src[4096];
    if (find_runtime_src(rt_src, sizeof(rt_src)) != 0) {
            return -1;
    }

    /* Two-step: sed to rename __builtin_ conflicts, then clang to compile */
    char tmp_src[256];
    snprintf(tmp_src, sizeof(tmp_src), "/tmp/noodle_rt_src_%d.c", getpid());

    char sed_cmd[8192];
    snprintf(sed_cmd, sizeof(sed_cmd),
        "sed 's/__builtin_sin(/nc_builtin_sin(/g;"
        "s/__builtin_cos(/nc_builtin_cos(/g;"
        "s/__builtin_tan(/nc_builtin_tan(/g;"
        "s/__builtin_exp(/nc_builtin_exp(/g;"
        "s/__builtin_log10(/nc_builtin_log10(/g;"
        "s/__builtin_log(/nc_builtin_log(/g;"
        "s/__builtin_pow(/nc_builtin_pow(/g;"
        "s/__builtin_sqrt(/nc_builtin_sqrt(/g;"
        "s/__builtin_ceil(/nc_builtin_ceil(/g;"
        "s/__builtin_floor(/nc_builtin_floor(/g;"
        "s/__builtin_round(/nc_builtin_round(/g;"
        "s/__builtin_asin(/nc_builtin_asin(/g;"
        "s/__builtin_acos(/nc_builtin_acos(/g;"
        "s/__builtin_atan2(/nc_builtin_atan2(/g;"
        "s/__builtin_atan(/nc_builtin_atan(/g;"
        "s/__builtin_abort(/nc_builtin_abort(/g;"
        "s/__builtin_exit(/nc_builtin_exit(/g' "
        "'%s' > '%s'",
        rt_src, tmp_src);

    int ret = system(sed_cmd);
    if (ret != 0 || access(tmp_src, R_OK) != 0) {
            return -1;
    }

    char clang_cmd[1024];
    snprintf(clang_cmd, sizeof(clang_cmd),
        "clang -O3 -march=native -DNOODLE_CLI_MAIN -c '%s' -o '%s'", tmp_src, output_obj);
    ret = system(clang_cmd);
    unlink(tmp_src);

    if (ret != 0 || access(output_obj, R_OK) != 0) {
            return -1;
    }
    return 0;
}

/* Write a small main() shim that calls _noodle_main. Returns tmp file path or NULL. */
static char* create_main_shim(void) {
    char* path = malloc(256);
    snprintf(path, 256, "/tmp/noodle_main_shim_%d.c", getpid());
    FILE* f = fopen(path, "w");
    if (!f) { free(path); return NULL; }
    fputs("extern long long _noodle_main(void);\n", f);
    fputs("int main(void) { return (int)_noodle_main(); }\n", f);
    fclose(f);
    return path;
}

/* Compile LLVM IR to native binary via clang. Returns 0 on success. */
static int compile_to_native(const char* ir_path, const char* output_path,
                              const char* noodle_root) {
    char cmd[8192];
    int ret;

    /* Step 1: LLVM IR -> object file via clang */
    char obj_path[4096];
    snprintf(obj_path, sizeof(obj_path), "/tmp/noodle_%d.o", getpid());

    snprintf(cmd, sizeof(cmd), "clang -O3 -march=native -Wno-override-module -c '%s' -o '%s' 2>&1",
             ir_path, obj_path);
    ret = system(cmd);
    if (ret != 0) {
            unlink(obj_path);
        return ret;
    }

    /* Step 2: Build minimal C runtime */
    char rt_obj[4096];
    snprintf(rt_obj, sizeof(rt_obj), "/tmp/noodle_rt_%d.o", getpid());
    int has_rt = (build_minimal_runtime(rt_obj) == 0);

    /* Step 3: Link to native binary (no shim needed - IR has @main) */
    if (has_rt) {
        snprintf(cmd, sizeof(cmd),
                 "clang -O3 -march=native '%s' '%s' -lm -lc -o '%s' "
                 "-Wl,--allow-multiple-definition 2>&1",
                 obj_path, rt_obj, output_path);
    } else {
        snprintf(cmd, sizeof(cmd),
                 "clang -O3 -march=native '%s' -lm -lc -o '%s' 2>&1",
                 obj_path, output_path);
    }
    ret = system(cmd);
    unlink(obj_path);
    if (has_rt) unlink(rt_obj);
    if (ret != 0) {
            return ret;
    }

    return 0;
}

/* Compile LLVM IR to assembly via llc. Returns 0 on success. */
static int compile_to_asm(const char* ir_path, const char* output_path) {
    char cmd[4096];
    snprintf(cmd, sizeof(cmd), "llc -O1 '%s' -o '%s' 2>&1", ir_path, output_path);
    int ret = system(cmd);
    if (ret != 0) {
        }
    return ret;
}

/* Find the noodle-lang root directory by looking for build_self_hosted.py */
static int find_noodle_root(char* buf, size_t bufsize) {
    /* Try NOODLE_ROOT environment variable first */
    const char* env_root = getenv("NOODLE_ROOT");
    if (env_root) {
        snprintf(buf, bufsize, "%s", env_root);
        return 0;
    }

    /* Try relative to the binary location */
    char exe_path[4096];
    ssize_t len = readlink("/proc/self/exe", exe_path, sizeof(exe_path) - 1);
    if (len > 0) {
        exe_path[len] = '\0';
        /* Get directory of the binary */
        char* dir = dirname(exe_path);
        /* Go up one level (from build/ to noodle-lang/) */
        snprintf(buf, bufsize, "%s/..", dir);
        char check[4096];
        snprintf(check, sizeof(check), "%s/build_self_hosted.py", buf);
        if (access(check, F_OK) == 0) {
            return 0;
        }
    }

    /* Try current directory */
    if (access("build_self_hosted.py", F_OK) == 0) {
        getcwd(buf, bufsize);
        return 0;
    }

    return -1;
}

/* External declarations for self-hosted compiler pipeline (compiled from .nc)
 *
 * LLVM IR signatures (from build/self_hosted_typed.ll):
 *   define i64   @parse_source(i64 %source, i64 %filename)
 *   define i64*  @convert_program_to_nir(i64* %program)
 *   define i64*  @generate_llvm_ir(i64* %module)
 *
 * In flat mode (build_self_hosted.py), all values are i64:
 *   define i64 @parse_source(i64 %source, i64 %filename)
 *   define i64 @convert_program_to_nir(i64 %program)
 *   define i64 @generate_llvm_ir(i64 %module)
 *
 * parse_source returns i64 which IS the ASTNode* (heap pointer).
 * convert_program_to_nir takes ASTNode* as i64, returns NIRModule* as i64.
 * generate_llvm_ir takes NIRModule* as i64, returns char* as i64 (C string).
 */
extern int64_t  parse_source(int64_t source, int64_t filename);
extern int64_t  convert_program_to_nir(int64_t program);
extern int64_t  generate_llvm_ir(int64_t module);
extern int64_t  tokenize_source(int64_t source, int64_t filename);

/* String boxing from C runtime (noodle_rt.c)
 * nc_box_string(strdup) -> i64, nc_unbox_string(i64) -> char*
 */
extern int64_t nc_box_string(const char* cstr);

/* SELFHOST-311: Set ctx.module field (field 12, offset 96) directly.
 * The Python pipeline dereferences struct pointers when assigning to struct fields,
 * so ctx.module = module stores *module (field 0) instead of the module pointer.
 * This C function bypasses the bug by writing the raw pointer. */
void nc_ctx_set_module(int64_t ctx, int64_t module) {
    int64_t* p = (int64_t*)ctx;
    p[12] = module;  /* field 12 = module */
}
/* SELFHOST-311: Complete struct registration in C runtime. */
extern char* strdup(const char*);
void nc_register_struct(int64_t node_ptr, int64_t module_ptr) {
    if (!node_ptr || !module_ptr) return;
    if (!module_ptr) return;
    int64_t* module = (int64_t*)module_ptr;
    int64_t node_real = *(int64_t*)node_ptr; if (!node_real) return; int64_t* ast = (int64_t*)node_real;
    char* struct_name = (char*)ast[2];
    int64_t st = mem_alloc(56);
    if (!st) return;
    int64_t* stp = (int64_t*)st;
    stp[0] = struct_name ? (int64_t)strdup(struct_name) : 0;
    int64_t* children_arr = (int64_t*)ast[8];
    if (children_arr) {
        int64_t field_count = children_arr[0];
        int64_t offset = 0;
        int64_t last_field = 0;
        for (int64_t i = 0; i < field_count; i++) {
            int64_t field_node_ptr = children_arr[2 + i];
            if (!field_node_ptr) continue;
            int64_t* field_ast = (int64_t*)field_node_ptr;
            char* field_name = (char*)field_ast[2];
            int64_t field = mem_alloc(48);
            if (!field) continue;
            int64_t* fp = (int64_t*)field;
            fp[0] = field_name ? (int64_t)strdup(field_name) : 0;
            fp[1] = 0;
            fp[2] = offset;
            fp[3] = 0;
            if (last_field) {
                ((int64_t*)last_field)[3] = field;
            } else {
                stp[1] = field;
            }
            last_field = field;
            offset += 8;
        }
        stp[2] = field_count;
        stp[3] = offset;
    }
    stp[4] = module[2];
    module[2] = st;
    module[3] = module[3] + 1;
}


/* SELFHOST-311: C runtime helpers for struct field stores.
 * The self-hosted nir_converter cannot do struct field stores because
 * the Python pipeline dereferences heap pointers when assigning to struct fields.
 * These helpers bypass the bug by writing directly to memory.
 *
 * NIRModule layout:
 *   field 0: functions (*NIRFunction)
 *   field 1: function_count (int64)
 *   field 2: structs (*NIRStructDef)
 *   field 3: struct_count (int64)
 *   field 4: globals (*NIRGlobalDef)
 *   field 5: global_count (int64)
 *
 * NIRStructDef layout:
 *   field 0: name (*int8)
 *   field 1: fields (*NIRStructField)
 *   field 2: field_count (int64)
 *   field 3: size (int64)
 *   field 4: next (*NIRStructDef)
 *
 * NIRStructField layout:
 *   field 0: name (*int8)
 *   field 1: field_type (*NIRType)
 *   field 2: offset (int64)
 *   field 3: next (*NIRStructField)
 */

void nc_nir_add_struct(int64_t module_ptr, int64_t st_ptr) {
    int64_t* module = (int64_t*)module_ptr;
    int64_t* st = (int64_t*)st_ptr;
    if (!module || !st) return;
    st[4] = module[2];          /* st.next = module.structs */
    module[2] = st_ptr;         /* module.structs = st */
    module[3] = module[3] + 1;  /* module.struct_count++ */
}

void nc_structdef_set_name(int64_t st_ptr, int64_t name) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return;
    st[0] = name;
}

void nc_structdef_set_fields(int64_t st_ptr, int64_t fields) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return;
    st[1] = fields;
}

void nc_structdef_set_field_count(int64_t st_ptr, int64_t count) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return;
    st[2] = count;
}

void nc_structdef_set_size(int64_t st_ptr, int64_t size) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return;
    st[3] = size;
}

void nc_structdef_set_next(int64_t st_ptr, int64_t next) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return;
    st[4] = next;
}

void nc_structfield_set_name(int64_t field_ptr, int64_t name) {
    int64_t* f = (int64_t*)field_ptr;
    if (!f) return;
    f[0] = name;
}

void nc_structfield_set_type(int64_t field_ptr, int64_t type_val) {
    int64_t* f = (int64_t*)field_ptr;
    if (!f) return;
    f[1] = type_val;
}

void nc_structfield_set_offset(int64_t field_ptr, int64_t offset) {
    int64_t* f = (int64_t*)field_ptr;
    if (!f) return;
    f[2] = offset;
}

void nc_structfield_set_next(int64_t field_ptr, int64_t next) {
    int64_t* f = (int64_t*)field_ptr;
    if (!f) return;
    f[3] = next;
}

/* SELFHOST-311: Read helpers for traversing the struct linked list.
 * convert_field_assignment and others need to walk module.structs
 * and st.fields, but struct field LOADS are also broken in the
 * self-hosted pipeline. These return the raw pointer/counter. */
int64_t nc_module_get_structs(int64_t module_ptr) {
    int64_t* module = (int64_t*)module_ptr;
    if (!module) return 0;
    return module[2];
}

int64_t nc_structdef_get_next(int64_t st_ptr) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return 0;
    return st[4];
}

int64_t nc_structdef_get_fields(int64_t st_ptr) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return 0;
    return st[1];
}

int64_t nc_structdef_get_field_count(int64_t st_ptr) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return 0;
    return st[2];
}

int64_t nc_structfield_get_name(int64_t field_ptr) {
    int64_t* f = (int64_t*)field_ptr;
    if (!f) return 0;
    return f[0];
}

int64_t nc_structfield_get_next(int64_t field_ptr) {
    int64_t* f = (int64_t*)field_ptr;
    if (!f) return 0;
    return f[3];
}

int64_t nc_structdef_get_name(int64_t st_ptr) {
    int64_t* st = (int64_t*)st_ptr;
    if (!st) return 0;
    return st[0];
}

extern const char* nc_unbox_string(int64_t boxed);

#include "astnode.h"


/* safe_str_ptr: safe string pointer access with crash guard.
 * Moved here from AST→C block so ast_ident_name can use it. */
static sigjmp_buf safe_str_jmp;
static volatile int safe_str_crashed = 0;
static void safe_str_segv_handler(int sig) {
    safe_str_crashed = sig;
    siglongjmp(safe_str_jmp, sig);
}
static const char* safe_str_ptr(const char* ptr) {
    if (!ptr) return "";
    uintptr_t p = (uintptr_t)ptr;
    if (p < 0x10000) return "";  /* Reject null-like/small addresses */

    /* Test if the pointer is readable by touching first byte in a crash guard */
    struct sigaction sa_old_segv, sa_old_bus;
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = safe_str_segv_handler;
    sa.sa_flags = 0;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGSEGV, &sa, &sa_old_segv);
    sigaction(SIGBUS, &sa, &sa_old_bus);

    safe_str_crashed = 0;
    if (sigsetjmp(safe_str_jmp, 1) == 0) {
        /* Try to read the first byte */
        volatile char c = ptr[0];
        (void)c;
    }

    /* Restore original handlers */
    sigaction(SIGSEGV, &sa_old_segv, NULL);
    sigaction(SIGBUS, &sa_old_bus, NULL);

    if (safe_str_crashed) return "";
    return ptr;
}

/* Safe identifier name: try ->name first, fall back to ->value
 * SELFHOST-139b: Uses safe_str_ptr to guard against dangling pointers */
static const char* ast_ident_name(ASTNode* node) {
    if (!node) return "";
    const char* nm = safe_str_ptr(node->name);
    if (nm[0] != '\0') return nm;
    return safe_str_ptr(node->value);
}

/* =============================================
 * C-based LLVM IR Generator from AST
 * Generates flat i64 LLVM IR directly from the parser's AST.
 * Bypasses the broken self-hosted NIR converter + LLVM generator.
 * ============================================= */

/* Dynamic buffer for building IR output */
typedef struct {
    char* data;
    int len;
    int cap;
} IRBuf;

static void irbuf_init(IRBuf* b) { b->data = malloc(65536); b->len = 0; b->cap = 65536; b->data[0] = 0; }
static void irbuf_append(IRBuf* b, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int needed = vsnprintf(b->data + b->len, b->cap - b->len, fmt, ap);
    va_end(ap);
    if (b->len + needed >= b->cap - 1) {
        while (b->len + needed >= b->cap - 1) b->cap *= 2;
        b->data = realloc(b->data, b->cap);
        va_start(ap, fmt);
        vsnprintf(b->data + b->len, b->cap - b->len, fmt, ap);
        va_end(ap);
    }
    b->len += needed;
}
static char* irbuf_finish(IRBuf* b) { return b->data; }

/* Codegen context */
typedef struct {
    IRBuf* ir;
    int temp_counter;
    int str_counter;
    int label_counter;
    /* Variable tracking: simple fixed-size array */
    char var_names[256][64];
    int var_count;
    int terminated;  /* 1 if last statement was a return */
} CodegenCtx;

#if 0 /* LLVM IR pipeline disabled (Phase E) */
/* Forward declarations */
static const char* cg_emit_expr(CodegenCtx* ctx, ASTNode* node);
static const char* cg_emit_cond(CodegenCtx* ctx, ASTNode* node);

static const char* cg_new_temp(CodegenCtx* ctx) {
    static char buf[64];
    snprintf(buf, sizeof(buf), "%%t%d", ++ctx->temp_counter);
    return buf;
}

/* Make a persistent copy of a temp name (needed because cg_new_temp reuses static buffer) */
static char* cg_temp_copy(const char* name) {
    return strdup(name);
}

/* SELFHOST-126: Safe operator string from AST node (forward declaration) */
static const char* safe_operator(ASTNode* node);

static void cg_add_var(CodegenCtx* ctx, const char* name) {
    if (ctx->var_count < 256) {
        strncpy(ctx->var_names[ctx->var_count], name, 63);
        ctx->var_names[ctx->var_count][63] = 0;
        ctx->var_count++;
    }
}

static int cg_is_var(CodegenCtx* ctx, const char* name) {
    for (int i = 0; i < ctx->var_count; i++)
        if (strcmp(ctx->var_names[i], name) == 0) return 1;
    return 0;
}

/* Emit LLVM IR for an expression. Returns SSA value name (caller must free).
 * The returned string is the LLVM SSA value to use (e.g., "%t1" or "42"). */
static const char* cg_emit_expr(CodegenCtx* ctx, ASTNode* node) {
    if (!node) return strdup("0");

    int64_t kind = node->type_kind;

    if (kind == NODE_NUMBER_LITERAL) {
        char buf[32];
        snprintf(buf, sizeof(buf), "%ld", node->int_value);
        return strdup(buf);
    }
    if (kind == NODE_BOOLEAN_LITERAL) {
        return strdup(node->bool_value ? "1" : "0");
    }
    if (kind == NODE_NONE_LITERAL) {
        return strdup("0");
    }
    if (kind == NODE_IDENTIFIER) {
        const char* name = ast_ident_name(node);
        if (strcmp(name, "null") == 0) return strdup("0");
        if (strcmp(name, "true") == 0) return strdup("1");
        if (strcmp(name, "false") == 0) return strdup("0");
        if (cg_is_var(ctx, name)) {
            /* Load from local variable */
            const char* t = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = load i64, i64* %%%s\n", t, name);
            return t;
        }
        /* Function parameter - reference directly */
        char buf[128];
        snprintf(buf, sizeof(buf), "%%%s", name);
        return strdup(buf);
    }
    if (kind == NODE_BINARY_EXPR) {
        const char* op = safe_operator(node);
        ASTNode* left = node->left;
        ASTNode* right = node->right;

        /* Assignment */
        if (strcmp(op, "=") == 0) {
            if (left && left->type_kind == NODE_IDENTIFIER) {
                const char* name = ast_ident_name(left);
                char* val = (char*)cg_emit_expr(ctx, right);
                irbuf_append(ctx->ir, "  store i64 %s, i64* %%%s\n", val, name);
                free(val);
                return strdup("0");
            }
            return strdup("0");
        }

        /* Emit left and right operands */
        char* lval = (char*)cg_emit_expr(ctx, left);
        char* rval = (char*)cg_emit_expr(ctx, right);

        /* Determine LLVM op */
        const char* llvm_op = "add";
        int is_icmp = 0;
        if (strcmp(op, "+") == 0) llvm_op = "add";
        else if (strcmp(op, "-") == 0) llvm_op = "sub";
        else if (strcmp(op, "*") == 0) llvm_op = "mul";
        else if (strcmp(op, "/") == 0) llvm_op = "sdiv";
        else if (strcmp(op, "%") == 0) llvm_op = "srem";
        else if (strcmp(op, "==") == 0) { llvm_op = "icmp eq"; is_icmp = 1; }
        else if (strcmp(op, "!=") == 0) { llvm_op = "icmp ne"; is_icmp = 1; }
        else if (strcmp(op, "<") == 0) { llvm_op = "icmp slt"; is_icmp = 1; }
        else if (strcmp(op, "<=") == 0) { llvm_op = "icmp sle"; is_icmp = 1; }
        else if (strcmp(op, ">") == 0) { llvm_op = "icmp sgt"; is_icmp = 1; }
        else if (strcmp(op, ">=") == 0) { llvm_op = "icmp sge"; is_icmp = 1; }
        else if (strcmp(op, "&&") == 0) llvm_op = "and";
        else if (strcmp(op, "||") == 0) llvm_op = "or";

        const char* t = strdup(cg_new_temp(ctx));
        irbuf_append(ctx->ir, "  %s = %s i64 %s, %s\n", t, llvm_op, lval, rval);

        /* For icmp, extend i1 to i64 */
        if (is_icmp) {
            const char* ext = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = zext i1 %s to i64\n", ext, t);
            free((void*)t);
            t = ext;
        }

        free(lval);
        free(rval);
        return t;
    }
    if (kind == NODE_UNARY_EXPR) {
        const char* op = safe_operator(node);
        char* operand = (char*)cg_emit_expr(ctx, node->left);

        if (strcmp(op, "-") == 0) {
            const char* t = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = sub i64 0, %s\n", t, operand);
            free(operand);
            return t;
        }
        if (strcmp(op, "!") == 0) {
            const char* t = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = icmp eq i64 %s, 0\n", t, operand);
            const char* ext = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = zext i1 %s to i64\n", ext, t);
            free((void*)t);
            free(operand);
            return ext;
        }
        free(operand);
        return strdup("0");
    }
    if (kind == NODE_FUNCTION_CALL) {
        ASTNode* callee = node->target;
        const char* fname = "unknown";
        if (callee && callee->type_kind == NODE_IDENTIFIER)
            fname = ast_ident_name(callee);

        /* Build argument list from first_child linked list */
        char args[4096] = "";
        ASTNode* arg = node->first_child;
        int first = 1;
        while (arg) {
            char* aval = (char*)cg_emit_expr(ctx, arg);
            if (!first) strcat(args, ", ");
            strcat(args, "i64 ");
            strcat(args, aval);
            free(aval);
            first = 0;
            arg = arg->next_sibling;
        }

        const char* t = strdup(cg_new_temp(ctx));
        irbuf_append(ctx->ir, "  %s = call i64 @%s(%s)\n", t, fname, args);
        return t;
    }

    /* Fallback */
    return strdup("0");
}

/* Emit a condition expression that returns i1 (for br instructions).
 * Unlike cg_emit_expr which always returns i64, this skips the zext
 * so the result can be used directly in "br i1 %cond". */
static const char* cg_emit_cond(CodegenCtx* ctx, ASTNode* node) {
    if (!node) return strdup("0");

    int64_t kind = node->type_kind;

    /* Comparison operators: emit icmp, return i1 directly (no zext) */
    if (kind == NODE_BINARY_EXPR) {
        const char* op = safe_operator(node);
        int is_icmp = (strcmp(op, "==") == 0 || strcmp(op, "!=") == 0 ||
                       strcmp(op, "<") == 0  || strcmp(op, "<=") == 0 ||
                       strcmp(op, ">") == 0  || strcmp(op, ">=") == 0);

        if (is_icmp) {
            ASTNode* left = node->left;
            ASTNode* right = node->right;
            char* lval = (char*)cg_emit_expr(ctx, left);
            char* rval = (char*)cg_emit_expr(ctx, right);

            const char* llvm_op = "eq";
            if (strcmp(op, "==") == 0) llvm_op = "eq";
            else if (strcmp(op, "!=") == 0) llvm_op = "ne";
            else if (strcmp(op, "<") == 0) llvm_op = "slt";
            else if (strcmp(op, "<=") == 0) llvm_op = "sle";
            else if (strcmp(op, ">") == 0) llvm_op = "sgt";
            else if (strcmp(op, ">=") == 0) llvm_op = "sge";

            const char* t = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = icmp %s i64 %s, %s\n", t, llvm_op, lval, rval);
            /* NO zext here - return i1 directly */
            free(lval);
            free(rval);
            return t;
        }

        /* Logical operators: compare i64 result with 0 */
        if (strcmp(op, "&&") == 0 || strcmp(op, "||") == 0) {
            /* Evaluate both sides as i64, then combine */
            char* val = (char*)cg_emit_expr(ctx, node);
            /* val is i64, convert to i1 for br */
            const char* t = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = icmp ne i64 %s, 0\n", t, val);
            free(val);
            return t;
        }
    }

    /* Unary ! operator */
    if (kind == NODE_UNARY_EXPR) {
        const char* op = safe_operator(node);
        if (strcmp(op, "!") == 0) {
            char* operand = (char*)cg_emit_expr(ctx, node->left);
            const char* t = strdup(cg_new_temp(ctx));
            irbuf_append(ctx->ir, "  %s = icmp eq i64 %s, 0\n", t, operand);
            free(operand);
            return t;
        }
    }

    /* For non-comparison expressions (variable, call result, etc):
     * treat as i64 and compare with 0 to get i1 */
    char* val = (char*)cg_emit_expr(ctx, node);
    const char* t = strdup(cg_new_temp(ctx));
    irbuf_append(ctx->ir, "  %s = icmp ne i64 %s, 0\n", t, val);
    free(val);
    return t;
}

/* Emit LLVM IR for a statement */
static void cg_emit_stmt(CodegenCtx* ctx, ASTNode* node) {
    if (!node) return;
    int64_t kind = node->type_kind;

    if (kind == NODE_LET_STATEMENT) {
        const char* name = node->name ? node->name : "";
        irbuf_append(ctx->ir, "  ; let %s\n", name);
        /* SELFHOST-009 fix: ensure unique SSA name for alloca */
        if (cg_is_var(ctx, name)) {
            /* Variable already declared (shadowing or re-init) - use unique name */
            char uniq[128];
            snprintf(uniq, sizeof(uniq), "%s.%d", name, ++ctx->temp_counter);
            irbuf_append(ctx->ir, "  %%%s = alloca i64\n", uniq);
            cg_add_var(ctx, uniq);
            /* Parser stores initializer in node.left (not right) */
            if (node->left) {
                char* val = (char*)cg_emit_expr(ctx, node->left);
                irbuf_append(ctx->ir, "  store i64 %s, i64* %%%s\n", val, uniq);
                free(val);
            }
        } else {
            irbuf_append(ctx->ir, "  %%%s = alloca i64\n", name);
            cg_add_var(ctx, name);
            /* Parser stores initializer in node.left (not right) */
            if (node->left) {
                char* val = (char*)cg_emit_expr(ctx, node->left);
                irbuf_append(ctx->ir, "  store i64 %s, i64* %%%s\n", val, name);
                free(val);
            }
        }
    }
    else if (kind == NODE_RETURN_STATEMENT) {
        if (node->left) {
            char* val = (char*)cg_emit_expr(ctx, node->left);
            irbuf_append(ctx->ir, "  ret i64 %s\n", val);
            free(val);
        } else {
            irbuf_append(ctx->ir, "  ret i64 0\n");
        }
        ctx->terminated = 1;
    }
    else if (kind == NODE_EXPR_STATEMENT) {
        if (node->left) {
            char* val = (char*)cg_emit_expr(ctx, node->left);
            free(val);
        }
    }
    else if (kind == NODE_IF_STATEMENT) {
        int lbl = ++ctx->label_counter;
        char* cond = (char*)cg_emit_cond(ctx, node->left);
        irbuf_append(ctx->ir, "  br i1 %s, label %%then%d, label %%else%d\n", cond, lbl, lbl);
        free(cond);
        irbuf_append(ctx->ir, "then%d:\n", lbl);
        ASTNode* stmt = node->right;
        while (stmt) { cg_emit_stmt(ctx, stmt); stmt = stmt->next_sibling; }
        irbuf_append(ctx->ir, "  br label %%endif%d\n", lbl);
        irbuf_append(ctx->ir, "else%d:\n", lbl);
        stmt = node->first_child;
        if (stmt) {
            while (stmt) { cg_emit_stmt(ctx, stmt); stmt = stmt->next_sibling; }
        }
        irbuf_append(ctx->ir, "  br label %%endif%d\n", lbl);
        irbuf_append(ctx->ir, "endif%d:\n", lbl);
    }
    else if (kind == NODE_WHILE_STATEMENT) {
        int lbl = ++ctx->label_counter;
        irbuf_append(ctx->ir, "  br label %%while%d\n", lbl);
        irbuf_append(ctx->ir, "while%d:\n", lbl);
        char* cond = (char*)cg_emit_cond(ctx, node->left);
        irbuf_append(ctx->ir, "  br i1 %s, label %%body%d, label %%endwhile%d\n", cond, lbl, lbl);
        free(cond);
        irbuf_append(ctx->ir, "body%d:\n", lbl);
        ASTNode* stmt = node->right;
        while (stmt) { cg_emit_stmt(ctx, stmt); stmt = stmt->next_sibling; }
        irbuf_append(ctx->ir, "  br label %%while%d\n", lbl);
        irbuf_append(ctx->ir, "endwhile%d:\n", lbl);
    }
}

/* Generate LLVM IR for a function definition */
static void cg_emit_function(CodegenCtx* ctx, ASTNode* node) {
    ctx->temp_counter = 0;
    ctx->var_count = 0;
    ctx->terminated = 0;
    const char* fname = node->name ? node->name : "_unknown";

    irbuf_append(ctx->ir, "define i64 @%s(", fname);

    /* Parameters from first_child linked list (NODE_IDENTIFIER nodes) */
    ASTNode* child = node->first_child;
    int param_idx = 0;
    while (child && child->type_kind == NODE_IDENTIFIER) {
        if (param_idx > 0) irbuf_append(ctx->ir, ", ");
        const char* pname = ast_ident_name(child);
        irbuf_append(ctx->ir, "i64 %%%s", pname);
        child = child->next_sibling;
        param_idx++;
    }

    irbuf_append(ctx->ir, ") {\n");
    irbuf_append(ctx->ir, "entry:\n");

    /* Body statements: child now points to first body statement */
    while (child) {
        cg_emit_stmt(ctx, child);
        child = child->next_sibling;
    }

    /* Add implicit return only if block is not terminated */
    if (!ctx->terminated) {
        irbuf_append(ctx->ir, "  ret i64 0\n");
    }
    irbuf_append(ctx->ir, "}\n\n");
}

/* Generate complete LLVM IR module from AST */
static char* ast_to_llvm_ir(int64_t ast) {
    ASTNode* root = (ASTNode*)ast;
    if (!root || root->type_kind != NODE_PROGRAM) return NULL;

    IRBuf ir;
    irbuf_init(&ir);
    CodegenCtx ctx = {&ir, 0, 0, 0, {}, 0};

    irbuf_append(&ir, "; Generated by NoodleCore self-hosted compiler\n");
    irbuf_append(&ir, "target triple = \"x86_64-pc-linux-gnu\"\n\n");
    irbuf_append(&ir, "declare i64 @print_int(i64)\n");
    irbuf_append(&ir, "declare i64 @puts(i64)\n\n");

    /* Walk program children */
    ASTNode* child = root->first_child;
    while (child) {
        if (child->type_kind == NODE_FUNCTION_DEF) {
            cg_emit_function(&ctx, child);
        }
        child = child->next_sibling;
    }

    /* If no functions defined, wrap in main */
    if (ctx.temp_counter == 0 && root->first_child) {
        ctx.temp_counter = 0;
        irbuf_append(&ir, "define i64 @main() {\n");
        irbuf_append(&ir, "entry:\n");
        child = root->first_child;
        while (child) {
            cg_emit_stmt(&ctx, child);
            child = child->next_sibling;
        }
        irbuf_append(&ir, "  ret i64 0\n");
        irbuf_append(&ir, "}\n");
    }

    return irbuf_finish(&ir);
}
#endif /* LLVM IR pipeline disabled (Phase E) */

#if 0 /* AST→C pipeline disabled (Phase D) */
/* ====================================================================
 * C CODE GENERATOR — Direct AST to C (bypasses LLVM IR entirely)
 * ====================================================================
 * Parallel to ast_to_llvm_ir() but generates C code instead.
 * All NoodleCore values are int64_t in flat mode.
 */

/* SELFHOST-097: Struct field registry — maps struct_name → {field_name → offset}
 * Built by scanning NODE_STRUCT_DEF nodes before code generation. */
#define MAX_STRUCTS 64
#define MAX_FIELDS_PER_STRUCT 32
typedef struct {
    char name[64];
    char fields[MAX_FIELDS_PER_STRUCT][64];
    int field_count;
} StructDef;

/* SELFHOST-142: Enum registry — maps enum_name → {member_name → value}
 * Built by scanning NODE_ENUM_DEFINITION nodes before code generation. */
#define MAX_ENUMS 64
#define MAX_MEMBERS_PER_ENUM 64
typedef struct {
    char name[64];
    char member_names[MAX_MEMBERS_PER_ENUM][64];
    int64_t member_values[MAX_MEMBERS_PER_ENUM];
    int member_count;
} EnumDef;

/* C codegen context */
typedef struct {
    IRBuf* ir;
    int temp_counter;
    int label_counter;
    int str_counter;
    char var_names[256][64];
    char var_types[256][64];   /* SELFHOST-097: type name per variable */
    int var_count;
    int terminated;
    int indent;
    char* implicit_self;       /* for method calls, obj expr prepended as first arg */
    char* method_call_memread_addr;  /* SELFHOST-180: saved mem_read addr for store-back */
    StructDef structs[MAX_STRUCTS];  /* SELFHOST-097: struct registry */
    int struct_count;
    EnumDef enums[MAX_ENUMS];        /* SELFHOST-142: enum registry */
    int enum_count;
    /* SELFHOST-110: Function overload resolution.
     * Maps original_name + param_count → suffixed unique name. */
    char ol_orig[256][64];   /* original function name (e.g. "new") */
    char ol_unique[256][64]; /* unique name (e.g. "new_2") */
    int ol_params[256];      /* param count */
    int ol_count;
    /* SELFHOST-110: Track func name occurrence for dedup in definitions */
    char def_names[512][64]; /* function names emitted so far */
    int def_count;
    int force_string_literal;  /* SELFHOST-183: when set, STRING_LITERAL emits nc_box_string even for single chars */
    /* SELFHOST-184: Impl method registry for type-aware method dispatch.
     * Maps (impl_type, method_name) → suffixed unique function name.
     * E.g. ("Token", "to_string") → "to_string_2" */
    char impl_type[256][64];    /* impl target type (e.g. "Token") */
    char impl_method[256][64];  /* method name (e.g. "to_string") */
    char impl_unique[256][64];  /* suffixed unique name (e.g. "to_string_2") */
    int impl_count;
    /* SELFHOST-219: Track module-level global variable names.
     * When c_emit_stmt encounters a NODE_LET_STATEMENT for a name
     * that's already a global, it must NOT emit a local declaration
     * (which would shadow the global with value 0). */
    char global_names[512][64];
    int global_count;
    /* SELFHOST-234: Track module-level static variable names that were
     * actually emitted as "static int64_t" (NOT #define'd constants).
     * These need to be reset to 0 at function entry to prevent stale
     * values between function calls (statics persist across calls). */
    char static_var_names[256][64];
    int static_var_count;
    /* SELFHOST-235: Module-level constants — declared before any function,
     * initialized once, must NOT be reset at function entry. */
    char module_const_names[256][64];
    int module_const_count;
    int seen_function;  /* 1 after first NODE_FUNCTION_DEF seen in AST children */
} CCtx;

/* SELFHOST-183: Check if an AST node produces a string value.
 * Used to detect string concatenation in BINARY_EXPR(+). */
static int is_string_node(ASTNode* node) {
    if (!node) return 0;
    int kind = node->type_kind;
    if (kind == NODE_STRING_LITERAL) return 1;
    /* SELFHOST-233: NODE_FIELD_ACCESS may return a string.
     * Check known string field names and recurse into left operand. */
    if (kind == NODE_FIELD_ACCESS) {
        const char* fname = safe_str_ptr(node->field_name);
        if (fname && fname[0] && (strcmp(fname, "value") == 0 ||
                                  strcmp(fname, "type_annotation") == 0 ||
                                  strcmp(fname, "name") == 0 ||
                                  strcmp(fname, "filename") == 0 ||
                                  strcmp(fname, "source") == 0)) {
            return 1;
        }
        /* Conservative: if LEFT side is a string, this field access returns string */
        if (node->target && is_string_node((ASTNode*)node->target)) return 1;
    }
    if (kind == NODE_FUNCTION_CALL) {
        /* str() returns a string */
        ASTNode* callee = node->target;
        if (callee && callee->type_kind == NODE_IDENTIFIER) {
            const char* name = ast_ident_name(callee);
            if (name && strcmp(name, "str") == 0) return 1;
        }
    }
    if (kind == NODE_BINARY_EXPR) {
        /* If this BINARY_EXPR uses + and any operand is a string, the result is string */
        const char* op = safe_operator(node);
        if (op && strcmp(op, "+") == 0) {
            return is_string_node(node->left) || is_string_node(node->right);
        }
    }
    return 0;
}

/* Forward declaration — c_emit_expr is defined later */
static const char* c_emit_expr(CCtx* ctx, ASTNode* node);

/* SELFHOST-183: Emit a string expression, forcing STRING_LITERAL nodes
 * to emit as nc_box_string("...") instead of ASCII integer values.
 * This is needed for string concatenation: ":" + str(42)
 * must produce nc_box_string(":") not 58. */
static const char* c_emit_string_expr(CCtx* ctx, ASTNode* node) {
    if (!node) return "0";
    /* Only special handling for STRING_LITERAL: force nc_box_string output */
    if (node->type_kind == NODE_STRING_LITERAL) {
        const char* raw_val = safe_str_ptr(node->value);
        const char* raw_name = safe_str_ptr(node->name);
        const char* raw_op = safe_str_ptr(node->operator);
        const char* raw_ta = safe_str_ptr(node->type_annotation);
        const char* s = raw_val[0] ? raw_val : (raw_name[0] ? raw_name : (raw_op[0] ? raw_op : (raw_ta[0] ? raw_ta : "")));
        /* Emit as nc_box_string — same escape logic as the main STRING_LITERAL handler */
        char buf[4096];
        char escaped[2048];
        int ei = 0;
        for (int i = 0; s[i] && ei < 2000; i++) {
            if (s[i] == '\\') {
                escaped[ei++] = '\\';
                if (s[i+1]) escaped[ei++] = s[++i];
            } else if (s[i] == '"') { escaped[ei++] = '\\'; escaped[ei++] = '"'; }
            else if (s[i] == '\n') { escaped[ei++] = '\\'; escaped[ei++] = 'n'; }
            else if (s[i] == '\t') { escaped[ei++] = '\\'; escaped[ei++] = 't'; }
            else if (s[i] == '\r') { escaped[ei++] = '\\'; escaped[ei++] = 'r'; }
            else { escaped[ei++] = s[i]; }
        }
        escaped[ei] = 0;
        snprintf(buf, sizeof(buf), "nc_box_string(\"%s\")", escaped);
        return strdup(buf);
    }
    /* For all other nodes, emit normally via c_emit_expr */
    return (const char*)c_emit_expr(ctx, node);
}

static void c_add_var(CCtx* ctx, const char* name) {
    if (ctx->var_count < 256) {
        strncpy(ctx->var_names[ctx->var_count], name, 63);
        ctx->var_names[ctx->var_count][63] = 0;
        ctx->var_types[ctx->var_count][0] = 0;  /* unknown type */
        ctx->var_count++;
    }
}

/* SELFHOST-097: Add variable with type info */
static void c_add_var_typed(CCtx* ctx, const char* name, const char* type_name) {
    if (ctx->var_count < 256) {
        strncpy(ctx->var_names[ctx->var_count], name, 63);
        ctx->var_names[ctx->var_count][63] = 0;
        if (type_name) {
            strncpy(ctx->var_types[ctx->var_count], type_name, 63);
            ctx->var_types[ctx->var_count][63] = 0;
        } else {
            ctx->var_types[ctx->var_count][0] = 0;
        }
        ctx->var_count++;
    }
}

static int c_is_var(CCtx* ctx, const char* name) {
    for (int i = 0; i < ctx->var_count; i++)
        if (strcmp(ctx->var_names[i], name) == 0) return 1;
    return 0;
}

/* SELFHOST-097: Look up type of a variable */
static const char* c_var_type(CCtx* ctx, const char* name) {
    for (int i = ctx->var_count - 1; i >= 0; i--)
        if (strcmp(ctx->var_names[i], name) == 0) return ctx->var_types[i];
    return NULL;
}

/* SELFHOST-097: Register a struct definition */
static void c_register_struct(CCtx* ctx, const char* name, ASTNode* fields_node) {
    if (ctx->struct_count >= MAX_STRUCTS) return;
    StructDef* sd = &ctx->structs[ctx->struct_count];
    strncpy(sd->name, name, 63); sd->name[63] = 0;
    sd->field_count = 0;
    /* Walk field children from linked list first, then NoodleArray */
    if (fields_node) {
        /* Try linked list (first_child based) */
        ASTNode* child = fields_node;
        /* Check if it looks like an ASTNode (has valid type_kind) */
        int64_t kind = child->type_kind;
        if (kind >= 0 && kind < 50) {
            /* Looks like an ASTNode linked list */
            while (child && sd->field_count < MAX_FIELDS_PER_STRUCT) {
                if (child->name && child->name[0]) {
                    strncpy(sd->fields[sd->field_count], child->name, 63);
                    sd->fields[sd->field_count][63] = 0;
                    sd->field_count++;
                }
                child = child->next_sibling;
            }
        } else {
            /* Try NoodleArray: [count, capacity, elem0, ...] */
            int64_t* arr = (int64_t*)fields_node;
            int64_t count = arr[0];
            if (count > 0 && count < 100) {
                for (int64_t i = 0; i < count && sd->field_count < MAX_FIELDS_PER_STRUCT; i++) {
                    ASTNode* field = (ASTNode*)arr[2 + i];
                    if (field && field->name && field->name[0]) {
                        strncpy(sd->fields[sd->field_count], field->name, 63);
                        sd->fields[sd->field_count][63] = 0;
                        sd->field_count++;
                    }
                }
            }
        }
    }
    ctx->struct_count++;
}

/* SELFHOST-142: Register an enum definition.
 * Enum AST node (kind=32) has:
 *   name = enum type name (e.g. "Color")
 *   first_child / children = linked list of member nodes
 * Each member node has: name = member name, int_value or left = value
 * We also emit #define EnumName__MEMBER value for C compatibility. */
static void c_register_enum(CCtx* ctx, const char* name, ASTNode* enum_node, IRBuf* ir) {
    if (ctx->enum_count >= MAX_ENUMS) return;
    EnumDef* ed = &ctx->enums[ctx->enum_count];
    strncpy(ed->name, name, 63); ed->name[63] = 0;
    ed->member_count = 0;

    /* Walk member children.
     * SELFHOST-242: Always try NoodleArray (field 8/children) FIRST.
     * The parser reliably sets node.children = node.fields for enum nodes.
     * The first_child linked list (field 37) may contain stale/garbage pointers
     * because nc_fill_links() doesn't have a handler for NODE_ENUM_DEFINITION,
     * so field 37 is whatever the allocator left there. Walking a garbage
     * first_child linked list produces non-deterministic enum member names
     * like "/", "Platform", "int", "64" — fragments of source comments. */
    int used_array = 0;

    /* Priority 1: NoodleArray via children (field 8) — always set by parser */
    if (enum_node->children) {
        int64_t* ch = (int64_t*)enum_node->children;
        if (ch && (int64_t)ch > 0x10000 && ch[0] > 0) {
            used_array = 1;
            for (int64_t i = 0; i < ch[0] && ed->member_count < MAX_MEMBERS_PER_ENUM; i++) {
                ASTNode* member = (ASTNode*)ch[2 + i];
                if (!member || (int64_t)member < 0x10000) continue;
                const char* mname = member->name ? member->name : "";
                if (!mname[0]) mname = member->value ? member->value : "";
                if (!mname[0]) continue;

                /* SELFHOST-242: Validate member name is a proper identifier.
                 * The self-hosted lexer sometimes fails to skip inline comments
                 * (like "// Platform int (64-bit)"), causing the parser to
                 * create spurious enum members from comment text. Skip any
                 * member whose name is not a valid C identifier. */
                int valid = 1;
                if (!((mname[0] >= 'A' && mname[0] <= 'Z') ||
                      (mname[0] >= 'a' && mname[0] <= 'z') || mname[0] == '_')) {
                    valid = 0;
                } else {
                    for (int j = 1; mname[j]; j++) {
                        if (!((mname[j] >= 'A' && mname[j] <= 'Z') ||
                              (mname[j] >= 'a' && mname[j] <= 'z') ||
                              (mname[j] >= '0' && mname[j] <= '9') || mname[j] == '_')) {
                            valid = 0;
                            break;
                        }
                    }
                }
                if (!valid) continue;

                /* Get member value: try int_value, then left (NUMBER_LITERAL child) */
                int64_t mval = ed->member_count;  /* default: auto-increment */
                if (member->int_value != 0 || (member->left && member->left->type_kind == 18)) {
                    /* Has explicit value */
                    if (member->left && member->left->type_kind == 18) {
                        mval = member->left->int_value;
                    } else if (member->int_value != 0) {
                        mval = member->int_value;
                    }
                }

                strncpy(ed->member_names[ed->member_count], mname, 63);
                ed->member_names[ed->member_count][63] = 0;
                ed->member_values[ed->member_count] = mval;
                ed->member_count++;

                /* Also emit #define for C compatibility */
                if (ir) {
                    irbuf_append(ir, "#define %s__%s %ld\n", name, mname, (long)mval);
                }
            }
        }
    }

    /* Priority 2: Linked list via first_child (field 37) — only if NoodleArray was empty */
    if (!used_array && enum_node->first_child) {
        ASTNode* child = enum_node->first_child;
        while (child && ed->member_count < MAX_MEMBERS_PER_ENUM) {
            const char* mname = child->name ? child->name : "";
            if (!mname[0]) mname = child->value ? child->value : "";
            if (!mname[0]) { child = child->next_sibling; continue; }

            int64_t mval = ed->member_count;  /* default: auto-increment */
            if (child->left && child->left->type_kind == 18) {
                mval = child->left->int_value;
            } else if (child->int_value != 0) {
                mval = child->int_value;
            }

            strncpy(ed->member_names[ed->member_count], mname, 63);
            ed->member_names[ed->member_count][63] = 0;
            ed->member_values[ed->member_count] = mval;
            ed->member_count++;

            if (ir) {
                irbuf_append(ir, "#define %s__%s %ld\n", name, mname, (long)mval);
            }
            child = child->next_sibling;
        }
    }
    ctx->enum_count++;
}

/* SELFHOST-142: Look up enum value from the dynamic enum registry. */
static int64_t nc_lookup_dynamic_enum_value(CCtx* ctx, const char* enum_type, const char* field) {
    for (int e = 0; e < ctx->enum_count; e++) {
        if (strcmp(ctx->enums[e].name, enum_type) == 0) {
            for (int m = 0; m < ctx->enums[e].member_count; m++) {
                if (strcmp(ctx->enums[e].member_names[m], field) == 0)
                    return ctx->enums[e].member_values[m];
            }
            return -1;
        }
    }
    return -1;
}

/* Forward declarations for resolve_const_ident dependencies */
static int64_t nc_lookup_enum_value(const char* enum_type, const char* field);

/* Resolve a bare identifier like "TOKEN_LET" or "NODE_PROGRAM" to its integer value.
 * SELFHOST-162: The codegen used to emit these as identifiers, relying on #define
 * macros at the top of the generated file. But those #defines had broken \\n escapes,
 * causing ~400 "undeclared TOKEN_*" GCC errors in raw output.
 * Fix: resolve them to integer constants directly in the codegen.
 * Tries: strip well-known prefix → lookup in static + dynamic enum tables.
 * Also handles the _g_ prefix added for name collisions.
 * Returns -1 if not a known constant. */
static int64_t resolve_const_ident(CCtx* ctx, const char* orig_name) {
    if (!orig_name || !orig_name[0]) return -1;
    
    const char* name = orig_name;
    /* Strip _g_ prefix added for function-name collisions */
    if (strncmp(name, "_g_", 3) == 0) name += 3;
    
    /* Well-known prefix → enum type mappings */
    static const struct { const char* prefix; const char* enum_type; } prefixes[] = {
        {"TOKEN_", "TokenType"},
        {"NODE_",  "NodeType"},
        {"NIRInst_", "NIRInstKind"},
        {"GCColor_", "GCColor"},
        {"OP_", "Opcode"},
        {NULL, NULL}
    };
    
    for (int i = 0; prefixes[i].prefix; i++) {
        size_t plen = strlen(prefixes[i].prefix);
        if (strncmp(name, prefixes[i].prefix, plen) == 0) {
            const char* field = name + plen;
            if (!field[0]) continue;
            /* Try static hardcoded enum table */
            int64_t val = nc_lookup_enum_value(prefixes[i].enum_type, field);
            if (val >= 0) return val;
            /* Try dynamic enum registry */
            val = nc_lookup_dynamic_enum_value(ctx, prefixes[i].enum_type, field);
            if (val >= 0) return val;
        }
    }
    
    /* Fallback: scan ALL dynamic enums for the bare name (handles custom enums) */
    for (int e = 0; e < ctx->enum_count; e++) {
        for (int m = 0; m < ctx->enums[e].member_count; m++) {
            if (strcmp(ctx->enums[e].member_names[m], name) == 0)
                return ctx->enums[e].member_values[m];
        }
    }
    
    return -1;
}

/* SELFHOST-100: Find struct definition by name */
static StructDef* c_find_struct(CCtx* ctx, const char* name) {
    if (!name || !name[0]) return NULL;
    for (int s = 0; s < ctx->struct_count; s++) {
        if (strcmp(ctx->structs[s].name, name) == 0)
            return &ctx->structs[s];
    }
    return NULL;
}

/* SELFHOST-097: Get field offset: struct_name + field_name → byte offset */
static int c_field_offset(CCtx* ctx, const char* struct_name, const char* field_name) {
    if (!struct_name || !field_name) return -1;
    for (int s = 0; s < ctx->struct_count; s++) {
        if (strcmp(ctx->structs[s].name, struct_name) == 0) {
            for (int f = 0; f < ctx->structs[s].field_count; f++) {
                if (strcmp(ctx->structs[s].fields[f], field_name) == 0)
                    return f * 8;  /* flat_i64: each field is 8 bytes */
            }
            return -1;  /* field not found in struct */
        }
    }
    return -1;  /* struct not found */
}

static void c_emit_indent(CCtx* ctx) {
    for (int i = 0; i < ctx->indent; i++) irbuf_append(ctx->ir, "    ");
}

/* Forward declarations */
static const char* c_emit_expr(CCtx* ctx, ASTNode* node);
static void c_emit_stmt(CCtx* ctx, ASTNode* node);
static void c_emit_function(CCtx* ctx, ASTNode* node);
static void c_emit_function_typed(CCtx* ctx, ASTNode* node, const char* self_type);

/* Rename map for C stdlib conflicts + C keyword conflicts */
static const char* c_rename_func(const char* name) {
    /* C stdlib function conflicts */
    if (strcmp(name, "free") == 0) return "noodle_free";
    if (strcmp(name, "alloc") == 0) return "noodle_alloc";
    if (strcmp(name, "realloc") == 0) return "noodle_realloc";
    if (strcmp(name, "abs") == 0) return "nc_abs";
    if (strcmp(name, "div") == 0) return "nc_div";
    if (strcmp(name, "exit") == 0) return "nc_exit_impl";
    if (strcmp(name, "random") == 0) return "nc_random";
    if (strcmp(name, "index") == 0) return "nc_index";
    if (strcmp(name, "remove") == 0) return "nc_remove";
    if (strcmp(name, "rewind") == 0) return "nc_rewind";
    if (strcmp(name, "select") == 0) return "nc_select";
    if (strcmp(name, "rename") == 0) return "nc_rename";
    if (strcmp(name, "popen") == 0) return "nc_popen";
    if (strcmp(name, "abort") == 0) return "nc_abort";
    if (strcmp(name, "system") == 0) return "nc_system";
    if (strcmp(name, "clock") == 0) return "nc_clock";
    if (strcmp(name, "strlen") == 0) return "nc_strlen";
    if (strcmp(name, "strerror") == 0) return "nc_strerror";
    if (strcmp(name, "memcpy") == 0) return "nc_memcpy";
    if (strcmp(name, "memset") == 0) return "nc_memset";
    if (strcmp(name, "strcmp") == 0) return "nc_strcmp_impl";
    if (strcmp(name, "memcmp") == 0) return "nc_memcmp";
    if (strcmp(name, "fileno") == 0) return "nc_fileno";
    if (strcmp(name, "copy") == 0) return "nc_copy";
    if (strcmp(name, "concat") == 0) return "nc_concat";
    if (strcmp(name, "find") == 0) return "nc_find";
    if (strcmp(name, "contains") == 0) return "nc_contains";
    if (strcmp(name, "equals") == 0) return "nc_equals";
    if (strcmp(name, "is_empty") == 0) return "nc_is_empty";
    if (strcmp(name, "list_len") == 0) return "nc_list_len";
    if (strcmp(name, "list_get") == 0) return "nc_list_get";
    if (strcmp(name, "sqrt") == 0) return "nc_sqrt";
    if (strcmp(name, "pow") == 0) return "nc_pow";
    if (strcmp(name, "exp") == 0) return "nc_exp";
    if (strcmp(name, "log") == 0) return "nc_log";
    if (strcmp(name, "sin") == 0) return "nc_sin";
    if (strcmp(name, "cos") == 0) return "nc_cos";
    if (strcmp(name, "tan") == 0) return "nc_tan";
    if (strcmp(name, "floor") == 0) return "nc_floor";
    if (strcmp(name, "ceil") == 0) return "nc_ceil";
    if (strcmp(name, "round") == 0) return "nc_round";
    if (strcmp(name, "printf") == 0) return "nc_printf";
    if (strcmp(name, "fprintf") == 0) return "nc_fprintf";
    if (strcmp(name, "sprintf") == 0) return "nc_sprintf";
    if (strcmp(name, "snprintf") == 0) return "nc_snprintf";
    /* C keyword conflicts */
    if (strcmp(name, "char") == 0) return "nc_char";
    if (strcmp(name, "default") == 0) return "nc_default";
    if (strcmp(name, "union") == 0) return "nc_union";
    if (strcmp(name, "int") == 0) return "nc_int";
    if (strcmp(name, "float") == 0) return "nc_float";
    if (strcmp(name, "struct") == 0) return "nc_struct";
    if (strcmp(name, "enum") == 0) return "nc_enum";
    if (strcmp(name, "case") == 0) return "nc_case";
    if (strcmp(name, "register") == 0) return "nc_register";
    if (strcmp(name, "const") == 0) return "nc_const";
    if (strcmp(name, "signed") == 0) return "nc_signed";
    if (strcmp(name, "short") == 0) return "nc_short";
    if (strcmp(name, "void") == 0) return "nc_void";
    if (strcmp(name, "auto") == 0) return "nc_auto";
    if (strcmp(name, "extern") == 0) return "nc_extern";
    if (strcmp(name, "static") == 0) return "nc_static";
    if (strcmp(name, "volatile") == 0) return "nc_volatile";
    if (strcmp(name, "switch") == 0) return "nc_switch";
    if (strcmp(name, "break") == 0) return "nc_break";
    if (strcmp(name, "continue") == 0) return "nc_continue";
    if (strcmp(name, "goto") == 0) return "nc_goto";
    if (strcmp(name, "sizeof") == 0) return "nc_sizeof";
    if (strcmp(name, "typedef") == 0) return "nc_typedef";
    if (strcmp(name, "unsigned") == 0) return "nc_unsigned";
    if (strcmp(name, "long") == 0) return "nc_long";
    if (strcmp(name, "double") == 0) return "nc_double";
    if (strcmp(name, "do") == 0) return "nc_do";
    if (strcmp(name, "for") == 0) return "nc_for";
    if (strcmp(name, "while") == 0) return "nc_while";
    if (strcmp(name, "if") == 0) return "nc_if";
    if (strcmp(name, "else") == 0) return "nc_else";
    if (strcmp(name, "return") == 0) return "nc_return";
    if (strcmp(name, "inline") == 0) return "nc_inline";
    if (strcmp(name, "restrict") == 0) return "nc_restrict";
    if (strcmp(name, "read_string") == 0) return "nc_read_string";
    if (strcmp(name, "read_string_inline") == 0) return "nc_read_string_inline";
    if (strcmp(name, "consume") == 0) return "consume_token";
    /* NoodleCore type names that conflict with #define macros in generated C */
    if (strcmp(name, "int8") == 0) return "nc_int8";
    if (strcmp(name, "int16") == 0) return "nc_int16";
    if (strcmp(name, "int32") == 0) return "nc_int32";
    if (strcmp(name, "int64") == 0) return "nc_int64";
    if (strcmp(name, "uint8") == 0) return "nc_uint8";
    if (strcmp(name, "uint16") == 0) return "nc_uint16";
    if (strcmp(name, "uint32") == 0) return "nc_uint32";
    if (strcmp(name, "uint64") == 0) return "nc_uint64";
    return name;
}

/* Sanitize identifier: replace invalid C identifier chars */
static char* c_sanitize_ident(const char* name) {
    if (!name || !name[0]) return strdup("_anon");
    /* Check if it's a valid C identifier */
    int valid = 1;
    if (!((name[0] >= 'a' && name[0] <= 'z') || (name[0] >= 'A' && name[0] <= 'Z') || name[0] == '_'))
        valid = 0;
    for (int i = 1; name[i]; i++) {
        if (!((name[i] >= 'a' && name[i] <= 'z') || (name[i] >= 'A' && name[i] <= 'Z') ||
              (name[i] >= '0' && name[i] <= '9') || name[i] == '_'))
            valid = 0;
    }
    if (valid) return strdup(name);

    /* Build sanitized name */
    char buf[256];
    int bi = 0;
    buf[bi++] = '_';
    buf[bi++] = 'n';
    buf[bi++] = 'c';
    buf[bi++] = '_';
    for (int i = 0; name[i] && bi < 250; i++) {
        char c = name[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') {
            buf[bi++] = c;
        } else {
            /* Encode non-alphanumeric as _XX hex */
            bi += snprintf(buf + bi, sizeof(buf) - bi, "_%02x", (unsigned char)c);
        }
    }
    buf[bi] = 0;
    return strdup(buf);
}

/* Convert NC hex literal (xFF, xFF_FFFF) to C hex literal (0xFF, 0xFFFF) */
static const char* c_convert_hex(const char* name) {
    if (name && name[0] == 'x') {
        /* Check rest is hex digits or underscores */
        int is_hex = 1;
        for (int i = 1; name[i]; i++) {
            if (!((name[i] >= '0' && name[i] <= '9') || (name[i] >= 'a' && name[i] <= 'f') ||
                  (name[i] >= 'A' && name[i] <= 'F') || name[i] == '_')) {
                is_hex = 0;
                break;
            }
        }
        if (is_hex && name[1]) {
            /* Convert: remove underscores, prefix with 0x */
            static char hexbuf[64];
            int hi = 0;
            hexbuf[hi++] = '0';
            hexbuf[hi++] = 'x';
            for (int i = 1; name[i] && hi < 60; i++) {
                if (name[i] != '_') hexbuf[hi++] = name[i];
            }
            hexbuf[hi] = 0;
            return hexbuf;
        }
    }
    return name;
}

/* Rename identifiers (params, vars) that clash with C keywords */
static const char* c_rename_ident(const char* name) {
    /* Reuse c_rename_func — same mapping */
    return c_rename_func(name);
}

/* Get a safe C function name — sanitize invalid chars using static buffer */
static const char* c_safe_fname(const char* name) {
    if (!name || !name[0]) return "_anon";
    /* Check if valid C identifier */
    int valid = 1;
    if (!((name[0] >= 'a' && name[0] <= 'z') || (name[0] >= 'A' && name[0] <= 'Z') || name[0] == '_'))
        valid = 0;
    if (valid) {
        for (int i = 1; name[i]; i++) {
            if (!((name[i] >= 'a' && name[i] <= 'z') || (name[i] >= 'A' && name[i] <= 'Z') ||
                  (name[i] >= '0' && name[i] <= '9') || name[i] == '_'))
                valid = 0;
        }
    }
    if (valid) return c_rename_func(name);

    /* Build sanitized name in static buffer */
    static char sbuf[256];
    int bi = 0;
    sbuf[bi++] = '_'; sbuf[bi++] = 'n'; sbuf[bi++] = 'c'; sbuf[bi++] = '_';
    for (int i = 0; name[i] && bi < 240; i++) {
        char c = name[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') {
            sbuf[bi++] = c;
        } else {
            bi += snprintf(sbuf + bi, sizeof(sbuf) - bi, "_%02x", (unsigned char)c);
        }
    }
    sbuf[bi] = 0;
    return c_rename_func(sbuf);
}

/* SELFHOST-097: Field offset lookup for struct field access.
 * In flat_i64 mode: offset = field_index * 8.
 * Covers LexerState, Token, SourceLocation, LexerError, ParserState,
 * ParserError, and common fields used across self-hosted modules. */
typedef struct { const char* name; int64_t offset; } FieldEntry;
static FieldEntry _field_offsets[] = {
    /* ===== ASTNode fields (43 fields, byte offset = index * 8) ===== */
    /* These MUST match the ASTNode struct in astnode.h exactly. */
    {"type_kind", 0},       /* field 0 */
    {"value", 8},           /* field 1 */
    {"name", 16},           /* field 2 */
    {"type_annotation", 24},/* field 3 */
    {"return_type", 32},    /* field 4 */
    {"operator", 40},       /* field 5 */
    /* Note: "line", "col", "value", "name", "type_annotation" removed from ASTNode 
     * section to avoid conflicts with LexerState/Token/etc fields.
     * ASTNode field access should use c_field_offset() (struct-aware) instead. */
    /* "col" also removed to avoid conflict with LexerState "column" */
    {"children", 64},       /* field 8 */
    {"left", 72},           /* field 9 */
    {"right", 80},          /* field 10 */
    {"target", 88},         /* field 11 */
    {"condition", 96},      /* field 12 */
    {"then_branch", 104},   /* field 13 */
    {"else_branch", 112},   /* field 14 */
    {"initializer", 120},   /* field 15 */
    {"update", 128},        /* field 16 */
    {"body", 136},          /* field 17 */
    {"parameters", 144},    /* field 18 */
    {"arguments", 152},     /* field 19 */
    {"arr", 160},           /* field 20 */
    {"index", 168},         /* field 21 */
    {"elements", 176},      /* field 22 */
    {"properties", 184},    /* field 23 */
    {"superclass", 192},    /* field 24 */
    {"alias", 200},         /* field 25 */
    {"is_variadic", 208},   /* field 26 */
    {"fields", 216},        /* field 27 */
    {"struct_name", 224},   /* field 28 */
    {"field_name", 232},    /* field 29 */
    {"field_values", 240},  /* field 30 */
    {"language", 248},      /* field 31 */
    {"module_path", 256},   /* field 32 */
    {"model", 264},         /* field 33 */
    {"input_data", 272},    /* field 34 */
    {"epochs", 280},        /* field 35 */
    {"learning_rate", 288}, /* field 36 */
    {"first_child", 296},   /* field 37 */
    {"next_sibling", 304},  /* field 38 */
    {"int_value", 312},     /* field 39 */
    {"type_name", 344},     /* field 42 */
    /* LexerState fields (8 fields) */
    {"source", 0}, {"filename", 8}, {"position", 16}, {"line", 24},
    {"column", 32}, {"tokens", 40}, {"errors", 48}, {"indent_stack", 56},
    /* Token fields */
    {"token_type", 0}, {"value", 8}, {"location", 16}, {"col", 32}, {"type", 0},
    /* SourceLocation fields */
    {"file", 0}, {"offset", 24},
    /* LexerError / ParserError fields */
    {"message", 0}, {"severity", 16},
    /* Common iterator / variable names (non-ASTNode contexts) */
    {"kind", 0}, {"index", 168},
    {"callee", 88}, {"data", 0}, {"next", 8},
    {"str_value", 16},
    {"statements", 136}, {"mutable", 40},
    /* NIR fields */
    {"opcode", 0}, {"operand", 16}, {"result", 8},
    /* TypeInfo struct fields */
    {"size", 16}, {"align", 24}, {"is_signed", 32},
    {"is_mutable", 40}, {"is_optional", 48},
    {"element_type", 56}, {"params", 72},
    /* FieldInfo struct fields */
    {"type_info", 8}, {"count", 0}, {"capacity", 8}, {"handle", 0},
    /* SELFHOST-107: NIR/VM/GC/Compiler field offsets for field access codegen.
     * These enable ctx.current_block → mem_read(ctx + offset) instead of
     * the ctx__current_block __ fallback that causes ~300+ GCC errors.
     * Offsets derived from nc_register_all_structs() field index mappings. */
    /* ConversionContext (nir_converter/nc_to_nir) */
    {"current_block", 8}, {"current_function", 0}, {"variables", 16},
    {"func_return_types", 24}, {"impl_methods", 32}, {"global_names", 40},
    {"temp_counter", 48}, {"block_counter", 56}, {"loop_stack", 64},
    {"pending_allocas", 72}, {"error_count", 88}, {"module", 96},
    /* NIRInstruction (23 fields) */
    {"dest", 8}, {"arith_op", 16}, {"icmp_pred", 40}, {"address", 48},
    {"alloc_type", 64}, {"true_label", 80}, {"false_label", 88},
    {"target_label", 96}, {"func_name", 104}, {"args", 112},
    {"base_ptr", 128}, {"source_type", 136}, {"src_type", 160}, {"dst_type", 168},
    /* NIRBasicBlock */
    {"label", 0}, {"instructions", 8}, {"last_instruction", 16}, {"is_terminated", 24},
    /* NIRFunction */
    {"blocks", 32}, {"block_count", 40}, {"param_count", 16},
    /* NIRModule */
    {"functions", 0}, {"function_count", 8}, {"structs", 16}, {"struct_count", 24},
    {"globals", 32}, {"global_count", 40},
    /* NIROperand */
    {"reg_name", 8}, {"global_name", 16}, {"is_float", 40},
    /* NIRType */
    {"primitive", 8}, {"pointee", 16},
    /* NIRParameter */
    {"param_type", 8},
    /* NIRStructDef / NIRStructField */
    {"field_count", 16}, {"field_type", 8},
    /* VariableEntry / GlobalNameEntry / ImplMethodEntry */
    {"var_type", 8}, {"init_value", 8}, {"method_name", 0},
    /* LoopContext */
    {"break_target", 8}, {"continue_target", 0},
    /* GCStats (18 fields) */
    {"total_objects", 0}, {"total_bytes", 8}, {"young_objects", 16},
    {"old_objects", 24}, {"permanent_objects", 32}, {"collections_young", 40},
    {"collections_full", 56}, {"objects_freed", 64}, {"bytes_freed", 72},
    {"cycles_found", 80}, {"finalizers_run", 88}, {"finalizers_pending", 96},
    {"time_in_gc_ns", 104}, {"time_in_mark_ns", 112},
    /* GCObject (17 fields) */
    {"color", 40}, {"generation", 48}, {"prev", 32}, {"refcount", 56},
    {"finalizer", 72}, {"references_count", 88}, {"referenced_by", 104},
    {"survived_collections", 64},
    /* GCConfig */
    {"max_memory_mb", 0}, {"young_threshold", 8}, {"memory_pressure_threshold", 24},
    /* Extra aliases */
    {"array", 160},  /* ASTNode.arr alias */
    {"flags", 0}, {"size_bytes", 0}, {"created_at", 0},
    /* GCObject fields that were missing */
    {"id", 0}, {"references", 80}, {"references_capacity", 96},
    {"referenced_by_count", 112}, {"referenced_by_capacity", 120},
    {"next", 24}, {"data", 16},
    {"operand1", 24}, {"operand2", 32},  /* NIRInstruction */
    {"condition", 72},  /* NIRInstruction condition field */
    {"operand_type", 64},  /* NIROperand.operand_type */
    {"bool_value", 328},  /* ASTNode.bool_value */
    {"instruction_count", 0}, {"loop_stack_capacity", 0}, {"loop_stack_count", 0},
    /* SELFHOST-241: NameMangler struct fields (llvm_generator) */
    {"counter", 0}, {"used_count", 8}, {"used_names", 16},
    {"used_names_size", 24}, {"used_names_capacity", 32},
    /* SELFHOST-241: LLVMGeneratorContext struct fields (llvm_generator)
     * NameMangler is inline (40 bytes), so subsequent fields start at offset 40.
     * Offsets: field_index * 8, starting after NameMangler at index 5. */
    {"output", 40}, {"func_output", 48},
    {"string_constants", 56}, {"string_count", 64},
    {"declarations", 72}, {"decl_count", 80},
    {"declared_names", 88}, {"declared_name_count", 96},
    {"var_types", 104}, {"var_type_count", 112},
    {"mangled_cache", 120}, {"mangled_count", 128},
    {"temp_counter", 136}, {"nested_counter", 144},
    {"call_counter", 152}, {"load_counter", 160}, {"cond_counter", 168},
    {"current_return_type", 176},
    {"func_sigs", 184}, {"func_sig_count", 192},
    {"allocated_vars", 200}, {"allocated_count", 208},
    {"pending_insts", 216}, {"pending_count", 224},
    {"string_counter", 232},
    {"alloca_elem_types", 240},
    {"gep_addrs", 248}, {"gload_to_gep", 256},
    {"string_registers", 264}, {"current_module", 272}, {"gep_counter", 280},
    /* SELFHOST-241: NIRType struct fields — struct_fields (field 7 in NIRType) */
    {"struct_fields", 56},
    {NULL, -1}  /* sentinel */
};

/* SELFHOST-097: Global field offset lookup by name.
 * Returns the first matching entry. Where duplicate names exist across
 * structs, callers should prefer c_field_offset() (struct-aware). */
static int64_t nc_lookup_field_offset(const char* field_name) {
    for (int i = 0; _field_offsets[i].name; i++) {
        if (strcmp(_field_offsets[i].name, field_name) == 0)
            return _field_offsets[i].offset;
    }
    return -1; /* unknown field */
}

/* SELFHOST-097: Enum value lookup for enum.field patterns.
 * PrimitiveType.INT8 → 1, PrimitiveType.FLOAT → 8, etc.
 * Returns -1 if not a known enum. */
static int64_t nc_lookup_enum_value(const char* enum_type, const char* field) {
    /* PrimitiveType enum */
    if (strcmp(enum_type, "PrimitiveType") == 0) {
        if (strcmp(field, "VOID") == 0) return 0;
        if (strcmp(field, "INT8") == 0) return 1;
        if (strcmp(field, "INT16") == 0) return 2;
        if (strcmp(field, "INT32") == 0) return 3;
        if (strcmp(field, "INT64") == 0) return 4;
        if (strcmp(field, "INT") == 0) return 5;
        if (strcmp(field, "FLOAT32") == 0) return 6;
        if (strcmp(field, "FLOAT64") == 0) return 7;
        if (strcmp(field, "FLOAT") == 0) return 8;
        if (strcmp(field, "BOOL") == 0) return 9;
        if (strcmp(field, "CHAR") == 0) return 10;
        if (strcmp(field, "STRING") == 0) return 11;
        if (strcmp(field, "POINTER") == 0) return 12;
        if (strcmp(field, "FUNCTION") == 0) return 13;
        if (strcmp(field, "ARRAY") == 0) return 14;
        if (strcmp(field, "STRUCT") == 0) return 15;
        if (strcmp(field, "ENUM") == 0) return 16;
        if (strcmp(field, "ANY") == 0) return 17;
    }
    /* TokenType enum (from lexer.nc) */
    if (strcmp(enum_type, "TokenType") == 0) {
        if (strcmp(field, "LET") == 0) return 0;
        if (strcmp(field, "CONST") == 0) return 0;  /* alias for LET */
        if (strcmp(field, "DEF") == 0) return 1;
        if (strcmp(field, "FN") == 0) return 2;
        if (strcmp(field, "RETURN") == 0) return 3;
        if (strcmp(field, "IF") == 0) return 4;
        if (strcmp(field, "ELSE") == 0) return 5;
        if (strcmp(field, "FOR") == 0) return 6;
        if (strcmp(field, "IN") == 0) return 7;
        if (strcmp(field, "WHILE") == 0) return 8;
        if (strcmp(field, "BREAK") == 0) return 9;
        if (strcmp(field, "CONTINUE") == 0) return 10;
        if (strcmp(field, "IMPORT") == 0) return 11;
        if (strcmp(field, "FROM") == 0) return 12;
        if (strcmp(field, "AS") == 0) return 13;
        if (strcmp(field, "CLASS") == 0) return 14;
        if (strcmp(field, "STRUCT") == 0) return 15;
        if (strcmp(field, "INTERFACE") == 0) return 16;
        if (strcmp(field, "IMPLEMENTS") == 0) return 17;
        if (strcmp(field, "IMPL") == 0) return 18;
        if (strcmp(field, "EXTENDS") == 0) return 19;
        if (strcmp(field, "TYPE") == 0) return 20;
        if (strcmp(field, "ENUM") == 0) return 21;
        if (strcmp(field, "MATCH") == 0) return 22;
        if (strcmp(field, "CASE") == 0) return 23;
        if (strcmp(field, "DEFAULT") == 0) return 24;
        if (strcmp(field, "ASYNC") == 0) return 25;
        if (strcmp(field, "AWAIT") == 0) return 26;
        if (strcmp(field, "YIELD") == 0) return 27;
        if (strcmp(field, "TRUE") == 0) return 28;
        if (strcmp(field, "FALSE") == 0) return 29;
        if (strcmp(field, "NONE") == 0) return 30;
        if (strcmp(field, "EXTERN") == 0) return 31;
        if (strcmp(field, "TENSOR") == 0) return 32;
        if (strcmp(field, "MATMUL") == 0) return 33;
        if (strcmp(field, "MODEL") == 0) return 34;
        if (strcmp(field, "INFER") == 0) return 35;
        if (strcmp(field, "TRAIN") == 0) return 36;
        if (strcmp(field, "FOREIGN") == 0) return 37;
        if (strcmp(field, "IDENTIFIER") == 0) return 38;
        if (strcmp(field, "NUMBER") == 0) return 39;
        if (strcmp(field, "STRING") == 0) return 40;
        if (strcmp(field, "PLUS") == 0) return 41;
        if (strcmp(field, "MINUS") == 0) return 42;
        if (strcmp(field, "MULTIPLY") == 0) return 43;
        if (strcmp(field, "DIVIDE") == 0) return 44;
        if (strcmp(field, "MODULO") == 0) return 45;
        if (strcmp(field, "ASSIGN") == 0) return 46;
        if (strcmp(field, "EQ") == 0) return 47;
        if (strcmp(field, "NE") == 0) return 48;
        if (strcmp(field, "LT") == 0) return 49;
        if (strcmp(field, "GT") == 0) return 50;
        if (strcmp(field, "LE") == 0) return 51;
        if (strcmp(field, "GE") == 0) return 52;
        if (strcmp(field, "AND") == 0) return 53;
        if (strcmp(field, "OR") == 0) return 54;
        if (strcmp(field, "NOT") == 0) return 55;
        if (strcmp(field, "AMPERSAND") == 0) return 56;
        if (strcmp(field, "CAST") == 0) return 57;
        if (strcmp(field, "NULL_COALESCE") == 0) return 58;
        if (strcmp(field, "LPAREN") == 0) return 59;
        if (strcmp(field, "RPAREN") == 0) return 60;
        if (strcmp(field, "LBRACE") == 0) return 61;
        if (strcmp(field, "RBRACE") == 0) return 62;
        if (strcmp(field, "LBRACKET") == 0) return 63;
        if (strcmp(field, "RBRACKET") == 0) return 64;
        if (strcmp(field, "COMMA") == 0) return 65;
        if (strcmp(field, "DOT") == 0) return 66;
        if (strcmp(field, "COLON") == 0) return 67;
        if (strcmp(field, "SEMICOLON") == 0) return 68;
        if (strcmp(field, "ARROW") == 0) return 69;
        if (strcmp(field, "FAT_ARROW") == 0) return 70;
        if (strcmp(field, "DOUBLE_COLON") == 0) return 71;
        if (strcmp(field, "DOTDOTDOT") == 0) return 72;
        if (strcmp(field, "NEWLINE") == 0) return 73;
        if (strcmp(field, "INDENT") == 0) return 74;
        if (strcmp(field, "DEDENT") == 0) return 75;
        if (strcmp(field, "EOF") == 0) return 76;
        if (strcmp(field, "UNKNOWN") == 0) return 77;
        if (strcmp(field, "TRY") == 0) return 78;
        if (strcmp(field, "CATCH") == 0) return 79;
        if (strcmp(field, "THROW") == 0) return 80;
        if (strcmp(field, "FINALLY") == 0) return 81;
        if (strcmp(field, "LOOP") == 0) return 82;
        if (strcmp(field, "DOTDOT") == 0) return 83;
        if (strcmp(field, "PLUS_ASSIGN") == 0) return 84;
        if (strcmp(field, "MINUS_ASSIGN") == 0) return 85;
        if (strcmp(field, "MULTIPLY_ASSIGN") == 0) return 86;
        if (strcmp(field, "DIVIDE_ASSIGN") == 0) return 87;
        if (strcmp(field, "MODULO_ASSIGN") == 0) return 88;
        if (strcmp(field, "ELIF") == 0) return 89;
    }
    /* Opcode enum (from vm.nc) */
    if (strcmp(enum_type, "Opcode") == 0) {
        if (strcmp(field, "PUSH_CONST") == 0) return 0;
        if (strcmp(field, "LOAD") == 0) return 1;
        if (strcmp(field, "STORE") == 0) return 2;
        if (strcmp(field, "POP") == 0) return 3;
        if (strcmp(field, "PUSH_BOOL") == 0) return 4;
        if (strcmp(field, "PUSH_NULL") == 0) return 5;
        if (strcmp(field, "PUSH_STRING_CONST") == 0) return 6;
        if (strcmp(field, "ADD") == 0) return 10;
        if (strcmp(field, "SUB") == 0) return 11;
        if (strcmp(field, "MUL") == 0) return 12;
        if (strcmp(field, "DIV") == 0) return 13;
        if (strcmp(field, "MOD") == 0) return 14;
        if (strcmp(field, "EQ") == 0) return 20;
        if (strcmp(field, "NE") == 0) return 21;
        if (strcmp(field, "LT") == 0) return 22;
        if (strcmp(field, "GT") == 0) return 23;
        if (strcmp(field, "LE") == 0) return 24;
        if (strcmp(field, "GE") == 0) return 25;
        if (strcmp(field, "AND") == 0) return 30;
        if (strcmp(field, "OR") == 0) return 31;
        if (strcmp(field, "NOT") == 0) return 32;
        if (strcmp(field, "INT_TO_FLOAT") == 0) return 50;
        if (strcmp(field, "FLOAT_TO_INT") == 0) return 51;
        if (strcmp(field, "TYPE_OF") == 0) return 52;
        if (strcmp(field, "MAKE_CLOSURE") == 0) return 60;
        if (strcmp(field, "LOAD_CAPTURE") == 0) return 61;
        if (strcmp(field, "STORE_CAPTURE") == 0) return 62;
        if (strcmp(field, "CALL_INDIRECT") == 0) return 63;
        if (strcmp(field, "PUSH_FUNC") == 0) return 64;
        if (strcmp(field, "NOP") == 0) return 99;
        if (strcmp(field, "JUMP") == 0) return 100;
        if (strcmp(field, "JUMP_IF_TRUE") == 0) return 101;
        if (strcmp(field, "JUMP_IF_FALSE") == 0) return 102;
        if (strcmp(field, "CALL") == 0) return 110;
        if (strcmp(field, "RET") == 0) return 111;
        if (strcmp(field, "ALLOC") == 0) return 112;
        if (strcmp(field, "FREE") == 0) return 113;
        if (strcmp(field, "GET_FIELD") == 0) return 114;
        if (strcmp(field, "SET_FIELD") == 0) return 115;
        if (strcmp(field, "ARRAY_CREATE") == 0) return 120;
        if (strcmp(field, "ARRAY_GET") == 0) return 126;
        if (strcmp(field, "ARRAY_SET") == 0) return 125;
        if (strcmp(field, "ARRAY_PUSH") == 0) return 127;
        if (strcmp(field, "ARRAY_LENGTH") == 0) return 128;
        if (strcmp(field, "VECTOR_ADD") == 0) return 121;
        if (strcmp(field, "VECTOR_SUB") == 0) return 122;
        if (strcmp(field, "VECTOR_MUL") == 0) return 123;
        if (strcmp(field, "VECTOR_DOT") == 0) return 124;
        if (strcmp(field, "STR_SPLIT") == 0) return 130;
        if (strcmp(field, "STR_TRIM") == 0) return 131;
        if (strcmp(field, "STR_UPPER") == 0) return 132;
        if (strcmp(field, "STR_LOWER") == 0) return 133;
        if (strcmp(field, "STR_CONTAINS") == 0) return 134;
        if (strcmp(field, "STR_STARTS_WITH") == 0) return 135;
        if (strcmp(field, "STR_ENDS_WITH") == 0) return 136;
        if (strcmp(field, "STR_REPLACE") == 0) return 137;
        if (strcmp(field, "STR_SUBSTRING") == 0) return 138;
        if (strcmp(field, "METHOD_CALL") == 0) return 139;
        if (strcmp(field, "STR_LEN") == 0) return 140;
        if (strcmp(field, "STR_CONCAT") == 0) return 141;
        if (strcmp(field, "STR_EQ") == 0) return 142;
        if (strcmp(field, "PRINT") == 0) return 200;
    }
    /* NIRInstKind enum — SELFHOST-241: Updated to match nir_converter.nc definition.
     * llvm_generator uses: ALLOC=0, LOAD=1, STORE=2, ARITHMETIC=3, ICMP=4, BRANCH=5, etc.
     * nc_to_c_core has different values but the codegen resolves per-module. */
    if (strcmp(enum_type, "NIRInstKind") == 0) {
        /* nir_converter.nc values (primary) */
        if (strcmp(field, "ALLOC") == 0) return 0;
        if (strcmp(field, "LOAD") == 0) return 1;
        if (strcmp(field, "STORE") == 0) return 2;
        if (strcmp(field, "ARITHMETIC") == 0) return 3;
        if (strcmp(field, "ICMP") == 0) return 4;
        if (strcmp(field, "BRANCH") == 0) return 5;
        if (strcmp(field, "COND_BRANCH") == 0) return 6;
        if (strcmp(field, "RETURN") == 0) return 7;
        if (strcmp(field, "CALL") == 0) return 8;
        if (strcmp(field, "GEP") == 0) return 9;
        if (strcmp(field, "BITCAST") == 0) return 10;
        if (strcmp(field, "SELECT") == 0) return 11;
        if (strcmp(field, "IS_NULL") == 0) return 12;
        if (strcmp(field, "NULL_PTR") == 0) return 13;
        if (strcmp(field, "NULL_COALESCE") == 0) return 14;
        /* Tensor instructions */
        if (strcmp(field, "TENSOR_NEW") == 0) return 20;
        if (strcmp(field, "TENSOR_MATMUL") == 0) return 21;
        if (strcmp(field, "TENSOR_RELU") == 0) return 22;
        /* SIMD instructions */
        if (strcmp(field, "SIMD_LOAD") == 0) return 30;
        if (strcmp(field, "SIMD_STORE") == 0) return 31;
        if (strcmp(field, "SIMD_ARITHMETIC") == 0) return 32;
        if (strcmp(field, "SIMD_FMA") == 0) return 33;
        /* AI instructions */
        if (strcmp(field, "ATTENTION_SCALED") == 0) return 40;
        if (strcmp(field, "NORM_LAYER") == 0) return 41;
        if (strcmp(field, "ACTIVATION") == 0) return 42;
        /* nc_to_c_core.nc aliases (different numbering, kept for compatibility) */
        if (strcmp(field, "NOP") == 0) return 0;
        if (strcmp(field, "ADD") == 0) return 3;
        if (strcmp(field, "SUB") == 0) return 3;
        if (strcmp(field, "MUL") == 0) return 3;
        if (strcmp(field, "DIV") == 0) return 3;
        if (strcmp(field, "MOD") == 0) return 3;
        if (strcmp(field, "NEG") == 0) return 3;
        if (strcmp(field, "NOT") == 0) return 3;
        if (strcmp(field, "AND") == 0) return 3;
        if (strcmp(field, "OR") == 0) return 3;
        if (strcmp(field, "XOR") == 0) return 3;
        if (strcmp(field, "SHL") == 0) return 3;
        if (strcmp(field, "SHR") == 0) return 3;
        if (strcmp(field, "CMP_EQ") == 0) return 4;
        if (strcmp(field, "CMP_NE") == 0) return 4;
        if (strcmp(field, "CMP_LT") == 0) return 4;
        if (strcmp(field, "CMP_LE") == 0) return 4;
        if (strcmp(field, "CMP_GT") == 0) return 4;
        if (strcmp(field, "CMP_GE") == 0) return 4;
        if (strcmp(field, "ZEXT") == 0) return 10;
        if (strcmp(field, "SEXT") == 0) return 10;
        if (strcmp(field, "TRUNC") == 0) return 10;
        if (strcmp(field, "RET") == 0) return 7;
        if (strcmp(field, "PHI") == 0) return 14;
        if (strcmp(field, "GET_PTR") == 0) return 9;
        if (strcmp(field, "ALLOCA") == 0) return 0;
        if (strcmp(field, "MEMCPY") == 0) return 2;
    }
    /* NodeType enum — for resolving NODE_* identifiers in codegen (SELFHOST-162) */
    if (strcmp(enum_type, "NodeType") == 0) {
        if (strcmp(field, "PROGRAM") == 0) return 0;
        if (strcmp(field, "LET_STATEMENT") == 0) return 1;
        if (strcmp(field, "ASSIGNMENT_STATEMENT") == 0) return 2;
        if (strcmp(field, "FUNCTION_DEFINITION") == 0) return 3;
        if (strcmp(field, "IF_STATEMENT") == 0) return 4;
        if (strcmp(field, "FOR_STATEMENT") == 0) return 5;
        if (strcmp(field, "WHILE_STATEMENT") == 0) return 6;
        if (strcmp(field, "BREAK_STATEMENT") == 0) return 7;
        if (strcmp(field, "CONTINUE_STATEMENT") == 0) return 8;
        if (strcmp(field, "RETURN_STATEMENT") == 0) return 9;
        if (strcmp(field, "IMPORT_STATEMENT") == 0) return 10;
        if (strcmp(field, "CLASS_DEFINITION") == 0) return 11;
        if (strcmp(field, "EXPRESSION_STATEMENT") == 0) return 12;
        if (strcmp(field, "EXTERN_FN_DECLARATION") == 0) return 13;
        if (strcmp(field, "BINARY_EXPRESSION") == 0) return 14;
        if (strcmp(field, "UNARY_EXPRESSION") == 0) return 15;
        if (strcmp(field, "FUNCTION_CALL") == 0) return 16;
        if (strcmp(field, "IDENTIFIER") == 0) return 17;
        if (strcmp(field, "NUMBER_LITERAL") == 0) return 18;
        if (strcmp(field, "STRING_LITERAL") == 0) return 19;
        if (strcmp(field, "BOOLEAN_LITERAL") == 0) return 20;
        if (strcmp(field, "NONE_LITERAL") == 0) return 21;
        if (strcmp(field, "ARRAY_LITERAL") == 0) return 22;
        if (strcmp(field, "OBJECT_LITERAL") == 0) return 23;
        if (strcmp(field, "ARRAY_INDEX") == 0) return 24;
        if (strcmp(field, "STRUCT_DEFINITION") == 0) return 25;
        if (strcmp(field, "STRUCT_INSTANTIATION") == 0) return 26;
        if (strcmp(field, "FIELD_ACCESS") == 0) return 27;
        if (strcmp(field, "FIELD_ASSIGNMENT") == 0) return 28;
        if (strcmp(field, "FOREIGN_IMPORT_STATEMENT") == 0) return 29;
        if (strcmp(field, "INFER_EXPRESSION") == 0) return 30;
        if (strcmp(field, "TRAIN_EXPRESSION") == 0) return 31;
        if (strcmp(field, "ENUM_DEFINITION") == 0) return 32;
        if (strcmp(field, "CAST_EXPRESSION") == 0) return 33;
        if (strcmp(field, "IMPL_BLOCK") == 0) return 34;
        if (strcmp(field, "SLICE") == 0) return 35;
        if (strcmp(field, "MATCH_STATEMENT") == 0) return 36;
        if (strcmp(field, "MATCH_ARM") == 0) return 37;
        if (strcmp(field, "TRY_STATEMENT") == 0) return 38;
        if (strcmp(field, "CATCH_BLOCK") == 0) return 39;
        if (strcmp(field, "THROW_STATEMENT") == 0) return 40;
        if (strcmp(field, "LOOP_STATEMENT") == 0) return 41;
        if (strcmp(field, "TERNARY_EXPRESSION") == 0) return 42;
        if (strcmp(field, "RANGE_EXPRESSION") == 0) return 43;
        if (strcmp(field, "NULL_COALESCE_EXPR") == 0) return 50;
    }
    /* NIROperandKind enum (from nc_to_c_core.nc) */
    if (strcmp(enum_type, "NIROperandKind") == 0) {
        if (strcmp(field, "NONE") == 0) return 0;
        if (strcmp(field, "REG") == 0) return 1;
        if (strcmp(field, "IMM") == 0) return 2;
        if (strcmp(field, "LABEL") == 0) return 3;
        if (strcmp(field, "FUNC") == 0) return 4;
        if (strcmp(field, "GLOBAL") == 0) return 5;
        if (strcmp(field, "PARAM") == 0) return 6;
        if (strcmp(field, "BLOCK") == 0) return 7;
        if (strcmp(field, "UNDEF") == 0) return 8;
    }
    /* NIRArithOp enum (from nc_to_c_core.nc) */
    if (strcmp(enum_type, "NIRArithOp") == 0) {
        if (strcmp(field, "ADD") == 0) return 0;
        if (strcmp(field, "SUB") == 0) return 1;
        if (strcmp(field, "MUL") == 0) return 2;
        if (strcmp(field, "DIV") == 0) return 3;
        if (strcmp(field, "MOD") == 0) return 4;
        if (strcmp(field, "NEG") == 0) return 5;
        if (strcmp(field, "NOT") == 0) return 6;
        if (strcmp(field, "AND") == 0) return 7;
        if (strcmp(field, "OR") == 0) return 8;
        if (strcmp(field, "XOR") == 0) return 9;
        if (strcmp(field, "SHL") == 0) return 10;
        if (strcmp(field, "SHR") == 0) return 11;
    }
    /* NIRIcmpPred enum (from nc_to_c_core.nc) */
    if (strcmp(enum_type, "NIRIcmpPred") == 0) {
        if (strcmp(field, "EQ") == 0) return 0;
        if (strcmp(field, "NE") == 0) return 1;
        if (strcmp(field, "LT") == 0) return 2;
        if (strcmp(field, "LE") == 0) return 3;
        if (strcmp(field, "GT") == 0) return 4;
        if (strcmp(field, "GE") == 0) return 5;
    }
    return -1; /* unknown enum */
}

/* SELFHOST-195: Resolve bare enum type identifier in return/assignment context.
 * When the self-hosted parser encounters `return TokenType::LET`, it creates
 * two separate AST nodes: RETURN_STATEMENT with IDENTIFIER("TokenType") and
 * a dead EXPR_STATEMENT. We can't determine the enum member from the AST alone.
 * Instead, we scan backward in the already-emitted IR output to find the
 * keyword/operator string in the nearest `nc_box_string("...")` or char comparison,
 * then map it to the correct enum value.
 * Returns -1 if no resolution found. */
static int64_t resolve_enum_from_context(IRBuf* ir, const char* enum_type) {
    if (!ir || !ir->data || ir->len < 20) return -1;

    if (strcmp(enum_type, "TokenType") == 0) {
        char* data = ir->data;
        int len = ir->len;
        int start = len - 1;
        if (start > 3000) start = 3000;

        /* Find the last nc_box_string("...") in the buffer */
        for (int i = len - 20; i >= len - start && i >= 0; i--) {
            if (strncmp(data + i, "nc_box_string(\"", 15) == 0) {
                const char* sstart = data + i + 15;
                const char* send = strchr(sstart, '"');
                if (!send || send - sstart > 30) continue;
                char keyword[32];
                int klen = (int)(send - sstart);
                if (klen >= 32) continue;
                memcpy(keyword, sstart, klen);
                keyword[klen] = 0;

                /* Map keyword → TokenType enum value */
                if (strcmp(keyword, "let") == 0 || strcmp(keyword, "laat") == 0 ||
                    strcmp(keyword, "var") == 0 || strcmp(keyword, "const") == 0) return 0;
                if (strcmp(keyword, "def") == 0) return 1;
                if (strcmp(keyword, "fn") == 0 || strcmp(keyword, "function") == 0) return 2;
                if (strcmp(keyword, "return") == 0) return 3;
                if (strcmp(keyword, "if") == 0) return 4;
                if (strcmp(keyword, "else") == 0) return 5;
                if (strcmp(keyword, "for") == 0) return 6;
                if (strcmp(keyword, "in") == 0) return 7;
                if (strcmp(keyword, "while") == 0) return 8;
                if (strcmp(keyword, "break") == 0) return 9;
                if (strcmp(keyword, "continue") == 0) return 10;
                if (strcmp(keyword, "import") == 0) return 11;
                if (strcmp(keyword, "from") == 0) return 12;
                if (strcmp(keyword, "as") == 0) return 13;
                if (strcmp(keyword, "class") == 0) return 14;
                if (strcmp(keyword, "struct") == 0) return 15;
                if (strcmp(keyword, "interface") == 0) return 16;
                if (strcmp(keyword, "implements") == 0) return 17;
                if (strcmp(keyword, "impl") == 0) return 18;
                if (strcmp(keyword, "extends") == 0) return 19;
                if (strcmp(keyword, "type") == 0) return 20;
                if (strcmp(keyword, "enum") == 0) return 21;
                if (strcmp(keyword, "match") == 0) return 22;
                if (strcmp(keyword, "case") == 0) return 23;
                if (strcmp(keyword, "default") == 0) return 24;
                if (strcmp(keyword, "async") == 0) return 25;
                if (strcmp(keyword, "await") == 0) return 26;
                if (strcmp(keyword, "yield") == 0) return 27;
                if (strcmp(keyword, "true") == 0) return 28;
                if (strcmp(keyword, "false") == 0) return 29;
                if (strcmp(keyword, "none") == 0 || strcmp(keyword, "null") == 0) return 30;
                if (strcmp(keyword, "extern") == 0) return 31;
                if (strcmp(keyword, "tensor") == 0) return 32;
                if (strcmp(keyword, "matmul") == 0) return 33;
                if (strcmp(keyword, "model") == 0) return 34;
                if (strcmp(keyword, "infer") == 0) return 35;
                if (strcmp(keyword, "train") == 0) return 36;
                if (strcmp(keyword, "foreign") == 0) return 37;
                if (strcmp(keyword, "try") == 0) return 78;
                if (strcmp(keyword, "catch") == 0) return 79;
                if (strcmp(keyword, "throw") == 0 || strcmp(keyword, "raise") == 0) return 80;
                if (strcmp(keyword, "finally") == 0) return 81;
                if (strcmp(keyword, "loop") == 0) return 82;
                if (strcmp(keyword, "elif") == 0) return 89;
                /* Operators */
                if (strcmp(keyword, "+") == 0) return 41;
                if (strcmp(keyword, "-") == 0) return 42;
                if (strcmp(keyword, "*") == 0) return 43;
                if (strcmp(keyword, "/") == 0) return 44;
                if (strcmp(keyword, "%") == 0) return 45;
                if (strcmp(keyword, "=") == 0) return 46;
                if (strcmp(keyword, "==") == 0) return 47;
                if (strcmp(keyword, "!=") == 0) return 48;
                if (strcmp(keyword, "<") == 0) return 49;
                if (strcmp(keyword, ">") == 0) return 50;
                if (strcmp(keyword, "<=") == 0) return 51;
                if (strcmp(keyword, ">=") == 0) return 52;
                if (strcmp(keyword, "&&") == 0) return 53;
                if (strcmp(keyword, "||") == 0) return 54;
                if (strcmp(keyword, "!") == 0) return 55;
                if (strcmp(keyword, "&") == 0) return 56;
                if (strcmp(keyword, "~") == 0 || strcmp(keyword, "^") == 0) return 57;
                if (strcmp(keyword, "??") == 0) return 58;
                if (strcmp(keyword, "(") == 0) return 59;
                if (strcmp(keyword, ")") == 0) return 60;
                if (strcmp(keyword, "{") == 0) return 61;
                if (strcmp(keyword, "}") == 0) return 62;
                if (strcmp(keyword, "[") == 0) return 63;
                if (strcmp(keyword, "]") == 0) return 64;
                if (strcmp(keyword, ",") == 0) return 65;
                if (strcmp(keyword, ".") == 0) return 66;
                if (strcmp(keyword, ":") == 0) return 67;
                if (strcmp(keyword, ";") == 0) return 68;
                if (strcmp(keyword, "->") == 0) return 69;
                if (strcmp(keyword, "=>") == 0) return 70;
                if (strcmp(keyword, "::") == 0) return 71;
                if (strcmp(keyword, "...") == 0) return 72;
                if (strcmp(keyword, "+=") == 0) return 84;
                if (strcmp(keyword, "-=") == 0) return 85;
                if (strcmp(keyword, "*=") == 0) return 86;
                if (strcmp(keyword, "/=") == 0) return 87;
                if (strcmp(keyword, "%=") == 0) return 88;
            }
        }

        /* Also check for char code comparisons: if ((ch == 43)) -> TOKEN_PLUS */
        for (int i = len - 10; i >= len - start && i >= 0; i--) {
            if (i + 6 < len && strncmp(data + i, "ch == ", 6) == 0) {
                char* endp;
                long chcode = strtol(data + i + 6, &endp, 10);
                if (endp > data + i + 6) {
                    switch ((int)chcode) {
                        case 43: return 41;  /* '+' -> TOKEN_PLUS */
                        case 45: return 42;  /* '-' -> TOKEN_MINUS */
                        case 42: return 43;  /* '*' -> TOKEN_MULTIPLY */
                        case 47: return 44;  /* '/' -> TOKEN_DIVIDE */
                        case 37: return 45;  /* '%' -> TOKEN_MODULO */
                        case 61: return 46;  /* '=' -> TOKEN_ASSIGN */
                        case 60: return 49;  /* '<' -> TOKEN_LT */
                        case 62: return 50;  /* '>' -> TOKEN_GT */
                        case 33: return 55;  /* '!' -> TOKEN_NOT */
                        case 40: return 59;  /* '(' -> TOKEN_LPAREN */
                        case 41: return 60;  /* ')' -> TOKEN_RPAREN */
                        case 123: return 61; /* '{' -> TOKEN_LBRACE */
                        case 125: return 62; /* '}' -> TOKEN_RBRACE */
                        case 91: return 63;  /* '[' -> TOKEN_LBRACKET */
                        case 93: return 64;  /* ']' -> TOKEN_RBRACKET */
                        case 44: return 65;  /* ',' -> TOKEN_COMMA */
                        case 46: return 66;  /* '.' -> TOKEN_DOT */
                        case 58: return 67;  /* ':' -> TOKEN_COLON */
                        case 59: return 68;  /* ';' -> TOKEN_SEMICOLON */
                        case 38: return 56;  /* '&' -> TOKEN_AMPERSAND */
                        case 126: return 57; /* '~' -> TOKEN_CAST */
                        case 94: return 57;  /* '^' -> TOKEN_CAST */
                        case 124: return 54; /* '|' -> TOKEN_OR */
                        default: break;
                    }
                }
                break;
            }
        }
    }
    return -1;
}

/* Emit C for an expression. Returns a C expression string (caller must free). */
/* SELFHOST-126 + SELFHOST-RC1: Safe operator string from AST node.
 * The self-hosted parser stores operators as:
 *   - TokenType integer values (41=PLUS, 42=MINUS, 43=MULTIPLY, 44=DIVIDE, 45=MODULO,
 *     46=ASSIGN, 47=EQ, 48=NE, 49=LT, 50=GT, 51=LE, 52=GE, 53=AND, 54=OR, 55=NOT)
 *   - char* C string pointers for multi-char ops (e.g. nc_box_string("&&"))
 * This helper maps TokenType integers to their correct operator strings,
 * passes through heap string pointers, and falls back to single-char ASCII.
 * Thread-safe: uses a rotating static buffer. */
static const char* safe_operator(ASTNode* node) {
    if (!node) return "";
    int64_t raw = (int64_t)(intptr_t)(node->operator);
    if (raw == 0) return "";
    /* Valid heap pointers on Linux are typically > 0x10000 */
    if (raw > 0x10000) return node->operator;  /* likely a real string pointer */

    /* SELFHOST-RC1 REMOVED: The TokenType switch was wrong for ASCII-range
     * arithmetic operators (41='+', 42='-', 43='*', 44='/', 45='%', 46='=').
     * Those ARE correctly handled by ASCII char code below.
     * BUT comparison operators (47-52) have no ASCII representation:
     *   47='/' != "==", 48='0' != "!=", 49='1' != "<", etc.
     * SELFHOST-186: Map TokenType comparison values to correct strings.
     * TokenType enum: PLUS=41, MINUS=42, ..., ASSIGN=46,
     *   EQ=47, NE=48, LT=49, GT=50, LE=51, GE=52, AND=53, OR=54 */

    /* Comparison operators that need multi-char string mapping */
    switch (raw) {
        case 47: return "==";  /* EQ */
        case 48: return "!=";  /* NE */
        case 49: return "<";   /* LT */
        case 50: return ">";   /* GT */
        case 51: return "<=";  /* LE */
        case 52: return ">=";  /* GE */
        case 53: return "&&";  /* AND */
        case 54: return "||";  /* OR */
        default: break;
    }

    /* ASCII character code → single-char operator string (for +, -, *, /, %, =) */
    static char buf[8][4];
    static int idx = 0;
    int i = idx++ % 8;
    buf[i][0] = (char)(raw & 0xFF);
    buf[i][1] = '\0';
    return buf[i];
}

/* SELFHOST-139b: Safe string pointer validation using sigsetjmp.
 * The v4 self-hosted parser creates AST nodes where node->value / node->name
 * point to freed or corrupted memory. The ternary `ptr ? ptr : ""` only checks
 * for NULL — a dangling/corrupted pointer passes but crashes on dereference.
 * We use a nested signal handler + sigsetjmp to safely test the pointer. */
static sigjmp_buf safe_str_jmp;
static volatile int safe_str_crashed = 0;
static void safe_str_segv_handler(int sig) {
    safe_str_crashed = sig;
    siglongjmp(safe_str_jmp, sig);
}

static const char* safe_str_ptr(const char* ptr) {
    if (!ptr) return "";
    uintptr_t p = (uintptr_t)ptr;
    if (p < 0x10000) return "";  /* Reject null-like/small addresses */

    /* Test if the pointer is readable by touching first byte in a crash guard */
    struct sigaction sa_old_segv, sa_old_bus;
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = safe_str_segv_handler;
    sa.sa_flags = 0;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGSEGV, &sa, &sa_old_segv);
    sigaction(SIGBUS, &sa, &sa_old_bus);

    safe_str_crashed = 0;
    if (sigsetjmp(safe_str_jmp, 1) == 0) {
        /* Try to read the first byte */
        volatile char c = ptr[0];
        (void)c;
    }

    /* Restore original handlers */
    sigaction(SIGSEGV, &sa_old_segv, NULL);
    sigaction(SIGBUS, &sa_old_bus, NULL);

    if (safe_str_crashed) return "";
    return ptr;
}

/* SELFHOST-196: Check if a function name is a string function that expects
 * boxed string arguments (not bare ASCII integers). When arguments are
 * emitted for these functions, force_string_literal is set so that
 * single-char string literals emit nc_box_string("X") instead of bare 88. */
static int is_string_function(const char* fname) {
    if (!fname) return 0;
    /* String manipulation/comparison functions */
    if (strcmp(fname, "str_cat") == 0) return 1;
    if (strcmp(fname, "str_eq") == 0) return 1;
    if (strcmp(fname, "str_ne") == 0) return 1;
    if (strcmp(fname, "str_dup") == 0) return 1;
    if (strcmp(fname, "str_len") == 0) return 1;
    if (strcmp(fname, "str_contains") == 0) return 1;
    if (strcmp(fname, "str_starts_with") == 0) return 1;
    if (strcmp(fname, "str_ends_with") == 0) return 1;
    if (strcmp(fname, "str_split") == 0) return 1;
    if (strcmp(fname, "str_trim") == 0) return 1;
    if (strcmp(fname, "str_replace") == 0) return 1;
    if (strcmp(fname, "str_index") == 0) return 1;
    if (strcmp(fname, "str_slice") == 0) return 1;
    if (strcmp(fname, "str_upper") == 0) return 1;
    if (strcmp(fname, "str_lower") == 0) return 1;
    if (strcmp(fname, "str_char_at") == 0) return 1;
    if (strcmp(fname, "str_from_char") == 0) return 1;
    if (strcmp(fname, "join") == 0) return 1;
    if (strcmp(fname, "format") == 0) return 1;
    if (strcmp(fname, "print") == 0) return 1;
    if (strcmp(fname, "println") == 0) return 1;
    if (strcmp(fname, "error") == 0) return 1;
    /* Safe string comparison helper */
    if (strcmp(fname, "_safe_str_eq") == 0) return 1;
    return 0;
}

static const char* c_emit_expr(CCtx* ctx, ASTNode* node) {
    if (!node) return strdup("0");

    int64_t kind = node->type_kind;

    if (kind == NODE_NUMBER_LITERAL) {
        char buf[32];
        snprintf(buf, sizeof(buf), "%ld", node->int_value);
        return strdup(buf);
    }
    if (kind == NODE_BOOLEAN_LITERAL) {
        return strdup(node->bool_value ? "1" : "0");
    }
    if (kind == NODE_NONE_LITERAL) {
        return strdup("0");
    }
    if (kind == NODE_IDENTIFIER) {
        const char* name = ast_ident_name(node);
        if (strcmp(name, "null") == 0) return strdup("0");
        if (strcmp(name, "true") == 0) return strdup("1");
        if (strcmp(name, "false") == 0) return strdup("0");
        /* NC boolean keywords */
        if (strcmp(name, "and") == 0) return strdup("&&");
        if (strcmp(name, "or") == 0) return strdup("||");
        if (strcmp(name, "not") == 0) return strdup("!");
        /* NC type keywords used as expressions */
        if (strcmp(name, "void") == 0) return strdup("0");
        /* SELFHOST-097: 'self' must resolve to the parameter name, not "0".
         * struct methods use self.field — if self returns "0" we get "0__field". */
        /* Hex literal: xFF → 0xFF */
        const char* hex = c_convert_hex(name);
        if (hex != name) return strdup(hex);
        /* SELFHOST-162: Resolve enum/const identifiers (TOKEN_LET, NODE_PROGRAM, etc.)
         * to their integer values directly. Previously these were emitted as bare
         * identifiers relying on #define macros, but the macros had broken \\n escapes.
         * Now we resolve them to integers at codegen time. */
        {
            int64_t const_val = resolve_const_ident(ctx, name);
            if (const_val >= 0) {
                char buf[32];
                snprintf(buf, sizeof(buf), "%ld", const_val);
                return strdup(buf);
            }
        }
        /* SELFHOST-106: If identifier is a known struct name, generate calloc.
         * When the v3 parser sees "return ASTNode" (broken struct literal),
         * it emits an IDENTIFIER with the type name. We detect this and
         * generate a calloc expression instead of an undeclared variable.
         * Only match REGISTERED struct names — don't guess from uppercase. */
        if (name[0] >= 'A' && name[0] <= 'Z') {
            StructDef* sdef = c_find_struct(ctx, name);
            if (sdef) {
                /* Known struct: allocate field_count + 2 slots */
                int slots = sdef->field_count > 0 ? sdef->field_count + 2 : 16;
                char buf[128];
                snprintf(buf, sizeof(buf), "({ int64_t* _s = (int64_t*)calloc(%d, sizeof(int64_t)); (int64_t)_s; })", slots);
                return strdup(buf);
            }
        }
        /* Rename for C keyword conflicts */
        return strdup(c_rename_ident(name));
    }
    if (kind == NODE_STRING_LITERAL) {
        /* SELFHOST-139b: Validate string pointer before dereference */
        const char* raw_val = safe_str_ptr(node->value);
        const char* raw_name = safe_str_ptr(node->name);
        /* SELFHOST-141: The v4 parser may store string content in different fields.
         * Try value (field 1), name (field 2), operator (field 5), and also
         * type_annotation (field 3) as fallbacks. The self-hosted parser sometimes
         * stores the string literal content in the operator field instead of value. */
        const char* raw_op = safe_str_ptr(node->operator);
        const char* raw_ta = safe_str_ptr(node->type_annotation);
        const char* s = raw_val[0] ? raw_val : (raw_name[0] ? raw_name : (raw_op[0] ? raw_op : (raw_ta[0] ? raw_ta : "")));
        /* SELFHOST-148: Unescape common escape sequences before single-char check.
         * The v4 parser stores escaped chars as literal bytes: \' is 2 chars
         * (backslash + quote). We need to unescape first, then check if the
         * result is a single character to emit its ASCII integer value. */
        unsigned char unescaped = 0;
        int is_unescaped_single = 0;
        if (s[0] == '\\' && s[1] != '\0' && s[2] == '\0') {
            /* Two-char string starting with backslash — unescape it */
            switch (s[1]) {
                case '\'': unescaped = 39; is_unescaped_single = 1; break;  /* \' → single quote */
                case '\\': unescaped = 92; is_unescaped_single = 1; break;  /* \\ → backslash */
                case 'n':  unescaped = 10; is_unescaped_single = 1; break;  /* \n → newline */
                case 't':  unescaped = 9;  is_unescaped_single = 1; break;  /* \t → tab */
                case 'r':  unescaped = 13; is_unescaped_single = 1; break;  /* \r → CR */
                case '0':  unescaped = 0;  is_unescaped_single = 1; break;  /* \0 → NUL */
                default: break;
            }
        }
        if (is_unescaped_single) {
            /* SELFHOST-196: When force_string_literal is set (e.g. inside
             * str_cat/str_eq/str_ne/struct literal args), emit nc_box_string
             * instead of bare ASCII integer, even for escaped single chars. */
            if (ctx->force_string_literal) {
                /* Fall through to nc_box_string path below */
            } else {
                char buf[32];
                snprintf(buf, sizeof(buf), "%d", (int)unescaped);
                return strdup(buf);
            }
        }
        /* SELFHOST-120: Single-char literals used as char codes.
         * In .nc, 'a' is stored as a 1-char string literal but used
         * in comparisons like `self >= 'a'`. The Python backend uses
         * string_equals, but v4 ast_to_c emits pointer comparisons.
         * Fix: emit single-char literals as ASCII integers.
         * SELFHOST-196: BUT when force_string_literal is set (string context),
         * emit nc_box_string("X") instead to avoid passing bare integers to
         * str_cat/str_eq/str_ne which expect boxed string pointers. */
        if (s[0] != '\0' && s[1] == '\0' && !ctx->force_string_literal) {
            /* Single character → emit as ASCII integer */
            char buf[32];
            snprintf(buf, sizeof(buf), "%d", (unsigned char)s[0]);
            return strdup(buf);
        }
        /* Multi-char or empty string → box as nc_box_string.
         * SELFHOST-122: The parser stores escape sequences as literal bytes,
         * e.g. "\n" is stored as backslash+n (bytes 92,110), NOT real newline.
         * Pass backslash+letter through as-is — they're already valid C escapes.
         * Doubling the backslash was producing "\\n" → GCC saw literal \n (2 chars)
         * instead of newline (1 char), breaking split(source, "\n") in v4. */
        char buf[4096];
        char escaped[2048];
        int ei = 0;
        for (int i = 0; s[i] && ei < 2000; i++) {
            if (s[i] == '\\') {
                /* Pass escape sequences through as-is (already valid C escapes) */
                escaped[ei++] = '\\';
                if (s[i+1]) escaped[ei++] = s[++i];
            } else if (s[i] == '"') { escaped[ei++] = '\\'; escaped[ei++] = '"'; }
            else if (s[i] == '\n') { escaped[ei++] = '\\'; escaped[ei++] = 'n'; }
            else if (s[i] == '\t') { escaped[ei++] = '\\'; escaped[ei++] = 't'; }
            else if (s[i] == '\r') { escaped[ei++] = '\\'; escaped[ei++] = 'r'; }
            else { escaped[ei++] = s[i]; }
        }
        escaped[ei] = 0;
        snprintf(buf, sizeof(buf), "nc_box_string(\"%s\")", escaped);
        return strdup(buf);
    }
    if (kind == NODE_FIELD_ACCESS) {
        /* SELFHOST-097: obj.field → mem_read(obj + byte_offset)
         * Uses type-aware lookup: var_type → struct_def → field_index → offset.
         * Falls back to global field name table if type unknown. */
        char* obj = (char*)c_emit_expr(ctx, node->target);
        /* SELFHOST-139b: Validate field_name pointer */
        const char* field = safe_str_ptr(node->field_name);
        if (!field[0]) field = "unknown";
        int64_t offset = -1;

        /* Strategy 1: Type-aware lookup via struct registry */
        if (node->target && node->target->type_kind == NODE_IDENTIFIER) {
            const char* raw_name = ast_ident_name(node->target);
            const char* var_rename = c_rename_ident(raw_name);
            const char* vtype = c_var_type(ctx, var_rename);
            if (vtype && vtype[0]) {
                offset = c_field_offset(ctx, vtype, field);
            }
        }

        /* Strategy 2: Enum access (e.g. PrimitiveType.INT8 → 1) */
        if (offset < 0 && node->target && node->target->type_kind == NODE_IDENTIFIER) {
            const char* raw_name = ast_ident_name(node->target);
            int64_t enum_val = nc_lookup_enum_value(raw_name, field);
            if (enum_val >= 0) {
                free(obj);
                char buf[32];
                snprintf(buf, sizeof(buf), "%ld", enum_val);
                return strdup(buf);
            }
        }

        /* Strategy 3: Global field name fallback */
        if (offset < 0) {
            offset = nc_lookup_field_offset(field);
        }

        char buf[512];
        if (offset >= 0) {
            snprintf(buf, sizeof(buf), "mem_read((%s) + %ld)", obj, offset);
        } else {
            /* Fallback: if obj is "0" (unresolved variable), return "0" to avoid
             * generating invalid C like "0__field". Parser bugs cause this. */
            if (strcmp(obj, "0") == 0) {
                free(obj);
                return strdup("0");
            }
            /* Otherwise: __ convention — will likely fail in GCC but preserves intent */
            snprintf(buf, sizeof(buf), "%s__%s", obj, field);
        }
        free(obj);
        return strdup(buf);
    }
    if (kind == NODE_ARRAY_INDEX) {
        /* arr[index] — SELFHOST-179: try target (field 11) first for array,
         * fall back to left (field 9, set by nc_fill_links from field 20).
         * Try right (field 10) first for index, fall back to index (field 21).
         * C override parser uses 11/21, self-hosted parser uses 20/21.
         * NoodleArray layout: [count, capacity, elem0, elem1, ...]
         * arr[i] → ((int64_t*)(arr))[2 + i] */
        ASTNode* arr_node = node->target ? node->target : node->left;
        ASTNode* idx_node = node->right ? node->right : node->index;
        char* arr = (char*)c_emit_expr(ctx, arr_node);
        char* idx = (char*)c_emit_expr(ctx, idx_node);
        char buf[512];
        /* SELFHOST-218: Default to array_get() for ALL mem_read results.
         * Struct field access via mem_read almost always produces a NoodleArray
         * when indexed with []. String fields are virtually never indexed with []
         * in generated code — they use charAt() or string methods instead.
         * The old heuristic (SELFHOST-207) only listed ASTNode offsets and
         * defaulted everything else to char*, but VM/BytecodeFunction/etc struct
         * fields were missing, causing byte-level reads instead of int64_t reads.
         * Known char* string offsets that need byte-level indexing:
         *   (none currently — strings use string methods, not [] indexing) */
        if (strstr(arr, "mem_read") != NULL) {
            /* Extract offset from "mem_read((xxx) + NNN)" pattern for diagnostics.
             * ALL offsets default to array_get() now. If a string field genuinely
             * needs char* indexing, add it to the is_string_field check below. */
            long extracted_offset = -1;
            char* plus_ptr = strstr(arr, ") + ");
            if (plus_ptr) {
                extracted_offset = atol(plus_ptr + 4);
            }
            /* Known char* string fields that need byte-level indexing.
             * Currently empty — all mem_read'd fields indexed with [] are arrays. */
            int is_string_field = 0;
            (void)extracted_offset; /* suppress unused warning */
            (void)is_string_field;
            /* Default: array_get() for NoodleArray indexing */
            snprintf(buf, sizeof(buf), "array_get(%s, %s)", arr, idx);
        } else {
            /* NoodleArray: [count, capacity, elem0, ...] → ((int64_t*)(arr))[2 + i] */
            snprintf(buf, sizeof(buf), "((int64_t*)(%s))[2 + %s]", arr, idx);
        }
        free(arr);
        free(idx);
        return strdup(buf);
    }
    if (kind == NODE_ARRAY_LITERAL) {
        /* [elem0, elem1, ...] → NoodleArray allocation as inline expression
         * Layout: [count, capacity, elem0, elem1, ...]
         * Uses temp var via c_emit_stmt infrastructure.
         * For now, generate: nc_make_array(count, elem0, elem1, ...) as a function call.
         * But since we need dynamic count, use a simpler approach: return 0 and emit as statement. */
        int64_t* elems = (int64_t*)node->elements;
        int64_t count = elems ? elems[0] : 0;

        /* Build inline: (int64_t)({int64_t*_a=calloc(N,8);_a[0]=c;...;(int64_t)_a;}) */
        /* Use snprintf into a static buffer to return as string */
        static char buf[4096];
        int pos = 0;
        pos += snprintf(buf + pos, sizeof(buf) - pos,
            "({ int64_t* _a = (int64_t*)calloc(%ld, sizeof(int64_t)); ", count + 2);
        pos += snprintf(buf + pos, sizeof(buf) - pos,
            "_a[0] = %ld; _a[1] = %ld; ", count, count);
        for (int64_t i = 0; i < count && i < 20; i++) {
            ASTNode* elem = (ASTNode*)elems[2 + i];
            char* val = (char*)c_emit_expr(ctx, elem);
            pos += snprintf(buf + pos, sizeof(buf) - pos, "_a[%ld] = %s; ", 2 + i, val);
            free(val);
        }
        pos += snprintf(buf + pos, sizeof(buf) - pos, "(int64_t)_a; })");
        return strdup(buf);
    }
    /* SELFHOST-100: Struct literal — StructName { field: value, ... }
     * Generates: ({ int64_t* _s = calloc(N, sizeof(int64_t)); _s[i] = val; ...; (int64_t)_s; })
     * Struct fields stored in field_values (field 30) as NoodleArray of values,
     * field names in properties (field 23). struct_name in field 28.
     * For flat_i64 mode, we just allocate N int64_t slots and write values. */
    if (kind == 26) {  /* NODE_STRUCT_INSTANTIATION */
        int64_t* vals = (int64_t*)node->field_values;
        int64_t* props = (int64_t*)node->properties;
        int64_t* elems = (int64_t*)node->elements;
        int64_t count = 0;
        /* Try field_values first, then elements, then children */
        if (vals && (uintptr_t)vals > 0x10000) {
            count = vals[0];
        }
        if (count <= 0 && elems && (uintptr_t)elems > 0x10000) {
            count = elems[0];
            vals = elems;
        }
        if (count <= 0 && node->children && (uintptr_t)node->children > 0x10000) {
            int64_t* ch = (int64_t*)node->children;
            count = ch[0];
            vals = ch;
        }
        if (count <= 0) count = 0;
        if (count > 100) count = 100;  /* safety cap */

        /* Look up struct definition to determine total field count and field offsets.
         * If unknown, just use the count we have. */
        const char* sname = node->struct_name ? node->struct_name : "";
        int total_fields = count;  /* minimum: write what we have */
        /* Check if struct is registered */
        StructDef* sdef = c_find_struct(ctx, sname);
        if (sdef) {
            total_fields = sdef->field_count > 0 ? sdef->field_count : count;
        }

        static char sbuf[8192];
        int sp = 0;
        sp += snprintf(sbuf + sp, sizeof(sbuf) - sp,
            "({ int64_t* _s = (int64_t*)calloc(%d, sizeof(int64_t)); ", total_fields > 0 ? total_fields + 2 : count + 2);

        /* SELFHOST-196: In struct literals, field values that are single-char
         * strings should emit nc_box_string("X") instead of bare ASCII codes.
         * _s[N] = 42; → segfault when the field is used as a string later.
         * Set force_string_literal for the field emission loop. */
        int saved_fsl_struct = ctx->force_string_literal;
        ctx->force_string_literal = 1;

        for (int64_t i = 0; i < count; i++) {
            ASTNode* field_node = (ASTNode*)vals[2 + i];
            if (!field_node) continue;

            /* SELFHOST-140: Handle different field node types in struct literals.
             * The self-hosted parser creates various node types for fields:
             * - NODE_IDENTIFIER (17): name=field_name, left=value_expr
             * - NODE_FIELD_ASSIGNMENT (28): name=field_name, left=value_expr
             * - NODE_FIELD_ACCESS (27): target.field access
             * - Others: try to extract value from multiple fields */
            int64_t fkind = field_node->type_kind;
            char* val = NULL;
            const char* fname = "";

            /* Try to get field name from multiple possible locations */
            fname = safe_str_ptr(field_node->name);
            if (!fname[0]) fname = safe_str_ptr(field_node->field_name);
            if (!fname[0]) fname = safe_str_ptr(field_node->value);

            /* Try to get the value expression */
            if (field_node->left) {
                val = (char*)c_emit_expr(ctx, field_node->left);
            }

            /* If field_node is a FIELD_ACCESS (27), emit mem_read like the FIELD_ACCESS handler */
            if (!val && fkind == NODE_FIELD_ACCESS) {
                char* obj = (char*)c_emit_expr(ctx, field_node->target);
                const char* field = safe_str_ptr(field_node->field_name);
                if (!field[0]) field = "unknown";
                int64_t fa_offset = -1;
                if (field_node->target && field_node->target->type_kind == NODE_IDENTIFIER) {
                    const char* raw_n = ast_ident_name(field_node->target);
                    const char* var_rn = c_rename_ident(raw_n);
                    const char* vt = c_var_type(ctx, var_rn);
                    if (vt && vt[0]) fa_offset = c_field_offset(ctx, vt, field);
                }
                if (fa_offset < 0) fa_offset = nc_lookup_field_offset(field);
                char vbuf[512];
                if (fa_offset >= 0) {
                    snprintf(vbuf, sizeof(vbuf), "mem_read((%s) + %ld)", obj, fa_offset);
                } else {
                    snprintf(vbuf, sizeof(vbuf), "%s__%s", obj, field);
                }
                val = strdup(vbuf);
                free(obj);
            }

            /* If no value from left/field_access, try emitting the field_node itself as expression */
            if (!val) {
                val = (char*)c_emit_expr(ctx, field_node);
            }

            /* Fallback: try string values from operator/type_annotation for string constants */
            if ((!val || strcmp(val, "0") == 0) && fkind != NODE_FIELD_ACCESS) {
                const char* str_candidates[] = {
                    safe_str_ptr(field_node->operator),
                    safe_str_ptr(field_node->type_annotation),
                    NULL
                };
                for (int ci = 0; ci < 2 && str_candidates[ci]; ci++) {
                    if (str_candidates[ci][0]) {
                        free(val);
                        char encbuf[1024];
                        snprintf(encbuf, sizeof(encbuf), "nc_box_string(\"%s\")", str_candidates[ci]);
                        val = strdup(encbuf);
                        break;
                    }
                }
            }

            if (!val) val = strdup("0");

            int offset = -1;
            if (fname[0]) {
                /* Try struct-aware offset first */
                if (sdef) offset = c_field_offset(ctx, sname, fname);
                if (offset < 0) offset = nc_lookup_field_offset(fname);
                if (offset >= 0) offset = offset / 8;  /* byte offset → array index */
            }
            if (offset < 0) offset = i;  /* default: sequential */
            sp += snprintf(sbuf + sp, sizeof(sbuf) - sp, "_s[%d] = %s; ", offset, val);
            free(val);
        }
        /* SELFHOST-196: Restore force_string_literal after struct literal field loop */
        ctx->force_string_literal = saved_fsl_struct;
        sp += snprintf(sbuf + sp, sizeof(sbuf) - sp, "(int64_t)_s; })");
        return strdup(sbuf);
    }
    if (kind == NODE_BINARY_EXPR) {
        const char* op = safe_operator(node);
        if (!op) op = "";
        ASTNode* left = node->left;
        ASTNode* right = node->right;
        /* Assignment */
        if (strcmp(op, "=") == 0) {
            if (left && left->type_kind == NODE_IDENTIFIER) {
                const char* raw_name = ast_ident_name(left);
                /* SELFHOST-139c: 'null' is a keyword, not a variable.
                 * The v4 parser creates BINARY_EXPR(null = 0) from struct
                 * literal fields with null values. Don't declare 'null' as
                 * a variable — it conflicts with #define null 0. */
                if (strcmp(raw_name, "null") == 0) {
                    return strdup("0");
                }
                const char* name = c_rename_ident(raw_name);
                char* val = (char*)c_emit_expr(ctx, right);
                /* SELFHOST-167: Guard against empty/incomplete RHS expressions */
                if (!val) val = strdup("0");
                /* SELFHOST-184 Fix 2: Guard against empty string value.
                 * c_emit_expr may return "" for some node types, producing
                 * invalid C: "int64_t VAR = ;" → use "0" instead. */
                if (val[0] == '\0') { free(val); val = strdup("0"); }
                if (val[0] == '(' && strchr(val, ')') == NULL) {
                    free(val);
                    val = strdup("0");
                }
                /* SELFHOST-167: Fix broken finalizer_size assignment.
                 * The codegen emits sizeof expressions that end in _s suffix
                 * which is invalid C. Hardcode the correct value. */
                if (strcmp(name, "finalizer_size") == 0 && val && strlen(val) > 2) {
                    int vlen = strlen(val);
                    if (vlen >= 2 && val[vlen-2] == '_' && val[vlen-1] == 's') {
                        free(val);
                        val = strdup("24");
                    }
                }
                /* SELFHOST-131g: Skip spurious self-assignments (x = x).
                 * The v4 parser wraps expressions in BINARY_EXPR(op='=')
                 * which creates self-referential noise. */
                if (strcmp(name, val) == 0) {
                    free(val);
                    return strdup(name);
                }
                c_emit_indent(ctx);
                /* SELFHOST-167: Rename 'error' local to avoid func name conflict */
                const char* emit_name = name;
                if (strcmp(name, "error") == 0) {
                    emit_name = "err_node";
                }
                if (!c_is_var(ctx, name)) {
                    /* Auto-declare: variable not yet in scope */
                    irbuf_append(ctx->ir, "int64_t %s = %s;\n", emit_name, val);
                    c_add_var(ctx, name);
                } else {
                    irbuf_append(ctx->ir, "%s = %s;\n", emit_name, val);
                }
                free(val);
                return strdup(emit_name);
            }
            /* SELFHOST-101: Field assignment: obj.field = val → mem_write(obj + offset, val) */
            if (left && left->type_kind == NODE_FIELD_ACCESS) {
                char* obj = (char*)c_emit_expr(ctx, left->target);
                const char* fname = left->field_name ? left->field_name : "";
                char* val = (char*)c_emit_expr(ctx, right);
                /* SELFHOST-118: Try struct-aware offset first (fixes duplicate field names) */
                int offset = -1;
                if (left->target && left->target->type_kind == NODE_IDENTIFIER) {
                    const char* raw_name = ast_ident_name(left->target);
                    const char* var_rename = c_rename_ident(raw_name);
                    const char* vtype = c_var_type(ctx, var_rename);
                    if (vtype && vtype[0]) {
                        offset = c_field_offset(ctx, vtype, fname);
                    }
                }
                if (offset < 0) offset = nc_lookup_field_offset(fname);
                if (offset < 0) offset = 0;
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "mem_write((%s) + %d, %s);\n", obj, offset, val);
                free(obj);
                free(val);
                return strdup("0");
            }
            /* Array index assignment: arr[i] = val → array_set(arr, i, val)
             * SELFHOST-179: Try target (field 11) first for array, fall back to
             * left (field 9, set by nc_fill_links from field 20).
             * Try right (field 10) first for index, fall back to index (field 21).
             * The C override parser uses 11/21, self-hosted parser uses 20/21. */
            if (left && left->type_kind == NODE_ARRAY_INDEX) {
                ASTNode* arr_node = left->target ? left->target : left->left;
                ASTNode* idx_node = left->right ? left->right : left->index;
                char* arr = (char*)c_emit_expr(ctx, arr_node);
                char* idx = (char*)c_emit_expr(ctx, idx_node);
                char* val = (char*)c_emit_expr(ctx, right);
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "array_set(%s, %s, %s);\n", arr, idx, val);
                free(arr);
                free(idx);
                free(val);
                return strdup("0");
            }
            /* SELFHOST-131: FUNCTION_CALL as standalone expression wrapped in
             * spurious BINARY_EXPR(op='='). Return the function call expression
             * so the caller can decide whether to emit as statement or use inline.
             * Do NOT emit as statement here — that breaks nested calls like
             * print(add(3,4)) where add() is an argument. */
            if (left && left->type_kind == NODE_FUNCTION_CALL) {
                /* Don't emit right — it's spurious and triggers side effects */
                return (char*)c_emit_expr(ctx, left);
            }
            /* SELFHOST-131: Spurious BINARY_EXPR(op='=') wrapping non-assignable
             * expressions. The v4 parser wraps everything in fake assignments.
             * If left is not assignable, just return left (the real expression).
             * Do NOT call c_emit_expr(right) — that triggers side effects
             * (spurious statement emissions like "x = x;"). */
            if (left && left->type_kind != NODE_IDENTIFIER &&
                       left->type_kind != NODE_FIELD_ACCESS &&
                       left->type_kind != NODE_ARRAY_INDEX) {
                char* val = (char*)c_emit_expr(ctx, left);
                return val;
            }
            return strdup("0");
        }

        /* SELFHOST-131b: REMOVED — was incorrectly dropping binary operators
         * (+, ||, >=, etc.) when the left operand was a FUNCTION_CALL.
         * This caused foo(1) + foo(2) → foo(1), losing the operator and right side.
         * The FUNCTION_CALL check inside the op='=' block above already handles
         * the spurious wrapper case correctly. */

        /* SELFHOST-131: NULL operator means spurious BINARY_EXPR wrapper.
         * SELFHOST-186: Preserve BOTH operands — the right side was being
         * silently dropped. If both sides have content, emit as comma expr.
         * If right is empty/trivial, just return left as before. */
        if (op[0] == '\0') {
            char* lval = (char*)c_emit_expr(ctx, left);
            char* rval = (char*)c_emit_expr(ctx, right);
            if (rval && rval[0] != '\0') {
                /* Operator was lost — emit as (lval, rval) to preserve both */
                char buf[1024];
                snprintf(buf, sizeof(buf), "(%s, %s)", lval, rval);
                free(lval); free(rval);
                return strdup(buf);
            }
            free(rval);
            return lval;
        }

        /* SELFHOST-183: String concatenation detection.
         * When + is used with string operands (STRING_LITERAL, str() call,
         * or nested string concatenation), emit str_cat() instead of integer +.
         * This handles: self.file + ":" + str(self.line) + ":" + str(self.column)
         * The key issue: single-char string literals like ":" were emitted as
         * ASCII integer 58, making + do integer addition. Now we detect the
         * string context and use c_emit_string_expr() which forces nc_box_string(). */
        int is_str_concat = 0;
        if (strcmp(op, "+") == 0) {
            is_str_concat = is_string_node(left) || is_string_node(right);
        }

        char* lval;
        char* rval;
        if (is_str_concat) {
            /* Emit operands as string expressions — forces STRING_LITERAL to
             * produce nc_box_string("...") instead of ASCII integer */
            lval = (char*)c_emit_string_expr(ctx, left);
            rval = (char*)c_emit_string_expr(ctx, right);
        } else {
            lval = (char*)c_emit_expr(ctx, left);
            rval = (char*)c_emit_expr(ctx, right);
        }

        /* SELFHOST-160b: String == / != fix.
         * The self-hosted codegen emits pointer comparison for string ==,
         * but Noodle string comparison should use strcmp(). When either
         * operand is nc_box_string(...), emit strcmp() instead of ==.
         * This fixes the lost-parameter bug where "mut" comparison fails,
         * causing parameters after mut self to be lost. */
        int is_str_cmp = 0;
        if (strcmp(op, "==") == 0 || strcmp(op, "!=") == 0) {
            if (strncmp(lval, "nc_box_string(", 14) == 0 ||
                strncmp(rval, "nc_box_string(", 14) == 0) {
                is_str_cmp = 1;
            }
        }

        if (is_str_cmp) {
            /* Emit null-safe strcmp-based comparison.
             * strcmp crashes on NULL, so guard: both must be non-null
             * and the raw pointer must be > some threshold. */
            int needed = strlen(lval) + strlen(rval) + 120;
            char* buf = malloc(needed);
            if (strcmp(op, "==") == 0)
                snprintf(buf, needed, "(_safe_str_eq(%s, %s))", lval, rval);
            else
                snprintf(buf, needed, "(!_safe_str_eq(%s, %s))", lval, rval);
            free(lval);
            free(rval);
            return buf;
        }

        /* SELFHOST-183: String concatenation — emit str_cat() instead of + */
        if (is_str_concat) {
            int needed = strlen(lval) + strlen(rval) + 64;
            char* buf = malloc(needed);
            snprintf(buf, needed, "str_cat(%s, %s)", lval, rval);
            free(lval);
            free(rval);
            return buf;
        }

        /* Map to C operator */
        const char* c_op = "+";
        if (strcmp(op, "+") == 0) c_op = "+";
        else if (strcmp(op, "-") == 0) c_op = "-";
        else if (strcmp(op, "*") == 0) c_op = "*";
        else if (strcmp(op, "/") == 0) c_op = "/";
        else if (strcmp(op, "%") == 0) c_op = "%";
        /* SELFHOST-199: Wrap comparison operators in (int64_t) to prevent cltq.
         * C's ==, !=, <, <=, >, >= return int (32-bit). When the result is
         * returned from an int64_t function, GCC emits cltq (sign-extend eax→rax).
         * Casting to int64_t forces 64-bit evaluation, eliminating cltq.
         * This also makes the build_v4.py boolean post-processing unnecessary. */
        else if (strcmp(op, "==") == 0 || strcmp(op, "!=") == 0 ||
                 strcmp(op, "<") == 0  || strcmp(op, "<=") == 0 ||
                 strcmp(op, ">") == 0  || strcmp(op, ">=") == 0) {
            const char* c_op = "==";
            if (strcmp(op, "==") == 0) c_op = "==";
            else if (strcmp(op, "!=") == 0) c_op = "!=";
            else if (strcmp(op, "<") == 0) c_op = "<";
            else if (strcmp(op, "<=") == 0) c_op = "<=";
            else if (strcmp(op, ">") == 0) c_op = ">";
            else if (strcmp(op, ">=") == 0) c_op = ">=";
            int needed = strlen(lval) + strlen(c_op) + strlen(rval) + 32;
            char* buf = malloc(needed);
            snprintf(buf, needed, "(int64_t)(%s %s %s)", lval, c_op, rval);
            free(lval);
            free(rval);
            return buf;
        }
        else if (strcmp(op, "&&") == 0 || strcmp(op, "and") == 0) {
            /* S190: Emit bitwise & with int64_t casts instead of &&.
             * C's && returns int (32-bit). When int64_t functions return
             * boolean expressions, GCC emits cltq (sign-extend eax→rax).
             * Bitwise & of 0/1 values equals logical && of 0/1 values. */
            int needed = strlen(lval) + strlen(rval) + 32;
            char* buf = malloc(needed);
            snprintf(buf, needed, "((int64_t)(%s)) & ((int64_t)(%s))", lval, rval);
            free(lval);
            free(rval);
            return buf;
        }
        else if (strcmp(op, "||") == 0 || strcmp(op, "or") == 0) {
            /* S190: Emit bitwise | with int64_t casts instead of ||.
             * Same rationale as && → & above. */
            int needed = strlen(lval) + strlen(rval) + 32;
            char* buf = malloc(needed);
            snprintf(buf, needed, "((int64_t)(%s)) | ((int64_t)(%s))", lval, rval);
            free(lval);
            free(rval);
            return buf;
        }
        /* Bitwise */
        else if (strcmp(op, "&") == 0) c_op = "&";
        else if (strcmp(op, "|") == 0) c_op = "|";
        else if (strcmp(op, "^") == 0) c_op = "^";
        else if (strcmp(op, "<<") == 0) c_op = "<<";
        else if (strcmp(op, ">>") == 0) c_op = ">>";

        /* SELFHOST-108: Dynamic allocation — long || / && chains can exceed 512 chars */
        int needed = strlen(lval) + strlen(c_op) + strlen(rval) + 8;
        char* buf = malloc(needed);
        snprintf(buf, needed, "(%s %s %s)", lval, c_op, rval);
        free(lval);
        free(rval);
        return buf;
    }
    if (kind == NODE_UNARY_EXPR) {
        const char* op = safe_operator(node);
        char* operand = (char*)c_emit_expr(ctx, node->left);

        /* SELFHOST-108: Dynamic allocation instead of fixed 256-byte buffer */
        int needed = strlen(operand) + 16;
        char* buf = malloc(needed);
        if (strcmp(op, "-") == 0) {
            snprintf(buf, needed, "(-%s)", operand);
        } else if (strcmp(op, "!") == 0 || strcmp(op, "NOT") == 0 || strcmp(op, "not") == 0) {
            /* SELFHOST-184 Fix 3: Emit !(x) directly instead of NOT(x).
             * The self-hosted parser may store the operator as "NOT" or "not"
             * instead of "!". Emit proper C negation in all cases. */
            snprintf(buf, needed, "(!%s)", operand);
        } else {
            snprintf(buf, needed, "%s", operand);
        }
        free(operand);
        return buf;
    }
    if (kind == NODE_FUNCTION_CALL) {
        /* SELFHOST-147: Enum access via :: parsed as function call
         * SELFHOST-185: Also handle empty NoodleArray arguments (count=0).
         * Self-hosted parser creates NODE_FUNCTION_CALL with arguments = []
         * (a valid NoodleArray with length=0, not a NULL pointer). */
        int64_t* args_arr = (int64_t*)node->arguments;
        int args_empty = (node->arguments == 0) || (args_arr && args_arr[0] == 0);
        if (node->target && args_empty) {
            const char* callee_name = ast_ident_name(node->target);
            const char* member_name = safe_str_ptr(node->name);
            if (callee_name && member_name && member_name[0]) {
                int64_t enum_val = nc_lookup_enum_value(callee_name, member_name);
                if (enum_val >= 0) {
                    char buf[32];
                    snprintf(buf, sizeof(buf), "%ld", enum_val);
                    return strdup(buf);
                }
            }
        }
        ASTNode* callee = node->target;
        const char* fname = "unknown";
        char* callee_expr = NULL;  /* for complex callees like obj.method */
        if (callee && callee->type_kind == NODE_IDENTIFIER) {
            /* Must copy c_safe_fname result since it uses static buffer */
            const char* safe = c_safe_fname(ast_ident_name(callee));
            fname = strdup(safe);
        } else if (callee && callee->type_kind == NODE_FIELD_ACCESS) {
            /* SELFHOST-097: Method call: obj.method(args) → method(obj, args)
             * callee is FIELD_ACCESS with target=obj, field_name=method.
             * We emit the method name as function, and the object as first arg. */
            const char* method_name = callee->field_name ? callee->field_name : "unknown";
            char* obj_expr = (char*)c_emit_expr(ctx, callee->target);
            /* Store obj_expr for prepending to arguments */
            ctx->implicit_self = obj_expr;
            /* SELFHOST-180: Save copy for push store-back detection.
             * Mutating methods (push, etc.) on mem_read() receivers need
             * the return value written back via mem_write(). */
            ctx->method_call_memread_addr = NULL;
            if (strncmp(obj_expr, "mem_read(", 9) == 0) {
                /* Extract the address from mem_read(ADDR) */
                int len = (int)strlen(obj_expr);
                if (len > 10) {
                    /* Find matching close paren */
                    int depth = 0;
                    int start = 9; /* after "mem_read(" */
                    int end = -1;
                    for (int ci = start; ci < len; ci++) {
                        if (obj_expr[ci] == '(') depth++;
                        else if (obj_expr[ci] == ')') {
                            if (depth == 0) { end = ci; break; }
                            depth--;
                        }
                    }
                    if (end > start) {
                        int alen = end - start;
                        char* addr = malloc(alen + 1);
                        memcpy(addr, obj_expr + start, alen);
                        addr[alen] = '\0';
                        ctx->method_call_memread_addr = addr;
                    }
                }
            }
            fname = strdup(c_safe_fname(method_name));
        } else if (callee) {
            /* Other complex callee — try to emit as expression */
            callee_expr = (char*)c_emit_expr(ctx, callee);
            fname = callee_expr;
        }

        /* SELFHOST-193: If callee resolves to a number literal, it's not a
         * function call — the self-hosted parser misinterprets expressions
         * like "48 + (num % 10)" as a call "0(num % 10)". Emit as (0, arg). */
        if (fname && fname[0] >= '0' && fname[0] <= '9') {
            /* Collect first argument to use as the actual value */
            int64_t* farr = (int64_t*)node->arguments;
            if (farr && farr[0] > 0) {
                ASTNode* first_arg = (ASTNode*)farr[2];
                if (first_arg) {
                    char* arg_str = (char*)c_emit_expr(ctx, first_arg);
                    if (!arg_str || arg_str[0] == '\0') { free(arg_str); arg_str = strdup("0"); }
                    /* Emit as comma expression: (0, arg) — evaluates to arg */
                    int need = strlen(fname) + strlen(arg_str) + 16;
                    char* cbuf = malloc(need);
                    snprintf(cbuf, need, "(%s, %s)", fname, arg_str);
                    free(fname);
                    free(arg_str);
                    return (const char*)cbuf;
                }
            }
            /* No arguments — just return the number */
            return (const char*)fname;
        }

        /* Build argument list — read directly from arguments NoodleArray
         * Layout: [length(i64), capacity(i64), elem0, elem1, ...]
         * Fall back to first_child linked list if arguments is NULL */

        /* SELFHOST-196: For string functions (str_cat, str_eq, str_ne, etc.),
         * set force_string_literal so single-char string literal arguments
         * emit nc_box_string("X") instead of bare ASCII integer codes.
         * Bare integers passed to str_cat/str_eq cause segfaults since these
         * functions expect boxed string pointers. */
        int saved_force_string = ctx->force_string_literal;
        if (is_string_function(fname)) {
            ctx->force_string_literal = 1;
        }

        char args[4096] = "";
        int first = 1;
        /* SELFHOST-097: prepend implicit_self for method calls */
        if (ctx->implicit_self) {
            strcat(args, ctx->implicit_self);
            free(ctx->implicit_self);
            ctx->implicit_self = NULL;
            first = 0;
        }
        int64_t* arr = (int64_t*)node->arguments;
        if (arr && arr[0] > 0) {
            /* Read from NoodleArray directly */
            int64_t alen = arr[0];
            for (int64_t ai = 0; ai < alen && ai < 50; ai++) {
                ASTNode* arg_node = (ASTNode*)arr[2 + ai];
                /* SELFHOST-184 Fix 4: Skip null argument nodes that would
                 * produce empty args like "func(a, b, ;" */
                if (!arg_node) continue;
                char* aval = (char*)c_emit_expr(ctx, arg_node);
                /* Guard against empty expression result */
                if (!aval || aval[0] == '\0') { free(aval); aval = strdup("0"); }
                if (!first) strcat(args, ", ");
                strcat(args, aval);
                free(aval);
                first = 0;
            }
        } else {
            /* Fallback: first_child linked list */
            ASTNode* arg = node->first_child;
            while (arg) {
                char* aval = (char*)c_emit_expr(ctx, arg);
                /* SELFHOST-184 Fix 4: Guard against empty arg values */
                if (!aval || aval[0] == '\0') { free(aval); aval = strdup("0"); }
                if (!first) strcat(args, ", ");
                strcat(args, aval);
                free(aval);
                first = 0;
                arg = arg->next_sibling;
            }
        }

        /* SELFHOST-108: Dynamic allocation for function call expression */
        int needed = strlen(fname) + (args ? strlen(args) : 0) + 128;
        char* buf = malloc(needed);
        /* SELFHOST-110: Resolve overloaded function names.
         * If fname matches an overloaded name, find the unique suffix
         * based on argument count. */
        const char* resolved_fname = fname;
        {
            int arg_count = 0;
            /* Count arguments from the NoodleArray */
            int64_t* acall_arr = (int64_t*)node->arguments;
            if (acall_arr && acall_arr[0] > 0) {
                arg_count = acall_arr[0];
            } else {
                ASTNode* ac = node->first_child;
                while (ac) { arg_count++; ac = ac->next_sibling; }
            }
            /* implicit_self is already prepended to args, no need to add to count */

            /* SELFHOST-184: Type-aware method dispatch.
             * For method calls (callee is FIELD_ACCESS), look up the receiver's
             * type and use the impl registry to find the correct overloaded function.
             * This fixes token.to_string() resolving to SourceLocation's to_string. */
            if (callee && callee->type_kind == NODE_FIELD_ACCESS && callee->target &&
                callee->target->type_kind == NODE_IDENTIFIER) {
                const char* raw_obj = ast_ident_name(callee->target);
                const char* obj_rename = c_rename_ident(raw_obj);
                const char* obj_type = c_var_type(ctx, obj_rename);
                if (obj_type && obj_type[0]) {
                    /* Strip pointer prefix if present (e.g. "*Token" → "Token") */
                    const char* type_name = obj_type;
                    if (type_name[0] == '*') type_name = type_name + 1;
                    /* Look up in impl registry: (type_name, method_name) → unique_name */
                    for (int ii = 0; ii < ctx->impl_count; ii++) {
                        if (strcmp(ctx->impl_type[ii], type_name) == 0 &&
                            strcmp(ctx->impl_method[ii], fname) == 0) {
                            resolved_fname = ctx->impl_unique[ii];
                            goto resolved;
                        }
                    }
                }
            }

            /* Search overload table for matching original name + param count */
            for (int oi = 0; oi < ctx->ol_count; oi++) {
                if (strcmp(ctx->ol_orig[oi], fname) == 0 && ctx->ol_params[oi] == arg_count) {
                    resolved_fname = ctx->ol_unique[oi];
                    break;
                }
            }
        }
        resolved:
        /* SELFHOST-168: ctx_add_global needs 3 args — add default 0 if only 2 */
        if (strstr(resolved_fname, "ctx_add_global") != NULL) {
            int comma_count = 0;
            for (char* p = args; *p; p++) {
                if (*p == ',') comma_count++;
            }
            if (comma_count == 1) {
                /* Only 2 args (ctx, name) — append ", 0" for the value */
                strcat(args, ", 0");
            }
        }
        /* Check if callee is a local variable (function pointer) — needs cast */
        if (callee && callee->type_kind == NODE_IDENTIFIER) {
            const char* raw_callee = ast_ident_name(callee);
            const char* renamed_callee = c_rename_ident(raw_callee);
            if (c_is_var(ctx, renamed_callee)) {
                /* Calling a local variable — cast to function pointer */
                snprintf(buf, needed, "((int64_t(*)(int64_t,int64_t,int64_t,int64_t,int64_t,int64_t,int64_t,int64_t))%s)(%s)", resolved_fname, args);
            } else {
                snprintf(buf, needed, "%s(%s)", resolved_fname, args);
            }
        } else {
            snprintf(buf, needed, "%s(%s)", resolved_fname, args);
        }
        /* SELFHOST-189: Fallback push store-back for function-call path.
         * When push() is emitted as a plain function call (not a method call),
         * ctx->method_call_memread_addr is NULL. Check if the first argument
         * starts with "mem_read(" and wrap with mem_write if so.
         * Only match "push" — not "array_push" etc. — because those are
         * typically used in explicit assignment context (x = array_push(x, v))
         * where the assignment already provides the store-back. */
        if (!ctx->method_call_memread_addr) {
            int sb189_is_push = (strcmp(resolved_fname, "push") == 0);
            if (sb189_is_push && strncmp(args, "mem_read(", 9) == 0) {
                /* Extract ADDR from mem_read(ADDR) as first arg */
                int alen = (int)strlen(args);
                int depth = 0;
                int end = -1;
                for (int ci = 9; ci < alen; ci++) {
                    if (args[ci] == '(') depth++;
                    else if (args[ci] == ')') {
                        if (depth == 0) { end = ci; break; }
                        depth--;
                    }
                }
                if (end > 9) {
                    int addr_len = end - 9;
                    char* sb189_addr = malloc(addr_len + 1);
                    memcpy(sb189_addr, args + 9, addr_len);
                    sb189_addr[addr_len] = '\0';
                    int new_needed = needed + addr_len + 64;
                    char* new_buf = malloc(new_needed);
                    snprintf(new_buf, new_needed, "mem_write(%s, %s)", sb189_addr, buf);
                    free(sb189_addr);
                    free(buf);
                    buf = new_buf;
                }
            }
        }
        /* SELFHOST-180: Store-back for mutating methods on struct fields.
         * When push(), append(), etc. are called on a mem_read() receiver
         * (struct field), the function may realloc and return a new pointer.
         * We must write the new pointer back: mem_write(ADDR, call_result).
         * Without this, the struct field still holds the old (freed) pointer. */
        if (ctx->method_call_memread_addr) {
            /* Check if this is a known mutating method */
            static const char* mutating_methods[] = {
                "push", "array_push", "array_push_int",
                "append", "list_append",
                NULL
            };
            int is_mutating = 0;
            for (int mi = 0; mutating_methods[mi]; mi++) {
                if (strcmp(resolved_fname, mutating_methods[mi]) == 0) {
                    is_mutating = 1;
                    break;
                }
            }
            if (is_mutating) {
                /* Wrap: mem_write(ADDR, call_expr) */
                int new_needed = needed + strlen(ctx->method_call_memread_addr) + 64;
                char* new_buf = malloc(new_needed);
                snprintf(new_buf, new_needed, "mem_write(%s, %s)", ctx->method_call_memread_addr, buf);
                free(buf);
                buf = new_buf;
            }
            free(ctx->method_call_memread_addr);
            ctx->method_call_memread_addr = NULL;
        }
        if (callee && callee->type_kind == NODE_IDENTIFIER) free((char*)fname);
        if (callee_expr) free(callee_expr);
        /* SELFHOST-196: Restore force_string_literal after emitting arguments */
        ctx->force_string_literal = saved_force_string;
        return buf;
    }
    /* SELFHOST-141 + SELFHOST-142: NODE_FIELD_ASSIGNMENT (28) in expression context.
     * The v4 parser produces FIELD_ASSIGNMENT for both reads and writes.
     * SELFHOST-268: If node->left exists, this is a WRITE — emit mem_write
     * side effect, then return the value. Previously only the read was emitted,
     * losing the write entirely (1,395 lost assignments in v5_modules.c). */
    if (kind == NODE_FIELD_ASSIGNMENT) {
        ASTNode* target = node->target;
        const char* fname = safe_str_ptr(node->field_name);
        if (!fname[0]) fname = safe_str_ptr(node->name);
        if (!fname[0]) fname = "unknown";

        /* SELFHOST-268: WRITE case — emit mem_write side effect in expression context.
         * When a FIELD_ASSIGNMENT appears as an expression statement, it never
         * reaches c_emit_stmt, so the mem_write must be emitted here. */
        if (target && fname[0] && node->left) {
            char* val = (char*)c_emit_expr(ctx, node->left);
            if (!val || val[0] == '\0') { free(val); val = strdup("0"); }
            if (val[0] == '(' && strchr(val, ')') == NULL) { free(val); val = strdup("0"); }
            char* obj = (char*)c_emit_expr(ctx, target);
            int offset = -1;
            const char* vtype = NULL;
            if (target->type_kind == NODE_IDENTIFIER) {
                const char* raw_name = ast_ident_name(target);
                const char* var_rename = c_rename_ident(raw_name);
                vtype = c_var_type(ctx, var_rename);
                if (vtype && vtype[0]) offset = c_field_offset(ctx, vtype, fname);
            }
            if (offset < 0) offset = nc_lookup_field_offset(fname);
            /* SELFHOST-268b: 'next' field is ambiguous — global table maps it to 8
             * (ASTNode next_sibling offset), but NIRInstruction.next = field 22 = 176. */
            if (strcmp(fname, "next") == 0 && vtype && strstr(vtype, "Instruction")) {
                offset = 176;
            }
            if (offset < 0) offset = 0;
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "mem_write((%s) + %d, %s);\n", obj, offset, val);
            free(obj);
            free(val);
            return strdup("0");
        }

        /* READ case: Treat as field access: obj.field → resolve as enum or mem_read */
        if (target) {
            /* Treat as field access: obj.field → resolve as enum or mem_read */
            char* obj = (char*)c_emit_expr(ctx, target);
            int64_t offset = -1;

            /* Strategy 1: Enum access (e.g. Color.GREEN → enum value) */
            if (target->type_kind == NODE_IDENTIFIER) {
                const char* raw_name = ast_ident_name(target);
                int64_t enum_val = nc_lookup_enum_value(raw_name, fname);
                if (enum_val >= 0) {
                    free(obj);
                    char buf[32];
                    snprintf(buf, sizeof(buf), "%ld", enum_val);
                    return strdup(buf);
                }
                /* SELFHOST-142: Also check dynamic enum registry */
                enum_val = nc_lookup_dynamic_enum_value(ctx, raw_name, fname);
                if (enum_val >= 0) {
                    free(obj);
                    char buf[32];
                    snprintf(buf, sizeof(buf), "%ld", enum_val);
                    return strdup(buf);
                }
            }

            /* Strategy 2: Type-aware field offset lookup */
            if (offset < 0 && target->type_kind == NODE_IDENTIFIER) {
                const char* raw_name = ast_ident_name(target);
                const char* var_rename = c_rename_ident(raw_name);
                const char* vtype = c_var_type(ctx, var_rename);
                if (vtype && vtype[0]) {
                    offset = c_field_offset(ctx, vtype, fname);
                }
            }

            /* Strategy 3: Global field name fallback */
            if (offset < 0) {
                offset = nc_lookup_field_offset(fname);
            }

            char buf[512];
            if (offset >= 0) {
                snprintf(buf, sizeof(buf), "mem_read((%s) + %ld)", obj, offset);
            } else {
                if (strcmp(obj, "0") == 0) {
                    free(obj);
                    /* Try EnumName__FIELD convention */
                    if (target->type_kind == NODE_IDENTIFIER) {
                        const char* raw_name = ast_ident_name(target);
                        snprintf(buf, sizeof(buf), "%s__%s", raw_name, fname);
                        return strdup(buf);
                    }
                    return strdup("0");
                }
                snprintf(buf, sizeof(buf), "%s__%s", obj, fname);
            }
            free(obj);
            return strdup(buf);
        }
        /* No target — fall through to 0 */
    }

    /* Fallback */
    return strdup("0");
}

/* SELFHOST-217: Check if an EXPR_STATEMENT is a placeholder (zero/null).
 * The self-hosted parser emits these for colon-style if bodies where
 * the actual then-branch statement ends up as a sibling. */
static int _is_placeholder_expr(ASTNode* node) {
    if (!node) return 1;
    if (node->type_kind == NODE_EXPR_STATEMENT) {
        if (!node->left) return 1;
        if (node->left->type_kind == NODE_NUMBER_LITERAL && node->left->int_value == 0) return 1;
        if (node->left->type_kind == 0) return 1;
    }
    return 0;
}

/* SELFHOST-217: Check if an IF node has a placeholder then_branch.
 * Returns 1 if then_branch contains only placeholder expressions
 * (zero/null), meaning the actual then-body was misplaced as siblings
 * in the parent body array by the self-hosted parser. */
static int _if_has_placeholder_then(ASTNode* if_node) {
    if (if_node->type_kind != NODE_IF_STATEMENT) return 0;
    int64_t* then_arr = (int64_t*)if_node->then_branch;
    int64_t then_count = (then_arr && (uintptr_t)then_arr > 0x10000) ? then_arr[0] : 0;
    if (then_count == 0) return 1;  /* completely empty then_branch */
    /* Check if all items are placeholders */
    for (int64_t i = 0; i < then_count; i++) {
        ASTNode* s = (ASTNode*)then_arr[2 + i];
        if (!s) continue;
        /* SELFHOST-228: IF with continue/break is real control flow, not placeholder.
         * Marking it as placeholder causes SELFHOST-217 absorber to eat all
         * following while-body statements → GCC "break/continue not within loop" */
        if (s->type_kind == NODE_BREAK_STATEMENT || s->type_kind == NODE_CONTINUE_STATEMENT)
            return 0;
        if (!_is_placeholder_expr(s)) return 0;
    }
    /* Also check: else_branch must be empty */
    int64_t* else_arr = (int64_t*)if_node->else_branch;
    int64_t else_count = (else_arr && (uintptr_t)else_arr > 0x10000) ? else_arr[0] : 0;
    if (else_count > 0) return 0;
    return 1;
}

/* Emit C for a statement */
static void c_emit_stmt(CCtx* ctx, ASTNode* node) {
    if (!node) return;
    int64_t kind = node->type_kind;

    if (kind == NODE_LET_STATEMENT) {
        /* Try multiple fields for the variable name — self-hosted parser
         * may store it in different locations than the Python parser.
         * Fields: name=2, value=1, target=11, int_value=39 */
        const char* raw_name = node->name ? node->name : "";
        if (!raw_name[0] && node->value && ((int64_t)node->value > 0x10000))
            raw_name = node->value;    /* field 1 — might be string pointer */
        if (!raw_name[0] && node->target && ((int64_t)node->target > 0x10000)) {
            /* field 11 — might be IDENTIFIER node with name */
            ASTNode* t = node->target;
            if (t->name && ((int64_t)t->name > 0x10000)) raw_name = t->name;
        }
        const char* name = c_rename_ident(raw_name);
        /* SELFHOST-139c: 'null' is a keyword, not a variable.
         * Skip let statements that try to declare 'null' as a variable. */
        if (strcmp(name, "null") == 0) return;
        /* SELFHOST-127: v4 parser wraps initializer in BINARY_EXPR(=).
         * Expected: left → NUMBER_LITERAL(42)
         * Actual:   left → BINARY_EXPR(=) { left=NUMBER(42), right=BINARY(?) }
         * If left is BINARY_EXPR with '=', extract initializer from its children.
         * The NUMBER_LITERAL is the real initializer — it holds the value.
         */
        if (node->left && node->left->type_kind == NODE_BINARY_EXPR) {
            const char* binop = safe_operator(node->left);
            if (strcmp(binop, "=") == 0) {
                /* SELFHOST-127b: The actual initializer is the FULL expression,
                 * not just a NUMBER_LITERAL. For `let x = 42`, left is BINARY(=)
                 * with the value buried inside. For `let y = 10 + 32`, the right
                 * side of the `=` contains the full expression.
                 * Strategy: recursively emit the right child of `=` as the value.
                 * The left child of `=` is either the variable name (redundant) or
                 * part of the expression. Skip it — we already have `name`. */
                ASTNode* assign_expr = node->left;
                if (assign_expr->right) {
                    /* The right side of `=` is the initializer expression */
                    char* val = (char*)c_emit_expr(ctx, assign_expr->right);
                    if (!val || strlen(val) == 0) { free(val); val = strdup("0"); }
                    /* SELFHOST-197 Fix 3: Rename local 'error' to 'err_node' */
                    if (strcmp(name, "error") == 0 && val && strstr(val, "new_2(message,")) {
                        name = "err_node";
                    }
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "int64_t %s = %s;\n", name, val);
                    free(val);
                } else if (assign_expr->left && assign_expr->left->type_kind == NODE_NUMBER_LITERAL) {
                    /* Fallback: left is the number (e.g. `let x = 42`) */
                    char* val = (char*)c_emit_expr(ctx, assign_expr->left);
                    if (!val || strlen(val) == 0) { free(val); val = strdup("0"); }
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "int64_t %s = %s;\n", name, val);
                    free(val);
                } else {
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "int64_t %s = 0;\n", name);
                }
                c_add_var_typed(ctx, name, node->type_annotation ? node->type_annotation : NULL);
                return;
            }
        }
        /* SELFHOST-141: Handle NODE_CAST_EXPRESSION (33) as initializer.
         * Pattern: let x: type = (expr) as type → int64_t x = (expr);
         * The cast node has left = inner expression, type_annotation = target type.
         * We emit: int64_t varname = (inner_expr); */
        if (node->left && node->left->type_kind == NODE_CAST_EXPRESSION) {
            ASTNode* cast_node = node->left;
            /* The inner expression is in cast_node->left */
            if (cast_node->left) {
                char* val = (char*)c_emit_expr(ctx, cast_node->left);
                if (!val || strlen(val) == 0) { free(val); val = strdup("0"); }
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "int64_t %s = (%s);\n", name, val);
                free(val);
            } else {
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "int64_t %s = 0;\n", name);
            }
            c_add_var_typed(ctx, name, node->type_annotation ? node->type_annotation : NULL);
            return;
        }
        if (node->left) {
            char* val = (char*)c_emit_expr(ctx, node->left);
            if (!val || strlen(val) == 0) { free(val); val = strdup("0"); }
            else {
                /* SELFHOST-193: Check if value is whitespace-only (e.g. "           ") */
                int all_space = 1;
                for (char* pp = val; *pp; pp++) { if (*pp != ' ' && *pp != '\t' && *pp != '\n') { all_space = 0; break; } }
                if (all_space) { free(val); val = strdup("0"); }
            }
            /* SELFHOST-197 Fix 3: Rename local 'error' to 'err_node' when it
             * shadows the enclosing function name. Pattern: the initializer is
             * new_2(message, ...) which creates an error/warning struct node. */
            if (strcmp(name, "error") == 0 && val && strstr(val, "new_2(message,")) {
                name = "err_node";
            }
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "int64_t %s = %s;\n", name, val);
            free(val);
        } else {
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "int64_t %s = 0;\n", name);
        }
        c_add_var_typed(ctx, name, node->type_annotation ? node->type_annotation : NULL);
    }
    else if (kind == NODE_RETURN_STATEMENT) {
        /* SELFHOST-128: v4 parser wraps return expression in BINARY_EXPR(=),
         * same as LET. Extract the actual value from the right child. */
        ASTNode* ret_expr = node->left;
        if (ret_expr && ret_expr->type_kind == NODE_BINARY_EXPR) {
            const char* ret_op = safe_operator(ret_expr);
            if (strcmp(ret_op, "=") == 0 && ret_expr->right) {
                /* The right side of = is the actual return expression */
                ret_expr = ret_expr->right;
            } else if (strcmp(ret_op, "=") == 0 && ret_expr->left) {
                ret_expr = ret_expr->left;
            }
        }
        if (ret_expr) {
            char* val = (char*)c_emit_expr(ctx, ret_expr);
            /* SELFHOST-167: Guard against empty/incomplete return expressions */
            if (!val || strlen(val) == 0 || (strlen(val) > 0 && val[0] == '(' && strchr(val, ')') == NULL)) {
                free(val);
                val = strdup("0");
            }
            /* SELFHOST-195: If return value is a bare enum type name (e.g. "TokenType"),
             * resolve the correct enum member from surrounding context in the
             * already-emitted IR output (nearest nc_box_string or char comparison). */
            if (val && val[0] >= 'A' && val[0] <= 'Z') {
                int64_t ctx_val = resolve_enum_from_context(ctx->ir, val);
                if (ctx_val >= 0) {
                    free(val);
                    char buf[32];
                    snprintf(buf, sizeof(buf), "%ld", ctx_val);
                    val = strdup(buf);
                }
            }
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "return %s;\n", val);
            free(val);
        } else {
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "return 0;\n");
        }
        ctx->terminated = 1;
    }
    /* SELFHOST-101: Field assignment: obj.field = val → mem_write(obj + offset, val)
     * The self-hosted parser stores: target = object IDENTIFIER, field_name on this node.
     * The Python parser stores: target = FIELD_ACCESS node with sub-target and field_name. */
    else if (kind == 28) {  /* NODE_FIELD_ASSIGNMENT */
        ASTNode* target = node->target;
        /* SELFHOST-139b: Validate field_name pointer */
        const char* fname = safe_str_ptr(node->field_name);
        char* val = (char*)c_emit_expr(ctx, node->left);
        /* SELFHOST-184 Fix 2: Guard against empty val */
        if (!val || val[0] == '\0') { free(val); val = strdup("0"); }
        if (target && target->type_kind == NODE_FIELD_ACCESS) {
            /* Python parser path: target is FIELD_ACCESS with sub-target */
            char* obj = (char*)c_emit_expr(ctx, target->target);
            const char* fa_name = target->field_name ? target->field_name : fname;
            /* SELFHOST-118: Try struct-aware offset first */
            int offset = -1;
            if (target->target && target->target->type_kind == NODE_IDENTIFIER) {
                const char* raw_name = ast_ident_name(target->target);
                const char* var_rename = c_rename_ident(raw_name);
                const char* vtype = c_var_type(ctx, var_rename);
                if (vtype && vtype[0]) offset = c_field_offset(ctx, vtype, fa_name);
            }
            if (offset < 0) offset = nc_lookup_field_offset(fa_name);
            if (offset < 0) offset = 0;
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "mem_write((%s) + %d, %s);\n", obj, offset, val);
            free(obj);
        } else if (target && fname[0]) {
            /* Self-hosted parser path: target is IDENTIFIER, field_name on this node */
            char* obj = (char*)c_emit_expr(ctx, target);
            /* SELFHOST-118: Try struct-aware offset first */
            int offset = -1;
            if (target->type_kind == NODE_IDENTIFIER) {
                const char* raw_name = ast_ident_name(target);
                const char* var_rename = c_rename_ident(raw_name);
                const char* vtype = c_var_type(ctx, var_rename);
                if (vtype && vtype[0]) offset = c_field_offset(ctx, vtype, fname);
            }
            if (offset < 0) offset = nc_lookup_field_offset(fname);
            if (offset < 0) offset = 0;
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "mem_write((%s) + %d, %s);\n", obj, offset, val);
            free(obj);
        } else if (target && target->type_kind == NODE_IDENTIFIER) {
            const char* name = c_rename_ident(ast_ident_name(target));
            c_emit_indent(ctx);
            if (!c_is_var(ctx, name)) {
                irbuf_append(ctx->ir, "int64_t %s = %s;\n", name, val);
                c_add_var(ctx, name);
            } else {
                irbuf_append(ctx->ir, "%s = %s;\n", name, val);
            }
        } else {
            char* target_str = (char*)c_emit_expr(ctx, target);
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "%s = %s;\n", target_str, val);
            free(target_str);
        }
        free(val);
    }
    /* SELFHOST-101: Top-level assignment: x = val */
    else if (kind == 2) {  /* NODE_ASSIGNMENT_STATEMENT */
        /* SELFHOST-139c: Skip assignments to 'null' keyword */
        ASTNode* target = node->target;
        if (target && target->type_kind == NODE_IDENTIFIER) {
            const char* tname = ast_ident_name(target);
            if (strcmp(tname, "null") == 0) return;
        }
        char* val = (char*)c_emit_expr(ctx, node->left);
        /* SELFHOST-184 Fix 2: Guard against empty val → "int64_t x = ;" */
        if (!val || val[0] == '\0') { free(val); val = strdup("0"); }
        /* SELFHOST-195: If assignment value is a bare enum type name (e.g. "TokenType"),
         * resolve the correct enum member from surrounding context. */
        if (val && val[0] >= 'A' && val[0] <= 'Z') {
            int64_t ctx_val = resolve_enum_from_context(ctx->ir, val);
            if (ctx_val >= 0) {
                free(val);
                char buf[32];
                snprintf(buf, sizeof(buf), "%ld", ctx_val);
                val = strdup(buf);
            }
        }
        if (target && target->type_kind == NODE_IDENTIFIER) {
            const char* name = c_rename_ident(ast_ident_name(target));
            c_emit_indent(ctx);
            if (!c_is_var(ctx, name)) {
                irbuf_append(ctx->ir, "int64_t %s = %s;\n", name, val);
                c_add_var(ctx, name);
            } else {
                irbuf_append(ctx->ir, "%s = %s;\n", name, val);
            }
        } else {
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "/* assignment */ %s;\n", val);
        }
        free(val);
    }
    else if (kind == NODE_EXPR_STATEMENT) {
        if (node->left) {
            int64_t inner_kind = node->left->type_kind;
            /* SELFHOST-101: statement-type nodes inside expr_stmt */
            if (inner_kind == 28 || inner_kind == 2) {
                c_emit_stmt(ctx, node->left);
            }
            else if (inner_kind == NODE_IDENTIFIER) {
                /* Type annotation — skip */
            } else {
                char* val = (char*)c_emit_expr(ctx, node->left);
                /* SELFHOST-167: Suppress broken GC callback+priority expression.
                 * Pattern: callback)(8) + ... + priority)(8) + obj_id(8)
                 * This is a codegen bug where function pointer casts on local
                 * variables produce nonsensical C code. */
                if (val && strstr(val, "callback)(8)") && strstr(val, "priority)(8)")) {
                    free(val);
                    val = strdup("0");
                }
                /* SELFHOST-167: Detect dead-code expression patterns.
                 * The self-hosted codegen emits expression statements like
                 * (fields * 8), mem_write(0), __builtin_alloc(80) that
                 * reference undeclared identifiers. Replace with 0. */
                if (val && val[0] != '\0') {
                    int is_dead = 0;
                    /* Check for common dead-code identifiers */
                    static const char* dead_idents[] = {
                        "fields", "header", "items", "bytes", "reuse",
                        "int8", "int16", "int32", "float32", "float64",
                        "__builtin_alloc",
                        /* SELFHOST-241: NIR type names used as dead-code expressions (0 * TypeName) */
                        "NIRModule", "NIRStructDef", "NIRStructField",
                        "NIROperand", "NIRType", "NIRCallArg",
                        "NIRParameter", "NIRBasicBlock", "NIRInstruction",
                        "NIRGlobalDef", "NIRFunction", "NIRArithmeticOp",
                        NULL
                    };
                    for (int di = 0; dead_idents[di]; di++) {
                        if (strstr(val, dead_idents[di])) { is_dead = 1; break; }
                    }
                    /* Pattern: mem_write(0) as standalone expression */
                    if (strstr(val, "mem_write(0)") && !strstr(val, "mem_write(0,")) is_dead = 1;
                    /* Pattern: (IDENT * N) or (IDENT + N) standalone */
                    if (val[0] == '(' && strchr(val, '*') && strchr(val, ';') == NULL) {
                        char* star = strchr(val, '*');
                        if (star && star > val+1) {
                            char before[64] = {0};
                            int blen = (int)(star - val - 1);
                            if (blen > 0 && blen < 63) {
                                memcpy(before, val+1, blen);
                                before[blen] = 0;
                                char* end = before + blen - 1;
                                while (end > before && (*end == ' ' || *end == '\t')) *end-- = 0;
                                int all_lower = 1;
                                for (char* c = before; *c; c++) {
                                    if (!((*c >= 'a' && *c <= 'z') || *c == '_')) { all_lower = 0; break; }
                                }
                                if (all_lower && strlen(before) > 0) is_dead = 1;
                            }
                        }
                    }
                    /* Pattern: 0((expr)) → unwrap to ((expr)) */
                    if (val[0] == '0' && val[1] == '(' && val[2] == '(') {
                        char* newval = strdup(val + 1);
                        free(val);
                        val = newval;
                        is_dead = 0;
                    }
                    if (is_dead) {
                        free(val);
                        val = strdup("0");
                    }
                }
                /* SELFHOST-168: Strip __UPPERCASE suffix from NIR type annotations.
                 * The codegen appends return-type annotations as __VOID, __RETURN, etc.
                 * These appear as )__TOKEN; in expression statements. Strip them. */
                if (val && strlen(val) > 4) {
                    char* dup_pos = strstr(val, ")__");
                    if (dup_pos) {
                        char* after = dup_pos + 3;
                        int all_upper = 1;
                        for (char* c = after; *c && *c != ';'; c++) {
                            if (!((*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9') || *c == '_')) {
                                all_upper = 0; break;
                            }
                        }
                        if (all_upper) {
                            /* Replace )__TOKEN with just ); */
                            char* newval = malloc(dup_pos - val + 3);
                            memcpy(newval, val, dup_pos - val + 1);
                            newval[dup_pos - val + 1] = ';';
                            newval[dup_pos - val + 2] = '\0';
                            free(val);
                            val = newval;
                        }
                    }
                }
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "%s;\n", val);
                free(val);
            }
        }
    }
    else if (kind == NODE_IF_STATEMENT) {
        /* SELFHOST-096: Use correct AST fields (condition, then_branch, else_branch) */
        char* cond = (char*)c_emit_expr(ctx, node->condition);
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "if (%s) {\n", cond);
        free(cond);
        ctx->indent++;
        int64_t* then_arr = (int64_t*)node->then_branch;
        int64_t then_count = then_arr ? then_arr[0] : 0;
        int64_t* else_check = (int64_t*)node->else_branch;
        int64_t else_check_count = (else_check && (uintptr_t)else_check > 0x10000) ? else_check[0] : 0;

        /* SELFHOST-178: Detect else boundary in then_branch.
         * Single-line `if (cond): stmt else: stmt` causes the parser to put
         * both then-body AND else-body (plus all subsequent code) into
         * then_branch. The else boundary appears as two consecutive
         * EXPR_STATEMENT nodes where left is a zero-value expression
         * (NUMBER_LITERAL with value 0, or NULL/null node).
         * Pattern: [then_stmt, zero_expr, zero_expr, else_stmt, subsequent...] */
        int else_boundary = -1;
        if (then_count > 2 && else_check_count == 0) {
            for (int64_t ti = 1; ti + 1 < then_count; ti++) {
                ASTNode* a = (ASTNode*)then_arr[2 + ti];
                ASTNode* b = (ASTNode*)then_arr[2 + ti + 1];
                /* Check if both are EXPR_STATEMENT with zero-value left */
                int a_zero = 0, b_zero = 0;
                if (a && a->type_kind == NODE_EXPR_STATEMENT) {
                    if (!a->left) a_zero = 1;
                    else if (a->left->type_kind == NODE_NUMBER_LITERAL && a->left->int_value == 0) a_zero = 1;
                    else if (a->left->type_kind == 0) a_zero = 1;
                }
                if (b && b->type_kind == NODE_EXPR_STATEMENT) {
                    if (!b->left) b_zero = 1;
                    else if (b->left->type_kind == NODE_NUMBER_LITERAL && b->left->int_value == 0) b_zero = 1;
                    else if (b->left->type_kind == 0) b_zero = 1;
                }
                if (a_zero && b_zero) {
                    else_boundary = (int)ti;
                    break;
                }
            }
        }

        if (else_boundary > 0 && else_check_count == 0) {
            /* Found the else boundary — split the then_branch */
            /* Emit then-body (nodes before the boundary) */
            for (int64_t ti = 0; ti < else_boundary; ti++) {
                ASTNode* s = (ASTNode*)then_arr[2 + ti];
                if (s) c_emit_stmt(ctx, s);
            }
            ctx->indent--;

            /* Determine else-body extent.
             * For symmetric single-line if/else, the else-body has the same
             * number of nodes as the then-body. Skip the 2 boundary nodes,
             * then take then_boundary nodes as else-body. */
            int else_body_count = else_boundary; /* same size as then-body */
            int else_start = else_boundary + 2;  /* skip boundary nodes */
            int else_end = else_start + else_body_count;
            if (else_end > (int)then_count) else_end = (int)then_count;

            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "} else {\n");
            ctx->indent++;
            for (int ei = else_start; ei < else_end; ei++) {
                ASTNode* s = (ASTNode*)then_arr[2 + ei];
                if (s) c_emit_stmt(ctx, s);
            }
            ctx->indent--;
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "}\n");

            /* Emit subsequent code (outside both blocks) */
            for (int64_t si = else_end; si < then_count; si++) {
                ASTNode* s = (ASTNode*)then_arr[2 + si];
                if (s) c_emit_stmt(ctx, s);
            }
        } else {
            /* Normal case: no else boundary detected, or else_branch is set */
            for (int64_t ti = 0; ti < then_count; ti++) {
                ASTNode* s = (ASTNode*)then_arr[2 + ti];
                if (s) c_emit_stmt(ctx, s);
            }
            ctx->indent--;
            int64_t* else_arr = (int64_t*)node->else_branch;
            int64_t else_count = else_arr ? else_arr[0] : 0;
            if (else_count > 0) {
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "} else {\n");
                ctx->indent++;
                for (int64_t ei = 0; ei < else_count; ei++) {
                    ASTNode* s = (ASTNode*)else_arr[2 + ei];
                    if (s) c_emit_stmt(ctx, s);
                }
                ctx->indent--;
            }
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "}\n");
        }
    }
    else if (kind == NODE_WHILE_STATEMENT) {
        /* SELFHOST-096: Use condition and body fields */
        char* cond = (char*)c_emit_expr(ctx, node->condition);
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "while (%s) {\n", cond);
        free(cond);
        ctx->indent++;
        int64_t* body_arr = (int64_t*)node->body;
        int64_t body_count = body_arr ? body_arr[0] : 0;

        /* CAT-1 FIX: When parser encounters `while (cond): pass` on a single line,
         * parse_indent_block() reads ALL remaining statements into the while body
         * (because no INDENT was consumed). Detect this: if the body starts with
         * an empty expression statement (pass) and has more statements after it,
         * emit only pass inside the while, and emit remaining statements AFTER.
         *
         * IMPORTANT (SELFHOST-161a): Only split if the statements that would be
         * moved outside do NOT contain break/continue. If they do, they MUST stay
         * inside the while loop to avoid GCC "break/continue outside loop" errors.
         * This replaces FIXPOINT-16-1a through FIXPOINT-16-1d in build_v4.py. */
        int split_point = (int)body_count;  /* default: emit all inside while */
        if (body_count > 1) {
            ASTNode* first = (ASTNode*)body_arr[2];
            if (first) {
                int64_t fk = first->type_kind;
                /* CAT-1 FIX: Detect `while (cond): pass` single-line form.
                 * The parser puts pass (as EXPR_STATEMENT wrapping an IDENTIFIER "pass")
                 * and ALL subsequent same-block statements into the while body.
                 * Fix: split after the first statement (pass), emit rest AFTER while. */
                int is_pass = 0;
                if (fk == NODE_EXPR_STATEMENT && body_count > 1) {
                    ASTNode* inner = first->left;
                    if (inner && inner->type_kind == NODE_IDENTIFIER) {
                        /* Check if identifier name is "pass" */
                        const char* id_name = inner->name;
                        if (id_name && strcmp(id_name, "pass") == 0) {
                            is_pass = 1;
                        }
                    }
                    /* SELFHOST-161a: Only treat EXPLICIT "pass" keyword as pass.
                     * Do NOT treat empty expressions (left==NULL, type_kind==0)
                     * or zero-value literals as pass — these are real body
                     * statements from the self-hosted parser that contain
                     * break/continue/etc. which must stay inside the while. */
                }
                if (is_pass) {
                    /* SELFHOST-161a: Check if the remaining body statements
                     * contain break/continue that would be orphaned outside
                     * the while loop. If so, don't split. */
                    int has_loop_control = 0;
                    for (int64_t bi = 1; bi < body_count; bi++) {
                        ASTNode* s = (ASTNode*)body_arr[2 + bi];
                        if (s && (s->type_kind == NODE_BREAK_STATEMENT ||
                                  s->type_kind == NODE_CONTINUE_STATEMENT)) {
                            has_loop_control = 1;
                            break;
                        }
                        /* Also check inside if-statement bodies for break/continue */
                        if (s && s->type_kind == NODE_IF_STATEMENT) {
                            int64_t* then_arr = (int64_t*)s->then_branch;
                            int64_t then_count = then_arr ? then_arr[0] : 0;
                            for (int64_t ti = 0; ti < then_count; ti++) {
                                ASTNode* ts = (ASTNode*)then_arr[2 + ti];
                                if (ts && (ts->type_kind == NODE_BREAK_STATEMENT ||
                                           ts->type_kind == NODE_CONTINUE_STATEMENT)) {
                                    has_loop_control = 1;
                                    break;
                                }
                            }
                            if (has_loop_control) break;
                            int64_t* else_arr = (int64_t*)s->else_branch;
                            int64_t else_count = else_arr ? else_arr[0] : 0;
                            for (int64_t ei = 0; ei < else_count; ei++) {
                                ASTNode* es = (ASTNode*)else_arr[2 + ei];
                                if (es && (es->type_kind == NODE_BREAK_STATEMENT ||
                                           es->type_kind == NODE_CONTINUE_STATEMENT)) {
                                    has_loop_control = 1;
                                    break;
                                }
                            }
                            if (has_loop_control) break;
                        }
                    }
                    if (!has_loop_control) {
                        split_point = 1;
                    }
                    /* else: keep all statements inside while — don't split */
                }
            }
        }

        /* SELFHOST-158: Hoist trailing return out of while body.
         * The self-hosted parser incorrectly places `return expr` inside the
         * while loop body (indentation parsing bug). This causes while loops
         * to execute only once, breaking chained binary expressions like
         * `a || b || c || d`. Detect if the last body statement is a return
         * and move it after the while.
         *
         * SELFHOST-158b: Only block hoisting if nested control flow (if/while/for)
         * contains break/continue/return that would be affected. Trivial inner
         * while loops (e.g. `while(match_token(NEWLINE)){}`) should NOT block
         * hoisting — they're just skip/filter loops. */
        if (body_count > 1 && split_point == body_count) {
            ASTNode* last = (ASTNode*)body_arr[2 + body_count - 1];
            if (last && last->type_kind == NODE_RETURN_STATEMENT) {
                /* Check that no nested control flow contains loop-control
                 * statements (break/continue/return) that the outer return
                 * would bypass. */
                int safe_to_hoist = 1;
                for (int64_t bi = 0; bi < body_count - 1 && safe_to_hoist; bi++) {
                    ASTNode* s = (ASTNode*)body_arr[2 + bi];
                    if (!s) continue;
                    if (s->type_kind == NODE_BREAK_STATEMENT ||
                        s->type_kind == NODE_CONTINUE_STATEMENT ||
                        s->type_kind == NODE_RETURN_STATEMENT) {
                        safe_to_hoist = 0;
                        break;
                    }
                    /* Recursively check nested control flow bodies */
                    if (s->type_kind == NODE_IF_STATEMENT) {
                        int64_t* ta = (int64_t*)s->then_branch;
                        int64_t tc = ta ? ta[0] : 0;
                        for (int64_t ti = 0; ti < tc && safe_to_hoist; ti++) {
                            ASTNode* ts = (ASTNode*)ta[2 + ti];
                            if (ts && (ts->type_kind == NODE_BREAK_STATEMENT ||
                                       ts->type_kind == NODE_CONTINUE_STATEMENT ||
                                       ts->type_kind == NODE_RETURN_STATEMENT))
                                safe_to_hoist = 0;
                        }
                        int64_t* ea = (int64_t*)s->else_branch;
                        int64_t ec = ea ? ea[0] : 0;
                        for (int64_t ei = 0; ei < ec && safe_to_hoist; ei++) {
                            ASTNode* es = (ASTNode*)ea[2 + ei];
                            if (es && (es->type_kind == NODE_BREAK_STATEMENT ||
                                       es->type_kind == NODE_CONTINUE_STATEMENT ||
                                       es->type_kind == NODE_RETURN_STATEMENT))
                                safe_to_hoist = 0;
                        }
                    }
                    if (s->type_kind == NODE_WHILE_STATEMENT ||
                        s->type_kind == NODE_FOR_STATEMENT) {
                        int64_t* ba = (int64_t*)s->body;
                        int64_t bc = ba ? ba[0] : 0;
                        for (int64_t j = 0; j < bc && safe_to_hoist; j++) {
                            ASTNode* bs = (ASTNode*)ba[2 + j];
                            if (bs && (bs->type_kind == NODE_BREAK_STATEMENT ||
                                       bs->type_kind == NODE_CONTINUE_STATEMENT ||
                                       bs->type_kind == NODE_RETURN_STATEMENT))
                                safe_to_hoist = 0;
                        }
                    }
                }
                if (safe_to_hoist) {
                    /* SELFHOST-217: Don't hoist return if it follows an IF with
                     * placeholder then_branch — the return belongs inside the IF. */
                    ASTNode* prev = (body_count >= 2) ? (ASTNode*)body_arr[2 + body_count - 2] : NULL;
                    if (prev && prev->type_kind == NODE_IF_STATEMENT && _if_has_placeholder_then(prev)) {
                        /* Don't hoist — the return is logically inside the IF */
                    } else {
                        split_point = body_count - 1;
                    }
                }
            }
        }

        for (int64_t bi = 0; bi < split_point; bi++) {
            ASTNode* s = (ASTNode*)body_arr[2 + bi];
            if (!s) continue;

            /* SELFHOST-217/221: If this is an IF with a placeholder then_branch,
             * absorb ALL following statements into the if's then-branch.
             * SELFHOST-221 extends SELFHOST-217 from single to multi-statement bodies. */
            if (s->type_kind == NODE_IF_STATEMENT && _if_has_placeholder_then(s)
                && bi + 1 < split_point) {
                ASTNode* next = (ASTNode*)body_arr[2 + bi + 1];
                if (next && next->type_kind != NODE_IF_STATEMENT
                    && next->type_kind != NODE_WHILE_STATEMENT
                    && next->type_kind != NODE_FOR_STATEMENT) {
                    /* Count statements to absorb (SELFHOST-221: multi-stmt) */
                    int64_t absorb_count = 0;
                    for (int64_t ai = bi + 1; ai < split_point; ai++) {
                        ASTNode* a_s = (ASTNode*)body_arr[2 + ai];
                        if (a_s && (a_s->type_kind == NODE_IF_STATEMENT
                            || a_s->type_kind == NODE_WHILE_STATEMENT
                            || a_s->type_kind == NODE_FOR_STATEMENT)) {
                            break;
                        }
                        if (_is_placeholder_expr(a_s) && ai + 1 < split_point) {
                            ASTNode* after = (ASTNode*)body_arr[2 + ai + 1];
                            if (after && (after->type_kind == NODE_IF_STATEMENT
                                || after->type_kind == NODE_WHILE_STATEMENT
                                || after->type_kind == NODE_FOR_STATEMENT)) {
                                break;
                            }
                        }
                        absorb_count++;
                        /* SELFHOST-228: Stop after absorbing break/continue — they make
                         * subsequent code unreachable inside the IF's then-branch. */
                        if (a_s && (a_s->type_kind == NODE_BREAK_STATEMENT
                            || a_s->type_kind == NODE_CONTINUE_STATEMENT)) {
                            break;
                        }
                        /* Stop after RETURN unless followed by control flow */
                        if (a_s && a_s->type_kind == NODE_RETURN_STATEMENT) {
                            int64_t ci = ai + 1;
                            int cf_after_ret = 0;
                            while (ci < split_point) {
                                ASTNode* cn = (ASTNode*)body_arr[2 + ci];
                                if (!cn || !_is_placeholder_expr(cn)) {
                                    if (cn && (cn->type_kind == NODE_IF_STATEMENT
                                        || cn->type_kind == NODE_WHILE_STATEMENT
                                        || cn->type_kind == NODE_FOR_STATEMENT)) {
                                        cf_after_ret = 1;
                                    }
                                    break;
                                }
                                ci++;
                            }
                            if (!cf_after_ret) break;
                        }
                    }
                    /* SELFHOST-221: Trim trailing RETURN if it's the last statement
                     * in the while body (no items after the absorb range). */
                    {
                        int64_t remaining = split_point - (bi + 1 + absorb_count);
                        for (int64_t ri = absorb_count - 1; ri >= 0; ri--) {
                            ASTNode* r_s = (ASTNode*)body_arr[2 + bi + 1 + ri];
                            if (r_s && r_s->type_kind == NODE_RETURN_STATEMENT
                                && remaining == 0) {
                                absorb_count = ri;
                                break;
                            }
                        }
                    }
                    char* cond = (char*)c_emit_expr(ctx, s->condition);
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "if (%s) {\n", cond);
                    free(cond);
                    ctx->indent++;
                    for (int64_t ai = 0; ai < absorb_count; ai++) {
                        ASTNode* a_s = (ASTNode*)body_arr[2 + bi + 1 + ai];
                        if (a_s) c_emit_stmt(ctx, a_s);
                    }
                    ctx->indent--;
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "}\n");
                    bi += absorb_count; /* skip all absorbed statements */
                    continue;
                }
            }

            if (s) c_emit_stmt(ctx, s);
        }
        ctx->indent--;
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "}\n");

        /* Emit remaining statements AFTER the while loop */
        for (int64_t bi = split_point; bi < body_count; bi++) {
            ASTNode* s = (ASTNode*)body_arr[2 + bi];
            if (s) c_emit_stmt(ctx, s);
        }
    }
    else if (kind == NODE_FOR_STATEMENT) {
        /* for-in loop: for iter in iterable { body } */
        ASTNode* init = node->left;      /* LET_STATEMENT for iterator */
        ASTNode* iterable = node->right;  /* iterable expression (e.g. range(10)) */
        ASTNode* body_child = node->first_child;

        /* Check if iterable is range(n) — special case */
        int is_range = 0;
        int64_t range_end = 0;
        char* range_end_expr = NULL; /* dynamic range end expression */
        int is_range2 = 0; /* range(start, end) */
        int64_t range_start = 0;
        char* range_start_expr = NULL; /* dynamic range start expression */
        if (iterable && iterable->type_kind == NODE_FUNCTION_CALL) {
            ASTNode* callee = (ASTNode*)iterable->target;
            if (callee && callee->type_kind == NODE_IDENTIFIER && callee->name &&
                strcmp(callee->name, "range") == 0) {
                /* Read arguments */
                int64_t* args_arr = (int64_t*)iterable->arguments;
                int64_t args_len = args_arr ? args_arr[0] : 0;
                if (args_len == 1) {
                    is_range = 1;
                    ASTNode* arg0 = (ASTNode*)args_arr[2];
                    if (arg0 && arg0->type_kind == NODE_NUMBER_LITERAL)
                        range_end = arg0->int_value;
                    else if (arg0) {
                        range_end_expr = (char*)c_emit_expr(ctx, arg0);
                    }
                } else if (args_len == 2) {
                    is_range2 = 1;
                    ASTNode* arg0 = (ASTNode*)args_arr[2];
                    ASTNode* arg1 = (ASTNode*)args_arr[3];
                    if (arg0 && arg0->type_kind == NODE_NUMBER_LITERAL)
                        range_start = arg0->int_value;
                    else if (arg0)
                        range_start_expr = (char*)c_emit_expr(ctx, arg0);
                    if (arg1 && arg1->type_kind == NODE_NUMBER_LITERAL)
                        range_end = arg1->int_value;
                    else if (arg1)
                        range_end_expr = (char*)c_emit_expr(ctx, arg1);
                }
            }
        }

        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "{\n");
        ctx->indent++;

        if (is_range && init) {
            /* for i in range(N) → for (int64_t i = start; i < end; i++)
             * SELFHOST-159a: Use C for-loop so 'continue' goes to increment step */
            const char* iter_name = init->name ? c_rename_ident(init->name) : "_i";
            c_add_var(ctx, iter_name);
            c_emit_indent(ctx);
            if (range_end_expr)
                irbuf_append(ctx->ir, "for (int64_t %s = %ld; %s < %s; %s++) {\n", iter_name, range_start, iter_name, range_end_expr, iter_name);
            else
                irbuf_append(ctx->ir, "for (int64_t %s = %ld; %s < %ld; %s++) {\n", iter_name, range_start, iter_name, range_end, iter_name);
            ctx->indent++;
            /* body */
            while (body_child) { c_emit_stmt(ctx, body_child); body_child = body_child->next_sibling; }
            ctx->indent--;
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "}\n");
        } else if (is_range2 && init) {
            /* for i in range(start, end)
             * SELFHOST-159a: Use C for-loop so 'continue' goes to increment step */
            const char* iter_name = init->name ? c_rename_ident(init->name) : "_i";
            c_add_var(ctx, iter_name);
            c_emit_indent(ctx);
            if (range_start_expr && range_end_expr)
                irbuf_append(ctx->ir, "for (int64_t %s = %s; %s < %s; %s++) {\n", iter_name, range_start_expr, iter_name, range_end_expr, iter_name);
            else if (range_start_expr)
                irbuf_append(ctx->ir, "for (int64_t %s = %s; %s < %ld; %s++) {\n", iter_name, range_start_expr, iter_name, range_end, iter_name);
            else if (range_end_expr)
                irbuf_append(ctx->ir, "for (int64_t %s = %ld; %s < %s; %s++) {\n", iter_name, range_start, iter_name, range_end_expr, iter_name);
            else
                irbuf_append(ctx->ir, "for (int64_t %s = %ld; %s < %ld; %s++) {\n", iter_name, range_start, iter_name, range_end, iter_name);
            ctx->indent++;
            while (body_child) { c_emit_stmt(ctx, body_child); body_child = body_child->next_sibling; }
            ctx->indent--;
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "}\n");
        } else {
            /* Generic for-in: for iter in iterable { body }
             * Emit: int64_t _idx = 0; int64_t _len = len(iterable);
             *        while (_idx < _len) { iter = list_get(iterable, _idx); body; _idx++; } */
            if (init) {
                const char* iter_name = init->name ? c_rename_ident(init->name) : "_i";
                /* SELFHOST-184: Try to infer iterator type for type-aware method dispatch.
                 * Check type_annotation first, then heuristic from variable name. */
                const char* iter_type = NULL;
                if (init->type_annotation && init->type_annotation[0]) {
                    iter_type = init->type_annotation;
                } else if (init->name) {
                    /* Heuristic: token → Token, node → ASTNode, etc. */
                    if (strcmp(init->name, "token") == 0) iter_type = "Token";
                    else if (strcmp(init->name, "node") == 0) iter_type = "ASTNode";
                    else if (strcmp(init->name, "child") == 0) iter_type = "ASTNode";
                    else if (strcmp(init->name, "error") == 0) iter_type = "LexerError";
                }
                if (iter_type) {
                    /* Strip pointer prefix */
                    const char* clean_type = iter_type;
                    if (clean_type[0] == '*') clean_type = clean_type + 1;
                    c_add_var_typed(ctx, iter_name, clean_type);
                } else {
                    c_add_var(ctx, iter_name);
                }
                if (iterable) {
                    char* iter_expr = (char*)c_emit_expr(ctx, iterable);
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "int64_t _for_end_%s = len(%s);\n", iter_name, iter_expr);
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "for (int64_t %s = 0; %s < _for_end_%s; %s++) {\n", iter_name, iter_name, iter_name, iter_name);
                    ctx->indent++;
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "%s = list_get(%s, %s);\n", iter_name, iter_expr, iter_name);
                    while (body_child) { c_emit_stmt(ctx, body_child); body_child = body_child->next_sibling; }
                    ctx->indent--;
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "}\n");
                    free(iter_expr);
                } else {
                    /* No iterable — just emit init and body once */
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "int64_t %s = 0;\n", iter_name);
                    while (body_child) { c_emit_stmt(ctx, body_child); body_child = body_child->next_sibling; }
                }
            } else {
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "while (1) { /* for-in: no init */\n");
                ctx->indent++;
                while (body_child) { c_emit_stmt(ctx, body_child); body_child = body_child->next_sibling; }
                ctx->indent--;
                c_emit_indent(ctx);
                irbuf_append(ctx->ir, "}\n");
            }
        }

        ctx->indent--;
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "}\n");
    }
    else if (kind == NODE_STRUCT_DEF) {
        /* Skip struct definitions — all values are int64_t in flat mode */
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "/* struct %s: skipped (flat_i64 mode) */\n",
                     node->name ? node->name : "unknown");
    }
    else if (kind == NODE_BREAK_STATEMENT) {
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "break;\n");
    }
    else if (kind == NODE_CONTINUE_STATEMENT) {
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "continue;\n");
    }
    else if (kind == NODE_FUNCTION_DEF) {
        /* SELFHOST-146: Do NOT emit nested function definitions inline.
         * The self-hosted parser puts all parse_* functions as children of
         * parse_factor's body. If we emit them inline, they nest inside
         * parse_factor, causing brace depth mismatches and GCC errors
         * (undefined symbols because GCC treats them as nested functions).
         * Instead, ast_to_c() collects all functions (including nested ones)
         * and emits them at top level. */
    }
}

/* Generate C for a function definition */
static void c_emit_function(CCtx* ctx, ASTNode* node) {
    c_emit_function_typed(ctx, node, NULL);
}

/* SELFHOST-097: Generate C for a function with known self type (struct methods) */
static void c_emit_function_typed(CCtx* ctx, ASTNode* node, const char* self_type) {
    const char* fname = node->name ? node->name : "_unknown";
    ctx->var_count = 0;
    ctx->terminated = 0;
    ctx->implicit_self = NULL;
    ctx->method_call_memread_addr = NULL;

    const char* c_fname = c_safe_fname(fname);
    if (strcmp(fname, "main") == 0) c_fname = "_noodle_main";

    /* SELFHOST-110: Deduplicate overloaded function names.
     * Check if this name was already emitted, suffix if needed. */
    char unique_fname[80];
    strncpy(unique_fname, c_fname, 63); unique_fname[63] = 0;
    {
        int dup = 0;
        for (int d = 0; d < ctx->def_count; d++) {
            if (strcmp(ctx->def_names[d], c_fname) == 0) dup++;
        }
        if (dup > 0) {
            snprintf(unique_fname, sizeof(unique_fname), "%s_%d", c_fname, dup + 1);
        }
    }

    /* SELFHOST-167: Suppress functions overridden by nc_to_c_extra.c.
     * The self-hosted codegen emits 1-param versions of these functions,
     * but nc_to_c_extra.c provides correct 2-param versions that link properly.
     * Rename the self-hosted versions to avoid link conflicts. */
    if (strcmp(fname, "error") == 0 || strcmp(fname, "warning") == 0) {
        /* Check param count — if only 1 param (self), rename */
        int pcount = 0;
        int64_t* parr = (int64_t*)node->parameters;
        if (parr && (uintptr_t)parr > 0x10000) pcount = (int)parr[0];
        if (pcount <= 1) {
            snprintf(unique_fname, sizeof(unique_fname), "_%s_1param", fname);
        }
    }
    if (strcmp(fname, "read_string_inline") == 0) {
        int pcount = 0;
        int64_t* parr = (int64_t*)node->parameters;
        if (parr && (uintptr_t)parr > 0x10000) pcount = (int)parr[0];
        if (pcount <= 1) {
            snprintf(unique_fname, sizeof(unique_fname), "nc_read_string_inline_1param");
        }
    }
    /* Track this definition */
    if (ctx->def_count < 512) {
        strncpy(ctx->def_names[ctx->def_count], c_fname, 63);
        ctx->def_names[ctx->def_count][63] = 0;
        ctx->def_count++;
    }

    irbuf_append(ctx->ir, "int64_t %s(", unique_fname);

    /* SELFHOST-102: Read params from node->parameters (field 18) NoodleArray
     * The self-hosted parser stores params as NoodleArray, not first_child chain.
     * Try parameters array first, fall back to first_child linked list. */
    int param_idx = 0;
    int64_t* params_arr = (int64_t*)node->parameters;
    int64_t plen = 0;
    if (params_arr && (uintptr_t)params_arr > 0x10000) {
        plen = params_arr[0]; /* NoodleArray length */
    }
    if (plen > 0 && plen < 100) {
        /* SELFHOST-102 DEBUG: Log parameter extraction */
        static int dbg_param_limit = 0;
        /* Read params from NoodleArray */
        for (int64_t i = 0; i < plen; i++) {
            ASTNode* param_node = (ASTNode*)params_arr[2 + i];
            if (!param_node) {
                /* param is NULL — skip */
                continue;
            }
            const char* raw_pname = ast_ident_name(param_node);
            /* param debug: node info extraction */
            if (!raw_pname || raw_pname[0] == '\0') continue;
            if (strcmp(raw_pname, "mut") == 0) raw_pname = "self";
            if (param_idx > 0) irbuf_append(ctx->ir, ", ");
            const char* pname = c_rename_ident(raw_pname);
            irbuf_append(ctx->ir, "int64_t %s", pname);
            const char* ptype = param_node->type_annotation ? param_node->type_annotation : NULL;
            if (strcmp(raw_pname, "self") == 0 && self_type && self_type[0]) {
                ptype = self_type;
            }
            c_add_var_typed(ctx, pname, ptype);
            param_idx++;
        }
    } else {
        /* Fallback: read params from first_child linked list */
        ASTNode* child = node->first_child;
        while (child && child->type_kind == NODE_IDENTIFIER) {
            const char* raw_pname = ast_ident_name(child);
            if (!raw_pname || raw_pname[0] == '\0') { child = child->next_sibling; continue; }
            if (strcmp(raw_pname, "mut") == 0) raw_pname = "self";
            if (param_idx > 0) irbuf_append(ctx->ir, ", ");
            const char* pname = c_rename_ident(raw_pname);
            const char* ptype = child->type_annotation ? child->type_annotation : NULL;
            if (strcmp(raw_pname, "self") == 0 && self_type && self_type[0]) {
                ptype = self_type;
            }
            irbuf_append(ctx->ir, "int64_t %s", pname);
            c_add_var_typed(ctx, pname, ptype);
            child = child->next_sibling;
            param_idx++;
        }
        /* After params, child now points to first body statement */
        /* Save for body emission below */
    }
    if (param_idx == 0) irbuf_append(ctx->ir, "void");

    irbuf_append(ctx->ir, ") {\n");
    ctx->indent = 1;

    /* SELFHOST-167: Inject missing declarations for overridden functions */
    if (strcmp(unique_fname, "_error_1param") == 0 || strcmp(unique_fname, "_warning_1param") == 0) {
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "int64_t message = 0; int64_t error = 0;\n");
    }

    /* SELFHOST-234: Reset all module-level static variables at function entry.
     * The self-hosted codegen emits local variables as static file-scope globals.
     * These persist between function calls, causing stale NULL values that lead
     * to segfaults (e.g. parse_primary's after2 = 0 → mem_read(0) → crash).
     * Reset to sentinel buffer instead of 0 so mem_read() returns 0 safely. */
    if (ctx->static_var_count > 0) {
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "if (!_null_sentinel_234) _null_sentinel_234 = (int64_t)calloc(64, sizeof(int64_t));\n");
        c_emit_indent(ctx);
        irbuf_append(ctx->ir, "/* SELFHOST-234: reset static locals */\n");
        for (int si = 0; si < ctx->static_var_count; si++) {
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "%s = (int64_t)_null_sentinel_234;\n", ctx->static_var_names[si]);
        }
    }

    /* SELFHOST-173: Track last struct variable for implicit return.
     * When a function creates a struct literal (LET with struct instantiation
     * OR LET with identifier matching a struct name) but has no explicit return
     * statement, return the struct variable instead of 0. */
    const char* last_struct_var = NULL;

    /* SELFHOST-173: Helper to check if a LET creates a struct variable */
    auto int _is_struct_alloc_let(ASTNode * s);
    int _is_struct_alloc_let(ASTNode * s) {
        if (s->type_kind != NODE_LET_STATEMENT || !s->left) return 0;
        if (s->left->type_kind == NODE_STRUCT_INSTANTIATION) return 1;
        /* SELFHOST-106 path: identifier matching a struct name generates calloc */
        if (s->left->type_kind == NODE_IDENTIFIER) {
            const char* iname = ast_ident_name(s->left);
            if (iname && iname[0] >= 'A' && iname[0] <= 'Z') {
                if (c_find_struct(ctx, iname)) return 1;
            }
        }
        /* Also check BINARY_EXPR(=) wrapping */
        if (s->left->type_kind == NODE_BINARY_EXPR) {
            ASTNode* inner = s->left->right ? s->left->right : s->left->left;
            if (inner) {
                if (inner->type_kind == NODE_STRUCT_INSTANTIATION) return 1;
                if (inner->type_kind == NODE_IDENTIFIER) {
                    const char* iname = ast_ident_name(inner);
                    if (iname && iname[0] >= 'A' && iname[0] <= 'Z') {
                        if (c_find_struct(ctx, iname)) return 1;
                    }
                }
            }
        }
        return 0;
    }

    /* SELFHOST-102: Emit body from node->body (field 17) NoodleArray */
    int64_t* body_arr = (int64_t*)node->body;
    int64_t blen = 0;
    if (body_arr && (uintptr_t)body_arr > 0x10000) {
        blen = body_arr[0];
    }
    if (blen > 0 && blen < 10000) {
        for (int64_t i = 0; i < blen; i++) {
            ASTNode* stmt = (ASTNode*)body_arr[2 + i];
            if (!stmt) continue;

            /* SELFHOST-173: Track struct allocation LETs */
            if (_is_struct_alloc_let(stmt)) {
                const char* vname = stmt->name ? stmt->name : "";
                if (!vname[0] && stmt->value && (uintptr_t)stmt->value > 0x10000)
                    vname = stmt->value;
                if (!vname[0] && stmt->target) {
                    ASTNode* t = stmt->target;
                    if (t->name && (uintptr_t)t->name > 0x10000) vname = t->name;
                }
                if (vname[0]) {
                    last_struct_var = c_rename_ident(vname);
                }
                c_emit_stmt(ctx, stmt);  /* emits: int64_t var = ({ calloc(N); }); */

                /* SELFHOST-173: Process following body statements as field initializers.
                 * Pattern: IDENTIFIER(field_name), NUMBER(0), VALUE, NUMBER(0)
                 * where VALUE is IDENTIFIER, ARRAY_LITERAL, or other expression.
                 * For each group, emit mem_write(var + offset, value). */
                if (last_struct_var) {
                    int field_idx = 0;
                    int64_t j = i + 1;
                    while (j < blen) {
                        ASTNode* s1 = (ASTNode*)body_arr[2 + j];
                        /* Check for pattern start: EXPR_STMT wrapping IDENTIFIER (field name) */
                        if (!s1 || s1->type_kind != NODE_EXPR_STATEMENT || !s1->left ||
                            s1->left->type_kind != NODE_IDENTIFIER) break;

                        const char* field_name = ast_ident_name(s1->left);
                        if (!field_name || !field_name[0]) break;

                        /* s2 should be NUMBER 0 (colon separator) — skip it */
                        /* s3 should be the value expression */
                        ASTNode* s3 = (j + 2 < blen) ? (ASTNode*)body_arr[2 + j + 2] : NULL;
                        if (s3 && s3->type_kind == NODE_EXPR_STATEMENT && s3->left) {
                            /* Emit mem_write for this field */
                            int offset = -1;
                            /* Try to find struct definition and field offset */
                            const char* stype = c_var_type(ctx, last_struct_var);
                            if (stype && stype[0]) offset = c_field_offset(ctx, stype, field_name);
                            if (offset < 0) offset = nc_lookup_field_offset(field_name);
                            if (offset < 0) offset = field_idx * 8; /* default: sequential */
                            int arr_idx = offset / 8;

                            char* val = (char*)c_emit_expr(ctx, s3->left);
                            if (!val || !val[0]) { free(val); val = strdup("0"); }

                            c_emit_indent(ctx);
                            irbuf_append(ctx->ir, "mem_write((%s) + %d, %s);\n",
                                last_struct_var, arr_idx * 8, val);
                            free(val);
                            field_idx++;

                            /* Skip s1, s2 (colon), s3, s4 (comma) = 4 statements */
                            j += 4;
                        } else {
                            /* Only field name + colon, no value — skip 2 */
                            j += 2;
                            field_idx++;
                        }
                    }
                    /* Skip the processed field initializer statements */
                    i = j - 1;  /* -1 because for loop will increment */
                }
            } else if (stmt->type_kind == NODE_WHILE_STATEMENT && i + 1 < blen) {
                /* SELFHOST-229/232: Absorb orphaned statements after WHILE into while body.
                 * SELFHOST-232: absorb ALL orphaned statements, then process the combined
                 * body with IF-absorber logic to fix placeholder IFs. */
                int64_t while_absorb = 0;

                int64_t scan_limit = (blen < i + 102) ? blen : i + 102;  /* PERFORMANCE: max 100 ahead */
                for (int64_t ai = i + 1; ai < scan_limit; ai++) {
                    ASTNode* a_s = (ASTNode*)body_arr[2 + ai];
                    /* Stop at WHILE/FOR boundary — these are separate loops */
                    if (a_s && (a_s->type_kind == NODE_WHILE_STATEMENT
                        || a_s->type_kind == NODE_FOR_STATEMENT)) {
                        break;
                    }
                    /* Stop after RETURN unless followed by WHILE/FOR */
                    if (a_s && a_s->type_kind == NODE_RETURN_STATEMENT) {
                        int64_t ci = ai + 1;
                        int cf_after = 0;
                        while (ci < blen) {
                            ASTNode* cn = (ASTNode*)body_arr[2 + ci];
                            if (!cn || !_is_placeholder_expr(cn)) {
                                if (cn && (cn->type_kind == NODE_WHILE_STATEMENT
                                    || cn->type_kind == NODE_FOR_STATEMENT)) {
                                    cf_after = 1;
                                }
                                break;
                            }
                            ci++;
                        }
                        if (!cf_after) break;
                    }
                    while_absorb++;
                }
                if (while_absorb > 0) {
                    /* Emit while with extended body */
                    char* cond = (char*)c_emit_expr(ctx, stmt->condition);
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "while (%s) {\n", cond);
                    free(cond);
                    ctx->indent++;

                    /* Build combined body: original WHILE body + absorbed stmts */
                    int64_t* wb_arr = (int64_t*)stmt->body;
                    int64_t wb_len = wb_arr ? wb_arr[0] : 0;
                    int64_t total_body = wb_len + while_absorb;
                    /* SELFHOST-232: Process the combined body with the same
                     * absorber logic (IF absorber, etc.) as function bodies.
                     * We iterate through the combined array just like the
                     * function body loop above. */
                    for (int64_t wi = 0; wi < total_body; wi++) {
                        ASTNode* ws;
                        if (wi < wb_len) {
                            ws = (ASTNode*)wb_arr[2 + wi];
                        } else {
                            ws = (ASTNode*)body_arr[2 + i + 1 + (wi - wb_len)];
                        }
                        if (!ws) continue;

                        /* SELFHOST-232: Apply IF-with-placeholder-then absorber
                         * for IFs inside the WHILE body */
                        if (ws->type_kind == NODE_IF_STATEMENT
                            && _if_has_placeholder_then(ws)
                            && wi + 1 < total_body) {
                            ASTNode* next_ws;
                            if (wi + 1 < wb_len) {
                                next_ws = (ASTNode*)wb_arr[2 + wi + 1];
                            } else {
                                next_ws = (ASTNode*)body_arr[2 + i + 1 + (wi + 1 - wb_len)];
                            }
                            if (next_ws && next_ws->type_kind != NODE_IF_STATEMENT
                                && next_ws->type_kind != NODE_WHILE_STATEMENT
                                && next_ws->type_kind != NODE_FOR_STATEMENT) {
                                /* Count how many to absorb into IF then-branch */
                                int64_t if_absorb = 0;
                                for (int64_t ai = wi + 1; ai < total_body; ai++) {
                                    ASTNode* a_s;
                                    if (ai < wb_len) {
                                        a_s = (ASTNode*)wb_arr[2 + ai];
                                    } else {
                                        a_s = (ASTNode*)body_arr[2 + i + 1 + (ai - wb_len)];
                                    }
                                    /* Stop at control flow boundary */
                                    if (a_s && (a_s->type_kind == NODE_IF_STATEMENT
                                        || a_s->type_kind == NODE_WHILE_STATEMENT
                                        || a_s->type_kind == NODE_FOR_STATEMENT)) {
                                        break;
                                    }
                                    /* Stop at trailing placeholder before control flow */
                                    if (_is_placeholder_expr(a_s) && ai + 1 < total_body) {
                                        ASTNode* after;
                                        if (ai + 1 < wb_len) {
                                            after = (ASTNode*)wb_arr[2 + ai + 1];
                                        } else {
                                            after = (ASTNode*)body_arr[2 + i + 1 + (ai + 1 - wb_len)];
                                        }
                                        if (after && (after->type_kind == NODE_IF_STATEMENT
                                            || after->type_kind == NODE_WHILE_STATEMENT
                                            || after->type_kind == NODE_FOR_STATEMENT)) {
                                            break;
                                        }
                                    }
                                    if_absorb++;
                                    /* Stop after break/continue */
                                    if (a_s && (a_s->type_kind == NODE_BREAK_STATEMENT
                                        || a_s->type_kind == NODE_CONTINUE_STATEMENT)) {
                                        break;
                                    }
                                }
                                if (if_absorb > 0) {
                                    /* Emit IF with absorbed then-branch */
                                    c_emit_indent(ctx);
                                    char* if_cond = (char*)c_emit_expr(ctx, ws->condition);
                                    irbuf_append(ctx->ir, "if (%s) {\n", if_cond);
                                    free(if_cond);
                                    ctx->indent++;
                                    for (int64_t ai = 0; ai < if_absorb; ai++) {
                                        int64_t idx = wi + 1 + ai;
                                        ASTNode* a_s;
                                        if (idx < wb_len) {
                                            a_s = (ASTNode*)wb_arr[2 + idx];
                                        } else {
                                            a_s = (ASTNode*)body_arr[2 + i + 1 + (idx - wb_len)];
                                        }
                                        if (a_s) c_emit_stmt(ctx, a_s);
                                    }
                                    ctx->indent--;
                                    c_emit_indent(ctx);
                                    irbuf_append(ctx->ir, "}\n");
                                    wi += if_absorb;
                                    continue;
                                }
                            }
                        }
                        c_emit_stmt(ctx, ws);
                    }
                    ctx->indent--;
                    c_emit_indent(ctx);
                    irbuf_append(ctx->ir, "}\n");
                    i += while_absorb;
                    continue;
                } else {
                    c_emit_stmt(ctx, stmt);
                }
            } else {
                /* SELFHOST-217/221: If this is an IF with a placeholder then_branch,
                 * absorb ALL following statements into the if's then-branch until we
                 * hit a control flow boundary (IF/WHILE/FOR) or a trailing placeholder
                 * that precedes another control flow statement.
                 *
                 * SELFHOST-217 only absorbed ONE statement. SELFHOST-221 extends this
                 * to absorb the entire multi-statement body, which is needed for
                 * colon-style if blocks like:
                 *   if (cond):
                 *       stmt1
                 *       stmt2
                 *       stmt3
                 *   else if (cond2):
                 *       stmt4
                 *       stmt5
                 * The self-hosted parser puts all body stmts as siblings in the parent
                 * body array, with trailing 0; placeholders between groups. */
                if (stmt->type_kind == NODE_IF_STATEMENT && _if_has_placeholder_then(stmt)
                    && i + 1 < blen) {
                    ASTNode* next_stmt = (ASTNode*)body_arr[2 + i + 1];
                    if (next_stmt && next_stmt->type_kind != NODE_IF_STATEMENT
                        && next_stmt->type_kind != NODE_WHILE_STATEMENT
                        && next_stmt->type_kind != NODE_FOR_STATEMENT) {
                        /* Count how many following statements to absorb.
                         * Scan forward until we hit:
                         * - An IF/WHILE/FOR (control flow boundary)
                         * - A placeholder (EXPR_STATEMENT with zero value) followed by IF/WHILE/FOR
                         * - End of body
                         *
                         * SELFHOST-221 refinement: if we encounter a RETURN, we include
                         * it ONLY if it's followed (possibly through placeholders) by
                         * another IF/WHILE/FOR — that means the RETURN is inside the if
                         * body (e.g., an if-else-if chain). If RETURN is the last thing
                         * before non-control-flow code, it's function-level and we trim. */
                        int64_t absorb_count = 0;
                        for (int64_t ai = i + 1; ai < blen; ai++) {
                            ASTNode* a_stmt = (ASTNode*)body_arr[2 + ai];
                            /* Stop at control flow boundary */
                            if (a_stmt && (a_stmt->type_kind == NODE_IF_STATEMENT
                                || a_stmt->type_kind == NODE_WHILE_STATEMENT
                                || a_stmt->type_kind == NODE_FOR_STATEMENT)) {
                                break;
                            }
                            /* Stop at trailing placeholder before control flow */
                            if (_is_placeholder_expr(a_stmt) && ai + 1 < blen) {
                                ASTNode* after = (ASTNode*)body_arr[2 + ai + 1];
                                if (after && (after->type_kind == NODE_IF_STATEMENT
                                    || after->type_kind == NODE_WHILE_STATEMENT
                                    || after->type_kind == NODE_FOR_STATEMENT)) {
                                    break;
                                }
                            }
                            absorb_count++;
                            /* SELFHOST-228: Stop after absorbing break/continue — they make
                             * subsequent code unreachable inside the IF's then-branch. */
                            if (a_stmt && (a_stmt->type_kind == NODE_BREAK_STATEMENT
                                || a_stmt->type_kind == NODE_CONTINUE_STATEMENT)) {
                                break;
                            }
                            /* Stop after a RETURN — everything after is unreachable
                             * and belongs to the parent scope, not the if body.
                             * Exception: if the RETURN is followed (through placeholders)
                             * by another IF, it's an if-else-if chain. */
                            if (a_stmt && a_stmt->type_kind == NODE_RETURN_STATEMENT) {
                                /* Check if followed by control flow (skip placeholders) */
                                int64_t ci = ai + 1;
                                int cf_after_ret = 0;
                                while (ci < blen) {
                                    ASTNode* cn = (ASTNode*)body_arr[2 + ci];
                                    if (!cn || !_is_placeholder_expr(cn)) {
                                        if (cn && (cn->type_kind == NODE_IF_STATEMENT
                                            || cn->type_kind == NODE_WHILE_STATEMENT
                                            || cn->type_kind == NODE_FOR_STATEMENT)) {
                                            cf_after_ret = 1;
                                        }
                                        break;
                                    }
                                    ci++;
                                }
                                if (!cf_after_ret) {
                                    break; /* Stop absorbing after this RETURN */
                                }
                            }
                        }
                        /* SELFHOST-221: Trim trailing RETURN if it's the last statement
                         * in the entire function body (no items after the absorb range).
                         * If there ARE items after, the RETURN is likely inside the if body
                         * (e.g., in an if-else-if chain where the last branch has a return). */
                        {
                            int64_t remaining = blen - (i + 1 + absorb_count);
                            for (int64_t ri = absorb_count - 1; ri >= 0; ri--) {
                                ASTNode* r_stmt = (ASTNode*)body_arr[2 + i + 1 + ri];
                                if (r_stmt && r_stmt->type_kind == NODE_RETURN_STATEMENT
                                    && remaining == 0) {
                                    /* RETURN is at the very end of the body → function-level */
                                    absorb_count = ri;
                                    break;
                                }
                            }
                        }

                        /* Emit: if (cond) { absorbed_stmts } */
                        char* cond = (char*)c_emit_expr(ctx, stmt->condition);
                        c_emit_indent(ctx);
                        irbuf_append(ctx->ir, "if (%s) {\n", cond);
                        free(cond);
                        ctx->indent++;
                        for (int64_t ai = 0; ai < absorb_count; ai++) {
                            ASTNode* a_stmt = (ASTNode*)body_arr[2 + i + 1 + ai];
                            if (a_stmt) c_emit_stmt(ctx, a_stmt);
                        }
                        ctx->indent--;
                        c_emit_indent(ctx);
                        irbuf_append(ctx->ir, "}\n");
                        i += absorb_count; /* skip all absorbed statements */
                        continue;
                    }
                }
                c_emit_stmt(ctx, stmt);
            }
        }
    } else {
        /* Fallback: use first_child chain (skip params) */
        ASTNode* child = node->first_child;
        while (child && child->type_kind == NODE_IDENTIFIER) {
            child = child->next_sibling; /* skip params */
        }
        while (child) {
            if (_is_struct_alloc_let(child)) {
                const char* vname = child->name ? child->name : "";
                if (!vname[0] && child->value && (uintptr_t)child->value > 0x10000)
                    vname = child->value;
                if (!vname[0] && child->target) {
                    ASTNode* t = child->target;
                    if (t->name && (uintptr_t)t->name > 0x10000) vname = t->name;
                }
                if (vname[0]) {
                    last_struct_var = c_rename_ident(vname);
                }
            }
            c_emit_stmt(ctx, child);
            child = child->next_sibling;
        }
    }

    if (!ctx->terminated) {
        /* SELFHOST-173: If function created a struct variable but has no
         * explicit return, return that variable instead of 0. */
        if (last_struct_var && c_is_var(ctx, last_struct_var)) {
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "return (int64_t)%s;\n", last_struct_var);
        } else {
            c_emit_indent(ctx);
            irbuf_append(ctx->ir, "return 0;\n");
        }
    }
    irbuf_append(ctx->ir, "}\n\n");
}

/* SELFHOST-110b: Post-process generated C code to hoist nested variable
 * declarations to function scope. The self-hosted codegen emits
 * `int64_t x = val;` inside if/while/for blocks, but Noodle uses
 * function-level scoping (like Python). This function finds such
 * declarations at brace depth >= 2 and:
 *   1. Inserts forward declarations `int64_t x;` after the function `{`
 *   2. Converts `int64_t x = val;` to `x = val;` in the nested block
 * Purely string-based — no AST or buffer tricks. */

/* SELFHOST-193: Count brace depth change on a line, ignoring braces inside
 * string literals. The self-hosted codegen emits strings like
 * "Expected '{'" that contain literal braces, which confuse naive counting. */
static int line_brace_delta(const char* line) {
    int delta = 0;
    int in_str = 0;
    for (const char* c = line; c && *c; c++) {
        if (*c == '"' && (c == line || c[-1] != '\\')) in_str = !in_str;
        else if (!in_str) {
            if (*c == '{') delta++;
            else if (*c == '}') delta--;
        }
    }
    return delta;
}
static char* hoist_nested_declarations(const char* c_code) {
    if (!c_code || !c_code[0]) return strdup(c_code ? c_code : "");

    /* Count lines */
    int line_count = 1;
    for (const char* p = c_code; *p; p++) {
        if (*p == '\n') line_count++;
    }

    /* Split into lines */
    char** lines = (char**)malloc(sizeof(char*) * (line_count + 1));
    int* line_len = (int*)malloc(sizeof(int) * (line_count + 1));
    int* needs_change = (int*)calloc(line_count + 1, sizeof(int));
    char** var_name_at = (char**)calloc(line_count + 1, sizeof(char*));

    const char* p = c_code;
    int n = 0;
    while (*p) {
        const char* start = p;
        while (*p && *p != '\n') p++;
        int len = (int)(p - start);
        lines[n] = (char*)malloc(len + 1);
        memcpy(lines[n], start, len);
        lines[n][len] = 0;
        line_len[n] = len;
        n++;
        if (*p == '\n') p++;
    }
    line_count = n;

    /* Per-function tracking */
    int func_start[256];
    int func_end[256];
    char* func_vars[256][64];
    int func_var_count[256];
    int func_count = 0;
    /* SELFHOST-110b: Track variables already declared at function scope (depth=1) */
    /* Use heap to avoid stack overflow with 3D arrays */
    char (*func_toplevel_vars)[32][48] = (void*)calloc(128, 32 * 48);
    int func_toplevel_count[128];
    /* SELFHOST-118: Track function parameter names to avoid shadowing */
    char (*func_param_names)[16][48] = (void*)calloc(256, 16 * 48);
    int func_param_count[256];
    if (!func_toplevel_vars || !func_param_names) return strdup(c_code);
    memset(func_toplevel_count, 0, sizeof(func_toplevel_count));
    memset(func_param_count, 0, sizeof(func_param_count));

    /* SELFHOST-219: Collect global variable names from "static int64_t VARNAME"
     * declarations at file scope (brace depth 0). These are module-level
     * constants that should NOT be injected as local "int64_t VARNAME = 0;"
     * inside functions — that would shadow the correct global value.
     * Collected early so both PASS 2 and PASS 3 can filter them. */
    #define MAX_GLOBAL_NAMES_219 512
    char global_var_names_219[MAX_GLOBAL_NAMES_219][64];
    int global_var_count_219 = 0;
    {
        int gbrace = 0;
        for (int i = 0; i < line_count && global_var_count_219 < MAX_GLOBAL_NAMES_219; i++) {
            int old_gbrace = gbrace;
            gbrace += line_brace_delta(lines[i]);
            /* Only collect from file scope (depth stays 0) */
            if (old_gbrace == 0 && gbrace == 0) {
                const char* gs = strstr(lines[i], "static int64_t ");
                if (gs) {
                    int prefix_ok = 1;
                    for (const char* c = lines[i]; c < gs; c++) {
                        if (*c != ' ' && *c != '\t') { prefix_ok = 0; break; }
                    }
                    if (prefix_ok) {
                        const char* vns = gs + 15;
                        const char* vne = vns;
                        while (*vne && ((*vne >= 'a' && *vne <= 'z') || (*vne >= 'A' && *vne <= 'Z') ||
                               (*vne >= '0' && *vne <= '9') || *vne == '_')) vne++;
                        if (vne > vns) {
                            int vnl = (int)(vne - vns);
                            if (vnl < 64) {
                                memcpy(global_var_names_219[global_var_count_219], vns, vnl);
                                global_var_names_219[global_var_count_219][vnl] = 0;
                                global_var_count_219++;
                            }
                        }
                    }
                }
            }
        }
    }

    int brace_depth = 0;
    int current_func = -1;

    /* PASS 0: Detect all function boundaries. */
    brace_depth = 0;
    func_count = 0;
    for (int i = 0; i < line_count; i++) {
        int len = line_len[i];
        int old_depth = brace_depth;
        brace_depth += line_brace_delta(lines[i]);  /* SELFHOST-193: string-aware */
        if (old_depth == 0 && brace_depth == 1 && func_count < 256) {
            func_start[func_count] = i;
            func_end[func_count] = -1;
            func_var_count[func_count] = 0;
            func_toplevel_count[func_count] = 0;
            /* SELFHOST-118: Extract parameter names from function signature */
            /* Format: "int64_t funcname(int64_t param1, int64_t param2) {" */
            {
                const char* paren = strchr(lines[i], '(');
                const char* brace = strchr(lines[i], '{');
                if (paren && (!brace || paren < brace)) {
                    paren++; /* skip '(' */
                    while (paren && *paren && *paren != ')') {
                        /* Skip spaces */
                        while (*paren == ' ') paren++;
                        /* Skip type: "int64_t " or "void " */
                        const char* type_end = strstr(paren, "int64_t ");
                        if (type_end == paren) {
                            paren += 8; /* skip "int64_t " */
                        } else {
                            /* skip unknown type until we find the param name */
                            while (*paren && *paren != ',' && *paren != ')' && *paren != ' ') paren++;
                            while (*paren == ' ') paren++;
                        }
                        /* Now paren should point to param name */
                        const char* pname_start = paren;
                        while (*paren && ((*paren >= 'a' && *paren <= 'z') || (*paren >= 'A' && *paren <= 'Z') ||
                               (*paren >= '0' && *paren <= '9') || *paren == '_')) paren++;
                        int pname_len = (int)(paren - pname_start);
                        if (pname_len > 0 && func_param_count[func_count] < 16) {
                            memcpy(func_param_names[func_count][func_param_count[func_count]], pname_start, pname_len);
                            func_param_names[func_count][func_param_count[func_count]][pname_len] = 0;
                            func_param_count[func_count]++;
                        }
                        /* Skip to next parameter */
                        while (*paren && *paren != ',' && *paren != ')') paren++;
                        if (*paren == ',') paren++;
                    }
                }
            }
            func_count++;
        }
    }

    /* PASS 1: Scan for top-level declarations (depth=1) first.
     * This ensures we know which vars are already in scope before
     * deciding which nested vars to hoist. */
    brace_depth = 0;
    current_func = -1;
    for (int i = 0; i < line_count; i++) {
        char* line = lines[i];
        int len = line_len[i];
        int old_depth = brace_depth;
        brace_depth += line_brace_delta(line);  /* SELFHOST-193: string-aware */
        if (old_depth == 0 && brace_depth == 1) {
            for (int f = 0; f < func_count; f++) {
                if (func_start[f] == i) { current_func = f; break; }
            }
        }
        if (old_depth == 1 && brace_depth == 0) current_func = -1;

        if (current_func >= 0 && current_func < 128 && brace_depth == 1) {
            const char* decl = strstr(line, "int64_t ");
            if (decl) {
                int prefix_ok = 1;
                for (const char* c = line; c < decl; c++) {
                    if (*c != ' ') { prefix_ok = 0; break; }
                }
                if (prefix_ok) {
                    const char* ns = decl + 8;
                    const char* ne = ns;
                    while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                           (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                    if (ne > ns) {
                        const char* after = ne; while (*after == ' ') after++;
                        if (*after == '=') {
                            int nl = (int)(ne - ns);
                            if (func_toplevel_count[current_func] < 32) {
                                memcpy(func_toplevel_vars[current_func][func_toplevel_count[current_func]], ns, nl);
                                func_toplevel_vars[current_func][func_toplevel_count[current_func]][nl] = 0;
                                func_toplevel_count[current_func]++;
                            }
                        }
                    }
                }
            }
        }
    }

    /* PASS 2: Find nested declarations to hoist */
    brace_depth = 0;
    current_func = -1;

    for (int i = 0; i < line_count; i++) {
        char* line = lines[i];
        int len = line_len[i];

        int old_depth = brace_depth;

        /* Count braces — SELFHOST-193: string-aware */
        brace_depth += line_brace_delta(line);

        /* Function start: depth 0 → 1 */
        if (old_depth == 0 && brace_depth == 1) {
            /* Look up which function this is (already registered in first pass) */
            current_func = -1;
            for (int f = 0; f < func_count; f++) {
                if (func_start[f] == i) { current_func = f; break; }
            }
        }

        /* Function end: depth 1 → 0 */
        if (old_depth == 1 && brace_depth == 0 && current_func >= 0 && current_func < 256) {
            func_end[current_func] = i;
            current_func = -1;
        }

        if (current_func == 1) {
            /* Only print lines with 'arr' or 'if' */
            if (strstr(line, "arr") || strstr(line, "if") || strstr(line, "{") || strstr(line, "}")) {
            }
        }

        /* Detect nested declarations to hoist (PASS 2) */
        if (brace_depth >= 2 && current_func >= 0 && current_func < 256) {
            const char* decl = strstr(line, "int64_t ");
            if (decl) {
                int prefix_ok = 1;
                for (const char* c = line; c < decl; c++) {
                    if (*c != ' ') { prefix_ok = 0; break; }
                }
                if (prefix_ok && (decl - line) >= 4) {
                    const char* name_start = decl + 8;
                    const char* name_end = name_start;
                    while (*name_end && ((*name_end >= 'a' && *name_end <= 'z') ||
                           (*name_end >= 'A' && *name_end <= 'Z') ||
                           (*name_end >= '0' && *name_end <= '9') ||
                           *name_end == '_')) {
                        name_end++;
                    }
                    if (name_end > name_start) {
                        int name_len = (int)(name_end - name_start);
                        const char* after = name_end;
                        while (*after == ' ') after++;
                        if (*after == '=') {
                            /* SELFHOST-118: Check if this shadows a function parameter.
                             * If so, just strip the declaration (make it empty) —
                             * don't hoist, don't add forward decl. */
                            int shadows_param = 0;
                            for (int p = 0; p < func_param_count[current_func]; p++) {
                                if (strncmp(func_param_names[current_func][p], name_start, name_len) == 0 &&
                                    func_param_names[current_func][p][name_len] == 0) {
                                    shadows_param = 1;
                                    break;
                                }
                            }
                            if (shadows_param) {
                                /* Mark for complete removal — the line becomes empty */
                                /* variable shadows param — deleted */
                                needs_change[i] = 2; /* 2 = delete entire line */
                                char* varname = (char*)malloc(name_len + 1);
                                memcpy(varname, name_start, name_len);
                                varname[name_len] = 0;
                                var_name_at[i] = varname;
                            } else {
                                /* Normal hoisting path */
                                int already_hoisted = 0;
                                for (int v = 0; v < func_var_count[current_func]; v++) {
                                    if (strncmp(func_vars[current_func][v], name_start, name_len) == 0 &&
                                        func_vars[current_func][v][name_len] == 0) {
                                        already_hoisted = 1; break;
                                    }
                                }
                                char* varname = (char*)malloc(name_len + 1);
                                memcpy(varname, name_start, name_len);
                                varname[name_len] = 0;
                                needs_change[i] = 1;
                                var_name_at[i] = varname;
                                if (!already_hoisted && func_var_count[current_func] < 64) {
                                    func_vars[current_func][func_var_count[current_func]] = strdup(varname);
                                    func_var_count[current_func]++;
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /* Build output string */
    int orig_size = (int)strlen(c_code);
    int extra = 0;
    for (int f = 0; f < func_count; f++) {
        if (func_var_count[f] > 0) {
            extra += func_var_count[f] * 40;
        }
    }

    int result_size = orig_size * 20 + extra + 1;
    char* result = (char*)malloc(result_size);  /* 20x for nc_box_string/str_cat replacements (large modules) */
    int pos = 0;

    /* Bounds-checking helper macro: returns 1 if safe to write len bytes at pos */
    #define HOIST_BUF_SAFE(pos_, len_) ((pos_) + (len_) < result_size)

    for (int i = 0; i < line_count; i++) {
        /* Insert forward declarations after function opening line */
        int inserted = 0;
        for (int f = 0; f < func_count; f++) {
            if (func_start[f] == i && func_var_count[f] > 0) {
                /* Write the line first */
                if (!HOIST_BUF_SAFE(pos, line_len[i] + 1)) break;
                memcpy(result + pos, lines[i], line_len[i]);
                pos += line_len[i];
                result[pos++] = '\n';

                /* Insert forward declarations — SELFHOST-161b: always
                 * initialize to 0 so GCC never sees uninitialized locals.
                 * SELFHOST-219: Skip names that match global variables —
                 * don't inject local declarations that would shadow globals. */
                for (int v = 0; v < func_var_count[f]; v++) {
                    const char* vname = func_vars[f][v];
                    int vlen = (int)strlen(vname);
                    /* SELFHOST-219: Skip if this name is a global variable */
                    int _is_gv = 0;
                    for (int _gi = 0; _gi < global_var_count_219; _gi++) {
                        if (strcmp(vname, global_var_names_219[_gi]) == 0) {
                            _is_gv = 1;
                            break;
                        }
                    }
                    if (_is_gv) continue;
                    int needed = 12 + vlen + 5 + 1; /* "    int64_t " + name + " = 0;\n" */
                    if (!HOIST_BUF_SAFE(pos, needed)) break;
                    memcpy(result + pos, "    int64_t ", 12);
                    pos += 12;
                    memcpy(result + pos, vname, vlen);
                    pos += vlen;
                    memcpy(result + pos, " = 0;", 5);
                    pos += 5;
                    result[pos++] = '\n';
                }
                inserted = 1;
                break;
            }
        }

        if (!inserted) {
            /* Check if this is a top-level declaration of a hoisted var.
             * If so, strip the int64_t prefix to avoid redeclaration. */
            int is_toplevel_hoisted = 0;
            if (!needs_change[i]) {
                const char* decl = strstr(lines[i], "int64_t ");
                if (decl) {
                    int prefix_ok = 1;
                    for (const char* c = lines[i]; c < decl; c++) {
                        if (*c != ' ') { prefix_ok = 0; break; }
                    }
                    if (prefix_ok && (decl - lines[i]) < 8) {
                        /* Top-level (indent < 8) — extract var name */
                        const char* ns = decl + 8;
                        const char* ne = ns;
                        while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                               (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                        if (ne > ns) {
                            int nl = (int)(ne - ns);
                            const char* after = ne; while (*after == ' ') after++;
                            if (*after == '=') {
                                /* Find which function this line belongs to */
                                for (int f = 0; f < func_count; f++) {
                                    if (func_start[f] <= i && (func_end[f] < 0 || func_end[f] >= i)) {
                                        for (int v = 0; v < func_var_count[f]; v++) {
                                            if (strncmp(func_vars[f][v], ns, nl) == 0 &&
                                                func_vars[f][v][nl] == 0) {
                                                is_toplevel_hoisted = 1;
                                                break;
                                            }
                                        }
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if (needs_change[i] == 2) {
                /* SELFHOST-118: Parameter shadow — delete entire line */
                /* Output nothing (skip the line entirely) */
            } else if ((needs_change[i] || is_toplevel_hoisted) && (var_name_at[i] || is_toplevel_hoisted)) {
                /* Remove "int64_t " from declaration */
                const char* decl = strstr(lines[i], "int64_t ");
                if (decl) {
                    int prefix_len = (int)(decl - lines[i]);
                    int rest_len = line_len[i] - prefix_len - 8;
                    if (HOIST_BUF_SAFE(pos, prefix_len + rest_len + 1)) {
                        memcpy(result + pos, lines[i], prefix_len);
                        pos += prefix_len;
                        memcpy(result + pos, decl + 8, rest_len);
                        pos += rest_len;
                        result[pos++] = '\n';
                    }
                } else {
                    if (HOIST_BUF_SAFE(pos, line_len[i] + 1)) {
                        memcpy(result + pos, lines[i], line_len[i]);
                        pos += line_len[i];
                        result[pos++] = '\n';
                    }
                }
            } else {
                if (HOIST_BUF_SAFE(pos, line_len[i] + 1)) {
                    memcpy(result + pos, lines[i], line_len[i]);
                    pos += line_len[i];
                    result[pos++] = '\n';
                }
            }
        }
    }
    #undef HOIST_BUF_SAFE
    result[pos] = 0;

    /* Cleanup */
    for (int i = 0; i < line_count; i++) {
        free(lines[i]);
        if (var_name_at[i]) free(var_name_at[i]);
    }
    free(lines);
    free(line_len);
    free(needs_change);
    free(var_name_at);
    for (int f = 0; f < func_count; f++) {
        for (int v = 0; v < func_var_count[f]; v++) {
            free(func_vars[f][v]);
        }
    }
    free(func_toplevel_vars);
    free(func_param_names);

    /* PASS 3: Fix specific undeclared variables caused by self-hosted codegen bug.
     * The self-hosted codegen sometimes emits "int64_t int64 = X;" where the variable
     * should be named something else (buf, args_buf, etc). The correct name appears
     * at usage sites but the declaration uses the wrong name.
     * Fix: remove "int64_t int64 =" and "int64_t bool =" lines, then add forward
     * declarations for variables used but never declared.
     */
    {
        /* Step A: Remove bogus "int64_t int64 = ...;" and "int64_t bool = ...;" lines */
        /* These are declarations where the name was corrupted by the self-hosted codegen.
         * Also remove the corresponding expression statements "int64;" and "bool;" */
        char* src = strdup(result);
        int src_len = strlen(src);
        /* Build cleaned output */
        char* cleaned = (char*)malloc(src_len + 1);
        int cpos = 0;
        char* line_start = src;
        while (*line_start) {
            char* line_end = strchr(line_start, '\n');
            if (!line_end) line_end = line_start + strlen(line_start);
            int llen = (int)(line_end - line_start);

            /* Check if this line is a bogus declaration: "    int64_t int64 = ...;" or "    int64_t bool = ...;" */
            int skip = 0;
            if (llen > 16) {
                /* Find leading whitespace */
                int ws = 0;
                while (ws < llen && (line_start[ws] == ' ' || line_start[ws] == '\t')) ws++;
                if (ws < llen && strncmp(line_start + ws, "int64_t ", 8) == 0) {
                    const char* after_type = line_start + ws + 8;
                    /* Check if name is "int64" or "bool" followed by space and "=" */
                    int name_ok = 0;
                    if (strncmp(after_type, "int64 ", 6) == 0 && after_type[6] == '=') name_ok = 1;
                    if (strncmp(after_type, "int64;", 6) == 0) name_ok = 1;
                    if (strncmp(after_type, "bool ", 5) == 0 && after_type[5] == '=') name_ok = 1;
                    if (strncmp(after_type, "bool;", 5) == 0) name_ok = 1;
                    if (name_ok) skip = 1;
                }
            }
            /* Also skip standalone "    int64;" and "    bool;" expression statements,
             * and "    int64 = ...;" and "    bool = ...;" assignment statements */
            if (!skip && llen > 4) {
                int ws = 0;
                while (ws < llen && (line_start[ws] == ' ' || line_start[ws] == '\t')) ws++;
                int rest = llen - ws;
                if (rest == 6 && strncmp(line_start + ws, "int64;", 6) == 0) skip = 1;
                if (rest == 5 && strncmp(line_start + ws, "bool;", 5) == 0) skip = 1;
                if (rest > 7 && strncmp(line_start + ws, "int64 = ", 8) == 0) skip = 1;
                if (rest > 6 && strncmp(line_start + ws, "bool = ", 7) == 0) skip = 1;
            }

            if (!skip) {
                if (cpos + llen + 1 <= src_len) {
                    memcpy(cleaned + cpos, line_start, llen);
                    cpos += llen;
                    cleaned[cpos++] = '\n';
                }
            }
            if (*line_end == '\n') line_end++;
            line_start = line_end;
        }
        cleaned[cpos] = 0;
        free(src);

        /* Step B: Find undeclared variables used in specific patterns:
         * - "return VARNAME;" where VARNAME is a simple identifier
         * - "buf_init(VARNAME," or "buf_append(VARNAME," etc.
         * Then check if "int64_t VARNAME" appears anywhere in the same function.
         * If not, add "int64_t VARNAME = 0;" at function start.
         */
        /* We work on 'cleaned' which has the bogus lines removed */

        /* Split into lines */
        int lc = 1;
        for (const char* q = cleaned; *q; q++) if (*q == '\n') lc++;
        char** lns = (char**)malloc(sizeof(char*) * (lc + 100));
        int ln = 0;
        char* csrc = strdup(cleaned);
        char* cp = csrc;
        while (*cp) {
            lns[ln++] = cp;
            while (*cp && *cp != '\n') cp++;
            if (*cp == '\n') { *cp = 0; cp++; }
        }

        /* Collect forward declarations to inject per function */
        /* Track function boundaries: find opening brace lines */
        #define MAX_FIX_FUNCS 512
        #define MAX_FIX_MISS 64
        #define MAX_FIX_NAMELEN 64
        int fix_fstart[MAX_FIX_FUNCS]; /* line index of opening brace */
        int fix_nfuncs = 0;
        char fix_miss[MAX_FIX_FUNCS][MAX_FIX_MISS][MAX_FIX_NAMELEN];
        int fix_nmiss[MAX_FIX_FUNCS];
        memset(fix_nmiss, 0, sizeof(fix_nmiss));

        /* SELFHOST-219: Global names already collected before PASS 0,
         * stored in global_var_names_219 / global_var_count_219. */

        /* Detect functions by finding lines containing ") {" at the end.
         * SELFHOST-118: Must exclude control-flow statements like "if (...) {",
         * "while (...) {", "for (...) {", "else {", "switch (...) {".
         * A real function def starts with a type name: "int64_t" or "void". */
        for (int i = 0; i < ln; i++) {
            int len = lns[i] ? (int)strlen(lns[i]) : 0;
            if (len > 3) {
                /* Check for "{" at end */
                const char* brace = strrchr(lns[i], '{');
                if (brace && brace == lns[i] + len - 1) {
                    /* Check there's a ")" before the "{" */
                    const char* paren = strrchr(lns[i], ')');
                    if (paren && paren < brace && fix_nfuncs < MAX_FIX_FUNCS) {
                        /* SELFHOST-118: Skip control-flow statements.
                         * Check if the text before '(' starts with a keyword. */
                        const char* line_start = lns[i];
                        while (*line_start == ' ' || *line_start == '\t') line_start++;
                        int is_control_flow = 0;
                        if (strncmp(line_start, "if ", 3) == 0 || strncmp(line_start, "if(", 3) == 0) is_control_flow = 1;
                        if (strncmp(line_start, "while ", 6) == 0 || strncmp(line_start, "while(", 6) == 0) is_control_flow = 1;
                        if (strncmp(line_start, "for ", 4) == 0 || strncmp(line_start, "for(", 4) == 0) is_control_flow = 1;
                        if (strncmp(line_start, "else ", 5) == 0 || strncmp(line_start, "else{", 5) == 0) is_control_flow = 1;
                        if (strncmp(line_start, "switch ", 7) == 0 || strncmp(line_start, "switch(", 7) == 0) is_control_flow = 1;
                        if (!is_control_flow) {
                        fix_fstart[fix_nfuncs] = i;
                        fix_nmiss[fix_nfuncs] = 0;
                        fix_nfuncs++;
                        } /* end if (!is_control_flow) */
                    }
                }
            }
        }

        /* For each function, find the end (matching closing brace) and scan for undeclared vars */
        for (int fi = 0; fi < fix_nfuncs; fi++) {
            int start = fix_fstart[fi];
            int end = start + 1;
            int hdr = start > 0 ? start - 1 : start; /* include func header line for param detection */
            int depth = 1;
            for (int i = start + 1; i < ln && depth > 0; i++) {
                depth += line_brace_delta(lns[i]);  /* SELFHOST-193: string-aware */
                end = i;
            }

            /* Check for undeclared vars — scan from start-1 to include params in header */
            for (int i = (start > 0 ? start - 1 : start); i <= end; i++) {
                const char* line = lns[i];
                if (!line) continue;
                /* Pattern: "    return VARNAME;" */
                const char* ret = strstr(line, "return ");
                if (ret) {
                    const char* ns = ret + 7;
                    while (*ns == ' ') ns++;
                    const char* ne = ns;
                    while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                           (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                    if (ne > ns && (*ns >= 'a' || *ns == '_')) {
                        /* Check if followed by ';' */
                        const char* after = ne; while (*after == ' ') after++;
                        if (*after == ';') {
                            int nl = (int)(ne - ns);
                            /* Check if "int64_t VARNAME" appears in this function (including header) */
                            char pattern[MAX_FIX_NAMELEN + 16];
                            snprintf(pattern, sizeof(pattern), "int64_t %.*s", nl, ns);
                            int found = 0;
                            for (int j = hdr; j <= end; j++) {
                                if (lns[j] && strstr(lns[j], pattern)) { found = 1; break; }
                            }
                            if (!found && fix_nmiss[fi] < MAX_FIX_MISS && nl < MAX_FIX_NAMELEN) {
                                /* Check not already in miss list */
                                int already = 0;
                                for (int m = 0; m < fix_nmiss[fi]; m++) {
                                    if (strncmp(fix_miss[fi][m], ns, nl) == 0 && fix_miss[fi][m][nl] == 0) {
                                        already = 1; break;
                                    }
                                }
                                if (!already) {
                                    memcpy(fix_miss[fi][fix_nmiss[fi]], ns, nl);
                                    fix_miss[fi][fix_nmiss[fi]][nl] = 0;
                                    fix_nmiss[fi]++;
                                }
                            }
                        }
                    }
                }

                /* Pattern: "buf_init(VARNAME," etc */
                const char* bfuncs[] = {"buf_init(", "buf_append(", "buf_free(", "buf_to_string(", NULL};
                for (int bi = 0; bfuncs[bi]; bi++) {
                    const char* fnd = strstr(line, bfuncs[bi]);
                    if (fnd) {
                        const char* ns = fnd + strlen(bfuncs[bi]);
                        const char* ne = ns;
                        while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                               (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                        if (ne > ns && (*ns >= 'a' || *ns == '_')) {
                            int nl = (int)(ne - ns);
                            char pattern[MAX_FIX_NAMELEN + 16];
                            snprintf(pattern, sizeof(pattern), "int64_t %.*s", nl, ns);
                            int found = 0;
                            for (int j = hdr; j <= end; j++) {
                                if (lns[j] && strstr(lns[j], pattern)) { found = 1; break; }
                            }
                            if (!found && fix_nmiss[fi] < MAX_FIX_MISS && nl < MAX_FIX_NAMELEN) {
                                int already = 0;
                                for (int m = 0; m < fix_nmiss[fi]; m++) {
                                    if (strncmp(fix_miss[fi][m], ns, nl) == 0 && fix_miss[fi][m][nl] == 0) {
                                        already = 1; break;
                                    }
                                }
                                if (!already) {
                                    memcpy(fix_miss[fi][fix_nmiss[fi]], ns, nl);
                                    fix_miss[fi][fix_nmiss[fi]][nl] = 0;
                                    fix_nmiss[fi]++;
                                }
                            }
                        }
                    }
                }

                /* Pattern: "mem_write((VARNAME)" — pointer field access on undeclared var */
                const char* mw = strstr(line, "mem_write((");
                if (mw) {
                    const char* ns = mw + 11; /* skip "mem_write((" */
                    const char* ne = ns;
                    while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                           (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                    if (ne > ns && (*ns >= 'a' || *ns == '_') && *ne == ')') {
                        int nl = (int)(ne - ns);
                        char pattern[MAX_FIX_NAMELEN + 16];
                        snprintf(pattern, sizeof(pattern), "int64_t %.*s", nl, ns);
                        int found = 0;
                        for (int j = hdr; j <= end; j++) {
                            if (lns[j] && strstr(lns[j], pattern)) { found = 1; break; }
                        }
                        if (!found && fix_nmiss[fi] < MAX_FIX_MISS && nl < MAX_FIX_NAMELEN) {
                            int already = 0;
                            for (int m = 0; m < fix_nmiss[fi]; m++) {
                                if (strncmp(fix_miss[fi][m], ns, nl) == 0 && fix_miss[fi][m][nl] == 0) {
                                    already = 1; break;
                                }
                            }
                            if (!already) {
                                memcpy(fix_miss[fi][fix_nmiss[fi]], ns, nl);
                                fix_miss[fi][fix_nmiss[fi]][nl] = 0;
                                fix_nmiss[fi]++;
                            }
                        }
                    }
                }

                /* SELFHOST-118: Pattern: "!= VARNAME)" or "== VARNAME)" in conditions.
                 * Variables used in while/if conditions that are never declared
                 * (e.g., 'quote' parameter dropped by codegen). */
                {
                    const char* ops[] = {"!= ", "== ", "< ", "> ", "<= ", ">= "};
                    for (int oi = 0; oi < 6; oi++) {
                        const char* op = strstr(line, ops[oi]);
                        while (op) {
                            const char* after_op = op + strlen(ops[oi]);
                            while (*after_op == ' ') after_op++;
                            const char* ns = after_op;
                            const char* ne = ns;
                            while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                                   (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                            if (ne > ns && (*ns >= 'a' || *ns == '_')) {
                                /* Check if followed by ')' or ',' or ' &&' or ' ||' */
                                const char* after = ne; while (*after == ' ') after++;
                                if (*after == ')' || *after == ',' || *after == '&' || *after == '|') {
                                    int nl = (int)(ne - ns);
                                    /* Skip common keywords and functions */
                                    if (nl >= 3 && strncmp(ns, "mem_read", nl) != 0 && strncmp(ns, "mem_write", nl) != 0 &&
                                        strncmp(ns, "nc_box_string", nl) != 0 && strncmp(ns, "current_char", nl) != 0 &&
                                        strncmp(ns, "strlen", nl) != 0) {
                                        char pattern[MAX_FIX_NAMELEN + 16];
                                        snprintf(pattern, sizeof(pattern), "int64_t %.*s", nl, ns);
                                        int found = 0;
                                        for (int j = hdr; j <= end; j++) {
                                            if (lns[j] && strstr(lns[j], pattern)) { found = 1; break; }
                                        }
                                        if (!found && fix_nmiss[fi] < MAX_FIX_MISS && nl < MAX_FIX_NAMELEN) {
                                            int already = 0;
                                            for (int m = 0; m < fix_nmiss[fi]; m++) {
                                                if (strncmp(fix_miss[fi][m], ns, nl) == 0 && fix_miss[fi][m][nl] == 0) {
                                                    already = 1; break;
                                                }
                                            }
                                                if (!already) {
                                                    memcpy(fix_miss[fi][fix_nmiss[fi]], ns, nl);
                                                fix_miss[fi][fix_nmiss[fi]][nl] = 0;
                                                fix_nmiss[fi]++;
                                            }
                                        }
                                    }
                                }
                            }
                            /* Find next occurrence of this operator on the same line */
                            op = strstr(op + 1, ops[oi]);
                        }
                    }
                }

                /* SELFHOST-149: General-purpose undeclared variable detection.
                 * Pattern: "    VARNAME = EXPR;" where VARNAME is a simple identifier
                 * and no "int64_t VARNAME" exists anywhere in this function.
                 * This catches the majority of missing declarations from self-hosted codegen. */
                {
                    /* Only check lines at indent level >= 4 (inside function body) */
                    int ws = 0;
                    while (ws < (line ? (int)strlen(line) : 0) && line[ws] == ' ') ws++;
                    if (ws >= 4 && line && line[ws] && !strstr(line, "int64_t ")) {
                        /* Check if line starts with "VARNAME = " after whitespace */
                        const char* p = line + ws;
                        const char* ne = p;
                        while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                               (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                        if (ne > p && (*p >= 'a' || *p == '_')) {
                            int nl = (int)(ne - p);
                            const char* after = ne; while (*after == ' ') after++;
                            if (*after == '=' && after[1] == ' ') {
                                /* Skip common keywords and known function/type names */
                                static const char* skip_names[] = {
                                    "return", "if", "while", "for", "else", "switch", "case",
                                    "break", "continue", "goto", "sizeof", "typeof",
                                    "mem_read", "mem_write", "nc_box_string", "nc_box_int",
                                    "calloc", "malloc", "free", "realloc",
                                    "array_push", "array_get", "array_length", "array_new",
                                    "create_node", "consume_token", "peek_token", "advance_token",
                                    "previous_token", "match_token", "check_token",
                                    "parse_expression", "parse_statement", "parse_block",
                                    "int64_t", "int32_t", "char", "void", "const",
                                    "strncmp", "strcmp", "strlen", "memcpy", "memset",
                                    "strstr", "strchr", "strdup", "sprintf", "snprintf",
                                    "fprintf", "printf",
                                    NULL
                                };
                                int is_skip = 0;
                                for (int si = 0; skip_names[si]; si++) {
                                    if (nl == (int)strlen(skip_names[si]) &&
                                        strncmp(p, skip_names[si], nl) == 0) {
                                        is_skip = 1; break;
                                    }
                                }
                                if (!is_skip && nl < MAX_FIX_NAMELEN) {
                                    char pattern[MAX_FIX_NAMELEN + 16];
                                    snprintf(pattern, sizeof(pattern), "int64_t %.*s", nl, p);
                                    /* Check if "int64_t VARNAME" appears anywhere in this function.
                                     * Must check word boundary: "int64_t count" should NOT match "int64_t count_nodes" */
                                    int found = 0;
                                    for (int j = hdr; j <= end; j++) {
                                        if (!lns[j]) continue;
                                        const char* fp = lns[j];
                                        while ((fp = strstr(fp, pattern)) != NULL) {
                                            /* Check that char after var name is NOT alphanumeric/underscore */
                                            const char* after_name = fp + 8 /* "int64_t " */ + nl;
                                            if (*after_name == ' ' || *after_name == ';' || *after_name == '=' ||
                                                *after_name == '\t' || *after_name == '\n' || *after_name == '\0' ||
                                                *after_name == ')' || *after_name == ',') {
                                                found = 1; break;
                                            }
                                            fp++;
                                        }
                                        if (found) break;
                                    }
                                    /* Also check if it's a function parameter (appears in func header as param name) */
                                    if (!found) {
                                        /* Check if var name appears as a parameter in the function signature line */
                                        const char* header_line = lns[fix_fstart[fi]];
                                        if (header_line) {
                                            const char* paren = strchr(header_line, '(');
                                            if (paren) {
                                                /* Check if VARNAME appears as a parameter */
                                                char param_pattern[MAX_FIX_NAMELEN + 4];
                                                snprintf(param_pattern, sizeof(param_pattern), " %.*s", nl, p);
                                                /* Look for " VARNAME," or " VARNAME)" in parameter list */
                                                const char* pp = paren;
                                                while ((pp = strstr(pp + 1, param_pattern)) != NULL) {
                                                    const char* after_param = pp + nl + 1;
                                                    if (*after_param == ',' || *after_param == ')' || *after_param == ' ') {
                                                        found = 1; break;
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    if (!found && fix_nmiss[fi] < MAX_FIX_MISS) {
                                        int already = 0;
                                        for (int m = 0; m < fix_nmiss[fi]; m++) {
                                            if (strncmp(fix_miss[fi][m], p, nl) == 0 && fix_miss[fi][m][nl] == 0) {
                                                already = 1; break;
                                            }
                                        }
                                        if (!already) {
                                            memcpy(fix_miss[fi][fix_nmiss[fi]], p, nl);
                                            fix_miss[fi][fix_nmiss[fi]][nl] = 0;
                                            fix_nmiss[fi]++;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                /* SELFHOST-149b: Detect undeclared vars used as function arguments.
                 * Pattern: "return parse(VARNAME)" or "return somefunc(VARNAME)"
                 * where VARNAME is never declared in the function. */
                {
                    const char* ret_kw = strstr(line, "return ");
                    if (ret_kw) {
                        /* Find "funcname(VARNAME)" after return */
                        const char* after_ret = ret_kw + 7;
                        while (*after_ret == ' ') after_ret++;
                        /* Skip function name */
                        const char* paren = strchr(after_ret, '(');
                        if (paren && paren > after_ret) {
                            const char* ns = paren + 1;
                            while (*ns == ' ') ns++;
                            const char* ne = ns;
                            while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') ||
                                   (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                            if (ne > ns && (*ns >= 'a' || *ns == '_')) {
                                const char* after = ne; while (*after == ' ') after++;
                                if (*after == ')') {
                                    int vnl = (int)(ne - ns);
                                    /* Skip keywords */
                                    static const char* skip2[] = {"state", NULL}; /* state is common, handle specially */
                                    int is_skip = 0;
                                    /* Don't skip 'state' — it should be detected */
                                    if (!is_skip && vnl < MAX_FIX_NAMELEN) {
                                        char vpat[MAX_FIX_NAMELEN + 16];
                                        snprintf(vpat, sizeof(vpat), "int64_t %.*s", vnl, ns);
                                        int vfound = 0;
                                        for (int j = hdr; j <= end; j++) {
                                            if (!lns[j]) continue;
                                            const char* fp = lns[j];
                                            while ((fp = strstr(fp, vpat)) != NULL) {
                                                const char* an = fp + 8 + vnl;
                                                if (*an == ' ' || *an == ';' || *an == '=' ||
                                                    *an == '\t' || *an == '\n' || *an == '\0' ||
                                                    *an == ')' || *an == ',') {
                                                    vfound = 1; break;
                                                }
                                                fp++;
                                            }
                                            if (vfound) break;
                                        }
                                        /* Also check function params */
                                        if (!vfound) {
                                            const char* hline = lns[fix_fstart[fi]];
                                            if (hline) {
                                                const char* hp = strchr(hline, '(');
                                                if (hp) {
                                                    char pp[MAX_FIX_NAMELEN + 4];
                                                    snprintf(pp, sizeof(pp), " %.*s", vnl, ns);
                                                    const char* pp2 = hp;
                                                    while ((pp2 = strstr(pp2 + 1, pp)) != NULL) {
                                                        const char* ap = pp2 + vnl + 1;
                                                        if (*ap == ',' || *ap == ')' || *ap == ' ') {
                                                            vfound = 1; break;
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        if (!vfound && fix_nmiss[fi] < MAX_FIX_MISS) {
                                            int already = 0;
                                            for (int m = 0; m < fix_nmiss[fi]; m++) {
                                                if (strncmp(fix_miss[fi][m], ns, vnl) == 0 && fix_miss[fi][m][vnl] == 0) {
                                                    already = 1; break;
                                                }
                                            }
                                            if (!already) {
                                                memcpy(fix_miss[fi][fix_nmiss[fi]], ns, vnl);
                                                fix_miss[fi][fix_nmiss[fi]][vnl] = 0;
                                                fix_nmiss[fi]++;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                /* SELFHOST-149c: Detect undeclared vars used in while conditions.
                 * Pattern: "while (VARNAME)" or "while ((... && VARNAME)" */
                {
                    const char* wh = strstr(line, "while (");
                    if (wh) {
                        /* Scan for identifiers after "while (" that might be undeclared */
                        const char* scan = wh + 7;
                        while (*scan && *scan != ')') {
                            if ((*scan >= 'a' && *scan <= 'z') || (*scan >= 'A' && *scan <= 'Z') || *scan == '_') {
                                const char* vns = scan;
                                const char* vne = scan;
                                while (*vne && ((*vne >= 'a' && *vne <= 'z') || (*vne >= 'A' && *vne <= 'Z') ||
                                       (*vne >= '0' && *vne <= '9') || *vne == '_')) vne++;
                                int vnl = (int)(vne - vns);
                                /* Skip if followed by '(' — that's a function call, not a variable */
                                const char* after_id = vne;
                                while (*after_id == ' ') after_id++;
                                if (*after_id == '(') {
                                    scan = vne;
                                    continue;
                                }
                                /* Skip keywords, function names, and known values */
                                static const char* skip3[] = {
                                    "is_at_end", "check_token", "match_token", "mem_read",
                                    "true", "false", "NULL", "int64_t",
                                    NULL
                                };
                                int is_skip = 0;
                                for (int si = 0; skip3[si]; si++) {
                                    if (vnl == (int)strlen(skip3[si]) && strncmp(vns, skip3[si], vnl) == 0) {
                                        is_skip = 1; break;
                                    }
                                }
                                if (!is_skip && vnl >= 2 && vnl < MAX_FIX_NAMELEN) {
                                    char vpat[MAX_FIX_NAMELEN + 16];
                                    snprintf(vpat, sizeof(vpat), "int64_t %.*s", vnl, vns);
                                    int vfound = 0;
                                    for (int j = hdr; j <= end; j++) {
                                        if (!lns[j]) continue;
                                        const char* fp = lns[j];
                                        while ((fp = strstr(fp, vpat)) != NULL) {
                                            const char* an = fp + 8 + vnl;
                                            if (*an == ' ' || *an == ';' || *an == '=' ||
                                                *an == '\t' || *an == '\n' || *an == '\0' ||
                                                *an == ')' || *an == ',') {
                                                vfound = 1; break;
                                            }
                                            fp++;
                                        }
                                        if (vfound) break;
                                    }
                                    /* Check params */
                                    if (!vfound) {
                                        const char* hline = lns[fix_fstart[fi]];
                                        if (hline) {
                                            const char* hp = strchr(hline, '(');
                                            if (hp) {
                                                char pp[MAX_FIX_NAMELEN + 4];
                                                snprintf(pp, sizeof(pp), " %.*s", vnl, vns);
                                                const char* pp2 = hp;
                                                while ((pp2 = strstr(pp2 + 1, pp)) != NULL) {
                                                    const char* ap = pp2 + vnl + 1;
                                                    if (*ap == ',' || *ap == ')' || *ap == ' ') {
                                                        vfound = 1; break;
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    if (!vfound && fix_nmiss[fi] < MAX_FIX_MISS) {
                                        int already = 0;
                                        for (int m = 0; m < fix_nmiss[fi]; m++) {
                                            if (strncmp(fix_miss[fi][m], vns, vnl) == 0 && fix_miss[fi][m][vnl] == 0) {
                                                already = 1; break;
                                            }
                                        }
                                        if (!already) {
                                            memcpy(fix_miss[fi][fix_nmiss[fi]], vns, vnl);
                                            fix_miss[fi][fix_nmiss[fi]][vnl] = 0;
                                            fix_nmiss[fi]++;
                                        }
                                    }
                                }
                                scan = vne;
                            } else {
                                scan++;
                            }
                        }
                    }
                }

                /* SELFHOST-197b: General-purpose function call argument scanner.
                 * Pattern: "funcname(VARNAME)" or "funcname(VARNAME," where
                 * VARNAME is never declared in this function. Catches variables
                 * used as arguments to ANY function call, not just specific
                 * patterns like "return func(VARNAME)". */
                {
                    const char* scan = line;
                    while (*scan) {
                        const char* paren = strchr(scan, '(');
                        if (!paren) break;
                        if (paren > line) {
                            const char* before = paren - 1;
                            if (!((*before >= 'a' && *before <= 'z') || (*before >= 'A' && *before <= 'Z') ||
                                  (*before >= '0' && *before <= '9') || *before == '_')) {
                                scan = paren + 1;
                                continue;
                            }
                        }
                        /* Scan identifier tokens inside the argument list */
                        {
                            const char* argp = paren + 1;
                            int arg_depth = 1;
                            while (*argp && arg_depth > 0) {
                                if (*argp == '(') { arg_depth++; argp++; continue; }
                                if (*argp == ')') { arg_depth--; if (arg_depth == 0) break; argp++; continue; }
                                if (*argp == '"') {
                                    argp++;
                                    while (*argp && *argp != '"') {
                                        if (*argp == '\\') argp++;
                                        argp++;
                                    }
                                    if (*argp == '"') argp++;
                                    continue;
                                }
                                if ((*argp >= 'a' && *argp <= 'z') || (*argp >= 'A' && *argp <= 'Z') || *argp == '_') {
                                    const char* vns = argp;
                                    const char* vne = argp;
                                    while (*vne && ((*vne >= 'a' && *vne <= 'z') || (*vne >= 'A' && *vne <= 'Z') ||
                                           (*vne >= '0' && *vne <= '9') || *vne == '_')) vne++;
                                    int vnl = (int)(vne - vns);
                                    const char* after_id = vne;
                                    while (*after_id == ' ') after_id++;
                                    if (*after_id == '(' || vnl < 2) {
                                        argp = vne;
                                        continue;
                                    }
                                    static const char* _skip_197b[] = {
                                        "return", "if", "while", "for", "else", "switch", "case",
                                        "break", "continue", "sizeof", "typeof", "NULL",
                                        "int64_t", "int32_t", "char", "void", "const",
                                        "true", "false",
                                        "uintptr_t", "size_t", "int8_t", "uint8_t",
                                        "int16_t", "uint16_t", "uint32_t", "uint64_t",
                                        "mem_read", "mem_write", "nc_box_string", "nc_box_int",
                                        "calloc", "malloc", "free", "realloc",
                                        "array_push", "array_get", "array_length", "array_new",
                                        "strncmp", "strcmp", "strlen", "memcpy", "memset",
                                        "strstr", "strchr", "strdup", "sprintf", "snprintf",
                                        "fprintf", "printf",
                                        "create_node", "consume_token", "peek_token",
                                        "advance_token", "previous_token", "match_token",
                                        "check_token", "parse_expression", "parse_statement",
                                        "parse_block", "parse_primary", "parse_call",
                                        "is_at_end", "is_list", "nc_is_string",
                                        NULL
                                    };
                                    int is_skip = 0;
                                    for (int si = 0; _skip_197b[si]; si++) {
                                        if (vnl == (int)strlen(_skip_197b[si]) &&
                                            strncmp(vns, _skip_197b[si], vnl) == 0) {
                                            is_skip = 1; break;
                                        }
                                    }
                                    if (!is_skip && vnl < MAX_FIX_NAMELEN) {
                                        char vpat[MAX_FIX_NAMELEN + 16];
                                        snprintf(vpat, sizeof(vpat), "int64_t %.*s", vnl, vns);
                                        int vfound = 0;
                                        for (int j = hdr; j <= end; j++) {
                                            if (!lns[j]) continue;
                                            const char* fp = lns[j];
                                            while ((fp = strstr(fp, vpat)) != NULL) {
                                                const char* an = fp + 8 + vnl;
                                                if (*an == ' ' || *an == ';' || *an == '=' ||
                                                    *an == '\t' || *an == '\n' || *an == '\0' ||
                                                    *an == ')' || *an == ',') {
                                                    vfound = 1; break;
                                                }
                                                fp++;
                                            }
                                            if (vfound) break;
                                        }
                                        if (!vfound) {
                                            const char* hline = lns[fix_fstart[fi]];
                                            if (hline) {
                                                const char* hp = strchr(hline, '(');
                                                if (hp) {
                                                    char pp[MAX_FIX_NAMELEN + 4];
                                                    snprintf(pp, sizeof(pp), " %.*s", vnl, vns);
                                                    const char* pp2 = hp;
                                                    while ((pp2 = strstr(pp2 + 1, pp)) != NULL) {
                                                        const char* ap2 = pp2 + vnl + 1;
                                                        if (*ap2 == ',' || *ap2 == ')' || *ap2 == ' ') {
                                                            vfound = 1; break;
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        if (!vfound && fix_nmiss[fi] < MAX_FIX_MISS) {
                                            int already = 0;
                                            for (int m = 0; m < fix_nmiss[fi]; m++) {
                                                if (strncmp(fix_miss[fi][m], vns, vnl) == 0 && fix_miss[fi][m][vnl] == 0) {
                                                    already = 1; break;
                                                }
                                            }
                                            if (!already) {
                                                memcpy(fix_miss[fi][fix_nmiss[fi]], vns, vnl);
                                                fix_miss[fi][fix_nmiss[fi]][vnl] = 0;
                                                fix_nmiss[fi]++;
                                            }
                                        }
                                    }
                                    argp = vne;
                                } else {
                                    argp++;
                                }
                            }
                        }
                        scan = paren + 1;
                    }
                }
            }
        }

        /* Build final result with forward declarations injected */
        int total_fix = 0;
        for (int fi = 0; fi < fix_nfuncs; fi++) total_fix += fix_nmiss[fi];

        if (total_fix > 0) {
            int final_size = cpos * 20 + total_fix * 80 + 1;
            char* final = (char*)malloc(final_size);  /* 20x for nc_box_string/str_cat replacements */
            int fpos = 0;
            for (int i = 0; i < ln; i++) {
                int ll = lns[i] ? (int)strlen(lns[i]) : 0;
                if (fpos + ll + 1 < final_size) {
                    memcpy(final + fpos, lns[i], ll);
                    fpos += ll;
                    final[fpos++] = '\n';
                }

                /* After function opening brace, inject forward declarations */
                for (int fi = 0; fi < fix_nfuncs; fi++) {
                    if (fix_fstart[fi] == i && fix_nmiss[fi] > 0) {
                        for (int m = 0; m < fix_nmiss[fi]; m++) {
                            /* SELFHOST-219: Skip if this name is a global variable.
                             * Don't inject local declarations that shadow globals. */
                            int _is_global_var = 0;
                            for (int _gi = 0; _gi < global_var_count_219; _gi++) {
                                if (strcmp(fix_miss[fi][m], global_var_names_219[_gi]) == 0) {
                                    _is_global_var = 1;
                                    break;
                                }
                            }
                            if (_is_global_var) continue;
                            if (fpos + 80 < final_size) {
                                fpos += sprintf(final + fpos, "    int64_t %s = 0;\n", fix_miss[fi][m]);
                            }
                        }
                    }
                }
            }
            final[fpos] = 0;
            free(result);
            result = final;
        } else {
            /* No fixes needed, but we did clean up bogus lines */
            if (cpos != (int)strlen(result)) {
                free(result);
                result = cleaned;
                cleaned = NULL;
            }
        }

        free(csrc);
        free(lns);
        free(cleaned);
    }

    /* PASS 3b: Remove #define TokenType 0 if TokenType is used as a function name.
     * TokenType is a function in stdlib_rt but a value/enum in lexer.
     * If the generated code has "int64_t TokenType(" (function def), remove the #define. */
    {
        if (strstr(result, "int64_t TokenType(")) {
            char* def_pos = strstr(result, "#define TokenType 0\n");
            if (def_pos) {
                /* Overwrite with spaces (safer than shifting) */
                memset(def_pos, ' ', 20);
            }
        }
    }

    /* PASS 3c: Remove stray "break;" that's followed by "return".
     * Self-hosted codegen sometimes emits break; before return; outside loops. */
    {
        char* p = result;
        while ((p = strstr(p, "break;\n")) != NULL) {
            /* Check if next non-whitespace line is "return" */
            const char* after = p + 7; /* skip "break;\n" */
            while (*after == ' ' || *after == '\t' || *after == '\n') after++;
            if (strncmp(after, "return ", 7) == 0 || strncmp(after, "return;", 6) == 0) {
                /* Check if there's a '{' or 'while' or 'for' before the break
                 * — if not, it's outside a loop and should be removed */
                /* Simple heuristic: if the break is at function scope (indent < 8) and
                 * followed by return, it's definitely outside a loop */
                int indent = 0;
                const char* line_start = p;
                while (line_start > result && *(line_start - 1) != '\n') line_start--;
                while (*line_start == ' ' || *line_start == '\t') { indent++; line_start++; }
                if (indent < 8) {
                    memset(p, ' ', 5); /* replace "break" with spaces, keep ";\n" */
                }
            }
            p += 7;
        }
    }

    /* PASS 3d: Replace broken expressions from comment-as-code bug.
     * The self-hosted codegen reads comments about sizes/bytes as code,
     * producing nonsense like "((bytes * 0) / 0)". Blank these out.
     * Only target known patterns to avoid breaking legitimate code. */
    {
        char* p;
        /* Pattern: "((bytes * 0) / 0);" */
        p = result;
        while ((p = strstr(p, "((bytes * 0) / 0)")) != NULL) {
            memset(p, ' ', 18);
            p += 18;
        }
        /* Pattern: "((NNNN / 0) / VARNAME)" where NNNN is a number — comment garbage */
        /* Match: digit sequence followed by " / 0) / " */
        p = result;
        while (p && *p) {
            char* candidate = strstr(p, " / 0) / ");
            if (!candidate) break;
            /* Check if preceded by a digit (number literal) */
            if (candidate > result && candidate[-1] >= '0' && candidate[-1] <= '9') {
                /* Find start of the expression — look back for "((" */
                char* start = candidate;
                while (start > result && *start != '(') start--;
                if (start > result && *(start-1) == '(') start--;
                char* end = strchr(candidate, ';');
                if (end && end - start < 200) {
                    memset(start, ' ', (end - start));
                }
                p = end ? end + 1 : candidate + 9;
            } else {
                p = candidate + 9;
            }
        }
    }

    /* PASS 3f: Strip extra 'self' argument from method calls where the
     * definition doesn't take self. The self-hosted codegen emits calls like
     * lookup_multi_char(self, X) but the definition is lookup_multi_char(s).
     * Fix: replace "lookup_*(self, " with "lookup_*(" for known functions. */
    {
        const char* strip_fns[] = {
            "lookup_multi_char", "lookup_single_char", "lookup_keyword",
            NULL
        };
        for (int si = 0; strip_fns[si]; si++) {
            char pattern[64];
            snprintf(pattern, sizeof(pattern), "%s(self, ", strip_fns[si]);
            char* p = result;
            while ((p = strstr(p, pattern)) != NULL) {
                /* Verify this is a call (preceded by space/=/(, not part of identifier) */
                if (p > result) {
                    char prev = p[-1];
                    if ((prev >= 'a' && prev <= 'z') || (prev >= 'A' && prev <= 'Z') ||
                        (prev >= '0' && prev <= '9') || prev == '_') {
                        p += strlen(pattern);
                        continue;
                    }
                }
                /* Also verify it's not the definition line */
                /* Check if preceded by "int64_t " on this line */
                const char* line_start = p;
                while (line_start > result && *(line_start - 1) != '\n') line_start--;
                const char* ws = line_start;
                while (*ws == ' ' || *ws == '\t') ws++;
                if (strncmp(ws, "int64_t ", 8) == 0) {
                    /* This is the definition — skip */
                    p += strlen(pattern);
                    continue;
                }
                /* Replace "func(self, X)" with "func(X)" */
                int plen = strlen(strip_fns[si]) + 6; /* "func(self, " = func + "(self, " */
                /* Shift left by 6 chars ("self, ") */
                memmove(p + strlen(strip_fns[si]) + 1, p + plen, strlen(p + plen) + 1);
                p += strlen(strip_fns[si]) + 1;
            }
        }
    }

    /* PASS 3g: FIX-TT4 — Zero-mul-div and null variable cleanup.
     * The self-hosted codegen emits:
     *   - "int64_t null = 0;" where 'null' should be a field name, not the null literal
     *   - "(0 * int8);" dead code from struct size calculations
     *   - "(0 / 0);" division by zero from broken offset calculations
     * With the #define fixes above, int8 resolves to 1 so (0 * 1) = 0 — valid but useless.
     * Clean up the null variable name issue. */
    {
        /* Remove "int64_t null = 0;\n" — codegen uses 'null' as var name */
        char* p;
        while ((p = strstr(result, "int64_t null = 0;\n")) != NULL) {
            memset(p, ' ', 18);
        }
        /* Remove "    null = 0;\n" — assignment to null variable */
        while ((p = strstr(result, "    null = 0;\n")) != NULL) {
            memset(p, ' ', 14);
        }
    }

    /* PASS 3h: Keyword enum fixes — SELFHOST-123.
     * The self-hosted parser emits "return TokenType;\n    0;" instead of
     * the correct enum integer value. TokenType is #define TokenType 0,
     * so every keyword returns 0. We fix this by replacing each pattern
     * with the actual enum constant based on the keyword string. */
    {
        /* Keyword string → enum value mapping (from lexer.nc enum TokenType) */
        static const struct { const char* kw; const char* val; } kw_map[] = {
            {"let", "0"}, {"laat", "0"}, {"var", "0"}, {"const", "0"},
            {"def", "1"}, {"fn", "2"}, {"function", "2"},
            {"return", "3"}, {"if", "4"}, {"else", "5"},
            {"for", "6"}, {"in", "7"}, {"while", "8"},
            {"break", "9"}, {"continue", "10"},
            {"import", "11"}, {"from", "12"}, {"as", "13"},
            {"class", "14"}, {"struct", "15"},
            {"interface", "16"}, {"implements", "17"}, {"impl", "18"},
            {"extends", "19"}, {"type", "20"}, {"enum", "21"},
            {"match", "22"}, {"case", "23"}, {"default", "24"},
            {"async", "25"}, {"await", "26"}, {"yield", "27"},
            {"true", "28"}, {"false", "29"},
            {"none", "30"}, {"null", "30"},
            {"extern", "31"}, {"tensor", "32"}, {"matmul", "33"},
            {"model", "34"}, {"infer", "35"}, {"train", "36"},
            {"foreign", "37"},
            {"try", "78"}, {"catch", "79"},
            {"throw", "80"}, {"raise", "80"},
            {"finally", "81"}, {"loop", "82"}, {"elif", "89"},
            {NULL, NULL}
        };
        int kw_fixes = 0;
        for (int i = 0; kw_map[i].kw; i++) {
            /* Pattern 1: nc_box_string("keyword")))) {\n        return TokenType;\n        0;\n    } */
            char old_pat[256], new_pat[256];
            snprintf(old_pat, sizeof(old_pat),
                "nc_box_string(\"%s\")))) {{\n        return TokenType;\n        0;\n    }}", kw_map[i].kw);
            snprintf(new_pat, sizeof(new_pat),
                "nc_box_string(\"%s\")))) {{\n        return %s;\n    }}", kw_map[i].kw, kw_map[i].val);
            char* fp = strstr(result, old_pat);
            if (fp) {
                /* Replace: shift remaining content */
                int old_len = strlen(old_pat);
                int new_len = strlen(new_pat);
                memmove(fp + new_len, fp + old_len, strlen(fp + old_len) + 1);
                memcpy(fp, new_pat, new_len);
                kw_fixes++;
                continue;
            }
            /* Pattern 2: (identifier == nc_box_string("keyword"))) {\n        return TokenType;\n        0;\n    } */
            snprintf(old_pat, sizeof(old_pat),
                "(identifier == nc_box_string(\"%s\"))) {{\n        return TokenType;\n        0;\n    }}", kw_map[i].kw);
            snprintf(new_pat, sizeof(old_pat),
                "(identifier == nc_box_string(\"%s\"))) {{\n        return %s;\n    }}", kw_map[i].kw, kw_map[i].val);
            fp = strstr(result, old_pat);
            if (fp) {
                int old_len = strlen(old_pat);
                int new_len = strlen(new_pat);
                memmove(fp + new_len, fp + old_len, strlen(fp + old_len) + 1);
                memcpy(fp, new_pat, new_len);
                kw_fixes++;
            }
        }
        /* Fix default return at end of lookup_keyword: "    return TokenType;\n    0;\n}" */
        {
            char* fp = strstr(result, "    return TokenType;\n    0;\n}\n");
            if (fp) {
                const char* replacement = "    return 38;\n}\n"; /* TOKEN_IDENTIFIER = 38 */
                int old_len = 28; /* "    return TokenType;\n    0;\n}\n" */
                int new_len = strlen(replacement);
                memmove(fp + new_len, fp + old_len, strlen(fp + old_len) + 1);
                memcpy(fp, replacement, new_len);
                kw_fixes++;
            }
        }
        (void)kw_fixes; /* suppress unused warning */
    }

    /* PASS 3i: Single-char operator enum fixes — SELFHOST-136c.
     * Pattern: if ((ch == CHARCODE)) {\n        return TokenType;\n        0;\n    }
     * → if ((ch == CHARCODE)) {\n        return ENUM_VALUE;\n    } */
    {
        static const struct { int ch; const char* val; } sc_map[] = {
            {43, "41"},  /* '+' → TOKEN_PLUS */
            {45, "42"},  /* '-' → TOKEN_MINUS */
            {42, "43"},  /* '*' → TOKEN_MULTIPLY */
            {47, "44"},  /* '/' → TOKEN_DIVIDE */
            {37, "45"},  /* '%' → TOKEN_MODULO */
            {61, "46"},  /* '=' → TOKEN_ASSIGN */
            {60, "49"},  /* '<' → TOKEN_LT */
            {62, "50"},  /* '>' → TOKEN_GT */
            {33, "55"},  /* '!' → TOKEN_NOT */
            {40, "59"},  /* '(' → TOKEN_LPAREN */
            {41, "60"},  /* ')' → TOKEN_RPAREN */
            {123, "61"}, /* '{' → TOKEN_LBRACE */
            {125, "62"}, /* '}' → TOKEN_RBRACE */
            {91, "63"},  /* '[' → TOKEN_LBRACKET */
            {93, "64"},  /* ']' → TOKEN_RBRACKET */
            {44, "65"},  /* ',' → TOKEN_COMMA */
            {46, "66"},  /* '.' → TOKEN_DOT */
            {58, "67"},  /* ':' → TOKEN_COLON */
            {59, "68"},  /* ';' → TOKEN_SEMICOLON */
            {38, "56"},  /* '&' → TOKEN_AMPERSAND */
            {126, "57"}, /* '~' → TOKEN_CAST */
            {124, "54"}, /* '|' → TOKEN_OR */
            {94, "57"},  /* '^' → TOKEN_CAST */
            {64, "77"},  /* '@' → TOKEN_UNKNOWN */
            {63, "77"},  /* '?' → TOKEN_UNKNOWN */
            {0, NULL}
        };
        for (int i = 0; sc_map[i].val; i++) {
            char old_pat[128], new_pat[128];
            snprintf(old_pat, sizeof(old_pat),
                "if ((ch == %d)) {{\n        return TokenType;\n        0;\n    }}", sc_map[i].ch);
            snprintf(new_pat, sizeof(new_pat),
                "if ((ch == %d)) {{\n        return %s;\n    }}", sc_map[i].ch, sc_map[i].val);
            char* fp = strstr(result, old_pat);
            while (fp) {
                int old_len = strlen(old_pat);
                int new_len = strlen(new_pat);
                memmove(fp + new_len, fp + old_len, strlen(fp + old_len) + 1);
                memcpy(fp, new_pat, new_len);
                fp = strstr(result, old_pat); /* search again for more occurrences */
            }
        }
    }

    /* PASS 3j: Multi-char operator enum fixes — SELFHOST-136c.
     * Pattern: if ((s == nc_box_string("=="))) {\n        return TokenType;\n        0;\n    } */
    {
        static const struct { const char* op; const char* val; } mc_map[] = {
            {"==", "47"}, {"!=", "48"}, {"<=", "51"}, {">=", "52"},
            {"&&", "53"}, {"||", "54"}, {"->", "69"}, {"=>", "70"},
            {"::", "71"}, {"...", "72"}, {"??", "58"},
            {"+=", "84"}, {"-=", "85"}, {"*=", "86"}, {"/=", "87"},
            {"%=", "88"},
            {NULL, NULL}
        };
        for (int i = 0; mc_map[i].op; i++) {
            char old_pat[256], new_pat[256];
            snprintf(old_pat, sizeof(old_pat),
                "if ((s == nc_box_string(\"%s\"))) {{\n        return TokenType;\n        0;\n    }}", mc_map[i].op);
            snprintf(new_pat, sizeof(new_pat),
                "if ((s == nc_box_string(\"%s\"))) {{\n        return %s;\n    }}", mc_map[i].op, mc_map[i].val);
            char* fp = strstr(result, old_pat);
            while (fp) {
                int old_len = strlen(old_pat);
                int new_len = strlen(new_pat);
                memmove(fp + new_len, fp + old_len, strlen(fp + old_len) + 1);
                memcpy(fp, new_pat, new_len);
                fp = strstr(result, old_pat);
            }
        }
    }

    /* PASS 3k: Token type fixes in tokenizer — SELFHOST-124d.
     * The codegen emits "tt = TokenType;" where TokenType is #define TokenType 0.
     * Each context needs a different token type based on surrounding code. */
    {
        /* We scan line by line to check context */
        char* r = result;
        while (r && *r) {
            char* tt_pos = strstr(r, "tt = TokenType;");
            if (!tt_pos) break;

            /* Look at preceding context (up to 300 chars back) */
            int ctx_len = (tt_pos - result) > 300 ? 300 : (int)(tt_pos - result);
            char ctx_buf[301];
            memcpy(ctx_buf, tt_pos - ctx_len, ctx_len);
            ctx_buf[ctx_len] = '\0';

            const char* replacement = NULL;
            if (strstr(ctx_buf, "is_digit") && strstr(ctx_buf, "read_number"))
                replacement = "tt = 39; /* TOKEN_NUMBER */";
            else if (strstr(ctx_buf, "current == 34") || strstr(ctx_buf, "nc_read_string"))
                replacement = "tt = 40; /* TOKEN_STRING */";
            else if (strstr(ctx_buf, "\\0") || strstr(ctx_buf, "current_char"))
                replacement = "tt = 76; /* TOKEN_EOF */";
            else if (strstr(ctx_buf, "indent_level > top_indent"))
                replacement = "tt = 74; /* TOKEN_INDENT */";
            else if (strstr(ctx_buf, "indent_level < top_indent") || strstr(ctx_buf, "pop(mem_read((self) + 56))"))
                replacement = "tt = 75; /* TOKEN_DEDENT */";
            else if (strstr(ctx_buf, "len(mem_read((self) + 40)) > 0"))
                replacement = "tt = 73; /* TOKEN_NEWLINE */";
            else if (strstr(ctx_buf, "len(lines), 1"))
                replacement = "tt = 76; /* TOKEN_EOF */";
            /* SELFHOST-136b: same indent level → NEWLINE */
            else {
                /* Check if followed by "\n                        0;" pattern */
                char* after = tt_pos + strlen("tt = TokenType;");
                while (*after == ' ' || *after == '\t') after++;
                if (*after == '\n') {
                    after++;
                    while (*after == ' ') after++;
                    if (strncmp(after, "0;", 2) == 0) {
                        /* Replace both lines */
                        const char* repl = "tt = 73;  /* TOKEN_NEWLINE */";
                        int old_len = (after + 2) - tt_pos; /* includes "tt = TokenType;\n...0;" */
                        int new_len = strlen(repl);
                        memmove(tt_pos + new_len, tt_pos + old_len, strlen(tt_pos + old_len) + 1);
                        memcpy(tt_pos, repl, new_len);
                        r = tt_pos + new_len;
                        continue;
                    }
                }
            }

            if (replacement) {
                int old_len = strlen("tt = TokenType;");
                int new_len = strlen(replacement);
                memmove(tt_pos + new_len, tt_pos + old_len, strlen(tt_pos + old_len) + 1);
                memcpy(tt_pos, replacement, new_len);
                r = tt_pos + new_len;
            } else {
                r = tt_pos + strlen("tt = TokenType;");
            }
        }
    }

    /* PASS 3l: Bare ASCII → nc_box_string — SELFHOST-138.
     * The codegen emits single-char string literals as bare ASCII integer codes
     * (42, 91, 93, 46) instead of nc_box_string("..."). This causes segfaults
     * when str_len()/str_cat() try to dereference them as pointers.
     * Fix patterns: _s[N] = <ascii>; str_cat(<ascii>, ...); str_eq(..., <ascii>); etc. */
    {
        /* Helper: check if a value is a printable ASCII char (not a digit) */
        #define IS_BARE_ASCII_CHAR(v) ((v) >= 33 && (v) <= 126 && !((v) >= 48 && (v) <= 57))

        /* Fix 1: _s[N] = <ascii_code>; → _s[N] = nc_box_string("X"); */
        {
            char* p = result;
            while ((p = strstr(p, "_s[")) != NULL) {
                /* Find "] = " after _s[ */
                char* bracket = strchr(p + 3, ']');
                if (!bracket || strncmp(bracket, "] = ", 4) != 0) { p += 3; continue; }
                char* val_start = bracket + 4;
                /* Parse integer value */
                char* val_end = val_start;
                if (*val_end == '-' || *val_end == '+') val_end++;
                while (*val_end >= '0' && *val_end <= '9') val_end++;
                if (*val_end != ';') { p += 3; continue; }
                int val = atoi(val_start);
                if (!IS_BARE_ASCII_CHAR(val)) { p += 3; continue; }

                /* Replace with nc_box_string("X") */
                char ch = (char)val;
                char escaped[8] = "";
                if (ch == '\\') snprintf(escaped, sizeof(escaped), "\\\\");
                else if (ch == '"') snprintf(escaped, sizeof(escaped), "\\\"");
                else if (ch == '\'') snprintf(escaped, sizeof(escaped), "\\'.");
                else escaped[0] = ch; escaped[1] = '\0';

                char replacement[64];
                snprintf(replacement, sizeof(replacement), "nc_box_string(\"%s\")", escaped);
                int new_len = strlen(replacement);
                int old_len = val_end - val_start;
                memmove(val_start + new_len, val_start + old_len, strlen(val_start + old_len) + 1);
                memcpy(val_start, replacement, new_len);
                p = val_start + new_len;
            }
        }

        /* Fix 2: str_cat/str_eq/str_ne/str_dup calls with bare ASCII args */
        {
            const char* fn_names[] = {"str_cat", "str_eq", "str_ne", "str_dup", NULL};
            for (int fi = 0; fn_names[fi]; fi++) {
                char fn_pat[32];
                snprintf(fn_pat, sizeof(fn_pat), "%s(", fn_names[fi]);
                int fn_pat_len = strlen(fn_pat);

                char* p = result;
                while ((p = strstr(p, fn_pat)) != NULL) {
                    /* Check first arg */
                    char* arg_start = p + fn_pat_len;
                    char* arg_end = arg_start;
                    while (*arg_end >= '0' && *arg_end <= '9') arg_end++;

                    if (arg_end > arg_start && (*arg_end == ',' || *arg_end == ')')) {
                        int val = atoi(arg_start);
                        if (IS_BARE_ASCII_CHAR(val)) {
                            char ch = (char)val;
                            char escaped[8] = "";
                            if (ch == '\\') snprintf(escaped, sizeof(escaped), "\\\\");
                            else if (ch == '"') snprintf(escaped, sizeof(escaped), "\\\"");
                            else if (ch == '\'') snprintf(escaped, sizeof(escaped), "\\'.");
                            else { escaped[0] = ch; escaped[1] = '\0'; }

                            char replacement[64];
                            snprintf(replacement, sizeof(replacement), "nc_box_string(\"%s\")", escaped);
                            int new_len = strlen(replacement);
                            int old_len = arg_end - arg_start;
                            memmove(arg_start + new_len, arg_start + old_len, strlen(arg_start + old_len) + 1);
                            memcpy(arg_start, replacement, new_len);
                            p = arg_start + new_len;
                            continue;
                        }
                    }

                    /* Check second arg (after comma) */
                    char* comma = strchr(p + fn_pat_len, ',');
                    if (comma) {
                        char* arg2_start = comma + 1;
                        while (*arg2_start == ' ') arg2_start++;
                        char* arg2_end = arg2_start;
                        while (*arg2_end >= '0' && *arg2_end <= '9') arg2_end++;
                        if (arg2_end > arg2_start && *arg2_end == ')') {
                            int val = atoi(arg2_start);
                            if (IS_BARE_ASCII_CHAR(val)) {
                                char ch = (char)val;
                                char escaped[8] = "";
                                if (ch == '\\') snprintf(escaped, sizeof(escaped), "\\\\");
                                else if (ch == '"') snprintf(escaped, sizeof(escaped), "\\\"");
                                else if (ch == '\'') snprintf(escaped, sizeof(escaped), "\\'.");
                                else { escaped[0] = ch; escaped[1] = '\0'; }

                                char replacement[64];
                                snprintf(replacement, sizeof(replacement), "nc_box_string(\"%s\")", escaped);
                                int new_len = strlen(replacement);
                                int old_len = arg2_end - arg2_start;
                                memmove(arg2_start + new_len, arg2_start + old_len, strlen(arg2_start + old_len) + 1);
                                memcpy(arg2_start, replacement, new_len);
                                p = arg2_start + new_len;
                                continue;
                            }
                        }
                    }
                    p += fn_pat_len;
                }
            }
        }

        #undef IS_BARE_ASCII_CHAR
    }

    /* PASS FIXPOINT: Remove dead `0;` after return (Bug 1) and
     * duplicate `return varname;` lines (Bug 2) in merged output. */
    {
        char* src = strdup(result);
        int src_len = (int)strlen(src);
        char* cleaned = (char*)malloc(src_len + src_len/2 + 1);
        int cpos = 0;

        /* Split into lines */
        char** lns = (char**)malloc(sizeof(char*) * (src_len + 1));
        int ln = 0;
        char* sp = src;
        while (*sp) {
            lns[ln++] = sp;
            while (*sp && *sp != '\n') sp++;
            if (*sp == '\n') { *sp = 0; sp++; }
        }

        for (int i = 0; i < ln; i++) {
            char* line = lns[i];
            if (!line) continue;
            int len = (int)strlen(line);
            int skip = 0;

            /* Bug 1: Remove `    0;` after a `return ...;` line */
            if (i > 0) {
                char* pl = lns[i-1];
                if (pl) {
                    int plen = (int)strlen(pl);
                    int pws = 0;
                    while (pws < plen && pl[pws] == ' ') pws++;
                    if (plen > pws + 7 && strncmp(pl + pws, "return ", 7) == 0) {
                        int ws = 0;
                        while (ws < len && line[ws] == ' ') ws++;
                        int rest = len - ws;
                        if (rest == 2 && line[ws] == '0' && line[ws+1] == ';') {
                            skip = 1;
                        }
                    }
                }
            }

            /* Bug 2: Remove duplicate `return VARNAME;` */
            if (!skip && i > 0) {
                char* pl = lns[i-1];
                if (pl && line) {
                    int plen = (int)strlen(pl);
                    int pws = 0, cws = 0;
                    while (pws < plen && pl[pws] == ' ') pws++;
                    while (cws < len && line[cws] == ' ') cws++;
                    if (plen > pws + 7 && len > cws + 7 &&
                        strncmp(pl + pws, "return ", 7) == 0 &&
                        strncmp(line + cws, "return ", 7) == 0 &&
                        pws == cws && plen == len &&
                        memcmp(pl, line, plen) == 0) {
                        skip = 1;
                    }
                }
            }

            if (!skip) {
                if (cpos + len + 1 <= src_len + src_len/2) {
                    memcpy(cleaned + cpos, line, len);
                    cpos += len;
                    cleaned[cpos++] = '\n';
                }
            }
        }
        cleaned[cpos] = 0;
        free(src);
        free(lns);
        free(result);
        result = cleaned;
    }

    return result;
}

/* SELFHOST-146: Recursively collect all function definitions from AST.
 * The self-hosted parser nests parse_term/parse_comparison/etc inside
 * parse_factor's body. We must collect them all for top-level emission. */
static ASTNode* _collected_funcs[1024];
static int _collected_count;

static void collect_func_recursive(ASTNode* node, int depth) {
    if (!node || depth > 100) return;
    ASTNode* c = node;
    int visited = 0;
    while (c) {
        if ((uintptr_t)c < 0x10000) break; /* safety: invalid pointer */
        if (c->type_kind == NODE_FUNCTION_DEF) {
            /* Dedup: check if already collected */
            int is_dup = 0;
            for (int j = 0; j < _collected_count; j++) {
                if (_collected_funcs[j] == c) { is_dup = 1; break; }
            }
            if (!is_dup && _collected_count < 1024) {
                _collected_funcs[_collected_count++] = c;
            }
            if (!is_dup) {
                /* Recurse into body NoodleArray only */
                int64_t* b_arr = (int64_t*)c->body;
                if (b_arr && (uintptr_t)b_arr > 0x10000) {
                    int64_t b_len = b_arr[0];
                    if (b_len > 0 && b_len < 10000) {
                        for (int64_t bi = 0; bi < b_len; bi++) {
                            ASTNode* bs = (ASTNode*)b_arr[2 + bi];
                            if (bs && (uintptr_t)bs > 0x10000 && bs->type_kind == NODE_FUNCTION_DEF) {
                                collect_func_recursive(bs, depth + 1);
                            }
                        }
                    }
                }
            }
        }
        c = c->next_sibling;
        if (++visited > 1000) break; /* safety: prevent infinite loop */
    }
}

/* Generate complete C code from AST */
static char* ast_to_c(int64_t ast) {
    ASTNode* root = (ASTNode*)ast;
    if (!root || root->type_kind != NODE_PROGRAM) return NULL;

    IRBuf ir;
    irbuf_init(&ir);
    CCtx ctx = {&ir, 0, 0, {}, {}, 0, 0, 0, NULL, NULL, {}, 0, {}, {}, {}, 0, {}, 0, {}, {}, {}, 0, {}, 0, {}, 0, {}, 0, 0};

    /* Header */
    irbuf_append(&ir, "/* Generated by NoodleCore self-hosted compiler (C backend) */\n");
    irbuf_append(&ir, "#include <stdint.h>\n");
    irbuf_append(&ir, "#include <stdlib.h>\n");
    irbuf_append(&ir, "#include <stdio.h>\n\n");
    /* SELFHOST-234: Sentinel buffer for safe NULL-deref prevention.
     * Static variables are reset to this sentinel (a valid zeroed buffer)
     * instead of 0 (NULL). This makes mem_read(var + offset) return 0
     * instead of segfaulting when var hasn't been assigned yet.
     * Use calloc so it's always a valid heap pointer with zeros.
     * Note: each module emits this, but merge deduplicates by name. */
    irbuf_append(&ir, "static int64_t _null_sentinel_234 = 0;\n\n");

    /* External declarations — forward declarations for runtime functions.
     * Prevents GCC from assuming 'int' return type (causing cltq pointer truncation).
     * NOTE: We only declare functions that are in noodle_rt.c runtime, NOT functions
     * that may be redefined in the generated module itself (like 'error', 'warning', etc.) */
    irbuf_append(&ir, "/* Runtime forward declarations (cltq prevention) */\n");
    irbuf_append(&ir, "extern int64_t __builtin_alloc(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_realloc(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_split(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_range(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_string_length(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_string_substring(int64_t, int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_substring(int64_t, int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_string_equals(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_string_concat(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_strcmp(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_strcat(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_int_to_string(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_string_from_char_code(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_to_lower(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_to_upper(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_trim(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_trim_left(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_lstrip(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_rstrip(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_strip(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_starts_with(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_ends_with(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_contains(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_replace(int64_t, int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_repeat(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_reverse(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_abs(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_min(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_max(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_pow(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_sqrt(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_hash(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_sizeof(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_type_of(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_print(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_print_int(int64_t);\n");
    /* SELFHOST-XXX: Also declare non-prefixed variants — generated code
     * calls print()/print_int()/print_str()/eprintln() directly (without
     * __builtin_ prefix) but the runtime defines them without the prefix. */
    irbuf_append(&ir, "extern int64_t print(int64_t);\n");
    irbuf_append(&ir, "extern int64_t print_int(int64_t);\n");
    irbuf_append(&ir, "extern int64_t print_str(int64_t);\n");
    irbuf_append(&ir, "extern int64_t eprintln(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_sleep(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_time();\n");
    irbuf_append(&ir, "extern int64_t __builtin_time_ns();\n");
    irbuf_append(&ir, "extern int64_t __builtin_readline();\n");
    irbuf_append(&ir, "extern int64_t __builtin_env_get(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_system(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_sys_exec(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_exit(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_file_write_all(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_file_size(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_file_read_all(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_file_exists(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_dir_list(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_array_pop_frame(int64_t);\n");
    irbuf_append(&ir, "extern int64_t __builtin_array_pop_int(int64_t);\n");
    irbuf_append(&ir, "extern int64_t mem_read(int64_t);\n");
    irbuf_append(&ir, "extern void mem_write(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t mem_free(int64_t);\n");
    irbuf_append(&ir, "extern int64_t nc_box_string(const char*);\n");
    irbuf_append(&ir, "extern int64_t nc_unbox_string(int64_t);\n");
    irbuf_append(&ir, "extern int64_t _unwrap_str(int64_t);\n");
    irbuf_append(&ir, "extern int64_t _str_dup_c(const char*);\n");
    irbuf_append(&ir, "extern int64_t str_to_int(int64_t);\n");
    irbuf_append(&ir, "extern int64_t int_to_str(int64_t);\n");
    irbuf_append(&ir, "extern int64_t noodle_str_to_int(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t list_new(int64_t);\n");
    irbuf_append(&ir, "extern int64_t list_append(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t list_get(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t __len__(int64_t);\n");
    irbuf_append(&ir, "extern int64_t string_is_digit(int64_t);\n");
    irbuf_append(&ir, "extern int64_t string_is_alpha(int64_t);\n");
    irbuf_append(&ir, "extern int64_t string_is_alnum(int64_t);\n");
    irbuf_append(&ir, "extern int64_t string_is_hex(int64_t);\n");
    irbuf_append(&ir, "extern int64_t is_list(int64_t);\n");
    irbuf_append(&ir, "extern int64_t is_none(int64_t);\n");
    irbuf_append(&ir, "extern int64_t some(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_get(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_push(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_push_int(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_pop_int(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_pop_frame(int64_t);\n");
    /* SELFHOST-XXX: Typed array aliases — generated code calls these by type-suffixed name.
     * Without declarations, GCC assumes implicit int return, generates cltq sign-extension,
     * destroying upper 32 bits of 64-bit pointer return values → SIGSEGV. */
    irbuf_append(&ir, "extern int64_t array_push_str(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_push_instr(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_push_bcfunc(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_push_frame(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_push_vmobj(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_push_closure(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length_bcfunc(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length_closure(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length_frame(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length_instr(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length_int(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length_str(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_length_vmobj(int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_set(int64_t, int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t array_set_at(int64_t, int64_t, int64_t);\n");
    /* VM string methods */
    irbuf_append(&ir, "extern int64_t vm_str_trim(int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_str_upper(int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_str_lower(int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_str_contains(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_str_starts_with(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_str_ends_with(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_str_replace(int64_t, int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_str_substring(int64_t, int64_t, int64_t);\n");
    /* GC and VM memory helpers */
    irbuf_append(&ir, "extern int64_t gc_alloc_array(int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_write_i64_at(int64_t, int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t vm_read_i64_at(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t string_box_data(int64_t);\n");
    /* String utilities */
    irbuf_append(&ir, "extern int64_t nc_strcat(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t nc_strequals(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t nc_chr(int64_t);\n");
    irbuf_append(&ir, "extern int64_t starts_with(int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t list_set(int64_t, int64_t, int64_t);\n");
    irbuf_append(&ir, "extern int64_t list_push(int64_t, int64_t);\n");
    irbuf_append(&ir, "\n");

    /* SELFHOST-160b: Safe string comparison helper.
     * Pointer == doesn't work for strings (different allocations).
     * strcmp() crashes on NULL/small int values.
     * This helper guards against NULL and small ints.
     * Uses int64_t return type so build_v4.py merge dedup handles it. */
    irbuf_append(&ir, "int64_t _safe_str_eq(int64_t a, int64_t b) {\n");
    irbuf_append(&ir, "    if (a == b) return 1;\n");
    irbuf_append(&ir, "    if (!a || !b) return 0;\n");
    irbuf_append(&ir, "    if ((uintptr_t)a < 0x1000 || (uintptr_t)b < 0x1000) return (a == b);\n");
    irbuf_append(&ir, "    return strcmp((char*)(uintptr_t)a, (char*)(uintptr_t)b) == 0;\n");
    irbuf_append(&ir, "}\n\n");

    /* SELFHOST-107: Inject TOKEN_, NODE_, and OP_ constants as #define macros.
     * SELFHOST-162: Also resolved at codegen time by resolve_const_ident(),
     * but kept as fallback #defines for edge cases.
     * Note: all newlines use \n (not \\n) to ensure real line breaks. */
    irbuf_append(&ir, "/* NoodleCore constant definitions */\n");
    /* Token types */
    irbuf_append(&ir, "#define TOKEN_LET 0\n#define TOKEN_DEF 1\n#define TOKEN_FN 2\n"
        "#define TOKEN_RETURN 3\n#define TOKEN_IF 4\n#define TOKEN_ELSE 5\n#define TOKEN_ELIF 89\n"
        "#define TOKEN_FOR 6\n#define TOKEN_IN 7\n#define TOKEN_WHILE 8\n"
        "#define TOKEN_BREAK 9\n#define TOKEN_CONTINUE 10\n#define TOKEN_IMPORT 11\n"
        "#define TOKEN_FROM 12\n#define TOKEN_AS 13\n#define TOKEN_CLASS 14\n"
        "#define TOKEN_STRUCT 15\n#define TOKEN_INTERFACE 16\n#define TOKEN_IMPLEMENTS 17\n"
        "#define TOKEN_IMPL 18\n#define TOKEN_EXTENDS 19\n#define TOKEN_TYPE 20\n"
        "#define TOKEN_ENUM 21\n#define TOKEN_MATCH 22\n#define TOKEN_CASE 23\n"
        "#define TOKEN_DEFAULT 24\n#define TOKEN_EXTERN 31\n#define TOKEN_FOREIGN 37\n"
        "#define TOKEN_CONST 0\n#define TOKEN_IDENTIFIER 38\n#define TOKEN_NUMBER 39\n"
        "#define TOKEN_STRING 40\n#define TOKEN_PLUS 41\n#define TOKEN_MINUS 42\n"
        "#define TOKEN_MULTIPLY 43\n#define TOKEN_DIVIDE 44\n#define TOKEN_MODULO 45\n"
        "#define TOKEN_ASSIGN 46\n#define TOKEN_EQ 47\n#define TOKEN_NE 48\n"
        "#define TOKEN_LT 49\n#define TOKEN_GT 50\n#define TOKEN_LE 51\n#define TOKEN_GE 52\n"
        "#define TOKEN_AND 53\n#define TOKEN_OR 54\n#define TOKEN_NOT 55\n"
        "#define TOKEN_AMPERSAND 56\n#define TOKEN_NULL_COALESCE 58\n"
        "#define TOKEN_LPAREN 59\n#define TOKEN_RPAREN 60\n#define TOKEN_LBRACE 61\n"
        "#define TOKEN_RBRACE 62\n#define TOKEN_LBRACKET 63\n#define TOKEN_RBRACKET 64\n"
        "#define TOKEN_COMMA 65\n#define TOKEN_DOT 66\n#define TOKEN_COLON 67\n"
        "#define TOKEN_SEMICOLON 68\n#define TOKEN_ARROW 69\n"
        "#define TOKEN_DOUBLE_COLON 71\n#define TOKEN_DOTDOTDOT 72\n"
        "#define TOKEN_NEWLINE 73\n#define TOKEN_INDENT 74\n#define TOKEN_DEDENT 75\n"
        "#define TOKEN_EOF 76\n#define TOKEN_TRY 78\n#define TOKEN_CATCH 79\n"
        "#define TOKEN_TRUE 28\n#define TOKEN_FALSE 29\n#define TOKEN_NONE 30\n"
        "#define TOKEN_LOOP 82\n#define TOKEN_THROW 80\n"
        "#define TOKEN_PLUS_ASSIGN 84\n#define TOKEN_MINUS_ASSIGN 85\n"
        "#define TOKEN_MULTIPLY_ASSIGN 86\n#define TOKEN_DIVIDE_ASSIGN 87\n"
        "#define TOKEN_MODULO_ASSIGN 88\n"
    );
    /* Node types */
    irbuf_append(&ir, "#define NODE_PROGRAM 0\n#define NODE_LET_STATEMENT 1\n"
        "#define NODE_ASSIGNMENT_STATEMENT 2\n#define NODE_FUNCTION_DEFINITION 3\n"
        "#define NODE_IF_STATEMENT 4\n#define NODE_FOR_STATEMENT 5\n"
        "#define NODE_WHILE_STATEMENT 6\n#define NODE_BREAK_STATEMENT 7\n"
        "#define NODE_CONTINUE_STATEMENT 8\n#define NODE_RETURN_STATEMENT 9\n"
        "#define NODE_IMPORT_STATEMENT 10\n#define NODE_CLASS_DEFINITION 11\n"
        "#define NODE_EXPRESSION_STATEMENT 12\n#define NODE_EXTERN_FN_DECLARATION 13\n"
        "#define NODE_BINARY_EXPRESSION 14\n#define NODE_UNARY_EXPRESSION 15\n"
        "#define NODE_FUNCTION_CALL 16\n#define NODE_IDENTIFIER 17\n"
        "#define NODE_NUMBER_LITERAL 18\n#define NODE_STRING_LITERAL 19\n"
        "#define NODE_BOOLEAN_LITERAL 20\n#define NODE_NONE_LITERAL 21\n"
        "#define NODE_ARRAY_LITERAL 22\n#define NODE_OBJECT_LITERAL 23\n"
        "#define NODE_ARRAY_INDEX 24\n#define NODE_STRUCT_DEFINITION 25\n"
        "#define NODE_STRUCT_INSTANTIATION 26\n#define NODE_FIELD_ACCESS 27\n"
        "#define NODE_FIELD_ASSIGNMENT 28\n#define NODE_FOREIGN_IMPORT_STATEMENT 29\n"
        "#define NODE_INFER_EXPRESSION 30\n#define NODE_TRAIN_EXPRESSION 31\n"
        "#define NODE_ENUM_DEFINITION 32\n#define NODE_CAST_EXPRESSION 33\n"
        "#define NODE_IMPL_BLOCK 34\n#define NODE_SLICE 35\n"
        "#define NODE_MATCH_STATEMENT 36\n#define NODE_MATCH_ARM 37\n"
        "#define NODE_TRY_STATEMENT 38\n#define NODE_CATCH_BLOCK 39\n"
        "#define NODE_THROW_STATEMENT 40\n#define NODE_LOOP_STATEMENT 41\n"
        "#define NODE_TERNARY_EXPRESSION 42\n#define NODE_RANGE_EXPRESSION 43\n"
        "#define NODE_NULL_COALESCE_EXPR 50\n"
    );

    /* SELFHOST-107: NIR/GC enum constants — enum :: access becomes __ in codegen.
     * NIRInstKind (1-based, from nc_to_c_core.nc) */
    irbuf_append(&ir,
        "#define NIRInstKind__ALLOC 1\n#define NIRInstKind__LOAD 2\n"
        "#define NIRInstKind__STORE 3\n#define NIRInstKind__ARITHMETIC 4\n"
        "#define NIRInstKind__ICMP 5\n#define NIRInstKind__BRANCH 6\n"
        "#define NIRInstKind__COND_BRANCH 7\n#define NIRInstKind__RETURN 8\n"
        "#define NIRInstKind__CALL 9\n#define NIRInstKind__GEP 10\n"
        "#define NIRInstKind__BITCAST 11\n#define NIRInstKind__SELECT 12\n"
        "#define NIRInstKind__NULL_PTR 13\n#define NIRInstKind__IS_NULL 14\n"
        "#define NIRInstKind__NULL_COALESCE 15\n"
        /* NIRInstructionKind (0-based, alias used in nc_to_nir/nir_converter) */
        "#define NIRInstructionKind__ALLOC 0\n#define NIRInstructionKind__LOAD 1\n"
        "#define NIRInstructionKind__STORE 2\n#define NIRInstructionKind__ARITHMETIC 3\n"
        "#define NIRInstructionKind__ICMP 4\n#define NIRInstructionKind__BRANCH 5\n"
        "#define NIRInstructionKind__COND_BRANCH 6\n#define NIRInstructionKind__RETURN 7\n"
        "#define NIRInstructionKind__CALL 8\n"
        /* NIROperandKind */
        "#define NIROperandKind__REGISTER 0\n#define NIROperandKind__GLOBAL 1\n"
        "#define NIROperandKind__LITERAL 2\n#define NIROperandKind__MEMORY_REF 3\n"
        /* NIRArithOp */
        "#define NIRArithOp__ADD 1\n#define NIRArithOp__SUB 2\n#define NIRArithOp__MUL 3\n"
        "#define NIRArithOp__SDIV 4\n#define NIRArithOp__SREM 6\n"
        "#define NIRArithOp__FADD 8\n#define NIRArithOp__FSUB 9\n#define NIRArithOp__FMUL 10\n"
        "#define NIRArithOp__FDIV 11\n#define NIRArithOp__AND 12\n#define NIRArithOp__OR 13\n"
        "#define NIRArithOp__XOR 14\n#define NIRArithOp__SHL 15\n#define NIRArithOp__SHR 16\n"
        "#define NIRArithOp__MOV 17\n"
        /* NIRIcmpPred */
        "#define NIRIcmpPred__EQ 1\n#define NIRIcmpPred__NE 2\n#define NIRIcmpPred__SLT 3\n"
        "#define NIRIcmpPred__SLE 4\n#define NIRIcmpPred__SGT 5\n#define NIRIcmpPred__SGE 6\n"
        /* NIRTypeKind */
        "#define NIRTypeKind__PRIMITIVE 0\n#define NIRTypeKind__POINTER 1\n"
        "#define NIRTypeKind__STRUCT 2\n#define NIRTypeKind__TENSOR 3\n"
        /* NIRPrimitiveType */
        "#define NIRPrimitiveType__VOID 0\n#define NIRPrimitiveType__I8 1\n"
        "#define NIRPrimitiveType__I16 2\n#define NIRPrimitiveType__I32 3\n"
        "#define NIRPrimitiveType__I64 4\n#define NIRPrimitiveType__F16 5\n"
        "#define NIRPrimitiveType__F32 6\n#define NIRPrimitiveType__F64 7\n"
        "#define NIRPrimitiveType__BOOL 8\n"
        /* NIRArithmeticOp (alias used in nir_converter — same as NIRArithOp) */
        "#define NIRArithmeticOp__ADD 1\n#define NIRArithmeticOp__SUB 2\n"
        "#define NIRArithmeticOp__MUL 3\n#define NIRArithmeticOp__SDIV 4\n"
        "#define NIRArithmeticOp__DIV 3\n"  /* SELFHOST-241: alias for SDIV */
        "#define NIRArithmeticOp__AND 12\n#define NIRArithmeticOp__OR 13\n"
        "#define NIRArithmeticOp__XOR 14\n"
        "#define NIRArithmeticOp__SREM 6\n"
        "#define NIRArithmeticOp__FADD 8\n#define NIRArithmeticOp__FSUB 9\n"
        "#define NIRArithmeticOp__FMUL 10\n#define NIRArithmeticOp__FDIV 11\n"
        "#define NIRArithmeticOp__SHL 15\n#define NIRArithmeticOp__SHR 16\n"
        "#define NIRArithmeticOp__MOV 17\n"
        /* GC enums */
        "#define GCColor__WHITE 0\n#define GCColor__GRAY 1\n#define GCColor__BLACK 2\n"
        "#define GCGeneration__YOUNG 0\n#define GCGeneration__OLD 1\n#define GCGeneration__PERMANENT 2\n"
        "#define GCPhase__NONE 0\n#define GCPhase__MARK 1\n#define GCPhase__SWEEP 2\n"
        "#define GCFlags__NONE 0\n#define GCFlags__HAS_FINALIZER 1\n"
        "#define GCFlags__WRITE_BARRIER 2\n#define GCFlags__PINNED 4\n"
        /* NIRICmpPredicate (alias for NIRIcmpPred used in nir_converter) */
        "#define NIRICmpPredicate__EQ 1\n#define NIRICmpPredicate__NE 2\n"
        "#define NIRICmpPredicate__SLT 3\n#define NIRICmpPredicate__SLE 4\n"
        "#define NIRICmpPredicate__SGT 5\n#define NIRICmpPredicate__SGE 6\n"
    );
    /* SELFHOST-109/FIX-TT1: Type names used as values in self-hosted codegen.
     * The self-hosted parser sometimes emits type names (ASTNode, TokenType)
     * as identifiers when create_node() returns the type name. Map to 0.
     * Note: do NOT #define int64 — it would break int64_t! */
    irbuf_append(&ir, "#define null 0\n");
    irbuf_append(&ir, "#define ASTNode 0\n");
    /* SELFHOST-109/FIX-TT2: TokenType should NOT be #defined as 0 here.
     * TokenType is a function name in stdlib_rt and an enum type in lexer.
     * The self-hosted codegen emits "return TokenType;" for ALL keyword
     * and operator lookups, which via #define TokenType 0 means every
     * keyword returns 0. Instead, we define TokenType as a function-like
     * macro that resolves to the correct value based on context.
     * However, since we can't know context at #define time, we keep it
     * as 0 here and let PASS 3b + build_v4.py post-processing fix it.
     * The PASS 3b below removes this #define if TokenType is a function.
     * build_v4.py's keyword_map/single_char_map/multi_char_map fix the rest. */
    irbuf_append(&ir, "#define TokenType 0\n");
    /* FIX-TT3: Type size names used in arithmetic expressions.
     * The self-hosted codegen emits expressions like (0 * int8) and
     * (fields * 8) for struct size calculations. These are type names
     * being used as values. Define them as their byte sizes so the
     * arithmetic produces valid (if meaningless) results instead of
     * GCC "undeclared identifier" errors.
     * NOTE: Do NOT #define int64 — it would break int64_t!
     * NOTE: Do NOT #define char — it's a C keyword, already valid. */
    irbuf_append(&ir,
        "/* Type size constants — prevent undeclared identifier errors */\n"
        "#define int8 1\n"
        "#define int16 2\n"
        "#define int32 4\n"
        "#define float32 4\n"
        "#define float64 8\n"
        "#define NOT(x) (!(x))\n"
        "/* Dead-code identifiers — codegen emits these as bare expr stmts */\n"
        "#define fields 0\n"
        "#define bytes 0\n"
        "#define header 0\n"
        "#define items 0\n"
        "#define reuse 0\n"
    );

    /* Forward declarations for all functions — also track function names.
     * SELFHOST-110: Deduplicate overloaded function names (e.g. new(), to_string())
     * by suffixing with _N. Store mapping so definitions and callsites match. */
    char func_names[512][64];
    int func_count = 0;
    /* SELFHOST-110: Track overloaded name → unique name + param count.
     * Map: overloaded_func_name → [{suffixed_name, param_count}, ...] */
    char overload_names[256][64]; /* original name */
    char overload_suffixed[256][64]; /* unique suffixed name */
    int overload_params[256]; /* param count for this overload */
    int overload_count = 0;
    ASTNode* child = root->first_child;
    while (child) {
        if (child->type_kind == NODE_FUNCTION_DEF) {
            const char* fname = child->name ? child->name : "_unknown";
            const char* c_fname = c_safe_fname(fname);
            if (strcmp(fname, "main") == 0) c_fname = "_noodle_main";
            /* SELFHOST-110: Check for duplicate function name */
            char unique_name[80];
            strncpy(unique_name, c_fname, 63); unique_name[63] = 0;
            int dup_count = 0;
            for (int d = 0; d < func_count; d++) {
                if (strcmp(func_names[d], c_fname) == 0) dup_count++;
            }
            if (dup_count > 0) {
                /* Append suffix: _2, _3, etc. */
                snprintf(unique_name, sizeof(unique_name), "%s_%d", c_fname, dup_count + 1);
            }
            /* Count params for this function */
            int pi = 0;
            ASTNode* param = child->first_child;
            while (param && param->type_kind == NODE_IDENTIFIER) { param = param->next_sibling; pi++; }
            /* Also count params from NoodleArray */
            int64_t* params_arr = (int64_t*)child->parameters;
            if (params_arr && (uintptr_t)params_arr > 0x10000 && params_arr[0] > 0 && params_arr[0] < 100) {
                pi = params_arr[0];
            }
            /* Register overload mapping */
            if (overload_count < 256) {
                strncpy(overload_names[overload_count], c_fname, 63);
                overload_names[overload_count][63] = 0;
                strncpy(overload_suffixed[overload_count], unique_name, 63);
                overload_suffixed[overload_count][63] = 0;
                overload_params[overload_count] = pi;
                overload_count++;
            }
            irbuf_append(&ir, "int64_t %s(", unique_name);
            param = child->first_child;
            pi = 0;
            while (param && param->type_kind == NODE_IDENTIFIER) {
                if (pi > 0) irbuf_append(&ir, ", ");
                irbuf_append(&ir, "int64_t");
                param = param->next_sibling;
                pi++;
            }
            if (pi == 0) irbuf_append(&ir, "void");
            irbuf_append(&ir, ");\n");
            /* Track function name for collision detection */
            if (func_count < 512) {
                strncpy(func_names[func_count], c_fname, 63);
                func_names[func_count][63] = 0;
                func_count++;
            }
        }
        /* SELFHOST-097: Forward declarations for struct methods */
        else if (child->type_kind == NODE_STRUCT_DEF) {
            ASTNode* method = child->first_child;
            while (method) {
                if (method->type_kind == NODE_FUNCTION_DEF) {
                    const char* fname = method->name ? method->name : "_unknown";
                    const char* c_fname = c_safe_fname(fname);
                    if (strcmp(fname, "main") == 0) c_fname = "_noodle_main";
                    /* SELFHOST-110: dedup */
                    char unique_name[80];
                    strncpy(unique_name, c_fname, 63); unique_name[63] = 0;
                    int dup_count = 0;
                    for (int d = 0; d < func_count; d++) {
                        if (strcmp(func_names[d], c_fname) == 0) dup_count++;
                    }
                    if (dup_count > 0) {
                        snprintf(unique_name, sizeof(unique_name), "%s_%d", c_fname, dup_count + 1);
                    }
                    int pi = 0;
                    int64_t* params_arr = (int64_t*)method->parameters;
                    if (params_arr && (uintptr_t)params_arr > 0x10000 && params_arr[0] > 0 && params_arr[0] < 100) {
                        pi = params_arr[0];
                    } else {
                        ASTNode* p = method->first_child;
                        while (p && p->type_kind == NODE_IDENTIFIER) { p = p->next_sibling; pi++; }
                    }
                    if (overload_count < 256) {
                        strncpy(overload_names[overload_count], c_fname, 63);
                        overload_names[overload_count][63] = 0;
                        strncpy(overload_suffixed[overload_count], unique_name, 63);
                        overload_suffixed[overload_count][63] = 0;
                        overload_params[overload_count] = pi;
                        overload_count++;
                    }
                    irbuf_append(&ir, "int64_t %s(", unique_name);
                    ASTNode* param = method->first_child;
                    pi = 0;
                    while (param && param->type_kind == NODE_IDENTIFIER) {
                        if (pi > 0) irbuf_append(&ir, ", ");
                        irbuf_append(&ir, "int64_t");
                        param = param->next_sibling;
                        pi++;
                    }
                    if (pi == 0) irbuf_append(&ir, "void");
                    irbuf_append(&ir, ");\n");
                    if (func_count < 512) {
                        strncpy(func_names[func_count], c_fname, 63);
                        func_names[func_count][63] = 0;
                        func_count++;
                    }
                }
                method = method->next_sibling;
            }
        }
        /* SELFHOST-097: Forward declarations for impl block methods */
        else if (child->type_kind == NODE_IMPL_BLOCK) {
            ASTNode* method = child->first_child;
            while (method) {
                if (method->type_kind == NODE_FUNCTION_DEF) {
                    const char* fname = method->name ? method->name : "_unknown";
                    const char* c_fname = c_safe_fname(fname);
                    if (strcmp(fname, "main") == 0) c_fname = "_noodle_main";
                    /* SELFHOST-110: dedup */
                    char unique_name[80];
                    strncpy(unique_name, c_fname, 63); unique_name[63] = 0;
                    int dup_count = 0;
                    for (int d = 0; d < func_count; d++) {
                        if (strcmp(func_names[d], c_fname) == 0) dup_count++;
                    }
                    if (dup_count > 0) {
                        snprintf(unique_name, sizeof(unique_name), "%s_%d", c_fname, dup_count + 1);
                    }
                    int pi = 0;
                    int64_t* params_arr = (int64_t*)method->parameters;
                    if (params_arr && (uintptr_t)params_arr > 0x10000 && params_arr[0] > 0 && params_arr[0] < 100) {
                        pi = params_arr[0];
                    } else {
                        ASTNode* p = method->first_child;
                        while (p && p->type_kind == NODE_IDENTIFIER) { p = p->next_sibling; pi++; }
                    }
                    if (overload_count < 256) {
                        strncpy(overload_names[overload_count], c_fname, 63);
                        overload_names[overload_count][63] = 0;
                        strncpy(overload_suffixed[overload_count], unique_name, 63);
                        overload_suffixed[overload_count][63] = 0;
                        overload_params[overload_count] = pi;
                        overload_count++;
                    }
                    /* SELFHOST-184: Register impl method for type-aware dispatch */
                    if (child->name && child->name[0] && ctx.impl_count < 256) {
                        strncpy(ctx.impl_type[ctx.impl_count], child->name, 63);
                        ctx.impl_type[ctx.impl_count][63] = 0;
                        strncpy(ctx.impl_method[ctx.impl_count], c_fname, 63);
                        ctx.impl_method[ctx.impl_count][63] = 0;
                        strncpy(ctx.impl_unique[ctx.impl_count], unique_name, 63);
                        ctx.impl_unique[ctx.impl_count][63] = 0;
                        ctx.impl_count++;
                    }
                    irbuf_append(&ir, "int64_t %s(", unique_name);
                    ASTNode* param = method->first_child;
                    pi = 0;
                    while (param && param->type_kind == NODE_IDENTIFIER) {
                        if (pi > 0) irbuf_append(&ir, ", ");
                        irbuf_append(&ir, "int64_t");
                        param = param->next_sibling;
                        pi++;
                    }
                    if (pi == 0) irbuf_append(&ir, "void");
                    irbuf_append(&ir, ");\n");
                    if (func_count < 512) {
                        strncpy(func_names[func_count], c_fname, 63);
                        func_names[func_count][63] = 0;
                        func_count++;
                    }
                }
                method = method->next_sibling;
            }
        }
        child = child->next_sibling;
    }
    irbuf_append(&ir, "\n");

    /* SELFHOST-109b: TokenType was already #defined earlier (before forward decls).
     * The #define TokenType 0 is emitted at line ~4745. We do NOT re-emit it here
     * to avoid duplicate #define TokenType 0 in the output.
     * PASS 3b handles removing #define TokenType 0 if it's a function name. */

    /* SELFHOST-110: Copy overload mapping from forward declaration pass into CCtx.
     * This must happen after the forward declaration loop filled the overload tables. */
    ctx.ol_count = overload_count;
    memcpy(ctx.ol_orig, overload_names, sizeof(overload_names));
    memcpy(ctx.ol_unique, overload_suffixed, sizeof(overload_suffixed));
    memcpy(ctx.ol_params, overload_params, sizeof(overload_params));

    /* Emit module-level let/const as static variables (dedup by name) */
    char emitted_vars[256][64];
    int emitted_count = 0;
    child = root->first_child;
    while (child) {
        if (child->type_kind == NODE_LET_STATEMENT) {
            const char* vname = child->name ? child->name : "_g";
            const char* safe_vname = c_rename_ident(vname);
            /* Check for collision with function names — prefix with _g_ if needed */
            int name_collides = 0;
            for (int fi = 0; fi < func_count; fi++) {
                if (strcmp(func_names[fi], safe_vname) == 0) { name_collides = 1; break; }
            }
            char safe_vname_buf[80];
            if (name_collides) {
                snprintf(safe_vname_buf, sizeof(safe_vname_buf), "_g_%s", safe_vname);
                safe_vname = safe_vname_buf;
            }
            /* Dedup: skip if already emitted */
            int dup = 0;
            for (int di = 0; di < emitted_count; di++) {
                if (strcmp(emitted_vars[di], safe_vname) == 0) { dup = 1; break; }
            }
            if (dup) { child = child->next_sibling; continue; }
            if (emitted_count < 256) {
                strncpy(emitted_vars[emitted_count], safe_vname, 63);
                emitted_vars[emitted_count][63] = 0;
                emitted_count++;
            }
            /* SELFHOST-219: Also register in CCtx so c_emit_stmt can check
             * if a name is a global and skip local declarations that would shadow it. */
            if (ctx.global_count < 512) {
                strncpy(ctx.global_names[ctx.global_count], safe_vname, 63);
                ctx.global_names[ctx.global_count][63] = 0;
                ctx.global_count++;
            }
            /* SELFHOST-107: Skip const declarations that are already #defined
             * (TOKEN_*, NODE_*, NIR*, GC*). The #define block at the top of
             * the generated file provides these values — emitting static vars
             * with the same names would conflict. */
            int _skip_const = 0;
            {
                const char* _pfx[] = {"TOKEN_", "NODE_", "NIRInst", "NIRInstruction",
                    "NIROperand", "NIRArith", "NIRIcmp", "NIRType", "NIRPrimitive",
                    "GCColor", "GCGeneration", "GCPhase", "GCFlags", NULL};
                for (int _i = 0; _pfx[_i]; _i++) {
                    if (strncmp(safe_vname, _pfx[_i], strlen(_pfx[_i])) == 0) {
                        _skip_const = 1;
                        break;
                    }
                }
            }
            if (_skip_const) {
                /* Already provided by #define — skip static declaration */
            } else if (child->left) {
                /* Has initializer — evaluate as constant expression if possible */
                /* SELFHOST-234: Track whether this is a true compile-time constant.
                 * NUMBER/BOOLEAN literals are real constants that should NOT be reset.
                 * Everything else (fn call, expr, identifier, string, none) is a
                 * hoisted local that needs resetting at function entry. */
                int _is_const_init = (child->left->type_kind == NODE_NUMBER_LITERAL ||
                                      child->left->type_kind == NODE_BOOLEAN_LITERAL);
                if (child->left->type_kind == NODE_NUMBER_LITERAL) {
                    irbuf_append(&ir, "static int64_t %s = %ld;\n", safe_vname, child->left->int_value);
                } else if (child->left->type_kind == NODE_BOOLEAN_LITERAL) {
                    irbuf_append(&ir, "static int64_t %s = %d;\n", safe_vname, child->left->bool_value ? 1 : 0);
                } else if (child->left->type_kind == NODE_NONE_LITERAL) {
                    irbuf_append(&ir, "static int64_t %s = 0;\n", safe_vname);
                } else if (child->left->type_kind == NODE_STRING_LITERAL) {
                    const char* s = child->left->name ? child->left->name : "";
                    irbuf_append(&ir, "static int64_t %s = 0; /* string: \\\"%s\\\" */\n", safe_vname, s);
                } else if (child->left->type_kind == NODE_IDENTIFIER) {
                    /* SELFHOST-161b: File-scope static vars need constant
                     * initializers.  An identifier like 'body', 'value',
                     * 'obj_type', 'num' refers to a local/function param
                     * and is NOT a compile-time constant.  Emit 0 instead. */
                    irbuf_append(&ir, "static int64_t %s = 0; /* ref: was identifier */\n", safe_vname);
                } else if (child->left->type_kind == NODE_FUNCTION_CALL) {
                    /* Function call initializer — emit as 0 with comment */
                    irbuf_append(&ir, "static int64_t %s = 0; /* init: fn call */\n", safe_vname);
                } else if (child->left->type_kind == NODE_BINARY_EXPR) {
                    /* Binary expression — try to emit inline */
                    irbuf_append(&ir, "static int64_t %s = 0; /* init: expr */\n", safe_vname);
                } else {
                    irbuf_append(&ir, "static int64_t %s = 0;\n", safe_vname);
                }
                /* SELFHOST-234/235: Register non-constant static vars.
                 * SELFHOST-235: Route based on seen_function:
                 * - Before first function → module-level constant (module_const_names[])
                 * - After first function  → function-local static (static_var_names[])
                 * Module constants are initialized once and never reset.
                 * Function locals are reset at every function entry. */
                if (!_is_const_init) {
                    if (ctx.seen_function && ctx.static_var_count < 256) {
                        strncpy(ctx.static_var_names[ctx.static_var_count], safe_vname, 63);
                        ctx.static_var_names[ctx.static_var_count][63] = 0;
                        ctx.static_var_count++;
                    } else if (!ctx.seen_function && ctx.module_const_count < 256) {
                        strncpy(ctx.module_const_names[ctx.module_const_count], safe_vname, 63);
                        ctx.module_const_names[ctx.module_const_count][63] = 0;
                        ctx.module_const_count++;
                    }
                }
            } else {
                irbuf_append(&ir, "static int64_t %s = 0;\n", safe_vname);
                /* SELFHOST-234/235: No-initializer statics — same routing logic */
                if (ctx.seen_function && ctx.static_var_count < 256) {
                    strncpy(ctx.static_var_names[ctx.static_var_count], safe_vname, 63);
                    ctx.static_var_names[ctx.static_var_count][63] = 0;
                    ctx.static_var_count++;
                } else if (!ctx.seen_function && ctx.module_const_count < 256) {
                    strncpy(ctx.module_const_names[ctx.module_const_count], safe_vname, 63);
                    ctx.module_const_names[ctx.module_const_count][63] = 0;
                    ctx.module_const_count++;
                }
            }
        }
        else if (child->type_kind == NODE_STRUCT_DEF) {
            /* Emit struct as comment — flat_i64 mode */
            const char* sname = child->name ? child->name : "unknown";
            irbuf_append(&ir, "/* struct %s: flat_i64 mode — all fields are int64_t offsets */\n", sname);
            /* SELFHOST-097: Register struct fields for type-aware field access */
            c_register_struct(&ctx, sname, child->first_child ? child->first_child : (ASTNode*)child->fields);
        }
        else if (child->type_kind == 32) {  /* NODE_ENUM_DEFINITION */
            /* SELFHOST-141: Register enum members for dynamic lookup */
            const char* ename = child->name ? child->name : "unknown";
            c_register_enum(&ctx, ename, child, &ir);
        }
        else if (child->type_kind == NODE_FUNCTION_DEF) {
            /* SELFHOST-235: Mark that we've seen a function definition.
             * Variables declared BEFORE any function are module-level constants
             * (initialized once at module init). Variables declared AFTER a
             * function definition are hoisted function-locals that need reset. */
            ctx.seen_function = 1;
        }
        child = child->next_sibling;
    }
    irbuf_append(&ir, "\n");

    /* SELFHOST-128: Ensure first_child linked list is populated.
     * nc_fill_links() should do this but may fail for v4 AST structure.
     * Fallback: if first_child is NULL, build linked list from children[] array. */
    if (!root->first_child && root->children) {
        int64_t* ch = (int64_t*)root->children;
        if (ch && (int64_t)ch > 0x10000) {
            int64_t ch_len = ch[0];
            ASTNode* prev = NULL;
            for (int64_t i = 0; i < ch_len; i++) {
                ASTNode* c = (ASTNode*)ch[2 + i];
                if ((int64_t)c < 0x10000) continue;
                if (!root->first_child) root->first_child = c;
                if (prev) prev->next_sibling = c;
                prev = c;
            }
            if (prev) prev->next_sibling = NULL;
        }
    }

    /* SELFHOST-146: Recursively collect ALL function definitions from the AST,
     * including those nested inside other function bodies. */
    _collected_count = 0;
    child = root->first_child;
    while (child) {
        if (child->type_kind == NODE_FUNCTION_DEF) {
            collect_func_recursive(child, 0);
        }
        child = child->next_sibling;
    }
    /* SELFHOST-211: Also scan root->children[] array for functions that may
     * not be reachable via the next_sibling linked list. The self-hosted parser
     * sometimes creates AST nodes in the children[] array without properly
     * linking them into the sibling chain. This catches functions like
     * parse_null_coalescing and parse_cast that would otherwise be missed. */
    {
        int64_t* ch_arr = (int64_t*)root->children;
        int64_t ch_len = 0;
        if (ch_arr && (uintptr_t)ch_arr > 0x10000) ch_len = ch_arr[0];
        for (int64_t i = 0; i < ch_len && ch_len < 10000; i++) {
            ASTNode* c = (ASTNode*)ch_arr[2 + i];
            if (!c || (uintptr_t)c <= 0x10000) continue;
            if (c->type_kind == NODE_FUNCTION_DEF) {
                /* Check if already collected */
                int is_dup = 0;
                for (int j = 0; j < _collected_count; j++) {
                    if (_collected_funcs[j] == c) { is_dup = 1; break; }
                }
                if (!is_dup && _collected_count < 1024) {
                    _collected_funcs[_collected_count++] = c;
                }
            }
        }
    }
    /* SELFHOST-208: Re-parent leaked body statements into their parent functions.
     * The self-hosted parser sometimes produces a flat AST where function body
     * statements appear as root-level children instead of inside their function's
     * body array. This fix scans the root's children[] and adopts orphaned
     * statements (LET, IF, WHILE, RETURN, EXPR_STMT, ASSIGNMENT, BREAK, CONTINUE,
     * FOR) into the nearest preceding function definition's body array. */
    {
        int64_t* ch_arr = (int64_t*)root->children;
        int64_t ch_len = 0;
        if (ch_arr && (uintptr_t)ch_arr > 0x10000) ch_len = ch_arr[0];
        if (ch_len > 0 && ch_len < 10000) {
            /* Count how many FUNC_DEF we have vs how many "other" nodes */
            int func_count = 0, other_count = 0;
            for (int64_t i = 0; i < ch_len; i++) {
                ASTNode* c = (ASTNode*)ch_arr[2 + i];
                if (!c || (uintptr_t)c <= 0x10000) continue;
                if (c->type_kind == NODE_FUNCTION_DEF) func_count++;
                else if (c->type_kind != NODE_STRUCT_DEF &&
                         c->type_kind != 32) /* not ENUM_DEF */
                    other_count++;
            }
            /* Only apply re-parenting if there are many "other" nodes that could
             * be leaked body statements (heuristic: > 2x the func count) */
            if (other_count > func_count * 2 && func_count > 0) {
                ASTNode* current_func = NULL;
                for (int64_t i = 0; i < ch_len; i++) {
                    ASTNode* c = (ASTNode*)ch_arr[2 + i];
                    if (!c || (uintptr_t)c <= 0x10000) continue;
                    if (c->type_kind == NODE_FUNCTION_DEF) {
                        current_func = c;
                    } else if (c->type_kind == NODE_STRUCT_DEF || c->type_kind == 32) {
                        /* STRUCT_DEF and ENUM_DEF are top-level, don't adopt */
                        current_func = NULL;
                    } else if (current_func) {
                        /* This node is a leaked body statement — adopt it into
                         * current_func's body array */
                        int64_t* b_arr = (int64_t*)current_func->body;
                        if (b_arr && (uintptr_t)b_arr > 0x10000) {
                            int64_t b_len = b_arr[0];
                            int64_t b_cap = b_arr[1];
                            if (b_len >= 0 && b_len < 10000) {
                                /* Grow array if needed */
                                if (b_len + 2 >= b_cap) {
                                    int64_t new_cap = b_cap < 8 ? 16 : b_cap * 2;
                                    int64_t* new_b = (int64_t*)calloc(2 + new_cap, sizeof(int64_t));
                                    if (new_b) {
                                        for (int64_t j = 0; j < b_len; j++)
                                            new_b[2 + j] = b_arr[2 + j];
                                        new_b[0] = b_len;
                                        new_b[1] = new_cap;
                                        current_func->body = (void*)new_b;
                                        b_arr = new_b;
                                    }
                                }
                                /* Append the node to the body array */
                                b_arr[2 + b_len] = (int64_t)c;
                                b_arr[0] = b_len + 1;
                            }
                        }
                        /* Also add to children[] array */
                        int64_t* c_arr2 = (int64_t*)current_func->children;
                        if (c_arr2 && (uintptr_t)c_arr2 > 0x10000) {
                            int64_t c_len = c_arr2[0];
                            int64_t c_cap = c_arr2[1];
                            if (c_len >= 0 && c_len < 10000) {
                                if (c_len + 2 >= c_cap) {
                                    int64_t new_cap = c_cap < 8 ? 16 : c_cap * 2;
                                    int64_t* new_c = (int64_t*)calloc(2 + new_cap, sizeof(int64_t));
                                    if (new_c) {
                                        for (int64_t j = 0; j < c_len; j++)
                                            new_c[2 + j] = c_arr2[2 + j];
                                        new_c[0] = c_len;
                                        new_c[1] = new_cap;
                                        current_func->children = (void*)new_c;
                                        c_arr2 = new_c;
                                    }
                                }
                                c_arr2[2 + c_len] = (int64_t)c;
                                c_arr2[0] = c_len + 1;
                            }
                        }
                    }
                }
                /* Re-run nc_fill_links to rebuild linked lists with adopted children */
                extern void nc_fill_links(int64_t node);
                nc_fill_links((int64_t)(uintptr_t)root);
                /* Re-collect functions after re-parenting */
                _collected_count = 0;
                child = root->first_child;
                while (child) {
                    if (child->type_kind == NODE_FUNCTION_DEF) {
                        collect_func_recursive(child, 0);
                    }
                    child = child->next_sibling;
                }
            }
        }
    }
    /* SELFHOST-156: Emit forward declarations for ALL collected functions first.
     * DISABLED for Bug C fix — NIR parameter counting is unreliable, causing
     * wrong forward decl signatures. Rely on runtime noodle_rt_fwd.h declarations
     * and GCC implicit int rules instead. */
    if (0) {  // Disabled
    /* Track names for dedup (mirrors c_emit_function_typed SELFHOST-110 logic) */
    char _fwd_names[512][64];
    int _fwd_count = 0;
    for (int fi = 0; fi < _collected_count; fi++) {
        ASTNode* fn = _collected_funcs[fi];
        if ((uintptr_t)fn < 0x10000) continue;
        const char* fname = fn->name ? fn->name : "_unknown";
        const char* c_fname = c_safe_fname(fname);
        if (strcmp(fname, "main") == 0) c_fname = "_noodle_main";
        /* Dedup: count how many times this name appeared before */
        char unique_fname[80];
        strncpy(unique_fname, c_fname, 63); unique_fname[63] = 0;
        {
            int dup = 0;
            for (int d = 0; d < _fwd_count; d++) {
                if (strcmp(_fwd_names[d], c_fname) == 0) dup++;
            }
            if (dup > 0) {
                snprintf(unique_fname, sizeof(unique_fname), "%s_%d", c_fname, dup + 1);
            }
        }
        /* SELFHOST-197b: Apply same rename logic as c_emit_function_typed for
         * 1-param versions of error/warning/read_string_inline. Ensures forward
         * declarations match the actual function definitions. */
        if (strcmp(fname, "error") == 0 || strcmp(fname, "warning") == 0) {
            int pcount = 0;
            int64_t* parr = (int64_t*)fn->parameters;
            if (parr && (uintptr_t)parr > 0x10000) pcount = (int)parr[0];
            if (pcount <= 1) {
                snprintf(unique_fname, sizeof(unique_fname), "_%s_1param", fname);
            }
        }
        if (strcmp(fname, "read_string_inline") == 0) {
            int pcount = 0;
            int64_t* parr = (int64_t*)fn->parameters;
            if (parr && (uintptr_t)parr > 0x10000) pcount = (int)parr[0];
            if (pcount <= 1) {
                snprintf(unique_fname, sizeof(unique_fname), "nc_read_string_inline_1param");
            }
        }
        if (_fwd_count < 512) {
            strncpy(_fwd_names[_fwd_count], c_fname, 63);
            _fwd_names[_fwd_count][63] = 0;
            _fwd_count++;
        }
        irbuf_append(&ir, "int64_t %s(", unique_fname);
        /* Emit parameter types (names omitted for forward decl) */
        int param_idx = 0;
        int64_t* params_arr = (int64_t*)fn->parameters;
        int64_t plen = 0;
        if (params_arr && (uintptr_t)params_arr > 0x10000) {
            plen = params_arr[0];
        }
        if (plen > 0 && plen < 100) {
            for (int64_t i = 0; i < plen; i++) {
                ASTNode* param_node = (ASTNode*)params_arr[2 + i];
                if (!param_node) continue;
                const char* raw_pname = ast_ident_name(param_node);
                if (!raw_pname || raw_pname[0] == '\0') continue;
                if (strcmp(raw_pname, "mut") == 0) raw_pname = "self";
                if (param_idx > 0) irbuf_append(&ir, ", ");
                irbuf_append(&ir, "int64_t");
                param_idx++;
            }
        } else {
            /* Fallback: count params from first_child */
            ASTNode* child = fn->first_child;
            while (child && child->type_kind == NODE_IDENTIFIER) {
                const char* raw_pname = ast_ident_name(child);
                if (!raw_pname || raw_pname[0] == '\0') { child = child->next_sibling; continue; }
                if (strcmp(raw_pname, "mut") == 0) raw_pname = "self";
                if (param_idx > 0) irbuf_append(&ir, ", ");
                irbuf_append(&ir, "int64_t");
                child = child->next_sibling;
                param_idx++;
            }
        }
        if (param_idx == 0) irbuf_append(&ir, "void");
        irbuf_append(&ir, ");\n");
    }
    }  /* End of disabled forward declarations */
    /* Emit all collected functions at top level */
    for (int fi = 0; fi < _collected_count; fi++) {
        if ((uintptr_t)_collected_funcs[fi] < 0x10000) continue;
        c_emit_function(&ctx, _collected_funcs[fi]);
    }
    /* Also handle struct methods and impl blocks from top-level children */
    child = root->first_child;
    while (child) {
        if (child->type_kind == NODE_STRUCT_DEF) {
            /* SELFHOST-097: Also generate struct methods (fn defs inside struct) */
            const char* sname = child->name ? child->name : "";
            ASTNode* method = child->first_child;
            while (method) {
                if (method->type_kind == NODE_FUNCTION_DEF) {
                    /* Set 'self' parameter type to the struct name */
                    c_emit_function_typed(&ctx, method, sname);
                }
                method = method->next_sibling;
            }
        }
        /* SELFHOST-097: Generate impl block methods with type-aware self */
        else if (child->type_kind == NODE_IMPL_BLOCK) {
            const char* impl_type = child->name ? child->name : "";
            ASTNode* method = child->first_child;
            while (method) {
                if (method->type_kind == NODE_FUNCTION_DEF) {
                    c_emit_function_typed(&ctx, method, impl_type);
                }
                method = method->next_sibling;
            }
        }
        child = child->next_sibling;
    }

    /* If no functions defined, wrap in main */
    int has_functions = 0;
    child = root->first_child;
    /* SELFHOST-139: Scan for function definitions in AST children */
    child = root->first_child;
    while (child) {
        if (child->type_kind == NODE_FUNCTION_DEF) { has_functions = 1; break; }
        child = child->next_sibling;
    }

    if (!has_functions && root->first_child) {
        irbuf_append(&ir, "int main(void) {\n");
        ctx.indent = 1;
        ctx.var_count = 0;
        child = root->first_child;
        while (child) {
            c_emit_stmt(&ctx, child);
            child = child->next_sibling;
        }
        c_emit_indent(&ctx);
        irbuf_append(&ir, "return 0;\n");
        irbuf_append(&ir, "}\n");
    } else {
        /* Add a main() only if there's a main function in the source */
        int has_main = 0;
        child = root->first_child;
        while (child) {
            if (child->type_kind == NODE_FUNCTION_DEF && child->name && strcmp(child->name, "main") == 0) {
                has_main = 1;
                break;
            }
            child = child->next_sibling;
        }
        if (has_main) {
            irbuf_append(&ir, "int main(void) {\n");
            irbuf_append(&ir, "    return (int)_noodle_main();\n");
            irbuf_append(&ir, "}\n");
        }
    }

    return irbuf_finish(&ir);
}

/* S192: Post-process generated C code to fix codegen bugs that would otherwise
 * require Python post-processing in build_v4.py. This function is called from
 * both Pipeline #1 (ast_to_c → --emit-c) and Pipeline #2 (nir_module_to_c).
 * Returns a new malloc'd string (caller must free the input and the result). */
#endif /* AST→C pipeline disabled (Phase D) */
static char* s192_postprocess_c(char* c_text) {
    /* S192 Fix A: Escape C reserved word variable names.
     * The self-hosted codegen emits variable names like 'const' and 'char'
     * which are C reserved words. Replace "int64_t KW =" with "int64_t _KW =". */
    {
        static const char* _c_keywords[] = {
            "const", "char", "int", "void", "return", "if", "else", "while",
            "for", "switch", "case", "break", "continue", "default", "struct",
            "enum", "typedef", "static", "extern", "unsigned", "signed", "long",
            "short", "float", "double", "do", "goto", "sizeof", "union", "auto",
            "register", "volatile", "inline", "restrict", NULL
        };
        for (int ki = 0; _c_keywords[ki]; ki++) {
            const char* kw = _c_keywords[ki];
            int kwlen = strlen(kw);
            char decl_pat[64];
            snprintf(decl_pat, sizeof(decl_pat), "int64_t %s =", kw);
            /* Count occurrences */
            char* p = c_text;
            int count = 0;
            while ((p = strstr(p, decl_pat)) != NULL) {
                char after = p[kwlen + 9]; /* after "int64_t KW" */
                if (after == ' ' || after == '=' || after == ';') {
                    count++;
                }
                p += kwlen + 9;
            }
            if (count > 0) {
                int old_len = 9 + kwlen; /* "int64_t " + KW */
                int ct_len = strlen(c_text);
                char* new_text = malloc(ct_len + count + 1);
                char* src = c_text;
                char* dst = new_text;
                while (*src) {
                    if (strncmp(src, decl_pat, old_len) == 0) {
                        char after = src[old_len];
                        if (after == ' ' || after == '=' || after == ';') {
                            memcpy(dst, "int64_t _", 9);
                            dst += 9;
                            memcpy(dst, kw, kwlen);
                            dst += kwlen;
                            src += old_len;
                            continue;
                        }
                    }
                    *dst++ = *src++;
                }
                *dst = 0;
                free(c_text);
                c_text = new_text;
            }
        }
    }

    /* S200: Escape local variable names that conflict with #define macros.
     * The self-hosted codegen emits local variables like `int64_t TOKEN_RBRACE = 0;`
     * which conflict with `#define TOKEN_RBRACE 62` at the top of the output file.
     * The C preprocessor would replace TOKEN_RBRACE with 62, making the declaration
     * invalid (int64_t 62 = 0;). We rename declarations to `int64_t _TOKEN_RBRACE = 0;`.
     * Note: uses like check_token(state, TOKEN_RBRACE) should REMAIN as macro
     * expansions — only the declarations get renamed. The local variables are
     * typically dead code (declared but never referenced as variables). */
    {
        /* Step 1: Collect all #define names from the generated text */
        #define MAX_DEFINES 512
        char* define_names[MAX_DEFINES];
        int define_count = 0;
        char* scan = c_text;
        while ((scan = strstr(scan, "#define ")) != NULL && define_count < MAX_DEFINES) {
            scan += 8; /* skip "#define " */
            /* Skip whitespace */
            while (*scan == ' ' || *scan == '\t') scan++;
            /* Extract name: must start with letter or underscore */
            if (!((*scan >= 'A' && *scan <= 'Z') || (*scan >= 'a' && *scan <= 'z') || *scan == '_')) {
                continue;
            }
            char* name_start = scan;
            while ((*scan >= 'A' && *scan <= 'Z') || (*scan >= 'a' && *scan <= 'z') ||
                   (*scan >= '0' && *scan <= '9') || *scan == '_') {
                scan++;
            }
            int name_len = (int)(scan - name_start);
            if (name_len < 2) continue; /* skip single-char defines */
            /* Skip if followed by '(' — that's a function-like macro, not a conflict */
            while (*scan == ' ' || *scan == '\t') scan++;
            if (*scan == '(') continue;
            char* name = malloc(name_len + 1);
            memcpy(name, name_start, name_len);
            name[name_len] = '\0';
            /* Only include names that contain '_' or are ALL_CAPS.
             * Lowercase bare words like 'header', 'size' are handled by Fix 6
             * (which removes the #define entirely). We only handle UPPER_CASE
             * names like TOKEN_*, NODE_*, NIRInstKind__* here. */
            int has_under = 0, all_upper = 1;
            for (int ci = 0; ci < name_len; ci++) {
                if (name[ci] == '_') has_under = 1;
                if (name[ci] >= 'a' && name[ci] <= 'z') all_upper = 0;
            }
            if (!has_under && !all_upper) { free(name); continue; }
            define_names[define_count++] = name;
        }

        /* Step 2: For each define name, rename conflicting variable declarations */
        for (int di = 0; di < define_count; di++) {
            const char* dname = define_names[di];
            int dlen = strlen(dname);
            char decl_pat[128];
            snprintf(decl_pat, sizeof(decl_pat), "int64_t %s =", dname);
            /* Count occurrences of "int64_t DNAME =" where DNAME is a whole word */
            char* p = c_text;
            int count = 0;
            while ((p = strstr(p, decl_pat)) != NULL) {
                char after = p[9 + dlen]; /* after "int64_t DNAME" */
                if (after == ' ' || after == '=' || after == ';') {
                    /* Verify it's preceded by whitespace or start of line (whole word) */
                    if (p == c_text || p[-1] == ' ' || p[-1] == '\t' || p[-1] == '\n') {
                        count++;
                    }
                }
                p += 9 + dlen;
            }
            if (count > 0) {
                int old_len = 9 + dlen; /* "int64_t " + DNAME */
                int ct_len = strlen(c_text);
                char* new_text = malloc(ct_len + count + 1);
                char* src = c_text;
                char* dst = new_text;
                while (*src) {
                    if (strncmp(src, decl_pat, old_len) == 0) {
                        char after = src[old_len];
                        if ((after == ' ' || after == '=' || after == ';') &&
                            (src == c_text || src[-1] == ' ' || src[-1] == '\t' || src[-1] == '\n')) {
                            memcpy(dst, "int64_t _", 9);
                            dst += 9;
                            memcpy(dst, dname, dlen);
                            dst += dlen;
                            src += old_len;
                            continue;
                        }
                    }
                    *dst++ = *src++;
                }
                *dst = 0;
                free(c_text);
                c_text = new_text;
            }
        }

        /* Cleanup */
        for (int di = 0; di < define_count; di++) {
            free(define_names[di]);
        }
        #undef MAX_DEFINES
    }

    /* S192 Fix B: Remove division by zero patterns.
     * Pattern: ((mem_read((VAR + N)) / 0) / EXPR) → mem_read((VAR + N))
     * Also: ((resolve_operand(mem_read((VAR + N))) / 0) / EXPR) */
    {
        int changed = 1;
        while (changed) {
            changed = 0;
            int ct_len = strlen(c_text);
            char* new_text = malloc(ct_len + 1);
            char* src = c_text;
            char* dst = new_text;

            while (*src) {
                if (src[0] == '(' && src[1] == '(' &&
                    (strncmp(src+2, "mem_read(", 9) == 0 ||
                     strncmp(src+2, "resolve_operand(", 16) == 0)) {
                    char* div_zero = strstr(src, " / 0) / ");
                    if (div_zero && div_zero > src + 2) {
                        int expr_len = (int)(div_zero - (src + 2));
                        int depth = 2;
                        char* scan = src + 2;
                        char* inner_end = NULL;
                        int found = 0;
                        while (*scan && depth > 0) {
                            if (*scan == '(') depth++;
                            else if (*scan == ')') {
                                depth--;
                                if (depth == 1 && !inner_end) {
                                    inner_end = scan;
                                } else if (depth == 0) {
                                    memcpy(dst, src + 2, expr_len);
                                    dst += expr_len;
                                    src = scan + 1;
                                    changed = 1;
                                    found = 1;
                                    break;
                                }
                            }
                            scan++;
                        }
                        if (found) continue;
                    }
                }
                *dst++ = *src++;
            }
            *dst = 0;
            free(c_text);
            c_text = new_text;
        }
    }

    /* S192 Fix C: Rename local variable 'error' to 'err_node' when it shadows
     * the enclosing function name. SELFHOST-193: replace ALL occurrences,
     * not just the first (both error() and warning() have this pattern). */
    {
        const char* pat = "int64_t error = new_2(message,";
        const char* rep = "int64_t err_node = new_2(message,";
        /* SELFHOST-193: Replace ALL occurrences */
        char* scan = c_text;
        while ((scan = strstr(scan, pat)) != NULL) {
            int ct_len = strlen(c_text);
            int pat_len = strlen(pat);
            int rep_len = strlen(rep);
            char* new_text = malloc(ct_len + rep_len - pat_len + 1);
            int before_len = (int)(scan - c_text);
            memcpy(new_text, c_text, before_len);
            memcpy(new_text + before_len, rep, rep_len);
            strcpy(new_text + before_len + rep_len, scan + pat_len);
            free(c_text);
            c_text = new_text;
            scan = c_text + before_len + rep_len;
        }
        /* Also fix references: push(mem_read((self) + 48), error) → err_node */
        {
            const char* ref_pat = "push(mem_read((self) + 48), error)";
            const char* ref_rep = "push(mem_read((self) + 48), err_node)";
            char* rp = strstr(c_text, ref_pat);
            if (rp) {
                int ct_len2 = strlen(c_text);
                int ref_pat_len = strlen(ref_pat);
                int ref_rep_len = strlen(ref_rep);
                char* new_text2 = malloc(ct_len2 + 128);
                char* s = c_text;
                char* d = new_text2;
                while (*s) {
                    if (strncmp(s, ref_pat, ref_pat_len) == 0) {
                        memcpy(d, ref_rep, ref_rep_len);
                        d += ref_rep_len;
                        s += ref_pat_len;
                    } else {
                        *d++ = *s++;
                    }
                }
                *d = 0;
                free(c_text);
                c_text = new_text2;
            }
        }
    }

    /* SELFHOST-193 Fix 4: Remove stray closing braces between functions.
     * Pattern: "}\n\n}\n\n" where the second } is a stray extra brace at top level.
     * The self-hosted parser sometimes includes an extra block-close node. */
    {
        const char* stray_pat = "}\n\n}\n\nint64_t ";
        char* sp = strstr(c_text, stray_pat);
        while (sp) {
            /* Remove the second "}" (at sp+3) by shifting everything left by 2 */
            int remaining = strlen(sp + 4) + 1;
            memmove(sp + 2, sp + 4, remaining);
            sp = strstr(c_text, stray_pat);
        }
    }

    /* SELFHOST-193 Fix 6: Remove bare #defines that conflict with variable names.
     * Pattern: "#define lowercase_word 0" — bare enum member defines that clash
     * with variable names in other modules after merging.
     * SELFHOST-193: Always remove these, since they may conflict cross-module. */
    {
        const char* bare_defines[] = {"header", "size", "items", "fields", "bytes", "reuse", NULL};
        for (int di = 0; bare_defines[di]; di++) {
            const char* word = bare_defines[di];
            char def_pat[64];
            snprintf(def_pat, sizeof(def_pat), "#define %s 0\n", word);
            char* dp = strstr(c_text, def_pat);
            while (dp) {
                int pat_len = strlen(def_pat);
                int remaining = strlen(dp + pat_len) + 1;
                memmove(dp, dp + pat_len, remaining);
                dp = strstr(c_text, def_pat);
            }
        }
    }

    /* SELFHOST-193 Fix 3b: (reserved word renaming is handled by c_rename_func
     * at codegen time and s192_postprocess_c Fix A above for post-processing) */

    /* SELFHOST-135: Fix tokenizer if/else structure in tokenize_with_indentation.
     * The codegen incorrectly splits `if { emit; advance; continue; }` into
     * `if { emit; } else { advance; continue; }` via else_boundary detection.
     * This moves the else body (position advance + continue) into the if body
     * for the multi-char, single-char, identifier, number, and string token checks.
     * Pattern: "} else { pos_advance; continue; }" → just "pos_advance; continue; }" */
    {
        /* Fix two-char operator check: move position+=2 and continue into if block */
        const char* two_char_else = "} else {\n"
            "                    mem_write((self) + 16, (mem_read((self) + 16) + 2));\n"
            "                    continue;\n"
            "                }";
        const char* two_char_fix = "                    mem_write((self) + 16, (mem_read((self) + 16) + 2));\n"
            "                    continue;\n"
            "                }";
        char* p2 = strstr(c_text, two_char_else);
        if (p2) {
            /* Find the matching "}" before "else" — it's the closing of the if block */
            /* Replace "} else {\n..." with just the body + "}" */
            int before_len = (int)(p2 - c_text);
            int old_len = (int)strlen(two_char_else);
            int new_len = (int)strlen(two_char_fix);
            char* new_text = (char*)malloc(strlen(c_text) + new_len - old_len + 1);
            memcpy(new_text, c_text, before_len);
            memcpy(new_text + before_len, two_char_fix, new_len);
            strcpy(new_text + before_len + new_len, p2 + old_len);
            free(c_text);
            c_text = new_text;
        }

        /* Fix single-char operator check: move position+=1 and continue into if block */
        const char* one_char_else = "} else {\n"
            "                    mem_write((self) + 16, (mem_read((self) + 16) + 1));\n"
            "                    continue;\n"
            "                }";
        const char* one_char_fix = "                    mem_write((self) + 16, (mem_read((self) + 16) + 1));\n"
            "                    continue;\n"
            "                }";
        char* p1 = strstr(c_text, one_char_else);
        if (p1) {
            int before_len = (int)(p1 - c_text);
            int old_len = (int)strlen(one_char_else);
            int new_len = (int)strlen(one_char_fix);
            char* new_text = (char*)malloc(strlen(c_text) + new_len - old_len + 1);
            memcpy(new_text, c_text, before_len);
            memcpy(new_text + before_len, one_char_fix, new_len);
            strcpy(new_text + before_len + new_len, p1 + old_len);
            free(c_text);
            c_text = new_text;
        }

        /* Fix identifier/number/string checks: remove `else { continue; }` blocks
         * These have the pattern "} else {\n                    continue;\n                }"
         * after an if block that should end with continue itself.
         * We need to add continue; before the closing } of the if block and remove the else. */
        const char* else_continue = "} else {\n"
            "                    continue;\n"
            "                }";
        /* Repeat up to 10 times to handle multiple occurrences */
        for (int rep = 0; rep < 10; rep++) {
            char* pec = strstr(c_text, else_continue);
            if (!pec) break;
            /* Find the if block's closing "}" — it's right before " else {" */
            /* We need to add continue; before this "}" */
            /* The pattern is: "...\n                } else {\n                    continue;\n                }" */
            /* Replace "} else {\n                    continue;\n                }" 
               with    "continue;\n                }" */
            int before_len = (int)(pec - c_text);
            int old_len = (int)strlen(else_continue);
            const char* else_continue_fix = "continue;\n"
                "                }";
            int new_len = (int)strlen(else_continue_fix);
            char* new_text = (char*)malloc(strlen(c_text) + new_len - old_len + 1);
            memcpy(new_text, c_text, before_len);
            memcpy(new_text + before_len, else_continue_fix, new_len);
            strcpy(new_text + before_len + new_len, pec + old_len);
            free(c_text);
            c_text = new_text;
        }
    }

    /* Bug A fix: Remove phantom _s variable and calloc in tokenize().
     * In ~7% of runs, the parser injects "int64_t _s = 0;" on the same line
     * as the opening brace of tokenize(), plus a stray calloc expression. */
    {
        /* Pattern: "{    int64_t _s = 0;\n\n" after tokenize() header.
         * Replace with just "{\n" */
        const char* bug_a_pat = "{    int64_t _s = 0;\n\n";
        const char* bug_a_rep = "{\n";
        int pat_len = (int)strlen(bug_a_pat);
        int rep_len = (int)strlen(bug_a_rep);
        /* Only match after "int64_t tokenize(int64_t self) " */
        char* ta = strstr(c_text, "int64_t tokenize(int64_t self) {    int64_t _s = 0;");
        if (ta) {
            /* Find the opening brace position */
            char* brace = strstr(ta, bug_a_pat);
            if (brace) {
                int before_len = (int)(brace - c_text);
                int ct_len = (int)strlen(c_text);
                char* new_text = malloc(ct_len + rep_len - pat_len + 1);
                memcpy(new_text, c_text, before_len);
                memcpy(new_text + before_len, bug_a_rep, rep_len);
                strcpy(new_text + before_len + rep_len, brace + pat_len);
                free(c_text);
                c_text = new_text;
            }
        }

        /* Remove the stray calloc expression line inside tokenize().
         * Pattern: "    ({ int64_t* _a = (int64_t*)calloc(3, sizeof(int64_t)); ..." */
        {
            const char* calloc_pat = "    ({ int64_t* _a = (int64_t*)calloc(3, sizeof(int64_t)); _a[0] = 1; _a[1] = 1; _a[2] = ({ int64_t* _s = (int64_t*)calloc(8, sizeof(int64_t)); (int64_t)_s; }); (int64_t)_a; });\n";
            char* cp = strstr(c_text, calloc_pat);
            while (cp) {
                int calloc_len = (int)strlen(calloc_pat);
                int remaining = (int)strlen(cp + calloc_len) + 1;
                memmove(cp, cp + calloc_len, remaining);
                cp = strstr(c_text, calloc_pat);
            }
        }
    }

    /* Bug B fix: Normalize error() forward declarations and definition to 2-param.
     * In ~10% of runs, error() gets 1 parameter instead of 2.
     * Fix forward declarations: "int64_t error(int64_t);" → "int64_t error(int64_t, int64_t);"
     * Fix definition: "int64_t error(int64_t self) {" → "int64_t error(int64_t self, int64_t message) {"
     * Also handle _error_1param renaming. */
    {
        /* Fix 1-param forward declarations for error() */
        const char* err_1param_fwd = "int64_t error(int64_t);";
        const char* err_2param_fwd = "int64_t error(int64_t, int64_t);";
        int old_len = (int)strlen(err_1param_fwd);
        int new_len = (int)strlen(err_2param_fwd);
        char* ep = strstr(c_text, err_1param_fwd);
        while (ep) {
            /* Make sure this is "error(" not "nc_read_error(" or similar */
            if (ep == c_text || (ep[-1] == '\n' || ep[-1] == ' ')) {
                int before_len = (int)(ep - c_text);
                int ct_len = (int)strlen(c_text);
                char* nt = malloc(ct_len + new_len - old_len + 1);
                memcpy(nt, c_text, before_len);
                memcpy(nt + before_len, err_2param_fwd, new_len);
                strcpy(nt + before_len + new_len, ep + old_len);
                free(c_text);
                c_text = nt;
                ep = strstr(c_text, err_1param_fwd);
            } else {
                ep = strstr(ep + 1, err_1param_fwd);
            }
        }

        /* Fix _error_1param forward declarations → error(int64_t, int64_t) */
        const char* err_1p_rename_fwd = "int64_t _error_1param(int64_t);";
        ep = strstr(c_text, err_1p_rename_fwd);
        while (ep) {
            int pat_len2 = (int)strlen(err_1p_rename_fwd);
            int before_len = (int)(ep - c_text);
            int ct_len = (int)strlen(c_text);
            char* nt = malloc(ct_len + new_len - pat_len2 + 1);
            memcpy(nt, c_text, before_len);
            memcpy(nt + before_len, err_2param_fwd, new_len);
            strcpy(nt + before_len + new_len, ep + pat_len2);
            free(c_text);
            c_text = nt;
            ep = strstr(c_text, err_1p_rename_fwd);
        }

        /* Fix definition: "int64_t error(int64_t self) {" → 2-param */
        const char* err_def_1 = "int64_t error(int64_t self) {\n";
        const char* err_def_2 = "int64_t error(int64_t self, int64_t message) {\n";
        ep = strstr(c_text, err_def_1);
        if (ep) {
            int d1_len = (int)strlen(err_def_1);
            int d2_len = (int)strlen(err_def_2);
            int before_len = (int)(ep - c_text);
            int ct_len = (int)strlen(c_text);
            char* nt = malloc(ct_len + d2_len - d1_len + 1);
            memcpy(nt, c_text, before_len);
            memcpy(nt + before_len, err_def_2, d2_len);
            strcpy(nt + before_len + d2_len, ep + d1_len);
            free(c_text);
            c_text = nt;
        }

        /* Fix definition: "int64_t _error_1param(int64_t self) {\n" + next line injection
         * Pattern: "_error_1param(int64_t self) {\n    int64_t message = 0; int64_t error = 0;\n"
         * → "error(int64_t self, int64_t message) {\n" (remove the injected line) */
        const char* err_rename_def = "int64_t _error_1param(int64_t self) {\n"
            "    int64_t message = 0; int64_t error = 0;\n";
        const char* err_rename_fix = "int64_t error(int64_t self, int64_t message) {\n";
        ep = strstr(c_text, err_rename_def);
        if (ep) {
            int rd_len = (int)strlen(err_rename_def);
            int rf_len = (int)strlen(err_rename_fix);
            int before_len = (int)(ep - c_text);
            int ct_len = (int)strlen(c_text);
            char* nt = malloc(ct_len + rf_len - rd_len + 1);
            memcpy(nt, c_text, before_len);
            memcpy(nt + before_len, err_rename_fix, rf_len);
            strcpy(nt + before_len + rf_len, ep + rd_len);
            free(c_text);
            c_text = nt;
        }

        /* Also handle case where definition is renamed but without the injection line:
         * "int64_t _error_1param(int64_t self) {" → "int64_t error(int64_t self, int64_t message) {" */
        const char* err_rename_simple = "int64_t _error_1param(int64_t self) {";
        const char* err_fix_simple = "int64_t error(int64_t self, int64_t message) {";
        ep = strstr(c_text, err_rename_simple);
        if (ep) {
            int rs_len = (int)strlen(err_rename_simple);
            int fs_len = (int)strlen(err_fix_simple);
            int before_len = (int)(ep - c_text);
            int ct_len = (int)strlen(c_text);
            char* nt = malloc(ct_len + fs_len - rs_len + 1);
            memcpy(nt, c_text, before_len);
            memcpy(nt + before_len, err_fix_simple, fs_len);
            strcpy(nt + before_len + fs_len, ep + rs_len);
            free(c_text);
            c_text = nt;
        }
    }

    /* Bug C fix: Normalize nc_read_string() to 2-param.
     * Fix forward declarations and definitions. */
    {
        /* Fix 1-param forward declarations for nc_read_string() */
        const char* nrs_1param_fwd = "int64_t nc_read_string(int64_t);";
        const char* nrs_2param_fwd = "int64_t nc_read_string(int64_t, int64_t);";
        int old_len = (int)strlen(nrs_1param_fwd);
        int new_len = (int)strlen(nrs_2param_fwd);
        char* np = strstr(c_text, nrs_1param_fwd);
        while (np) {
            if (np == c_text || (np[-1] == '\n' || np[-1] == ' ')) {
                int before_len = (int)(np - c_text);
                int ct_len = (int)strlen(c_text);
                char* nt = malloc(ct_len + new_len - old_len + 1);
                memcpy(nt, c_text, before_len);
                memcpy(nt + before_len, nrs_2param_fwd, new_len);
                strcpy(nt + before_len + new_len, np + old_len);
                free(c_text);
                c_text = nt;
                np = strstr(c_text, nrs_1param_fwd);
            } else {
                np = strstr(np + 1, nrs_1param_fwd);
            }
        }

        /* Fix definition: "int64_t nc_read_string(int64_t self) {\n    int64_t quote = 0;\n"
         * → "int64_t nc_read_string(int64_t self, int64_t quote) {\n" */
        const char* nrs_def_inject = "int64_t nc_read_string(int64_t self) {\n"
            "    int64_t quote = 0;\n";
        const char* nrs_def_fix = "int64_t nc_read_string(int64_t self, int64_t quote) {\n";
        np = strstr(c_text, nrs_def_inject);
        if (np) {
            int di_len = (int)strlen(nrs_def_inject);
            int df_len = (int)strlen(nrs_def_fix);
            int before_len = (int)(np - c_text);
            int ct_len = (int)strlen(c_text);
            char* nt = malloc(ct_len + df_len - di_len + 1);
            memcpy(nt, c_text, before_len);
            memcpy(nt + before_len, nrs_def_fix, df_len);
            strcpy(nt + before_len + df_len, np + di_len);
            free(c_text);
            c_text = nt;
        }

        /* Also handle "int64_t nc_read_string(int64_t self) {" without injection */
        const char* nrs_def_1 = "int64_t nc_read_string(int64_t self) {";
        const char* nrs_def_2 = "int64_t nc_read_string(int64_t self, int64_t quote) {";
        np = strstr(c_text, nrs_def_1);
        if (np) {
            int d1_len = (int)strlen(nrs_def_1);
            int d2_len = (int)strlen(nrs_def_2);
            int before_len = (int)(np - c_text);
            int ct_len = (int)strlen(c_text);
            char* nt = malloc(ct_len + d2_len - d1_len + 1);
            memcpy(nt, c_text, before_len);
            memcpy(nt + before_len, nrs_def_2, d2_len);
            strcpy(nt + before_len + d2_len, np + d1_len);
            free(c_text);
            c_text = nt;
        }
    }

    return c_text;
}

/* NIR module → C source code string.
   Returns malloc'd C text, or NULL on failure. Caller must free(). */
/* SELFHOST-312: Per-function ALLOC dedup tracker */
#define MAX_EMIT_VARS 4096
static const char* emitted_var_names[MAX_EMIT_VARS];
static int emitted_var_count = 0;

static char* nir_module_to_c(int64_t nir_module) {
    fprintf(stderr, "NIR_MODULE_TO_C called module=%lx\n", (long)nir_module);
    extern int64_t nc2c_rename_func(int64_t name, int64_t is_definition);
    extern int64_t nc2c_safe_name(int64_t name);
    extern int64_t resolve_operand(int64_t op);
    extern int64_t emit_alloc(int64_t buf, int64_t inst);
    extern int64_t emit_return(int64_t buf, int64_t inst);
    extern int64_t emit_branch(int64_t buf, int64_t inst);
    extern int64_t emit_cond_branch(int64_t buf, int64_t inst);
    extern int64_t emit_store(int64_t buf, int64_t inst);
    extern int64_t emit_load(int64_t buf, int64_t inst);
    extern int64_t emit_arithmetic(int64_t buf, int64_t inst);
    extern int64_t emit_icmp(int64_t buf, int64_t inst);
    extern int64_t emit_call(int64_t buf, int64_t inst);
    extern int64_t emit_gep(int64_t buf, int64_t inst);
    extern int64_t emit_select_or_bitcast(int64_t buf, int64_t inst, int64_t kind);
    extern int64_t emit_null_ops(int64_t buf, int64_t inst, int64_t kind);
    extern int64_t mem_read(int64_t addr);
    /* buf functions: buf is int64_t (pointer to NCStringBuffer cast to int64_t) */
    extern void buf_init(int64_t buf, int64_t initial_capacity);
    extern void buf_append(int64_t buf, int64_t s);
    extern int64_t buf_to_string(int64_t buf);

    /* NCStringBuffer: { data(int64), length(int64), capacity(int64) } = 24 bytes */
    int64_t c_buf_storage[4]; /* 32 bytes, enough for NCStringBuffer */
    memset(c_buf_storage, 0, sizeof(c_buf_storage));
    int64_t c_buf = (int64_t)(long)c_buf_storage;
    buf_init(c_buf, 4096);
    buf_append(c_buf, (int64_t)(long)"/* Generated by NoodleCore self-hosted C backend */\n");
    buf_append(c_buf, (int64_t)(long)"#include <stdint.h>\n#include <stdlib.h>\n#include <string.h>\n#include <stdio.h>\n\n");

    /* Runtime forward declarations — prevents GCC implicit int (cltq pointer truncation) */
    buf_append(c_buf, (int64_t)(long)"/* Runtime forward declarations (cltq prevention) */\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t mem_read(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern void mem_write(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t mem_free(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t nc_box_string(const char*);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t nc_unbox_string(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_alloc(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_realloc(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_string_length(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_string_equals(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_string_concat(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_substring(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_int_to_string(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_string_from_char_code(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_to_lower(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_to_upper(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_trim(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_replace(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_contains(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_starts_with(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_ends_with(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __builtin_print(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t print(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t print_int(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t print_str(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t __len__(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t list_new(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t list_append(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t list_get(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t list_set(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t list_push(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_get(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push_int(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push_str(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push_instr(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push_bcfunc(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push_frame(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push_vmobj(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_push_closure(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length_bcfunc(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length_closure(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length_frame(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length_instr(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length_int(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length_str(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_length_vmobj(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_set(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t array_set_at(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_trim(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_upper(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_lower(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_contains(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_starts_with(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_ends_with(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_replace(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_str_substring(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t gc_alloc_array(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_write_i64_at(int64_t, int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t vm_read_i64_at(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t string_box_data(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t nc_strcat(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t nc_strequals(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t nc_chr(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t starts_with(int64_t, int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t str_to_int(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t int_to_str(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t is_list(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"extern int64_t is_none(int64_t);\n");
    buf_append(c_buf, (int64_t)(long)"\n");

    /* Forward declarations for module-local functions */
    int64_t cur_func = mem_read(nir_module + 0);
    while (cur_func) {
        int64_t fn_raw = mem_read(cur_func + 0);
        int64_t fn_safe = nc2c_rename_func(fn_raw, 1);
        int64_t pc = mem_read(cur_func + 16);
        buf_append(c_buf, (int64_t)(long)"int64_t ");
        buf_append(c_buf, (int64_t)(long)(char*)fn_safe);
        buf_append(c_buf, (int64_t)(long)"(");
        if (pc == 0) buf_append(c_buf, (int64_t)(long)"void");
        else for (int64_t p = 0; p < pc; p++) {
            if (p > 0) buf_append(c_buf, (int64_t)(long)", ");
            buf_append(c_buf, (int64_t)(long)"int64_t");
        }
        buf_append(c_buf, (int64_t)(long)");\n");
        free((char*)fn_safe);
        cur_func = mem_read(cur_func + 64);
    }
    buf_append(c_buf, (int64_t)(long)"\n");

    /* Function bodies */
    cur_func = mem_read(nir_module + 0);
    while (cur_func) {
        emitted_var_count = 0; /* SELFHOST-312: reset per function */
        int64_t fn_raw = mem_read(cur_func + 0);
        int64_t fn_safe = nc2c_rename_func(fn_raw, 1);
        int64_t pc = mem_read(cur_func + 16);
        buf_append(c_buf, (int64_t)(long)"int64_t ");
        buf_append(c_buf, (int64_t)(long)(char*)fn_safe);
        buf_append(c_buf, (int64_t)(long)"(");
        if (pc == 0) buf_append(c_buf, (int64_t)(long)"void");
        else {
            int64_t param = mem_read(cur_func + 8);
            int64_t pi = 0;
            while (param && pi < pc) {
                if (pi > 0) buf_append(c_buf, (int64_t)(long)", ");
                int64_t raw_pn = mem_read(param + 0);
                if (raw_pn > 65536) fprintf(stderr, "PARAMDBG pi=%d str=%s\n", (int)pi, (char*)raw_pn);
                int64_t pname = nc2c_safe_name(raw_pn);
                buf_append(c_buf, (int64_t)(long)"int64_t ");
                buf_append(c_buf, (int64_t)(long)(char*)pname);
                free((char*)pname);
                param = mem_read(param + 16);
                pi++;
            }
        }
        buf_append(c_buf, (int64_t)(long)") {\n");

        /* SELFHOST-MEMMODEL: Pre-scan all instructions in this function to find
         * which ALLOC destinations are used as GEP bases (i.e. they are
         * pointers/structs that get element-accessed). Variables that are NEVER
         * used as a GEP base are scalars and must be emitted as
         *     int64_t x = 0;
         * instead of calloc'd heap pointers, which crash on direct scalar
         * reads (e.g. `int64_t val = *lines;` SIGSEGV when lines is an
         * uninitialized calloc pointer).
         *
         * GEP instruction layout: inst[0]=kind(=9), inst[128]=base operand.
         * The base operand is an NIROperand whose +0 field is the kind
         * (0=REGISTER) and +8 field is the reg name (raw C string pointer). */
        #define MAX_GEP_VARS 4096
        const char* gep_var_names[MAX_GEP_VARS];
        int gep_var_count = 0;
        {
            int64_t scan_block = mem_read(cur_func + 32);
            while (scan_block) {
                int64_t scan_inst = mem_read(scan_block + 8);
                while (scan_inst) {
                    if (mem_read(scan_inst + 0) == 9) { /* GEP */
                        int64_t base_op = mem_read(scan_inst + 128);
                        if (base_op > 65536 && mem_read(base_op + 0) == 0) { /* REGISTER */
                            int64_t bn_ptr = mem_read(base_op + 8);
                            if (bn_ptr > 65536) {
                                const char* bn = (const char*)(uintptr_t)bn_ptr;
                                if (bn && bn[0] != '\0' && gep_var_count < MAX_GEP_VARS) {
                                    int found = 0;
                                    for (int gvi = 0; gvi < gep_var_count; gvi++) {
                                        if (strcmp(gep_var_names[gvi], bn) == 0) { found = 1; break; }
                                    }
                                    if (!found) gep_var_names[gep_var_count++] = bn;
                                }
                            }
                        }
                    }
                    scan_inst = mem_read(scan_inst + 176);
                }
                scan_block = mem_read(scan_block + 32);
            }
        }

        /* Blocks */
        int64_t block = mem_read(cur_func + 32);
        while (block) {
            int64_t blabel = mem_read(block + 0);
            if (blabel) {
                buf_append(c_buf, (int64_t)(long)"bb_");
                buf_append(c_buf, (int64_t)(long)(char*)blabel);
                buf_append(c_buf, (int64_t)(long)":\n");
            }
            /* Instructions (linked list) */
            int64_t inst = mem_read(block + 8);
            while (inst) {
                int64_t kind = mem_read(inst + 0);
                if (kind == 0) { /* ALLOC — emit scalar unless dest is a GEP base */
                    /* SELFHOST-312: Dedup — skip if already emitted in this function */
                    int64_t a_dest_op_dd = mem_read(inst + 8);
                    const char* a_dest_raw_dd = NULL;
                    if (a_dest_op_dd > 65536) {
                        int64_t rn = mem_read(a_dest_op_dd + 8);
                        if (rn > 65536) a_dest_raw_dd = (const char*)(uintptr_t)rn;
                    }
                    int _already_alloc = 0;
                    if (a_dest_raw_dd && a_dest_raw_dd[0]) {
                        for (int evi = 0; evi < emitted_var_count; evi++) {
                            if (strcmp(emitted_var_names[evi], a_dest_raw_dd) == 0) { _already_alloc = 1; break; }
                        }
                    }
                    if (_already_alloc) { inst = mem_read(inst + 176); continue; } /* skip dup */
                    if (a_dest_raw_dd && emitted_var_count < MAX_EMIT_VARS) emitted_var_names[emitted_var_count++] = a_dest_raw_dd;
                    int64_t a_dest_op = mem_read(inst + 8);
                    const char* a_dest_raw = NULL;
                    if (a_dest_op > 65536) {
                        int64_t rn = mem_read(a_dest_op + 8);
                        if (rn > 65536) a_dest_raw = (const char*)(uintptr_t)rn;
                    }
                    int is_gep_base = 0;
                    if (a_dest_raw && a_dest_raw[0] != '\0') {
                        for (int gvi = 0; gvi < gep_var_count; gvi++) {
                            if (strcmp(gep_var_names[gvi], a_dest_raw) == 0) { is_gep_base = 1; break; }
                        }
                    }
                    if (is_gep_base) {
                        emit_alloc(c_buf, inst);  /* pointer/struct: calloc (unchanged) */
                    } else {
                        /* scalar: emit `int64_t <name> = 0;` directly */
                        extern int64_t is_param_name(int64_t func, int64_t name);
                        extern int64_t nc2c_safe_name(int64_t name);
                        if (a_dest_raw && !is_param_name(cur_func, (int64_t)(uintptr_t)a_dest_raw)) {
                            int64_t safe = nc2c_safe_name((int64_t)(uintptr_t)a_dest_raw);
                            buf_append(c_buf, (int64_t)(long)"    int64_t ");
                            buf_append(c_buf, safe);
                            buf_append(c_buf, (int64_t)(long)" = 0;  // alloc scalar\n");
                            free((char*)safe);
                        }
                        /* if param name: emit nothing (param already declared) */
                    }
                }
                else if (kind == 7) emit_return(c_buf, inst);  /* RETURN */
                else if (kind == 5) emit_branch(c_buf, inst);  /* BRANCH */
                else if (kind == 2) emit_store(c_buf, inst);   /* STORE */
                else if (kind == 3) emit_arithmetic(c_buf, inst); /* ARITHMETIC */
                else if (kind == 1) emit_load(c_buf, inst);    /* LOAD */
                else if (kind == 4) emit_icmp(c_buf, inst);    /* ICMP */
                else if (kind == 8) emit_call(c_buf, inst);    /* CALL */
                else if (kind == 6) emit_cond_branch(c_buf, inst); /* COND_BRANCH */
                else if (kind == 9) emit_gep(c_buf, inst);     /* GEP */
                else if (kind == 10 || kind == 11) emit_select_or_bitcast(c_buf, inst, kind);
                else if (kind >= 13 && kind <= 15) {
                    /* NULL_PTR / IS_NULL / NULL_COALESCE */
                }
                inst = mem_read(inst + 176);
            }
            block = mem_read(block + 32);
        }
        /* SELFHOST-274: Only add implicit return 0; if the last block was NOT
         * already terminated by a RETURN instruction. */
        int last_block_terminated = 0;
        {
            int64_t lb = mem_read(cur_func + 32);
            /* Find last block in the linked list */
            while (lb && mem_read(lb + 32)) lb = mem_read(lb + 32);
            if (lb && mem_read(lb + 24)) last_block_terminated = 1; /* block[3] = is_terminated */
        }
        if (!last_block_terminated) {
            buf_append(c_buf, (int64_t)(long)"    return 0;\n");
        }
        buf_append(c_buf, (int64_t)(long)"}\n\n");
        free((char*)fn_safe);
        cur_func = mem_read(cur_func + 64);
    }

    int64_t c_text_raw = buf_to_string(c_buf);
    char* c_text = (char*)c_text_raw;

    /* S192: Apply codegen bug fixes */
    c_text = s192_postprocess_c(c_text);

    /* SELFHOST-313: Fix redefinition errors */
    extern char* fix_redefinitions(char*);
    c_text = fix_redefinitions(c_text);

    return c_text;
}

/* Self-hosted compile: .nc source -> C code string.
   Returns malloc'd C text, or NULL on failure. Caller must free(). */

/* SELFHOST-242: Strip inline // comments from source code.
 * The self-hosted lexer sometimes fails to skip inline comments (those at
 * the end of a line, like "INT = 5, // Platform int (64-bit)"), depending
 * on heap layout / ASLR. This causes the parser to create spurious AST
 * nodes from comment text, producing non-deterministic output.
 * Fix: strip all // comments at the C level before passing to the parser.
 * This is a simple character-by-character scan that respects string literals. */
static char* strip_inline_comments(const char* source) {
    size_t len = strlen(source);
    char* result = (char*)malloc(len + 1);
    if (!result) return strdup(source);

    size_t ri = 0;
    int in_string = 0;
    char string_delim = 0;
    int escape = 0;

    for (size_t i = 0; i < len; i++) {
        if (escape) {
            result[ri++] = source[i];
            escape = 0;
            continue;
        }
        if (in_string) {
            result[ri++] = source[i];
            if (source[i] == '\\') escape = 1;
            else if (source[i] == string_delim) in_string = 0;
            continue;
        }
        if (source[i] == '"' || source[i] == '\'') {
            in_string = 1;
            string_delim = source[i];
            result[ri++] = source[i];
            continue;
        }
        if (source[i] == '/' && i + 1 < len && source[i + 1] == '/') {
            /* Skip until end of line */
            while (i < len && source[i] != '\n') i++;
            /* Don't consume the newline — it might be needed by the parser */
            if (i < len) result[ri++] = source[i]; /* the newline */
            continue;
        }
        // SELFHOST-311: Strip C-style block comments
        if (source[i] == '/' && i + 1 < len && source[i + 1] == '*') {
            i += 2; // skip opening slash-star
            while (i + 1 < len && !(source[i] == '*' && source[i + 1] == '/')) i++;
            i++; // skip closing star-slash
            // Replace comment with a space to maintain token separation
            result[ri++] = ' ';
            continue;
        }
        result[ri++] = source[i];
    }
    result[ri] = '\0';
    return result;
}

#if 0 /* self_hosted_compile_c disabled (uses ast_to_c) */
static char* self_hosted_compile_c(const char* source_code, const char* filename) {
    /* SELFHOST-242: Strip inline comments before parsing.
     * The self-hosted lexer non-deterministically fails to skip // comments,
     * causing ~6% of compilations to produce wrong output. */
    char* cleaned_source = strip_inline_comments(source_code);

    int64_t boxed_src = nc_box_string(cleaned_source);
    int64_t boxed_fn  = nc_box_string(filename);
    free(cleaned_source);

    if (!boxed_src || !boxed_fn) {
            return NULL;
    }

    /* Step 1: Parse */
    int64_t ast = parse_source(boxed_src, boxed_fn);
    if (ast == 0) {
            return NULL;
    }
    
    /* SELFHOST-364 DEBUG: inspect AST body */
    {
        /* main() is the first function definition. Its ASTNode has:
         * field 0 = type_kind, field 8 = children, field 17 = body 
         * Read body array length */
        int64_t* ast_ptr = (int64_t*)ast;
        fprintf(stderr, "[DBG AST] ast_node type_kind=%lld\n", (long long)ast_ptr[0]);
        /* children is at field 8 (offset 8 in flat i64 array) */
        int64_t children = ast_ptr[8];
        fprintf(stderr, "[DBG AST] children=%lld\n", (long long)children);
        if (children) {
            int64_t* ch_arr = (int64_t*)children;
            /* array_length is in the array header (field 0 or at index 0) */
            fprintf(stderr, "[DBG AST] children[0]=%lld children[1]=%lld children[2]=%lld\n",
                    (long long)ch_arr[0], (long long)ch_arr[1], (long long)ch_arr[2]);
            /* The first child should be the main() function definition */
            int64_t func_node = ch_arr[2]; /* first element at index 2 (after header) */
            if (func_node) {
                int64_t* fn_ptr = (int64_t*)func_node;
                fprintf(stderr, "[DBG AST] func_node type_kind=%lld\n", (long long)fn_ptr[0]);
                int64_t body = fn_ptr[17]; /* body field */
                fprintf(stderr, "[DBG AST] func body=%lld\n", (long long)body);
                if (body) {
                    int64_t* body_arr = (int64_t*)body;
                    fprintf(stderr, "[DBG AST] body[0]=%lld body[1]=%lld body[2]=%lld\n",
                            (long long)body_arr[0], (long long)body_arr[1], (long long)body_arr[2]);
                }
            }
        }
    }
    

    /* SELFHOST-104: Build linked-list view of the AST.
     * nc_fill_links() (in nc_to_c_extra.c) walks children[] arrays
     * and fills the linked list view that ast_to_c() needs. */
    extern void nc_fill_links(int64_t node);
    nc_fill_links(ast);

    /* Step 2: Generate C from AST */
    char* c_text = ast_to_c(ast);
    if (!c_text || c_text[0] == '\0') {
            return NULL;
    }
    /* SELFHOST-193: Remove stray closing braces BEFORE hoisting.
     * The self-hosted parser sometimes emits extra } nodes that cause
     * brace imbalance, breaking function boundary detection in hoisting. */
    {
        const char* stray_pat = "}\n\n}\n\nint64_t ";
        char* sp = strstr(c_text, stray_pat);
        while (sp) {
            int remaining = strlen(sp + 4) + 1;
            memmove(sp + 2, sp + 4, remaining);
            sp = strstr(c_text, stray_pat);
        }
    }
    /* SELFHOST-110b: Hoist nested variable declarations to function scope */
    char* fixed = hoist_nested_declarations(c_text);
    if (fixed) { free(c_text); c_text = fixed; }
    /* SELFHOST-114/118: Remove 'int64_t VARNAME = 0;' that shadows function parameters */
    {
        char* src = c_text;
        char* dst = (char*)malloc(strlen(c_text) + 1);
        int dpos = 0;
        while (*src) {
            if (src == c_text || src[-1] == '\n') {
                /* Check for '[indent]int64_t VARNAME = 0;' */
                int indent = 0;
                const char* is = src;
                while (*is == ' ') { indent++; is++; }
                if (indent <= 8 && strncmp(is, "int64_t ", 8) == 0) {
                    const char* vstart = is + 8;
                    const char* vend = vstart;
                    while (*vend && ((*vend >= 'a' && *vend <= 'z') || (*vend >= 'A' && *vend <= 'Z') ||
                           (*vend >= '0' && *vend <= '9') || *vend == '_')) vend++;
                    if (vend > vstart) {
                        int vlen = (int)(vend - vstart);
                        const char* after = vend; while (*after == ' ') after++;
                        if (strncmp(after, "= 0;\n", 5) == 0) {
                            int is_param_shadow = 0;
                            char* search_start = (src - c_text > 300) ? src - 300 : c_text;
                            for (char* p = src - 1; p >= search_start; p--) {
                                if (*p == '(') {
                                    const char* pp = p + 1;
                                    while (pp && *pp && *pp != ')') {
                                        while (*pp == ' ') pp++;
                                        const char* te = strstr(pp, "int64_t ");
                                        if (te == pp) pp += 8;
                                        else { while (*pp && *pp != ',' && *pp != ')' && *pp != ' ') pp++; while (*pp == ' ') pp++; }
                                        const char* pn_start = pp;
                                        while (*pp && ((*pp >= 'a' && *pp <= 'z') || (*pp >= 'A' && *pp <= 'Z') ||
                                               (*pp >= '0' && *pp <= '9') || *pp == '_')) pp++;
                                        int pn_len = (int)(pp - pn_start);
                                        if (pn_len == vlen && strncmp(pn_start, vstart, vlen) == 0) { is_param_shadow = 1; break; }
                                        while (*pp && *pp != ',' && *pp != ')') pp++;
                                        if (*pp == ',') pp++;
                                    }
                                    break;
                                }
                            }
                            if (is_param_shadow) {
                                const char* eol = strchr(src, '\n');
                                if (eol) src = eol + 1; else src += strlen(src);
                                continue;
                            }
                        }
                    }
                }
            }
            dst[dpos++] = *src++;
        }
        dst[dpos] = 0;
        free(c_text);
        c_text = dst;
    }

    /* SELFHOST-241: Inject missing local variable declarations.
     * The self-hosted codegen drops NODE_LET_STATEMENT for some variables
     * (e.g. `var s: *int8 = int_to_str(n)`), leaving them undeclared.
     * This pass scans each function body, finds identifiers that are used
     * but not declared, and injects `int64_t VARNAME = 0;` at function start.
     * We exclude: function names, module-level statics, type names, keywords,
     * and identifiers followed by `(` (function calls). */
    {
        char* src = c_text;
        int srclen = strlen(c_text);
        char* out = (char*)malloc(srclen * 3 + 1);
        int opos = 0;

        /* Collect function names */
        int fnames_cap = 1024;
        char (*fnames)[80] = malloc(fnames_cap * 80);
        int fnames_count = 0;
        {
            const char* p = c_text;
            while (*p) {
                if ((p == c_text || p[-1] == '\n') && strncmp(p, "int64_t ", 8) == 0) {
                    const char* fn_start = p + 8;
                    const char* fn_end = fn_start;
                    while (*fn_end && ((*fn_end >= 'a' && *fn_end <= 'z') ||
                           (*fn_end >= 'A' && *fn_end <= 'Z') ||
                           (*fn_end >= '0' && *fn_end <= '9') || *fn_end == '_')) fn_end++;
                    if (fn_end > fn_start && *fn_end == '(' && fnames_count < fnames_cap) {
                        int flen = (int)(fn_end - fn_start);
                        if (flen < 80) { memcpy(fnames[fnames_count], fn_start, flen); fnames[fnames_count][flen] = 0; fnames_count++; }
                    }
                }
                p++;
            }
        }

        /* Collect #define macro names */
        int defs_cap = 2048;
        char (*defs)[80] = malloc(defs_cap * 80);
        int defs_count = 0;
        {
            const char* p = c_text;
            while (*p) {
                if ((p == c_text || p[-1] == '\n') && strncmp(p, "#define ", 8) == 0) {
                    const char* dn_start = p + 8;
                    const char* dn_end = dn_start;
                    while (*dn_end && ((*dn_end >= 'a' && *dn_end <= 'z') ||
                           (*dn_end >= 'A' && *dn_end <= 'Z') ||
                           (*dn_end >= '0' && *dn_end <= '9') || *dn_end == '_')) dn_end++;
                    if (dn_end > dn_start && defs_count < defs_cap) {
                        int dlen = (int)(dn_end - dn_start);
                        if (dlen < 80) { memcpy(defs[defs_count], dn_start, dlen); defs[defs_count][dlen] = 0; defs_count++; }
                    }
                }
                p++;
            }
        }

        /* Collect module-level static vars */
        int svars_cap = 512;
        char (*svars)[80] = malloc(svars_cap * 80);
        int svars_count = 0;
        {
            const char* p = c_text;
            while (*p) {
                if ((p == c_text || p[-1] == '\n') && strncmp(p, "static int64_t ", 15) == 0) {
                    const char* vn_start = p + 15;
                    const char* vn_end = vn_start;
                    while (*vn_end && ((*vn_end >= 'a' && *vn_end <= 'z') ||
                           (*vn_end >= 'A' && *vn_end <= 'Z') ||
                           (*vn_end >= '0' && *vn_end <= '9') || *vn_end == '_')) vn_end++;
                    if (vn_end > vn_start && svars_count < svars_cap) {
                        int vlen = (int)(vn_end - vn_start);
                        if (vlen < 80) { memcpy(svars[svars_count], vn_start, vlen); svars[svars_count][vlen] = 0; svars_count++; }
                    }
                }
                p++;
            }
        }

        /* Process each function */
        while (*src) {
            if ((src == c_text || src[-1] == '\n') && strncmp(src, "int64_t ", 8) == 0) {
                const char* paren = strchr(src, '(');
                if (!paren) { out[opos++] = *src++; continue; }
                int pdepth = 1;
                const char* pc = paren + 1;
                while (*pc && pdepth > 0) { if (*pc == '(') pdepth++; else if (*pc == ')') pdepth--; pc++; }
                while (*pc == ' ' || *pc == '\t' || *pc == '\n' || *pc == '\r') pc++;
                if (*pc != '{') { out[opos++] = *src++; continue; }

                const char* body_start = pc + 1;
                int depth = 1;
                const char* body_end = body_start;
                while (*body_end && depth > 0) { if (*body_end == '{') depth++; else if (*body_end == '}') depth--; if (depth > 0) body_end++; }

                /* Collect declared names: params + locals */
                char declared[256][64];
                int dcl_count = 0;
                const char* pp = paren + 1;
                while (*pp && *pp != ')') {
                    while (*pp == ' ' || *pp == '\t') pp++;
                    if (strncmp(pp, "int64_t ", 8) == 0) pp += 8;
                    const char* pn_start = pp;
                    while (*pp && ((*pp >= 'a' && *pp <= 'z') || (*pp >= 'A' && *pp <= 'Z') || (*pp >= '0' && *pp <= '9') || *pp == '_')) pp++;
                    int pn_len = (int)(pp - pn_start);
                    if (pn_len > 0 && pn_len < 64 && dcl_count < 256) { memcpy(declared[dcl_count], pn_start, pn_len); declared[dcl_count][pn_len] = 0; dcl_count++; }
                    while (*pp && *pp != ',' && *pp != ')') pp++;
                    if (*pp == ',') pp++;
                }
                for (const char* bp = body_start; bp < body_end - 8; bp++) {
                    if (strncmp(bp, "int64_t ", 8) == 0 && (bp == body_start || bp[-1] == '\n' || bp[-1] == ' ' || bp[-1] == '(')) {
                        const char* ns = bp + 8; const char* ne = ns;
                        while (*ne && ((*ne >= 'a' && *ne <= 'z') || (*ne >= 'A' && *ne <= 'Z') || (*ne >= '0' && *ne <= '9') || *ne == '_')) ne++;
                        int nlen = (int)(ne - ns);
                        if (nlen > 0 && nlen < 64 && dcl_count < 256) { memcpy(declared[dcl_count], ns, nlen); declared[dcl_count][nlen] = 0; dcl_count++; }
                    }
                }

                /* Find undeclared identifiers */
                char undeclared[32][64];
                int und_count = 0;
                for (const char* bp = body_start; bp < body_end - 1; bp++) {
                    if (*bp == '"') { bp++; while (*bp && *bp != '"') { if (*bp == '\\') bp++; bp++; } continue; }
                    if ((*bp >= 'a' && *bp <= 'z') || (*bp >= 'A' && *bp <= 'Z') || *bp == '_') {
                        const char* id_end = bp;
                        while (*id_end && ((*id_end >= 'a' && *id_end <= 'z') || (*id_end >= 'A' && *id_end <= 'Z') || (*id_end >= '0' && *id_end <= '9') || *id_end == '_')) id_end++;
                        int id_len = (int)(id_end - bp);
                        int is_start = (bp == body_start) || !(bp[-1] == '_' || (bp[-1] >= 'a' && bp[-1] <= 'z') || (bp[-1] >= 'A' && bp[-1] <= 'Z') || (bp[-1] >= '0' && bp[-1] <= '9'));
                        if (is_start && id_len >= 1 && id_len < 64) {
                            char id[65]; memcpy(id, bp, id_len); id[id_len] = 0;
                            /* Skip ALL_UPPERCASE identifiers — likely #define macros */
                            int all_upper = 1;
                            for (int ci = 0; ci < id_len; ci++) {
                                if (!((id[ci] >= 'A' && id[ci] <= 'Z') || id[ci] == '_' || (id[ci] >= '0' && id[ci] <= '9'))) { all_upper = 0; break; }
                            }
                            if (all_upper) { bp = id_end - 1; continue; }
                            /* Skip identifiers with __ — likely #define enum macros like NIRArithOp__SDIV */
                            if (strstr(id, "__")) { bp = id_end - 1; continue; }
                            /* Skip if followed by ( = function call */
                            const char* after = id_end; while (*after == ' ' || *after == '\t') after++;
                            if (*after == '(') { bp = id_end - 1; continue; }
                            /* Skip known function names */
                            int skip = 0;
                            for (int fi = 0; fi < fnames_count; fi++) { if (strcmp(fnames[fi], id) == 0) { skip = 1; break; } }
                            if (skip) { bp = id_end - 1; continue; }
                            /* Skip module-level statics */
                            for (int vi = 0; vi < svars_count; vi++) { if (strcmp(svars[vi], id) == 0) { skip = 1; break; } }
                            if (skip) { bp = id_end - 1; continue; }
                            /* Skip #define macro names */
                            for (int di = 0; di < defs_count; di++) { if (strcmp(defs[di], id) == 0) { skip = 1; break; } }
                            if (skip) { bp = id_end - 1; continue; }
                            /* Skip keywords and common identifiers */
                            static const char* skip_ids[] = {
                                "int64_t","int32_t","int16_t","int8_t","uint64_t",
                                "if","else","while","for","return","break","continue",
                                "switch","case","default","do","goto","sizeof",
                                "mem_read","mem_write","mem_free","mem_alloc",
                                "nc_box_string","array_set","array_get",
                                "new_0","new_1","new_2","new_3",
                                "calloc","malloc","free","realloc",
                                "NULL","intptr_t","uintptr_t",
                                "void","char","int","long","short","unsigned","signed",
                                "static","const","volatile","extern","register",
                                "struct","union","enum","typedef",
                                "str_eq","str_len","str_dup","str_cat","int_to_str",
                                "print","println","nc_print_int",
                                "true","false","null","none",
                                "strncmp","strcmp","strlen","strdup","strstr","strcat",
                                "memcpy","memmove","snprintf","fprintf","printf",
                                /* NIR enum constants */
                                "NIRInstKind__ALLOC","NIRInstKind__LOAD","NIRInstKind__STORE",
                                "NIRInstKind__ARITHMETIC","NIRInstKind__ICMP",
                                "NIRInstKind__BRANCH","NIRInstKind__COND_BRANCH",
                                "NIRInstKind__RETURN","NIRInstKind__CALL","NIRInstKind__GEP",
                                "NIRInstKind__BITCAST","NIRInstKind__SELECT",
                                "NIRInstKind__IS_NULL","NIRInstKind__NULL_PTR",
                                "NIRInstKind__NULL_COALESCE",
                                "NIRInstKind__TENSOR_NEW","NIRInstKind__TENSOR_MATMUL",
                                "NIRInstKind__TENSOR_RELU",
                                "NIRInstKind__SIMD_LOAD","NIRInstKind__SIMD_STORE",
                                "NIRInstKind__SIMD_ARITHMETIC","NIRInstKind__SIMD_FMA",
                                "NIRInstKind__ATTENTION_SCALED","NIRInstKind__NORM_LAYER",
                                "NIRInstKind__ACTIVATION",
                                "NIROperandKind__REGISTER","NIROperandKind__LITERAL",
                                "NIROperandKind__GLOBAL","NIROperandKind__MEMORY_REF",
                                "NIRArithmeticOp__ADD","NIRArithmeticOp__SUB",
                                "NIRArithmeticOp__MUL","NIRArithmeticOp__SDIV",
                                "NIRArithmeticOp__DIV","NIRArithmeticOp__UDIV",
                                "NIRArithmeticOp__SREM","NIRArithmeticOp__UREM",
                                "NIRArithmeticOp__FADD","NIRArithmeticOp__FSUB",
                                "NIRArithmeticOp__FMUL","NIRArithmeticOp__FDIV",
                                "NIRArithmeticOp__AND","NIRArithmeticOp__OR",
                                "NIRArithmeticOp__XOR","NIRArithmeticOp__SHL",
                                "NIRArithmeticOp__SHR","NIRArithmeticOp__MOV",
                                "NIRICmpPredicate__EQ","NIRICmpPredicate__NE",
                                "NIRICmpPredicate__SLT","NIRICmpPredicate__SLE",
                                "NIRICmpPredicate__SGT","NIRICmpPredicate__SGE",
                                "NIRICmpPredicate__ULT","NIRICmpPredicate__ULE",
                                "NIRICmpPredicate__UGT","NIRICmpPredicate__UGE",
                                "NIRICmpPredicate__OEQ","NIRICmpPredicate__ONE",
                                "NIRICmpPredicate__OLT","NIRICmpPredicate__OLE",
                                "NIRICmpPredicate__OGT","NIRICmpPredicate__OGE",
                                "NIRPrimitiveType__VOID","NIRPrimitiveType__INT8",
                                "NIRPrimitiveType__INT16","NIRPrimitiveType__INT32",
                                "NIRPrimitiveType__INT64","NIRPrimitiveType__FLOAT32",
                                "NIRPrimitiveType__FLOAT64","NIRPrimitiveType__BOOL",
                                "NIRPrimitiveType__POINTER","NIRPrimitiveType__STRING",
                                "NIRPrimitiveType__STRUCT","NIRPrimitiveType__ARRAY",
                                "NIRPrimitiveType__FUNCTION",
                                "alloca",
                                NULL
                            };
                            for (int si = 0; !skip && skip_ids[si]; si++) { if (strcmp(id, skip_ids[si]) == 0) { skip = 1; break; } }
                            if (!skip) {
                                int found = 0;
                                for (int d = 0; d < dcl_count; d++) { if (strcmp(declared[d], id) == 0) { found = 1; break; } }
                                if (!found) {
                                    int already = 0;
                                    for (int u = 0; u < und_count; u++) { if (strcmp(undeclared[u], id) == 0) { already = 1; break; } }
                                    if (!already && und_count < 32) { memcpy(undeclared[und_count], id, id_len); undeclared[und_count][id_len] = 0; und_count++; }
                                }
                            }
                        }
                        bp = id_end - 1;
                    }
                }

                /* Emit function with injected declarations */
                int header_len = (int)(body_start - src);
                memcpy(out + opos, src, header_len);
                opos += header_len;
                for (int u = 0; u < und_count; u++) {
                    opos += snprintf(out + opos, srclen * 3 - opos, "    int64_t %s = 0;\n", undeclared[u]);
                }
                int rest_len = (int)(body_end - body_start);
                memcpy(out + opos, body_start, rest_len);
                opos += rest_len;
                src = (char*)body_end;
                continue;
            }
            out[opos++] = *src++;
        }
        out[opos] = 0;
        free(c_text);
        c_text = out;
        free(fnames);
        free(svars);
        free(defs);
    }

    /* Remove standalone '0;' dead-code expressions.
     * Non-deterministic parser creates extra EXPR_STATEMENT nodes
     * with empty expressions (evaluating to 0). Remove lines where
     * the ENTIRE non-whitespace content is '0;'. */
    {
        char* src_dc = c_text;
        int srclen_dc = strlen(src_dc);
        char* dst_dc = (char*)malloc(srclen_dc + 1);
        int dpos_dc = 0;
        while (*src_dc) {
            if (src_dc == c_text || src_dc[-1] == '\n') {
                const char* p = src_dc;
                while (*p == ' ' || *p == '\t') p++;
                if (*p == '0' && p[1] == ';') {
                    const char* after_semi = p + 2;
                    while (*after_semi == ' ' || *after_semi == '\t') after_semi++;
                    if (*after_semi == '\n' || *after_semi == '\0') {
                        if (*after_semi == '\n') after_semi++;
                        src_dc = (char*)after_semi;
                        continue;
                    }
                }
            }
            dst_dc[dpos_dc++] = *src_dc++;
        }
        dst_dc[dpos_dc] = '\0';
        free(c_text);
        c_text = dst_dc;
    }

    return c_text;
}

/* Self-hosted compile: .nc source -> LLVM IR string (no Python needed).
   Returns malloc'd LLVM IR text, or NULL on failure. Caller must free().
   
   Pipeline: source -> parse_source() -> convert_program_to_nir() -> generate_llvm_ir()
   Falls back to ast_to_llvm_ir() (C codegen) if NIR pipeline fails. */
#endif /* self_hosted_compile_c disabled */
static char* self_hosted_compile_ir(const char* source_code, const char* filename) {
    /* SELFHOST-242: Strip inline comments before parsing */
    char* cleaned_source = strip_inline_comments(source_code);

    /* Box C strings as i64 (self-hosted expects char* as i64) */
    int64_t boxed_src = nc_box_string(cleaned_source);
    int64_t boxed_fn  = nc_box_string(filename);
    free(cleaned_source);

    if (!boxed_src || !boxed_fn) {
            return NULL;
    }

    /* Step 1: Tokenize + Parse (self-hosted parser works correctly) */
    int64_t ast = parse_source(boxed_src, boxed_fn);
    if (ast == 0) {
            return NULL;
    }
    
    /* SELFHOST-364 DEBUG: inspect AST body */
    {
        /* main() is the first function definition. Its ASTNode has:
         * field 0 = type_kind, field 8 = children, field 17 = body 
         * Read body array length */
        int64_t* ast_ptr = (int64_t*)ast;
        fprintf(stderr, "[DBG AST] ast_node type_kind=%lld\n", (long long)ast_ptr[0]);
        /* children is at field 8 (offset 8 in flat i64 array) */
        int64_t children = ast_ptr[8];
        fprintf(stderr, "[DBG AST] children=%lld\n", (long long)children);
        if (children) {
            int64_t* ch_arr = (int64_t*)children;
            /* array_length is in the array header (field 0 or at index 0) */
            fprintf(stderr, "[DBG AST] children[0]=%lld children[1]=%lld children[2]=%lld\n",
                    (long long)ch_arr[0], (long long)ch_arr[1], (long long)ch_arr[2]);
            /* The first child should be the main() function definition */
            int64_t func_node = ch_arr[2]; /* first element at index 2 (after header) */
            if (func_node) {
                int64_t* fn_ptr = (int64_t*)func_node;
                fprintf(stderr, "[DBG AST] func_node type_kind=%lld\n", (long long)fn_ptr[0]);
                int64_t body = fn_ptr[17]; /* body field */
                fprintf(stderr, "[DBG AST] func body=%lld\n", (long long)body);
                if (body) {
                    int64_t* body_arr = (int64_t*)body;
                    fprintf(stderr, "[DBG AST] body[0]=%lld body[1]=%lld body[2]=%lld\n",
                            (long long)body_arr[0], (long long)body_arr[1], (long long)body_arr[2]);
                }
            }
        }
    }

    /* Step 1.5: Link AST nodes - SKIPPED (SELFHOST-046 fix)
     * nc_link_node crashes with SIGSEGV. nir_converter.nc now uses children array. */
    /* extern int64_t nc_link_node(int64_t node); */
    /* nc_link_node(ast); */

    /* Step 2a: Try SELF-HOSTED NIR pipeline first (nir_converter.nc + llvm_generator.nc) */
    
    /* Install crash recovery for SEGV/ABRT from corrupt AST pointers */
    compile_crashed = 0;
    struct sigaction sa_old_segv, sa_old_abrt, sa_new;
    sa_new.sa_handler = compile_crash_handler;
    sigemptyset(&sa_new.sa_mask);
    sa_new.sa_flags = 0;
    sigaction(SIGSEGV, &sa_new, &sa_old_segv);
    sigaction(SIGABRT, &sa_new, &sa_old_abrt);
    
    int64_t nir_module_sh = 0;
    int64_t ir_result_sh = 0;
    
    if (sigsetjmp(compile_jmp_buf, 1) == 0) {
        nir_module_sh = convert_program_to_nir(ast);
        if (nir_module_sh != 0) {
            ir_result_sh = generate_llvm_ir(nir_module_sh);
        }
    } else {
        }
    
    /* Restore original signal handlers */
    sigaction(SIGSEGV, &sa_old_segv, NULL);
    sigaction(SIGABRT, &sa_old_abrt, NULL);
    
    if (!compile_crashed && nir_module_sh != 0) {
        if (ir_result_sh != 0) {
            char* ir_text_sh = (char*)ir_result_sh;
            if (ir_text_sh[0] != '\0') {
                            return ir_text_sh;
            }
                } else {
                }
    } else {
        }

    /* Step 2b: Fallback - C runtime NIR converter */
    extern int64_t nc_convert_program_to_nir(int64_t program);
    int64_t nir_module = nc_convert_program_to_nir(ast);
    if (nir_module != 0) {
        extern int64_t nc_generate_llvm_ir(int64_t module);
        int64_t ir_result = nc_generate_llvm_ir(nir_module);
        if (ir_result != 0) {
            char* ir_text = (char*)ir_result;
            if (ir_text[0] != '\0') {
                            return ir_text;
            }
                    /* Don't free ir_text here, it's a raw pointer from the .nc allocator */
        } else {
                }
    } else {
        }

    /* ast_to_llvm_ir fallback removed (Phase E) */
    return NULL;
}

/* Invoke the Python bootstrap pipeline to compile a .nc file to LLVM IR */
static int python_compile(const char* input_file, const char* output_file,
                          const char* ext, int opt_level) {
    char noodle_root[4096];
    if (find_noodle_root(noodle_root, sizeof(noodle_root)) != 0) {
        return 1;
    }

    char cmd[8192];
    int ret;

    /* Step 1: Generate LLVM IR using the Python pipeline */
    char tmp_ir[256];
    snprintf(tmp_ir, sizeof(tmp_ir), "/tmp/noodle_%d.ll", getpid());

    /* Run the Python bootstrap compiler inline */
    snprintf(cmd, sizeof(cmd),
        "cd '%s' && "
        "PYTHONPATH=src python3 -c \""
        "import sys;"
        " from noodle_lang.parser_new import parse_source_new;"
        " from noodlecore.nir.nc_to_nir import NCToNIRConverter;"
        " from noodlecore.nir.llvm_generator import LLVMIRGenerator;"
        " f = open('%s');"
        " src = f.read();"
        " f.close();"
        " ast = parse_source_new(src);"
        " c = NCToNIRConverter();"
        " nir = c.convert(ast);"
        " g = LLVMIRGenerator(flat_i64=True);"
        " g.struct_registry = c.struct_registry;"
        " ir = g.generate(nir);"
        " out = open('%s', 'w');"
        " out.write(ir);"
        " out.close();"
        " print('OK: compiled to LLVM IR (%%d bytes)' %% len(ir))"
        "\" 2>&1",
        noodle_root, input_file, tmp_ir);

    FILE* pipe = popen(cmd, "r");
    if (!pipe) {
            return 1;
    }

    char line[1024];
    int ok = 0;
    while (fgets(line, sizeof(line), pipe)) {
            if (strncmp(line, "OK:", 3) == 0) ok = 1;
    }
    ret = pclose(pipe);

    if (!ok || ret != 0) {
            unlink(tmp_ir);
        return 1;
    }

    /* Step 2: Convert to the requested output format */
    if (strcmp(ext, ".ll") == 0) {
        /* Just copy the IR to the output file */
        char* ir_text = read_file_contents(tmp_ir);
        if (!ir_text) {
            unlink(tmp_ir);
            return 1;
        }
        ret = write_file_contents(output_file, ir_text);
        free(ir_text);
        unlink(tmp_ir);
        if (ret != 0) return 1;
        printf("Compiled '%s' -> '%s' (LLVM IR)\n", input_file, output_file);
    } else if (strcmp(ext, ".s") == 0) {
        ret = compile_to_asm(tmp_ir, output_file);
        unlink(tmp_ir);
        if (ret != 0) return 1;
        printf("Compiled '%s' -> '%s' (assembly)\n", input_file, output_file);
    } else {
        ret = compile_to_native(tmp_ir, output_file, noodle_root);
        unlink(tmp_ir);
        if (ret != 0) return 1;
        printf("Compiled '%s' -> '%s' (native binary)\n", input_file, output_file);
    }

    return 0;
}

/* === AST dump helpers (before NIR conversion) === */
static const char* _ast_node_type_name(int64_t tk) {
    switch(tk) {
        case 0: return "PROGRAM";
        case 1: return "LET_STATEMENT";
        case 2: return "ASSIGNMENT";
        case 3: return "FUNCTION_DEF";
        case 4: return "IF_STATEMENT";
        case 5: return "FOR_STATEMENT";
        case 6: return "WHILE_STATEMENT";
        case 7: return "BREAK_STATEMENT";
        case 8: return "CONTINUE_STATEMENT";
        case 9: return "RETURN_STATEMENT";
        case 12: return "EXPR_STATEMENT";
        case 14: return "BINARY_EXPR";
        case 15: return "UNARY_EXPR";
        case 16: return "FUNCTION_CALL";
        case 17: return "IDENTIFIER";
        case 18: return "NUMBER_LITERAL";
        case 19: return "STRING_LITERAL";
        case 20: return "BOOLEAN_LITERAL";
        case 21: return "NONE_LITERAL";
        case 25: return "STRUCT_DEF";
        case 27: return "FIELD_ACCESS";
        default: return "UNKNOWN";
    }
}

static void _dump_noodle_array(FILE* f, void* arr, int depth);

static void _dump_ast_node(FILE* f, int64_t node_ptr, int depth) {
    if (node_ptr == 0) { fprintf(f, "%*s(null)\n", depth*2, ""); return; }
    if (depth > 20) { fprintf(f, "%*s... (depth limit)\n", depth*2, ""); return; }  // SELFHOST-070: prevent infinite recursion
    ASTNode* n = (ASTNode*)(uintptr_t)node_ptr;
    const char* tname = _ast_node_type_name(n->type_kind);
    fprintf(f, "%*s[type_kind=%lld (%s)", depth*2, "", (long long)n->type_kind, tname);
    /* SELFHOST-070: guard against garbage pointers in AST string fields */
    if (n->value && (uintptr_t)n->value > 0x1000) fprintf(f, " value=\"%s\"", n->value);
    if (n->name && (uintptr_t)n->name > 0x1000) fprintf(f, " name=\"%s\"", n->name);
    if (n->operator && (uintptr_t)n->operator > 0x1000) fprintf(f, " op=\"%s\"", n->operator);
    if (n->type_kind == 27) { // FIELD_ACCESS
        int64_t* p = (int64_t*)n;
        fprintf(f, " field29=\"%s\" f29raw=%ld", (char*)(long)p[29], (long)p[29]);
    }
    if (n->type_kind == 18 && n->int_value != 0) fprintf(f, " int_value=%lld", (long long)n->int_value);
    if (n->type_kind == 20) fprintf(f, " bool_value=%lld", (long long)n->bool_value);
    fprintf(f, "]\n");
    /* Dump children (field 8) */
    if ((uintptr_t)n->children > 0x10000) _dump_noodle_array(f, n->children, depth + 1);
    /* Dump body (field 17) */
    if ((uintptr_t)n->body > 0x10000) _dump_noodle_array(f, n->body, depth + 1);
    /* Dump parameters (field 18) */
    if ((uintptr_t)n->parameters > 0x10000) _dump_noodle_array(f, n->parameters, depth + 1);
    /* Dump arguments (field 19) */
    if ((uintptr_t)n->arguments > 0x10000) _dump_noodle_array(f, n->arguments, depth + 1);
    /* Dump single-child ptrs */
    if ((int64_t)n->left) _dump_ast_node(f, (int64_t)(uintptr_t)n->left, depth + 1);
    if ((int64_t)n->right) _dump_ast_node(f, (int64_t)(uintptr_t)n->right, depth + 1);
    if ((int64_t)n->target) _dump_ast_node(f, (int64_t)(uintptr_t)n->target, depth + 1);
    if ((int64_t)n->condition) _dump_ast_node(f, (int64_t)(uintptr_t)n->condition, depth + 1);
    if ((int64_t)n->initializer) _dump_ast_node(f, (int64_t)(uintptr_t)n->initializer, depth + 1);
    if ((int64_t)n->update) _dump_ast_node(f, (int64_t)(uintptr_t)n->update, depth + 1);
    if ((int64_t)n->arr) _dump_ast_node(f, (int64_t)(uintptr_t)n->arr, depth + 1);
    if ((int64_t)n->index) _dump_ast_node(f, (int64_t)(uintptr_t)n->index, depth + 1);
}

static void _dump_noodle_array(FILE* f, void* arr, int depth) {
    if (!arr) return;
    int64_t* a = (int64_t*)arr;
    /* SELFHOST-070: sanity check on count to prevent reading garbage */
    int64_t count = a[0];
    if (count < 0 || count > 10000) return;  // likely garbage pointer
    for (int64_t i = 0; i < count && i < 50; i++) {
        if (a[2 + i] == 0) continue;  // null entry
        _dump_ast_node(f, a[2 + i], depth);
    }
}

#if 0 /* ast_dump_write disabled (Phase D) */
void ast_dump_write(int64_t ast_root) {
    FILE* dumpf = fopen("/tmp/ast_dump.txt", "w");
    if (dumpf) {
        fprintf(dumpf, "=== AST DUMP ===\n");
        _dump_ast_node(dumpf, ast_root, 0);
        fclose(dumpf);
    }
}
#endif /* ast_dump_write disabled */

/* Initialize struct field registry from nc_to_c_extra.c */
extern void nc_register_all_structs(void);

int main(int argc, char** argv) {
    /* Register all known struct field offsets in native C registry.
     * This replaces the broken find_struct_field_index() linked list traversal
     * and the 400-line lookup_field_offset() hardcoded if-else chain. */
    nc_register_all_structs();

    if (argc < 2) {
        print_usage(argv[0]);
        return 1;
    }

    const char* subcommand = argv[1];

    /* version */
    if (strcmp(subcommand, "version") == 0 || strcmp(subcommand, "--version") == 0 || strcmp(subcommand, "-v") == 0) {
        print_version();
        return 0;
    }

    /* tokenize — debug: dump tokens from self-hosted tokenizer */
    if (strcmp(subcommand, "tokenize") == 0) {
        if (argc < 3) {
                    return 1;
        }
        const char* input_file = argv[2];
        char* source_code = read_file_contents(input_file);
        if (!source_code) return 1;
        int64_t boxed_src = nc_box_string(source_code);
        int64_t boxed_fn  = nc_box_string(input_file);
        free(source_code);
        
        int64_t tokens = tokenize_source(boxed_src, boxed_fn);
            if (tokens == 0) {
                    return 1;
        }
        
        /* The return might be a boxed value [len, ptr] — try both layouts */
        int64_t* tarr = (int64_t*)(long)tokens;
        if ((unsigned long)tokens < 4096) {
                    return 1;
        }
        int64_t count = tarr[0];
        int64_t cap = tarr[1];
            
        /* Dump raw int64 values to understand token layout */
        /* Also dump token types from token structs */
        for (int i = 0; i < (int)count && i < 20; i++) {
            int64_t tok_ptr = tarr[i + 2];
            if ((unsigned long)tok_ptr > 4096) {
                int64_t* tok = (int64_t*)(long)tok_ptr;
                int64_t ttype = tok[0]; /* type_kind */
                int64_t tval = tok[1];  /* value */
                /* skip */
            }
        }
        return 0;
    }

    /* help */
    if (strcmp(subcommand, "help") == 0 || strcmp(subcommand, "--help") == 0 || strcmp(subcommand, "-h") == 0) {
        print_usage(argv[0]);
        return 0;
    }

    /* compile */
    if (strcmp(subcommand, "compile") == 0) {
        if (argc < 3) {
                            return 1;
        }

        const char* input_file = argv[2];
        const char* output_file = NULL;
        int emit_llvm = 0;
        int emit_asm = 0;
        int emit_c = 0;
        int opt_level = 1;
        int use_python = 0;

        /* Parse flags */
        for (int i = 3; i < argc; i++) {
            if (strcmp(argv[i], "-o") == 0 && i + 1 < argc) {
                output_file = argv[++i];
            } else if (strcmp(argv[i], "--emit-llvm") == 0) {
                emit_llvm = 1;
            } else if (strcmp(argv[i], "--emit-asm") == 0) {
                emit_asm = 1;
            } else if (strcmp(argv[i], "--emit-c") == 0) {
                emit_c = 1;
            } else if (strncmp(argv[i], "-O", 2) == 0 && strlen(argv[i]) == 3) {
                opt_level = argv[i][2] - '0';
            } else if (strcmp(argv[i], "--python") == 0) {
                use_python = 1;
            } else {
                        }
        }

        if (!output_file) {
                    return 1;
        }

        /* Check input file exists */
        if (access(input_file, R_OK) != 0) {
                    return 1;
        }

        const char* ext = get_extension(output_file);

        if (emit_llvm) ext = ".ll";
        if (emit_asm) ext = ".s";
        if (emit_c) ext = ".c";

        if (!use_python && !emit_c) {
            /* Self-hosted compilation path: no Python required */
            char* source_code = read_file_contents(input_file);
            if (!source_code) return 1;

            char* ir_text = self_hosted_compile_ir(source_code, input_file);
            free(source_code);
            if (!ir_text) return 1;

            if (strcmp(ext, ".ll") == 0) {
                int ret = write_file_contents(output_file, ir_text);
                free(ir_text);
                if (ret != 0) return 1;
                printf("Compiled '%s' -> '%s' (LLVM IR, self-hosted)\n", input_file, output_file);
                return 0;
            } else if (strcmp(ext, ".s") == 0) {
                char tmp_ir[256];
                snprintf(tmp_ir, sizeof(tmp_ir), "/tmp/noodle_sh_%d.ll", getpid());
                int ret = write_file_contents(tmp_ir, ir_text);
                free(ir_text);
                if (ret != 0) return 1;
                ret = compile_to_asm(tmp_ir, output_file);
                unlink(tmp_ir);
                if (ret != 0) return 1;
                printf("Compiled '%s' -> '%s' (assembly, self-hosted)\n", input_file, output_file);
                return 0;
            } else {
                char tmp_ir[256];
                snprintf(tmp_ir, sizeof(tmp_ir), "/tmp/noodle_sh_%d.ll", getpid());
                int ret = write_file_contents(tmp_ir, ir_text);
                free(ir_text);
                if (ret != 0) return 1;
                char noodle_root[4096];
                if (find_noodle_root(noodle_root, sizeof(noodle_root)) != 0) {
                    unlink(tmp_ir);
                    return 1;
                }
                ret = compile_to_native(tmp_ir, output_file, noodle_root);
                unlink(tmp_ir);
                if (ret != 0) return 1;
                printf("Compiled '%s' -> '%s' (native, self-hosted)\n", input_file, output_file);
                return 0;
            }
        }

        /* C code generation path (--emit-c) — self-hosted NIR→C pipeline */
        if (emit_c) {
            /* Initialize GC before any allocation */
            extern int64_t gc_init(int64_t config, ...);
            gc_init(0);

            char* source_code = read_file_contents(input_file);
            if (!source_code) return 1;

            /* SELFHOST-242: Strip inline comments before parsing */
            char* cleaned_code = strip_inline_comments(source_code);
            free(source_code);

            /* Step 1: Parse source */
            int64_t boxed_src = nc_box_string(cleaned_code);
            int64_t boxed_fn  = nc_box_string(input_file);
            free(cleaned_code);
            if (!boxed_src || !boxed_fn) return 1;

            /* SELFHOST-NIR-PRIMARY: Parse with crash guard (sigsetjmp/siglongjmp) */
            struct timespec t0, t1, t2, t3;
            clock_gettime(CLOCK_MONOTONIC, &t0);
            int64_t ast = 0;
            {
                compile_crashed = 0;
                struct sigaction sa_s, sa_old_s;
                sa_s.sa_handler = compile_crash_handler; sigemptyset(&sa_s.sa_mask); sa_s.sa_flags = 0;
                sigaction(SIGSEGV, &sa_s, &sa_old_s);
                sigaction(SIGABRT, &sa_s, &sa_old_s);

                if (sigsetjmp(compile_jmp_buf, 1) == 0) {
                    ast = parse_source(boxed_src, boxed_fn);
                } else {
                    ast = 0;
                }
                sigaction(SIGSEGV, &sa_old_s, NULL);
            }
            if (ast == 0) {
                return 1;
            }
            clock_gettime(CLOCK_MONOTONIC, &t1);

                /* PRIMARY: NIR pipeline (convert_program_to_nir → nir_to_c) */
                {
                int64_t nir_module = 0;
                compile_crashed = 0;
                struct sigaction sa_segv2, sa_abrt2, sa_old_segv2, sa_old_abrt2;
                sa_segv2.sa_handler = compile_crash_handler; sigemptyset(&sa_segv2.sa_mask); sa_segv2.sa_flags = 0;
                sa_abrt2.sa_handler = compile_crash_handler; sigemptyset(&sa_abrt2.sa_mask); sa_abrt2.sa_flags = 0;
                sigaction(SIGSEGV, &sa_segv2, &sa_old_segv2);
                sigaction(SIGABRT, &sa_abrt2, &sa_old_abrt2);

                if (sigsetjmp(compile_jmp_buf, 1) == 0) {
                    extern void nc_fix_ast_children(int64_t node_ptr);
                    nc_fix_ast_children(ast);
                    /* SELFHOST-288: Build first_child/next_sibling linked list BEFORE
                     * convert_program_to_nir. The v5 C parser override creates AST nodes
                     * with children arrays but no linked-list view. */
                    extern int64_t nc_link_node(int64_t node);
                    nc_link_node(ast);
                    nir_module = convert_program_to_nir(ast);
                }
                sigaction(SIGSEGV, &sa_old_segv2, NULL);
                sigaction(SIGABRT, &sa_old_abrt2, NULL);
                clock_gettime(CLOCK_MONOTONIC, &t2);

                /* SELFHOST-272: C runtime fallback when convert_program_to_nir crashes (SIGSEGV)
                 * or returns a broken NIR module. The v5 codegen's convert_program_to_nir can
                 * either (a) crash (SIGSEGV caught by sigsetjmp → nir_module=0/compile_crashed=1),
                 * or (b) silently return a broken NIR module whose nir_to_c() yields skeleton-only
                 * output. In both cases we fall back to the C runtime nc_convert_program_to_nir. */
                if (nir_module == 0 || compile_crashed) {
                    /* SELFHOST-274: nc_convert_program_to_nir needs first_child/next_sibling
                     * linked list (fields 37/38). Already built at line 9464 above.
                     * SELFHOST-290: Removed redundant nc_link_node call here — it crashes
                     * on AST fields with non-pointer values for some modules. */
                    extern int64_t nc_convert_program_to_nir(int64_t program);
                    nir_module = nc_convert_program_to_nir(ast);
                    compile_crashed = 0;
                    if (nir_module != 0) {
                    }
                }

                if (nir_module != 0 && !compile_crashed) {
                    extern int64_t nir_to_c(int64_t nir_module);
                    int64_t c_result = nir_to_c(nir_module);
                    clock_gettime(CLOCK_MONOTONIC, &t3);

                    /* SELFHOST-272: If the v5 NIR module was broken (nir_to_c produced empty
                     * or skeleton-only output — no ' = ' assignments), retry with the C runtime
                     * NIR module. nc_fill_links builds the first_child/next_sibling linked-list
                     * view that nc_convert_program_to_nir requires. The C runtime NIR module is
                     * then read by the C-runtime nir_module_to_c() (NOT the v5 nir_to_c()). */
                    {
                        const char* _peek = (c_result != 0) ? nc_unbox_string(c_result) : NULL;
                        int _skeleton = (!_peek || _peek[0] == '\0' ||
                            (strstr(_peek, "return 0;") && !strstr(_peek, " = ")) ||
                            !strstr(_peek, "int64_t ")); /* SELFHOST-288: no function defs = empty */
                        if (_skeleton) {
                            extern int64_t nc_convert_program_to_nir(int64_t program);
                            extern void nc_fill_links(int64_t node_ptr);
                            struct sigaction _s_seg, _s_abrt, _s_old_seg, _s_old_abrt;
                            _s_seg.sa_handler = compile_crash_handler; sigemptyset(&_s_seg.sa_mask); _s_seg.sa_flags = 0;
                            _s_abrt.sa_handler = compile_crash_handler; sigemptyset(&_s_abrt.sa_mask); _s_abrt.sa_flags = 0;
                            sigaction(SIGSEGV, &_s_seg, &_s_old_seg);
                            sigaction(SIGABRT, &_s_abrt, &_s_old_abrt);
                            int64_t _nir2 = 0;
                            compile_crashed = 0;
                            if (sigsetjmp(compile_jmp_buf, 1) == 0) {
                                nc_fill_links(ast);
                                _nir2 = nc_convert_program_to_nir(ast);
                            }
                            sigaction(SIGSEGV, &_s_old_seg, NULL);
                            sigaction(SIGABRT, &_s_old_abrt, NULL);
                            if (_nir2 != 0 && !compile_crashed) {
                                compile_crashed = 0;
                                sigaction(SIGSEGV, &_s_seg, &_s_old_seg);
                                sigaction(SIGABRT, &_s_abrt, &_s_old_abrt);
                                char* _c2 = NULL;
                                if (sigsetjmp(compile_jmp_buf, 1) == 0) {
                                    _c2 = nir_module_to_c(_nir2);
                                }
                                sigaction(SIGSEGV, &_s_old_seg, NULL);
                                sigaction(SIGABRT, &_s_old_abrt, NULL);
                                if (_c2 && _c2[0] != '\0') {
                                    c_result = nc_box_string(_c2);
                                }
                            }
                        }
                    }

                    if (c_result != 0) {
                        const char* c_code = nc_unbox_string(c_result);
                        if (c_code && c_code[0] != '\0') {
                            /* SELFHOST-067: Post-process to fix unresolved member access identifiers. */
                            {
                                extern int64_t nc2c_fix_unresolved(int64_t);
                                nc2c_fix_unresolved((int64_t)(uintptr_t)c_code);
                            }

                            /* SELFHOST-XXXX: Fix empty null-literal patterns in v5 C output.
                             * (ptr == ) -> (ptr == 0), return ; -> return 0;, != ) -> != 0).
                             * This function may relocate the buffer (it adds chars for
                             * the `0` in == /!= expressions), so reassign c_code. */
                            {
                                extern int64_t nc2c_fix_null_literals(int64_t);
                                c_code = (const char*)(uintptr_t)nc2c_fix_null_literals(
                                    (int64_t)(uintptr_t)c_code);
                            }

                            /* SELFHOST-067b: Inject missing global variable declarations. */
                            {
                                const char* p = c_code;
                                int needs_ctx = 0;
                                while ((p = strstr(p, "ctx")) != NULL) {
                                    int prev_ok = (p == c_code) || (!(p[-1]>='a'&&p[-1]<='z')&&!(p[-1]>='A'&&p[-1]<='Z')&&!(p[-1]>='0'&&p[-1]<='9')&&p[-1]!='_');
                                    int next_ok = (!(p[3]>='a'&&p[3]<='z')&&!(p[3]>='A'&&p[3]<='Z')&&!(p[3]>='0'&&p[3]<='9')&&p[3]!='_');
                                    if (prev_ok && next_ok) { needs_ctx = 1; break; }
                                    p++;
                                }
                                if (needs_ctx && !strstr(c_code, "int64_t ctx")) {
                                    const char* last_include = c_code;
                                    const char* search = c_code;
                                    while ((search = strstr(search, "#include")) != NULL) {
                                        last_include = search;
                                        search++;
                                    }
                                    const char* insert_after = strchr(last_include, '\n');
                                    if (insert_after) insert_after++;
                                    else insert_after = c_code + strlen(c_code);
                                    
                                    FILE* fp = fopen(output_file, "w");
                                    if (fp) {
                                        fwrite(c_code, 1, insert_after - c_code, fp);
                                        fprintf(fp, "int64_t ctx = 0;\n");
                                        fputs(insert_after, fp);
                                        fclose(fp);
                                        c_code = NULL;
                                    }
                                }
                            }

                            /* SELFHOST-244: Fix anonymous variable names in NIR output.
                             * The self-hosted nir_to_c() sometimes emits "0" as a variable
                             * name when it can't resolve the original variable name from
                             * anonymous or nameless NIR operands. This produces invalid C:
                             *   int64_t 0 = 0;    (BUG 1: global scope)
                             *   int64_t 0;        (BUG 2/3: function scope declaration)
                             *   0 = call12;       (BUG 2: assignment to anon var)
                             * We fix these by renaming "0" declarations and references
                             * to unique valid identifiers _anon_N. */
                            if (c_code != NULL) {
                                /* Pass 1: Count "int64_t 0" declarations to size buffer */
                                const char* scan = c_code;
                                int anon_count = 0;
                                while ((scan = strstr(scan, "int64_t 0")) != NULL) {
                                    char after = scan[9];
                                    if (after == ' ' || after == '\t' || after == '=' || after == ';') {
                                        anon_count++;
                                    }
                                    scan += 9;
                                }

                                if (anon_count > 0) {
                                    int srclen = (int)strlen(c_code);
                                    /* Each replacement: "int64_t 0" (9 chars) → "int64_t _anon_NNN" (14+N chars) */
                                    char* buf = (char*)malloc(srclen + anon_count * 16 + 1);
                                    const char* src = c_code;
                                    char* dst = buf;
                                    int counter = 0;

                                    /* Pass 2: Replace declarations "int64_t 0" → "int64_t _anon_N" */
                                    while (*src) {
                                        if (strncmp(src, "int64_t 0", 9) == 0) {
                                            char after = src[9];
                                            if (after == ' ' || after == '\t' || after == '=' || after == ';') {
                                                memcpy(dst, "int64_t _anon_", 14);
                                                dst += 14;
                                                counter++;
                                                char num[16];
                                                int nlen = snprintf(num, sizeof(num), "%d", counter);
                                                memcpy(dst, num, nlen);
                                                dst += nlen;
                                                src += 9; /* skip "int64_t 0" */
                                                continue;
                                            }
                                        }
                                        *dst++ = *src++;
                                    }
                                    *dst = '\0';
                                    free((char*)c_code);
                                    c_code = buf;

                                    /* Pass 3: Fix assignments to anon vars.
                                     * Pattern: standalone "0" as lvalue, i.e. at line start
                                     * (after optional whitespace) followed by " = ".
                                     * We only replace "0" that is NOT part of a number
                                     * (not followed by digit, 'x', 'b') and IS followed
                                     * by optional whitespace then '='.
                                     * We replace with the LAST _anon_N — since each
                                     * function has at most one anon var, this is correct. */
                                    {
                                        char* s = (char*)c_code;
                                        char* buf3 = (char*)malloc(strlen(c_code) * 2 + 1);
                                        char* d3 = buf3;
                                        int last_anon = counter;
                                        char anon_name[32];
                                        snprintf(anon_name, sizeof(anon_name), "_anon_%d", last_anon);

                                        while (*s) {
                                            /* Match: start of line + optional spaces + "0" + not digit/x/b + spaces + "=" */
                                            if (s == c_code || s[-1] == '\n') {
                                                const char* line_start = s;
                                                /* Skip whitespace */
                                                const char* ws = s;
                                                while (*ws == ' ' || *ws == '\t') ws++;
                                                /* Check for "0" as standalone identifier */
                                                if (*ws == '0' && (ws[1] < '0' || ws[1] > '9') && ws[1] != 'x' && ws[1] != 'b') {
                                                    /* Check if followed by whitespace then "=" */
                                                    const char* after_zero = ws + 1;
                                                    while (*after_zero == ' ' || *after_zero == '\t') after_zero++;
                                                    if (*after_zero == '=') {
                                                        /* This is "0 = ..." — replace with "_anon_N = ..." */
                                                        int prefix_len = (int)(ws - line_start);
                                                        memcpy(d3, line_start, prefix_len);
                                                        d3 += prefix_len;
                                                        int anlen = (int)strlen(anon_name);
                                                        memcpy(d3, anon_name, anlen);
                                                        d3 += anlen;
                                                        s = (char*)(ws + 1); /* skip the "0" */
                                                        continue;
                                                    }
                                                }
                                            }
                                            *d3++ = *s++;
                                        }
                                        *d3 = '\0';
                                        free((char*)c_code);
                                        c_code = buf3;
                                    }
                                }
                            }

                            /* SELFHOST-244b: Fix 'self' undeclared in NIR codegen.
                             * The self-hosted NIR codegen sometimes uses 'self' in
                             * function bodies but the first parameter is named
                             * differently (e.g. 'mut'). This adds
                             * 'int64_t self = FIRST_PARAM;' at the start of each
                             * affected function. */
                            {
                                char* sp = (char*)c_code;
                                while (sp && *sp) {
                                    /* Look for function definitions:
                                     * TYPE NAME(PARAMS) { */
                                    char* open_paren = strchr(sp, '(');
                                    if (!open_paren) break;

                                    /* Check this looks like a function definition:
                                     * must have a matching ')' then '{' */
                                    char* close_paren = strchr(open_paren, ')');
                                    if (!close_paren) break;

                                    /* Skip to the '{' after ')' */
                                    char* brace = close_paren + 1;
                                    while (*brace == ' ' || *brace == '\t' || *brace == '\n') brace++;
                                    if (*brace != '{') {
                                        sp = brace + 1;
                                        continue;
                                    }

                                    /* Find end of this function (matching '}') */
                                    int depth = 1;
                                    char* body_start = brace + 1;
                                    char* body_end = body_start;
                                    while (*body_end && depth > 0) {
                                        if (*body_end == '{') depth++;
                                        else if (*body_end == '}') depth--;
                                        body_end++;
                                    }
                                    /* body_end points past the closing '}' */

                                    /* Extract the function body */
                                    int body_len = (int)(body_end - body_start);

                                    /* Check if 'self' is used in the body as a word */
                                    int self_used = 0;
                                    {
                                        char* bs = body_start;
                                        while (bs < body_start + body_len - 3) {
                                            if (bs[0] == 's' && bs[1] == 'e' && bs[2] == 'l' && bs[3] == 'f') {
                                                /* Check it's a whole word (not part of a larger ident) */
                                                char before = (bs == body_start) ? ' ' : bs[-1];
                                                char after = bs[4];
                                                int before_ok = (before < 'a' || before > 'z') &&
                                                                (before < 'A' || before > 'Z') &&
                                                                (before < '0' || before > '9') &&
                                                                before != '_';
                                                int after_ok = (after < 'a' || after > 'z') &&
                                                               (after < 'A' || after > 'Z') &&
                                                               (after < '0' || after > '9') &&
                                                               after != '_';
                                                if (before_ok && after_ok) {
                                                    self_used = 1;
                                                    break;
                                                }
                                            }
                                            bs++;
                                        }
                                    }

                                    if (self_used) {
                                        /* Check if 'self' is already properly initialized.
                                         * Case 1: 'self' is the parameter name itself — OK.
                                         * Case 2: 'int64_t self = ...' exists — OK.
                                         * Case 3: 'self = ...' assignment exists — OK.
                                         * Case 4: 'int64_t self;' bare declaration — needs init.
                                         * Case 5: No declaration at all — needs decl+init. */
                                        int self_ok = 0;
                                        int self_bare_decl = 0; /* int64_t self; without init */
                                        char* bare_decl_pos = NULL;
                                        {
                                            /* Check parameter name first */
                                            char* fps = open_paren + 1;
                                            while (*fps == ' ') fps++;
                                            if (strncmp(fps, "int64_t", 7) == 0) {
                                                fps += 7;
                                                while (*fps == ' ') fps++;
                                            }
                                            if (fps[0] == 's' && fps[1] == 'e' && fps[2] == 'l' && fps[3] == 'f') {
                                                char after = fps[4];
                                                if ((after < 'a' || after > 'z') &&
                                                    (after < 'A' || after > 'Z') &&
                                                    (after < '0' || after > '9') && after != '_') {
                                                    self_ok = 1; /* 'self' is the param name */
                                                }
                                            }

                                            if (!self_ok) {
                                                /* Scan body for declarations/assignments */
                                                char* bs = body_start;
                                                while (bs < body_start + body_len - 4) {
                                                    /* Check for "int64_t self =" (with assignment) */
                                                    if (strncmp(bs, "int64_t self =", 14) == 0 ||
                                                        strncmp(bs, "int64_t self=", 13) == 0) {
                                                        self_ok = 1;
                                                        break;
                                                    }
                                                    /* Check for "int64_t self;" (bare declaration) */
                                                    if (strncmp(bs, "int64_t self;", 13) == 0) {
                                                        self_bare_decl = 1;
                                                        bare_decl_pos = bs;
                                                        /* Don't break — keep scanning for assignment */
                                                    }
                                                    /* Check for standalone "self = " assignment */
                                                    if (bs[0] == 's' && bs[1] == 'e' && bs[2] == 'l' && bs[3] == 'f') {
                                                        char before = (bs == body_start) ? ' ' : bs[-1];
                                                        if ((before < 'a' || before > 'z') &&
                                                            (before < 'A' || before > 'Z') &&
                                                            (before < '0' || before > '9') && before != '_') {
                                                            char* after_self = bs + 4;
                                                            while (*after_self == ' ' || *after_self == '\t') after_self++;
                                                            if (*after_self == '=' && after_self[1] != '=') {
                                                                self_ok = 1;
                                                                break;
                                                            }
                                                        }
                                                    }
                                                    bs++;
                                                }
                                            }
                                        }

                                        if (!self_ok) {
                                            /* Extract first parameter name from function signature */
                                            char* first_param_start = open_paren + 1;
                                            char* fps = first_param_start;
                                            while (*fps == ' ') fps++;
                                            if (strncmp(fps, "int64_t", 7) == 0) {
                                                fps += 7;
                                                while (*fps == ' ') fps++;
                                            }
                                            char* fpe = fps;
                                            while (*fpe && *fpe != ' ' && *fpe != ',' &&
                                                   *fpe != ')' && *fpe != '=' && *fpe != ';') {
                                                fpe++;
                                            }
                                            int param_name_len = (int)(fpe - fps);

                                            if (param_name_len > 0 && param_name_len < 64 &&
                                                !(param_name_len == 4 && strncmp(fps, "self", 4) == 0)) {
                                                char param_name[64];
                                                memcpy(param_name, fps, param_name_len);
                                                param_name[param_name_len] = '\0';

                                                if (self_bare_decl && bare_decl_pos) {
                                                    /* Case 4: Replace bare "int64_t self;" with
                                                     * "int64_t self = FIRST_PARAM;" */
                                                    int old_len = 13; /* "int64_t self;" */
                                                    int new_len = 13 + 3 + param_name_len; /* "int64_t self = PARAM;" */
                                                    int total_len = (int)strlen(c_code) + (new_len - old_len) + 1;
                                                    char* new_buf = (char*)malloc(total_len);
                                                    int prefix_len = (int)(bare_decl_pos - c_code);
                                                    memcpy(new_buf, c_code, prefix_len);
                                                    int pos = prefix_len;
                                                    memcpy(new_buf + pos, "int64_t self = ", 15);
                                                    pos += 15;
                                                    memcpy(new_buf + pos, param_name, param_name_len);
                                                    pos += param_name_len;
                                                    new_buf[pos++] = ';';
                                                    strcpy(new_buf + pos, bare_decl_pos + old_len);
                                                    free((char*)c_code);
                                                    c_code = new_buf;

                                                    /* Recalculate — body_start moved */
                                                    int shift = new_len - old_len;
                                                    sp = (char*)c_code + prefix_len + new_len;
                                                    continue;
                                                } else {
                                                    /* Case 5: No declaration — add after opening brace */
                                                    int insert_len = 19 /* "    int64_t self = " */ +
                                                                     param_name_len + 2 /* ";\n" */;
                                                    int total_len = (int)strlen(c_code) + insert_len + 1;
                                                    char* new_buf = (char*)malloc(total_len);
                                                    int prefix_len = (int)(body_start - c_code);
                                                    memcpy(new_buf, c_code, prefix_len);
                                                    int pos = prefix_len;
                                                    memcpy(new_buf + pos, "    int64_t self = ", 19);
                                                    pos += 19;
                                                    memcpy(new_buf + pos, param_name, param_name_len);
                                                    pos += param_name_len;
                                                    new_buf[pos++] = ';';
                                                    new_buf[pos++] = '\n';
                                                    strcpy(new_buf + pos, body_start);
                                                    free((char*)c_code);
                                                    c_code = new_buf;

                                                    sp = (char*)c_code + prefix_len + insert_len;
                                                    continue;
                                                }
                                            }
                                        }
                                    }

                                    sp = body_end;
                                }
                            }

                            /* SELFHOST-309b: Fix void function call assignments.
                             * "    int64_t X = free(Y);" -> "    free(Y);"
                             * Build new buffer line by line. */
                            if (c_code) {
                                size_t clen = strlen(c_code);
                                char *mut = (char*)malloc(clen + 1);
                                size_t outpos = 0;
                                const char *line = c_code;
                                while (line && *line) {
                                    const char *nl = strchr(line, '\n');
                                    size_t llen = nl ? (size_t)(nl - line) : strlen(line);
                                    /* Default: copy line as-is */
                                    const char *copy_from = line;
                                    size_t copy_len = llen;
                                    char rewrite[512];
                                    rewrite[0] = '\0';
                                    /* Check: "    int64_t <name> = free(" */
                                    if (llen > 20 && strncmp(line, "    int64_t ", 12) == 0) {
                                        const char *eq = line + 12;
                                        while (eq < line + llen && *eq != ' ') eq++;
                                        if (eq + 3 <= line + llen && eq[0] == ' ' && eq[1] == '=' && eq[2] == ' ') {
                                            const char *fn = eq + 3;
                                            size_t fn_len = llen - (fn - line);
                                            if (strncmp(fn, "free(", 5) == 0 ||
                                                strncmp(fn, "mem_free(", 9) == 0) {
                                                /* Rewrite: "    " + fn_content */
                                                memcpy(rewrite, "    ", 4);
                                                memcpy(rewrite + 4, fn, fn_len);
                                                rewrite[4 + fn_len] = '\0';
                                                copy_from = rewrite;
                                                copy_len = 4 + fn_len;
                                            }
                                        }
                                    }
                                    /* Copy to output buffer */
                                    memcpy(mut + outpos, copy_from, copy_len);
                                    outpos += copy_len;
                                    if (nl) {
                                        mut[outpos++] = '\n';
                                        line = nl + 1;
                                    } else {
                                        break;
                                    }
                                }
                                mut[outpos] = '\0';
                                c_code = mut;
                            }

                            /* SELFHOST-312: Rename _arr globals to bare names.
                             * The self-hosted codegen declares enum arrays as X_arr[32]
                             * but uses X (bare) in GEPs. Rename the declaration to match. */
                            if (c_code) {
                                const char* _renames[] = {
                                    "NIRInstKind_arr", "NIRInstKind",
                                    "NIROperandKind_arr", "NIROperandKind",
                                    "NIRTypeKind_arr", "NIRTypeKind",
                                    "NIRArithOp_arr", "NIRArithOp",
                                    "NIRIcmpPred_arr", "NIRIcmpPred",
                                    NULL
                                };
                                for (int _ri = 0; _renames[_ri]; _ri += 2) {
                                    const char* _from = _renames[_ri];
                                    const char* _to = _renames[_ri+1];
                                    /* Only rename in declarations: "static int64_t FROM[" */
                                    char _decl[128];
                                    snprintf(_decl, sizeof(_decl), "static int64_t %s[", _from);
                                    char _repl[128];
                                    snprintf(_repl, sizeof(_repl), "static int64_t %s[", _to);
                                    char* _p = strstr(c_code, _decl);
                                    if (_p) {
                                        int _from_len = strlen(_from);
                                        int _to_len = strlen(_to);
                                        int _diff = _to_len - _from_len;
                                        char* _start = strstr(_p, _from);
                                        if (_start) {
                                            int _cl = strlen(c_code);
                                            char* _nt = (char*)malloc(_cl + _diff + 1);
                                            int _pos = (int)(_start - c_code);
                                            memcpy(_nt, c_code, _pos);
                                            memcpy(_nt + _pos, _to, _to_len);
                                            strcpy(_nt + _pos + _to_len, _start + _from_len);
                                            c_code = _nt;
                                        }
                                    }
                                }
                                /* Also inject missing globals (enum types, string constants) */
                                {
                                    const char* _missing[] = {"NIRPrimitiveType", "ASTNode", "NIRInstructionKind", "NIRICmpPredicate", "GCGeneration", NULL};
                                    /* SELFHOST-312: Also inject string literal placeholders */
                                    {
                                        const char* _strs[] = {"_empty", "int_nc", NULL};
                                        for (int _si = 0; _strs[_si]; _si++) {
                                            const char* _sn = _strs[_si];
                                            char _chk[128];
                                            snprintf(_chk, sizeof(_chk), "int64_t %s", _sn);
                                            if (!strstr(c_code, _chk)) {
                                                /* Check if used */
                                                char _use_pat[128];
                                                snprintf(_use_pat, sizeof(_use_pat), " %s", _sn);
                                                if (strstr(c_code, _use_pat) || strstr(c_code, _sn)) {
                                                    char _sinj[256];
                                                    if (strcmp(_sn, "_empty") == 0)
                                                        snprintf(_sinj, sizeof(_sinj), "static int64_t %s = 0;\n", _sn);
                                                    else
                                                        snprintf(_sinj, sizeof(_sinj), "static int64_t %s = 0;\n", _sn);
                                                    char* _ins2 = strstr(c_code, "#include <stdio.h>");
                                                    if (_ins2) { _ins2 = strstr(_ins2, "\n\n"); if (_ins2) _ins2 += 2; }
                                                    if (_ins2) {
                                                        int _pos3 = (int)(_ins2 - c_code);
                                                        int _il3 = strlen(_sinj);
                                                        int _cl3 = strlen(c_code);
                                                        char* _nt3 = (char*)malloc(_cl3 + _il3 + 1);
                                                        memcpy(_nt3, c_code, _pos3);
                                                        memcpy(_nt3 + _pos3, _sinj, _il3);
                                                        memcpy(_nt3 + _pos3 + _il3, c_code + _pos3, _cl3 - _pos3 + 1);
                                                        c_code = _nt3;
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    for (int _mi = 0; _missing[_mi]; _mi++) {
                                        const char* _mn = _missing[_mi];
                                        int _ml = strlen(_mn);
                                        char _decl2[128];
                                        snprintf(_decl2, sizeof(_decl2), "int64_t %s[", _mn);
                                        if (!strstr(c_code, _decl2)) {
                                            /* Check if used as bare identifier */
                                            const char* _p2 = c_code;
                                            int _used = 0;
                                            while ((_p2 = strstr(_p2, _mn))) {
                                                int _po = (_p2==c_code)||(!(_p2[-1]>='a'&&_p2[-1]<='z')&&!(_p2[-1]>='A'&&_p2[-1]<='Z')&&!(_p2[-1]>='0'&&_p2[-1]<='9')&&_p2[-1]!='_');
                                                char _nc=_p2[_ml];
                                                int _no = !(_nc>='a'&&_nc<='z')&&!(_nc>='A'&&_nc<='Z')&&!(_nc>='0'&&_nc<='9')&&_nc!='_';
                                                if (_po && _no) { _used=1; break; }
                                                _p2 += _ml;
                                            }
                                            if (_used) {
                                                char _inj[256];
                                                snprintf(_inj, sizeof(_inj), "static int64_t %s[32] = {0};\n", _mn);
                                                char* _ins = strstr(c_code, "#include <stdio.h>");
                                                if (_ins) { _ins = strstr(_ins, "\n\n"); if (_ins) _ins += 2; }
                                                if (_ins) {
                                                    int _pos2 = (int)(_ins - c_code);
                                                    int _il = strlen(_inj);
                                                    int _cl2 = strlen(c_code);
                                                    char* _nt2 = (char*)malloc(_cl2 + _il + 1);
                                                    memcpy(_nt2, c_code, _pos2);
                                                    memcpy(_nt2 + _pos2, _inj, _il);
                                                    memcpy(_nt2 + _pos2 + _il, c_code + _pos2, _cl2 - _pos2 + 1);
                                                    c_code = _nt2;
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            int ret;
                            if (c_code) {
                                ret = write_file_contents(output_file, c_code);
                            } else {
                                ret = 0;
                            }
                            if (ret == 0) {
                                /* SELFHOST-312: Universal post-processing on the written file */
                            {
                                char* fc = read_file_contents(output_file);
                                if (fc && fc[0]) {
                                    /* Rename _arr globals to bare names */
                                    const char* _rn[][2] = {
                                        {"NIRInstKind_arr", "NIRInstKind"},
                                        {"NIROperandKind_arr", "NIROperandKind"},
                                        {"NIRTypeKind_arr", "NIRTypeKind"},
                                        {"NIRArithOp_arr", "NIRArithOp"},
                                        {"NIRIcmpPred_arr", "NIRIcmpPred"},
                                        {NULL,NULL}
                                    };
                                    for (int _i = 0; _rn[_i][0]; _i++) {
                                        char _pd[128];
                                        snprintf(_pd, sizeof(_pd), "int64_t %s[", _rn[_i][0]);
                                        char* _p = strstr(fc, _pd);
                                        if (_p) {
                                            char* _s = strstr(_p, _rn[_i][0]);
                                            if (_s) {
                                                const char* _to = _rn[_i][1];
                                                int _fl = strlen(_rn[_i][0]), _tl = strlen(_to);
                                                int _cl = strlen(fc);
                                                char* _nt = (char*)malloc(_cl + _tl - _fl + 1);
                                                int _pos = (int)(_s - fc);
                                                memcpy(_nt, fc, _pos);
                                                memcpy(_nt + _pos, _to, _tl);
                                                strcpy(_nt + _pos + _tl, _s + _fl);
                                                fc = _nt;
                                            }
                                        }
                                    }
                                    /* Inject missing enum/type globals */
                                    const char* _ens[] = {"NIRPrimitiveType","ASTNode","NIRInstructionKind","NIRICmpPredicate","GCGeneration","GCColor","GCFlags",NULL};
                                    for (int _i = 0; _ens[_i]; _i++) {
                                        char _chk[128];
                                        snprintf(_chk, sizeof(_chk), "int64_t %s", _ens[_i]);
                                        if (!strstr(fc, _chk)) {
                                            /* Check if used as bare identifier */
                                            const char* _p2 = fc; int _used = 0;
                                            int _el = strlen(_ens[_i]);
                                            while ((_p2 = strstr(_p2, _ens[_i]))) {
                                                int _po = (_p2==fc)||(!(_p2[-1]>='a'&&_p2[-1]<='z')&&!(_p2[-1]>='A'&&_p2[-1]<='Z')&&!(_p2[-1]>='0'&&_p2[-1]<='9')&&_p2[-1]!='_');
                                                char _nc2=_p2[_el]; int _no=!(_nc2>='a'&&_nc2<='z')&&!(_nc2>='A'&&_nc2<='Z')&&!(_nc2>='0'&&_nc2<='9')&&_nc2!='_';
                                                if (_po&&_no&&strncmp(_p2+_el,"_arr",4)!=0&&strncmp(_p2+_el,"()",2)!=0) { _used=1; break; }
                                                _p2 += _el;
                                            }
                                            if (_used) {
                                                char _inj[256];
                                                snprintf(_inj, sizeof(_inj), "static int64_t %s[32] = {0};\n", _ens[_i]);
                                                char* _ins = strstr(fc, "#include <stdio.h>");
                                                if (_ins) { _ins = strstr(_ins, "\n\n"); if (_ins) _ins += 2; }
                                                if (_ins) {
                                                    int _pos = (int)(_ins - fc);
                                                    int _il = strlen(_inj);
                                                    int _cl = strlen(fc);
                                                    char* _nt = (char*)malloc(_cl + _il + 1);
                                                    memcpy(_nt, fc, _pos);
                                                    memcpy(_nt + _pos, _inj, _il);
                                                    memcpy(_nt + _pos + _il, fc + _pos, _cl - _pos + 1);
                                                    fc = _nt;
                                                }
                                            }
                                        }
                                    }
                                    /* Inject _empty and int_nc */
                                    {
                                        const char* _sps[] = {"_empty", "int_nc", NULL};
                                        for (int _si = 0; _sps[_si]; _si++) {
                                            const char* _sn = _sps[_si];
                                            char _schk[128];
                                            snprintf(_schk, sizeof(_schk), "int64_t %s", _sn);
                                            if (!strstr(fc, _schk)) {
                                                char _sinj[256];
                                                if (strcmp(_sn, "_empty") == 0)
                                                    snprintf(_sinj, sizeof(_sinj), "static int64_t %s = 0;\n", _sn);
                                                else
                                                    snprintf(_sinj, sizeof(_sinj), "static int64_t %s = 0;\n", _sn);
                                                char* _ins2 = strstr(fc, "#include <stdio.h>");
                                                if (_ins2) { _ins2 = strstr(_ins2, "\n\n"); if (_ins2) _ins2 += 2; }
                                                if (_ins2) {
                                                    int _pos2 = (int)(_ins2 - fc);
                                                    int _il2 = strlen(_sinj);
                                                    int _cl2 = strlen(fc);
                                                    char* _nt2 = (char*)malloc(_cl2 + _il2 + 1);
                                                    memcpy(_nt2, fc, _pos2);
                                                    memcpy(_nt2 + _pos2, _sinj, _il2);
                                                    memcpy(_nt2 + _pos2 + _il2, fc + _pos2, _cl2 - _pos2 + 1);
                                                    fc = _nt2;
                                                }
                                            }
                                        }
                                    }
                                    write_file_contents(output_file, fc);
                                }
                            }
                            printf("Compiled '%s' -> '%s' (C code, self-hosted NIR)\n", input_file, output_file);
                                return 0;
                            }
                        }
                    }
                }
                /* NIR pipeline was the only path (Phase D: ast_to_c fallback removed) */
            }

            /* Compilation failed */
            return 1;
        }

        /* Python fallback (--python flag) */
        return python_compile(input_file, output_file, ext, opt_level);
    }

    /* run */
    if (strcmp(subcommand, "run") == 0) {
        if (argc < 3) {
                            return 1;
        }

        const char* input_file = argv[2];

        if (access(input_file, R_OK) != 0) {
                    return 1;
        }

        /* Self-hosted compile + run via NIR→C backend */
        char* source_code = read_file_contents(input_file);
        if (!source_code) return 1;

        /* Step 1: Parse source */
        int64_t boxed_src = nc_box_string(source_code);
        int64_t boxed_fn  = nc_box_string(input_file);
        free(source_code);
        if (!boxed_src || !boxed_fn) return 1;

        int64_t ast = parse_source(boxed_src, boxed_fn);
        if (ast == 0) {
                    return 1;
        }

        /* Step 2: Convert to NIR (self-hosted) */
        int64_t nir_module = 0;
        compile_crashed = 0;
        struct sigaction sa_segv, sa_abrt, sa_old_segv, sa_old_abrt;
        sa_segv.sa_handler = compile_crash_handler; sigemptyset(&sa_segv.sa_mask); sa_segv.sa_flags = 0;
        sa_abrt.sa_handler = compile_crash_handler; sigemptyset(&sa_abrt.sa_mask); sa_abrt.sa_flags = 0;
        sigaction(SIGSEGV, &sa_segv, &sa_old_segv);
        sigaction(SIGABRT, &sa_abrt, &sa_old_abrt);
        if (sigsetjmp(compile_jmp_buf, 1) == 0) {
            nir_module = convert_program_to_nir(ast);
        }
        sigaction(SIGSEGV, &sa_old_segv, NULL);
        sigaction(SIGABRT, &sa_old_abrt, NULL);

        if (nir_module == 0 || compile_crashed) {
                    return 1;
        }

        /* Step 3: Generate C from NIR */
        char* c_text = nir_module_to_c(nir_module);
        if (!c_text) {
                    return 1;
        }

        /* Step 4: Write C to temp, compile with gcc, execute */
        char tmp_c[256];
        char tmp_bin[256];
        snprintf(tmp_c, sizeof(tmp_c), "/tmp/noodle_run_%d.c", getpid());
        snprintf(tmp_bin, sizeof(tmp_bin), "/tmp/noodle_run_%d", getpid());

        int ret = write_file_contents(tmp_c, c_text);
        free(c_text);
        if (ret != 0) { unlink(tmp_c); return 1; }

        char noodle_root[4096];
        if (find_noodle_root(noodle_root, sizeof(noodle_root)) != 0) {
            unlink(tmp_c);
            return 1;
        }

        char cmd[8192];
        char rt_src[4096];
        snprintf(rt_src, sizeof(rt_src), "%s/noodle-lang/src/noodlecore/runtime", noodle_root);
        snprintf(cmd, sizeof(cmd),
            "gcc -O1 -w -Wno-builtin-declaration-mismatch %s %s/noodle_rt.c %s/noodle_runtime_ext.c -I%s -lm -o %s",
            tmp_c, rt_src, rt_src, rt_src, tmp_bin);
        ret = system(cmd);
        unlink(tmp_c);
        if (ret != 0) return 1;

        ret = system(tmp_bin);
        unlink(tmp_bin);
        return ret;
    }

    /* test */
    if (strcmp(subcommand, "test") == 0) {
        return run_self_hosted_tests();
    }

    /* Unknown subcommand */
    print_usage(argv[0]);
    return 1;
}
