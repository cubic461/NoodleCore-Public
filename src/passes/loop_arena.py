"""internal-ref route A: loop-scope-arena analyse (NC_ARENA=1, uitbreiding F2).

Doel (GO Michael 22nov, besliskaart 6fff2274 route A): de bulk-allocaties
van lustemp-workloads (noodle_alloc-CallInsts, onzichtbaar voor de F2-
detector die alleen AllocInst scant) verplaatsen naar een per-lus arena
met reset per iteratie. Verwacht op hashmap: peak_live 18,4MB -> ~KB,
768.001 allocs -> ~handvol (arena-bumps).

Veiligheidsmodel (bewijsbaar, conservatief: bij twijfel dempen):

  D-leden (afgeleide waarden) - hun WAARDE is (een afgeleide van) een
  arena-pointer:
    - de site zelf (noodle_alloc-dest in de lus-body)
    - plain box B met store(v -> B), v in D            -> B in D
    - load uit plain box B in D                        -> dest in D
    - load uit een slot van holder-array A             -> dest in D
      (keten-pointer: *buckets[b])
    - GEP op D-lid                                     -> dest in D
    - Arithmetic met D-operand (pointer-aritmetiek)    -> dest in D
  H-leden (holder-arrays) - array-boxen waarvan een SLOT een
  arena-pointer bevat (store(v -> slot van A), v in D). De array-zelf
  is een gewone alloc (blijft calloc); alleen de slots zijn arena-tijd.

  Regels per site, per kandidaat-lus L (binnenste eerst, R7):
  R0   site-blok in body(L), niet het header-blok zelf.
  R3   D- of H-lid als return-waarde of call-argument -> demp.
  R6   D- of H-lid in F2-arena_cands of internal-ref box_cleanup -> demp
       (geen regime-menging).
  R2   elke READ van een D-lid buiten body(L) -> demp; elke read binnen
       body(L) gedomineerd door een D-def binnen body(L) (blok-
       dominance of zelfde blok met def-index < read-index). Houdt in:
       een box die de ronde overleeft (zoals p in hashmap) wordt elke
       iteratie herdefinieerd vóór elke lezing.
  R4   per H-array: bewezen volledige scrub vóór de back-edge:
       - alloc-maat-bronboxes van A (load(bron)+2)*8 patroon;
       - canonical while-scrub binnen body(L): init Literal-0 in
         preheader, header-ICmp(load var < load bron) met bron in de
         alloc-bronboxes (volledige dekking), body +1-increment en
         precies Literal-stores in A[var];
       - exit enkel via de header (geen break);
       - elke predecessor van elke back-edge-bron van L ligt in de
         scrub-body (elk pad site -> back-edge passeert de volledige
         scrub);
       - geen D-store in A in de post-scrub-zone (door header
         gedomineerd, buiten scrub-body).
  R5   back-edge-bronblokken van L bevatten geen D-reads en geen
       arena-sites (reset staat vooraan in het header-blok; eerste
       iteratie reset = no-op na init).

Vlag UIT: pass draait niet (vroege check in nc_to_c), output byte-identiek.
"""

from dataclasses import dataclass, field
from typing import Dict, List, Optional, Set, Tuple

from noodlecore.nir.ast import (
    AllocInst, ArithmeticInst, BasicBlock, BitcastInst, BranchInst, CallInst,
    ConditionalBranchInst, Function, GEPInst, ICmpInst, LoadInst,
    Literal, MemoryRef, Register, ReturnInst, StoreInst,
)


def _safe(name) -> Optional[str]:
    import re
    if not isinstance(name, str):
        return None
    s = re.sub(r"[^A-Za-z0-9_]", "_", name)
    if s and s[0].isdigit():
        s = "_" + s
    return s


def _reg_name(x) -> Optional[str]:
    if isinstance(x, Register):
        return _safe(x.name)
    return None


def _base_name(x) -> Optional[str]:
    """Register-naam of MemoryRef-address-Register-naam (c-safe)."""
    if isinstance(x, Register):
        return _safe(x.name)
    if isinstance(x, MemoryRef):
        a = getattr(x, "address", None)
        if isinstance(a, Register):
            return _safe(a.name)
    return None


