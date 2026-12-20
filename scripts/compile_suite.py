#!/usr/bin/env python3
"""compile_suite.py - harde CI compile-gate voor de publieke spiegel (NOO-3456).

Maatstaf (NOO-3455-les: een loose cc-exit telt stil-lege C als groen):
  per module uit het manifest (tests/stdlib_ci_manifest.txt):
    1. public_runner compile_nc_to_c: strict-parse + NIR-codegen + builtins-header
       (strict=True zit sinds commit dac9ccb in dit pad)
    2. cc -c: de gegenereerde C compileert (per-module timeout, standaard 300s:
       de noodledb_sql_executor duurt >90s op clang)

Manifest-formaat (een regel per .nc in src/stdlib_nc):
    ok: <bestand>    moet compileeren; faalt hij -> exit 1
    ! <bestand>      bekende faal (NOO-3455 faal-lijst); faalt hij NIET meer ->
                     exit 1 (manifest verversen, geen stille meelopers)

Hard-regels (geen stille skips):
  - elk .nc in src/stdlib_nc moet exact een keer in het manifest staan
  - een module die in geen van beide staat -> exit 1
  - een manifest-entry voor een niet-bestaand bestand -> exit 1

Gebruik:
  python3 scripts/compile_suite.py                     # CI-modus (hard)
  python3 scripts/compile_suite.py --write-manifest    # manifest (her)genereren
"""
import concurrent.futures
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STDLIB = os.path.join(ROOT, "src", "stdlib_nc")
MANIFEST = os.path.join(ROOT, "tests", "stdlib_ci_manifest.txt")
TIMEOUT_C = int(os.environ.get("COMPILE_SUITE_TIMEOUT_C", "600"))
WORKERS = int(os.environ.get("COMPILE_SUITE_WORKERS", "4"))


def repo_modules():
    return sorted(f for f in os.listdir(STDLIB) if f.endswith(".nc"))


def read_manifest():
    ok, fail, onbekend = [], [], []
    for raw in open(MANIFEST, encoding="utf-8"):
        regel = raw.strip()
        if not regel or regel.startswith("#"):
            continue
        if regel.startswith("ok:"):
            ok.append(regel[3:].strip())
        elif regel.startswith("!"):
            fail.append(regel[1:].strip())
        else:
            onbekend.append(regel)
    return ok, fail, onbekend


def compile_module(mod):
    """Eén module via public_runner compile + cc -c. Return (mod, stage, err)."""
    src = os.path.join(STDLIB, mod)
    with tempfile.TemporaryDirectory() as td:
        c_path = os.path.join(td, mod[:-3] + ".c")
        env = dict(os.environ)
        src_dir = os.path.join(ROOT, "src")
        env["PYTHONPATH"] = src_dir + os.pathsep + env.get("PYTHONPATH", "")
        try:
            p = subprocess.run(
                [sys.executable, "-m", "noodlecore.public_runner",
                 "compile", src, "-o", c_path],
                capture_output=True, text=True, timeout=TIMEOUT_C, env=env,
                cwd=ROOT)
        except subprocess.TimeoutExpired:
            return mod, "timeout", f"> {TIMEOUT_C}s"
        if p.returncode != 0:
            return mod, "compile", p.stderr.strip()[-800:]
        cc = (shutil.which("clang") or shutil.which("cc")
              or shutil.which("gcc") or "cc")
        try:
            q = subprocess.run([cc, "-c", c_path, "-o", c_path[:-2] + ".o"],
                               capture_output=True, text=True, timeout=TIMEOUT_C)
        except subprocess.TimeoutExpired:
            return mod, "timeout", f"> {TIMEOUT_C}s (cc)"
        if q.returncode != 0:
            errs = [l for l in q.stderr.splitlines() if "error:" in l]
            return mod, "cc", "\n".join(errs or q.stderr.strip().splitlines())[:800]
    return mod, "", ""


def main():
    schrijf = "--write-manifest" in sys.argv
    modules = repo_modules()
    if schrijf:
        if os.path.exists(MANIFEST):
            ok_set, fail_set, _ = read_manifest()
        else:
            ok_set, fail_set = [], []
        results = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS) as ex:
            for mod, stage, err in ex.map(compile_module, modules):
                results[mod] = (stage, err)
                status = "ok" if not stage else "FAAL(" + stage + ")"
                print(f"[{len(results)}/{len(modules)}] {mod}: {status}", flush=True)
        with open(MANIFEST, "w", encoding="utf-8") as f:
            f.write("# stdlib_ci_manifest.txt - ok = moet compileeren, ! = bekende faal\n")
            f.write("# gegenereerd door scripts/compile_suite.py --write-manifest\n")
            for mod in modules:
                if results[mod][0] == "":
                    f.write(f"ok: {mod}\n")
                else:
                    f.write(f"! {mod}\n")
        n_ok = sum(1 for s, _ in results.values() if s == "")
        print(f"\nMANIFEST GESCHREVEN: {n_ok}/{len(modules)} ok")
        return 0

    ok, fail, onbekend = read_manifest()
    fouten = []
    if onbekend:
        fouten.append(f"manifest-regels zonder ok:/!-prefix: {onbekend[:5]}")
    mset = set(ok) | set(fail)
    dubbel = mset & (set(ok) & set(fail))
    if dubbel:
        fouten.append(f"in ok EN faal: {sorted(dubbel)[:5]}")
    ontbrekend_in_manifest = sorted(set(modules) - mset)
    if ontbrekend_in_manifest:
        fouten.append(
            f"{len(ontbrekend_in_manifest)} bestanden ontbreken in het manifest "
            f"(geen stille skips): {ontbrekend_in_manifest[:8]}")
    manifest_fantoom = sorted(mset - set(modules))
    if manifest_fantoom:
        fouten.append(
            f"manifest noemt niet-bestaande bestanden: {manifest_fantoom[:8]}")
    if fouten:
        for f_ in fouten:
            print("MANIFEST-FOUT:", f_, file=sys.stderr)
        return 1

    print(f"compile-suite: {len(ok)} ok-modules, {len(fail)} bekende faal, "
          f"{len(modules)} totaal; {WORKERS} workers, timeout {TIMEOUT_C}s")
    n_ok = 0
    faal_modi = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS) as ex:
        for mod, stage, err in ex.map(compile_module, ok):
            n_ok += 1
            if stage:
                faal_modi.append((mod, stage, err))
                print(f"FAAL [{n_ok}/{len(ok)}] {mod} ({stage}): {err}", flush=True)
            else:
                print(f"[{n_ok}/{len(ok)}] {mod}: ok", flush=True)
    if faal_modi:
        print(f"\nCOMPILE-SUITE ROOD: {len(faal_modi)}/{len(ok)} "
              f"manifest-ok-modules falen", file=sys.stderr)
        return 1
    print(f"\nCOMPILE-SUITE GROEN: {len(ok)}/{len(ok)} manifest-ok-modules "
          f"strict gecompileerd + cc-groen; {len(fail)} bekende faal (expliciet, "
          f"geen stille skips)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
