#!/usr/bin/env python3
# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: MIT

"""
noodle setup / noodle doctor  (internal-ref)

Two install modes, one command:
    noodle setup --auto      Try everything automatically (never sudo).
    noodle setup --guided    Step-by-step: explain (what/why/size), wait for
                             Enter, then run.
    noodle doctor            Final health check: Python >= 3.11, gnu11-capable
                             C compiler, hello.nc -> 42 proof-run.

Rules (from the ticket):
  - sudo steps are NEVER executed automatically (Linux prints the package
    rule; the user runs it themselves).
  - Windows route needs no admin: winlibs MinGW-w64 zip into
    %LOCALAPPDATA%/NoodleCore/mingw64 + user-PATH entry.
  - Compiler detection mirrors public_runner._detect_cc (internal-ref):
    NC_CC env > cc > gcc > clang, but returns None instead of sys.exit.
"""

import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

WINLIBS_API = "https://api.github.com/repos/brechtsanders/winlibs_mingw/releases/latest"
PYTHON_URL = "https://www.python.org/ftp/python/3.12.10/python-3.12.10-amd64.exe"

IS_WIN = platform.system() == "Windows"
IS_MAC = platform.system() == "Darwin"
IS_LINUX = platform.system() == "Linux"


# ---------------------------------------------------------------------------
# Detection (internal-ref order, non-fatal variant)
# ---------------------------------------------------------------------------

def find_cc():
    """Return (name, path) of a C compiler, or (None, None).

    Same acceptance order as public_runner._detect_cc (internal-ref):
    NC_CC env > cc > gcc > clang -- but returns (None, None) instead of
    exiting, so setup/doctor can act on the absence.
    """
    env_cc = os.environ.get("NC_CC")
    if env_cc and (Path(env_cc).exists() or shutil.which(env_cc)):
        return (Path(env_cc).name, env_cc)
    for name in ("cc", "gcc", "clang"):
        path = shutil.which(name)
        if path:
            return (name, path)
    return (None, None)


def cc_gnu11_ok(cc_path):
    """True if cc_path compiles a tiny probe with -std=gnu11 and it exits 42."""
    with tempfile.TemporaryDirectory() as td:
        c = Path(td) / "probe.c"
        out = Path(td) / "probe"
        c.write_text("int main(void) { return 42; }\n")
        try:
            r = subprocess.run(
                [str(cc_path), "-std=gnu11", "-w", str(c), "-o", str(out)],
                capture_output=True, text=True, timeout=30)
            if r.returncode != 0 or not out.exists():
                return False
            return subprocess.run([str(out)], capture_output=True,
                                  timeout=10).returncode == 42
        except Exception:
            return False


def python_ok():
    """NoodleCore requires Python >= 3.11 (internal-ref classifiers)."""
    return sys.version_info >= (3, 11)


# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

def _info(msg):
    print(f"  [ .. ] {msg}")


def _ok(msg):
    print(f"  [ OK ] {msg}")


def _warn(msg):
    print(f"  [WARN] {msg}")


def _fail(msg):
    print(f"  [FAIL] {msg}")