# ---------------------------------------------------------------------------
# CFG
# ---------------------------------------------------------------------------

@dataclass
class CFG:
    labels: List[str]
    idx: Dict[str, int]
    succs: List[List[int]]
    preds: List[List[int]]
    dom: List[Set[int]]

    @staticmethod
    def build(func: Function) -> Optional["CFG"]:
        labels = [b.label for b in func.blocks]
        idx = {l: i for i, l in enumerate(labels)}
        if len(idx) != len(labels) or not labels:
            return None
        n = len(labels)
        succs: List[List[int]] = [[] for _ in range(n)]
        for b in func.blocks:
            i = idx[b.label]
            for inst in b.instructions:
                if isinstance(inst, BranchInst) and inst.target in idx:
                    succs[i].append(idx[inst.target])
                    break
                if isinstance(inst, ConditionalBranchInst):
                    for t in (inst.true_target, inst.false_target):
                        if t in idx:
                            succs[i].append(idx[t])
                    break
                if isinstance(inst, ReturnInst):
                    break
        preds: List[List[int]] = [[] for _ in range(n)]
        for i, ss in enumerate(succs):
            for s in ss:
                if i not in preds[s]:
                    preds[s].append(i)
        entry = 0
        allset = set(range(n))
        dom = [allset.copy() for _ in range(n)]
        dom[entry] = {entry}
        changed = True
        while changed:
            changed = False
            for b in range(n):
                if b == entry or not preds[b]:
                    continue
                new = set(allset)
                for p in preds[b]:
                    new &= dom[p]
                new |= {b}
                if new != dom[b]:
                    dom[b] = new
                    changed = True
        return CFG(labels, idx, succs, preds, dom)


@dataclass
class Loop:
    header: int
    body: Set[int]
    back_srcs: Set[int]


def _natural_loops(cfg: CFG) -> List[Loop]:
    loops: Dict[int, Set[int]] = {}
    back: Dict[int, Set[int]] = {}
    for u in range(len(cfg.labels)):
        for v in cfg.succs[u]:
            if v in cfg.dom[u]:
                body = {v, u}
                work = [u]
                while work:
                    x = work.pop()
                    if x == v:
                        continue
                    for p in cfg.preds[x]:
                        if p not in body:
                            body.add(p)
                            work.append(p)
                loops.setdefault(v, set()).update(body)
                back.setdefault(v, set()).add(u)
    return [Loop(h, loops[h], back[h]) for h in sorted(loops)]


# ---------------------------------------------------------------------------
# Plan
# ---------------------------------------------------------------------------

@dataclass
class LoopArenaPlan:
    # arena-naam -> {"header_label", "back_srcs", "sites"}
    arenas: Dict[str, dict] = field(default_factory=dict)
    # site-dest naam -> arena-naam
    site_map: Dict[str, str] = field(default_factory=dict)
    # site-dest naam -> dempingsreden (audit)
    reasons: Dict[str, str] = field(default_factory=dict)


# ---------------------------------------------------------------------------
# Hoofd-analyse
# ---------------------------------------------------------------------------

