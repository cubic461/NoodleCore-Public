# -*- coding: utf-8 -*-
#!/usr/bin/env python3
"""
NIR CLI - Command-line tool for NIR (Noodle Intermediate Representation)

Project: NoodleCore
Author: Michael van Erp
Created: 2026-02-19
Copyright: (c) 2026 Michael van Erp. All rights reserved.
"""
#!/usr/bin/env python3
"""
NIR CLI - Command-line tool for NIR (Noodle Intermediate Representation)

Commands:
    nir parse <file.nir>           Parse NIR file and show AST
    nir optimize <file.nir>        Optimize NIR file
    nir compile <file.nir> -o out  Compile NIR to LLVM IR
    nir run <file.nir>             Execute NIR file directly

Usage:
    python -m noodlecore.nir.cli parse file.nir
    python -m noodlecore.nir.cli optimize file.nir
    python -m noodlecore.nir.cli compile file.nir -o output.ll
    python -m noodlecore.nir.cli run file.nir [--debug]
"""

import argparse
import os
import sys
import json
import subprocess
import tempfile
import time
from pathlib import Path

# Ensure UTF-8 on Windows
if sys.platform == "win32":
    import io

    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8")
    sys.stderr = io.TextIOWrapper(sys.stderr.buffer, encoding="utf-8")


def _strip_memory_allocator_defs(source: str) -> str:
    """NOO-4133: verwijder fn alloc / fn free defs uit memory.nc-bron.

    Mirror van public_runner._strip_memory_allocator_defs: de allocator-defs
    (sig + body) verdwijnen; nc_to_c emitteert dan zijn normale extern-decls
    zodat alle noodle_alloc/noodle_free-calls in de single-TU aan het
    companion-regime binden (intern-pariteit: ndb_build_dylib.py compileert
    per-module TU's zonder include-resolve, memory.nc komt daar nooit in).
    """
    out: list = []
    lines = source.splitlines(keepends=True)
    i = 0
    while i < len(lines):
        stripped = lines[i].strip()
        if stripped.startswith("fn alloc(") or stripped.startswith("fn free("):
            # fn-sig + body overslaan tot sluitende brace op diepte 0
            depth = 0
            while i < len(lines):
                depth += lines[i].count("{") - lines[i].count("}")
                i += 1
                if depth <= 0:
                    break
            out.append("// NOO-4133: fn alloc/free def gestript (allocator "
                       "regime-conflict met C-companions, intern-pariteit)\n")
            continue
        out.append(lines[i])
        i += 1
    return "".join(out)


def _resolve_includes(source: str, file_path: Path, _seen: set | None = None) -> str:
    """Resolve NC include directives by inlining included files.

    include "other.nc" → contents of other.nc (recursively)
    include "../types.nc" → relative path resolution

    Prevents circular includes with a _seen set.
    """
    import re

    if _seen is None:
        _seen = set()

    base_dir = file_path.parent
    abs_file = str(file_path.resolve())
    if abs_file in _seen:
        return f"// already included: {abs_file} (deduplicated)"
    _seen.add(abs_file)

    # Match: include "path.nc" or include 'path.nc'
    pattern = re.compile(r'^[ \t]*include\s+"([^"]+)"', re.MULTILINE)
    pattern2 = re.compile(r"^[ \t]*include\s+'([^']+)'", re.MULTILINE)

    def _replace(match):
        inc_path = match.group(1)
        # Resolve relative to current file
        resolved = (base_dir / inc_path).resolve()
        if not resolved.exists():
            # Try with .nc extension
            if not inc_path.endswith('.nc'):
                resolved = (base_dir / (inc_path + '.nc')).resolve()
        if not resolved.exists():
            # Try NC stdlib directory
            stdlib_dirs = [
                Path(__file__).parent.parent / 'stdlib_nc',
                Path(__file__).parent.parent.parent / 'stdlib_nc',
                Path.home() / 'Noodle' / 'noodle-lang' / 'src' / 'stdlib_nc',
            ]
            for sd in stdlib_dirs:
                candidate = sd / inc_path
                if not candidate.exists() and not inc_path.endswith('.nc'):
                    candidate = sd / (inc_path + '.nc')
                if candidate.exists():
                    resolved = candidate.resolve()
                    break
        if not resolved.exists():
            print(f"[WARN] Include not found: {inc_path} (from {file_path.name})",
                  file=sys.stderr)
            return f"// include not found: {inc_path}"

        try:
            inc_source = resolved.read_text(encoding="utf-8")
            # Recursively resolve includes in the included file
            inc_source = _resolve_includes(inc_source, resolved, _seen)
            # NOO-4133 (30dec): memory.nc-allocator-defs strippen bij inlining
            # (regime-conflict met C-companions, intern-pariteit — zie
            # public_runner._strip_memory_allocator_defs voor het volledige
            # bewijs: single-TU static +32-header allocs vs stubs-sc-pool
            # frees -> free() op interior-pointer -> SIGABRT).
            if inc_path.endswith("memory.nc") or inc_path.endswith("memory"):
                inc_source = _strip_memory_allocator_defs(inc_source)
            return f"// === include: {inc_path} ===\n{inc_source}\n// === end include: {inc_path} ==="
        except Exception as e:
            print(f"[WARN] Error reading include {inc_path}: {e}", file=sys.stderr)
            return f"// include error: {inc_path}: {e}"

    source = pattern.sub(_replace, source)
    source = pattern2.sub(_replace, source)

    # Also resolve 'use' directives (same semantics as include)
    use_pattern = re.compile(r'^[ \t]*use\s+"([^"]+)"', re.MULTILINE)
    use_pattern2 = re.compile(r"^[ \t]*use\s+'([^']+)'", re.MULTILINE)
    source = use_pattern.sub(_replace, source)
    source = use_pattern2.sub(_replace, source)

    # internal-ref: __init__.nc-gestuurde her-export. Een `pub use naam` in een
    # ge-include-de module betekent: die crate-fn is ook voor gebruikerscode
    # aanroepbaar. Implementatie: herschrijf in de SAMENGESTELDE source de
    # regel naar `pub(crate) use naam` (marker-syntax) en documenteer hem in
    # de pub-use-regelmap die de converter via build_pub_use_map() leest.
    # De converter zet de her-export dan in _pub_use_reexports; de
    # call-check laat die naam vanuit main door.
    pub_use_re = re.compile(r'^([ \t]*)pub\s+use\s+([A-Za-z_][A-Za-z0-9_]*)\s*;?[ \t]*$',
                            re.MULTILINE)

    def _pub_use_repl(m):
        return f"{m.group(1)}pub(crate) use {m.group(2)}  // internal-ref re-export"

    source = pub_use_re.sub(_pub_use_repl, source)

    return source


def cmd_parse(args) -> int:
    """Parse NIR file and display AST."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.lexer import tokenize

    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1

    source = file_path.read_text(encoding="utf-8")

    try:
        # Tokenize
        if args.tokens:
            print("=== TOKENS ===")
            tokens = tokenize(source)
            for token in tokens:
                print(f"  {token}")
            print()

        # Parse
        print("=== AST ===")
        module = parse_nir(source)

        if args.json:
            # Convert to JSON-serializable format
            def module_to_dict(mod):
                return {
                    "type": "Module",
                    "functions": [
                        {
                            "name": func.name,
                            "params": [{"name": p[0], "type": str(p[1])} for p in func.params],
                            "return_type": str(func.return_type) if func.return_type else "void",
                            "blocks": [
                                {
                                    "label": block.label,
                                    "instructions": [str(inst) for inst in block.instructions],
                                }
                                for block in func.blocks
                            ],
                        }
                        for func in mod.functions
                    ],
                }

            print(json.dumps(module_to_dict(module), indent=2))
        else:
            # Human-readable output
            print(f"Module with {len(module.functions)} function(s)")
            print()
            for func in module.functions:
                print(f"Function: @{func.name}")
                print(f"  Parameters: {', '.join(f'{p[0]}: {p[1]}' for p in func.params)}")
                print(f"  Return: {func.return_type if func.return_type else 'void'}")
                print(f"  Blocks: {len(func.blocks)}")
                for block in func.blocks:
                    print(f"    {block.label}:")
                    for inst in block.instructions:
                        print(f"      {inst}")
                print()

        return 0

    except Exception as e:
        print(f"[ERROR] Parse error: {e}", file=sys.stderr)
        if args.verbose:
            import traceback

            traceback.print_exc()
        return 1


def cmd_optimize(args) -> int:
    """Optimize NIR file and display result."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.optimizer import optimize_module
    from noodlecore.nir.adapter import adapt_module

    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1

    source = file_path.read_text(encoding="utf-8")

    try:
        # Parse source
        parser_module = parse_nir(source)

        # Adapt to optimizer AST
        ast_module = adapt_module(parser_module)

        # Optimize
        level = args.level
        optimized_module, stats = optimize_module(ast_module, level=level)

        # Display stats
        print(f"=== Optimization Stats (Level {level}) ===")
        print(f"  Instructions removed:    {stats.instructions_removed}")
        print(f"  Instructions simplified: {stats.instructions_simplified}")
        print(f"  Constants folded:        {stats.constants_folded}")
        print(f"  Dead code removed:       {stats.dead_code_removed}")
        print(f"  CSE eliminated:          {stats.cse_eliminated}")
        print()

        # Generate output
        if args.output:
            # Generate NIR from optimized module
            # Note: optimized module uses ast.Function, need to convert back
            output_source = generate_optimized_nir(optimized_module)
            output_path = Path(args.output)
            output_path.write_text(output_source, encoding="utf-8")
            print(f"[OK] Optimized NIR written to: {output_path}")
        else:
            # Print to stdout
            print("=== Optimized NIR ===")
            output_source = generate_optimized_nir(optimized_module)
            print(output_source)

        return 0

    except Exception as e:
        print(f"[ERROR] Optimization error: {e}", file=sys.stderr)
        if args.verbose:
            import traceback

            traceback.print_exc()
        return 1


def generate_optimized_nir(module) -> str:
    """Generate NIR source from optimized AST module."""
    lines = []

    for func in module.functions:
        # Function signature
        params_str = ", ".join(
            f"{param.name}: {format_type(param.type)}" for param in func.parameters
        )
        ret_str = f" -> {format_type(func.return_type)}" if func.return_type else ""
        lines.append(f"define @{func.name}({params_str}){ret_str} {{")

        # Basic blocks
        for block in func.blocks:
            lines.append(f"  {block.label}:")
            for inst in block.instructions:
                lines.append(f"    {format_instruction(inst)}")

        lines.append("}")
        lines.append("")

    return "\n".join(lines)


def format_type(t) -> str:
    """Format a type for NIR output."""
    if t is None:
        return "void"
    return str(t)


def format_instruction(inst) -> str:
    """Format an instruction for NIR output."""
    # Handle different instruction types
    inst_type = type(inst).__name__

    if inst_type == "ArithmeticInst":
        return f"{inst.result} = {inst.opcode} {inst.operand1}, {inst.operand2}"
    elif inst_type == "LoadInst":
        return f"{inst.result} = load {inst.type}, {inst.pointer}"
    elif inst_type == "StoreInst":
        return f"store {inst.value}, {inst.pointer}"
    elif inst_type == "AllocInst":
        return f"{inst.result} = alloc {inst.allocated_type}"
    elif inst_type == "ReturnInst":
        return f"ret {inst.value}" if inst.value else "ret"
    elif inst_type == "BranchInst":
        return f"br {inst.target}"
    elif inst_type == "ConditionalBranchInst":
        return f"br {inst.condition}, {inst.true_target}, {inst.false_target}"
    elif inst_type == "CallInst":
        args = ", ".join(str(a) for a in inst.arguments)
        ret = f"{inst.result} = " if inst.result else ""
        return f"{ret}call @{inst.function_name}({args})"
    elif inst_type == "ICmpInst":
        return f"{inst.result} = icmp {inst.predicate} {inst.operand1}, {inst.operand2}"
    elif inst_type == "TensorNewInst":
        return f"{inst.result} = tensor.new {inst.tensor_type}"
    elif inst_type == "TensorMatmulInst":
        return f"{inst.result} = tensor.matmul {inst.left}, {inst.right}"
    elif inst_type == "TensorReluInst":
        return f"{inst.result} = tensor.relu {inst.input}"
    elif inst_type == "AttentionScaledDotInst":
        return f"{inst.result} = attn.scaled_dot {inst.query}, {inst.key}, {inst.value}"
    elif inst_type == "ActivationInst":
        return f"{inst.result} = act.{inst.activation_type} {inst.input}"
    else:
        return str(inst)


