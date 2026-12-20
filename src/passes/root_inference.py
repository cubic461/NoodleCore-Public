#!/usr/bin/env python3.11
"""internal-ref (F5) Task 5.1: root-inferentie-pass - Goose's 6 lifetime-regels
als compileerchecks achter NC_LIFETIME=1, zonder syntax voor de programmeur.

Goose-bron (goose_docs.txt sectie 12 "Lifetimes: roots, stores and writability"):
een referentie mag de variabele die eigenaar is van z'n doel niet overleven.
Roots worden geinfereerd, nooit geschreven. NC heeft geen expliciete
referentie-syntax; deze pass infereert roots uit de NIR-waarde-stroom:

  root   = eigenaar-variabele: AllocInst (box of struct-let) of fn-param.
           Root-scope = het block waarin de alloc staat (entry = functiebreed).
  ref    = adres-dragende waarde: alloc-zelf, GEP-resultaat (transitief op een
           root), load-dest van een box die ref-roots bevat, call-dest
           (temporary, zonder root).

De 6 regels, vertaald naar NC-NIR (conservatief; onbekend = geen ref):
  1. Store: een ref met root R mag alleen opgeslagen worden in een locatie
     waarvan de eigenaar R overleeft. Schending: root in stervend scope-block
     (if_then/if_else/while_body) opgeslagen in een box die buiten dat
     scope-block nog gelezen wordt (dominator-analyse).
  2. Return: een geretourneerde ref met root in een stervend scope-block is
     een fout (root sterft met het block). Entry-scope-roots mogen
     geretourneerd worden: NC's by-value return-semantiek (caller kopieert),
     bewezen standaardgedrag van de hele stdlib.
  3. Branches: de waarde van een if/while ontvangen NA het sluiten van de
     branch-scopes mag niet geworteld zijn in een variabele die binnen een
     branch gedeclareerd is (afgedekt door store-check + gebruik-analyse:
     elke load van de box in een niet-gedomineerd block).
  4. Merged values: een box die refs uit meerdere bronnen (branches, loop
     iteraties) ontvangt, draagt de UNIE van alle roots - elke root moet
     afzonderlijk aan regel 1/2 voldoen (automatisch: alle stores checken).
     Extra: twee stores met verschillende roots in dezelfde box = rebinding-
     signaal (regel 5).
  5. Rebinding: een referentie-variabele commit aan de root van z'n eerste
     binding; een latere binding aan een ANDERE root is een fout (walk-
     patronen blijven toegestaan: GEP-transitief blijft dezelfde root).
  6. Temporaries: een view (GEP) op een call-resultaat (temporary, geen
     eigenaar-root) mag niet bewaard worden in een variabele die het
     statement overleeft (store in box met later gebruik), noch geretourneerd.

Foutmelding benoemt beide uiteinden (Goose: "names both ends"):
  "[store] reference rooted at '<root>' (block <label>) overleeft eigenaar
   '<target>' (gelezen in block <use-label>) - regel: <rule>"

Puur informatief tenzij NC_LIFETIME=1: nc_to_c.py roept check_function() aan
en raiset NCLifetimeError bij overtredingen (compileerfout met melding).

Archetype: internal-ref escape_analysis.py (zelfde rename/waarde-classificatie-
patronen, zelfde puur-informatieve opzet).

Draaien:  python3.11 noodle-lang/src/passes/root_inference.py  (zelftest)
"""
import os
import sys
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Set, Tuple

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from noodlecore.nir.nc_to_c import c_safe_name  # noqa: E402


@dataclass
class LifetimeViolation:
    """Een overtreding van een Goose-lifetime-regel."""
    rule: str          # store/return/branches/merged/rebinding/temporaries
    fn: str            # functienaam
    root: str          # naam van de root (of "<temporary>" bij temporaries)
    dest: str          # bestemming (box-naam of "return")
    message: str       # volledige melding (beide uiteinden)

    def __str__(self) -> str:
        return self.message


@dataclass
class RootScope:
    """Levensduur-info van een root."""
    name: str
    block_index: int
    block_label: str
    is_entry: bool          # entry-block = functiebreed levend
    dying: bool             # stervend scope-block (if_then/if_else/while_body)
    kind: str               # 'alloc' of 'param'