def analyse(func: Function, arena_cands: Set[str], box_cleanup: Set[str],
            rename: Dict[str, str]) -> LoopArenaPlan:
    plan = LoopArenaPlan()
    cfg = CFG.build(func)
    if cfg is None:
        return plan
    loops = _natural_loops(cfg)
    if not loops:
        return plan

    esc = rename or {}

    def en(n: Optional[str]) -> Optional[str]:
        return esc.get(n, n) if n else n

    blocks = func.blocks
    inst_at = [list(b.instructions) for b in blocks]

    # -- load-dest -> plain-bron-box ----------------------------------
    load_src_box: Dict[str, str] = {}
    for bi, insts in enumerate(inst_at):
        for inst in insts:
            if isinstance(inst, LoadInst) and inst.dest:
                src = _base_name(inst.address)
                if src:
                    dn0 = _reg_name(inst.dest)
                    if dn0:
                        load_src_box[dn0] = src

    # -- GEP-dest -> array-root (vaste punt; base = load(box) of GEP) --
    gep_root: Dict[str, str] = {}
    gep_dests: Set[str] = set()
    for insts in inst_at:
        for inst in insts:
            if isinstance(inst, GEPInst) and inst.dest:
                gd = _reg_name(inst.dest)
                if gd:
                    gep_dests.add(gd)
    changed = True
    while changed:
        changed = False
        for insts in inst_at:
            for inst in insts:
                if isinstance(inst, GEPInst) and inst.dest:
                    base = _base_name(inst.base_ptr)
                    if base is None:
                        continue
                    root = gep_root.get(base)
                    if root is None:
                        root = load_src_box.get(base, base)
                    dn = _reg_name(inst.dest)
                    if root and gep_root.get(dn) != root:
                        gep_root[dn] = root
                        changed = True

    # -- defs (Register-dest of plain-box store) -----------------------
    def_pos: Dict[str, Set[Tuple[int, int]]] = {}
    for bi, insts in enumerate(inst_at):
        for ii, inst in enumerate(insts):
            dn = _reg_name(getattr(inst, "dest", None))
            if dn:
                def_pos.setdefault(dn, set()).add((bi, ii))
            if isinstance(inst, StoreInst):
                addr_base = _base_name(inst.address)
                # plain box-store: address = MemoryRef(Register box) zonder
                # GEP-wortel (GEP-dest als address = slot-store, geen box-def)
                if addr_base and addr_base not in gep_dests:
                    root = gep_root.get(addr_base)
                    if root is None:
                        def_pos.setdefault(addr_base, set()).add((bi, ii))

    # -- reads ----------------------------------------------------------
    reads: Dict[str, Set[Tuple[int, int]]] = {}

    def add_read(n: Optional[str], pos: Tuple[int, int]):
        if n:
            reads.setdefault(n, set()).add(pos)

    def operand_names(inst) -> Set[str]:
        out: Set[str] = set()
        skip = {"dest", "line", "result", "metadata"}
        for attr in list(getattr(inst, "__dataclass_fields__", {}).keys()):
            if attr in skip:
                continue
            val = getattr(inst, attr, None)
            if isinstance(val, (Register, MemoryRef)):
                n = _base_name(val)
                if n:
                    out.add(n)
            elif isinstance(val, (list, tuple)):
                for item in val:
                    if isinstance(item, (Register, MemoryRef)):
                        n = _base_name(item)
                        if n:
                            out.add(n)
        return out

    for bi, insts in enumerate(inst_at):
        for ii, inst in enumerate(insts):
            if isinstance(inst, StoreInst):
                # value-operands lezen
                vn = _reg_name(inst.value)
                add_read(vn, (bi, ii))
                for nm in operand_names(inst.value):
                    add_read(nm, (bi, ii))
                addr_base = _base_name(inst.address)
                if addr_base in gep_dests:
                    add_read(addr_base, (bi, ii))  # GEP-adres-consumptie
                elif addr_base is not None:
                    root = gep_root.get(addr_base)
                    if root is not None:
                        add_read(addr_base, (bi, ii))  # slot via array-load
                continue
            for nm in operand_names(inst):
                add_read(nm, (bi, ii))

    # -- verwerk sites ---------------------------------------------------
    # R6 gebruikt EFFECTIEVE regimes: internal-ref boxes die tijdens de emissie
    # gedemote worden (store van een foreign pointer/gep-resultaat in de
    # plain box -> cleanup-attribuut wordt ontnomen) zijn in de finale
    # code gewone calloc-boxen: geen menging. Zelfde scan als de
    # demote-triggers in _gen_store (struct ptr reassign / foreign inhoud).
    alloc_dest_all: Set[str] = set()
    for insts in inst_at:
        for inst in insts:
            if isinstance(inst, AllocInst) and inst.dest:
                ad = _reg_name(inst.dest)
                if ad:
                    alloc_dest_all.add(ad)
    demoted_cleanup: Set[str] = set()
    for insts in inst_at:
        for inst in insts:
            if not isinstance(inst, StoreInst):
                continue
            bn = _base_name(inst.address)
            if bn is None or bn not in set(box_cleanup or ()):
                continue
            if bn in gep_dests:
                continue  # veld/slot-store, geen box-reassign
            if gep_root.get(bn) is not None:
                continue  # array-slot via load, geen box-reassign
            v = inst.value
            if isinstance(v, Register) and _reg_name(v) not in alloc_dest_all:
                demoted_cleanup.add(bn)
            elif isinstance(v, MemoryRef):
                demoted_cleanup.add(bn)
    effective_cleanup = set(box_cleanup or ()) - demoted_cleanup

    site_list: List[Tuple[int, int, str]] = []
    for bi, insts in enumerate(inst_at):
        for ii, inst in enumerate(insts):
            if isinstance(inst, CallInst) and inst.dest:
                fn = getattr(inst.function, "name", "")
                if fn == "noodle_alloc":
                    sname = _reg_name(inst.dest)
                    if sname:
                        site_list.append((bi, ii, sname))

    for bi, ii, site in site_list:
        reason = _check_site(cfg, loops, inst_at, bi, ii, site,
                             load_src_box, gep_root, gep_dests,
                             def_pos, reads, arena_cands,
                             effective_cleanup, plan)
        if reason:
            plan.reasons[site] = reason

    return plan


