// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// pprint.nc - Pretty-print data structures for Noodle
// Ported from Python's pprint module equivalent
//
// NOO-3455: de vorige versie was JavaScript-dialect (typeof, Object.keys,
// dict-literalen, " " * n, parts.push/join/slice, closure-stream) met nul
// definities in de NC-stdlib en nul gebruikers. Nu herschreven op het
// NC-typecontract, zelfde route als parallel/workerpool/ultra_memory_manager.
//
// WAARDE-MODEL ( eerlijk ): NC is statisch getypt en heeft geen typeof, dus
// pprint werkt op een getypte tagwaarde PpValue. Bouw waarden met de
// pp_*-constructors:
//   pp_null() / pp_int(v) / pp_float(v) / pp_str(s) / pp_bool(b)
//   pp_list(n) + pp_list_push(l, item)      // genummerde lijst, n = startcap
//   pp_map() + pp_map_put(m, k, v)          // afwisselend k,v in een lijst
// De opbouwvolgorde van een lijst/map is de afdrukvolgorde (no key lookup).
//
// DEVIATIES t.o.v. Python pprint (gedocumenteerd, niet genegeerd):
//   - floats: vaste 6 decimalen (__builtin_float_to_string_fixed), geen
//     shortest-round-trip-repr; NC heeft die primitive niet.
//   - sort_dicts: sorteert op de compacte repr van de key (bytes-lexico-
//     grafisch), niet op een native key-ordering.
//   - diepte-limiet: depth = -1 betekent onbeperkt; bij overschrijving van
//     de limiet staat "..." (cyclische structuren stoppen daardoor ook).

use "string.nc"
use "collections.nc"
use "gc.nc"
use "format.nc"

// ---------------------------------------------------------------
// Tagwaarden
// ---------------------------------------------------------------
// PP_NULL = 0, PP_INT = 1, PP_FLOAT = 2, PP_STR = 3, PP_BOOL = 4,
// PP_LIST = 5, PP_MAP = 6

pub struct PpValue {
    tag: int64
    i: int64        // int-waarde of bool (0/1)
    f: float64      // float-waarde
    s: str          // string-waarde
    l: *List        // lijst-elementen of afwisselend k/v-paren (map)
}

fn pp_size() -> int64 {
    return 40  // 5 velden * 8 bytes
}

fn pp_new(tag: int64) -> *PpValue {
    let o: *GCObject = gc_alloc(pp_size(), null, false)
    if o == null {
        return null
    }
    let v: *PpValue = o.data as *PpValue
    v.tag = tag
    v.i = 0
    v.f = 0.0
    v.s = ""
    v.l = null
    return v
}

// ---------------------------------------------------------------
// Constructors
// ---------------------------------------------------------------

pub fn pp_null() -> *PpValue {
    return pp_new(0)
}

pub fn pp_int(v: int64) -> *PpValue {
    let x: *PpValue = pp_new(1)
    if x == null {
        return null
    }
    x.i = v
    return x
}

pub fn pp_float(v: float64) -> *PpValue {
    let x: *PpValue = pp_new(2)
    if x == null {
        return null
    }
    x.f = v
    return x
}

pub fn pp_str(s: str) -> *PpValue {
    let x: *PpValue = pp_new(3)
    if x == null {
        return null
    }
    x.s = s
    return x
}

pub fn pp_bool(b: bool) -> *PpValue {
    let x: *PpValue = pp_new(4)
    if x == null {
        return null
    }
    x.i = 0
    if b {
        x.i = 1
    }
    return x
}

pub fn pp_list(n: int64) -> *PpValue {
    let x: *PpValue = pp_new(5)
    if x == null {
        return null
    }
    let cap: int64 = n
    if cap < 1 {
        cap = 8
    }
    x.l = list_new(cap)
    if x.l == null {
        return null
    }
    return x
}

pub fn pp_list_push(list: *PpValue, item: *PpValue) -> bool {
    if list == null || list.l == null {
        return false
    }
    return list_append(list.l, item as *void)
}