def cmd_compile(args) -> int:
    """Compile NIR file to LLVM IR."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.llvm_generator import generate_llvm_ir
    from noodlecore.nir.adapter import adapt_module
    from noodlecore.nir.optimizer import optimize_module

    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1

    source = file_path.read_text(encoding="utf-8")

    try:
        # Parse source
        parser_module = parse_nir(source)

        # Adapt to optimizer AST
        ast_module = adapt_module(parser_module)

        # Optimize if requested
        if args.optimize and args.opt_level > 0:
            print(f"[INFO] Optimizing at level {args.opt_level}...", file=sys.stderr)
            ast_module, stats = optimize_module(ast_module, level=args.opt_level)
            if stats.instructions_removed > 0 or stats.constants_folded > 0:
                print(
                    f"[INFO] Optimizations applied: {stats.instructions_removed} removed, "
                    f"{stats.constants_folded} folded",
                    file=sys.stderr,
                )

        # Generate LLVM IR
        llvm_ir = generate_llvm_ir(ast_module)

        # Apply inline caching and block layout optimizations (internal-ref)
        if getattr(args, 'inline_cache', True) and not getattr(args, 'no_inline_cache', False):
            from noodlecore.nir.inline_cache_optimizer import optimize_llvm_ir
            llvm_ir, ic_summary = optimize_llvm_ir(llvm_ir)
            if args.verbose:
                print(f"[INFO] Inline cache optimization: {ic_summary}", file=sys.stderr)

        # Write output
        if args.output:
            output_path = Path(args.output)
            output_path.write_text(llvm_ir, encoding="utf-8")
            print(f"[OK] LLVM IR written to: {output_path}")
        else:
            print(llvm_ir)

        return 0

    except Exception as e:
        print(f"[ERROR] Compilation error: {e}", file=sys.stderr)
        if args.verbose:
            import traceback

            traceback.print_exc()
        return 1


def cmd_nc_compile(args) -> int:
    """Compile .nc file to LLVM IR via NIR."""
    from noodlecore.nir.nc_to_nir import NCToNIRConverter
    from noodlecore.nir.llvm_generator import generate_llvm_ir
    
    # Try to import .nc parser
    try:
        from noodle_lang.parser_new import parse_source_new as parse_nc
    except ImportError as e:
        print(f"[ERROR] .nc parser not available: {e}", file=sys.stderr)
        print("[HINT] Ensure noodle_lang module is in PYTHONPATH", file=sys.stderr)
        return 1
    
    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1
    
    if not file_path.suffix == '.nc':
        print(f"[WARNING] File does not have .nc extension: {file_path}", file=sys.stderr)
    
    if args.verbose:
        print(f"[INFO] Parsing {file_path}...")
    
    try:
        source = file_path.read_text(encoding="utf-8")
        
        # Preprocess: resolve include directives
        source = _resolve_includes(source, file_path)
        
        # Parse .nc to AST
        # internal-ref: filename meegeven zodat semantic errors (bv. undeclared
        # identifier) de echte bestandsnaam tonen i.p.v. '<source>'.
        nc_ast = parse_nc(source, str(file_path))
        
        if args.verbose:
            print(f"[INFO] Converting to NIR...")
        
        # Convert .nc AST to NIR
        converter = NCToNIRConverter()
        # internal-ref fase-2: regel->bestand-map voor de priv-veld-check (werkt
        # op de gepreprocesde source; zonder includes is de check een no-op).
        converter.build_line_file_map(source, str(file_path))
        nir_module = converter.convert(nc_ast)
        
        # NIR optimization (SIMD/vectorisatie pipeline)
        opt_level = getattr(args, 'opt_level', 2)
        if opt_level > 0:
            from noodlecore.nir.optimizer import optimize_module
            nir_module, opt_stats = optimize_module(nir_module, level=opt_level)
            if args.verbose and (opt_stats.instructions_removed > 0 or 
                                 opt_stats.loops_vectorized > 0):
                print(f"[INFO] NIR optimized (level {opt_level})")
                if opt_stats.loops_vectorized > 0:
                    print(f"       SIMD: {opt_stats.loops_vectorized} loops vectorized")
        
        # Skip adapter - nc_to_nir already produces ast.py types
        # Generate LLVM IR directly
        if args.verbose:
            print(f"[INFO] Generating LLVM IR...")
        
        llvm_ir = generate_llvm_ir(nir_module)
        
        # Apply inline caching and block layout optimizations (internal-ref)
        if getattr(args, 'inline_cache', False) and not getattr(args, 'no_inline_cache', False):
            from noodlecore.nir.inline_cache_optimizer import optimize_llvm_ir
            llvm_ir, ic_summary = optimize_llvm_ir(llvm_ir)
            if args.verbose:
                print(f"[INFO] Inline cache optimization: {ic_summary}")
        
        # Output
        if args.output:
            output_path = Path(args.output)
            output_path.write_text(llvm_ir, encoding="utf-8")
            print(f"[OK] LLVM IR written to: {output_path}")
        else:
            print(llvm_ir)
        
        # TICKET-252: Auto-optimize with mem2reg for performance
        if args.output and args.optimize:
            import subprocess
            output_path = Path(args.output)
            opt_output = output_path.with_suffix('.opt.ll')
            try:
                result = subprocess.run(
                    ['opt', '-passes=mem2reg', str(output_path), '-S', '-o', str(opt_output)],
                    capture_output=True,
                    timeout=30
                )
                if result.returncode == 0:
                    # Replace original with optimized version
                    opt_output.replace(output_path)
                    print(f"[OK] LLVM IR optimized with mem2reg (9x faster)")
            except FileNotFoundError:
                print(f"[WARN] 'opt' not found - install LLVM tools for optimization", file=sys.stderr)
            except Exception as e:
                print(f"[WARN] Optimization failed: {e}", file=sys.stderr)
        
        return 0
        
    except Exception as e:
        print(f"[ERROR] Compilation error: {e}", file=sys.stderr)
        return 1


def _get_nc_link_flags() -> list:
    """Read nc_link_config.toml and return clang link flags for available libraries.
    
    Automatically detects which external libraries are installed and returns
    the appropriate -I, -L, -l, and -rpath flags. This makes NC programs
    compile without manual library management.
    """
    import os
    config_path = Path(__file__).parent.parent / 'runtime' / 'nc_link_config.toml'
    if not config_path.exists():
        return []
    
    flags = []
    seen_rpaths = set()
    
    # Parse TOML (Python 3.11+ has tomllib, fallback to manual parse)
    try:
        try:
            import tomllib
            with open(config_path, 'rb') as f:
                config = tomllib.load(f)
        except ImportError:
            # Python 3.9 fallback: simple manual parser
            config = {'libraries': []}
            current = None
            for line in config_path.read_text().splitlines():
                line = line.strip()
                if line == '[[libraries]]':
                    current = {}
                    config['libraries'].append(current)
                elif '=' in line and current is not None:
                    key, _, val = line.partition('=')
                    key = key.strip()
                    val = val.strip().strip('"')
                    if key in ('name', 'detect_path', 'rpath'):
                        current[key] = val
        
        for lib in config.get('libraries', []):
            detect = lib.get('detect_path', '')
            if detect and os.path.exists(detect):
                # Library is available — add its flags
                if 'rpath' in lib and lib['rpath'] not in seen_rpaths:
                    flags.extend(['-Wl,-rpath,' + lib['rpath']])
                    seen_rpaths.add(lib['rpath'])
                # Parse include and link flags from TOML arrays
                for key in ('include_flags', 'link_flags'):
                    if key in lib:
                        val = lib[key]
                        if isinstance(val, str):
                            # Manual parser produced a string — split it
                            val = [v.strip().strip('"') for v in val.strip('[]').split(',') if v.strip()]
                        flags.extend(val)
    except Exception:
        pass  # Silent failure — just don't add flags
    
    # Always add standard system libs
    flags.extend(['-lm', '-lpthread'])
    
    return flags


def _module_uses_mgpu(nir_module) -> bool:
    """internal-ref: detecteert nc_mgpu_* aanroepen in de NIR-module.

    Scant CallInst-targets op de nc_mgpu_ prefix (bridge-ABI:
    nc_mgpu_ndev/_dev_name/_run_vscale/_run_gemm/...). Net als de
    nc_hal_*-externs zijn dit CallInst->GlobalSymbol verwijzingen
    naar niet-lokaal gedefinieerde functies.
    """
    try:
        from noodlecore.nir.ast import CallInst, GlobalSymbol, Register
    except ImportError:
        return False
    for func in nir_module.functions:
        for block in func.blocks:
            for inst in block.instructions:
                if isinstance(inst, CallInst):
                    fn = inst.function
                    nm = None
                    if isinstance(fn, GlobalSymbol):
                        nm = fn.name
                    elif isinstance(fn, Register):
                        nm = fn.name
                    if nm and nm.startswith('nc_mgpu_'):
                        return True
    return False


def _build_mgpu_backends(output_path: Path, cc: str, verbose: bool) -> bool:
    """internal-ref: bouwt libncu_hal/libnvk_hal naast de output-exe.

    De dispatcher (in de exe gelinkt) dlopen't de backends via
    env-override, OS-zoekpad of dladdr-dir (internal-ref). Door ze naast
    de exe te zetten vindt de bridge ze via _NSGetExecutablePath
    (macOS) of dladdr (Linux) — geen env-vars nodig.

    -D symbool-renames i.p.v. objcopy (Mach-O-les, internal-ref):
    gelijk aan build_multi_gpu.sh. Reuse: als de .so's al naast een
    recente exe liggen (zelfde runtime-bron, nieuwere mtime), skip.
    """
    import subprocess as _sp
    rt = Path(__file__).parent.parent / 'runtime'
    out_dir = output_path.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    # Leaf-naam moet exact matchen met hal_multi_gpu.c open_backend():
    # niet-Windows = libncu_hal.so (ook op macOS — dlopen maalt niet om
    # de extensie, Mach-O herkent het bestand), Windows = .dll.
    cc_base = os.path.basename(cc).lower()
    targets_win = ('mingw' in cc_base or 'windows' in cc_base
                   or sys.platform.startswith('win'))
    ext = '.dll' if targets_win else '.so'

    def hal_syms(src: Path):
        import re as _re
        txt = src.read_text(encoding='utf-8', errors='replace')
        return sorted(set(_re.findall(
            r'^(?:int64_t|void\*|void|const char\*|int) '
            r'(nc_hal_[a-z0-9_]+)\(', txt, _re.M)))

    cu_src, vk_src = rt / 'hal_cuda_runtime.c', rt / 'hal_vulkan_runtime.c'
    if not cu_src.exists() or not vk_src.exists():
        print("[WARN] internal-ref: hal_cuda/vulkan_runtime.c ontbreken — "
              "multi-GPU backends niet gebouwd", file=sys.stderr)
        return False

    ldl = [] if targets_win else ['-ldl']
    jobs = []
    for src, prefix, leaf in ((cu_src, 'ncu_', 'libncu_hal'),
                              (vk_src, 'nvk_', 'libnvk_hal')):
        out_so = out_dir / (leaf + ext)
        # Reuse: bestaande .so nieuwer dan de bron -> skip (idempotent)
        if out_so.exists() and out_so.stat().st_mtime >= src.stat().st_mtime:
            continue
        syms = hal_syms(src)
        if not syms:
            print(f"[WARN] internal-ref: geen nc_hal_* symbolen in "
                  f"{src.name}", file=sys.stderr)
            return False
        defs = [f'-D{s}={prefix}{s}' for s in syms]
        jobs.append((src, out_so, defs))

    for src, out_so, defs in jobs:
        cmd = [cc, '-O2', '-fPIC', '-Wall', '-Wno-unused-parameter',
               *defs, str(src), '-shared', '-o', str(out_so),
               '-lpthread', *ldl]
        r = _sp.run(cmd, capture_output=True, text=True, timeout=300)
        if r.returncode != 0:
            print(f"[ERROR] internal-ref: backend-build {out_so.name} faalde:"
                  f"\n{r.stderr[:400]}", file=sys.stderr)
            return False
        # internal-ref-les: harde verify dat de renames écht geëxporteerd
        # worden (stille objcopy-no-op klasse defect vangen).
        chk = _sp.run(['nm', '-g', str(out_so)], capture_output=True,
                      text=True, timeout=60)
        want = {d.split('=')[1] for d in defs}
        have = set()
        for ln in (chk.stdout or '').splitlines():
            toks = ln.split()
            if toks:
                have.add(toks[-1].lstrip('_'))
        missing = want - have
        if missing:
            print(f"[ERROR] internal-ref: {out_so.name} mist gerenamede "
                  f"symbolen: {sorted(missing)[:4]}", file=sys.stderr)
            return False
        if verbose:
            print(f"[INFO] internal-ref: backend {out_so.name} gebouwd "
                  f"({len(want)} symbolen)")
    return True


def _link_mgpu(clang_args: list, cc: str, verbose: bool,
               targets_win: bool = False) -> bool:
    """internal-ref: link bridge + dispatcher in de exe (C-ABI int64)."""
    rt = Path(__file__).parent.parent / 'runtime'
    bridge, disp = rt / 'hal_mgpu_bridge.c', rt / 'hal_multi_gpu.c'
    if not bridge.exists() or not disp.exists():
        print("[WARN] internal-ref: hal_mgpu_bridge.c/hal_multi_gpu.c "
              "ontbreken — nc_mgpu_* linkt niet", file=sys.stderr)
        return False
    ldl = [] if targets_win else ['-ldl']
    clang_args.extend([str(bridge), str(disp), '-lpthread', *ldl,
                       '-I' + str(rt)])
    if verbose:
        print("[INFO] internal-ref: linking hal_mgpu_bridge.c + "
              "hal_multi_gpu.c (multi-GPU dispatcher)")
    return True


# internal-ref link-stap 2b: cross-module NDB-externs (.nc-definitie-modules)
# ---------------------------------------------------------------
# De executor (in de include-IR van user-code) declareert ~93 functies als
# extern (ndb_sec_*, ndbps_*, ndb_autoix_*, ndb_jit_autotune_*, ndb_persist_*,
# ndbv2_*, ndb579_*, ndb_cdc_*, ndbc_*). Definities wonen in aparte .nc-modules
# die de include-resolutie NIET binnenhaalt; de volledige dylib-build linkt ze
# allemaal mee (ndb_build_dylib.py), de standalone native-build deed dat niet.
# Bewijs 18okt (run-scratch/noo1259_step2): inc-IR + deze 10 modules + C-helpers
# + shim => LINK_RC=0, probe RUN_RC=0 'connect ok' (NDB_WARMUP_OFF=1).
# Patroon = dylib-pariteit: gedeelde StructRegistry (2-pass), CCodeGenerator
# export pub fns, static-flip op _g_/g_ globals (dylib-build doet hetzelfde,
# scripts/ndb_build_dylib.py internal-ref static-flip) tegen dup-symbolen.
_NDB_MODULE_NAMES = [
    'noodledb_security', 'noodledb_packed_store', 'noodledb_jit',
    'noodledb_autoix', 'noodledb_sql_persist', 'noodledb_v2store',
    'noodledb_hnsw', 'noodledb_cdc', 'noodledb_compression',
    'noodledb_compression_t2',
    # internal-ref: policy-gate + ledger werden niet meegecompileerd, zodat
    # _ndb1296_gate_sql/_ndb_ledger_* undefined bleven en runtime tegen
    # de STALE libnoodledb_noo38.dylib (install-name /tmp/...) resolveten
    # -> gemengde engine-domeinen -> free()-SEGV in ndb_warmup_churn.
    'noodledb_policy', 'noodledb_ledger',
    # internal-ref (20okt): internal-ref voegde noodledb_adaptive_loop.nc toe
    # (ndbal_* gate/stats) maar alléén aan de dylib-build; de executor
    # extern-referenced ndbal_get_mode/heat_score/log_at/stats -> undefined
    # op de standalone exe-link (exec7_fix build 20okt). Zelfde set houdt
    # beide link-routes synchroon. De loop-module dependeert op
    # noodledb_adaptive.nc (ndbas_* access/score, internal-ref heat-koppeling)
    # -> die module moet mee (2e link-fout zelfde build).
    'noodledb_adaptive_loop',
    'noodledb_adaptive',
    # internal-ref (15nov): executor/sql/query_builder ontbraken -> undefined
    # _ndb_exec_*/_ndb_drop_table/_ndb_execute_ast/_npl_run_gate op de
    # standalone exe-link (api-include trekt executor-chain externs in het
    # IR). Zelfde klasse als internal-ref: lijst synchroon houden met de
    # dylib-build (die deze modules wél linkt, ndb_build_dylib.py 128-137).
    # internal-ref (15nov): volledige dylib-pariteitsset (ndb_build_dylib.py),
    # minus test-modules, minus de include-chain-modules (sql/executor/
    # parser/wal/sysstate/api/core komen al in het user-IR terecht via
    # include "noodledb_sql_api.nc" — apart compilen gaf 210 duplicate-
    # symbolen, build8-bewijs). Alleen extern-definitie-modules die NIET
    # via include binnenkomen, plus executor-afhankelijke hulpmodules.
    'noodledb_query_builder',
    'noodledb_sysstate2',
    # internal-ref (15nov, b16): noodledb_compliance + sysstate zitten in de
    # include-chain van drivers (api→sysstate→compliance) — apart compilen
    # geeft c_*/ss_*-dups. Alleen meelinken als NIET ge-include.
    'noodledb_hybrid',
    'noodledb_fts',
    'noodledb_replication',
    'noodledb_sharding',
    'noodledb_raft',
    'noodledb_raft_net',
    'noodledb_raft_lan',
    'noodledb_repl_net',
    'noodledb_partition_loop',
    'noodledb_planner_adaptive',
    'noodledb_jit_race',
    'noodledb_graph',
]


def _ndb_repo_root(stdlib_dir: Path) -> Path:
    """Repo-root uit de stdlib-locatie (hoofdrepo én publieke layout)."""
    p = stdlib_dir.parent          # .../src
    if p.name == 'src':
        if p.parent.name == 'noodle-lang':   # hoofdrepo: <root>/noodle-lang/src
            return p.parent.parent
        return p.parent                       # publiek: <root>/src
    return stdlib_dir.parents[2]


def _ndb_build_module_objs(stdlib_dir: Path, repo_root: Path,
                           cc: str, verbose: bool = False) -> list:
    """Compileer de NDB cross-module .nc-definities naar .o (met cache).

    Cache-key = inhoud van de .nc + generator-bron, zodat herhaalde
    native-builds de module-objecten niet steeds hercompilen.
    Returnt lijst .o-paden (kan leeg zijn bij afwezige modules).
    """
    import hashlib
    import subprocess as _sp

    cache_dir = repo_root / 'build' / 'ndb_mod_cache'
    cache_dir.mkdir(parents=True, exist_ok=True)

    # Cache-key over alle module-bronnen + de twee generator-bestanden
    h = hashlib.sha256()
    src_paths = []
    for name in _NDB_MODULE_NAMES:
        p = stdlib_dir / f'{name}.nc'
        if p.exists():
            src_paths.append((name, p))
            h.update(name.encode())
            h.update(p.read_bytes())
    for gen in ('nc_to_c.py', 'nc_to_nir.py', 'types.py'):
        gp = Path(__file__).resolve().parent / gen
        if gp.exists():
            h.update(gp.read_bytes())
    key = h.hexdigest()[:16]

    done_marker = cache_dir / f'.done_{key}'
    if done_marker.exists():
        objs = [cache_dir / f'{n}.o' for n, _ in src_paths]
        if all(o.exists() for o in objs):
            if verbose:
                print(f"[INFO] NDB modules: cache-hit {key} "
                      f"({len(objs)} .o's)")
            return [str(o) for o in objs]

    # Lazy imports: converter-stack alleen laden bij NDB-gebruik
    from noodlecore.nir.types import StructRegistry
    from noodlecore.nir.nc_to_nir import NCToNIRConverter
    from noodlecore.nir.nc_to_c import CCodeGenerator
    from noodle_lang.parser_new import parse_source_new

    shared_registry = StructRegistry()
    shared_struct_types = {}
    parsed = {}
    # Pass 1: parsen + structs pre-registreren (dylib-pariteit)
    for name, p in src_paths:
        cu = parse_source_new(p.read_text(), str(p))
        parsed[name] = cu
        for st in cu.statements:
            t = getattr(st, 'node_type', None) or type(st).__name__
            is_extern = 'EXTERN_STRUCT' in t.upper()
            is_struct = (('STRUCT_DEFINITION' in str(type(st)).upper())
                         or (hasattr(st, 'name') and hasattr(st, 'fields')
                             and not hasattr(st, 'parameters')))
            if is_struct and not is_extern:
                shared_registry.register_from_ast(st)

    # v2store-C includeert noodledb_runtime.h -> -I v2-dir (internal-ref).
    # Zoekvolgorde: hoofdrepo-layout (repo/noodle-core/src/noodledb_v2),
    # dan sibling-checkout (repo-naast elkaar op dezelfde machine, zoals
    # de 18okt-probe deed), dan binnen de repo zelf (publieke sync later).
    v2_dir = None
    for _cand in (repo_root / 'noodle-core' / 'src' / 'noodledb_v2',
                  repo_root.parent / 'noodle-core' / 'src' / 'noodledb_v2',
                  repo_root / 'src' / 'noodledb_v2'):
        if (_cand / 'noodledb_runtime.h').exists():
            v2_dir = _cand
            break

    objs = []
    for name, p in src_paths:
        conv = NCToNIRConverter(shared_struct_registry=shared_registry,
                                shared_struct_types=shared_struct_types)
        nir = conv.convert(parsed[name])
        gen = (CCodeGenerator(use_noodledb=True)
               if name == 'noodledb_v2store' else CCodeGenerator())
        c_code = gen.generate(nir, export_all=False)
        # static-flip: globale _g_/g_ constants static maken tegen
        # dup-symbolen bij het linken van meerdere NC-modules
        # (pariteit met scripts/ndb_build_dylib.py).
        c_code = c_code.replace('\nint64_t _g_', '\nstatic int64_t _g_')
        c_code = c_code.replace('\nint64_t g_', '\nstatic int64_t g_')
        o_path = cache_dir / f'{name}.o'
        with tempfile.NamedTemporaryFile(mode='w', suffix='.c',
                                         delete=False) as tf:
            tf.write(c_code)
            c_path = Path(tf.name)
        extra_inc = ['-I', str(v2_dir)] if (name == 'noodledb_v2store'
                                            and v2_dir is not None) else []
        r = _sp.run([cc, '-c', str(c_path), '-o', str(o_path), '-w',
                     '-Wno-error=int-conversion', '-std=gnu11', '-fcommon',
                     '-fwrapv'] + extra_inc,
                    capture_output=True, text=True)
        c_path.unlink(missing_ok=True)
        if r.returncode != 0:
            if verbose:
                print(f"[WARN] NDB module {name}: compile-fout "
                      f"({r.stderr[-200:]})")
            return []
        objs.append(str(o_path))
        if verbose:
            print(f"[INFO] NDB module gecompileerd: {name}.o")

    done_marker.write_text(key)
    return objs


def _ndb_ir_needs_modules(llvm_ir: str) -> bool:
    """Detecteer of de IR cross-module NDB-externs bevat.

    Bewezen prefixen (missing-lijst 18okt, 93 symbolen): ndb_sec_*, ndbps_*,
    ndb_autoix_*, ndb_jit_autotune_*, ndb_persist_*, ndbv2_*, ndb579_*,
    ndb_cdc_*, ndbc_*. Een 'declare' zonder 'define' = extern uit een
    definitie-module die we moeten meelinken.
    """
    import re as _re
    declared = set(_re.findall(r'declare[^@]*@([A-Za-z0-9_]+)', llvm_ir))
    defined = set(_re.findall(r'define[^@]*@([A-Za-z0-9_]+)', llvm_ir))
    missing = declared - defined
    prefixes = ('ndb_sec_', 'ndbps', 'ndb_autoix_', 'ndb_jit_autotune_',
                'ndb_persist_', 'ndbv2_', 'ndb579_', 'ndb_cdc_', 'ndbc_')
    return any(m.startswith(prefixes) for m in missing)


def cmd_native_build(args) -> int:
    """
    Build native executable from .nc file with optional LTO.
    
    TICKET-248: Enable LTO (Link-Time Optimization)
    
    Pipeline:
        .nc → NIR → LLVM IR → native binary
    
    Usage:
        python -m noodlecore.nir.cli native-build file.nc -o output.exe
        python -m noodlecore.nir.cli native-build file.nc -o output.exe --lto
    """
    import subprocess
    import tempfile
    
    # internal-ref: c_code init voor beide routes (LLVM-route genereert geen
    # c_code; http-link-detectie checkt er veilig op)
    c_code = ''

    # BENCH-FIX: -flto breaks alloc() pointer arithmetic at -O0 on macOS clang.
    # Only enable LTO when explicitly requested via --lto flag.
    lto_flag = getattr(args, 'lto', False)
    
    # internal-ref: --omp = OpenMP parallel for op de C-backend. Impliceert
    # --backend c (de OMP-emitter zit in nc_to_c.py). Combineerbaar met
    # --hal: dan stuurt de HAL-scheduler alles toch al naar cpu-c.
    omp_mode = bool(getattr(args, 'omp', False)) and \
        not getattr(args, 'hal', False) and not getattr(args, 'hal_chain', False)
    if omp_mode and getattr(args, 'backend', 'adaptive') != 'c':
        if getattr(args, 'backend', 'adaptive') != 'adaptive':
            print("[WARN] --omp met expliciete --backend != c genegeerd",
                  file=sys.stderr)
        args.backend = 'c'
    
    from noodlecore.nir.nc_to_nir import NCToNIRConverter
    from noodlecore.nir.llvm_generator import generate_llvm_ir
    
    # Try to import .nc parser
    try:
        from noodle_lang.parser_new import parse_source_new as parse_nc
    except ImportError as e:
        print(f"[ERROR] .nc parser not available: {e}", file=sys.stderr)
        return 1
    
    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1
    
    # Determine output path
    if args.output:
        output_path = Path(args.output)
    else:
        output_path = file_path.with_suffix('.exe')
    
    try:
        source = file_path.read_text(encoding="utf-8")
        
        # Preprocess: resolve include directives
        source = _resolve_includes(source, file_path)
        
        if args.verbose:
            print(f"[INFO] Parsing {file_path}...")
        
        # Parse .nc to AST
        # internal-ref: filename meegeven zodat semantic errors (bv. undeclared
        # identifier) de echte bestandsnaam tonen i.p.v. '<source>'.
        nc_ast = parse_nc(source, str(file_path))
        
        if args.verbose:
            print(f"[INFO] Converting to NIR...")
        
        # Convert .nc AST to NIR
        converter = NCToNIRConverter()
        # internal-ref fase-2: regel->bestand-map voor de priv-veld-check (werkt
        # op de gepreprocesde source; zonder includes is de check een no-op).
        converter.build_line_file_map(source, str(file_path))
        nir_module = converter.convert(nc_ast)
        
        # === NIR OPTIMIZATION (Fase 1: SIMD/vectorisatie pipeline) ===
        # Pas NIR optimalisatie toe vóór backend code generatie.
        # Dit omvat: constant folding, DCE, CSE.
        # SIMD auto-vectorisatie is alleen actief voor LLVM backend.
        opt_level = getattr(args, 'opt_level', 2)
        # internal-ref fase 4: --hal-chain impliceert --hal. MOET vóór de
        # hal_mode-beslissing hieronder: anders draait de NIR-optimizer
        # (CSE/constant-folding) die de loop-structuren herschrijft
        # waardoor MSL-translatie (en dus pin-policy) stil degradeert.
        if getattr(args, 'hal_chain', False):
            args.hal = True
        # internal-ref fase 2 (17 aug): in HAL-mode (backend=adaptive) NIET
        # optimaliseren vóór scheduling. CSE/constant-folding herschrijft
        # loops (GEP-index != gid, mov-copies) waardoor
        # NIRToMSLConverter de kernels niet meer herkent -> gpu-metal
        # degradeerde STIL naar cpu-llvm/cpu-c. De optimizer draait
        # per-backend-subset in de mixed/legacy pipeline hieronder.
        hal_mode = getattr(args, 'hal', False) and \
            getattr(args, 'backend', 'adaptive') == 'adaptive'
        if opt_level > 0 and not hal_mode:
            from noodlecore.nir.optimizer import optimize_module, NIROptimizer
            opt = NIROptimizer()
            # C backend: clang -O3 doet eigen vectorisatie, NIR SIMD pass
            # zou SIMD instructies genereren die nc_to_c niet kan vertalen.
            # Algemene optimalisaties (CF/DCE/CSE) zijn veilig voor alle backends.
            # internal-ref (klasse A): AutoVectorizerPass genereert structureel
            # kapotte NIR (19/19 .vector-emissies clang-invalid, 0 valide:
            # weggegooide loop-headers, <8 x float> op int-loops, None-
            # operanden). SIMD-pass default UIT voor alle backends; klasse
            # blijft bestaan (GPU/NBC-paden genereren zelf SIMD-NIR).
            use_simd = False
            opt.add_default_passes(enable_simd=use_simd)
            nir_module, opt_stats = opt.optimize(nir_module)
            if args.verbose and (opt_stats.instructions_removed > 0 or 
                                 opt_stats.loops_vectorized > 0):
                print(f"[INFO] NIR optimized (level {opt_level}):")
                print(f"       Instructions removed: {opt_stats.instructions_removed}")
                print(f"       Constants folded: {opt_stats.constants_folded}")
                print(f"       DCE: {opt_stats.dead_code_removed}")
                print(f"       CSE: {opt_stats.cse_eliminated}")
                if opt_stats.loops_analyzed > 0:
                    print(f"       SIMD loops analyzed: {opt_stats.loops_analyzed}")
                    print(f"       SIMD loops vectorized: {opt_stats.loops_vectorized}")
                    print(f"       SIMD instructions generated: {opt_stats.simd_instructions_generated}")
                    if opt_stats.estimated_speedup > 1.0:
                        print(f"       Estimated speedup: {opt_stats.estimated_speedup}x")
        
        # === ADAPTIVE BACKEND SELECTION ===
        from noodlecore.nir.backend_selector import (
            select_backends, get_module_backend, Backend
        )
        from noodlecore.nir.ast import NIRModule
        
        backend_choice = getattr(args, 'backend', 'adaptive')
        profiles = select_backends(nir_module)
        
        # === HAL MODE (internal-ref): hardware-bewuste backend-keuze ===
        # Detecteert echte hardware (CPU caps + GPU's) en laat de
        # HALScheduler de per-functie keuze herberekenen. Legacy
        # Backend enum blijft leidend voor de build-pipeline zelf.
        gpu_names = []  # internal-ref fase 2: gpu-metal functies (voor wrappers)
        # internal-ref: platform-GPU-backend overal beschikbaar (ook zonder
        # --hal; de LLVM-fallback-link gebruikt hem voor hal-runtimes).
        _gpu_be_name = None
        if getattr(args, 'hal', False):
            from noodlecore.nir.hal import HALScheduler, HardwareDetector
            devices = HardwareDetector.detect_all()
            hal_sched = HALScheduler(devices=devices)
            hal_plan = hal_sched.schedule_module(nir_module)
            # internal-ref fase 3c: --hal-force-gpu — override alléén de
            # MSL-translatable kernel-functies naar gpu-metal (default-
            # policy stuurt reduce->CPU wegens upload-kost). Niet-kernel
            # functies houden hun HAL-keuze; dit is het test-pad voor
            # GPU-reduce + expliciete override voor GPU-resident data.
            if getattr(args, 'hal_force_gpu', False):
                from noodlecore.nir.hal import get_backend as _get_be
                # internal-ref: --hal-force-gpu duwt naar de PLATFORM-GPU-
                # backend (macOS -> gpu-metal; overriden via
                # NC_HAL_GPU_BACKEND, bijv. gpu-vulkan voor MoltenVK).
                _gname = hal_sched._platform_gpu_backend(None) or "gpu-metal"
                _gm = _get_be(_gname)
                if _gm is not None:
                    for _name, _p in profiles.items():
                        if getattr(_p, 'gpu_kernel', None) is not None:
                            hal_plan[_name] = (_gm, "force: " + _gname +
                                               " (--hal-force-gpu)")
            hal_to_legacy = {"cpu-c": Backend.C, "cpu-llvm": Backend.LLVM}
            # internal-ref: GPU-backend die bij het platform past (macOS ->
            # gpu-metal; Linux+NVIDIA -> gpu-cuda). De wrapper-generator
            # en de te linken runtime worden daarop gekozen.
            _gpu_be_name = hal_sched._platform_gpu_backend(None)
            gpu_names = []
            for name, p in profiles.items():
                entry = hal_plan.get(name)
                if entry is None:
                    continue
                be, reason = entry
                if _gpu_be_name and be.name == _gpu_be_name:
                    gpu_names.append(name)
                    # internal-ref fase 2 (383a8bec): ECHTE GPU-build. De functie
                    # gaat naar de C-subset; apply_*_wrappers() vervangt
                    # de body door een GPU-dispatch wrapper (runtime
                    # compile) met CPU-fallback. Geen deval meer.
                    p.backend = Backend.C
                else:
                    p.backend = hal_to_legacy.get(be.name, Backend.C)
                p.reason = f"HAL[{be.name}]: {reason}"
            # internal-ref benchmark-cache (disk): een eerdere `hal --bench`
            # meting voor deze module is het sterkste bewijs en
            # overschrijft de per-func heuristiek (komt NA de loop).
            src_file = getattr(args, 'file', None)
            if src_file:
                mod_key = "module/" + Path(str(src_file)).name
                hit = hal_sched.bench_cache.get(hal_sched._host_sig,
                                                mod_key)
                if hit is not None:
                    be_name, t = hit
                    legacy = hal_to_legacy.get(be_name)
                    if legacy is not None:
                        for name, p in profiles.items():
                            p.backend = legacy
                            p.reason = (f"HAL[{be_name}] benchmark-cache "
                                        f"disk (%.3fs)" % t)
                        if args.verbose:
                            print(f"[INFO] HAL: module-bench hit "
                                  f"{mod_key} -> {be_name} "
                                  f"({t:.3f}s, disk-cache)")
            if args.verbose:
                for d in devices:
                    print(f"[INFO] HAL device: [{d.kind}] {d.name} "
                          f"(backends: {', '.join(d.backend_names)})")
                if gpu_names:
                    print(f"[INFO] HAL: {len(gpu_names)} func(s) -> "
                          f"{_gpu_be_name} (internal-ref/internal-ref: C-wrapper + "
                          f"GPU "
                          f"dispatch; CPU-fallback ingebouwd)")
            # internal-ref float-safety: VERWIJDERD (16 aug, na c85ab713). De
            # uniform-LLVM policy bestond omdat mixed C+LLVM float calling
            # onbewijsbaar was. Sinds 4ea9f631 (arg-path bitcast) en
            # c85ab713 (return-path bitcast + NIR float-propagatie) is de
            # mixed float-ABI volledig bewezen: tests/hal_e2e/
            # hal_ret_{fix,direct,inline}.nc = 9/9 correct op
            # c/llvm/adaptive, incl. directe float-returns C->LLVM.
            # Float-functies routeert de HALScheduler al naar cpu-llvm
            # (perf-policy); niet-float functies mogen nu gerust op C
            # blijven (mixed is veilig).
        
        if backend_choice == 'adaptive':
            # Check if mixed backend is beneficial
            backends_needed = {p.backend for p in profiles.values()}
            mixed_mode = (len(backends_needed) > 1 and len(profiles) > 1)
            
            if mixed_mode:
                module_backend = None  # signals mixed mode
            else:
                module_backend = get_module_backend(profiles)
        elif backend_choice == 'adaptive':
            module_backend = get_module_backend(profiles)
        else:
            module_backend = Backend(backend_choice)
            mixed_mode = False
        
        if args.verbose:
            print(f"[INFO] Backend selection ({backend_choice}):")
            for name, p in profiles.items():
                if module_backend is None:
                    tag = "*"  # every function uses its own backend
                else:
                    tag = "*" if p.backend == module_backend else " "
                print(f"       {tag} {name}: {p.backend.value} — {p.reason}")
            if module_backend is None:
                print(f"[INFO] Module backend: MIXED (per-function)")
            else:
                print(f"[INFO] Module backend: {module_backend.value}")
        
        # Check for C compiler (NC_CC env-override — machines zonder
        # clang, bijv. een Windows-machine met alleen msys64-gcc, kunnen nu
        # NC_CC=gcc of NC_CC=/abs/pad/naar/gcc gebruiken; default clang)
        _cc = os.environ.get('NC_CC', 'clang')
        try:
            subprocess.run([_cc, '--version'], capture_output=True, check=True)
        except (subprocess.CalledProcessError, FileNotFoundError):
            print(f"[ERROR] '{_cc}' not found in PATH", file=sys.stderr)
            print(f"[HINT] Install LLVM/Clang and add to PATH, or set "
                  f"NC_CC=/path/to/gcc (internal-ref)", file=sys.stderr)
            return 1
        # internal-ref: gcc kan geen LLVM IR (.ll) consumeren — dwing het
        # C-backend wanneer de geselecteerde compiler gcc is.
        _cc_base = os.path.basename(_cc).lower()
        _cc_is_gcc = ('gcc' in _cc_base or 'mingw' in _cc_base
                      or 'clang' not in _cc_base)
        if _cc_is_gcc and module_backend is not Backend.C:
            print(f"[INFO] NC_CC={_cc} is geen clang — forcing C backend "
                  f"(gcc kan geen .ll linken)", file=sys.stderr)
            module_backend = Backend.C
        # internal-ref: cross-compile-detectie — een mingw-triple op een
        # POSIX-host bouwt vóór Windows: -ldl en host-auto-link-libs
        # (Homebrew ssh2/zip/openssl) zijn daar ongeldig.
        _cc_targets_win = ('mingw' in _cc_base or 'windows' in _cc_base)
        # internal-ref: probe of de compiler -march=native accepteert (MinGW
        # gcc doet dat normaal wel; een enkele vendor-gcc niet).
        try:
            subprocess.run([_cc, '-march=native', '-x', 'c', '-fsyntax-only',
                            '-'],
                           input='', capture_output=True, text=True, check=True)
            _cc_allows_march = True
        except (subprocess.CalledProcessError, FileNotFoundError):
            _cc_allows_march = False
            print(f"[INFO] {_cc} wijst -march=native af — vlag wordt "
                  f"overgeslagen", file=sys.stderr)
        
        # === COMPILATION PATH ===
        # internal-ref: nc_mgpu_*-gebruik éénmalig bepalen (geldt voor alle
        # backend-paden; gebruikt door de linker en de backend-builder).
        _uses_mgpu = _module_uses_mgpu(nir_module)
        if module_backend is None:
            # === MIXED BACKEND MODE ===
            # Compile C-funcs to LLVM IR via C-transpiler, LLVM-funcs directly,
            # then link everything together with LTO.
            c_names = {name for name, p in profiles.items() if p.backend == Backend.C}
            llvm_names = {name for name, p in profiles.items() if p.backend == Backend.LLVM}
            
            obj_files = []
            
            # internal-ref: cross-backend mapping (altijd definiëren, ook als er
            # geen C-funcs zijn — de LLVM-generator gebruikt dit voor de
            # float-ABI-bitcast en de C-generator voor extern-declaraties)
            cross_funcs = {
                f.name: len(f.parameters)
                for f in nir_module.functions if f.name in llvm_names
            }
            
            # --- C-transpiler subset ---
            if c_names:
                if args.verbose:
                    print(f"[INFO] MIXED: C-transpiler for {sorted(c_names)}")
                from noodlecore.nir.nc_to_c import CCodeGenerator
                c_sub = NIRModule()
                for func in nir_module.functions:
                    if func.name in c_names:
                        c_sub.functions.append(func)
                c_sub.extern_functions = nir_module.extern_functions
                c_sub.structs = nir_module.structs
                c_sub.global_constants = nir_module.global_constants
                c_sub.global_variables = nir_module.global_variables
                # internal-ref: float_array_params (internal-ref) is een
                # NIRModule-veld dat de handmatige subset-bouw hierboven
                # NIET meekopieerde. Zonder het verloor de C-generator het
                # [float]-elementtype van array-params (bv. quantize_vec's
                # vec): GEP-loads bleven untyped -> internal-ref call-wrap
                # _nc_to_float op al-float bits -> INT64_MIN i.p.v. de code.
                c_sub.float_array_params = getattr(
                    nir_module, 'float_array_params', {}) or {}
                if getattr(nir_module, 'float_globals', None):
                    c_sub.float_globals = nir_module.float_globals
                
                c_gen = CCodeGenerator(parallel=omp_mode)
                # internal-ref: geef de C-generator de functies mee die de LLVM
                # kant compilen — voorkomt RUNTIME_RENAME_MAP misfire op
                # user-funcs (matmul → nc_tensor_matmul arity-mismatch).
                # internal-ref Gat A: mixed_mode — de internal-ref static-marking
                # maakt C-subset-symbolen intern; de LLVM-link-unit
                # declareert ze extern → undefined cross-fn symbolen
                # (_dequantize_scalar uit _search_packed_asym). In mixed
                # mode blijft alles external.
                c_code = c_gen.generate(c_sub, cross_backend_funcs=cross_funcs,
                                        mixed_mode=True)

                # internal-ref fase 2: gpu-metal funcs in de C-subset krijgen een
                # Metal-dispatch wrapper (MSL runtime compile) met ingebouwde
                # CPU-fallback. Zelfde C-signatuur dus de LLVM-kant (declare)
                # merkt er niets van.
                gpu_wrapped_mixed = []
                if gpu_names:
                    try:
                        if (_gpu_be_name == "gpu-cuda"
                                and sys.platform.startswith("linux")):
                            from noodlecore.nir.hal.cuda_backend import \
                                apply_cuda_wrappers
                            c_code, gpu_wrapped_mixed = \
                                apply_cuda_wrappers(c_code, c_sub)
                            _gpu_label_m = "CUDA"
                        elif _gpu_be_name == "gpu-vulkan":
                            # Linux: policy koos Vulkan (ICD's aanwezig);
                            # macOS: alleen via NC_HAL_GPU_BACKEND=gpu-vulkan
                            # (MoltenVK, internal-ref test-pad).
                            from noodlecore.nir.hal.vulkan_backend import \
                                apply_vulkan_wrappers
                            c_code, gpu_wrapped_mixed = \
                                apply_vulkan_wrappers(c_code, c_sub)
                            _gpu_label_m = "Vulkan"
                        else:
                            from noodlecore.nir.hal.metal_backend import \
                                apply_gpu_wrappers
                            c_code, gpu_wrapped_mixed = \
                                apply_gpu_wrappers(c_code, c_sub)
                            _gpu_label_m = "Metal"
                        if gpu_wrapped_mixed and args.verbose:
                            print(f"[INFO] HAL MIXED: GPU "
                                  f"({_gpu_label_m}) wrappers "
                                  f"voor: {', '.join(gpu_wrapped_mixed)}")
                    except Exception as e:
                        print(f"[WARN] HAL GPU-wrapper overslaan: {e}",
                              file=sys.stderr)
                
                # If main is NOT in C group, we don't need the main wrapper
                if 'main' not in c_names:
                    pass  # no main wrapper — LLVM side handles it
                else:
                    # internal-ref fix: returnwaarde doorspelen (was: return 0,
                    # slikte _noodle_main()'s exit code door)
                    # internal-ref: argc/argv doorgeven aan de runtime zodat
                    # nc_argc()/nc_argv() in native binaries werken.
                    c_code += ('\nint main(int argc, char** argv) { '
                               '__nc_set_args(argc, argv); '
                               'return (int)_noodle_main(); }\n')
                
                # internal-ref: encoding='utf-8' — Windows cp1252 kan ↔ in
                # nc_to_c-comments niet encoderen (charmap codec error).
                with tempfile.NamedTemporaryFile(mode='w', suffix='.c',
                                                 encoding='utf-8',
                                                 delete=False) as f:
                    f.write(c_code)
                    c_path = Path(f.name)
                
                # Compile C to LLVM IR (not to .o — we want LTO across all)
                c_ll = c_path.with_suffix('.ll')
                r = subprocess.run(
                    [_cc, f'-O{args.opt_level}', '-march=native',
                     '-D_GNU_SOURCE', '-S', '-emit-llvm',
                     str(c_path), '-o', str(c_ll)],
                    capture_output=True, text=True
                )
                c_path.unlink()
                if r.returncode != 0:
                    print(f"[ERROR] C subset compilation failed:", file=sys.stderr)
                    print(r.stderr[:5000], file=sys.stderr)  # internal-ref: volledig genoeg om te diagnosticeren (was 500)
                    return 1
                obj_files.append(str(c_ll))
            
            # --- LLVM direct subset ---
            if llvm_names:
                if args.verbose:
                    print(f"[INFO] MIXED: LLVM direct for {sorted(llvm_names)}")
                llvm_sub = NIRModule()
                for func in nir_module.functions:
                    if func.name in llvm_names:
                        llvm_sub.functions.append(func)
                llvm_sub.extern_functions = nir_module.extern_functions
                llvm_sub.structs = nir_module.structs
                llvm_sub.global_constants = nir_module.global_constants
                llvm_sub.global_variables = nir_module.global_variables
                
                from noodlecore.nir.inlining_pass import analyze_inlining
                inline_profs = analyze_inlining(llvm_sub)
                from noodlecore.nir.llvm_generator import LLVMIRGenerator
                llvm_gen = LLVMIRGenerator()
                # internal-ref: voor de LLVM-generator zijn de CROSS-functies de
                # C-gecompileerden (c_names) — hun int64_t-signatuur dicteert
                # de ABI (float args als i64 raw bits, zie gen_call). De
                # NIR return-type wordt meegegeven zodat gen_call ook de
                # return-path correct behandelt (float-return = i64 raw
                # bits -> bitcast, niet sitofp).
                from noodlecore.nir.llvm_generator import LLVMTypeMapper
                llvm_cross = {}
                for f in nir_module.functions:
                    if f.name in c_names:
                        ret = "i64"
                        if f.return_type is not None:
                            try:
                                ret = LLVMTypeMapper.map_type(f.return_type)
                            except Exception:
                                ret = "i64"
                        llvm_cross[f.name] = (len(f.parameters), ret)
                llvm_ir = llvm_gen.generate(llvm_sub, inline_profiles=inline_profs,
                                            cross_backend_funcs=llvm_cross)
                
                # Add 'declare' statements for functions compiled via C
                # so the LLVM linker knows they exist externally.
                # internal-ref fix: llvm_generator emit zelf AL een declare voor
                # cross-backend callees (gen_call -> declared_functions),
                # met de ECHTE signatuur. De oude string-check
                # ('define.*@x' als letterlijke tekst, nooit regex) zag
                # die nooit, waardoor er een tweede declare i64 @x(...)
                # #0 bij kwam -> clang: "invalid redefinition" zodra de
                # LLVM-kant de C-func ook echt callt (hal_mm_fix: main
                # (cpu-llvm) -> fill (cpu-c)). Alleen toevoegen als er
                # nog GEEN enkele declare/define voor staat.
                import re as _re_decl
                if c_names:
                    for cname in sorted(c_names):
                        if not _re_decl.search(
                                rf'^(?:declare|define)[^\n]*@{cname}\b',
                                llvm_ir, _re_decl.M):
                            llvm_ir = (f"declare i64 @{cname}(...) #0\n"
                                       + llvm_ir)
                
                with tempfile.NamedTemporaryFile(mode='w', suffix='.ll', delete=False) as f:
                    f.write(llvm_ir)
                    llvm_path = Path(f.name)
                obj_files.append(str(llvm_path))
            
            # --- Link everything with optional LTO ---
            runtime_ll = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_inline.ll'
            runtime_c = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_min.c'
            runtime_str = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_strings.c'
            
            # internal-ref Linux-portability: nc_runtime gebruikt strptime/
            # strdup/realpath (POSIX/GNU). Op glibc zijn die alleen
            # zichtbaar met feature-test macros; zonder -> implicit-decl
            # errors op Linux (macOS heeft ze altijd aan).
            _cdefs = '-D_GNU_SOURCE'
            clang_args = [_cc, f'-O{args.opt_level}',
                          '-march=native', _cdefs]
            if runtime_ll.exists():
                clang_args.append(str(runtime_ll))
                if runtime_str.exists():
                    clang_args.append(str(runtime_str))
                # internal-ref mixed-mode fix: de C-transpiler renamet alloc→
                # noodle_alloc (RUNTIME_RENAME_MAP) maar nc_runtime_inline.ll
                # definieert alleen @alloc; noodle_alloc zit in min.c.
                # min.c integraal linken botst met strings.c (32 duplicate
                # symbols — min.c is één object, archief-pull trekt alles).
                # Oplossing: minimale shim met alleen de allocators.
                if c_names and runtime_c.exists():
                    _shim_c = Path(obj_files[0]).parent / 'nc_mixed_shim.c' \
                        if obj_files else None
                    if _shim_c is None:
                        _shim_c = Path(tempfile.gettempdir()) / 'nc_mixed_shim.c'
                    _shim_c.write_text(
                        '/* internal-ref mixed-mode shim: alleen symbolen die '
                        'nc_runtime_inline.ll + strings.c missen */\n'
                        '#include <stdlib.h>\n'
                        '#include <stdint.h>\n'
                        '/* internal-ref: noodle_alloc = BYTES + zero-init */\n'
                        '__attribute__((weak)) int64_t noodle_alloc(int64_t bytes)'
                        ' { if (bytes <= 0) bytes = 1; void* p = calloc(1,'
                        ' (size_t)bytes); if (!p) { exit(1); }'
                        ' return (int64_t)(intptr_t)p; }\n'
                        '__attribute__((weak)) void noodle_free(int64_t* p)'
                        ' { free(p); }\n'
                        '/* internal-ref fase 3c: nc_time_ms zit alleen in '
                        'nc_runtime_min.c (niet in inline.ll/strings.c) — '
                        'mixed builds met timing faalden op link. Zelfde '
                        'implementatie als min.c. */\n'
                        '#include <time.h>\n'
                        '__attribute__((weak)) int64_t nc_time_ms(void) {\n'
                        '    struct timespec ts;\n'
                        '    clock_gettime(CLOCK_MONOTONIC, &ts);\n'
                        '    return (int64_t)(ts.tv_sec * 1000LL'
                        ' + ts.tv_nsec / 1000000LL);\n'
                        '}\n'
                        '/* internal-ref: __nc_set_args zit alleen in '
                        'nc_runtime_min.c; de mixed-link gebruikt '
                        'inline.ll+strings.c+deze shim. Zonder hem: '
                        'Undefined symbols ___nc_set_args (main-wrapper '
                        'internal-ref argc/argv). Weak, zelfde semantiek. */\n'
                        '__attribute__((weak)) void __nc_set_args('
                        'int argc, char** argv) {\n'
                        '    (void)argc; (void)argv;\n'
                        '}\n'
                        '__attribute__((weak)) int64_t __nc_main_argc('
                        'void) { return 0; }\n'
                        '__attribute__((weak)) int64_t __nc_main_argv('
                        'int64_t idx) { (void)idx; return 0; }\n')
                    clang_args.append(str(_shim_c))
            elif runtime_c.exists():
                clang_args.append(str(runtime_c))
            # internal-ref: nc_http_* externs -> nc_runtime_http.c meelinken
            # (runtime bestond al, werd door native-build nooit gelinkt;
            # stdlib/http.nc deelde hem alleen). internal-ref: detectie op de
            # NIR-instructies i.p.v. c_code - nc_to_c.py inline't de 112KB
            # nc_runtime_builtins.h (met nc_http_-declaraties) in c_code,
            # waardoor ELKE build de http-runtime meelinkte en op Windows
            # (MinGW, geen sys/socket.h) hard neerviel. SSL via
            # __has_include: zonder OpenSSL-headers plain-HTTP-only.
            _uses_http_c = False
            for _fn in nir_module.functions:
                for _blk in _fn.blocks:
                    for _ins in _blk.instructions:
                        if 'nc_http_' in str(_ins):
                            _uses_http_c = True
                            break
                    if _uses_http_c:
                        break
                if _uses_http_c:
                    break
            if _uses_http_c:
                _rt_http = Path(__file__).parent.parent / 'runtime' / \
                    'nc_runtime_http.c'
                if _rt_http.exists():
                    clang_args.append(str(_rt_http))
                    if args.verbose:
                        print("[INFO] internal-ref: linking nc_runtime_http.c "
                              "(HTTP client runtime)")
                else:
                    print("[WARN] internal-ref: nc_http_* gebruikt maar "
                          "nc_runtime_http.c ontbreekt — link faalt")
            # internal-ref fase 2 / internal-ref: GPU-runtime linken bij wrappers
            # (mixed). macOS -> Metal bridge; Linux+NVIDIA -> CUDA
            # runtime (dlopen libcuda+nvrtc, alleen -ldl nodig).
            # internal-ref: -ldl bestaat niet op Windows (MinGW) — dl-interop
            # zit daar in libc zelf. Cross-detectie via compiler-triple.
            _ldl = [] if (sys.platform.startswith("win") or _cc_targets_win) else ['-ldl']
            if gpu_names:
                _rt = Path(__file__).parent.parent / 'runtime'
                if (_gpu_be_name == "gpu-cuda"
                        and sys.platform.startswith("linux")):
                    _hcr = _rt / 'hal_cuda_runtime.c'
                    if _hcr.exists():
                        clang_args.extend([str(_hcr)] + _ldl)
                        if args.verbose:
                            print("[INFO] HAL MIXED: linking "
                                  "hal_cuda_runtime.c (CUDA, dlopen)")
                elif _gpu_be_name == "gpu-vulkan":
                    # Linux: policy (ICD's); macOS: NC_HAL_GPU_BACKEND
                    # override (MoltenVK-pad, internal-ref)
                    _hvr = _rt / 'hal_vulkan_runtime.c'
                    if _hvr.exists():
                        clang_args.extend([str(_hvr)] + _ldl)
                        if args.verbose:
                            print("[INFO] HAL MIXED: linking "
                                  "hal_vulkan_runtime.c (Vulkan, dlopen)")
                else:
                    _hmr = _rt / 'hal_metal_runtime.c'
                    _mb = _rt / 'metal_bridge.mm'
                    if _hmr.exists() and _mb.exists():
                        clang_args.extend([str(_hmr), str(_mb),
                                           '-framework', 'Metal',
                                           '-framework', 'Foundation'])
                        if args.verbose:
                            print("[INFO] HAL MIXED: linking "
                                  "hal_metal_runtime.c + metal_bridge.mm "
                                  "(Metal)")
            clang_args.extend(obj_files)
            # internal-ref: nc_mgpu_* in de module -> bridge + dispatcher
            # linken (_uses_mgpu bepaald bij COMPILATION PATH; backends
            # worden na de link naast de exe gebouwd).
            if _uses_mgpu:
                _link_mgpu(clang_args, _cc, args.verbose, _cc_targets_win)
            # Auto-detect and add external library link flags
            # internal-ref: host-libs weglaten bij cross-compile (mingw)
            link_flags = [] if _cc_targets_win else _get_nc_link_flags()
            if link_flags:
                clang_args.extend(link_flags)
            # internal-ref: Winsock-link op Windows (cross mingw én native);
            # vóór -o maar ná alle objecten — GNU ld link-volgorde.
            if _cc_targets_win or sys.platform.startswith("win"):
                clang_args.append('-lws2_32')
            clang_args.extend(['-o', str(output_path)])
            
            if args.verbose:
                print(f"[INFO] LTO linking {len(obj_files)} IR files")
                print(f"[INFO] Running: {' '.join(clang_args)}")
            
            result = subprocess.run(clang_args, capture_output=True, text=True)
            
            # Cleanup
            for obj in obj_files:
                p = Path(obj)
                if p.exists():
                    p.unlink()
            
            if result.returncode != 0:
                print(f"[ERROR] Mixed backend linking failed:", file=sys.stderr)
                print(result.stderr[:500], file=sys.stderr)
                return 1
            
            # internal-ref: backends naast de exe bouwen bij nc_mgpu_*-gebruik
            if _uses_mgpu and output_path.exists():
                _build_mgpu_backends(output_path, _cc, args.verbose)
            
            print(f"[OK] Native binary: {output_path} (backend: mixed)")
            if output_path.exists():
                size_kb = output_path.stat().st_size / 1024
                print(f"[INFO] Binary size: {size_kb:.1f} KB")
            return 0
            
        elif module_backend == Backend.C:
            # C-transpiler path: NIR → C → clang
            if args.verbose:
                print(f"[INFO] Generating C code...")
            from noodlecore.nir.nc_to_c import CCodeGenerator
            gen = CCodeGenerator(parallel=omp_mode)
            c_code = gen.generate(nir_module)
            gpu_wrapped = []  # internal-ref: gevuld door HAL GPU-wrapper hook

            # internal-ref HAL fase 2 / internal-ref: GPU-functies krijgen een
            # C-wrapper die de GPU-dispatch aanroept i.p.v. deval naar
            # LLVM. Generator naar platform: Linux+NVIDIA -> CUDA
            # (NVRTC), macOS -> Metal (MSL).
            if getattr(args, 'hal', False):
                try:
                    _apply = None
                    _gpu_label = "Metal"
                    if (_gpu_be_name == "gpu-cuda"
                            and sys.platform.startswith("linux")):
                        from noodlecore.nir.hal.cuda_backend import \
                            apply_cuda_wrappers as _apply
                        _gpu_label = "CUDA"
                    elif _gpu_be_name == "gpu-vulkan":
                        from noodlecore.nir.hal.vulkan_backend import \
                            apply_vulkan_wrappers as _apply
                        _gpu_label = "Vulkan"
                    else:
                        from noodlecore.nir.hal.metal_backend import \
                            apply_gpu_wrappers as _apply
                        _gpu_label = "Metal"
                    c_code, gpu_wrapped = _apply(c_code, nir_module)
                    if gpu_wrapped and args.verbose:
                        print(f"[INFO] HAL: GPU ({_gpu_label}) wrappers "
                              f"voor: {', '.join(gpu_wrapped)}")
                except Exception as e:
                    print(f"[WARN] HAL GPU-wrapper overslaan: {e}",
                          file=sys.stderr)
                    # c_code blijft de pure-C output (CPU fallback pad)
            
            # The C-transpiler names the entry point _noodle_main, not main.
            # Add a C main() wrapper only if the module has a main function.
            has_main = any(f.name == 'main' for f in nir_module.functions)
            if has_main:
                # internal-ref fix: returnwaarde doorspelen (zie mixed-mode)
                # internal-ref: argc/argv doorgeven (nc_argc/nc_argv in native)
                c_code += ('\nint main(int argc, char** argv) { '
                           '__nc_set_args(argc, argv); '
                           'return (int)_noodle_main(); }\n')
            else:
                # internal-ref: een exe zonder entry point is bijna altijd een
                # fout (verkeerde fn-naam, vergeten main) — de stille stub
                # produceerde niets-doende binaries die pas ver weg pijn
                # doen (forger internal-ref run 1: 8 builds, 0 diagnose).
                # Bibliotheken bouwen via de shared-route, niet hier.
                print("[FOUT] geen 'main'-functie gevonden — een uitvoerbaar "
                      "programma heeft een entry point nodig (fn main() -> int "
                      "{ ... }). Library-module? Gebruik de shared-lib route.",
                      file=sys.stderr)
                sys.exit(2)
            
            # internal-ref: encoding='utf-8' — Windows cp1252 kan ↔ in
            # nc_to_c-comments niet encoderen (charmap codec error).
            with tempfile.NamedTemporaryFile(mode='w', suffix='.c',
                                             encoding='utf-8',
                                             delete=False) as f:
                f.write(c_code)
                src_path = Path(f.name)
            # internal-ref: --emit-c — bewaar gegenereerde C-code (debug/cross)
            emit_c = getattr(args, 'emit_c', None)
            if emit_c:
                import shutil as _shutil
                _shutil.copyfile(src_path, emit_c)
                print(f"[INFO] C-code bewaard: {emit_c}")
            # internal-ref: -march=native werkt niet op alle MinGW-gcc builds
            # (bijv. oudere msys2-targets) — alleen meegeven als de
            # compiler het accepteert (op de geselecteerde _cc getest).
            opt_level = f"-O{args.opt_level}"
            _march = '-march=native' if _cc_allows_march else ''
            clang_args = [a for a in
                          (_cc, opt_level, _march,
                           '-D_GNU_SOURCE',
                           '-Wno-error=int-conversion',
                           '-Wno-error=incompatible-pointer-types',
                           '-Wno-error=implicit-function-declaration')
                          if a]
            if lto_flag:
                clang_args.append('-flto')
            runtime_c = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_min.c'
            if runtime_c.exists():
                clang_args.append(str(runtime_c))
                if args.verbose:
                    print(f"[INFO] Linking NC runtime (C): {runtime_c.name}")
            # internal-ref: nc_http_* externs -> nc_runtime_http.c meelinken.
            # Runtime bestond al maar werd door native-build nooit gelinkt
            # (stdlib/http.nc declareerde hem alleen). internal-ref: detectie op
            # de NIR-instructies i.p.v. c_code - de ge-inline nc_runtime_
            # builtins.h bevat nc_http_-declaraties, waardoor de c_code-scan
            # ELKE build de http-runtime meegaf (Windows/MinGW: geen
            # sys/socket.h -> harde compile-faal). SSL via __has_include.
            _uses_http_c = False
            for _fn in nir_module.functions:
                for _blk in _fn.blocks:
                    for _ins in _blk.instructions:
                        if 'nc_http_' in str(_ins):
                            _uses_http_c = True
                            break
                    if _uses_http_c:
                        break
                if _uses_http_c:
                    break
            if _uses_http_c:
                _rt_http = Path(__file__).parent.parent / 'runtime' / \
                    'nc_runtime_http.c'
                if _rt_http.exists():
                    clang_args.append(str(_rt_http))
                    if args.verbose:
                        print("[INFO] NOO1845-linking nc_runtime_http.c")
            # Link matmul runtime (if matmul functions are used in the module)
            matmul_dispatch = Path(__file__).parent.parent / 'runtime' / 'nc_cpu_dispatch.c'
            matmul_legacy = Path(__file__).parent.parent / 'runtime' / 'nc_matmul_runtime.c'
            if matmul_dispatch.exists() or matmul_legacy.exists():
                # Check if module uses matmul/matvec functions
                uses_matmul = False
                for func in nir_module.functions:
                    for block in func.blocks:
                        for inst in block.instructions:
                            inst_str = str(inst)
                            if 'matmul' in inst_str.lower() or 'matvec' in inst_str.lower():
                                uses_matmul = True
                                break
                        if uses_matmul:
                            break
                    if uses_matmul:
                        break
                if uses_matmul:
                    if matmul_dispatch.exists():
                        clang_args.append(str(matmul_dispatch))
                        if args.verbose:
                            print(f"[INFO] Linking matmul dispatch: {matmul_dispatch.name}")
                    elif matmul_legacy.exists():
                        clang_args.append(str(matmul_legacy))
                        if args.verbose:
                            print(f"[INFO] Linking matmul runtime: {matmul_legacy.name}")

            # Link OpenCL GPU runtime (if gpu functions are used in the module)
            # internal-ref fix: nc_opencl_runtime.c is het macOS-OpenCL-pad
            # (-framework OpenCL werkt alléén op Apple). Op Linux triggert
            # de uses_gpu-detectie (nc_hal_* symbolen bevatten 'gpu')
            # ten onrechte en breekt de link. Op Linux+NVIDIA is de CUDA
            # runtime (hal_cuda_runtime.c, dlopen) het GPU-pad.
            opencl_c = Path(__file__).parent.parent / 'runtime' / 'nc_opencl_runtime.c'
            if opencl_c.exists() and sys.platform == "darwin":
                uses_gpu = False
                for func in nir_module.functions:
                    for block in func.blocks:
                        for inst in block.instructions:
                            inst_str = str(inst)
                            if 'gpu' in inst_str.lower() or 'opencl' in inst_str.lower():
                                uses_gpu = True
                                break
                        if uses_gpu:
                            break
                    if uses_gpu:
                        break
                if uses_gpu:
                    clang_args.append(str(opencl_c))
                    clang_args.extend(['-framework', 'OpenCL'])
                    if args.verbose:
                        print(f"[INFO] Linking GPU runtime: {opencl_c.name}")
                    # internal-ref: nc_opencl_runtime.c roept nc_matmul_f32/
                    # nc_matvec_f32 aan (GPU-fallbacks). Zonder module-
                    # matmul-gebruik werd nc_matmul_runtime.c niet gelinkt
                    # -> undefined symbols bij hal-modules (nc_hal_sync_
                    # to_gpu triggert uses_gpu-detectie). Altijd meelinken.
                    if str(matmul_legacy) not in clang_args and \
                            matmul_legacy.exists():
                        clang_args.append(str(matmul_legacy))
                        if args.verbose:
                            print(f"[INFO] Linking matmul runtime "
                                  f"(opencl dep): {matmul_legacy.name}")
            
            # Link attention/AI runtime (if attn/gelu/silu functions are used)
            attn_c = Path(__file__).parent.parent / 'runtime' / 'nc_attention_runtime.c'
            if attn_c.exists():
                uses_attn = False
                for func in nir_module.functions:
                    for block in func.blocks:
                        for inst in block.instructions:
                            inst_str = str(inst).lower()
                            if any(k in inst_str for k in ('attn', 'attention', 'flash', 'gelu', 'swiglu', 'layernorm', 'softmax')):
                                uses_attn = True
                                break
                        if uses_attn:
                            break
                    if uses_attn:
                        break
                if uses_attn:
                    clang_args.append(str(attn_c))
                    if args.verbose:
                        print(f"[INFO] Linking attention runtime: {attn_c.name}")

            # Link NoodleDB bridge + runtime (for ndb_db_* calls)
            # internal-ref: alleen linken als de module ook echt ndb_* calls
            # heeft — anders faalt de link op Linux (Mach-O .o's van de
            # iMac kunnen daar niet linken).
            uses_ndb = False
            for func in nir_module.functions:
                for block in func.blocks:
                    for inst in block.instructions:
                        if 'ndb_' in str(inst).lower():
                            uses_ndb = True
                            break
                    if uses_ndb:
                        break
                if uses_ndb:
                    break
            bridge_c = Path(__file__).parent.parent / 'runtime' / 'noodledb_bridge.c'
            if bridge_c.exists() and uses_ndb:
                clang_args.append(str(bridge_c))
                # internal-ref link-stap 1: NDB C-helpers meelinken. De executor
                # declareert cross-module functies als extern; definities wonen
                # in de C-helpers (ndb_fast_stubs.c & co) die de standalone
                # native-build niet meelinkte (alleen de volledige dylib-build
                # deed dat). Zonder deze helpers: 393/490 undefined symbols
                # (linker-lijst 18okt, run-scratch/noo1259_final/real_missing.txt).
                # Volgorde OK: geen dubbele symbolen t.o.v. nc_runtime_min.c
                # (enige overlap: noodle_alloc/noodle_free/_nc_fcmp_i — zie
                # ndb_helper_link_set hieronder, die ze uitfilterd).
                _stdlib = Path(__file__).resolve().parents[2] / 'stdlib_nc'
                if not _stdlib.exists():
                    _stdlib = Path(__file__).resolve().parents[3] / 'src' / 'stdlib_nc'
                _rt_dir = Path(__file__).parent.parent / 'runtime'
                # Base flags overgenomen van _base_flags uit de dylib-build
                # (scripts/ndb_build_dylib.py): zelfde compilatie-context.
                for f in ('-Wno-int-conversion', '-std=gnu11', '-fcommon', '-fwrapv'):
                    if f not in clang_args:
                        clang_args.append(f)
                # bytecode_stubs.c deelt __nc_string_concat/__nc_string_equals
                # met nc_runtime_min.c (altijd gelinkt) -> weggelaten; de
                # runtime-symbolen die het dekte wonen deels in prims.
                _helper_files = [
                    _stdlib / 'ndb_fast_stubs.c',
                    _stdlib / 'ndb_noo658_stubs.c',
                    # internal-ref (15nov): executor linkt ndb_vec_join_count*/
                    # ndb1492_cj2_mark uit deze C-helpers (dylib-pariteit,
                    # runtime_c_files in ndb_build_dylib.py 496-498).
                    _stdlib / 'ndb_join_count.c',
                    _stdlib / 'ndb_join_count2.c',
                    _stdlib / 'ndb_vectorized.c',
                    _stdlib / 'ndb_columnar.c',
                    _stdlib / 'noodledb_jit.c',
                    _stdlib / 'ndb_parallel.c',
                    _stdlib / 'ndb_gpu.c',
                    _stdlib / 'ndb_security.c' if sys.platform == 'darwin' else _stdlib / 'ndb_security_linux.c',
                    _stdlib / 'ndb_vector_group.c',
                    # internal-ref (30dec, NOO-4133): bench-externs provider
                    # (ndb_bench_now/print/print_int/strlen/build_insert_sql/
                    # build_select_pk) — zonder deze file linkt elke
                    # noodledb_bench*.nc-bank niet (publiek gat: provider
                    # bestond alleen intern).
                    _rt_dir / 'noodledb_bench_c.c',
                    _rt_dir / 'noodledb_stensor.c',
                    _rt_dir / 'noodledb_tensor.c',
                    _rt_dir / 'noodledb_vector.c',
                    _rt_dir / 'nc_runtime_prims.c',
                    _rt_dir / 'nc_llvm_ndb_shim.c',
                ]
                for _h in _helper_files:
                    if _h.exists() and str(_h) not in clang_args:
                        clang_args.append(str(_h))
                        if args.verbose:
                            print(f"[INFO] Linking NDB helper: {_h.name}")
                # NoodleDB v2 object files
                # internal-ref: pad relatief t.o.v. repo-root (werkt op iMac
                # <repo-root> én Dell /media/.../Noodle — eerst was
                # een absoluut thuis-pad hardgecodeerd, andere hosts vonden de headers niet).
                _repo_root = Path(__file__).resolve().parents[4]
                ndb_dir = _repo_root / 'noodle-core' / 'src' / 'noodledb_v2'
                if not ndb_dir.exists():
                    ndb_dir = Path(
                        '<repo-root>/noodle-core/src/noodledb_v2')
                ndb_objs = [
                    'noodledb_runtime.o', 'noodledb_v2.o',
                    'noodledb_sort.o',
                    'noodledb_v2_phase2.o', 'noodledb_v2_phase3.o',
                    'noodledb_v2_phase4.o', 'noodledb_v2_phase6.o',
                    'nc_nbf.c',
                ]
                for obj in ndb_objs:
                    p = ndb_dir / obj
                    if p.exists():
                        clang_args.append(str(p))
                clang_args.extend(['-I' + str(ndb_dir), '-lpthread', '-lm'])
                if args.verbose:
                    print(f"[INFO] Linking NoodleDB: {bridge_c.name}")
            
            # internal-ref HAL fase 2 / internal-ref: link GPU-runtime bij wrappers.
            # macOS -> Metal bridge; Linux+NVIDIA -> CUDA runtime.
            if gpu_wrapped:
                rt = Path(__file__).parent.parent / 'runtime'
                # internal-ref: -ldl niet op Windows (MinGW; triple-detectie)
                _ldl = [] if (sys.platform.startswith("win") or _cc_targets_win) else ['-ldl']
                if (_gpu_be_name == "gpu-cuda"
                        and sys.platform.startswith("linux")):
                    hcr = rt / 'hal_cuda_runtime.c'
                    if hcr.exists():
                        clang_args.append(str(hcr))
                        clang_args.extend(_ldl)
                        if args.verbose:
                            print("[INFO] HAL: linking hal_cuda_runtime.c"
                                  " (CUDA, dlopen)")
                elif _gpu_be_name == "gpu-vulkan":
                    hvr = rt / 'hal_vulkan_runtime.c'
                    if hvr.exists():
                        clang_args.append(str(hvr))
                        clang_args.extend(_ldl)
                        if args.verbose:
                            print("[INFO] HAL: linking hal_vulkan_runtime.c"
                                  " (Vulkan, dlopen)")
                else:
                    hmr = rt / 'hal_metal_runtime.c'
                    mb = rt / 'metal_bridge.mm'
                    if hmr.exists() and mb.exists():
                        clang_args.append(str(hmr))
                        clang_args.append(str(mb))
                        clang_args.extend(['-framework', 'Metal',
                                           '-framework', 'Foundation'])
                        if args.verbose:
                            print("[INFO] HAL: linking hal_metal_runtime.c"
                                  " + metal_bridge.mm (Metal)")
                if not (sys.platform.startswith("linux")
                        and _gpu_be_name in ("gpu-cuda", "gpu-vulkan")) and \
                        not (rt / 'hal_metal_runtime.c').exists():
                    print("[WARN] HAL: runtime-bestanden ontbreken — "
                          "GPU-wrappers vallen terug op CPU-fallback",
                          file=sys.stderr)
            # Auto-detect and add external library link flags (libssh2, libzip, openssl, etc.)
            # internal-ref: bij cross-compile (mingw-triple) host-libs weglaten
            link_flags = [] if _cc_targets_win else _get_nc_link_flags()
            if link_flags:
                clang_args.extend(link_flags)
                if args.verbose:
                    print(f"[INFO] Auto-link flags: {' '.join(link_flags[:8])}...")
            # internal-ref: Winsock-link voor Windows-targets. De TCP-stubs zijn
            # vervangen door echte Winsock-implementaties in nc_runtime_min.c
            # → ws2_32 is nu verplicht voor elke link tegen die runtime op
            # Windows. Geldt voor cross-compile (mingw-triple op POSIX-host)
            # én native Windows-builds (NC_CC=gcc op een Windows-host, waar de
            # compiler-basename geen 'mingw' bevat — daarom ook de
            # sys.platform-check).
            if _cc_targets_win or sys.platform.startswith("win"):
                # NÁ de bron/objecten: GNU ld lost -l alleen op tegen wat
                # er vóór staat (link-volgorde).
                clang_args.append('-lws2_32')
                if args.verbose:
                    print("[INFO] internal-ref: linking -lws2_32 (Winsock)")
            if _cc_targets_win:
                # (internal-ref) host-auto-link-libs blijven weg bij cross-compile
                pass
            
            # internal-ref: OpenMP link flags. #pragma omp zonder -fopenmp geeft
            # stil seriele code (pragma genegeerd) — detecteer en switch
            # naar Homebrew LLVM op macOS (Apple clang: GEEN -fopenmp,
            # bekende pitfall; zie accelerate.py).
            if omp_mode or '#pragma omp' in c_code:
                if sys.platform == 'darwin':
                    # internal-ref: bij NC_CC-override NIET naar Homebrew-LLVM
                    # switchen — de user heeft expliciet een compiler gekozen.
                    _omp_cc = clang_args[0]
                    if not os.environ.get('NC_CC'):
                        for _llvm_clang in ('/usr/local/opt/llvm/bin/clang',
                                            '/opt/homebrew/opt/llvm/bin/clang'):
                            if os.path.isfile(_llvm_clang):
                                _omp_cc = _llvm_clang
                                break
                    clang_args[0] = _omp_cc
                    for _omp_inc, _omp_lib in (
                        ('/usr/local/opt/libomp/include',
                         '/usr/local/opt/libomp/lib'),
                        ('/opt/homebrew/opt/libomp/include',
                         '/opt/homebrew/opt/libomp/lib'),
                    ):
                        if os.path.isdir(_omp_inc):
                            clang_args[1:1] = [f'-I{_omp_inc}',
                                               f'-L{_omp_lib}']
                            break
                else:
                    # internal-ref: Linux — Ubuntu clang heeft geen libomp dev
                    # files. gcc wél (libgomp, standaard geïnstalleerd).
                    # Switch compiler naar gcc voor de OMP-link.
                    import shutil as _shutil
                    if _shutil.which('gcc'):
                        clang_args[0] = 'gcc'
                        # internal-ref: gcc -O2 autovectoriseert reduction-loops
                        # NIET standaard (clang -O2 wel). Bewezen op Dell:
                        # sum64._omp_fn.0 was pure scalar add (2x speedup).
                        # -O3 + -ftree-vectorize + -fvect-cost-model=dynamic
                        # activeert de vectorizer ook voor gcc.
                        _gcc_args = ('-O3', '-ftree-vectorize',
                                     '-fvect-cost-model=dynamic')
                        for _ga in _gcc_args:
                            if _ga not in clang_args:
                                clang_args.append(_ga)
                clang_args[1:1] = ['-fopenmp']
                # internal-ref stap 3: CPU-affinity forceren (altijd aan, ook als
                # de user-env iets anders zegt). proc_bind(close) in de
                # pragma's wordt alleen gehonoreerd door libOMP als
                # OMP_PROC_BIND niet gezet is; deze env-setter is de
                # autoriteit. OMP_PLACES=cores + close = threads gebonden
                # aan fysieke cores, dicht bij de master (L2-locality,
                # geen thread-migratie).
                os.environ['OMP_PROC_BIND'] = 'close'
                os.environ['OMP_PLACES'] = 'cores'
                if args.verbose:
                    print(f"[INFO] internal-ref: OpenMP enabled "
                          f"(compiler: {clang_args[0]}, affinity: close/cores)")
            
            # internal-ref: nc_mgpu_* calls -> link multi-GPU bridge +
            # dispatcher in the exe (C-ABI int64). Backends (.so/.dll)
            # worden na succesvolle link naast de exe gebouwd.
            if _uses_mgpu:
                _link_mgpu(clang_args, _cc, args.verbose, _cc_targets_win)
            
            clang_args.extend(['-o', str(output_path), str(src_path)])
            
        elif module_backend == Backend.MLIR:
            # MLIR path: NIR → MLIR → mlir-opt → LLVM IR → clang
            if args.verbose:
                print(f"[INFO] Generating MLIR...")
            from noodlecore.nir.mlir_generator import MLIRGenerator
            mlir_gen = MLIRGenerator()
            mlir_text = mlir_gen.generate(nir_module)
            
            with tempfile.NamedTemporaryFile(mode='w', suffix='.mlir', delete=False) as f:
                f.write(mlir_text)
                mlir_path = Path(f.name)
            
            mlir_bin = os.environ.get('MLIR_BIN', '/usr/local/opt/llvm/bin')
            mlir_opt = os.path.join(mlir_bin, 'mlir-opt')
            mlir_translate = os.path.join(mlir_bin, 'mlir-translate')
            
            if not os.path.exists(mlir_opt):
                print(f"[ERROR] mlir-opt not found at {mlir_opt}", file=sys.stderr)
                return 1
            
            if args.verbose:
                print(f"[INFO] Lowering MLIR → LLVM IR...")
            
            # Lower: affine → scf → cf → memref → LLVM IR
            lower_cmd = (
                f"{mlir_opt} {mlir_path} "
                f"--lower-affine --convert-scf-to-cf --canonicalize --cse "
                f"--finalize-memref-to-llvm "
                f"--convert-arith-to-llvm --convert-cf-to-llvm --convert-index-to-llvm "
                f"--convert-func-to-llvm --reconcile-unrealized-casts | "
                f"{mlir_translate} --mlir-to-llvmir"
            )
            lower_result = subprocess.run(
                ['bash', '-c', lower_cmd], capture_output=True, text=True
            )
            
            if lower_result.returncode != 0:
                print(f"[ERROR] MLIR lowering failed:", file=sys.stderr)
                print(lower_result.stderr, file=sys.stderr)
                mlir_path.unlink()
                return 1
            
            # Write lowered LLVM IR, strip samesign for Apple clang compat
            llvm_ir = lower_result.stdout.replace('samesign ', '')
            
            # Generate malloc_N stubs for memref.alloc lowered calls
            import re as _re
            malloc_stubs = ""
            for m in sorted(set(_re.findall(r'@malloc_(\d+)', llvm_ir))):
                malloc_stubs += (
                    f"define ptr @malloc_{m}(i64 %sz) {{\n"
                    f"  %p = call ptr @malloc(i64 %sz)\n"
                    f"  ret ptr %p\n"
                    f"}}\n"
                )
            if malloc_stubs:
                # Need libc malloc declaration (ptr return type)
                if 'declare ptr @malloc' not in llvm_ir:
                    malloc_stubs = "declare ptr @malloc(i64)\n" + malloc_stubs
                llvm_ir = llvm_ir + "\n" + malloc_stubs
            
            with tempfile.NamedTemporaryFile(mode='w', suffix='.ll', delete=False) as f:
                f.write(llvm_ir)
                ll_path = Path(f.name)
            mlir_path.unlink()
            
            opt_level = f"-O{args.opt_level}"
            clang_args = [_cc, opt_level, '-march=native',
                          '-D_GNU_SOURCE',
                          '-o', str(output_path), str(ll_path)]
            if lto_flag:
                clang_args.append('-flto')
            src_path = ll_path  # for cleanup
            
        else:
            # LLVM direct path: NIR → LLVM IR → clang (with alwaysinline runtime)
            if args.verbose:
                print(f"[INFO] Generating LLVM IR...")
            
            # Run inlining analysis and pass to generator
            from noodlecore.nir.inlining_pass import analyze_inlining
            inline_profiles = analyze_inlining(nir_module)
            if args.verbose and inline_profiles:
                for name, p in inline_profiles.items():
                    if p.decision.value != 'skip':
                        print(f"         inline: {name:15s} → {p.decision.value:15s} ({p.reason})")
            
            from noodlecore.nir.llvm_generator import LLVMIRGenerator
            gen = LLVMIRGenerator()
            llvm_ir = gen.generate(nir_module, inline_profiles=inline_profiles)
            
            # internal-ref debug-hulp: echte build-IR wegschrijven
            # (env-gegardeerd; geen effect op normale builds)
            _dump_ir_path = os.environ.get('NC_DUMP_IR')
            if _dump_ir_path:
                Path(_dump_ir_path).write_text(llvm_ir, encoding='utf-8')
                if args.verbose:
                    print(f"[INFO] NC_DUMP_IR: LLVM IR naar "
                          f"{_dump_ir_path}")
            
            # Apply inline caching (if available)
            if getattr(args, 'inline_cache', False) and not getattr(args, 'no_inline_cache', False):
                try:
                    from noodlecore.nir.inline_cache_optimizer import optimize_llvm_ir
                    llvm_ir, ic_summary = optimize_llvm_ir(llvm_ir)
                    if args.verbose:
                        print(f"[INFO] Inline cache optimization: {ic_summary}")
                except ImportError:
                    if args.verbose:
                        print(f"[INFO] Inline cache optimizer not available, skipping")
            
            with tempfile.NamedTemporaryFile(mode='w', suffix='.ll', delete=False) as f:
                f.write(llvm_ir)
                src_path = Path(f.name)
            
            opt_level = f"-O{args.opt_level}"
            clang_args = [_cc, opt_level, '-march=native']
            if lto_flag:
                clang_args.append('-flto')
            
            # -- PGO: Profile-Guided Optimization --
            pgo_generate = getattr(args, 'pgo_generate', False)
            pgo_use_path = getattr(args, 'pgo_use', None)
            
            if pgo_generate:
                # Instrument LLVM IR with NC call counters
                from noodlecore.nir.pgo import instrument_llvm_ir
                func_names = [f.name for f in nir_module.functions if f.name != 'main']
                llvm_ir = instrument_llvm_ir(llvm_ir, func_names)
                # Rewrite file with instrumented IR
                src_path.unlink()
                with tempfile.NamedTemporaryFile(mode='w', suffix='.ll', delete=False) as f:
                    f.write(llvm_ir)
                    src_path = Path(f.name)
                # clang PGO instrumentation
                pgo_dir = os.path.join(os.path.dirname(str(output_path)), '.pgo_data')
                clang_args.extend([f'-fprofile-generate={pgo_dir}'])
                if args.verbose:
                    print(f"[INFO] PGO: instrumented {len(func_names)} functions")
                    print(f"[INFO] PGO: clang profile data → {pgo_dir}")
                # Switch to Homebrew clang for PGO format compatibility
                from noodlecore.nir.pgo import get_homebrew_clang
                hb_clang = get_homebrew_clang()
                if hb_clang:
                    clang_args[0] = hb_clang
                    if args.verbose:
                        print(f"[INFO] PGO: using Homebrew clang ({hb_clang})")
            
            elif pgo_use_path:
                # Read NC profile and feed into InliningPass
                from noodlecore.nir.pgo import read_nc_profile, merge_profile_into_inlining
                
                # Determine profile type
                if pgo_use_path.endswith('.profdata'):
                    # clang profdata — use directly
                    clang_args.append(f'-fprofile-use={pgo_use_path}')
                    from noodlecore.nir.pgo import get_homebrew_clang
                    hb_clang = get_homebrew_clang()
                    if hb_clang:
                        clang_args[0] = hb_clang
                    if args.verbose:
                        print(f"[INFO] PGO: using clang profile {pgo_use_path}")
                else:
                    # NC profile (.ncprofile.txt)
                    nc_counts = read_nc_profile(pgo_use_path)
                    if nc_counts:
                        # Re-analyze inlining with real data
                        from noodlecore.nir.inlining_pass import analyze_inlining
                        fresh_profiles = analyze_inlining(nir_module)
                        updated = merge_profile_into_inlining(fresh_profiles, nc_counts)
                        # Regenerate LLVM IR with updated inline decisions
                        from noodlecore.nir.llvm_generator import LLVMIRGenerator
                        gen_pgo = LLVMIRGenerator()
                        llvm_ir = gen_pgo.generate(nir_module, inline_profiles=updated)
                        src_path.unlink()
                        with tempfile.NamedTemporaryFile(mode='w', suffix='.ll', delete=False) as f:
                            f.write(llvm_ir)
                            src_path = Path(f.name)
                        if args.verbose:
                            print(f"[INFO] PGO: loaded {len(nc_counts)} function counts")
                            for name, p in updated.items():
                                if p.decision.value != 'skip':
                                    print(f"         {name:15s} freq={p.estimated_frequency:>10,} → {p.decision.value}")
                    else:
                        if args.verbose:
                            print(f"[WARN] PGO: no profile found at {pgo_use_path}")
            
            # Link NC runtime: LLVM inline for zero-overhead memory ops,
            # PLUS string/float helpers (only for LLVM path — no duplicates with .ll)
            runtime_ll = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_inline.ll'
            runtime_c = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_min.c'
            runtime_str = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_strings.c'
            if runtime_ll.exists():
                clang_args.append(str(runtime_ll))
                if args.verbose:
                    print(f"[INFO] Linking NC runtime (LLVM inline): {runtime_ll.name}")
                # When LLVM inline is present, use strings-only C runtime (no duplicate symbols)
                if runtime_str.exists():
                    clang_args.append(str(runtime_str))
                    if args.verbose:
                        print(f"[INFO] Linking NC runtime (strings): {runtime_str.name}")
            elif runtime_c.exists():
                clang_args.append(str(runtime_c))
                if args.verbose:
                    print(f"[INFO] Linking NC runtime (C): {runtime_c.name}")
            # internal-ref (LLVM-route): nc_http_* externs -> nc_runtime_http.c
            # meelinken — zelfde additieve detectie als de C-route. De
            # LLVM-route heeft geen c_code; scan NIR-instructies.
            _uses_http_llvm = False
            for _fn in nir_module.functions:
                for _blk in _fn.blocks:
                    for _ins in _blk.instructions:
                        if 'nc_http_' in str(_ins):
                            _uses_http_llvm = True
                            break
            if _uses_http_llvm:
                _rt_http = Path(__file__).parent.parent / 'runtime' / \
                    'nc_runtime_http.c'
                if _rt_http.exists():
                    clang_args.append(str(_rt_http))
                    if args.verbose:
                        print("[INFO] internal-ref LLVM-route: linking "
                              "nc_runtime_http.c (HTTP client runtime)")
            
            # internal-ref link-stap 1 (LLVM-direct route): NDB C-helpers
            # meelinken bij ndb-gebruik — zelfde set als de C-route hierboven
            # (zie analyse docs/NOO1259_LLVM_LINK_ANALYSE.md). Zonder deze
            # helpers: 393/490 undefined symbols op de link-stap.
            uses_ndb_llvm = False
            _ndb_static_modules = False
            for _fn in nir_module.functions:
                for _blk in _fn.blocks:
                    for _ins in _blk.instructions:
                        if 'ndb_' in str(_ins).lower():
                            uses_ndb_llvm = True
                            break
                    if uses_ndb_llvm:
                        break
                if uses_ndb_llvm:
                    break
            if uses_ndb_llvm:
                _stdlib = Path(__file__).resolve().parents[2] / 'stdlib_nc'
                if not _stdlib.exists():
                    _stdlib = Path(__file__).resolve().parents[3] / 'src' / 'stdlib_nc'
                _rt_dir = Path(__file__).parent.parent / 'runtime'
                for f in ('-Wno-int-conversion', '-std=gnu11', '-fcommon',
                          '-fwrapv'):
                    if f not in clang_args:
                        clang_args.append(f)
                # bytecode_stubs.c weglaten: deelt __nc_string_concat/
                # __nc_string_equals met de altijd-gelinkte runtime.
                _helper_files = [
                    _stdlib / 'ndb_fast_stubs.c',
                    _stdlib / 'ndb_noo658_stubs.c',
                    # internal-ref (15nov): executor linkt ndb_vec_join_count*/
                    # ndb1492_cj2_mark uit deze C-helpers (dylib-pariteit,
                    # runtime_c_files in ndb_build_dylib.py 496-498).
                    _stdlib / 'ndb_join_count.c',
                    _stdlib / 'ndb_join_count2.c',
                    _stdlib / 'ndb_vectorized.c',
                    _stdlib / 'ndb_columnar.c',
                    _stdlib / 'noodledb_jit.c',
                    _stdlib / 'ndb_parallel.c',
                    _stdlib / 'ndb_gpu.c',
                    _stdlib / 'ndb_security.c' if sys.platform == 'darwin' else _stdlib / 'ndb_security_linux.c',
                    _stdlib / 'ndb_vector_group.c',
                    # internal-ref (30dec, NOO-4133): bench-externs provider
                    # (ndb_bench_now/print/print_int/strlen/build_insert_sql/
                    # build_select_pk) — zonder deze file linkt elke
                    # noodledb_bench*.nc-bank niet (publiek gat: provider
                    # bestond alleen intern).
                    _rt_dir / 'noodledb_bench_c.c',
                    _rt_dir / 'noodledb_stensor.c',
                    _rt_dir / 'noodledb_tensor.c',
                    _rt_dir / 'noodledb_vector.c',
                    _rt_dir / 'nc_runtime_prims.c',
                    _rt_dir / 'nc_llvm_ndb_shim.c',
                ]
                for _h in _helper_files:
                    if _h.exists() and str(_h) not in clang_args:
                        clang_args.append(str(_h))
                        if args.verbose:
                            print(f"[INFO] Linking NDB helper: {_h.name}")
                
                # internal-ref link-stap 2b: cross-module .nc-externs meelinken.
                # Detectie op de IR zelf (declare zonder define met NDB-prefix);
                # bij include van noodledb_sql_api(.nc) is dat het geval.
                import re as _re2b
                if _ndb_ir_needs_modules(llvm_ir):
                    _repo_root_2b = _ndb_repo_root(_stdlib)
                    _mod_objs = _ndb_build_module_objs(
                        _stdlib, _repo_root_2b, _cc, args.verbose)
                    for _o in _mod_objs:
                        if _o not in clang_args:
                            clang_args.append(_o)
                    if args.verbose and _mod_objs:
                        print(f"[INFO] Linking NDB cross-modules: "
                              f"{len(_mod_objs)} .o's")
                    _ndb_static_modules = bool(_mod_objs)
                    
                    # internal-ref: de module-.o's callen ndb_db_* (bridge.c)
                    # en noodledb_v2store gebruikt de v2-transient-runtime.
                    # Deze C-bestanden HOREN WEL in de exe: zonder hen
                    # bleven 11 NDB-symbolen undefined en resolveten ze runtime
                    # tegen de STALE libnoodledb_noo38.dylib (install-name
                    # /tmp/libnoodledb_noo38.dylib, overgenomen van de
                    # oude libnoodledb_sql.dylib) -> gemengde engine-
                    # domeinen -> free()-SEGV in ndb_warmup_churn bij
                    # default eager-warmup. Statisch meelinken = zelfde
                    # build als de exe, geen dylib-mix meer.
                    _v2_dir_1410 = None
                    for _cand1410 in (
                            _repo_root_2b / 'noodle-core' / 'src' / 'noodledb_v2',
                            _repo_root_2b.parent / 'noodle-core' / 'src' / 'noodledb_v2',
                            _repo_root_2b / 'src' / 'noodledb_v2'):
                        if (_cand1410 / 'noodledb_runtime.h').exists():
                            _v2_dir_1410 = _cand1410
                            break
                    if _v2_dir_1410 is not None:
                        _inc1410 = f'-I{_v2_dir_1410}'
                        if _inc1410 not in clang_args:
                            clang_args.append(_inc1410)
                        # Volledige v2-set (pariteit met scripts/
                        # ndb_build_dylib.py): runtime alleen is niet
                        # genoeg — runtime.c callt de v1-engine-API
                        # (_ndb_init/_ndb_hash/_ndb_transient_*) uit
                        # noodledb_v2.c; phase2/3/4/6 + sort + nc_nbf
                        # horen bij die set. Bridge (ndb_db_*) staat in
                        # de runtime-dir, niet in v2.
                        _v2_set_1410 = (
                            'noodledb_runtime.c', 'noodledb_v2.c',
                            'noodledb_sort.c', 'noodledb_v2_phase2.c',
                            'noodledb_v2_phase3.c', 'noodledb_v2_phase4.c',
                            'noodledb_v2_phase6.c', 'nc_nbf.c')
                        for _c1410 in _v2_set_1410:
                            _p1410 = _v2_dir_1410 / _c1410
                            if _p1410.exists() and str(_p1410) not in clang_args:
                                clang_args.append(str(_p1410))
                        _bridge1410 = (_rt_dir / 'noodledb_bridge.c')
                        if _bridge1410.exists() and str(_bridge1410) not in clang_args:
                            clang_args.append(str(_bridge1410))
                        if args.verbose:
                            print(f"[INFO] internal-ref: v2-runtime + bridge "
                                  f"statisch gelinkt ({len(_v2_set_1410)} v2-C "
                                  f"+ bridge)")
                    
                    # internal-ref runtime-dedup: nc_runtime_min.c deelt 8
                    # runtime-symbolen (__nc_throw, nc_strequals,
                    # nc_int_to_float, nc_time_ms, ...) met de NDB-shim
                    # (nc_llvm_ndb_shim.c). Bij actieve NDB-modules min.c
                    # uit de link laten; shim + nc_runtime_prims.c dekken
                    # de runtime-symbolen (bewezen 18okt: 0 undefined).
                    if _mod_objs:
                        # internal-ref (15nov): nc_runtime_strings.c gefilterd
                        # doorlinken — de shim definieert print_*/length/
                        # alloc/string_equals al (11 dups, build9), maar
                        # printf_int & co. wonen alléén in strings.c
                        # (build10: '_printf_int' undefined). Filter de
                        # dubbele defs eruit i.p.v. heel het bestand.
                        _rs_dedup = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_strings.c'
                        _rs_str = str(_rs_dedup)
                        if _rs_str in clang_args:
                            _dup_fns = ['print_str', 'print_nl', 'print_int',
                                        'string_equals', 'length', 'char_at',
                                        'substring', 'alloc', 'set',
                                        '_nc_fcmp_i', 'noodle_alloc']
                            _c_rs = _rs_dedup.read_text()
                            _changed = False
                            for _fn in _dup_fns:
                                # static maken = TU-lokaal: de shim-def wint
                                # op link-niveau, strings.c-hulp blijft lokaal
                                # beschikbaar voor zijn eigen TU (delegeert).
                                for _sig in (f'int64_t {_fn}(',
                                             f'void {_fn}(',
                                             f'char* {_fn}('):
                                    _c_rs = _c_rs.replace(
                                        '\n' + _sig,
                                        '\nstatic ' + _sig)
                                    _changed = True
                            if _changed:
                                with tempfile.NamedTemporaryFile(
                                        mode='w', suffix='.c',
                                        delete=False) as _tf:
                                    _tf.write(_c_rs)
                                clang_args[clang_args.index(_rs_str)] = _tf.name
                                if args.verbose:
                                    print("[INFO] NDB runtime-dedup: "
                                          "strings.c gefilterd (shim-dups eruit)")
                        # internal-ref (15nov): ook de LLVM-inline-runtime eruit
                        # bij actieve NDB-modules — inline.ll definieert
                        # alloc/noodle_alloc/set die fast_stubs.c/shim ook
                        # leveren (3 dups, build12-bewijs). De C-route
                        # (min.c) werd al gededup't; de ll-route (29okt)
                        # kwam na de internal-ref-dedup en werd nooit meegenomen.
                        # min.c zelf ÉRUIT laten (33 dups met strings.c, b15):
                        # de datetime-buit buildins wonen sinds internal-ref in
                        # het zelfstandige nc_datetime_runtime.c (18 fns,
                        # alleen libc) dat hieronder meegevoegd wordt.
                        for _rt in (str(runtime_c), str(runtime_ll)):
                            if _rt in clang_args:
                                clang_args.remove(_rt)
                                if args.verbose:
                                    print(f"[INFO] NDB runtime-dedup: "
                                          f"{Path(_rt).name} uit link "
                                          f"(shim+prims dekken runtime)")
                        _dt_rt = (Path(__file__).parent.parent / 'runtime'
                                  / 'nc_datetime_runtime.c')
                        if _dt_rt.exists() and str(_dt_rt) not in clang_args:
                            clang_args.append(str(_dt_rt))
                    
                    # internal-ref dedup: als de include-IR string_dup_len zelf
                    # definieert (flat i8* ABI), mogen de C-defs uit
                    # ndb_fast_stubs.c niet dubbel gelinkt worden (bewezen
                    # 18okt: link_full4 2 dups -> link_full5 RC=0 na dedup).
                    _fs = _stdlib / 'ndb_fast_stubs.c'
                    _has_dup = bool(_re2b.search(
                        r'define[^@]*@string_dup_len', llvm_ir))
                    if _has_dup and _fs.exists() and str(_fs) in clang_args:
                        _c_fs = _fs.read_text()
                        if '/* internal-ref: def in inc-IR */' not in _c_fs:
                            _c_fs = _c_fs.replace(
                                'int64_t string_dup_len(int64_t src, '
                                'int64_t len) {',
                                'int64_t string_dup_len(int64_t src, '
                                'int64_t len); '
                                '/* internal-ref: def in inc-IR */\n#if 0\n'
                                'int64_t string_dup_len(int64_t src, '
                                'int64_t len) {', 1)
                            _c_fs = _c_fs.replace(
                                'int64_t string_n_equals(int64_t a, '
                                'int64_t b, int64_t len) { if (!a || !b) '
                                'return 0; const char* pa = '
                                '(const char*)(intptr_t)a; const char* pb = '
                                '(const char*)(intptr_t)b; '
                                'for (int64_t i = 0; i < len; i++) '
                                '{ if (pa[i] != pb[i]) return 0; } '
                                'return 1; }',
                                '#endif /* internal-ref */', 1)
                            with tempfile.NamedTemporaryFile(
                                    mode='w', suffix='.c',
                                    delete=False) as _tf:
                                _tf.write(_c_fs)
                                _fs_dedup = Path(_tf.name)
                            clang_args[clang_args.index(str(_fs))] = \
                                str(_fs_dedup)
                            if args.verbose:
                                print("[INFO] NDB dedup: "
                                      "ndb_fast_stubs.c string_dup_len/"
                                      "string_n_equals defs uitgeschakeld "
                                      "(gedefinieerd in inc-IR)")
            
            # internal-ref: nc_mgpu_* calls -> link multi-GPU bridge +
            # dispatcher in de exe (C-ABI int64). Backends (.so/.dll)
            # worden na succesvolle link naast de exe gebouwd.
            if _uses_mgpu:
                _link_mgpu(clang_args, _cc, args.verbose, _cc_targets_win)

            # Auto-detect and add external library link flags
            # internal-ref: host-libs weglaten bij cross-compile (mingw)
            link_flags = [] if _cc_targets_win else _get_nc_link_flags()
            # internal-ref: bij actieve statische NDB-module-route is
            # -lnoodledb_sql actief schadelijk: de libnoodledb_sql.dylib
            # in stdlib_nc heeft een STALE install-name (/tmp/libnoodledb_
            # noo38.dylib) die in de exe terechtkomt; alle NDB-symbolen
            # zitten al statisch in de exe. De stale dylib mag nooit een
            # fallback worden voor ontbrekende symbolen (bewezen 18okt:
            # 11 symbolen resolveden tegen de oude engine -> free-SEGV).
            if _ndb_static_modules:
                # -lnoodledb_sql + bijbehorende -L en -rpath voor stdlib_nc
                # weg (dezelfde block-bron in nc_link_config.toml); andere
                # libs (ssh2/zip/openssl) blijven ongemoeid.
                _ndb_L = '-L<repo-root>/noodle-lang/src/stdlib_nc'
                _ndb_rp = '-Wl,-rpath,<repo-root>/noodle-lang/src/stdlib_nc'
                link_flags = [f for f in link_flags
                              if f not in ('-lnoodledb_sql', _ndb_L, _ndb_rp)]
                if args.verbose:
                    print("[INFO] internal-ref: -lnoodledb_sql uit link "
                          "(statische NDB-modules actief)")
            if link_flags:
                clang_args.extend(link_flags)
                if args.verbose:
                    print(f"[INFO] Auto-link flags: {' '.join(link_flags[:8])}...")
            
            clang_args.extend(['-o', str(output_path), str(src_path)])
        
        if args.verbose:
            if lto_flag:
                print(f"[INFO] LTO enabled (cross-module inlining)")
            print(f"[INFO] Running: {' '.join(clang_args)}")
        
        # internal-ref giant-IR two-step: Apple clang 17 frontend SEGV't op
        # -O1/-O2 bij enorme include-IR (346k regels / 14MB .ll; bewezen
        # 18okt: -O2 SEGV 3/3 deterministisch, -O0 compileert OK).
        # Grote IR vooraf apart naar .o compileren (op -O0) en dat linken.
        _giant_o = None
        if len(clang_args) > 1 and str(clang_args[-1]).endswith('.ll'):
            try:
                if os.path.getsize(clang_args[-1]) > 4 * 1024 * 1024:
                    _giant_o = clang_args[-1] + '.o'
                    _pre = subprocess.run(
                        [_cc, '-O0', '-w', '-c', clang_args[-1],
                         '-o', _giant_o],
                        capture_output=True, text=True)
                    if _pre.returncode == 0:
                        if args.verbose:
                            print(f"[INFO] internal-ref giant-IR two-step: "
                                  f"IR vooraf gecompileerd (-O0) naar "
                                  f"{os.path.basename(_giant_o)}")
                        clang_args[-1] = _giant_o
                    else:
                        if args.verbose:
                            print(f"[WARN] giant-IR precompile faalde, "
                                  f"val terug op directe link: "
                                  f"{_pre.stderr[-200:]}")
                        _giant_o = None
            except OSError:
                _giant_o = None
        
        # Compile to native
        result = subprocess.run(clang_args, capture_output=True, text=True)
        
        # Cleanup temp file
        src_path.unlink()
        # internal-ref: dedup-fast_stubs tempfile opruimen (delete=False)
        _dedup_tmp = locals().get('_fs_dedup')
        if _dedup_tmp is not None:
            try:
                Path(_dedup_tmp).unlink(missing_ok=True)
            except OSError:
                pass

        if result.returncode != 0:
            # If C-transpiler fails (e.g. missing runtime symbols), fall back to LLVM
            if module_backend == Backend.C and backend_choice == 'adaptive':
                if args.verbose:
                    print(f"[WARN] C backend failed, falling back to LLVM...")
                module_backend = Backend.LLVM
                # Re-enter the LLVM path
                from noodlecore.nir.inlining_pass import analyze_inlining as _ai
                from noodlecore.nir.llvm_generator import LLVMIRGenerator as _LG
                _profs = _ai(nir_module)
                llvm_ir = _LG().generate(nir_module, inline_profiles=_profs)
                with tempfile.NamedTemporaryFile(mode='w', suffix='.ll', delete=False) as f:
                    f.write(llvm_ir)
                    src_path = Path(f.name)
                runtime_ll = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_inline.ll'
                runtime_str = Path(__file__).parent.parent / 'runtime' / 'nc_runtime_strings.c'
                clang_args = [_cc, f"-O{args.opt_level}", '-march=native',
                              str(runtime_ll) if runtime_ll.exists() else '',
                              str(runtime_str) if runtime_str.exists() else '',
                              '-o', str(output_path), str(src_path)]
                if lto_flag:
                    clang_args.append('-flto')
                clang_args = [a for a in clang_args if a]  # remove empty
                # internal-ref: ook de LLVM-fallback-pad moet de multi-GPU
                # bridge linken bij nc_mgpu_*-gebruik (de C-fallback
                # draait met een verse clang_args zonder runtime-links).
                if _uses_mgpu:
                    _link_mgpu(clang_args, _cc, args.verbose,
                               _cc_targets_win)
                # internal-ref fix: de LLVM-fallback linkde noch de GPU-runtime
                # (nc_hal_* externs uit de .nc source) noch nc_time_ms
                # (zit alleen in nc_runtime_min.c, niet in inline.ll/
                # strings.c). Zelfde weak-shim als mixed-mode + hal-
                # runtime (CUDA op Linux, Metal op macOS). Link de hal-
                # runtime zodra de IR nc_hal_ symbolen referenced — ook
                # bij een non-HAL build van een hal_e2e-bestand (de
                # externs zitten dan in de bron, niet in wrappers).
                _shim2_path = Path(tempfile.gettempdir()) / 'nc_llvm_fb_shim.c'
                _shim2_path.write_text(
                    '#include <time.h>\n'
                    '#include <stdint.h>\n'
                    '__attribute__((weak)) int64_t nc_time_ms(void) {\n'
                    '    struct timespec ts;\n'
                    '    clock_gettime(CLOCK_MONOTONIC, &ts);\n'
                    '    return (int64_t)(ts.tv_sec * 1000LL'
                    ' + ts.tv_nsec / 1000000LL);\n'
                    '}\n')
                _oi0 = clang_args.index('-o')
                clang_args.insert(_oi0, str(_shim2_path))
                if 'nc_hal_' in llvm_ir or gpu_wrapped:
                    _rt2 = Path(__file__).parent.parent / 'runtime'
                    _gbn2 = _gpu_be_name
                    if not _gbn2:
                        _gbn2 = ("gpu-cuda"
                                 if sys.platform.startswith("linux")
                                 else "gpu-metal")
                    _extra_rt = []
                    # internal-ref: -ldl niet op Windows (MinGW; triple-detectie)
                    _ldl2 = [] if (sys.platform.startswith("win") or _cc_targets_win) else ['-ldl']
                    if (_gbn2 == "gpu-cuda"
                            and sys.platform.startswith("linux")):
                        _hcr2 = _rt2 / 'hal_cuda_runtime.c'
                        if _hcr2.exists():
                            _extra_rt = [str(_hcr2)] + _ldl2
                    elif _gbn2 == "gpu-vulkan":
                        _hvr2 = _rt2 / 'hal_vulkan_runtime.c'
                        if _hvr2.exists():
                            _extra_rt = [str(_hvr2)] + _ldl2
                    else:
                        _hmr2 = _rt2 / 'hal_metal_runtime.c'
                        _mb2 = _rt2 / 'metal_bridge.mm'
                        if _hmr2.exists() and _mb2.exists():
                            _extra_rt = [str(_hmr2), str(_mb2),
                                         '-framework', 'Metal',
                                         '-framework', 'Foundation']
                    if _extra_rt:
                        _oi = clang_args.index('-o')
                        clang_args[_oi:_oi] = _extra_rt
                if args.verbose:
                    print("[INFO] LLVM-fallback link args: "
                          + ' '.join(clang_args))
                result = subprocess.run(clang_args, capture_output=True, text=True)
                src_path.unlink()
            
            if result.returncode != 0:
                print(f"[ERROR] Native compilation failed:", file=sys.stderr)
                print(result.stderr, file=sys.stderr)
                return 1
        
        # internal-ref: bij nc_mgpu_*-gebruik de backend-.so's/.dll's naast
        # de exe bouwen (dispatcher dlopen't ze via exec-dir resolve).
        if _uses_mgpu and output_path.exists():
            _build_mgpu_backends(output_path, _cc, args.verbose)
        
        print(f"[OK] Native binary: {output_path} (backend: {module_backend.value})")
        
        # Show size
        if output_path.exists():
            size_kb = output_path.stat().st_size / 1024
            print(f"[INFO] Binary size: {size_kb:.1f} KB")
        
        return 0
        
    except Exception as e:
        print(f"[ERROR] Native build error: {e}", file=sys.stderr)
        if args.verbose:
            import traceback
            traceback.print_exc()
        return 1


def cmd_pgo_profile(args) -> int:
    """Profile NIR file for PGO data collection."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.adapter import adapt_module
    from noodlecore.nir.pgo import PGOProfiler
    
    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1
    
    source = file_path.read_text(encoding="utf-8")
    
    try:
        # Parse source
        parser_module = parse_nir(source)
        
        # Adapt to optimizer AST
        ast_module = adapt_module(parser_module)
        
        # Profile execution
        print(f"[INFO] Profiling {file_path.name}...", file=sys.stderr)
        
        profiler = PGOProfiler(debug=args.verbose)
        result = profiler.run_with_profiling(ast_module, entry_point=args.entry)
        
        # Display profile summary
        profile = profiler.get_profile()
        
        print()
        print("=== PGO Profile Summary ===")
        print(f"  Module: {profile.module_name}")
        print(f"  Total runs: {profile.total_runs}")
        print(f"  Profiling time: {profile.profiling_time_ms:.2f}ms")
        print()
        
        print(f"  Functions profiled: {len(profile.function_profiles)}")
        for func_name, func_profile in profile.function_profiles.items():
            print(f"    @{func_name}:")
            print(f"      Calls: {func_profile.call_count}")
            print(f"      Avg time: {func_profile.average_time_ms:.3f}ms")
            print(f"      Blocks: {len(func_profile.block_profiles)}")
            print(f"      Branches: {len(func_profile.branch_profiles)}")
        
        # Hot/cold analysis
        hot_blocks = profile.get_hot_blocks()
        cold_blocks = profile.get_cold_blocks()
        biased_branches = profile.get_biased_branches()
        
        print()
        print(f"  Hot blocks (>1000 executions): {len(hot_blocks)}")
        if hot_blocks and args.verbose:
            for block in hot_blocks[:5]:
                print(f"    {block.function}:{block.block_label} - {block.execution_count} executions")
        
        print(f"  Cold blocks (<10 executions): {len(cold_blocks)}")
        
        print(f"  Biased branches (>80% one direction): {len(biased_branches)}")
        if biased_branches and args.verbose:
            for branch in biased_branches[:5]:
                direction = "true" if branch.true_probability > 0.5 else "false"
                prob = max(branch.true_probability, branch.false_probability)
                print(f"    {branch.location} - {prob:.1%} {direction}")
        
        # Save profile if output specified
        if args.output:
            profiler.save_profile(args.output)
            print()
            print(f"[OK] Profile saved to: {args.output}")
        
        return 0
        
    except Exception as e:
        print(f"[ERROR] Profiling error: {e}", file=sys.stderr)
        if args.verbose:
            import traceback
            traceback.print_exc()
        return 1