def _check_site(cfg, loops, inst_at, bi, ii, site, load_src_box,
                gep_root, gep_dests, def_pos, reads, arena_cands,
                effective_cleanup, plan) -> Optional[str]:
    """Voer R0-R7 uit voor één site. Registreert in plan bij succes.

    Return: dempingsreden (str) of None bij goedkeuring.
    """
    containing = sorted((lp for lp in loops if bi in lp.body),
                        key=lambda lp: (len(lp.body), lp.header))
    if not containing:
        return "R0: geen natuurlijke lus rond de site"

    # --- R1: D/H closure (vaste punt) ----------------------------------
    D: Set[str] = {site}
    H: Set[str] = set()

    # -- veld-taint: veld-indices die ergens een arena-adres dragen ------
    # NC-int-velden kunnen pointers bevatten (nxt). Een index is pas
    # adres-dragend als er een arena-waarde in gestored is. Globaal per
    # index (niet per struct): over-approximeert D -> sound, verliest
    # hoogstens optimalisatie (key/val blijven int, nxt wordt D).
    tainted_idx: Set[int] = set()

    def closure_step():
        grew = False
        for insts in inst_at:
            for inst in insts:
                if isinstance(inst, StoreInst):
                    vn = _reg_name(inst.value) if isinstance(inst.value, Register) else None
                    addr_base = _base_name(inst.address)
                    if addr_base is None:
                        continue
                    # Address-of escape: value = MemoryRef waarvan de base
                    # (of GEP-root) in D/H zit -> het DOEL krijgt een
                    # arena-adres in handen: doel telt als D-lid
                    if vn is None and isinstance(inst.value, MemoryRef):
                        vb = _base_name(inst.value)
                        vroot = gep_root.get(vb, vb) if vb else None
                        if (vb in D) or (vroot in D) or (vroot in H):
                            root_t = gep_root.get(addr_base, addr_base)
                            if root_t is None and addr_base not in gep_dests \
                                    and addr_base not in D:
                                D.add(addr_base)
                                grew = True
                            elif root_t is not None and root_t not in H \
                                    and root_t not in D:
                                H.add(root_t)
                                grew = True
                        continue
                    if vn is None:
                        continue
                    root = gep_root.get(addr_base)
                    if root is not None:
                        # slot-store op array-root (adres = GEP-dest of
                        # array-load): D-waarde in holder-slot -> H
                        if vn in D and root not in H and root not in D:
                            H.add(root)
                            grew = True
                        # veld-store in D-struct: taint de veld-index
                        if vn in D and root in D and addr_base in gep_dests:
                            fidx = _field_index(inst, inst_at)
                            if fidx is not None:
                                tainted_idx.add(fidx)
                    else:
                        # plain-box store (reassign): v in D -> box in D
                        if addr_base not in gep_dests and vn in D \
                                and addr_base not in D:
                            D.add(addr_base)
                            grew = True
                elif isinstance(inst, LoadInst) and inst.dest:
                    dn = _reg_name(inst.dest)
                    src = _base_name(inst.address)
                    if src is None or dn is None:
                        continue
                    root = gep_root.get(src)
                    if root is not None:
                        # load uit holder-slot (keten-pointer)
                        if root in H and dn not in D:
                            D.add(dn)
                            grew = True
                        # load uit veld van D-struct: alleen bij getaint
                        # veld-index (adres-dragend bewezen)
                        elif root in D and src in gep_dests:
                            fidx = _field_index(inst, inst_at)
                            if fidx is not None and fidx in tainted_idx \
                                    and dn not in D:
                                D.add(dn)
                                grew = True
                    else:
                        if src in D and dn not in D:
                            D.add(dn)
                            grew = True
                elif isinstance(inst, GEPInst) and inst.dest:
                    base = _base_name(inst.base_ptr)
                    dn = _reg_name(inst.dest)
                    if base and dn and base in D and dn not in D:
                        D.add(dn)
                        grew = True
                elif isinstance(inst, ArithmeticInst) and inst.dest:
                    o1 = _base_name(getattr(inst, "operand1", None))
                    o2 = _base_name(getattr(inst, "operand2", None))
                    dn = _reg_name(inst.dest)
                    if dn and (o1 in D or o2 in D) and dn not in D:
                        D.add(dn)  # pointer-aritmetiek op arena-waarde
                        grew = True
                elif isinstance(inst, BitcastInst) and inst.dest:
                    # internal-ref + internal-ref (merge 2dec): bitcast is een pure
                    # reinterpretatie — een arena-waarde stroomt bits-gewijs
                    # ongewijzigd door de cast. Zonder deze tak was cast-flow
                    # (bv. `alloc(..) as **AstNode`) onzichtbaar voor de
                    # D-closure: het box-doel kwam niet in D, R2/R3 zagen de
                    # tail-free niet en de site werd ten onrechte
                    # arena-gepromoteerd — free(arena-ptr) -> regime-conflict
                    # (exec_vec_group_try agg_alias ABRT, internal-ref; qb in
                    # ndb629_render_array malloc_vreport abort, internal-ref).
                    # Zelfde les als internal-ref: int64-cast-escape is
                    # alias-flow-zichtbaar; zelfde fix als F8a klasse-A in
                    # nc_to_c.py.
                    sv = _base_name(getattr(inst, "value", None))
                    dn = _reg_name(inst.dest)
                    if dn and sv and sv in D and dn not in D:
                        D.add(dn)
                        grew = True
        return grew

    while closure_step():
        pass

    AV = D | H

    # --- R3: return / call-argument ------------------------------------
    for insts in inst_at:
        for inst in insts:
            if isinstance(inst, ReturnInst):
                rv = _reg_name(getattr(inst, "value", None))
                if rv and rv in AV:
                    return "R3: AV-lid (%s) in return" % rv
            elif isinstance(inst, CallInst):
                for arg in getattr(inst, "arguments", ()) or ():
                    an = _reg_name(arg)
                    if an and an in AV:
                        return "R3: AV-lid (%s) als call-argument" % an
                    if isinstance(arg, MemoryRef):
                        ab = _base_name(arg)
                        aroot = gep_root.get(ab, ab) if ab else None
                        if (ab in AV) or (aroot in AV):
                            return "R3: AV-adres (&%s) als call-argument" % (ab or "?")

    # --- R6: geen regime-menging ---------------------------------------
    if AV & set(arena_cands or ()):
        return "R6: AV overlapt F2-arena-kandidaten"
    if AV & effective_cleanup:
        return "R6: AV overlapt effectieve internal-ref box-cleanup"

    last = "R7: geen lus met geldig bewijs"
    for lp in containing:
        body = lp.body
        if bi == lp.header:
            last = "R0: site in header-blok"
            continue

        # --- R2: read-geldigheid van D-leden ---------------------------
        ok = True
        for nm in D:
            for r in reads.get(nm, ()):
                if r[0] not in body:
                    ok = False
                    last = "R2: D-read van %s buiten de lus (blok %s)" % (
                        nm, cfg.labels[r[0]])
                    break
            if not ok:
                break
            in_defs = [d for d in def_pos.get(nm, ()) if d[0] in body]
            if not in_defs:
                if reads.get(nm):
                    ok = False
                    last = "R2: D-lid %s zonder def in de lus" % nm
                    break
                continue
            for r in reads.get(nm, ()):
                if r[0] not in body:
                    continue
                if not any(_dominates(cfg, d, r) for d in in_defs):
                    ok = False
                    last = "R2: read van %s niet gedomineerd door lus-def" % nm
                    break
            if not ok:
                break
        if not ok:
            continue

        # --- R4: scrub-bewijs per H-array ------------------------------
        for arr in sorted(H):
            proof = _scrub_proof(cfg, loops, inst_at, lp, arr, D,
                                 load_src_box, gep_root, gep_dests)
            if proof is not True:
                last = "R4: %s" % proof
                ok = False
                break
        if not ok:
            continue

        # --- R5: back-edge-blokken schoon ------------------------------
        for bsrc in lp.back_srcs:
            for jj, inst in enumerate(inst_at[bsrc]):
                if isinstance(inst, CallInst) and inst.dest and \
                        getattr(inst.function, "name", "") == "noodle_alloc":
                    ok = False
                    last = "R5: arena-site in back-edge-blok %s" % cfg.labels[bsrc]
                    break
                for nm in _inst_reads(inst, gep_dests):
                    if nm in D:
                        ok = False
                        last = "R5: D-read (%s) in back-edge-blok %s" % (
                            nm, cfg.labels[bsrc])
                        break
                if not ok:
                    break
            if not ok:
                break
        if not ok:
            continue

        # --- GO: registreer --------------------------------------------
        arena = "__nc_larena_%d" % lp.header
        info = plan.arenas.setdefault(arena, {
            "header_label": cfg.labels[lp.header],
            "back_srcs": sorted(lp.back_srcs),
            "sites": [],
        })
        info["sites"].append(site)
        plan.site_map[site] = arena
        return None

    return last


