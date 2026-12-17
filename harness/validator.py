"""Cross-language checksum gate and A/A system noise baseline validator."""
from __future__ import annotations

import math

from .config import WorkloadSpec
from .runner import RunResult, run_benchmark


def checksums_match(mode: str, ref: str, cand: str, rel_tol: float = 1e-5) -> bool:
    if mode == "exact":
        return ref == cand
    if mode == "http":
        return cand.startswith("OK(0_errors")
    if mode == "fp_pair":
        try:
            r1, r2 = [float(x) for x in ref.split()]
            c1, c2 = [float(x) for x in cand.split()]
            return math.isclose(r1, c1, rel_tol=rel_tol, abs_tol=1e-4) and math.isclose(r2, c2, rel_tol=rel_tol, abs_tol=1e-4)
        except ValueError:
            return False
    return ref == cand


def verify_checksums(spec: WorkloadSpec, results: list[RunResult]) -> tuple[bool, list[str]]:
    errors: list[str] = []
    ok_res = [r for r in results if r.ok]
    if not ok_res:
        return False, [f"{spec.name}: no target succeeded"]

    # Prefer c-gcc as canonical reference oracle
    ref_item = next((r for r in ok_res if r.target == "c-gcc"), ok_res[0])
    ref_chk = ref_item.checksum

    if spec.checksum_mode == "mandelbrot_dual":
        # Mandelbrot allows two exact deterministic bit-level oracles:
        # 1) Full FMA-contracted (-ffp-contract=fast) matching c-gcc bit-for-bit
        # 2) Strict IEEE-754 mul+add matching rust/node/deno/luajit bit-for-bit
        # Dynamically anchor to any two distinct verified oracles when both FMA and non-FMA targets run,
        # plus the verified canonical quick (2000px) non-FMA oracle '364f690c'.
        non_fma_ref = next((r.checksum for r in ok_res if r.target in ("rust", "node", "deno", "luajit")), None)
        allowed = {ref_chk}
        if non_fma_ref:
            allowed.add(non_fma_ref)
        if ref_chk == "68b6aa84":
            allowed.add("364f690c")
        for r in results:
            if not r.ok:
                errors.append(f"{spec.name}/{r.target}: FAILED ({r.error})")
            elif r.checksum not in allowed:
                errors.append(f"{spec.name}/{r.target}: CHECKSUM MISMATCH expected one of {sorted(allowed)} got={r.checksum!r}")
        return len(errors) == 0, errors

    for r in results:
        if not r.ok:
            errors.append(f"{spec.name}/{r.target}: FAILED ({r.error})")
        elif not checksums_match(spec.checksum_mode, ref_chk, r.checksum):
            errors.append(f"{spec.name}/{r.target}: CHECKSUM MISMATCH expected={ref_chk!r} got={r.checksum!r}")
    return len(errors) == 0, errors


def run_aa_noise_check(spec: WorkloadSpec, target: str = "c-gcc", max_drift_pct: float = 1.5) -> tuple[bool, float, RunResult, RunResult]:
    r_a = run_benchmark(target, spec, quick=False, run_perf=False)
    r_b = run_benchmark(target, spec, quick=False, run_perf=False)
    if not (r_a.ok and r_b.ok) or r_a.median_ms <= 0:
        return False, 100.0, r_a, r_b
    drift_pct = abs(r_a.median_ms - r_b.median_ms) / min(r_a.median_ms, r_b.median_ms) * 100.0
    return drift_pct <= max_drift_pct, drift_pct, r_a, r_b