pub fn pp_list_len(list: *PpValue) -> int64 {
    if list == null || list.l == null {
        return 0
    }
    return list_len(list.l)
}

pub fn pp_list_get(list: *PpValue, i: int64) -> *PpValue {
    if list == null || list.l == null {
        return null
    }
    if i < 0 || i >= list_len(list.l) {
        return null
    }
    return list_get(list.l, i) as *PpValue
}

pub fn pp_map() -> *PpValue {
    let x: *PpValue = pp_new(6)
    if x == null {
        return null
    }
    x.l = list_new(8)
    if x.l == null {
        return null
    }
    return x
}

pub fn pp_map_put(m: *PpValue, k: *PpValue, v: *PpValue) -> bool {
    if m == null || m.l == null {
        return false
    }
    let ok1: bool = list_append(m.l, k as *void)
    let ok2: bool = list_append(m.l, v as *void)
    return ok1 and ok2
}

pub fn pp_map_len(m: *PpValue) -> int64 {
    if m == null || m.l == null {
        return 0
    }
    return list_len(m.l) / 2
}

pub fn pp_map_key_at(m: *PpValue, i: int64) -> *PpValue {
    if m == null || m.l == null {
        return null
    }
    if i < 0 || i * 2 >= list_len(m.l) {
        return null
    }
    return list_get(m.l, i * 2) as *PpValue
}

pub fn pp_map_val_at(m: *PpValue, i: int64) -> *PpValue {
    if m == null || m.l == null {
        return null
    }
    if i < 0 || i * 2 + 1 >= list_len(m.l) {
        return null
    }
    return list_get(m.l, i * 2 + 1) as *PpValue
}

// ---------------------------------------------------------------
// String-helpers
// ---------------------------------------------------------------

// internal-ref: __builtin_char_from_code geeft int64 terug; NC-string
// expects de conversie via een typed wrapper (zelfde patroon als base64.nc).
fn char_from_code(code: int64): str {
    return __builtin_char_from_code(code)
}

fn pp_repeat(s: str, n: int64) -> str {
    let out: str = ""
    let i: int64 = 0
    while i < n {
        out = string_concat(out, s)
        i = i + 1
    }
    return out
}

fn pp_str_lt(a: str, b: str) -> bool {
    let la: int64 = string_len(a)
    let lb: int64 = string_len(b)
    let n: int64 = la
    if lb < n {
        n = lb
    }
    let i: int64 = 0
    while i < n {
        let ca: int64 = string_char_at(a, i)
        let cb: int64 = string_char_at(b, i)
        if ca < cb {
            return true
        }
        if ca > cb {
            return false
        }
        i = i + 1
    }
    return la < lb
}

// Escape een string voor printen: \n \r \t \" \\ \0
// LET OP: string_char_at(s, i) geeft een ASCII-int64 (geen str!).
pub fn escape_string(s: str) -> str {
    if s == null {
        return ""
    }
    let out: str = ""
    let n: int64 = string_len(s)
    let i: int64 = 0
    while i < n {
        let code: int64 = string_char_at(s, i)
        if code == 10 {
            out = string_concat(out, "\\n")
        } else if code == 13 {
            out = string_concat(out, "\\r")
        } else if code == 9 {
            out = string_concat(out, "\\t")
        } else if code == 34 {
            out = string_concat(out, "\\\"")
        } else if code == 92 {
            out = string_concat(out, "\\\\")
        } else if code == 0 {
            out = string_concat(out, "\\0")
        } else {
            out = string_concat(out, char_from_code(code))
        }
        i = i + 1
    }
    return out
}

// ---------------------------------------------------------------
// Compacte (single-line) representatie
// ---------------------------------------------------------------

fn pp_repr_float(v: float64) -> str {
    return __builtin_float_to_string_fixed(v, 6)
}

