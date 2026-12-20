#!/usr/bin/env python3

# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-NC-1.0.0

"""
NIR to MLIR Generator — Converts NIR to MLIR (func, arith, memref, cf dialects)

Pipeline: .nc → NIR → MLIR → (mlir-opt lowering) → LLVM IR → clang → binary

Project: NoodleCore
Author: Michael van Erp + Hermes
Created: 2026-07-24
"""

from typing import Dict, List, Set, Optional
import re

from .ast import (
    NIRModule,
    Function as NIRFunction,
    BasicBlock,
    NIRInstruction,
    AllocInst, LoadInst, StoreInst, ArithmeticInst,
    BranchInst, ConditionalBranchInst, ReturnInst,
    CallInst, ICmpInst, GEPInst, BitcastInst, SelectInst,
    Register, GlobalSymbol, Literal, MemoryRef,
)


class MLIRGenerator:
    """Generates MLIR from NIR modules using func/arith/memref/cf dialects"""

    def __init__(self):
        self.mapping: Dict[str, str] = {}
        self.temp_counter = 0
        self.const_cache: Dict[str, str] = {}
        self.pending_consts: List[str] = []

    def new_temp(self) -> str:
        self.temp_counter += 1
        return f"%mlir_t{self.temp_counter}"

    def _mangle(self, name) -> str:
        name_str = str(name) if not hasattr(name, 'name') else name.name
        if name_str in self.mapping:
            return self.mapping[name_str]
        clean = name_str.lstrip('%@')
        clean = re.sub(r'[^a-zA-Z0-9_]', '_', clean)
        if clean and clean[0].isdigit():
            clean = '_' + clean
        if not clean:
            clean = f'v{self.temp_counter}'
        mlir_name = f"%{clean}"
        base = mlir_name
        while mlir_name in self.mapping.values():
            self.temp_counter += 1
            mlir_name = f"{base}_{self.temp_counter}"
        self.mapping[name_str] = mlir_name
        return mlir_name

    def _label(self, label) -> str:
        clean = str(label).lstrip('%@')
        clean = re.sub(r'[^a-zA-Z0-9_]', '_', clean)
        return f"^{clean}"

    def _val(self, operand) -> str:
        """Extract MLIR value reference. Constants become arith.constant declarations."""
        if isinstance(operand, Literal):
            return self._make_const(operand.value)
        elif isinstance(operand, Register):
            return self._mangle(operand.name)
        elif isinstance(operand, MemoryRef):
            return self._mangle(operand.address.name if hasattr(operand, 'address') else str(operand))
        elif isinstance(operand, GlobalSymbol):
            return self._mangle(operand.name)
        elif isinstance(operand, (int, float)):
            return self._make_const(operand)
        elif hasattr(operand, 'name'):
            return self._mangle(operand.name)
        else:
            s = str(operand)
            if s.lstrip('-').isdigit():
                return self._make_const(s)
            return self._mangle(s)

    def _make_const(self, value) -> str:
        """Create or reuse an arith.constant declaration"""
        v = str(value)
        if v in self.const_cache:
            return self.const_cache[v]
        cname = f"%mlir_c{self.temp_counter}"
        self.temp_counter += 1
        self.const_cache[v] = cname
        self.pending_consts.append(f"{cname} = arith.constant {v} : i64")
        return cname

    def _memref(self, operand) -> str:
        if isinstance(operand, MemoryRef):
            return self._mangle(operand.address.name)
        elif isinstance(operand, Register):
            return self._mangle(operand.name)
        return self._mangle(str(operand))

    def generate(self, module: NIRModule) -> str:
        lines = ['module {']

        # Note: @malloc is declared by MLIR's finalize-memref-to-llvm pass
        # when memref.alloc is used. We don't need to declare it here.

        for func in module.functions:
            self.mapping.clear()
            self.temp_counter = 0
            self.const_cache.clear()
            self.pending_consts = []
            # Analyze which params/vars are arrays (used with get/set)
            self._analyze_arrays(func)
            lines.extend(self._gen_function(func))
            lines.append('')
        lines.append('}')
        return '\n'.join(lines)

    def _analyze_arrays(self, func: NIRFunction):
        """Detect which parameters and local vars are array pointers.
        
        Uses def-use tracing: parameters stored to allocas, then loaded
        into temps. We trace through to mark all derived registers.
        
        Populates:
          self.array_params — set of PARAM names that are arrays (→ memref<?xi64>)
          self.memref_vars — set of alloc() result names
          self.array_alias_map — maps ANY register name → its memref MLIR name
                                 (for params: the param's MLIR name)
        """
        self.array_params = set()
        self.memref_vars = set()
        self.array_alias_map = {}  # reg_name → MLIR var name of the array
        
        param_names = set()
        param_to_mlir = {}  # param_name → MLIR name (will be set later in _gen_function)
        if hasattr(func, 'parameters') and func.parameters:
            for p in func.parameters:
                if hasattr(p, 'register') and p.register:
                    param_names.add(p.register.name)
        
        # Build def-use chains: load_map (dest → alloca) and store_map (alloca → stored_reg)
        load_map = {}   # temp_name → alloca_name it was loaded from
        store_map = {}  # alloca_name → register name stored into it
        
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    addr_name = self._memvar_name(inst.address)
                    if addr_name and isinstance(inst.value, Register):
                        store_map[addr_name] = inst.value.name
                elif isinstance(inst, LoadInst):
                    addr_name = self._memvar_name(inst.address)
                    dest_name = getattr(inst.dest, 'name', None) if inst.dest else None
                    if addr_name and dest_name:
                        load_map[dest_name] = addr_name
        
        # First pass: find alloc() results → memref vars
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst):
                    func_attr = getattr(inst, 'function', None)
                    if func_attr is None:
                        continue
                    fname = getattr(func_attr, 'name', str(func_attr))
                    if fname == 'alloc' and inst.dest:
                        raw_name = getattr(inst.dest, 'name', None)
                        if raw_name:
                            self.memref_vars.add(raw_name)
        
        # Second pass: scan get/set calls to find array parameters
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst):
                    func_attr = getattr(inst, 'function', None)
                    if func_attr is None:
                        continue
                    fname = getattr(func_attr, 'name', str(func_attr))
                    if fname in ('get', 'set', 'get64', 'set64'):
                        if inst.arguments:
                            arg = inst.arguments[0]
                            arg_name = getattr(arg, 'name', None) if isinstance(arg, Register) else None
                            if arg_name:
                                # Trace def-use: arg → load_map → alloca → store_map → original
                                source_alloca = load_map.get(arg_name, arg_name)
                                original = store_map.get(source_alloca, source_alloca)
                                if original in param_names:
                                    self.array_params.add(original)

    def _gen_function(self, func: NIRFunction) -> List[str]:
        ind = "  "
        lines = []

        # Track parameter names — these are direct SSA values, not memrefs
        self.param_names = set()

        # Build inst_map: dest_name → instruction (for affine expression tracing)
        self.inst_map = {}
        for block in func.blocks:
            for inst in block.instructions:
                if hasattr(inst, 'dest') and inst.dest:
                    dn = getattr(inst.dest, 'name', None)
                    if dn:
                        self.inst_map[dn] = inst

        # Build alloca_to_source: trace alloca → original param/var name
        # e.g. %N stored to alloca %N_a, loaded back → traces to param N
        self.alloca_to_source = {}
        load_map = {}
        store_map = {}
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, StoreInst):
                    addr_name = self._memvar_name(inst.address)
                    if addr_name and isinstance(inst.value, Register):
                        store_map[addr_name] = inst.value.name
                elif isinstance(inst, LoadInst):
                    addr_name = self._memvar_name(inst.address)
                    dest_name = getattr(inst.dest, 'name', None) if inst.dest else None
                    if addr_name and dest_name:
                        load_map[dest_name] = addr_name
        # alloca name → param name
        for alloca_name, stored_reg in store_map.items():
            self.alloca_to_source[alloca_name] = stored_reg

        params = []
        if hasattr(func, 'parameters') and func.parameters:
            for p in func.parameters:
                # Parameter has .register (Register) with .name
                if hasattr(p, 'register') and p.register:
                    pname = self._mangle(p.register.name)
                    self.param_names.add(p.register.name)
                    # Array params get memref type
                    if p.register.name in self.array_params:
                        params.append(f"{pname}: memref<?xi64>")
                    else:
                        params.append(f"{pname}: i64")
                else:
                    pname = self._mangle(p.name if hasattr(p, 'name') else str(p))
                    params.append(f"{pname}: i64")

        lines.append(f"{ind}func.func @{func.name}({', '.join(params)}) -> i64 {{")

        # Reset per-function state
        self._ub_names = {}
        self._symbol_cache = {}  # param_name → MLIR index-typed var (cast once in prelude)
        self._symbol_cast_lines = []  # lines to emit before first affine.for

        # Build array alias map: map all temps that trace back to an array param
        # to the param's MLIR name. This lets _gen_call use memref.load/store.
        if self.array_params or self.memref_vars:
            # Rebuild def-use maps (same logic as _analyze_arrays)
            load_map = {}
            store_map = {}
            for block in func.blocks:
                for inst in block.instructions:
                    if isinstance(inst, StoreInst):
                        addr_name = self._memvar_name(inst.address)
                        if addr_name and isinstance(inst.value, Register):
                            store_map[addr_name] = inst.value.name
                    elif isinstance(inst, LoadInst):
                        addr_name = self._memvar_name(inst.address)
                        dest_name = getattr(inst.dest, 'name', None) if inst.dest else None
                        if addr_name and dest_name:
                            load_map[dest_name] = addr_name
            
            # For each array param, find all temps that load from its alloca chain
            # and map them to the param's MLIR name
            for param_name in self.array_params:
                mlir_name = self.mapping.get(param_name, f'%{param_name}')
                self.array_alias_map[param_name] = mlir_name
                # Case 1: param is stored to an alloca, then loaded from it
                for alloca_name, stored_reg in store_map.items():
                    if stored_reg == param_name:
                        for dest_name, src in load_map.items():
                            if src == alloca_name:
                                self.array_alias_map[dest_name] = mlir_name
                # Case 2: param IS the alloca itself (NC stores param directly)
                # Loads directly from the param's alloca slot trace back to it
                for dest_name, src in load_map.items():
                    if src == param_name:
                        self.array_alias_map[dest_name] = mlir_name
            
            # For each alloc'd memref var, map it too
            for var_name in self.memref_vars:
                self.array_alias_map[var_name] = self.mapping.get(var_name, f'%{var_name}')

        # Detect loops for affine.for conversion
        from .loop_detector import LoopDetector
        detector = LoopDetector()
        loops = detector.detect(func)

        # Build maps
        loop_headers = {}  # header_label → LoopInfo
        loop_body_labels = set()  # all body labels (to skip in normal traversal)
        loop_exit_labels = {}  # exit_label → LoopInfo
        for loop in loops:
            loop_headers[loop.header_label] = loop
            loop_body_labels.add(loop.body_label)
            loop_exit_labels[loop.exit_label] = loop
            for child in loop.children:
                loop_headers[child.header_label] = child
                loop_body_labels.add(child.body_label)
                loop_exit_labels[child.exit_label] = child
                for child2 in child.children:
                    loop_headers[child2.header_label] = child2
                    loop_body_labels.add(child2.body_label)
                    loop_exit_labels[child2.exit_label] = child2

        # All labels that belong to loops (should not be emitted as standalone blocks)
        all_loop_labels = set(loop_headers.keys()) | loop_body_labels

        # Exit blocks of inner loops are already emitted inside _gen_affine_for
        # Only the OUTERMOST loop's exit block should be emitted after the loop
        inner_exit_labels = set()
        for hdr, loop in loop_headers.items():
            if loop.parent is not None:  # inner loop
                inner_exit_labels.add(loop.exit_label)

        # Generate blocks
        all_block_lines = []
        for i, block in enumerate(func.blocks):
            if block.label in loop_headers:
                # This is a loop header — generate affine.for (but only for outermost loops)
                loop = loop_headers[block.label]
                if loop.parent is None:  # only generate outermost loops here
                    loop_lines = self._gen_affine_for(loop, func, ind + "  ", loop_headers)
                    all_block_lines.extend(loop_lines)
                # Inner loops are generated recursively by _gen_affine_for
            elif block.label in all_loop_labels:
                # Body block — already handled inside _gen_affine_for
                continue
            elif block.label in inner_exit_labels:
                # Inner loop exit — already emitted inside _gen_affine_for
                continue
            elif block.label in loop_exit_labels:
                # Outermost loop exit — emit code after loop (e.g. return)
                block_lines = self._gen_loop_exit_block(block, func, ind + "  ")
                all_block_lines.extend(block_lines)
            else:
                all_block_lines.extend(self._gen_block(block, i == 0, ind + "  ",
                                                       skip_branch_to=set(loop_headers.keys())))

        # Prepend constant declarations to entry block
        if self.pending_consts:
            for c in self.pending_consts:
                lines.append(f"{ind + '  '}{c}")

        lines.extend(all_block_lines)
        lines.append(f"{ind}}}")
        return lines

    def _gen_affine_for(self, loop, func: NIRFunction, ind: str,
                        loop_headers: Dict) -> List[str]:
        """Generate affine.for loop.

        MLIR affine.for bounds can only use symbols defined OUTSIDE the loop nest.
        So we compute all loop bounds BEFORE the outermost loop and pass them in.
        """
        # For the outermost loop, pre-compute all bounds
        if loop.parent is None:
            prelude = self._gen_loop_prelude(loop, func, ind)
        else:
            prelude = []

        lines = list(prelude)
        lines.extend(self._gen_affine_for_inner(loop, func, ind, loop_headers))
        return lines

    def _gen_loop_prelude(self, loop, func: NIRFunction, ind: str) -> List[str]:
        """Pre-compute all loop bounds before the outermost affine.for."""
        lines = []
        all_loops = self._collect_all_loops(loop)
        label_to_idx = {b.label: i for i, b in enumerate(func.blocks)}

        for lp in all_loops:
            if lp.bound_var:
                # The bound_var may be an alloca — we need the LOADED value, not the pointer.
                # Check if there's a LoadInst in the header that loads this var.
                hdr_idx = label_to_idx.get(lp.header_label, -1)
                loaded_bound = None  # Will hold the MLIR name of the loaded bound value
                if hdr_idx >= 0:
                    hdr_block = func.blocks[hdr_idx]
                    for inst in hdr_block.instructions:
                        if isinstance(inst, (ICmpInst, ConditionalBranchInst)):
                            continue
                        if isinstance(inst, LoadInst):
                            memvar = self._memvar_name(inst.address)
                            if memvar in getattr(self, 'affine_indices', set()):
                                continue
                            if memvar in self.param_names:
                                if inst.dest:
                                    self.mapping[inst.dest.name] = self._mangle(memvar)
                                continue
                            lines.extend(self._gen_inst(inst, ind))
                            # Check if this load produces the bound value
                            if memvar == lp.bound_var and inst.dest:
                                loaded_bound = self._mangle(inst.dest.name)
                        else:
                            lines.extend(self._gen_inst(inst, ind))

                # Use the loaded value if we found it, otherwise the raw mangled name
                bound_val = loaded_bound if loaded_bound else self._mangle(lp.bound_var)
                # Generate a unique bound name per loop (iter_var may repeat across loops)
                ub_name = f"%{lp.header_label}_ub"
                ub_name = ub_name.replace('%', '%').replace('while_check_', 'ub_')
                lines.append(f"{ind}{ub_name} = arith.index_castui {bound_val} : i64 to index")
                # Store so _gen_affine_for_inner can find it
                if not hasattr(self, '_ub_names'):
                    self._ub_names = {}
                self._ub_names[lp.header_label] = ub_name
            # Literal bounds don't need pre-computation

        # Cast non-array parameters to index type for use as affine symbols.
        # These must be defined OUTSIDE the affine.for loops.
        for pname in self.param_names:
            if pname not in self.array_params:
                mlir_name = self.mapping.get(pname, f'%{pname}')
                sym_cast = f"%{pname}_idx_sym"
                lines.append(f"{ind}{sym_cast} = arith.index_castui {mlir_name} : i64 to index")
                self._symbol_cache[mlir_name] = sym_cast

        return lines

    def _collect_all_loops(self, loop) -> list:
        """Collect a loop and all its descendants depth-first."""
        result = [loop]
        for child in loop.children:
            result.extend(self._collect_all_loops(child))
        return result

    def _gen_affine_for_inner(self, loop, func: NIRFunction, ind: str,
                              loop_headers: Dict) -> List[str]:
        """Generate affine.for loop body (assumes bounds are pre-computed)."""
        lines = []

        if loop.bound_var:
            # Use unique bound name from prelude (stored in _ub_names)
            if hasattr(self, '_ub_names') and loop.header_label in self._ub_names:
                bound = self._ub_names[loop.header_label]
            else:
                bound = f"%{loop.iter_var}_ub"  # fallback
        else:
            bound = str(loop.bound_literal)

        iter_mlir = f"%{loop.iter_var}_idx"
        self.affine_indices = getattr(self, 'affine_indices', set())
        self.affine_indices.add(loop.iter_var)

        lines.append(f"{ind}affine.for {iter_mlir} = 0 to {bound} {{")

        # Cast affine index (type 'index') to i64 for arithmetic with our i64 values
        iter_i64 = f"%{loop.iter_var}_i64"
        lines.append(f"{ind + '  '}{iter_i64} = arith.index_cast {iter_mlir} : index to i64")
        # Map iter_var to the i64 version so loads are replaced by this SSA value
        self.mapping[loop.iter_var] = iter_i64
        label_to_idx = {b.label: i for i, b in enumerate(func.blocks)}

        # 1. Body block: emit inits (acc=0, k=0) minus branches & own iter init
        body_idx = label_to_idx.get(loop.body_label, -1)
        if body_idx >= 0:
            for inst in func.blocks[body_idx].instructions:
                if isinstance(inst, (BranchInst, ConditionalBranchInst)):
                    continue
                if isinstance(inst, StoreInst):
                    addr_name = self._memvar_name(inst.address)
                    if addr_name == loop.iter_var:
                        continue
                if self._is_step_arith(inst, func.blocks[body_idx]):
                    continue
                lines.extend(self._gen_inst(inst, ind + "  "))

        # 2. Children: generate child loop + child's exit block code (post-inner-loop)
        for child in loop.children:
            lines.extend(self._gen_affine_for_inner(child, func, ind + "  ", loop_headers))
            # Emit child's exit block: code that runs AFTER child loop but inside THIS loop
            child_exit_idx = label_to_idx.get(child.exit_label, -1)
            if child_exit_idx >= 0:
                lines.extend(self._gen_block_filtered(func.blocks[child_exit_idx], ind + "  "))

        lines.append(f"{ind}}}")
        return lines

    # --- Helpers for instruction filtering ---

    def _memvar_name(self, addr) -> Optional[str]:
        """Extract the memory variable name from a StoreInst/LoadInst address."""
        if isinstance(addr, MemoryRef) and hasattr(addr, 'address'):
            if hasattr(addr.address, 'name'):
                return addr.address.name
        return None

    def _is_step_arith(self, inst, block: BasicBlock) -> bool:
        """Check if an ArithmeticInst computes iter+step (stored to an affine index)."""
        if not isinstance(inst, ArithmeticInst):
            return False
        if not inst.dest:
            return False
        dest_name = getattr(inst.dest, 'name', None)
        if not dest_name:
            return False
        affine = getattr(self, 'affine_indices', set())
        for inst2 in block.instructions:
            if isinstance(inst2, StoreInst):
                if isinstance(inst2.value, Register) and getattr(inst2.value, 'name', None) == dest_name:
                    if self._memvar_name(inst2.address) in affine:
                        return True
        return False

    def _gen_block_filtered(self, block: BasicBlock, ind: str) -> List[str]:
        """Emit block instructions, skipping step stores, step arith, and branches."""
        lines = []
        affine = getattr(self, 'affine_indices', set())
        for inst in block.instructions:
            if isinstance(inst, (BranchInst, ConditionalBranchInst)):
                continue
            if isinstance(inst, StoreInst):
                if self._memvar_name(inst.address) in affine:
                    continue
            if self._is_step_arith(inst, block):
                continue
            lines.extend(self._gen_inst(inst, ind))
        return lines

    def _gen_loop_exit_block(self, block: BasicBlock, func: NIRFunction,
                             ind: str) -> List[str]:
        """Generate a loop exit block, skipping step instructions and back-branches."""
        lines = []
        for inst in block.instructions:
            # Skip stores to affine induction variables (step stores)
            if isinstance(inst, StoreInst):
                addr_name = None
                if isinstance(inst.address, MemoryRef) and hasattr(inst.address, 'address'):
                    addr_name = inst.address.address.name
                if addr_name in getattr(self, 'affine_indices', set()):
                    continue
            # Skip branches (handled by affine.for structure)
            if isinstance(inst, (BranchInst, ConditionalBranchInst)):
                continue
            lines.extend(self._gen_inst(inst, ind))
        return lines

    def _gen_block(self, block: BasicBlock, is_entry: bool, ind: str,
                   skip_branch_to: Set = None) -> List[str]:
        lines = []
        if not is_entry:
            lines.append(f"{ind}{self._label(block.label)}:")
        for inst in block.instructions:
            # Skip branches that go to a loop header (handled by affine.for)
            if skip_branch_to and isinstance(inst, (BranchInst, ConditionalBranchInst)):
                target = getattr(inst, 'target', None) or getattr(inst, 'true_target', None)
                if target in skip_branch_to:
                    continue
            lines.extend(self._gen_inst(inst, ind))
        return lines

    def _gen_inst(self, inst: NIRInstruction, ind: str) -> List[str]:
        if isinstance(inst, AllocInst):
            # Scalar locals → use LLVM alloca directly (more optimizable than memref)
            var = self._mangle(inst.dest.name)
            return [f"{ind}{var} = llvm.alloca {self._const(1)} x i64 : (i64) -> !llvm.ptr"]

        elif isinstance(inst, StoreInst):
            val = self._val(inst.value)
            mem = self._memref(inst.address)
            return [f"{ind}llvm.store {val}, {mem} : i64, !llvm.ptr"]

        elif isinstance(inst, LoadInst):
            # Check if loading a parameter — parameters are direct SSA values, not memrefs
            ref_name = None
            if isinstance(inst.address, MemoryRef) and hasattr(inst.address, 'address'):
                ref_name = inst.address.address.name if hasattr(inst.address.address, 'name') else None
            elif isinstance(inst.address, Register):
                ref_name = inst.address.name
            if ref_name and ref_name in self.param_names:
                # Parameter is a direct SSA value — alias the dest to the param name
                param_val = self._mangle(ref_name)
                if inst.dest:
                    self.mapping[inst.dest.name] = param_val
                return []  # no instruction needed — it's just an alias
            # Check if loading an affine induction variable — these are SSA values
            if ref_name and ref_name in getattr(self, 'affine_indices', set()):
                affine_val = self._mangle(ref_name)
                if inst.dest:
                    self.mapping[inst.dest.name] = affine_val
                return []
            # Normal load from local alloca (llvm.ptr)
            dest = self._mangle(inst.dest.name)
            mem = self._memref(inst.address)
            return [f"{ind}{dest} = llvm.load {mem} : !llvm.ptr -> i64"]

        elif isinstance(inst, ArithmeticInst):
            dest = self._mangle(inst.dest.name)
            lhs = self._val(inst.operand1)
            rhs = self._val(inst.operand2)
            op_map = {"add": "addi", "sub": "subi", "mul": "muli",
                      "div": "divsi", "mod": "remsi", "and": "andi",
                      "or": "ori", "xor": "xori", "shl": "shli", "shr": "shrsi"}
            op = op_map.get(inst.opcode, "addi")
            return [f"{ind}{dest} = arith.{op} {lhs}, {rhs} : i64"]

        elif isinstance(inst, ICmpInst):
            dest = self._mangle(inst.dest.name)
            lhs = self._val(inst.operand1)
            rhs = self._val(inst.operand2)
            return [f"{ind}{dest} = arith.cmpi {inst.predicate}, {lhs}, {rhs} : i64"]

        elif isinstance(inst, BranchInst):
            return [f"{ind}cf.br {self._label(inst.target)}"]

        elif isinstance(inst, ConditionalBranchInst):
            cond = self._val(inst.condition)
            t = self._label(inst.true_target)
            f = self._label(inst.false_target)
            return [f"{ind}cf.cond_br {cond}, {t}, {f}"]

        elif isinstance(inst, ReturnInst):
            if inst.value is not None:
                val = self._val(inst.value)
                return [f"{ind}return {val} : i64"]
            return [f"{ind}return"]

        elif isinstance(inst, CallInst):
            return self._gen_call(inst, ind)

        else:
            cls = type(inst).__name__
            return [f"{ind}// TODO MLIR: {cls}"]

    def _const(self, value) -> str:
        """Shortcut for _make_const"""
        return self._make_const(value)

    def _try_affine_access(self, inst: CallInst, args: list, ind: str,
                           is_store: bool = False) -> Optional[List[str]]:
        """Try to generate affine.load/store instead of memref.load/store.

        Traces the index expression backward through the instruction chain:
          add(mul(loop_var, symbol), loop_var2)
          → affine_map<(d0, d1)[s0] -> (d0 * s0 + d1)>

        Returns None if the pattern isn't recognized (caller falls back).
        """
        if not hasattr(self, 'inst_map') or not hasattr(self, 'affine_indices'):
            return None

        # Get the index argument (arg[1] for get, arg[1] for set)
        idx_arg = inst.arguments[1] if len(inst.arguments) > 1 else None
        if not isinstance(idx_arg, Register):
            return None

        # Trace the index expression to an affine form
        expr = self._trace_affine_expr(idx_arg.name)
        if expr is None:
            return None

        # expr = {'dims': [(name, mlir_var)], 'symbols': [(name, mlir_var)],
        #         'map_str': "d0*s0+d1", 'dim_vars': [...], 'sym_vars': [...]}

        # Get the memref name
        ptr_arg = inst.arguments[0]
        ptr_raw = getattr(ptr_arg, 'name', None) if isinstance(ptr_arg, Register) else None
        if not ptr_raw:
            return None
        memref_name = getattr(self, 'array_alias_map', {}).get(ptr_raw)
        if not memref_name:
            return None

        # Build the affine expression
        dim_vars = expr['dim_vars']  # list of MLIR %vars
        sym_vars = expr['sym_vars']  # list of MLIR %vars
        map_expr = expr['map_expr']  # e.g. "d0*s0+d1"

        n_dims = len(dim_vars)
        n_syms = len(sym_vars)
        dim_names = [f"d{i}" for i in range(n_dims)]
        sym_names = [f"s{i}" for i in range(n_syms)]

        # Build affine_map declaration
        if n_syms > 0:
            map_sig = f"({', '.join(dim_names)})[{' ,'.join(sym_names)}] -> ({map_expr})"
        else:
            map_sig = f"({', '.join(dim_names)}) -> ({map_expr})"

        dim_args = ', '.join(dim_vars)
        if sym_vars:
            sym_args = ', '.join(sym_vars)
            apply_args = f"({dim_args})[{sym_args}]"
        else:
            apply_args = f"({dim_args})"

        if is_store:
            val = args[2]  # value to store
            result_lines = []
            # Get cached symbol casts (defined in prelude, outside loops)
            cast_sym_vars = []
            for sv in sym_vars:
                if sv in self._symbol_cache:
                    cast_sym_vars.append(self._symbol_cache[sv])
                else:
                    cast_sym_vars.append(sv)

            # Build inline affine expression
            inline_expr = map_expr
            for i, dv in enumerate(dim_vars):
                inline_expr = inline_expr.replace(f"d{i}", dv)
            for i, sv in enumerate(cast_sym_vars):
                inline_expr = inline_expr.replace(f"s{i}", f"symbol({sv})")

            result_lines.append(
                f"{ind}affine.store {val}, {memref_name}[{inline_expr}] : memref<?xi64>"
            )
            return result_lines
        else:
            dest = self._mangle(inst.dest.name) if inst.dest else self.new_temp()
            result_lines = []
            cast_sym_vars = []
            for sv in sym_vars:
                if sv in self._symbol_cache:
                    cast_sym_vars.append(self._symbol_cache[sv])
                else:
                    cast_sym_vars.append(sv)

            # Build inline affine expression
            inline_expr = map_expr
            for i, dv in enumerate(dim_vars):
                inline_expr = inline_expr.replace(f"d{i}", dv)
            for i, sv in enumerate(cast_sym_vars):
                inline_expr = inline_expr.replace(f"s{i}", f"symbol({sv})")

            result_lines.append(
                f"{ind}{dest} = affine.load {memref_name}[{inline_expr}] : memref<?xi64>"
            )
            return result_lines

    def _trace_affine_expr(self, reg_name: str) -> Optional[dict]:
        """Trace a register backward through mul/add instructions to find
        an affine expression: d_i * s_j + d_k.

        Returns {'dim_vars': [...], 'sym_vars': [...], 'map_expr': "..."} or None.
        """
        inst = self.inst_map.get(reg_name)
        if inst is None:
            return None

        # Resolve a register to its "source": loop var (dim), param/symbol, or constant
        def resolve_operand(operand):
            """Returns ('dim', mlir_var), ('sym', mlir_var), ('const', value), or None."""
            if isinstance(operand, Literal):
                return ('const', str(operand.value))
            if not isinstance(operand, Register):
                return None
            name = operand.name

            # Is it a loop variable directly?
            if name in self.affine_indices:
                mlir_var = f"%{name}_idx"
                return ('dim', mlir_var)

            # Is it loaded from an alloca? The alloca NAME is the variable name.
            # If that alloca name is a loop var, it's a dim.
            load_inst = self.inst_map.get(name)
            if isinstance(load_inst, LoadInst):
                alloca_name = self._memvar_name(load_inst.address)
                if alloca_name:
                    # The alloca name IS the source variable name (row, col, k, N, etc.)
                    if alloca_name in self.affine_indices:
                        mlir_var = f"%{alloca_name}_idx"
                        return ('dim', mlir_var)
                    if alloca_name in self.param_names:
                        mlir_var = self.mapping.get(alloca_name, f'%{alloca_name}')
                        return ('sym', mlir_var)
                    # Check if it was stored from a param
                    source = self.alloca_to_source.get(alloca_name)
                    if source and source in self.affine_indices:
                        mlir_var = f"%{source}_idx"
                        return ('dim', mlir_var)
                    if source and source in self.param_names:
                        mlir_var = self.mapping.get(source, f'%{source}')
                        return ('sym', mlir_var)

            # Direct param reference
            if name in self.param_names:
                mlir_var = self.mapping.get(name, f'%{name}')
                return ('sym', mlir_var)

            return None

        # Case 1: add(mul(d, s), d2) → d*s + d2
        if isinstance(inst, ArithmeticInst) and inst.opcode == 'add':
            lhs = inst.operand1
            rhs = inst.operand2

            # Try both orderings
            for a, b in [(lhs, rhs), (rhs, lhs)]:
                a_inst = self.inst_map.get(getattr(a, 'name', ''))
                if isinstance(a_inst, ArithmeticInst) and a_inst.opcode == 'mul':
                    mul_lhs_res = resolve_operand(a_inst.operand1)
                    mul_rhs_res = resolve_operand(a_inst.operand2)
                    b_res = resolve_operand(b)

                    if mul_lhs_res and mul_rhs_res and b_res:
                        # Need exactly one dim and one sym/const in the mul
                        mul_parts = sorted([mul_lhs_res, mul_rhs_res], key=lambda x: x[0])
                        if mul_parts[0][0] == 'dim' and mul_parts[1][0] in ('sym', 'const'):
                            d_var = mul_parts[0][1]
                            s_var = mul_parts[1][1]
                            s_kind = mul_parts[1][0]
                            if b_res[0] == 'dim':
                                # d0*s0 + d1
                                dim_vars = [d_var, b_res[1]]
                                sym_vars = [s_var] if s_kind == 'sym' else []
                                if s_kind == 'const':
                                    map_expr = f"d0*{s_var[1:]}+d1"  # constant inline
                                    sym_vars = []
                                else:
                                    map_expr = "d0*s0+d1"
                                return {'dim_vars': dim_vars, 'sym_vars': sym_vars,
                                        'map_expr': map_expr}

            # Case 2: simple add of two dims: d0 + d1
            lhs_res = resolve_operand(lhs)
            rhs_res = resolve_operand(rhs)
            if lhs_res and rhs_res:
                if lhs_res[0] == 'dim' and rhs_res[0] == 'dim':
                    return {'dim_vars': [lhs_res[1], rhs_res[1]], 'sym_vars': [],
                            'map_expr': "d0+d1"}

        # Case 3: mul(d, s) → d0*s0 (no add)
        if isinstance(inst, ArithmeticInst) and inst.opcode == 'mul':
            lhs_res = resolve_operand(inst.operand1)
            rhs_res = resolve_operand(inst.operand2)
            if lhs_res and rhs_res:
                parts = sorted([lhs_res, rhs_res], key=lambda x: x[0])
                if parts[0][0] == 'dim' and parts[1][0] in ('sym', 'const'):
                    if parts[1][0] == 'sym':
                        return {'dim_vars': [parts[0][1]], 'sym_vars': [parts[1][1]],
                                'map_expr': "d0*s0"}
                    else:
                        return {'dim_vars': [parts[0][1]], 'sym_vars': [],
                                'map_expr': f"d0*{parts[1][1][1:]}"}

        # Case 4: single dim (direct array access [i])
        res = resolve_operand(Register(name=reg_name))
        if res and res[0] == 'dim':
            return {'dim_vars': [res[1]], 'sym_vars': [], 'map_expr': "d0"}

        return None

    def _gen_call(self, inst: CallInst, ind: str) -> List[str]:
        """Generate MLIR for CallInst.

        Runtime functions (@get, @set, @alloc) are inlined as direct
        memory operations via LLVM dialect, making them visible to MLIR optimizers.
        """
        fname = inst.function if hasattr(inst, 'function') else str(getattr(inst, 'callee', 'unknown'))
        fname_clean = str(fname).lstrip('@')

        args = []
        if hasattr(inst, 'arguments') and inst.arguments:
            args = [self._val(a) for a in inst.arguments]

        # @get(ptr, idx) → memref.load if ptr is array (param or alloc'd),
        #                  else inttoptr fallback
        if fname_clean in ('get', 'get64'):
            dest = self._mangle(inst.dest.name) if inst.dest else self.new_temp()
            ptr_val = args[0]
            idx_val = args[1]
            
            # ── Try affine.load first ──
            affine_result = self._try_affine_access(inst, args, ind, is_store=False)
            if affine_result is not None:
                return affine_result
            
            # Check if ptr is an array via alias map (traces through load/store chains)
            ptr_raw = None
            if inst.arguments and isinstance(inst.arguments[0], Register):
                ptr_raw = inst.arguments[0].name
            
            memref_name = None
            if ptr_raw and hasattr(self, 'array_alias_map'):
                memref_name = self.array_alias_map.get(ptr_raw)
            
            if memref_name:
                # Use memref.load — analyzeable by affine optimizers
                idx_sc = self.new_temp()
                return [
                    f"{ind}{idx_sc} = arith.index_castui {idx_val} : i64 to index",
                    f"{ind}{dest} = memref.load {memref_name}[{idx_sc}] : memref<?xi64>",
                ]
            
            # Fallback: raw pointer via inttoptr
            byte_off = self.new_temp()
            full_addr = self.new_temp()
            elem_ptr = self.new_temp()
            return [
                f"{ind}{byte_off} = arith.muli {idx_val}, {self._const(8)} : i64",
                f"{ind}{full_addr} = arith.addi {ptr_val}, {byte_off} : i64",
                f"{ind}{elem_ptr} = llvm.inttoptr {full_addr} : i64 to !llvm.ptr",
                f"{ind}{dest} = llvm.load {elem_ptr} : !llvm.ptr -> i64",
            ]

        # @set(ptr, idx, val) → memref.store if ptr is array (param or alloc'd)
        elif fname_clean in ('set', 'set64'):
            ptr_val = args[0]
            idx_val = args[1]
            val = args[2]
            
            # ── Try affine.store first ──
            affine_result = self._try_affine_access(inst, args, ind, is_store=True)
            if affine_result is not None:
                return affine_result
            
            ptr_raw = None
            if inst.arguments and isinstance(inst.arguments[0], Register):
                ptr_raw = inst.arguments[0].name
            
            memref_name = None
            if ptr_raw and hasattr(self, 'array_alias_map'):
                memref_name = self.array_alias_map.get(ptr_raw)
            
            if memref_name:
                idx_sc = self.new_temp()
                return [
                    f"{ind}{idx_sc} = arith.index_castui {idx_val} : i64 to index",
                    f"{ind}memref.store {val}, {memref_name}[{idx_sc}] : memref<?xi64>",
                ]
            
            # Fallback: raw pointer
            byte_off = self.new_temp()
            full_addr = self.new_temp()
            elem_ptr = self.new_temp()
            return [
                f"{ind}{byte_off} = arith.muli {idx_val}, {self._const(8)} : i64",
                f"{ind}{full_addr} = arith.addi {ptr_val}, {byte_off} : i64",
                f"{ind}{elem_ptr} = llvm.inttoptr {full_addr} : i64 to !llvm.ptr",
                f"{ind}llvm.store {val}, {elem_ptr} : i64, !llvm.ptr",
            ]

        # @get8(ptr, idx) → load i8 from ptr + idx, zext to i64
        elif fname_clean == 'get8':
            dest = self._mangle(inst.dest.name) if inst.dest else self.new_temp()
            ptr_val = args[0]
            idx_val = args[1]
            full_addr = self.new_temp()
            elem_ptr = self.new_temp()
            raw = self.new_temp()
            return [
                f"{ind}{full_addr} = arith.addi {ptr_val}, {idx_val} : i64",
                f"{ind}{elem_ptr} = llvm.inttoptr {full_addr} : i64 to !llvm.ptr",
                f"{ind}{raw} = llvm.load {elem_ptr} : !llvm.ptr -> i8",
                f"{ind}{dest} = arith.extui {raw} : i8 to i64",
            ]

        # @set8(ptr, idx, val) → trunc to i8, store at ptr + idx
        elif fname_clean == 'set8':
            ptr_val = args[0]
            idx_val = args[1]
            val = args[2]
            full_addr = self.new_temp()
            elem_ptr = self.new_temp()
            trunc = self.new_temp()
            return [
                f"{ind}{full_addr} = arith.addi {ptr_val}, {idx_val} : i64",
                f"{ind}{elem_ptr} = llvm.inttoptr {full_addr} : i64 to !llvm.ptr",
                f"{ind}{trunc} = arith.trunci {val} : i64 to i8",
                f"{ind}llvm.store {trunc}, {elem_ptr} : i8, !llvm.ptr",
            ]

        # @alloc(n) → memref.alloc (returns memref<?xi64>)
        # This produces an analyzeable memref for affine.load/store
        elif fname_clean == 'alloc':
            dest = self._mangle(inst.dest.name) if inst.dest else self.new_temp()
            n_elems = args[0] if args else self._const(1)
            # memref.alloc expects index type
            n_idx = self.new_temp()
            # Track this variable as a memref and add to alias map
            if inst.dest:
                raw_name = getattr(inst.dest, 'name', None)
                if raw_name:
                    if not hasattr(self, 'memref_vars'):
                        self.memref_vars = set()
                    self.memref_vars.add(raw_name)
                    if not hasattr(self, 'array_alias_map'):
                        self.array_alias_map = {}
                    self.array_alias_map[raw_name] = dest
            return [
                f"{ind}{n_idx} = arith.index_castui {n_elems} : i64 to index",
                f"{ind}{dest} = memref.alloc({n_idx}) : memref<?xi64>",
            ]

        # Other calls: pass through as func.call
        # Array args traced through alias map get memref<?xi64> type
        else:
            dest = self._mangle(inst.dest.name) if inst.dest else self.new_temp()
            typed_args = []
            arg_types = []
            for arg_expr, arg_val in zip(inst.arguments, args):
                arg_raw = None
                if isinstance(arg_expr, Register):
                    arg_raw = arg_expr.name
                # Check if this arg traces to an array
                memref_name = None
                if arg_raw and hasattr(self, 'array_alias_map'):
                    memref_name = self.array_alias_map.get(arg_raw)
                if memref_name:
                    typed_args.append(memref_name)
                    arg_types.append("memref<?xi64>")
                else:
                    typed_args.append(arg_val)
                    arg_types.append("i64")
            args_s = ", ".join(typed_args)
            return [f"{ind}{dest} = func.call @{fname_clean}({args_s}) : ({', '.join(arg_types)}) -> i64"]


def generate_mlir(module: NIRModule) -> str:
    return MLIRGenerator().generate(module)