def _download(url, dest):
    _info(f"Downloading {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "noodlecore-setup"})
    with urllib.request.urlopen(req, timeout=120) as resp, open(dest, "wb") as f:
        shutil.copyfileobj(resp, f)
    return dest


def _win_user_path_append(directory):
    """Append directory to the USER Path (registry, no admin needed)."""
    try:
        r = subprocess.run(
            ["reg", "query", "HKCU\\Environment", "/v", "Path"],
            capture_output=True, text=True)
        current = ""
        for line in r.stdout.splitlines():
            line = line.strip()
            if line.startswith("Path"):
                current = line.split("REG_EXPAND_SZ")[-1].strip()
        if directory.lower() in current.lower():
            return True
        new = f"{current};{directory}" if current else directory
        subprocess.run(
            ["reg", "add", "HKCU\\Environment", "/v", "Path",
             "/t", "REG_EXPAND_SZ", "/d", new, "/f"],
            check=True, capture_output=True, text=True)
        return True
    except Exception:
        return False


def _win_mingw_dir():
    base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    return Path(base) / "NoodleCore" / "mingw64"


# ---------------------------------------------------------------------------
# Setup steps per OS: (id, title, why, size, done(), run())  run() returns bool
# ---------------------------------------------------------------------------

def _step_cc_done():
    name, path = find_cc()
    return bool(name and cc_gnu11_ok(path))


def _run_cc_windows():
    """winlibs MinGW-w64 zip -> %LOCALAPPDATA%/NoodleCore/mingw64 (no admin)."""
    target = _win_mingw_dir()
    gcc = target / "mingw64" / "bin" / "gcc.exe"
    if not gcc.exists():
        url = os.environ.get("NC_MINGW_URL")
        zip_path = None
        try:
            if url:
                zip_path = _download(url, target / "mingw.zip")
            else:
                _info("Resolving newest winlibs release...")
                req = urllib.request.Request(
                    WINLIBS_API, headers={"User-Agent": "noodlecore-setup"})
                with urllib.request.urlopen(req, timeout=60) as resp:
                    release = json.loads(resp.read().decode())
                for asset in release.get("assets", []):
                    n = asset.get("name", "")
                    if n.endswith(".zip") and "x86_64-posix-seh" in n and "7z" not in n:
                        zip_path = _download(asset["browser_download_url"],
                                             target / n)
                        break
            if not zip_path:
                _fail("No suitable winlibs asset found. Get one from "
                      "https://winlibs.com/ and set NC_MINGW_URL.")
                return False
            _info(f"Extracting to {target} (~a few GB unpacked, please wait)")
            with zipfile.ZipFile(zip_path) as zf:
                zf.extractall(target)
            zip_path.unlink(missing_ok=True)
        except Exception as e:
            _fail(f"MinGW install failed: {e}")
            return False
    # locate gcc.exe even if the zip nests differently
    for cand in target.rglob("gcc.exe"):
        gcc = cand
        break
    else:
        _fail("gcc.exe not found after extraction.")
        return False
    os.environ["PATH"] = str(gcc.parent) + os.pathsep + os.environ.get("PATH", "")
    if _win_user_path_append(str(gcc.parent)):
        _ok(f"gcc installed at {gcc}; user PATH updated (new terminals).")
    else:
        _warn(f"gcc installed at {gcc}; add {gcc.parent} to PATH manually.")
    return True


def _run_cc_macos():
    """Trigger xcode-select --install (Apple popup; user confirms)."""
    r = subprocess.run(["xcode-select", "-p"], capture_output=True)
    if r.returncode == 0:
        _ok(f"CLT present: {r.stdout.decode().strip()}")
        return True
    _info("Triggering 'xcode-select --install' (Apple popup, ~1.5 GB CLT). "
          "Confirm the popup to continue.")
    subprocess.run(["xcode-select", "--install"], capture_output=True)
    _warn("Popup triggered. After the install finishes, re-run 'noodle doctor'.")
    return True  # the popup is asynchronous; doctor verifies later


def _run_python_windows():
    """python.org silent per-user install (no admin) when Python < 3.11."""
    if python_ok():
        return True
    try:
        installer = Path(tempfile.gettempdir()) / "python-3.12.10-amd64.exe"
        _download(PYTHON_URL, installer)
        _info("Running python.org installer silently (per-user, no admin, "
              "PrependPath=1)...")
        r = subprocess.run([str(installer), "/quiet", "InstallAllUsers=0",
                            "PrependPath=1"], timeout=600)
        installer.unlink(missing_ok=True)
        if r.returncode == 0:
            _ok("Python 3.12 installed per-user; open a NEW terminal for PATH.")
            return True
        _fail(f"Python installer exited {r.returncode}.")
        return False
    except Exception as e:
        _fail(f"Python install failed: {e}")
        return False


def _linux_rule():
    rules = [
        ("Ubuntu/Debian", "sudo apt install build-essential python3 python3-venv"),
        ("Rocky/RHEL", "sudo dnf install gcc python3.11 python3.11-pip"),
        ("Fedora", "sudo dnf install gcc python3"),
        ("Arch", "sudo pacman -S gcc python"),
        ("Alpine", "sudo apk add gcc musl-dev python3"),
        ("NixOS", "nix-shell -p gcc python3"),
    ]
    print("  Run the rule for your distribution yourself (sudo = yours):")
    for distro, rule in rules:
        print(f"    {distro:14} {rule}")


def build_steps():
    """List of (title, why, size, done_check, run) applicable to this OS."""
    steps = []
    if IS_WIN:
        steps.append((
            "C compiler (winlibs MinGW-w64)",
            "NoodleCore compiles .nc via a gnu11 C compiler; winlibs needs no admin.",
            "~300 MB download, ~2 GB unpacked to %LOCALAPPDATA%\\NoodleCore\\mingw64",
            _step_cc_done, _run_cc_windows))
        steps.append((
            "Python >= 3.11",
            "NoodleCore itself runs on Python; <3.11 is not supported anymore.",
            "~25 MB download",
            python_ok, _run_python_windows))
    elif IS_MAC:
        steps.append((
            "Xcode Command Line Tools (clang)",
            "macOS ships no compiler until the CLT are installed; "
            "this triggers the official Apple popup (you confirm, we never sudo).",
            "~1.5 GB",
            _step_cc_done, _run_cc_macos))
    elif IS_LINUX:
        steps.append((
            "C compiler + Python (system packages)",
            "Linux compilers come from your distro; installing needs sudo, "
            "and sudo is always yours to run -- we only print the rule.",
            "distro-managed",
            _step_cc_done, lambda: (_linux_rule(), True)[1]))
    return steps


# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

def cmd_setup(args):
    auto, guided, dry = args.auto, args.guided, args.dry_run
    if not auto and not guided:
        _fail("Choose a mode: noodle setup --auto  or  noodle setup --guided")
        return 1
    system = ("Windows" if IS_WIN else "Darwin" if IS_MAC else
              "Linux" if IS_LINUX else platform.system())
    print(f"noodle setup ({system}) {'--dry-run' if dry else ''}")
    steps = build_steps()
    if not steps:
        _ok(f"Nothing to set up on {system}.")
        return 0
    pending = [(t, w, s, d, r) for (t, w, s, d, r) in steps if not d()]
    if not pending:
        _ok("All prerequisites already present - nothing to do.")
        return 0
    print()
    for (title, why, size, done, run) in pending:
        print("-" * 60)
        print(f"STEP: {title}   [{size}]")
        print(f"  Why: {why}")
        if guided and not dry:
            try:
                input("  Press Enter to run this step (Ctrl+C to abort)... ")
            except KeyboardInterrupt:
                print()
                _warn("Aborted by user.")
                return 1
        if dry:
            print("  [dry-run] would run this step; skipping.")
            continue
        if auto and system == "Linux":
            # Belt and braces: auto NEVER executes sudo steps (ticket rule).
            print("  [auto] sudo-steps are never automatic on Linux:")
            _linux_rule()
            continue
        done_ok = run()
        print(f"  -> {'DONE' if done_ok else 'FAILED (see above)'}: {title}")
    print()
    _info("Final check: run 'noodle doctor'.")
    return 0


def cmd_doctor(args):
    print("noodle doctor")
    healthy = True

    # 1. Python
    v = sys.version_info
    if python_ok():
        _ok(f"Python {v.major}.{v.minor}.{v.micro} (>= 3.11)")
    else:
        _fail(f"Python {v.major}.{v.minor}.{v.micro} < 3.11 -> run 'noodle setup --auto'")
        healthy = False

    # 2. C compiler, gnu11-capable
    name, path = find_cc()
    if not name:
        _fail("No C compiler found -> run 'noodle setup --auto'")
        healthy = False
    elif cc_gnu11_ok(path):
        _ok(f"C compiler {name} ({path}) compiles with -std=gnu11")
    else:
        _fail(f"C compiler {name} ({path}) present but not gnu11-capable")
        healthy = False

    # 3. hello.nc -> 42 proof-run through the real pipeline (.nc -> C -> cc)
    if name:
        try:
            from noodlecore.public_runner import compile_nc_to_c, build_binary
            with tempfile.TemporaryDirectory() as td:
                src = Path(td) / "hello.nc"
                src.write_text('fn main() -> int {\n    print(42)\n    return 0\n}\n')
                c_path = str(Path(td) / "hello.c")
                compile_nc_to_c(str(src), c_path)
                binary = build_binary(c_path, str(Path(td) / "hello"))
                r = subprocess.run([binary], capture_output=True, text=True, timeout=60)
                if r.stdout.strip() == "42" and r.returncode == 0:
                    _ok(f"hello.nc proof-run: printed 42 (exit 0) via {binary}")
                else:
                    _fail(f"hello.nc proof-run wrong: stdout={r.stdout!r} "
                          f"exit={r.returncode}")
                    healthy = False
        except Exception as e:
            _fail(f"hello.nc proof-run failed: {e}")
            healthy = False

    print()
    if healthy:
        _ok("All checks passed - NoodleCore is ready.")
        return 0
    _fail("Problems found - fix the [FAIL] lines above (noodle setup --auto).")
    return 1
