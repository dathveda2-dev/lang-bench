#!/usr/bin/env python3
"""Anti-DCE & SIMD assembly sanity verifier for AOT benchmark binaries."""
from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"

AOT_TARGETS = ["c-gcc", "c-clang", "cpp-gcc", "cpp-clang", "rust", "zig", "go", "java-aot"]
SIMD_PATTERNS = re.compile(r"\b(vfmadd\w*|vsqrtpd|vmulpd|vaddpd|vsubpd|vdivpd|vcmppd|vpcmpeqb|popcnt)\b")


def check_binary(target: str, bench: str, bin_path: Path, small_args: list[str], large_args: list[str]) -> bool:
    if not bin_path.exists():
        print(f"[SKIP] {target}/{bench}: missing {bin_path}")
        return True

    # 1. objdump SIMD / loop check
    od = subprocess.run(["objdump", "-d", str(bin_path)], capture_output=True, text=True, check=False)
    simd_hits = len(SIMD_PATTERNS.findall(od.stdout))

    # 2. perf stat instruction count scaling (proves core loop is NOT constant-folded)
    def count_insns(args: list[str]) -> int:
        p = subprocess.run(
            ["perf", "stat", "-x,", "-e", "instructions:u", "--", str(bin_path), *args],
            capture_output=True,
            text=True,
            check=False,
        )
        for line in p.stderr.splitlines():
            parts = line.split(",")
            if len(parts) >= 3 and "instructions" in parts[2]:
                try:
                    return int(parts[0])
                except ValueError:
                    pass
        return -1

    ins_small = count_insns(small_args)
    ins_large = count_insns(large_args)
    ratio = (ins_large / ins_small) if (ins_small > 0 and ins_large > 0) else 0.0
    ok = ins_large > ins_small * 2 and simd_hits > 0
    status = "PASS" if ok else "WARN"
    print(f"[{status}] {target:10s} {bench:10s} simd_ops={simd_hits:5d} insns_small={ins_small:12d} insns_large={ins_large:12d} ratio={ratio:.2f}x")
    return ok


def main() -> int:
    all_ok = True
    print("=== Anti-DCE & Zen 3 SIMD Assembly Sanity Check ===")
    for t in AOT_TARGETS:
        all_ok &= check_binary(
            t, "nbody", BUILD / t / "nbody",
            ["--warmup", "0", "--iters", "1", "--steps", "200000"],
            ["--warmup", "0", "--iters", "1", "--steps", "2000000"],
        )
        all_ok &= check_binary(
            t, "sieve", BUILD / t / "sieve",
            ["--warmup", "0", "--iters", "1", "--limit", "1000000"],
            ["--warmup", "0", "--iters", "1", "--limit", "10000000"],
        )
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