def _field_index(inst, inst_at, side="addr") -> Optional[int]:
    """Literal-veld-index van de GEP die een load/store adresseert.

    Zoekt de GEP-instructie waarvan de dest de address-base is en geeft
    het laatste Literal-index (veld-index) terug. Dynamische index
    (Register) = array-slot -> None (niet veld-getaint).
    """
    base = _base_name(getattr(inst, "address", None))
    if base is None:
        return None
    for insts in inst_at:
        for g in insts:
            if isinstance(g, GEPInst) and g.dest is not None \
                    and _reg_name(g.dest) == base and g.indices:
                last = g.indices[-1]
                if isinstance(last, Literal):
                    try:
                        return int(last.value)
                    except (TypeError, ValueError):
                        return None
    return None


def _inst_reads(inst, gep_dests) -> Set[str]:
    """Gelezen namen van één instructie (zelfde regels als de reads-kaart)."""
    out: Set[str] = set()
    if isinstance(inst, StoreInst):
        vn = _reg_name(inst.value)
        if vn:
            out.add(vn)
        addr_base = _base_name(inst.address)
        if addr_base is not None:
            if addr_base in gep_dests:
                out.add(addr_base)
            else:
                out.add(addr_base)  # conservative: slot- of box-lezing
        return out
    skip = {"dest", "line", "result", "metadata"}
    for attr in list(getattr(inst, "__dataclass_fields__", {}).keys()):
        if attr in skip:
            continue
        val = getattr(inst, attr, None)
        if isinstance(val, (Register, MemoryRef)):
            n = _base_name(val)
            if n:
                out.add(n)
        elif isinstance(val, (list, tuple)):
            for item in val:
                if isinstance(item, (Register, MemoryRef)):
                    n = _base_name(item)
                    if n:
                        out.add(n)
    return out


