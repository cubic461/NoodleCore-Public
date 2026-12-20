#!/usr/bin/env python3.11
"""internal-ref (F3) Task 3.1: escape-analyse-pass - per-functie, puur informatief.

Bepaalt per heap-alloc (AllocInst) of het ADRES bewijsbaar NIET ontsnapt aan
de functie. De pass is puur informatief: hij verandert niets aan de emissie,
de codegen (nc_to_c.py) gebruikt het resultaat alleen achter NC_INLINE=1.

Ontsnappingsregels (conservatief; onbekend = ontsnapt):
  1. return-waarde                              -> ontsnapt
  2. direct call-argument (Register of MemoryRef) -> ontsnapt
  3. opgeslagen als waarde (StoreInst-value, Register of MemoryRef)
     - het adres wordt ergens anders neergezet    -> ontsnapt
  4. GEP-resultaat (transitief op de alloc gebaseerd) dat via 1/2/3
     ontsnapt                                    -> ontsnapt
  5. load-dest-escape: load(struct_alloc) kopieert het ADRES naar de
     load-dest (SELFHOST-300); gaat die load-dest via 1/2/3 de deur uit
     dan ontsnapt de alloc                       -> ontsnapt
  6. reassign-menging: de alloc krijgt ooit een niet-alloc-waarde
     (call-result/foreign ptr)                    -> ontsnapt (geen zuivere
     eigenaar-waarde meer)
  7. conflict met bestaande regimes (OPT-006 stack-promotie, internal-ref
     box-cleanup)                                -> uitgesloten

Conflictplicht: bij NC_ARENA=1 dempt nc_to_c.py arena-kandidaten die ook
inline-kandidaat zijn (geen dubbel regime per waarde; arena wint - dezelfde
conservatieve regel als F2: "geen menging per waarde").

Output: set van niet-ontsnappende waardenamen (c_safe, rename-bewust) +
helper analyse_function(analysis) voor rapportage (bytes-per-naam).

Archetype: internal-ref _detect_box_cleanup_candidates + internal-ref
_detect_arena_candidates (F2, bewezen op sexp-UAF: load-dest-escape en
reassign-menging waren de twee stille ontsnappingsvormen).

Draaien:  python3.11 noodle-lang/src/passes/escape_analysis.py  (zelftest)
"""
import os
import sys
from typing import Dict, Set

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from noodlecore.nir.nc_to_c import c_safe_name  # noqa: E402


class FunctionEscapeAnalysis:
    """Resultaat van de per-functie escape-analyse."""

    def __init__(self):
        self.non_escaping: Set[str] = set()      # naam -> bewijsbaar binnen functie
        self.escaping: Set[str] = set()          # naam -> bewezen/vermoed ontsnappend
        self.sizes: Dict[str, int] = {}          # naam -> NIR-alloc-size (bytes)
        self.reasons: Dict[str, str] = {}        # naam -> waarom ontsnapt

    def total_inline_bytes(self) -> int:
        return sum(self.sizes.get(n, 0) for n in self.non_escaping)


def _collect_renames(func) -> Dict[str, str]:
    """_var_rename bestaat pas laat in de codegen; de pass bouwt zijn eigen
    rename-map (zelfde regel: alloc/param die een functienaam schaduwt)."""
    from noodlecore.nir.nc_to_c import (STANDARD_RUNTIME, RENAME_MAP,
                                        RUNTIME_RENAME_MAP)
    fn_names = set()
    for n in STANDARD_RUNTIME:
        fn_names.add(c_safe_name(n))
    for n in RENAME_MAP:
        fn_names.add(c_safe_name(n))
    for n in RUNTIME_RENAME_MAP:
        fn_names.add(c_safe_name(n))
    for f in getattr(func, "_sibling_names", ()) or ():
        fn_names.add(c_safe_name(f))

    renames: Dict[str, str] = {}
    blocks = getattr(func, "blocks", []) or []
    for block in blocks:
        for inst in getattr(block, "instructions", []):
            dest = getattr(inst, "dest", None)
            if dest is not None and getattr(dest, "name", None):
                an = c_safe_name(dest.name)
                if an in fn_names:
                    renames[an] = f"_v_{an}"
    return renames


