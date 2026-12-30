#!/usr/bin/env python3
"""
NoodleCore public CLI entry point.

Compiles .nc source files to C, then invokes the system C compiler
to produce a native binary. This is the open-source runner.

Pipeline: .nc source -> parse -> NIR -> C code -> Clang -> native binary
"""

import argparse
import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Optional

# internal-ref fase 1: noodle setup / noodle doctor. setup_doctor itself imports
# public_runner lazily (inside cmd_doctor), so this top-level import is safe.
from noodlecore import setup_doctor

# Enige versie-bron (internal-ref fase 2): update-mechanisme vergelijkt deze
# constante met de constante in de bron-repo. Geen tweede bestand.
NOODLE_VERSION = "1.2.0"

DEFAULT_UPDATE_SOURCE = "https://github.com/cubic461/NoodleCore-Public.git"


def _strip_memory_allocator_defs(source: str) -> str:
    """NOO-4133: verwijder fn alloc / fn free defs uit memory.nc-bron.

    De overige inhoud (types, globals, fn copy/set/get_stats) blijft staan.
    De allocator-defs verdwijnen volledig (sig + body); nc_to_c emitteert dan
    zijn normale extern-decls zodat alle noodle_alloc/noodle_free-calls in de
    single-TU aan het companion-regime binden (intern-pariteit).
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


def _resolve_includes(source: str, file_path: Path, _seen: Optional[set] = None) -> str:
    """Resolve `include`/`use` directives by inlining the referenced files.

    include "other.nc" -> contents of other.nc (recursively)
    use "other.nc"      -> same semantics as include (stdlib modules)

    Search order: relative to the current file, then the packaged stdlib
    (noodlecore/../stdlib_nc). Circular references are deduplicated.
    Ported from the internal CLI (noodlecore/nir/cli.py, proven internal-ref).
    """
    if _seen is None:
        _seen = set()

    base_dir = file_path.parent
    abs_file = str(file_path.resolve())
    if abs_file in _seen:
        return f"// already included: {abs_file} (deduplicated)"
    _seen.add(abs_file)

    pattern = re.compile(r'^[ \t]*(?:include|use)\s+"([^"]+)"', re.MULTILINE)
    pattern2 = re.compile(r"^[ \t]*(?:include|use)\s+'([^']+)'", re.MULTILINE)

    def _replace(match):
        inc_path = match.group(1)
        resolved = (base_dir / inc_path).resolve()
        if not resolved.exists() and not inc_path.endswith('.nc'):
            resolved = (base_dir / (inc_path + '.nc')).resolve()
        if not resolved.exists():
            # Packaged stdlib: src/stdlib_nc shipped inside the wheel/editable install
            stdlib_dirs = [
                Path(__file__).resolve().parent.parent / 'stdlib_nc',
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
            inc_source = _resolve_includes(inc_source, resolved, _seen)
            # NOO-4133 (30dec): memory.nc-allocator-defs strippen bij inlining.
            # De publieke single-TU inline't memory.nc via de use-keten; zijn
            # fn alloc/fn free renderen als STATIC noodle_alloc/noodle_free
            # (+32-header linked-list regime via syscall_alloc) en botsen dan
            # met de C-companions (ndb_fast_stubs.c) die dezelfde namen met
            # een ANDER regime definieren (sc-pool/calloc + pool-aware free).
            # public_runner hernoemt bij clash de companion-defs naar
            # pub_unused_* ("main-versie wint") zodat NC-arrays via regime A
            # worden gealloceerd maar via regime B (ndb_rs_free_pooled ->
            # stubs-noodle_free) worden bevrijd: free() op base+32 =
            # interior-pointer -> SIGABRT (warmup, bewezen mini_f3/mini_f4:
            # strip -> externs = rc 0; anders rc 134). Intern ontsnapt hieraan
            # omdat ndb_build_dylib.py elke module als eigen TU compileert
            # ZONDER include-resolve: memory.nc komt daar nooit in de TU, alle
            # modules binden extern aan het ene companion-regime. Fix:
            # spiegel intern's model — defs nooit in de single-TU; alleen
            # decls + de overige (niet-allocator) fns meenemen.
            if inc_path.endswith("memory.nc") or inc_path.endswith("memory"):
                inc_source = _strip_memory_allocator_defs(inc_source)
            return (f"// === include: {inc_path} ===\n{inc_source}\n"
                    f"// === end include: {inc_path} ===")
        except Exception as e:  # pragma: no cover - unreadable file
            print(f"[WARN] Error reading include {inc_path}: {e}", file=sys.stderr)
            return f"// include error: {inc_path}: {e}"

    source = pattern.sub(_replace, source)
    source = pattern2.sub(_replace, source)
    return source




# internal-ref: nm toont de C-naam op ELF (Linux) exact; op macOS met 1 extra
# voorlopende underscore. Stripping is dus alleen op darwin correct —
# elders corrumpeert het de -D-rename-namen (multiple-definition op Alpine).
import sys as _sys
_NM_STRIP_UNDERSCORE = (_sys.platform == 'darwin')


def _nm_sym(raw: str) -> str:
    """Normalize een nm-symbol naar de echte C-naam per platform."""
    if _NM_STRIP_UNDERSCORE and raw.startswith('_'):
        return raw[1:]
    return raw


def _stdlib_dir() -> Path:
    """Packaged stdlib directory (src/stdlib_nc inside the wheel/editable install)."""
    return Path(__file__).resolve().parent.parent / 'stdlib_nc'


_STDLIB_FN_INDEX_CACHE: Optional[dict] = None


def _stdlib_fn_index() -> dict:
    """Map pub fn-name -> [module files] across the packaged stdlib (cached)."""
    global _STDLIB_FN_INDEX_CACHE
    if _STDLIB_FN_INDEX_CACHE is not None:
        return _STDLIB_FN_INDEX_CACHE
    index: dict = {}
    pattern = re.compile(r'^\s*(?:pub\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(', re.MULTILINE)
    for f in sorted(_stdlib_dir().glob('*.nc')):
        try:
            text = f.read_text(encoding='utf-8', errors='replace')
        except OSError:
            continue
        for m in pattern.finditer(text):
            index.setdefault(m.group(1), []).append(f)
    _STDLIB_FN_INDEX_CACHE = index
    return index


def _auto_link_undefined(source: str, _seen: Optional[set] = None,
                         _depth: int = 0) -> str:
    """internal-ref: mini-linker voor het publieke single-TU-pad.

    De SQL-stdlib roept functies aan via bare `extern fn`-declaraties zonder
    `use` (intern lost de multi-TU dylib-build dat op: elke NDB-module is een
    eigen TU en de definities wonen in andere .nc-modules / C-companions).
    Het publieke pad genereert één TU, dus die definities moeten worden
    toegevoegd. Aanpak: na include/use-resolutie, verzamel aangeroepen
    extern-fn-namen, zoek pub fn-definities in de packaged stdlib en inline
    de dragende modules (zelfde _seen-dedupe als de resolver).
    """
    if _seen is None:
        _seen = set()
    if _depth > 6:
        return source
    index = _stdlib_fn_index()

    # 1. Functienamen die de bron declareert als bare `extern fn` (zonder
    #    use): intern lost de multi-TU dylib-build deze op via separate
    #    TU's; het publieke pad heeft de definities nodig. Alleen deze
    #    declaraties sturen de auto-link (aanroepen matchen te breed en
    #    trekken onnodige test-modules aan — gemeten: test__0-inlining).
    #    internal-ref: eerst commentaar strippen — `// ... extern fn name(...)`
    #    in commentaar (parser.nc:1089) matchte anders óók en trok een
    #    inlining-cascade van dialect-modules aan die de strict-parse van
    #    real-NC-modules brak (gemeten: parser.nc 1 faal -> groen).
    _code_only = re.sub(r'//[^\n]*', '', source)
    needed = set(re.findall(r'extern\s+fn\s+([A-Za-z_][A-Za-z0-9_]*)', _code_only))

    # 2. Dragende stdlib-modules bepalen (pub fn's die we nodig hebben)
    modules_needed: list = []
    for fname in sorted(needed):
        for f in index.get(fname, []):
            if str(f) not in _seen and f not in modules_needed:
                modules_needed.append(f)

    if not modules_needed:
        return source

    # 3. Modules inline-nemen voor de bron (recursive resolve van hun eigen uses)
    parts = ["// === auto-link (internal-ref): extern-fn definities uit de stdlib ==="]
    for f in modules_needed:
        key = str(f)
        if key in _seen:
            continue
        try:
            text = f.read_text(encoding='utf-8', errors='replace')
        except OSError:
            continue
        # De module zelf tijdelijk uit _seen: _resolve_includes checkt
        # abs_file in _seen en zou anders "// already included" returnen
        # in plaats van de inhoud (gemeten: ndb_sec_enable-def verdween
        # hierdoor stil). De uses binnen de module komen wél in _seen.
        _seen.discard(key)
        text = _resolve_includes(text, f, _seen)
        _seen.add(key)
        parts.append(f"// === auto-link module: {f.name} ===\n{text}")
    parts.append("// === end auto-link ===")
    preamble = "\n".join(parts)

    result = preamble + "\n" + source

    # 4. Recursieve pass: de toegevoegde modules declareren zelf bare
    #    extern fns (bijv. packed_store -> ndbc2_lz4_* in compression_t2).
    #    De gedeelde _seen-set voorkomt dubbele inlining; alleen de
    #    eigenlijke extern-decls sturen de selectie.
    if _depth < 6:
        result = _auto_link_undefined(result, _seen, _depth + 1)
    return result


def compile_nc_to_c(nc_path: str, output_c_path: Optional[str] = None) -> str:
    """Compile a .nc file to C source code.

    Uses the NoodleCore compiler pipeline:
    1. Parse .nc source into AST
    2. Convert AST to NIR (Noodle Intermediate Representation)
    3. Generate optimized C code from NIR

    Returns the path to the generated .c file.
    """
    if not os.path.exists(nc_path):
        print(f"Error: {nc_path} not found", file=sys.stderr)
        sys.exit(1)

    if output_c_path is None:
        output_c_path = nc_path.rsplit('.', 1)[0] + '.c'

    # Pipeline: parse -> NIR -> C
    from noodle_lang.parser_new import parse_source_new
    from noodlecore.nir.nc_to_nir import NCToNIRConverter
    from noodlecore.nir.nc_to_c import CCodeGenerator

    # Resolve include/use directives (stdlib modules) by inlining them
    # before parsing — same semantics as the internal CLI (internal-ref).
    with open(nc_path, encoding='utf-8') as f:
        source = f.read()
    # internal-ref: de resolver krijgt een expliciete seen-set zodat de
    # auto-linker precies weet welke modules al via use binnenkwamen
    # (duplicate-inlining van bijv. de executor geeft mangling-fouten).
    _seen: set = set()
    source = _resolve_includes(source, Path(nc_path).resolve(), _seen)
    # internal-ref: auto-link — definities voor bare extern-fn calls uit de
    # stdlib toevoegen (publiek single-TU-pad; intern doet de multi-TU
    # dylib-build dit via separate TU's + C-companions).
    source = _auto_link_undefined(source, _seen)

    # Step 1: Parse .nc source to AST
    # internal-ref: strict=True — een gerecoverde AST mist stilletjes statements
    # en produceert lege/partiele C die toch cc-groen is (de internal-ref-klasse:
    # 104 stdlib-modules tellen "groen" terwijl de fn's weg waren). Build-paden
    # horen strict te parsen; parse-fouten moeten hard falen, niet recovery.
    ast = parse_source_new(source, nc_path, strict=True)

    # Step 2: AST -> NIR
    converter = NCToNIRConverter()
    nir_module = converter.convert(ast)

    # Step 3: NIR -> C
    gen = CCodeGenerator()
    c_code = gen.generate(nir_module, nc_path)

    # internal-ref: entry-point wrapper — nc_to_c emits _noodle_main(), the
    # C linker needs main(). Same pattern as the main repo CLI (internal-ref:
    # propagate exit code; internal-ref: argc/argv for nc_argc()/nc_argv()).
    c_code += ('\n#ifdef __APPLE__\n'
               '#include <stdlib.h>\n'
               'extern void __nc_set_args(int, char**);\n'
               '#endif\n'
               'int64_t _noodle_main(void); /* fwd-decl: module zonder fn main compilet nog -c */\n')
    # NOO-3455: GC initialiseren voor de eerste alloc. De interne entry
    # (_noodle_entry.c, --emit-c pad) roept gc_init(0) voor main; zonder dat
    # deref't gc_alloc een NULL-heap (lldb: gc_alloc+27, addr 0x0) bij elke
    # build die collections/gc/memory gebruikt. Alleen emit als gc.nc via use
    # binnenkwam (anders is gc_init undefined -> link-faal).
    _has_gc = any(str(p).replace(os.sep, '/').endswith('/gc.nc') for p in _seen)
    _gc_init_call = 'gc_init(0); ' if _has_gc else ''
    if _has_gc:
        c_code += 'extern void gc_init(int64_t);\n'
    c_code += ('int main(int argc, char** argv) { '
               '__nc_set_args(argc, argv); '
               + _gc_init_call +
               'return (int)_noodle_main(); }\n')

    with open(output_c_path, 'w', encoding='utf-8') as f:
        f.write(c_code)

    return output_c_path


def _compile_symbols(csrc: str, cc: str, flags: list, opt_level: int,
                     want_undef: bool) -> tuple:
    """Compileer csrc naar een temp-object en geef (defined, undefined) syms."""
    ob = os.path.join(tempfile.mkdtemp(prefix="noodle_comp_"),
                      os.path.basename(csrc).rsplit('.', 1)[0] + ".o")
    r = subprocess.run([cc, f"-O{opt_level}", "-c", "-o", ob, csrc] + flags,
                       capture_output=True, text=True)
    if r.returncode != 0:
        return (set(), set())
    d = _defined_symbols(ob)
    u = set()
    try:
        r2 = subprocess.run(["nm", "-u", ob], capture_output=True, text=True)
        for line in r2.stdout.splitlines():
            tok = line.split()
            if not tok:
                continue
            sym = tok[-1]
            if sym == "U":
                continue
            u.add(_nm_sym(sym))
    except Exception:
        pass
    try:
        os.unlink(ob)
    except OSError:
        pass
    return (d, u)


def _undefined_symbols(c_path: str, cc: str, flags: list, opt_level: int) -> set:
    """Undefined symbolen van de hoofd-TU."""
    ob = os.path.join(tempfile.mkdtemp(prefix="noodle_main_"), "main.o")
    r = subprocess.run([cc, f"-O{opt_level}", "-c", "-o", ob, c_path] + flags,
                       capture_output=True, text=True)
    if r.returncode != 0:
        return set()
    u = set()
    try:
        r2 = subprocess.run(["nm", "-u", ob], capture_output=True, text=True)
        for line in r2.stdout.splitlines():
            tok = line.split()
            if not tok:
                continue
            sym = tok[-1]
            if sym == "U":
                continue
            u.add(_nm_sym(sym))
    except Exception:
        pass
    try:
        os.unlink(ob)
    except OSError:
        pass
    return u


def _companion_symbols(companion: str, cc: str, flags: list, opt_level: int) -> set:
    return _compile_symbols(companion, cc, flags, opt_level, False)[0]


def _companion_undefined(companion: str, cc: str, flags: list, opt_level: int) -> set:
    return _compile_symbols(companion, cc, flags, opt_level, True)[1]


def _defined_symbols(obj_path: str) -> set:
    """Globale gedefinieerde symbolen van een object file (nm -g)."""
    try:
        r = subprocess.run(["nm", "-g", obj_path], capture_output=True, text=True)
        syms = set()
        for line in r.stdout.splitlines():
            parts = line.split()
            if len(parts) >= 3 and parts[1] in ("T", "D", "B", "C"):
                # macOS: nm toont de C-naam met exact 1 voorlopende
                # underscore (C `__x` -> nm `___x`). Alleen die ene strippen,
                # anders kloppen namen die zelf met _ beginnen niet.
                sym = parts[2]
                syms.add(_nm_sym(sym))
        return syms
    except Exception:
        return set()


_LINUX_INSTALL_HINTS = [
    # (id-like needles, package manager command)
    ("rhel", "sudo dnf install gcc"),
    ("fedora", "sudo dnf install gcc"),
    ("centos", "sudo dnf install gcc"),
    ("rocky", "sudo dnf install gcc"),
    ("alma", "sudo dnf install gcc"),
    ("opensuse", "sudo zypper install gcc"),
    ("arch", "sudo pacman -S gcc"),
    ("alpine", "sudo apk add gcc musl-dev"),
    ("debian", "sudo apt install gcc"),
    ("ubuntu", "sudo apt install gcc"),
]


def _linux_cc_hint() -> str:
    """Best install command for a C compiler on this Linux distro.

    Reads /etc/os-release (ID and ID_LIKE) when available; returns the
    matching 'dnf/apt/...' command so the error names the package
    manager the user actually has (Rocky/RHEL say dnf, not apt).
    Falls back to a neutral 'apt/dnf' phrasing when the distro is
    unknown. Never raises.
    """
    try:
        info = {}
        release = Path("/etc/os-release")
        if release.is_file():
            for line in release.read_text().splitlines():
                if "=" in line:
                    key, _, value = line.partition("=")
                    info[key.strip().lower()] = value.strip().strip('"').lower()
        ids = " ".join([info.get("id", ""), info.get("id_like", "")])
        for needle, hint in _LINUX_INSTALL_HINTS:
            if needle in ids:
                return hint
    except Exception:
        pass
    return "apt install gcc (Debian/Ubuntu) or dnf install gcc (Fedora/RHEL/Rocky)"


def _detect_cc(cli_cc: Optional[str] = None, verbose: bool = True) -> str:
    """internal-ref (F1): resolve which C compiler to use.

    Order: --cc flag > NC_CC env var > first available of cc/gcc/clang
    (acceptance order; first hit wins). A gcc-only host (e.g. NixOS
    without clang) previously crashed with FileNotFoundError because
    'run' hardcoded clang and 'build' defaulted to it even when clang
    was not installed (Fase-B finding, internal-ref).
    Reports the chosen compiler on stderr so users can see it.
    """
    for candidate in [cli_cc, os.environ.get("NC_CC")]:
        if candidate:
            if verbose:
                print(f"[noodle] C compiler: {candidate} (explicit)", file=sys.stderr)
            return candidate
    for candidate in ("cc", "gcc", "clang"):
        if shutil.which(candidate):
            if verbose:
                print(f"[noodle] C compiler: {candidate} (auto-detected)", file=sys.stderr)
            return candidate
    hint = _linux_cc_hint() if sys.platform == "linux" else None
    if hint:
        print(f"Error: no C compiler found. Install one ('{hint}') "
              "or set NC_CC=/path/to/compiler.", file=sys.stderr)
    else:
        print("Error: no C compiler found. Install one (Linux: 'sudo apt install gcc' "
              "or 'sudo dnf install gcc'; NixOS: 'nix-shell -p gcc') or set "
              "NC_CC=/path/to/compiler.", file=sys.stderr)
    sys.exit(1)


def build_binary(c_path: str, output_path: Optional[str] = None,
                 cc: Optional[str] = None, opt_level: int = 2) -> str:
    """Compile a .c file (plus stdlib C-companions) to a native binary."""
    cc = _detect_cc(cc)
    if output_path is None:
        output_path = c_path.rsplit('.', 1)[0]

    # internal-ref: NC-generated C intentionally converts between int64 and
    # pointer types (the language treats them as one machine word); macOS
    # clang promotes those conversions to errors by default. The internal
    # build (ndb_build_dylib.py) compiles with the same suppressions.
    warn_flags = ["-w", "-Wno-int-conversion", "-Wno-int-to-pointer-cast",
                  "-Wno-pointer-to-int-cast", "-Wno-incompatible-pointer-types",
                  "-std=gnu11", "-fcommon", "-fwrapv"]

    # NC runtime include path
    runtime_dir = os.path.join(os.path.dirname(__file__), "runtime")
    inc = []
    runtime_files = []
    if os.path.isdir(runtime_dir):
        inc = ["-I", runtime_dir]
        # nc_runtime_min.c altijd (main-wrapper __nc_set_args is verplicht);
        # de rest is demand-driven via het companion-filter hieronder.
        p = os.path.join(runtime_dir, "nc_runtime_min.c")
        if os.path.isfile(p):
            runtime_files.append(p)

    # internal-ref: stdlib C-companions, demand-driven: alleen companions
    # wiens symbolen de hoofd-TU werkelijk mist. ndb_fast_stubs.c is
    # interactief (roept op zijn beurt executor-functies als
    # ndb_table_set_* aan die alleen in de SQL-TU bestaan) — zonder
    # demand-filter breekt daardoor hello.nc. Intern koppelt
    # ndb_build_dylib.py alles omdat daar ALTIJD de executor meelinkt.
    stdlib_dir = os.path.normpath(
        os.path.join(os.path.dirname(__file__), os.pardir, "stdlib_nc"))
    companions = []
    main_syms = set()   # bezette symbolen (main-TU + reeds gekozen companions)
    if os.path.isdir(stdlib_dir):
        main_undef = _undefined_symbols(c_path, cc, warn_flags + inc, opt_level)
        # NOO-3455: alleen de ALTIJD-meegelinkte runtime aftrekken.
        # nc_runtime_prims.c zit hieronder in `candidates` (demand-driven);
        # zijn symbolen aftrekken maakt dat geen enkele build ooit prims
        # aantrekt -> time_now_ns/gc_alloc_array/syscall_alloc undefined
        # bij elke build die collections/time gebruikt. De F6-case
        # (_nc_fcmp_i) blijft gedekt: prims is een kandidaat die alleen
        # wordt gekoppeld als de hoofd-TU er echt een symbool van mist.
        for rt in runtime_files:
            if os.path.isfile(rt):
                main_undef -= _companion_symbols(rt, cc, warn_flags + inc, opt_level)
        candidates = []
        for companion in sorted(glob.glob(os.path.join(stdlib_dir, "*.c"))):
            base = os.path.basename(companion)
            if base.startswith(("test_", "simple_", "main_", "min")):
                continue
            candidates.append(companion)
        # runtime .c-bestanden zijn ook kandidaten (prims, vector, tensor...)
        # 30dec NOO-4133: noodledb_bench_c.c erbij — provider voor de
        # ndb_bench_*-externs die noodledb_bench*.nc declareren (zonder
        # deze kandidaat linkt elke bench-gebaseerde NC-bank niet).
        for rt in ("nc_runtime_prims.c", "noodledb_vector.c",
                   "noodledb_tensor.c", "noodledb_stensor.c",
                   "noodledb_bench_c.c"):
            p = os.path.join(runtime_dir, rt)
            if os.path.isfile(p):
                candidates.append(p)
        # object-syms per companion bepalen en only-needed koppelen;
        # vast-loop: herhaal tot geen enkele kandidaat meer iets oplost
        # (companions kunnen zelf weer symbolen nodig hebben)
        added = True
        while added and candidates:
            added = False
            for companion in list(candidates):
                syms = _companion_symbols(companion, cc, warn_flags + inc, opt_level)
                if main_undef & syms:
                    companions.append(companion)
                    candidates.remove(companion)
                    main_undef -= syms
                    main_undef |= _companion_undefined(companion, cc, warn_flags + inc, opt_level)
                    added = True

    # 1. Hoofd-TU compileren (NC-genererede C)
    tmpdir = os.path.dirname(c_path) or "."
    main_o = os.path.join(tmpdir, os.path.basename(c_path).rsplit('.', 1)[0] + ".main.o")
    r = subprocess.run([cc, f"-O{opt_level}", "-c", "-o", main_o, c_path]
                       + warn_flags + inc,
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(f"Compilation failed:\n{r.stderr}", file=sys.stderr)
        sys.exit(1)

    # 2. Runtime + companions apart compileren; symbolen die de hoofd-TU
    #    al definieert (auto-gelinkte memory.nc levert bijv. noodle_alloc)
    #    worden in de companion hernoemd via -D (zelfde malloc-heap, de
    #    main-versie wint — voorkomt duplicate-symbol link-fouten).
    main_syms |= _defined_symbols(main_o)
    objects = [main_o]
    for csrc in runtime_files + companions:
        ob = os.path.join(tmpdir, os.path.basename(csrc).rsplit('.', 1)[0]
                          + "." + os.path.basename(c_path).rsplit('.', 1)[0] + ".o")
        r0 = subprocess.run([cc, f"-O{opt_level}", "-c", "-o", ob, csrc]
                            + warn_flags + inc, capture_output=True, text=True)
        if r0.returncode != 0:
            print(f"Companion compile failed ({csrc}):\n{r0.stderr[:2000]}",
                  file=sys.stderr)
            sys.exit(1)
        syms = _defined_symbols(ob)
        clash = main_syms & syms
        if clash:
            # Hernoem conflicterende symbolen in deze TU en hercompileer
            renames = []
            for s in sorted(clash):
                renames += [f"-D{s}=pub_unused_{s}"]
            r0 = subprocess.run([cc, f"-O{opt_level}", "-c", "-o", ob, csrc]
                                + renames + warn_flags + inc,
                                capture_output=True, text=True)
            if r0.returncode != 0:
                print(f"Companion rename-compile failed ({csrc}):\n{r0.stderr[:2000]}",
                      file=sys.stderr)
                sys.exit(1)
        # Bezette symbolen bijwerken (na eventuele rename)
        main_syms |= _defined_symbols(ob)
        objects.append(ob)

    # 3. Linken
    # internal-ref (F2): -lm voor libm — sqrt/pow/sin/... zijn undefined
    # references op Linux (glibc/musl scheiden libm). macOS heeft libm in
    # libSystem en negeert -lm volkomen (Fase-B-bevinding internal-ref: build
    # faalde op NixOS zonder -lm, slaagde met gcc-wrapper die het appendeerde).
    # internal-ref: externe libs (openssl e.d.) autodetecteren via
    # nc_link_config.toml — zelfde detectie als nir/cli (internal-ref). Zonder dit
    # faalt de link op distro's waar openssl-headers wél in de base-install
    # zitten (Rocky/RHEL: __has_include -> SHA256()-call) maar -lcrypto
    # nooit meegegeven wordt: "undefined reference to SHA256" (bewezen
    # Rocky 9.8, Gen9, 21nov). Ubuntu zonder libssl-dev valt op de
    # standalone FIPS-180-4 fallback en heeft geen extra flags nodig.
    ext_link_flags = []
    try:
        from noodlecore.nir.cli import _get_nc_link_flags
        ext_link_flags = _get_nc_link_flags()
    except Exception:
        pass   # geen config/beschikbare libs -> alleen -lm (status quo)
    r = subprocess.run([cc, f"-O{opt_level}", "-o", output_path] + objects
                       + ["-lm"] + ext_link_flags,
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(f"Link failed:\n{r.stderr}", file=sys.stderr)
        sys.exit(1)

    return output_path


def cmd_compile(args):
    """Compile .nc to .c"""
    c_path = compile_nc_to_c(args.input, args.output)
    print(f"Generated: {c_path}")


def cmd_build(args):
    """Compile .nc to native binary"""
    with tempfile.NamedTemporaryFile(suffix='.c', delete=False, mode='w') as f:
        c_path = f.name
    try:
        compile_nc_to_c(args.input, c_path)
        binary = build_binary(c_path, args.output, args.cc, args.opt)
        print(f"Built: {binary}")
    finally:
        if os.path.exists(c_path):
            os.unlink(c_path)


def cmd_run(args):
    """Compile, build, and run"""
    with tempfile.NamedTemporaryFile(suffix='.c', delete=False, mode='w') as f:
        c_path = f.name
    binary = None
    try:
        compile_nc_to_c(args.input, c_path)
        binary = build_binary(c_path, None, args.cc, args.opt)
        subprocess.run([binary])
    finally:
        if os.path.exists(c_path):
            os.unlink(c_path)
        if binary and os.path.exists(binary):
            os.unlink(binary)


# ============================================================================
# Update-mechanisme (internal-ref fase 2)
#
# Layout geschreven door install.sh / `noodle update`:
#   $PREFIX/versions/vX.Y.Z/venv          - de installatie van die versie
#   $PREFIX/versions/vX.Y.Z/install.json  - metadata (version/source/sha256)
#   $PREFIX/current                       - symlink -> versions/vX.Y.Z
#   $PREFIX/bin/noodle                    - wrapper -> $PREFIX/current/venv/bin/noodle
#
# Switch is atomair (nieuwe symlink + os.replace = rename(2)). Oude versies
# blijven staan -> `noodle update --rollback` zet de vorige terug.
# ============================================================================

def _nc_prefix() -> Optional[Path]:
    """Vind de NC-install-prefix ($PREFIX uit install.sh) bij deze wrapper.

    De wrapper exec't $PREFIX/current/venv/bin/noodle; volg symlinks van dit
    bestand terug naar <prefix>/versions/vX.Y.Z/venv/bin/noodle en ga dan
    drie niveaus omhoog (venv -> vX.Y.Z -> versions -> prefix).
    """
    try:
        p = Path(__file__).resolve()
    except OSError:
        return None
    for _ in range(10):
        if p.parent.name == "versions":
            return p.parent.parent          # .../versions/.. -> prefix
        if p.parent.name == p.parent.parent.name:  # top-level bereikt
            return None
        p = p.parent
    return None


def _semver_tuple(v: str):
    def _int(x):
        try:
            return int(x)
        except ValueError:
            return 0
    parts = v.lstrip("v").split(".")
    return tuple(_int(x) for x in parts[:3])


def _remote_version(source: str) -> tuple:
    """Lees NOODLE_VERSION uit de bron-repo zonder iets te installeren.

    Route: git clone --depth 1 --filter=blob:none (blobless partial clone);
    git show HEAD:<pad> fetcht lazy alléén dit ene bestand op. Geen
    sparse-checkout (faalt op oudere gits met bestandspaden).
    Return (versie, commit_sha).
    """
    tmp = Path(tempfile.mkdtemp(prefix="nc-update-check-"))
    try:
        env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
        r = subprocess.run(
            ["git", "clone", "--depth", "1", "--filter=blob:none",
             source, str(tmp / "src")],
            capture_output=True, text=True, timeout=300, env=env)
        if r.returncode != 0:
            raise RuntimeError(f"git clone faalde: {r.stderr.strip()[:400]}")
        r = subprocess.run(
            ["git", "-C", str(tmp / "src"), "show",
             "HEAD:src/noodlecore/public_runner.py"],
            capture_output=True, text=True, timeout=120, env=env)
        if r.returncode != 0:
            raise RuntimeError(f"git show faalde: {r.stderr.strip()[:400]}")
        m = re.search(r'^NOODLE_VERSION = "([^"]+)"', r.stdout, re.MULTILINE)
        if not m:
            raise RuntimeError("NOODLE_VERSION niet gevonden in bron-repo")
        sha = subprocess.run(["git", "-C", str(tmp / "src"), "rev-parse", "HEAD"],
                             capture_output=True, text=True, timeout=60,
                             env=env).stdout.strip()
        return m.group(1), sha
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def _pick_python3(min_maj: int = 3, min_min: int = 11) -> Optional[str]:
    """Nieuwste python3 >= min in PATH (zelfde regel als install.sh).

    install.sh kiest bewust de nieuwste python3 >= 3.11 in plaats van de
    eerste python3 in PATH (die op bijv. macOS de systeem-python 3.9 met
    meegeleverde pip 21.x is, waardoor de venv/pip-stap faalt op
    requires-python ">=3.11").  De updater doet nu hetzelfde.
    """
    cands = []
    for name in ("python3.15", "python3.14", "python3.13", "python3.12",
                 "python3.11", "python3"):
        p = shutil.which(name)
        if p and p not in cands:
            cands.append(p)
    best = None
    best_ver = (0, 0)
    for p in cands:
        try:
            r = subprocess.run([p, "--version"], capture_output=True,
                               text=True, timeout=30)
            m = re.search(r"Python (\d+)\.(\d+)", r.stdout + r.stderr)
        except (OSError, subprocess.TimeoutExpired):
            continue
        if not m:
            continue
        ver = (int(m.group(1)), int(m.group(2)))
        if ver < (min_maj, min_min) or ver <= best_ver:
            continue
        best, best_ver = p, ver
    return best


def _install_version_from_dir(prefix: Path, repo_dir: Path, source_label: str,
                              quiet: bool = False) -> str:
    """Installeer de versie uit repo_dir in $prefix/versions/vX.Y.Z + atoom-switch.

    Return de geinstalleerde versie. Werpt RuntimeError bij falen; bij falen
    blijft de huidige actieve versie onaangetast (download/venv/pip eerst,
    switch pas als alles groen is).
    """
    runner = repo_dir / "src" / "noodlecore" / "public_runner.py"
    if not runner.exists():
        raise RuntimeError(f"public_runner.py niet gevonden in {repo_dir}")
    m = re.search(r'^NOODLE_VERSION = "([^"]+)"', runner.read_text("utf-8"),
                  re.MULTILINE)
    if not m:
        raise RuntimeError("NOODLE_VERSION niet gevonden in bron")
    version = m.group(1)

    dest = prefix / "versions" / f"v{version}"
    if dest.exists():
        if (dest / "venv" / "bin" / "python3").exists() and _active_version(prefix) != version:
            # al geinstalleerd maar inactief: alleen atoom-switchen (re-update
            # na rollback moet werken, geen herinstall nodig)
            _atomic_switch(prefix, version)
            return version
        raise RuntimeError(f"versie v{version} is al geinstalleerd "
                           f"({'actief' if _active_version(prefix) == version else 'inactief/beschadigd'}); "
                           "verwijder hem eerst handmatig om te herinstalleren")
    venv = dest / "venv"
    venv.mkdir(parents=True)
    log = dest / "install.log"
    py = _pick_python3()
    if not py:
        raise RuntimeError("geen python3 >= 3.11 gevonden in PATH "
                           "(installeer de nieuwste Python en herhaal)")

    r = subprocess.run([py, "-m", "venv", str(venv)], capture_output=True,
                       text=True, timeout=600)
    if r.returncode != 0:
        shutil.rmtree(dest, ignore_errors=True)
        raise RuntimeError(f"venv-aanmaak faalde: {r.stderr.strip()[:400]}")
    v_py = venv / "bin" / "python3"
    with open(log, "a", encoding='utf-8') as lf:
        r = subprocess.run([str(v_py), "-m", "pip", "install", "--quiet",
                            "--no-input", str(repo_dir)],
                           stdout=lf, stderr=lf, timeout=1800)
        if r.returncode != 0:
            r2 = subprocess.run([str(v_py), "-m", "ensurepip", "--upgrade"],
                                capture_output=True, text=True, timeout=600)
            r = subprocess.run([str(v_py), "-m", "pip", "install", "--quiet",
                                "--no-input", str(repo_dir)],
                               stdout=lf, stderr=lf, timeout=1800)
        if r.returncode != 0:
            shutil.rmtree(dest, ignore_errors=True)
            raise RuntimeError(f"pip install faalde; zie {log}")

    meta = {"version": version, "source": source_label,
            "installed_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    (dest / "install.json").write_text(json.dumps(meta), encoding="utf-8")

    _atomic_switch(prefix, version)
    return version


def _active_version(prefix: Path) -> Optional[str]:
    """Versie waar $PREFIX/current nu naartoe wijst (of None)."""
    cur = prefix / "current"
    if not cur.exists():
        return None
    target = os.readlink(cur) if cur.is_symlink() else ""
    m = re.search(r"v(\d+\.\d+\.\d+)$", target)
    if m:
        return m.group(1)
    # resolve-fallback (bijv. absolute symlink-vorm)
    try:
        m = re.search(r"versions/v(\d+\.\d+\.\d+)", str(cur.resolve()))
        return m.group(1) if m else None
    except OSError:
        return None


def _atomic_switch(prefix: Path, version: str) -> None:
    """Schakel $PREFIX/current atoom naar versions/vX.Y.Z (rename(2))."""
    tmp = prefix / "current.new"
    if tmp.is_symlink() or tmp.exists():
        tmp.unlink()
    os.symlink(f"versions/v{version}", tmp)
    os.replace(tmp, prefix / "current")


def _tar_sha256(tarball: Path) -> str:
    h = hashlib.sha256()
    with open(tarball, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def cmd_update(args):
    source = args.source or os.environ.get("NOODLE_UPDATE_SOURCE",
                                           DEFAULT_UPDATE_SOURCE)
    prefix = _nc_prefix()
    if prefix is None or not (prefix / "current").exists():
        print("[noodle-update] geen NC-install-prefix gevonden (wrapper buiten "
              "$PREFIX/bin?); update werkt alleen op een install.sh-installatie",
              file=sys.stderr)
        sys.exit(1)

    if not shutil.which("git"):
        print("[noodle-update] FOUT: git niet gevonden in PATH - de updater "
              "heeft git nodig (Fedora/RHEL: sudo dnf install git; "
              "Debian/Ubuntu: sudo apt install git)", file=sys.stderr)
        sys.exit(1)

    if args.rollback:
        versions = sorted(
            (d for d in (prefix / "versions").iterdir()
             if d.is_dir() and (d / "venv").exists()),
            key=lambda d: _semver_tuple(d.name), reverse=True)
        active = _active_version(prefix)
        inactive = [d.name.lstrip("v") for d in versions
                    if d.name.lstrip("v") != active]
        if not inactive:
            print(f"[noodle-update] niets om naartoe terug te zetten "
                  f"(actief: v{active}, geen oudere versies aanwezig)")
            return
        target = inactive[0]  # hoogste niet-actieve versie
        _atomic_switch(prefix, target)
        print(f"[noodle-update] rollback: v{active} -> v{target}")
        print(f"[noodle-update] nu actief: {prefix / 'bin' / 'noodle'} --version "
              f"-> {_version_of_bin(prefix)}")
        return

    if args.list:
        active = _active_version(prefix)
        print(f"bron: {source}")
        for d in sorted((prefix / "versions").iterdir(),
                        key=lambda d: _semver_tuple(d.name)):
            mark = "*" if d.name.lstrip("v") == active else " "
            meta = ""
            mj = d / "install.json"
            if mj.exists():
                try:
                    meta = " " + json.loads(mj.read_text("utf-8")).get("source", "")
                except (ValueError, OSError):
                    pass
            print(f"  {mark} {d.name}{meta}")
        return

    # --- standaard: check + (evt.) install + atoom-switch -------------------
    print(f"[noodle-update] bron: {source}")
    print(f"[noodle-update] actief: v{_active_version(prefix)}")
    remote_ver, sha = _remote_version(source)
    print(f"[noodle-update] beschikbaar: v{remote_ver} (commit {sha[:12]})")

    if _semver_tuple(remote_ver) <= _semver_tuple(_active_version(prefix) or "0.0.0"):
        print("[noodle-update] al up-to-date - niets te doen")
        return
    if args.check:
        print("[noodle-update] --check: nieuwere versie beschikbaar, "
              "draai zonder --check om te installeren")
        return

    # Download als tarball via git archive (sha256 verifieerbaar + herbruikbaar)
    tmp = Path(tempfile.mkdtemp(prefix="nc-update-"))
    try:
        tarball = tmp / f"noodlecore-{remote_ver}.tar.gz"
        env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
        # git archive kan niet vanaf een URL: kloon --depth 1 en archiveer lokaal
        clone = tmp / "repo"
        r = subprocess.run(["git", "clone", "--depth", "1", source, str(clone)],
                           capture_output=True, text=True, timeout=600, env=env)
        if r.returncode != 0:
            raise RuntimeError(f"git clone faalde: {r.stderr.strip()[:400]}")
        r = subprocess.run(["git", "-C", str(clone), "archive", "--format=tar.gz",
                            "-o", str(tarball), "HEAD"],
                           capture_output=True, text=True, timeout=300, env=env)
        if r.returncode != 0:
            raise RuntimeError(f"git archive faalde: {r.stderr.strip()[:400]}")
        digest = _tar_sha256(tarball)
        print(f"[noodle-update] tarball: {tarball.name} "
              f"({tarball.stat().st_size} bytes, sha256 {digest[:16]}...)")

        out = tmp / "out"
        out.mkdir()
        r = subprocess.run(["tar", "-xzf", str(tarball), "-C", str(out)],
                           capture_output=True, text=True, timeout=300)
        if r.returncode != 0:
            raise RuntimeError(f"uitpakken faalde: {r.stderr.strip()[:400]}")

        # herschrijf metadata met sha256 van de geinstalleerde bron
        version = _install_version_from_dir(prefix, out, source)
        # sha256 vastleggen in install.json van de nieuwe versie
        dest = prefix / "versions" / f"v{version}"
        meta_path = dest / "install.json"
        meta = json.loads(meta_path.read_text("utf-8"))
        meta["tarball_sha256"] = digest
        meta["commit"] = sha
        meta_path.write_text(json.dumps(meta, indent=1), encoding="utf-8")

        print(f"[noodle-update] geinstalleerd en actief: v{version}")
        print(f"[noodle-update] versie-bewijs: {_version_of_bin(prefix)}")
        print(f"[noodle-update] oude versie blijft staan; terug met: "
              f"noodle update --rollback")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def _version_of_bin(prefix: Path) -> str:
    r = subprocess.run([str(prefix / "bin" / "noodle"), "--version"],
                       capture_output=True, text=True, timeout=60)
    return (r.stdout + r.stderr).strip()


def cmd_version(args):
    print(f"NoodleCore {NOODLE_VERSION}")


def main():
    parser = argparse.ArgumentParser(
        prog="noodle",
        description="NoodleCore - Easy as Python, fast as C.",
    )
    parser.add_argument("-v", "--version", action="store_true",
                        help="Show version")
    sub = parser.add_subparsers(dest="command")

    p_compile = sub.add_parser("compile", help="Compile .nc to C source")
    p_compile.add_argument("input", help="Input .nc file")
    p_compile.add_argument("-o", "--output", help="Output .c file")
    p_compile.set_defaults(func=cmd_compile)

    p_build = sub.add_parser("build", help="Compile .nc to native binary")
    p_build.add_argument("input", help="Input .nc file")
    p_build.add_argument("-o", "--output", help="Output binary path")
    p_build.add_argument("--cc", default=None, help="C compiler to use (default: auto-detect cc/clang/gcc; NC_CC env overrides)")
    p_build.add_argument("--opt", type=int, default=2, help="Optimization level (0-3)")
    p_build.set_defaults(func=cmd_build)

    p_run = sub.add_parser("run", help="Compile, build, and run")
    p_run.add_argument("input", help="Input .nc file")
    p_run.add_argument("--cc", default=None, help="C compiler to use (default: auto-detect cc/clang/gcc; NC_CC env overrides)")
    p_run.add_argument("--opt", type=int, default=2, help="Optimization level (0-3)")
    p_run.set_defaults(func=cmd_run)

    p_update = sub.add_parser("update", help="Check for / install a newer version (internal-ref fase 2)")
    p_update.add_argument("--check", action="store_true",
                          help="Only report available newer version; do not install")
    p_update.add_argument("--list", action="store_true",
                          help="List installed versions (* = active) and exit")
    p_update.add_argument("--rollback", action="store_true",
                          help="Switch back to the newest non-active installed version")
    p_update.add_argument("--source", default=None,
                          help="Update source repo (default: env NOODLE_UPDATE_SOURCE or "
                               "https://github.com/cubic461/NoodleCore-Public.git)")
    p_update.set_defaults(func=cmd_update)

    p_setup = sub.add_parser(
        "setup",
        help="Install prerequisites step-by-step (never sudo; fase 1 install-hint)",
    )
    p_setup.add_argument("--auto", action="store_true",
                         help="Run all safe steps automatically (never sudo)")
    p_setup.add_argument("--guided", action="store_true",
                         help="Explain each step (what/why/size), wait for Enter, then run")
    p_setup.add_argument("--dry-run", dest="dry_run", action="store_true",
                         help="Show the applicable steps without running them")
    # setup/doctor return 0/1; every other command exits via its own sys.exit.
    def _setup_exit(args):
        sys.exit(setup_doctor.cmd_setup(args))

    def _doctor_exit(args):
        sys.exit(setup_doctor.cmd_doctor(args))

    p_setup.set_defaults(func=_setup_exit)

    p_doctor = sub.add_parser(
        "doctor",
        help="Health check: Python >= 3.11, gnu11 C compiler, hello.nc proof-run",
    )
    p_doctor.set_defaults(func=_doctor_exit)

    sub.add_parser("version", help="Show version")

    args = parser.parse_args()

    if args.version or args.command is None or args.command == "version":
        print(f"NoodleCore {NOODLE_VERSION}")
        return

    if hasattr(args, 'func'):
        args.func(args)
    else:
        parser.print_help()


if __name__ == "__main__":
    main()