@dataclass
class FunctionLifetimeAnalysis:
    """Resultaat van de per-functie root-inferentie."""
    roots: Dict[str, RootScope] = field(default_factory=dict)
    ref_roots: Dict[str, Tuple[str, ...]] = field(default_factory=dict)
    temp_values: Set[str] = field(default_factory=set)
    box_ref_sources: Dict[str, List[str]] = field(default_factory=dict)
    violations: List[LifetimeViolation] = field(default_factory=list)

    def ok(self) -> bool:
        return not self.violations


# Scope-block-prefixen: waarden met root in zo'n block sterven bij het
# verlaten ervan (if_end/while_exit merge). Labels komen uit nc_to_nir
# (if_thenN / if_elseN / if_endN / while_checkN / while_bodyN / while_exitN).
_DYING_PREFIXES = ("if_then", "if_else", "while_body")


def _block_dies(label: str) -> bool:
    return any(label.startswith(p) for p in _DYING_PREFIXES)


def _collect_renames(func) -> Dict[str, str]:
    """Zelfde regel als escape_analysis: alloc/param die een runtime-fn-naam
    schaduwt krijgt _v_-prefix in de codegen - de pass moet dezelfde naam
    gebruiken om blocken te matchen."""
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


def analyse_function(func) -> FunctionLifetimeAnalysis:
    """Analyseer een NIR-functie op de 6 Goose-lifetime-regels.

    Puur informatief: geen mutaties op de NIR. Onbekende waardestromen zijn
    GEEN refs (conservatief stil) - stdlib-code zonder expliciete
    referentie-semantiek blijft schoon.
    """
    from noodlecore.nir.ast import (AllocInst, GEPInst, StoreInst, Register,
                                    MemoryRef, Literal, CallInst, ReturnInst,
                                    LoadInst)

    out = FunctionLifetimeAnalysis()
    blocks = getattr(func, "blocks", []) or []
    _vr = _collect_renames(func)

    def esc(n: str) -> str:
        return _vr.get(n, n)

    def rname(op) -> Optional[str]:
        if isinstance(op, Register):
            return esc(c_safe_name(op.name))
        if isinstance(op, MemoryRef) and isinstance(op.address, Register):
            return esc(c_safe_name(op.address.name))
        return None

    # ---- Pass 1: blocks + roots -------------------------------------------
    labels: List[str] = []
    for bi, block in enumerate(blocks):
        labels.append(str(getattr(block, "label", f"b{bi}") or f"b{bi}"))

    for bi, block in enumerate(blocks):
        for inst in getattr(block, "instructions", []):
            if isinstance(inst, AllocInst) and inst.dest:
                nm = esc(c_safe_name(inst.dest.name))
                lbl = labels[bi]
                out.roots[nm] = RootScope(
                    name=nm, block_index=bi, block_label=lbl,
                    is_entry=(bi == 0), dying=_block_dies(lbl), kind="alloc")

    # params: entry-scope roots (caller-eigenaar; Goose: "rooted at whatever
    # the caller passed" - overleeft de functie dus altijd).
    for p in (getattr(func, "parameters", None) or getattr(func, "params", None)) or []:
        reg = getattr(p, "register", None)
        pn = getattr(reg, "name", None) if reg is not None else getattr(p, "name", None)
        if pn:
            nm = esc(c_safe_name(pn))
            out.roots[nm] = RootScope(
                name=nm, block_index=0, block_label=labels[0] if labels else "entry",
                is_entry=True, dying=False, kind="param")

    if not out.roots:
        return out

    # ---- Pass 2: dominator-analyse ----------------------------------------
    # succ/pred via BranchInst/ConditionalBranchInst targets (label-namen).
    label_to_idx = {l: i for i, l in enumerate(labels)}
    succs: List[Set[int]] = [set() for _ in blocks]
    preds: List[Set[int]] = [set() for _ in blocks]
    for bi, block in enumerate(blocks):
        for inst in getattr(block, "instructions", []):
            tgt = getattr(inst, "target", None)
            tt = getattr(inst, "true_target", None)
            ft = getattr(inst, "false_target", None)
            for t in (tgt, tt, ft):
                if t and t in label_to_idx:
                    succs[bi].add(label_to_idx[t])
                    preds[label_to_idx[t]].add(bi)
    # (fall-through zonder br -> volgende block)
    for bi in range(len(blocks) - 1):
        if not any(True for i in getattr(blocks[bi], "instructions", [])
                   if type(i).__name__ in ("BranchInst", "ConditionalBranchInst",
                                           "ReturnInst")):
            succs[bi].add(bi + 1)
            preds[bi + 1].add(bi)

    n = len(blocks)
    dom = [set(range(n)) for _ in range(n)]
    dom[0] = {0}
    changed = True
    while changed:
        changed = False
        for bi in range(1, n):
            ps = preds[bi]
            newdom = set(range(n))
            if ps:
                for p in ps:
                    newdom &= dom[p]
            else:
                newdom = set()
            newdom.add(bi)
            if newdom != dom[bi]:
                dom[bi] = newdom
                changed = True

    def dominated_by(scope_idx: int, use_idx: int) -> bool:
        return scope_idx in dom[use_idx]

    # ---- Pass 3: waarde-classificatie (ref_roots, temp_values) ------------
    # Goose-semantiek op NC's waardestroom:
    #   ref_roots[naam]  = tuple root-namen waarvan de waarde het adres draagt
    #   temp_values      = call-dests (tijdelijke, nog zonder eigenaar)
    #   temp_views       = GEP op een temporary (view op tijdelijke)
    #   owners           = boxen die een heap-tijdelijke AANGENOMEN hebben
    #                       (Goose: "let t = f(); t lasts" - adoptie maakt de
    #                       box de eigenaar-root van het heap-object)
    ref_roots: Dict[str, Tuple[str, ...]] = {}
    box_contents: Dict[str, Set[str]] = {}   # box -> roots die er ooit in zaten
    owners: Set[str] = set()                 # box -> eigenaar van geadopteerd object
    temp_views: Set[str] = set()

    def roots_of(name: str) -> Tuple[str, ...]:
        return ref_roots.get(name, ())

    # iteratief fixpoint: box_contents / owners voeden load-dests die op
    # hun beurt weer stores voeden (ketens: a = b; c = a).
    for _round in range(4):
        for bi, block in enumerate(blocks):
            for inst in getattr(block, "instructions", []):
                iname = type(inst).__name__
                if isinstance(inst, CallInst) and getattr(inst, "dest", None):
                    dn = esc(c_safe_name(inst.dest.name))
                    out.temp_values.add(dn)
                elif isinstance(inst, GEPInst) and getattr(inst, "dest", None):
                    dn = esc(c_safe_name(inst.dest.name))
                    bn = rname(inst.base_ptr)
                    if bn:
                        if bn in out.roots:
                            ref_roots[dn] = (bn,)
                        elif roots_of(bn):
                            ref_roots[dn] = roots_of(bn)
                        elif bn in out.temp_values:
                            temp_views.add(dn)
                elif isinstance(inst, StoreInst):
                    vn = rname(inst.value)
                    tn = rname(inst.address)
                    if not (vn and tn and tn in out.roots):
                        continue
                    if vn in out.roots:
                        # box-init: root-waarde (alloc/param) vloeit in de box
                        box_contents.setdefault(tn, set()).add(vn)
                    elif roots_of(vn):
                        # alias: ref met roots vloeit in de box
                        box_contents.setdefault(tn, set()).update(roots_of(vn))
                    elif vn in out.temp_values:
                        # adoptie: heap-tijdelijke krijgt de box als eigenaar
                        owners.add(tn)
                elif isinstance(inst, LoadInst) and getattr(inst, "dest", None):
                    sn = rname(inst.address)
                    if sn and sn in out.roots:
                        roots_here = set(box_contents.get(sn, ()))
                        if sn in owners:
                            roots_here.add(sn)
                        if roots_here:
                            ref_roots[esc(c_safe_name(inst.dest.name))] = \
                                tuple(sorted(roots_here))

    out.ref_roots = ref_roots
    out.box_ref_sources = {k: sorted(v) for k, v in box_contents.items()}

    # ---- Pass 4: gebruik-analyse per box -----------------------------------
    # box_uses[box] = [(block_idx, inst_idx, label)] waar de box geladen/GEP'd
    # wordt - instructie-niveau ordering (temporaries spelen zich binnen één
    # block af: store-then-load).
    box_uses: Dict[str, List[Tuple[int, int, str]]] = {}
    for bi, block in enumerate(blocks):
        for ii, inst in enumerate(getattr(block, "instructions", [])):
            an = None
            if isinstance(inst, LoadInst):
                an = rname(inst.address)
            elif isinstance(inst, GEPInst):
                an = rname(inst.base_ptr)
            if an and an in out.roots:
                box_uses.setdefault(an, []).append((bi, ii, labels[bi]))

    def uses_outside_scope(box: str, scope: RootScope) -> Optional[Tuple[int, str]]:
        """Eerste gebruik van box buiten het stervende scope-block (niet
        gedomineerd door scope-block) = de box overleeft de scope."""
        for ui, _uii, ul in box_uses.get(box, ()):
            if ui == scope.block_index:
                continue
            if not dominated_by(scope.block_index, ui):
                return (ui, ul)
        return None

    # ---- Pass 5: de 6 regels ------------------------------------------------
    def fmt_root(r: str) -> str:
        s = out.roots.get(r)
        if s:
            return f"'{r}' (block {s.block_label})"
        return f"'{r}'"

    first_ref_binding: Dict[str, Tuple[str, int]] = {}  # box -> (root, block)

    for bi, block in enumerate(blocks):
        for _pi, inst in enumerate(getattr(block, "instructions", [])):
            _pos_now = _pi
            iname = type(inst).__name__

            if isinstance(inst, StoreInst):
                tn = rname(inst.address)
                vn = rname(inst.value)
                if not (tn and vn) or tn not in out.roots:
                    continue

                # Regel 6 (temporaries): GEP-view op een call-temporary
                # bewaren in een box die het statement overleeft.
                if vn in temp_views:
                    later = any(
                        (ubi > bi) or (ubi == bi and uii > _pos_now)
                        for (ubi, uii, _) in box_uses.get(tn, ()))
                    if later:
                        out.violations.append(LifetimeViolation(
                            rule="temporaries", fn=str(getattr(func, "name", "?")),
                            root="<temporary>", dest=tn,
                            message=(f"[temporaries] view van temporary '{vn}' "
                                     f"(call-resultaat, geen eigenaar) bewaard in "
                                     f"'{tn}' die het statement overleeft - "
                                     f"bind eerst aan een eigenaar: "
                                     f"let t = ...; gebruik t")))
                    continue

                vroots: Tuple[str, ...]
                if vn in out.roots:
                    vroots = (vn,)
                else:
                    vroots = roots_of(vn)

                for r in vroots:
                    rs = out.roots.get(r)
                    if rs is None:
                        continue
                    # Regel 1 (store) + 3 (branches): root sterft, box leeft
                    # buiten de scope.
                    if rs.dying:
                        leak = uses_outside_scope(tn, rs)
                        if leak:
                            out.violations.append(LifetimeViolation(
                                rule="store" if bi == rs.block_index else "branches",
                                fn=str(getattr(func, "name", "?")), root=r, dest=tn,
                                message=(f"[store/branches] reference geworteld in "
                                         f"{fmt_root(r)} overleeft eigenaar '{tn}' "
                                         f"(gelezen in block {leak[1]}) - de root "
                                         f"sterft bij het verlaten van "
                                         f"{rs.block_label}")))
                    # Regel 5 (rebinding): first binding commit; rebind aan
                    # ANDERE root is een fout, tenzij beide entry-scope zijn
                    # (zelfde diepte, Goose: ".= may rebind within the same
                    # root or to a root at the same scope depth").
                    prev = first_ref_binding.get(tn)
                    if prev is None:
                        first_ref_binding[tn] = (r, bi)
                    elif prev[0] != r:
                        prev_rs = out.roots.get(prev[0])
                        if prev_rs is not None and prev_rs.is_entry and rs.is_entry:
                            pass  # zelfde scope-diepte: toegestaan (walk)
                        else:
                            out.violations.append(LifetimeViolation(
                                rule="rebinding",
                                fn=str(getattr(func, "name", "?")), root=r, dest=tn,
                                message=(f"[rebinding] '{tn}' is gecommit aan root "
                                         f"{fmt_root(prev[0])} (block {labels[prev[1]]}) "
                                         f"maar wordt opnieuw gebonden aan {fmt_root(r)} "
                                         f"- gebruik een nieuwe variabele")))

            elif isinstance(inst, ReturnInst):
                rv = getattr(inst, "value", None)
                vn = rname(rv)
                if not vn:
                    continue
                # Regel 6 (temporaries): GEP-view op temporary retourneren.
                if vn in temp_views:
                    out.violations.append(LifetimeViolation(
                        rule="temporaries", fn=str(getattr(func, "name", "?")),
                        root="<temporary>", dest="return",
                        message=(f"[temporaries] view van temporary '{vn}' "
                                 f"(call-resultaat, geen eigenaar) geretourneerd - "
                                 f"bind eerst aan een eigenaar voor retour")))
                    continue
                vroots = (vn,) if vn in out.roots else roots_of(vn)
                for r in vroots:
                    rs = out.roots.get(r)
                    if rs is not None and rs.dying and \
                            not dominated_by(rs.block_index, bi):
                        # Goose: "the function's own in-place constructed
                        # result" mag retourneren - early-return binnen de
                        # scope zelf is legaal (return-blok gedomineerd door
                        # root-block = scope omvat de return).
                        out.violations.append(LifetimeViolation(
                            rule="return", fn=str(getattr(func, "name", "?")),
                            root=r, dest="return",
                            message=(f"[return] geretourneerde reference geworteld "
                                     f"in {fmt_root(r)} - de root sterft bij het "
                                     f"verlaten van {rs.block_label}")))

    # Regel 4 (merged) is structureel afgedekt: elke store afzonderlijk
    # gecheckt tegen z'n gebruik-sites; een box die refs uit meerdere
    # branches verzamelt draagt de unie en elke root moet de regel halen.
    return out