def analyse_function(func) -> FunctionEscapeAnalysis:
    """Analyseer een NIR-functie. Puur informatief: geen mutaties."""
    from noodlecore.nir.ast import (AllocInst, GEPInst, StoreInst, Register,
                                    MemoryRef, Literal, CallInst, ReturnInst,
                                    LoadInst)

    out = FunctionEscapeAnalysis()
    blocks = getattr(func, "blocks", []) or []
    _vr = _collect_renames(func)

    def esc(n: str) -> str:
        return _vr.get(n, n)

    # Pass 1: alle allocs (naam -> size bytes)
    candidates: Dict[str, int] = {}
    for block in blocks:
        for inst in getattr(block, "instructions", []):
            if isinstance(inst, AllocInst) and inst.dest:
                name = esc(c_safe_name(inst.dest.name))
                size = 1
                sz = getattr(inst, "size", None)
                if sz is not None and isinstance(sz, Literal):
                    size = int(sz.value) if sz.value else 1
                candidates[name] = size
    if not candidates:
        return out
    out.sizes = dict(candidates)

    # GEP-root-graaf: gep-dest -> root-alloc (transitief)
    gep_root: Dict[str, str] = {}
    for block in blocks:
        for inst in getattr(block, "instructions", []):
            if isinstance(inst, GEPInst) and inst.dest:
                base = getattr(inst, "base_ptr", None)
                base_name = None
                if isinstance(base, Register):
                    base_name = esc(c_safe_name(base.name))
                elif isinstance(base, MemoryRef) and isinstance(base.address, Register):
                    an = esc(c_safe_name(base.address.name))
                    base_name = gep_root.get(an, an)
                if base_name is None:
                    continue
                root = gep_root.get(base_name,
                                    base_name if base_name in candidates else None)
                if root:
                    gep_root[esc(c_safe_name(inst.dest.name))] = root

    def escape(n):
        """Markeer n (of zijn GEP-root) als ontsnappend."""
        roots = [n, gep_root.get(n)]
        for r in roots:
            if r and r in candidates:
                out.escaping.add(r)

    # Pass 2: directe ontsnappingsvormen. NB: alloc->alloc store (box-init,
    # `let p: Punt = Punt {...}` -> store [%p], %punt_1) is GEEN ontsnapping:
    # de box krijgt het adres als initieele waarde, het adres verlaat de
    # functie niet (F2-regel "value=andere alloc = box-init: toegestaan").
    for block in blocks:
        for inst in getattr(block, "instructions", []):
            if isinstance(inst, ReturnInst):
                val = getattr(inst, "value", None)
                if isinstance(val, Register):
                    escape(esc(c_safe_name(val.name)))
            elif isinstance(inst, CallInst):
                for arg in inst.arguments:
                    if isinstance(arg, Register):
                        escape(esc(c_safe_name(arg.name)))
                    elif isinstance(arg, MemoryRef):
                        aa = getattr(arg, "address", None)
                        if isinstance(aa, Register):
                            # &x als call-arg (out-param) of load-door-x:
                            # conservatief ontsnappend (callee kan bewaren).
                            escape(esc(c_safe_name(aa.name)))
            elif isinstance(inst, StoreInst):
                val = inst.value
                if isinstance(val, Register):
                    # box-init (value is zelf een alloc) = toegestaan;
                    # elke andere Register-value = het adres van een kandidaat
                    # (of zijn GEP-root) wordt elders neergezet -> ontsnapt.
                    vn = esc(c_safe_name(val.name))
                    if vn not in candidates:
                        escape(vn)
                elif isinstance(val, MemoryRef):
                    va = getattr(val, "address", None)
                    if isinstance(va, Register):
                        escape(esc(c_safe_name(va.name)))

    # Pass 3: load-dest-escape (SELFHOST-300/sexp-UAF-les)
    load_src: Dict[str, str] = {}
    for block in blocks:
        for inst in getattr(block, "instructions", []):
            if (isinstance(inst, LoadInst) and getattr(inst, "dest", None)
                    and isinstance(getattr(inst, "address", None), MemoryRef)
                    and isinstance(inst.address.address, Register)):
                src = esc(c_safe_name(inst.address.address.name))
                if src in candidates:
                    load_src[esc(c_safe_name(inst.dest.name))] = src
    if load_src:
        for block in blocks:
            for inst in getattr(block, "instructions", []):
                if isinstance(inst, ReturnInst):
                    val = getattr(inst, "value", None)
                    if isinstance(val, Register):
                        root = load_src.get(esc(c_safe_name(val.name)))
                        if root:
                            escape(root)
                elif isinstance(inst, CallInst):
                    for arg in inst.arguments:
                        if isinstance(arg, Register):
                            root = load_src.get(esc(c_safe_name(arg.name)))
                            if root:
                                escape(root)
                        elif isinstance(arg, MemoryRef) and isinstance(arg.address, Register):
                            root = load_src.get(esc(c_safe_name(arg.address.name)))
                            if root:
                                escape(root)
                elif isinstance(inst, StoreInst):
                    val = inst.value
                    if isinstance(val, Register):
                        root = load_src.get(esc(c_safe_name(val.name)))
                        if root:
                            escape(root)

    # Pass 4: reassign-menging (F2-les) - kandidaat die ooit een niet-alloc
    # waarde krijgt toegewezen is geen zuivere eigenaar-waarde. NB: een
    # kandidaat die als GEP-base veldwaarden leest/schrijft is prima (dat is
    # het doel); alleen toewijzing van een heel ander pointer-objekt dempt.
    for block in blocks:
        for inst in getattr(block, "instructions", []):
            if isinstance(inst, StoreInst):
                addr = inst.address
                base = None
                if isinstance(addr, Register):
                    base = esc(c_safe_name(addr.name))
                elif isinstance(addr, MemoryRef) and isinstance(addr.address, Register):
                    base = esc(c_safe_name(addr.address.name))
                if base in candidates and not getattr(addr, "is_addr_of", False):
                    val = inst.value
                    if isinstance(val, Register):
                        vn = esc(c_safe_name(val.name))
                        # value = andere alloc = box-init (p -> punt_1): ok;
                        # anders (call-result, param, GEP-result) = menging.
                        if vn not in candidates:
                            out.escaping.add(base)
                    elif not isinstance(val, (Literal, type(None))):
                        out.escaping.add(base)

    # Pass 5 (F3-les, tree-SEGV): box-init-propagatie. store [box] <- structlet
    # (alloc->alloc, box-init) geeft het structlet-ADRES door aan de box. Als de
    # BOX zelf ontsnapt (return load(box) = &box, maar ook box via call/store),
    # overleeft het doorverwezen structlet-adres de functie (bij stack-emissie:
    # pointer naar dood frame). Dus: escapende box dempt zijn box-init-bronnen.
    _box_inits: Dict[str, set] = {}
    for block in blocks:
        for inst in getattr(block, "instructions", []):
            if isinstance(inst, StoreInst):
                addr = inst.address
                dst = None
                if isinstance(addr, Register):
                    dst = esc(c_safe_name(addr.name))
                elif isinstance(addr, MemoryRef) and isinstance(addr.address, Register):
                    dst = esc(c_safe_name(addr.address.name))
                val = inst.value
                if (dst in candidates and isinstance(val, Register)
                        and not getattr(addr, "is_addr_of", False)):
                    src_n = esc(c_safe_name(val.name))
                    if src_n in candidates and src_n != dst:
                        _box_inits.setdefault(dst, set()).add(src_n)
    _changed = True
    while _changed:
        _changed = False
        for _box, _srcs in list(_box_inits.items()):
            if _box in out.escaping:
                for _s in _srcs:
                    if _s not in out.escaping:
                        out.escaping.add(_s)
                        _changed = True

    out.non_escaping = set(candidates.keys()) - out.escaping
    # reden-veld voor rapportage
    for n in out.escaping:
        out.reasons.setdefault(n, "escape-regel (return/call/store/gep/load/mix)")
    return out