fn pp_repr_scalar(v: *PpValue) -> str {
    if v == null {
        return "null"
    }
    let t: int64 = v.tag
    if t == 0 {
        return "null"
    }
    if t == 1 {
        return int64_to_string(v.i)
    }
    if t == 2 {
        return pp_repr_float(v.f)
    }
    if t == 3 {
        return "\"" + escape_string(v.s) + "\""
    }
    if t == 4 {
        if v.i != 0 {
            return "true"
        }
        return "false"
    }
    if t == 5 {
        return "<list>"
    }
    if t == 6 {
        return "<map>"
    }
    return "<value>"
}

fn pp_repr_compact(v: *PpValue, max_depth: int64, depth: int64) -> str {
    if v == null {
        return "null"
    }
    let t: int64 = v.tag
    if t <= 4 {
        return pp_repr_scalar(v)
    }
    if max_depth >= 0 && depth >= max_depth {
        return "..."
    }
    if t == 5 {
        let n: int64 = pp_list_len(v)
        if n == 0 {
            return "[]"
        }
        let out: str = "["
        let i: int64 = 0
        while i < n {
            if i > 0 {
                out = string_concat(out, ", ")
            }
            out = string_concat(out, pp_repr_compact(pp_list_get(v, i), max_depth, depth + 1))
            i = i + 1
        }
        out = string_concat(out, "]")
        return out
    }
    if t == 6 {
        let n: int64 = pp_map_len(v)
        if n == 0 {
            return "{}"
        }
        let out: str = "{"
        let i: int64 = 0
        while i < n {
            if i > 0 {
                out = string_concat(out, ", ")
            }
            out = string_concat(out, pp_repr_compact(pp_map_key_at(v, i), max_depth, depth + 1))
            out = string_concat(out, ": ")
            out = string_concat(out, pp_repr_compact(pp_map_val_at(v, i), max_depth, depth + 1))
            i = i + 1
        }
        out = string_concat(out, "}")
        return out
    }
    return "<value>"
}

// ---------------------------------------------------------------
// Pretty-render (multi-line waar nodig)
// ---------------------------------------------------------------

fn pp_fits_inline(items_repr_len: int64, n: int64, current_indent: int64, width: int64) -> bool {
    // 2 = open+close, 2*(n-1) = separators ", "
    let est: int64 = 2 + items_repr_len + (n - 1) * 2
    return current_indent + est <= width
}

fn pp_render_list(v: *PpValue, level: int64, indent: int64, width: int64, max_depth: int64, depth: int64, compact: bool, sort: bool) -> str {
    let n: int64 = pp_list_len(v)
    if n == 0 {
        return "[]"
    }
    let current_indent: int64 = level * indent

    // compact-repr-lengte voor de fit-beslissing
    let reprs: str = ""
    let i: int64 = 0
    while i < n {
        if i > 0 {
            reprs = string_concat(reprs, ", ")
        }
        reprs = string_concat(reprs, pp_repr_compact(pp_list_get(v, i), max_depth, depth + 1))
        i = i + 1
    }

    if compact or pp_fits_inline(string_len(reprs), n, current_indent, width) {
        return "[" + reprs + "]"
    }

    // multi-line
    let out: str = "[\n"
    let item_indent: str = pp_repeat(" ", (level + 1) * indent)
    let j: int64 = 0
    while j < n {
        out = string_concat(out, item_indent)
        out = string_concat(out, pp_render(pp_list_get(v, j), level + 1, indent, width, max_depth, depth + 1, compact, sort))
        if j < n - 1 {
            out = string_concat(out, ",")
        }
        out = string_concat(out, "\n")
        j = j + 1
    }
    let closing_indent: str = pp_repeat(" ", level * indent)
    out = string_concat(out, closing_indent)
    out = string_concat(out, "]")
    return out
}