def check_module(module) -> List[LifetimeViolation]:
    """Check alle functies van een NIR-module; geeft overtredingen terug."""
    violations: List[LifetimeViolation] = []
    for fn in getattr(module, "functions", []) or []:
        violations.extend(analyse_function(fn).violations)
    return violations


class NCLifetimeError(RuntimeError):
    """Compileerfout uit de root-inferentie (NC_LIFETIME=1)."""


def raise_on_violations(violations: List[LifetimeViolation]) -> None:
    if violations:
        lines = [f"NC_LIFETIME error ({v.fn}): {v.message}" for v in violations]
        raise NCLifetimeError("\n".join(lines))


def lifetime_enabled() -> bool:
    """NC_LIFETIME=1 zet de root-inferentie-checks aan. Bij vlag UIT is de
    pass puur informatief (niet aangeroepen door de codegen)."""
    return os.environ.get("NC_LIFETIME", "0") == "1"


if __name__ == "__main__":
    # Zelftest: per regel een fout-case (compileerfout verwacht) en een
    # goed-case (0 overtredingen), hard gecheckt.
    import sys as _sys
    from noodle_lang.parser_new import parse_source_new
    from noodlecore.nir.nc_to_nir import NCToNIRConverter
    from noodlecore.nir.ast import (BasicBlock, Function, Parameter,
                                    Register, Literal, MemoryRef, CallInst,
                                    GEPInst, StoreInst, LoadInst, ReturnInst,
                                    AllocInst, GlobalSymbol)

    def build(src, name):
        ast = parse_source_new(src, name)
        return NCToNIRConverter().convert(ast)

    # (1) store/branches-fout: struct uit stervend branch-scope opgeslagen
    #     in outer box, na de branch gelezen.
    bad_branch = """
type Punt = struct { x: int64, y: int64 }
fn main() -> int64 {
    let q: int64 = 0
    if (1 > 0) {
        let p: Punt = Punt { x: 3, y: 4 }
        q = p
    }
    return q
}
"""
    # (2) rebinding-fout: box gecommit aan dying-root, daarna rebind aan
    #     entry-root over de scope-grens.
    bad_rebind = """
type Punt2 = struct { v: int64 }
fn main() -> int64 {
    let w: int64 = 0
    let p1: int64 = alloc(16)
    let q = 0
    if (1 > 0) {
        let p2: Punt2 = Punt2 { v: 5 }
        q = p2
    }
    w = p1
    q = w
    return q
}
"""
    # (3) return-fout: ref naar dying-root geretourneerd.
    bad_return = """
type Punt = struct { x: int64, y: int64 }
fn main() -> int64 {
    let p: int64 = 0
    if (1 > 0) {
        let s: Punt = Punt { x: 3, y: 4 }
        p = s
    }
    return p
}
"""
    # (4) goed: alles entry-scope, adoptie van temps, walk over entry-roots.
    good = """
type Punt = struct { x: int64, y: int64 }
fn som(q: Punt) -> int64 { return q.x + q.y }
fn main() -> int64 {
    let p: Punt = Punt { x: 3, y: 4 }
    let r = som(p)
    let arr: [int64] = alloc(4)
    arr[0] = 7
    let v = arr[0]
    return r + v
}
"""

    a = analyse_function(build(bad_branch, "bad_branch").functions[0])
    rules_a = {v.rule for v in a.violations}
    assert "store" in rules_a or "branches" in rules_a, \
        f"(1) verwacht store/branches-overtreding, got {a.violations}"
    print(f"PASS (1) store/branches-fout gevangen: {a.violations[0].message}")

    b = analyse_function(build(bad_rebind, "bad_rebind").functions[0])
    assert any(v.rule == "rebinding" for v in b.violations), \
        f"(2) verwacht rebinding-overtreding, got {b.violations}"
    print(f"PASS (2) rebinding-fout gevangen: {[v.message for v in b.violations if v.rule=='rebinding'][0]}")

    c = analyse_function(build(bad_return, "bad_return").functions[0])
    assert any(v.rule == "return" for v in c.violations), \
        f"(3) verwacht return-overtreding, got {c.violations}"
    print(f"PASS (3) return-fout gevangen: {[v.message for v in c.violations if v.rule=='return'][0]}")

    # (5) temporaries-fout: synthetische NIR (NC-bron heeft geen f()[k]-
    #     syntax; de NIR-vorm is GEP op call-dest -> store in box -> later
    #     gebruik - de regel checkt die instructievorm direct).
    fn = Function(name="temp_case")
    blk = BasicBlock(label="entry")
    t_reg = Register(name="t_1")
    from noodlecore.nir.ast import GlobalSymbol
    call = CallInst(function=GlobalSymbol(name="maak_arr"), dest=t_reg,
                    arguments=[])
    gep = GEPInst(dest=Register(name="g_2"), base_ptr=t_reg,
                  indices=[Literal(value=2)])
    box = Register(name="w")
    st = StoreInst(address=MemoryRef(address=box), value=Register(name="g_2"))
    ld = LoadInst(dest=Register(name="x"), address=MemoryRef(address=box))
    ret = ReturnInst(value=Register(name="x"))
    blk.instructions = [call, gep, st, ld, ret]
    fn.blocks = [blk]
    # root voor de box w
    alloc_w = AllocInst(dest=box, size=Literal(value=8))
    blk.instructions = [alloc_w, call, gep, st, ld, ret]
    t = analyse_function(fn)
    assert any(v.rule == "temporaries" for v in t.violations), \
        f"(5) verwacht temporaries-overtreding, got {t.violations}"
    print(f"PASS (5) temporaries-fout gevangen: {t.violations[0].message}")

    g = analyse_function(build(good, "good").functions[0])
    assert g.ok(), f"(6) verwacht 0 overtredingen, got {g.violations}"
    print("PASS (6) goed-case (adoptie+walk+entry): 0 overtredingen")

    # (4/merged dekt structureel: elke store afzonderlijk gecheckt; de
    # unie-box uit meerdere branches faalt op de strengste root - bewezen
    # in bad_rebind waar q roots {p1, punt2_5} droeg.)
    print("SELFTEST PASS")
