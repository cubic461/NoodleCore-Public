#!/usr/bin/env python3
"""
NoodleCore C Backend — NIR to C Code Generator

Generates C source code from NIR (NoodleCore Intermediate Representation).
In flat_i64 mode, all types map to int64_t, making the translation straightforward.

Pipeline: .nc → NIR → C source → gcc -O1 → .o → link

Author: NoodleCore Compiler Team
Created: 2026-05-15
"""

import os
import sys

# Add parent directories to path for imports
_this_dir = os.path.dirname(os.path.abspath(__file__))
_root_dir = os.path.abspath(os.path.join(_this_dir, '..', '..', '..'))
if _root_dir not in sys.path:
    sys.path.insert(0, _root_dir)

from dataclasses import dataclass, field
from typing import Optional, Any, List, Dict, Set, Tuple

# Import NIR types - use noodlecore.nir.ast (same module as nc_to_nir produces)
from noodlecore.nir.ast import (
    NIRModule, Function, BasicBlock, Parameter,
    NIRInstruction, NIRType, PrimitiveTypeNode, PrimitiveType,
    PointerType, StructType, OptionalType,
    Register, GlobalSymbol, Literal, MemoryRef, CastExpr,
    ArithmeticInst, LoadInst, StoreInst, AllocInst,
    BranchInst, ConditionalBranchInst, ReturnInst, CallInst,
    ICmpInst, GEPInst, BitcastInst, SelectInst,
    NullPtrInst, IsNullInst, NullCoalescingInst,
)


# ---------------------------------------------------------------------------
# C Name Utilities
# ---------------------------------------------------------------------------

# internal-ref: NC builtin functions emitted as static inline in the C preamble.
# When an undeclared register has the same name, we must rename it to avoid
# "called object type 'int64_t' is not a function or function pointer" errors.
_NC_BUILTIN_FUNCS = {
    'set', 'get', 'dict', 'list', 'append', 'len', 'print', 'range',
    'to_string', 'to_int', 'to_float',
}

C_KEYWORDS = {
    'auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do',
    'double', 'else', 'enum', 'extern', 'float', 'for', 'goto', 'if',
    'inline', 'int', 'long', 'register', 'restrict', 'return', 'short',
    'signed', 'sizeof', 'static', 'struct', 'switch', 'typedef', 'union',
    'unsigned', 'void', 'volatile', 'while', '_Bool', '_Complex', '_Imaginary',
    'NULL', 'stdin', 'stdout', 'stderr', 'true', 'false', 'bool',
    # GCC extensions that conflict
    'typeof', 'typeof__', '__typeof__', '__typeof',
}


def c_safe_name(name: str) -> str:
    """Make a name safe for C identifiers."""
    if not name:
        return '_'
    # Strip LLVM-style prefixes
    name = name.lstrip('%@')
    # Replace invalid chars with underscore
    result = []
    for ch in name:
        if ch.isalnum() or ch == '_':
            result.append(ch)
        elif ch == '.':
            result.append('_dot_')
        elif ch == '-':
            result.append('_dash_')
        else:
            result.append('_')
    name = ''.join(result)
    # Ensure doesn't start with digit
    if name and name[0].isdigit():
        name = '_' + name
    # Avoid C keywords
    if name in C_KEYWORDS:
        name = name + '_nc'
    return name if name else '_'


def c_escape_string(s: str) -> str:
    """Escape a string for C string literal."""
    result = []
    for ch in s:
        if ch == '\\':
            result.append('\\\\')
        elif ch == '"':
            result.append('\\"')
        elif ch == '\n':
            result.append('\\n')
        elif ch == '\t':
            result.append('\\t')
        elif ch == '\r':
            result.append('\\r')
        elif ch == '\0':
            result.append('\\0')
        elif ord(ch) < 32:
            result.append(f'\\x{ord(ch):02x}')
        elif ord(ch) > 126:
            # Use octal escapes for non-ASCII to avoid hex runaway
            # (C \x reads all hex digits: \x2192 overflows; \NNN is max 3 digits)
            for b in ch.encode('utf-8'):
                result.append(f'\\{b:03o}')
        else:
            result.append(ch)
    return ''.join(result)


# ---------------------------------------------------------------------------
# Standard Runtime Declarations
# ---------------------------------------------------------------------------

STANDARD_RUNTIME = {
    '_nc_fop': ('int64_t', ['const char*', 'int64_t', 'int64_t']),
    '_nc_fcmp_i': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '_nc_fadd': ('int64_t', ['int64_t', 'int64_t']),
    '_nc_fsub': ('int64_t', ['int64_t', 'int64_t']),
    '_nc_fmul': ('int64_t', ['int64_t', 'int64_t']),
    '_nc_fdiv': ('int64_t', ['int64_t', 'int64_t']),
    '_nc_to_float': ('int64_t', ['int64_t']),
    '_nc_to_int': ('int64_t', ['int64_t']),
    '_nc_fcmp_lt': ('int64_t', ['int64_t', 'int64_t']),
    '_nc_fcmp_eq': ('int64_t', ['int64_t', 'int64_t']),
    'string_starts_with': ('int64_t', ['int64_t', 'int64_t']),
    'string_ends_with': ('int64_t', ['int64_t', 'int64_t']),
    'string_split': ('int64_t', ['int64_t', 'int64_t']),
    'isinstance': ('int64_t', ['int64_t', 'int64_t']),
    'alloc': ('int64_t', ['int64_t']),
    'free': ('int64_t', ['int64_t']),  # internal-ref: codegen assigns result, must return int64_t
    'mem_write': ('void', ['int64_t', 'int64_t']),
    'mem_read': ('int64_t', ['int64_t']),
    'len': ('int64_t', ['int64_t']),
    '__len__': ('int64_t', ['int64_t']),
    '__builtin_array_length': ('int64_t', ['int64_t']),
    'nc_split': ('int64_t', ['int64_t', 'int64_t']),
    # internal-ref: legacy-transpiler runtime-helpers (nc_runtime_min.c) — zonder
    # deze prototypes bleef int-return (impliciet decl) → pointer-trunc.
    '__nc_str_upper': ('int64_t', ['int64_t']),
    '__nc_str_lower': ('int64_t', ['int64_t']),
    '__nc_str_trim': ('int64_t', ['int64_t']),
    '__nc_str_ltrim': ('int64_t', ['int64_t']),
    '__nc_str_rtrim': ('int64_t', ['int64_t']),
    '__nc_str_reverse': ('int64_t', ['int64_t']),
    '__nc_str_repeat': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_char_to_string': ('int64_t', ['int64_t']),
    '__nc_str_split': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_str_join': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_array_length': ('int64_t', ['int64_t']),
    '__nc_to_hex': ('int64_t', ['int64_t']),
    '__nc_to_oct': ('int64_t', ['int64_t']),
    '__nc_is_numeric': ('int64_t', ['int64_t']),
    '__nc_datediff': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__nc_dateadd': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__nc_datepart': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_dateserial': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__nc_datetimeserial': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),  # internal-ref datetime-literal
    '__nc_format_date': ('int64_t', ['int64_t', 'int64_t']),  # internal-ref date-format runtime-helper
    # internal-ref: legacy Err-object emulatie (getters int64 / setters void)
    '__nc_err_number': ('int64_t', []),
    '__nc_err_number_set': ('void', ['int64_t']),
    '__nc_err_description': ('int64_t', []),
    '__nc_err_description_set': ('void', ['int64_t']),
    '__nc_err_source': ('int64_t', []),
    '__nc_err_source_set': ('void', ['int64_t']),
    '__nc_err_clear': ('void', []),
    '__nc_err_raise': ('void', ['int64_t', 'int64_t', 'int64_t']),
    # internal-ref: NC-GFX Tier 0 runtime (nc_gfx_runtime.c) — framebuffer
    # PNG-writer (stored deflate, geen zlib-dep) + ANSI-render + itoa-helper.
    'gfx_write_png': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'gfx_render_ansi': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'gfx_itoa': ('int64_t', ['int64_t', 'int64_t']),
    # internal-ref FASE 1: Cocoa venster-backend (nc_gfx_cocoa.m) — OS-shim:
    # window/blit/events. Animatie-wiskunde blijft volledig in .nc.
    'gfx_win_open': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'gfx_win_blit': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'gfx_poll': ('int64_t', []),
    'gfx_last_key': ('int64_t', []),
    'gfx_msec': ('int64_t', []),
    'gfx_win_close': ('int64_t', []),
    # internal-ref FASE 2B: char-code helper (tekst-iteratie in .nc)
    'gfx_char_code': ('int64_t', ['int64_t', 'int64_t']),
    # internal-ref FASE 3: PNG-writer voor typed *int64 buffers (gfx3d-stack,
    # leest raw ptr[0] — spiegel van nc_gfx_write_png die +2 leest)
    'gfx3d_write_png': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    # internal-ref FASE 4: gfx-HAL backend-scan + dispatch (nc_gfx_hal.c).
    # Policy (scan-volgorde, env-override) zit in de runtime; .nc ziet
    # één uniforme facade: init/backend/open/blit/poll/last_key/frames/close.
    'gfx_hal_init': ('int64_t', []),
    'gfx_hal_backend': ('int64_t', []),
    'gfx_hal_open': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'gfx_hal_blit': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'gfx_hal_poll': ('int64_t', []),
    'gfx_hal_last_key': ('int64_t', []),
    'gfx_hal_frames': ('int64_t', []),
    'gfx_hal_close': ('int64_t', []),
    '__nc_environ': ('int64_t', ['int64_t']),
    '__nc_format': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_format_f64': ('int64_t', ['int64_t', 'int64_t']),
    'nc_datetime_now': ('int64_t', []),
    'nc_datetime_year': ('int64_t', ['int64_t']),
    'nc_datetime_month': ('int64_t', ['int64_t']),
    'nc_datetime_day': ('int64_t', ['int64_t']),
    'nc_datetime_hour': ('int64_t', ['int64_t']),
    'nc_datetime_minute': ('int64_t', ['int64_t']),
    'nc_datetime_second': ('int64_t', ['int64_t']),
    'nc_string_replace': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_string_to_int': ('int64_t', ['int64_t']),
    'nc_string_to_float': ('int64_t', ['int64_t']),
    'nc_str': ('int64_t', ['int64_t']),
    '__builtin_alloc': ('int64_t*', ['int64_t']),  # Returns NoodleArray pointer
    'noodle_alloc': ('int64_t', ['int64_t']),  # internal-ref fix: match memory.nc (returns int64_t, not int64_t*)
    '__builtin_int_to_string': ('int64_t', ['int64_t']),
    'push': ('int64_t', ['int64_t', 'int64_t']),
    'get': ('int64_t', ['int64_t', 'int64_t']),
    'set': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'get8': ('int64_t', ['int64_t', 'int64_t']),
    'set8': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    # SIMD vector operations (BENCH-FIX: AVX-512)
    'vec_add': ('void', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'vec_mul': ('void', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'vec_scale': ('void', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'vec_dot': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'vec_sum': ('int64_t', ['int64_t', 'int64_t']),
    'realloc': ('int64_t', ['int64_t', 'int64_t']),
    'print': ('int64_t', ['int64_t']),
    'print_str': ('void', ['int64_t']),
    'print_int': ('void', ['int64_t']),
    'print_nl': ('void', []),
    '__builtin_print': ('int64_t', ['int64_t']),
    '__builtin_print_str': ('int64_t', ['int64_t']),
    '__builtin_print_int': ('int64_t', ['int64_t']),
    '__builtin_print_float': ('int64_t', ['int64_t']),
    'print_float': ('int64_t', ['int64_t']),
    'memcpy': ('void', ['int64_t', 'int64_t', 'int64_t']),
    'memset': ('void', ['int64_t', 'int64_t', 'int64_t']),
    'strcmp': ('int64_t', ['int64_t', 'int64_t']),
    'strncmp': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_string_substring': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_string_char_at': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_string_length': ('int64_t', ['int64_t']),
    'str_from_int': ('int64_t', ['int64_t']),
    # User-facing string operation aliases (safe __nc_ prefix, NOT __builtin_)
    'length': ('int64_t', ['int64_t']),
    'substring': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'str': ('int64_t', ['int64_t']),
    'vm_read_i64_at': ('int64_t', ['int64_t', 'int64_t']),
    'vm_write_i64_at': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'array_length_int': ('int64_t', ['int64_t']),
    'array_set_at': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_strcat': ('int64_t', ['int64_t', 'int64_t']),
    'string_concat': ('int64_t', ['int64_t', 'int64_t']),
    'nc_strequals': ('int64_t', ['int64_t', 'int64_t']),
    'string_equals': ('int64_t', ['int64_t', 'int64_t']),
    # Python transpiler utility functions
    '__abs': ('int64_t', ['int64_t']),
    '__min': ('int64_t', ['int64_t', 'int64_t']),
    '__max': ('int64_t', ['int64_t', 'int64_t']),
    '__pow': ('int64_t', ['int64_t', 'int64_t']),
    '__array_sum': ('int64_t', ['int64_t', 'int64_t']),
    '__array_any': ('int64_t', ['int64_t', 'int64_t']),
    '__array_all': ('int64_t', ['int64_t', 'int64_t']),
    '__array_sort': ('int64_t', ['int64_t', 'int64_t']),
    'string_repeat': ('int64_t', ['int64_t', 'int64_t']),
    'string_join': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'string_upper': ('int64_t', ['int64_t']),
    'string_lower': ('int64_t', ['int64_t']),
    'string_trim': ('int64_t', ['int64_t']),
    'string_starts_with': ('int64_t', ['int64_t', 'int64_t']),
    'string_ends_with': ('int64_t', ['int64_t', 'int64_t']),
    'string_contains': ('int64_t', ['int64_t', 'int64_t']),
    'nc_chr': ('int64_t', ['int64_t']),
    'chr': ('int64_t', ['int64_t']),
    'file_read': ('int64_t', ['int64_t']),
    'file_write': ('int64_t', ['int64_t', 'int64_t']),
    'file_append': ('int64_t', ['int64_t', 'int64_t']),
    'nc_tcp_listen_impl': ('int64_t', ['int64_t', 'int64_t']),
    'nc_tcp_accept_impl': ('int64_t', ['int64_t']),
    'nc_tcp_recv_impl': ('int64_t', ['int64_t', 'int64_t']),
    'nc_tcp_recv_request': ('int64_t', ['int64_t', 'int64_t']),  # internal-ref: recv incl. POST-body (Content-Length)
    'nc_tcp_accept_poll': ('int64_t', ['int64_t', 'int64_t']),   # internal-ref: accept met timeout (scheduler-lus)
    'nc_tcp_free': ('void', ['int64_t']),                         # internal-ref: free van recv_request-buffer
    'nc_tcp_send_impl': ('int64_t', ['int64_t', 'int64_t']),
    'nc_tcp_close_impl': ('void', ['int64_t']),
    'nc_http_extract_path_impl': ('int64_t', ['int64_t']),
    # internal-ref: NC process primitives (subprocess met pipes, int64-ABI)
    'nc_arr_data': ('int64_t', ['int64_t']),
    # internal-ref (25okt): generieke dlopen-FFI — NC laadt eigen C-libs (zoals
    # libncspark_tok.dylib) zonder python-laag; zie nc_runtime_min.c
    'nc_dlopen': ('int64_t', ['int64_t']),
    'nc_dlsym': ('int64_t', ['int64_t', 'int64_t']),
    'nc_dlopen_call0': ('int64_t', ['int64_t']),
    'nc_dlopen_call1': ('int64_t', ['int64_t', 'int64_t']),
    'nc_dlopen_call2': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_dlopen_call3': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'nc_dlopen_call4': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'nc_proc_spawn': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'nc_proc_spawn_cwd': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'nc_proc_read_line': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_proc_read_line_poll': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),  # internal-ref: read_line met poll-timeout (server health tijdens prefill)
    'nc_proc_write_line': ('int64_t', ['int64_t', 'int64_t']),
    'nc_proc_close_fd': ('void', ['int64_t']),
    'nc_proc_wait': ('int64_t', ['int64_t']),
    'nc_proc_kill': ('int64_t', ['int64_t']),
    'sys_exec': ('int64_t', ['int64_t']),
    'env_get': ('int64_t', ['int64_t']),
    'nc_argv': ('int64_t', ['int64_t']),
    'nc_argc': ('int64_t', []),
    'string_replace': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'string_trim': ('int64_t', ['int64_t']),
    'string_split_lines': ('int64_t', ['int64_t']),
    'string_contains': ('int64_t', ['int64_t', 'int64_t']),
    'string_upper': ('int64_t', ['int64_t']),
    'string_lower': ('int64_t', ['int64_t']),
    'str_ends_with': ('int64_t', ['int64_t', 'int64_t']),
    # New string methods (P1: string/list stdlib expansion)
    'string_lstrip': ('int64_t', ['int64_t']),
    'string_rstrip': ('int64_t', ['int64_t']),
    'string_is_digit': ('int64_t', ['int64_t']),
    'string_is_alpha': ('int64_t', ['int64_t']),
    'string_is_alnum': ('int64_t', ['int64_t']),
    'string_count': ('int64_t', ['int64_t', 'int64_t']),
    'string_zfill': ('int64_t', ['int64_t', 'int64_t']),
    # List methods
    '__list_remove': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__list_extend': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    '__list_reverse': ('int64_t', ['int64_t', 'int64_t']),
    '__list_index': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__list_append': ('int64_t', ['int64_t', 'int64_t']),
    # New builtins (B1: builtin expansion)
    '__round': ('int64_t', ['int64_t', 'int64_t']),
    '__chr': ('int64_t', ['int64_t']),
    '__ord': ('int64_t', ['int64_t']),
    '__to_hex': ('int64_t', ['int64_t']),
    '__array_sum': ('int64_t', ['int64_t', 'int64_t']),
    '__array_any': ('int64_t', ['int64_t', 'int64_t']),
    '__array_all': ('int64_t', ['int64_t', 'int64_t']),
    'file_exists': ('int64_t', ['int64_t']),
    'file_size': ('int64_t', ['int64_t']),
    'dir_list': ('int64_t', ['int64_t']),
    'nc_exit': ('void', ['int64_t']),
    'split': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_range': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_free': ('void', ['int64_t']),
    '__builtin_copy': ('void', ['int64_t', 'int64_t', 'int64_t']),
    'nc_mem_free': ('void', ['int64_t']),
    'nc_mem_copy': ('void', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_path_split_free': ('void', ['int64_t']),
    '__builtin_exit': ('void', ['int64_t']),
    '__builtin_abort': ('void', []),
    '__builtin_split': ('int64_t', ['int64_t', 'int64_t']),
    # SELFHOST-069: Native C struct field registry (from nc_to_c_extra.c)
    'nc_lookup_struct_field': ('int64_t', ['int64_t', 'int64_t']),
    'nc_register_struct_field': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_register_all_structs': ('void', []),
    # nc_to_c_extra.c overrides
    'parse_cast': ('int64_t', ['int64_t']),
    '__nc_string_concat': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_string_equals': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_string_length': ('int64_t', ['int64_t']),
    '__nc_string_char_at': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_string_substring': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__nc_string_index_of': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_int_to_string': ('int64_t', ['int64_t']),
    '__builtin_string_char_code': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_string_from_char_code': ('int64_t', ['int64_t']),
    '__builtin_env_get': ('int64_t', ['int64_t']),
    '__builtin_path_split': ('int64_t', ['int64_t']),
    # NC Tensor f32 runtime (6 jul 2026) — for MoE/LLM inference
    'zeros_f32': ('int64_t', ['int64_t', 'int64_t']),
    'ones_f32': ('int64_t', ['int64_t', 'int64_t']),
    'get_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'set_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'random_f32': ('int64_t', ['int64_t', 'int64_t']),
    'matmul_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'add_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'mul_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'mul_scalar_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'silu_f32': ('int64_t', ['int64_t', 'int64_t']),
    'swiglu_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'softmax_f32': ('int64_t', ['int64_t', 'int64_t']),
    'top_k_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'weighted_add_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'rmsnorm_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'relu_f32': ('int64_t', ['int64_t', 'int64_t']),
    'gelu_f32': ('int64_t', ['int64_t', 'int64_t']),
    'from_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    # NC Tensor helper functions (C runtime)
    'set_threads': ('void', ['int64_t']),
    'get_threads': ('int64_t', []),
    'time_ms': ('int64_t', []),
    # print_int removed — conflicts with io.nc print_int(int64_t)
    'save_weight': ('int64_t', ['int64_t', 'int64_t']),
    'load_weight': ('int64_t', ['int64_t']),
    'rope': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'attention': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'argmax': ('int64_t', ['int64_t', 'int64_t']),
    'kv_init': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'kv_write': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'kv_attention': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'gguf_open': ('int64_t', ['int64_t', 'int64_t']),
    'gguf_load_tensor': ('int64_t', ['int64_t', 'int64_t']),
    'gguf_load_expert': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'gguf_close': ('void', ['int64_t']),
    'gguf_hidden': ('int64_t', ['int64_t']),
    'gguf_inter': ('int64_t', ['int64_t']),
    'gguf_n_experts': ('int64_t', ['int64_t']),
    'gguf_n_active': ('int64_t', ['int64_t']),
    'gguf_n_layers': ('int64_t', ['int64_t']),
    'gguf_vocab': ('int64_t', ['int64_t']),
    'q8_gemv': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'f32_gemv': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'vocab_argmax': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'moe_ffn': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'layer_gemv': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'fused_qkv': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'qk_norm': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'rope_inplace': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'get_fused_k': ('int64_t', []),
    'get_fused_v': ('int64_t', []),
    'embed_lookup': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'lora_gemv': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'print_tensor': ('void', ['int64_t', 'int64_t']),
    'get_elem': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'get_flat': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'set_f32': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    '__builtin_substring': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_sleep_ms': ('void', ['int64_t']),
    '__builtin_time_now_ns': ('int64_t', []),
    '__builtin_time_ns': ('int64_t', []),
    '__builtin_string_length': ('int64_t', ['int64_t']),
    '__builtin_string_find': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_string_replace': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_string_substring': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_string_char_at': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_read_all': ('int64_t', ['int64_t']),
    '__builtin_file_write_all': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_exists': ('int64_t', ['int64_t']),
    '__builtin_file_size': ('int64_t', ['int64_t']),
    '__builtin_file_open': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_open_read': ('int64_t', ['int64_t']),
    '__builtin_file_open_write': ('int64_t', ['int64_t']),
    '__builtin_file_open_append': ('int64_t', ['int64_t']),
    '__builtin_file_read': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_file_write_str': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_write': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_file_close': ('int64_t', ['int64_t']),
    # NOO-3455: binaire IO op een file-index-handle (zie __nc_file_write_bytes /
    # __nc_file_read_bytes in de emitted helpers + de #defines in
    # nc_runtime_builtins.h).
    '__builtin_file_write_bytes': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_file_read_bytes_into': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_mkdir': ('int64_t', ['int64_t']),
    '__builtin_dir_list': ('int64_t', ['int64_t']),
    '__builtin_file_join_path': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_get_basename': ('int64_t', ['int64_t']),
    '__builtin_file_get_directory': ('int64_t', ['int64_t']),
    '__builtin_file_is_directory': ('int64_t', ['int64_t']),
    '__builtin_file_create_directories': ('int64_t', ['int64_t']),
    '__builtin_trim': ('int64_t', ['int64_t']),
    '__builtin_trim_left': ('int64_t', ['int64_t']),
    '__builtin_to_upper': ('int64_t', ['int64_t']),
    '__builtin_to_lower': ('int64_t', ['int64_t']),
    '__builtin_replace': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_sys_exec': ('int64_t', ['int64_t']),
    '__builtin_int_to_string': ('int64_t', ['int64_t']),
    '__builtin_get_hostname': ('int64_t', []),
    '__builtin_is_reachable': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_acos': ('int64_t', ['int64_t']),
    '__builtin_asin': ('int64_t', ['int64_t']),
    '__builtin_atan': ('int64_t', ['int64_t']),
    '__builtin_ceil': ('int64_t', ['int64_t']),
    '__builtin_cos': ('int64_t', ['int64_t']),
    '__builtin_exp': ('int64_t', ['int64_t']),
    '__builtin_floor': ('int64_t', ['int64_t']),
    '__builtin_log': ('int64_t', ['int64_t']),
    '__builtin_log10': ('int64_t', ['int64_t']),
    '__builtin_round': ('int64_t', ['int64_t']),
    '__builtin_sin': ('int64_t', ['int64_t']),
    '__builtin_sqrt': ('int64_t', ['int64_t']),
    '__builtin_tan': ('int64_t', ['int64_t']),
    '__builtin_atan2': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_pow': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_char_at': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_char_code': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_char_from_code': ('int64_t', ['int64_t']),
    '__builtin_console_write': ('int64_t', ['int64_t']),
    '__builtin_cstr_to_str': ('int64_t', ['int64_t']),
    '__builtin_float_to_string': ('int64_t', ['int64_t']),
    '__builtin_float_to_string_fixed': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_read_float': ('int64_t', []),
    '__builtin_read_int': ('int64_t', []),
    '__builtin_read_string': ('int64_t', []),
    '__builtin_str_to_cstr': ('int64_t', ['int64_t']),
    '__builtin_string_compare': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_string_equals_ignore_case': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_string_split': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_string_starts_with': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_string_to_float': ('int64_t', ['int64_t']),
    '__builtin_string_to_int': ('int64_t', ['int64_t']),
    '__builtin_trim_right': ('int64_t', ['int64_t']),
    '__builtin_args': ('int64_t', []),
    '__builtin_errno': ('int64_t', []),
    '__builtin_float_to_int': ('int64_t', ['int64_t']),
    '__builtin_get_local_ip': ('int64_t', []),
    '__builtin_get_type_id': ('int64_t', ['int64_t']),
    '__builtin_int_to_float': ('int64_t', ['int64_t']),
    '__builtin_is_port_available': ('int64_t', ['int64_t']),
    '__builtin_is_valid_ipv4': ('int64_t', ['int64_t']),
    '__builtin_is_valid_ipv6': ('int64_t', ['int64_t']),
    '__builtin_realloc': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_strerror': ('int64_t', ['int64_t']),
    # internal-ref: mem-trio __builtin_ -> nc_bi_ (musl/fortify clash; zie
    # nc_runtime_builtins.h). Keys zijn de NC-call-namen (sys.nc), values
    # genegeerd — definities zijn static-inline in het header.
    'nc_bi_memcmp': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_bi_memcpy': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_bi_memset': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_memcmp': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_memcpy': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_memset': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_abort': ('int64_t', []),
    '__builtin_caller_info': ('int64_t', []),
    '__builtin_chdir': ('int64_t', ['int64_t']),
    '__builtin_cpu_count': ('int64_t', []),
    '__builtin_cpu_time': ('int64_t', []),
    '__builtin_cwd': ('int64_t', []),
    '__builtin_debug_break': ('int64_t', []),
    '__builtin_env_all': ('int64_t', []),
    '__builtin_env_get': ('int64_t', ['int64_t']),
    '__builtin_env_get_all': ('int64_t', []),
    '__builtin_env_set': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_env_unset': ('int64_t', ['int64_t']),
    '__builtin_exe_dir': ('int64_t', []),
    '__builtin_exe_path': ('int64_t', []),
    '__builtin_exec': ('int64_t', ['int64_t']),
    '__builtin_exec_async': ('int64_t', ['int64_t']),
    '__builtin_exec_code': ('int64_t', ['int64_t']),
    '__builtin_exit': ('int64_t', ['int64_t']),
    '__builtin_get_priority': ('int64_t', ['int64_t']),
    '__builtin_hostname': ('int64_t', []),
    '__builtin_load_avg': ('int64_t', ['int64_t']),
    '__builtin_memory_info': ('int64_t', []),
    '__builtin_page_size': ('int64_t', []),
    '__builtin_path_chdir': ('int64_t', ['int64_t']),
    '__builtin_path_cwd': ('int64_t', []),
    '__builtin_pid': ('int64_t', []),
    '__builtin_ppid': ('int64_t', []),
    '__builtin_process_getpid': ('int64_t', []),
    '__builtin_process_getppid': ('int64_t', []),
    '__builtin_process_kill': ('int64_t', ['int64_t']),
    '__builtin_process_running': ('int64_t', ['int64_t']),
    '__builtin_process_wait': ('int64_t', ['int64_t']),
    '__builtin_set_priority': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_stack_trace': ('int64_t', []),
    '__builtin_subprocess_run': ('int64_t', ['int64_t']),
    '__builtin_random_alphanumeric': ('int64_t', ['int64_t']),
    '__builtin_random_bool': ('int64_t', []),
    '__builtin_random_float': ('int64_t', []),
    '__builtin_random_gaussian': ('int64_t', []),
    '__builtin_random_hex': ('int64_t', ['int64_t']),
    '__builtin_random_int': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_random_int_full': ('int64_t', []),
    '__builtin_random_seed': ('int64_t', ['int64_t']),
    '__builtin_random_seed_time': ('int64_t', []),
    '__builtin_random_string': ('int64_t', ['int64_t']),
    '__builtin_random_uuid': ('int64_t', []),
    '__builtin_file_append': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_copy': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_create_directory': ('int64_t', ['int64_t']),
    '__builtin_file_create_temp': ('int64_t', []),
    '__builtin_file_delete': ('int64_t', ['int64_t']),
    '__builtin_file_delete_directory': ('int64_t', ['int64_t']),
    '__builtin_file_eof': ('int64_t', ['int64_t']),
    '__builtin_file_flush': ('int64_t', ['int64_t']),
    '__builtin_file_get_absolute_path': ('int64_t', ['int64_t']),
    '__builtin_file_get_extension': ('int64_t', ['int64_t']),
    '__builtin_file_get_filename': ('int64_t', ['int64_t']),
    '__builtin_file_get_temp_directory': ('int64_t', []),
    '__builtin_file_is_file': ('int64_t', ['int64_t']),
    '__builtin_file_is_readable': ('int64_t', ['int64_t']),
    '__builtin_file_is_writable': ('int64_t', ['int64_t']),
    '__builtin_file_list_directory': ('int64_t', ['int64_t']),
    '__builtin_file_move': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_read_bytes': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_file_read_line': ('int64_t', ['int64_t']),
    '__builtin_file_read_lines': ('int64_t', ['int64_t']),
    '__builtin_file_seek': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_file_tell': ('int64_t', ['int64_t']),
    '__builtin_file_truncate': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_absolute': ('int64_t', ['int64_t']),
    '__builtin_path_basename': ('int64_t', ['int64_t']),
    '__builtin_path_canonical': ('int64_t', ['int64_t']),
    '__builtin_path_copy': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_create_dir': ('int64_t', ['int64_t']),
    '__builtin_path_delete': ('int64_t', ['int64_t']),
    '__builtin_path_delete_recursive': ('int64_t', ['int64_t']),
    '__builtin_path_dirname': ('int64_t', ['int64_t']),
    '__builtin_path_ends_with': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_exists': ('int64_t', ['int64_t']),
    '__builtin_path_extension': ('int64_t', ['int64_t']),
    '__builtin_path_find_by_extension': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_find_files': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_home': ('int64_t', []),
    '__builtin_path_is_absolute': ('int64_t', ['int64_t']),
    '__builtin_path_is_dir': ('int64_t', ['int64_t']),
    '__builtin_path_is_file': ('int64_t', ['int64_t']),
    '__builtin_path_is_parent_of': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_is_symlink': ('int64_t', ['int64_t']),
    '__builtin_path_is_valid': ('int64_t', ['int64_t']),
    '__builtin_path_join': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_list': ('int64_t', ['int64_t']),
    '__builtin_path_list_separator': ('int64_t', []),
    '__builtin_path_matches_pattern': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_move': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_normalize': ('int64_t', ['int64_t']),
    '__builtin_path_read': ('int64_t', ['int64_t']),
    '__builtin_path_relative': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_separator': ('int64_t', []),
    '__builtin_path_size': ('int64_t', ['int64_t']),
    '__builtin_path_split_all': ('int64_t', ['int64_t']),
    '__builtin_path_split_count': ('int64_t', ['int64_t']),
    '__builtin_path_starts_with': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_path_temp_dir': ('int64_t', []),
    '__builtin_path_write': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_constant_time_compare': ('int64_t', ['int64_t', 'int64_t']),  # fixed: was 3 params
    '__builtin_tcp_set_timeout': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_time_day_of_week': ('int64_t', ['int64_t']),
    '__builtin_time_day_of_year': ('int64_t', ['int64_t']),
    '__builtin_time_end_of_day': ('int64_t', ['int64_t']),
    '__builtin_time_format_date': ('int64_t', ['int64_t']),
    '__builtin_time_format_iso': ('int64_t', ['int64_t']),
    '__builtin_time_format_time': ('int64_t', ['int64_t']),
    '__builtin_time_make_date': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_time_millisecond': ('int64_t', ['int64_t']),
    '__builtin_time_now_ms': ('int64_t', []),
    '__builtin_time_parse': ('int64_t', ['int64_t']),
    '__builtin_time_parse_iso': ('int64_t', ['int64_t']),
    '__builtin_time_sleep': ('int64_t', ['int64_t']),
    '__builtin_time_start_of_day': ('int64_t', ['int64_t']),
    '__builtin_time_utc_now': ('int64_t', []),
    '__builtin_time_week_of_year': ('int64_t', ['int64_t']),
    '__builtin_timer_create': ('int64_t', []),
    '__builtin_timer_delete': ('int64_t', ['int64_t']),
    '__builtin_timer_gettime': ('int64_t', ['int64_t']),
    '__builtin_timer_settime': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_timezone': ('int64_t', []),
    '__builtin_base64_decode': ('int64_t', ['int64_t']),
    '__builtin_base64_encode': ('int64_t', ['int64_t']),
    '__builtin_hex_to_bytes': ('int64_t', ['int64_t']),
    '__builtin_hex_to_int': ('int64_t', ['int64_t']),
    '__builtin_url_decode': ('int64_t', ['int64_t']),
    '__builtin_url_encode': ('int64_t', ['int64_t']),
    '__builtin_url_get_host': ('int64_t', ['int64_t']),
    '__builtin_url_get_path': ('int64_t', ['int64_t']),
    '__builtin_url_get_port': ('int64_t', ['int64_t']),
    '__builtin_url_get_protocol': ('int64_t', ['int64_t']),
    '__builtin_url_get_query': ('int64_t', ['int64_t']),
    '__builtin_mutex_create': ('int64_t', []),
    '__builtin_mutex_destroy': ('int64_t', ['int64_t']),
    '__builtin_mutex_lock': ('int64_t', ['int64_t']),
    '__builtin_mutex_unlock': ('int64_t', ['int64_t']),
    '__builtin_thread_id': ('int64_t', []),
    '__builtin_thread_join': ('int64_t', ['int64_t']),
    '__builtin_thread_spawn': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_signal_alarm': ('int64_t', ['int64_t']),
    '__builtin_signal_block': ('int64_t', ['int64_t']),
    '__builtin_signal_blocked': ('int64_t', ['int64_t']),
    '__builtin_signal_info': ('int64_t', []),
    '__builtin_signal_kill': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_signal_killpg': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_signal_pause': ('int64_t', []),
    '__builtin_signal_pending': ('int64_t', []),
    '__builtin_signal_pending_all': ('int64_t', []),
    '__builtin_signal_queue': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_signal_raise': ('int64_t', ['int64_t']),
    '__builtin_signal_register': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_signal_reset': ('int64_t', ['int64_t']),
    '__builtin_signal_unblock': ('int64_t', ['int64_t']),
    '__builtin_signal_wait': ('int64_t', ['int64_t']),
    '__builtin_signal_waitset': ('int64_t', ['int64_t']),
    '__builtin_pipe_close': ('int64_t', ['int64_t']),
    '__builtin_pipe_create': ('int64_t', ['int64_t']),
    '__builtin_pipe_read': ('int64_t', ['int64_t']),
    '__builtin_pipe_read_all': ('int64_t', ['int64_t']),
    '__builtin_pipe_readline': ('int64_t', ['int64_t']),
    '__builtin_pipe_write': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_subprocess_kill': ('int64_t', ['int64_t']),
    '__builtin_subprocess_poll': ('int64_t', ['int64_t']),
    '__builtin_subprocess_popen': ('int64_t', ['int64_t']),
    '__builtin_subprocess_signal': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_subprocess_spawn': ('int64_t', ['int64_t']),
    '__builtin_subprocess_spawn_detached': ('int64_t', ['int64_t']),
    '__builtin_subprocess_terminate': ('int64_t', ['int64_t']),
    '__builtin_dns_resolve': ('int64_t', ['int64_t']),
    '__builtin_dns_reverse': ('int64_t', ['int64_t']),
    '__builtin_download_file': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_ping': ('int64_t', ['int64_t']),
    '__builtin_upload_file': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_create': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_create_str': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_equals': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_get': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_get_float': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_get_str': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_length': ('int64_t', ['int64_t']),
    '__builtin_array_length_float': ('int64_t', ['int64_t']),
    '__builtin_array_length_str': ('int64_t', ['int64_t']),
    '__builtin_array_push': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_push_float': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_push_str': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_push_string': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_array_set': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_array_set_str': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_file_read_bytes_array': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_adler32': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_base64_decode': ('int64_t', ['int64_t']),
    '__builtin_crypto_base64_encode': ('int64_t', ['int64_t']),
    '__builtin_crypto_hmac_sha1': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_crypto_hmac_sha256': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_crypto_hmac_sha512': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_crypto_md5': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_random_float': ('int64_t', []),
    '__builtin_crypto_random_hex': ('int64_t', ['int64_t']),
    '__builtin_crypto_random_int': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha1': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha224': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha256': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha384': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha512': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_uuid': ('int64_t', []),
    '__builtin_crypto_uuid_v7': ('int64_t', []),
    '__builtin_crypto_sha3_224': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha3_256': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha3_384': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_sha3_512': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_hmac_md5': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_hmac_sha3_256': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_hmac_sha3_512': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_blake2b': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_blake2s': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_encrypt_with': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_decrypt_with': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_encrypt_with_nonce': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_decrypt_with_nonce': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_pbkdf2': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_hkdf': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_scrypt': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_x25519_base': ('int64_t', ['int64_t']),
    '__builtin_crypto_x25519': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_bcrypt_generate_salt': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_bcrypt_hash': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_bcrypt_hash_with_salt': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_bcrypt_verify': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_hash_password': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_verify_password': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_file_hash_md5': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_file_hash_sha1': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_file_hash_sha256': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_file_hash_sha512': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_file_hash_blake2b': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_array_get': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_array_length': ('int64_t', ['int64_t']),
    '__builtin_json_array_pop': ('int64_t', ['int64_t']),
    '__builtin_json_array_push': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_array_push_int': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_array_push_number': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_array_push_string': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_clone': ('int64_t', ['int64_t']),
    '__builtin_json_create_array': ('int64_t', []),
    '__builtin_json_create_null': ('int64_t', []),
    '__builtin_json_create_object': ('int64_t', []),
    '__builtin_json_equals': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_free': ('int64_t', ['int64_t']),
    '__builtin_json_get_bool': ('int64_t', ['int64_t']),
    '__builtin_json_get_number': ('int64_t', ['int64_t']),
    '__builtin_json_get_parse_error': ('int64_t', []),
    '__builtin_json_get_string': ('int64_t', ['int64_t']),
    '__builtin_json_get_type': ('int64_t', ['int64_t']),
    '__builtin_json_is_valid': ('int64_t', ['int64_t']),
    '__builtin_json_merge': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_get': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_get_int': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_get_path': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_get_string': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_has_key': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_keys': ('int64_t', ['int64_t']),
    '__builtin_json_object_length': ('int64_t', ['int64_t']),
    '__builtin_json_object_remove': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_set': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_json_object_set_bool': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_json_object_set_int': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_json_object_set_number': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_json_object_set_str': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_json_parse': ('int64_t', ['int64_t']),
    '__builtin_json_stringify': ('int64_t', ['int64_t']),
    '__builtin_json_stringify_pretty': ('int64_t', ['int64_t']),
    '__builtin_regex_compile': ('int64_t', ['int64_t']),
    '__builtin_regex_contains': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_count': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_escape': ('int64_t', ['int64_t']),
    '__builtin_regex_find': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_first_match': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_is_valid': ('int64_t', ['int64_t']),
    '__builtin_regex_match': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_match_end': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_match_start': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_matches': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_replace': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_replace_all': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_split': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_all_groups': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_all_matches': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_find_all_positions': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_groups': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_regex_named_group': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_replace_callback': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_split_limit': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_regex_error': ('int64_t', ['int64_t']),
    '__builtin_http_delete': ('int64_t', ['int64_t']),
    '__builtin_http_get': ('int64_t', ['int64_t']),
    '__builtin_http_get_with_headers': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_http_head': ('int64_t', ['int64_t']),
    '__builtin_http_post': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_http_post_with_headers': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_http_put': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_http_response_body': ('int64_t', ['int64_t']),
    '__builtin_http_response_headers': ('int64_t', ['int64_t']),
    '__builtin_http_status_code': ('int64_t', ['int64_t']),
    '__builtin_http_extract_path': ('int64_t', ['int64_t']),
    '__builtin_tcp_accept': ('int64_t', ['int64_t']),
    '__builtin_tcp_close': ('int64_t', ['int64_t']),
    '__builtin_tcp_connect': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tcp_is_connected': ('int64_t', ['int64_t']),
    '__builtin_tcp_listen': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tcp_recv': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tcp_send': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_udp_bind': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_udp_close': ('int64_t', ['int64_t']),
    '__builtin_udp_recv_from': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_udp_send_to': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    '__builtin_udp_socket': ('int64_t', []),
    '__builtin_ws_close': ('int64_t', ['int64_t']),
    '__builtin_ws_connect': ('int64_t', ['int64_t']),
    '__builtin_ws_is_connected': ('int64_t', ['int64_t']),
    '__builtin_ws_recv': ('int64_t', ['int64_t']),
    '__builtin_ws_send': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_create': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_from_list': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_zeros': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_ones': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_random': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_shape': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_size': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_ndim': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_get': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_set': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_copy': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_clone': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_reshape': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_transpose': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_transpose_axes': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_add': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_sub': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_mul': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_div': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_add_scalar': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_mul_scalar': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_dot': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_matmul': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_sum': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_mean_axis': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_sum_axis': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_min': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_max': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_std': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_exp': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_log': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_sqrt': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_slice': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_split': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_concat': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_stack': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_squeeze': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_expand_dims': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_broadcast_to': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_tile': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_clip': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_tensor_equals': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_get': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_json_object_set': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    '__builtin_json_create_number': ('int64_t', ['int64_t']),
    '__builtin_json_create_string': ('int64_t', ['int64_t']),
    '__builtin_json_create_bool': ('int64_t', ['int64_t']),
    '__builtin_json_get_int': ('int64_t', ['int64_t']),
    '__builtin_json_array_push': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_crc32': ('int64_t', ['int64_t']),
    '__builtin_crypto_encrypt': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_decrypt': ('int64_t', ['int64_t', 'int64_t']),
    '__builtin_crypto_random_bytes': ('int64_t', ['int64_t']),
    '__builtin_array_pop_frame': ('int64_t', ['int64_t']),
    'sys_sleep_ms': ('void', ['int64_t']),
    'time_now_ns': ('int64_t', []),
    'is_list': ('int64_t', ['int64_t']),
    'is_some': ('int64_t', ['int64_t']),
    'is_none': ('int64_t', ['int64_t']),
    'unwrap': ('int64_t', ['int64_t']),
    'pop': ('int64_t', ['int64_t']),
    'range': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'read_file': ('int64_t', ['int64_t']),
    'array_get': ('int64_t', ['int64_t', 'int64_t']),
    'array_push_int': ('int64_t', ['int64_t', 'int64_t']),
    'array_length_int': ('int64_t', ['int64_t']),
    'array_pop_int': ('int64_t', ['int64_t']),
    # ===== NoodleDB v2 bindings (F1) =====
    'nc_db_init': ('int64_t', ['int64_t']),
    # NC user-level KV API (file-backed key-value store)
    'nc_db_store': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_db_lookup': ('int64_t', ['int64_t', 'int64_t']),
    'nc_db_count': ('int64_t', ['int64_t']),
    'nc_db_delete': ('int64_t', ['int64_t', 'int64_t']),
    # SHA-256 hash (OpenSSL)
    '__builtin_crypto_hash_sha256': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_shutdown': ('int64_t', []),
    'ndb_db_alloc': ('int64_t', ['int64_t']),
    'ndb_db_get': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_set': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'ndb_db_len': ('int64_t', ['int64_t']),
    'ndb_db_clone': ('int64_t', ['int64_t']),
    'ndb_db_transient_alloc': ('int64_t', ['int64_t']),
    'ndb_db_transient_set': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'ndb_db_transient_get': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_transient_freeze': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_transient_freeze_fast': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_transient_free': ('void', ['int64_t']),
    'ndb_db_dedup_start': ('int64_t', []),
    'ndb_db_dedup_run': ('int64_t', []),
    'ndb_db_dedup_status': ('int64_t', []),
    'ndb_db_sort_parallel': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_sort_parallel_desc': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_sort_async': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_sort_status': ('int64_t', []),
    'ndb_db_sort_quick': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_sort_radix': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_sort_hybrid': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_persist': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_load': ('int64_t', ['int64_t']),
    'ndb_db_str_intern': ('int64_t', ['int64_t']),
    'ndb_db_str_eq': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_dict_new': ('int64_t', []),
    'ndb_db_dict_set': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'ndb_db_dict_get': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_dict_size': ('int64_t', ['int64_t']),
    'ndb_db_vec_add': ('int64_t', ['int64_t']),
    'ndb_db_vec_search': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_db_vec_result': ('int64_t', ['int64_t']),
    'ndb_db_compress': ('int64_t', ['int64_t']),
    'ndb_db_stats': ('int64_t', []),
    # ===== NC Tensor runtime bindings =====
    # tensor_ns (namespace marker, always 0) is first arg, ignored by runtime
    'zeros': ('int64_t', ['int64_t', 'int64_t']),
    'ones': ('int64_t', ['int64_t', 'int64_t']),
    'random': ('int64_t', ['int64_t', 'int64_t']),
    'matmul': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'transpose': ('int64_t', ['int64_t', 'int64_t']),
    'dot': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'add': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'sub': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'mul': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'sum': ('int64_t', ['int64_t', 'int64_t']),
    'max': ('int64_t', ['int64_t', 'int64_t']),
    'min': ('int64_t', ['int64_t', 'int64_t']),
    'shape': ('int64_t', ['int64_t', 'int64_t']),
    'reshape': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'flatten': ('int64_t', ['int64_t', 'int64_t']),
    # ===== NC AI runtime bindings =====
    # Activation functions (no namespace arg)
    'relu': ('int64_t', ['int64_t']),
    'gelu': ('int64_t', ['int64_t']),
    'softmax': ('int64_t', ['int64_t']),
    # Attention (namespace as first arg)
    'scaled_dot': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    # Normalization (namespace as first arg)
    'layer': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    # ===== Adaptive vector search (22 jul 2026) =====
    # GPU (Metal) or CPU (OpenMP) auto-detection. See noodledb_search/
    'ndb_vsearch_init': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'ndb_vsearch': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_vsearch_score': ('int64_t', ['int64_t', 'int64_t']),
    'ndb_vsearch_add': ('void', ['int64_t', 'int64_t']),
    'ndb_vsearch_size': ('int64_t', ['int64_t']),
    'ndb_vsearch_dims': ('int64_t', ['int64_t']),
    'ndb_vsearch_is_gpu': ('int64_t', ['int64_t']),
    'ndb_vsearch_gpu_avail': ('int64_t', []),
    'ndb_vsearch_free': ('void', ['int64_t']),
    # PTY-based SSH (nc_runtime_min.c — uses system ssh via forkpty)
    'nc_ssh_connect': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'nc_ssh_send': ('int64_t', ['int64_t', 'int64_t']),
    'nc_ssh_recv': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_ssh_close': ('int64_t', ['int64_t']),
    'nc_ssh_is_connected': ('int64_t', ['int64_t']),
    # Math builtins (nc_runtime_min.c — IEEE 754 float bit patterns)
    'nc_math_sqrt': ('int64_t', ['int64_t']),
    'nc_math_pow': ('int64_t', ['int64_t', 'int64_t']),
    '__nc_ipow': ('int64_t', ['int64_t', 'int64_t']),  # internal-ref: int '**'
    'nc_math_sin': ('int64_t', ['int64_t']),
    'nc_math_cos': ('int64_t', ['int64_t']),
    'nc_math_tan': ('int64_t', ['int64_t']),
    'nc_math_log': ('int64_t', ['int64_t']),
    'nc_math_log10': ('int64_t', ['int64_t']),
    'nc_math_exp': ('int64_t', ['int64_t']),
    'nc_math_floor': ('int64_t', ['int64_t']),
    'nc_math_ceil': ('int64_t', ['int64_t']),
    'nc_math_round': ('int64_t', ['int64_t']),
    'nc_math_abs': ('int64_t', ['int64_t']),
    'nc_math_asin': ('int64_t', ['int64_t']),
    'nc_math_atan': ('int64_t', ['int64_t']),
    'nc_math_atan2': ('int64_t', ['int64_t', 'int64_t']),
    # String builtins
    'nc_to_upper': ('int64_t', ['int64_t']),
    'nc_to_lower': ('int64_t', ['int64_t']),
    'nc_trim': ('int64_t', ['int64_t']),
    'nc_trim_left': ('int64_t', ['int64_t']),
    'nc_trim_right': ('int64_t', ['int64_t']),
    'nc_char_at': ('int64_t', ['int64_t', 'int64_t']),
    'nc_char_code': ('int64_t', ['int64_t', 'int64_t']),
    'nc_char_from_code': ('int64_t', ['int64_t']),
    'nc_string_contains': ('int64_t', ['int64_t', 'int64_t']),
    'nc_string_find': ('int64_t', ['int64_t', 'int64_t']),
    'nc_string_replace': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_string_substring': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    # File I/O builtins
    'nc_file_read_all': ('int64_t', ['int64_t']),
    'nc_file_write_all': ('int64_t', ['int64_t', 'int64_t']),
    'nc_file_append': ('int64_t', ['int64_t', 'int64_t']),
    'nc_file_exists': ('int64_t', ['int64_t']),
    'nc_file_is_directory': ('int64_t', ['int64_t']),
    'nc_file_size': ('int64_t', ['int64_t']),
    'nc_file_delete': ('int64_t', ['int64_t']),
    'nc_file_mkdir': ('int64_t', ['int64_t']),
    'nc_path_join': ('int64_t', ['int64_t', 'int64_t']),
    'nc_cwd': ('int64_t', ['int64_t']),
    'nc_chdir': ('int64_t', ['int64_t']),
    'nc_dir_list': ('int64_t', ['int64_t']),
    # System builtins
    'nc_exec': ('int64_t', ['int64_t']),
    'nc_env_get': ('int64_t', ['int64_t']),
    'nc_sleep_ms': ('void', ['int64_t']),
    'nc_pid': ('int64_t', []),
    'nc_hostname': ('int64_t', ['int64_t']),
    'nc_cpu_count': ('int64_t', []),
    # Random builtins
    'nc_random_int': ('int64_t', ['int64_t', 'int64_t']),
    'nc_random_seed': ('int64_t', ['int64_t']),
    # Float/Int conversion builtins
    'nc_int_to_float': ('int64_t', ['int64_t']),
    'nc_float_to_int': ('int64_t', ['int64_t']),
    'nc_float_to_string': ('int64_t', ['int64_t']),
    'nc_float_to_string_fixed': ('int64_t', ['int64_t', 'int64_t']),
    'nc_int_to_string': ('int64_t', ['int64_t']),
    'nc_string_to_int': ('int64_t', ['int64_t']),
    'nc_string_to_float': ('int64_t', ['int64_t']),
    # Regex builtins (nc_runtime_min.c — POSIX regex.h)
    'nc_regex_match': ('int64_t', ['int64_t', 'int64_t']),
    'nc_regex_contains': ('int64_t', ['int64_t', 'int64_t']),
    'nc_regex_find': ('int64_t', ['int64_t', 'int64_t']),
    'nc_regex_is_valid': ('int64_t', ['int64_t']),
    'nc_regex_count': ('int64_t', ['int64_t', 'int64_t']),
    'nc_regex_replace_all': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_regex_replace': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_regex_first_match': ('int64_t', ['int64_t', 'int64_t']),
    'nc_regex_match_start': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_regex_match_end': ('int64_t', ['int64_t', 'int64_t', 'int64_t']),
    'nc_regex_matches': ('int64_t', ['int64_t', 'int64_t']),
    'nc_regex_escape': ('int64_t', ['int64_t']),
    'nc_regex_error': ('int64_t', ['int64_t']),
    # Datetime builtins (nc_runtime_min.c — POSIX time.h)
    'nc_datetime_now': ('int64_t', []),
    'nc_datetime_now_ms': ('int64_t', []),
    'nc_datetime_year': ('int64_t', ['int64_t']),
    'nc_datetime_month': ('int64_t', ['int64_t']),
    'nc_datetime_day': ('int64_t', ['int64_t']),
    'nc_datetime_hour': ('int64_t', ['int64_t']),
    'nc_datetime_minute': ('int64_t', ['int64_t']),
    'nc_datetime_second': ('int64_t', ['int64_t']),
    'nc_datetime_weekday': ('int64_t', ['int64_t']),
    'nc_datetime_format': ('int64_t', ['int64_t', 'int64_t']),
    'nc_datetime_to_iso': ('int64_t', ['int64_t']),
    'nc_datetime_to_date_str': ('int64_t', ['int64_t']),
    'nc_datetime_to_time_str': ('int64_t', ['int64_t']),
    'nc_datetime_make': ('int64_t', ['int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t', 'int64_t']),
    'nc_datetime_diff_days': ('int64_t', ['int64_t', 'int64_t']),
    'nc_datetime_diff_seconds': ('int64_t', ['int64_t', 'int64_t']),
    'nc_datetime_add_days': ('int64_t', ['int64_t', 'int64_t']),
    'nc_datetime_add_hours': ('int64_t', ['int64_t', 'int64_t']),
    # Exception handling — error info in catch blocks
    '__nc_last_error': ('int64_t', []),
    # malloc wrapper
    'malloc': ('int64_t', ['int64_t']),
}

# Functions that need rename (match LLVM pipeline)
# NOO-3455 (5dec): variadische extern-functies - geen int64-val-coercie op call-sites
_Noo3455Variadic = {'format', 'eprintln', 'println', 'printf', 'fprintf', 'sprintf', 'snprintf', 'scanf'}
RENAME_MAP = {
'alloc': 'noodle_alloc',
'__builtin_alloc': 'nc_builtin_alloc',
    'free': 'noodle_free',
    'clone': 'nc_user_clone',  # internal-ref: glibc sched.h clone(2) conflict
    're_match': 'nc_re_match',  # internal-ref: glibc regex.h
    're_search': 'nc_re_search',  # internal-ref: glibc regex.h
    'tee': 'nc_user_tee',  # internal-ref: glibc fcntl.h
    'realloc': 'noodle_realloc',
    'memcpy': 'nc_memcpy',
    'memset': 'nc_memset',
    'strcmp': 'nc_strcmp_impl',
    'strncmp': 'nc_strncmp_impl',
    # NOTE: length, substring, str NOT in RENAME_MAP — they stay as-is
    # so declarations are emitted correctly (skip=set(RENAME_MAP.values()) would skip them)
    # C stdlib conflicts (ALWAYS rename, even in definitions)
    'abs': 'nc_abs',
    'div': 'nc_div',
    'random': 'nc_random',
    'index': 'nc_index',
    'remove': 'nc_remove',
    'rewind': 'nc_rewind',
    'select': 'nc_select',
    'exit': 'nc_exit_impl',
    'strlen': 'nc_strlen',
    'fileno': 'nc_fileno',
    'split': 'nc_split',
    'str': 'nc_str',
    'unwrap': 'nc_unwrap',
    '__slice': 'nc___slice',
    'is_some': 'nc_is_some',
    'lstrip': 'nc_lstrip',
    'pop': 'nc_pop',
    'push': 'nc_push',
    'starts_with': 'nc_starts_with',
    'strxfrm': 'nc_strxfrm',
    'rename': 'nc_rename',
    'popen': 'nc_popen',
    'abort': 'nc_abort',
    'system': 'nc_system',
    'memcmp': 'nc_memcmp',
    'strerror': 'nc_strerror',
    'clock': 'nc_clock',
    'rand': 'nc_rand',
    'printf': 'nc_printf',
    'getenv': 'nc_getenv',
    # C stdlib conflicts (added 30jul)
    'sum': 'nc_sum',
    'max': 'nc_max',
    'min': 'nc_min',
    'sleep': 'nc_sleep',
    'print': 'nc_print',
    'open': 'nc_open',
    'close': 'nc_close',
    'read': 'nc_read',
    'write': 'nc_write',
    'lseek': 'nc_lseek',
    'access': 'nc_access',
    'stat': 'nc_stat',
    'fstat': 'nc_fstat',
    'unlink': 'nc_unlink',
    'mkdir': 'nc_mkdir_impl',
    'time': 'nc_time_now',
    'clock': 'nc_clock',
    'malloc': 'nc_malloc_impl',
    # User-defined function renames — avoid C stdlib/socket conflicts
    'encrypt': 'nc_encrypt_impl',
    'decrypt': 'nc_decrypt_impl',
    'pipe': 'nc_pipe_impl',
    'socket': 'nc_socket_impl',
    'getopt': 'nc_getopt_impl',
    'chdir': 'nc_chdir_impl',
    'shutdown': 'nc_shutdown_impl',
    'recv': 'nc_recv_impl',
    'send': 'nc_send_impl',
    'connect': 'nc_connect_impl',
    'listen': 'nc_listen_impl',
    'bind': 'nc_bind_impl',
    'accept': 'nc_accept_impl',
    # More C stdlib conflicts (30jul r3)
    'exp': 'nc_exp_impl',
    'floor': 'nc_floor_impl',
    'ceil': 'nc_ceil_impl',
    'round': 'nc_round_impl',
    'pow': 'nc_pow_impl',
    'sqrt': 'nc_sqrt_impl',
    'log': 'nc_log_impl',
    'signal': 'nc_signal_impl',
    'trunc': 'nc_trunc_impl',
    'wait': 'nc_wait_impl',
    # math.h conflicts
    'cbrt': 'nc_cbrt_impl',
    'sin': 'nc_sin_impl',
    'cos': 'nc_cos_impl',
    'tan': 'nc_tan_impl',
    'asin': 'nc_asin_impl',
    'acos': 'nc_acos_impl',
    'atan': 'nc_atan_impl',
    'atan2': 'nc_atan2_impl',
    'sinh': 'nc_sinh_impl',
    'cosh': 'nc_cosh_impl',
    'tanh': 'nc_tanh_impl',
    'fabs': 'nc_fabs_impl',
    'fmod': 'nc_fmod_impl',
    'hypot': 'nc_hypot_impl',
    # socket.h / netdb.h conflicts
    'sendto': 'nc_sendto_impl',
    'recvfrom': 'nc_recvfrom_impl',
    'gethostbyname': 'nc_gethostbyname_impl',
    'getaddrinfo': 'nc_getaddrinfo_impl',
    'setsockopt': 'nc_setsockopt_impl',
    'getsockopt': 'nc_getsockopt_impl',
    # time.h conflicts
    'timezone': 'nc_timezone_impl',
    # More math.h / unistd.h / net conflicts
    'exp2': 'nc_exp2_impl',
    'expm1': 'nc_expm1_impl',
    'log2': 'nc_log2_impl',
    'log1p': 'nc_log1p_impl',
    'pause': 'nc_pause_impl',
    'gethostbyaddr': 'nc_gethostbyaddr_impl',
    '__error': 'nc_error_impl',
    # More conflicts found in r4
    'log10': 'nc_log10_impl',
    'gethostname': 'nc_gethostname_impl',
    # Safe C stdlib renames — only names that truly conflict with C stdlib.h
    'truncate': '__nc_truncate',
    'reboot': '__nc_reboot_user',
    # NOO-3455 (5dec): signal.nc/subprocess.nc definiëren NC-functies raise/kill/
    # killpg/getpid; de gegenereerde prototypen botsten met signal.h/unistd.h
    # ('conflicting types for raise/kill', 'static declaration of getpid follows
    # non-static declaration'). Zelfde remedie als de rest van deze tabel.
    'raise': 'nc_raise_impl',
    'kill': 'nc_kill_impl',
    'killpg': 'nc_killpg_impl',
    'getpid': 'nc_getpid_impl',
    'alarm': 'nc_alarm_impl',  # NOO-3455 (5dec): signal.nc fn alarm vs <unistd.h> alarm ('conflicting types')
    # C macro conflicts
    'EXIT_SUCCESS': 'NC_EXIT_SUCCESS',
    'EXIT_FAILURE': 'NC_EXIT_FAILURE',
    'STDIN_FILENO': 'NC_STDIN_FILENO',
    'STDOUT_FILENO': 'NC_STDOUT_FILENO',
    'STDERR_FILENO': 'NC_STDERR_FILENO',
}

# Runtime function remaps (ONLY applied to calls, NOT to definitions)
# These map .nc stdlib calls to C runtime implementations
# NOTE: never use __builtin_ prefix — clang reserves it for its own builtins.
# Use __nc_ prefix instead (consistent with __nc_sizeof_flat etc.)
RUNTIME_RENAME_MAP = {
    'print_float': '__nc_print_float_impl',
    # internal-ref: NC-GFX Tier 0 runtime-functies
    'gfx_write_png': 'nc_gfx_write_png',
    'gfx3d_write_png': 'nc_gfx3d_write_png',
    # internal-ref FASE 4: gfx-HAL facade (nc_gfx_hal.c)
    'gfx_hal_init': 'nc_gfx_hal_init',
    'gfx_hal_backend': 'nc_gfx_hal_backend',
    'gfx_hal_open': 'nc_gfx_hal_open',
    'gfx_hal_blit': 'nc_gfx_hal_blit',
    'gfx_hal_poll': 'nc_gfx_hal_poll',
    'gfx_hal_last_key': 'nc_gfx_hal_last_key',
    'gfx_hal_frames': 'nc_gfx_hal_frames',
    'gfx_hal_close': 'nc_gfx_hal_close',
    'gfx_render_ansi': 'nc_gfx_render_ansi',
    'gfx_itoa': 'nc_gfx_itoa',
    # internal-ref FASE 1: Cocoa window-backend
    'gfx_win_open': 'nc_gfx_win_open',
    'gfx_win_blit': 'nc_gfx_win_blit',
    'gfx_poll': 'nc_gfx_poll',
    'gfx_last_key': 'nc_gfx_last_key',
    'gfx_msec': 'nc_gfx_msec',
    'gfx_win_close': 'nc_gfx_win_close',
    'gfx_char_code': 'nc_gfx_char_code',
    'string_concat': 'nc_strcat',
    'string_equals': '__nc_string_equals',
    'length': '__nc_string_length',
    'char_at': '__nc_string_char_at',
    'substring': '__nc_string_substring',
    'index_of': '__nc_string_index_of',
    'to_string': '__nc_int_to_string',
    'sizeof': '__nc_sizeof_flat',
    # internal-ref: int↔float conversies — runtime heet nc_* maar NC-bron gebruikt
    # de korte naam; zonder rename → undefined symbol bij linken.
    'int_to_float': 'nc_int_to_float',
    'float_to_int': 'nc_float_to_int',
    # NoodleDB v2 user-facing aliases
    'db_init': 'ndb_db_init',
    'db_init_dir': 'ndb_db_init_dir',
    'db_shutdown': 'ndb_db_shutdown',
    'db_alloc': 'ndb_db_alloc',
    'db_get': 'ndb_db_get',
    'db_set': 'ndb_db_set',
    'db_len': 'ndb_db_len',
    'db_clone': 'ndb_db_clone',
    'db_transient_alloc': 'ndb_db_transient_alloc',
    'db_transient_set': 'ndb_db_transient_set',
    'db_transient_get': 'ndb_db_transient_get',
    'db_transient_freeze': 'ndb_db_transient_freeze',
    'db_transient_freeze_fast': 'ndb_db_transient_freeze_fast',
    'db_transient_free': 'ndb_db_transient_free',
    'db_dedup_start': 'ndb_db_dedup_start',
    'db_dedup_run': 'ndb_db_dedup_run',
    'db_dedup_status': 'ndb_db_dedup_status',
    'db_sort': 'ndb_db_sort_parallel',
    'db_sort_desc': 'ndb_db_sort_parallel_desc',
    'db_sort_async': 'ndb_db_sort_async',
    'db_sort_status': 'ndb_db_sort_status',
    'db_sort_quick': 'ndb_db_sort_quick',
    'db_sort_radix': 'ndb_db_sort_radix',
    'db_sort_hybrid': 'ndb_db_sort_hybrid',
    'db_persist': 'ndb_db_persist',
    'db_load': 'ndb_db_load',
    'db_str_intern': 'ndb_db_str_intern',
    'db_str_eq': 'ndb_db_str_eq',
    'db_dict_new': 'ndb_db_dict_new',
    'db_dict_set': 'ndb_db_dict_set',
    'db_dict_get': 'ndb_db_dict_get',
    'db_dict_size': 'ndb_db_dict_size',
    'db_vec_add': 'ndb_db_vec_add',
    'db_vec_search': 'ndb_db_vec_search',
    'db_vec_result': 'ndb_db_vec_result',
    'db_compress': 'ndb_db_compress',
    'db_stats': 'ndb_db_stats',
    # NC Tensor runtime — prefix to avoid conflicts with user functions
    'zeros': 'nc_tensor_zeros',
    'ones': 'nc_tensor_ones',
    'random': 'nc_tensor_random',
    'matmul': 'nc_tensor_matmul',
    'transpose': 'nc_tensor_transpose',
    'dot': 'nc_tensor_dot',
    'add': 'nc_tensor_add',
    'sub': 'nc_tensor_sub',
    'mul': 'nc_tensor_mul',
    'sum': 'nc_tensor_sum',
    'max': 'nc_tensor_max',
    'min': 'nc_tensor_min',
    'shape': 'nc_tensor_shape',
    'reshape': 'nc_tensor_reshape',
    'flatten': 'nc_tensor_flatten',
    # NC Tensor f32 runtime (6 jul 2026)
    'zeros_f32': 'nc_tensor_zeros_f32',
    'ones_f32': 'nc_tensor_ones_f32',
    'get_f32': 'nc_tensor_get_f32',
    'set_f32': 'nc_tensor_set_f32',
    'random_f32': 'nc_tensor_random_f32',
    'matmul_f32': 'nc_tensor_matmul_f32',
    'add_f32': 'nc_tensor_add_f32',
    'mul_f32': 'nc_tensor_mul_f32',
    'mul_scalar_f32': 'nc_tensor_mul_scalar_f32',
    # NC MoE f32 operations (6 jul 2026)
    'silu_f32': 'nc_tensor_silu_f32',
    'swiglu_f32': 'nc_tensor_swiglu_f32',
    'softmax_f32': 'nc_tensor_softmax_f32',
    'top_k_f32': 'nc_tensor_top_k_f32',
    'weighted_add_f32': 'nc_tensor_weighted_add_f32',
    'rmsnorm_f32': 'nc_tensor_rmsnorm_f32',
    'relu_f32': 'nc_tensor_relu_f32',
    'gelu_f32': 'nc_tensor_gelu_f32',
    'from_f32': 'nc_tensor_from_f32',
    # NC Tensor helper mappings
    'set_threads': 'nc_tensor_set_num_threads',
    'get_threads': 'nc_tensor_get_num_threads',
    'time_ms': 'nc_time_ms',
    'print_int': 'print_int',
    'save_weight': 'nc_tensor_save_weight',
    'load_weight': 'nc_tensor_load_weight',
    'rope': 'nc_tensor_rope_f32',
    'attention': 'nc_tensor_attention_f32',
    'argmax': 'nc_tensor_argmax_f32',
    'gguf_open': 'nc_gguf_open_nc',
    'gguf_close': 'nc_gguf_close',
    'gguf_load_tensor': 'nc_gguf_load_tensor_nc',
    'gguf_load_expert': 'nc_gguf_load_expert_nc',
    'q8_gemv': 'nc_gguf_q8_gemv_nc',
    'f32_gemv': 'nc_gguf_f32_gemv_nc',
    'vocab_argmax': 'nc_gguf_vocab_argmax_nc',
    'moe_ffn': 'nc_gguf_moe_ffn',
    'layer_gemv': 'nc_gguf_layer_gemv',
    'fused_qkv': 'nc_gguf_fused_qkv',
    'qk_norm': 'nc_gguf_qk_norm',
    'rope_inplace': 'nc_gguf_rope_inplace',
    'get_fused_k': 'nc_gguf_get_fused_k',
    'get_fused_v': 'nc_gguf_get_fused_v',
    'embed_lookup': 'nc_gguf_embed_lookup_nc',
    'lora_gemv': 'nc_lora_gemv_nc',
    'gguf_hidden': 'nc_gguf_hidden',
    'gguf_inter': 'nc_gguf_inter',
    'gguf_n_experts': 'nc_gguf_n_experts',
    'gguf_n_active': 'nc_gguf_n_active',
    'gguf_n_layers': 'nc_gguf_n_layers',
    'gguf_vocab': 'nc_gguf_vocab_size',
    'print_tensor': 'nc_tensor_print',
    'get_elem': 'nc_tensor_get_elem',
    'get_flat': 'nc_tensor_get_flat',
    'set_f32': 'nc_tensor_set_f32',
    # NC AI runtime — prefix to avoid conflicts
    'relu': 'nc_ai_relu',
    'gelu': 'nc_ai_gelu',
    'softmax': 'nc_ai_softmax',
    'scaled_dot': 'nc_ai_scaled_dot',
    'layer': 'nc_ai_norm_layer',
}

# Functions to skip (C runtime provides them, avoid duplicate definitions)
# NOTE: only strip if the NC source does NOT provide its own implementation.
# Functions that have been ported to pure NC must be removed from this set.
STRIP_STUBS = {
    'len', 'push', 'pop', 'range', 'print_nl', 'str',
    'exit', 'abort', 'panic', 'unwrap', 'is_some', 'is_none',
    'match', 'starts_with', 'iter', 'key_fn', 'key_func',
    'array_push_int', 'array_length_int', 'array_pop_int',
    'array_set_at', 'array_get', 'string_box_data',
    'nc_link_node', 'nc_link_array', 'str_cat', 'str_dup', 'str_eq',
    'buf_new', 'buf_write', 'buf_read', 'buf_to_string',
    'signal', 'sleep', 'strerror', 'time',
    'list_new', 'list_push', 'list_pop', 'list_length', 'list_get',
}


# ---------------------------------------------------------------------------
# C Code Generator
# ---------------------------------------------------------------------------

class CCodeGenerator:
    """Generate C source code from NIR module (flat_i64 mode)."""

    def __init__(self, all_known_funcs: Set[str] = None, use_noodledb: bool = False, parallel: bool = False):
        self.output_lines: List[str] = []
        self.string_constants: Dict[str, str] = {}  # string → var_name
        self.string_counter: int = 0
        self.var_counter: int = 0
        self.gep_counter: int = 0
        self.load_counter: int = 0
        self.use_noodledb = use_noodledb  # Phase 5b: NoodleDB v2 backend
        self.parallel = parallel  # OPT-005: OpenMP parallel loop codegen

        # Per-function state
        self.current_func_name: str = ''
        self.var_types: Dict[str, str] = {}  # name → 'ptr' | 'val' (typed C codegen)
        # param_names removed in SELFHOST-036 Phase 3 — replaced by var_types
        self._declared_locals: Set[str] = set()  # auto-declared locals
        self.global_var_names: Set[str] = set()
        self.declared_externs: Set[str] = set()
        # NOO-3455 (5dec): extern-callees waarvan het gegenereerde prototype ALLÉÉN
        # int64_t-params heeft (onbekend extern, module-extern, cross-backend).
        # Call-sites casten pointer-declared temps dan naar int64 (NC-model).
        self._int64_param_externs: Set[str] = set()
        self.forward_decls: List[str] = []
        self.func_decls: Dict[str, str] = {}  # name → declaration line
        self._func_param_counts: Dict[str, int] = {}  # c_name → param count
        self._func_ptr_params: Dict[str, set] = {}  # c_name → set of param indices that are int64_t*
        self._func_ptr_param_types: Dict[str, list] = {}  # c_name → list of param type strings
        self._func_f64_params: Dict[str, set] = {}  # internal-ref: c_name → set of f64 param indices
        # Pre-populate from STANDARD_RUNTIME (needed for STRIP_STUBS functions)
        for _srt_name, (_srt_ret, _srt_params) in STANDARD_RUNTIME.items():
            _srt_cname = c_safe_name(RENAME_MAP.get(_srt_name, _srt_name))
            if _srt_cname not in self._func_param_counts or len(_srt_params) > self._func_param_counts[_srt_cname]:
                self._func_param_counts[_srt_cname] = len(_srt_params)
        self._declared_as_ptr: Set[str] = set()  # vars declared as int64_t* (alloc size>2 + ptr params)
        self._gep_source: Dict[str, tuple] = {}  # Phase 5b: gep dest → (array_var, idx_expr) for NoodleDB
        self._handle_vars: Set[str] = set()  # C-Rev2: vars that hold NoodleDB handles (for GEP tracking)
        self._handle_alias: Dict[str, str] = {}  # C-Rev2: temp var → original handle var name

        # Collect all function names for forward declarations
        self.all_func_names: Set[str] = set()
        self._defined_func_names: Set[str] = set()  # original .nc names
        # OVERLOAD: map (func_name, param_count) → mangled C name
        # e.g. ('greet', 0) → 'greet__0', ('greet', 1) → 'greet__1'
        self._overload_mangle: Dict[tuple, str] = {}  # (name, nparams) → mangled
        self._overload_names: Set[str] = set()  # names that have >1 definition
        # External known functions (from combined build or caller)
        self._all_known_funcs: Set[str] = all_known_funcs or set()
        # internal-ref fase-2: export_all kortsluit de fase-1 static-heuristiek
        self._export_all: bool = False

        # Track unknown external function names used via fnptr cast
        self._unknown_extern_fns: Set[str] = set()
        self._unknown_extern_arity: Dict[str, int] = {}  # name → max args seen

        # Parameter names of the current function being generated.
        # Used by _gen_call to detect parameter-shadow: when a parameter
        # (e.g. compare in fn quick(arr, compare)) is called as a callback,
        # emit a fnptr cast instead of a direct call.
        self._current_func_params: Set[str] = set()

        # Local variable names of the current function being generated.
        # Used by _gen_call to detect local-variable-shadow: when a local variable
        # (e.g. random_bytes, chars) shadows a function name, emit a fnptr cast
        # instead of a direct call.
        self._current_local_vars: Set[str] = set()

        # OPT-005: OpenMP parallel loop codegen (flag set in __init__)
        self._omp_loop_vars: Set[str] = set()  # loop vars active in OpenMP mode
        self._omp_skip_blocks: Set[str] = set()  # rc_check/update/exit labels to skip

    # -----------------------------------------------------------------------
    # Main entry point
    # -----------------------------------------------------------------------

    def generate(self, module: NIRModule, filename: str = '',
                 cross_backend_funcs: Dict[str, int] = None,
                 export_all: bool = False,
                 mixed_mode: bool = False) -> str:
        """Generate C source from NIR module.

        cross_backend_funcs (internal-ref mixed-mode fix): mapping
        {func_name: n_params} van functies uit dezelfde .nc module die
        NIET in deze C-subset zitten maar door een andere backend (LLVM)
        worden gecompileerd. Zonder deze info renamet _gen_call een call
        naar user-func `matmul` naar runtime-kernel `nc_tensor_matmul`
        (andere arity!) via RUNTIME_RENAME_MAP → link/compile error.

        mixed_mode (internal-ref Gat A): deze C-code wordt samen met
        LLVM-gegenereerde .ll-modules in 1 clang-link gelinkt. De
        LLVM-kant declareert user-functies extern en verwacht dus
        external linkage. De internal-ref static-marking (niet-pub fn →
        static in pub-modules) maakt de C-subset-symbolen intern
        (invisible) → "Undefined symbols: _dequantize_scalar,
        referenced from _search_packed_asym". In mixed_mode wordt de
        static-marking daarom onderdrukt: één binary, één C-TU, geen
        naamconflicten die static moet oplossen.
        """
        self.output_lines = []
        # internal-ref (F5) Task 5.2: bounds-teller-declaratie (alléén bij vlag
        # aan, vóór enige functie-emissie).
        self._bounds_needs_decl = self._bounds_enabled()
        if self._bounds_needs_decl:
            # long long i.p.v. int64_t: de teller staat BOVEN de prelude
            # (die pas bij de link-stap als stdin wordt geinjecteerd) - geen
            # afhankelijkheid van typedefs dus.
            self.output_lines.append(
                "static long long nc_bounds_violations = 0;  // internal-ref")
            # internal-ref (F6 Gate-1): static i.p.v. external — multi-module dylib
            # (NDB: 240 TU's) definieert de export-fn in ELKE TU = duplicate
            # symbol (bewezen: vlaggen-AAN dylib-build link-fail 18nov).
            # static-inline patroon = NC_RELPTR-oplossing (regel ~1997).
            self.output_lines.append(
                "static long long nc_bounds_violations_export(void) { "
                "return nc_bounds_violations; }  // internal-ref")
            # internal-ref (F6 Gate-1): alloc(n)-header-init. Boven de prelude
            # (geen typedef-afhankelijkheid), static per-TU. Returned de ptr
            # zodat hij als expression-call geëmit kan worden.
            self.output_lines.append(
                "static long long nc_alloc_hdr_init(long long p, long long n) { "
                "if (p) { ((long long*)(void*)(long)p)[0] = n; "
                "((long long*)(void*)(long)p)[1] = n; } return p; }  // internal-ref")
        # internal-ref (F5): lifetime-checks vóór enige emissie - een
        # overtreding is een compileerfout, geen late waarschuwing.
        if self._lifetime_enabled():
            self._run_lifetime_checks(module)
        # internal-ref (F5) Task 5.2: bounds-poort-teller (rapportage).
        self._bounds_checks_emitted = 0
        if self._bounds_enabled() and self._bounds_elide_proven():
            # internal-ref B-arm: bewezen-veilige subscript-sites eraf
            # (NIP A/B: A = alle checks, B = alleen onbewezen sites).
            from bench.bounds_gate import elide_bounds
            self._bounds_elided = elide_bounds(module)
        else:
            self._bounds_elided = 0
        # internal-ref fase-2: legacy-modules (export_all=True) -> geen static-marking
        self._export_all = export_all
        # internal-ref Gat A: mixed-mode -> geen static-marking (cross-backend
        # symbolen moeten external blijven voor de LLVM-link-unit)
        self._mixed_mode = mixed_mode

        # internal-ref: cross-backend functies zijn self-defined voor de
        # rename-logica, maar krijgen géén body hier (die zit in de
        # LLVM-subset) — alleen een externe declaratie met juiste arity.
        self._cross_backend_funcs: Dict[str, int] = dict(
            cross_backend_funcs or {})

        # internal-ref: Pre-scan all CallInst targets to collect external function names.
        # This prevents the undeclared-reg pass from shadowing extern functions
        # (like create_popup) with a local int64_t variable.
        from noodlecore.nir.ast import CallInst as _PreScanCall, GlobalSymbol as _PreScanGS, Register as _PreScanReg
        _defined = set()
        for func in module.functions:
            _defined.add(func.name)
        for func in module.functions:
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, _PreScanCall):
                        fn = inst.function
                        if isinstance(fn, _PreScanGS):
                            fname = fn.name
                        elif isinstance(fn, _PreScanReg):
                            fname = fn.name
                        else:
                            continue
                        if fname not in _defined:
                            self.declared_externs.add(c_safe_name(fname))

        # internal-ref (F8b): module-gedefinieerde fn-namen — guard voor de
        # char-boxing-peephole: alléén toepassen als string_char_at/
        # string_char_code NIET in deze module gedefinieerd zijn
        # (een user-override met andere semantiek moet intact blijven).
        self._module_defined_funcs: set = set(func.name for func in module.functions)
        self._peephole_use_counts = None  # (func, {reg_name: refs}) lazy cache
        self._peephole_targets_cache = None  # (func, skip_defs, inner_by_outer)
        self._sb_int_targets_cache = None  # internal-ref int-append: (func, skip_defs, inner_by_outer)
        # internal-ref (F8b) lever 4: pool-inline resultaten per functie +
        # module-brede root-classificatie (vóór elke emissie).
        self._pool_inline_results: dict = {}
        self._pool_inline_module_prescan(module)

        # Build variable type map from alloc_type fields (for float detection)
        # BUGFIX: Per-function scoping. Variables with the same name in different
        # functions (e.g. 'result' in sql_parse_real vs sql_parse_int) must NOT
        # share type info. This caused integer ops to be compiled as float ops.
        self._var_type_map: Dict[str, Dict[str, str]] = {}  # {func_name: {var_name: type}}
        # Pre-scan: detect float arrays (set with float value → mark array as float)
        float_array_ptrs: set = set()
        for func in module.functions:
            for block in func.blocks:
                for inst in block.instructions:
                    # Detect float arrays: set(ptr, idx, float_literal)
                    if hasattr(inst, 'function') and hasattr(inst.function, 'name'):
                        if inst.function.name in ('set', 'set64') and hasattr(inst, 'arguments') and len(inst.arguments) >= 3:
                            val_arg = inst.arguments[2]
                            if self._is_float_value(val_arg):
                                ptr_arg = inst.arguments[0]
                                ptr_name = getattr(ptr_arg, 'name', '') if hasattr(ptr_arg, 'name') else ''
                                if ptr_name:
                                    float_array_ptrs.add(ptr_name)
        self._float_arrays_c = float_array_ptrs

        # internal-ref FIX 1: seed f64-typed function PARAMETERS into the type map.
        # Before this, params were never registered in _var_type_map, so
        # `fn f(n: float)` compiled loads of `n` as int: `n as int` emitted a
        # plain copy instead of _nc_to_int (BUG B), and `n + 1.0` auto-float
        # never fired because _is_float_value(Register(n)) was False.
        from noodlecore.nir.ast import PrimitiveTypeNode, PrimitiveType
        from noodlecore.nir.ast import Parameter as _NIRParam
        # internal-ref: int-typed params ook seeden (i64/i32/...). _float_arg
        # wrapt alléén BEWEZEN-int operanden met _nc_to_float; zonder seed
        # valt elke int-param terug op bit-reinterpretatie → in fn-bodies
        # wordt élke int→float-conversie stíél rommel (9.88131e-324 voor 2).
        _int_prims = {PrimitiveType.I64, PrimitiveType.I32, PrimitiveType.I16,
                      PrimitiveType.I8, PrimitiveType.BOOL}
        for func in module.functions:
            fname = self._overload_fname(func)
            fmap_seed = self._var_type_map.setdefault(fname, {})
            for p in func.parameters:
                if not isinstance(p, _NIRParam):
                    continue
                pt = getattr(p, 'type', None)
                is_f64 = False
                if isinstance(pt, PrimitiveTypeNode) and getattr(pt, 'primitive', None) is PrimitiveType.F64:
                    is_f64 = True
                elif pt is not None and 'f64' in str(pt).lower():
                    is_f64 = True
                if is_f64:
                    fmap_seed[c_safe_name(p.register.name)] = 'f64'
                elif isinstance(pt, PrimitiveTypeNode) and getattr(pt, 'primitive', None) in _int_prims:
                    fmap_seed[c_safe_name(p.register.name)] = str(pt.primitive.value)
                elif pt is not None and str(pt).lower() in ('i64', 'int', 'int64', 'i32', 'int32', 'i16', 'int16', 'i8', 'int8', 'bool'):
                    fmap_seed[c_safe_name(p.register.name)] = str(pt).lower()
        # internal-ref: seed float-GLOBALS (top-level 'let x: float') in elke functie-fmap, zodat
        # _is_float_value(Register('amount')) True is → call-sites casten niet dubbel en
        # integer-ops worden geen float. legacy REAL-fields hangen hiervan af.
        _float_globals = getattr(module, 'float_globals', None) or {}
        if _float_globals:
            for func in module.functions:
                fname_fg = self._overload_fname(func)
                fmap_fg = self._var_type_map.setdefault(fname_fg, {})
                for gname, gtype in _float_globals.items():
                    fmap_fg[c_safe_name(gname)] = gtype

        # internal-ref FIX 1b: seed CallInst results of `-> float` (F64) functions
        # as f64 so mixed arithmetic at the call site auto-promotes correctly
        # and casts apply _nc_to_int. Results already flow raw (bits) — this
        # only fixes TYPE TRACKING, not value flow.
        # NOTE: CallInst.function is a GlobalSymbol (bare name, no .parameters),
        # so match by resolved C name: func_name(name, nparams) mirrors how
        # _gen_call resolves direct callees.
        _float_ret_cnames: set = set()
        for func in module.functions:
            rt = getattr(func, 'return_type', None)
            if rt is not None and 'f64' in str(rt).lower():
                _float_ret_cnames.add(self._overload_fname(func))
        self._float_ret_cnames = _float_ret_cnames
        if _float_ret_cnames:
            for func in module.functions:
                fname = self._overload_fname(func)
                fmap_seed = self._var_type_map.setdefault(fname, {})
                for block in func.blocks:
                    for inst in block.instructions:
                        if isinstance(inst, CallInst) and inst.dest:
                            callee = getattr(inst, 'function', None)
                            cname = getattr(callee, 'name', None)
                            if cname is None:
                                continue
                            resolved = self._func_name(cname, is_definition=True, nparams=len(inst.arguments))
                            # to_float(x) builtin also yields f64 bits
                            builtin_tf = cname == 'to_float'
                            if resolved in _float_ret_cnames or builtin_tf:
                                fmap_seed[c_safe_name(inst.dest.name)] = 'f64'

        # internal-ref: float-array-PARAM bases (fn foo(a: [float])) — het element-
        # type gaat verloren in NIR (param wordt i64), maar GEP-loads op deze
        # base bevatten al IEEE754-bits. Zonder f64-seed op de GEP-dests zag
        # _is_float_value de call-arg niet als float → de internal-ref call-wrap
        # deed _nc_to_float op al-float bits (double(bits(4.0)) = 4.6e18).
        # Zelfde seeding-mechanisme als de store-pass voor lokale arrays:
        # GEP-dest f64 → bestaande LoadInst-clausule typt de load door.
        _fap1197 = getattr(module, 'float_array_params', None) or {}
        if _fap1197:
            for func in module.functions:
                fname = self._overload_fname(func)
                fap_names = _fap1197.get(fname) or _fap1197.get(func.name)
                if not fap_names:
                    continue
                fmap = self._var_type_map.setdefault(fname, {})
                cnames = {c_safe_name(pn) for pn in fap_names}
                for block in func.blocks:
                    for inst in block.instructions:
                        if type(inst).__name__ == 'GEPInst' and getattr(inst, 'dest', None):
                            bp = getattr(inst, 'base_ptr', None)
                            bp_name = getattr(bp, 'name', '') if bp is not None else ''
                            if bp_name and (bp_name in cnames or c_safe_name(bp_name) in cnames):
                                fmap[inst.dest.name] = 'f64'

        for func in module.functions:
            fname = self._overload_fname(func)
            if fname not in self._var_type_map:
                self._var_type_map[fname] = {}
            fmap = self._var_type_map[fname]
            for block in func.blocks:
                for inst in block.instructions:
                    if hasattr(inst, 'alloc_type') and inst.alloc_type and inst.dest:
                        at = str(inst.alloc_type)
                        fmap[inst.dest.name] = at
                    # Also track arithmetic results where either operand is float
                    if hasattr(inst, 'opcode'):
                        _dest = getattr(inst, 'dest', None)
                        opc = getattr(inst, 'opcode', '')
                        if _dest is not None:
                            if opc in ('fmul', 'fadd', 'fsub', 'fdiv'):
                                fmap[_dest.name] = 'f64'
                            elif opc == 'mov':
                                # internal-ref (Gat B): NIROptimizer (constant folding)
                                # herschrijft fsub(0.0, 1.0) naar mov met een
                                # float-Literal, en copy-propagation maakt daarna
                                # ketens van mov-copies (t_12 = mov(-1.0);
                                # t_15 = mov(t_12)). Dest houdt dan double-bits,
                                # maar zonder deze tak staat de temp niet in de
                                # type-map: _is_float_value(Register(t_N)) = False
                                # -> internal-ref call-wrap _nc_to_float(al-raw-bits)
                                # = 1.38e18 i.p.v. -1.0 (probe_q2: 15 i.p.v. 12).
                                # NB: voor Register-operanden kan hier GEEN
                                # _get_var_type gebruikt worden — current_func_name
                                # staat pas tijdens _emit_function; kijk direct
                                # in de fmap die deze prescan aan het bouwen is
                                # (eerdere mov in dezelfde functie heeft de
                                # entry al gezet).
                                op1 = getattr(inst, 'operand1', None)
                                _mov_f = False
                                if op1 is not None:
                                    if hasattr(op1, 'name'):
                                        _vt = str(fmap.get(op1.name, '') or '')
                                        _mov_f = _vt.lower().startswith(
                                            ('f64', 'double')) \
                                            or self._is_float_value(op1)
                                    else:
                                        _mov_f = self._is_float_value(op1)
                                if _mov_f:
                                    fmap[_dest.name] = 'f64'
                            elif opc in ('mul', 'add', 'sub', 'div'):
                                # Check if either operand is float (literal or float-typed reg)
                                op1 = getattr(inst, 'operand1', None)
                                op2 = getattr(inst, 'operand2', None)
                                if self._is_float_value(op1) or self._is_float_value(op2):
                                    fmap[_dest.name] = 'f64'
                    # Track get() results from float arrays as float
                    if hasattr(inst, 'function') and hasattr(inst.function, 'name'):
                        if inst.function.name in ('get', 'get64') and hasattr(inst, 'arguments') and inst.dest:
                            ptr_arg = inst.arguments[0] if inst.arguments else None
                            ptr_name = getattr(ptr_arg, 'name', '') if hasattr(ptr_arg, 'name') else ''
                            if ptr_name in float_array_ptrs:
                                fmap[inst.dest.name] = 'f64'
                    # internal-ref (Gat B deel 2): GEP op een float-array -> dest
                    # is een float-slot-pointer; loads daarvan dragen double-
                    # bits. Zonder deze tak herkende _is_float_value de
                    # vec[i]-load in quantize_vec niet (fsub-familie/t_indexed,
                    # internal-ref): de internal-ref call-wrap vuurde _nc_to_float op
                    # al-float-bits -> INT64_MIN (-0.0) i.p.v. 15.
                    if type(inst).__name__ == 'GEPInst':
                        _gep_dest = getattr(inst, 'dest', None)
                        if _gep_dest is not None:
                            _bp = getattr(inst, 'base_ptr', None)
                            _bp_name = getattr(_bp, 'name', '') if _bp is not None else ''
                            if _bp_name and (_bp_name in float_array_ptrs
                                             or fmap.get(_bp_name, '').lower().startswith(('f64', 'double'))):
                                fmap[_gep_dest.name] = 'f64'
                    # internal-ref (NOO-3455): struct-veld-GEP naar een FLOAT-veld.
                    # De load bevat al IEEE754-bits, maar deze prescan zaaide alleen
                    # float-ARRAY-bases; een struct-veld-GEP (bron = StructType met
                    # een f64-veld op de benaderde index) bleef untyped. Gevolg: de
                    # volgende LoadInst-dest erfde geen f64 -> op de call-site was
                    # _is_float_value False -> de internal-ref call-wrap deed
                    # _nc_to_float op al-float bits (dubbele conversie: 3.5 ->
                    # 4615063718147915776.0). Fix: dest als f64 zaaien wanneer het
                    # benaderde veld een float-type is. Array-GEP's (source_type geen
                    # StructType) blijven onaangetast; int-velden worden niet gezaaid.
                    if type(inst).__name__ == 'GEPInst':
                        _st = getattr(inst, 'source_type', None)
                        _sfields = getattr(_st, 'fields', None)
                        if _sfields:
                            _fidx = None
                            for _ix in reversed(getattr(inst, 'indices', []) or []):
                                _v = getattr(_ix, 'value', None)
                                if isinstance(_v, int):
                                    _fidx = _v
                                    break
                            if _fidx is not None and 0 <= _fidx < len(_sfields):
                                _ftype = _sfields[_fidx][1]
                                _fstr = str(getattr(_ftype, 'primitive', _ftype)).lower()
                                if ('f64' in _fstr or 'f32' in _fstr
                                        or 'float' in _fstr or 'double' in _fstr):
                                    _gd = getattr(inst, 'dest', None)
                                    if _gd is not None:
                                        fmap[_gd.name] = 'f64'
                    # Track loads from float allocas
                    if hasattr(inst, 'address') and hasattr(inst, 'dest') and inst.dest:
                        if type(inst).__name__ == 'LoadInst':
                            addr = getattr(inst, 'address', None)
                            if addr:
                                addr_name = getattr(addr, 'name', None) or getattr(getattr(addr, 'address', None), 'name', None)
                                if addr_name and fmap.get(addr_name, '').startswith(('f64', 'F64', 'double')):
                                    fmap[inst.dest.name] = 'f64'
                    # internal-ref: BitcastInst naar float (`x as float` / `(float)x`)
                    # → dest is f64. Zonder dit bleef `let f = (float)w; print(f)`
                    # untyped → print_int print de raw bits i.p.v. de floatwaarde,
                    # en pass 2 (store-tracking) zag de cast niet als float-value.
                    if type(inst).__name__ == 'BitcastInst' and getattr(inst, 'dest', None):
                        _bdt = str(getattr(inst, 'dst_type', '') or '').lower()
                        if 'f64' in _bdt or 'float' in _bdt or 'double' in _bdt:
                            fmap[inst.dest.name] = 'f64'

        # Second pass: track stores of float values to variables (now that
        # fmul/fadd/etc. and get(float_array) results are in _var_type_map)
        # internal-ref: passes 2+3(+int-seal) als FIXPOINT-lus. Eén rondje was
        # onvoldoende voor ketens: `freq = accesses / age_hours` (auto-float
        # div) werd pas ná pass 3 als f64 herkend, dus `freq * 1.5`
        # double-converteerde de al-float bits (6.9e18-rommel). Monotoon:
        # types worden alleen toegevoegd, nooit verwijderd → maximale
        # 10 iteraties, dan break op stabiliteit.
        from noodlecore.nir.ast import Literal as _Lit1042
        _int_types_1042 = {'i64', 'int', 'int64', 'i32', 'int32',
                           'i16', 'int16', 'i8', 'int8', 'bool'}
        for _fix_iter in range(10):
            _changed = False
            for func in module.functions:
                fname = self._overload_fname(func)
                # internal-ref: _is_float_value → _get_var_type hangt aan
                # current_func_name. Tijdens deze pre-scan stond die nog op ''
                # (pas gezet bij emissie, regel ~4396), dus Register-lookups
                # (bv. BitcastInst-dest cast_N uit pass 1) vonden NOOIT een type
                # → `let wf = (float)w` kreeg géén f64 → pass 3 erfde i64 →
                # _float_arg wrapte opnieuw (_nc_to_float op al-float bits)
                # → 3.90313e-18 i.p.v. 9. Zet de functie-context hier.
                self.current_func_name = fname
                fmap = self._var_type_map.get(fname, {})
                for block in func.blocks:
                    for inst in block.instructions:
                        if type(inst).__name__ == 'StoreInst' and hasattr(inst, 'value') and hasattr(inst, 'address'):
                            if self._is_float_value(inst.value):
                                addr = inst.address
                                addr_name = getattr(addr, 'name', None) or getattr(getattr(addr, 'address', None), 'name', None)
                                if addr_name and fmap.get(addr_name) != 'f64':
                                    fmap[addr_name] = 'f64'
                                    _changed = True

            # Third pass: track loads from float variables (now that stores are tracked)
            for func in module.functions:
                fname = self._overload_fname(func)
                self.current_func_name = fname
                fmap = self._var_type_map.get(fname, {})
                for block in func.blocks:
                    for inst in block.instructions:
                        if type(inst).__name__ == 'LoadInst' and hasattr(inst, 'address') and inst.dest:
                            addr = getattr(inst, 'address', None)
                            if addr:
                                addr_name = getattr(addr, 'name', None) or getattr(getattr(addr, 'address', None), 'name', None)
                                if addr_name and fmap.get(addr_name, '').startswith(('f64', 'F64', 'double')):
                                    if fmap.get(inst.dest.name) != 'f64':
                                        fmap[inst.dest.name] = 'f64'
                                        _changed = True
                                # internal-ref: int-laden temps erven het int-type van
                                # hun bron, zodat _float_arg ze als BEWEZEN-int
                                # herkent en _nc_to_float wrapt. Zonder dit ging
                                # `w * 1.0` in main stíél fout (load-temp zonder
                                # type → raw int-bits het _nc_fmul in).
                                elif addr_name and fmap.get(addr_name, '').lower() in _int_types_1042:
                                    if fmap.get(inst.dest.name) != fmap[addr_name].lower():
                                        fmap[inst.dest.name] = fmap[addr_name].lower()
                                        _changed = True

            # internal-ref int-seal: pure-int arithmetic-resultaten typen als int
            # ( beide operanden bewezen int: int-literal / int-typed reg).
            # Zonder dit bleef `(now - creation) / 3600.0` fout: het sub-
            # resultaat kreeg geen type → _nc_fdiv kreeg raw int-bits.
            for func in module.functions:
                fname = self._overload_fname(func)
                self.current_func_name = fname
                fmap = self._var_type_map.get(fname, {})
                for block in func.blocks:
                    for inst in block.instructions:
                        opc = getattr(inst, 'opcode', '')
                        if opc in ('add', 'sub', 'mul', 'div', 'srem', 'and', 'or', 'xor') and getattr(inst, 'dest', None):
                            op1 = getattr(inst, 'operand1', None)
                            op2 = getattr(inst, 'operand2', None)
                            def _is_int_op_1042(op):
                                if isinstance(op, _Lit1042):
                                    v = getattr(op, 'value', None)
                                    return isinstance(v, int) and not isinstance(v, bool)
                                name = getattr(op, 'name', None)
                                if name:
                                    vt = str(fmap.get(name, '') or '').lower()
                                    return vt in _int_types_1042
                                return False
                            if _is_int_op_1042(op1) and _is_int_op_1042(op2):
                                if fmap.get(inst.dest.name) != 'i64':
                                    fmap[inst.dest.name] = 'i64'
                                    _changed = True
                        # internal-ref: arithmetic-float-hercheck (spiegel van pass 1,
                        # maar dan mét de rijkere fmap): int-opcode met
                        # float-operand → resultaat f64. Dit was de missende
                        # schakel voor `freq = accesses / age_hours`: pas in
                        # iteratie 2 is load_8 (age_hours) bewezen f64.
                        if opc in ('mul', 'add', 'sub', 'div') and getattr(inst, 'dest', None):
                            op1 = getattr(inst, 'operand1', None)
                            op2 = getattr(inst, 'operand2', None)
                            if fmap.get(inst.dest.name) != 'f64' and (
                                    self._is_float_value(op1) or self._is_float_value(op2)):
                                fmap[inst.dest.name] = 'f64'
                                _changed = True
            if not _changed:
                break

        # Build struct size lookup from module struct definitions
        self._struct_sizes: Dict[str, int] = {}  # type_name → size in bytes (field_count * 8)
        for struct in module.structs:
            if hasattr(struct, 'flattened_field_count'):
                self._struct_sizes[struct.name] = struct.flattened_field_count() * 8
            elif hasattr(struct, 'fields'):
                self._struct_sizes[struct.name] = len(struct.fields) * 8

        # Header
        self._emit('// NoodleCore C Backend Output')
        self._emit(f'// Generated from: {filename}')
        self._emit('')
        # internal-ref: _GNU_SOURCE MOET vóór alle includes staan. Op glibc zijn
        # strptime/sigwait anders onzichtbaar achter de feature-test macro;
        # macOS/clang merkt daar niks van (eerste Linux-native compile,
        # Latitude 7490 / Ubuntu 24.04, 13 okt).
        self._emit('#define _GNU_SOURCE')
        self._emit('#include <stdbool.h>')
        self._emit('#include <stdint.h>')
        self._emit('#include <stdlib.h>')
        self._emit('#include <string.h>')
        self._emit('#include <stdio.h>')
        # internal-ref STAP b2.1: static-inline null_ptr per TU. De C-stub
        # (ndb_fast_stubs.c:954) is een out-of-line call die in het hete
        # cel-leespad zit (q05: 999 samples onder exec_eval_expr; q09 ook
        # onder exec_find_column). static = interne linkage -> geen
        # duplicate symbol met de stubs-TU; latere auto-extern-decls in
        # de TU (C11 6.2.2p4: static-first wint) en clang -O2 inline't
        # hem (bewezen linkage_test 21nov: 0 symbolen in .o).
        self._emit('static inline int64_t null_ptr(void) { return 0; }'
                   '  // internal-ref b2.1')
        if self.use_noodledb:
            self._emit('#include "noodledb_runtime.h"  // Phase 5b: NoodleDB v2 backend')
            # internal-ref Fix B: declareer de volledige ndb_db_* bridge-surface.
            # De bridge (noodledb_bridge.c) wordt door cli.py native-build
            # gelinkt zodra de module ndb_* calls bevat, maar de gegenereerde
            # C had geen prototypes -> implicit-decl errors / stale stubs.
            # Signatures 1-op-1 uit noodledb_bridge.c (flat int64_t API).
            self._emit('// internal-ref: NoodleDB v2 flat bridge surface (noodledb_bridge.c)')
            self._emit('extern int64_t ndb_db_init(void);')
            self._emit('extern int64_t ndb_db_init_dir(int64_t path_ptr);')
            self._emit('extern int64_t ndb_db_shutdown(void);')
            self._emit('extern int64_t ndb_db_alloc(int64_t n);')
            self._emit('extern int64_t ndb_db_get(int64_t handle, int64_t index);')
            self._emit('extern int64_t ndb_db_set(int64_t handle, int64_t index, int64_t value);')
            self._emit('extern int64_t ndb_db_len(int64_t handle);')
            self._emit('extern int64_t ndb_db_clone(int64_t handle);')
            self._emit('extern int64_t ndb_db_transient_alloc(int64_t n);')
            self._emit('extern int64_t ndb_db_transient_set(int64_t buf_ptr, int64_t index, int64_t value);')
            self._emit('extern int64_t ndb_db_transient_get(int64_t buf_ptr, int64_t index);')
            self._emit('extern int64_t ndb_db_transient_freeze(int64_t buf_ptr, int64_t n);')
            self._emit('extern int64_t ndb_db_transient_freeze_fast(int64_t buf_ptr, int64_t n);')
            self._emit('extern void ndb_db_transient_free(int64_t buf_ptr);')
            self._emit('extern int64_t ndb_db_dedup_start(void);')
            self._emit('extern int64_t ndb_db_dedup_run(void);')
            self._emit('extern int64_t ndb_db_dedup_status(void);')
            self._emit('extern int64_t ndb_db_sort_parallel(int64_t buf_ptr, int64_t n);')
            self._emit('extern int64_t ndb_db_sort_parallel_desc(int64_t buf_ptr, int64_t n);')
            self._emit('extern int64_t ndb_db_sort_async(int64_t buf_ptr, int64_t n);')
            self._emit('extern int64_t ndb_db_sort_status(void);')
            self._emit('extern int64_t ndb_db_sort_quick(int64_t buf_ptr, int64_t n);')
            self._emit('extern int64_t ndb_db_sort_radix(int64_t buf_ptr, int64_t n);')
            self._emit('extern int64_t ndb_db_sort_hybrid(int64_t buf_ptr, int64_t n);')
            self._emit('extern int64_t ndb_db_persist(int64_t handle, int64_t key_str);')
            self._emit('extern int64_t ndb_db_load(int64_t key_str);')
            self._emit('extern int64_t ndb_db_str_intern(int64_t str_ptr);')
            self._emit('extern int64_t ndb_db_str_eq(int64_t a, int64_t b);')
            self._emit('extern int64_t ndb_db_str_data(int64_t s);')
            self._emit('extern int64_t ndb_db_dict_new(void);')
            self._emit('extern int64_t ndb_db_dict_set(int64_t dict_id, int64_t key_str, int64_t value);')
            self._emit('extern int64_t ndb_db_dict_get(int64_t dict_id, int64_t key_str);')
            self._emit('extern int64_t ndb_db_dict_size(int64_t dict_id);')
            self._emit('extern int64_t ndb_db_vec_add(int64_t handle);')
            self._emit('extern int64_t ndb_db_vec_search(int64_t query_handle, int64_t k);')
            self._emit('extern int64_t ndb_db_vec_result(int64_t i);')
            self._emit('extern int64_t ndb_db_vec_result_dist(int64_t i);')
            self._emit('extern int64_t ndb_db_compress(int64_t handle);')
            self._emit('extern int64_t ndb_db_stats(void);')
        self._emit('')

        # Wrappers for C stdlib conflicts
        self._emit('// Wrappers to avoid C stdlib conflicts')
        self._emit('static inline int64_t __nc_sizeof_flat(int64_t type_id) { (void)type_id; return 128; }  // fallback for unknown types')
        self._emit('static inline int64_t __nc_wrap_memcpy(int64_t dst, int64_t src, int64_t n) { memcpy((void*)dst, (void*)src, (size_t)n); return dst; }')
        self._emit('static inline int64_t __nc_wrap_memset(int64_t dst, int64_t val, int64_t n) { memset((void*)dst, (int)val, (size_t)n); return dst; }')
        self._emit('static inline int64_t __nc_wrap_strcmp(int64_t a, int64_t b) { if (!a || !b) return (a == b) ? 0 : (a < b) ? -1 : 1; return (int64_t)strcmp((const char*)(intptr_t)a, (const char*)(intptr_t)b); }')
        self._emit('static inline int64_t __nc_wrap_strncmp(int64_t a, int64_t b, int64_t n) { if (!a || !b) return (a == b) ? 0 : (a < b) ? -1 : 1; return (int64_t)strncmp((const char*)(intptr_t)a, (const char*)(intptr_t)b, (size_t)n); }')
        self._emit('// Print functions (transpiled code calls these)')
        self._emit('static inline int64_t __nc_print_int_impl(int64_t v) { printf("%lld\\n", (long long)v); return 0; }')
        self._emit('static inline int64_t __nc_print_float_impl(int64_t v) { union { int64_t i; double d; } u; u.i = v; printf("%g\\n", u.d); return 0; }')
        self._emit('static inline int64_t __nc_print_str_impl(int64_t v) { if (v) printf("%s\\n", (const char*)(intptr_t)v); return 0; }')
        self._emit('extern int64_t nc_db_init(int64_t db_path);')
        # internal-ref: pool-aware noodle_free-inline (zie bugfix bij noodle_free)
        self._emit('extern int ndb_pool_release_inline(int64_t ptr);')
        self._emit('extern int64_t nc_db_store(int64_t table, int64_t key, int64_t value);')
        self._emit('extern int64_t nc_db_lookup(int64_t table, int64_t key);')
        self._emit('extern int64_t nc_db_count(int64_t table);')
        self._emit('extern int64_t nc_db_delete(int64_t table, int64_t key);')
        # NOO-3455 (5dec): NC-model = int64-argumenten. Deze vijf functies stonden
        # als extern met char*-params gedeclareerd terwijl elke call-site een
        # int64-waarde doorgeeft -> 'incompatible integer to pointer conversion'
        # (gui.nc __nc_strcpy/__nc_strcat, ssh.nc __nc_str_set_char: cc-faal).
        # Nu static-inline wrappers met int64-params die zelf casten; return-
        # semantiek identiek aan nc_runtime_min.c (strcpy/strcat/set_char = 0).
        # Zij overschaduwen de nc_runtime_min.c-versies binnen deze TU (zelfde
        # patroon als de static inlines in nc_runtime_builtins.h).
        self._emit('static inline int64_t __nc_strcpy(int64_t dst, int64_t src) { if (dst && src) strcpy((char*)(intptr_t)dst, (const char*)(intptr_t)src); return 0; }')
        self._emit('static inline int64_t __nc_strcat(int64_t dst, int64_t src) { if (dst && src) strcat((char*)(intptr_t)dst, (const char*)(intptr_t)src); return 0; }')
        self._emit('static inline int64_t __nc_strlen(int64_t s) { return s ? (int64_t)strlen((const char*)(intptr_t)s) : 0; }')
        self._emit('static inline int64_t __nc_str_get_char(int64_t s, int64_t i) { const char* _p = (const char*)(intptr_t)s; return _p ? (int64_t)(unsigned char)_p[i] : 0; }')
        self._emit('static inline int64_t __nc_str_set_char(int64_t s, int64_t i, int64_t c) { char* _p = (char*)(intptr_t)s; if (_p) _p[i] = (char)c; return 0; }')
        # CRITICAL FIX: noodle_alloc must be declared as returning int64_t (64-bit).
        # Without this, C compiler assumes implicit int (32-bit), truncating heap pointers!
        self._emit('extern int64_t noodle_alloc(int64_t alloc_size);')

        # internal-ref (F2): arena-type + prototypes, alléén bij NC_ARENA=1.
        # Definitie van de functies woont in de runtime-TU
        # (nc_runtime_min.c / prelude); hier alleen declaraties zodat de
        # gegenereerde code ertegen kan linken. De implementatie is
        # bump-pointer zonder free-list (zie runtime-sectie).
        if getattr(self, '_arena_hdr_done', None) is None:
            self._arena_hdr_done = self._arena_enabled()
        if self._arena_hdr_done:
            self._emit('/* internal-ref (F2): scope-bump-arena type + protos */')
            self._emit('typedef struct __nc_arena_blk {')
            self._emit('    struct __nc_arena_blk* next;')
            self._emit('    size_t cap;')
            self._emit('    size_t off;')
            self._emit('} __nc_arena_blk;')
            self._emit('typedef struct { __nc_arena_blk* head; __nc_arena_blk* cur; size_t next_cap; } nc_arena;')
            self._emit('extern void nc_arena_init(nc_arena* a, int64_t cap_hint);')
            self._emit('extern int64_t nc_arena_push(nc_arena* a, int64_t bytes);')
            self._emit('extern void nc_arena_reset(nc_arena* a);')
            self._emit('extern void nc_arena_destroy(nc_arena* a);')
            self._emit('extern void nc_arena_destroy_p(nc_arena** pa);')
        # internal-ref (F8b): construct-box-slab proto, alléén bij NC_BOX_SLAB=1.
        # Definitie in nc_runtime_min.c (sizeclass-bump, arena-retentie).
        if self._box_slab_enabled():
            self._emit('/* internal-ref (F8b): construct-box-slab proto */')
            self._emit('extern int64_t nc_box_slab_alloc(int64_t size);')
        # internal-ref (F4): rel-pointer pack/verify intrinsics, alléén bij
        # NC_RELPTR=1 (static-inline per TU — linkt ook tegen preludes
        # zonder runtime-sectie). Layout: [0]=magic 'NCR1', [1]=slot-width,
        # [2]=byte-len, [3..]=8B-slots (offs = (v-(u64)base)>>3, max8).
        if self._relptr_enabled():
            self._emit('/* internal-ref (F4): rel-pointer pack/verify intrinsics */')
            self._emit('static inline int64_t nc_rel_pack_init(int64_t buf, int64_t max_slots, int64_t width) {')
            self._emit('  if (width != 1 && width != 2 && width != 4 && width != 8) width = 4;')
            self._emit('  ((int64_t*)(intptr_t)buf)[0] = (int64_t)0x4E435231LL;')
            self._emit('  ((int64_t*)(intptr_t)buf)[1] = width;')
            self._emit('  ((int64_t*)(intptr_t)buf)[2] = max_slots * 8;')
            self._emit('  return buf; }')
            self._emit('static inline int64_t nc_rel_pack_get(int64_t buf, int64_t i) { return ((int64_t*)(intptr_t)buf)[3 + i]; }')
            self._emit('static inline int64_t nc_rel_pack_set(int64_t buf, int64_t i, int64_t v) { ((int64_t*)(intptr_t)buf)[3 + i] = v; return 0; }')
            self._emit('static inline int64_t nc_rel_pack(int64_t buf, int64_t base, int64_t out) {')
            self._emit('  int64_t n = ((int64_t*)(intptr_t)buf)[2] / 8; int64_t w = ((int64_t*)(intptr_t)buf)[1];')
            self._emit('  for (int64_t i = 0; i < n; i++) {')
            self._emit('    int64_t v = ((int64_t*)(intptr_t)buf)[3 + i];')
            self._emit('    if (v == 0) {')
            self._emit('      if (w == 1) ((unsigned char*)(intptr_t)out)[24 + i] = 0;')
            self._emit('      else if (w == 2) ((unsigned short*)(intptr_t)out)[12 + i] = 0;')
            self._emit('      else if (w == 4) ((unsigned int*)(intptr_t)out)[6 + i] = 0;')
            self._emit('      else ((int64_t*)(intptr_t)out)[3 + i] = 0;')
            self._emit('      continue; }')
            self._emit('    int64_t off = (v - (int64_t)(intptr_t)base);')
            self._emit('    if (off < 0 || (off & 7) != 0 || (off >> 3) > (w == 1 ? 254 : (w == 2 ? 65534 : (w == 4 ? 4294967294LL : 9223372036854775807LL)))) return -1;')
            self._emit('    int64_t e = off >> 3;')
            self._emit('    if (w == 1) ((unsigned char*)(intptr_t)out)[24 + i] = (unsigned char)e;')
            self._emit('    else if (w == 2) ((unsigned short*)(intptr_t)out)[12 + i] = (unsigned short)e;')
            self._emit('    else if (w == 4) ((unsigned int*)(intptr_t)out)[6 + i] = (unsigned int)e;')
            self._emit('    else ((int64_t*)(intptr_t)out)[3 + i] = e; }')
            self._emit('  ((int64_t*)(intptr_t)out)[0] = (int64_t)0x4E435231LL;')
            self._emit('  ((int64_t*)(intptr_t)out)[1] = w;')
            self._emit('  ((int64_t*)(intptr_t)out)[2] = ((int64_t*)(intptr_t)buf)[2];')
            self._emit('  return 0; }')
            self._emit('static inline int64_t nc_rel_unpack(int64_t buf, int64_t base, int64_t packed, int64_t packed_len) {')
            self._emit('  if (((int64_t*)(intptr_t)packed)[0] != (int64_t)0x4E435231LL) return -1;')
            self._emit('  int64_t w = ((int64_t*)(intptr_t)packed)[1];')
            self._emit('  if (w != 1 && w != 2 && w != 4 && w != 8) return -2;')
            self._emit('  int64_t blen = ((int64_t*)(intptr_t)packed)[2];')
            self._emit('  if (blen < 0 || (blen & 7) != 0 || blen / 8 > 100000000LL) return -3;')
            self._emit('  int64_t need = 24 + (blen * w + 7) / 8;')
            self._emit('  if (need > packed_len) return -4;')
            self._emit('  int64_t n = blen / 8;')
            self._emit('  for (int64_t i = 0; i < n; i++) {')
            self._emit('    int64_t e;')
            self._emit('    if (w == 1) e = (int64_t)((unsigned char*)(intptr_t)packed)[24 + i];')
            self._emit('    else if (w == 2) e = (int64_t)((unsigned short*)(intptr_t)packed)[12 + i];')
            self._emit('    else if (w == 4) e = (int64_t)((unsigned int*)(intptr_t)packed)[6 + i];')
            self._emit('    else e = ((int64_t*)(intptr_t)packed)[3 + i];')
            self._emit('    if (e < 0) { return -5; }')
            self._emit('    ((int64_t*)(intptr_t)buf)[3 + i] = e == 0 ? 0 : ((int64_t)(intptr_t)base) + (e << 3); }')
            self._emit('  ((int64_t*)(intptr_t)buf)[0] = ((int64_t*)(intptr_t)packed)[0];')
            self._emit('  ((int64_t*)(intptr_t)buf)[1] = w;')
            self._emit('  ((int64_t*)(intptr_t)buf)[2] = blen;')
            self._emit('  return 0; }')
        self._emit('extern int64_t noodle_free(int64_t ptr);')
        # NOO-3455 (5dec): __nc_strstr/__nc_parse_int idem (extern char*-params -> static-inline
        # wrappers met int64-params; gui.nc 'incompatible integer to pointer conversion').
        self._emit('static inline int64_t __nc_strstr(int64_t haystack, int64_t needle) { return (haystack && needle) ? (int64_t)(intptr_t)strstr((const char*)(intptr_t)haystack, (const char*)(intptr_t)needle) : 0; }')
        self._emit('static inline int64_t __nc_parse_int(int64_t s, int64_t len) { char tmp[32]; int64_t n = (len < 31 ? len : 31); const char* p = (const char*)(intptr_t)s; if (!p || n < 0) return 0; memcpy(tmp, p, (size_t)n); tmp[n] = 0; return (int64_t)strtoll(tmp, NULL, 10); }')
        self._emit('extern int64_t __builtin_crypto_hash_sha256(const char* data, int64_t len);')
        self._emit('extern int64_t nc_time_ms(void);')
        # internal-ref: cleanup helper voor niet-ontsnappende 8B-boxen. Werd gealloc'd
        # met raw calloc (zelfde eenheid) → raw free. Attribuut draait bij elke
        # scope-exit (incl. early returns) — precies wat de box-lekken dekt.
        self._emit('#ifdef __GNUC__')
        self._emit('static inline void __nc_free_box(void* var) { int64_t** p = (int64_t**)var; if (p && *p) { free((void*)*p); *p = 0; } }')
        self._emit('#endif')
        self._emit('')
        self._emit('// sys.argv support: uses nc_runtime_min.c functions')
        # internal-ref: nc_argc/nc_argv are static inline in nc_runtime_builtins.h (inlined later).
        # Forward declare here so the wrappers below can call them.
        self._emit('static inline int64_t nc_argc(void);')
        self._emit('static inline int64_t nc_argv(int64_t idx);')
        # internal-ref nevenfix (pre-existing): de main()-wrapper die cli.py achter
        # de gegenereerde code plakt (internal-ref: __nc_set_args(argc, argv))
        # riep een nergens gedeclareerde functie — in de mixed/adaptive route
        # (clang -S -emit-llvm, geen nc_runtime_min.c header-guard mee) is dat
        # een harde C99-error. Declaratie hoort bij de code die de call bevat.
        self._emit('extern void __nc_set_args(int argc, char** argv);  // internal-ref/1197: gedefinieerd in nc_runtime_min.c')
        # SSH externs (nc_runtime_min.c)
        self._emit('extern int64_t nc_ssh_connect(int64_t, int64_t, int64_t, int64_t);')
        self._emit('extern int64_t nc_ssh_send(int64_t, int64_t);')
        self._emit('extern int64_t nc_ssh_recv(int64_t, int64_t, int64_t);')
        self._emit('extern int64_t nc_ssh_close(int64_t);')
        self._emit('extern int64_t nc_ssh_is_connected(int64_t);')
        # Math externs
        self._emit('extern int64_t __nc_format_f64(int64_t, int64_t);  // internal-ref')
        self._emit('extern int64_t nc_math_sqrt(int64_t);')
        self._emit('extern int64_t nc_math_pow(int64_t, int64_t);')
        self._emit('extern int64_t __nc_ipow(int64_t, int64_t);  // internal-ref: int ** exact')
        self._emit('extern int64_t nc_math_sin(int64_t);')
        self._emit('extern int64_t nc_math_cos(int64_t);')
        self._emit('extern int64_t nc_math_tan(int64_t);')
        self._emit('extern int64_t nc_math_log(int64_t);')
        self._emit('extern int64_t nc_math_exp(int64_t);')
        self._emit('extern int64_t nc_math_floor(int64_t);')
        self._emit('extern int64_t nc_math_ceil(int64_t);')
        self._emit('extern int64_t nc_math_abs(int64_t);')
        # String externs
        self._emit('extern int64_t nc_to_upper(int64_t);')
        self._emit('extern int64_t nc_to_lower(int64_t);')
        self._emit('extern int64_t nc_trim(int64_t);')
        self._emit('extern int64_t nc_char_at(int64_t, int64_t);')
        self._emit('extern int64_t nc_char_from_code(int64_t);')
        self._emit('extern int64_t nc_string_contains(int64_t, int64_t);')
        # NOO-3455: sequentie-operatoren (`x in seq`, `delete seq[i]`, is_array)
        self._emit('extern int64_t __nc_in(int64_t, int64_t);')
        self._emit('extern int64_t __nc_delete_at(int64_t, int64_t);')
        self._emit('extern int64_t __nc_is_array(int64_t);')
        self._emit('extern int64_t nc_string_find(int64_t, int64_t);')
        self._emit('extern int64_t nc_string_replace(int64_t, int64_t, int64_t);')
        self._emit('extern int64_t nc_string_substring(int64_t, int64_t, int64_t);')
        # File I/O externs
        self._emit('extern int64_t nc_file_read_all(int64_t);')
        self._emit('extern int64_t nc_file_write_all(int64_t, int64_t);')
        self._emit('extern int64_t nc_file_append(int64_t, int64_t);')
        self._emit('extern int64_t nc_file_exists(int64_t);')
        self._emit('extern int64_t nc_file_is_directory(int64_t);')
        self._emit('extern int64_t nc_file_size(int64_t);')
        self._emit('extern int64_t nc_file_delete(int64_t);')
        self._emit('extern int64_t nc_file_mkdir(int64_t);')
        self._emit('extern int64_t nc_path_join(int64_t, int64_t);')
        self._emit('extern int64_t nc_cwd(int64_t);')
        self._emit('extern int64_t nc_dir_list(int64_t);')
        # System externs
        self._emit('extern int64_t nc_exec(int64_t);')
        self._emit('extern int64_t nc_env_get(int64_t);')
        self._emit('extern void nc_sleep_ms(int64_t);')
        self._emit('extern int64_t nc_pid(void);')
        self._emit('extern int64_t nc_hostname(int64_t);')
        self._emit('extern int64_t nc_cpu_count(void);')
        # Random externs
        self._emit('extern int64_t nc_random_int(int64_t, int64_t);')
        self._emit('extern int64_t nc_random_seed(int64_t);')
        # Float/Int conversion externs
        self._emit('extern int64_t nc_int_to_float(int64_t);')
        self._emit('extern int64_t nc_float_to_int(int64_t);')
        self._emit('extern int64_t nc_float_to_string(int64_t);')
        self._emit('extern int64_t nc_float_to_string_fixed(int64_t, int64_t);')
        self._emit('extern int64_t nc_int_to_string(int64_t);')
        self._emit('extern int64_t nc_string_to_int(int64_t);')
        self._emit('extern int64_t nc_string_to_float(int64_t);')
        # Regex externs
        self._emit('extern int64_t nc_regex_match(int64_t, int64_t);')
        self._emit('extern int64_t nc_regex_find(int64_t, int64_t);')
        self._emit('extern int64_t nc_regex_count(int64_t, int64_t);')
        self._emit('extern int64_t nc_regex_replace(int64_t, int64_t, int64_t);')
        self._emit('extern int64_t nc_regex_replace_all(int64_t, int64_t, int64_t);')
        self._emit('extern int64_t nc_regex_first_match(int64_t, int64_t);')
        self._emit('extern int64_t nc_regex_matches(int64_t, int64_t);')
        self._emit('extern int64_t nc_regex_escape(int64_t);')
        self._emit('extern int64_t nc_regex_error(int64_t);')
        # Datetime externs
        self._emit('extern int64_t nc_datetime_now(void);')
        self._emit('extern int64_t nc_datetime_now_ms(void);')
        self._emit('extern int64_t nc_datetime_year(int64_t);')
        self._emit('extern int64_t nc_datetime_month(int64_t);')
        self._emit('extern int64_t nc_datetime_day(int64_t);')
        self._emit('extern int64_t nc_datetime_hour(int64_t);')
        self._emit('extern int64_t nc_datetime_minute(int64_t);')
        self._emit('extern int64_t nc_datetime_second(int64_t);')
        self._emit('extern int64_t nc_datetime_weekday(int64_t);')
        self._emit('extern int64_t nc_datetime_format(int64_t, int64_t);')
        self._emit('extern int64_t nc_datetime_to_iso(int64_t);')
        self._emit('extern int64_t nc_datetime_to_date_str(int64_t);')
        self._emit('extern int64_t nc_datetime_to_time_str(int64_t);')
        self._emit('extern int64_t nc_datetime_make(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);')
        self._emit('extern int64_t nc_datetime_diff_days(int64_t, int64_t);')
        self._emit('extern int64_t nc_datetime_add_days(int64_t, int64_t);')
        # Utility builtins (nc_runtime_min.c)
        # nc_strcat is defined as static inline below — no extern needed
        self._emit('extern int64_t nc_strequals(int64_t, int64_t);')
        self._emit('extern int64_t nc_chr(int64_t);')
        self._emit('extern void nc_exit(int64_t);')
        self._emit('extern void nc_mem_free(int64_t);')
        self._emit('extern void nc_mem_copy(int64_t, int64_t, int64_t);')
        self._emit('extern void __builtin_sleep_ms(int64_t);')
        self._emit('extern int64_t __builtin_time_now_ns(void);')
        self._emit('extern int64_t __builtin_sys_exec(int64_t);')
        self._emit('extern int64_t __builtin_exe_dir(void);')
        self._emit('extern int64_t __builtin_range(int64_t, int64_t);')
        self._emit('extern int64_t __builtin_dir_list(int64_t);')
        self._emit('extern int64_t __builtin_path_split(int64_t);')
        self._emit('static inline int64_t __nc_get_argc(void) { return nc_argc(); }')
        self._emit('static inline int64_t __nc_get_argv(void) { return nc_argv(0); }')
        self._emit('static inline int64_t __nc_string_to_int(int64_t ptr) {')
        self._emit('    if (!ptr) return 0;')
        self._emit('    return (int64_t)atoll((const char*)(intptr_t)ptr);')
        self._emit('}')
        self._emit('')
        # Count functions for sum(1 for v in arr if condition)
        self._emit('// sum(1 for v in arr if v < threshold) etc.')
        self._emit('static inline int64_t __nc_count_lt(int64_t arr, int64_t n, int64_t threshold) {')
        self._emit('    int64_t* a = (int64_t*)(intptr_t)arr; int64_t c = 0;')
        self._emit('    for (int64_t i = 0; i < n; i++) if (a[i] < threshold) c++;')
        self._emit('    return c;')
        self._emit('}')
        self._emit('static inline int64_t __nc_count_gte(int64_t arr, int64_t n, int64_t threshold) {')
        self._emit('    int64_t* a = (int64_t*)(intptr_t)arr; int64_t c = 0;')
        self._emit('    for (int64_t i = 0; i < n; i++) if (a[i] >= threshold) c++;')
        self._emit('    return c;')
        self._emit('}')
        self._emit('static inline int64_t __nc_count_lte(int64_t arr, int64_t n, int64_t threshold) {')
        self._emit('    int64_t* a = (int64_t*)(intptr_t)arr; int64_t c = 0;')
        self._emit('    for (int64_t i = 0; i < n; i++) if (a[i] <= threshold) c++;')
        self._emit('    return c;')
        self._emit('}')
        self._emit('static inline int64_t __nc_count_gt(int64_t arr, int64_t n, int64_t threshold) {')
        self._emit('    int64_t* a = (int64_t*)(intptr_t)arr; int64_t c = 0;')
        self._emit('    for (int64_t i = 0; i < n; i++) if (a[i] > threshold) c++;')
        self._emit('    return c;')
        self._emit('}')
        self._emit('static inline int64_t __nc_count_eq(int64_t arr, int64_t n, int64_t threshold) {')
        self._emit('    int64_t* a = (int64_t*)(intptr_t)arr; int64_t c = 0;')
        self._emit('    for (int64_t i = 0; i < n; i++) if (a[i] == threshold) c++;')
        self._emit('    return c;')
        self._emit('}')
        self._emit('')

        # NC Exception Handling (setjmp/longjmp based)
        # Portable C99. setjmp must be called directly in the function scope
        # (C standard requirement), so __nc_try is a MACRO, not a function.
        self._emit('// =====================================================================')
        self._emit('// NC Exception Handling (setjmp/longjmp based)')
        self._emit('// =====================================================================')
        self._emit('#include <setjmp.h>')
        self._emit('')
        self._emit('#define NC_MAX_TRY_DEPTH 32')
        self._emit('static jmp_buf* __nc_jmp_stack[NC_MAX_TRY_DEPTH];')
        self._emit('static jmp_buf __nc_jmp_bufs[NC_MAX_TRY_DEPTH];')
        self._emit('static int __nc_jmp_depth = 0;')
        self._emit('static int64_t __nc_exception_code = 0;')
        self._emit('static const char* __nc_exception_msg = "";')
        self._emit('')
        self._emit('#define NC_EXC_NONE        0')
        self._emit('#define NC_EXC_DIVZERO     1')
        self._emit('#define NC_EXC_NULLPTR     2')
        self._emit('#define NC_EXC_BOUNDS      3')
        self._emit('#define NC_EXC_OVERFLOW    4')
        self._emit('#define NC_EXC_GENERIC     99')
        self._emit('')
        self._emit('// Push a new exception handler. Returns pointer to the jmp_buf.')
        self._emit('// The caller does: if (setjmp(*__nc_push_jmp()) == 0) { try } else { except }')
        self._emit('static inline jmp_buf* __nc_push_jmp(void) {')
        self._emit('    if (__nc_jmp_depth < NC_MAX_TRY_DEPTH) {')
        self._emit('        __nc_jmp_stack[__nc_jmp_depth] = &__nc_jmp_bufs[__nc_jmp_depth];')
        self._emit('        return &__nc_jmp_bufs[__nc_jmp_depth++];')
        self._emit('    }')
        self._emit('    return &__nc_jmp_bufs[0];  // fallback')
        self._emit('}')
        self._emit('')
        self._emit('// Pop after successful try body (no exception).')
        self._emit('static inline int64_t __nc_pop_jmp(void) {')
        self._emit('    if (__nc_jmp_depth > 0) __nc_jmp_depth--;')
        self._emit('    return 0;')
        self._emit('}')
        self._emit('')
        self._emit('// Throw an exception. longjmps to the most recent try block, or exits.')
        self._emit('static inline int64_t __nc_throw(int64_t code) {')
        self._emit('    if (__nc_jmp_depth > 0) {')
        self._emit('        __nc_exception_code = code;')
        self._emit('        longjmp(__nc_jmp_bufs[--__nc_jmp_depth], (int)code);')
        self._emit('    }')
        self._emit('    /* No try block — print error and exit */')
        self._emit('    fprintf(stderr, "NC Exception (code %lld)\\n", (long long)code);')
        self._emit('    exit(1);')
        self._emit('    return code;  /* unreachable */')
        self._emit('}')
        self._emit('')
        self._emit('// Read the last exception code in a catch block.')
        self._emit('static inline int64_t __nc_last_error(void) {')
        self._emit('    return __nc_exception_code;')
        self._emit('}')
        self._emit('')
        self._emit('// Read the last exception name as a static string.')
        self._emit('static const char* __nc_exception_name(int64_t code) {')
        self._emit('    switch (code) {')
        self._emit('        case NC_EXC_DIVZERO: return "DivZeroError";')
        self._emit('        case NC_EXC_NULLPTR: return "NullPtrError";')
        self._emit('        case NC_EXC_BOUNDS: return "BoundsError";')
        self._emit('        case NC_EXC_OVERFLOW: return "OverflowError";')
        self._emit('        case NC_EXC_GENERIC: return "Exception";')
        self._emit('        default: return "Exception";')
        self._emit('    }')
        self._emit('}')
        # internal-ref: flat-int64 ABI — strings ZIJN int64-pointers; const char*-return
        # gaf -Wint-conversion op elke `let x = __nc_last_error_name()` (errors.nc).
        self._emit('static inline int64_t __nc_last_error_name(void) {')
        self._emit('    return (int64_t)(intptr_t)__nc_exception_name(__nc_exception_code);')
        self._emit('}')
        self._emit('')
        self._emit('// Safe division with exception on divide by zero')
        self._emit('static inline int64_t __nc_safe_div(int64_t a, int64_t b) {')
        self._emit('    if (b == 0) { __nc_throw(NC_EXC_DIVZERO); return 0; }')
        self._emit('    return a / b;')
        self._emit('}')
        self._emit('')
        self._emit('// Safe float division with exception on divide by zero')
        self._emit('static inline int64_t _nc_fsafe_div(int64_t a, int64_t b) {')
        self._emit('    // Operands are packed doubles; check the double for zero')
        self._emit('    double da = *(double*)&a;')
        self._emit('    double db = *(double*)&b;')
        self._emit('    if (db == 0.0) { __nc_throw(NC_EXC_DIVZERO); return 0; }')
        self._emit('    double result = da / db;')
        self._emit('    int64_t packed = *(int64_t*)&result;')
        self._emit('    return packed;')
        self._emit('}')
        self._emit('')
        self._emit('// malloc wrapper — renamed to avoid C stdlib conflict')
        self._emit('static inline int64_t nc_malloc_impl(int64_t size) {')
        self._emit('    return (int64_t)(intptr_t)calloc(1, (size_t)size);')
        self._emit('}')
        self._emit('')
        # printf wrapper — renamed to avoid C stdlib conflict
        self._emit('#include <stdarg.h>')
        self._emit('static inline int64_t nc_printf(const char* fmt, ...) {')
        self._emit('    va_list args;')
        self._emit('    va_start(args, fmt);')
        self._emit('    int result = vprintf(fmt, args);')
        self._emit('    va_end(args);')
        self._emit('    return (int64_t)result;')
        self._emit('}')
        self._emit('')

        # NC File I/O (C stdio-based)
        # Files are tracked by index into a static file table.
        # NC is a real language — it does real I/O.
        self._emit('// =====================================================================')
        self._emit('// NC File I/O (C stdio-based)')
        self._emit('// =====================================================================')
        self._emit('#ifndef NC_MAX_FILES')
        self._emit('#define NC_MAX_FILES 64')
        self._emit('static FILE* __nc_files[NC_MAX_FILES];')
        self._emit('static int __nc_file_count = 0;')
        self._emit('#endif')
        self._emit('')
        self._emit('// Open a file. mode is a string pointer.')
        self._emit('// Returns file handle (index >= 0) or -1 on error.')
        self._emit('static inline int64_t __nc_file_open(int64_t path_ptr, int64_t mode_ptr) {')
        self._emit('    if (__nc_file_count >= NC_MAX_FILES) return -1;')
        self._emit('    const char* path = (const char*)(intptr_t)path_ptr;')
        self._emit('    const char* mode = (const char*)(intptr_t)mode_ptr;')
        self._emit('    if (!path || !mode) return -1;')
        self._emit('    FILE* f = fopen(path, mode);')
        self._emit('    if (!f) return -1;')
        self._emit('    int idx = __nc_file_count++;')
        self._emit('    __nc_files[idx] = f;')
        self._emit('    return idx;')
        self._emit('}')
        self._emit('')
        self._emit('// Write string to file. Returns bytes written.')
        self._emit('static inline int64_t __nc_file_write(int64_t handle, int64_t str_ptr) {')
        self._emit('    if (handle < 0 || handle >= NC_MAX_FILES) return 0;')
        self._emit('    FILE* f = __nc_files[handle];')
        self._emit('    if (!f) return 0;')
        self._emit('    const char* s = (const char*)(intptr_t)str_ptr;')
        self._emit('    if (!s) return 0;')
        self._emit('    return (int64_t)fwrite(s, 1, strlen(s), f);')
        self._emit('}')
        self._emit('')
        self._emit('// Write integer to file as text.')
        self._emit('static inline int64_t __nc_file_write_int(int64_t handle, int64_t val) {')
        self._emit('    if (handle < 0 || handle >= NC_MAX_FILES) return 0;')
        self._emit('    FILE* f = __nc_files[handle];')
        self._emit('    if (!f) return 0;')
        self._emit('    return (int64_t)fprintf(f, "%lld", (long long)val);')
        self._emit('}')
        self._emit('')
        # NOO-3455: binaire IO op een file-index-handle. __nc_file_write gebruikt
        # strlen (stopt bij een NUL-byte) en de 3-arg __builtin_file_write in
        # nc_runtime_min.c verwacht een FILE*, terwijl __nc_file_open een index
        # geeft: de stdlib had zo geen zelfstandige binaire file-IO (de
        # ndb_file_*-helpers in ndb_fast_stubs.c slepen de hele NDB-link mee).
        self._emit('// Write len raw bytes from buf_ptr to file handle. Returns bytes written (-1 on bad handle).')
        self._emit('static inline int64_t __nc_file_write_bytes(int64_t handle, int64_t buf_ptr, int64_t len) {')
        self._emit('    if (handle < 0 || handle >= NC_MAX_FILES) return -1;')
        self._emit('    FILE* f = __nc_files[handle];')
        self._emit('    if (!f || !buf_ptr || len < 0) return -1;')
        self._emit('    return (int64_t)fwrite((const void*)(intptr_t)buf_ptr, 1, (size_t)len, f);')
        self._emit('}')
        self._emit('')
        self._emit('// Read up to len raw bytes into buf_ptr. Returns bytes read (-1 on bad handle).')
        self._emit('static inline int64_t __nc_file_read_bytes(int64_t handle, int64_t buf_ptr, int64_t len) {')
        self._emit('    if (handle < 0 || handle >= NC_MAX_FILES) return -1;')
        self._emit('    FILE* f = __nc_files[handle];')
        self._emit('    if (!f || !buf_ptr || len < 0) return -1;')
        self._emit('    return (int64_t)fread((void*)(intptr_t)buf_ptr, 1, (size_t)len, f);')
        self._emit('}')
        self._emit('')
        self._emit('// Read entire file into a new string. Returns string pointer.')
        self._emit('// Caller must not free (static buffer, last read wins).')
        self._emit('static inline int64_t __nc_file_read(int64_t handle) {')
        self._emit('    static char read_buf[65536];')
        self._emit('    if (handle < 0 || handle >= NC_MAX_FILES) return 0;')
        self._emit('    FILE* f = __nc_files[handle];')
        self._emit('    if (!f) return 0;')
        self._emit('    size_t n = fread(read_buf, 1, sizeof(read_buf)-1, f);')
        self._emit('    read_buf[n] = 0;')
        self._emit('    return (int64_t)(intptr_t)read_buf;')
        self._emit('}')
        self._emit('')
        self._emit('// Read one line from file. Returns string pointer or 0 on EOF.')
        self._emit('#ifndef __NC_FILE_READLINE_DEFINED')
        self._emit('#define __NC_FILE_READLINE_DEFINED')
        self._emit('static inline int64_t __nc_file_readline(int64_t handle) {')
        self._emit('    static char line_buf[4096];')
        self._emit('    if (handle < 0 || handle >= NC_MAX_FILES) return 0;')
        self._emit('    FILE* f = __nc_files[handle];')
        self._emit('    if (!f) return 0;')
        self._emit('    if (!fgets(line_buf, sizeof(line_buf), f)) return 0;')
        self._emit('    return (int64_t)(intptr_t)line_buf;')
        self._emit('}')
        self._emit('#endif')
        self._emit('')
        self._emit('// Close a file.')
        self._emit('static inline int64_t __nc_file_close(int64_t handle) {')
        self._emit('    if (handle < 0 || handle >= NC_MAX_FILES) return 0;')
        self._emit('    if (__nc_files[handle]) { fclose(__nc_files[handle]); __nc_files[handle] = NULL; }')
        self._emit('    return 0;')
        self._emit('}')
        self._emit('')

        # NC DateTime (C time.h-based)
        self._emit('// =====================================================================')
        self._emit('// NC DateTime (C time.h-based)')
        self._emit('// =====================================================================')
        self._emit('#include <time.h>')
        # Inline the runtime builtins header
        # was vroeger een absoluut pad buiten de repo — op Linux
        # bestaat dat niet en werd het HELE 112KB builtin-blok stilletjes
        # overgeslagen (undefined __builtin_array_* refs). Nu relatief aan
        # dit bestand: overal geldig.
        import os
        _hdr_path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                 'nc_runtime_builtins.h')
        if os.path.exists(_hdr_path):
            with open(_hdr_path) as _f:
                for _line in _f:
                    self._emit(_line.rstrip())
        else:
            # internal-ref: stille skip van dit hele blok gaf op Windows (wheel zonder
            # nir/*.h) "static inline ... used but never defined" -> link rc=1.
            import sys as _sys
            print('[WARN] nc_runtime_builtins.h niet gevonden naast nc_to_c.py '
                  '(pad: %s) - builtins NIET ge-inline; native-build zal link-falen'
                  % _hdr_path, file=_sys.stderr)
        self._emit('')
        self._emit('// Current time as Unix timestamp (seconds since epoch)')
        self._emit('static inline int64_t __nc_time_now(void) {')
        self._emit('    return (int64_t)time(NULL);')
        self._emit('}')
        self._emit('')
        self._emit('// Format timestamp as string. fmt is strftime format.')
        self._emit('// Returns string pointer (static buffer).')
        self._emit('static inline int64_t __nc_time_format(int64_t timestamp, int64_t fmt_ptr) {')
        self._emit('    static char time_buf[256];')
        self._emit('    time_t t = (time_t)timestamp;')
        self._emit('    struct tm* tm_info = localtime(&t);')
        self._emit('    const char* fmt = (const char*)(intptr_t)fmt_ptr;')
        self._emit('    if (!fmt || !tm_info) return 0;')
        self._emit('    strftime(time_buf, sizeof(time_buf), fmt, tm_info);')
        self._emit('    return (int64_t)(intptr_t)time_buf;')
        self._emit('}')
        self._emit('')
        self._emit('// Get year/month/day/hour/min/sec from timestamp')
        self._emit('static inline int64_t __nc_time_year(int64_t ts) {')
        self._emit('    time_t t = (time_t)ts; struct tm* tm = localtime(&t);')
        self._emit('    return tm ? tm->tm_year + 1900 : 0;')
        self._emit('}')
        self._emit('static inline int64_t __nc_time_month(int64_t ts) {')
        self._emit('    time_t t = (time_t)ts; struct tm* tm = localtime(&t);')
        self._emit('    return tm ? tm->tm_mon + 1 : 0;')
        self._emit('}')
        self._emit('static inline int64_t __nc_time_day(int64_t ts) {')
        self._emit('    time_t t = (time_t)ts; struct tm* tm = localtime(&t);')
        self._emit('    return tm ? tm->tm_mday : 0;')
        self._emit('}')
        self._emit('static inline int64_t __nc_time_hour(int64_t ts) {')
        self._emit('    time_t t = (time_t)ts; struct tm* tm = localtime(&t);')
        self._emit('    return tm ? tm->tm_hour : 0;')
        self._emit('}')
        self._emit('static inline int64_t __nc_time_minute(int64_t ts) {')
        self._emit('    time_t t = (time_t)ts; struct tm* tm = localtime(&t);')
        self._emit('    return tm ? tm->tm_min : 0;')
        self._emit('}')
        self._emit('static inline int64_t __nc_time_second(int64_t ts) {')
        self._emit('    time_t t = (time_t)ts; struct tm* tm = localtime(&t);')
        self._emit('    return tm ? tm->tm_sec : 0;')
        self._emit('}')
        self._emit('')

        # OVERLOAD DETECTION: find function names with multiple definitions
        _name_counts: Dict[str, int] = {}
        for func in module.functions:
            _name_counts[func.name] = _name_counts.get(func.name, 0) + 1
        for name, count in _name_counts.items():
            if count > 1:
                self._overload_names.add(name)
        # Build mangle map: for overloaded functions, each variant gets a unique C name
        # Key: (name, nparams, type_signature) where type_signature is a compact string
        _used_mangles: Dict[str, str] = {}  # base mangle → actual (for collision detection)
        for func in module.functions:
            if func.name in self._overload_names:
                nparams = len(func.parameters)
                # Build type signature from param types for disambiguation
                type_sig_parts = []
                for p in func.parameters:
                    ptype = str(getattr(p, 'type', 'i64'))
                    # Compact encoding: i64→i, i8*→s, f64→d, bool→b, struct→t
                    if 'i8*' in ptype or 'i8 *' in ptype or 'PTR' in ptype.upper():
                        type_sig_parts.append('s')
                    elif 'f64' in ptype or 'double' in ptype or 'F64' in ptype:
                        type_sig_parts.append('d')
                    elif 'bool' in ptype.lower():
                        type_sig_parts.append('b')
                    elif '*' in ptype or 'PTR' in ptype.upper():
                        type_sig_parts.append('p')
                    else:
                        type_sig_parts.append('i')
                type_sig = ''.join(type_sig_parts)
                base_mangle = f'{c_safe_name(func.name)}__{nparams}'
                # If there's a collision on param count alone, append type suffix
                if base_mangle in _used_mangles and _used_mangles[base_mangle] != type_sig:
                    mangled = f'{base_mangle}_{type_sig}'
                else:
                    mangled = base_mangle
                _used_mangles[mangled] = type_sig
                # Store under both (name, nparams) and (name, nparams, type_sig) keys
                self._overload_mangle[(func.name, nparams)] = mangled
                self._overload_mangle[(func.name, nparams, type_sig)] = mangled

        # Collect all function names first (for forward declarations)
        for func in module.functions:
            if func.name in self._overload_names:
                # Type-aware: find the correct mangled name for this specific definition
                fname = self._overload_fname(func)
            else:
                fname = self._func_name(func.name, is_definition=True, nparams=len(func.parameters))
            self.all_func_names.add(fname)
            # Also track original .nc names for call-site rename decisions
            self._defined_func_names.add(func.name)
            # Track return type for void-call detection (typed)
            # OVERLOAD: register both the original name AND the mangled name
            self.func_decls[func.name] = self._func_return_type(func)
            self.func_decls[fname] = self._func_return_type(func)
            # Param-kind-registratie: welke params zijn pointers in de C-signatuur.
            # Call-sites casten int64-args dan expliciet naar int64_t* ( uintptr_t-
            # roundtrip is waarde-besparend en maakt int→ptr legaal C).
            # NOO-3455 (5dec): een StructType-PARAMETER is geen pointer-param,
            # ook niet als een van zijn velden een pointer-type is. De
            # substring-test op str(type) zag `name: i64*` in de struct-dump van
            # NIROperand en castte de by-value-arg naar (int64_t*) terwijl de
            # C-signatuur int64_t vraagt (nc_to_nir.nc: cc-faal).
            def _param_kind(_p) -> str:
                _pt = getattr(_p, 'type', '')
                if type(_pt).__name__ == 'StructType':
                    return 'val'
                _pts = str(_pt)
                return 'ptr' if ('*' in _pts or 'PTR' in _pts.upper()) else 'val'
            _ptypes = [_param_kind(p) for p in func.parameters]
            if not hasattr(self, 'func_param_kinds'):
                self.func_param_kinds = {}
            self.func_param_kinds[func.name] = _ptypes
            self.func_param_kinds[fname] = _ptypes
            # Track param count for argument padding (use max for overloaded functions)
            cfname = c_safe_name(RENAME_MAP.get(func.name, func.name))
            nparams = len(func.parameters)
            if cfname not in self._func_param_counts or nparams > self._func_param_counts[cfname]:
                self._func_param_counts[cfname] = nparams

        # Extern function declarations
        self._emit('// External function declarations')
        # C-Rev2: always declare noodle_alloc (rename target for alloc())
        # internal-ref fix: emit extern for ALL modules that don't define their own alloc().
        # Previously only for non-noodledb modules, causing 'undeclared' in 32 stdlib files.
        # Note: RENAME_MAP renames alloc→noodle_alloc in C output, but the module-level
        # definition from memory.nc is still the implementation. Only skip the extern
        # if the module defines noodle_alloc directly (standalone compilation).
        module_func_names = {f.name for f in module.functions} if hasattr(module, 'functions') else set()
        if 'noodle_alloc' not in module_func_names:
            self._emit('extern int64_t noodle_alloc(int64_t);')
        # NC self-hosting: string split support
        self._emit('extern int64_t nc_split(int64_t, int64_t);')
        self._emit('extern int64_t nc_str(int64_t);')
        self._emit('extern int64_t nc_unwrap(int64_t);')
        self._emit('extern int64_t nc___slice(int64_t, int64_t, int64_t);')
        self._emit('extern int64_t nc_is_some(int64_t);')
        self._emit('extern int64_t nc_lstrip(int64_t);')
        # Only emit nc_pop/nc_push externs if module doesn't define its own
        _mod_fn_names = {f.name for f in module.functions}
        if 'pop' not in _mod_fn_names:
            self._emit('extern int64_t nc_pop(int64_t);')
        if 'push' not in _mod_fn_names:
            self._emit('extern int64_t nc_push(int64_t, int64_t);')
        if 'starts_with' not in _mod_fn_names:
            self._emit('extern int64_t nc_starts_with(int64_t, int64_t);')
        # NC Float Runtime: IEEE 754 double-in-int64_t operations
        # Use static inline for operation-specific functions → GCC inlines to native double ops
        self._emit('''\
// NC Float Runtime — static inline (zero overhead at -O2)
// IEEE 754 double bits ↔ int64_t type-punning via memcpy (standards-compliant)

static inline int64_t _nc_fadd(int64_t a, int64_t b) {
    double da, db, r; memcpy(&da,&a,8); memcpy(&db,&b,8);
    r = da + db; int64_t out; memcpy(&out,&r,8); return out;
}
static inline int64_t _nc_fsub(int64_t a, int64_t b) {
    double da, db, r; memcpy(&da,&a,8); memcpy(&db,&b,8);
    r = da - db; int64_t out; memcpy(&out,&r,8); return out;
}
static inline int64_t _nc_fmul(int64_t a, int64_t b) {
    double da, db, r; memcpy(&da,&a,8); memcpy(&db,&b,8);
    r = da * db; int64_t out; memcpy(&out,&r,8); return out;
}
static inline int64_t _nc_fdiv(int64_t a, int64_t b) {
    double da, db, r; memcpy(&da,&a,8); memcpy(&db,&b,8);
    r = da / db; int64_t out; memcpy(&out,&r,8); return out;
}
// Convert int to IEEE 754 double bit-pattern
static inline int64_t _nc_to_float(int64_t v) {
    double d = (double)v; int64_t out; memcpy(&out,&d,8); return out;
}
// Convert IEEE 754 double bit-pattern to int
static inline int64_t _nc_to_int(int64_t v) {
    double d; memcpy(&d,&v,8); return (int64_t)d;
}
// SIMD-FIX: Float↔int64_t conversions via double for clang auto-vectorization.
// Direct memcpy(float→int64) leaves upper 4 bytes undefined, blocking vectorization.
// Going through double (8 bytes = sizeof int64_t) gives a clean 1:1 bit pattern.
static inline int64_t _nc_float_to_bits(float f) {
    double d = (double)f;
    int64_t bits; memcpy(&bits, &d, 8); return bits;
}
static inline float _nc_bits_to_float(int64_t v) {
    double d; memcpy(&d, &v, 8);
    return (float)d;
}
''')
        self._emit('extern int64_t _nc_fop(const char*, int64_t, int64_t);  /* keep for compatibility */')
        self._emit('extern int64_t _nc_fcmp_i(int64_t, int64_t, int64_t);')

        # NC Inline Runtime — zero-overhead array/string ops (BENCH-FIX)
        # These replace extern function calls with static inline → GCC inlines to single instructions
        # For get/set/mem_*: only emit if module doesn't define its own
        # For len: ALWAYS emit (may be weak-linked with module's version)
        module_funcs = {f.name for f in module.functions}
        inline_lines = '// NC Inline Runtime — static inline for zero-overhead array access (BENCH-FIX)\n'
        if 'get' not in module_funcs:
            inline_lines += 'static inline int64_t get(int64_t addr, int64_t i) { return ((int64_t*)(intptr_t)addr)[i]; }\n'
        if 'set' not in module_funcs:
            inline_lines += 'static inline int64_t set(int64_t addr, int64_t i, int64_t val) { ((int64_t*)(intptr_t)addr)[i] = val; return 0; }\n'
        if 'mem_write' not in module_funcs:
            inline_lines += 'static inline void mem_write(int64_t addr, int64_t val) { *((int64_t*)(intptr_t)addr) = val; }\n'
        if 'mem_read' not in module_funcs:
            inline_lines += 'static inline int64_t mem_read(int64_t addr) { return *((int64_t*)(intptr_t)addr); }\n'
        # len: always emit as static inline — NC stdlib declarations use __builtin_string_length
        # which resolves to this inline. If the module also defines len(), the weak attribute
        # on the NC version + the linker's -undefined dynamic_lookup handles it.
        # Actually: if module defines len(), it generates a non-static definition that
        # would conflict. So only emit if module doesn't define len.
        if 'len' not in module_funcs:
            inline_lines += '''static inline int64_t len(int64_t addr) {
    if (!addr) return 0;
    if ((unsigned long)addr >= 0x100000000UL) {
        /* NC arrays: pointer to [len, cap, data...] header start */
        int64_t* hdr = (int64_t*)(intptr_t)addr;
        int64_t length = hdr[0];
        int64_t cap = hdr[1];
        if (length >= 0 && cap >= length && cap < 1000000) return length;
    }
    return (int64_t)strlen((const char*)(intptr_t)addr);
}
'''
        if '__len__' not in module_funcs:
            inline_lines += 'static inline int64_t __len__(int64_t addr) { return *((int64_t*)(intptr_t)addr); }\n'
        inline_lines += 'static inline int64_t get8(int64_t addr, int64_t i) { return ((int8_t*)(intptr_t)addr)[i]; }\n'
        inline_lines += 'static inline int64_t set8(int64_t addr, int64_t i, int64_t val) { ((int8_t*)(intptr_t)addr)[i] = (int8_t)val; return 0; }\n'
        # INTENT-PASS kernel: vectorizable sum over raw i64 array (expliciete n).
        # fold-sum rewrite van nc_intent_pass mapt hierop. Raw pointer-layout (zoals
        # get/set hierboven) — géén header — omdat de transpiler-route raw emitteert.
        inline_lines += 'static inline int64_t __builtin_array_sum(int64_t addr, int64_t n) {\n    if (!addr || n <= 0) return 0;\n    int64_t s = 0;\n    for (int64_t k = 0; k < n; k++) s += ((int64_t*)(intptr_t)addr)[k];\n    return s;\n}\n'
        self._emit(inline_lines)
        self._emit('''\
// NC SIMD Runtime — vectorized operations (BENCH-FIX: AVX-512)
static inline void vec_add(int64_t dst, int64_t a, int64_t b, int64_t n) {
    int64_t* __restrict pd = (int64_t*)(intptr_t)dst;
    const int64_t* __restrict pa = (const int64_t*)(intptr_t)a;
    const int64_t* __restrict pb = (const int64_t*)(intptr_t)b;
    for (int64_t i = 0; i < n; i++) pd[i] = pa[i] + pb[i];
}
static inline void vec_mul(int64_t dst, int64_t a, int64_t b, int64_t n) {
    int64_t* __restrict pd = (int64_t*)(intptr_t)dst;
    const int64_t* __restrict pa = (const int64_t*)(intptr_t)a;
    const int64_t* __restrict pb = (const int64_t*)(intptr_t)b;
    for (int64_t i = 0; i < n; i++) pd[i] = pa[i] * pb[i];
}
static inline void vec_sub(int64_t dst, int64_t a, int64_t b, int64_t n) {
    int64_t* __restrict pd = (int64_t*)(intptr_t)dst;
    const int64_t* __restrict pa = (const int64_t*)(intptr_t)a;
    const int64_t* __restrict pb = (const int64_t*)(intptr_t)b;
    for (int64_t i = 0; i < n; i++) pd[i] = pa[i] - pb[i];
}
static inline void vec_addconst(int64_t dst, int64_t a, int64_t k, int64_t n) {
    int64_t* __restrict pd = (int64_t*)(intptr_t)dst;
    const int64_t* __restrict pa = (const int64_t*)(intptr_t)a;
    for (int64_t i = 0; i < n; i++) pd[i] = pa[i] + k;
}
static inline void vec_scale(int64_t dst, int64_t a, int64_t s, int64_t n) {
    int64_t* __restrict pd = (int64_t*)(intptr_t)dst;
    const int64_t* __restrict pa = (const int64_t*)(intptr_t)a;
    for (int64_t i = 0; i < n; i++) pd[i] = pa[i] * s;
}
// Reduction: dot product a[0..n) · b[0..n)
static inline int64_t vec_dot(int64_t a, int64_t b, int64_t n) {
    const int64_t* __restrict pa = (const int64_t*)(intptr_t)a;
    const int64_t* __restrict pb = (const int64_t*)(intptr_t)b;
    int64_t dot = 0;
    for (int64_t i = 0; i < n; i++) dot += pa[i] * pb[i];
    return dot;
}
// Reduction: sum of all elements
static inline int64_t vec_sum(int64_t a, int64_t n) {
    const int64_t* __restrict pa = (const int64_t*)(intptr_t)a;
    int64_t s = 0;
    for (int64_t i = 0; i < n; i++) s += pa[i];
    return s;
}

// NC String Builder — capacity-doubling realloc (BENCH-FIX)
// Eliminates O(n^2) malloc+copy pattern in concat loops.
// Layout: [magic:8][capacity:8][len:8][data...]  pointer returned points to data.
// Magic 0x4E435342 ("NCSB") lets us safely identify builder strings vs literals.
static inline int64_t nc_sb_new(const char* init) {
    int64_t ilen = init ? (int64_t)strlen(init) : 0;
    int64_t cap = 32;
    while (cap < ilen + 1) cap *= 2;
    char* hdr = (char*)malloc(cap + 24);  /* 24 = magic + cap + len */
    *(int64_t*)hdr = 0x4E435342;          /* magic "NCSB" */
    *(int64_t*)(hdr + 8) = cap;           /* capacity */
    *(int64_t*)(hdr + 16) = ilen;         /* length */
    char* data = hdr + 24;
    if (init && ilen) memcpy(data, init, ilen);
    data[ilen] = 0;
    return (int64_t)(intptr_t)data;
}
static inline int64_t nc_sb_is_builder(int64_t s) {
    /* Safely check if s is a builder string by reading magic from header.
       We use mincore() to verify the page is readable before reading. */
    char* hdr = (char*)(intptr_t)s - 24;
    /* Heuristic: builder strings come from malloc, which on macOS returns
       pointers > 0x100000000 (4GB+). String literals are in low __TEXT segment. */
    if ((unsigned long)s < 0x100000000UL) return 0;
    int64_t magic = *(int64_t*)hdr;
    return magic == 0x4E435342;
}
static inline int64_t nc_sb_len(int64_t sb) {
    return *(int64_t*)((char*)(intptr_t)sb - 8);
}
static inline int64_t nc_sb_append(int64_t sb, const char* src, int64_t slen) {
    char* data = (char*)(intptr_t)sb;
    int64_t* hdr = (int64_t*)(data - 24);
    int64_t cur_len = hdr[2];
    int64_t cap = hdr[1];
    if (cur_len + slen + 1 > cap) {
        while (cur_len + slen + 1 > cap) cap *= 2;
        char* new_hdr = (char*)realloc(data - 24, cap + 24);
        hdr = (int64_t*)new_hdr;
        hdr[1] = cap;
        data = new_hdr + 24;
    }
    memcpy(data + cur_len, src, slen);
    cur_len += slen;
    data[cur_len] = 0;
    hdr[2] = cur_len;
    return (int64_t)(intptr_t)data;
}
static inline void nc_sb_free(int64_t sb) {
    free((char*)(intptr_t)sb - 24);
}

// NC String concat — builder-aware: O(1) amortized when appending to a builder
static inline int64_t nc_strcat(int64_t a, int64_t b) {
    const char* sa = (const char*)(intptr_t)a;
    const char* sb = (const char*)(intptr_t)b;
    if (!sa) sa = ""; if (!sb) sb = "";
    int64_t lb = (int64_t)strlen(sb);
    if (nc_sb_is_builder(a)) {
        /* Fast path: a is a builder → append b in-place (no malloc!) */
        return nc_sb_append(a, sb, lb);
    }
    /* Slow path: a is a literal → create builder from a, then append b */
    int64_t ns = nc_sb_new(sa);
    return nc_sb_append(ns, sb, lb);
}
''')

        # internal-ref (F8b lever 3): fused int-append helper, alléén bij
        # NC_SB_APPEND_INT=1. Format in stack-buffer (max 20 digits + teken,
        # INT64_MIN-veilig via -(v+1)+1), daarna het bewezen builder-pad:
        # in-place nc_sb_append bij builder, nc_sb_new bij literal.
        if self._sb_append_int_enabled():
            self._emit('// internal-ref (F8b): int-append peephole helper (geen malloc)')
            self._emit('static inline int64_t nc_strcat_int(int64_t a, int64_t v) {')
            self._emit('    char tmp[24]; int64_t len = 0; unsigned long long u;')
            self._emit('    if (v < 0) { tmp[len++] = 0x2D; u = (unsigned long long)(-(v + 1)) + 1ULL; }')
            self._emit('    else { u = (unsigned long long)v; }')
            self._emit('    char rev[24]; int64_t rn = 0;')
            self._emit('    do { rev[rn++] = (char)(0x30 + (u % 10ULL)); u /= 10ULL; } while (u);')
            self._emit('    while (rn) tmp[len++] = rev[--rn];')
            self._emit('    if (nc_sb_is_builder(a)) return nc_sb_append(a, tmp, len);')
            self._emit('    { const char* sa = (const char*)(intptr_t)a; if (!sa) sa = "";')
            self._emit('      return nc_sb_append(nc_sb_new(sa), tmp, len); }')
            self._emit('}')

        self._emit_runtime_declarations(module)
        self._emit('')

        # Global variables
        if module.global_variables:
            self._emit('// Global variables')
            for gname, ginfo in module.global_variables.items():
                self._emit_global_var(gname, ginfo)
            self._emit('')

        # Global constants
        if module.global_constants:
            self._emit('// Global constants')
            _g_counter = 0
            for cname, cval in module.global_constants.items():
                if cname in RENAME_MAP:
                    safe = RENAME_MAP[cname]
                else:
                    safe = c_safe_name(cname)
                # Prefix with _g_ to avoid collisions
                safe = f'_g_{safe}'
                # Deduplicate: if name already used, append counter
                if safe in self.global_var_names:
                    safe = f'_g_{safe}_{_g_counter}'
                    _g_counter += 1
                self.global_var_names.add(safe)
                # internal-ref/P20 BUG A: float-global constants kunnen tuple-
                # vormen zijn ('float_bits', ieee754, orig) of
                # ('float_bits_from_int', v) — emit dan correcte bits.
                if isinstance(cval, tuple) and len(cval) >= 2 and cval[0] in ('float_bits', 'float_bits_from_int'):
                    if cval[0] == 'float_bits':
                        # IEEE754 double-bits van de float-literal
                        self._emit(f'int64_t {safe} = (int64_t){cval[1]}ULL;  /* {cval[2]} */')
                    else:
                        # int-literal in float-typed global: emit letterlijke
                        # IEEE754-bits (C globals vereisen compile-time
                        # constant — _nc_to_float(0) is niet-const in C)
                        import struct as _struct2
                        fb = _struct2.unpack('q', _struct2.pack('d', float(cval[1])))[0]
                        self._emit(f'int64_t {safe} = (int64_t){fb}ULL;  /* {cval[1]}.0 */')
                else:
                    val = str(cval) if not isinstance(cval, bool) else ('1' if cval else '0')
                    self._emit(f'int64_t {safe} = {val};')
            self._emit('')

        # Global array init function — always emit (even if empty) so the
        # main wrapper can call it unconditionally
        self._emit('// Global array initialization (constructor: runs before main/dlopen)')
        # NOO-3455: top-level lets met runtime-initializer (nc_to_nir
        # _create_global_expr_init) worden in dezelfde constructor toegekend.
        # Prototype met dezelfde visibility-regel als de forward-decl-ronde
        # hieronder (static zodra de module pub-functies heeft).
        _has_expr_init = any(getattr(f, 'name', '') == '__nc_global_expr_init'
                             for f in module.functions)
        _expr_init_vis = ''
        if _has_expr_init and any(bool(getattr(f, 'is_pub', False)) for f in module.functions):
            _expr_init_vis = 'static '
        if _has_expr_init:
            self._emit(f'{_expr_init_vis}int64_t __nc_global_expr_init(void);')
        self._emit('__attribute__((constructor)) static void _nc_init_globals(void) {')
        if hasattr(self, '_global_array_inits') and self._global_array_inits:
            for gvar_name, elements in self._global_array_inits:
                n = len(elements)
                self._emit(f'    {gvar_name} = (int64_t)calloc({2 + n}, sizeof(int64_t));')
                self._emit(f'    ((int64_t*){gvar_name})[0] = {n};  // length')
                self._emit(f'    ((int64_t*){gvar_name})[1] = {n};  // capacity')
                for idx, (etype, eval) in enumerate(elements):
                    if etype == 'float':
                        import struct as _struct
                        bits = _struct.unpack('q', _struct.pack('d', eval))[0]
                        self._emit(f'    ((int64_t*){gvar_name})[{idx + 2}] = (int64_t){bits}ULL;  /* {eval} */')
                    else:
                        self._emit(f'    ((int64_t*){gvar_name})[{idx + 2}] = {eval};')
        if _has_expr_init:
            self._emit('    __nc_global_expr_init();')
        self._emit('}')
        self._emit('')

        # Functions
        # First pass: forward declarations for all functions
        # Fase C: type-aware — array params use int64_t* (consistent with definitions)
        # Build set of function names defined in THIS module (for static marking)
        self._module_func_names: Set[str] = set()
        for func in module.functions:
            self._module_func_names.add(self._overload_fname(func))
        # internal-ref (F8a): module-global-namen — escape-doelen die de
        # functie overleven; een arena-waarde die in een global landt
        # (store/set) dempt de kandidaat (dangling na return).
        self._module_global_names: Set[str] = set()
        for _gk, _gv in (getattr(module, 'global_variables', None) or {}).items():
            # internal-ref: global_variables is een dict — de NAAM zit in de key;
            # de value is een (init-str, align, type)-tuple zonder .name.
            # De oorspronkelijke loop las _gv.name/_gv.register.name (altijd
            # None hier) -> _module_global_names bleef leeg -> global-stores
            # dempten nóóit (arena-waarde in module-global = dangling na
            # return + noodle_free elders: ndb357_cache_fill ctbuf/nb ->
            # _g_g_noo958_coltypes/_g_g_noo250_nullbuf, bewezen internal-ref).
            _gn = _gk if isinstance(_gk, str) else (
                getattr(_gv, 'name', None)
                or (getattr(_gv, 'register', None) and getattr(_gv.register, 'name', None)))
            if _gn:
                self._module_global_names.add(c_safe_name(_gn))
        for _gk, _gv in (getattr(module, 'global_constants', None) or {}).items():
            _gn = _gk if isinstance(_gk, str) else (
                getattr(_gv, 'name', None)
                or (getattr(_gv, 'register', None) and getattr(_gv.register, 'name', None)))
            if _gn:
                self._module_global_names.add(c_safe_name(_gn))
        # internal-ref fase-1: legacy-regel — alleen static-marking toepassen als de
        # module expliciet pub gebruikt (anders legacy: alles extern, 0 regressie).
        # internal-ref fase-2: export_all (legacy NDB-modules) wint van de flip
        self._module_has_pub: bool = any(bool(getattr(f, 'is_pub', False)) for f in module.functions) \
            and not getattr(self, '_export_all', False) \
            and not getattr(self, '_mixed_mode', False)  # internal-ref Gat A
        self._pub_func_names: Set[str] = set()
        for func in module.functions:
            if bool(getattr(func, 'is_pub', False)):
                self._pub_func_names.add(self._overload_fname(func))
        # internal-ref: pub(crate)-set — publiek binnen de crate, verborgen voor
        # gebruikerscode. In C: __attribute__((visibility("hidden"))) op decl
        # én definitie. De symbol blijft linkbaar binnen één binary (use-route
        # = 1 unit) maar lekt NIET naar buiten in een dylib/obj (separate
        # compilation, internal-ref-patroon).
        self._crate_export_names: Set[str] = set()
        for _cn in (getattr(module, 'crate_exports', None) or set()):
            self._crate_export_names.add(_cn)
        seen_funcs: Set[str] = set()
        for func in module.functions:
            fname = self._overload_fname(func)
            if fname in seen_funcs:
                continue
            seen_funcs.add(fname)
            ret_type = self._func_return_type(func)
            # For overloaded functions, use actual param count (not max)
            nparams_actual = len(func.parameters)
            # Fase C: infer ptr params for this function
            fwd_var_types = self._infer_types(func)
            param_types = []
            ptr_indices = set()
            for i, param in enumerate(func.parameters):
                pname = self._local_var(param.register.name)
                if fwd_var_types.get(pname) == 'ptr':
                    # SIMD-FIX: emit float*/double* for typed pointer parameters
                    from noodlecore.nir.ast import PrimitiveTypeNode, PrimitiveType
                    c_ptr_type = 'int64_t*'
                    if hasattr(param, 'type') and hasattr(param.type, 'pointee_type'):
                        pt = param.type.pointee_type
                        if isinstance(pt, PrimitiveTypeNode) and hasattr(pt, 'primitive'):
                            if pt.primitive == PrimitiveType.F32:
                                c_ptr_type = 'float*'
                            elif pt.primitive == PrimitiveType.F64:
                                c_ptr_type = 'double*'
                    param_types.append(c_ptr_type)
                    ptr_indices.add(i)
                else:
                    param_types.append('int64_t')
            # Add dummy param types to match definition (overloaded functions)
            max_params = self._func_param_counts.get(fname, nparams_actual)
            while len(param_types) < max_params:
                param_types.append('int64_t')
            # Cache for call-site type checking (Fase C arg casting)
            self._func_ptr_params[fname] = ptr_indices
            # internal-ref: f64-param indices per callee — call-sites casten int-expressies
            # naar _nc_to_float zodat een int-argument niet raw int-bits als double leest.
            f64_idx = set()
            for i, param in enumerate(func.parameters):
                pty = str(getattr(param, 'type', '') or '')
                # internal-ref: *f32/*f64-POINTER-params NIET meenemen — call-sites
                # geven dan pointers, geen float-waarden (geen _nc_to_float-wrap).
                from noodlecore.nir.ast import PointerType as _PT
                if isinstance(getattr(param, 'type', None), _PT):
                    continue
                # internal-ref: structureel typen i.p.v. substring op str(type).
                # str() van een StructType bevat ALLE veldnamen — een veld of
                # methode die toevallig 'double'/'float' heet (bv. method
                # Calculator.double als veld in de struct-dump) type-de alors
                # de HELE self-param als f64 → call-site wrapte de pointer in
                # _nc_to_float() → garbage-pointer → SEGV. Alleen een echte
                # primitive f32/f64-param is een float-param.
                from noodlecore.nir.ast import PrimitiveTypeNode as _PTN
                from noodlecore.nir.ast import PrimitiveType as _PTE
                from noodlecore.nir.ast import StructType as _StructT
                from noodlecore.nir.ast import TensorType as _TensorT
                _ptnode = getattr(param, 'type', None)
                if isinstance(_ptnode, _PTN) and _ptnode.primitive in (_PTE.F32, _PTE.F64):
                    f64_idx.add(i)
                elif (not isinstance(_ptnode, (_PTN, _StructT, _TensorT))
                      and ('f64' in pty or 'f32' in pty or 'float' in pty or 'double' in pty)):
                    # fallback: alleen voor onbekende/primitieve-achtige nodes;
                    # struct/tensor/array-dumps bevatten veldnamen die 'double'
                    # heten zonder dat de param zelf float is (internal-ref).
                    f64_idx.add(i)
            if f64_idx:
                self._func_f64_params[fname] = f64_idx
            self._func_ptr_param_types[fname] = param_types
            params = ', '.join(param_types) if param_types else 'void'
            # internal-ref fase-1: forward decl zelfde visibility als definitie
            # internal-ref: pub(crate)-fns krijgen hidden-visibility-attribuut op
            # de decl ( définitie krijgt hem ook, zie functie-header hieronder)
            _fwd_vis = ''
            if getattr(self, '_module_has_pub', False) and fname not in getattr(self, '_pub_func_names', set()) \
                    and fname not in ('main', '_noodle_main'):
                _fwd_vis = 'static '
            elif fname in getattr(self, '_crate_export_names', set()):
                _fwd_vis = '__attribute__((visibility("hidden"))) '
            self._emit(f'{_fwd_vis}{ret_type} {fname}({params});')
        self._emit('')

        # SELFHOST-096: Extern declarations for cross-module functions.
        # Without these, GCC assumes int return type → cltq truncates 64-bit pointers to 32-bit.
        if self._all_known_funcs:
            # Only skip functions defined in THIS module; declare everything else as extern
            already = seen_funcs | self.declared_externs
            extern_lines = ['// Cross-module function declarations (SELFHOST-096)']
            for cfname in sorted(self._all_known_funcs):
                if cfname not in already and cfname not in self.global_var_names:
                    nparams = self._func_param_counts.get(cfname, 0)
                    params = ', '.join(['int64_t'] * nparams) if nparams > 0 else 'void'
                    extern_lines.append(f'extern int64_t {cfname}({params});')
                    already.add(cfname)
            extern_lines.append('')
            # Insert after forward declarations
            for line in extern_lines:
                self._emit(line)

        # Second pass: function definitions
        seen_funcs2: Set[str] = set()
        for func in module.functions:
            fname = self._overload_fname(func)
            if fname in seen_funcs2:
                continue
            seen_funcs2.add(fname)
            self._emit('')
            self._emit_function(func)

        # Emit extern declarations for unknown functions discovered during codegen
        if self._unknown_extern_fns:
            # Prepend declarations right after the existing extern block
            ext_lines = ['// Unknown external function declarations (fnptr cast)']
            # Collect names already declared (from STANDARD_RUNTIME and module externs)
            already_declared = set()
            for name, (ret_type, params) in STANDARD_RUNTIME.items():
                already_declared.add(c_safe_name(RENAME_MAP.get(name, name)))
            # Also include module extern functions that were already declared
            for ext in module.extern_functions:
                ename = ext.get('name', '')
                if ename:
                    already_declared.add(c_safe_name(RENAME_MAP.get(ename, ename)))
            # And locally defined functions
            for fname in self._defined_func_names:
                already_declared.add(c_safe_name(fname))
            # SELFHOST-096: also skip functions already declared via cross-module externs
            already_declared |= self._all_known_funcs
            # BENCH-FIX: skip functions defined as static inline in header
            already_declared |= {'get', 'set', 'mem_write', 'mem_read', 'len', '__len__', 'nc_strcat', 'get8', 'set8',
                                 'vec_add', 'vec_mul', 'vec_scale', 'vec_dot', 'vec_sum'}
            for fn_name in sorted(self._unknown_extern_fns):
                safe_name = c_safe_name(fn_name)
                # internal-ref (F4): nc_rel_* staat hierboven al als static-inline
                # (alleen bij NC_RELPTR=1) — geen tweede declaratie, anders
                # 'redefinition'-conflict.
                if safe_name.startswith('nc_rel_') and self._relptr_enabled():
                    continue
                if safe_name not in already_declared:
                    arity = self._unknown_extern_arity.get(fn_name, 0)
                    if arity == 0:
                        ext_lines.append(f'extern int64_t {safe_name}(void);')
                    else:
                        params = ', '.join(['int64_t'] * arity)
                        ext_lines.append(f'extern int64_t {safe_name}({params});')
                        # NOO-3455 (5dec): variadische fmt-functies (println/printf/..) kregen
                        # een VASTE arity (max args gezien in de TU) -> elke call met
                        # minder args = 'too few arguments, expected 6, have N'
                        # (interpreter.nc 20x). Zelfde variadic-contract als bij
                        # module-externs hierboven en nc_link_stubs.c (int64_t, ...).
                        if safe_name in _Noo3455Variadic:
                            ext_lines[-1] = f'extern int64_t {safe_name}(int64_t, ...);'
                    # internal-ref: register so undeclared-reg pass doesn't shadow it with a local var
                    self.declared_externs.add(safe_name)
                    self._int64_param_externs.add(safe_name)
            ext_lines.append('')
            # Insert after the existing external declarations section
            # Find the marker line and insert after it
            insert_idx = None
            for i, line in enumerate(self.output_lines):
                if 'External function declarations' in line:
                    insert_idx = i
                    break
            if insert_idx is not None:
                # Find the next blank line after the section
                j = insert_idx + 1
                while j < len(self.output_lines) and self.output_lines[j].strip():
                    j += 1
                for k, line in enumerate(ext_lines):
                    self.output_lines.insert(j + k, line)
            else:
                # Fallback: prepend before functions
                for line in ext_lines:
                    self.output_lines.insert(0, line)

        # String constants at top (prepend)
        if self.string_constants:
            str_lines = ['// String constants']
            for s, var_name in self.string_constants.items():
                escaped = c_escape_string(s)
                str_lines.append(f'static const char* const {var_name} = "{escaped}";')
            str_lines.append('')
            self.output_lines = str_lines + self.output_lines

        # Post-pass: replace __nc_try() function calls with real setjmp().
        # The C standard requires setjmp() to be called directly in the
        # function scope — it cannot be hidden inside another function.
        # NC source uses __nc_try() as a placeholder; nc_to_c rewrites it.
        # Pattern: "t_N = __nc_try()" → "t_N = setjmp(__nc_jmp_bufs[__nc_jmp_depth++])"
        # And: "__nc_try_end()" → "__nc_jmp_depth--"
        import re
        new_lines = []
        for line in self.output_lines:
            if '__nc_try()' in line and 'setjmp' not in line:
                # Replace __nc_try() with setjmp(__nc_jmp_bufs[__nc_jmp_depth++])
                line = line.replace('__nc_try()', 'setjmp(__nc_jmp_bufs[__nc_jmp_depth++])')
            if '__nc_try_end()' in line:
                # Replace __nc_try_end() with __nc_pop_jmp()
                line = line.replace('__nc_try_end()', '__nc_pop_jmp()')
            # Replace print_int(x, 0, 0) → __nc_print_int_impl(x)
            line = re.sub(r'print_int\(([^,]+),\s*[^,)]+,\s*[^)]+\)', r'__nc_print_int_impl(\1)', line)
            # Replace print_str(x, ...) → __nc_print_str_impl(x)
            line = re.sub(r'print_str\(([^,)]+),\s*[^)]*\)', r'__nc_print_str_impl(\1)', line)
            # Replace length(__nc_get_argv()) → __nc_get_argc()
            line = re.sub(r'length\(__nc_get_argv\(\)\)', '__nc_get_argc()', line)
            # Replace get(__nc_get_argv(), N) → nc_argv(N)
            line = re.sub(r'get\(__nc_get_argv\(\),\s*(\d+)\)', r'nc_argv(\1)', line)
            new_lines.append(line)
        self.output_lines = new_lines

        # internal-ref: Fix closure scope — Python decorator pattern generates
        # functions that reference 'decorated' from a different function's scope.
        # Detect '&varname' patterns and promote ONLY truly cross-scope refs.
        import re as _re_closure
        full_code = '\n'.join(self.output_lines)
        # Only target the specific Python decorator pattern: '&decorated'
        # where decorated is a local in one function but referenced from another.
        if '(int64_t)&decorated' in full_code or '&decorated' in full_code:
            # Check if 'decorated' is declared as a local (not global)
            has_local_decorated = bool(_re_closure.search(r'^int64_t\s+decorated\s*=', full_code, _re_closure.MULTILINE))
            if has_local_decorated:
                # Remove the local declaration and emit a file-scope static
                self.output_lines = [
                    line.replace('int64_t decorated = 0;  // undeclared reg', '// decorated promoted to file scope')
                        .replace('int64_t decorated = 0; // undeclared reg', '// decorated promoted to file scope')
                        .replace('int64_t decorated = 0;  // undeclared reg(list)', '// decorated promoted to file scope')
                        .replace('int64_t decorated = 0; // undeclared reg(list)', '// decorated promoted to file scope')
                        .replace('int64_t decorated = 0;', '// decorated promoted to file scope')
                    for line in self.output_lines
                ]
                # Insert file-scope static before first function definition
                for i, line in enumerate(self.output_lines):
                    if line.startswith('int64_t ') and '{' in line and '//' not in line:
                        self.output_lines.insert(i, 'static int64_t decorated = 0;  // internal-ref: promoted from local (closure scope)')
                        break

        # internal-ref: Pre-declare sc_NNNN variables that are used before their declaration
        # (basic block ordering issue with short-circuit evaluation merge blocks)
        import re as _re_sc
        full_code_sc = '\n'.join(self.output_lines)
        sc_vars = set(_re_sc.findall(r'\bsc_(\d+)\b', full_code_sc))
        if sc_vars:
            new_output = []
            current_func_sc_decls = set()
            in_function = False
            for line in self.output_lines:
                if _re_sc.match(r'^int64_t\s+\w+\s*\(', line) and '{' in line:
                    current_func_sc_decls = set()
                    in_function = True
                # Check if this line declares an sc_ var
                decl_match = _re_sc.match(r'^\s+int64_t\s+(sc_\d+)\s*=', line)
                if decl_match:
                    var = decl_match.group(1)
                    if var in current_func_sc_decls:
                        # Already pre-declared, convert declaration to assignment
                        line = _re_sc.sub(r'^\s+int64_t\s+(sc_\d+)\s*=', '    \\1 =', line)
                    else:
                        current_func_sc_decls.add(var)
                # Check if this line uses an sc_ var that's not yet declared
                if in_function and not decl_match:
                    for m in _re_sc.finditer(r'\b(sc_\d+)\b', line):
                        var = m.group(1)
                        if var not in current_func_sc_decls and f'int64_t {var}' not in line:
                            new_output.append(f'    int64_t {var} = 0;  // internal-ref: pre-declared (used before bb_merge)')
                            current_func_sc_decls.add(var)
                new_output.append(line)
            self.output_lines = new_output

        # internal-ref: Fix calls with too few arguments — pad with trailing 0s
        # Only target the specific known-problematic functions
        import re as _re_pad
        _pad_targets = {
            'ExcelViewerTab__open_browser': 3,
            'FirewallBackupTab__after': 4,
            'SwitchBackupTab__after': 4,
            'FirewallManager': 1,
            'NetworkInventoryTab__after': 9,  # internal-ref: defined w/ 9 params, called w/ fewer
            '_post_menu': 2,  # internal-ref: declared w/ 2 params, some calls use 1
        }
        def _extract_balanced_args(line, fname):
            """Find fname(...) respecting nested parens. Returns [(full_match, args_str)]."""
            results = []
            search = fname + '('
            pos = 0
            while True:
                idx = line.find(search, pos)
                if idx == -1:
                    break
                start = idx + len(fname) + 1  # past the '('
                depth = 1
                end = start
                while end < len(line) and depth > 0:
                    if line[end] == '(':
                        depth += 1
                    elif line[end] == ')':
                        depth -= 1
                    end += 1
                if depth == 0:
                    args_str = line[start:end-1]
                    results.append((line[idx:end], args_str))
                pos = end
            return results

        new_output = []
        for line in self.output_lines:
            if 'extern int64_t' not in line:
                for fname, arity in _pad_targets.items():
                    if fname in line and '(' in line:
                        matches = _extract_balanced_args(line, fname)
                        for full_match, args_str in matches:
                            args_str = args_str.strip()
                            if args_str:
                                actual = args_str.count(',') + 1
                            else:
                                actual = 0
                            if actual < arity:
                                if actual == 0:
                                    new_args = ', '.join(['0'] * arity)
                                else:
                                    new_args = args_str + ', 0' * (arity - actual)
                                line = line.replace(full_match, f'{fname}({new_args})')
            new_output.append(line)
        self.output_lines = new_output

        # internal-ref: Also fix extern declarations for _pad_targets functions.
        # The padding pass above adds args to CALL sites, but the extern declaration
        # may still say (void). Fix the declaration to match the padded arity.
        for fname, arity in _pad_targets.items():
            new_decl = f'extern int64_t {fname}({", ".join(["int64_t"] * arity)});'
            decl_pattern = _re_pad.compile(rf'extern int64_t {fname}\s*\([^)]*\);')
            self.output_lines = [
                decl_pattern.sub(new_decl, line)
                if f'extern int64_t {fname}(' in line else line
                for line in self.output_lines
            ]

        # internal-ref/internal-ref: Strip leaked NC source that the NIR converter couldn't translate.
        # py_to_nc_v2 generates NC code for pandas/CSV/comprehensions that the NC parser
        # partially understands — the NIR converter dumps the unhandled parts as raw text
        # into the instruction stream. These show up as:
        #   - 'let x = ...' statements (variable declarations in NC syntax)
        #   - 'for x in 0..length(...) {' (NC for-in loops)
        #   - 'break' / 'continue' without semicolons
        #   - bare assignments without semicolons
        #   - incomplete 'set(arr, idx,' calls (missing the value argument)
        #   - '} else {' blocks that don't match any C if statement
        #
        # Strategy: detect and neutralize raw NC lines. For lines that look like valid
        # variable declarations, convert to C. For incomplete/garbage lines, comment out.
        import re as _re_let

        # Patterns that indicate raw NC text leaked into C output
        _nc_let_re = re.compile(r'^(\s*)let\s+(\w+)\s*=')
        _nc_for_in_re = re.compile(r'^\s*for\s+\w+\s+in\s+')
        _nc_bare_break = re.compile(r'^\s*break\s*$')
        _nc_bare_continue = re.compile(r'^\s*continue\s*$')
        _nc_else_re = re.compile(r'^\s*\}\s*else\s*\{')
        _nc_incomplete_set = re.compile(r'^\s*set\s*\([^,]+,\s*\d+\s*,\s*$')
        # internal-ref: Additional raw NC patterns that leak into C output
        _nc_bare_set = re.compile(r'^\s*set\s*\([^)]+\)\s*$')  # set() without semicolon
        _nc_bare_return = re.compile(r'^\s*return\s+.*[^;{}]\s*$')  # return without semicolon
        _nc_nc_fn = re.compile(r'^\s*fn\s+\w+\s*\(')  # NC function definition (fn name( )
        _nc_alloc_assign = re.compile(r'^(\s*)int64_t\s+(\w+)\s*=\s*alloc\((\d+)\)\s*$')  # alloc without ;
        _nc_dict_construct = re.compile(r'^\s*int64_t\s+__dict_\d+\s*=\s*alloc\(\d+\)\s*$')

        # internal-ref: Some output_lines entries contain embedded newlines (multi-line blocks
        # emitted by instruction generators). We need to process each subline within these
        # multi-line entries, then re-join them.
        expanded_lines = []
        for line in self.output_lines:
            if '\n' in line:
                expanded_lines.extend(line.splitlines())
            else:
                expanded_lines.append(line)
        self.output_lines = expanded_lines

        new_lines = []
        _skip_depth = 0  # internal-ref: brace depth tracker for skipping raw NC for-in bodies
        for line in self.output_lines:
            stripped = line.rstrip()

            # internal-ref: Skip body of raw NC for-in loops that were stripped
            if _skip_depth > 0:
                _skip_depth += stripped.count('{') - stripped.count('}')
                if _skip_depth <= 0:
                    _skip_depth = 0
                continue

            # Skip comments and empty lines
            if not stripped or stripped.startswith('//'):
                new_lines.append(line)
                continue

            # Convert 'let x = ...' to 'int64_t x = ...;'
            m = _nc_let_re.match(stripped)
            if m:
                indent = m.group(1)
                rest = stripped[m.end():].rstrip()
                if not rest.endswith(';'):
                    rest += ';'
                rest = rest.replace('csv.QUOTE_MINIMAL', '0')
                new_lines.append(f'{indent}int64_t {m.group(2)} = {rest}')
                continue

            # Comment out raw NC for-in loops — strip entire block (header + body)
            if _nc_for_in_re.match(stripped):
                brace_depth = stripped.count('{') - stripped.count('}')
                new_lines.append(f'// internal-ref: stripped raw NC for-in: {stripped.strip()[:80]}')
                if brace_depth > 0:
                    _skip_depth = brace_depth
                continue

            # Fix bare break/continue (add semicolons)
            if _nc_bare_break.match(stripped) or _nc_bare_continue.match(stripped):
                new_lines.append(stripped + ';')
                continue

            # NC function definitions in body — comment out
            if _nc_nc_fn.match(stripped):
                new_lines.append(f'// internal-ref: stripped NC definition: {stripped.strip()[:80]}')
                continue

            # Bare set() calls without semicolons — only in NC-generated code (not runtime)
            if _nc_bare_set.match(stripped) and ('__dict_' in stripped or '__arr_' in stripped or '__comp_' in stripped):
                new_lines.append(stripped + ';')
                continue

            # Bare return without semicolon — only in NC-generated code (not runtime)
            if _nc_bare_return.match(stripped) and not stripped.endswith(')') and ('__dict_' in stripped or '__arr_' in stripped):
                new_lines.append(stripped + ';')
                continue

            # Dict construction without semicolon
            if _nc_dict_construct.match(stripped):
                new_lines.append(stripped + ';')
                continue

            # Alloc without semicolon
            m_alloc = _nc_alloc_assign.match(stripped)
            if m_alloc:
                new_lines.append(f'{m_alloc.group(1)}int64_t {m_alloc.group(2)} = alloc({m_alloc.group(3)});')
                continue

            # Comment out orphaned '} else {' blocks from raw NC if-else chains
            if _nc_else_re.match(stripped):
                is_nc_context = False
                for j in range(len(new_lines) - 1, max(len(new_lines) - 10, -1), -1):
                    prev = new_lines[j].strip()
                    if ('__tern_' in prev or 'TODO:' in prev or 'loose ' in prev or
                        prev.startswith('0') or prev.endswith('0')):
                        is_nc_context = True
                        break
                    if prev == '}' or prev.endswith('}'):
                        break
                if is_nc_context:
                    new_lines.append(f'// internal-ref: stripped orphaned else: {stripped.strip()[:80]}')
                    continue

            # Comment out incomplete set() calls (missing value argument)
            if _nc_incomplete_set.match(stripped):
                new_lines.append(f'// internal-ref: stripped incomplete set: {stripped.strip()[:80]}')
                continue

            # Neutralize csv.QUOTE_MINIMAL anywhere it appears
            if 'csv.QUOTE_MINIMAL' in stripped:
                line = line.replace('csv.QUOTE_MINIMAL', '0')

            new_lines.append(line)

        self.output_lines = new_lines

        # internal-ref: Fix missing labels — when raw NC blocks get stripped/commented,
        # goto targets may reference labels that don't exist. Insert empty label
        # definitions right before the function's closing brace.
        _goto_label_re = re.compile(r'goto\s+(bb_\w+)')
        _label_def_re = re.compile(r'^(bb_\w+):')
        _goto_targets = set()
        _defined_labels = set()
        for line in self.output_lines:
            for m in _goto_label_re.finditer(line):
                _goto_targets.add(m.group(1))
            m = _label_def_re.match(line.strip())
            if m:
                _defined_labels.add(m.group(1))
        _missing_labels = _goto_targets - _defined_labels
        if _missing_labels:
            for label in sorted(_missing_labels):
                # Find the line that goto's this label, then find the enclosing
                # function's closing brace and insert the label before it.
                inserted = False
                for i in range(len(self.output_lines) - 1, -1, -1):
                    if f'goto {label}' in self.output_lines[i]:
                        for j in range(i, min(i + 200, len(self.output_lines))):
                            if self.output_lines[j].strip() == '}':
                                self.output_lines.insert(j, f'{label}:')
                                inserted = True
                                break
                        if not inserted:
                            for j in range(i, max(i - 200, -1), -1):
                                if self.output_lines[j].strip() == '}':
                                    self.output_lines.insert(j, f'{label}:')
                                    inserted = True
                                    break
                        break
                if not inserted:
                    self.output_lines.append(f'{label}:')

        # internal-ref: Strip conflicting extern declarations for functions that
        # are already defined as static inline in nc_runtime_builtins.h.
        # The codegen emits extern declarations based on call arity, but the
        # header implementations may have different arity (e.g. __array_any
        # takes 1 arg in header but codegen calls it with 2).
        _runtime_funcs = {
            '__array_any', 'string_join', 'string_contains', 'string_lower',
            'string_upper', 'string_trim', 'string_split', 'string_replace',
            'string_starts_with', 'string_ends_with', '__nc_string_equals',
            '__nc_string_length', '__nc_int_to_string', 'noodle_alloc',
            'list', '__array_filter', '__array_map', '__array_reduce',
            'string_find', 'string_substring', 'string_reverse',
            '_post_menu',  # internal-ref: declared in nc_runtime_builtins.h, strip codegen extern
            # internal-ref Cat A+D: Python builtins + NC runtime — implemented in header
            '__abs', '__chr', '__max', '__min', '__pow', '__round',
            '__array_all', '__array_sum', '__nc_string_index_of',
            '_dict', '_bytes', 'print_int', 'print_str', 'print_nl',
            'ndb_db_sort_hybrid',
            # internal-ref Cat B: External library stubs
            'Workbook', 'load_workbook', 'get_column_letter', 'PatternFill',
            'Font', 'Alignment', 'Table', 'TableStyleInfo',
            'Fernet',
            'jsonify', 'make_response', 'redirect', 'render_template',
            'url_for', 'urlparse',
            'check_password_hash', 'generate_password_hash',
            'FormParser', 'dataframe_to_rows',
            # internal-ref Cat D: Python stdlib types
            'Counter', 'Lock', 'Mock', 'Path', 'ThreadPoolExecutor',
            'as_completed', 'iter', 'tuple',
            # internal-ref Cat D extras + utility stubs
            'bytearray', 'defaultdict',
            'create_popup', 'log_func', 'on_success_callback',
            'run_full_population_process', 'is_huawei_file',
            'extract_menu_items', 'extract_submenu_items',
            'get_menus', 'post_menu',
            # internal-ref: double-underscore variants (codegen __ prefix)
            '__extract_menu_items', '__extract_submenu_items',
            '__get_menus', '__post_menu',
        }
        if hasattr(self, 'output_lines'):
            import re as _re_strip
            _strip_re = _re_strip.compile(r'^\s*extern\s+\S+\s+(\w+)\s*\(')
            _new = []
            for line in self.output_lines:
                m = _strip_re.match(line)
                if m and m.group(1) in _runtime_funcs:
                    continue  # strip this extern declaration
                _new.append(line)
            self.output_lines = _new

        # internal-ref Cat2: Fix unbalanced braces — single-pass top-down.
        # When a user function definition starts at depth > 0, it means the
        # previous function didn't close properly. Insert } to fix nesting.
        if hasattr(self, 'output_lines'):
            import re as _re
            depth = 0
            _in_str = False; _in_chr = False; _in_block = False; _esc = False
            fixed = []
            for line in self.output_lines:
                # Check if this line starts a user function definition
                s = line.strip()
                is_user_fn = _re.match(
                    r'^(int64_t|void)\s+\*?\w+\s*\([^)]*\)\s*\{', s
                )
                if is_user_fn and depth > 0:
                    # Previous function didn't close. Insert } to bring depth to 0.
                    fixed.append('} // internal-ref: auto-close leaked brace')
                    depth -= 1

                fixed.append(line)

                # Update brace depth from this line (C-aware, multi-line state)
                i = 0
                while i < len(line):
                    c = line[i]; nx = line[i+1] if i+1 < len(line) else ''
                    if _in_block:
                        if c == '*' and nx == '/': _in_block = False; i += 2; continue
                        i += 1; continue
                    if _in_str:
                        if _esc: _esc = False
                        elif c == '\\': _esc = True
                        elif c == '"': _in_str = False
                        i += 1; continue
                    if _in_chr:
                        if _esc: _esc = False
                        elif c == '\\': _esc = True
                        elif c == "'": _in_chr = False
                        i += 1; continue
                    if c == '/' and nx == '/': break
                    if c == '/' and nx == '*': _in_block = True; i += 2; continue
                    if c == '"': _in_str = True; i += 1; continue
                    if c == "'": _in_chr = True; i += 1; continue
                    if c == '{': depth += 1
                    elif c == '}': depth -= 1
                    i += 1
            self.output_lines = fixed

            # internal-ref Cat2: Fix stranded labels.
            # Some NIR blocks emit labels after the function's closing },
            # causing "use of undeclared label" errors.
            # Strategy: identify each function's scope [start..end], find
            # goto targets without a matching label inside that scope,
            # and inject empty labels before the closing }.
            _goto_re = _re.compile(r'\bgoto\s+(\w+)\s*;')
            _label_re = _re.compile(r'^(\w+):$')
            _fn_re = _re.match  # shorthand

            # 1) Find function boundaries (depth 0 → 1 → 0)
            _fn_ranges = []  # list of (start_idx, end_idx)
            _d = 0; _is = False; _ic = False; _ib = False; _e = False
            _fn_start = None
            for _idx, _line in enumerate(self.output_lines):
                _s = _line.strip()
                _fn_m = _re.match(r'^(int64_t|void)\s+\*?\w+\s*\([^)]*\)\s*\{', _s)
                if _fn_m and _d == 0:
                    _fn_start = _idx
                _od = _d
                _j = 0
                while _j < len(_line):
                    _c = _line[_j]; _nx = _line[_j+1] if _j+1 < len(_line) else ''
                    if _ib:
                        if _c == '*' and _nx == '/': _ib = False; _j += 2; continue
                        _j += 1; continue
                    if _is:
                        if _e: _e = False
                        elif _c == '\\': _e = True
                        elif _c == '"': _is = False
                        _j += 1; continue
                    if _ic:
                        if _e: _e = False
                        elif _c == '\\': _e = True
                        elif _c == "'": _ic = False
                        _j += 1; continue
                    if _c == '/' and _nx == '/': break
                    if _c == '/' and _nx == '*': _ib = True; _j += 2; continue
                    if _c == '"': _is = True; _j += 1; continue
                    if _c == "'": _ic = True; _j += 1; continue
                    if _c == '{': _d += 1
                    elif _c == '}': _d -= 1
                    _j += 1
                if _d == 0 and _od > 0 and _fn_start is not None:
                    _fn_ranges.append((_fn_start, _idx))
                    _fn_start = None

            # 2) For each function, find missing labels and inject them
            _injected = {}  # end_idx -> set of labels to inject before }
            for _fs, _fe in _fn_ranges:
                _flines = self.output_lines[_fs:_fe+1]
                _ftext = '\n'.join(_flines)
                _gotos = set()
                for _m in _goto_re.finditer(_ftext):
                    _gotos.add(_m.group(1))
                _labels = set()
                for _fl in _flines:
                    _lm = _label_re.match(_fl.strip())
                    if _lm:
                        _labels.add(_lm.group(1))
                _missing = _gotos - _labels
                if _missing:
                    _injected[_fe] = _missing

            if _injected:
                _result_lines = []
                for _idx, _line in enumerate(self.output_lines):
                    if _idx in _injected:
                        # Insert missing labels before this closing }
                        for _lbl in sorted(_injected[_idx]):
                            _result_lines.append(f'{_lbl}:')
                    _result_lines.append(_line)
                self.output_lines = _result_lines

        # internal-ref Bug 2: Fix lines with unbalanced parentheses (more '(' than ')').
        # Some complex nested Python expressions aren't fully translated by the
        # NIR converter, leaving truncated C like:
        #   int64_t json_part = string_trim(get(string_split(custom_fields_str,;
        # Detect these (C-aware, skipping strings/chars/comments) and replace the
        # RHS with 0 to make the line valid C.
        #
        # internal-ref FIX (14 okt): the pass was line-by-line, so a VALID multi-line
        # if-condition (nc_runtime_builtins.h pyre VM, e.g. I_EOL) got mangled:
        # line 1 ends with paren-depth > 0 because the condition continues on
        # the next line. New rule set:
        #   [1] line ends with ';' (after comment strip) at depth > 0  -> truly
        #       truncated statement -> mangle (old, proven behaviour)
        #   [2] line does NOT end with ';' and depth > 0 -> legal multi-line
        #       continuation -> accumulate following lines until depth <= 0
        #       (never mangled) or a 64-line cap (then mangle: run-away)
        #   [3] the '=' cut point must skip comparison operators: the old
        #       find('= ') happily cut inside 'pos == n' -> 'if (pos == 0;'.
        #       Only an '=' preceded by a non-operator char is an assignment.
        def _paren_scan(text):
            # C-aware paren depth scan; returns (depth_delta, has_paren, end_idx)
            # where end_idx is the index right after the last code char before
            # a trailing // comment (useful for ';'-detection).
            _depth = 0
            _has_paren = False
            _in_s = False; _in_c = False; _in_bl = False; _esc = False
            _code_end = len(text)
            for _i, _ch in enumerate(text):
                _nx = text[_i+1] if _i+1 < len(text) else ''
                if _in_bl:
                    if _ch == '*' and _nx == '/': _in_bl = False
                    continue
                if _in_s:
                    if _esc: _esc = False
                    elif _ch == '\\': _esc = True
                    elif _ch == '"': _in_s = False
                    continue
                if _in_c:
                    if _esc: _esc = False
                    elif _ch == '\\': _esc = True
                    elif _ch == "'": _in_c = False
                    continue
                if _ch == '/' and _nx == '/':
                    _code_end = _i
                    break  # rest of line is comment
                if _ch == '/' and _nx == '*': _in_bl = True; continue
                if _ch == '"': _in_s = True; continue
                if _ch == "'": _in_c = True; continue
                if _ch == '(': _depth += 1; _has_paren = True
                elif _ch == ')': _depth -= 1
            return _depth, _has_paren, _code_end

        _NOO1343_CAP = 64  # max continuation lines before calling it run-away
        _ub_paren_lines = set()  # indices to fix
        _idx = 0
        _n_lines = len(self.output_lines)
        while _idx < _n_lines:
            _line = self.output_lines[_idx]
            _s = _line.strip()
            if not _s or _s.startswith('//') or '= ' not in _s:
                _idx += 1
                continue
            _depth, _has_paren, _code_end = _paren_scan(_line)
            if not (_has_paren and _depth > 0):
                _idx += 1
                continue
            # Depth still positive at end-of-line. Two cases:
            _code = _line[:_code_end].rstrip()
            if _code.endswith(';'):
                # [1] statement closed with ';' but parens unbalanced:
                # genuinely truncated expression -> mangle this line only.
                _ub_paren_lines.add(_idx)
                _idx += 1
            else:
                # [2] multi-line continuation candidate: accumulate until the
                # parens balance (legal C, do NOT mangle) or the cap is hit.
                _j = _idx + 1
                _acc_depth = _depth
                _balanced = False
                while _j < _n_lines and (_j - _idx) <= _NOO1343_CAP:
                    _d2, _hp2, _ce2 = _paren_scan(self.output_lines[_j])
                    _acc_depth += _d2
                    if _acc_depth <= 0:
                        _balanced = True
                        break
                    _code2 = self.output_lines[_j][:_ce2].rstrip()
                    if _code2.endswith(';') and _acc_depth > 0:
                        # A ';' at still-positive depth inside the continuation
                        # means the original statement was truncated mid-expr
                        # (e.g. split call) — mangle the ORIGINAL line.
                        break
                    _j += 1
                if _balanced:
                    _idx = _j + 1  # skip past the balanced block, untouched
                else:
                    _ub_paren_lines.add(_idx)
                    _idx += 1
        if _ub_paren_lines:
            _result = []
            for _idx, _line in enumerate(self.output_lines):
                if _idx in _ub_paren_lines:
                    # Replace RHS after the assignment '=' with 0.
                    # internal-ref [3]: an '=' directly preceded by an operator
                    # char is a comparison (==, <=, >=, !=) — never a cut
                    # point. Fall back to the old naive find if none matches.
                    _op_chars = set('=<>,!+-*/%&|^~?:')
                    _eq = -1
                    for _i in range(len(_line) - 1):
                        if _line[_i] == '=' and _line[_i+1] == ' ':
                            if _i == 0 or _line[_i-1] not in _op_chars:
                                _eq = _i
                                break
                    if _eq < 0:
                        _eq = _line.find('= ')  # old behaviour as fallback
                    if _eq >= 0:
                        _indent = _line[:_eq + 2]
                        _line = f'{_indent}0; // internal-ref: unbalanced expr'
                _result.append(_line)
            self.output_lines = _result

        # internal-ref Bug 3: Strip stranded labels after the last function closing brace.
        # These labels are goto targets from inside the last function but the codegen
        # places them after the '}' instead of before it.
        import re as _re_labels
        if self.output_lines:
            # Find the last '}' at column 0 (function close)
            _last_close = -1
            for _i in range(len(self.output_lines) - 1, -1, -1):
                if self.output_lines[_i].strip() == '}':
                    _last_close = _i
                    break
            if _last_close >= 0 and _last_close < len(self.output_lines) - 1:
                # Everything after _last_close should be empty or comments
                _trailing = self.output_lines[_last_close + 1:]
                _filtered = [l for l in _trailing if l.strip() and not l.strip().startswith('//')]
                if _filtered:
                    # Check if trailing lines are just labels
                    _all_labels = all(
                        _re_labels.match(r'^\w+:$', l.strip()) or l.strip().startswith('//')
                        for l in _trailing
                    )
                    if _all_labels:
                        self.output_lines = self.output_lines[:_last_close + 1]

        # internal-ref Bug 1: Predeclare t_NNN temporaries per function.
        # The codegen emits instructions in basic-block order, not declaration
        # order, so a t_NNN may be used before its 'int64_t t_NNN = expr;' line.
        # Fix: for each function scope, find all 'int64_t t_NNN = ...;' decls,
        # inject 'int64_t t_NNN = 0;' predeclarations right after the opening '{',
        # and strip 'int64_t ' from the original lines so they become assignments.
        # POINTER-FIX: also detect 'int64_t* t_NNN = ...' and predeclare as pointer.
        import re as _re_t
        _t_decl_re = _re_t.compile(r'^(\s*)int64_t\s+(t_\d+)\s*=\s*')
        _t_ptr_decl_re = _re_t.compile(r'^(\s*)int64_t\*\s+(t_\d+)\s*=\s*')
        # Reuse _fn_ranges computed above (list of (start_idx, end_idx))
        if _fn_ranges:
            # Collect per-function: which t_NNN vars are declared, and the
            # insertion point (the line after the opening '{').
            _fn_tvars = {}  # fs -> [t_var_names]
            _fn_ptr_tvars = {}  # fs -> set of t_var_names that are pointers
            _fn_open_idx = {}  # fs -> idx of opening brace line
            for _fs, _fe in _fn_ranges:
                _tvars = []
                _ptr_tvars = set()
                for _j in range(_fs, _fe + 1):
                    _m = _t_decl_re.match(self.output_lines[_j])
                    if _m:
                        _tvars.append(_m.group(2))
                    _mp = _t_ptr_decl_re.match(self.output_lines[_j])
                    if _mp:
                        _tvars.append(_mp.group(2))
                        _ptr_tvars.add(_mp.group(2))
                if _tvars:
                    _fn_tvars[_fs] = _tvars
                    _fn_ptr_tvars[_fs] = _ptr_tvars
                    # Find the opening brace — it's on the function def line or the next line
                    _open = _fs
                    for _j in range(_fs, min(_fs + 3, _fe + 1)):
                        if '{' in self.output_lines[_j]:
                            _open = _j
                            break
                    _fn_open_idx[_fs] = _open
            if _fn_tvars:
                # Build set of all tvars across all functions (for stripping)
                _all_tvars = set()
                for _tvs in _fn_tvars.values():
                    _all_tvars.update(_tvs)
                # Build new output with predeclarations inserted and int64_t stripped
                _result = []
                _inserted_for = set()
                for _idx, _line in enumerate(self.output_lines):
                    # Check if we need to insert predeclarations before this line
                    for _fs, _open in _fn_open_idx.items():
                        if _idx == _open + 1 and _fs in _fn_tvars and _fs not in _inserted_for:
                            _tvars = _fn_tvars[_fs]
                            _ptr_tvars = _fn_ptr_tvars.get(_fs, set())
                            for _tv in sorted(set(_tvars)):
                                if _tv in _ptr_tvars:
                                    _result.append(f'    int64_t* {_tv} = 0;  // internal-ref: pre-declared pointer temporary')
                                else:
                                    _result.append(f'    int64_t {_tv} = 0;  // internal-ref: pre-declared temporary')
                            _inserted_for.add(_fs)
                            break
                    # Strip 'int64_t ' and 'int64_t* ' from t_NNN declaration lines so
                    # they become plain assignments (the var is now pre-declared above).
                    _m = _t_decl_re.match(_line)
                    if _m and _m.group(2) in _all_tvars:
                        _indent = _m.group(1)
                        _rest = _line[_m.end():]  # everything after 'int64_t t_NNN = '
                        _line = f'{_indent}{_m.group(2)} = {_rest}'
                    _mp = _t_ptr_decl_re.match(_line)
                    if _mp and _mp.group(2) in _all_tvars:
                        _indent = _mp.group(1)
                        _rest = _line[_mp.end():]  # everything after 'int64_t* t_NNN = '
                        _line = f'{_indent}{_mp.group(2)} = {_rest}'
                    _result.append(_line)
                self.output_lines = _result

        # internal-ref: Make known duplicate functions static (file-local).
        # ONLY applied when generating for separate compilation (multi-file linking).
        # When compiling a single file (-fsyntax-only), skip this to avoid
        # "static follows non-static" conflicts with extern declarations.
        if getattr(self, '_separate_compilation', False):
            import re as _re_static
            # internal-ref: ALL locally-defined functions become static in separate compilation.
            # This eliminates ALL duplicate symbols. Cross-file calls work via extern decls
            # that the codegen already emits for undefined functions.
            _local_funcs = set(_defined) if '_defined' in dir() else set()
            # Always-static set (codegen internal funcs that may not be in _defined)
            _always_static = {'_noodle_main', '___user_main',
                             '_nc_init_globals', '_nc_argc', '_nc_argv'}
            _func_def_re = _re_static.compile(r'^(int64_t|void|double|int32_t|float)\s+([a-zA-Z_]\w*)\s*\(')
            # internal-ref Cat C: also make _g_* global vars static (duplicated in every file)
            _global_var_re = _re_static.compile(r'^(int64_t)\s+(_g_\w+)\s*=')
            # Pre-scan: collect ALL function names that have a definition (body) in this file
            _defined_here = set()
            for _line in self.output_lines:
                _s = _line.strip()
                if _s.startswith('static') or _s.startswith('//'):
                    continue
                _m = _func_def_re.match(_s)
                if _m and '{' in _line:
                    _defined_here.add(_m.group(2))
            _local_funcs = _defined_here | (_local_funcs if '_local_funcs' in dir() else set())
            _new_lines = []
            for _line in self.output_lines:
                stripped = _line.strip()
                if stripped.startswith('//') or stripped.startswith('#') or stripped.startswith('static'):
                    _new_lines.append(_line)
                    continue
                # internal-ref Cat C: make _g_* global vars static (duplicated in every file)
                mvar = _global_var_re.match(stripped)
                if mvar:
                    _new_lines.append('static ' + stripped)
                    continue
                # internal-ref: strip extern forward declarations for local functions
                # (they will be defined as static later in this file).
                # KEEP externs for truly external functions (not defined in this file).
                if stripped.startswith('extern'):
                    _em = _re_static.match(r'^extern\s+\S+\s+([a-zA-Z_]\w*)\s*\(', stripped)
                    if _em:
                        _efname = _em.group(1)
                        # Strip extern only for locally-defined functions (they'll be static)
                        if _efname in _local_funcs or '__lambda_' in _efname:
                            continue
                    _new_lines.append(_line)
                    continue
                # internal-ref: make ALL local function definitions static
                m = _func_def_re.match(stripped)
                if m and '{' in _line:
                    fname = m.group(2)
                    # Only make LOCAL function definitions static (in NIR or codegen-internal)
                    if fname in _local_funcs or '__lambda_' in fname or fname in _always_static:
                        if not fname.startswith('nc_export__'):
                            _new_lines.append('static ' + stripped)
                            continue
                # Also make forward declarations of local funcs static
                _is_fwd = (stripped.endswith(';') and '{' not in stripped
                           and '(' in stripped and ')' in stripped
                           and _re_static.match(r'^(int64_t|void|double|int32_t|float|char|int)\s+', stripped))
                if _is_fwd:
                    _fm = _re_static.match(r'^(?:int64_t|void|double|int32_t|float|char|int)\s+([a-zA-Z_]\w*)\s*\(', stripped)
                    # Only make LOCAL forward declarations static (must match the definition's static-ness)
                    if _fm and (_fm.group(1) in _local_funcs or '__lambda_' in _fm.group(1) or _fm.group(1) in _always_static):
                        _new_lines.append('static ' + stripped)
                        continue
                _new_lines.append(_line)
            self.output_lines = _new_lines

            # internal-ref: Emit a unique global entry point per file.
            # All local functions are static, so the .o has 0 exports.
            # This wrapper is the single global symbol that ctypes/dlopen can find.
            # Name: nc_export__<filename> — guaranteed unique per compilation unit.
            if filename:
                import re as _re_export
                _safe_name = _re_export.sub(r'[^a-zA-Z0-9_]', '_', filename)
                _safe_name = _re_export.sub(r'_+', '_', _safe_name).strip('_')
                if _safe_name and _safe_name[0].isdigit():
                    _safe_name = '_' + _safe_name
                # Only emit wrapper if _noodle_main is actually defined in this file
                _has_main = any('_noodle_main' in line and '{' in line
                                for line in self.output_lines)
                # Check if _nc_init_globals is defined in this file
                _has_init = any('_nc_init_globals' in line and '{' in line
                                for line in self.output_lines)
                if _safe_name and _has_main:
                    _init_call = '    _nc_init_globals();\n' if _has_init else ''
                    _export_line = (
                        '\n// internal-ref: Global entry point (file-local main is static)\n'
                        'int64_t nc_export__%s(void) {\n'
                        '%s'
                        '    return _noodle_main();\n'
                        '}\n' % (_safe_name, _init_call)
                    )
                    self.output_lines.append(_export_line)

        # CRITICAL: Ensure noodle_alloc is declared as int64_t (64-bit return).
        # Without this, C compiler assumes implicit int (32-bit), truncating heap pointers!
        # Must be placed BEFORE the first function definition that uses it.
        _alloc_decl = 'extern int64_t noodle_alloc(int64_t);'
        _has_alloc_extern = any(l.strip() == _alloc_decl for l in self.output_lines)
        
        # Find the first function definition (a line starting with a return type, containing ( and {)
        _first_func_idx = None
        for i, l in enumerate(self.output_lines):
            stripped = l.strip()
            if (stripped.startswith('int64_t ') or stripped.startswith('void ') or 
                stripped.startswith('static ')) and '(' in l and '{' in l and not ';' in l:
                _first_func_idx = i
                break
        
        if not _has_alloc_extern:
            # Insert before the first function definition
            if _first_func_idx is None:
                _first_func_idx = len(self.output_lines)
            self.output_lines.insert(_first_func_idx, _alloc_decl)
        else:
            # Declaration exists but might be AFTER first use — move it up
            _alloc_idx = None
            for i, l in enumerate(self.output_lines):
                if l.strip() == _alloc_decl:
                    _alloc_idx = i
                    break
            if _alloc_idx is not None and _first_func_idx is not None and _alloc_idx > _first_func_idx:
                # Remove from current position, insert before first function
                self.output_lines.pop(_alloc_idx)
                self.output_lines.insert(_first_func_idx, _alloc_decl)

        # internal-ref: symbol-conflict post-pass (late, ná álle emit-sites).
        # Een module die zelf een fn definieert die naar een runtime-naam
        # rendert (RENAME_MAP 'free'->'noodle_free', 'alloc'->'noodle_alloc',
        # USER-fn '_nc_init_globals', 'list', 're_match', 'nc_exit_impl', ...)
        # mag géén generieke runtime-extern meer hebben — C zegt conflicting
        # types. Definitie dient zelf als declaratie; call-sites zien haar
        # via de fwd-decls pass die alle module-fns dekt.
        # internal-ref p5: exacte naamset uit het NIR — tekst-scans matchen de
        # eigen __nc_*-header-stubs (false positives).
        _defined = set()
        # internal-ref p9: namen uit de geëmitte code zelf — overload-mangling en
        # RENAME_MAP zitten dan al in de naam (extern heeft dezelfde mapping).
        _hdr_re = re.compile(r'^(?!extern\b|static inline\b|//)[\w\s\*]+?(\w+)\s*\([^;{]*\)\s*\{$')
        for _l in self.output_lines:
            _m = _hdr_re.match(_l.rstrip())
            if _m and _m.group(1) not in ('if', 'while', 'for', 'switch', 'else'):
                _defined.add(_m.group(1))
        # internal-ref p7: legacy `func`-syntax defs zitten niet in module.functions
        # — text-scan op definitie-headers (geen extern/static-inline starts).
        _legacy_def_re = re.compile(r'^(?!extern\b|static inline\b|//)[\w\s\*]+?(\w+)\s*\([^;{]*\)\s*\{$')
        for _l in self.output_lines:
            _m = _legacy_def_re.match(_l.rstrip())
            if _m and _m.group(1) not in ('if', 'while', 'for', 'switch', 'else'):
                _defined.add(_m.group(1))
        # _nc_init_globals is een synthetische constructor (geen NIR-fn):
        # toevoegen wanneer de output hem definieert (extern-botsing anders).
        for _l in self.output_lines:
            if '_nc_init_globals(void) {' in _l:
                _defined.add('_nc_init_globals')
                break
        # internal-ref p10: static-inline stub-namen zijn al gedeclareerd —
        # fnptr-cast-externs met die naam (typeconflict) ook onderdrukken.
        # internal-ref: preprocessor-branch-aware — stubs in een NIET-gekozen
        # #else-tak (bv. NC_NO_NDB_BRIDGE-guard) zijn géén actieve decls;
        # ze mogen de bridge-externs niet suppressen (anders implicit-decl).
        _stub_names = set()
        _si_re = re.compile(r'^static inline [\w\s\*]+?(\w+)\s*\(')
        # internal-ref: preprocessor-aware scannen. Alleen de bekende NC_NO_NDB_
        # BRIDGE-guard wordt branch-gevolgd; overige #if-vormen onaangetast.
        # _skip_stack: per open #ifndef/#ifdef of de tak gekozen is.
        _skip_stack = []
        for _l in self.output_lines:
            _t = _l.strip()
            if _t.startswith('#'):
                if _t.startswith('#ifndef NC_NO_NDB_BRIDGE'):
                    _skip_stack.append(False)   # dan-tak actief
                elif _t.startswith('#ifdef NC_NO_NDB_BRIDGE'):
                    _skip_stack.append(True)    # dan-tak inactief
                elif _t.startswith('#else'):
                    if _skip_stack:
                        _skip_stack[-1] = not _skip_stack[-1]
                elif _t.startswith('#endif'):
                    if _skip_stack:
                        _skip_stack.pop()
                continue
            if any(_skip_stack):
                continue  # binnen een niet-gekozen tak: niet scannen
            _m = _si_re.match(_l)
            if _m:
                _stub_names.add(_m.group(1))
        # p11: extern-suppressie mag stub-namen dekken (typeconflict met
        # fnptr-cast-externs), maar stub-DELETIE alleen bij module-definitie.
        _suppress_extern = _defined | _stub_names
        if _suppress_extern:
            _drop_re = re.compile(r'^extern\s+[\w\s\*]+?(\w+)\s*\(')
            _stub_re = re.compile(r'^static inline [\w\s\*]+?(\w+)\s*\(')
            _out = []
            _i = 0
            _n = len(self.output_lines)
            while _i < _n:
                _l = self.output_lines[_i]
                _m = _drop_re.match(_l)
                if _m and _m.group(1) in _suppress_extern:
                    # NOO-3455: als de module de fn ZELF definieert, laat hier een
                    # duplicaat van de module-fwd-decl staan i.p.v. alleen een
                    # comment. nc_runtime_builtins.h-stubs (hoog in het bestand)
                    # roepen zulke fns aan VÓÓR de fwd-decls-pass — zonder deze
                    # decl: implicit declaration (json/pickle array_push).
                    _nm = _m.group(1)
                    _fwd_line = None
                    if _nm in _defined:
                        _fwd_re = re.compile(
                            r'^(?!extern\b|static inline\b|//|\s)[\w\s\*]*?' + re.escape(_nm) +
                            r'\s*\([^;{]*\);\s*$')
                        for _fl in self.output_lines:
                            if _fwd_re.match(_fl.rstrip()):
                                _fwd_line = _fl.rstrip()
                                break
                    if _fwd_line:
                        _out.append('// internal-ref: extern suppressed (module defines ' + _nm +
                                    ') — fwd-decl duplicaat voor builtins.h-stubs')
                        _out.append(_fwd_line)
                    else:
                        _out.append(f'// internal-ref: extern suppressed (module defines {_nm})')
                    _i += 1
                    continue
                _ms = _stub_re.match(_l)
                if _ms and _ms.group(1) in _defined:
                    # Heel stub-blok weg (multi-line): tot sluitende '}' op
                    # eigen regel, of één-regelige stub die op '}' eindigt.
                    # internal-ref (F4): niet stoppen bij de EERSTE '}'-regel —
                    # stubs met geneste blokken (nc_pow_impl: while-lus met
                    # eigen '}') lieten anders een wees-'return' + '}' na
                    # (compile-fout "expected identifier before 'return'",
                    # gevonden op Linux met use "math_ext.nc"). Brace-balans
                    # telt het echte einde van het blok.
                    _out.append(f'// internal-ref: static inline stub suppressed (module defines {_ms.group(1)})')
                    if _l.rstrip().endswith('}'):
                        _i += 1
                    else:
                        _depth = _l.count('{') - _l.count('}')
                        _i += 1
                        while _i < _n:
                            _depth += (self.output_lines[_i].count('{')
                                       - self.output_lines[_i].count('}'))
                            if _depth == 0:
                                break
                            _i += 1
                        _i += 1  # sluitende '}' ook opeten
                    # internal-ref (F5): guarded alias-tak (internal-ref-patroon:
                    # '#ifndef __linux__' + alias-fn die de gesuppressede
                    # naam aanroept + '#endif') blijft anders verwijzen naar
                    # de net verwijderde definitie -> implicit-decl op
                    # non-linux. Tak valt helemaal weg ALS hij precies één
                    # static-inline alias bevat die de naam aanroept.
                    _j = _i
                    _guard = self.output_lines[_j].strip() if _j < _n else ''
                    if _guard.startswith(('#ifndef', '#ifdef')):
                        _k = _j + 1
                        _nest = 1
                        _guard_lines = []
                        while _k < _n:
                            _t2 = self.output_lines[_k].strip()
                            if _t2.startswith(('#ifndef', '#ifdef')):
                                _nest += 1
                            elif _t2.startswith('#endif'):
                                _nest -= 1
                                if _nest == 0:
                                    break
                            _guard_lines.append(_t2)
                            _k += 1
                        _si_cnt = sum(1 for _g in _guard_lines
                                      if _si_re.match(_g))
                        if (_nest == 0 and _guard_lines
                                and _si_cnt == 1
                                and any(_ms.group(1) in _g
                                        for _g in _guard_lines)
                                and not any(_g.startswith('extern')
                                            for _g in _guard_lines)):
                            _i = _k + 1  # door de #endif heen
                    continue
                _out.append(_l)
                _i += 1
            self.output_lines = _out

        return '\n'.join(self.output_lines)

    # -----------------------------------------------------------------------
    # Helpers
    # -----------------------------------------------------------------------

    def _overload_fname(self, func) -> str:
        """Get the mangled C name for a function definition, type-aware for overloads."""
        if func.name in self._overload_names:
            nparams = len(func.parameters)
            type_sig_parts = []
            for p in func.parameters:
                ptype = str(getattr(p, 'type', 'i64'))
                if 'i8*' in ptype or 'i8 *' in ptype or 'PTR' in ptype.upper():
                    type_sig_parts.append('s')
                elif 'f64' in ptype or 'double' in ptype or 'F64' in ptype:
                    type_sig_parts.append('d')
                elif 'bool' in ptype.lower():
                    type_sig_parts.append('b')
                elif '*' in ptype or 'PTR' in ptype.upper():
                    type_sig_parts.append('p')
                else:
                    type_sig_parts.append('i')
            type_sig = ''.join(type_sig_parts)
            key3 = (func.name, nparams, type_sig)
            return self._overload_mangle.get(key3, c_safe_name(f'{func.name}__{nparams}'))
        return self._func_name(func.name, is_definition=True, nparams=len(func.parameters))

    def _emit(self, line: str):
        self.output_lines.append(line)

    def _func_name(self, name: str, is_definition: bool = False, nparams: int = None) -> str:
        """Convert function name to C-safe name.
        
        OVERLOAD: if this function name has multiple definitions with different
        param counts, append __N suffix for disambiguation.
        """
        if name == 'main':
            return '_noodle_main'
        # C stdlib conflicts: ALWAYS rename
        if name in RENAME_MAP:
            return RENAME_MAP[name]
        # Runtime remaps: ONLY on calls, not definitions
        if not is_definition and name in RUNTIME_RENAME_MAP:
            return RUNTIME_RENAME_MAP[name]
        # OVERLOAD: mangle overloaded functions by param count
        if name in self._overload_names and nparams is not None:
            key = (name, nparams)
            if key in self._overload_mangle:
                return self._overload_mangle[key]
        return c_safe_name(name)

    def _bb_label(self, label: str) -> str:
        """Make block label C-safe."""
        return c_safe_name(f'bb_{label}')

    def _local_var(self, name: str) -> str:
        """Get C-safe name for a local variable, applying var_rename if needed.
        Also resolves global const names to their _g_ prefixed versions."""
        safe = c_safe_name(name)
        # SELFHOST-044: resolve global const names
        if safe in self.global_var_names:
            return safe
        gsafe = f'_g_{safe}'
        if gsafe in self.global_var_names:
            return gsafe
        if hasattr(self, '_var_rename') and safe in self._var_rename:
            return self._var_rename[safe]
        return safe

    def _new_temp(self) -> str:
        self.var_counter += 1
        return f'_t{self.var_counter}'

    def _new_gep(self) -> str:
        self.gep_counter += 1
        return f'_gep{self.gep_counter}'

    def _new_load(self) -> str:
        self.load_counter += 1
        return f'_ld{self.load_counter}'

    def _get_string_const(self, s: str) -> str:
        """Get C variable name for a string constant."""
        if s not in self.string_constants:
            self.string_counter += 1
            self.string_constants[s] = f'_str_{self.string_counter}'
        return self.string_constants[s]

    def _is_void_func(self, func: Function) -> bool:
        """Check if function returns void."""
        if func.return_type is None:
            return True
        if isinstance(func.return_type, PrimitiveTypeNode):
            return func.return_type.primitive == PrimitiveType.VOID
        return False

    # -----------------------------------------------------------------------
    # Runtime declarations
    # -----------------------------------------------------------------------

    def _emit_runtime_declarations(self, module: NIRModule):
        """Emit forward declarations for all runtime functions."""
        declared = set()
        # Skip functions already defined as wrappers in the header.
        # NOTE: RUNTIME_RENAME_MAP values are external runtime functions,
        # NOT inline wrappers — they must NOT be skipped.
        skip = set(RENAME_MAP.values())
        # internal-ref fix: don't skip noodle_alloc and nc_strlen — they need extern declarations
        # because the static inline was removed from nc_runtime_builtins.h
        skip.discard('noodle_alloc')
        skip.discard('nc_strlen')

        # BENCH-FIX: skip functions now defined as static inline in the header
        skip |= {'get', 'set', 'mem_write', 'mem_read', 'len', '__len__', 'nc_strcat', 'get8', 'set8',
                 'vec_add', 'vec_mul', 'vec_scale', 'vec_dot', 'vec_sum'}

        # internal-ref fix: force-emit noodle_alloc and nc_strlen declarations.
        # noodle_alloc: static inline removed from header (conflicted with memory.nc)
        # nc_strlen: strlen rename target, not emitted because string.nc defines strlen
        #            locally, but in separate compilation the definition is absent.
        _noo26_force_externs = {
            'noodle_alloc': ('int64_t', ['int64_t']),
            'nc_strlen': ('int64_t', ['int64_t']),
        }        
        for _fn, (_ret, _params) in _noo26_force_externs.items():
            if _fn not in declared:
                _c_params = ', '.join(_params) if _params else 'void'
                self._emit(f'extern int64_t {_fn}({_c_params});')
                self.declared_externs.add(_fn)
                declared.add(_fn)

        # internal-ref mixed-mode: functies uit dezelfde module die een andere
        # backend draaien (bv. LLVM) hebben hier geen body, maar de
        # call-sites verwijzen ze als gewone user-func — declareer extern
        # met de JUISTE arity (uit het originele NIR, niet de rename-map).
        for _fn, _nparams in sorted(getattr(
                self, '_cross_backend_funcs', {}).items()):
            if _fn in declared or _fn == 'main':
                continue
            _fname = c_safe_name(RENAME_MAP.get(_fn, _fn))
            if _fname in declared:
                continue
            _c_params = ', '.join(['int64_t'] * _nparams) if _nparams else 'void'
            self._emit(f'extern int64_t {_fname}({_c_params});  // cross-backend (internal-ref)')
            self.declared_externs.add(_fname)
            self._int64_param_externs.add(_fname)
            self.func_decls[_fname] = 'int64_t'
            declared.add(_fname)

        # Standard runtime (skip if locally defined AND not in RUNTIME_RENAME_MAP)
        for name, (ret_type, params) in STANDARD_RUNTIME.items():
            # Skip functions already declared via explicit extern in preamble
            if name in ('_nc_fop', '_nc_fcmp_i'):
                continue
            # Tensor/runtime-renamed functions: always emit as extern (skip stdlib body)
            if name in self._defined_func_names and name not in RUNTIME_RENAME_MAP:
                continue
            # Skip __builtin_* declarations — clang/gcc provide these natively
            # with their own signatures. Declaring them with int64_t params
            # causes "conflicting types" compile errors.
            if name.startswith('__builtin_'):
                continue
            # internal-ref: nc_bi_* = onze static-inline runtime (nc_runtime_builtins.h);
            # geen extern-decl emitteren (anders static/non-static clash).
            if name.startswith('nc_bi_'):
                continue
            c_name = RUNTIME_RENAME_MAP.get(name, RENAME_MAP.get(name, name))
            if c_name in declared or c_name in skip:
                continue
            declared.add(c_name)
            self.declared_externs.add(c_name)
            c_ret = 'void' if ret_type == 'void' else 'int64_t'
            c_params = ', '.join(params) if params else 'void'
            self._emit(f'extern {c_ret} {c_safe_name(c_name)}({c_params});')

        # Module extern functions (skip if locally defined)
        for ext in module.extern_functions:
            ename = ext.get('name', '')
            if not ename or ename in declared or ename in self._defined_func_names:
                continue
            declared.add(ename)
            self.declared_externs.add(ename)
            self._int64_param_externs.add(ename)
            self._int64_param_externs.add(c_safe_name(RENAME_MAP.get(ename, ename)))
            c_name = RENAME_MAP.get(ename, ename)
            ret = ext.get('return_type', 'int64_t')
            c_ret = 'void' if ret == 'void' else 'int64_t'
            params = ext.get('params', [])
            c_params = ', '.join('int64_t' for _ in params) if params else 'void'
            # Variadic extern functions (NC extern fn with ... parameter)
            variadic_externs = {'format', 'eprintln', 'println', 'printf', 'fprintf', 'sprintf', 'snprintf', 'scanf'}
            # internal-ref (internal-ref): elke extern-fn mét is_variadic-vlag is
            # variadic, niet alleen de bekende namen (fmt-aliassen e.d.).
            if (ename in variadic_externs or ext.get('is_variadic')) and params:
                c_params += ', ...'
            self._emit(f'extern {c_ret} {c_safe_name(c_name)}({c_params});')
            # Bug #5 fix: register in func_decls so call-site uses direct call, not fnptr cast
            self.func_decls[ename] = c_ret

    # -----------------------------------------------------------------------
    # Global variables
    # -----------------------------------------------------------------------

    def _emit_global_var(self, name: str, info):
        """Emit a global variable declaration."""
        # Apply renames for C conflicts
        if name in RENAME_MAP:
            safe = RENAME_MAP[name]
        else:
            safe = c_safe_name(name)
        # Prefix with _g_ to avoid function/var name collisions
        safe = f'_g_{safe}'
        self.global_var_names.add(safe)
        if isinstance(info, tuple):
            init_val = info[1] if len(info) > 1 else 0
        else:
            init_val = 0

        # Check if this is an array initializer
        if isinstance(init_val, tuple) and len(init_val) == 2 and init_val[0] == 'array':
            # Array global: declare as 0 (NULL), initialize in _nc_init_globals
            self._emit(f'int64_t {safe} = 0;')
            # Store for init function generation
            if not hasattr(self, '_global_array_inits'):
                self._global_array_inits = []
            self._global_array_inits.append((safe, init_val[1]))
            return

        if isinstance(init_val, bool):
            init_val = 1 if init_val else 0
        elif isinstance(init_val, str):
            init_val = f'(int64_t)(uintptr_t)"{c_escape_string(init_val)}"'
        self._emit(f'int64_t {safe} = {init_val};')

    # -----------------------------------------------------------------------
    # Operand resolution
    # -----------------------------------------------------------------------

    def _resolve_operand(self, op, statements: List[str]) -> str:
        """Resolve a NIR operand to a C expression string."""
        if op is None:
            return '0'

        if isinstance(op, Literal):
            return self._resolve_literal(op, statements)

        if isinstance(op, Register):
            return self._resolve_register(op, statements)

        if isinstance(op, GlobalSymbol):
            return self._resolve_global(op, statements)

        if isinstance(op, MemoryRef):
            return self._resolve_memory_ref(op, statements)

        if isinstance(op, CastExpr):
            return self._resolve_operand(op.expr, statements)

        if isinstance(op, CallInst):
            # Inline the call and return the dest register name
            # Use a unique temp if dest name conflicts with parent instruction dest
            call_stmts = self._gen_call(op)
            statements.extend(call_stmts)
            if op.dest:
                dest_name = c_safe_name(op.dest.name)
                # If the call stmt already declared this var, return it directly.
                # The caller should not re-declare it.
                return dest_name
            return '0'

        if isinstance(op, GEPInst):
            # Inline the GEP and return the dest register name.
            # This happens when a GEPInst is nested as a StoreInst value
            # (e.g., p = p + 1 generates store [p], gep i8, p, 1).
            gep_stmts = self._gen_gep(op)
            statements.extend(gep_stmts)
            if op.dest:
                dest_name = c_safe_name(op.dest.name)
                return dest_name
            return '0'

        if isinstance(op, ICmpInst):
            # Inline a nested ICmpInst (e.g., !(a > b) becomes (a > b) == 0)
            icmp_stmts = self._gen_icmp(op)
            statements.extend(icmp_stmts)
            if op.dest:
                dest_name = c_safe_name(op.dest.name)
                return dest_name
            return '0'

        if isinstance(op, ArithmeticInst):
            # Inline nested arithmetic (e.g., array index in comparison)
            arith_stmts = self._gen_arithmetic(op)
            statements.extend(arith_stmts)
            if op.dest:
                dest_name = c_safe_name(op.dest.name)
                return dest_name
            return '0'

        return '0'

    def _resolve_literal(self, lit: Literal, statements: List[str]) -> str:
        """Resolve a literal value to C expression."""
        val = lit.value
        if val is None:
            return '0'
        if isinstance(val, bool):
            return '1' if val else '0'
        if isinstance(val, str):
            var = self._get_string_const(val)
            return f'(int64_t)(uintptr_t){var}'
        if isinstance(val, float):
            # In flat_i64, floats are stored as int64_t bit pattern.
            # (int64_t)(double)0.7 = C truncation = 0. WRONG.
            # Must store the actual IEEE 754 bit pattern.
            import struct
            bits = struct.unpack('Q', struct.pack('d', val))[0]
            return f'(int64_t){bits}ULL  /* {val} */'
        # internal-ref DEFECT 1: bare decimal int literals are C `int` (32-bit).
        # In flat_i64 arithmetic like `t_4 = 65536 * 65536;` both operands
        # evaluate as int -> silent int32 overflow (wrap to 0) BEFORE the
        # int64_t assignment. NC integers are i64 semantics: suffix every
        # int literal with LL so it participates in 64-bit arithmetic from
        # the start, independent of operand magnitudes.
        return f'{int(val)}LL  /* internal-ref: i64 literal */'

    def _resolve_register(self, reg: Register, statements: List[str]) -> str:
        """Resolve a register to C expression using var_types.
        
        For ptr vars, returns the raw pointer name (no deref).
        Caller (_gen_load/_gen_store/_gen_gep) handles deref based on context.
        For val vars, returns the variable name directly.
        """
        name = reg.name
        safe = c_safe_name(name)

        # Global variable
        if safe in self.global_var_names:
            return safe
        gsafe = f'_g_{safe}'
        if gsafe in self.global_var_names:
            return gsafe

        resolved = self._local_var(name) if safe in getattr(self, '_var_rename', {}) else safe

        # If the resolved name is not a known local/global/parameter, it might be a
        # type name (e.g. 'Array' in Array.isArray(obj)) or undefined identifier.
        # In that case, emit it as a boxed string constant so C compiles.
        if resolved == safe and safe not in self.global_var_names:
            # Check if it's a known declared name (parameter, local, etc.)
            if safe not in self._declared_locals and safe not in getattr(self, '_declared_as_ptr', set()):
                # Looks like a type name — emit as boxed string
                var = self._get_string_const(name)
                return f'(int64_t)(uintptr_t){var}'

        # Return the variable name — ptr or val, no auto-deref
        # The caller decides whether to dereference based on context
        return resolved

    # Fase E: Map NIR type → C pointer type for alloc() results
    NIR_TO_C_TYPE = {
        PrimitiveType.I64: 'int64_t',
        PrimitiveType.I32: 'int32_t',
        PrimitiveType.I16: 'int16_t',
        PrimitiveType.I8: 'int8_t',
        PrimitiveType.F64: 'double',
        PrimitiveType.F32: 'float',
        PrimitiveType.F16: 'float16_t',
        PrimitiveType.BOOL: 'bool',
    }

    def _nir_type_to_c_ptr(self, nir_type) -> str:
        """Map a NIR PointerType to C pointer type for alloc() results.
        
        e.g. PointerType(F64) → 'double*'
             PointerType(I32) → 'int32_t*'
             None / unknown → 'int64_t*' (default)
        """
        if nir_type is None:
            return 'int64_t*'
        if isinstance(nir_type, PointerType):
            pointee = nir_type.pointee_type
            if isinstance(pointee, PrimitiveTypeNode):
                c_type = self.NIR_TO_C_TYPE.get(pointee.primitive, 'int64_t')
                return f'{c_type}*'
        return 'int64_t*'

    def _nir_type_to_c_elem(self, nir_type) -> str:
        """Map a NIR PointerType to its C element type (without *).

        e.g. PointerType(F64) → 'double'
             PointerType(I32) → 'int32_t'
             None / unknown → 'int64_t' (default)
        """
        if nir_type is None:
            return 'int64_t'
        if isinstance(nir_type, PointerType):
            pointee = nir_type.pointee_type
            if isinstance(pointee, PrimitiveTypeNode):
                return self.NIR_TO_C_TYPE.get(pointee.primitive, 'int64_t')
        return 'int64_t'

    def _nir_type_to_c_vector(self, nir_type) -> str:
        """Map a NIR VectorType to a C vector type using GCC vector extensions.

        e.g. VectorType(F32, 8)  → 'float __attribute__((vector_size(32)))'
             VectorType(F64, 4)  → 'double __attribute__((vector_size(32)))'
             VectorType(F32, 16) → 'float __attribute__((vector_size(64)))'

        These work with Clang and GCC, and the auto-vectorizer in clang -O3
        will map them to native SIMD registers automatically.
        """
        # Import VectorType lazily to avoid circular imports
        try:
            from noodlecore.nir.ast import VectorType as NIRVectorType
        except ImportError:
            return 'int64_t'

        if not isinstance(nir_type, NIRVectorType):
            return self._nir_type_to_c_elem(nir_type)

        # Get element C type
        if isinstance(nir_type.element_type, PrimitiveTypeNode):
            c_elem = self.NIR_TO_C_TYPE.get(nir_type.element_type.primitive, 'float')
        else:
            c_elem = 'float'

        if nir_type.width <= 0:
            # DYNAMIC: default to 8 elements (256-bit, AVX2)
            width = 8
        else:
            width = nir_type.width

        # Calculate total bytes
        elem_size_map = {
            'float': 4, 'double': 8, 'int8_t': 1, 'int16_t': 2,
            'int32_t': 4, 'int64_t': 8, 'float16_t': 2, 'bool': 1,
        }
        elem_bytes = elem_size_map.get(c_elem, 4)
        total_bytes = elem_bytes * width

        return f'{c_elem} __attribute__((vector_size({total_bytes})))'

    def _resolve_value(self, op, statements: List[str]) -> str:
        """Resolve an operand to a VALUE expression (dereference ptr vars).
        
        Use this for arithmetic, icmp, return, call args — contexts where
        the operand's VALUE is needed, not its address.
        
        For container allocs: reads field 0 (*var).
        For struct allocs: returns the address ((int64_t)var).
        """
        # For non-register operands, just use _resolve_operand
        if not isinstance(op, Register):
            return self._resolve_operand(op, statements)
        
        name = op.name
        safe = c_safe_name(name)

        # Global variable
        if safe in self.global_var_names:
            return safe
        gsafe = f'_g_{safe}'
        if gsafe in self.global_var_names:
            return gsafe

        resolved = self._local_var(name) if safe in getattr(self, '_var_rename', {}) else safe

        # For struct alloc/ptr vars: return the address (not field 0)
        if resolved in getattr(self, '_struct_alloc_names', set()):
            return f'(int64_t){resolved}'
        
        # BUG-47 FIX: NULL-init'd memrefs (e.g. `cur = src.next; while cur != null`)
        # are pointer variables. Their VALUE is the pointer itself, not *ptr.
        # Without this, while-loop pointer comparisons dereference instead of
        # comparing the address, causing segfaults on non-alloc'd pointers.
        if resolved in getattr(self, '_null_init_memrefs', set()):
            return f'(int64_t){resolved}'

        # For allocs declared as int64_t*: check if this is a "source" for a struct var.
        # If this alloc is stored into another var that IS a struct (GEP base),
        # then this alloc itself should return its address.
        # Otherwise, dereference to get the value (container pattern).
        # SAFETY: only deref actual alloc results — not plain i64 params/locals
        # that were erroneously tagged as ptr by var_types inference.
        if self._is_ptr(resolved) and resolved in getattr(self, '_declared_as_ptr', set()):
            if resolved in getattr(self, '_struct_source_allocs', set()):
                return f'(int64_t){resolved}'
            elif self.use_noodledb:
                # C-Rev2: no container deref — variable IS the handle
                return resolved
            elif resolved in getattr(self, '_alloc_result_vars', set()):
                # SELFHOST-363: alloc() results are real pointers (int64_t*).
                # Previously always dereferenced (*var) to read field 0,
                # but this breaks pointer arithmetic (buffer + offset) and
                # passing pointers to functions (nc_recv(fd, buffer, ...)).
                # Return the pointer value cast to int64_t.
                return f'(int64_t){resolved}'
            else:
                # var_types says ptr but not an alloc result — treat as plain value
                return resolved

        # SELFHOST-048: Unknown register used as value (e.g. type name 'Array' in Array.isArray(obj))
        # Emit as boxed string constant so C compiles instead of undeclared identifier.
        if resolved == safe and safe not in self.global_var_names:
            if safe not in self._declared_locals and safe not in self._declared_as_ptr:
                var = self._get_string_const(name)
                return f'(int64_t)(uintptr_t){var}'

        return resolved

    def _resolve_global(self, sym: GlobalSymbol, statements: List[str]) -> str:
        """Resolve a global symbol.
        
        For function names used as values (not as call targets), emit (int64_t)&func
        to support first-class functions: let f = my_func
        """
        safe = c_safe_name(sym.name)
        if safe in self.global_var_names:
            return safe
        gsafe = f'_g_{safe}'
        if gsafe in self.global_var_names:
            return gsafe
        # Check if this is a function name used as a value (function pointer)
        if sym.name in self._defined_func_names or safe in self.all_func_names:
            c_func_name = self._func_name(sym.name, is_definition=True)
            return f'(int64_t)&{c_func_name}'
        return safe

    def _resolve_memory_ref(self, ref: MemoryRef, statements: List[str]) -> str:
        """Resolve a memory reference (pointer dereference).
        
        For container allocs (ptr but not struct alloc), dereference to get the value.
        For struct allocs and other ptrs, return the address cast.
        """
        if ref.address is None:
            return '0'
        
        # Check if address is a container alloc that needs dereferencing
        if isinstance(ref.address, Register):
            name = c_safe_name(ref.address.name)
            resolved = self._local_var(ref.address.name) if name in getattr(self, '_var_rename', {}) else name
            if ref.is_addr_of:
                # &var: for heap-allocated structs, the variable IS already the address.
                if resolved in getattr(self, '_struct_alloc_names', set()):
                    return f'(int64_t){resolved}'
                # GEP results already hold an address — don't take address-of local var
                if resolved in getattr(self, '_gep_result_names', set()):
                    return f'(int64_t){resolved}'
                # Any heap-allocated pointer var (calloc/malloc) with & should pass
                # the pointer itself, not the stack address of the local variable.
                # In .nc: &buf means "address of buf" where buf is a value-type struct.
                # In C: buf is a pointer (calloc result), so &buf is wrong — use buf.
                if self._is_ptr(resolved) and resolved in self._declared_as_ptr:
                    return f'(int64_t){resolved}'
                return f'(int64_t)&{resolved}'
            # Struct alloc: return the address (the struct IS the address)
            if resolved in getattr(self, '_struct_alloc_names', set()):
                return f'(int64_t){resolved}'
            # Container alloc (ptr var, declared as int64_t*): dereference to get value
            # But "source" allocs (stored into struct vars) return their address.
            # SAFETY: only deref actual alloc results — not plain i64 params/locals
            if self._is_ptr(resolved) and resolved in self._declared_as_ptr:
                if resolved in getattr(self, '_struct_source_allocs', set()):
                    return f'(int64_t){resolved}'
                elif self.use_noodledb:
                    # C-Rev2: no container deref
                    return resolved
                elif resolved in getattr(self, '_alloc_result_vars', set()):
                    temp = self._new_load()
                    statements.append(f'int64_t {temp} = *{resolved};  // container deref')
                    return temp
                else:
                    # var_types says ptr but not an alloc result — treat as plain value
                    return resolved
        
        addr = self._resolve_operand(ref.address, statements)
        if ref.is_addr_of:
            # GEP results in fallback path: addr is already the computed address
            if addr in getattr(self, '_gep_result_names', set()):
                return f'(int64_t){addr}'
            return f'(int64_t)&{addr}'
        return f'(int64_t){addr}'

    # -----------------------------------------------------------------------
    # Type Inference
    # -----------------------------------------------------------------------

    PTR_RETURN_FUNCS = {
        'calloc', 'malloc', 'realloc', 'strdup', 'str_dup',
        'nc_box_string', '__builtin_alloc', 'mem_alloc',
        'alloc', 'noodle_alloc',
    }

    def _infer_types(self, func) -> dict:
        var_types = {}
        from noodlecore.nir.ast import (AllocInst, GEPInst, CallInst, ArithmeticInst,
            ICmpInst, BitcastInst, SelectInst, LoadInst, StoreInst, Register, Literal, GlobalSymbol)
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst) and inst.dest:
                    name = c_safe_name(inst.dest.name)
                    size = 1
                    if inst.size is not None and isinstance(inst.size, Literal):
                        size = int(inst.size.value) if inst.size.value else 1
                    var_types[name] = 'ptr' if size > 2 else 'val'
                elif isinstance(inst, GEPInst) and inst.dest:
                    var_types[c_safe_name(inst.dest.name)] = 'ptr'
                elif isinstance(inst, CallInst) and inst.dest:
                    name = c_safe_name(inst.dest.name)
                    callee = ''
                    if isinstance(inst.function, GlobalSymbol):
                        callee = inst.function.name
                    elif isinstance(inst.function, Register):
                        callee = inst.function.name
                    if callee in self.PTR_RETURN_FUNCS:
                        var_types[name] = 'ptr'
                    else:
                        var_types[name] = 'val'
                elif isinstance(inst, (ArithmeticInst, ICmpInst, BitcastInst, SelectInst)):
                    dest = getattr(inst, 'dest', None)
                    if dest and isinstance(dest, Register):
                        var_types[c_safe_name(dest.name)] = 'val'
                elif isinstance(inst, LoadInst) and inst.dest:
                    var_types[c_safe_name(inst.dest.name)] = 'val'
        # internal-ref (herinvoering internal-ref fix3): een load uit een 8-byte box
        # waarvan de AllocInst alloc_type=PointerType draagt, levert een
        # POINTER-waarde op (de box bevat een pointer; fix3 boxt pointer-lets
        # in non-entry blocks). Classificeer die load-dests als 'ptr':
        # - anders verliezen fn-returns via zo'n load hun int64_t*-signatuur
        #   (83+ fns incl. ndb_exec_select -> ndb_execute_ast, bewezen
        #   C-diff internal-ref), en
        # - de reassign-store `param = ld` kiest dan het deref-pad
        #   (`*(int64_t*)param = ld` — schrijft DOOR de pointer heen,
        #   stale reads: count(*)=0, lege result-sets, internal-ref-SEGV-klasse).
        ptr_boxes = set()
        ptr_box_loads = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst) and inst.dest:
                    at = getattr(inst, 'alloc_type', None)
                    if at is not None and isinstance(at, PointerType):
                        ptr_boxes.add(c_safe_name(inst.dest.name))
        if ptr_boxes:
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, LoadInst) and inst.dest:
                        addr = getattr(inst.address, 'address', None)
                        if isinstance(addr, Register) and c_safe_name(addr.name) in ptr_boxes:
                            ldname = c_safe_name(inst.dest.name)
                            var_types[ldname] = 'ptr'
                            ptr_box_loads.add(ldname)
        # Side-channel voor de store-emitter (internal-ref): precies deze
        # load-dests zijn pointer-waarden uit een fix3-box. Overschreven per
        # functie; laatste call vóór body-emissie is _infer_types op r.4744.
        self._ptr_box_loads = ptr_box_loads
        # internal-ref drager 2: de fix3-boxen zélf (8-byte allocs met
        # alloc_type=PointerType) mogen NIET als struct-alloc worden
        # geclassificeerd. Een load moet de box-INHOUD lezen (de pointer),
        # niet het box-adres teruggeven ('struct addr, not field 0').
        # Bewezen: ndb_exec_select `table`-box — *table = ndb_find_table(...)
        # zet de pointer erin, maar load gaf het box-adres door aan
        # ndb_table_num_rows/num_cols -> n_table_rows=0 (count(*)=0) en
        # box+24 lezen = internal-ref KERN_INVALID_ADDRESS 0x18/ASAN-overflow.
        # GEP-base gedrag blijft correct (container-pad dereft al via *base).
        self._ptr_box_allocs = set(ptr_boxes)
        # Phase 2: GEP bases and store targets are ALWAYS pointers, even if
        # Phase 1 classified them as 'val' (e.g. a small alloc used as GEP base).
        # SELFHOST-MEMMODEL: this is the key fix — a variable used as a GEP base
        # must be a heap pointer (calloc), not a scalar.
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, GEPInst) and isinstance(inst.base_ptr, Register):
                    pname = c_safe_name(inst.base_ptr.name)
                    var_types[pname] = 'ptr'  # force ptr regardless of prior classification
                if isinstance(inst, StoreInst) and isinstance(inst.address, Register):
                    aname = c_safe_name(inst.address.name)
                    if aname not in var_types:
                        var_types[aname] = 'ptr'
        for param in func.parameters:
            pname = c_safe_name(param.register.name)
            if pname not in var_types:
                var_types[pname] = 'val'
            # internal-ref: expliciet getypeerde pointer-param (*int8 etc.) is ALTIJD ptr —
            # ongeacht body-gebruik. _infer_types keek alleen naar GEP/store-gebruik, zodat
            # een fn die z'n ptr-param alleen doorgeeft aan calls (geen eigen GEP) een
            # int64_t-prototype kreeg i.p.v. int64_t* → pointer-bits als call-arg verprutst
            # (repro: /tmp/noo158/repro1.nc helper_f).
            if hasattr(param, 'type') and hasattr(param.type, 'pointee_type'):
                var_types[pname] = 'ptr'
        return var_types

    def _is_ptr(self, name: str) -> bool:
        return self.var_types.get(name, 'val') == 'ptr'

    def _is_alloc_value(self, operand) -> bool:
        """Check if a NIR operand holds an alloc return value (for BUG-1 fix).
        Tracks which registers hold alloc/call results via _alloc_result_vars."""
        if isinstance(operand, Register):
            name = self._local_var(operand.name)
            return name in getattr(self, '_alloc_result_vars', set())
        return False

    def _func_return_type(self, func) -> str:
        """Determine return type: 'void', 'int64_t', or 'int64_t*'.
        
        Pointer-returning functions are detected by analyzing Return instructions:
        if a function returns a variable classified as 'ptr' (GEP base, alloc result,
        or call result from a pointer-returning function), it returns a pointer.
        """
        from noodlecore.nir.ast import ReturnInst
        is_void = self._is_void_func(func)
        if is_void:
            return 'void'
        
        # Detect pointer return by checking what the function returns
        vt = self._infer_types(func)
        from noodlecore.nir.ast import Register, MemoryRef, GlobalSymbol
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, ReturnInst):
                    if inst.value is not None:
                        if isinstance(inst.value, Register):
                            rname = c_safe_name(inst.value.name)
                            if vt.get(rname) == 'ptr':
                                return 'int64_t*'
                        elif isinstance(inst.value, GlobalSymbol):
                            # Returning a global symbol (function name as value) = pointer
                            pass
        return 'int64_t'

    def _func_param_types(self, func) -> list:
        """Get parameter types for a function using type inference."""
        vt = self._infer_types(func)
        types = []
        for param in func.parameters:
            pname = c_safe_name(param.register.name)
            types.append('int64_t*' if vt.get(pname) == 'ptr' else 'int64_t')
        return types

    # -----------------------------------------------------------------------
    # Function generation
    # -----------------------------------------------------------------------


    def _detect_scalar_promotion_candidates(self, func) -> set:
        """OPT-006: Detect 8-byte allocs that can be promoted to stack variables.

        A memref is promotable if:
        1. AllocInst of exactly 8 bytes (1 int64_t)
        2. NOT used as a GEP base (no array/struct element access)
        3. NOT passed as a function call argument (might be expected as pointer)
        4. NOT a struct alloc (struct allocs have field-level access semantics)

        Returns set of c_safe variable names that should be stack-promoted.
        """
        from noodlecore.nir.ast import (AllocInst, GEPInst, StoreInst, LoadInst,
            Register, MemoryRef, Literal, CallInst)

        candidates = set()
        alloc_sizes = {}

        # Pass 1: Find all 8-byte allocs
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst) and inst.dest:
                    name = c_safe_name(inst.dest.name)
                    size = 1
                    if inst.size is not None and isinstance(inst.size, Literal):
                        size = int(inst.size.value) if inst.size.value else 1
                    alloc_sizes[name] = size
                    if size == 8:
                        candidates.add(name)

        # Remove candidates that are used as GEP base
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, GEPInst) and isinstance(inst.base_ptr, Register):
                    base_name = c_safe_name(inst.base_ptr.name)
                    candidates.discard(base_name)

        # Remove candidates that are passed as call arguments (direct or via load)
        # Track which loads feed into calls
        call_arg_loads = set()  # temp names that are loaded then passed to a call
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst):
                    for arg in inst.arguments:
                        if isinstance(arg, Register):
                            arg_name = c_safe_name(arg.name)
                            candidates.discard(arg_name)
                            call_arg_loads.add(arg_name)
                        elif isinstance(arg, MemoryRef) and isinstance(arg.address, Register):
                            candidates.discard(c_safe_name(arg.address.name))

        # BUG #48: Remove candidates whose address is ever taken (& operator).
        # If &var is used anywhere (as a StoreInst value, CallInst arg, etc.),
        # the variable MUST stay heap-allocated — stack promotion loses the address.
        # Stack-promoted vars become plain int64_t, so &var would give the stack
        # address of the local, not the heap address the caller expects.
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    val = inst.value
                    if isinstance(val, MemoryRef) and val.is_addr_of and isinstance(val.address, Register):
                        candidates.discard(c_safe_name(val.address.name))

        # NOTE: We intentionally do NOT remove candidates whose loaded value
        # is passed to a call. If the pointer itself is not passed (checked above),
        # promoting to stack is safe — the callee receives the VALUE, not the address.
        # The previous over-conservative check here caused float accumulators like
        # `score` and `best_score` to remain heap-allocated, adding calloc overhead
        # in hot loops (3-5 mallocs per query in TurboQuant).

        # Remove candidates that store a pointer (alloc result from another variable)
        # If a variable stores the result of another AllocInst, it holds a pointer — not promotable
        ptr_sources = set()  # names of allocs that produce pointers (size > 8)
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst) and inst.dest:
                    name = c_safe_name(inst.dest.name)
                    size = 1
                    if inst.size is not None and isinstance(inst.size, Literal):
                        size = int(inst.size.value) if inst.size.value else 1
                    if size > 8:
                        ptr_sources.add(name)
        # Remove candidates that store a pointer source
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    val = inst.value
                    if isinstance(val, Register):
                        val_name = c_safe_name(val.name)
                        if val_name in ptr_sources:
                            # The destination holds a pointer
                            addr = inst.address
                            if isinstance(addr, MemoryRef) and isinstance(addr.address, Register):
                                candidates.discard(c_safe_name(addr.address.name))

        return candidates

    def _detect_box_cleanup_candidates(self, func) -> set:
        """internal-ref: Detect 8-byte heap boxen die veilig auto-gefree'd kunnen worden.

        Verschil met OPT-006 stack-promotie: deze boxen zijn GEEN promote-kandidaat
        (bijv. GEP-base gebruik, of addr-taken in een MemoryRef), maar hun ADRES
        ontsnapt nooit echt aan de functie. Een cleanup-attribuut free't ze bij
        elke scope-exit (ook early returns).

        Een box is cleanup-veilig als ALLES geldt:
        1. AllocInst van exact 8 bytes (niet ge-promote door OPT-006)
        2. Het box-adres (de Register zelf) is NOOIT:
           - return-waarde
           - direct call-argument (Register als arg)
           - opgeslagen in geheugen (StoreInst-waarde)
           - gebruikt als GEP-base
        3. Als het adres via MemoryRef wordt gelezen (load), is dat een waarde-
           lees (*box) — veilig, de callee krijgt de inhoud, niet het adres.
        """
        from noodlecore.nir.ast import (AllocInst, GEPInst, StoreInst,
            Register, MemoryRef, Literal, CallInst, ReturnInst)

        candidates = set()
        # Pass 1: 8-byte allocs die NIET stack-promoted zijn
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst) and inst.dest:
                    name = c_safe_name(inst.dest.name)
                    size = 1
                    if inst.size is not None and isinstance(inst.size, Literal):
                        size = int(inst.size.value) if inst.size.value else 1
                    if size == 8 and name not in getattr(self, '_scalar_promoted', set()):
                        candidates.add(name)

        if not candidates:
            return candidates

        # Pass 2: verwijder kandidaten waarvan het adres ontsnapt
        for block in func.blocks:
            for inst in block.instructions:
                # 2a. return-waarde
                if isinstance(inst, ReturnInst):
                    val = getattr(inst, 'value', None)
                    if isinstance(val, Register):
                        candidates.discard(c_safe_name(val.name))
                # 2b. direct call-argument (pointer zelf doorgegeven)
                elif isinstance(inst, CallInst):
                    for arg in inst.arguments:
                        if isinstance(arg, Register):
                            candidates.discard(c_safe_name(arg.name))
                        # &box als call-arg (addr-of) — internal-ref: dit is het
                        # NC out-param idioom (internal-ref `&var`): de callee
                        # schrijft door het adres heen en BEHOUDT het niet
                        # (bewezen write-through voor alle bekende callees:
                        # ndb697_sub_*, ndb1460_compile_f64_range,
                        # ndb569_normalize/to_date, ndb806_to_number,
                        # ndb1108_chain — louter *out= writes). Vóór internal-ref
                        # werden deze boxen gediscard en lekten ze 8 B per
                        # call (exec_agg_pure_fn_val: 2x8B x 16375 calls in
                        # 45 min S10 = ~5,8 kB/min PD-groei). Ze blijven dus
                        # kandidaat; de overige ontsnappingsvormen (return,
                        # store, gep) discarden nog steeds hieronder, en de
                        # reassign-demotie (_demote_box_cleanup) vangt
                        # false positives op emissie-tijd af.
                # 2c. adres opgeslagen in geheugen (box-adres weggegeven)
                elif isinstance(inst, StoreInst):
                    val = inst.value
                    if isinstance(val, Register):
                        candidates.discard(c_safe_name(val.name))
                    # &box als store-waarde (addr-of)
                    if isinstance(val, MemoryRef) and val.is_addr_of and isinstance(val.address, Register):
                        candidates.discard(c_safe_name(val.address.name))

        # Pass 2d is vervangen door emissie-tijd demotie (_gen_store roept
        # _demote_box_cleanup aan zodra een reassign-tak wordt genomen).
        # Pass 2d (NIR-patroon-heuristiek) was óf te streng (discardde veilige
        # `it`-boxen) óf te los — de reassign-beslissing van de codegen zelf
        # is de enige autoriteit (ASAN-bewezen: exec_lookup_col_type UAF).

        # Pass 3 (internal-ref, herziene regel): GEP op een 8-byte SCALAIR box is in
        # de codegen een CONTENT-deref (`(int64_t*)*it`) — het box-adres zelf
        # wordt NIET gebruikt. Gevaar bestaat alleen als een GEP-RESULTAAT
        # (transitief gebaseerd op het box) ontsnapt via store/call/return/
        # addr-of. Voor 1-veld structs (8B) zou &box->field0 = box-adres zijn;
        # die case vangt deze check ook. Gewone loads door het box heen zijn
        # veilig (lezen foreign data, geen ownership-transfer van het box).
        gep_root = {}  # gep-dest naam -> root kandidaat-naam (transitief)
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, GEPInst) and inst.dest:
                    base = inst.base_ptr
                    base_name = None
                    if isinstance(base, Register):
                        base_name = c_safe_name(base.name)
                    elif isinstance(base, MemoryRef) and isinstance(base.address, Register):
                        base_name = gep_root.get(c_safe_name(base.address.name))
                        if base_name is None:
                            base_name = c_safe_name(base.address.name)
                    if base_name is None:
                        continue
                    root = gep_root.get(base_name, base_name if base_name in candidates else None)
                    if root:
                        gep_root[c_safe_name(inst.dest.name)] = root
        if gep_root:
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, ReturnInst):
                        val = getattr(inst, 'value', None)
                        if isinstance(val, Register):
                            candidates.discard(gep_root.get(c_safe_name(val.name)))
                    elif isinstance(inst, CallInst):
                        for arg in inst.arguments:
                            if isinstance(arg, Register):
                                candidates.discard(gep_root.get(c_safe_name(arg.name)))
                    elif isinstance(inst, StoreInst):
                        val = inst.value
                        if isinstance(val, Register):
                            candidates.discard(gep_root.get(c_safe_name(val.name)))

        return candidates

    def _demote_box_cleanup(self, name: str):
        """internal-ref: box verliest cleanup-status (reassign van foreign ptr).
        Verwijdert uit _box_cleanup en markeert voor post-pass: de al
        geëmitte declaratie-regel krijgt het attribuut ontnomen."""
        if name in getattr(self, '_box_cleanup', set()):
            self._box_cleanup.discard(name)
            if not hasattr(self, '_box_cleanup_demoted'):
                self._box_cleanup_demoted = set()
            self._box_cleanup_demoted.add(name)

    # ------------------------------------------------------------------
    # internal-ref (F2): scope-bump-arena's achter NC_ARENA=1
    # ------------------------------------------------------------------

    def _arena_enabled(self) -> bool:
        """NC_ARENA=1 zet de arena-codegen aan. Bij vlag UIT wordt er
        letterlijk nul extra werk verricht (vroege env-check, geen extra
        analysespasses, geen extra emissie)."""
        import os
        return os.environ.get("NC_ARENA", "0") == "1"

    # ------------------------------------------------------------------
    # internal-ref (F3): inline-geneste-layout achter NC_INLINE=1
    # ------------------------------------------------------------------

    def _inline_enabled(self) -> bool:
        """NC_INLINE=1 zet de inline-layout-codegen aan. Bij vlag UIT wordt
        er letterlijk nul extra werk verricht (vroege env-check — geen
        escape-analyse, geen extra emissie, byte-identieke output)."""
        import os
        return os.environ.get("NC_INLINE", "0") == "1"

    # ------------------------------------------------------------------
    # internal-ref (F4): relative references achter NC_RELPTR=1
    # ------------------------------------------------------------------

    def _relptr_enabled(self) -> bool:
        """NC_RELPTR=1 zet de rel-pointer-codegen aan. Bij vlag UIT wordt
        er letterlijk nul extra werk verricht (vroege env-check)."""
        import os
        return os.environ.get("NC_RELPTR", "0") == "1"

    # ------------------------------------------------------------------
    # internal-ref (F8b): char-boxing-peephole achter NC_PEEPHOLE_CHAR=1
    # ------------------------------------------------------------------

    def _peephole_char_enabled(self) -> bool:
        """NC_PEEPHOLE_CHAR=1 zet de char-boxing-peephole aan (F8b).
        Bij vlag UIT wordt er letterlijk nul extra werk verricht (vroege
        env-check — byte-identieke output, zelfde regime als F2/F3/F8a)."""
        import os
        return os.environ.get("NC_PEEPHOLE_CHAR", "0") == "1"

    def _box_slab_enabled(self) -> bool:
        """NC_BOX_SLAB=1 zet de construct-box-slab aan (F8b lever 2).
        Kleine decl-box calloc-sites (<= 128B) -> nc_box_slab_alloc bump
        (arena-retentie, geen per-box zeroing/free). Bij vlag UIT letterlijk
        nul extra werk (vroege env-check, byte-identieke output)."""
        import os
        return os.environ.get("NC_BOX_SLAB", "0") == "1"

    def _sb_append_int_enabled(self) -> bool:
        """NC_SB_APPEND_INT=1 zet de int-append-peephole aan (F8b lever 3).
        string_concat(a, str_from_int(v)) -> nc_strcat_int(a, v): de tussen-
        stap malloc't een heap-string per int die alléén als concat-input
        dient (gemeten 30nov: 100k mallocs = 10,2 ms van gen_input 12,4 ms).
        Bij vlag UIT letterlijk nul extra werk (byte-identieke output)."""
        import os
        return os.environ.get("NC_SB_APPEND_INT", "0") == "1"

    def _sb_append_int_targets(self, func):
        """F8b lever 3: vind (skip_defs, inner_by_outer) voor de
        int-append-peephole. Zelfde regime als _peephole_char_targets: de NIR
        flattent string_concat(a, str_from_int(v)) tot TWEE CallInsts — de
        inner (str_from_int) schrijft een dest-register dat de outer
        (string_concat, 2 args) als enige leest. Guards: beide helpers NIET
        user-defined in deze module, inner single-use (def + deze lezer)."""
        if func is None:
            return set(), {}
        if self._sb_int_targets_cache is not None and self._sb_int_targets_cache[0] is func:
            return self._sb_int_targets_cache[1], self._sb_int_targets_cache[2]
        from noodlecore.nir.ast import CallInst, Register
        defs = {}
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst) and inst.dest is not None:
                    defs[inst.dest.name] = inst
        skip = set()
        inner_by_outer = {}
        counts = self._reg_use_counts(func)
        for block in func.blocks:
            for inst in block.instructions:
                if not isinstance(inst, CallInst):
                    continue
                ifn = getattr(getattr(inst, 'function', None), 'name', '')
                if (ifn == 'string_concat' and len(inst.arguments) == 2
                        and isinstance(inst.arguments[1], Register)):
                    inner = defs.get(inst.arguments[1].name)
                    if inner is None:
                        continue
                    iifn = getattr(getattr(inner, 'function', None), 'name', '')
                    if (iifn == 'str_from_int' and len(inner.arguments) == 1
                            and 'string_concat' not in self._module_defined_funcs
                            and 'str_from_int' not in self._module_defined_funcs
                            and counts.get(inner.dest.name, 0) == 2):
                        skip.add(inner.dest.name)
                        inner_by_outer[inner.dest.name] = inner
        self._sb_int_targets_cache = (func, skip, inner_by_outer)
        return skip, inner_by_outer

    def _reg_use_counts(self, func) -> dict:
        """F8b guard: aantal referenties per Register-naam in heel de
        functie (dataclass-walk over alle operand-velden)."""
        import dataclasses
        from noodlecore.nir.ast import Register
        counts: dict = {}

        def _walk(v):
            if isinstance(v, Register):
                counts[v.name] = counts.get(v.name, 0) + 1
            elif dataclasses.is_dataclass(v) and not isinstance(v, type):
                for f in dataclasses.fields(v):
                    _walk(getattr(v, f.name, None))
            elif isinstance(v, (list, tuple)):
                for x in v:
                    _walk(x)

        for block in func.blocks:
            for inst in block.instructions:
                _walk(inst)
        return counts

    def _peephole_reg_single_use(self, func, reg_name: str) -> bool:
        """True als reg_name precies 2 referenties heeft (definitie + de
        enige lezer): de te boxen char-string ontsnapt niet naar een
        tweede lezer, dus de box mag weg."""
        if func is None:
            return False
        if self._peephole_use_counts is None or self._peephole_use_counts[0] is not func:
            self._peephole_use_counts = (func, self._reg_use_counts(func))
        return self._peephole_use_counts[1].get(reg_name, 0) == 2

    def _peephole_char_targets(self, func):
        """F8b: vind (skip_defs, inner_by_outer) voor de char-boxing-peephole.

        De NIR flattent geneste calls: string_char_code(string_char_at(s,i))
        staat in de IR als TWEE CallInsts — de inner (string_char_at) schrijft
        een dest-register die de outer (string_char_code, 1 arg) als enige
        leest. Retour: (set van inner-dest-namen die NIET geëmitteerd mogen
        worden, {inner-dest-naam: inner CallInst} voor de outer-emissie).
        Cache per functie-object (zelfde regime als _peephole_use_counts).
        """
        if func is None:
            return set(), {}
        if self._peephole_targets_cache is not None and self._peephole_targets_cache[0] is func:
            return self._peephole_targets_cache[1], self._peephole_targets_cache[2]
        from noodlecore.nir.ast import CallInst, Register
        defs = {}
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst) and inst.dest is not None:
                    defs[inst.dest.name] = inst
        skip = set()
        inner_by_outer = {}
        counts = self._reg_use_counts(func)
        for block in func.blocks:
            for inst in block.instructions:
                if not isinstance(inst, CallInst):
                    continue
                ifn = getattr(getattr(inst, 'function', None), 'name', '')
                if (ifn == 'string_char_code' and len(inst.arguments) == 1
                        and isinstance(inst.arguments[0], Register)):
                    inner = defs.get(inst.arguments[0].name)
                    if inner is None:
                        continue
                    iifn = getattr(getattr(inner, 'function', None), 'name', '')
                    if (iifn == 'string_char_at' and len(inner.arguments) == 2
                            and iifn not in self._module_defined_funcs
                            and ifn not in self._module_defined_funcs
                            and counts.get(inner.dest.name, 0) == 2):
                        skip.add(inner.dest.name)
                        inner_by_outer[inner.dest.name] = inner
        self._peephole_targets_cache = (func, skip, inner_by_outer)
        return skip, inner_by_outer

    # ------------------------------------------------------------------
    # internal-ref (F8b): struct-get-direct decl-box-skip achter NC_STRUCT_GET_DIRECT=1
    # ------------------------------------------------------------------

    def _struct_get_direct_enabled(self) -> bool:
        """NC_STRUCT_GET_DIRECT=1 zet de struct-get-direct-box-skip aan.
        Bij vlag UIT wordt er letterlijk nul extra werk verricht (vroege
        env-check — byte-identieke output, zelfde regime als F2/F3/F8a)."""
        import os
        return os.environ.get("NC_STRUCT_GET_DIRECT", "0") == "1"

    def _struct_get_direct_analyze(self, func, all_allocs) -> None:
        """internal-ref (F8b): decl-box-skip-analyse.

        Het patroon `let node: SNode = get(pool, idx)` komt in de C uit
        als een per-call calloc-box (decl) die meteen door de
        pointer-reassign (store [node], <call-result>) wordt
        overschreven. De box is bewijsbaar NOOIT gelezen als élke
        andere reference van de variabele in zín eigen basic block NÁ
        de reassign komt: binnen een basic block is de C-executie
        lineair, dus de reassign domineert die uses op elke dynamische
        pad. Dan volstaat `int64_t* node = 0;` (NULL-init: een
        gemiste guard valt hard, niet stil-lege velden).

        Guard: alleen struct-allocs (final _struct_alloc_names, dus
        geen internal-ref boxed vars), en elke store-into-name telt als
        reassign-def — de emissie van is_struct_alloc-stores is
        (behalve voor boxed vars) ALTIJD een pointer-reassign. Een
        CallInst met dest == naam = onbekende emissievorm → ineligible.
        Resultaat: self._struct_get_direct_names (set van namen)."""
        import dataclasses
        from noodlecore.nir.ast import Register as _Reg, StoreInst as _Store, \
            CallInst as _Call

        self._struct_get_direct_names: set = set()
        if not self._struct_get_direct_enabled() or func is None:
            return

        def _rn(r):
            n = c_safe_name(r.name)
            return self._var_rename.get(n, n) if hasattr(self, '_var_rename') else n

        alloc_names = set()
        for alloc in all_allocs:
            if alloc.dest is not None:
                alloc_names.add(_rn(alloc.dest))
        cands = alloc_names & getattr(self, '_struct_alloc_names', set())
        if not cands:
            return
        for name in cands:
            eligible = True
            for block in func.blocks:
                reassigned = False
                for inst in block.instructions:
                    d = getattr(inst, 'dest', None)
                    if isinstance(inst, _Call) and d is not None and _rn(d) == name:
                        # struct-dest via call: onbekende emissievorm
                        eligible = False
                        break
                    if isinstance(inst, _Store):
                        a = inst.address
                        an = None
                        if isinstance(a, _Reg):
                            an = _rn(a)
                        elif hasattr(a, 'address') and isinstance(a.address, _Reg):
                            an = _rn(a.address)
                        if an == name:
                            # store-into-struct-alloc = pointer-reassign (def)
                            reassigned = True
                            continue
                    hit = [False]

                    def _walk(v):
                        if hit[0]:
                            return
                        if isinstance(v, _Reg):
                            if _rn(v) == name:
                                hit[0] = True
                        elif dataclasses.is_dataclass(v) and not isinstance(v, type):
                            for f in dataclasses.fields(v):
                                if f.name == 'dest':  # def, geen use
                                    continue
                                _walk(getattr(v, f.name, None))
                        elif isinstance(v, (list, tuple)):
                            for x in v:
                                _walk(x)

                    _walk(inst)
                    if hit[0] and not reassigned:
                        eligible = False
                        break
                if not eligible:
                    break
            if eligible:
                self._struct_get_direct_names.add(name)

    # ------------------------------------------------------------------
    # internal-ref (F8b) lever 4: pool-inline layout (NC_STRUCT_POOL_INLINE=1)
    # ------------------------------------------------------------------

    def _pool_inline_enabled(self) -> bool:
        """NC_STRUCT_POOL_INLINE=1 zet de contiguous-slot-pool-layout aan
        (F8b lever 4). Een struct-pool die uitsluitend via het
        get(pool, idx)-/set(pool, idx, box)-patroon benaderd wordt, krijgt
        een contiguous slot-layout (NSLOT int64-slots per node) i.p.v. een
        pointer-array naar losse 32-byte boxen: per child-link vervallen 4
        pointer-load/stores en per construct een slab-box. Guards:
        vlag-UIT = byte-identieke output; per functie Must-classificatie
        (elke get/set op de pool-root moet een struct-site zijn), plus een
        module-brede root-check (zelfde root-naam ergens raw gebruikt ->
        root overal uit). Bij vlag UIT letterlijk nul extra werk."""
        import os
        return os.environ.get("NC_STRUCT_POOL_INLINE", "0") == "1"

    @staticmethod
    def _pi_alloc_type_name(inst):
        """Structtype-naam van een AllocInst, of '' als er geen is."""
        at = getattr(inst, 'alloc_type', None)
        return getattr(at, 'name', '') if at is not None else ''

    @staticmethod
    def _pi_store_target_name(inst):
        """Naam van de var waarnaar een StoreInst schrijft (Reg of MemoryRef), of None."""
        from noodlecore.nir.ast import MemoryRef as _MR, Register as _Reg
        a = getattr(inst, 'address', None)
        if isinstance(a, _Reg):
            return a.name
        if isinstance(a, _MR) and isinstance(a.address, _Reg):
            return a.address.name
        return None

    def _pi_deref_chain(self, name, defs):
        """Resolveer een arg-register via LoadInst-kopieën (arg_NN = pool)
        naar de onderliggende NIR-registernaam."""
        from noodlecore.nir.ast import LoadInst as _LI, MemoryRef as _MR, Register as _Reg
        for _ in range(6):
            d = defs.get(name)
            if isinstance(d, _LI) and isinstance(d.address, _MR) \
                    and isinstance(d.address.address, _Reg):
                name = d.address.address.name
                continue
            break
        return name

    @staticmethod
    def _pi_load_source_name(inst):
        """Bron-register van een LoadInst-arg-copy (of None)."""
        from noodlecore.nir.ast import MemoryRef as _MR, Register as _Reg
        a = getattr(inst, 'address', None)
        if isinstance(a, _MR) and isinstance(a.address, _Reg):
            return a.address.name
        return None

    def _pool_inline_module_prescan(self, module) -> None:
        """Module-brede root-classificatie (vóór elke emissie). Voor elke
        functie: alle get/set-sites op een deref-resolved pool-root
        classificeren als struct-site (set-val = AllocInst met alloc_type;
        get-dest opgeslagen in een AllocInst-met-alloc_type var) of niet.
        Een root met minstens één struct-site EN minstens één niet-struct-
        site -> bad (lever uit voor die root, alle functies). Ook: nslot
        per root uit het aantal alloc_type-velden; mismatch -> bad."""
        from noodlecore.nir.ast import (CallInst as _CI, AllocInst as _AI,
                                        StoreInst as _SI)
        self._pool_inline_bad_roots: set = set()
        self._pool_inline_root_nslot: dict = {}
        if not self._pool_inline_enabled() or module is None:
            return
        root_struct: set = set()
        root_other: set = set()
        for func in module.functions:
            defs: dict = {}
            stores_by_value: dict = {}
            for block in func.blocks:
                for inst in block.instructions:
                    dn = getattr(inst, 'dest', None)
                    if dn is not None and getattr(dn, 'name', None):
                        defs[dn.name] = inst
                    if isinstance(inst, _SI):
                        vn = getattr(getattr(inst, 'value', None), 'name', None)
                        if vn:
                            stores_by_value.setdefault(vn, []).append(inst)
            for block in func.blocks:
                for inst in block.instructions:
                    if not isinstance(inst, _CI):
                        continue
                    fn = getattr(getattr(inst, 'function', None), 'name', '')
                    args = getattr(inst, 'arguments', [])
                    if fn == 'set' and len(args) >= 3 and isinstance(args[0], Register):
                        root = self._pi_deref_chain(args[0].name, defs)
                        valname = self._pi_deref_chain(args[2].name, defs) \
                            if isinstance(args[2], Register) else None
                        vdef = defs.get(valname) if valname else None
                        if isinstance(vdef, _AI) and self._pi_alloc_type_name(vdef):
                            root_struct.add(root)
                            nslot = len(getattr(vdef.alloc_type, 'fields', []) or [])
                            prev = self._pool_inline_root_nslot.setdefault(root, nslot)
                            if prev != nslot:
                                self._pool_inline_bad_roots.add(root)
                        else:
                            root_other.add(root)
                    elif fn == 'get' and len(args) >= 2 and isinstance(args[0], Register):
                        root = self._pi_deref_chain(args[0].name, defs)
                        dn = getattr(inst, 'dest', None)
                        is_struct = False
                        if dn is not None:
                            # het get-resultaat wordt door een StoreInst in
                            # een struct-var gekopieerd (box-reassign)
                            for inst2 in stores_by_value.get(dn.name, ()):
                                tdef = defs.get(self._pi_store_target_name(inst2))
                                if isinstance(tdef, _AI) and self._pi_alloc_type_name(tdef):
                                    is_struct = True
                        if is_struct:
                            root_struct.add(root)
                        else:
                            root_other.add(root)
        self._pool_inline_bad_roots |= (root_struct & root_other)

    def _pool_inline_analyze(self, func, all_allocs) -> None:
        """Per-functie lever-4-analyse (vlak na _struct_get_direct_analyze,
        dus _struct_alloc_names is def). Vult self._pool_inline_results
        {id(func): dict} met: 'get' {get-dest-naam: nslot}, 'noop'
        {set-dest-naam: nslot}, 'construct' {box-naam: (pool_c, idx_c,
        nslot)}, 'null' {namen waarvan de decl NULL mag zijn}. Elk
        niet-classificeerbaar gebruik van een box -> hele functie uit
        (fail-closed, geen stil-verkeerd)."""
        from noodlecore.nir.ast import (CallInst as _CI, AllocInst as _AI,
                                        GEPInst as _GI, StoreInst as _SI,
                                        LoadInst as _LI, Register as _Reg)
        import dataclasses as _dc
        empty = {'get': {}, 'noop': {}, 'construct': {}, 'null': set()}
        rid = id(func)
        if not hasattr(self, '_pool_inline_results'):
            self._pool_inline_results: dict = {}
        self._pool_inline_results[rid] = empty
        if func is None or not self._pool_inline_enabled() or self.use_noodledb:
            return

        def _rn(n):
            n = c_safe_name(n)
            return self._var_rename.get(n, n) if hasattr(self, '_var_rename') else n

        defs: dict = {}
        for block in func.blocks:
            for inst in block.instructions:
                dn = getattr(inst, 'dest', None)
                if dn is not None and getattr(dn, 'name', None):
                    defs[dn.name] = inst

        def _refs(inst, vname):
            n = 0
            def _w(v):
                nonlocal n
                if isinstance(v, _Reg) and v.name == vname:
                    n += 1
                elif _dc.is_dataclass(v) and not isinstance(v, type):
                    for f in _dc.fields(v):
                        if f.name == 'dest':
                            continue
                        _w(getattr(v, f.name, None))
                elif isinstance(v, (list, tuple)):
                    for x in v:
                        _w(x)
            _w(inst)
            return n

        res = {'get': {}, 'noop': {}, 'construct': {}, 'null': set()}
        counts = self._reg_use_counts(func)
        boxes = []  # (vname, vdef)
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, _AI) and inst.dest is not None \
                        and self._pi_alloc_type_name(inst):
                    # kandidaat-box: alleen als hij in _struct_alloc_names zit
                    if _rn(inst.dest.name) in getattr(self, '_struct_alloc_names', set()):
                        boxes.append((inst.dest.name, inst))
        # Vooraf: set-sites per box (val-arg kan een LoadInst-arg-copy zijn:
        # arg_NN = box), plus de arg-copy-namen die bij die sets horen.
        setsites_by_box: dict = {}
        argcopy_names: set = set()
        for block in func.blocks:
            for inst in block.instructions:
                if not isinstance(inst, _CI) \
                        or getattr(getattr(inst, 'function', None), 'name', '') != 'set' \
                        or len(inst.arguments) < 3 \
                        or not isinstance(inst.arguments[2], _Reg):
                    continue
                valname = self._pi_deref_chain(inst.arguments[2].name, defs)
                setsites_by_box.setdefault(valname, []).append(inst)
                argcopy_names.add(inst.arguments[2].name)
        for vname, vdef in boxes:
            fields = len(getattr(vdef.alloc_type, 'fields', []) or [])
            nslot = fields or (self._struct_sizes.get(
                self._pi_alloc_type_name(vdef), 0) // 8)
            if nslot <= 0:
                return  # fail-closed: hele functie uit
            stores = []    # (store_inst, value_reg_naam)
            setsites = setsites_by_box.get(vname, [])
            ok = True
            for block in func.blocks:
                for inst in block.instructions:
                    refs = _refs(inst, vname)
                    if refs == 0 and not (
                            isinstance(inst, _CI) and inst in setsites):
                        continue
                    if isinstance(inst, _GI) and isinstance(inst.base_ptr, _Reg) \
                            and inst.base_ptr.name == vname:
                        continue  # veld-GEP: alle refs zitten in de base
                    if isinstance(inst, _SI) and self._pi_store_target_name(inst) == vname:
                        if refs != 1:
                            ok = False
                            break
                        stores.append((inst, getattr(inst.value, 'name', None)))
                        continue
                    if isinstance(inst, _CI) and inst in setsites:
                        # val-arg is de arg-copy (refs 0 op vname zelf); de
                        # overige args mogen vname niet raken
                        if refs != 0:
                            ok = False
                            break
                        continue
                    if isinstance(inst, _AI) and inst.dest is not None \
                            and inst.dest.name == vname and refs == 1:
                        continue  # de def zelf
                    if isinstance(inst, _LI) \
                            and getattr(inst.dest, 'name', None) in argcopy_names \
                            and self._pi_load_source_name(inst) == vname and refs == 1:
                        continue  # arg-copy voor een set-site (accounted)
                    ok = False
                    break
                if not ok:
                    break
            if not ok:
                return  # fail-closed
            # stores -> get-vars: elke store-value moet een get op een
            # geenabled root zijn (dest + deze store = 2 refs)
            for _s, wname in stores:
                wdef = defs.get(wname) if wname else None
                if not (isinstance(wdef, _CI)
                        and getattr(getattr(wdef, 'function', None), 'name', '') == 'get'
                        and len(wdef.arguments) >= 2
                        and isinstance(wdef.arguments[0], _Reg)):
                    return
                root = self._pi_deref_chain(wdef.arguments[0].name, defs)
                if root in getattr(self, '_pool_inline_bad_roots', set()):
                    return
                if counts.get(wname, 0) != 2:
                    return
                res['get'][wdef.dest.name] = nslot
                if _rn(vname) in getattr(self, '_struct_get_direct_names', set()):
                    res['null'].add(_rn(vname))
            # setsites -> noop; bij construct-boxes (geen stores) ook het
            # slot-adres voor de GEP-prepends afleiden
            addr = None
            for scall in setsites:
                dn = getattr(scall, 'dest', None)
                if dn is None or counts.get(dn.name, 0) != 1:
                    return
                res['noop'][dn.name] = nslot
                root = self._pi_deref_chain(scall.arguments[0].name, defs)
                if root in getattr(self, '_pool_inline_bad_roots', set()):
                    return
                if not stores:
                    a0 = scall.arguments[0]
                    a1 = scall.arguments[1]
                    if not (isinstance(a0, _Reg) and isinstance(a1, _Reg)):
                        return
                    p_c = _rn(self._pi_deref_chain(a0.name, defs))
                    i_c = _rn(self._pi_deref_chain(a1.name, defs))
                    if addr is None:
                        addr = (p_c, i_c, nslot)
                    elif addr != (p_c, i_c, nslot):
                        return
            if not stores and addr is not None:
                res['construct'][_rn(vname)] = addr
                res['null'].add(_rn(vname))
        self._pool_inline_results[rid] = res

    def _pool_inline_cur(self) -> dict:
        """Lever-4-resultaat voor de functie die nu geëmitteerd wordt
        (of het lege dict)."""
        f = getattr(self, '_current_func', None)
        if f is None:
            return {'get': {}, 'noop': {}, 'construct': {}, 'null': set()}
        return getattr(self, '_pool_inline_results', {}).get(
            id(f), {'get': {}, 'noop': {}, 'construct': {}, 'null': set()})

    # ------------------------------------------------------------------
    # internal-ref (F5): root-inferentie-lifetime-checks achter NC_LIFETIME=1
    # ------------------------------------------------------------------

    def _lifetime_enabled(self) -> bool:
        """NC_LIFETIME=1 zet de Goose-lifetime-checks (6 regels) aan. Bij
        vlag UIT wordt er letterlijk nul extra werk verricht (vroege
        env-check, geen analyse-pass, byte-identieke output)."""
        import os
        return os.environ.get("NC_LIFETIME", "0") == "1"

    def _run_lifetime_checks(self, module) -> None:
        """internal-ref (F5) Task 5.1: voer de root-inferentie-pass uit en
        raiset NCLifetimeError (compileerfout) bij overtredingen."""
        from passes.root_inference import (check_module as _ri_check,
                                           raise_on_violations as _ri_raise)
        _ri_raise(_ri_check(module))

    # ------------------------------------------------------------------
    # internal-ref (F5) Task 5.2: bounds-Poort achter NC_BOUNDS=1
    # ------------------------------------------------------------------

    def _bounds_enabled(self) -> bool:
        """NC_BOUNDS=1 zet gecheckte container-indexering aan (default UIT
        = byte-identiek huidig gedrag)."""
        import os
        return os.environ.get("NC_BOUNDS", "0") == "1"

    def _bounds_elide_proven(self) -> bool:
        """NC_BOUNDS_ELIDE=proven (B-arm): verwijder de check alléén op
        bewijsbaar veilige plekken (bounds_gate.py-analyse, S1+S2)."""
        import os
        return os.environ.get("NC_BOUNDS_ELIDE", "") == "proven"

    def _emit_bounds_check(self, dest: str, base: str, raw_idx: str) -> List[str]:
        """internal-ref: emissie van de gecheckte index-toegang.

        raw_idx = de gebruikersindex (0..len-1). De header leeft op
        [len][cap] vóór de data; de fall-back bij schending is element 0.
        Een null-base telt als schending (het oude pad zou bij deref ook
        crashen - de teller maakt het zichtbaar). Geen abort: de poort is
        een meet-instrument; hard-fail zit in de gate-analyse.
        """
        self._bounds_checks_emitted += 1
        return [
            f'int64_t {dest} = (int64_t)(((int64_t*)({base})) + ({raw_idx}) + 2); '
            f'if (!({base}) || (({raw_idx}) < 0) || '
            f'((({raw_idx})) >= ((int64_t*)({base}))[0])) '
            f'{{ nc_bounds_violations++; {dest} = (int64_t)(((int64_t*)({base})) + 2); }}'
            f'  // internal-ref bounds check'
        ]

    def _detect_arena_candidates(self, func) -> set:
        """internal-ref (F2): heap-allocs waarvan het ADRES bewijsbaar niet
        ontsnapt aan de functie. Archetype: de internal-ref box-cleanup
        detector, uitgebreid van alleen 8-byte boxen naar alle maten
        (structs, arrays, buffers).

        Arena-kandidaat als ALLES geldt:
        1. het adres is NOOIT return-waarde, direct call-argument
           (Register-arg), StoreInst-waarde (adres elders opgeslagen)
           of &-addr-of in call/store;
        2. GEP-resultaten (transitief op de alloc gebaseerd) ontsnappen
           evenmin via return/call-arg/store;
        3. geen conflict met bestaande emissie-regimes (OPT-006
           stack-promotie, internal-ref box-cleanup).
        Conservatief bij twijfel: onbekend = geen kandidaat, realloc-pad
        blijft default. Geen menging per waarde: een kandidaat krijgt
        uitsluitend arena-bumps, de rest blijft calloc/realloc."""
        from noodlecore.nir.ast import (AllocInst, GEPInst, StoreInst,
            Register, MemoryRef, Literal, CallInst, ReturnInst)

        candidates = {}
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst) and inst.dest:
                    name = c_safe_name(inst.dest.name)
                    size = 1
                    if inst.size is not None and isinstance(inst.size, Literal):
                        size = int(inst.size.value) if inst.size.value else 1
                    candidates[name] = size
        if not candidates:
            return set()

        gep_root = {}
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, GEPInst) and inst.dest:
                    base = inst.base_ptr
                    base_name = None
                    if isinstance(base, Register):
                        base_name = c_safe_name(base.name)
                    elif isinstance(base, MemoryRef) and isinstance(base.address, Register):
                        base_name = c_safe_name(base.address.name)
                    if base_name is None:
                        continue
                    root = gep_root.get(base_name, base_name if base_name in candidates else None)
                    if root:
                        gep_root[c_safe_name(inst.dest.name)] = root

        _vr = getattr(self, '_var_rename', {}) or {}

        def _esc(n):
            return _vr.get(n, n)

        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, ReturnInst):
                    val = getattr(inst, 'value', None)
                    if isinstance(val, Register):
                        n = _esc(c_safe_name(val.name))
                        candidates.pop(n, None)
                        candidates.pop(gep_root.get(n), None)
                elif isinstance(inst, CallInst):
                    for arg in inst.arguments:
                        if isinstance(arg, Register):
                            n = _esc(c_safe_name(arg.name))
                            candidates.pop(n, None)
                            candidates.pop(gep_root.get(n), None)
                        elif isinstance(arg, MemoryRef):
                            # &x (is_addr_of) of load-door-x heen: beide
                            # conservatief ontsnappend (callee kan bewaren).
                            aa = getattr(arg, 'address', None)
                            if isinstance(aa, Register):
                                n = _esc(c_safe_name(aa.name))
                                candidates.pop(n, None)
                                candidates.pop(gep_root.get(n), None)
                elif isinstance(inst, StoreInst):
                    val = inst.value
                    if isinstance(val, Register):
                        n = _esc(c_safe_name(val.name))
                        candidates.pop(n, None)
                        candidates.pop(gep_root.get(n), None)
                    if isinstance(val, MemoryRef):
                        # MemoryRef-value = "store inhoud/doel van ...":
                        # is_addr_of -> het adres zelf; anders een load van
                        # het veld — maar de internal-ref-regel is conservatief:
                        # elk MemoryRef-address dat een alloc of GEP-resultaat
                        # is, ontsnapt (de stored waarde verwijst ernaar).
                        va = getattr(val, 'address', None)
                        if isinstance(va, Register):
                            vn = _esc(c_safe_name(va.name))
                            candidates.pop(vn, None)
                            candidates.pop(gep_root.get(vn), None)

        # internal-ref-aanvulling (sexp-les, bewezen UAF): een LoadInst waarvan het
        # address een kandidaat-alloc is, kopieert bij STRUCT-allocs het ADRES
        # naar de load-dest (SELFHOST-300: load(struct_alloc) = adres, niet
        # veld 0). Gaat die load-dest naar een call/return/store, dan lekt het
        # adres van de alloc alsnog. Conservatief dempen.
        from noodlecore.nir.ast import LoadInst as _LoadInst
        load_src = {}
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, _LoadInst) and inst.dest \
                        and isinstance(inst.address, MemoryRef) \
                        and isinstance(inst.address.address, Register):
                    src_name = _esc(c_safe_name(inst.address.address.name))
                    if src_name in candidates:
                        load_src[c_safe_name(inst.dest.name)] = src_name
        if load_src:
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, ReturnInst):
                        val = getattr(inst, 'value', None)
                        if isinstance(val, Register):
                            candidates.pop(load_src.get(_esc(c_safe_name(val.name))), None)
                    elif isinstance(inst, CallInst):
                        for arg in inst.arguments:
                            if isinstance(arg, Register):
                                candidates.pop(load_src.get(_esc(c_safe_name(arg.name))), None)
                            elif isinstance(arg, MemoryRef) and isinstance(arg.address, Register):
                                candidates.pop(load_src.get(_esc(c_safe_name(arg.address.name))), None)
                    elif isinstance(inst, StoreInst):
                        val = inst.value
                        if isinstance(val, Register):
                            candidates.pop(load_src.get(_esc(c_safe_name(val.name))), None)

        # internal-ref-aanvulling 2: REASSIGN-menging verbieden — een kandidaat die
        # ooit een niet-alloc waarde toegewezen krijgt (call-result/foreign ptr)
        # is geen zuivere arena-waarde (ticket: geen menging per waarde).
        alloc_names = set(candidates.keys())
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    addr = inst.address
                    base = None
                    if isinstance(addr, Register):
                        base = _esc(c_safe_name(addr.name))
                    elif isinstance(addr, MemoryRef) and isinstance(addr.address, Register):
                        base = _esc(c_safe_name(addr.address.name))
                    if base in alloc_names and not getattr(addr, 'is_addr_of', False):
                        val = inst.value
                        # value=andere alloc = box-init (p -> punt_1): toegestaan;
                        # value=niet-alloc Register/Literal-expr = reassign -> dempen
                        if isinstance(val, Register):
                            vn = _esc(c_safe_name(val.name))
                            # call-result of param? demp bij twijfel: alles wat
                            # geen alloc is
                            vreg_names = set()
                            from noodlecore.nir.ast import AllocInst as _AI
                            for blk2 in func.blocks:
                                for i2 in blk2.instructions:
                                    if isinstance(i2, _AI) and i2.dest:
                                        vreg_names.add(_esc(c_safe_name(i2.dest.name)))
                            if vn not in vreg_names:
                                candidates.pop(base, None)
                        elif not isinstance(val, (Literal, type(None))):
                            candidates.pop(base, None)

        for n in getattr(self, '_scalar_promoted', set()):
            candidates.pop(n, None)
        for n in getattr(self, '_box_cleanup', set()):
            candidates.pop(n, None)

        return set(candidates.keys())

    # internal-ref (F8a): bewezen-pure inline accessors — in de gegenereerde C
    # zijn dit letterlijk `((int64_t*)(intptr_t)addr)[i] = val` (set) en
    # `return ((int64_t*)(intptr_t)addr)[i]` (get): geen allocator-aanroep,
    # geen retentie. Een arena-waarde als set/get-argument is daarom geen
    # escape, MITS het set-doel zelf dezelfde levensduur heeft (zie de
    # target-regel hieronder).
    _ARENA_PURE_CALLS = ("set", "get", "string_len", "string_length")

    def _detect_noodle_alloc_arena_cands(self, func, exclude_sites=()) -> set:
        """internal-ref (F8a, klasse-A): noodle_alloc-CallInst-dests als F2-arena-
        kandidaat. De bulk-allocatie van de structuur-scenario's loopt via
        alloc(n) -> noodle_alloc-CallInst (nc_to_nir lowering) en was daarmee
        onzichtbaar voor de AllocInst-scan hierboven.

        Zelfde bewijsregels als _detect_arena_candidates, aangevuld met:
        - PURE-CALL-whitelist: set/get (bewijs: _ARENA_PURE_CALLS hierboven).
          set-doel (arg0) moet zelf family-lid zijn (arena/carrier) — een
          arena-waarde in een heap-array of global met langere levensduur
          dempt (dangling na return).
        - noodle_free/noodle_realloc op een family-lid = regime-conflict
          (arena-geheugen mag niet via heap-free vrijkomen): demp.
        - loop-arena-sites (internal-ref site_map) blijven buiten F2: het
          per-iteratie regime wint (R6-scheiding, geen menging).
        - carrier-boxes: de `let x = noodle_alloc(..)`-idiom kopieert de
          CallInst-dest eerst in een 8-byte box (store [%x], %t) en leest hem
          daarna via load (arg-temporaries). Boxes die een family-waarde
          houden tellen als family (zelfde functie-levensduur).
        Conservatief: bij twijfel dempen; vlag UIT = byte-identiek.

        internal-ref guard-knop: NC_F8A=0 schakelt klasse-A volledig uit (deze
        detector geeft leeg terug -> geen noodle_alloc-site krijgt
        function-scope-arena-levensduur). NOO-4133 (30dec): interne boom
        (noodle-lang nc_to_c.py :6516) heeft default "0" sinds NOO-3787
        (18dec): de F8c-flip 17a8efd53 liet klasse-A meedraaien in elke
        default-build terwijl de gecertificeerde 12-vlag-vorm (NOO-2560
        gates + 24u-soak) expliciet NC_F8A=0 zette. Bewezen defectklasse:
        free() op arena-binnen-pointer -> SIGABRT "pointer being freed was
        not allocated" (intern bewezen op q18, 3/3 deterministisch; publiek
        bewezen 30dec: mini met NC_F8A=0 + name-deref-fix -> SIGABRT in
        noodle_free <- ndb_rs_free_pooled <- ndb_free_resultset <-
        ndb750_exec_insert_select <- warmup). Het transportgat: deze
        default is nooit meegenomen in de content-port. Default "1" hier
        was dus het oude internal-ref-gedrag; gespiegeld aan intern:
        klasse-A is opt-in (NC_F8A=1) tot de detector cast-escape en
        cross-TU lifetime sound zijn (oorspronkelijke NOO-3284-afspraak).
        NC_LEGACY=1 blijft de noodrem.
        """
        if os.environ.get("NC_F8A", "0") != "1":
            return set()
        from noodlecore.nir.ast import (AllocInst, GEPInst, StoreInst,
            LoadInst, Register, MemoryRef, Literal, CallInst, ReturnInst)

        vr = getattr(self, '_var_rename', {}) or {}

        def esc(n):
            return vr.get(n, n)

        def rn(x):
            if isinstance(x, Register):
                return esc(c_safe_name(x.name))
            if isinstance(x, MemoryRef) and isinstance(x.address, Register):
                return esc(c_safe_name(x.address.name))
            return None

        # -- verzamel noodle_alloc-dests (klasse-A kandidaten) --------------
        cands = set()
        call_fn = {}  # dest-name -> functienaam van de producerende call
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst) and inst.dest:
                    fn = getattr(inst.function, "name", "")
                    dn = esc(c_safe_name(inst.dest.name))
                    call_fn[dn] = fn
                    if fn == "noodle_alloc":
                        nm = esc(c_safe_name(inst.dest.name))
                        if nm not in set(exclude_sites or ()):
                            cands.add(nm)
        if not cands:
            return set()

        # GEP-roots/transitiviteit + gep-dests, zoals F2
        gep_root = {}
        gep_dests = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, GEPInst) and inst.dest:
                    gep_dests.add(esc(c_safe_name(inst.dest.name)))
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, GEPInst) and inst.dest:
                    b = rn(inst.base_ptr)
                    if b is None:
                        continue
                    root = gep_root.get(b, b if b in cands else None)
                    if root:
                        gep_root[esc(c_safe_name(inst.dest.name))] = root

        params = set()
        for p in func.parameters:
            params.add(esc(c_safe_name(p.register.name)))
        globals_ = set(getattr(self, '_module_global_names', set()) or set())
        allocinst_dests = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst) and inst.dest:
                    allocinst_dests.add(esc(c_safe_name(inst.dest.name)))

        # family = cands + carriers + aliases; aliases wijzen naar hun root
        aliases = {}
        carriers = set()

        def root_of(n, _seen=None):
            if _seen is None:
                _seen = set()
            while n in aliases and n not in _seen:
                _seen.add(n)
                n = aliases[n]
            return n

        def in_family(n):
            if n is None:
                return False
            if n in cands or n in carriers:
                return True
            r = root_of(n)
            return r in cands

        changed = True
        while changed:
            changed = False
            # (a) alias/carrier-groei
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, StoreInst):
                        base = rn(inst.address)
                        v = inst.value
                        vn = rn(v) if isinstance(v, Register) else None
                        if vn is not None and in_family(vn):
                            # kopieer family-waarde in box/slot; de box wordt
                            # alias naar de root zodat dempen later bij de
                            # echte cand uitkomt (arg-temporaries keten)
                            if base is None:
                                continue
                            if base in params or base in globals_:
                                r = root_of(vn)
                                if r in cands:
                                    cands.discard(r)
                                    changed = True
                            elif base in gep_dests:
                                rt = gep_root.get(base)
                                if rt is None or rt not in cands:
                                    # heap-structveld van niet-arena alloc:
                                    # leeft langer dan de arena -> demp
                                    r = root_of(vn)
                                    if r in cands:
                                        cands.discard(r)
                                        changed = True
                                else:
                                    if base not in carriers:
                                        carriers.add(base)
                                    changed = True
                            else:
                                # 8-byte box of arena-slot: carrier/family
                                if base not in carriers and base not in cands:
                                    carriers.add(base)
                                    changed = True
                                if base not in aliases and vn in cands:
                                    aliases[base] = vn
                                    changed = True
                                elif base not in aliases:
                                    aliases[base] = root_of(vn)
                                    changed = True
                        elif isinstance(v, MemoryRef):
                            vb = rn(v)
                            if vb is not None and in_family(vb):
                                # adres-of-load van family-waarde lekt
                                r = root_of(vb)
                                if r in cands:
                                    cands.discard(r)
                                    changed = True
                    elif isinstance(inst, LoadInst) and inst.dest:
                        src_b = rn(inst.address)
                        if src_b is not None and (src_b in carriers or src_b in cands):
                            dn = esc(c_safe_name(inst.dest.name))
                            if dn not in aliases and dn not in cands:
                                aliases[dn] = src_b if src_b in cands else root_of(src_b)
                                changed = True
                    elif isinstance(inst, GEPInst) and inst.dest:
                        b = rn(inst.base_ptr)
                        if b is not None and in_family(b):
                            dn = esc(c_safe_name(inst.dest.name))
                            if dn not in aliases and dn not in cands:
                                aliases[dn] = root_of(b)
                                changed = True
                    elif isinstance(inst, BitcastInst) and inst.dest:
                        # internal-ref: bitcast kopieert de waarde puur — dest
                        # is een alias van de source. nc_to_nir verlaagt
                        # `let x: *T = alloc(..)`-idoemen tot
                        # noodle_alloc-dest -> BitcastInst -> store-in-box;
                        # zonder deze tak brak de family-flow op die cast
                        # (ndb1228_scan_statement sctx: noodle_free(load
                        # [sctx]) zag geen family-lid -> kandidaat niet
                        # gedempt -> arena-waarde door noodle_free =
                        # malloc_vreport abort, bewezen internal-ref/internal-ref).
                        sv = rn(getattr(inst, "value", None))
                        if sv is not None and in_family(sv):
                            dn = esc(c_safe_name(inst.dest.name))
                            if dn not in aliases and dn not in cands:
                                aliases[dn] = root_of(sv)
                                changed = True
            # (b) escape-checks
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, ReturnInst):
                        rv = rn(getattr(inst, "value", None))
                        if rv is not None and in_family(rv):
                            r = root_of(rv)
                            if r in cands:
                                cands.discard(r)
                                changed = True
                    elif isinstance(inst, CallInst):
                        fn = getattr(inst.function, "name", "")
                        dn = esc(c_safe_name(inst.dest.name)) if inst.dest else None
                        if dn is not None and dn in cands and fn != "noodle_alloc":
                            # dest hergebruikt door andere call (reassign):
                            # regime-menging -> demp
                            cands.discard(dn)
                            changed = True
                        if fn in ("noodle_free", "noodle_realloc"):
                            for arg in (inst.arguments or ()):
                                an = rn(arg) if isinstance(arg, Register) else None
                                if an is not None and in_family(an):
                                    r = root_of(an)
                                    if r in cands:
                                        cands.discard(r)
                                        changed = True
                            continue
                        pure = fn in self._ARENA_PURE_CALLS
                        args = list(inst.arguments or ())

                        # get-resultaat van een family-slot is een alias van
                        # de slot-waarde (over-approximatie: int-reads tellen
                        # ook als family -> sound, hoogstens minder optimalisatie)
                        if fn == "get" and dn is not None and args:
                            a0 = rn(args[0])
                            if a0 is not None and in_family(a0) \
                                    and dn not in aliases and dn not in cands:
                                aliases[dn] = root_of(a0)
                                changed = True

                        for k, arg in enumerate(args):
                            if isinstance(arg, Register):
                                an = rn(arg)
                                if an is None or not in_family(an):
                                    continue
                                if pure and fn == "set" and k == 0:
                                    # set-doel: family-lid is prima (zelfde
                                    # levensduur); escape van de waarde loopt
                                    # via de val-arg (k>0), niet via het doel
                                    continue
                                if pure:
                                    # set val/idx-arg of get-arg: alleen dempen
                                    # als de waarde in een NIET-family doel
                                    # landt (set k>0) — get leest alleen
                                    if fn == "set":
                                        a0 = rn(args[0]) if args else None
                                        if a0 is None or not in_family(a0):
                                            r = root_of(an)
                                            if r in cands:
                                                cands.discard(r)
                                                changed = True
                                    continue
                                r = root_of(an)
                                if r in cands:
                                    cands.discard(r)
                                    changed = True
                            elif isinstance(arg, MemoryRef):
                                ab = rn(arg)
                                if ab is not None and in_family(ab):
                                    # &family of load-door-family heen:
                                    # conservatief ontsnappend (ook bij pure)
                                    r = root_of(ab)
                                    if r in cands:
                                        cands.discard(r)
                                        changed = True

        for n in getattr(self, '_scalar_promoted', set()):
            cands.discard(n)
        for n in getattr(self, '_box_cleanup', set()):
            cands.discard(n)
        return set(cands)

    def _emit_function(self, func: Function):
        """Generate a complete C function."""
        # Skip stub functions — C runtime provides these.
        # BUT: only strip if the function has no NIR body (no blocks/instructions).
        # If the NC source provides its own implementation, always emit it.
        raw_name = func.name
        has_body = len(func.blocks) > 0 and any(
            hasattr(b, 'instructions') and len(b.instructions) > 0
            for b in func.blocks
        ) if hasattr(func, 'blocks') else False
        if raw_name in STRIP_STUBS and not has_body:
            self._emit(f'// STRIPPED: {raw_name} (provided by C runtime)')
            return

        # Reset per-function state
        self._current_func = func  # internal-ref (F8b): voor peephole single-use-guard
        self.var_types = self._infer_types(func)
        # internal-ref: expliciet getypeerde pointer-params (*int8 / *int64 etc.) — hun
        # VALUE bij call-arg/load is de pointer zelf (bitcast), NOOIT *param (container-
        # semantiek geldt alleen voor allocs). Zonder dit wordt bij doorgeven aan een
        # callee de pointer gederef'd → callee krijgt field-0 als 'buf'.
        self._typed_ptr_params = set()
        self._typed_ptr_values = set()  # NOO-3455: temps die een getypeerde ptr-param-waarde (adres) houden
        from noodlecore.nir.ast import PrimitiveTypeNode, PrimitiveType
        for p in func.parameters:
            if hasattr(p, 'type') and hasattr(p.type, 'pointee_type'):
                self._typed_ptr_params.add(self._local_var(p.register.name))
        self._declared_as_ptr = set()  # SELFHOST-036 Phase 3: vars declared as int64_t*
        self._declared_locals = set()
        self._gep_source = {}  # Phase 5b: reset NoodleDB GEP tracking per function
        self._handle_vars = set()  # C-Rev2: reset handle flow tracking per function
        self._alloc_result_vars = set()  # BUG-1: track alloc return values for memref reassign
        self._box_cleanup_demoted = set()  # internal-ref: reset demoted boxen per functie
        # OPT-002: typed array element tracking — map var_name → C element type string
        self._typed_array_elems: dict = {}  # e.g. {'t1': 'double', 't3': 'int32_t'}
        # OPT-002: typed GEP result tracking — map gep_dest → C element type string
        self._typed_gep_elems: dict = {}   # e.g. {'gep2': 'double'}
        self._null_init_memrefs = set()  # BUG-1: track NULL-init'd memrefs needing reassign
        self._handle_alias = {}   # C-Rev2: reset handle alias map per function
        self._ptr_temporaries = set()  # Track temporaries that should be int64_t*

        # SIMD-FIX: Register float-typed pointer parameters so GEP/Load/Store
        # use *(float*) instead of *(int64_t*), enabling clang auto-vectorization.
        self._float_ptr_vars = set()
        from noodlecore.nir.ast import PrimitiveTypeNode, PrimitiveType
        for p in func.parameters:
            pname = self._local_var(p.register.name)
            if hasattr(p, 'type') and hasattr(p.type, 'pointee_type'):
                pt = p.type.pointee_type
                if isinstance(pt, PrimitiveTypeNode) and hasattr(pt, 'primitive'):
                    if pt.primitive == PrimitiveType.F32:
                        self._typed_array_elems[pname] = 'float'
                        self._float_ptr_vars.add(pname)
                    elif pt.primitive == PrimitiveType.F64:
                        self._typed_array_elems[pname] = 'double'

        # OPT-006: Stack promotion — 8-byte allocs used only for scalar store/load
        # (no GEP base, no call arg) are promoted to stack variables.
        # This fixes the OpenMP data race (heap pointers are shared between threads).
        self._scalar_promoted = self._detect_scalar_promotion_candidates(func)
        # internal-ref: auto-cleanup boxen — 8-byte memref-boxen waarvan het adres
        # nooit ontsnapt (geen GEP-base, geen directe call-arg, geen return,
        # geen &box store) krijgen __attribute__((cleanup)) zodat elke return
        # het box bevrijdt. Dekt de codegen-box-lekken (ASAN 25K-fuzz: ~70KB
        # in ndb_exec_select/exec_static_type_error boxen).
        self._box_cleanup = self._detect_box_cleanup_candidates(func)

        # internal-ref (F2): arena-kandidaten bepalen — alleen bij NC_ARENA=1.
        # Bij vlag UIT blijft dit veld leeg en draait geen enkele extra
        # analyse (vroege return in _arena_enabled).
        if self._arena_enabled():
            self._arena_cands = self._detect_arena_candidates(func)
        else:
            self._arena_cands = set()

        # internal-ref (F3): inline-kandidaten — alleen bij NC_INLINE=1.
        # Escape-analyse-pass (passes/escape_analysis.py, Task 3.1) bepaalt
        # per alloc of het adres bewijsbaar binnen de functie blijft.
        # Bij vlag UIT: geen pass, lege map, byte-identieke output.
        # Nooit dubbel regime: arena-kandidaten blijven arena (F2 wint),
        # box-cleanup blijft internal-ref.
        self._inline_cands: dict = {}
        if self._inline_enabled():
            try:
                from passes.escape_analysis import analyse_function as _ea
                _ea_res = _ea(func)
                for _n in _ea_res.non_escaping:
                    if _n in getattr(self, '_arena_cands', set()):
                        continue  # F2-regime wint (geen menging per waarde)
                    if _n in getattr(self, '_box_cleanup', set()):
                        continue  # internal-ref-regime wint
                    if _n in getattr(self, '_scalar_promoted', set()):
                        continue  # al stack-promoted (OPT-006)
                    _sz = _ea_res.sizes.get(_n, 0)
                    if _sz > 0 and _sz % 8 == 0 and _sz <= 512:
                        # stack-array-limiet: 512 B (64 slots) per waarde;
                        # grotere buffers blijven heap (geen stack-blowup).
                        self._inline_cands[_n] = _sz
            except Exception:
                self._inline_cands = {}  # conservatief: pass mag nooit breken

        fname = self._overload_fname(func)
        self.current_func_name = fname
        ret_type = self._func_return_type(func)
        self._current_ret_type = ret_type  # SELFHOST-362: for void return fix

        # Collect all allocas (pre-pass)
        all_allocs = []
        all_instrs = []
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst):
                    all_allocs.append(inst)
                else:
                    all_instrs.append(inst)

        # Build set of names that are functions (not variables) to avoid shadowing
        _func_name_set = set()
        for name in STANDARD_RUNTIME:
            _func_name_set.add(c_safe_name(name))
        for name in RENAME_MAP:
            _func_name_set.add(c_safe_name(name))
        for name in RUNTIME_RENAME_MAP:
            _func_name_set.add(c_safe_name(name))
        for name in self._defined_func_names:
            _func_name_set.add(c_safe_name(name))
        # NOO-3455 (5dec): ook namen die in DEZE functie als callee voorkomen
        # (reverse.nc `let chars = s.chars()` -> `chars(s)` met fn chars uit een
        # niet-ge-use module: onbekend extern). De lokale alloc `chars` kreeg geen
        # _v_-rename -> C-local schaduwde de functie: oud pad castte de local
        # naar fnptr (compile-groen, aanroep van een niet-geinitialiseerde int64 =
        # stil runtime-defect), nu 'called object type int64_t'. Met rename is
        # `chars(..)` de functie en `_v_chars` de lokale.
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst):
                    _fo = getattr(inst, 'function', None)
                    _cn = _fo.name if isinstance(_fo, (GlobalSymbol, Register)) else (_fo if isinstance(_fo, str) else None)
                    if _cn:
                        _func_name_set.add(c_safe_name(_cn))
        
        # Build variable rename map for allocs AND params that shadow function names
        self._var_rename: Dict[str, str] = {}

        # Populate parameter name set for the current function (parameter-shadow codegen fix).
        # We track BOTH the original c_safe name AND any renamed (_v_ prefixed) variant so
        # that _gen_call can detect a parameter used as a callback regardless of renaming.
        self._current_func_params: Set[str] = set()
        for param in func.parameters:
            pname = c_safe_name(param.register.name)
            self._current_func_params.add(pname)
            if pname in _func_name_set:
                self._var_rename[pname] = f'_v_{pname}'
                self._current_func_params.add(f'_v_{pname}')
        # NOO-4133: shadow-rename (_v_-prefix) van een getypeerde pointer-param
        # brak de value-tak. _typed_ptr_params is bij functie-entry gevuld met
        # de PRE-rename naam (name), maar de load-generator checkt de
        # POST-rename naam (_v_name) en valt door naar de deref-tak:
        # ld = *_v_name leest de eerste 8 bytes van de string als 'pointer'
        # (bewijs: ndb_set_coldef cd.name kreeg "id INTEG" = ASCII
        # 0x4745544e49206469, ASan-SEGV in ndb_exec_create_table). Multi-TU
        # (intern) heeft de fn-botsing niet, single-TU publiek wél.
        # Both-variants, zelfde patroon als _current_func_params hierboven.
        for param in func.parameters:
            _pn = c_safe_name(param.register.name)
            _rn = self._var_rename.get(_pn)
            if _rn and _pn in self._typed_ptr_params:
                self._typed_ptr_params.add(_rn)
        # NOO-3455 (5dec): params/allocs die als WAARDE gelezen worden (load,
        # call-argument, store-value) — nooit als callee. De NIR is ambigu voor
        # een naam die zowel functie als param is (`fn sum(t, column: string)` +
        # `fn column(..)`: `column(t, column)` wordt `call @column` GlobalSymbol,
        # identiek aan een callback `compare(1,2)` met param `compare`). De
        # parameter-shadow-heuristiek in _gen_call maakte van de echte
        # functie-aanroep een fnptr-call via `&column` (de string-param) ->
        # cc-fout (table.nc 5x) en op runtime een string als functie. Regel: een
        # param/lokale die ergens in de functie als waarde wordt gebruikt, is
        # data -> callee is de functie (direct call).
        self._names_used_as_value: Set[str] = set()
        for block in func.blocks:
            for inst in block.instructions:
                for attr in list(getattr(inst, '__dataclass_fields__', {}).keys()):
                    if attr in ('function', 'result', 'line', 'no_load'):
                        continue
                    if attr == 'address' and type(inst).__name__ == 'StoreInst':
                        continue  # toewijzing aan de naam is geen waarde-lezing
                    val = getattr(inst, attr, None)
                    vals = val if isinstance(val, list) else [val]
                    for v in vals:
                        rn = getattr(v, 'name', None) if isinstance(v, Register) else None
                        if rn is None and isinstance(v, MemoryRef) and isinstance(getattr(v, 'address', None), Register):
                            rn = v.address.name
                        if rn:
                            self._names_used_as_value.add(c_safe_name(rn))

        # Clear and populate local variable name set for the current function (local-variable-shadow codegen fix).
        # We track both original c_safe name AND any renamed (_v_ prefixed) variant so that _gen_call can detect
        # a local variable shadowing a function name regardless of renaming.
        self._current_local_vars: Set[str] = set()
        for alloc in all_allocs:
            if alloc.dest:
                aname = c_safe_name(alloc.dest.name)
                if aname in _func_name_set:
                    self._var_rename[aname] = f'_v_{aname}'

        # OPT-006 FIX: update _scalar_promoted with renamed variants
        # If 'sum' is renamed to '_v_sum', the promotion check at emit time
        # sees '_v_sum' but _scalar_promoted has 'sum' → promotion silently skipped.
        if hasattr(self, '_scalar_promoted') and self._scalar_promoted:
            for orig, renamed in self._var_rename.items():
                if orig in self._scalar_promoted:
                    self._scalar_promoted.add(renamed)

        # Apply renames to var_types so lookups use the renamed keys
        for orig, renamed in self._var_rename.items():
            if orig in self.var_types:
                self.var_types[renamed] = self.var_types[orig]

        # internal-ref (route A): loop-scope-arena's — alleen bij NC_ARENA=1.
        # Breidt F2 uit naar noodle_alloc-CallInsts in lustemp met bewezen
        # iteratie-gebonden levensduur (reset per ronde; scrub-bewijs vereist
        # voor holder-arrays). Bij vlag UIT: geen pass, byte-identiek.
        self._loop_arenas = None
        if self._arena_enabled():
            try:
                from passes.loop_arena import analyse as _la
                self._loop_arenas = _la(
                    func,
                    arena_cands=getattr(self, '_arena_cands', set()),
                    box_cleanup=getattr(self, '_box_cleanup', set()),
                    rename=self._var_rename,
                )
            except Exception:
                self._loop_arenas = None  # pass mag nooit breken

            # internal-ref (F8a, klasse-A): noodle_alloc-CallInst-dests die de
            # F2-escape-bewijzen halen worden óók arena-kandidaten (push in
            # de function-scope __nc_arena, cleanup per return). Sites die de
            # loop-arena pass al heeft geclaimd (per-iteratie reset) blijven
            # buiten F2: geen menging, sterkste regime wint.
            try:
                _excl = set(getattr(getattr(self, '_loop_arenas', None),
                                   'site_map', {}) or {})
                _kl = self._detect_noodle_alloc_arena_cands(
                    func, exclude_sites=_excl)
                if _kl:
                    self._arena_cands = set(
                        getattr(self, '_arena_cands', set())) | _kl
                    self._arena_klasse_a = _kl
            except Exception:
                pass  # pass mag nooit breken

        # Parameters — Fase C: type-aware signatures
        # SELFHOST-041 ORIGINEEL: "always flat int64_t" — maar dat brak array params.
        # Fase C: als een param als array (GEP base) wordt gebruikt, declareer als int64_t*.
        # Dit lost het "incompatible pointer to integer" compile error op.
        param_strs = []
        ptr_param_names = set()  # Track which params are int64_t*
        # NOO-3455 (5dec, poort-4): NIET opnieuw initialiseren — _emit_function vult
        # deze set al met ELKE getypeerde pointer-param (PointerType.pointee_type).
        # De `= set()` hier wiste die, waarna int64*/struct*-params weer via het
        # container-pad als *param werden gelezen: gc_alloc `obj.type_info = type_info`
        # -> `ld = *type_info` met type_info == null -> SEGV in ELKE list_new/dict_new.
        self._typed_ptr_params: Set[str] = getattr(self, '_typed_ptr_params', None) or set()
        for param in func.parameters:
            pname = self._local_var(param.register.name)
            # Fase C: check of deze param een pointer/array is via var_types
            ptype = 'int64_t'
            if self.var_types.get(pname) == 'ptr':
                # SIMD-FIX: use float*/double* for typed pointer parameters
                from noodlecore.nir.ast import PrimitiveTypeNode, PrimitiveType
                if hasattr(param, 'type') and hasattr(param.type, 'pointee_type'):
                    pt = param.type.pointee_type
                    if isinstance(pt, PrimitiveTypeNode) and hasattr(pt, 'primitive'):
                        if pt.primitive == PrimitiveType.F32:
                            ptype = 'float*'
                        elif pt.primitive == PrimitiveType.F64:
                            ptype = 'double*'
                        else:
                            ptype = 'int64_t*'
                    else:
                        ptype = 'int64_t*'
                else:
                    ptype = 'int64_t*'
                ptr_param_names.add(pname)
                if ptype != 'int64_t*':
                    # NOO-3455 (5dec): getypte pointer-param (double* a) die als WAARDE
                    # wordt opgeslagen (simd_ffi.nc ffi_vec8f_dot: args[i].f[11] = a)
                    # kreeg geen int64-coercie -> 'assigning to int64_t from double *'.
                    self._typed_ptr_params.add(pname)
            param_strs.append(f'{ptype} {pname}')
            # SELFHOST-046 FIX: register params as declared locals
            self._declared_locals.add(pname)
            if ptype == 'int64_t*':
                self._declared_as_ptr.add(pname)
                self._alloc_result_vars.add(pname)
            # C-Rev2: in NDB mode, mark params as handle vars so GEP tracking works
            if self.use_noodledb:
                self._declared_as_ptr.add(pname)
        
        # Add dummy params for overloaded functions (match forward declaration)
        max_params = self._func_param_counts.get(fname, len(func.parameters))
        while len(param_strs) < max_params:
            dummy_idx = len(param_strs)
            param_strs.append(f'int64_t _dummy_{dummy_idx}')

        params = ', '.join(param_strs) if param_strs else 'void'
        # internal-ref fase-1: niet-pub fn's worden static in pub-modules (main altijd pub)
        # internal-ref: pub(crate)-fns: hidden visibility i.p.v. static — het
        # symbool blijft binnen de crate linkbaar (use-route, 1 unit; separate
        # units met -fvisibility=hidden dylibs), maar wordt niet geëxporteerd.
        _vis_prefix = ''
        if getattr(self, '_module_has_pub', False) and fname not in getattr(self, '_pub_func_names', set()) \
                and fname not in ('main', '_noodle_main'):
            _vis_prefix = 'static '
        elif fname in getattr(self, '_crate_export_names', set()):
            _vis_prefix = '__attribute__((visibility("hidden"))) '
        self._emit(f'{_vis_prefix}{ret_type} {fname}({params}) {{')

        # internal-ref (F2): bij NC_ARENA=1 én arena-kandidaten in deze functie
        # openen we een scope-arena met cleanup-attribuut: elke return-pad
        # (ook early returns) geeft de scope vrij. Reset = bump-terug, geen
        # per-waarde free. Bij vlag UIT of geen kandidaten: nul emissie.
        self._arena_used = bool(getattr(self, '_arena_cands', set()))
        if self._arena_used:
            self._emit('    nc_arena __nc_arena;  // internal-ref scope-arena')
            self._emit('    nc_arena_init(&__nc_arena, 0);')
            self._emit('    nc_arena* __nc_arena_p __attribute__((cleanup(nc_arena_destroy_p))) = &__nc_arena;  // elke return geeft de blokken vrij')
            self._emit('    (void)__nc_arena_p;')

        # internal-ref (route A): loop-scope-arena's — per bewezen lus een
        # eigen arena, geïnitialiseerd op cap 0 (lazy eerste blok) en
        # vrijgegeven via cleanup bij elke return. Reset per ronde staat
        # vooraan in het header-blok (eerste iteratie: no-op na init).
        self._loop_arena_hdr: dict = {}  # header-label -> arena-naam
        _lap = getattr(self, '_loop_arenas', None)
        if _lap is not None and getattr(_lap, 'arenas', None):
            for _lname, _linfo in sorted(_lap.arenas.items()):
                self._emit(f'    nc_arena {_lname};  // internal-ref loop-scope-arena (header {_linfo["header_label"]})')
                self._emit(f'    nc_arena_init(&{_lname}, 0);')
                self._emit(f'    nc_arena* {_lname}_p __attribute__((cleanup(nc_arena_destroy_p))) = &{_lname};')
                self._emit(f'    (void){_lname}_p;')
                self._loop_arena_hdr[self._bb_label(_linfo['header_label'])] = _lname

        # Pre-pass: detect "return load(struct_alloc_var)" pattern
        # In flat_i64 C, *alloc_var reads field 0 (not the pointer itself).
        # When .nc code returns a struct var, the NIR says "return load(var)"
        # which reads field 0. We must return the alloc address instead.
        self._return_alloc_addrs: Dict[str, str] = {}
        self._struct_alloc_names: set = set()  # vars where load should return address, not field 0
        # SELFHOST-361: Track which struct_alloc vars have already been initialized
        # (first store = reassign pointer, subsequent stores = field stores)
        self._struct_reassign_done: set = set()
        self._byte_gep_results: set = set()  # GEP results pointing to byte-level (I8) elements
        self._struct_gep_elems: dict = {}  # GEP dest → struct element size (bytes)
        self._byte_value_vars: set = set()  # vars holding byte-level values (from char loads)
        load_of_alloc = {}  # load_dest_name -> addr_name

        # Pass 1: struct alloc vars — ONLY if used as GEP base
        # An alloc that only has stores/loads is a CONTAINER (stores a value in field 0).
        # An alloc used as GEP base is a STRUCT (has named fields accessed via GEP).
        # Only struct allocs need the "load returns address" fix.
        alloc_names = set()
        for alloc in all_allocs:
            if alloc.dest:
                aname = c_safe_name(alloc.dest.name)
                if aname in self._var_rename:
                    aname = self._var_rename[aname]
                alloc_names.add(aname)
        from noodlecore.nir.ast import GEPInst as _GEPInst
        gep_base_allocs = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, _GEPInst) and isinstance(inst.base_ptr, Register):
                    base_name = c_safe_name(inst.base_ptr.name)
                    if base_name in self._var_rename:
                        base_name = self._var_rename[base_name]
                    if base_name in alloc_names:
                        gep_base_allocs.add(base_name)
        # Pass 1b+: detect allocs that store CALL RESULTS — these are CONTAINERS, not structs.
        # Even if they have size > 8 and are used as GEP base, they hold a pointer to data
        # (like node = create_node(...)), not the data itself.
        from noodlecore.nir.ast import CallInst as _CallInst
        call_result_regs = set()  # Register names that are CallInst dests
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, _CallInst) and inst.dest:
                    cname = c_safe_name(inst.dest.name)
                    if cname in self._var_rename:
                        cname = self._var_rename[cname]
                    call_result_regs.add(cname)
        # Allocs that store a call result are containers (even if size > 8)
        _container_allocs = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    val_name = ''
                    if isinstance(inst.value, Register):
                        val_name = c_safe_name(inst.value.name)
                        if val_name in self._var_rename:
                            val_name = self._var_rename[val_name]
                    if val_name in call_result_regs:
                        # This store puts a call result somewhere
                        dest_name = ''
                        if isinstance(inst.address, Register):
                            dest_name = c_safe_name(inst.address.name)
                        elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                            dest_name = c_safe_name(inst.address.address.name)
                        if dest_name in self._var_rename:
                            dest_name = self._var_rename[dest_name]
                        if dest_name in alloc_names:
                            _container_allocs.add(dest_name)
        
        for alloc in all_allocs:
            if alloc.dest:
                aname = c_safe_name(alloc.dest.name)
                if aname in self._var_rename:
                    aname = self._var_rename[aname]
                size = 1
                if alloc.size is not None and isinstance(alloc.size, Literal):
                    size = int(alloc.size.value) if alloc.size.value else 1
                # Exclude containers (allocs storing call results) from struct allocs.
                # A container holds a POINTER to data (e.g., node = array_get(arr, i)),
                # so *container reads the pointer value (correct). A data struct holds
                # the struct itself, so *struct reads field 0 (wrong — need address).
                #
                # SELFHOST-300: threshold verlaagd van size > 8 naar size >= 8.
                # Allocs met size=8 kunnen ook struct pointers vasthouden
                # (let func = SomeStruct{...} waar let-alloc size=8 krijgt).
                # Deze worden later herkend via _struct_source_allocs tracking.
                #
                # DEEP-COPY FIX (30jul): Als alloc_type een StructType is, is dit
                # een directe struct alloc — geen container. Voeg toe ongeacht
                # _container_allocs, want een struct die een call result ontvangt
                # (zoals `let p: Point = make_point()`) moet nog steeds als struct
                # worden behandeld voor GEP access (direct, niet via *p).
                has_struct_type = hasattr(alloc, 'alloc_type') and alloc.alloc_type and \
                    type(alloc.alloc_type).__name__ == 'StructType'
                if size >= 8 and aname in gep_base_allocs and \
                   (has_struct_type or aname not in _container_allocs):
                    # internal-ref drager 2: 8-byte PointerType-allocs (fix3
                    # pointer-let-boxen) zijn géén struct-allocs. Ze houden een
                    # pointer in de box; load moet de inhoud lezen (zie
                    # _gen_load internal-ref-tak), niet het adres teruggeven.
                    if aname in getattr(self, '_ptr_box_allocs', set()):
                        pass
                    else:
                        self._struct_alloc_names.add(aname)

        # Pass 1c: track allocs that are "sources" for struct vars.
        # Pattern: StoreInst(struct_var, source_alloc) where struct_var is a GEP base.
        # These source allocs should return their address (like struct allocs),
        # because the destination needs a pointer to the struct data.
        self._struct_source_allocs: set = set()
        # Build reverse map: which alloc names store to which dest names
        source_to_dest = {}  # source_name -> set of dest_names
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    # Get dest name (Register or MemoryRef)
                    dest_name = ''
                    if isinstance(inst.address, Register):
                        dest_name = c_safe_name(inst.address.name)
                    elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                        dest_name = c_safe_name(inst.address.address.name)
                    if dest_name and dest_name in self._var_rename:
                        dest_name = self._var_rename.get(dest_name, dest_name)
                    # Get source name  
                    src_name = ''
                    if isinstance(inst.value, Register):
                        src_name = c_safe_name(inst.value.name)
                    if src_name and src_name in self._var_rename:
                        src_name = self._var_rename.get(src_name, src_name)
                    # Track source -> dest mapping
                    if src_name and dest_name and src_name != dest_name:
                        if src_name not in source_to_dest:
                            source_to_dest[src_name] = set()
                        source_to_dest[src_name].add(dest_name)
        # If a source alloc is stored into a GEP-base dest (struct pointer), it's a struct source
        # SELFHOST-300: threshold verlaagd van src_size > 8 naar src_size >= 8,
        # omdat allocs met size=8 ook struct pointers kunnen vasthouden.
        # Daarnaast: als de source al in _struct_alloc_names staat (herkend als struct),
        # wordt het ook als source toegevoegd ongeacht size.
        for src_name, dests in source_to_dest.items():
            if src_name in alloc_names:  # Only for alloc vars
                # Check if source is a real struct (size >= 8), not a tiny scalar
                src_size = 1
                for alloc in all_allocs:
                    if alloc.dest:
                        aname = c_safe_name(alloc.dest.name)
                        if aname in self._var_rename:
                            aname = self._var_rename[aname]
                        if aname == src_name and alloc.size and isinstance(alloc.size, Literal):
                            src_size = int(alloc.size.value) if alloc.size.value else 1
                            break
                # SELFHOST-300: accept size >= 8 OF als source al herkend is als struct alloc
                is_struct_source = (src_size >= 8 or src_name in self._struct_alloc_names)
                if is_struct_source:
                    # internal-ref drager 2: fix3 pointer-let-boxen zijn geen
                    # struct-sources (load moet box-inhoud lezen, niet adres).
                    if src_name in getattr(self, '_ptr_box_allocs', set()):
                        continue
                    for d in dests:
                        if d in gep_base_allocs:  # Dest is used as GEP base → struct pointer
                            self._struct_source_allocs.add(src_name)
                            break

        # Pass 1d (SELFHOST-300): herken allocs die een struct pointer ontvangen van een
        # struct source/alloc en zélf als GEP base worden gebruikt.
        # Patroon: store(let_alloc, struct_source_alloc), dan GEP(let_alloc).
        # Deze let_allocs moeten in _struct_alloc_names omdat load(let_alloc) de
        # pointer moet teruggeven, niet field 0.
        for src_name, dests in source_to_dest.items():
            if src_name in self._struct_source_allocs or src_name in self._struct_alloc_names:
                for d in dests:
                    if d in gep_base_allocs and d not in _container_allocs:
                        # internal-ref drager 2: fix3 pointer-boxen geen struct-alloc
                        if d in getattr(self, '_ptr_box_allocs', set()):
                            continue
                        self._struct_alloc_names.add(d)

        # Pass 1f (internal-ref): herken "boxed struct vars" — allocs (size 8) die een
        # pointer naar een struct-BUFFER vasthouden:  store [p1], %point_1
        # (init) en copy-stores  store [p2], %p1  (p1 zelf boxed).
        # Deze vars bevatten de buffer-pointer in hun box: load/GEP/store moeten
        # door de box deref'er'en, en copy-stores klonen de buffer (shallow:
        # top-level value-copy, geneste pointer-velden gedeeld — Python-pariteit).
        if not hasattr(self, '_boxed_struct_vars'):
            self._boxed_struct_vars = set()
        if not hasattr(self, '_boxed_buf_size'):
            self._boxed_buf_size = {}
        _buf_allocs = set()
        for alloc in all_allocs:
            if alloc.dest:
                _an = c_safe_name(alloc.dest.name)
                if _an in self._var_rename:
                    _an = self._var_rename[_an]
                _sz = 1
                if alloc.size is not None and isinstance(alloc.size, Literal):
                    _sz = int(alloc.size.value) if alloc.size.value else 1
                if _sz > 8 and _an in gep_base_allocs:
                    _buf_allocs.add(_an)
                    self._boxed_buf_size[_an] = _sz
        _boxed = set()
        _changed = True
        while _changed:
            _changed = False
            for block in func.blocks:
                for inst in block.instructions:
                    if not isinstance(inst, StoreInst):
                        continue
                    _dst = ''
                    if isinstance(inst.address, Register):
                        _dst = c_safe_name(inst.address.name)
                    elif isinstance(inst.address, MemoryRef) and isinstance(inst.address.address, Register):
                        _dst = c_safe_name(inst.address.address.name)
                    if _dst and _dst in self._var_rename:
                        _dst = self._var_rename.get(_dst, _dst)
                    _src = ''
                    if isinstance(inst.value, Register):
                        _src = c_safe_name(inst.value.name)
                        if _src in self._var_rename:
                            _src = self._var_rename.get(_src, _src)
                    if (not _dst or not _src or _dst == _src
                            or _dst not in alloc_names or _dst in _container_allocs):
                        continue
                    if ((_src in _buf_allocs or _src in _boxed)
                            and _dst not in _boxed):
                        _boxed.add(_dst)
                        self._boxed_buf_size[_dst] = self._boxed_buf_size.get(_src, 16)
                        _changed = True
        self._boxed_struct_vars |= _boxed
        # Boxed vars zijn GEEN directe struct-allocs: load/GEP moeten deref'en.
        self._struct_alloc_names -= _boxed
        self._struct_source_allocs -= _boxed

        # internal-ref (F8b): struct-get-direct decl-box-skip (NC_STRUCT_GET_DIRECT=1)
        self._struct_get_direct_analyze(func, all_allocs)

        # internal-ref (F8b) lever 4: pool-inline slot-layout (NC_STRUCT_POOL_INLINE=1)
        self._pool_inline_analyze(func, all_allocs)

        # Pass 2: parameters used as GEP base are struct pointers
        # In NIR/LLVM: load(struct_ptr_param) means "pass the pointer", not "read field 0"
        self._param_names: set = set()
        for param in func.parameters:
            pname = c_safe_name(param.register.name)
            if pname in self._var_rename:
                pname = self._var_rename[pname]
            self._param_names.add(pname)
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, _GEPInst) and isinstance(inst.base_ptr, Register):
                    base_name = c_safe_name(inst.base_ptr.name)
                    if base_name in self._var_rename:
                        base_name = self._var_rename[base_name]
                    if base_name in self._param_names:
                        self._struct_alloc_names.add(base_name)

        # Pass 2b: collect all GEP result destination names
        # These variables hold ADDRESSES (pointer to struct field).
        # When used with & (is_addr_of), they should return their VALUE, not &value.
        self._gep_result_names: set = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, _GEPInst) and inst.dest:
                    gname = c_safe_name(inst.dest.name)
                    if gname in self._var_rename:
                        gname = self._var_rename[gname]
                    self._gep_result_names.add(gname)

        # Pass 2c: propagate byte-level detection to store targets
        # If a GEP result X is loaded as *(char*)X (byte-level), and the same X
        # is used as a store address, the store must also be byte-level.
        # Also detect: if stored value came from a byte-level load of a GEP result.
        _byte_gep_from_load: set = set()  # vars that held byte-level loaded values
        for block in func.blocks:
            for inst in block.instructions:
                # Track which loads produce byte-level values
                if isinstance(inst, LoadInst) and inst.dest:
                    addr_name = ''
                    if isinstance(inst.address, Register):
                        addr_name = c_safe_name(inst.address.name)
                    elif isinstance(inst.address, MemoryRef) and inst.address.address and isinstance(inst.address.address, Register):
                        addr_name = c_safe_name(inst.address.address.name)
                    if addr_name and addr_name in self._byte_gep_results:
                        dest_name = c_safe_name(inst.dest.name)
                        if dest_name in self._var_rename:
                            dest_name = self._var_rename[dest_name]
                        _byte_gep_from_load.add(dest_name)
        # Now find stores where the ADDRESS is a GEP result that wasn't marked byte-level,
        # but the VALUE came from a byte-level load — mark the address as byte-level too
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst) and inst.address:
                    addr_name = ''
                    if isinstance(inst.address, Register):
                        addr_name = c_safe_name(inst.address.name)
                    elif isinstance(inst.address, MemoryRef) and inst.address.address and isinstance(inst.address.address, Register):
                        addr_name = c_safe_name(inst.address.address.name)
                    if not addr_name:
                        continue
                    if addr_name in self._var_rename:
                        addr_name = self._var_rename[addr_name]
                    # Check if value came from a byte-level load
                    val_name = ''
                    if isinstance(inst.value, Register):
                        val_name = c_safe_name(inst.value.name)
                    if val_name in self._var_rename:
                        val_name = self._var_rename[val_name]
                    if val_name and val_name in _byte_gep_from_load:
                        # Value is byte-level, so the store address is also byte-level
                        if addr_name in self._gep_result_names and addr_name not in self._byte_gep_results:
                            self._byte_gep_results.add(addr_name)

        # Pass 3: build load_of_alloc map
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, LoadInst) and inst.dest:
                    dest_name = c_safe_name(inst.dest.name)
                    if isinstance(inst.address, MemoryRef) and inst.address.address is not None and isinstance(inst.address.address, Register):
                        load_of_alloc[dest_name] = c_safe_name(inst.address.address.name)
                    elif isinstance(inst.address, Register):
                        load_of_alloc[dest_name] = c_safe_name(inst.address.name)
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, ReturnInst) and inst.value and isinstance(inst.value, Register):
                    rval = c_safe_name(inst.value.name)
                    if rval in load_of_alloc:
                        addr_name = load_of_alloc[rval]
                        # SELFHOST-300: check zowel _struct_alloc_names als _struct_source_allocs
                        if (addr_name in self._struct_alloc_names or
                                addr_name in getattr(self, '_struct_source_allocs', set())):
                            self._return_alloc_addrs[rval] = addr_name

        # Emit allocas as local variable declarations (skip redeclarations)
        seen_alloc_names = set()

        # OPT-005: Pre-scan OMP loop vars so we can skip their allocs.
        # Only register loop vars that will actually be parallelized
        # (safety-checked in _emit_blocks_omp). We do a lightweight safety
        # check here: skip loops whose body contains CallInst.
        if self.parallel:
            from noodlecore.nir.ast import CallInst as _CallInst
            for block in func.blocks:
                meta = block.metadata.get('omp_range_loop')
                if meta and meta.get('role') == 'check':
                    # Find body block for this loop
                    loop_id = meta['loop_id']
                    body_b = None
                    for b2 in func.blocks:
                        m2 = b2.metadata.get('omp_range_loop')
                        if m2 and m2.get('loop_id') == loop_id and m2.get('role') == 'body':
                            body_b = b2
                            break
                    if body_b:
                        # Safety: check for CallInst in body
                        has_calls = any(isinstance(inst, _CallInst) for inst in body_b.instructions)
                        if not has_calls:
                            self._omp_loop_vars.add(meta['loop_var'])

        for alloc in all_allocs:
            if alloc.dest is None:
                continue
            name = c_safe_name(alloc.dest.name)
            # OPT-005: Skip alloc for OMP loop vars (declared in for-header)
            if self.parallel and name in self._omp_loop_vars:
                continue
            # Apply var rename if this name shadows a function
            if name in self._var_rename:
                name = self._var_rename[name]
            if name in seen_alloc_names:
                # Redeclaration - emit as assignment only (no type prefix)
                size = 1
                if alloc.size is not None and isinstance(alloc.size, Literal):
                    size = int(alloc.size.value) if alloc.size.value else 1
                if size <= 2 and not self._is_ptr(name):
                    self._emit(f'{name} = 0;  // re-decl')
                elif self.use_noodledb:
                    self._emit(f'{name} = 0;  // re-decl (NDB handle slot)')
                if name in getattr(self, '_box_cleanup', set()):
                    # internal-ref: re-decl van een cleanup-box: oude calloc eerst
                    # bevrijden, anders lekt de eerste en free't cleanup de
                    # tweede (of dubbel bij zelfde adres). Safe: detector
                    # garandeert dat het adres niet ontsnapt.
                    self._emit(f'if ({name}) free((void*){name});  // internal-ref re-decl free')
                    self._emit(f'{name} = (int64_t)calloc(1, {size});  // re-decl')
                elif name in getattr(self, '_inline_cands', {}):
                    # internal-ref (F3): re-decl van een inline-waarde: fields
                    # resetten (stack-array herbruiken, geen nieuwe alloc).
                    _isz = self._inline_cands.get(name, size)
                    _n = _isz // 8 if _isz >= 8 else 1
                    self._emit(f'{{ int64_t _i; for (_i = 0; _i < {_n}; _i++) {name}[_i] = 0; }}  // internal-ref inline re-decl reset')
            else:
                self._emit_alloc_decl(alloc, renamed=name)
                seen_alloc_names.add(name)
                if self._is_ptr(name):
                    self._declared_as_ptr.add(name)  # Phase 3: track int64_t* allocs

        # Collect names already declared
        declared_names = set()
        for alloc in all_allocs:
            if alloc.dest:
                declared_names.add(c_safe_name(alloc.dest.name))
        for p in func.parameters:
            declared_names.add(c_safe_name(p.register.name))
        # Collect names that will be declared by instruction handlers
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst):
                    continue
                if hasattr(inst, 'dest') and inst.dest and isinstance(inst.dest, Register):
                    _dn = c_safe_name(inst.dest.name)
                    # internal-ref FIX: CallInst dests naar VOID runtime-functies
                    # (print_str, print_int, ...) worden pas in _gen_call
                    # gedeclareerd ('int64_t dest = 0; // void-call result'),
                    # GUARDED op dest not in _declared_locals. Als we ze hier
                    # al in declared_names zetten, merge 4605 ze in
                    # _declared_locals vóórdat _gen_call draait → de guard
                    # slaat de declaratie over → 'return t_N;' verwijst naar
                    # een undeclared identifier (cc error). Typisch getriggerd
                    # via parser-fusie: bare `return` + volgende expressie.
                    if isinstance(inst, CallInst):
                        _fn = ''
                        if hasattr(inst, 'function'):
                            _fo = inst.function
                            if isinstance(_fo, str):
                                _fn = _fo
                            elif isinstance(_fo, (GlobalSymbol, Register)):
                                _fn = str(getattr(_fo, 'name', '') or '')
                        if _fn:
                            _rt = STANDARD_RUNTIME.get(_fn, (None, None))[0]
                            if _fn in self.func_decls:
                                _rt = self.func_decls[_fn]
                            if _rt == 'void':
                                continue  # laat declaratie over aan _gen_call
                    declared_names.add(_dn)

        # internal-ref: sizeof(T)-type-argumenten zijn GEEN value-registers —
        # NIR legt de typenaam als Register(arguments[0]) vast en de
        # SIZEOF INTERCEPT (_gen_call) resolved hem tegen struct-sizes/
        # primitives. Niet vooraf declareren als null-register (bewezen
        # ruis: 'int64_t int64 = 0; // undeclared reg(list)' in stdlib).
        _sizeof_type_args = set()
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst):
                    _fn = ''
                    if hasattr(inst, 'function'):
                        _fo = inst.function
                        if isinstance(_fo, str):
                            _fn = _fo
                        elif isinstance(_fo, (GlobalSymbol, Register)):
                            _fn = str(getattr(_fo, 'name', '') or '')
                    if _fn == 'sizeof' and inst.arguments:
                        _a0 = inst.arguments[0]
                        _a0n = getattr(_a0, 'name', None)
                        if _a0n:
                            _sizeof_type_args.add(c_safe_name(_a0n))

        # Find undeclared registers used in instructions (StoreInst targets, StoreInst values, etc.)
        # Scan ALL instructions for Register references not in declared_names
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, AllocInst):
                    continue
                # Check all dataclass fields for Register/MemoryRef references
                for attr in list(getattr(inst, '__dataclass_fields__', {}).keys()):
                    if attr in ('result', 'line', 'no_load'):
                        continue
                    val = getattr(inst, attr, None)
                    if val is None:
                        continue
                    if isinstance(val, Register):
                        rname = c_safe_name(val.name)
                        if rname not in declared_names:
                            # internal-ref: sizeof(T)-type-arg → geen value-register
                            if rname in _sizeof_type_args:
                                declared_names.add(rname)
                                continue
                            # SELFHOST-044: skip if this is a global const (_g_ prefix)
                            gsafe = f'_g_{rname}'
                            if rname in self.global_var_names or gsafe in self.global_var_names:
                                declared_names.add(rname)
                                continue
                            dtype = 'int64_t*' if self._is_ptr(rname) else 'int64_t'
                            init = 'NULL' if dtype == 'int64_t*' else '0'
                            # internal-ref: rename vars that shadow NC builtin functions (set, get, etc.)
                            # Also skip if this name is a known extern/function declaration
                            emit_name = rname
                            if rname in _NC_BUILTIN_FUNCS:
                                emit_name = f'_nc_var_{rname}'
                            elif rname in self.declared_externs or rname in self.all_func_names:
                                # Don't declare a local var that shadows a known function
                                declared_names.add(rname)
                                continue
                            self._emit(f'{dtype} {emit_name} = {init}; // undeclared reg')
                            declared_names.add(rname)
                    elif isinstance(val, MemoryRef) and isinstance(val.address, Register):
                        rname = c_safe_name(val.address.name)
                        if rname not in declared_names:
                            # SELFHOST-044: skip if this is a global const (_g_ prefix)
                            gsafe = f'_g_{rname}'
                            if rname in self.global_var_names or gsafe in self.global_var_names:
                                declared_names.add(rname)
                                continue
                            if self.use_noodledb and self._is_ptr(rname):
                                # NDB mode: handles are int64_t, not pointers
                                dtype = 'int64_t'
                                init = '0'
                            else:
                                dtype = 'int64_t*' if self._is_ptr(rname) else 'int64_t'
                                init = 'NULL' if dtype == 'int64_t*' else '0'
                                # BUG-1: track NULL-initialized memrefs — these need
                                # reassign (not deref) when storing an alloc result
                                if init == 'NULL':
                                    self._null_init_memrefs.add(rname)
                            emit_name = rname
                            if rname in _NC_BUILTIN_FUNCS:
                                emit_name = f'_nc_var_{rname}'
                            elif rname in self.declared_externs or rname in self.all_func_names:
                                # NOO-3455 (5dec): een lokale MEMREF (store/load-adres
                                # zonder alloc; `var type_name: *int8 = ...` in
                                # nir_converter.nc) waarvan de naam een bekende functie
                                # draagt (types.nc `fn type_name`) werd hier NIET
                                # gedeclareerd, terwijl de store/load-emissie de kale
                                # naam gebruikte -> `type_name = ld_N;` wijst de
                                # FUNCTIE toe ('non-object type ... is not assignable',
                                # interpreter.nc 20x). Nu: declareren als _v_<naam>
                                # en hernoemen via _var_rename (zelfde conventie als
                                # params/allocs die een functie-naam schaduwen).
                                self._var_rename[rname] = f'_v_{rname}'
                                emit_name = f'_v_{rname}'
                                self._declared_as_ptr.discard(emit_name)
                            self._emit(f'{dtype} {emit_name} = {init}; // undeclared memref')
                            declared_names.add(rname)
                    elif isinstance(val, list):
                        for item in val:
                            if isinstance(item, Register):
                                rname = c_safe_name(item.name)
                                if rname not in declared_names:
                                    # SELFHOST-044: skip if this is a global const (_g_ prefix)
                                    gsafe = f'_g_{rname}'
                                    if rname in self.global_var_names or gsafe in self.global_var_names:
                                        declared_names.add(rname)
                                        continue
                                    # internal-ref: sizeof(T)-type-arg → geen value-register
                                    # (zelfde guard als de Register-tak hierboven; de
                                    # list-tak van CallInst.arguments ontbrak — bewezen
                                    # ruis: 'int64_t SqlColumn = 0; // undeclared reg(list)'
                                    # bij 3 * sizeof(SqlColumn))
                                    if rname in _sizeof_type_args:
                                        declared_names.add(rname)
                                        continue
                                    dtype = 'int64_t*' if self._is_ptr(rname) else 'int64_t'
                                    init = 'NULL' if dtype == 'int64_t*' else '0'
                                    emit_name = rname
                                    if rname in _NC_BUILTIN_FUNCS:
                                        emit_name = f'_nc_var_{rname}'
                                    elif rname in self.declared_externs or rname in self.all_func_names:
                                        declared_names.add(rname)
                                        continue
                                    self._emit(f'{dtype} {emit_name} = {init}; // undeclared reg(list)')
                                    declared_names.add(rname)
                            elif isinstance(item, MemoryRef) and isinstance(item.address, Register):
                                rname = c_safe_name(item.address.name)
                                if rname not in declared_names:
                                    # SELFHOST-044: skip if this is a global const (_g_ prefix)
                                    gsafe = f'_g_{rname}'
                                    if rname in self.global_var_names or gsafe in self.global_var_names:
                                        declared_names.add(rname)
                                        continue
                                    dtype = 'int64_t*' if self._is_ptr(rname) else 'int64_t'
                                    init = 'NULL' if dtype == 'int64_t*' else '0'
                                    emit_name = rname
                                    if rname in self.declared_externs or rname in self.all_func_names:
                                        # NOO-3455 (5dec): zelfde regel als de enkele-memref-tak hierboven.
                                        self._var_rename[rname] = f'_v_{rname}'
                                        emit_name = f'_v_{rname}'
                                    self._emit(f'{dtype} {emit_name} = {init}; // undeclared memref(list)')
                                    declared_names.add(rname)

        # SELFHOST-046 FIX: merge declared_names into _declared_locals so
        # _resolve_register() recognizes all declared names and doesn't
        # fall through to the boxed string constant path.
        # Previously only params and void-call results were in _declared_locals,
        # causing ALL other locals (allocs, loads, arithmetic dests, etc.) to be
        # resolved as (int64_t)(uintptr_t)_str_N → SIGSEGV when GEP writes to them.
        self._declared_locals.update(declared_names)

        # Emit blocks
        if self.parallel:
            self._emit_blocks_omp(func)
        else:
            for block in func.blocks:
                self._emit_block(block)

        # internal-ref post-pass: tijdens block-emissie gedemote boxen (reassign van
        # foreign pointer) — hun declaratie is al geëmit vóór de blocks. Haal
        # het cleanup-attribuut uit de geëmitte regel.
        demoted = getattr(self, '_box_cleanup_demoted', None)
        if demoted:
            for name in demoted:
                attr = f'int64_t* {name} __attribute__((cleanup(__nc_free_box))) = '
                plain = f'int64_t* {name} = '
                for i in range(len(self.output_lines) - 1, -1, -1):
                    line = self.output_lines[i]
                    if attr in line:
                        self.output_lines[i] = line.replace(attr, plain)
                        break
            self._box_cleanup_demoted = set()

        self._emit('}')

    def _emit_alloc_decl(self, inst: AllocInst, renamed: str = ''):
        """Emit an allocation as a C variable declaration.

        SELFHOST-MEMMODEL: A variable is emitted as a heap pointer (calloc)
        only when it is actually used as a GEP base (i.e. it needs element
        access). Variables that are never GEP'd are scalars and are emitted as
            int64_t x = 0;
        Emitting calloc for scalars crashes on direct reads like
        `int64_t val = *lines;` when lines is an uninitialized calloc pointer.
        The ptr/val classification comes from self.var_types (_infer_types),
        which marks GEP bases as 'ptr'."""
        if inst.dest is None:
            return
        name = renamed if renamed else c_safe_name(inst.dest.name)

        # Track local variable name for shadow detection (local-variable-shadow codegen fix).
        # If this local var shadows a function name, _gen_call will emit a fnptr cast.
        self._current_local_vars.add(name)

        size = 1
        if inst.size is not None:
            if isinstance(inst.size, Literal):
                size = int(inst.size.value) if inst.size.value else 1
            else:
                size = 1

        # SELFHOST-MEMMODEL: classify via var_types (GEP-aware).
        # is_ptr == True  -> heap pointer (calloc)
        # is_ptr == False -> scalar (int64_t = 0)
        is_ptr = self._is_ptr(name)

        # OPT-006: Stack promotion — 8-byte scalar memrefs become stack variables
        if name in getattr(self, '_scalar_promoted', set()):
            # internal-ref: Use 'double' for float64-typed variables
            var_type = self._get_var_type(name)
            if var_type and ('f64' in str(var_type).lower() or 'double' in str(var_type).lower() or 'float' in str(var_type).lower()):
                self._emit(f'double {name} = 0.0;  // OPT-006 stack-promoted (float64)')
            else:
                self._emit(f'int64_t {name} = 0;  // OPT-006 stack-promoted')
            self._declared_locals.add(name)
            return

        if not is_ptr:
            # Scalar variable
            var_type = self._get_var_type(name)
            if var_type and ('f64' in str(var_type).lower() or 'double' in str(var_type).lower() or 'float' in str(var_type).lower()):
                self._emit(f'double {name} = 0.0;  // float64')
            else:
                self._emit(f'int64_t {name} = 0;')
        else:
            # Pointer / struct: heap allocation
            alloc_size = size if size > 0 else 1
            # Track alloc size for deep-copy detection (alloc_size = NIR size in bytes)
            if not hasattr(self, '_alloc_sizes'):
                self._alloc_sizes = {}
            self._alloc_sizes[name] = alloc_size  # bytes (from NIR)
            # internal-ref (F8b): bewezen-dode decl-box -> NULL-pointer decl.
            # De analyse garandeert dat élke use ná de pointer-reassign in
            # hetzelfde basic block komt; de calloc + zeroing vervalt.
            if (not self.use_noodledb
                    and name in getattr(self, '_struct_get_direct_names', set())):
                self._emit(f'int64_t* {name} = 0;  // internal-ref struct-get-direct: decl-box dead (alle uses na reassign)')
                return
            # internal-ref (F8b) lever 4: construct/get-box -> pool-slot-adres.
            # De pointer wordt bij de eerste GEP (respectievelijk de
            # herschreven get) op het pool-slot gezet; de box-calloc is
            # bewijsbaar dood. NULL-init: gemiste guard valt hard.
            if (not self.use_noodledb
                    and name in self._pool_inline_cur().get('null', set())):
                self._emit(f'int64_t* {name} = 0;  // internal-ref pool-inline: box -> pool-slot-adres')
                return
            if self.use_noodledb:
                # C-Rev2: scalar int64_t holding NoodleDB handle (no container)
                self._emit(f'int64_t {name} = 0;  // NoodleDB handle slot')
                # internal-ref fix4: pointer-let-in-control-flow (nc_to_nir fix3
                # box) declarent als handle-slot, maar _infer_types markeert
                # de naam als 'ptr' -> _gen_gep struct-alloc-branch emit
                # '&slot[idx]' -> C-error 'subscripted value is not an array'
                # (noodledb_v2store persist_copy src/dst/tbuf; internal-ref
                # regressie-klasse). Registreer zodat GEP de cast-vorm
                # ((int64_t*)slot)+idx neemt (zelfde als gep_602, legaal).
                if not hasattr(self, '_ndb_handle_slot_decls'):
                    self._ndb_handle_slot_decls = set()
                self._ndb_handle_slot_decls.add(name)
            else:
                # alloc_size is in BYTES (from NIR: num_fields × 8).
                # calloc(1, alloc_size) allocates exactly alloc_size bytes.
                if name in getattr(self, '_box_cleanup', set()):
                    # internal-ref: niet-ontsnappend 8B box → auto-free bij scope-exit.
                    # cleanup-func krijgt &var (int64_t**), free't *var, NULL't.
                    self._emit(f'int64_t* {name} __attribute__((cleanup(__nc_free_box))) = (int64_t*)calloc(1, {alloc_size});  // internal-ref box-cleanup')
                elif name in getattr(self, '_arena_cands', set()):
                    # internal-ref (F2): bewijsbaar niet-ontsnappende waarde ->
                    # arena-bump i.p.v. calloc. Niets verplaatst zich; vrijgeven
                    # van de scope = 1 store (bump-terug), geen per-waarde free.
                    # Geen menging: dit alloc krijgt geen enkele calloc/realloc.
                    self._emit(f'int64_t* {name} = (int64_t*)nc_arena_push(&__nc_arena, {alloc_size});  // internal-ref arena-bump')
                elif name in getattr(self, '_inline_cands', {}):
                    # internal-ref (F3): bewijsbaar niet-ontsnappende waarde ->
                    # stack-array i.p.v. heap-alloc (inline-layout, construct 1).
                    # Geen calloc op deze waarde; bytes -> stack-maat.
                    # BEPERKING construct 1: alléén waarden die ook echt
                    # STRUCT-allocs zijn (GEP-base met veldtoegang). Een
                    # inline-BOX (internal-ref eigendomsbox, *box = buffer-adres)
                    # mag níet: de box-semantiek schrijft het adres van een
                    # ánder object in de box — bij een stack-array zou dat
                    # een tijdelijk stapeladres laten rondzwerven (de
                    # buffer blijft immers heap). Die waarde blijft heap.
                    _is_struct = name in getattr(self, '_struct_alloc_names', set())
                    _is_boxed = name in getattr(self, '_boxed_struct_vars', set())
                    _is_container = name in getattr(self, '_container_allocs', set())
                    if _is_struct and not _is_boxed and not _is_container:
                        _n = alloc_size // 8 if alloc_size >= 8 else 1
                        self._emit(f'int64_t {name}[{_n}] = {{0}};  // internal-ref inline-stack (niet-ontsnappend)')
                        self._declared_as_ptr.add(name)
                    else:
                        self._emit_alloc_box(name, alloc_size)
                else:
                    self._emit_alloc_box(name, alloc_size)

    def _emit_alloc_box(self, name: str, alloc_size: int):
        """internal-ref (F8b): NC_BOX_SLAB=1 -> kleine construct-box via
        nc_box_slab_alloc (sizeclass-bump, arena-retentie). Alleen de
        plain decl-box-route: cleanup-boxes (internal-ref, worden gefreed) en
        re-decls (freen de oude box) blijven bewust calloc."""
        if self._box_slab_enabled() and alloc_size <= 128:
            self._emit(f'int64_t* {name} = (int64_t*)nc_box_slab_alloc({alloc_size});  // internal-ref box-slab')
        else:
            self._emit(f'int64_t* {name} = (int64_t*)calloc(1, {alloc_size});')

    # -----------------------------------------------------------------------
    # Block generation
    # -----------------------------------------------------------------------

    def _emit_blocks_omp(self, func) -> None:
        """OPT-005: Emit blocks with OpenMP parallel loop recognition.

        Scans for rc_check/rc_body/rc_update/rc_exit block groups (tagged
        with metadata by _convert_for_in_range_call). Collapses each group
        into a C for-loop with #pragma omp parallel for.

        Safety: only parallelize loops whose body contains no function calls
        that could have side-effects (only array stores/loads + arithmetic).
        """
        # Find range-loop groups: entry point is a 'check' block
        omp_groups = []
        for block in func.blocks:
            meta = block.metadata.get('omp_range_loop')
            if meta and meta.get('role') == 'check':
                loop_id = meta['loop_id']
                body_b = update_b = exit_b = None
                for b2 in func.blocks:
                    m2 = b2.metadata.get('omp_range_loop')
                    if m2 and m2.get('loop_id') == loop_id:
                        role = m2.get('role')
                        if role == 'body':
                            body_b = b2
                        elif role == 'update':
                            update_b = b2
                        elif role == 'exit':
                            exit_b = b2
                if body_b and update_b and exit_b:
                    # SAFETY CHECK: Only parallelize if body has no function calls.
                    # Function calls can have side effects (writes to shared state,
                    # I/O, memory allocation) that are not thread-safe.
                    # Also check nested loop bodies recursively.
                    def _body_has_calls(blocks_set, all_func_blocks):
                        """Check if any block in the set contains CallInst."""
                        from noodlecore.nir.ast import CallInst as _CallInst
                        for b in all_func_blocks:
                            if b.label not in blocks_set:
                                continue
                            for inst in b.instructions:
                                if isinstance(inst, _CallInst):
                                    return True
                        return False

                    # Collect body blocks for this loop (including nested loops)
                    body_labels = set()
                    body_labels.add(body_b.label)
                    # Check for nested loops: any block that body_b branches to
                    # which is also a check block of another loop
                    pending = [body_b]
                    while pending:
                        bb = pending.pop()
                        for inst in bb.instructions:
                            if hasattr(inst, 'target'):
                                for b3 in func.blocks:
                                    if b3.label == inst.target:
                                        m3 = b3.metadata.get('omp_range_loop')
                                        if m3 and m3.get('role') == 'body':
                                            if b3.label not in body_labels:
                                                body_labels.add(b3.label)
                                                pending.append(b3)
                                        elif inst.target.startswith('bb_') and not inst.target.startswith('bb_rc_'):
                                            # Non-OMP block called from body — include it
                                            if b3.label not in body_labels:
                                                body_labels.add(b3.label)
                                                pending.append(b3)

                    if _body_has_calls(body_labels, func.blocks):
                        # Skip parallelization — fall back to sequential goto code
                        continue
                    omp_groups.append((block, body_b, update_b, exit_b, meta))

        # internal-ref: canonical while-loops (check/body/exit zonder range-
        # metadata) → parallel for + reduction. Analyse is puur en faalt
        # soft (lege lijst) bij niet-canonical loops → sequentiële fallback.
        while_infos = []
        if self.parallel:
            try:
                from noodlecore.nir.nc_omp_analysis import (
                    analyze_func_for_omp as _analyze_omp,
                    flatten_diamond_stores as _flatten_diamonds,
                    coalesce_mov_copies as _coalesce_movs,
                )
                _coalesce_movs(func)
                _flatten_diamonds(func)
                while_infos = _analyze_omp(func)
            except Exception:
                while_infos = []
        while_by_check = {info.check_label: info for info in while_infos}
        while_absorbed = set()
        for info in while_infos:
            while_absorbed.update({info.check_label, info.body_label})

        # Build set of check labels and loop vars
        check_labels = {g[0].label for g in omp_groups}
        for _check_b, _body_b, _update_b, _exit_b, meta in omp_groups:
            self._omp_loop_vars.add(meta['loop_var'])

        # Collect blocks absorbed into for-loops (check + body + update).
        # Exit blocks are NOT absorbed — they contain code that runs AFTER
        # the loop (allocations, computations, branches to next code).
        # We filter their branches to absorbed labels in the emit loop below.
        absorbed = set()
        all_omp_labels = set()  # all labels that belong to OMP loop groups
        for check_b, body_b, update_b, exit_b, meta in omp_groups:
            absorbed.update({check_b.label, body_b.label, update_b.label})
            all_omp_labels.update({check_b.label, body_b.label, update_b.label, exit_b.label})
        absorbed |= while_absorbed

        # Emit blocks in order
        for block in func.blocks:
            if block.label in absorbed:
                continue

            # Check if this block branches into an OMP check block
            branches_to_omp = None
            if block.instructions:
                last = block.instructions[-1]
                if hasattr(last, 'target') and last.target in check_labels:
                    for g in omp_groups:
                        if g[0].label == last.target:
                            branches_to_omp = g
                            break

            if branches_to_omp:
                check_b, body_b, update_b, exit_b, meta = branches_to_omp
                # Emit block instructions, skipping OMP loop var allocs/stores
                # and the final branch to the check block
                self._emit_block_filtered(block, skip_branch_to=check_b.label)
                # Emit the for-loop (pass func for nested loop support)
                self._emit_omp_for_loop(check_b, body_b, update_b, exit_b, meta, func)
                continue

            # internal-ref: block branches into a canonical while-check →
            # emit block (minus the branch) + parallel for + reduction
            branches_to_while = None
            if block.instructions:
                last = block.instructions[-1]
                if hasattr(last, 'target') and last.target in while_by_check:
                    branches_to_while = while_by_check[last.target]
            if branches_to_while is not None:
                self._emit_block_filtered(block,
                                          skip_branch_to=branches_to_while.check_label)
                self._emit_while_omp_loop(branches_to_while, func, while_by_check)
                continue

            # Check if this is an exit block of an OMP group
            exit_of_omp = None
            for g in omp_groups:
                if block.label == g[3].label:  # exit_b
                    exit_of_omp = g
                    break

            if exit_of_omp:
                # Exit block: emit normally but skip branches to absorbed labels
                self._emit_block_filtered(block, skip_branch_to_absorbed=absorbed)
                continue

            self._emit_block_filtered(block, skip_branch_to_absorbed=absorbed)

        self._omp_loop_vars.clear()

    def _emit_while_omp_loop(self, info, func, while_by_check) -> None:
        """internal-ref: canonical while-loop → OpenMP parallel for + reduction.

        - private(loop_var): elke thread eigen kopie; write-then-read per
          iteratie race-vrij. Post-loop gebruik is door de analyse
          uitgesloten (bit-exact).
        - reduction(op:acc): OpenMP combine-volgorde (acc_init OP
          partials) is associatief voor int64 sum/prod/min/max —
          bit-exact t.o.v. sequentieel, ook als INIT != identity.
        - schedule(static): aaneengesloten chunks per thread = cache-bewust
          (L1/L2-hergebruik, geen false sharing tussen chunks).
        - private(body-temps): internal-ref pre-declared temps (t_N) die de body
          schrijft zijn SHARED in OpenMP → race + false sharing (elke
          thread hamert op dezelfde cache line). Alle body-schrijftemps
          worden private() — bewezen nodig: zonder dit 3x LANGZAMER
          dan sequentieel (28ms vs 9ms, iMac Pro 10c).
        """
        from noodlecore.nir.nc_omp_analysis import _var_of_addr as _wc_var_of_addr
        from noodlecore.nir.ast import BranchInst as _WBranch, \
            ConditionalBranchInst as _WCondBranch, StoreInst as _WStore
        from noodlecore.nir.nc_omp_analysis import _result_name as _wc_result

        loop_var_c = c_safe_name(info.loop_var)
        counter = f'_ompw_{self.var_counter}'
        self.var_counter += 1
        pred = {'slt': '<', 'sle': '<=', 'sgt': '>', 'sge': '>='}[info.predicate]
        stop_c = (c_safe_name(info.stop_ref)
                  if info.stop_var is not None else str(info.stop_ref))

        # --- Stap 1: body-statements eerst buffertem (private-detectie) ---
        saved_lines = self.output_lines
        self.output_lines = []
        try:
            by_label = {b.label: b for b in func.blocks}
            body_b = by_label[info.body_label]
            for inst in body_b.instructions:
                if isinstance(inst, (_WBranch, _WCondBranch)):
                    tgt = getattr(inst, 'target', None)
                    if tgt in while_by_check and tgt != info.check_label:
                        self._emit_while_omp_loop(while_by_check[tgt], func,
                                                  while_by_check)
                    continue
                rn = _wc_result(inst)
                if rn and rn in info.skip_result_names:
                    continue
                if isinstance(inst, _WStore) and \
                        _wc_var_of_addr(inst.address) == info.loop_var:
                    continue
                stmts = self._generate_instruction(inst)
                for s in stmts:
                    self._emit(s)
            body_lines = self.output_lines
        finally:
            self.output_lines = saved_lines

        # --- Stap 2: private-vars uit de body ---
        #   Alleen FUNGIE-SCOPE vars (bare `x = ...` assignments) hebben
        #   private() nodig: block-lokale `int64_t x = ...` declaraties
        #   in de for-body zijn al thread-lokaal via C-scoping (private()
        #   erop = compile error: undeclared at pragma scope).
        #   t_N temps (internal-ref, functie-scope) = false sharing zonder
        #   private() → bewezen 3x slowdown.
        import re as _re
        body_text = '\n'.join(body_lines)
        declared_in_body = set(_re.findall(
            r'^\s*int64_t\s+([A-Za-z_]\w*)\s*=', body_text, _re.M))
        assigned_bare = set(_re.findall(
            r'^\s*([A-Za-z_]\w*)\s*=(?!=)', body_text, _re.M))
        # internal-ref post-pass hoist ALLE t_NNN temps naar functie-scope en
        # stript de body-declaratie tot bare assignment. Ze zijn dus
        # SHARED zonder private() → false sharing (bewezen 3x slowdown,
        # 28ms vs 10ms op iMac Pro 10c, 16M i64 sum). Elke t_NNN die
        # de body schrijft MOET private() — de write-then-read per
        # iteratie is race-vrij want thread-lokaal.
        t_temps = set(_re.findall(r'\bt_\d+\b', body_text))
        declared_in_body -= t_temps
        reduction_accs = {c_safe_name(r.acc_var) for r in info.reductions}
        privates = {loop_var_c}
        for name in sorted((assigned_bare - declared_in_body) | t_temps):
            if name in reduction_accs or name.startswith('_ompw_'):
                continue
            privates.add(name)
        # --- Stap 3: pragma + for + body ---
        op_map = {'sum': '+', 'prod': '*', 'min': 'min', 'max': 'max'}
        clauses = [f'private({", ".join(sorted(privates))})']
        for r in info.reductions:
            clauses.append(f'reduction({op_map[r.op]}:{c_safe_name(r.acc_var)})')
        clauses.append('schedule(static)')
        # internal-ref stap 3: CPU-affinity. proc_bind(close) pinnt threads op
        # dichtbijgelegen cores (cache/NUMA-locality). LibOMP gebruikt dit
        # alleen als OMP_PROC_BIND niet in de env staat; de runtime-setter
        # in cli.py forceert close+cores zodat affinity altijd aan staat.
        clauses.append('proc_bind(close)')
        # OpenMP-val: de for-init leest de loop-var, maar die is PRIVATE
        # (ongeïnitialiseerd per thread). Start eerst in een SHARED temp
        # vóór de pragma (var gedeclareerd buiten de parallel-regio).
        # Zonder dit: garbage start > n → 0 iteraties → s = 0.
        start_tmp = f'{counter}_start'
        self._emit(f'int64_t {start_tmp} = {loop_var_c};')
        self._emit(f'#pragma omp parallel for {" ".join(clauses)}  '
                   f'// internal-ref: canonical while {info.loop_var}')
        self._emit(f'for (int64_t {counter} = {start_tmp}; '
                   f'{counter} {pred} {stop_c}; {counter} += {info.step}) {{')
        self._emit(f'    {loop_var_c} = {counter};  // thread-private shadow')
        for line in body_lines:
            self._emit(f'    {line}')
        self._emit('}')

    def _emit_block_filtered(self, block, skip_branch_to: str = None,
                             skip_branch_to_absorbed: set = None) -> None:
        """Emit a block but skip OMP loop var allocs/stores and optional branches."""
        label = self._bb_label(block.label)
        self._emit(f'{label}:')
        for inst in block.instructions:
            # Skip AllocInst for OMP loop vars
            if hasattr(inst, 'dest') and hasattr(inst, 'size'):
                dest_name = getattr(inst.dest, 'name', '') if inst.dest else ''
                if c_safe_name(dest_name) in self._omp_loop_vars:
                    continue
            # Skip StoreInst to OMP loop vars
            if hasattr(inst, 'address') and hasattr(inst, 'value'):
                addr_name = ''
                if hasattr(inst.address, 'address'):
                    if hasattr(inst.address.address, 'name'):
                        addr_name = c_safe_name(inst.address.address.name)
                elif hasattr(inst.address, 'name'):
                    addr_name = c_safe_name(inst.address.name)
                if addr_name in self._omp_loop_vars:
                    continue
            # Skip branch to OMP check block
            if skip_branch_to and hasattr(inst, 'target') and inst.target == skip_branch_to:
                continue
            # Skip branches to absorbed OMP labels (check/body/update of any OMP loop)
            if skip_branch_to_absorbed and hasattr(inst, 'target'):
                if inst.target in skip_branch_to_absorbed:
                    continue
            stmts = self._generate_instruction(inst)
            for s in stmts:
                self._emit(f'    {s}')

    def _emit_omp_for_loop(self, check_b, body_b, update_b, exit_b, meta, func=None) -> None:
        """Emit a single OpenMP parallel for loop from rc_* blocks.
        Handles nested OMP loops recursively."""
        loop_var = meta['loop_var']
        start = meta['start']
        stop = meta['stop']
        step = meta['step']

        cmp_op = '>' if meta.get('is_negative_step', False) else '<'

        self._emit(f'#pragma omp parallel for  // OPT-005: range loop {loop_var}')
        self._emit(f'for (int64_t {loop_var} = {start}; {loop_var} {cmp_op} {stop}; {loop_var} += {step}) {{')

        # Emit body block instructions, detecting branches to nested OMP loops
        # Build a map of inner OMP loops if we have function context
        inner_omp_map = {}  # check_label → (check_b, body_b, update_b, exit_b, meta)
        if func is not None:
            for b2 in func.blocks:
                m2 = b2.metadata.get('omp_range_loop')
                if m2 and m2.get('role') == 'check' and b2.label != check_b.label:
                    inner_id = m2['loop_id']
                    ib = ub = eb = None
                    for b3 in func.blocks:
                        m3 = b3.metadata.get('omp_range_loop')
                        if m3 and m3.get('loop_id') == inner_id:
                            role = m3.get('role')
                            if role == 'body': ib = b3
                            elif role == 'update': ub = b3
                            elif role == 'exit': eb = b3
                    if ib and ub and eb:
                        inner_omp_map[b2.label] = (b2, ib, ub, eb, m2)

        for inst in body_b.instructions:
            # Check if this is a branch to a nested OMP loop
            if hasattr(inst, 'target') and inst.target in inner_omp_map:
                inner_check, inner_body, inner_update, inner_exit, inner_meta = inner_omp_map[inst.target]
                self._emit_omp_for_loop(inner_check, inner_body, inner_update, inner_exit, inner_meta, func)
                continue
            # Skip other branches (update/exit jumps are handled by the for-loop structure)
            if hasattr(inst, 'target') or hasattr(inst, 'true_target'):
                continue
            # Skip stores to nested OMP loop vars (they're initialized by the for-loop)
            if hasattr(inst, 'address') and hasattr(inst, 'value'):
                addr_name = ''
                if hasattr(inst.address, 'address'):
                    if hasattr(inst.address.address, 'name'):
                        addr_name = inst.address.address.name
                elif hasattr(inst.address, 'name'):
                    addr_name = inst.address.name
                if addr_name in self._omp_loop_vars:
                    continue
            stmts = self._generate_instruction(inst)
            for s in stmts:
                self._emit(f'    {s}')

        self._emit('}')

    def _emit_block(self, block: BasicBlock):
        """Generate a C basic block."""
        label = self._bb_label(block.label)
        self._emit(f'{label}:')

        # internal-ref (route A): reset van de loop-scope-arena vooraan in het
        # header-blok. Positie bewijs: R2 (reads gedomineerd door defs in
        # de lus) + R4 (scrub vóór elke back-edge) + R5 (back-edge-blokken
        # zonder AV-reads) garanderen dat geen enkele arena-waarde na de
        # reset nog gelezen wordt. Eerste iteratie: no-op (arena net
        # geïnitialiseerd).
        _larena = getattr(self, '_loop_arena_hdr', {}).get(label)
        if _larena:
            self._emit(f'    nc_arena_reset(&{_larena});  // internal-ref lus-reset (per ronde)')

        for inst in block.instructions:
            if isinstance(inst, AllocInst):
                continue  # Already handled in pre-pass
            stmts = self._generate_instruction(inst)
            for s in stmts:
                self._emit(f'    {s}')

    # -----------------------------------------------------------------------
    # Instruction dispatch
    # -----------------------------------------------------------------------

    def _generate_instruction(self, inst) -> List[str]:
        """Dispatch NIR instruction to appropriate generator."""
        if isinstance(inst, ArithmeticInst):
            return self._gen_arithmetic(inst)
        elif isinstance(inst, LoadInst):
            return self._gen_load(inst)
        elif isinstance(inst, StoreInst):
            return self._gen_store(inst)
        elif isinstance(inst, AllocInst):
            return []  # Handled in pre-pass
        elif isinstance(inst, BranchInst):
            return self._gen_branch(inst)
        elif isinstance(inst, ConditionalBranchInst):
            return self._gen_cond_branch(inst)
        elif isinstance(inst, ReturnInst):
            return self._gen_return(inst)
        elif isinstance(inst, CallInst):
            return self._gen_call(inst)
        elif isinstance(inst, ICmpInst):
            return self._gen_icmp(inst)
        elif isinstance(inst, GEPInst):
            return self._gen_gep(inst)
        elif isinstance(inst, BitcastInst):
            return self._gen_bitcast(inst)
        elif isinstance(inst, SelectInst):
            return self._gen_select(inst)
        elif isinstance(inst, NullPtrInst):
            return self._gen_null_ptr(inst)
        elif isinstance(inst, IsNullInst):
            return self._gen_is_null(inst)
        elif isinstance(inst, NullCoalescingInst):
            return self._gen_null_coalescing(inst)
        else:
            # Unknown instruction type - try generic approach
            inst_type = type(inst).__name__
            # Tensor/SIMD instructions - treat as runtime calls
            if 'Tensor' in inst_type or 'SIMD' in inst_type:
                return self._gen_tensor_simd(inst)
            if 'Attention' in inst_type or 'Norm' in inst_type or 'Activation' in inst_type:
                return self._gen_tensor_simd(inst)

        # Handle loose operands that the NIR converter places in instruction lists
        # at basic block boundaries (phi-like patterns from if-then-as-value).
        # These are Register/MemoryRef/Literal objects that should have been wrapped
        # in a StoreInst or assignment. We emit them as a no-op assignment to a temp
        # so the value is available downstream if referenced.
        from noodlecore.nir.ast import Register as NIRRegister, MemoryRef as NIRMemoryRef, Literal as NIRLiteral
        if isinstance(inst, NIRRegister):
            name = self._local_var(inst.name)
            return [f'// loose register {name} (phi-like) — value from branch']
        if isinstance(inst, NIRMemoryRef):
            return ['// loose memoryref (phi-like)']
        if isinstance(inst, NIRLiteral):
            return [f'// loose literal: {inst.value}']

        # Fallback: skip
        return [f'// TODO: unhandled instruction type {inst_type}']

    # -----------------------------------------------------------------------
    # Core instruction generators
    # -----------------------------------------------------------------------

    def _get_var_type(self, name: str) -> str:
        """Look up a variable's type in the current function's type map.
        
        BUGFIX: _var_type_map is now per-function: {func_name: {var_name: type}}.
        This prevents variables with the same name in different functions from
        sharing type info (e.g. 'result' as float64 in func A and int64 in func B).
        """
        vtm = getattr(self, '_var_type_map', {})
        if isinstance(vtm, dict):
            # New format: {func_name: {var_name: type}}
            fname = getattr(self, 'current_func_name', None)
            if fname and fname in vtm:
                return vtm[fname].get(name, '')
            # NOTE: Do NOT search all functions — NIR temp names (load_1, t_2, etc.)
            # are NOT unique across functions. Searching would pick up float types
            # from other functions and cause integer ops to be compiled as float.
        return ''

    def _float_arg(self, nir_op, c_expr: str) -> str:
        """internal-ref FIX 2 (BUG A): ensure a C expression entering a _nc_f*
        wrapper holds IEEE754 double bits.

        POLARITY: wrap only PROVEN-int operands —
          * int Literal (Python int, not bool/float)
          * var/param whose var-type-map entry is an int scalar (i64/i32/...)
        Everything else (float literals, f-op results, float-typed vars,
        UNTYPED values) stays raw to preserve legacy semantics: untyped
        values may legally hold float bits (untyped fn params/returns), and
        double-converting those yields garbage (P15 regression taught us).
        """
        from noodlecore.nir.ast import Literal, Register, MemoryRef
        if isinstance(nir_op, Literal):
            v = getattr(nir_op, 'value', None)
            if isinstance(v, bool) or not isinstance(v, int):
                return c_expr  # float literal → already double bits
            return f'_nc_to_float({c_expr})'
        name = None
        if isinstance(nir_op, Register):
            name = c_safe_name(nir_op.name)
        elif isinstance(nir_op, MemoryRef):
            a = getattr(nir_op, 'address', None)
            name = getattr(a, 'name', None)
            if name is None and a is not None and hasattr(a, 'address'):
                name = getattr(a.address, 'name', None)
        if name:
            vt = str(self._get_var_type(name) or '').lower()
            if vt in ('i64', 'int', 'int64', 'i32', 'int32', 'i16', 'int16', 'i8', 'int8', 'bool'):
                return f'_nc_to_float({c_expr})'
        return c_expr

    def _is_float_value(self, expr_or_operand) -> bool:
        """Detect if a resolved C expression or NIR operand represents a float (IEEE 754 bit pattern)."""
        # NIR operand (Register/Literal/MemoryRef) — check variable type tracking
        if not isinstance(expr_or_operand, str):
            # Check if it's a Literal with a float value
            from noodlecore.nir.ast import Literal
            if isinstance(expr_or_operand, Literal):
                return isinstance(expr_or_operand.value, float)
            # Check if it's an ArithmeticInst with float opcode
            opc = getattr(expr_or_operand, 'opcode', '')
            if opc in ('fmul', 'fadd', 'fsub', 'fdiv'):
                return True
            # Check if it's a CallInst to get() on a float array
            from noodlecore.nir.ast import CallInst
            if isinstance(expr_or_operand, CallInst):
                fn = getattr(expr_or_operand.function, 'name', '')
                if fn in ('get', 'get64') and expr_or_operand.arguments:
                    ptr = expr_or_operand.arguments[0]
                    ptr_name = getattr(ptr, 'name', '')
                    if ptr_name in getattr(self, '_float_arrays_c', set()):
                        return True
            # Check if it's a register with float type
            from noodlecore.nir.ast import Register, MemoryRef
            if isinstance(expr_or_operand, Register):
                name = expr_or_operand.name
                # Check variable type map (per-function)
                var_type = self._get_var_type(name)
                if var_type and 'f64' in str(var_type).lower():
                    return True
                if var_type and 'double' in str(var_type).lower():
                    return True
            # Check MemoryRef (load from a variable) — look up the var type
            if isinstance(expr_or_operand, MemoryRef):
                addr = expr_or_operand.address
                name = getattr(addr, 'name', '') if hasattr(addr, 'name') else ''
                if name:
                    var_type = self._get_var_type(name)
                    if var_type and ('f64' in str(var_type).lower() or 'double' in str(var_type).lower()):
                        return True
            return False

        # String path: check for float literal patterns
        expr_str = expr_or_operand
        # Float literals from _resolve_literal: "(int64_t)4625196817309499392ULL  /* 16.0 */"
        if 'ULL' in expr_str and '/*' in expr_str:
            return True
        # Check if it's a variable name that holds float data
        clean = expr_str.strip()
        var_type = self._get_var_type(clean)
        if var_type and ('f64' in str(var_type).lower() or 'double' in str(var_type).lower()):
            return True
        return False

    def _gen_arithmetic(self, inst: ArithmeticInst) -> List[str]:
        """Generate C for arithmetic instruction."""
        stmts: List[str] = []
        op1 = self._resolve_value(inst.operand1, stmts)
        op2 = self._resolve_value(inst.operand2, stmts)
        dest = c_safe_name(inst.dest.name) if inst.dest else self._new_temp()

        def _as_int64(op: str) -> str:
            # Pointer-cast temp / gedeclarede pointer (int64_t*) terug naar
            # int64 voor rekenwerk: NC-pointer-arith is byte-gebaseerd,
            # C-int64_t*-arith schaalt met sizeof(elem) — zonder deze cast is
            # dat fout ÉN illegaal C bij toekenning aan int64_t.
            name = op.strip()
            if name.isidentifier():
                decl = f'int64_t* {name} ='
                if (any(s.strip().startswith(decl) for s in stmts)
                        or name in getattr(self, '_declared_as_ptr', set())
                        or name in getattr(self, '_ptr_temporaries', set())):
                    return f'(int64_t)(uintptr_t)({op})'
            return op

        opcode = inst.opcode
        op_map = {
            'add': '+', 'sub': '-', 'mul': '*', 'div': '/', 'sdiv': '/', 'udiv': '/',
            'srem': '%', 'urem': '%', 'rem': '%',
            'fadd': '+', 'fsub': '-', 'fmul': '*', 'fdiv': '/',
            'and': '&', 'or': '|', 'xor': '^',
            'band': '&', 'bor': '|', 'bxor': '^',
            'shl': '<<', 'lshr': '>>', 'ashr': '>>',
        }

        if opcode == 'mov':
            stmts.append(f'int64_t {dest} = {_as_int64(op1)};')
        elif opcode in ('and', 'or') and opcode in inst.opcode:
            # Logical and/or (boolean)
            stmts.append(f'int64_t {dest} = ({op1} != 0) {op_map[opcode]} ({op2} != 0);')
        elif opcode in ('fadd', 'fsub', 'fmul', 'fdiv'):
            # Float arithmetic: use the _nc_f* inline wrappers.
            # These use memcpy type-punning and are inlined by clang -O3.
            # internal-ref FIX 2 (BUG A): an int-typed operand (int literal, int
            # var/param) must be converted to IEEE754 double bits before it
            # enters the wrapper — raw int bits would be read as a denormal
            # double. _nc_fadd(1, bits(0.21)) computed 5e-324 + 0.21 instead
            # of 1.21 (x*(1+0.21) gave 262.61 i.p.v. 1513.11).
            op1 = self._float_arg(inst.operand1, op1)
            op2 = self._float_arg(inst.operand2, op2)
            inline_map = {'fadd': '_nc_fadd', 'fsub': '_nc_fsub', 'fmul': '_nc_fmul', 'fdiv': '_nc_fdiv'}
            stmts.append(f'int64_t {dest} = {inline_map[opcode]}({op1}, {op2});  /* float {opcode} */')
        elif opcode in ('add', 'sub', 'mul', 'div') and (self._is_float_value(op1) or self._is_float_value(op2)):
            # Integer opcode but one operand is a float literal → use float runtime.
            # internal-ref FIX 2 (BUG A): convert the non-float operand to double
            # bits (see above) — previously the raw int side went in as-is.
            op1 = self._float_arg(inst.operand1, op1)
            op2 = self._float_arg(inst.operand2, op2)
            auto_map = {'add': '_nc_fadd', 'sub': '_nc_fsub', 'mul': '_nc_fmul', 'div': '_nc_fdiv'}
            stmts.append(f'int64_t {dest} = {auto_map[opcode]}({op1}, {op2});  /* auto-float {opcode} */')
        elif opcode in op_map:
            stmts.append(f'int64_t {dest} = {_as_int64(op1)} {op_map[opcode]} {_as_int64(op2)};')
        else:
            stmts.append(f'int64_t {dest} = {op1}; // unknown opcode: {opcode}')

        return stmts

    def _gen_load(self, inst: LoadInst) -> List[str]:
        """Generate C for load instruction using var_types (Phase 3).
        
        KEY FIX (SELFHOST-035): When loading from a struct alloc (size > 8),
        NIR semantics say load returns the pointer value, but flat_i64 C would
        read field 0. We must return the address itself as an int64_t.
        """
        stmts: List[str] = []
        dest = self._local_var(inst.dest.name) if inst.dest else self._new_temp()

        if inst.address is not None:
            # Determine the variable name for type-based dispatch
            addr_name = ''
            if isinstance(inst.address, Register):
                addr_name = self._local_var(inst.address.name)
            elif isinstance(inst.address, MemoryRef) and inst.address.address is not None:
                if isinstance(inst.address.address, Register):
                    addr_name = self._local_var(inst.address.address.name)

            # SELFHOST-035: Struct alloc load — return address, not field 0
            # In NIR/LLVM: load(struct_alloc) returns the struct pointer
            # In flat_i64 C: *struct_alloc reads field 0 (wrong!)
            # Applies to _struct_alloc_names (GEP base) and _struct_source_allocs
            is_struct = (addr_name and 
                        (addr_name in self._struct_alloc_names or 
                         addr_name in getattr(self, '_struct_source_allocs', set())))

            # SIMD-FIX: If this variable was assigned from a float-typed GEP
            # (it holds a float* address), dereference as *(float*) not int64_t.
            # This enables clang auto-vectorization of float loops.
            if addr_name and addr_name in getattr(self, '_float_ptr_vars', set()):
                stmts.append(f'int64_t {dest} = _nc_float_to_bits(*(float*){addr_name});  // SIMD float load')

            # OPT-006: Stack-promoted memref — direct value, no deref
            elif addr_name and addr_name in getattr(self, '_scalar_promoted', set()):
                # internal-ref: For float64 variables, read raw IEEE754 bits via union
                # (assigning double to int64_t truncates in C)
                addr_type = self._get_var_type(addr_name)
                if addr_type and ('f64' in str(addr_type).lower() or 'double' in str(addr_type).lower() or 'float' in str(addr_type).lower()):
                    # Pre-declare dest, then assign via union in a statement expression
                    stmts.append(f'int64_t {dest} = 0;  // internal-ref float64 load (pre-decl)')
                    stmts.append(f'{{ union {{ int64_t i; double d; }} _ul; _ul.d = {addr_name}; {dest} = _ul.i; }}')
                else:
                    stmts.append(f'int64_t {dest} = {addr_name};  // OPT-006 promoted')
            # OPT-005: OMP loop var — direct value, not pointer deref
            elif addr_name and addr_name in self._omp_loop_vars:
                stmts.append(f'int64_t {dest} = {addr_name};  // OMP loop var')
            # Phase 5b: NoodleDB load via GEP tracking
            elif (self.use_noodledb and addr_name and addr_name in self._gep_source):
                arr_var, idx_expr = self._gep_source[addr_name]
                stmts.append(f'int64_t {dest} = ndb_rt_get_i64({arr_var}, {idx_expr});  // NoodleDB load')
            # OPT-002: typed GEP load — use correct element type for *(type*) cast
            # Only apply for types where sizeof differs from int64_t (e.g. int32_t = 4 bytes)
            # For f64/double (8 bytes = sizeof int64_t), use bitwise int64_t load
            elif addr_name and addr_name in self._typed_gep_elems:
                etype = self._typed_gep_elems[addr_name]
                if etype not in ('int64_t', 'double'):
                    stmts.append(f'int64_t {dest} = (int64_t)(*({etype}*){addr_name});  // OPT-002 typed load')
                else:
                    stmts.append(f'int64_t {dest} = *(int64_t*){addr_name};  // OPT-002 double-as-int64 load')
            # internal-ref: GEP result load for nested struct field access.
            # When loading from a GEP result that points to a pointer field,
            # we need to dereference to get the stored value (e.g. cursor.conn
            # stores a pointer, GEP gives its address, load must read the pointer).
            # Guard: skip for struct allocs (those return address, not field 0).
            elif (addr_name
                  and addr_name in getattr(self, '_gep_result_names', set())
                  and addr_name not in getattr(self, '_struct_alloc_names', set())
                  and addr_name not in getattr(self, '_struct_source_allocs', set())):
                # internal-ref: Use correct element size for byte-level GEPs (*int8 arrays)
                if addr_name in getattr(self, '_byte_gep_results', set()):
                    stmts.append(f'int64_t {dest} = (int64_t)*(signed char*){addr_name};  // internal-ref byte GEP load')
                else:
                    stmts.append(f'int64_t {dest} = *(int64_t*){addr_name};  // internal-ref nested GEP load')
            # internal-ref drager 2: load uit een fix3 pointer-let-box (8-byte
            # alloc_type=PointerType). De box bevat een pointer; de load moet
            # de box-INHOUD lezen, niet het box-adres teruggeven. Zonder deze
            # tak viel hij in de is_struct-tak ('struct addr, not field 0')
            # en kreeg bv. ndb_table_num_rows het 8-byte box-adres i.p.v. de
            # SqlTable* -> n_table_rows=0 (count(*)=0) en box+24 reads =
            # internal-ref KERN_INVALID_ADDRESS 0x18 / ASAN heap-buffer-overflow.
            elif addr_name and addr_name in getattr(self, '_ptr_box_allocs', set()):
                # internal-ref: in use_noodledb-mode declarent de AllocInst een
                # fix3-pointer-box als HANDLE-SLOT (int64_t m = 0; internal-ref
                # fix4) — de variabele BEVAT de pointer dan al (store-emitter
                # doet directe assign, C-Rev2). Een deref hier leest het
                # EERSTE VELD van het doel i.p.v. de pointer zelf:
                # NULL-return -> SEGV op 0x0 (internal-ref: ndbv2_ensure_store ->
                # ndbv2_try_insert op elke niet-whitelisted v2-tabel), en
                # niet-NULL -> stil veld-0-compare i.p.v. pointer-compare.
                # Handle-slots: geen deref; dest is een handle-waarde.
                if self.use_noodledb and addr_name in getattr(self, '_ndb_handle_slot_decls', set()):
                    stmts.append(f'int64_t {dest} = {addr_name};  // internal-ref handle-slot: var IS de pointer (fix4/1825-consistentie)')
                    self._handle_vars.add(dest)
                else:
                    stmts.append(f'int64_t {dest} = *(int64_t*){addr_name};  // internal-ref ptr-box load (box-inhoud)')
            elif is_struct:
                stmts.append(f'int64_t {dest} = (int64_t){addr_name};  // struct addr, not field 0')
                # Deep-copy support: track that this register holds a struct alloc address
                if not hasattr(self, '_load_struct_src'):
                    self._load_struct_src = {}
                self._load_struct_src[dest] = addr_name
            elif addr_name and addr_name in getattr(self, '_boxed_struct_vars', set()):
                # internal-ref: boxed struct var — de box bevat de buffer-pointer.
                # Load = lees de pointer uit de box (deref), niet het box-adres.
                stmts.append(f'int64_t {dest} = *(int64_t*){addr_name};  // internal-ref boxed struct load')
            elif addr_name and addr_name in getattr(self, '_byte_gep_results', set()):
                # SELFHOST-042: byte-level GEP result — read 1 byte, cast to int64_t
                stmts.append(f'int64_t {dest} = (int64_t)(*(char*){addr_name});')
                self._byte_value_vars.add(dest)
            elif addr_name and self.use_noodledb and (addr_name in self._declared_as_ptr or addr_name in self._handle_vars):
                # C-Rev2: no deref — variable IS the handle/value
                stmts.append(f'int64_t {dest} = {addr_name};')
                # Track handle flow: this temp now holds a handle
                self._handle_vars.add(dest)
                self._handle_alias[dest] = self._handle_alias.get(addr_name, addr_name)
            elif addr_name and addr_name in getattr(self, '_null_init_memrefs', set()):
                # BUG-47 FIX: NULL-init'd memref (pointer reassigned via .next etc).
                # Load should read the pointer value itself, NOT dereference it.
                # Without this, `while cur != null` reads *cur (field 0) instead
                # of comparing the pointer address → segfault.
                stmts.append(f'int64_t {dest} = (int64_t){addr_name};  // BUG-47 memref ptr load')
            elif addr_name and addr_name in getattr(self, '_typed_ptr_params', set()):
                # internal-ref: getypeerde pointer-param als call-arg/value → de pointer zelf
                stmts.append(f'int64_t {dest} = (int64_t){addr_name};  // typed ptr-param value')
                # NOO-3455 (test_swap): dit temp HOUDT een adres. Zonder
                # ptr-classificatie werd de tweede load van `*a` (NIR: twee
                # loads: pointer uit de variabele, dan waarde uit de pointer)
                # een gewone waarde-kopie (`deref_2 = ptr_1`) en een store
                # `*a = v` een toewijzing aan het temp (`ptr_3 = v`) — de
                # verdween STIL. Alleen markeren als typed-ptr-waarde (GEEN
                # herclassificatie als 'ptr': dan stroomt de param-waarde als
                # int64_t* door en breekt ssl.nc cc); de load/store hieronder
                # herkennen het temp en deref'fen expliciet.
                self._typed_ptr_values.add(dest)
            elif addr_name and addr_name in getattr(self, '_typed_ptr_values', set()):
                # NOO-3455: tweede load van `*a` — waarde uit de pointer lezen
                stmts.append(f'int64_t {dest} = *(int64_t*){addr_name};  // typed ptr-param deref load')
            elif addr_name and self._is_ptr(addr_name):
                if addr_name in self._declared_as_ptr:
                    # Declared as int64_t* — direct dereference
                    stmts.append(f'int64_t {dest} = *{addr_name};')
                else:
                    # Declared as int64_t but holds address — cast and dereference
                    stmts.append(f'int64_t {dest} = *(int64_t*){addr_name};')
            elif addr_name:
                stmts.append(f'int64_t {dest} = {addr_name};')
            else:
                addr_expr = self._resolve_operand(inst.address, stmts)
                stmts.append(f'int64_t {dest} = *(int64_t*){addr_expr};')
        else:
            stmts.append(f'int64_t {dest} = 0;')

        return stmts

    def _gen_store(self, inst: StoreInst) -> List[str]:
        """Generate C for store instruction using var_types (Phase 3)."""
        stmts: List[str] = []
        # Use _resolve_value for the stored value
        value = self._resolve_value(inst.value, stmts)
        # Pointer-cast temp terug naar int64: een int64-slot (deref-store) wil
        # het adres als geheel getal. De echte pointer-reassign-sites hieronder
        # casten zelf naar (int64_t*) — die blijven correct.
        _vname = value.strip()
        if _vname.isidentifier():
            _decl = f'int64_t* {_vname} ='
            if (any(s.strip().startswith(_decl) for s in stmts)
                    or _vname in getattr(self, '_declared_as_ptr', set())
                    or _vname in getattr(self, '_ptr_temporaries', set())
                    or _vname in getattr(self, '_typed_ptr_params', set())):  # NOO-3455: double*/float*-param
                value = f'(int64_t)(uintptr_t)({value})'

        if inst.address is not None:
            addr_name = ''
            if isinstance(inst.address, Register):
                addr_name = self._local_var(inst.address.name)
            elif isinstance(inst.address, MemoryRef) and inst.address.address is not None:
                if isinstance(inst.address.address, Register):
                    addr_name = self._local_var(inst.address.address.name)

            # SELFHOST-035: Struct alloc store — reassign pointer, don't write field 0.
            # In NIR, store(struct_alloc, value) means "make struct_alloc point to value".
            # In flat_i64 C, *struct_alloc writes field 0 (wrong!). We must reassign the pointer.
            # NOTE: SELFHOST-361 create_node field stores are handled via post-processing
            # in build_self_hosted.py. This code keeps all struct_alloc stores as reassigns,
            # which is correct for linked-list traversals but wrong for create_node field stores.
            is_struct_alloc = addr_name and addr_name in getattr(self, '_struct_alloc_names', set())
            is_gep_result = addr_name in getattr(self, '_gep_result_names', set())

            # Phase 5b: NoodleDB store via GEP tracking
            if (self.use_noodledb and addr_name and addr_name in self._gep_source):
                arr_var, idx_expr = self._gep_source[addr_name]
                stmts.append(f'{arr_var} = ndb_rt_set_i64({arr_var}, {idx_expr}, ({value}));  // NoodleDB store')
                return stmts

            # OPT-006: Stack-promoted memref — direct assignment, no deref
            # SIMD-FIX: If storing to a float-typed GEP address, use *(float*) store
            if addr_name and addr_name in getattr(self, '_float_ptr_vars', set()):
                # Convert int64_t bit-pattern back to float and store
                stmts.append(f'*(float*){addr_name} = _nc_bits_to_float({value});  // SIMD float store')
                return stmts

            # BUT: if addr_name is an alloc result (holds a pointer), we must
            # dereference: *(int64_t*)addr = value, not addr = value.
            if addr_name and addr_name in getattr(self, '_scalar_promoted', set()):
                if addr_name in getattr(self, '_alloc_result_vars', set()) \
                        or addr_name in getattr(self, '_typed_ptr_values', set()):
                    # NOO-3455: ook een typed-ptr-param-waarde (temp met adres
                    # uit `*a`) — schrijven betekent door de pointer schrijven.
                    # Pointer variable — write through the pointer
                    stmts.append(f'*(int64_t*){addr_name} = {value};  // deref store (alloc ptr)')
                else:
                    # internal-ref: For float64 variables, the value must be stored as double,
                    # not int64. The _resolve_value may emit (int64_t)XULL for float literals.
                    # If the variable is double-typed, we need to bit-cast the int64 to double.
                    addr_type = self._get_var_type(addr_name)
                    is_float_var = addr_type and ('f64' in str(addr_type).lower() or 'double' in str(addr_type).lower() or 'float' in str(addr_type).lower())
                    if is_float_var:
                        # Use union bitcast to write IEEE754 bits into the double variable
                        # internal-ref/P20: waarde moet double-bits zijn — bewezen-
                        # int operanden wrappen met _nc_to_float (polarity).
                        value = self._float_arg(inst.value, value)
                        stmts.append(f'{{ union {{ int64_t i; double d; }} _u; _u.i = (int64_t)({value}); {addr_name} = _u.d; }}  // internal-ref float64 store')
                    else:
                        stmts.append(f'{addr_name} = {value};  // OPT-006 promoted')
                    # SIMD-FIX: Propagate float-ptr tracking when assigning
                    # a float GEP result to another variable (va = t_6).
                    if not hasattr(self, '_float_ptr_vars'):
                        self._float_ptr_vars = set()
                    val_name = ''
                    if isinstance(inst.value, Register):
                        val_name = self._local_var(inst.value.name)
                    if val_name and val_name in self._float_ptr_vars:
                        self._float_ptr_vars.add(addr_name)
                return stmts

            # OPT-002: typed GEP store — use correct element type for *(type*) cast
            # Only apply for types where sizeof differs from int64_t (e.g. int32_t = 4 bytes)
            # For f64/double (8 bytes = sizeof int64_t), bitwise int64_t store is correct
            if addr_name and addr_name in self._typed_gep_elems:
                etype = self._typed_gep_elems[addr_name]
                if etype not in ('int64_t', 'double'):  # double = same size as int64_t
                    stmts.append(f'*({etype}*){addr_name} = ({etype})({value});  // OPT-002 typed store')
                    return stmts

            # internal-ref: boxed struct var — store via de box, nooit pointer-reassign.
            # NOO-3455 (poort 4): de guard `is_struct_alloc is False` liet een
            # GEANNOTEERDE struct-let (`let t: P = mk(3)`) die ook in
            # _struct_alloc_names staat doorvallen naar 'struct ptr reassign'
            # (t = mk(..)), terwijl load/GEP van een boxed var via *t lezen ->
            # deref van veld 0 = SEGV. Een boxed var wordt ALTIJD via de box
            # geschreven (zelfde conventie als de init-store van een literal).
            if (addr_name
                    and addr_name in getattr(self, '_boxed_struct_vars', set())
                    and not is_gep_result):
                _val_reg_name = ''
                if isinstance(inst.value, Register):
                    _val_reg_name = self._local_var(inst.value.name)
                if _val_reg_name and _val_reg_name in getattr(self, '_boxed_struct_vars', set()):
                    # Copy-store (p2 = p1): shallow clone — top-level value-copy,
                    # geneste pointer-velden gedeeld (Python-pariteit).
                    _bsz = self._boxed_buf_size.get(addr_name,
                                self._boxed_buf_size.get(_val_reg_name, 16))
                    _cl = self._new_temp()
                    stmts.append(f'int64_t* {_cl} = (int64_t*)calloc(1, {_bsz});')
                    stmts.append(f'memcpy({_cl}, *(int64_t**){_val_reg_name}, {_bsz});  // internal-ref shallow clone')
                    stmts.append(f'*{addr_name} = (int64_t){_cl};  // internal-ref box-store (clone)')
                else:
                    # Init-store (p1 = Point{...}): box bevat voortaan de buffer.
                    stmts.append(f'*{addr_name} = ({value});  // internal-ref box-store (init)')
                return stmts
            if is_struct_alloc and not is_gep_result:
                # Deep-copy fix: if value comes from loading another struct alloc,
                # use memcpy to copy all fields (not just the pointer).
                val_name = ''
                if isinstance(inst.value, Register):
                    val_name = self._local_var(inst.value.name)
                struct_src = getattr(self, '_load_struct_src', {}).get(val_name)
                dst_size = getattr(self, '_alloc_sizes', {}).get(addr_name, 0)
                if struct_src and dst_size > 8:
                    # Struct-to-struct copy: memcpy all fields
                    stmts.append(f'memcpy({addr_name}, {struct_src}, {dst_size});  // deep copy')
                    return stmts
                elif addr_name in self._declared_as_ptr:
                    if addr_name in getattr(self, '_box_cleanup', set()):
                        self._demote_box_cleanup(addr_name)  # internal-ref: struct ptr reassign
                    stmts.append(f'{addr_name} = (int64_t*)({value});  // struct ptr reassign')
                    return stmts
                else:
                    if addr_name in getattr(self, '_box_cleanup', set()):
                        self._demote_box_cleanup(addr_name)  # internal-ref: struct ptr reassign
                    stmts.append(f'{addr_name} = ({value});  // struct ptr reassign')
                    return stmts
            elif addr_name and addr_name in getattr(self, '_byte_gep_results', set()):
                # SELFHOST-041: byte-level GEP result — write 1 byte, not 8
                stmts.append(f'*(char*){addr_name} = (char)({value});')
                # internal-ref (14aug): RETURN — zonder dit viel de emit door naar de
                # generieke int64 store hieronder, waardoor ELKE byte-store 8
                # bytes schreef (7 bytes heap overflow). ASAN ving dit in
                # ndb_store_string (EXPLAIN test): 5-byte alloc, 8-byte write.
                return stmts
            elif addr_name and addr_name in getattr(self, '_gep_result_names', set()):
                # GEP result not marked byte-level, but check if value is a byte
                val_name = ''
                if isinstance(inst.value, Register):
                    val_name = self._local_var(inst.value.name)
                if val_name and val_name in getattr(self, '_byte_value_vars', set()):
                    # Value came from a byte-level load — write 1 byte
                    stmts.append(f'*(char*){addr_name} = (char)({value});')
                    # Also promote this GEP result to byte-level for future loads
                    self._byte_gep_results.add(addr_name)
                elif addr_name and self._is_ptr(addr_name):
                    if addr_name in self._declared_as_ptr:
                        stmts.append(f'*{addr_name} = {value};')
                    else:
                        stmts.append(f'*(int64_t*){addr_name} = {value};')
                else:
                    stmts.append(f'*(int64_t*){addr_name} = {value};')
                return stmts  # FIX: prevent fallthrough to duplicate store
            # POINTER DEREF STORE FIX: if addr is an alloc result and the value
            # is a literal/small int (NOT another alloc/pointer), this is a
            # dereference store (*p = 42), not a pointer reassignment.
            if addr_name and addr_name in getattr(self, '_alloc_result_vars', set()):
                val_is_ptr = self._is_alloc_value(inst.value)
                if not val_is_ptr and isinstance(inst.value, Literal):
                    # *p = literal → dereference store
                    stmts.append(f'*(int64_t*){addr_name} = {value};  // deref store')
                elif not val_is_ptr and isinstance(inst.value, (Register, MemoryRef)):
                    # *p = var → check if var is a pointer-returning call result
                    val_name = ''
                    if isinstance(inst.value, Register):
                        val_name = self._local_var(inst.value.name)
                    elif isinstance(inst.value, MemoryRef) and isinstance(inst.value.address, Register):
                        val_name = self._local_var(inst.value.address.name)
                    if val_name in getattr(self, '_alloc_result_vars', set()):
                        stmts.append(f'{addr_name} = (int64_t*)({value});  // ptr reassign')
                    elif val_name in getattr(self, '_ptr_box_loads', set()):
                        # internal-ref: waarde is een load uit een fix3 pointer-box
                        # (alloc_type=PointerType) — pointer-waarde, geen scalar.
                        # Reassign, niet door de pointer heen schrijven.
                        stmts.append(f'{addr_name} = (int64_t*)({value});  // ptr reassign (box-load, internal-ref)')
                    else:
                        stmts.append(f'*(int64_t*){addr_name} = {value};  // deref store (var)')
                else:
                    stmts.append(f'{addr_name} = (int64_t*)({value});  // ptr reassign (alloc result)')
                return stmts
            elif addr_name and self.use_noodledb and (addr_name in self._declared_as_ptr or addr_name in self._handle_vars):
                # C-Rev2: no deref — direct assignment to handle/value
                stmts.append(f'{addr_name} = {value};')
            elif addr_name and self._is_ptr(addr_name):
                # BUG-1 fix: store [%arr], alloc_result must reassign when arr is
                # NULL-initialized (undeclared memref). calloc-init'd memrefs use
                # the old deref behavior (arr is a handle pointing to the alloc ptr).
                if addr_name in self._gep_result_names:
                    # GEP result — genuine address to dereference
                    if addr_name in self._declared_as_ptr:
                        stmts.append(f'*{addr_name} = {value};')
                    else:
                        stmts.append(f'*(int64_t*){addr_name} = {value};')
                elif addr_name in self._null_init_memrefs:
                    # NULL-init'd memref: ALWAYS reassign (can't deref NULL).
                    # This handles `let r: *SqlRow = table.first_row` where
                    # the value is a GEP load (pointer from struct field), not
                    # just alloc results.
                    if addr_name in getattr(self, '_box_cleanup', set()):
                        self._demote_box_cleanup(addr_name)  # internal-ref: reassign = foreign inhoud
                    stmts.append(f'{addr_name} = (int64_t*)({value});  // memref reassign (NULL-init)')
                elif self.use_noodledb and self._is_alloc_value(inst.value):
                    # NDB mode: alloc returns int64_t handle — direct reassign
                    stmts.append(f'{addr_name} = ({value});  // memref reassign (NDB)')
                    # Track as handle so subsequent GEP/load/store use ndb_rt_* calls
                    self._handle_vars.add(addr_name)
                elif addr_name in self._null_init_memrefs and self._is_alloc_value(inst.value):
                    # BUG-1: NULL-init'd memref + alloc result → reassign (not deref)
                    stmts.append(f'{addr_name} = (int64_t*)({value});  // memref reassign (NULL-init)')
                elif addr_name in self._declared_as_ptr:
                    # CHECK: is the value a pointer-type return from set/push/etc?
                    # If addr is an alloc result AND value is also an alloc result or
                    # pointer-returning call, this is a pointer reassignment (e.g.
                    # `arr = set(arr, i, val)` where set() returns arr ptr).
                    # Storing the pointer via *addr would corrupt arr[0].
                    if addr_name in getattr(self, '_alloc_result_vars', set()):
                        # addr IS an alloc result — reassign the pointer, don't deref
                        if addr_name in getattr(self, '_box_cleanup', set()):
                            self._demote_box_cleanup(addr_name)  # internal-ref: ptr reassign
                        stmts.append(f'{addr_name} = (int64_t*)({value});  // ptr reassign (alloc result)')
                    else:
                        # Declared as int64_t* — direct dereference
                        stmts.append(f'*{addr_name} = {value};')
                else:
                    # Declared as int64_t but holds address — cast and dereference
                    # SAFETY: if addr is an alloc result (real pointer), reassign instead of deref
                    # to avoid corrupting arr[0] when storing pointer values (e.g. set() return)
                    if addr_name in getattr(self, '_alloc_result_vars', set()):
                        if addr_name in getattr(self, '_box_cleanup', set()):
                            self._demote_box_cleanup(addr_name)  # internal-ref: ptr reassign
                        stmts.append(f'{addr_name} = (int64_t*)({value});  // ptr reassign (alloc, not in _declared_as_ptr)')
                    else:
                        stmts.append(f'*(int64_t*){addr_name} = {value};')
            elif addr_name and addr_name in getattr(self, '_typed_ptr_values', set()):
                # NOO-3455 (test_swap): store naar het temp dat het adres uit
                # `*a` houdt = schrijven DOOR de pointer (anders `ptr = v`).
                stmts.append(f'*(int64_t*){addr_name} = {value};  // typed ptr-param deref store')
            elif addr_name:
                # internal-ref/P20: store naar float-getypeerde var/global — de
                # waarde moet IEEE754 double-bits zijn. _float_arg() wrapt
                # alléén BEWEZEN-int operanden (polarity-regel, P15-les).
                # NB: float-globals zitten in de var-type-map onder hun
                # BARE naam (internal-ref seeding), niet onder _g_ prefix.
                vt_store = str(self._get_var_type(addr_name) or '').lower()
                if not vt_store and addr_name.startswith('_g_'):
                    vt_store = str(self._get_var_type(addr_name[3:]) or '').lower()
                if ('float' in vt_store or 'f64' in vt_store
                        or 'double' in vt_store):
                    value = self._float_arg(inst.value, value)
                stmts.append(f'{addr_name} = {value};')
            else:
                addr_expr = self._resolve_operand(inst.address, stmts)
                stmts.append(f'*(int64_t*){addr_expr} = {value};')
        else:
            stmts.append(f'// store with no address')

        return stmts

    def _gen_branch(self, inst: BranchInst) -> List[str]:
        """Generate C for unconditional branch."""
        target = self._bb_label(inst.target)
        return [f'goto {target};']

    def _gen_cond_branch(self, inst: ConditionalBranchInst) -> List[str]:
        """Generate C for conditional branch."""
        stmts: List[str] = []
        cond = self._resolve_value(inst.condition, stmts)
        true_target = self._bb_label(inst.true_target)
        false_target = self._bb_label(inst.false_target)
        stmts.append(f'if ({cond}) goto {true_target}; else goto {false_target};')
        return stmts

    def _gen_return(self, inst: ReturnInst) -> List[str]:
        """Generate C for return instruction.

        SELFHOST-362: void functions must use 'return;' not 'return 0;'.
        When NIR generates early returns inside void functions (e.g. null checks),
        the implicit return value is 0, but C void functions cannot return a value.
        """
        stmts: List[str] = []
        # Check if current function is void
        if getattr(self, '_current_ret_type', '') == 'void':
            if inst.value is not None:
                # NIR has a value but C function is void — discard it
                stmts.append('return;')
            else:
                stmts.append('return;')
            return stmts
        if inst.value is not None:
            # Check if this return should use alloc address instead of loaded value
            if isinstance(inst.value, Register):
                rval = c_safe_name(inst.value.name)
                if rval in self._return_alloc_addrs:
                    # Return the struct alloc address instead of field 0
                    alloc_name = self._return_alloc_addrs[rval]
                    # Apply variable renaming (_g_ prefix, _v_ rename) for correct C name
                    resolved_alloc = self._local_var(alloc_name) if hasattr(self, '_var_rename') else alloc_name
                    if getattr(self, '_current_ret_type', '') == 'int64_t*':
                        stmts.append(f'return {resolved_alloc};')
                    else:
                        stmts.append(f'return (int64_t){resolved_alloc};')
                    return stmts
                # SELFHOST-300: als return value direct een struct alloc is,
                # return (int64_t)func — het adres van de struct, niet field 0.
                resolved_rval = self._local_var(inst.value.name) if rval in getattr(self, '_var_rename', {}) else rval
                if resolved_rval in getattr(self, '_struct_alloc_names', set()):
                    if getattr(self, '_current_ret_type', '') == 'int64_t*':
                        stmts.append(f'return {resolved_rval};  // struct alloc return')
                    else:
                        stmts.append(f'return (int64_t){resolved_rval};  // struct alloc return')
                    return stmts
            val = self._resolve_value(inst.value, stmts)
            # SAFETY: if function returns int64_t*, return pointer directly (no cast)
            # If function returns int64_t, cast pointers to int64_t
            rval_check = val.strip()
            if getattr(self, '_current_ret_type', '') == 'int64_t*':
                # Pointer return — roundtrip via uintptr_t zodat een int64-scalar
                # (bijv. OPT-006-promoted var) ook hier legaal C is; een echte
                # pointer behoudt bit-exact zijn waarde.
                stmts.append(f'return (int64_t*)(uintptr_t)({val});')
            elif rval_check in getattr(self, '_alloc_result_vars', set()):
                stmts.append(f'return (int64_t){val};  // alloc ptr cast to i64')
            else:
                # Return value as-is. For float operations (fmul, fadd, etc.),
                # the IEEE 754 bits must be preserved as int64_t — they'll be
                # reconstructed to double at the call site (e.g. print_float).
                # Previously _nc_to_int was applied, which corrupted float returns.
                # Pointer-gecleerde temps (int64_t*) hier terug naar int64:
                # NC-adressen zijn i64; dit voorkomt illegale C bij int-returns.
                _rname = val.strip()
                if _rname.isidentifier():
                    _rdecl = f'int64_t* {_rname} ='
                    if (any(s.strip().startswith(_rdecl) for s in stmts)
                            or _rname in getattr(self, '_declared_as_ptr', set())
                            or _rname in getattr(self, '_ptr_temporaries', set())):
                        val = f'(int64_t)(uintptr_t)({val})'
                stmts.append(f'return {val};')
        else:
            stmts.append(f'return 0;')
        return stmts

    def _gen_call(self, inst: CallInst) -> List[str]:
        """Generate C for function call."""
        stmts: List[str] = []

        # ========== SIZEOF INTERCEPT ==========
        # sizeof(TypeName) should return a constant, not call __nc_sizeof_flat(var).
        # The NIR emits sizeof(%TypeName) where the argument is a Register whose name
        # is the struct type name. We resolve the type name and emit a constant.
        func_name_raw = ''
        if hasattr(inst, 'function'):
            if isinstance(inst.function, GlobalSymbol):
                func_name_raw = inst.function.name
            elif isinstance(inst.function, Register):
                func_name_raw = inst.function.name
            elif isinstance(inst.function, str):
                func_name_raw = inst.function

        if func_name_raw == 'sizeof' and inst.arguments:
            arg = inst.arguments[0]
            arg_name = getattr(arg, 'name', '') if hasattr(arg, 'name') else ''
            # Check if it matches a known struct type
            size = self._struct_sizes.get(arg_name)
            if size is None:
                # Fallback: known hardcoded sizes for common types not in module structs
                known_fallback = {
                    'NIRType': 80, 'NIROperand': 64, 'NIRInstruction': 128,
                    'NIRFunction': 80, 'NIRBlock': 48, 'NIRModule': 48,
                    'ASTNode': 344, 'TypeInfo': 64, 'FieldInfo': 32, 'GCObject': 32,
                    # Primitive types
                    'int64': 8, 'int32': 4, 'int16': 2, 'int8': 1,
                    'int': 8, 'double': 8, 'float': 4, 'bool': 8,
                    'SqlRow': 32, 'SqlColumn': 72, 'SqlTable': 72,
                    'SqlDatabase': 48, 'ResultSet': 64,
                }
                size = known_fallback.get(arg_name, 128)  # 128 = 16 fields default
            dest_name = c_safe_name(inst.dest.name) if inst.dest else None
            if dest_name:
                stmts.append(f'int64_t {dest_name} = {size};  // sizeof({arg_name})')
            return stmts

        # ========== internal-ref (F4) NC_REL_BASE INTERCEPT ==========
        # nc_rel_base(root) = (u64)root >> 3 — de gedeelde basis voor
        # rel-offset-wiskunde (slot-index-vorm). Alléén bij NC_RELPTR=1;
        # bij UIT is de aanroep een gewone onbekende functie.
        if func_name_raw == 'nc_rel_base' and self._relptr_enabled() and inst.arguments:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                stmts.append(f'int64_t {dest} = (int64_t)(((uint64_t)(intptr_t)({arg0})) >> 3);  // internal-ref nc_rel_base')
            return stmts

        # ========== NDB_PTR_ADD_BYTES INTERCEPT ==========
        # ndb_ptr_add_bytes(base, offset) is just pointer arithmetic: base + offset.
        # Inline it to avoid function call overhead (91+ calls in executor alone).
        if func_name_raw == 'ndb_ptr_add_bytes' and len(inst.arguments) == 2:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                # Result is a pointer value stored as int64_t.
                # internal-ref BUG FIX: arg0 may be a *typed pointer* local (int64_t*)
                # since f5172dd2 added pointer locals. Raw C '+' on a typed
                # pointer scales by 8, so ndb_ptr_add_bytes(p, i*72) computed
                # p + i*576 — an 8x heap-buffer-overflow (ASAN-verified in
                # ndb_alter_add_column_nc). Cast arg0 through intptr_t FIRST so
                # the add is plain integer arithmetic, then reinterpret.
                stmts.append(f'int64_t {dest} = (int64_t)((intptr_t)({arg0})) + ({arg1});  // inlined ndb_ptr_add_bytes')
            return stmts

        # ========== internal-ref (F8b) CHAR-BOXING PEEPHOLE INTERCEPT ==========
        # string_char_code(string_char_at(s, i)) -> directe byte-load.
        # De tussenstap boxt ELK gelezen teken als 1-char heap-string
        # (malloc(2)) die uitsluitend dient als char_code-input: op de
        # sexp-bench is dat de dominante allocatie (2,44M mallocs ->
        # ~100k gemeten, 28nov meet-commit 15609f81d). De NIR flattent de
        # geneste call, dus de match loopt via de dest-register-definitie:
        # de INNER (string_char_at) wordt helemaal niet meer geëmitteerd en
        # de OUTER (string_char_code) emits de byte-load direct. Guards:
        # 1. vlag NC_PEEPHOLE_CHAR=1 (vlag-UIT = byte-identieke codegen),
        # 2. beide helpers NIET user-defined in deze module,
        # 3. de box is single-use (definitie + deze ene lezer) — anders
        #    leest een tweede plek de box-string en mag hij niet weg.
        if self._peephole_char_enabled() and getattr(self, '_current_func', None) is not None:
            _skip, _inner_by_outer = self._peephole_char_targets(self._current_func)
            if _skip or _inner_by_outer:
                if func_name_raw == 'string_char_at' and inst.dest is not None \
                        and inst.dest.name in _skip:
                    return stmts  # inner-call: box wordt niet meer gemaakt
                if func_name_raw == 'string_char_code' and len(inst.arguments) == 1:
                    from noodlecore.nir.ast import Register as _PeepReg
                    _arg = inst.arguments[0]
                    _inner = _inner_by_outer.get(getattr(_arg, 'name', None)) \
                        if isinstance(_arg, _PeepReg) else None
                    if _inner is not None:
                        _s = self._resolve_value(_inner.arguments[0], stmts)
                        _i = self._resolve_value(_inner.arguments[1], stmts)
                        if inst.dest:
                            _dest = c_safe_name(inst.dest.name)
                            stmts.append(f'int64_t {_dest} = (int64_t)(unsigned char)((const char*)(intptr_t)({_s}))[{_i}];  // internal-ref char-boxing peephole')
                        return stmts

        # ========== internal-ref (F8b) INT-APPEND PEEPHOLE INTERCEPT ==========
        # string_concat(a, str_from_int(v)) -> nc_strcat_int(a, v).
        # De tussenstap malloc't per int een heap-string die alléén als
        # concat-input dient (micro 30nov: 100k mallocs = 10,2 ms van
        # gen_input 12,4 ms). Guards: 1. vlag NC_SB_APPEND_INT=1 (vlag-UIT =
        # byte-identieke codegen), 2. beide helpers NIET user-defined,
        # 3. inner single-use (def + deze ene lezer).
        if self._sb_append_int_enabled() and getattr(self, '_current_func', None) is not None:
            _skip, _inner_by_outer = self._sb_append_int_targets(self._current_func)
            if _skip or _inner_by_outer:
                if func_name_raw == 'str_from_int' and inst.dest is not None \
                        and inst.dest.name in _skip:
                    return stmts  # inner-call: malloc-string wordt niet meer gemaakt
                if func_name_raw == 'string_concat' and len(inst.arguments) == 2:
                    from noodlecore.nir.ast import Register as _PeepReg
                    _arg = inst.arguments[1]
                    _inner = _inner_by_outer.get(getattr(_arg, 'name', None)) \
                        if isinstance(_arg, _PeepReg) else None
                    if _inner is not None:
                        _a = self._resolve_value(inst.arguments[0], stmts)
                        _v = self._resolve_value(_inner.arguments[0], stmts)
                        if inst.dest:
                            _dest = c_safe_name(inst.dest.name)
                            stmts.append(f'int64_t {_dest} = nc_strcat_int({_a}, {_v});  // internal-ref int-append peephole')
                        return stmts

        # ========== internal-ref (F8b) LEVER 4: POOL-INLINE GET/SET ==========
        # NC_STRUCT_POOL_INLINE=1: get(pool, idx) op een slot-pool ->
        # direct het element-adres (pool + idx*NSLOT); de
        # set(pool, idx, box)-store-back vervalt (de velden staan al
        # in-place in het slot). Analyse en guards: _pool_inline_analyze.
        if self._pool_inline_enabled() and getattr(self, '_current_func', None) is not None:
            _pi = self._pool_inline_cur()
            if func_name_raw == 'set' and inst.dest is not None \
                    and inst.dest.name in _pi.get('noop', {}):
                stmts.append(f'/* internal-ref pool-inline: set-op-slot vervalt (velden al in-place, {inst.dest.name}) */')
                return stmts
            if func_name_raw == 'get' and inst.dest is not None \
                    and inst.dest.name in _pi.get('get', {}) \
                    and len(inst.arguments) >= 2:
                _pi_p = self._resolve_value(inst.arguments[0], stmts)
                _pi_i = self._resolve_value(inst.arguments[1], stmts)
                _pi_n = _pi['get'][inst.dest.name]
                _pi_dest = c_safe_name(inst.dest.name)
                # NSLOT = int64-slots per node: getypte pointer-arithmetic
                # (schaalt x8) — zelfde vorm als de seam-2 GEP-prepend,
                # anders mismatch construct (x32B) vs get (x4B).
                stmts.append(f'int64_t {_pi_dest} = (int64_t)((int64_t*)(intptr_t)({_pi_p}) + ({_pi_i}) * {_pi_n});  // internal-ref pool-inline get -> slot-addr')
                return stmts

        # ========== C STUB INLINE INTERCEPTS ==========
        # These functions are in ndb_fast_stubs.c (separate compilation unit).
        # At -O2 clang can't cross compilation units, so we inline them here.
        _nargs = len(inst.arguments) if inst.arguments else 0

        # noodle_alloc(size) → echte call naar noodle_alloc (internal-ref:
        # pool-aware voor grote blokken). De vroege inline naar kale calloc
        # omzeilde de lblk-freelist, zodat rs.data (4.8MB) per query
        # zero-refault (843-951 faults/query). calloc is zelf al een call,
        # dus call-overhead is nihil; de pool-logica zit op één plek.
        if func_name_raw == 'noodle_alloc' and _nargs == 1:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                self._alloc_result_vars.add(dest)
                # internal-ref (route A): site met bewezen iteratie-gebonden
                # levensduur -> bump uit de loop-scope-arena i.p.v. heap.
                # memset-0 in nc_arena_push houdt calloc-pariteit. De
                # int64_t-declaratievorm is bewust: de internal-ref-predeclare-
                # pass herkent en stript hem (zelfde flow als noodle_alloc).
                _lap = getattr(self, '_loop_arenas', None)
                if _lap is not None and dest in getattr(_lap, 'site_map', {}):
                    _ar = _lap.site_map[dest]
                    stmts.append(f'int64_t {dest} = nc_arena_push(&{_ar}, ({arg0}));  // internal-ref loop-arena bump')
                    return stmts
                if dest in getattr(self, '_arena_cands', set()):
                    # internal-ref (F8a klasse-A): bewezen niet-ontsnappende
                    # noodle_alloc-call -> bump in de function-scope arena
                    # (cleanup per return; zelfde regime als internal-ref F2).
                    stmts.append(f'int64_t {dest} = nc_arena_push(&__nc_arena, ({arg0}));  // internal-ref klasse-A arena-bump')
                    return stmts
                stmts.append(f'int64_t {dest} = noodle_alloc(({arg0}));  // pool-aware alloc (internal-ref)')
            return stmts

        # noodle_free(ptr) → echte call naar noodle_free (internal-ref:
        # lblk-freelist voor grote blokken + internal-ref pool slices). De oude
        # inline (ndb_pool_release_inline + free) sloeg de lblk-pool over,
        # zodat rs.data-pagina's per query de-fault en zero-refault.
        if func_name_raw == 'noodle_free' and _nargs == 1:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            # NOO-3455 (4dec): arg kan een int64_t*-declared var of cast-temp zijn —
            # noodle_free neemt int64 (memory.nc-signatuur), dus coerce naar int64
            # i.p.v. pointer→int-conversion-error (bewezen executor/raft/security-klasse).
            _a0 = arg0.strip()
            if (_a0 in self._declared_as_ptr or _a0 in self._alloc_result_vars
                    or _a0 in getattr(self, '_ptr_temporaries', set())):
                arg0 = f'(int64_t)(uintptr_t){_a0}'
            stmts.append(f'noodle_free(({arg0}));  // pool-aware free (internal-ref)')
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                if dest not in self._declared_locals:
                    stmts.append(f'int64_t {dest} = 0; // void-call result')
                    self._declared_locals.add(dest)
            return stmts

        # nc_strlen(s) → s ? (int64_t)strlen((const char*)(intptr_t)s) : 0
        if func_name_raw == 'nc_strlen' and _nargs == 1:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                stmts.append(f'int64_t {dest} = ({arg0}) ? (int64_t)strlen((const char*)(intptr_t)({arg0})) : 0;  // inlined nc_strlen')
            return stmts

        # ndb_byte_get(s, idx) → ((int8_t*)(intptr_t)s)[idx]
        if func_name_raw == 'ndb_byte_get' and _nargs == 2:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                stmts.append(f'int64_t {dest} = ((int8_t*)(intptr_t)({arg0}))[{arg1}];  // inlined ndb_byte_get')
            return stmts

        # ndb_byte_set(s, idx, val) → ((int8_t*)(intptr_t)s)[idx] = (int8_t)val
        if func_name_raw == 'ndb_byte_set' and _nargs == 3:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            arg2 = self._resolve_value(inst.arguments[2], stmts)
            stmts.append(f'((int8_t*)(intptr_t)({arg0}))[{arg1}] = (int8_t)({arg2});  // inlined ndb_byte_set')
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                if dest not in self._declared_locals:
                    stmts.append(f'int64_t {dest} = 0; // void-call result')
                    self._declared_locals.add(dest)
            return stmts

        # ndb_flat_get(arr, idx) → ((int64_t*)(intptr_t)arr)[idx]
        if func_name_raw == 'ndb_flat_get' and _nargs == 2:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                stmts.append(f'int64_t {dest} = ((int64_t*)(intptr_t)({arg0}))[{arg1}];  // inlined ndb_flat_get')
            return stmts

        # ndb_flat_set(arr, idx, val) → ((int64_t*)(intptr_t)arr)[idx] = val
        if func_name_raw == 'ndb_flat_set' and _nargs == 3:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            arg2 = self._resolve_value(inst.arguments[2], stmts)
            stmts.append(f'((int64_t*)(intptr_t)({arg0}))[{arg1}] = ({arg2});  // inlined ndb_flat_set')
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                if dest not in self._declared_locals:
                    stmts.append(f'int64_t {dest} = 0; // void-call result')
                    self._declared_locals.add(dest)
            return stmts

        # string_n_equals(a, b, len) → (a && b && strncmp(a, b, len) == 0)
        if func_name_raw == 'string_n_equals' and _nargs == 3:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            arg2 = self._resolve_value(inst.arguments[2], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                stmts.append(f'int64_t {dest} = (({arg0}) && ({arg1}) && (strncmp((const char*)(intptr_t)({arg0}), (const char*)(intptr_t)({arg1}), (size_t)({arg2})) == 0)) ? 1 : 0;  // inlined string_n_equals')
            return stmts

        # string_dup_len(src, len) → malloc + memcpy
        if func_name_raw == 'string_dup_len' and _nargs == 2:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                self._alloc_result_vars.add(dest)
                stmts.append(f'int64_t {dest}; {{ char* _d = (char*)malloc((size_t)({arg1}) + 1); if (_d) {{ if ({arg0}) memcpy(_d, (const void*)(intptr_t)({arg0}), (size_t)({arg1})); _d[{arg1}] = 0; }} {dest} = (int64_t)(intptr_t)_d; }}  // inlined string_dup_len')
            return stmts

        # ndb_strcmp(a, b) → strcmp(a, b)
        if func_name_raw == 'ndb_strcmp' and _nargs == 2:
            arg0 = self._resolve_value(inst.arguments[0], stmts)
            arg1 = self._resolve_value(inst.arguments[1], stmts)
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                stmts.append(f'int64_t {dest} = (!{arg0} && !{arg1}) ? 0 : (!{arg0}) ? -1 : (!{arg1}) ? 1 : (int64_t)strcmp((const char*)(intptr_t)({arg0}), (const char*)(intptr_t)({arg1}));  // inlined ndb_strcmp')
            return stmts

        # nc_strlen intercept moved to stub inlines section above

        # Resolve arguments
        arg_exprs = []
        # Fase C: determine which params of the callee are int64_t* (if known)
        callee_name_for_types = ''
        if hasattr(inst, 'function'):
            if isinstance(inst.function, GlobalSymbol):
                callee_name_for_types = self._func_name(inst.function.name, is_definition=True)
            elif isinstance(inst.function, Register):
                callee_name_for_types = self._func_name(inst.function.name, is_definition=True)
        
        for i, arg in enumerate(inst.arguments):
            arg_expr = self._resolve_value(arg, stmts)
            # BUG-2: NULL-init'd memrefs are int64_t* but function params are int64_t.
            # Cast to int64_t to pass the pointer value as a flat integer.
            if hasattr(arg, 'name'):
                arg_name = self._local_var(arg.name)
                if arg_name in self._null_init_memrefs:
                    arg_expr = f'(int64_t)({arg_expr})'
                # Fase C: if passing an int64_t* (array) to a function that expects int64_t,
                # cast to int64_t. Only for known flat-param functions (len, print, etc.)
                elif arg_name in self._alloc_result_vars or arg_name in self._declared_as_ptr:
                    # Check if callee expects int64_t* for this param
                    expects_ptr = False
                    if callee_name_for_types in self._func_ptr_params:
                        expects_ptr = i in self._func_ptr_params[callee_name_for_types]
                    elif callee_name_for_types in self._func_ptr_param_types:
                        ptypes = self._func_ptr_param_types[callee_name_for_types]
                        if i < len(ptypes):
                            expects_ptr = ptypes[i] == 'int64_t*'
                    if not expects_ptr:
                        arg_expr = f'(int64_t)({arg_expr})'
            
            # Array passing: if callee expects int64_t* but argument is int64_t
            # (e.g., passing an array handle to a function with int64_t* param),
            # add explicit cast so C doesn't error.
            if callee_name_for_types and i < 20:
                expects_ptr = False
                if callee_name_for_types in self._func_ptr_params:
                    expects_ptr = i in self._func_ptr_params[callee_name_for_types]
                elif callee_name_for_types in self._func_ptr_param_types:
                    ptypes = self._func_ptr_param_types[callee_name_for_types]
                    if i < len(ptypes):
                        expects_ptr = ptypes[i] == 'int64_t*'
                if expects_ptr:
                    # Only cast if not already a pointer expression
                    if '(int64_t*)' not in arg_expr and '&' not in arg_expr[:3]:
                        arg_expr = f'(int64_t*)({arg_expr})'
            
            # internal-ref: f64-param van callee + int-arg → converteer naar double-bits.
            # Zonder cast ging een int-argument als 2 → 4.94e-323 door het leven.
            if callee_name_for_types in self._func_f64_params:
                f64p = self._func_f64_params[callee_name_for_types]
                if i in f64p and not self._is_float_value(arg):
                    arg_expr = f'_nc_to_float({arg_expr})'

            arg_exprs.append(arg_expr)

        # Determine function name
        if inst.is_indirect and hasattr(inst, 'function') and isinstance(inst.function, Register):
            # Indirect call via function pointer
            fptr = self._resolve_operand(inst.function, stmts)
            args_str = ', '.join(arg_exprs)
            # Build a proper C function pointer type signature based on arg count.
            # ISO C forbids (*)(...) — must have at least one named param.
            # Since all NC values are int64_t, we use (int64_t, int64_t, ...) pattern.
            n_args = len(arg_exprs)
            if n_args == 0:
                ptr_type = 'int64_t(*)(void)'
            elif n_args == 1:
                ptr_type = 'int64_t(*)(int64_t)'
            elif n_args == 2:
                ptr_type = 'int64_t(*)(int64_t, int64_t)'
            elif n_args == 3:
                ptr_type = 'int64_t(*)(int64_t, int64_t, int64_t)'
            else:
                ptr_type = 'int64_t(*)(int64_t, int64_t, int64_t, int64_t)'
            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                stmts.append(f'int64_t {dest} = (({ptr_type}){fptr})({args_str});')
            else:
                stmts.append(f'(({ptr_type}){fptr})({args_str});')
        else:
            # Direct call
            raw_name = ''
            is_fnptr_call = False
            if hasattr(inst, 'function'):
                # Parameter-shadow codegen fix: if the callee name matches a parameter
                # of the current function (e.g. a callback like `compare` in
                # fn quick(arr, compare)), emit a fnptr cast call instead of a direct
                # call — the parameter is an int64_t holding a function address, not a
                # C function symbol, even if the name collides with a known function.
                _fn_obj = inst.function
                _shadow_name = ''
                if isinstance(_fn_obj, GlobalSymbol):
                    _shadow_name = _fn_obj.name
                elif isinstance(_fn_obj, Register):
                    _shadow_name = _fn_obj.name
                elif isinstance(_fn_obj, str):
                    _shadow_name = _fn_obj
                if (_shadow_name and _shadow_name in self._current_func_params
                        and _shadow_name not in self._names_used_as_value):
                    raw_name = _shadow_name
                    is_fnptr_call = True
                elif (_shadow_name and _shadow_name in self._current_local_vars
                        and _shadow_name not in self._names_used_as_value):
                    # Local-variable-shadow codegen fix: if the callee name matches a local variable
                    # (e.g. random_bytes, chars), emit a fnptr cast call instead of a direct call.
                    raw_name = _shadow_name
                    is_fnptr_call = True
                elif isinstance(inst.function, GlobalSymbol):
                    raw_name = inst.function.name
                    # Treat as fnptr only if truly unknown (not a runtime func, not renamed)
                    # For functions defined in other modules (combined build), rely on forward declarations
                    _all_renamed = set(RENAME_MAP.values()) | set(RUNTIME_RENAME_MAP.values())
                    # Also recognize __builtin_* as runtime functions
                    is_known_runtime = raw_name.startswith('__builtin_') or raw_name.startswith('__nc_')
                    if (raw_name not in self._defined_func_names
                        and raw_name not in self.all_func_names
                        and raw_name not in STANDARD_RUNTIME
                        and raw_name not in RENAME_MAP
                        and raw_name not in RUNTIME_RENAME_MAP
                        and raw_name not in self.func_decls
                        and raw_name not in self._all_known_funcs
                        and raw_name not in _all_renamed
                        and not is_known_runtime):
                        # Don't use fnptr cast — emit direct call with extern decl.
                        # Track arity for proper extern declaration.
                        n_args = len(inst.arguments) if hasattr(inst, 'arguments') else 0
                        prev = self._unknown_extern_arity.get(raw_name, 0)
                        self._unknown_extern_arity[raw_name] = max(prev, n_args)
                        self._unknown_extern_fns.add(raw_name)
                elif isinstance(inst.function, Register):
                    raw_name = inst.function.name
                    # Parameter-shadow codegen fix: if the register name is a parameter
                    # of the current function (e.g. a callback like `compare` in
                    # fn quick(arr, compare)), emit a fnptr cast call instead of a direct
                    # call — the parameter is an int64_t holding a function address, not a
                    # C function symbol, even if the name collides with a known function.
                    if (raw_name in self._current_func_params
                            and raw_name not in self._names_used_as_value):
                        is_fnptr_call = True
                    elif (raw_name in self._current_local_vars
                          and raw_name not in self._names_used_as_value):
                        # Local-variable-shadow codegen fix: if the register name is a local variable
                        # (e.g. random_bytes, chars), emit a fnptr cast call instead of a direct call.
                        is_fnptr_call = True
                    elif raw_name not in self._defined_func_names and raw_name not in self.all_func_names:
                        is_fnptr_call = True
                elif isinstance(inst.function, str):
                    raw_name = inst.function
                else:
                    raw_name = str(inst.function)

            if is_fnptr_call:
                # Unknown register used as function: emit fn pointer cast
                fptr = self._resolve_operand(inst.function, stmts)
                args_str = ', '.join(arg_exprs)
                # Build proper C function pointer type (ISO C forbids (*)(...))
                n_args = len(arg_exprs)
                if n_args == 0:
                    ptr_type = 'int64_t(*)(void)'
                elif n_args == 1:
                    ptr_type = 'int64_t(*)(int64_t)'
                elif n_args == 2:
                    ptr_type = 'int64_t(*)(int64_t, int64_t)'
                elif n_args == 3:
                    ptr_type = 'int64_t(*)(int64_t, int64_t, int64_t)'
                else:
                    ptr_type = 'int64_t(*)(int64_t, int64_t, int64_t, int64_t)'
                if inst.dest:
                    dest = c_safe_name(inst.dest.name)
                    stmts.append(f'int64_t {dest} = (({ptr_type}){fptr})({args_str});')
                else:
                    stmts.append(f'(({ptr_type}){fptr})({args_str});')
                return stmts

            # Apply renames (only for external functions, not self-defined)
            # internal-ref: cross-backend funcs (zelfde module, andere backend)
            # zijn ook self-defined — géén RUNTIME_RENAME_MAP op user-funcs.
            if raw_name in self._defined_func_names or \
                    raw_name in getattr(self, '_cross_backend_funcs', {}):
                # Self-defined: use C-safe name (with RENAME_MAP for C conflicts)
                # OVERLOAD: if this function is overloaded, resolve by argument count
                if raw_name in self._overload_names:
                    n_args = len(arg_exprs)
                    # Try type-aware resolution: build type_sig from argument expressions
                    type_sig_parts = []
                    for ae in arg_exprs:
                        if ae.startswith('(int64_t)(uintptr_t)') or ae.startswith('(const char*') or '(char*)' in ae:
                            type_sig_parts.append('s')
                        elif 'ULL' in ae and '/*' in ae:
                            # Float literal: IEEE 754 bit pattern
                            type_sig_parts.append('d')
                        elif ae in self._alloc_result_vars or ae in getattr(self, '_declared_as_ptr', set()):
                            type_sig_parts.append('p')
                        else:
                            type_sig_parts.append('i')
                    type_sig = ''.join(type_sig_parts)
                    # Try (name, n_args, type_sig) first, fallback to (name, n_args)
                    key3 = (raw_name, n_args, type_sig)
                    if key3 in self._overload_mangle:
                        c_name = self._overload_mangle[key3]
                    else:
                        c_name = self._func_name(raw_name, is_definition=True, nparams=n_args)
                else:
                    c_name = self._func_name(raw_name, is_definition=True)
            else:
                # External: apply both RENAME_MAP and RUNTIME_RENAME_MAP
                c_name = RENAME_MAP.get(raw_name, RUNTIME_RENAME_MAP.get(raw_name, raw_name))
                c_name = c_safe_name(c_name)

            # FLOAT PRINTING: if print() is called with a float argument,
            # redirect to __nc_print_float_impl for correct display
            if raw_name == 'print' and len(arg_exprs) == 1 and inst.arguments:
                if self._is_float_value(inst.arguments[0]):
                    c_name = '__nc_print_float_impl'

            # C-Rev2: redirect runtime functions to NoodleDB equivalents
            if self.use_noodledb:
                if c_name == 'noodle_alloc':
                    # Fase B: raw pointer allocation (identical to STD mode)
                    # Returns int64_t* directly — no handle overhead
                    c_name = 'ndb_alloc_raw'
                elif c_name in ('len', '__len__', '__builtin_array_length'):
                    # Fase B: raw pointer → ndb_raw_len, handle → ndb_rt_len
                    # Check the NIR argument object (not the C expression string)
                    is_raw_ptr = False
                    if inst.arguments:
                        arg0 = inst.arguments[0]
                        if hasattr(arg0, 'name'):
                            arg0_name = self._local_var(arg0.name)
                            is_raw_ptr = arg0_name in self._alloc_result_vars
                    if is_raw_ptr:
                        c_name = 'ndb_raw_len'
                        # Remove the (int64_t) cast from args — ndb_raw_len expects int64_t*
                        if inst.arguments and hasattr(inst.arguments[0], 'name'):
                            raw_name = self._local_var(inst.arguments[0].name)
                            arg_exprs[0] = raw_name
                    elif arg_exprs and arg_exprs[0].strip() in self._handle_vars:
                        c_name = 'ndb_rt_len'
                elif c_name in ('noodle_free', '__builtin_free'):
                    # C-Rev2: free() is a no-op in NDB mode — NDB uses refcounting
                    free_args = ', '.join(arg_exprs)
                    stmts.append(f'// NDB: free({free_args}) — no-op (refcounted)')
                    if inst.dest:
                        dest = c_safe_name(inst.dest.name)
                        if dest not in self._declared_locals:
                            stmts.append(f'int64_t {dest} = 0; // free result')
                            self._declared_locals.add(dest)
                    return stmts

            args_str = ', '.join(arg_exprs)
            # printf/nc_printf: eerste arg is const char* fmt — cast expliciet.
            if c_name in ('nc_printf', 'printf') and arg_exprs:
                if not arg_exprs[0].strip().startswith('(const char*'):
                    arg_exprs[0] = f'(const char*)(intptr_t)({arg_exprs[0]})'
                args_str = ', '.join(arg_exprs)
            # Pointer-params: cast int64-args expliciet naar int64_t* (de callee-
            # C-signatuur vraagt pointers; uintptr_t-roundtrip is waarde-besparend).
            _pkinds = getattr(self, 'func_param_kinds', {}).get(c_name)
            # NOO-3455 (5dec): runtime-functies zonder geregistreerde param-kinds
            # (STANDARD_RUNTIME, bv. __nc_string_length) krijgen de 'val'-richting
            # uit hun tabel-signatuur: een int64-param die een pointer-declared
            # call-temporary krijgt (int64_t* t = all(arr); length(t)) werd raw
            # doorgegeven -> 'incompatible pointer to integer conversion' (15
            # stdlib-modules: interpreter/lexer/macros/mode/xlsx/yaml/...).
            # Alleen de val-richting wordt toegevoegd; de ptr-richting blijft
            # voorbehouden aan geregistreerde param-kinds (bestaand gedrag).
            _sr_kinds_noo3455 = None
            if not _pkinds:
                for _sr_key in (c_name, raw_name):
                    _sr = STANDARD_RUNTIME.get(_sr_key) if _sr_key in STANDARD_RUNTIME else None
                    if _sr and len(_sr) > 1 and isinstance(_sr[1], (list, tuple)):
                        _sr_kinds_noo3455 = ['ptr' if '*' in str(_t) else 'val' for _t in _sr[1]]
                        break
            if _pkinds:
                for _ai in range(min(len(arg_exprs), len(_pkinds))):
                    _ae = arg_exprs[_ai].strip()
                    _is_ident = _ae.isidentifier()
                    _ptr_arg = _is_ident and (_ae in getattr(self, '_declared_as_ptr', set())
                                              or _ae in getattr(self, '_ptr_temporaries', set()))
                    if _pkinds[_ai] == 'ptr':
                        _already = _ae.startswith('(int64_t*)')
                        # NOO-3455 (5dec): de `_declared_as_ptr`-shortcut verviel.
                        # Een pointer-PARAMETER wordt in de body soms als
                        # int64-waarde geemit (`int64_t arg = (int64_t)dest`),
                        # terwijl de naam wel in _declared_as_ptr staat ->
                        # geen cast -> 'passing int64_t to parameter of type
                        # int64_t*' (contextlib.nc ffi_copy -> copy__3). De
                        # uintptr_t-roundtrip is waarde-besparend voor een
                        # echte pointer-local, dus altijd casten is veilig.
                        if not _already:
                            arg_exprs[_ai] = f'(int64_t*)(uintptr_t)({arg_exprs[_ai]})'
                    elif _pkinds[_ai] == 'val' and _ptr_arg:
                        # NOO-3455 (4dec): inverse richting — val-param (int64_t)
                        # krijgt pointer-declared arg → coerce naar int64
                        # (bijv. noodle_free(ptr_var) via de gewone call-site).
                        arg_exprs[_ai] = f'(int64_t)(uintptr_t)({_ae})'
                # NOO-3455 (5dec): args_str opbouwen — de arg_exprs-wijzigingen
                # hierboven gingen verloren omdat args_str vóór dit blok werd
                # gezet en alléén in dezuster-takken opnieuw werd samengevoegd
                # (dead cast: contextlib.nc ffi_copy -> copy__3 bleef zonder
                # cast). Let op: heen-en-weer-casts zijn waarde-bespareend.
                args_str = ', '.join(arg_exprs)
            elif _sr_kinds_noo3455:
                for _ai in range(min(len(arg_exprs), len(_sr_kinds_noo3455))):
                    _ae = arg_exprs[_ai].strip()
                    if _sr_kinds_noo3455[_ai] == 'val' and _ae.isidentifier() and (
                            _ae in getattr(self, '_declared_as_ptr', set())
                            or _ae in getattr(self, '_ptr_temporaries', set())):
                        arg_exprs[_ai] = f'(int64_t)(uintptr_t)({_ae})  /* NOO-3455 val-param */'
                args_str = ', '.join(arg_exprs)
            elif (raw_name in getattr(self, '_unknown_extern_fns', set())
                  or raw_name in getattr(self, '_all_known_funcs', set())) \
                    and raw_name not in _Noo3455Variadic:
                # NOO-3455 (5dec): generieke val-richting voor extern-callees met
                # alléén-int64_t-prototype (geen geregistreerde param-kinds, niet in
                # STANDARD_RUNTIME): `int64_t* t = expand_all(..); append(obj, t)`
                # (macros.nc/slice.nc/typecheck.nc-klasse). De callee-prototypes
                # worden door deze generator zelf met int64_t-params geemit, dus de
                # cast is waarde-besparend (uintptr_t-roundtrip) en altijd juist.
                # Let op: _int64_param_externs wordt pas in de post-pass gevuld
                # (extern-regels worden na de functie-body's ingevoegd), daarom
                # hier de bronverzamelingen zelf (onbekend extern / cross-module
                # known-funcs); variadische fmt-functies uitgesloten.
                for _ai in range(len(arg_exprs)):
                    _ae = arg_exprs[_ai].strip()
                    if _ae.isidentifier() and (_ae in getattr(self, '_declared_as_ptr', set())
                                               or _ae in getattr(self, '_ptr_temporaries', set())):
                        arg_exprs[_ai] = f'(int64_t)(uintptr_t)({_ae})  /* NOO-3455 i64-extern val-param */'
                args_str = ', '.join(arg_exprs)
            # NOO-3455 (5dec): functie-designator als argument. Een NC-fn die als
            # waarde wordt doorgegeven (contextlib.nc `context_manager_with_callbacks(
            # timer_enter_wrapper, timer_exit_wrapper, data)`) wordt als kale
            # functie-designator geemit; de callee-prototypes dragen int64_t-params
            # -> 'incompatible pointer to integer conversion passing
            # int64_t (int64_t*) to parameter of type int64_t' (contextlib 10x,
            # threading_module 2x). Oplossing: adres-vorm + uintptr_t-roundtrip
            # (waarde-besparend, gelijk aan hoe fnptr's al als int64 reizen).
            # Alleen als de naam GEEN lokale/param van de huidige functie is
            # (die schaduwen de functie, _current_local_vars/_current_func_params).
            for _ai in range(len(arg_exprs)):
                _ae = arg_exprs[_ai].strip()
                if (_ae.isidentifier()
                        and _ae not in getattr(self, '_current_local_vars', set())
                        and _ae not in getattr(self, '_current_func_params', set())
                        and (_ae in self.all_func_names or _ae in self._defined_func_names
                             or _ae in getattr(self, '_unknown_extern_fns', set())
                             or _ae in getattr(self, '_all_known_funcs', set())
                             or _ae in STANDARD_RUNTIME or _ae in RENAME_MAP)):
                    arg_exprs[_ai] = f'(int64_t)(uintptr_t)(&{_ae})  /* NOO-3455 fn-designator */'
            args_str = ', '.join(arg_exprs)
            # (print van de raw bits, stil fout); een float-argument (f64-var,
            # fmul/fadd/... resultaat, f64-return van een call, float-literal)
            # moet als double geformatteerd worden. Redirect naar
            # __nc_format_f64(bits, NULL) (internal-ref helper: %g via leeg fmt).
            if (c_name == 'nc_str' and len(arg_exprs) == 1
                    and inst.arguments and self._is_float_value(inst.arguments[0])):
                _fs_arg = arg_exprs[0]
                if inst.dest:
                    dest = c_safe_name(inst.dest.name)
                    # zelfde emissie-patroon als to_float-intercept hieronder:
                    # internal-ref pre-pass stript 'int64_t' en pre-declareert bovenin
                    stmts.append(f'int64_t {dest} = __nc_format_f64({_fs_arg}, 0);  // internal-ref nc_str(f64)')
                else:
                    stmts.append(f'__nc_format_f64({_fs_arg}, 0);  // internal-ref nc_str(f64)')
                return stmts

            # Intercept to_float/to_int → use static inline versions for zero overhead
            # internal-ref: ONVOORWAARDELIJK declareren (géén _declared_locals-guard).
            # De SELFHOST-046 pre-pass zet CallInst-dests vóóruit in
            # _declared_locals, dus de oude guard emitte een KALE assignment;
            # de internal-ref pre-declaratiepass matcht alleen 'int64_t t_NNN ='
            # regels → t_NNN kreeg nooit een declaratie → C-error
            # 'use of undeclared identifier'. Het generieke call-pad hieronder
            # (~r7214) emit óók onvoorwaardelijk; internal-ref normaliseert beide.
            if c_name == 'to_float' and len(arg_exprs) == 1:
                if inst.dest:
                    dest = c_safe_name(inst.dest.name)
                    stmts.append(f'int64_t {dest} = _nc_to_float({args_str});  // internal-ref')
                else:
                    stmts.append(f'_nc_to_float({args_str});')
                return stmts
            if c_name == 'to_int' and len(arg_exprs) == 1:
                if inst.dest:
                    dest = c_safe_name(inst.dest.name)
                    stmts.append(f'int64_t {dest} = _nc_to_int({args_str});  // internal-ref')
                else:
                    stmts.append(f'_nc_to_int({args_str});')
                return stmts

            # Pad/truncate arguments to match function's parameter count (workaround for NIR arg mismatches)
            # Skip padding for overloaded functions — they use exact param count matching
            if c_name in self._func_param_counts and raw_name not in self._overload_names:
                expected = self._func_param_counts[c_name]
                if len(arg_exprs) < expected:
                    # internal-ref: stil aanvullen met '0'-literals maakt under-arity
                    # calls (ndb_api_connect() -> ndb_api_connect(0,0) -> NULL
                    # deref -> SEGV) onzichtbaar. De NIR-converter checkt dit nu
                    # op bron-niveau (_check_call_arity); deze padding blijft
                    # alleen als vangnet voor calls die de NIR-check niet zag
                    # (externen zonder prescan-signatuur). Emit een warning op
                    # stderr zodat het nooit meer volledig stil is.
                    if raw_name in getattr(self, '_defined_func_names', set()):
                        import sys as _sys1411
                        print(
                            f"[WARN] internal-ref: call to '{raw_name}' with "
                            f"{len(arg_exprs)} arg(s), expected {expected} — "
                            f"padding with 0 (NIR arity-check missed this site)",
                            file=_sys1411.stderr)
                    while len(arg_exprs) < expected:
                        arg_exprs.append('0')
                    args_str = ', '.join(arg_exprs)
                elif len(arg_exprs) > expected and raw_name in self._defined_func_names:
                    # Truncate extra args for locally-defined functions (NIR sometimes adds self/receiver)
                    arg_exprs = arg_exprs[:expected]
                    args_str = ', '.join(arg_exprs)
            
            # Also pad for builtin/runtime functions with known param counts
            # Only pad (too few args) — never truncate (would change semantics)
            if raw_name in STANDARD_RUNTIME and raw_name not in self._overload_names:
                expected = len(STANDARD_RUNTIME[raw_name][1])
                if len(arg_exprs) < expected:
                    while len(arg_exprs) < expected:
                        arg_exprs.append('0')
                    args_str = ', '.join(arg_exprs)

            # Determine return type
            ret_type = STANDARD_RUNTIME.get(raw_name, (None, None))[0]
            if raw_name in self.func_decls:
                ret_type = self.func_decls[raw_name]
            # OVERLOAD: also check mangled name
            if c_name in self.func_decls:
                ret_type = self.func_decls[c_name]

            if inst.dest:
                dest = c_safe_name(inst.dest.name)
                # BUG-1: track alloc return values for memref reassign detection
                if c_name in ('noodle_alloc', 'ndb_alloc_raw', 'ndb_rt_alloc_i64', '__builtin_alloc', 'calloc'):
                    self._alloc_result_vars.add(dest)
                if ret_type == 'void':
                    # Void function but NIR expects a result — declare dest as 0
                    stmts.append(f'{c_name}({args_str});')
                    if dest not in self._declared_locals:
                        stmts.append(f'int64_t {dest} = 0; // void-call result')
                        self._declared_locals.add(dest)
                else:
                    # Typed: use return type for dest declaration
                    # Type-aware: alloc/PTR_RETURN_FUNCS return pointers
                    # Fase E: if CallInst has result_type (from f64[] etc.), use it
                    if c_name in ('noodle_alloc', 'ndb_alloc_raw', '__builtin_alloc', 'calloc', 'malloc'):
                        dtype = self._nir_type_to_c_ptr(getattr(inst, 'result_type', None))
                        # OPT-002: track element type for typed arrays
                        elem_type = self._nir_type_to_c_elem(getattr(inst, 'result_type', None))
                        if elem_type != 'int64_t':
                            self._typed_array_elems[dest] = elem_type
                            # Cast alloc result to typed pointer (e.g. (double*)noodle_alloc(n))
                            stmts.append(f'{dtype} {dest} = ({dtype}){c_name}({args_str});')
                        else:
                            # i64[] — store pointer as int64_t (NC's everything-is-i64 model)
                            # This avoids ptr→int conversion errors on subsequent stores
                            stmts.append(f'int64_t {dest} = (int64_t)(intptr_t){c_name}({args_str});')
                    else:
                        dtype = ret_type if ret_type in ('int64_t*', 'int64_t') else 'int64_t'
                        if dtype == 'int64_t*':
                            self._ptr_temporaries.add(dest)
                        stmts.append(f'{dtype} {dest} = {c_name}({args_str});')
            else:
                if ret_type == 'void':
                    stmts.append(f'{c_name}({args_str});')
                else:
                    stmts.append(f'{c_name}({args_str});')

        return stmts

    def _gen_icmp(self, inst: ICmpInst) -> List[str]:
        """Generate C for integer comparison."""
        stmts: List[str] = []
        op1 = self._resolve_value(inst.operand1, stmts)
        op2 = self._resolve_value(inst.operand2, stmts)
        dest = c_safe_name(inst.dest.name) if inst.dest else self._new_temp()

        pred_map = {
            'eq': '==', 'ne': '!=',
            'sgt': '>', 'sge': '>=', 'slt': '<', 'sle': '<=',
            'ugt': '>', 'uge': '>=', 'ult': '<', 'ule': '<=',
        }

        pred = pred_map.get(inst.predicate, '==')

        # If inline call already declared 'dest', use assignment instead of declaration
        already_declared = any(f'int64_t {dest} = ' in s for s in stmts)
        if already_declared:
            # The inline call used 'dest' for its result. Use assignment (no type prefix).
            stmts.append(f'{dest} = ({op1} {pred} {op2});  // icmp overwrites {dest}')
        else:
            stmts.append(f'int64_t {dest} = ({op1} {pred} {op2});')

        return stmts

    def _gen_gep(self, inst: GEPInst) -> List[str]:
        """Generate C for GEP (get element pointer).
        
        Uses var_types to determine if base is an int64_t* (allocated) or
        an int64_t holding an address (param/gep result).
        
        SELFHOST-042: Uses inst.source_type for element-size-aware indexing.
        For I8 elements (char* / *int8), uses byte-level (char*) arithmetic.
        For I64 elements (int64_t* / struct), uses 8-byte (int64_t*) arithmetic.
        """
        stmts: List[str] = []
        dest = c_safe_name(inst.dest.name) if inst.dest else self._new_temp()

        # Determine element size from source_type
        is_byte_elem = False
        if hasattr(inst, 'source_type') and inst.source_type:
            if isinstance(inst.source_type, PrimitiveTypeNode):
                is_byte_elem = inst.source_type.primitive == PrimitiveType.I8
            elif isinstance(inst.source_type, PrimitiveType):
                is_byte_elem = inst.source_type == PrimitiveType.I8

        if is_byte_elem:
            self._byte_gep_results.add(dest)

        # Determine base name for type lookup
        base_name = ''
        if isinstance(inst.base_ptr, Register):
            base_name = self._local_var(inst.base_ptr.name)

        # Determine if base is a struct alloc (in _struct_alloc_names) vs
        # a container alloc (in _declared_as_ptr but NOT in _struct_alloc_names).
        # Struct allocs: base IS the struct, GEP indexes into it directly.
        # Container allocs: base holds a pointer in field 0, must dereference first.
        is_struct_alloc = base_name and base_name in self._struct_alloc_names

        # internal-ref (F8b) lever 4: construct-box -> pool-slot-adres. Vóór de
        # eerste veld-GEP krijgt de box-pointer het slot-adres
        # (pool + idx*NSLOT); alle veldwrites landen daarmee direct in de
        # pool. De set(pool, idx, box) store-back vervalt (seam 4).
        if (self._pool_inline_enabled() and base_name
                and base_name in self._pool_inline_cur().get('construct', {})):
            _pi_p, _pi_i, _pi_n = self._pool_inline_cur()['construct'][base_name]
            stmts.append(f'{base_name} = (int64_t*)(intptr_t)({_pi_p}) + ({_pi_i}) * {_pi_n};  // internal-ref pool-inline slot-addr')

        # Resolve base: for ptr vars declared as int64_t*, use name directly.
        # For val params/gep results holding addresses, resolve normally.
        if base_name and self._is_ptr(base_name):
            # Allocated vars (size > 2) are declared as int64_t* — use name directly.
            # GEP results and ptr params are int64_t — resolve normally.
            if base_name in self._declared_as_ptr:
                if base_name in getattr(self, '_boxed_struct_vars', set()):
                    # internal-ref: box bevat buffer-pointer — GEP op de buffer, via deref.
                    base = f'*{base_name}'
                elif is_struct_alloc:
                    base = base_name  # Already int64_t*, IS the struct
                elif self.use_noodledb:
                    # C-Rev2: no deref — base_name IS the handle
                    base = base_name
                elif base_name in getattr(self, '_alloc_result_vars', set()):
                    # SELFHOST-363: alloc() result is a real pointer (int64_t*),
                    # not a container holding a pointer in field 0.
                    # Use directly without dereferencing.
                    base = base_name
                else:
                    # Container alloc: must dereference to get heap pointer
                    base = f'*{base_name}'
            else:
                # Param or GEP result — it's int64_t holding an address, resolve it
                base = self._resolve_operand(inst.base_ptr, stmts)
        else:
            base = self._resolve_operand(inst.base_ptr, stmts)

        if inst.indices:
            # Calculate offset
            idx_exprs = []
            for idx_op in inst.indices:
                idx_exprs.append(self._resolve_operand(idx_op, stmts))

            # Phase 5b: NoodleDB GEP tracking (LEGACY — handle-based)
            # Fase B: With ndb_alloc_raw, arrays are raw pointers — no handle tracking needed.
            # Only apply legacy handle tracking for explicitly handle vars (old codegen path).
            if (self.use_noodledb and len(idx_exprs) == 1
                    and not is_byte_elem and not is_struct_alloc
                    and base_name
                    and base_name in self._handle_vars  # ONLY legacy handle vars
                    and base_name not in self._struct_alloc_names
                    and base_name not in self._alloc_result_vars):  # Fase B: raw pointers skip this
                # Resolve to original handle var name
                orig = self._handle_alias.get(base_name, base_name)
                # C-Rev2: NIR adds +2 header offset (NoodleArray [len, cap, elem0, ...]).
                # NDB arrays are 0-based. Subtract 2 to compensate.
                ndb_idx = f'({idx_exprs[0]} - 2)'
                self._gep_source[dest] = (orig, ndb_idx)
                # Emit a placeholder — the actual access happens in Load/Store
                stmts.append(f'int64_t {dest} = {idx_exprs[0]};  // NoodleDB GEP idx into {orig}')
                return stmts

            if len(idx_exprs) == 1:
                idx = idx_exprs[0]
                if is_byte_elem:
                    # SELFHOST-042/365: *int8/char* pointer — byte-level indexing.
                    # This MUST be checked before struct alloc, because a *int8
                    # parameter may be in _declared_as_ptr but is NOT a struct.
                    stmts.append(f'int64_t {dest} = (int64_t)(((char*){base}) + {idx});')
                elif is_struct_alloc and base_name and base_name in self._declared_as_ptr:
                    # internal-ref fix4: in use_noodledb-mode declarent een
                    # AllocInst als 'int64_t slot = 0' (handle slot), NIET als
                    # int64_t*. &slot[idx] is dan illegaal ('subscripted value
                    # is not an array'). Cast-vorm = zelfde semantiek: slot
                    # bevat het adres; ((int64_t*)slot)+idx stapt in 8B.
                    if self.use_noodledb and base_name in getattr(self, '_ndb_handle_slot_decls', set()):
                        stmts.append(f'int64_t {dest} = (int64_t)(((int64_t*){base_name}) + {idx});  // internal-ref handle-slot GEP')
                    else:
                        # SIMD-FIX: Even for declared pointer params, check if it's a float array
                        elem_check = self._typed_array_elems.get(base_name, 'int64_t')
                        # internal-ref: *T-params (i32/i16/f64/...) — GEP in sizeof(T)-stappen
                        # via source_type, ook hier (dit branch-schiert params die Pass 2
                        # als struct-base markeert; *Point-params vallen hier óók).
                        if elem_check == 'int64_t' and hasattr(inst, 'source_type') and inst.source_type:
                            _st = inst.source_type
                            _prim = None
                            if isinstance(_st, PrimitiveType):
                                _prim = _st
                            elif hasattr(_st, 'primitive'):
                                _prim = _st.primitive
                            if _prim and _prim != PrimitiveType.I64:
                                _PMAP = {PrimitiveType.F32: 'float', PrimitiveType.F64: 'double',
                                         PrimitiveType.I32: 'int32_t', PrimitiveType.I16: 'int16_t',
                                         PrimitiveType.I8: 'int8_t', PrimitiveType.BOOL: 'bool'}
                                elem_check = _PMAP.get(_prim, 'int64_t')
                        if elem_check == 'float':
                            self._float_ptr_vars.add(dest)
                            self._typed_gep_elems[dest] = 'float'
                            stmts.append(f'int64_t {dest} = (int64_t)((((float*){base_name})) + {idx});  // SIMD float GEP')
                        elif elem_check == 'double':
                            self._typed_gep_elems[dest] = 'double'
                            stmts.append(f'int64_t {dest} = (int64_t)(&{base_name}[{idx}]);  // double GEP')
                        elif elem_check in ('int32_t', 'int16_t', 'int8_t', 'bool'):
                            # internal-ref: smalle types — element-GEP + typed load/store tracking
                            self._typed_gep_elems[dest] = elem_check
                            stmts.append(f'int64_t {dest} = (int64_t)((({elem_check}*){base_name}) + {idx});  // internal-ref typed param GEP')
                        else:
                            # Struct alloc/param base (int64_t*): &base[idx] indexes into struct fields
                            stmts.append(f'int64_t {dest} = (int64_t)(&{base_name}[{idx}]);')
                else:
                    # OPT-002: Check for typed array element tracking
                    elem_type = 'int64_t'
                    # Look up base_name in typed array tracking
                    if base_name and base_name in self._typed_array_elems:
                        elem_type = self._typed_array_elems[base_name]
                    # Also check via _local_var resolution
                    if elem_type == 'int64_t' and base_name:
                        resolved = self._local_var(base_name) if hasattr(self, '_local_var') else base_name
                        if resolved in self._typed_array_elems:
                            elem_type = self._typed_array_elems[resolved]

                    # SIMD-FIX: Check GEP source_type for float types
                    if elem_type == 'int64_t' and hasattr(inst, 'source_type') and inst.source_type:
                        st = inst.source_type
                        prim = None
                        if isinstance(st, PrimitiveType):
                            prim = st
                        elif hasattr(st, 'primitive'):
                            prim = st.primitive
                        if prim:
                            if prim == PrimitiveType.F32:
                                elem_type = 'float'
                            elif prim == PrimitiveType.F64:
                                elem_type = 'double'
                            # internal-ref: ook niet-float smalle types — GEP moet
                            # in sizeof(elem)-stappen stappen, niet i64-slots.
                            elif prim == PrimitiveType.I32:
                                elem_type = 'int32_t'
                            elif prim == PrimitiveType.I16:
                                elem_type = 'int16_t'
                            elif prim == PrimitiveType.I8:
                                elem_type = 'int8_t'
                            elif prim == PrimitiveType.BOOL:
                                elem_type = 'bool'

                    if elem_type not in ('int64_t', 'double'):
                        # Typed pointer arithmetic: correct element size
                        self._typed_gep_elems[dest] = elem_type
                        # SIMD-FIX: Track float-typed GEP results so loads/stores
                        # can use *(float*) instead of *(int64_t*).
                        if not hasattr(self, '_float_ptr_vars'):
                            self._float_ptr_vars = set()
                        if elem_type == 'float':
                            self._float_ptr_vars.add(dest)
                            # Also track the destination variable name (without prefix)
                            self._float_ptr_vars.add(dest.lstrip('_v_'))
                        ptr_type = f'{elem_type}*'
                        stmts.append(f'int64_t {dest} = (int64_t)((({ptr_type}){base}) + {idx});  // OPT-002 typed GEP')
                    else:
                        # Check if source_type is a struct — use correct element size
                        struct_elem_size = None
                        if hasattr(inst, 'source_type') and inst.source_type:
                            st = inst.source_type
                            # StructType has 'name' and 'fields'
                            st_name = getattr(st, 'name', None)
                            if st_name and hasattr(st, 'fields'):
                                nfields = len(st.fields)
                                # flattened_field_count for nested structs
                                if hasattr(st, 'flattened_field_count'):
                                    try:
                                        nfields = st.flattened_field_count()
                                    except:
                                        pass
                                struct_elem_size = nfields * 8
                                self._struct_gep_elems[dest] = struct_elem_size

                        if struct_elem_size and struct_elem_size != 8:
                            # Struct array: idx * sizeof(struct) bytes
                            stmts.append(f'int64_t {dest} = (int64_t)(((char*){base}) + ({idx}) * {struct_elem_size});  // struct array GEP')
                        else:
                            # Default: int64_t* (8-byte steps)
                            if getattr(inst, "bounds_check", False) and self._bounds_enabled():
                                # internal-ref (F5): gecheckte container-index.
                                # idx is de +2-adjusted index; raw i = idx - 2.
                                stmts.extend(self._emit_bounds_check(
                                    dest, base,
                                    f'(({idx}) - 2)'))
                            else:
                                stmts.append(f'int64_t {dest} = (int64_t)(((int64_t*){base}) + {idx});')
            else:
                # Multi-index: accumulate offsets
                if is_byte_elem:
                    gep_temp = self._new_gep()
                    stmts.append(f'char* {gep_temp} = (char*){base};')
                    for idx_expr in idx_exprs:
                        next_temp = self._new_gep()
                        stmts.append(f'char* {next_temp} = {gep_temp} + {idx_expr};')
                        gep_temp = next_temp
                    stmts.append(f'int64_t {dest} = (int64_t)(intptr_t){gep_temp};')
                else:
                    gep_temp = self._new_gep()
                    stmts.append(f'int64_t* {gep_temp} = (int64_t*){base};')
                    for idx_expr in idx_exprs:
                        next_temp = self._new_gep()
                        stmts.append(f'int64_t* {next_temp} = {gep_temp} + {idx_expr};')
                        gep_temp = next_temp
                    stmts.append(f'int64_t {dest} = (int64_t)(intptr_t){gep_temp};')
            # dest is already marked as 'ptr' by _infer_types
        else:
            stmts.append(f'int64_t {dest} = {base};')

        return stmts

    def _gen_bitcast(self, inst: BitcastInst) -> List[str]:
        """Generate C for bitcast (type reinterpretation).

        SELFHOST-362: When the source is a pointer (alloc result, ptr param),
        the bitcast dest must also be declared as int64_t* — otherwise the
        pointer type is lost and subsequent GEP/load/store operations crash
        with 'makes integer from pointer without a cast'.

        SELFHOST-362b: When the source is a plain int64_t (e.g. a string
        literal address stored in a local var) and dst_type is pointer,
        use int64_t (not int64_t*) to avoid 'makes pointer from integer'.
        The actual cast to pointer happens at the call site (e.g. free()).
        """
        stmts: List[str] = []
        value = self._resolve_operand(inst.value, stmts)
        dest = c_safe_name(inst.dest.name) if inst.dest else self._new_temp()

        # NOO-3455 (5dec): functie-designator als cast-bron (`fn_name as *void`,
        # log.nc handler.write_fn). De designator is in C een functie, geen int64
        # -> 'incompatible pointer to integer conversion initializing int64_t with
        # int64_t (int64_t*)'. Adres-vorm + uintptr_t-roundtrip, gelijk aan de
        # argument-vorm in _gen_call. Alleen als de naam geen lokale/param is.
        _v_noo3455 = value.strip()
        if (_v_noo3455.isidentifier()
                and _v_noo3455 not in getattr(self, '_current_local_vars', set())
                and _v_noo3455 not in getattr(self, '_current_func_params', set())
                and (_v_noo3455 in self.all_func_names or _v_noo3455 in self._defined_func_names
                     or _v_noo3455 in getattr(self, '_all_known_funcs', set())
                     or _v_noo3455 in STANDARD_RUNTIME or _v_noo3455 in RENAME_MAP)):
            value = f'(int64_t)(uintptr_t)(&{_v_noo3455})  /* NOO-3455 fn-designator cast */'

        # Check if source is a pointer (alloc result, ptr param, or ptr-typed var)
        src_is_ptr = False
        if isinstance(inst.value, Register):
            src_name = c_safe_name(inst.value.name)
            if src_name in self._var_rename:
                src_name = self._var_rename[src_name]
            if src_name in self._declared_as_ptr:
                src_is_ptr = True
            elif src_name in self._alloc_result_vars:
                src_is_ptr = True
            elif self.var_types.get(src_name) == 'ptr':
                src_is_ptr = True

        # NOO-3455: `ptr as int64` (dst_type i64) = NC-model int: dest is int64_t,
        # NIET int64_t*. Anders 'incompatible pointer to integer conversion' zodra de
        # waarde als int-argument wordt gebruikt (ndb_flat_set(arr, i, row as int64)
        # in noodledb_sql_executor: 25+ stdlib-modules cc-faal). Echte pointer-casts
        # (dst_type = struct/ptr) volgen ongewijzigd de tak hieronder.
        _dt_noo3455 = str(getattr(inst, 'dst_type', '') or '')
        if src_is_ptr and _dt_noo3455 == 'i64':
            stmts.append(f'int64_t {dest} = (int64_t)(uintptr_t)({value});  // NOO-3455 ptr -> int64')
            return stmts

        if src_is_ptr:
            # Source is pointer: dest inherits int64_t* (preserves pointer type)
            # But if source was declared as plain int64_t (e.g. call result
            # from a function returning pointer), we need an explicit cast
            # to avoid 'makes pointer from integer without a cast'.
            if isinstance(inst.value, Register):
                src_name_raw = c_safe_name(inst.value.name)
                if src_name_raw in self._var_rename:
                    src_name_raw = self._var_rename[src_name_raw]
                # If source is a plain int64_t (not in declared_as_ptr/alloc_result),
                # it was declared as int64_t by a CallInst. Cast explicitly.
                # OPT-006-gepromote scalars ÉN call-result allocs (int64_t-
                # gedeclare) moeten expliciet gecast; alléén een échte
                # int64_t*-declaratie (in _declared_as_ptr) mag direct.
                _src_promoted = src_name_raw in getattr(self, '_scalar_promoted', set())
                if _src_promoted or src_name_raw not in self._declared_as_ptr:
                    stmts.append(f'int64_t* {dest} = (int64_t*)(uintptr_t){value};')
                else:
                    stmts.append(f'int64_t* {dest} = {value};')
            else:
                stmts.append(f'int64_t* {dest} = (int64_t*)(uintptr_t){value};')
            self._declared_as_ptr.add(dest)
            self._alloc_result_vars.add(dest)
        else:
            # Source is not a pointer (int, literal, etc).
            # internal-ref: If this is an int→float64 cast (`x as float64`),
            # use _nc_to_float to get IEEE754 bits, not raw int assignment.
            src_name_bc = ''
            if isinstance(inst.value, Register):
                src_name_bc = c_safe_name(inst.value.name)
            src_is_int = not self._is_float_value(inst.value)
            dst_is_float = False
            if hasattr(inst, 'dst_type') and inst.dst_type:
                dt = str(inst.dst_type).lower()
                if 'f64' in dt or 'double' in dt or 'float' in dt:
                    dst_is_float = True
            if src_is_int and dst_is_float:
                # int64 → float64: convert integer to IEEE754 double bits
                # NOO-3455: bron = pointer-declared call-temp (int64_t*) -> eerst naar int64
                # (rate_limit.nc `bucket = dict_remove(..) as float` -> 'incompatible pointer
                # to integer conversion passing int64_t* to parameter of type int64_t').
                if (isinstance(inst.value, Register) and c_safe_name(inst.value.name) in self._ptr_temporaries) \
                        or value.strip().startswith('(int64_t*)'):
                    value = f'(int64_t)(uintptr_t)({value})'
                stmts.append(f'int64_t {dest} = _nc_to_float({value});  // internal-ref int→float64 cast')
            elif isinstance(inst.value, Register) and self._ptr_temporaries and c_safe_name(inst.value.name) in self._ptr_temporaries:
                # NOO-3455: bron = call-temp van een pointer-returnende fn
                # (int64_t*-declared, bv. `dict_remove(...) as *CacheEntry`
                # in cache.nc). NC-model = alles int64: expliciet naar int64,
                # anders 'incompatible pointer to integer conversion'.
                stmts.append(f'int64_t {dest} = (int64_t)(uintptr_t)({value});  // NOO-3455 ptr-call-result -> int64')
            elif not src_is_int and not dst_is_float:
                # float64 → int64: truncate the double to integer
                stmts.append(f'int64_t {dest} = _nc_to_int({value});  // internal-ref float64→int cast')
            else:
                stmts.append(f'int64_t {dest} = {value};')
        return stmts

    def _gen_select(self, inst: SelectInst) -> List[str]:
        """Generate C for select (ternary)."""
        stmts: List[str] = []
        cond = self._resolve_operand(inst.condition, stmts)
        true_val = self._resolve_operand(inst.true_value, stmts)
        false_val = self._resolve_operand(inst.false_value, stmts)
        dest = c_safe_name(inst.dest.name) if inst.dest else self._new_temp()
        stmts.append(f'int64_t {dest} = ({cond}) ? {true_val} : {false_val};')
        # internal-ref: registreer dest zodat latere stores de var kennen
        # (zonder dit fallbackt _resolve_register naar string-const)
        if dest not in self._declared_locals:
            self._declared_locals.add(dest)
        return stmts

    def _gen_null_ptr(self, inst: NullPtrInst) -> List[str]:
        """Generate C for null pointer."""
        dest = c_safe_name(inst.result.name) if inst.result else self._new_temp()
        return [f'int64_t {dest} = 0;']

    def _gen_is_null(self, inst: IsNullInst) -> List[str]:
        """Generate C for is_null check."""
        stmts: List[str] = []
        operand = self._resolve_operand(inst.operand, stmts)
        dest = c_safe_name(inst.result.name) if inst.result else self._new_temp()
        stmts.append(f'int64_t {dest} = ({operand} == 0);')
        return stmts

    def _gen_null_coalescing(self, inst: NullCoalescingInst) -> List[str]:
        """Generate C for null coalescing (?? operator)."""
        stmts: List[str] = []
        nullable = self._resolve_operand(inst.nullable, stmts)
        default = self._resolve_operand(inst.default, stmts)
        dest = c_safe_name(inst.result.name) if inst.result else self._new_temp()
        stmts.append(f'int64_t {dest} = ({nullable} != 0) ? {nullable} : {default};')
        return stmts

    # -----------------------------------------------------------------------
    # Tensor / SIMD fallback
    # -----------------------------------------------------------------------

    def _gen_tensor_simd(self, inst) -> List[str]:
        """Generate C for tensor/SIMD instructions as runtime calls."""
        stmts: List[str] = []
        inst_type = type(inst).__name__

        # Try to extract dest and operands
        dest = None
        if hasattr(inst, 'dest'):
            dest = c_safe_name(inst.dest.name) if inst.dest else self._new_temp()
        elif hasattr(inst, 'result'):
            dest = c_safe_name(inst.result.name) if inst.result else self._new_temp()

        # Get operands
        ops = []
        for attr in ['operand', 'operand1', 'operand2', 'input', 'query', 'key', 'value',
                      'gamma', 'beta', 'num_heads', 'mask']:
            if hasattr(inst, attr):
                ops.append(self._resolve_operand(getattr(inst, attr), stmts))

        args = ', '.join(ops)
        runtime_fn = f'__builtin_{inst_type.lower()}'

        if dest:
            stmts.append(f'int64_t {dest} = {c_safe_name(runtime_fn)}({args});')
        else:
            stmts.append(f'{c_safe_name(runtime_fn)}({args});')

        return stmts


# ---------------------------------------------------------------------------
# Standalone test
# ---------------------------------------------------------------------------

def main():
    """Test the C code generator with a simple module."""
    from src.noodlecore.nir.ast import (
        NIRModule, Function, BasicBlock, Parameter,
        PrimitiveTypeNode, PrimitiveType, Register,
        ArithmeticInst, ReturnInst, AllocInst, StoreInst, LoadInst,
        Literal,
    )

    gen = CCodeGenerator()

    # Create a simple module: func add(a, b) -> int64 { return a + b; }
    mod = NIRModule()
    func = Function(
        name='add',
        parameters=[
            Parameter(type=PrimitiveTypeNode(PrimitiveType.I64), register=Register(name='a')),
            Parameter(type=PrimitiveTypeNode(PrimitiveType.I64), register=Register(name='b')),
        ],
        return_type=PrimitiveTypeNode(PrimitiveType.I64),
        blocks=[
            BasicBlock(label='entry', instructions=[
                ArithmeticInst(
                    opcode='add',
                    dest=Register(name='result'),
                    operand1=Register(name='a'),
                    operand2=Register(name='b'),
                ),
                ReturnInst(value=Register(name='result')),
            ]),
        ],
    )
    mod.functions.append(func)

    c_code = gen.generate(mod, 'test.nc')
    print(c_code)


if __name__ == '__main__':
    main()