def cmd_pgo_optimize(args) -> int:
    """Optimize NIR file using PGO profile data."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.adapter import adapt_module
    from noodlecore.nir.pgo import PGOOptimizer, PGOProfile
    
    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1
    
    profile_path = Path(args.profile)
    if not profile_path.exists():
        print(f"[ERROR] Profile not found: {profile_path}", file=sys.stderr)
        return 1
    
    source = file_path.read_text(encoding="utf-8")
    
    try:
        # Parse source
        parser_module = parse_nir(source)
        ast_module = adapt_module(parser_module)
        
        # Load profile
        print(f"[INFO] Loading profile from {profile_path}...", file=sys.stderr)
        profile = PGOProfile.load(str(profile_path))
        
        # Optimize
        print(f"[INFO] Optimizing with PGO data...", file=sys.stderr)
        optimizer = PGOOptimizer(debug=args.verbose)
        optimizer.set_profile(profile)
        
        optimized_module, stats = optimizer.optimize(ast_module)
        
        # Display stats
        print()
        print("=== PGO Optimization Stats ===")
        print(f"  Branches optimized: {stats.branches_optimized}")
        print(f"  Blocks reordered: {stats.blocks_reordered}")
        print(f"  Select substitutions: {stats.select_substitutions}")
        print(f"  Cold blocks separated: {stats.cold_blocks_separated}")
        print(f"  Estimated speedup: {stats.estimated_speedup:.1%}")
        print()
        
        # Generate output
        if args.output:
            output_source = generate_optimized_nir(optimized_module)
            output_path = Path(args.output)
            output_path.write_text(output_source, encoding="utf-8")
            print(f"[OK] PGO-optimized NIR written to: {output_path}")
        else:
            print("=== PGO-Optimized NIR ===")
            output_source = generate_optimized_nir(optimized_module)
            print(output_source)
        
        return 0
        
    except Exception as e:
        print(f"[ERROR] PGO optimization error: {e}", file=sys.stderr)
        if args.verbose:
            import traceback
            traceback.print_exc()
        return 1


def cmd_pgo_build(args) -> int:
    """Full PGO build: profile -> optimize -> compile."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.adapter import adapt_module
    from noodlecore.nir.pgo import pgo_pipeline
    from noodlecore.nir.llvm_generator import generate_llvm_ir
    from noodlecore.nir.optimizer import optimize_module
    
    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1
    
    source = file_path.read_text(encoding="utf-8")
    
    try:
        # Parse source
        parser_module = parse_nir(source)
        ast_module = adapt_module(parser_module)
        
        # Determine profile path
        profile_path = args.profile
        if not profile_path:
            profile_path = file_path.with_suffix('.pgo')
        
        print(f"[INFO] Running PGO pipeline for {file_path.name}...", file=sys.stderr)
        
        # Run PGO pipeline
        optimized_module, profile, pgo_stats = pgo_pipeline(
            ast_module,
            profile_path=str(profile_path) if args.save_profile else None,
            save_profile=args.save_profile,
            entry_point=args.entry,
            debug=args.verbose
        )
        
        # Apply standard optimizations
        if args.opt_level > 0:
            print(f"[INFO] Applying standard optimizations (O{args.opt_level})...", file=sys.stderr)
            optimized_module, opt_stats = optimize_module(optimized_module, level=args.opt_level)
        
        # Generate LLVM IR
        print(f"[INFO] Generating LLVM IR...", file=sys.stderr)
        llvm_ir = generate_llvm_ir(optimized_module)
        
        # Display summary
        print()
        print("=== PGO Build Summary ===")
        print(f"  PGO branches optimized: {pgo_stats.branches_optimized}")
        print(f"  PGO blocks reordered: {pgo_stats.blocks_reordered}")
        print(f"  Estimated speedup: {pgo_stats.estimated_speedup:.1%}")
        print()
        
        # Output
        if args.output:
            output_path = Path(args.output)
            output_path.write_text(llvm_ir, encoding="utf-8")
            print(f"[OK] PGO-optimized LLVM IR written to: {output_path}")
        else:
            print(llvm_ir)
        
        if args.save_profile:
            print(f"[OK] Profile saved to: {profile_path}")
        
        return 0
        
    except Exception as e:
        print(f"[ERROR] PGO build error: {e}", file=sys.stderr)
        if args.verbose:
            import traceback
            traceback.print_exc()
        return 1


