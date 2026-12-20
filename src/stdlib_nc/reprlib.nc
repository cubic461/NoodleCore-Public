// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// reprlib.nc - Abbreviated representations of objects for Noodle
// NOO-3455: de vorige versie was JavaScript-dialect (typeof, Object.keys,
// dict-literalen, parts.push/join/slice, closure-fabriek, try/finally) met
// nul definities in de NC-stdlib; parser stopte bij regel 255. Herschreven
// op het NC-typecontract, zelfde route als pprint.nc: waarden zijn
// tagwaarden *PpValue (pprint.nc) als pointer-handles op de GC-heap,
// gebouwd met de pp_*-constructors.
//
// DEVIATIES t.o.v. Python reprlib (gedocumenteerd, niet genegeerd):
//   - recursive_repr is een decorator in Python; NC heeft geen closures.
//     Guard-semantiek blijft als waarde-guard: een cyclus geeft fillvalue
//     terug (recursive_repr) i.p.v. "<recursive>" (repr/full_repr).
//   - Cyclus-detectie staat AAN in alle render-paden (walking-set); Python
//     crasht met RecursionError op cyclische structuren.
//   - floats: vaste 6 decimalen (zelfde route als pprint.nc).
//   - Repr-object: NC-struct *RpConfig op de GC-heap; indent-veld wordt
//     gedragen maar niet gebruikt door single-line repr (zoals Python:
//     indent hoort bij pprint, niet bij reprlib).

use "string.nc"
use "collections.nc"
use "gc.nc"
use "format.nc"
use "pprint.nc"

// Tags (pprint.nc-contract): 0 null, 1 int, 2 float, 3 str, 4 bool,
// 5 list, 6 map

// ---------------------------------------------------------------
// Config-object (Python Repr-klasse), pointer-handle op de GC-heap
// ---------------------------------------------------------------

pub struct RpConfig {
    maxstring: int64
    maxother: int64
    maxlevels: int64
    indent: str
}

fn rp_size() -> int64 {
    return 32  // 4 velden * 8 bytes
}

pub fn Repr(maxstring: int64 = 30, maxother: int64 = 100, maxlevels: int64 = 5, indent: str = "    ") -> *RpConfig {
    let o: *GCObject = gc_alloc(rp_size(), null, false)
    if o == null {
        return null
    }
    let c: *RpConfig = o.data as *RpConfig
    c.maxstring = maxstring
    c.maxother = maxother
    c.maxlevels = maxlevels
    c.indent = indent
    return c
}

// ---------------------------------------------------------------
// Core-renderer
// ---------------------------------------------------------------

fn rp_render_list(v: *PpValue, level: int64, maxstring: int64, maxother: int64, maxlevels: int64, max_items: int64, cycle_mark: str, seen: *List) -> str {
    if level >= maxlevels {
        return "[...]"
    }
    let handle: *void = v.l as *void
    let i: int64 = 0
    let sl: int64 = list_len(seen)
    while i < sl {
        if list_get(seen, i) == handle {
            return cycle_mark
        }
        i = i + 1
    }
    list_append(seen, handle)
    let n: int64 = pp_list_len(v)
    let out: str = "["
    let acc: int64 = 0
    let shown: int64 = 0
    let truncated: bool = false
    let j: int64 = 0
    while j < n {
        if max_items >= 0 and shown >= max_items {
            truncated = true
            break
        }
        if shown > 0 {
            out = string_concat(out, ", ")
            acc = acc + 2
        }
        let item: str = rp_render(pp_list_get(v, j), level + 1, maxstring, maxother, maxlevels, max_items, cycle_mark, seen)
        out = string_concat(out, item)
        acc = acc + string_len(item)
        shown = shown + 1
        if acc > maxother {
            truncated = true
            break
        }
        j = j + 1
    }
    if truncated {
        out = string_concat(out, "...")
    }
    out = string_concat(out, "]")
    list_pop(seen)
    return out
}

