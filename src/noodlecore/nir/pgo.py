"""
Profile-Guided Optimization (PGO) for NoodleCore.

Two layers:
1. NC-eigen profiling: instrument LLVM IR with per-function call counters,
   dump results to a .ncprofile file at exit.
2. clang PGO: -fprofile-generate / -fprofile-use for clang's own optimizations.

Usage in CLI:
    nc native-build prog.nc --pgo-generate     # instrument + run to collect
    nc native-build prog.nc --pgo-use           # rebuild with profile data

The NC profile feeds into InliningPass for smarter inline decisions.
The clang profile feeds into clang's own code generation.
"""

import os
import re
import json
from typing import Dict, Optional
from pathlib import Path


# ──────────────────────────────────────────────────────────────────────────
# Layer 1: NC-eigen profiling (call counters in LLVM IR)
# ──────────────────────────────────────────────────────────────────────────

# Legacy _PGO_RUNTIME_IR removed — runtime is now inlined in instrument_llvm_ir()
# to match the generator's LLVM IR type style (i64* vs ptr)


def instrument_llvm_ir(llvm_ir: str, func_names: list) -> str:
    """Add PGO instrumentation to LLVM IR.

    - Adds global counter array + dump function
    - Inserts __nc_pgo_increment at start of each function
    - Registers function names + atexit handler in main()

    Args:
        llvm_ir: The generated LLVM IR text
        func_names: List of function names to instrument

    Returns:
        Modified LLVM IR with instrumentation
    """
    if not func_names:
        return llvm_ir

    # Assign slots
    name_to_slot = {name: i for i, name in enumerate(func_names) if i < 64}

    # Instrument each function: add __nc_pgo_increment after entry label
    for name, slot in name_to_slot.items():
        # Insert after "entry:\n" — the first basic block label
        pattern = rf'(define\s+[^{{]*@{re.escape(name)}\([^)]*\)[^{{]*\{{\n\s*entry:\n)'
        llvm_ir = re.sub(
            pattern,
            r'\g<1>  call void @__nc_pgo_increment(i64 ' + str(slot) + r')  ; PGO counter' + '\n',
            llvm_ir,
            count=1
        )

    # In main(), register names and set up atexit
    registration_calls = []
    for name, slot in name_to_slot.items():
        safe = name.replace('@', '')
        registration_calls.append(
            f'  call void @__nc_pgo_register(i64 {slot}, i8* @.ncpgo_name_{safe})\n'
        )
    registration_calls.append('  call i32 @atexit(i8* bitcast (void ()* @__nc_pgo_dump to i8*))\n')

    reg_block = ''.join(registration_calls)
    pattern = r'(define\s+[^{]*@main\([^)]*\)[^{]*\{\n\s*entry:\n)'
    llvm_ir = re.sub(pattern, r'\g<1>' + reg_block, llvm_ir, count=1)

    # Add name string constants
    name_consts = []
    for name, slot in name_to_slot.items():
        safe = name.replace('@', '')
        name_consts.append(
            f'@.ncpgo_name_{safe} = private constant [{len(name)+1} x i8] c"{name}\\00"'
        )

    # PGO runtime (old-style LLVM IR types matching the generator)
    runtime = """
; ── NC PGO Runtime ──
@__nc_pgo_counters = global [64 x i64] zeroinitializer
@__nc_pgo_names = global [64 x i8*] zeroinitializer
@.ncprofile_path = private constant [15 x i8] c".ncprofile.txt\\00"
@.ncprofile_mode = private constant [2 x i8] c"w\\00"
@.ncprofile_fmt = private constant [9 x i8] c"%s %lld\\0A\\00"

define void @__nc_pgo_increment(i64 %slot) {
  %arr = getelementptr [64 x i64], [64 x i64]* @__nc_pgo_counters, i32 0, i64 %slot
  %old = load i64, i64* %arr
  %new = add i64 %old, 1
  store i64 %new, i64* %arr
  ret void
}

define void @__nc_pgo_register(i64 %slot, i8* %name) {
  %arr = getelementptr [64 x i8*], [64 x i8*]* @__nc_pgo_names, i32 0, i64 %slot
  store i8* %name, i8** %arr
  ret void
}

define void @__nc_pgo_dump() {
  %path = call i8* @fopen(i8* getelementptr inbounds ([15 x i8], [15 x i8]* @.ncprofile_path, i32 0, i32 0), i8* getelementptr inbounds ([2 x i8], [2 x i8]* @.ncprofile_mode, i32 0, i32 0))
  %is_null = icmp eq i8* %path, null
  br i1 %is_null, label %done, label %loop_init

loop_init:
  %i = alloca i64
  store i64 0, i64* %i
  br label %loop_cond

loop_cond:
  %iv = load i64, i64* %i
  %cmp = icmp slt i64 %iv, 64
  br i1 %cmp, label %loop_body, label %loop_done

loop_body:
  %names_arr = getelementptr [64 x i8*], [64 x i8*]* @__nc_pgo_names, i32 0, i64 %iv
  %name_ptr = load i8*, i8** %names_arr
  %name_null = icmp eq i8* %name_ptr, null
  br i1 %name_null, label %loop_next, label %write_entry

write_entry:
  %cnt_arr = getelementptr [64 x i64], [64 x i64]* @__nc_pgo_counters, i32 0, i64 %iv
  %count = load i64, i64* %cnt_arr
  call i32 (i8*, i8*, ...) @fprintf(i8* %path, i8* getelementptr inbounds ([10 x i8], [10 x i8]* @.ncprofile_fmt, i32 0, i32 0), i8* %name_ptr, i64 %count)
  br label %loop_next

loop_next:
  %cur = load i64, i64* %i
  %nxt = add i64 %cur, 1
  store i64 %nxt, i64* %i
  br label %loop_cond

loop_done:
  call i32 @fclose(i8* %path)
  br label %done

done:
  ret void
}

declare i8* @fopen(i8*, i8*)
declare i32 @fprintf(i8*, i8*, ...)
declare i32 @fclose(i8*)
declare i32 @atexit(i8*)
"""

    # Append name constants + runtime (ONCE)
    llvm_ir += "\n" + "\n".join(name_consts) + "\n" + runtime

    return llvm_ir