def cmd_run(args) -> int:
    """Execute NIR file directly."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.interpreter import NIRInterpreter

    file_path = Path(args.file)
    if not file_path.exists():
        print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
        return 1

    source = file_path.read_text(encoding="utf-8")

    # Choose execution mode
    if args.jit:
        return cmd_run_jit(args, source, file_path)
    else:
        return cmd_run_interpreter(args, source, file_path)


# nc-compile command args (add opt_level)
def _add_nc_compile_args(parser):
    parser.add_argument("file", help=".nc file to compile")
    parser.add_argument("--output", "-o", help="Output file for LLVM IR")
    parser.add_argument(
        "--opt-level",
        "-O",
        type=int,
        default=3,
        choices=[0, 1, 2, 3],
        help="Optimization level (0-3, default: 3 for autovectorization)",
    )
    parser.add_argument("--optimize", action="store_true", help="Apply LLVM mem2reg optimization (9x faster)")
    parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")


def cmd_run_interpreter(args, source: str, file_path: Path) -> int:
    """Execute using interpreter."""
    from noodlecore.nir.parser import parse_nir
    from noodlecore.nir.interpreter import NIRInterpreter

    try:
        # Parse source
        module = parse_nir(source)

        # Create interpreter
        interpreter = NIRInterpreter(debug=args.debug)

        # Set entry point if specified
        if args.entry:
            interpreter.entry_point = args.entry

        # Execute
        print(f"[INFO] Executing {file_path.name} (interpreter)...", file=sys.stderr)
        result = interpreter.execute_module(module)

        # Display result
        if result is not None:
            print(f"Result: {result}")
        else:
            print("[OK] Execution completed (no return value)")

        return 0

    except Exception as e:
        print(f"[ERROR] Runtime error: {e}", file=sys.stderr)
        if args.debug or args.verbose:
            import traceback

            traceback.print_exc()
        return 1


def cmd_run_jit(args, source: str, file_path: Path) -> int:
    """Execute using LLVM JIT."""
    try:
        from noodlecore.nir.jit.backend import get_backend
    except ImportError as e:
        print(f"[ERROR] JIT not available: {e}", file=sys.stderr)
        print("[HINT] Install llvmlite: pip install llvmlite>=0.40.0", file=sys.stderr)
        return 1

    try:
        # Get JIT backend
        backend = get_backend(opt_level=args.opt_level, debug=args.debug)

        # Compile
        print(f"[INFO] Compiling {file_path.name} (JIT, O{args.opt_level})...", file=sys.stderr)
        compiled = backend.compile(source, module_name=file_path.stem)

        if not compiled:
            print("[ERROR] No functions compiled", file=sys.stderr)
            return 1

        print(f"[INFO] Compiled {len(compiled)} function(s): {', '.join(compiled.keys())}", file=sys.stderr)

        # Check if entry point exists
        entry = args.entry
        if entry not in compiled:
            print(f"[ERROR] Entry function '{entry}' not found", file=sys.stderr)
            print(f"[HINT] Available: {', '.join(compiled.keys())}", file=sys.stderr)
            return 1

        # Execute
        print(f"[INFO] Executing @{entry}...", file=sys.stderr)
        start = time.time()
        result = backend.call(entry, use_cache=not args.no_cache)
        elapsed = time.time() - start

        # Display result
        if result is not None:
            print(f"Result: {result}")
        else:
            print("[OK] Execution completed (no return value)")
        
        print(f"[INFO] Execution time: {elapsed:.6f}s", file=sys.stderr)

        # Show stats if verbose
        if args.verbose:
            stats = backend.get_stats()
            print("\n=== JIT Stats ===", file=sys.stderr)
            for key, value in stats.items():
                print(f"  {key}: {value}", file=sys.stderr)

        return 0

    except Exception as e:
        print(f"[ERROR] JIT error: {e}", file=sys.stderr)
        if args.debug or args.verbose:
            import traceback

            traceback.print_exc()
        return 1


def cmd_hal(args) -> int:
    """HAL: toon gedetecteerde devices, geregistreerde backends en
    (optioneel, bij .nc bestand) het scheduler-plan per functie.

    Usage:
        python -m noodlecore.nir.cli hal
        python -m noodlecore.nir.cli hal file.nc
    """
    from noodlecore.nir.hal import (
        HALScheduler, HardwareDetector, available_backends, get_backend,
    )

    devices = HardwareDetector.detect_all()
    print("=== NoodleCore HAL — Devices ===")
    for d in devices:
        mem = ""
        if d.memory_bytes:
            mem = f", {d.memory_bytes / (1024**3):.0f} GB"
        cores = f", {d.cores} cores" if d.cores else ""
        print(f"  [{d.kind.upper():4}] {d.name}{cores}{mem}")
        print(f"         backend(s): {', '.join(d.backend_names)}")
        caps = ", ".join(sorted(c.value for c in d.capabilities))
        print(f"         caps: {caps}")
        for k, v in d.details.items():
            if v:
                print(f"         {k}: {v}")

    print("\n=== Registered backends ===")
    for name in available_backends():
        be = get_backend(name)
        if be is None:
            continue
        caps = ", ".join(sorted(c.value for c in be.capabilities))
        print(f"  {name:12} caps: {caps}")

    if getattr(args, "file", None):
        file_path = Path(args.file)
        if not file_path.exists():
            print(f"[ERROR] File not found: {file_path}", file=sys.stderr)
            return 1
        try:
            from noodle_lang.parser_new import parse_source_new as parse_nc
        except ImportError as e:
            print(f"[ERROR] .nc parser not available: {e}", file=sys.stderr)
            return 1
        from noodlecore.nir.nc_to_nir import NCToNIRConverter

        source = _resolve_includes(file_path.read_text(encoding="utf-8"),
                                   file_path)
        _conv = NCToNIRConverter()
        _conv.build_line_file_map(source, str(file_path))  # internal-ref: priv-veld-check
        nir_module = _conv.convert(parse_nc(source))

        sched = HALScheduler(devices=devices)
        plan = sched.schedule_module(nir_module)
        print(f"\n=== HAL schedule: {file_path.name} ===")
        for fname, (be, reason) in plan.items():
            print(f"  {fname}: {be.name:12} ({reason})")

        if getattr(args, "bench", False):
            rc = _hal_bench(args, file_path, sched)
            if rc != 0:
                return rc
    return 0


def _hal_bench(args, file_path: Path, sched) -> int:
    """internal-ref: meet module wall-time per cpu-backend en sla het op in
    de persistente benchmark-cache.

    Per backend: native-build met --backend <c|llvm> + 3 runs (mediaan).
    Cache-key: "module/<naam>" onder de host-CPU-signature — schedule()
    kijkt eerst naar per-func keys, module-keys dienen als bewijs/data
    voor toekomstige per-func splits.
    """
    import statistics
    runs = max(1, int(getattr(args, "runs", 3)))
    repo = Path(__file__).resolve().parents[3]
    # -m noodlecore... vanaf repo-root: src moet op sys.path staan
    # (pip-installed omgeving heeft dat vanzelf; source-checkouts niet).
    env = dict(os.environ)
    src = repo / "src"
    if src.is_dir() and str(src) not in env.get("PYTHONPATH", ""):
        env["PYTHONPATH"] = str(src) + (
            os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    results = {}
    for be_name in ("cpu-c", "cpu-llvm"):
        out = Path(tempfile.gettempdir()) / f"hal_bench_{be_name}"
        t0 = time.time()
        b = subprocess.run(
            [sys.executable, "-m", "noodlecore.nir.cli", "native-build",
             str(file_path), "--backend",
             "c" if be_name == "cpu-c" else "llvm",
             "-o", str(out)],
            capture_output=True, text=True, timeout=600, cwd=str(repo),
            env=env,
        )
        build_t = time.time() - t0
        if b.returncode != 0:
            print(f"  [bench] {be_name}: build FAALDE:\n"
                  f"{b.stderr[-500:]}", file=sys.stderr)
            continue
        times = []
        for _ in range(runs):
            t0 = time.time()
            r = subprocess.run([str(out)], capture_output=True,
                               text=True, timeout=120)
            times.append(time.time() - t0)
            if r.returncode != 0:
                print(f"  [bench] {be_name}: run crash:\n{r.stderr[-300:]}",
                      file=sys.stderr)
                times = []
                break
        if not times:
            continue
        med = statistics.median(times)
        results[be_name] = med
        print(f"  [bench] {be_name}: median {med:.3f}s "
              f"({runs} runs, build {build_t:.1f}s)")

    if not results:
        print("[bench] GEEN resultaten — niets opgeslagen",
              file=sys.stderr)
        return 1
    best = sorted(results.items(), key=lambda kv: (kv[1], kv[0]))[0][0]
    sched.record_benchmark(f"module/{file_path.name}", best,
                           results[best])
    print(f"  [bench] beste: {best} ({results[best]:.3f}s) — "
          f"opgeslagen in {sched.bench_cache.path}")
    return 0


def main() -> int:
    """Main entry point for the NIR CLI."""
    parser = argparse.ArgumentParser(
        prog="nir", description="NIR - Noodle Intermediate Representation CLI tool"
    )

    subparsers = parser.add_subparsers(dest="command", help="Available commands")

    # === parse command ===
    parse_parser = subparsers.add_parser("parse", help="Parse NIR file and show AST")
    parse_parser.add_argument("file", help="NIR file to parse")
    parse_parser.add_argument(
        "--tokens", "-t", action="store_true", help="Show tokens before parsing"
    )
    parse_parser.add_argument("--json", "-j", action="store_true", help="Output as JSON")
    parse_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    parse_parser.set_defaults(func=cmd_parse)

    # === optimize command ===
    opt_parser = subparsers.add_parser("optimize", help="Optimize NIR file")
    opt_parser.add_argument("file", help="NIR file to optimize")
    opt_parser.add_argument("--output", "-o", help="Output file for optimized NIR")
    opt_parser.add_argument(
        "--level",
        "-O",
        type=int,
        default=2,
        choices=[0, 1, 2, 3],
        help="Optimization level (0-3, default: 2)",
    )
    opt_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    opt_parser.set_defaults(func=cmd_optimize)

    # === compile command ===
    compile_parser = subparsers.add_parser("compile", help="Compile NIR file to LLVM IR")
    compile_parser.add_argument("file", help="NIR file to compile")
    compile_parser.add_argument("--output", "-o", help="Output file for LLVM IR")
    compile_parser.add_argument(
        "--optimize",
        action="store_true",
        default=True,
        help="Run optimization passes (default: True)",
    )
    compile_parser.add_argument(
        "--no-optimize", action="store_true", help="Skip optimization passes"
    )
    compile_parser.add_argument(
        "--opt-level",
        "-O",
        type=int,
        default=2,
        choices=[0, 1, 2, 3],
        help="Optimization level (0-3, default: 2)",
    )
    compile_parser.add_argument(
        "--inline-cache", action="store_true", default=True,
        help="Enable inline caching and block layout optimization (default: on)"
    )
    compile_parser.add_argument(
        "--no-inline-cache", action="store_true",
        help="Disable inline caching and block layout optimization"
    )
    compile_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    compile_parser.set_defaults(func=cmd_compile)

    # === run command ===
    run_parser = subparsers.add_parser("run", help="Execute NIR file directly")
    run_parser.add_argument("file", help="NIR file to execute")
    run_parser.add_argument(
        "--entry", "-e", default="main", help="Entry point function (default: main)"
    )
    run_parser.add_argument("--debug", "-d", action="store_true", help="Enable debug output")
    run_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    run_parser.add_argument(
        "--jit", 
        action="store_true", 
        help="Use LLVM JIT compiler (default: interpreter)"
    )
    run_parser.add_argument(
        "--opt-level",
        "-O",
        type=int,
        default=2,
        choices=[0, 1, 2, 3],
        help="JIT optimization level (0-3, default: 2)"
    )
    run_parser.add_argument(
        "--no-cache",
        action="store_true",
        help="Disable JIT result caching"
    )
    run_parser.set_defaults(func=cmd_run)

    # === nc-compile command ===
    nc_compile_parser = subparsers.add_parser(
        "nc-compile", help="Compile .nc file to LLVM IR (via NIR)"
    )
    nc_compile_parser.add_argument("file", help=".nc file to compile")
    nc_compile_parser.add_argument("--output", "-o", help="Output file for LLVM IR")
    nc_compile_parser.add_argument(
        "--optimize",
        action="store_true",
        help="Apply mem2reg optimization for better performance"
    )
    nc_compile_parser.add_argument(
        "--opt-level",
        "-O",
        type=int,
        default=0,
        choices=[0, 1, 2, 3],
        help="Optimization level (0-3, default: 0, currently unused)",
    )
    nc_compile_parser.add_argument(
        "--inline-cache", action="store_true", default=False,
        help="Enable inline caching and block layout optimization"
    )
    nc_compile_parser.add_argument(
        "--no-inline-cache", action="store_true",
        help="Disable inline caching and block layout optimization"
    )
    nc_compile_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    nc_compile_parser.set_defaults(func=cmd_nc_compile)

    # === hal command ===
    hal_parser = subparsers.add_parser(
        "hal", help="Show detected hardware + HAL backend schedule"
    )
    hal_parser.add_argument(
        "file", nargs="?", default=None,
        help="Optional .nc file: show HAL schedule per function"
    )
    hal_parser.add_argument(
        "--bench", action="store_true",
        help="Meet module wall-time per cpu-backend (build+run) en sla "
             "op in de persistente benchmark-cache "
             "(~/.noodle/hal_benchmarks.json)"
    )
    hal_parser.add_argument(
        "--runs", type=int, default=3,
        help="Aantal runs per backend bij --bench (default 3, mediaan)"
    )
    hal_parser.set_defaults(func=cmd_hal)

    # === native-build command ===
    native_build_parser = subparsers.add_parser(
        "native-build", help="Build native executable from .nc file with adaptive backend selection"
    )
    native_build_parser.add_argument("file", help=".nc file to build")
    native_build_parser.add_argument("--output", "-o", help="Output executable file")
    native_build_parser.add_argument(
        "--emit-c",
        metavar="PATH",
        help="internal-ref: gegenereerde C-code bewaren naar PATH (debug/cross-compile)",
    )
    native_build_parser.add_argument(
        "--backend",
        choices=["adaptive", "c", "llvm", "mlir"],
        default="adaptive",
        help="Backend: adaptive (default, picks best per-function), c, llvm, or mlir",
    )
    native_build_parser.add_argument(
        "--opt-level",
        "-O",
        type=int,
        default=2,
        choices=[0, 1, 2, 3],
        help="Optimization level (0-3, default: 2)",
    )
    native_build_parser.add_argument(
        "--lto",
        action="store_true",
        help="Enable Link-Time Optimization (10-20%% speedup)",
    )
    native_build_parser.add_argument(
        "--hal", action="store_true",
        help="Use HAL scheduler (hardware detection + caps) for backend "
             "selection instead of static heuristic (internal-ref)"
    )
    native_build_parser.add_argument(
        "--hal-force-gpu", action="store_true",
        help="HAL: forceer gpu-metal voor alle MSL-translatable kernels, "
             "ook reduce (fase 3c default: reduce->CPU wegens upload-"
             "kost; expliciete override voor GPU-resident scenario's)"
    )
    native_build_parser.add_argument(
        "--hal-chain", action="store_true",
        help="HAL fase 4 (internal-ref): laat de scheduler keten-optimale "
             "keuzes maken voor modules die nc_hal_pin gebruiken — "
             "reduce-kernels met GPU-resident input gaan naar gpu-metal "
             "(pool-pad: geen upload/readback). Impliceert --hal."
    )
    native_build_parser.add_argument(
        "--omp", action="store_true",
        help="internal-ref: OpenMP parallel for + reduction voor canonical "
             "while-loops in de C-backend (multi-core). Impliceert "
             "--backend c."
    )
    native_build_parser.add_argument(
        "--inline-cache", action="store_true", default=True,
        help="Enable inline caching and block layout optimization (default: on)"
    )
    native_build_parser.add_argument(
        "--no-inline-cache", action="store_true",
        help="Disable inline caching and block layout optimization"
    )
    native_build_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    native_build_parser.add_argument(
        "--pgo-generate", action="store_true",
        help="Instrument binary for profile collection (run it, then rebuild with --pgo-use)"
    )
    native_build_parser.add_argument(
        "--pgo-use", metavar="PROFILE",
        help="Rebuild with PGO data (.ncprofile.txt or .profdata path)"
    )
    native_build_parser.set_defaults(func=cmd_native_build)

    # === pgo-profile command ===
    pgo_profile_parser = subparsers.add_parser(
        "pgo-profile", help="Profile NIR file for PGO data collection"
    )
    pgo_profile_parser.add_argument("file", help="NIR file to profile")
    pgo_profile_parser.add_argument(
        "--output", "-o", help="Output file for PGO profile (.pgo)"
    )
    pgo_profile_parser.add_argument(
        "--entry", "-e", default="main", help="Entry point function (default: main)"
    )
    pgo_profile_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    pgo_profile_parser.set_defaults(func=cmd_pgo_profile)

    # === pgo-optimize command ===
    pgo_opt_parser = subparsers.add_parser(
        "pgo-optimize", help="Optimize NIR file using PGO profile data"
    )
    pgo_opt_parser.add_argument("file", help="NIR file to optimize")
    pgo_opt_parser.add_argument(
        "--profile", "-p", required=True, help="PGO profile file (.pgo)"
    )
    pgo_opt_parser.add_argument("--output", "-o", help="Output file for optimized NIR")
    pgo_opt_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    pgo_opt_parser.set_defaults(func=cmd_pgo_optimize)

    # === pgo-build command ===
    pgo_build_parser = subparsers.add_parser(
        "pgo-build", help="Full PGO build: profile -> optimize -> compile"
    )
    pgo_build_parser.add_argument("file", help="NIR file to build with PGO")
    pgo_build_parser.add_argument("--output", "-o", help="Output file for LLVM IR")
    pgo_build_parser.add_argument(
        "--profile", "-p", help="PGO profile file (default: <input>.pgo)"
    )
    pgo_build_parser.add_argument(
        "--save-profile", action="store_true", help="Save profile after profiling"
    )
    pgo_build_parser.add_argument(
        "--entry", "-e", default="main", help="Entry point function (default: main)"
    )
    pgo_build_parser.add_argument(
        "--opt-level",
        "-O",
        type=int,
        default=2,
        choices=[0, 1, 2, 3],
        help="Optimization level (0-3, default: 2)",
    )
    pgo_build_parser.add_argument("--verbose", "-v", action="store_true", help="Verbose output")
    pgo_build_parser.set_defaults(func=cmd_pgo_build)

    # Parse arguments
    args = parser.parse_args()

    # Handle no command
    if not args.command:
        parser.print_help()
        return 0

    # Handle --no-optimize flag
    if hasattr(args, "no_optimize") and args.no_optimize:
        args.optimize = False

    # Run command
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