fn rp_render_map(v: *PpValue, level: int64, maxstring: int64, maxother: int64, maxlevels: int64, max_items: int64, cycle_mark: str, seen: *List) -> str {
    if level >= maxlevels {
        return "{...}"
    }
    let handle: *void = v.l as *void
    let i: int64 = 0
    let sl: int64 = list_len(seen)
    while i < sl {
        if list_get(seen, i) == handle {
            return cycle_mark
        }
        i = i + 1
    }
    list_append(seen, handle)
    let n: int64 = pp_map_len(v)
    let out: str = "{"
    let acc: int64 = 0
    let shown: int64 = 0
    let truncated: bool = false
    let j: int64 = 0
    while j < n {
        if max_items >= 0 and shown >= max_items {
            truncated = true
            break
        }
        if shown > 0 {
            out = string_concat(out, ", ")
            acc = acc + 2
        }
        let key_repr: str = rp_render(pp_map_key_at(v, j), level + 1, maxstring, maxother, maxlevels, max_items, cycle_mark, seen)
        let val_repr: str = rp_render(pp_map_val_at(v, j), level + 1, maxstring, maxother, maxlevels, max_items, cycle_mark, seen)
        out = string_concat(out, key_repr)
        out = string_concat(out, ": ")
        out = string_concat(out, val_repr)
        acc = acc + string_len(key_repr) + 2 + string_len(val_repr)
        shown = shown + 1
        if acc > maxother {
            truncated = true
            break
        }
        j = j + 1
    }
    if truncated {
        out = string_concat(out, "...")
    }
    out = string_concat(out, "}")
    list_pop(seen)
    return out
}

fn rp_render_scalar(v: *PpValue) -> str {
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
        return __builtin_float_to_string_fixed(v.f, 6)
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
    return "<value>"
}

fn rp_render(v: *PpValue, level: int64, maxstring: int64, maxother: int64, maxlevels: int64, max_items: int64, cycle_mark: str, seen: *List) -> str {
    if v == null {
        return "null"
    }
    let t: int64 = v.tag
    if t <= 4 {
        if t == 3 and string_len(escape_string(v.s)) > maxstring {
            let escaped: str = escape_string(v.s)
            return "\"" + substring(escaped, 0, maxstring) + "...\""
        }
        return rp_render_scalar(v)
    }
    if t == 5 {
        return rp_render_list(v, level, maxstring, maxother, maxlevels, max_items, cycle_mark, seen)
    }
    if t == 6 {
        return rp_render_map(v, level, maxstring, maxother, maxlevels, max_items, cycle_mark, seen)
    }
    return "<value>"
}

// ---------------------------------------------------------------
// Main API
// ---------------------------------------------------------------

// Afkorting met Python-reprlib-standaarden: maxstring 30, maxother 100,
// maxlevels 5. Cyclische structuren geven "<recursive>" terug.
pub fn repr(obj: *PpValue) -> str {
    let seen: *List = list_new(8)
    if seen == null {
        return "null"
    }
    let r: str = rp_render(obj, 0, 30, 100, 5, -1, "<recursive>", seen)
    return r
}

// Object-route (Python Repr().repr): config als *RpConfig.
pub fn rp_repr(obj: *PpValue, cfg: *RpConfig) -> str {
    if cfg == null {
        return repr(obj)
    }
    let seen: *List = list_new(8)
    if seen == null {
        return "null"
    }
    let r: str = rp_render(obj, 0, cfg.maxstring, cfg.maxother, cfg.maxlevels, -1, "<recursive>", seen)
    return r
}

// Waarde-guard: cyclus geeft fillvalue terug (Python-decorator-vorm is in
// NC niet uit te drukken; zie deviatielijst bovenaan).
pub fn recursive_repr(obj: *PpValue, fillvalue: str = "...") -> str {
    let seen: *List = list_new(8)
    if seen == null {
        return "null"
    }
    let r: str = rp_render(obj, 0, 30, 100, 5, -1, fillvalue, seen)
    return r
}

// Volledige (niet-afgekorte) representatie; cycli -> "<recursive>".
pub fn full_repr(obj: *PpValue) -> str {
    let seen: *List = list_new(8)
    if seen == null {
        return "null"
    }
    let r: str = rp_render(obj, 0, 100000000, 1000000000, 1000000, -1, "<recursive>", seen)
    return r
}