fn pp_render_map(v: *PpValue, level: int64, indent: int64, width: int64, max_depth: int64, depth: int64, compact: bool, sort: bool) -> str {
    let n: int64 = pp_map_len(v)
    if n == 0 {
        return "{}"
    }
    let current_indent: int64 = level * indent

    // keys + vals parallel; optioneel gesorteerd op key-repr
    let keys: *List = list_new(n)
    let vals: *List = list_new(n)
    let key_reprs: *List = list_new(n)
    let i: int64 = 0
    while i < n {
        let k: *PpValue = pp_map_key_at(v, i)
        let val: *PpValue = pp_map_val_at(v, i)
        list_append(keys, k as *void)
        list_append(vals, val as *void)
        list_append(key_reprs, pp_repr_compact(k, max_depth, depth + 1) as *void)
        i = i + 1
    }
    if sort {
        // insertion-sort op key-repr (bytes-lexicografisch), drie parallelle lijsten mee
        let a: int64 = 1
        while a < n {
            let b: int64 = a - 1
            while b >= 0 and pp_str_lt(list_get(key_reprs, a) as str, list_get(key_reprs, b) as str) {
                let tk: *void = list_get(keys, b)
                list_set(keys, b, list_get(keys, a))
                list_set(keys, a, tk)
                let tv: *void = list_get(vals, b)
                list_set(vals, b, list_get(vals, a))
                list_set(vals, a, tv)
                let tr: *void = list_get(key_reprs, b)
                list_set(key_reprs, b, list_get(key_reprs, a))
                list_set(key_reprs, a, tr)
                b = b - 1
            }
            a = a + 1
        }
    }

    // compact-reprs voor de fit-beslissing
    let reprs: str = ""
    i = 0
    while i < n {
        if i > 0 {
            reprs = string_concat(reprs, ", ")
        }
        reprs = string_concat(reprs, list_get(key_reprs, i) as str)
        reprs = string_concat(reprs, ": ")
        reprs = string_concat(reprs, pp_repr_compact(list_get(vals, i) as *PpValue, max_depth, depth + 1))
        i = i + 1
    }

    if compact or pp_fits_inline(string_len(reprs), n, current_indent, width) {
        return "{" + reprs + "}"
    }

    // multi-line
    let out: str = "{\n"
    let item_indent: str = pp_repeat(" ", (level + 1) * indent)
    let j: int64 = 0
    while j < n {
        out = string_concat(out, item_indent)
        out = string_concat(out, list_get(key_reprs, j) as str)
        out = string_concat(out, ": ")
        out = string_concat(out, pp_render(list_get(vals, j) as *PpValue, level + 1, indent, width, max_depth, depth + 1, compact, sort))
        if j < n - 1 {
            out = string_concat(out, ",")
        }
        out = string_concat(out, "\n")
        j = j + 1
    }
    let closing_indent: str = pp_repeat(" ", level * indent)
    out = string_concat(out, closing_indent)
    out = string_concat(out, "}")
    return out
}

fn pp_render(v: *PpValue, level: int64, indent: int64, width: int64, max_depth: int64, depth: int64, compact: bool, sort: bool) -> str {
    if v == null {
        return "null"
    }
    let t: int64 = v.tag
    if t <= 4 {
        return pp_repr_scalar(v)
    }
    if max_depth >= 0 && depth >= max_depth {
        return "..."
    }
    if t == 5 {
        return pp_render_list(v, level, indent, width, max_depth, depth, compact, sort)
    }
    if t == 6 {
        return pp_render_map(v, level, indent, width, max_depth, depth, compact, sort)
    }
    return "<value>"
}

// ---------------------------------------------------------------
// Main API
// ---------------------------------------------------------------

pub fn pformat(value: *PpValue, indent: int64 = 4, width: int64 = 80, depth: int64 = -1, compact: bool = false, sort_dicts: bool = false) -> str {
    return pp_render(value, 0, indent, width, depth, 0, compact, sort_dicts)
}

pub fn pprint(value: *PpValue, indent: int64 = 4, width: int64 = 80, depth: int64 = -1, compact: bool = false, sort_dicts: bool = false) -> void {
    print(pformat(value, indent, width, depth, compact, sort_dicts))
}