def _dominates(cfg: CFG, a: Tuple[int, int], b: Tuple[int, int]) -> bool:
    if a[0] == b[0]:
        return a[1] <= b[1]
    return a[0] in cfg.dom[b[0]]


# ---------------------------------------------------------------------------
# R4: scrub-bewijs
# ---------------------------------------------------------------------------

def _scrub_proof(cfg, loops, inst_at, lp, arr, D, load_src_box,
                 gep_root, gep_dests):
    """Bewijs volledige scrub van holder-array arr vóór elke back-edge
    van lus lp. Return True of reden-string."""
    # alloc-bronboxes van arr: (load(bron)+2)*8 -> noodle_alloc -> store->arr
    alloc_dests: Set[str] = set()
    for insts in inst_at:
        for inst in insts:
            if isinstance(inst, CallInst) and inst.dest and \
                    getattr(inst.function, "name", "") == "noodle_alloc":
                ad = _reg_name(inst.dest)
                if ad:
                    alloc_dests.add(ad)
    src_boxes: Set[str] = set()
    for insts in inst_at:
        for inst in insts:
            if not isinstance(inst, StoreInst):
                continue
            vn = _reg_name(inst.value)
            bn = _base_name(inst.address)
            if vn in alloc_dests and bn == arr:
                # producent-call van vn zoeken en arg-keten aflopen
                for insts2 in inst_at:
                    for inst2 in insts2:
                        if isinstance(inst2, CallInst) and inst2.dest and \
                                _reg_name(inst2.dest) == vn and \
                                getattr(inst2.function, "name", "") == "noodle_alloc":
                            if inst2.arguments:
                                src_boxes |= _arg_boxes(inst_at, inst2.arguments[0],
                                                        load_src_box)
    if not src_boxes:
        return "alloc-maat-bron van %s niet herleidbaar" % arr

    # kandidaat-scrub-store: Literal-store in een slot van arr, binnen body(lp)
    for bi in sorted(lp.body):
        for inst in inst_at[bi]:
            if not (isinstance(inst, StoreInst)
                    and isinstance(inst.value, Literal)
                    and isinstance(inst.address, MemoryRef)):
                continue
            a_base = _base_name(inst.address)
            if gep_root.get(a_base, a_base) != arr:
                continue
            sl_list = sorted((l for l in loops
                              if bi in l.body and l.body <= lp.body),
                             key=lambda l: (len(l.body), l.header))
            for sl in sl_list:
                r = _verify_scrub(cfg, inst_at, sl, lp, arr, D, src_boxes,
                                  load_src_box, gep_root, gep_dests)
                if r is True:
                    return True
    return "geen bewezen scrub-lus voor %s" % arr