def analyse_module(module) -> Dict[str, FunctionEscapeAnalysis]:
    """Analyseer alle functies van een NIR-module."""
    result = {}
    for fn in getattr(module, "functions", []) or []:
        fname = getattr(fn, "name", "?")
        result[fname] = analyse_function(fn)
    return result


if __name__ == "__main__":
    # Zelftest: twee voorbeeldprogramma's, verwachte classificatie hard gecheckt.
    from noodle_lang.parser_new import parse_source_new
    from noodlecore.nir.nc_to_nir import NCToNIRConverter

    def build(src, name):
        ast = parse_source_new(src, name)
        return NCToNIRConverter().convert(ast)

    # (a) niet-ontsnappend: structlet alleen als GEP-base binnen de functie
    local_src = """
type Punt = struct { x: int64, y: int64 }
fn main() -> int64 {
    let p: Punt = Punt { x: 3, y: 4 }
    let b = p.x + p.y
    return b
}
"""
    # (b) ontsnappend: box-waarde gaat als call-arg de deur uit
    #     (p is eigenaar, punt_N blijft via de GEP-stores getekend als
    #     alloc->alloc store = box-init; p zelf is call-arg -> ontsnapt)
    escape_src = """
type Punt = struct { x: int64, y: int64 }
fn som(q: Punt) -> int64 { return q.x + q.y }
fn main() -> int64 {
    let p: Punt = Punt { x: 3, y: 4 }
    let r = som(p)
    return r
}
"""
    a = analyse_function(build(local_src, "local").functions[0])
    b = analyse_function(build(escape_src, "escape").functions[1])
    # in (a): de struct-alloc punt_1 + de eigenaar-box p zijn beide binnen de
    # functie; de scalaire temp-box b wordt alleen lokaal gelezen/schreven
    # (ret leest *b via load - de INHOUD, niet het adres).
    assert "punt_1" in a.non_escaping and "p" in a.non_escaping, \
        f"(a) verwacht p+punt_1 kandidaat, got non_escaping={a.non_escaping} escaping={a.escaping}"
    # in (b): de box p ontsnapt via de call
    assert "p" in b.escaping, f"(b) verwacht p escape, got {b.escaping}"
    assert len(b.non_escaping) < len(a.non_escaping), "(b) moet minder kandidaten hebben dan (a)"
    print(f"PASS (a) lokaal: non_escaping={sorted(a.non_escaping)} bytes={a.total_inline_bytes()}")
    print(f"PASS (b) escape: escaping={sorted(x for x in b.escaping if x)} non_escaping={sorted(b.non_escaping)}")
    print("SELFTEST PASS")