// ---------------------------------------------------------------
// PrettyPrinter-instance (config als pointer-handle, zoals WorkerPool)
// ---------------------------------------------------------------

pub struct PpPrinter {
    indent: int64
    width: int64
    depth: int64
    compact: bool
    sort_dicts: bool
}

fn ppp_size() -> int64 {
    return 40  // 5 velden * 8 bytes
}

pub fn PrettyPrinter(indent: int64 = 4, width: int64 = 80, depth: int64 = -1, compact: bool = false, sort_dicts: bool = false) -> *PpPrinter {
    let o: *GCObject = gc_alloc(ppp_size(), null, false)
    if o == null {
        return null
    }
    let p: *PpPrinter = o.data as *PpPrinter
    p.indent = indent
    p.width = width
    p.depth = depth
    p.compact = compact
    p.sort_dicts = sort_dicts
    return p
}

pub fn pp_printer_pformat(p: *PpPrinter, value: *PpValue) -> str {
    if p == null {
        return pformat(value)
    }
    return pp_render(value, 0, p.indent, p.width, p.depth, 0, p.compact, p.sort_dicts)
}

pub fn pp_printer_pprint(p: *PpPrinter, value: *PpValue) -> void {
    print(pp_printer_pformat(p, value))
}

pub fn pp_printer_isrecursive(p: *PpPrinter, value: *PpValue) -> bool {
    return pp_isrecursive(value)
}

// ---------------------------------------------------------------
// Recursie-detectie
// ---------------------------------------------------------------

fn pp_walk_cycle(v: *PpValue, seen: *List) -> bool {
    if v == null {
        return false
    }
    let t: int64 = v.tag
    if t != 5 and t != 6 {
        return false
    }
    let handle: *void = v.l as *void
    let i: int64 = 0
    let sl: int64 = list_len(seen)
    while i < sl {
        if list_get(seen, i) == handle {
            return true
        }
        i = i + 1
    }
    list_append(seen, handle)
    let found: bool = false
    if t == 5 {
        let n: int64 = pp_list_len(v)
        let j: int64 = 0
        while j < n {
            if pp_walk_cycle(pp_list_get(v, j), seen) {
                found = true
                break
            }
            j = j + 1
        }
    } else {
        let n: int64 = pp_map_len(v)
        let j: int64 = 0
        while j < n {
            if pp_walk_cycle(pp_map_key_at(v, j), seen) {
                found = true
                break
            }
            if pp_walk_cycle(pp_map_val_at(v, j), seen) {
                found = true
                break
            }
            j = j + 1
        }
    }
    if not found {
        list_pop(seen)
    }
    return found
}

pub fn pp_isrecursive(value: *PpValue) -> bool {
    let seen: *List = list_new(8)
    if seen == null {
        return false
    }
    return pp_walk_cycle(value, seen)
}

// ---------------------------------------------------------------
// Utilities
// ---------------------------------------------------------------

pub fn saferepr(value: *PpValue, max_len: int64 = 200) -> str {
    let formatted: str = pformat(value, 4, 1000000, -1, true, false)
    let fl: int64 = string_len(formatted)
    if fl > max_len {
        return substring(formatted, 0, max_len - 3) + "..."
    }
    return formatted
}

// Print met ANSI-markering: strings tussen aanhalingstekens groen.
pub fn pprint_color(value: *PpValue, indent: int64 = 4, width: int64 = 80) -> void {
    let formatted: str = pformat(value, indent, width)
    let out: str = ""
    let in_string: bool = false
    let n: int64 = string_len(formatted)
    let i: int64 = 0
    while i < n {
        let code: int64 = string_char_at(formatted, i)
        if code == 34 {
            if not in_string {
                out = string_concat(out, "\x1b[32m")
                in_string = true
            } else {
                out = string_concat(out, "\x1b[0m")
                in_string = false
            }
            out = string_concat(out, char_from_code(code))
        } else {
            out = string_concat(out, char_from_code(code))
        }
        i = i + 1
    }
    print(out)
}