def _arg_boxes(inst_at, arg, load_src_box, depth=0) -> Set[str]:
    """Bronboxes die in de waarde-keten van arg zitten (max 8 stappen)."""
    out: Set[str] = set()
    if depth > 8:
        return out
    nm = _reg_name(arg)
    if nm is None:
        return out
    lb = load_src_box.get(nm)
    if lb:
        out.add(lb)
    for insts in inst_at:
        for inst in insts:
            dest = getattr(inst, "dest", None)
            dn = _reg_name(dest) if dest is not None else None
            if dn != nm:
                continue
            if isinstance(inst, ArithmeticInst):
                for side in (getattr(inst, "operand1", None),
                             getattr(inst, "operand2", None)):
                    out |= _arg_boxes(inst_at, side, load_src_box, depth + 1)
            elif isinstance(inst, LoadInst):
                src = _base_name(inst.address)
                if src:
                    out.add(src)
    return out


def _verify_scrub(cfg, inst_at, sl, lp, arr, D, src_boxes,
                  load_src_box, gep_root, gep_dests):
    """Canonical while-vorm + volledige dekking + pad-bewijs voor sl."""
    hdr = sl.header
    hdr_insts = inst_at[hdr]

    # header-loads
    hdr_loads: Set[str] = set()
    for inst in hdr_insts:
        if isinstance(inst, LoadInst) and inst.dest:
            src = _base_name(inst.address)
            if src:
                hdr_loads.add(src)
    if not hdr_loads:
        return "scrub-header zonder loads"

    # inductievariabele: box waarvan een load met +1 verhoogd wordt en
    # waarvan de som teruggeschreven wordt naar dezelfde box
    var_boxes: Set[str] = set()
    for bi in sl.body:
        for inst in inst_at[bi]:
            if isinstance(inst, ArithmeticInst) and inst.dest:
                o1 = _base_name(getattr(inst, "operand1", None))
                o2 = _base_name(getattr(inst, "operand2", None))
                lit1 = isinstance(getattr(inst, "operand1", None), Literal)
                lit2 = isinstance(getattr(inst, "operand2", None), Literal)
                inc_src = None
                if lit2 and o1 is not None:
                    inc_src = o1
                elif lit1 and o2 is not None:
                    inc_src = o2
                if inc_src is None:
                    continue
                # +1 check
                litv = getattr(inst, "operand2", None) if lit2 else getattr(inst, "operand1", None)
                try:
                    if int(getattr(litv, "value", 0) or 0) != 1:
                        continue
                except (TypeError, ValueError):
                    continue
                box = load_src_box.get(inc_src)
                if box is not None:
                    var_boxes.add(box)
    if not var_boxes:
        return "geen +1-inductievariabele"
    if len(var_boxes) != 1:
        return "meerdere inductievariabelen"
    var_box = next(iter(var_boxes))
    if var_box not in hdr_loads:
        return "inductievariabele staat niet in de header-conditie"

    # bound = header-load die ook in de alloc-bronboxes zit (volledige dekking)
    bound = (hdr_loads - {var_box}) & src_boxes
    if not bound:
        return "scrub-bound deelt geen bron met de alloc-maat van %s" % arr

    # bound-boxes moeten stabiel zijn: precies één Literal-store op de
    # box in de hele functie (anders kan de scrub-lengte afwijken van de
    # alloc-maat: alloc met cap=64, later cap=32 -> under-scrub)
    for bb in bound:
        n_stores = 0
        for insts in inst_at:
            for inst in insts:
                if isinstance(inst, StoreInst) and _base_name(inst.address) == bb:
                    if not isinstance(inst.value, Literal):
                        return "bound-box %s krijgt niet-Literal waarde" % bb
                    n_stores += 1
        if n_stores != 1:
            return "bound-box %s heeft %d stores (wil exact 1 Literal-store)" % (bb, n_stores)

    # init 0 in preheader: blok buiten body dat de header domineert
    init_ok = False
    for bi in range(len(cfg.labels)):
        if bi in sl.body:
            continue
        if bi not in cfg.dom[hdr]:
            continue
        for inst in inst_at[bi]:
            if isinstance(inst, StoreInst) and isinstance(inst.value, Literal) \
                    and _base_name(inst.address) == var_box:
                try:
                    if int(inst.value.value or 0) == 0:
                        init_ok = True
                except (TypeError, ValueError):
                    pass
    if not init_ok:
        return "init 0 van %s ontbreekt in preheader" % var_box

    # exit enkel via header (geen break)
    for bi in sl.body:
        for s in cfg.succs[bi]:
            if s not in sl.body and bi != hdr:
                return "scrub-lus verlaat buiten de header (break?)"

    # pad-bewijs: elke pred van elke back-edge-bron van lp in scrub-body
    for bsrc in lp.back_srcs:
        for p in cfg.preds[bsrc]:
            if p not in sl.body:
                return "pad naar back-edge zonder scrub (blok %s)" % cfg.labels[p]

    # post-scrub-zone: geen D-store in arr buiten scrub-body binnen lp
    for bi in lp.body - sl.body:
        if hdr not in cfg.dom[bi]:
            continue
        for inst in inst_at[bi]:
            if isinstance(inst, StoreInst) and isinstance(inst.address, MemoryRef):
                vn = _reg_name(inst.value) if isinstance(inst.value, Register) else None
                if vn and vn in D:
                    root = gep_root.get(_base_name(inst.address),
                                        _base_name(inst.address))
                    if root == arr:
                        return "D-store in %s na de scrub (blok %s)" % (
                            arr, cfg.labels[bi])
    return True