// Debug-repr: maxstring 50, maxother 200, diepte max_depth, max max_items
// per list/map.
pub fn debug_repr(obj: *PpValue, max_depth: int64 = 3, max_items: int64 = 10) -> str {
    let seen: *List = list_new(8)
    if seen == null {
        return "null"
    }
    let r: str = rp_render(obj, 0, 50, 200, max_depth, max_items, "<recursive>", seen)
    return r
}

// Korte sequentie-repr: eerste max_items + "... (N more)".
pub fn abbrev_repr(seq: *PpValue, max_items: int64 = 5) -> str {
    if seq == null {
        return "null"
    }
    if seq.tag != 5 {
        return repr(seq)
    }
    let n: int64 = pp_list_len(seq)
    if n <= max_items {
        return repr(seq)
    }
    let out: str = "["
    let i: int64 = 0
    while i < max_items {
        if i > 0 {
            out = string_concat(out, ", ")
        }
        out = string_concat(out, repr(pp_list_get(seq, i)))
        i = i + 1
    }
    out = string_concat(out, ", ... (" + int64_to_string(n - max_items) + " more)")
    out = string_concat(out, "]")
    return out
}

// Zou de representatie afgekort worden?
pub fn is_truncated(obj: *PpValue, maxstring: int64 = 30, maxother: int64 = 100) -> bool {
    if obj == null {
        return false
    }
    if obj.tag == 3 and string_len(obj.s) > maxstring {
        return true
    }
    let seen: *List = list_new(8)
    if seen == null {
        return false
    }
    let r: str = rp_render(obj, 0, maxstring, maxother, 5, -1, "<recursive>", seen)
    return __builtin_string_find(r, "...") >= 0
}

// Geschatte lengte van de representatie zonder volledige opbouw.
pub fn repr_length(obj: *PpValue) -> int64 {
    return rp_length(obj, 0)
}

fn rp_length(v: *PpValue, depth: int64) -> int64 {
    if depth > 100 {
        return 0
    }
    if v == null {
        return 4
    }
    let t: int64 = v.tag
    if t == 0 {
        return 4
    }
    if t == 1 {
        return string_len(int64_to_string(v.i))
    }
    if t == 2 {
        return string_len(__builtin_float_to_string_fixed(v.f, 6))
    }
    if t == 3 {
        return string_len(v.s) + 2
    }
    if t == 4 {
        if v.i != 0 {
            return 4
        }
        return 5
    }
    if t == 5 {
        let total: int64 = 2
        let n: int64 = pp_list_len(v)
        let i: int64 = 0
        while i < n {
            total = total + rp_length(pp_list_get(v, i), depth + 1)
            if i < n - 1 {
                total = total + 2
            }
            i = i + 1
        }
        return total
    }
    if t == 6 {
        let total: int64 = 2
        let n: int64 = pp_map_len(v)
        let i: int64 = 0
        while i < n {
            total = total + string_len(pp_map_key_at(v, i).s) + 2 + rp_length(pp_map_val_at(v, i), depth + 1)
            if i < n - 1 {
                total = total + 2
            }
            i = i + 1
        }
        return total
    }
    return 10
}

// Strings zonder aanhalingstekens; de rest via repr().
pub fn clear_repr(obj: *PpValue) -> str {
    if obj != null and obj.tag == 3 {
        return obj.s
    }
    return repr(obj)
}

// One-line repr: compact, newlines -> spaties, afkapping op max_width.
pub fn oneline_repr(obj: *PpValue, max_width: int64 = 80) -> str {
    let seen: *List = list_new(8)
    if seen == null {
        return "null"
    }
    let rendered: str = rp_render(obj, 0, 20, max_width, 2, -1, "<recursive>", seen)
    let cleaned: str = ""
    let n: int64 = string_len(rendered)
    let i: int64 = 0
    while i < n {
        let code: int64 = string_char_at(rendered, i)
        if code == 10 or code == 13 {
            cleaned = string_concat(cleaned, " ")
        } else {
            cleaned = string_concat(cleaned, __builtin_char_from_code(code))
        }
        i = i + 1
    }
    if string_len(cleaned) > max_width {
        return substring(cleaned, 0, max_width - 3) + "..."
    }
    return cleaned
}