# ──────────────────────────────────────────────────────────────────────────
# Layer 2: Reading NC profile data
# ──────────────────────────────────────────────────────────────────────────

def read_nc_profile(path: str = ".ncprofile.txt") -> Optional[Dict[str, int]]:
    """Read an NC profile file.

    Format: "funcname count" per line (written by __nc_pgo_dump).

    Returns:
        Dict mapping function name → call count, or None if no profile.
    """
    if not os.path.exists(path):
        return None

    counts: Dict[str, int] = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.rsplit(' ', 1)
            if len(parts) == 2:
                try:
                    counts[parts[0]] = int(parts[1])
                except ValueError:
                    continue
    return counts if counts else None


def merge_profile_into_inlining(
    inline_profiles: dict,
    nc_counts: Dict[str, int]
) -> dict:
    """Update InliningProfile objects with real call counts.

    Modifies the estimated_frequency on each profile and may flip
    decisions based on real data.

    Args:
        inline_profiles: Dict from inlining_pass.analyze_inlining()
        nc_counts: Dict from read_nc_profile()

    Returns:
        Updated inline_profiles dict
    """
    from noodlecore.nir.inlining_pass import InlineDecision

    for name, profile in inline_profiles.items():
        real_count = nc_counts.get(name, 0)

        # Update frequency
        profile.estimated_frequency = real_count

        # Re-evaluate decision with real data
        if profile.decision == InlineDecision.SKIP:
            continue  # entry point, don't change

        if profile.is_recursive:
            continue  # recursive stays noinline

        # Hot function called many times → inline even if large
        if real_count >= 10000 and not profile.decision == InlineDecision.ALWAYS_INLINE:
            profile.decision = InlineDecision.ALWAYS_INLINE
            profile.reason = (
                f"PGO: hot function ({real_count:,} calls) → "
                f"always inline ({profile.num_instructions} insts)"
            )

        # Cold function (called < 10 times) and large → noinline
        elif real_count <= 10 and profile.num_instructions > 30:
            if profile.decision == InlineDecision.ALWAYS_INLINE:
                profile.decision = InlineDecision.NOINLINE
                profile.reason = (
                    f"PGO: cold function ({real_count} calls) + "
                    f"large ({profile.num_instructions} insts) → noinline"
                )

        # Single call that was already inline stays inline
        # Medium functions with moderate counts stay at clang's mercy

    return inline_profiles


# ──────────────────────────────────────────────────────────────────────────
# Layer 3: clang PGO integration
# ──────────────────────────────────────────────────────────────────────────

def get_clang_pgo_generate_flags(output_dir: str = ".") -> list:
    """Get clang flags for profile generation (instrumentation phase).

    Must use Homebrew clang (Apple clang has format mismatch).
    """
    return ['-fprofile-generate=' + os.path.abspath(output_dir)]


def get_clang_pgo_use_flags(profdata_path: str) -> list:
    """Get clang flags for profile-guided compilation (optimized phase).

    Must use Homebrew clang (Apple clang has format mismatch).
    """
    if not os.path.exists(profdata_path):
        return []
    return ['-fprofile-use=' + profdata_path]


def merge_profraw(profraw_dir: str, output_path: str) -> bool:
    """Merge .profraw files into a .profdata using llvm-profdata.

    Returns True on success.
    """
    import subprocess
    import glob

    profraw_files = glob.glob(os.path.join(profraw_dir, '*.profraw'))
    if not profraw_files:
        return False

    llvm_profdata = '/usr/local/opt/llvm/bin/llvm-profdata'
    if not os.path.exists(llvm_profdata):
        llvm_profdata = 'llvm-profdata'

    result = subprocess.run(
        [llvm_profdata, 'merge'] + profraw_files + ['-o', output_path],
        capture_output=True, text=True
    )
    return result.returncode == 0


def get_homebrew_clang() -> Optional[str]:
    """Get path to Homebrew clang (needed for PGO)."""
    path = '/usr/local/opt/llvm/bin/clang'
    if os.path.exists(path):
        return path
    return None
